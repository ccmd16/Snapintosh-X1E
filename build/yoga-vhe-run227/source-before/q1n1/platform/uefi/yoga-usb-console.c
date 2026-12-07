/* SPDX-License-Identifier: MIT */
#include "yoga-usb-console.h"

enum {
    GCTL = 0xc110, GSNPSID = 0xc120,
    HS_PHY_CTRL = 0x10, SS_PHY_CTRL = 0x30,
    CDC_PIPE = 0, POLL_BYTES = 2048,
};

static uint32_t core(unsigned offset) { return qdwc3_rd(YOGA_CDC_BASE + offset); }

static int usb_clocks_on(void)
{
    const uint32_t power = qdwc3_rd(YOGA_CDC_GCC_PAGE + 0x08);
    const uint32_t master = qdwc3_rd(YOGA_CDC_GCC_PAGE + 0x18);
    const uint32_t bus = qdwc3_rd(YOGA_CDC_GCC_PAGE + 0x8c);
    return (power & ((1u << 16) | (1u << 15))) == (1u << 16) &&
           !((master | bus) & (1u << 31)) && master && bus;
}

static int valid_dwc3_id(uint32_t id)
{
    return (id >> 16) == 0x5533 || (id >> 16) == 0x3331;
}

#if SNAPBOOT_YOGA_USB_ROLE_TRACE
static struct snap_usblog_usb_role_sample sample_role(int clocks_on, uint32_t gctl, uint32_t id)
{
    struct snap_usblog_usb_role_sample s = {.flags = SNAP_ROLE_SAMPLED};
    if (!clocks_on) return s;
    s.flags |= SNAP_ROLE_CLOCKS_ON;
    s.gctl = gctl;
    s.gsnpsid = id;
    if (!valid_dwc3_id(id)) return s;
    s.flags |= SNAP_ROLE_CORE_VALID;
    s.gsts = core(0xc118);
    s.hs_phy_ctrl = qdwc3_rd(YOGA_CDC_QSCRATCH + HS_PHY_CTRL);
    s.ss_phy_ctrl = qdwc3_rd(YOGA_CDC_QSCRATCH + SS_PHY_CTRL);
    if (((gctl >> 12) & 3u) != 1) return s;

    /* Match the read-only xHCI presence check used by the USB log writer. */
    const uint32_t cap = core(0);
    const uint32_t caplen = cap & 0xffu, version = cap >> 16;
    if (caplen < 0x20u || caplen > 0x80u || (caplen & 3u) ||
        version < 0x0100u || version > 0x0120u) return s;
    const uint32_t ports = core(4) >> 24;
    if (!ports || ports > 16u) return s;
    s.flags |= SNAP_ROLE_PORTSC_VALID;
    for (unsigned i = 0; i < ports; ++i) {
        const uint32_t value = core(caplen + 0x400u + i * 0x10u);
        if (i < 2) s.portsc[i] = value;
        if (value & 1u) s.flags |= SNAP_ROLE_HOST_CONNECTED;
    }
    return s;
}

void yoga_usb_console_sample_first_sync(struct yoga_usb_console *s)
{
    const int clocks_on = usb_clocks_on();
    s->role_trace.magic = SNAP_USBLOG_USB_ROLE_TRACE_MAGIC;
    s->role_trace.first_sync = sample_role(clocks_on, clocks_on ? core(GCTL) : 0,
                                            clocks_on ? core(GSNPSID) : 0);
}

static void record_role_attempt(struct yoga_usb_console *s, int clocks_on)
{
    struct snap_usblog_usb_role_trace *trace = &s->role_trace;
    trace->magic = SNAP_USBLOG_USB_ROLE_TRACE_MAGIC;
    trace->last = sample_role(clocks_on, s->start_gctl, s->start_gsnpsid);
    if (!trace->attempts++) trace->arm = trace->last;
    if (trace->last.flags & SNAP_ROLE_CORE_VALID)
        trace->roles_seen |= 1u << ((trace->last.gctl >> 12) & 3u);
    if (!clocks_on) trace->clocks_off++;
    if (trace->last.flags & SNAP_ROLE_HOST_CONNECTED) trace->host_connected++;
}
#endif

static int peripheral_mode(void) { return ((core(GCTL) >> 12) & 3u) == 2; }

static void observe_shell(struct yoga_usb_console *s, const struct q1n1_console_view *v)
{
    static const char marker[] = "YOGA_USB_SHELL_READY";
    if (s->shell_ready || s->shell_cursor > v->out_produced) return;
    if (v->out_produced - s->shell_cursor > v->out_size) {
        s->shell_cursor = v->out_produced - v->out_size;
        s->shell_matched = 0;
    }
    const uint8_t *out = (const void *)(uintptr_t)v->out_base;
    for (unsigned budget = POLL_BYTES; budget && s->shell_cursor < v->out_produced; --budget) {
        uint8_t byte = out[s->shell_cursor++ & (v->out_size - 1)];
        s->shell_matched = byte == (uint8_t)marker[s->shell_matched] ? s->shell_matched + 1 :
                           byte == marker[0];
        if (s->shell_matched == sizeof(marker) - 1) {
            s->shell_ready = 1;
            return;
        }
    }
}

void yoga_usb_console_start(struct yoga_usb_console *s, uint8_t *dma)
{
    if (!dma || s->status != YOGA_CDC_UNAVAILABLE) return;
    s->status = YOGA_CDC_CLOCKS_OFF;
    s->start_flags = 0;
    const int clocks_on = usb_clocks_on();
    if (clocks_on) {
        s->start_gctl = core(GCTL);
        s->start_gsnpsid = core(GSNPSID);
        s->start_flags = YOGA_CDC_START_REGS_VALID;
    }
#if SNAPBOOT_YOGA_USB_ROLE_TRACE
    record_role_attempt(s, clocks_on);
#endif
    if (!clocks_on) return;
    /* A host controller may own the boot drive. Never write in host or OTG mode. */
    if (((s->start_gctl >> 12) & 3u) != 2) {
        s->status = YOGA_CDC_WRONG_ROLE;
        return;
    }
    const uint32_t id = s->start_gsnpsid;
    if (!valid_dwc3_id(id)) {
        s->status = YOGA_CDC_BAD_CORE;
        return;
    }
    s->saved = (struct qdwc3_saved){
        .gsbuscfg0 = core(0xc100), .gsbuscfg1 = core(0xc104), .gctl = s->start_gctl,
        .guctl = core(0xc12c), .guctl1 = core(0xc11c), .guctl2 = core(0xc19c),
        .gusb2phycfg = core(0xc200), .gusb3pipectl = core(0xc2c0),
        .gfladj = core(0xc630), .dcfg = core(0xc700), .gsnpsid = id,
    };
    s->hs = qdwc3_rd(YOGA_CDC_QSCRATCH + HS_PHY_CTRL);
    s->ss = qdwc3_rd(YOGA_CDC_QSCRATCH + SS_PHY_CTRL);
    s->init_rc = qdwc3_takeover(&s->device, YOGA_CDC_BASE, YOGA_CDC_QSCRATCH,
                                &s->saved, dma, QDWC3_ARENA_SIZE);
    s->active = !s->init_rc || s->device.stats.init_step >= 2;
    if (s->init_rc) {
        yoga_usb_console_stop(s);
        s->status = YOGA_CDC_INIT_FAILED;
    } else {
        s->status = YOGA_CDC_ACTIVE;
    }
}

static int role_retryable(const struct yoga_usb_console *s)
{
    return s->status == YOGA_CDC_WRONG_ROLE || s->status == YOGA_CDC_CLOCKS_OFF;
}

void yoga_usb_console_arm_role_retry(struct yoga_usb_console *s, uint64_t now, uint64_t hz)
{
    if (!hz || !role_retryable(s) || s->role_retry_until) return;
    s->role_retry_due = now + hz;
    s->role_retry_until = now + 90 * hz;
    if (s->start_flags & YOGA_CDC_START_REGS_VALID)
        s->first_role_flags = YOGA_CDC_FIRST_ROLE_VALID |
                              (((s->start_gctl >> 12) & 3u) << YOGA_CDC_FIRST_ROLE_SHIFT);
}

void yoga_usb_console_retry_role(struct yoga_usb_console *s, uint8_t *dma, uint64_t now, uint64_t hz)
{
    if (!s->role_retry_due || now < s->role_retry_due) return;
    if (!dma || !hz || now > s->role_retry_until || !role_retryable(s)) {
        s->role_retry_due = 0;
        return;
    }
    s->role_retry_due = now + hz;
    s->role_retries++;
    s->status = YOGA_CDC_UNAVAILABLE;
    yoga_usb_console_start(s, dma);
}

void yoga_usb_console_stop(struct yoga_usb_console *s)
{
    s->role_retry_due = 0;
    if (!s->active) return;
    s->active = 0;
    s->ready = 0;
    s->status = YOGA_CDC_LOST;
    if (!usb_clocks_on() || !peripheral_mode()) return;
    qdwc3_stop(&s->device);
    qdwc3_wr(YOGA_CDC_QSCRATCH + HS_PHY_CTRL, s->hs);
    qdwc3_wr(YOGA_CDC_QSCRATCH + SS_PHY_CTRL, s->ss);
    s->status = YOGA_CDC_STOPPED;
}

void yoga_usb_console_poll(struct yoga_usb_console *s, struct q1n1_console_view *v, int input_enabled)
{
    if (!s->active) return;
    if (!usb_clocks_on() || !peripheral_mode()) {
        s->active = s->ready = 0;
        s->status = YOGA_CDC_LOST;
        return;
    }
    qdwc3_poll(&s->device);
    if (s->device.stats.command_failures || s->device.stats.dma_mismatch) {
        yoga_usb_console_stop(s);
        s->status = YOGA_CDC_LOST;
        return;
    }
    if (!v || v->magic != Q1N1_CONSOLE_VIEW_MAGIC || v->version != Q1N1_CONSOLE_VIEW_VERSION ||
        !v->out_base || !v->out_size || v->out_size > 0x20000 || (v->out_size & (v->out_size - 1)) ||
        !v->in_base || v->in_size != 1024 || v->in_fill > v->in_room || v->in_room > v->in_size ||
        s->cursor > v->out_produced) return;

    struct qdwc3_ring *rx = &s->device.pipe[CDC_PIPE].host2device;
    if (s->resets != s->device.stats.resets || s->disconnects != s->device.stats.disconnects ||
        !qdwc3_ready(&s->device, CDC_PIPE) || qdwc3_link_down(&s->device)) {
        /* Don't send bytes queued by a previous cable session into the shell. */
        rx->tail = rx->head;
        s->resets = s->device.stats.resets;
        s->disconnects = s->device.stats.disconnects;
        s->ready = 0;
        return;
    }
    /* A reconnecting reader did not see the first instance of the shell marker. */
    if (!s->ready && input_enabled && s->shell_ready) {
        static const uint8_t resumed[] = "\r\n[YOGA CDC: reconnected]\r\nYOGA_USB_SHELL_READY\r\n";
        struct qdwc3_ring *tx = &s->device.pipe[CDC_PIPE].device2host;
        if (tx->size - (tx->head - tx->tail) < sizeof(resumed) - 1) return;
        qdwc3_write(&s->device, CDC_PIPE, resumed, sizeof(resumed) - 1);
    }
    s->ready = 1;
    if (input_enabled) observe_shell(s, v);
    if (!input_enabled || !s->shell_ready) {
        rx->tail = rx->head;
    } else {
        uint8_t *in = (void *)(uintptr_t)v->in_base;
        size_t n = qdwc3_read(&s->device, CDC_PIPE, in + v->in_fill, v->in_room - v->in_fill);
        v->in_fill += n;
        s->bytes_in += n;
    }

    static const uint8_t gap[] = "\r\n[YOGA CDC: console ring wrapped]\r\n";
    uint64_t pending = v->out_produced - s->cursor;
    if (pending > v->out_size) {
        struct qdwc3_ring *tx = &s->device.pipe[CDC_PIPE].device2host;
        if (tx->size - (tx->head - tx->tail) < sizeof(gap) - 1) return;
        qdwc3_write(&s->device, CDC_PIPE, gap, sizeof(gap) - 1);
        s->skipped += pending - v->out_size;
        s->cursor = v->out_produced - v->out_size;
        pending = v->out_size;
    }
    const uint8_t *out = (const void *)(uintptr_t)v->out_base;
    for (size_t budget = POLL_BYTES; pending && budget;) {
        size_t start = s->cursor & (v->out_size - 1);
        size_t count = v->out_size - start;
        if (count > pending) count = pending;
        if (count > budget) count = budget;
        size_t accepted = qdwc3_write(&s->device, CDC_PIPE, out + start, count);
        s->cursor += accepted;
        s->bytes_out += accepted;
        if (accepted != count) break;
        pending -= accepted;
        budget -= accepted;
    }
}
