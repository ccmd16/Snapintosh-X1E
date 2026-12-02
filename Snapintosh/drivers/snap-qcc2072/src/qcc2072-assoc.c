/* SPDX-License-Identifier: MIT */
/* QCC2072 station connect: WMI encoders, 802.11 frames, event parsers and the connect
 * state machine. Wire layouts and values follow pinned ath12k c03c1a14 (wmi.c builders,
 * mac.c sequencing, dp.c/dp_rx.c peer setup, dp_htt.c peer map); mac80211 behaviour that
 * is not in the pin is marked "mac80211". Failure inventory: re/assoc/FAILURES.md;
 * byte-for-byte replay against ath12k's own functions: re/assoc/replay.py. */
#include "qcc2072-assoc.h"
#include "qcc2072-scan.h"

#define HTC_SEND_MAX 2040U
/* wmi.h enum wmi_tlv_tag */
#define TAG_ARRAY_BYTE 0x11U
#define TAG_ARRAY_STRUCT 0x12U
#define TAG_SERVICE_READY 0x20U
#define TAG_VDEV_START_RESP 0x28U
#define TAG_VDEV_STOPPED 0x29U
#define TAG_INSTALL_KEY_COMPLETE 0x2aU
#define TAG_PEER_STA_KICKOUT 0x2bU
#define TAG_MGMT_RX_HDR 0x2cU
#define TAG_ROAM_EVENT 0x30U
#define TAG_CHANNEL 0x50U
#define TAG_PDEV_SET_PARAM 0x52U
#define TAG_VDEV_DELETE 0x57U
#define TAG_VDEV_START 0x58U
#define TAG_VDEV_UP 0x5cU
#define TAG_VDEV_STOP 0x5dU
#define TAG_VDEV_DOWN 0x5eU
#define TAG_VDEV_SET_PARAM 0x5fU
#define TAG_INSTALL_KEY 0x60U
#define TAG_PEER_CREATE 0x61U
#define TAG_PEER_DELETE 0x62U
#define TAG_PEER_SET_PARAM 0x64U
#define TAG_PEER_ASSOC 0x65U
#define TAG_VHT_RATE_SET 0x66U
#define TAG_STA_PS_MODE 0x6cU
#define TAG_STA_PS_PARAM 0x6dU
#define TAG_MGMT_TX_SEND 0x1a6U
#define TAG_MGMT_TX_COMPL 0x1a7U
#define TAG_SERVICE_READY_EXT 0x1acU
#define TAG_PEER_ASSOC_CONF 0x1b2U
#define TAG_PEER_DELETE_RESP 0x1c3U
#define TAG_MAC_PHY_CAPS 0x210U
#define TAG_HW_MODE_CAPS 0x211U
#define TAG_SOC_HW_MODE_CAPS 0x212U
#define TAG_REORDER_QUEUE_SETUP 0x225U
#define TAG_HE_RATE_SET 0x285U
#define TAG_OBSS_SPR 0x2efU
#define TAG_EHT_RATE_SET 0x3c4U
#define TAG_MLO_PEER_CREATE 0x3d5U
/* wmi.h struct sizes, TLV header included where ath12k's struct has one. */
#define VDEV_START_BYTES 116U   /* wmi_vdev_start_request_cmd */
#define CHANNEL_BYTES 28U       /* ath12k_wmi_channel_params */
#define PEER_CREATE_BYTES 20U   /* wmi_peer_create_cmd */
#define MLO_CREATE_BYTES 8U     /* wmi_peer_create_mlo_params */
#define MGMT_SEND_BYTES 36U     /* wmi_mgmt_send_cmd */
#define PEER_ASSOC_BYTES 248U   /* wmi_peer_assoc_complete_cmd */
#define VHT_RATE_BYTES 24U      /* ath12k_wmi_vht_rate_set_params */
#define HE_RATE_BYTES 12U       /* ath12k_wmi_he_rate_set_params */
#define EHT_RATE_BYTES 12U      /* ath12k_wmi_eht_rate_set_params */
#define VDEV_UP_BYTES 36U       /* wmi_vdev_up_cmd */
#define INSTALL_KEY_BYTES 104U  /* wmi_vdev_install_key_cmd */
#define PEER_PARAM_BYTES 24U    /* wmi_peer_set_param_cmd */
#define PARAM_BYTES 16U         /* vdev/pdev set param, sta powersave param */
#define PS_MODE_BYTES 12U       /* wmi_pdev_set_ps_mode_cmd */
#define VDEV_ID_BYTES 8U        /* vdev down/stop/delete */
#define PEER_DELETE_BYTES 16U   /* wmi_peer_delete_cmd */
#define REORDER_BYTES 40U       /* wmi_peer_reorder_queue_setup_cmd */
#define OBSS_BYTES 24U          /* wmi_obss_spatial_reuse_params_cmd */
#define MGMT_DOWNLOAD 64U       /* WMI_MGMT_SEND_DOWNLD_LEN */
/* wmi.h peer flags */
#define PEER_AUTH 0x1U
#define PEER_QOS 0x2U
#define PEER_NEED_PTK_4_WAY 0x4U
#define PEER_NEED_GTK_2_WAY 0x10U
#define PEER_HE 0x400U
#define PEER_APSD 0x800U
#define PEER_HT 0x1000U
#define PEER_40MHZ 0x2000U
#define PEER_STBC 0x8000U
#define PEER_LDPC 0x10000U
#define PEER_DYN_MIMOPS 0x20000U
#define PEER_STATIC_MIMOPS 0x40000U
#define PEER_SPATIAL_MUX 0x200000U
#define PEER_TWT_REQ 0x400000U
#define PEER_TWT_RESP 0x800000U
#define PEER_VHT 0x2000000U
#define PEER_80MHZ 0x4000000U
#define PEER_PMF 0x8000000U
#define PEER_160MHZ 0x40000000U
#define PEER_EXT_EHT 0x1U
#define PEER_EXT_320MHZ 0x2U
/* timeouts (ms): ath12k waits and mac80211 auth/assoc timers */
#define T_PEER_MAP 3000U        /* ath12k_wait_for_peer_created (peer.c, unpinned) */
#define T_VDEV 5000U            /* ATH12K_VDEV_SETUP_TIMEOUT_HZ */
#define T_ASSOC_CONF 1000U      /* ath12k_mac_peer_assoc */
#define T_KEY 1000U             /* ath12k_install_key */
#define T_PEER_DELETE 3000U     /* ath12k_wait_for_peer_delete_done (peer.c, unpinned) */
#define T_MGMT 500U             /* IEEE80211_{AUTH,ASSOC}_TIMEOUT_LONG (mac80211) */
#define T_MGMT_ACKED 100U       /* IEEE80211_{AUTH,ASSOC}_TIMEOUT_SHORT (mac80211) */
#define MGMT_TRIES 3U           /* IEEE80211_{AUTH,ASSOC}_MAX_TRIES (mac80211) */
#define T_DEAUTH 1000U
#define T_SLOT 1000U
#define T_AUTHORIZE 20000U
#define T_COMEBACK_MAX 2000U
#define LISTEN_INTERVAL 5U      /* ATH12K_MAX_HW_LISTEN_INTERVAL -> hw.conf.listen_interval */

/* ------------------------------------------------------------------ helpers */
static void put16(uint8_t *p, uint32_t v) { p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); }
static void put32(uint8_t *p, uint32_t v)
{
    p[0] = (uint8_t)v; p[1] = (uint8_t)(v >> 8); p[2] = (uint8_t)(v >> 16); p[3] = (uint8_t)(v >> 24);
}
static uint32_t get16(const uint8_t *p) { return (uint32_t)p[0] | (uint32_t)p[1] << 8; }
static uint32_t get32(const uint8_t *p)
{
    return (uint32_t)p[0] | (uint32_t)p[1] << 8 | (uint32_t)p[2] << 16 | (uint32_t)p[3] << 24;
}
static void zero(void *v, size_t n) { volatile uint8_t *p = (volatile uint8_t *)v; while (n--) *p++ = 0; }
static void copy(void *d, const void *s, size_t n)
{
    uint8_t *a = (uint8_t *)d; const uint8_t *b = (const uint8_t *)s;
    while (n--) *a++ = *b++;
}
static int same(const uint8_t *a, const uint8_t *b, size_t n)
{
    unsigned d = 0;
    while (n--) d |= (unsigned)(*a++ ^ *b++);
    return !d;
}
static int unicast(const uint8_t *m) { return !(m[0] & 1) && (m[0] | m[1] | m[2] | m[3] | m[4] | m[5]); }
static uint32_t tlv(uint32_t tag, uint32_t len) { return tag << 16 | (len & 0xffffU); }
/* ath12k_wmi_tlv_cmd_hdr: the length excludes the TLV header itself. */
static uint32_t cmd_tlv(uint32_t tag, uint32_t bytes) { return tlv(tag, bytes - 4U); }
static uint32_t round4(uint32_t n) { return (n + 3U) & ~3U; }
static unsigned popcount(uint32_t v) { unsigned n = 0; while (v) { n += v & 1U; v >>= 1; } return n; }
static uint8_t *begin(uint8_t *out, size_t cap, size_t total, uint32_t id)
{
    if (!out || total > cap || total > HTC_SEND_MAX) return 0;
    zero(out, total);
    put32(out, id);
    return out + 4;
}
static void mac8(uint8_t *p, const uint8_t *mac) { copy(p, mac, 6); } /* + 2 pad bytes left zero */

#include "qcc2072-assoc/wmi-encoders.c"

#include "qcc2072-assoc/event-decoders.c"

#include "qcc2072-assoc/frames.c"


#include "qcc2072-assoc/state-machine.c"

#include "qcc2072-assoc/events.c"
