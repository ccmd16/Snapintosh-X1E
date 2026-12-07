#!/bin/bash
set -Eeuo pipefail
umask 077
export LC_ALL=C
trap 'rc=$?; printf "YOGA_GUI_STAGE_ERROR line=%s rc=%s\nYOGA_GUI_STAGE_FAILED\n" "$LINENO" "$rc" >&2' ERR

[[ "$(/usr/bin/id -u)" == 0 ]]
case " $(/usr/sbin/sysctl -n kern.bootargs) " in
    *" snapdiag=234 "*) ;;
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
boot_stamp=$(/usr/sbin/sysctl -n kern.boottime)
[[ "$boot_stamp" =~ sec[[:space:]]*=[[:space:]]*([0-9]+),[[:space:]]*usec[[:space:]]*=[[:space:]]*([0-9]+) ]] || fail "Missing guest boot timestamp."
report=$logs/SnapintoshGUIProbe234-${BASH_REMATCH[1]}-${BASH_REMATCH[2]}.txt
[[ ! -L "$data/Library" && -d "$logs" && ! -L "$logs" ]]
[[ ! -e "$report" && ! -L "$report" ]]
stage_dir=$(/usr/bin/mktemp -d "$logs/.snapdiag234-launch.XXXXXXXX")
worker=$stage_dir/observer.sh
trap '/bin/rm -f "$worker"; /bin/rmdir "$stage_dir"' EXIT
/bin/cat >"$worker" <<'YOGA_GUI_OBSERVER'
#!/bin/bash
YOGA_OBSERVER_SECONDS=950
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
net_pid=
net_next=0
net_targets=(70 410)
serial_job=
serial_started=0
facts_pid=
probe_pid=
probe_started=0
probe_log=${report%.txt}-NativeAlloc.txt
observer_seconds=${YOGA_OBSERVER_SECONDS:-520}
collect_compiler_cpu=${YOGA_COMPILER_CPU:-0}
collect_display_stats=${YOGA_DISPLAY_STATS:-0}
cleanup() {
    for child in "$logger" "$probe" "$net_pid" "$cpu_probe" "$display_probe" "$serial_job" "$flusher" "$facts_pid" "$probe_pid" "${raw_job:-}" "${text_job:-}"; do
        if [[ -n $child ]]; then kill -TERM "$child" 2>/dev/null || :; fi
    done
    /bin/rm -f "$work/launchctl" "$work/cpu" "$work/display" "$work/facts" "$work/probe-blocks" "$work/probe-file" "$work/snapshot-pid" "$work/windowserver-stackshot.js"
    /bin/rm -f "$work/console.plist" "$work/interfaces"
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
    predicate+=' OR (process == "WindowServer" AND (category == "DisplayState" OR message CONTAINS[c] "digital mode" OR message CONTAINS[c] "relbuf" OR message CONTAINS[c] "IOFB" OR message CONTAINS[c] "vsync" OR message CONTAINS[c] "TimingEnable"))'
fi
if (( collect_compiler_cpu )); then
    predicate+=' OR ((process BEGINSWITH "MTLCompilerService") AND (message CONTAINS[c] "error" OR message CONTAINS[c] "failed" OR message CONTAINS[c] "compil"))'
fi
attempt=0
next_checkpoint=220
next_cpu_sample=430
display_targets=(300 440 550)
display_next=0
next_flush=60
printf 'YOGA_GUI_READY pid=%s\n' "$$" >>"$report"
printf 'YOGA_GUI_NATIVE_ONLY synthetic_present=disabled\n' >>"$report"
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
late_stage=0
late_due=575
late_reason=deadline
saw_compositor=0
stream_fragment=
raw_job=
text_job=
snapshot_path=${report%.txt}-WindowServer.stackshot
snapshot_status=${report%.txt}-WindowServer.snapshot-status.txt
exec 9<"$stream"

start_raw_snapshot() {
    (
        current_pids=$(/usr/bin/pgrep -x WindowServer) || current_pids=
        if [[ ! "$current_pids" =~ ^[1-9][0-9]*$ ]]; then
            printf 'YOGA234_STACKSHOT_NO_TARGET\n'
            exit 1
        fi
        printf '%s\n' "$current_pids" >"$work/snapshot-pid"
        /bin/cat >"$work/windowserver-stackshot.js" <<'YOGA234_STACKSHOT_JS'
// SPDX-License-Identifier: MIT
// Capture the target's wait records through the XNU stackshot configuration API.
function run(argv) {
    const [pidText, output] = argv;
    if (argv.length !== 2 || !/^[1-9][0-9]*$/.test(pidText) ||
        !/^(?:\/System\/Volumes\/Data)?\/Library\/Logs\/SnapintoshGUIProbe234-[0-9]+-[0-9]+-WindowServer\.stackshot$/.test(output)) {
        throw new Error("invalid stackshot arguments");
    }
    const pid = Number(pidText);
    if (pid > 2147483647) throw new Error("invalid WindowServer PID");
    console.log("YOGA234_STACKSHOT_BRIDGE");
    ObjC.bindFunction("stackshot_config_create", ["pointer", []]);
    ObjC.bindFunction("stackshot_config_set_pid", ["int", ["pointer", "int"]]);
    ObjC.bindFunction("stackshot_config_set_flags", ["int", ["pointer", "unsigned long"]]);
    ObjC.bindFunction("stackshot_capture_with_config", ["int", ["pointer"]]);
    ObjC.bindFunction("stackshot_config_get_stackshot_buffer", ["pointer", ["pointer"]]);
    ObjC.bindFunction("stackshot_config_get_stackshot_size", ["unsigned int", ["pointer"]]);
    ObjC.bindFunction("stackshot_config_dealloc", ["int", ["pointer"]]);
    ObjC.bindFunction("creat", ["int", ["string", "unsigned short"]]);
    ObjC.bindFunction("write", ["long", ["int", "pointer", "unsigned long"]]);
    ObjC.bindFunction("fsync", ["int", ["int"]]);
    ObjC.bindFunction("close", ["int", ["int"]]);
    ObjC.bindFunction("rename", ["int", ["string", "string"]]);
    ObjC.bindFunction("unlink", ["int", ["string"]]);

    const config = $.stackshot_config_create();
    function check(stage, rc) {
        if (rc !== 0) throw new Error(stage + " rc=" + rc);
    }
    const partial = output + ".partial";
    let published = false;
    try {
        check("target", $.stackshot_config_set_pid(config, pid));
        const flags = 0x10000 + 0x1000000; // KCDATA_FORMAT and THREAD_WAITINFO
        check("flags", $.stackshot_config_set_flags(config, flags));
        console.log("YOGA234_STACKSHOT_CAPTURE pid=" + pid);
        check("capture", $.stackshot_capture_with_config(config));

        const size = $.stackshot_config_get_stackshot_size(config);
        if (size < 32 || size > 8 * 1024 * 1024) {
            throw new Error("unexpected stackshot length=" + size);
        }
        const bytes = $.stackshot_config_get_stackshot_buffer(config);
        const fd = $.creat(partial, 0o600);
        if (fd < 0) throw new Error("open output failed");
        try {
            if ($.write(fd, bytes, size) !== size) throw new Error("short stackshot write");
            check("sync", $.fsync(fd));
        } finally {
            check("close", $.close(fd));
        }
        check("publish", $.rename(partial, output));
        published = true;
        return "YOGA234_STACKSHOT_SAVED pid=" + pid + " bytes=" + size;
    } finally {
        if (!published) $.unlink(partial);
        $.stackshot_config_dealloc(config);
    }
}
YOGA234_STACKSHOT_JS
        exec /usr/bin/osascript -l JavaScript "$work/windowserver-stackshot.js" "$current_pids" "$snapshot_path"
    ) </dev/null >>"$snapshot_status" 2>&1 &
    raw_job=$!
    raw_deadline=$((SECONDS + 105))
}

arm_post_capture_probes() {
    late_stage=2
    next_checkpoint=$((SECONDS + 18))
    next_cpu_sample=$((SECONDS + 105))
    display_targets=("$((SECONDS + 18))" "$((SECONDS + 115))")
    net_targets=("$((SECONDS + 130))")
    next_flush=$SECONDS
    local pid=
    if [[ -r "$work/snapshot-pid" ]]; then IFS= read -r pid <"$work/snapshot-pid" || :; fi
    if [[ "$pid" =~ ^[1-9][0-9]*$ ]]; then
        ( ulimit -f 2048
          exec /usr/sbin/spindump "$pid" 2 25 -onlyTarget -noBinary -file "${report%.txt}-WindowServer.spindump.txt"
        ) </dev/null >>"$snapshot_status" 2>&1 &
        text_job=$!
        text_deadline=$((SECONDS + 210))
        printf 'YOGA234_SPINDUMP_BEGIN pid=%s elapsed=%s\n' "$pid" "$SECONDS" >>"$report"
    fi
}

late_diagnostic_tick() {
    local line= rc=0
    if (( late_stage == 0 )); then
        if (( !saw_compositor )); then
            while IFS= read -r -u 9 line; do
                line=$stream_fragment$line
                stream_fragment=
                case "$line" in
                    *'WindowServer['*']'*'Metal compositor activated.'*)
                        saw_compositor=1
                        printf 'YOGA234_METAL_SEEN elapsed=%s %s\n' "$SECONDS" "$line" >>"$report"
                        if (( SECONDS + 45 < late_due )); then
                            late_due=$((SECONDS + 45))
                            late_reason=metal-settled
                        else
                            late_reason=deadline-after-metal
                        fi
                        break
                        ;;
                esac
            done
            if (( !saw_compositor )); then stream_fragment=$stream_fragment$line; fi
        fi
        if (( SECONDS >= late_due )); then
            late_stage=1
            printf 'YOGA234_DIAGNOSTICS_BEGIN elapsed=%s trigger=%s\n' "$SECONDS" "$late_reason" >>"$report"
            start_raw_snapshot
        fi
    fi

    if [[ -n $raw_job ]]; then
        if ! kill -0 "$raw_job" 2>/dev/null; then
            rc=0
            wait "$raw_job" || rc=$?
            raw_job=
            if [[ -s $snapshot_path ]]; then
                printf 'YOGA234_RAW_RESULT rc=%s saved=yes elapsed=%s\n' "$rc" "$SECONDS" >>"$report"
            else
                printf 'YOGA234_RAW_RESULT rc=%s saved=no elapsed=%s\n' "$rc" "$SECONDS" >>"$report"
            fi
            arm_post_capture_probes
        elif (( SECONDS >= raw_deadline )); then
            kill -KILL "$raw_job" 2>/dev/null || :
            raw_job=
            printf 'YOGA234_RAW_RESULT rc=124 elapsed=%s\n' "$SECONDS" >>"$report"
            arm_post_capture_probes
        fi
    fi

    if [[ -n $text_job ]]; then
        if ! kill -0 "$text_job" 2>/dev/null; then
            rc=0
            wait "$text_job" || rc=$?
            text_job=
            printf 'YOGA234_SPINDUMP_END rc=%s elapsed=%s\n' "$rc" "$SECONDS" >>"$report"
        elif (( SECONDS >= text_deadline )); then
            kill -KILL "$text_job" 2>/dev/null || :
            text_job=
            printf 'YOGA234_SPINDUMP_END rc=124 elapsed=%s\n' "$SECONDS" >>"$report"
        fi
    fi
}
while (( SECONDS < observer_seconds )); do
    late_diagnostic_tick
    if [[ -n $probe_pid ]]; then
        if ! kill -0 "$probe_pid" 2>/dev/null; then
            probe_rc=0
            wait "$probe_pid" || probe_rc=$?
            probe_pid=
            printf 'YOGA_GUI_PROBE_EXIT rc=%s elapsed=%s\n' "$probe_rc" "$SECONDS" >>"$report"
            /usr/bin/grep -E '^(ADRENO-VERDICT display status=|YOGA_GUI_PROBE_REJECT )' "$probe_log" >>"$report" || :
        elif (( SECONDS >= display_test_deadline )); then
            kill -KILL "$probe_pid" 2>/dev/null || :
            probe_pid=
            printf 'YOGA_GUI_PROBE_EXIT rc=124 elapsed=%s\n' "$SECONDS" >>"$report"
        fi
    fi
    if (( late_stage == 2 && !probe_started && SECONDS + 190 <= observer_seconds )); then
        probe_started=1
        display_test_deadline=$((SECONDS + 180))
        printf 'YOGA_GUI_PROBE_START elapsed=%s\n' "$SECONDS" >>"$report"
        (
            ulimit -f 320
            set -o pipefail
            probe_file=$work/probe-file
            printf 'YOGA_NATIVE_IO_READ_BEGIN elapsed=%s\n' "$SECONDS"
            if ! /bin/dd if=/dev/rdisk0 of="$work/probe-blocks" bs=4096 skip=28448528 count=14 2>/dev/null ||
               ! /usr/bin/head -c 55712 "$work/probe-blocks" >"$probe_file"; then
                printf 'YOGA_GUI_PROBE_REJECT transport\n'; exit 1
            fi
            got=$(/usr/bin/shasum -a 256 "$probe_file")
            if [[ ${got%% *} != 055f8c86267c4d0f814d381e289534b0ee960abcb63962b94fb209113b54eb00 ]]; then
                printf 'YOGA_GUI_PROBE_REJECT digest\n'; exit 1
            fi
            printf 'YOGA_NATIVE_IO_SHA_OK elapsed=%s\n' "$SECONDS"
            /bin/chmod 700 "$probe_file"
            actual=$(/usr/bin/codesign -dvvv "$probe_file" 2>&1)
            case $'\n'"$actual"$'\n' in
                *$'\n'CDHash=c0f4f0dae6341b884b7b71620649ee6984b7b3a0$'\n'*) ;;
                *) printf 'YOGA_GUI_PROBE_REJECT cdhash\n'; exit 1 ;;
            esac
            if ! /usr/bin/codesign --verify --strict "$probe_file"; then
                printf 'YOGA_GUI_PROBE_REJECT signature\n'; exit 1
            fi
            printf 'YOGA_NATIVE_IO_EXEC signature=verified elapsed=%s\n' "$SECONDS"
            exec "$probe_file" --no-swap
        ) </dev/null >"$probe_log" 2>&1 &
        probe_pid=$!
    fi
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
	<string>org.snapintosh.yoga-serial-run234</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/sh</string>
		<string>-c</string>
		<string>case " $(/usr/sbin/sysctl -n kern.bootargs) " in *" snapdiag=234 "*) ;; *) exit 0;; esac; while :; do [ -t 0 ] || exec &lt;/dev/console &gt;/dev/console 2&gt;&amp;1; printf "YOGA_USB_%s\n" SHELL_READY; /usr/bin/script -q /dev/null /bin/zsh -f -i; /bin/sleep 2; done</string>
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
    if [[ -z $probe ]] && (( late_stage == 2 && SECONDS >= next_checkpoint )); then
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
                        if (name == "WindowServer" || name == "loginwindow" || name == "Finder" || name == "Dock" || name == "SystemUIServer" || name ~ /^MTLCompilerService([_.].*)?$/) {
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
        if [[ -z $cpu_probe ]] && (( late_stage == 2 && SECONDS >= next_cpu_sample )); then
            ( ulimit -f 96; exec ps -axww -o pid= -o state= -o time= -o comm= ) </dev/null >"$work/cpu" 2>&1 &
            cpu_probe=$!
            cpu_deadline=$((SECONDS + 20))
            next_cpu_sample=$((SECONDS + 65))
        fi
    fi

    if (( collect_display_stats )); then
        if [[ -n $display_probe ]]; then
            if ! kill -0 "$display_probe" 2>/dev/null; then
                rc=0
                wait "$display_probe" || rc=$?
                display_probe=
                printf 'YOGA_GUI_DISPLAY sample=%s rc=%s elapsed=%s\n' "$display_next" "$rc" "$SECONDS" >>"$report"
                if (( rc == 0 )); then
                    awk -v sample="$display_next" '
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
                        service == 1 && /"(AdrenoScanoutRowBytes|AdrenoScanoutWidth|AdrenoScanoutHeight|DisplayWidth|DisplayHeight|DPTimingModeId|IOFBOnline|IOFBCurrentDisplayMode|IOFBCurrentPixelDepth)"[[:space:]]*=/ {
                            mode = mode " " $0
                        }
                        END {
                            printf "YOGA_GUI_PANEL sample=%s service=%s count=%d", sample, service ? "present" : "missing", service
                            if (service) {
                                printf " active=%s mapped=%s stats=%s", active, mapped ? "yes" : "unreported", stats ? "published" : "unpublished"
                                printf " attrs=%s colors=%s timings=%s", attrs ? "yes" : "unreported", colors ? "yes" : "unreported", timings ? "yes" : "unreported"
                                emit("AdrenoScanoutRowBytes AdrenoScanoutWidth AdrenoScanoutHeight DisplayWidth DisplayHeight DPTimingModeId IOFBOnline IOFBCurrentDisplayMode IOFBCurrentPixelDepth", mode)
                                if (stats) emit("Presents Drops Blank CopyErrors LastCopyError LastWidth LastHeight CopyTimed PublishedBytes ConsoleDisabled", stats)
                            }
                            printf "\n"
                        }
                    ' "$work/display" >>"$report"
                fi
            elif (( SECONDS >= display_deadline )); then
                kill -KILL "$display_probe" 2>/dev/null || :
                wait "$display_probe" 2>/dev/null || :
                display_probe=
                printf 'YOGA_GUI_DISPLAY sample=%s rc=124 elapsed=%s\n' "$display_next" "$SECONDS" >>"$report"
            fi
        fi
        if [[ -z $display_probe ]] && (( late_stage == 2 && display_next < ${#display_targets[@]} )); then
            now=$SECONDS
            target=${display_targets[display_next]}
            if (( now >= target && now + 45 <= observer_seconds )); then
                ( ulimit -f 24; exec ioreg -p IOService -r -c AdrenoDisplay -d 1 -l -w 0 ) </dev/null >"$work/display" 2>&1 &
                display_probe=$!
                display_deadline=$((now + 32))
                ((++display_next))
                printf 'YOGA_GUI_DISPLAY_BEGIN sample=%s target=%s elapsed=%s\n' "$display_next" "$target" "$now" >>"$report"
            fi
        fi
    fi

    if [[ -n $net_pid ]]; then
        if ! kill -0 "$net_pid" 2>/dev/null; then
            net_rc=0
            wait "$net_pid" || net_rc=$?
            net_pid=
            printf 'YOGA_NET_SAMPLE sample=%s rc=%s elapsed=%s\n' "$net_next" "$net_rc" "$SECONDS" >>"$report"
            if (( net_rc == 0 )); then
                awk -v sample="$net_next" '
                    /^[[:alnum:]_]+:[[:space:]]+flags=/ {
                        iface = $1
                        sub(/:$/, "", iface)
                        if (iface != "lo0") {
                            interfaces[++count] = iface
                            link[iface] = "unreported"
                            ipv4[iface] = "none"
                            ipv6[iface] = "none"
                        }
                    }
                    iface != "" && iface != "lo0" && $1 == "status:" && $2 ~ /^(active|inactive)$/ {
                        link[iface] = $2
                    }
                    iface != "" && iface != "lo0" && $1 == "inet" && $2 ~ /^[0-9.]+$/ {
                        ipv4[iface] = $2
                    }
                    iface != "" && iface != "lo0" && $1 == "inet6" && $2 ~ /^[[:xdigit:]:.]+$/ {
                        ipv6[iface] = $2
                    }
                    END {
                        for (i = 1; i <= count && i <= 20; i++) {
                            n = interfaces[i]
                            printf "YOGA_NET_INTERFACE sample=%s name=%s link=%s ipv4=%s ipv6=%s\n", sample, n, link[n], ipv4[n], ipv6[n]
                        }
                        printf "YOGA_NET_NONLOOPBACK sample=%s count=%d\n", sample, count
                    }
                ' "$work/interfaces" >>"$report"
            fi
        elif (( SECONDS >= net_deadline )); then
            kill -KILL "$net_pid" 2>/dev/null || :
            wait "$net_pid" 2>/dev/null || :
            net_pid=
            printf 'YOGA_NET_SAMPLE sample=%s rc=124 elapsed=%s\n' "$net_next" "$SECONDS" >>"$report"
        fi
    fi
    if [[ -z $net_pid ]] && (( late_stage == 2 && net_next < ${#net_targets[@]} )); then
        if (( SECONDS >= net_targets[net_next] && SECONDS + 40 <= observer_seconds )); then
            ( ulimit -f 16; exec /sbin/ifconfig -a ) </dev/null >"$work/interfaces" 2>&1 &
            net_pid=$!
            net_deadline=$((SECONDS + 32))
            ((++net_next))
        fi
    fi

    if (( late_stage == 2 && SECONDS >= next_flush )) && { [[ -z $flusher ]] || ! kill -0 "$flusher" 2>/dev/null; }; then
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
        printf 'YOGA_GUI_REPORT path=%s\n' "${report##*/}"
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