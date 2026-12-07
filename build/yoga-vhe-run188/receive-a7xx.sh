#!/bin/bash
# SPDX-License-Identifier: MIT
set -Eeuo pipefail
umask 077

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
info=$(/usr/sbin/diskutil info -plist "$data")
plist_value() { printf '%s' "$info" | /usr/bin/plutil -extract "$1" raw -o - -; }
test "$(plist_value VolumeUUID)" = B216175B-3BD5-40B6-94CD-268A7E01556E
test "$(plist_value WritableVolume)" = true
test "$(plist_value GlobalPermissionsEnabled)" = true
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
/bin/bash -s -- install "$archive" <<'YOGA_INSTALLER'
@INSTALLER@
YOGA_INSTALLER
printf 'YOGA_A7XX_INSTALLED\n'