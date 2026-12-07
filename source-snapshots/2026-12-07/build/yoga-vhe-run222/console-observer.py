#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Add session-scoped console and compile checks to the boot observer."""

import plistlib
from pathlib import Path


def configure(observer: str, project: Path, *, run: int = 222, display_probe: bool = True) -> str:
    def replace(old, new):
        nonlocal observer
        if observer.count(old) != 1:
            raise ValueError(f"expected one observer anchor: {old!r}")
        observer = observer.replace(old, new, 1)

    guest_config = project / "Snapintosh/config/guest/org.snapintosh.console-shell.plist"
    job = plistlib.loads(guest_config.read_bytes())
    job["Label"] = "org.snapintosh.yoga-serial-trial"
    job["ProgramArguments"][2] = (
        f'case " $(/usr/sbin/sysctl -n kern.bootargs) " in *" snapdiag={run} "*) ;; *) exit 0;; esac; '
        'while :; do '
        '[ -t 0 ] || exec </dev/console >/dev/console 2>&1; '
        'printf "YOGA_USB_%s\\n" SHELL_READY; '
        '/usr/bin/script -q /dev/null /bin/zsh -f -i; /bin/sleep 2; done'
    )
    plist = plistlib.dumps(job).decode("ascii").rstrip()
    jobs = 'serial_job=\nserial_started=0\n'
    children = '"$serial_job"'
    files = '"$work/console.plist"'
    if run == 222:
        jobs += 'cc_job=\ncc_started=0\n'
        children += ' "$cc_job"'
        files += ' "$work/cc-error" "$work/hello.c" "$work/hello"'
        compile_smoke = Path(__file__).with_name("guest-compile-smoke.sh").read_text().rstrip()
        replace('trap cleanup EXIT\n', 'trap cleanup EXIT\n' + compile_smoke + '\n')
    replace('\nobserver_seconds=', '\n' + jobs + 'observer_seconds=')
    workers = '"$facts_pid" "$probe_pid"' if display_probe else '"$facts_pid"'
    replace(workers + ';', workers + ' ' + children + ';')
    replace('    /bin/rmdir "$work"\n', '    /bin/rm -f ' + files + '\n    /bin/rmdir "$work"\n')
    # The single-user staging script then exits and launchd finishes booting.
    # Load a transient job from the observer work directory, with no LaunchDaemons install.
    loop = r'''    if (( !serial_started && SECONDS >= 20 && SECONDS + 100 < observer_seconds )); then
        serial_started=1
        serial_until=$((SECONDS + 90))
        /bin/cat >"$work/console.plist" <<'YOGA_SERIAL_PLIST'
@PLIST@
YOGA_SERIAL_PLIST
        (
            for serial_attempt in 1 2 3 4; do
                if /bin/launchctl bootstrap system "$work/console.plist" >/dev/null 2>&1; then
                    printf 'YOGA_USB_SHELL_JOB status=LOADED\n'
                    exit 0
                fi
                /bin/sleep 8
            done
            printf 'YOGA_USB_SHELL_JOB status=BOOTSTRAP_FAILED\n'
            exit 1
        ) </dev/null >>"$report" 2>&1 &
        serial_job=$!
    fi
    if [[ -n $serial_job ]]; then
        if ! kill -0 "$serial_job" 2>/dev/null; then
            wait "$serial_job" || :
            serial_job=
        elif (( SECONDS >= serial_until )); then
            kill -KILL "$serial_job" 2>/dev/null || :
            wait "$serial_job" 2>/dev/null || :
            serial_job=
            printf 'YOGA_USB_SHELL_JOB status=TIMEOUT\n' >>"$report"
        fi
    fi
'''.replace('@PLIST@', plist)
    if run == 222:
        loop += r'''    if (( !cc_started && SECONDS >= 430 && SECONDS + 65 < observer_seconds )); then
        cc_started=1
        cc_until=$((SECONDS + 60))
        ( ulimit -f 128; yoga_compile_smoke "$work" ) </dev/null >>"$report" 2>&1 &
        cc_job=$!
    fi
    if [[ -n $cc_job ]]; then
        if ! kill -0 "$cc_job" 2>/dev/null; then
            cc_status=0
            wait "$cc_job" || cc_status=$?
            cc_job=
            printf 'YOGA_CC exit=%s elapsed=%s\n' "$cc_status" "$SECONDS" >>"$report"
        elif (( SECONDS >= cc_until )); then
            kill -KILL "$cc_job" 2>/dev/null || :
            wait "$cc_job" 2>/dev/null || :
            cc_job=
            printf 'YOGA_CC status=TIMEOUT elapsed=%s\n' "$SECONDS" >>"$report"
        fi
    fi
'''
    anchor = 'while (( SECONDS < observer_seconds )); do\n'
    replace(anchor, anchor + loop)
    if run != 222:
        return observer

    # Keep partial evidence if the separate run221 display payload gets stuck.
    verdict = "'^(ADRENO-VERDICT display status=|YOGA_GUI_PROBE_REJECT )'"
    replace(verdict, "'^(ADRENO-VERDICT display status=|YOGA_GUI_PROBE_(REJECT |PHASE )|SnapintoshDisplayProbe:)'")
    timeout = "            printf 'YOGA_GUI_PROBE_EXIT rc=124 elapsed=%s\\n' \"$SECONDS\" >>\"$report\"\n"
    replace(timeout, timeout + '            /usr/bin/grep -E '
            "'^(ADRENO-VERDICT display status=|YOGA_GUI_PROBE_(REJECT |PHASE )|SnapintoshDisplayProbe:)' "
            '"$work/probe-log" >>"$report" || :\n')
    for anchor, phase in [('            if ! /bin/dd if=', 'read'),
                          ('            got=$(/usr/bin/shasum', 'digest'),
                          ('            actual=$(/usr/bin/codesign', 'cdhash'),
                          ('            if ! /usr/bin/codesign --verify', 'verify'),
                          ('            exec "$probe_file" --wait', 'exec')]:
        replace(anchor, f"            printf 'YOGA_GUI_PROBE_PHASE {phase}\\n'\n" + anchor)
    return observer
