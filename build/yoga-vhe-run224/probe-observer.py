#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Keep the probe's own completion evidence beside the panel publication samples."""

from pathlib import Path
import runpy


def configure(observer: str, probe_sha: str) -> str:
    parent = Path(__file__).resolve().parents[1] / "yoga-vhe-run223/probe-observer.py"
    observer = runpy.run_path(str(parent))["configure"](observer, probe_sha)

    def replace(old: str, new: str) -> None:
        nonlocal observer
        if observer.count(old) != 1:
            raise ValueError(f"expected one display evidence anchor: {old!r}")
        observer = observer.replace(old, new, 1)

    replace("            printf 'YOGA_GUI_PROBE_EXIT rc=%s elapsed=%s\\n' \"$probe_rc\" \"$SECONDS\" >>\"$report\"\n",
            "            printf 'YOGA_GUI_PROBE_EXIT rc=%s elapsed=%s\\n' \"$probe_rc\" \"$SECONDS\" >>\"$report\"\n"
            r'''            probe_report=
            for probe_result in "$work"/probe-result-*.json; do
                if [[ -f $probe_result ]]; then
                    probe_report=$probe_result
                    break
                fi
            done
            if [[ -n $probe_report ]]; then
                printf 'YOGA_GUI_PROBE_RESULT_BEGIN\n' >>"$report"
                /usr/bin/head -c 4096 "$probe_report" >>"$report" || :
                printf '\nYOGA_GUI_PROBE_RESULT_END\n' >>"$report"
            else
                printf 'YOGA_GUI_PROBE_RESULT_MISSING rc=%s\n' "$probe_rc" >>"$report"
            fi
''')
    replace("                printf 'YOGA_GUI_PROBE_PHASE exec\\n'\n",
            "                printf 'YOGA_GUI_PROBE_PHASE exec elapsed=%s\\n' \"$SECONDS\"\n")
    replace("            if (( now >= target && now + 12 <= observer_seconds )); then\n"
            "                ( ulimit -f 24; exec ioreg",
            "            if (( now >= target && now + 12 <= observer_seconds )) && "
            "[[ $display_next -ne 2 || -z $probe_pid ]]; then\n"
            "                ( ulimit -f 24; exec ioreg")
    replace("LastHeight CopyTimed PublishedBytes ConsoleDisabled",
            "LastHeight CopyTimed PublishedBytes PublishedRegions SourceBytes LayerMask "
            "CursorOnlySwaps CursorImmediate ConsoleDisabled")
    return observer
