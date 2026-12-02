/* SPDX-License-Identifier: MIT */
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#include "yoga-metal-stage.h"

int main(void)
{
    uint8_t tail[YOGA_METAL_DATA_BYTES + 64] = {0};
    memset(tail + YOGA_METAL_DATA_BYTES, 0xa5, 64);
    yoga_metal_copy(tail, yoga_metal_script, YOGA_METAL_SCRIPT_BYTES);
    yoga_display_probe_seed(tail);
    assert(!memcmp(tail, yoga_metal_script, YOGA_METAL_SCRIPT_BYTES));
    assert(!memcmp(tail + YOGA_DISPLAY_PROBE_OFFSET, yoga_display_probe, YOGA_DISPLAY_PROBE_BYTES));
    for (size_t i = YOGA_METAL_SCRIPT_BYTES; i < YOGA_DISPLAY_PROBE_OFFSET; ++i)
        assert(tail[i] == 0);
    for (size_t i = YOGA_DISPLAY_PROBE_OFFSET + YOGA_DISPLAY_PROBE_BYTES; i < YOGA_METAL_DATA_BYTES; ++i)
        assert(tail[i] == 0);
    for (size_t i = YOGA_METAL_DATA_BYTES; i < sizeof(tail); ++i)
        assert(tail[i] == 0xa5);
    puts("PASS exact signed display probe bytes, script separation, padding and tail bounds");
}
