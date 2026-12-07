import json
from pathlib import Path
data = Path("build/yoga-vhe-run228/hardware-logs/gpu-and-timeline-run227-228.json")
for record in json.loads(data.read_text(encoding="utf-8-sig")):
    t = record["boot_timeline"]
    print("seq", record["seq"], "timeline fields", ", ".join(t))
    hz = t["clock_hz"]
    for row in t["intervals"]:
        start = row.get("from_s", 0)
        if 270 <= start < 271:
            for key in sorted(row):
                if key.endswith("_ticks") and any(word in key for word in ("step", "read", "hvc", "tlb", "hold")):
                    print(key, f"{row[key] / hz:.4f} s")