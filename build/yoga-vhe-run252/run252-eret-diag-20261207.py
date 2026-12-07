#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build a stopping-vCPU report with the run250 execution path intact."""

from pathlib import Path
import hashlib
import json
import runpy
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory


ROOT = Path.cwd()
BASE = ROOT / "build/yoga-vhe-run250"
OUT = ROOT / "build/yoga-vhe-run252"

EXCEPTION_STATE = r'''
    if (captured == 2 && (source->async_regs.esr >> 26) == 0x1a) {
        const struct native_call_state *native = &c->native_calls[encoded_cpu - 1];
        const struct native_writer_debug *writer = &c->writer_debug[encoded_cpu - 1];
        console_put(c, '\n');
        yoga_stop_field(c, "YOGA_ERET_STATE saved_elr=", native->elr);
        yoga_stop_field(c, " saved_spsr=", native->spsr);
        yoga_stop_field(c, " native_restores=", native->restores);
        yoga_stop_field(c, " native_pc=", native->last_pc);
        yoga_stop_field(c, " writer_pc=", writer->last_pc);
        yoga_stop_field(c, " writer_traps=", writer->traps);
        yoga_stop_field(c, " writer_verified=", writer->install_verified);
        yoga_stop_field(c, " trap_pstate=", source->async_regs.spsr);
        yoga_stop_field(c, " kernel_returns=", source->kernel_returns);
        if (source->vncr_va) {
            /* Architectural ELR_EL1 and SPSR_EL1 aliases for NVx=111.
             * Only observe the already retired CPU's VNCR page. */
            yoga_stop_field(c, " vncr_elr=", *(const uint64_t *)(source->vncr_va + 0x230));
            yoga_stop_field(c, " vncr_spsr=", *(const uint64_t *)(source->vncr_va + 0x160));
        }
    }
'''


def read(path):
    return path.read_text(encoding="utf-8-sig")


def write(path, value):
    path.write_text(value, encoding="utf-8")


def replace_once(source, old, new):
    if source.count(old) != 1:
        raise ValueError(f"Expected one occurrence of {old!r}")
    return source.replace(old, new, 1)


def verify_stops():
    for slot, sequence in ((218, 187), (220, 189)):
        saved = json.loads(read(BASE / f"slot{slot}-summary.json"))
        if (saved["seq"], saved["last_kind"], saved["last_pc"], saved["last_a"], saved["last_b"]) != (
                sequence, 25, "0xfffffe000bc68030", "0x0", "0x0"):
            raise ValueError(f"Expected exception-return stop missing at sequence {sequence}")


def verify_execution_code(baseline, candidate):
    audit = runpy.run_path(str(OUT / "audit-yoga-run250-20261207.py"))
    with (TemporaryDirectory(prefix="yoga-run250-lto-", dir=OUT.parent) as old_dir,
          TemporaryDirectory(prefix="yoga-run252-lto-", dir=OUT.parent) as new_dir):
        old_flags, old = audit["compiled_monitor"](Path(old_dir), BASE, baseline)
        new_flags, new = audit["compiled_monitor"](Path(new_dir), OUT, candidate)
    if old_flags != new_flags:
        raise ValueError("Runtime flags differ")
    before = audit["functions"](old)
    after = audit["functions"](new)
    changed = {name for name in before.keys() | after.keys() if before.get(name) != after.get(name)}
    if changed != {"xnuboot_report"}:
        raise ValueError(f"Unexpected ELF LTO code differences: {sorted(changed)}")
    print(f"PASS {len(before) - 1} execution and support functions match after LTO", flush=True)


def main():
    verify_stops()
    original = json.loads(read(BASE / "manifest.json"))
    if original["verification_run"] != "run250":
        raise ValueError("Unexpected baseline")
    generated = OUT / "generated-monitor"
    generated.mkdir(parents=True, exist_ok=True)
    for name in ("xnuboot.c", "stage2.c", "trap_dispatch.c", "native-call-j614sap.h", "native-writer-j614sap.h"):
        shutil.copyfile(BASE / "generated-monitor" / name, generated / name)
    report = read(BASE / "generated-monitor/yoga-service-stop.c")
    anchor = '    yoga_stop_field(c, " last_event=", c->last.kind);\n'
    write(generated / "yoga-service-stop.c", replace_once(report, anchor, anchor + EXCEPTION_STATE))

    monitor = read(BASE / "build-monitor.py")
    if monitor.count('"-DSNAP_ERET_SNAPSHOT=1"') != 1:
        raise ValueError("Baseline return optimization is missing")
    write(OUT / "build-monitor.py", monitor.replace("run250", "run252"))
    subprocess.run([sys.executable, OUT / "build-monitor.py"], check=True)

    recipe = read(BASE / "build-run250.py").replace("run250", "run252")
    for old, new in (('.replace("240", "250")', '.replace("240", "252")'),
                     ('"snapdiag=250"', '"snapdiag=252"'),
                     ('["prior_install_snaplog_seq"] = 185', '["prior_install_snaplog_seq"] = 189'),
                     ('["parent"] = "run249"', '["parent"] = "run250"')):
        recipe = replace_once(recipe, old, new)
    write(OUT / "build-run252.py", recipe)
    subprocess.run([sys.executable, OUT / "build-run252.py"], check=True)
    candidate = json.loads(read(OUT / "manifest.json"))
    allowed_changes = {"verification_run", "prior_install_snaplog_seq", "boot_experiment", "display_probe",
                       "gui_probe", "monitor_sha256", "monitor_bytes", "loader_sha256", "loader_source"}
    for key in original.keys() | candidate.keys():
        if key not in allowed_changes and original.get(key) != candidate.get(key):
            raise ValueError(f"Candidate changes baseline input {key}")
    previous_experiment = dict(original["boot_experiment"])
    previous_experiment["parent"] = "run250"
    if candidate["boot_experiment"] != previous_experiment:
        raise ValueError("Runtime configuration differs")
    if (candidate["monitor_bytes"] + 4095) // 4096 != (original["monitor_bytes"] + 4095) // 4096:
        raise ValueError("Monitor EFI page allocation changed")
    stage = OUT / "guest-stage.sh"
    if read(BASE / stage.name).replace("250", "252") != read(stage):
        raise ValueError("Guest stage has changes beyond run labels")
    if hashlib.sha256(stage.read_bytes()).hexdigest() != candidate["gui_probe"]["script_sha256"]:
        raise ValueError("Guest stage hash differs from the manifest")
    subprocess.run(["bash", "-n", stage], check=True)
    for name in ("test-active-cdc-lease.py", "test-display-stage.py"):
        shutil.copyfile(BASE / name, OUT / name)
        subprocess.run([sys.executable, OUT / name], check=True)
    verify_execution_code(original, candidate)

    deploy = read(BASE / "deploy-run250.ps1").replace("250", "252").replace("249", "250")
    deploy = deploy.replace("-Raw | ConvertFrom-Json", "-Raw -Encoding UTF8 | ConvertFrom-Json")
    write(OUT / "deploy-run252.ps1", deploy)
    print("PASS run252 stop-only diagnostics, original runtime flags and page allocation", flush=True)


if __name__ == "__main__":
    main()
