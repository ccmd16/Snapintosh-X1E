#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
# Build the Yoga monitor and hash its flat output as the tool emits it.
set -euo pipefail
out=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
src=$(cd -- "$out/../.." && pwd -P)
scratch=$(mktemp -d "${TMPDIR:-/tmp}/snapintosh-yoga-build.XXXXXXXX")
trap 'rm -r -- "$scratch"' EXIT
export SNAPBOOT_MONITOR_BUILD_DIR="$scratch"
export PATH=/usr/lib/llvm-18/bin:$PATH
export PYTHONPATH="$src/Snapintosh/probes"
export PYTHONDONTWRITEBYTECODE=1
python3 - <<'PY'
import os
import subprocess
from pathlib import Path

import run

build = Path(os.environ['SNAPBOOT_MONITOR_BUILD_DIR'])
flags = [*run.FLAGS, '-DSNAP_NO_FIXED_FB_MARKERS=1', '-DSNAP_YOGA_TRACE=1',
         '-DSNAP_YOGA_VHE_HOLD=1', '-DSNAP_YOGA_PC_SAMPLES=1', '-DSNAP_YOGA_MAP_PROFILE=1']
objects = []
for rel in run.MULTI['xnuboot'] + run.optional_sources('xnuboot', flags):
    src = run.ROOT / rel
    obj = build / f'{src.stem}-{src.suffix[1:]}.o'
    subprocess.run([str(run.LLVM / 'clang'), *flags, f'-I{run.ROOT / "shadow"}',
                    f'-I{run.ROOT.parent / "q1n1/platform/uefi"}',
                    '-c', str(src), '-o', str(obj)], check=True)
    objects.append(str(obj))
subprocess.run([run.LLD, '-T', str(run.ROOT / 'probes/probe.ld'),
                '-o', str(build / 'xnuboot.elf'), *objects], check=True)
PY
digest=$(llvm-objcopy -O binary "$scratch/xnuboot.elf" - |
    tee "$out/xnuboot.bin" | sha256sum)
printf '%s\n' "${digest%% *}"
