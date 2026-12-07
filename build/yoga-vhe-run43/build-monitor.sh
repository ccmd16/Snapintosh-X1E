#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Reproduce the run42 monitor with profiling off, then build the run43 pair.
# Hash linker stdout during emission; never reopen a boot image for verification.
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

out = Path(os.environ['SNAP_YOGA_RUN_DIR'])
root = out.parent.parent
manifest_path = out / 'manifest.json'
monitor_path = out / 'xnuboot.bin'
loader_path = out / 'snapboot-boot-yoga.efi'
for path in (manifest_path, monitor_path, loader_path):
    if os.path.lexists(path):
        raise SystemExit(f'choose a fresh build directory: {path.name} exists')

manifest = json.loads((out.parent / 'yoga-vhe-run42/manifest.json').read_text(encoding='utf-8'))


def emit(command, target=None):
    digest = hashlib.sha256()
    size = 0
    with (target.open('xb') if target is not None else nullcontext()) as output:
        with subprocess.Popen(command, stdout=subprocess.PIPE) as process:
            while chunk := process.stdout.read(65536):
                if output is not None:
                    output.write(chunk)
                size += len(chunk)
                digest.update(chunk)
            if process.wait():
                raise subprocess.CalledProcessError(process.returncode, command)
    if not size:
        raise ValueError('linker emitted no output')
    return size, digest.hexdigest()


def monitor(scratch, timing, target=None):
    flags = [*run.FLAGS, '-DSNAP_NO_FIXED_FB_MARKERS=1', '-DSNAP_YOGA_TRACE=1',
             '-DSNAP_YOGA_VHE_HOLD=1', '-DSNAP_YOGA_PC_SAMPLES=1', '-DSNAP_YOGA_MAP_PROFILE=1']
    if timing:
        flags.append('-DSNAP_YOGA_MAP_TIMING=1')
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


with TemporaryDirectory(prefix='snapboot-run43-') as temp:
    scratch = Path(temp)
    expected = manifest['monitor_bytes'], manifest['monitor_sha256']
    baseline = monitor(scratch, timing=False)
    if baseline != expected:
        raise SystemExit(f'run42 timing-off baseline mismatch: got {baseline}, expected {expected}')
    print(f'PASS run42 timing-off baseline: {baseline[0]} bytes, SHA-256 {baseline[1]}', flush=True)

    size, digest = monitor(scratch, timing=True, target=monitor_path)
    manifest['monitor_bytes'] = size
    manifest['monitor_sha256'] = digest
    with manifest_path.open('x', encoding='utf-8') as output:
        json.dump(manifest, output, indent=2)
        output.write('\n')
    print(f'PASS run43 monitor: {size} bytes, SHA-256 {digest}', flush=True)

    loader = runpy.run_path(str(root / 'q1n1/tools/build-snapboot-check.py'))
    loader['write_pins'](manifest, scratch / 'snapboot-pins.h')
    defines = ['SNAPBOOT_YOGA_BOOT_TRIAL=1', 'SNAPBOOT_YOGA_QUIET_TRACE=1',
               'SNAPBOOT_YOGA_PROGRESS_DIAG=1', 'SNAPBOOT_YOGA_NO_PROGRESS=1',
               'SNAPBOOT_YOGA_BATCH_TRACE=1', 'SNAPBOOT_YOGA_PMU_RTC=1',
               f'SNAPBOOT_YOGA_RTC_BUILD_EPOCH_US=UINT64_C({manifest["pmu_rtc_fallback_utc_epoch_us"]})',
               f'SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS={manifest["yoga_monitor_watchdog_seconds"]}']
    objects = []
    for name in ('snapboot-boot', 'sha256', 'fbcon'):
        obj = scratch / f'{name}.obj'
        subprocess.run(['clang', '--target=aarch64-pc-windows-msvc', '-O2', '-ffreestanding',
                        '-fno-builtin', '-fno-stack-protector', '-fshort-wchar', '-mgeneral-regs-only',
                        '-Wall', '-Wextra', '-Werror', '-I', str(scratch),
                        *[f'-D{define}' for define in defines], '-c', str(loader['UEFI'] / f'{name}.c'),
                        '-o', str(obj)], check=True)
        objects.append(str(obj))
    size, digest = emit(['lld-link', '/subsystem:efi_application', '/entry:efi_main',
                         '/nodefaultlib', '/machine:arm64', '/dynamicbase', '/out:-', *objects],
                        loader_path)
    print(f'PASS run43 loader: {size} bytes, SHA-256 {digest}', flush=True)
PY
