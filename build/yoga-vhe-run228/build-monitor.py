#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Reproduce the deployed monitor and build with coarse service profiling."""

import json
from pathlib import Path
import runpy
from tempfile import TemporaryDirectory

OUT = Path(__file__).resolve().parent
BUILD = OUT.parent
ROOT = BUILD.parent


def main():
    helper = runpy.run_path(str(BUILD / "yoga-vhe-run204/build-monitor.py"))
    assignment, build = helper["assignment"], helper["build"]
    flags = assignment(BUILD / "yoga-vhe-run172/build-run172.py", "flags")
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
    probes = ROOT / "Snapintosh/probes/run.py"
    sources = assignment(probes, "MULTI")["xnuboot"]
    sources += [source for flag, source in assignment(probes, "OPTIONAL")["xnuboot"] if flag in flags]
    flags += ["-DSNAP_YOGA_STEP_REARM_WRITES=1"]
    previous = json.loads((BUILD / "yoga-vhe-run227/manifest.json").read_text())
    with TemporaryDirectory(dir=OUT) as work:
        scratch = Path(work)
        baseline = build(flags, sources, scratch / "baseline.bin", scratch)
        if baseline != {key: previous[key] for key in baseline}:
            raise SystemExit(f"Deployed run227 monitor did not reproduce: {baseline}")
        print(f"PASS reproduced deployed run227 monitor {baseline}", flush=True)
        candidate = scratch / "candidate.bin"
        flags[flags.index("-DSNAP_SERVICE_DETAIL=1")] = "-DSNAP_SERVICE_DETAIL=0"
        pins = build(flags, sources, candidate, scratch)
        if pins == baseline:
            raise SystemExit("The profiling option did not reach the linked monitor")
        candidate.replace(OUT / "xnuboot.bin")
        (OUT / "monitor-pins.json").write_text(json.dumps(pins, indent=2) + "\n")
        print(f"PASS run228 monitor linked with coarse service profiling {pins}", flush=True)


if __name__ == "__main__":
    main()
