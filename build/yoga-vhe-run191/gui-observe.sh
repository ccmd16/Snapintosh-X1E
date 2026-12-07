#!/bin/bash
# Collect a bounded, boot-specific report from launchd after single-user exit.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
umask 077

case " $(sysctl -n kern.bootargs) " in
    *" snapdiag=191 "*) ;;
    *) exit 0 ;;
esac

daemon=/System/Volumes/Data/Library/LaunchDaemons/org.snapintosh.yoga.gui-probe.run191.plist
logs=/System/Volumes/Data/Library/Logs
report=$logs/SnapintoshGUIProbe191.txt
[[ -d $logs && ! -L $logs ]] || exit 1
work=$(mktemp -d "$logs/.snapdiag191.XXXXXXXX") || exit 1
cleanup() {
    rm -f "$daemon" "$work/sample" "$work/report"
    rmdir "$work"
    sync
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
printf 'YOGA_GUI_BEGIN %s\n' "$(date -u +%FT%TZ)" >"$work/report"
ln "$work/report" "$report" || exit 1
exec >>"$report" 2>&1
sysctl -n kern.boottime

probe() {
    local child timer status=0
    "$@" </dev/null >"$work/sample" 2>&1 &
    child=$!
    ( sleep 7 & delay=$!
      trap 'kill "$delay" 2>/dev/null; exit 0' TERM
      wait "$delay" && kill -KILL "$child" 2>/dev/null
    ) &
    timer=$!
    wait "$child" || status=$?
    kill -TERM "$timer" 2>/dev/null || :
    wait "$timer" 2>/dev/null || :
    return "$status"
}

inspect_display() {
    local class status match
    for class in AdrenoX2 AdrenoDisplay; do
        probe ioreg -l -w0 -r -d 1 -c "$class"
        status=$?
        match=$(grep -E '(<class Adreno(X2|Display)|"MetalPlugin(Name|ClassName)"|"AdrenoDisplayStats"|IOFBOnline|IOFBDependent)' "$work/sample" |
            cut -c 1-340 | head -10)
        printf 'YOGA_GUI_IOREG class=%s rc=%s\n' "$class" "$status"
        [[ -z $match ]] || printf '%s\n' "$match"
    done
}

inspect_windowserver() {
    local pid=$1 tool status entries
    for tool in vmmap lsof; do
        if [[ $tool == vmmap ]]; then
            probe vmmap -w "$pid"
        else
            probe lsof -nP -a -d txt -p "$pid"
        fi
        status=$?
        entries=$(grep -F 'AdrenoMetal.bundle/Contents/' "$work/sample" | cut -c 1-340 | head -8)
        printf 'YOGA_GUI_MAP pid=%s tool=%s rc=%s match=%s\n' "$pid" "$tool" "$status" "${entries:+yes}"
        if [[ -n $entries ]]; then
            printf '%s\n' "$entries"
            break
        fi
        if (( status != 0 )); then
            head -2 "$work/sample" | cut -c 1-340
        fi
    done
}

last_pid=''
for sample in 1 2 3 4 5 6 7 8 9 10 11 12; do
    login=$(pgrep -x loginwindow | paste -sd , -)
    servers=$(pgrep -x WindowServer)
    printf 'YOGA_GUI_SAMPLE %s utc=%s loginwindow=%s WindowServer=%s\n' \
        "$sample" "$(date -u +%FT%TZ)" "${login:-absent}" "$(printf '%s' "$servers" | tr '\n' ',')"
    if (( sample == 1 || sample == 6 || sample == 12 )); then
        probe launchctl print system/com.apple.WindowServer
        printf 'YOGA_GUI_LAUNCHCTL rc=%s\n' "$?"
        grep -Ei 'state =|pid =|runs =|last exit|not find|could not' "$work/sample" | cut -c 1-340 | head -8
        inspect_display
    fi
    if [[ $servers =~ ^[0-9]+$ && ( $servers != "$last_pid" || $sample == 6 || $sample == 12 ) ]]; then
        inspect_windowserver "$servers"
    fi
    last_pid=$servers
    (( sample == 12 )) || sleep 5
done

probe log show --last 3m --style compact \
    --predicate 'subsystem == "org.snapintosh.adreno" OR eventMessage CONTAINS[c] "AdrenoMetal" OR (process == "WindowServer" AND (messageType == error OR messageType == fault))'
printf 'YOGA_GUI_LOG rc=%s\n' "$?"
tail -25 "$work/sample" | cut -c 1-340
printf 'YOGA_GUI_COMPLETE\n'
