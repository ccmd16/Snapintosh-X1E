/* SPDX-License-Identifier: MIT */
#pragma once

#include "sha256.h"

enum { YOGA_TRUST_PAGE = 0x4000, YOGA_TRUST_ROW = 24, YOGA_TRUST_HEADER = 24 };

static inline int yoga_trust_compare(const uint8_t *a, const uint8_t *b, size_t len)
{
    for (size_t i = 0; i < len; ++i)
        if (a[i] != b[i]) return a[i] < b[i] ? -1 : 1;
    return 0;
}

static inline uint32_t yoga_trust_u32(const uint8_t *bytes)
{
    return (uint32_t)bytes[0] | (uint32_t)bytes[1] << 8 |
           (uint32_t)bytes[2] << 16 | (uint32_t)bytes[3] << 24;
}

static inline void yoga_trust_put32(uint8_t *bytes, uint32_t value)
{
    for (unsigned i = 0; i < 4; ++i)
        bytes[i] = (uint8_t)(value >> (i * 8));
}

/* Match the pinned base plus the two exact run172 entries before extending it.
 * Verify all additions before putting any of them into the reserved space. */
static inline int yoga_metal_trust_add_rows(uint8_t *cache, size_t used, size_t capacity,
                                          uint32_t base_count, const uint8_t base_sha[32],
                                          const uint8_t old[2][YOGA_TRUST_ROW],
                                          const uint8_t *next, unsigned count)
{
    if (!count || count > 3 || base_count > UINT32_MAX - 2 - count ||
        used < YOGA_TRUST_HEADER || used > capacity ||
        capacity - used < count * YOGA_TRUST_ROW ||
        (used - YOGA_TRUST_HEADER) % YOGA_TRUST_ROW ||
        (used - YOGA_TRUST_HEADER) / YOGA_TRUST_ROW != (uint64_t)base_count + 2 ||
        yoga_trust_u32(cache) != 2 || yoga_trust_u32(cache + 20) != base_count + 2)
        return 0;
    for (unsigned i = 1; i < count; ++i)
        if (yoga_trust_compare(next + (i - 1) * YOGA_TRUST_ROW, next + i * YOGA_TRUST_ROW, 20) >= 0)
            return 0;

    uint8_t base_header[YOGA_TRUST_HEADER], digest[32];
    for (size_t i = 0; i < sizeof(base_header); ++i) base_header[i] = cache[i];
    yoga_trust_put32(base_header + 20, base_count);
    struct q1n1_sha256 hash;
    q1n1_sha256_init(&hash);
    q1n1_sha256_update(&hash, base_header, sizeof(base_header));

    unsigned old_seen = 0;
    for (size_t i = YOGA_TRUST_HEADER; i < used; i += YOGA_TRUST_ROW) {
        const uint8_t *row = cache + i;
        if (i > YOGA_TRUST_HEADER && yoga_trust_compare(row - YOGA_TRUST_ROW, row, 20) >= 0)
            return 0;
        for (unsigned j = 0; j < count; ++j)
            if (!yoga_trust_compare(row, next + j * YOGA_TRUST_ROW, 20)) return 0;
        if (!yoga_trust_compare(row, old[0], YOGA_TRUST_ROW)) old_seen |= 1;
        else if (!yoga_trust_compare(row, old[1], YOGA_TRUST_ROW)) old_seen |= 2;
        else q1n1_sha256_update(&hash, row, YOGA_TRUST_ROW);
    }
    q1n1_sha256_final(&hash, digest);
    if (old_seen != 3 || yoga_trust_compare(digest, base_sha, sizeof(digest)))
        return 0;
    const size_t extra = count * YOGA_TRUST_ROW;
    for (size_t i = 0; i < extra; ++i)
        if (cache[used + i]) return 0;

    size_t source = used, destination = used + extra;
    for (unsigned remaining = count; remaining;) {
        const uint8_t *row = next + (remaining - 1) * YOGA_TRUST_ROW;
        if (source > YOGA_TRUST_HEADER &&
            yoga_trust_compare(cache + source - YOGA_TRUST_ROW, row, 20) > 0) {
            source -= YOGA_TRUST_ROW;
            row = cache + source;
        } else {
            --remaining;
        }
        destination -= YOGA_TRUST_ROW;
        for (size_t j = 0; j < YOGA_TRUST_ROW; ++j) cache[destination + j] = row[j];
    }
    yoga_trust_put32(cache + 20, base_count + 2 + count);
    return 1;
}

static inline int yoga_metal_trust_add(uint8_t *cache, size_t used, size_t capacity,
                                      uint32_t base_count, const uint8_t base_sha[32],
                                      const uint8_t old[2][YOGA_TRUST_ROW], const uint8_t next[YOGA_TRUST_ROW])
{
    return yoga_metal_trust_add_rows(cache, used, capacity, base_count, base_sha, old, next, 1);
}
