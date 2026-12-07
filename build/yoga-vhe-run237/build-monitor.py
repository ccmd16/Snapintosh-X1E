#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build the run233 monitor with the established run232 build flags."""
from hashlib import file_digest
from pathlib import Path
import json
import runpy
import sys
from tempfile import TemporaryDirectory

out = Path(__file__).resolve().parent
build_dir = out.parent
baseline = build_dir / "yoga-vhe-run236"
root = build_dir.parent
# The full-console recipe defines the flag order used for the last tested
# monitor. Redirect its output and replace only its reproducibility check.
helper = runpy.run_path(str(build_dir / "yoga-vhe-run204/build-monitor.py"))
assignment, build_monitor = helper["assignment"], helper["build"]
flags = assignment(build_dir / "yoga-vhe-run172/build-run172.py", "flags")
flags += [
    "-DSNAP_ANS_ADMIN_BIDIR=1",
    "-DSNAP_ADRENO_IB_FAULT_DIAG=1",
    "-DSNAP_ADRENO_IB_FAULT_DETAIL=1",
    "-DSNAP_ADRENO_MAP_HISTORY=1",
    "-DSNAP_ADRENO_IB_REFS=1",
    "-DSNAP_ADRENO_IB_INPUT_REFS=1",
    "-DSNAP_ADRENO_IB_CHECKPOINTS=5",
    "-DSNAP_YOGA_BOOT_TIMELINE=1",
    "-DSNAP_YOGA_BOOT_EC=1",
]
flags[flags.index("-DSNAP_STEP_ALU=0")] = "-DSNAP_STEP_ALU=1"
probes = root / "Snapintosh/probes/run.py"
sources = list(assignment(probes, "MULTI")["xnuboot"])
sources.extend(source for flag, source in assignment(probes, "OPTIONAL")["xnuboot"] if flag in flags)
flags += ["-DSNAP_YOGA_STEP_REARM_WRITES=1", "-DSNAP_YOGA_CDC_FAST_POLL=1"]
flags[flags.index("-DSNAP_SERVICE_DETAIL=1")] = "-DSNAP_SERVICE_DETAIL=0"
flags.append("-DSNAP_YOGA_FULL_CONSOLE=1")

baseline_pins = json.loads((baseline / "monitor-pins.json").read_text())
with (baseline / "xnuboot.bin").open("rb") as stream:
    assert file_digest(stream, "sha256").hexdigest() == baseline_pins["monitor_sha256"]
mode, = sys.argv[1:]
flags.append("-DSNAP_YOGA_CDC_LEASE_SECONDS=300")
if mode == "--candidate": flags.append("-DSNAP_YOGA_CDC_LEASE_ACK=1")
with TemporaryDirectory(dir=out) as work:
    scratch = Path(work)
    image = scratch / "xnuboot.bin"
    pins = build_monitor(flags, sources, image, scratch)
    if mode == "--check-baseline":
        assert pins == baseline_pins, (pins, baseline_pins)
        print(f"PASS run236 monitor reproduced {pins}", flush=True)
    elif mode == "--candidate":
        assert pins != baseline_pins
        image.replace(out / image.name)
        (out / "monitor-pins.json").write_text(json.dumps(pins, indent=2) + "\n")
        print(f"PASS run237 monitor {pins}", flush=True)
    else:
        raise SystemExit(f"Unknown mode: {mode}")
