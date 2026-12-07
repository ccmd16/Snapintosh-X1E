#!/bin/bash
set -Eeuo pipefail
umask 077
export LC_ALL=C
trap 'rc=$?; printf "YOGA_GUI_STAGE_ERROR line=%s rc=%s\nYOGA_GUI_STAGE_FAILED\n" "$LINENO" "$rc" >&2' ERR

[[ "$(/usr/bin/id -u)" == 0 ]]
case " $(/usr/sbin/sysctl -n kern.bootargs) " in
    *" snapdiag=198 "*) ;;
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
logs=$data/Library/Logs
report=$logs/SnapintoshGUIProbe198.txt
[[ ! -L "$data/Library" && -d "$logs" && ! -L "$logs" ]]
[[ ! -e "$report" && ! -L "$report" ]]
stage_dir=$(/usr/bin/mktemp -d "$logs/.snapdiag198-launch.XXXXXXXX")
worker=$stage_dir/observer.sh
trap '/bin/rm -f "$worker"; /bin/rmdir "$stage_dir"' EXIT
/bin/cat >"$worker" <<'YOGA_GUI_OBSERVER'
#!/bin/bash
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
umask 077
report=$1
work=$(mktemp -d '/System/Volumes/Data/Library/Logs/.snapdiag198.XXXXXXXX') || exit 1
job_pid=''
map_pid=''
registry_pid=''
flush_pid=''
stream_pid=''
stream_attempts=0
stream_file=${report%.txt}-WindowServer.txt
metal_pid=''
metal_started=0
metal_file=${report%.txt}-Metal.txt
cleanup() {
    local child
    for child in "$job_pid" "$map_pid" "$registry_pid" "$stream_pid" "$metal_pid"; do
        [[ -z $child ]] || kill -TERM "$child" 2>/dev/null || :
    done
    rm -f "$work/job" "$work/map" "$work/registry" "$work/report"
    rmdir "$work"
}
trap cleanup EXIT
trap 'printf "YOGA_GUI_SIGNAL elapsed=%s\n" "$SECONDS"; exit 1' INT TERM
printf 'YOGA_GUI_BEGIN %s\n' "$(date -u +%FT%TZ)" >"$work/report"
ln "$work/report" "$report" || exit 1
exec >>"$report" 2>&1
printf 'YOGA_GUI_READY pid=%s\n' "$$"

request_flush() {
    if [[ -z $flush_pid ]] || ! kill -0 "$flush_pid" 2>/dev/null; then
        /bin/sync </dev/null >/dev/null 2>&1 &
        flush_pid=$!
    fi
}

start_windowserver_log() {
    (( stream_attempts < 2 )) || return 0
    if [[ -n $stream_pid ]] && kill -0 "$stream_pid" 2>/dev/null; then return 0; fi
    if (( stream_attempts == 0 )); then
        if ! ( set -o noclobber
               printf 'YOGA_GUI_STREAM_BEGIN observer=%s at=%s\n' "$$" "$(date -u +%FT%TZ)" >"$stream_file"
        ); then
            printf 'YOGA_GUI_STREAM_SKIPPED elapsed=%s\n' "$SECONDS"
            stream_attempts=2
            return 1
        fi
    fi
    ((++stream_attempts))
    local predicate
    if (( 198 >= 198 )); then
        predicate='(process == "WindowServer" AND (message CONTAINS[c] "Metal" OR message CONTAINS[c] "GPU" OR message CONTAINS[c] "renderer" OR message CONTAINS[c] "assert" OR message CONTAINS[c] "abort" OR message CONTAINS[c] "error" OR message CONTAINS[c] "failed" OR message CONTAINS[c] "exception")) OR subsystem == "org.snapintosh.adreno" OR ((process == "launchd" OR process == "ReportCrash" OR process == "ReportCrashService") AND message CONTAINS[c] "WindowServer")'
    else
        predicate='process == "WindowServer" OR subsystem == "org.snapintosh.adreno" OR ((process == "launchd" OR process == "ReportCrash") AND message CONTAINS[c] "WindowServer")'
    fi
    ( ulimit -f 60; exec log stream --style compact --predicate "$predicate" ) \
        </dev/null >>"$stream_file" 2>&1 &
    stream_pid=$!
    printf 'YOGA_GUI_STREAM_START pid=%s attempt=%s elapsed=%s\n' "$stream_pid" "$stream_attempts" "$SECONDS"
}

start_metal_probe() {
    (( !metal_started )) || return 0
    metal_started=1
    ( set -o noclobber
      printf 'YOGA_METAL_PROBE_BEGIN observer=%s at=%s\n' "$$" "$(date -u +%FT%TZ)" >"$metal_file"
    ) || return 1
    ( ulimit -f 16; exec osascript -l JavaScript - ) >>"$metal_file" 2>&1 <<'YOGA_METAL_JS' &
ObjC.import('Foundation');
ObjC.import('Metal');

function errorInfo(ref) {
    var error = ref[0];
    if (!error || error.isNil()) return null;
    return {
        domain: ObjC.unwrap(error.domain),
        code: Number(error.code),
        description: ObjC.unwrap(error.localizedDescription),
        reason: ObjC.unwrap(error.localizedFailureReason) || ''
    };
}

function run() {
    var bundle = $.NSBundle.bundleWithPath('/Library/GPUBundles/AdrenoMetal.bundle');
    if (!bundle || bundle.isNil()) return 'YOGA_METAL_BUNDLE_NOT_FOUND';

    var preflightError = Ref();
    var preflight = Boolean(bundle.preflightAndReturnError(preflightError));
    console.log('YOGA_METAL_PREFLIGHT ' + JSON.stringify({
        ok: preflight, error: preflight ? null : errorInfo(preflightError)
    }));

    var device = $.MTLCreateSystemDefaultDevice();
    console.log('YOGA_METAL_DEFAULT ' + JSON.stringify({
        name: device && !device.isNil() ? ObjC.unwrap(device.name) : null
    }));

    var loadError = Ref();
    var loaded = Boolean(bundle.loadAndReturnError(loadError));
    return 'YOGA_METAL_LOAD ' + JSON.stringify({
        ok: loaded, error: loaded ? null : errorInfo(loadError)
    });
}
YOGA_METAL_JS
    metal_pid=$!
    printf 'YOGA_METAL_PROBE_START pid=%s elapsed=%s\n' "$metal_pid" "$SECONDS"
}

sample_job() {
    local end status=0
    rm -f "$work/job"
    launchctl print system/com.apple.WindowServer </dev/null >"$work/job" 2>&1 &
    job_pid=$!
    end=$((SECONDS + 8))
    while kill -0 "$job_pid" 2>/dev/null; do
        if (( SECONDS >= end )); then
            kill -KILL "$job_pid" 2>/dev/null || :
            status=124
            break
        fi
        sleep 1
    done
    if (( status == 0 )); then wait "$job_pid" || status=$?; fi
    job_pid=''
    printf 'YOGA_GUI_LAUNCHCTL rc=%s elapsed=%s\n' "$status" "$SECONDS"
    return "$status"
}

start_mapping() {
    target_pid=$1
    map_started=$SECONDS
    ((++attempts))
    ( ulimit -f 2048; exec lsof -nP -a -d txt -p "$target_pid" -Fn ) \
        </dev/null >"$work/map" 2>&1 &
    map_pid=$!
    printf 'YOGA_GUI_MAP_START pid=%s elapsed=%s\n' "$target_pid" "$SECONDS"
}

collect_mapping() {
    local status=0 line match=no
    [[ -n $map_pid ]] || return 0
    if kill -0 "$map_pid" 2>/dev/null; then
        (( SECONDS - map_started >= 120 )) || return 0
        kill -KILL "$map_pid" 2>/dev/null || :
        status=124
    else
        wait "$map_pid" || status=$?
    fi
    map_pid=''
    while IFS= read -r line; do
        if [[ $line == n*/AdrenoMetal.bundle/Contents/* ]]; then
            match=yes
            mapped_pid=$target_pid
            printf 'YOGA_GUI_MAP_PATH %s\n' "${line:1:300}"
            break
        fi
    done <"$work/map"
    printf 'YOGA_GUI_MAP pid=%s rc=%s match=%s elapsed=%s\n' \
        "$target_pid" "$status" "$match" "$SECONDS"
    rm -f "$work/map"
    request_flush
}

collect_registry() {
    [[ -n $registry_pid ]] || return 0
    if kill -0 "$registry_pid" 2>/dev/null; then return 0; fi
    local status=0
    wait "$registry_pid" || status=$?
    registry_pid=''
    printf 'YOGA_GUI_IOREG rc=%s elapsed=%s\n' "$status" "$SECONDS"
    grep -m 8 -E '(<class Adreno(AcceleratorX2|Display)|"MetalPlugin(Name|ClassName)"|"AdrenoDisplayStats"|IOFBOnline)' \
        "$work/registry" | cut -c 1-300
}

last_pid=''
mapped_pid=''
marker_pid=''
map_started=-120
attempts=0
request_flush
if (( 198 >= 197 )); then start_windowserver_log; fi
for ((sample=1; sample<=40; ++sample)); do
    printf 'YOGA_GUI_TICK sample=%s elapsed=%s\n' "$sample" "$SECONDS"
    collect_mapping
    collect_registry
    pid=''
    state=''
    if sample_job; then
        while IFS= read -r line; do
            case "$line" in
                $'\tstate = '*) state="${line#*= }" ;;
                $'\tpid = '*) pid="${line#*= }" ;;
                $'\tprogram = '*|$'\truns = '*|$'\tlast exit code = '*|$'\tlast terminating signal = '*) ;;
                *) continue ;;
            esac
            printf '%s\n' "${line:0:300}"
        done <"$work/job"
    fi
    if [[ $state == running && $pid =~ ^[0-9]+$ ]]; then
        if (( 198 >= 197 )); then start_windowserver_log; fi
        if [[ $pid != "$last_pid" ]]; then
            attempts=0
            request_flush
        fi
        if [[ -z $map_pid && $mapped_pid != "$pid" ]] &&
            (( attempts == 0 || (attempts < 3 && SECONDS - map_started >= 50) )); then
            start_mapping "$pid"
        fi
        if (( 198 >= 198 )); then start_metal_probe; fi
        marker=/private/var/tmp/adreno-WindowServer-$pid.log
        if [[ $marker_pid != "$pid" && -f $marker && ! -L $marker ]]; then
            IFS= read -r first <"$marker"
            printf 'YOGA_GUI_ADRENO_LOG pid=%s first=%s\n' "$pid" "${first:0:250}"
            marker_pid=$pid
            request_flush
        fi
        if [[ -z $registry_pid ]] && [[ $pid != "$last_pid" || $((sample % 6)) == 0 ]]; then
            ( ulimit -f 2048; exec ioreg -l -w0 -r -d 2 -c AdrenoAcceleratorX2 ) \
                </dev/null >"$work/registry" 2>&1 &
            registry_pid=$!
        fi
        last_pid=$pid
    fi
    if [[ -n $metal_pid ]] && ! kill -0 "$metal_pid" 2>/dev/null; then
        status=0
        wait "$metal_pid" || status=$?
        metal_pid=''
        printf 'YOGA_METAL_PROBE_END rc=%s elapsed=%s\n' "$status" "$SECONDS"
        request_flush
    fi
    (( sample % 3 == 0 )) && request_flush
    (( sample == 40 )) || sleep 8
done
collect_mapping
collect_registry
printf 'YOGA_GUI_COMPLETE elapsed=%s\n' "$SECONDS"
request_flush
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