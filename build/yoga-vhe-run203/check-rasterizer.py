"""Run the Metal plug-in's rasterizer register encoding without macOS or a GPU."""

import argparse
from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[2]
GPU = ROOT / "Snapintosh/gpu/adreno-kext"
DRAW = GPU / "plugin/AdrenoMetal/AdrenoDrawCommands"


def section(text, start, end):
    offset = text.index(start)
    return text[offset:text.index(end, offset + len(start))]


def harness(draw_file, family):
    stream = (DRAW / "CommandStream.m").read_text()
    helpers = section(stream, "static uint64_t AdrenoField(", "#define INVALID_REG")
    pairs = section(stream, "typedef struct { uint32_t offset, value;", "static void R64(")
    register = section(stream, "#define REG32(", "#define REG64(")
    point_size = section(stream, "#define ADRENO_POINT_SIZE_MIN", "#define ADRENO_UBO_SLOTS")
    rasterizer = section(draw_file.read_text(), "// RASTERIZER", "    // ZSA:")
    lookup = "    const BOOL pointSize = plan ? plan->_pointSize : Valid(POutputRegid(vs, VARYING_SLOT_PSIZ));\n"
    assert rasterizer.count(lookup) == 1
    rasterizer = rasterizer.replace(lookup, "")  # supplied by the fixture instead of a Metal pipeline
    return rf'''#include "AdrenoA{family}xxRegs.h"
#include <assert.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#define ADRENO_TARGET_A7XX {int(family == 7)}
{point_size}
typedef struct {{ int unused; }} AdrenoAddr;
static _Noreturn void AdrenoDrawBug(const char *format, ...) {{
    va_list args;
    va_start(args, format);
    vfprintf(stderr, format, args);
    va_end(args);
    fputc('\n', stderr);
    exit(2);
}}
{(helpers + pairs + register).replace('@"', '"')}
typedef AdrenoRegs AdrenoCS;
static void cs_crb(AdrenoCS *cs, const AdrenoRegs *regs) {{ *cs = *regs; }}
enum {{ MTLWindingClockwise = 1 }};
typedef struct {{ unsigned winding; }} Bindings;

static void encode(AdrenoCS *cs, const Bindings *b, int restart, int pointSize) {{
    AdrenoRegs r;
    regs_reset(&r); {rasterizer}
}}

static void check_once(const AdrenoCS *cs, uint32_t offset, uint32_t value) {{
    unsigned matches = 0;
    for (unsigned i = 0; i < cs->n; ++i) {{
        if (cs->p[i].offset == offset) {{
            assert(cs->p[i].value == value);
            ++matches;
        }}
    }}
    assert(matches == 1);
}}

int main(void) {{
    const uint32_t gras_min = ADRENO_TARGET_A7XX ? 0x8070 : 0x80c0;
    for (unsigned flags = 0; flags < 8; ++flags) {{
        AdrenoCS cs;
        Bindings bindings = {{ flags & 1 }};
        encode(&cs, &bindings, (flags & 2) != 0, (flags & 4) != 0);
        for (unsigned i = 0; i < 16; ++i) {{
            check_once(&cs, gras_min + 2 * i, 0);
            check_once(&cs, gras_min + 2 * i + 1, 0x3f800000);
        }}
#if ADRENO_TARGET_A7XX
        check_once(&cs, 0x88c0, 0);
        check_once(&cs, 0x88c1, 0x3f800000);
        for (unsigned i = 0; i < cs.n; ++i)
            assert(cs.p[i].offset < 0x88b0 || cs.p[i].offset > 0x88cf ||
                   cs.p[i].offset == 0x88c0 || cs.p[i].offset == 0x88c1);
#else
        for (unsigned i = 0; i < 16; ++i) {{
            check_once(&cs, 0x88b0 + i, 0);
            check_once(&cs, 0x88c0 + i, 0x3f800000);
        }}
#endif
    }}
    puts("PASS A{family}xx rasterizer, 8 winding/restart/point-size combinations");
}}
'''


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--cc", default="cc")
    parser.add_argument("--qemu", help="execute each test under qemu-aarch64")
    parser.add_argument("--baseline-draw", type=Path, help="source expected to reproduce the run202 exception")
    args = parser.parse_args()
    cases = [(DRAW / "DrawEncoding.m", family, False) for family in (7, 8)]
    if args.baseline_draw:
        cases.insert(0, (args.baseline_draw, 7, True))

    with TemporaryDirectory(prefix="yoga-rasterizer-") as tmp:
        source = Path(tmp) / "rasterizer.c"
        output = Path(tmp) / "rasterizer"
        for draw_file, family, reproduce in cases:
            source.write_text(harness(draw_file, family))
            command = [args.cc, "-std=c11", "-O2", "-Wall", "-Wextra", "-Werror",
                       "-I", str(GPU / "include"), str(source), "-o", str(output)]
            if args.qemu:
                command.append("-static")
            subprocess.run(command, check=True)
            run = [args.qemu, str(output)] if args.qemu else [str(output)]
            result = subprocess.run(run, capture_output=True, text=True)
            if reproduce:
                assert result.returncode == 2 and "RB_VIEWPORT_ZCLAMP_MIN[1] outside its 1 entries" in result.stderr, result
                print(f"PASS reproduced run202: {result.stderr.strip()}")
            else:
                if result.returncode:
                    raise SystemExit(f"A{family}xx rasterizer failed ({result.returncode}): {result.stderr.strip()}")
                print(result.stdout.strip())


if __name__ == "__main__":
    main()
