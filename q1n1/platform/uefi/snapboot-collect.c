/* SPDX-License-Identifier: MIT
 * Recover a best-effort trace after a warm reset, before starting SNAPBOOT.
 * Nothing is read until firmware has allocated the exact report pages to us. */
#include "efi.h"
struct snapboot_pins {
    uint64_t base, guest_end, reserve_bytes, entry_pa;
    uint64_t monitor_bytes, image_bytes;
    uint8_t monitor_sha[32], image_sha[32];
};
#include "snapboot-pins.h"

static void say(struct efi_system_table *st, const char16 *s)
{
    if (st->console_out) st->console_out->output(st->console_out, s);
}

static efi_status save_report(struct efi_file *root, uint64_t report)
{
    struct efi_file *file = 0;
    const char16 *path = L"\\Snapboot\\last-report.bin";
    const uint64_t read_write = 3;
    const uint64_t create = UINT64_C(0x8000000000000003);
    efi_status status = root->open(root, &file, path, read_write, 0);
    if (!status) {
        if (!file || !file->delete_file) {
            if (file && file->close) file->close(file);
            return EFI_UNSUPPORTED;
        }
        efi_status (*delete_file)(struct efi_file *) =
            (efi_status (*)(struct efi_file *))file->delete_file;
        status = delete_file(file);
        file = 0;
        if (status) return status;
    } else if (status != EFI_NOT_FOUND) {
        return status;
    }
    status = root->open(root, &file, path, create, 0);
    if (status) return status;
    if (!file) return EFI_ERROR(7);
    efi_status (*write_file)(struct efi_file *, uint64_t *, void *) = file->write;
    efi_status (*flush)(struct efi_file *) = (efi_status (*)(struct efi_file *))file->flush;
    uint64_t bytes = 65536;
    if (!write_file || !flush) status = EFI_UNSUPPORTED;
    else {
        status = write_file(file, &bytes, (void *)(uintptr_t)report);
        if (!status && bytes != 65536) status = EFI_ERROR(7);
        if (!status) status = flush(file);
    }
    efi_status close_status = file->close(file);
    return status ? status : close_status;
}

/* The monitor ends a run by writing its evidence into an NV variable (runtime
 * services still work after ExitBootServices; DRAM does not survive this
 * platform's reset). Copy it out while boot services still give us a file. */
#define SNAP_LOG_MAGIC UINT64_C(0x3130474f4c504e53)   /* "SNPLOG01" */
#define SNAP_LOG_WORDS 64
#define SNAP_LOG_EXT_VERSION 1u
#define SNAP_LOG_CONSOLE_MAX 1024u
static const char16 snap_log_name[] = {
    'S','N','A','P','B','O','O','T','-','L','O','G',0 };
static const efi_guid snap_log_guid = {
    0x7b1f2c3d, 0x4e5f, 0x4a6b, { 0x8c,0x9d,0x0e,0x1f,0x2a,0x3b,0x4c,0x5d } };

static void say_hex(struct efi_system_table *st, uint64_t v)
{
    char16 s[19] = { '0','X',0 };
    unsigned n = 2;
    if (!v) { s[n++] = '0'; s[n] = 0; say(st, s); return; }
    char16 t[17];
    unsigned d = 0;
    while (v && d < 16) { t[d++] = (char16)"0123456789ABCDEF"[v & 15]; v >>= 4; }
    while (d) s[n++] = t[--d];
    s[n] = 0;
    say(st, s);
}

static efi_status save_log_file(struct efi_file *root, const char16 *path,
                                void *data, uint64_t size)
{
    struct efi_file *file = 0;
    const uint64_t read_write = 3;
    const uint64_t create = UINT64_C(0x8000000000000003);
    efi_status status = root->open(root, &file, path, read_write, 0);
    if (!status) {
        if (!file || !file->delete_file) {
            if (file && file->close) file->close(file);
            return EFI_UNSUPPORTED;
        }
        efi_status (*delete_file)(struct efi_file *) =
            (efi_status (*)(struct efi_file *))file->delete_file;
        status = delete_file(file);
        file = 0;
        if (status) return status;
    } else if (status != EFI_NOT_FOUND) {
        return status;
    }
    status = root->open(root, &file, path, create, 0);
    if (status || !file) return status ? status : EFI_ERROR(7);
    efi_status (*write_file)(struct efi_file *, uint64_t *, void *) = file->write;
    efi_status (*flush)(struct efi_file *) = (efi_status (*)(struct efi_file *))file->flush;
    if (!write_file || !flush) status = EFI_UNSUPPORTED;
    else {
        uint64_t written = size;
        if (size) status = write_file(file, &written, data);
        if (!status && written != size) status = EFI_ERROR(7);
        if (!status) status = flush(file);
    }
    efi_status close_status = file->close(file);
    return status ? status : close_status;
}

static efi_status save_log(struct efi_system_table *st, struct efi_file *root)
{
    if (!st->runtime_services) { say(st, L"LOGVAR: NO RUNTIME SERVICES\r\n"); return EFI_UNSUPPORTED; }
    efi_status (*get_variable)(const char16 *, const efi_guid *, uint32_t *, uint64_t *,
                               void *) =
        *(efi_status (**)(const char16 *, const efi_guid *, uint32_t *, uint64_t *, void *))
        ((uint8_t *)st->runtime_services + 0x48);
    if (!get_variable) { say(st, L"LOGVAR: NO GETVARIABLE\r\n"); return EFI_UNSUPPORTED; }
    uint64_t data[1 + SNAP_LOG_WORDS + SNAP_LOG_CONSOLE_MAX / sizeof(uint64_t)];
    const uint64_t summary_size = (1 + SNAP_LOG_WORDS) * sizeof(uint64_t);
    uint64_t size = sizeof(data);
    efi_status status = get_variable(snap_log_name, &snap_log_guid, 0, &size, data);
    say(st, L"LOGVAR: GET ");
    say_hex(st, status);
    say(st, L" size ");
    say_hex(st, size);
    say(st, L"\r\n");
    if (status || size < summary_size || data[0] != SNAP_LOG_MAGIC)
        return status ? status : EFI_ERROR(33);
    const uint64_t *w = data + 1;
    const int extended = w[49] == SNAP_LOG_EXT_VERSION;
    const uint64_t console_size = extended ? w[60] : 0;
    if (console_size > SNAP_LOG_CONSOLE_MAX || size != summary_size + console_size)
        return EFI_ERROR(33);
    if (extended) {
        say(st, L"STOP PC "); say_hex(st, w[54]);
        say(st, L"  LR "); say_hex(st, w[51]);
        say(st, L"  UART TX "); say_hex(st, w[59]);
        say(st, L"  CONSOLE BYTES "); say_hex(st, console_size);
        say(st, L"\r\n");
    }
    status = save_log_file(root, L"\\Snapboot\\last-log.bin", data, size);
    if (!status && extended) {
        void *console = (uint8_t *)data + summary_size;
        efi_status text_status = save_log_file(root, L"\\Snapboot\\last-console.txt",
                                               console, console_size);
        if (!text_status) say(st, L"CONSOLE: SAVED TO SNAPBOOT LAST-CONSOLE.TXT\r\n");
        else {
            say(st, L"CONSOLE: SAVE STATUS ");
            say_hex(st, text_status);
            say(st, L"\r\n");
        }
    }
    return status;
}

efi_status efi_main(efi_handle handle, struct efi_system_table *st)
{
    const uint64_t magic = UINT64_C(0x31474f4c41474f59);
    const uint64_t report = pins.base + pins.reserve_bytes - 65536;
    uint64_t address = report;
    if (!st || !st->boot || !st->boot->allocate_pages || !st->boot->free_pages ||
        !st->boot->handle_protocol) return EFI_INVALID_PARAMETER;
    efi_status status = st->boot->allocate_pages(2, EFI_LOADER_DATA, 16, &address);
    const int report_allocated = !status;
    const int have_report = report_allocated && address == report;
    if (!have_report)
        say(st, L"TRACE: REPORT MEMORY UNAVAILABLE\r\n");
    volatile uint64_t *ring = (volatile uint64_t *)(uintptr_t)(report + 0xfd00);
    int trace_valid = have_report && ring[0] == magic && ring[1] == ~magic && ring[2];
    if (have_report && !trace_valid) {
        say(st, L"TRACE: NO VALID WARM RESET RECORD\r\n");
    }
    uint64_t copy[28];
    if (trace_valid) for (unsigned i = 0; i < 28; i++) copy[i] = ring[i];
    efi_guid loaded_guid = {0x5b1b31a1,0x9562,0x11d2,{0x8e,0x3f,0,0xa0,0xc9,0x69,0x72,0x3b}};
    efi_guid fs_guid = {0x964e5b22,0x6459,0x11d2,{0x8e,0x39,0,0xa0,0xc9,0x69,0x72,0x3b}};
    struct efi_loaded_image *image = 0;
    struct efi_simple_fs *fs = 0;
    struct efi_file *root = 0, *file = 0;
    status = st->boot->handle_protocol(handle, &loaded_guid, (void **)&image);
    if (!status && image) status = st->boot->handle_protocol(image->device, &fs_guid, (void **)&fs);
    if (!status && fs) status = fs->open_volume(fs, &root);
    efi_status volume_status = status ? status : (root ? 0 : EFI_ERROR(7));
    efi_status report_status = 0;
    if (have_report) {
        report_status = volume_status ? volume_status : save_report(root, report);
        if (!report_status) say(st, L"REPORT: SAVED TO SNAPBOOT LAST-REPORT.BIN\r\n");
        else say(st, L"REPORT: SAVE FAILED\r\n");
    }
    if (!volume_status) {
        efi_status log_status = save_log(st, root);
        if (!log_status) say(st, L"LOG: SAVED TO SNAPBOOT LAST-LOG.BIN\r\n");
        else say(st, L"LOG: NO SAVED RUN RECORD\r\n");
    }
    status = volume_status;
    if (!status && trace_valid) status = root->open(root, &file, L"\\Snapboot\\last-trace.bin", UINT64_C(0x8000000000000003), 0);
    if (trace_valid && !status && file) {
        efi_status (*write_file)(struct efi_file *, uint64_t *, void *) = file->write;
        efi_status (*set_position)(struct efi_file *, uint64_t) = file->set_position;
        efi_status (*flush)(struct efi_file *) = (efi_status (*)(struct efi_file *))file->flush;
        uint64_t bytes = sizeof(copy);
        if (!write_file || !set_position || !flush) status = EFI_UNSUPPORTED;
        else {
            status = set_position(file, 0);
            if (!status) status = write_file(file, &bytes, copy);
            if (!status && bytes != sizeof(copy)) status = EFI_ERROR(7);
            if (!status) status = flush(file);
        }
        file->close(file);
    } else if (trace_valid && !status) status = EFI_ERROR(7);
    if (root) root->close(root);
    if (trace_valid && !status) {
        ring[0] = 0;
        __asm__ volatile("dc cvac, %0; dsb sy" :: "r"((uintptr_t)ring) : "memory");
        say(st, L"TRACE: SAVED TO SNAPBOOT LAST-TRACE.BIN\r\n");
    } else if (trace_valid) say(st, L"TRACE: SAVE FAILED\r\n");
    if (report_allocated) st->boot->free_pages(address, 16);
    return status ? status : report_status;
}
