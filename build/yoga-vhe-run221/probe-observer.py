#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Stage the exact signed display probe once, after the boot measurements."""

import re


def configure_probe(observer: str, lba: int, size: int, sha: str, cdhash: str) -> str:
    assert lba > 0 and 0 < size <= 128 * 1024
    assert re.fullmatch(r"[0-9a-f]{64}", sha) and re.fullmatch(r"[0-9a-f]{40}", cdhash)

    def replace(old, new):
        nonlocal observer
        if observer.count(old) != 1:
            raise ValueError(f"expected one observer anchor: {old!r}")
        observer = observer.replace(old, new, 1)

    replace('facts_pid=\nobserver_seconds=', 'facts_pid=\nprobe_pid=\nprobe_started=0\nobserver_seconds=')
    replace('"$flusher" "$facts_pid";', '"$flusher" "$facts_pid" "$probe_pid";')
    replace('"$work/display" "$work/facts"\n',
            '"$work/display" "$work/facts" "$work/probe-blocks" "$work/probe-file" "$work/probe-log" "$work"/probe-result-*.json\n')
    loop = r'''    if [[ -n $probe_pid ]]; then
        if ! kill -0 "$probe_pid" 2>/dev/null; then
            probe_rc=0
            wait "$probe_pid" || probe_rc=$?
            probe_pid=
            printf 'YOGA_GUI_PROBE_EXIT rc=%s elapsed=%s\n' "$probe_rc" "$SECONDS" >>"$report"
            /usr/bin/grep -E '^(ADRENO-VERDICT display status=|YOGA_GUI_PROBE_REJECT )' "$work/probe-log" >>"$report" || :
        elif (( SECONDS >= display_test_deadline )); then
            kill -KILL "$probe_pid" 2>/dev/null || :
            wait "$probe_pid" 2>/dev/null || :
            probe_pid=
            printf 'YOGA_GUI_PROBE_EXIT rc=124 elapsed=%s\n' "$SECONDS" >>"$report"
        fi
    fi
    if (( !probe_started && SECONDS >= 520 && SECONDS + 55 <= observer_seconds )); then
        probe_started=1
        display_test_deadline=$((SECONDS + 45))
        printf 'YOGA_GUI_PROBE_START elapsed=%s\n' "$SECONDS" >>"$report"
        (
            ulimit -f 320
            set -o pipefail
            probe_file=$work/probe-file
            if ! /bin/dd if=/dev/rdisk0 of="$work/probe-blocks" bs=4096 skip=@LBA@ count=@BLOCKS@ 2>/dev/null ||
               ! /usr/bin/head -c @SIZE@ "$work/probe-blocks" >"$probe_file"; then
                printf 'YOGA_GUI_PROBE_REJECT transport\n'; exit 1
            fi
            got=$(/usr/bin/shasum -a 256 "$probe_file")
            if [[ ${got%% *} != @SHA@ ]]; then
                printf 'YOGA_GUI_PROBE_REJECT digest\n'; exit 1
            fi
            /bin/chmod 700 "$probe_file"
            actual=$(/usr/bin/codesign -dvvv "$probe_file" 2>&1)
            case $'\n'"$actual"$'\n' in
                *$'\n'CDHash=@CDHASH@$'\n'*) ;;
                *) printf 'YOGA_GUI_PROBE_REJECT cdhash\n'; exit 1 ;;
            esac
            if ! /usr/bin/codesign --verify --strict "$probe_file"; then
                printf 'YOGA_GUI_PROBE_REJECT signature\n'; exit 1
            fi
            exec "$probe_file" --wait 8 --hold 8 --report-base "$work/probe-result"
        ) </dev/null >"$work/probe-log" 2>&1 &
        probe_pid=$!
    fi
'''
    for token, value in (('@LBA@', lba), ('@BLOCKS@', (size + 4095) // 4096), ('@SIZE@', size),
                         ('@SHA@', sha), ('@CDHASH@', cdhash)):
        loop = loop.replace(token, str(value))
    anchor = 'while (( SECONDS < observer_seconds )); do\n'
    replace(anchor, anchor + loop)
    return observer
