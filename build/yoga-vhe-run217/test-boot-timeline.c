/* SPDX-License-Identifier: MIT */
#include <assert.h>
#include <stdio.h>
#include "service-profile.h"
#include "yoga-boot-timeline.h"

static void check_service_profile(void)
{
    struct service_sub_profile sub = {0};
    struct service_profile cpu = {0};
    assert(sizeof(sub) == 960);
    for (unsigned slot = 0; slot < 12; ++slot) {
        service_profile_begin(&cpu, 100, SERVICE_SUB_CATEGORY);
        service_sub_tag(&sub, slot, SERVICE_SUB_ENDPOINT + slot);
        service_profile_wait_done(&cpu, 104, 1, 1);
        service_profile_end(&cpu, 119);
        service_sub_charge(&sub, slot, &cpu, 1);
        const struct service_profile_bucket *b = &sub.buckets[SERVICE_SUB_ENDPOINT + slot];
        assert(b->entries == 1 && b->wait_ticks == 4 && b->hold_ticks == 15);
        assert(sub.current[slot] == SERVICE_SUB_OTHER);
    }
    assert(cpu.acquired == 12 && cpu.hold_ticks == 180);
}

int main(void)
{
    struct yoga_boot_timeline t = {0};
    assert(!yoga_boot_timeline_sample(&t, 100));
    yoga_boot_timeline_arm(&t, 100, 1);
    assert(!yoga_boot_timeline_sample(&t, 114));
    t.reads = 3;
    t.read_ticks = 7;
    t.writes = 2;
    t.write_ticks = 4;
    const struct yoga_boot_sample *first = yoga_boot_timeline_sample(&t, 115);
    assert(first && first->elapsed == 15 && first->reads == 3 && first->read_ticks == 7);
    assert(first->writes == 2 && first->write_ticks == 4);
    assert(!yoga_boot_timeline_sample(&t, 115));
    const struct yoga_boot_sample *late = yoga_boot_timeline_sample(&t, 159);
    assert(late && late->elapsed == 59 && t.count == 2);
    assert(!yoga_boot_timeline_sample(&t, 159));
    while (t.count < YOGA_BOOT_TIMELINE_ROWS)
        assert(yoga_boot_timeline_sample(&t, t.next));
    assert(!yoga_boot_timeline_sample(&t, t.next));
    struct yoga_boot_timeline wrap = {0};
    yoga_boot_timeline_arm(&wrap, UINT64_MAX - 10, 1);
    assert(!yoga_boot_timeline_sample(&wrap, 3));
    assert(yoga_boot_timeline_sample(&wrap, 4)->elapsed == 15);
    check_service_profile();
#if SNAP_YOGA_BOOT_EC
    struct yoga_boot_sample ec = {0};
    struct service_profile cpu = {0};
    cpu.buckets[0x00].hold_ticks = 1;
    cpu.buckets[0x16].hold_ticks = 2;
    cpu.buckets[0x18].hold_ticks = 3;
    cpu.buckets[0x24].hold_ticks = 4;
    cpu.buckets[0x25].hold_ticks = 5;
    cpu.buckets[0x32].hold_ticks = 6;
    cpu.buckets[0x33].hold_ticks = 7;
    yoga_boot_add_ec(&ec, &cpu);
    yoga_boot_add_ec(&ec, &cpu);
    assert(sizeof(ec) == 136 && ec.undef_hold == 2 && ec.hvc_hold == 4 && ec.sysreg_hold == 6);
    assert(ec.dabort_hold == 18 && ec.step_hold == 26);
    puts("PASS v2 EC hold totals and 136-byte report stride");
#endif
    puts("PASS Yoga boot timeline deadlines, missed intervals, stop, wrap and twelve-CPU subclass accounting");
}
