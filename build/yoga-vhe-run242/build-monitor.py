#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build the isolated run240 monitor and reproduce the tested run239 baseline."""
from pathlib import Path

out = Path(__file__).resolve().parent
recipe = out.parent / "yoga-vhe-run237" / "build-monitor.py"
text = recipe.read_text(encoding="utf-8-sig")
anchor = 'if mode == "--candidate": flags.append("-DSNAP_YOGA_CDC_LEASE_ACK=1")'
if text.count(anchor) != 1:
    raise ValueError("Unexpected inherited monitor recipe")
text = text.replace('"yoga-vhe-run236"', '"yoga-vhe-run239"')
text = text.replace(anchor, '''
flags += ["-DSNAP_YOGA_CDC_LEASE_ACK=1", "-DSNAP_YOGA_STEP_BITFIELD=1"]
if mode == "--candidate":
    main = sources.index("probes/xnuboot.c")
    sources[main] = str(out / "generated-monitor/xnuboot.c")
    flags.append("-iquote" + str(root / "Snapintosh/probes"))
'''.strip())
text = text.replace("PASS run236 monitor reproduced", "PASS byte-identical run239 monitor")
text = text.replace("PASS run237 monitor ", "PASS run242 terminal report monitor ")
exec(compile(text, str(recipe), "exec"), {"__file__": __file__, "__name__": "__main__"})
