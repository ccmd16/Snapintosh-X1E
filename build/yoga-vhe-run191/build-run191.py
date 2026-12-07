#!/usr/bin/env python3
"""Build the opt-in Yoga GUI observation loader."""

import ast
import hashlib
import json
from pathlib import Path
import plistlib
import runpy
import subprocess
import sys
from tempfile import TemporaryDirectory

original = Path(__file__).resolve().parent
if sys.argv[1:] not in ([], ["193"], ["194"], ["195"], ["196"], ["197"], ["198"]):
    raise SystemExit("usage: build-run191.py [193|194|195|196|197|198]")
run = int(sys.argv[1]) if len(sys.argv) == 2 else 191
build = original.parent
out = build / f"yoga-vhe-run{run}"
out.mkdir(exist_ok=True)
root = build.parent
uefi = root / "q1n1/platform/uefi"
llvm = Path("/usr/lib/llvm-18/bin")


def read_manifest(run):
    return json.loads((build / f"yoga-vhe-run{run}/manifest.json").read_text())


manifest = read_manifest(run - 1)
single_user = read_manifest(187)
for key in ("monitor_sha256", "monitor_bytes", "guest_image_sha256", "auxkc_sha256",
            "container_uuid", "volume_group_uuid", "ans_window_bytes", "ans_reservation_pa"):
    assert manifest[key] == single_user[key], f"Run{run} input diverges from run187 on {key}"
assert manifest["volume_group_uuid"] == "B216175B-3BD5-40B6-94CD-268A7E01556E"

window = runpy.run_path(str(root / "Snapintosh/probes/answindow.py"))
block = window["BLOCK"]
disk_blocks = manifest["ans_window_bytes"] // block
tail_lba = disk_blocks - window["EDGE_BLOCKS"]
tail_pa = int(manifest["ans_reservation_pa"], 16) + window["WINDOW_TAIL"]
layout = window["layout"](manifest["ans_window_bytes"], 1 << 20, 512 << 20, 513 << 20)
assert block == 4096 and window["EDGE_BLOCKS"] == 256
assert layout["container"][1] + 1 == tail_lba and disk_blocks == 28448768

worker = (original / "gui-observe.sh").read_text(encoding="ascii")

verified_installer = (build / "yoga-vhe-run189/yoga-adrenometal.sh").read_text(encoding="ascii")
volume_check, marker, _ = verified_installer.partition('case "$1" in')
assert marker and '\nverify_data_volume\n' in volume_check
volume_check = volume_check.removeprefix("#!/bin/bash\n")
volume_check += "require_writable_data"
stage_template = out / "guest-stage.in.sh"
if not stage_template.exists():
    stage_template = build / f"yoga-vhe-run{196 if run >= 196 else 193}/guest-stage.in.sh"
template = stage_template.read_text(encoding="ascii").replace("@RUN@", str(run))
if run >= 193:
    observer_path = build / "yoga-vhe-run195/gui-observe.in.sh" if run >= 196 else out / "gui-observe.in.sh"
    observer = observer_path.read_text(encoding="ascii").replace("@RUN@", str(run))
    if "@PROBE_COMMANDS@" in observer:
        commands = worker[worker.index("\nprobe() {"):worker.index("\nlast_pid=''")].strip()
        observer = observer.replace("@PROBE_COMMANDS@", commands)
    worker = observer
    assert '\nYOGA_GUI_OBSERVER\n' not in worker
    template = template.replace("@OBSERVER@", worker.rstrip("\n"))
else:
    plist = {
        "Label": "org.snapintosh.yoga.gui-probe.run191",
        "ProgramArguments": ["/bin/bash", "-c", worker],
        "RunAtLoad": True,
    }
    payload = plistlib.dumps(plist).decode("ascii")
    assert plistlib.loads(payload.encode("ascii")) == plist and '\nYOGA_GUI_PLIST\n' not in payload
    template = template.replace("@PLIST@", payload.rstrip("\n"))
subprocess.run(["bash", "-n", "-c", worker], check=True)
script = template.replace("@VERIFY_VOLUME@", volume_check)
script = script.rstrip("\n").encode("ascii")
script_path = out / "guest-stage.sh"
script_path.write_bytes(script)
subprocess.run(["bash", "-n", script_path], check=True)
blocks = (len(script) + block - 1) // block
assert 0 < blocks <= 16
script_sha = hashlib.sha256(script).hexdigest()
command = (
    f's=$(/bin/dd if=/dev/rdisk0 bs={block} skip={tail_lba} count={blocks} 2>/dev/null'
    r''' | /usr/bin/tr -d '\000'); h=$(printf %s "$s" | /usr/bin/shasum -a 256); '''
    f'''if [ "${{h%% *}}" = {script_sha} ]; then /bin/bash -c "$s" gui-stage check-volume && exit; '''
    r'''else printf 'YOGA_GUI_%s\n' BOOTSTRAP_FAIL; fi''' + "\r"
)
assert len(command) <= 512
subprocess.run(["bash", "-n", "-c", command.rstrip("\r")], check=True)

defines_source = ast.parse((build / "yoga-vhe-run185/build-run185.py").read_text())
defines, = [ast.literal_eval(node.value) for node in ast.walk(defines_source)
            if isinstance(node, ast.Assign) and any(
                isinstance(target, ast.Name) and target.id == "defines" for target in node.targets)]
watchdog = 540 if run >= 193 else 270
if watchdog != 540:
    defines.remove("SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=540")
    defines.append(f"SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS={watchdog}")
defines += [
    "SNAPBOOT_YOGA_THERMAL_PROFILE=1",
    "SNAPBOOT_YOGA_SINGLE_USER_PROBE=1",
    "SNAPBOOT_YOGA_METAL_INSTALL=1",
    f'SNAPBOOT_YOGA_SINGLE_USER_ARGS=" -s snapdiag={run}"',
    f"SNAPBOOT_YOGA_EARLY_STOP_WORD={single_user['single_user_probe']['early_stop_word']}",
]
if run >= 193:
    defines.append("SNAPBOOT_YOGA_BUFFERED_IMAGE=1")
pins = {
    "YOGA_METAL_SCRIPT_BYTES": len(script),
    "YOGA_METAL_CHUNKS": 0,
    "YOGA_METAL_CHUNK_BYTES": 0,
    "YOGA_METAL_DATA_BYTES": blocks * block,
    "YOGA_METAL_BOOTSTRAP": json.dumps(command),
    "YOGA_METAL_DISK_BLOCKS": disk_blocks,
    "YOGA_METAL_TAIL_LBA": tail_lba,
    "YOGA_METAL_TAIL_PA": f"0x{tail_pa:x}ULL",
    "YOGA_METAL_SUCCESS_TAG": '"YOGA_GUI_STAGED"',
    "YOGA_METAL_FAILURE_TAG": '"YOGA_GUI_STAGE_FAILED"',
    "YOGA_METAL_BOOTSTRAP_FAILURE_TAG": '"YOGA_GUI_BOOTSTRAP_FAIL"',
}

write_pins = runpy.run_path(str(root / "q1n1/tools/build-snapboot-check.py"))["write_pins"]
efi = out / "snapboot-boot-yoga.efi"
with TemporaryDirectory(dir=out) as temp:
    scratch = Path(temp)
    write_pins(manifest, scratch / "snapboot-pins.h", allow_ramdisk=True)
    (scratch / "yoga-metal-pins.h").write_text(
        "".join(f"#define {key} {value}\n" for key, value in pins.items()), encoding="ascii"
    )
    assembly = scratch / "gui-stage.S"
    assembly.write_text('.section .rdata,"dr"\n.balign 16\n.globl yoga_metal_script\n'
                        'yoga_metal_script:\n'
                        f'.incbin {json.dumps(str(script_path), ensure_ascii=False)}\n')
    common = [llvm / "clang", "--target=aarch64-pc-windows-msvc", "-O2", "-ffreestanding",
              "-fno-builtin", "-fno-stack-protector", "-fshort-wchar", "-mgeneral-regs-only",
              "-Wall", "-Wextra", "-Werror", "-I", scratch, *(f"-D{item}" for item in defines)]
    objects = []
    for source in [assembly, *(uefi / f"{name}.c" for name in
                               ("snapboot-boot", "sha256", "fbcon", "xhci", "usb-msc-log"))]:
        obj = scratch / f"{source.stem}.obj"
        subprocess.run([*common, "-c", source, "-o", obj], check=True)
        objects.append(obj)
    subprocess.run([llvm / "lld-link", "/subsystem:efi_application", "/entry:efi_main", "/nodefaultlib",
                    "/machine:arm64", "/dynamicbase", "/timestamp:0", f"/out:{efi}", *objects], check=True)

with efi.open("rb") as file:
    manifest["loader_sha256"] = hashlib.file_digest(file, "sha256").hexdigest()
manifest["loader_bytes"] = efi.stat().st_size
manifest["verification_run"] = f"run{run}"
manifest["loader_source"] = f"yoga-vhe-run{run}/snapboot-boot-yoga.efi"
manifest["gui_probe"] = {"script_sha256": script_sha, "virtual_tail_lba": tail_lba, "watchdog_s": watchdog,
                         "report": f"/Library/Logs/SnapintoshGUIProbe{run}.txt"}
if run >= 193:
    manifest["image_io_profile"]["buffer_capacity"] = 4 << 20
(out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
print(f"PASS shell syntax and ARM64 EFI link, {manifest['loader_bytes']} bytes")
print(f"SHA-256 {manifest['loader_sha256']}")
