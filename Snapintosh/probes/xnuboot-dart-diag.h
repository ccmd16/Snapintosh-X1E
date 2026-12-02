/* SPDX-License-Identifier: MIT */
#ifndef XNUBOOT_DART_DIAG_H
#define XNUBOOT_DART_DIAG_H

#include <stdint.h>

#define DART_POWERUP_SELECTOR UINT64_C(0x0000000300000005)
#define EV_DART_POWERUP_FAILED 61
/* Event a: matches:16, result:16, first policy:32. A policy wider than
 * 32 bits is invalid. Event b: first model base. Event c: INIT:32, powered:32. */
#define DART_POWERUP_MATCH_SHIFT 48
#define DART_POWERUP_RESULT_SHIFT 32
#define DART_POWERUP_INVALID_POLICY UINT32_MAX

#if SNAP_YOGA_APR_POWERUP_DIAG
#define DART_APR_ID 3
#define DART_APR_BASE UINT64_C(0x295020000)
#define DART_APR_DIAG_OFFSET 0xfc80u
#define DART_APR_DIAG_MAGIC UINT64_C(0x3147494452504144) /* DAPRDIG1 */
#define DART_APR_POWER_UNAVAILABLE UINT32_MAX

struct dart_apr_powerup_diag {
    uint64_t magic, pc;
    uint32_t tcr, ttbr, enabled, initialized, powered;
    uint32_t error, error_mask, error_streams;
    uint32_t pmgr_level, pmp_request, pmp_ack;
};
#endif

#endif
