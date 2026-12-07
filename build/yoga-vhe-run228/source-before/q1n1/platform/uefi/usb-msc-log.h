/* SPDX-License-Identifier: MIT */
/* Bare-metal EL2 USB Mass Storage (xHCI + BOT/SCSI) persistent log writer.
 *
 * Writes structured crash/boot logs (64 KiB report + full XNU console tail +
 * registers + trace history) into the dedicated 1 GiB raw log partition on the
 * SanDisk USB drive, strictly locked to its exact GPT Unique Partition GUID
 * and LBA bounds before any write is issued.
 */
#pragma once
#include <stdint.h>
#include <stddef.h>

#define SNAP_USBLOG_SB_MAGIC    UINT64_C(0x31474f4c50414e53) /* "SNAPLOG1" */
#define SNAP_USBLOG_ENTRY_MAGIC UINT64_C(0x45474f4c50414e53) /* "SNAPLOGE" */
#define SNAP_USBLOG_VERSION     1u
#define SNAP_USBLOG_SLOT_SECTORS 512u                        /* 256 KiB per slot */
#define SNAP_USBLOG_SLOT_BYTES   (SNAP_USBLOG_SLOT_SECTORS * 512u)
#define SNAP_USBLOG_HEADER_BYTES 4096u                       /* 8 sectors */
#define SNAP_USBLOG_REPORT_BYTES 65536u                      /* 128 sectors */
#define SNAP_USBLOG_CONSOLE_MAX  (SNAP_USBLOG_SLOT_BYTES - SNAP_USBLOG_HEADER_BYTES - SNAP_USBLOG_REPORT_BYTES) /* 192512 B */
#define SNAP_USBLOG_DMA_BYTES    (512u << 10)                /* 256 KiB xHCI + 256 KiB slot buffer */
#define SNAP_USBLOG_BOOT_PROFILE_OFFSET 1024u
#define SNAP_USBLOG_BOOT_PROFILE_MAGIC UINT64_C(0x31464f5250544259) /* "YBTPROF1" */
#define SNAP_USBLOG_BOOT_PROFILE_SAMPLES 48u
#define SNAP_USBLOG_BOOT_TIMING_MAGIC UINT64_C(0x31454d4954424f59) /* "YOBTIME1" */

struct snap_usblog_boot_timing {
    uint64_t magic, flags;
    uint64_t uefi_timer_hz, uefi_preflight_ticks, guest_load_ticks, guest_sync_ticks;
    uint64_t el2_prepare_ticks, first_sync_ticks;
};

#define SNAP_USBLOG_BOOT_THERMAL_MAGIC UINT64_C(0x314d524548544f59) /* "YOTHERM1" */
struct snap_usblog_thermal_sample {
    int64_t max_deci_c;
    uint64_t valid_sensors;
};

struct snap_usblog_boot_thermal {
    uint64_t magic;
    struct snap_usblog_thermal_sample before, after;
};

#define SNAP_USBLOG_IMAGE_IO_MAGIC UINT64_C(0x314f49474d494f59) /* "YOIMGIO1" */
#define SNAP_USBLOG_IMAGE_IO_SHA UINT64_C(1)
#define SNAP_USBLOG_IMAGE_IO_BUFFERED UINT64_C(2)

struct snap_usblog_image_io {
    uint64_t magic, flags;
    uint64_t read_calls, read_bytes, read_ticks, sha_ticks, reserve_ticks;
};

#define SNAP_USBLOG_DVFS_MAGIC UINT64_C(0x31534656444f59) /* "YODVFS1\0" */
struct snap_usblog_dvfs_sample {
    uint32_t attempted, read_mask;
    uint32_t level[3], reserved;
};

struct snap_usblog_boot_dvfs {
    uint64_t magic;
    struct snap_usblog_dvfs_sample before, after;
};

#define SNAP_USBLOG_EFI_MEMORY_MAGIC UINT64_C(0x314d454d49464559) /* "YEFIMEM1" */
#define SNAP_USBLOG_EFI_MEMORY_RANGES 31u
#define SNAP_USBLOG_EFI_MEMORY_TYPES 16u
#define SNAP_USBLOG_EFI_MEMORY_BAD_FORMAT 1u
#define SNAP_USBLOG_EFI_MEMORY_TRUNCATED 2u
struct snap_usblog_efi_range {
    uint64_t start, end, attributes;
    uint32_t type, reserved;
};

struct snap_usblog_efi_memory {
    uint64_t magic, stride, reserve_base, reserve_bytes;
    uint32_t version, descriptor_count, stored_count, invalid_count;
    uint32_t flags, omitted_conventional;
    uint64_t pages_by_type[SNAP_USBLOG_EFI_MEMORY_TYPES];
    struct snap_usblog_efi_range ranges[SNAP_USBLOG_EFI_MEMORY_RANGES];
};

#define SNAP_USBLOG_USB_CONSOLE_MAGIC UINT64_C(0x3243444341474f59) /* "YOGACDC2" */
struct snap_usblog_usb_console {
    uint64_t magic;
    uint32_t status, start_gctl;
    int32_t init_rc;
    uint32_t start_gsnpsid, init_step, start_flags;
    uint64_t rx_bytes, tx_bytes, skipped, resets, disconnects, shell_ready;
};

struct snap_usblog_boot_profile {
    uint64_t magic;
    uint64_t timer_hz;
    uint64_t amu_ready;              /* bit 0: core counter, bit 1: reference counter */
    uint64_t panel_handoff;
    uint64_t panel_base, panel_width, panel_height;
    uint64_t count;
    struct {
        uint64_t elapsed_ticks, phase, core_cycles, reference_cycles;
    } samples[SNAP_USBLOG_BOOT_PROFILE_SAMPLES];
    /* Older readers stop at samples. Zero magic means no loader timing. */
    struct snap_usblog_boot_timing timing;
    struct snap_usblog_boot_thermal thermal;
    struct snap_usblog_image_io image_io;
#if SNAPBOOT_YOGA_DVFS_PROFILE || SNAPBOOT_YOGA_LAYOUT_PROFILE
    struct snap_usblog_boot_dvfs dvfs;
    struct snap_usblog_efi_memory efi_memory;
#endif
#if SNAPBOOT_YOGA_USB_CONSOLE
    struct snap_usblog_usb_console usb_console;
#endif
};

_Static_assert(SNAP_USBLOG_BOOT_PROFILE_OFFSET + offsetof(struct snap_usblog_boot_profile, image_io)
               == 0xaa8, "SNAPLOG guest image I/O must follow the existing thermal data");
#if SNAPBOOT_YOGA_DVFS_PROFILE || SNAPBOOT_YOGA_LAYOUT_PROFILE
_Static_assert(SNAP_USBLOG_BOOT_PROFILE_OFFSET + offsetof(struct snap_usblog_boot_profile, dvfs)
               == 0xae0, "SNAPLOG DVFS profile offset");
_Static_assert(SNAP_USBLOG_BOOT_PROFILE_OFFSET + offsetof(struct snap_usblog_boot_profile, efi_memory)
               == 0xb18, "SNAPLOG EFI memory profile offset");
_Static_assert(offsetof(struct snap_usblog_efi_memory, ranges) == 184 &&
               sizeof(struct snap_usblog_efi_range) == 32, "SNAPLOG EFI memory ranges ABI");
#endif
#if SNAPBOOT_YOGA_USB_CONSOLE
_Static_assert(SNAP_USBLOG_BOOT_PROFILE_OFFSET + offsetof(struct snap_usblog_boot_profile, usb_console)
               == 0xfb0 && sizeof(struct snap_usblog_usb_console) == 80 &&
               offsetof(struct snap_usblog_usb_console, start_gctl) == 12 &&
               offsetof(struct snap_usblog_usb_console, start_gsnpsid) == 20 &&
               offsetof(struct snap_usblog_usb_console, start_flags) == 28 &&
               offsetof(struct snap_usblog_usb_console, rx_bytes) == 32,
               "SNAPLOG USB console record ABI");
#endif

#define SNAP_USBLOG_USB_ROLE_TRACE_OFFSET 0x280u
#define SNAP_USBLOG_USB_ROLE_TRACE_MAGIC UINT64_C(0x314c4f5241474f59) /* "YOGAROL1" */

enum {
    SNAP_ROLE_SAMPLED = 1u,
    SNAP_ROLE_CLOCKS_ON = 2u,
    SNAP_ROLE_CORE_VALID = 4u,
    SNAP_ROLE_PORTSC_VALID = 8u,
    SNAP_ROLE_HOST_CONNECTED = 16u,
};

struct snap_usblog_usb_role_sample {
    uint32_t flags, gctl, gsnpsid, gsts, hs_phy_ctrl, ss_phy_ctrl;
    uint32_t portsc[2];
};

struct snap_usblog_usb_role_trace {
    uint64_t magic;
    uint32_t attempts, roles_seen, clocks_off, host_connected;
    struct snap_usblog_usb_role_sample first_sync, arm, last;
};

_Static_assert(sizeof(struct snap_usblog_usb_role_sample) == 32 &&
               sizeof(struct snap_usblog_usb_role_trace) == 120, "SNAPLOG USB role trace ABI");

struct snap_usblog_input {
    const uint64_t *report;
    const uint64_t *async;
    const uint8_t *console_ring;
    uint64_t console_end;
    uint64_t console_capacity;
    uint64_t terminal;
    uint64_t report_status;
    uint64_t entered;
    uint64_t pt_stage;
    uint64_t async_index;
    uint64_t last_phase;
    uint64_t timer_hz;
    uint64_t monitor_ran_ticks;
    uint64_t epoch_us;
    uint64_t trace_count;
    uint64_t trace_history[20];
    uint32_t entry_code[4];
    const struct snap_usblog_boot_profile *boot_profile;
#if SNAPBOOT_YOGA_USB_ROLE_TRACE
    const struct snap_usblog_usb_role_trace *usb_role_trace;
#endif
};

struct snap_usblog_result {
    int ok;
    int step;
    int rc;
    uint32_t slot;
    uint64_t seq;
    uint64_t ctrl_base;
    uint32_t vid_pid;
    uint32_t console_written;
    uint32_t pre_portsc[3][2];
    uint32_t post_portsc;
};

/* Write one 256 KiB log slot to the dedicated USB log partition.
 * `dma_buf` must be identity-mapped 4 KiB-aligned memory of at least
 * SNAP_USBLOG_DMA_BYTES (512 KiB). */
struct snap_usblog_result snap_usb_write_log(uint8_t *dma_buf, uint64_t dma_bytes,
                                             const struct snap_usblog_input *in);
