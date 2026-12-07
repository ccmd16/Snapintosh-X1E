#include <assert.h>
#include <stdio.h>
#include <string.h>
#define SNAPBOOT_YOGA_BUFFERED_IMAGE 1
#include "yoga-image-read.h"

enum { image_bytes = 301, cache_bytes = 55 };
static uint8_t image[image_bytes + 1];
static size_t source_offset, calls, max_read;
static int bad_result;

static efi_status fake_read(struct efi_file *file, uint64_t *count, void *out)
{
    (void)file;
    ++calls;
    if (bad_result == 1) return EFI_ERROR(8);
    if (bad_result == 2) { ++*count; return 0; }
    if (bad_result == 3) { *count = 0; return 0; }
    if (*count > max_read) *count = max_read;
    if (*count > sizeof(image) - source_offset) *count = sizeof(image) - source_offset;
    memcpy(out, image + source_offset, *count);
    source_offset += *count;
    return 0;
}

static void test_stream(struct yoga_image_reader reader, size_t firmware_limit, size_t expected_calls)
{
    max_read = firmware_limit;
    source_offset = calls = 0;
    uint8_t loaded[image_bytes];
    for (size_t offset = 0; offset < image_bytes;) {
        uint64_t count = offset % 7 == 0 ? 13 : 101;
        if (count > image_bytes - offset) count = image_bytes - offset;
        assert(!yoga_image_read(&reader, &count, loaded + offset, fake_read) && count);
        offset += count;
    }
    assert(!memcmp(loaded, image, sizeof(loaded)));
    assert(source_offset == image_bytes);
    if (expected_calls) assert(calls == expected_calls);
    uint64_t eof_check = 1;
    assert(!fake_read(reader.file, &eof_check, loaded) && eof_check == 1);
}

int main(void)
{
    for (size_t i = 0; i < sizeof(image); ++i) image[i] = (uint8_t)(i ^ (i >> 2));
    uint8_t cache[cache_bytes], byte;
    const struct yoga_image_reader buffered = {.cache = cache, .capacity = sizeof(cache), .unread = image_bytes};
    test_stream(buffered, sizeof(image), 6);
    test_stream(buffered, 23, 14);
    test_stream((struct yoga_image_reader){0}, 23, 0);
    for (bad_result = 1; bad_result <= 3; ++bad_result) {
        struct yoga_image_reader reader = buffered;
        uint64_t count = 1;
        assert(yoga_image_read(&reader, &count, &byte, fake_read));
        assert(reader.unread == image_bytes && reader.offset == 0 && reader.valid == 0);
    }
    puts("PASS read-ahead refill boundaries, short reads, direct fallback, trailing data and I/O errors");
    return 0;
}
