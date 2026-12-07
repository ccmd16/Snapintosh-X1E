late_stage=0
late_due=575
late_reason=deadline
saw_compositor=0
stream_fragment=
snapshot_pid=
snapshot_job=
snapshot_kind=spindump
snapshot_path=${report%.txt}-WindowServer.spindump.txt
snapshot_status=${report%.txt}-WindowServer.snapshot-status.txt
sample_path=${report%.txt}-WindowServer.live-sample.txt
exec 9<"$stream"

arm_post_capture_probes() {
    late_stage=2
    next_checkpoint=$((SECONDS + 18))
    next_cpu_sample=$((SECONDS + 105))
    display_targets=("$((SECONDS + 18))" "$((SECONDS + 115))")
    net_targets=("$((SECONDS + 130))")
    next_flush=$SECONDS
}

start_wait_profile() {
    snapshot_pid=$(/usr/bin/pgrep -x WindowServer) || snapshot_pid=
    if [[ ! "$snapshot_pid" =~ ^[1-9][0-9]*$ ]]; then
        printf 'YOGA235_SPINDUMP_NO_TARGET elapsed=%s\n' "$SECONDS" >>"$report"
        arm_post_capture_probes
        return 0
    fi

    printf 'YOGA235_SPINDUMP_BEGIN pid=%s elapsed=%s\n' "$snapshot_pid" "$SECONDS" >>"$report"
    (
        ulimit -f 16384
        /bin/ps -p "$snapshot_pid" -o pid=,lstart= || :
        exec /usr/sbin/spindump "$snapshot_pid" 2 25 -onlyTarget -noIPC -noBinary -file "$snapshot_path"
    ) </dev/null >>"$snapshot_status" 2>&1 &
    snapshot_job=$!
    snapshot_deadline=$((SECONDS + 180))
}

start_wait_sample() {
    snapshot_kind=sample
    printf 'YOGA235_SAMPLE_BEGIN pid=%s elapsed=%s\n' "$snapshot_pid" "$SECONDS" >>"$report"
    (
        ulimit -f 8192
        exec /usr/bin/sample "$snapshot_pid" 2 5 -file "$sample_path"
    ) </dev/null >>"$snapshot_status" 2>&1 &
    snapshot_job=$!
    snapshot_deadline=$((SECONDS + 150))
}

late_diagnostic_tick() {
    local line= rc=0 saved=no
    if (( late_stage == 0 )); then
        if (( !saw_compositor )); then
            while IFS= read -r -u 9 line; do
                line=$stream_fragment$line
                stream_fragment=
                case "$line" in
                    *'WindowServer['*']'*'Metal compositor activated.'*)
                        saw_compositor=1
                        printf 'YOGA235_METAL_SEEN elapsed=%s %s\n' "$SECONDS" "$line" >>"$report"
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
            printf 'YOGA235_DIAGNOSTICS_BEGIN elapsed=%s trigger=%s\n' "$SECONDS" "$late_reason" >>"$report"
            start_wait_profile
        fi
    fi

    if [[ -z $snapshot_job ]]; then return 0; fi
    if ! kill -0 "$snapshot_job" 2>/dev/null; then
        wait "$snapshot_job" || rc=$?
    elif (( SECONDS >= snapshot_deadline )); then
        kill -KILL "$snapshot_job" 2>/dev/null || :
        rc=124
    else
        return 0
    fi
    snapshot_job=

    if [[ $snapshot_kind == spindump ]]; then
        if [[ -s $snapshot_path ]]; then saved=yes; fi
        printf 'YOGA235_SPINDUMP_END rc=%s saved=%s elapsed=%s\n' "$rc" "$saved" "$SECONDS" >>"$report"
        arm_post_capture_probes
        if (( rc != 0 )) || [[ $saved == no ]]; then
            start_wait_sample
        fi
    else
        if [[ -s $sample_path ]]; then saved=yes; fi
        printf 'YOGA235_SAMPLE_END rc=%s saved=%s elapsed=%s\n' "$rc" "$saved" "$SECONDS" >>"$report"
    fi
}
