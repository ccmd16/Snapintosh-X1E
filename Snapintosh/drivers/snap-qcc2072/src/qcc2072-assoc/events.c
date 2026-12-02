/* SPDX-License-Identifier: MIT */
/* The state machine's event inputs (WMI, HTT, received management frames) and the
 * data-path hooks. Part of qcc2072-assoc.c's translation unit, included there in order;
 * not compiled on its own. */

/* ------------------------------------------------------------------ events */
static int link_active(const struct qcc2072_assoc *s)
{
    return s->state == QCC2072_ASSOC_CONNECTING || s->state == QCC2072_ASSOC_ASSOCIATED ||
           s->state == QCC2072_ASSOC_AUTHORIZED || s->state == QCC2072_ASSOC_TEARDOWN;
}

static void mgmt_rx(struct qcc2072_assoc *s, const struct qcc2072_assoc_mgmt_rx *m)
{
    const uint8_t *own = s->link.own_mac, *bssid = s->link.bssid;
    uint16_t reason; uint8_t disassoc;
    /* ath12k_mgmt_rx_event drops CRC, decrypt and key-cache-miss errors */
    if (m->status & (0x01U | 0x08U | 0x20U)) { s->foreign_events++; return; }
    if (!qcc2072_assoc_parse_deauth(m->frame, m->length, own, bssid, &reason, &disassoc)) {
        if (s->state != QCC2072_ASSOC_TEARDOWN) teardown(s, QCC2072_ASSOC_E_DEAUTH | disassoc, reason, 0);
        return;
    }
    if (s->wait != W_MGMT) { s->foreign_events++; return; }
    if (current_is(s, OP_AUTH)) {
        struct qcc2072_assoc_auth_resp a;
        if (qcc2072_assoc_parse_auth(m->frame, m->length, own, bssid, &a) || a.algorithm || a.transaction != 2) {
            s->foreign_events++; return;
        }
        s->status_code = a.status; s->response = a.status ? 2 : 1;
        return;
    }
    if (current_is(s, OP_ASSOC)) {
        struct qcc2072_assoc_resp r;
        if (qcc2072_assoc_parse_assoc_resp(m->frame, m->length, own, bssid, &r) || r.reassoc) { s->foreign_events++; return; }
        s->status_code = r.status;
        if (r.status == 30 && r.comeback_tu) {   /* refused temporarily: come back (mac80211) */
            s->comeback_ms = (uint32_t)(((uint64_t)r.comeback_tu * 1024U) / 1000U); s->response = 3;
            return;
        }
        if (r.status) { s->response = 2; return; }
        s->aid = r.aid; s->assoc_capability = r.capability;
        s->resp_ie_length = r.ie_length > QCC2072_ASSOC_MAX_RESP_IES ? (uint16_t)QCC2072_ASSOC_MAX_RESP_IES : r.ie_length;
        copy(s->resp_ies, r.ies, s->resp_ie_length);
        s->response = 1;
    }
}

int qcc2072_assoc_wmi_event(struct qcc2072_assoc *s, uint64_t now, const uint8_t *ev, size_t n)
{
    if (!s || !ev || !s->initialized) return QCC2072_INVALID_ARGUMENT;
    if (s->in_call) return QCC2072_BAD_STATE;
    if (n < 4) { s->bad_events++; return 0; }
    uint32_t id = get32(ev) & 0xffffffU;
    s->in_call = 1;
    switch (id) {
    case QCC2072_ASSOC_EV_SERVICE_READY: case QCC2072_ASSOC_EV_SERVICE_READY_EXT:
        if (qcc2072_assoc_parse_caps(ev, n, &s->caps)) s->bad_events++;
        break;
    case QCC2072_ASSOC_EV_MGMT_TX_COMPLETION: {
        struct qcc2072_assoc_mgmt_tx_done d;
        unsigned hit = 0;
        if (qcc2072_assoc_parse_mgmt_tx_done(ev, n, &d)) { s->bad_events++; break; }
        for (unsigned i = 0; i < QCC2072_ASSOC_MGMT_SLOTS; i++)
            if ((s->slot_busy & (1U << i)) && s->slot_desc[i] == d.desc_id) { s->slot_busy &= (uint8_t)~(1U << i); hit = 1; }
        if (!hit) { s->foreign_events++; break; }
        if ((s->wait == W_MGMT || s->wait == W_MGMT_DONE) && d.desc_id == s->wait_desc) {
            s->acked = d.status ? 2 : 1;
            if (s->wait == W_MGMT_DONE) s->acked = 1;
            else if (!d.status && s->deadline > now + T_MGMT_ACKED) s->deadline = now + T_MGMT_ACKED;
        }
        break;
    }
    case QCC2072_ASSOC_EV_MGMT_RX: {
        struct qcc2072_assoc_mgmt_rx m;
        if (qcc2072_assoc_parse_mgmt_rx(ev, n, &m)) { s->bad_events++; break; }
        if (link_active(s) && m.length >= 24) mgmt_rx(s, &m);
        break;
    }
    case QCC2072_ASSOC_EV_VDEV_START_RESP: {
        struct qcc2072_assoc_vdev_start_resp r;
        if (qcc2072_assoc_parse_vdev_start_resp(ev, n, &r)) { s->bad_events++; break; }
        if (s->wait != W_START || r.vdev_id != s->link.vdev_id || r.resp_type) { s->foreign_events++; break; }
        s->response = r.status ? 2 : 1; s->status_code = (uint16_t)r.status;
        break;
    }
    case QCC2072_ASSOC_EV_VDEV_STOPPED: {
        uint32_t v;
        if (qcc2072_assoc_parse_vdev_stopped(ev, n, &v)) { s->bad_events++; break; }
        if (v != s->link.vdev_id || !link_active(s)) { s->foreign_events++; break; }
        s->slot_busy = 0;   /* a stopped vdev holds no management frame */
        if (s->wait == W_STOPPED) s->response = 1;
        break;
    }
    case QCC2072_ASSOC_EV_INSTALL_KEY_COMPLETE: {
        struct qcc2072_assoc_key_complete k;
        if (qcc2072_assoc_parse_key_complete(ev, n, &k)) { s->bad_events++; break; }
        const struct qcc2072_assoc_step *t = s->pc < s->prog_len ? &s->prog[s->pc] : 0;
        if (s->wait != W_KEY || !t || k.vdev_id != s->link.vdev_id || !same(k.mac, s->link.bssid, 6) ||
            k.key_idx != t->a || k.key_flags != t->b) { s->foreign_events++; break; }
        s->response = (!k.status || s->prog_kind == PROG_TEARDOWN) ? 1 : 2;
        break;
    }
    case QCC2072_ASSOC_EV_PEER_ASSOC_CONF: case QCC2072_ASSOC_EV_PEER_DELETE_RESP:
    case QCC2072_ASSOC_EV_PEER_STA_KICKOUT: {
        struct qcc2072_assoc_peer_event p;
        if (qcc2072_assoc_parse_peer_event(ev, n, &p)) { s->bad_events++; break; }
        if (!link_active(s) || !same(p.mac, s->link.bssid, 6) ||
            (id != QCC2072_ASSOC_EV_PEER_STA_KICKOUT && p.vdev_id != s->link.vdev_id)) { s->foreign_events++; break; }
        if (id == QCC2072_ASSOC_EV_PEER_ASSOC_CONF && s->wait == W_ASSOC_CONF) s->response = 1;
        else if (id == QCC2072_ASSOC_EV_PEER_DELETE_RESP && s->wait == W_DELETED) {
            s->response = 1;
            if (s->deadline < now + T_PEER_DELETE) s->deadline = now + T_PEER_DELETE; /* then the unmap */
        } else if (id == QCC2072_ASSOC_EV_PEER_STA_KICKOUT && s->state != QCC2072_ASSOC_TEARDOWN)
            teardown(s, QCC2072_ASSOC_E_KICKOUT | (p.reason & 0xffU), 4 /* inactivity */, 1);
        else s->foreign_events++;
        break;
    }
    case QCC2072_ASSOC_EV_ROAM: { /* ath12k_roam_event: beacon miss -> mac80211 connection loss */
        struct qcc2072_assoc_peer_event r;
        if (qcc2072_assoc_parse_roam(ev, n, &r)) { s->bad_events++; break; }
        if (r.vdev_id != s->link.vdev_id || r.reason != QCC2072_ASSOC_ROAM_REASON_BEACON_MISS ||
            (s->state != QCC2072_ASSOC_ASSOCIATED && s->state != QCC2072_ASSOC_AUTHORIZED)) { s->foreign_events++; break; }
        teardown(s, QCC2072_ASSOC_E_KICKOUT | 0x80U, 4 /* inactivity */, 1);
        break;
    }
    default:
        s->unknown_events++;
        break;
    }
    s->in_call = 0;
    return 0;
}

int qcc2072_assoc_htt_event(struct qcc2072_assoc *s, uint64_t now, const uint8_t *m, size_t n)
{
    struct qcc2072_assoc_peer_map p;
    (void)now;
    if (!s || !m || !s->initialized) return QCC2072_INVALID_ARGUMENT;
    int rc = qcc2072_assoc_parse_htt_peer(m, n, &p);
    if (rc == QCC2072_BAD_STATE) { s->unknown_events++; return 0; }
    if (rc) { s->bad_events++; return 0; }
    if (p.unmap) {
        if (s->peer_mapped && p.peer_id == s->peer_id) { s->peer_unmapped = 1; s->peer_mapped = 0; }
        else s->foreign_events++;
        return 0;
    }
    /* ath12k_dp_link_peer_map_event for the BSS peer we created on our vdev */
    if (!link_active(s) || !s->peer_exists || s->peer_mapped || p.vdev_id != s->link.vdev_id ||
        !same(p.mac, s->link.bssid, 6)) { s->foreign_events++; return 0; }
    s->peer_id = p.peer_id; s->ast_hash = p.ast_hash; s->hw_peer_id = p.hw_peer_id; s->peer_mapped = 1;
    return 0;
}

/* ------------------------------------------------------------------ data path hook */
int qcc2072_assoc_link_info(const struct qcc2072_assoc *s, struct qcc2072_assoc_link *l)
{
    if (!s || !l) return QCC2072_INVALID_ARGUMENT;
    zero(l, sizeof(*l));
    l->state = s->state; l->vdev_id = s->link.vdev_id; l->pdev_id = s->link.pdev_id; l->freq_mhz = s->link.freq_mhz;
    l->tx_encap = s->tx_encap; l->rx_decap = s->rx_decap;
    l->peer_id = s->peer_id; l->ast_hash = s->ast_hash; l->hw_peer_id = s->hw_peer_id; l->aid = s->aid;
    copy(l->bssid, s->link.bssid, 6); copy(l->own_mac, s->link.own_mac, 6);
    l->peer_mapped = s->peer_mapped;
    l->associated = s->state == QCC2072_ASSOC_ASSOCIATED || s->state == QCC2072_ASSOC_AUTHORIZED;
    l->authorized = s->authorized && l->associated; l->ptk = s->ptk; l->gtk_mask = s->gtk_mask; l->secure = s->secure;
    l->qos = s->peer.qos_flag; l->ht = s->peer.ht_flag;
    l->link_transaction = l->associated ? s->link.transaction : 0;
    return 0;
}

int qcc2072_assoc_eapol_admit(const struct qcc2072_assoc *s, const uint8_t *eth, size_t n, int transmit)
{
    if (!s || !eth) return QCC2072_INVALID_ARGUMENT;
    if (s->state != QCC2072_ASSOC_ASSOCIATED && s->state != QCC2072_ASSOC_AUTHORIZED) return QCC2072_BAD_STATE;
    if (n < 18 || eth[12] != 0x88 || eth[13] != 0x8e) return QCC2072_BAD_WIRE;
    const uint8_t *dst = eth, *src = eth + 6;
    if (transmit) return same(dst, s->link.bssid, 6) && same(src, s->link.own_mac, 6) ? 0 : QCC2072_FOREIGN_PEER;
    return same(src, s->link.bssid, 6) && same(dst, s->link.own_mac, 6) ? 0 : QCC2072_FOREIGN_PEER;
}
