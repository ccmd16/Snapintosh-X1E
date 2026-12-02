/* SPDX-License-Identifier: MIT */
/* Adreno X1-85 (gen70500 / a7xx) EL2 cmd-db parser + HFI handshake + OOB GX power-on.
 * Follows upstream Linux drivers/gpu/drm/msm/adreno/{a6xx_gmu.c,a6xx_hfi.c,a7xx_catalog.c}.
 */
#pragma once
#include <stdint.h>

#define YGPU_CMD_DB_PA          0x81C60000ULL
#define YGPU_CMD_DB_SIZE        0x00020000u

/* A7xx HFI / OOB / GX status register dword offsets (0x03D00000 + 4*dw) */
#define YGPU_GMU_SPTPRAC_PWR    0x1F8D0u
#define YGPU_GMU_H2G_INTR_SET   0x1F994u
#define YGPU_GMU_H2G_INTR_RAW   0x1F996u
#define YGPU_RBBM_STATUS_DW     0x00210u

/* HFI message IDs */
#define YHFI_MSG_FW_VERSION     1u
#define YHFI_MSG_BW_TABLE       3u
#define YHFI_MSG_PERF_TABLE     4u
#define YHFI_MSG_TEST           5u
#define YHFI_MSG_START          10u
#define YHFI_MSG_CORE_FW_START  14u
#define YHFI_MSG_GX_BW_PERF     30u
#define YHFI_F2H_MSG_ERROR      100u
#define YHFI_F2H_MSG_ACK        126u

/* RPMh regulator levels (hamoa.dtsi) */
#define YRPMH_LVL_LOW_SVS_D1    56u
#define YRPMH_LVL_LOW_SVS       64u

struct ygpu_cmddb_entry {
    uint32_t addr;
    uint16_t len;
    uint8_t  aux[64];
    int      found;
};

static int ygpu_cmddb_lookup(const char *key, struct ygpu_cmddb_entry *out)
{
    out->found = 0;
    out->addr = 0;
    out->len = 0;
    uint32_t magic = 0;
    if (yhp_safe_rd32(YGPU_CMD_DB_PA + 4ULL, &magic) != 0 || magic != 0x0C0330DBu)
        return -1;
    const uint64_t data_base = YGPU_CMD_DB_PA + 8ULL + 16ULL * 8ULL + 8ULL;
    for (unsigned s = 0; s < 8u; ++s) {
        uint64_t rh = YGPU_CMD_DB_PA + 8ULL + 16ULL * s;
        uint32_t w0 = 0, w1 = 0;
        if (yhp_safe_rd32(rh, &w0) != 0 || yhp_safe_rd32(rh + 4ULL, &w1) != 0) return -1;
        uint16_t slv_id = (uint16_t)(w0 & 0xFFFFu);
        uint16_t hdr_off = (uint16_t)(w0 >> 16);
        uint16_t dat_off = (uint16_t)(w1 & 0xFFFFu);
        uint16_t cnt = (uint16_t)(w1 >> 16);
        if (!slv_id) break;
        for (unsigned i = 0; i < cnt; ++i) {
            uint64_t ent = data_base + hdr_off + 24ULL * i;
            if (ent + 24ULL > YGPU_CMD_DB_PA + YGPU_CMD_DB_SIZE) break;
            uint32_t id0 = 0, id1 = 0;
            if (yhp_safe_rd32(ent, &id0) != 0 || yhp_safe_rd32(ent + 4ULL, &id1) != 0) return -1;
            char name[9];
            name[0] = (char)(id0 & 0xFFu); name[1] = (char)((id0 >> 8) & 0xFFu);
            name[2] = (char)((id0 >> 16) & 0xFFu); name[3] = (char)((id0 >> 24) & 0xFFu);
            name[4] = (char)(id1 & 0xFFu); name[5] = (char)((id1 >> 8) & 0xFFu);
            name[6] = (char)((id1 >> 16) & 0xFFu); name[7] = (char)((id1 >> 24) & 0xFFu);
            name[8] = '\0';
            int match = 1;
            for (unsigned k = 0; k < 8u; ++k) {
                if (name[k] != key[k]) { match = 0; break; }
                if (key[k] == '\0') break;
            }
            if (!match) continue;
            uint32_t addr = 0, loff = 0;
            if (yhp_safe_rd32(ent + 16ULL, &addr) != 0 || yhp_safe_rd32(ent + 20ULL, &loff) != 0) return -1;
            uint16_t len = (uint16_t)(loff & 0xFFFFu);
            uint16_t off = (uint16_t)(loff >> 16);
            out->addr = addr;
            out->len = len > sizeof(out->aux) ? (uint16_t)sizeof(out->aux) : len;
            for (unsigned b = 0; b < out->len; b += 4u) {
                uint32_t v = 0;
                yhp_safe_rd32(data_base + dat_off + off + b, &v);
                for (unsigned j = 0; j < 4u && b + j < out->len; ++j)
                    out->aux[b + j] = (uint8_t)((v >> (8u * j)) & 0xFFu);
            }
            out->found = 1;
            return 0;
        }
    }
    return -1;
}

static uint32_t ygpu_arc_index(const struct ygpu_cmddb_entry *e, uint16_t level, int clamp)
{
    uint32_t cnt = e->len / 2u;
    uint32_t last_nz = 0;
    for (uint32_t i = 0; i < cnt; ++i) {
        uint16_t v = (uint16_t)e->aux[2u * i] | ((uint16_t)e->aux[2u * i + 1u] << 8);
        if (v) last_nz = i;
        if (v >= level) return i;
    }
    return clamp ? last_nz : 0u;
}

static uint32_t ygpu_arc_vote(const struct ygpu_cmddb_entry *pri, const struct ygpu_cmddb_entry *sec, uint16_t level)
{
    uint32_t pidx = ygpu_arc_index(pri, level, 0);
    uint16_t plvl = (uint16_t)pri->aux[2u * pidx] | ((uint16_t)pri->aux[2u * pidx + 1u] << 8);
    uint32_t sidx = ygpu_arc_index(sec, plvl, 1);
    return ((uint32_t)plvl << 16) | (sidx << 8) | pidx;
}

static uint32_t ygpu_bcm_cmd(int commit, int valid, uint32_t vote_x, uint32_t vote_y)
{
    uint32_t v = 0;
    if (commit) v |= (1u << 30);
    if (valid)  v |= (1u << 29);
    v |= (vote_x & 0x3FFFu) << 14;
    v |= (vote_y & 0x3FFFu);
    return v;
}

static uint32_t ygpu_bcm_vote(const struct ygpu_cmddb_entry *bcm, uint32_t bw_kbps, uint32_t buswidth,
                              int fixed, uint32_t perfmode)
{
    if (!bw_kbps) return ygpu_bcm_cmd(1, 0, 0, 0);
    if (fixed) return ygpu_bcm_cmd(1, 1, 0, perfmode);
    uint32_t unit = (uint32_t)bcm->aux[0] | ((uint32_t)bcm->aux[1] << 8) |
                    ((uint32_t)bcm->aux[2] << 16) | ((uint32_t)bcm->aux[3] << 24);
    if (!unit) unit = 1000u;
    uint64_t num = (uint64_t)bw_kbps * 1000ULL;
    uint64_t den = (uint64_t)unit * (uint64_t)buswidth;
    uint32_t vote = (uint32_t)((num + den - 1ULL) / den);
    if (vote > 0x3FFFu) vote = 0x3FFFu;
    return ygpu_bcm_cmd(1, 1, 0, vote);
}

static inline void ygpu_store32_clean(uint64_t pa, uint32_t val)
{
    ygpu_dc_civac(pa, 4u);
    *(volatile uint32_t *)(uintptr_t)pa = val;
    ygpu_dc_civac(pa, 4u);
}

static inline uint32_t ygpu_load32_clean(uint64_t pa)
{
    ygpu_dc_civac(pa, 4u);
    return *(const volatile uint32_t *)(uintptr_t)pa;
}

static int ygpu_hfi_send(uint64_t hfi_pa, uint32_t *seq_io, uint32_t msg_id,
                         const uint32_t *payload, uint32_t payload_dw,
                         uint64_t timer_hz, const char *name)
{
    const uint64_t q0_hdr = hfi_pa + 24ULL;
    const uint64_t q1_hdr = hfi_pa + 24ULL + 48ULL;
    const uint64_t q0_dat = hfi_pa + 4096ULL;
    const uint64_t q1_dat = hfi_pa + 8192ULL;
    const uint32_t qsize  = 1024u;

    /* Wait for command queue to drain before writing */
    uint32_t ridx = 0, widx = 0;
    for (unsigned t = 0; t < 200; ++t) {
        ridx = ygpu_load32_clean(q0_hdr + 40ULL);
        widx = ygpu_load32_clean(q0_hdr + 44ULL);
        if (ridx == widx) break;
        yhp_delay_us(500, timer_hz);
    }
    if (ridx != widx) {
        yhp_puts("  HFI "); yhp_puts(name); yhp_puts(": cmdq not drained\n");
        return -1;
    }

    uint32_t seq = (*seq_io + 1u) & 0xFFFu;
    *seq_io = seq;
    uint32_t total_dw = 1u + payload_dw;
    uint32_t hdr_word = (seq << 20) | (total_dw << 8) | (msg_id & 0xFFu);

    uint32_t idx = widx;
    *(volatile uint32_t *)(uintptr_t)(q0_dat + 4ULL * idx) = hdr_word;
    idx = (idx + 1u) % qsize;
    for (uint32_t i = 0; i < payload_dw; ++i) {
        *(volatile uint32_t *)(uintptr_t)(q0_dat + 4ULL * idx) = payload[i];
        idx = (idx + 1u) % qsize;
    }
    while (idx & 3u) {
        *(volatile uint32_t *)(uintptr_t)(q0_dat + 4ULL * idx) = 0xFAFAFAFAu;
        idx = (idx + 1u) % qsize;
    }
    ygpu_dc_civac(q0_dat, 4096u);
    ygpu_store32_clean(q0_hdr + 44ULL, idx);

    /* Ring doorbell: HOST2GMU_INTR_SET bit 0 */
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_H2G_INTR_SET), 1u);

    /* Wait for MSGQ interrupt OR response queue write_index advancing */
    for (unsigned round = 0; round < 4u; ++round) {
        uint32_t info = 0, rr = 0, rw = 0;
        for (unsigned t = 0; t < 400; ++t) {
            yhp_safe_rd32(YGPU_GMU_REG(YGPU_GMU_G2H_IRQ_INFO), &info);
            rr = ygpu_load32_clean(q1_hdr + 40ULL);
            rw = ygpu_load32_clean(q1_hdr + 44ULL);
            if ((info & 1u) || (rr != rw)) break;
            yhp_delay_us(1000, timer_hz);
        }
        if (!(info & 1u) && (rr == rw)) {
            uint32_t h2g_raw = 0, g2h_mask = 0;
            yhp_safe_rd32(YGPU_GMU_REG(YGPU_GMU_H2G_INTR_RAW), &h2g_raw);
            yhp_safe_rd32(YGPU_GMU_REG(YGPU_GMU_G2H_IRQ_MASK), &g2h_mask);
            uint32_t q0r = ygpu_load32_clean(q0_hdr + 40ULL);
            uint32_t q0w = ygpu_load32_clean(q0_hdr + 44ULL);
            yhp_puts("  HFI "); yhp_puts(name); yhp_puts(": timeout G2H="); yhp_hex(info, 8);
            yhp_puts(" MASK="); yhp_hex(g2h_mask, 8);
            yhp_puts(" H2G_RAW="); yhp_hex(h2g_raw, 8);
            yhp_puts(" q0="); yhp_dec(q0r); yhp_puts("/"); yhp_dec(q0w);
            yhp_puts(" q1="); yhp_dec(rr); yhp_puts("/"); yhp_dec(rw); yhp_puts("\n");
            return -2;
        }
        if (info & 1u) yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_G2H_IRQ_CLR), 1u);

        for (unsigned m = 0; m < 16u; ++m) {
            uint32_t rr = ygpu_load32_clean(q1_hdr + 40ULL);
            uint32_t rw = ygpu_load32_clean(q1_hdr + 44ULL);
            if (rr == rw) break;
            ygpu_dc_civac(q1_dat, 4096u);
            uint32_t w0 = *(const volatile uint32_t *)(uintptr_t)(q1_dat + 4ULL * rr);
            uint32_t rdw = (w0 >> 8) & 0xFFu;
            uint32_t rid = w0 & 0xFFu;
            uint32_t w1 = *(const volatile uint32_t *)(uintptr_t)(q1_dat + 4ULL * ((rr + 1u) % qsize));
            uint32_t w2 = *(const volatile uint32_t *)(uintptr_t)(q1_dat + 4ULL * ((rr + 2u) % qsize));
            uint32_t adv = rdw ? ((rdw + 3u) & ~3u) : 4u;
            uint32_t next_rr = (rr + adv) % qsize;
            ygpu_store32_clean(q1_hdr + 40ULL, next_rr);

            if (rid == YHFI_F2H_MSG_ERROR) {
                yhp_puts("  HFI "); yhp_puts(name); yhp_puts(": GMU ERROR w0=");
                yhp_hex(w0, 8); yhp_puts(" w1="); yhp_hex(w1, 8); yhp_puts(" w2="); yhp_hex(w2, 8); yhp_puts("\n");
                return -3;
            }
            if (((w1 >> 20) & 0xFFFu) == seq) {
                yhp_puts("  HFI "); yhp_puts(name); yhp_puts(": ACK w0="); yhp_hex(w0, 8);
                yhp_puts(" w1="); yhp_hex(w1, 8); yhp_puts(" err="); yhp_hex(w2, 8); yhp_puts("\n");
                return (w2 == 0u) ? 0 : -4;
            }
            yhp_puts("  HFI "); yhp_puts(name); yhp_puts(": skip resp w0="); yhp_hex(w0, 8);
            yhp_puts(" w1="); yhp_hex(w1, 8); yhp_puts(" w2="); yhp_hex(w2, 8); yhp_puts("\n");
        }
    }
    yhp_puts("  HFI "); yhp_puts(name); yhp_puts(": no matching ACK\n");
    return -5;
}

#include "yoga-gpu-sqe.h"

static void yoga_gpu_hfi_and_oob_run(uint64_t arena_pa, uint64_t timer_hz,
                                     uint64_t fb_base, uint64_t fb_bytes,
                                     uint32_t fb_width, uint32_t fb_height, uint32_t fb_stride,
                                     struct ygpu_adopt_info *adopt)
{
    yhp_puts("[S4B] CMD-DB & A7XX HFI HANDSHAKE + OOB GX-ON:\n");
    {
        uint32_t m0 = 0, m1 = 0;
        int rc0 = yhp_safe_rd32(YGPU_CMD_DB_PA, &m0);
        int rc1 = yhp_safe_rd32(YGPU_CMD_DB_PA + 4ULL, &m1);
        yhp_puts("  cmd-db@0x81c60000: rc="); yhp_dec((uint64_t)(rc0 || rc1));
        yhp_puts(" ver="); yhp_hex(m0, 8); yhp_puts(" magic="); yhp_hex(m1, 8); yhp_puts("\n");
    }
    struct ygpu_cmddb_entry gfx, gmxc, mx, cx, sh0, mc0, acv, cn0;
    ygpu_cmddb_lookup("gfx.lvl",  &gfx);
    ygpu_cmddb_lookup("gmxc.lvl", &gmxc);
    ygpu_cmddb_lookup("mx.lvl",   &mx);
    ygpu_cmddb_lookup("cx.lvl",   &cx);
    ygpu_cmddb_lookup("SH0",      &sh0);
    ygpu_cmddb_lookup("MC0",      &mc0);
    ygpu_cmddb_lookup("ACV",      &acv);
    ygpu_cmddb_lookup("CN0",      &cn0);

    yhp_puts("  cmd-db: gfx="); yhp_dec((uint64_t)gfx.found);
    yhp_puts(" gmxc="); yhp_dec((uint64_t)gmxc.found);
    yhp_puts(" mx="); yhp_dec((uint64_t)mx.found);
    yhp_puts(" cx="); yhp_dec((uint64_t)cx.found);
    yhp_puts(" SH0="); yhp_hex(sh0.addr, 8);
    yhp_puts(" MC0="); yhp_hex(mc0.addr, 8);
    yhp_puts(" ACV="); yhp_hex(acv.addr, 8);
    yhp_puts(" CN0="); yhp_hex(cn0.addr, 8); yhp_puts("\n");

    if (!gfx.found || !mx.found || !cx.found || !sh0.found || !mc0.found || !acv.found || !cn0.found) {
        yhp_puts("  cmd-db incomplete, skipping HFI\n");
        return;
    }

    const struct ygpu_cmddb_entry *gx_sec = gmxc.found ? &gmxc : &mx;
    uint32_t gx_v0 = ygpu_arc_vote(&gfx, gx_sec, 0);
    uint32_t gx_v1 = ygpu_arc_vote(&gfx, gx_sec, YRPMH_LVL_LOW_SVS_D1);
    uint32_t cx_v0 = ygpu_arc_vote(&cx, &mx, 0);
    uint32_t cx_v1 = ygpu_arc_vote(&cx, &mx, YRPMH_LVL_LOW_SVS);
    yhp_puts("  ARC votes: gx0="); yhp_hex(gx_v0, 8); yhp_puts(" gx1="); yhp_hex(gx_v1, 8);
    yhp_puts(" cx0="); yhp_hex(cx_v0, 8); yhp_puts(" cx1="); yhp_hex(cx_v1, 8); yhp_puts("\n");

    const uint64_t hfi_pa = arena_pa + YGPU_ARENA_HFI_OFF;
    uint32_t seq = 0;

    /* Clear & unmask G2H interrupts per Linux a6xx_gmu_resume */
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_G2H_IRQ_CLR), 0xFFFFFFFFu);
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_G2H_IRQ_MASK), ~(1u << 23));

    /* 1. HFI_H2F_MSG_PERF_TABLE (4): 58 payload dwords */
    static uint32_t perf[58];
    for (unsigned i = 0; i < 58u; ++i) perf[i] = 0;
    perf[0] = 2u; /* num_gpu_levels: OFF + 300 MHz */
    perf[1] = 2u; /* num_gmu_levels: OFF + 220 MHz */
    perf[2] = gx_v0; perf[3] = 0xFFFFFFFFu; perf[4] = 0u;
    perf[5] = gx_v1; perf[6] = 0xFFFFFFFFu; perf[7] = 300000u;
    /* cx_votes start at offset 2 + 16*3 = 50 */
    perf[50] = cx_v0; perf[51] = 0u;
    perf[52] = cx_v1; perf[53] = 220000u;
    if (ygpu_hfi_send(hfi_pa, &seq, YHFI_MSG_PERF_TABLE, perf, 58u, timer_hz, "PERF_TABLE") != 0)
        return;

    /* 2. HFI_H2F_MSG_BW_TABLE (3): 159 payload dwords */
    static uint32_t bw[159];
    for (unsigned i = 0; i < 159u; ++i) bw[i] = 0;
    uint32_t sh_v1 = ygpu_bcm_vote(&sh0, 2136719u, 16u, 0, 0);
    uint32_t mc_v1 = ygpu_bcm_vote(&mc0, 2136719u, 4u,  0, 0);
    uint32_t ac_v1 = ygpu_bcm_vote(&acv, 2136719u, 0u,  1, 1u << 3);
    bw[0] = 2u;   /* bw_level_num */
    bw[1] = 1u;   /* cnoc_cmds_num */
    bw[2] = 3u;   /* ddr_cmds_num */
    bw[3] = 1u;   /* cnoc_wait_bitmask */
    bw[4] = 7u;   /* ddr_wait_bitmask (bits 0..2) */
    bw[5] = cn0.addr;
    bw[11] = ygpu_bcm_cmd(1, 0, 0, 0); /* cnoc_cmds_data[0][0] */
    bw[17] = ygpu_bcm_cmd(1, 1, 0, 1); /* cnoc_cmds_data[1][0] */
    bw[23] = sh0.addr; bw[24] = mc0.addr; bw[25] = acv.addr;
    /* ddr_cmds_data[0] at offset 31, [1] at offset 39 */
    bw[31] = ygpu_bcm_cmd(1, 0, 0, 0);
    bw[32] = ygpu_bcm_cmd(1, 0, 0, 0);
    bw[33] = ygpu_bcm_cmd(1, 0, 0, 0);
    bw[39] = sh_v1; bw[40] = mc_v1; bw[41] = ac_v1;
    if (ygpu_hfi_send(hfi_pa, &seq, YHFI_MSG_BW_TABLE, bw, 159u, timer_hz, "BW_TABLE") != 0)
        return;

    /* 3. HFI_H2F_MSG_CORE_FW_START (14) */
    uint32_t cfw[1] = { 0u };
    if (ygpu_hfi_send(hfi_pa, &seq, YHFI_MSG_CORE_FW_START, cfw, 1u, timer_hz, "CORE_FW_START") != 0)
        return;

    /* 4. HFI_H2F_MSG_START (10) */
    if (ygpu_hfi_send(hfi_pa, &seq, YHFI_MSG_START, (const uint32_t *)0, 0u, timer_hz, "START") != 0)
        return;

    /* 5. HFI_H2F_MSG_GX_BW_PERF_VOTE (30): ack_type=1, freq=1, bw=1 */
    uint32_t vote[3] = { 1u, 1u, 1u };
    if (ygpu_hfi_send(hfi_pa, &seq, YHFI_MSG_GX_BW_PERF, vote, 3u, timer_hz, "GX_BW_PERF") != 0)
        return;

    /* 6. OOB GPU_SET (new bits: set=30, ack=31, clear=31) */
    yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_H2G_INTR_SET), 1u << 30);
    uint32_t g2h = 0;
    for (unsigned t = 0; t < 200; ++t) {
        yhp_safe_rd32(YGPU_GMU_REG(YGPU_GMU_G2H_IRQ_INFO), &g2h);
        if (g2h & (1u << 31)) break;
        yhp_delay_us(1000, timer_hz);
    }
    yhp_puts("  OOB GPU_SET G2H="); yhp_hex(g2h, 8);
    if (g2h & (1u << 31)) {
        yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_G2H_IRQ_CLR), 1u << 31);
        uint32_t pwr = 0xFFFFFFFFu;
        yhp_safe_rd32(YGPU_GMU_REG(YGPU_GMU_SPTPRAC_PWR), &pwr);
        yhp_puts(" ACK! PWR_CLK_STATUS="); yhp_hex(pwr, 8);
        if ((pwr & 3u) == 0u) {
            yhp_puts(" (GX ON!)\n");
            fbcon_at(19, 0); fbcon_puts("GPU GX ON! PWR "); fbcon_hex(pwr);
            yhp_log_rd32("RBBM_STATUS ", YGPU_GMU_REG(YGPU_RBBM_STATUS_DW));
            yoga_gpu_sqe_and_render_run(arena_pa, timer_hz, fb_base, fb_bytes, fb_width, fb_height, fb_stride, adopt);
        } else {
            yhp_puts(" (GX STILL OFF)\n");
            fbcon_at(19, 0); fbcon_puts("GPU GX OFF PWR "); fbcon_hex(pwr);
        }
        /* Keep OOB GPU_SET asserted when handing off live GPU to EL2; clear only on probe/failure. */
        if (!adopt || !adopt->ok) {
            yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_H2G_INTR_SET), 1u << 31);
            yhp_delay_us(5000, timer_hz);
        }
    } else {
        yhp_puts(" (OOB TIMEOUT)\n");
        yhp_safe_wr32(YGPU_GMU_REG(YGPU_GMU_H2G_INTR_SET), 1u << 31);
        fbcon_at(19, 0); fbcon_puts("GPU OOB TIMEOUT");
    }
}
