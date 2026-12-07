#!/bin/sh
# SPDX-License-Identifier: MIT
# Observe the system-launched GUI from the live CDC shell.
set -eu
export LC_ALL=C

mark() {
    printf 'YOGA_NATIVE_GUI %s %s\n' "$(date -u +%Y-%m-%dT%H:%M:%SZ)" "$*"
}

processes() {
    ps -axo pid=,ppid=,uid=,comm= | awk '
        /\/Language Chooser$|\/Setup Assistant$|\/mbsystemadministration$|\/WindowServer$|\/loginwindow$|\/analyticsd$|\/kernelmanagerd$/ {
            sub(/^[[:space:]]*/, ""); print
        }'
}

network_state() {
    printf '%s\n' 'show Plugin:InterfaceNamer' 'quit' | scutil | awk '
        /\*QUIET&NAMED\*/ { quiet = 1 }
        /\*TIMEOUT&NAMED\*/ { timeout = 1 }
        /\*COMPLETE\*/ { complete = 1 }
        END {
            if (quiet) print "quiet";
            else if (timeout) print "timeout";
            else if (complete) print "previous_interfaces_named";
            else print "pending";
        }'
}

busy_services() {
    for name in spi2 mtp-transport CoreAnalyticsHub; do
        entry=$(ioreg -p IOService -r -n "$name" -d 1 -w0 | awk '/<class .*id / { print; exit }')
        mark "service=$name ${entry:-absent}"
    done
}

visible_windows() {
    osascript -l JavaScript -e '
        ObjC.import("CoreGraphics");
        const info = $.CGWindowListCopyWindowInfo(1, 0);
        if (!info) throw Error("CGWindowList returned no result");
        const windows = ObjC.deepUnwrap(ObjC.castRefToObject(info));
        if (!Array.isArray(windows)) throw Error("CGWindowList result is unavailable");
        const apps = /^(Language Chooser|Setup Assistant|loginwindow|WindowServer|Finder)$/;
        JSON.stringify(windows.filter(w => apps.test(w.kCGWindowOwnerName)).map(w => ({
            pid:w.kCGWindowOwnerPID, owner:w.kCGWindowOwnerName, id:w.kCGWindowNumber,
            layer:w.kCGWindowLayer, alpha:w.kCGWindowAlpha, bounds:w.kCGWindowBounds
        })));'
}

# Keep the work bounded and report only changes between snapshots.
polls=${1:-30}
case "$polls" in ''|*[!0-9]*) exit 64 ;; esac
[ "$polls" -ge 1 ] && [ "$polls" -le 30 ] || exit 64
mark "begin boot=$(sysctl -n kern.boottime)"
busy_services
last_network=''
last_processes=''
for index in $(jot "$polls"); do
    network=$(network_state)
    if [ "$network" != "$last_network" ]; then
        mark "InterfaceNamer=$network"
        last_network=$network
    fi
    observed=$(processes)
    if [ "$observed" != "$last_processes" ]; then
        mark 'processes'
        printf '%s\n' "$observed"
        last_processes=$observed
    fi
    case "$network" in
        quiet|timeout) break ;;
    esac
    [ "$index" -eq "$polls" ] || sleep 10
done
busy_services
if windows=$(visible_windows); then
    mark "onscreen=$windows"
else
    mark 'onscreen=unavailable'
fi
mark 'end'
