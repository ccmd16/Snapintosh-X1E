#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Exercise the generated run233 native probe without accessing a device."""
from hashlib import sha256
import json
import os
from pathlib import Path
import shlex
import subprocess
from tempfile import TemporaryDirectory

here = Path(__file__).resolve().parent
manifest = json.loads((here / "manifest.json").read_text())["display_probe"]
stage = (here / "guest-stage.sh").read_text()
anchor = "while (( SECONDS < observer_seconds )); do\n"
_, start, rest = stage.partition(anchor)
block, stop, _ = rest.partition("    if (( !serial_started")
assert start and stop and block.count("/bin/dd if=/dev/rdisk0") == 1

with TemporaryDirectory() as directory:
    root = Path(directory)

    def stub(name, body):
        path = root / name
        path.write_text("#!/bin/sh\nset -eu\n" + body)
        path.chmod(0o700)
        return path

    native = stub("native", """test "$#" -eq 1 && test "$1" = --no-swap
printf ran >"$EXEC_MARK"
if [ "$CASE" = timeout ]; then exec /bin/sleep 60; fi
printf 'SnapintoshDisplayProbe: start\\n'
printf 'ADRENO-VERDICT display status=NO_SWAP_REQUESTED\\n'
""")
    transfer = stub("dd", f"""test "$1" = if=/dev/rdisk0
test "$3 $4 $5" = 'bs=4096 skip={manifest["lba"]} count=14'
if [ "$CASE" = transfer ]; then exit 33; fi
if [ "$CASE" = digest ]; then printf corrupt >"${{2#of=}}"; exit 0; fi
/bin/cp "$PAYLOAD" "${{2#of=}}"
""")
    signature = stub("codesign", f"""if [ "$1" = -dvvv ]; then
    if [ "$CASE" = cdhash ]; then echo CDHash=bad; else echo CDHash={manifest["cdhash"]}; fi
else
    test "$1 $2" = '--verify --strict'
    test "$CASE" != signature
fi
""")

    modeled = (block.replace("/bin/dd if=", f"{shlex.quote(str(transfer))} if=")
               .replace("/usr/bin/codesign", shlex.quote(str(signature)))
               .replace(manifest["sha256"], sha256(native.read_bytes()).hexdigest())
               .replace("display_test_deadline=$((SECONDS + 180))",
                        "display_test_deadline=$((SECONDS + 3))"))
    assert "/bin/dd" not in modeled and "/usr/bin/codesign" not in modeled
    wrapper = root / "observer.sh"
    wrapper.write_text(r"""set -euo pipefail
report=$1
work=$2
probe_log=${report%.txt}-NativeAlloc.txt
probe_pid=
probe_started=0
observer_seconds=640
late_stage=2
late_diagnostic_tick() { :; }
SECONDS=414
while (( SECONDS < 423 && (!probe_started || ${#probe_pid}) )); do
""" + modeled + "    /bin/sleep 0.08\ndone\n")
    cases = {
        "ok": "ADRENO-VERDICT display status=NO_SWAP_REQUESTED",
        "transfer": "YOGA_GUI_PROBE_REJECT transport",
        "digest": "YOGA_GUI_PROBE_REJECT digest",
        "cdhash": "YOGA_GUI_PROBE_REJECT cdhash",
        "signature": "YOGA_GUI_PROBE_REJECT signature",
        "timeout": "YOGA_GUI_PROBE_EXIT rc=124",
    }
    for case, expected in cases.items():
        work = root / case
        work.mkdir()
        report = work / "Report.txt"
        mark = work / "exec"
        env = {**os.environ, "CASE": case, "PAYLOAD": str(native), "EXEC_MARK": str(mark)}
        ran = subprocess.run(["bash", wrapper, report, work], env=env,
                             capture_output=True, text=True, timeout=12)
        assert ran.returncode == 0, (case, ran.stderr)
        status = report.read_text()
        phases = (work / "Report-NativeAlloc.txt").read_text()
        assert status.count("YOGA_GUI_PROBE_START") == 1 and expected in status, (case, status, phases)
        assert "YOGA_NATIVE_IO_READ_BEGIN" in phases
        assert mark.exists() == (case in ("ok", "timeout")), case
        assert ("YOGA_NATIVE_IO_EXEC signature=verified" in phases) == mark.exists(), case
        assert ("YOGA_NATIVE_IO_SHA_OK" in phases) == (case not in ("transfer", "digest")), case
    print("PASS run233 generated probe executes once, validates transport and signature, and times out safely")
