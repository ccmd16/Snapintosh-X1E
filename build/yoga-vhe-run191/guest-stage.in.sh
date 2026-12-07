#!/bin/bash
set -Eeuo pipefail
umask 077
export LC_ALL=C
trap 'rc=$?; printf "YOGA_GUI_STAGE_ERROR line=%s rc=%s\nYOGA_GUI_STAGE_FAILED\n" "$LINENO" "$rc" >&2' ERR

[[ "$(/usr/bin/id -u)" == 0 ]]
case " $(/usr/sbin/sysctl -n kern.bootargs) " in
    *" snapdiag=191 "*) ;;
    *) false ;;
esac
if ! /sbin/mount | /usr/bin/grep -F ' on /System/Volumes/Data ' >/dev/null; then
    /sbin/mount -P 1
    /usr/libexec/init_data_protection
    /sbin/mount -P 2
fi

(
@VERIFY_VOLUME@
)

data=/System/Volumes/Data
directory=$data/Library/LaunchDaemons
logs=$data/Library/Logs
[[ ! -L "$data/Library" && -d "$directory" && ! -L "$directory" && -d "$logs" && ! -L "$logs" ]]
daemon=$directory/org.snapintosh.yoga.gui-probe.run191.plist
report=$logs/SnapintoshGUIProbe191.txt
[[ ! -e "$daemon" && ! -L "$daemon" && ! -e "$report" && ! -L "$report" ]]

stage=$(/usr/bin/mktemp "$directory/.snapdiag191.XXXXXXXX")
trap '/bin/rm -f "$stage"' EXIT
/bin/cat >"$stage" <<'YOGA_GUI_PLIST'
@PLIST@
YOGA_GUI_PLIST
/usr/bin/plutil -lint "$stage"
/usr/sbin/chown root:wheel "$stage"
/bin/chmod 0644 "$stage"
/bin/ln "$stage" "$daemon"
/bin/sync
printf 'YOGA_GUI_STAGED\n'
