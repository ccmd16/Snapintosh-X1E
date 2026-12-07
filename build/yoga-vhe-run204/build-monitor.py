#!/usr/bin/env python3
"""Reproduce the deployed monitor, then build it with IB fault diagnostics."""

import ast
import argparse
from concurrent.futures import ThreadPoolExecutor
import hashlib
import json
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


OUT = Path(__file__).resolve().parent
ROOT = OUT.parents[1]
SNAP = ROOT / "Snapintosh"
LLVM = Path("/usr/lib/llvm-18/bin")


def assignment(path, name):
    tree = ast.parse(path.read_text(encoding="utf-8-sig"))
    for node in tree.body:
        if isinstance(node, ast.Assign) and any(
            isinstance(target, ast.Name) and target.id == name for target in node.targets
        ):
            return ast.literal_eval(node.value)
    raise ValueError(f"Missing {name} in {path}")


def build(flags, sources, output, scratch):
    include = [SNAP / "shadow", SNAP / "compat", ROOT / "q1n1/platform/uefi"]

    def compile_source(rel):
        source = SNAP / rel
        obj = scratch / (source.stem + "-" + source.suffix[1:] + ".o")
        subprocess.run([LLVM / "clang", *flags, *(f"-I{path}" for path in include),
                        "-c", source, "-o", obj], check=True)
        return obj

    with ThreadPoolExecutor(max_workers=8) as pool:
        objects = list(pool.map(compile_source, sources))
    subprocess.run([LLVM / "ld.lld", "-T", SNAP / "probes/probe.ld", "--oformat=binary",
                    "-o", output, *objects], check=True)
    with output.open("rb") as stream:
        return {"monitor_bytes": output.stat().st_size,
                "monitor_sha256": hashlib.file_digest(stream, "sha256").hexdigest()}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--run", type=int, choices=(204, 205, 206, 207, 208, 210, 211, 212, 213, 214), default=204)
    args = parser.parse_args()
    out = OUT.parent / f"yoga-vhe-run{args.run}"
    out.mkdir(exist_ok=True)
    deployed = json.loads((OUT.parent / f"yoga-vhe-run{args.run - 1}/manifest.json").read_text())
    flags = assignment(OUT.parent / "yoga-vhe-run172/build-run172.py", "flags")
    flags += ["-DSNAP_ANS_ADMIN_BIDIR=1"]
    diagnostic = "-DSNAP_ADRENO_IB_FAULT_DIAG=1"
    if args.run >= 205:
        flags.append(diagnostic)
        diagnostic = "-DSNAP_ADRENO_IB_FAULT_DETAIL=1"
    if args.run >= 206:
        flags.append(diagnostic)
        diagnostic = "-DSNAP_ADRENO_MAP_HISTORY=1"
    if args.run >= 207:
        flags.append(diagnostic)
        diagnostic = "-DSNAP_ADRENO_IB_REFS=1"
    if args.run >= 208:
        flags.append(diagnostic)
        diagnostic = "-DSNAP_ADRENO_IB_INPUT_REFS=1"
    if args.run >= 210:
        flags.append(diagnostic)
        diagnostic = "-DSNAP_ADRENO_IB_CHECKPOINTS=1"
    probes = SNAP / "probes/run.py"
    sources = assignment(probes, "MULTI")["xnuboot"]
    sources += [src for flag, src in assignment(probes, "OPTIONAL")["xnuboot"] if flag in flags]
    with TemporaryDirectory(dir=out) as work:
        scratch = Path(work)
        output = scratch / "monitor.bin"
        baseline_flags = [*flags, f"-DSNAP_ADRENO_IB_CHECKPOINTS={args.run - 210}"] if args.run >= 211 else flags
        baseline = build(baseline_flags, sources, output, scratch)
        if any(deployed[key] != value for key, value in baseline.items()):
            raise SystemExit(f"The baseline monitor differs from run{args.run - 1}: {baseline}")
        print(f"PASS reproduced run{args.run - 1} monitor: {baseline}", flush=True)
        candidate = f"-DSNAP_ADRENO_IB_CHECKPOINTS={args.run - 209}" if args.run >= 211 else diagnostic
        pins = build([*flags, candidate], sources, output, scratch)
        output.replace(out / "xnuboot.bin")
        (out / "monitor-pins.json").write_text(json.dumps(pins, indent=2) + "\n")
        print(f"PASS built the fault diagnostic monitor: {pins}")


if __name__ == "__main__":
    main()
