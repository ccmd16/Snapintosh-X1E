#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Decode WindowServer waits from the exact run234 spindump recovery capture."""
import argparse
import json
from pathlib import Path
import runpy
import struct
import zlib

HEADER = struct.Struct("<IIQ")
STACKSHOT, COMPRESSED, END = 0x59A25807, 0x434F4D50, 0xF19158ED
SIZE_LIMIT = 64 * 1024 * 1024
WAIT_NAMES = {
    1: "kernel mutex", 2: "Mach receive", 3: "Mach port-set receive", 4: "Mach send",
    5: "Mach send in transit", 6: "semaphore", 7: "kernel rwlock read",
    8: "kernel rwlock write", 9: "kernel rwlock upgrade", 10: "user lock",
    11: "pthread mutex", 12: "pthread rwlock read", 13: "pthread rwlock write",
    14: "pthread condition variable", 16: "workloop sync wait",
    18: "sleep with inheritor", 22: "busy page", 26: "mapping in progress",
    27: "memory blocked", 31: "ExclaveKit wait",
}


def uncompress(data):
    if len(data) < HEADER.size:
        raise ValueError("Short stackshot")
    root = HEADER.unpack_from(data)[0]
    if root == STACKSHOT:
        return data
    if root != COMPRESSED:
        raise ValueError(f"Unsupported capture header 0x{root:08x}")
    metadata = {}
    at = HEADER.size
    while at + HEADER.size <= len(data):
        kind, size, flags = HEADER.unpack_from(data, at)
        at += HEADER.size
        if kind == STACKSHOT:
            break
        if kind != 3 or size < 40 or size > len(data) - at:
            raise ValueError("Unexpected compressed stackshot descriptor")
        name = data[at:at + 32].split(b"\0", 1)[0]
        metadata[name] = struct.unpack_from("<Q", data, at + 32)[0]
        at += size
    else:
        raise ValueError("Missing compressed stackshot payload")
    expected = metadata.get(b"kcd_c_totalin", 0)
    encoded_size = metadata.get(b"kcd_c_totalout", 0)
    if metadata.get(b"kcd_c_type") != 1 or not 0 < expected <= SIZE_LIMIT or not 0 < encoded_size <= len(data) - at:
        raise ValueError("Unexpected stackshot compressed lengths or type")
    reader = zlib.decompressobj()
    payload = reader.decompress(data[at:at + encoded_size], expected + 1)
    if len(payload) != expected or not reader.eof:
        raise ValueError("Incomplete compressed stackshot")
    return HEADER.pack(STACKSHOT, 0, 0) + payload + bytes((-len(payload)) % 16) + HEADER.pack(END, 0, 0)


def port_labels(data):
    at = HEADER.size
    active = None
    info = {}
    while at + HEADER.size <= len(data):
        kind, size, key = HEADER.unpack_from(data, at)
        at += HEADER.size
        if size > len(data) - at:
            break
        payload = data[at:at + size]
        at += size
        if kind == 0x13 and size >= 4 and struct.unpack_from("<I", payload)[0] == 0x934:
            active = (key, {})
        elif active and kind == 0x935 and size >= 5:
            label, flags, domain = struct.unpack_from("<hHB", payload)
            active[1].update(id=label, flags=flags, domain=domain)
        elif active and kind == 0x936:
            active[1]["name"] = payload.split(b"\0", 1)[0].decode("utf-8", "replace")
        elif active and kind == 0x14 and active[0] == key:
            label = active[1]
            if "id" in label and "name" in label:
                info[label["id"]] = label["name"]
            active = None
        elif kind == END:
            break
    return info


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("snapshot", type=Path)
    parser.add_argument("--pid", type=int, default=221)
    args = parser.parse_args()
    with args.snapshot.open("rb") as source:
        raw = source.read(SIZE_LIMIT + 1)
    if len(raw) > SIZE_LIMIT:
        raise SystemExit("Capture exceeds the recovery size limit")
    decoder = runpy.run_path(str(Path(__file__).with_name("decode-windowserver-wait.py")))["decode"]
    try:
        data = uncompress(raw)
        result = decoder(data, args.pid)
    except (ValueError, zlib.error) as error:
        raise SystemExit(str(error)) from error
    labels = port_labels(data)
    for wait in result["waits"]:
        wait["kind"] = WAIT_NAMES.get(wait["wait_type"], "other")
        wait["special_reply"] = bool(wait.get("wait_flags", 0) & 1)
    for wait in result["waits"] + result["turnstiles"]:
        label = labels.get(wait.get("portlabel_id"))
        if label:
            wait["port_label"] = label
    print(json.dumps(result, indent=2))


if __name__ == "__main__":
    main()
