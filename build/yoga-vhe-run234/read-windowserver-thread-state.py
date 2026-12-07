#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Report WindowServer main and VSync thread state from a saved XNU stackshot."""
import argparse
from hashlib import sha256
import json
from pathlib import Path
import runpy
import struct

HERE = Path(__file__).resolve().parent
reader = runpy.run_path(str(HERE / "read-stuck-waits.py"))
decoder = runpy.run_path(str(HERE / "decode-windowserver-wait.py"))["decode"]
HEADER = reader["HEADER"]


def focused_state(data, focus, pid):
    scope, tasks = [], {}
    at = HEADER.size
    while at + HEADER.size <= len(data):
        kind, size, flags = HEADER.unpack_from(data, at)
        at += HEADER.size
        if size > len(data) - at:
            raise ValueError("Truncated kcdata record")
        details = data[at:at + size]
        at += size
        if kind == 0xf19158ed:
            break
        if kind == 0x13:
            scope.append((struct.unpack_from("<I", details)[0], flags))
            continue
        if kind == 0x14:
            scope.pop()
            continue
        if not scope or scope[0][0] != 0x903:
            continue
        task = tasks.setdefault(scope[0][1], {"threads": {}})
        if kind == 0x905 and len(details) >= 120:
            task["pid"] = struct.unpack_from("<i", details, 84)[0]
        if scope[-1][0] != 0x904 or scope[-1][1] not in focus:
            continue
        tid = scope[-1][1]
        thread = task["threads"].setdefault(tid, {})
        if kind == 0x906 and len(details) >= 96:
            thread_id, event, continuation = struct.unpack_from("<QQQ", details)
            if thread_id != tid:
                raise ValueError("Thread container and snapshot disagree")
            mask, = struct.unpack_from("<I", details, 88)
            thread.update(state_bits=mask, waiting=bool(mask & 1), runnable=bool(mask & 4),
                          uninterruptible=bool(mask & 8), wait_event=hex(event),
                          continuation=hex(continuation))
        elif 0x20 <= kind <= 0x2F and flags >> 32 in (0x90B, 0x914):
            thread["kernel_frame_count"] = flags & 0xFFFFFFFF
            payload = details[:size - (kind - 0x20)]
            thread["kernel_frames_sha256"] = sha256(payload).hexdigest()
    return next(task["threads"] for task in tasks.values() if task.get("pid") == pid)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("captures", nargs="+", type=Path)
    parser.add_argument("--pid", default=221, type=int)
    args = parser.parse_args()
    focus = {951, 2106}
    snapshots = []
    for path in args.captures:
        with path.open("rb") as file:
            raw = file.read(reader["SIZE_LIMIT"] + 1)
        if len(raw) > reader["SIZE_LIMIT"]:
            raise ValueError("Capture exceeds size limit")
        data = reader["uncompress"](raw)
        results = decoder(data, args.pid)
        labels = reader["port_labels"](data)
        summary = {"capture": path.name, "state": focused_state(data, focus, args.pid),
                   "waits": [], "turnstiles": []}
        for group in ("waits", "turnstiles"):
            for item in results[group]:
                if item["waiter"] in focus or item.get("owner") in focus:
                    label = labels.get(item.get("portlabel_id"))
                    if label:
                        item["port_label"] = label
                    if group == "waits":
                        item["wait_kind"] = reader["WAIT_NAMES"].get(item["wait_type"], "other")
                    summary[group].append(item)
        snapshots.append(summary)
    print(json.dumps(snapshots, indent=2))


if __name__ == "__main__":
    main()
