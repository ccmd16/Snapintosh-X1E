#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Test the lease implementation and both USB routes from the active EFI stage."""
from pathlib import Path

out = Path(__file__).resolve().parent
old = out.parent / "yoga-vhe-run237" / "test-bulk-lease.py"
text = old.read_text(encoding="utf-8-sig")


def replace(before, after):
    global text
    if text.count(before) != 1:
        raise ValueError(f"Unexpected fixture anchor: {before}")
    text = text.replace(before, after, 1)


replace('source = (root / "q1n1/platform/uefi/yoga-usb-console.c").read_text()',
        'generated = Path(__file__).resolve().parent / "generated"\n'
        'uefi = root / "q1n1/platform/uefi"\n'
        'source = (generated / "yoga-usb-console.c").read_text()')
replace('#include "q1n1/platform/uefi/yoga-usb-console.h"', '#include "yoga-usb-console.h"')
replace("static unsigned announcements;",
        "static unsigned announcements;\nstatic struct qdwc3 *expected_device;\nstatic int write_complete = 1;")
replace("size_t qdwc3_write(struct qdwc3 *d, unsigned pipe, const uint8_t *data, size_t n)",
        "size_t yoga_single_user_cdc_write(struct qdwc3 *d, const uint8_t *data, size_t n)")
replace("assert(d && pipe == 0);", "assert(d == expected_device);")
replace("    return n;", "    return write_complete ? n : 0;")
replace("    assert(r.head-r.tail == 6 && !s.lease_pending);",
        """    assert(r.head-r.tail == 4 && !s.lease_pending);
    r.head = tail + 6;
    for (unsigned i = 0; i < sizeof(mixed); i++)
        r.data[(tail + i) & 7] = mixed[i];
    expected_device = &s.device;""")
replace("    assert(!yoga_usb_console_heartbeat(&s, 176, 1) && announcements == 3);",
        """    s.start_flags = YOGA_CDC_HOST_ATTEMPT;
    s.host.usb.pipe[0].device2host.size = 128;
    expected_device = &s.host.usb;
    write_complete = 0;
    assert(!yoga_usb_console_heartbeat(&s, 176, 1) && announcements == 3 && !s.lease_announced);
    write_complete = 1;
    assert(!yoga_usb_console_heartbeat(&s, 177, 1) && announcements == 4 && s.lease_announced == 177);""")
replace('"-DSNAPBOOT_YOGA_CDC_LEASE=1", "-I", root, c, "-o", work / "lease"]',
        '"-DSNAPBOOT_YOGA_CDC_LEASE=1", "-I", generated, "-I", uefi, c, "-o", work / "lease"]')
replace("PASS CDC keepalive advertisement, wrap, mixed input and reconnect",
        "PASS active EFI lease, both USB paths, partial writes, mixed input and reconnect")
exec(compile(text, str(old), "exec"), {"__name__": "__main__", "__file__": __file__})
