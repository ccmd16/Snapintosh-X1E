#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Build the 28-second Yoga control (run44) and exact reuse experiment (run45).
# Boot images are emitted and hashed on linker stdout, not reopened.
set -euo pipefail
export SNAP_YOGA_RUN_DIR
SNAP_YOGA_RUN_DIR=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
root=$(cd -- "$SNAP_YOGA_RUN_DIR/../.." && pwd -P)
export PYTHONPATH="$root/Snapintosh/probes" PYTHONDONTWRITEBYTECODE=1
export PATH=/usr/lib/llvm-18/bin:$PATH
python3 - <<'PY'
import hashlib
import json
import os
import runpy
import subprocess
from contextlib import nullcontext
from pathlib import Path
from tempfile import TemporaryDirectory

import run

control = Path(os.environ['SNAP_YOGA_RUN_DIR'])
experiment = control.with_name('yoga-vhe-run45')
root = control.parent.parent
baseline = json.loads((control.with_name('yoga-vhe-run43') / 'manifest.json').read_text())
if baseline['yoga_monitor_watchdog_seconds'] != 26:
    raise SystemExit('unexpected run43 trial window')
for path in (control / 'manifest.json', control / 'snapboot-boot-yoga.efi',
             experiment / 'manifest.json', experiment / 'snapboot-boot-yoga.efi',
             experiment / 'xnuboot.bin'):
    if os.path.lexists(path):
        raise SystemExit(f'refusing to overwrite {path}')


def emit(command, target=None, *, max_bytes=1 << 20):
    digest = hashlib.sha256()
    size = 0
    with (target.open('xb') if target is not None else nullcontext()) as output:
        with subprocess.Popen(command, stdout=subprocess.PIPE) as process:
            while chunk := process.stdout.read(65536):
                size += len(chunk)
                if size > max_bytes:
                    process.kill()
                    raise ValueError('linker output exceeds artifact limit')
                digest.update(chunk)
                if output is not None:
                    output.write(chunk)
            status = process.wait()
            if status:
                raise subprocess.CalledProcessError(status, command)
    if not size:
        raise ValueError('empty linker output')
    return size, digest.hexdigest()


def monitor(scratch, *, reuse=False, target=None):
    flags = [*run.FLAGS, '-DSNAP_NO_FIXED_FB_MARKERS=1', '-DSNAP_YOGA_TRACE=1',
             '-DSNAP_YOGA_VHE_HOLD=1', '-DSNAP_YOGA_PC_SAMPLES=1', '-DSNAP_YOGA_MAP_PROFILE=1',
             '-DSNAP_YOGA_MAP_TIMING=1']
    if reuse:
        flags.append('-DSNAP_KERNEL_VIEW_REUSE=1')
    objects = []
    for rel in run.MULTI['xnuboot'] + run.optional_sources('xnuboot', flags):
        src = run.ROOT / rel
        obj = scratch / f'{src.stem}-{src.suffix[1:]}.o'
        subprocess.run([str(run.LLVM / 'clang'), *flags, f'-I{run.ROOT / "shadow"}',
                        f'-I{root / "q1n1/platform/uefi"}', '-c', str(src), '-o', str(obj)],
                       check=True)
        objects.append(str(obj))
    return emit([run.LLD, '-T', str(run.ROOT / 'probes/probe.ld'), '--oformat=binary',
                 '-o', '-', *objects], target)


loader_builder = runpy.run_path(str(root / 'q1n1/tools/build-snapboot-check.py'))


def loader(scratch, output, manifest):
    with (output / 'manifest.json').open('x', encoding='utf-8') as f:
        json.dump(manifest, f, indent=2)
        f.write('\n')
    pins = scratch / 'snapboot-pins.h'
    loader_builder['write_pins'](manifest, pins)
    defs = ['SNAPBOOT_YOGA_BOOT_TRIAL=1', 'SNAPBOOT_YOGA_QUIET_TRACE=1',
            'SNAPBOOT_YOGA_PROGRESS_DIAG=1', 'SNAPBOOT_YOGA_NO_PROGRESS=1',
            'SNAPBOOT_YOGA_BATCH_TRACE=1', 'SNAPBOOT_YOGA_PMU_RTC=1',
            f'SNAPBOOT_YOGA_RTC_BUILD_EPOCH_US=UINT64_C({manifest["pmu_rtc_fallback_utc_epoch_us"]})',
            f'SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS={manifest["yoga_monitor_watchdog_seconds"]}']
    objects = []
    for name in ('snapboot-boot', 'sha256', 'fbcon'):
        obj = scratch / f'{name}.obj'
        subprocess.run(['clang', '--target=aarch64-pc-windows-msvc', '-O2', '-ffreestanding',
                        '-fno-builtin', '-fno-stack-protector', '-fshort-wchar', '-mgeneral-regs-only',
                        '-Wall', '-Wextra', '-Werror', '-I', str(scratch), *[f'-D{x}' for x in defs],
                        '-c', str(loader_builder['UEFI'] / f'{name}.c'), '-o', str(obj)], check=True)
        objects.append(str(obj))
    return emit(['lld-link', '/subsystem:efi_application', '/entry:efi_main', '/nodefaultlib',
                 '/machine:arm64', '/dynamicbase', '/out:-', *objects], output / 'snapboot-boot-yoga.efi')


with TemporaryDirectory(prefix='snapboot-yoga-ab-') as temp:
    scratch = Path(temp)
    known = baseline['monitor_bytes'], baseline['monitor_sha256']
    rebuilt = monitor(scratch)
    if rebuilt != known:
        raise SystemExit(f'control monitor differs from run43: {rebuilt} vs {known}')
    print(f'PASS control monitor = run43: {known[0]} bytes, SHA-256 {known[1]}', flush=True)
    a = dict(baseline, yoga_monitor_watchdog_seconds=28)
    a_size, a_sha = loader(scratch, control, a)
    print(f'PASS run44 A loader: {a_size} bytes, SHA-256 {a_sha}', flush=True)
    b_size, b_sha = monitor(scratch, reuse=True, target=experiment / 'xnuboot.bin')
    if (b_size, b_sha) == known:
        raise SystemExit('kernel view reuse did not change the monitor')
    print(f'PASS run45 B monitor: {b_size} bytes, SHA-256 {b_sha}', flush=True)
    b = dict(a, monitor_bytes=b_size, monitor_sha256=b_sha)
    b_efi_size, b_efi_sha = loader(scratch, experiment, b)
    print(f'PASS run45 B loader: {b_efi_size} bytes, SHA-256 {b_efi_sha}', flush=True)
PY
