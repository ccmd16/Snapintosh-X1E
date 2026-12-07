#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Test run223 preparation, strict signature verification and the later launch."""

import hashlib
import os
from pathlib import Path
import runpy
import shlex
import subprocess
import sys
from tempfile import TemporaryDirectory


here = Path(__file__).resolve().parent
build = here.parent
root = build.parent
trial = {"--run224": 224, "--run225": 225, "--run226": 226}.get(next(iter(sys.argv[1:2]), ""), 223)
launch = sys.argv[2 if trial >= 224 else 1:] or ["bash"]
cdhash = "f" * 40
base = (build / "yoga-vhe-run201/gui-observe.sh").read_text()
base = runpy.run_path(str(build / "yoga-vhe-run219/gui-observer.py"))["instrument_observer"](base)
configure_probe = runpy.run_path(str(build / "yoga-vhe-run221/probe-observer.py"))["configure_probe"]
configure_console = runpy.run_path(str(build / "yoga-vhe-run222/console-observer.py"))["configure"]
observer_config = runpy.run_path(str(build / f"yoga-vhe-run{trial}/probe-observer.py"))

with TemporaryDirectory() as directory:
    temp = Path(directory)

    def stub(name, body):
        path = temp / name
        path.write_text("#!/bin/sh\nset -eu\n" + body)
        path.chmod(0o700)
        return shlex.quote(str(path))

    stub("probe", '''printf launched >"$PROBE_STARTED"
if [ "$CASE" = launch_timeout ]; then exec /bin/sleep 60; fi
test "$1 $2 $3 $4 $5" = '--wait 8 --hold 8 --report-base'
if [ "$CASE" = swap_aborted ]; then
    printf '{"swap_wait_seconds":0.17,"verdict":"SWAP_WAIT_FAILED"}\n' >"$6-fixture.json"
    printf 'ADRENO-VERDICT display status=SWAP_WAIT_FAILED kr=0xe00002eb token=1\n'
    exit 11
fi
printf '{"swap_wait_seconds":0.125,"verdict":"PRESENTED"}\n' >"$6-fixture.json"
printf 'ADRENO-VERDICT display status=PRESENTED\n'
''')
    dd = stub("dd", '''[ "$1" = if=/dev/rdisk0 ] && [ "$3 $4 $5" = 'bs=4096 skip=123 count=1' ]
dst=$(printf %s "$2" | cut -c 4-)
if [ "$CASE" = transport ]; then exit 33; fi
if [ "$CASE" = digest ]; then printf corrupt >"$dst"; exit 0; fi
/bin/cp "$PAYLOAD" "$dst"
''')
    codesign = stub("codesign", f'''if [ "$1" = -dvvv ]; then
    if [ "$CASE" = cdhash ]; then echo CDHash=bad; else echo CDHash={cdhash}; fi
    exit 0
fi
test "$1 $2" = '--verify --strict'
echo "$" >"$VERIFY_PID"
case "$CASE" in
    signature) printf 'verify fixture rejected\n' >&2; exit 19 ;;
    verify_timeout) exec /bin/sleep 60 ;;
    remap) printf corrupt >"$3" ;;
esac
''')
    head = stub("head", '''if [ "$CASE" = verified_cleanup_late ] && [ "$1" = -n ]; then /bin/sleep 8; fi
exec /usr/bin/head "$@"
''')
    sample = stub("sample", '''test "$1 $2 $3 $4" = 'WindowServer 1 10 -file'
if [ "$CASE" = stack_timeout ]; then exec /bin/sleep 60; fi
{
    printf 'Call graph:\\n'
    i=0
    while [ "$i" -lt 42 ]; do
        printf '    + 52 fixtureAdrenoRender (in WindowServer) + 4 [0x1234]\\n'
        i=$((i + 1))
    done
    printf 'Binary Images:\\n'
} >"$5"
''')
    for cmd in ("log", "launchctl", "sysctl", "sync"):
        stub(cmd, "exit 0\n")
    payload = (temp / "probe").read_bytes()
    sha = hashlib.sha256(payload).hexdigest()
    observer = configure_probe(base, 123, len(payload), sha, cdhash)
    observer = configure_console(observer, root, run=trial)
    observer = observer_config["configure"](observer, sha)
    assert f"snapdiag={trial}" in observer and "YOGA_CC phase=" not in observer
    observer = (observer.replace("export PATH=/usr/bin", f"export PATH={shlex.quote(directory)}:/usr/bin")
                .replace("/usr/sbin/sysctl", str(temp / "sysctl"))
                .replace("/bin/launchctl", str(temp / "launchctl")).replace("/bin/sync", str(temp / "sync"))
                .replace("/bin/dd if=", f"{dd} if=").replace("/usr/bin/codesign", codesign)
                .replace("/usr/bin/head", head)
                .replace("while (( SECONDS < observer_seconds )); do",
                         "SECONDS=390\nwhile (( SECONDS < 404 )) && "
                         "{ [[ $probe_started = 0 || -n $probe_pid ]]; }; do")
                .replace(f'SECONDS >= {observer_config.get("LAUNCH_AT", 520)}', "SECONDS >= 394")
                .replace("verify_deadline=$((SECONDS + 65))", "verify_deadline=$((SECONDS + 2))")
                .replace("probe_prepare_deadline=$((SECONDS + 165))", "probe_prepare_deadline=$((SECONDS + 6))")
                .replace("display_test_deadline=$((SECONDS + 45))", "display_test_deadline=$((SECONDS + 2))")
                .replace("/bin/sleep 8", "/bin/sleep 0.10"))
    if trial == 226:
        observer = (observer.replace("/usr/bin/sample", sample)
                    .replace("!probe_started && SECONDS >= 400", "!probe_started && SECONDS >= 390")
                    .replace("ws_sample_deadline=$((SECONDS + 30))", "ws_sample_deadline=$((SECONDS + 2))"))
    script = temp / "observer.sh"
    cases = [("ok", "ADRENO-VERDICT display status=PRESENTED"),
                         ("transport", "YOGA_GUI_PROBE_REJECT transport"),
                         ("digest", "YOGA_GUI_PROBE_REJECT digest"),
                         ("cdhash", "YOGA_GUI_PROBE_REJECT cdhash"),
                         ("signature", "YOGA_GUI_PROBE_VERIFY_EXIT rc=19"),
                         ("verify_timeout", "YOGA_GUI_PROBE_VERIFY_TIMEOUT"),
                         ("remap", "YOGA_GUI_PROBE_REJECT post_verify_digest"),
                         ("launch_timeout", "YOGA_GUI_PROBE_EXIT rc=124")]
    if trial >= 224:
        cases.append(("swap_aborted", "ADRENO-VERDICT display status=SWAP_WAIT_FAILED"))
    if trial >= 225:
        cases.append(("verified_cleanup_late", "YOGA_GUI_PROBE_VERIFIED_RECOVERED worker_rc=124"))
        cases.append(("late_start", "ADRENO-VERDICT display status=PRESENTED"))
    if trial == 226:
        cases.append(("stack_timeout", "YOGA_GUI_WS_SAMPLE_EXIT rc=124"))
    for case, marker in cases:
        case_observer = observer
        if case == "late_start":
            case_observer = (observer.replace("SECONDS=390\n", "SECONDS=425\n")
                             .replace("SECONDS < 404", "SECONDS < 439")
                             .replace("SECONDS >= 394", "SECONDS >= 429"))
        script.write_text(case_observer)
        stamp = temp / f"{case}-started"
        report = temp / f"{case}.txt"
        pid_file = temp / f"{case}-verify"
        env = {**os.environ, "CASE": case, "PROBE_STARTED": str(stamp), "VERIFY_PID": str(pid_file),
               "PAYLOAD": str(temp / "probe"), "YOGA_OBSERVER_SECONDS": str(observer_config.get("OBSERVER_SECONDS", 640))}
        result = subprocess.run([*launch, script, report], env=env, capture_output=True, text=True, timeout=15)
        text = report.read_text()
        assert result.returncode == 0 and marker in text, (case, text, result.stderr)
        assert text.count("YOGA_GUI_PROBE_PREPARE_START ") == 1, (case, text)
        assert "YOGA_GUI_COMPLETE" in text and "YOGA_GUI_OBSERVER_ERROR" not in text, (case, text)
        assert stamp.exists() == (case in ("ok", "launch_timeout", "swap_aborted", "verified_cleanup_late", "late_start", "stack_timeout")), (case, text)
        if case in ("ok", "remap", "launch_timeout", "swap_aborted", "verified_cleanup_late", "late_start", "stack_timeout"):
            assert text.index("YOGA_GUI_PROBE_VERIFY_EXIT rc=0") < text.index("YOGA_GUI_PROBE_START ")
        else:
            assert "YOGA_GUI_PROBE_SKIPPED " in text, (case, text)
        if case == "verify_timeout":
            assert "YOGA_GUI_PROBE_PREPARE_EXIT rc=124" in text and "YOGA_GUI_PROBE_VERIFY_PROCESS" in text, text
            assert not Path("/proc", pid_file.read_text().strip()).exists(), text
        if trial >= 224 and case in ("ok", "swap_aborted", "verified_cleanup_late", "late_start", "stack_timeout"):
            assert text.count("YOGA_GUI_PROBE_RESULT_BEGIN") == 1, text
            assert '"swap_wait_seconds":' in text and "YOGA_GUI_PROBE_RESULT_END" in text, text
        if trial >= 224 and case == "launch_timeout":
            assert "YOGA_GUI_PROBE_RESULT_MISSING rc=124" in text, text
        if case == "late_start":
            assert "YOGA_GUI_PROBE_PREPARE_START elapsed=425 " in text, text
        if trial >= 225 and case == "verified_cleanup_late":
            assert "ADRENO-VERDICT display status=PRESENTED" in text, text
            assert "YOGA_GUI_PROBE_PREPARE_EXIT rc=0" in text, text
        if trial == 226 and case in ("ok", "stack_timeout"):
            assert text.count("YOGA_GUI_WS_SAMPLE_START ") == 1, text
            if case == "ok":
                assert "YOGA_GUI_WS_SAMPLE_EXIT rc=0" in text and text.count("YOGA_GUI_WS_STACK ") == 40, text
                assert "fixtureAdrenoRender" in text and "0x1234" not in text and "Binary Images" not in text, text
        print(f"PASS run{trial} display fixture: {case}", flush=True)
