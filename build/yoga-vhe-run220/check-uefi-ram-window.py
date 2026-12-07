#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check the measured contiguous RAM and the loader's EL2 mapping of it."""

import argparse
import copy
import json
from pathlib import Path
import runpy
import subprocess
from tempfile import TemporaryDirectory


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[1]
GIB = 1 << 30
parser = argparse.ArgumentParser(description=__doc__)
parser.add_argument("--manifest", type=Path, default=HERE.parent / "yoga-vhe-run219/manifest.json")
parser.add_argument("--host-profile", type=Path, default=HERE.parent / "yoga-vhe-run219/slot145-host-profile.json")
args = parser.parse_args()
manifest = json.loads(args.manifest.read_text(encoding="utf-8-sig"))
memory = json.loads(args.host_profile.read_text(encoding="utf-8-sig"))["efi_memory"]
base = int(manifest["host_region"]["base"], 16)
reserve = manifest["host_required_bytes"]
assert base == int(memory["reserve_base"], 16) and reserve == memory["reserve_bytes"]
assert manifest["guest_bytes"] == 27 * GIB and not memory["malformed"]
tail = next(r for r in memory["ranges"] if int(r["start"], 16) == base + reserve)
assert tail["type"] == 7 and int(tail["attributes"], 16) >> 63 == 0
limit = int(tail["end_exclusive"], 16)
assert limit == 1 << 36 and base + reserve + GIB <= limit < base + reserve + 2 * GIB

boot = (ROOT / "q1n1/platform/uefi/snapboot-boot.c").read_text()
start = boot.index("struct el2_pt_pool {")
end = boot.index("\nstatic int el2_pt_map_dev", start)
mapping = boot[start:end]
write_pins = runpy.run_path(str(ROOT / "q1n1/tools/build-snapboot-check.py"))["write_pins"]

with TemporaryDirectory(dir=HERE) as directory:
    tmp = Path(directory)
    # Metadata projection only. No changed guest image is generated or used.
    for growth in (0, GIB, 2 * GIB, 5 * GIB):
        projected = copy.deepcopy(manifest)
        projected["guest_bytes"] += growth
        projected["host_required_bytes"] += growth
        projected["guest_and_bootstrap_end"] = hex(int(projected["guest_and_bootstrap_end"], 16) + growth)
        try:
            write_pins(projected, tmp / "projection.h", allow_ramdisk=True)
        except ValueError:
            assert growth >= 2 * GIB
        else:
            assert growth < 2 * GIB
    print("PASS loader pin validation: 28 GiB fits, 29 and 32 GiB exceed the high window", flush=True)
    print(f"High window {(limit - base) / GIB:g} GiB, current headroom "
          f"{(limit - base - reserve) / (1 << 20):.4f} MiB, projected 28 GiB headroom "
          f"{(limit - base - reserve - GIB) / (1 << 20):.4f} MiB", flush=True)
    c = tmp / "ram-window.c"
    c.write_text(r'''
#include <assert.h>
#include <stdint.h>
#include <stdio.h>
#include <string.h>
#define PAGE_BYTES 4096u
#define EL2_PTE_RAM_2M UINT64_C(0x701)
''' + mapping + r'''
static _Alignas(4096) uint64_t pages[64][512];
static uint64_t l1[512];

static void check(uint64_t start, uint64_t end, unsigned expected)
{
    memset(l1, 0, sizeof(l1));
    struct el2_pt_pool pool = {(uintptr_t)pages, 0, 64};
    uint64_t lo = 0, hi = 0;
    assert(!el2_pt_map_ram_2m(&pool, l1, start, end, &lo, &hi));
    assert(lo == start && hi >= end && hi - end < 0x200000 && hi <= (UINT64_C(1) << 36));
    assert(pool.used == expected);
    for (uint64_t pa = lo; pa < hi; pa += 0x200000) {
        uint64_t *l2 = el2_pt_l2(&pool, l1, pa);
        assert(l2 && l2[(pa >> 21) & 511] == (pa | EL2_PTE_RAM_2M));
    }
    assert(pool.used == expected);
}

int main(void)
{
''' + f"    check({base:#x}, {base + reserve:#x}, 29);\n"
      + f"    check({base:#x}, {base + reserve + GIB:#x}, 30);\n" + r'''
    puts("PASS ARM64 QEMU loader RAM mappings, 29 then 30 L2 tables of the 64-page pool");
}
''', encoding="ascii")
    executable = tmp / "ram-window"
    subprocess.run(["/usr/lib/llvm-18/bin/clang", "-std=c11", "-Wall", "-Wextra", "-Werror",
                    "-O2", "-static", c, "-o", executable], check=True)
    subprocess.run(["qemu-aarch64", executable], check=True)
