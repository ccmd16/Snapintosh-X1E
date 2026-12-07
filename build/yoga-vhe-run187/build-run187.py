#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build the opt-in Yoga single-user console check with run186's image and monitor pins."""

import ast
import hashlib
import json
from pathlib import Path
import re
import runpy
import subprocess
import sys
from tempfile import TemporaryDirectory

out = Path(__file__).resolve().parent
root = out.parents[1]
baseline = root / "build/yoga-vhe-run186"
uefi = root / "q1n1/platform/uefi"
llvm = Path("/usr/lib/llvm-18/bin")

def literal_assignment(path, name):
    tree = ast.parse(path.read_text(encoding="utf-8-sig"))
    for statement in ast.walk(tree):
        if isinstance(statement, ast.Assign) and any(
            isinstance(target, ast.Name) and target.id == name for target in statement.targets
        ):
            return ast.literal_eval(statement.value)
    raise RuntimeError(f"Missing {name} in {path}")

def without_single_user_probe(source):
    lines = []
    depth = 0
    for line in source.splitlines(keepends=True):
        if depth:
            if re.match(r"#if\b|#ifdef\b|#ifndef\b", line):
                depth += 1
            elif line.startswith("#endif"):
                depth -= 1
        elif line.rstrip() == "#if SNAPBOOT_YOGA_SINGLE_USER_PROBE":
            depth = 1
        else:
            lines.append(line)
    if depth:
        raise RuntimeError("Unclosed single-user build gate")
    return "".join(lines)

manifest = json.loads((baseline / "manifest.json").read_text(encoding="utf-8"))
assert manifest["profile"] == "j614sap-26A428-installed-27g-adreno-a7xx-i2c1-auxkc"
assert manifest["params_pa"] == "0x88000c000"
assert manifest["guest_image_sha256"] == "db94d8b80eecba174dbcef93d0d8fbcea15a51b677cb5913984cadedc3e752d3"
assert manifest["monitor_sha256"] == "cf171f4b97ce1232c67cbb21c2f214fbe95e7ae8c65739be1068ffbd0abbe621"

params_words = literal_assignment(root / "Snapintosh/probes/xnuboot.py", "PARAMS_WORDS")
layout = (root / "Snapintosh/probes/xnuboot/report_layout.c").read_text(encoding="utf-8")
early_stop = (root / "Snapintosh/compat/early-stop.h").read_text(encoding="utf-8")
layout_words, = re.findall(r"(?m)^#define PARAMS_WORDS (\d+)$", layout)
early_words, = re.findall(r"(?m)^#define EARLY_STOP_PARAMS_WORDS (\d+)$", early_stop)
assert int(layout_words) == params_words == 1154
assert re.search(r"struct early_stop_params early_stop;\s*#if SNAP_I2C_INPUT\b", layout)
assert int(early_words) == 6
early_offset = params_words - int(early_words)

defines = literal_assignment(root / "build/yoga-vhe-run185/build-run185.py", "defines")
defines += ["SNAPBOOT_YOGA_THERMAL_PROFILE=1"]
baseline_check = sys.argv[1:] == ["--baseline-check"]
if sys.argv[1:] and not baseline_check:
    raise SystemExit("Usage: build-run187.py [--baseline-check]")
if not baseline_check:
    defines.remove("SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=540")
    defines += ["SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=180", "SNAPBOOT_YOGA_SINGLE_USER_PROBE=1",
                f"SNAPBOOT_YOGA_EARLY_STOP_WORD={early_offset}"]
    manifest["guest_time_budget_seconds"] = 180
    manifest["single_user_probe"] = {"console_poll_ms": 100, "early_stop_word": early_offset}
write_pins = runpy.run_path(str(root / "q1n1/tools/build-snapboot-check.py"))["write_pins"]

with TemporaryDirectory(dir=out) as scratch_dir:
    scratch = Path(scratch_dir)
    write_pins(manifest, scratch / "snapboot-pins.h", allow_ramdisk=True)
    common = [
        llvm / "clang", "--target=aarch64-pc-windows-msvc", "-O2", "-ffreestanding", "-fno-builtin",
        "-fno-stack-protector", "-fshort-wchar", "-mgeneral-regs-only", "-Wall", "-Wextra", "-Werror",
        "-I", scratch, *(f"-D{item}" for item in defines),
    ]
    if baseline_check:
        loader_source = uefi / "snapboot-boot.c"
        reference = scratch / "unmodified-loader.c"
        reference.write_text(without_single_user_probe(loader_source.read_text(encoding="utf-8")),
                             encoding="utf-8")
        command = [*common, "-I", uefi, "-E", "-P"]
        if subprocess.check_output([*command, loader_source]) != subprocess.check_output([*command, reference]):
            raise SystemExit("Disabled build changes the preprocessed loader")
        print("PASS single-user code is absent from the disabled loader", flush=True)
    objects = []
    for name in ("snapboot-boot", "sha256", "fbcon", "xhci", "usb-msc-log"):
        obj = scratch / f"{name}.obj"
        subprocess.run([*common, "-c", uefi / f"{name}.c", "-o", obj], check=True)
        objects.append(obj)
    efi = out / ("baseline-check.efi" if baseline_check else "snapboot-boot-yoga.efi")
    # lld-link's default PE timestamp is the link time. Recover the run186
    # timestamp from its file metadata for the disabled-feature comparison.
    stamp = int((baseline / "snapboot-boot-yoga-thermal.efi").stat().st_mtime) if baseline_check else 0
    subprocess.run([
        llvm / "lld-link", "/subsystem:efi_application", "/entry:efi_main", "/nodefaultlib",
        "/machine:arm64", "/dynamicbase", f"/timestamp:{stamp}", f"/out:{efi}", *objects,
    ], check=True)

with efi.open("rb") as built:
    digest = hashlib.file_digest(built, "sha256").hexdigest()
if baseline_check:
    expected = "4e93935ab09f7a6a1aed06ac1acdc0841599fcc28f50182969fb54188497bcb1"
    if efi.stat().st_size != 285696:
        raise SystemExit(f"Disabled loader size differs from run186: {efi.stat().st_size}")
    print(f"PASS disabled loader size matches run186 ({efi.stat().st_size} bytes)")
    if digest == expected:
        print(f"PASS archived run186 SHA256 {digest}")
    else:
        print(f"Archived run186 SHA256 comparison differs: {digest}")
    raise SystemExit(0)
manifest["loader_bytes"] = efi.stat().st_size
manifest["loader_sha256"] = digest
(out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
print(f"run187 loader {efi.stat().st_size} bytes SHA256 {digest}")
