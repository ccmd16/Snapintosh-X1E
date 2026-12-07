#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Reuse one guard lookup throughout a valid software-step exit."""
from pathlib import Path

root = Path(__file__).resolve().parents[2] / "Snapintosh"
stage2 = root / "probes/xnuboot/stage2.c"
dispatch = root / "probes/xnuboot/trap_dispatch.c"
test = root / "tools/test-guard-step.py"


def replace(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f"Expected one guard-step anchor: {before!r}")
    return text.replace(before, after)


s2 = replace(stage2.read_text(),
    """static void guard_step(struct context *c, uint64_t pa, uint64_t elr)
{
    struct guard *here = pa ? guard_find(c, pa) : 0;""",
    """static void guard_step(struct context *c, struct guard *here, uint64_t pa, uint64_t elr)
{""")
td = replace(dispatch.read_text(),
    """        uint64_t pa = step_instruction_pa(c, *elr, physical_spsr);
        if (SNAP_STEP_ALU""",
    """        uint64_t pa = step_instruction_pa(c, *elr, physical_spsr);
        struct guard *g = pa ? guard_find(c, pa) : 0;
        if (SNAP_STEP_ALU""")
td = replace(td, "            struct guard *g = guard_find(c, pa);\n", "")
td = replace(td, "        guard_step(c, pa, *elr);",
    """        /* The ALU batch stays inside its starting physical page. */
        guard_step(c, g, pa, *elr);""")

fixture = test.read_text()
fixture = replace(fixture, "#define PT_VALID 1UL", "#define PT_VALID 1UL\n#define EV_OTHER 1")
fixture = replace(fixture, "uint64_t guard_count, open_guards;",
                  "uint64_t guard_count, open_guards, slot;")
fixture = replace(fixture, "uint64_t slots[3], spsr, mdscr, pending, irq, flushes, rearm, disarm;",
    """uint64_t slots[3], spsr, mdscr, pending, irq, flushes, rearm, disarm, stops;
    uint64_t step_guard_pc[1], step_guard_same[1], step_guard_page[1];""")
fixture = replace(fixture, """static void guards_close(struct context *c)
{
    if (!c->v.open_guards) return;""",
    """static void guards_close(struct context *c)
{
    c->step_guard_pc[0] = c->step_guard_same[0] = c->step_guard_page[0] = 0;
    if (!c->v.open_guards) return;""")
fixture = fixture.replace("guard_step(&", "step(&")
fixture = replace(fixture, "/* PRODUCTION */\nstatic void init(",
    """static void record(struct context *c, unsigned event, uint64_t pc, uint64_t pa,
                   uint32_t instruction, uint64_t detail)
{
    CHECK(event == EV_OTHER && pc && pa && instruction && detail);
    c->stops++;
}
/* PRODUCTION */
static void step(struct context *c, uint64_t pa)
{
    struct guard *g = pa ? guard_find(c, pa) : 0;
    guard_step(c, g, pa, pa);
}
static void init(""")
fixture = replace(fixture, "for (unsigned n = 0; n < 1024; n++) {",
                  "for (unsigned n = 0; n < 128; n++) {")
fixture = replace(fixture, "step(&c, 0x1000 + 4 * (n % 1024));", "step(&c, 0x1000 + 4 * n);")
fixture = replace(fixture, '    printf("PASS: %u guard transition and interrupt-mask checks\\n", checks);',
    '''    /* Use a readable page for the diagnostic instruction on exhausted budgets. */
    static _Alignas(4096) uint32_t instructions[1024];
    for (unsigned mode = 0; mode < 2; mode++) {
        struct context c;
        init(&c, 0);
        uint64_t page = (uintptr_t)instructions;
        c.v.guards[0].pa = page;
        unsigned limit = mode == 0 ? 8 : 512;
        for (unsigned n = 0; n < limit; n++) {
            unsigned index = mode == 0 ? 0 : n;
            instructions[index] = 0xd503201f;
            step(&c, page + index * 4);
            CHECK(c.stops == (n + 1 == limit));
        }
        CHECK(!c.v.open_guards && !c.v.stepping.active && c.irq);
    }
    printf("PASS: %u guard transition, step budget and interrupt-mask checks\\n", checks);''')

for path, content in ((stage2, s2), (dispatch, td), (test, fixture)):
    path.write_text(content)
    print(f"Updated {path.relative_to(root)}")
