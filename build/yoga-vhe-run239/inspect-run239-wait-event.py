#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Compare WindowServer's scheduling event with peers in its diagnostic capture."""
import json
import runpy
import struct
from pathlib import Path

root = Path(__file__).resolve().parent
decoder = runpy.run_path(str(root.parent / "yoga-vhe-run234" / "read-stuck-waits.py"))
capture = root / "SnapintoshGUIProbe239-1796461099-763336-WindowServer-spindump-stuck.buf"
with capture.open("rb") as source:
    raw = source.read(4 * 1024 * 1024 + 1)
if len(raw) > 4 * 1024 * 1024:
    raise ValueError("Oversized diagnostic capture")
data = decoder["uncompress"](raw)
header = decoder["HEADER"]
scope, contexts = [], []
position = header.size
while position + header.size <= len(data):
    kind, size, flags = header.unpack_from(data, position)
    position += header.size
    if size > len(data) - position:
        raise ValueError("Truncated record")
    payload = memoryview(data)[position:position + size]
    position += size
    if kind == decoder["END"]:
        break
    if kind == 0x13:
        scope.append((struct.unpack_from("<I", payload)[0], flags))
    elif kind == 0x14:
        if not scope or scope[-1][1] != flags:
            raise ValueError("Mismatched container")
        scope.pop()
    elif kind == 0x906 and scope and scope[-1][0] == 0x904 and size >= 24:
        thread, event, continuation = struct.unpack_from("<QQQ", payload)
        if thread == scope[-1][1]:
            contexts.append((thread, event, continuation, scope[0][1]))
main, = (entry for entry in contexts if entry[0] == 950)
matches = [entry for entry in contexts if entry[1] == main[1] and entry[0] != main[0]]
result = {"main_thread": main[0], "wait_event_present": bool(main[1]),
          "continuation_present": bool(main[2]), "threads_with_same_event": len(matches),
          "same_task_threads": sum(entry[3] == main[3] for entry in matches),
          "same_continuation": sum(entry[2] == main[2] for entry in matches)}
print(json.dumps(result, indent=2))
