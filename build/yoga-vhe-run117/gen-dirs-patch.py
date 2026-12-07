#!/usr/bin/env python3
"""Generate and self-verify 4 x 4KiB APFS blocks to populate:
- Preboot (disk2s2): /20ED2DC7-B9F5-4DD3-8EE9-C6EF9AD3AD5A
- Macintosh HD - Data (disk2s3): /private, /private/var, /private/tmp, /Users, /Library, /Applications, /Volumes
Verifies APFS CRC32C directory hash against Apple's native 'root' and 'private-dir' records."""
import hashlib
import json
import struct
from pathlib import Path

RUN116 = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E/build/yoga-vhe-run116")
OUT = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E/build/yoga-vhe-run117")
OUT.mkdir(parents=True, exist_ok=True)

BS = 4096
XID = 673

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

# APFS CRC32C (Castagnoli 0x82f63b78) over UTF-32LE lowercased (case-insensitive) name without NUL
def crc32c_apfs(name: str, case_insensitive: bool = True) -> int:
    s = name.lower() if case_insensitive else name
    data = s.encode("utf-32-le")
    crc = 0xffffffff
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ (0x82f63b78 if (crc & 1) else 0)
    # APFS does NOT final-invert CRC32C; uses low 22 bits shifted left by 10 | name_len (with NUL)
    name_len = len(name.encode("utf-8")) + 1
    return ((crc & 0x3fffff) << 10) | (name_len & 0x3ff)

# Self-test against Apple native isc-xart.apfs records!
assert crc32c_apfs("private-dir") == 0xaca68c0c, f"got {crc32c_apfs('private-dir'):#x}"
assert crc32c_apfs("root") == 0xb671e405, f"got {crc32c_apfs('root'):#x}"
print("APFS CRC32C hash self-test PASS (matches Apple native 'private-dir' & 'root' bit-for-bit!)")

# Load current Preboot & Data blocks from run116
r116_manifest = {m["name"]: m for m in json.loads((RUN116 / "p4-volumes-patch.json").read_text())}
r116_blob = (RUN116 / "p4-volumes-blocks.bin").read_bytes()
def get_r116(name):
    off = r116_manifest[name]["blob_offset"]
    return r116_blob[off : off + BS]

def parse_btree_records(rt: bytes):
    sf, sl, snk, sto, stl = struct.unpack_from("<HHIHH", rt, 32)
    ka = 56 + sto + stl
    ve = BS - 40
    recs = []
    for i in range(snk):
        ko, kl, vo, vl = struct.unpack_from("<HHHH", rt, 56 + sto + i * 8)
        recs.append((rt[ka + ko : ka + ko + kl], rt[ve - vo : ve - vo + vl]))
    return recs

def make_dir_inode(orig_root_inode_val: bytes, parent_id: int, ino: int, nchildren: int) -> bytes:
    v = bytearray(orig_root_inode_val)
    # j_inode_val_t:
    # 0x00: parent_id(8), 0x08: private_id(8), 0x10..0x2f: timestamps(32)
    # 0x30: internal_flags(8), 0x38: nchildren(4), 0x3c: default_protection_class(4)
    # 0x40: write_gen_cnt(4), 0x44: bsd_flags(4), 0x48: owner(4), 0x4c: group(4)
    # 0x50: mode(2)=0x41ed (040755), 0x52: pad1(2), 0x54: uncompressed_size(8)
    # 0x5c: xfields (keep empty xf_blob: num_exts=0, used_data=0 -> total 92 bytes!)
    struct.pack_into("<QQ", v, 0x00, parent_id, ino)
    struct.pack_into("<I", v, 0x38, nchildren)
    struct.pack_into("<H", v, 0x50, 0x41ed)  # S_IFDIR | 0755
    return bytes(v[:92])  # strip root's xfield (INO_EXT_TYPE_NAME "root") so subdirs are clean

def apfs_key_sort_tuple(k: bytes):
    hdr = struct.unpack_from("<Q", k, 0)[0]
    otype = hdr >> 60
    oid = hdr & 0x0fffffffffffffff
    if otype == 9:  # DREC_HASHED: compare oid, type, hash (upper 22 bits), name
        nlh = struct.unpack_from("<I", k, 8)[0]
        h22 = (nlh >> 10) & 0x3fffff
        name = k[12:].rstrip(b"\x00").lower()
        return (oid, otype, h22, name)
    return (oid, otype, 0, b"")

def add_dirs_to_volume(vsb_orig: bytes, rt_orig: bytes, dirs: list[tuple[int, int, str]]):
    """dirs: list of (parent_ino, new_ino, name)"""
    recs = parse_btree_records(rt_orig)
    # Find template root inode (oid=2, type=3) and template drec val (type=9)
    root_ino_idx = None
    tpl_drec_val = None
    for idx, (k, v) in enumerate(recs):
        hdr = struct.unpack_from("<Q", k, 0)[0]
        if (hdr >> 60) == 3 and (hdr & 0x0fffffffffffffff) == 2:
            root_ino_idx = idx
        if (hdr >> 60) == 9 and tpl_drec_val is None:
            tpl_drec_val = v
    assert root_ino_idx is not None and tpl_drec_val is not None

    # Count children per parent
    child_cnt = {}
    for parent_ino, new_ino, name in dirs:
        child_cnt[parent_ino] = child_cnt.get(parent_ino, 0) + 1

    # Update root inode (ino=2) nchildren
    rk, rv = recs[root_ino_idx]
    rv_mod = bytearray(rv)
    cur_nc = struct.unpack_from("<I", rv_mod, 0x38)[0]
    struct.pack_into("<I", rv_mod, 0x38, cur_nc + child_cnt.get(2, 0))
    recs[root_ino_idx] = (rk, bytes(rv_mod))

    # Add new dir inodes and drecs
    for parent_ino, new_ino, name in dirs:
        # Inode record (type=3, oid=new_ino)
        ik = struct.pack("<Q", (3 << 60) | new_ino)
        iv = make_dir_inode(rv, parent_ino, new_ino, child_cnt.get(new_ino, 0))
        recs.append((ik, iv))
        # Drec record (type=9, oid=parent_ino)
        nlh = crc32c_apfs(name, case_insensitive=True)
        name_b = name.encode("utf-8") + b"\x00"
        dk = struct.pack("<QI", (9 << 60) | parent_ino, nlh) + name_b
        dv = bytearray(tpl_drec_val)
        struct.pack_into("<Q", dv, 0, new_ino)  # file_id = new_ino
        struct.pack_into("<H", dv, 16, 4)       # flags = DT_DIR (4)
        recs.append((dk, bytes(dv)))

    recs.sort(key=lambda kv: apfs_key_sort_tuple(kv[0]))

    # Rebuild root_tree leaf block cleanly
    rt = bytearray(rt_orig)
    toc_len = max(128, ((len(recs) * 8 + 63) // 64) * 64)
    ka = 56 + toc_len
    ve = BS - 40
    rt[56:ve] = bytes(ve - 56)
    k_cur = 0
    v_cur = 0
    max_k = 0
    max_v = 0
    for i, (k, v) in enumerate(recs):
        kl, vl = len(k), len(v)
        max_k = max(max_k, kl)
        max_v = max(max_v, vl)
        v_cur += vl
        struct.pack_into("<HHHH", rt, 56 + i * 8, k_cur, kl, v_cur, vl)
        rt[ka + k_cur : ka + k_cur + kl] = k
        rt[ve - v_cur : ve - v_cur + vl] = v
        k_cur += kl
    free_len = (ve - ka) - k_cur - v_cur
    assert free_len > 0, "root_tree overflow!"
    struct.pack_into("<HHIHHHH", rt, 32, 0x3, 0, len(recs), 0, toc_len, k_cur, free_len)
    bi = list(struct.unpack_from("<IIIIIIQQ", rt, ve))
    bi[4] = max(bi[4], max_k)
    bi[5] = max(bi[5], max_v)
    bi[6] = len(recs)
    struct.pack_into("<IIIIIIQQ", rt, ve, *bi)
    new_rt = seal(rt)

    # Update VSB: apfs_next_obj_id (+0xb0), apfs_num_directories (+0xc0)
    vsb = bytearray(vsb_orig)
    max_ino = max(new_ino for _, new_ino, _ in dirs)
    cur_next = struct.unpack_from("<Q", vsb, 0xb0)[0]
    struct.pack_into("<Q", vsb, 0xb0, max(cur_next, max_ino + 1))
    cur_dirs = struct.unpack_from("<Q", vsb, 0xc0)[0]
    struct.pack_into("<Q", vsb, 0xc0, cur_dirs + len(dirs))
    new_vsb = seal(vsb)

    return new_vsb, new_rt

preboot_vsb_orig = get_r116("Preboot_vsb")
preboot_rt_orig = get_r116("Preboot_rt")
new_pb_vsb, new_pb_rt = add_dirs_to_volume(preboot_vsb_orig, preboot_rt_orig, [
    (2, 16, "20ED2DC7-B9F5-4DD3-8EE9-C6EF9AD3AD5A"),
    (16, 17, "System"),
    (17, 18, "Library"),
    (18, 19, "Caches"),
    (19, 20, "com.apple.dyld"),
    (16, 21, "cryptex1"),
    (16, 22, "var"),
    (22, 23, "db"),
])

data_vsb_orig = get_r116("Macintosh HD - Data_vsb")
data_rt_orig = get_r116("Macintosh HD - Data_rt")
new_da_vsb, new_da_rt = add_dirs_to_volume(data_vsb_orig, data_rt_orig, [
    (2, 16, "private"),
    (16, 17, "var"),
    (16, 18, "tmp"),
    (2, 19, "Users"),
    (2, 20, "Library"),
    (2, 21, "Applications"),
    (2, 22, "Volumes"),
])

entries = [
    ("Preboot_vsb", 3464048, preboot_vsb_orig, new_pb_vsb),
    ("Preboot_rt", 3464051, preboot_rt_orig, new_pb_rt),
    ("Data_vsb", 3464054, data_vsb_orig, new_da_vsb),
    ("Data_rt", 3464057, data_rt_orig, new_da_rt),
]

blob = bytearray()
manifest = []
for name, blk, orig, patched in entries:
    assert struct.unpack_from("<Q", patched, 0)[0] == fletcher64(patched)
    off = len(blob)
    blob.extend(patched)
    manifest.append({
        "name": name,
        "apfs_block": blk,
        "blob_offset": off,
        "orig_sha256": hashlib.sha256(orig).hexdigest(),
        "new_sha256": hashlib.sha256(patched).hexdigest(),
    })

(OUT / "p4-dirs-blocks.bin").write_bytes(bytes(blob))
(OUT / "p4-dirs-patch.json").write_text(json.dumps(manifest, indent=2) + "\n")
print(f"SELF-VERIFY PASS: wrote 4 blocks ({len(blob)} bytes) -> {OUT / 'p4-dirs-blocks.bin'}")
