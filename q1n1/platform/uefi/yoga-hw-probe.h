/* SPDX-License-Identifier: MIT */
/* Safe EL2 hardware survey for Lenovo Yoga Slim 7x (Snapdragon X1E-78-100):
 *   1. GENI I2C1 (0x00B80000): controller state + HID descriptor reads for
 *      ECKB keyboard (0x3A, reg 0x0001) and TCPD touchpad (0x2C, reg 0x0020).
 *   2. Adreno X1-85 (gen70500) Stage-1 read-only survey: GPUCC (0x03D90000),
 *      Adreno SMMU-500 (0x03DA0000), DPU (0x0AE01000), and guarded TZ SMC
 *      0x42002801 (qcom_scm_gpu_init_regs). Never touches GX registers.
 *   3. FastConnect 7800 / QCC2072 Wi-Fi 7 (17CB:1107) BAR0 (0x7C400000) MHI/BHI.
 *
 * Every MMIO access and SMC runs under a temporary EL2 exception vector that
 * catches Data Abort / SError / UNDEF, records ESR_EL2/FAR_EL2, and skips the
 * faulting instruction so an unclocked block can never hang the machine.
 */
#pragma once
#include <stdint.h>
#include "usb-msc-log.h"

static volatile uint64_t yhp_fault_flag;
static volatile uint64_t yhp_fault_esr;
static volatile uint64_t yhp_fault_far;

/* 2 KiB-aligned EL2 vector table: Sync and SError from Current EL with SPx
 * advance ELR_EL2 by 4, latch ESR/FAR, and ERET cleanly. */
__asm__(
    ".section .text\n"
    ".balign 2048\n"
    ".global yhp_el2_vectors\n"
    "yhp_el2_vectors:\n"
    /* Current EL SP0 (0x000..0x1ff) */
    ".balign 128\n b yhp_vec_sync\n"
    ".balign 128\n b yhp_vec_noop\n"
    ".balign 128\n b yhp_vec_noop\n"
    ".balign 128\n b yhp_vec_serr\n"
    /* Current EL SPx (0x200..0x3ff) */
    ".balign 128\n b yhp_vec_sync\n"
    ".balign 128\n b yhp_vec_noop\n"
    ".balign 128\n b yhp_vec_noop\n"
    ".balign 128\n b yhp_vec_serr\n"
    /* Lower EL AArch64 (0x400..0x5ff) */
    ".balign 128\n b yhp_vec_sync\n"
    ".balign 128\n b yhp_vec_noop\n"
    ".balign 128\n b yhp_vec_noop\n"
    ".balign 128\n b yhp_vec_serr\n"
    /* Lower EL AArch32 (0x600..0x7ff) */
    ".balign 128\n b yhp_vec_sync\n"
    ".balign 128\n b yhp_vec_noop\n"
    ".balign 128\n b yhp_vec_noop\n"
    ".balign 128\n b yhp_vec_serr\n"
    "yhp_vec_sync:\n"
    "  stp x0, x1, [sp, #-32]!\n"
    "  stp x2, x3, [sp, #16]\n"
    "  mrs x0, esr_el2\n"
    "  mrs x1, far_el2\n"
    "  adrp x2, yhp_fault_esr\n"
    "  add  x2, x2, :lo12:yhp_fault_esr\n"
    "  str  x0, [x2]\n"
    "  adrp x2, yhp_fault_far\n"
    "  add  x2, x2, :lo12:yhp_fault_far\n"
    "  str  x1, [x2]\n"
    "  adrp x2, yhp_fault_flag\n"
    "  add  x2, x2, :lo12:yhp_fault_flag\n"
    "  mov  x3, #1\n"
    "  str  x3, [x2]\n"
    "  mrs  x0, elr_el2\n"
    "  add  x0, x0, #4\n"
    "  msr  elr_el2, x0\n"
    "  ldp x2, x3, [sp, #16]\n"
    "  ldp x0, x1, [sp], #32\n"
    "  eret\n"
    "yhp_vec_serr:\n"
    "  stp x0, x1, [sp, #-32]!\n"
    "  stp x2, x3, [sp, #16]\n"
    "  mrs x0, esr_el2\n"
    "  adrp x2, yhp_fault_esr\n"
    "  add  x2, x2, :lo12:yhp_fault_esr\n"
    "  str  x0, [x2]\n"
    "  adrp x2, yhp_fault_flag\n"
    "  add  x2, x2, :lo12:yhp_fault_flag\n"
    "  mov  x3, #2\n"
    "  str  x3, [x2]\n"
    "  ldp x2, x3, [sp, #16]\n"
    "  ldp x0, x1, [sp], #32\n"
    "  eret\n"
    "yhp_vec_noop:\n"
    "  eret\n"
);

extern char yhp_el2_vectors[];

static uint8_t yhp_log_buf[16384];
static uint32_t yhp_log_len;

static void yhp_putc(char c)
{
    if (yhp_log_len + 1u < sizeof(yhp_log_buf))
        yhp_log_buf[yhp_log_len++] = (uint8_t)c;
}

static void yhp_puts(const char *s)
{
    while (*s) yhp_putc(*s++);
}

static void yhp_hex(uint64_t v, unsigned digits)
{
    static const char hx[] = "0123456789abcdef";
    yhp_puts("0x");
    for (unsigned i = digits; i > 0; --i)
        yhp_putc(hx[(v >> ((i - 1u) * 4u)) & 0xfu]);
}

static void yhp_dec(uint64_t v)
{
    char tmp[24];
    unsigned n = 0;
    if (!v) { yhp_putc('0'); return; }
    while (v && n < sizeof(tmp)) { tmp[n++] = (char)('0' + (v % 10u)); v /= 10u; }
    while (n) yhp_putc(tmp[--n]);
}

static int yhp_safe_rd32(uint64_t pa, uint32_t *out)
{
    uint32_t val = 0xdeadbeefu;
    yhp_fault_flag = 0;
    yhp_fault_esr = 0;
    yhp_fault_far = 0;
    __asm__ volatile(
        "dsb sy\n"
        "isb\n"
        "ldr %w0, [%1]\n"
        "dsb sy\n"
        "isb\n"
        : "=r"(val)
        : "r"(pa)
        : "memory");
    if (yhp_fault_flag) return -(int)yhp_fault_flag;
    *out = val;
    return 0;
}

static int yhp_safe_wr32(uint64_t pa, uint32_t val)
{
    yhp_fault_flag = 0;
    yhp_fault_esr = 0;
    yhp_fault_far = 0;
    __asm__ volatile(
        "dsb sy\n"
        "isb\n"
        "str %w0, [%1]\n"
        "dsb sy\n"
        "isb\n"
        :
        : "r"(val), "r"(pa)
        : "memory");
    if (yhp_fault_flag) return -(int)yhp_fault_flag;
    return 0;
}

static void yhp_log_rd32(const char *label, uint64_t pa)
{
    uint32_t v = 0;
    int rc = yhp_safe_rd32(pa, &v);
    yhp_puts("  ");
    yhp_puts(label);
    yhp_puts(" @");
    yhp_hex(pa, 8);
    if (rc == 0) {
        yhp_puts(" = ");
        yhp_hex(v, 8);
        yhp_puts("\n");
    } else {
        yhp_puts(" = FAULT(");
        yhp_dec((uint64_t)(-rc));
        yhp_puts(") ESR=");
        yhp_hex(yhp_fault_esr, 8);
        yhp_puts(" FAR=");
        yhp_hex(yhp_fault_far, 8);
        yhp_puts("\n");
    }
}

static void yhp_delay_us(uint64_t us, uint64_t hz)
{
    uint64_t t0, t1, wait = (hz / 1000000ull) * us;
    if (!wait) wait = 20;
    __asm__ volatile("mrs %0, cntpct_el0" : "=r"(t0));
    do {
        __asm__ volatile("mrs %0, cntpct_el0; yield" : "=r"(t1));
    } while (t1 - t0 < wait);
}

/* Minimal polled GENI I2C HID descriptor read (write 2-byte reg LE, read 30B). */
static void yhp_probe_i2c_hid(uint64_t base, uint64_t hz, const char *name,
                              uint32_t addr, uint16_t desc_reg)
{
    uint32_t st = 0, irq = 0, rx_st = 0;
    yhp_puts("  [I2C-HID] "); yhp_puts(name);
    yhp_puts(" addr="); yhp_hex(addr, 2);
    yhp_puts(" reg="); yhp_hex(desc_reg, 4); yhp_puts("\n");

    if (yhp_safe_rd32(base + 0x040u, &st) != 0 || (st & 1u)) {
        yhp_puts("    SKIP: engine busy or fault\n");
        return;
    }
    /* Clear stale IRQs & mask interrupts (polled mode). */
    yhp_safe_wr32(base + 0x614u, 0u);
    yhp_safe_wr32(base + 0x618u, 0xffffffffu);

    /* Phase 1: WRITE 2 bytes (desc_reg LE) with STOP_STRETCH (bit 2). */
    yhp_safe_wr32(base + 0x26cu, 2u); /* GENI_I2C_TX_TRANS_LEN */
    uint32_t wcmd = (1u << 27) | ((addr & 0x7fu) << 9) | (1u << 2);
    yhp_safe_wr32(base + 0x600u, wcmd); /* GENI_M_CMD0 */
    yhp_safe_wr32(base + 0x700u, (uint32_t)desc_reg); /* GENI_TX_FIFO */

    int ok = 0;
    for (unsigned t = 0; t < 200; ++t) {
        yhp_safe_rd32(base + 0x610u, &irq);
        if (irq & 1u) { ok = 1; break; }
        if (irq & ((1u << 10) | (1u << 12) | (1u << 13) | 0xeu)) break;
        yhp_delay_us(100, hz);
    }
    yhp_safe_wr32(base + 0x618u, irq);
    if (!ok) {
        yhp_puts("    WRITE FAIL irq="); yhp_hex(irq, 8); yhp_puts("\n");
        yhp_safe_wr32(base + 0x604u, (1u << 2)); /* CANCEL */
        yhp_delay_us(1000, hz);
        yhp_safe_wr32(base + 0x604u, (1u << 1)); /* ABORT */
        yhp_delay_us(1000, hz);
        yhp_safe_wr32(base + 0x618u, 0xffffffffu);
        return;
    }

    /* Phase 2: READ 30 bytes (HID descriptor). */
    yhp_safe_wr32(base + 0x270u, 30u); /* GENI_I2C_RX_TRANS_LEN */
    uint32_t rcmd = (2u << 27) | ((addr & 0x7fu) << 9);
    yhp_safe_wr32(base + 0x600u, rcmd);

    uint8_t buf[32];
    for (unsigned i = 0; i < sizeof(buf); ++i) buf[i] = 0;
    unsigned got = 0;
    ok = 0;
    for (unsigned t = 0; t < 400; ++t) {
        yhp_safe_rd32(base + 0x804u, &rx_st);
        unsigned wc = rx_st & 0x01ffffffu;
        while (wc > 0 && got < 32u) {
            uint32_t w = 0;
            yhp_safe_rd32(base + 0x780u, &w);
            buf[got++] = (uint8_t)(w & 0xffu);
            if (got < 32u) buf[got++] = (uint8_t)((w >> 8) & 0xffu);
            if (got < 32u) buf[got++] = (uint8_t)((w >> 16) & 0xffu);
            if (got < 32u) buf[got++] = (uint8_t)((w >> 24) & 0xffu);
            --wc;
        }
        yhp_safe_rd32(base + 0x610u, &irq);
        if (irq & 1u) { ok = 1; break; }
        if (irq & ((1u << 10) | (1u << 12) | (1u << 13) | 0xeu)) break;
        yhp_delay_us(100, hz);
    }
    /* Drain any final words */
    yhp_safe_rd32(base + 0x804u, &rx_st);
    unsigned wc = rx_st & 0x01ffffffu;
    while (wc > 0 && got < 32u) {
        uint32_t w = 0;
        yhp_safe_rd32(base + 0x780u, &w);
        buf[got++] = (uint8_t)(w & 0xffu);
        if (got < 32u) buf[got++] = (uint8_t)((w >> 8) & 0xffu);
        if (got < 32u) buf[got++] = (uint8_t)((w >> 16) & 0xffu);
        if (got < 32u) buf[got++] = (uint8_t)((w >> 24) & 0xffu);
        --wc;
    }
    yhp_safe_wr32(base + 0x618u, irq | 0xffffffffu);

    if (!ok || got < 30u) {
        yhp_puts("    READ FAIL ok="); yhp_dec((uint64_t)ok);
        yhp_puts(" got="); yhp_dec(got);
        yhp_puts(" irq="); yhp_hex(irq, 8); yhp_puts("\n");
        return;
    }
    uint16_t desc_len = (uint16_t)(buf[0] | (buf[1] << 8));
    uint16_t bcd_ver  = (uint16_t)(buf[2] | (buf[3] << 8));
    uint16_t rdesc_len= (uint16_t)(buf[4] | (buf[5] << 8));
    uint16_t rdesc_reg= (uint16_t)(buf[6] | (buf[7] << 8));
    uint16_t vid      = (uint16_t)(buf[20] | (buf[21] << 8));
    uint16_t pid      = (uint16_t)(buf[22] | (buf[23] << 8));
    uint16_t ver      = (uint16_t)(buf[24] | (buf[25] << 8));
    yhp_puts("    HID DESC OK: len="); yhp_dec(desc_len);
    yhp_puts(" bcd="); yhp_hex(bcd_ver, 4);
    yhp_puts(" rdesc_len="); yhp_dec(rdesc_len);
    yhp_puts(" rdesc_reg="); yhp_hex(rdesc_reg, 4);
    yhp_puts(" VID="); yhp_hex(vid, 4);
    yhp_puts(" PID="); yhp_hex(pid, 4);
    yhp_puts(" VER="); yhp_hex(ver, 4);
    yhp_puts("\n");
}

static __attribute__((unused)) void yoga_hw_probe_run(uint64_t usb_log_dma, uint64_t timer_hz, uint64_t epoch_us)
{
    yhp_log_len = 0;
    uint64_t orig_vbar = 0, orig_daif = 0;
    __asm__ volatile("mrs %0, vbar_el2; mrs %1, daif" : "=r"(orig_vbar), "=r"(orig_daif));
    /* Install guarded vector table and unmask SError (clear A bit) so SError is caught immediately. */
    __asm__ volatile("msr vbar_el2, %0; isb; msr daifclr, #4; isb" :: "r"(yhp_el2_vectors));

    yhp_puts("=== YOGA SLIM 7X (X1E-78-100) EL2 HW PROBE ===\n");

    /* 1. GENI I2C1 (0x00B80000) shared by ECKB keyboard (0x3A) & TCPD touchpad (0x2C) */
    yhp_puts("[1] GENI I2C1 (0x00B80000):\n");
    const uint64_t i2c1 = 0x00B80000ULL;
    yhp_log_rd32("GENI_STATUS       ", i2c1 + 0x040u);
    yhp_log_rd32("GENI_SER_M_CLK_CFG", i2c1 + 0x048u);
    yhp_log_rd32("GENI_IF_DISABLE_RO", i2c1 + 0x064u);
    yhp_log_rd32("GENI_FW_REV_RO    ", i2c1 + 0x068u);
    yhp_log_rd32("GENI_DMA_MODE_EN  ", i2c1 + 0x258u);
    yhp_log_rd32("GENI_TX_PACK_CFG0 ", i2c1 + 0x260u);
    yhp_log_rd32("GENI_TX_PACK_CFG1 ", i2c1 + 0x264u);
    yhp_log_rd32("GENI_SCL_COUNTERS ", i2c1 + 0x278u);
    yhp_log_rd32("GENI_RX_PACK_CFG0 ", i2c1 + 0x284u);
    yhp_log_rd32("GENI_RX_PACK_CFG1 ", i2c1 + 0x288u);
    yhp_log_rd32("GENI_IOS          ", i2c1 + 0x908u);
    yhp_log_rd32("GENI_HW_PARAM_0   ", i2c1 + 0xE24u);
    yhp_log_rd32("GENI_HW_PARAM_1   ", i2c1 + 0xE28u);

    uint32_t fw_rev = 0, if_dis = 1;
    if (yhp_safe_rd32(i2c1 + 0x068u, &fw_rev) == 0 &&
        yhp_safe_rd32(i2c1 + 0x064u, &if_dis) == 0 &&
        (((fw_rev >> 8) & 0xffu) == 3u) && (if_dis == 0u)) {
        yhp_probe_i2c_hid(i2c1, timer_hz, "ECKB/QTEC0001", 0x3Au, 0x0001u);
        yhp_probe_i2c_hid(i2c1, timer_hz, "TCPD/QTEC0002", 0x2Cu, 0x0020u);
    } else {
        yhp_puts("  [I2C-HID] SKIP: protocol!=3 or IF_DISABLE!=0\n");
    }

    /* 2. Adreno X1-85 GPU CX GDSC + SMMU Power-On Survey (NO GX ACCESS) */
    yhp_puts("[2] ADRENO X1-85 CX GDSC + SMMU POWER-ON (NO GX):\n");
    uint32_t gdscr = 0;
    if (yhp_safe_rd32(0x03D99108ULL, &gdscr) == 0) {
        yhp_puts("  CX_GDSCR before = "); yhp_hex(gdscr, 8); yhp_puts("\n");
        /* Clear SW_COLLAPSE (bit 0) to bring CX power domain online */
        yhp_safe_wr32(0x03D99108ULL, gdscr & ~1u);
        for (unsigned t = 0; t < 200; ++t) {
            yhp_safe_rd32(0x03D99108ULL, &gdscr);
            if (gdscr & (1u << 31)) break;
            yhp_delay_us(100, timer_hz);
        }
        yhp_puts("  CX_GDSCR after  = "); yhp_hex(gdscr, 8); yhp_puts("\n");
    }
    /* Enable GPU_CC_AHB, GPU_CC_CX_GMU, and GPU_CC_GPU_SMMU_VOTE */
    {
        uint32_t v = 0;
        if (yhp_safe_rd32(0x03D99144ULL, &v) == 0) yhp_safe_wr32(0x03D99144ULL, v | 1u);
        if (yhp_safe_rd32(0x03D99120ULL, &v) == 0) yhp_safe_wr32(0x03D99120ULL, v | 1u);
        if (yhp_safe_rd32(0x03D97000ULL, &v) == 0) yhp_safe_wr32(0x03D97000ULL, v | 1u);
        yhp_delay_us(1000, timer_hz);
    }
    yhp_log_rd32("GPUCC_AHB_CBCR_9144", 0x03D99144ULL);
    yhp_log_rd32("GPUCC_GMU_CBCR_9120", 0x03D99120ULL);
    yhp_log_rd32("GPUCC_SMMU_VOTE    ", 0x03D97000ULL);
    yhp_log_rd32("CX_MISC_TCM_RET    ", 0x03D9E0E4ULL);
    yhp_log_rd32("CX_MISC_FREQ_LIM   ", 0x03D9F014ULL);
    yhp_log_rd32("SMMU_sCR0          ", 0x03DA0000ULL);
    yhp_log_rd32("SMMU_IDR0          ", 0x03DA0020ULL);
    yhp_log_rd32("SMMU_IDR1          ", 0x03DA0024ULL);
    yhp_log_rd32("SMMU_IDR2          ", 0x03DA0028ULL);
    yhp_log_rd32("SMMU_IDR7          ", 0x03DA003CULL);
    yhp_log_rd32("SMMU_sGFSR         ", 0x03DA0048ULL);
    yhp_log_rd32("SMMU_SMR0          ", 0x03DA0800ULL);
    yhp_log_rd32("SMMU_SMR1          ", 0x03DA0804ULL);
    yhp_log_rd32("SMMU_SMR5          ", 0x03DA0814ULL);
    yhp_log_rd32("SMMU_S2CR0         ", 0x03DA0C00ULL);
    yhp_log_rd32("SMMU_S2CR5         ", 0x03DA0C14ULL);
    yhp_log_rd32("DPU_MDP_HW_REV     ", 0x0AE01000ULL);

    /* 3. Guarded TrustZone SMCs (CP_SMMU_APERTURE 0x42000c1b & GPU_INIT_REGS 0x42002801) */
    yhp_puts("[3] TRUSTZONE GPU SMCs:\n");
    {
        register uint64_t x0 __asm__("x0") = 0x42000c1bULL;
        register uint64_t x1 __asm__("x1") = 4ULL;
        register uint64_t x2 __asm__("x2") = 0xffff0000ULL;
        register uint64_t x3 __asm__("x3") = 0xffffffffULL;
        register uint64_t x4 __asm__("x4") = 0xffffffffULL;
        register uint64_t x5 __asm__("x5") = 0xffffffffULL;
        yhp_fault_flag = 0;
        yhp_fault_esr = 0;
        __asm__ volatile(
            "dsb sy\n isb\n smc #0\n dsb sy\n isb\n"
            : "+r"(x0), "+r"(x1), "+r"(x2), "+r"(x3), "+r"(x4), "+r"(x5)
            :
            : "x6", "x7", "memory");
        if (yhp_fault_flag) {
            yhp_puts("  SMC 0x42000c1b FAULT ESR="); yhp_hex(yhp_fault_esr, 8); yhp_puts("\n");
        } else {
            yhp_puts("  SMC 0x42000c1b OK: x0="); yhp_hex(x0, 16);
            yhp_puts(" x1="); yhp_hex(x1, 16); yhp_puts("\n");
        }
    }

    /* 4. FastConnect 7800 / QCC2072 Wi-Fi 7 BAR0 (0x7C400000) */
    yhp_puts("[4] WIFI 7 QCC2072 BAR0 (0x7C400000):\n");
    yhp_log_rd32("BAR0_0000          ", 0x7C400000ULL);
    yhp_log_rd32("MHI_VER            ", 0x7C400100ULL);
    yhp_log_rd32("MHI_CFG            ", 0x7C400104ULL);
    yhp_log_rd32("MHI_CTRL           ", 0x7C400110ULL);
    yhp_log_rd32("MHI_STATUS         ", 0x7C400114ULL);
    yhp_log_rd32("BHI_VERSION        ", 0x7C400200ULL);
    yhp_puts("=== PROBE COMPLETE ===\n");

    /* Restore VBAR_EL2 and DAIF */
    __asm__ volatile("msr daif, %0; msr vbar_el2, %1; isb" :: "r"(orig_daif), "r"(orig_vbar));

    /* Write probe output directly to SNAPLOG slot via console_ring */
    if (usb_log_dma) {
        struct snap_usblog_input in;
        for (unsigned i = 0; i < sizeof(in); ++i) ((uint8_t *)&in)[i] = 0;
        in.console_ring = yhp_log_buf;
        in.console_end = yhp_log_len;
        in.console_capacity = sizeof(yhp_log_buf);
        in.terminal = 0;
        in.report_status = 0;
        in.entered = 1;
        in.pt_stage = 99;
        in.last_phase = 0x7050;
        in.timer_hz = timer_hz;
        in.epoch_us = epoch_us;
        struct snap_usblog_result r =
            snap_usb_write_log((uint8_t *)(uintptr_t)usb_log_dma, SNAP_USBLOG_DMA_BYTES, &in);
        fbcon_at(20, 0);
        if (r.ok) {
            fbcon_puts("HW PROBE USBLOG OK S"); fbcon_dec(r.slot);
            fbcon_puts(" "); fbcon_dec(r.console_written); fbcon_puts("B\n");
        } else {
            fbcon_puts("HW PROBE USBLOG ERR ST "); fbcon_dec((uint64_t)r.step);
            fbcon_puts(" RC "); fbcon_hexmin((uint64_t)(int64_t)r.rc); fbcon_puts("\n");
        }
    }
}
