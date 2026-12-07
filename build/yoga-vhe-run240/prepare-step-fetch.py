#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build and test the run240 step-fetch guard reuse in a separate source overlay."""
import os
from pathlib import Path
import runpy
import subprocess
import sys
from tempfile import TemporaryDirectory

out = Path(__file__).resolve().parent
snap = out.parents[1] / "Snapintosh"
probes = snap / "probes"
parts = probes / "xnuboot"
generated = out / "generated-monitor"
generated.mkdir(exist_ok=True)


def replace(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f"Expected exactly one anchor: {before!r}")
    return text.replace(before, after, 1)


result_type = """struct step_fetch {
    uint64_t pa;
    struct guard *guard;
};"""
stage2 = (parts / "stage2.c").read_text()
begin = stage2.index("static uint64_t step_instruction_pa(")
end = stage2.index("/* Software step, driven from EL2:", begin)
fetch = stage2[begin:end]
fetch = replace(fetch, "static uint64_t step_instruction_pa(", "static struct step_fetch step_fetch_instruction(")
fetch = replace(fetch, "                    return 0;", "                    return (struct step_fetch){ 0 };")
fetch = replace(fetch, "            return pa;", "            return (struct step_fetch){ .pa = pa, .guard = g };")
fetch = replace(fetch, """    if (eligible && pa) {
        struct guard *g = guard_find(c, pa);
        if (g && g->mode == GUARD_EXEC &&
            *(volatile uint64_t *)g->slot == g->descriptor) {
            t->va_page = va & ~UINT64_C(0xfff);
            t->pa_page = pa & ~UINT64_C(0xfff);
            t->generation = c->shadow_tlb_syncs;
            t->guard = (uint64_t)(g - v->guards);
            t->valid = 1;
        }
    }
    return pa;""", """    struct guard *g = pa ? guard_find(c, pa) : 0;
    if (eligible && g && g->mode == GUARD_EXEC &&
        *(volatile uint64_t *)g->slot == g->descriptor) {
        t->va_page = va & ~UINT64_C(0xfff);
        t->pa_page = pa & ~UINT64_C(0xfff);
        t->generation = c->shadow_tlb_syncs;
        t->guard = (uint64_t)(g - v->guards);
        t->valid = 1;
    }
    return (struct step_fetch){ .pa = pa, .guard = g };""")
(generated / "stage2.c").write_text(stage2[:begin] + result_type + "\n\n" + fetch + stage2[end:])

trap = (parts / "trap_dispatch.c").read_text()
trap = replace(trap, """        uint64_t pa = step_instruction_pa(c, *elr, physical_spsr);
        struct guard *g = pa ? guard_find(c, pa) : 0;""", """        struct step_fetch fetch = step_fetch_instruction(c, *elr, physical_spsr);
        uint64_t pa = fetch.pa;
        struct guard *g = fetch.guard;""")
(generated / "trap_dispatch.c").write_text(trap)

main = (probes / "xnuboot.c").read_text()
for unit in ("stage2.c", "trap_dispatch.c"):
    main = replace(main, f'#include "xnuboot/{unit}"', f'#include "{unit}"')
(generated / "xnuboot.c").write_text(main)

fixture = runpy.run_path(str(snap / "tools/test-step-translation.py"))
guard_find = fixture["function"](stage2, "static struct guard *guard_find(")
guard_find = "static unsigned guard_lookups;\n" + guard_find.replace("{", "{\n    guard_lookups++;", 1)
adapter = r"""
static uint64_t step_instruction_pa(struct context *c, uint64_t va, uint64_t spsr)
{
    unsigned before = guard_lookups;
    uint64_t hits = c->step_translation[cpu].hits;
    struct step_fetch result = step_fetch_instruction(c, va, spsr);
    unsigned lookups = guard_lookups - before;
    unsigned expected = result.pa && c->step_translation[cpu].hits == hits;
    CHECK(lookups == expected);
    CHECK(result.guard == (result.pa ? guard_find(c, result.pa) : NULL));
    return result.pa;
}
"""
production = "\n".join((guard_find, result_type, fetch, adapter))
harness = replace(fixture["HARNESS"], "/* PRODUCTION */", production)
with TemporaryDirectory() as temp:
    c = Path(temp) / "test-step-fetch.c"
    exe = Path(temp) / "test-step-fetch"
    c.write_text(harness)
    flags = ["-O1", "-fsanitize=address,undefined"] if "--sanitize" in sys.argv else ["-O2"]
    subprocess.run([os.environ.get("CC", "cc"), "-std=c11", "-Wall", "-Wextra", "-Werror",
                    *flags, "-I" + str(snap / "compat"), c, snap / "compat/exception.c",
                    "-o", exe], check=True)
    subprocess.run([exe], check=True)
print("PASS guard identity with zero linear lookups on translation-cache hits")
