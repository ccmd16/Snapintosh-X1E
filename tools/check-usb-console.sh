#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/.." && pwd -P)
cd -- "$root"
case $(uname -m) in
    x86_64) arm_cc=aarch64-linux-gnu-gcc ;;
    aarch64) arm_cc=cc ;;
    *) printf 'Expected x86_64 or aarch64 Linux.\n' >&2; exit 2 ;;
esac
for tool in "$arm_cc" cc qemu-aarch64 python3; do
    if ! command -v "$tool" >/dev/null; then
        printf 'Missing required tool: %s\n' "$tool" >&2
        exit 2
    fi
done

scratch=$(mktemp -d "$root/build/usb-console-check.XXXXXXXX")
trap 'rm -f -- "$scratch/yoga-cdc" "$scratch/a16-cdc"; rmdir -- "$scratch"' EXIT
flags=(-static -O2 -Wall -Wextra -Werror)
fixture=q1n1/tools/test-a16-qcom-dwc3.c
driver=q1n1/platform/uefi/qcom-dwc3.c
"$arm_cc" "${flags[@]}" -DQ1N1_YOGA_CDC=1 "$fixture" "$driver" \
    q1n1/platform/uefi/yoga-usb-console.c -o "$scratch/yoga-cdc"
qemu-aarch64 "$scratch/yoga-cdc"
"$arm_cc" "${flags[@]}" "$fixture" "$driver" -o "$scratch/a16-cdc"
qemu-aarch64 "$scratch/a16-cdc"
python3 build/yoga-vhe-run222/test-console-helpers.py bash
bash -n build/yoga-vhe-run222/guest-stage.sh
