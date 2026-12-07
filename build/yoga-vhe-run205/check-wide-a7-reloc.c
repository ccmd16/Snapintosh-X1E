/* SPDX-License-Identifier: MIT */
#include <inttypes.h>
#include <stdio.h>
#include "adreno-ib-command.h"
#include "AdrenoA7xxRegs.h"

#define NONE ADRENO_IB_RELOC_NO_HI
#include "relocate.inc"

struct wide_resources {
    uint64_t ubo;
    uint64_t target;
};

static int resolve(void *context, uint32_t id, unsigned access,
                   uint64_t offset, uint64_t length, uint64_t *address)
{
    const struct wide_resources *resources = context;
    if (id == 1 && access == ADRENO_IB_ACCESS_READ && offset == 0x40 && length == 0x40)
        *address = resources->ubo + offset;
    else if (id == 2 && access == (ADRENO_IB_ACCESS_READ | ADRENO_IB_ACCESS_WRITE) &&
             offset == 0 && length == 0x4000)
        *address = resources->target;
    else
        return -1;
    return 0;
}

int main(void)
{
    const uint32_t size = A8XX_DESC_A6XX_UBO_1__SIZE(4);
    _Alignas(64) uint32_t words[] = {0, size, 0, 0};
    struct adreno_ib_reloc relocs[] = {
        {0, 4, ADRENO_IB_RELOC_RESOURCE, ADRENO_IB_ACCESS_READ, 6,
         A8XX_DESC_A6XX_UBO_1__BASE_HI__WIDTH, 1, 0x40, 0x40},
        {8, 12, ADRENO_IB_RELOC_RESOURCE, ADRENO_IB_ACCESS_READ | ADRENO_IB_ACCESS_WRITE, 6,
         ADRENO_IB_HI_BITS_REG64, 2, 0, 0x4000},
    };
    uint16_t order[2];
    uint8_t used[2];
    uint64_t targets[1];
    struct adreno_ib_work work = {
        .command = {.ib_dwords = 4, .reloc_count = 2},
        .data_offset = sizeof words,
        .package_bytes = sizeof words,
        .package = (uint8_t *)words,
        .relocs = relocs,
        .order = order,
        .used = used,
        .targets = targets,
    };
    struct wide_resources resources = {.ubo = 0x1d082c000, .target = 0x3d372c000};
    const int result = adreno_ib_relocate(&work, resolve, &resources);
    const uint64_t ubo = (uint64_t)(words[1] & A8XX_DESC_A6XX_UBO_1__BASE_HI__MASK) << 32 | words[0];
    const uint64_t target_address = (uint64_t)words[3] << 32 | words[2];
    if (result || ubo != resources.ubo + 0x40 || target_address != resources.target ||
        (words[1] & A8XX_DESC_A6XX_UBO_1__SIZE__MASK) != size) {
        fprintf(stderr, "FAIL A7 wide relocation, status=%d UBO=%#" PRIx64 " high=%#x MRT=%#" PRIx64 "\n",
                result, ubo, words[1], target_address);
        return 1;
    }
    printf("PASS A7 wide relocation UBO=%#" PRIx64 " high=%#x MRT=%#" PRIx64 "\n",
           ubo, words[1], target_address);
    return 0;
}
