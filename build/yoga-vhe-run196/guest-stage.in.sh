#!/bin/bash
set -Eeuo pipefail
umask 077
export LC_ALL=C
trap 'rc=$?; printf "YOGA_GUI_STAGE_ERROR line=%s rc=%s\nYOGA_GUI_STAGE_FAILED\n" "$LINENO" "$rc" >&2' ERR

[[ "$(/usr/bin/id -u)" == 0 ]]
case " $(/usr/sbin/sysctl -n kern.bootargs) " in
    *" snapdiag=@RUN@ "*) ;;
    *) false ;;
esac
if ! /sbin/mount | /usr/bin/grep -F ' on /System/Volumes/Data ' >/dev/null; then
    /sbin/mount -P 1
    /usr/libexec/init_data_protection
    /sbin/mount -P 2
fi
(
trap - ERR
@VERIFY_VOLUME@
)

data=/System/Volumes/Data
logs=$data/Library/Logs
report=$logs/SnapintoshGUIProbe@RUN@.txt
[[ ! -L "$data/Library" && -d "$logs" && ! -L "$logs" ]]
[[ ! -e "$report" && ! -L "$report" ]]
stage_dir=$(/usr/bin/mktemp -d "$logs/.snapdiag@RUN@-launch.XXXXXXXX")
worker=$stage_dir/observer.sh
trap '/bin/rm -f "$worker"; /bin/rmdir "$stage_dir"' EXIT
/bin/cat >"$worker" <<'YOGA_GUI_OBSERVER'
@OBSERVER@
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
