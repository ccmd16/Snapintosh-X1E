#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Stage the single-user EFI and enable its console poll option in the monitor source."""
from pathlib import Path
import runpy

out = Path(__file__).resolve().parent
root = out.parents[1]
uefi = root / "q1n1/platform/uefi"
generated = out / "generated"
runpy.run_path(str(out / "prepare-cdc.py"))


def edit(source, target, *edits):
    text = source.read_text(encoding="utf-8-sig")
    for old, new in edits:
        if text.count(old) != 1:
            raise ValueError(f"{source.name}: expected one copy of {old!r}")
        text = text.replace(old, new, 1)
    target.write_text(text, encoding="utf-8")


# The existing USB1 header and all callers share the original DWC3 type definitions.
(generated / "qcom-dwc3.h").unlink(missing_ok=True)
console_header = generated / "yoga-usb-console.h"
edit(
    console_header, console_header,
    ("    YOGA_CDC_ECHO_OBSERVED = 1u << 6,",
     "    YOGA_CDC_ECHO_OBSERVED = 1u << 6,\n    YOGA_CDC_ECHO_ACKNOWLEDGED = 1u << 7,"),
    ("    unsigned echo_match, echo_seen;", "    unsigned echo_match, echo_seen, echo_ack, input_seen;"),
    ("void yoga_usb_console_shell_notice(",
     "size_t yoga_single_user_cdc_write(struct qdwc3 *, const uint8_t *, size_t);\n"
     "void yoga_usb_console_shell_notice("),
)
console = generated / "yoga-usb-console.c"
edit(
    console, console,
    ("!s->shell_ready || s->echo_seen || now < s->next_shell_notice",
     "!s->shell_ready || s->input_seen || now < s->next_shell_notice"),
    ("        s->next_shell_notice = 0;\n        s->echo_match = 0;",
     """        s->next_shell_notice = 0;
        s->input_seen = 0;
        if (!s->echo_ack) s->echo_seen = 0;
        s->echo_match = 0;"""),
    ("""        size_t n = qdwc3_read(device, CDC_PIPE, in + v->in_fill, v->in_room - v->in_fill);
        v->in_fill += n;
        s->bytes_in += n;""",
     """        size_t n = qdwc3_read(device, CDC_PIPE, in + v->in_fill, v->in_room - v->in_fill);
        /* x86 acknowledges the exact nonce after it has arrived. Consume ACK in EL2. */
        if (s->echo_seen && n == 1 && in[v->in_fill] == 0x06) {
            s->echo_ack = 1;
        } else {
            v->in_fill += n;
            s->bytes_in += n;
            if (n) s->input_seen = 1;
        }"""),
)
edit(
    uefi / "yoga-single-user.h", generated / "yoga-single-user.h",
    ("    unsigned matched, ready;", "    unsigned matched, ready, prompt_matched;"),
    ('    static const char marker[] = "YOGA_SU_READY uid=0";',
     '    static const char marker[] = "YOGA_SU_READY uid=0";\n'
     '    static const char prompt[] = "-sh-3.2# ";'),
    ("        state->matched = 0;\n    }", "        state->matched = state->prompt_matched = 0;\n    }"),
    ("        uint8_t byte = ring[state->cursor++ & mask];",
     """        uint8_t byte = ring[state->cursor++ & mask];
        if (!state->attempts) {
            state->prompt_matched = byte == (uint8_t)prompt[state->prompt_matched]
                                        ? state->prompt_matched + 1 : byte == (uint8_t)prompt[0];
            if (state->prompt_matched == sizeof(prompt) - 1) {
                state->prompt_matched = 0;
                state->next_ticks = now;
            }
        }"""),
)
edit(
    uefi / "snapboot-boot.c", generated / "snapboot-boot.c",
    ("""#if !SNAPBOOT_YOGA_SINGLE_USER_PROBE || !SNAPBOOT_YOGA_METAL_INSTALL || !SNAPBOOT_YOGA_LAYOUT_PROFILE || SNAPBOOT_EL2_PT_MODE != 4
#error "Yoga USB console requires the staged guest, SNAPLOG profile and mode-4 EL2 mapping" """.rstrip(),
     """#if !SNAPBOOT_YOGA_SINGLE_USER_PROBE || SNAPBOOT_YOGA_METAL_INSTALL || !SNAPBOOT_YOGA_LAYOUT_PROFILE || SNAPBOOT_EL2_PT_MODE != 4
#error "This Yoga CDC profile requires the native single-user shell, SNAPLOG and mode-4 EL2 mapping" """.rstrip()),
    ("static uint64_t yoga_cdc_dma;", "static uint64_t yoga_cdc_dma, yoga_cdc_stop_at;"),
    ("""#if SNAPBOOT_YOGA_USB_CONSOLE
    if (result == 1) yoga_metal_poll(&metal_stage, view);
    if (result != Q1N1_CALL_E_ARGS) {
#if SNAPBOOT_YOGA_USB_ROLE_RETRY
        yoga_usb_console_retry_role(&yoga_cdc, (void *)(uintptr_t)yoga_cdc_dma, now, hz);
#endif
        yoga_usb_console_poll(&yoga_cdc, view, result == 1 && metal_stage.installed);
    }
    return result == Q1N1_CALL_E_ARGS ? result : 0;
#else""",
     """#if SNAPBOOT_YOGA_USB_CONSOLE
    if (result == Q1N1_CALL_E_ARGS) return result;
#if SNAPBOOT_YOGA_USB_ROLE_RETRY
    yoga_usb_console_retry_role(&yoga_cdc, (void *)(uintptr_t)yoga_cdc_dma, now, hz);
#endif
    if (result == 1) yoga_cdc.shell_ready = 1;
    yoga_usb_console_poll(&yoga_cdc, view, result == 1);
    yoga_usb_console_shell_notice(&yoga_cdc, now, hz);
    if (!yoga_cdc.echo_ack) return 0;
    if (!yoga_cdc_stop_at) yoga_cdc_stop_at = now + 2 * hz;
    if (now < yoga_cdc_stop_at) return 0;

    struct q1n1_stop_latch *reply = (void *)(uintptr_t)a1;
    reply->magic = Q1N1_STOP_LATCH_MAGIC;
    reply->session = YOGA_SU_SESSION;
    reply->nonce = 1;
    reply->reason = EARLY_STOP_REASON_OPERATOR;
    reply->delay_s = 0;
    reply->latched_ticks = now;
    return 1;
#else"""),
    ("    stop->host_poll_ms = 100;", "    stop->host_poll_ms = EARLY_STOP_POLL_MIN_CONSOLE_MS;"),
    ("    boot_profile.usb_console = (struct", "    const struct qdwc3 *cdc = yoga_usb_console_backend(&yoga_cdc);\n"
     "    boot_profile.usb_console = (struct"),
    ("""        .start_flags = yoga_cdc.start_flags | yoga_cdc.first_role_flags |
                       (yoga_cdc.role_retries << YOGA_CDC_RETRY_COUNT_SHIFT),""",
     """        .start_flags = yoga_cdc.start_flags | yoga_cdc.first_role_flags |
                       (yoga_cdc.echo_seen ? YOGA_CDC_ECHO_OBSERVED : 0) |
                       (yoga_cdc.echo_ack ? YOGA_CDC_ECHO_ACKNOWLEDGED : 0) |
                       (yoga_cdc.role_retries << YOGA_CDC_RETRY_COUNT_SHIFT),"""),
    (".init_step = yoga_cdc.device.stats.init_step,", ".init_step = cdc->stats.init_step,"),
    (".resets = yoga_cdc.device.stats.resets, .disconnects = yoga_cdc.device.stats.disconnects,",
     ".resets = cdc->stats.resets, .disconnects = cdc->stats.disconnects,"),
)
edit(
    uefi / "usb-msc-log.c", generated / "usb-msc-log.c",
    ("for (unsigned c = 0; c < 3u; c++)\n        probe_state[c]",
     "for (unsigned c = 0; c < 1u; c++)\n        probe_state[c]"),
    ("for (unsigned t = 0; t < 2u; t++) {", "for (unsigned t = 0; t < 1u; t++) {"),
)
early = root / "Snapintosh/compat/early-stop.h"
old = """#if SNAP_GUEST_NET
#define EARLY_STOP_POLL_FLOOR(p) (((p)->flags & EARLY_STOP_F_NET) ? EARLY_STOP_POLL_MIN_NET_MS : EARLY_STOP_POLL_MIN_MS)
#else
#define EARLY_STOP_POLL_FLOOR(p) EARLY_STOP_POLL_MIN_MS
#endif"""
new = """#define EARLY_STOP_POLL_MIN_CONSOLE_MS 2u
#ifndef SNAP_YOGA_CDC_FAST_POLL
#define SNAP_YOGA_CDC_FAST_POLL 0
#endif
#if SNAP_YOGA_CDC_FAST_POLL || SNAP_GUEST_NET
#define EARLY_STOP_POLL_FLOOR(p) \\
    ((SNAP_YOGA_CDC_FAST_POLL && ((p)->flags & EARLY_STOP_F_CONSOLE)) ? EARLY_STOP_POLL_MIN_CONSOLE_MS : \\
     (SNAP_GUEST_NET && ((p)->flags & EARLY_STOP_F_NET)) ? EARLY_STOP_POLL_MIN_NET_MS : EARLY_STOP_POLL_MIN_MS)
#else
#define EARLY_STOP_POLL_FLOOR(p) EARLY_STOP_POLL_MIN_MS
#endif"""
if new not in early.read_text():
    backup = out / "early-stop.before.h"
    if not backup.exists():
        backup.write_bytes(early.read_bytes())
    edit(early, early, (old, new))
