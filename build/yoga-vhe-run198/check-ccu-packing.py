"""Exercise the Metal plug-in's CCU register packing with a host C compiler."""

from pathlib import Path
import re
import subprocess
import sys
from tempfile import TemporaryDirectory


ROOT = Path(__file__).resolve().parents[2]
GPU = ROOT / "Snapintosh/gpu/adreno-kext"
DRAW = GPU / "plugin/AdrenoMetal/AdrenoDrawCommands"
CC = sys.argv[1] if len(sys.argv) > 1 else "clang"

stream = (DRAW / "CommandStream.m").read_text()
packing = stream[stream.index("static uint64_t AdrenoField("):
                 stream.index("// M._field_bits for fixed")]
packing = re.sub(r'AdrenoDrawBug\(@"([^"]+)"', r'fail_field("\1"', packing)
macros = stream[stream.index("#define AF("):stream.index("#define AFS(")]
macros += "\n".join(stream[stream.index("#define AFS("):].splitlines()[:2])
state = (DRAW / "SharedPassState.m").read_text()
emit = state[state.index("static void emit_gmem_cache_cntl_sysmem("):
             state.index("// M.emit_lrz_inv")]

HARNESS = r"""
#include <inttypes.h>
#include <stdint.h>
#include <stdio.h>
#include <stdlib.h>

static _Noreturn void fail_field(const char *fmt, const char *field,
                                 uint64_t value, unsigned limit) {
    fprintf(stderr, fmt, field, (unsigned long long)value, limit);
    fputc('\n', stderr);
    exit(2);
}

typedef struct { uint32_t ccu; } AdrenoRegs;
typedef AdrenoRegs AdrenoCS;
static void regs_reset(AdrenoRegs *r) { r->ccu = 0; }
static void cs_crb(AdrenoCS *cs, const AdrenoRegs *r) { *cs = *r; }
static void write_reg(AdrenoRegs *r, uint32_t reg, uint32_t value) {
    if (reg == A8XX_REG_RB_CCU_CACHE_CNTL) r->ccu = value;
}
#define REG32(r, reg, i, v) write_reg(r, A8XX_REG_##reg + (i), (v))
"""

MAIN = r"""
int main(void) {
    AdrenoCS cs;
    emit_gmem_cache_cntl_sysmem(&cs);
#if REPRODUCE_OLD
    (void)AFS(RB_CCU_CACHE_CNTL, COLOR_OFFSET, 0x240000);
#endif
    printf("RB_CCU_CACHE_CNTL=%#" PRIx32 "\n", cs.ccu);
    return cs.ccu != EXPECTED;
}
"""

with TemporaryDirectory() as temp:
    for name, family, expected, reproduce_old in (
        ("A7xx", 7, 0x203e0404, False),
        ("A7xx old field", 7, 0x203e0404, True),
        ("A8xx", 8, 0xd0c01240, False),
    ):
        source = Path(temp) / "ccu-packing.c"
        exe = Path(temp) / "ccu-packing.exe"
        config = f'#include "AdrenoA{family}xxRegs.h"\n'
        config += f"#define ADRENO_TARGET_A7XX {int(family == 7)}\n"
        config += f"#define REPRODUCE_OLD {int(reproduce_old)}\n"
        config += f"#define EXPECTED {expected:#x}u\n"
        source.write_text("\n".join((config, HARNESS, packing, macros, emit, MAIN)))
        subprocess.run([CC, "-std=c11", "-Wall", "-Wextra", "-Werror",
                        "-I", str(GPU / "include"), str(source), "-o", str(exe)],
                       check=True)
        result = subprocess.run([str(exe)], capture_output=True, text=True)
        if reproduce_old:
            assert result.returncode == 2 and (
                "COLOR_OFFSET: 0x240000 does not fit in 9 bits" in result.stderr
            ), result
        else:
            assert result.returncode == 0, result
        print(f"{name}: {(result.stdout or result.stderr).strip()}")
