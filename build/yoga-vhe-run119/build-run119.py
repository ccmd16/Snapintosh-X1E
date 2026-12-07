#!/usr/bin/env python3
"""Build run119: boot FULL Apple-sealed macOS 27 (26A428) Henge image on USB SSD Partition 4.

Delta from run118:
  - Removed sep_asc=replace(rom_status=True, service_bootstrap=True, ...) which caused
    AppleSEPManager -> AppleCredentialManager::sepManagerMatchedGated to hang before ANS3.
  - Restores hardware-verified run115 default sep_asc (reply_transport=True only).
  - Keeps real Apple SSV sealed snapshot + os-26A428.root-hash + os-26A428.trustcache +
    real Henge APFS UUIDs (Data unencrypted, Preboot cryptex1/current intact).
  - Reuses run118 xnuboot.bin and snapboot-boot-yoga.efi (identical!).
"""
import hashlib
import importlib.util
import json
import shutil
import struct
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

out_dir = ROOT / "build/yoga-vhe-run119"
out_dir.mkdir(parents=True, exist_ok=True)

# Reuse hardware-verified run110 xnuboot.bin and run118 snapboot-boot-yoga.efi
for name, src in [
    ("xnuboot.bin", ROOT / "build/yoga-vhe-run110/xnuboot.bin"),
    ("snapboot-boot-yoga.efi", ROOT / "build/yoga-vhe-run118/snapboot-boot-yoga.efi"),
]:
    dst = out_dir / name
    shutil.copy2(src, dst)
    b = dst.read_bytes()
    print(f"{name} (reused): {len(b)} bytes, SHA-256 {hashlib.sha256(b).hexdigest()}", flush=True)

REGION_BASE = 0x880000000
REGION_SIZE = 32212254720
GUEST_SIZE = 3072 << 20
COUNTER_HZ = 19200000
WORK_BYTES = monitor_work.WORK_SIZE
REPORT_BYTES = 65536
TRIAL_SECONDS = 90

WINDOW_BYTES = 111128 << 20
PART4_GUID = "992ef378-40a7-4144-bf74-92c243ebcfc9"
DISK_GUID = str(uuid.uuid5(uuid.NAMESPACE_URL, "snapintosh://yoga-j614s-p4/disk"))
ISC_GUID = str(uuid.uuid5(uuid.NAMESPACE_URL, "snapintosh://yoga-j614s-p4/isc"))

# Exact UUIDs & sealed snapshot from D:\Mac\disk.img.hvsparse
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

ordered_items = list(built["chunks"].items())
for pa, page in built["tables"].chunks():
    ordered_items.append((pa, bytes(page)))
ordered_items.append((xb.PARAMS_PA, xb.params_blob(built)))
ordered_items.append((ans_res_pa, bytes(answindow.WINDOW_HEAD)))
ordered_items.append((ans_res_pa + answindow.WINDOW_HEAD, head_bytes))
ordered_items.append((ans_res_pa + answindow.WINDOW_TAIL, tail_bytes))

guest_end = xb.BOOTSTRAP_PA + xb.BOOTSTRAP_SPAN
work_pa = (guest_end + 65535) & ~65535
assert ans_res_pa >= work_pa + WORK_BYTES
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
print(f"guest_image.bin (run119): {img_size} bytes, SHA-256 {img_sha}", flush=True)
print(f"=== run119 TOTAL BUILD TIME: {time.time()-t_start:.1f}s ===", flush=True)
