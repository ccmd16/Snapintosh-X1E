#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check live, stale, repeated and disconnected CDC watchdog leases."""
from pathlib import Path
import re
import subprocess
from tempfile import TemporaryDirectory

root = Path(__file__).resolve().parents[2]
timer = (root / "Snapintosh/probes/xnuboot/clock_timer.c").read_text()
usb = (root / "q1n1/platform/uefi/yoga-usb-console.c").read_text()

def function(text, name):
    pattern = r"(?:static (?:inline )?)?(?:int|uint64_t) " + name + r"\([^;]*?\)\n\{.*?\n\}"
    return re.search(pattern, text, re.S)[0]

main = r'''
int main(void)
{
    struct context c = {0};
    struct vcpu first = {1200}, peer = {1200};
    assert(!watchdog_expired(&c, &first, 1199));
    assert(watchdog_expired(&c, &first, 1200));
    c.cdc_lease_deadline = 1180;
    assert(watchdog_expired(&c, &first, 1200));
    c.cdc_lease_deadline = 1460;
    assert(!watchdog_expired(&c, &first, 1200) && first.watchdog_deadline == 1460);
    assert(!watchdog_expired(&c, &peer, 1201) && peer.watchdog_deadline == 1460);
    assert(watchdog_lease_end(&c, 1260, 1260, 60) == 1520);
    c.cdc_lease_deadline = 1720;
    assert(!watchdog_expired(&c, &first, 1459) && first.watchdog_deadline == 1460);
    assert(!watchdog_expired(&c, &first, 1460) && first.watchdog_deadline == 1720);
    assert(watchdog_expired(&c, &first, 1720));
    assert(watchdog_lease_end(&c, 1520, 1720, 60) == 1780);
    assert(watchdog_lease_end(&c, 1520, 1780, 60) == 1520);
    first.watchdog_deadline = UINT64_MAX - 5;
    c.cdc_lease_deadline = 7;
    assert(!watchdog_expired(&c, &first, UINT64_MAX - 5) && first.watchdog_deadline == 7);
    assert(watchdog_expired(&c, &first, 7));

    puts("PASS EL2 lease expiry, peer, relay handback and counter wrap");
}
'''
prelude = r'''
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "q1n1/platform/uefi/yoga-usb-console.h"
#define CDC_PIPE 0
struct context { uint64_t cdc_lease_deadline; };
struct vcpu { uint64_t watchdog_deadline; };
'''
with TemporaryDirectory() as scratch:
    scratch = Path(scratch)
    source = scratch / "lease.c"
    source.write_text("\n".join((prelude, function(timer,"watchdog_lease_end"),
        function(timer,"watchdog_expired"), main)))
    args = ["cc", "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror",
            "-DSNAP_YOGA_CDC_LEASE_SECONDS=300", "-DSNAPBOOT_YOGA_CDC_LEASE=1",
            "-I", root, source, "-o", scratch / "lease"]
    subprocess.run(args, check=True)
    subprocess.run([scratch / "lease"], check=True)
