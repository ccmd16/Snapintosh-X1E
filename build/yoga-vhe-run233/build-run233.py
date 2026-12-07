#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build Yoga's live-GUI test using the existing signed native probe."""
import json
from pathlib import Path
import runpy
import subprocess

out = Path(__file__).resolve().parent
build = out.parent
baseline = build / "yoga-vhe-run232"
probe_dir = build / "yoga-vhe-run221"
probe_start = 415
probe_limit = 180


def replace(source, old, new, count=1):
    if source.count(old) != count:
        raise ValueError(f"Expected {count} occurrence(s) of {old!r}")
    return source.replace(old, new)


def prepare_stage(script, lba, size, sha, cdhash):
    script = replace(script, "report=$logs/SnapintoshGUIProbe233.txt", r"""boot_stamp=$(/usr/sbin/sysctl -n kern.boottime)
[[ "$boot_stamp" =~ sec[[:space:]]*=[[:space:]]*([0-9]+),[[:space:]]*usec[[:space:]]*=[[:space:]]*([0-9]+) ]] || fail "Missing guest boot timestamp."
report=$logs/SnapintoshGUIProbe233-${BASH_REMATCH[1]}-${BASH_REMATCH[2]}.txt""")
    staged = "        printf 'YOGA_GUI_STAGED\\n'"
    script = replace(script, staged, '        printf \'YOGA_GUI_REPORT path=%s\\n\' "${report##*/}"\n' + staged)

    prefix, start, body = script.partition("<<'YOGA_GUI_OBSERVER'\n")
    observer, end, suffix = body.partition("\nYOGA_GUI_OBSERVER\n")
    assert start and end
    observer = replace(observer, "facts_pid=\nnet_pid=", "net_pid=")
    observer = replace(observer, "serial_started=0\nobserver_seconds=",
                       "serial_started=0\nfacts_pid=\nobserver_seconds=")
    observer = replace(observer, '"$flusher" "$facts_pid" "$serial_job";',
                       '"$serial_job" "$flusher" "$facts_pid";')
    configure = runpy.run_path(str(probe_dir / "probe-observer.py"))["configure_probe"]
    observer = configure(observer, lba, size, sha, cdhash)
    observer = replace(observer, "probe_started=0\n", 'probe_started=0\nprobe_log=${report%.txt}-NativeAlloc.txt\n')
    observer = replace(observer, '"$work/probe-log" "$work"/probe-result-*.json', "")
    observer = replace(observer, '"$work/probe-log"', '"$probe_log"', count=2)
    observer = replace(observer, "SECONDS >= 520 && SECONDS + 55 <= observer_seconds",
                       f"SECONDS >= {probe_start} && SECONDS + {probe_limit + 10} <= observer_seconds")
    observer = replace(observer, "display_test_deadline=$((SECONDS + 45))",
                       f"display_test_deadline=$((SECONDS + {probe_limit}))")
    observer = replace(observer, '            wait "$probe_pid" 2>/dev/null || :\n', "")
    observer = replace(observer, "            probe_file=$work/probe-file\n",
                       "            probe_file=$work/probe-file\n"
                       "            printf 'YOGA_NATIVE_IO_READ_BEGIN elapsed=%s\\n' \"$SECONDS\"\n")
    observer = replace(observer, '            /bin/chmod 700 "$probe_file"\n',
                       "            printf 'YOGA_NATIVE_IO_SHA_OK elapsed=%s\\n' \"$SECONDS\"\n"
                       '            /bin/chmod 700 "$probe_file"\n')
    observer = replace(observer, '            exec "$probe_file" --wait 8 --hold 8 --report-base "$work/probe-result"',
                       "            printf 'YOGA_NATIVE_IO_EXEC signature=verified elapsed=%s\\n' \"$SECONDS\"\n"
                       '            exec "$probe_file" --no-swap')
    return prefix + start + observer + end + suffix


recipe = build / "yoga-vhe-run230/build-run230.py"
loader = recipe.read_text(encoding="utf-8-sig")
loader = replace(loader, "GUI_RUN = 230", "GUI_RUN = 233")
for prefix in ("snapdiag=", "SnapintoshGUIProbe", "org.snapintosh.yoga-serial-run"):
    loader = replace(loader, prefix + "230", prefix + "233", count=2)
loader = replace(loader, 'pins = json.loads((cdc / "monitor-pins.json").read_text())',
                 'pins = json.loads((out / "monitor-pins.json").read_text())')
loader = replace(loader,
    'assert pins["monitor_sha256"] == "236780c71153ffc2f14c8982ed42211524d452875eb1c06311fc1f781efb1dd3"\n', "")
loader = replace(loader,
    'assert sha(cdc / "xnuboot.bin") == pins["monitor_sha256"]\n'
    'copyfile(cdc / "xnuboot.bin", out / "xnuboot.bin")\n'
    'copyfile(cdc / "monitor-pins.json", out / "monitor-pins.json")',
    'assert sha(out / "xnuboot.bin") == pins["monitor_sha256"]')
watchdog = """source = replace(source, '        watchdog_s = native_module["WATCHDOG"]', '        watchdog_s = live_budget')"""
# Seed the retained signed probe after assembling the observer so only the
# native allocation check gets scheduled.
extra = r"""source = replace(source, '        defines.append("SNAPBOOT_YOGA_FW_PREFLIGHT=1")',
                 '        defines.extend(["SNAPBOOT_YOGA_FW_PREFLIGHT=1", "SNAPBOOT_YOGA_FULL_CONSOLE=1"])')
probe_metadata = json.loads((build / "yoga-vhe-run226/manifest.json").read_text())["display_probe"]
package = r'''probe_dir = build / "yoga-vhe-run221"
display_probe = probe_dir / "display-probe"
probe_bytes = probe_metadata["bytes"]
probe_sha = probe_metadata["sha256"]
probe_cdhash = probe_metadata["cdhash"]
assert probe_cdhash == retained_probe_cdhash
assert (probe_dir / "commit.txt").read_text().strip() == probe_metadata["commit"]
assert display_probe.stat().st_size == probe_bytes and sha(display_probe) == probe_sha
assert f"CDHash={probe_cdhash}" in (probe_dir / "signing.txt").read_text().splitlines()
assert probe_metadata["lba"] == tail_lba + control
probe_end = control * block + ((probe_bytes + block - 1) // block) * block
assert probe_end <= (edge - 5) * block
manifest["display_probe"] = {key: probe_metadata[key] for key in
    ("actions_run", "commit", "artifact", "sha256", "cdhash", "bytes", "lba")}
script = prepare_stage(script, tail_lba + control, probe_bytes, probe_sha, probe_cdhash)
'''
source = replace(source, 'script_path = out / "guest-stage.sh"', package + 'script_path = out / "guest-stage.sh"')
"""
loader = replace(loader, watchdog, watchdog + "\n" + extra.rstrip("\n"))
loader = replace(loader, '"trial_run": GUI_RUN, "live_sources": staged,',
                 '"trial_run": GUI_RUN, "live_sources": staged, "prepare_stage": prepare_stage, "probe_metadata": probe_metadata,')
loader = replace(loader, "PASS run230 reuses the run229 monitor and the pinned run228 graphics inputs",
                 "PASS run233 linked the signed native allocation probe")
exec(compile(loader, str(recipe), "exec"),
     {"__file__": __file__, "__name__": "__main__", "prepare_stage": prepare_stage})

stage = (out / "guest-stage.sh").read_text()
observer = stage.split("<<'YOGA_GUI_OBSERVER'\n", 1)[1].split("\nYOGA_GUI_OBSERVER\n", 1)[0]
subprocess.run(["bash", "-n"], input=observer, text=True, check=True)
assert stage.count("YOGA_GUI_REPORT path=") == 1
assert observer.count('exec "$probe_file" --no-swap') == 1
assert "YOGA_NATIVE_IO_EXEC signature=verified" in observer and "YOGA_IOSURFACE_JOB_BEGIN" not in observer
manifest_path = out / "manifest.json"
manifest = json.loads(manifest_path.read_text())
parent = json.loads((baseline / "manifest.json").read_text())
for key in ("guest_bytes", "guest_image_sha256", "auxkc_sha256", "trust_cache_sha256",
            "a7xx_install", "usb_console", "guest_time_budget_seconds"):
    assert manifest[key] == parent[key], f"run232 reference changed: {key}"
assert manifest["verification_run"] == "run233"
assert manifest["monitor_sha256"] != parent["monitor_sha256"]
manifest["full_console"] = parent["full_console"]
manifest["gui_probe"]["report"] = "/Library/Logs/SnapintoshGUIProbe233-{boot_seconds}-{boot_microseconds}.txt"
manifest["display_probe"].update(launch_at_observer_seconds=probe_start, budget_seconds=probe_limit,
    arguments=["--no-swap"], report="/Library/Logs/SnapintoshGUIProbe233-{boot_seconds}-{boot_microseconds}-NativeAlloc.txt")
manifest["boot_experiment"] = {"parent":"run232", "step_batch_instructions":["CSEL","CSINC","CSINV","CSNEG"]}
manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
print("PASS unchanged guest, GPU signing inputs, USB console and watchdog; observer syntax valid", flush=True)
