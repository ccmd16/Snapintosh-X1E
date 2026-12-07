#!/bin/bash
set -Eeuo pipefail
umask 077
export LC_ALL=C
trap 'rc=$?; printf "YOGA_GUI_STAGE_ERROR line=%s rc=%s\nYOGA_GUI_STAGE_FAILED\n" "$LINENO" "$rc" >&2' ERR

[[ "$(/usr/bin/id -u)" == 0 ]]
case " $(/usr/sbin/sysctl -n kern.bootargs) " in
    *" snapdiag=194 "*) ;;
    *) false ;;
esac
if ! /sbin/mount | /usr/bin/grep -F ' on /System/Volumes/Data ' >/dev/null; then
    /sbin/mount -P 1
    /usr/libexec/init_data_protection
    /sbin/mount -P 2
fi
(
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

require_writable_data
)
logs=/System/Volumes/Data/Library/Logs
report=$logs/SnapintoshGUIProbe194.txt
[[ ! -L /System/Volumes/Data/Library && -d "$logs" && ! -L "$logs" ]]
[[ ! -e "$report" && ! -L "$report" ]]
observer=$(/bin/cat <<'YOGA_GUI_OBSERVER'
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
YOGA_GUI_OBSERVER
)
(
    trap '' HUP
    exec /bin/bash -c "$observer" gui-observer "$report"
) </dev/null >/dev/null 2>&1 &
observer_pid=$!
for ((attempt=0; attempt < 20; ++attempt)); do
    if /usr/bin/grep -Fq "YOGA_GUI_READY pid=$observer_pid" "$report" 2>/dev/null; then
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