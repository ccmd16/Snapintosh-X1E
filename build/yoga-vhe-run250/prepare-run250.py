#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build a stop-evidence trial from the verified run249 Yoga package."""

import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory


REPORT = r'''#if SNAP_YOGA_SERVICE_STOP_DIAG
static void yoga_stop_field(struct context *c, const char *name, uint64_t value)
{
    static const char hex[] = "0123456789abcdef";
    for (; *name; ++name)
        console_put(c, (uint8_t)*name);
    for (int shift = 60; shift >= 0; shift -= 4)
        console_put(c, (uint8_t)hex[(value >> shift) & 15]);
}

static void yoga_service_stop_report(struct context *c)
{
    /* The low word is the initiating vCPU plus one, regardless of which CPU
     * returns the report. Peers are retired before their frames can be read. */
    const uint64_t stop = guest_service_stopped(&c->services);
    const uint32_t encoded_cpu = (uint32_t)stop;
    const struct vcpu *source = NULL;
    if (encoded_cpu && encoded_cpu <= GUEST_CPU_COUNT)
        source = &c->vcpus[encoded_cpu - 1];
    const uint64_t captured = source ? source->async_captured : 0;

    console_put(c, '\n');
    yoga_stop_field(c, "YOGA_SERVICE_STOP stop=", stop);
    yoga_stop_field(c, " frame=", captured);
    yoga_stop_field(c, " pc=", captured ? source->async_regs.pc : 0);
    yoga_stop_field(c, " esr=", captured ? source->async_regs.esr : 0);
    yoga_stop_field(c, " far=", captured ? source->async_regs.far : 0);
    yoga_stop_field(c, " budget_stop=", source ? c->service_budget_stops[encoded_cpu - 1] : 0);
    yoga_stop_field(c, " source_deadline=", source ? source->watchdog_deadline : 0);
#if SNAP_YOGA_CDC_LEASE_SECONDS
    yoga_stop_field(c, " lease_deadline=", __atomic_load_n(&c->cdc_lease_deadline, __ATOMIC_ACQUIRE));
#endif
    yoga_stop_field(c, " report_ticks=", service_profile_clock());
    yoga_stop_field(c, " user_view_failed=", c->user_view_failed);
    yoga_stop_field(c, " kernel_view_failed=", c->kernel_view_failed);
    yoga_stop_field(c, " root_install_failures=", c->root_install_failures);
    yoga_stop_field(c, " last_event=", c->last.kind);
    console_put(c, '\n');
}
#endif
'''


def replace_once(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f"Unexpected anchor {before!r}")
    return text.replace(before, after, 1)


def publish(path, text):
    if path.exists() and path.read_text() != text:
        raise ValueError(f"Different content already exists at {path}")
    path.parent.mkdir(parents=True, exist_ok=True)
    path.write_text(text, encoding="utf-8", newline="\n")


def check_report(report):
    intro = r'''
#include <assert.h>
#include <stddef.h>
#include <stdint.h>
#include <string.h>
#define SNAP_YOGA_SERVICE_STOP_DIAG 1
#define SNAP_YOGA_CDC_LEASE_SECONDS 300
#define GUEST_CPU_COUNT 3
struct vcpu {
    uint64_t async_captured, watchdog_deadline;
    struct { uint64_t pc, esr, far; } async_regs;
};
struct context {
    struct vcpu vcpus[GUEST_CPU_COUNT];
    uint64_t service_budget_stops[GUEST_CPU_COUNT], services, cdc_lease_deadline;
    uint64_t user_view_failed, kernel_view_failed, root_install_failures;
    struct { uint64_t kind; } last;
    size_t length;
    char text[768];
};
static uint64_t guest_service_stopped(uint64_t *stop) { return *stop; }
static uint64_t service_profile_clock(void) { return 0xaa; }
static void console_put(struct context *c, uint8_t byte) {
    assert(c->length + 1 < sizeof(c->text));
    c->text[c->length++] = (char)byte;
    c->text[c->length] = 0;
}
'''
    tests = r'''
int main(void) {
    struct context run = {
        .services = UINT64_C(0x100000003),
        .vcpus = {
            {.async_captured = 1, .async_regs = {.pc = 0xdead}},
            {0},
            {.async_captured = 3, .watchdog_deadline = 0xcc,
             .async_regs = {.pc = 0xc0de, .esr = 0x96000005, .far = 0x8000}},
        },
        .service_budget_stops = {[2] = 1}, .cdc_lease_deadline = 0xbb,
        .root_install_failures = 1, .last = {.kind = 51},
    };
    yoga_service_stop_report(&run);
    assert(strstr(run.text, "stop=0000000100000003 frame=0000000000000003 pc=000000000000c0de"));
    assert(strstr(run.text, "esr=0000000096000005 far=0000000000008000 budget_stop=0000000000000001"));
    assert(strstr(run.text, "source_deadline=00000000000000cc lease_deadline=00000000000000bb"));
    assert(strstr(run.text, "root_install_failures=0000000000000001 last_event=0000000000000033"));
    assert(!strstr(run.text, "pc=000000000000dead"));
    run.length = 0;
    run.services = UINT64_C(0x100000004);
    yoga_service_stop_report(&run);
    assert(strstr(run.text, "frame=0000000000000000 pc=0000000000000000"));
    run.length = 0;
    run.services = UINT64_C(0x100000002);
    yoga_service_stop_report(&run);
    assert(strstr(run.text, "frame=0000000000000000 pc=0000000000000000"));
    assert(!strstr(run.text, "c0de"));
    return 0;
}
'''
    with TemporaryDirectory() as folder:
        source = Path(folder) / "stop-report.c"
        binary = source.with_suffix("")
        source.write_text(intro + report + tests)
        subprocess.run(["clang", "-std=c11", "-Wall", "-Wextra", "-Werror", source, "-o", binary], check=True)
        subprocess.run([binary], cwd=folder, check=True)
    print("PASS initiating vCPU report, invalid slot and absent frame", flush=True)


def read(path):
    return path.read_text(encoding="utf-8-sig")


def main():
    root = Path.cwd()
    if not (root / "YOGA-STATE.md").is_file():
        raise ValueError("Run from the Yoga Snapintosh-X1E checkout")
    build = root / "build"
    base = build / "yoga-vhe-run249"
    monitor_base = build / "yoga-vhe-run248"
    out = build / "yoga-vhe-run250"
    out.mkdir(exist_ok=True)
    baseline = json.loads(read(base / "manifest.json"))
    current_report = json.loads(read(base / "slot214-stop-details.json"))
    if baseline["verification_run"] != "run249" or current_report["seq"] != 185 or current_report["stop"] != "0x100000003":
        raise ValueError("Unexpected run249 evidence or manifest")

    original_report = read(root / "Snapintosh/probes/xnuboot/report.c")
    report = replace_once(original_report, "    guards_close(c);\n", "    guards_close(c);\n#if SNAP_YOGA_SERVICE_STOP_DIAG\n    yoga_service_stop_report(c);\n#endif\n")
    publish(out / "generated-monitor/yoga-service-stop.c", REPORT + "\n" + report)
    check_report(REPORT)

    generated = monitor_base / "generated-monitor"
    for name in ("stage2.c", "trap_dispatch.c"):
        publish(out / "generated-monitor" / name, read(generated / name))
    for name in ("native-call-j614sap.h", "native-writer-j614sap.h"):
        shutil.copyfile(generated / name, out / "generated-monitor" / name)
    main_source = replace_once(read(generated / "xnuboot.c"), '#include "xnuboot/report.c"', '#include "yoga-service-stop.c"')
    publish(out / "generated-monitor/xnuboot.c", main_source)

    monitor_recipe = replace_once(read(monitor_base / "build-monitor.py"),
        '    "-DSNAP_YOGA_CDC_LEASE_ACK=1",\n',
        '    "-DSNAP_YOGA_CDC_LEASE_ACK=1",\n    "-DSNAP_YOGA_SERVICE_STOP_DIAG=1",\n')
    monitor_recipe = replace_once(monitor_recipe, "PASS run248 monitor", "PASS run250 monitor")
    publish(out / "build-monitor.py", monitor_recipe)
    subprocess.run([sys.executable, out / "build-monitor.py"], check=True)

    recipe = read(base / "build-run249.py").replace("run249", "run250")
    recipe = replace_once(recipe, '.replace("240", "249")', '.replace("240", "250")')
    recipe = replace_once(recipe, '"snapdiag=249"', '"snapdiag=250"')
    recipe = replace_once(recipe, 'candidate["prior_install_snaplog_seq"] = 182', 'candidate["prior_install_snaplog_seq"] = 185')
    recipe = replace_once(recipe, 'candidate["boot_experiment"]["parent"] = "run248"',
        'candidate["boot_experiment"]["parent"] = "run249"\n'
        'candidate["boot_experiment"]["stop_evidence"] = "Full console: initiating vCPU, saved frame, page-table guards and watchdog deadline"')
    publish(out / "build-run250.py", recipe)
    subprocess.run([sys.executable, out / "build-run250.py"], check=True)

    candidate = json.loads(read(out / "manifest.json"))
    for key in ("guest_image_sha256", "guest_bytes", "guest_image_bytes", "auxkc_sha256", "trust_cache_sha256",
                "guest_time_budget_seconds", "usb_console", "full_console", "profile", "device_tree_bytes"):
        if candidate[key] != baseline[key]:
            raise ValueError(f"Candidate changes run249 input {key}")
    for key in ("gui_fix", "pmgr_fix", "input_and_sleep_fix", "startup_optimization", "cdc_keepalive_grace_seconds"):
        if candidate["boot_experiment"][key] != baseline["boot_experiment"][key]:
            raise ValueError(f"Candidate changes run249 boot experiment {key}")
    for key in ("monitor_sha256", "loader_sha256"):
        if candidate[key] == baseline[key]:
            raise ValueError(f"No new {key}")
    stage = out / "guest-stage.sh"
    if hashlib.sha256(stage.read_bytes()).hexdigest() != candidate["gui_probe"]["script_sha256"]:
        raise ValueError("Guest stage checksum differs from the manifest")
    subprocess.run(["bash", "-n", stage], check=True)
    for name in ("test-active-cdc-lease.py", "test-display-stage.py"):
        publish(out / name, read(base / name))
        subprocess.run([sys.executable, out / name], check=True)
    shutil.copyfile(Path(__file__), out / "prepare-run250.py")
    print("PASS run250 EFI, monitor, CDC lease and GUI observer against run249 pins", flush=True)


if __name__ == "__main__":
    main()
