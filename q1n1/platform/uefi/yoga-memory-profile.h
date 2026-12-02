/* SPDX-License-Identifier: MIT */
#pragma once
#include "usb-msc-log.h"

#define YOGA_EFI_MEMORY_DESCRIPTOR_VERSION 1u
#define YOGA_EFI_CONVENTIONAL_MEMORY 7u
#define YOGA_EFI_PAGE_BYTES UINT64_C(4096)

struct yoga_efi_memory_descriptor {
    uint32_t type, padding;
    uint64_t physical_start, virtual_start, pages, attributes;
};

_Static_assert(sizeof(struct yoga_efi_memory_descriptor) == 40 &&
               offsetof(struct yoga_efi_memory_descriptor, physical_start) == 8,
               "UEFI memory descriptor ABI");

/* Reads the map already returned by firmware. No allocations or boot services
 * calls here, so the key stays valid for the immediately following EBS. */
static void yoga_capture_efi_memory(struct snap_usblog_efi_memory *out,
                                   const void *map, uint64_t size, uint64_t capacity,
                                   uint64_t stride, uint32_t version,
                                   uint64_t reserve_base, uint64_t reserve_bytes)
{
    struct yoga_efi_memory_descriptor desc;
    const uint8_t *bytes = map;
    out->magic = SNAP_USBLOG_EFI_MEMORY_MAGIC;
    out->stride = stride;
    out->reserve_base = reserve_base;
    out->reserve_bytes = reserve_bytes;
    out->version = version;
    out->descriptor_count = 0;
    out->stored_count = 0;
    out->invalid_count = 0;
    out->flags = 0;
    out->omitted_conventional = 0;
    for (unsigned i = 0; i < SNAP_USBLOG_EFI_MEMORY_TYPES; ++i)
        out->pages_by_type[i] = 0;
    for (unsigned i = 0; i < SNAP_USBLOG_EFI_MEMORY_RANGES; ++i)
        out->ranges[i] = (struct snap_usblog_efi_range){0};

    if (!bytes || !size || size > capacity || version != YOGA_EFI_MEMORY_DESCRIPTOR_VERSION ||
        stride < sizeof(desc) || size % stride || size / stride > UINT32_MAX) {
        out->flags = SNAP_USBLOG_EFI_MEMORY_BAD_FORMAT;
        return;
    }
    out->descriptor_count = (uint32_t)(size / stride);

    /* Retain conventional ranges first. Totals still cover the whole map. */
    for (unsigned pass = 0; pass < 2; ++pass) {
        for (uint64_t off = 0; off < size; off += stride) {
            __builtin_memcpy(&desc, bytes + off, sizeof(desc));
            const unsigned conventional = desc.type == YOGA_EFI_CONVENTIONAL_MEMORY;
            if (conventional != (pass == 0))
                continue;
            if (!desc.pages || (desc.physical_start & (YOGA_EFI_PAGE_BYTES - 1)) ||
                desc.pages > (UINT64_MAX - desc.physical_start) / YOGA_EFI_PAGE_BYTES) {
                ++out->invalid_count;
                continue;
            }
            if (desc.type < SNAP_USBLOG_EFI_MEMORY_TYPES) {
                if (out->pages_by_type[desc.type] > UINT64_MAX - desc.pages) {
                    ++out->invalid_count;
                    continue;
                }
                out->pages_by_type[desc.type] += desc.pages;
            }
            if (out->stored_count >= SNAP_USBLOG_EFI_MEMORY_RANGES) {
                out->flags |= SNAP_USBLOG_EFI_MEMORY_TRUNCATED;
                out->omitted_conventional += conventional;
                continue;
            }
            struct snap_usblog_efi_range *range = &out->ranges[out->stored_count++];
            range->start = desc.physical_start;
            range->end = desc.physical_start + desc.pages * YOGA_EFI_PAGE_BYTES;
            range->attributes = desc.attributes;
            range->type = desc.type;
        }
    }
}
