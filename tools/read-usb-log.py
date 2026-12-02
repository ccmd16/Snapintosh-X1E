#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Read-only decoder for Snapintosh Yoga EL2 USB Mass Storage log partition.

Reads the dedicated 1 GiB log partition (Partition 2, GUID
ce67d705-58d7-4428-8977-b24c1806ac4f) on the SanDisk USB drive (PhysicalDrive1)
without modifying anything, prints a clean summary + crash registers + SMP stats,
and saves the full XNU console log to a text file.
"""

import argparse
import os
import struct
import sys
from pathlib import Path

SB_MAGIC = 0x31474F4C50414E53  # "SNAPLOG1"
ENTRY_MAGIC = 0x45474F4C50414E53  # "SNAPLOGE"
EXPECTED_GUID = bytes([
    0x05, 0xD7, 0x67, 0xCE, 0xD7, 0x58, 0x28, 0x44,
    0x89, 0x77, 0xB2, 0x4C, 0x18, 0x06, 0xAC, 0x4F,
])
EXPECTED_START_LBA = 25167872
SECTOR = 512
SLOT_BYTES = 512 * SECTOR
HEADER_BYTES = 4096
REPORT_BYTES = 65536


def find_partition_offset(f):
    f.seek(SECTOR)
    hdr = f.read(SECTOR)
    if hdr[:8] != b"EFI PART":
        raise RuntimeError(f"Not a GPT disk (LBA 1 signature={hdr[:8]!r})")
    part_lba, part_count, part_size = struct.unpack_from("<QII", hdr, 72)
    f.seek(part_lba * SECTOR)
    entries = f.read(min(part_count, 16) * part_size)
    for i in range(min(part_count, 16)):
        off = i * part_size
        guid = entries[off + 16 : off + 32]
        if guid == EXPECTED_GUID:
            first_lba, last_lba = struct.unpack_from("<QQ", entries, off + 32)
            return first_lba, last_lba
    raise RuntimeError("Target USB log partition GUID ce67d705-58d7-4428-8977-b24c1806ac4f not found")


def decode_slot(raw: bytes, out_txt: Path | None):
    magic, ver, seq, epoch_us = struct.unpack_from("<QQQQ", raw, 0)
    if magic != ENTRY_MAGIC:
        raise RuntimeError(f"Invalid slot magic: 0x{magic:016x}")
    (
        terminal, report_status, entered, pt_stage,
        async_index, last_phase, timer_hz, ran_ticks,
        report_bytes, console_total, console_written, has_async,
    ) = struct.unpack_from("<QQQQQQQQQQQQ", raw, 32)

    trace_count = struct.unpack_from("<Q", raw, 128)[0]
    trace_hist = struct.unpack_from("<20Q", raw, 136)
    entry_code = struct.unpack_from("<4I", raw, 296)
    async_regs = struct.unpack_from("<40Q", raw, 320)

    ran_ms = (ran_ticks * 1000 // timer_hz) if timer_hz else 0
    print(f"=== SNAPLOG ENTRY seq={seq} version={ver} ===")
    print(f"Epoch US       : {epoch_us}")
    print(f"Monitor Return : 0x{terminal:x}  Report Status: 0x{report_status:x}  Entered: {entered}")
    print(f"PT Stage       : {pt_stage}  Last Phase: 0x{last_phase:x}  Ran: {ran_ms} ms")
    print(f"Entry Code     : " + " ".join(f"0x{c:08x}" for c in entry_code))

    report = raw[HEADER_BYTES : HEADER_BYTES + REPORT_BYTES]
    out_words = struct.unpack_from("<16Q", report, 16)
    print(f"Traps          : {out_words[0]}  Events: {out_words[1]}  Aborts: {out_words[2]}  Calls: {out_words[3]}")
    print(f"Exceptions     : {out_words[6]}  Fault ESR: 0x{out_words[5]:x}")
    print(f"Last PC        : 0x{out_words[7]:016x}  Last ESR: 0x{out_words[8]:016x}  Last FAR: 0x{out_words[9]:016x}")

    if has_async:
        print(f"Async Index    : {async_index}  WDT CAP: {async_regs[0]}")
        print(f"  Stop LR      : 0x{async_regs[31]:016x}  SP  : 0x{async_regs[32]:016x}")
        print(f"  Stop SPSR    : 0x{async_regs[33]:016x}  PC  : 0x{async_regs[34]:016x}")
        print(f"  Stop ESR     : 0x{async_regs[35]:016x}  FAR : 0x{async_regs[36]:016x}")

    # SMP6 acquire counts at report + 2 + OUT_SERVICE_FLOW (4746), svc_flow[2 + n * 2]
    svc_base = (2 + 4746) * 8
    acqs = [struct.unpack_from("<Q", report, svc_base + (2 + i * 2) * 8)[0] for i in range(6)]
    print("SMP6 ACQ       : " + " / ".join(str(a) for a in acqs))

    shown = min(trace_count, 20)
    if shown:
        print("Trace Tail     : " + " ".join(f"0x{trace_hist[i]:x}" for i in range(shown)))

    console_raw = raw[HEADER_BYTES + REPORT_BYTES : HEADER_BYTES + REPORT_BYTES + console_written]
    console_text = console_raw.decode("utf-8", errors="replace")
    print(f"Console Bytes  : {console_written} captured (of {console_total} total)")

    if out_txt:
        out_txt.parent.mkdir(parents=True, exist_ok=True)
        out_txt.write_text(console_text, encoding="utf-8")
        print(f"Saved full XNU console log -> {out_txt}")
    else:
        lines = console_text.splitlines()
        print("\n--- Last 40 lines of XNU console ---")
        for line in lines[-40:]:
            print(line)


def main():
    ap = argparse.ArgumentParser(description=__doc__)
    ap.add_argument("--device", default=r"\\.\PhysicalDrive1", help="Read-only Windows device path")
    ap.add_argument("--slot", type=int, default=None, help="Specific slot index (default: latest)")
    ap.add_argument("--out", type=Path, default=None, help="Write full XNU console text to file")
    args = ap.parse_args()

    with open(args.device, "rb") as f:
        first_lba, last_lba = find_partition_offset(f)
        print(f"Found USB log partition: LBA {first_lba}..{last_lba} ({(last_lba - first_lba + 1) * 512 // (1024*1024)} MiB)")
        f.seek(first_lba * SECTOR)
        sb = f.read(SECTOR)
        magic, ver, slot_sec, max_slots, last_slot, next_slot, total_writes, last_epoch, last_cons = struct.unpack_from(
            "<QQIIQQQQQ", sb, 0
        )
        if magic != SB_MAGIC:
            print(f"No SNAPLOG1 superblock yet (raw magic=0x{magic:016x}). Boot run72 first.")
            return 1
        print(f"Superblock: version={ver} total_writes={total_writes} last_slot={last_slot} next_slot={next_slot} last_console={last_cons}B")
        slot = last_slot if args.slot is None else args.slot
        slot_lba = first_lba + 512 + slot * slot_sec
        if slot_lba + slot_sec > last_lba + 1:
            raise RuntimeError(f"Slot {slot} out of bounds")
        f.seek(slot_lba * SECTOR)
        raw = f.read(slot_sec * SECTOR)
        decode_slot(raw, args.out)
    return 0


if __name__ == "__main__":
    sys.exit(main())
