/* SPDX-License-Identifier: MIT */
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "yoga-single-user.h"

static void publish(struct q1n1_console_view *view, const char *text)
{
    uint8_t *ring = (void *)(uintptr_t)view->out_base;
    while (*text)
        ring[view->out_produced++ & (view->out_size - 1)] = (uint8_t)*text++;
}

int main(void)
{
    struct yoga_single_user state = {.next_ticks = 30};
    uint8_t ring[128] = {0};
    char stage[1024] = {0};
    struct q1n1_console_view view = {
        .magic = Q1N1_CONSOLE_VIEW_MAGIC, .version = Q1N1_CONSOLE_VIEW_VERSION,
        .out_base = (uintptr_t)ring, .out_size = sizeof(ring),
        .in_base = (uintptr_t)stage, .in_size = sizeof(stage), .in_room = sizeof(stage),
    };
    publish(&view, "YOGA_SU_READY uid=0\n");
    assert(!yoga_single_user_poll(&state, &view, 29, 1) && !state.ready && !view.in_fill);
    view.in_room = 1;
    assert(!yoga_single_user_poll(&state, &view, 30, 1) && !state.attempts);
    view.in_room = sizeof(stage);
    assert(!yoga_single_user_poll(&state, &view, 30, 1) && state.attempts == 1);
    assert(view.in_fill > 0 && stage[view.in_fill - 1] == '\r');
    assert(!strstr(stage, "YOGA_SU_READY uid=0"));
    view.in_fill = 0;
    publish(&view, stage);
    assert(!yoga_single_user_poll(&state, &view, 44, 1) && !state.ready && !view.in_fill);
    while ((view.out_produced & (sizeof(ring) - 1)) != sizeof(ring) - 5)
        publish(&view, ".");
    publish(&view, "YOGA_SU");
    assert(!yoga_single_user_poll(&state, &view, 44, 1));
    publish(&view, "_READY uid=0\n");
    assert(yoga_single_user_poll(&state, &view, 44, 1) == 1 && state.ready && !view.in_fill);
    view.out_size = 33;
    assert(yoga_single_user_poll(&state, &view, 45, 1) == Q1N1_CALL_E_ARGS);
    puts("PASS console identity check, echo rejection, ring wrap and invalid view");
}