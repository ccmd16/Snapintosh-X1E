#!/usr/bin/env python3
import hashlib
import subprocess
from pathlib import Path

ROOT = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E")
out_dir = ROOT / "build/yoga-vhe-run74"
out_dir.mkdir(parents=True, exist_ok=True)
manifest_path = ROOT / "build/yoga-vhe-run71/manifest.json"
out_efi = out_dir / "snapboot-boot-yoga.efi"
if out_efi.exists():
    out_efi.unlink()

subprocess.run(
    [
        "python3",
        str(ROOT / "q1n1/tools/build-snapboot-check.py"),
        str(manifest_path),
        str(out_efi),
        "--source",
        "snapboot-boot",
        "--extra-source",
        "xhci",
        "--extra-source",
        "usb-msc-log",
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
        "SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=30",
        "--define",
        "SNAPBOOT_YOGA_QUIET_TRACE=1",
        "--define",
        "SNAPBOOT_YOGA_BATCH_TRACE=1",
        "--define",
        "SNAPBOOT_YOGA_PMU_RTC=1",
        "--define",
        "SNAPBOOT_YOGA_RTC_BUILD_EPOCH_US=1795588400000000ULL",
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
        "--define",
        "SNAPBOOT_YOGA_USB_LOG=1",
    ],
    check=True,
)

data = out_efi.read_bytes()
print(f"snapboot-boot-yoga.efi: {len(data)} bytes, SHA-256 {hashlib.sha256(data).hexdigest()}")
