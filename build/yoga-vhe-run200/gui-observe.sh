#!/bin/bash
set -eu
export PATH=/usr/bin:/bin:/usr/sbin:/sbin LC_ALL=C
umask 077

report=$1
stream=${report%.txt}-WindowServer.txt
(
    set -o noclobber
    printf 'YOGA_GUI_BEGIN %s\n' "$(date -u +%FT%TZ)" >"$report"
    printf 'YOGA_GUI_STREAM_BEGIN observer=%s at=%s\n' "$$" "$(date -u +%FT%TZ)" >"$stream"
)

predicate='(process == "WindowServer" AND (message CONTAINS[c] "Metal" OR message CONTAINS[c] "GPU" OR message CONTAINS[c] "renderer" OR message CONTAINS[c] "assert" OR message CONTAINS[c] "abort" OR message CONTAINS[c] "error" OR message CONTAINS[c] "failed" OR message CONTAINS[c] "exception")) OR subsystem == "org.snapintosh.adreno" OR ((process == "launchd" OR process == "ReportCrash" OR process == "ReportCrashService") AND message CONTAINS[c] "WindowServer")'
logger=
trap '[[ -z "$logger" ]] || kill -TERM "$logger" 2>/dev/null || :' EXIT
trap 'exit 1' INT TERM
for ((attempt=1; attempt<=2; ++attempt)); do
    ( ulimit -f 60; exec log stream --style compact --predicate "$predicate" ) </dev/null >>"$stream" 2>&1 &
    logger=$!
    printf 'YOGA_GUI_STREAM_START pid=%s attempt=%s\n' "$logger" "$attempt" >>"$report"
    if (( attempt == 1 )); then printf 'YOGA_GUI_READY pid=%s\n' "$$" >>"$report"; fi
    while kill -0 "$logger" 2>/dev/null; do
        /bin/sync
        /bin/sleep 45
    done
    rc=0
    wait "$logger" || rc=$?
    logger=
    printf 'YOGA_GUI_STREAM_EXIT rc=%s elapsed=%s\n' "$rc" "$SECONDS" >>"$report"
    if (( rc == 0 || SECONDS >= 60 )); then break; fi
done
/bin/sync
