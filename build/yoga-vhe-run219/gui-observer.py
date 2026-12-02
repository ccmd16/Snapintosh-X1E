#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Parse the fixed sysctl fields with Bash 3.2 builtins."""

from pathlib import Path
import runpy


HERE = Path(__file__).resolve().parent

FACTS_PARSER = r'''guest_fact_number() {
    case "$1" in
        ''|*[!0-9]*) printf 'unavailable' ;;
        *) printf '%s' "$1" ;;
    esac
}
parse_guest_facts() {
    local line seconds= useconds= bytes= cpus=
    while IFS= read -r line || [[ -n $line ]]; do
        case "$line" in
            'kern.boottime:'*' sec = '*', usec = '*)
                seconds=${line#* sec = }
                seconds=${seconds%%,*}
                useconds=${line#*, usec = }
                useconds=${useconds%%[[:space:]]*}
                useconds=${useconds%%,*}
                ;;
            'hw.memsize: '*) bytes=${line#hw.memsize: } ;;
            'hw.logicalcpu: '*) cpus=${line#hw.logicalcpu: } ;;
        esac
    done
    printf 'YOGA_GUI_BOOTTIME sec=%s usec=%s\n' "$(guest_fact_number "$seconds")" "$(guest_fact_number "$useconds")" >>"$report"
    printf 'YOGA_GUI_GUEST mem_bytes=%s logicalcpus=%s\n' "$(guest_fact_number "$bytes")" "$(guest_fact_number "$cpus")" >>"$report"
}
'''


def instrument_observer(observer: str) -> str:
    prior = runpy.run_path(str(HERE.parent / "yoga-vhe-run218/gui-observer.py"))
    observer = prior["instrument_observer"](observer)
    start = observer.index("parse_guest_facts() {\n")
    end = observer.index("\n( ulimit -f 4; exec /usr/sbin/sysctl", start)
    return observer[:start] + FACTS_PARSER + observer[end + 1:]
