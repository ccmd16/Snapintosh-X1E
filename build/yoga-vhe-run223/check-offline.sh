#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail

root=$(cd -- "$(dirname -- "$0")/../.." && pwd -P)
cd -- "$root"
suite=223
fixture_options=()
cdc_options=(-DQ1N1_YOGA_CDC=1)
case ${1:-} in
    --run224|--run225|--run226)
        suite=${1#--run}
        fixture_options=("$1")
        shift
        ;;
esac
if [[ $suite == 226 ]]; then cdc_options+=(-DSNAPBOOT_YOGA_USB_ROLE_TRACE=1); fi
trial=build/yoga-vhe-run$suite
scratch=$(mktemp -d "$trial/regression.XXXXXXXX")
trap 'rm -f -- "$scratch/yoga-cdc" "$scratch/a16-cdc"; rmdir -- "$scratch"' EXIT

fixture=q1n1/tools/test-a16-qcom-dwc3.c
driver=q1n1/platform/uefi/qcom-dwc3.c
gcc -static -O2 -Wall -Wextra -Werror "${cdc_options[@]}" "$fixture" "$driver" \
    q1n1/platform/uefi/yoga-usb-console.c -o "$scratch/yoga-cdc"
qemu-aarch64 "$scratch/yoga-cdc"
gcc -static -O2 -Wall -Wextra -Werror "$fixture" "$driver" -o "$scratch/a16-cdc"
qemu-aarch64 "$scratch/a16-cdc"

python3 build/yoga-vhe-run222/test-console-helpers.py "$@"
bash -n build/yoga-vhe-run222/guest-stage.sh
python3 build/yoga-vhe-run223/test-probe-observer.py "${fixture_options[@]}" "$@"
printf 'PASS run%s offline regression\n' "$suite"
