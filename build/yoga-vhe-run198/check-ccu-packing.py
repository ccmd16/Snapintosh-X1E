"""Check X1-85 CCU/restore words and the existing A8xx layout against generated registers."""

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
restore = state[state.index("static uint64_t sp_update_all("):
                state.index("// M.emit_restore")]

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

typedef struct {
    uint32_t ccu;
    unsigned writes, attr_writes, type4;
} AdrenoRegs;
typedef AdrenoRegs AdrenoCS;
static void regs_reset(AdrenoRegs *r) { *r = (AdrenoRegs){0}; }
#if ADRENO_TARGET_A7XX
static void cs_pkt4(AdrenoCS *cs, const AdrenoRegs *r) { *cs = *r; cs->type4 = 1; }
#else
static void cs_crb(AdrenoCS *cs, const AdrenoRegs *r) { *cs = *r; }
#endif
static void write_reg(AdrenoRegs *r, uint32_t reg, uint32_t value) {
    r->writes++;
    if (reg == A8XX_REG_RB_CCU_CACHE_CNTL) r->ccu = value;
    if (reg == A8XX_REG_VPC_ATTR_BUF_GMEM_BASE || reg == A8XX_REG_VPC_ATTR_BUF_GMEM_SIZE ||
        reg == A8XX_REG_PC_ATTR_BUF_GMEM_SIZE) r->attr_writes++;
}
#define REG32(r, reg, i, v) write_reg(r, A8XX_REG_##reg + (i), (v))
#define E(value) A8XX_E_##value
"""

MAIN = r"""
int main(void) {
    AdrenoCS cs;
    emit_gmem_cache_cntl_sysmem(&cs);
#if REPRODUCE_OLD
    (void)AFS(RB_CCU_CACHE_CNTL, COLOR_OFFSET, 0x240000);
#endif
    const uint64_t update = sp_restore_update();
    printf("RB_CCU_CACHE_CNTL=%#" PRIx32 " SP_UPDATE_CNTL=%#" PRIx64 " VPC_ATTR_WRITES=%u\n",
           cs.ccu, update, cs.attr_writes);
    if (sp_update_all() != 0x3f) return 1;
#if ADRENO_TARGET_A7XX
    /* Decode the previous word as X1-85 hardware does. Half-size depth is 128 KiB per CCU.
     * Both old starting positions and the old overlap come from the previous packed word. */
    const uint32_t old = 0x203e0404;
    const uint32_t old_depth = old & A8XX_REG_RB_CCU_CACHE_CNTL__DEPTH_OFFSET__MASK;
    const uint32_t old_color = ((old & A8XX_REG_RB_CCU_CACHE_CNTL__COLOR_OFFSET__MASK) >> 11) |
                               ((old & A8XX_REG_RB_CCU_CACHE_CNTL__COLOR_OFFSET_HI__MASK) << 19);
    if (old_depth != 0x1e0000 || old_color != 0x240000 ||
        old_depth + 6 * 128 * 1024 - old_color < 6 * 32 * 1024) return 1;
    return cs.ccu != EXPECTED || !cs.type4 || cs.writes != 1 || cs.attr_writes || update != 0x1fffeff;
#else
    return cs.ccu != EXPECTED || cs.type4 || cs.writes != 10 || cs.attr_writes != 3 || update != 0x3f;
#endif
}
"""

with TemporaryDirectory() as temp:
    for name, family, expected, reproduce_old in (
        ("X1-85", 7, 0xc0000000, False),
        ("X1-85 old field", 7, 0xc0000000, True),
        ("A8xx", 8, 0xd0c01240, False),
    ):
        source = Path(temp) / "ccu-packing.c"
        exe = Path(temp) / "ccu-packing.exe"
        config = f'#include "AdrenoA{family}xxRegs.h"\n'
        config += f"#define ADRENO_TARGET_A7XX {int(family == 7)}\n"
        config += f"#define REPRODUCE_OLD {int(reproduce_old)}\n"
        config += f"#define EXPECTED {expected:#x}u\n"
        source.write_text("\n".join((config, HARNESS, packing, macros, emit, restore, MAIN)))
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
