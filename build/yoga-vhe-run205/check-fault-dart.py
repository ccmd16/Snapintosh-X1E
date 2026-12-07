"""Run the monitor's DART fault sampling helper with modeled DART tables."""

import argparse
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[2]


def extract(source, header, ending):
    start = source.index(header)
    return source[start:source.index(ending, start) + len(ending)]


STUBS = r'''
#include <assert.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdio.h>

#define ADRENO_WINDOW_BASE UINT64_C(0x40000000)
#define ADRENO_WINDOW_END UINT64_C(0x400000000)
#define SPTM_DART_ADRENO 55
#define DEVICE_OK 0
#define PAGE_SIZE UINT64_C(0x4000)

struct device_model { int ignored; };
struct dart_state { int ignored; };
struct device_state { struct dart_state dart; };
struct params {
    unsigned model_count;
    struct device_model models[2];
};
struct sptm_memory {
    unsigned cookie;
#if SNAP_DART_MEMO
    void *dart_memo;
#endif
};
struct adreno_ib_flight { struct adreno_ib_fault_diag fault; };
struct context {
    const struct params *params;
    struct device_state model_state[2];
    struct adreno_ib_flight flight;
};
#define IB_FLIGHT(c) (&(c)->flight)

static struct params params = {.model_count = 2};
static struct context ctx;
static unsigned admits, memory_calls, reads;
static uint64_t read_addresses[6];
static bool reject;
static uint64_t missing_page;

static int device_dart_admit_frame(const struct device_model *models,
                                   const struct device_state *states, unsigned count,
                                   unsigned type, unsigned device, unsigned sid,
                                   unsigned level, unsigned *index)
{
    assert(models == params.models && states == ctx.model_state);
    assert(count == 2 && type == 5 && device == SPTM_DART_ADRENO);
    assert(sid == 0 && level == 2);
    ++admits;
    if (reject) return -1;
    *index = 1;
    return DEVICE_OK;
}

static struct sptm_memory sptm_context_memory(struct context *c)
{
    assert(c == &ctx);
    ++memory_calls;
    return (struct sptm_memory){.cookie = 23,
#if SNAP_DART_MEMO
                                .dart_memo = &memory_calls,
#endif
    };
}

static uint64_t sptm_dart_leaf(const struct sptm_memory *memory, struct dart_state *dart,
                              unsigned device, unsigned sid, uint64_t iova)
{
    assert(memory->cookie == 23 && dart == &ctx.model_state[1].dart);
#if SNAP_DART_MEMO
    assert(memory->dart_memo == NULL);
#endif
    assert(device == SPTM_DART_ADRENO && sid == 0);
    assert(iova >= ADRENO_WINDOW_BASE && iova < ADRENO_WINDOW_END);
    assert(!(iova % PAGE_SIZE) && reads < sizeof read_addresses / sizeof read_addresses[0]);
    read_addresses[reads++] = iova;
    return iova == missing_page ? 0 : iova | 1;
}
'''


TESTS = r'''
int main(void)
{
    const struct {
        uint64_t far, marker, walk_valid, missing;
        bool reject;
        unsigned admit_count;
        uint64_t expected_reads[6];
    } cases[] = {
        {0xd082eb00, 1, 1, 0, false, 1,
            {0xd082c000, 0xd0828000, 0xd0830000, 0x1d082c000, 0x2d082c000, 0x3d082c000}},
        {0xd082eb00, 1, 1, 0xd082c000, false, 1,
            {0xd082c000, 0xd0828000, 0xd0830000, 0x1d082c000, 0x2d082c000, 0x3d082c000}},
        {0xd082eb00, 1, 1, 0x2d082c000, false, 1,
            {0xd082c000, 0xd0828000, 0xd0830000, 0x1d082c000, 0x2d082c000, 0x3d082c000}},
        {ADRENO_WINDOW_BASE, 1, 1, 0, false, 1,
            {ADRENO_WINDOW_BASE, ADRENO_WINDOW_BASE + PAGE_SIZE, 0x140000000, 0x240000000, 0x340000000}},
        {0x100000000, 1, 1, 0, false, 1, {0x100000000, 0xffffc000, 0x100004000}},
        {ADRENO_WINDOW_END - 1, 1, 1, 0, false, 1, {ADRENO_WINDOW_END - PAGE_SIZE, ADRENO_WINDOW_END - 2 * PAGE_SIZE}},
        {ADRENO_WINDOW_BASE - 1, 1, 1, 0, false, 0, {0}},
        {ADRENO_WINDOW_END, 1, 1, 0, false, 0, {0}},
        {0xd082eb00, 0, 1, 0, false, 0, {0}},
        {0xd082eb00, 1, 0, 0, false, 0, {0}},
        {0xd082eb00, 1, 1, 0, true, 1, {0}},
    };
    for (unsigned i = 0; i < sizeof cases / sizeof cases[0]; ++i) {
        ctx = (struct context){.params = &params};
        struct adreno_ib_fault_diag *d = &ctx.flight.fault;
        d->far = cases[i].far;
        d->marker = cases[i].marker;
        d->walk_valid = cases[i].walk_valid;
        reject = cases[i].reject;
        missing_page = cases[i].missing;
        admits = memory_calls = reads = 0;
        gpu_ib_fault_sample_dart(&ctx);

        unsigned expected_count = 0;
        while (expected_count < sizeof cases[i].expected_reads / sizeof cases[i].expected_reads[0] &&
               cases[i].expected_reads[expected_count]) ++expected_count;
        assert(admits == cases[i].admit_count && reads == expected_count);
        assert(memory_calls == (expected_count != 0) && d->dart_valid == (expected_count != 0));
        for (unsigned j = 0; j < reads; ++j) assert(read_addresses[j] == cases[i].expected_reads[j]);
        const uint64_t page = d->far & ~(PAGE_SIZE - 1);
        assert(d->dart_leaf == (expected_count && page != missing_page ? page | 1 : 0));
        assert(d->dart_prev == (expected_count && page > ADRENO_WINDOW_BASE ? (page - PAGE_SIZE) | 1 : 0));
        assert(d->dart_next == (expected_count && page < ADRENO_WINDOW_END - PAGE_SIZE ? (page + PAGE_SIZE) | 1 : 0));
        for (unsigned j = 0; j < 3; ++j) {
            const uint64_t alias = page + ((uint64_t)(j + 1) << 32);
            assert(d->dart_alias[j] == (expected_count && d->far < UINT64_C(0x100000000) &&
                                       alias < ADRENO_WINDOW_END && alias != missing_page ? alias | 1 : 0));
        }
    }
    printf("PASS DART fault leaf sampling (%zu cases, memo=%d)\n", sizeof cases / sizeof cases[0], SNAP_DART_MEMO);
}
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cc", default="cc")
    parser.add_argument("--qemu", help="Execute ARM64 fixtures under qemu-aarch64")
    args = parser.parse_args()

    header = (ROOT / "Snapintosh/compat/adreno-ib.h").read_text()
    glue = (ROOT / "Snapintosh/probes/xnuboot/gpu_glue.c").read_text()
    diag = extract(header, "struct adreno_ib_fault_diag {", "\n};")
    leaves = extract(glue, "struct gpu_leaf_ctx {", "\n}")
    sample = extract(glue, "static void gpu_ib_fault_sample_dart(struct context *c)\n{", "\n}")

    with TemporaryDirectory(prefix="fault-dart-fixture-") as temporary:
        source = Path(temporary) / "fixture.c"
        executable = Path(temporary) / "fixture"
        for memo in (0, 1):
            preamble = f"#include <stdint.h>\n#define SNAP_ADRENO_IB_FAULT_DETAIL 1\n#define SNAP_DART_MEMO {memo}"
            source.write_text("\n".join((preamble, diag, STUBS, leaves, sample, TESTS)))
            static = ["-static"] if args.qemu else []
            subprocess.run([args.cc, "-std=c11", "-Wall", "-Wextra", "-Werror", *static,
                            source, "-o", executable], check=True)
            subprocess.run([args.qemu, executable] if args.qemu else [executable], check=True)


if __name__ == "__main__":
    main()
