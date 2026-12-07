#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build an opt-in Yoga multi-user GUI baseline with a resident serial shell."""
from hashlib import file_digest
import json
from pathlib import Path
from shutil import copyfile
import subprocess
import sys

out = Path(__file__).resolve().parent
build = out.parent
root = build.parent
uefi = root / "q1n1/platform/uefi"
gui = build / "yoga-vhe-run228"
cdc = build / "yoga-vhe-run229"
staged = out / "generated"
staged.mkdir(exist_ok=True)
BUDGET = 1200
GUI_RUN = 230


def replace(text, old, new):
    if text.count(old) != 1:
        raise ValueError(f"Expected one build anchor: {old!r}")
    return text.replace(old, new, 1)


def sha(path):
    with path.open("rb") as stream:
        return file_digest(stream, "sha256").hexdigest()


gpu_reference = json.loads((gui / "manifest.json").read_text())
pins = json.loads((cdc / "monitor-pins.json").read_text())
assert pins["monitor_sha256"] == "236780c71153ffc2f14c8982ed42211524d452875eb1c06311fc1f781efb1dd3"
assert gpu_reference["guest_bytes"] == 27 * (1 << 30)
assert gpu_reference["guest_image_sha256"] == "db94d8b80eecba174dbcef93d0d8fbcea15a51b677cb5913984cadedc3e752d3"
assert sha(cdc / "xnuboot.bin") == pins["monitor_sha256"]
copyfile(cdc / "xnuboot.bin", out / "xnuboot.bin")
copyfile(cdc / "monitor-pins.json", out / "monitor-pins.json")
copyfile(gui / "gui-observer.py", out / "gui-observer.py")

for name in ("qcom-dwc3.c", "usb1-device.c", "yoga-com-route.h", "yoga-single-user.h", "usb-msc-log.c"):
    copyfile(cdc / "generated" / name, staged / name)

hdr = (cdc / "generated/yoga-usb-console.h").read_text()
hdr = replace(hdr, "    YOGA_CDC_ECHO_ACKNOWLEDGED = 1u << 7,\n", "")
hdr = replace(hdr, "echo_match, echo_seen, echo_ack, input_seen", "echo_match, echo_seen, input_seen")
(staged / "yoga-usb-console.h").write_text(hdr)

usb = (cdc / "generated/yoga-usb-console.c").read_text()
previous = (uefi / "yoga-usb-console.c").read_text()
observe = previous[previous.index("static void observe_shell("):previous.index("void yoga_usb_console_start(")]
usb = replace(usb, "void yoga_usb_console_poll(", observe + "void yoga_usb_console_poll(")
usb = replace(usb, "    s->ready = 1;\n    if (!input_enabled", 
              "    s->ready = 1;\n    if (input_enabled) observe_shell(s, v);\n    if (!input_enabled")
usb = replace(usb, r'"\r\nYOGA_SU_CDC_READY uid=0\r\n"', r'"\r\nYOGA_USB_SHELL_READY\r\n"')
usb = replace(usb, '"YOGA_SU_CDC_PASS uid=0 nonce="', '"YOGA_LIVE_END uid=0 nonce="')
usb = replace(usb, "        if (!s->echo_ack) s->echo_seen = 0;\n", "")
usb = replace(usb, """        /* x86 acknowledges the exact nonce after it has arrived. Consume ACK in EL2. */
        if (s->echo_seen && n == 1 && in[v->in_fill] == 0x06) {
            s->echo_ack = 1;
        } else {
            v->in_fill += n;
            s->bytes_in += n;
            if (n) s->input_seen = 1;
        }""", """        v->in_fill += n;
        s->bytes_in += n;
        if (n) s->input_seen = 1;""")
(staged / "yoga-usb-console.c").write_text(usb)

loader = (cdc / "generated/snapboot-boot.c").read_text()
loader = replace(loader, "|| SNAPBOOT_YOGA_METAL_INSTALL || !SNAPBOOT_YOGA_LAYOUT_PROFILE",
                 "|| !SNAPBOOT_YOGA_METAL_INSTALL || !SNAPBOOT_YOGA_LAYOUT_PROFILE")
loader = replace(loader, "This Yoga CDC profile requires the native single-user shell, SNAPLOG and mode-4 EL2 mapping",
                 "This Yoga GUI profile requires the verified stage, SNAPLOG and mode-4 EL2 mapping")
loader = replace(loader, """    if (result == 1) yoga_cdc.shell_ready = 1;
    yoga_usb_console_poll(&yoga_cdc, view, result == 1);
    yoga_usb_console_shell_notice(&yoga_cdc, now, hz);
    if (!yoga_cdc.echo_ack) return 0;""",
"""    if (result == 1) yoga_metal_poll(&metal_stage, view);
    yoga_usb_console_poll(&yoga_cdc, view, result == 1 && metal_stage.installed);
    yoga_usb_console_shell_notice(&yoga_cdc, now, hz);
    if (!yoga_cdc.echo_seen) return 0;""")
loader = replace(loader, "                       (yoga_cdc.echo_ack ? YOGA_CDC_ECHO_ACKNOWLEDGED : 0) |\n", "")
(staged / "snapboot-boot.c").write_text(loader)

# Reuse the already pinned installed GPU path and its stock GUI observer.
recipe = build / "yoga-vhe-run199/build-run199.py"
source = recipe.read_text()
source = replace(source, 'out = build / f"yoga-vhe-run{run}"', "out = live_out")
source = replace(source, '        watchdog_s = native_module["WATCHDOG"]', '        watchdog_s = live_budget')
source = replace(source, 'script = script.replace("@RUN@", str(run)).rstrip("\\n")',
                 'script = (script.replace("@RUN@", str(trial_run)).rstrip("\\n")'
                 '.replace("snapdiag=228", "snapdiag=230")'
                 '.replace("SnapintoshGUIProbe228", "SnapintoshGUIProbe230")'
                 '.replace("org.snapintosh.yoga-serial-trial", "org.snapintosh.yoga-serial-run230"))')
source = replace(source, 'f\'SNAPBOOT_YOGA_SINGLE_USER_ARGS=" -s snapdiag={run}"\'',
                 'f\'SNAPBOOT_YOGA_SINGLE_USER_ARGS=" -s snapdiag={trial_run}"\'')
source = replace(source, 'for source in [assembly, *(uefi / f"{name}.c" for name in units)]:',
                 'units.append("usb1-device")\n'
                 '    for source in [assembly, *((live_sources / f"{name}.c") if'
                 ' (live_sources / f"{name}.c").exists() else (uefi / f"{name}.c") for name in units)]:')
source = replace(source, '"/nodefaultlib",\n                    "/machine:arm64"',
                 '"/nodefaultlib",\n                    "/machine:arm64"')
source = replace(source, '"-Wall", "-Wextra", "-Werror", "-I", scratch, *(f"-D{item}" for item in defines)]',
                 '"-Wall", "-Wextra", "-Werror", "-I", scratch, "-I", live_sources, "-I", uefi,\n'
                 '              *(f"-D{item}" for item in defines)]')
source = replace(source, 'manifest["verification_run"] = f"run{run}"', 'manifest["verification_run"] = f"run{trial_run}"')
source = replace(source, 'manifest["loader_source"] = f"yoga-vhe-run{run}/snapboot-boot-yoga.efi"',
                 'manifest["loader_source"] = f"yoga-vhe-run{trial_run}/snapboot-boot-yoga.efi"')
source = replace(source, 'report=f"/Library/Logs/SnapintoshGUIProbe{run}.txt")',
                 'report=f"/Library/Logs/SnapintoshGUIProbe{trial_run}.txt")')

sys.argv = [str(recipe), "--observe-installed=228"]
exec(compile(source, str(recipe), "exec"), {
    "__file__": str(recipe), "__name__": "__main__", "live_out": out, "live_budget": BUDGET,
    "trial_run": GUI_RUN, "live_sources": staged,
})

manifest_path = out / "manifest.json"
manifest = json.loads(manifest_path.read_text())
assert manifest["monitor_sha256"] == pins["monitor_sha256"]
assert manifest["guest_image_sha256"] == gpu_reference["guest_image_sha256"]
assert manifest["a7xx_install"] == gpu_reference["a7xx_install"]
assert manifest["guest_time_budget_seconds"] == BUDGET
script = (out / "guest-stage.sh").read_text()
assert "snapdiag=230" in script and "snapdiag=228" not in script
assert "SnapintoshGUIProbe230" in script and "SnapintoshGUIProbe228" not in script
assert "org.snapintosh.yoga-serial-run230" in script
subprocess.run(["bash", "-n", out / "guest-stage.sh"], check=True)
manifest["usb_console"].update(requires_firmware_device_role=False,
    console_input="only after the launchd multi-user shell marker",
    host_takeover="guarded SS1 idle-host transition", console_poll_ms=2,
    manual_stop_marker="YOGA_LIVE_END uid=0 nonce=")
manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
print("PASS run230 reuses the run229 monitor and the pinned run228 graphics inputs", flush=True)
