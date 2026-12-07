#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Verify that slow or failing guest metadata cannot stop the observer."""

from pathlib import Path
import runpy
import shlex
import subprocess
import sys
from tempfile import TemporaryDirectory


HERE = Path(__file__).resolve().parent
base = (HERE.parent / "yoga-vhe-run201/gui-observe.sh").read_text(encoding="ascii")
args = sys.argv[1:]
module = HERE / "gui-observer.py"
if args[:1] == ["--run219"]:
    module = HERE.parent / "yoga-vhe-run219/gui-observer.py"
    args = args[1:]
instrument = runpy.run_path(str(module))["instrument_observer"]
launcher = args or ["bash"]


with TemporaryDirectory() as directory:
    root = Path(directory)
    sysctl = root / "sysctl"
    sysctl.write_text('''#!/bin/sh
case "$FACTS" in
    hung) exec /bin/sleep 60 ;;
    partial) printf 'hw.logicalcpu: 12\\n'; exit 1 ;;
    *) printf 'kern.boottime: { sec = 1796201996, usec = 0 }\\nhw.memsize: 28991029248\\nhw.logicalcpu: 12\\n' ;;
esac
''', encoding="ascii")
    sysctl.chmod(0o700)
    for name in ("log", "sync"):
        helper = root / name
        helper.write_text("#!/bin/sh\nexit 0\n", encoding="ascii")
        helper.chmod(0o700)
    if module.parent.name == "yoga-vhe-run219":
        # The full observer has a POSIX-awk display parser. With display
        # collection disabled, no facts parsing should invoke awk at all.
        (root / "awk").write_text("#!/bin/sh\nexit 19\n", encoding="ascii")
        (root / "awk").chmod(0o700)
    script = instrument(base)
    script = (script.replace("export PATH=/usr/bin", f"export PATH={shlex.quote(directory)}:/usr/bin")
              .replace("/usr/sbin/sysctl", shlex.quote(str(sysctl)))
              .replace("/bin/sync", shlex.quote(str(root / "sync")))
              .replace("SECONDS + 20))\nprintf 'YOGA_GUI_LOOP_START", "SECONDS + 1))\nprintf 'YOGA_GUI_LOOP_START")
              .replace("/bin/sleep 8", "/bin/sleep 0.05"))
    observer = root / "observer.sh"
    observer.write_text(script, encoding="ascii")
    for case, expected in (
        ("ok", ["YOGA_GUI_FACTS rc=0", "YOGA_GUI_BOOTTIME sec=1796201996 usec=0",
                "YOGA_GUI_GUEST mem_bytes=28991029248 logicalcpus=12"]),
        ("partial", ["YOGA_GUI_FACTS rc=1", "YOGA_GUI_GUEST mem_bytes=unavailable logicalcpus=12"]),
        ("hung", ["YOGA_GUI_FACTS rc=124"]),
    ):
        report = root / f"{case}.txt"
        subprocess.run(["env", f"FACTS={case}", "YOGA_OBSERVER_SECONDS=2",
                        *launcher, observer, report], check=True, capture_output=True, timeout=8)
        output = report.read_text(encoding="ascii")
        assert all(marker in output for marker in ["YOGA_GUI_READY", "YOGA_GUI_LOOP_START",
                   "YOGA_GUI_STREAM_START", "YOGA_GUI_COMPLETE", *expected]), output
        assert output.index("YOGA_GUI_LOOP_START") < output.index("YOGA_GUI_FACTS rc="), output
        assert "YOGA_GUI_OBSERVER_ERROR" not in output and "YOGA_GUI_FACTS_PARSE_FAILED" not in output, output
    print("PASS full observer completes with successful, failed and hung sysctl under a bounded deadline")
