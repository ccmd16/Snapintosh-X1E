#!/usr/bin/env python3
import hashlib
import json
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E")
sys.path.insert(0, str(ROOT / "Snapintosh/probes"))
import run  # noqa: E402

out_dir = ROOT / "build/yoga-vhe-run88"
out_dir.mkdir(parents=True, exist_ok=True)

flags = [
    *run.FLAGS,
    "-DSNAP_NO_FIXED_FB_MARKERS=1",
    "-DSNAP_YOGA_TRACE=1",
    "-DSNAP_YOGA_VHE_HOLD=1",
    "-DSNAP_YOGA_PC_SAMPLES=1",
    "-DSNAP_YOGA_MAP_PROFILE=1",
    "-DSNAP_YOGA_MAP_TIMING=1",
    "-DSNAP_GUEST_CPU_COUNT=12",
    "-DSNAP_FAIR_TOKEN=1",
]
mon_path = out_dir / "xnuboot.bin"
with TemporaryDirectory(prefix="xnuboot-run88-") as tmp:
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
    subprocess.run(
        [run.LLD, "-T", str(run.ROOT / "probes/probe.ld"), "--oformat=binary", "-o", str(mon_path), *objs],
        check=True,
    )
mon_bytes = mon_path.read_bytes()
mon_sha = hashlib.sha256(mon_bytes).hexdigest()
print(f"xnuboot.bin (run88, 12-core): {len(mon_bytes)} bytes, SHA-256 {mon_sha}", flush=True)

# Reuse run87 guest_image.bin (unchanged!)
base_manifest = json.loads((ROOT / "build/yoga-vhe-run87/manifest.json").read_text())
manifest = dict(base_manifest, monitor_bytes=len(mon_bytes), monitor_sha256=mon_sha)
manifest_path = out_dir / "manifest.json"
manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")

out_efi = out_dir / "snapboot-boot-yoga.efi"
if out_efi.exists():
    out_efi.unlink()

subprocess.run(
    [
        "python3",
        str(ROOT / "q1n1/tools/build-snapboot-check.py"),
        str(manifest_path),
        str(out_efi),
        "--source", "snapboot-boot",
        "--extra-source", "xhci",
        "--extra-source", "usb-msc-log",
        "--clang", "/usr/lib/llvm-18/bin/clang",
        "--lld-link", "/usr/lib/llvm-18/bin/lld-link",
        "--define", "SNAPBOOT_EL2_PT_MODE=4",
        "--define", "SNAPBOOT_YOGA_BOOT_TRIAL=1",
        "--define", "SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=30",
        "--define", "SNAPBOOT_YOGA_RESET_SECONDS=3",
        "--define", "SNAPBOOT_YOGA_QUIET_TRACE=1",
        "--define", "SNAPBOOT_YOGA_BATCH_TRACE=1",
        "--define", "SNAPBOOT_YOGA_PMU_RTC=1",
        "--define", "SNAPBOOT_YOGA_RTC_BUILD_EPOCH_US=1795600000000000ULL",
        "--define", "SNAPBOOT_YOGA_PROGRESS_DIAG=1",
        "--define", "SNAPBOOT_YOGA_NO_PROGRESS=1",
        "--define", "SNAPBOOT_YOGA_PANEL_CONSOLE=0",
        "--define", "SNAPBOOT_YOGA_APFS_LOG_FILTER=0",
        "--define", "SNAPBOOT_YOGA_SMP=1",
        "--define", "SNAPBOOT_YOGA_SMP_CPUS=12",
        "--define", "SNAPBOOT_YOGA_USB_LOG=1",
    ],
    check=True,
)
efi_bytes = out_efi.read_bytes()
print(f"snapboot-boot-yoga.efi (run88): {len(efi_bytes)} bytes, SHA-256 {hashlib.sha256(efi_bytes).hexdigest()}", flush=True)
