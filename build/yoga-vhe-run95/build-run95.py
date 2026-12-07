#!/usr/bin/env python3
"""Build run95 (12-core parallel clang): j614sap + t6041 LDP/STP + 0-spam Abbey PMU + 33 absent IOPs deferred + fast 16MiB UEFI loader!"""
import concurrent.futures
import hashlib
import importlib.util
import json
import os
import struct
import subprocess
import sys
import time
from dataclasses import replace
from pathlib import Path
from tempfile import TemporaryDirectory

t_start = time.time()
ROOT = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E")
sys.path.insert(0, str(ROOT / "Snapintosh/probes"))
sys.path.insert(0, str(ROOT / "q1n1/tools"))
import run  # noqa: E402
import xnuboot as xb  # noqa: E402
from trustcache import TrustCacheSpec, parse_v2 as parse_trustcache_v2  # noqa: E402

spec = importlib.util.spec_from_file_location(
    "export_ramdisk", str(ROOT / "q1n1/tools/export-yoga-ramdisk-bundle.py")
)
export_mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(export_mod)

out_dir = ROOT / "build/yoga-vhe-run95"
out_dir.mkdir(parents=True, exist_ok=True)

# 1. Parallel 12-core build of EL2 monitor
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
    "-DSNAP_SPMI_SCRATCH=1",
]
mon_path = out_dir / "xnuboot.bin"
t0 = time.time()
with TemporaryDirectory(prefix="xnuboot-run95-") as tmp:
    scratch = Path(tmp)
    srcs = list(run.MULTI["xnuboot"] + run.optional_sources("xnuboot", flags))

    def compile_one(rel):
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
        return str(obj)

    with concurrent.futures.ThreadPoolExecutor(max_workers=os.cpu_count() or 12) as pool:
        objs = list(pool.map(compile_one, srcs))
    subprocess.run(
        [run.LLD, "-T", str(run.ROOT / "probes/probe.ld"), "--oformat=binary", "-o", str(mon_path), *objs],
        check=True,
    )
mon_bytes = mon_path.read_bytes()
mon_sha = hashlib.sha256(mon_bytes).hexdigest()
print(f"xnuboot.bin (run95, {time.time()-t0:.1f}s parallel): {len(mon_bytes)} bytes, SHA-256 {mon_sha}", flush=True)

# 2. Build 12-core j614sap + BaseSystem APFS RAMDisk + ISC + TrustCache guest_image.bin
REGION_BASE = 0x880000000
REGION_SIZE = 32212254720
GUEST_SIZE = 3072 << 20
COUNTER_HZ = 19200000
WORK_BYTES = 251658240
REPORT_BYTES = 65536

ramdisk_path = ROOT / "Snapintosh/downloads/extracted/j700ap/basesystem-26A428.apfs"
roothash_path = ROOT / "Snapintosh/downloads/extracted/j700ap/basesystem-26A428.root-hash"
trustcache_path = ROOT / "Snapintosh/downloads/extracted/j700ap/basesystem-26A428.trustcache"
isc_path = ROOT / "build/yoga-vhe-run66/isc-xart.apfs"

# Cache basesystem APFS container SHA-256 by (size, mtime_ns)
sha_cache_path = ROOT / "build/.basesystem-apfs.sha256.json"
st_apfs = ramdisk_path.stat()
apfs_sha = None
if sha_cache_path.exists():
    c = json.loads(sha_cache_path.read_text())
    if c.get("size") == st_apfs.st_size and c.get("mtime_ns") == st_apfs.st_mtime_ns:
        apfs_sha = c["sha256"]
if not apfs_sha:
    rh = hashlib.sha256()
    with ramdisk_path.open("rb") as rf:
        for blk in iter(lambda: rf.read(16 << 20), b""):
            rh.update(blk)
    apfs_sha = rh.hexdigest()
    sha_cache_path.write_text(json.dumps({"size": st_apfs.st_size, "mtime_ns": st_apfs.st_mtime_ns, "sha256": apfs_sha}))

xb.configure_guest("j614sap-26A428", ROOT / "Snapintosh/downloads/j614sap")
tc_bytes = trustcache_path.read_bytes()
tc_sha = hashlib.sha256(tc_bytes).hexdigest()
parsed_tc = parse_trustcache_v2(tc_bytes)
xb.GUEST_PROFILE = replace(
    xb.GUEST_PROFILE,
    root_hash=replace(xb.GUEST_PROFILE.root_hash, image_sha256=apfs_sha),
    trust_cache=TrustCacheSpec(
        filename=str(trustcache_path.resolve()),
        component="BaseSystemTrustCache",
        member=trustcache_path.name,
        component_sha256="",
        component_sha384="",
        payload_sha256=tc_sha,
        entries=parsed_tc["count"],
        im4p_type="bstc",
    ),
)
xb.HOST_TIMEBASE_HZ = COUNTER_HZ
xb.FRAMEBUFFER = None
xb.place(REGION_BASE, REGION_SIZE, GUEST_SIZE)

built = xb.build(
    str(xb.DEFAULT_KERNELCACHE),
    ramdisk=str(ramdisk_path),
    root_hash=str(roothash_path),
    ramdisk_mode="iokit",
    isc_image=str(isc_path),
)
built.update(watchdog=60, let_panic=True)

ordered_items = list(built["chunks"].items())
for pa, page in built["tables"].chunks():
    ordered_items.append((pa, bytes(page)))
ordered_items.append((xb.PARAMS_PA, xb.params_blob(built)))

guest_end = xb.BOOTSTRAP_PA + xb.BOOTSTRAP_SPAN
work_pa = (guest_end + 65535) & ~65535
report_pa = work_pa + WORK_BYTES
entry_pc = built["entry"]
entry_pa = xb.IMAGE_PA + (entry_pc - built["vmin"])

sorted_chunks = export_mod.coalesce_chunks(ordered_items)
export_mod.verify_snapboot_invariants(
    sorted_chunks, REGION_BASE, guest_end, entry_pa, xb.PARAMS_PA, built["tables"].root
)
print(f"Coalesced {len(ordered_items)} -> {len(sorted_chunks)} disjoint chunks (invariants PASS)", flush=True)

header = struct.pack(
    "<8sIIQQQQQQQQQQ",
    b"SNAPBOOT", 1, 0, len(sorted_chunks), entry_pc, 0,
    built["x1"], built["x2"], xb.PARAMS_PA, work_pa,
    WORK_BYTES, report_pa, built["tables"].root,
)

t1 = time.time()
img_path = out_dir / "guest_image.bin"
h = hashlib.sha256()
with img_path.open("wb", buffering=16 << 20) as f:
    f.write(header)
    h.update(header)
    for pa, data in sorted_chunks:
        ch = struct.pack("<QQ", pa, len(data))
        f.write(ch)
        h.update(ch)
        f.write(data)
        h.update(data)
img_size = img_path.stat().st_size
img_sha = h.hexdigest()
print(f"guest_image.bin (run95, {time.time()-t1:.1f}s): {img_size} bytes, SHA-256 {img_sha}", flush=True)

manifest = {
    "profile": "j614sap-26A428",
    "layout_source": "measured",
    "ramdisk_included": True,
    "isc_included": True,
    "trust_cache_entries": parsed_tc["count"],
    "trust_cache_sha256": tc_sha,
    "framebuffer_included": False,
    "host_counter_hz": COUNTER_HZ,
    "host_region": {"base": hex(REGION_BASE), "size": REGION_SIZE},
    "host_required_bytes": (report_pa + REPORT_BYTES) - REGION_BASE,
    "guest_bytes": GUEST_SIZE,
    "guest_and_bootstrap_end": hex(guest_end),
    "guest_time_budget_seconds": 60,
    "entry_va": hex(entry_pc),
    "entry_pa": hex(entry_pa),
    "device_tree_va": hex(built["devicetree_va"]),
    "device_tree_bytes": built["devicetree_len"],
    "ttbr1_pa": hex(built["tables"].root),
    "params_pa": hex(xb.PARAMS_PA),
    "work_pa": hex(work_pa),
    "work_bytes": WORK_BYTES,
    "report_pa": hex(report_pa),
    "report_bytes": REPORT_BYTES,
    "chunk_count": len(sorted_chunks),
    "monitor_bytes": len(mon_bytes),
    "monitor_sha256": mon_sha,
    "guest_image_bytes": img_size,
    "guest_image_sha256": img_sha,
}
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
        "--allow-ramdisk",
        "--clang", "/usr/lib/llvm-18/bin/clang",
        "--lld-link", "/usr/lib/llvm-18/bin/lld-link",
        "--define", "SNAPBOOT_EL2_PT_MODE=4",
        "--define", "SNAPBOOT_YOGA_BOOT_TRIAL=1",
        "--define", "SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=60",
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
        "--define", "SNAPBOOT_SKIP_GUEST_SHA=1",
    ],
    check=True,
)
efi_bytes = out_efi.read_bytes()
print(f"snapboot-boot-yoga.efi (run95, fast-load): {len(efi_bytes)} bytes, SHA-256 {hashlib.sha256(efi_bytes).hexdigest()}", flush=True)
print(f"TOTAL BUILD TIME: {time.time()-t_start:.1f}s", flush=True)
