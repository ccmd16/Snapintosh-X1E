archive_bytes=18466209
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

case "$1" in
    check-volume)
        [[ $# -eq 1 ]] || fail "Usage: $0 check-volume"
        require_writable_data
        printf 'YOGA_A7XX_VOLUME_OK %s %s\n' "$data_device" "$expected_uuid"
        ;;
    verify)
        [[ $# -eq 1 ]] || fail "Usage: $0 verify"
        verify_installed
        ;;
    install)
        [[ $# -eq 2 && -f "$2" ]] || fail "Usage: $0 install <archive>"
        require_writable_data
        digest=$(/usr/bin/shasum -a 256 < "$2" | /usr/bin/awk '{ print $1 }')
        [[ "$digest" == "$archive_sha" ]] || fail 'Archive SHA-256 differs from the checked A7xx package.'
        if [[ -e "$bundle" || -L "$bundle" ]]; then
            verify_installed
            exit 0
        fi
        /usr/bin/install -d -o root -g wheel -m 755 "$parent"
        stage=$(/usr/bin/mktemp -d "$parent/.adreno-install.XXXXXXXX")
        cleanup() {
            [[ "$stage" == "$parent"/.adreno-install.* ]] && /bin/rm -rf -- "$stage"
        }
        trap cleanup EXIT
        /usr/bin/tar -xf "$2" -C "$stage" AdrenoMetal.bundle
        candidate=$stage/AdrenoMetal.bundle
        /usr/sbin/chown -R root:wheel "$candidate"
        [[ "$(/usr/bin/stat -f '%u:%g' "$candidate")" == 0:0 ]] || fail 'Unexpected staged bundle ownership.'
        check_signature "$candidate" "$plugin_cdhash"
        check_signature "$candidate/Contents/Frameworks/libAdrenoCompiler.dylib" "$compiler_cdhash"
        /bin/mv -n "$candidate" "$parent/"
        [[ ! -e "$candidate" ]] || fail 'Another bundle appeared during installation; installation stopped.'
        verify_installed
        /bin/sync
        printf 'INSTALLED %s\n' "$bundle"
        ;;
    runtime)
        [[ $# -eq 1 ]] || fail "Usage: $0 runtime"
        [[ $EUID -eq 0 ]] || fail 'WindowServer process inspection needs an administrator shell.'
        verify_installed
        pid=$(/usr/bin/pgrep -x WindowServer) || fail 'WindowServer is not running.'
        [[ "$pid" =~ ^[0-9]+$ ]] || fail 'Expected a single WindowServer process.'
        mappings=$(/usr/bin/vmmap -w "$pid") || fail "Could not inspect WindowServer PID $pid."
        if ! printf '%s\n' "$mappings" | /usr/bin/grep -F 'AdrenoMetal.bundle/Contents/'; then
            printf 'NO_PLUGIN_MAPPING WindowServer PID %s\n' "$pid"
            exit 3
        fi
        printf 'PLUGIN_MAPPED WindowServer PID %s\n' "$pid"
        ;;
    *)
        fail "Usage: $0 check-volume | verify | install <archive> | runtime"
        ;;
esac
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