#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Verify the Yoga keepalive byte does not escape into guest input."""
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[2]
source = (root / "q1n1/platform/uefi/yoga-usb-console.c").read_text()

def extract(name):
    pattern = r"(?:static )?(?:void|int) " + name + r"\([^;]*?\)\n\{.*?\n\}"
    return re.search(pattern, source, re.S)[0]

prelude = r'''
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "q1n1/platform/uefi/yoga-usb-console.h"
#define CDC_PIPE 0
static unsigned announcements;
size_t qdwc3_write(struct qdwc3 *d, unsigned pipe, const uint8_t *data, size_t n)
{
    assert(d && pipe == 0);
    assert(n == strlen("\r\nYOGA_CDC_LEASE_BULK\r\n"));
    assert(!memcmp(data, "\r\nYOGA_CDC_LEASE_BULK\r\n", n));
    announcements++;
    return n;
}
'''
tests = r'''
int main(void)
{
    struct yoga_usb_console s = {0};
    uint8_t bytes[8] = {0};
    uint32_t tail = UINT32_MAX - 2;
    struct qdwc3_ring r = {bytes, 8, tail + 6, tail};
    const uint8_t mixed[] = {'A', 255, 'B', 'C', 255, 'D'};
    for (unsigned i = 0; i < sizeof(mixed); i++)
        r.data[(tail + i) & 7] = mixed[i];

    yoga_usb_console_consume_lease(&s, &r);
    assert(r.head-r.tail == 6 && !s.lease_pending);
    assert(!yoga_usb_console_heartbeat(&s, 100, 1) && announcements == 0);
    s.ready = 1;
    s.device.pipe[0].device2host.size = 128;
    assert(!yoga_usb_console_heartbeat(&s, 110, 1) && announcements == 1);
    yoga_usb_console_consume_lease(&s, &r);
    assert(r.head-r.tail == 4 && s.lease_pending);
    for (unsigned i = 0; i < 4; i++)
        assert(r.data[(tail + i) & 7] == (uint8_t)"ABCD"[i]);
    assert(yoga_usb_console_heartbeat(&s, 111, 1) && !s.lease_pending);
    assert(!yoga_usb_console_heartbeat(&s, 112, 1) && announcements == 1);
    assert(!yoga_usb_console_heartbeat(&s, 170, 1) && announcements == 2);

    s.ready = 0;
    s.lease_pending = 1;
    assert(!yoga_usb_console_heartbeat(&s, 175, 1) && !s.lease_pending && !s.lease_announced);
    s.ready = 1;
    assert(!yoga_usb_console_heartbeat(&s, 176, 1) && announcements == 3);
    puts("PASS CDC keepalive advertisement, wrap, mixed input and reconnect");
}
'''
with TemporaryDirectory() as scratch:
    work = Path(scratch)
    c = work / "lease.c"
    c.write_text("\n".join((prelude, extract("yoga_usb_console_consume_lease"),
                            extract("yoga_usb_console_heartbeat"), tests)))
    cmd = ["cc", "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror",
           "-DSNAPBOOT_YOGA_CDC_LEASE=1", "-I", root, c, "-o", work / "lease"]
    subprocess.run(cmd, check=True)
    subprocess.run([work / "lease"], check=True)
