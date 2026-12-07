#!/usr/bin/env python3
"""Build run168: Lenovo Yoga Slim 7x (X1E-78-100 / Adreno X1-85 A7xx) full stack:
  - UEFI Stage 3 live GPU bring-up & EL2 handoff (SNAPBOOT_YOGA_GPU_ADOPT=1, CB0 T0SZ=30)
  - EL2 monitor (xnuboot.bin) with ADRENO_TARGET_A7XX=1, ADRENO_VA_WIDE=1,
    SNAP_ADRENO_IB_ASYNC=1, SNAP_ADRENO_RECOVER=1, SNAP_I2C_INPUT=1, SNAP_I2C_INPUT_YOGA_SHARED=1
  - Linked & autoload-enabled yoga-aux-autoload.kc (AdrenoX2.kext A7xx + SnapI2CHID.kext)
  - Device Tree: /arm-io/adreno (chip-id 0x43050c01), /arm-io/dart-adreno,
    /arm-io/adreno-display (display-subsystem), /arm-io/i2c-hid-kbd (0x3A) & i2c-hid-tpd (0x2C) on I2C1 (0x00B80000)
  - 27 GiB unified RAM, 12 Oryon cores, stock macOS 27 (26A428) j614sap
"""
import concurrent.futures
import hashlib
import importlib.util
import json
import os
import struct
import subprocess
import sys
import time
import uuid
from dataclasses import replace
from pathlib import Path
from tempfile import TemporaryDirectory

os.environ["ADRENO_TARGET_A7XX"] = "1"

t_start = time.time()
ROOT = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E")
sys.path.insert(0, str(ROOT / "Snapintosh/probes"))
sys.path.insert(0, str(ROOT / "q1n1/tools"))
import adreno  # noqa: E402
import answindow  # noqa: E402
import i2cinput  # noqa: E402
import monitor_work  # noqa: E402
import run  # noqa: E402
import seppreload  # noqa: E402
from seppreload import SEPPreloadSpec  # noqa: E402
seppreload.WITNESSES = ()
import txmnative  # noqa: E402
import xnuboot as xb  # noqa: E402
xb.BOOT_CMDLINE = xb.BOOT_CMDLINE + " adreno_display=1"
from devicemodel import ANSBootSpec  # noqa: E402
from ramdisk import InstalledRootSpec  # noqa: E402
from trustcache import AugmentedTrustCacheSpec, TrustCacheSpec, addition_entries, parse_v2 as parse_trustcache_v2  # noqa: E402

assert adreno.CHIP_ID == 0x43050C01, f"expected A7xx chip-id 0x43050c01, got {adreno.CHIP_ID:#x}"

spec = importlib.util.spec_from_file_location(
    "export_ramdisk", str(ROOT / "q1n1/tools/export-yoga-ramdisk-bundle.py")
)
export_mod = importlib.util.module_from_spec(spec)
spec.loader.exec_module(export_mod)

out_dir = ROOT / "build/yoga-vhe-run168"
out_dir.mkdir(parents=True, exist_ok=True)

flags = [
    "--target=aarch64-unknown-none-elf",
    "-ffreestanding",
    "-fno-pic",
    "-mgeneral-regs-only",
    "-O2",
    "-flto",
    "-Wall",
    "-Wextra",
    "-Werror",
    "-fno-stack-protector",
    "-mcmodel=tiny",
    "-DSNAP_SERVICE_PROFILE=1",
    "-DSNAP_STEP_TRANSLATION_VERIFY=0",
    "-DSNAP_STEP_ALU=0",
    "-DSNAP_USER_VIEW_BATCH=1",
    "-DSNAP_USER_VIEW_CACHE=1",
    "-DSNAP_USER_VIEW_VERIFY=1",
    "-DSNAP_USER_ONLY_TLBI=1",
    "-DSNAP_SERVICE_DETAIL=1",
    "-DSNAP_KERNEL_DIRTY_PUBLISH=1",
    "-DSNAP_KERNEL_VIEW_REUSE=1",
    "-DSNAP_USER_VIEW_FUSED=1",
    "-DSNAP_KERNEL_CLASS_PROOF=1",
    "-DSNAP_USER_PREPARE_FUSED=1",
    "-DSNAP_PRIVATE_VIEW_EPOCH=1",
    "-DSNAP_ROOT_DIRTY_PUBLISH=1",
    "-DSNAP_USER_DIRTY_PUBLISH=1",
    "-DSNAP_USER_TABLE_READ=1",
    "-DSNAP_VIEW_TABLE_READ=1",
    "-DSNAP_USER_ZERO_GROUP=1",
    "-DSNAP_VIEW_STORE_COMPARE=1",
    "-DSNAP_USER_FUSED_COMPARE=1",
    "-DSNAP_USER_MODE_SKIP=1",
    "-DSNAP_GUEST_BRK_REFLECT=1",
    "-DSNAP_USER_TREE_MEMO=1",
    "-DSNAP_TXN_DIRTY_PUBLISH=1",
    "-DSNAP_KERNEL_PPERM_REUSE=1",
    "-DSNAP_USER_UPDATE_KERNEL_SKIP=1",
    "-DSNAP_INSTALL_TLBI_DEFER=1",
    "-DSNAP_CLASS_PROOF_MAPPED=1",
    "-DSNAP_ROOT_VALIDATE_WORDS=1",
    "-DSNAP_ROOT_PUBLISH_BATCH_DSB=1",
    "-DSNAP_USER_CRASH_RING=1",
    "-DSNAP_USER_CRASH_WIDE=1",
    "-DSNAP_CLASS_LEAF_MEMO=0",
    "-DSNAP_ROOT_VALIDATE_MEMO=1",
    "-DSNAP_INACTIVE_MIRROR=1",
    "-DSNAP_CANONICAL_VIEW_FAST=1",
    "-DSNAP_NATIVE_TABLES=1",
    "-DSNAP_NATIVE_SHARED=1",
    "-DSNAP_NATIVE_LIVE=1",
    "-DSNAP_UPDATE_DISJOINT_FAST=1",
    "-DSNAP_FAST_VCPU_TRAPS=1",
    "-DSNAP_VECTOR_BRANCH=1",
    "-DSNAP_FAST_CROSSINGS=1",
    "-DSNAP_NATIVE_WFE=1",
    "-DSNAP_FAST_TIMER_WRITE=1",
    "-DSNAP_FAST_IDLE_POLL=1",
    "-DSNAP_KERNEL_PPERM_VARIANTS=1",
    "-DSNAP_ROOT_CACHE_WIDE=1",
    "-DSNAP_SERVICE_SUBCLASS=1",
    "-DSNAP_FAST_IPI=1",
    "-DSNAP_FAST_TIMER_IRQ=1",
    "-DSNAP_FAST_TIMER_IRQ_CPU0=1",
    "-DSNAP_FAST_EL0_SYSREG=1",
    "-DSNAP_NEST_FAST=1",
    "-DSNAP_DETACH_FAST=1",
    "-DSNAP_UNNEST_4K_FAST=1",
    "-DSNAP_ATTR_CLEAN_DEFER=1",
    "-DSNAP_MULTIPAGE_FAST=1",
    "-DSNAP_ROOT_MISS_FAST=1",
    "-DSNAP_AES_BITSLICE=1",
    "-DSNAP_KERNEL_PPERM_FAST=1",
    "-DSNAP_DART_MEMO=1",
    "-DSNAP_DART_WIREDCNT=1",
    "-DSNAP_WFI_RESUME=1",
    "-DADRENO_IB_POLL_DIVISOR=1u",
    "-DSNAP_NO_FIXED_FB_MARKERS=1",
    "-DSNAP_YOGA_TRACE=1",
    "-DSNAP_YOGA_VHE_HOLD=1",
    "-DSNAP_GUEST_CPU_COUNT=12",
    "-DSNAP_FAIR_TOKEN=1",
    "-DSNAP_SPMI_SCRATCH=1",
    "-DSNAP_ANS_XHCI=1",
    "-DSNAP_TXM_ASPACE_WIDE=1",
    "-DSNAP_CLASS_PROOF_WIDE=1",
    "-DSNAP_UNMAP_MIXED=1",
    "-DSNAP_PANIC_SERVE=1",
    "-DSNAP_EL0_WFE=1",
    "-DSNAP_EL0_CACHE_MAINT=1",
    "-DSNAP_NATIVE_PACGA=1",
    "-DSNAP_PAUTH_EL0_LIVE=1",
    "-DSNAP_EL0_MEMO=1",
    "-DSNAP_LEAN_TRAPS=1",
    "-DSNAP_ROOT_INDEX=1",
    "-DSNAP_REUSE_MATCH_MAPPED=1",
    "-DSNAP_AUDIT_SPARSE=1",
    "-DSNAP_ADRENO_IB_ASYNC=1",
    "-DSNAP_ADRENO_RECOVER=1",
    "-DADRENO_TARGET_A7XX=1",
    "-DADRENO_VA_WIDE=1",
    "-DSNAP_I2C_INPUT=1",
    "-DSNAP_I2C_INPUT_YOGA_SHARED=1"
]
mon_path = out_dir / "xnuboot.bin"
t0 = time.time()
with TemporaryDirectory(prefix="xnuboot-run168-") as tmp:
    scratch = Path(tmp)
    srcs = list(run.MULTI["xnuboot"] + run.optional_sources("xnuboot", flags))

    def compile_one(rel):
        src = (run.ROOT / rel).resolve()
        obj = scratch / f"{src.stem}-{src.suffix[1:]}.o"
        subprocess.run(
            [
                str(run.LLVM / "clang"),
                *flags,
                f"-I{run.ROOT / 'shadow'}",
                f"-I{run.ROOT / 'compat'}",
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

mon_bytes = mon_path.read_bytes()
mon_sha = hashlib.sha256(mon_bytes).hexdigest()
print(f"xnuboot.bin (run168, {time.time()-t0:.1f}s parallel): {len(mon_bytes)} bytes, SHA-256 {mon_sha}", flush=True)

REGION_BASE = 0x880000000
REGION_SIZE = 32212254720
GUEST_SIZE = 27648 << 20  # 27 GiB max clean full RAM
COUNTER_HZ = 19200000
WORK_BYTES = monitor_work.WORK_SIZE
EL2_PT_BYTES = 64 * 4096
REPORT_BYTES = 65536
TRIAL_SECONDS = 300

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
auxkc_path = ROOT / "build/yoga-drivers-a7xx/yoga-aux-autoload.kc"

xb.configure_guest("j614sap-26A428", ROOT / "Snapintosh/downloads/j614sap")
xb.configure_txm_arena(wide=True)
xb.ADRENO_VA_WIDE = True

# Placeholder adoption record matching validate_adoption(..., wide=True);
# snapboot-boot.c overwrites gp[1..7] & gp[9..13] with live hardware-adopted values at boot.
_ARENA = 0x80000000
xb.ADRENO_RECORD = {
    "schema": adreno.ADOPT_SCHEMA,
    "ready": True,
    "tz_init_done": False,
    "gicd": 0x17A00000,
    "arena": {"base": _ARENA, "size": 32 << 20},
    "cb0": {
        "ttbr0": _ARENA + 0x01300000,
        "tcr": (2 << 12) | 30 | (1 << 23),
        "sctlr": (1 << 0) | (1 << 1) | (1 << 2) | (1 << 5) | (1 << 6) | (1 << 8) | (1 << 12),
    },
    "pool": {"pa": _ARENA + 0x01400000, "size": adreno.POOL_BYTES},
    "ring": {"pa": _ARENA + 0x01220000, "va": 0x00100000, "dwords": 8192, "wptr": 0},
    "memptrs": {"pa": _ARENA + 0x01228000, "va": 0x00110000},
    "fence": {"pa": _ARENA + 0x01228080, "va": 0x00110080},
}

tc_bytes = trustcache_path.read_bytes()
tc_sha = hashlib.sha256(tc_bytes).hexdigest()
parsed_tc = parse_trustcache_v2(tc_bytes)

from guestprofile import DeferredFunction, DeferredSubtree  # noqa: E402
quiet_extra = (
    DeferredSubtree("/device-tree/arm-io/smc", ""),
    DeferredSubtree("/device-tree/arm-io/aop", ""),
    DeferredSubtree("/device-tree/arm-io/aop-spmi0", ""),
    DeferredSubtree("/device-tree/arm-io/dp-audio0", ""),
    DeferredSubtree("/device-tree/arm-io/dp-audio1", ""),
    DeferredSubtree("/device-tree/arm-io/dp-audio2", ""),
    DeferredSubtree("/device-tree/arm-io/dp-audio3", ""),
    DeferredSubtree("/device-tree/arm-io/dp-audio4", ""),
    DeferredSubtree("/device-tree/buttons", ""),
    DeferredSubtree("/device-tree/arm-io/nub-spmi0/btm", ""),
    DeferredSubtree("/device-tree/arm-io/spi2/mesa", ""),
    DeferredSubtree("/device-tree/arm-io/dp2hdmi-gpio0", ""),
)
deferred = tuple(
    d for d in xb.GUEST_PROFILE.deferred_subtrees
    if d.node not in ("/device-tree/arm-io/ans", "/device-tree/arm-io/sart-ans")
) + quiet_extra
_raw_dt = xb.DeviceTree(Path(xb.DEFAULT_DEVICETREE).read_bytes())
quiet_funcs = tuple(
    DeferredFunction(node, prop, bytes(_raw_dt.get(node, prop)))
    for node, prop in (
        ("/device-tree/arm-io/dockchannel-mtp/mtp-transport/multi-touch", "function-afe-reset"),
        ("/device-tree/arm-io/dockchannel-mtp/mtp-transport/stm", "function-stm-reset"),
        ("/device-tree/arm-io/pmgr", "function-toggle_vdd_cio"),
        ("/device-tree/arm-io/pmgr/ppm", "function-btm-stop"),
        ("/device-tree/arm-io/pmgr/ppm", "function-btm-config"),
        ("/device-tree/arm-io/pmgr/ppm", "function-btm-start"),
        ("/device-tree/arm-io/nub-spmi0/spmi-abbeyL1", "function-external_standby"),
    )
)
xb.GUEST_PROFILE = replace(
    xb.GUEST_PROFILE,
    deferred_subtrees=deferred,
    deferred_functions=xb.GUEST_PROFILE.deferred_functions + quiet_funcs,
    aux_collection_linked=True,
    boot_framebuffer_aux=False,
    boot_framebuffer_nub=False,
    root_hash=None,
    apfs_without_sep=True,
    sip_lp_sip0=(1 << 1),
    adreno=adreno.AdrenoSpec(
        dart=True,
        cx_misc=True,
        ring_test=False,
        self_irq=False,
        display_slot=True,
        va_wide=True,
    ),
    i2c_input=i2cinput.I2CInputSpec(
        keyboard=True,
        touchpad=False,
        poll_us=8000,
        yoga_shared=True,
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
    sep_preload=SEPPreloadSpec(
        "/device-tree/arm-io/sep/iop-sep-nub",
        b"iop-nub,sep",
        "sep-firmware.j700.RELEASE",
        "9d6a9636c5a8bc326c27ab21b250b9309e4835f4c057c58c0b795a8bcabef2a1",
        6144000,
    ),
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
    trust_cache=AugmentedTrustCacheSpec(
        base=TrustCacheSpec(
            filename=str(trustcache_path.resolve()),
            component="StaticTrustCache",
            member="Firmware/043-70867-635.dmg.aea.trustcache",
            component_sha256="91ed6fbc81cd3eb800a7b96ebd3198e27b4ce1b7c184fb0d9f7f9385c9e51d5f",
            component_sha384="ed765b5912dd36591839407f8d0679e3ec6bad1681414bbaecac11d8213b64728569ce6b77c5b5c85defb950846efb87",
            payload_sha256=tc_sha,
            entries=parsed_tc["count"],
            im4p_type="trst",
        ),
    ),
)
xb.HOST_TIMEBASE_HZ = COUNTER_HZ
xb.BOOT_CMDLINE = xb.BOOT_CMDLINE + " -timesync_bringup -vm_compressor_wk_sw"
xb.FRAMEBUFFER = None
xb.place(REGION_BASE, REGION_SIZE, GUEST_SIZE)

_orig_build_dt = xb.build_devicetree
def _build_dt_wdt_fix(*args, **kwargs):
    dt = _orig_build_dt(*args, **kwargs)
    if not kwargs.get("include_deferred", False):
        wdt_node = dt.nodes.get("/device-tree/arm-io/wdt")
        if wdt_node is not None:
            removed = [k for k in ("function-panic_flush_helper", "function-panic_halt_helper") if wdt_node.pop(k, None) is not None]
            print(f"  wdt fixup: removed {removed} from /device-tree/arm-io/wdt", flush=True)
    return dt
xb.build_devicetree = _build_dt_wdt_fix

built = xb.build(
    str(xb.DEFAULT_KERNELCACHE),
    root_hash=str(roothash_path),
    auxkc=str(auxkc_path),
    trust_additions=str(ROOT / "build/yoga-drivers-a7xx/gpu-trust-a7xx.json"),
)

guest_end = xb.BOOTSTRAP_PA + xb.BOOTSTRAP_SPAN
work_pa = (guest_end + 65535) & ~65535
ans_res_pa, ans_res_span = xb.ans_reservation()
assert ans_res_pa >= work_pa + WORK_BYTES
gpu_pool_pa, gpu_pool_span = xb.gpu_pool_reservation()
assert gpu_pool_pa >= ans_res_pa + ans_res_span
print(f"gpu_pool_reservation: {gpu_pool_pa:#x} (+{gpu_pool_span:#x})", flush=True)

work_bytes_pass = WORK_BYTES - EL2_PT_BYTES
txm_native_work_pa = work_pa + work_bytes_pass - txmnative.WORK_BYTES
assert (txm_native_work_pa & 0x3FFF) == 0
dt_bytes = built["chunks"][xb.DEVICETREE_PA]
assert 0 < len(dt_bytes) <= 0x100000

txm_helper_pa = (gpu_pool_pa + gpu_pool_span + 0xFFFF) & ~0xFFFF
raw_txm = (ROOT / "Snapintosh/downloads/j614sap/txm.macosx.release").read_bytes()
txm_helper_bytes, _, _ = txmnative.relocate(raw_txm, base=txm_helper_pa, bridge=bridge_bytes)
assert len(txm_helper_bytes) == txmnative.IMAGE_BYTES

report_pa = (txm_helper_pa + len(txm_helper_bytes) + 0xFFFF) & ~0xFFFF
print(
    f"txm_native: helper={txm_helper_pa:#x}, work={txm_native_work_pa:#x}, report={report_pa:#x}",
    flush=True,
)

built.update(
    watchdog=TRIAL_SECONDS,
    let_panic=True,
    txm_native=(txm_helper_pa, txm_native_work_pa, txmnative.WORK_BYTES, len(dt_bytes)),
)

pblob = xb.params_blob(built)
# Verify exact word 1128 offset of struct adreno_params patched by snapboot-boot.c!
gp_words = struct.unpack_from("<16Q", pblob, 1128 * 8)
assert gp_words[0] == (adreno.F_ENABLE | adreno.F_CX_MISC | adreno.F_DART), f"unexpected gpu.flags={gp_words[0]:#x}"
assert gp_words[8] == gpu_pool_pa, f"unexpected gpu.pool_pa={gp_words[8]:#x} vs {gpu_pool_pa:#x}"
# Verify appended struct i2c_input_params at word 1154!
i2c_words = struct.unpack_from("<6Q", pblob, 1154 * 8)
assert i2c_words[0] == i2cinput.MAGIC and i2c_words[1] == 1, f"unexpected i2c_input={i2c_words}"
assert i2c_words[2:] == (0x00B80000, 0x00B81000, 0, 0), f"unexpected i2c PAs={i2c_words[2:]}"
# Verify DART bindings: dart-sep (1<<32), dart-sio (1<<33), dart-adreno (0x42c, 1<<55)
_pwords = struct.unpack_from(f"<{len(pblob)//8}Q", pblob, 0)
_darts = {}
for _i in range(len(_pwords) - 7):
    if _pwords[_i] in (0x404c80000, 0x429060000, 0x710000000) and _pwords[_i + 1] == 0x20000:
        _darts[_pwords[_i]] = (_pwords[_i + 3], _pwords[_i + 6])
assert _darts.get(0x404c80000) == (0x22c, 1 << 32), f"bad dart-sep: {_darts.get(0x404c80000)}"
assert _darts.get(0x429060000) == (0x12c, 1 << 33), f"bad dart-sio: {_darts.get(0x429060000)}"
assert _darts.get(0x710000000) == (0x42c, 1 << 55), f"bad dart-adreno: {_darts.get(0x710000000)}"
print("DART bindings verified: dart-sep=1<<32, dart-sio=1<<33, dart-adreno=0x42c/1<<55", flush=True)
assert built.get("sep_preload_range") is not None and built["sep_preload_range"][1] == 6144000, f"bad sep_preload_range: {built.get('sep_preload_range')}"
print(f"SEP preload verified: pa={built['sep_preload_range'][0]:#x} size={built['sep_preload_range'][1]}", flush=True)
print(f"params_blob verified: len={len(pblob)}B, gpu@1128 flags={gp_words[0]:#x} pool={gp_words[8]:#x}, i2c@1154 OK", flush=True)

desc = answindow.layout(WINDOW_BYTES, 1 << 20, 512 << 20, 513 << 20)
head_bytes, tail_bytes = answindow.overlays(
    desc, uuid.UUID(DISK_GUID), uuid.UUID(ISC_GUID), uuid.UUID(CONT_GUID)
)

ordered_items = list(built["chunks"].items())
for pa, page in built["tables"].chunks():
    ordered_items.append((pa, bytes(page)))
ordered_items.append((xb.PARAMS_PA, pblob))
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
print(f"guest_image.bin (run168): {img_size} bytes, SHA-256 {img_sha}", flush=True)

manifest = {
    "profile": "j614sap-26A428-installed-27g-adreno-a7xx-i2c1-auxkc",
    "layout_source": "measured",
    "ramdisk_included": False,
    "isc_included": False,
    "ans_window_bytes": WINDOW_BYTES,
    "ans_reservation_pa": hex(ans_res_pa),
    "gpu_pool_reservation_pa": hex(gpu_pool_pa),
    "gpu_pool_reservation_bytes": gpu_pool_span,
    "adreno_chip_id": hex(adreno.CHIP_ID),
    "auxkc_sha256": hashlib.sha256(auxkc_path.read_bytes()).hexdigest(),
    "txm_native_helper_pa": hex(txm_helper_pa),
    "txm_native_work_pa": hex(txm_native_work_pa),
    "txm_aspace_wide": True,
    "class_proof_wide": True,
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
        "--define", "SNAPBOOT_YOGA_PANEL_CONSOLE=1",
        "--define", "SNAPBOOT_YOGA_KEEP_SERIAL3=1",
        "--define", "SNAPBOOT_YOGA_APFS_LOG_FILTER=0",
        "--define", "SNAPBOOT_YOGA_SMP=1",
        "--define", "SNAPBOOT_YOGA_SMP_CPUS=12",
        "--define", "SNAPBOOT_YOGA_USB_LOG=1",
        "--define", "SNAPBOOT_YOGA_GPU_ADOPT=1",
        "--define", "SNAPBOOT_SKIP_GUEST_SHA=1",
        "--define", "SNAPBOOT_YOGA_NO_APSS_WDT=1",
    ],
    check=True,
)
efi_bytes = out_efi.read_bytes()
efi_sha = hashlib.sha256(efi_bytes).hexdigest()
print(f"snapboot-boot-yoga.efi (run168): {len(efi_bytes)} bytes, SHA-256 {efi_sha}", flush=True)
print(f"=== run168 TOTAL BUILD TIME: {time.time()-t_start:.1f}s ===", flush=True)
