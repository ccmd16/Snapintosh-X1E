#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Extract only WindowServer wait and turnstile records from a targeted XNU stackshot."""
import argparse
import json
from pathlib import Path
import struct

# Layouts follow Apple's osfmk/kern/kcdata.h. The owner and context fields
# retain their recorded meanings because the interpretation depends on wait_type.
HEADER = struct.Struct("<IIQ")
START, END = 0x59A25807, 0xF19158ED
CONTAINER_BEGIN, CONTAINER_END = 0x13, 0x14
TASK, THREAD = 0x903, 0x904
TASK_SNAPSHOT, THREAD_NAME = 0x905, 0x909
WAIT, TURNSTILE = 0x91D, 0x929
LIMIT = 8 * 1024 * 1024


def decode(data, pid):
    if not 32 <= len(data) <= LIMIT or HEADER.unpack_from(data)[:2] != (START, 0):
        raise ValueError("Expected an uncompressed stackshot header")
    offset = HEADER.size
    containers, tasks = [], {}
    while offset + HEADER.size <= len(data):
        kind, length, flags = HEADER.unpack_from(data, offset)
        offset += HEADER.size
        if length % 16 or length > len(data) - offset:
            raise ValueError("Invalid stackshot record length")
        body = data[offset:offset + length]
        offset += length

        if kind == END:
            if length or containers or any(data[offset:]):
                raise ValueError("Invalid stackshot terminator")
            break
        if kind == CONTAINER_BEGIN:
            if len(body) < 4:
                raise ValueError("Missing container type")
            scope = struct.unpack_from("<I", body)[0]
            containers.append((scope, flags))
            if scope == TASK:
                if flags in tasks or len(containers) != 1:
                    raise ValueError("Duplicate or nested task container")
                tasks[flags] = {"threads": {}, "waits": [], "turnstiles": []}
            continue
        if kind == CONTAINER_END:
            if not containers or containers[-1][1] != flags or length:
                raise ValueError("Unbalanced stackshot containers")
            containers.pop()
            continue
        if not containers or containers[0][0] != TASK:
            continue
        task = tasks[containers[0][1]]
        scope, scope_id = containers[-1]
        if kind == TASK_SNAPSHOT and scope == TASK:
            if len(body) < 120 or "pid" in task:
                raise ValueError("Invalid task snapshot")
            task["pid"] = struct.unpack_from("<i", body, 84)[0]
            task["name"] = body[88:120].split(b"\0", 1)[0].decode("utf-8", "replace")
        elif kind == THREAD_NAME and scope == THREAD:
            task["threads"][scope_id] = body.split(b"\0", 1)[0].decode("utf-8", "replace")
        elif 0x20 <= kind <= 0x2F and flags >> 32 in (WAIT, TURNSTILE):
            count = flags & 0xFFFFFFFF
            pad = kind - 0x20
            if pad > length or (not count and length != pad):
                raise ValueError("Invalid wait array geometry")
            if not count:
                continue
            stride, remainder = divmod(length - pad, count)
            element_type = flags >> 32
            supported = (25, 31) if element_type == WAIT else (26, 28)
            if remainder or stride not in supported:
                raise ValueError(f"Unsupported stackshot wait record size {stride}")
            for pos in range(0, count * stride, stride):
                if element_type == WAIT:
                    owner, waiter, context, wait_type = struct.unpack_from("<QQQB", body, pos)
                    row = {"waiter": waiter, "owner": owner, "context": hex(context), "wait_type": wait_type}
                    if stride == 31:
                        row["portlabel_id"], row["wait_flags"] = struct.unpack_from("<hI", body, pos + 25)
                    task["waits"].append(row)
                else:
                    waiter, context, priority, hops, state = struct.unpack_from("<QQBBQ", body, pos)
                    turnstile = {"waiter": waiter, "context": hex(context),
                                 "priority": priority, "hops": hops, "flags": state}
                    if stride == 28:
                        turnstile["portlabel_id"] = struct.unpack_from("<h", body, pos + 26)[0]
                    task["turnstiles"].append(turnstile)
    else:
        raise ValueError("Incomplete stackshot")

    targets = [task for task in tasks.values() if task.get("pid") == pid and task.get("name") == "WindowServer"]
    if len(targets) != 1:
        raise ValueError("Expected one matching WindowServer task")
    target = targets[0]
    for row in target["waits"] + target["turnstiles"]:
        row["thread_name"] = target["threads"].get(row["waiter"])
    return target


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("stackshot", type=Path)
    parser.add_argument("--pid", type=int, required=True)
    args = parser.parse_args()
    with args.stackshot.open("rb") as stream:
        data = stream.read(LIMIT + 1)
    try:
        print(json.dumps(decode(data, args.pid), indent=2))
    except ValueError as error:
        raise SystemExit(str(error)) from error


if __name__ == "__main__":
    main()
