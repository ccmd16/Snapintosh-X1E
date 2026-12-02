#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Decode the 224-byte warm-reset trace saved by snapboot-collect.efi."""

import argparse
import struct
from pathlib import Path

MAGIC = 0x31474F4C41474F59
PHASES = {
    1: "full diagnostic start",
    2: "APSS watchdog armed",
    3: "APSS watchdog failed; firmware will request a runtime reset",
    4: "watchdog not needed in QEMU",
    10: "setup begin",
    11: "context cleared",
    12: "vCPU structures ready",
    13: "vCPU context published",
    14: "setup complete",
    15: "saving host state",
    16: "host state saved",
    17: "prepare begin",
    20: "prepare context",
    21: "pointer authentication ready",
    22: "device models ready",
    23: "upper shadow ready",
    24: "lower shadow ready",
    25: "stage 2 ready",
    26: "prepare returned",
    31: "VHE HCR configured",
    32: "shared preparation complete",
    34: "vCPU stage 2 configured",
    35: "intentional stop before VHE timer setup",
}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("trace", type=Path)
    args = parser.parse_args()
    data = args.trace.read_bytes()
    if len(data) != 28 * 8:
        parser.error(f"expected 224 bytes, found {len(data)}")
    words = struct.unpack("<28Q", data)
    if words[0] != MAGIC or words[1] != (~MAGIC & ((1 << 64) - 1)):
        parser.error("trace magic/version check failed")
    count = words[2]
    if not count:
        parser.error("trace contains no monitor events")
    retained = min(count, 12)
    first = count - retained
    print(f"Recorded events: {count} (retained {retained})")
    print(f"Counter at boot: 0x{words[3]:016x}")
    for ordinal in range(first, count):
        slot = ordinal % 12
        phase, counter = words[4 + slot * 2:6 + slot * 2]
        name = PHASES.get(phase, "unknown phase")
        print(f"{ordinal + 1:4d}  phase {phase:2d}  {name}  counter=0x{counter:016x}")


if __name__ == "__main__":
    main()
