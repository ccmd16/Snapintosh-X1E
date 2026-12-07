#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
from pathlib import Path
import runpy
import struct

decode = runpy.run_path(str(Path(__file__).with_name("decode-windowserver-wait.py")))["decode"]
def record(kind, body=b"", flags=0):
    pad = (-len(body)) & 15
    return struct.pack("<IIQ", kind, len(body) + pad, flags) + body + b"\0" * pad

def container(kind, key, data):
    return record(0x13, struct.pack("<I", kind), key) + data + record(0x14, flags=key)

def array(kind, body, count):
    return record(0x20 + ((-len(body)) & 15), body, (kind << 32) | count)

def task(pid, title, tid, name, waits):
    info = struct.pack("<7Q7Ii32s", *([0] * 14), pid, title)
    thread = container(0x904, tid, record(0x909, name))
    return container(0x903, pid + 0x10000, record(0x905, info) + thread + waits)

waits = array(0x91D, struct.pack("<QQQBhI", 0, 943, 0x42, 2, 9, 1), 1)
turn = array(0x929, struct.pack("<QQBBQh", 943, 955, 31, 1, 8, 9), 1)
another = array(0x91D, struct.pack("<QQQB", 943, 955, 0x55, 1), 1)
snapshot = (record(0x59A25807) + task(218, b"WindowServer", 943, b"ws_main_thread", waits + turn)
            + task(220, b"unrelated", 955, b"unrelated_thread", another) + record(0xF19158ED))
result = decode(snapshot, 218)
assert result["threads"] == {943: "ws_main_thread"}
assert len(result["waits"]) == 1 and len(result["turnstiles"]) == 1
assert result["waits"][0]["wait_flags"] == 1 and result["waits"][0]["portlabel_id"] == 9
assert result["turnstiles"][0]["portlabel_id"] == 9
assert result["turnstiles"][0]["context"] == "0x3bb"
for bad, pid in ((snapshot[:-1], 218), (snapshot, 220), (snapshot[16:], 218)):
    try:
        decode(bad, pid)
    except ValueError:
        continue
    raise AssertionError("Accepted malformed or unrelated stackshot")
print("PASS target scoping and XNU wait/turnstile v2 geometry on a synthetic stackshot")
