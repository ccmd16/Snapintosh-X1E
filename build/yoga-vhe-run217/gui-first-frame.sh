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
                        service == 1 && /"(AdrenoScanoutRowBytes|DisplayWidth|DisplayHeight|DPTimingModeId|IOFBOnline)"[[:space:]]*=/ {
                            mode = mode " " $0
                        }
                        END {
                            printf "YOGA_GUI_PANEL sample=%s service=%s count=%d", sample, service ? "present" : "missing", service
                            if (service) {
                                printf " active=%s mapped=%s stats=%s", active, mapped ? "yes" : "unreported", stats ? "published" : "unpublished"
                                printf " attrs=%s colors=%s timings=%s", attrs ? "yes" : "unreported", colors ? "yes" : "unreported", timings ? "yes" : "unreported"
                                emit("AdrenoScanoutRowBytes DisplayWidth DisplayHeight DPTimingModeId IOFBOnline", mode)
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
            if (( now >= target && now + 12 <= observer_seconds )); then
                ( ulimit -f 24; exec ioreg -p IOService -r -c AdrenoDisplay -d 1 -l -w 0 ) </dev/null >"$work/display" 2>&1 &
                display_probe=$!
                display_deadline=$((now + 12))
                ((++display_next))
                printf 'YOGA_GUI_DISPLAY_BEGIN sample=%s target=%s elapsed=%s\n' "$display_next" "$target" "$now" >>"$report"
            fi
        fi
    fi
