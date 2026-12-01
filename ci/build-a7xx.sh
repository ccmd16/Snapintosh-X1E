#!/bin/bash
# SPDX-License-Identifier: MIT
set -euo pipefail

cd "$(dirname "$0")/.."
root=$PWD
out=$1
artifact=$2
plugin="$root/Snapintosh/gpu/adreno-kext/plugin"
runtime_dir="$out/runtime"
runtime="$runtime_dir/libAdrenoCompiler.dylib"

[[ $(uname -m) == arm64 ]]
sdk=$(xcrun --sdk macosx --show-sdk-version)
[[ ${sdk%%.*} -ge 27 ]]
mkdir -p "$runtime_dir" "$artifact"
python3 build/yoga-vhe-run198/check-ccu-packing.py
python3 build/yoga-vhe-run203/check-rasterizer.py --cc clang

tar -xzf "$root/runtime/compiler-runtime.tar.gz" -C "$runtime_dir" libAdrenoCompiler.dylib
(cd "$runtime_dir" && shasum -a 256 -c "$root/runtime/sha256.txt")
codesign --verify --strict "$runtime"
runtime_info=$(codesign -dvvv "$runtime" 2>&1)
runtime_cdhash=$(printf '%s\n' "$runtime_info" | awk -F= '$1 == "CDHash" { print $2 }')
[[ "$runtime_cdhash" == d1237ab64032690d7bb7241d2532c36f0327fc50 ]]

if ! xcrun --sdk macosx metal -c "$plugin/AdrenoMetal/AdrenoEmptyFragment.metal" -o "$out/probe.air"; then
    xcodebuild -downloadComponent metalToolchain
    xcrun --sdk macosx metal -c "$plugin/AdrenoMetal/AdrenoEmptyFragment.metal" -o "$out/probe.air"
fi

ADRENO_TARGET_A7XX=1 ADRENO_LENIENT=1 ADRENO_PIPELINE=1 \
    ADRENO_COMPILER_RUNTIME="$runtime_dir" OUT="$out" \
    sh "$plugin/build.sh"

bundle="$out/AdrenoMetal.bundle"
binary="$bundle/Contents/MacOS/AdrenoMetal"
embedded_runtime="$bundle/Contents/Frameworks/libAdrenoCompiler.dylib"
codesign --verify --deep --strict "$bundle"
cmp "$runtime" "$embedded_runtime"
for executable in "$binary" "$embedded_runtime"; do
    xcrun lipo -verify_arch arm64e "$executable"
done
{
    codesign -dvvv "$bundle" 2>&1
    codesign -dvvv "$embedded_runtime" 2>&1
} >"$out/codesign.txt"
plugin_cdhash=$(awk -F= '$1 == "CDHash" { print $2; exit }' "$out/codesign.txt")
[[ "$plugin_cdhash" =~ ^[0-9a-f]{40}$ && "$plugin_cdhash" != 042679cdf0cb84f15bce15b776f2b2d3c611247b ]]
printf 'AdrenoMetal CDHash=%s\nCompiler runtime CDHash=%s\n' "$plugin_cdhash" "$runtime_cdhash" | tee "$out/CDHashes.txt"

archive=AdrenoMetal-a7xx-zclamp-fix.tar.gz
tar -czf "$artifact/$archive" -C "$out" AdrenoMetal.bundle CDHashes.txt codesign.txt
(
    cd "$artifact"
    shasum -a 256 "$archive" | tee SHA256SUMS.txt
)
