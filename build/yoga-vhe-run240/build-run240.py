#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build run240 with the same guest, graphics inputs, and observations as run239."""
import json
from pathlib import Path

out = Path(__file__).resolve().parent
parent = out.parent / "yoga-vhe-run239"
recipe = parent / "build-run239.py"
code = recipe.read_text(encoding="utf-8-sig").replace("239", "240")
exec(compile(code, str(recipe), "exec"), {"__file__": __file__, "__name__": "__main__"})

manifest_path = out / "manifest.json"
manifest = json.loads(manifest_path.read_text())
baseline = json.loads((parent / "manifest.json").read_text())
same = ("profile", "layout_source", "ans_window_bytes", "ans_reservation_pa",
        "gpu_pool_reservation_pa", "gpu_pool_reservation_bytes", "adreno_chip_id",
        "auxkc_sha256", "trust_cache_entries", "trust_cache_sha256", "host_region",
        "host_required_bytes", "guest_bytes", "guest_and_bootstrap_end", "guest_time_budget_seconds",
        "device_tree_va", "device_tree_bytes", "work_pa", "work_bytes", "report_pa", "report_bytes",
        "guest_image_bytes", "guest_image_sha256", "display_probe", "usb_console",
        "monitor_step_rearm_writes", "yoga_firmware_preflight", "monitor_service_detail", "full_console")
for key in same:
    current = manifest[key]
    if key == "display_probe":
        assert current["report"] == baseline[key]["report"].replace("SnapintoshGUIProbe239-", "SnapintoshGUIProbe240-")
        current = {**current, "report": baseline[key]["report"]}
    if current != baseline[key]:
        raise ValueError(f"run240 changes baseline input {key}")
for key in ("loader_sha256", "monitor_sha256"):
    if manifest[key] == baseline[key]:
        raise ValueError(f"run240 unexpectedly reused {key}")
manifest["prior_install_snaplog_seq"] = 172
manifest["boot_experiment"]["parent"] = "run239"
manifest["boot_experiment"]["startup_optimization"] = (
    "Reuse the validated EL2 step translation guard; retain SNAP_YOGA_STEP_BITFIELD=1"
)
manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
print("PASS run240 loader pins, unchanged graphics and guest inputs")
