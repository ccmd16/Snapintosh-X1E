#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail

cd -- "$(dirname -- "$0")/../.."
trial=build/yoga-vhe-run227
scratch=$(mktemp -d "$trial/regression.XXXXXXXX")
trap 'rm -f -- "$scratch/yoga-cdc" "$scratch/a16-cdc"; rmdir -- "$scratch"' EXIT
fixture=q1n1/tools/test-a16-qcom-dwc3.c
driver=q1n1/platform/uefi/qcom-dwc3.c

gcc -static -O2 -Wall -Wextra -Werror -DQ1N1_YOGA_CDC=1 \
    -DSNAPBOOT_YOGA_USB_ROLE_TRACE=1 -DSNAPBOOT_YOGA_USB_ROLE_RETRY_SECONDS=180 \
    "$fixture" "$driver" q1n1/platform/uefi/yoga-usb-console.c -o "$scratch/yoga-cdc"
qemu-aarch64 "$scratch/yoga-cdc"
gcc -static -O2 -Wall -Wextra -Werror "$fixture" "$driver" -o "$scratch/a16-cdc"
qemu-aarch64 "$scratch/a16-cdc"

python3 "$trial/test-rearm-writes.py"
python3 Snapintosh/tools/test-step-translation.py
python3 build/yoga-vhe-run222/test-console-helpers.py
bash -n "$trial/guest-stage.sh"
python3 "$trial/test-native-observer.py"
printf 'PASS run227 offline regression\n'
