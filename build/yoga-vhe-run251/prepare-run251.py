#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build the Yoga comparison with the verified return-site breakpoint armed."""

import hashlib
import json
from pathlib import Path
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory


def read(path):
    return path.read_text(encoding="utf-8-sig")


def record(path, text):
    path.write_text(text, encoding="utf-8")


def replace_once(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"Unexpected number of occurrences of {old!r}")
    return text.replace(old, new, 1)


def verify_return_path(project):
    fixtures = (
        ("native-writer-debug", "tools/test-native-writer-debug.c"),
        ("exception", "tools/test-exception.c", "compat/exception.c"),
    )
    with TemporaryDirectory() as folder:
        for name, *sources in fixtures:
            executable = Path(folder) / name
            subprocess.run([
                "clang", "-O1", "-g", "-std=c11", "-Wall", "-Wextra", "-Werror",
                "-fsanitize=address,undefined", "-fno-sanitize-recover=all", "-I", "compat",
                *sources, "-o", executable,
            ], cwd=project, check=True)
            subprocess.run([executable], cwd=folder, check=True)


def main():
    root = Path.cwd()
    prior = root / "build/yoga-vhe-run250"
    out = root / "build/yoga-vhe-run251"
    original = json.loads(read(prior / "manifest.json"))
    exit_report = json.loads(read(prior / "slot218-summary.json"))
    if (original["verification_run"] != "run250" or exit_report["seq"] != 187 or
            exit_report["last_kind"] != 25 or int(exit_report["last_a"], 16) or
            int(exit_report["last_b"], 16) or int(exit_report["capture_esr"], 16) != 0x6A000000):
        raise ValueError("Missing the verified run250 exception-return stop")
    out.mkdir(exist_ok=True)
    generated = out / "generated-monitor"
    generated.mkdir(exist_ok=True)
    for name in ("xnuboot.c", "stage2.c", "trap_dispatch.c", "native-call-j614sap.h", "native-writer-j614sap.h"):
        shutil.copyfile(prior / "generated-monitor" / name, generated / name)

    report = read(prior / "generated-monitor/yoga-service-stop.c")
    report = replace_once(report, '    yoga_stop_field(c, " last_event=", c->last.kind);\n',
        '    yoga_stop_field(c, " last_event=", c->last.kind);\n'
        '    if (captured == 2 && (source->async_regs.esr >> 26) == 0x1a) {\n'
        '        const struct native_call_state *native = &c->native_calls[encoded_cpu - 1];\n'
        '        const struct native_writer_debug *writer = &c->writer_debug[encoded_cpu - 1];\n'
        '        console_put(c, \'\\n\');\n'
        '        yoga_stop_field(c, "YOGA_ERET_STATE snapshot_elr=", native->elr);\n'
        '        yoga_stop_field(c, " snapshot_spsr=", native->spsr);\n'
        '        yoga_stop_field(c, " native_restores=", native->restores);\n'
        '        yoga_stop_field(c, " native_pc=", native->last_pc);\n'
        '        yoga_stop_field(c, " writer_pc=", writer->last_pc);\n'
        '        yoga_stop_field(c, " writer_traps=", writer->traps);\n'
        '        yoga_stop_field(c, " return_breakpoint=", writer->observed_control[NATIVE_WRITER_RETURN_SITE]);\n'
        '    }\n')
    record(generated / "yoga-service-stop.c", report)

    verify_return_path(root / "Snapintosh")
    monitor = read(prior / "build-monitor.py")
    if monitor.count('"-DSNAP_NATIVE_WRITER_BREAKPOINTS=1"') != 1:
        raise ValueError("Return-site breakpoint support is missing")
    monitor = replace_once(monitor, '"-DSNAP_ERET_SNAPSHOT=1"', '"-DSNAP_ERET_SNAPSHOT=0"')
    record(out / "build-monitor.py", monitor.replace("run250", "run251"))
    subprocess.run([sys.executable, out / "build-monitor.py"], check=True)

    recipe = read(prior / "build-run250.py").replace("run250", "run251")
    recipe = replace_once(recipe, '.replace("240", "250")', '.replace("240", "251")')
    recipe = replace_once(recipe, '"snapdiag=250"', '"snapdiag=251"')
    recipe = replace_once(recipe, 'candidate["prior_install_snaplog_seq"] = 185',
                          'candidate["prior_install_snaplog_seq"] = 187')
    recipe = replace_once(recipe, 'candidate["boot_experiment"]["parent"] = "run249"',
                          'candidate["boot_experiment"]["parent"] = "run250"')
    recipe = replace_once(recipe, "SNAP_ERET_SNAPSHOT=1", "SNAP_ERET_SNAPSHOT=0")
    record(out / "build-run251.py", recipe)
    subprocess.run([sys.executable, out / "build-run251.py"], check=True)

    candidate = json.loads(read(out / "manifest.json"))
    for key in ("guest_image_sha256", "guest_image_bytes", "guest_bytes", "auxkc_sha256", "trust_cache_sha256",
                "guest_time_budget_seconds", "usb_console", "full_console", "profile", "device_tree_bytes"):
        if candidate[key] != original[key]:
            raise ValueError(f"Candidate changes run250 input {key}")
    for key in ("monitor_sha256", "loader_sha256"):
        if candidate[key] == original[key]:
            raise ValueError(f"Candidate did not update {key}")
    for key in ("gui_fix", "pmgr_fix", "input_and_sleep_fix", "cdc_keepalive_grace_seconds"):
        if candidate["boot_experiment"][key] != original["boot_experiment"][key]:
            raise ValueError(f"Candidate changes run250 configuration {key}")
    stage = out / "guest-stage.sh"
    if hashlib.sha256(stage.read_bytes()).hexdigest() != candidate["gui_probe"]["script_sha256"]:
        raise ValueError("Guest stage checksum differs from the manifest")
    subprocess.run(["bash", "-n", stage], check=True)
    for name in ("test-active-cdc-lease.py", "test-display-stage.py"):
        shutil.copyfile(prior / name, out / name)
        subprocess.run([sys.executable, out / name], check=True)

    deploy = read(prior / "deploy-run250.ps1").replace("250", "251").replace("249", "250")
    deploy = deploy.replace("-Raw | ConvertFrom-Json", "-Raw -Encoding UTF8 | ConvertFrom-Json")
    record(out / "deploy-run251.ps1", deploy)
    shutil.copyfile(Path(__file__), out / "prepare-run251.py")
    print("PASS run251 pair and input pins, breakpoint enabled, CDC and GUI observer", flush=True)


if __name__ == "__main__":
    main()
