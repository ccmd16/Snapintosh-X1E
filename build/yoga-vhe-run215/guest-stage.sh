archive_bytes=18475981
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
compiler_cdhash=d1237ab64032690d7bb7241d2532c36f0327fc50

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
    printf 'YOGA_A7XX_VOLUME_OK %s %s
' "$data_device" "$expected_uuid"
    exit 0
fi
[[ "$1" == install ]]
shift
[[ $# -eq 1 && -f "$1" ]] || fail 'Expected the signed upgrade archive.'
require_writable_data
[[ -d "$parent" && ! -L "$parent" && ! -L "$bundle" ]]
archive_digest=$(/usr/bin/shasum -a 256 <"$1" | /usr/bin/awk '{ print $1 }')
[[ "$archive_digest" == 7a9947ca10d33ec1179bcb6e37a9a000321f824a704ec4b083bc83612e4032a1 ]] || fail 'Upgrade archive hash mismatch.'

old_hash=b6a8ad052c83d1909c9de72cc55f9edc4ff611d3
new_hash=5d2070eef48690771db7b75c882fc2087ac5f1c2
old_compiler_hash=$compiler_cdhash
new_compiler_hash=f009a76d3938d00b88a30efe1444a3dee2fbcf03
backup_dir=$parent/.yoga-a7xx-run215-backup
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

phase=observer

data=/System/Volumes/Data
logs=$data/Library/Logs
report=$logs/SnapintoshGUIProbe215.txt
[[ ! -L "$data/Library" && -d "$logs" && ! -L "$logs" ]]
[[ ! -e "$report" && ! -L "$report" ]]
stage_dir=$(/usr/bin/mktemp -d "$logs/.snapdiag215-launch.XXXXXXXX")
worker=$stage_dir/observer.sh
trap '/bin/rm -f "$worker"; /bin/rmdir "$stage_dir"' EXIT
/bin/cat >"$worker" <<'YOGA_GUI_OBSERVER'
#!/bin/bash
YOGA_OBSERVER_SECONDS=640
YOGA_COMPILER_CPU=1
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
umask 077

report=$1
stream=${report%.txt}-WindowServer.txt
work=$(/usr/bin/mktemp -d "${report%.txt}.XXXXXXXX")
logger=
probe=
cpu_probe=
flusher=
observer_seconds=${YOGA_OBSERVER_SECONDS:-520}
collect_compiler_cpu=${YOGA_COMPILER_CPU:-0}
cleanup() {
    for child in "$logger" "$probe" "$cpu_probe" "$flusher"; do
        if [[ -n $child ]]; then kill -TERM "$child" 2>/dev/null || :; fi
    done
    /bin/rm -f "$work/launchctl" "$work/cpu"
    /bin/rmdir "$work"
}
trap cleanup EXIT
trap 'exit 1' INT TERM
(
    set -o noclobber
    printf 'YOGA_GUI_BEGIN %s\n' "$(date -u +%FT%TZ)" >"$report"
    printf 'YOGA_GUI_STREAM_BEGIN observer=%s at=%s\n' "$$" "$(date -u +%FT%TZ)" >"$stream"
)

predicate='(process == "WindowServer" AND (message CONTAINS[c] "Metal" OR message CONTAINS[c] "GPU" OR message CONTAINS[c] "renderer" OR message CONTAINS[c] "assert" OR message CONTAINS[c] "abort" OR message CONTAINS[c] "error" OR message CONTAINS[c] "failed" OR message CONTAINS[c] "exception")) OR subsystem == "org.snapintosh.adreno" OR ((process == "launchd" OR process == "ReportCrash" OR process == "ReportCrashService") AND message CONTAINS[c] "WindowServer")'
if (( collect_compiler_cpu )); then
    predicate+=' OR ((process BEGINSWITH "MTLCompilerService") AND (message CONTAINS[c] "error" OR message CONTAINS[c] "failed" OR message CONTAINS[c] "compil"))'
fi
attempt=0
next_checkpoint=300
next_cpu_sample=430
next_flush=0
printf 'YOGA_GUI_READY pid=%s\n' "$$" >>"$report"
while (( SECONDS < observer_seconds )); do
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
                        if (name == "WindowServer" || name ~ /^MTLCompilerService([_.].*)?$/) {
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
            next_cpu_sample=$((SECONDS + 65))
        fi
    fi

    if (( SECONDS >= next_flush )) && { [[ -z $flusher ]] || ! kill -0 "$flusher" 2>/dev/null; }; then
        /bin/sync </dev/null >/dev/null 2>&1 &
        flusher=$!
        next_flush=$((SECONDS + 30))
    fi
    /bin/sleep 8
done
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