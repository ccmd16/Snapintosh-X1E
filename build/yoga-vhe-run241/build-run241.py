#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build the run241 EFI with the stock XNU timer and symbol diagnostics."""
from hashlib import file_digest
import json
from pathlib import Path
import shutil
from unittest.mock import patch

out = Path(__file__).resolve().parent
parent = out.parent / "yoga-vhe-run240"
manifest = json.loads((parent / "manifest.json").read_text())
assert manifest["verification_run"] == "run240"
monitor = parent / "xnuboot.bin"
with monitor.open("rb") as stream:
    assert file_digest(stream, "sha256").hexdigest() == manifest["monitor_sha256"]
assert monitor.stat().st_size == manifest["monitor_bytes"]
shutil.copyfile(monitor, out / monitor.name)
shutil.copyfile(parent / "monitor-pins.json", out / "monitor-pins.json")

loader = out / "generated" / "snapboot-boot.c"
write_text = Path.write_text
anchor = "    const char *no_progress_status = set_boot_arg(boot_args, no_progress_flag, sizeof(no_progress_flag));"
diagnostics = """    static const char keep_symbols[] = "keepsyms=1";
    static const char iokit_timer_trace[] = "iotrace=0x20";
    const char *symbol_status = set_boot_arg(boot_args, keep_symbols, sizeof(keep_symbols));
    const char *timer_status = set_boot_arg(boot_args, iokit_timer_trace, sizeof(iokit_timer_trace));
    if ((!acpi_eq(symbol_status, "ADDED", sizeof("ADDED")) &&
         !acpi_eq(symbol_status, "PRESENT", sizeof("PRESENT"))) ||
        (!acpi_eq(timer_status, "ADDED", sizeof("ADDED")) &&
         !acpi_eq(timer_status, "PRESENT", sizeof("PRESENT")))) {
        say(st, L"YOGA DISPLAY TRACE BOOT ARG HANDOFF INVALID\\r\\n");
        return EFI_COMPROMISED_DATA;
    }"""
patched = 0


def add_boot_args(path, source, *args, **kwargs):
    global patched
    if path == loader:
        if source.count(anchor) != 1:
            raise ValueError("Unexpected run241 loader source")
        if diagnostics not in source:
            source = source.replace(anchor, anchor + "\n" + diagnostics, 1)
        if source.count(diagnostics) != 1:
            raise ValueError("Duplicate display trace boot arguments")
        patched += 1
    return write_text(path, source, *args, **kwargs)


recipe = parent / "build-run240.py"
code = recipe.read_text(encoding="utf-8-sig").replace("240", "241")
with patch.object(Path, "write_text", add_boot_args):
    exec(compile(code, str(recipe), "exec"), {"__file__": __file__, "__name__": "__main__"})
assert patched and loader.read_text().count(diagnostics) == 1, patched
assert "snapdiag=241" in (out / "guest-stage.sh").read_text()

path = out / "manifest.json"
candidate = json.loads(path.read_text())
assert candidate["verification_run"] == "run241"
for name in ("monitor_sha256", "monitor_bytes", "auxkc_sha256", "trust_cache_sha256",
             "guest_image_sha256", "guest_bytes", "usb_console", "full_console"):
    assert candidate[name] == manifest[name], name
assert candidate["loader_sha256"] != manifest["loader_sha256"]
candidate["prior_install_snaplog_seq"] = 173
candidate["boot_experiment"]["parent"] = "run240"
candidate["boot_experiment"]["display_diagnostics"] = ["keepsyms=1", "iotrace=0x20"]
print("PASS exact run240 monitor, guest and graphics inputs with run241 EFI tracing", flush=True)
path.write_text(json.dumps(candidate, indent=2) + "\n")
