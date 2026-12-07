#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build and test the run229 Yoga single-user CDC pair."""
import ast
from hashlib import file_digest
import json
from pathlib import Path
import runpy
import subprocess
from tempfile import TemporaryDirectory

out = Path(__file__).resolve().parent
root = out.parents[1]
build = out.parent
uefi = root / "q1n1/platform/uefi"
gen = out / "generated"
llvm = Path("/usr/lib/llvm-18/bin")
watchdog = 120


def run(*command):
    subprocess.run(command, cwd=root, check=True)


def pinned_file(path):
    with path.open("rb") as stream:
        return file_digest(stream, "sha256").hexdigest()


runpy.run_path(str(out / "prepare-loader.py"))
manifest = json.loads((build / "yoga-vhe-run228/manifest.json").read_text())
reference = {key: manifest[key] for key in ("monitor_bytes", "monitor_sha256")}
checked_su = json.loads((build / "yoga-vhe-run187/manifest.json").read_text())
assert all(checked_su[key] == manifest[key] for key in ("params_pa", "guest_image_sha256", "guest_image_bytes"))
host_poll_ms = 2
early_word = checked_su["single_user_probe"]["early_stop_word"]

helper = runpy.run_path(str(build / "yoga-vhe-run204/build-monitor.py"))
assignment, build_monitor = helper["assignment"], helper["build"]
flags = assignment(build / "yoga-vhe-run172/build-run172.py", "flags")
flags += [
    "-DSNAP_ANS_ADMIN_BIDIR=1", "-DSNAP_ADRENO_IB_FAULT_DIAG=1",
    "-DSNAP_ADRENO_IB_FAULT_DETAIL=1", "-DSNAP_ADRENO_MAP_HISTORY=1",
    "-DSNAP_ADRENO_IB_REFS=1", "-DSNAP_ADRENO_IB_INPUT_REFS=1",
    "-DSNAP_ADRENO_IB_CHECKPOINTS=5", "-DSNAP_YOGA_BOOT_TIMELINE=1",
    "-DSNAP_YOGA_BOOT_EC=1",
]
flags[flags.index("-DSNAP_STEP_ALU=0")] = "-DSNAP_STEP_ALU=1"
probes = root / "Snapintosh/probes/run.py"
sources = assignment(probes, "MULTI")["xnuboot"]
sources += [source for flag, source in assignment(probes, "OPTIONAL")["xnuboot"] if flag in flags]
flags += ["-DSNAP_YOGA_STEP_REARM_WRITES=1"]
flags[flags.index("-DSNAP_SERVICE_DETAIL=1")] = "-DSNAP_SERVICE_DETAIL=0"

options = ast.parse((build / "yoga-vhe-run185/build-run185.py").read_text(encoding="utf-8-sig"))
defines, = [ast.literal_eval(node.value) for node in ast.walk(options)
            if isinstance(node, ast.Assign)
            and any(isinstance(t, ast.Name) and t.id == "defines" for t in node.targets)]
defines.remove("SNAPBOOT_SKIP_GUEST_SHA=1")
defines.remove("SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=540")
defines += [
    f"SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS={watchdog}",
    "SNAPBOOT_YOGA_THERMAL_PROFILE=1", "SNAPBOOT_YOGA_SINGLE_USER_PROBE=1",
    'SNAPBOOT_YOGA_SINGLE_USER_ARGS=" -s snapdiag=229"',
    f"SNAPBOOT_YOGA_EARLY_STOP_WORD={early_word}",
    "SNAPBOOT_YOGA_BUFFERED_IMAGE=1", "SNAPBOOT_YOGA_IMAGE_CACHE_BYTES=8388608",
    "SNAPBOOT_YOGA_LAYOUT_PROFILE=1", "SNAPBOOT_YOGA_DVFS_PROFILE=1",
    "SNAPBOOT_YOGA_USB_CONSOLE=1", "Q1N1_YOGA_CDC=1", "SNAPBOOT_YOGA_USB_ROLE_TRACE=1",
    "SNAPBOOT_YOGA_USB_ROLE_RETRY=1", "SNAPBOOT_YOGA_USB_ROLE_RETRY_SECONDS=15",
]

with TemporaryDirectory(dir=out) as temp:
    scratch = Path(temp)
    native = ["gcc", "-static", "-O2", "-Wall", "-Wextra", "-Werror"]
    fixtures = (
        ("mode-switch", (build / "yoga-com-probe-v3/test-host-takeover.c", gen / "usb1-device.c"),
         ("-I", uefi)),
        ("single-user-cdc", (out / "test-single-user-cdc.c", gen / "yoga-usb-console.c"),
         ("-I", gen, "-I", uefi, "-I", root / "Snapintosh/compat",
          "-DQ1N1_YOGA_CDC=1", "-DSNAPBOOT_YOGA_USB_ROLE_TRACE=1", "-DSNAP_YOGA_CDC_FAST_POLL=1")),
        ("yoga-cdc-reference",
         (root / "q1n1/tools/test-a16-qcom-dwc3.c", uefi / "qcom-dwc3.c", uefi / "yoga-usb-console.c"),
         ("-DQ1N1_YOGA_CDC=1", "-DSNAPBOOT_YOGA_USB_ROLE_TRACE=1",
          "-DSNAPBOOT_YOGA_USB_ROLE_RETRY_SECONDS=180")),
    )
    for name, units, options in fixtures:
        exe = scratch / name
        run(*native, *options, *units, "-o", exe)
        run("qemu-aarch64", exe)

    baseline = build_monitor(flags, sources, scratch / "baseline.bin", scratch)
    if baseline != reference:
        raise RuntimeError(f"run228 did not reproduce. Expected {reference}, got {baseline}")
    print(f"PASS reproduced run228 monitor {baseline}", flush=True)
    monitor = scratch / "xnuboot.bin"
    pins = build_monitor([*flags, "-DSNAP_YOGA_CDC_FAST_POLL=1"], sources, monitor, scratch)
    if pins == baseline:
        raise RuntimeError("The fast console poll option did not change the linked monitor")
    manifest.update(pins)

    write_pins = runpy.run_path(str(root / "q1n1/tools/build-snapboot-check.py"))["write_pins"]
    write_pins(manifest, scratch / "snapboot-pins.h", allow_ramdisk=True)
    compiler = [
        llvm / "clang", "--target=aarch64-pc-windows-msvc", "-O2", "-ffreestanding", "-fno-builtin",
        "-fno-stack-protector", "-fshort-wchar", "-mgeneral-regs-only", "-Wall", "-Wextra", "-Werror",
        "-I", scratch, "-I", gen, "-I", uefi, *(f"-D{item}" for item in defines),
    ]
    units = [*(uefi / f"{name}.c" for name in ("sha256", "fbcon", "xhci")),
             *(gen / f"{name}.c" for name in ("snapboot-boot", "usb-msc-log", "qcom-dwc3",
                                               "usb1-device", "yoga-usb-console"))]
    objects = []
    for unit in units:
        obj = scratch / (unit.stem + ".obj")
        run(*compiler, "-c", unit, "-o", obj)
        objects.append(obj)
    efi = scratch / "snapboot-boot-yoga.efi"
    run(llvm / "lld-link", "/subsystem:efi_application", "/entry:efi_main", "/nodefaultlib",
        "/machine:arm64", "/dynamicbase", "/timestamp:0", f"/out:{efi}", *objects)
    manifest.pop("gui_probe", None)
    manifest.pop("a7xx_install", None)
    manifest.pop("yoga_firmware_preflight", None)
    manifest.update(
        verification_run="run229", loader_source="yoga-vhe-run229/snapboot-boot-yoga.efi",
        loader_bytes=efi.stat().st_size, loader_sha256=pinned_file(efi), prior_install_snaplog_seq=159,
        guest_time_budget_seconds=watchdog, single_user_probe={
            "console_poll_ms": host_poll_ms, "boot_args": "-s snapdiag=229",
            "exit_after_serial_ack_seconds": 2, "early_stop_word": early_word,
            "echo_terminators": ["LF", "CRLF", "CRCRLF"],
        },
        usb_console={
            "port": "left-front", "protocol": "cdc-acm", "serial": "YOGA-SNAPBOOT-CDC",
            "role_retry_seconds": 15, "requires_firmware_device_role": False,
            "idle_host_takeover": "verified Yoga SS1 controller only",
            "console_input": "after native single-user uid=0 marker",
            "role_trace_record": "YOGAROL1", "snaplog_record": "YOGACDC2",
        },
    )
    monitor.replace(out / monitor.name)
    efi.replace(out / efi.name)
    (out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
    (out / "monitor-pins.json").write_text(json.dumps(pins, indent=2) + "\n")
    print(f"PASS run229 monitor {pins}", flush=True)
    print(f"PASS run229 ARM64 EFI {manifest['loader_bytes']} bytes SHA-256 {manifest['loader_sha256']}", flush=True)
