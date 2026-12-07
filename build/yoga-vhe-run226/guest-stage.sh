#!/bin/bash
set -Eeuo pipefail
umask 077
export LC_ALL=C
trap 'rc=$?; printf "YOGA_GUI_STAGE_ERROR line=%s rc=%s\nYOGA_GUI_STAGE_FAILED\n" "$LINENO" "$rc" >&2' ERR

[[ "$(/usr/bin/id -u)" == 0 ]]
case " $(/usr/sbin/sysctl -n kern.bootargs) " in
    *" snapdiag=226 "*) ;;
    *) false ;;
esac
if ! /sbin/mount | /usr/bin/grep -F ' on /System/Volumes/Data ' >/dev/null; then
    /sbin/mount -P 1
    /usr/libexec/init_data_protection
    /sbin/mount -P 2
fi
(
trap - ERR
# Install or verify the signed Yoga A7xx Metal plug-in from macOS.
set -euo pipefail
export LC_ALL=C

data=/System/Volumes/Data
expected_uuid=B216175B-3BD5-40B6-94CD-268A7E01556E
parent=$data/Library/GPUBundles
bundle=$parent/AdrenoMetal.bundle
archive_sha=7d4fde380cea59b112deacf8d515130c77779c23b9e97d5144c232e80542e1f2
plugin_cdhash=5d2070eef48690771db7b75c882fc2087ac5f1c2
compiler_cdhash=f009a76d3938d00b88a30efe1444a3dee2fbcf03

fail() { printf '%s\n' "$*" >&2; exit 1; }

volume_uuid() {
    local name=$1 tool value status registry entry bsd i
    local uuid_pattern='^[[:xdigit:]]{8}(-[[:xdigit:]]{4}){3}-[[:xdigit:]]{12}$'
    for tool in /System/Library/Filesystems/apfs.fs/Contents/Resources/apfs.util /usr/sbin/apfs.util; do
        [[ -x "$tool" ]] || continue
        status=0
        value=$("$tool" -k "$name" 2>/dev/null) || status=$?
        # FSUR_IO_SUCCESS is -3, exposed by the shell as 253.
        if [[ ( "$status" == 0 || "$status" == 253 ) && "$value" =~ $uuid_pattern ]]; then
            printf '%s\n' "$value"
            return 0
        fi
    done

    registry=$(/usr/sbin/ioreg -a -r -c AppleAPFSVolume -d 1) || return 1
    for ((i=0; i<64; i++)); do
        entry=$(printf '%s' "$registry" | /usr/bin/plutil -extract "$i" xml1 -o - - 2>/dev/null) || break
        bsd=$(printf '%s' "$entry" | /usr/bin/plutil -extract 'BSD Name' raw -o - - 2>/dev/null) || continue
        [[ "$bsd" == "$name" ]] || continue
        value=$(printf '%s' "$entry" | /usr/bin/plutil -extract UUID raw -o - - 2>/dev/null) || return 1
        [[ "$value" =~ $uuid_pattern ]] || return 1
        printf '%s\n' "$value"
        return 0
    done
    return 1
}

verify_data_volume() {
    local line uuid
    local mount_pattern='^(/dev/disk[0-9]+s[0-9]+) on /System/Volumes/Data \((apfs, .*)\)$'
    line=$(/sbin/mount | /usr/bin/awk '
        $2 == "on" && $3 == "/System/Volumes/Data" { count++; line = $0 }
        END { if (count != 1) exit 1; print line }
    ') || fail 'Expected exactly one Data mount.'
    [[ "$line" =~ $mount_pattern ]] || fail "Unexpected Data mount: $line"
    data_device=${BASH_REMATCH[1]}
    data_flags=", ${BASH_REMATCH[2]}, "
    [[ "$data_flags" == *', root data, '* ]] || fail 'The mount lacks the APFS root Data flag.'
    uuid=$(volume_uuid "${data_device##*/}" | /usr/bin/tr a-f A-F) ||
        fail "Could not identify APFS UUID for $data_device."
    [[ "$uuid" == "$expected_uuid" ]] ||
        fail "Data UUID $uuid differs from the pinned UUID $expected_uuid."
}

require_writable_data() {
    [[ $EUID -eq 0 ]] || fail 'The installer needs an administrator shell in the guest.'
    case "$data_flags" in
        *', read-only, '*|*', ro, '*|*', noowners, '*|*', ignore ownership, '*|*', ignore-ownership, '*)
            fail "The Data mount must be writable with ownership enabled: $data_flags"
            ;;
    esac
}

check_signature() {
    local observed
    /usr/bin/codesign --verify --strict "$1"
    observed=$(/usr/bin/codesign -dvvv "$1" 2>&1 | /usr/bin/awk -F= '$1 == "CDHash" { print $2 }')
    [[ "$observed" == "$2" ]] || fail "Unexpected CDHash for $1: $observed"
    printf 'CDHash %s %s\n' "$observed" "$1"
}

verify_installed() {
    [[ -d "$bundle" && ! -L "$bundle" ]] || fail "Missing $bundle"
    check_signature "$bundle" "$plugin_cdhash"
    check_signature "$bundle/Contents/Frameworks/libAdrenoCompiler.dylib" "$compiler_cdhash"
}

[[ "$(/usr/bin/uname -s)" == Darwin ]] || fail 'Run from the target macOS guest.'
[[ $# -ge 1 ]] || fail "Usage: $0 check-volume | verify | install <archive> | runtime"
[[ ! -L "$data" && ! -L "$data/Library" && ! -L "$parent" ]] || fail 'Unexpected symbolic link in the Data volume path.'
verify_data_volume

require_writable_data
verify_installed
printf 'YOGA_A7XX_ALREADY_INSTALLED\n'
)

data=/System/Volumes/Data
logs=$data/Library/Logs
report=$logs/SnapintoshGUIProbe226.txt
[[ ! -L "$data/Library" && -d "$logs" && ! -L "$logs" ]]
[[ ! -e "$report" && ! -L "$report" ]]
stage_dir=$(/usr/bin/mktemp -d "$logs/.snapdiag226-launch.XXXXXXXX")
worker=$stage_dir/observer.sh
trap '/bin/rm -f "$worker"; /bin/rmdir "$stage_dir"' EXIT
/bin/cat >"$worker" <<'YOGA_GUI_OBSERVER'
#!/bin/bash
YOGA_OBSERVER_SECONDS=620
YOGA_COMPILER_CPU=1
YOGA_DISPLAY_STATS=1
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
umask 077

report=$1
stream=${report%.txt}-WindowServer.txt
work=$(/usr/bin/mktemp -d "${report%.txt}.XXXXXXXX")
logger=
probe=
cpu_probe=
display_probe=
flusher=
facts_pid=
ws_sample_pid=
ws_sample_started=0
probe_pid=
probe_started=0
probe_prepare_started=0
probe_prepare_pid=
probe_prepare_rc=not_started
serial_job=
serial_started=0
observer_seconds=${YOGA_OBSERVER_SECONDS:-520}
collect_compiler_cpu=${YOGA_COMPILER_CPU:-0}
collect_display_stats=${YOGA_DISPLAY_STATS:-0}
cleanup() {
    for child in "$logger" "$probe" "$ws_sample_pid" "$cpu_probe" "$display_probe" "$flusher" "$facts_pid" "$probe_pid" "$serial_job" "$probe_prepare_pid"; do
        if [[ -n $child ]]; then kill -TERM "$child" 2>/dev/null || :; fi
    done
    /bin/rm -f "$work/launchctl" "$work/cpu" "$work/display" "$work/facts" "$work/probe-blocks" "$work/probe-file" "$work/probe-log" "$work/probe-prepare-log" "$work/probe-verify-error" "$work/probe-verify-ps" "$work/probe-verified" "$work"/probe-result-*.json
    /bin/rm -f "$work/console.plist" "$work/ws-stack" "$work/ws-stack-stderr"
    /bin/rmdir "$work"
}
trap cleanup EXIT
trap 'rc=$?; printf "YOGA_GUI_OBSERVER_ERROR line=%s rc=%s elapsed=%s\n" "$LINENO" "$rc" "$SECONDS" >>"$report"; exit "$rc"' ERR
trap 'exit 1' INT TERM
(
    set -o noclobber
    printf 'YOGA_GUI_BEGIN %s\n' "$(date -u +%FT%TZ)" >"$report"
    printf 'YOGA_GUI_STREAM_BEGIN observer=%s at=%s\n' "$$" "$(date -u +%FT%TZ)" >"$stream"
)

predicate='(process == "WindowServer" AND (message CONTAINS[c] "Metal" OR message CONTAINS[c] "GPU" OR message CONTAINS[c] "renderer" OR message CONTAINS[c] "assert" OR message CONTAINS[c] "abort" OR message CONTAINS[c] "error" OR message CONTAINS[c] "failed" OR message CONTAINS[c] "exception")) OR subsystem == "org.snapintosh.adreno" OR ((process == "launchd" OR process == "ReportCrash" OR process == "ReportCrashService") AND message CONTAINS[c] "WindowServer")'
if (( collect_display_stats )); then
    predicate+=' OR (process == "WindowServer" AND (category == "DisplayState" OR message CONTAINS[c] "digital mode"))'
fi
if (( collect_compiler_cpu )); then
    predicate+=' OR ((process BEGINSWITH "MTLCompilerService") AND (message CONTAINS[c] "error" OR message CONTAINS[c] "failed" OR message CONTAINS[c] "compil"))'
fi
predicate+=' OR ((process == "loginwindow" OR process == "SecurityAgent") AND (message CONTAINS[c] "error" OR message CONTAINS[c] "failed"))'
attempt=0
next_checkpoint=220
next_cpu_sample=370
display_targets=(350 430 555)
display_next=0
display_phase=
next_flush=60
printf 'YOGA_GUI_READY pid=%s\n' "$$" >>"$report"
guest_fact_number() {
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
( ulimit -f 4; exec /usr/sbin/sysctl kern.boottime hw.memsize hw.logicalcpu ) </dev/null >"$work/facts" 2>/dev/null &
facts_pid=$!
facts_deadline=$((SECONDS + 20))
printf 'YOGA_GUI_LOOP_START elapsed=%s\n' "$SECONDS" >>"$report"
while (( SECONDS < observer_seconds )); do
    if (( !serial_started && SECONDS >= 20 && SECONDS + 100 < observer_seconds )); then
        serial_started=1
        serial_until=$((SECONDS + 90))
        /bin/cat >"$work/console.plist" <<'YOGA_SERIAL_PLIST'
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>EnvironmentVariables</key>
	<dict>
		<key>HOME</key>
		<string>/var/root</string>
		<key>PATH</key>
		<string>/usr/bin:/bin:/usr/sbin:/sbin</string>
		<key>TERM</key>
		<string>vt100</string>
	</dict>
	<key>Label</key>
	<string>org.snapintosh.yoga-serial-trial</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/sh</string>
		<string>-c</string>
		<string>case " $(/usr/sbin/sysctl -n kern.bootargs) " in *" snapdiag=226 "*) ;; *) exit 0;; esac; while :; do [ -t 0 ] || exec &lt;/dev/console &gt;/dev/console 2&gt;&amp;1; printf "YOGA_USB_%s\n" SHELL_READY; /usr/bin/script -q /dev/null /bin/zsh -f -i; /bin/sleep 2; done</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
	<key>StandardErrorPath</key>
	<string>/dev/console</string>
	<key>StandardInPath</key>
	<string>/dev/console</string>
	<key>StandardOutPath</key>
	<string>/dev/console</string>
</dict>
</plist>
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
    if [[ -n $probe_prepare_pid ]]; then
        if ! kill -0 "$probe_prepare_pid" 2>/dev/null; then
            probe_prepare_rc=0
            wait "$probe_prepare_pid" || probe_prepare_rc=$?
        elif (( SECONDS >= probe_prepare_deadline )); then
            kill -KILL "$probe_prepare_pid" 2>/dev/null || :
            wait "$probe_prepare_pid" 2>/dev/null || :
            probe_prepare_rc=124
        fi
        if [[ $probe_prepare_rc != running ]]; then
            probe_prepare_pid=
            if [[ $probe_prepare_rc != 0 && -f $work/probe-verified ]]; then
                printf 'YOGA_GUI_PROBE_VERIFIED_RECOVERED worker_rc=%s elapsed=%s\n' "$probe_prepare_rc" "$SECONDS" >>"$report"
                probe_prepare_rc=0
            fi
            printf 'YOGA_GUI_PROBE_PREPARE_EXIT rc=%s elapsed=%s\n' "$probe_prepare_rc" "$SECONDS" >>"$report"
            /usr/bin/grep -E '^YOGA_GUI_PROBE_(PHASE |REJECT |VERIFY_)' "$work/probe-prepare-log" >>"$report" || :
        fi
    fi
    if (( !probe_prepare_started && SECONDS >= 285 && SECONDS + 175 <= observer_seconds )); then
        probe_prepare_started=1
        probe_prepare_rc=running
        probe_prepare_deadline=$((SECONDS + 165))
      if (( probe_prepare_deadline > observer_seconds - 55 )); then
        probe_prepare_deadline=$((observer_seconds - 55))
      fi
        printf 'YOGA_GUI_PROBE_PREPARE_START elapsed=%s deadline=%s\n' "$SECONDS" "$probe_prepare_deadline" >>"$report"
        (
            ulimit -f 320
            set -o pipefail
            probe_file=$work/probe-file
            printf 'YOGA_GUI_PROBE_PHASE read\n'
            if ! /bin/dd if=/dev/rdisk0 of="$work/probe-blocks" bs=4096 skip=28448528 count=14 2>/dev/null ||
               ! /usr/bin/head -c 55712 "$work/probe-blocks" >"$probe_file"; then
                printf 'YOGA_GUI_PROBE_REJECT transport\n'; exit 1
            fi
            printf 'YOGA_GUI_PROBE_PHASE digest\n'
            got=$(/usr/bin/shasum -a 256 "$probe_file")
            if [[ ${got%% *} != 055f8c86267c4d0f814d381e289534b0ee960abcb63962b94fb209113b54eb00 ]]; then
                printf 'YOGA_GUI_PROBE_REJECT digest\n'; exit 1
            fi
            /bin/chmod 700 "$probe_file"
            printf 'YOGA_GUI_PROBE_PHASE cdhash\n'
            actual=$(/usr/bin/codesign -dvvv "$probe_file" 2>&1)
            case $'\n'"$actual"$'\n' in
                *$'\n'CDHash=c0f4f0dae6341b884b7b71620649ee6984b7b3a0$'\n'*) ;;
                *) printf 'YOGA_GUI_PROBE_REJECT cdhash\n'; exit 1 ;;
            esac
            verify_start=$SECONDS
            verify_deadline=$((SECONDS + 65))
            /usr/bin/codesign --verify --strict "$probe_file" 2>"$work/probe-verify-error" &
            verify_pid=$!
            verify_ps=
            trap 'if [[ -n $verify_ps ]]; then kill -KILL "$verify_ps" 2>/dev/null || :; fi
                  if [[ -n $verify_pid ]]; then kill -KILL "$verify_pid" 2>/dev/null || :; fi' EXIT
            trap 'exit 124' TERM
            printf 'YOGA_GUI_PROBE_VERIFY_BEGIN pid=%s elapsed=%s\n' "$verify_pid" "$SECONDS"
            while kill -0 "$verify_pid" 2>/dev/null && (( SECONDS < verify_deadline )); do
                /bin/sleep 1
            done
            if kill -0 "$verify_pid" 2>/dev/null; then
                printf 'YOGA_GUI_PROBE_VERIFY_TIMEOUT pid=%s duration=%s state=running\n' "$verify_pid" "$((SECONDS - verify_start))"
                /bin/ps -p "$verify_pid" -o pid=,ppid=,state=,etime=,comm= >"$work/probe-verify-ps" 2>/dev/null &
                verify_ps=$!
                for verify_sample in 1 2; do
                    if ! kill -0 "$verify_ps" 2>/dev/null; then break; fi
                    /bin/sleep 1
                done
                if kill -0 "$verify_ps" 2>/dev/null; then kill -KILL "$verify_ps" 2>/dev/null || :; fi
                wait "$verify_ps" 2>/dev/null || :
                verify_ps=
                while IFS= read -r verify_line; do
                    printf 'YOGA_GUI_PROBE_VERIFY_PROCESS %.240s\n' "$verify_line"
                done <"$work/probe-verify-ps"
                kill -KILL "$verify_pid" 2>/dev/null || :
                wait "$verify_pid" 2>/dev/null || :
                verify_pid=
                exit 124
            fi
            verify_rc=0
            wait "$verify_pid" || verify_rc=$?
            verify_pid=
            if (( verify_rc == 0 )); then : >"$work/probe-verified"; fi
            printf 'YOGA_GUI_PROBE_VERIFY_EXIT rc=%s duration=%s elapsed=%s\n' "$verify_rc" "$((SECONDS - verify_start))" "$SECONDS"
            /usr/bin/head -n 8 "$work/probe-verify-error" | while IFS= read -r verify_line; do
                printf 'YOGA_GUI_PROBE_VERIFY_DETAIL %.240s\n' "$verify_line"
            done
            if (( verify_rc != 0 )); then
                printf 'YOGA_GUI_PROBE_REJECT signature\n'
                exit "$verify_rc"
            fi
        ) </dev/null >"$work/probe-prepare-log" 2>&1 &
        probe_prepare_pid=$!
    fi

    if [[ -n $probe_pid ]]; then
        if ! kill -0 "$probe_pid" 2>/dev/null; then
            probe_rc=0
            wait "$probe_pid" || probe_rc=$?
        elif (( SECONDS >= display_test_deadline )); then
            kill -KILL "$probe_pid" 2>/dev/null || :
            wait "$probe_pid" 2>/dev/null || :
            probe_rc=124
        fi
        if [[ $probe_rc != running ]]; then
            probe_pid=
            printf 'YOGA_GUI_PROBE_EXIT rc=%s elapsed=%s\n' "$probe_rc" "$SECONDS" >>"$report"
            probe_report=
            for probe_result in "$work"/probe-result-*.json; do
                if [[ -f $probe_result ]]; then
                    probe_report=$probe_result
                    break
                fi
            done
            if [[ -n $probe_report ]]; then
                printf 'YOGA_GUI_PROBE_RESULT_BEGIN\n' >>"$report"
                /usr/bin/head -c 4096 "$probe_report" >>"$report" || :
                printf '\nYOGA_GUI_PROBE_RESULT_END\n' >>"$report"
            else
                printf 'YOGA_GUI_PROBE_RESULT_MISSING rc=%s\n' "$probe_rc" >>"$report"
            fi
            /usr/bin/grep -E '^(ADRENO-VERDICT display status=|YOGA_GUI_PROBE_(REJECT |PHASE )|SnapintoshDisplayProbe:)' "$work/probe-log" >>"$report" || :
        fi
    fi
    if [[ -n $ws_sample_pid ]]; then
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
    if (( !ws_sample_started && !probe_started && SECONDS >= 400 && SECONDS + 45 <= observer_seconds )); then
        ws_sample_started=1
        ws_sample_deadline=$((SECONDS + 30))
        printf 'YOGA_GUI_WS_SAMPLE_START elapsed=%s\n' "$SECONDS" >>"$report"
        ( ulimit -f 192; exec /usr/bin/sample WindowServer 1 10 -file "$work/ws-stack" ) \
            </dev/null >/dev/null 2>"$work/ws-stack-stderr" &
        ws_sample_pid=$!
    fi

    if (( !probe_started && SECONDS >= 470 && SECONDS + 55 <= observer_seconds )) && [[ -z $probe_prepare_pid ]]; then
        probe_started=1
        if [[ $probe_prepare_rc != 0 || ! -f $work/probe-verified ]]; then
            printf 'YOGA_GUI_PROBE_SKIPPED prepare_rc=%s elapsed=%s\n' "$probe_prepare_rc" "$SECONDS" >>"$report"
        else
            probe_rc=running
            display_test_deadline=$((SECONDS + 45))
            printf 'YOGA_GUI_PROBE_START elapsed=%s\n' "$SECONDS" >>"$report"
            (
                ulimit -f 320
                probe_file=$work/probe-file
                got=$(/usr/bin/shasum -a 256 "$probe_file")
                if [[ ${got%% *} != 055f8c86267c4d0f814d381e289534b0ee960abcb63962b94fb209113b54eb00 ]]; then
                    printf 'YOGA_GUI_PROBE_REJECT post_verify_digest\n'; exit 1
                fi
                printf 'YOGA_GUI_PROBE_PHASE exec elapsed=%s\n' "$SECONDS"
            exec "$probe_file" --wait 8 --hold 8 --report-base "$work/probe-result"
            ) </dev/null >"$work/probe-log" 2>&1 &
            probe_pid=$!
        fi
    fi
    if [[ -n $facts_pid ]]; then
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
    if [[ -n $logger ]] && ! kill -0 "$logger" 2>/dev/null; then
        rc=0
        wait "$logger" || rc=$?
        logger=
        printf 'YOGA_GUI_STREAM_EXIT rc=%s elapsed=%s\n' "$rc" "$SECONDS" >>"$report"
    fi
    if [[ -z $logger ]] && (( $(wc -c <"$stream") < 60 * 1024 - 512 )); then
        ( ulimit -f 60; exec log stream --style compact --predicate "$predicate" ) </dev/null >>"$stream" 2>&1 &
        logger=$!
        ((++attempt))
        printf 'YOGA_GUI_STREAM_START pid=%s attempt=%s elapsed=%s\n' "$logger" "$attempt" "$SECONDS" >>"$report"
    fi

    if [[ -n $probe ]]; then
        if ! kill -0 "$probe" 2>/dev/null; then
            rc=0
            wait "$probe" || rc=$?
            probe=
            printf 'YOGA_GUI_LAUNCHCTL rc=%s elapsed=%s\n' "$rc" "$SECONDS" >>"$report"
            awk '/^[[:space:]]*(state|pid|runs|last exit code) = / {print; if (++n == 4) exit}' "$work/launchctl" >>"$report"
        elif (( SECONDS >= probe_deadline )); then
            kill -KILL "$probe" 2>/dev/null || :
            wait "$probe" 2>/dev/null || :
            probe=
            printf 'YOGA_GUI_LAUNCHCTL rc=124 elapsed=%s\n' "$SECONDS" >>"$report"
        fi
    fi
    if [[ -z $probe ]] && (( SECONDS >= next_checkpoint )); then
        ( ulimit -f 8; exec launchctl print system/com.apple.WindowServer ) </dev/null >"$work/launchctl" 2>&1 &
        probe=$!
        probe_deadline=$((SECONDS + 20))
        next_checkpoint=$((SECONDS + 100))
    fi

    if (( collect_compiler_cpu )); then
        if [[ -n $cpu_probe ]]; then
            if ! kill -0 "$cpu_probe" 2>/dev/null; then
                rc=0
                wait "$cpu_probe" || rc=$?
                cpu_probe=
                printf 'YOGA_GUI_CPU rc=%s elapsed=%s\n' "$rc" "$SECONDS" >>"$report"
                if (( rc == 0 )); then
                    awk '$1 ~ /^[0-9]+$/ {
                        name = $4
                        sub(/^.*\//, "", name)
                        if (name == "WindowServer" || name == "loginwindow" || name ~ /^MTLCompilerService([_.].*)?$/) {
                            printf "YOGA_GUI_PROCESS name=%s pid=%s state=%s cpu=%s\n", name, $1, $2, $3
                            if (++n == 8) exit
                        }
                    }' "$work/cpu" >>"$report"
                fi
            elif (( SECONDS >= cpu_deadline )); then
                kill -KILL "$cpu_probe" 2>/dev/null || :
                wait "$cpu_probe" 2>/dev/null || :
                cpu_probe=
                printf 'YOGA_GUI_CPU rc=124 elapsed=%s\n' "$SECONDS" >>"$report"
            fi
        fi
        if [[ -z $cpu_probe ]] && (( SECONDS >= next_cpu_sample )); then
            ( ulimit -f 96; exec ps -axww -o pid= -o state= -o time= -o comm= ) </dev/null >"$work/cpu" 2>&1 &
            cpu_probe=$!
            cpu_deadline=$((SECONDS + 20))
            next_cpu_sample=$((SECONDS + 90))
        fi
    fi

    if (( collect_display_stats )); then
        if [[ -n $display_probe ]]; then
            if ! kill -0 "$display_probe" 2>/dev/null; then
                rc=0
                wait "$display_probe" || rc=$?
                display_probe=
                printf 'YOGA_GUI_DISPLAY sample=%s phase=%s rc=%s elapsed=%s\n' "$display_next" "$display_phase" "$rc" "$SECONDS" >>"$report"
                if (( rc == 0 )); then
                    awk -v sample="$display_next" -v phase="$display_phase" '
                        function value(key, line, pattern, result) {
                            pattern = "\"" key "\"[[:space:]]*=[[:space:]]*[[:alnum:]-]+"
                            if (!match(line, pattern)) return ""
                            result = substr(line, RSTART, RLENGTH)
                            sub(/.*=[[:space:]]*/, "", result)
                            return result
                        }
                        function emit(keys, line, names, n, i, v) {
                            n = split(keys, names, " ")
                            for (i = 1; i <= n; ++i) {
                                v = value(names[i], line)
                                if (v != "") printf " %s=%s", names[i], v
                            }
                        }
                        /<class AdrenoDisplay[,>]/ {
                            service++
                            if (service == 1) active = ($0 ~ /, active[,>]/ ? "yes" : "no")
                        }
                        service == 1 && /"AdrenoDisplayStats"[[:space:]]*=/ { stats = $0 }
                        service == 1 && /"AdrenoScanoutPhysical"[[:space:]]*=/ { mapped = 1 }
                        service == 1 && /"DisplayAttributes"[[:space:]]*=/ { attrs = 1 }
                        service == 1 && /"ColorElements"[[:space:]]*=/ { colors = 1 }
                        service == 1 && /"TimingElements"[[:space:]]*=/ { timings = 1 }
                        service == 1 && /"(AdrenoScanoutRowBytes|DisplayWidth|DisplayHeight|DPTimingModeId|IOFBOnline)"[[:space:]]*=/ {
                            mode = mode " " $0
                        }
                        END {
                            printf "YOGA_GUI_PANEL sample=%s phase=%s service=%s count=%d", sample, phase, service ? "present" : "missing", service
                            if (service) {
                                printf " active=%s mapped=%s stats=%s", active, mapped ? "yes" : "unreported", stats ? "published" : "unpublished"
                                printf " attrs=%s colors=%s timings=%s", attrs ? "yes" : "unreported", colors ? "yes" : "unreported", timings ? "yes" : "unreported"
                                emit("AdrenoScanoutRowBytes DisplayWidth DisplayHeight DPTimingModeId IOFBOnline", mode)
                                if (stats) emit("Presents Drops Blank CopyErrors LastCopyError LastWidth LastHeight CopyTimed CopyMicros CopyMaintMicros CopyWriteMicros PublishedBytes PublishedRegions SourceBytes LayerMask CursorOnlySwaps CursorImmediate ConsoleDisabled", stats)
                            }
                            printf "\n"
                        }
                    ' "$work/display" >>"$report"
                fi
            elif (( SECONDS >= display_deadline )); then
                kill -KILL "$display_probe" 2>/dev/null || :
                wait "$display_probe" 2>/dev/null || :
                display_probe=
                printf 'YOGA_GUI_DISPLAY sample=%s phase=%s rc=124 elapsed=%s\n' "$display_next" "$display_phase" "$SECONDS" >>"$report"
            fi
        fi
        if [[ -z $display_probe ]] && (( display_next < ${#display_targets[@]} )); then
            now=$SECONDS
            target=${display_targets[display_next]}
            if (( now >= target && now + 12 <= observer_seconds )) && { (( display_next != 2 )) || { (( probe_started )) && [[ -z $probe_pid ]]; }; }; then
                if [[ -n $probe_pid ]]; then display_phase=during_probe
                elif (( probe_started )); then display_phase=after_probe
                else display_phase=before_probe; fi
                ( ulimit -f 24; exec ioreg -p IOService -r -c AdrenoDisplay -d 1 -l -w 0 ) </dev/null >"$work/display" 2>&1 &
                display_probe=$!
                display_deadline=$((now + 12))
                ((++display_next))
                printf 'YOGA_GUI_DISPLAY_BEGIN sample=%s target=%s elapsed=%s\n' "$display_next" "$target" "$now" >>"$report"
            fi
        fi
    fi

    if (( SECONDS >= next_flush )) && { [[ -z $flusher ]] || ! kill -0 "$flusher" 2>/dev/null; }; then
        /bin/sync </dev/null >/dev/null 2>&1 &
        flusher=$!
        next_flush=$((SECONDS + 60))
    fi
    /bin/sleep 8
done
if (( collect_display_stats )); then
    printf 'YOGA_GUI_DISPLAY_END started=%s expected=%s pending=%s elapsed=%s\n' "$display_next" "${#display_targets[@]}" "${display_probe:-none}" "$SECONDS" >>"$report"
fi
printf 'YOGA_GUI_COMPLETE elapsed=%s\n' "$SECONDS" >>"$report"
/bin/sync
YOGA_GUI_OBSERVER
(
    trap '' HUP
    exec /bin/bash "$worker" "$report"
) </dev/null >/dev/null 2>&1 &
observer_pid=$!
for ((attempt=0; attempt < 20; ++attempt)); do
    if /usr/bin/grep -Fqx "YOGA_GUI_READY pid=$observer_pid" "$report" 2>/dev/null; then
        disown "$observer_pid"
        printf 'YOGA_GUI_STAGED\n'
        exit 0
    fi
    if ! kill -0 "$observer_pid" 2>/dev/null; then
        printf 'YOGA_GUI_OBSERVER_EXITED\n' >&2
        false
    fi
    /bin/sleep 1
done
kill -TERM "$observer_pid" 2>/dev/null || :
printf 'YOGA_GUI_OBSERVER_TIMEOUT\n' >&2
false