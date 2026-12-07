#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Read only wait-capture metadata for the stable WindowServer thread."""
from pathlib import Path
import json
import re
import runpy
import struct
import sys

here = Path(__file__).resolve().parent
parent = here.parent / "yoga-vhe-run234"
read = runpy.run_path(str(parent / "read-stuck-waits.py"))
HEADER = read["HEADER"]


def inspect(data):
    scope = []
    metadata = {"retains_kernel_symbols": None, "frames": [], "kernel_cache": None,
                "kernel_modules": 0, "same_wait_peers": 0}
    at = HEADER.size
    while at + HEADER.size <= len(data):
        kind, size, flags = HEADER.unpack_from(data, at)
        at += HEADER.size
        if size > len(data)-at:
            raise ValueError("Short stackshot record")
        payload = data[at:at + size]
        at += size
        if kind == 0xf19158ed:
            break
        if kind == 0x13:
            scope.append((struct.unpack_from("<I", payload)[0], flags))
            continue
        if kind == 0x14:
            if not scope or scope[-1][1] != flags:
                raise ValueError("Mismatched stackshot container")
            scope.pop()
            continue
        if kind == 0x90e:
            args = payload.split(b"\0", 1)[0].decode("ascii", "replace")
            metadata["retains_kernel_symbols"] = bool(re.search(r"(?:^|\s)keepsyms=1(?:\s|$)", args))
        elif kind == 0x91c and size >= 24:
            metadata["kernel_cache"] = {"load_address": hex(struct.unpack_from("<Q", payload)[0]),
                                        "uuid": payload[8:24].hex()}
        elif kind == 0x906 and scope and scope[-1][0] == 0x904 and size >= 16:
            thread, event = struct.unpack_from("<QQ", payload)
            if thread != 951 and event == 0x3c797821b5876c95:
                metadata["same_wait_peers"] += 1
        elif 0x20 <= kind <= 0x2f:
            elem, count = flags >> 32, flags & 0xffffffff
            if elem == 0x92e and not scope:
                metadata["kernel_modules"] += count
            if scope and scope[-1] == (0x904, 951) and elem in (0x90b, 0x914):
                used = size - (kind - 0x20)
                stride = 16 if elem == 0x90b else 8
                if count * stride != used:
                    raise ValueError("Unexpected kernel frame vector")
                metadata["frames"] = [hex(struct.unpack_from("<Q", payload, index * stride)[0])
                                      for index in range(count)]
                metadata["frame_record"] = hex(elem)
    if not metadata["frames"]:
        raise ValueError("Missing focused kernel frames")
    return metadata


if __name__ == "__main__":
    results = []
    for name in sys.argv[1:]:
        path = parent / name
        with path.open("rb") as source:
            raw = source.read(read["SIZE_LIMIT"] + 1)
        if len(raw) > read["SIZE_LIMIT"]:
            raise ValueError("Oversize kernel wait capture")
        results.append({"capture": name, **inspect(read["uncompress"](raw))})
    print(json.dumps(results, indent=2))
