#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Give strict verification its own budget and carry its verified result to launch."""

from pathlib import Path
import runpy

PREPARE_AT = 330
PREPARE_BUDGET = 165
MIN_PREPARE_BUDGET = 120
LAUNCH_BUDGET = 55


def configure(observer: str, probe_sha: str) -> str:
    parent = Path(__file__).resolve().parents[1] / "yoga-vhe-run224/probe-observer.py"
    observer = runpy.run_path(str(parent))["configure"](observer, probe_sha)

    def replace(old: str, new: str) -> None:
        nonlocal observer
        if observer.count(old) != 1:
            raise ValueError(f"expected one run225 preparation anchor: {old!r}")
        observer = observer.replace(old, new, 1)

    replace("SECONDS >= 390 && SECONDS + 115 <= observer_seconds",
            f"SECONDS >= {PREPARE_AT} && SECONDS + {MIN_PREPARE_BUDGET + LAUNCH_BUDGET} <= observer_seconds")
    replace("probe_prepare_deadline=$((SECONDS + 105))",
            f"""probe_prepare_deadline=$((SECONDS + {PREPARE_BUDGET}))
      if (( probe_prepare_deadline > observer_seconds - {LAUNCH_BUDGET} )); then
        probe_prepare_deadline=$((observer_seconds - {LAUNCH_BUDGET}))
      fi""")
    replace("printf 'YOGA_GUI_PROBE_PREPARE_START elapsed=%s\\n' \"$SECONDS\"",
            "printf 'YOGA_GUI_PROBE_PREPARE_START elapsed=%s deadline=%s\\n' "
            "\"$SECONDS\" \"$probe_prepare_deadline\"")
    replace('            verify_pid=\n            printf \'YOGA_GUI_PROBE_VERIFY_EXIT',
            '            verify_pid=\n'
            '            if (( verify_rc == 0 )); then : >"$work/probe-verified"; fi\n'
            '            printf \'YOGA_GUI_PROBE_VERIFY_EXIT')
    replace('        if [[ $probe_prepare_rc != running ]]; then\n            probe_prepare_pid=\n',
            '        if [[ $probe_prepare_rc != running ]]; then\n'
            '            probe_prepare_pid=\n'
            '            if [[ $probe_prepare_rc != 0 && -f $work/probe-verified ]]; then\n'
            '                printf \'YOGA_GUI_PROBE_VERIFIED_RECOVERED worker_rc=%s elapsed=%s\\n\' '
            '"$probe_prepare_rc" "$SECONDS" >>"$report"\n'
            '                probe_prepare_rc=0\n'
            '            fi\n')
    replace('        if [[ $probe_prepare_rc != 0 ]]; then',
            '        if [[ $probe_prepare_rc != 0 || ! -f $work/probe-verified ]]; then')
    replace('"$work/probe-verify-ps" "$work"/probe-result-*.json',
            '"$work/probe-verify-ps" "$work/probe-verified" "$work"/probe-result-*.json')
    return observer
