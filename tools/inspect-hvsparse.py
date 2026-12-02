#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Inspect a Henge exported disk.img.hvsparse (or raw disk.img) without unpacking it.

Extracts:
  - GPT layout (auto-detecting 512B or 4096B logical sectors) and Apple APFS Container partition
  - Latest APFS Container Superblock (NXSB): container_uuid, block_size, block_count, xid
  - All APFS Volumes (APSB): name, role, vol_uuid, volume_group_uuid, root_to_xid, encryption state
  - System Volume sealed snapshot name (com.apple.os.update-...)
  - Preboot /<volume_group_uuid>/cryptex1/current check
"""
import argparse
import bisect
import json
import os
import struct
import sys
import uuid
from pathlib import Path

HVSPARSE_MAGIC = b"HVSPARSE"
APFS_PART_TYPE_GUID = "7c3457ef-0000-11aa-aa11-00306543ecac"

ROLE_NAMES = {
    0x00: "None",
    0x01: "System",
    0x02: "User",
    0x04: "Recovery",
    0x08: "VM",
    0x10: "Preboot",
    0x20: "Installer",
    0x40: "Data",
    0x80: "Baseband",
    0xC0: "Update",
    0x100: "XART",
    0x140: "Hardware",
    0x180: "Backup",
}

# APFS object types (low 16 bits of o_type)
OBJ_TYPE_NX_SUPERBLOCK = 0x0001
OBJ_TYPE_BTREE = 0x0002
OBJ_TYPE_BTREE_NODE = 0x0003
OBJ_TYPE_OMAP = 0x000B
OBJ_TYPE_FS = 0x000D

BTNODE_ROOT = 0x0001
BTNODE_LEAF = 0x0002
BTNODE_FIXED_KV_SIZE = 0x0004

# APFS FS flags
APFS_FS_UNENCRYPTED = 0x00000001
APFS_FS_ONEKEY = 0x00000008
APFS_FS_NO_EFFACEABLE = 0x00000020
APFS_FS_CRYPTO_SW = 0x00000010

# APFS j_obj_types
APFS_TYPE_DIR_REC = 9
APFS_TYPE_SNAP_METADATA = 11
APFS_TYPE_SNAP_NAME = 13


def guid_le_to_str(raw: bytes) -> str:
    return str(uuid.UUID(bytes_le=raw))


def uuid_be_to_str(raw: bytes) -> str:
    return str(uuid.UUID(bytes=raw)).upper()


class SparseImageReader:
    """Random-access reader over either HVSPARSE or raw disk images."""

    def __init__(self, path: Path):
        self.path = path
        self.fh = path.open("rb")
        magic = self.fh.read(8)
        self.is_hvsparse = (magic == HVSPARSE_MAGIC)
        self.records = []       # list of (logical_off, length, file_data_off)
        self.rec_starts = []
        self.data_bytes = 0
        if self.is_hvsparse:
            hdr = self.fh.read(8)
            if len(hdr) != 8:
                raise ValueError("Truncated HVSPARSE header")
            (self.logical_size,) = struct.unpack("<Q", hdr)
            pos = 16
            file_size = path.stat().st_size
            while pos + 16 <= file_size:
                self.fh.seek(pos)
                rec = self.fh.read(16)
                if len(rec) < 16:
                    break
                off, length = struct.unpack("<QQ", rec)
                if length == 0:
                    break
                data_off = pos + 16
                if data_off + length > file_size:
                    raise ValueError(
                        f"Truncated HVSPARSE record at file offset {pos:#x}: "
                        f"need {length} bytes, file ends at {file_size:#x}"
                    )
                self.records.append((off, length, data_off))
                self.data_bytes += length
                pos = data_off + length
            self.records.sort(key=lambda r: r[0])
            self.rec_starts = [r[0] for r in self.records]
        else:
            self.logical_size = path.stat().st_size
            self.data_bytes = self.logical_size

    def close(self):
        self.fh.close()

    def __enter__(self):
        return self

    def __exit__(self, *args):
        self.close()

    def read_at(self, offset: int, length: int) -> bytes:
        if not self.is_hvsparse:
            self.fh.seek(offset)
            data = self.fh.read(length)
            if len(data) < length:
                data += b"\x00" * (length - len(data))
            return data

        out = bytearray(length)
        end = offset + length
        idx = bisect.bisect_right(self.rec_starts, offset) - 1
        if idx < 0:
            idx = 0
        while idx < len(self.records):
            r_off, r_len, f_off = self.records[idx]
            if r_off >= end:
                break
            r_end = r_off + r_len
            if r_end > offset:
                lo = max(offset, r_off)
                hi = min(end, r_end)
                self.fh.seek(f_off + (lo - r_off))
                chunk = self.fh.read(hi - lo)
                out[lo - offset : lo - offset + len(chunk)] = chunk
            idx += 1
        return bytes(out)


def parse_gpt(img: SparseImageReader):
    """Detect 512B or 4096B GPT header and return (sector_size, disk_guid, partitions)."""
    for sec in (4096, 512):
        hdr = img.read_at(sec, 92)
        if hdr[:8] == b"EFI PART":
            (
                _sig,
                _rev,
                _hdr_size,
                _crc32,
                _res,
                _cur_lba,
                _bak_lba,
                _first_lba,
                _last_lba,
                disk_guid_raw,
                part_lba,
                num_parts,
                entry_size,
                _part_crc,
            ) = struct.unpack("<8sIIIIQQQQ16sQIII", hdr)
            disk_guid = guid_le_to_str(disk_guid_raw)
            table = img.read_at(part_lba * sec, num_parts * entry_size)
            parts = []
            for i in range(num_parts):
                ent = table[i * entry_size : (i + 1) * entry_size]
                if len(ent) < 128:
                    break
                type_raw = ent[0:16]
                if type_raw == b"\x00" * 16:
                    continue
                part_raw = ent[16:32]
                first_lba, last_lba, attrs = struct.unpack("<QQQ", ent[32:56])
                name = ent[56:128].decode("utf-16le", errors="ignore").rstrip("\x00")
                parts.append(
                    {
                        "index": i + 1,
                        "type_guid": guid_le_to_str(type_raw),
                        "part_guid": guid_le_to_str(part_raw),
                        "first_lba": first_lba,
                        "last_lba": last_lba,
                        "offset": first_lba * sec,
                        "size": (last_lba - first_lba + 1) * sec,
                        "attrs": attrs,
                        "name": name,
                    }
                )
            return sec, disk_guid, parts
    raise ValueError("No valid GPT header ('EFI PART') found at LBA 1 (512B or 4096B)")


class APFSInspector:
    def __init__(self, img: SparseImageReader, part_offset: int, part_size: int):
        self.img = img
        self.part_offset = part_offset
        self.part_size = part_size
        self.block_size = 4096
        self.nxsb = self._find_latest_nxsb()

    def read_block(self, paddr: int) -> bytes:
        return self.img.read_at(self.part_offset + paddr * self.block_size, self.block_size)

    def _parse_nxsb(self, blk: bytes):
        if len(blk) < 1024 or blk[32:36] != b"NXSB":
            return None
        _cksum, oid, xid, otype, _osub = struct.unpack_from("<QQQII", blk, 0)
        if (otype & 0xFFFF) != OBJ_TYPE_NX_SUPERBLOCK:
            return None
        bsize, bcount = struct.unpack_from("<IQ", blk, 36)
        uuid_raw = blk[72:88]
        xp_desc_blocks, xp_data_blocks, xp_desc_base, xp_data_base = struct.unpack_from(
            "<IIQQ", blk, 104
        )
        omap_oid = struct.unpack_from("<Q", blk, 160)[0]
        max_fs = struct.unpack_from("<I", blk, 180)[0]
        fs_oids = []
        count = min(max_fs, 100)
        for i in range(count):
            v = struct.unpack_from("<Q", blk, 184 + i * 8)[0]
            if v != 0:
                fs_oids.append(v)
        return {
            "oid": oid,
            "xid": xid,
            "block_size": bsize,
            "block_count": bcount,
            "container_uuid": uuid_be_to_str(uuid_raw),
            "xp_desc_blocks": xp_desc_blocks & 0x7FFFFFFF,
            "xp_desc_base": xp_desc_base,
            "omap_oid": omap_oid,
            "fs_oids": fs_oids,
        }

    def _find_latest_nxsb(self):
        blk0 = self.img.read_at(self.part_offset, 4096)
        sb0 = self._parse_nxsb(blk0)
        if sb0 is None:
            raise ValueError(f"No APFS NXSB magic at partition offset {self.part_offset:#x}")
        self.block_size = sb0["block_size"]
        best = sb0
        base = sb0["xp_desc_base"]
        nblks = min(sb0["xp_desc_blocks"], 2048)
        for i in range(nblks):
            blk = self.read_block(base + i)
            cand = self._parse_nxsb(blk)
            if cand and cand["xid"] > best["xid"]:
                best = cand
        return best

    def _btree_entries(self, root_paddr: int):
        """Yield (key_bytes, val_bytes) from all leaf entries in a physical B-Tree."""
        stack = [root_paddr]
        visited = set()
        while stack:
            paddr = stack.pop()
            if paddr in visited or paddr == 0:
                continue
            visited.add(paddr)
            blk = self.read_block(paddr)
            flags, level, nkeys = struct.unpack_from("<HHI", blk, 32)
            toc_off, toc_len, free_off, free_len = struct.unpack_from("<HHHH", blk, 40)
            hdr_end = 56
            toc_base = hdr_end + toc_off
            key_area = toc_base + toc_len
            val_area_end = self.block_size - (40 if (flags & BTNODE_ROOT) else 0)
            is_leaf = bool(flags & BTNODE_LEAF)
            is_fixed = bool(flags & BTNODE_FIXED_KV_SIZE)

            children = []
            for i in range(nkeys):
                if is_fixed:
                    k_off, v_off = struct.unpack_from("<HH", blk, toc_base + i * 4)
                    # Fixed omap/spaceman: omap key=16B (oid,xid), val=16B (flags,size,paddr) or 8B child paddr
                    k_len = 16
                    v_len = 16 if is_leaf else 8
                else:
                    k_off, k_len, v_off, v_len = struct.unpack_from("<HHHH", blk, toc_base + i * 8)
                k_start = key_area + k_off
                v_start = val_area_end - v_off
                if k_start + k_len > self.block_size or v_start < 0 or v_start + v_len > self.block_size:
                    continue
                k_bytes = blk[k_start : k_start + k_len]
                v_bytes = blk[v_start : v_start + v_len]
                if is_leaf:
                    yield k_bytes, v_bytes
                else:
                    if len(v_bytes) >= 8:
                        child_paddr = struct.unpack_from("<Q", v_bytes, 0)[0]
                        children.append(child_paddr)
            for c in reversed(children):
                stack.append(c)

    def load_omap(self, omap_paddr: int) -> dict:
        """Return {oid: (xid, paddr)} keeping highest xid per oid."""
        blk = self.read_block(omap_paddr)
        tree_oid = struct.unpack_from("<Q", blk, 48)[0]
        mapping = {}
        for k, v in self._btree_entries(tree_oid):
            if len(k) < 16 or len(v) < 16:
                continue
            oid, xid = struct.unpack_from("<QQ", k, 0)
            _flags, _size, paddr = struct.unpack_from("<IIQ", v, 0)
            prev = mapping.get(oid)
            if prev is None or xid >= prev[0]:
                mapping[oid] = (xid, paddr)
        return mapping

    def _btree_entries_virtual(self, root_oid: int, omap: dict):
        """Yield (key_bytes, val_bytes) from a virtual B-Tree resolved via omap."""
        stack = [root_oid]
        visited = set()
        while stack:
            oid = stack.pop()
            if oid in visited or oid not in omap:
                continue
            visited.add(oid)
            paddr = omap[oid][1]
            blk = self.read_block(paddr)
            flags, level, nkeys = struct.unpack_from("<HHI", blk, 32)
            toc_off, toc_len, _free_off, _free_len = struct.unpack_from("<HHHH", blk, 40)
            toc_base = 56 + toc_off
            key_area = toc_base + toc_len
            val_area_end = self.block_size - (40 if (flags & BTNODE_ROOT) else 0)
            is_leaf = bool(flags & BTNODE_LEAF)
            is_fixed = bool(flags & BTNODE_FIXED_KV_SIZE)

            children = []
            for i in range(nkeys):
                if is_fixed:
                    k_off, v_off = struct.unpack_from("<HH", blk, toc_base + i * 4)
                    k_len, v_len = 16, (16 if is_leaf else 8)
                else:
                    k_off, k_len, v_off, v_len = struct.unpack_from("<HHHH", blk, toc_base + i * 8)
                k_start = key_area + k_off
                v_start = val_area_end - v_off
                if k_start + k_len > self.block_size or v_start < 0 or v_start + v_len > self.block_size:
                    continue
                k_bytes = blk[k_start : k_start + k_len]
                v_bytes = blk[v_start : v_start + v_len]
                if is_leaf:
                    yield k_bytes, v_bytes
                else:
                    if len(v_bytes) >= 8:
                        children.append(struct.unpack_from("<Q", v_bytes, 0)[0])
            for c in reversed(children):
                stack.append(c)

    def _parse_snapshots(self, snap_tree_paddr: int):
        """Return list of {xid, name} from a volume's physical snap_meta_tree."""
        if snap_tree_paddr == 0:
            return []
        snaps = []
        for k, v in self._btree_entries(snap_tree_paddr):
            if len(k) < 8:
                continue
            (hdr,) = struct.unpack_from("<Q", k, 0)
            jtype = (hdr >> 60) & 0xF
            oid_or_xid = hdr & 0x0FFFFFFFFFFFFFFF
            if jtype == APFS_TYPE_SNAP_METADATA and len(v) >= 48:
                # j_snap_metadata_val_t: extentref_tree_oid(8), sblock_oid(8), create_time(8),
                # change_time(8), inum(8), extentref_tree_type(4), flags(4), name_len(2), name[...]
                name_len = struct.unpack_from("<H", v, 48)[0] if len(v) >= 50 else 0
                raw_name = v[50 : 50 + name_len]
                name = raw_name.split(b"\x00", 1)[0].decode("utf-8", errors="replace")
                snaps.append({"xid": oid_or_xid, "name": name})
        return snaps

    def _list_dir(self, root_tree_oid: int, omap: dict, parent_ino: int):
        """Return {name: child_ino} for a directory inode in a volume's root_tree."""
        out = {}
        for k, v in self._btree_entries_virtual(root_tree_oid, omap):
            if len(k) < 12 or len(v) < 8:
                continue
            (hdr,) = struct.unpack_from("<Q", k, 0)
            jtype = (hdr >> 60) & 0xF
            ino = hdr & 0x0FFFFFFFFFFFFFFF
            if jtype != APFS_TYPE_DIR_REC or ino != parent_ino:
                continue
            # j_drec_hashed_key_t: hdr(8), name_len_and_hash(4), name[...]
            name_len = struct.unpack_from("<I", k, 8)[0] & 0x3FF
            name = k[12 : 12 + name_len].split(b"\x00", 1)[0].decode("utf-8", errors="replace")
            child_ino = struct.unpack_from("<Q", v, 0)[0]
            out[name] = child_ino
        return out

    def inspect(self):
        nx_omap = self.load_omap(self.nxsb["omap_oid"])
        volumes = []
        preboot_info = None
        for fs_oid in self.nxsb["fs_oids"]:
            if fs_oid not in nx_omap:
                continue
            paddr = nx_omap[fs_oid][1]
            blk = self.read_block(paddr)
            if blk[32:36] != b"APSB":
                continue
            fs_index = struct.unpack_from("<I", blk, 36)[0]
            fs_flags = struct.unpack_from("<Q", blk, 56)[0]
            omap_oid = struct.unpack_from("<Q", blk, 128)[0]
            root_tree_oid = struct.unpack_from("<Q", blk, 136)[0]
            snap_meta_tree_oid = struct.unpack_from("<Q", blk, 152)[0]
            vol_uuid = uuid_be_to_str(blk[240:256])
            vol_name = blk[704:960].split(b"\x00", 1)[0].decode("utf-8", errors="replace")
            role = struct.unpack_from("<H", blk, 964)[0]
            root_to_xid = struct.unpack_from("<Q", blk, 976)[0]
            vol_group_uuid = uuid_be_to_str(blk[1008:1024])
            unencrypted = bool(fs_flags & APFS_FS_UNENCRYPTED)

            snaps = []
            if role == 0x01 and snap_meta_tree_oid:
                snaps = self._parse_snapshots(snap_meta_tree_oid)
            sealed_snap = ""
            for s in snaps:
                if s["xid"] == root_to_xid:
                    sealed_snap = s["name"]
                    break
            if not sealed_snap and snaps:
                sealed_snap = snaps[-1]["name"]

            vol_entry = {
                "fs_oid": fs_oid,
                "fs_index": fs_index,
                "name": vol_name,
                "role": role,
                "role_name": ROLE_NAMES.get(role, f"0x{role:x}"),
                "uuid": vol_uuid,
                "volume_group_uuid": vol_group_uuid,
                "fs_flags": hex(fs_flags),
                "unencrypted": unencrypted,
                "root_to_xid": root_to_xid,
                "snapshots": snaps,
                "sealed_snapshot_name": sealed_snap,
            }
            volumes.append(vol_entry)

            if role == 0x10 and omap_oid and root_tree_oid:
                preboot_info = (omap_oid, root_tree_oid)

        # Check Preboot/<vg_uuid>/cryptex1/current if available
        sys_vol = next((v for v in volumes if v["role"] == 0x01), None)
        data_vol = next((v for v in volumes if v["role"] == 0x40), None)
        cryptex_files = []
        if preboot_info and sys_vol:
            try:
                pb_omap = self.load_omap(preboot_info[0])
                vg = sys_vol["volume_group_uuid"]
                root_dir = self._list_dir(preboot_info[1], pb_omap, 2)
                vg_ino = root_dir.get(vg) or root_dir.get(vg.lower())
                if vg_ino:
                    vg_dir = self._list_dir(preboot_info[1], pb_omap, vg_ino)
                    c1_ino = vg_dir.get("cryptex1")
                    if c1_ino:
                        c1_dir = self._list_dir(preboot_info[1], pb_omap, c1_ino)
                        cur_ino = c1_dir.get("current")
                        if cur_ino:
                            cur_dir = self._list_dir(preboot_info[1], pb_omap, cur_ino)
                            cryptex_files = sorted(cur_dir.keys())
            except Exception as exc:
                cryptex_files = [f"<inspect error: {exc}>"]

        return {
            "container_uuid": self.nxsb["container_uuid"],
            "nxsb_xid": self.nxsb["xid"],
            "block_size": self.nxsb["block_size"],
            "block_count": self.nxsb["block_count"],
            "container_bytes": self.nxsb["block_size"] * self.nxsb["block_count"],
            "volumes": volumes,
            "summary": {
                "container_uuid": self.nxsb["container_uuid"],
                "system_uuid": sys_vol["uuid"] if sys_vol else "",
                "volume_group_uuid": sys_vol["volume_group_uuid"] if sys_vol else "",
                "root_snapshot_name": sys_vol["sealed_snapshot_name"] if sys_vol else "",
                "data_uuid": data_vol["uuid"] if data_vol else "",
                "data_unencrypted": data_vol["unencrypted"] if data_vol else None,
                "preboot_cryptex1_current": cryptex_files,
            },
        }


def main():
    ap = argparse.ArgumentParser(description="Inspect Henge disk.img.hvsparse or raw disk.img")
    ap.add_argument("image", type=Path, help="Path to disk.img.hvsparse or raw disk.img")
    ap.add_argument("--json-out", type=Path, help="Optional path to write JSON report")
    args = ap.parse_args()

    with SparseImageReader(args.image) as img:
        sec, disk_guid, parts = parse_gpt(img)
        apfs_part = next((p for p in parts if p["type_guid"].lower() == APFS_PART_TYPE_GUID), None)
        if apfs_part is None:
            raise SystemExit("ERROR: No Apple APFS Container partition found in GPT!")

        inspector = APFSInspector(img, apfs_part["offset"], apfs_part["size"])
        apfs = inspector.inspect()

        report = {
            "image_path": str(args.image.resolve()),
            "format": "HVSPARSE" if img.is_hvsparse else "RAW",
            "logical_size": img.logical_size,
            "data_bytes": img.data_bytes,
            "record_count": len(img.records),
            "gpt_sector_size": sec,
            "gpt_disk_guid": disk_guid,
            "apfs_partition": apfs_part,
            "apfs": apfs,
        }

    print(f"=== Image: {report['image_path']} ({report['format']}) ===")
    print(f"  Logical Size : {report['logical_size'] / (1 << 30):.2f} GiB")
    print(f"  Data Bytes   : {report['data_bytes'] / (1 << 30):.2f} GiB ({report['record_count']} records)")
    print(f"  GPT Sector   : {sec} B, Disk GUID: {disk_guid}")
    print(
        f"  APFS Part #{apfs_part['index']} : offset={apfs_part['offset']:#x} "
        f"size={apfs_part['size'] / (1 << 30):.2f} GiB ({apfs_part['size']} B) "
        f"GUID={apfs_part['part_guid']}"
    )
    print()
    print(f"=== APFS Container: {apfs['container_uuid']} (xid={apfs['nxsb_xid']}) ===")
    for v in apfs["volumes"]:
        enc = "UNENCRYPTED (OK)" if v["unencrypted"] else "ENCRYPTED/SEALED"
        snap = f" snap={v['sealed_snapshot_name']}" if v["sealed_snapshot_name"] else ""
        print(
            f"  [{v['role_name']:<8}] {v['name']:<24} UUID={v['uuid']} "
            f"VG={v['volume_group_uuid']} {enc}{snap}"
        )
    s = apfs["summary"]
    print()
    print("=== run118 Ready Summary ===")
    print(f"  container_uuid     : {s['container_uuid']}")
    print(f"  volume_group_uuid  : {s['volume_group_uuid']}")
    print(f"  system_uuid        : {s['system_uuid']}")
    print(f"  root_snapshot_name : {s['root_snapshot_name']}")
    print(f"  data_unencrypted   : {s['data_unencrypted']}  (MUST be True / FileVault OFF)")
    print(f"  cryptex1/current   : {s['preboot_cryptex1_current']}")
    fits = apfs_part["size"] <= (108 * (1 << 30))
    print(f"  fits P4 108.02 GiB : {fits}")

    if args.json_out:
        args.json_out.parent.mkdir(parents=True, exist_ok=True)
        args.json_out.write_text(json.dumps(report, indent=2) + "\n", encoding="utf-8")
        print(f"\nWrote JSON report to {args.json_out}")


if __name__ == "__main__":
    main()
