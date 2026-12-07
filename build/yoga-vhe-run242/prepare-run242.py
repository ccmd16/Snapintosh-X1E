#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Prepare the Yoga run242 build and exercise terminal report selection."""

from pathlib import Path
import subprocess
from tempfile import TemporaryDirectory


out = Path(__file__).resolve().parent
build = out.parent
root = build.parent
run240 = build / "yoga-vhe-run240"


def publish(path, content):
    if path.exists() and path.read_text(encoding="utf-8-sig") != content:
        raise ValueError(f"Different source already exists at {path}")
    path.write_text(content, encoding="utf-8")


report = (root / "Snapintosh/probes/xnuboot/report.c").read_text()
first = "    const struct vcpu *capture = v;\n"
last = "    out[OUT_ASYNC_REGS] = capture->async_captured;\n"
assert report.count(first) == 1 and report.count(last) == 1
selection = report[report.index(first):report.index(last)]
assert "const int device_stop" in selection

test = r"""
#include <assert.h>
#include <stdint.h>
#define GUEST_CPU_COUNT 3
#define EV_ANS 10
#define EV_DEVICE_FAILED 34
struct event { uint64_t kind, pc, a, b, c; };
struct guest_regs { uint64_t pc, far, esr, x[31]; };
struct vcpu { unsigned async_captured; struct guest_regs async_regs; };
struct context { struct event last; struct vcpu vcpus[GUEST_CPU_COUNT]; };
static int ans_sptm_stop_matches(const struct event *event, uint64_t pc, const uint64_t *x)
{
    return event->kind == EV_ANS && event->pc == pc && event->b == x[0];
}
static const struct vcpu *select_frame(const struct context *c, const struct vcpu *v)
{
@SELECTION@
    return capture;
}
int main(void)
{
    struct context c = {0};
    c.last = (struct event){.kind=EV_DEVICE_FAILED, .pc=0x1000, .b=0x2000, .c=0x45};
    c.vcpus[0] = (struct vcpu){.async_captured=1, .async_regs={.pc=0x1000, .far=0x2000, .esr=0x45}};
    c.vcpus[1] = (struct vcpu){.async_captured=3, .async_regs={.pc=0x1000, .far=0x2004, .esr=0x45}};
    c.vcpus[2] = (struct vcpu){.async_captured=3, .async_regs={.pc=0x1000, .far=0x2000, .esr=0x45}};
    assert(select_frame(&c, &c.vcpus[0]) == &c.vcpus[2]);
    c.vcpus[2].async_regs.esr = 0x47;
    assert(select_frame(&c, &c.vcpus[0]) == &c.vcpus[0]);
    c.vcpus[2].async_regs.esr = 0x45;
    c.last.kind = 6;
    assert(select_frame(&c, &c.vcpus[0]) == &c.vcpus[0]);
    c.last.kind = EV_ANS;
    c.vcpus[1].async_captured = 2;
    c.vcpus[1].async_regs.x[0] = 0x2000;
    assert(select_frame(&c, &c.vcpus[0]) == &c.vcpus[1]);
    return 0;
}
""".replace("@SELECTION@", selection)
with TemporaryDirectory() as scratch:
    source = Path(scratch) / "report-selection.c"
    executable = source.with_suffix("")
    source.write_text(test)
    subprocess.run(["clang", "-std=c11", "-Wall", "-Wextra", "-Werror", source, "-o", executable], check=True)
    subprocess.run([executable], check=True)
print("PASS terminal report selection: device trap, unrelated frame, watchdog and ANS", flush=True)

monitor_recipe = (run240 / "build-monitor.py").read_text(encoding="utf-8-sig")
publish(out / "build-monitor.py", monitor_recipe.replace("PASS run240 guard reuse monitor", "PASS run242 terminal report monitor"))
monitor_sources = out / "generated-monitor"
monitor_sources.mkdir(exist_ok=True)
for name in ("xnuboot.c", "stage2.c", "trap_dispatch.c"):
    baseline_source = run240 / "generated-monitor" / name
    publish(monitor_sources / name, baseline_source.read_text(encoding="utf-8-sig"))

efi_recipe = r'''
#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build run242 with kernel symbols and with IOKit timer tracing off."""

import json
from pathlib import Path
from unittest.mock import patch


out = Path(__file__).resolve().parent
baseline = json.loads((out.parent / "yoga-vhe-run241/manifest.json").read_text())
assert baseline["verification_run"] == "run241"
loader = out / "generated/snapboot-boot.c"
write_text = Path.write_text
anchor = "    const char *no_progress_status = set_boot_arg(boot_args, no_progress_flag, sizeof(no_progress_flag));"
symbols = """    static const char keep_symbols[] = "keepsyms=1";
    const char *symbol_status = set_boot_arg(boot_args, keep_symbols, sizeof(keep_symbols));
    if (!acpi_eq(symbol_status, "ADDED", sizeof("ADDED")) &&
        !acpi_eq(symbol_status, "PRESENT", sizeof("PRESENT"))) {
        say(st, L"YOGA KERNEL SYMBOL BOOT ARG HANDOFF INVALID\\r\\n");
        return EFI_COMPROMISED_DATA;
    }"""
staged = 0


def stage_kernel_symbols(path, source, *args, **kwargs):
    global staged
    if path == loader:
        if source.count(anchor) != 1:
            raise ValueError("Unexpected generated loader source")
        if symbols not in source:
            source = source.replace(anchor, anchor + "\n" + symbols, 1)
        if source.count(symbols) != 1 or "iotrace=0x20" in source:
            raise ValueError("Unexpected kernel diagnostics in generated loader")
        staged += 1
    return write_text(path, source, *args, **kwargs)


recipe = out.parent / "yoga-vhe-run240/build-run240.py"
code = recipe.read_text(encoding="utf-8-sig").replace("240", "242")
with patch.object(Path, "write_text", stage_kernel_symbols):
    exec(compile(code, str(recipe), "exec"), {"__file__": __file__, "__name__": "__main__"})
assert staged and loader.read_text().count(symbols) == 1
assert "snapdiag=242" in (out / "guest-stage.sh").read_text()

manifest_path = out / "manifest.json"
candidate = json.loads(manifest_path.read_text())
assert candidate["verification_run"] == "run242"
for key in ("guest_image_sha256", "guest_bytes", "auxkc_sha256", "trust_cache_sha256",
            "usb_console", "full_console", "watchdog_s"):
    assert candidate[key] == baseline[key], key
for key in ("monitor_sha256", "loader_sha256"):
    assert candidate[key] != baseline[key], key
candidate["prior_install_snaplog_seq"] = 175
candidate["boot_experiment"]["parent"] = "run241"
candidate["boot_experiment"]["display_diagnostics"] = ["keepsyms=1"]
candidate["boot_experiment"]["terminal_report"] = "Match device fault frame across stopped vCPUs"
manifest_path.write_text(json.dumps(candidate, indent=2) + "\n")
print("PASS run242 EFI with the same guest and CDC lease settings", flush=True)
'''.lstrip()
publish(out / "build-run242.py", efi_recipe)

for name in ("test-active-cdc-lease.py", "test-display-stage.py"):
    publish(out / name, (run240 / name).read_text(encoding="utf-8-sig"))
print("PASS run242 recipes staged from the validated run240 build path", flush=True)
