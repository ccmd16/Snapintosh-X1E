/* SPDX-License-Identifier: MIT */
#ifndef XNUBOOT_ACC_DIAG_H
#define XNUBOOT_ACC_DIAG_H

#include <stdint.h>

#define ACC_STOP_EVENT 34
#define ACC_STOP_PC UINT64_C(0xfffffe0009b9fb0c)
#define ACC_STOP_IPA UINT64_C(0x211e44040)
#define ACC_STOP_ESR UINT64_C(0x93da8005)
#define ACC_STOP_TAG UINT64_C(0x4143000000000000)
#define ACC_STOP_TAG_MASK UINT64_C(0xffff000000000000)
#define ACC_STOP_WRITTEN_MASK UINT64_C(0x3ff)
#define ACC_STOP_WRITTEN_SHIFT 32
#define ACC_STOP_RESTORED_SHIFT 42

#if SNAP_YOGA_ACC_WRITE_DIAG
#if SNAP_YOGA_ACC_RECORD_DIAG
#define ACC_WRITE_REPORT_OFFSET 0xfc00u
#define ACC_WRITE_REPORT_MAGIC UINT64_C(0x3254495257434341) /* ACCWRIT2 */
#define ACC_SEL38_WRITE_PC UINT64_C(0xfffffe0009b6e658)
#define ACC_SEL48_WRITE_PC UINT64_C(0xfffffe0009b6e664)
#else
#define ACC_WRITE_REPORT_OFFSET 0xfc40u
#define ACC_WRITE_REPORT_MAGIC UINT64_C(0x3154495257434341) /* ACCWRIT1 */
#endif

enum acc_boot_write_slot {
    ACC_WRITE_RESTORE, ACC_WRITE_SEL38, ACC_WRITE_SEL48, ACC_WRITE_COUNT,
};

struct acc_boot_write_diag {
    uint64_t magic;
    struct {
        uint64_t pc, lr;
#if SNAP_YOGA_ACC_RECORD_DIAG
        uint64_t record_va, base_va;
#endif
    } writes[ACC_WRITE_COUNT];
};

static inline void acc_boot_write_record(struct acc_boot_write_diag *diag,
                                         uint64_t ipa, uint64_t pc, uint64_t lr)
{
    unsigned slot;
    switch (ipa) {
    case ACC_STOP_IPA + 0xb8: slot = ACC_WRITE_RESTORE; break; /* +0xf8 */
    case ACC_STOP_IPA - 8: slot = ACC_WRITE_SEL38; break;
    case ACC_STOP_IPA + 8: slot = ACC_WRITE_SEL48; break;
    default: return;
    }
    diag->writes[slot].pc = pc;
    diag->writes[slot].lr = lr;
}

#if SNAP_YOGA_ACC_RECORD_DIAG
static inline void acc_boot_record_capture(struct acc_boot_write_diag *diag,
                                           uint64_t ipa, const uint64_t *frame)
{
    unsigned slot;
    switch (ipa) {
    case ACC_STOP_IPA - 8: slot = ACC_WRITE_SEL38; break;
    case ACC_STOP_IPA + 8: slot = ACC_WRITE_SEL48; break;
    default: return;
    }
    diag->writes[slot].record_va = frame[8];
    diag->writes[slot].base_va = frame[9];
}
#endif
#endif

/* Event trailer for this exact ACC refusal. Both adjacent selectors are
 * captured because the relation between the slots and the sample is unknown. */
static inline uint64_t acc_stop_encode(uint64_t restored, uint64_t written,
                                      uint64_t selector_38, uint64_t selector_48)
{
    if (restored > 1 || written > ACC_STOP_WRITTEN_MASK ||
        selector_38 > UINT16_MAX || selector_48 > UINT16_MAX)
        return 0;
    return ACC_STOP_TAG | (restored << ACC_STOP_RESTORED_SHIFT) |
           (written << ACC_STOP_WRITTEN_SHIFT) | (selector_38 << 16) | selector_48;
}

#endif
