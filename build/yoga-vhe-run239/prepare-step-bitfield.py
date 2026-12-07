#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Install the opt-in bitfield decoder and exercise it with the native fixture."""
from pathlib import Path

out = Path(__file__).resolve().parent
root = out.parents[1] / "Snapintosh"
header = root / "compat/step-alu.h"


def replace(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f"Expected one step ALU anchor: {before!r}")
    return text.replace(before, after, 1)


bitfield = """#if defined(SNAP_YOGA_STEP_BITFIELD) && SNAP_YOGA_STEP_BITFIELD
    } else if ((w & 0x1f800000) == 0x13000000) { /* SBFM/UBFM */
        unsigned op = (w >> 29) & 3;
        unsigned rotate = (w >> 16) & 63, end = (w >> 10) & 63;
        if ((op != 0 && op != 2) || ((w >> 22) & 1) != (w >> 31) ||
            rotate >= width || end >= width)
            return 0;

        uint64_t source = step_alu_reg(x, rn);
        unsigned input_shift = rotate <= end ? rotate : 0;
        unsigned output_shift = rotate <= end ? 0 : width - rotate;
        unsigned length = end - input_shift + 1;
        uint64_t field = UINT64_MAX >> (64 - length);
        value = ((source >> input_shift) & field) << output_shift;
        unsigned high = output_shift + length;
        if (op == 0 && high < width && ((source >> end) & 1))
            value |= UINT64_MAX << high;
#endif
"""
source = header.read_text()
anchor = "    } else if ((w & 0x3fe00800) == 0x1a800000) { /* CSEL/CSINC/CSINV/CSNEG */"
if bitfield not in source:
    updated = replace(source, anchor, bitfield + anchor)
    header.write_text(updated)

fixture = root / "tools/test-step-alu.py"
source = fixture.read_text()
source = replace(source, "rn = (word >> 5) & 31 if family in ('imm', 'logical', 'shift', 'select')",
                 "rn = (word >> 5) & 31 if family in ('imm', 'logical', 'shift', 'select', 'bitfield')")
source = replace(source, "if family in ('imm', 'logical', 'shift', 'select'):",
                 "if family in ('imm', 'logical', 'shift', 'select', 'bitfield'):")
anchor = "for page in (0, 1):\n"
cases = """for sf in (0, 1):
    width = 64 if sf else 32
    for op in (0, 2):
        base = (sf << 31) | (op << 29) | 0x13000000 | (sf << 22)
        for rotate in range(width):
            for end in range(width):
                add(base | (rotate << 16) | (end << 10) | (1 << 5), 'bitfield')
        for rotate, end in ((0, 0), (0, width-1), (1, 0), (width-1, 0), (width-1, width-1)):
            for rd, rn in ((17, 17), (29, 31), (31, 30)):
                add(base | (rotate << 16) | (end << 10) | (rn << 5) | rd, 'bitfield')
"""
source = replace(source, anchor, cases + anchor)
source = replace(source, '#include "step-alu.h"',
                 '#define SNAP_YOGA_STEP_BITFIELD 1\n#include "step-alu.h"')
source = replace(source, "0x1a802000 | (1u<<21)};",
                 "0x1a802000 | (1u<<21),\n"
                 "        0x93000000,0x13400000,0x13200000,0x13008000,0x33000000,0x73000000};")
exec(compile(source, str(fixture), "exec"), {"__file__": str(fixture), "__name__": "__main__"})
