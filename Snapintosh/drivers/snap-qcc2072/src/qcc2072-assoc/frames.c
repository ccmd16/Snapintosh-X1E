/* SPDX-License-Identifier: MIT */
/* 802.11 management frames: IE parsing, auth/assoc/deauth builders and decoders, and the
 * AP's RSN element. Part of qcc2072-assoc.c's translation unit, included there in order;
 * not compiled on its own. */

/* ------------------------------------------------------------------ 802.11 */
int qcc2072_assoc_parse_ies(const uint8_t *p, size_t n, struct qcc2072_assoc_ies *o)
{
    if (!o) return QCC2072_INVALID_ARGUMENT;
    zero(o, sizeof(*o));
    if (!p && n) return QCC2072_INVALID_ARGUMENT;
    size_t i = 0;
    while (i < n) {
        if (n - i < 2 || p[i + 1] > n - i - 2) { o->truncated = 1; return QCC2072_BAD_WIRE; }
        unsigned id = p[i], len = p[i + 1];
        const uint8_t *b = p + i + 2;
        int k = -1;
        switch (id) {
        case 0: k = QCC2072_ASSOC_IE_SSID; break;
        case 1: k = QCC2072_ASSOC_IE_RATES; break;
        case 3: k = QCC2072_ASSOC_IE_DS; break;
        case 5: k = QCC2072_ASSOC_IE_TIM; break;
        case 32: k = QCC2072_ASSOC_IE_PWR_CONSTRAINT; break;
        case 42: k = QCC2072_ASSOC_IE_ERP; break;
        case 45: k = QCC2072_ASSOC_IE_HT_CAP; break;
        case 48: k = QCC2072_ASSOC_IE_RSN; o->rsn_count++; break;
        case 50: k = QCC2072_ASSOC_IE_EXT_RATES; break;
        case 56: k = QCC2072_ASSOC_IE_TIMEOUT; break;
        case 61: k = QCC2072_ASSOC_IE_HT_OP; break;
        case 221: /* Microsoft OUI: type 1 WPA, type 2 WMM (subtype 0 info, 1 parameter) */
            if (len >= 4 && b[0] == 0x00 && b[1] == 0x50 && b[2] == 0xf2) {
                if (b[3] == 1) k = QCC2072_ASSOC_IE_WPA;
                else if (b[3] == 2 && len >= 5 && b[4] == 0) k = QCC2072_ASSOC_IE_WMM_INFO;
                else if (b[3] == 2 && len >= 5 && b[4] == 1) k = QCC2072_ASSOC_IE_WMM_PARAM;
            }
            break;
        default: break;
        }
        if (k >= 0) {
            if (o->ie[k]) o->duplicates++;
            else { o->ie[k] = b; o->len[k] = (uint8_t)len; }
        }
        i += 2U + len;
    }
    return 0;
}

static void header(uint8_t *f, uint32_t fc, const uint8_t *da, const uint8_t *sa, const uint8_t *bssid, uint16_t seq)
{
    put16(f, fc); put16(f + 2, 0); /* duration: the firmware fills NAV for its own TX */
    copy(f + 4, da, 6); copy(f + 10, sa, 6); copy(f + 16, bssid, 6); put16(f + 22, seq);
}
size_t qcc2072_assoc_auth_frame(uint8_t *out, size_t cap, const uint8_t bssid[6], const uint8_t sa[6], uint16_t seq)
{
    if (!out || !bssid || !sa || cap < 30) return 0;
    zero(out, 30);
    header(out, 0x00b0U, bssid, sa, bssid, seq);
    put16(out + 24, 0); put16(out + 26, 1); put16(out + 28, 0); /* open system, transaction 1 */
    return 30;
}
size_t qcc2072_assoc_deauth_frame(uint8_t *out, size_t cap, const uint8_t bssid[6], const uint8_t sa[6],
                                  uint16_t seq, uint16_t reason)
{
    if (!out || !bssid || !sa || cap < 26) return 0;
    zero(out, 26);
    header(out, 0x00c0U, bssid, sa, bssid, seq);
    put16(out + 24, reason);
    return 26;
}

/* sband bitrates in 100 kbps, ath12k_legacy_rates order (5 GHz uses entries 4..11). */
static const uint16_t legacy_bitrates[12] = {10, 20, 55, 110, 60, 90, 120, 180, 240, 360, 480, 540};
static unsigned sband_first(unsigned band) { return band ? 4U : 0U; }
/* mac80211 ieee80211_parse_bitrates/ieee80211_get_rates over Supported + Extended rates:
 * bit i = sband rate i; basic collects the 0x80 flags. */
static uint32_t rate_bits(unsigned band, const struct qcc2072_assoc_ies *e, uint32_t *basic)
{
    uint32_t rates = 0, b = 0;
    for (unsigned w = 0; w < 2; w++) {
        unsigned k = w ? QCC2072_ASSOC_IE_EXT_RATES : QCC2072_ASSOC_IE_RATES;
        for (unsigned i = 0; e->ie[k] && i < e->len[k]; i++) {
            unsigned r = e->ie[k][i] & 0x7fU;
            for (unsigned j = sband_first(band); j < 12; j++)
                if (legacy_bitrates[j] == r * 5U) {
                    rates |= 1U << (j - sband_first(band));
                    if (e->ie[k][i] & 0x80U) b |= 1U << (j - sband_first(band));
                }
        }
    }
    if (basic) *basic = b;
    return rates;
}
static uint8_t rate_byte(uint16_t bitrate) { return (uint8_t)((bitrate + 4U) / 5U); } /* DIV_ROUND_UP */

/* 5 GHz and 2.4 GHz channel tables of ath12k mac.c (sband->channels), for Supported Channels. */
static const uint8_t channels_5g[28] = {36, 40, 44, 48, 52, 56, 60, 64, 100, 104, 108, 112, 116, 120,
                                        124, 128, 132, 136, 140, 144, 149, 153, 157, 161, 165, 169, 173, 177};

size_t qcc2072_assoc_request_frame(uint8_t *out, size_t cap, const struct qcc2072_assoc_req_args *a)
{
    if (!out || !a || !a->bssid || !a->sa || !a->ssid || !a->ssid_length || a->ssid_length > 32 ||
        (a->rsn_length && (!a->rsn || a->rsn_length < 2 || a->rsn[0] != 48 || a->rsn[1] + 2U != a->rsn_length)) ||
        (a->ext_capa_length && !a->ext_capa) || a->ext_capa_length > 32 || (a->ap_ie_length && !a->ap_ies))
        return 0;
    struct qcc2072_assoc_ies ap;
    if (qcc2072_assoc_parse_ies(a->ap_ies, a->ap_ie_length, &ap)) return 0;
    unsigned band = a->freq_mhz < 3000 ? 0U : 1U, n_rates = band ? 8U : 12U;
    uint8_t f[QCC2072_ASSOC_MGMT_SLOT_BYTES];
    zero(f, sizeof(f));
    header(f, 0x0000U, a->bssid, a->sa, a->bssid, a->seq_ctrl);
    /* capability (mac80211 ieee80211_send_assoc / assoc link elems) */
    uint32_t capab = 0x0001U;                                    /* ESS */
    if (!band) capab |= 0x0400U | 0x0020U;                       /* short slot, short preamble */
    if (a->ap_capability & 0x0010U) capab |= 0x0010U;            /* privacy */
    if (a->ap_capability & 0x0100U) capab |= 0x0100U;            /* spectrum mgmt (hw SPECTRUM_MGMT) */
    put16(f + 24, capab); put16(f + 26, a->listen_interval);
    size_t i = 28;
    f[i++] = 0; f[i++] = a->ssid_length; copy(f + i, a->ssid, a->ssid_length); i += a->ssid_length;
    /* rates: AP's rates intersected with ours; all of ours if the AP gave none */
    uint32_t rates = rate_bits(band, &ap, 0);
    if (!ap.ie[QCC2072_ASSOC_IE_RATES] && !ap.ie[QCC2072_ASSOC_IE_EXT_RATES]) rates = 0xfffU;
    unsigned count = 0;
    for (unsigned j = 0; j < n_rates; j++) if (rates & (1U << j)) count++;
    unsigned first = count < 8 ? count : 8U, k = 0;
    f[i++] = 1; f[i++] = (uint8_t)first;
    for (unsigned j = 0; j < n_rates && k < first; j++)
        if (rates & (1U << j)) { f[i++] = rate_byte(legacy_bitrates[j + sband_first(band)]); k++; }
    if (count > 8) {
        f[i++] = 50; f[i++] = (uint8_t)(count - 8); k = 0;
        for (unsigned j = 0; j < n_rates; j++)
            if (rates & (1U << j)) { if (k++ >= 8) f[i++] = rate_byte(legacy_bitrates[j + sband_first(band)]); }
    }
    if (capab & 0x0100U) {
        f[i++] = 33; f[i++] = 2; f[i++] = 0; f[i++] = (uint8_t)a->max_power_dbm; /* power capability */
        unsigned nch = band ? 28U : 14U;                                       /* supported channels */
        f[i++] = 36; f[i++] = (uint8_t)(2 * nch);
        for (unsigned c = 0; c < nch; c++) { f[i++] = band ? channels_5g[c] : (uint8_t)(c + 1); f[i++] = 1; }
    }
    if (a->rsn_length) { copy(f + i, a->rsn, a->rsn_length); i += a->rsn_length; }
    if (a->ht) {
        f[i++] = 45; f[i++] = 26;
        put16(f + i, a->ht->cap); f[i + 2] = (uint8_t)(a->ht->ampdu_factor | a->ht->ampdu_density << 2);
        copy(f + i + 3, a->ht->rx_mask, 10); f[i + 15] = a->ht->tx_params; /* rx_highest 0, rest 0 */
        i += 26;
    }
    if (a->ext_capa_length) { f[i++] = 127; f[i++] = a->ext_capa_length; copy(f + i, a->ext_capa, a->ext_capa_length); i += a->ext_capa_length; }
    if (a->wmm) { /* ieee80211_add_wmm_info_ie, QoS info 0 (no U-APSD) */
        static const uint8_t wmm[9] = {221, 7, 0x00, 0x50, 0xf2, 2, 0, 1, 0};
        copy(f + i, wmm, 9); i += 9;
    }
    if (i > cap || i > QCC2072_ASSOC_MGMT_SLOT_BYTES) return 0;
    copy(out, f, i);
    return i;
}

static int frame_for_us(const uint8_t *f, size_t n, size_t min, uint32_t subtype, const uint8_t *own,
                        const uint8_t *bssid, int allow_broadcast)
{
    if (!f || !own || !bssid) return QCC2072_INVALID_ARGUMENT;
    if (n < 24) return QCC2072_BAD_WIRE;
    uint32_t fc = get16(f);
    if ((fc & 0x00fcU) != subtype) return QCC2072_BAD_STATE;
    if (fc & 0x4300U) return QCC2072_BAD_STATE;                  /* DS bits or protected */
    static const uint8_t bcast[6] = {255, 255, 255, 255, 255, 255};
    if (!same(f + 4, own, 6) && !(allow_broadcast && same(f + 4, bcast, 6))) return QCC2072_BAD_STATE;
    if (!same(f + 10, bssid, 6) || !same(f + 16, bssid, 6)) return QCC2072_BAD_STATE;
    return n < min ? QCC2072_BAD_WIRE : 0;
}
int qcc2072_assoc_parse_auth(const uint8_t *f, size_t n, const uint8_t own[6], const uint8_t bssid[6],
                             struct qcc2072_assoc_auth_resp *o)
{
    int rc = o ? frame_for_us(f, n, 30, 0xb0U, own, bssid, 0) : QCC2072_INVALID_ARGUMENT;
    if (rc) return rc;
    o->algorithm = (uint16_t)get16(f + 24); o->transaction = (uint16_t)get16(f + 26); o->status = (uint16_t)get16(f + 28);
    return 0;
}
int qcc2072_assoc_parse_assoc_resp(const uint8_t *f, size_t n, const uint8_t own[6], const uint8_t bssid[6],
                                   struct qcc2072_assoc_resp *o)
{
    if (!o) return QCC2072_INVALID_ARGUMENT;
    zero(o, sizeof(*o));
    int rc = frame_for_us(f, n, 30, 0x10U, own, bssid, 0);
    if (rc == QCC2072_BAD_STATE && !frame_for_us(f, n, 30, 0x30U, own, bssid, 0)) { rc = 0; o->reassoc = 1; }
    if (rc) return rc;
    o->capability = (uint16_t)get16(f + 24); o->status = (uint16_t)get16(f + 26); o->aid_raw = (uint16_t)get16(f + 28);
    o->aid = o->aid_raw & 0x3fffU;
    if (!o->aid || o->aid > 2007) o->aid = 0; /* mac80211: invalid AID, carry on as broken AP */
    o->ies = f + 30; o->ie_length = (uint16_t)(n - 30);
    struct qcc2072_assoc_ies e;
    if (qcc2072_assoc_parse_ies(o->ies, o->ie_length, &e)) return QCC2072_BAD_WIRE;
    const uint8_t *t = e.ie[QCC2072_ASSOC_IE_TIMEOUT];
    if (t && e.len[QCC2072_ASSOC_IE_TIMEOUT] >= 5 && t[0] == 3) o->comeback_tu = get32(t + 1);
    return 0;
}
int qcc2072_assoc_parse_deauth(const uint8_t *f, size_t n, const uint8_t own[6], const uint8_t bssid[6],
                               uint16_t *reason, uint8_t *disassoc)
{
    if (!reason || !disassoc) return QCC2072_INVALID_ARGUMENT;
    int rc = frame_for_us(f, n, 26, 0xc0U, own, bssid, 1);
    *disassoc = 0;
    if (rc == QCC2072_BAD_STATE) { rc = frame_for_us(f, n, 26, 0xa0U, own, bssid, 1); *disassoc = 1; }
    if (rc) return rc;
    *reason = (uint16_t)get16(f + 24);
    return 0;
}

/* The AP's RSN element (and RSNXE) as the beacon/probe response carried it, if we can join it
 * without PMF (native-rsn.h). The request carries snap_rsn_own; snap_wpa2 compares M3 with this. */
size_t qcc2072_assoc_ap_rsn(const uint8_t *ap_ies, size_t n, uint8_t rsn[SNAP_RSN_MAX_ELEMENT],
                            uint8_t rsnxe[SNAP_RSN_MAX_RSNXE], size_t *rsnxe_length, int *reason)
{
    const uint8_t *r, *x;
    size_t rn, xn;
    int why = snap_rsn_find(ap_ies, n, &r, &rn, &x, &xn);
    if (!why) why = snap_rsn_ap_policy(r, rn, 0);
    if (!why && x && xn > SNAP_RSN_MAX_RSNXE) why = SNAP_RSN_TOO_LONG;
    if (reason) *reason = why;
    if (rsnxe_length) *rsnxe_length = 0;
    if (why || !rsn) return 0;
    copy(rsn, r, rn);
    if (x && rsnxe && rsnxe_length) { copy(rsnxe, x, xn); *rsnxe_length = xn; }
    return rn;
}
int qcc2072_assoc_link_security(const struct qcc2072_assoc *s, uint8_t rsn[SNAP_RSN_MAX_ELEMENT], size_t *rsn_length,
                                uint8_t rsnxe[SNAP_RSN_MAX_RSNXE], size_t *rsnxe_length)
{
    if (!s || !rsn || !rsn_length || !rsnxe || !rsnxe_length) return QCC2072_INVALID_ARGUMENT;
    *rsn_length = 0; *rsnxe_length = 0;
    if (s->state != QCC2072_ASSOC_CONNECTING && s->state != QCC2072_ASSOC_ASSOCIATED &&
        s->state != QCC2072_ASSOC_AUTHORIZED) return QCC2072_BAD_STATE;
    if (!s->link.rsn_length) return QCC2072_BAD_STATE;
    *rsn_length = qcc2072_assoc_ap_rsn(s->link.ies, s->link.ie_length, rsn, rsnxe, rsnxe_length, 0);
    return *rsn_length ? 0 : QCC2072_BAD_STATE;
}
