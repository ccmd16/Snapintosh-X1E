/* SPDX-License-Identifier: MIT */
#ifndef SNAP_XNUBOOT_VHE_CLOCK_H
#define SNAP_XNUBOOT_VHE_CLOCK_H

#include <stdint.h>

enum vhe_clock_probe_result {
    VHE_CLOCK_PROBE_OK = 0,
    VHE_CLOCK_PROBE_GUEST_WRITE = 3,
    VHE_CLOCK_PROBE_HOST_CHANGED = 4,
    VHE_CLOCK_PROBE_GUEST_RESTORE = 5,
};

/* Precondition: executing at EL2 with HCR_EL2.E2H=1 and no guest running.
 * CNTKCTL_EL12 addresses the guest bank while CNTHCTL_EL2 addresses the
 * host controls. Toggle guest EL0PCTEN only, then restore the full bank.
 * The synchronization is also needed between accesses via distinct names. */
static inline unsigned vhe_clock_alias_probe(void)
{
    uint64_t guest, host, guest_readback, host_readback, guest_restored;
    __asm__ volatile("mrs %0, cntkctl_el12; mrs %1, cnthctl_el2"
                     : "=r"(guest), "=r"(host) :: "memory");
    const uint64_t el0pcten = 1;
    const uint64_t trial = guest ^ el0pcten;
    __asm__ volatile("msr cntkctl_el12, %2; isb; "
                     "mrs %0, cntkctl_el12; mrs %1, cnthctl_el2"
                     : "=r"(guest_readback), "=r"(host_readback)
                     : "r"(trial) : "memory");
    __asm__ volatile("msr cntkctl_el12, %1; isb; mrs %0, cntkctl_el12"
                     : "=r"(guest_restored) : "r"(guest) : "memory");
    if (host_readback != host) {
        __asm__ volatile("msr cnthctl_el2, %0; isb" :: "r"(host) : "memory");
        return VHE_CLOCK_PROBE_HOST_CHANGED;
    }
    if (guest_restored != guest) return VHE_CLOCK_PROBE_GUEST_RESTORE;
    if (guest_readback != trial) return VHE_CLOCK_PROBE_GUEST_WRITE;
    return VHE_CLOCK_PROBE_OK;
}

#endif
