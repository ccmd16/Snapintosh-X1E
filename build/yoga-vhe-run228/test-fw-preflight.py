#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Test the EFI firmware and temporary adjacent-RAM preflight with callable stubs."""

from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

OUT = Path(__file__).resolve().parent
UEFI = OUT.parents[1] / "q1n1/platform/uefi"
source = (UEFI / "snapboot-boot.c").read_text()
start = source.index("static struct snap_usblog_yoga_fw yoga_fw;")
end = source.index("\n#endif\n\nstatic efi_status leave_boot_services", start)
prefix = r'''
#include <assert.h>
#include <stdio.h>
#include "efi.h"
#include "usb-msc-log.h"
#define PAGE_BYTES 4096
#define EFI_ALLOCATE_ADDRESS 2u
#define EFI_DEVICE_ERROR EFI_ERROR(7)
static struct { uint64_t base, reserve_bytes; } pins = {0x880000000, 31109349376};
'''
suffix = r'''
static unsigned found, reserved, released;
static efi_status alloc_rc, free_rc;
static int incorrect_address;
static uint64_t handed_out;

static efi_status locate(efi_guid *guid, void *registration, void **result)
{
    assert(!registration);
    found++;
    if (guid->a == 0x32d2963a) {
        *result = &found;
        return 0;
    }
    assert(guid->a == 0x7429eb07);
    return EFI_NOT_FOUND;
}

static efi_status no_interface(efi_guid *guid, void *registration, void **result)
{
    (void)guid;
    (void)registration;
    *result = NULL;
    return 0;
}

static efi_status reserve(uint32_t type, uint32_t memory_type, uint64_t pages, uint64_t *address)
{
    reserved++;
    assert(type == EFI_ALLOCATE_ADDRESS && memory_type == EFI_LOADER_DATA);
    assert(pages == 262144 && *address == UINT64_C(0xfbe430000));
    if (incorrect_address) *address += PAGE_BYTES;
    handed_out = *address;
    return alloc_rc;
}

static efi_status release(uint64_t address, uint64_t pages)
{
    released++;
    assert(address == handed_out && pages == 262144);
    return free_rc;
}

int main(void)
{
    struct efi_boot_services bs = {.locate_protocol = locate, .allocate_pages = reserve,
                                   .free_pages = release};
    assert(!yoga_firmware_preflight(&bs));
    assert(found == 2 && reserved == 1 && released == 1);
    assert(yoga_fw.magic == SNAP_USBLOG_YOGA_FW_MAGIC && !yoga_fw.usb_function_status);
    assert(yoga_fw.qcom_glink_status == EFI_NOT_FOUND);
    assert(yoga_fw.extra_base == UINT64_C(0xfbe430000) && yoga_fw.extra_bytes == (1u << 30));
    assert(!yoga_fw.allocate_status && !yoga_fw.free_status);
    assert(yoga_locate_efi_protocol(&bs, &(efi_guid){.a = 0x7429eb07}) == EFI_NOT_FOUND);

    bs.locate_protocol = no_interface;
    alloc_rc = EFI_NOT_FOUND;
    assert(!yoga_firmware_preflight(&bs));
    assert(yoga_fw.usb_function_status == EFI_DEVICE_ERROR && yoga_fw.qcom_glink_status == EFI_DEVICE_ERROR);
    assert(yoga_fw.allocate_status == EFI_NOT_FOUND && yoga_fw.free_status == EFI_UNSUPPORTED);
    assert(reserved == 2 && released == 1);

    bs.locate_protocol = NULL;
    alloc_rc = 0;
    incorrect_address = 1;
    assert(!yoga_firmware_preflight(&bs));
    assert(yoga_fw.usb_function_status == EFI_UNSUPPORTED && yoga_fw.allocate_status == EFI_DEVICE_ERROR);
    assert(reserved == 3 && released == 2);

    free_rc = EFI_DEVICE_ERROR;
    incorrect_address = 0;
    assert(yoga_firmware_preflight(&bs) == EFI_DEVICE_ERROR);
    assert(reserved == 4 && released == 3 && yoga_fw.free_status == EFI_DEVICE_ERROR);

    pins.reserve_bytes += 1u << 30;
    assert(!yoga_firmware_preflight(&bs));
    assert(yoga_fw.allocate_status == EFI_UNSUPPORTED && yoga_fw.free_status == EFI_UNSUPPORTED);
    assert(reserved == 4 && released == 3);
    puts("PASS EFI discovery, exact RAM allocation, release and firmware errors");
}
'''
with TemporaryDirectory(dir=OUT) as directory:
    work = Path(directory)
    fixture = work / "fw-preflight.c"
    fixture.write_text(prefix + source[start:end] + suffix)
    executable = work / "fw-preflight"
    subprocess.run(["gcc", "-std=c11", "-Wall", "-Wextra", "-Werror", "-O2", "-static",
                    "-I", UEFI, fixture, "-o", executable], check=True)
    subprocess.run(["qemu-aarch64", executable], check=True)
