#!/usr/bin/env bash
# SPDX-License-Identifier: MIT
set -euo pipefail

cd -- "$(dirname -- "$0")/../.."
trial=build/yoga-vhe-run228
previous=build/yoga-vhe-run227
bash "$previous/check-offline.sh"
python3 "$trial/test-fw-preflight.py"
python3 build/yoga-vhe-run220/check-uefi-ram-window.py --manifest "$previous/manifest.json" \
    --host-profile "$previous/hardware-logs/slot153-host-profile.json"
bash -n "$trial/guest-stage.sh"
python3 "$trial/test-native-observer.py"
echo PASS run228 offline regression
