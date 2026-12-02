/* SPDX-License-Identifier: MIT */
/* The connect state machine: its programs, step builder and waits, and the init, connect,
 * control, poll and abort entry points. Part of qcc2072-assoc.c's translation unit,
 * included there in order; not compiled on its own. */

/* ------------------------------------------------------------------ state machine */
enum { OP_NONE, OP_PDEV, OP_VDEV_PARAM, OP_STA_PS, OP_PS_MODE, OP_VDEV_CREATE, OP_PEER_CREATE,
       OP_PEER_PARAM, OP_REO, OP_VDEV_START, OP_AUTH, OP_ASSOC, OP_DEAUTH, OP_PEER_ASSOC,
       OP_VDEV_UP, OP_OBSS, OP_KEY, OP_KEY_DELETE, OP_AUTHORIZE, OP_VDEV_DOWN, OP_VDEV_STOP,
       OP_REO_RELEASE, OP_PEER_DELETE, OP_MARK };
enum { W_NONE, W_PEER_MAP, W_START, W_ASSOC_CONF, W_KEY, W_STOPPED, W_DELETED, W_MGMT, W_MGMT_DONE };
enum { PROG_NONE, PROG_CONNECT, PROG_ASSOCIATE, PROG_CONTROL, PROG_TEARDOWN };
const char *qcc2072_assoc_state_name(unsigned v)
{
    static const char *const n[] = {"IDLE", "CONNECTING", "ASSOCIATED", "AUTHORIZED", "TEARDOWN", "WEDGED"};
    return v < sizeof(n) / sizeof(n[0]) ? n[v] : "?";
}
const char *qcc2072_assoc_op_name(unsigned v)
{
    static const char *const n[] = {"-", "PDEV_SET_PARAM", "VDEV_SET_PARAM", "STA_PS_PARAM", "STA_PS_MODE",
        "VDEV_CREATE", "PEER_CREATE", "PEER_SET_PARAM", "REORDER_QUEUE_SETUP", "VDEV_START", "AUTH", "ASSOC_REQ",
        "DEAUTH", "PEER_ASSOC", "VDEV_UP", "OBSS_SPR", "INSTALL_KEY", "DELETE_KEY", "AUTHORIZE", "VDEV_DOWN",
        "VDEV_STOP", "REO_RELEASE", "PEER_DELETE", "MARK"};
    return v < sizeof(n) / sizeof(n[0]) ? n[v] : "?";
}
const char *qcc2072_assoc_wait_name(unsigned v)
{
    static const char *const n[] = {"-", "HTT_PEER_MAP", "VDEV_START_RESP", "PEER_ASSOC_CONF", "INSTALL_KEY_COMPLETE",
        "VDEV_STOPPED", "PEER_DELETE_RESP+UNMAP", "MGMT_TX_COMPLETION+RESPONSE", "MGMT_TX_COMPLETION"};
    return v < sizeof(n) / sizeof(n[0]) ? n[v] : "?";
}
const char *qcc2072_assoc_kind_name(uint32_t detail)
{
    static const char *const n[] = {"none", "timeout", "firmware refused", "AP refused", "not acknowledged",
        "AP deauth/disassoc", "kickout/beacon miss", "hook failed", "local", "not authorized in time"};
    unsigned k = (detail >> 8) & 0xffU;
    return k < sizeof(n) / sizeof(n[0]) ? n[k] : "?";
}
const char *qcc2072_assoc_prog_name(unsigned v)
{
    static const char *const n[] = {"-", "connect", "associate", "control", "teardown"};
    return v < sizeof(n) / sizeof(n[0]) ? n[v] : "?";
}
enum { MARK_RADIO = 1, MARK_VDEV_CONFIG, MARK_TXPOWER_2G, MARK_TXPOWER_5G };
/* s->response for the current wait: 0 none, 1 done, 2 refused, 3 comeback (assoc status 30). */

static void notify(struct qcc2072_assoc *s, uint32_t type, int32_t status, uint64_t transaction,
                   uint64_t link, uint16_t reason, uint32_t detail)
{
    if (s->notice_count >= 8) { s->bad_events++; return; }
    struct qcc2072_assoc_notice *n = &s->notices[(s->notice_read + s->notice_count) & 7U];
    zero(n, sizeof(*n));
    n->type = type; n->status = status; n->transaction = transaction; n->link_transaction = link;
    n->reason = reason; n->aid = s->aid; n->detail = detail;
    s->notice_count++;
}
static void add(struct qcc2072_assoc *s, uint8_t op, uint8_t wait, uint32_t a, uint32_t b)
{
    if (s->prog_len < sizeof(s->prog) / sizeof(s->prog[0])) {
        struct qcc2072_assoc_step *t = &s->prog[s->prog_len++];
        t->op = op; t->wait = wait; t->pad = 0; t->a = a; t->b = b;
    }
}
static void program(struct qcc2072_assoc *s, uint8_t kind)
{
    zero(s->prog, sizeof(s->prog));
    s->prog_len = 0; s->pc = 0; s->prog_kind = kind; s->wait = W_NONE; s->deadline = 0;
    s->slot_deadline = 0; s->mgmt_retry_at = 0;
}
static void wipe_cmd(struct qcc2072_assoc *s) { zero(s->cmd, sizeof(s->cmd)); s->cmd_length = 0; s->cmd_has_key = 0; }
static unsigned band_of(const struct qcc2072_assoc *s) { return s->link.freq_mhz < 3000 ? 0U : 1U; }
static int channel_ok(uint16_t mhz) { return (mhz >= 2412 && mhz <= 2484) || (mhz >= 5150 && mhz <= 5885); }
static unsigned lowest(uint32_t v) { unsigned i = 0; if (!v) return 0; while (!(v & 1U)) { v >>= 1; i++; } return i; }

/* ath12k_mac_get_rate_hw_value(sband->bitrates[__ffs(basic_rates)]):
 * ATH12K_HW_RATE_CODE(hw_value, 0, CCK or OFDM preamble). hw.h ATH12K_HW_RATE_* values. */
static uint32_t hw_rate_code(unsigned band, unsigned index)
{
    static const uint8_t hw_value[12] = {3, 2, 1, 0, 3, 7, 2, 6, 1, 5, 0, 4};
    unsigned j = index + sband_first(band);
    if (j >= 12) j = sband_first(band);
    return 1U << 28 | (j < 4 ? 1U : 0U) << 8 | hw_value[j];
}

/* ath12k_peer_assoc_prepare for a 20 MHz legacy/HT link (mac.c peer_assoc_h_*), with
 * mac80211's link_sta derived from the association response (beacon fallback for
 * missing elements), plus the BSS parameters mac80211 notifies at association. */
static void derive_peer(struct qcc2072_assoc *s)
{
    struct qcc2072_assoc_peer_args *a = &s->peer;
    struct qcc2072_assoc_ies resp, bcn;
    struct qcc2072_assoc_ht own;
    unsigned band = band_of(s);
    zero(a, sizeof(*a));
    (void)qcc2072_assoc_parse_ies(s->resp_ies, s->resp_ie_length, &resp);
    (void)qcc2072_assoc_parse_ies(s->link.ies, s->link.ie_length, &bcn);
    if (!resp.ie[QCC2072_ASSOC_IE_RATES] && !resp.ie[QCC2072_ASSOC_IE_EXT_RATES]) {
        resp.ie[QCC2072_ASSOC_IE_RATES] = bcn.ie[QCC2072_ASSOC_IE_RATES];
        resp.len[QCC2072_ASSOC_IE_RATES] = bcn.len[QCC2072_ASSOC_IE_RATES];
        resp.ie[QCC2072_ASSOC_IE_EXT_RATES] = bcn.ie[QCC2072_ASSOC_IE_EXT_RATES];
        resp.len[QCC2072_ASSOC_IE_EXT_RATES] = bcn.len[QCC2072_ASSOC_IE_EXT_RATES];
    }
    /* mac80211 "AP bug" recovery: WMM parameter, HT capability/operation from the beacon */
    static const uint8_t fallback[] = {QCC2072_ASSOC_IE_HT_CAP, QCC2072_ASSOC_IE_HT_OP, QCC2072_ASSOC_IE_WMM_PARAM};
    for (unsigned i = 0; i < sizeof(fallback); i++)
        if (!resp.ie[fallback[i]]) { resp.ie[fallback[i]] = bcn.ie[fallback[i]]; resp.len[fallback[i]] = bcn.len[fallback[i]]; }
    /* h_basic */
    copy(a->peer_mac, s->link.bssid, 6); a->vdev_id = s->link.vdev_id; a->peer_new_assoc = 1;
    a->peer_associd = s->aid; a->auth_flag = 1; a->peer_listen_intval = LISTEN_INTERVAL; a->peer_nss = 1;
    a->peer_caps = s->assoc_capability;
    /* h_crypto: RSN element present -> 4-way handshake; no PMF */
    a->need_ptk_4_way = s->secure;
    /* h_rates: link_sta->supp_rates[band] in sband order, ath12k_mac_bitrate_to_rate */
    uint32_t basic, rates = rate_bits(band, &resp, &basic);
    for (unsigned j = 0; j + sband_first(band) < 12; j++)
        if (rates & (1U << j)) {
            uint16_t br = legacy_bitrates[j + sband_first(band)];
            a->legacy[a->legacy_count++] = (uint8_t)(rate_byte(br) | (j + sband_first(band) < 4 ? 0x80U : 0U));
        }
    s->basic_rate = (uint8_t)lowest(basic);
    /* h_ht: link_sta->ht_cap = ieee80211_ht_cap_ie_to_sta_ht_cap(own sband cap, AP element) */
    const uint8_t *ht = resp.ie[QCC2072_ASSOC_IE_HT_CAP];
    if (s->ht && ht && resp.len[QCC2072_ASSOC_IE_HT_CAP] >= 26 && !qcc2072_assoc_own_ht(&s->caps, band, &own, 0)) {
        uint32_t cap = get16(ht) & (own.cap | ~(0x0001U | 0x0002U | 0x0010U | 0x0020U | 0x0040U | 0x1000U)) & 0xffffU;
        if (!(own.cap & 0x0080U)) cap &= ~0x0300U;  /* no own TX STBC: drop the peer's RX STBC */
        if (!(own.cap & 0x0300U)) cap &= ~0x0080U;  /* no own RX STBC: drop the peer's TX STBC */
        uint8_t rx[10];
        zero(rx, sizeof(rx));
        for (unsigned i = 0; i < 4; i++) rx[i] = own.rx_mask[i] & ht[3 + i];
        if (own.rx_mask[4] & ht[3 + 4] & 1U) rx[4] |= 1U;
        static const uint8_t density[8] = {0, 1, 1, 1, 2, 4, 8, 16}; /* ath12k_parse_mpdudensity */
        a->ht_flag = 1;
        a->peer_max_mpdu = (1U << (13U + (ht[2] & 3U))) - 1U;
        a->peer_mpdu_density = density[(ht[2] >> 2) & 7U];
        a->peer_ht_caps = cap;
        a->peer_rate_caps |= 0x08U;                                  /* WMI_HOST_RC_HT_FLAG */
        if (cap & 0x0001U) a->ldpc_flag = 1;
        if (cap & (0x0020U | 0x0040U)) a->peer_rate_caps |= 0x04U;   /* SGI */
        if (cap & 0x0080U) { a->peer_rate_caps |= 0x20U; a->stbc_flag = 1; }
        if (cap & 0x0300U) { a->peer_rate_caps |= ((cap & 0x0300U) >> 8) << 6; a->stbc_flag = 1; }
        if (rx[1] && rx[2]) a->peer_rate_caps |= 0x200U;             /* TS */
        else if (rx[1]) a->peer_rate_caps |= 0x01U;                  /* DS */
        unsigned n = 0, max_nss = 0, rx_nss = 0;
        for (unsigned i = 0; i < 80; i++)
            if (rx[i / 8] & (1U << (i % 8))) { max_nss = i / 8 + 1; if (n < QCC2072_ASSOC_MAX_HT_RATES) a->ht[n++] = (uint8_t)i; }
        for (unsigned i = 0; i < 4; i++) if (rx[i]) rx_nss++;        /* ieee80211_sta_init_nss */
        if (!rx_nss) rx_nss = 1;
        if (!n) { a->ht_count = 8; for (unsigned i = 0; i < 8; i++) a->ht[i] = (uint8_t)i; }
        else { a->ht_count = (uint8_t)n; a->peer_nss = rx_nss < max_nss ? rx_nss : max_nss; }
        unsigned smps = (cap >> 2) & 3U;                             /* h_smps */
        if (smps == 0) a->static_mimops_flag = 1;
        else if (smps == 1) a->dynamic_mimops_flag = 1;
        else if (smps == 3) a->spatial_mux_flag = 1;
    }
    /* h_qos: sta->wme when the response carries a WMM parameter element we asked for */
    if (s->wmm && resp.ie[QCC2072_ASSOC_IE_WMM_PARAM]) { a->is_wme_set = 1; a->qos_flag = 1; }
    /* h_phymode at 20 MHz */
    if (!band) a->peer_phymode = a->ht_flag ? QCC2072_ASSOC_MODE_11NG_HT20 :
                                 (rates >> 4) ? QCC2072_ASSOC_MODE_11G : QCC2072_ASSOC_MODE_11B;
    else a->peer_phymode = a->ht_flag ? QCC2072_ASSOC_MODE_11NA_HT20 : QCC2072_ASSOC_MODE_11A;
    a->is_assoc = 1;
    /* mac80211 ieee80211_handle_bss_capability(assoc_capability, the BSS's (beacon) ERP) */
    const uint8_t *erp = bcn.ie[QCC2072_ASSOC_IE_ERP];
    unsigned erp_valid = erp && bcn.len[QCC2072_ASSOC_IE_ERP] >= 1;
    s->cts_prot = erp_valid && (erp[0] & 0x02U);
    s->short_preamble = erp_valid ? !(erp[0] & 0x04U) : !!(s->assoc_capability & 0x0020U);
    s->short_slot = band == 1 || (s->assoc_capability & 0x0400U);
}

static void plan_connect(struct qcc2072_assoc *s)
{
    const struct qcc2072_assoc_connect_args *c = &s->link;
    struct qcc2072_assoc_ies bcn;
    unsigned band = band_of(s);
    program(s, PROG_CONNECT);
    if ((c->flags & QCC2072_ASSOC_F_RADIO_PARAMS) && !s->radio_done) { /* ath12k_mac_start */
        add(s, OP_PDEV, W_NONE, QCC2072_ASSOC_PDEV_PARAM_PMF_QOS, 1);
        add(s, OP_PDEV, W_NONE, QCC2072_ASSOC_PDEV_PARAM_DYNAMIC_BW, 1);
        add(s, OP_PDEV, W_NONE, QCC2072_ASSOC_PDEV_PARAM_ARP_AC_OVERRIDE, 0);
        add(s, OP_PDEV, W_NONE, QCC2072_ASSOC_PDEV_PARAM_MESH_MCAST_ENABLE, 1);
        if (c->flags & QCC2072_ASSOC_F_IDLE_PS) add(s, OP_PDEV, W_NONE, QCC2072_ASSOC_PDEV_PARAM_IDLE_PS_CONFIG, 1);
        add(s, OP_MARK, W_NONE, MARK_RADIO, 0);
    }
    if (!s->vdev_created) add(s, OP_VDEV_CREATE, W_NONE, 0, 0);
    if (!s->vdev_configured) { /* ath12k_mac_vdev_create + update_vif_offload, STA branch */
        uint32_t nss = popcount(s->caps.tx_chainmask);
        add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_TX_ENCAP_TYPE, s->tx_encap);
        add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_RX_DECAP_TYPE, s->rx_decap);
        add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_NSS, nss ? nss : 1U);
        add(s, OP_STA_PS, W_NONE, QCC2072_ASSOC_STA_PS_PARAM_RX_WAKE_POLICY, 0 /* WAKE */);
        add(s, OP_STA_PS, W_NONE, QCC2072_ASSOC_STA_PS_PARAM_TX_WAKE_THRESHOLD, 1 /* ALWAYS */);
        add(s, OP_STA_PS, W_NONE, QCC2072_ASSOC_STA_PS_PARAM_PSPOLL_COUNT, 0 /* NO_MAX */);
        add(s, OP_PS_MODE, W_NONE, 0, 0);
        add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_RTS_THRESHOLD, 0xffffffffU);
        add(s, OP_MARK, W_NONE, MARK_VDEV_CONFIG, 0);
    }
    /* BSS_CHANGED_TXPOWER on channel assignment: ath12k_mac_txpower_recalc, 2 units/dBm */
    int32_t tp = c->max_power_dbm;
    if (tp < (int32_t)s->caps.hw_min_tx_power) tp = (int32_t)s->caps.hw_min_tx_power;
    if (s->caps.hw_max_tx_power && tp > (int32_t)s->caps.hw_max_tx_power) tp = (int32_t)s->caps.hw_max_tx_power;
    if (tp > 0) {
        uint32_t units = (uint32_t)tp * 2U;
        if ((s->caps.supported_bands & 1U) && s->txpower_2g != units) {
            add(s, OP_PDEV, W_NONE, QCC2072_ASSOC_PDEV_PARAM_TXPOWER_LIMIT2G, units);
            add(s, OP_MARK, W_NONE, MARK_TXPOWER_2G, units);
        }
        if ((s->caps.supported_bands & 2U) && s->txpower_5g != units) {
            add(s, OP_PDEV, W_NONE, QCC2072_ASSOC_PDEV_PARAM_TXPOWER_LIMIT5G, units);
            add(s, OP_MARK, W_NONE, MARK_TXPOWER_5G, units);
        }
    }
    /* mac80211 prep_connection: BSSID | BASIC_RATES | BEACON_INT (from the scanned BSS) */
    uint32_t basic = 0;
    (void)qcc2072_assoc_parse_ies(c->ies, c->ie_length, &bcn);
    (void)rate_bits(band, &bcn, &basic);
    s->basic_rate = (uint8_t)lowest(basic);
    add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_BEACON_INTERVAL, c->beacon_interval_tu);
    add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_MGMT_RATE, hw_rate_code(band, s->basic_rate));
    add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_BEACON_RATE, hw_rate_code(band, s->basic_rate));
    /* ath12k_mac_station_add with vdev_start_delay: peer, dp peer setup, then vdev start */
    add(s, OP_PEER_CREATE, W_PEER_MAP, 0, 0);
    add(s, OP_PEER_PARAM, W_NONE, QCC2072_ASSOC_PEER_PARAM_SET_DEFAULT_ROUTING, 1U | (1U << 1));
    if (s->hooks.reo_queue && !(c->flags & QCC2072_ASSOC_F_ASSOC_ONLY))
        for (unsigned tid = 0; tid < QCC2072_ASSOC_REO_TIDS; tid++) add(s, OP_REO, W_NONE, tid, 0);
    add(s, OP_VDEV_START, W_START, band, 0);
    add(s, OP_AUTH, W_MGMT, 0, 0);
    add(s, OP_ASSOC, W_MGMT, 0, 0);
}

static void plan_associate(struct qcc2072_assoc *s)
{
    struct qcc2072_assoc_ies bcn;
    uint8_t prep_basic = s->basic_rate;
    derive_peer(s);
    (void)qcc2072_assoc_parse_ies(s->link.ies, s->link.ie_length, &bcn);
    const uint8_t *tim = bcn.ie[QCC2072_ASSOC_IE_TIM];
    s->dtim_period = tim && bcn.len[QCC2072_ASSOC_IE_TIM] >= 2 && tim[1] ? tim[1] : 1;
    program(s, PROG_ASSOCIATE);
    /* link changes (ath12k_mac_bss_info_changed handler order), then vif ASSOC */
    add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_DTIM_PERIOD, s->dtim_period);
    if (s->cts_prot) add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_PROTECTION_MODE, 1);
    if (s->short_slot) add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_SLOT_TIME, 2 /* SHORT */);
    if (s->short_preamble) add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_PREAMBLE, 2 /* SHORT */);
    if (s->basic_rate != prep_basic) {
        add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_MGMT_RATE, hw_rate_code(band_of(s), s->basic_rate));
        add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_BEACON_RATE, hw_rate_code(band_of(s), s->basic_rate));
    }
    /* ath12k_bss_assoc */
    add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_SET_HEMU_MODE, 0 /* no HE */);
    add(s, OP_PEER_ASSOC, W_ASSOC_CONF, 0, 0);
    /* ath12k_setup_peer_smps: HT SM PS field, else the (zero) 6 GHz capability = static */
    static const uint8_t smps_map[4] = {1 /* STATIC */, 2 /* DYNAMIC */, 0, 0 /* PS_NONE */};
    unsigned smps = s->peer.ht_flag ? (s->peer.peer_ht_caps >> 2) & 3U : 0U;
    add(s, OP_PEER_PARAM, W_NONE, QCC2072_ASSOC_PEER_PARAM_MIMO_PS_STATE, smps_map[smps]);
    add(s, OP_VDEV_UP, W_NONE, 0, 0);
    if (!s->secure) add(s, OP_AUTHORIZE, W_NONE, 0, 0); /* open: AUTHORIZED precedes set_associated */
    add(s, OP_OBSS, W_NONE, 0, 0);
    add(s, OP_VDEV_PARAM, W_NONE, QCC2072_ASSOC_VDEV_PARAM_DTIM_POLICY, 3 /* STICK: supports_sta_ps */);
}

static int slot_take(struct qcc2072_assoc *s, uint32_t desc, unsigned *slot)
{
    for (unsigned i = 0; i < QCC2072_ASSOC_MGMT_SLOTS; i++)
        if (!(s->slot_busy & (1U << i))) { s->slot_busy |= (uint8_t)(1U << i); s->slot_desc[i] = desc; *slot = i; return 0; }
    return QCC2072_RUNTIME_FULL;
}

/* The 802.11 frame goes into a DMA slot; MGMT_TX_SEND inlines its first 64 bytes. */
static int build_mgmt(struct qcc2072_assoc *s, unsigned op)
{
    uint8_t frame[QCC2072_ASSOC_MGMT_SLOT_BYTES];
    size_t n;
    if (op == OP_AUTH) n = qcc2072_assoc_auth_frame(frame, sizeof(frame), s->link.bssid, s->link.own_mac, s->seq);
    else if (op == OP_DEAUTH)
        n = qcc2072_assoc_deauth_frame(frame, sizeof(frame), s->link.bssid, s->link.own_mac, s->seq, s->disconnect_reason);
    else {
        struct qcc2072_assoc_ht sband, req;
        static const uint8_t ext_capa[8] = {0x04, 0, 0, 0, 0, 0, 0, 0x40}; /* mac80211: ECSA, opmode notif */
        struct qcc2072_assoc_req_args r;
        zero(&r, sizeof(r));
        r.bssid = s->link.bssid; r.sa = s->link.own_mac; r.ssid = s->link.ssid; r.ssid_length = s->link.ssid_length;
        r.rsn = s->link.rsn_length ? s->link.rsn : 0; r.rsn_length = s->link.rsn_length;
        r.ap_ies = s->link.ies; r.ap_ie_length = s->link.ie_length; r.ap_capability = s->link.capability;
        r.seq_ctrl = s->seq; r.listen_interval = LISTEN_INTERVAL; r.freq_mhz = s->link.freq_mhz;
        r.max_power_dbm = s->link.max_power_dbm; r.wmm = s->wmm; r.ext_capa = ext_capa; r.ext_capa_length = 8;
        if (s->ht && !qcc2072_assoc_own_ht(&s->caps, band_of(s), &sband, &req)) r.ht = &req;
        n = qcc2072_assoc_request_frame(frame, sizeof(frame), &r);
    }
    if (!n) return QCC2072_OUTPUT_TOO_SMALL;
    unsigned slot;
    uint32_t desc = s->next_desc % 512U; /* ath12k idr range ATH12K_TX_MGMT_NUM_PENDING_MAX */
    if (slot_take(s, desc, &slot)) return QCC2072_RUNTIME_FULL;
    size_t off = (size_t)slot * QCC2072_ASSOC_MGMT_SLOT_BYTES;
    copy(s->hooks.mgmt.cpu + off, frame, n);
    s->cmd_length = s->hooks.sync(s->hooks.context, &s->hooks.mgmt, off, n, QCC2072_SYNC_DEVICE) ? 0 :
        qcc2072_assoc_mgmt_send(s->cmd, sizeof(s->cmd), s->link.vdev_id, desc, 0, s->hooks.mgmt.iova + off, frame, n);
    if (!s->cmd_length) { s->slot_busy &= (uint8_t)~(1U << slot); return QCC2072_DMA_INVALID; }
    s->next_desc++; s->seq = (uint16_t)(s->seq + 0x10U); s->wait_desc = desc; /* mac80211 sequence */
    return 0;
}

/* Builds step pc into s->cmd. 0: built (cmd_length > 0) or a bookkeeping step consumed
 * (cmd_length 0, pc advanced); RUNTIME_FULL: no management slot yet; else an error. */
static int build(struct qcc2072_assoc *s)
{
    struct qcc2072_assoc_step *t = &s->prog[s->pc];
    const struct qcc2072_assoc_connect_args *c = &s->link;
    uint8_t *o = s->cmd;
    size_t cap = sizeof(s->cmd);
    uint32_t v = c->vdev_id;
    s->cmd_length = 0; s->response = 0; s->acked = 0;
    switch (t->op) {
    case OP_MARK:
        if (t->a == MARK_RADIO) s->radio_done = 1;
        else if (t->a == MARK_VDEV_CONFIG) s->vdev_configured = 1;
        else if (t->a == MARK_TXPOWER_2G) s->txpower_2g = t->b;
        else s->txpower_5g = t->b;
        s->pc++;
        return 0;
    case OP_REO_RELEASE:
        if (s->hooks.reo_release) (void)s->hooks.reo_release(s->hooks.context, c->bssid, s->peer_id);
        s->pc++;
        return 0;
    case OP_PDEV: s->cmd_length = qcc2072_assoc_pdev_set_param(o, cap, c->pdev_id, t->a, t->b); break;
    case OP_VDEV_PARAM: s->cmd_length = qcc2072_assoc_vdev_set_param(o, cap, v, t->a, t->b); break;
    case OP_STA_PS: s->cmd_length = qcc2072_assoc_sta_ps_param(o, cap, v, t->a, t->b); break;
    case OP_PS_MODE: s->cmd_length = qcc2072_assoc_sta_ps_mode(o, cap, v, 0); break;
    case OP_VDEV_CREATE:
        s->cmd_length = qcc2072_scan_vdev_create(o, cap, v, c->pdev_id, c->own_mac, s->caps.num_rf_chains);
        break;
    case OP_PEER_CREATE:
        s->peer_mapped = 0; s->peer_unmapped = 0;
        s->cmd_length = qcc2072_assoc_peer_create(o, cap, v, c->bssid);
        break;
    case OP_PEER_PARAM: s->cmd_length = qcc2072_assoc_peer_set_param(o, cap, v, c->bssid, t->a, t->b); break;
    case OP_AUTHORIZE:
        s->cmd_length = qcc2072_assoc_peer_set_param(o, cap, v, c->bssid, QCC2072_ASSOC_PEER_PARAM_AUTHORIZE, 1);
        break;
    case OP_REO: {
        uint64_t q = 0;
        if (!s->hooks.reo_queue || s->hooks.reo_queue(s->hooks.context, c->bssid, s->peer_id, t->a, &q) || !q)
            return QCC2072_DMA_INVALID;
        s->cmd_length = qcc2072_assoc_reorder_queue_setup(o, cap, v, c->bssid, t->a, q, 1, 1);
        break;
    }
    case OP_VDEV_START: {
        struct qcc2072_assoc_vdev_start_args a;
        unsigned eht = (c->flags & QCC2072_ASSOC_F_EHT) != 0;
        zero(&a, sizeof(a));
        a.vdev_id = v; a.freq_mhz = c->freq_mhz; a.center_freq1 = c->freq_mhz;
        /* ath12k_phymodes[band][20 MHz], downgraded to HE without an EHT capability */
        a.mode = t->a == 0 ? (eht ? QCC2072_ASSOC_MODE_11BE_EHT20_2G : QCC2072_ASSOC_MODE_11AX_HE20_2G)
                           : (eht ? QCC2072_ASSOC_MODE_11BE_EHT20 : QCC2072_ASSOC_MODE_11AX_HE20);
        a.beacon_interval = c->beacon_interval_tu; /* dtim_period 0 until BEACON_INFO */
        a.max_power = (uint32_t)(int32_t)c->max_power_dbm; a.max_reg_power = (uint32_t)(int32_t)c->max_reg_power_dbm;
        a.pref_tx_streams = popcount(s->caps.tx_chainmask); a.pref_rx_streams = popcount(s->caps.rx_chainmask);
        a.mbssid_flags = 1;              /* WMI_VDEV_MBSSID_FLAGS_NON_MBSSID_AP */
        a.punct_bitmap = 0xffffffffU;    /* ~arvif->punct_bitmap, nothing punctured */
        a.passive = c->passive;          /* chandef->chan->flags & IEEE80211_CHAN_NO_IR */
        s->cmd_length = qcc2072_assoc_vdev_start(o, cap, &a);
        break;
    }
    case OP_AUTH: case OP_ASSOC: case OP_DEAUTH: {
        int rc = build_mgmt(s, t->op);
        if (rc) return rc;
        break;
    }
    case OP_PEER_ASSOC: s->cmd_length = qcc2072_assoc_peer_assoc(o, cap, &s->peer); break;
    case OP_VDEV_UP: s->cmd_length = qcc2072_assoc_vdev_up(o, cap, v, s->aid, c->bssid); break;
    case OP_OBSS: s->cmd_length = qcc2072_assoc_obss_spr(o, cap, v, 0, 0, 0); break;
    case OP_KEY:
        s->cmd_length = qcc2072_assoc_install_key(o, cap, v, c->bssid, t->a, t->b, QCC2072_ASSOC_CIPHER_AES_CCM, s->key, 16);
        s->cmd_has_key = 1; zero(s->key, sizeof(s->key));
        break;
    case OP_KEY_DELETE: /* ath12k DISABLE_KEY: cipher left 0, empty key */
        s->cmd_length = qcc2072_assoc_install_key(o, cap, v, c->bssid, t->a, t->b, QCC2072_ASSOC_CIPHER_NONE, 0, 0);
        break;
    case OP_VDEV_DOWN: s->cmd_length = qcc2072_assoc_vdev_down(o, cap, v); break;
    case OP_VDEV_STOP: s->cmd_length = qcc2072_assoc_vdev_stop(o, cap, v); break;
    case OP_PEER_DELETE:
        s->peer_unmapped = 0;
        s->cmd_length = qcc2072_assoc_peer_delete(o, cap, v, c->bssid);
        break;
    default:
        return QCC2072_BAD_STATE;
    }
    return s->cmd_length ? 0 : QCC2072_OUTPUT_TOO_SMALL;
}

static uint32_t wait_timeout(unsigned w)
{
    switch (w) {
    case W_PEER_MAP: return T_PEER_MAP;
    case W_START: case W_STOPPED: return T_VDEV;
    case W_ASSOC_CONF: return T_ASSOC_CONF;
    case W_KEY: return T_KEY;
    case W_DELETED: return T_PEER_DELETE;
    case W_MGMT: return T_MGMT;
    case W_MGMT_DONE: return T_DEAUTH;
    default: return 0;
    }
}

static void finish_control(struct qcc2072_assoc *s, int32_t status)
{
    if (!s->control_pending) return;
    notify(s, QCC2072_ASSOC_N_CONTROL_DONE, status, s->control.transaction, s->control.link_transaction, 0, 0);
    s->control_pending = 0;
    zero(&s->control, sizeof(s->control));
}

static void start_connect(struct qcc2072_assoc *s);

static void reset_link(struct qcc2072_assoc *s)
{
    s->peer_exists = 0; s->vdev_started = 0; s->vdev_up = 0; s->authorized = 0; s->ptk = 0; s->gtk_mask = 0;
    s->peer_mapped = 0; s->assoc_ok = 0; s->authorize_deadline = 0; s->tries = 0;
    zero(&s->peer, sizeof(s->peer)); zero(s->resp_ies, sizeof(s->resp_ies)); s->resp_ie_length = 0;
}

/* The current program ran to its end. */
static void complete(struct qcc2072_assoc *s, uint64_t now)
{
    switch (s->prog_kind) {
    case PROG_CONNECT:      /* the association response was accepted */
        plan_associate(s);
        break;
    case PROG_ASSOCIATE:
        program(s, PROG_NONE);
        s->state = QCC2072_ASSOC_ASSOCIATED;
        notify(s, QCC2072_ASSOC_N_ASSOCIATED, 0, s->link.transaction, s->link.transaction, 0, 0);
        if (!s->secure) {
            s->state = QCC2072_ASSOC_AUTHORIZED;
            notify(s, QCC2072_ASSOC_N_CONNECTED, 0, s->link.transaction, s->link.transaction, 0, 0);
        } else {
            s->authorize_deadline = now + T_AUTHORIZE; /* also ends an association-only test */
        }
        break;
    case PROG_CONTROL:
        program(s, PROG_NONE);
        if (s->control.type == SNAP_STATION_PORT_AUTHORIZE) {
            s->authorized = 1; s->state = QCC2072_ASSOC_AUTHORIZED; s->authorize_deadline = 0;
        }
        finish_control(s, 0);
        break;
    case PROG_TEARDOWN:
        program(s, PROG_NONE);
        finish_control(s, s->control.type == SNAP_STATION_LINK_DISCONNECT ? 0 : SNAP_STATION_CANCELLED);
        if (s->teardown_notice == QCC2072_ASSOC_N_DISCONNECTED)
            notify(s, QCC2072_ASSOC_N_DISCONNECTED, 0, s->link.transaction, s->link.transaction,
                   s->disconnect_reason, s->last_detail);
        else if (s->teardown_notice && s->cancel)
            notify(s, QCC2072_ASSOC_N_CANCELLED, 0, s->link.transaction, 0, 0, s->last_detail);
        else if (s->teardown_notice)
            notify(s, QCC2072_ASSOC_N_FAILED, SNAP_STATION_NOT_READY, s->link.transaction, 0,
                   s->disconnect_reason, s->last_detail);
        s->teardown_notice = 0; s->cancel = 0;
        reset_link(s);
        s->state = QCC2072_ASSOC_IDLE;
        if (s->has_next) { s->has_next = 0; s->link = s->next; zero(&s->next, sizeof(s->next)); start_connect(s); }
        break;
    default:
        program(s, PROG_NONE);
        break;
    }
}

static void advance(struct qcc2072_assoc *s, uint64_t now)
{
    s->wait = W_NONE; s->deadline = 0; s->pc++;
    if (s->pc >= s->prog_len) complete(s, now);
}

static void wedge(struct qcc2072_assoc *s, uint32_t detail)
{
    s->last_detail = detail;
    finish_control(s, SNAP_STATION_CANCELLED);
    if (s->teardown_notice == QCC2072_ASSOC_N_DISCONNECTED)
        notify(s, QCC2072_ASSOC_N_DISCONNECTED, 0, s->link.transaction, s->link.transaction, s->disconnect_reason, detail);
    else if (s->teardown_notice)
        notify(s, QCC2072_ASSOC_N_FAILED, SNAP_STATION_NOT_READY, s->link.transaction, 0, s->disconnect_reason, detail);
    if (s->has_next) notify(s, QCC2072_ASSOC_N_FAILED, SNAP_STATION_NOT_READY, s->next.transaction, 0, 0, detail);
    s->teardown_notice = 0; s->has_next = 0;
    wipe_cmd(s); zero(s->key, sizeof(s->key));
    program(s, PROG_NONE);
    s->state = QCC2072_ASSOC_WEDGED;
}

/* mac80211 disconnect + ath12k station removal for a STA vdev. */
static void teardown(struct qcc2072_assoc *s, uint32_t detail, uint16_t reason, int send_deauth)
{
    if (s->state == QCC2072_ASSOC_TEARDOWN || s->state == QCC2072_ASSOC_WEDGED || s->state == QCC2072_ASSOC_IDLE) return;
    s->teardown_notice = s->state == QCC2072_ASSOC_ASSOCIATED || s->state == QCC2072_ASSOC_AUTHORIZED
                         ? QCC2072_ASSOC_N_DISCONNECTED : QCC2072_ASSOC_N_FAILED;
    s->last_detail = detail; s->disconnect_reason = reason;
    wipe_cmd(s); zero(s->key, sizeof(s->key));
    if (s->control_pending && s->control.type != SNAP_STATION_LINK_DISCONNECT) finish_control(s, SNAP_STATION_CANCELLED);
    s->state = QCC2072_ASSOC_TEARDOWN;
    program(s, PROG_TEARDOWN);
    if (send_deauth && s->assoc_ok) add(s, OP_DEAUTH, W_MGMT_DONE, 0, 0);
    if (s->ptk) add(s, OP_KEY_DELETE, W_KEY, 0, QCC2072_ASSOC_KEY_PAIRWISE);      /* ath12k_clear_peer_keys */
    for (unsigned i = 1; i < 4; i++) if (s->gtk_mask & (1U << i)) add(s, OP_KEY_DELETE, W_KEY, i, QCC2072_ASSOC_KEY_GROUP);
    if (s->vdev_started) {           /* ath12k_mac_station_remove: bss_disassoc + vdev_stop */
        add(s, OP_VDEV_DOWN, W_NONE, 0, 0);
        add(s, OP_VDEV_STOP, W_STOPPED, 0, 0);
    }
    if (s->peer_exists) {            /* ath12k_dp_peer_cleanup + ath12k_peer_delete */
        add(s, OP_REO_RELEASE, W_NONE, 0, 0);
        add(s, OP_PEER_DELETE, W_DELETED, 0, 0);
    }
    s->ptk = 0; s->gtk_mask = 0; s->authorized = 0; s->authorize_deadline = 0;
}

static void fail_step(struct qcc2072_assoc *s, uint64_t now, uint32_t kind, uint16_t reason)
{
    uint32_t detail = kind | (s->pc < s->prog_len ? s->prog[s->pc].op : 0U);
    if (s->prog_kind == PROG_TEARDOWN) {
        /* Teardown continues past a lost deauth or key delete; silence on VDEV_STOP or
         * PEER_DELETE leaves firmware state unknown: wedge, never reuse the vdev/peer. */
        if (s->wait == W_STOPPED || (s->wait == W_DELETED && s->response != 1)) { wedge(s, detail); return; }
        if (!s->last_detail) s->last_detail = detail;
        advance(s, now);
        return;
    }
    if (s->prog_kind == PROG_CONTROL) {
        finish_control(s, SNAP_STATION_NOT_READY);
        program(s, PROG_NONE);
        return;
    }
    teardown(s, detail, reason, 1);
}

static int current_is(const struct qcc2072_assoc *s, unsigned op)
{
    return s->pc < s->prog_len && s->prog[s->pc].op == op;
}

static void mgmt_try_again(struct qcc2072_assoc *s, uint64_t now, uint32_t kind, uint64_t when)
{
    if (++s->tries >= MGMT_TRIES) { s->tries = 0; fail_step(s, now, kind, 0); return; }
    s->wait = W_NONE; s->deadline = 0; s->mgmt_retry_at = when ? when : 1; /* the step builds a fresh frame */
}

static void check_wait(struct qcc2072_assoc *s, uint64_t now)
{
    unsigned w = s->wait;
    if (w == W_NONE) return;
    if (w == W_PEER_MAP && s->peer_mapped) { advance(s, now); return; }
    if (w == W_START && s->response == 1) { s->vdev_started = 1; advance(s, now); return; }
    if (w == W_START && s->response == 2) { fail_step(s, now, QCC2072_ASSOC_E_FIRMWARE, 0); return; }
    if (w == W_ASSOC_CONF && s->response == 1) { advance(s, now); return; }
    if (w == W_STOPPED && s->response == 1) { s->vdev_started = 0; s->vdev_up = 0; advance(s, now); return; }
    if (w == W_KEY && s->response == 1) {
        const struct qcc2072_assoc_step *t = &s->prog[s->pc];
        if (s->prog_kind == PROG_CONTROL) {
            uint8_t bit = (uint8_t)(1U << t->a);
            if (t->op == OP_KEY) { if (t->b == QCC2072_ASSOC_KEY_PAIRWISE) s->ptk = 1; else s->gtk_mask |= bit; }
            else { if (t->b == QCC2072_ASSOC_KEY_PAIRWISE) s->ptk = 0; else s->gtk_mask &= (uint8_t)~bit; }
        }
        advance(s, now);
        return;
    }
    if (w == W_KEY && s->response == 2) { fail_step(s, now, QCC2072_ASSOC_E_FIRMWARE, 0); return; }
    if (w == W_DELETED && s->response == 1 && (s->peer_unmapped || now >= s->deadline)) {
        if (!s->peer_unmapped) s->last_detail = QCC2072_ASSOC_E_TIMEOUT | OP_PEER_DELETE; /* noted only */
        s->peer_exists = 0; advance(s, now);
        return;
    }
    if (w == W_MGMT_DONE && s->acked) { advance(s, now); return; }
    if (w == W_MGMT) {
        if (s->response == 1) { s->tries = 0; if (current_is(s, OP_ASSOC)) s->assoc_ok = 1; advance(s, now); return; }
        if (s->response == 2) { s->tries = 0; fail_step(s, now, QCC2072_ASSOC_E_AP, s->status_code); return; }
        if (s->response == 3) {
            uint32_t ms = s->comeback_ms > T_COMEBACK_MAX ? T_COMEBACK_MAX : s->comeback_ms;
            mgmt_try_again(s, now, QCC2072_ASSOC_E_AP, now + ms);
            return;
        }
        if (s->acked == 2) { mgmt_try_again(s, now, QCC2072_ASSOC_E_NO_ACK, now); return; }
    }
    if (now < s->deadline) return;
    if (w == W_MGMT) mgmt_try_again(s, now, s->acked ? QCC2072_ASSOC_E_TIMEOUT : QCC2072_ASSOC_E_NO_ACK, now);
    else if (w == W_MGMT_DONE) advance(s, now);
    else fail_step(s, now, QCC2072_ASSOC_E_TIMEOUT, 0);
}

static int validate_connect(const struct qcc2072_assoc *s, const struct qcc2072_assoc_connect_args *c)
{
    struct qcc2072_assoc_ies e;
    if (!c->transaction || c->vdev_id > 15 || !unicast(c->own_mac) || !unicast(c->bssid) ||
        !c->ssid_length || c->ssid_length > 32 || c->ie_length > QCC2072_ASSOC_MAX_AP_IES ||
        c->rsn_length > sizeof(c->rsn) || !c->beacon_interval_tu || !channel_ok(c->freq_mhz) || c->passive > 1)
        return SNAP_STATION_INVALID;
    if (!(c->capability & 0x0001U)) return SNAP_STATION_UNSUPPORTED;            /* not an ESS */
    if (!s->caps.ext_ready || !s->caps.service_ready) return SNAP_STATION_NOT_READY;
    if (!s->hooks.reo_queue && !(c->flags & QCC2072_ASSOC_F_ASSOC_ONLY)) return SNAP_STATION_NOT_READY;
    if (qcc2072_assoc_parse_ies(c->ies, c->ie_length, &e) || !e.ie[QCC2072_ASSOC_IE_SSID] ||
        e.len[QCC2072_ASSOC_IE_SSID] != c->ssid_length || !same(e.ie[QCC2072_ASSOC_IE_SSID], c->ssid, c->ssid_length))
        return SNAP_STATION_INVALID;                                             /* not this BSS's scan data */
    if (e.ie[QCC2072_ASSOC_IE_WPA]) return SNAP_STATION_UNSUPPORTED;
    if (!c->rsn_length) return e.rsn_count || (c->capability & 0x0010U) ? SNAP_STATION_UNSUPPORTED : SNAP_STATION_OK;
    /* Our element goes into the request and M2 (snap_rsn_own); the AP's own element, as the scan
     * cache kept it, must be one we can join without PMF. M3 is checked against the AP's. */
    if (!snap_rsn_is_own(c->rsn, c->rsn_length) || !(c->capability & 0x0010U)) return SNAP_STATION_UNSUPPORTED;
    uint8_t ap[SNAP_RSN_MAX_ELEMENT], x[SNAP_RSN_MAX_RSNXE];
    size_t xn;
    if (!qcc2072_assoc_ap_rsn(c->ies, c->ie_length, ap, x, &xn, 0)) return SNAP_STATION_UNSUPPORTED;
    return SNAP_STATION_OK;
}

static void start_connect(struct qcc2072_assoc *s)
{
    struct qcc2072_assoc_ies e;
    struct qcc2072_assoc_ht own;
    (void)qcc2072_assoc_parse_ies(s->link.ies, s->link.ie_length, &e);
    reset_link(s);
    s->secure = s->link.rsn_length != 0;
    s->wmm = e.ie[QCC2072_ASSOC_IE_WMM_PARAM] || e.ie[QCC2072_ASSOC_IE_WMM_INFO];
    /* mac80211: HT needs the AP's HT capability + operation elements and WMM */
    s->ht = s->wmm && e.ie[QCC2072_ASSOC_IE_HT_CAP] && e.len[QCC2072_ASSOC_IE_HT_CAP] >= 26 &&
            e.ie[QCC2072_ASSOC_IE_HT_OP] && e.len[QCC2072_ASSOC_IE_HT_OP] >= 22 &&
            !qcc2072_assoc_own_ht(&s->caps, band_of(s), &own, 0);
    s->tx_encap = s->rx_decap = (s->link.flags & QCC2072_ASSOC_F_ETH_OFFLOAD) ? QCC2072_ASSOC_TXRX_ETHERNET
                                                                              : QCC2072_ASSOC_TXRX_NATIVE_WIFI;
    if (s->link.flags & QCC2072_ASSOC_F_VDEV_CREATED) s->vdev_created = 1;
    s->aid = 0; s->assoc_capability = 0; s->disconnect_reason = 0; s->status_code = 0;
    s->peer_id = s->ast_hash = s->hw_peer_id = 0; s->last_detail = 0; s->cancel = 0;
    s->state = QCC2072_ASSOC_CONNECTING;
    plan_connect(s);
}

int qcc2072_assoc_init(struct qcc2072_assoc *s, const struct qcc2072_assoc_hooks *h)
{
    if (!s || !h || !h->sync || !h->mgmt.cpu || h->mgmt.capacity < QCC2072_ASSOC_MGMT_DMA_BYTES || (h->mgmt.iova & 3U))
        return QCC2072_INVALID_ARGUMENT;
    zero(s, sizeof(*s));
    s->hooks = *h; s->initialized = 1;
    return 0;
}

int qcc2072_assoc_connect(struct qcc2072_assoc *s, uint64_t now, const struct qcc2072_assoc_connect_args *c)
{
    (void)now;
    if (!s || !c || !s->initialized) return SNAP_STATION_INVALID;
    if (s->in_call) return SNAP_STATION_BUSY;
    int rc = validate_connect(s, c);
    if (rc) return rc;
    switch (s->state) {
    case QCC2072_ASSOC_IDLE:
        s->link = *c; start_connect(s);
        return SNAP_STATION_OK;
    case QCC2072_ASSOC_ASSOCIATED: case QCC2072_ASSOC_AUTHORIZED:
        if (s->control_pending || s->prog_kind != PROG_NONE) return SNAP_STATION_BUSY;
        s->next = *c; s->has_next = 1;
        teardown(s, QCC2072_ASSOC_E_LOCAL, 3 /* deauth leaving */, 1);
        return SNAP_STATION_OK;
    case QCC2072_ASSOC_TEARDOWN:
        if (s->has_next) return SNAP_STATION_BUSY;
        s->next = *c; s->has_next = 1;
        return SNAP_STATION_OK;
    default:
        return s->state == QCC2072_ASSOC_WEDGED ? SNAP_STATION_NOT_READY : SNAP_STATION_BUSY;
    }
}

int qcc2072_assoc_control(struct qcc2072_assoc *s, uint64_t now, const struct snap_station_control *c)
{
    static const uint8_t group[6] = {255, 255, 255, 255, 255, 255};
    (void)now;
    if (!s || !c || !s->initialized) return SNAP_STATION_INVALID;
    if (s->in_call) return SNAP_STATION_BUSY;
    if (s->state != QCC2072_ASSOC_ASSOCIATED && s->state != QCC2072_ASSOC_AUTHORIZED) return SNAP_STATION_NOT_READY;
    if (s->control_pending || s->prog_kind != PROG_NONE) return SNAP_STATION_BUSY;
    if (!c->transaction || c->link_transaction != s->link.transaction) return SNAP_STATION_STALE;
    if (c->type == SNAP_STATION_LINK_DISCONNECT) {
        s->control = *c; s->control_pending = 1;
        teardown(s, QCC2072_ASSOC_E_LOCAL, c->reason ? c->reason : 3, 1);
        return SNAP_STATION_OK;
    }
    if (c->type == SNAP_STATION_PORT_AUTHORIZE) {
        if (s->authorized) return SNAP_STATION_STALE;
        if (s->secure && (!s->ptk || !s->gtk_mask)) return SNAP_STATION_NOT_READY;
        s->control = *c; s->control_pending = 1;
        program(s, PROG_CONTROL); add(s, OP_AUTHORIZE, W_NONE, 0, 0);
        return SNAP_STATION_OK;
    }
    if (c->type != SNAP_STATION_KEY_INSTALL && c->type != SNAP_STATION_KEY_REMOVE) return SNAP_STATION_UNSUPPORTED;
    if (!s->secure || c->cipher != SNAP_STATION_CIPHER_CCMP128) return SNAP_STATION_UNSUPPORTED;
    if (c->pairwise > 1 || c->index > 3 || (c->pairwise && c->index) || (!c->pairwise && !c->index) ||
        !same(c->peer, c->pairwise ? s->link.bssid : group, 6) ||
        c->key_length != (c->type == SNAP_STATION_KEY_INSTALL ? 16 : 0))
        return SNAP_STATION_INVALID;
    /* WCN7850-family firmware needs the pairwise key first (ath12k caches an early GTK) */
    if (c->type == SNAP_STATION_KEY_INSTALL && !c->pairwise && !s->ptk) return SNAP_STATION_NOT_READY;
    uint32_t flags = c->pairwise ? QCC2072_ASSOC_KEY_PAIRWISE : QCC2072_ASSOC_KEY_GROUP;
    s->control = *c; s->control_pending = 1;
    zero(s->control.key, sizeof(s->control.key));
    program(s, PROG_CONTROL);
    if (c->type == SNAP_STATION_KEY_INSTALL) { copy(s->key, c->key, 16); add(s, OP_KEY, W_KEY, c->index, flags); }
    else add(s, OP_KEY_DELETE, W_KEY, c->index, flags);
    return SNAP_STATION_OK;
}

int qcc2072_assoc_cancel(struct qcc2072_assoc *s, uint64_t now, uint64_t transaction)
{
    (void)now;
    if (!s || !s->initialized) return SNAP_STATION_INVALID;
    if (s->in_call) return SNAP_STATION_BUSY;
    if (s->state != QCC2072_ASSOC_CONNECTING || transaction != s->link.transaction) return SNAP_STATION_STALE;
    teardown(s, QCC2072_ASSOC_E_LOCAL, 3, 1);
    s->cancel = 1;
    return SNAP_STATION_OK;
}

int qcc2072_assoc_poll(struct qcc2072_assoc *s, uint64_t now, const uint8_t **frame, size_t *length)
{
    if (!s || !frame || !length || !s->initialized) return QCC2072_INVALID_ARGUMENT;
    *frame = 0; *length = 0;
    if (s->in_call) return QCC2072_BAD_STATE;
    if (s->cmd_length) { *frame = s->cmd; *length = s->cmd_length; return 0; }
    if (s->authorize_deadline && now >= s->authorize_deadline && s->state == QCC2072_ASSOC_ASSOCIATED &&
        s->prog_kind == PROG_NONE)
        teardown(s, QCC2072_ASSOC_E_UNAUTHORIZED, 3, 1);
    for (unsigned guard = 0; guard < 96; guard++) {
        check_wait(s, now);
        if (s->wait != W_NONE || s->prog_kind == PROG_NONE) return 0;
        if (s->mgmt_retry_at) { if (now < s->mgmt_retry_at) return 0; s->mgmt_retry_at = 0; }
        if (s->pc >= s->prog_len) { complete(s, now); continue; }
        int rc = build(s);
        if (rc == QCC2072_RUNTIME_FULL) {      /* every management slot still owned by the firmware */
            if (!s->slot_deadline) s->slot_deadline = now + T_SLOT;
            if (now < s->slot_deadline) return 0;
            s->slot_deadline = 0;
            fail_step(s, now, QCC2072_ASSOC_E_TIMEOUT, 0);
            continue;
        }
        s->slot_deadline = 0;
        if (rc) { fail_step(s, now, QCC2072_ASSOC_E_HOOK, 0); continue; }
        if (s->cmd_length) { *frame = s->cmd; *length = s->cmd_length; return 0; }
    }
    return 0;
}

int qcc2072_assoc_sent(struct qcc2072_assoc *s, uint64_t now)
{
    if (!s || !s->initialized) return QCC2072_INVALID_ARGUMENT;
    if (!s->cmd_length || s->pc >= s->prog_len) return QCC2072_BAD_STATE;
    const struct qcc2072_assoc_step *t = &s->prog[s->pc];
    if (s->cmd_has_key) zero(s->cmd, sizeof(s->cmd));
    s->cmd_length = 0; s->cmd_has_key = 0;
    if (t->op == OP_VDEV_CREATE) s->vdev_created = 1;
    else if (t->op == OP_PEER_CREATE) s->peer_exists = 1;
    else if (t->op == OP_VDEV_UP) s->vdev_up = 1;
    else if (t->op == OP_AUTHORIZE && s->prog_kind == PROG_ASSOCIATE) s->authorized = 1;
    if (t->wait == W_NONE) { advance(s, now); return 0; }
    s->wait = t->wait; s->deadline = now + wait_timeout(t->wait);
    check_wait(s, now);
    return 0;
}

int qcc2072_assoc_take_notice(struct qcc2072_assoc *s, struct qcc2072_assoc_notice *n)
{
    if (!s || !n || !s->notice_count) return 0;
    *n = s->notices[s->notice_read & 7U];
    zero(&s->notices[s->notice_read & 7U], sizeof(*n));
    s->notice_read = (uint8_t)((s->notice_read + 1U) & 7U); s->notice_count--;
    return 1;
}

int qcc2072_assoc_abort(struct qcc2072_assoc *s)
{
    if (!s) return QCC2072_INVALID_ARGUMENT;
    wipe_cmd(s); zero(s->key, sizeof(s->key)); zero(&s->control, sizeof(s->control));
    zero(&s->next, sizeof(s->next));
    program(s, PROG_NONE);
    s->control_pending = 0; s->has_next = 0; s->notice_count = 0;
    if (s->state != QCC2072_ASSOC_IDLE) s->state = QCC2072_ASSOC_WEDGED;
    return 0;
}
