#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Generate a surgical 3-block (12 KiB) APFS patch on Preboot:
  - Replace Preboot/<VG>/cryptex1/current/apticket.vma2macosap.im4m (ino=61, phys_blk=491527)
    with official Apple TSS-signed apticket.j614sap.0.im4m (3430 bytes).
  - Updates data block 491527, INODE leaf 242086 (DSTREAM size + NAME), and DIR_REC leaf 242088
    (hashed key + TOC re-sort + parent-boundary check + Fletcher-64 checksums).
"""
import importlib.util
import json
import struct
from pathlib import Path

ROOT = Path("/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E")
HV_PATH = Path("/mnt/d/Mac/disk.img.hvsparse")
TICKET_PATH = ROOT / "build/yoga-vhe-run120/apticket.j614sap.0.im4m"
OUT_DIR = ROOT / "build/yoga-vhe-run120"

OLD_NAME = "apticket.vma2macosap.im4m"
NEW_NAME = "apticket.j614sap.0.im4m"
DATA_PADDR = 491527
INODE_LEAF_PADDR = 242086
DREC_LEAF_PADDR = 242088


def fletcher64(blk: bytes) -> int:
    """Standard APFS Fletcher-64 over blk[8:]."""
    s1 = 0
    s2 = 0
    for (w,) in struct.iter_unpack("<I", blk[8:]):
        s1 = (s1 + w) % 0xFFFFFFFF
        s2 = (s2 + s1) % 0xFFFFFFFF
    c1 = 0xFFFFFFFF - ((s1 + s2) % 0xFFFFFFFF)
    c2 = 0xFFFFFFFF - ((s1 + c1) % 0xFFFFFFFF)
    return (c2 << 32) | c1


def crc32c_apfs_hash(name: str, case_insensitive: bool = True) -> int:
    """APFS UTF-32LE CRC32C 22-bit hash (polynomial 0x82F63B78, no NUL, no final invert)."""
    s = name.lower() if case_insensitive else name
    data = s.encode("utf-32-le")
    crc = 0xFFFFFFFF
    for b in data:
        crc ^= b
        for _ in range(8):
            crc = (crc >> 1) ^ (0x82F63B78 if (crc & 1) else 0)
    return (crc & 0x3FFFFF)


def apfs_key_sort_tuple(k: bytes):
    """APFS j_key_t comparison order for leaf sorting."""
    hdr = struct.unpack_from("<Q", k, 0)[0]
    oid = hdr & 0x0FFFFFFFFFFFFFFF
    jtype = (hdr >> 60) & 0xF
    if jtype == 9 and len(k) >= 12:  # DREC_HASHED
        nl_h = struct.unpack_from("<I", k, 8)[0]
        h = nl_h >> 10
        nl = nl_h & 0x3FF
        name = k[12 : 12 + nl]
        return (oid, jtype, h, name)
    return (oid, jtype, k[8:])


def verify_fletcher(name: str, blk: bytes):
    stored = struct.unpack_from("<Q", blk, 0)[0]
    calc = fletcher64(blk)
    assert stored == calc, f"{name}: Fletcher64 mismatch stored={stored:#x} calc={calc:#x}"


def main():
    # Self-verify CRC32C against real on-disk hash 0xc1103 for apticket.vma2macosap.im4m!
    old_h = crc32c_apfs_hash(OLD_NAME)
    assert old_h == 0xC1103, f"CRC32C mismatch for {OLD_NAME}: got {old_h:#x}, expected 0xc1103"
    new_h = crc32c_apfs_hash(NEW_NAME)
    print(f"CRC32C verified: {OLD_NAME} -> {old_h:#x} (matches on-disk), {NEW_NAME} -> {new_h:#x}")

    ticket = TICKET_PATH.read_bytes()
    assert 0 < len(ticket) <= 4096, f"Unexpected ticket size {len(ticket)}"
    print(f"Loaded Apple TSS ticket: {len(ticket)} bytes")

    spec = importlib.util.spec_from_file_location("ih", str(ROOT / "tools/inspect-hvsparse.py"))
    ih = importlib.util.module_from_spec(spec)
    spec.loader.exec_module(ih)

    with ih.SparseImageReader(HV_PATH) as img:
        sec, dguid, parts = ih.parse_gpt(img)
        apfs_part = next(p for p in parts if p["type_guid"].lower() == ih.APFS_PART_TYPE_GUID)
        insp = ih.APFSInspector(img, apfs_part["offset"], apfs_part["size"])

        blk_inode = bytearray(insp.read_block(INODE_LEAF_PADDR))
        blk_drec = bytearray(insp.read_block(DREC_LEAF_PADDR))

    verify_fletcher("orig_inode_leaf", bytes(blk_inode))
    verify_fletcher("orig_drec_leaf", bytes(blk_drec))

    # --- 1. Data block 491527 ---
    blk_data = bytearray(4096)
    blk_data[: len(ticket)] = ticket

    # --- 2. Update INODE leaf 242086 (ino=61, idx=34) ---
    flags, level, nkeys = struct.unpack_from("<HHI", blk_inode, 32)
    toc_off, toc_len, _, _ = struct.unpack_from("<HHHH", blk_inode, 40)
    toc_base = 56 + toc_off
    key_area = toc_base + toc_len
    val_end = 4096 - (40 if (flags & 1) else 0)
    found_ino = False
    for i in range(nkeys):
        k_off, k_len, v_off, v_len = struct.unpack_from("<HHHH", blk_inode, toc_base + i * 8)
        hdr = struct.unpack_from("<Q", blk_inode, key_area + k_off)[0]
        if ((hdr >> 60) & 0xF) == 3 and (hdr & 0x0FFFFFFFFFFFFFFF) == 61:
            v_start = val_end - v_off
            xf_num, xf_used = struct.unpack_from("<HH", blk_inode, v_start + 92)
            assert xf_num == 2, f"Expected 2 xfields, got {xf_num}"
            xt0, xf0, xs0 = struct.unpack_from("<BBH", blk_inode, v_start + 96)
            xt1, xf1, xs1 = struct.unpack_from("<BBH", blk_inode, v_start + 100)
            assert xt0 == 4 and xt1 == 8 and xs1 == 40
            # Read original DSTREAM at aligned offset after old NAME
            old_dstream_off = v_start + 96 + 8 + ((xs0 + 7) & ~7)
            dstream = bytearray(blk_inode[old_dstream_off : old_dstream_off + 40])
            struct.pack_into("<Q", dstream, 0, len(ticket))   # size
            struct.pack_into("<Q", dstream, 24, len(ticket))  # total_bytes_written

            new_nb = NEW_NAME.encode("utf-8") + b"\x00"
            new_xs0 = len(new_nb)
            new_xs0_aligned = (new_xs0 + 7) & ~7
            new_xf_used = new_xs0_aligned + 40
            # Rewrite xfield header + NAME + tightly packed 8-byte-aligned DSTREAM
            struct.pack_into("<HH", blk_inode, v_start + 92, 2, new_xf_used)
            struct.pack_into("<BBH", blk_inode, v_start + 96, xt0, xf0, new_xs0)
            struct.pack_into("<BBH", blk_inode, v_start + 100, xt1, xf1, 40)
            name_off = v_start + 104
            blk_inode[name_off : name_off + new_xs0_aligned] = new_nb.ljust(new_xs0_aligned, b"\x00")
            new_dstream_off = name_off + new_xs0_aligned
            blk_inode[new_dstream_off : new_dstream_off + 40] = dstream
            # Zero any trailing freed bytes and update v_len in TOC
            new_v_len = 104 + new_xf_used
            if new_v_len < v_len:
                blk_inode[v_start + new_v_len : v_start + v_len] = b"\x00" * (v_len - new_v_len)
                struct.pack_into("<H", blk_inode, toc_base + i * 8 + 6, new_v_len)

            # Strict round-trip xfield decode verification!
            v_chk = bytes(blk_inode[v_start : v_start + new_v_len])
            cn, cu = struct.unpack_from("<HH", v_chk, 92)
            assert cn == 2 and cu == new_xf_used
            cpos = 96 + cn * 4
            c_name = None
            c_sz = None
            for cj in range(cn):
                cxt, cxf, cxs = struct.unpack_from("<BBH", v_chk, 96 + cj * 4)
                cdata = v_chk[cpos : cpos + cxs]
                if cxt == 4:
                    c_name = cdata
                elif cxt == 8:
                    c_sz, c_alloc = struct.unpack_from("<QQ", cdata, 0)
                    assert c_alloc == 4096
                cpos += (cxs + 7) & ~7
            assert c_name == new_nb, f"Round-trip NAME mismatch: {c_name!r}"
            assert c_sz == len(ticket), f"Round-trip DSTREAM size mismatch: {c_sz} != {len(ticket)}"
            print(f"INODE xfield round-trip PASS: NAME={c_name!r}, DSTREAM.size={c_sz}, alloced=4096")
            found_ino = True
            break
    assert found_ino, "Did not find ino=61 in INODE leaf!"
    struct.pack_into("<Q", blk_inode, 0, fletcher64(bytes(blk_inode)))
    verify_fletcher("patched_inode_leaf", bytes(blk_inode))

    # --- 3. Update DIR_REC leaf 242088 (cur_ino=49, rename + re-sort TOC) ---
    flags, level, nkeys = struct.unpack_from("<HHI", blk_drec, 32)
    toc_off, toc_len, _, _ = struct.unpack_from("<HHHH", blk_drec, 40)
    toc_base = 56 + toc_off
    key_area = toc_base + toc_len
    val_end = 4096 - (40 if (flags & 1) else 0)

    entries = []
    found_drec = False
    for i in range(nkeys):
        k_off, k_len, v_off, v_len = struct.unpack_from("<HHHH", blk_drec, toc_base + i * 8)
        k = bytes(blk_drec[key_area + k_off : key_area + k_off + k_len])
        hdr = struct.unpack_from("<Q", k, 0)[0]
        if ((hdr >> 60) & 0xF) == 9 and (hdr & 0x0FFFFFFFFFFFFFFF) == 49 and OLD_NAME.encode() in k:
            new_nb = NEW_NAME.encode("utf-8") + b"\x00"
            new_nl_h = (new_h << 10) | len(new_nb)
            new_k = struct.pack("<QI", hdr, new_nl_h) + new_nb
            assert len(new_k) <= k_len
            blk_drec[key_area + k_off : key_area + k_off + k_len] = new_k.ljust(k_len, b"\x00")
            k_len = len(new_k)
            k = new_k
            found_drec = True
        entries.append((apfs_key_sort_tuple(k), k_off, k_len, v_off, v_len))
    assert found_drec, "Did not find OLD_NAME DREC in leaf!"

    # Remember original first/last keys to confirm we didn't cross parent boundary!
    orig_first = entries[0][0]
    orig_last = entries[-1][0]
    entries.sort(key=lambda e: e[0])
    assert entries[0][0] == orig_first and entries[-1][0] == orig_last, (
        "Leaf boundary changed! Would need parent index update."
    )
    for i, (_sk, k_off, k_len, v_off, v_len) in enumerate(entries):
        struct.pack_into("<HHHH", blk_drec, toc_base + i * 8, k_off, k_len, v_off, v_len)
    struct.pack_into("<Q", blk_drec, 0, fletcher64(bytes(blk_drec)))
    verify_fletcher("patched_drec_leaf", bytes(blk_drec))

    # Write 3-block patch bundle (json manifest + raw 12 KiB bin)
    patch_bin = OUT_DIR / "p4-apticket-patch.bin"
    patch_bin.write_bytes(bytes(blk_data) + bytes(blk_inode) + bytes(blk_drec))
    patch_meta = {
        "description": "Replace Preboot apticket.vma2macosap.im4m with Apple TSS apticket.j614sap.0.im4m",
        "ticket_bytes": len(ticket),
        "blocks": [
            {"name": "data", "apfs_paddr": DATA_PADDR, "patch_off": 0, "size": 4096},
            {"name": "inode_leaf", "apfs_paddr": INODE_LEAF_PADDR, "patch_off": 4096, "size": 4096},
            {"name": "drec_leaf", "apfs_paddr": DREC_LEAF_PADDR, "patch_off": 8192, "size": 4096},
        ],
    }
    (OUT_DIR / "p4-apticket-patch.json").write_text(json.dumps(patch_meta, indent=2) + "\n")
    print(f"SUCCESS! Wrote 12 KiB verified patch -> {patch_bin}")


if __name__ == "__main__":
    main()
