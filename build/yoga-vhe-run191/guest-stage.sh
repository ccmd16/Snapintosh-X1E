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
<?xml version="1.0" encoding="UTF-8"?>
<!DOCTYPE plist PUBLIC "-//Apple//DTD PLIST 1.0//EN" "http://www.apple.com/DTDs/PropertyList-1.0.dtd">
<plist version="1.0">
<dict>
	<key>Label</key>
	<string>org.snapintosh.yoga.gui-probe.run191</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/bash</string>
		<string>-c</string>
		<string>#!/bin/bash
# Collect a bounded, boot-specific report from launchd after single-user exit.
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
umask 077

case " $(sysctl -n kern.bootargs) " in
    *" snapdiag=191 "*) ;;
    *) exit 0 ;;
esac

daemon=/System/Volumes/Data/Library/LaunchDaemons/org.snapintosh.yoga.gui-probe.run191.plist
logs=/System/Volumes/Data/Library/Logs
report=$logs/SnapintoshGUIProbe191.txt
[[ -d $logs &amp;&amp; ! -L $logs ]] || exit 1
work=$(mktemp -d "$logs/.snapdiag191.XXXXXXXX") || exit 1
cleanup() {
    rm -f "$daemon" "$work/sample" "$work/report"
    rmdir "$work"
    sync
}
trap cleanup EXIT
trap 'exit 1' HUP INT TERM
printf 'YOGA_GUI_BEGIN %s\n' "$(date -u +%FT%TZ)" &gt;"$work/report"
ln "$work/report" "$report" || exit 1
exec &gt;&gt;"$report" 2&gt;&amp;1
sysctl -n kern.boottime

probe() {
    local child timer status=0
    "$@" &lt;/dev/null &gt;"$work/sample" 2&gt;&amp;1 &amp;
    child=$!
    ( sleep 7 &amp; delay=$!
      trap 'kill "$delay" 2&gt;/dev/null; exit 0' TERM
      wait "$delay" &amp;&amp; kill -KILL "$child" 2&gt;/dev/null
    ) &amp;
    timer=$!
    wait "$child" || status=$?
    kill -TERM "$timer" 2&gt;/dev/null || :
    wait "$timer" 2&gt;/dev/null || :
    return "$status"
}

inspect_display() {
    local class status match
    for class in AdrenoX2 AdrenoDisplay; do
        probe ioreg -l -w0 -r -d 1 -c "$class"
        status=$?
        match=$(grep -E '(&lt;class Adreno(X2|Display)|"MetalPlugin(Name|ClassName)"|"AdrenoDisplayStats"|IOFBOnline|IOFBDependent)' "$work/sample" |
            cut -c 1-340 | head -10)
        printf 'YOGA_GUI_IOREG class=%s rc=%s\n' "$class" "$status"
        [[ -z $match ]] || printf '%s\n' "$match"
    done
}

inspect_windowserver() {
    local pid=$1 tool status entries
    for tool in vmmap lsof; do
        if [[ $tool == vmmap ]]; then
            probe vmmap -w "$pid"
        else
            probe lsof -nP -a -d txt -p "$pid"
        fi
        status=$?
        entries=$(grep -F 'AdrenoMetal.bundle/Contents/' "$work/sample" | cut -c 1-340 | head -8)
        printf 'YOGA_GUI_MAP pid=%s tool=%s rc=%s match=%s\n' "$pid" "$tool" "$status" "${entries:+yes}"
        if [[ -n $entries ]]; then
            printf '%s\n' "$entries"
            break
        fi
        if (( status != 0 )); then
            head -2 "$work/sample" | cut -c 1-340
        fi
    done
}

last_pid=''
for sample in 1 2 3 4 5 6 7 8 9 10 11 12; do
    login=$(pgrep -x loginwindow | paste -sd , -)
    servers=$(pgrep -x WindowServer)
    printf 'YOGA_GUI_SAMPLE %s utc=%s loginwindow=%s WindowServer=%s\n' \
        "$sample" "$(date -u +%FT%TZ)" "${login:-absent}" "$(printf '%s' "$servers" | tr '\n' ',')"
    if (( sample == 1 || sample == 6 || sample == 12 )); then
        probe launchctl print system/com.apple.WindowServer
        printf 'YOGA_GUI_LAUNCHCTL rc=%s\n' "$?"
        grep -Ei 'state =|pid =|runs =|last exit|not find|could not' "$work/sample" | cut -c 1-340 | head -8
        inspect_display
    fi
    if [[ $servers =~ ^[0-9]+$ &amp;&amp; ( $servers != "$last_pid" || $sample == 6 || $sample == 12 ) ]]; then
        inspect_windowserver "$servers"
    fi
    last_pid=$servers
    (( sample == 12 )) || sleep 5
done

probe log show --last 3m --style compact \
    --predicate 'subsystem == "org.snapintosh.adreno" OR eventMessage CONTAINS[c] "AdrenoMetal" OR (process == "WindowServer" AND (messageType == error OR messageType == fault))'
printf 'YOGA_GUI_LOG rc=%s\n' "$?"
tail -25 "$work/sample" | cut -c 1-340
printf 'YOGA_GUI_COMPLETE\n'
</string>
	</array>
	<key>RunAtLoad</key>
	<true/>
</dict>
</plist>
YOGA_GUI_PLIST
/usr/bin/plutil -lint "$stage"
/usr/sbin/chown root:wheel "$stage"
/bin/chmod 0644 "$stage"
/bin/ln "$stage" "$daemon"
/bin/sync
printf 'YOGA_GUI_STAGED\n'