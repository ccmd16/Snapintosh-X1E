#!/bin/bash
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
umask 077
report=$1
work=$(mktemp -d "/System/Volumes/Data/Library/Logs/.snapdiag193.XXXXXXXX") || exit 1
cleanup() {
    rm -f "$work/sample" "$work/report"
    rmdir "$work"
    sync
}
trap cleanup EXIT
trap 'exit 1' INT TERM
printf 'YOGA_GUI_BEGIN %s\n' "$(date -u +%FT%TZ)" >"$work/report"
ln "$work/report" "$report" || exit 1
exec >>"$report" 2>&1
sysctl -n kern.boottime
printf 'YOGA_GUI_READY pid=%s\n' "$$"
sync

@PROBE_COMMANDS@

last_pid=''
for ((sample=1; sample <= 18; ++sample)); do
    login=$(pgrep -x loginwindow | paste -sd , -)
    servers=$(pgrep -x WindowServer)
    printf 'YOGA_GUI_SAMPLE %s utc=%s loginwindow=%s WindowServer=%s\n' \
        "$sample" "$(date -u +%FT%TZ)" "${login:-absent}" "$(printf '%s' "$servers" | tr '\n' ',')"
    if (( sample == 1 || sample % 4 == 0 || sample == 18 )); then
        probe launchctl print system/com.apple.WindowServer
        printf 'YOGA_GUI_LAUNCHCTL rc=%s\n' "$?"
        grep -Ei 'state =|pid =|runs =|last exit|not find|could not' "$work/sample" | cut -c 1-340 | head -8
        inspect_display
        sync
    fi
    if [[ $servers =~ ^[0-9]+$ && ( $servers != "$last_pid" || $sample == 8 || $sample == 18 ) ]]; then
        inspect_windowserver "$servers"
    fi
    last_pid=$servers
    (( sample == 18 )) || sleep 20
done
probe log show --last 6m --style compact \
    --predicate 'subsystem == "org.snapintosh.adreno" OR eventMessage CONTAINS[c] "AdrenoMetal" OR (process == "WindowServer" AND (messageType == error OR messageType == fault))'
printf 'YOGA_GUI_LOG rc=%s\n' "$?"
tail -25 "$work/sample" | cut -c 1-340
printf 'YOGA_GUI_COMPLETE\n'
