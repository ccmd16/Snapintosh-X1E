/* SPDX-License-Identifier: MIT */
/* Adreno X1-85 (X1E-78-100, gen70500 / a7xx) EL2 Stage 3 bring-up probe:
 *   1. Power on GPUCC CX GDSC (0x03D99108) + all CX/GMU/SMMU clocks.
 *   2. Build 4 KiB LPAE page tables in the 32 MiB GPU arena for SMMU CB1 (SID 5).
 *   3. Load gen70500_gmu.bin (81,312 B) into ITCM, DTCM, and icache DRAM (DC CIVAC).
 *   4. Initialize HFI 3-queue table in arena, program GMU registers, release CM3 reset.
 *   5. Poll GMU_CM3_FW_INIT_RESULT & GMU_HFI_CTRL_STATUS; dump full diagnostics & CB1 FSR.
 *   6. Cleanly quiesce (assert CM3 reset, fault SID 5, disable CB1) before reboot.
 *
 * All MMIO accesses use yhp_safe_rd32 / yhp_safe_wr32 under the guarded EL2 vector table.
 */
#pragma once
#include <stdint.h>
#include "yoga-hw-probe.h"
#include "yoga-gen70500-gmu-fw.h"

/* GPU arena layout (32 MiB, 2 MiB aligned, < 4 GiB) */
#define YGPU_ARENA_TABLES_OFF   0x00000000u  /* 512 KiB CB1 LPAE tables */
#define YGPU_ARENA_DUMMY_OFF    0x00100000u  /* 16 KiB */
#define YGPU_ARENA_DEBUG_OFF    0x00104000u  /* 16 KiB */
#define YGPU_ARENA_HFI_OFF      0x00108000u  /* 16 KiB (header + 3x4 KiB queues) */
#define YGPU_ARENA_LOG_OFF      0x0010C000u  /* 16 KiB */
#define YGPU_ARENA_ICACHE_OFF   0x00200000u  /* 16 MiB - 16 KiB */

/* GMU virtual addresses (from gen70500_gmu.bin blocks & a6xx_gmu.c) */
#define YGPU_GMU_ICACHE_VA      0x00004000u
#define YGPU_GMU_ICACHE_SIZE    (0x01000000u - 0x00004000u)
#define YGPU_GMU_DUMMY_VA       0x60000000u
#define YGPU_GMU_DEBUG_VA       0x60004000u
#define YGPU_GMU_HFI_VA         0x60008000u
#define YGPU_GMU_LOG_VA         0x6000C000u

/* SMMU-500 (0x03DA0000, verified on Yoga slot=62: IDR1=0x40000019 -> 25 CBs, CB0=+32*4K) */
#define YGPU_SMMU_BASE          0x03DA0000ULL
#define YGPU_SMMU_SCR0          (YGPU_SMMU_BASE + 0x0000u)
#define YGPU_SMMU_SMR(n)        (YGPU_SMMU_BASE + 0x0800u + 4u * (n))
#define YGPU_SMMU_S2CR(n)       (YGPU_SMMU_BASE + 0x0C00u + 4u * (n))
#define YGPU_SMMU_CBAR(n)       (YGPU_SMMU_BASE + 0x1000u + 4u * (n))
#define YGPU_SMMU_CBA2R(n)      (YGPU_SMMU_BASE + 0x1800u + 4u * (n))
#define YGPU_SMMU_CB(n)         (YGPU_SMMU_BASE + (32u + (n)) * 0x1000u)

/* Adreno a7xx (gen70500) GMU registers (GPU base 0x03D00000 + 4 * dword_offset) */
#define YGPU_GMU_REG(dw)        (0x03D00000ULL + 4ULL * (uint64_t)(dw))
#define YGPU_CX_MISC_TCM_RET    (0x03D9E000ULL + 4ULL * 0x0039u)
#define YGPU_GBIF_QSB_SIDE0     0x03C03u
#define YGPU_GMU_ITCM_START     0x1B400u
#define YGPU_GMU_DTCM_START     0x1C400u
#define YGPU_GMU_ICACHE_CFG     0x1F400u
#define YGPU_GMU_DCACHE_CFG     0x1F401u
#define YGPU_GMU_SYS_BUS_CFG    0x1F40Fu
#define YGPU_GMU_CM3_SYSRESET   0x1F800u
#define YGPU_GMU_CM3_BOOT_CFG   0x1F801u
#define YGPU_GMU_FW_INIT_RES    0x1F81Cu
#define YGPU_GMU_CM3_CFG        0x1F82Du
#define YGPU_GMU_FAL_INTF       0x1F8F0u
#define YGPU_GMU_FALNEXT_INTF   0x1F8F1u
#define YGPU_GMU_HFI_STATUS     0x1F980u
#define YGPU_GMU_HFI_QTBL_INFO  0x1F984u
#define YGPU_GMU_HFI_QTBL_ADDR  0x1F985u
#define YGPU_GMU_HFI_CTRL_INIT  0x1F986u
#define YGPU_GMU_G2H_IRQ_CLR    0x1F991u
#define YGPU_GMU_G2H_IRQ_INFO   0x1F992u
#define YGPU_GMU_G2H_IRQ_MASK   0x1F993u
#define YGPU_GMU_GENERAL_8      0x1F9CDu
#define YGPU_GMU_GENERAL_9      0x1F9CEu
#define YGPU_GMU_GENERAL_10     0x1F9CFu
#define YGPU_GMU_AO_IRQ_CLR     0x23B04u
#define YGPU_GMU_AO_IRQ_STAT    0x23B05u
#define YGPU_GMU_AO_IRQ_MASK    0x23B06u
#define YGPU_GMU_AHB_FENCE_0    0x23B11u
#define YGPU_GEN70500_GMU_CHIPID 0x07050001u

static void ygpu_dc_civac(uint64_t addr, uint64_t len)
{
    uint64_t p = addr & ~63ULL;
    uint64_t end = (addr + len + 63ULL) & ~63ULL;
    while (p < end) {
        __asm__ volatile("dc civac, %0" :: "r"(p) : "memory");
        p += 64ULL;
    }
    __asm__ volatile("dsb sy; isb" ::: "memory");
}

static void ygpu_memzero(uint64_t pa, uint64_t len)
{
    uint64_t *p = (uint64_t *)(uintptr_t)pa;
    for (uint64_t i = 0; i < len / 8u; ++i) p[i] = 0;
    ygpu_dc_civac(pa, len);
}

/* Minimal 4 KiB LPAE 3-level (L1->L2->L3, T0SZ=32 -> 4 GiB) page table builder */
struct ygpu_pt {
    uint64_t pool_pa;
    uint32_t used;
    uint32_t limit;
    uint64_t root_pa;
};

static uint64_t ygpu_pt_alloc(struct ygpu_pt *pt)
{
    if (pt->used + 4096u > pt->limit) return 0;
    uint64_t pa = pt->pool_pa + pt->used;
    pt->used += 4096u;
    uint64_t *p = (uint64_t *)(uintptr_t)pa;
    for (unsigned i = 0; i < 512u; ++i) p[i] = 0;
    return pa;
}

static int ygpu_pt_map(struct ygpu_pt *pt, uint32_t va, uint64_t pa, uint32_t size, uint64_t attrs)
{
    for (uint32_t off = 0; off < size; off += 4096u) {
        uint32_t v = va + off;
        uint64_t *l1 = (uint64_t *)(uintptr_t)pt->root_pa;
        unsigned i1 = (v >> 30) & 3u;
        if (!(l1[i1] & 3u)) {
            uint64_t l2pa = ygpu_pt_alloc(pt);
            if (!l2pa) return -1;
            l1[i1] = l2pa | 3ULL;
        }
        uint64_t *l2 = (uint64_t *)(uintptr_t)(l1[i1] & ~0xFFFULL);
        unsigned i2 = (v >> 21) & 0x1FFu;
        if (!(l2[i2] & 3u)) {
            uint64_t l3pa = ygpu_pt_alloc(pt);
            if (!l3pa) return -1;
            l2[i2] = l3pa | 3ULL;
        }
        uint64_t *l3 = (uint64_t *)(uintptr_t)(l2[i2] & ~0xFFFULL);
        unsigned i3 = (v >> 12) & 0x1FFu;
        l3[i3] = (pa + off) | attrs | 3ULL;
    }
    return 0;
}

static void ygpu_enable_clk(const char *name, uint64_t pa, uint64_t hz)
{
    uint32_t v = 0;
    if (yhp_safe_rd32(pa, &v) != 0) {
        yhp_puts("  CLK "); yhp_puts(name); yhp_puts(" RD FAULT\n");
        return;
    }
    yhp_safe_wr32(pa, v | 1u);
    for (unsigned t = 0; t < 200; ++t) {
        yhp_safe_rd32(pa, &v);
        if (!(v & (1u << 31))) break;
        yhp_delay_us(50, hz);
    }
    yhp_puts("  CLK "); yhp_puts(name); yhp_puts(" @"); yhp_hex(pa, 8);
    yhp_puts(" = "); yhp_hex(v, 8); yhp_puts("\n");
}

static void ygpu_smmu_tlbi(unsigned cb, uint64_t hz)
{
    uint64_t cbb = YGPU_SMMU_CB(cb);
    uint32_t st = 0;
    yhp_safe_wr32(cbb + 0x610u, cb);  /* CB_TLBIASID */
    yhp_safe_wr32(cbb + 0x7F0u, 0u);  /* CB_TLBSYNC */
    for (unsigned t = 0; t < 200; ++t) {
        yhp_safe_rd32(cbb + 0x7F4u, &st);
        if (!(st & 1u)) break;
        yhp_delay_us(50, hz);
    }
}

#include "yoga-gpu-hfi.h"

static void yoga_gpu_stage3_impl(uint64_t arena_pa, uint64_t usb_log_dma,
                                 uint64_t timer_hz, uint64_t epoch_us,
                                 uint64_t fb_base, uint64_t fb_bytes,
                                 uint32_t fb_width, uint32_t fb_height, uint32_t fb_stride,
                                 struct ygpu_adopt_info *adopt)
{
    if (adopt) {
        for (unsigned i = 0; i < sizeof(*adopt); ++i) ((uint8_t *)adopt)[i] = 0;
    }
    yhp_log_len = 0;
    uint64_t orig_vbar = 0, orig_daif = 0;
    __asm__ volatile("mrs %0, vbar_el2; mrs %1, daif" : "=r"(orig_vbar), "=r"(orig_daif));
    __asm__ volatile("msr vbar_el2, %0; isb; msr daifclr, #4; isb" :: "r"(yhp_el2_vectors));

    yhp_puts("=== YOGA SLIM 7X ADRENO X1-85 (gen70500) STAGE 3 GMU BOOT ===\n");
    yhp_puts("  ARENA PA = "); yhp_hex(arena_pa, 16); yhp_puts("\n");
    if (!arena_pa) {
        yhp_puts("  FATAL: arena_pa == 0\n");
        goto done;
    }

    /* Step 1: Power on CX GDSC + all x1e80100 GPUCC CX/GMU/SMMU clocks */
    yhp_puts("[S1] GPUCC CX GDSC & CLOCKS:\n");
    {
        uint32_t gdscr = 0;
        if (yhp_safe_rd32(0x03D99108ULL, &gdscr) == 0) {
            yhp_safe_wr32(0x03D99108ULL, gdscr & ~1u);
            for (unsigned t = 0; t < 200; ++t) {
                yhp_safe_rd32(0x03D99108ULL, &gdscr);
                if (gdscr & (1u << 31)) break;
                yhp_delay_us(100, timer_hz);
            }
            yhp_puts("  CX_GDSCR = "); yhp_hex(gdscr, 8); yhp_puts("\n");
        }
    }
    ygpu_enable_clk("CXO_AON   ", 0x03D99004ULL, timer_hz);
    ygpu_enable_clk("AHB       ", 0x03D9911CULL, timer_hz);
    ygpu_enable_clk("CX_GMU    ", 0x03D9913CULL, timer_hz);
    ygpu_enable_clk("CXO       ", 0x03D99144ULL, timer_hz);
    ygpu_enable_clk("HUB_AON   ", 0x03D993E8ULL, timer_hz);
    ygpu_enable_clk("HUB_CX_INT", 0x03D99148ULL, timer_hz);
    ygpu_enable_clk("MEMNOC_GFX", 0x03D99150ULL, timer_hz);
    ygpu_enable_clk("SMMU_VOTE ", 0x03D97000ULL, timer_hz);

    /* Step 2: Build SMMU CB1 (SID 5) LPAE page tables in arena */
    yhp_puts("[S2] SMMU CB1 (SID 5) PAGE TABLES & PROGRAM:\n");
    struct ygpu_pt pt;
    pt.pool_pa = arena_pa + YGPU_ARENA_TABLES_OFF;
    pt.used = 0;
    pt.limit = 512u * 1024u;
    pt.root_pa = ygpu_pt_alloc(&pt);

    const uint64_t priv_rw   = (1ULL << 11) | (1ULL << 10) | (2ULL << 8);             /* NG|AF|SH_OS|NC */
    const uint64_t unpriv_rw = priv_rw | (1ULL << 6);                                  /* +AP_UNPRIV */
    int map_rc = 0;
    map_rc |= ygpu_pt_map(&pt, YGPU_GMU_ICACHE_VA, arena_pa + YGPU_ARENA_ICACHE_OFF, YGPU_GMU_ICACHE_SIZE, priv_rw);
    map_rc |= ygpu_pt_map(&pt, YGPU_GMU_DUMMY_VA,  arena_pa + YGPU_ARENA_DUMMY_OFF,  0x4000u, priv_rw);
    map_rc |= ygpu_pt_map(&pt, YGPU_GMU_DEBUG_VA,  arena_pa + YGPU_ARENA_DEBUG_OFF,  0x4000u, priv_rw);
    map_rc |= ygpu_pt_map(&pt, YGPU_GMU_HFI_VA,    arena_pa + YGPU_ARENA_HFI_OFF,    0x4000u, unpriv_rw);
    map_rc |= ygpu_pt_map(&pt, YGPU_GMU_LOG_VA,    arena_pa + YGPU_ARENA_LOG_OFF,    0x4000u, unpriv_rw);
    ygpu_dc_civac(pt.pool_pa, pt.used);
    yhp_puts("  CB1 tables rc="); yhp_dec((uint64_t)(map_rc != 0));
    yhp_puts(" used="); yhp_dec(pt.used); yhp_puts("B root="); yhp_hex(pt.root_pa, 16); yhp_puts("\n");

    /* Program SMMU CB1 & route SID 5 -> CB1 */
    const unsigned cb = 1u, sid = 5u;
    uint64_t cbb = YGPU_SMMU_CB(cb);
    uint32_t scr0 = 0;
    yhp_safe_rd32(YGPU_SMMU_SCR0, &scr0);
    yhp_safe_wr32(YGPU_SMMU_SCR0, (scr0 | (1u << 10)) & ~1u); /* USFCFG=1, CLIENTPD=0 */
    yhp_safe_wr32(YGPU_SMMU_S2CR(sid), 2u << 16);             /* FAULT while programming */
    yhp_safe_wr32(YGPU_SMMU_SMR(sid), 0u);
    yhp_safe_wr32(cbb + 0x000u, 0u);                          /* CB_SCTLR = 0 */
    yhp_safe_wr32(cbb + 0x004u, (3u << 8) | 3u);              /* CB_ACTLR */
    yhp_safe_wr32(YGPU_SMMU_CBA2R(cb), 1u);                   /* VA64 */
    yhp_safe_wr32(YGPU_SMMU_CBAR(cb), (1u << 16) | (0xFu << 12) | (3u << 8)); /* S1_TRANS_S2_BYPASS */
    yhp_safe_wr32(cbb + 0x010u, 2u | (7u << 15) | (1u << 4)); /* CB_TCR2: 40-bit PA, SEP, AS */
    yhp_safe_wr32(cbb + 0x030u, (2u << 12) | 32u | (1u << 23)); /* CB_TCR: T0SZ=32, EPD1=1 */
    yhp_safe_wr32(cbb + 0x020u, (uint32_t)(pt.root_pa & 0xFFFFFFFFu));
    yhp_safe_wr32(cbb + 0x024u, (uint32_t)((pt.root_pa >> 32) | (cb << 16)));
    yhp_safe_wr32(cbb + 0x028u, 0u);
    yhp_safe_wr32(cbb + 0x02Cu, cb << 16);
    yhp_safe_wr32(cbb + 0x038u, 0xF404FF44u);                 /* CB_MAIR0 */
    yhp_safe_wr32(cbb + 0x03Cu, 0u);
    yhp_safe_wr32(cbb + 0x058u, 0xFFFFFFFFu);                 /* Clear CB_FSR */
    /* SCTLR: M | TRE | AFE | CFRE | CFIE | ASIDPNE | HUPCF */
    yhp_safe_wr32(cbb + 0x000u, (1u<<0)|(1u<<1)|(1u<<2)|(1u<<5)|(1u<<6)|(1u<<8)|(1u<<12));
    ygpu_smmu_tlbi(cb, timer_hz);
    yhp_safe_wr32(YGPU_SMMU_S2CR(sid), cb);                   /* TYPE_TRANS | cb=1 */
    yhp_safe_wr32(YGPU_SMMU_SMR(sid), (1u << 31) | sid);      /* VALID | SID 5 */
    yhp_log_rd32("CB1_SCTLR ", cbb + 0x000u);
    yhp_log_rd32("SMR5      ", YGPU_SMMU_SMR(sid));
    yhp_log_rd32("S2CR5     ", YGPU_SMMU_S2CR(sid));

    /* Step 3: Hold CM3 in reset, load gen70500_gmu.bin into ITCM / DTCM / ICACHE */
    yhp_puts("[S3] LOAD gen70500_gmu.bin & INIT HFI:\n");
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_CM3_SYSRESET), 1u);
    yhp_log_rd32("CM3_SYSRESET", YGPU_GMU_REG(YGPU_GMU_CM3_SYSRESET));

    ygpu_memzero(arena_pa + YGPU_ARENA_DUMMY_OFF,  0x4000u);
    ygpu_memzero(arena_pa + YGPU_ARENA_DEBUG_OFF,  0x4000u);
    ygpu_memzero(arena_pa + YGPU_ARENA_HFI_OFF,    0x4000u);
    ygpu_memzero(arena_pa + YGPU_ARENA_LOG_OFF,    0x4000u);
    ygpu_memzero(arena_pa + YGPU_ARENA_ICACHE_OFF, 0x40000u); /* first 256 KiB covers 80 KiB fw */

    uint32_t off = 0, itcm_w = 0, dtcm_w = 0, mem_b = 0;
    while (off + 16u <= sizeof(yoga_gen70500_gmu_fw)) {
        const uint8_t *h = yoga_gen70500_gmu_fw + off;
        uint32_t baddr = (uint32_t)h[0] | ((uint32_t)h[1]<<8) | ((uint32_t)h[2]<<16) | ((uint32_t)h[3]<<24);
        uint32_t bsize = (uint32_t)h[4] | ((uint32_t)h[5]<<8) | ((uint32_t)h[6]<<16) | ((uint32_t)h[7]<<24);
        const uint8_t *dat = h + 16u;
        off += 16u + bsize;
        if (!bsize) continue;
        if (baddr < 0x4000u) {
            for (uint32_t k = 0; k < bsize; k += 4u) {
                uint32_t w = (uint32_t)dat[k]|((uint32_t)dat[k+1]<<8)|((uint32_t)dat[k+2]<<16)|((uint32_t)dat[k+3]<<24);
                yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_ITCM_START + (baddr + k)/4u), w);
                ++itcm_w;
            }
        } else if (baddr >= 0x10004000u && baddr < 0x10008000u) {
            uint32_t doff = baddr - 0x10004000u;
            for (uint32_t k = 0; k < bsize; k += 4u) {
                uint32_t w = (uint32_t)dat[k]|((uint32_t)dat[k+1]<<8)|((uint32_t)dat[k+2]<<16)|((uint32_t)dat[k+3]<<24);
                yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_DTCM_START + (doff + k)/4u), w);
                ++dtcm_w;
            }
        } else if (baddr >= YGPU_GMU_ICACHE_VA && baddr + bsize <= YGPU_GMU_ICACHE_VA + YGPU_GMU_ICACHE_SIZE) {
            uint8_t *dst = (uint8_t *)(uintptr_t)(arena_pa + YGPU_ARENA_ICACHE_OFF + (baddr - YGPU_GMU_ICACHE_VA));
            for (uint32_t k = 0; k < bsize; ++k) dst[k] = dat[k];
            ygpu_dc_civac((uint64_t)(uintptr_t)dst, bsize);
            mem_b += bsize;
        }
    }
    yhp_puts("  FW loaded: itcm_w="); yhp_dec(itcm_w);
    yhp_puts(" dtcm_w="); yhp_dec(dtcm_w);
    yhp_puts(" icache_B="); yhp_dec(mem_b); yhp_puts("\n");
    yhp_log_rd32("CORE_FW_VER", YGPU_GMU_REG(YGPU_GMU_DTCM_START + 0xFF8u));

    /* Initialize HFI table header + 3 queue headers at GMU_HFI_VA (0x60008000) */
    {
        uint32_t *ht = (uint32_t *)(uintptr_t)(arena_pa + YGPU_ARENA_HFI_OFF);
        ht[0] = 0u;             /* version */
        ht[1] = 24u + 3u * 48u; /* size */
        ht[2] = 6u;             /* qhdr0_offset */
        ht[3] = 12u;            /* qhdr_size */
        ht[4] = 3u;             /* num_queues */
        ht[5] = 3u;             /* num_active_queues */
        for (uint32_t q = 0; q < 3u; ++q) {
            uint32_t *qh = ht + 6u + q * 12u;
            qh[0] = 1u;                                  /* status = active */
            qh[1] = YGPU_GMU_HFI_VA + 4096u * (q + 1u);  /* iova */
            qh[2] = (10u << 8) | q;                      /* priority=10 | id=q */
            qh[3] = 1024u;                               /* size in dwords */
            qh[6] = 1u; qh[7] = 1u; qh[8] = 1u;
        }
        ygpu_dc_civac(arena_pa + YGPU_ARENA_HFI_OFF, 0x4000u);
    }

    /* Step 4: Configure a7xx (gen70500) GMU registers (only verified-safe 0x03D7Exxx & 0x03D9E0E4) */
    yhp_puts("[S4] START GMU CM3 & HFI (a7xx gen70500):\n");
    yhp_safe_wr32(YGPU_CX_MISC_TCM_RET, 1u);

    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_FW_INIT_RES), 0u);
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_CM3_BOOT_CFG), 0x02u);
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_HFI_QTBL_ADDR), YGPU_GMU_HFI_VA);
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_HFI_QTBL_INFO), 1u);
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_CM3_CFG), 0x4052u);
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_GENERAL_10), YGPU_GEN70500_GMU_CHIPID);
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_GENERAL_8), (YGPU_GMU_LOG_VA & 0xFFFFF000u) | 3u);
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_SYS_BUS_CFG), 1u);
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_ICACHE_CFG), 1u);
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_DCACHE_CFG), 1u);

    /* a6xx_gmu_start: SYSRESET=1, GENERAL_9=0, SYSRESET=0 */
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_CM3_SYSRESET), 1u);
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_GENERAL_9), 0u);
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_CM3_SYSRESET), 0u);

    uint32_t init_res = 0;
    for (unsigned t = 0; t < 300; ++t) {
        yhp_safe_rd32(YGPU_GMU_REG(YGPU_GMU_FW_INIT_RES), &init_res);
        if ((init_res & 0x1FFu) == 0x100u) break;
        yhp_delay_us(1000, timer_hz);
    }
    yhp_puts("  FW_INIT_RESULT = "); yhp_hex(init_res, 8);
    yhp_puts(((init_res & 0x1FFu) == 0x100u) ? " (PASS!)\n" : " (FAIL)\n");
    fbcon_at(17, 0); fbcon_puts("GPU FW_INIT "); fbcon_hex(init_res);

    uint32_t hfi_st = 0;
    if ((init_res & 0x1FFu) == 0x100u) {
        yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_HFI_CTRL_INIT), 1u);
        for (unsigned t = 0; t < 100; ++t) {
            yhp_safe_rd32(YGPU_GMU_REG(YGPU_GMU_HFI_STATUS), &hfi_st);
            if (hfi_st & 1u) break;
            yhp_delay_us(1000, timer_hz);
        }
        yhp_puts("  HFI_CTRL_STATUS = "); yhp_hex(hfi_st, 8);
        yhp_puts((hfi_st & 1u) ? " (HFI READY!)\n" : " (HFI TIMEOUT)\n");
        if (hfi_st & 1u) {
            yoga_gpu_hfi_and_oob_run(arena_pa, timer_hz, fb_base, fb_bytes, fb_width, fb_height, fb_stride, adopt);
        }
    }
    fbcon_at(18, 0); fbcon_puts("GPU HFI_ST  "); fbcon_hex(hfi_st);

    yhp_log_rd32("G2H_IRQ_INFO", YGPU_GMU_REG(YGPU_GMU_G2H_IRQ_INFO));
    yhp_log_rd32("GEN10_RD    ", YGPU_GMU_REG(YGPU_GMU_GENERAL_10));
    yhp_log_rd32("CB1_FSR     ", cbb + 0x058u);
    yhp_log_rd32("CB1_FAR_LO  ", cbb + 0x060u);
    yhp_log_rd32("CB1_FAR_HI  ", cbb + 0x064u);
    yhp_log_rd32("CB1_FSYNR0  ", cbb + 0x068u);
    ygpu_dc_civac(arena_pa + YGPU_ARENA_LOG_OFF, 0x100u);
    {
        const volatile uint32_t *lg = (const volatile uint32_t *)(uintptr_t)(arena_pa + YGPU_ARENA_LOG_OFF);
        yhp_puts("  GMU_LOG[0..7]:");
        for (unsigned i = 0; i < 8u; ++i) { yhp_puts(" "); yhp_hex(lg[i], 8); }
        yhp_puts("\n");
    }

    if (adopt && adopt->ok) {
        yhp_puts("=== STAGE 3 LIVE HANDOFF TO EL2 (NO QUIESCE) ===\n");
        __asm__ volatile("msr daif, %0; msr vbar_el2, %1; isb" :: "r"(orig_daif), "r"(orig_vbar));
        return;
    }

    /* Step 5: Quiesce cleanly before reboot */
    yhp_puts("[S5] QUIESCE GMU & SMMU CB1:\n");
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_CM3_SYSRESET), 1u);
    yhp_safe_wr32(YGPU_SMMU_S2CR(sid), 2u << 16);
    yhp_safe_wr32(YGPU_SMMU_SMR(sid), 0u);
    yhp_safe_wr32(cbb + 0x000u, 0u);
    ygpu_smmu_tlbi(cb, timer_hz);
    yhp_puts("=== STAGE 3 GMU PROBE COMPLETE ===\n");

done:
    __asm__ volatile("msr daif, %0; msr vbar_el2, %1; isb" :: "r"(orig_daif), "r"(orig_vbar));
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
        in.last_phase = 0x7053;
        in.timer_hz = timer_hz;
        in.epoch_us = epoch_us;
        struct snap_usblog_result r =
            snap_usb_write_log((uint8_t *)(uintptr_t)usb_log_dma, SNAP_USBLOG_DMA_BYTES, &in);
        fbcon_at(20, 0);
        if (r.ok) {
            fbcon_puts("GPU S3 USBLOG OK S"); fbcon_dec(r.slot);
            fbcon_puts(" "); fbcon_dec(r.console_written); fbcon_puts("B\n");
        } else {
            fbcon_puts("GPU S3 USBLOG ERR ST "); fbcon_dec((uint64_t)r.step);
            fbcon_puts(" RC "); fbcon_hexmin((uint64_t)(int64_t)r.rc); fbcon_puts("\n");
        }
    }
}

static inline void yoga_gpu_stage3_run(uint64_t arena_pa, uint64_t usb_log_dma,
                                       uint64_t timer_hz, uint64_t epoch_us,
                                       uint64_t fb_base, uint64_t fb_bytes,
                                       uint32_t fb_width, uint32_t fb_height, uint32_t fb_stride)
{
    yoga_gpu_stage3_impl(arena_pa, usb_log_dma, timer_hz, epoch_us,
                         fb_base, fb_bytes, fb_width, fb_height, fb_stride,
                         (struct ygpu_adopt_info *)0);
}

static inline void yoga_gpu_stage3_adopt(uint64_t arena_pa, uint64_t usb_log_dma,
                                         uint64_t timer_hz, uint64_t epoch_us,
                                         struct ygpu_adopt_info *adopt)
{
    yoga_gpu_stage3_impl(arena_pa, usb_log_dma, timer_hz, epoch_us,
                         0, 0, 0, 0, 0, adopt);
}
