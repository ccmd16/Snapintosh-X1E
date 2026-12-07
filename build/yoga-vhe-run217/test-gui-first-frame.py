#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Exercise the run217 display sampler with the target Bash version."""

from pathlib import Path
import runpy
import subprocess
import sys
from tempfile import TemporaryDirectory


here = Path(__file__).resolve().parent
module = runpy.run_path(str(here / "gui-observer.py"))
instrument = module["instrument_first_frame"]
base = (here.parent / "yoga-vhe-run201/gui-observe.sh").read_text(encoding="ascii")
observer = instrument(base)
fragment = (here / "gui-first-frame.sh").read_text(encoding="ascii")
launcher = sys.argv[1:] or ["bash"]
subprocess.run([*launcher, "-n"], input=observer, encoding="ascii", check=True, timeout=15)
assert observer.count(fragment) == 1
assert 'category == "DisplayState" OR message CONTAINS[c] "digital mode"' in observer

guest_facts = module["GUEST_FACTS"].replace("/usr/sbin/sysctl", "fake_sysctl").replace(' >>"$report"', "")
for case, expected in {
    "printf '%s\\n' 'kern.boottime: { sec = 1796201996, usec = 0 } Tue Dec 2' 'hw.memsize: 28991029248' 'hw.logicalcpu: 12'": [
        "YOGA_GUI_BOOTTIME sec=1796201996 usec=0", "YOGA_GUI_GUEST mem_bytes=28991029248 logicalcpus=12"],
    "printf '%s\\n' 'hw.logicalcpu: 4'; return 1": [
        "YOGA_GUI_BOOTTIME sec=unavailable usec=unavailable", "YOGA_GUI_GUEST mem_bytes=unavailable logicalcpus=4"],
}.items():
    script = f"set -euo pipefail\nfake_sysctl() {{ {case}; }}\n{guest_facts}"
    result = subprocess.run([*launcher, "-c", script], text=True, capture_output=True, check=True, timeout=15)
    assert result.stdout.splitlines() == expected, result

with TemporaryDirectory(dir=here, prefix="test-gui-") as scratch:
    work = Path(scratch)
    stub = work / "ioreg"
    stub.write_text('''#!/bin/sh
[ "$*" = '-p IOService -r -c AdrenoDisplay -d 1 -l -w 0' ] || exit 91
case "$YOGA_IOREG_FIXTURE" in
    missing) exit 0 ;;
    failure) exit 92 ;;
    timeout) exec /bin/sleep 120 ;;
esac
echo '+-o AdrenoDisplay <class AdrenoDisplay, id 0x100, registered, matched, active, busy 0>'
echo '  "AdrenoScanoutPhysical" = 0x1234'
echo '  "AdrenoScanoutRowBytes" = 11776'
echo '  "IOFBOnline" = Yes'
echo '  "DisplayAttributes" = {}'
echo '  "ColorElements" = ()'
echo '  "TimingElements" = ()'
if [ "$YOGA_IOREG_FIXTURE" = frame ]; then
    echo '  "DisplayWidth" = 2944'
    echo '  "DisplayHeight" = 1840'
    echo '  "DPTimingModeId" = 1000'
    echo '  "AdrenoDisplayStats" = {"Presents"=1,"CopyErrors"=0,"CopyTimed"=1,"PublishedBytes"=21667840}'
fi
''', encoding="ascii")
    stub.chmod(0o755)
    harness = work / "harness.sh"
    harness.write_text('''set -eu
work=$1
report=$work/gui.txt
export PATH="$work:$PATH" LC_ALL=C
display_probe=
observer_seconds=640
collect_display_stats=1
display_targets=(380 520 590)
display_next=0
sample() {
''' + fragment + '''}
finish_probe() {
    while [[ -n $display_probe ]] && kill -0 "$display_probe" 2>/dev/null; do sleep 0.01; done
    sample
}
trap 'if [[ -n $display_probe ]]; then kill -KILL "$display_probe" 2>/dev/null || :; fi' EXIT

export YOGA_IOREG_FIXTURE=missing
SECONDS=379; sample
[[ ! -e $report ]]
SECONDS=380; sample; finish_probe

export YOGA_IOREG_FIXTURE=unpublished
SECONDS=570; sample; finish_probe

export YOGA_IOREG_FIXTURE=frame
SECONDS=592; sample; finish_probe

display_targets=(610 615 630)
display_next=0
export YOGA_IOREG_FIXTURE=failure
SECONDS=610; sample; finish_probe

export YOGA_IOREG_FIXTURE=timeout
SECONDS=615; sample
SECONDS=628; sample
[[ -z $display_probe ]]

SECONDS=631; sample
[[ -z $display_probe && $display_next -eq 2 ]]
''', encoding="ascii")
    subprocess.run([*launcher, harness, work], check=True, timeout=15)
    lines = (work / "gui.txt").read_text(encoding="ascii").splitlines()

assert [line.split(" elapsed=")[0] for line in lines if "_BEGIN " in line] == [
    "YOGA_GUI_DISPLAY_BEGIN sample=1 target=380",
    "YOGA_GUI_DISPLAY_BEGIN sample=2 target=520",
    "YOGA_GUI_DISPLAY_BEGIN sample=3 target=590",
    "YOGA_GUI_DISPLAY_BEGIN sample=1 target=610",
    "YOGA_GUI_DISPLAY_BEGIN sample=2 target=615",
], lines
assert "YOGA_GUI_PANEL sample=1 service=missing count=0" in lines, lines
assert ("YOGA_GUI_PANEL sample=2 service=present count=1 active=yes mapped=yes stats=unpublished "
        "attrs=yes colors=yes timings=yes AdrenoScanoutRowBytes=11776 IOFBOnline=Yes") in lines, lines
assert ("YOGA_GUI_PANEL sample=3 service=present count=1 active=yes mapped=yes stats=published "
        "attrs=yes colors=yes timings=yes AdrenoScanoutRowBytes=11776 DisplayWidth=2944 DisplayHeight=1840 DPTimingModeId=1000 "
        "IOFBOnline=Yes Presents=1 CopyErrors=0 CopyTimed=1 PublishedBytes=21667840") in lines, lines
assert any(line.startswith("YOGA_GUI_DISPLAY sample=1 rc=92 ") for line in lines), lines
assert any(line.startswith("YOGA_GUI_DISPLAY sample=2 rc=124 ") for line in lines), lines
assert sum(line.startswith("YOGA_GUI_PANEL ") for line in lines) == 3, lines
print("PASS observer syntax, boot epoch, guest memory/core count, absolute checkpoints, absent service, unpublished stats, scanout bytes, failure, timeout and cutoff")
