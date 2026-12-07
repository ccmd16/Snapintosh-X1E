#!/usr/bin/env python3
"""Exercise loader host profiles under ARM64 QEMU with synthetic firmware."""

from pathlib import Path
import subprocess
import tempfile


here = Path(__file__).resolve().parent
uefi = here.parents[1] / "q1n1" / "platform" / "uefi"
boot = (uefi / "snapboot-boot.c").read_text()
dvfs = (uefi / "yoga-cpu-dvfs.h").read_text()


def c_function(source, signature):
    start = source.index(signature)
    return source[start:source.index("\n}", start) + 2]


source = r"""
#include <assert.h>
#include <stdio.h>
#include <string.h>
#include "efi.h"
#include "yoga-memory-profile.h"

#define PAGE_BYTES 4096u
#define EFI_ALLOCATE_ANY 0u
static struct snap_usblog_boot_profile boot_profile;
static const struct { uint64_t base, reserve_bytes; } pins = {0x880000000, 31109349376};

/* The firmware returns 56-byte records, with 16 bytes beyond the ABI prefix. */
struct padded {
    struct yoga_efi_memory_descriptor desc;
    uint64_t extension[2];
};
static struct padded desc(uint32_t type, uint64_t base, uint64_t pages, uint64_t attr)
{
    return (struct padded){ .desc = {type, 0, base, 0, pages, attr}, .extension = {7, 9} };
}

static unsigned calls, exits, allocated;
static uint8_t map_buffer[17 * PAGE_BYTES];

static efi_status get_memory_map(uint64_t *size, void *map, uint64_t *key,
                                 uint64_t *stride, uint32_t *version)
{
    uint64_t capacity = *size;
    ++calls;
    *stride = sizeof(struct padded);
    *version = 1;
    *size = 4 * *stride;
    if (!map) return EFI_BUFFER_TOO_SMALL;
    assert(allocated && capacity == sizeof(map_buffer));
    *key = calls;
    struct padded list[] = {
        desc(5, 0xff0100000, 8, UINT64_C(1) << 63),
        desc(7, calls == 2 ? 0xfbe430000 : 0xfbe440000, 16, 8),
        desc(2, pins.base, pins.reserve_bytes / PAGE_BYTES, 8),
        desc(7, 0x1010000000, 32, 8),
    };
    memcpy(map, list, sizeof(list));
    return 0;
}

static efi_status allocate_pages(uint32_t where, uint32_t type, uint64_t pages, uint64_t *map)
{
    assert(calls == 1 && !allocated);
    assert(where == EFI_ALLOCATE_ANY && type == EFI_LOADER_DATA);
    assert(pages * PAGE_BYTES == sizeof(map_buffer));
    allocated++;
    *map = (uintptr_t)map_buffer;
    return 0;
}

static efi_status exit_boot_services(efi_handle efi, uint64_t key)
{
    (void)efi;
    assert(key == calls && calls == 2 + exits);
    assert(boot_profile.efi_memory.ranges[0].start ==
           (exits ? 0xfbe440000 : 0xfbe430000));
    return exits++ ? 0 : EFI_INVALID_PARAMETER;
}

@EBS@

static unsigned reads, failures;
static int yhp_safe_rd32(uint64_t address, uint32_t *value)
{
    static const uint64_t addresses[] = {0x17430118, 0x17430120, 0x17430128};
    static const uint32_t levels[] = {0, 4, 13};
    const unsigned i = reads++;
    assert(i < 3 && address == addresses[i]);
    if (failures & (1u << i)) return -1;
    *value = levels[i];
    return 0;
}

@DVFS@

int main(void)
{
    struct efi_boot_services bs = { .allocate_pages = allocate_pages,
        .get_memory_map = get_memory_map, .exit_boot_services = exit_boot_services };
    uint64_t phase = 0;
    assert(!leave_boot_services(&bs, NULL, &phase) && phase == 4);
    assert(calls == 3 && exits == 2 && allocated == 1);
    struct snap_usblog_efi_memory *out = &boot_profile.efi_memory;
    assert(out->magic == SNAP_USBLOG_EFI_MEMORY_MAGIC && out->stride == 56 && out->version == 1);
    assert(out->reserve_base == pins.base && out->reserve_bytes == pins.reserve_bytes);
    assert(out->descriptor_count == 4 && out->stored_count == 4 && !out->invalid_count && !out->flags);
    assert(out->pages_by_type[7] == 48 && out->pages_by_type[5] == 8);
    assert(out->ranges[0].end == 0xfbe450000 && out->ranges[1].start == 0x1010000000);
    assert(out->ranges[2].attributes == (UINT64_C(1) << 63));
    assert(out->ranges[3].start == pins.base && out->ranges[3].end == pins.base + pins.reserve_bytes);

    struct padded map[35];
    for (unsigned i = 0; i < 35; ++i)
        map[i] = desc(i < 3 ? 6 : 7, 0x900000000 + i * 0x4000, 1, 8);
    yoga_capture_efi_memory(out, map, sizeof(map), sizeof(map), sizeof(map[0]), 1, 0, 0);
    assert(out->stored_count == 31 && out->flags == SNAP_USBLOG_EFI_MEMORY_TRUNCATED);
    assert(out->omitted_conventional == 1 && out->pages_by_type[7] == 32 && out->pages_by_type[6] == 3);
    for (unsigned i = 0; i < out->stored_count; ++i) assert(out->ranges[i].type == 7);

    map[0] = desc(7, UINT64_MAX & ~UINT64_C(4095), 2, 0);
    map[1] = desc(7, 0x900001001, 1, 0);
    map[2] = desc(7, 0x900002000, 0, 0);
    map[3] = desc(5, 0x900003000, 1, UINT64_C(1) << 63);
    yoga_capture_efi_memory(out, map, 4 * sizeof(map[0]), sizeof(map), sizeof(map[0]), 1, 0, 0);
    assert(out->invalid_count == 3 && out->stored_count == 1 && out->pages_by_type[7] == 0);
    assert(out->ranges[1].start == 0 && out->pages_by_type[5] == 1);

    yoga_capture_efi_memory(out, map, sizeof(map), sizeof(map) - 1, sizeof(map[0]), 1, 0, 0);
    assert(out->flags == SNAP_USBLOG_EFI_MEMORY_BAD_FORMAT && !out->stored_count && !out->descriptor_count);
    yoga_capture_efi_memory(out, map, sizeof(map), sizeof(map), 32, 1, 0, 0);
    assert(out->flags == SNAP_USBLOG_EFI_MEMORY_BAD_FORMAT && !out->stored_count);
    yoga_capture_efi_memory(out, map, sizeof(map) - 1, sizeof(map), sizeof(map[0]), 1, 0, 0);
    assert(out->flags == SNAP_USBLOG_EFI_MEMORY_BAD_FORMAT && !out->stored_count);
    yoga_capture_efi_memory(out, map, sizeof(map), sizeof(map), sizeof(map[0]), 2, 0, 0);
    assert(out->flags == SNAP_USBLOG_EFI_MEMORY_BAD_FORMAT && !out->stored_count);

    for (failures = 0; failures < 8; ++failures) {
        uint32_t levels[] = {UINT32_MAX, UINT32_MAX, UINT32_MAX};
        reads = 0;
        assert(ycd_read_fastchannel_levels(levels) == (failures ^ 7u) && reads == 3);
        assert(!levels[0] && levels[1] == ((failures & 2u) ? 0 : 4));
        assert(levels[2] == ((failures & 4u) ? 0 : 13));
    }
    puts("PASS EBS retry, disjoint EFI map, descriptor stride, bounded truncation and malformed ranges");
    puts("PASS three-domain passive DVFS sample, retained valid zero and all eight read-failure masks");
}
"""
source = source.replace("@EBS@", c_function(boot, "static efi_status leave_boot_services("))
source = source.replace("@DVFS@", c_function(dvfs, "static unsigned ycd_read_fastchannel_levels("))

with tempfile.TemporaryDirectory() as tmp:
    c = Path(tmp) / "host-profile.c"
    test = Path(tmp) / "host-profile"
    c.write_text(source)
    subprocess.run([
        "aarch64-linux-gnu-gcc", "-static", "-O2", "-Wall", "-Wextra", "-Werror",
        "-DSNAPBOOT_YOGA_LAYOUT_PROFILE=1", "-DSNAPBOOT_YOGA_DVFS_PROFILE=1",
        "-I", str(uefi), str(c), "-o", str(test),
    ], check=True)
    subprocess.run(["qemu-aarch64", str(test)], check=True)
