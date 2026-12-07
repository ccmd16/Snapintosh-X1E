#!/usr/bin/env bash
set -euo pipefail

fixture_dir=$(cd -- "$(dirname -- "$0")" && pwd)
project=$(cd -- "$fixture_dir/../.." && pwd)
compat="$project/Snapintosh/compat"
work=$(mktemp -d "$fixture_dir/wide-a7-reloc.XXXXXX")
trap 'rm -f -- "$work/relocate.inc" "$work/check"; rmdir -- "$work"' EXIT

# Isolate the production relocation helpers from packet-table initialization.
sed -n -e '/^static uint32_t rd32(/,/^static int fail(/{ /^static int fail(/!p; }' \
       -e '/^static int fail(/,/^}/p' \
       -e '/^static int placed(/,/^\/\* The relocation whose low half/{ /^\/\* The relocation whose low half/!p; }' \
       -e '/^static int target(/p' \
       -e '/^int adreno_ib_relocate(/,/^}/p' \
       "$compat/adreno-ib-command/stage_relocate.c" > "$work/relocate.inc"

"${CC:-aarch64-linux-gnu-gcc}" -std=gnu11 -O2 -static -Wall -Wextra -Werror \
    -Wno-unused-function -DADRENO_TARGET_A7XX=1 -DADRENO_VA_WIDE=1 \
    -I "$work" -I "$compat" -I "$project/Snapintosh/gpu/adreno-kext/include" \
    "$fixture_dir/check-wide-a7-reloc.c" -o "$work/check"
qemu-aarch64 --version | sed -n '1p'
qemu-aarch64 "$work/check"
