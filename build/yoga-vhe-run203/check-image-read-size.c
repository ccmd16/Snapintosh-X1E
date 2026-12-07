/* Exercise the EFI read-ahead routine with the run202 byte count and synthetic data. */
#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define SNAPBOOT_YOGA_BUFFERED_IMAGE 1
#include "yoga-image-read.h"

enum { mib = 1 << 20, header_bytes = 96 };
static const uint64_t payload = 206258888 - header_bytes;
static uint64_t firmware_limit, offset, requests;

static efi_status fake_read(struct efi_file *file, uint64_t *count, void *output)
{
    (void)file;
    ++requests;
    if (*count > firmware_limit) *count = firmware_limit;
    if (*count > payload - offset) *count = payload - offset;
    memset(output, 0xa5, (size_t)*count);
    offset += *count;
    return 0;
}

static void check(uint64_t buffer_mib, uint64_t firmware_mib, uint64_t expected_requests)
{
    const uint64_t bytes = buffer_mib * mib;
    uint8_t *cache = malloc((size_t)bytes);
    uint8_t output[65536];
    assert(cache);
    struct yoga_image_reader reader = {.cache = cache, .capacity = bytes, .unread = payload};
    firmware_limit = firmware_mib * mib;
    offset = requests = 0;
    for (uint64_t remaining = payload; remaining;) {
        uint64_t count = remaining < sizeof output ? remaining : sizeof output;
        assert(!yoga_image_read(&reader, &count, output, fake_read) && count);
        assert(output[0] == 0xa5 && output[count - 1] == 0xa5);
        remaining -= count;
    }
    assert(offset == payload && reader.unread == 0 && requests == expected_requests);
    printf("buffer=%llu MiB firmware_limit=%llu MiB total_reads=%llu\n",
           (unsigned long long)buffer_mib, (unsigned long long)firmware_mib,
           (unsigned long long)(requests + 2));  /* loader also reads the header and checks EOF */
    free(cache);
}

int main(void)
{
    check(4, 8, 50);
    check(8, 8, 25);
    check(8, 4, 50);
    return 0;
}
