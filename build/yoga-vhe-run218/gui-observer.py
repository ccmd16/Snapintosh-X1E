#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Keep guest metadata collection off the first-frame observer's loop."""

from pathlib import Path
import runpy


HERE = Path(__file__).resolve().parent


FACTS_LOOP = r'''    if [[ -n $facts_pid ]]; then
        if ! kill -0 "$facts_pid" 2>/dev/null; then
            rc=0
            wait "$facts_pid" || rc=$?
            facts_pid=
            printf 'YOGA_GUI_FACTS rc=%s elapsed=%s\n' "$rc" "$SECONDS" >>"$report"
            parse_guest_facts <"$work/facts" || printf 'YOGA_GUI_FACTS_PARSE_FAILED\n' >>"$report"
        elif (( SECONDS >= facts_deadline )); then
            kill -KILL "$facts_pid" 2>/dev/null || :
            wait "$facts_pid" 2>/dev/null || :
            facts_pid=
            printf 'YOGA_GUI_FACTS rc=124 elapsed=%s\n' "$SECONDS" >>"$report"
        fi
    fi
'''


def replace_one(script: str, old: str, new: str) -> str:
    if script.count(old) != 1:
        raise ValueError(f"expected one observer anchor: {old!r}")
    return script.replace(old, new, 1)


def instrument_observer(observer: str) -> str:
    previous = runpy.run_path(str(HERE.parent / "yoga-vhe-run217/gui-observer.py"))
    observer = previous["instrument_first_frame"](observer)
    facts = previous["GUEST_FACTS"]
    awk = facts[facts.index("awk '"):].rstrip("\n")
    observer = replace_one(observer, 'flusher=\n', 'flusher=\nfacts_pid=\n')
    observer = replace_one(observer, '"$display_probe" "$flusher";', '"$display_probe" "$flusher" "$facts_pid";')
    observer = replace_one(observer, '"$work/cpu" "$work/display"\n', '"$work/cpu" "$work/display" "$work/facts"\n')
    observer = replace_one(observer, 'trap cleanup EXIT\n', r'''trap cleanup EXIT
trap 'rc=$?; printf "YOGA_GUI_OBSERVER_ERROR line=%s rc=%s elapsed=%s\n" "$LINENO" "$rc" "$SECONDS" >>"$report"; exit "$rc"' ERR
''')
    observer = replace_one(observer, facts, (
        "parse_guest_facts() {\n" + awk + "\n}\n"
        "( ulimit -f 4; exec /usr/sbin/sysctl kern.boottime hw.memsize hw.logicalcpu ) "
        '</dev/null >"$work/facts" 2>/dev/null &\n'
        'facts_pid=$!\nfacts_deadline=$((SECONDS + 20))\n'
        'printf \'YOGA_GUI_LOOP_START elapsed=%s\\n\' "$SECONDS" >>"$report"\n'
    ))
    loop = 'while (( SECONDS < observer_seconds )); do\n'
    observer = replace_one(observer, loop, loop + FACTS_LOOP)
    return replace_one(observer, 'next_checkpoint=300\n', 'next_checkpoint=220\n')
