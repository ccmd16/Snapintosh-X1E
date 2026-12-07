#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build the resident console with per-boot reports and automatic surface probes."""
from hashlib import file_digest
import json
from pathlib import Path
from shutil import copyfile
import subprocess

out = Path(__file__).resolve().parent
build = out.parent
previous = build / "yoga-vhe-run231"


def replace(source, old, new, count=1):
    if source.count(old) != count:
        raise ValueError(f"Expected {count} occurrence(s) of {old!r}")
    return source.replace(old, new)


def prepare_stage(script):
    script = replace(script, "report=$logs/SnapintoshGUIProbe232.txt", r"""boot_stamp=$(/usr/sbin/sysctl -n kern.boottime)
[[ "$boot_stamp" =~ sec[[:space:]]*=[[:space:]]*([0-9]+),[[:space:]]*usec[[:space:]]*=[[:space:]]*([0-9]+) ]] || fail "Missing guest boot timestamp."
report=$logs/SnapintoshGUIProbe232-${BASH_REMATCH[1]}-${BASH_REMATCH[2]}.txt""")
    staged = '        printf \'YOGA_GUI_STAGED\\n\''
    script = replace(script, staged, '        printf \'YOGA_GUI_REPORT path=%s\\n\' "${report##*/}"\n' + staged)
    probe = (previous / "yoga-iosurface-probe.js").read_text(encoding="utf-8-sig").rstrip("\n")
    assert "\nYOGA_SURFACE_JS\n" not in probe
    surface = r"""surface_started=0
start_surface_checks() {
    (
        trap '' HUP
        umask 077
        surface_work=$(/usr/bin/mktemp -d "${report%.txt}.surface.XXXXXXXX")
        trap '/bin/rm -f "$surface_work/probe.js"; /bin/rmdir "$surface_work"' EXIT
        /bin/cat >"$surface_work/probe.js" <<'YOGA_SURFACE_JS'
@PROBE@
YOGA_SURFACE_JS
        run_surface_job() {
            local label=$1 budget=$2 child deadline rc=0
            shift 2
            printf 'YOGA_IOSURFACE_JOB_BEGIN case=%s elapsed=%s\n' "$label" "$SECONDS"
            "$@" &
            child=$!
            deadline=$((SECONDS + budget))
            while kill -0 "$child" 2>/dev/null; do
                if (( SECONDS >= deadline )); then
                    printf 'YOGA_IOSURFACE_JOB_TIMEOUT case=%s elapsed=%s\n' "$label" "$SECONDS"
                    kill -TERM "$child" 2>/dev/null || :
                    /bin/sleep 2
                    kill -KILL "$child" 2>/dev/null || :
                    return 0
                fi
                /bin/sleep 2
            done
            wait "$child" || rc=$?
            printf 'YOGA_IOSURFACE_JOB_EXIT case=%s rc=%s elapsed=%s\n' "$label" "$rc" "$SECONDS"
        }
        for mode in small panel panel-stride; do
            run_surface_job "$mode" 75 /usr/bin/osascript -l JavaScript "$surface_work/probe.js" "$mode"
        done
        ws=$(/usr/bin/pgrep -x WindowServer | /usr/bin/head -n 1)
        if [[ "$ws" =~ ^[0-9]+$ && -x /usr/sbin/spindump ]]; then
            run_surface_job spindump 120 /usr/sbin/spindump "$ws" 2 10 -file "${report%.txt}-WindowServer.spindump"
        fi
        printf 'YOGA_IOSURFACE_COMPLETE elapsed=%s\n' "$SECONDS"
        /bin/sync
    ) </dev/null >"${report%.txt}-IOSurface.txt" 2>&1 &
}
"""
    loop = 'while (( SECONDS < observer_seconds )); do\n    if (( !serial_started'
    return replace(script, loop, surface.replace("@PROBE@", probe) +
        'while (( SECONDS < observer_seconds )); do\n'
        '    if (( !surface_started && SECONDS >= 415 )); then\n'
        '        surface_started=1\n'
        '        start_surface_checks\n'
        '    fi\n'
        '    if (( !serial_started')


for name in ("xnuboot.bin", "monitor-pins.json"):
    copyfile(previous / name, out / name)
recipe = build / "yoga-vhe-run230/build-run230.py"
loader = recipe.read_text(encoding="utf-8-sig")
loader = replace(loader, "GUI_RUN = 230", "GUI_RUN = 232")
for prefix in ("snapdiag=", "SnapintoshGUIProbe", "org.snapintosh.yoga-serial-run"):
    loader = replace(loader, prefix + "230", prefix + "232", count=2)
loader = replace(loader, 'pins = json.loads((cdc / "monitor-pins.json").read_text())',
                 'pins = json.loads((out / "monitor-pins.json").read_text())')
loader = replace(loader,
    'assert pins["monitor_sha256"] == "236780c71153ffc2f14c8982ed42211524d452875eb1c06311fc1f781efb1dd3"\n', '')
loader = replace(loader,
    'assert sha(cdc / "xnuboot.bin") == pins["monitor_sha256"]\n'
    'copyfile(cdc / "xnuboot.bin", out / "xnuboot.bin")\n'
    'copyfile(cdc / "monitor-pins.json", out / "monitor-pins.json")',
    'assert sha(out / "xnuboot.bin") == pins["monitor_sha256"]')
watchdog = """source = replace(source, '        watchdog_s = native_module["WATCHDOG"]', '        watchdog_s = live_budget')"""
extra = r"""source = replace(source, '        defines.append("SNAPBOOT_YOGA_FW_PREFLIGHT=1")',
                 '        defines.extend(["SNAPBOOT_YOGA_FW_PREFLIGHT=1", "SNAPBOOT_YOGA_FULL_CONSOLE=1"])')
source = replace(source, 'script_path = out / "guest-stage.sh"',
                 'script = prepare_stage(script)\nscript_path = out / "guest-stage.sh"')
"""
loader = replace(loader, watchdog, watchdog + "\n" + extra.rstrip("\n"))
loader = replace(loader, '"trial_run": GUI_RUN, "live_sources": staged,',
                 '"trial_run": GUI_RUN, "live_sources": staged, "prepare_stage": prepare_stage,')
loader = replace(loader, "PASS run230 reuses the run229 monitor and the pinned run228 graphics inputs",
                 "PASS run232 linked with per-boot reports and a background IOSurface probe")
exec(compile(loader, str(recipe), "exec"),
     {"__file__": __file__, "__name__": "__main__", "prepare_stage": prepare_stage})

stage = (out / "guest-stage.sh").read_text()
observer = stage.split('<<\'YOGA_GUI_OBSERVER\'\n', 1)[1].split('\nYOGA_GUI_OBSERVER\n', 1)[0]
subprocess.run(["bash", "-n"], input=observer, text=True, check=True)
assert stage.count("YOGA_GUI_REPORT path=") == 1
assert observer.count("YOGA_IOSURFACE_COMPLETE") == 1
manifest_path = out / "manifest.json"
manifest = json.loads(manifest_path.read_text())
baseline = json.loads((previous / "manifest.json").read_text())
for key in ("guest_bytes", "guest_image_sha256", "auxkc_sha256", "trust_cache_sha256",
            "monitor_sha256", "a7xx_install", "usb_console", "guest_time_budget_seconds"):
    assert manifest[key] == baseline[key], f"run231 reference changed: {key}"
assert manifest["verification_run"] == "run232"
manifest["full_console"] = baseline["full_console"]
manifest["gui_probe"]["report"] = "/Library/Logs/SnapintoshGUIProbe232-{boot_seconds}-{boot_microseconds}.txt"
with (previous / "yoga-iosurface-probe.js").open("rb") as probe_file:
    manifest["iosurface_probe"] = {"start_observer_seconds": 415,
                                  "sha256": file_digest(probe_file, "sha256").hexdigest()}
manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
print("PASS unchanged monitor, graphics pins, resident CDC and watchdog; observer syntax valid", flush=True)
