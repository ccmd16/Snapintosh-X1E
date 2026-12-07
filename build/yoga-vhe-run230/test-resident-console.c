/* SPDX-License-Identifier: MIT */
#include "early-stop.h"
#include "yoga-single-user.h"
#include "yoga-usb-console.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

static uint32_t gctl = 0x101005;
static unsigned releases;
static uint8_t guest_output[256], guest_input[1024], usb_input[256], host_output[4096];
static size_t host_length;

uint32_t qdwc3_rd(uintptr_t address)
{
    if (address == YOGA_CDC_GCC_PAGE + 8) return 1u << 16;
    if (address == YOGA_CDC_GCC_PAGE + 0x18 || address == YOGA_CDC_GCC_PAGE + 0x8c) return 1;
    if (address == YOGA_CDC_BASE + 0xc110) return gctl;
    if (address == YOGA_CDC_BASE + 0xc120) return 0x33313130;
    if (address == YOGA_CDC_BASE) return 0x01100020;
    if (address == YOGA_CDC_BASE + 4) return 0x02000340;
    return 0;
}
void qdwc3_wr(uintptr_t a, uint32_t v) { (void)a; (void)v; }
void qdwc3_poll(struct qdwc3 *d) { (void)d; }
void qdwc3_stop(struct qdwc3 *d) { (void)d; }
int qdwc3_link_down(const struct qdwc3 *d) { (void)d; return 0; }
int qdwc3_takeover(struct qdwc3 *d, uintptr_t r, uintptr_t q, const struct qdwc3_saved *s,
                  uint8_t *a, uint64_t n)
{ (void)d; (void)r; (void)q; (void)s; (void)a; (void)n; return -99; }

int usb1_device_start(struct usb1_device *host, uintptr_t b, uint8_t *a, uint64_t n)
{
    assert(b == YOGA_CDC_BASE && a && n == QDWC3_ARENA_SIZE);
    gctl = 0x102005;
    host->active = 1;
    host->usb.stats.configured = 1;
    host->usb.stats.address = 4;
    host->usb.pipe[0].host2device = (struct qdwc3_ring){usb_input, sizeof(usb_input), 0, 0};
    host->usb.pipe[0].device2host.size = 65536;
    return 0;
}
void usb1_device_stop(struct usb1_device *host)
{
    assert(host->active);
    host->active = 0;
    gctl = 0x101005;
    releases++;
}

static void queue_input(struct qdwc3 *d, const char *text, size_t n)
{
    struct qdwc3_ring *ring = &d->pipe[0].host2device;
    assert(ring->head - ring->tail + n <= ring->size);
    for (size_t i = 0; i < n; i++) usb_input[ring->head++ & (ring->size - 1)] = (uint8_t)text[i];
}

size_t qdwc3_read(struct qdwc3 *d, unsigned pipe, uint8_t *out, size_t count)
{
    struct qdwc3_ring *ring = &d->pipe[pipe].host2device;
    size_t n = 0;
    for (; n < count && ring->tail != ring->head; n++)
        out[n] = usb_input[ring->tail++ & (ring->size - 1)];
    return n;
}

size_t yoga_single_user_cdc_write(struct qdwc3 *d, const uint8_t *input, size_t count)
{
    assert(d->stats.configured && d->stats.address && host_length + count < sizeof(host_output));
    memcpy(host_output + host_length, input, count);
    host_length += count;
    return count;
}

static void write_output(struct q1n1_console_view *v, const char *data)
{
    for (; *data; data++) guest_output[v->out_produced++ & (sizeof(guest_output) - 1)] = (uint8_t)*data;
}

int main(void)
{
    struct early_stop_params p = {.flags = EARLY_STOP_F_HOST | EARLY_STOP_F_CONSOLE};
    assert(EARLY_STOP_POLL_FLOOR(&p) == 2);
    p.flags = EARLY_STOP_F_HOST;
    assert(EARLY_STOP_POLL_FLOOR(&p) == 20);
    struct q1n1_console_view v = {
        .magic = Q1N1_CONSOLE_VIEW_MAGIC, .version = Q1N1_CONSOLE_VIEW_VERSION,
        .out_base = (uintptr_t)guest_output, .out_size = sizeof(guest_output), .out_produced = 253,
        .in_base = (uintptr_t)guest_input, .in_size = sizeof(guest_input), .in_room = sizeof(guest_input),
    };
    struct yoga_single_user shell = {.cursor = v.out_produced, .next_ticks = 3000};
    struct yoga_usb_console usb = {.cursor = v.out_produced};
    yoga_usb_console_start(&usb, guest_input);
    assert(usb.active && (usb.start_flags & YOGA_CDC_HOST_ACQUIRED));
    struct qdwc3 *driver = yoga_usb_console_backend(&usb);

    queue_input(driver, "unsolicited", 11);
    yoga_usb_console_poll(&usb, &v, 0);
    assert(usb.ready && !usb.bytes_in && !v.in_fill);
    write_output(&v, "-sh-");
    assert(!yoga_single_user_poll(&shell, &v, 100, 100) && !v.in_fill);
    write_output(&v, "3.2# ");
    assert(!yoga_single_user_poll(&shell, &v, 101, 100) && v.in_fill && shell.attempts == 1);
    v.in_fill = 0;
    write_output(&v, "YOGA_SU_READY uid=0\r\n");
    assert(yoga_single_user_poll(&shell, &v, 102, 100) == 1);
    queue_input(driver, "single user input", 17);
    yoga_usb_console_poll(&usb, &v, 0);
    assert(!usb.shell_ready && !v.in_fill && !usb.bytes_in);
    write_output(&v, "YOGA_USB_SHELL_");
    yoga_usb_console_poll(&usb, &v, 1);
    assert(!usb.shell_ready);
    write_output(&v, "READY\r\n");
    yoga_usb_console_poll(&usb, &v, 1);
    assert(usb.shell_ready && !usb.echo_seen);
    yoga_usb_console_shell_notice(&usb, 102, 100);
    assert(strstr((const char *)host_output, "YOGA_USB_SHELL_READY"));
    size_t before = host_length;
    yoga_usb_console_shell_notice(&usb, 151, 100);
    assert(host_length == before);
    yoga_usb_console_shell_notice(&usb, 152, 100);
    assert(host_length > before);

    queue_input(driver, "printf 'YOGA_SU_CDC_%s' PASS\r", 29);
    yoga_usb_console_poll(&usb, &v, 1);
    assert(v.in_fill == 29 && usb.bytes_in == 29);
    v.in_fill = 0;
    write_output(&v, "printf 'YOGA_SU_CDC_%s uid=%s nonce=%s' PASS\r\n");
    yoga_usb_console_poll(&usb, &v, 1);
    assert(!usb.echo_seen);
    write_output(&v, "YOGA_LIVE_END uid=0 nonce=01234567");
    yoga_usb_console_poll(&usb, &v, 1);
    assert(!usb.echo_seen);
    write_output(&v, "89abcdef\r");
    yoga_usb_console_poll(&usb, &v, 1);
    assert(!usb.echo_seen);
    write_output(&v, "\r\n");
    yoga_usb_console_poll(&usb, &v, 1);
    assert(usb.echo_seen);
    assert(!v.in_fill && usb.bytes_in == 29);
    yoga_usb_console_stop(&usb);
    assert(releases == 1 && usb.status == YOGA_CDC_STOPPED && gctl == 0x101005);
    puts("PASS resident console gate, split multi-user marker, complete stop nonce and Host restoration");
}
