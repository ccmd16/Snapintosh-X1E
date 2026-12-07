#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Capture compositor state before the independent panel test, with time to flush."""

from pathlib import Path
import runpy

WATCHDOG = 680
OBSERVER_SECONDS = 620
PREPARE_AT = 285
LAUNCH_AT = 470
STACK_AT = 400
PREPARE_BUDGET = 165
MIN_PREPARE_BUDGET = 120


def configure(observer: str, probe_sha: str) -> str:
    parent = Path(__file__).resolve().parents[1] / "yoga-vhe-run225/probe-observer.py"
    observer = runpy.run_path(str(parent))["configure"](observer, probe_sha)

    def replace(old: str, new: str) -> None:
        nonlocal observer
        if observer.count(old) != 1:
            raise ValueError(f"expected one run226 observer anchor: {old!r}")
        observer = observer.replace(old, new, 1)

    replace("!probe_prepare_started && SECONDS >= 330", f"!probe_prepare_started && SECONDS >= {PREPARE_AT}")
    replace("!probe_started && SECONDS >= 520", f"!probe_started && SECONDS >= {LAUNCH_AT}")
    replace("next_flush=0", "next_flush=60")
    replace("next_flush=$((SECONDS + 30))", "next_flush=$((SECONDS + 60))")
    replace("next_cpu_sample=430", "next_cpu_sample=370")
    replace("next_cpu_sample=$((SECONDS + 65))", "next_cpu_sample=$((SECONDS + 90))")
    replace('name == "WindowServer" || name ~', 'name == "WindowServer" || name == "loginwindow" || name ~')
    replace("display_targets=(380 520 590)", "display_targets=(350 430 555)")
    replace("display_next=0\n", "display_next=0\ndisplay_phase=\n")
    replace('if (( now >= target && now + 12 <= observer_seconds )) && [[ $display_next -ne 2 || -z $probe_pid ]]; then',
            'if (( now >= target && now + 12 <= observer_seconds )) && '
            '{ (( display_next != 2 )) || { (( probe_started )) && [[ -z $probe_pid ]]; }; }; then\n'
            '                if [[ -n $probe_pid ]]; then display_phase=during_probe\n'
            '                elif (( probe_started )); then display_phase=after_probe\n'
            '                else display_phase=before_probe; fi')
    replace('printf \'YOGA_GUI_DISPLAY sample=%s rc=%s elapsed=%s\\n\' "$display_next" "$rc" "$SECONDS"',
            'printf \'YOGA_GUI_DISPLAY sample=%s phase=%s rc=%s elapsed=%s\\n\' "$display_next" "$display_phase" "$rc" "$SECONDS"')
    replace("'YOGA_GUI_DISPLAY sample=%s rc=124 elapsed=%s\\n' \"$display_next\" \"$SECONDS\"",
            "'YOGA_GUI_DISPLAY sample=%s phase=%s rc=124 elapsed=%s\\n' \"$display_next\" \"$display_phase\" \"$SECONDS\"")
    replace('awk -v sample="$display_next" \'', 'awk -v sample="$display_next" -v phase="$display_phase" \'')
    replace('printf "YOGA_GUI_PANEL sample=%s service=%s count=%d", sample,',
            'printf "YOGA_GUI_PANEL sample=%s phase=%s service=%s count=%d", sample, phase,')
    replace('LastHeight CopyTimed PublishedBytes', 'LastHeight CopyTimed CopyMicros CopyMaintMicros CopyWriteMicros PublishedBytes')
    replace("facts_pid=\nprobe_pid=", "facts_pid=\nws_sample_pid=\nws_sample_started=0\nprobe_pid=")
    replace('for child in "$logger" "$probe" "$cpu_probe"',
            'for child in "$logger" "$probe" "$ws_sample_pid" "$cpu_probe"')
    replace('    /bin/rm -f "$work/console.plist"',
            '    /bin/rm -f "$work/console.plist" "$work/ws-stack" "$work/ws-stack-stderr"')

    after_predicate = "attempt=0\nnext_checkpoint="
    replace(after_predicate, r'''predicate+=' OR ((process == "loginwindow" OR process == "SecurityAgent") AND (message CONTAINS[c] "error" OR message CONTAINS[c] "failed"))'
attempt=0
next_checkpoint=''')
    sample = r'''    if [[ -n $ws_sample_pid ]]; then
        if ! kill -0 "$ws_sample_pid" 2>/dev/null; then
            ws_sample_rc=0
            wait "$ws_sample_pid" || ws_sample_rc=$?
            ws_sample_pid=
            printf 'YOGA_GUI_WS_SAMPLE_EXIT rc=%s elapsed=%s\n' "$ws_sample_rc" "$SECONDS" >>"$report"
            if [[ -s $work/ws-stack ]]; then
                awk '
                    /^Call graph:/ { graph=1; next }
                    /^Total number in stack|^Binary Images:/ { exit }
                    graph && /[[:alnum:]]/ {
                        sub(/[[:space:]]*\[0x[0-9a-fA-F]+\].*$/, "", $0)
                        printf "YOGA_GUI_WS_STACK %.240s\n", $0
                        if (++frames == 40) exit
                    }
                ' "$work/ws-stack" >>"$report"
            fi
        elif (( SECONDS >= ws_sample_deadline )); then
            kill -KILL "$ws_sample_pid" 2>/dev/null || :
            wait "$ws_sample_pid" 2>/dev/null || :
            ws_sample_pid=
            printf 'YOGA_GUI_WS_SAMPLE_EXIT rc=124 elapsed=%s\n' "$SECONDS" >>"$report"
        fi
    fi
    if (( !ws_sample_started && !probe_started && SECONDS >= @STACK_AT@ && SECONDS + 45 <= observer_seconds )); then
        ws_sample_started=1
        ws_sample_deadline=$((SECONDS + 30))
        printf 'YOGA_GUI_WS_SAMPLE_START elapsed=%s\n' "$SECONDS" >>"$report"
        ( ulimit -f 192; exec /usr/bin/sample WindowServer 1 10 -file "$work/ws-stack" ) \
            </dev/null >/dev/null 2>"$work/ws-stack-stderr" &
        ws_sample_pid=$!
    fi

'''.replace("@STACK_AT@", str(STACK_AT))
    replace('    if (( !probe_started && SECONDS >= ', sample + '    if (( !probe_started && SECONDS >= ')
    return observer
