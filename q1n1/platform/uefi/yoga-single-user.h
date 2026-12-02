/* SPDX-License-Identifier: MIT */
#pragma once

#include "call-service.h"

struct yoga_single_user {
    uint64_t cursor, next_ticks, polls, attempts;
    unsigned matched, ready;
};

/* Use the existing console view. The only input this probe can send is a
 * fixed identity check. The success marker cannot come from terminal echo. */
static inline uint64_t yoga_single_user_poll(struct yoga_single_user *state,
                                             struct q1n1_console_view *view,
                                             uint64_t now, uint64_t hz)
{
    static const char marker[] = "YOGA_SU_READY uid=0";
    static const char command[] = "printf 'YOGA_SU_%s uid=%s\\n' READY \"$(/usr/bin/id -u)\"\r";
    if (!view || view->magic != Q1N1_CONSOLE_VIEW_MAGIC ||
        view->version != Q1N1_CONSOLE_VIEW_VERSION || !view->out_base ||
        !view->out_size || view->out_size > 0x20000 ||
        (view->out_size & (view->out_size - 1)) || !view->in_base ||
        view->in_size != 1024 || view->in_room > view->in_size || view->in_fill ||
        !hz || state->cursor > view->out_produced)
        return Q1N1_CALL_E_ARGS;

    state->polls++;
    const uint8_t *ring = (const void *)(uintptr_t)view->out_base;
    const uint64_t mask = view->out_size - 1;
    if (view->out_produced - state->cursor > view->out_size) {
        state->cursor = view->out_produced - view->out_size;
        state->matched = 0;
    }
    while (state->cursor < view->out_produced && !state->ready) {
        uint8_t byte = ring[state->cursor++ & mask];
        state->matched = byte == (uint8_t)marker[state->matched] ? state->matched + 1 :
                         byte == (uint8_t)marker[0];
        if (state->matched == sizeof(marker) - 1) {
            state->matched = 0;
            state->ready = state->attempts != 0;
        }
    }
    if (state->ready) return 1;
    if (state->attempts >= 12 || now < state->next_ticks || view->in_room < sizeof(command) - 1)
        return 0;

    uint8_t *input = (void *)(uintptr_t)view->in_base;
    for (unsigned i = 0; i < sizeof(command) - 1; ++i) input[i] = (uint8_t)command[i];
    view->in_fill = sizeof(command) - 1;
    state->attempts++;
    state->next_ticks = now + 15 * hz;
    return 0;
}
