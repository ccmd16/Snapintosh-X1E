#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Stage the Yoga single-user CDC experiment without changing other EFI profiles."""
from pathlib import Path
from shutil import copyfile

out = Path(__file__).resolve().parent
root = out.parents[1]
uefi = root / "q1n1/platform/uefi"
probe = out.parent / "yoga-com-probe-v3"
generated = out / "generated"
generated.mkdir(exist_ok=True)
for name in ("usb1-device.c", "yoga-com-route.h"):
    copyfile(probe / name, generated / name)


def edit(text, source, old, new):
    if text.count(old) != 1:
        raise ValueError(f"{source}: expected one copy of {old!r}")
    return text.replace(old, new, 1)


def derive(name, *edits):
    text = (uefi / name).read_text(encoding="utf-8-sig")
    for old, new in edits:
        text = edit(text, name, old, new)
    (generated / name).write_text(text)


derive(
    "yoga-usb-console.h",
    ('#include "call-service.h"', '#include "call-service.h"\n#include "usb1-device.h"'),
    ("    YOGA_CDC_RETRY_COUNT_SHIFT = 8,",
     """    YOGA_CDC_HOST_ATTEMPT = 1u << 4,
    YOGA_CDC_HOST_ACQUIRED = 1u << 5,
    YOGA_CDC_ECHO_OBSERVED = 1u << 6,
    YOGA_CDC_RETRY_COUNT_SHIFT = 8,"""),
    ("    struct qdwc3 device;",
     """    struct qdwc3 device;
    struct usb1_device host;
    uint64_t next_shell_notice;
    unsigned echo_match, echo_seen;"""),
    ("void yoga_usb_console_stop(struct yoga_usb_console *);",
     """static inline struct qdwc3 *yoga_usb_console_backend(struct yoga_usb_console *s)
{
    return s->start_flags & YOGA_CDC_HOST_ATTEMPT ? &s->host.usb : &s->device;
}

void yoga_usb_console_shell_notice(struct yoga_usb_console *, uint64_t now, uint64_t hz);
void yoga_usb_console_stop(struct yoga_usb_console *);"""),
)

derive(
    "qcom-dwc3.h",
    ("int qdwc3_ready(const struct qdwc3 *d, unsigned pipe);",
     """int qdwc3_ready(const struct qdwc3 *d, unsigned pipe);
size_t yoga_single_user_cdc_write(struct qdwc3 *d, const uint8_t *buffer, size_t count);"""),
)
derive(
    "qcom-dwc3.c",
    ("""size_t qdwc3_write(struct qdwc3 *d, unsigned pipe, const uint8_t *buffer, size_t count)
{
    if (pipe >= QDWC3_PIPES || !d->pipe[pipe].ready) return 0;
    size_t n = ring_write(&d->pipe[pipe].device2host, buffer, count);
    start_bulk_in(d, pipe);
    return n;
}""",
     """static size_t submit_in(struct qdwc3 *d, unsigned pipe, const uint8_t *buffer, size_t count)
{
    size_t n = ring_write(&d->pipe[pipe].device2host, buffer, count);
    start_bulk_in(d, pipe);
    return n;
}
size_t qdwc3_write(struct qdwc3 *d, unsigned pipe, const uint8_t *buffer, size_t count)
{
    if (pipe >= QDWC3_PIPES || !d->pipe[pipe].ready) return 0;
    return submit_in(d, pipe, buffer, count);
}
size_t yoga_single_user_cdc_write(struct qdwc3 *d, const uint8_t *buffer, size_t count)
{
    if (!d->stats.configured || !d->stats.address) return 0;
    return submit_in(d, 0, buffer, count);
}"""),
)

usb = (uefi / "yoga-usb-console.c").read_text(encoding="utf-8-sig")
start_observe = usb.index("static void observe_shell(")
end_observe = usb.index("void yoga_usb_console_start(", start_observe)
usb = usb[:start_observe] + usb[end_observe:]
usb = edit(usb, "yoga-usb-console.c", """    /* A host controller may own the boot drive. Never write in host or OTG mode. */
    if (((s->start_gctl >> 12) & 3u) != 2) {""",
"""    const uint32_t role = (s->start_gctl >> 12) & 3u;
    if (role == 1) {
        s->start_flags |= YOGA_CDC_HOST_ATTEMPT;
        s->init_rc = usb1_device_start(&s->host, YOGA_CDC_BASE, dma, QDWC3_ARENA_SIZE);
        if (s->init_rc) {
            s->status = s->init_rc == -3 || s->init_rc == -5 ? YOGA_CDC_WRONG_ROLE : YOGA_CDC_INIT_FAILED;
        } else {
            s->start_flags |= YOGA_CDC_HOST_ACQUIRED;
            s->active = 1;
            s->status = YOGA_CDC_ACTIVE;
        }
        return;
    }
    if (role != 2) {""")
usb = edit(usb, "yoga-usb-console.c", """    qdwc3_stop(&s->device);
    qdwc3_wr(YOGA_CDC_QSCRATCH + HS_PHY_CTRL, s->hs);
    qdwc3_wr(YOGA_CDC_QSCRATCH + SS_PHY_CTRL, s->ss);""",
"""    if (s->start_flags & YOGA_CDC_HOST_ACQUIRED) {
        usb1_device_stop(&s->host);
    } else {
        qdwc3_stop(&s->device);
        qdwc3_wr(YOGA_CDC_QSCRATCH + HS_PHY_CTRL, s->hs);
        qdwc3_wr(YOGA_CDC_QSCRATCH + SS_PHY_CTRL, s->ss);
    }""")
poll = usb.index("void yoga_usb_console_poll(")
usb = usb[:poll] + r'''static void observe_echo(struct yoga_usb_console *s, const uint8_t *bytes, size_t count)
{
    static const uint8_t prefix[] = "YOGA_SU_CDC_PASS uid=0 nonce=";
    const unsigned prefix_end = sizeof(prefix) - 1;
    const unsigned nonce_end = prefix_end + 16;
    if (!s->bytes_in || s->echo_seen) return;

    for (size_t i = 0; i < count; i++) {
        const uint8_t byte = bytes[i];
        const unsigned matched = s->echo_match;
        if (matched < prefix_end && prefix[matched] == byte) {
            s->echo_match++;
        } else if (matched >= prefix_end && matched < nonce_end &&
                   ((byte >= '0' && byte <= '9') || (byte >= 'a' && byte <= 'f'))) {
            s->echo_match++;
        } else if ((matched == nonce_end || matched == nonce_end + 1) && byte == '\r') {
            s->echo_match = nonce_end + 1;
        } else if ((matched == nonce_end || matched == nonce_end + 1) && byte == '\n') {
            s->echo_seen = 1;
            return;
        } else {
            s->echo_match = byte == prefix[0];
        }
    }
}

void yoga_usb_console_shell_notice(struct yoga_usb_console *s, uint64_t now, uint64_t hz)
{
    static const uint8_t ready[] = "\r\nYOGA_SU_CDC_READY uid=0\r\n";
    if (!s->active || !s->ready || !s->shell_ready || s->echo_seen || now < s->next_shell_notice)
        return;

    struct qdwc3 *device = yoga_usb_console_backend(s);
    const struct qdwc3_ring *tx = &device->pipe[CDC_PIPE].device2host;
    if (tx->size - (tx->head - tx->tail) < sizeof(ready) - 1) return;
    if (yoga_single_user_cdc_write(device, ready, sizeof(ready) - 1) == sizeof(ready) - 1)
        s->next_shell_notice = now + hz / 2;
}

void yoga_usb_console_poll(struct yoga_usb_console *s, struct q1n1_console_view *v, int input_enabled)
{
    if (!s->active) return;
    if (!usb_clocks_on() || !peripheral_mode()) {
        s->active = s->ready = 0;
        s->status = YOGA_CDC_LOST;
        return;
    }
    struct qdwc3 *device = yoga_usb_console_backend(s);
    qdwc3_poll(device);
    if (device->stats.command_failures || device->stats.dma_mismatch) {
        yoga_usb_console_stop(s);
        s->status = YOGA_CDC_LOST;
        return;
    }
    if (!v || v->magic != Q1N1_CONSOLE_VIEW_MAGIC || v->version != Q1N1_CONSOLE_VIEW_VERSION ||
        !v->out_base || !v->out_size || v->out_size > 0x20000 || (v->out_size & (v->out_size - 1)) ||
        !v->in_base || v->in_size != 1024 || v->in_fill > v->in_room || v->in_room > v->in_size ||
        s->cursor > v->out_produced) return;

    struct qdwc3_ring *rx = &device->pipe[CDC_PIPE].host2device;
    struct qdwc3_ring *tx = &device->pipe[CDC_PIPE].device2host;
    if (s->resets != device->stats.resets || s->disconnects != device->stats.disconnects) {
        s->resets = device->stats.resets;
        s->disconnects = device->stats.disconnects;
        rx->tail = rx->head;
        tx->tail = tx->head;
        s->next_shell_notice = 0;
        s->echo_match = 0;
        s->ready = 0;
    }
    if (!device->stats.configured || !device->stats.address || qdwc3_link_down(device)) {
        rx->tail = rx->head;
        s->ready = 0;
        return;
    }
    s->ready = 1;
    if (!input_enabled || !s->shell_ready) {
        rx->tail = rx->head;
    } else {
        uint8_t *in = (void *)(uintptr_t)v->in_base;
        size_t n = qdwc3_read(device, CDC_PIPE, in + v->in_fill, v->in_room - v->in_fill);
        v->in_fill += n;
        s->bytes_in += n;
    }

    static const uint8_t gap[] = "\r\n[YOGA CDC: console ring wrapped]\r\n";
    uint64_t pending = v->out_produced - s->cursor;
    if (pending > v->out_size) {
        if (tx->size - (tx->head - tx->tail) < sizeof(gap) - 1) return;
        yoga_single_user_cdc_write(device, gap, sizeof(gap) - 1);
        s->skipped += pending - v->out_size;
        s->cursor = v->out_produced - v->out_size;
        s->echo_match = 0;
        pending = v->out_size;
    }
    const uint8_t *out = (const void *)(uintptr_t)v->out_base;
    for (size_t budget = POLL_BYTES; pending && budget;) {
        size_t start = s->cursor & (v->out_size - 1);
        size_t count = v->out_size - start;
        if (count > pending) count = pending;
        if (count > budget) count = budget;
        size_t accepted = yoga_single_user_cdc_write(device, out + start, count);
        observe_echo(s, out + start, accepted);
        s->cursor += accepted;
        s->bytes_out += accepted;
        if (accepted != count) break;
        pending -= accepted;
        budget -= accepted;
    }
}
'''
(generated / "yoga-usb-console.c").write_text(usb)
