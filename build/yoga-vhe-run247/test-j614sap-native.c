#include <assert.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include "native-call-j614sap.h"
#include "native-writer-j614sap.h"

int main(void) {
    FILE *f = fopen("build/yoga-vhe-run247/j614sap-pages.bin", "rb");
    assert(f != NULL);
    uint8_t *buf = malloc(8 * 4096);
    assert(buf != NULL);
    assert(fread(buf, 1, 8 * 4096, f) == 8 * 4096);
    fclose(f);

    /* 1. Verify ERET return window starting at site 5 (0xbc67e70 -> offset 0xe70 in page 6) */
    const uint32_t *site5 = (const uint32_t *)(buf + 6 * 4096 + 0xe70);
    unsigned eret_idx = native_writer_return_window(site5, 256);
    assert(eret_idx == 112);

    /* 2. Verify native_writer_value() decodes all 6 sites */
    uint64_t regs[31];
    for (unsigned i = 0; i < 31; i++) regs[i] = 0x1000 + i;
    for (unsigned i = 0; i < NATIVE_WRITER_SITE_COUNT; i++) {
        const struct native_writer_site *s = &native_writer_sites[i];
        uint64_t val = 0; int spsr = -1; unsigned idx = 99;
        assert(native_writer_value(s->va, s->word, regs, &val, &spsr, &idx) == 1);
        assert(idx == i);
        assert(val == 0x1000 + (s->word & 31));
    }

    /* 3. Verify native_writer_mapping_admit() accepts exact VAs and rejects aliases */
    struct native_writer_mapping m = {{ 0x884ce2000ULL, 0x884ce3000ULL }};
    assert(native_writer_mapping_admit(&m, NATIVE_WRITER_KERNEL_HIGH,
        0xfffffe000bc66000ULL & NATIVE_WRITER_VA_MASK, 0x884ce2000ULL, 8192, 0, 0) == 1);
    assert(native_writer_mapping_admit(&m, NATIVE_WRITER_KERNEL_HIGH,
        (0xfffffe000bc66000ULL + 0x10000) & NATIVE_WRITER_VA_MASK, 0x884ce2000ULL, 8192, 0, 0) == 0);
    assert(native_writer_mapping_admit(&m, NATIVE_WRITER_USER,
        0xfffffe000bc66000ULL & NATIVE_WRITER_VA_MASK, 0x884ce2000ULL, 8192, 0, 0) == 0);

    /* 4. Verify 7-page closure check (calls == 348, writers == 10) + tamper rejection */
    unsigned calls = 0, writers = 0;
    for (unsigned p = 0; p < 7; p++) {
        const uint32_t *w = (const uint32_t *)(buf + p * 4096);
        unsigned nc = 0, nw = 0;
        for (unsigned i = 0; i < 1024; i++) {
            nc += native_call_word(w[i]);
            nw += native_exception_writer(w[i]);
        }
        if (p < 5) assert(nc > 0 && nw == 0);
        else assert(nw > 0 && nc == 0);
        calls += nc; writers += nw;
    }
    assert(calls == 348 && writers == 10);

    /* Tamper check */
    buf[0] ^= 1;
    assert(native_writer_return_window(site5, 256) == 112);
    buf[6 * 4096 + 0xe70] ^= 1;
    assert(native_writer_return_window(site5, 256) == 0);

    free(buf);
    printf("PASS test-j614sap-native (calls=348, writers=10, site5_eret_idx=%u)\n", eret_idx);
    return 0;
}
