#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Compare equal 15-second intervals from the two observed Yoga boots."""
import json
from pathlib import Path

here = Path(__file__).resolve().parent
previous = here.parent / "yoga-vhe-run232"
clock = json.loads((here / "run233-stop-timeline.json").read_text())["clock_hz"]
assert clock == 19200000
fields = ("lock_hold_ticks", "single_step_hold_ticks", "data_abort_hold_ticks",
          "iabort_hold_ticks", "sysreg_hold_ticks", "ans_xhci_read_ticks")

def read_intervals(path):
    rows = json.loads(path.read_text(encoding="utf-8-sig"))
    if isinstance(rows, list) and len(rows) == 1 and "boot_timeline" in rows[0]:
        metadata = rows[0]["boot_timeline"]
        assert metadata["clock_hz"] == clock, path
        rows = metadata["intervals"]
    if isinstance(rows, dict):
        rows = rows["intervals"]
    assert len(rows) == 32 and all(name in rows[0] for name in fields), path
    assert all(abs(row["from_s"] - i * 15) < 0.01 and abs(row["to_s"] - (i + 1) * 15) < 0.01
               for i, row in enumerate(rows)), path
    return rows

a = read_intervals(previous / "run232-boot-timeline.json")
b = read_intervals(here / "run233-boot-timeline.json")
comparison = []
for begin, end in ((0, 165), (165, 315), (315, 405), (405, 480), (0, 405), (0, 480)):
    row = {"from_s": begin, "to_s": end}
    for field in fields:
        old = sum(item[field] for item in a[begin // 15:end // 15]) / clock
        new = sum(item[field] for item in b[begin // 15:end // 15]) / clock
        row[field.replace("_ticks", "_s")] = {"run232": round(old, 3), "run233": round(new, 3),
                                              "delta": round(new - old, 3)}
    comparison.append(row)
(here / "run233-timeline-comparison.json").write_text(json.dumps(comparison, indent=2) + "\n")
for row in comparison:
    print(json.dumps(row, separators=(",", ":")))
