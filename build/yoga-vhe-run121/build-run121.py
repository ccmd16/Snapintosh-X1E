#!/usr/bin/env python3
"""Build run121: fix txm_native_work_pa by subtracting EL2_PT_BYTES (64*4096 = 0x40000)
carved from the end of work by snapboot-boot.c!

Delta from run120:
  - txm_native_work_pa = work_pa + WORK_BYTES - EL2_PT_BYTES - txmnative.WORK_BYTES
    so it matches setup.c:172 (n->work == work + work_bytes_pass - TXM_NATIVE_BYTES)
    and never overlaps the 256 KiB EL2 page table pool at the top of work.
  - Reuses run120 xnuboot.bin and snapboot-boot-yoga.efi (all header/manifest pins identical!).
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
from tempfile import TemporaryDirectory

t_start = time.time()
ROOT = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E")
sys.path.insert(0, str(ROOT / "Snapintosh/probes"))
sys.path.insert(0, str(ROOT / "q1n1/tools"))
import answindow  # noqa: E402
import monitor_work  # noqa: E402
import run  # noqa: E402
import txmnative  # noqa: E402
import xnuboot as xb  # noqa: E402
from devicemodel import ANSBootSpec  # noqa: E402
from ramdisk import InstalledRootSpec  # noqa: E402
from trustcache import TrustCacheSpec, parse_v2 as parse_trustcache_v2  # noqa: E402

spec = importlib.util.spec_from_file_location(
    "export_ramdisk", str(ROOT / "q1n1/tools/export-yoga-ramdisk-bundle.py")
)
export_mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(export_mod)

out_dir = ROOT / "build/yoga-vhe-run121"
out_dir.mkdir(parents=True, exist_ok=True)

# Reuse run120 xnuboot.bin and snapboot-boot-yoga.efi
for name in ("xnuboot.bin", "snapboot-boot-yoga.efi"):
    src = ROOT / "build/yoga-vhe-run120" / name
    dst = out_dir / name
    shutil.copy2(src, dst)
    b = dst.read_bytes()
    print(f"{name} (reused from run120): {len(b)} bytes, SHA-256 {hashlib.sha256(b).hexdigest()}", flush=True)

# Assemble pinned EL2 TXM Image4 bridge
with TemporaryDirectory(prefix="bridge-run121-") as tmp:
    scratch = Path(tmp)
    subprocess.run(
        [str(run.LLVM / "clang"), "--target=aarch64-unknown-none-elf", "-c",
         str(ROOT / "Snapintosh/tools/txm-image4-bridge.S"), "-o", str(scratch / "bridge.o")],
        check=True,
    )
    subprocess.run(
        [run.LLD, "-T", str(ROOT / "Snapintosh/tools/txm-image4-bridge.ld"),
         "-o", str(scratch / "bridge.elf"), str(scratch / "bridge.o")],
        check=True,
    )
    subprocess.run(
        ["/usr/lib/llvm-18/bin/llvm-objcopy", "-O", "binary",
         str(scratch / "bridge.elf"), str(scratch / "bridge.bin")],
        check=True,
    )
    bridge_bytes = (scratch / "bridge.bin").read_bytes()
    assert hashlib.sha256(bridge_bytes).hexdigest() == txmnative.BRIDGE_SHA

REGION_BASE = 0x880000000
REGION_SIZE = 32212254720
GUEST_SIZE = 8192 << 20
COUNTER_HZ = 19200000
WORK_BYTES = monitor_work.WORK_SIZE
EL2_PT_BYTES = 64 * 4096  # snapboot-boot.c: SNAPBOOT_YOGA_SMP_CPUS=12 > 6 -> 64 pages = 0x40000
REPORT_BYTES = 65536
TRIAL_SECONDS = 120

WINDOW_BYTES = 111128 << 20
PART4_GUID = "992ef378-40a7-4144-bf74-92c243ebcfc9"
DISK_GUID = str(uuid.uuid5(uuid.NAMESPACE_URL, "snapintosh://yoga-j614s-p4/disk"))
ISC_GUID = str(uuid.uuid5(uuid.NAMESPACE_URL, "snapintosh://yoga-j614s-p4/isc"))

CONT_GUID = "e47a02d7-c7a5-4a70-a126-b27f7c24210e"
SYS_VOL_UUID = "F9F607EC-4DC4-4A0A-AA1A-90E08336ACC9"
VG_UUID = "B216175B-3BD5-40B6-94CD-268A7E01556E"
ROOT_SNAP = "com.apple.os.update-5203530F8BB20B9DABC5CE76A0FFE87CCC885EE69B8A5488C24B458A7555E3AB"

roothash_path = ROOT / "Snapintosh/downloads/j614sap/os-26A428.root-hash"
trustcache_path = ROOT / "Snapintosh/downloads/j614sap/os-26A428.trustcache"

xb.configure_guest("j614sap-26A428", ROOT / "Snapintosh/downloads/j614sap")
xb.configure_txm_arena(wide=True)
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
        sks_startup=True,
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

guest_end = xb.BOOTSTRAP_PA + xb.BOOTSTRAP_SPAN
work_pa = (guest_end + 65535) & ~65535
ans_res_pa, ans_res_span = xb.ans_reservation()
assert ans_res_pa >= work_pa + WORK_BYTES

# Exact match with snapboot-boot.c: work_bytes_pass = header.work_bytes - EL2_PT_BYTES!
work_bytes_pass = WORK_BYTES - EL2_PT_BYTES
txm_native_work_pa = work_pa + work_bytes_pass - txmnative.WORK_BYTES
assert (txm_native_work_pa & 0x3FFF) == 0
dt_bytes = built["chunks"][xb.DEVICETREE_PA]
assert 0 < len(dt_bytes) <= 0x100000

txm_helper_pa = (ans_res_pa + ans_res_span + 0xFFFF) & ~0xFFFF
raw_txm = (ROOT / "Snapintosh/downloads/j614sap/txm.macosx.release").read_bytes()
txm_helper_bytes, _, _ = txmnative.relocate(raw_txm, base=txm_helper_pa, bridge=bridge_bytes)
assert len(txm_helper_bytes) == txmnative.IMAGE_BYTES

report_pa = (txm_helper_pa + len(txm_helper_bytes) + 0xFFFF) & ~0xFFFF
print(
    f"txm_native FIXED: helper={txm_helper_pa:#x}, work={txm_native_work_pa:#x} "
    f"(work_bytes_pass={work_bytes_pass:#x}, EL2_PT={EL2_PT_BYTES:#x}), report={report_pa:#x}",
    flush=True,
)

# Verify run120 snapboot-boot-yoga.efi pins match 100%
m120 = json.loads((ROOT / "build/yoga-vhe-run120/manifest.json").read_text())
assert int(m120["work_pa"], 16) == work_pa
assert m120["work_bytes"] == WORK_BYTES
assert int(m120["report_pa"], 16) == report_pa
assert int(m120["params_pa"], 16) == xb.PARAMS_PA
assert int(m120["ttbr1_pa"], 16) == built["tables"].root
assert int(m120["entry_va"], 16) == built["entry"]
print("Verified: ALL run120 snapboot-boot-yoga.efi pins match 100% — only guest_image.bin changes!", flush=True)

built.update(
    watchdog=TRIAL_SECONDS,
    let_panic=True,
    txm_native=(txm_helper_pa, txm_native_work_pa, txmnative.WORK_BYTES, len(dt_bytes)),
)

desc = answindow.layout(WINDOW_BYTES, 1 << 20, 512 << 20, 513 << 20)
head_bytes, tail_bytes = answindow.overlays(
    desc, uuid.UUID(DISK_GUID), uuid.UUID(ISC_GUID), uuid.UUID(CONT_GUID)
)

ordered_items = list(built["chunks"].items())
for pa, page in built["tables"].chunks():
    ordered_items.append((pa, bytes(page)))
ordered_items.append((xb.PARAMS_PA, xb.params_blob(built)))
ordered_items.append((txm_native_work_pa + 0x200000, dt_bytes))
ordered_items.append((ans_res_pa, bytes(answindow.WINDOW_HEAD)))
ordered_items.append((ans_res_pa + answindow.WINDOW_HEAD, head_bytes))
ordered_items.append((ans_res_pa + answindow.WINDOW_TAIL, tail_bytes))
ordered_items.append((txm_helper_pa, txm_helper_bytes))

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
print(f"guest_image.bin (run121): {img_size} bytes, SHA-256 {img_sha}", flush=True)
print(f"=== run121 TOTAL BUILD TIME: {time.time()-t_start:.1f}s ===", flush=True)
