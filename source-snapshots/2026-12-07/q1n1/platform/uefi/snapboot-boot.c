/* SPDX-License-Identifier: MIT */
/*
 * SNAPBOOT boot loader.
 *
 * A UEFI application that verifies a kernel-only SNAPBOOT bundle, places it at
 * the addresses its manifest measured on this machine, and hands control to
 * the EL2 monitor in the same boot.
 *
 * The monitor is entered with (out, work, work_bytes, params, 0) at EL2. Where
 * the firmware entered this application at EL1 the transition comes from
 * ExitBootServices: a loaded driver that performs the platform's Secure Launch
 * switches the CPU to EL2 as the last step of EBS, and this code continues
 * there. Where the application already runs at EL2 - QEMU's firmware does that
 * - the monitor is entered directly. The placement and the entry call are the
 * same code in both cases, so a QEMU run exercises everything except EBS.
 *
 * After EBS there is no console: the only output left is the framebuffer
 * captured before the jump, and the report the monitor leaves in memory.
 */
#include "efi.h"
#include "fbcon.h"
#include "sha256.h"
#include "yoga-image-read.h"
#if SNAPBOOT_YOGA_SINGLE_USER_PROBE
#if !SNAPBOOT_YOGA_PROGRESS_DIAG || !SNAPBOOT_YOGA_KEEP_SERIAL3 || !SNAPBOOT_YOGA_BOOT_TRIAL
#error "Single-user check requires the Yoga boot-args and serial console path"
#endif
#include "yoga-single-user.h"
#include "../../../Snapintosh/compat/early-stop.h"
#if SNAPBOOT_YOGA_METAL_INSTALL
#include "yoga-metal-stage.h"
#endif
#endif
#if SNAPBOOT_YOGA_USB_CONSOLE
#if !SNAPBOOT_YOGA_SINGLE_USER_PROBE || !SNAPBOOT_YOGA_METAL_INSTALL || !SNAPBOOT_YOGA_LAYOUT_PROFILE || SNAPBOOT_EL2_PT_MODE != 4
#error "Yoga USB console requires the staged guest, SNAPLOG profile and mode-4 EL2 mapping"
#endif
#include "yoga-usb-console.h"
static struct yoga_usb_console yoga_cdc;
static uint64_t yoga_cdc_dma;
#endif
#ifndef SNAPBOOT_YOGA_BOOT_PROFILE
#define SNAPBOOT_YOGA_BOOT_PROFILE 0
#endif
#ifndef SNAPBOOT_YOGA_TRACE_TIMING
#define SNAPBOOT_YOGA_TRACE_TIMING 1
#endif
#if SNAPBOOT_YOGA_BOOT_PROFILE && (!SNAPBOOT_YOGA_USB_LOG || !SNAPBOOT_YOGA_GPU_ADOPT)
#error "The Yoga boot profile requires USB log and GPU adoption"
#endif
#if SNAPBOOT_YOGA_THERMAL_PROFILE && !SNAPBOOT_YOGA_BOOT_PROFILE
#error "The Yoga thermal log requires the boot profile"
#endif
#if (SNAPBOOT_YOGA_LAYOUT_PROFILE || SNAPBOOT_YOGA_DVFS_PROFILE) && !SNAPBOOT_YOGA_BOOT_PROFILE
#error "The Yoga memory and DVFS diagnostics require the boot profile"
#endif
#if SNAPBOOT_YOGA_DVFS_PROFILE && (SNAPBOOT_YOGA_CPU_DVFS || SNAPBOOT_YOGA_DVFS_PROBE)
#error "The passive Yoga DVFS profile cannot be combined with a separate DVFS probe or boost"
#endif
#if SNAPBOOT_YOGA_RESUME_GUI_PROBE && (!SNAPBOOT_YOGA_PROGRESS_DIAG || SNAPBOOT_YOGA_SINGLE_USER_PROBE)
#error "The staged Yoga GUI job requires the normal boot-args path"
#endif
#if SNAPBOOT_YOGA_USB_LOG
#include "usb-msc-log.h"
#endif
#if SNAPBOOT_YOGA_LAYOUT_PROFILE
#include "yoga-memory-profile.h"
#endif
#if SNAPBOOT_YOGA_BOOT_PROFILE
static struct snap_usblog_boot_profile boot_profile;

/* The UEFI-side intervals end before EBS. Do not subtract them from EL2
 * physical-counter samples after the firmware hands off. */
static uint64_t uefi_ticks(void)
{
    uint64_t ticks;
    __asm__ volatile("isb; mrs %0, cntvct_el0" : "=r"(ticks) :: "memory");
    return ticks;
}
#endif
#if SNAP_YOGA_ACC_STOP_DIAG
#include "../../../Snapintosh/probes/xnuboot-acc-diag.h"
#endif
#if SNAP_YOGA_DART_POWERUP_DIAG
#include "../../../Snapintosh/probes/xnuboot-dart-diag.h"
#endif

#define PAGE_BYTES 4096u
#define EFI_ALLOCATE_ANY 0u
#define EFI_ALLOCATE_ADDRESS 2u
#define EFI_DEVICE_ERROR EFI_ERROR(7)
#define EFI_COMPROMISED_DATA EFI_ERROR(33)
#define READ_LIMIT (16u << 20)
#if SNAPBOOT_YOGA_BUFFERED_IMAGE
#define IMAGE_READ_CACHE_FALLBACK_BYTES (4u << 20)
#ifndef SNAPBOOT_YOGA_IMAGE_CACHE_BYTES
#define SNAPBOOT_YOGA_IMAGE_CACHE_BYTES IMAGE_READ_CACHE_FALLBACK_BYTES
#endif
_Static_assert(SNAPBOOT_YOGA_IMAGE_CACHE_BYTES >= IMAGE_READ_CACHE_FALLBACK_BYTES &&
               SNAPBOOT_YOGA_IMAGE_CACHE_BYTES <= READ_LIMIT &&
               SNAPBOOT_YOGA_IMAGE_CACHE_BYTES % PAGE_BYTES == 0, "image read cache size");
#endif
#ifndef SNAPBOOT_SKIP_GUEST_SHA
#define SNAPBOOT_SKIP_GUEST_SHA 0
#endif
#define MONITOR_LIMIT (1u << 20)
#define STACK_BYTES (256u << 10)
#define WATCHDOG_SECONDS 180u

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
 * from the removable file being loaded. */
#include "snapboot-pins.h"

#ifndef SNAPBOOT_EL2_PT_MODE
#define SNAPBOOT_EL2_PT_MODE 4
#endif
#ifndef SNAPBOOT_YOGA_SMP_CPUS
#define SNAPBOOT_YOGA_SMP_CPUS 6u
#endif
#ifndef SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS
#define SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS 22
#endif
_Static_assert(sizeof(struct snapboot_header) == 96, "SNAPBOOT v1 header");
_Static_assert(sizeof(struct snapboot_chunk) == 16, "SNAPBOOT v1 chunk");

#if SNAPBOOT_YOGA_METAL_UPGRADE
#include "yoga-metal-trust.h"
#include "yoga-metal-trust-pins.h"
_Static_assert(!SNAPBOOT_SKIP_GUEST_SHA, "Metal trust update needs a verified image");
#endif

/* Set once ExitBootServices has returned: no boot service may be called after
 * that, including the console this file prints through. */
static int console_gone;

static void say(struct efi_system_table *st, const char16 *line)
{
    if (!console_gone && st->console_out) st->console_out->output(st->console_out, line);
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
                                   struct efi_file **root,
                                   uint64_t *image_base, uint64_t *image_bytes)
{
    efi_guid loaded_guid = {0x5b1b31a1,0x9562,0x11d2,{0x8e,0x3f,0,0xa0,0xc9,0x69,0x72,0x3b}};
    efi_guid fs_guid = {0x964e5b22,0x6459,0x11d2,{0x8e,0x39,0,0xa0,0xc9,0x69,0x72,0x3b}};
    struct efi_loaded_image *image = NULL;
    struct efi_simple_fs *fs = NULL;
    efi_status status = bs->handle_protocol(handle, &loaded_guid, (void **)&image);
    if (status) return status;
    if (!image || !image->device) return EFI_NOT_FOUND;
    if (image_base) *image_base = (uint64_t)(uintptr_t)image->image_base;
    if (image_bytes) *image_bytes = image->image_size;
    status = bs->handle_protocol(image->device, &fs_guid, (void **)&fs);
    if (status) return status;
    return fs ? fs->open_volume(fs, root) : EFI_NOT_FOUND;
}

static efi_status read_image_file(struct efi_file *file, uint64_t *bytes, void *out)
{
#if SNAPBOOT_YOGA_BOOT_PROFILE
    const uint64_t begin = uefi_ticks();
#endif
    const efi_status status = file->read(file, bytes, out);
#if SNAPBOOT_YOGA_BOOT_PROFILE
    boot_profile.image_io.read_ticks += uefi_ticks() - begin;
    ++boot_profile.image_io.read_calls;
    if (!status) boot_profile.image_io.read_bytes += *bytes;
#endif
    return status;
}

static efi_status read_exact_progress(struct yoga_image_reader *reader, void *buffer, uint64_t size,
                                      struct q1n1_sha256 *hash, struct efi_system_table *st,
                                      uint64_t *progress_next)
{
    uint8_t *out = buffer;
    while (size) {
        uint64_t requested = size > READ_LIMIT ? READ_LIMIT : size;
        uint64_t bytes = requested;
        efi_status status = yoga_image_read(reader, &bytes, out, read_image_file);
        if (status) return status;
        if (!bytes || bytes > requested) return EFI_DEVICE_ERROR;
        if (hash) {
#if SNAPBOOT_YOGA_BOOT_PROFILE
            const uint64_t begin = uefi_ticks();
#endif
            q1n1_sha256_update(hash, out, (size_t)bytes);
#if SNAPBOOT_YOGA_BOOT_PROFILE
            boot_profile.image_io.sha_ticks += uefi_ticks() - begin;
#endif
            if (st && progress_next && *progress_next && hash->bytes >= *progress_next) {
                say(st, L".");
                while (hash->bytes >= *progress_next) *progress_next += (64u << 20);
            }
        } else if (st && progress_next && *progress_next) {
            if (*progress_next <= bytes) {
                say(st, L".");
                *progress_next = (64u << 20);
            } else {
                *progress_next -= bytes;
            }
        }
        out += bytes;
        size -= bytes;
    }
    return 0;
}

static efi_status read_exact(struct efi_file *file, void *buffer, uint64_t size,
                             struct q1n1_sha256 *hash)
{
    struct yoga_image_reader reader = {.file = file};
    return read_exact_progress(&reader, buffer, size, hash, NULL, NULL);
}

static efi_status check_digest(struct efi_file *file, struct q1n1_sha256 *hash,
                               const uint8_t expected[32])
{
    uint8_t extra, digest[32];
    uint64_t count = 1;
    efi_status status = read_image_file(file, &count, &extra);
    if (status) return status;
    if (count) return EFI_COMPROMISED_DATA;
#if SNAPBOOT_YOGA_BOOT_PROFILE
    const uint64_t begin = uefi_ticks();
#endif
    q1n1_sha256_final(hash, digest);
#if SNAPBOOT_YOGA_BOOT_PROFILE
    boot_profile.image_io.sha_ticks += uefi_ticks() - begin;
#endif
    for (unsigned i = 0; i < sizeof(digest); ++i)
        if (digest[i] != expected[i]) return EFI_COMPROMISED_DATA;
    return 0;
}

/* Place the monitor where this boot chose to put it; the blob is entered at its
 * first instruction and is position independent, exactly as the host upload is. */
static efi_status load_monitor(struct efi_file *root, uint64_t address)
{
    struct efi_file *file = NULL;
    efi_status status = root->open(root, &file, L"\\Snapboot\\xnuboot.bin", 1, 0);
    if (status) return status;
    struct q1n1_sha256 hash;
    q1n1_sha256_init(&hash);
    status = read_exact(file, (void *)(uintptr_t)address, pins.monitor_bytes, &hash);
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
           h->report == end - report_bytes &&
           h->work_bytes >= (64u << 20) && h->work_bytes <= h->report - h->work;
}

static int contains(const struct snapboot_chunk *chunk, uint64_t address)
{
    return address >= chunk->address && address - chunk->address < chunk->bytes;
}

static void flush_code(uint64_t address, uint64_t bytes);

static void sync_guest_image(uint64_t address, uint64_t bytes)
{
#if SNAPBOOT_YOGA_BOOT_PROFILE
    const uint64_t begin = uefi_ticks();
#endif
    flush_code(address, bytes);
#if SNAPBOOT_YOGA_BOOT_PROFILE
    boot_profile.timing.guest_sync_ticks += uefi_ticks() - begin;
#endif
}

/* Load the guest image straight into the reserved range: the chunks name the
 * physical addresses recorded in the manifest, and the monitor's stage 2 map
 * expects the image to already be there when it starts. */
static efi_status load_image(struct efi_system_table *st, struct yoga_image_reader *reader,
                             const struct snapboot_header *h, struct q1n1_sha256 *hash)
{
    uint64_t remaining = pins.image_bytes - sizeof(*h);
    uint64_t previous_end = pins.base;
    uint64_t progress_next = pins.image_bytes > (256u << 20) ? (64u << 20) : 0;
    int entry_loaded = 0, params_loaded = 0, ttbr1_loaded = 0;
    if (progress_next) say(st, L"LOADING GUEST IMAGE ");
    for (uint64_t i = 0; i < h->count; ++i) {
        struct snapboot_chunk chunk;
        if (remaining < sizeof(chunk)) return EFI_COMPROMISED_DATA;
        efi_status status = read_exact_progress(reader, &chunk, sizeof(chunk), hash, NULL, NULL);
        if (status) return status;
        remaining -= sizeof(chunk);
        uint64_t chunk_limit = pins.base + pins.reserve_bytes - (1u << 16);
        if (chunk.address < previous_end || chunk.address >= chunk_limit ||
            !chunk.bytes || chunk.bytes > chunk_limit - chunk.address || chunk.bytes > remaining)
            return EFI_COMPROMISED_DATA;
        status = read_exact_progress(reader, (void *)(uintptr_t)chunk.address, chunk.bytes, hash,
                                     progress_next ? st : NULL,
                                     progress_next ? &progress_next : NULL);
        if (status) return status;
#if SNAPBOOT_YOGA_SPARSE_IMAGE_SYNC
        sync_guest_image(chunk.address, chunk.bytes);
#endif
        previous_end = chunk.address + chunk.bytes;
        remaining -= chunk.bytes;
        entry_loaded |= contains(&chunk, pins.entry_pa);
        params_loaded |= contains(&chunk, h->params);
        ttbr1_loaded |= contains(&chunk, h->ttbr1);
    }
    if (progress_next) say(st, L"\r\n");
    if (remaining || !entry_loaded || !params_loaded || !ttbr1_loaded) return EFI_COMPROMISED_DATA;
    if (!hash) {
        uint8_t extra;
        uint64_t count = 1;
        efi_status eof = read_image_file(reader->file, &count, &extra);
        if (eof) return eof;
        return count ? EFI_COMPROMISED_DATA : 0;
    }
    return check_digest(reader->file, hash, pins.image_sha);
}

static efi_status load_guest(struct efi_system_table *st, struct efi_file *root,
                             struct snapboot_header *header)
{
    struct efi_file *file = NULL;
    efi_status status = root->open(root, &file, L"\\Snapboot\\guest_image.bin", 1, 0);
    if (status) {
        say(st, L"GUEST IMAGE OPEN FAILED\r\n");
        return status;
    }
    struct q1n1_sha256 hash_buf;
    struct q1n1_sha256 *hash = SNAPBOOT_SKIP_GUEST_SHA ? NULL : &hash_buf;
    if (hash) q1n1_sha256_init(hash);
    status = read_exact(file, header, sizeof(*header), hash);
    if (status || !header_valid(header)) {
        say(st, L"GUEST IMAGE HEADER REJECTED\r\n");
        if (!status) status = EFI_COMPROMISED_DATA;
    } else {
        uint64_t start = pins.base;
        uint64_t pages = pins.reserve_bytes / PAGE_BYTES;
#if SNAPBOOT_YOGA_BOOT_PROFILE
        const uint64_t begin = uefi_ticks();
#endif
        status = st->boot->allocate_pages(EFI_ALLOCATE_ADDRESS, EFI_LOADER_DATA, pages, &start);
#if SNAPBOOT_YOGA_BOOT_PROFILE
        boot_profile.image_io.reserve_ticks = uefi_ticks() - begin;
#endif
        if (status) {
            say(st, L"CONTIGUOUS MEMORY RESERVATION FAILED\r\n");
        } else if (start != pins.base) {
            say(st, L"FIRMWARE RETURNED UNEXPECTED MEMORY BASE\r\n");
            status = EFI_DEVICE_ERROR;
        } else {
            say(st, L"CONTIGUOUS MEMORY RESERVATION PASS\r\n");
            struct yoga_image_reader reader = {.file = file};
#if SNAPBOOT_YOGA_BUFFERED_IMAGE
            uint64_t cache_pages = SNAPBOOT_YOGA_IMAGE_CACHE_BYTES / PAGE_BYTES;
            uint64_t cache_address = 0;
            efi_status cache_status =
                st->boot->allocate_pages(EFI_ALLOCATE_ANY, EFI_LOADER_DATA, cache_pages, &cache_address);
#if SNAPBOOT_YOGA_IMAGE_CACHE_BYTES > IMAGE_READ_CACHE_FALLBACK_BYTES
            if (cache_status) {
                cache_pages = IMAGE_READ_CACHE_FALLBACK_BYTES / PAGE_BYTES;
                cache_address = 0;
                cache_status = st->boot->allocate_pages(EFI_ALLOCATE_ANY, EFI_LOADER_DATA, cache_pages, &cache_address);
            }
#endif
            if (!cache_status) {
                reader.cache = (void *)(uintptr_t)cache_address;
                reader.capacity = cache_pages * PAGE_BYTES;
                reader.unread = pins.image_bytes - sizeof(*header);
#if SNAPBOOT_YOGA_BOOT_PROFILE
                boot_profile.image_io.flags |= SNAP_USBLOG_IMAGE_IO_BUFFERED;
#endif
            }
#endif
            status = load_image(st, &reader, header, hash);
#if SNAPBOOT_YOGA_BUFFERED_IMAGE
            if (!cache_status) {
                efi_status released = st->boot->free_pages(cache_address, cache_pages);
                if (!status) status = released;
            }
#endif
            if (status) say(st, L"GUEST IMAGE LOAD OR VERIFICATION FAILED\r\n");
            else say(st, SNAPBOOT_SKIP_GUEST_SHA ? L"GUEST IMAGE FAST LOAD PASS\r\n"
                                                 : L"GUEST IMAGE SHA256 PASS\r\n");
        }
    }
    efi_status closed = file->close(file);
    return status ? status : closed;
}

static int acpi_eq(const void *a, const void *b, size_t n)
{
    const uint8_t *p = a, *q = b;
    while (n--) if (*p++ != *q++) return 0;
    return 1;
}

static int acpi_sum(const uint8_t *p, uint32_t n)
{
    uint8_t sum = 0;
    while (n--) sum += *p++;
    return !sum;
}

static uint32_t acpi_u32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t acpi_u64(const uint8_t *p)
{
    return acpi_u32(p) | ((uint64_t)acpi_u32(p + 4) << 32);
}

#if SNAPBOOT_YOGA_PMU_RTC
struct efi_time {
    uint16_t year;
    uint8_t month, day, hour, minute, second, pad1;
    uint32_t nanosecond;
    int16_t timezone;
    uint8_t daylight, pad2;
};
_Static_assert(sizeof(struct efi_time) == 16, "EFI_TIME ABI");

static int rtc_leap_year(unsigned year)
{
    return year % 4 == 0 && (year % 100 != 0 || year % 400 == 0);
}

static uint64_t rtc_utc_seed(const struct efi_time *time)
{
    static const uint8_t month_days[] = {31,28,31,30,31,30,31,31,30,31,30,31};
    if (time->year < 1970 || time->year > 2106 || time->month < 1 || time->month > 12 ||
        time->day < 1 || time->hour > 23 || time->minute > 59 || time->second > 59 ||
        time->nanosecond >= 1000000000 || time->timezone < -1440 || time->timezone > 1440 ||
        (time->daylight & ~3u))
        return 0;
    const int leap = rtc_leap_year(time->year);
    if (time->day > month_days[time->month - 1] + (time->month == 2 && leap)) return 0;
    uint64_t days = time->day - 1;
    for (unsigned year = 1970; year < time->year; ++year) days += 365 + rtc_leap_year(year);
    for (unsigned month = 1; month < time->month; ++month)
        days += month_days[month - 1] + (month == 2 && leap);
    /* UEFI reports LocalTime = UTC - TimeZone. An unknown zone is rejected. */
    int64_t seconds = (int64_t)(days * 86400 + time->hour * 3600 +
                              time->minute * 60 + time->second) + time->timezone * 60;
    if (seconds <= 0 || (uint64_t)seconds > UINT32_MAX) return 0;
    return (uint64_t)seconds * 1000000 + time->nanosecond / 1000;
}

static const char *enable_yoga_pmu_rtc(const struct snapboot_header *header,
                                       const struct efi_system_table *st, uint64_t *seed)
{
    /* Pinned j700ap-26A428 params ABI. Match the full nub-spmi0 descriptor
     * before replacing its empty virtual bus with the existing RTC model. */
    enum { MODEL_COUNT_OFFSET = 720, MODEL_WORDS = 8, MODEL_MAX = 128 };
    static const uint64_t expected_j700[MODEL_WORDS] = {
        9, UINT64_C(0x308700000), 0x18000, 0x14000, 0x4000, 487, 256, 256,
    };
    static const uint64_t expected_j614s_empty[MODEL_WORDS] = {
        9, UINT64_C(0x509000000), 0x18000, 0x14000, 0x4000, 832, 256, 256,
    };
    static const uint64_t expected_j614s_rtc[MODEL_WORDS] = {
        48, UINT64_C(0x509000000), 0x18000, 0x14000, 0x4000, 832, 0, UINT64_C(0xf715f704f802000e),
    };
    if (header->params < pins.base || header->params >= pins.guest_end ||
        pins.guest_end - header->params < MODEL_COUNT_OFFSET + 8)
        return "PARAMS INVALID";
    uint64_t *model_count = (void *)(uintptr_t)(header->params + MODEL_COUNT_OFFSET);
    const uint64_t count = *model_count;
    if (count > MODEL_MAX ||
        count * sizeof(expected_j700) > pins.guest_end - (header->params + MODEL_COUNT_OFFSET + 8))
        return "PARAMS INVALID";
    uint64_t *target = NULL;
    for (uint64_t n = 0; n < count; ++n) {
        uint64_t *model = model_count + 1 + n * MODEL_WORDS;
        if (model[1] != expected_j700[1] && model[1] != expected_j614s_empty[1]) continue;
        if (target ||
            (!acpi_eq(model, expected_j700, sizeof(expected_j700)) &&
             !acpi_eq(model, expected_j614s_empty, sizeof(expected_j614s_empty)) &&
             !acpi_eq(model, expected_j614s_rtc, sizeof(expected_j614s_rtc))))
            return "DESCRIPTOR MISMATCH";
        target = model;
    }
    if (!target) return "DESCRIPTOR MISSING";
    struct efi_time time;
    const char *source = "BUILD UTC";
    if (st->runtime_services) {
        efi_status (*get_time)(struct efi_time *, void *) =
            *(efi_status (**)(struct efi_time *, void *))
            ((uint8_t *)st->runtime_services + sizeof(efi_header));
        if (get_time && !get_time(&time, NULL)) {
            *seed = rtc_utc_seed(&time);
            if (*seed) source = "UEFI UTC";
        }
    }
    if (!*seed) *seed = SNAPBOOT_YOGA_RTC_BUILD_EPOCH_US;
    if (!*seed || *seed >= (UINT64_C(1) << 32) * 1000000) return "SEED INVALID";
    target[0] = 48; /* DEVICE_SPMI_PMU_RTC_V1 */
    target[6] = *seed;
    target[7] = UINT64_C(0xf715f704f802000e); /* PMU_RTC_CONTRACT */
#if SNAPBOOT_YOGA_SPARSE_IMAGE_SYNC
    flush_code((uint64_t)(uintptr_t)target, MODEL_WORDS * sizeof(*target));
#endif
    return source;
}
#endif

#if SNAPBOOT_YOGA_PROGRESS_DIAG
static const char *const iboot_timing_names[] = {
    "start-time", "debug-wait-start", "load-kernel-start", "populate-registry-time",
};

struct iboot_timing {
    uint64_t value;
    uint32_t length_field;
    int present;
};

enum iboot_timing_status {
    IBOOT_TIMING_BAD_BOOT_ARGS,
    IBOOT_TIMING_BAD_TREE,
    IBOOT_TIMING_NO_NODE,
    IBOOT_TIMING_FOUND,
};

static int adt_name_is(const uint8_t *data, uint32_t bytes, const char *name)
{
    for (uint32_t i = 0; i < bytes; ++i) {
        if (data[i] != (uint8_t)name[i]) return 0;
        if (!name[i]) return 1;
    }
    return 0;
}

static enum iboot_timing_status read_iboot_timing(const uint8_t *tree, uint32_t bytes,
                                                struct iboot_timing timing[4])
{
    uint32_t remaining[32] = {1};
    unsigned depth = 0;
    int chosen = 0;
    const uint8_t *cursor = tree, *end = tree + bytes;
    while (depth || remaining[0]) {
        if (!remaining[depth]) {
            --depth;
            continue;
        }
        --remaining[depth];
        if (end - cursor < 8) return IBOOT_TIMING_BAD_TREE;
        const uint32_t properties = acpi_u32(cursor);
        const uint32_t children = acpi_u32(cursor + 4);
        cursor += 8;
        const int candidate = depth == 2 && chosen;
        struct iboot_timing values[4] = {0};
        int node_matches = 0;
        for (uint32_t i = 0; i < properties; ++i) {
            if (end - cursor < 36) return IBOOT_TIMING_BAD_TREE;
            const uint32_t length_field = acpi_u32(cursor + 32);
            const uint32_t length = length_field & 0x7fffffffU;
            const uint32_t padded = (length + 3U) & ~3U;
            const uint8_t *value = cursor + 36;
            if ((uint64_t)(end - value) < padded) return IBOOT_TIMING_BAD_TREE;
            if ((depth == 1 || candidate) && adt_name_is(cursor, 32, "name"))
                node_matches = adt_name_is(value, length, depth == 1 ? "chosen" : "iBoot");
            if (candidate) {
                for (unsigned n = 0; n < 4; ++n) {
                    if (values[n].present || !adt_name_is(cursor, 32, iboot_timing_names[n]))
                        continue;
                    values[n].present = 1;
                    values[n].length_field = length_field;
                    if (length == 4) values[n].value = acpi_u32(value);
                    if (length == 8) values[n].value = acpi_u64(value);
                    break;
                }
            }
            cursor = value + padded;
        }
        if (depth == 1) chosen = node_matches;
        if (candidate && node_matches) {
            for (unsigned n = 0; n < 4; ++n) timing[n] = values[n];
            return IBOOT_TIMING_FOUND;
        }
        if (children) {
            if (depth + 1 == sizeof(remaining) / sizeof(*remaining))
                return IBOOT_TIMING_BAD_TREE;
            remaining[++depth] = children;
        }
    }
    return IBOOT_TIMING_NO_NODE;
}

static uint8_t *yoga_boot_args(const struct snapboot_header *header)
{
    /* For the pinned Yoga handoff, params is at +0xc000 and x1 points to
     * boot_args at +0x1000. The builder maps the handoff linearly below XNU. */
    if (header->params < pins.base || header->params - pins.base < 0xb000)
        return NULL;
    const uint64_t args_pa = header->params - 0xb000;
    if (args_pa >= pins.guest_end || pins.guest_end - args_pa < 0x480) return NULL;
    uint8_t *args = (void *)(uintptr_t)args_pa;
    const uint64_t virt_base = acpi_u64(args + 8);
    const uint64_t phys_base = acpi_u64(args + 16);
    if (acpi_u32(args) != 0x00020001 || virt_base < header->x1 ||
        phys_base < args_pa || phys_base > pins.guest_end ||
        virt_base - header->x1 != phys_base - args_pa)
        return NULL;
    return args;
}

static enum iboot_timing_status capture_iboot_timing(const struct snapboot_header *header,
                                                   const uint8_t *args,
                                                   struct iboot_timing timing[4])
{
    if (!args) return IBOOT_TIMING_BAD_BOOT_ARGS;
    const uint64_t args_pa = (uint64_t)(uintptr_t)args;
    const uint64_t virt_base = acpi_u64(args + 8);
    const uint64_t dt_va = acpi_u64(args + 0x60);
    const uint32_t dt_bytes = acpi_u32(args + 0x68);
    if (dt_va < header->x1 || dt_va > virt_base || dt_bytes < 8 ||
        dt_va - header->x1 > pins.guest_end - args_pa ||
        dt_bytes > virt_base - dt_va)
        return IBOOT_TIMING_BAD_BOOT_ARGS;
    const uint64_t dt_pa = args_pa + (dt_va - header->x1);
    if (dt_bytes > pins.guest_end - dt_pa) return IBOOT_TIMING_BAD_BOOT_ARGS;
    return read_iboot_timing((const void *)(uintptr_t)dt_pa, dt_bytes, timing);
}

#if SNAPBOOT_YOGA_NO_PROGRESS || SNAPBOOT_YOGA_RESUME_GUI_PROBE
static const char *set_boot_arg(uint8_t *args, const char *flag, unsigned flag_bytes)
{
    enum { COMMAND_LINE_OFFSET = 0x6c, COMMAND_LINE_BYTES = 1024 };
    if (!args) return "BOOT ARGS INVALID";
    uint8_t *line = args + COMMAND_LINE_OFFSET;
    unsigned len = 0;
    while (len < COMMAND_LINE_BYTES && line[len]) ++len;
    if (len == COMMAND_LINE_BYTES) return "COMMAND LINE INVALID";
    for (unsigned start = 0; start < len;) {
        while (start < len && (line[start] == ' ' || line[start] == '\t')) ++start;
        unsigned end = start;
        while (end < len && line[end] != ' ' && line[end] != '\t') ++end;
        if (end - start == flag_bytes - 1 && acpi_eq(line + start, flag, flag_bytes - 1))
            return "PRESENT";
        start = end;
    }
    if (len + !!len + flag_bytes > COMMAND_LINE_BYTES) return "NO SPACE";
    if (len) line[len++] = ' ';
    for (unsigned n = 0; n < flag_bytes; ++n) line[len + n] = (uint8_t)flag[n];
#if SNAPBOOT_YOGA_SPARSE_IMAGE_SYNC
    flush_code((uint64_t)(uintptr_t)line, len + flag_bytes);
#endif
    return "ADDED";
}
#endif

#if SNAPBOOT_YOGA_SINGLE_USER_PROBE
static struct yoga_single_user single_user;
#define YOGA_SU_SESSION UINT64_C(0x3152535541474f59) /* "YOGAUSR1" */

#if SNAPBOOT_YOGA_METAL_INSTALL
static struct yoga_metal_stage metal_stage;

#if SNAPBOOT_YOGA_METAL_UPGRADE
static int init_yoga_metal_trust(const struct snapboot_header *header)
{
    /* Layout pinned to the run198 monitor and image in snapboot-pins.h. */
    const uint64_t bytes = YOGA_TRUST_HEADER + (YOGA_TRUST_BASE_COUNT + 2) * YOGA_TRUST_ROW;
    const uint64_t payload_span = (bytes + YOGA_TRUST_PAGE - 1) & ~(YOGA_TRUST_PAGE - 1);
    const uint64_t span = YOGA_TRUST_PAGE + payload_span;
    const uint64_t params_end = (YOGA_TRUST_PARAM_WORD + 3) * sizeof(uint64_t);
    if (header->params != YOGA_TRUST_PARAMS_PA || header->params < pins.base ||
        header->params > pins.guest_end || params_end > pins.guest_end - header->params)
        return 0;
    uint64_t *params = (void *)(uintptr_t)header->params;
    uint64_t *trust = params + YOGA_TRUST_PARAM_WORD;
    uint64_t pa = trust[0];
    if ((pa & (YOGA_TRUST_PAGE - 1)) || pa < pins.base || pa > pins.guest_end ||
        span > pins.guest_end - pa || trust[2] != bytes ||
        (pa < header->params + params_end && header->params < pa + span))
        return 0;
    uint8_t *cache = (void *)(uintptr_t)(pa + YOGA_TRUST_PAGE);
#ifdef YOGA_TRUST_ADDITIONS
    if (!yoga_metal_trust_add_rows(cache, bytes, payload_span, YOGA_TRUST_BASE_COUNT,
                                   yoga_trust_base_sha, yoga_trust_old, yoga_trust_next,
                                   YOGA_TRUST_ADDITIONS))
        return 0;
    trust[2] = bytes + YOGA_TRUST_ADDITIONS * YOGA_TRUST_ROW;
#else
    if (!yoga_metal_trust_add(cache, bytes, payload_span, YOGA_TRUST_BASE_COUNT,
                              yoga_trust_base_sha, yoga_trust_old, yoga_trust_next))
        return 0;
    trust[2] = bytes + YOGA_TRUST_ROW;
#endif
    flush_code((uint64_t)(uintptr_t)cache, trust[2]);
    flush_code((uint64_t)(uintptr_t)&trust[2], sizeof(trust[2]));
    return 1;
}
#endif

static int init_yoga_metal_stage(const struct snapboot_header *header)
{
    const uint64_t tail = YOGA_METAL_TAIL_PA;
    const uint64_t end = tail + 0x100000;
    if (tail < pins.guest_end || header->work > tail ||
        header->work_bytes > tail - header->work || end > header->report ||
        end > pins.base + pins.reserve_bytes)
        return 0;
    uint8_t *memory = (void *)(uintptr_t)tail;
    const uint8_t *gpt = memory + 255 * 4096;
    if (!acpi_eq(gpt, "EFI PART", 8) ||
        acpi_u64(gpt + 24) != YOGA_METAL_DISK_BLOCKS - 1 ||
        acpi_u64(gpt + 72) != YOGA_METAL_DISK_BLOCKS - 5 ||
        acpi_u32(gpt + 80) != 128 || acpi_u32(gpt + 84) != 128)
        return 0;
    const uint8_t *entries = memory + 251 * 4096;
    for (unsigned i = 0; i < 128; ++i) {
        const uint64_t first = acpi_u64(entries + i * 128 + 32);
        const uint64_t last = acpi_u64(entries + i * 128 + 40);
        if (first > last || last >= YOGA_METAL_TAIL_LBA) return 0;
    }
    for (unsigned i = 0; i < YOGA_METAL_DATA_BYTES + YOGA_METAL_CHUNK_BYTES; ++i)
        if (memory[i]) return 0;
    metal_stage.tail = memory;
    yoga_metal_copy(memory, yoga_metal_script, YOGA_METAL_SCRIPT_BYTES);
    flush_code(tail, YOGA_METAL_SCRIPT_BYTES);
#ifdef YOGA_DISPLAY_PROBE_BYTES
    yoga_display_probe_seed(memory);
    flush_code(tail + YOGA_DISPLAY_PROBE_OFFSET, YOGA_DISPLAY_PROBE_BYTES);
#endif
    return 1;
}
#endif

static uint64_t yoga_single_user_call(uint64_t op, uint64_t a1, uint64_t a2, uint64_t a3)
{
    uint64_t now, hz;
    __asm__ volatile("isb; mrs %0, cntpct_el0; mrs %1, cntfrq_el0"
                     : "=r"(now), "=r"(hz) :: "memory");
    if (op == Q1N1_CALL_ARM) {
        if (a1 != YOGA_SU_SESSION || !hz) return Q1N1_CALL_E_ARGS;
        single_user.next_ticks = now + 30 * hz;
#if SNAPBOOT_YOGA_USB_CONSOLE
        yoga_usb_console_start(&yoga_cdc, (void *)(uintptr_t)yoga_cdc_dma);
#if SNAPBOOT_YOGA_USB_ROLE_RETRY
        yoga_usb_console_arm_role_retry(&yoga_cdc, now, hz);
#endif
#endif
        return 0;
    }
    if (op == Q1N1_CALL_DISARM) {
#if SNAPBOOT_YOGA_USB_CONSOLE
        yoga_usb_console_stop(&yoga_cdc);
#endif
        return 0;
    }
    if (op != Q1N1_CALL_POLL) return Q1N1_CALL_E_OP;
    if (!a1 || a2 != sizeof(struct q1n1_stop_latch)) return Q1N1_CALL_E_ARGS;
    struct q1n1_console_view *view = (void *)(uintptr_t)a3;
    const uint64_t result = yoga_single_user_poll(&single_user, view, now, hz);
#if SNAPBOOT_YOGA_USB_CONSOLE
    if (result == 1) yoga_metal_poll(&metal_stage, view);
    if (result != Q1N1_CALL_E_ARGS) {
#if SNAPBOOT_YOGA_USB_ROLE_RETRY
        yoga_usb_console_retry_role(&yoga_cdc, (void *)(uintptr_t)yoga_cdc_dma, now, hz);
#endif
        yoga_usb_console_poll(&yoga_cdc, view, result == 1 && metal_stage.installed);
    }
#ifdef SNAPBOOT_YOGA_CDC_LEASE
    if (result != Q1N1_CALL_E_ARGS && yoga_usb_console_heartbeat(&yoga_cdc, now, hz))
        return Q1N1_CALL_CDC_RENEW;
#endif
    return result == Q1N1_CALL_E_ARGS ? result : 0;
#else
#if SNAPBOOT_YOGA_METAL_INSTALL
    if (result == 1) {
        yoga_metal_poll(&metal_stage, view);
        return 0; /* The native shell continues multi-user boot after install. */
    }
#else
    if (result == 1) {
        struct q1n1_stop_latch *reply = (void *)(uintptr_t)a1;
        reply->magic = Q1N1_STOP_LATCH_MAGIC;
        reply->session = YOGA_SU_SESSION;
        reply->nonce = 1;
        reply->reason = EARLY_STOP_REASON_OPERATOR;
        reply->delay_s = 0;
        reply->latched_ticks = now;
    }
#endif
    return result;
#endif
}

static int arm_yoga_single_user(const struct snapboot_header *header, uint8_t *args)
{
    /* Bound to the exact installed image manifest by the opt-in loader build. */
    if (!args || header->params != pins.base + 0xc000) return 0;
    const uint64_t pa = header->params + SNAPBOOT_YOGA_EARLY_STOP_WORD * sizeof(uint64_t);
    if (pa < header->params || pa >= pins.guest_end ||
        pins.guest_end - pa < sizeof(struct early_stop_params)) return 0;
    uint64_t *words = (void *)(uintptr_t)pa;
    for (unsigned i = 0; i < EARLY_STOP_PARAMS_WORDS; ++i)
        if (words[i]) return 0;
    enum { COMMAND_LINE_OFFSET = 0x6c, COMMAND_LINE_BYTES = 1024 };
#ifdef SNAPBOOT_YOGA_SINGLE_USER_ARGS
    static const char single_user_flag[] = SNAPBOOT_YOGA_SINGLE_USER_ARGS;
#else
    static const char single_user_flag[] = " -s";
#endif
    uint8_t *line = args + COMMAND_LINE_OFFSET;
    unsigned length = 0;
    while (length < COMMAND_LINE_BYTES && line[length]) ++length;
    if (length > COMMAND_LINE_BYTES - sizeof(single_user_flag)) return 0;
    for (unsigned i = 0; i < sizeof(single_user_flag); ++i)
        line[length + i] = (uint8_t)single_user_flag[i];
    flush_code((uint64_t)(uintptr_t)line, length + sizeof(single_user_flag));

    struct early_stop_params *stop = (void *)(uintptr_t)pa;
    stop->flags = EARLY_STOP_F_HOST | EARLY_STOP_F_CONSOLE;
    stop->max_delay_s = 1;
    stop->host_call = (uint64_t)(uintptr_t)yoga_single_user_call;
    stop->host_poll_ms = 100;
    stop->session = YOGA_SU_SESSION;
    flush_code(pa, sizeof(*stop));
    return 1;
}
#endif

#if SNAPBOOT_YOGA_PANEL_CONSOLE
static void wr_le64(uint8_t *p, uint64_t v)
{
    for (unsigned i = 0; i < 8; ++i) p[i] = (uint8_t)((v >> (i * 8)) & 0xffu);
}

static int enable_yoga_panel_console(const struct snapboot_header *header, uint8_t *boot_args,
                                     uint64_t fb_base, uint64_t fb_bytes, uint32_t fb_format,
                                     uint32_t fb_width, uint32_t fb_height, uint32_t fb_stride)
{
    enum {
        PARAM_MEM_LOW = 30,
        PARAM_MEM_HIGH = 31,
        PARAM_FB_PA = 32,
        PARAM_FB_SPAN = 33,
        COMMAND_LINE_OFFSET = 0x6c,
        COMMAND_LINE_BYTES = 1024,
    };
    if (!header || !boot_args || !fb_base || !fb_bytes) return 0;
    if (fb_format != 0 && fb_format != 1) return 0;
    if (!fb_width || !fb_height || fb_stride < fb_width) return 0;
    const uint64_t stride_bytes = (uint64_t)fb_stride * 4ull;
    const uint64_t raw_bytes = stride_bytes * (uint64_t)fb_height;
    if (!raw_bytes || raw_bytes > fb_bytes) return 0;
    const uint64_t panel_lo = fb_base & ~UINT64_C(0x3fff);
    const uint64_t panel_hi = (fb_base + raw_bytes + UINT64_C(0x3fff)) & ~UINT64_C(0x3fff);
    if (panel_hi <= panel_lo) return 0;
    const uint64_t panel_span = panel_hi - panel_lo;
    /* Keep the panel strictly clear of guest DRAM [pins.base, pins.guest_end). */
    if (!(panel_hi <= pins.base || panel_lo >= pins.guest_end)) return 0;
    if (header->params < pins.base ||
        header->params > pins.guest_end - (PARAM_FB_SPAN + 1) * sizeof(uint64_t))
        return 0;

    uint64_t *params = (uint64_t *)(uintptr_t)header->params;
    if (params[PARAM_MEM_LOW] != pins.base || params[PARAM_MEM_HIGH] != pins.guest_end ||
        params[PARAM_FB_PA] != 0 || params[PARAM_FB_SPAN] != 0)
        return 0;

    params[PARAM_FB_PA] = panel_lo;
    params[PARAM_FB_SPAN] = panel_span;

    /* Boot_Video: v_baseAddr, v_display (0 = kPETextMode), v_rowBytes, v_width, v_height, v_depth. */
    wr_le64(boot_args + 0x28, fb_base);
    wr_le64(boot_args + 0x30, 0ull);
    wr_le64(boot_args + 0x38, stride_bytes);
    wr_le64(boot_args + 0x40, (uint64_t)fb_width);
    wr_le64(boot_args + 0x48, (uint64_t)fb_height);
    wr_le64(boot_args + 0x50, 32ull);

#if !SNAPBOOT_YOGA_KEEP_SERIAL3
    /* Clear bit 0 of serial=3 -> serial=2 so XNU draws live -v console on the panel. */
    uint8_t *line = boot_args + COMMAND_LINE_OFFSET;
    for (unsigned i = 0; i + 8 < COMMAND_LINE_BYTES && line[i]; ++i) {
        if (acpi_eq(line + i, "serial=3", 8) &&
            (i == 0 || line[i - 1] == ' ' || line[i - 1] == '\t') &&
            (line[i + 8] == '\0' || line[i + 8] == ' ' || line[i + 8] == '\t')) {
            line[i + 7] = '2';
            break;
        }
    }
#endif
    return 1;
}
#endif

#if SNAPBOOT_YOGA_DEFER_MINIMAL
struct adt_defer_spec {
    uint8_t depth;
    uint8_t parent_state;
    const char *name;
    uint32_t phandle;
    uint8_t sha256[32];
};

static void wr_le32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)(v & 0xffu);
    p[1] = (uint8_t)((v >> 8) & 0xffu);
    p[2] = (uint8_t)((v >> 16) & 0xffu);
    p[3] = (uint8_t)((v >> 24) & 0xffu);
}

static int adt_prop_prefix(const uint8_t name[32], const char *prefix)
{
    for (unsigned i = 0; prefix[i]; ++i) {
        if (i >= 32 || name[i] != (uint8_t)prefix[i]) return 0;
    }
    return 1;
}

static int adt_prop_suffix(const uint8_t name[32], const char *suffix)
{
    unsigned nlen = 0, slen = 0;
    while (nlen < 32 && name[nlen]) ++nlen;
    while (suffix[slen]) ++slen;
    if (nlen < slen) return 0;
    for (unsigned i = 0; i < slen; ++i) {
        if (name[nlen - slen + i] != (uint8_t)suffix[i]) return 0;
    }
    return 1;
}

static int adt_is_provider_prop(const uint8_t name[32])
{
    return adt_prop_prefix(name, "function-") ||
           adt_prop_suffix(name, "-parent") ||
           adt_prop_suffix(name, "-phandle") ||
           adt_name_is(name, 32, "msi-parent-controller") ||
           adt_name_is(name, 32, "amfm-managed-port-control") ||
           adt_name_is(name, 32, "usb-port");
}

static int adt_phandle_in_specs(uint32_t phandle, const struct adt_defer_spec *specs, unsigned count)
{
    for (unsigned i = 0; i < count; ++i) {
        if (specs[i].phandle == phandle) return 1;
    }
    return 0;
}

/* Validate exact leaf identities, SHA-256 digests, and absence of live phandle
 * references before mutating the in-memory ADT. Zero bytes change on refusal. */
static const char *defer_adt_minimal_nodes(uint8_t *tree, uint32_t *bytes_io,
                                           const struct adt_defer_spec *specs,
                                           unsigned spec_count)
{
    if (!tree || !bytes_io || *bytes_io < 8 || !specs || spec_count == 0 || spec_count > 8)
        return "BAD ARGS";
    const uint32_t dt_bytes = *bytes_io;
    uint32_t remaining[32] = {1};
    uint32_t parent_nchildren_off[32] = {0};
    uint8_t path_state[32] = {0};
    unsigned depth = 0;
    uint32_t found_mask = 0;
    struct {
        uint32_t start, end, parent_off;
    } spans[8];
    const uint8_t *cursor = tree, *end = tree + dt_bytes;

    while (depth || remaining[0]) {
        if (!remaining[depth]) {
            --depth;
            continue;
        }
        --remaining[depth];
        if (end - cursor < 8) return "BAD TREE";
        const uint32_t node_start = (uint32_t)(cursor - tree);
        const uint32_t properties = acpi_u32(cursor);
        const uint32_t children = acpi_u32(cursor + 4);
        cursor += 8;

        const uint8_t pstate = depth ? path_state[depth - 1] : 0;
        const uint8_t *name_val = NULL;
        uint32_t name_len = 0;
        int has_placeholder = 0;
        int has_phandle = 0;
        uint32_t node_phandle = 0;
        const uint8_t *props_start = cursor;

        for (uint32_t i = 0; i < properties; ++i) {
            if (end - cursor < 36) return "BAD TREE";
            const uint32_t length_field = acpi_u32(cursor + 32);
            if (length_field & 0x80000000u) has_placeholder = 1;
            const uint32_t length = length_field & 0x7fffffffu;
            const uint32_t padded = (length + 3u) & ~3u;
            const uint8_t *value = cursor + 36;
            if ((uint64_t)(end - value) < padded) return "BAD TREE";
            if (adt_name_is(cursor, 32, "name")) {
                name_val = value;
                name_len = length;
            } else if (adt_name_is(cursor, 32, "AAPL,phandle") && length == 4) {
                has_phandle = 1;
                node_phandle = acpi_u32(value);
            }
            cursor = value + padded;
        }
        const uint32_t node_end = (uint32_t)(cursor - tree);

        int match_idx = -1;
        if (name_val && depth >= 1) {
            for (unsigned s = 0; s < spec_count; ++s) {
                if (specs[s].depth == depth && specs[s].parent_state == pstate &&
                    adt_name_is(name_val, name_len, specs[s].name)) {
                    match_idx = (int)s;
                    break;
                }
            }
        }

        if (match_idx >= 0) {
            if (found_mask & (1u << (unsigned)match_idx)) return "DUPLICATE";
            if (children != 0) return "NOT LEAF";
            if (has_placeholder) return "PLACEHOLDER";
            if (!has_phandle || node_phandle != specs[match_idx].phandle) return "PHANDLE MISMATCH";
            struct q1n1_sha256 h;
            uint8_t digest[32];
            q1n1_sha256_init(&h);
            q1n1_sha256_update(&h, tree + node_start, node_end - node_start);
            q1n1_sha256_final(&h, digest);
            for (unsigned i = 0; i < 32; ++i) {
                if (digest[i] != specs[match_idx].sha256[i]) return "HASH MISMATCH";
            }
            found_mask |= 1u << (unsigned)match_idx;
            spans[match_idx].start = node_start;
            spans[match_idx].end = node_end;
            spans[match_idx].parent_off = parent_nchildren_off[depth];
        } else {
            if (has_phandle && adt_phandle_in_specs(node_phandle, specs, spec_count))
                return "PHANDLE ALIAS";
            const uint8_t *p = props_start;
            for (uint32_t i = 0; i < properties; ++i) {
                const uint32_t length = acpi_u32(p + 32) & 0x7fffffffu;
                const uint32_t padded = (length + 3u) & ~3u;
                const uint8_t *value = p + 36;
                if (length >= 4 && adt_is_provider_prop(p) &&
                    adt_phandle_in_specs(acpi_u32(value), specs, spec_count)) {
                    return "LIVE REF";
                }
                p = value + padded;
            }
        }

        uint8_t my_state = 0;
        if (depth == 0) my_state = 1;
        else if (depth == 1 && pstate == 1 && name_val && adt_name_is(name_val, name_len, "arm-io"))
            my_state = 2;
        else if (depth == 2 && pstate == 2 && name_val && adt_name_is(name_val, name_len, "pmgr"))
            my_state = 3;

        if (children) {
            if (depth + 1 == sizeof(remaining) / sizeof(*remaining)) return "BAD TREE";
            path_state[depth] = my_state;
            ++depth;
            remaining[depth] = children;
            parent_nchildren_off[depth] = node_start + 4u;
        }
    }

    if ((uint32_t)(cursor - tree) != dt_bytes) return "TRAILING BYTES";
    if (found_mask != ((1u << spec_count) - 1u)) return "MISSING NODE";

    /* Pass 2: all checks succeeded. Decrement parent child counts first. */
    for (unsigned i = 0; i < spec_count; ++i) {
        uint32_t cnt = acpi_u32(tree + spans[i].parent_off);
        if (!cnt) return "BAD PARENT";
        wr_le32(tree + spans[i].parent_off, cnt - 1u);
    }

    /* Sort removed spans ascending by start offset and compact in place. */
    for (unsigned i = 1; i < spec_count; ++i) {
        uint32_t s = spans[i].start, e = spans[i].end, po = spans[i].parent_off;
        unsigned j = i;
        while (j > 0 && spans[j - 1].start > s) {
            spans[j] = spans[j - 1];
            --j;
        }
        spans[j].start = s;
        spans[j].end = e;
        spans[j].parent_off = po;
    }
    for (unsigned i = 0; i < spec_count; ++i) {
        if (spans[i].start >= spans[i].end ||
            (i + 1 < spec_count && spans[i].end > spans[i + 1].start))
            return "OVERLAP";
    }

    uint32_t dst = 0, src = 0;
    for (unsigned i = 0; i < spec_count; ++i) {
        const uint32_t keep = spans[i].start - src;
        if (dst != src) {
            for (uint32_t k = 0; k < keep; ++k) tree[dst + k] = tree[src + k];
        }
        dst += keep;
        src = spans[i].end;
    }
    const uint32_t tail = dt_bytes - src;
    if (dst != src) {
        for (uint32_t k = 0; k < tail; ++k) tree[dst + k] = tree[src + k];
    }
    dst += tail;
    for (uint32_t k = dst; k < dt_bytes; ++k) tree[k] = 0;
    *bytes_io = dst;
    return "OK 4/4";
}

static const char *defer_yoga_minimal_subtrees(const struct snapboot_header *header,
                                               uint8_t *args,
                                               uint32_t *old_bytes_out,
                                               uint32_t *new_bytes_out)
{
    static const struct adt_defer_spec specs[4] = {
        {
            2, 2, "avd", 0xf0u,
            {
                0xd4,0xeb,0x61,0xee,0x06,0xb6,0x31,0x00,
                0xf5,0x47,0x17,0xf3,0x1e,0xd7,0xb1,0x01,
                0x03,0x14,0x57,0x37,0xa9,0xc9,0xb5,0x58,
                0x97,0x3d,0x2e,0xd3,0x59,0x7c,0x5a,0x80,
            },
        },
        {
            2, 2, "apr", 0xf5u,
            {
                0x66,0x65,0xb7,0xe5,0x14,0x1c,0x8b,0x75,
                0x66,0xb1,0x8b,0x14,0x08,0xdd,0x32,0x8c,
                0x61,0xdd,0x1b,0xb2,0x09,0x3b,0x23,0x14,
                0x6e,0x93,0x52,0x99,0x2a,0xd5,0x40,0x4c,
            },
        },
        {
            3, 3, "clpc", 0x6bu,
            {
                0x23,0x7b,0x1e,0x09,0x8b,0x51,0x31,0x32,
                0x30,0x1b,0x28,0x8e,0xf9,0xad,0xba,0x81,
                0x4e,0xbd,0xc0,0xc4,0x46,0xac,0xf6,0xab,
                0x21,0x55,0x8d,0x39,0x93,0xa7,0xf6,0xca,
            },
        },
        {
            2, 2, "scaler0", 0xdbu,
            {
                0xae,0x49,0x79,0x7b,0xf3,0x37,0xcc,0xfb,
                0xbb,0x91,0xb8,0xb7,0x7d,0xbc,0x7f,0x53,
                0x7f,0xde,0x77,0xb4,0x97,0xd4,0xd6,0xa3,
                0x12,0x29,0x42,0x7d,0xb1,0x45,0x18,0x1a,
            },
        },
    };
    if (old_bytes_out) *old_bytes_out = 0;
    if (new_bytes_out) *new_bytes_out = 0;
    if (!args) return "BOOT ARGS INVALID";
    const uint64_t args_pa = (uint64_t)(uintptr_t)args;
    const uint64_t virt_base = acpi_u64(args + 8);
    const uint64_t dt_va = acpi_u64(args + 0x60);
    uint32_t dt_bytes = acpi_u32(args + 0x68);
    if (dt_va < header->x1 || dt_va > virt_base || dt_bytes < 8 ||
        dt_va - header->x1 > pins.guest_end - args_pa ||
        dt_bytes > virt_base - dt_va)
        return "BOOT ARGS INVALID";
    const uint64_t dt_pa = args_pa + (dt_va - header->x1);
    if (dt_bytes > pins.guest_end - dt_pa) return "BOOT ARGS INVALID";
#if SNAPBOOT_YOGA_SPARSE_IMAGE_SYNC
    const uint32_t previous_bytes = dt_bytes;
#endif
    if (old_bytes_out) *old_bytes_out = dt_bytes;
    const char *res = defer_adt_minimal_nodes((uint8_t *)(uintptr_t)dt_pa, &dt_bytes, specs, 4);
    if (new_bytes_out) *new_bytes_out = dt_bytes;
    if (acpi_eq(res, "OK", 2)) {
        wr_le32(args + 0x68, dt_bytes);
#if SNAPBOOT_YOGA_SPARSE_IMAGE_SYNC
        flush_code(dt_pa, previous_bytes);
        flush_code(args_pa + 0x68, sizeof(uint32_t));
#endif
    }
    return res;
}
#endif

static void show_iboot_timing(enum iboot_timing_status status, const struct iboot_timing timing[4])
{
    fbcon_at(0, 52);
    fbcon_puts("/CHOSEN/IBOOT ");
    switch (status) {
    case IBOOT_TIMING_BAD_BOOT_ARGS: fbcon_puts("BOOT ARGS INVALID"); return;
    case IBOOT_TIMING_BAD_TREE: fbcon_puts("ADT INVALID"); return;
    case IBOOT_TIMING_NO_NODE: fbcon_puts("NODE MISSING"); return;
    case IBOOT_TIMING_FOUND: fbcon_puts("TIMING PROPERTIES"); break;
    }
    for (unsigned n = 0; n < 4; ++n) {
        fbcon_at(1 + n, 52);
        fbcon_puts(iboot_timing_names[n]);
        fbcon_puts(" ");
        if (!timing[n].present) {
            fbcon_puts("MISSING");
            continue;
        }
        const uint32_t length = timing[n].length_field & 0x7fffffffU;
        fbcon_puts("LEN "); fbcon_dec(length);
        if (length == 4) {
            fbcon_puts(" U32 "); fbcon_hex(timing[n].value);
        } else {
            fbcon_puts(" EXPECTED 4");
            if (length == 8) {
                fbcon_puts(" LE "); fbcon_hex(timing[n].value);
            }
        }
        if (timing[n].length_field >> 31) fbcon_puts(" PLACEHOLDER");
    }
}

static void show_boot_video(int available, uint64_t width, uint64_t height, uint64_t base)
{
    fbcon_at(6, 52);
    if (!available) {
        fbcon_puts("BOOT VIDEO UNAVAILABLE");
        return;
    }
    fbcon_puts("BOOT VIDEO W "); fbcon_dec(width);
    fbcon_puts(" H "); fbcon_dec(height);
    fbcon_puts(" BASE "); fbcon_hex(base);
}
#endif

static uint32_t mmio_rd32(uint64_t addr) { return *(volatile uint32_t *)(uintptr_t)addr; }
#if SNAPBOOT_YOGA_USB_CONSOLE
uint32_t qdwc3_rd(uintptr_t address) { return mmio_rd32(address); }
void qdwc3_wr(uintptr_t address, uint32_t value) { *(volatile uint32_t *)address = value; }
void qdwc3_delay_us(uint64_t us)
{
    uint64_t hz, start, now;
    __asm__ volatile("isb; mrs %0, cntpct_el0; mrs %1, cntfrq_el0"
                     : "=r"(start), "=r"(hz) :: "memory");
    const uint64_t ticks = (us * hz) / 1000000;
    do __asm__ volatile("yield; mrs %0, cntpct_el0" : "=r"(now));
    while (now - start < ticks);
}
#endif
static void mmio_wr32(uint64_t addr, uint32_t v) { *(volatile uint32_t *)(uintptr_t)addr = v; }
static uint64_t mmio_rd64(uint64_t addr) { return *(volatile uint64_t *)(uintptr_t)addr; }

static uint64_t gic_this_affinity(void)
{
    uint64_t mpidr;
    __asm__ volatile("mrs %0, mpidr_el1" : "=r"(mpidr));
    return (mpidr & 0xffffffu) | (((mpidr >> 32) & 0xffu) << 24);
}

static const uint8_t *acpi_find_table(uint64_t rsdp_addr, const char sig[4])
{
    const uint8_t *rsdp = (const void *)(uintptr_t)rsdp_addr;
    if (!rsdp || !acpi_eq(rsdp, "RSD ", 4)) return NULL;
    const uint8_t *xsdt = (const void *)(uintptr_t)acpi_u64(rsdp + 24);
    if (!xsdt || !acpi_eq(xsdt, "XSDT", 4)) return NULL;
    uint32_t size = acpi_u32(xsdt + 4);
    if (size < 36 || size > (1u << 20)) return NULL;
    for (uint32_t off = 36; off + 8 <= size; off += 8) {
        const uint8_t *table = (const void *)(uintptr_t)acpi_u64(xsdt + off);
        if (table && acpi_eq(table, sig, 4)) return table;
    }
    return NULL;
}

static uint64_t gic_match_redist(uint64_t base, uint64_t affinity, uint64_t span)
{
    uint64_t stride = (mmio_rd64(base + 0x0008) & (1u << 1)) ? 0x40000ull : 0x20000ull;
    for (uint64_t off = 0; off + stride <= span; off += stride) {
        uint64_t cand = base + off;
        uint64_t typer = mmio_rd64(cand + 0x0008);
        if ((typer >> 32) == affinity) return cand;
        if ((typer >> 4) & 1u) break;
    }
    return 0;
}

struct gic_diag {
    uint32_t ctlr;
    uint32_t igroup0;
    uint32_t iprio6;
    uint32_t isact_pre;
    uint32_t ispend_test;
    uint32_t hppir1;
    uint32_t cnthp_istatus;
    uint32_t gtdt_el2_gsiv;
    uint32_t gtdt_el2_flags;
    uint64_t icc_sre;
};

/* Reuses q1n1_gic_init()'s MADT walk and GICv3 init, but disables every SPI
 * before opening GICD_CTLR and leaves only INTID 26 (EL2 physical timer)
 * enabled on this CPU's redistributor. */
static int init_gic_ppi26_only(uint64_t rsdp, uint64_t *gicd_out, uint64_t *gicr_out,
                               uint32_t *spi_disabled_out, uint32_t *spi_total_out,
                               int *gicc_idx_out, struct gic_diag *diag)
{
    uint64_t gicd = 0, gicr = 0;
    int gicc_match = -1;
    uint32_t gicc_seen = 0;
    *gicd_out = *gicr_out = 0;
    *spi_disabled_out = *spi_total_out = 0;
    *gicc_idx_out = -1;

    const uint8_t *gtdt = acpi_find_table(rsdp, "GTDT");
    if (diag && gtdt && acpi_u32(gtdt + 4) >= 80u) {
        diag->gtdt_el2_gsiv = acpi_u32(gtdt + 72);
        diag->gtdt_el2_flags = acpi_u32(gtdt + 76);
    }

    const uint8_t *madt = acpi_find_table(rsdp, "APIC");
    if (!madt) return -2;
    uint32_t size = acpi_u32(madt + 4);
    if (size < 44 || size > (1u << 20)) return -2;

    uint64_t affinity = gic_this_affinity();
    for (uint32_t off = 44; off + 2 <= size;) {
        const uint8_t *entry = madt + off;
        uint8_t kind = entry[0], len = entry[1];
        if (len < 2 || off + len > size) break;
        if (kind == 0x0c && len >= 24) {
            gicd = acpi_u64(entry + 8);
        } else if (kind == 0x0b && len >= 76 && !gicr) {
            uint64_t cand = acpi_u64(entry + 60);
            if (cand && (mmio_rd64(cand + 0x0008) >> 32) == affinity) {
                gicr = cand;
                gicc_match = (int)gicc_seen;
            }
            gicc_seen++;
        } else if (kind == 0x0e && len >= 16 && !gicr) {
            uint64_t base = acpi_u64(entry + 4), span = acpi_u32(entry + 12);
            uint64_t found = gic_match_redist(base, affinity, span);
            if (found) gicr = found;
        }
        off += len;
    }
    *gicd_out = gicd;
    *gicr_out = gicr;
    *gicc_idx_out = gicc_match;
    if (!gicd || !gicr) return -3;

    uint32_t waker = mmio_rd32(gicr + 0x0014);
    if (waker & (1u << 1)) {
        mmio_wr32(gicr + 0x0014, waker & ~(1u << 1));
        for (unsigned n = 0; n < 100000; n++)
            if (!(mmio_rd32(gicr + 0x0014) & (1u << 2))) break;
    }
    if (mmio_rd32(gicr + 0x0014) & (1u << 2)) return -4;

    /* Disable all SPIs before enabling GICD_CTLR so firmware-armed device IRQs
     * cannot arrive at EL2 when Group 1 opens. */
    uint32_t it_lines = mmio_rd32(gicd + 0x0004) & 0x1Fu;
    uint32_t disabled = 0, spi_words = 0;
    for (uint32_t n = 1; n <= it_lines && n < 32u; n++) {
        uint32_t en = mmio_rd32(gicd + 0x0100 + n * 4u);
        for (uint32_t b = en; b; b &= b - 1u) disabled++;
        mmio_wr32(gicd + 0x0180 + n * 4u, 0xFFFFFFFFu);
        spi_words++;
    }
    for (unsigned n = 0; n < 100000; n++)
        if (!(mmio_rd32(gicd + 0x0000) & (1u << 31))) break;
    *spi_disabled_out = disabled;
    *spi_total_out = spi_words * 32u;

    uint32_t ctlr = mmio_rd32(gicd + 0x0000);
    mmio_wr32(gicd + 0x0000, ctlr | (1u << 4) | (1u << 1) | (1u << 0));
    for (unsigned n = 0; n < 100000; n++)
        if (!(mmio_rd32(gicd + 0x0000) & (1u << 31))) break;

    /* Clear all local PPI/SGI enables, pending, and active bits, then enable
     * only INTID 26 (CNTHP) in Non-secure Group 1 with 32-bit RMW priority. */
    uint64_t sgi = gicr + 0x10000ull;
    if (diag) diag->isact_pre = mmio_rd32(sgi + 0x0300);
    mmio_wr32(sgi + 0x0180, 0xFFFFFFFFu);
    mmio_wr32(sgi + 0x0280, 0xFFFFFFFFu);
    mmio_wr32(sgi + 0x0380, 0xFFFFFFFFu);
    for (unsigned n = 0; n < 100000; n++)
        if (!(mmio_rd32(gicr + 0x0000) & (1u << 3))) break;
    mmio_wr32(sgi + 0x0080, mmio_rd32(sgi + 0x0080) | (1u << 26));
    uint32_t prio6 = mmio_rd32(sgi + 0x0418u);
    prio6 = (prio6 & ~(0xFFu << 16)) | (0x80u << 16);
    mmio_wr32(sgi + 0x0418u, prio6);
    mmio_wr32(sgi + 0x0100, 1u << 26);
    for (unsigned n = 0; n < 100000; n++)
        if (!(mmio_rd32(gicr + 0x0000) & (1u << 3))) break;
    __asm__ volatile("dsb sy\n isb" ::: "memory");

    uint64_t sre;
    __asm__ volatile("mrs %0, icc_sre_el2" : "=r"(sre));
    __asm__ volatile("msr icc_sre_el2, %0" :: "r"(sre | 1ull));
    __asm__ volatile("isb");
    __asm__ volatile("msr icc_pmr_el1, %0" :: "r"(UINT64_C(0xf0)));
    __asm__ volatile("msr icc_bpr1_el1, %0" :: "r"(UINT64_C(0)));
    __asm__ volatile("msr icc_igrpen1_el1, %0" :: "r"(UINT64_C(1)));
    __asm__ volatile("isb");

    if (diag) {
        diag->ctlr = mmio_rd32(gicd + 0x0000);
        diag->igroup0 = mmio_rd32(sgi + 0x0080);
        diag->iprio6 = mmio_rd32(sgi + 0x0418u);
        __asm__ volatile("mrs %0, icc_sre_el2" : "=r"(diag->icc_sre));

        /* Bounded ~2 ms CNTHP->GIC delivery self-test with IRQ/FIQ masked. */
        uint64_t daif_save = 0, freq = 0, save_cval = 0, save_ctl = 0;
        __asm__ volatile("mrs %0, daif; msr daifset, #3; isb" : "=r"(daif_save));
        __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(freq));
        if (!freq) freq = 24000000ull;
        __asm__ volatile("mrs %0, cnthp_cval_el2; mrs %1, cnthp_ctl_el2"
                         : "=r"(save_cval), "=r"(save_ctl));
        __asm__ volatile("msr cnthp_ctl_el2, xzr; isb");
        __asm__ volatile("msr cnthp_tval_el2, %0; isb" :: "r"(freq / 500ull));
        __asm__ volatile("msr cnthp_ctl_el2, %0; isb" :: "r"(UINT64_C(1)));
        uint64_t t0 = 0, t1 = 0, ctl_rd = 0;
        __asm__ volatile("mrs %0, cntpct_el0" : "=r"(t0));
        for (unsigned iter = 0; iter < 2000000u; ++iter) {
            __asm__ volatile("mrs %0, cnthp_ctl_el2; mrs %1, cntpct_el0"
                             : "=r"(ctl_rd), "=r"(t1));
            if ((ctl_rd & 4ull) || (t1 - t0) >= (freq / 20ull)) break;
        }
        __asm__ volatile("dsb sy; isb" ::: "memory");
        diag->cnthp_istatus = (uint32_t)((ctl_rd >> 2) & 1u);
        diag->ispend_test = mmio_rd32(sgi + 0x0200);
        uint64_t h1 = 0;
        __asm__ volatile("mrs %0, icc_hppir1_el1" : "=r"(h1));
        diag->hppir1 = (uint32_t)h1;
        __asm__ volatile("msr cnthp_ctl_el2, xzr; isb");
        mmio_wr32(sgi + 0x0280, 1u << 26);
        mmio_wr32(sgi + 0x0380, 1u << 26);
        __asm__ volatile("dsb sy; isb" ::: "memory");
        __asm__ volatile("msr cnthp_cval_el2, %0" :: "r"(save_cval));
        __asm__ volatile("msr cnthp_ctl_el2, %0; isb" :: "r"(save_ctl));
        __asm__ volatile("msr daif, %0; isb" :: "r"(daif_save));
    }
    return 0;
}

static uint64_t find_rsdp(struct efi_system_table *st)
{
    const efi_guid acpi = {0x8868e871,0xe4f1,0x11d3,{0xbc,0x22,0,0x80,0xc7,0x3c,0x88,0x81}};
    for (uint64_t i = 0; i < st->table_count; i++) {
        if (!acpi_eq(&st->tables[i].guid, &acpi, sizeof(acpi))) continue;
        const uint8_t *rsdp = st->tables[i].table;
        if (!rsdp || !acpi_eq(rsdp, "RSD PTR ", 8) || !acpi_sum(rsdp, 20) || rsdp[15] < 2) continue;
        uint32_t length = acpi_u32(rsdp + 20);
        if (length < 36 || length > 4096 || !acpi_sum(rsdp, length)) continue;
        return (uintptr_t)rsdp;
    }
    return 0;
}

/* UEFI RT Properties Table. Read it before ExitBootServices. */
#define EFI_RT_SUPPORTED_SET_VARIABLE UINT64_C(0x0040)
static uint64_t runtime_services_mask(const struct efi_system_table *st)
{
    const efi_guid guid = {0xeb66918a,0x7eef,0x402a,{0x84,0x2e,0x93,0x1d,0x21,0xc3,0x8a,0xe9}};
    for (uint64_t n = 0; n < st->table_count; ++n) {
        if (!acpi_eq(&st->tables[n].guid, &guid, sizeof(guid))) continue;
        const uint8_t *table = st->tables[n].table;
        if (table) {
            uint32_t header = acpi_u32(table);
            if ((header & 0xffffu) == 1 && (header >> 16) >= 8)
                return acpi_u32(table + 4);
        }
    }
    return UINT64_MAX;
}

static void (*runtime_reset)(uint32_t, efi_status, uint64_t, void *);
/* Use an NV variable on firmware that supports writing one after EBS.
 * Display the guest state independently of that service. */
static efi_status (*runtime_set_variable)(const char16 *, const efi_guid *, uint32_t,
                                          uint64_t, const void *);
static efi_status (*runtime_get_variable)(const char16 *, const efi_guid *, uint32_t *,
                                          uint64_t *, void *);
#define SNAP_LOG_MAGIC UINT64_C(0x3130474f4c504e53)   /* "SNPLOG01" */
#define SNAP_LOG_WORDS 64
#define SNAP_LOG_EXT_VERSION 1u
static const char16 snap_log_name[] = {
    'S','N','A','P','B','O','O','T','-','L','O','G',0 };
static const efi_guid snap_log_guid = {
    0x7b1f2c3d, 0x4e5f, 0x4a6b, { 0x8c,0x9d,0x0e,0x1f,0x2a,0x3b,0x4c,0x5d } };

static void find_framebuffer(struct efi_system_table *st, uint64_t *base, uint64_t *bytes,
                             uint32_t *format, uint32_t *width, uint32_t *height,
                             uint32_t *stride)
{
    efi_guid guid = {0x9042a9de,0x23dc,0x4a38,{0x96,0xfb,0x7a,0xde,0xd0,0x80,0x51,0x6a}};
    struct efi_gop *gop = NULL;
    *base = *bytes = 0;
    *format = *width = *height = *stride = 0;
    if (st->boot->locate_protocol(&guid, NULL, (void **)&gop) || !gop || !gop->mode || !gop->mode->info)
        return;
    struct efi_gop_info *info = gop->mode->info;
    if (gop->mode->info_size < sizeof(*info) || info->format > 2 || !info->width || !info->height ||
        (uint64_t)info->stride * info->height > gop->mode->framebuffer_size / 4 ||
        !gop->mode->framebuffer)
        return;
    *base = gop->mode->framebuffer;
    *bytes = gop->mode->framebuffer_size;
    *format = info->format;
    *width = info->width;
    *height = info->height;
    *stride = info->stride;
}

/* Keep a readable phase on screen when control does not return. */
static void stage(uint64_t base, uint64_t bytes, uint32_t format, uint32_t rgb, unsigned number)
{
    (void)base; (void)bytes; (void)format;
    fbcon_clear(0x080b10);
    fbcon_bar(rgb);
    fbcon_puts("YOGA SNAPBOOT DIAGNOSTIC\nSTAGE ");
    fbcon_dec(number);
    fbcon_puts("\n");
    switch (number) {
    case 1: fbcon_puts("ERROR: EXPECTED EL2 AFTER UEFI EXIT\n"); break;
    case 2: fbcon_puts("EL2 CONFIRMED\nTESTING MONITOR ENTRY AND RETURN\n"); break;
    case 3: fbcon_puts("MONITOR ENTRY TEST RETURNED UNEXPECTED RESULT\n"); break;
    case 4: fbcon_puts("MONITOR ENTRY TEST PASS\nENTERING FULL MONITOR\n"); break;
    case 5: fbcon_puts("MONITOR RETURNED WITH ERROR\n"); break;
    case 6: fbcon_puts("MONITOR RETURNED: GUEST ENTERED\n"); break;
    }
    fbcon_puts("A STALL DURING MONITOR MAY NEED POWER RESET\n");
}

static volatile uint64_t *trace_report;
static volatile uint64_t *trace_pt_handoff;
static uint64_t trace_pt_stage_row;
/* Best-effort warm-reset trace. The next UEFI boot copies this reserved tail
 * to the USB before another test reuses the memory. It is not durable storage. */
static volatile uint64_t *trace_ring;
static uint64_t trace_history[20];
static unsigned trace_history_count;
static uint64_t trace_last_draw_tick;
static uint64_t trace_diag_seen[32];
static unsigned trace_diag_count;
#if SNAPBOOT_YOGA_BATCH_TRACE && SNAPBOOT_EL2_PT_MODE == 4
enum { TRACE_RING_INTERVAL = 256 };
#endif
#if SNAPBOOT_YOGA_QUIET_TRACE && SNAPBOOT_EL2_PT_MODE == 4
static int trace_profile_active;
#if SNAPBOOT_YOGA_TRACE_TIMING
static uint64_t trace_callback_ticks;
#endif
static uint64_t trace_draw_count;
#endif
static int apss_wdt_pet_enabled;
static uint64_t apss_wdt_last_pet;
static uint64_t apss_wdt_pet_interval;
static uint64_t trace_boot_affinity;
static int trace_boot_affinity_set;

#if SNAPBOOT_YOGA_BOOT_PROFILE
static uint64_t boot_profile_start, boot_profile_last, boot_profile_interval;

static uint64_t read_boot_amu(unsigned counter)
{
    uint64_t value;
    if (counter == 0)
        __asm__ volatile("isb; mrs %0, S3_3_C13_C4_0" : "=r"(value) :: "memory");
    else
        __asm__ volatile("isb; mrs %0, S3_3_C13_C4_1" : "=r"(value) :: "memory");
    return value;
}

static void record_boot_profile(uint64_t now, uint64_t phase, int force)
{
    if (!boot_profile_start || !boot_profile.timer_hz ||
        boot_profile.count >= SNAP_USBLOG_BOOT_PROFILE_SAMPLES)
        return;
    /* Reserve the last slot for the exit counters, even if the guest runs
     * longer than its requested budget. */
    if (!force && (boot_profile.count == SNAP_USBLOG_BOOT_PROFILE_SAMPLES - 1 ||
                   now - boot_profile_last < boot_profile_interval))
        return;
    unsigned n = (unsigned)boot_profile.count;
    boot_profile.samples[n].elapsed_ticks = now - boot_profile_start;
    boot_profile.samples[n].phase = phase;
    if (boot_profile.amu_ready & 1u)
        boot_profile.samples[n].core_cycles = read_boot_amu(0);
    if (boot_profile.amu_ready & 2u)
        boot_profile.samples[n].reference_cycles = read_boot_amu(1);
    boot_profile_last = now;
    ++boot_profile.count;
}
#endif

/* Compact hexadecimal, minimal digits: these values are read off a photograph,
 * and sixteen digits of zero-padding make a misread far more likely. */
static void fbcon_hexmin(uint64_t v)
{
    char b[24];
    char tmp[17];
    unsigned i = 0, digits = 0;
    b[i++] = '0';
    b[i++] = 'X';
    if (!v) {
        b[i++] = '0';
        b[i] = 0;
        fbcon_puts(b);
        return;
    }
    while (v) {
        tmp[digits++] = "0123456789ABCDEF"[v & 15];
        v >>= 4;
    }
    while (digits) b[i++] = tmp[--digits];
    b[i] = 0;
    fbcon_puts(b);
}
static void trace_clean(const volatile uint64_t *words, unsigned count)
{
    uint64_t ctr;
    __asm__ volatile("mrs %0, ctr_el0" : "=r"(ctr));
    uint64_t line = 4ull << ((ctr >> 16) & 15);
    uintptr_t first = (uintptr_t)words & ~(uintptr_t)(line - 1);
    for (uintptr_t p = first; p < (uintptr_t)(words + count); p += line)
        __asm__ volatile("dc cvac, %0" :: "r"(p) : "memory");
    __asm__ volatile("dsb sy" ::: "memory");
}
static void monitor_trace_record(uint64_t phase)
{
    if (trace_boot_affinity_set) {
        uint64_t mpidr = 0;
        __asm__ volatile("mrs %0, mpidr_el1" : "=r"(mpidr));
        if ((mpidr & UINT64_C(0xff00ffffff)) != trace_boot_affinity) return;
    }
    if (trace_pt_handoff &&
        trace_pt_handoff[0] == UINT64_C(0x315450324c454e53) &&
        phase >= 10u &&
        trace_pt_handoff[13] == 2ull) {
        trace_pt_handoff[13] = 3ull;
        __asm__ volatile("dc cvac, %0; dsb sy" :: "r"(&trace_pt_handoff[13]) : "memory");
        if (trace_pt_stage_row) {
            fbcon_clear_row((uint32_t)trace_pt_stage_row);
            fbcon_at((uint32_t)trace_pt_stage_row, 0);
            fbcon_puts("PT STAGE ");
            fbcon_dec(3);
            fbcon_puts("\n");
        }
    }
    const int lifecycle_marker =
        (phase & ~UINT64_C(7)) == 0x7000u || (phase & ~UINT64_C(7)) == 0x7800u ||
        phase == 0x8001u || phase == 0x8002u;
    trace_history[trace_history_count % 20u] = phase;
    ++trace_history_count;
#if SNAPBOOT_YOGA_BATCH_TRACE && SNAPBOOT_EL2_PT_MODE == 4
    /* The final screen uses the complete recent history above. Publish
     * occasional markers to the best-effort warm-reset ring so cache
     * maintenance and its barriers stay off the regular trap path. */
    const int publish = phase < 128u || lifecycle_marker ||
                        trace_history_count % TRACE_RING_INTERVAL == 0;
#else
    const int publish = 1;
#endif
    if (trace_ring && publish) {
        uint64_t now;
        __asm__ volatile("mrs %0, cntpct_el0" : "=r"(now));
#if SNAPBOOT_YOGA_BOOT_PROFILE
        /* xnuboot's first synchronous guest trap on the boot CPU. */
        if (phase == 50 && boot_profile_start && !boot_profile.timing.first_sync_ticks) {
            boot_profile.timing.first_sync_ticks = now - boot_profile_start;
#if SNAPBOOT_YOGA_USB_ROLE_TRACE
            if (yoga_cdc_dma)
                yoga_usb_console_sample_first_sync(&yoga_cdc);
#endif
        }
        record_boot_profile(now, phase, 0);
#endif
        if (apss_wdt_pet_enabled && (now - apss_wdt_last_pet) >= apss_wdt_pet_interval) {
            *(volatile uint32_t *)UINT64_C(0x17410004) = 1u;
            __asm__ volatile("dsb sy" ::: "memory");
            apss_wdt_last_pet = now;
        }
        uint64_t count = trace_ring[2];
        unsigned n = (unsigned)(count % 12);
        volatile uint64_t *entry = &trace_ring[4 + n * 2];
        entry[0] = phase;
        entry[1] = now;
        trace_clean(entry, 2);
        trace_ring[2] = count + 1;
        trace_clean(&trace_ring[2], 1);
    }
    if (SNAPBOOT_EL2_PT_MODE >= 1 && SNAPBOOT_EL2_PT_MODE <= 3 && phase >= 100u) return;
    if (phase >= 100u) {
#if SNAPBOOT_YOGA_QUIET_TRACE && SNAPBOOT_EL2_PT_MODE == 4
        const int quiet_trace = 1;
#else
        const int quiet_trace = 0;
#endif
        int bypass = !quiet_trace && phase == 0xF200u;
        const int lifecycle = quiet_trace ? lifecycle_marker
            : ((phase & 0xF000u) == 0x7000u || (phase & 0xF000u) == 0x8000u);
        if (lifecycle) {
            int seen = 0;
            for (unsigned k = 0; k < trace_diag_count; ++k) {
                if (trace_diag_seen[k] == phase) {
                    seen = 1;
                    break;
                }
            }
            if (!seen) {
                if (trace_diag_count < 32u) {
                    trace_diag_seen[trace_diag_count++] = phase;
                    bypass = 1;
                } else if (!quiet_trace) {
                    bypass = 1;
                }
            }
        }
        /* Keep lifecycle markers visible once. Keep all trap markers in
         * memory for the final report without painting from each trap. */
        if (quiet_trace) {
            if (!bypass) return;
        } else {
            uint64_t now_tick, freq_hz;
            __asm__ volatile("mrs %0, cntpct_el0; mrs %1, cntfrq_el0"
                             : "=r"(now_tick), "=r"(freq_hz));
            if (!bypass && freq_hz && trace_last_draw_tick &&
                (now_tick - trace_last_draw_tick) < (freq_hz / 10u))
                return;
            trace_last_draw_tick = now_tick;
        }
    }
#if SNAPBOOT_YOGA_QUIET_TRACE && SNAPBOOT_EL2_PT_MODE == 4
    if (trace_profile_active) ++trace_draw_count;
#endif
    const char *name = "UNKNOWN";
    switch (phase) {
    case 1: name = "FULL DIAGNOSTIC START"; break;
    case 2: name = "APSS WATCHDOG ARMED"; break;
    case 3: name = "APSS WATCHDOG FAILED - RUNTIME RESET"; break;
    case 4: name = "WATCHDOG NOT NEEDED IN QEMU"; break;
    case 10: name = "SETUP BEGIN"; break;
    case 11: name = "CONTEXT CLEARED"; break;
    case 12: name = "VCPU STRUCTURES READY"; break;
    case 13: name = "VCPU CONTEXT PUBLISHED"; break;
    case 14: name = "SETUP COMPLETE"; break;
    case 15: name = "SAVING HOST STATE"; break;
    case 16: name = "HOST STATE SAVED"; break;
    case 17: name = "PREPARE BEGIN"; break;
    case 20: name = "PREPARE CONTEXT"; break;
    case 21: name = "POINTER AUTH READY"; break;
    case 22: name = "DEVICE MODELS READY"; break;
    case 23: name = "UPPER SHADOW READY"; break;
    case 24: name = "LOWER SHADOW READY"; break;
    case 25: name = "STAGE 2 READY"; break;
    case 26: name = "PREPARE RETURNED"; break;
    case 27: name = "BEFORE VBAR"; break;
    case 28: name = "VBAR INSTALLED"; break;
    case 29: name = "BEFORE HCR CHANGE"; break;
    case 30: name = "HCR CHANGED"; break;
    case 31: name = "VHE HCR SET STAGE 2 OFF"; break;
    case 32: name = "SHARED PREPARATION DONE"; break;
    case 33: name = "PREPARE RETURNED - WAIT FOR WDT"; break;
    case 34: name = "VCPU STAGE 2 INSTALLED"; break;
    case 35: name = "VCPU TIMER BOUNDARY - WAIT FOR WDT"; break;
    case 36: name = "GUEST TIMER CONTROLS INSTALLED - WAIT FOR WDT"; break;
    case 37: name = "GUEST TRANSLATION INSTALLED - WAIT FOR WDT"; break;
    case 38: name = "GUEST FAULT STATE CLEARED - WAIT FOR WDT"; break;
    case 39: name = "GUEST MMU ENABLED"; break;
    case 40: name = "GUEST ENTRY (ERET)"; break;
    case 41: name = "TGE CLEARED"; break;
    case 42: name = "WATCHDOG ARMED"; break;
    case 43: name = "ERET READY"; break;
    case 44: name = "ENTRY TRANSLATION FAULT"; break;
    case 45: name = "ENTRY TRANSLATION OK"; break;
    }
    fbcon_clear_cols(6, 56);
    fbcon_at(6, 0);
    fbcon_puts("MONITOR PHASE ");
    fbcon_hexmin(phase);
    fbcon_puts("  ");
    fbcon_puts(name);
#if !(SNAPBOOT_YOGA_QUIET_TRACE && SNAPBOOT_EL2_PT_MODE == 4)
    unsigned shown = trace_history_count < 20u ? trace_history_count : 20u;
    unsigned start = trace_history_count < 20u ? 0u : (trace_history_count % 20u);
    for (unsigned i = 0; i < 20u; ++i) {
        uint32_t row = 26u + i;
        fbcon_clear_cols(row, 18);
        if (i < shown) {
            fbcon_at(row, 0);
            fbcon_puts("  P");
            fbcon_hexmin(trace_history[(start + i) % 20u]);
        }
    }
#endif
    if (phase == 29) {
        uint64_t hcr, sctlr, tcr;
        __asm__ volatile("mrs %0, hcr_el2; mrs %1, sctlr_el2; mrs %2, tcr_el2"
                         : "=r"(hcr), "=r"(sctlr), "=r"(tcr));
        fbcon_at(10, 0); fbcon_field("ENTRY HCR ", hcr);
        fbcon_field("ENTRY SCTLR ", sctlr);
        fbcon_field("ENTRY TCR ", tcr);
    }
    if (phase == 33 && trace_report) {
        fbcon_at(14, 0);
        fbcon_field("PREPARE STATUS ", trace_report[0]);
    }
}

static void monitor_trace(uint64_t phase)
{
#if SNAPBOOT_YOGA_QUIET_TRACE && SNAPBOOT_EL2_PT_MODE == 4 && SNAPBOOT_YOGA_TRACE_TIMING
    if (trace_profile_active) {
        uint64_t start, end;
        __asm__ volatile("isb; mrs %0, cntpct_el0" : "=r"(start) :: "memory");
        monitor_trace_record(phase);
        __asm__ volatile("isb; mrs %0, cntpct_el0" : "=r"(end) :: "memory");
        trace_callback_ticks += end - start;
        return;
    }
#endif
    monitor_trace_record(phase);
}

/* X1E APSS watchdog, accessible at EL2. The SoC DT names sleep_clk as
 * 32764 Hz; the qcom kpss driver uses a 20-bit maximum tick count. */
static void apss_message(const char *s)
{
    fbcon_clear_row(8);
    fbcon_at(8, 0);
    fbcon_puts(s);
}

static int apss_arm(void)
{
#if defined(SNAPBOOT_YOGA_NO_APSS_WDT) && SNAPBOOT_YOGA_NO_APSS_WDT
    apss_message("APSS WDT SKIPPED (EL2 WDT ONLY)");
    return 1;
#else
    const uintptr_t base = 0x17410000u;
    uint64_t sctlr, previous_par, par;
    apss_message("APSS WDT CHECKING DEVICE MAPPING");
    __asm__ volatile("mrs %0, sctlr_el2" : "=r"(sctlr));
    if (sctlr & 1) {
        __asm__ volatile("mrs %0, par_el1\n at s1e2w, %2\n isb\n mrs %1, par_el1\n msr par_el1, %0"
                         : "=&r"(previous_par), "=&r"(par) : "r"((uint64_t)base) : "memory");
        if ((par & 1) || (par & UINT64_C(0x0000fffffffff000)) != base ||
            ((par >> 60) & 15)) {
            apss_message("APSS WDT MAPPING INVALID - NOT ARMED");
            return 0;
        }
    }
    volatile uint32_t *wdt = (volatile uint32_t *)base;
    apss_message("APSS WDT READING ENABLE");
    uint32_t enabled = wdt[2];
    if (enabled != 0) {
        apss_message("APSS WDT ALREADY ENABLED OR INVALID - NOT ARMED");
        return 0;
    }
    /* Linux's qcom-wdt start sequence: disable, reset, bark, bite, enable. */
    const uint32_t ticks = 0xfffffu;
    apss_message("APSS WDT PROGRAMMING");
    wdt[2] = 0;
    wdt[1] = 1;
    wdt[4] = ticks;
    wdt[5] = ticks;
    __asm__ volatile("dsb sy" ::: "memory");
    if (wdt[4] != ticks || wdt[5] != ticks) {
        apss_message("APSS WDT TIMER READBACK FAILED - NOT ARMED");
        return 0;
    }
    apss_message("APSS WDT ENABLING");
    wdt[2] = 1;
    __asm__ volatile("dsb sy" ::: "memory");
    if (!(wdt[2] & 1)) {
        apss_message("APSS WDT ENABLE NOT CONFIRMED");
        return 0;
    }
    apss_message("APSS WDT ARMED - ABOUT 32 S");
    return 1;
#endif
}

/* Reuse the q1n1 foothold's counter polling and runtime reset. This only runs
 * while control is here; it cannot interrupt a hung monitor. */
static void apss_disarm_quiet(void)
{
    const uintptr_t base = 0x17410000u;
    uint64_t el, sctlr, saved_par, par;
    __asm__ volatile("mrs %0, CurrentEL" : "=r"(el));
    if ((el >> 2) != 2) return;
    __asm__ volatile("mrs %0, sctlr_el2" : "=r"(sctlr));
    if (sctlr & 1) {
        __asm__ volatile("mrs %0, par_el1\n at s1e2w, %2\n isb\n mrs %1, par_el1\n msr par_el1, %0"
                         : "=&r"(saved_par), "=&r"(par) : "r"((uint64_t)base) : "memory");
        if ((par & 1) || (par & UINT64_C(0x0000fffffffff000)) != base ||
            ((par >> 60) & 15)) {
            return;
        }
    }
    ((volatile uint32_t *)base)[2] = 0;
    __asm__ volatile("dsb sy" ::: "memory");
}

static void apss_disarm(void)
{
    const uintptr_t base = 0x17410000u;
    uint64_t el, sctlr, saved_par, par;
    __asm__ volatile("mrs %0, CurrentEL" : "=r"(el));
    if ((el >> 2) != 2) {
        fbcon_puts("WATCHDOG DISARM FAILED - NOT EL2\n");
        return;
    }
    __asm__ volatile("mrs %0, sctlr_el2" : "=r"(sctlr));
    if (sctlr & 1) {
        __asm__ volatile("mrs %0, par_el1\n at s1e2w, %2\n isb\n mrs %1, par_el1\n msr par_el1, %0"
                         : "=&r"(saved_par), "=&r"(par) : "r"((uint64_t)base) : "memory");
        if ((par & 1) || (par & UINT64_C(0x0000fffffffff000)) != base ||
            ((par >> 60) & 15)) {
            fbcon_puts("WATCHDOG DISARM FAILED - INVALID MAPPING\n");
            return;
        }
    }
    ((volatile uint32_t *)base)[2] = 0;
    __asm__ volatile("dsb sy" ::: "memory");
#ifndef SNAPBOOT_YOGA_RESET_SECONDS
#define SNAPBOOT_YOGA_RESET_SECONDS 3
#endif
    fbcon_puts("RESETTING IN ");
    fbcon_dec(SNAPBOOT_YOGA_RESET_SECONDS);
    fbcon_puts(" SECONDS\n");
}

static void result_reset(void)
{
    uint64_t start, now, hz;
    apss_disarm();
    __asm__ volatile("mrs %0, cntpct_el0; mrs %1, cntfrq_el0" : "=r"(start), "=r"(hz));
    if (hz) do {
        __asm__ volatile("mrs %0, cntpct_el0; yield" : "=r"(now));
    } while (now - start < (uint64_t)SNAPBOOT_YOGA_RESET_SECONDS * hz);
    if (runtime_reset) runtime_reset(0, 0, 0, 0);
    __asm__ volatile("mov x0, #9; movk x0, #0x8400, lsl #16; smc #0" ::: "x0", "x1", "x2", "x3", "memory");
    for (;;) __asm__ volatile("wfe");
}

#if SNAPBOOT_YOGA_SMP_PROBE
static void fbcon_hex32(uint32_t value);
static void fbcon_hexmin(uint64_t value);
static uint64_t __attribute__((aligned(4096))) yoga_smp_probe_report[512];

static int64_t yoga_psci_smc(uint64_t fn, uint64_t a, uint64_t b, uint64_t c)
{
    register uint64_t x0 __asm__("x0") = fn;
    register uint64_t x1 __asm__("x1") = a;
    register uint64_t x2 __asm__("x2") = b;
    register uint64_t x3 __asm__("x3") = c;
    __asm__ volatile("smc #0"
                     : "+r"(x0), "+r"(x1), "+r"(x2), "+r"(x3)
                     :
                     : "x4", "x5", "x6", "x7", "x8", "x9", "x10", "x11",
                       "x12", "x13", "x14", "x15", "x16", "x17", "cc", "memory");
    return (int64_t)x0;
}

static uint64_t yoga_va_to_pa(uint64_t va)
{
    uint64_t par = 1;
    __asm__ volatile("at s1e2r, %1\n isb\n mrs %0, par_el1" : "=r"(par) : "r"(va) : "memory");
    if (par & 1ull) return va;
    return (par & UINT64_C(0x0000fffffffff000)) | (va & 0xfffull);
}

static void __attribute__((naked)) yoga_psci_probe_secondary(void)
{
    __asm__ volatile(
        "msr daifset, #15\n"
        "mov x19, x0\n"
        "mrs x1, CurrentEL\n"
        "mrs x2, mpidr_el1\n"
        "stp x1, x2, [x19, #8]\n"
        "cmp x1, #8\n"
        "b.ne 1f\n"
        "mrs x1, sctlr_el2\n"
        "mrs x2, hcr_el2\n"
        "stp x1, x2, [x19, #24]\n"
        "mrs x1, midr_el1\n"
        "mrs x2, id_aa64pfr0_el1\n"
        "stp x1, x2, [x19, #40]\n"
        "1:\n"
        "mov x1, #2\n"
        "str x1, [x19, #0]\n"
        "dc cvac, x19\n"
        "dsb sy\n"
        "mov w0, #2\n"
        "movk w0, #0x8400, lsl #16\n"
        "mov x1, #0\n"
        "mov x2, #0\n"
        "mov x3, #0\n"
        "smc #0\n"
        "str x0, [x19, #56]\n"
        "mov x1, #3\n"
        "str x1, [x19, #0]\n"
        "dc cvac, x19\n"
        "dsb sy\n"
        "2: wfe\n"
        "b 2b\n"
    );
}

static void run_yoga_smp_probe(uint64_t rsdp, uint64_t gicd, uint64_t gicr,
                               uint64_t fb_base, uint64_t fb_bytes, uint32_t fb_format)
{
    uint64_t boot_mpidr = 0;
    __asm__ volatile("mrs %0, mpidr_el1" : "=r"(boot_mpidr));
    uint64_t boot_aff = boot_mpidr & UINT64_C(0xff00ffffff);

    uint64_t cpu_mpidr[16] = {0}, cpu_gicr[16] = {0}, cpu_typer[16] = {0};
    uint32_t cpu_flags[16] = {0}, cpu_waker[16] = {0};
    unsigned cpu_count = 0;
    uint64_t gicr_range_base[4] = {0};
    uint32_t gicr_range_span[4] = {0};
    unsigned gicr_ranges = 0;
    uint16_t fadt_arm_boot = 0;

    const uint8_t *fadt = acpi_find_table(rsdp, "FACP");
    if (fadt && acpi_u32(fadt + 4) >= 131u) {
        fadt_arm_boot = (uint16_t)(fadt[129] | ((uint16_t)fadt[130] << 8));
    }

    const uint8_t *madt = acpi_find_table(rsdp, "APIC");
    if (madt) {
        uint32_t size = acpi_u32(madt + 4);
        if (size >= 44u && size <= (1u << 20)) {
            /* First pass: collect 0x0e redistributor ranges. */
            for (uint32_t off = 44u; off + 2u <= size;) {
                const uint8_t *e = madt + off;
                uint8_t kind = e[0], len = e[1];
                if (len < 2u || off + len > size) break;
                if (kind == 0x0eu && len >= 16u && gicr_ranges < 4u) {
                    gicr_range_base[gicr_ranges] = acpi_u64(e + 4);
                    gicr_range_span[gicr_ranges] = acpi_u32(e + 12);
                    gicr_ranges++;
                }
                off += len;
            }
            /* Second pass: collect all GICC entries (0x0b). */
            for (uint32_t off = 44u; off + 2u <= size;) {
                const uint8_t *e = madt + off;
                uint8_t kind = e[0], len = e[1];
                if (len < 2u || off + len > size) break;
                if (kind == 0x0bu && len >= 76u && cpu_count < 16u) {
                    uint64_t mpidr = acpi_u64(e + 68) & UINT64_C(0xff00ffffff);
                    uint64_t rbase = acpi_u64(e + 60);
                    uint64_t aff32 = (mpidr & 0xffffffull) | ((mpidr >> 32) << 24);
                    if (!rbase) {
                        for (unsigned ri = 0; ri < gicr_ranges && !rbase; ++ri)
                            rbase = gic_match_redist(gicr_range_base[ri], aff32, gicr_range_span[ri]);
                    }
                    cpu_mpidr[cpu_count] = mpidr;
                    cpu_gicr[cpu_count] = rbase;
                    cpu_flags[cpu_count] = acpi_u32(e + 12);
                    if (rbase) {
                        cpu_typer[cpu_count] = mmio_rd64(rbase + 8u);
                        cpu_waker[cpu_count] = mmio_rd32(rbase + 0x14u);
                    }
                    cpu_count++;
                }
                off += len;
            }
        }
    }

    int64_t psci_ver = yoga_psci_smc(0x84000000ull, 0, 0, 0);
    int64_t psci_feat_on = yoga_psci_smc(0x8400000aull, 0xc4000003ull, 0, 0);
    uint64_t target_mpidr = 0;
    int target_idx = -1;
    for (unsigned i = 0; i < cpu_count; ++i) {
        if (cpu_mpidr[i] != boot_aff) {
            target_mpidr = cpu_mpidr[i];
            target_idx = (int)i;
            break;
        }
    }

    int64_t aff_pre = -999, on_rc = -999, aff_post = -999;
    uint64_t entry_va = (uint64_t)(uintptr_t)yoga_psci_probe_secondary;
    uint64_t entry_pa = yoga_va_to_pa(entry_va);
    uint64_t rep_va = (uint64_t)(uintptr_t)yoga_smp_probe_report;
    uint64_t rep_pa = yoga_va_to_pa(rep_va);

    for (unsigned i = 0; i < 64u; ++i) yoga_smp_probe_report[i] = 0;
    for (uint64_t off = 0; off < 512u; off += 64u) {
        __asm__ volatile("dc civac, %0" :: "r"(rep_va + off) : "memory");
        __asm__ volatile("dc cvac, %0" :: "r"(entry_va + off) : "memory");
    }
    __asm__ volatile("dsb sy\n isb" ::: "memory");

    if (target_idx >= 0) {
        aff_pre = yoga_psci_smc(0xc4000004ull, target_mpidr, 0, 0);
        on_rc = yoga_psci_smc(0xc4000003ull, target_mpidr, entry_pa, rep_pa);
        if (on_rc == 0) {
            uint64_t t0 = 0, now = 0, hz = 0;
            __asm__ volatile("mrs %0, cntpct_el0; mrs %1, cntfrq_el0" : "=r"(t0), "=r"(hz));
            if (!hz) hz = 19200000ull;
            do {
                __asm__ volatile("dc civac, %0\n dsb sy" :: "r"(rep_va) : "memory");
                if (yoga_smp_probe_report[0] != 0) break;
                __asm__ volatile("mrs %0, cntpct_el0; yield" : "=r"(now));
            } while (now - t0 < hz / 2u);
            __asm__ volatile("mrs %0, cntpct_el0" : "=r"(t0));
            do {
                aff_post = yoga_psci_smc(0xc4000004ull, target_mpidr, 0, 0);
                if (aff_post == 1) break;
                __asm__ volatile("mrs %0, cntpct_el0; yield" : "=r"(now));
            } while (now - t0 < hz / 2u);
        }
    }

    apss_disarm_quiet();
    stage(fb_base, fb_bytes, fb_format, 0x0000ff00, 6);
    fbcon_at(2, 0);
    fbcon_puts("YOGA X1E SMP / MADT / PSCI PROBE\n");
    fbcon_field("BOOT MPIDR  ", boot_mpidr);
    fbcon_field("GICD BASE   ", gicd);
    fbcon_field("BOOT GICR   ", gicr);
    fbcon_puts("GICD CTLR ");
    fbcon_hex32(gicd ? mmio_rd32(gicd) : 0);
    fbcon_puts(" TYPER ");
    fbcon_hex32(gicd ? mmio_rd32(gicd + 4u) : 0);
    fbcon_puts(" FADT ARM ");
    fbcon_hexmin(fadt_arm_boot);
    fbcon_puts("\n");
    for (unsigned ri = 0; ri < gicr_ranges; ++ri) {
        fbcon_puts("GICR RNG ");
        fbcon_dec(ri);
        fbcon_puts(" BASE ");
        fbcon_hex(gicr_range_base[ri]);
        fbcon_puts(" SPAN ");
        fbcon_hex32(gicr_range_span[ri]);
        fbcon_puts("\n");
    }
    fbcon_puts("MADT GICC COUNT ");
    fbcon_dec(cpu_count);
    fbcon_puts("\n");
    for (unsigned i = 0; i < cpu_count; ++i) {
        fbcon_puts("CPU ");
        fbcon_dec(i);
        fbcon_puts(" MPIDR ");
        fbcon_hexmin(cpu_mpidr[i]);
        fbcon_puts(" GICR ");
        fbcon_hexmin(cpu_gicr[i]);
        fbcon_puts(" TYPER ");
        fbcon_hex(cpu_typer[i]);
        fbcon_puts(" W ");
        fbcon_hexmin(cpu_waker[i]);
        fbcon_puts(" F ");
        fbcon_hexmin(cpu_flags[i]);
        fbcon_puts("\n");
    }
    fbcon_puts("\nPSCI VER ");
    fbcon_hex((uint64_t)psci_ver);
    fbcon_puts(" FEAT ON ");
    fbcon_hex((uint64_t)psci_feat_on);
    fbcon_puts("\nTARGET IDX ");
    fbcon_dec(target_idx >= 0 ? (uint64_t)target_idx : 99u);
    fbcon_puts(" MPIDR ");
    fbcon_hex(target_mpidr);
    fbcon_puts("\nENTRY PA ");
    fbcon_hex(entry_pa);
    fbcon_puts(" REP PA ");
    fbcon_hex(rep_pa);
    fbcon_puts("\nAFF PRE ");
    fbcon_hex((uint64_t)aff_pre);
    fbcon_puts(" ON RC ");
    fbcon_hex((uint64_t)on_rc);
    fbcon_puts(" AFF POST ");
    fbcon_hex((uint64_t)aff_post);
    fbcon_puts("\nSEC DONE ");
    fbcon_hex(yoga_smp_probe_report[0]);
    fbcon_puts(" CUR_EL ");
    fbcon_hex(yoga_smp_probe_report[1]);
    fbcon_puts(" MPIDR ");
    fbcon_hex(yoga_smp_probe_report[2]);
    fbcon_puts("\nSEC SCTLR ");
    fbcon_hex(yoga_smp_probe_report[3]);
    fbcon_puts(" HCR ");
    fbcon_hex(yoga_smp_probe_report[4]);
    fbcon_puts("\nSEC MIDR ");
    fbcon_hex(yoga_smp_probe_report[5]);
    fbcon_puts(" PFR0 ");
    fbcon_hex(yoga_smp_probe_report[6]);
    fbcon_puts("\nSEC OFF_RC ");
    fbcon_hex(yoga_smp_probe_report[7]);
    fbcon_puts("\nRESETTING IN 30 SECONDS\n");
    result_reset();
}
#endif /* SNAPBOOT_YOGA_SMP_PROBE */

#if SNAPBOOT_YOGA_FW_PREFLIGHT
static struct snap_usblog_yoga_fw yoga_fw;

static efi_status yoga_locate_efi_protocol(struct efi_boot_services *bs, efi_guid *guid)
{
    void *interface = NULL;
    if (!bs->locate_protocol) return EFI_UNSUPPORTED;
    efi_status status = bs->locate_protocol(guid, NULL, &interface);
    return status || interface ? status : EFI_DEVICE_ERROR;
}

static efi_status yoga_firmware_preflight(struct efi_boot_services *bs)
{
    /* Inventory only. These GUIDs do not identify the owning connector or
     * confirm that the published interface implements connector role changes. */
    static efi_guid usb_function = {0x32d2963a, 0xfe5d, 0x4f30,
                                    {0xb6, 0x33, 0x6e, 0x5d, 0xc5, 0x58, 0x03, 0xcc}};
    static efi_guid qcom_glink = {0x7429eb07, 0xf2e3, 0x4a6b,
                                  {0xaa, 0x96, 0xc9, 0x09, 0xcd, 0x95, 0x6e, 0xf7}};
    yoga_fw.magic = SNAP_USBLOG_YOGA_FW_MAGIC;
    yoga_fw.usb_function_status = yoga_locate_efi_protocol(bs, &usb_function);
    yoga_fw.qcom_glink_status = yoga_locate_efi_protocol(bs, &qcom_glink);

    /* Qualify the next GiB within Yoga's measured high RAM window. Release
     * the reservation before the final memory map. No guest pages move. */
    const uint64_t high_end = UINT64_C(0x1000000000);
    const uint64_t extra = UINT64_C(1) << 30;
    yoga_fw.extra_bytes = extra;
    yoga_fw.allocate_status = yoga_fw.free_status = EFI_UNSUPPORTED;
    if (!bs->allocate_pages || !bs->free_pages || pins.base > high_end - extra ||
        pins.reserve_bytes > high_end - extra - pins.base)
        return 0;

    const uint64_t requested = pins.base + pins.reserve_bytes;
    uint64_t address = requested;
    yoga_fw.extra_base = requested;
    yoga_fw.allocate_status = bs->allocate_pages(EFI_ALLOCATE_ADDRESS, EFI_LOADER_DATA,
                                                 extra / PAGE_BYTES, &address);
    if (yoga_fw.allocate_status) return 0;
    yoga_fw.free_status = bs->free_pages(address, extra / PAGE_BYTES);
    if (yoga_fw.free_status) return yoga_fw.free_status;
    if (address != requested) yoga_fw.allocate_status = EFI_DEVICE_ERROR;
    return 0;
}
#endif

static efi_status leave_boot_services(struct efi_boot_services *bs, efi_handle handle,
                                      uint64_t *phase)
{
    uint64_t size = 0, key = 0, stride = 0;
    uint32_t version = 0;
    *phase = 1;
    efi_status status = bs->get_memory_map(&size, NULL, &key, &stride, &version);
    if (status != EFI_BUFFER_TOO_SMALL && status) return status;
    /* Allocate spare descriptors before the last memory map. No allocation or
     * console output is permitted between a successful GetMemoryMap and EBS. */
    uint64_t pages = (size + PAGE_BYTES - 1) / PAGE_BYTES + 16;
    uint64_t buffer = 0;
    *phase = 2;
    status = bs->allocate_pages(EFI_ALLOCATE_ANY, EFI_LOADER_DATA, pages, &buffer);
    if (status) return status;
    for (unsigned attempt = 0; attempt < 3; ++attempt) {
        size = pages * PAGE_BYTES;
        *phase = 3;
        status = bs->get_memory_map(&size, (void *)(uintptr_t)buffer, &key, &stride, &version);
        if (status) return status;
#if SNAPBOOT_YOGA_LAYOUT_PROFILE
        yoga_capture_efi_memory(&boot_profile.efi_memory, (const void *)(uintptr_t)buffer,
                                size, pages * PAGE_BYTES, stride, version, pins.base, pins.reserve_bytes);
#endif
        *phase = 4;
        status = bs->exit_boot_services(handle, key);
        if (status != EFI_INVALID_PARAMETER) return status;
    }
    return status;
}

/* Enter the monitor at EL2 with the arguments the probe's entry point takes:
 * x0 = report, x1 = work, x2 = work bytes, x3 = params, x4 = no host secondaries.
 * The monitor preserves x19 and x20 and returns through x30. Save the UEFI
 * stack in x19 and the PE/COFF platform register x18 in x20 across the call. */
static uint64_t enter_monitor(uint64_t entry, uint64_t stack_top, uint64_t out,
                              uint64_t work, uint64_t work_bytes, uint64_t params,
                              uint64_t host_cpus)
{
    register uint64_t x0 __asm__("x0") = out;
    register uint64_t x1 __asm__("x1") = work;
    register uint64_t x2 __asm__("x2") = work_bytes;
    register uint64_t x3 __asm__("x3") = params;
    register uint64_t x4 __asm__("x4") = host_cpus;
    __asm__ volatile(
        "mov x19, sp\n"
        "mov x20, x18\n"
        "mov sp, %[stack]\n"
        "blr %[fn]\n"
        "mov x18, x20\n"
        "mov sp, x19\n"
        : "+r"(x0), "+r"(x1), "+r"(x2), "+r"(x3), "+r"(x4)
        : [fn] "r"(entry), [stack] "r"(stack_top)
        : "x5", "x6", "x7", "x8", "x9", "x10", "x11", "x12", "x13",
          "x14", "x15", "x16", "x17", "x19", "x20", "x30", "memory", "cc");
    return x0;
}

static uint64_t current_el(void)
{
    uint64_t el;
    __asm__ volatile("mrs %0, CurrentEL" : "=r"(el));
    return el >> 2;
}

struct vhe_map_check {
    uint64_t before, active, restored;
    uint64_t monitor, params, report;
    const char *error;
    int have_hcr, have_active, have_par;
};

static void check_vhe_map(struct vhe_map_check *check, uint64_t monitor,
                          uint64_t params, uint64_t report)
{
    const uint64_t e2h = 1ULL << 34, tge = 1ULL << 27;
    uint64_t before, sctlr;
    if (current_el() != 2) {
        check->error = "NOT AT EL2";
        return;
    }
    __asm__ volatile("mrs %0, hcr_el2; mrs %1, sctlr_el2" : "=r"(before), "=r"(sctlr));
    check->before = check->restored = before;
    check->have_hcr = 1;
    if (!(before & e2h) || !(sctlr & 1)) {
        check->error = !(before & e2h) ? "E2H IS CLEAR" : "EL2 MMU IS OFF";
        return;
    }

    const uint64_t target = before & ~tge;
    uint64_t daif, saved_par, code, page, outcome;
    uint64_t active = before, restored = before;
    uint64_t par_mon = 0, par_params = 0, par_report = 0;
    /* With E2H fixed, EL2 retains its translation regime. Check both ends
     * of the sub-page instruction sequence before fetching it with M clear.
     * Keep every input and result in registers until the original state
     * is restored. Translation faults from AT are returned in PAR.F. */
    __asm__ volatile(
        "mrs %[daif], daif\n"
        "msr daifset, #15\n"
        "mrs %[saved_par], par_el1\n"
        "mov %[outcome], #1\n"
        "tbz %[before], #27, 3f\n"
        "adr %[code], 1f\n"
        "at s1e2r, %[code]\n isb\n mrs %[page], par_el1\n"
        "tbnz %[page], #0, 6f\n"
        "eor %[code], %[code], %[page]\n"
        "tst %[code], #0x000ffffffffff000\n b.ne 6f\n"
        "adr %[code], 2f\n"
        "at s1e2r, %[code]\n isb\n mrs %[page], par_el1\n"
        "tbnz %[page], #0, 6f\n"
        "eor %[code], %[code], %[page]\n"
        "tst %[code], #0x000ffffffffff000\n b.ne 6f\n"
        "1: dsb sy\n"
        "msr sctlr_el2, %[mmu_off]\n isb\n"
        "msr hcr_el2, %[target]\n isb\n"
        "msr sctlr_el2, %[sctlr]\n isb\n"
        "3: mrs %[active], hcr_el2\n"
        "mov %[outcome], #2\n"
        "cmp %[active], %[target]\n b.ne 4f\n"
        "at s1e2r, %[monitor]\n isb\n mrs %[par_mon], par_el1\n"
        "at s1e2r, %[params]\n isb\n mrs %[par_params], par_el1\n"
        "at s1e2r, %[report]\n isb\n mrs %[par_report], par_el1\n"
        "mov %[outcome], #0\n"
        "4: cmp %[active], %[before]\n b.eq 5f\n"
        "dsb sy\n"
        "msr sctlr_el2, %[mmu_off]\n isb\n"
        "msr hcr_el2, %[before]\n isb\n"
        "msr sctlr_el2, %[sctlr]\n"
        "2: isb\n"
        "5: mrs %[restored], hcr_el2\n"
        "6: msr par_el1, %[saved_par]\n"
        "msr daif, %[daif]\n isb"
        : [daif] "=&r"(daif), [saved_par] "=&r"(saved_par), [code] "=&r"(code),
          [page] "=&r"(page), [outcome] "=&r"(outcome), [active] "+&r"(active),
          [restored] "+&r"(restored), [par_mon] "+&r"(par_mon),
          [par_params] "+&r"(par_params), [par_report] "+&r"(par_report)
        : [before] "r"(before), [target] "r"(target), [sctlr] "r"(sctlr),
          [mmu_off] "r"(sctlr & ~UINT64_C(1)), [monitor] "r"(monitor),
          [params] "r"(params), [report] "r"(report)
        : "cc", "memory");

    check->active = active;
    check->restored = restored;
    check->monitor = par_mon;
    check->params = par_params;
    check->report = par_report;
    check->have_active = outcome != 1;
    check->have_par = outcome == 0;
    if (outcome == 1) check->error = "SWITCH CODE IS NOT IDENTITY MAPPED";
    if (outcome == 2) check->error = "HCR TARGET READBACK MISMATCH";
}

static void show_vhe_map(const struct vhe_map_check *check, unsigned row)
{
    fbcon_at(row, 0);
    if (check->have_hcr) fbcon_field("HCR MAP BEFORE   ", check->before);
    else fbcon_puts("HCR MAP BEFORE   N/A\n");
    if (check->have_active) fbcon_field("HCR MAP TGE OFF  ", check->active);
    else fbcon_puts("HCR MAP TGE OFF  N/A\n");
    fbcon_puts("HCR MAP RESTORED ");
    if (check->have_hcr) fbcon_hex(check->restored);
    else fbcon_puts("N/A");
    if (check->restored != check->before) fbcon_puts(" MISMATCH");
    fbcon_puts("\n");
    if (check->have_par) {
        fbcon_puts("PAR MON ");
        fbcon_hex(check->monitor);
        fbcon_puts(" PARAMS ");
        fbcon_hex(check->params);
        fbcon_puts(" REPORT ");
        fbcon_hex(check->report);
        if ((check->monitor | check->params | check->report) & 1) fbcon_puts(" FAIL");
    } else {
        fbcon_puts("PAR N/A - ");
        fbcon_puts(check->error);
    }
    fbcon_puts("\n");
}

static char guest_console_glyph(uint8_t byte)
{
    if ((byte >= 'A' && byte <= 'Z') || (byte >= 'a' && byte <= 'z') ||
        (byte >= '0' && byte <= '9') || byte == ' ')
        return (char)byte;
    /* fbcon has a limited font. Keep unsupported bytes visible as dots. */
    for (const char *glyph = ":-./=?()_+"; *glyph; ++glyph)
        if (byte == (uint8_t)*glyph) return *glyph;
    return '.';
}

/* Monitor report ABI, matching the layout in Snapintosh/probes/run.py. */
enum {
    REPORT_CONSOLE_OFFSET = 0x6050,
    REPORT_CONSOLE_MAX = 1024,
    REPORT_COUNTERS_WORD = 3208 + (1 + 2 * 36) + (1 + 36),
    REPORT_LAST_EVENT_WORD = REPORT_COUNTERS_WORD + 13 + 1 + 2,
    REPORT_ENDPOINTS_WORD = REPORT_LAST_EVENT_WORD + 6,
    REPORT_ENDPOINT_OTHER = 64,
    REPORT_RANGES_WORD = REPORT_ENDPOINTS_WORD + REPORT_ENDPOINT_OTHER + 1,
    REPORT_MAP_RANGES = 128,
    REPORT_EVENT_S2_FAULT = 2,
    REPORT_EVENT_WATCHDOG = 6,
    REPORT_EVENT_ANS = 50,
    REPORT_CAPTURE_TERMINAL_SYNC = 2,
    REPORT_CAPTURE_TERMINAL_ABORT = 3,
    REPORT_YOGA_PROGRESS_OFFSET = 0xfe40,
    REPORT_YOGA_SAMPLES_OFFSET = 0xff80,
    REPORT_YOGA_MAP_OFFSET = 0xfcc0,
    REPORT_MAP_DONE = 0,
    REPORT_MAP_FAILED = 1,
    REPORT_MAP_OUTSIDE = 5,
    REPORT_MAP_DEVICE = 9,
    REPORT_UART_READS = 10,
    REPORT_UART_WRITES = 11,
    REPORT_UART_TX = 12,
};

static uint32_t report_console_size(const uint64_t *report)
{
    uint32_t len = (uint32_t)(report[2 + 7] >> 32);
    return len > REPORT_CONSOLE_MAX ? REPORT_CONSOLE_MAX : len;
}

static void show_guest_console(const uint64_t *report)
{
    enum { FIRST_ROW = 36, MAX_ROWS = 3, MAX_COLS = 46 };
    const uint8_t *console = (const uint8_t *)report + REPORT_CONSOLE_OFFSET;
    uint32_t len = report_console_size(report);

    fbcon_at(FIRST_ROW, 0);
    fbcon_puts("CONSOLE BYTES = ");
    fbcon_dec(len);
    fbcon_puts("   TRAPS = ");
    fbcon_dec(report[2 + 2]);
    if (!len) {
        fbcon_at(FIRST_ROW + 1, 0);
        fbcon_puts("CONSOLE EMPTY - NO BYTES CAPTURED");
        return;
    }

    uint32_t pos = 0;
    for (unsigned row = FIRST_ROW + 1; row < FIRST_ROW + MAX_ROWS && pos < len; ++row) {
        char line[MAX_COLS + 1];
        unsigned col = 0;
        while (pos < len) {
            uint8_t byte = console[pos];
            if (byte == '\n') {
                ++pos;
                break;
            }
            if (byte == '\r' && pos + 1 < len && console[pos + 1] == '\n') {
                pos += 2;
                break;
            }
            if (col == MAX_COLS) break;
            ++pos;
            line[col++] = guest_console_glyph(byte);
        }
        line[col] = '\0';
        fbcon_at(row, 0);
        fbcon_puts(line);
    }
}

#if SNAPBOOT_YOGA_PROGRESS_DIAG
static void guest_tail_row(const uint8_t *ring, uint64_t mask, uint64_t end,
                           uint64_t *pos, unsigned cols, char *line)
{
    unsigned col = 0;
    while (*pos < end) {
        const uint8_t byte = ring[*pos & mask];
        if (byte == '\n') {
            ++*pos;
            break;
        }
        if (byte == '\r' && end - *pos > 1 && ring[(*pos + 1) & mask] == '\n') {
            *pos += 2;
            break;
        }
        if (col == cols) break;
        line[col++] = guest_console_glyph(byte);
        ++*pos;
    }
    line[col] = '\0';
}

#if SNAPBOOT_YOGA_APFS_LOG_FILTER
static int line_contains(const char *hay, const char *needle)
{
    for (unsigned i = 0; hay[i]; ++i) {
        unsigned j = 0;
        while (needle[j] && hay[i + j] == needle[j]) ++j;
        if (!needle[j]) return 1;
    }
    return 0;
}

#if SNAPBOOT_YOGA_APFS_LOG_FILTER == 1
static int line_is_apfs_interesting(const char *line)
{
    if (line_contains(line, "WAIT_FOR_NODE") || line_contains(line, "RETRYING (")) return 0;
    return line_contains(line, "APFS") || line_contains(line, "DISK0") ||
           line_contains(line, "DISK1") || line_contains(line, "DISK2") ||
           line_contains(line, "NX_") || line_contains(line, "ISC") ||
           line_contains(line, "69646961") || line_contains(line, "GUID") ||
           line_contains(line, "PARTITION") || line_contains(line, "CONTAINER") ||
           line_contains(line, "SUPERBLOCK") || line_contains(line, "MOUNT_");
}
#endif
#endif

#if SNAPBOOT_YOGA_FULL_CONSOLE
#define SNAPBOOT_CONSOLE_HAS_PREFIX(tail) ((tail)[0] == UINT64_C(0x324c4941544e4f43))
#else
#define SNAPBOOT_CONSOLE_HAS_PREFIX(tail) 0
#endif
#define SNAPBOOT_CONSOLE_HAS_TAIL(tail) \
    ((tail)[0] == UINT64_C(0x314c4941544e4f43) || SNAPBOOT_CONSOLE_HAS_PREFIX(tail))
#define SNAPBOOT_CONSOLE_TAIL_SIZE(tail) \
    (SNAPBOOT_CONSOLE_HAS_PREFIX(tail) ? (128u << 10) : (tail)[3])

static void show_guest_console_tail(const uint64_t *report, const struct snapboot_header *header,
                                    uint32_t width, uint32_t height)
{
    enum { FIRST_ROW = 46, COLS = 120, SCAN_BYTES = 4096 };
    const uint64_t *tail = report + 0xfde0 / sizeof(*report);
    const uint64_t address = tail[1], end = tail[2], capacity = SNAPBOOT_CONSOLE_TAIL_SIZE(tail);
    if (!SNAPBOOT_CONSOLE_HAS_TAIL(tail) || !end || !capacity ||
        (capacity & (capacity - 1)) || address < header->work || address >= header->report ||
        capacity > header->report - address || width < 320 || height < 40)
        return;
    const unsigned scale = width >= 1600 ? 3 : 2;
    const unsigned rows = (height - 20) / (9 * scale);
    unsigned cols = (width - 21) / (6 * scale);
    if (cols > COLS) cols = COLS;
    if (rows <= FIRST_ROW + 1) return;
    const uint8_t *ring = (const void *)(uintptr_t)address;
    const uint64_t mask = capacity - 1;
    const unsigned available = rows - FIRST_ROW - 1;
    char line[COLS + 1];
#if SNAPBOOT_YOGA_APFS_LOG_FILTER == 2
    (void)available;
    const uint64_t start = end > capacity ? end - capacity : 0;
    uint64_t ring_pos[4] = {start, start, start, start};
    unsigned ring_idx = 0;
    uint64_t found_pos = end;
    for (uint64_t pos = start; pos < end;) {
        uint64_t line_start = pos;
        guest_tail_row(ring, mask, end, &pos, cols, line);
        ring_pos[ring_idx & 3u] = line_start;
        ++ring_idx;
        if (line_contains(line, "7C3457EF") || line_contains(line, "IOGUID")) {
            found_pos = ring_idx >= 4u ? ring_pos[ring_idx & 3u] : start;
            break;
        }
    }
    fbcon_at(FIRST_ROW, 0);
    fbcon_puts("RAW CONTEXT AROUND GPT/APFS  END "); fbcon_dec(end);
    fbcon_puts("  FROM "); fbcon_dec(found_pos);
    unsigned row = FIRST_ROW + 1;
    for (uint64_t pos = found_pos; pos < end && row < rows;) {
        guest_tail_row(ring, mask, end, &pos, cols, line);
        fbcon_at(row++, 0);
        fbcon_puts(line);
    }
#elif SNAPBOOT_YOGA_APFS_LOG_FILTER == 1
    const uint64_t start = end > capacity ? end - capacity : 0;
    unsigned matched = 0;
    for (uint64_t pos = start; pos < end;) {
        guest_tail_row(ring, mask, end, &pos, cols, line);
        if (line_is_apfs_interesting(line)) ++matched;
    }
    unsigned skip = matched > available ? matched - available : 0;
    fbcon_at(FIRST_ROW, 0);
    fbcon_puts("APFS/ISC LOG FILTER  "); fbcon_dec(matched);
    fbcon_puts(" LINES OF "); fbcon_dec(end); fbcon_puts(" B (CAP ");
    fbcon_dec(capacity); fbcon_puts(")");
    unsigned row = FIRST_ROW + 1;
    for (uint64_t pos = start; pos < end && row < rows;) {
        guest_tail_row(ring, mask, end, &pos, cols, line);
        if (!line_is_apfs_interesting(line)) continue;
        if (skip) {
            --skip;
            continue;
        }
        fbcon_at(row++, 0);
        fbcon_puts(line);
    }
#else
    const uint64_t limit = capacity < SCAN_BYTES ? capacity : SCAN_BYTES;
    const uint64_t start = end > limit ? end - limit : 0;
    unsigned lines = 0;
    for (uint64_t pos = start; pos < end; ++lines)
        guest_tail_row(ring, mask, end, &pos, cols, line);
    unsigned skip = lines > available ? lines - available : 0;
    uint64_t pos = start;
    while (skip--) guest_tail_row(ring, mask, end, &pos, cols, line);
    fbcon_at(FIRST_ROW, 0);
    fbcon_puts("XNU CONSOLE TAIL  "); fbcon_dec(end); fbcon_puts(" BYTES TOTAL");
    if (pos) {
        fbcon_puts("  DISPLAY FROM BYTE "); fbcon_dec(pos);
    }
    for (unsigned row = FIRST_ROW + 1; pos < end; ++row) {
        guest_tail_row(ring, mask, end, &pos, cols, line);
        fbcon_at(row, 0);
        fbcon_puts(line);
    }
#endif
}
#endif

static void fbcon_hex32(uint32_t value)
{
    char text[11] = "0X00000000";
    for (unsigned i = 0; i < 8; ++i) {
        text[9 - i] = "0123456789ABCDEF"[value & 15];
        value >>= 4;
    }
    fbcon_puts(text);
}

static void show_entry_diagnostics(const uint32_t code[4], const uint64_t *report)
{
    const volatile uint64_t *snap =
        (const volatile uint64_t *)((const uint8_t *)report + 0xfe00);
    fbcon_at(25, 0);
    fbcon_puts("ENTRY CODE 0 1 "); fbcon_hex32(code[0]); fbcon_puts(" "); fbcon_hex32(code[1]); fbcon_puts("\n");
    fbcon_puts("ENTRY CODE 2 3 "); fbcon_hex32(code[2]); fbcon_puts(" "); fbcon_hex32(code[3]); fbcon_puts("\n");
    if (snap[0] != UINT64_C(0x3131535254455245)) {
        fbcon_puts("ERET SNAPSHOT UNAVAILABLE\n");
    } else {
        fbcon_field("HCR ERET    ", snap[1]);
        fbcon_field("SCTLR ERET  ", snap[2]);
        fbcon_field("TCR ERET    ", snap[3]);
        fbcon_field("TTBR1 ERET  ", snap[4]);
    }
    if (snap[6] != 1) {
        fbcon_puts("ENTRY PAR UNAVAILABLE\n");
    } else {
        uint64_t par = snap[5];
        uint64_t physical = par & UINT64_C(0x0000fffffff000);
        fbcon_field("ENTRY PAR   ", par);
        fbcon_field("ENTRY PAR PA", physical);
        if (par & 1) fbcon_puts("ENTRY PA MATCH UNKNOWN - AT FAULT\n");
        else if (physical == pins.entry_pa) fbcon_puts("ENTRY PA MATCH 1\n");
        else fbcon_puts("ENTRY PA MATCH 0\n");
    }
}

static unsigned decimal_width(uint64_t n)
{
    unsigned width = 1;
    while (n >= 10) { n /= 10; ++width; }
    return width;
}

static const uint64_t *report_async(const uint64_t *report, uint64_t index)
{
    return index && index < 8000 ? report + 2 + index : NULL;
}

#if SNAPBOOT_YOGA_STOP_EVENT_DIAG
static int report_ans_sptm_stop(const uint64_t *last, const uint64_t *async)
{
    const uint32_t selector = (uint32_t)last[2];
    const unsigned table = selector >> 8;
    return last[0] == REPORT_EVENT_ANS && (last[2] >> 32) &&
        (table == 5 || table == 6) && async && async[0] == REPORT_CAPTURE_TERMINAL_SYNC &&
        last[1] == async[34] && last[3] == async[1] && last[4] == async[2] &&
        async[17] == ((uint64_t)table << 32 | (selector & 0xff));
}

static void show_terminal_event(const uint64_t *last, const uint64_t *async)
{
    /* A call can preserve an earlier refusal. Keep that event visible
     * as evidence, but only label it as the stop if the capture agrees. */
    const int s2_fault = last[0] == REPORT_EVENT_S2_FAULT;
    const int matched = last[1] == async[1 + 33] &&
        (!s2_fault || (async[0] == REPORT_CAPTURE_TERMINAL_ABORT &&
         last[3] == async[1 + 34] && last[4] == async[1 + 35]));
    if (report_ans_sptm_stop(last, async)) {
        const uint32_t selector = (uint32_t)last[2];
        fbcon_at(16, 52); fbcon_field("STOP ANS PC ", last[1]);
        fbcon_at(17, 52);
        fbcon_puts("TABLE "); fbcon_dec(selector >> 8);
        fbcon_puts(" FN "); fbcon_dec(selector & 0xff);
        fbcon_puts(" RC "); fbcon_hexmin(last[2] >> 32);
        fbcon_at(18, 52);
        fbcon_puts("X0 "); fbcon_hexmin(last[3]);
        fbcon_puts(" X1 "); fbcon_hexmin(last[4]);
        fbcon_puts(" X4 "); fbcon_hexmin(async[5]);
        return;
    }
#if SNAP_YOGA_ACC_STOP_DIAG
    const uint64_t acc = last[5];
    /* The model refusal records IPA in the terminal snapshot's FAR slot. */
    if (matched && async[0] == REPORT_CAPTURE_TERMINAL_ABORT &&
        last[0] == ACC_STOP_EVENT && last[1] == ACC_STOP_PC && last[3] == ACC_STOP_IPA &&
        last[4] == ACC_STOP_ESR && last[4] == async[1 + 34] && last[3] == async[1 + 35] &&
        (acc & ACC_STOP_TAG_MASK) == ACC_STOP_TAG) {
        fbcon_at(16, 52);
        fbcon_puts("STOP ACC READ PC "); fbcon_hex(last[1]);
        fbcon_at(17, 52);
        fbcon_puts("IPA "); fbcon_hexmin(last[3]);
        fbcon_puts(" RC "); fbcon_dec((uint32_t)last[2]);
        fbcon_puts(" RESTORED "); fbcon_dec((acc >> ACC_STOP_RESTORED_SHIFT) & 1);
        fbcon_puts(" WRITTEN "); fbcon_hexmin((acc >> ACC_STOP_WRITTEN_SHIFT) & ACC_STOP_WRITTEN_MASK);
        fbcon_at(18, 52);
        fbcon_puts("SEL +38 "); fbcon_hexmin((uint16_t)(acc >> 16));
        fbcon_puts("  SEL +48 "); fbcon_hexmin((uint16_t)acc);
        return;
    }
#endif
#if SNAP_YOGA_DART_POWERUP_DIAG
    if (matched && last[0] == EV_DART_POWERUP_FAILED &&
        async[0] == REPORT_CAPTURE_TERMINAL_SYNC && async[1 + 16] == DART_POWERUP_SELECTOR) {
        const uint64_t status = last[2];
        const unsigned matches = (unsigned)(status >> DART_POWERUP_MATCH_SHIFT);
        fbcon_at(16, 52);
        fbcon_puts("STOP DART POWERUP PC "); fbcon_hex(last[1]);
        fbcon_at(17, 52);
        fbcon_puts("ID "); fbcon_hexmin(async[1]);
        fbcon_puts(" RC "); fbcon_dec((uint16_t)(status >> DART_POWERUP_RESULT_SHIFT));
        fbcon_puts(" MATCHES "); fbcon_dec(matches);
        fbcon_puts(" X16 "); fbcon_hex(async[1 + 16]);
        if (matches) {
            fbcon_at(18, 52);
            fbcon_puts("FIRST BASE "); fbcon_hexmin(last[3]);
            fbcon_puts(" POLICY ");
            if ((uint32_t)status == DART_POWERUP_INVALID_POLICY) fbcon_puts("INVALID");
            else fbcon_hexmin((uint32_t)status);
            fbcon_puts(" INIT "); fbcon_hexmin(last[4] >> 32);
            fbcon_puts(" POWERED "); fbcon_hexmin((uint32_t)last[4]);
        }
        return;
    }
#endif
    fbcon_at(16, 52);
    if (!last[0]) {
        fbcon_puts("STOP EVENT UNAVAILABLE");
    } else {
        fbcon_puts(matched ? "STOP EVENT " : "LAST EVENT ");
        fbcon_hexmin(last[0]);
        fbcon_puts(" PC "); fbcon_hex(last[1]);
        fbcon_at(17, 52);
        if (s2_fault && matched) {
            if (last[2]) fbcon_field("STOP IPA ", last[2]);
            else fbcon_puts("STOP IPA UNRESOLVED");
        } else {
            fbcon_puts("EVENT A "); fbcon_hex(last[2]);
            fbcon_puts(" B "); fbcon_hex(last[3]);
        }
    }
    fbcon_at(18, 52);
#if SNAPBOOT_YOGA_AVD_STOP_DIAG
    /* Boot build 26A428: the confirmed AVD version load uses x0 + uxtw(w8).
     * Only interpret the registers when the terminal event and abort agree. */
    if (s2_fault && matched && last[1] == UINT64_C(0xfffffe0008bdea1c) &&
        last[3] == UINT64_C(0x93930005)) {
        const uint64_t x0 = async[1];
        const uint32_t w1 = (uint32_t)async[2], w8 = (uint32_t)async[9];
        fbcon_puts("AVD X0 "); fbcon_hex(x0);
        fbcon_puts(" W1 "); fbcon_hexmin(w1);
        fbcon_puts(" W8 "); fbcon_hexmin(w8);
        fbcon_puts(x0 + w8 == async[1 + 35] ? "  EA=FAR" : "  EA!=FAR");
        return;
    }
#endif
    if (last[0] && !(s2_fault && matched)) {
        fbcon_puts("EVENT C "); fbcon_hex(last[4]);
        fbcon_puts(" ");
    }
    fbcon_field("X16 ", async[1 + 16]);
}
#endif

static void show_report_diagnostics(const uint64_t *report, const uint64_t *async)
{
    const uint64_t *out = report + 2;
    const uint64_t *regs = out + 3208;
    uint64_t traps = out[2], events = out[3], aborts = (uint32_t)out[4];
    uint64_t calls = (uint32_t)out[7], console = out[7] >> 32;
    unsigned row = 9;
    fbcon_at(row++, 0);
    fbcon_puts("TRAPS "); fbcon_dec(traps);
    if (6 + decimal_width(traps) + 10 + decimal_width(events) > 46)
        fbcon_at(row++, 0);
    else fbcon_puts("   ");
    fbcon_puts("EVENTS "); fbcon_dec(events);
    if (6 + decimal_width(traps) + 10 + decimal_width(events) +
        10 + decimal_width(aborts) > 46)
        fbcon_at(row++, 0);
    else fbcon_puts("   ");
    fbcon_puts("ABORTS "); fbcon_dec(aborts);
    fbcon_at(row++, 0);
    fbcon_puts("CALLS "); fbcon_dec(calls);
    fbcon_puts("   CONSOLE "); fbcon_dec(console);
    fbcon_at(row++, 0);
    fbcon_field("FAULT ESR ", out[6]);
    fbcon_puts("EXCEPTIONS "); fbcon_dec(regs[0]); fbcon_puts("\n");
    fbcon_field("LAST PC  ", regs[70]);
    fbcon_field("LAST ESR ", regs[71]);
    fbcon_field("LAST FAR ", regs[72]);
    if (!async) {
        fbcon_puts("ASYNC IDX INVALID\n");
    } else {
        fbcon_puts("WDT CAP "); fbcon_dec(async[0]); fbcon_puts("\n");
        fbcon_field("WDT SPSR ", async[1 + 32]);
        fbcon_field("WDT PC  ", async[1 + 33]);
        fbcon_field("WDT ESR ", async[1 + 34]);
        fbcon_field("WDT FAR ", async[1 + 35]);
    }
    const uint64_t *counters = out + REPORT_COUNTERS_WORD;
    fbcon_at(10, 52); fbcon_puts("UART READS "); fbcon_dec(counters[REPORT_UART_READS]);
    fbcon_at(11, 52); fbcon_puts("UART WRITES "); fbcon_dec(counters[REPORT_UART_WRITES]);
    fbcon_at(12, 52); fbcon_puts("UART TX "); fbcon_dec(counters[REPORT_UART_TX]);
    if (async && async[0]) {
        fbcon_at(14, 52); fbcon_field("STOP LR ", async[31]);
        fbcon_at(15, 52); fbcon_field("STOP SP ", async[32]);
    }
    const uint64_t *last = out + REPORT_LAST_EVENT_WORD;
#if SNAPBOOT_YOGA_STOP_EVENT_DIAG
    if (async && (async[0] == REPORT_CAPTURE_TERMINAL_SYNC ||
                  async[0] == REPORT_CAPTURE_TERMINAL_ABORT)) {
        show_terminal_event(last, async);
        return;
    }
#endif
    if (last[0] == REPORT_EVENT_WATCHDOG) {
        fbcon_at(16, 52); fbcon_field("EL1 LAST ESR ", last[2]);
        fbcon_at(17, 52); fbcon_field("EL1 LAST FAR ", last[3]);
        fbcon_at(18, 52); fbcon_field("EL1 LAST ELR ", last[4]);
    }
}

#if SNAPBOOT_YOGA_SMP
static void show_yoga_smp_diag(const uint64_t *report, const uint64_t *async,
                              uint64_t ram_lo, uint64_t ram_hi)
{
    const uint64_t *out = report + 2;
    const uint64_t *last = out + REPORT_LAST_EVENT_WORD;
    const uint64_t *cpu_flow = out + 4663;
    const uint64_t *vcpu_flow = out + 4671;
    const uint64_t *svc_flow = out + (4671u + SNAPBOOT_YOGA_SMP_CPUS * 12u + 3u);
    const uint64_t *rt_store = svc_flow + (4u + SNAPBOOT_YOGA_SMP_CPUS * 2u);
    /* Show core acquire counts on row 34 col 0 (replaces LOGVAR). */
    fbcon_clear_cols(34, 51);
    fbcon_at(34, 0);
    fbcon_puts(SNAPBOOT_YOGA_SMP_CPUS == 12u ? "SMP12 " : "SMP6 ACQ ");
    unsigned show_n = SNAPBOOT_YOGA_SMP_CPUS > 6u ? 6u : SNAPBOOT_YOGA_SMP_CPUS;
    for (unsigned n = 0; n < show_n; ++n) {
        if (n) fbcon_puts("/");
        fbcon_dec(svc_flow[2 + n * 2]);
    }
    if (last[0] == REPORT_EVENT_WATCHDOG) return;
#if SNAPBOOT_YOGA_STOP_EVENT_DIAG
    if (report_ans_sptm_stop(last, async)) return;
#else
    (void)async;
#endif
    fbcon_at(16, 52);
    fbcon_puts("SMP STOP "); fbcon_hexmin(svc_flow[1]);
    fbcon_puts(" LIFE "); fbcon_hexmin(svc_flow[14]);
    fbcon_puts(" REG "); fbcon_hexmin(cpu_flow[0]);
    fbcon_puts(" LAST "); fbcon_dec(cpu_flow[6]);
    fbcon_puts(" REUSE "); fbcon_dec(svc_flow[15]);
    fbcon_at(17, 52);
    fbcon_puts("SMP ACQ "); fbcon_dec(svc_flow[2]);
    fbcon_puts("/"); fbcon_dec(svc_flow[4]);
    fbcon_puts("/"); fbcon_dec(svc_flow[6]);
    fbcon_puts(" FLT "); fbcon_hexmin(svc_flow[3]);
    fbcon_puts("/"); fbcon_hexmin(svc_flow[5]);
    fbcon_puts(" P1 "); fbcon_dec(vcpu_flow[12 + 3]);
    fbcon_puts(" E1 "); fbcon_dec(vcpu_flow[12 + 7]);
    uint64_t c1_out_pa = rt_store[5 + 1];
    fbcon_at(18, 52);
    if (c1_out_pa && (c1_out_pa & 7ull) == 0 &&
        c1_out_pa >= ram_lo && c1_out_pa + 0x200ull <= ram_hi) {
        const volatile uint64_t *c1 = (const volatile uint64_t *)(uintptr_t)c1_out_pa;
        fbcon_puts("C1 PR "); fbcon_hexmin(c1[0]);
        fbcon_puts(" CP "); fbcon_dec(c1[6]);
        fbcon_puts(" FL "); fbcon_hexmin(c1[7]);
        fbcon_puts(" BAD "); fbcon_hexmin(c1[4]);
        fbcon_puts(" VAL "); fbcon_hexmin(c1[5]);
    } else {
        fbcon_puts("C1 OUT "); fbcon_hexmin(c1_out_pa);
    }
}
#endif

#if SNAPBOOT_YOGA_PMU_RTC
static void show_top_endpoints(const uint64_t *report)
{
    const uint64_t *calls = report + 2 + REPORT_ENDPOINTS_WORD;
    unsigned first = REPORT_ENDPOINT_OTHER, second = REPORT_ENDPOINT_OTHER;
    uint64_t next = 0;
    for (unsigned i = 0; i < REPORT_ENDPOINT_OTHER; ++i) {
        if (calls[i] > calls[first]) {
            second = first;
            next = calls[first];
            first = i;
        } else if (calls[i] > next) {
            second = i;
            next = calls[i];
        }
    }
    if (!calls[first]) return;
    fbcon_at(9, 52);
    fbcon_puts("TOP ENDPOINTS ");
    if (first == REPORT_ENDPOINT_OTHER) fbcon_puts("OTHER");
    else fbcon_hexmin(first);
    fbcon_puts(" "); fbcon_dec(calls[first]);
    if (next) {
        fbcon_puts("  ");
        if (second == REPORT_ENDPOINT_OTHER) fbcon_puts("OTHER");
        else fbcon_hexmin(second);
        fbcon_puts(" "); fbcon_dec(next);
    }
}
#endif

static uint64_t elapsed_value(uint64_t ticks, uint64_t hz)
{
    return hz ? (ticks / hz) * 1000 + ((ticks % hz) * 1000) / hz : ticks;
}

static void show_elapsed(uint64_t ticks, uint64_t hz)
{
    fbcon_dec(elapsed_value(ticks, hz));
    fbcon_puts(hz ? " MS" : " TICKS");
}

static void show_yoga_mapping(const uint64_t *report, uint64_t hz)
{
    const uint64_t *map = report + REPORT_YOGA_MAP_OFFSET / sizeof(*report);
    const int phase_timing = map[0] == UINT64_C(0x3250414d41474f59);
    if (!phase_timing && map[0] != UINT64_C(0x3150414d41474f59)) return;
    const uint64_t *counters = report + 2 + REPORT_COUNTERS_WORD;
    fbcon_at(13, 52);
    fbcon_puts("MAP PAGE DONE "); fbcon_dec(counters[REPORT_MAP_DONE]);
    fbcon_puts("  FAILED "); fbcon_dec(counters[REPORT_MAP_FAILED]);
    fbcon_puts("  OUTSIDE "); fbcon_dec(counters[REPORT_MAP_OUTSIDE]);
    fbcon_puts("  DEVICE "); fbcon_dec(counters[REPORT_MAP_DEVICE]);
    fbcon_at(19, 52);
    fbcon_puts("MAP PAGE DISPATCH "); show_elapsed(map[1], hz);
    fbcon_puts("  GUARD CLOSE "); show_elapsed(map[2], hz);
    fbcon_at(36, 52);
    fbcon_puts("GUARD WRITES "); fbcon_dec(map[3]);
    fbcon_puts("  UNCHANGED "); fbcon_dec(map[4]);
    if (!phase_timing) return;
    fbcon_at(45, 52);
    fbcon_puts(hz ? "MAP MS " : "MAP TICKS ");
    fbcon_puts("WALK "); fbcon_dec(elapsed_value(map[5], hz));
    fbcon_puts(" INS "); fbcon_dec(elapsed_value(map[6], hz));
    fbcon_puts(" TLB "); fbcon_dec(elapsed_value(map[7], hz));
    fbcon_puts(" OTHER ");
    uint64_t other = map[1];
    unsigned i = 5;
    for (; i <= 7 && map[i] <= other; ++i) other -= map[i];
    if (i == 8) fbcon_dec(elapsed_value(other, hz));
    else fbcon_puts("INVALID");

    const uint64_t *ranges = report + 2 + REPORT_RANGES_WORD;
    if (!ranges[0] || ranges[0] > REPORT_MAP_RANGES) return;
    const uint64_t *largest = ranges + 2;
    for (uint64_t i = 1; i < ranges[0]; ++i) {
        const uint64_t *range = ranges + 2 + 4 * i;
        if (range[2] > largest[2]) largest = range;
    }
    fbcon_at(44, 0);
    fbcon_puts("LARGEST RECORDED OUTSIDE PA "); fbcon_hex(largest[1]);
    fbcon_at(45, 0);
    fbcon_puts("PAGES "); fbcon_dec(largest[2]);
    fbcon_puts("  SPANS "); fbcon_dec(ranges[0]);
    fbcon_puts("  DROPPED "); fbcon_dec(ranges[1]);
}

static void show_pmap_remaining(uint64_t pc, uint64_t cursor, uint64_t end)
{
    /* pmap_map_bd_with_options loop supplied for the pinned 26A428 image.
     * Within the loop X19 is the current cursor and X20 the exclusive end. */
    const uint64_t loop_first = UINT64_C(0xfffffe000ba6595c);
    const uint64_t loop_last = UINT64_C(0xfffffe000ba659a4);
    const uint64_t page_bytes = UINT64_C(0x4000);
    if (pc < loop_first || pc > loop_last) return;
    fbcon_puts("  LEFT 16K PAGES ");
    if (cursor > end || ((cursor | end) & (page_bytes - 1))) fbcon_puts("INVALID");
    else fbcon_dec((end - cursor) / page_bytes);
}

#if SNAP_YOGA_DART_POWERUP_DIAG && SNAP_YOGA_APR_POWERUP_DIAG
static void show_dart_apr_field(unsigned row, const char *label, uint32_t value, int power)
{
    fbcon_at(row, 52);
    fbcon_puts(label);
    if (power && value == DART_APR_POWER_UNAVAILABLE)
        fbcon_puts("UNAVAILABLE");
    else
        fbcon_hexmin(value);
}

static int show_dart_apr_powerup(const uint64_t *report, const uint64_t *async)
{
    const uint64_t *last = report + 2 + REPORT_LAST_EVENT_WORD;
    const struct dart_apr_powerup_diag *apr =
        (const void *)((const uint8_t *)report + DART_APR_DIAG_OFFSET);
    if (!async || async[0] != REPORT_CAPTURE_TERMINAL_SYNC ||
        async[1] != DART_APR_ID || async[1 + 16] != DART_POWERUP_SELECTOR ||
        last[0] != EV_DART_POWERUP_FAILED || last[1] != async[1 + 33] ||
        last[2] >> DART_POWERUP_MATCH_SHIFT != 1 || last[3] != DART_APR_BASE ||
        apr->magic != DART_APR_DIAG_MAGIC || apr->pc != last[1])
        return 0;

    fbcon_at(20, 52);
    fbcon_puts("DART APR SID 0 MODEL STATE");
    show_dart_apr_field(21, "TCR ", apr->tcr, 0);
    show_dart_apr_field(22, "TTBR ", apr->ttbr, 0);
    show_dart_apr_field(23, "ENABLE ", apr->enabled, 0);
    show_dart_apr_field(24, "INIT BIT ", apr->initialized, 0);
    show_dart_apr_field(25, "POWERED BIT ", apr->powered, 0);
    show_dart_apr_field(26, "ERROR ", apr->error, 0);
    show_dart_apr_field(27, "ERROR MASK ", apr->error_mask, 0);
    show_dart_apr_field(28, "ERROR STREAMS 0 ", apr->error_streams, 0);
    show_dart_apr_field(29, "PMGR PRORES LEVEL ", apr->pmgr_level, 1);
    show_dart_apr_field(30, "PMP PRORES REQUEST ", apr->pmp_request, 1);
    show_dart_apr_field(31, "PMP PRORES ACK ", apr->pmp_ack, 1);
    return 1;
}
#endif

#if SNAP_YOGA_ACC_STOP_DIAG && SNAP_YOGA_ACC_WRITE_DIAG
static int show_acc_write_sources(const uint64_t *report, const uint64_t *async)
{
    const uint64_t *last = report + 2 + REPORT_LAST_EVENT_WORD;
    const struct acc_boot_write_diag *writes =
        (const void *)((const uint8_t *)report + ACC_WRITE_REPORT_OFFSET);
    if (!async || async[0] != REPORT_CAPTURE_TERMINAL_ABORT ||
        last[0] != ACC_STOP_EVENT || last[1] != ACC_STOP_PC || last[1] != async[34] ||
        last[3] != ACC_STOP_IPA || last[3] != async[36] ||
        last[4] != ACC_STOP_ESR || last[4] != async[35] ||
        (last[5] & ACC_STOP_TAG_MASK) != ACC_STOP_TAG ||
        writes->magic != ACC_WRITE_REPORT_MAGIC)
        return 0;

    static const char *const labels[ACC_WRITE_COUNT] = {
        [ACC_WRITE_RESTORE] = "WRITE +F8 ",
        [ACC_WRITE_SEL38] = "WRITE +38 ",
        [ACC_WRITE_SEL48] = "WRITE +48 ",
    };
    fbcon_at(20, 52);
    fbcon_puts("ACC LAST ACCEPTED WRITES");
    for (unsigned i = 0; i < ACC_WRITE_COUNT; ++i) {
        fbcon_at(21 + i, 52);
        fbcon_puts(labels[i]);
        if (!writes->writes[i].pc) {
            fbcon_puts("UNAVAILABLE");
            continue;
        }
        fbcon_puts("PC "); fbcon_hex(writes->writes[i].pc);
        fbcon_puts(" LR "); fbcon_hex(writes->writes[i].lr);
    }
    fbcon_at(24, 52); fbcon_field("ACC SAMPLE INDEX X12 ", async[1 + 12]);
    fbcon_at(25, 52); fbcon_field("ACC BASE VA X16 ", async[1 + 16]);
    fbcon_at(26, 52); fbcon_field("ACC SAMPLE OFFSET X9 ", async[1 + 9]);
    fbcon_at(27, 52); fbcon_field("ACC SAMPLE VA X23 ", async[1 + 23]);
    fbcon_at(28, 52); fbcon_field("ACC RECORD VA X24 ", async[1 + 24]);
#if SNAP_YOGA_ACC_RECORD_DIAG
    for (unsigned i = ACC_WRITE_SEL38; i <= ACC_WRITE_SEL48; ++i) {
        const uint64_t expected = i == ACC_WRITE_SEL38 ? ACC_SEL38_WRITE_PC : ACC_SEL48_WRITE_PC;
        const uint64_t sample_record = async[1 + 24];
        const uint64_t record = writes->writes[i].record_va;
        const uint64_t base = writes->writes[i].base_va;
        const unsigned row = 29 + 2 * (i - ACC_WRITE_SEL38);
        fbcon_at(row, 52);
        fbcon_puts(i == ACC_WRITE_SEL38 ? "SEL +38 " : "SEL +48 ");
        if (writes->writes[i].pc != expected) {
            fbcon_puts("RECORD UNAVAILABLE");
            continue;
        }
        fbcon_puts("X8 "); fbcon_hex(record);
        fbcon_puts(" X9 "); fbcon_hex(base);
        fbcon_at(row + 1, 52);
        fbcon_puts("SAME FIELD VA ");
        fbcon_puts(record && sample_record >= 8 && record == sample_record - 8 ? "YES" : "NO");
        fbcon_puts("  SAME BASE VA ");
        fbcon_puts(base && base == async[1 + 16] ? "YES" : "NO");
    }
#endif
    return 1;
}
#endif

static void show_guest_progress(const uint64_t *report, const uint64_t *async, uint64_t hz)
{
    int show_samples = 1;
#if SNAP_YOGA_DART_POWERUP_DIAG && SNAP_YOGA_APR_POWERUP_DIAG
    show_samples = !show_dart_apr_powerup(report, async);
#endif
#if SNAP_YOGA_ACC_STOP_DIAG && SNAP_YOGA_ACC_WRITE_DIAG
    if (show_samples)
        show_samples = !show_acc_write_sources(report, async);
#endif
    const uint64_t *samples = report + REPORT_YOGA_SAMPLES_OFFSET / sizeof(*report);
    const uint64_t *progress = report + REPORT_YOGA_PROGRESS_OFFSET / sizeof(*report);
    const uint64_t sample_version = samples[0];
    const int split_timing = sample_version == UINT64_C(0x3453454c504d5359);
    if ((!split_timing && sample_version != UINT64_C(0x3353454c504d5359)) ||
        samples[1] > 5) return;
    if (show_samples) {
        fbcon_at(20, 52); fbcon_puts("PC SAMPLES "); fbcon_dec(samples[1]);
        for (unsigned n = 0; n < samples[1]; ++n) {
            const uint64_t pc = samples[3 + 2 * n];
            const uint64_t *p = progress + 4 * n;
            const unsigned row = 21 + 3 * n;
            fbcon_at(row, 52);
            fbcon_puts("SAMPLE "); fbcon_dec(n + 1);
            fbcon_puts(" "); show_elapsed(samples[2 + 2 * n], hz);
            fbcon_puts(" PC "); fbcon_hex(pc);
            fbcon_at(row + 1, 52);
            fbcon_puts("X19 "); fbcon_hex(p[0]); fbcon_puts(" X20 "); fbcon_hex(p[1]);
            fbcon_at(row + 2, 52);
            fbcon_puts("CALLS "); fbcon_dec(p[2]);
            fbcon_puts("  SYNC C "); show_elapsed(p[3], hz);
            show_pmap_remaining(pc, p[0], p[1]);
        }
    }
    if (async && async[0]) {
        fbcon_at(37, 52);
        fbcon_puts("STOP X19 "); fbcon_hex(async[20]);
        fbcon_puts(" X20 "); fbcon_hex(async[21]);
        fbcon_at(38, 52);
        fbcon_puts("STOP X21 "); fbcon_hex(async[22]);
        show_pmap_remaining(async[34], async[20], async[21]);
    }
    fbcon_at(39, 52);
    fbcon_puts("SYNC C TOTAL "); show_elapsed(progress[20], hz);
    fbcon_puts("  CALL DISPATCH "); show_elapsed(progress[21], hz);
    if (split_timing) {
        fbcon_at(41, 52);
        fbcon_puts("PRE DISPATCH "); show_elapsed(progress[22], hz);
        fbcon_puts("  ALL DISPATCH "); show_elapsed(progress[23], hz);
    }
}

#if SNAPBOOT_YOGA_PROGRESS_DIAG
static void show_progress_stop_registers(const uint64_t *async)
{
    if (!async || !async[0]) return;
    /* The flag is followed by the saved x0 through x30 in the async frame. */
    const uint64_t *x = async + 1;
    fbcon_at(43, 52); fbcon_puts("STOP X8 "); fbcon_hex(x[8]);
    fbcon_puts(" X10 "); fbcon_hex(x[10]);
    fbcon_puts(" X11 "); fbcon_hex(x[11]);
    fbcon_at(44, 52); fbcon_puts("STOP X12 "); fbcon_hex(x[12]);
    fbcon_puts(" X13 "); fbcon_hex(x[13]);
}
#endif

/* The run's evidence, into NVRAM. snapboot-collect reads it back and writes
 * last-log.bin, so a failure is read as data instead of as a photograph. */
static struct {
    uint64_t summary[1 + SNAP_LOG_WORDS];
    uint8_t console[REPORT_CONSOLE_MAX];
} snap_log_data;

static void save_log_variable(const uint64_t *report, uint64_t pt_stage,
                              uint64_t async_index, const uint64_t *async, uint64_t runtime_mask)
{
    const unsigned log_status_row = 34;
    fbcon_at(40, 52);
    if (runtime_mask == UINT64_MAX) fbcon_puts("RT SERVICES MASK UNAVAILABLE");
    else fbcon_field("RT SERVICES MASK ", runtime_mask);
    fbcon_at(log_status_row, 0);
    if (!runtime_set_variable) {
        fbcon_puts("LOGVAR NO RUNTIME SERVICES\n");
        return;
    }
    if (console_gone && !(runtime_mask & EFI_RT_SUPPORTED_SET_VARIABLE)) {
        fbcon_puts("LOGVAR SET UNSUPPORTED BY FIRMWARE");
        return;
    }
    const uint64_t *out = report + 2;
    const uint8_t *bytes = (const uint8_t *)report;
    const uint64_t *counters = out + REPORT_COUNTERS_WORD;
    snap_log_data.summary[0] = SNAP_LOG_MAGIC;
    uint64_t *w = &snap_log_data.summary[1];
    w[0] = report[0];                       /* monitor status */
    w[1] = report[1];                       /* guest entered */
    for (unsigned n = 0; n < 8; n++) w[2 + n] = out[n];
    for (unsigned n = 0; n < 28; n++)       /* trace ring at report + 0xfd00 */
        w[10 + n] = *(const volatile uint64_t *)(bytes + 0xfd00 + n * 8);
    for (unsigned n = 0; n < 8; n++)        /* ERET snapshot at report + 0xfe00 */
        w[38 + n] = *(const volatile uint64_t *)(bytes + 0xfe00 + n * 8);
    w[46] = async_index;
    w[47] = pt_stage;
    w[48] = UINT64_C(0x544f4f4250414e53);   /* "SNAPBOOT", tail marker */
    /* Keep the original 520-byte prefix. Use its reserved words for the
     * extended report, then append exactly the console bytes we captured. */
    w[49] = SNAP_LOG_EXT_VERSION;
    w[50] = async ? async[0] : 0;
    for (unsigned n = 0; n < 6; ++n)
        w[51 + n] = async ? async[31 + n] : 0;  /* LR, SP, SPSR, PC, ESR, FAR */
    w[57] = counters[REPORT_UART_READS];
    w[58] = counters[REPORT_UART_WRITES];
    w[59] = counters[REPORT_UART_TX];
    const uint32_t len = report_console_size(report);
    w[60] = len;
    for (uint32_t n = 0; n < len; ++n)
        snap_log_data.console[n] = bytes[REPORT_CONSOLE_OFFSET + n];
    fbcon_puts("LOGVAR SET PENDING");
    efi_status log_status = runtime_set_variable(snap_log_name, &snap_log_guid, 7u,
                         sizeof(snap_log_data.summary) + len, &snap_log_data);
    fbcon_clear_cols(log_status_row, 48);
    fbcon_at(log_status_row, 0);
    fbcon_puts("LOGVAR SET ");
    fbcon_hex(log_status);
    fbcon_puts("\n");
}

#if SNAPBOOT_YOGA_USB_LOG
static void save_usb_log(uint64_t dma_pa, const uint64_t *report,
                         const struct snapboot_header *header,
                         const uint64_t *async, uint64_t terminal,
                         uint64_t report_status, uint64_t entered,
                         uint64_t pt_stage, uint64_t async_index,
                         uint64_t last_phase, uint64_t timer_hz,
                         uint64_t ran_ticks, uint64_t epoch_us,
                         const uint32_t entry_code[4])
{
    const unsigned row = 32;
    if (!dma_pa || !console_gone) return;
    fbcon_clear_cols(row, 51);
    fbcon_at(row, 0);
    fbcon_puts("USBLOG WRITING...");

    struct snap_usblog_input in;
    for (unsigned i = 0; i < sizeof(in); ++i) ((uint8_t *)&in)[i] = 0;
    in.report = report;
    in.async = async;
    in.terminal = terminal;
    in.report_status = report_status;
    in.entered = entered;
    in.pt_stage = pt_stage;
    in.async_index = async_index;
    in.last_phase = last_phase;
    in.timer_hz = timer_hz;
    in.monitor_ran_ticks = ran_ticks;
    in.epoch_us = epoch_us;
#if SNAPBOOT_YOGA_BOOT_PROFILE
#if SNAPBOOT_YOGA_USB_CONSOLE
    boot_profile.usb_console = (struct snap_usblog_usb_console){
        .magic = SNAP_USBLOG_USB_CONSOLE_MAGIC, .status = yoga_cdc.status,
        .start_gctl = yoga_cdc.start_gctl, .start_gsnpsid = yoga_cdc.start_gsnpsid,
        .start_flags = yoga_cdc.start_flags | yoga_cdc.first_role_flags |
                       (yoga_cdc.role_retries << YOGA_CDC_RETRY_COUNT_SHIFT),
        .init_rc = yoga_cdc.init_rc, .init_step = yoga_cdc.device.stats.init_step,
        .rx_bytes = yoga_cdc.bytes_in, .tx_bytes = yoga_cdc.bytes_out, .skipped = yoga_cdc.skipped,
        .resets = yoga_cdc.device.stats.resets, .disconnects = yoga_cdc.device.stats.disconnects,
        .shell_ready = yoga_cdc.shell_ready,
    };
#if SNAPBOOT_YOGA_USB_ROLE_TRACE
    if (yoga_cdc.role_trace.magic == SNAP_USBLOG_USB_ROLE_TRACE_MAGIC)
        in.usb_role_trace = &yoga_cdc.role_trace;
#endif
#endif
    if (boot_profile.magic == SNAP_USBLOG_BOOT_PROFILE_MAGIC)
        in.boot_profile = &boot_profile;
#endif
#if SNAPBOOT_YOGA_FW_PREFLIGHT
    if (yoga_fw.magic == SNAP_USBLOG_YOGA_FW_MAGIC) in.yoga_fw = &yoga_fw;
#endif
    for (unsigned i = 0; i < 4u; ++i) in.entry_code[i] = entry_code[i];

    unsigned shown = trace_history_count < 20u ? trace_history_count : 20u;
    unsigned start = trace_history_count < 20u ? 0u : (trace_history_count % 20u);
    in.trace_count = shown;
    for (unsigned i = 0; i < shown; ++i)
        in.trace_history[i] = trace_history[(start + i) % 20u];

    if (report && header) {
        const uint64_t *tail = report + 0xfde0 / sizeof(*report);
        const uint64_t address = tail[1], end = tail[2], capacity = SNAPBOOT_CONSOLE_TAIL_SIZE(tail);
        if (SNAPBOOT_CONSOLE_HAS_TAIL(tail) && end && capacity &&
            !(capacity & (capacity - 1)) && address >= header->work &&
            address < header->report && capacity <= header->report - address) {
            in.console_ring = (const uint8_t *)(uintptr_t)address;
            in.console_end = end;
            in.console_capacity = capacity;
#if SNAPBOOT_YOGA_FULL_CONSOLE
            if (SNAPBOOT_CONSOLE_HAS_PREFIX(tail)) {
                const uint64_t head = tail[3];
                const uint64_t bytes = end < SNAP_USBLOG_FULL_LIMIT ? end : SNAP_USBLOG_FULL_LIMIT;
                if (head >= header->work && head < header->report && bytes <= header->report - head) {
                    in.full_console = (const uint8_t *)(uintptr_t)head;
                    in.full_bytes = (uint32_t)bytes;
                }
            }
#endif
        }
    }

    struct snap_usblog_result r =
        snap_usb_write_log((uint8_t *)(uintptr_t)dma_pa, SNAP_USBLOG_DMA_BYTES, &in);
    fbcon_clear_cols(row, 51);
    fbcon_at(row, 0);
    if (r.ok) {
        fbcon_puts("USBLOG OK S"); fbcon_dec(r.slot);
        fbcon_puts(" #"); fbcon_dec(r.seq);
        fbcon_puts(" "); fbcon_dec(r.console_written); fbcon_puts("B");
    } else {
        fbcon_puts("USBLOG ERR ST "); fbcon_dec((uint64_t)r.step);
        fbcon_puts(" RC "); fbcon_hexmin((uint64_t)(int64_t)r.rc);
        fbcon_puts(" ID "); fbcon_hexmin(r.vid_pid);
        fbcon_clear_cols(row + 1, 51);
        fbcon_at(row + 1, 0);
        fbcon_puts("C "); fbcon_hexmin(r.ctrl_base);
        fbcon_puts(" P0 "); fbcon_hexmin(r.pre_portsc[0][0]); fbcon_puts("/"); fbcon_hexmin(r.pre_portsc[0][1]);
        fbcon_puts(" PT "); fbcon_hexmin(r.post_portsc);
    }
}
#endif

#ifndef SNAPBOOT_YOGA_HW_PROBE
#define SNAPBOOT_YOGA_HW_PROBE 0
#endif
#ifndef SNAPBOOT_YOGA_GPU_STAGE3
#define SNAPBOOT_YOGA_GPU_STAGE3 0
#endif
#ifndef SNAPBOOT_YOGA_GPU_ADOPT
#define SNAPBOOT_YOGA_GPU_ADOPT 0
#endif
#ifndef SNAPBOOT_YOGA_DVFS_PROBE
#define SNAPBOOT_YOGA_DVFS_PROBE 0
#endif
#if SNAPBOOT_YOGA_HW_PROBE || SNAPBOOT_YOGA_GPU_STAGE3 || SNAPBOOT_YOGA_GPU_ADOPT || SNAPBOOT_YOGA_DVFS_PROBE
#include "yoga-hw-probe.h"
#endif
#if SNAPBOOT_YOGA_GPU_STAGE3 || SNAPBOOT_YOGA_GPU_ADOPT
#include "yoga-gpu-stage3.h"
#endif
#if SNAPBOOT_YOGA_CPU_DVFS || SNAPBOOT_YOGA_DVFS_PROBE || SNAPBOOT_YOGA_THERMAL_PROFILE || SNAPBOOT_YOGA_DVFS_PROFILE
#include "yoga-cpu-dvfs.h"
#endif

#if SNAPBOOT_YOGA_THERMAL_PROFILE
static void capture_yoga_temperature(struct snap_usblog_thermal_sample *sample)
{
    uint64_t daif, vbar;
    __asm__ volatile("mrs %0, daif; mrs %1, vbar_el2" : "=r"(daif), "=r"(vbar));
    __asm__ volatile("msr vbar_el2, %0; isb; msr daifset, #11; msr daifclr, #4; isb"
                     :: "r"((uintptr_t)yhp_el2_vectors) : "memory");
    int32_t max_deci_c;
    uint32_t valid;
    const int result = ycd_read_max_temp_dc(&max_deci_c, &valid);
    __asm__ volatile("msr daifset, #15; msr vbar_el2, %0; isb; msr daif, %1"
                     :: "r"(vbar), "r"(daif) : "memory");
    if (!result) {
        sample->max_deci_c = max_deci_c;
        sample->valid_sensors = valid;
    }
}
#endif

#if SNAPBOOT_YOGA_DVFS_PROFILE
static void capture_yoga_dvfs_level(struct snap_usblog_dvfs_sample *sample)
{
    uint64_t daif, vbar;
    __asm__ volatile("mrs %0, daif; mrs %1, vbar_el2" : "=r"(daif), "=r"(vbar));
    __asm__ volatile("msr vbar_el2, %0; isb; msr daifset, #11; msr daifclr, #4; isb"
                     :: "r"((uintptr_t)yhp_el2_vectors) : "memory");
    sample->attempted = 1;
    sample->read_mask = ycd_read_fastchannel_levels(sample->level);
    __asm__ volatile("msr daifset, #15; msr vbar_el2, %0; isb; msr daif, %1"
                     :: "r"(vbar), "r"(daif) : "memory");
}
#endif

#if SNAPBOOT_YOGA_BOOT_PROFILE
static unsigned qualify_boot_amu(uint64_t timer_hz)
{
    uint64_t id, daif, vbar;
    __asm__ volatile("mrs %0, ID_AA64PFR0_EL1" : "=r"(id));
    if (!((id >> 44) & 15u) || timer_hz < 1000u) return 0;
    __asm__ volatile("mrs %0, daif; mrs %1, vbar_el2; msr daifset, #15" : "=r"(daif), "=r"(vbar) :: "memory");
    __asm__ volatile("msr vbar_el2, %0; isb" :: "r"((uintptr_t)yhp_el2_vectors) : "memory");
    unsigned available = 0;
    for (unsigned counter = 0; counter < 2; ++counter) {
        yhp_fault_flag = 0;
        uint64_t first = read_boot_amu(counter);
        if (yhp_fault_flag)
            continue;
        /* The fixed-rate reference may have the same value on adjacent MRS. */
        uint64_t start, now;
        __asm__ volatile("mrs %0, cntpct_el0" : "=r"(start));
        do {
            __asm__ volatile("mrs %0, cntpct_el0" : "=r"(now));
        } while (now - start < timer_hz / 1000u);
        uint64_t next = read_boot_amu(counter);
        if (!yhp_fault_flag && next > first)
            available |= 1u << counter;
    }
    __asm__ volatile("msr vbar_el2, %0; isb; msr daif, %1" :: "r"(vbar), "r"(daif) : "memory");
    return available;
}
#endif

#ifdef SNAPBOOT_LEAVE_VHE
/* Leaving VHE changes what an EL2 data access translates through: with E2H=1 it
 * uses the EL1&0 regime, with E2H=0 the EL2 regime. Doing it here, before the
 * monitor exists, keeps the monitor on the non-VHE path its prepare, ERET, trap
 * and restore code were written for -- the environment q1n1 provides.
 * Returns 1 if E2H was cleared, 0 if it was never set, -1 if it stuck. */
static int leave_vhe(uint64_t *before, uint64_t *after)
{
    uint64_t hcr;
    __asm__ volatile("mrs %0, hcr_el2" : "=r"(hcr));
#ifdef SNAPBOOT_FORCE_VHE
    const uint64_t e2h = 1ULL << 34;
    const uint64_t tge = 1ULL << 27;
    if (!(hcr & e2h)) {
        /* AAVMF maps this code at its physical address. Its non-VHE TCR_EL2
         * cannot translate instructions with E2H set. Keep the whole test
         * transition in registers and restore translation before using C. */
        const uint64_t normal = hcr & ~tge;
        uint64_t sctlr, daif, entry, result;
        __asm__ volatile("mrs %0, sctlr_el2" : "=r"(sctlr));
        __asm__ volatile(
            "mrs %[daif], daif\n"
            "msr daifset, #15\n"
            "dsb sy\n"
            "msr sctlr_el2, %[mmu_off]\n"
            "isb\n"
            "msr hcr_el2, %[forced]\n"
            "isb\n"
            "mrs %[entry], hcr_el2\n"
            "msr hcr_el2, %[normal]\n"
            "isb\n"
            "mrs %[result], hcr_el2\n"
            "msr sctlr_el2, %[sctlr]\n"
            "isb\n"
            "msr daif, %[daif]"
            : [daif] "=&r"(daif), [entry] "=&r"(entry), [result] "=&r"(result)
            : [mmu_off] "r"(sctlr & ~UINT64_C(1)), [sctlr] "r"(sctlr),
              [forced] "r"(normal | e2h), [normal] "r"(normal)
            : "memory");
        *before = entry;
        *after = result;
        return ((entry & (e2h | tge)) == e2h && !(result & (e2h | tge))) ? 1 : -1;
    }
#endif
    *before = hcr;
    if (!(hcr & (1ULL << 34))) {
        *after = hcr;
        return 0;
    }
    hcr &= ~((1ULL << 34) | (1ULL << 27));      /* E2H, TGE */
    __asm__ volatile("msr hcr_el2, %0\n isb" :: "r"(hcr) : "memory");
    __asm__ volatile("mrs %0, hcr_el2" : "=r"(hcr));
    *after = hcr;
    return (hcr & (1ULL << 34)) ? -1 : 1;
}

/* The cheapest proof that the new regime still maps us: write and read back a
 * word in this application's own stack, and that EL2's own translation is
 * still on and rooted. */
static int vhe_flip_selftest(uint64_t stack)
{
    volatile uint64_t *probe = (volatile uint64_t *)(stack + PAGE_BYTES);
    const uint64_t pattern = UINT64_C(0xa5a5a5a55a5a5a5a);
    uint64_t sctlr, tcr, ttbr0;
    *probe = pattern;
    if (*probe != pattern) return 0;
    __asm__ volatile("mrs %0, sctlr_el2" : "=r"(sctlr));
    __asm__ volatile("mrs %0, tcr_el2" : "=r"(tcr));
    __asm__ volatile("mrs %0, ttbr0_el2" : "=r"(ttbr0));
    return (sctlr & 1) && tcr && ttbr0;
}

/* After the flip the monitor's code, its work area, the report and the guest
 * image all have to resolve through EL2's own tables rather than the EL1&0
 * ones the previous stage was using. Ask the hardware which of them still do:
 * PAR_EL1 bit 0 set means the translation faulted. */
static uint64_t par_for(uint64_t address)
{
    uint64_t saved, par;
    __asm__ volatile("mrs %0, par_el1\n at s1e2r, %2\n isb\n mrs %1, par_el1\n msr par_el1, %0"
                     : "=&r"(saved), "=&r"(par) : "r"(address) : "memory");
    return par;
}
#endif /* SNAPBOOT_LEAVE_VHE */

#if SNAPBOOT_EL2_PT_MODE
#if SNAPBOOT_YOGA_SMP_CPUS > 6u
#define EL2_PT_PAGES   64u
#else
#define EL2_PT_PAGES   16u
#endif
#define EL2_PT_BYTES   (EL2_PT_PAGES * PAGE_BYTES)
#define EL2_PT_MAGIC   UINT64_C(0x315450324c454e53)
#define EL2_PT_OFF     0xff00u
#define EL2_PTE_RAM_2M UINT64_C(0x701)
#define EL2_PTE_DEV_2M ((UINT64_C(3) << 53) | UINT64_C(0x405))
#define EL2_PTE_RAM_4K UINT64_C(0x703)
#define EL2_PTE_DEV_4K ((UINT64_C(3) << 53) | UINT64_C(0x407))

struct el2_pt_pool {
    uint64_t base;
    uint32_t used;
    uint32_t cap;
};

static uint64_t el2_pt_alloc(struct el2_pt_pool *pool)
{
    if (pool->used >= pool->cap) return 0;
    uint64_t pa = pool->base + (uint64_t)pool->used * PAGE_BYTES;
    pool->used++;
    volatile uint64_t *p = (volatile uint64_t *)(uintptr_t)pa;
    for (unsigned i = 0; i < PAGE_BYTES / 8; ++i) p[i] = 0;
    return pa;
}

static uint64_t *el2_pt_l2(struct el2_pt_pool *pool, uint64_t *l1, uint64_t va)
{
    uint64_t i1 = (va >> 30) & 0x1ffu;
    if (!(l1[i1] & 1ull)) {
        uint64_t p2 = el2_pt_alloc(pool);
        if (!p2) return NULL;
        l1[i1] = p2 | 0x3ull;
    }
    return (uint64_t *)(uintptr_t)(l1[i1] & UINT64_C(0x0000fffffffff000));
}

static int el2_pt_map_ram_2m(struct el2_pt_pool *pool, uint64_t *l1,
                             uint64_t start, uint64_t end,
                             uint64_t *mapped_lo, uint64_t *mapped_hi)
{
    if (end <= start) return -1;
    uint64_t lo = start & ~UINT64_C(0x1fffff);
    uint64_t hi = (end + UINT64_C(0x1fffff)) & ~UINT64_C(0x1fffff);
    if (hi <= lo || hi > (UINT64_C(1) << 39)) return -1;
    if (mapped_lo) *mapped_lo = lo;
    if (mapped_hi) *mapped_hi = hi;
    for (uint64_t va = lo; va < hi; va += UINT64_C(0x200000)) {
        uint64_t *l2 = el2_pt_l2(pool, l1, va);
        if (!l2) return -1;
        uint64_t i2 = (va >> 21) & 0x1ffu;
        l2[i2] = va | EL2_PTE_RAM_2M;
    }
    return 0;
}

static int el2_pt_map_dev(struct el2_pt_pool *pool, uint64_t *l1,
                          uint64_t start, uint64_t end,
                          uint64_t *mapped_lo, uint64_t *mapped_hi, int *split_out)
{
    if (end <= start) return -1;
    uint64_t pg_lo = start & ~UINT64_C(0xfff);
    uint64_t pg_hi = (end + UINT64_C(0xfff)) & ~UINT64_C(0xfff);
    uint64_t blk_lo = pg_lo & ~UINT64_C(0x1fffff);
    uint64_t blk_hi = (pg_hi + UINT64_C(0x1fffff)) & ~UINT64_C(0x1fffff);
    if (blk_hi <= blk_lo || blk_hi > (UINT64_C(1) << 39)) return -1;
    int split = 0;
    if (mapped_lo) *mapped_lo = blk_lo;
    if (mapped_hi) *mapped_hi = blk_hi;
    for (uint64_t b = blk_lo; b < blk_hi; b += UINT64_C(0x200000)) {
        uint64_t *l2 = el2_pt_l2(pool, l1, b);
        if (!l2) return -1;
        uint64_t i2 = (b >> 21) & 0x1ffu;
        uint64_t ent = l2[i2];
        uint64_t b_end = b + UINT64_C(0x200000);
        int full_blk = (pg_lo <= b && pg_hi >= b_end);
        if ((ent & 3ull) == 3ull) {
            split = 1;
            uint64_t *l3 = (uint64_t *)(uintptr_t)(ent & UINT64_C(0x0000fffffffff000));
            for (unsigned i3 = 0; i3 < 512; ++i3) {
                uint64_t p = b + (uint64_t)i3 * PAGE_BYTES;
                if (p >= pg_lo && p < pg_hi) l3[i3] = p | EL2_PTE_DEV_4K;
            }
        } else if ((ent & 3ull) == 1ull && ((ent >> 2) & 7ull) == 1ull) {
            continue;
        } else if ((ent & 1ull) && !full_blk) {
            split = 1;
            uint64_t p3 = el2_pt_alloc(pool);
            if (!p3) return -1;
            uint64_t *l3 = (uint64_t *)(uintptr_t)p3;
            for (unsigned i3 = 0; i3 < 512; ++i3) {
                uint64_t p = b + (uint64_t)i3 * PAGE_BYTES;
                l3[i3] = (p >= pg_lo && p < pg_hi) ? (p | EL2_PTE_DEV_4K) : (p | EL2_PTE_RAM_4K);
            }
            l2[i2] = p3 | 0x3ull;
        } else {
            l2[i2] = b | EL2_PTE_DEV_2M;
        }
    }
    if (split_out) *split_out = split;
    return 0;
}

static void el2_pt_clean(uint64_t base, uint64_t bytes)
{
    uint64_t ctr;
    __asm__ volatile("mrs %0, ctr_el0" : "=r"(ctr));
    uint64_t dline = 4ull << ((ctr >> 16) & 0xf);
    for (uint64_t p = base & ~(dline - 1); p < base + bytes; p += dline)
        __asm__ volatile("dc cvac, %0" :: "r"(p) : "memory");
    __asm__ volatile("dsb sy\n isb" ::: "memory");
}

#if SNAPBOOT_EL2_PT_MODE == 2 || SNAPBOOT_EL2_PT_MODE == 3
static __attribute__((noinline)) void el2_switch_regime(
    uint64_t hcr, uint64_t mair, uint64_t tcr, uint64_t ttbr0, uint64_t sctlr)
{
    register uint64_t r_hcr __asm__("x0") = hcr;
    register uint64_t r_mair __asm__("x1") = mair;
    register uint64_t r_tcr __asm__("x2") = tcr;
    register uint64_t r_ttbr0 __asm__("x3") = ttbr0;
    register uint64_t r_sctlr __asm__("x4") = sctlr;
    __asm__ volatile(
        "mrs x9, daif\n"
        "msr daifset, #15\n"
        "dsb sy\n"
        "isb\n"
        "mrs x10, sctlr_el2\n"
        "bic x10, x10, #1\n"
        "msr sctlr_el2, x10\n"
        "isb\n"
        "msr hcr_el2, %[hcr]\n"
        "isb\n"
        "msr mair_el2, %[mair]\n"
        "msr tcr_el2, %[tcr]\n"
        "msr ttbr0_el2, %[ttbr0]\n"
        "isb\n"
        "tlbi alle2\n"
        "tlbi alle1\n"
        "dsb sy\n"
        "isb\n"
        "msr sctlr_el2, %[sctlr]\n"
        "isb\n"
        "msr daif, x9\n"
        :
        : [hcr] "r"(r_hcr), [mair] "r"(r_mair), [tcr] "r"(r_tcr),
          [ttbr0] "r"(r_ttbr0), [sctlr] "r"(r_sctlr)
        : "x9", "x10", "memory");
}
#endif

static void say_pt_range(struct efi_system_table *st, const char16 *name,
                         uint64_t lo, uint64_t hi, const char16 *attrs)
{
    const char16 digits[] = L"0123456789ABCDEF";
    char16 buf[44];
    say(st, L"PT ");
    say(st, name);
    say(st, L" ");
    for (unsigned k = 0; k < 2; ++k) {
        uint64_t v = k ? hi : lo;
        buf[0] = L'0'; buf[1] = L'x';
        for (unsigned i = 0; i < 16; ++i) {
            buf[17 - i] = digits[v & 15];
            v >>= 4;
        }
        buf[18] = k ? L' ' : L'-';
        buf[19] = 0;
        say(st, buf);
    }
    say(st, attrs);
    say(st, L"\r\n");
}

static void say_guest_console(struct efi_system_table *st, const uint64_t *report)
{
    const uint64_t *out = report + 2;
    const uint64_t *regs = out + 3208;
    hex_field(st, L"REPORT TRAPS ", out[2]);
    hex_field(st, L"REPORT CALLS ", (uint32_t)out[7]);
    hex_field(st, L"REPORT FAULT ESR ", out[6]);
    hex_field(st, L"REPORT LAST PC ", regs[70]);
    hex_field(st, L"REPORT LAST ESR ", regs[71]);
    hex_field(st, L"REPORT LAST FAR ", regs[72]);
    const uint8_t *console = (const uint8_t *)report + REPORT_CONSOLE_OFFSET;
    uint32_t len = report_console_size(report);
    hex_field(st, L"GUEST CONSOLE BYTES ", len);
    char16 line[128];
    unsigned pos = 0;
    for (uint32_t i = 0; i < len; ++i) {
        uint8_t ch = console[i];
        if (ch == '\n') {
            line[pos++] = L'\r';
            line[pos++] = L'\n';
        } else if (ch >= 0x20 && ch < 0x7f) {
            line[pos++] = (char16)ch;
        } else if (ch == '\t') {
            line[pos++] = L' ';
        }
        if (pos >= 124) {
            line[pos] = 0;
            say(st, line);
            pos = 0;
        }
    }
    if (pos) {
        line[pos] = 0;
        say(st, line);
    }
    say(st, L"\r\n");
}
#endif /* SNAPBOOT_EL2_PT_MODE */

/* Instructions this application wrote are data until the caches are told
 * otherwise. q1n1's proxy path does the same before every uploaded blob. */
static void flush_code(uint64_t address, uint64_t bytes)
{
    uint64_t ctr;
    __asm__ volatile("mrs %0, ctr_el0" : "=r"(ctr));
    const uint64_t dline = 4ull << ((ctr >> 16) & 0xf);
    const uint64_t iline = 4ull << (ctr & 0xf);
    for (uint64_t at = address & ~(dline - 1); at < address + bytes; at += dline)
        __asm__ volatile("dc cvac, %0" :: "r"(at) : "memory");
    __asm__ volatile("dsb ish" ::: "memory");
    for (uint64_t at = address & ~(iline - 1); at < address + bytes; at += iline)
        __asm__ volatile("ic ivau, %0" :: "r"(at) : "memory");
    __asm__ volatile("dsb ish\n isb" ::: "memory");
}

efi_status efi_main(efi_handle handle, struct efi_system_table *st)
{
#if SNAPBOOT_YOGA_BOOT_PROFILE
    const uint64_t uefi_started = uefi_ticks();
    boot_profile.timing.magic = SNAP_USBLOG_BOOT_TIMING_MAGIC;
#if SNAPBOOT_YOGA_SPARSE_IMAGE_SYNC
    boot_profile.timing.flags = 1;
#endif
    __asm__ volatile("mrs %0, cntfrq_el0" : "=r"(boot_profile.timing.uefi_timer_hz));
#endif
    const uint64_t runtime_mask = runtime_services_mask(st);
    if (st->runtime_services) {
        runtime_reset = *(void (**)(uint32_t, efi_status, uint64_t, void *))((uint8_t *)st->runtime_services + 0x68);
        runtime_set_variable = *(efi_status (**)(const char16 *, const efi_guid *, uint32_t,
                                                 uint64_t, const void *))
                               ((uint8_t *)st->runtime_services + 0x58);
        runtime_get_variable = *(efi_status (**)(const char16 *, const efi_guid *, uint32_t *,
                                                 uint64_t *, void *))
                               ((uint8_t *)st->runtime_services + 0x48);
    }
    say(st, L"SNAPBOOT BOOT BEGIN\r\n");
    hex_field(st, L"ENTRY EL ", current_el());
    hex_field(st, L"RESERVATION BASE ", pins.base);
    hex_field(st, L"RESERVATION BYTES ", pins.reserve_bytes);

    struct efi_file *root = NULL;
    uint64_t loader_base = 0, loader_bytes = 0;
    efi_status status = open_boot_volume(st->boot, handle, &root, &loader_base, &loader_bytes);
    if (status) {
        say(st, L"BOOT VOLUME OPEN FAILED\r\n");
        return status;
    }

    uint64_t monitor_base = 0;
    uint64_t monitor_pages = (pins.monitor_bytes + PAGE_BYTES - 1) / PAGE_BYTES;
    /* The monitor is executed from this allocation after EBS. */
    status = st->boot->allocate_pages(EFI_ALLOCATE_ANY, 1 /* EfiLoaderCode */, monitor_pages, &monitor_base);
    if (status) {
        say(st, L"MONITOR ALLOCATION FAILED\r\n");
        root->close(root);
        return status;
    }
    status = load_monitor(root, monitor_base);
    if (status) {
        say(st, L"MONITOR FILE VERIFICATION FAILED\r\n");
        root->close(root);
        return status;
    }
    hex_field(st, L"MONITOR AT ", monitor_base);
    say(st, L"MONITOR FILE SHA256 PASS\r\n");
    flush_code(monitor_base, pins.monitor_bytes);

    struct snapboot_header header;
#if SNAPBOOT_YOGA_BOOT_PROFILE
    /* The monitor uses the same file helpers. Only retain guest image I/O. */
    boot_profile.image_io = (struct snap_usblog_image_io) {
        .magic = SNAP_USBLOG_IMAGE_IO_MAGIC,
        .flags = SNAPBOOT_SKIP_GUEST_SHA ? 0 : SNAP_USBLOG_IMAGE_IO_SHA,
    };
    const uint64_t guest_load_started = uefi_ticks();
#endif
    status = load_guest(st, root, &header);
    root->close(root);
    if (status) return status;
#if SNAPBOOT_YOGA_BOOT_PROFILE
    boot_profile.timing.guest_load_ticks = uefi_ticks() - guest_load_started;
#endif
#if SNAPBOOT_YOGA_PMU_RTC
    uint64_t pmu_epoch_us = 0;
    const char *pmu_rtc = enable_yoga_pmu_rtc(&header, st, &pmu_epoch_us);
#endif
#if SNAPBOOT_YOGA_PROGRESS_DIAG
    uint8_t *boot_args = yoga_boot_args(&header);
    uint64_t boot_video_base = boot_args ? acpi_u64(boot_args + 0x28) : 0;
    uint64_t boot_video_width = boot_args ? acpi_u64(boot_args + 0x40) : 0;
    uint64_t boot_video_height = boot_args ? acpi_u64(boot_args + 0x48) : 0;
    struct iboot_timing iboot_timing[4] = {0};
    const enum iboot_timing_status iboot_status =
        capture_iboot_timing(&header, boot_args, iboot_timing);
#if SNAPBOOT_YOGA_NO_PROGRESS
    static const char no_progress_flag[] = "-noprogress";
    const char *no_progress_status = set_boot_arg(boot_args, no_progress_flag, sizeof(no_progress_flag));
#endif
#if SNAPBOOT_YOGA_RESUME_GUI_PROBE
    static const char gui_probe_flag[] = "snapdiag=191";
    const char *gui_probe_status = set_boot_arg(boot_args, gui_probe_flag, sizeof(gui_probe_flag));
#endif
#if SNAPBOOT_YOGA_SINGLE_USER_PROBE
    if (!arm_yoga_single_user(&header, boot_args)) {
        say(st, L"YOGA SINGLE USER PROBE HANDOFF INVALID\r\n");
        return EFI_COMPROMISED_DATA;
    }
#if SNAPBOOT_YOGA_METAL_INSTALL
    if (!init_yoga_metal_stage(&header)) {
        say(st, L"YOGA METAL STAGING HANDOFF INVALID\r\n");
        return EFI_COMPROMISED_DATA;
    }
#if SNAPBOOT_YOGA_METAL_UPGRADE
    if (!init_yoga_metal_trust(&header)) {
        say(st, L"YOGA METAL TRUST INPUT MISMATCH\r\n");
        return EFI_COMPROMISED_DATA;
    }
    say(st, L"YOGA METAL TRUST UPDATED\r\n");
#endif
#endif
#endif
#if SNAPBOOT_YOGA_DEFER_MINIMAL
    uint32_t defer_old_bytes = 0, defer_new_bytes = 0;
    const char *defer_status =
        defer_yoga_minimal_subtrees(&header, boot_args, &defer_old_bytes, &defer_new_bytes);
#endif
#endif
#if !SNAPBOOT_YOGA_SPARSE_IMAGE_SYNC
    sync_guest_image(pins.base, pins.guest_end - pins.base);
#endif
    const volatile uint32_t *entry_code_address = (const volatile uint32_t *)(uintptr_t)pins.entry_pa;
    uint32_t entry_code[4];
    for (unsigned i = 0; i < 4; ++i) entry_code[i] = entry_code_address[i];

    uint64_t stack = 0;
    status = st->boot->allocate_pages(EFI_ALLOCATE_ANY, EFI_LOADER_DATA, STACK_BYTES / PAGE_BYTES, &stack);
    if (status) {
        say(st, L"STACK ALLOCATION FAILED\r\n");
        return status;
    }
#if SNAPBOOT_YOGA_USB_LOG
    uint64_t usb_log_dma = 0;
    if (st->boot->allocate_pages(EFI_ALLOCATE_ANY, EFI_LOADER_DATA,
                                 SNAP_USBLOG_DMA_BYTES / PAGE_BYTES, &usb_log_dma)) {
        usb_log_dma = 0;
        say(st, L"USBLOG DMA ALLOC FAILED\r\n");
    }
#endif
#if SNAPBOOT_YOGA_USB_CONSOLE
    if (current_el() == 1) {
        uint64_t dma = 0xffffffffull;
        if (!st->boot->allocate_pages(1u /* AllocateMaxAddress */, EFI_LOADER_DATA,
                                      QDWC3_ARENA_SIZE / PAGE_BYTES, &dma))
            yoga_cdc_dma = dma;
    }
#endif
#if SNAPBOOT_YOGA_GPU_STAGE3 || SNAPBOOT_YOGA_GPU_ADOPT
    uint64_t gpu_arena_pa = 0;
    {
        uint64_t raw_arena = 0xFFFFFFFFULL;
        if (st->boot->allocate_pages(1u /* AllocateMaxAddress */, EFI_LOADER_DATA,
                                     (34u << 20) / PAGE_BYTES, &raw_arena) == 0) {
            gpu_arena_pa = (raw_arena + (2ULL << 20) - 1ULL) & ~((2ULL << 20) - 1ULL);
        } else {
            say(st, L"GPU ARENA ALLOC FAILED\r\n");
        }
    }
#endif

    uint64_t fb_base = 0, fb_bytes = 0;
    uint32_t fb_format = 0, fb_width = 0, fb_height = 0, fb_stride = 0;
    find_framebuffer(st, &fb_base, &fb_bytes, &fb_format, &fb_width, &fb_height, &fb_stride);
    if (fb_base && !fbcon_init(st)) fb_base = 0;
    if (fb_base) {
        say(st, L"FRAMEBUFFER CAPTURED\r\n");
        hex_field(st, L"FRAMEBUFFER PA ", fb_base);
        hex_field(st, L"FRAMEBUFFER BYTES ", fb_bytes);
#if SNAPBOOT_YOGA_PROGRESS_DIAG && SNAPBOOT_YOGA_PANEL_CONSOLE
        if (enable_yoga_panel_console(&header, boot_args, fb_base, fb_bytes,
                                      fb_format, fb_width, fb_height, fb_stride)) {
#if SNAPBOOT_YOGA_BOOT_PROFILE
            boot_profile.panel_handoff = 1;
#endif
            flush_code((uint64_t)(uintptr_t)boot_args, 0x480);
            flush_code(header.params, 34 * sizeof(uint64_t));
            boot_video_base = acpi_u64(boot_args + 0x28);
            boot_video_width = acpi_u64(boot_args + 0x40);
            boot_video_height = acpi_u64(boot_args + 0x48);
            say(st, L"YOGA PANEL CONSOLE HANDOFF OK\r\n");
        } else {
            say(st, L"YOGA PANEL CONSOLE HANDOFF SKIPPED\r\n");
        }
#endif
    } else {
        say(st, L"NO USABLE FRAMEBUFFER\r\n");
    }
    /* Firmware may stop this watchdog at EBS; it is not a guaranteed recovery
     * mechanism for a monitor that hangs after that point. */
    status = st->boot->set_watchdog(WATCHDOG_SECONDS, 0, 0, NULL);
    if (status) {
        hex_field(st, L"WATCHDOG ARM FAILED ", status);
        return status;
    }
    hex_field(st, L"MONITOR ENTRY ", monitor_base);
    hex_field(st, L"WATCHDOG SECONDS ", WATCHDOG_SECONDS);
    uint64_t rsdp = find_rsdp(st);
    hex_field(st, L"ACPI RSDP ", rsdp);
#if SNAPBOOT_YOGA_FW_PREFLIGHT
    if (current_el() == 1) {
        status = yoga_firmware_preflight(st->boot);
        if (status) {
            hex_field(st, L"YOGA RAM PROBE RELEASE FAILED ", status);
            return status;
        }
    }
#endif
#if SNAPBOOT_YOGA_BOOT_PROFILE
    boot_profile.timing.uefi_preflight_ticks = uefi_ticks() - uefi_started;
#endif

    if (current_el() == 1) {
        say(st, L"EXITING BOOT SERVICES\r\n");
        uint64_t ebs_phase = 0;
        status = leave_boot_services(st->boot, handle, &ebs_phase);
        if (status) {
            hex_field(st, L"EXITBOOTSERVICES FAILED ", status);
            hex_field(st, L"FAILURE PHASE ", ebs_phase);
            return status;
        }
        console_gone = 1;
        if (current_el() != 2) {
            stage(fb_base, fb_bytes, fb_format, 0x00ff0000, 1);
            result_reset();
        }
    }

    /* Firmware's interrupt handler is no longer usable after EBS. */
    if (console_gone) __asm__ volatile("msr daifset, #15; isb" ::: "memory");
    /* First call is deliberately rejected before any guest entry. A return
     * with status 1 proves the standalone monitor entry and return path. */
    stage(fb_base, fb_bytes, fb_format, 0x000000ff, 2);
    /* The monitor is not entered from another monitor here: TPIDR_EL2 holds
     * whatever the previous stage left, and its first console call dereferences
     * it as a vCPU. Zero is the state the probe itself treats as "no panel
     * yet", and it publishes its own vCPU later in setup. */
    __asm__ volatile("msr tpidr_el2, xzr\n isb" ::: "memory");
    uint64_t *report = (uint64_t *)(uintptr_t)header.report;
    trace_report = report;
    trace_ring = (volatile uint64_t *)(uintptr_t)(header.report + 0xfd00);
    for (unsigned i = 0; i < 28; i++) trace_ring[i] = 0;
    trace_ring[0] = UINT64_C(0x31474f4c41474f59);
    trace_ring[1] = ~UINT64_C(0x31474f4c41474f59);
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(trace_ring[3]));
    trace_clean(trace_ring, 28);
    monitor_trace(1); /* full diagnostic is about to start */
    uint64_t probe = enter_monitor(monitor_base, stack + STACK_BYTES, header.report,
                                   0, 0, header.params, 0);
    if (probe != 1 || report[0] != 1 || report[1] != 0) {
        stage(fb_base, fb_bytes, fb_format, 0x00ff0000, 3);
        fbcon_field("RETURN VALUE ", probe);
        fbcon_field("REPORT STATUS ", report[0]);
        fbcon_field("GUEST ENTERED ", report[1]);
        if (!console_gone) say(st, L"MONITOR ENTRY PROBE FAILED\r\n");
        if (console_gone) result_reset();
        return EFI_DEVICE_ERROR;
    }
    if (!console_gone) say(st, L"MONITOR ENTRY PROBE PASS\r\n");
    /* Yellow marks the full monitor call. If it hangs, this remains visible. */
    stage(fb_base, fb_bytes, fb_format, 0x00ffff00, 4);
    volatile uint64_t *watchdog_seconds =
        (volatile uint64_t *)(uintptr_t)(header.params + 192);
    *watchdog_seconds = (SNAPBOOT_EL2_PT_MODE >= 1 && SNAPBOOT_EL2_PT_MODE <= 3) ? 60 : 15;
#if SNAPBOOT_YOGA_BOOT_TRIAL
    if (console_gone && SNAPBOOT_EL2_PT_MODE == 4)
        *watchdog_seconds = SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS;
#endif
    __asm__ volatile("dsb sy" ::: "memory");
    fbcon_at(5, 0);
    fbcon_puts("MONITOR WATCHDOG SEC ");
    fbcon_dec(*watchdog_seconds);
    fbcon_puts("\n");
    /* QEMU lacks this Qualcomm device. Only touch it on the EBS path. */
    int watchdog_ok = !console_gone || apss_arm();
    monitor_trace(console_gone ? (watchdog_ok ? 2 : 3) : 4);
    if (console_gone && !watchdog_ok) {
        fbcon_at(9, 0);
        fbcon_puts("VHE DIAGNOSTIC STOPPED - WATCHDOG NOT CONFIRMED\n");
        result_reset();
    }
    struct vhe_map_check map = {0};
    check_vhe_map(&map, monitor_base, header.params, header.report);
    show_vhe_map(&map, 21);
    fbcon_at(15, 0);
    fbcon_puts("GOP ");
    fbcon_dec(fb_width);
    fbcon_puts("x");
    fbcon_dec(fb_height);
    fbcon_puts(" stride ");
    fbcon_dec(fb_stride);
    fbcon_puts(" sz ");
    fbcon_dec(fb_bytes);
    fbcon_puts("\n");
    uint64_t gicd = 0, gicr = 0;
    uint32_t spi_disabled = 0, spi_total = 0;
    int gicc_idx = -1;
    struct gic_diag gic_diag = {0};
    int gic_rc = init_gic_ppi26_only(rsdp, &gicd, &gicr, &spi_disabled, &spi_total, &gicc_idx, &gic_diag);
    fbcon_at(16, 0);
    if (gic_rc == 0) {
        fbcon_puts("GIC SPI DISABLED ");
        fbcon_dec(spi_disabled);
        fbcon_puts("/");
        fbcon_dec(spi_total);
        fbcon_puts("\n");
        fbcon_puts("GIC PPI26 ONLY\n");
        fbcon_field("GICD ", gicd);
        fbcon_field("GICR ", gicr);
    } else {
        fbcon_puts("GIC INIT FAILED -");
        fbcon_dec((uint64_t)(-(int64_t)gic_rc));
        fbcon_puts("\n");
        fbcon_field("GIC RSDP ", rsdp);
        fbcon_field("GICD ", gicd);
        fbcon_field("GICR ", gicr);
    }
    uint64_t gic_mpidr = 0;
    __asm__ volatile("mrs %0, mpidr_el1" : "=r"(gic_mpidr));
    fbcon_at(16, 40);
    fbcon_puts("GIC MPIDR ");
    fbcon_hex(gic_mpidr);
    fbcon_at(17, 40);
    fbcon_puts("GIC GICR ");
    fbcon_hex(gicr);
    if (gicc_idx >= 0) {
        fbcon_puts(" GICC ");
        fbcon_dec((uint64_t)gicc_idx);
    }
    if (gicr) {
        uint32_t gic_waker = mmio_rd32(gicr + 0x0014);
        uint32_t gic_ppi_en = mmio_rd32(gicr + 0x10000ull + 0x0100);
        fbcon_at(18, 40);
        fbcon_puts("GIC WAKER ");
        fbcon_hex32(gic_waker);
        fbcon_puts(" CTLR ");
        fbcon_hexmin(gic_diag.ctlr);
        fbcon_puts(" SRE ");
        fbcon_hexmin(gic_diag.icc_sre);
        fbcon_at(19, 40);
        fbcon_puts("GIC PPI26 EN ");
        fbcon_hex32(gic_ppi_en);
        fbcon_puts(" PRIO ");
        fbcon_hex32(gic_diag.iprio6);
        fbcon_at(20, 40);
        fbcon_puts("CNTHP GSIV ");
        fbcon_dec(gic_diag.gtdt_el2_gsiv);
        fbcon_puts(" FLG ");
        fbcon_hexmin(gic_diag.gtdt_el2_flags);
        fbcon_puts(" IST ");
        fbcon_dec(gic_diag.cnthp_istatus);
        fbcon_puts(" ISP ");
        fbcon_dec((gic_diag.ispend_test >> 26) & 1u);
        fbcon_puts(" HP1 ");
        fbcon_hexmin(gic_diag.hppir1);
        fbcon_puts(" GRP ");
        fbcon_dec((gic_diag.igroup0 >> 26) & 1u);
        fbcon_puts(" ACT ");
        fbcon_hexmin(gic_diag.isact_pre);
    }
#if SNAPBOOT_YOGA_SMP_PROBE
    run_yoga_smp_probe(rsdp, gicd, gicr, fb_base, fb_bytes, fb_format);
#endif
#ifdef SNAPBOOT_LEAVE_VHE
    /* Leave VHE before the monitor starts. Everything past this point in the
     * monitor -- prepare's tail, the ERET path, the trap handlers and the host
     * restore -- assumes the non-VHE EL2 that q1n1 provides. */
    uint64_t hcr_before = 0, hcr_after = 0;
    int flip = leave_vhe(&hcr_before, &hcr_after);
    int flip_ok = flip >= 0 && vhe_flip_selftest(stack);
    fbcon_at(10, 0);
    fbcon_field("HCR BEFORE ", hcr_before);
    fbcon_field("HCR AFTER  ", hcr_after);
    fbcon_at(12, 0);
    fbcon_puts(flip_ok ? "VHE FLIP PASS - ENTERING MONITOR\n" : "VHE FLIP FAILED - NOT ENTERING MONITOR\n");
    if (!console_gone) {
        hex_field(st, L"HCR BEFORE ", hcr_before);
        hex_field(st, L"HCR AFTER  ", hcr_after);
        say(st, flip_ok ? L"VHE FLIP PASS\r\n" : L"VHE FLIP FAIL\r\n");
    }
    if (!flip_ok) result_reset();
    /* The monitor's code, its work area, the report and the guest image all have
     * to resolve through EL2's own tables now. Ask before jumping into them. */
    uint64_t par_mon = par_for(monitor_base);
    uint64_t par_rep = par_for(header.report);
    uint64_t par_wrk = par_for(header.work);
    uint64_t par_gst = par_for(pins.base);
    fbcon_field("PAR MONITOR ", par_mon);
    fbcon_field("PAR REPORT  ", par_rep);
    fbcon_field("PAR WORK    ", par_wrk);
    fbcon_field("PAR GUEST   ", par_gst);
    int mapped = !(par_mon & 1) && !(par_rep & 1) && !(par_wrk & 1) && !(par_gst & 1);
    fbcon_at(20, 0);
    fbcon_puts(mapped ? "EL2 MAP COVERS MONITOR AND GUEST - ENTERING\n"
                      : "EL2 MAP MISSING - NOT ENTERING MONITOR\n");
    if (!console_gone) say(st, mapped ? L"EL2 MAP OK\r\n" : L"EL2 MAP MISSING\r\n");
    if (!mapped) result_reset();
#endif /* SNAPBOOT_LEAVE_VHE */
    volatile uint64_t *trace = (volatile uint64_t *)(uintptr_t)(header.report + 0xffe0);    trace[0] = 0; trace[1] = 0;
    volatile uint64_t *eret_snapshot = (volatile uint64_t *)(uintptr_t)(header.report + 0xfe00);
    for (unsigned i = 0; i < 7; ++i) eret_snapshot[i] = 0;
    trace[2] = UINT64_C(0x3145434152544759);
    trace[3] = (uint64_t)(uintptr_t)monitor_trace;
    uint64_t work_bytes_pass = header.work_bytes;
#if SNAPBOOT_EL2_PT_MODE
#if SNAPBOOT_EL2_PT_MODE == 2 || SNAPBOOT_EL2_PT_MODE == 3
    uint64_t orig_tcr = 0, orig_ttbr0 = 0, orig_mair = 0, orig_sctlr = 0, orig_hcr = 0, orig_cptr = 0;
#endif
    uint64_t pre_enter_hcr = 0, post_exit_hcr = 0;
    uint64_t cur_sp = 0, mmfr0 = 0;
    __asm__ volatile("mov %0, sp" : "=r"(cur_sp));
    __asm__ volatile("mrs %0, id_aa64mmfr0_el1" : "=r"(mmfr0));
    if (header.work_bytes <= EL2_PT_BYTES) {
        fbcon_at(46, 0); fbcon_puts("EL2 PT WORK TOO SMALL\n");
        if (!console_gone) say(st, L"EL2 PT WORK TOO SMALL\r\n");
        if (console_gone) result_reset();
        return EFI_DEVICE_ERROR;
    }
    work_bytes_pass = header.work_bytes - EL2_PT_BYTES;
    struct el2_pt_pool pt_pool = {
        .base = header.work + header.work_bytes - EL2_PT_BYTES,
        .used = 0,
        .cap = EL2_PT_PAGES,
    };
    uint64_t l0_pa = el2_pt_alloc(&pt_pool);
    uint64_t l1_pa = l0_pa ? el2_pt_alloc(&pt_pool) : 0;
    if (!l0_pa || !l1_pa) {
        fbcon_at(46, 0); fbcon_puts("EL2 PT L0/L1 ALLOC FAILED\n");
        if (!console_gone) say(st, L"EL2 PT L0/L1 ALLOC FAILED\r\n");
        if (console_gone) result_reset();
        return EFI_DEVICE_ERROR;
    }
    ((uint64_t *)(uintptr_t)l0_pa)[0] = l1_pa | 0x3ull;
    uint64_t *l1 = (uint64_t *)(uintptr_t)l1_pa;
    uint64_t m_lo, m_hi, l_lo, l_hi, s_lo, s_hi, sp_lo, sp_hi, b_lo, b_hi;
    uint64_t gd_lo = 0, gd_hi = 0, gr_lo = 0, gr_hi = 0, fb_lo = 0, fb_hi = 0;
    int gd_split = 0, gr_split = 0, fb_split = 0;
    uint64_t sp_start = cur_sp >= 0x10000ull ? cur_sp - 0x10000ull : 0;
    if (el2_pt_map_ram_2m(&pt_pool, l1, monitor_base, monitor_base + pins.monitor_bytes, &m_lo, &m_hi) ||
        el2_pt_map_ram_2m(&pt_pool, l1, loader_base, loader_base + loader_bytes, &l_lo, &l_hi) ||
        el2_pt_map_ram_2m(&pt_pool, l1, stack, stack + STACK_BYTES, &s_lo, &s_hi) ||
        el2_pt_map_ram_2m(&pt_pool, l1, sp_start, cur_sp + 0x10000ull, &sp_lo, &sp_hi) ||
        el2_pt_map_ram_2m(&pt_pool, l1, pins.base, pins.base + pins.reserve_bytes, &b_lo, &b_hi)) {
        fbcon_at(46, 0); fbcon_puts("EL2 PT RAM MAP FAILED\n");
        if (!console_gone) say(st, L"EL2 PT RAM MAP FAILED\r\n");
        if (console_gone) result_reset();
        return EFI_DEVICE_ERROR;
    }
    if (!gicd || !gicr) {
        fbcon_at(46, 0); fbcon_puts("EL2 PT MISSING GICD OR GICR\n");
        if (!console_gone) say(st, L"EL2 PT MISSING GICD OR GICR\r\n");
        if (console_gone) result_reset();
        return EFI_DEVICE_ERROR;
    }
    if (el2_pt_map_dev(&pt_pool, l1, gicd, gicd + 0x10000ull, &gd_lo, &gd_hi, &gd_split)) {
        fbcon_at(46, 0); fbcon_puts("EL2 PT GICD MAP FAILED\n");
        if (!console_gone) say(st, L"EL2 PT GICD MAP FAILED\r\n");
        if (console_gone) result_reset();
        return EFI_DEVICE_ERROR;
    }
    uint64_t gicr_span = (mmio_rd64(gicr + 0x0008) & (1u << 1)) ? 0x40000ull : 0x20000ull;
    if (el2_pt_map_dev(&pt_pool, l1, gicr, gicr + gicr_span, &gr_lo, &gr_hi, &gr_split)) {
        fbcon_at(46, 0); fbcon_puts("EL2 PT GICR MAP FAILED\n");
        if (!console_gone) say(st, L"EL2 PT GICR MAP FAILED\r\n");
        if (console_gone) result_reset();
        return EFI_DEVICE_ERROR;
    }
    uint64_t fb_map_lo = fb_base & ~UINT64_C(0x3fff);
    uint64_t fb_map_hi = (fb_base + fb_bytes + UINT64_C(0x3fff)) & ~UINT64_C(0x3fff);
    if (fb_base && fb_bytes && el2_pt_map_dev(&pt_pool, l1, fb_map_lo, fb_map_hi, &fb_lo, &fb_hi, &fb_split)) {
        fbcon_at(46, 0); fbcon_puts("EL2 PT FB MAP FAILED\n");
        if (!console_gone) say(st, L"EL2 PT FB MAP FAILED\r\n");
        if (console_gone) result_reset();
        return EFI_DEVICE_ERROR;
    }
    int apss_wdt_el2_mapped = 0;
    if (console_gone && watchdog_ok) {
        uint64_t wdt_lo = 0, wdt_hi = 0;
        int wdt_split = 0;
        if (!el2_pt_map_dev(&pt_pool, l1, UINT64_C(0x17410000), UINT64_C(0x17411000),
                            &wdt_lo, &wdt_hi, &wdt_split)) {
            apss_wdt_el2_mapped = 1;
        }
    }
    if (console_gone) {
        static const uint64_t xhci_bases[3] = {
            UINT64_C(0x0A000000), UINT64_C(0x0A600000), UINT64_C(0x0A800000)
        };
        for (unsigned xi = 0; xi < 3u; ++xi) {
            uint64_t x_lo = 0, x_hi = 0;
            int x_split = 0;
            (void)el2_pt_map_dev(&pt_pool, l1, xhci_bases[xi],
                                 xhci_bases[xi] + UINT64_C(0x100000),
                                 &x_lo, &x_hi, &x_split);
        }
    }
#if SNAPBOOT_YOGA_GPU_ADOPT
    if (gpu_arena_pa) {
        uint64_t ga_lo = 0, ga_hi = 0, gp_lo = 0, gp_hi = 0, i2c_lo = 0, i2c_hi = 0;
        int gp_split = 0, i2c_split = 0;
        if (el2_pt_map_ram_2m(&pt_pool, l1, gpu_arena_pa, gpu_arena_pa + (32ULL << 20), &ga_lo, &ga_hi) ||
            el2_pt_map_dev(&pt_pool, l1, UINT64_C(0x03D00000), UINT64_C(0x03E00000), &gp_lo, &gp_hi, &gp_split) ||
            el2_pt_map_dev(&pt_pool, l1, UINT64_C(0x00B80000), UINT64_C(0x00B84000), &i2c_lo, &i2c_hi, &i2c_split)) {
            fbcon_at(46, 0); fbcon_puts("EL2 PT GPU/I2C MAP FAILED\n");
            if (!console_gone) say(st, L"EL2 PT GPU/I2C MAP FAILED\r\n");
            if (console_gone) result_reset();
            return EFI_DEVICE_ERROR;
        }
    }
#endif
    uint64_t host_cpus_pa = 0;
#if SNAPBOOT_YOGA_SMP
    struct yoga_secondary_config {
        uint64_t magic, size, boot_affinity, mask;
        uint64_t regime[4];
        uint64_t affinity[SNAPBOOT_YOGA_SMP_CPUS], redistributor[SNAPBOOT_YOGA_SMP_CPUS];
    };
    _Static_assert(sizeof(struct yoga_secondary_config) == (8u + 2u * SNAPBOOT_YOGA_SMP_CPUS) * 8u, "SNAPSMP1 ABI");
    static struct yoga_secondary_config __attribute__((aligned(64))) yoga_smp_cfg;
    for (unsigned i = 0; i < sizeof(yoga_smp_cfg) / 8u; ++i)
        ((uint64_t *)&yoga_smp_cfg)[i] = 0;
    if (console_gone && rsdp) {
        uint64_t boot_mpidr = 0;
        __asm__ volatile("mrs %0, mpidr_el1" : "=r"(boot_mpidr));
        uint64_t boot_aff = boot_mpidr & UINT64_C(0xff00ffffff);
        trace_boot_affinity = boot_aff;
        trace_boot_affinity_set = 1;
        const uint8_t *madt = acpi_find_table(rsdp, "APIC");
        if (madt) {
            uint32_t msize = acpi_u32(madt + 4);
            unsigned slot = 1;
            if (msize >= 44u && msize <= (1u << 20)) {
                for (uint32_t off = 44u; off + 2u <= msize && slot < SNAPBOOT_YOGA_SMP_CPUS;) {
                    const uint8_t *e = madt + off;
                    uint8_t kind = e[0], len = e[1];
                    if (len < 2u || off + len > msize) break;
                    if (kind == 0x0bu && len >= 76u) {
                        uint64_t aff = acpi_u64(e + 68) & UINT64_C(0xff00ffffff);
                        uint64_t rbase = acpi_u64(e + 60);
                        uint32_t flags = acpi_u32(e + 12);
                        if ((flags & 1u) && aff != boot_aff &&
                            rbase >= UINT64_C(0x17080000) && rbase < UINT64_C(0x17500000) &&
                            ((rbase - UINT64_C(0x17080000)) % UINT64_C(0x40000)) == 0) {
                            uint64_t sr_lo = 0, sr_hi = 0;
                            int sr_split = 0;
                            if (!el2_pt_map_dev(&pt_pool, l1, rbase, rbase + UINT64_C(0x40000),
                                                &sr_lo, &sr_hi, &sr_split)) {
                                uint64_t sg = rbase + UINT64_C(0x10000);
                                mmio_wr32(sg + 0x0180u, 0xFFFFFFFFu);
                                mmio_wr32(sg + 0x0280u, 0xFFFFFFFFu);
                                mmio_wr32(sg + 0x0380u, 0xFFFFFFFFu);
                                for (unsigned n = 0; n < 100000u; ++n)
                                    if (!(mmio_rd32(rbase) & (1u << 3))) break;
                                yoga_smp_cfg.affinity[slot] = aff;
                                yoga_smp_cfg.redistributor[slot] = rbase;
                                yoga_smp_cfg.mask |= (UINT64_C(1) << slot);
                                slot++;
                            }
                        }
                    }
                    off += len;
                }
            }
        }
        if (yoga_smp_cfg.mask) {
            yoga_smp_cfg.magic = UINT64_C(0x31504d5350414e53); /* SNAPSMP1 */
            yoga_smp_cfg.size = sizeof(yoga_smp_cfg);
            yoga_smp_cfg.boot_affinity = boot_aff;
        }
    }
#endif
#if SNAPBOOT_YOGA_USB_CONSOLE
    if (yoga_cdc_dma && (!console_gone || pt_pool.cap - pt_pool.used < 3 ||
        el2_pt_map_dev(&pt_pool, l1, YOGA_CDC_BASE, YOGA_CDC_QSCRATCH + PAGE_BYTES,
                       NULL, NULL, NULL) ||
        el2_pt_map_dev(&pt_pool, l1, YOGA_CDC_GCC_PAGE, YOGA_CDC_GCC_PAGE + PAGE_BYTES,
                       NULL, NULL, NULL) ||
        el2_pt_map_ram_2m(&pt_pool, l1, yoga_cdc_dma, yoga_cdc_dma + QDWC3_ARENA_SIZE,
                          NULL, NULL)))
        yoga_cdc_dma = 0;
#endif
    el2_pt_clean(pt_pool.base, (uint64_t)pt_pool.used * PAGE_BYTES);

    uint64_t ps = mmfr0 & 7ull;
    if (ps > 5ull) ps = 5ull;
    /* 4-level (L0-rooted) 4K EL2 translation with T0SZ=24 (40-bit VA, 1 TiB).
     * pauth_native_user temporarily narrows T0SZ to 17 (47-bit VA) inside the
     * same L0 table; keeping T0SZ in [17, 24] preserves L0 geometry. */
    uint64_t tcr_nvhe = 24ull | (1ull << 8) | (1ull << 10) | (3ull << 12) |
                        (ps << 16) | (1ull << 23) | (1ull << 31);
#if SNAPBOOT_EL2_PT_MODE == 2 || SNAPBOOT_EL2_PT_MODE == 3
    uint64_t tcr_vhe  = 24ull | (1ull << 8) | (1ull << 10) | (3ull << 12) |
                        (24ull << 16) | (1ull << 23) | (2ull << 30) | (ps << 32);
#endif
    uint64_t mair_val = 0xffull;
    uint64_t sctlr_val = UINT64_C(0x30c5183d);
#if SNAPBOOT_YOGA_SMP
    if (yoga_smp_cfg.mask) {
        yoga_smp_cfg.regime[0] = sctlr_val;
        yoga_smp_cfg.regime[1] = tcr_nvhe;
        yoga_smp_cfg.regime[2] = l0_pa;
        yoga_smp_cfg.regime[3] = mair_val;
        host_cpus_pa = (uint64_t)(uintptr_t)&yoga_smp_cfg;
        el2_pt_clean(host_cpus_pa, sizeof(yoga_smp_cfg));
    }
#endif

    volatile uint64_t *pt_handoff = (volatile uint64_t *)(uintptr_t)(header.report + EL2_PT_OFF);
    for (unsigned i = 0; i < 16; ++i) pt_handoff[i] = 0;
    pt_handoff[0] = EL2_PT_MAGIC;
    pt_handoff[1] = l0_pa;
    pt_handoff[2] = tcr_nvhe;
    pt_handoff[3] = mair_val;
    pt_handoff[4] = sctlr_val;
    pt_handoff[5] = (SNAPBOOT_EL2_PT_MODE == 3) ? 0ull : 1ull;
    pt_handoff[6] = fb_base;
    el2_pt_clean(header.report + EL2_PT_OFF, 128);
    trace_pt_handoff = pt_handoff;
    trace_pt_stage_row = 48;

    fbcon_at(46, 0);
    fbcon_field("PT ROOT ", l0_pa);
    fbcon_field("PT TCR  ", tcr_nvhe);
    fbcon_puts("PT STAGE ");
    fbcon_dec(0);
    fbcon_puts("\n");

    if (!console_gone) {
        hex_field(st, L"EL2 PT MODE ", SNAPBOOT_EL2_PT_MODE);
        hex_field(st, L"EL2 PT ROOT ", l0_pa);
        hex_field(st, L"EL2 PT PAGES USED ", pt_pool.used);
        hex_field(st, L"EL2 PT TCR NVHE ", tcr_nvhe);
#if SNAPBOOT_EL2_PT_MODE == 2 || SNAPBOOT_EL2_PT_MODE == 3
        hex_field(st, L"EL2 PT TCR VHE  ", tcr_vhe);
#endif
        say_pt_range(st, L"MONITOR", m_lo, m_hi, L"NORMAL_WB_EXEC 2M");
        say_pt_range(st, L"LOADER ", l_lo, l_hi, L"NORMAL_WB_EXEC 2M");
        say_pt_range(st, L"STACK  ", s_lo, s_hi, L"NORMAL_WB_EXEC 2M");
        say_pt_range(st, L"UEFI_SP", sp_lo, sp_hi, L"NORMAL_WB_EXEC 2M");
        say_pt_range(st, L"BUNDLE ", b_lo, b_hi, L"NORMAL_WB_EXEC 2M");
        say_pt_range(st, L"GICD   ", gd_lo, gd_hi,
                     gd_split ? L"DEVICE_NGNRNE_XN 4K_SPLIT" : L"DEVICE_NGNRNE_XN 2M");
        say_pt_range(st, L"GICR   ", gr_lo, gr_hi,
                     gr_split ? L"DEVICE_NGNRNE_XN 4K_SPLIT" : L"DEVICE_NGNRNE_XN 2M");
        if (fb_base && fb_bytes)
            say_pt_range(st, L"FB     ", fb_lo, fb_hi,
                         fb_split ? L"DEVICE_NGNRNE_XN 4K_SPLIT" : L"DEVICE_NGNRNE_XN 2M");
    }
#if SNAPBOOT_EL2_PT_MODE == 2 || SNAPBOOT_EL2_PT_MODE == 3
    __asm__ volatile("mrs %0, tcr_el2; mrs %1, ttbr0_el2; mrs %2, mair_el2"
                     : "=r"(orig_tcr), "=r"(orig_ttbr0), "=r"(orig_mair));
    __asm__ volatile("mrs %0, sctlr_el2; mrs %1, hcr_el2; mrs %2, cptr_el2"
                     : "=r"(orig_sctlr), "=r"(orig_hcr), "=r"(orig_cptr));
    el2_switch_regime(orig_hcr | (1ull << 34) | (1ull << 27), mair_val, tcr_vhe, l0_pa, sctlr_val);
    __asm__ volatile("msr cptr_el2, %0; isb" :: "r"(orig_cptr | (3ull << 20)));
#endif
    __asm__ volatile("mrs %0, hcr_el2" : "=r"(pre_enter_hcr));
#endif /* SNAPBOOT_EL2_PT_MODE */
    {
        uint64_t u_tcr = 0, u_ttbr0 = 0, u_sctlr = 0;
        __asm__ volatile("mrs %0, tcr_el2; mrs %1, ttbr0_el2; mrs %2, sctlr_el2"
                         : "=r"(u_tcr), "=r"(u_ttbr0), "=r"(u_sctlr));
        fbcon_at(12, 40); fbcon_puts("UEFI TCR   "); fbcon_hex(u_tcr);
        fbcon_at(13, 40); fbcon_puts("UEFI TTBR0 "); fbcon_hex(u_ttbr0);
        fbcon_at(14, 40); fbcon_puts("UEFI SCTLR "); fbcon_hex(u_sctlr);
    }
    __asm__ volatile("dsb sy" ::: "memory");
    uint64_t timer_start, timer_end, timer_hz;
#if SNAPBOOT_YOGA_QUIET_TRACE && SNAPBOOT_EL2_PT_MODE == 4
    trace_profile_active = 1;
#endif
    __asm__ volatile("mrs %0, cntfrq_el0; isb; mrs %1, cntpct_el0"
                     : "=r"(timer_hz), "=r"(timer_start) :: "memory");
#if SNAPBOOT_EL2_PT_MODE
    apss_wdt_last_pet = timer_start;
    apss_wdt_pet_interval = timer_hz * 8ull;
    apss_wdt_pet_enabled = (console_gone && watchdog_ok && apss_wdt_el2_mapped) ? 1 : 0;
#endif
#if SNAPBOOT_YOGA_GPU_STAGE3
    yoga_gpu_stage3_run(gpu_arena_pa, usb_log_dma, timer_hz,
#if SNAPBOOT_YOGA_PMU_RTC
                        pmu_epoch_us,
#else
                        0,
#endif
                        fb_base, fb_bytes, fb_width, fb_height, fb_stride
    );
    if (console_gone) {
        fbcon_at(22, 0);
        result_reset();
    }
    return 0;
#elif SNAPBOOT_YOGA_DVFS_PROBE
    yoga_cpu_dvfs_probe_run(usb_log_dma, timer_hz,
#if SNAPBOOT_YOGA_PMU_RTC
                            pmu_epoch_us
#else
                            0
#endif
    );
    if (console_gone) {
        fbcon_at(22, 0);
        result_reset();
    }
    return 0;
#elif SNAPBOOT_YOGA_HW_PROBE
    yoga_hw_probe_run(usb_log_dma, timer_hz,
#if SNAPBOOT_YOGA_PMU_RTC
                      pmu_epoch_us
#else
                      0
#endif
    );
    if (console_gone) {
        fbcon_at(22, 0);
        result_reset();
    }
    return 0;
#endif
#if SNAPBOOT_YOGA_GPU_ADOPT
    {
        struct ygpu_adopt_info adopt;
        yoga_gpu_stage3_adopt(gpu_arena_pa,
#if SNAPBOOT_YOGA_USB_LOG
                              usb_log_dma,
#else
                              0,
#endif
                              timer_hz,
#if SNAPBOOT_YOGA_PMU_RTC
                              pmu_epoch_us,
#else
                              0,
#endif
                              &adopt);
        if (!adopt.ok) {
            fbcon_at(22, 0); fbcon_puts("GPU ADOPT FAILED - SEE USBLOG\n");
            if (console_gone) result_reset();
            return EFI_DEVICE_ERROR;
        }
#if SNAPBOOT_YOGA_CPU_DVFS
        yoga_cpu_dvfs_boost(timer_hz);
#endif
        /* Patch struct adreno_params at word 1128 of header.params (matches probes/xnuboot.py PARAMS_WORDS=1154). */
        uint64_t boot_mpidr = 0;
        __asm__ volatile("mrs %0, mpidr_el1" : "=r"(boot_mpidr));
        volatile uint64_t *gp = (volatile uint64_t *)(uintptr_t)(header.params + 1128ULL * 8ULL);
        /* gp[0]=flags, gp[8]=pool_pa, gp[14]=ring_at_seconds are pre-populated by the offline image builder. */
        gp[1]  = gicd;
        gp[2]  = boot_mpidr & UINT64_C(0xFF00FFFFFF);
        gp[3]  = adopt.arena_base;
        gp[4]  = adopt.arena_size;
        gp[5]  = adopt.cb0_ttbr0;
        gp[6]  = adopt.cb0_tcr;
        gp[7]  = adopt.cb0_sctlr;
        gp[9]  = adopt.ring_pa;
        gp[10] = adopt.ring_dwords;
        gp[11] = adopt.ring_wptr;
        gp[12] = adopt.fence_pa;
        gp[13] = adopt.fence_va;
        el2_pt_clean(header.params + 1128ULL * 8ULL, 128ULL);
        fbcon_at(19, 0); fbcon_puts("GPU ADOPT OK -> ENTER EL2     ");
    }
#endif
#if SNAPBOOT_YOGA_BOOT_PROFILE
    boot_profile.magic = SNAP_USBLOG_BOOT_PROFILE_MAGIC;
    boot_profile.panel_base = boot_video_base;
    boot_profile.panel_width = boot_video_width;
    boot_profile.panel_height = boot_video_height;
    boot_profile.amu_ready = qualify_boot_amu(timer_hz);
#if SNAPBOOT_YOGA_THERMAL_PROFILE
    if (console_gone && current_el() == 2) {
        boot_profile.thermal.magic = SNAP_USBLOG_BOOT_THERMAL_MAGIC;
        capture_yoga_temperature(&boot_profile.thermal.before);
    }
#endif
#if SNAPBOOT_YOGA_DVFS_PROFILE
    if (console_gone && current_el() == 2) {
        boot_profile.dvfs.magic = SNAP_USBLOG_DVFS_MAGIC;
        capture_yoga_dvfs_level(&boot_profile.dvfs.before);
    }
#endif
    boot_profile.timer_hz = timer_hz;
    const unsigned periodic_slots = SNAP_USBLOG_BOOT_PROFILE_SAMPLES - 2;
    const uint64_t period_seconds = (*watchdog_seconds + periodic_slots - 1) / periodic_slots;
    boot_profile_interval = (period_seconds > 12 ? period_seconds : 12) * timer_hz;
    __asm__ volatile("isb; mrs %0, cntpct_el0" : "=r"(boot_profile_start) :: "memory");
    boot_profile.timing.el2_prepare_ticks = boot_profile_start - trace_ring[3];
    record_boot_profile(boot_profile_start, 0, 1);
#endif
    uint64_t terminal = enter_monitor(monitor_base, stack + STACK_BYTES, header.report,
                                      header.work, work_bytes_pass, header.params, host_cpus_pa);
    apss_wdt_pet_enabled = 0;
    __asm__ volatile("isb; mrs %0, cntpct_el0" : "=r"(timer_end) :: "memory");
#if SNAPBOOT_YOGA_BOOT_PROFILE
    record_boot_profile(timer_end, UINT64_C(0x10000), 1);
    boot_profile_start = 0;
#endif
#if SNAPBOOT_YOGA_QUIET_TRACE && SNAPBOOT_EL2_PT_MODE == 4
    trace_profile_active = 0;
#endif
    if (console_gone) apss_disarm_quiet();
#if SNAPBOOT_YOGA_THERMAL_PROFILE
    if (!terminal && boot_profile.thermal.magic && current_el() == 2)
        capture_yoga_temperature(&boot_profile.thermal.after);
#endif
#if SNAPBOOT_YOGA_DVFS_PROFILE
    if (!terminal && boot_profile.dvfs.magic && current_el() == 2)
        capture_yoga_dvfs_level(&boot_profile.dvfs.after);
#endif
    uint64_t pt_stage = 0;
#if SNAPBOOT_EL2_PT_MODE
    trace_pt_handoff = NULL;
    trace_pt_stage_row = 0;
    __asm__ volatile("mrs %0, hcr_el2" : "=r"(post_exit_hcr));
#if SNAPBOOT_EL2_PT_MODE == 2 || SNAPBOOT_EL2_PT_MODE == 3
    el2_switch_regime(orig_hcr, orig_mair, orig_tcr, orig_ttbr0, orig_sctlr);
    __asm__ volatile("msr cptr_el2, %0; isb" :: "r"(orig_cptr));
#endif
#endif
    /* A terminal ownership failure can leave the report in shared use. */
    if (terminal) {
        stage(fb_base, fb_bytes, fb_format, 0x00ff0000, 5);
        fbcon_field("MONITOR RETURN ", terminal);
#if SNAPBOOT_YOGA_USB_LOG
        save_usb_log(usb_log_dma, NULL, &header, NULL, terminal, 0, 0, pt_stage, 0,
                     trace[0], timer_hz, timer_end - timer_start,
#if SNAPBOOT_YOGA_PMU_RTC
                     pmu_epoch_us,
#else
                     0,
#endif
                     entry_code);
#endif
        if (console_gone) result_reset();
        return EFI_DEVICE_ERROR;
    }
#if SNAPBOOT_EL2_PT_MODE
    pt_stage = pt_handoff[13];
#endif
    uint64_t report_status = report[0], entered = report[1];
    const uint64_t async_index = trace[1];
    const uint64_t *async = report_async(report, async_index);
    int ok = entered == 1 && report_status == 0;
#if SNAPBOOT_YOGA_PROGRESS_DIAG && SNAPBOOT_YOGA_PANEL_CONSOLE
    if (boot_video_base && console_gone && timer_hz) {
        uint64_t hold_start = 0, hold_now = 0;
        __asm__ volatile("mrs %0, cntpct_el0" : "=r"(hold_start));
        do {
            __asm__ volatile("mrs %0, cntpct_el0; yield" : "=r"(hold_now));
        } while (hold_now - hold_start < 15ull * timer_hz);
    }
#endif
    stage(fb_base, fb_bytes, fb_format, ok ? 0x0000ff00 : 0x00ff0000, ok ? 6 : 5);
    fbcon_field("MONITOR RETURN ", terminal);
    fbcon_field("REPORT STATUS ", report_status);
    fbcon_field("GUEST ENTERED ", entered);
    fbcon_field("LAST MONITOR PHASE ", trace[0]);
#if SNAPBOOT_YOGA_USB_CONSOLE
    fbcon_puts("CDC STATE "); fbcon_dec(yoga_cdc.status);
    fbcon_puts(" RC "); fbcon_hex((uint32_t)yoga_cdc.init_rc);
    fbcon_puts(" RX "); fbcon_dec(yoga_cdc.bytes_in);
    fbcon_puts(" TX "); fbcon_dec(yoga_cdc.bytes_out);
    fbcon_puts("\n");
#endif
    show_report_diagnostics(report, async);
#if SNAPBOOT_YOGA_SMP
    show_yoga_smp_diag(report, async, pins.base, pins.base + pins.reserve_bytes);
#endif
    show_guest_progress(report, async, timer_hz);
    show_yoga_mapping(report, timer_hz);
#if SNAPBOOT_YOGA_PROGRESS_DIAG
    show_iboot_timing(iboot_status, iboot_timing);
    show_progress_stop_registers(async);
    show_boot_video(boot_args != NULL, boot_video_width, boot_video_height, boot_video_base);
#if SNAPBOOT_YOGA_RESUME_GUI_PROBE
    fbcon_at(46, 52);
    fbcon_puts("GUI BOOT ARG ");
    fbcon_puts(gui_probe_status);
#endif
#if SNAPBOOT_YOGA_SINGLE_USER_PROBE
    fbcon_at(46, 52);
    fbcon_puts("SINGLE USER ");
    fbcon_puts(single_user.ready ? "UID 0" : "UNCONFIRMED");
    fbcon_puts(" POLLS "); fbcon_dec(single_user.polls);
    fbcon_puts(" TX "); fbcon_dec(single_user.attempts);
#if SNAPBOOT_YOGA_METAL_INSTALL
    fbcon_at(47, 52);
#if YOGA_METAL_CHUNKS
    fbcon_puts("METAL ");
    fbcon_puts(metal_stage.installed ? "INSTALLED" : metal_stage.failed ? "FAILED" : "PENDING");
    fbcon_puts(" CHUNKS "); fbcon_dec(metal_stage.chunks);
#else
    fbcon_puts("GUI PROBE ");
    fbcon_puts(metal_stage.installed ? "STAGED" : metal_stage.failed ? "FAILED" : "PENDING");
#endif
#endif
#endif
#if SNAPBOOT_YOGA_NO_PROGRESS
    fbcon_at(5, 52);
    fbcon_puts("BOOT ARG -NOPROGRESS ");
    fbcon_puts(no_progress_status);
#if SNAPBOOT_YOGA_DEFER_MINIMAL
    fbcon_puts("  DT DEFER ");
    fbcon_puts(defer_status);
    if (defer_old_bytes) {
        fbcon_puts(" ");
        fbcon_dec(defer_old_bytes);
        fbcon_puts("/");
        fbcon_dec(defer_new_bytes);
    }
#endif
#endif
#endif
#if SNAPBOOT_YOGA_QUIET_TRACE && SNAPBOOT_EL2_PT_MODE == 4
    fbcon_at(42, 52);
#if SNAPBOOT_YOGA_TRACE_TIMING
    fbcon_puts("TRACE CALLBACK "); show_elapsed(trace_callback_ticks, timer_hz);
    fbcon_puts("  ");
#endif
    fbcon_puts("PHASE DRAWS "); fbcon_dec(trace_draw_count);
#endif
#if SNAPBOOT_YOGA_BATCH_TRACE && SNAPBOOT_EL2_PT_MODE == 4
    fbcon_at(7, 52);
    fbcon_puts("TRACE RING WRITES "); fbcon_dec(trace_ring[2]);
    fbcon_puts(" OF "); fbcon_dec(trace_history_count);
#endif
#if SNAPBOOT_YOGA_PMU_RTC
    fbcon_at(8, 52);
    fbcon_puts("PMU RTC "); fbcon_puts(pmu_rtc);
    if (pmu_epoch_us) {
        fbcon_puts(" EPOCH US "); fbcon_dec(pmu_epoch_us);
    }
    show_top_endpoints(report);
#endif
#if SNAPBOOT_EL2_PT_MODE
    fbcon_at(21, 0);
    fbcon_field("PT ROOT ", l0_pa);
    fbcon_field("PT TCR  ", tcr_nvhe);
    fbcon_puts("PT STAGE ");
    fbcon_dec(pt_handoff[13]);
    fbcon_puts("\n");
#endif
    show_entry_diagnostics(entry_code, report);
    show_guest_console(report);
#if SNAPBOOT_YOGA_PROGRESS_DIAG
    if (fb_base) show_guest_console_tail(report, &header, fb_width, fb_height);
#endif
    fbcon_at(24, 0);
    fbcon_puts("MONITOR WATCHDOG SEC ");
    fbcon_dec(*watchdog_seconds);
    fbcon_at(35, 0);
    fbcon_puts("MONITOR RAN ");
    if (timer_hz) {
        show_elapsed(timer_end - timer_start, timer_hz);
        fbcon_puts("\n");
    } else {
        fbcon_puts("UNAVAILABLE - CNTFRQ ZERO\n");
    }
    {
        unsigned shown = trace_history_count < 20u ? trace_history_count : 20u;
        unsigned start = trace_history_count < 20u ? 0u : (trace_history_count % 20u);
        for (unsigned i = 0; i < shown; ++i) {
            if ((i & 3u) == 0u) {
                fbcon_at(39u + (i >> 2), 0);
                fbcon_puts(i == 0u ? "TRACE TAIL " : "           ");
            } else {
                fbcon_puts(" ");
            }
            fbcon_hexmin(trace_history[(start + i) % 20u]);
        }
        if (shown) fbcon_puts("\n");
    }
    if (!console_gone) {
#if SNAPBOOT_EL2_PT_MODE
        hex_field(st, L"PRE-ENTER HCR_EL2 ", pre_enter_hcr);
        hex_field(st, L"MONITOR PT STAGE ", pt_handoff[13]);
        hex_field(st, L"MONITOR OBS_HCR ", pt_handoff[14]);
        hex_field(st, L"POST-EXIT HCR_EL2 ", post_exit_hcr);
        say_guest_console(st, report);
#endif
        hex_field(st, L"MONITOR RETURNED ", terminal);
        hex_field(st, L"REPORT STATUS ", report_status);
        hex_field(st, L"REPORT ENTERED ", entered);
        hex_field(st, L"MONITOR TRACE PHASE ", trace[0]);
        say(st, ok ? L"SNAPBOOT BOOT PASS\r\n" : L"SNAPBOOT BOOT FAIL\r\n");
    }
    save_log_variable(report, pt_stage, async_index, async, runtime_mask);
#if SNAPBOOT_YOGA_SMP
    show_yoga_smp_diag(report, async, pins.base, pins.base + pins.reserve_bytes);
#endif
#if SNAPBOOT_YOGA_USB_LOG
    save_usb_log(usb_log_dma, report, &header, async, terminal, report_status, entered,
                 pt_stage, async_index, trace[0], timer_hz, timer_end - timer_start,
#if SNAPBOOT_YOGA_PMU_RTC
                 pmu_epoch_us,
#else
                 0,
#endif
                 entry_code);
#endif
    /* The UEFI caller no longer exists after EBS. Keep the result visible
     * until reset rather than returning into invalid firmware state. */
    if (console_gone) {
        fbcon_at(8, 0);
        result_reset();
    }
    return ok ? 0 : EFI_DEVICE_ERROR;
}
