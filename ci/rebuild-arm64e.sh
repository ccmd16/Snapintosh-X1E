#!/usr/bin/env bash
set -euo pipefail

repo=$(cd "$(dirname "$0")/.." && pwd)
work=$(mktemp -d "$RUNNER_TEMP/yoga-run215.XXXXXX")
artifact=$1
export HOMEBREW_NO_AUTO_UPDATE=1
[[ $(uname -m) == arm64 ]]
sdk=$(xcrun --sdk macosx --show-sdk-version)
[[ ${sdk%%.*} -ge 27 ]]
mkdir -p "$artifact"

revision=656b183d59fd4e5f7df25063bb7b812b5eb450c2
compiler_revision=55865cc84c1523d48fa469fff693c2164bf9c1b9
mesa_revision=bbeb2dca9feed6ac88d71234a9dc5ae8aeed4275
git init -q "$work/Snapintosh"
cd "$work/Snapintosh"
git fetch --depth 1 https://github.com/adamikoo/Snapintosh.git "$revision"
git checkout --detach FETCH_HEAD
git submodule update --init --depth 1 gpu/air2ir3
[[ $(git -C gpu/air2ir3 rev-parse HEAD) == "$compiler_revision" ]]
git apply --check "$repo/ci/runtime-a7xx.patch"
git apply "$repo/ci/runtime-a7xx.patch"
git -C gpu/air2ir3 apply --check "$repo/ci/compiler-run215.patch"
git -C gpu/air2ir3 apply "$repo/ci/compiler-run215.patch"

plugin="$repo/Snapintosh/gpu/adreno-kext/plugin"
git -C "$repo" diff --exit-code 2314d5bb1df16dd8373b3b7a3ad5daeb402ab7d5 HEAD -- Snapintosh/ build/
python3 "$repo/build/yoga-vhe-run198/check-ccu-packing.py"
python3 "$repo/build/yoga-vhe-run203/check-rasterizer.py" --cc clang
if ! xcrun --sdk macosx metal -c "$plugin/AdrenoMetal/AdrenoEmptyFragment.metal" -o "$work/empty.air"; then
    xcodebuild -downloadComponent MetalToolchain
    xcrun --sdk macosx metal -c "$plugin/AdrenoMetal/AdrenoEmptyFragment.metal" -o "$work/empty.air"
fi
xcrun --sdk macosx metal -c "$repo/ci/gep-probe.metal" -o "$work/gep.air"
{
    printf '%s\t%s\t%s\n' "$work/empty.air" adreno_empty_fragment fs
    printf '%s\t%s\t%s\n' "$work/gep.air" read_relative kernel
    printf '%s\t%s\t%s\n' "$work/gep.air" read_wide_byte kernel
} > "$work/jobs.txt"

for package in cmake ninja pkgconf; do
    command -v "$package" >/dev/null || brew install "$package"
done
python3 -m venv --copies "$work/venv"
source "$work/venv/bin/activate"
python3 -m pip install meson mako pyyaml packaging
python3 -c 'from pathlib import Path; import sys, subprocess; subprocess.run([Path(sys.executable).resolve(), "-c", "import mako, packaging"], check=True)'

mesa=gpu/air2ir3/third_party/mesa
git init -q "$mesa"
git -C "$mesa" fetch --depth 1 https://gitlab.freedesktop.org/mesa/mesa.git "$mesa_revision"
git -C "$mesa" checkout --detach FETCH_HEAD
for patch in gpu/air2ir3/patches/0*.patch; do
    git -C "$mesa" apply "$PWD/$patch"
done
cp gpu/air2ir3/patches/ir3_parse_stub.c gpu/air2ir3/patches/ir3_parser.h "$mesa/src/freedreno/ir3/"
python3 - <<'PY'
from pathlib import Path
p = Path("tools/build-adreno-arm64e-mesa.py")
text = p.read_text()
anchor = "    'src/freedreno/registers/adreno/a6xx_enums.xml.h',"
assert text.count(anchor) == 1
p.write_text(text.replace(anchor, anchor + "\n    'src/freedreno/registers/adreno/a6xx_descriptors.xml.h',"))
PY

jobs=$(sysctl -n hw.logicalcpu)
(( jobs <= 16 )) || jobs=16
echo "Building Mesa arm64e"
python3 tools/build-adreno-arm64e-mesa.py --jobs "$jobs" --output "$work/mesa" ||
    { tail -n 80 "$work/mesa/"*.log; exit 1; }
echo "Building pinned LLVM 22.1.8 arm64e"
python3 tools/build-adreno-arm64e-llvm.py --jobs "$jobs" --output "$work/llvm" ||
    { tail -n 80 "$work/llvm/"*.log; exit 1; }
echo "Building AIR compiler runtime with the run215 GEP fix"
ADRENO_TARGET_A7XX=1 python3 tools/build-adreno-compiler-runtime.py \
    --compiler-root gpu/air2ir3 --source-build --llvm-build "$work/llvm/build.json" \
    --mesa-build "$work/mesa/build.json" --output "$work/compiler" ||
    { tail -n 80 "$work/compiler/"*.log; exit 1; }

mkdir -p "$work/compiler/api"
"$work/compiler/api-test-arm64e" list "$work/jobs.txt" --repeat 2 --threads 2 \
    --out "$work/compiler/api" | tee "$artifact/compiler-api.txt"
grep -Fx '# 3 jobs, 0 failures' "$artifact/compiler-api.txt"
python3 - "$work/compiler/api" <<'PY'
import json
from pathlib import Path
import sys
results = [json.loads((Path(sys.argv[1]) / f'{i}.json').read_text()) for i in range(3)]
assert all(int(row['chip_id'], 16) == 0x43050c01 for row in results)
for row in results[1:]:
    bindings = row['reflection']['bindings']
    assert any(b.get('kind') == 'device_buffer' and b.get('used') for b in bindings), bindings
PY

out="$work/plugin"
ADRENO_TARGET_A7XX=1 ADRENO_LENIENT=1 ADRENO_PIPELINE=1 \
    ADRENO_COMPILER_RUNTIME="$work/compiler/runtime" OUT="$out" \
    sh "$plugin/build.sh"
bundle="$out/AdrenoMetal.bundle"
embedded="$bundle/Contents/Frameworks/libAdrenoCompiler.dylib"
codesign --verify --deep --strict "$bundle"
codesign --verify --strict "$embedded"
cmp "$work/compiler/runtime/libAdrenoCompiler.dylib" "$embedded"
xcrun lipo -verify_arch arm64e "$bundle/Contents/MacOS/AdrenoMetal"
xcrun lipo -verify_arch arm64e "$embedded"
{
    codesign -dvvv "$bundle" 2>&1
    codesign -dvvv "$embedded" 2>&1
} > "$out/codesign.txt"
plugin_hash=$(codesign -dvvv "$bundle" 2>&1 | awk -F= '$1 == "CDHash" { print $2 }')
compiler_hash=$(codesign -dvvv "$embedded" 2>&1 | awk -F= '$1 == "CDHash" { print $2 }')
[[ "$plugin_hash" =~ ^[0-9a-f]{40}$ && "$plugin_hash" != b6a8ad052c83d1909c9de72cc55f9edc4ff611d3 ]]
[[ "$compiler_hash" =~ ^[0-9a-f]{40}$ && "$compiler_hash" != d1237ab64032690d7bb7241d2532c36f0327fc50 ]]
printf 'AdrenoMetal CDHash=%s\nCompiler runtime CDHash=%s\n' "$plugin_hash" "$compiler_hash" | tee "$out/CDHashes.txt"
archive="$artifact/AdrenoMetal-a7xx-global-gep.tar.gz"
COPYFILE_DISABLE=1 tar -czf "$archive" -C "$out" AdrenoMetal.bundle CDHashes.txt codesign.txt

python3 - "$archive" "$plugin_hash" "$compiler_hash" "$repo/ci/compiler-run215.patch" <<'PY'
import hashlib
import json
import os
from pathlib import Path
import sys
archive, plugin, compiler, patch = sys.argv[1:]
archive = Path(archive)
record = dict(
    run_id=int(os.environ['GITHUB_RUN_ID']), commit_sha=os.environ['GITHUB_SHA'],
    archive_name=archive.name, archive_bytes=archive.stat().st_size,
    archive_sha256=hashlib.sha256(archive.read_bytes()).hexdigest(),
    plugin_cdhash=plugin, compiler_cdhash=compiler,
    compiler_patch_sha256=hashlib.sha256(Path(patch).read_bytes()).hexdigest(),
    architecture='arm64e', chip_id='0x43050c01', compiler_api_jobs=3,
    hardware='NOT RUN')
(archive.parent / 'actions-artifact.json').write_text(json.dumps(record, indent=2) + '\n')
print(json.dumps(record, indent=2))
PY
