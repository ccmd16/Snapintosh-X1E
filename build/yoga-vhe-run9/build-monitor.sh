#!/usr/bin/env bash
# Yoga monitor build with the diagnostic trace and the VHE hold path enabled.
set -euo pipefail
out=$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd -P)
src=$(cd -- "$out/../.." && pwd -P)
work=$(mktemp -d "${TMPDIR:-/tmp}/snapintosh-yogavherun1.XXXXXXXX")
mkdir -p "$work/Snapintosh" "$work/q1n1/platform"
tar -C "$src/Snapintosh" -cf - probes compat shadow gpu/adreno-kext/include | tar -C "$work/Snapintosh" -xf -
cp -a "$src/q1n1/platform/uefi" "$work/q1n1/platform/"
cp -a "$src/q1n1/tools" "$work/q1n1/"
cd "$work/Snapintosh"
PATH=/usr/lib/llvm-18/bin:$PATH PYTHONPATH=probes PYTHONDONTWRITEBYTECODE=1 python3 -c '
from pathlib import Path
import run
run.FLAGS.extend(["-DSNAP_NO_FIXED_FB_MARKERS=1", "-DSNAP_YOGA_TRACE=1", "-DSNAP_YOGA_VHE_HOLD=1"])
run.build("xnuboot", Path("build/yoga-vhe"))
'
cp -- build/yoga-vhe/xnuboot.bin build/yoga-vhe/xnuboot.elf "$out/"
sha256sum "$out/xnuboot.bin"
