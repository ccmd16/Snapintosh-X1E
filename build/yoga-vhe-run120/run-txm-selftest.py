#!/usr/bin/env python3
"""Offline native ARM64 self-test: run Apple's real txm.macosx.release Image4 verifier
against our exact run119 patched j614sap DeviceTree + Apple TSS apticket.j614sap.0.im4m +
Henge os/app/rosetta.dmg.trustcache!"""
import hashlib
import importlib.util
import struct
import subprocess
import sys
from dataclasses import replace
from pathlib import Path

ROOT = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E")
OUT = ROOT / "build/yoga-vhe-run120/txm-selftest"
OUT.mkdir(parents=True, exist_ok=True)

# 1. Extract os/app/rosetta.dmg.trustcache from Henge disk.img.hvsparse
spec = importlib.util.spec_from_file_location("ih", str(ROOT / "tools/inspect-hvsparse.py"))
ih = importlib.util.module_from_spec(spec)
spec.loader.exec_module(ih)

with ih.SparseImageReader(Path("/mnt/d/Mac/disk.img.hvsparse")) as img:
    sec, dguid, parts = ih.parse_gpt(img)
    apfs_part = next(p for p in parts if p["type_guid"].lower() == ih.APFS_PART_TYPE_GUID)
    insp = ih.APFSInspector(img, apfs_part["offset"], apfs_part["size"])
    nx_omap = insp.load_omap(insp.nxsb["omap_oid"])
    pb_blk = insp.read_block(nx_omap[1030][1])
    pb_omap_oid, pb_root_oid = struct.unpack_from("<QQ", pb_blk, 128)
    pb_omap = insp.load_omap(pb_omap_oid)
    root_dir = insp._list_dir(pb_root_oid, pb_omap, 2)
    vg_ino = root_dir["B216175B-3BD5-40B6-94CD-268A7E01556E"]
    c1_ino = insp._list_dir(pb_root_oid, pb_omap, vg_ino)["cryptex1"]
    cur_ino = insp._list_dir(pb_root_oid, pb_omap, c1_ino)["current"]
    cur_dir = insp._list_dir(pb_root_oid, pb_omap, cur_ino)
    for name in ("os.dmg.trustcache", "app.dmg.trustcache", "rosetta.dmg.trustcache"):
        ino = cur_dir[name]
        sz = 0
        pblk = 0
        for k, v in insp._btree_entries_virtual(pb_root_oid, pb_omap):
            if len(k) < 8:
                continue
            hdr = struct.unpack_from("<Q", k, 0)[0]
            jt = (hdr >> 60) & 0xF
            oid = hdr & 0x0FFFFFFFFFFFFFFF
            if oid == ino and jt == 3:
                xf_num, _ = struct.unpack_from("<HH", v, 92)
                pos = 96 + xf_num * 4
                for j in range(xf_num):
                    xt, xf, xs = struct.unpack_from("<BBH", v, 96 + j * 4)
                    if xt == 8:
                        sz = struct.unpack_from("<Q", v, pos)[0]
                    pos += (xs + 7) & ~7
            elif oid == ino and jt == 8:
                _, pblk, _ = struct.unpack_from("<QQQ", v, 0)
        data = insp.read_block(pblk)[:sz]
        (OUT / name).write_bytes(data)
        print(f"Extracted {name}: {len(data)} bytes (pblk={pblk})")

# 2. Extract exact run119 DeviceTree blob by building it in-memory
sys.path.insert(0, str(ROOT / "Snapintosh/probes"))
import xnuboot as xb
from devicemodel import ANSBootSpec
from ramdisk import InstalledRootSpec
from trustcache import TrustCacheSpec, parse_v2 as parse_trustcache_v2
import txmnative
import uuid

REGION_BASE = 0x880000000
REGION_SIZE = 32212254720
GUEST_SIZE = 3072 << 20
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
tc_bytes = trustcache_path.read_bytes()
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
    chip_id_boot=replace(xb.GUEST_PROFILE.chip_id_boot, certificate_production_status=True, security_domain=1),
    ans_boot=ANSBootSpec(
        node="/device-tree/arm-io/ans",
        sha256="43645b923a683d11b77df4d7be937841497c222ff5ec388fd2d19822e69564ab",
        sart_node="/device-tree/arm-io/sart-ans",
        sart_sha256="1ebbef5f930cde6338223a6a511a262df9f56cb98aeceb8c5f320c2037141a86",
        disk_sha256="", disk_bytes=WINDOW_BYTES, window=True,
        window_guid=PART4_GUID, window_gpt=(DISK_GUID, ISC_GUID, CONT_GUID),
    ),
    installed_root=InstalledRootSpec(
        payload_sha256="b91042a4574bfafc84b2cfa7891f536a0a28f4d62409f45829d1d1a2a3fe9591",
        payload_bytes=208, component="SystemVolume",
        component_sha256="d9e99a574f9ea902b09c828932154e3396634fc5fbe5e0833e17903cef2cf5ff",
        property_name="system-volume-auth-blob",
        system_uuid=SYS_VOL_UUID, volume_group_uuid=VG_UUID,
        no_protected_data_recipe="/device-tree/osenvironments/darwinos-ramdisk-environment/no-protected-data-access",
        no_sep_firmware_recipe="/device-tree/osenvironments/darwinos-ramdisk-environment/no-sepfw-load-at-boot",
        root_snapshot_name=ROOT_SNAP,
    ),
    trust_cache=TrustCacheSpec(
        filename=str(trustcache_path.resolve()), component="StaticTrustCache",
        member="Firmware/043-70867-635.dmg.aea.trustcache",
        component_sha256="91ed6fbc81cd3eb800a7b96ebd3198e27b4ce1b7c184fb0d9f7f9385c9e51d5f",
        component_sha384="ed765b5912dd36591839407f8d0679e3ec6bad1681414bbaecac11d8213b64728569ce6b77c5b5c85defb950846efb87",
        payload_sha256=hashlib.sha256(tc_bytes).hexdigest(),
        entries=parsed_tc["count"], im4p_type="trst",
    ),
)
xb.HOST_TIMEBASE_HZ = 19200000
xb.FRAMEBUFFER = None
xb.place(REGION_BASE, REGION_SIZE, GUEST_SIZE)
built = xb.build(str(xb.DEFAULT_KERNELCACHE), root_hash=str(roothash_path))
dt_bytes = built["chunks"][xb.DEVICETREE_PA]
(OUT / "dt.bin").write_bytes(dt_bytes)
print(f"Saved run119 exact DeviceTree: {len(dt_bytes)} bytes")

# 3. Build EL2 bridge (verify hash!) and EL0 test bridge (exact same minus cptr_el2 MSR/MRS)
bridge_src = (ROOT / "Snapintosh/tools/txm-image4-bridge.S").read_text()
subprocess.run(["/usr/lib/llvm-18/bin/clang", "--target=aarch64-unknown-none-elf", "-c",
                str(ROOT / "Snapintosh/tools/txm-image4-bridge.S"), "-o", str(OUT / "bridge-el2.o")], check=True)
subprocess.run(["/usr/lib/llvm-18/bin/ld.lld", "-T", str(ROOT / "Snapintosh/tools/txm-image4-bridge.ld"),
                "-o", str(OUT / "bridge-el2.elf"), str(OUT / "bridge-el2.o")], check=True)
subprocess.run(["/usr/lib/llvm-18/bin/llvm-objcopy", "-O", "binary", str(OUT / "bridge-el2.elf"), str(OUT / "bridge-el2.bin")], check=True)
el2_bridge = (OUT / "bridge-el2.bin").read_bytes()
print("EL2 bridge.bin:", len(el2_bridge), "sha256:", hashlib.sha256(el2_bridge).hexdigest(),
      "matches pinned:", hashlib.sha256(el2_bridge).hexdigest() == txmnative.BRIDGE_SHA)

# EL0 version: replace cptr_el2 access with nop so we can run it directly in WSL2 ARM64!
el0_src = bridge_src.replace("mrs x9, cptr_el2", "mov x9, #0").replace("msr cptr_el2, x10", "nop").replace("msr cptr_el2, x9", "nop")
(OUT / "bridge-el0.S").write_text(el0_src)
subprocess.run(["/usr/lib/llvm-18/bin/clang", "--target=aarch64-unknown-none-elf", "-c",
                str(OUT / "bridge-el0.S"), "-o", str(OUT / "bridge-el0.o")], check=True)
subprocess.run(["/usr/lib/llvm-18/bin/ld.lld", "-T", str(ROOT / "Snapintosh/tools/txm-image4-bridge.ld"),
                "-o", str(OUT / "bridge-el0.elf"), str(OUT / "bridge-el0.o")], check=True)
subprocess.run(["/usr/lib/llvm-18/bin/llvm-objcopy", "-O", "binary", str(OUT / "bridge-el0.elf"), str(OUT / "bridge-el0.bin")], check=True)
el0_bridge = (OUT / "bridge-el0.bin").read_bytes()

# Relocate txm.macosx.release to 0x30000000 and append EL0 bridge
raw_txm = (ROOT / "Snapintosh/downloads/j614sap/txm.macosx.release").read_bytes()
flat, _, _ = txmnative.relocate(raw_txm, base=0x30000000, bridge=None)
flat_el0 = bytearray(flat) + el0_bridge
for offset in (0x3d818, 0x3d60c, 0x3d99c):
    disp = 0x100200 - offset
    struct.pack_into("<I", flat_el0, offset, 0x14000000 | ((disp // 4) & 0x3ffffff))
(OUT / "txm-el0-30000000.bin").write_bytes(bytes(flat_el0))

# 4. Compile & run native ARM64 harness calling compat/txm-native.c directly!
harness = r'''
#include <stdio.h>
#include <stdlib.h>
#include <stdint.h>
#include <string.h>
#include <sys/mman.h>
#include "txm-native.h"

static uint8_t *read_file(const char *path, size_t *out_sz) {
    FILE *f = fopen(path, "rb");
    if (!f) { perror(path); exit(2); }
    fseek(f, 0, SEEK_END);
    long n = ftell(f);
    fseek(f, 0, SEEK_SET);
    uint8_t *b = malloc(n);
    if (fread(b, 1, n, f) != (size_t)n) exit(2);
    fclose(f);
    *out_sz = (size_t)n;
    return b;
}

int main(int argc, char **argv) {
    size_t img_sz, dt_sz, man_sz, boot_sz;
    uint8_t *img = read_file(argv[1], &img_sz);
    uint8_t *dt  = read_file(argv[2], &dt_sz);
    uint8_t *man = read_file(argv[3], &man_sz);
    uint8_t *boot_tc = read_file(argv[4], &boot_sz);

    void *code = mmap((void *)0x30000000UL, 0x200000, PROT_READ|PROT_WRITE|PROT_EXEC,
                      MAP_PRIVATE|MAP_ANONYMOUS|MAP_FIXED, -1, 0);
    void *work = mmap((void *)0x31000000UL, TXM_NATIVE_BYTES, PROT_READ|PROT_WRITE,
                      MAP_PRIVATE|MAP_ANONYMOUS|MAP_FIXED, -1, 0);
    if (code == MAP_FAILED || work == MAP_FAILED) { perror("mmap"); return 3; }

    memcpy(code, img, img_sz);
    __builtin___clear_cache((char *)code, (char *)code + img_sz);
    memcpy((uint8_t *)work + TXM_NATIVE_TREE, dt, dt_sz);

    struct txm_native_params p = { (uint64_t)code, (uint64_t)work, TXM_NATIVE_BYTES, dt_sz };
    struct txm_native_state s = {0};
    int rc = txm_native_init(&p, &s, 0, 0);
    printf("txm_native_init: rc=%d phase=%lu status=%#lx panic=(%#lx,%#lx)\n",
           rc, s.phase, s.last_status, s.panic_code, s.panic_arg);
    if (rc != 0) return 4;

    struct txm_native_cache boot = { 0, boot_tc, boot_sz };
    struct txm_native_cache dyn[3];
    uint8_t *dyn_bufs[3];
    unsigned dyn_cnt = 0;

    uint64_t types[3] = { 13, 14, 27 };
    for (int i = 0; i < 3; i++) {
        size_t pay_sz;
        uint8_t *pay = read_file(argv[5 + i], &pay_sz);
        rc = txm_native_stage(&p, &s, pay, pay_sz, man, man_sz);
        printf("  [type %lu] stage rc=%d (pay=%zu man=%zu)\n", types[i], rc, pay_sz, man_sz);
        struct txm_native_result res = {0};
        rc = txm_native_load_caches(&p, &s, types[i], &boot, dyn, dyn_cnt, &res);
        printf("  [type %lu] load_caches rc=%d -> status=%#lx (%s) inner_size=%lu panic=(%#lx,%#lx)\n",
               types[i], rc, res.status, res.status == 1 ? "AUTH PASS!!!" : "AUTH FAIL",
               res.size, s.panic_code, s.panic_arg);
        if (rc == 0 && res.status == 1) {
            dyn_bufs[dyn_cnt] = malloc(res.size);
            memcpy(dyn_bufs[dyn_cnt], res.payload, res.size);
            // Insert newest first
            for (int k = dyn_cnt; k > 0; k--) dyn[k] = dyn[k-1];
            dyn[0] = (struct txm_native_cache){ types[i], dyn_bufs[dyn_cnt], res.size };
            dyn_cnt++;
        }
    }
    return 0;
}
'''
(OUT / "harness.c").write_text(harness)
subprocess.run(["/usr/lib/llvm-18/bin/clang", "-O2", "-I" + str(ROOT / "Snapintosh/compat"),
                str(OUT / "harness.c"), str(ROOT / "Snapintosh/compat/txm-native.c"),
                "-o", str(OUT / "harness")], check=True)
subprocess.run([
    str(OUT / "harness"),
    str(OUT / "txm-el0-30000000.bin"),
    str(OUT / "dt.bin"),
    str(ROOT / "build/yoga-vhe-run120/apticket.j614sap.0.im4m"),
    str(trustcache_path),
    str(OUT / "os.dmg.trustcache"),
    str(OUT / "app.dmg.trustcache"),
    str(OUT / "rosetta.dmg.trustcache"),
], check=True)
