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
mkdir -p "$runtime_dir" "$artifact" "$out/noprefetch"

python3 build/yoga-vhe-run198/check-ccu-packing.py
python3 build/yoga-vhe-run203/check-rasterizer.py --cc clang

curl -fsSL \
    -H "Authorization: Bearer $GH_TOKEN" \
    -H "Accept: application/vnd.github+json" \
    "https://api.github.com/repos/$GITHUB_REPOSITORY/actions/artifacts/16025114093/zip" \
    -o "$out/noprefetch.zip"
unzip -q "$out/noprefetch.zip" -d "$out/noprefetch"
tar -xzf "$out/noprefetch/AdrenoMetal-a7xx-noprefetch.tar.gz" \
    -C "$runtime_dir" --strip-components=3 \
    AdrenoMetal.bundle/Contents/Frameworks/libAdrenoCompiler.dylib

codesign --verify --strict "$runtime"
runtime_cdhash=$(codesign -dvvv "$runtime" 2>&1 | awk -F= '$1 == "CDHash" { print $2 }')
[[ "$runtime_cdhash" == adf6a57befe8905381d88e458687309a48ad3404 ]]

if ! xcrun --sdk macosx metal -c "$plugin/AdrenoMetal/AdrenoEmptyFragment.metal" -o "$out/probe.air"; then
    xcodebuild -downloadComponent MetalToolchain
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
} > "$out/codesign.txt"
plugin_cdhash=$(awk -F= '$1 == "CDHash" { print $2; exit }' "$out/codesign.txt")
compiler_cdhash=$(codesign -dvvv "$embedded_runtime" 2>&1 | awk -F= '$1 == "CDHash" { print $2 }')
[[ "$plugin_cdhash" =~ ^[0-9a-f]{40}$ && "$plugin_cdhash" != 766be195b5c9e40fb71a55535219e9ac4607677a ]]
[[ "$compiler_cdhash" == adf6a57befe8905381d88e458687309a48ad3404 ]]
printf 'AdrenoMetal CDHash=%s\nCompiler runtime CDHash=%s\n' "$plugin_cdhash" "$compiler_cdhash" | tee "$out/CDHashes.txt"

archive=AdrenoMetal-a7xx-run251.tar.gz
COPYFILE_DISABLE=1 tar -czf "$artifact/$archive" -C "$out" AdrenoMetal.bundle CDHashes.txt codesign.txt
(
    cd "$artifact"
    shasum -a 256 "$archive" | tee SHA256SUMS.txt
)
python3 - "$artifact/$archive" "$plugin_cdhash" "$compiler_cdhash" <<'PY'
import hashlib, json, os, sys
from pathlib import Path
archive, plugin, compiler = sys.argv[1:]
archive = Path(archive)
record = dict(
    run_id=int(os.environ['GITHUB_RUN_ID']),
    commit_sha=os.environ['GITHUB_SHA'],
    archive_name=archive.name,
    archive_bytes=archive.stat().st_size,
    archive_sha256=hashlib.sha256(archive.read_bytes()).hexdigest(),
    plugin_cdhash=plugin,
    compiler_cdhash=compiler,
    architecture='arm64e',
    chip_id='0x43050c01',
    hardware='NOT RUN',
)
(archive.parent / 'actions-artifact.json').write_text(json.dumps(record, indent=2) + '\n')
print(json.dumps(record, indent=2))
PY
