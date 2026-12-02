/* SPDX-License-Identifier: MIT */
/* The WMI command encoders of the station connect. Part of qcc2072-assoc.c's
 * translation unit, included there in order; not compiled on its own. */

/* ------------------------------------------------------------------ WMI encoders */
size_t qcc2072_assoc_vdev_start(uint8_t *out, size_t cap, const struct qcc2072_assoc_vdev_start_args *a)
{
    if (!a || a->ssid_length > 32 || (a->ssid_length && !a->ssid)) return 0;
    size_t total = 4U + VDEV_START_BYTES + CHANNEL_BYTES + 4U;
    uint8_t *p = begin(out, cap, total, QCC2072_ASSOC_CMD_VDEV_START);
    if (!p) return 0;
    put32(p, cmd_tlv(TAG_VDEV_START, VDEV_START_BYTES));
    put32(p + 4, a->vdev_id); put32(p + 12, a->beacon_interval); put32(p + 60, a->bcn_tx_rate);
    put32(p + 16, a->dtim_period); put32(p + 68, a->num_noa_descriptors);
    put32(p + 80, a->pref_rx_streams); put32(p + 76, a->pref_tx_streams);
    put32(p + 88, a->cac_duration_ms); put32(p + 92, a->regdomain); put32(p + 84, a->he_ops);
    put32(p + 112, a->punct_bitmap); put32(p + 100, a->mbssid_flags); put32(p + 104, a->mbssid_tx_vdev_id);
    uint32_t flags = 0;
    if (a->ssid) { put32(p + 24, a->ssid_length); copy(p + 28, a->ssid, a->ssid_length); }
    if (a->hidden_ssid) flags |= 1U;        /* WMI_VDEV_START_HIDDEN_SSID */
    if (a->pmf_enabled) flags |= 2U;        /* WMI_VDEV_START_PMF_ENABLED */
    flags |= 8U;                            /* WMI_VDEV_START_LDPC_RX_ENABLED, always */
    put32(p + 20, flags);
    uint8_t *c = p + VDEV_START_BYTES;      /* ath12k_wmi_put_wmi_channel */
    uint32_t f1 = a->center_freq1, f2 = 0;
    if (a->mode == QCC2072_ASSOC_MODE_11BE_EHT320) {
        f2 = a->center_freq1; f1 = a->freq_mhz > a->center_freq1 ? a->center_freq1 + 80 : a->center_freq1 - 80;
    } else if (a->mode == QCC2072_ASSOC_MODE_11BE_EHT160 || a->mode == QCC2072_ASSOC_MODE_11AX_HE160) {
        f2 = a->center_freq1; f1 = a->freq_mhz > a->center_freq1 ? a->center_freq1 + 40 : a->center_freq1 - 40;
    }
    uint32_t info = a->mode & 0x3fU;
    if (a->passive) info |= 1U << 7;
    if (a->allow_ibss) info |= 1U << 8;
    if (a->allow_ht) info |= 1U << 11;
    if (a->allow_vht) info |= 1U << 12;
    if (a->allow_he) info |= 1U << 17;
    if (a->ht40plus) info |= 1U << 6;
    if (a->chan_radar) info |= 1U << 10;
    if (a->freq2_radar) info |= 1U << 16;
    put32(c, cmd_tlv(TAG_CHANNEL, CHANNEL_BYTES));
    put32(c + 4, a->freq_mhz); put32(c + 8, f1); put32(c + 12, f2); put32(c + 16, info);
    put32(c + 20, (a->max_power & 0xffU) << 8 | (a->max_reg_power & 0xffU) << 16);
    put32(c + 24, (a->max_antenna_gain & 0xffU) | (a->max_power & 0xffU) << 8);
    put32(c + CHANNEL_BYTES, tlv(TAG_ARRAY_STRUCT, 0)); /* empty NoA descriptor array */
    return total;
}

size_t qcc2072_assoc_peer_create(uint8_t *out, size_t cap, uint32_t vdev_id, const uint8_t peer[6])
{
    size_t total = 4U + PEER_CREATE_BYTES + 4U + MLO_CREATE_BYTES;
    uint8_t *p = peer ? begin(out, cap, total, QCC2072_ASSOC_CMD_PEER_CREATE) : 0;
    if (!p) return 0;
    put32(p, cmd_tlv(TAG_PEER_CREATE, PEER_CREATE_BYTES));
    put32(p + 4, vdev_id); mac8(p + 8, peer); put32(p + 16, 0U /* WMI_PEER_TYPE_DEFAULT */);
    p += PEER_CREATE_BYTES;
    put32(p, tlv(TAG_ARRAY_STRUCT, MLO_CREATE_BYTES));        /* always present */
    put32(p + 4, cmd_tlv(TAG_MLO_PEER_CREATE, MLO_CREATE_BYTES)); /* flags 0: not MLO */
    return total;
}

size_t qcc2072_assoc_peer_delete(uint8_t *out, size_t cap, uint32_t vdev_id, const uint8_t peer[6])
{
    uint8_t *p = peer ? begin(out, cap, 4U + PEER_DELETE_BYTES, QCC2072_ASSOC_CMD_PEER_DELETE) : 0;
    if (!p) return 0;
    put32(p, cmd_tlv(TAG_PEER_DELETE, PEER_DELETE_BYTES)); put32(p + 4, vdev_id); mac8(p + 8, peer);
    return 4U + PEER_DELETE_BYTES;
}

size_t qcc2072_assoc_mgmt_send(uint8_t *out, size_t cap, uint32_t vdev_id, uint32_t desc_id,
                               uint32_t chanfreq, uint64_t paddr, const uint8_t *frame, size_t frame_len)
{
    if (!frame || !frame_len || frame_len > 0xffffU) return 0;
    uint32_t inline_len = frame_len < MGMT_DOWNLOAD ? (uint32_t)frame_len : MGMT_DOWNLOAD;
    uint32_t aligned = round4(inline_len);
    size_t total = 4U + MGMT_SEND_BYTES + 4U + aligned;
    uint8_t *p = begin(out, cap, total, QCC2072_ASSOC_CMD_MGMT_TX_SEND);
    if (!p) return 0;
    put32(p, cmd_tlv(TAG_MGMT_TX_SEND, MGMT_SEND_BYTES));
    put32(p + 4, vdev_id); put32(p + 8, desc_id); put32(p + 12, chanfreq);
    put32(p + 16, (uint32_t)paddr); put32(p + 20, (uint32_t)(paddr >> 32));
    put32(p + 24, (uint32_t)frame_len); put32(p + 28, inline_len); /* tx_params_valid 0 */
    put32(p + MGMT_SEND_BYTES, tlv(TAG_ARRAY_BYTE, aligned));
    copy(p + MGMT_SEND_BYTES + 4, frame, inline_len);
    return total;
}

void qcc2072_assoc_peer_flags(const struct qcc2072_assoc_peer_args *a, uint32_t *flags, uint32_t *ext)
{
    uint32_t f = 0, e = 0;
    if (a->is_wme_set) {
        if (a->qos_flag) f |= PEER_QOS;
        if (a->apsd_flag) f |= PEER_APSD;
        if (a->ht_flag) f |= PEER_HT;
        if (a->bw_40) f |= PEER_40MHZ;
        if (a->bw_80) f |= PEER_80MHZ;
        if (a->bw_160) f |= PEER_160MHZ;
        if (a->bw_320) e |= PEER_EXT_320MHZ;
        if (a->stbc_flag) f |= PEER_STBC;
        if (a->ldpc_flag) f |= PEER_LDPC;
        if (a->static_mimops_flag) f |= PEER_STATIC_MIMOPS;
        if (a->dynamic_mimops_flag) f |= PEER_DYN_MIMOPS;
        if (a->spatial_mux_flag) f |= PEER_SPATIAL_MUX;
        if (a->vht_flag) f |= PEER_VHT;
        if (a->he_flag) f |= PEER_HE;
        if (a->twt_requester) f |= PEER_TWT_REQ;
        if (a->twt_responder) f |= PEER_TWT_RESP;
        if (a->eht_flag) e |= PEER_EXT_EHT;
    }
    /* 4-way handshake suppresses authorization; it comes with key installation. */
    if (a->auth_flag) f |= PEER_AUTH;
    if (a->need_ptk_4_way) {
        f |= PEER_NEED_PTK_4_WAY;
        if (!a->hw_crypto_disabled && a->is_assoc) f &= ~PEER_AUTH;
    }
    if (a->need_gtk_2_way) f |= PEER_NEED_GTK_2_WAY;
    if (a->safe_mode_enabled) f &= ~(PEER_NEED_PTK_4_WAY | PEER_NEED_GTK_2_WAY);
    if (a->is_pmf_enabled) f |= PEER_PMF;
    /* Target asserts if the node is HT with every MCS disabled. */
    if (!a->ht_count) f &= ~PEER_HT;
    *flags = f; *ext = e;
}

static void put_ppet(uint8_t *p, const struct qcc2072_assoc_ppet *t)
{
    put32(p, t->numss_m1); put32(p + 4, t->ru_bit_mask);
    for (unsigned i = 0; i < 8; i++) put32(p + 8 + 4 * i, t->ppet16_ppet8_ru3_ru0[i]);
}

size_t qcc2072_assoc_peer_assoc(uint8_t *out, size_t cap, const struct qcc2072_assoc_peer_args *a)
{
    if (!a || a->legacy_count > QCC2072_ASSOC_MAX_LEGACY || a->ht_count > QCC2072_ASSOC_MAX_HT_RATES ||
        a->he_mcs_count > QCC2072_ASSOC_MAX_HE_MCS || a->eht_mcs_count > QCC2072_ASSOC_MAX_EHT_MCS)
        return 0;
    uint32_t la = round4(a->legacy_count), ha = round4(a->ht_count);
    size_t total = 4U + PEER_ASSOC_BYTES + 4U + la + 4U + ha + VHT_RATE_BYTES +
                   4U + HE_RATE_BYTES * a->he_mcs_count + 4U + EHT_RATE_BYTES * a->eht_mcs_count + 8U;
    uint8_t *p = begin(out, cap, total, QCC2072_ASSOC_CMD_PEER_ASSOC);
    if (!p) return 0;
    uint32_t flags, ext;
    qcc2072_assoc_peer_flags(a, &flags, &ext);
    put32(p, cmd_tlv(TAG_PEER_ASSOC, PEER_ASSOC_BYTES));
    mac8(p + 4, a->peer_mac);
    put32(p + 12, a->vdev_id); put32(p + 16, a->peer_new_assoc); put32(p + 20, a->peer_associd);
    put32(p + 24, flags); put32(p + 28, a->peer_caps); put32(p + 32, a->peer_listen_intval);
    put32(p + 36, a->peer_ht_caps); put32(p + 40, a->peer_max_mpdu); put32(p + 44, a->peer_mpdu_density);
    put32(p + 48, a->peer_rate_caps); put32(p + 52, a->peer_nss); put32(p + 56, a->peer_vht_caps);
    put32(p + 60, a->peer_phymode);         /* +64 peer_ht_info[2] stays 0 */
    put32(p + 72, a->legacy_count); put32(p + 76, a->ht_count); put32(p + 80, a->peer_bw_rxnss_override);
    put_ppet(p + 84, &a->he_ppet);
    put32(p + 124, a->he_cap_macinfo[0]); put32(p + 128, a->he_ops);
    for (unsigned i = 0; i < 3; i++) put32(p + 132 + 4 * i, a->he_cap_phyinfo[i]);
    put32(p + 144, a->he_mcs_count); put32(p + 148, a->he_cap_macinfo[1]);
    put32(p + 152, a->he_cap_macinfo_internal); put32(p + 156, a->min_data_rate);
    put32(p + 160, a->he_caps_6ghz);        /* +164 sta_type, +168 bss_max_idle, +172 auth_mode: 0 */
    put32(p + 176, ext); put32(p + 180, a->punct_bitmap);
    put32(p + 184, a->eht_cap_mac[0]); put32(p + 188, a->eht_cap_mac[1]);
    for (unsigned i = 0; i < 3; i++) put32(p + 192 + 4 * i, a->eht_cap_phy[i]);
    if (a->eht_disable_mcs15) put32(p + 204, 0x40U); /* IEEE80211_EHT_OPER_MCS15_DISABLE */
    put_ppet(p + 208, &a->eht_ppet);
    uint8_t *q = p + PEER_ASSOC_BYTES;
    put32(q, tlv(TAG_ARRAY_BYTE, la)); copy(q + 4, a->legacy, a->legacy_count); q += 4 + la;
    put32(q, tlv(TAG_ARRAY_BYTE, ha)); copy(q + 4, a->ht, a->ht_count); q += 4 + ha;
    put32(q, cmd_tlv(TAG_VHT_RATE_SET, VHT_RATE_BYTES));
    if (a->vht_capable) { /* the firmware reads tx_mcs_set as the peer's RX capability */
        put32(q + 4, a->tx_max_rate); put32(q + 8, a->tx_mcs_set);
        put32(q + 12, a->rx_max_rate); put32(q + 16, a->rx_mcs_set);
    }
    q += VHT_RATE_BYTES;
    put32(q, tlv(TAG_ARRAY_STRUCT, HE_RATE_BYTES * a->he_mcs_count)); q += 4;
    for (unsigned i = 0; i < a->he_mcs_count; i++, q += HE_RATE_BYTES) {
        put32(q, cmd_tlv(TAG_HE_RATE_SET, HE_RATE_BYTES)); put32(q + 4, a->he_rx_mcs[i]); put32(q + 8, a->he_tx_mcs[i]);
    }
    put32(q, tlv(TAG_ARRAY_STRUCT, 0)); q += 4;                    /* ML params: none */
    put32(q, tlv(TAG_ARRAY_STRUCT, EHT_RATE_BYTES * a->eht_mcs_count)); q += 4;
    for (unsigned i = 0; i < a->eht_mcs_count; i++, q += EHT_RATE_BYTES) {
        put32(q, cmd_tlv(TAG_EHT_RATE_SET, EHT_RATE_BYTES)); put32(q + 4, a->eht_rx_mcs[i]); put32(q + 8, a->eht_tx_mcs[i]);
    }
    put32(q, tlv(TAG_ARRAY_STRUCT, 0));                             /* ML partners: none */
    return total;
}

size_t qcc2072_assoc_vdev_up(uint8_t *out, size_t cap, uint32_t vdev_id, uint32_t aid, const uint8_t bssid[6])
{
    uint8_t *p = bssid ? begin(out, cap, 4U + VDEV_UP_BYTES, QCC2072_ASSOC_CMD_VDEV_UP) : 0;
    if (!p) return 0;
    put32(p, cmd_tlv(TAG_VDEV_UP, VDEV_UP_BYTES)); put32(p + 4, vdev_id); put32(p + 8, aid); mac8(p + 12, bssid);
    return 4U + VDEV_UP_BYTES;
}

size_t qcc2072_assoc_install_key(uint8_t *out, size_t cap, uint32_t vdev_id, const uint8_t mac[6],
                                 uint32_t key_idx, uint32_t key_flags, uint32_t cipher,
                                 const uint8_t *key, uint32_t key_len)
{
    if (!mac || (key_len && !key) || key_len > 32) return 0;
    uint32_t aligned = round4(key_len);
    size_t total = 4U + INSTALL_KEY_BYTES + 4U + aligned;
    uint8_t *p = begin(out, cap, total, QCC2072_ASSOC_CMD_VDEV_INSTALL_KEY);
    if (!p) return 0;
    put32(p, cmd_tlv(TAG_INSTALL_KEY, INSTALL_KEY_BYTES));
    put32(p + 4, vdev_id); mac8(p + 8, mac); put32(p + 16, key_idx); put32(p + 20, key_flags);
    put32(p + 24, cipher);                  /* +28 key_rsc_counter: ath12k leaves it 0 */
    put32(p + 84, key_len);                 /* txmic/rxmic 0 for CCMP */
    put32(p + INSTALL_KEY_BYTES, tlv(TAG_ARRAY_BYTE, aligned));
    if (key_len) copy(p + INSTALL_KEY_BYTES + 4, key, key_len);
    return total;
}

size_t qcc2072_assoc_peer_set_param(uint8_t *out, size_t cap, uint32_t vdev_id, const uint8_t mac[6],
                                    uint32_t param, uint32_t value)
{
    uint8_t *p = mac ? begin(out, cap, 4U + PEER_PARAM_BYTES, QCC2072_ASSOC_CMD_PEER_SET_PARAM) : 0;
    if (!p) return 0;
    put32(p, cmd_tlv(TAG_PEER_SET_PARAM, PEER_PARAM_BYTES));
    put32(p + 4, vdev_id); mac8(p + 8, mac); put32(p + 16, param); put32(p + 20, value);
    return 4U + PEER_PARAM_BYTES;
}

static size_t three(uint8_t *out, size_t cap, uint32_t id, uint32_t tag, uint32_t a, uint32_t b, uint32_t c)
{
    uint8_t *p = begin(out, cap, 4U + PARAM_BYTES, id);
    if (!p) return 0;
    put32(p, cmd_tlv(tag, PARAM_BYTES)); put32(p + 4, a); put32(p + 8, b); put32(p + 12, c);
    return 4U + PARAM_BYTES;
}
size_t qcc2072_assoc_vdev_set_param(uint8_t *out, size_t cap, uint32_t vdev_id, uint32_t param, uint32_t value)
{
    return three(out, cap, QCC2072_ASSOC_CMD_VDEV_SET_PARAM, TAG_VDEV_SET_PARAM, vdev_id, param, value);
}
size_t qcc2072_assoc_pdev_set_param(uint8_t *out, size_t cap, uint32_t pdev_id, uint32_t param, uint32_t value)
{
    return three(out, cap, QCC2072_ASSOC_CMD_PDEV_SET_PARAM, TAG_PDEV_SET_PARAM, pdev_id, param, value);
}
size_t qcc2072_assoc_sta_ps_param(uint8_t *out, size_t cap, uint32_t vdev_id, uint32_t param, uint32_t value)
{
    return three(out, cap, QCC2072_ASSOC_CMD_STA_PS_PARAM, TAG_STA_PS_PARAM, vdev_id, param, value);
}
size_t qcc2072_assoc_sta_ps_mode(uint8_t *out, size_t cap, uint32_t vdev_id, uint32_t enable)
{
    uint8_t *p = begin(out, cap, 4U + PS_MODE_BYTES, QCC2072_ASSOC_CMD_STA_PS_MODE);
    if (!p) return 0;
    put32(p, cmd_tlv(TAG_STA_PS_MODE, PS_MODE_BYTES)); put32(p + 4, vdev_id); put32(p + 8, enable);
    return 4U + PS_MODE_BYTES;
}
static size_t vdev_only(uint8_t *out, size_t cap, uint32_t id, uint32_t tag, uint32_t vdev_id)
{
    uint8_t *p = begin(out, cap, 4U + VDEV_ID_BYTES, id);
    if (!p) return 0;
    put32(p, cmd_tlv(tag, VDEV_ID_BYTES)); put32(p + 4, vdev_id);
    return 4U + VDEV_ID_BYTES;
}
size_t qcc2072_assoc_vdev_down(uint8_t *out, size_t cap, uint32_t vdev_id)
{
    return vdev_only(out, cap, QCC2072_ASSOC_CMD_VDEV_DOWN, TAG_VDEV_DOWN, vdev_id);
}
size_t qcc2072_assoc_vdev_stop(uint8_t *out, size_t cap, uint32_t vdev_id)
{
    return vdev_only(out, cap, QCC2072_ASSOC_CMD_VDEV_STOP, TAG_VDEV_STOP, vdev_id);
}
size_t qcc2072_assoc_vdev_delete(uint8_t *out, size_t cap, uint32_t vdev_id)
{
    return vdev_only(out, cap, QCC2072_ASSOC_CMD_VDEV_DELETE, TAG_VDEV_DELETE, vdev_id);
}
size_t qcc2072_assoc_reorder_queue_setup(uint8_t *out, size_t cap, uint32_t vdev_id, const uint8_t mac[6],
                                         uint32_t tid, uint64_t queue, uint32_t ba_window_valid, uint32_t ba_window)
{
    uint8_t *p = mac ? begin(out, cap, 4U + REORDER_BYTES, QCC2072_ASSOC_CMD_PEER_REORDER_QUEUE_SETUP) : 0;
    if (!p) return 0;
    put32(p, cmd_tlv(TAG_REORDER_QUEUE_SETUP, REORDER_BYTES));
    put32(p + 4, vdev_id); mac8(p + 8, mac); put32(p + 16, tid);
    put32(p + 20, (uint32_t)queue); put32(p + 24, (uint32_t)(queue >> 32));
    put32(p + 28, tid); put32(p + 32, ba_window_valid); put32(p + 36, ba_window);
    return 4U + REORDER_BYTES;
}
size_t qcc2072_assoc_obss_spr(uint8_t *out, size_t cap, uint32_t vdev_id, uint32_t enable,
                              int32_t min_offset, int32_t max_offset)
{
    uint8_t *p = begin(out, cap, 4U + OBSS_BYTES, QCC2072_ASSOC_CMD_OBSS_SPR);
    if (!p) return 0;
    put32(p, cmd_tlv(TAG_OBSS_SPR, OBSS_BYTES)); /* +4 pdev_id: ath12k leaves it 0 */
    put32(p + 8, enable); put32(p + 12, (uint32_t)min_offset); put32(p + 16, (uint32_t)max_offset);
    put32(p + 20, vdev_id);
    return 4U + OBSS_BYTES;
}
