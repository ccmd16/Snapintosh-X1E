archive_bytes=18474605
chunk_bytes=942080
control_lba=28448528
data_lba=28448529
#!/bin/bash
# SPDX-License-Identifier: MIT
set -Eeuo pipefail
umask 077

run_installer() {
    /bin/bash -s -- "$@" <<'YOGA_INSTALLER'
#!/bin/bash
# Install or verify the signed Yoga A7xx Metal plug-in from macOS.
set -euo pipefail
export LC_ALL=C

data=/System/Volumes/Data
expected_uuid=B216175B-3BD5-40B6-94CD-268A7E01556E
parent=$data/Library/GPUBundles
bundle=$parent/AdrenoMetal.bundle
archive_sha=7d4fde380cea59b112deacf8d515130c77779c23b9e97d5144c232e80542e1f2
plugin_cdhash=042679cdf0cb84f15bce15b776f2b2d3c611247b
compiler_cdhash=adf6a57befe8905381d88e458687309a48ad3404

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

if [[ "$1" == check-volume ]]; then
    require_writable_data
    printf 'YOGA_A7XX_VOLUME_OK %s %s\n' "$data_device" "$expected_uuid"
    exit 0
fi
[[ "$1" == install ]]
shift
[[ $# -eq 1 && -f "$1" ]] || fail 'Expected the signed upgrade archive.'
require_writable_data
[[ -d "$parent" && ! -L "$parent" && ! -L "$bundle" ]]
archive_digest=$(/usr/bin/shasum -a 256 <"$1" | /usr/bin/awk '{ print $1 }')
[[ "$archive_digest" == dae219aacade75a3e644178b8f33659522af9e3a2dee38aefe57b1e5779c5867 ]] || fail 'Upgrade archive hash mismatch.'

old_hash=766be195b5c9e40fb71a55535219e9ac4607677a
new_hash=c66e5e58470ea4b87a14aca4e64a05a5b5cc64de
old_compiler_hash=$compiler_cdhash
new_compiler_hash=adf6a57befe8905381d88e458687309a48ad3404
backup_dir=$parent/.yoga-a7xx-run253-backup
backup=$backup_dir/AdrenoMetal.bundle
[[ ! -L "$backup_dir" && ! -L "$backup" ]]

verify_bundle() {
    [[ -d "$1" && ! -L "$1" ]]
    /usr/bin/codesign --verify --deep --strict "$1"
    check_signature "$1" "$2"
    check_signature "$1/Contents/Frameworks/libAdrenoCompiler.dylib" "$3"
}

# Recover an interruption between moving the previous bundle and activating the new one.
if [[ ! -e "$bundle" && -d "$backup" ]]; then
    verify_bundle "$backup" "$old_hash" "$old_compiler_hash"
    /bin/mv -n "$backup" "$parent/"
    [[ -d "$bundle" && ! -e "$backup" ]]
    /bin/sync
fi

current=$(/usr/bin/codesign -dvvv "$bundle" 2>&1 | /usr/bin/awk -F= '$1 == "CDHash" { print $2 }')
if [[ "$current" == "$new_hash" ]]; then
    verify_bundle "$bundle" "$new_hash" "$new_compiler_hash"
    verify_bundle "$backup" "$old_hash" "$old_compiler_hash"
    exit 0
fi
[[ "$current" == "$old_hash" && ! -e "$backup" ]] || fail 'Unexpected installed or backup bundle.'
verify_bundle "$bundle" "$old_hash" "$old_compiler_hash"

stage=$(/usr/bin/mktemp -d "$parent/.yoga-a7xx-upgrade.XXXXXXXX")
installed=0
committed=0
upgrade_cleanup() {
    local rc=$?
    trap - EXIT
    if (( !committed )) && [[ -d "$backup" ]]; then
        if (( installed )) && [[ -d "$bundle" && ! -L "$bundle" ]]; then
            /bin/mv -n "$bundle" "$stage/rejected" || rc=1
        fi
        if [[ ! -e "$bundle" && ! -L "$bundle" ]]; then
            /bin/mv -n "$backup" "$parent/" || rc=1
            /bin/sync
        fi
        [[ ! -e "$backup" && -d "$bundle" ]] || printf 'YOGA_A7XX_ROLLBACK_PENDING\n' >&2
    fi
    [[ "$stage" == "$parent"/.yoga-a7xx-upgrade.* ]] && /bin/rm -rf -- "$stage"
    exit "$rc"
}
trap upgrade_cleanup EXIT

/usr/bin/tar -xf "$1" -C "$stage" AdrenoMetal.bundle
candidate=$stage/AdrenoMetal.bundle
/usr/sbin/chown -R root:wheel "$candidate"
verify_bundle "$candidate" "$new_hash" "$new_compiler_hash"
/usr/bin/install -d -o root -g wheel -m 700 "$backup_dir"
/bin/mv -n "$bundle" "$backup_dir/"
[[ ! -e "$bundle" && -d "$backup" ]]
/bin/mv -n "$candidate" "$parent/"
[[ ! -e "$candidate" && -d "$bundle" ]]
installed=1
verify_bundle "$bundle" "$new_hash" "$new_compiler_hash"
/bin/sync
committed=1
printf 'YOGA_A7XX_UPGRADED %s\n' "$new_hash"
YOGA_INSTALLER
}

phase=mount
trap 'rc=$?; printf "YOGA_A7XX_ERROR phase=%s line=%s rc=%s\nYOGA_A7XX_FAILED\n" "$phase" "$LINENO" "$rc" >&2' ERR
data=/System/Volumes/Data
test "$(/usr/bin/id -u)" = 0
if ! /sbin/mount | /usr/bin/grep -F ' on /System/Volumes/Data ' >/dev/null; then
    /sbin/mount -P 1
    /usr/libexec/init_data_protection
    /sbin/mount -P 2
fi
/sbin/mount | /usr/bin/grep -F ' on /System/Volumes/Data '
phase=volume
run_installer check-volume
test -d "$data/private/var/tmp"
test ! -L "$data/private/var/tmp"

phase=transfer
temp=$(/usr/bin/mktemp -d "$data/private/var/tmp/yoga-a7xx.XXXXXXXX")
cleanup() {
    [[ "$temp" == "$data"/private/var/tmp/yoga-a7xx.* ]] &&
        /bin/rm -rf -- "$temp"
}
trap cleanup EXIT
archive=$temp/AdrenoMetal.tar.gz
remain=$archive_bytes
test -c /dev/rdisk0
for ((i=0; remain>0; i++)); do
    printf -v tag '%02d' "$i"
    seen=
    for ((probe=0; probe<20; probe++)); do
        printf 'YOGA_MEDIA_REQUEST:%s\n' "$tag"
        /bin/sleep 0.2
        seen=$(/bin/dd if=/dev/rdisk0 bs=4096 skip="$control_lba" count=1 2>/dev/null | /usr/bin/tr -d '\000')
        [[ "$tag" == "$seen" ]] && break
    done
    test "$tag" = "$seen"
    bytes=$((remain < chunk_bytes ? remain : chunk_bytes))
    blocks=$(((bytes + 4095) / 4096))
    /bin/dd if=/dev/rdisk0 of="$temp/chunk" bs=4096 skip="$data_lba" count="$blocks" 2>/dev/null
    test "$(/usr/bin/stat -f '%z' "$temp/chunk")" = "$((blocks * 4096))"
    /usr/bin/head -c "$bytes" "$temp/chunk" >>"$archive"
    remain=$((remain - bytes))
done
test "$(/usr/bin/stat -f '%z' "$archive")" = "$archive_bytes"
printf 'YOGA_A7XX_TRANSFERRED bytes=%s\n' "$archive_bytes"

phase=install
run_installer install "$archive"
printf 'YOGA_A7XX_INSTALLED\n'

for pref in "$data/Library/Preferences/com.apple.coreanimation.plist" "$data/Library/Preferences/.GlobalPreferences.plist" "$data/Library/Preferences/com.apple.WindowServer.plist"; do
    [ -f "$pref" ] || /usr/bin/plutil -create xml1 "$pref"
    for key in CAEnableDisplayICC CAEnableIOSurfaceCompression CAEnableFramebufferCompression CAEnableDeepFramebuffer; do
        /usr/bin/plutil -replace "$key" -bool false "$pref"
    done
    /bin/chmod 0644 "$pref"
done
/bin/rm -rf "$data"/private/var/folders/*/*/C/org.snapintosh.AdrenoMetal/shader-cache "$data"/private/var/folders/*/*/C/*/org.snapintosh.AdrenoMetal/shader-cache 2>/dev/null || :
printf 'YOGA_CA_PREFS_SET\n'

phase=observer

data=/System/Volumes/Data
logs=$data/Library/Logs
boot_stamp=$(/usr/sbin/sysctl -n kern.boottime)
[[ "$boot_stamp" =~ sec[[:space:]]*=[[:space:]]*([0-9]+),[[:space:]]*usec[[:space:]]*=[[:space:]]*([0-9]+) ]] || fail "Missing guest boot timestamp."
report=$logs/SnapintoshGUIProbe254-${BASH_REMATCH[1]}-${BASH_REMATCH[2]}.txt
[[ ! -L "$data/Library" && -d "$logs" && ! -L "$logs" ]]
[[ ! -e "$report" && ! -L "$report" ]]
stage_dir=$(/usr/bin/mktemp -d "$logs/.snapdiag254-launch.XXXXXXXX")
worker=$stage_dir/observer.sh
trap '/bin/rm -f "$worker"; /bin/rmdir "$stage_dir"' EXIT
/bin/cat >"$worker" <<'YOGA_GUI_OBSERVER'
#!/bin/bash
YOGA_OBSERVER_SECONDS=1300
YOGA_COMPILER_CPU=1
YOGA_DISPLAY_STATS=1
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
umask 077
[ -x /usr/bin/caffeinate ] && /usr/bin/caffeinate -d -i -m -s </dev/null >/dev/null 2>&1 &
[ -x /usr/bin/pmset ] && /usr/bin/pmset -a sleep 0 displaysleep 0 disksleep 0 >/dev/null 2>&1 || :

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
probe_log=${report%.txt}-NativePresent.txt
observer_seconds=${YOGA_OBSERVER_SECONDS:-520}
collect_compiler_cpu=${YOGA_COMPILER_CPU:-0}
collect_display_stats=${YOGA_DISPLAY_STATS:-0}
cleanup() {
    for child in "$logger" "$probe" "$net_pid" "$cpu_probe" "$display_probe" "$serial_job" "$flusher" "$facts_pid" "$probe_pid" "${snapshot_job:-}"; do
        if [[ -n $child ]]; then kill -TERM "$child" 2>/dev/null || :; fi
    done
    /bin/rm -f "$work/launchctl" "$work/cpu" "$work/display" "$work/facts" "$work/probe-blocks" "$work/probe-file" 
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
snapshot_pid=
snapshot_job=
snapshot_path=${report%.txt}-WindowServer.live-sample.txt
snapshot_status=${report%.txt}-WindowServer.snapshot-status.txt
exec 9<"$stream"

arm_display_probe() {
    late_stage=2
    next_checkpoint=$((SECONDS + 18))
    next_cpu_sample=$((SECONDS + 105))
    display_targets=("$((SECONDS + 18))" "$((SECONDS + 115))")
    net_targets=("$((SECONDS + 130))")
    next_flush=$SECONDS
}

start_display_sample() {
    (
        pid=$snapshot_pid
        if [[ ! "$pid" =~ ^[1-9][0-9]*$ ]]; then
            pid=$(/usr/bin/pgrep -x WindowServer) || pid=
        fi
        if [[ ! "$pid" =~ ^[1-9][0-9]*$ ]]; then
            printf 'YOGA254_SAMPLE_NO_TARGET\n'
            exit 1
        fi
        printf 'YOGA254_SAMPLE_BEGIN pid=%s\n' "$pid"
        ulimit -f 8192
        exec /usr/bin/sample "$pid" 2 5 -file "$snapshot_path"
    ) </dev/null >>"$snapshot_status" 2>&1 &
    snapshot_job=$!
    snapshot_deadline=$((SECONDS + 165))
}

late_diagnostic_tick() {
    local line= rc=0 saved=no
    if (( late_stage == 0 )); then
        if (( !saw_compositor )); then
            while IFS= read -r -u 9 line; do
                line=$stream_fragment$line
                stream_fragment=
                case "$line" in
                    *'WindowServer['*']'*'Metal compositor activated.'*)
                        saw_compositor=1
                        pattern='WindowServer\[([0-9]+):'
                        if [[ "$line" =~ $pattern ]]; then snapshot_pid=${BASH_REMATCH[1]}; fi
                        printf 'YOGA254_METAL_SEEN elapsed=%s %s\n' "$SECONDS" "$line" >>"$report"
                        if (( SECONDS + 40 < late_due )); then
                            late_due=$((SECONDS + 40))
                            late_reason=metal-settled
                        fi
                        break
                        ;;
                esac
            done
            if (( !saw_compositor )); then stream_fragment=$stream_fragment$line; fi
        fi
        if (( SECONDS >= late_due )); then
            late_stage=1
            printf 'YOGA254_DIAGNOSTICS_BEGIN elapsed=%s trigger=%s\n' "$SECONDS" "$late_reason" >>"$report"
            start_display_sample
        fi
    fi

    if [[ -z $snapshot_job ]]; then return 0; fi
    if ! kill -0 "$snapshot_job" 2>/dev/null; then
        wait "$snapshot_job" || rc=$?
    elif (( SECONDS >= snapshot_deadline )); then
        kill -KILL "$snapshot_job" 2>/dev/null || :
        rc=124
    else
        return 0
    fi
    snapshot_job=
    if [[ -s $snapshot_path ]]; then saved=yes; fi
    printf 'YOGA254_SAMPLE_END rc=%s saved=%s elapsed=%s\n' "$rc" "$saved" "$SECONDS" >>"$report"
    arm_display_probe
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
    if (( late_stage == 2 && !probe_started && SECONDS + 235 <= observer_seconds )); then
        probe_started=1
        display_test_deadline=$((SECONDS + 225))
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
            rc=0; "$probe_file" --wait 8 --hold 30 --report-base "${report%.txt}-NativePresent" || rc=$?; echo "YOGA254_NATIVE_PRESENT_EXIT rc=$rc"; 
probe_uid=
probe_pid=$(/usr/bin/pgrep -x WindowServer | /usr/bin/head -n 1) || probe_pid=
if [[ "$probe_pid" =~ ^[1-9][0-9]*$ ]]; then
    probe_uid=$(/bin/ps -p "$probe_pid" -o uid= | /usr/bin/tr -d ' ') || probe_uid=
fi
if [[ "$probe_uid" =~ ^[1-9][0-9]*$ ]]; then
    uid_dir=$(/usr/bin/mktemp -d /private/var/tmp/snap254-native.XXXXXXXX) || uid_dir=
    if [[ -n "$uid_dir" ]] && /bin/chmod 755 "$uid_dir" &&
        /usr/bin/install -m 755 "$probe_file" "$uid_dir/display-probe"; then
        printf 'YOGA254_UID_PROBE_BEGIN uid=%s pid=%s path=%s\n' "$probe_uid" "$probe_pid" "$uid_dir/display-probe"
        /usr/bin/sudo -n -u "#$probe_uid" -- "$uid_dir/display-probe" --no-swap </dev/null &
        uid_job=$!
        uid_deadline=$((SECONDS + 40))
        uid_rc=0
        while kill -0 "$uid_job" 2>/dev/null; do
            if (( SECONDS >= uid_deadline )); then
                kill -TERM "$uid_job" 2>/dev/null || :
                uid_rc=124
                break
            fi
            /bin/sleep 1
        done
        if (( uid_rc == 0 )); then wait "$uid_job" || uid_rc=$?; fi
        printf 'YOGA254_UID_PROBE_EXIT uid=%s rc=%s\n' "$probe_uid" "$uid_rc"
    else
        printf 'YOGA254_UID_PROBE_COPY_FAILED uid=%s\n' "$probe_uid"
    fi
else
    printf 'YOGA254_UID_PROBE_NO_TARGET\n'
fi
/usr/sbin/ioreg -r -c AdrenoDisplay -d 1 -l -w0 | /usr/bin/grep -m 1 AdrenoDisplayStats || :; exit "$rc"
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
	<string>org.snapintosh.yoga-serial-run254</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/sh</string>
		<string>-c</string>
		<string>case " $(/usr/sbin/sysctl -n kern.bootargs) " in *" snapdiag=254 "*) ;; *) exit 0;; esac; while :; do [ -t 0 ] || exec &lt;/dev/console &gt;/dev/console 2&gt;&amp;1; printf "YOGA_USB_%s\n" SHELL_READY; /usr/bin/script -q /dev/null /bin/zsh -f -i; /bin/sleep 2; done</string>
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