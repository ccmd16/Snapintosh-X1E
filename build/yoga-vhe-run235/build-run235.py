#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build run235 with one guard lookup per step and a delayed WindowServer profile."""
from hashlib import file_digest
import json
from pathlib import Path

out = Path(__file__).resolve().parent
parent = out.parent / "yoga-vhe-run234"


def replace(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"Expected a single run235 anchor: {old!r}")
    return text.replace(old, new)


def refine_observer(observer):
    functions = (out / "late-gui-observer.sh").read_text(encoding="ascii").rstrip()
    observer = replace(observer, "YOGA_OBSERVER_SECONDS=620", "YOGA_OBSERVER_SECONDS=980")
    observer = replace(observer, '"$facts_pid" "$probe_pid";',
                       '"$facts_pid" "$probe_pid" "${snapshot_job:-}";')
    loop = "while (( SECONDS < observer_seconds )); do\n"
    observer = replace(observer, loop, functions + "\n" + loop + "    late_diagnostic_tick\n")

    for old, new in (
        ("!probe_started && SECONDS >= 415", "late_stage == 2 && !probe_started"),
        ("(( SECONDS >= next_checkpoint ))", "(( late_stage == 2 && SECONDS >= next_checkpoint ))"),
        ("(( SECONDS >= next_cpu_sample ))", "(( late_stage == 2 && SECONDS >= next_cpu_sample ))"),
        ("(( display_next < ${#display_targets[@]} ))",
         "(( late_stage == 2 && display_next < ${#display_targets[@]} ))"),
        ("(( net_next < ${#net_targets[@]} ))",
         "(( late_stage == 2 && net_next < ${#net_targets[@]} ))"),
        ("(( SECONDS >= next_flush ))", "(( late_stage == 2 && SECONDS >= next_flush ))"),
    ):
        observer = replace(observer, old, new)
    return observer


def sha256(path):
    with path.open("rb") as stream:
        return file_digest(stream, "sha256").hexdigest()


pins = json.loads((out / "monitor-pins.json").read_text())
baseline = json.loads((parent / "manifest.json").read_text())
monitor = out / "xnuboot.bin"
assert monitor.stat().st_size == pins["monitor_bytes"]
assert sha256(monitor) == pins["monitor_sha256"]
assert pins["monitor_sha256"] != baseline["monitor_sha256"]

recipe = out.parent / "yoga-vhe-run233" / "build-run233.py"
source = recipe.read_text(encoding="utf-8-sig").replace("233", "235")
source = replace(source, "    return prefix + start + observer + end + suffix",
                 "    return prefix + start + refine_observer(observer) + end + suffix")
exec(compile(source, str(recipe), "exec"),
     {"__file__": __file__, "__name__": "__main__", "refine_observer": refine_observer})

manifest_path = out / "manifest.json"
manifest = json.loads(manifest_path.read_text())
for key in ("guest_bytes", "guest_image_sha256", "auxkc_sha256", "trust_cache_sha256",
            "a7xx_install", "usb_console", "guest_time_budget_seconds", "full_console"):
    assert manifest[key] == baseline[key], f"Changed run234 baseline field: {key}"
for key in ("monitor_bytes", "monitor_sha256"):
    assert manifest[key] == pins[key], f"Linked monitor differs from build pins: {key}"
assert manifest["verification_run"] == "run235"
assert manifest["loader_sha256"] != baseline["loader_sha256"]

manifest["display_probe"].pop("launch_at_observer_seconds")
manifest["display_probe"]["start_after"] = "WindowServer no-IPC spindump attempt"
manifest["boot_experiment"] = {
    "parent": "run234",
    "diagnostics_start": "45 seconds after the first compositor log, or observer +575 seconds",
    "observer_seconds": 980,
    "target_spindump_flags": ["-onlyTarget", "-noIPC", "-noBinary"],
    "target_spindump_budget_seconds": 180,
    "fallback_sample_budget_seconds": 150,
    "monitor_change": "Reuse one canonical guard lookup in the debug single-step handler",
}
manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
print("PASS run235 linked the verified monitor and delayed WindowServer capture", flush=True)
