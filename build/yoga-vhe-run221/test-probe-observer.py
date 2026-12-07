#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Execute the delayed display probe handoff with modeled device and signature replies."""

import hashlib
import os
from pathlib import Path
import runpy
import shlex
import subprocess
import sys
from tempfile import TemporaryDirectory


HERE = Path(__file__).resolve().parent
base = (HERE.parent / "yoga-vhe-run201/gui-observe.sh").read_text()
prior = runpy.run_path(str(HERE.parent / "yoga-vhe-run219/gui-observer.py"))["instrument_observer"](base)
configure = runpy.run_path(str(HERE / "probe-observer.py"))["configure_probe"]
launcher = sys.argv[1:] or ["bash"]
cdhash = "abcde0123456789" * 2 + "bcde012345"

with TemporaryDirectory() as directory:
    root = Path(directory)

    def stub(name, body):
        path = root / name
        path.write_text("#!/bin/sh\nset -eu\n" + body)
        path.chmod(0o700)
        return shlex.quote(str(path))

    stub("probe", '''printf launched >"$PROBE_STARTED"
if [ "$CASE" = hang ]; then exec /bin/sleep 60; fi
test "$1 $2 $3 $4 $5" = '--wait 8 --hold 8 --report-base'
printf 'ADRENO-VERDICT display status=PRESENTED\n'
''')
    dd = stub("dd", '''[ "$1" = if=/dev/rdisk0 ] && [ "$3 $4 $5" = 'bs=4096 skip=123 count=1' ]
if [ "$CASE" = transport ]; then exit 33; fi
if [ "$CASE" = digest ]; then printf corrupt >"${2#of=}"; exit 0; fi
/bin/cp "$PAYLOAD" "${2#of=}"
''')
    codesign = stub("codesign", f'''if [ "$1" = -dvvv ]; then
    if [ "$CASE" = cdhash ]; then echo CDHash=bad; else echo CDHash={cdhash}; fi
else
    test "$CASE" != signature && test "$1 $2" = '--verify --strict'
fi
''')
    sync = stub("sync", "exit 0\n")
    for cmd in ("log", "launchctl", "sysctl"):
        stub(cmd, "exit 0\n")
    payload = (root / "probe").read_bytes()
    script = configure(prior, 123, len(payload), hashlib.sha256(payload).hexdigest(), cdhash)
    script = (script.replace("export PATH=/usr/bin", f"export PATH={shlex.quote(directory)}:/usr/bin")
              .replace("/usr/sbin/sysctl", str(root / "sysctl"))
              .replace("/bin/dd if=", f"{dd} if=")
              .replace("/usr/bin/codesign", codesign).replace("/bin/sync", sync)
              .replace("while (( SECONDS < observer_seconds )); do",
                       "SECONDS=520\nwhile (( SECONDS < 527 && (!probe_started || ${#probe_pid}) )); do")
              .replace("display_test_deadline=$((SECONDS + 45))", "display_test_deadline=$((SECONDS + 3))")
              .replace("/bin/sleep 8", "/bin/sleep 0.12"))
    observer = root / "observer.sh"
    observer.write_text(script)
    for case, expected in (("ok", "ADRENO-VERDICT display status=PRESENTED"),
                           ("transport", "YOGA_GUI_PROBE_REJECT transport"),
                           ("digest", "YOGA_GUI_PROBE_REJECT digest"),
                           ("cdhash", "YOGA_GUI_PROBE_REJECT cdhash"),
                           ("signature", "YOGA_GUI_PROBE_REJECT signature"),
                           ("hang", "YOGA_GUI_PROBE_EXIT rc=124")):
        report = root / f"{case}.txt"
        stamp = root / f"{case}-started"
        env = {**os.environ, "CASE": case, "PAYLOAD": str(root / "probe"), "PROBE_STARTED": str(stamp),
               "YOGA_OBSERVER_SECONDS": "640"}
        subprocess.run([*launcher, observer, report], env=env, check=True, capture_output=True, timeout=12)
        text = report.read_text()
        assert expected in text and text.count("YOGA_GUI_PROBE_START") == 1, (case, text)
        assert "YOGA_GUI_COMPLETE" in text and "YOGA_GUI_OBSERVER_ERROR" not in text, text
        assert stamp.exists() == (case in ("ok", "hang")), text
    print("PASS one-shot display probe, transport/digest/CDHash/signature refusal and bounded timeout")
