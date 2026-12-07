#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Check the production rearm path with mocked system registers."""

from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory

ROOT = Path(__file__).resolve().parents[2]
COMPAT = ROOT / "Snapintosh/compat"
STAGE2 = ROOT / "Snapintosh/probes/xnuboot/stage2.c"

harness = r'''
#include "exception.h"
#include <assert.h>
#include <stdint.h>
#include <stdio.h>

struct vcpu { struct exception_step stepping; uint64_t *out_ptr, open_guards; };
struct context { struct vcpu v; uint64_t mdscr, spsr; unsigned writes_m, writes_s, barrier, irq; };
static struct vcpu *vcpu_of(struct context *c) { return &c->v; }
static void xnuboot_yoga_trace(uint64_t *out, uint64_t marker) { *out = marker; }
static void guest_interrupt_sync(struct context *c) { assert(c->barrier == c->irq + 1); c->irq++; }

/* PRODUCTION */

static void compare_step(struct context *c, int on)
{
    struct exception_step expected = c->v.stepping;
    uint64_t m = c->mdscr, s = c->spsr;
    exception_step_set(&expected, on, &s, &m);
    unsigned writes_m = c->writes_m + (c->mdscr != m);
    unsigned writes_s = c->writes_s + (c->spsr != s);
    step_arm(c, on);
    assert(c->mdscr == m && c->spsr == s);
    assert(c->v.stepping.active == expected.active);
    assert(c->writes_m == writes_m && c->writes_s == writes_s);
    assert(c->barrier == c->irq);
}

int main(void)
{
    for (unsigned masked = 0; masked < 2; masked++) {
        uint64_t trace = 0;
        struct context c = {.v = {.out_ptr = &trace}, .mdscr = 0x8000,
                            .spsr = UINT64_C(0x600001c5) | (masked << 9)};
        const uint64_t orig = c.spsr;
        compare_step(&c, 1);
        c.spsr &= ~(UINT64_C(1) << 21); /* Hardware consumed SPSR.SS. */
        compare_step(&c, 1);
        assert(c.writes_m == 1 && c.writes_s == 2);
        compare_step(&c, 1);
        assert(c.writes_m == 1 && c.writes_s == 2);
        compare_step(&c, 0);
        assert(c.spsr == orig && trace == 0xe200);
        compare_step(&c, 0);
        assert(c.writes_m == 2 && c.writes_s == 3 && c.irq == 5);
    }
    puts("PASS conditional rearm writes, native SS consumption, saved D, ISB and IRQ/FIQ sync");
}
'''


def main():
    source = STAGE2.read_text()
    start = source.index("static void step_arm(")
    end = source.index("\n}\n", start) + 2
    function = source[start:end]
    substitutions = {
        '__asm__ volatile("mrs %0, mdscr_el1" : "=r"(mdscr));': "mdscr = c->mdscr;",
        '__asm__ volatile("mrs %0, spsr_el2" : "=r"(spsr));': "spsr = c->spsr;",
        '__asm__ volatile("msr mdscr_el1, %0" :: "r"(mdscr));': "(c->mdscr = mdscr, c->writes_m++);",
        '__asm__ volatile("msr spsr_el2, %0" :: "r"(spsr));': "(c->spsr = spsr, c->writes_s++);",
        '__asm__ volatile("isb");': "c->barrier++;",
    }
    for original, mocked in substitutions.items():
        assert original in function, original
        function = function.replace(original, mocked)
    assert "__asm__" not in function
    with TemporaryDirectory() as directory:
        work = Path(directory)
        src = work / "test-rearm.c"
        binary = work / "test-rearm"
        src.write_text(harness.replace("/* PRODUCTION */", function))
        subprocess.run(["gcc", "-static", "-O2", "-Wall", "-Wextra", "-Werror",
                        "-DSNAP_YOGA_STEP_REARM_WRITES=1", "-I", COMPAT,
                        src, COMPAT / "exception.c", "-o", binary], check=True)
        subprocess.run(["qemu-aarch64", binary], check=True)


if __name__ == "__main__":
    main()
