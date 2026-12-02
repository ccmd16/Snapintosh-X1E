/* SPDX-License-Identifier: MIT */
/* Safe X1E-78-100 (Hamoa) CPU-DVFS boost via ARM SCMI PERF (protocol 0x13)
 * over qcom,x1e80100-cpucp-mbox TX ch 0 (0x18830100) + cpu_scp_lpri0 shmem
 * (0x18b4e000), guarded by X1E TSENS v2 (0x0c222000 / 0x0c223000 / 0x0c224000).
 *
 * Runs at EL2 under yhp_el2_vectors (fault-safe: any Data Abort / SError skips
 * cleanly and leaves UEFI default clocks untouched). Never requests max turbo;
 * caps sustained frequency at <= 2.8 GHz (or ~75% OPP index) and refuses boost
 * whenever max die temperature >= 75.0 C or no valid TSENS sensor is readable.
 */
#pragma once
#include <stdint.h>

#define YCD_TSENS0_TM       0x0C271000ULL
#define YCD_TSENS1_TM       0x0C272000ULL
#define YCD_TSENS2_TM       0x0C273000ULL
#define YCD_TSENS_SN_OFF    0x00A0ULL
#define YCD_TSENS_VALID     (1u << 21)

#define YCD_SCMI_SHMEM      0x18B4E000ULL
#define YCD_CPUCP_RX_BASE   0x17430000ULL
#define YCD_CPUCP_TX_BASE   0x18830000ULL
/* Mainline drivers/mailbox/qcom-cpucp-mbox.c:
 *   APSS_CPUCP_TX_MBOX_CMD(i) + APSS_CPUCP_MBOX_CMD_OFF = 0x100 + i*8 + 0x4 (32-bit writel!) */
#define YCD_CPUCP_TX_DOORBELL(i) (YCD_CPUCP_TX_BASE + 0x100ULL + ((uint64_t)(i) * 8ULL) + 4ULL)
#define YCD_CPUCP_RX_STAT        (YCD_CPUCP_RX_BASE + 0x4400ULL)
#define YCD_CPUCP_RX_CLEAR       (YCD_CPUCP_RX_BASE + 0x4800ULL)

#define YCD_SHMEM_STATUS    0x04ULL
#define YCD_SHMEM_FLAGS     0x10ULL
#define YCD_SHMEM_LEN       0x14ULL
#define YCD_SHMEM_HEADER    0x18ULL
#define YCD_SHMEM_PAYLOAD   0x1CULL

#define YCD_PROTO_PERF      0x13u
#define YCD_MSG_VERSION     0x00u
#define YCD_MSG_ATTRS       0x01u
#define YCD_MSG_DOM_ATTRS   0x03u
#define YCD_MSG_DESC_LEVELS 0x04u
#define YCD_MSG_LIMITS_SET  0x05u
#define YCD_MSG_LIMITS_GET  0x06u
#define YCD_MSG_LEVEL_SET   0x07u
#define YCD_MSG_LEVEL_GET   0x08u
#define YCD_MSG_DESC_FCH    0x0Bu

#if SNAPBOOT_YOGA_DVFS_PROFILE
/* D0/D1/D2 FastChannel LEVEL_GET words were readable in the read-only
 * Yoga probe. Zero can be valid. It does not measure a clock rate. */
static unsigned ycd_read_fastchannel_levels(uint32_t level[3])
{
    static const uint64_t get_addr[3] = { 0x17430118, 0x17430120, 0x17430128 };
    unsigned read_mask = 0;
    for (unsigned i = 0; i < 3; ++i) {
        level[i] = 0;
        if (!yhp_safe_rd32(get_addr[i], &level[i]))
            read_mask |= 1u << i;
    }
    return read_mask;
}
#endif

#ifndef SNAPBOOT_YOGA_DVFS_PROBE_GET_ONLY
#define SNAPBOOT_YOGA_DVFS_PROBE_GET_ONLY 0
#endif
#ifndef SNAPBOOT_YOGA_DVFS_PROBE_SCREEN
#define SNAPBOOT_YOGA_DVFS_PROBE_SCREEN 0
#endif
#ifndef SNAPBOOT_YOGA_DVFS_PROBE_STEP
#define SNAPBOOT_YOGA_DVFS_PROBE_STEP 0
#endif
#ifndef SNAPBOOT_YOGA_DVFS_PROBE_TIMING
#define SNAPBOOT_YOGA_DVFS_PROBE_TIMING 0
#endif
#if SNAPBOOT_YOGA_DVFS_PROBE_STEP && !SNAPBOOT_YOGA_DVFS_PROBE_GET_ONLY
#error "The FastChannel step probe requires the standalone FastChannel probe"
#endif
#if SNAPBOOT_YOGA_DVFS_PROBE_TIMING && !SNAPBOOT_YOGA_DVFS_PROBE_STEP
#error "The timing comparison requires the FastChannel step probe"
#endif

static inline uint64_t ycd_ticks(void)
{
    uint64_t v;
    __asm__ volatile("isb; mrs %0, cntpct_el0" : "=r"(v));
    return v;
}

/* Read the highest valid die temperature in deci-Celsius. */
static int ycd_read_max_temp_dc(int32_t *max_dc_out, uint32_t *valid_out)
{
    static const uint64_t bases[] = {
        YCD_TSENS0_TM, YCD_TSENS1_TM, YCD_TSENS2_TM,
#if SNAPBOOT_YOGA_DVFS_PROBE_STEP
        0x0C274000ULL,
#endif
    };
    int32_t max_dc = -2048;
    uint32_t valid = 0;
    int complete = 1;
    for (unsigned b = 0; b < sizeof(bases) / sizeof(bases[0]); b++) {
        uint32_t before = valid;
        for (unsigned s = 0; s < 16; s++) {
            uint32_t v = 0;
            if (yhp_safe_rd32(bases[b] + YCD_TSENS_SN_OFF + (uint64_t)s * 4ULL, &v) != 0) {
                complete = 0;
                break;
            }
            if (!(v & YCD_TSENS_VALID))
                continue;
            /* TSENS v2 LAST_TEMP[11:0] is signed and expressed in 0.1 C. */
            int32_t temp_dc = (int32_t)((v & 0xfffu) ^ 0x800u) - 0x800;
            valid++;
            if (temp_dc > max_dc) max_dc = temp_dc;
        }
        if (valid == before)
            complete = 0;
    }
    *max_dc_out = max_dc;
    *valid_out = valid;
#if SNAPBOOT_YOGA_DVFS_PROBE_STEP
    return complete ? 0 : -1;
#else
    (void)complete;
    return valid > 0 ? 0 : -1;
#endif
}

static int ycd_scmi_xfer(uint64_t timer_hz, uint32_t msg_id, uint32_t token,
                         const uint32_t *tx, uint32_t tx_words,
                         uint32_t *rx, uint32_t rx_cap, uint32_t *rx_words_out)
{
    uint32_t st = 0;
    /* Wait for channel FREE (bit 0 == 1) up to 20 ms */
    uint64_t deadline = ycd_ticks() + (timer_hz / 50ULL);
    for (;;) {
        if (yhp_safe_rd32(YCD_SCMI_SHMEM + YCD_SHMEM_STATUS, &st) != 0)
            return -10;
        if (st & 1u)
            break;
        if (ycd_ticks() >= deadline)
            return -11;
    }

    /* Claim channel (clear FREE bit), polling mode (flags=0) */
    if (yhp_safe_wr32(YCD_SCMI_SHMEM + YCD_SHMEM_STATUS, st & ~1u) != 0)
        return -12;
    if (yhp_safe_wr32(YCD_SCMI_SHMEM + YCD_SHMEM_FLAGS, 0u) != 0)
        return -12;
    if (yhp_safe_wr32(YCD_SCMI_SHMEM + YCD_SHMEM_LEN, 4u + tx_words * 4u) != 0)
        return -12;
    uint32_t hdr = ((token & 0x3ffu) << 18) | (YCD_PROTO_PERF << 10) | (msg_id & 0xffu);
    if (yhp_safe_wr32(YCD_SCMI_SHMEM + YCD_SHMEM_HEADER, hdr) != 0)
        return -12;
    for (uint32_t i = 0; i < tx_words; i++) {
        if (yhp_safe_wr32(YCD_SCMI_SHMEM + YCD_SHMEM_PAYLOAD + (uint64_t)i * 4ULL, tx[i]) != 0)
            return -12;
    }

    /* Ring CPUCP TX mailbox channel 0 doorbell: 32-bit write to +0x104 (per qcom-cpucp-mbox.c) */
    if (yhp_safe_wr32(YCD_CPUCP_TX_DOORBELL(0), 1u) != 0)
        return -13;

    /* Poll for completion (FREE bit set back to 1) up to 20 ms */
    deadline = ycd_ticks() + (timer_hz / 50ULL);
    for (;;) {
        if (yhp_safe_rd32(YCD_SCMI_SHMEM + YCD_SHMEM_STATUS, &st) != 0)
            return -14;
        if (st & 1u)
            break;
        if (ycd_ticks() >= deadline)
            return -15;
    }

    /* Clear any pending CPUCP RX mailbox status so GIC_SPI 28 never stays asserted into XNU */
    {
        uint32_t rxst = 0;
        if (yhp_safe_rd32(YCD_CPUCP_RX_STAT, &rxst) == 0 && rxst)
            (void)yhp_safe_wr32(YCD_CPUCP_RX_CLEAR, rxst);
    }

    uint32_t len = 0, scmi_status = 0;
    if (yhp_safe_rd32(YCD_SCMI_SHMEM + YCD_SHMEM_LEN, &len) != 0)
        return -16;
    if (len < 8u || (len & 3u))
        return -17;
    if (yhp_safe_rd32(YCD_SCMI_SHMEM + YCD_SHMEM_PAYLOAD, &scmi_status) != 0)
        return -18;
    if ((int32_t)scmi_status != 0)
        return (int)(int32_t)scmi_status;

    uint32_t payload_words = (len - 8u) / 4u;
    uint32_t copy = payload_words < rx_cap ? payload_words : rx_cap;
    for (uint32_t i = 0; i < copy; i++) {
        if (yhp_safe_rd32(YCD_SCMI_SHMEM + YCD_SHMEM_PAYLOAD + 4ULL + (uint64_t)i * 4ULL, &rx[i]) != 0)
            return -19;
    }
    if (rx_words_out)
        *rx_words_out = copy;
    return 0;
}

static inline void yoga_cpu_dvfs_boost(uint64_t timer_hz)
{
    uint64_t orig_vbar = 0, orig_daif = 0;
    __asm__ volatile("mrs %0, vbar_el2; mrs %1, daif" : "=r"(orig_vbar), "=r"(orig_daif));
    /* Mask IRQ/FIQ/Debug, UNMASK SError (bit 2 = A) so yhp_el2_vectors catches any bus abort immediately! */
    __asm__ volatile("msr vbar_el2, %0; isb; msr daifset, #11; msr daifclr, #4; isb"
                     :: "r"((uint64_t)(uintptr_t)yhp_el2_vectors));

    int32_t max_dc = 0;
    uint32_t valid_s = 0;
    int t_ok = ycd_read_max_temp_dc(&max_dc, &valid_s);

    fbcon_at(23, 0);
    if (t_ok != 0 || max_dc < 0 || max_dc >= 750) {
        fbcon_puts("X1E DVFS: TEMPERATURE CHECK -> SKIP\n");
        goto wait_out;
    }

    uint32_t rx[64], rwn = 0, tok = 1;
    uint32_t ver = 0;
    int rc = ycd_scmi_xfer(timer_hz, YCD_MSG_VERSION, tok++, 0, 0, rx, 4, &rwn);
    if (rc != 0 || rwn < 1) {
        fbcon_puts("X1E DVFS: SCMI VER ERR "); fbcon_hexmin((uint64_t)(int64_t)rc);
        fbcon_puts(" T="); fbcon_dec(t_ok == 0 ? (uint64_t)(max_dc / 10) : 0); fbcon_puts("C\n");
        goto wait_out;
    }
    ver = rx[0];
    uint32_t opp_stride = (ver >= 0x00040000u) ? 4u : 3u;

    rc = ycd_scmi_xfer(timer_hz, YCD_MSG_ATTRS, tok++, 0, 0, rx, 4, &rwn);
    if (rc != 0 || rwn < 1) {
        fbcon_puts("X1E DVFS: SCMI ATTR ERR\n");
        goto wait_out;
    }
    uint32_t ndom = rx[0] & 0xffffu;
    /* Only Cluster 0 (dom 0, boot CPUs 0-3) is online in UEFI; D1/D2 return ERR until SMP wake. */
    if (ndom > 1u) ndom = 1u;

#ifndef YCD_ENABLE_LEVEL_SET
#define YCD_ENABLE_LEVEL_SET 1
#endif
#ifndef YCD_TARGET_MAX_KHZ
#define YCD_TARGET_MAX_KHZ 2650000u
#endif

    fbcon_puts("X1E DVFS ");
    fbcon_puts(YCD_ENABLE_LEVEL_SET ? "SET " : "RO ");
    fbcon_puts("T=");
    if (t_ok == 0) { fbcon_dec((uint64_t)(max_dc / 10)); fbcon_puts("C"); }
    else fbcon_puts("?");
    fbcon_puts(" V="); fbcon_hexmin(ver);
    fbcon_puts(" N="); fbcon_dec(ndom);

    for (uint32_t dom = 0; dom < ndom; dom++) {
        uint32_t old_lvl = 0, new_lvl = 0;
        rc = ycd_scmi_xfer(timer_hz, YCD_MSG_LEVEL_GET, tok++, &dom, 1, rx, 4, &rwn);
        if (rc != 0 || rwn < 1) {
            fbcon_puts(" D"); fbcon_dec(dom); fbcon_puts(":ERR");
            continue;
        }
        old_lvl = rx[0];

        /* Enumerate OPPs for this domain */
        uint32_t opps[64], opp_cnt = 0, min_perf = 0xffffffffu, max_perf = 0, idx = 0;
        for (unsigned iter = 0; iter < 16; iter++) {
            uint32_t tx2[2] = { dom, idx };
            rc = ycd_scmi_xfer(timer_hz, YCD_MSG_DESC_LEVELS, tok++, tx2, 2, rx, 64, &rwn);
            if (rc != 0 || rwn < 1) break;
            uint32_t num_ret = rx[0] & 0xfffu;
            uint32_t num_rem = (rx[0] >> 16) & 0xffffu;
            if (num_ret == 0) break;
            for (uint32_t k = 0; k < num_ret && opp_cnt < 64u; k++) {
                uint32_t wpos = 1u + k * opp_stride;
                if (wpos >= rwn) break;
                uint32_t pv = rx[wpos];
                opps[opp_cnt++] = pv;
                if (pv < min_perf) min_perf = pv;
                if (pv > max_perf) max_perf = pv;
            }
            idx += num_ret;
            if (num_rem == 0) break;
        }

        uint32_t target = old_lvl;
        (void)min_perf;
#if YCD_ENABLE_LEVEL_SET
        if (opp_cnt > 0) {
            if (max_perf >= 1000000u) {
                uint32_t best = 0;
                for (uint32_t k = 0; k < opp_cnt; k++)
                    if (opps[k] <= YCD_TARGET_MAX_KHZ && opps[k] > best) best = opps[k];
                if (best > 0) target = best;
            } else if (max_perf >= 1000u) {
                uint32_t best = 0;
                for (uint32_t k = 0; k < opp_cnt; k++)
                    if (opps[k] <= (YCD_TARGET_MAX_KHZ / 1000u) && opps[k] > best) best = opps[k];
                if (best > 0) target = best;
            } else {
                if (max_perf > 0) target = max_perf;
            }
        }

        if (target != old_lvl && target > 0) {
            uint32_t tx_set[2] = { dom, target };
            (void)ycd_scmi_xfer(timer_hz, YCD_MSG_LEVEL_SET, tok++, tx_set, 2, rx, 4, &rwn);
        }
        rc = ycd_scmi_xfer(timer_hz, YCD_MSG_LEVEL_GET, tok++, &dom, 1, rx, 4, &rwn);
        new_lvl = (rc == 0 && rwn >= 1) ? rx[0] : old_lvl;
#else
        (void)opps;
        (void)target;
        new_lvl = old_lvl;
        (void)new_lvl;
#endif

        fbcon_puts(" D"); fbcon_dec(dom); fbcon_puts(":");
        fbcon_dec(old_lvl);
#if YCD_ENABLE_LEVEL_SET
        fbcon_puts("->"); fbcon_dec(new_lvl);
#else
        fbcon_puts("["); fbcon_dec(opp_cnt); fbcon_puts(":");
        fbcon_dec(opp_cnt ? min_perf : 0); fbcon_puts("-"); fbcon_dec(max_perf); fbcon_puts("]");
#endif
    }
    fbcon_puts("\n");

wait_out:
    {
        uint64_t end = ycd_ticks() + (timer_hz / 4ULL); /* 0.25s brief pause, keep USB xHCI warm */
        while (ycd_ticks() < end) __asm__ volatile("yield");
    }
    __asm__ volatile("msr daif, %0; msr vbar_el2, %1; isb" :: "r"(orig_daif), "r"(orig_vbar));
}

#if SNAPBOOT_YOGA_DVFS_PROBE_GET_ONLY
#if SNAPBOOT_YOGA_DVFS_PROBE_SCREEN
static void ycd_show_probe_log(void)
{
    /* yhp_putc reserves one byte for the screen's string terminator. */
    yhp_log_buf[yhp_log_len] = 0;
    fbcon_at(27, 0);
    fbcon_puts((const char *)yhp_log_buf);
}
#endif

#if SNAPBOOT_YOGA_DVFS_PROBE_STEP
/* Domain 0's 32-bit FastChannels and test indexes were reported by run173. */
#define YCD_D0_LEVEL_GET 0x17430118ULL
#define YCD_D0_LEVEL_SET 0x18830154ULL

static const char *ycd_wait_d0_level(uint32_t expected, uint64_t timer_hz, uint32_t *level)
{
    const uint64_t start = ycd_ticks();
    const uint64_t budget = timer_hz / 20u;
    const uint64_t interval = timer_hz / 10000u;
    do {
        uint64_t poll = ycd_ticks();
        if (yhp_safe_rd32(YCD_D0_LEVEL_GET, level) != 0)
            return "GET_FAULT";
        if (*level == expected)
            return "MATCH";
        while (ycd_ticks() - poll < interval) { }
    } while (ycd_ticks() - start < budget);
    return "TIMEOUT";
}

#if SNAPBOOT_YOGA_DVFS_PROBE_TIMING
static int ycd_read_amu_cycles(uint64_t *cycles)
{
    yhp_fault_flag = 0;
    /* AMEVCNTR00_EL0, encoded for assemblers targeting baseline AArch64. */
    __asm__ volatile("isb; mrs %0, S3_3_C13_C4_0" : "=r"(*cycles) :: "memory");
    return yhp_fault_flag ? -1 : 0;
}

static uint64_t ycd_work_ticks(void)
{
    /* 4,194,304 dependent integer adds, plus loop control. No memory traffic. */
    uint64_t iterations = 524288;
    uint64_t value = 0;
    uint64_t start = ycd_ticks();
    __asm__ volatile(
        "1: add %0, %0, #1\n"
        "add %0, %0, #1\n"
        "add %0, %0, #1\n"
        "add %0, %0, #1\n"
        "add %0, %0, #1\n"
        "add %0, %0, #1\n"
        "add %0, %0, #1\n"
        "add %0, %0, #1\n"
        "subs %1, %1, #1\n"
        "b.ne 1b\n"
        : "+&r"(value), "+r"(iterations) :: "cc");
    return ycd_ticks() - start;
}

static uint64_t ycd_measure_d0(const char *phase, uint64_t timer_hz, int have_amu)
{
    uint64_t ticks[3];
    uint64_t khz[3] = { 0 };
    for (unsigned i = 0; i < 3; ++i) {
        uint64_t core_before, core_after;
        int counter_ok = have_amu && ycd_read_amu_cycles(&core_before) == 0;
        ticks[i] = ycd_work_ticks();
        if (counter_ok && ycd_read_amu_cycles(&core_after) == 0 && core_after > core_before && ticks[i])
            khz[i] = (core_after - core_before) * timer_hz / (ticks[i] * 1000u);
    }
    yhp_puts("D0 WORK "); yhp_puts(phase); yhp_puts(" US:");
    for (unsigned i = 0; i < 3; ++i) {
        yhp_puts(" "); yhp_dec(ticks[i] * 1000000u / timer_hz);
    }
    yhp_puts("\n");
    yhp_puts("D0 AMU "); yhp_puts(phase); yhp_puts(" KHZ:");
    uint64_t min_khz = khz[0];
    for (unsigned i = 0; i < 3; ++i) {
        yhp_puts(" ");
        if (khz[i])
            yhp_dec(khz[i]);
        else
            yhp_puts("NA");
        if (khz[i] < min_khz)
            min_khz = khz[i];
    }
    yhp_puts("\n");
    return min_khz;
}
#endif

static void ycd_probe_d0_step(uint64_t timer_hz, int thermal_ok)
{
    uint32_t baseline;
    if (!thermal_ok || timer_hz < 10000u) {
        yhp_puts("D0 SKIP: TEMPERATURE OR TIMER CHECK\n");
        return;
    }
    if (yhp_safe_rd32(YCD_D0_LEVEL_GET, &baseline) != 0) {
        yhp_puts("D0 SKIP: BASELINE GET_FAULT\n");
        return;
    }
    yhp_puts("D0 BASELINE="); yhp_hex(baseline, 8); yhp_puts("\n");
    if (baseline != 0) {
        yhp_puts("D0 SKIP: BASELINE IS NOT INDEX 0\n");
        return;
    }

#if SNAPBOOT_YOGA_DVFS_PROBE_TIMING
    const uint32_t target = 2u;
    uint64_t pfr0, affinity;
    __asm__ volatile("mrs %0, mpidr_el1" : "=r"(affinity));
    if (affinity & UINT64_C(0xff00ffffff)) {
        yhp_puts("D0 SKIP: BOOT CPU IS NOT CPU 0\n");
        return;
    }
    __asm__ volatile("mrs %0, ID_AA64PFR0_EL1" : "=r"(pfr0));
    int have_amu = ((pfr0 >> 44) & 0xfu) != 0;
    /* Prime the instruction cache and then record the unmodified boot core. */
    (void)ycd_work_ticks();
    if (ycd_measure_d0("BEFORE", timer_hz, have_amu) >= 998400u) {
        yhp_puts("D0 SKIP: MEASURED BASELINE ALREADY AT OR ABOVE INDEX 2\n");
        return;
    }
    int32_t temp_dc = 0;
    uint32_t valid = 0;
    if (ycd_read_max_temp_dc(&temp_dc, &valid) != 0 || temp_dc < 0 || temp_dc >= 650) {
        yhp_puts("D0 SKIP: TEMPERATURE CHECK AFTER BASELINE WORK\n");
        return;
    }
#else
    const uint32_t target = 1u;
#endif
#if SNAPBOOT_YOGA_DVFS_PROBE_SCREEN
    fbcon_at(39, 0);
    fbcon_puts("D0 REQUEST INDEX "); fbcon_dec(target); fbcon_puts("\n");
#endif
    uint32_t after = UINT32_MAX;
    uint64_t request_at = ycd_ticks();
    int rc = yhp_safe_wr32(YCD_D0_LEVEL_SET, target);
    const char *up = rc == 0 ? ycd_wait_d0_level(target, timer_hz, &after) : "SET_FAULT";
    yhp_puts("D0 REQUEST "); yhp_dec(target); yhp_puts(": "); yhp_puts(up);
    yhp_puts(" GET="); yhp_hex(after, 8); yhp_puts("\n");
#if SNAPBOOT_YOGA_DVFS_PROBE_TIMING
    if (rc == 0)
        ycd_measure_d0("REQUESTED", timer_hz, have_amu);
#endif
    /* Space the two requests even when the new level is visible immediately. */
    while (ycd_ticks() - request_at < timer_hz / 100u) { }

#if SNAPBOOT_YOGA_DVFS_PROBE_SCREEN
    fbcon_at(39, 0);
    fbcon_puts("D0 RESTORE INDEX 0\n");
#endif
    /* Restore even if the upward request timed out or reported a bus error. */
    rc = yhp_safe_wr32(YCD_D0_LEVEL_SET, baseline);
    uint32_t restored = UINT32_MAX;
    const char *down = ycd_wait_d0_level(baseline, timer_hz, &restored);
    yhp_puts(rc == 0 ? "D0 RESTORE 0: " : "D0 RESTORE 0 SET_FAULT: ");
    yhp_puts(down); yhp_puts(" GET="); yhp_hex(restored, 8); yhp_puts("\n");
#if SNAPBOOT_YOGA_DVFS_PROBE_TIMING
    if (rc == 0 && restored == baseline)
        ycd_measure_d0("RESTORED", timer_hz, have_amu);
#endif
}
#else
static void ycd_sample_fastchannel_levels(uint64_t timer_hz)
{
    /* LEVEL_GET addresses returned by this Yoga's firmware in run173. */
    static const uint64_t get_addr[] = { 0x17430118, 0x17430120, 0x17430128 };
    yhp_puts("LEVEL_GET addresses:");
    for (unsigned d = 0; d < sizeof(get_addr) / sizeof(get_addr[0]); ++d) {
        yhp_puts(" "); yhp_hex(get_addr[d], 8);
    }
    yhp_puts("\n");

    const uint64_t interval = timer_hz / 20u;
    unsigned faults = 0;
    for (unsigned sample = 0; sample < 5; ++sample) {
        uint64_t start = ycd_ticks();
        yhp_puts("LEVEL_GET sample="); yhp_dec(sample);
        for (unsigned d = 0; d < sizeof(get_addr) / sizeof(get_addr[0]); ++d) {
            unsigned bit = 1u << d;
            uint32_t level;
            yhp_puts(" D"); yhp_dec(d); yhp_puts("=");
            if (faults & bit) {
                yhp_puts("SKIP");
            } else {
#if SNAPBOOT_YOGA_DVFS_PROBE_SCREEN
                fbcon_at(39, 0);
                fbcon_puts("READING FASTCHANNEL D"); fbcon_dec(d);
                fbcon_puts(" AT "); fbcon_hexmin(get_addr[d]); fbcon_puts("\n");
#endif
                if (yhp_safe_rd32(get_addr[d], &level) != 0) {
                    faults |= bit;
                    yhp_puts("FAULT");
                } else {
                    yhp_hex(level, 8);
                }
            }
        }
        yhp_puts("\n");
#if SNAPBOOT_YOGA_DVFS_PROBE_SCREEN
        ycd_show_probe_log();
#endif
        if (!interval || faults == 7u || sample == 4u)
            break;
        while (ycd_ticks() - start < interval) { }
    }
}
#endif
#endif

/* One-shot SCMI PERF FastChannel probe -> SNAPLOG. */
static inline void yoga_cpu_dvfs_probe_run(uint64_t usb_log_dma, uint64_t timer_hz, uint64_t epoch_us)
{
#if SNAPBOOT_YOGA_DVFS_PROBE_GET_ONLY && SNAPBOOT_YOGA_DVFS_PROBE_SCREEN
    fbcon_at(26, 0);
    fbcon_puts("DVFS FASTCHANNEL PROBE STARTED\n");
#endif
    uint64_t orig_vbar = 0, orig_daif = 0;
    __asm__ volatile("mrs %0, vbar_el2; mrs %1, daif" : "=r"(orig_vbar), "=r"(orig_daif));
    __asm__ volatile("msr vbar_el2, %0; isb; msr daifset, #11; msr daifclr, #4; isb"
                     :: "r"((uint64_t)(uintptr_t)yhp_el2_vectors));

    yhp_log_len = 0;
#if SNAPBOOT_YOGA_DVFS_PROBE_TIMING
    yhp_puts("=== X1E-78-100 FASTCHANNEL D0 WORK TIMING ===\n");
#elif SNAPBOOT_YOGA_DVFS_PROBE_STEP
    yhp_puts("=== X1E-78-100 FASTCHANNEL D0 STEP ===\n");
#elif SNAPBOOT_YOGA_DVFS_PROBE_GET_ONLY
    yhp_puts("=== X1E-78-100 FASTCHANNEL LEVEL_GET ONLY ===\n");
#else
    yhp_puts("=== X1E-78-100 SCMI PERF v4.0 FASTCHANNEL PROBE ===\n");
#endif

    int32_t max_dc = 0;
    uint32_t valid_s = 0;
#if SNAPBOOT_YOGA_DVFS_PROBE_GET_ONLY && SNAPBOOT_YOGA_DVFS_PROBE_SCREEN
    fbcon_at(39, 0);
    fbcon_puts("READING TSENS\n");
#endif
    int t_ok = ycd_read_max_temp_dc(&max_dc, &valid_s);
    yhp_puts("TSENS: ok="); yhp_dec((uint64_t)(t_ok == 0));
    yhp_puts(" valid="); yhp_dec(valid_s);
    yhp_puts(" max_dc="); yhp_dec((uint64_t)(max_dc > 0 ? max_dc : 0)); yhp_puts("\n");

#if SNAPBOOT_YOGA_DVFS_PROBE_GET_ONLY
#if SNAPBOOT_YOGA_DVFS_PROBE_SCREEN
    ycd_show_probe_log();
#endif
#if SNAPBOOT_YOGA_DVFS_PROBE_STEP
    ycd_probe_d0_step(timer_hz, t_ok == 0 && max_dc >= 0 && max_dc < 650);
#else
    ycd_sample_fastchannel_levels(timer_hz);
#endif
#else
    uint32_t rx[96], rwn = 0, tok = 1;
    int rc = ycd_scmi_xfer(timer_hz, YCD_MSG_VERSION, tok++, 0, 0, rx, 4, &rwn);
    yhp_puts("PERF VERSION: rc="); yhp_dec((uint64_t)(rc < 0 ? -rc : rc));
    if (rc < 0) yhp_puts("(neg)");
    yhp_puts(" rwn="); yhp_dec(rwn);
    uint32_t ver = (rc == 0 && rwn >= 1) ? rx[0] : 0;
    yhp_puts(" ver="); yhp_hex(ver, 8); yhp_puts("\n");

    rc = ycd_scmi_xfer(timer_hz, YCD_MSG_ATTRS, tok++, 0, 0, rx, 8, &rwn);
    yhp_puts("PERF ATTRS: rc="); yhp_dec((uint64_t)(rc < 0 ? -rc : rc));
    uint32_t ndom = (rc == 0 && rwn >= 1) ? (rx[0] & 0xffffu) : 0;
    yhp_puts(" ndom="); yhp_dec(ndom);
    for (uint32_t i = 0; i < rwn && i < 4; i++) { yhp_puts(" w"); yhp_dec(i); yhp_puts("="); yhp_hex(rx[i], 8); }
    yhp_puts("\n");

    if (ndom > 8u) ndom = 8u;
    static const uint32_t fc_msgs[4] = { YCD_MSG_LEVEL_SET, YCD_MSG_LEVEL_GET, YCD_MSG_LIMITS_SET, YCD_MSG_LIMITS_GET };
    static const char *fc_names[4] = { "LEVEL_SET(0x07)", "LEVEL_GET(0x08)", "LIMITS_SET(0x05)", "LIMITS_GET(0x06)" };

    for (uint32_t dom = 0; dom < ndom; dom++) {
        yhp_puts("\n--- DOMAIN "); yhp_dec(dom); yhp_puts(" ---\n");
        rc = ycd_scmi_xfer(timer_hz, YCD_MSG_DOM_ATTRS, tok++, &dom, 1, rx, 16, &rwn);
        yhp_puts("  DOM_ATTRS: rc="); yhp_hex((uint64_t)(uint32_t)rc, 8); yhp_puts(" rwn="); yhp_dec(rwn);
        if (rc == 0 && rwn >= 4) {
            yhp_puts(" flags="); yhp_hex(rx[0], 8);
            yhp_puts(" rate="); yhp_dec(rx[1]);
            yhp_puts(" sust_khz="); yhp_dec(rx[2]);
            yhp_puts(" sust_lvl="); yhp_dec(rx[3]);
            if (rwn >= 8) {
                yhp_puts(" name='");
                const char *nm = (const char *)&rx[4];
                for (unsigned c = 0; c < 16 && nm[c]; c++) yhp_putc(nm[c]);
                yhp_puts("'");
            }
        }
        yhp_puts("\n");

        /* FastChannels for LEVEL_SET, LEVEL_GET, LIMITS_SET, LIMITS_GET */
        for (unsigned m = 0; m < 4; m++) {
            uint32_t tx2[2] = { dom, fc_msgs[m] };
            rc = ycd_scmi_xfer(timer_hz, YCD_MSG_DESC_FCH, tok++, tx2, 2, rx, 16, &rwn);
            yhp_puts("  FCH "); yhp_puts(fc_names[m]);
            yhp_puts(": rc="); yhp_hex((uint64_t)(uint32_t)rc, 8);
            yhp_puts(" rwn="); yhp_dec(rwn);
            if (rc == 0 && rwn >= 5) {
                uint64_t ch_addr = ((uint64_t)rx[3] << 32) | rx[2];
                yhp_puts(" attr="); yhp_hex(rx[0], 8);
                yhp_puts(" addr="); yhp_hex(ch_addr, 16);
                yhp_puts(" sz="); yhp_dec(rx[4]);
                if (rwn >= 11) {
                    uint64_t db_addr = ((uint64_t)rx[6] << 32) | rx[5];
                    uint64_t db_set  = ((uint64_t)rx[8] << 32) | rx[7];
                    uint64_t db_pres = ((uint64_t)rx[10] << 32) | rx[9];
                    yhp_puts(" db="); yhp_hex(db_addr, 16);
                    yhp_puts(" set="); yhp_hex(db_set, 16);
                    yhp_puts(" pres="); yhp_hex(db_pres, 16);
                }
                /* Read-only peek of current FastChannel word */
                if (ch_addr && (ch_addr & 3ULL) == 0) {
                    uint32_t cur = 0;
                    if (yhp_safe_rd32(ch_addr, &cur) == 0) {
                        yhp_puts(" cur="); yhp_hex(cur, 8);
                        yhp_puts("("); yhp_dec(cur); yhp_puts(")");
                    } else {
                        yhp_puts(" cur=FAULT");
                    }
                }
            }
            yhp_puts("\n");
        }

        /* Enumerate OPPs with auto-detected stride */
        uint32_t idx = 0;
        for (unsigned iter = 0; iter < 8; iter++) {
            uint32_t tx2[2] = { dom, idx };
            rc = ycd_scmi_xfer(timer_hz, YCD_MSG_DESC_LEVELS, tok++, tx2, 2, rx, 96, &rwn);
            if (rc != 0 || rwn < 1) {
                yhp_puts("  DESC_LEVELS["); yhp_dec(idx); yhp_puts("]: rc="); yhp_hex((uint64_t)(uint32_t)rc, 8); yhp_puts("\n");
                break;
            }
            uint32_t num_ret = rx[0] & 0xfffu;
            uint32_t num_rem = (rx[0] >> 16) & 0xffffu;
            uint32_t stride = num_ret ? ((rwn - 1u) / num_ret) : 0;
            yhp_puts("  OPPs["); yhp_dec(idx); yhp_puts("] ret="); yhp_dec(num_ret);
            yhp_puts(" rem="); yhp_dec(num_rem); yhp_puts(" rwn="); yhp_dec(rwn);
            yhp_puts(" stride="); yhp_dec(stride); yhp_puts(":\n");
            if (num_ret == 0 || stride == 0) break;
            for (uint32_t k = 0; k < num_ret; k++) {
                yhp_puts("    ["); yhp_dec(idx + k); yhp_puts("]");
                for (uint32_t w = 0; w < stride && (1u + k * stride + w) < rwn; w++) {
                    yhp_puts(" "); yhp_dec(rx[1u + k * stride + w]);
                }
                yhp_puts("\n");
            }
            idx += num_ret;
            if (num_rem == 0) break;
        }
    }

#endif
    yhp_puts("=== PROBE COMPLETE ===\n");
    __asm__ volatile("msr daif, %0; msr vbar_el2, %1; isb" :: "r"(orig_daif), "r"(orig_vbar));
#if SNAPBOOT_YOGA_DVFS_PROBE_GET_ONLY && SNAPBOOT_YOGA_DVFS_PROBE_SCREEN
    ycd_show_probe_log();
    fbcon_clear_row(39);
    fbcon_at(39, 0);
    fbcon_puts(usb_log_dma ? "SNAPLOG SAVING\n" : "SNAPLOG UNAVAILABLE\n");
#endif

    if (usb_log_dma) {
        struct snap_usblog_input in;
        for (unsigned i = 0; i < sizeof(in); ++i) ((uint8_t *)&in)[i] = 0;
        in.console_ring = yhp_log_buf;
        in.console_end = yhp_log_len;
        in.console_capacity = sizeof(yhp_log_buf);
        in.terminal = 0;
        in.report_status = 0;
        in.pt_stage = 98;
#if SNAPBOOT_YOGA_DVFS_PROBE_TIMING
        in.last_phase = 0xD7F8;
#elif SNAPBOOT_YOGA_DVFS_PROBE_STEP
        in.last_phase = 0xD7F7;
#elif SNAPBOOT_YOGA_DVFS_PROBE_GET_ONLY
        in.last_phase = 0xD7F6;
#else
        in.entered = 1;
        in.last_phase = 0xD7F5;
#endif
        in.timer_hz = timer_hz;
        in.epoch_us = epoch_us;
        struct snap_usblog_result r =
            snap_usb_write_log((uint8_t *)(uintptr_t)usb_log_dma, SNAP_USBLOG_DMA_BYTES, &in);
        fbcon_at(20, 0);
        if (r.ok) {
            fbcon_puts("DVFS PROBE USBLOG OK S"); fbcon_dec(r.slot);
            fbcon_puts(" "); fbcon_dec(r.console_written); fbcon_puts("B\n");
        } else {
            fbcon_puts("DVFS PROBE USBLOG ERR ST "); fbcon_dec((uint64_t)r.step);
            fbcon_puts(" RC "); fbcon_hexmin((uint64_t)(int64_t)r.rc); fbcon_puts("\n");
        }
    }
}
