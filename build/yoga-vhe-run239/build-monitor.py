#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Reproduce run238, or build the single-option bitfield monitor candidate."""
from pathlib import Path

out = Path(__file__).resolve().parent
recipe = out.parent / "yoga-vhe-run237" / "build-monitor.py"
text = recipe.read_text(encoding="utf-8-sig")
before = 'if mode == "--candidate": flags.append("-DSNAP_YOGA_CDC_LEASE_ACK=1")'
if text.count(before) != 1:
    raise ValueError("Missing run237 lease build anchor.")
text = text.replace('"yoga-vhe-run236"', '"yoga-vhe-run238"')
text = text.replace(before,
                    'flags.append("-DSNAP_YOGA_CDC_LEASE_ACK=1")\n'
                    'if mode == "--candidate": flags.append("-DSNAP_YOGA_STEP_BITFIELD=1")')
text = text.replace("PASS run236 monitor reproduced", "PASS unchanged run238 monitor reproduced")
text = text.replace("PASS run237 monitor ", "PASS run239 bitfield monitor ")
exec(compile(text, str(recipe), "exec"), {"__file__": __file__, "__name__": "__main__"})
