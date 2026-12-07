#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Prepare and verify the pinned display probe before its display test window."""

from pathlib import Path
import re


def configure(observer: str, probe_sha: str) -> str:
    if not re.fullmatch(r"[0-9a-f]{64}", probe_sha):
        raise ValueError("invalid display probe SHA-256")

    def replace(old: str, new: str) -> None:
        nonlocal observer
        if observer.count(old) != 1:
            raise ValueError(f"expected one verification observer anchor: {old!r}")
        observer = observer.replace(old, new, 1)

    start = "    if [[ -n $probe_pid ]]; then\n"
    end = "        probe_pid=$!\n    fi\n"
    first = observer.index(start)
    last = observer.index(end, first) + len(end)
    old_loop = observer[first:last]
    transport_start = old_loop.index("            if ! /bin/dd if=")
    transport_end = old_loop.index("            if ! /usr/bin/codesign --verify")
    transport = old_loop[transport_start:transport_end].rstrip("\n")
    for anchor, phase in (("            if ! /bin/dd if=", "read"),
                          ("            got=$(/usr/bin/shasum", "digest"),
                          ("            actual=$(/usr/bin/codesign", "cdhash")):
        if transport.count(anchor) != 1:
            raise ValueError(f"expected one display probe transport anchor: {anchor!r}")
        marker = f"            printf 'YOGA_GUI_PROBE_PHASE {phase}\\n'\n"
        transport = transport.replace(anchor, marker + anchor, 1)
    launch, = (line for line in old_loop.splitlines() if 'exec "$probe_file" --wait' in line)
    loop = Path(__file__).with_name("probe-window.in.sh").read_text()
    for token, value in (("@TRANSPORT@", transport), ("@SHA@", probe_sha), ("@LAUNCH@", launch)):
        if loop.count(token) != 1:
            raise ValueError(f"expected one display probe template token: {token}")
        loop = loop.replace(token, value, 1)
    replace(old_loop, loop)
    replace("probe_started=0\n", "probe_started=0\nprobe_prepare_started=0\n"
            "probe_prepare_pid=\nprobe_prepare_rc=not_started\n")
    replace('"$probe_pid" "$serial_job";', '"$probe_pid" "$serial_job" "$probe_prepare_pid";')
    replace('"$work/probe-log" "$work"/probe-result-*.json',
            '"$work/probe-log" "$work/probe-prepare-log" "$work/probe-verify-error" '
            '"$work/probe-verify-ps" "$work"/probe-result-*.json')
    return observer
