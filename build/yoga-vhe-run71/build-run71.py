#!/usr/bin/env python3
import hashlib
import json
import os
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E")
sys.path.insert(0, str(ROOT / "Snapintosh/probes"))
import run  # noqa: E402

out_dir = ROOT / "build/yoga-vhe-run71"
out_dir.mkdir(parents=True, exist_ok=True)
base_manifest = json.loads((ROOT / "build/yoga-vhe-run69/manifest.json").read_text())

flags = [
    *run.FLAGS,
    "-DSNAP_NO_FIXED_FB_MARKERS=1",
    "-DSNAP_YOGA_TRACE=1",
    "-DSNAP_YOGA_VHE_HOLD=1",
    "-DSNAP_YOGA_PC_SAMPLES=1",
    "-DSNAP_YOGA_MAP_PROFILE=1",
    "-DSNAP_YOGA_MAP_TIMING=1",
]

with TemporaryDirectory(prefix="xnuboot-run71-") as tmp:
    scratch = Path(tmp)
    objs = []
    for rel in run.MULTI["xnuboot"] + run.optional_sources("xnuboot", flags):
        src = run.ROOT / rel
        obj = scratch / f"{src.stem}-{src.suffix[1:]}.o"
        subprocess.run(
            [
                str(run.LLVM / "clang"),
                *flags,
                f"-I{run.ROOT / 'shadow'}",
                f"-I{ROOT / 'q1n1/platform/uefi'}",
                "-c",
                str(src),
                "-o",
                str(obj),
            ],
            check=True,
        )
        objs.append(str(obj))

    target = out_dir / "xnuboot.bin"
    h = hashlib.sha256()
    size = 0
    with target.open("wb") as f:
        with subprocess.Popen(
            [
                run.LLD,
                "-T",
                str(run.ROOT / "probes/probe.ld"),
                "--oformat=binary",
                "-o",
                "-",
                *objs,
            ],
            stdout=subprocess.PIPE,
        ) as p:
            while chunk := p.stdout.read(65536):
                size += len(chunk)
                h.update(chunk)
                f.write(chunk)
            rc = p.wait()
            if rc:
                raise subprocess.CalledProcessError(rc, "lld")

    sha = h.hexdigest()
    print(f"xnuboot.bin: {size} bytes, SHA-256 {sha}", flush=True)
    m = dict(base_manifest, monitor_bytes=size, monitor_sha256=sha)
    manifest_path = out_dir / "manifest.json"
    manifest_path.write_text(json.dumps(m, indent=2) + "\n")

subprocess.run(
    [
        "python3",
        str(ROOT / "q1n1/tools/build-snapboot-check.py"),
        str(manifest_path),
        str(out_dir / "snapboot-boot-yoga.efi"),
        "--source",
        "snapboot-boot",
        "--allow-ramdisk",
        "--clang",
        "/usr/lib/llvm-18/bin/clang",
        "--lld-link",
        "/usr/lib/llvm-18/bin/lld-link",
        "--define",
        "SNAPBOOT_EL2_PT_MODE=4",
        "--define",
        "SNAPBOOT_YOGA_BOOT_TRIAL=1",
        "--define",
        "SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=180",
        "--define",
        "SNAPBOOT_YOGA_QUIET_TRACE=1",
        "--define",
        "SNAPBOOT_YOGA_BATCH_TRACE=1",
        "--define",
        "SNAPBOOT_YOGA_PMU_RTC=1",
        "--define",
        "SNAPBOOT_YOGA_RTC_BUILD_EPOCH_US=1795569000000000ULL",
        "--define",
        "SNAPBOOT_YOGA_PROGRESS_DIAG=1",
        "--define",
        "SNAPBOOT_YOGA_NO_PROGRESS=1",
        "--define",
        "SNAPBOOT_YOGA_PANEL_CONSOLE=0",
        "--define",
        "SNAPBOOT_YOGA_APFS_LOG_FILTER=0",
        "--define",
        "SNAPBOOT_YOGA_SMP=1",
    ],
    check=True,
)
