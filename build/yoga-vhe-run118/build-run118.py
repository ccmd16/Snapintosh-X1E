#!/usr/bin/env python3
"""Build run118: boot FULL Apple-sealed macOS 27 (26A428) installed via Henge on USB SSD Partition 4.

Uses:
  - Real Apple SSV sealed snapshot (com.apple.os.update-5203530F...) + os-26A428.root-hash
  - Real os-26A428.trustcache (18,375 entries)
  - Real Henge APFS Container / System / Volume Group UUIDs (Data unencrypted, Preboot cryptex1/current intact)
  - Installed SEP refusal services (rom_status, service_bootstrap, xars_refusal, pnon_refusal)
  - Reuses hardware-verified run110 xnuboot.bin + 12-core SMP + 90s trial budget + USB SNAPLOG
"""
import hashlib
import importlib.util
import json
import shutil
import struct
import subprocess
import sys
import time
import uuid
from dataclasses import replace
from pathlib import Path

t_start = time.time()
ROOT = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E")
sys.path.insert(0, str(ROOT / "Snapintosh/probes"))
sys.path.insert(0, str(ROOT / "q1n1/tools"))
import answindow  # noqa: E402
import monitor_work  # noqa: E402
import xnuboot as xb  # noqa: E402
from devicemodel import ANSBootSpec  # noqa: E402
from ramdisk import InstalledRootSpec  # noqa: E402
from trustcache import TrustCacheSpec, parse_v2 as parse_trustcache_v2  # noqa: E402

spec = importlib.util.spec_from_file_location(
    "export_ramdisk", str(ROOT / "q1n1/tools/export-yoga-ramdisk-bundle.py")
)
export_mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(export_mod)

out_dir = ROOT / "build/yoga-vhe-run118"
out_dir.mkdir(parents=True, exist_ok=True)

# Reuse hardware-verified run110 xnuboot.bin
src_mon = ROOT / "build/yoga-vhe-run110/xnuboot.bin"
mon_path = out_dir / "xnuboot.bin"
shutil.copy2(src_mon, mon_path)
mon_bytes = mon_path.read_bytes()
mon_sha = hashlib.sha256(mon_bytes).hexdigest()
print(f"xnuboot.bin (reused from run110): {len(mon_bytes)} bytes, SHA-256 {mon_sha}", flush=True)

REGION_BASE = 0x880000000
REGION_SIZE = 32212254720
GUEST_SIZE = 3072 << 20
COUNTER_HZ = 19200000
WORK_BYTES = monitor_work.WORK_SIZE
REPORT_BYTES = 65536
TRIAL_SECONDS = 90

WINDOW_BYTES = 111128 << 20  # 108.52 GiB inside Partition 4
PART4_GUID = "992ef378-40a7-4144-bf74-92c243ebcfc9"
DISK_GUID = str(uuid.uuid5(uuid.NAMESPACE_URL, "snapintosh://yoga-j614s-p4/disk"))
ISC_GUID = str(uuid.uuid5(uuid.NAMESPACE_URL, "snapintosh://yoga-j614s-p4/isc"))

# Exact UUIDs & sealed snapshot extracted from D:\Mac\disk.img.hvsparse
CONT_GUID = "e47a02d7-c7a5-4a70-a126-b27f7c24210e"
SYS_VOL_UUID = "F9F607EC-4DC4-4A0A-AA1A-90E08336ACC9"
VG_UUID = "B216175B-3BD5-40B6-94CD-268A7E01556E"
ROOT_SNAP = "com.apple.os.update-5203530F8BB20B9DABC5CE76A0FFE87CCC885EE69B8A5488C24B458A7555E3AB"

roothash_path = ROOT / "Snapintosh/downloads/j614sap/os-26A428.root-hash"
trustcache_path = ROOT / "Snapintosh/downloads/j614sap/os-26A428.trustcache"

xb.configure_guest("j614sap-26A428", ROOT / "Snapintosh/downloads/j614sap")
tc_bytes = trustcache_path.read_bytes()
tc_sha = hashlib.sha256(tc_bytes).hexdigest()
parsed_tc = parse_trustcache_v2(tc_bytes)

deferred = tuple(
    d for d in xb.GUEST_PROFILE.deferred_subtrees
    if d.node not in ("/device-tree/arm-io/ans", "/device-tree/arm-io/sart-ans")
)
xb.GUEST_PROFILE = replace(
    xb.GUEST_PROFILE,
    deferred_subtrees=deferred,
    root_hash=None,
    apfs_without_sep=True,
    sip_lp_sip0=None,
    chip_id_boot=replace(
        xb.GUEST_PROFILE.chip_id_boot,
        certificate_production_status=True,
        security_domain=1,
    ),
    sep_asc=replace(
        xb.GUEST_PROFILE.sep_asc,
        rom_status=True,
        service_bootstrap=True,
        pnon_recovery=False,
        xars_refusal=True,
        pnon_refusal=True,
    ),
    ans_boot=ANSBootSpec(
        node="/device-tree/arm-io/ans",
        sha256="43645b923a683d11b77df4d7be937841497c222ff5ec388fd2d19822e69564ab",
        sart_node="/device-tree/arm-io/sart-ans",
        sart_sha256="1ebbef5f930cde6338223a6a511a262df9f56cb98aeceb8c5f320c2037141a86",
        disk_sha256="",
        disk_bytes=WINDOW_BYTES,
        window=True,
        window_guid=PART4_GUID,
        window_gpt=(DISK_GUID, ISC_GUID, CONT_GUID),
    ),
    installed_root=InstalledRootSpec(
        payload_sha256="b91042a4574bfafc84b2cfa7891f536a0a28f4d62409f45829d1d1a2a3fe9591",
        payload_bytes=208,
        component="SystemVolume",
        component_sha256="d9e99a574f9ea902b09c828932154e3396634fc5fbe5e0833e17903cef2cf5ff",
        property_name="system-volume-auth-blob",
        system_uuid=SYS_VOL_UUID,
        volume_group_uuid=VG_UUID,
        no_protected_data_recipe="/device-tree/osenvironments/darwinos-ramdisk-environment/no-protected-data-access",
        no_sep_firmware_recipe="/device-tree/osenvironments/darwinos-ramdisk-environment/no-sepfw-load-at-boot",
        root_snapshot_name=ROOT_SNAP,
    ),
    trust_cache=TrustCacheSpec(
        filename=str(trustcache_path.resolve()),
        component="StaticTrustCache",
        member="Firmware/043-70867-635.dmg.aea.trustcache",
        component_sha256="91ed6fbc81cd3eb800a7b96ebd3198e27b4ce1b7c184fb0d9f7f9385c9e51d5f",
        component_sha384="ed765b5912dd36591839407f8d0679e3ec6bad1681414bbaecac11d8213b64728569ce6b77c5b5c85defb950846efb87",
        payload_sha256=tc_sha,
        entries=parsed_tc["count"],
        im4p_type="trst",
    ),
)
xb.HOST_TIMEBASE_HZ = COUNTER_HZ
xb.FRAMEBUFFER = None
xb.place(REGION_BASE, REGION_SIZE, GUEST_SIZE)

built = xb.build(
    str(xb.DEFAULT_KERNELCACHE),
    root_hash=str(roothash_path),
)
built.update(watchdog=TRIAL_SECONDS, let_panic=True)

ans_res_pa, ans_res_span = xb.ans_reservation()
desc = answindow.layout(WINDOW_BYTES, 1 << 20, 512 << 20, 513 << 20)
head_bytes, tail_bytes = answindow.overlays(
    desc, uuid.UUID(DISK_GUID), uuid.UUID(ISC_GUID), uuid.UUID(CONT_GUID)
)
print(
    f"ANS2 window reservation: {ans_res_pa:#x} (+{ans_res_span:#x}), "
    f"disk={WINDOW_BYTES >> 20} MiB ({desc['blocks']} 4K blocks)",
    flush=True,
)

ordered_items = list(built["chunks"].items())
for pa, page in built["tables"].chunks():
    ordered_items.append((pa, bytes(page)))
ordered_items.append((xb.PARAMS_PA, xb.params_blob(built)))
ordered_items.append((ans_res_pa, bytes(answindow.WINDOW_HEAD)))
ordered_items.append((ans_res_pa + answindow.WINDOW_HEAD, head_bytes))
ordered_items.append((ans_res_pa + answindow.WINDOW_TAIL, tail_bytes))

guest_end = xb.BOOTSTRAP_PA + xb.BOOTSTRAP_SPAN
work_pa = (guest_end + 65535) & ~65535
assert ans_res_pa >= work_pa + WORK_BYTES, f"ANS overlap: {ans_res_pa:#x} < {work_pa + WORK_BYTES:#x}"
report_pa = ans_res_pa + ans_res_span
entry_pc = built["entry"]
entry_pa = xb.IMAGE_PA + (entry_pc - built["vmin"])

sorted_chunks = export_mod.coalesce_chunks(ordered_items)
export_mod.verify_snapboot_invariants(
    sorted_chunks, REGION_BASE, report_pa, entry_pa, xb.PARAMS_PA, built["tables"].root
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
print(f"guest_image.bin (run118, {time.time()-t1:.1f}s): {img_size} bytes, SHA-256 {img_sha}", flush=True)

manifest = {
    "profile": "j614sap-26A428-installed-sealed-henge",
    "layout_source": "measured",
    "ramdisk_included": False,
    "isc_included": False,
    "ans_window_bytes": WINDOW_BYTES,
    "ans_reservation_pa": hex(ans_res_pa),
    "container_uuid": CONT_GUID,
    "volume_group_uuid": VG_UUID,
    "system_uuid": SYS_VOL_UUID,
    "root_snapshot_name": ROOT_SNAP,
    "trust_cache_entries": parsed_tc["count"],
    "trust_cache_sha256": tc_sha,
    "framebuffer_included": False,
    "host_counter_hz": COUNTER_HZ,
    "host_region": {"base": hex(REGION_BASE), "size": REGION_SIZE},
    "host_required_bytes": (report_pa + REPORT_BYTES) - REGION_BASE,
    "guest_bytes": GUEST_SIZE,
    "guest_and_bootstrap_end": hex(guest_end),
    "guest_time_budget_seconds": TRIAL_SECONDS,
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
        "--define", f"SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS={TRIAL_SECONDS}",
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
        "--define", "SNAPBOOT_YOGA_NO_APSS_WDT=1",
    ],
    check=True,
)
efi_bytes = out_efi.read_bytes()
efi_sha = hashlib.sha256(efi_bytes).hexdigest()
print(f"snapboot-boot-yoga.efi (run118): {len(efi_bytes)} bytes, SHA-256 {efi_sha}", flush=True)
print(f"=== run118 TOTAL BUILD TIME: {time.time()-t_start:.1f}s ===", flush=True)
