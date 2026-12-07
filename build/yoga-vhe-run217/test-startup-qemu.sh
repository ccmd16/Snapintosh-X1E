#!/usr/bin/env bash
set -euo pipefail

out=$(cd -- "$(dirname -- "$0")" && pwd)
cd -- "$out/../.."
cc=/usr/lib/llvm-18/bin/clang
command -v qemu-aarch64
"$cc" -std=gnu11 -Wall -Wextra -Werror -O2 -DSNAP_YOGA_BOOT_TIMELINE=1 \
    -ISnapintosh/compat -ISnapintosh/probes/xnuboot \
    "$out/test-boot-timeline.c" -o "$out/qemu-boot-timeline"
"$cc" -std=gnu11 -Wall -Wextra -Werror -O2 -ISnapintosh/shadow \
    Snapintosh/tools/test-stage2.c Snapintosh/shadow/mmu.c Snapintosh/shadow/shadow.c \
    Snapintosh/shadow/stage2.c -o "$out/qemu-stage2"
"$cc" -std=gnu11 -Wall -Wextra -Werror -O2 -pthread -ISnapintosh/compat \
    Snapintosh/tools/test-service-lock.c Snapintosh/compat/service-lock.c \
    -o "$out/qemu-service-lock"
qemu-aarch64 "$out/qemu-boot-timeline" | tee "$out/qemu-boot-timeline.txt"
qemu-aarch64 "$out/qemu-stage2" |
    sed 's/(native, sanitizers on)/(QEMU ARM64, no sanitizers)/' |
    tee "$out/qemu-stage2.txt"
qemu-aarch64 "$out/qemu-service-lock" | tee "$out/qemu-service-lock.txt"
