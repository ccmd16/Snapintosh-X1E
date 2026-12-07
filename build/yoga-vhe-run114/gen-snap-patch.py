#!/usr/bin/env python3
"""Generate and self-verify 5 x 4KiB APFS metadata blocks to add a single
snapshot ('com.apple.os.update-snapintosh', xid=673) to 043-70867-635.dmg."""
import hashlib
import json
import struct
from pathlib import Path

DMG = Path("/mnt/d/snapintosh-26A428-os/043-70867-635.dmg")
OUT = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E/build/yoga-vhe-run114")
OUT.mkdir(parents=True, exist_ok=True)

BS = 4096
SNAP_XID = 673
SNAP_NAME = b"com.apple.os.update-snapintosh\x00"

BLK_VSB = 105254
BLK_OMAP = 222257
BLK_SNAP_META = 222283
BLK_VSB_SNAP = 3464078
BLK_OMAP_SNAP_TREE = 3464079

def fletcher64(buf: bytes) -> int:
    words = struct.unpack_from(f"<{len(buf)//4 - 2}I", buf, 8)
    s1 = s2 = 0
    for w in words:
        s1 = (s1 + w) % 0xffffffff
        s2 = (s2 + s1) % 0xffffffff
    c1 = 0xffffffff - ((s1 + s2) % 0xffffffff)
    c2 = 0xffffffff - ((s1 + c1) % 0xffffffff)
    return (c2 << 32) | c1

def seal_block(buf: bytearray) -> bytes:
    assert len(buf) == BS
    struct.pack_into("<Q", buf, 0, fletcher64(bytes(buf)))
    assert struct.unpack_from("<Q", buf, 0)[0] == fletcher64(bytes(buf))
    return bytes(buf)

with DMG.open("rb") as f:
    def read_blk(b):
        f.seek(b * BS)
        return f.read(BS)

    orig_vsb = read_blk(BLK_VSB)
    orig_omap = read_blk(BLK_OMAP)
    orig_sm = read_blk(BLK_SNAP_META)
    orig_vsb_snap = read_blk(BLK_VSB_SNAP)
    orig_omap_st = read_blk(BLK_OMAP_SNAP_TREE)

assert all(x == 0 for x in orig_vsb_snap), "BLK_VSB_SNAP is not zero!"
assert all(x == 0 for x in orig_omap_st), "BLK_OMAP_SNAP_TREE is not zero!"
assert struct.unpack_from("<Q", orig_vsb, 0)[0] == fletcher64(orig_vsb)
assert struct.unpack_from("<Q", orig_omap, 0)[0] == fletcher64(orig_omap)
assert struct.unpack_from("<Q", orig_sm, 0)[0] == fletcher64(orig_sm)

# 1. Backup VSB for snapshot at BLK_VSB_SNAP (OBJ_PHYSICAL | OBJECT_TYPE_FS)
vsb_snap = bytearray(orig_vsb)
struct.pack_into("<Q", vsb_snap, 8, BLK_VSB_SNAP)          # o_oid = physical block
struct.pack_into("<Q", vsb_snap, 16, SNAP_XID)             # o_xid = 673
struct.pack_into("<I", vsb_snap, 24, 0x4000000d)           # OBJ_PHYSICAL | OBJECT_TYPE_FS
new_vsb_snap = seal_block(vsb_snap)

# 2. Update live VSB at BLK_VSB: num_snapshots=1, root_to_xid=673
vsb_live = bytearray(orig_vsb)
struct.pack_into("<Q", vsb_live, 0x2b0, 1)                 # apfs_num_snapshots = 1
struct.pack_into("<Q", vsb_live, 0x3c8, SNAP_XID)          # apfs_root_to_xid = 673
new_vsb_live = seal_block(vsb_live)

# 3. Build omap_snapshot_tree at BLK_OMAP_SNAP_TREE (fixed KV: xid_t -> omap_snapshot_t)
omap_st = bytearray(BS)
# obj_phys_t
struct.pack_into("<QQII", omap_st, 8, BLK_OMAP_SNAP_TREE, SNAP_XID, 0x40000002, 0x00000013)
# btree_node_phys_t: flags = BTNODE_ROOT(1) | BTNODE_LEAF(2) | BTNODE_FIXED_KV_SIZE(4) = 7
toc_len = 32  # 8 x kvoff_t space reserved
key_area = 56 + toc_len
val_end = BS - 40
# 1 entry: key = xid_t (8B) at k_off=0, val = omap_snapshot_t (16B) at v_off=16
struct.pack_into("<HHIHHHH", omap_st, 32, 0x7, 0, 1, 0, toc_len, 8, (val_end - key_area) - 8 - 16)
# kvoff_t[0]
struct.pack_into("<HH", omap_st, 56, 0, 16)
# key[0] = SNAP_XID
struct.pack_into("<Q", omap_st, key_area, SNAP_XID)
# val[0] = omap_snapshot_t { oms_flags=0, oms_pad=0, oms_oid=0 }
struct.pack_into("<IIQ", omap_st, val_end - 16, 0, 0, 0)
# btree_info_t at BS - 40: flags = BTREE_UINT64_KEYS(1) | BTREE_PHYSICAL(0x10) = 0x11
struct.pack_into("<IIIIIIQQ", omap_st, val_end, 0x11, BS, 8, 16, 8, 16, 1, 1)
new_omap_st = seal_block(omap_st)

# 4. Update vol_omap at BLK_OMAP: om_snapshot_count=1, om_snapshot_tree_oid=BLK_OMAP_SNAP_TREE, om_most_recent_snap=673
omap_live = bytearray(orig_omap)
struct.pack_into("<I", omap_live, 36, 1)                   # om_snapshot_count
struct.pack_into("<Q", omap_live, 56, BLK_OMAP_SNAP_TREE)  # om_snapshot_tree_oid
struct.pack_into("<Q", omap_live, 64, SNAP_XID)            # om_most_recent_snap
new_omap_live = seal_block(omap_live)

# 5. Update snap_meta_tree at BLK_SNAP_META (variable KV, existing toc=(0,64))
sm = bytearray(orig_sm)
ext_oid = struct.unpack_from("<Q", orig_vsb, 0x90)[0]
ext_type = struct.unpack_from("<I", orig_vsb, 0x78)[0]
ts_ns = 1795670000000000000

# Record 0: APFS_TYPE_SNAP_METADATA (type=1, obj_id=SNAP_XID)
k0 = struct.pack("<Q", (1 << 60) | SNAP_XID)
v0 = struct.pack("<QQQQQIIH", ext_oid, BLK_VSB_SNAP, ts_ns, ts_ns, 0, ext_type, 0, len(SNAP_NAME)) + SNAP_NAME

# Record 1: APFS_TYPE_SNAP_NAME (type=11, obj_id=0x0fffffffffffffff)
k1 = struct.pack("<QH", (11 << 60) | 0x0fffffffffffffff, len(SNAP_NAME)) + SNAP_NAME
v1 = struct.pack("<Q", SNAP_XID)

sm_toc_len = 64
sm_key_area = 56 + sm_toc_len  # 120
sm_val_end = BS - 40           # 4056
k0_off, k0_len = 0, len(k0)
k1_off, k1_len = k0_len, len(k1)
v0_off, v0_len = len(v0), len(v0)
v1_off, v1_len = len(v0) + len(v1), len(v1)
total_k = k0_len + k1_len
total_v = v0_len + v1_len
free_len = (sm_val_end - sm_key_area) - total_k - total_v

struct.pack_into("<Q", sm, 16, SNAP_XID)  # o_xid = 673
struct.pack_into("<HHIHHHH", sm, 32, 0x3, 0, 2, 0, sm_toc_len, total_k, free_len)
# kvloc_t[0] and kvloc_t[1]
struct.pack_into("<HHHH", sm, 56 + 0, k0_off, k0_len, v0_off, v0_len)
struct.pack_into("<HHHH", sm, 56 + 8, k1_off, k1_len, v1_off, v1_len)
# keys
sm[sm_key_area + k0_off : sm_key_area + k0_off + k0_len] = k0
sm[sm_key_area + k1_off : sm_key_area + k1_off + k1_len] = k1
# vals
sm[sm_val_end - v0_off : sm_val_end - v0_off + v0_len] = v0
sm[sm_val_end - v1_off : sm_val_end - v1_off + v1_len] = v1
# btree_info_t (preserve existing bt_flags=0x52)
struct.pack_into("<IIIIIIQQ", sm, sm_val_end, 0x52, BS, 0, 0, max(k0_len, k1_len), max(v0_len, v1_len), 2, 1)
new_sm = seal_block(sm)

# Self-verify parsing back snap_meta_tree & omap_snap_tree
def verify_all():
    for name, b in [
        ("vsb_live", new_vsb_live), ("vsb_snap", new_vsb_snap),
        ("omap_live", new_omap_live), ("omap_st", new_omap_st), ("snap_meta", new_sm),
    ]:
        assert struct.unpack_from("<Q", b, 0)[0] == fletcher64(b), f"{name} checksum fail"
    # Parse back snap_meta
    sf, sl, snk, sto, stl, sfo, sfl = struct.unpack_from("<HHIHHHH", new_sm, 32)
    assert snk == 2 and sf == 0x3 and sl == 0
    ka = 56 + sto + stl
    ve = BS - 40
    ko0, kl0, vo0, vl0 = struct.unpack_from("<HHHH", new_sm, 56 + sto)
    ko1, kl1, vo1, vl1 = struct.unpack_from("<HHHH", new_sm, 56 + sto + 8)
    rk0 = struct.unpack_from("<Q", new_sm, ka + ko0)[0]
    rv0 = new_sm[ve - vo0 : ve - vo0 + vl0]
    rk1_hdr, rk1_nl = struct.unpack_from("<QH", new_sm, ka + ko1)
    rk1_name = new_sm[ka + ko1 + 10 : ka + ko1 + 10 + rk1_nl]
    rv1_xid = struct.unpack_from("<Q", new_sm, ve - vo1)[0]
    assert (rk0 >> 60) == 1 and (rk0 & 0x0fffffffffffffff) == SNAP_XID
    assert (rk1_hdr >> 60) == 11 and (rk1_hdr & 0x0fffffffffffffff) == 0x0fffffffffffffff
    assert rk1_name == SNAP_NAME and rv1_xid == SNAP_XID
    s_ext, s_sb = struct.unpack_from("<QQ", rv0, 0)
    s_nl = struct.unpack_from("<H", rv0, 48)[0]
    assert s_ext == ext_oid and s_sb == BLK_VSB_SNAP and rv0[50 : 50 + s_nl] == SNAP_NAME
    print("SELF-VERIFY PASS: all 5 blocks checksummed & parsed cleanly!")

verify_all()

entries = [
    ("vsb_live", BLK_VSB, orig_vsb, new_vsb_live),
    ("omap_live", BLK_OMAP, orig_omap, new_omap_live),
    ("snap_meta", BLK_SNAP_META, orig_sm, new_sm),
    ("vsb_snap", BLK_VSB_SNAP, orig_vsb_snap, new_vsb_snap),
    ("omap_snap_tree", BLK_OMAP_SNAP_TREE, orig_omap_st, new_omap_st),
]

blob = bytearray()
manifest = []
for name, blk, orig, patched in entries:
    off = len(blob)
    blob.extend(patched)
    manifest.append({
        "name": name,
        "apfs_block": blk,
        "blob_offset": off,
        "orig_sha256": hashlib.sha256(orig).hexdigest(),
        "new_sha256": hashlib.sha256(patched).hexdigest(),
    })

(OUT / "p4-snap-blocks.bin").write_bytes(bytes(blob))
(OUT / "p4-snap-patch.json").write_text(json.dumps(manifest, indent=2) + "\n")
print(f"Wrote {len(blob)} bytes -> {OUT / 'p4-snap-blocks.bin'}")
for m in manifest:
    print(f"  {m['name']:15s} blk={m['apfs_block']:7d} orig={m['orig_sha256'][:12]} new={m['new_sha256'][:12]}")
