#!/usr/bin/env python3
import hashlib
import json
import struct
import subprocess
import sys
from pathlib import Path
from tempfile import TemporaryDirectory

ROOT = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E")
sys.path.insert(0, str(ROOT / "Snapintosh/probes"))
import monitor_work  # noqa: E402
import run  # noqa: E402
import xnuboot as xb  # noqa: E402

out_dir = ROOT / "build/yoga-vhe-run75"
out_dir.mkdir(parents=True, exist_ok=True)

# 1. Build 12-core EL2 monitor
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
if not mon_path.exists():
    with TemporaryDirectory(prefix="xnuboot-run75-") as tmp:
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
print(f"xnuboot.bin (12-core): {len(mon_bytes)} bytes, SHA-256 {mon_sha}", flush=True)

# 2. Build j614sap-26A428 kernel-only guest_image.bin
REGION_BASE = 0x880000000
REGION_SIZE = 32212254720
GUEST_SIZE = 3221225472
COUNTER_HZ = 19200000
WORK_ALIGN = 1 << 16
REPORT_BYTES = WORK_ALIGN
HEADER = struct.Struct("<8sII10Q")
CHUNK = struct.Struct("<QQ")

xb.configure_guest("j614sap-26A428", ROOT / "Snapintosh/downloads/j614sap")
xb.HOST_TIMEBASE_HZ = COUNTER_HZ
xb.FRAMEBUFFER = None
xb.place(REGION_BASE, REGION_SIZE, GUEST_SIZE)
guest_end = xb.BOOTSTRAP_PA + xb.BOOTSTRAP_SPAN
work_pa = (guest_end + WORK_ALIGN - 1) & -WORK_ALIGN
report_pa = work_pa + monitor_work.WORK_SIZE

built = xb.build(xb.DEFAULT_KERNELCACHE)
built.update(watchdog=30, let_panic=True)
tables = built["tables"]

staged = dict(built["chunks"])
staged.update(tables.chunks())
staged[xb.PARAMS_PA] = xb.params_blob(built)
chunks = []
for pa, data in sorted(staged.items()):
    if not data or pa < REGION_BASE or pa + len(data) > guest_end:
        raise ValueError(f"guest chunk outside owned memory at {pa:#x}")
    if chunks and pa < chunks[-1][0] + len(chunks[-1][1]):
        base, prev = chunks[-1]
        sec = bytearray(prev)
        off = pa - base
        sec[off : off + len(data)] = data
        chunks[-1] = (base, sec)
    else:
        chunks.append((pa, data))

entry_pa = tables.walk(built["entry"])
header = HEADER.pack(
    b"SNAPBOOT", 1, 0, len(chunks), built["entry"], 0,
    built["x1"], built["x2"], xb.PARAMS_PA, work_pa,
    monitor_work.WORK_SIZE, report_pa, tables.root,
)

img_path = out_dir / "guest_image.bin"
h = hashlib.sha256()
with img_path.open("wb") as f:
    f.write(header)
    h.update(header)
    for pa, data in chunks:
        e = CHUNK.pack(pa, len(data))
        f.write(e)
        f.write(data)
        h.update(e)
        h.update(data)
img_size = img_path.stat().st_size
img_sha = h.hexdigest()
print(f"guest_image.bin (j614sap): {img_size} bytes, SHA-256 {img_sha}", flush=True)

manifest = {
    "profile": "j614sap-26A428",
    "layout_source": "measured",
    "ramdisk_included": False,
    "framebuffer_included": False,
    "host_counter_hz": COUNTER_HZ,
    "host_region": {"base": hex(REGION_BASE), "size": REGION_SIZE},
    "host_required_bytes": report_pa + REPORT_BYTES - REGION_BASE,
    "guest_bytes": GUEST_SIZE,
    "guest_and_bootstrap_end": hex(guest_end),
    "guest_time_budget_seconds": 30,
    "entry_va": hex(built["entry"]),
    "entry_pa": hex(entry_pa),
    "device_tree_va": hex(built["devicetree_va"]),
    "device_tree_bytes": built["devicetree_len"],
    "ttbr1_pa": hex(tables.root),
    "params_pa": hex(xb.PARAMS_PA),
    "work_pa": hex(work_pa),
    "work_bytes": monitor_work.WORK_SIZE,
    "report_pa": hex(report_pa),
    "report_bytes": REPORT_BYTES,
    "chunk_count": len(chunks),
    "monitor_bytes": len(mon_bytes),
    "monitor_sha256": mon_sha,
    "guest_image_bytes": img_size,
    "guest_image_sha256": img_sha,
}
manifest_path = out_dir / "manifest.json"
manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")

# 3. Build 12-core Yoga loader with USB log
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
        "--define", "SNAPBOOT_YOGA_QUIET_TRACE=1",
        "--define", "SNAPBOOT_YOGA_BATCH_TRACE=1",
        "--define", "SNAPBOOT_YOGA_PMU_RTC=1",
        "--define", "SNAPBOOT_YOGA_RTC_BUILD_EPOCH_US=1795592000000000ULL",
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
print(f"snapboot-boot-yoga.efi (12-core): {len(efi_bytes)} bytes, SHA-256 {hashlib.sha256(efi_bytes).hexdigest()}", flush=True)
