    if [[ -n $probe_prepare_pid ]]; then
        if ! kill -0 "$probe_prepare_pid" 2>/dev/null; then
            probe_prepare_rc=0
            wait "$probe_prepare_pid" || probe_prepare_rc=$?
        elif (( SECONDS >= probe_prepare_deadline )); then
            kill -KILL "$probe_prepare_pid" 2>/dev/null || :
            wait "$probe_prepare_pid" 2>/dev/null || :
            probe_prepare_rc=124
        fi
        if [[ $probe_prepare_rc != running ]]; then
            probe_prepare_pid=
            printf 'YOGA_GUI_PROBE_PREPARE_EXIT rc=%s elapsed=%s\n' "$probe_prepare_rc" "$SECONDS" >>"$report"
            /usr/bin/grep -E '^YOGA_GUI_PROBE_(PHASE |REJECT |VERIFY_)' "$work/probe-prepare-log" >>"$report" || :
        fi
    fi
    if (( !probe_prepare_started && SECONDS >= 390 && SECONDS + 115 <= observer_seconds )); then
        probe_prepare_started=1
        probe_prepare_rc=running
        probe_prepare_deadline=$((SECONDS + 105))
        printf 'YOGA_GUI_PROBE_PREPARE_START elapsed=%s\n' "$SECONDS" >>"$report"
        (
            ulimit -f 320
            set -o pipefail
            probe_file=$work/probe-file
@TRANSPORT@
            verify_start=$SECONDS
            verify_deadline=$((SECONDS + 65))
            /usr/bin/codesign --verify --strict "$probe_file" 2>"$work/probe-verify-error" &
            verify_pid=$!
            verify_ps=
            trap 'if [[ -n $verify_ps ]]; then kill -KILL "$verify_ps" 2>/dev/null || :; fi
                  if [[ -n $verify_pid ]]; then kill -KILL "$verify_pid" 2>/dev/null || :; fi' EXIT
            trap 'exit 124' TERM
            printf 'YOGA_GUI_PROBE_VERIFY_BEGIN pid=%s elapsed=%s\n' "$verify_pid" "$SECONDS"
            while kill -0 "$verify_pid" 2>/dev/null && (( SECONDS < verify_deadline )); do
                /bin/sleep 1
            done
            if kill -0 "$verify_pid" 2>/dev/null; then
                printf 'YOGA_GUI_PROBE_VERIFY_TIMEOUT pid=%s duration=%s state=running\n' "$verify_pid" "$((SECONDS - verify_start))"
                /bin/ps -p "$verify_pid" -o pid=,ppid=,state=,etime=,comm= >"$work/probe-verify-ps" 2>/dev/null &
                verify_ps=$!
                for verify_sample in 1 2; do
                    if ! kill -0 "$verify_ps" 2>/dev/null; then break; fi
                    /bin/sleep 1
                done
                if kill -0 "$verify_ps" 2>/dev/null; then kill -KILL "$verify_ps" 2>/dev/null || :; fi
                wait "$verify_ps" 2>/dev/null || :
                verify_ps=
                while IFS= read -r verify_line; do
                    printf 'YOGA_GUI_PROBE_VERIFY_PROCESS %.240s\n' "$verify_line"
                done <"$work/probe-verify-ps"
                kill -KILL "$verify_pid" 2>/dev/null || :
                wait "$verify_pid" 2>/dev/null || :
                verify_pid=
                exit 124
            fi
            verify_rc=0
            wait "$verify_pid" || verify_rc=$?
            verify_pid=
            printf 'YOGA_GUI_PROBE_VERIFY_EXIT rc=%s duration=%s elapsed=%s\n' "$verify_rc" "$((SECONDS - verify_start))" "$SECONDS"
            /usr/bin/head -n 8 "$work/probe-verify-error" | while IFS= read -r verify_line; do
                printf 'YOGA_GUI_PROBE_VERIFY_DETAIL %.240s\n' "$verify_line"
            done
            if (( verify_rc != 0 )); then
                printf 'YOGA_GUI_PROBE_REJECT signature\n'
                exit "$verify_rc"
            fi
        ) </dev/null >"$work/probe-prepare-log" 2>&1 &
        probe_prepare_pid=$!
    fi

    if [[ -n $probe_pid ]]; then
        if ! kill -0 "$probe_pid" 2>/dev/null; then
            probe_rc=0
            wait "$probe_pid" || probe_rc=$?
        elif (( SECONDS >= display_test_deadline )); then
            kill -KILL "$probe_pid" 2>/dev/null || :
            wait "$probe_pid" 2>/dev/null || :
            probe_rc=124
        fi
        if [[ $probe_rc != running ]]; then
            probe_pid=
            printf 'YOGA_GUI_PROBE_EXIT rc=%s elapsed=%s\n' "$probe_rc" "$SECONDS" >>"$report"
            /usr/bin/grep -E '^(ADRENO-VERDICT display status=|YOGA_GUI_PROBE_(REJECT |PHASE )|SnapintoshDisplayProbe:)' "$work/probe-log" >>"$report" || :
        fi
    fi
    if (( !probe_started && SECONDS >= 520 && SECONDS + 55 <= observer_seconds )) && [[ -z $probe_prepare_pid ]]; then
        probe_started=1
        if [[ $probe_prepare_rc != 0 ]]; then
            printf 'YOGA_GUI_PROBE_SKIPPED prepare_rc=%s elapsed=%s\n' "$probe_prepare_rc" "$SECONDS" >>"$report"
        else
            probe_rc=running
            display_test_deadline=$((SECONDS + 45))
            printf 'YOGA_GUI_PROBE_START elapsed=%s\n' "$SECONDS" >>"$report"
            (
                ulimit -f 320
                probe_file=$work/probe-file
                got=$(/usr/bin/shasum -a 256 "$probe_file")
                if [[ ${got%% *} != @SHA@ ]]; then
                    printf 'YOGA_GUI_PROBE_REJECT post_verify_digest\n'; exit 1
                fi
                printf 'YOGA_GUI_PROBE_PHASE exec\n'
@LAUNCH@
            ) </dev/null >"$work/probe-log" 2>&1 &
            probe_pid=$!
        fi
    fi
