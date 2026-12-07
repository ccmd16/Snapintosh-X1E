#!/bin/bash
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
umask 077
report=$1
work=$(mktemp -d '/System/Volumes/Data/Library/Logs/.snapdiag@RUN@.XXXXXXXX') || exit 1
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
    if (( @RUN@ >= 198 )); then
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
if (( @RUN@ >= 197 )); then start_windowserver_log; fi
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
        if (( @RUN@ >= 197 )); then start_windowserver_log; fi
        if [[ $pid != "$last_pid" ]]; then
            attempts=0
            request_flush
        fi
        if [[ -z $map_pid && $mapped_pid != "$pid" ]] &&
            (( attempts == 0 || (attempts < 3 && SECONDS - map_started >= 50) )); then
            start_mapping "$pid"
        fi
        if (( @RUN@ >= 198 )); then start_metal_probe; fi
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
