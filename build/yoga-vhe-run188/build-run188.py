#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build the once-per-boot A7xx installer for the run187 Yoga guest."""

import ast
import hashlib
import json
from pathlib import Path
import runpy
import subprocess
import sys
from tempfile import TemporaryDirectory

source_dir = Path(__file__).resolve().parent
root = source_dir.parents[1]
base = root / "build"
if len(sys.argv) > 2:
    raise SystemExit("Usage: build-run188.py [output-directory]")
out = Path(sys.argv[1]).resolve() if len(sys.argv) == 2 else source_dir
assert out.parent == base and out.name.startswith("yoga-vhe-run")
uefi = root / "q1n1/platform/uefi"
llvm = Path("/usr/lib/llvm-18/bin")
archive = base / "yoga-drivers-a7xx/AdrenoMetal-a7xx-with-compiler.tar.gz"

def digest(path):
    with path.open("rb") as file:
        return hashlib.file_digest(file, "sha256").hexdigest()

def literal_assignment(path, name):
    tree = ast.parse(path.read_text(encoding="utf-8-sig"))
    for node in ast.walk(tree):
        if isinstance(node, ast.Assign) and any(
            isinstance(target, ast.Name) and target.id == name for target in node.targets
        ):
            return ast.literal_eval(node.value)
    raise RuntimeError(f"Missing {name} in {path}")

archive_sha = "7d4fde380cea59b112deacf8d515130c77779c23b9e97d5144c232e80542e1f2"
assert digest(archive) == archive_sha
size = archive.stat().st_size
manifest = json.loads((base / "yoga-vhe-run187/manifest.json").read_text(encoding="utf-8"))
assert manifest["guest_image_sha256"] == "db94d8b80eecba174dbcef93d0d8fbcea15a51b677cb5913984cadedc3e752d3"
assert manifest["monitor_sha256"] == "cf171f4b97ce1232c67cbb21c2f214fbe95e7ae8c65739be1068ffbd0abbe621"
assert manifest["volume_group_uuid"] == "B216175B-3BD5-40B6-94CD-268A7E01556E"

window = runpy.run_path(str(root / "Snapintosh/probes/answindow.py"))
block = window["BLOCK"]
edge = window["EDGE_BLOCKS"]
disk_blocks = manifest["ans_window_bytes"] // block
tail_lba = disk_blocks - edge
tail_pa = int(manifest["ans_reservation_pa"], 16) + window["WINDOW_TAIL"]
control, data_start, chunk = 16, 17, 230
assert block == 4096 and edge == 256 and data_start + chunk <= edge - 5
layout = window["layout"](manifest["ans_window_bytes"], 1 << 20, 512 << 20, 513 << 20)
assert layout["container"][1] + 1 == tail_lba
assert disk_blocks == 28448768
chunks = (size + chunk * block - 1) // (chunk * block)
assert 1 <= chunks <= 99

installer_path = out / "yoga-adrenometal.sh"
if not installer_path.exists():
    installer_path = base / "adrenometal-volume-audit/yoga-adrenometal.sh"
installer = installer_path.read_text(encoding="utf-8")
assert archive_sha in installer
template = (out / "receive-a7xx.sh").read_text(encoding="utf-8")
settings = (f"archive_bytes={size}\nchunk_bytes={chunk * block}\n"
            f"control_lba={tail_lba + control}\ndata_lba={tail_lba + data_start}\n")
script = (settings + template.replace("@INSTALLER@", installer.rstrip("\n"))).rstrip("\n")
script_path = out / "guest-install.sh"
script_path.write_text(script, encoding="ascii")
subprocess.run(["bash", "-n", script_path], check=True)
script_bytes = script_path.stat().st_size
assert 0 < script_bytes <= control * block
script_blocks = (script_bytes + block - 1) // block
script_sha = digest(script_path)
command = (
    f'''s=$(/bin/dd if=/dev/rdisk0 bs={block} skip={tail_lba} count={script_blocks} 2>/dev/null'''
    r''' | /usr/bin/tr -d '\000'); h=$(printf %s "$s" | /usr/bin/shasum -a 256); '''
    f'''if [ "${{h%% *}}" = {script_sha} ]; then /bin/bash -c "$s" && exit; '''
    r'''else printf 'YOGA_A7XX_%s\n' BOOTSTRAP_FAIL; fi''' + "\r"
)
assert len(command) <= 512
subprocess.run(["bash", "-n", "-c", command.rstrip("\r")], check=True)
definitions = {
    "YOGA_METAL_SCRIPT_BYTES": script_bytes,
    "YOGA_METAL_ARCHIVE_BYTES": size,
    "YOGA_METAL_CHUNK_BYTES": chunk * block,
    "YOGA_METAL_CONTROL_BYTES": control * block,
    "YOGA_METAL_DATA_BYTES": data_start * block,
    "YOGA_METAL_CHUNKS": chunks,
    "YOGA_METAL_BOOTSTRAP": json.dumps(command),
    "YOGA_METAL_DISK_BLOCKS": disk_blocks,
    "YOGA_METAL_TAIL_LBA": tail_lba,
    "YOGA_METAL_TAIL_PA": f"0x{tail_pa:x}ULL",
}
(out / "yoga-metal-pins.h").write_text(
    "".join(f"#define {key} {value}\n" for key, value in definitions.items()), encoding="ascii"
)

def assembly(section):
    return (
        f"{section}\n.balign 16\n.globl yoga_metal_script\nyoga_metal_script:\n"
        f".incbin {json.dumps(str(script_path), ensure_ascii=False)}\n"
        f".balign 16\n.globl yoga_metal_archive\nyoga_metal_archive:\n"
        f".incbin {json.dumps(str(archive), ensure_ascii=False)}\n"
    )

defines = literal_assignment(base / "yoga-vhe-run185/build-run185.py", "defines")
defines.remove("SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=540")
defines += [
    "SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=180", "SNAPBOOT_YOGA_THERMAL_PROFILE=1",
    "SNAPBOOT_YOGA_SINGLE_USER_PROBE=1", "SNAPBOOT_YOGA_METAL_INSTALL=1",
    f"SNAPBOOT_YOGA_EARLY_STOP_WORD={manifest['single_user_probe']['early_stop_word']}",
]
write_pins = runpy.run_path(str(root / "q1n1/tools/build-snapboot-check.py"))["write_pins"]

with TemporaryDirectory(dir=out) as temp:
    scratch = Path(temp)
    # Round-trip every chunk through the same staging code used by the EFI.
    host = scratch / "payload-host.S"
    host.write_text(assembly(".section .rodata") + '.section .note.GNU-stack,"",%progbits\n')
    test = scratch / "test-stage"
    subprocess.run([
        llvm / "clang", "-O1", "-g", "-Wall", "-Wextra", "-Werror", "-fsanitize=address,undefined",
        "-I", out, "-I", uefi, source_dir / "test-metal-stage.c", host, "-o", test,
    ], check=True)
    recovered = scratch / "round-trip.tar.gz"
    subprocess.run([test, recovered], check=True)
    assert digest(recovered) == archive_sha
    print(f"PASS {chunks} chunks reconstruct the signed package SHA256 {archive_sha}", flush=True)

    write_pins(manifest, scratch / "snapboot-pins.h", allow_ramdisk=True)
    payload = scratch / "payload-efi.S"
    payload.write_text(assembly('.section .rdata,"dr"'))
    common = [
        llvm / "clang", "--target=aarch64-pc-windows-msvc", "-O2", "-ffreestanding", "-fno-builtin",
        "-fno-stack-protector", "-fshort-wchar", "-mgeneral-regs-only", "-Wall", "-Wextra", "-Werror",
        "-I", scratch, "-I", out, *(f"-D{item}" for item in defines),
    ]
    objects = []
    for source in [payload, *(uefi / f"{name}.c" for name in ("snapboot-boot", "sha256", "fbcon", "xhci", "usb-msc-log"))]:
        obj = scratch / f"{source.stem}.obj"
        subprocess.run([*common, "-c", source, "-o", obj], check=True)
        objects.append(obj)
    efi = out / "snapboot-boot-yoga.efi"
    subprocess.run([
        llvm / "lld-link", "/subsystem:efi_application", "/entry:efi_main", "/nodefaultlib",
        "/machine:arm64", "/dynamicbase", "/timestamp:0", f"/out:{efi}", *objects,
    ], check=True)

manifest["loader_bytes"] = efi.stat().st_size
manifest["loader_sha256"] = digest(efi)
manifest["a7xx_install"] = {"archive_sha256": archive_sha, "archive_bytes": size, "script_sha256": script_sha,
                            "chunks": chunks, "virtual_tail_lba": tail_lba}
(out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
print(f"{out.name.removeprefix('yoga-vhe-')} loader {efi.stat().st_size} bytes SHA256 {manifest['loader_sha256']}")
