#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Exercise run236's generated display observer without a guest."""
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

folder = Path(__file__).resolve().parent
stage = (folder / "guest-stage.sh").read_text()
functions = stage.split("late_stage=0\n", 1)[1].split("while (( SECONDS < observer_seconds )); do", 1)[0]
functions = "late_stage=0\n" + functions
functions = functions.replace("/usr/bin/pgrep", '"$work/pgrep"').replace("/usr/bin/sample", '"$work/sample"')

intro = r'''
set -e
work=$1
report=$work/output.txt
stream=$work/stream
: >"$stream"
join_snapshot() {
    local pid=$snapshot_job
    for ((i=0; i<200; i++)); do
        if ! kill -0 "$pid" 2>/dev/null; then return 0; fi
        /bin/sleep .01
    done
    return 1
}
'''
scenarios = {
    "metal-sample": r'''
SECONDS=20
printf 'WindowServer[221:3ba] Metal compositor ' >>"$stream"
late_diagnostic_tick
((late_stage == 0 && saw_compositor == 0))
printf 'activated.\n' >>"$stream"
late_diagnostic_tick
((late_stage == 0 && late_due == 60))
[[ $snapshot_pid == 221 ]]
SECONDS=60
late_diagnostic_tick
join_snapshot
late_diagnostic_tick
((late_stage == 2))
grep -q 'SAMPLE_END rc=0 saved=yes' "$report"
''',
    "missing-target": r'''
SECONDS=575
late_diagnostic_tick
join_snapshot
late_diagnostic_tick
((late_stage == 2))
grep -q 'SAMPLE_NO_TARGET' "$snapshot_status"
grep -q 'SAMPLE_END rc=1 saved=no' "$report"
''',
    "timeout": r'''
SECONDS=575
late_diagnostic_tick
SECONDS=$snapshot_deadline
late_diagnostic_tick
((late_stage == 2))
grep -q 'SAMPLE_END rc=124 saved=no' "$report"
''',
}

for mode, tail in scenarios.items():
    with TemporaryDirectory() as scratch:
        work = Path(scratch)
        changes = {
            "pgrep": "exit 1\n" if mode == "missing-target" else "echo 221\n",
            "sample": "exec /bin/sleep 30\n" if mode == "timeout" else '[[ "$1" == 221 ]] && echo captured >"$5"\n'
        }
        for name, command in changes.items():
            target = work / name
            target.write_text("#!/bin/bash\n" + command)
            target.chmod(0o700)
        run = subprocess.run(["bash", "-c", intro + functions + tail, "fixture", scratch],
                             capture_output=True, text=True, timeout=8)
        if run.returncode:
            raise RuntimeError(f"{mode}: {run.stderr}")
        print(f"PASS run236 observer {mode}")
