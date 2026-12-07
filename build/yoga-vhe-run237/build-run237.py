#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build the renewable Yoga trial and a signed end-to-end display check."""
from hashlib import file_digest
import json
from pathlib import Path

out = Path(__file__).resolve().parent
base = out.parent / "yoga-vhe-run236"

observer_addition = r'''
late_stage=0
late_due=575
late_reason=deadline
saw_compositor=0
stream_fragment=
snapshot_pid=
snapshot_job=
snapshot_path=${report%.txt}-WindowServer.live-sample.txt
snapshot_status=${report%.txt}-WindowServer.snapshot-status.txt
exec 9<"$stream"

arm_display_probe() {
    late_stage=2
    next_checkpoint=$((SECONDS + 18))
    next_cpu_sample=$((SECONDS + 105))
    display_targets=("$((SECONDS + 18))" "$((SECONDS + 115))")
    net_targets=("$((SECONDS + 130))")
    next_flush=$SECONDS
}

start_display_sample() {
    (
        pid=$snapshot_pid
        if [[ ! "$pid" =~ ^[1-9][0-9]*$ ]]; then
            pid=$(/usr/bin/pgrep -x WindowServer) || pid=
        fi
        if [[ ! "$pid" =~ ^[1-9][0-9]*$ ]]; then
            printf 'YOGA237_SAMPLE_NO_TARGET\n'
            exit 1
        fi
        printf 'YOGA237_SAMPLE_BEGIN pid=%s\n' "$pid"
        ulimit -f 8192
        exec /usr/bin/sample "$pid" 2 5 -file "$snapshot_path"
    ) </dev/null >>"$snapshot_status" 2>&1 &
    snapshot_job=$!
    snapshot_deadline=$((SECONDS + 165))
}

late_diagnostic_tick() {
    local line= rc=0 saved=no
    if (( late_stage == 0 )); then
        if (( !saw_compositor )); then
            while IFS= read -r -u 9 line; do
                line=$stream_fragment$line
                stream_fragment=
                case "$line" in
                    *'WindowServer['*']'*'Metal compositor activated.'*)
                        saw_compositor=1
                        pattern='WindowServer\[([0-9]+):'
                        if [[ "$line" =~ $pattern ]]; then snapshot_pid=${BASH_REMATCH[1]}; fi
                        printf 'YOGA237_METAL_SEEN elapsed=%s %s\n' "$SECONDS" "$line" >>"$report"
                        if (( SECONDS + 40 < late_due )); then
                            late_due=$((SECONDS + 40))
                            late_reason=metal-settled
                        fi
                        break
                        ;;
                esac
            done
            if (( !saw_compositor )); then stream_fragment=$stream_fragment$line; fi
        fi
        if (( SECONDS >= late_due )); then
            late_stage=1
            printf 'YOGA237_DIAGNOSTICS_BEGIN elapsed=%s trigger=%s\n' "$SECONDS" "$late_reason" >>"$report"
            start_display_sample
        fi
    fi

    if [[ -z $snapshot_job ]]; then return 0; fi
    if ! kill -0 "$snapshot_job" 2>/dev/null; then
        wait "$snapshot_job" || rc=$?
    elif (( SECONDS >= snapshot_deadline )); then
        kill -KILL "$snapshot_job" 2>/dev/null || :
        rc=124
    else
        return 0
    fi
    snapshot_job=
    if [[ -s $snapshot_path ]]; then saved=yes; fi
    printf 'YOGA237_SAMPLE_END rc=%s saved=%s elapsed=%s\n' "$rc" "$saved" "$SECONDS" >>"$report"
    arm_display_probe
}
'''.strip()

def replace(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"Expected one run237 anchor: {old!r}")
    return text.replace(old, new)

def refine_observer(observer):
    observer = replace(observer, "YOGA_OBSERVER_SECONDS=620", "YOGA_OBSERVER_SECONDS=1300")
    observer = replace(observer, '"$facts_pid" "$probe_pid";',
                       '"$facts_pid" "$probe_pid" "${snapshot_job:-}";')
    loop = "while (( SECONDS < observer_seconds )); do\n"
    observer = replace(observer, loop, observer_addition + "\n" + loop + "    late_diagnostic_tick\n")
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

pins = json.loads((out / "monitor-pins.json").read_text())
baseline = json.loads((base / "manifest.json").read_text())
monitor = out / "xnuboot.bin"
with monitor.open("rb") as stream:
    assert file_digest(stream, "sha256").hexdigest() == pins["monitor_sha256"]
assert monitor.stat().st_size == pins["monitor_bytes"]
assert pins["monitor_sha256"] != baseline["monitor_sha256"]

present = 'rc=0; "$probe_file" --wait 8 --hold 30 --report-base "${report%.txt}-NativePresent" || rc=$?; echo "YOGA237_NATIVE_PRESENT_EXIT rc=$rc"; /usr/sbin/ioreg -r -c AdrenoDisplay -d 1 -l -w0 | /usr/bin/grep -m 1 AdrenoDisplayStats || :; exit "$rc"'
recipe = out.parent / "yoga-vhe-run233" / "build-run233.py"
source = recipe.read_text(encoding="utf-8-sig").replace("233", "237")
source = replace(source, "    return prefix + start + observer + end + suffix",
                 "    return prefix + start + refine_observer(observer) + end + suffix")
source = source.replace('exec "$probe_file" --no-swap', present)
source = source.replace("-NativeAlloc.txt", "-NativePresent.txt")
source = replace(source, "probe_limit = 180", "probe_limit = 225")
define = '"SNAPBOOT_YOGA_FULL_CONSOLE=1"]'
source = replace(source, define, '"SNAPBOOT_YOGA_FULL_CONSOLE=1", "SNAPBOOT_YOGA_CDC_LEASE=1"]')
exec(compile(source, str(recipe), "exec"),
     {"__file__": __file__, "__name__": "__main__", "refine_observer": refine_observer})

path = out / "manifest.json"
manifest = json.loads(path.read_text())
for key in ("guest_bytes", "guest_image_sha256", "auxkc_sha256", "trust_cache_sha256",
            "a7xx_install", "usb_console", "guest_time_budget_seconds", "full_console"):
    assert manifest[key] == baseline[key], f"Unexpected run237 baseline change: {key}"
for key in ("monitor_bytes", "monitor_sha256"):
    assert manifest[key] == pins[key], f"Incorrect linked monitor: {key}"
assert manifest["verification_run"] == "run237"
assert manifest["loader_sha256"] != baseline["loader_sha256"]
assert manifest["display_probe"]["sha256"] == baseline["display_probe"]["sha256"]
native = manifest["display_probe"]
native.pop("launch_at_observer_seconds")
native["start_after"] = "WindowServer sample completion or its bounded timeout"
native["arguments"] = ["--wait", "8", "--hold", "30", "--report-base", "NativePresent"]
manifest["boot_experiment"] = {
    "parent": "run236",
    "cdc_keepalive_transport": "CDC bulk",
    "cdc_keepalive_ack": "YOGA_CDC_LEASE_RENEWED",
    "cdc_keepalive_interval_seconds": 30,
    "cdc_keepalive_grace_seconds": 300,
    "observer_seconds": 1300,
    "windowserver_sample_budget_seconds": 165,
}
path.write_text(json.dumps(manifest, indent=2) + "\n")
print("PASS run237 linked the renewable monitor and signed display submission", flush=True)
