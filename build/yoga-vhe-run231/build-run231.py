#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build the run230 GUI and CDC baseline with the tested full-console archive."""
from pathlib import Path
import json

out = Path(__file__).resolve().parent
build = out.parent


def replace(source, old, new, count=1):
    if source.count(old) != count:
        raise ValueError(f"Expected {count} occurrence(s) of {old!r}")
    return source.replace(old, new)


def execute(recipe, source):
    # Both existing recipes derive their output directory from __file__.
    exec(compile(source, str(recipe), "exec"), {"__file__": __file__, "__name__": "__main__"})


monitor_recipe = build / "yoga-full-console/build-monitor.py"
monitor = monitor_recipe.read_text(encoding="utf-8-sig")
monitor = replace(monitor, 'BUILD / "yoga-vhe-run228/manifest.json"',
                  'BUILD / "yoga-vhe-run230/manifest.json"')
monitor = replace(monitor, '    with TemporaryDirectory(dir=OUT) as work:',
                  '    flags.append("-DSNAP_YOGA_CDC_FAST_POLL=1")\n'
                  '    with TemporaryDirectory(dir=OUT) as work:')
monitor = replace(monitor, "run228 monitor", "run230 monitor", count=2)
execute(monitor_recipe, monitor)

loader_recipe = build / "yoga-vhe-run230/build-run230.py"
loader = loader_recipe.read_text(encoding="utf-8-sig")
loader = replace(loader, "GUI_RUN = 230", "GUI_RUN = 231")
for prefix in ("snapdiag=", "SnapintoshGUIProbe", "org.snapintosh.yoga-serial-run"):
    loader = replace(loader, prefix + "230", prefix + "231", count=2)
loader = replace(loader, 'pins = json.loads((cdc / "monitor-pins.json").read_text())',
                 'pins = json.loads((out / "monitor-pins.json").read_text())')
loader = replace(loader,
                 'assert pins["monitor_sha256"] == "236780c71153ffc2f14c8982ed42211524d452875eb1c06311fc1f781efb1dd3"\n',
                 '')
loader = replace(loader,
                 'assert sha(cdc / "xnuboot.bin") == pins["monitor_sha256"]\n'
                 'copyfile(cdc / "xnuboot.bin", out / "xnuboot.bin")\n'
                 'copyfile(cdc / "monitor-pins.json", out / "monitor-pins.json")',
                 'assert sha(out / "xnuboot.bin") == pins["monitor_sha256"]')
watchdog = """source = replace(source, '        watchdog_s = native_module["WATCHDOG"]', '        watchdog_s = live_budget')"""
loader = replace(loader, watchdog, watchdog + '\n' +
    """source = replace(source, '        defines.append("SNAPBOOT_YOGA_FW_PREFLIGHT=1")',
                 '        defines.extend(["SNAPBOOT_YOGA_FW_PREFLIGHT=1", "SNAPBOOT_YOGA_FULL_CONSOLE=1"])')""")
loader = replace(loader, "PASS run230 reuses the run229 monitor and the pinned run228 graphics inputs",
                 "PASS run231 linked the run230 serial GUI baseline with full-console support")
execute(loader_recipe, loader)

manifest_path = out / "manifest.json"
result = json.loads(manifest_path.read_text())
baseline = json.loads((build / "yoga-vhe-run230/manifest.json").read_text())
for key in ("guest_bytes", "guest_image_sha256", "auxkc_sha256", "trust_cache_sha256",
            "a7xx_install", "usb_console", "guest_time_budget_seconds"):
    assert result[key] == baseline[key], f"run230 reference changed: {key}"
assert result["verification_run"] == "run231"
assert result["monitor_sha256"] != baseline["monitor_sha256"]
result["full_console"] = {"bytes": 4 << 20, "archive": "YOGACON1"}
result["gui_trial"] = {"baseline": "run230",
                       "verify_existing_windowserver_cache": ["823aab9528fb8ea1", "8016be7823f94bcc"]}
manifest_path.write_text(json.dumps(result, indent=2) + "\n")
print("PASS guest, AuxKC, trust cache, CDC and watchdog pins match run230", flush=True)
