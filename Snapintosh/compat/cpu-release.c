/* SPDX-License-Identifier: MIT */
#include "cpu.h"
#include "cpu-release.h"
int guest_cpu_release_write(struct guest_cpu_release *s,uint64_t allowed,
    uint64_t offset,unsigned width,uint64_t value,
    int (*launch)(void *,unsigned),void *context)
{
    if (!s || !launch || width!=4 || !allowed || (allowed&~GUEST_CPU_SECONDARY_MASK) ||
        (s->armed&~allowed) || (s->issued&~s->armed) ||
        (offset!=4 && offset!=8 && offset!=12 && offset!=16)) return 0;
    if (!value) return 1; /* the stock loop also writes zero to an idle cluster */
    if (value&(value-1)) return 0;
    /* Global bitmap (+4) is packed across clusters; cluster registers are
     * local bitmaps: +8 selects cluster 0 (E0..E3), +12 selects cluster 1
     * (P0..P1 on 6-core t8140, P0..P3 on 12-core t6041), +16 selects
     * cluster 2 (P0..P3 on 12-core t6041, global bits 10..13 -> slots 8..11). */
    uint64_t global=value;
    if (offset==4) {
        if (GUEST_CPU_COUNT>=12 && (value&UINT64_C(0x3c00)))
            global=value>>2;
    } else if (offset==8) {
        if (value&~UINT64_C(0xf)) return 0;
    } else if (offset==12) {
        uint64_t c1_mask = GUEST_CPU_COUNT > 6 ? UINT64_C(0xf) : UINT64_C(0x3);
        if (value&~c1_mask) return 0;
        global=value<<4;
    } else if (offset==16) {
        if (GUEST_CPU_COUNT<12 || (value&~UINT64_C(0xf))) return 0;
        global=value<<8;
    }
    if (global&~allowed) return 0;
    if (offset==4) { s->armed|=global;return 1; }
    if (!(s->armed&global) || (s->issued&global)) return 0;
    unsigned slot=(unsigned)__builtin_ctzll(global);
    if (!launch(context,slot)) return 0;
    s->issued|=global;
    return 1;
}
