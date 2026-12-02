/* SPDX-License-Identifier: MIT */
#include "efi.h"
#include "sha256.h"

#define PAGE_BYTES 4096u
#define EFI_ALLOCATE_ADDRESS 2u
#define EFI_DEVICE_ERROR EFI_ERROR(7)
#define EFI_COMPROMISED_DATA EFI_ERROR(33)
#define READ_LIMIT (1u << 20)

struct snapboot_header {
    uint64_t magic;
    uint32_t version, flags;
    uint64_t count, entry, x0, x1, x2, params, work, work_bytes, report, ttbr1;
};

struct snapboot_chunk {
    uint64_t address, bytes;
};

struct snapboot_pins {
    uint64_t base, guest_end, reserve_bytes, entry_pa;
    uint64_t monitor_bytes, image_bytes;
    uint8_t monitor_sha[32], image_sha[32];
};

/* The build binds this app to a local manifest. Never take allocation bounds
 * from the removable file being checked. */
#include "snapboot-pins.h"

_Static_assert(sizeof(struct snapboot_header) == 96, "SNAPBOOT v1 header");
_Static_assert(sizeof(struct snapboot_chunk) == 16, "SNAPBOOT v1 chunk");

static void say(struct efi_system_table *st, const char16 *line)
{
    if (st->console_out) st->console_out->output(st->console_out, line);
}

static void hex_field(struct efi_system_table *st, const char16 *label, uint64_t value)
{
    const char16 digits[] = L"0123456789ABCDEF";
    char16 text[] = L"0x0000000000000000\r\n";
    for (unsigned i = 0; i < 16; ++i) {
        text[17 - i] = digits[value & 15];
        value >>= 4;
    }
    say(st, label);
    say(st, text);
}

static efi_status open_boot_volume(struct efi_boot_services *bs, efi_handle handle,
                                   struct efi_file **root)
{
    efi_guid loaded_guid = {0x5b1b31a1,0x9562,0x11d2,{0x8e,0x3f,0,0xa0,0xc9,0x69,0x72,0x3b}};
    efi_guid fs_guid = {0x964e5b22,0x6459,0x11d2,{0x8e,0x39,0,0xa0,0xc9,0x69,0x72,0x3b}};
    struct efi_loaded_image *image = NULL;
    struct efi_simple_fs *fs = NULL;
    efi_status status = bs->handle_protocol(handle, &loaded_guid, (void **)&image);
    if (status) return status;
    if (!image || !image->device) return EFI_NOT_FOUND;
    status = bs->handle_protocol(image->device, &fs_guid, (void **)&fs);
    if (status) return status;
    return fs ? fs->open_volume(fs, root) : EFI_NOT_FOUND;
}

static efi_status read_exact(struct efi_file *file, void *buffer, uint64_t size,
                             struct q1n1_sha256 *hash)
{
    uint8_t *out = buffer;
    while (size) {
        uint64_t requested = size > READ_LIMIT ? READ_LIMIT : size;
        uint64_t bytes = requested;
        efi_status status = file->read(file, &bytes, out);
        if (status) return status;
        if (!bytes || bytes > requested) return EFI_DEVICE_ERROR;
        q1n1_sha256_update(hash, out, (size_t)bytes);
        out += bytes;
        size -= bytes;
    }
    return 0;
}

static efi_status check_digest(struct efi_file *file, struct q1n1_sha256 *hash,
                               const uint8_t expected[32])
{
    uint8_t extra, digest[32];
    uint64_t count = 1;
    efi_status status = file->read(file, &count, &extra);
    if (status) return status;
    if (count) return EFI_COMPROMISED_DATA;
    q1n1_sha256_final(hash, digest);
    for (unsigned i = 0; i < sizeof(digest); ++i)
        if (digest[i] != expected[i]) return EFI_COMPROMISED_DATA;
    return 0;
}

static efi_status verify_monitor(struct efi_file *root)
{
    static uint8_t buffer[16384];
    struct efi_file *file = NULL;
    efi_status status = root->open(root, &file, L"\\SnapbootCheck\\xnuboot.bin", 1, 0);
    if (status) return status;
    struct q1n1_sha256 hash;
    q1n1_sha256_init(&hash);
    uint64_t remaining = pins.monitor_bytes;
    while (!status && remaining) {
        uint64_t bytes = remaining < sizeof(buffer) ? remaining : sizeof(buffer);
        status = read_exact(file, buffer, bytes, &hash);
        remaining -= bytes;
    }
    if (!status) status = check_digest(file, &hash, pins.monitor_sha);
    efi_status closed = file->close(file);
    return status ? status : closed;
}

static int header_valid(const struct snapboot_header *h)
{
    const uint64_t end = pins.base + pins.reserve_bytes;
    const uint64_t report_bytes = 1u << 16;
    return h->magic == UINT64_C(0x544f4f4250414e53) && h->version == 1 && !h->flags &&
           h->count && h->count <= (pins.image_bytes - sizeof(*h)) / (sizeof(struct snapboot_chunk) + 1) &&
           !h->x0 && h->entry && h->x1 && h->x2 &&
           h->params >= pins.base && h->params < pins.guest_end && !(h->params & (PAGE_BYTES - 1)) &&
           h->ttbr1 >= pins.base && h->ttbr1 < pins.guest_end && !(h->ttbr1 & 0x3fff) &&
           h->work >= pins.guest_end && h->work < h->report && !(h->work & 0xffff) &&
           h->report == end - report_bytes && h->work_bytes == h->report - h->work;
}

static int contains(const struct snapboot_chunk *chunk, uint64_t address)
{
    return address >= chunk->address && address - chunk->address < chunk->bytes;
}

static efi_status load_image(struct efi_file *file, const struct snapboot_header *h,
                             struct q1n1_sha256 *hash)
{
    uint64_t remaining = pins.image_bytes - sizeof(*h);
    uint64_t previous_end = pins.base;
    int entry_loaded = 0, params_loaded = 0, ttbr1_loaded = 0;
    for (uint64_t i = 0; i < h->count; ++i) {
        struct snapboot_chunk chunk;
        if (remaining < sizeof(chunk)) return EFI_COMPROMISED_DATA;
        efi_status status = read_exact(file, &chunk, sizeof(chunk), hash);
        if (status) return status;
        remaining -= sizeof(chunk);
        if (chunk.address < previous_end || chunk.address >= pins.guest_end ||
            !chunk.bytes || chunk.bytes > pins.guest_end - chunk.address || chunk.bytes > remaining)
            return EFI_COMPROMISED_DATA;
        status = read_exact(file, (void *)(uintptr_t)chunk.address, chunk.bytes, hash);
        if (status) return status;
        previous_end = chunk.address + chunk.bytes;
        remaining -= chunk.bytes;
        entry_loaded |= contains(&chunk, pins.entry_pa);
        params_loaded |= contains(&chunk, h->params);
        ttbr1_loaded |= contains(&chunk, h->ttbr1);
    }
    if (remaining || !entry_loaded || !params_loaded || !ttbr1_loaded) return EFI_COMPROMISED_DATA;
    return check_digest(file, hash, pins.image_sha);
}

static efi_status check_image(struct efi_system_table *st, struct efi_file *root)
{
    struct efi_file *file = NULL;
    efi_status status = root->open(root, &file, L"\\SnapbootCheck\\guest_image.bin", 1, 0);
    if (status) {
        say(st, L"GUEST IMAGE OPEN FAILED\r\n");
        return status;
    }
    struct q1n1_sha256 hash;
    struct snapboot_header header;
    q1n1_sha256_init(&hash);
    status = read_exact(file, &header, sizeof(header), &hash);
    if (status || !header_valid(&header)) {
        say(st, L"GUEST IMAGE HEADER REJECTED\r\n");
        if (!status) status = EFI_COMPROMISED_DATA;
    } else {
        uint64_t start = pins.base;
        uint64_t pages = pins.reserve_bytes / PAGE_BYTES;
        status = st->boot->allocate_pages(EFI_ALLOCATE_ADDRESS, EFI_LOADER_DATA, pages, &start);
        if (status) {
            say(st, L"CONTIGUOUS MEMORY RESERVATION FAILED\r\n");
        } else {
            if (start != pins.base) {
                say(st, L"FIRMWARE RETURNED UNEXPECTED MEMORY BASE\r\n");
                status = EFI_DEVICE_ERROR;
            } else {
                say(st, L"CONTIGUOUS MEMORY RESERVATION PASS\r\n");
                status = load_image(file, &header, &hash);
                if (status) say(st, L"GUEST IMAGE LOAD OR VERIFICATION FAILED\r\n");
                else {
                    hex_field(st, L"VERIFIED CHUNKS ", header.count);
                    say(st, L"GUEST IMAGE SHA256 PASS\r\n");
                }
            }
            efi_status released = st->boot->free_pages(start, pages);
            if (released) {
                hex_field(st, L"MEMORY RELEASE FAILED ", released);
                if (!status) status = released;
            } else {
                say(st, L"RESERVED PAGES RELEASED\r\n");
            }
        }
    }
    efi_status closed = file->close(file);
    return status ? status : closed;
}

efi_status efi_main(efi_handle handle, struct efi_system_table *st)
{
    say(st, L"SNAPBOOT PREFLIGHT BEGIN\r\n");
    uint64_t el;
    __asm__ volatile("mrs %0, CurrentEL" : "=r"(el));
    hex_field(st, L"FIRMWARE ENTRY EL ", el >> 2);
    hex_field(st, L"RESERVATION BASE ", pins.base);
    hex_field(st, L"RESERVATION BYTES ", pins.reserve_bytes);
    struct efi_file *root = NULL;
    efi_status status = open_boot_volume(st->boot, handle, &root);
    if (!status) {
        status = verify_monitor(root);
        if (status) say(st, L"MONITOR FILE VERIFICATION FAILED\r\n");
        else {
            say(st, L"MONITOR FILE SHA256 PASS\r\n");
            status = check_image(st, root);
        }
        efi_status closed = root->close(root);
        if (!status) status = closed;
    } else {
        say(st, L"BOOT VOLUME OPEN FAILED\r\n");
    }
    if (status) hex_field(st, L"SNAPBOOT PREFLIGHT FAILED ", status);
    else say(st, L"SNAPBOOT PREFLIGHT PASS\r\n");
    return status;
}
