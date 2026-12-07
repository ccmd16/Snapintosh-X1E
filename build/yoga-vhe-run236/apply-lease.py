#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Add opt-in Yoga CDC renewal to the existing EL2 run watchdog."""
from pathlib import Path

root = Path(__file__).resolve().parents[2]
probe = root / "Snapintosh/probes/xnuboot"
uefi = root / "q1n1/platform/uefi"
changed = {}
gate = "#if defined(SNAP_YOGA_CDC_LEASE_SECONDS) && SNAP_YOGA_CDC_LEASE_SECONDS"

def edit(path, before, after, count=1):
    text = changed[path] if path in changed else path.read_text()
    if text.count(before) != count:
        raise ValueError(f"{path.name}: expected {count} matches for {before!r}")
    changed[path] = text.replace(before, after.replace("@LEASE@", gate))

edit(probe / "context.c", "    struct early_stop_state early_stop;",
    """    struct early_stop_state early_stop;
@LEASE@
    uint64_t cdc_lease_deadline;
#endif""")

timer = probe / "clock_timer.c"
edit(timer, "/* The deadline this CPU's timer honours:",
    """@LEASE@
/* The host grants one absolute deadline. The boot relay keeps its handback margin. */
static uint64_t watchdog_lease_end(struct context *c, uint64_t end, uint64_t now, uint64_t margin)
{
    uint64_t lease = __atomic_load_n(&c->cdc_lease_deadline, __ATOMIC_ACQUIRE);
    uint64_t candidate = lease + margin;
    if (lease && (int64_t)(candidate - now) > 0 && (int64_t)(candidate - end) > 0)
        return candidate;
    return end;
}
#endif

/* Consult the shared lease only when this CPU's current deadline arrives. */
static inline int watchdog_expired(struct context *c, struct vcpu *v, uint64_t now)
{
    (void)c;
    uint64_t end = v->watchdog_deadline;
    if ((int64_t)(now - end) < 0) return 0;
@LEASE@
    uint64_t renewed = watchdog_lease_end(c, end, now, 0);
    if (renewed != end) {
        v->watchdog_deadline = renewed;
        return 0;
    }
#endif
    return 1;
}

/* The deadline this CPU's timer honours:""")
edit(timer, "            result=guest_service_wait_expiry(now,deadline,v->watchdog_live,v->watchdog_deadline);",
    """@LEASE@
            if (v->watchdog_live) (void)watchdog_expired(c, v, now);
#endif
            result=guest_service_wait_expiry(now,deadline,v->watchdog_live,v->watchdog_deadline);""")
edit(timer, "    uint64_t end = run_deadline(c);",
    """@LEASE@
    (void)watchdog_expired(c, vcpu_of(c), physical);
#endif
    uint64_t end = run_deadline(c);""")
edit(probe / "trap_entry.c", "if ((int64_t)(now - vcpu_of(c)->watchdog_deadline) >= 0) return 1;",
    "if (watchdog_expired(c, vcpu_of(c), now)) return 1;")
edit(probe / "fine_locks_dispatch.c", "(v->watchdog_live && (int64_t)(now-v->watchdog_deadline)>=0)",
    "(v->watchdog_live && watchdog_expired(c, v, now))", 2)
edit(probe / "async.c", "    if (which == ASYNC_IRQ && (ctl & CNTHP_ISTATUS) &&\n",
    """@LEASE@
    if (which == ASYNC_IRQ && (ctl & CNTHP_ISTATUS) && vcpu_of(c)->watchdog_live)
        (void)watchdog_expired(c, vcpu_of(c), physical);
#endif
    if (which == ASYNC_IRQ && (ctl & CNTHP_ISTATUS) &&
""")
edit(probe / "early_stop_thermal.c", "    if (latched != 1) {",
    """@LEASE@
    if (console && latched == 2) { /* q1n1 Q1N1_CALL_CDC_RENEW */
        uint64_t end = after + (uint64_t)SNAP_YOGA_CDC_LEASE_SECONDS * c->params->clock_host_hz;
        __atomic_store_n(&c->cdc_lease_deadline, end, __ATOMIC_RELEASE);
        return 0;
    }
#endif
    if (latched != 1) {""")
edit(probe / "cpu_boot.c", "        case BOOT_WAIT_STOP:\n            r->stop_requested++;",
    """        case BOOT_WAIT_STOP:
@LEASE@
            if (w.phase) {
                uint64_t end = w.launched + w.session;
                uint64_t renewed = watchdog_lease_end(c, end, w.now, 60 * hz);
                if (renewed != end) {
                    w.session = renewed - w.launched;
                    break;
                }
            }
#endif
            r->stop_requested++;""")

edit(uefi / "call-service.h", "#define Q1N1_CALL_DISARM 3u",
    "#define Q1N1_CALL_DISARM 3u\n#define Q1N1_CALL_CDC_RENEW 2u /* POLL result, Yoga CDC RTS transition */")
edit(uefi / "qcom-dwc3.h", "        uint8_t ep_in, ep_out, ready;",
    """        uint8_t ep_in, ep_out, ready;
#ifdef SNAPBOOT_YOGA_CDC_LEASE
        uint8_t rts;
#endif""")
edit(uefi / "qcom-dwc3.c", "            d->pipe[pipe].ready = value & 1;",
    """            d->pipe[pipe].ready = value & 1;
#ifdef SNAPBOOT_YOGA_CDC_LEASE
            if (type == 0x21 && !index && !length && !(value & ~3u))
                d->pipe[pipe].rts = !!(value & 2);
#endif""")
edit(uefi / "yoga-usb-console.h", "    uint32_t hs, ss;",
    """    uint32_t hs, ss;
#ifdef SNAPBOOT_YOGA_CDC_LEASE
    unsigned rts_valid, last_rts, heartbeat_reported;
#endif""")
edit(uefi / "yoga-usb-console.h", "void yoga_usb_console_poll(struct yoga_usb_console *, struct q1n1_console_view *, int input_enabled);",
    """void yoga_usb_console_poll(struct yoga_usb_console *, struct q1n1_console_view *, int input_enabled);
#ifdef SNAPBOOT_YOGA_CDC_LEASE
int yoga_usb_console_heartbeat(struct yoga_usb_console *);
#endif""")
edit(uefi / "yoga-usb-console.c", "void yoga_usb_console_poll(struct yoga_usb_console *s,",
    """#ifdef SNAPBOOT_YOGA_CDC_LEASE
/* Poll records the ready state. A reattach sets a new baseline for RTS. */
int yoga_usb_console_heartbeat(struct yoga_usb_console *s)
{
    if (!s->ready) {
        s->rts_valid = 0;
        return 0;
    }
    unsigned rts = s->device.pipe[CDC_PIPE].rts;
    int changed = s->rts_valid && rts != s->last_rts;
    s->last_rts = rts;
    s->rts_valid = 1;
    if (changed && !s->heartbeat_reported) {
        static const uint8_t ack[] = "\\r\\nYOGA_CDC_HEARTBEAT_SEEN\\r\\n";
        struct qdwc3_ring *tx = &s->device.pipe[CDC_PIPE].device2host;
        if (tx->size - (tx->head - tx->tail) >= sizeof(ack) - 1) {
            qdwc3_write(&s->device, CDC_PIPE, ack, sizeof(ack) - 1);
            s->heartbeat_reported = 1;
        }
    }
    return changed;
}
#endif

void yoga_usb_console_poll(struct yoga_usb_console *s,""")
edit(uefi / "snapboot-boot.c", "    return result == Q1N1_CALL_E_ARGS ? result : 0;",
    """#ifdef SNAPBOOT_YOGA_CDC_LEASE
    if (result != Q1N1_CALL_E_ARGS && yoga_usb_console_heartbeat(&yoga_cdc))
        return Q1N1_CALL_CDC_RENEW;
#endif
    return result == Q1N1_CALL_E_ARGS ? result : 0;""")
for path, updated in changed.items():
    path.write_text(updated)
    print(path.relative_to(root))
