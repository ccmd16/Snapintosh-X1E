late_stage=0
late_due=575
late_reason=deadline
saw_compositor=0
stream_fragment=
raw_job=
text_job=
snapshot_path=${report%.txt}-WindowServer.stackshot
snapshot_status=${report%.txt}-WindowServer.snapshot-status.txt
exec 9<"$stream"

start_raw_snapshot() {
    (
        current_pids=$(/usr/bin/pgrep -x WindowServer) || current_pids=
        if [[ ! "$current_pids" =~ ^[1-9][0-9]*$ ]]; then
            printf 'YOGA234_STACKSHOT_NO_TARGET\n'
            exit 1
        fi
        printf '%s\n' "$current_pids" >"$work/snapshot-pid"
        /bin/cat >"$work/windowserver-stackshot.js" <<'YOGA234_STACKSHOT_JS'
@STACKSHOT_JS@
YOGA234_STACKSHOT_JS
        exec /usr/bin/osascript -l JavaScript "$work/windowserver-stackshot.js" "$current_pids" "$snapshot_path"
    ) </dev/null >>"$snapshot_status" 2>&1 &
    raw_job=$!
    raw_deadline=$((SECONDS + 105))
}

arm_post_capture_probes() {
    late_stage=2
    next_checkpoint=$((SECONDS + 18))
    next_cpu_sample=$((SECONDS + 105))
    display_targets=("$((SECONDS + 18))" "$((SECONDS + 115))")
    net_targets=("$((SECONDS + 130))")
    next_flush=$SECONDS
    local pid=
    if [[ -r "$work/snapshot-pid" ]]; then IFS= read -r pid <"$work/snapshot-pid" || :; fi
    if [[ "$pid" =~ ^[1-9][0-9]*$ ]]; then
        ( ulimit -f 2048
          exec /usr/sbin/spindump "$pid" 2 25 -onlyTarget -noBinary -file "${report%.txt}-WindowServer.spindump.txt"
        ) </dev/null >>"$snapshot_status" 2>&1 &
        text_job=$!
        text_deadline=$((SECONDS + 210))
        printf 'YOGA234_SPINDUMP_BEGIN pid=%s elapsed=%s\n' "$pid" "$SECONDS" >>"$report"
    fi
}

late_diagnostic_tick() {
    local line= rc=0
    if (( late_stage == 0 )); then
        if (( !saw_compositor )); then
            while IFS= read -r -u 9 line; do
                line=$stream_fragment$line
                stream_fragment=
                case "$line" in
                    *'WindowServer['*']'*'Metal compositor activated.'*)
                        saw_compositor=1
                        printf 'YOGA234_METAL_SEEN elapsed=%s %s\n' "$SECONDS" "$line" >>"$report"
                        if (( SECONDS + 45 < late_due )); then
                            late_due=$((SECONDS + 45))
                            late_reason=metal-settled
                        else
                            late_reason=deadline-after-metal
                        fi
                        break
                        ;;
                esac
            done
            if (( !saw_compositor )); then stream_fragment=$stream_fragment$line; fi
        fi
        if (( SECONDS >= late_due )); then
            late_stage=1
            printf 'YOGA234_DIAGNOSTICS_BEGIN elapsed=%s trigger=%s\n' "$SECONDS" "$late_reason" >>"$report"
            start_raw_snapshot
        fi
    fi

    if [[ -n $raw_job ]]; then
        if ! kill -0 "$raw_job" 2>/dev/null; then
            rc=0
            wait "$raw_job" || rc=$?
            raw_job=
            if [[ -s $snapshot_path ]]; then
                printf 'YOGA234_RAW_RESULT rc=%s saved=yes elapsed=%s\n' "$rc" "$SECONDS" >>"$report"
            else
                printf 'YOGA234_RAW_RESULT rc=%s saved=no elapsed=%s\n' "$rc" "$SECONDS" >>"$report"
            fi
            arm_post_capture_probes
        elif (( SECONDS >= raw_deadline )); then
            kill -KILL "$raw_job" 2>/dev/null || :
            raw_job=
            printf 'YOGA234_RAW_RESULT rc=124 elapsed=%s\n' "$SECONDS" >>"$report"
            arm_post_capture_probes
        fi
    fi

    if [[ -n $text_job ]]; then
        if ! kill -0 "$text_job" 2>/dev/null; then
            rc=0
            wait "$text_job" || rc=$?
            text_job=
            printf 'YOGA234_SPINDUMP_END rc=%s elapsed=%s\n' "$rc" "$SECONDS" >>"$report"
        elif (( SECONDS >= text_deadline )); then
            kill -KILL "$text_job" 2>/dev/null || :
            text_job=
            printf 'YOGA234_SPINDUMP_END rc=124 elapsed=%s\n' "$SECONDS" >>"$report"
        fi
    fi
}
