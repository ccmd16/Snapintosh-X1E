/* SPDX-License-Identifier: MIT */
/* The PAuth EL0 live hook, the xnuboot_trap entry and the root/TXM extension
 * mirrors.
 * Part of probes/xnuboot.c's translation unit, included in order; not compiled on its own. */
#if SNAP_PAUTH_EL0_LIVE
/* SNAP_PAUTH_EL0_LIVE. sync_lower's pauth_switch_live left this CPU's EL0 PAC
 * bank installed (the process keys, SCTLR_EL1's address-key enables,
 * HCR_EL2.API): the entry may be an EL0 read that fast_el0_sysreg answers, and
 * only that class runs before the bank is restored. The slot is exactly the
 * lower-EL synchronous one, ESR_EL1 the undefined-instruction syndrome and
 * SPSR_EL1 EL0t: fast_cross_entry sends exactly those to its EL0 branch, which
 * returns whatever it decides (compat/fast-vector.h), so no class that resumes
 * EL1 runs here. Nothing on this path executes a PAC instruction, touches a key
 * register or writes SCTLR_EL1 or HCR_EL2 (tools/test-pauth-el0-live.py audits
 * the built monitor). 1: answered; EL0 resumes with the bank still live
 * (xnuboot_pauth_resume). 0: the bank is restored and the trap continues as
 * before, *crossed set when fast_crossing already declined it, so it is
 * neither counted nor tried twice. -1: the restore failed. */
static __attribute__((noinline)) int el0_live_trap(struct context *c,uint64_t *frame,uint64_t esr,
                                                   uint64_t *elr,int *crossed)
{
    struct vcpu *v=vcpu_of(c);
    struct pauth_switch *bank=&c->pauth_bank[v->slot];
    if(bank->active!=1)return 0;
    const struct params *p=c->params;
    uint64_t esr1,spsr1;
    __asm__ volatile("mrs %0, esr_el1; mrs %1, spsr_el1":"=r"(esr1),"=r"(spsr1));
    if((esr>>26)==0x20 && p->vbar && *elr-p->vbar_va==0x400 &&
       esr1==FAST_EL0_SYSREG_ESR && !(spsr1&31) && !(spsr1>>32)) {
        if(fast_crossing(c,frame,esr,elr)) {
            /* fast_cross_entry read SCTLR_EL1 with the process's enables; record
             * EL1's, which the restore would have installed before it ran. */
            c->pan_entry[v->slot].entry_sctlr=bank->saved_sctlr;
            return 1;
        }
        *crossed=1;
    }
    return pauth_switch_leave(bank) ? -1 : 0;
}
#endif
int xnuboot_trap(uint64_t *frame, uint64_t esr, uint64_t *elr);
int xnuboot_trap(uint64_t *frame, uint64_t esr, uint64_t *elr)
{
    struct context *c = context_of();
#if SNAP_YOGA_PC_SAMPLES
    const int sample_cpu = !vcpu_of(c)->slot;
    const uint64_t sync_start = sample_cpu ? service_profile_clock() : 0;
#endif
    /* A guest that keeps taking traps outruns the EL2 timer unless its
     * interrupt is delivered while the CPU is inside this loop. Ending the run
     * here is what makes a looping boot leave a report instead of only a
     * frozen screen: the loader writes it to NV storage before the reset. */
    if (vcpu_of(c)->watchdog_live) {
        uint64_t now;
        __asm__ volatile("isb; mrs %0, cntpct_el0" : "=r"(now) :: "memory");
        if ((int64_t)(now - vcpu_of(c)->watchdog_deadline) >= 0) return 1;
    }
#if SNAP_YOGA_TRACE
    int first_trap = !c->yoga_first_trap_done;
    uint64_t out_ptr = vcpu_of(c)->out_ptr;
    if (out_ptr) {
        xnuboot_yoga_trace(out_ptr, 0x2000 | (c->traps & 0x7F));
        xnuboot_yoga_trace(out_ptr, 0x3000 | ((esr >> 26) & 0x3F));
        xnuboot_yoga_trace(out_ptr, UINT64_C(0x10000000) | (esr & 0x1FFFFFF));
        xnuboot_yoga_trace(out_ptr, 0x5000 | (*elr & 0xFFFFF));
        {
            uint64_t mdscr;
            __asm__ volatile("mrs %0, mdscr_el1" : "=r"(mdscr));
            xnuboot_yoga_trace(out_ptr, 0xC000 | (mdscr & 0x7));
            /* X16 carries the SPTM/TXM selector for the stub calls. A guest
             * that keeps retrying the same stub shows the same selector here. */
            xnuboot_yoga_trace(out_ptr, 0xE300 | (frame[16] & 0xFFF));
        }
        if (first_trap) {
            xnuboot_yoga_trace(out_ptr, 50);
            xnuboot_yoga_trace(out_ptr, 60 + ((esr >> 26) & 0x3f));
        }
    }
#endif
    if (!c->yoga_first_trap_done) {
        c->yoga_first_trap_done = 1;
        fb_con_print("[+] TRAP #1 FROM GUEST CAUGHT AT EL2!\n");
        fb_con_print_hex("    PC:  ", *elr);
        fb_con_print_hex("    ESR: ", esr);
        fb_con_print_hex("    X16: ", frame[16]);
    }
#if SNAP_PAUTH_EL0_LIVE
    int crossed = 0;
    if ((esr >> 26) == 0x20 && c->pauth_bank[vcpu_of(c)->slot].active == 1) {
        int live = el0_live_trap(c, frame, esr, elr, &crossed);
        if (live > 0) return 0;
        if (live < 0) return xnuboot_pauth_failed(frame);
    }
#endif
#if SNAP_SYSREG_CENSUS
    sysreg_census_note(&c->perf.census[vcpu_of(c)->slot],esr);
#endif
#if SNAP_FAST_VCPU_TRAPS
    if (fast_vcpu_trap(c, frame, esr, elr)) return 0;
#endif
#if SNAP_FAST_CROSSINGS
#if SNAP_PAUTH_EL0_LIVE
    if (!crossed && fast_crossing(c, frame, esr, elr)) return 0;
#else
    if (fast_crossing(c, frame, esr, elr)) return 0;
#endif
#endif
#if SNAP_FAST_IDLE_POLL
    if (fast_idle_poll(c, frame, esr, elr)) return 0;
#endif
#if SNAP_FINE_LOCKS
    {
        int stop = 0;
        if (fine_sptm_call(c, frame, esr, elr, &stop)) return stop;
#if SNAP_ANS_CONVERTED
        if (fine_ans_mmio(c, frame, esr, elr, &stop)) return stop;
#endif
    }
#endif
#if SNAP_MULTIPAGE_FAST
    /* agents/sptm-locks/multipage P1/P2: MULTIPAGE's first cleans, off the token; armed for this trap only. */
    multipage_preclean(c, frame, esr);
    int entered = runtime_enter(c, frame, *elr, (esr >> 26) & 63);
#if SNAP_YOGA_TRACE
    if (first_trap && out_ptr) xnuboot_yoga_trace(out_ptr, 51);
#endif
    if (!entered) {multipage_preclean_clear(c);return 1;}
#else
    int entered = runtime_enter(c, frame, *elr, (esr >> 26) & 63);
#if SNAP_YOGA_TRACE
    if (first_trap && out_ptr) xnuboot_yoga_trace(out_ptr, 51);
#endif
    if (!entered) return 1;
#endif
    struct native_call_state *native=&c->native_calls[vcpu_of(c)->slot];
    uint64_t native_before=SNAP_NATIVE_CALLS ? native->calls : 0;
#if SNAP_YOGA_TRACE
    if (first_trap && out_ptr) xnuboot_yoga_trace(out_ptr, 52);
#endif
#if SNAP_YOGA_PC_SAMPLES
    const uint64_t calls_before = c->calls;
#if SNAP_YOGA_MAP_PROFILE
    const uint64_t map_calls_before = c->endpoint_calls[SPTM_FN_MAP_PAGE];
#endif
#if SNAP_YOGA_MAP_TIMING
    if (sample_cpu && (uint32_t)frame[16] == SPTM_FN_MAP_PAGE) {
        for (unsigned i = 0; i < YOGA_MAP_STAGES; ++i) c->yoga_map_current[i] = 0;
        c->yoga_map_timing_active = 1;
    }
#endif
    const uint64_t dispatch_start = sample_cpu ? service_profile_clock() : 0;
    if (sample_cpu) c->yoga_pre_dispatch_ticks += dispatch_start - sync_start;
#endif
    int stop=xnuboot_trap_locked(frame,esr,elr);
#if SNAP_YOGA_PC_SAMPLES
    if (sample_cpu) {
        const uint64_t dispatch_ticks = service_profile_clock() - dispatch_start;
        c->yoga_dispatch_ticks += dispatch_ticks;
        if (c->calls != calls_before) c->yoga_call_dispatch_ticks += dispatch_ticks;
#if SNAP_YOGA_MAP_PROFILE
        if (c->endpoint_calls[SPTM_FN_MAP_PAGE] != map_calls_before) {
            c->yoga_map_dispatch_ticks += dispatch_ticks;
#if SNAP_YOGA_MAP_TIMING
            if (c->yoga_map_timing_active)
                for (unsigned i = 0; i < YOGA_MAP_STAGES; ++i)
                    c->yoga_map_total[i] += c->yoga_map_current[i];
#endif
        }
#if SNAP_YOGA_MAP_TIMING
        c->yoga_map_timing_active = 0;
#endif
#endif
    }
#endif
#if SNAP_YOGA_TRACE
    if (first_trap && out_ptr) xnuboot_yoga_trace(out_ptr, 53);
#endif
    if(c->kernel_view_failed && !stop) {
        record(c,EV_SPRR_FAILED,*elr,SPRR_VIEW_FAILED,0,0);
        fill_regs(&vcpu_of(c)->async_regs,frame,esr,*elr,0);
        vcpu_of(c)->async_captured=2;stop=1;
    }
#if SNAP_YOGA_TRACE
    if (first_trap && out_ptr) xnuboot_yoga_trace(out_ptr, 54);
#endif
    /* SNAP_ERET_SNAPSHOT: an ERET refreshes the snapshot that the unarmed
     * exception_return breakpoint no longer does (writer site 5). */
    if (SNAP_NATIVE_CALLS && !stop &&
        (native_call_snapshot_required(esr,native->calls!=native_before) ||
         (SNAP_ERET_SNAPSHOT && (esr>>26)==0x1a)))
        native_exception_snapshot(c);
#if SNAP_YOGA_TRACE
    if (first_trap && out_ptr) xnuboot_yoga_trace(out_ptr, 55);
#endif
    stop=runtime_leave(c,stop);
#if SNAP_YOGA_TRACE
    if (first_trap && out_ptr) xnuboot_yoga_trace(out_ptr, 56);
#endif
#if SNAP_ATTR_CLEAN_DEFER
    attr_clean_flush(c);   /* D1: off the token, before this vCPU resumes, stop or not */
#endif
#if SNAP_MULTIPAGE_FAST
    multipage_preclean_clear(c);   /* P2: no pre-clean outlives its trap */
#endif
#if SNAP_YOGA_TRACE
    if (first_trap && out_ptr) xnuboot_yoga_trace(out_ptr, 57);
#endif
    /* The new CPU needs this lock to install its register state. Wait only
     * after release, and bound the wait without discarding its reservation. */
    stop = stop || secondary_wait_entry(c);
#if SNAP_YOGA_TRACE
    if (first_trap && out_ptr) xnuboot_yoga_trace(out_ptr, 58);
#endif
    /* A peer can request stop while this CPU owns the service lock. Preserve
     * its final return frame instead of falling back to an older last_exc.
     * For emulated instructions *elr is the prospective resume PC. Existing
     * terminal/panic snapshots remain authoritative and are not overwritten. */
    if (stop && !vcpu_of(c)->async_captured) {
        fill_regs(&vcpu_of(c)->async_regs, frame, esr, *elr, 0);
        vcpu_of(c)->async_captured = 1;
    }
#if SNAP_YOGA_TRACE
    if (out_ptr) {
        uint64_t hcr;
        __asm__ volatile("mrs %0, hcr_el2" : "=r"(hcr));
        xnuboot_yoga_trace(out_ptr, 0x6000 | (hcr & 0x3F));
        /* Single-step arm/clear: PSTATE.SS comes back from SPSR on ERET, and the
         * MDSCR.SS write is ignored while the OS Lock is set. Both have to be
         * clear before the guest resumes, so read them back here. */
        uint64_t mdscr_exit;
        __asm__ volatile("mrs %0, mdscr_el1" : "=r"(mdscr_exit));
        xnuboot_yoga_trace(out_ptr, 0xC300 | (mdscr_exit & 0x7));
    }
#endif
#if SNAP_YOGA_PC_SAMPLES
    if (sample_cpu) c->yoga_sync_ticks += service_profile_clock() - sync_start;
#endif
    return stop;
}

#if SNAP_ROOT_CACHE_WIDE
/* Every executor has quiesced: refresh struct context's define-free root
 * cache fields from the live state for host readers (slots 0-63 only; slot
 * 64 and above are visible nowhere else). compat/root-wide.h W8. */
static void root_ext_mirror(struct context *c)
{
    const struct sptm_root_state *s=&c->user_roots;
    struct sptm_root_state_compat *h=&c->user_roots_host;
    for(unsigned n=0;n<SPTM_ROOT_CPUS;n++) {h->active[n]=s->active[n];h->sprr[n]=s->sprr[n];}
    for(unsigned i=0;i<SPTM_ROOT_CACHE_COMPAT;i++)h->cache[i]=s->cache[i];
    h->switches=s->switches;h->user_switches=s->user_switches;h->kernel_switches=s->kernel_switches;
    h->builds=s->builds;h->invalidations=s->invalidations;
    const struct native_shared *ns=&UNS(c);struct native_shared_compat *nh=&c->native_shared_host;
    nh->live=ns->live;nh->created=ns->created;nh->freed=ns->freed;nh->stores=ns->stores;
    nh->linked=ns->linked;nh->unlinked=ns->unlinked;nh->errors=ns->errors;nh->full=ns->full;nh->stale=ns->stale;
    for(unsigned g=0;g<NATIVE_SHARED_GROUPS;g++) {
        const struct native_shared_group *a=&ns->group[g];struct native_shared_group_compat *b=&nh->group[g];
        b->guest=a->guest;b->shared=a->shared;b->va=a->va;b->leaves=a->leaves;b->slots=a->slots.w[0];
        for(unsigned q=0;q<NATIVE_SHARED_PAGES;q++)b->pages[q]=a->pages[q];
    }
    for(unsigned i=0;i<NATIVE_SHARED_INDEX;i++)nh->index[i]=ns->index[i];
    for(unsigned i=0;i<SPTM_ROOT_CACHE_COMPAT;i++) {
        c->user_views[i]=UVIEWS(c)[i];c->root_stamp[i]=USTAMPS(c)[i];
        c->inactive_mirror.budget[i]=UBUDGETS(c)[i];
    }
}
#endif
#if SNAP_TXM_ASPACE_WIDE
/* Every executor has quiesced: refresh the define-free 512-slot TXM registry
 * for host readers. Slots 512 and above are only in the live pages; count is
 * the live high-water mark and may exceed 512 (compat/txm.h A3). */
static void txm_ext_mirror(struct context *c)
{
    const struct txm_registry *r=TXM_REG(c);
    struct txm_registry_compat *h=&c->txm_registry_host;
    for(unsigned i=0;i<TXM_ASPACE_LIMIT_COMPAT;i++) {
        h->root[i]=r->root[i];h->asid[i]=r->asid[i];h->shared[i]=r->shared[i];
        h->region_start[i]=r->region_start[i];h->region_end[i]=r->region_end[i];
        h->bound_shared[i]=r->bound_shared[i];
    }
    h->count=r->count;h->region_sets=r->region_sets;
    h->bindings=r->bindings;h->unbindings=r->unbindings;
}
#endif
