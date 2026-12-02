/* SPDX-License-Identifier: MIT */
/* Event records, the guest console and map-failure notes.
 * Part of probes/xnuboot.c's translation unit, included in order; not compiled on its own. */
static void record(struct context *c, uint64_t kind, uint64_t pc,
                   uint64_t a, uint64_t b, uint64_t d)
{
    /* The terminal word, first and unconditionally.
     *
     * Before the repeat check and before the capacity check, because both of
     * those return early: a run whose last hundred events were repeats of one
     * sysreg trap, or whose log filled long ago, still has an answer to "what
     * was it doing when it stopped". This is the whole point of the slot -- a
     * write here that any branch below could skip would reintroduce the gap it
     * exists to close. Five words; `repeats` stays zero, because counting
     * repeats is the ring's job and this slot holds one event. */
    c->last.kind = kind;
    c->last.pc = pc;
    c->last.a = a;
    c->last.b = b;
    c->last.c = d;

    /* A spin loop reading one register fills the whole log with one fact. Repeats
     * of the last entry are counted instead of stored, so 32 slots hold 32
     * distinct things rather than 32 copies of the first. */
    if (c->events) {
        struct event *last = &c->log[c->events - 1];
        int same;
        if (kind == EV_SYSREG) {
            /* Sysreg traps collapse by which REGISTER was touched, not by
             * (pc, ISS).
             *
             * The ISS of an MSR/MRS trap carries the register's encoding, the
             * general-purpose register the value moved through, and the
             * direction. Collapsing on the whole word therefore treats "read
             * CNTFRQ into x0" and "read CNTFRQ into x1" as two different
             * facts, and the pc test splits them again per call site. They are
             * one fact -- the kernel is reading CNTFRQ -- and in the last run
             * that one fact took 36 of the 64 entries, three quarters of the
             * log before the boot had finished starting.
             *
             * SYSREG_ID keeps Op0, Op1, Op2, CRn and CRm and drops Rt (bits
             * 9:5) and the direction (bit 0). `pc` is not compared at all:
             * the same register read from two places is still the same
             * register, and the pc of the first is kept as the example. */
            same = last->kind == kind &&
                   (last->a & SYSREG_ID) == (a & SYSREG_ID);
        } else {
            same = last->kind == kind && last->pc == pc && last->a == a;
        }
        if (same) {
            last->repeats++;
            return;
        }
    }
    /* Dropped, and counted as dropped.
     *
     * This used to return silently, which made `events` cap at EVENT_MAX and
     * quietly falsified the host's overflow guard -- that guard tests
     * `events > len(log)`, which can never be true if the counter stops. A run
     * that overflowed therefore looked like a run that fitted, and the
     * classifier named a cause from a truncated tail with full confidence. */
    if (c->events >= EVENT_MAX) { c->log_dropped++; return; }
    struct event *e = &c->log[c->events++];
    e->repeats = 0;
    e->kind = kind;
    e->pc = pc;
    e->a = a;
    e->b = b;
    e->c = d;
}

/* One byte of the guest's console output, from wherever it came.
 *
 * There are two sources and one buffer. Early on the kernel asks us to print
 * for it, one character per SPTM_FN_SERIAL_PUTC; from the moment it takes its
 * serial line back it writes the same characters into a UART's transmit
 * register instead, and the dispatcher below brings them here. The host reads
 * one buffer and does not need to care which half of the boot it is reading.
 *
 * Counted when it does not fit, the way the event log counts events it drops.
 * A console that stops at exactly 1024 bytes looks the same as a kernel that
 * stopped talking, and the two are very different findings; one number tells
 * them apart. */
#if SNAP_YOGA_DART_POWERUP_DIAG
#if SNAP_YOGA_APR_POWERUP_DIAG
static void snapshot_dart_apr_powerup(struct context *c, uint64_t pc,
                                      const struct dart_state *dart)
{
    const struct params *p = c->params;
    unsigned pmgr_matches = 0, pmp_matches = 0;
    struct dart_apr_powerup_diag *diag = &c->dart_apr_powerup;
    const uint32_t bit = UINT32_C(1) << DART_APR_ID;
    *diag = (struct dart_apr_powerup_diag) {
        .magic = DART_APR_DIAG_MAGIC, .pc = pc,
        .tcr = dart->tcr[0], .ttbr = dart->ttbr[0], .enabled = dart->enabled[0] & 1u,
        .initialized = dart->initialized_ids & bit, .powered = dart->powered_ids & bit,
        .error = dart->error, .error_mask = dart->error_mask,
        .error_streams = dart->error_streams[0],
        .pmgr_level = DART_APR_POWER_UNAVAILABLE,
        .pmp_request = DART_APR_POWER_UNAVAILABLE, .pmp_ack = DART_APR_POWER_UNAVAILABLE,
    };
    for (unsigned i = 0; i < p->model_count; ++i) {
        const struct device_model *model = &p->models[i];
        const struct device_state *state = &c->model_state[i];
        if (model->kind == DEVICE_PMGR_ACTIVE_BOOT_V1 && !model->config[0] &&
            model->base == UINT64_C(0x300700000)) {
            ++pmgr_matches;
            diag->pmgr_level = state->pmgr_prores & 15u;
        }
        if (model->kind == DEVICE_PTD_PMP_ACTIVE_V1 && model->base == UINT64_C(0x3003c0000)) {
            ++pmp_matches;
            diag->pmp_request = (uint32_t)(state->pmp_active.request & DEVICE_PMP_PRORES_BIT);
            diag->pmp_ack = (uint32_t)(state->pmp_active.ack & DEVICE_PMP_PRORES_BIT);
        }
    }
    if (pmgr_matches != 1)
        diag->pmgr_level = DART_APR_POWER_UNAVAILABLE;
    if (pmp_matches != 1)
        diag->pmp_request = diag->pmp_ack = DART_APR_POWER_UNAVAILABLE;
}
#endif

static void record_dart_powerup_failure(struct context *c, uint64_t pc,
                                         uint64_t id, enum device_result result)
{
    const struct params *p = c->params;
    unsigned matches = 0;
    uint32_t policy = 0;
    uint64_t base = 0, state = 0;
#if SNAP_YOGA_APR_POWERUP_DIAG
    const struct dart_state *first = NULL;
    c->dart_apr_powerup.magic = 0;
#endif
    if (id < 32 && p->model_count <= DEVICE_MODEL_MAX) {
        const uint32_t bit = UINT32_C(1) << id;
        for (unsigned i = 0; i < p->model_count; i++) {
            const struct device_model *model = &p->models[i];
            if (model->kind != DEVICE_DART_T8110_V1 || !(model->config[4] & bit))
                continue;
            if (matches++ == 0) {
                const struct dart_state *dart = &c->model_state[i].dart;
                base = model->base;
                policy = model->config[1] <= UINT32_MAX ?
                    (uint32_t)model->config[1] : DART_POWERUP_INVALID_POLICY;
                state = ((uint64_t)dart->initialized_ids << 32) | dart->powered_ids;
#if SNAP_YOGA_APR_POWERUP_DIAG
                first = dart;
#endif
            }
        }
    }
#if SNAP_YOGA_APR_POWERUP_DIAG
    if (id == DART_APR_ID && matches == 1 && base == DART_APR_BASE)
        snapshot_dart_apr_powerup(c, pc, first);
#endif
    const uint64_t status = ((uint64_t)matches << DART_POWERUP_MATCH_SHIFT) |
                            ((uint64_t)result << DART_POWERUP_RESULT_SHIFT) | policy;
    record(c, EV_DART_POWERUP_FAILED, pc, status, base, state);
}
#endif

static void console_put(struct context *c, uint8_t byte)
{
    if (c->console_tail_bytes < CONSOLE_LOG_MAX)
        c->console_log[c->console_tail_bytes] = byte;
    c->console_tail[c->console_tail_bytes % CONSOLE_TAIL_MAX] = byte;
    c->console_tail_bytes++;
    if (c->console_len < CONSOLE_MAX)
        c->console[c->console_len++] = byte;
    else
        c->console_dropped++;

    fb_con_put(byte);
}

/* One out-of-memory mapping, folded into the span table.
 *
 * Called once per such PTE, in the order the guest asked for them. The guest
 * maps a device a page at a time -- ml_io_map walks the window handing each
 * 16K page to MAP_PAGE -- so consecutive calls walk one device's registers in
 * both address spaces at once, and folding them back into spans recovers the
 * window the kernel was working from. A span survives the log filling up,
 * which is the point: this is the shape of the device surface, and it is the
 * question the next step asks. */
static void map_range_note(struct context *c, uint64_t va, uint64_t pa,
                           uint64_t attrs)
{
    const uint64_t page = 1UL << 14;      /* the guest's granule, not ours */
    if (c->range_count) {
        struct map_range *r = &c->ranges[c->range_count - 1];
        if (r->attrs == attrs && r->va + r->pages * page == va &&
            r->pa + r->pages * page == pa) {
            r->pages++;
            return;
        }
    }
    /* Out of slots. Counted, never wrapped and never silently discarded: a
     * table that stopped growing would describe a device surface smaller than
     * the one the kernel actually asked for, and be believed. */
    if (c->range_count >= MAP_RANGES) { c->ranges_dropped++; return; }
    struct map_range *r = &c->ranges[c->range_count++];
    r->va = va;
    r->pa = pa;
    r->pages = 1;
    r->attrs = attrs;
}

/* One failed MAP_PAGE, named.
 *
 * Counted as well as logged: the log keeps 64 entries and collapses repeats, so
 * a storm of failures at different addresses would push everything before it
 * out. The count survives that and says how many there were even when the log
 * only had room for the first few. */
static void map_page_failed(struct context *c, uint64_t pc, uint64_t reason,
                            uint64_t va, uint64_t detail)
{
    c->map_failures++;
    record(c, EV_MAP_FAILED, pc, reason, va, detail);
}

