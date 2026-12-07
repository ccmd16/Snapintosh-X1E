#!/usr/bin/env python3
"""Build a normal Yoga boot with the staged GUI probe and split loader timings."""
import ast
import hashlib
import json
import subprocess
from pathlib import Path
from runpy import run_path
from tempfile import TemporaryDirectory


out = Path(__file__).resolve().parent
build = out.parent
root = build.parent
uefi = root / "q1n1/platform/uefi"
llvm = Path("/usr/lib/llvm-18/bin")
manifest = json.loads((build / "yoga-vhe-run190/manifest.json").read_text(encoding="utf-8"))
staging = json.loads((build / "yoga-vhe-run191/manifest.json").read_text(encoding="utf-8"))
for key in ("guest_image_sha256", "guest_image_bytes", "monitor_sha256", "monitor_bytes",
            "auxkc_sha256", "container_uuid", "volume_group_uuid", "system_uuid"):
    if manifest[key] != staging[key]:
        raise ValueError(f"Run190 and run191 have different {key}")

build_tree = ast.parse((build / "yoga-vhe-run185/build-run185.py").read_text(encoding="utf-8"))
defs, = [ast.literal_eval(node.value) for node in ast.walk(build_tree)
         if isinstance(node, ast.Assign) and any(
             isinstance(target, ast.Name) and target.id == "defines" for target in node.targets)]
for option in ("SNAPBOOT_SKIP_GUEST_SHA=1", "SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=540"):
    if option not in defs:
        raise ValueError(f"Normal boot baseline lacks {option}")
defs += ["SNAPBOOT_YOGA_THERMAL_PROFILE=1", "SNAPBOOT_YOGA_RESUME_GUI_PROBE=1"]

write_pins = run_path(str(root / "q1n1/tools/build-snapboot-check.py"))["write_pins"]
efi = out / "snapboot-boot-yoga.efi"
with TemporaryDirectory(dir=out) as temp:
    scratch = Path(temp)
    write_pins(manifest, scratch / "snapboot-pins.h", allow_ramdisk=True)
    common = [llvm / "clang", "--target=aarch64-pc-windows-msvc", "-O2", "-ffreestanding",
              "-fno-builtin", "-fno-stack-protector", "-fshort-wchar", "-mgeneral-regs-only",
              "-Wall", "-Wextra", "-Werror", "-I", scratch]
    sources = [uefi / f"{name}.c" for name in ("snapboot-boot", "sha256", "fbcon", "xhci", "usb-msc-log")]
    objects = []
    for source in sources:
        obj = scratch / f"{source.stem}.obj"
        subprocess.run([*common, *(f"-D{option}" for option in defs), "-c", source, "-o", obj], check=True)
        objects.append(obj)
    subprocess.run([llvm / "lld-link", "/subsystem:efi_application", "/entry:efi_main", "/nodefaultlib",
                    "/machine:arm64", "/dynamicbase", "/timestamp:0", f"/out:{efi}", *objects], check=True)

    verified_defs = [f"-D{option}" for option in defs if option != "SNAPBOOT_SKIP_GUEST_SHA=1"]
    subprocess.run([*common, *verified_defs, "-fsyntax-only", sources[0]], check=True)

with efi.open("rb") as file:
    manifest["loader_sha256"] = hashlib.file_digest(file, "sha256").hexdigest()
manifest["loader_bytes"] = efi.stat().st_size
manifest["verification_run"] = "run192"
manifest["loader_source"] = "yoga-vhe-run192/snapboot-boot-yoga.efi"
manifest["gui_probe"] = {"boot_arg": "snapdiag=191", "staged_by_snaplog_seq": 117,
                         "watchdog_s": 540, "report": staging["gui_probe"]["report"]}
manifest["image_io_profile"] = {"snaplog_magic": "YOIMGIO1", "guest_sha_enabled": False}
(out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
print(f"PASS ARM64 EFI link and SHA-enabled compile check, {manifest['loader_bytes']} bytes")
print(f"SHA-256 {manifest['loader_sha256']}")
