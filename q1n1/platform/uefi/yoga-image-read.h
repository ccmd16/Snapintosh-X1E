/* SPDX-License-Identifier: MIT */
#pragma once
#include "efi.h"

struct yoga_image_reader {
    struct efi_file *file;
    uint8_t *cache;
    uint64_t capacity, offset, valid, unread;
};

static inline efi_status yoga_image_read(struct yoga_image_reader *reader, uint64_t *count,
                                         uint8_t *out,
                                         efi_status (*read)(struct efi_file *, uint64_t *, void *))
{
#if SNAPBOOT_YOGA_BUFFERED_IMAGE
    if (reader->cache) {
        if (reader->offset == reader->valid) {
            uint64_t requested = reader->unread < reader->capacity ? reader->unread : reader->capacity;
            if (!requested) {
                *count = 0;
                return 0;
            }
            uint64_t actual = requested;
            efi_status status = read(reader->file, &actual, reader->cache);
            if (status) return status;
            if (!actual || actual > requested) return EFI_ERROR(7);
            reader->unread -= actual;
            reader->offset = 0;
            reader->valid = actual;
        }
        uint64_t available = reader->valid - reader->offset;
        if (*count > available) *count = available;
        const uint8_t *source = reader->cache + reader->offset;
        for (uint64_t i = 0; i < *count; ++i) out[i] = source[i];
        reader->offset += *count;
        return 0;
    }
#endif
    return read(reader->file, count, out);
}
