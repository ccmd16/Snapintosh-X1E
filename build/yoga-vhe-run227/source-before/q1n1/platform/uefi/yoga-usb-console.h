/* SPDX-License-Identifier: MIT */
#pragma once

#include "call-service.h"
#include "qcom-dwc3.h"
#if SNAPBOOT_YOGA_USB_ROLE_TRACE
#include "usb-msc-log.h"
#endif

/* X1E80100 USB1 SS1, wired to the front-left connector on Yoga Slim 7x.
 * See the Linux board DTS and gcc-x1e80100.c for the topology and clocks. */
#define YOGA_CDC_BASE UINT64_C(0x0a800000)
#define YOGA_CDC_QSCRATCH UINT64_C(0x0a8f8800)
#define YOGA_CDC_GCC_PAGE UINT64_C(0x001a1000)

enum yoga_cdc_status {
    YOGA_CDC_UNAVAILABLE, YOGA_CDC_CLOCKS_OFF, YOGA_CDC_WRONG_ROLE,
    YOGA_CDC_INIT_FAILED, YOGA_CDC_ACTIVE, YOGA_CDC_LOST, YOGA_CDC_STOPPED,
    YOGA_CDC_BAD_CORE,
};

enum {
    YOGA_CDC_START_REGS_VALID = 1u,
    YOGA_CDC_FIRST_ROLE_VALID = 2u,
    YOGA_CDC_FIRST_ROLE_SHIFT = 2,
    YOGA_CDC_RETRY_COUNT_SHIFT = 8,
};

struct yoga_usb_console {
    struct qdwc3 device;
    struct qdwc3_saved saved;
    uint64_t cursor, skipped, bytes_in, bytes_out, shell_cursor;
    uint64_t resets, disconnects;
    unsigned status, active, ready, shell_matched, shell_ready;
    int init_rc;
    uint32_t hs, ss;
    uint32_t start_gctl, start_gsnpsid, start_flags;
    uint64_t role_retry_due, role_retry_until;
    uint32_t first_role_flags, role_retries;
#if SNAPBOOT_YOGA_USB_ROLE_TRACE
    struct snap_usblog_usb_role_trace role_trace;
#endif
};

#if SNAPBOOT_YOGA_USB_ROLE_TRACE
void yoga_usb_console_sample_first_sync(struct yoga_usb_console *);
#endif
void yoga_usb_console_start(struct yoga_usb_console *, uint8_t *dma);
void yoga_usb_console_arm_role_retry(struct yoga_usb_console *, uint64_t now, uint64_t hz);
void yoga_usb_console_retry_role(struct yoga_usb_console *, uint8_t *dma, uint64_t now, uint64_t hz);
void yoga_usb_console_stop(struct yoga_usb_console *);
void yoga_usb_console_poll(struct yoga_usb_console *, struct q1n1_console_view *, int input_enabled);
