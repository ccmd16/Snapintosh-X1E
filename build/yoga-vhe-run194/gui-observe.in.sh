#!/bin/bash
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
umask 077
report=$1
work=$(mktemp -d '/System/Volumes/Data/Library/Logs/.snapdiag194.XXXXXXXX') || exit 1
cleanup() {
    rm -f "$work"/output.* "$work/report"
    rmdir "$work"
}
trap cleanup EXIT
trap 'printf "YOGA_GUI_SIGNAL elapsed=%s\n" "$SECONDS"; exit 1' INT TERM
printf 'YOGA_GUI_BEGIN %s\n' "$(date -u +%FT%TZ)" >"$work/report"
ln "$work/report" "$report" || exit 1
exec >>"$report" 2>&1
printf 'YOGA_GUI_READY pid=%s\n' "$$"

flush_pid=''
request_flush() {
    if [[ -z $flush_pid ]] || ! kill -0 "$flush_pid" 2>/dev/null; then
        /bin/sync </dev/null >/dev/null 2>&1 &
        flush_pid=$!
    fi
}

# A stuck tool may not accept a signal immediately. Use separate output files
# and advance the sampler at the deadline even if the child has not reaped.
probe_count=0
probe() {
    local name=$1 child tick status
    shift
    ((++probe_count))
    output=$work/output.$probe_count
    printf 'YOGA_GUI_PROBE name=%s phase=start elapsed=%s\n' "$name" "$SECONDS"
    ( ulimit -f 2048; exec "$@" ) </dev/null >"$output" 2>&1 &
    child=$!
    for ((tick=0; tick<8; ++tick)); do
        if ! kill -0 "$child" 2>/dev/null; then
            status=0
            wait "$child" || status=$?
            printf 'YOGA_GUI_PROBE name=%s rc=%s elapsed=%s\n' "$name" "$status" "$SECONDS"
            return "$status"
        fi
        sleep 1
    done
    kill -KILL "$child" 2>/dev/null || :
    printf 'YOGA_GUI_PROBE name=%s rc=124 elapsed=%s\n' "$name" "$SECONDS"
    return 124
}

emit() {
    awk 'length($0) { print substr($0, 1, 300); exit }' "$output"
}

emit_metal() {
    if grep -Fq 'AdrenoMetal.bundle/Contents/' "$output"; then
        printf 'YOGA_GUI_MAP tool=%s pid=%s match=yes\n' "$1" "$pid"
        grep -m 1 -F 'AdrenoMetal.bundle/Contents/' "$output" | cut -c 1-300
    else
        printf 'YOGA_GUI_MAP tool=%s pid=%s match=no\n' "$1" "$pid"
    fi
}

last_pid=''
last_state=''
request_flush
for ((sample=1; sample<=40; ++sample)); do
    printf 'YOGA_GUI_TICK sample=%s elapsed=%s\n' "$sample" "$SECONDS"
    pid=''
    state=''
    if probe launchctl launchctl print system/com.apple.WindowServer; then
        pid=$(awk '$0 ~ /^\tpid = [0-9]+$/ { print $3; exit }' "$output")
        state=$(awk '$0 ~ /^\tstate = / { print $3; exit }' "$output")
        awk '/^\t(state|pid|runs|program|last exit code|last terminating signal) = / {
                print substr($0, 1, 300)
            }' "$output"
    else
        emit
    fi
    rm -f "$output"

    if [[ $pid =~ ^[0-9]+$ ]] &&
        [[ $pid != "$last_pid" || $state != "$last_state" || $((sample % 6)) == 0 ]]; then
        probe process ps -p "$pid" -o pid=,comm=
        emit
        rm -f "$output"
        if [[ $state == running ]]; then
            if probe vmmap vmmap -w "$pid"; then
                emit_metal vmmap
            else
                emit
            fi
            rm -f "$output"
            if probe lsof lsof -nP -a -d txt -p "$pid"; then
                emit_metal lsof
            else
                emit
            fi
            rm -f "$output"
        fi
    fi
    last_pid=$pid
    last_state=$state

    if (( sample == 1 || sample % 8 == 0 )); then
        for class in AdrenoX2 AdrenoDisplay; do
            if probe "$class" ioreg -l -w0 -r -d 1 -c "$class"; then
                grep -E '(<class Adreno(X2|Display)|"MetalPlugin(Name|ClassName)"|"AdrenoDisplayStats"|IOFBOnline)' "$output" |
                    cut -c 1-300 | head -6
            else
                emit
            fi
            rm -f "$output"
        done
    fi
    (( sample % 4 == 0 )) && request_flush
    printf 'YOGA_GUI_SLEEP sample=%s elapsed=%s\n' "$sample" "$SECONDS"
    (( sample == 40 )) || sleep 10
done
printf 'YOGA_GUI_COMPLETE elapsed=%s\n' "$SECONDS"
request_flush
