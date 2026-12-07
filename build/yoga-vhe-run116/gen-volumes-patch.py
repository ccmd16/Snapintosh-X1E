#!/usr/bin/env python3
"""Generate and self-verify 23 x 4KiB APFS metadata blocks to add Preboot (0x10),
Data (0x40), and VM (0x8) volumes to Disk 1 Partition 4's APFS container, and bind
Macintosh HD + Data into volume group 20ED2DC7-B9F5-4DD3-8EE9-C6EF9AD3AD5A."""
import hashlib
import json
import struct
import uuid
from pathlib import Path

DMG = Path("/mnt/d/snapintosh-26A428-os/043-70867-635.dmg")
ISC = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E/build/yoga-vhe-run62/isc-xart.apfs")
RUN114 = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E/build/yoga-vhe-run114")
OUT = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E/build/yoga-vhe-run116")
OUT.mkdir(parents=True, exist_ok=True)

BS = 4096
XID = 673
VG_UUID = uuid.UUID("20ED2DC7-B9F5-4DD3-8EE9-C6EF9AD3AD5A").bytes

def fletcher64(buf: bytes) -> int:
    words = struct.unpack_from(f"<{len(buf)//4 - 2}I", buf, 8)
    s1 = s2 = 0
    for w in words:
        s1 = (s1 + w) % 0xffffffff
        s2 = (s2 + s1) % 0xffffffff
    c1 = 0xffffffff - ((s1 + s2) % 0xffffffff)
    c2 = 0xffffffff - ((s1 + c1) % 0xffffffff)
    return (c2 << 32) | c1

def seal(buf: bytearray) -> bytes:
    assert len(buf) == BS
    struct.pack_into("<Q", buf, 0, fletcher64(bytes(buf)))
    assert struct.unpack_from("<Q", buf, 0)[0] == fletcher64(bytes(buf))
    return bytes(buf)

# Load 6-block empty volume template from Apple-native isc-xart.apfs (blocks 20002..20007)
with ISC.open("rb") as f:
    def r_isc(b):
        f.seek(b * BS)
        return f.read(BS)
    tpl_vsb = r_isc(20002)
    tpl_om = r_isc(20003)
    tpl_omt = r_isc(20004)
    tpl_rt = r_isc(20005)
    tpl_ext = r_isc(20006)
    tpl_sm = r_isc(20007)

# Load current Partition 4 blocks (incorporating run114's snapshot patch for blocks 105254 & 3464078)
run114_manifest = {m["name"]: m for m in json.loads((RUN114 / "p4-snap-patch.json").read_text())}
run114_blob = (RUN114 / "p4-snap-blocks.bin").read_bytes()
def get_r114(name):
    off = run114_manifest[name]["blob_offset"]
    return run114_blob[off : off + BS]

with DMG.open("rb") as f:
    def r_dmg(b):
        f.seek(b * BS)
        return f.read(BS)
    orig_nx0 = r_dmg(0)
    orig_nx_cur = r_dmg(3464083)
    orig_nx_omt = r_dmg(105256)
    zero_blk = bytes(BS)
    for b in range(3464048, 3464066):
        assert r_dmg(b) == zero_blk, f"Block {b} is not zero!"

orig_vsb_live = get_r114("vsb_live")
orig_vsb_snap = get_r114("vsb_snap")

def make_empty_volume(fs_index, vol_oid, base_blk, name_str, role, vol_uuid, vg_bytes):
    b_vsb = base_blk + 0
    b_om = base_blk + 1
    b_omt = base_blk + 2
    b_rt = base_blk + 3
    b_ext = base_blk + 4
    b_sm = base_blk + 5
    rt_oid = 1027  # virtual oid inside this volume's own omap

    # 1. root_tree (virtual oid=1027, xid=XID)
    rt = bytearray(tpl_rt)
    struct.pack_into("<QQ", rt, 8, rt_oid, XID)
    new_rt = seal(rt)

    # 2. vol_omap_tree (physical blk=b_omt)
    omt = bytearray(tpl_omt)
    struct.pack_into("<QQ", omt, 8, b_omt, XID)
    # Single entry: key=(rt_oid, XID) -> val=(flags=0, size=4096, paddr=b_rt)
    sf, sl, snk, sto, stl = struct.unpack_from("<HHIHH", omt, 32)
    assert snk == 1 and (sf & 4)
    ko, vo = struct.unpack_from("<HH", omt, 56 + sto)
    struct.pack_into("<QQ", omt, 56 + sto + stl + ko, rt_oid, XID)
    struct.pack_into("<IIQ", omt, BS - 40 - vo, 0, BS, b_rt)
    new_omt = seal(omt)

    # 3. vol_omap (physical blk=b_om)
    om = bytearray(tpl_om)
    struct.pack_into("<QQ", om, 8, b_om, XID)
    struct.pack_into("<Q", om, 48, b_omt)  # om_tree_oid
    new_om = seal(om)

    # 4. extentref_tree (physical blk=b_ext)
    ext = bytearray(tpl_ext)
    struct.pack_into("<QQ", ext, 8, b_ext, XID)
    new_ext = seal(ext)

    # 5. snap_meta_tree (physical blk=b_sm)
    sm = bytearray(tpl_sm)
    struct.pack_into("<QQ", sm, 8, b_sm, XID)
    new_sm = seal(sm)

    # 6. VSB (virtual oid=vol_oid, xid=XID)
    vsb = bytearray(tpl_vsb)
    struct.pack_into("<QQ", vsb, 8, vol_oid, XID)
    struct.pack_into("<I", vsb, 0x24, fs_index)
    struct.pack_into("<Q", vsb, 0x80, b_om)
    struct.pack_into("<Q", vsb, 0x88, rt_oid)
    struct.pack_into("<Q", vsb, 0x90, b_ext)
    struct.pack_into("<Q", vsb, 0x98, b_sm)
    vsb[0xf0:0x100] = vol_uuid.bytes
    name_b = name_str.encode("utf-8") + b"\x00"
    vsb[0x2c0:0x3c0] = name_b + bytes(256 - len(name_b))
    struct.pack_into("<H", vsb, 0x3c4, role)
    vsb[0x3f0:0x400] = vg_bytes
    new_vsb = seal(vsb)

    return [
        (f"{name_str}_vsb", b_vsb, zero_blk, new_vsb),
        (f"{name_str}_om", b_om, zero_blk, new_om),
        (f"{name_str}_omt", b_omt, zero_blk, new_omt),
        (f"{name_str}_rt", b_rt, zero_blk, new_rt),
        (f"{name_str}_ext", b_ext, zero_blk, new_ext),
        (f"{name_str}_sm", b_sm, zero_blk, new_sm),
    ]

entries = []
entries += make_empty_volume(
    1, 1027, 3464048, "Preboot", 0x10,
    uuid.uuid5(uuid.NAMESPACE_URL, "snapintosh://yoga-j614s-p4/preboot"), bytes(16)
)
entries += make_empty_volume(
    2, 1028, 3464054, "Macintosh HD - Data", 0x40,
    uuid.uuid5(uuid.NAMESPACE_URL, "snapintosh://yoga-j614s-p4/data"), VG_UUID
)
entries += make_empty_volume(
    3, 1029, 3464060, "VM", 0x8,
    uuid.uuid5(uuid.NAMESPACE_URL, "snapintosh://yoga-j614s-p4/vm"), bytes(16)
)

# Update Macintosh HD live & snap VSB with volume_group_id = VG_UUID
vsb_live = bytearray(orig_vsb_live)
vsb_live[0x3f0:0x400] = VG_UUID
new_vsb_live = seal(vsb_live)

vsb_snap = bytearray(orig_vsb_snap)
vsb_snap[0x3f0:0x400] = VG_UUID
new_vsb_snap = seal(vsb_snap)

# Update NX0 (blk 0) & NX_CUR (blk 3464083): nx_fs_oid[0..3] = (1026, 1027, 1028, 1029)
def patch_nx(orig_nx):
    b = bytearray(orig_nx)
    struct.pack_into("<4Q", b, 184, 1026, 1027, 1028, 1029)
    return seal(b)

new_nx0 = patch_nx(orig_nx0)
new_nx_cur = patch_nx(orig_nx_cur)

# Update NX_OMAP_TREE (blk 105256): 4 fixed-size KV entries (1026..1029)
omt = bytearray(orig_nx_omt)
sf, sl, snk, sto, stl, sfo, sfl = struct.unpack_from("<HHIHHHH", omt, 32)
assert snk == 1 and sf == 0x7 and sl == 0
ka = 56 + sto + stl
ve = BS - 40
# Verify existing entry 0 is (1026, 673 -> 105254)
ko0, vo0 = struct.unpack_from("<HH", omt, 56 + sto)
assert struct.unpack_from("<QQ", omt, ka + ko0) == (1026, XID)
assert struct.unpack_from("<IIQ", omt, ve - vo0) == (0, BS, 105254)

vols_map = [
    (1026, XID, 105254),
    (1027, XID, 3464048),
    (1028, XID, 3464054),
    (1029, XID, 3464060),
]
# Rewrite TOC + keys + vals cleanly
omt[56 + sto : 56 + sto + stl] = bytes(stl)
omt[ka : ve] = bytes(ve - ka)
for idx, (oid, xid, paddr) in enumerate(vols_map):
    k_off = idx * 16
    v_off = (idx + 1) * 16
    struct.pack_into("<HH", omt, 56 + sto + idx * 4, k_off, v_off)
    struct.pack_into("<QQ", omt, ka + k_off, oid, xid)
    struct.pack_into("<IIQ", omt, ve - v_off, 0, BS, paddr)
total_k = 4 * 16
total_v = 4 * 16
struct.pack_into("<HHIHHHH", omt, 32, 0x7, 0, 4, sto, stl, total_k, (ve - ka) - total_k - total_v)
# Update btree_info_t key_count = 4
bi = list(struct.unpack_from("<IIIIIIQQ", omt, ve))
bi[6] = 4  # bt_key_count
struct.pack_into("<IIIIIIQQ", omt, ve, *bi)
new_nx_omt = seal(omt)

entries += [
    ("vsb_live_vg", 105254, orig_vsb_live, new_vsb_live),
    ("vsb_snap_vg", 3464078, orig_vsb_snap, new_vsb_snap),
    ("nx0", 0, orig_nx0, new_nx0),
    ("nx_cur", 3464083, orig_nx_cur, new_nx_cur),
    ("nx_omap_tree", 105256, orig_nx_omt, new_nx_omt),
]

# Self-verify all 23 blocks
blob = bytearray()
manifest = []
for name, blk, orig, patched in entries:
    assert struct.unpack_from("<Q", patched, 0)[0] == fletcher64(patched), f"{name} cksum fail"
    off = len(blob)
    blob.extend(patched)
    manifest.append({
        "name": name,
        "apfs_block": blk,
        "blob_offset": off,
        "orig_sha256": hashlib.sha256(orig).hexdigest(),
        "new_sha256": hashlib.sha256(patched).hexdigest(),
    })

(OUT / "p4-volumes-blocks.bin").write_bytes(bytes(blob))
(OUT / "p4-volumes-patch.json").write_text(json.dumps(manifest, indent=2) + "\n")
print(f"SELF-VERIFY PASS: wrote {len(entries)} blocks ({len(blob)} bytes) -> {OUT / 'p4-volumes-blocks.bin'}")
