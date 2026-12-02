/* SPDX-License-Identifier: MIT */
#include "yoga-metal-trust.h"
#include <assert.h>
#include <stdio.h>
#include <string.h>

int main(void)
{
    enum { USED = 5 * 24, CAPACITY = USED + 3 * 24 };
    const uint8_t old[2][24] = {{0x10}, {0x80}};
    const uint8_t next[24] = {0x40};
    uint8_t cache[CAPACITY] = {2};
    uint8_t base[3 * 24] = {2};
    uint8_t digest[32], untouched[CAPACITY];
    cache[20] = 4;
    cache[1 * 24] = 0x10;
    cache[2 * 24] = 0x20;
    cache[3 * 24] = 0x60;
    cache[4 * 24] = 0x80;
    base[20] = 2;
    base[1 * 24] = 0x20;
    base[2 * 24] = 0x60;
    q1n1_sha256(base, sizeof(base), digest);

    memcpy(untouched, cache, sizeof(cache));
    assert(!yoga_metal_trust_add(cache, USED, USED, 2, digest, old, next));
    assert(!yoga_metal_trust_add(cache, USED, CAPACITY, 2, digest, old, old[0]));
    assert(!memcmp(cache, untouched, sizeof(cache)));
    cache[2 * 24 + 1] = 1;
    assert(!yoga_metal_trust_add(cache, USED, CAPACITY, 2, digest, old, next));
    assert(cache[20] == 4 && cache[2 * 24 + 1] == 1);
    cache[2 * 24 + 1] = 0;
    cache[USED] = 1;
    assert(!yoga_metal_trust_add(cache, USED, CAPACITY, 2, digest, old, next));
    cache[USED] = 0;
    assert(!memcmp(cache, untouched, sizeof(cache)));

    assert(yoga_metal_trust_add(cache, USED, CAPACITY, 2, digest, old, next));
    assert(cache[20] == 5);
    assert(!memcmp(cache + 3 * 24, next, 24));
    assert(!memcmp(cache + 24, untouched + 24, 2 * 24));
    assert(!memcmp(cache + 4 * 24, untouched + 3 * 24, 2 * 24));
    puts("PASS pinned trust input, rejection paths and exact sorted insertion");

    uint8_t rows[3 * 24] = {0};
    rows[0] = 0x05;
    rows[24] = 0x40;
    rows[48] = 0xf0;
    memcpy(cache, untouched, sizeof(cache));
    assert(!yoga_metal_trust_add_rows(cache, USED, USED + 2 * 24, 2, digest, old, rows, 3));
    assert(!memcmp(cache, untouched, sizeof(cache)));
    rows[48] = 0x80;
    assert(!yoga_metal_trust_add_rows(cache, USED, CAPACITY, 2, digest, old, rows, 3));
    assert(!memcmp(cache, untouched, sizeof(cache)));
    rows[48] = 0x40;
    assert(!yoga_metal_trust_add_rows(cache, USED, CAPACITY, 2, digest, old, rows, 3));
    assert(!memcmp(cache, untouched, sizeof(cache)));
    rows[48] = 0xf0;
    cache[CAPACITY - 1] = 1;
    assert(!yoga_metal_trust_add_rows(cache, USED, CAPACITY, 2, digest, old, rows, 3));
    cache[CAPACITY - 1] = 0;
    assert(!memcmp(cache, untouched, sizeof(cache)));

    assert(yoga_metal_trust_add_rows(cache, USED, CAPACITY, 2, digest, old, rows, 3));
    assert(cache[20] == 7);
    const uint8_t *expected[] = {rows, old[0], base + 24, rows + 24, base + 48, old[1], rows + 48};
    for (unsigned i = 0; i < sizeof(expected) / sizeof(expected[0]); ++i)
        assert(!memcmp(cache + (i + 1) * 24, expected[i], 24));
    puts("PASS atomic three-row insertion, duplicate rejection and reserved capacity");
}
