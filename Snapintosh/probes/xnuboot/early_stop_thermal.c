/* SPDX-License-Identifier: MIT */
/* Boot-relocation relay calls, early-stop host calls and the thermal tick.
 * Part of probes/xnuboot.c's translation unit, included in order; not compiled on its own. */
#if SNAP_BOOT_RELOCATE
/* vCPU 0 relocated (compat/boot-relocate.h): post the call to q1n1's CPU, the
 * only one that may run the call service, and wait at most a second. POLL's
 * latch travels through the relay's own buffer: a caller that gave up never
 * has a late answer written into its stack. */
static uint64_t boot_relay_call(struct context *c, struct boot_relocation *r, uint64_t op,
                                uint64_t a1, uint64_t a2, uint64_t a3)
{
    struct boot_relay *q = &r->relay;
    int latch = op == EARLY_STOP_HOST_POLL;
    if ((latch && (!a1 || (a2 & 7) || a2 > sizeof q->buffer)) || !boot_relay_idle(q)) {
        q->refused++;
        return BOOT_RELAY_FAILED;
    }
    volatile uint64_t *buffer = q->buffer, *caller = (volatile uint64_t *)(uintptr_t)a1;
    if (latch) for (uint64_t n = 0; n < a2 / 8; n++) buffer[n] = caller[n];
    uint64_t ticket, result, start, now;
    if (!boot_relay_post(q, op, latch ? (uintptr_t)q->buffer : a1, a2, a3, &ticket)) {
        q->refused++;
        return BOOT_RELAY_FAILED;
    }
    __asm__ volatile("isb; mrs %0, cntpct_el0" : "=r"(start));
    while (!boot_relay_answered(q, ticket, &result)) {
        __asm__ volatile("isb; mrs %0, cntpct_el0" : "=r"(now));
        if (now - start >= c->params->clock_host_hz) {
            __atomic_store_n(&q->abandoned, 1, __ATOMIC_RELEASE);
            return BOOT_RELAY_FAILED;
        }
        __asm__ volatile("yield" ::: "memory");
    }
    if (latch) for (uint64_t n = 0; n < a2 / 8; n++) caller[n] = buffer[n];
    return result;
}
#endif
#if SNAP_GUEST_NET
static struct guest_net_ops guest_net_ops_of(struct context *c);
#endif
/* Host abort (compat/early-stop.h). CPU0 is the CPU inside q1n1's P_CALL; it
 * alone calls q1n1's call service, which runs on this stack at EL2 in q1n1's
 * identity map. host_in_call keeps the report from re-entering q1n1 when a
 * fault inside it is what ended the run. */
static uint64_t early_stop_host_call(struct context *c, uint64_t op, uint64_t a1, uint64_t a2,
                                     uint64_t a3)
{
    struct early_stop_state *s = &c->early_stop;
    uint64_t (*call)(uint64_t, uint64_t, uint64_t, uint64_t) =
        (uint64_t (*)(uint64_t, uint64_t, uint64_t, uint64_t))(uintptr_t)c->params->early_stop.host_call;
    s->host_in_call = 1;
#if SNAP_BOOT_RELOCATE
    struct boot_relocation *relocated = boot_relocation_of(c);
    uint64_t result = relocated && !boot_relocation_on_boot_cpu(c) ?
        boot_relay_call(c, relocated, op, a1, a2, a3) : call(op, a1, a2, a3);
#else
    uint64_t result = call(op, a1, a2, a3);
#endif
    s->host_in_call = 0;
    s->host_status = result;
    return result;
}

/* At most one poll per host_poll_ms. 1 when a host stop was accepted: the
 * caller rearms the timer so its deadline (normally now) is taken at once. */
static int early_stop_host_tick(struct context *c, uint64_t physical)
{
    const struct early_stop_params *p = &c->params->early_stop;
    struct early_stop_state *s = &c->early_stop;
    if (vcpu_of(c)->slot || !early_stop_host_due(s, p, physical, c->params->clock_host_hz))
        return 0;
    if (!s->host_armed) {
        if (early_stop_host_call(c, EARLY_STOP_HOST_ARM, p->session, 0, 0)) {
            s->host_errors++;
            return 0;
        }
        s->host_armed = 1;
    }
    /* The console rides on this poll (compat/console-link.h): q1n1 serves the
     * Mac from the view while it runs, and staged input moves into the UART's
     * receive ring after it. Every poll is timed, console or not. */
    struct console_link *link = &c->console_link;
    int console = !!(p->flags & EARLY_STOP_F_CONSOLE);
    if (console) console_link_prepare(link, c->console_tail, CONSOLE_TAIL_MAX, c->console_tail_bytes);
    struct early_stop_host_request r = {0};
    uint64_t before, after;
    __asm__ volatile("isb; mrs %0, cntpct_el0" : "=r"(before));
#if SNAP_GUEST_NET
    /* The guest network rides on the same poll (compat/guest-net-link.h):
     * POLL2 carries the console view and the net view together. An older
     * q1n1 answers Q1N1_CALL_E_OP once; from then on this run polls as before
     * and the ring is never offered (poll2_unsupported). */
    struct guest_net_state *net = c->guest_net;
    int net_on = (p->flags & EARLY_STOP_F_NET) && !net->link.poll2_unsupported;
    int net_view = 0;
    uint64_t latched;
    if (net_on) {
        const struct guest_net_ops o = guest_net_ops_of(c);
        net_view = guest_net_prepare(&net->link, &o, &net->view);
        net->views = (struct guest_net_poll_views){GUEST_NET_VIEWS_MAGIC, GUEST_NET_VIEWS_VERSION,
            console ? (uintptr_t)&link->view : 0, net_view ? (uintptr_t)&net->view : 0};
        latched = early_stop_host_call(c, GUEST_NET_POLL2, (uintptr_t)&r, sizeof r, (uintptr_t)&net->views);
        if (latched == GUEST_NET_CALL_E_OP) {
            net->link.poll2_unsupported = 1;
            net_view = 0;
            latched = early_stop_host_call(c, EARLY_STOP_HOST_POLL, (uintptr_t)&r, sizeof r,
                                           console ? (uintptr_t)&link->view : 0);
        }
        if (net_view) guest_net_commit(&net->link, &o, &net->view);
    } else
        latched = early_stop_host_call(c, EARLY_STOP_HOST_POLL, (uintptr_t)&r, sizeof r,
                                       console ? (uintptr_t)&link->view : 0);
#else
    uint64_t latched = early_stop_host_call(c, EARLY_STOP_HOST_POLL, (uintptr_t)&r, sizeof r,
                                            console ? (uintptr_t)&link->view : 0);
#endif
    __asm__ volatile("isb; mrs %0, cntpct_el0" : "=r"(after));
    console_link_account(link, after - before);
    if (console) console_link_drain(link);
    if (latched != 1) {
        if (latched) s->host_errors++;
        return 0;
    }
    uint64_t accepted = 0;
    int e = early_stop_host_admit(p, &r, &accepted);
    if (!e) e = early_stop_request(s, EARLY_STOP_SOURCE_HOST, r.reason, r.nonce, r.delay_s,
                                   accepted, physical, c->params->clock_host_hz, 0, 0, r.text);
    else early_stop_refuse(s, e);
    record(c, EV_EARLY_STOP_REQUEST, 0, (uint64_t)EARLY_STOP_SOURCE_HOST << 32 | (uint32_t)r.reason,
           r.delay_s << 32 | (uint32_t)r.nonce, (uint64_t)(int64_t)e);
    return e == EARLY_STOP_ACCEPTED;
}

/* Read only the surveyed A16 TSENS registers. A synchronous bus abort takes
 * the monitor's fault path; read_inflight/location retain the attempted read.
 * No software policy can recover an interconnect that never returns. */
static int thermal_read(void *ctx,uint64_t address,uint32_t *value)
{
    (void)ctx;
    if(!a16_thermal_address_allowed(address))return -1;
    *value=*(const volatile uint32_t *)address;
    __asm__ volatile("dsb sy" ::: "memory");return 0;
}
static uint64_t thermal_clock(void *ctx) {(void)ctx;return service_profile_clock();}

/* Live X1E-78-100 (Hamoa) TSENS + SCMI PERF thermal governor (runs once/sec on vCPU 0).
 * Keeps all 3 Oryon clusters at full 3.4 GHz while T < 87 C, and smoothly steps down
 * (2.6 GHz @ 87 C, 2.0 GHz @ 92 C, 1.4 GHz @ 95 C) so hardware 105 C reset never trips. */
static int x1e_scmi_call(uint64_t hz, uint32_t msg_id, uint32_t tok,
                         const uint32_t *tx, uint32_t txn, uint32_t *rx, uint32_t rxcap, uint32_t *rxn)
{
    volatile uint32_t *shm = (volatile uint32_t *)(uintptr_t)0x18B4E000ULL;
    volatile uint64_t *db  = (volatile uint64_t *)(uintptr_t)0x18830100ULL;
    uint64_t dl = service_profile_clock() + hz / 100ULL;
    while (!(shm[1] & 1u)) {
        if (service_profile_clock() >= dl) return -1;
        __asm__ volatile("yield");
    }
    shm[1] &= ~1u;
    shm[4] = 0u;
    shm[5] = 4u + txn * 4u;
    shm[6] = ((tok & 0x3ffu) << 18) | (0x13u << 10) | (msg_id & 0xffu);
    for (uint32_t i = 0; i < txn; i++) shm[7 + i] = tx[i];
    __asm__ volatile("dsb sy" ::: "memory");
    *db = 1ULL;
    __asm__ volatile("dsb sy" ::: "memory");
    dl = service_profile_clock() + hz / 100ULL;
    while (!(shm[1] & 1u)) {
        if (service_profile_clock() >= dl) return -2;
        __asm__ volatile("yield");
    }
    uint32_t len = shm[5];
    if (len < 8u || (len & 3u) || (int32_t)shm[7] != 0) return -3;
    uint32_t nw = (len - 8u) / 4u;
    if (nw > rxcap) nw = rxcap;
    for (uint32_t i = 0; i < nw; i++) rx[i] = shm[8 + i];
    if (rxn) *rxn = nw;
    return 0;
}

static void x1e_put_dec(struct context *c, int32_t v)
{
    char buf[16]; int n = 0;
    if (v < 0) { console_put(c, '-'); v = -v; }
    if (v == 0) { console_put(c, '0'); return; }
    while (v > 0 && n < 15) { buf[n++] = (char)('0' + (v % 10)); v /= 10; }
    while (n > 0) console_put(c, (uint8_t)buf[--n]);
}

static __attribute__((unused)) void x1e_thermal_governor_tick(struct context *c, uint64_t physical)
{
    uint64_t hz = c->params->clock_host_hz;
    if (!hz) return;
    if (c->x1e_dvfs.next_tick && physical < c->x1e_dvfs.next_tick) return;
    c->x1e_dvfs.next_tick = physical + hz; /* 1 Hz */

    /* Read max die temperature across tsens0/1/2 (48 sensors) */
    static const uint64_t tm_base[3] = { 0x0C271000ULL, 0x0C272000ULL, 0x0C273000ULL };
    int32_t max_dc = -1000;
    uint32_t valid = 0;
    for (unsigned b = 0; b < 3; b++) {
        const volatile uint32_t *tm = (const volatile uint32_t *)(uintptr_t)tm_base[b];
        for (unsigned s = 0; s < 16; s++) {
            uint32_t v = tm[0x28 + s]; /* 0xA0 + 4*s */
            if (!(v & (1u << 21))) continue;
            int32_t dc = (int32_t)(v & 0x3ffu);
            if (dc & 0x200) dc |= ~0x3ff;
            if (dc < -100 || dc > 1250) continue;
            valid++;
            if (dc > max_dc) max_dc = dc;
        }
    }
    if (!valid) return;

    if (!c->x1e_dvfs.inited) {
        c->x1e_dvfs.inited = 1;
        c->x1e_dvfs.cur_tier = -1;
        c->x1e_dvfs.tok = 100;
        uint32_t rx[64], rwn = 0;
        if (x1e_scmi_call(hz, 0x00u, c->x1e_dvfs.tok++, 0, 0, rx, 4, &rwn) != 0 || rwn < 1) { c->x1e_dvfs.inited = -1; return; }
        uint32_t stride = (rx[0] >= 0x00040000u) ? 4u : 3u;
        if (x1e_scmi_call(hz, 0x01u, c->x1e_dvfs.tok++, 0, 0, rx, 4, &rwn) != 0 || rwn < 1) { c->x1e_dvfs.inited = -1; return; }
        c->x1e_dvfs.ndom = rx[0] & 0xffffu;
        if (c->x1e_dvfs.ndom > 3u) c->x1e_dvfs.ndom = 3u;
        for (uint32_t d = 0; d < c->x1e_dvfs.ndom; d++) {
            uint32_t opps[64], cnt = 0, maxp = 0, idx = 0;
            for (unsigned it = 0; it < 16; it++) {
                uint32_t tx2[2] = { d, idx };
                if (x1e_scmi_call(hz, 0x04u, c->x1e_dvfs.tok++, tx2, 2, rx, 64, &rwn) != 0 || rwn < 1) break;
                uint32_t nret = rx[0] & 0xfffu, nrem = (rx[0] >> 16) & 0xffffu;
                if (!nret) break;
                for (uint32_t k = 0; k < nret && cnt < 64u; k++) {
                    uint32_t wp = 1u + k * stride;
                    if (wp >= rwn) break;
                    opps[cnt++] = rx[wp];
                    if (rx[wp] > maxp) maxp = rx[wp];
                }
                idx += nret;
                if (!nrem) break;
            }
            if (cnt == 0) { c->x1e_dvfs.inited = -1; return; }
            if (maxp >= 1000000u) {
                static const uint32_t caps[4] = { 3450000u, 2600000u, 2000000u, 1400000u };
                for (int t = 0; t < 4; t++) {
                    uint32_t best = opps[0];
                    for (uint32_t k = 0; k < cnt; k++)
                        if (opps[k] <= caps[t] && opps[k] > best) best = opps[k];
                    c->x1e_dvfs.tier_lvl[d][t] = best;
                }
            } else {
                static const uint32_t num[4] = { 100u, 75u, 55u, 35u };
                for (int t = 0; t < 4; t++) {
                    uint32_t p = (cnt * num[t]) / 100u;
                    if (p >= cnt) p = cnt - 1u;
                    c->x1e_dvfs.tier_lvl[d][t] = opps[p] ? opps[p] : opps[cnt - 1u];
                }
            }
        }
        const char *m1 = "\n[X1E_DVFS] T="; for (const char *q = m1; *q; q++) console_put(c, (uint8_t)*q);
        x1e_put_dec(c, max_dc / 10);
        const char *m2 = "C lvl="; for (const char *q = m2; *q; q++) console_put(c, (uint8_t)*q);
        x1e_put_dec(c, (int32_t)c->x1e_dvfs.tier_lvl[0][0]); console_put(c, '/');
        x1e_put_dec(c, (int32_t)c->x1e_dvfs.tier_lvl[0][1]); console_put(c, '/');
        x1e_put_dec(c, (int32_t)c->x1e_dvfs.tier_lvl[0][2]); console_put(c, '/');
        x1e_put_dec(c, (int32_t)c->x1e_dvfs.tier_lvl[0][3]); console_put(c, '\n');
    }
    if (c->x1e_dvfs.inited < 0) return;

    int want = c->x1e_dvfs.cur_tier < 0 ? 0 : c->x1e_dvfs.cur_tier;
    if (max_dc >= 950) want = 3;
    else if (max_dc >= 920) want = (want < 2) ? 2 : want;
    else if (max_dc >= 870) want = (want < 1) ? 1 : want;
    /* Hysteresis recovery (5 C below trip) */
    if (want == 3 && max_dc < 900) want = 2;
    if (want == 2 && max_dc < 860) want = 1;
    if (want == 1 && max_dc < 810) want = 0;

    if (want != c->x1e_dvfs.cur_tier) {
        uint32_t rx[4], rwn = 0;
        for (uint32_t d = 0; d < c->x1e_dvfs.ndom; d++) {
            uint32_t tx_set[2] = { d, c->x1e_dvfs.tier_lvl[d][want] };
            (void)x1e_scmi_call(hz, 0x07u, c->x1e_dvfs.tok++, tx_set, 2, rx, 4, &rwn);
        }
        c->x1e_dvfs.cur_tier = want;
        const char *m1 = "\n[X1E_THERM] T="; for (const char *q = m1; *q; q++) console_put(c, (uint8_t)*q);
        x1e_put_dec(c, max_dc / 10);
        const char *m2 = "C -> tier "; for (const char *q = m2; *q; q++) console_put(c, (uint8_t)*q);
        x1e_put_dec(c, want); console_put(c, '\n');
    }
}

static int thermal_tick(struct context *c,uint64_t physical)
{
    if(vcpu_of(c)->slot || !c->thermal)return 0;
    const struct a16_thermal_io io={c,thermal_read,thermal_clock};
    uint64_t previous=c->thermal->reason;
    int stop=a16_thermal_poll(c->thermal,&c->early_stop,physical,c->params->clock_host_hz,&io);
    if(stop && !previous)
        record(c,EV_EARLY_STOP_REQUEST,0,(uint64_t)EARLY_STOP_SOURCE_THERMAL<<32|c->thermal->reason,
               c->thermal->location,0);
    return stop;
}
/* Preparation checkpoints: one complete sample, resampling a brief VALID clear
 * (compat/a16-thermal.c a16_thermal_admit). Nonzero refuses entry. */
static int thermal_admit(struct context *c)
{
    if(vcpu_of(c)->slot || !c->thermal)return -1;
    const struct a16_thermal_io io={c,thermal_read,thermal_clock};
    uint64_t previous=c->thermal->reason;
    int admit=a16_thermal_admit(c->thermal,&c->early_stop,c->params->clock_host_hz,&io);
    if(admit>0 && !previous)
        record(c,EV_EARLY_STOP_REQUEST,0,(uint64_t)EARLY_STOP_SOURCE_THERMAL<<32|c->thermal->reason,
               c->thermal->location,0);
    return admit;
}
/* Preparation sampling between and inside the long setup steps (docs/
 * A16-THERMAL-GUARD-20261018.md, finer checkpoints). A trip is immutable, so
 * the next thermal_admit refuses with -28. Runtime allocation keeps table_alloc. */
static void thermal_prepare_tick(struct context *c)
{
    if(c->thermal)(void)thermal_tick(c,service_profile_clock());
}
static uint64_t prepare_table_alloc(void *ctx)
{
    thermal_prepare_tick(ctx);
    return table_alloc(ctx);
}
