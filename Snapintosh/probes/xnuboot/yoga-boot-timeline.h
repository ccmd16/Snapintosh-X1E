/* SPDX-License-Identifier: MIT */
#pragma once
#include <stdint.h>

#if SNAP_YOGA_BOOT_EC
#include "service-profile.h"
#define YOGA_BOOT_TIMELINE_MAGIC UINT64_C(0x324d4954544f4f42) /* BOOTTIM2 */
#else
#define YOGA_BOOT_TIMELINE_MAGIC UINT64_C(0x314d4954544f4f42) /* BOOTTIM1 */
#endif
#define YOGA_BOOT_TIMELINE_PERIOD 15u
#define YOGA_BOOT_TIMELINE_ROWS 32u

struct yoga_boot_sample {
    uint64_t elapsed, acquisitions, hold, iabort_wait, iabort_hold, endpoint_hold;
    uint64_t update_entries, tlbi, reads, read_ticks, writes, write_ticks;
#if SNAP_YOGA_BOOT_EC
    uint64_t undef_hold, hvc_hold, sysreg_hold, dabort_hold, step_hold;
#endif
};

#if SNAP_YOGA_BOOT_EC
/* Called with the global token held. Only completed hold counters are read. */
static inline void yoga_boot_add_ec(struct yoga_boot_sample *sample,
                                    const struct service_profile *cpu)
{
    sample->undef_hold += cpu->buckets[0x00].hold_ticks;
    sample->hvc_hold += cpu->buckets[0x16].hold_ticks;
    sample->sysreg_hold += cpu->buckets[0x18].hold_ticks;
    sample->dabort_hold += cpu->buckets[0x24].hold_ticks + cpu->buckets[0x25].hold_ticks;
    sample->step_hold += cpu->buckets[0x32].hold_ticks + cpu->buckets[0x33].hold_ticks;
}
#endif

struct yoga_boot_timeline {
    uint64_t start, period, next, count;
    uint64_t reads, read_ticks, writes, write_ticks;
    struct yoga_boot_sample rows[YOGA_BOOT_TIMELINE_ROWS];
};

static inline void yoga_boot_timeline_arm(struct yoga_boot_timeline *t, uint64_t now, uint64_t hz)
{
    t->start = now;
    t->period = hz * YOGA_BOOT_TIMELINE_PERIOD;
    t->next = now + t->period;
}

static inline struct yoga_boot_sample *yoga_boot_timeline_sample(struct yoga_boot_timeline *t,
                                                                 uint64_t now)
{
    if (!t->period || t->count >= YOGA_BOOT_TIMELINE_ROWS || (int64_t)(now - t->next) < 0)
        return 0;
    uint64_t elapsed = now - t->start;
    /* Sample at the next real completion if the token was busy at a deadline. */
    t->next = now + t->period - elapsed % t->period;
    struct yoga_boot_sample *sample = &t->rows[t->count++];
    *sample = (struct yoga_boot_sample){
        .elapsed = elapsed, .reads = t->reads, .read_ticks = t->read_ticks,
        .writes = t->writes, .write_ticks = t->write_ticks,
    };
    return sample;
}
