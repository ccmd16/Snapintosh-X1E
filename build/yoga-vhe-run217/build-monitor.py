#!/usr/bin/env python3
"""Build the Yoga startup timeline against the already deployed run216 monitor."""

import argparse
import json
from pathlib import Path
import runpy
from tempfile import TemporaryDirectory


HERE = Path(__file__).resolve().parent
BUILD = HERE.parent
ROOT = BUILD.parent


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--check", choices=("fine-locks", "hardware-walk", "hardware-walk-profiled"),
                        help="compile the selected optimization in isolation")
    parser.add_argument("--run", type=int, choices=(217, 219, 220), default=217)
    args = parser.parse_args()
    helper = runpy.run_path(str(BUILD / "yoga-vhe-run204/build-monitor.py"))
    assignment = helper["assignment"]
    build = helper["build"]
    flags = assignment(BUILD / "yoga-vhe-run172/build-run172.py", "flags")
    flags += [
        "-DSNAP_ANS_ADMIN_BIDIR=1",
        "-DSNAP_ADRENO_IB_FAULT_DIAG=1",
        "-DSNAP_ADRENO_IB_FAULT_DETAIL=1",
        "-DSNAP_ADRENO_MAP_HISTORY=1",
        "-DSNAP_ADRENO_IB_REFS=1",
        "-DSNAP_ADRENO_IB_INPUT_REFS=1",
        "-DSNAP_ADRENO_IB_CHECKPOINTS=5",
    ]
    probe = ROOT / "Snapintosh/probes/run.py"
    optional = assignment(probe, "OPTIONAL")["xnuboot"]
    sources = assignment(probe, "MULTI")["xnuboot"]
    manifest = json.loads((BUILD / "yoga-vhe-run216/manifest.json").read_text())

    def compile_monitor(defines, name, scratch):
        output = scratch / name
        selected = [source for flag, source in optional if flag in defines]
        pins = build(defines, sources + selected, output, scratch)
        return output, pins

    with TemporaryDirectory(dir=HERE) as work:
        scratch = Path(work)
        if args.check:
            defines = flags + (["-DSNAP_FINE_LOCKS=1"] if args.check == "fine-locks"
                               else ["-DSNAP_USER_HW_WALK=1"])
            if args.check == "hardware-walk-profiled":
                defines.append("-DSNAP_YOGA_BOOT_TIMELINE=1")
            _, pins = compile_monitor(defines, "optimization-check.bin", scratch)
            print(f"PASS isolated {args.check} link {pins}", flush=True)
            return
        if args.run != 220:
            _, baseline = compile_monitor(flags, "baseline.bin", scratch)
            if any(manifest[key] != value for key, value in baseline.items()):
                raise SystemExit(f"run216 monitor did not reproduce: {baseline}")
            print(f"PASS reproduced run216 monitor exactly {baseline}", flush=True)
        timeline_flags = flags + ["-DSNAP_YOGA_BOOT_TIMELINE=1"]
        if args.run == 219:
            _, prior = compile_monitor(timeline_flags, "run218-control.bin", scratch)
            manifest218 = json.loads((BUILD / "yoga-vhe-run218/manifest.json").read_text())
            if any(manifest218[key] != value for key, value in prior.items()):
                raise SystemExit(f"run218 monitor did not reproduce: {prior}")
            print(f"PASS reproduced run218 monitor exactly {prior}", flush=True)
            timeline_flags.append("-DSNAP_YOGA_BOOT_EC=1")
        if args.run == 220:
            timeline_flags.append("-DSNAP_YOGA_BOOT_EC=1")
            _, prior = compile_monitor(timeline_flags, "run219-control.bin", scratch)
            manifest219 = json.loads((BUILD / "yoga-vhe-run219/manifest.json").read_text())
            if any(manifest219[key] != value for key, value in prior.items()):
                raise SystemExit(f"run219 monitor did not reproduce: {prior}")
            print(f"PASS reproduced run219 monitor exactly {prior}", flush=True)
            timeline_flags[timeline_flags.index("-DSNAP_STEP_ALU=0")] = "-DSNAP_STEP_ALU=1"
        output, pins = compile_monitor(timeline_flags, "candidate.bin", scratch)
        out = BUILD / f"yoga-vhe-run{args.run}"
        out.mkdir(exist_ok=True)
        output.replace(out / "xnuboot.bin")
        (out / "monitor-pins.json").write_text(json.dumps(pins, indent=2) + "\n")
        print(f"PASS run{args.run} timeline monitor {pins}", flush=True)


if __name__ == "__main__":
    main()
