/* SPDX-License-Identifier: MIT */
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "yoga-metal-stage.h"

static void feed(struct q1n1_console_view *view, struct yoga_metal_stage *state, const char *text)
{
    uint8_t *ring = (void *)(uintptr_t)view->out_base;
    while (*text)
        ring[view->out_produced++ & (view->out_size - 1)] = (uint8_t)*text++;
    yoga_metal_poll(state, view);
}

int main(int argc, char **argv)
{
    assert(argc == 2);
    FILE *output = fopen(argv[1], "wb");
    assert(output);
    uint8_t *tail = calloc(1, 1 << 20);
    assert(tail);
    uint8_t ring[128] = {0}, input[1024] = {0};
    struct yoga_metal_stage state = {.tail = tail};
    struct q1n1_console_view view = {
        .out_base = (uintptr_t)ring, .out_size = sizeof(ring),
        .in_base = (uintptr_t)input, .in_room = sizeof(input),
    };
    memset(tail + 251 * 4096, 0xa5, 5 * 4096);
    yoga_metal_copy(tail, yoga_metal_script, YOGA_METAL_SCRIPT_BYTES);
    yoga_metal_poll(&state, &view);
    assert(state.sent && view.in_fill && input[view.in_fill - 1] == '\r');
    view.in_fill = 0;
    feed(&view, &state, "YOGA_MEDIA_REQUEST:01\r\n");
    feed(&view, &state, "YOGA_A7XX_INSTALLED\r\n");
    assert(!state.chunks && !state.installed);

    size_t remain = YOGA_METAL_ARCHIVE_BYTES;
    for (unsigned i = 0; i < YOGA_METAL_CHUNKS; ++i) {
        char index[16];
        snprintf(index, sizeof(index), "%02u\n", i);
        feed(&view, &state, "YOGA_MEDIA_REQUEST:");
        assert(state.chunks == i);
        feed(&view, &state, index);
        assert(state.chunks == i + 1);
        assert(!memcmp(tail + YOGA_METAL_CONTROL_BYTES, index, 2));
        feed(&view, &state, "YOGA_MEDIA_REQUEST:");
        feed(&view, &state, index);
        assert(state.chunks == i + 1);
        size_t bytes = remain < YOGA_METAL_CHUNK_BYTES ? remain : YOGA_METAL_CHUNK_BYTES;
        assert(fwrite(tail + YOGA_METAL_DATA_BYTES, 1, bytes, output) == bytes);
        for (size_t j = bytes; j < (bytes + 4095) / 4096 * 4096; ++j)
            assert(!tail[YOGA_METAL_DATA_BYTES + j]);
        remain -= bytes;
    }
    assert(!fclose(output));
    assert(!remain);
    assert(!memcmp(tail, yoga_metal_script, YOGA_METAL_SCRIPT_BYTES));
    for (size_t i = 251 * 4096; i < 1 << 20; ++i)
        assert(tail[i] == 0xa5);
    feed(&view, &state, "YOGA_A7XX_INSTALLED\r\n");
    assert(state.installed && !state.failed);
    free(tail);
    puts("PASS framed requests, duplicate rejection, exact archive ranges and backup GPT preservation");
}