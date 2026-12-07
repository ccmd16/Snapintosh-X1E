#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Use the Yoga CDC data path for watchdog renewal and acknowledge in EL2."""
from pathlib import Path
import re

root = Path(__file__).resolve().parents[2]
uefi = root / "q1n1/platform/uefi"
probe = root / "Snapintosh/probes/xnuboot"
changed = {}

def content(path):
    return changed[path] if path in changed else path.read_text()

def replace(path, old, new):
    text = content(path)
    if text.count(old) != 1:
        raise ValueError(f"{path.name}: expected one anchor {old!r}")
    changed[path] = text.replace(old, new)

replace(uefi / "qcom-dwc3.h",
    """#ifdef SNAPBOOT_YOGA_CDC_LEASE
        uint8_t rts;
#endif
""", "")
replace(uefi / "qcom-dwc3.c",
    """#ifdef SNAPBOOT_YOGA_CDC_LEASE
            if (type == 0x21 && !index && !length && !(value & ~3u))
                d->pipe[pipe].rts = !!(value & 2);
#endif
""", "")
replace(uefi / "call-service.h",
    "/* POLL result, Yoga CDC RTS transition */",
    "/* POLL result, Yoga CDC keepalive received */")

header = uefi / "yoga-usb-console.h"
replace(header, "    unsigned rts_valid, last_rts, heartbeat_reported;",
    "    uint64_t lease_announced;\n    unsigned lease_pending;")
replace(header, "int yoga_usb_console_heartbeat(struct yoga_usb_console *);",
    "int yoga_usb_console_heartbeat(struct yoga_usb_console *, uint64_t now, uint64_t hz);")

usb = uefi / "yoga-usb-console.c"
old = re.search(r"#ifdef SNAPBOOT_YOGA_CDC_LEASE\n/\* Poll records.*?\n#endif\n", content(usb), re.S)
if not old:
    raise ValueError("Old CDC keepalive function was not found")
replace(usb, old[0], r'''#ifdef SNAPBOOT_YOGA_CDC_LEASE
/* The host command channel is ASCII. Consume the reserved byte directly from
 * the receive ring before testing guest input room or shell readiness. */
static void yoga_usb_console_consume_lease(struct yoga_usb_console *s, struct qdwc3_ring *rx)
{
    if (!s->lease_announced) return;
    uint32_t out = rx->tail, end = rx->head;
    for (uint32_t read = rx->tail; read != end; ++read) {
        uint8_t byte = rx->data[read & (rx->size - 1)];
        if (byte == 0xff) {
            s->lease_pending = 1;
        } else {
            if (out != read) rx->data[out & (rx->size - 1)] = byte;
            out++;
        }
    }
    rx->head = out;
}

int yoga_usb_console_heartbeat(struct yoga_usb_console *s, uint64_t now, uint64_t hz)
{
    if (!s->ready) {
        s->lease_announced = 0;
        s->lease_pending = 0;
        return 0;
    }
    if (now && hz && (!s->lease_announced || now - s->lease_announced >= 60 * hz)) {
        static const uint8_t ready[] = "\r\nYOGA_CDC_LEASE_BULK\r\n";
        struct qdwc3_ring *tx = &s->device.pipe[CDC_PIPE].device2host;
        if (tx->size - (tx->head - tx->tail) >= sizeof(ready) - 1) {
            qdwc3_write(&s->device, CDC_PIPE, ready, sizeof(ready) - 1);
            s->lease_announced = now;
        }
    }
    int result = s->lease_pending;
    s->lease_pending = 0;
    return result;
}
#endif
''')
replace(usb, "    s->ready = 1;\n    if (input_enabled) observe_shell(s, v);",
    """    s->ready = 1;
#ifdef SNAPBOOT_YOGA_CDC_LEASE
    yoga_usb_console_consume_lease(s, rx);
#endif
    if (input_enabled) observe_shell(s, v);""")
replace(uefi / "snapboot-boot.c", "yoga_usb_console_heartbeat(&yoga_cdc)",
    "yoga_usb_console_heartbeat(&yoga_cdc, now, hz)")

replace(probe / "early_stop_thermal.c",
    "        __atomic_store_n(&c->cdc_lease_deadline, end, __ATOMIC_RELEASE);",
    r'''        __atomic_store_n(&c->cdc_lease_deadline, end, __ATOMIC_RELEASE);
#ifdef SNAP_YOGA_CDC_LEASE_ACK
        static const char accepted[] = "\r\nYOGA_CDC_LEASE_RENEWED\r\n";
        for (unsigned i = 0; i < sizeof(accepted) - 1; i++)
            console_put(c, (uint8_t)accepted[i]);
#endif''')
for path, updated in changed.items():
    path.write_text(updated)
    print(path.relative_to(root))
