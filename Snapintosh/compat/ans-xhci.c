/* SPDX-License-Identifier: MIT */
/* Bare-metal EL2 USB 3.0 (xHCI + BOT/SCSI) backend for virtual Apple ANS2 window mode. */
#include "ans-xhci.h"
#include "ans.h"
#include "xhci.h"

#include <stddef.h>
void *memcpy(void *dest, const void *src, size_t n);
void *memset(void *dest, int value, size_t n);

/* Platform MMIO & timer hooks for xhci.c (EL2 identity-mapped). */
uint32_t xhci_rd32(uintptr_t address)
{
    uint32_t v = *(volatile const uint32_t *)address;
    __asm__ volatile("dsb sy" ::: "memory");
    return v;
}

void xhci_wr32(uintptr_t address, uint32_t value)
{
    __asm__ volatile("dsb sy" ::: "memory");
    *(volatile uint32_t *)address = value;
    __asm__ volatile("dsb sy" ::: "memory");
}

uint64_t xhci_rd64(uintptr_t address)
{
    uint32_t lo = xhci_rd32(address);
    uint32_t hi = xhci_rd32(address + 4u);
    return (uint64_t)lo | ((uint64_t)hi << 32);
}

void xhci_wr64(uintptr_t address, uint64_t value)
{
    xhci_wr32(address, (uint32_t)value);
    xhci_wr32(address + 4u, (uint32_t)(value >> 32));
}

uint64_t xhci_now_us(void)
{
    uint64_t frq = 0, cnt = 0;
    __asm__ volatile("mrs %0, cntfrq_el0; isb; mrs %1, cntpct_el0"
                     : "=r"(frq), "=r"(cnt) :: "memory");
    if (!frq) return 0;
    return (cnt / frq) * 1000000ULL + ((cnt % frq) * 1000000ULL) / frq;
}

void xhci_delay_us(uint64_t microseconds)
{
    uint64_t frq = 0, start = 0, now = 0;
    __asm__ volatile("mrs %0, cntfrq_el0; isb; mrs %1, cntpct_el0"
                     : "=r"(frq), "=r"(start) :: "memory");
    if (!frq) {
        for (volatile uint64_t i = 0; i < microseconds * 20ULL; i++)
            __asm__ volatile("yield");
        return;
    }
    uint64_t ticks = (microseconds * frq + 999999ULL) / 1000000ULL;
    if (!ticks) ticks = 1;
    do {
        __asm__ volatile("mrs %0, cntpct_el0; yield" : "=r"(now) :: "memory");
    } while (now - start < ticks);
}

static const uint64_t ans_xhci_bases[3] = {
    UINT64_C(0x0A000000),
    UINT64_C(0x0A600000),
    UINT64_C(0x0A800000),
};

/* Disk 1 (. thinkplus 120GB USB SSD) Partition 4:
 * Unique GUID: {992ef378-40a7-4144-bf74-92c243ebcfc9}
 * StartLBA: 6848512 (3344 MiB), Window: 111128 MiB = 227590240 sectors (512B) */
static const uint8_t ans_target_guid[16] = {
    0x78, 0xF3, 0x2E, 0x99, 0xA7, 0x40, 0x44, 0x41,
    0xBF, 0x74, 0x92, 0xC2, 0x43, 0xEB, 0xCF, 0xC9,
};
#define ANS_TARGET_FIRST_LBA UINT64_C(6848512)
#define ANS_XHCI_CHUNK_BYTES (32u << 10)    /* 32 KiB = 8 x 4KiB = 64 x 512B (<= 64KiB xHCI single-TRB limit) */
#define ANS_XHCI_CHUNK_4K    (ANS_XHCI_CHUNK_BYTES / ANS_BLOCK)

static uint16_t rd_le16(const uint8_t *p)
{
    return (uint16_t)p[0] | ((uint16_t)p[1] << 8);
}

static uint32_t rd_le32(const uint8_t *p)
{
    return (uint32_t)p[0] | ((uint32_t)p[1] << 8) |
           ((uint32_t)p[2] << 16) | ((uint32_t)p[3] << 24);
}

static uint64_t rd_le64(const uint8_t *p)
{
    return (uint64_t)rd_le32(p) | ((uint64_t)rd_le32(p + 4) << 32);
}

static uint32_t rd_be32(const uint8_t *p)
{
    return ((uint32_t)p[0] << 24) | ((uint32_t)p[1] << 16) |
           ((uint32_t)p[2] << 8) | (uint32_t)p[3];
}

static void wr_le32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)(v & 0xffu);
    p[1] = (uint8_t)((v >> 8) & 0xffu);
    p[2] = (uint8_t)((v >> 16) & 0xffu);
    p[3] = (uint8_t)((v >> 24) & 0xffu);
}

#define ANS_XHCI_MAGIC UINT64_C(0x49434858534E4153)

struct ans_xhci_state {
    uint64_t magic;
    int ready;
    struct xhci x;
    struct xhci_device dev;
    uint32_t in_dci, out_dci;
    uint32_t tag;
    uint8_t *cbw;
    uint8_t *csw;
    uint8_t *io;
    uint8_t *bounce;
    uint64_t first_lba;
    uint64_t last_lba;
    uint64_t write_first_lba;
    uint64_t write_last_lba;
    uint64_t reads, writes, flushes, errors;
};

static struct ans_xhci_state *xhci_state_at(uint64_t res)
{
    return (struct ans_xhci_state *)(uintptr_t)(res + ANS_WINDOW_NVMEH);
}

static int bulk_xfer(struct xhci *x, struct xhci_device *d, uint32_t dci,
                     uint8_t *buf, uint32_t len, uint32_t timeout_ms)
{
    if (xhci_post(x, d, dci, buf, len) != 1) return -1;
    uint64_t frq = 0, start = 0, now = 0;
    __asm__ volatile("mrs %0, cntfrq_el0; mrs %1, cntpct_el0" : "=r"(frq), "=r"(start) :: "memory");
    uint64_t limit = frq ? ((uint64_t)timeout_ms * (frq / 1000ULL)) : ((uint64_t)timeout_ms * 19200ULL);
    do {
        int r = xhci_reap(x, d, dci, len);
        if (r != 0) return r;
        __asm__ volatile("yield; mrs %0, cntpct_el0" : "=r"(now) :: "memory");
    } while (now - start < limit);
    return -2;
}

static int bot_cmd(struct ans_xhci_state *m, const uint8_t *cdb, uint8_t cdb_len,
                   int dir_in, uint8_t *data, uint32_t data_len,
                   uint32_t timeout_ms, uint8_t *csw_status_out)
{
    memset(m->cbw, 0, 31);
    wr_le32(m->cbw + 0, 0x43425355u);
    uint32_t tag = ++m->tag;
    wr_le32(m->cbw + 4, tag);
    wr_le32(m->cbw + 8, data_len);
    m->cbw[12] = dir_in ? 0x80u : 0x00u;
    m->cbw[13] = 0;
    m->cbw[14] = cdb_len;
    memcpy(m->cbw + 15, cdb, cdb_len);

    int r = bulk_xfer(&m->x, &m->dev, m->out_dci, m->cbw, 31, timeout_ms);
    if (r < 0) return -10 + r;
    if (data_len) {
        uint32_t dci = dir_in ? m->in_dci : m->out_dci;
        r = bulk_xfer(&m->x, &m->dev, dci, data, data_len, timeout_ms);
        if (r < 0) return -20 + r;
    }
    memset(m->csw, 0, 13);
    r = bulk_xfer(&m->x, &m->dev, m->in_dci, m->csw, 13, timeout_ms);
    if (r < 0) return -30 + r;
    if (rd_le32(m->csw + 0) != 0x53425355u) return -41;
    if (rd_le32(m->csw + 4) != tag) return -42;
    if (csw_status_out) *csw_status_out = m->csw[12];
    return 0;
}

static int scsi_read10(struct ans_xhci_state *m, uint32_t lba, uint16_t blocks, uint8_t *buf)
{
    uint8_t cdb[10] = {
        0x28, 0,
        (uint8_t)(lba >> 24), (uint8_t)(lba >> 16), (uint8_t)(lba >> 8), (uint8_t)lba,
        0,
        (uint8_t)(blocks >> 8), (uint8_t)blocks,
        0,
    };
    uint8_t st = 0xff;
    int r = bot_cmd(m, cdb, 10, 1, buf, (uint32_t)blocks * 512u, 5000, &st);
    return (r == 0 && st == 0) ? 0 : (r ? r : -(int)st - 80);
}

static int scsi_write10(struct ans_xhci_state *m, uint32_t lba, uint16_t blocks, uint8_t *buf)
{
    uint8_t cdb[10] = {
        0x2A, 0,
        (uint8_t)(lba >> 24), (uint8_t)(lba >> 16), (uint8_t)(lba >> 8), (uint8_t)lba,
        0,
        (uint8_t)(blocks >> 8), (uint8_t)blocks,
        0,
    };
    uint8_t st = 0xff;
    int r = bot_cmd(m, cdb, 10, 0, buf, (uint32_t)blocks * 512u, 10000, &st);
    return (r == 0 && st == 0) ? 0 : (r ? r : -(int)st - 90);
}

#define P_CCS (1u << 0)
#define P_PED (1u << 1)
#define P_PR  (1u << 4)
#define P_PP  (1u << 9)
#define P_CSC (1u << 17)
#define P_PEC (1u << 18)
#define P_WRC (1u << 19)
#define P_OCC (1u << 20)
#define P_PRC (1u << 21)
#define P_PLC (1u << 22)
#define P_CEC (1u << 23)
#define P_WPR (1u << 31)
#define PORTSC_RW (~(P_PED | P_CSC | P_PEC | P_WRC | P_OCC | P_PRC | P_PLC | P_CEC))

static void portsc_wr(struct xhci *x, uint32_t port, uint32_t bits)
{
    uintptr_t reg = x->op + 0x400u + 0x10u * (port - 1u);
    xhci_wr32(reg, (xhci_rd32(reg) & PORTSC_RW) | bits);
}

static uint32_t wait_port(struct xhci *x, uint32_t timeout_ms)
{
    struct xhci_event ev;
    uint32_t port = 0;
    for (uint32_t n = 1; n <= x->max_ports; n++) {
        if (!(xhci_portsc(x, n) & P_PP)) portsc_wr(x, n, P_PP);
    }
    uint64_t deadline = xhci_now_us() + (uint64_t)timeout_ms * 1000ULL;
    do {
        while (xhci_poll(x, &ev)) {}
        for (uint32_t n = 1; n <= x->max_ports; n++) {
            uint32_t st = xhci_portsc(x, n);
            if ((st & (P_CCS | P_PED)) == (P_CCS | P_PED)) { port = n; break; }
        }
        if (!port) {
            for (uint32_t n = 1; n <= x->max_ports; n++) {
                if (xhci_portsc(x, n) & P_CCS) { port = n; break; }
            }
        }
        if (port) break;
        xhci_delay_us(1000);
    } while (xhci_now_us() < deadline);
    if (!port) return 0;

    uint32_t st = xhci_portsc(x, port);
    uint32_t speed = (st >> 10) & 0xfu;
    if (speed >= 4u && (st & P_PED)) {
        portsc_wr(x, port, P_PRC | P_WRC | P_CSC | P_PEC | P_PLC);
        while (xhci_poll(x, &ev)) {}
        xhci_delay_us(50000);
        return port;
    }
    portsc_wr(x, port, P_PRC | P_WRC | P_CSC | P_PEC | P_PLC);
    portsc_wr(x, port, P_PR);
    uint64_t rdead = xhci_now_us() + 1500000ULL;
    int enabled = 0;
    while (xhci_now_us() < rdead) {
        st = xhci_portsc(x, port);
        if (!(st & P_PR) && (st & P_CCS) && (st & P_PED)) { enabled = 1; break; }
        xhci_delay_us(1000);
    }
    if (!enabled && (speed >= 4u || port >= 2u)) {
        portsc_wr(x, port, P_PRC | P_WRC | P_CSC | P_PEC | P_PLC);
        portsc_wr(x, port, P_WPR);
        rdead = xhci_now_us() + 1500000ULL;
        while (xhci_now_us() < rdead) {
            st = xhci_portsc(x, port);
            if (!(st & P_PR) && (st & P_CCS) && (st & P_PED)) { enabled = 1; break; }
            xhci_delay_us(1000);
        }
    }
    if (!enabled) return 0;
    portsc_wr(x, port, P_PRC | P_WRC | P_CSC | P_PEC | P_PLC);
    while (xhci_poll(x, &ev)) {}
    xhci_delay_us(100000);
    return port;
}

static int probe_ctrl(uint64_t base)
{
    uint32_t cap = xhci_rd32((uintptr_t)base);
    uint32_t caplen = cap & 0xffu, ver = (cap >> 16) & 0xffffu;
    if (caplen < 0x20u || caplen > 0x80u || ver < 0x0100u || ver > 0x0120u) return -1;
    uint32_t ports = (xhci_rd32((uintptr_t)base + 4u) >> 24) & 0xffu;
    if (!ports || ports > 16u) return -1;
    for (uint32_t p = 1; p <= ports; p++) {
        if (xhci_rd32((uintptr_t)base + caplen + 0x400u + 0x10u * (p - 1u)) & 1u) return 1;
    }
    return 0;
}

static int try_ctrl(struct ans_xhci_state *m, uint64_t base, uint8_t *dma,
                    uint64_t dma_size, uint64_t req_sectors)
{
    memset(m, 0, sizeof(*m));
    if (xhci_init(&m->x, (uintptr_t)base, dma, dma_size)) return -1;
    uint32_t port = wait_port(&m->x, 3000);
    if (!port) { xhci_stop(&m->x); return -2; }
    if (xhci_address_device(&m->x, &m->dev, port)) { xhci_stop(&m->x); return -3; }

    uint8_t *desc = xhci_alloc(&m->x, 512, 64);
    m->cbw = xhci_alloc(&m->x, 64, 64);
    m->csw = xhci_alloc(&m->x, 64, 64);
    m->io  = xhci_alloc(&m->x, 4096, 64);
    if (!desc || !m->cbw || !m->csw || !m->io) {
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -4;
    }

    int r = xhci_control(&m->x, &m->dev, 0x80, 6, 0x0100, 0, desc, 18, 2000);
    if (r < 18) { xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -20; }
    r = xhci_control(&m->x, &m->dev, 0x80, 6, 0x0200, 0, desc, 9, 2000);
    if (r < 9) { xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -5; }
    uint16_t total = rd_le16(desc + 2);
    if (total > 512) total = 512;
    r = xhci_control(&m->x, &m->dev, 0x80, 6, 0x0200, 0, desc, total, 2000);
    if (r < 9) { xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -6; }

    uint8_t cfg_val = desc[5];
    int in_bot = 0;
    uint32_t in_dci = 0, out_dci = 0, in_mps = 0, out_mps = 0;
    for (uint32_t pos = 0; pos + 2 <= (uint32_t)r;) {
        uint8_t blen = desc[pos], btype = desc[pos + 1];
        if (blen < 2 || pos + blen > (uint32_t)r) break;
        if (btype == 4 && blen >= 9) {
            in_bot = (desc[pos + 5] == 0x08u && desc[pos + 6] == 0x06u && desc[pos + 7] == 0x50u);
        } else if (btype == 5 && blen >= 7 && in_bot && ((desc[pos + 3] & 3u) == 2u)) {
            uint8_t ep = desc[pos + 2];
            uint16_t mps = rd_le16(desc + pos + 4) & 0x7ffu;
            uint32_t num = ep & 0x0fu;
            if (ep & 0x80u) { in_dci = num * 2u + 1u; in_mps = mps; }
            else { out_dci = num * 2u; out_mps = mps; }
        }
        pos += blen;
    }
    if (!in_dci || !out_dci || in_dci >= XHCI_MAX_DCI || out_dci >= XHCI_MAX_DCI) {
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -7;
    }
    if (xhci_control(&m->x, &m->dev, 0x00, 9, cfg_val, 0, NULL, 0, 2000) < 0) {
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -8;
    }
    uint32_t dcis[2] = { out_dci, in_dci }, types[2] = { 2u, 6u }, mpss[2] = { out_mps, in_mps };
    if (xhci_configure_endpoints(&m->x, &m->dev, dcis, types, mpss, 2)) {
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -9;
    }
    m->in_dci = in_dci; m->out_dci = out_dci;
    xhci_delay_us(50000);

    uint8_t inq[6] = { 0x12, 0, 0, 0, 36, 0 }, st = 0xff;
    if (bot_cmd(m, inq, 6, 1, m->io, 36, 2000, &st) || st) {
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -10;
    }
    uint8_t tur[6] = { 0, 0, 0, 0, 0, 0 }, rs[6] = { 3, 0, 0, 0, 18, 0 };
    int ready = 0;
    for (unsigned a = 0; a < 15; a++) {
        st = 0xff;
        if (!bot_cmd(m, tur, 6, 1, NULL, 0, 2000, &st) && !st) { ready = 1; break; }
        if (st == 1) bot_cmd(m, rs, 6, 1, m->io, 18, 2000, &st);
        xhci_delay_us(150000);
    }
    if (!ready) { xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -11; }

    uint8_t cap_cdb[10] = { 0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    st = 0xff;
    if (bot_cmd(m, cap_cdb, 10, 1, m->io, 8, 2000, &st) || st) {
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -12;
    }
    uint32_t cap_last = rd_be32(m->io + 0), blk_len = rd_be32(m->io + 4);
    if (blk_len != 512u || (uint64_t)cap_last < ANS_TARGET_FIRST_LBA + req_sectors - 1u) {
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -13;
    }

    /* Verify GPT header + Partition 4 Unique GUID + LBA bounds. */
    if (scsi_read10(m, 1u, 1u, m->io) ||
        rd_le64(m->io + 0) != UINT64_C(0x5452415020494645)) {
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -14;
    }
    uint64_t part_lba = rd_le64(m->io + 72);
    uint32_t part_cnt = rd_le32(m->io + 80), part_sz = rd_le32(m->io + 84);
    if (part_sz < 128u || part_sz > 512u || !part_lba || part_lba > 1024u) {
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -15;
    }
    if (scsi_read10(m, (uint32_t)part_lba, 4u, m->io)) {
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -16;
    }
    uint32_t max_check = (4u * 512u) / part_sz;
    if (part_cnt < max_check) max_check = part_cnt;
    int matched = 0;
    for (uint32_t i = 0; i < max_check && !matched; i++) {
        const uint8_t *e = m->io + i * part_sz;
        int eq = 1;
        for (unsigned b = 0; b < 16u; b++)
            if (e[16u + b] != ans_target_guid[b]) { eq = 0; break; }
        if (!eq) continue;
        uint64_t flba = rd_le64(e + 32), llba = rd_le64(e + 40);
        if (flba == ANS_TARGET_FIRST_LBA && llba >= flba + req_sectors - 1u) {
            m->first_lba = flba;
            m->last_lba = flba + req_sectors - 1u;
            m->write_first_lba = flba + ANS_WINDOW_EDGE_BLOCKS * 8u;
            m->write_last_lba = m->last_lba - ANS_WINDOW_EDGE_BLOCKS * 8u;
            matched = 1;
        }
    }
    if (!matched) { xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -17; }
    return 0;
}

int64_t ans_xhci_prepare(uint64_t res, uint64_t disk_bytes)
{
    if (!res || (disk_bytes < (1ULL << 30)) || (disk_bytes & 0xfffffULL)) return -31;
    struct ans_xhci_state *m = xhci_state_at(res);
    memset(m, 0, sizeof(*m));
    uint64_t req_sectors = disk_bytes / 512ULL;
    uint8_t *xhci_dma = (uint8_t *)(uintptr_t)(res + ANS_WINDOW_DMA);
    uint64_t bounce_pa = (res + ANS_WINDOW_DMA + 0x50000u + 0xffffULL) & ~0xffffULL;
    uint8_t *bounce    = (uint8_t *)(uintptr_t)bounce_pa;

    int probe_state[3] = { -1, -1, -1 };
    for (unsigned c = 0; c < 3u; c++)
        probe_state[c] = probe_ctrl(ans_xhci_bases[c]);

    int64_t last_err = -32;
    /* Pass 0: controllers with CCS=1 already latched. Pass 1: remaining valid controllers. */
    for (int pass = 0; pass < 2; pass++) {
        for (unsigned c = 0; c < 3u; c++) {
            int p = probe_state[c];
            if (p < 0) continue;
            if (pass == 0 && p != 1) continue;
            if (pass == 1 && p == 1) continue;
            int rc = try_ctrl(m, ans_xhci_bases[c], xhci_dma, 256u << 10, req_sectors);
            if (rc == 0) {
                m->bounce = bounce;
                m->magic = ANS_XHCI_MAGIC;
                m->ready = 1;
                return 0;
            }
            last_err = -(int64_t)(1000u + c * 100u + (unsigned)(-rc));
        }
    }
    return last_err;
}

void ans_xhci_stop(uint64_t res)
{
    if (!res) return;
    struct ans_xhci_state *m = xhci_state_at(res);
    if (m->magic != ANS_XHCI_MAGIC || !m->ready) return;
    ans_xhci_flush(res);
    xhci_release(&m->x, &m->dev);
    xhci_stop(&m->x);
    xhci_delay_us(200000);
    m->ready = 0;
    m->magic = 0;
}

static void copy_vol(volatile uint8_t *dst, const volatile uint8_t *src, uint64_t n)
{
    uint64_t i = 0;
    if ((((uintptr_t)dst | (uintptr_t)src) & 7u) == 0) {
        volatile uint64_t *d64 = (volatile uint64_t *)dst;
        const volatile uint64_t *s64 = (const volatile uint64_t *)src;
        uint64_t words = n >> 3;
        for (uint64_t w = 0; w < words; w++) d64[w] = s64[w];
        i = words << 3;
    }
    for (; i < n; i++) dst[i] = src[i];
}

int ans_xhci_read(uint64_t res, uint64_t disk_blocks, uint64_t lba, uint64_t n,
                  volatile uint8_t **data)
{
    struct ans_xhci_state *m = xhci_state_at(res);
    if (!m->ready || !n || n > ANS_TRANSFER_BYTES / ANS_BLOCK ||
        lba >= disk_blocks || n > disk_blocks - lba ||
        disk_blocks < 2 * ANS_WINDOW_EDGE_BLOCKS) return 1;
    volatile uint8_t *stage = (volatile uint8_t *)(uintptr_t)(res + ANS_WINDOW_STAGE);
    const volatile uint8_t *head = (const volatile uint8_t *)(uintptr_t)(res + ANS_WINDOW_HEAD);
    const volatile uint8_t *tail = (const volatile uint8_t *)(uintptr_t)(res + ANS_WINDOW_TAIL);
    const uint64_t edge = ANS_WINDOW_EDGE_BLOCKS;
    for (uint64_t i = 0; i < n;) {
        uint64_t at = lba + i, run = n - i;
        if (at < edge) {
            if (run > edge - at) run = edge - at;
            copy_vol(stage + i * ANS_BLOCK, head + at * ANS_BLOCK, run * ANS_BLOCK);
        } else if (at >= disk_blocks - edge) {
            copy_vol(stage + i * ANS_BLOCK, tail + (at - (disk_blocks - edge)) * ANS_BLOCK, run * ANS_BLOCK);
        } else {
            if (run > disk_blocks - edge - at) run = disk_blocks - edge - at;
            if (run > ANS_XHCI_CHUNK_4K) run = ANS_XHCI_CHUNK_4K;
            uint64_t abs_lba = m->first_lba + at * 8u;
            uint16_t sec_cnt = (uint16_t)(run * 8u);
            if (abs_lba < m->first_lba || abs_lba + sec_cnt - 1u > m->last_lba) {
                m->errors++; return 1;
            }
            if (scsi_read10(m, (uint32_t)abs_lba, sec_cnt, m->bounce)) {
                m->errors++; return 1;
            }
            copy_vol(stage + i * ANS_BLOCK, m->bounce, run * ANS_BLOCK);
            m->reads++;
        }
        i += run;
    }
    *data = stage;
    return 0;
}

int ans_xhci_prepare_write(uint64_t res, uint64_t disk_blocks, uint64_t lba, uint64_t n,
                           volatile uint8_t **data)
{
    struct ans_xhci_state *m = xhci_state_at(res);
    const uint64_t edge = ANS_WINDOW_EDGE_BLOCKS;
    if (!m->ready || !n || n > ANS_TRANSFER_BYTES / ANS_BLOCK ||
        lba < edge || lba >= disk_blocks - edge || n > disk_blocks - edge - lba) return 0x20;
    uint64_t abs_lba = m->first_lba + lba * 8u;
    uint64_t sec_cnt = n * 8u;
    if (abs_lba < m->write_first_lba || abs_lba + sec_cnt - 1u > m->write_last_lba)
        return 0x20;
    *data = (volatile uint8_t *)(uintptr_t)(res + ANS_WINDOW_STAGE);
    return 0;
}

int ans_xhci_write(uint64_t res, uint64_t disk_blocks, uint64_t lba, uint64_t n)
{
    struct ans_xhci_state *m = xhci_state_at(res);
    volatile uint8_t *stage;
    if (ans_xhci_prepare_write(res, disk_blocks, lba, n, &stage)) return 1;
    for (uint64_t i = 0; i < n;) {
        uint64_t run = n - i;
        if (run > ANS_XHCI_CHUNK_4K) run = ANS_XHCI_CHUNK_4K;
        copy_vol(m->bounce, stage + i * ANS_BLOCK, run * ANS_BLOCK);
        uint64_t abs_lba = m->first_lba + (lba + i) * 8u;
        uint16_t sec_cnt = (uint16_t)(run * 8u);
        if (scsi_write10(m, (uint32_t)abs_lba, sec_cnt, m->bounce)) {
            m->errors++; return 1;
        }
        m->writes++;
        i += run;
    }
    return 0;
}

int ans_xhci_flush(uint64_t res)
{
    struct ans_xhci_state *m = xhci_state_at(res);
    if (!m->ready) return 1;
    uint8_t cdb[10] = { 0x35, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    uint8_t st = 0xff;
    int r = bot_cmd(m, cdb, 10, 1, NULL, 0, 5000, &st);
    m->flushes++;
    return (r == 0 && st == 0) ? 0 : 1;
}
