#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build the run233 monitor with a quiet boot and an early wait snapshot."""
from hashlib import file_digest
import json
from pathlib import Path
from shutil import copyfile

out = Path(__file__).resolve().parent
parent = out.parent / "yoga-vhe-run233"


def replace(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"Expected a single run234 anchor: {old!r}")
    return text.replace(old, new)


def refine_observer(observer):
    sampler = (out / "windowserver-stackshot.js").read_text(encoding="ascii").rstrip()
    functions = (out / "late-gui-observer.sh").read_text(encoding="ascii").rstrip()
    functions = replace(functions, "@STACKSHOT_JS@", sampler)
    observer = replace(observer, "YOGA_OBSERVER_SECONDS=620", "YOGA_OBSERVER_SECONDS=950")
    observer = replace(observer, '"$facts_pid" "$probe_pid";',
                       '"$facts_pid" "$probe_pid" "${raw_job:-}" "${text_job:-}";')
    observer = replace(observer, '"$work/probe-file" \n',
                       '"$work/probe-file" "$work/snapshot-pid" "$work/windowserver-stackshot.js"\n')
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


for name in ("xnuboot.bin", "monitor-pins.json"):
    copyfile(parent / name, out / name)

recipe = parent / "build-run233.py"
source = recipe.read_text(encoding="utf-8-sig").replace("233", "234")
source = replace(source, "    return prefix + start + observer + end + suffix",
                 "    return prefix + start + refine_observer(observer) + end + suffix")
exec(compile(source, str(recipe), "exec"),
     {"__file__": __file__, "__name__": "__main__", "refine_observer": refine_observer})

manifest_path = out / "manifest.json"
manifest = json.loads(manifest_path.read_text())
baseline = json.loads((parent / "manifest.json").read_text())
for key in ("monitor_bytes", "monitor_sha256", "guest_bytes", "guest_image_sha256",
            "auxkc_sha256", "trust_cache_sha256", "a7xx_install", "usb_console",
            "guest_time_budget_seconds", "full_console"):
    assert manifest[key] == baseline[key], f"Changed run233 baseline field: {key}"
with (out / "xnuboot.bin").open("rb") as stream:
    assert file_digest(stream, "sha256").hexdigest() == manifest["monitor_sha256"]
assert manifest["verification_run"] == "run234"
assert manifest["loader_sha256"] != baseline["loader_sha256"]

native = manifest["display_probe"]
native.pop("launch_at_observer_seconds")
native["start_after"] = "WindowServer raw stackshot attempt"
manifest["boot_experiment"] = {
    "parent": "run233",
    "diagnostics_start": "45 seconds after the first compositor log, or observer +575 seconds",
    "observer_seconds": 950,
    "raw_stackshot_budget_seconds": 105,
    "target_spindump_budget_seconds": 210,
}
manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
print("PASS run234 linked the delayed diagnostics with the exact run233 monitor", flush=True)
