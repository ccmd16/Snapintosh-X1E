/* Host-only estimate for the current EFI SHA loop on synthetic data. */
#include <stdio.h>
#include <stdlib.h>
#include <time.h>
#include "sha256.h"

int main(void)
{
    const size_t bytes = 206258888;
    void *data = malloc(bytes);
    if (!data)
        return 1;
    for (size_t i = 0; i < bytes; ++i)
        ((unsigned char *)data)[i] = (unsigned char)i;
    for (int run = 0; run < 3; ++run) {
        unsigned char digest[32];
        clock_t before = clock();
        q1n1_sha256(data, bytes, digest);
        long long elapsed_ms = (long long)(clock() - before) * 1000 / CLOCKS_PER_SEC;
        printf("%zu bytes, %lld CPU ms, digest ", bytes, elapsed_ms);
        for (size_t i = 0; i < sizeof(digest); ++i)
            printf("%02x", (unsigned int)digest[i]);
        putchar('\n');
    }
    free(data);
    return 0;
}
