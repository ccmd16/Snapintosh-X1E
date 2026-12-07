#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Compose the first-frame observer for run217 from the run201 observer."""

from pathlib import Path


GUEST_FACTS = r'''{ /usr/sbin/sysctl kern.boottime hw.memsize hw.logicalcpu 2>/dev/null || :; } | awk '
    /^kern[.]boottime: [{] sec = [0-9]+, usec = [0-9]+ [}]/ { sec = $5; sub(/,$/, "", sec); usec = $8 }
    /^hw[.]memsize: [0-9]+$/ { bytes = $2 }
    /^hw[.]logicalcpu: [0-9]+$/ { cpus = $2 }
    END {
        printf "YOGA_GUI_BOOTTIME sec=%s usec=%s\n", sec == "" ? "unavailable" : sec, usec == "" ? "unavailable" : usec
        printf "YOGA_GUI_GUEST mem_bytes=%s logicalcpus=%s\n", bytes == "" ? "unavailable" : bytes, cpus == "" ? "unavailable" : cpus
    }
' >>"$report"
'''


def instrument_first_frame(observer: str) -> str:
    fragment = Path(__file__).with_name("gui-first-frame.sh").read_text(encoding="ascii")
    before, marker, after = observer.partition("    if (( collect_display_stats )); then\n")
    if not marker or marker in after:
        raise ValueError("expected one display-sampling block in the base observer")
    _, marker, after = after.partition("\n    if (( SECONDS >= next_flush ))")
    if not marker:
        raise ValueError("expected the sync check after display sampling")
    observer = before + fragment + marker + after

    ready = "printf 'YOGA_GUI_READY pid=%s\\n' \"$$\" >>\"$report\"\n"
    replacements = {
        ready: ready + GUEST_FACTS,
        "next_display_sample=520\n": "display_targets=(380 520 590)\ndisplay_next=0\n",
        "if (( collect_compiler_cpu )); then\n    predicate+=": (
            "if (( collect_display_stats )); then\n"
            "    predicate+=' OR (process == \"WindowServer\" AND "
            "(category == \"DisplayState\" OR message CONTAINS[c] \"digital mode\"))'\n"
            "fi\n"
            "if (( collect_compiler_cpu )); then\n    predicate+="
        ),
        "printf 'YOGA_GUI_COMPLETE elapsed=%s\\n'": (
            "if (( collect_display_stats )); then\n"
            "    printf 'YOGA_GUI_DISPLAY_END started=%s expected=%s pending=%s elapsed=%s\\n' "
            "\"$display_next\" \"${#display_targets[@]}\" \"${display_probe:-none}\" \"$SECONDS\" >>\"$report\"\n"
            "fi\n"
            "printf 'YOGA_GUI_COMPLETE elapsed=%s\\n'"
        ),
    }
    for old, new in replacements.items():
        if observer.count(old) != 1:
            raise ValueError(f"expected one base observer anchor: {old!r}")
        observer = observer.replace(old, new, 1)
    return observer
