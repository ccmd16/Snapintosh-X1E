/* SPDX-License-Identifier: MIT */
/* Adreno X1-85 (gen70500 / a7xx) EL2 SQE bring-up + CP_MEM_WRITE fence +
 * hardware 2D engine (CP_BLIT) RGB gradient Hello Triangle onto the 3K OLED framebuffer.
 * Runs while GMU OOB GPU_SET holds GX powered on.
 */
#pragma once
#include <stdint.h>
#include "yoga-gen70500-sqe-fw.h"

/* Arena offsets for GPU CB0 (all within 32 MiB arena) */
#define YGPU_ARENA_CB0_TABLES_OFF  0x00080000u  /* 512 KiB CB0 LPAE tables */
#define YGPU_ARENA_SQE_OFF         0x01200000u  /* 128 KiB SQE microcode */
#define YGPU_ARENA_RB0_OFF         0x01220000u  /* 32 KiB Ringbuffer 0 (8192 dwords) */
#define YGPU_ARENA_MEMPTRS_OFF     0x01228000u  /* 4 KiB RPTR shadow + fences */
#define YGPU_ARENA_TRAP_OFF        0x01229000u  /* 4 KiB UCHE trap / dummy */
#define YGPU_ARENA_RT_OFF          0x01300000u  /* 1 MiB offscreen 2D RT */

/* GPU CB0 Virtual Addresses (32-bit VA space, T0SZ=32) */
#define YGPU_CB0_SQE_VA            0x00010000u
#define YGPU_CB0_RB0_VA            0x00040000u
#define YGPU_CB0_MEMPTRS_VA        0x00050000u
#define YGPU_CB0_TRAP_VA           0x00060000u
#define YGPU_CB0_RT_VA             0x00100000u
#define YGPU_CB0_FB_VA             0x10000000u

#define YGPU_RB0_DWORDS            8192u

/* A7xx (gen70500) GX register dword offsets (0x03D00000 + 4*dw) */
#define YA7_RBBM_GBIF_QOS          0x00011u
#define YA7_RBBM_GBIF_HALT         0x00016u
#define YA7_RBBM_HANG_INT_CNTL     0x0001Fu
#define YA7_RBBM_INT_CLEAR_CMD     0x00037u
#define YA7_RBBM_INT_0_MASK        0x00038u
#define YA7_RBBM_INT_0_STATUS      0x00201u
#define YA7_RBBM_STATUS            0x00210u
#define YA7_RBBM_PERFCTR_CNTL      0x00500u
#define YA7_RBBM_BUSY_MASKED       0x0050Bu
#define YA7_CP_RB_BASE             0x00800u
#define YA7_CP_RB_CNTL             0x00802u
#define YA7_CP_RB_RPTR_ADDR        0x00804u
#define YA7_CP_RB_RPTR             0x00806u
#define YA7_CP_RB_WPTR             0x00807u
#define YA7_CP_SQE_CNTL            0x00808u
#define YA7_CP_HW_FAULT            0x00821u
#define YA7_CP_INTR_STATUS         0x00823u
#define YA7_CP_SQE_INSTR_BASE      0x00830u
#define YA7_CP_APRIV_CNTL          0x00844u
#define YA7_CP_AHB_CNTL            0x0098Du
#define YA7_CP_BV_RB_RPTR_ADDR     0x00A98u
#define YA7_CP_BV_APRIV_CNTL       0x00AD0u
#define YA7_CP_LPAC_APRIV_CNTL     0x00B31u
#define YA7_UCHE_WRITE_THRU_BASE   0x00E07u
#define YA7_UCHE_TRAP_BASE         0x00E09u
#define YA7_UCHE_GMEM_MIN          0x00E0Bu
#define YA7_UCHE_GMEM_MAX          0x00E0Du
#define YA7_UCHE_CACHE_WAYS        0x00E17u
#define YA7_UCHE_CLIENT_PF         0x00E19u
#define YA7_UCHE_GBIF_GX_CFG       0x00E3Au
#define YA7_UCHE_CMDQ_CFG          0x00E3Cu
#define YA7_GBIF_HALT              0x03C45u
#define YA7_RBBM_SECVID_TRUST      0x0F400u
#define YA7_RBBM_TSB_BASE          0x0F800u
#define YA7_RBBM_TSB_SIZE          0x0F802u
#define YA7_RBBM_TSB_CNTL          0x0F803u

/* A7xx 2D Engine (A2D) register dword offsets */
#define YA7_GRAS_A2D_BLT_CNTL      0x08400u
#define YA7_GRAS_A2D_DEST_TL       0x08405u
#define YA7_GRAS_A2D_DEST_BR       0x08406u
#define YA7_RB_A2D_BLT_CNTL        0x08C00u
#define YA7_RB_A2D_PIXEL_CNTL      0x08C01u
#define YA7_RB_A2D_DST_INFO        0x08C17u
#define YA7_RB_A2D_DST_BASE        0x08C18u
#define YA7_RB_A2D_DST_PITCH       0x08C1Au
#define YA7_RB_A2D_CLEAR_DW0       0x08C2Cu
#define YA7_SP_A2D_OUTPUT_INFO     0x0A9BFu
#define YA7_TPL1_A2D_BLT_CNTL      0x0B2D2u

/* PM4 Type-7 opcodes */
#define YPM4_THREAD_CONTROL        23u
#define YPM4_WAIT_FOR_IDLE         38u
#define YPM4_BLIT                  44u
#define YPM4_MEM_WRITE             61u
#define YPM4_ME_INIT               72u
#define YPM4_SET_MARKER            101u

static inline uint32_t ypm4_odd_parity(uint32_t v)
{
    return (~(uint32_t)__builtin_popcount(v)) & 1u;
}

static inline uint32_t ypm4_pkt4(uint32_t reg_dw, uint32_t cnt)
{
    return 0x40000000u | (cnt & 0x7Fu) | (ypm4_odd_parity(cnt) << 7) |
           ((reg_dw & 0x3FFFFu) << 8) | (ypm4_odd_parity(reg_dw) << 27);
}

static inline uint32_t ypm4_pkt7(uint32_t op, uint32_t cnt)
{
    return 0x70000000u | (cnt & 0x7FFFu) | (ypm4_odd_parity(cnt) << 15) |
           ((op & 0x7Fu) << 16) | (ypm4_odd_parity(op) << 23);
}

static inline void ygpu_wr64(uint32_t dw, uint64_t val)
{
    yhp_safe_wr32(YGPU_GMU_REG(dw), (uint32_t)(val & 0xFFFFFFFFu));
    yhp_safe_wr32(YGPU_GMU_REG(dw + 1u), (uint32_t)(val >> 32));
}

static inline void yrb_put(volatile uint32_t *rb, uint32_t *wptr, uint32_t val)
{
    rb[*wptr] = val;
    *wptr = (*wptr + 1u) & (YGPU_RB0_DWORDS - 1u);
}

static void yrb_flush(uint64_t rb_pa, uint32_t wptr)
{
    ygpu_dc_civac(rb_pa, YGPU_RB0_DWORDS * 4u);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_CP_RB_WPTR), wptr);
}

static int yrb_wait_fence(uint64_t fence_pa, uint32_t want, uint64_t timer_hz, const char *tag)
{
    uint32_t got = 0;
    for (unsigned t = 0; t < 400; ++t) {
        got = ygpu_load32_clean(fence_pa);
        if (got == want) {
            yhp_puts("  "); yhp_puts(tag); yhp_puts(": FENCE OK (");
            yhp_hex(got, 8); yhp_puts(")\n");
            return 0;
        }
        yhp_delay_us(1000, timer_hz);
    }
    uint32_t rptr = 0, wptr = 0, rbbm = 0, rint = 0, hwf = 0, fsr = 0;
    yhp_safe_rd32(YGPU_GMU_REG(YA7_CP_RB_RPTR), &rptr);
    yhp_safe_rd32(YGPU_GMU_REG(YA7_CP_RB_WPTR), &wptr);
    yhp_safe_rd32(YGPU_GMU_REG(YA7_RBBM_STATUS), &rbbm);
    yhp_safe_rd32(YGPU_GMU_REG(YA7_RBBM_INT_0_STATUS), &rint);
    yhp_safe_rd32(YGPU_GMU_REG(YA7_CP_HW_FAULT), &hwf);
    yhp_safe_rd32(YGPU_SMMU_CB(0) + 0x058u, &fsr);
    yhp_puts("  "); yhp_puts(tag); yhp_puts(": TIMEOUT got="); yhp_hex(got, 8);
    yhp_puts(" rptr="); yhp_dec(rptr); yhp_puts("/"); yhp_dec(wptr);
    yhp_puts(" RBBM="); yhp_hex(rbbm, 8); yhp_puts(" INT="); yhp_hex(rint, 8);
    yhp_puts(" HWF="); yhp_hex(hwf, 8); yhp_puts(" CB0_FSR="); yhp_hex(fsr, 8); yhp_puts("\n");
    return -1;
}

static void yrb_emit_a2d_setup(volatile uint32_t *rb, uint32_t *wptr, uint64_t dst_va, uint32_t pitch)
{
    /* FMT6_8_8_8_8_UNORM = 48, TILE6_LINEAR = 0, WXYZ (BGRA8) = 1, R2D_UNORM8 = 0 */
    const uint32_t blt_cntl = (1u << 7) | (48u << 8) | (0xFu << 20);
    const uint32_t dst_info = 48u | (0u << 8) | (1u << 10);

    yrb_put(rb, wptr, ypm4_pkt7(YPM4_SET_MARKER, 1u));
    yrb_put(rb, wptr, 12u); /* RM6_BLIT2DSCALE */

    yrb_put(rb, wptr, ypm4_pkt4(YA7_RB_A2D_BLT_CNTL, 2u));
    yrb_put(rb, wptr, blt_cntl);
    yrb_put(rb, wptr, 0u); /* PIXEL_OP_DISABLED */

    yrb_put(rb, wptr, ypm4_pkt4(YA7_GRAS_A2D_BLT_CNTL, 1u));
    yrb_put(rb, wptr, blt_cntl);

    yrb_put(rb, wptr, ypm4_pkt4(YA7_TPL1_A2D_BLT_CNTL, 1u));
    yrb_put(rb, wptr, (1u << 29)); /* A6XX_TEX_2D */

    yrb_put(rb, wptr, ypm4_pkt4(YA7_SP_A2D_OUTPUT_INFO, 1u));
    yrb_put(rb, wptr, (48u << 3) | (0xFu << 12));

    yrb_put(rb, wptr, ypm4_pkt4(YA7_RB_A2D_DST_INFO, 4u));
    yrb_put(rb, wptr, dst_info);
    yrb_put(rb, wptr, (uint32_t)(dst_va & 0xFFFFFFFFu));
    yrb_put(rb, wptr, (uint32_t)(dst_va >> 32));
    yrb_put(rb, wptr, pitch);
}

static void yrb_emit_a2d_rect(volatile uint32_t *rb, uint32_t *wptr,
                              uint32_t x0, uint32_t y0, uint32_t x1, uint32_t y1,
                              uint32_t r, uint32_t g, uint32_t b, uint32_t a)
{
    yrb_put(rb, wptr, ypm4_pkt4(YA7_GRAS_A2D_DEST_TL, 2u));
    yrb_put(rb, wptr, (x0 & 0x3FFFu) | ((y0 & 0x3FFFu) << 16));
    yrb_put(rb, wptr, (x1 & 0x3FFFu) | ((y1 & 0x3FFFu) << 16));

    yrb_put(rb, wptr, ypm4_pkt4(YA7_RB_A2D_CLEAR_DW0, 4u));
    yrb_put(rb, wptr, r & 0xFFu);
    yrb_put(rb, wptr, g & 0xFFu);
    yrb_put(rb, wptr, b & 0xFFu);
    yrb_put(rb, wptr, a & 0xFFu);

    yrb_put(rb, wptr, ypm4_pkt7(YPM4_BLIT, 1u));
    yrb_put(rb, wptr, 3u); /* BLIT_OP_SCALE */
}

/* Forward declarations from yoga-gpu-stage3.h */
struct ygpu_pt;
static uint64_t ygpu_pt_alloc(struct ygpu_pt *pt);
static int ygpu_pt_map(struct ygpu_pt *pt, uint32_t va, uint64_t pa, uint32_t size, uint64_t attrs);
static void ygpu_smmu_tlbi(unsigned cb, uint64_t timer_hz);

struct ygpu_adopt_info {
    int ok;
    uint64_t arena_base, arena_size;
    uint64_t cb0_ttbr0, cb0_tcr, cb0_sctlr;
    uint64_t ring_pa, ring_dwords, ring_wptr;
    uint64_t fence_pa, fence_va;
};

static void yoga_gpu_sqe_and_render_run(uint64_t arena_pa, uint64_t timer_hz,
                                        uint64_t fb_base, uint64_t fb_bytes,
                                        uint32_t fb_width, uint32_t fb_height, uint32_t fb_stride,
                                        struct ygpu_adopt_info *adopt)
{
    yhp_puts("[S4C] SMMU CB0 (SID 0,1) + A7XX HW_INIT + SQE + FENCE:\n");

    const uint64_t sqe_pa     = arena_pa + YGPU_ARENA_SQE_OFF;
    const uint64_t rb0_pa     = arena_pa + YGPU_ARENA_RB0_OFF;
    const uint64_t memptrs_pa = arena_pa + YGPU_ARENA_MEMPTRS_OFF;
    const uint64_t trap_pa    = arena_pa + YGPU_ARENA_TRAP_OFF;
    const uint64_t rt_pa      = arena_pa + YGPU_ARENA_RT_OFF;

    /* Copy gen70500_sqe.fw (skip 4-byte header dword per adreno_fw_create_bo!) */
    ygpu_memzero(sqe_pa, 0x20000u);
    for (uint32_t i = 4u; i < YGPU_GEN70500_SQE_FW_LEN; ++i)
        ((volatile uint8_t *)(uintptr_t)sqe_pa)[i - 4u] = ygpu_gen70500_sqe_fw[i];
    ygpu_dc_civac(sqe_pa, 0x20000u);
    ygpu_memzero(rb0_pa, YGPU_RB0_DWORDS * 4u);
    ygpu_memzero(memptrs_pa, 0x1000u);
    ygpu_memzero(trap_pa, 0x1000u);
    ygpu_memzero(rt_pa, 0x10000u);

    /* Build CB0 LPAE page tables */
    struct ygpu_pt pt0;
    pt0.pool_pa = arena_pa + YGPU_ARENA_CB0_TABLES_OFF;
    pt0.used    = 0;
    pt0.limit   = 512u * 1024u;
    pt0.root_pa = ygpu_pt_alloc(&pt0);

    const uint64_t priv_rw   = (1ULL << 11) | (1ULL << 10) | (2ULL << 8);
    const uint64_t unpriv_rw = priv_rw | (1ULL << 6);
    const uint64_t unpriv_ro = unpriv_rw | (1ULL << 7);
    int rc0 = 0;
    /* ARMv8 LPAE: privileged instruction fetch (SQE) faults with PXN on unpriv_rw (run142 CB0_FSR=0x408);
     * map SQE firmware UNPRIV_RO and RB0/memptrs PRIV_RW (matching a16gpu_stage3.py). */
    rc0 |= ygpu_pt_map(&pt0, YGPU_CB0_SQE_VA,     sqe_pa,     0x20000u, unpriv_ro);
    rc0 |= ygpu_pt_map(&pt0, YGPU_CB0_RB0_VA,     rb0_pa,     0x08000u, priv_rw);
    rc0 |= ygpu_pt_map(&pt0, YGPU_CB0_MEMPTRS_VA, memptrs_pa, 0x01000u, priv_rw);
    rc0 |= ygpu_pt_map(&pt0, YGPU_CB0_TRAP_VA,    trap_pa,    0x01000u, unpriv_rw);
    rc0 |= ygpu_pt_map(&pt0, YGPU_CB0_RT_VA,      rt_pa,      0x10000u, unpriv_rw);

    int fb_mapped = 0;
    uint32_t fb_pitch = fb_stride * 4u;
    if (!adopt && fb_base && fb_bytes && fb_width >= 800u && fb_height >= 600u && fb_pitch >= fb_width * 4u) {
        uint64_t fb_lo = fb_base & ~0xFFFULL;
        uint32_t fb_sz = (uint32_t)(((fb_base - fb_lo) + fb_bytes + 0xFFFULL) & ~0xFFFULL);
        if (fb_sz <= 0x02000000u && ygpu_pt_map(&pt0, YGPU_CB0_FB_VA, fb_lo, fb_sz, unpriv_rw) == 0)
            fb_mapped = 1;
    }
    ygpu_dc_civac(pt0.pool_pa, pt0.used);
    yhp_puts("  CB0 tables rc="); yhp_dec((uint64_t)(rc0 != 0));
    yhp_puts(" used="); yhp_dec(pt0.used); yhp_puts("B fb_map="); yhp_dec((uint64_t)fb_mapped); yhp_puts("\n");

    /* Program SMMU CB0 & route SID 0 and SID 1 -> CB0 */
    const uint64_t cb0 = YGPU_SMMU_CB(0);
    yhp_safe_wr32(YGPU_SMMU_S2CR(0), 2u << 16);
    yhp_safe_wr32(YGPU_SMMU_SMR(0), 0u);
    yhp_safe_wr32(YGPU_SMMU_S2CR(1), 2u << 16);
    yhp_safe_wr32(YGPU_SMMU_SMR(1), 0u);
    yhp_safe_wr32(cb0 + 0x000u, 0u);
    yhp_safe_wr32(cb0 + 0x004u, (3u << 8) | 3u);
    yhp_safe_wr32(YGPU_SMMU_CBA2R(0), 1u);
    yhp_safe_wr32(YGPU_SMMU_CBAR(0), (1u << 16) | (0xFu << 12) | (3u << 8));
    yhp_safe_wr32(cb0 + 0x010u, 2u | (7u << 15) | (1u << 4));
    /* T0SZ=30 (16 GiB VA window) when adopting for ADRENO_VA_WIDE=1; T0SZ=32 for standalone probe. */
    yhp_safe_wr32(cb0 + 0x030u, (2u << 12) | (adopt ? 30u : 32u) | (1u << 23));
    yhp_safe_wr32(cb0 + 0x020u, (uint32_t)(pt0.root_pa & 0xFFFFFFFFu));
    yhp_safe_wr32(cb0 + 0x024u, (uint32_t)(pt0.root_pa >> 32));
    yhp_safe_wr32(cb0 + 0x028u, 0u);
    yhp_safe_wr32(cb0 + 0x02Cu, 0u);
    yhp_safe_wr32(cb0 + 0x038u, 0xF404FF44u);
    yhp_safe_wr32(cb0 + 0x03Cu, 0u);
    yhp_safe_wr32(cb0 + 0x058u, 0xFFFFFFFFu);
    yhp_safe_wr32(cb0 + 0x000u, (1u<<0)|(1u<<1)|(1u<<2)|(1u<<5)|(1u<<6)|(1u<<8)|(1u<<12));
    ygpu_smmu_tlbi(0u, timer_hz);
    yhp_safe_wr32(YGPU_SMMU_S2CR(0), 0u);
    yhp_safe_wr32(YGPU_SMMU_SMR(0), (1u << 31) | 0u);
    yhp_safe_wr32(YGPU_SMMU_S2CR(1), 0u);
    yhp_safe_wr32(YGPU_SMMU_SMR(1), (1u << 31) | 1u);

    /* Minimal A7xx hw_init (matches upstream Linux a6xx_gpu.c hw_init) */
    uint32_t tmp = 0;
    yhp_safe_wr32(YGPU_GMU_REG(YA7_GBIF_HALT), 0u);
    yhp_safe_rd32(YGPU_GMU_REG(YA7_GBIF_HALT), &tmp);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_RBBM_GBIF_HALT), 0u);
    yhp_safe_rd32(YGPU_GMU_REG(YA7_RBBM_GBIF_HALT), &tmp);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_RBBM_TSB_CNTL), 0u);
    ygpu_wr64(YA7_RBBM_TSB_BASE, 0ULL);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_RBBM_TSB_SIZE), 0u);

    yhp_safe_wr32(YGPU_GMU_REG(YA7_RBBM_GBIF_QOS), 0x02120212u);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_UCHE_GBIF_GX_CFG), 0x010240E0u);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_RBBM_BUSY_MASKED), 0xFFFFFFFFu);
    ygpu_wr64(YA7_UCHE_TRAP_BASE, YGPU_CB0_TRAP_VA);
    ygpu_wr64(YA7_UCHE_WRITE_THRU_BASE, YGPU_CB0_TRAP_VA);
    ygpu_wr64(YA7_UCHE_GMEM_MIN, 0x01000000ULL);
    ygpu_wr64(YA7_UCHE_GMEM_MAX, 0x012FFFFFULL);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_UCHE_CACHE_WAYS), 1u << 23);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_CP_AHB_CNTL), 1u);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_RBBM_PERFCTR_CNTL), 1u);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_RBBM_HANG_INT_CNTL), (1u << 30) | 0x00CFFFFFu);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_UCHE_CLIENT_PF), (1u << 7) | 1u);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_UCHE_CMDQ_CFG), (6u<<16)|(6u<<12)|(9u<<8)|(1u<<3)|(1u<<2)|2u);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_CP_APRIV_CNTL), 0x6Fu);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_CP_BV_APRIV_CNTL), 0x0Fu);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_CP_LPAC_APRIV_CNTL), 0x0Fu);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_RBBM_INT_CLEAR_CMD), 0xFFFFFFFFu);

    /* Configure SQE microcode + RB0 + RPTR shadows, then start SQE */
    ygpu_wr64(YA7_CP_SQE_INSTR_BASE, YGPU_CB0_SQE_VA);
    ygpu_wr64(YA7_CP_RB_BASE, YGPU_CB0_RB0_VA);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_CP_RB_CNTL), 12u | (2u << 8)); /* 32 KiB ring, 4-dw blk */
    ygpu_wr64(YA7_CP_RB_RPTR_ADDR, YGPU_CB0_MEMPTRS_VA);
    ygpu_wr64(YA7_CP_BV_RB_RPTR_ADDR, YGPU_CB0_MEMPTRS_VA + 8u);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_CP_SQE_CNTL), 1u);

    volatile uint32_t *rb = (volatile uint32_t *)(uintptr_t)rb0_pa;
    uint32_t wptr = 0;

    /* a7xx_cp_init (without BIT(8) pwrup list) + CP_MEM_WRITE fence0 */
    yrb_put(rb, &wptr, ypm4_pkt7(YPM4_THREAD_CONTROL, 1u));
    yrb_put(rb, &wptr, 1u << 27);
    yrb_put(rb, &wptr, ypm4_pkt7(YPM4_ME_INIT, 7u));
    yrb_put(rb, &wptr, (1u<<0)|(1u<<1)|(1u<<3)|(1u<<6));
    yrb_put(rb, &wptr, 0x00000003u);
    yrb_put(rb, &wptr, 0x20000000u);
    yrb_put(rb, &wptr, 0x00000002u);
    yrb_put(rb, &wptr, 0u);
    yrb_put(rb, &wptr, 0u);
    yrb_put(rb, &wptr, 1u << 31);

    yrb_put(rb, &wptr, ypm4_pkt7(YPM4_MEM_WRITE, 3u));
    yrb_put(rb, &wptr, YGPU_CB0_MEMPTRS_VA + 0x10u);
    yrb_put(rb, &wptr, 0u);
    yrb_put(rb, &wptr, 0xDEADBEEFu);
    yrb_put(rb, &wptr, ypm4_pkt7(YPM4_WAIT_FOR_IDLE, 0u));
    yrb_flush(rb0_pa, wptr);

    if (yrb_wait_fence(memptrs_pa + 0x10u, 0xDEADBEEFu, timer_hz, "SQE ME_INIT+FENCE0") != 0) {
        fbcon_at(19, 0); fbcon_puts("GPU SQE FENCE0 TIMEOUT");
        goto quiesce_cb0;
    }
    fbcon_at(19, 0); fbcon_puts("GPU SQE FENCE0 OK!    ");

    /* Drop secure mode (guarded, harmless if TZ blocks) */
    yhp_safe_wr32(YGPU_GMU_REG(YA7_RBBM_SECVID_TRUST), 0u);

    if (adopt) {
        /* EL2 adoption handoff: leave GMU/GX/CB0/SQE live & idle with CP_RB_WPTR == CP_RB_RPTR == wptr. */
        uint32_t t0_lo = 0, t0_hi = 0, tcr = 0, sctlr = 0, cur_wptr = 0, cur_rptr = 0;
        yhp_safe_rd32(cb0 + 0x020u, &t0_lo);
        yhp_safe_rd32(cb0 + 0x024u, &t0_hi);
        yhp_safe_rd32(cb0 + 0x030u, &tcr);
        yhp_safe_rd32(cb0 + 0x000u, &sctlr);
        yhp_safe_rd32(YGPU_GMU_REG(YA7_CP_RB_WPTR), &cur_wptr);
        yhp_safe_rd32(YGPU_GMU_REG(YA7_CP_RB_RPTR), &cur_rptr);
        if (cur_wptr == wptr && cur_rptr == wptr && (sctlr & 1u)) {
            *(volatile uint32_t *)(uintptr_t)(memptrs_pa + 0x80u) = 0u;
            ygpu_dc_civac(memptrs_pa + 0x80u, 64u);
            adopt->arena_base  = arena_pa;
            adopt->arena_size  = 32ULL << 20;
            adopt->cb0_ttbr0   = (uint64_t)t0_lo | ((uint64_t)t0_hi << 32);
            adopt->cb0_tcr     = tcr;
            adopt->cb0_sctlr   = sctlr;
            adopt->ring_pa     = rb0_pa;
            adopt->ring_dwords = YGPU_RB0_DWORDS;
            adopt->ring_wptr   = wptr;
            adopt->fence_pa    = memptrs_pa + 0x80u;
            adopt->fence_va    = YGPU_CB0_MEMPTRS_VA + 0x80u;
            adopt->ok          = 1;
            return;
        }
        goto quiesce_cb0;
    }

    /* [S4D] Test 1: 2D Engine solid clear 64x64 BGRA8 into arena RT + readback verify */
    yhp_puts("[S4D] A7XX 2D ENGINE ARENA VERIFY + 3K OLED RGB TRIANGLE:\n");
    yrb_emit_a2d_setup(rb, &wptr, YGPU_CB0_RT_VA, 64u * 4u);
    yrb_emit_a2d_rect(rb, &wptr, 0u, 0u, 63u, 63u, 0xEEu, 0x88u, 0x22u, 0xFFu);
    yrb_put(rb, &wptr, ypm4_pkt7(YPM4_WAIT_FOR_IDLE, 0u));
    yrb_put(rb, &wptr, ypm4_pkt7(YPM4_MEM_WRITE, 3u));
    yrb_put(rb, &wptr, YGPU_CB0_MEMPTRS_VA + 0x14u);
    yrb_put(rb, &wptr, 0u);
    yrb_put(rb, &wptr, 0x11223344u);
    yrb_flush(rb0_pa, wptr);

    if (yrb_wait_fence(memptrs_pa + 0x14u, 0x11223344u, timer_hz, "2D ARENA CLEAR") == 0) {
        uint32_t px0 = ygpu_load32_clean(rt_pa);
        uint32_t pxm = ygpu_load32_clean(rt_pa + (31u * 64u + 31u) * 4u);
        yhp_puts("  2D RT px(0,0)="); yhp_hex(px0, 8);
        yhp_puts(" px(31,31)="); yhp_hex(pxm, 8); yhp_puts("\n");
    }

    /* Test 2: Hardware-rendered RGB gradient Hello Triangle directly on 3K OLED! */
    if (fb_mapped) {
        uint64_t fb_dst_va = YGPU_CB0_FB_VA + (fb_base & 0xFFFULL);
        uint32_t cx = (fb_width * 2u) / 3u;
        uint32_t top_y = 260u;
        uint32_t rows = 120u;     /* 120 * 6px = 720px tall triangle */
        uint32_t row_h = 6u;
        uint32_t half_base = 420u;

        yrb_emit_a2d_setup(rb, &wptr, fb_dst_va, fb_pitch);
        /* Dark card frame behind triangle */
        yrb_emit_a2d_rect(rb, &wptr, cx - half_base - 40u, top_y - 40u,
                          cx + half_base + 40u, top_y + rows * row_h + 40u,
                          14u, 18u, 28u, 255u);

        /* 120 rows x 5 horizontal segments = 600 hardware GPU CP_BLIT rects (smooth RGB barycentric!) */
        for (uint32_t row = 0; row < rows; ++row) {
            uint32_t y0 = top_y + row * row_h;
            uint32_t y1 = y0 + row_h - 1u;
            uint32_t hw = ((row + 1u) * half_base) / rows;
            uint32_t lx = cx - hw;
            uint32_t span = (hw * 2u) + 1u;
            uint32_t segs = (span < 10u) ? 1u : 5u;
            /* Barycentric weight of apex (Red): 1 at top -> 0 at bottom */
            uint32_t w_red = ((rows - 1u - row) * 255u) / (rows - 1u);
            uint32_t w_base = 255u - w_red;
            for (uint32_t s = 0; s < segs; ++s) {
                uint32_t sx0 = lx + (span * s) / segs;
                uint32_t sx1 = lx + (span * (s + 1u)) / segs;
                if (sx1 > sx0) sx1 -= 1u;
                /* Left-to-right across base: Green -> Blue */
                uint32_t u255 = (segs > 1u) ? ((s * 255u) / (segs - 1u)) : 128u;
                uint32_t r = w_red;
                uint32_t g = (w_base * (255u - u255)) / 255u;
                uint32_t b = (w_base * u255) / 255u;
                yrb_emit_a2d_rect(rb, &wptr, sx0, y0, sx1, y1, r, g, b, 255u);
            }
        }
        yrb_put(rb, &wptr, ypm4_pkt7(YPM4_WAIT_FOR_IDLE, 0u));
        yrb_put(rb, &wptr, ypm4_pkt7(YPM4_MEM_WRITE, 3u));
        yrb_put(rb, &wptr, YGPU_CB0_MEMPTRS_VA + 0x18u);
        yrb_put(rb, &wptr, 0u);
        yrb_put(rb, &wptr, 0xCAFEBABEu);
        yrb_flush(rb0_pa, wptr);

        if (yrb_wait_fence(memptrs_pa + 0x18u, 0xCAFEBABEu, timer_hz, "3K OLED HW TRIANGLE") == 0) {
            fbcon_at(21, 0); fbcon_puts("ADRENO X1-85 HW TRIANGLE OK!");
            /* Hold 8 seconds so user can see & photograph the hardware-rendered triangle! */
            for (unsigned s = 0; s < 80u; ++s) yhp_delay_us(100000, timer_hz);
        }
    }

quiesce_cb0:
    yhp_log_rd32("CB0_FSR     ", cb0 + 0x058u);
    yhp_safe_wr32(YGPU_GMU_REG(YA7_CP_SQE_CNTL), 0u);
    yhp_safe_wr32(YGPU_SMMU_S2CR(0), 2u << 16);
    yhp_safe_wr32(YGPU_SMMU_SMR(0), 0u);
    yhp_safe_wr32(YGPU_SMMU_S2CR(1), 2u << 16);
    yhp_safe_wr32(YGPU_SMMU_SMR(1), 0u);
    yhp_safe_wr32(cb0 + 0x000u, 0u);
    ygpu_smmu_tlbi(0u, timer_hz);
}
