#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Watch native presentation and report interfaces without configuring the guest."""

WATCHDOG = 680
OBSERVER_SECONDS = 620
NETWORK_SAMPLES = (70, 410)
DISPLAY_SAMPLES = (350, 520)
USB_ROLE_SECONDS = 180


def configure(observer: str) -> str:
    def replace(old: str, new: str) -> None:
        nonlocal observer
        if observer.count(old) != 1:
            raise ValueError(f"expected one run227 observer anchor: {old!r}")
        observer = observer.replace(old, new, 1)

    replace("next_flush=0", "next_flush=60")
    replace("next_flush=$((SECONDS + 30))", "next_flush=$((SECONDS + 60))")
    replace("display_targets=(380 520 590)", f"display_targets=({' '.join(map(str, DISPLAY_SAMPLES))})")
    replace("now + 12 <= observer_seconds", "now + 45 <= observer_seconds")
    replace("display_deadline=$((now + 12))", "display_deadline=$((now + 32))")
    replace('name == "WindowServer" || name ~', 'name == "WindowServer" || name == "loginwindow" || name ~')
    replace('\nfacts_pid=\n', f'\nfacts_pid=\nnet_pid=\nnet_next=0\nnet_targets=({" ".join(map(str, NETWORK_SAMPLES))})\n')
    replace('for child in "$logger" "$probe" "$cpu_probe"', 'for child in "$logger" "$probe" "$net_pid" "$cpu_probe"')
    replace('    /bin/rm -f "$work/console.plist"', '    /bin/rm -f "$work/console.plist" "$work/interfaces"')
    replace('printf \'YOGA_GUI_READY pid=%s\\n\' "$$" >>"$report"\n',
            'printf \'YOGA_GUI_READY pid=%s\\n\' "$$" >>"$report"\n'
            'printf \'YOGA_GUI_NATIVE_ONLY synthetic_present=disabled\\n\' >>"$report"\n')
    network = r'''    if [[ -n $net_pid ]]; then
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

'''
    replace("    if (( SECONDS >= next_flush ))", network + "    if (( SECONDS >= next_flush ))")
    return observer
