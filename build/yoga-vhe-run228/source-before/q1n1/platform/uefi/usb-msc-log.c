/* SPDX-License-Identifier: MIT */
#include "usb-msc-log.h"
#include "xhci.h"

/* Freestanding memory helpers required by xhci.c and this module. */
void *memcpy(void *dest, const void *src, size_t n)
{
    uint8_t *d = (uint8_t *)dest;
    const uint8_t *s = (const uint8_t *)src;
    for (size_t i = 0; i < n; i++) d[i] = s[i];
    return dest;
}

void *memset(void *dest, int value, size_t n)
{
    uint8_t *d = (uint8_t *)dest;
    for (size_t i = 0; i < n; i++) d[i] = (uint8_t)value;
    return dest;
}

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

/* --- Target Yoga Slim 7x controllers & dedicated 1 GiB USB log partition --- */

static const uint64_t yoga_xhci_bases[3] = {
    UINT64_C(0x0A000000), /* ACPI\QCOM0D07\2 */
    UINT64_C(0x0A600000), /* ACPI\QCOM0C8B\0 */
    UINT64_C(0x0A800000), /* ACPI\QCOM0C8C\1 */
};

/* Allow-listed dedicated raw log partitions (triple-checked by GPT GUID + exact LBA). */
struct usblog_target {
    uint8_t guid[16];
    uint64_t first_lba;
    uint64_t sector_cnt;
};

static const struct usblog_target usblog_targets[2] = {
    /* Disk 2 (. thinkplus 120GB SSD) Partition 3: 256 MiB, LBA 6324224..6848511
     * GUID {0114761e-34bd-4987-b628-dfa77ce94e86} */
    {
        { 0x1E, 0x76, 0x14, 0x01, 0xBD, 0x34, 0x87, 0x49,
          0xB6, 0x28, 0xDF, 0xA7, 0x7C, 0xE9, 0x4E, 0x86 },
        UINT64_C(6324224),
        UINT64_C(524288),
    },
    /* Disk 1 (SanDisk 3.2Gen1) Partition 2: 1 GiB, LBA 25167872..27265023
     * GUID {ce67d705-58d7-4428-8977-b24c1806ac4f} */
    {
        { 0x05, 0xD7, 0x67, 0xCE, 0xD7, 0x58, 0x28, 0x44,
          0x89, 0x77, 0xB2, 0x4C, 0x18, 0x06, 0xAC, 0x4F },
        UINT64_C(25167872),
        UINT64_C(2097152),
    },
};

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

static void wr_le64(uint8_t *p, uint64_t v)
{
    wr_le32(p, (uint32_t)v);
    wr_le32(p + 4, (uint32_t)(v >> 32));
}

/* Exact-length bulk transfer (no ZLP, required by USB Mass Storage BOT). */
static int usb_bulk_xfer(struct xhci *x, struct xhci_device *d, uint32_t dci,
                         uint8_t *buf, uint32_t len, uint32_t timeout_ms)
{
    if (xhci_post(x, d, dci, buf, len) != 1) return -1;
    uint64_t deadline = xhci_now_us() + (uint64_t)timeout_ms * 1000ULL;
    do {
        int r = xhci_reap(x, d, dci, len);
        if (r != 0) return r;
        xhci_delay_us(50);
    } while (xhci_now_us() < deadline);
    return -2;
}

struct msc_ctx {
    struct xhci x;
    struct xhci_device dev;
    uint32_t in_dci, out_dci;
    uint32_t in_mps, out_mps;
    uint32_t tag;
    uint8_t *cbw;
    uint8_t *csw;
    uint8_t *io;
    uint64_t target_first_lba;
    uint64_t target_last_lba;
    uint64_t target_max_slots;
};

static int msc_bot_cmd(struct msc_ctx *m, const uint8_t *cdb, uint8_t cdb_len,
                       int dir_in, uint8_t *data, uint32_t data_len,
                       uint32_t timeout_ms, uint8_t *csw_status_out)
{
    memset(m->cbw, 0, 31);
    wr_le32(m->cbw + 0, 0x43425355u); /* "USBC" */
    uint32_t tag = ++m->tag;
    wr_le32(m->cbw + 4, tag);
    wr_le32(m->cbw + 8, data_len);
    m->cbw[12] = dir_in ? 0x80u : 0x00u;
    m->cbw[13] = 0; /* LUN 0 */
    m->cbw[14] = cdb_len;
    memcpy(m->cbw + 15, cdb, cdb_len);

    int r = usb_bulk_xfer(&m->x, &m->dev, m->out_dci, m->cbw, 31, timeout_ms);
    if (r < 0) return -10 + r;

    if (data_len) {
        uint32_t dci = dir_in ? m->in_dci : m->out_dci;
        r = usb_bulk_xfer(&m->x, &m->dev, dci, data, data_len, timeout_ms);
        if (r < 0) return -20 + r;
    }

    memset(m->csw, 0, 13);
    r = usb_bulk_xfer(&m->x, &m->dev, m->in_dci, m->csw, 13, timeout_ms);
    if (r < 0) return -30 + r;
    if (rd_le32(m->csw + 0) != 0x53425355u) return -41; /* "USBS" */
    if (rd_le32(m->csw + 4) != tag) return -42;
    if (csw_status_out) *csw_status_out = m->csw[12];
    return 0;
}

static int msc_inquiry(struct msc_ctx *m)
{
    uint8_t cdb[6] = { 0x12, 0, 0, 0, 36, 0 };
    uint8_t st = 0xff;
    int r = msc_bot_cmd(m, cdb, 6, 1, m->io, 36, 2000, &st);
    return (r == 0 && st == 0) ? 0 : (r ? r : -(int)st - 50);
}

static int msc_request_sense(struct msc_ctx *m)
{
    uint8_t cdb[6] = { 0x03, 0, 0, 0, 18, 0 };
    uint8_t st = 0xff;
    return msc_bot_cmd(m, cdb, 6, 1, m->io, 18, 2000, &st);
}

static int msc_test_unit_ready(struct msc_ctx *m)
{
    uint8_t cdb[6] = { 0x00, 0, 0, 0, 0, 0 };
    for (unsigned attempt = 0; attempt < 15; attempt++) {
        uint8_t st = 0xff;
        int r = msc_bot_cmd(m, cdb, 6, 1, NULL, 0, 2000, &st);
        if (r == 0 && st == 0) return 0;
        if (r == 0 && st == 1) {
            /* Clear Unit Attention (0x06/0x28) after USB port reset. */
            msc_request_sense(m);
        }
        xhci_delay_us(150000);
    }
    return -60;
}

static int msc_read_capacity10(struct msc_ctx *m, uint32_t *last_lba, uint32_t *blk_len)
{
    uint8_t cdb[10] = { 0x25, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    uint8_t st = 0xff;
    int r = msc_bot_cmd(m, cdb, 10, 1, m->io, 8, 2000, &st);
    if (r != 0 || st != 0) return r ? r : -(int)st - 70;
    *last_lba = rd_be32(m->io + 0);
    *blk_len = rd_be32(m->io + 4);
    return 0;
}

static int msc_read10(struct msc_ctx *m, uint32_t lba, uint16_t blocks, uint8_t *buf)
{
    uint8_t cdb[10] = {
        0x28, 0,
        (uint8_t)(lba >> 24), (uint8_t)(lba >> 16), (uint8_t)(lba >> 8), (uint8_t)lba,
        0,
        (uint8_t)(blocks >> 8), (uint8_t)blocks,
        0,
    };
    uint8_t st = 0xff;
    int r = msc_bot_cmd(m, cdb, 10, 1, buf, (uint32_t)blocks * 512u, 5000, &st);
    return (r == 0 && st == 0) ? 0 : (r ? r : -(int)st - 80);
}

static int msc_write10(struct msc_ctx *m, uint32_t lba, uint16_t blocks, uint8_t *buf)
{
    uint8_t cdb[10] = {
        0x2A, 0,
        (uint8_t)(lba >> 24), (uint8_t)(lba >> 16), (uint8_t)(lba >> 8), (uint8_t)lba,
        0,
        (uint8_t)(blocks >> 8), (uint8_t)blocks,
        0,
    };
    uint8_t st = 0xff;
    int r = msc_bot_cmd(m, cdb, 10, 0, buf, (uint32_t)blocks * 512u, 10000, &st);
    return (r == 0 && st == 0) ? 0 : (r ? r : -(int)st - 90);
}

static void msc_sync_cache10(struct msc_ctx *m)
{
    uint8_t cdb[10] = { 0x35, 0, 0, 0, 0, 0, 0, 0, 0, 0 };
    uint8_t st = 0xff;
    msc_bot_cmd(m, cdb, 10, 1, NULL, 0, 5000, &st);
}

static int probe_xhci_has_device(uint64_t base, uint32_t out_portsc[2])
{
    out_portsc[0] = 0;
    out_portsc[1] = 0;
    uint32_t cap = xhci_rd32((uintptr_t)base);
    uint32_t caplen = cap & 0xffu;
    uint32_t ver = (cap >> 16) & 0xffffu;
    if (caplen < 0x20u || caplen > 0x80u || ver < 0x0100u || ver > 0x0120u) return -1;
    uint32_t hcs1 = xhci_rd32((uintptr_t)base + 0x04u);
    uint32_t ports = (hcs1 >> 24) & 0xffu;
    if (ports == 0 || ports > 16u) return -1;
    int has_ccs = 0;
    for (uint32_t p = 1; p <= ports; p++) {
        uint32_t portsc = xhci_rd32((uintptr_t)base + caplen + 0x400u + 0x10u * (p - 1u));
        if (p <= 2u) out_portsc[p - 1u] = portsc;
        if (portsc & 1u) has_ccs = 1; /* CCS set */
    }
    return has_ccs ? 1 : 0;
}

/* USB 3.0 SuperSpeed + USB 2.0 aware port wait & reset.
 * Per xHCI §4.3.1, a USB3 SuperSpeed port (speed >= 4) that comes out of
 * HCRST with CCS=1 and PED=1 is already in U0 and ready for ADDRESS_DEVICE
 * without issuing P_PR (which can transiently drop CCS on SS ports). */
#define MSC_P_CCS (1u << 0)
#define MSC_P_PED (1u << 1)
#define MSC_P_PR  (1u << 4)
#define MSC_P_PP  (1u << 9)
#define MSC_P_CSC (1u << 17)
#define MSC_P_PEC (1u << 18)
#define MSC_P_WRC (1u << 19)
#define MSC_P_OCC (1u << 20)
#define MSC_P_PRC (1u << 21)
#define MSC_P_PLC (1u << 22)
#define MSC_P_CEC (1u << 23)
#define MSC_P_WPR (1u << 31)
#define MSC_PORTSC_RW (~(MSC_P_PED | MSC_P_CSC | MSC_P_PEC | MSC_P_WRC | MSC_P_OCC | MSC_P_PRC | MSC_P_PLC | MSC_P_CEC))

static void msc_portsc_wr(struct xhci *x, uint32_t port, uint32_t bits)
{
    uintptr_t reg = x->op + 0x400u + 0x10u * (port - 1u);
    xhci_wr32(reg, (xhci_rd32(reg) & MSC_PORTSC_RW) | bits);
}

static uint32_t msc_wait_port(struct xhci *x, uint32_t timeout_ms, uint32_t *last_portsc)
{
    struct xhci_event ev;
    uint32_t port = 0;

    /* Ensure port power is enabled on all root ports. */
    for (uint32_t n = 1; n <= x->max_ports; n++) {
        uint32_t st = xhci_portsc(x, n);
        if (!(st & MSC_P_PP)) msc_portsc_wr(x, n, MSC_P_PP);
    }

    uint64_t deadline = xhci_now_us() + (uint64_t)timeout_ms * 1000ULL;
    do {
        while (xhci_poll(x, &ev)) { /* drain */ }
        /* Prefer already-enabled USB3 port (CCS=1, PED=1), else any CCS=1 port. */
        for (uint32_t n = 1; n <= x->max_ports; n++) {
            uint32_t st = xhci_portsc(x, n);
            if ((st & (MSC_P_CCS | MSC_P_PED)) == (MSC_P_CCS | MSC_P_PED)) {
                port = n;
                break;
            }
        }
        if (!port) {
            for (uint32_t n = 1; n <= x->max_ports; n++) {
                if (xhci_portsc(x, n) & MSC_P_CCS) {
                    port = n;
                    break;
                }
            }
        }
        if (port) break;
        xhci_delay_us(1000);
    } while (xhci_now_us() < deadline);

    if (!port) {
        if (last_portsc) *last_portsc = x->max_ports ? xhci_portsc(x, 1) : 0;
        return 0;
    }

    uint32_t st = xhci_portsc(x, port);
    uint32_t speed = (st >> 10) & 0xfu;
    if (last_portsc) *last_portsc = st;

    /* USB 3.0 SuperSpeed already in U0 (CCS=1, PED=1): no Hot Reset needed. */
    if (speed >= 4u && (st & MSC_P_PED)) {
        msc_portsc_wr(x, port, MSC_P_PRC | MSC_P_WRC | MSC_P_CSC | MSC_P_PEC | MSC_P_PLC);
        while (xhci_poll(x, &ev)) { /* drain */ }
        xhci_delay_us(50000);
        if (last_portsc) *last_portsc = xhci_portsc(x, port);
        return port;
    }

    /* USB 2.0 or un-enabled USB 3.0: issue Port Reset (do not abort on transient CCS=0). */
    msc_portsc_wr(x, port, MSC_P_PRC | MSC_P_WRC | MSC_P_CSC | MSC_P_PEC | MSC_P_PLC);
    msc_portsc_wr(x, port, MSC_P_PR);
    uint64_t rdead = xhci_now_us() + 1500000ULL;
    int enabled = 0;
    while (xhci_now_us() < rdead) {
        st = xhci_portsc(x, port);
        if (!(st & MSC_P_PR) && (st & MSC_P_CCS) && (st & MSC_P_PED)) {
            enabled = 1;
            break;
        }
        xhci_delay_us(1000);
    }

    /* Fallback for stuck USB 3.0 port: Warm Port Reset (WPR, bit 31). */
    if (!enabled && (speed >= 4u || port >= 2u)) {
        msc_portsc_wr(x, port, MSC_P_PRC | MSC_P_WRC | MSC_P_CSC | MSC_P_PEC | MSC_P_PLC);
        msc_portsc_wr(x, port, MSC_P_WPR);
        rdead = xhci_now_us() + 1500000ULL;
        while (xhci_now_us() < rdead) {
            st = xhci_portsc(x, port);
            if (!(st & MSC_P_PR) && (st & MSC_P_CCS) && (st & MSC_P_PED)) {
                enabled = 1;
                break;
            }
            xhci_delay_us(1000);
        }
    }

    if (last_portsc) *last_portsc = xhci_portsc(x, port);
    if (!enabled) return 0;
    msc_portsc_wr(x, port, MSC_P_PRC | MSC_P_WRC | MSC_P_CSC | MSC_P_PEC | MSC_P_PLC);
    while (xhci_poll(x, &ev)) { /* drain */ }
    xhci_delay_us(100000);
    return port;
}

static int msc_try_controller(struct msc_ctx *m, uint64_t base, uint8_t *xhci_dma,
                              uint64_t xhci_dma_size, struct snap_usblog_result *res)
{
    memset(m, 0, sizeof(*m));
    res->ctrl_base = base;
    res->vid_pid = 0;
    res->post_portsc = 0;

    res->step = 1;
    int r = xhci_init(&m->x, (uintptr_t)base, xhci_dma, xhci_dma_size);
    if (r) { res->rc = r; return -1; }

    res->step = 2;
    uint32_t port = msc_wait_port(&m->x, 3000, &res->post_portsc);
    if (!port) { res->rc = -1; xhci_stop(&m->x); return -1; }

    res->step = 3;
    r = xhci_address_device(&m->x, &m->dev, port);
    if (r) { res->rc = r; xhci_stop(&m->x); return -1; }

    uint8_t *desc = xhci_alloc(&m->x, 512, 64);
    m->cbw = xhci_alloc(&m->x, 64, 64);
    m->csw = xhci_alloc(&m->x, 64, 64);
    m->io  = xhci_alloc(&m->x, 4096, 64);
    if (!desc || !m->cbw || !m->csw || !m->io) {
        res->step = 4; res->rc = -1;
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x);
        return -1;
    }

    res->step = 5;
    r = xhci_control(&m->x, &m->dev, 0x80, 6, 0x0100, 0, desc, 18, 2000);
    if (r < 18) {
        res->rc = r;
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x);
        return -1;
    }
    uint16_t vid = rd_le16(desc + 8);
    uint16_t pid = rd_le16(desc + 10);
    res->vid_pid = ((uint32_t)vid << 16) | (uint32_t)pid;

    res->step = 6;
    r = xhci_control(&m->x, &m->dev, 0x80, 6, 0x0200, 0, desc, 9, 2000);
    if (r < 9) {
        res->rc = r;
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x);
        return -1;
    }
    uint16_t total = rd_le16(desc + 2);
    if (total > 512) total = 512;
    r = xhci_control(&m->x, &m->dev, 0x80, 6, 0x0200, 0, desc, total, 2000);
    if (r < 9) {
        res->rc = r;
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x);
        return -1;
    }

    /* Parse Configuration -> Mass Storage BOT interface (08/06/50) + Bulk IN/OUT. */
    uint8_t cfg_val = desc[5];
    int in_bot_iface = 0;
    uint32_t in_dci = 0, out_dci = 0, in_mps = 0, out_mps = 0;
    uint32_t pos = 0;
    while (pos + 2 <= (uint32_t)r) {
        uint8_t blen = desc[pos];
        uint8_t btype = desc[pos + 1];
        if (blen < 2 || pos + blen > (uint32_t)r) break;
        if (btype == 4 && blen >= 9) {
            in_bot_iface = (desc[pos + 5] == 0x08u && desc[pos + 6] == 0x06u && desc[pos + 7] == 0x50u);
        } else if (btype == 5 && blen >= 7 && in_bot_iface) {
            uint8_t ep_addr = desc[pos + 2];
            uint8_t ep_attr = desc[pos + 3];
            uint16_t mps = rd_le16(desc + pos + 4) & 0x7ffu;
            if ((ep_attr & 3u) == 2u) { /* Bulk */
                uint32_t ep_num = ep_addr & 0x0fu;
                if (ep_addr & 0x80u) {
                    in_dci = ep_num * 2u + 1u;
                    in_mps = mps;
                } else {
                    out_dci = ep_num * 2u;
                    out_mps = mps;
                }
            }
        }
        pos += blen;
    }
    if (!in_dci || !out_dci || in_dci >= XHCI_MAX_DCI || out_dci >= XHCI_MAX_DCI) {
        res->step = 7; res->rc = -1;
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x);
        return -1;
    }

    res->step = 8;
    r = xhci_control(&m->x, &m->dev, 0x00, 9, cfg_val, 0, NULL, 0, 2000);
    if (r < 0) {
        res->rc = r;
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x);
        return -1;
    }

    res->step = 9;
    uint32_t dcis[2] = { out_dci, in_dci };
    uint32_t types[2] = { 2u, 6u }; /* 2 = Bulk OUT, 6 = Bulk IN */
    uint32_t mpss[2] = { out_mps, in_mps };
    r = xhci_configure_endpoints(&m->x, &m->dev, dcis, types, mpss, 2);
    if (r) {
        res->rc = r;
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x);
        return -1;
    }
    m->in_dci = in_dci;
    m->out_dci = out_dci;
    m->in_mps = in_mps;
    m->out_mps = out_mps;
    xhci_delay_us(50000);

    res->step = 10;
    r = msc_inquiry(m);
    if (r) { res->rc = r; xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -1; }

    res->step = 11;
    r = msc_test_unit_ready(m);
    if (r) { res->rc = r; xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -1; }

    res->step = 12;
    uint32_t cap_last_lba = 0, blk_len = 0;
    r = msc_read_capacity10(m, &cap_last_lba, &blk_len);
    if (r || blk_len != 512u || cap_last_lba < 6848511u) {
        res->rc = r ? r : -2;
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x);
        return -1;
    }

    /* Triple safety lock: verify GPT header + allow-listed partition GUID + exact LBA bounds. */
    res->step = 13;
    r = msc_read10(m, 1u, 1u, m->io);
    if (r) { res->rc = r; xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -1; }
    if (rd_le64(m->io + 0) != UINT64_C(0x5452415020494645)) { /* "EFI PART" */
        res->rc = -3;
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x);
        return -1;
    }
    uint64_t part_lba = rd_le64(m->io + 72);
    uint32_t part_cnt = rd_le32(m->io + 80);
    uint32_t part_sz  = rd_le32(m->io + 84);
    if (part_sz < 128u || part_sz > 512u || part_lba == 0 || part_lba > 1024u) {
        res->rc = -4;
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x);
        return -1;
    }

    res->step = 14;
    r = msc_read10(m, (uint32_t)part_lba, 4u, m->io);
    if (r) { res->rc = r; xhci_release(&m->x, &m->dev); xhci_stop(&m->x); return -1; }
    uint32_t max_check = (4u * 512u) / part_sz;
    if (part_cnt < max_check) max_check = part_cnt;
    int matched = 0;
    for (uint32_t i = 0; i < max_check && !matched; i++) {
        const uint8_t *e = m->io + i * part_sz;
        for (unsigned t = 0; t < 2u; t++) {
            int eq = 1;
            for (unsigned b = 0; b < 16u; b++) {
                if (e[16u + b] != usblog_targets[t].guid[b]) { eq = 0; break; }
            }
            if (!eq) continue;
            uint64_t first = rd_le64(e + 32);
            uint64_t last  = rd_le64(e + 40);
            uint64_t want_last = usblog_targets[t].first_lba + usblog_targets[t].sector_cnt - 1u;
            if (first == usblog_targets[t].first_lba && last == want_last &&
                (uint64_t)cap_last_lba >= want_last) {
                m->target_first_lba = first;
                m->target_last_lba = last;
                m->target_max_slots = (usblog_targets[t].sector_cnt - SNAP_USBLOG_SLOT_SECTORS) /
                                      SNAP_USBLOG_SLOT_SECTORS;
                matched = 1;
                break;
            }
        }
    }
    if (!matched) {
        res->rc = -5;
        xhci_release(&m->x, &m->dev); xhci_stop(&m->x);
        return -1;
    }
    return 0;
}

static uint32_t build_slot_buffer(uint8_t *slot_buf, uint64_t seq,
                                  const struct snap_usblog_input *in)
{
    enum { async_offset = 320, async_words = 40 };
    memset(slot_buf, 0, SNAP_USBLOG_SLOT_BYTES);

    /* Linearize XNU console ring buffer into [HEADER + REPORT .. END]. */
    uint32_t cons_written = 0;
    if (in->console_ring && in->console_end && in->console_capacity &&
        (in->console_capacity & (in->console_capacity - 1u)) == 0) {
        uint64_t avail = in->console_end < in->console_capacity ? in->console_end : in->console_capacity;
        if (avail > SNAP_USBLOG_CONSOLE_MAX) avail = SNAP_USBLOG_CONSOLE_MAX;
        uint64_t start = in->console_end - avail;
        uint64_t mask = in->console_capacity - 1u;
        uint8_t *dst = slot_buf + SNAP_USBLOG_HEADER_BYTES + SNAP_USBLOG_REPORT_BYTES;
        for (uint64_t i = 0; i < avail; i++)
            dst[i] = in->console_ring[(start + i) & mask];
        cons_written = (uint32_t)avail;
    }

    /* Copy full 64 KiB report page. */
    if (in->report)
        memcpy(slot_buf + SNAP_USBLOG_HEADER_BYTES, in->report, SNAP_USBLOG_REPORT_BYTES);

    /* Optional little-endian loader profile in previously unused header space. */
    _Static_assert(SNAP_USBLOG_BOOT_PROFILE_OFFSET >= async_offset + async_words * sizeof(uint64_t),
                   "SNAPLOG boot profile overlaps async diagnostics");
    _Static_assert(SNAP_USBLOG_BOOT_PROFILE_OFFSET + sizeof(struct snap_usblog_boot_profile) <=
                   SNAP_USBLOG_HEADER_BYTES, "SNAPLOG boot profile overlaps report");
    if (in->boot_profile)
        memcpy(slot_buf + SNAP_USBLOG_BOOT_PROFILE_OFFSET, in->boot_profile,
               sizeof(*in->boot_profile));

#if SNAPBOOT_YOGA_USB_ROLE_TRACE
    _Static_assert(SNAP_USBLOG_USB_ROLE_TRACE_OFFSET >= async_offset + async_words * sizeof(uint64_t) &&
                   SNAP_USBLOG_USB_ROLE_TRACE_OFFSET + sizeof(struct snap_usblog_usb_role_trace) <=
                   SNAP_USBLOG_BOOT_PROFILE_OFFSET, "SNAPLOG USB role trace overlaps boot diagnostics");
    if (in->usb_role_trace)
        memcpy(slot_buf + SNAP_USBLOG_USB_ROLE_TRACE_OFFSET, in->usb_role_trace, sizeof(*in->usb_role_trace));
#endif

    /* Populate 4 KiB header (exact layout matched by tools/read-usb-log.py). */
    wr_le64(slot_buf + 0,   SNAP_USBLOG_ENTRY_MAGIC);
    wr_le64(slot_buf + 8,   SNAP_USBLOG_VERSION);
    wr_le64(slot_buf + 16,  seq);
    wr_le64(slot_buf + 24,  in->epoch_us);
    wr_le64(slot_buf + 32,  in->terminal);
    wr_le64(slot_buf + 40,  in->report_status);
    wr_le64(slot_buf + 48,  in->entered);
    wr_le64(slot_buf + 56,  in->pt_stage);
    wr_le64(slot_buf + 64,  in->async_index);
    wr_le64(slot_buf + 72,  in->last_phase);
    wr_le64(slot_buf + 80,  in->timer_hz);
    wr_le64(slot_buf + 88,  in->monitor_ran_ticks);
    wr_le64(slot_buf + 96,  in->report ? SNAP_USBLOG_REPORT_BYTES : 0u);
    wr_le64(slot_buf + 104, in->console_end);
    wr_le64(slot_buf + 112, cons_written);
    wr_le64(slot_buf + 120, in->async ? 1u : 0u);

    wr_le64(slot_buf + 128, in->trace_count);
    for (unsigned i = 0; i < 20u; i++)
        wr_le64(slot_buf + 136u + i * 8u, in->trace_history[i]);
    for (unsigned i = 0; i < 4u; i++)
        wr_le32(slot_buf + 296u + i * 4u, in->entry_code[i]);
    if (in->async) {
        for (unsigned i = 0; i < async_words; i++)
            wr_le64(slot_buf + async_offset + i * 8u, in->async[i]);
    }
    return cons_written;
}

struct snap_usblog_result snap_usb_write_log(uint8_t *dma_buf, uint64_t dma_bytes,
                                             const struct snap_usblog_input *in)
{
    struct snap_usblog_result res;
    memset(&res, 0, sizeof(res));
    if (!dma_buf || dma_bytes < SNAP_USBLOG_DMA_BYTES || !in) {
        res.step = 0; res.rc = -1;
        return res;
    }

    uint8_t *xhci_dma = dma_buf;
    uint8_t *slot_buf = dma_buf + (256u << 10);
    struct msc_ctx m;
    int found = 0;

    int probe_state[3] = { -1, -1, -1 };
    for (unsigned c = 0; c < 3u; c++)
        probe_state[c] = probe_xhci_has_device(yoga_xhci_bases[c], res.pre_portsc[c]);

    /* Keep the furthest-progress failure so an empty controller never masks a real error. */
    struct snap_usblog_result best = res;
    best.step = -1;

    /* Pass 1: prefer controllers with CCS=1 already latched. Pass 2: try remaining valid. */
    for (int pass = 0; pass < 2 && !found; pass++) {
        for (unsigned c = 0; c < 3u && !found; c++) {
            int p = probe_state[c];
            if (p < 0) continue;
            if (pass == 0 && p != 1) continue;
            if (pass == 1 && p == 1) continue;
            struct snap_usblog_result cur = res;
            if (msc_try_controller(&m, yoga_xhci_bases[c], xhci_dma, 256u << 10, &cur) == 0) {
                res = cur;
                found = 1;
            } else if (cur.step > best.step || (cur.step == best.step && p == 1)) {
                best = cur;
            }
        }
    }
    if (!found) {
        if (best.step >= 0) res = best;
        return res;
    }

    /* Read existing Superblock at m.target_first_lba + 0. */
    res.step = 15;
    int r = msc_read10(&m, (uint32_t)m.target_first_lba, 1u, m.io);
    if (r) { res.rc = r; goto done; }

    uint64_t next_slot = 0, total_writes = 0;
    if (rd_le64(m.io + 0) == SNAP_USBLOG_SB_MAGIC && rd_le64(m.io + 8) == SNAP_USBLOG_VERSION) {
        next_slot = rd_le64(m.io + 32);
        total_writes = rd_le64(m.io + 40);
    }
    if (next_slot >= m.target_max_slots) next_slot = 0;
    uint64_t slot = next_slot;
    uint64_t seq = total_writes + 1u;
    uint64_t slot_lba = m.target_first_lba + SNAP_USBLOG_SLOT_SECTORS + slot * SNAP_USBLOG_SLOT_SECTORS;
    if (slot_lba < m.target_first_lba || slot_lba + SNAP_USBLOG_SLOT_SECTORS > m.target_last_lba + 1u) {
        res.step = 16; res.rc = -1;
        goto done;
    }

    uint32_t cons_written = build_slot_buffer(slot_buf, seq, in);

    /* Write 256 KiB slot in 16 KiB (32-sector) chunks. */
    res.step = 17;
    for (uint32_t off_sec = 0; off_sec < SNAP_USBLOG_SLOT_SECTORS; off_sec += 32u) {
        r = msc_write10(&m, (uint32_t)(slot_lba + off_sec), 32u, slot_buf + off_sec * 512u);
        if (r) { res.rc = r; goto done; }
    }

    /* Update Superblock at m.target_first_lba + 0. */
    res.step = 18;
    memset(m.io, 0, 512);
    wr_le64(m.io + 0,  SNAP_USBLOG_SB_MAGIC);
    wr_le64(m.io + 8,  SNAP_USBLOG_VERSION);
    wr_le32(m.io + 16, SNAP_USBLOG_SLOT_SECTORS);
    wr_le32(m.io + 20, (uint32_t)m.target_max_slots);
    wr_le64(m.io + 24, slot);
    wr_le64(m.io + 32, (slot + 1u) % m.target_max_slots);
    wr_le64(m.io + 40, seq);
    wr_le64(m.io + 48, in->epoch_us);
    wr_le64(m.io + 56, cons_written);
    r = msc_write10(&m, (uint32_t)m.target_first_lba, 1u, m.io);
    if (r) { res.rc = r; goto done; }

    msc_sync_cache10(&m);

    res.ok = 1;
    res.slot = (uint32_t)slot;
    res.seq = seq;
    res.console_written = cons_written;

done:
    xhci_release(&m.x, &m.dev);
    /* Reset the USB port (Warm Port Reset for USB3 SuperSpeed, Port Reset for USB2)
     * and reset the xHCI controller before warm reboot so dual-mode UAS/BOT bridges
     * (like Realtek 0BDA:9201) return to default unconfigured state for Windows. */
    if (m.dev.port >= 1u && m.x.op) {
        uintptr_t psc_addr = m.x.op + 0x400u + 0x10u * (m.dev.port - 1u);
        uint32_t v = xhci_rd32(psc_addr);
        uint32_t speed = (v >> 10) & 0xfu;
        uint32_t rw_mask = (1u << 9) | (0x3u << 14) | (1u << 25) | (1u << 26) | (1u << 27);
        uint32_t rst_bit = (speed >= 4u) ? (1u << 31) : (1u << 4); /* WPR for SS, PR for HS/FS */
        xhci_wr32(psc_addr, (v & rw_mask) | rst_bit);
        xhci_delay_us(120000);
    }
    xhci_stop(&m.x);
    if (m.x.op) {
        xhci_wr32(m.x.op + 0x00u, (1u << 1)); /* USBCMD.HCRST */
        for (unsigned i = 0; i < 200u; i++) {
            if (!(xhci_rd32(m.x.op + 0x00u) & (1u << 1))) break;
            xhci_delay_us(1000);
        }
    }
    return res;
}
