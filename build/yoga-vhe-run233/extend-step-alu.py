#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Extend guarded register-only instruction batching and its AArch64 oracle."""
from pathlib import Path

root = Path(__file__).resolve().parents[2] / "Snapintosh"
decoder = root / "compat/step-alu.h"
dispatch = root / "probes/xnuboot/trap_dispatch.c"
oracle = root / "tools/test-step-alu.py"

def replace(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f"Expected one source anchor: {before!r}")
    return text.replace(before, after)

def update_decoder(text):
    signature = "static inline int step_alu_one(uint32_t w, uint64_t pc, uint64_t *x)"
    condition = """/* AArch64 ConditionHolds uses the saved guest PSTATE, not the monitor NZCV. */
static inline int step_alu_condition(unsigned cond, uint64_t spsr)
{
    int n = (spsr >> 31) & 1, z = (spsr >> 30) & 1;
    int c = (spsr >> 29) & 1, v = (spsr >> 28) & 1;
    int result;
    switch (cond >> 1) {
    case 0: result = z; break;
    case 1: result = c; break;
    case 2: result = n; break;
    case 3: result = v; break;
    case 4: result = c && !z; break;
    case 5: result = n == v; break;
    case 6: result = n == v && !z; break;
    default: return 1; /* AL and NV both hold for conditional selects. */
    }
    return result ^ (cond & 1);
}

static inline int step_alu_one(uint32_t w, uint64_t pc, uint64_t *x,
                               uint64_t spsr)"""
    text = replace(text, signature, condition)
    boundary = """        mask = UINT64_MAX; /* both forms always write Xd */
    } else return 0;"""
    text = replace(text, boundary, """        mask = UINT64_MAX; /* both forms always write Xd */
    } else if ((w & 0x3fe00800) == 0x1a800000) { /* CSEL/CSINC/CSINV/CSNEG */
        if (step_alu_condition((w >> 12) & 15, spsr)) {
            value = step_alu_reg(x, rn);
        } else {
            value = step_alu_reg(x, rm);
            if (w & (1u << 30)) value = ~value;
            if (w & (1u << 10)) value++;
        }
    } else return 0;""")
    text = replace(text, "uint64_t *pc, uint64_t *x)\n", "uint64_t *pc, uint64_t *x, uint64_t spsr)\n")
    return replace(text, "step_alu_one(words[n], *pc, x)", "step_alu_one(words[n], *pc, x, spsr)")

def update_dispatch(text):
    return replace(text, "step_alu_batch((volatile uint32_t *)pa, elr, frame);",
                         "step_alu_batch((volatile uint32_t *)pa, elr, frame,\n"
                         "                                            physical_spsr);")

def update_oracle(text):
    text = text.replace("('imm', 'logical', 'shift')", "('imm', 'logical', 'shift', 'select')")
    text = text.replace("if family in ('logical', 'shift')", "if family in ('logical', 'shift', 'select')")
    text = replace(text, "for page in (0, 1):", """for sf in (0, 1):
    for op in (0, 1):
        for increment in (0, 1):
            for cond in range(16):
                for rd, rn, rm in ((0, 1, 2), (17, 17, 17), (30, 31, 29), (29, 30, 31), (31, 30, 29)):
                    word = ((sf << 31) | (op << 30) | 0x1a800000 | (rm << 16)
                            | (cond << 12) | (increment << 10) | (rn << 5) | rd)
                    add(word, 'select')
for page in (0, 1):""")
    text = replace(text, "step_alu_one(w,(uintptr_t)t->pc,x)", "step_alu_one(w,(uintptr_t)t->pc,x,(uint64_t)flags<<28)")
    text = replace(text, "0x0bc20020,0x0b028020,0x11000000 | (1u<<23)",
                         "0x0bc20020,0x0b028020,0x11000000 | (1u<<23),0x1a800800,0x3a800000,0x1a802000 | (1u<<21)")
    text = text.replace("step_alu_one(w,0xfffffe000c22a000ULL,x)", "step_alu_one(w,0xfffffe000c22a000ULL,x,0)")
    text = text.replace("step_alu_one(w,UINT64_MAX-2,x)", "step_alu_one(w,UINT64_MAX-2,x,0)")
    return text.replace("step_alu_batch(words,&pc,x)", "step_alu_batch(words,&pc,x,0)")

changes = {path: transform(path.read_text()) for path, transform in (
    (decoder, update_decoder), (dispatch, update_dispatch), (oracle, update_oracle),
)}
for path, contents in changes.items():
    path.write_text(contents)
    print(f"Updated {path.relative_to(root)}")
