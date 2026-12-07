from pathlib import Path
from tempfile import TemporaryDirectory
import ast
import json
import runpy
import subprocess

root = Path(__file__).resolve().parents[2]
out = Path(__file__).resolve().parent
base = root / "build/yoga-vhe-run183"
uefi = root / "q1n1/platform/uefi"
llvm = Path("/usr/lib/llvm-18/bin")
script = ast.parse((base / "build-run183.py").read_text(encoding="utf-8"))
defines, = [ast.literal_eval(node.value) for node in ast.walk(script)
            if isinstance(node, ast.Assign) and any(
                isinstance(target, ast.Name) and target.id == "defines" for target in node.targets)]
manifest = json.loads((base / "manifest.json").read_text(encoding="utf-8"))
write_pins = runpy.run_path(str(root / "q1n1/tools/build-snapboot-check.py"))["write_pins"]
(out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")

for variant, options in [
    ("wide", []), ("sparse", ["SNAPBOOT_YOGA_SPARSE_IMAGE_SYNC=1"]),
    ("defer-build-check", ["SNAPBOOT_YOGA_SPARSE_IMAGE_SYNC=1", "SNAPBOOT_YOGA_DEFER_MINIMAL=1"]),
]:
    with TemporaryDirectory(dir=out) as name:
        scratch = Path(name)
        write_pins(manifest, scratch / "snapboot-pins.h", allow_ramdisk=True)
        common = [llvm / "clang", "--target=aarch64-pc-windows-msvc", "-O2", "-ffreestanding",
                  "-fno-builtin", "-fno-stack-protector", "-fshort-wchar", "-mgeneral-regs-only",
                  "-Wall", "-Wextra", "-Werror", "-I", scratch,
                  *[f"-D{option}" for option in defines + options]]
        objects = []
        for name in ("snapboot-boot", "sha256", "fbcon", "xhci", "usb-msc-log"):
            obj = scratch / (name + ".obj")
            subprocess.run([*common, "-c", uefi / (name + ".c"), "-o", obj], check=True)
            objects.append(obj)
        dest = out / f"snapboot-boot-yoga-{variant}.efi" if variant != "defer-build-check" else scratch / "check.efi"
        subprocess.run([llvm / "lld-link", "/subsystem:efi_application", "/entry:efi_main", "/nodefaultlib",
                        "/machine:arm64", "/dynamicbase", f"/out:{dest}", *objects], check=True)
        print(f"{variant}: {dest.stat().st_size} bytes", flush=True)
        if variant != "defer-build-check":
            subprocess.run(["sha256sum", dest], check=True)
