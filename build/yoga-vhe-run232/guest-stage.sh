#!/bin/bash
set -Eeuo pipefail
umask 077
export LC_ALL=C
trap 'rc=$?; printf "YOGA_GUI_STAGE_ERROR line=%s rc=%s\nYOGA_GUI_STAGE_FAILED\n" "$LINENO" "$rc" >&2' ERR

[[ "$(/usr/bin/id -u)" == 0 ]]
case " $(/usr/sbin/sysctl -n kern.bootargs) " in
    *" snapdiag=232 "*) ;;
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
plugin_cdhash=5d2070eef48690771db7b75c882fc2087ac5f1c2
compiler_cdhash=f009a76d3938d00b88a30efe1444a3dee2fbcf03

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
verify_installed
printf 'YOGA_A7XX_ALREADY_INSTALLED\n'
)

data=/System/Volumes/Data
logs=$data/Library/Logs
boot_stamp=$(/usr/sbin/sysctl -n kern.boottime)
[[ "$boot_stamp" =~ sec[[:space:]]*=[[:space:]]*([0-9]+),[[:space:]]*usec[[:space:]]*=[[:space:]]*([0-9]+) ]] || fail "Missing guest boot timestamp."
report=$logs/SnapintoshGUIProbe232-${BASH_REMATCH[1]}-${BASH_REMATCH[2]}.txt
[[ ! -L "$data/Library" && -d "$logs" && ! -L "$logs" ]]
[[ ! -e "$report" && ! -L "$report" ]]
stage_dir=$(/usr/bin/mktemp -d "$logs/.snapdiag232-launch.XXXXXXXX")
worker=$stage_dir/observer.sh
trap '/bin/rm -f "$worker"; /bin/rmdir "$stage_dir"' EXIT
/bin/cat >"$worker" <<'YOGA_GUI_OBSERVER'
#!/bin/bash
YOGA_OBSERVER_SECONDS=620
YOGA_COMPILER_CPU=1
YOGA_DISPLAY_STATS=1
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
umask 077

report=$1
stream=${report%.txt}-WindowServer.txt
work=$(/usr/bin/mktemp -d "${report%.txt}.XXXXXXXX")
logger=
probe=
cpu_probe=
display_probe=
flusher=
facts_pid=
net_pid=
net_next=0
net_targets=(70 410)
serial_job=
serial_started=0
observer_seconds=${YOGA_OBSERVER_SECONDS:-520}
collect_compiler_cpu=${YOGA_COMPILER_CPU:-0}
collect_display_stats=${YOGA_DISPLAY_STATS:-0}
cleanup() {
    for child in "$logger" "$probe" "$net_pid" "$cpu_probe" "$display_probe" "$flusher" "$facts_pid" "$serial_job"; do
        if [[ -n $child ]]; then kill -TERM "$child" 2>/dev/null || :; fi
    done
    /bin/rm -f "$work/launchctl" "$work/cpu" "$work/display" "$work/facts"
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
surface_started=0
start_surface_checks() {
    (
        trap '' HUP
        umask 077
        surface_work=$(/usr/bin/mktemp -d "${report%.txt}.surface.XXXXXXXX")
        trap '/bin/rm -f "$surface_work/probe.js"; /bin/rmdir "$surface_work"' EXIT
        /bin/cat >"$surface_work/probe.js" <<'YOGA_SURFACE_JS'
// SPDX-License-Identifier: MIT
// macOS JXA probe for allocating one IOSurface without using Metal or submitting a swap.
function run(args) {
    var cases = {
        small: {width: 64, height: 64},
        panel: {width: 2880, height: 1800},
        "panel-stride": {width: 2880, height: 1800, stride: 11776}
    };
    var name = args[0];
    if (args.length !== 1 || !Object.prototype.hasOwnProperty.call(cases, name)) {
        throw new Error("Use one case: small, panel, or panel-stride.");
    }
    var geometry = cases[name];

    console.log("YOGA_IOSURFACE_BRIDGE_BEGIN case=" + name);
    ObjC.import("Foundation");
    ObjC.import("IOSurface");
    var properties = $.NSMutableDictionary.alloc.init;
    function setNumber(key, value) {
        if (typeof key === "undefined") {
            throw new Error("An IOSurface property key is unavailable in the Objective-C bridge.");
        }
        properties.setObjectForKey($.NSNumber.numberWithUnsignedInt(value), key);
    }
    setNumber($.kIOSurfaceWidth, geometry.width);
    setNumber($.kIOSurfaceHeight, geometry.height);
    setNumber($.kIOSurfaceBytesPerElement, 4);
    setNumber($.kIOSurfacePixelFormat, 0x42475241);
    if (geometry.stride !== undefined) {
        setNumber($.kIOSurfaceBytesPerRow, geometry.stride);
    }

    console.log("YOGA_IOSURFACE_ALLOC_BEGIN case=" + name + " size=" + geometry.width + "x" + geometry.height);
    var start = Date.now();
    var surface = $.IOSurface.alloc.initWithProperties(properties);
    console.log("YOGA_IOSURFACE_ALLOC_RETURN case=" + name + " ms=" + (Date.now() - start));

    var width = Number(surface && surface.width);
    var height = Number(surface && surface.height);
    var stride = Number(surface && surface.bytesPerRow);
    if (width !== geometry.width || height !== geometry.height ||
        !isFinite(stride) || stride < width * 4 ||
        (geometry.stride !== undefined && stride !== geometry.stride)) {
        throw new Error("IOSurface returned " + width + "x" + height + " stride=" + stride + " for " + name + ".");
    }
    console.log("YOGA_IOSURFACE_OK case=" + name + " stride=" + stride +
        " bytes=" + Number(surface.allocationSize));
}
YOGA_SURFACE_JS
        run_surface_job() {
            local label=$1 budget=$2 child deadline rc=0
            shift 2
            printf 'YOGA_IOSURFACE_JOB_BEGIN case=%s elapsed=%s\n' "$label" "$SECONDS"
            "$@" &
            child=$!
            deadline=$((SECONDS + budget))
            while kill -0 "$child" 2>/dev/null; do
                if (( SECONDS >= deadline )); then
                    printf 'YOGA_IOSURFACE_JOB_TIMEOUT case=%s elapsed=%s\n' "$label" "$SECONDS"
                    kill -TERM "$child" 2>/dev/null || :
                    /bin/sleep 2
                    kill -KILL "$child" 2>/dev/null || :
                    return 0
                fi
                /bin/sleep 2
            done
            wait "$child" || rc=$?
            printf 'YOGA_IOSURFACE_JOB_EXIT case=%s rc=%s elapsed=%s\n' "$label" "$rc" "$SECONDS"
        }
        for mode in small panel panel-stride; do
            run_surface_job "$mode" 75 /usr/bin/osascript -l JavaScript "$surface_work/probe.js" "$mode"
        done
        ws=$(/usr/bin/pgrep -x WindowServer | /usr/bin/head -n 1)
        if [[ "$ws" =~ ^[0-9]+$ && -x /usr/sbin/spindump ]]; then
            run_surface_job spindump 120 /usr/sbin/spindump "$ws" 2 10 -file "${report%.txt}-WindowServer.spindump"
        fi
        printf 'YOGA_IOSURFACE_COMPLETE elapsed=%s\n' "$SECONDS"
        /bin/sync
    ) </dev/null >"${report%.txt}-IOSurface.txt" 2>&1 &
}
while (( SECONDS < observer_seconds )); do
    if (( !surface_started && SECONDS >= 415 )); then
        surface_started=1
        start_surface_checks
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
	<string>org.snapintosh.yoga-serial-run232</string>
	<key>ProgramArguments</key>
	<array>
		<string>/bin/sh</string>
		<string>-c</string>
		<string>case " $(/usr/sbin/sysctl -n kern.bootargs) " in *" snapdiag=232 "*) ;; *) exit 0;; esac; while :; do [ -t 0 ] || exec &lt;/dev/console &gt;/dev/console 2&gt;&amp;1; printf "YOGA_USB_%s\n" SHELL_READY; /usr/bin/script -q /dev/null /bin/zsh -f -i; /bin/sleep 2; done</string>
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
        if [[ -z $cpu_probe ]] && (( SECONDS >= next_cpu_sample )); then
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
        if [[ -z $display_probe ]] && (( display_next < ${#display_targets[@]} )); then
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
    if [[ -z $net_pid ]] && (( net_next < ${#net_targets[@]} )); then
        if (( SECONDS >= net_targets[net_next] && SECONDS + 40 <= observer_seconds )); then
            ( ulimit -f 16; exec /sbin/ifconfig -a ) </dev/null >"$work/interfaces" 2>&1 &
            net_pid=$!
            net_deadline=$((SECONDS + 32))
            ((++net_next))
        fi
    fi

    if (( SECONDS >= next_flush )) && { [[ -z $flusher ]] || ! kill -0 "$flusher" 2>/dev/null; }; then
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