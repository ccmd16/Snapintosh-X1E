/* SPDX-License-Identifier: MIT */
/* Bare-metal EL2 USB 3.0 (xHCI + BOT/SCSI) backend for virtual Apple ANS2 window mode.
 *
 * Targets ONLY the allow-listed Partition 4 on the external USB SSD, triple-checked
 * by GPT Unique Partition GUID and exact LBA bounds. Never touches internal NVMe.
 */
#ifndef SNAP_COMPAT_ANS_XHCI_H
#define SNAP_COMPAT_ANS_XHCI_H
#include <stdint.h>

int64_t ans_xhci_prepare(uint64_t res, uint64_t disk_bytes);
void ans_xhci_stop(uint64_t res);
int ans_xhci_read(uint64_t res, uint64_t disk_blocks, uint64_t lba, uint64_t n,
                  volatile uint8_t **data);
int ans_xhci_prepare_write(uint64_t res, uint64_t disk_blocks, uint64_t lba, uint64_t n,
                           volatile uint8_t **data);
int ans_xhci_write(uint64_t res, uint64_t disk_blocks, uint64_t lba, uint64_t n);
int ans_xhci_flush(uint64_t res);
#endif
