#!/usr/bin/env python3
"""Build the run185 monitor and loader against the existing run172 image manifest."""
import ast
from concurrent.futures import ThreadPoolExecutor
import json
from pathlib import Path
import subprocess
import tempfile

ROOT = Path(__file__).resolve().parents[2]
HERE = Path(__file__).resolve().parent
SNAP = ROOT / "Snapintosh"
UEFI = ROOT / "q1n1/platform/uefi"
CLANG = "/usr/lib/llvm-18/bin/clang"
LLD = "/usr/lib/llvm-18/bin/ld.lld"
LLD_LINK = "/usr/lib/llvm-18/bin/lld-link"


def assignment(path, name):
    tree = ast.parse(path.read_text(encoding="utf-8-sig"))
    for node in tree.body:
        if isinstance(node, ast.Assign) and any(
            isinstance(target, ast.Name) and target.id == name for target in node.targets
        ):
            return ast.literal_eval(node.value)
    raise ValueError(f"Missing {name} in {path}")


def run(args):
    subprocess.run(args, check=True)


baseline = ROOT / "build/yoga-vhe-run172"
flags = assignment(baseline / "build-run172.py", "flags") + ["-DSNAP_ANS_ADMIN_BIDIR=1"]
probes = SNAP / "probes/run.py"
sources = assignment(probes, "MULTI")["xnuboot"]
sources += [source for flag, source in assignment(probes, "OPTIONAL")["xnuboot"] if flag in flags]

with tempfile.TemporaryDirectory(dir=HERE) as tmp:
    scratch = Path(tmp)
    monitor = HERE / "xnuboot.bin"

    def compile_monitor(rel):
        source = (SNAP / rel).resolve()
        obj = scratch / (source.stem + "-" + source.suffix[1:] + ".o")
        run([CLANG, *flags, f"-I{SNAP / 'shadow'}", f"-I{SNAP / 'compat'}", f"-I{UEFI}",
             "-c", source, "-o", obj])
        return obj

    with ThreadPoolExecutor(max_workers=8) as pool:
        objects = list(pool.map(compile_monitor, sources))
    run([LLD, "-T", SNAP / "probes/probe.ld", "--oformat=binary", "-o", monitor, *objects])
    digest = subprocess.check_output(["sha256sum", monitor], text=True).split()[0]
    manifest = json.loads((baseline / "manifest.json").read_text(encoding="utf-8-sig"))
    manifest.update(monitor_bytes=monitor.stat().st_size, monitor_sha256=digest,
                    guest_time_budget_seconds=540)
    (HERE / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n", encoding="utf-8")
    print(f"Monitor: {manifest['monitor_bytes']} bytes SHA256 {digest}", flush=True)

    # Only load the pin generator. Build directly to the output path.
    builder = ROOT / "q1n1/tools/build-snapboot-check.py"
    import runpy
    runpy.run_path(str(builder))["write_pins"](manifest, scratch / "snapboot-pins.h", allow_ramdisk=True)
    defines = [
        "SNAPBOOT_EL2_PT_MODE=4", "SNAPBOOT_YOGA_BOOT_TRIAL=1",
        "SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=540", "SNAPBOOT_YOGA_RESET_SECONDS=3",
        "SNAPBOOT_YOGA_QUIET_TRACE=1", "SNAPBOOT_YOGA_BATCH_TRACE=1",
        "SNAPBOOT_YOGA_PMU_RTC=1", "SNAPBOOT_YOGA_RTC_BUILD_EPOCH_US=1795600000000000ULL",
        "SNAPBOOT_YOGA_PROGRESS_DIAG=1", "SNAPBOOT_YOGA_NO_PROGRESS=1",
        "SNAPBOOT_YOGA_PANEL_CONSOLE=1", "SNAPBOOT_YOGA_KEEP_SERIAL3=1",
        "SNAPBOOT_YOGA_APFS_LOG_FILTER=0", "SNAPBOOT_YOGA_SMP=1", "SNAPBOOT_YOGA_SMP_CPUS=12",
        "SNAPBOOT_YOGA_USB_LOG=1", "SNAPBOOT_YOGA_GPU_ADOPT=1", "SNAPBOOT_SKIP_GUEST_SHA=1",
        "SNAPBOOT_YOGA_NO_APSS_WDT=1", "SNAPBOOT_YOGA_BOOT_PROFILE=1",
        "SNAPBOOT_YOGA_STOP_EVENT_DIAG=1", "SNAPBOOT_YOGA_TRACE_TIMING=0", "SNAPBOOT_YOGA_SPARSE_IMAGE_SYNC=1",
    ]
    objects = []
    for name in ("snapboot-boot", "sha256", "fbcon", "xhci", "usb-msc-log"):
        obj = scratch / (name + ".obj")
        run([CLANG, "--target=aarch64-pc-windows-msvc", "-O2", "-ffreestanding",
             "-fno-builtin", "-fno-stack-protector", "-fshort-wchar", "-mgeneral-regs-only",
             "-Wall", "-Wextra", "-Werror", "-I", scratch, *[f"-D{item}" for item in defines],
             "-c", UEFI / (name + ".c"), "-o", obj])
        objects.append(obj)
    efi = HERE / "snapboot-boot-yoga.efi"
    run([LLD_LINK, "/subsystem:efi_application", "/entry:efi_main", "/nodefaultlib",
         "/machine:arm64", "/dynamicbase", f"/out:{efi}", *objects])
    print(f"Loader: {efi.stat().st_size} bytes", flush=True)
    run(["sha256sum", efi])

