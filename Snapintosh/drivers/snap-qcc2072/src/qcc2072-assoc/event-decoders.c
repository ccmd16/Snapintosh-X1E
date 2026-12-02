/* SPDX-License-Identifier: MIT */
/* Decoders for the WMI and HTT events the connect waits on, and the firmware's PHY
 * capabilities. Part of qcc2072-assoc.c's translation unit, included there in order;
 * not compiled on its own. */

/* ------------------------------------------------------------------ event parsers */
/* ath12k_wmi_tlv_parse: top-level TLVs, tb[tag] = last occurrence, min_len per policy. */
static int fixed(const uint8_t *ev, size_t n, uint32_t id, uint32_t tag, uint32_t min_len,
                 const uint8_t **body, uint32_t *len)
{
    if (!ev || n < 4 || n > HTC_SEND_MAX) return QCC2072_BAD_WIRE;
    if ((get32(ev) & 0xffffffU) != id) return QCC2072_BAD_STATE;
    const uint8_t *p = ev + 4, *found = 0;
    size_t left = n - 4;
    uint32_t found_len = 0;
    while (left) {
        if (left < 4) return QCC2072_BAD_WIRE;
        uint32_t h = get32(p), t = h >> 16, l = h & 0xffffU;
        p += 4; left -= 4;
        if (l > left) return QCC2072_BAD_WIRE;
        if (t == tag) {
            if (l < min_len) return QCC2072_BAD_WIRE;
            found = p; found_len = l;
        }
        p += l; left -= l;
    }
    if (!found) return QCC2072_BAD_WIRE;
    *body = found; *len = found_len;
    return 0;
}

int qcc2072_assoc_parse_vdev_start_resp(const uint8_t *ev, size_t n, struct qcc2072_assoc_vdev_start_resp *o)
{
    const uint8_t *b = 0; uint32_t l = 0;
    int rc = o ? fixed(ev, n, QCC2072_ASSOC_EV_VDEV_START_RESP, TAG_VDEV_START_RESP, 40, &b, &l) : QCC2072_INVALID_ARGUMENT;
    if (rc) return rc;
    o->vdev_id = get32(b); o->requestor_id = get32(b + 4); o->resp_type = get32(b + 8);
    o->status = get32(b + 12); o->chain_mask = get32(b + 16); o->smps_mode = get32(b + 20);
    o->pdev_id = get32(b + 24); o->cfgd_tx_streams = get32(b + 28); o->cfgd_rx_streams = get32(b + 32);
    o->max_allowed_tx_power = (int32_t)get32(b + 36);
    return 0;
}
int qcc2072_assoc_parse_vdev_stopped(const uint8_t *ev, size_t n, uint32_t *vdev_id)
{
    const uint8_t *b = 0; uint32_t l = 0;
    int rc = vdev_id ? fixed(ev, n, QCC2072_ASSOC_EV_VDEV_STOPPED, TAG_VDEV_STOPPED, 4, &b, &l) : QCC2072_INVALID_ARGUMENT;
    if (!rc) *vdev_id = get32(b);
    return rc;
}
int qcc2072_assoc_parse_key_complete(const uint8_t *ev, size_t n, struct qcc2072_assoc_key_complete *o)
{
    const uint8_t *b = 0; uint32_t l = 0;
    int rc = o ? fixed(ev, n, QCC2072_ASSOC_EV_INSTALL_KEY_COMPLETE, TAG_INSTALL_KEY_COMPLETE, 24, &b, &l)
               : QCC2072_INVALID_ARGUMENT;
    if (rc) return rc;
    o->vdev_id = get32(b); copy(o->mac, b + 4, 6); o->key_idx = get32(b + 12);
    o->key_flags = get32(b + 16); o->status = get32(b + 20);
    return 0;
}
int qcc2072_assoc_parse_peer_event(const uint8_t *ev, size_t n, struct qcc2072_assoc_peer_event *o)
{
    const uint8_t *b = 0; uint32_t l = 0;
    if (!o || !ev || n < 4) return o ? QCC2072_BAD_WIRE : QCC2072_INVALID_ARGUMENT;
    zero(o, sizeof(*o));
    uint32_t id = get32(ev) & 0xffffffU;
    int rc;
    if (id == QCC2072_ASSOC_EV_PEER_STA_KICKOUT) {
        if ((rc = fixed(ev, n, id, TAG_PEER_STA_KICKOUT, 16, &b, &l))) return rc;
        copy(o->mac, b, 6); o->reason = get32(b + 8); o->rssi = (int32_t)get32(b + 12);
        return 0;
    }
    if (id == QCC2072_ASSOC_EV_PEER_ASSOC_CONF) rc = fixed(ev, n, id, TAG_PEER_ASSOC_CONF, 12, &b, &l);
    else if (id == QCC2072_ASSOC_EV_PEER_DELETE_RESP) rc = fixed(ev, n, id, TAG_PEER_DELETE_RESP, 12, &b, &l);
    else return QCC2072_BAD_STATE;
    if (rc) return rc;
    o->vdev_id = get32(b); copy(o->mac, b + 4, 6);
    return 0;
}
int qcc2072_assoc_parse_mgmt_tx_done(const uint8_t *ev, size_t n, struct qcc2072_assoc_mgmt_tx_done *o)
{
    const uint8_t *b = 0; uint32_t l = 0;
    int rc = o ? fixed(ev, n, QCC2072_ASSOC_EV_MGMT_TX_COMPLETION, TAG_MGMT_TX_COMPL, 20, &b, &l)
               : QCC2072_INVALID_ARGUMENT;
    if (rc) return rc;
    o->desc_id = get32(b); o->status = get32(b + 4); o->pdev_id = get32(b + 8);
    o->ppdu_id = get32(b + 12); o->ack_rssi = get32(b + 16);
    return 0;
}
int qcc2072_assoc_parse_roam(const uint8_t *ev, size_t n, struct qcc2072_assoc_peer_event *o)
{
    const uint8_t *b = 0; uint32_t l = 0;
    if (!o) return QCC2072_INVALID_ARGUMENT;
    zero(o, sizeof(*o));
    int rc = fixed(ev, n, QCC2072_ASSOC_EV_ROAM, TAG_ROAM_EVENT, 12, &b, &l);
    if (rc) return rc;
    o->vdev_id = get32(b); o->reason = get32(b + 4) & 0xfU; o->rssi = (int32_t)get32(b + 8);
    return 0;
}
/* ath12k_pull_mgmt_rx_params_tlv: MGMT_RX_HDR + the first ARRAY_BYTE is the frame. */
int qcc2072_assoc_parse_mgmt_rx(const uint8_t *ev, size_t n, struct qcc2072_assoc_mgmt_rx *o)
{
    if (!o) return QCC2072_INVALID_ARGUMENT;
    zero(o, sizeof(*o));
    if (!ev || n < 4 || n > HTC_SEND_MAX) return QCC2072_BAD_WIRE;
    if ((get32(ev) & 0xffffffU) != QCC2072_ASSOC_EV_MGMT_RX) return QCC2072_BAD_STATE;
    const uint8_t *p = ev + 4, *hdr = 0, *frame = 0;
    size_t left = n - 4;
    uint32_t frame_space = 0;
    while (left) {
        if (left < 4) return QCC2072_BAD_WIRE;
        uint32_t h = get32(p), t = h >> 16, l = h & 0xffffU;
        p += 4; left -= 4;
        if (l > left) return QCC2072_BAD_WIRE;
        if (t == TAG_MGMT_RX_HDR) { if (l < 68) return QCC2072_BAD_WIRE; hdr = p; }
        else if (t == TAG_ARRAY_BYTE && !frame) { frame = p; frame_space = l; }
        p += l; left -= l;
    }
    if (!hdr || !frame) return QCC2072_BAD_WIRE;
    o->channel = get32(hdr); o->snr = get32(hdr + 4); o->rate = get32(hdr + 8); o->phy_mode = get32(hdr + 12);
    o->length = get32(hdr + 16); o->status = get32(hdr + 20); o->flags = get32(hdr + 40);
    o->rssi = (int32_t)get32(hdr + 44); o->pdev_id = get32(hdr + 60); o->chan_freq = get32(hdr + 64);
    if (o->length > frame_space) return QCC2072_BAD_WIRE;
    o->frame = frame;
    return 0;
}
int qcc2072_assoc_parse_htt_peer(const uint8_t *m, size_t n, struct qcc2072_assoc_peer_map *o)
{
    if (!o) return QCC2072_INVALID_ARGUMENT;
    zero(o, sizeof(*o));
    if (!m || n < 4) return QCC2072_BAD_WIRE;
    uint32_t info = get32(m), type = info & 0xffU;
    o->type = type;
    if (type == QCC2072_ASSOC_HTT_PEER_UNMAP || type == QCC2072_ASSOC_HTT_PEER_UNMAP2) {
        if (n < 12) return QCC2072_BAD_WIRE;
        o->unmap = 1; o->vdev_id = (info >> 8) & 0xffU; o->peer_id = info >> 16;
        copy(o->mac, m + 4, 4); put16(o->mac + 4, get32(m + 8) & 0xffffU);
        return 0;
    }
    if (type != QCC2072_ASSOC_HTT_PEER_MAP && type != QCC2072_ASSOC_HTT_PEER_MAP2 &&
        type != QCC2072_ASSOC_HTT_PEER_MAP3) return QCC2072_BAD_STATE;
    if (n < (type == QCC2072_ASSOC_HTT_PEER_MAP ? 12U : 16U)) return QCC2072_BAD_WIRE;
    uint32_t info1 = get32(m + 8), info2 = n >= 16 ? get32(m + 12) : 0;
    o->vdev_id = (info >> 8) & 0xffU; o->peer_id = info >> 16;
    copy(o->mac, m + 4, 4); put16(o->mac + 4, info1 & 0xffffU); /* ath12k_dp_get_mac_addr */
    if (type == QCC2072_ASSOC_HTT_PEER_MAP2) { o->ast_hash = info2 & 0xffffU; o->hw_peer_id = info1 >> 16; }
    else if (type == QCC2072_ASSOC_HTT_PEER_MAP3) { o->ast_hash = info2 >> 16; o->hw_peer_id = info2 & 0xffffU; }
    return 0;
}

/* ------------------------------------------------------------------ capabilities */
static const int8_t hw_mode_priority[6] = {5, 1, 4, 3, 0, 2}; /* ath12k_hw_mode_pri_map */

static unsigned fls32(uint32_t v) { unsigned n = 0; while (v) { n++; v >>= 1; } return n; }

int qcc2072_assoc_parse_caps(const uint8_t *ev, size_t n, struct qcc2072_assoc_caps *c)
{
    const uint8_t *b = 0; uint32_t l = 0;
    if (!c) return QCC2072_INVALID_ARGUMENT;
    if (!fixed(ev, n, QCC2072_ASSOC_EV_SERVICE_READY, TAG_SERVICE_READY, 60, &b, &l)) {
        c->num_rf_chains = get32(b + 36); c->hw_min_tx_power = get32(b + 52); c->hw_max_tx_power = get32(b + 56);
        c->service_ready = 1;
        return 0;
    }
    int rc = fixed(ev, n, QCC2072_ASSOC_EV_SERVICE_READY_EXT, TAG_SERVICE_READY_EXT, 4, &b, &l);
    if (rc) return rc;
    /* Walk the top-level arrays: HW_MODE_CAPABILITIES and MAC_PHY_CAPABILITIES entries. */
    const uint8_t *modes[16], *phys[16];
    unsigned mode_count = 0, phy_count = 0, num_hw_modes = 0;
    const uint8_t *p = ev + 4;
    size_t left = n - 4;
    while (left >= 4) {
        uint32_t h = get32(p), t = h >> 16, tl = h & 0xffffU;
        p += 4; left -= 4;
        if (tl > left) return QCC2072_BAD_WIRE;
        if (t == TAG_SOC_HW_MODE_CAPS && tl >= 8) num_hw_modes = get32(p);
        if (t == TAG_ARRAY_STRUCT) {
            const uint8_t *q = p; size_t r = tl;
            while (r >= 4) {
                uint32_t ih = get32(q), it = ih >> 16, il = ih & 0xffffU;
                q += 4; r -= 4;
                if (il > r) return QCC2072_BAD_WIRE;
                if (it == TAG_HW_MODE_CAPS && il >= 12 && mode_count < 16) modes[mode_count++] = q;
                if (it == TAG_MAC_PHY_CAPS && il >= 88 && phy_count < 16) phys[phy_count++] = q;
                q += il; r -= il;
            }
        }
        p += tl; left -= tl;
    }
    if (!mode_count || !phy_count) return QCC2072_BAD_WIRE;
    if (num_hw_modes && num_hw_modes < mode_count) mode_count = num_hw_modes;
    /* ath12k_wmi_hw_mode_caps: lowest priority value among known modes. */
    uint32_t preferred = 0xffffffffU; int best = 99;
    for (unsigned i = 0; i < mode_count; i++) {
        uint32_t m = get32(modes[i]);
        if (m < 6 && hw_mode_priority[m] < best) { best = hw_mode_priority[m]; preferred = m; }
    }
    if (preferred == 0xffffffffU) return QCC2072_RUNTIME_UNSUPPORTED;
    /* ath12k_pull_mac_phy_cap_svc_ready_ext: phy_idx = fls(phy_map of the previous mode). */
    unsigned idx = 0, hw = 0, phy_map = 0;
    for (; hw < mode_count; hw++) {
        if (get32(modes[hw]) == preferred) { phy_map = get32(modes[hw] + 4); break; }
        idx = fls32(get32(modes[hw] + 4));
    }
    zero(c->ht_cap_info, sizeof(c->ht_cap_info));
    c->supported_bands = 0; c->vht_cap = 0; c->tx_chainmask = c->rx_chainmask = 0;
    for (unsigned phy = 0; phy < 32 && (phy_map >> phy); phy++) {
        if (!(phy_map & (1U << phy))) continue;
        if (idx + phy >= phy_count) break;
        const uint8_t *m = phys[idx + phy];
        uint32_t bands = get32(m + 16);
        c->supported_bands |= bands; c->ampdu_density = get32(m + 20);
        if (bands & 1U) { c->tx_chainmask = get32(m + 48); c->rx_chainmask = get32(m + 52); c->ht_cap_info[0] = get32(m + 28); }
        if (bands & 2U) {
            c->vht_cap = get32(m + 64); c->tx_chainmask = get32(m + 80); c->rx_chainmask = get32(m + 84);
            c->ht_cap_info[1] = get32(m + 60);
        }
    }
    if (!(c->supported_bands & 3U)) return QCC2072_BAD_WIRE;
    c->preferred_hw_mode = preferred; c->ext_ready = 1;
    return 0;
}

int qcc2072_assoc_own_ht(const struct qcc2072_assoc_caps *c, unsigned band, struct qcc2072_assoc_ht *sband,
                         struct qcc2072_assoc_ht *req)
{
    if (!c || !sband || band > 1) return QCC2072_INVALID_ARGUMENT;
    zero(sband, sizeof(*sband));
    if (req) zero(req, sizeof(*req));
    uint32_t w = c->ht_cap_info[band];
    if (!c->ext_ready || !(c->supported_bands & (1U << band)) || !(w & 0x1U)) return QCC2072_RUNTIME_UNSUPPORTED;
    /* ath12k_create_ht_cap */
    uint16_t cap = 0x0002U | 0x1000U;         /* SUP_WIDTH_20_40 | DSSSCCK40; SM_PS static (0) */
    if (w & 0x2U) cap |= 0x0020U;             /* HT20_SGI -> SGI_20 */
    if (w & 0x800U) cap |= 0x0040U;           /* HT40_SGI -> SGI_40 */
    if (w & 0x4U) cap |= 1U << 2;             /* DYNAMIC_SMPS -> SM_PS dynamic */
    if (w & 0x8U) cap |= 0x0080U;             /* TX_STBC */
    if (w & 0x30U) cap |= (uint16_t)((((w & 0x30U) >> 4) << 8) & 0x0300U);
    if (w & 0x1000U) cap |= 0x0001U;          /* RX_LDPC -> LDPC_CODING */
    if (w & 0x80U) cap |= 0x8000U;            /* L_SIG_TXOP_PROT */
    if (c->vht_cap & 0x3U) cap |= 0x0800U;    /* WMI_VHT_CAP_MAX_MPDU_LEN_MASK -> MAX_AMSDU */
    sband->cap = cap; sband->ampdu_factor = 3; sband->ampdu_density = 0; sband->tx_params = 1;
    unsigned shift = 0;
    while (shift < 32 && c->rx_chainmask && !(c->rx_chainmask & (1U << shift))) shift++;
    uint32_t mask = shift < 32 ? c->rx_chainmask >> shift : 0, chains = popcount(c->rx_chainmask);
    for (unsigned i = 0; i < chains && i < 10; i++) if (mask & (1U << i)) sband->rx_mask[i] = 0xff;
    if (req) { /* mac80211 ieee80211_add_ht_ie: 20 MHz limit, SMPS off */
        *req = *sband;
        req->cap &= (uint16_t)~(0x0002U | 0x0040U | 0x000cU);
        req->cap |= 3U << 2;
    }
    return 0;
}
