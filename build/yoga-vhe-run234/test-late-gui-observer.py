#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Test the scheduler actually linked into the EFI with Linux command models."""
from pathlib import Path
import shlex
import subprocess
from tempfile import TemporaryDirectory

here = Path(__file__).resolve().parent
stage = (here / "guest-stage.sh").read_text()
observer = stage.split("<<'YOGA_GUI_OBSERVER'\n", 1)[1].split("\nYOGA_GUI_OBSERVER\n", 1)[0]
anchor = "\nwhile (( SECONDS < observer_seconds )); do\n"
scheduler = observer.split("\nlate_stage=0\n", 1)[1].split(anchor, 1)[0]
scheduler = "late_stage=0\n" + scheduler
assert observer.count("    late_diagnostic_tick\n") == 1
for condition in ("!probe_started", "SECONDS >= next_checkpoint", "SECONDS >= next_cpu_sample",
                  "display_next < ${#display_targets[@]}", "net_next < ${#net_targets[@]}",
                  "SECONDS >= next_flush"):
    assert f"late_stage == 2 && {condition}" in observer, condition
assert "SECONDS >= 20 && SECONDS + 100 < observer_seconds" in observer

with TemporaryDirectory() as directory:
    root = Path(directory)

    def stub(name, command):
        path = root / name
        path.write_text("#!/bin/sh\nset -eu\n" + command)
        path.chmod(0o700)
        return shlex.quote(str(path))

    pgrep = stub("pgrep", r'''test "$1 $2" = '-x WindowServer'
printf '218\n'
''')
    osa = stub("osascript", r'''test "$1 $2 $4" = '-l JavaScript 218'
test -s "$3"
case "$CASE" in rejected) exit 41 ;; timeout) exec /bin/sleep 60 ;; esac
printf 'mock stackshot\n' >"$5"
''')
    spindump = stub("spindump", r'''test "$1 $2 $3 $4 $5 $6" = '218 2 25 -onlyTarget -noBinary -file'
printf 'mock symbolic stack\n' >"$7"
''')
    modeled = scheduler.replace("/usr/bin/pgrep", pgrep).replace("/usr/bin/osascript", osa)
    modeled = modeled.replace("/usr/sbin/spindump", spindump)

    driver = root / "driver.sh"
    driver.write_text(r"""set -eu
root=$1
CASE=$2
export CASE
report=$root/run.txt
stream=$root/WindowServer.txt
work=$root/work
mkdir "$work"
: >"$stream"
: >"$report"
""" + modeled + r"""
SECONDS=40
late_diagnostic_tick
(( late_stage == 0 ))
if [[ "$CASE" == deadline ]]; then
    SECONDS=574
    late_diagnostic_tick
    (( late_stage == 0 ))
    SECONDS=575
else
    printf '2026-12-04 WindowServer[218:ab] Metal compositor act' >>"$stream"
    SECONDS=90
    late_diagnostic_tick
    (( late_stage == 0 && !saw_compositor ))
    printf 'ivated.\n2026-12-04 WindowServer[218:ab] Metal compositor activated.\n' >>"$stream"
    SECONDS=100
    late_diagnostic_tick
    (( late_stage == 0 && late_due == 145 && saw_compositor ))
    SECONDS=144
    late_diagnostic_tick
    (( late_stage == 0 ))
    SECONDS=145
fi
late_diagnostic_tick
(( late_stage == 1 ))
if [[ "$CASE" == timeout ]]; then
    /bin/sleep 0.1
    raw_deadline=$SECONDS
    late_diagnostic_tick
else
    for ((i=0; i<80 && late_stage==1; ++i)); do
        /bin/sleep .025
        late_diagnostic_tick
    done
fi
(( late_stage == 2 ))
(( next_checkpoint > SECONDS && next_cpu_sample > SECONDS && display_targets[0] > SECONDS ))
for ((i=0; i<80 && ${#text_job}; ++i)); do
    /bin/sleep .025
    late_diagnostic_tick
done
[[ -z $text_job ]]
test -s "$root/run-WindowServer.spindump.txt"
""")
    for case, marker in (("normal", "saved=yes"), ("deadline", "trigger=deadline"),
                         ("rejected", "rc=41 saved=no"), ("timeout", "rc=124")):
        directory = root / case
        directory.mkdir()
        ran = subprocess.run(["bash", driver, directory, case], text=True, capture_output=True, timeout=10)
        assert ran.returncode == 0, (case, ran.stdout, ran.stderr, (directory / "run.txt").read_text())
        report = (directory / "run.txt").read_text()
        assert report.count("YOGA234_DIAGNOSTICS_BEGIN") == 1 and marker in report, report
        assert report.count("YOGA234_METAL_SEEN") == (case != "deadline"), report
        assert "YOGA234_SPINDUMP_END rc=0" in report
print("PASS generated scheduler holds all heavy diagnostics, latches a split event, and falls back on absent or failed raw capture")
