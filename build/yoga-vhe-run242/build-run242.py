#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build run242 with kernel symbols and with IOKit timer tracing off."""

import json
from pathlib import Path
from unittest.mock import patch


out = Path(__file__).resolve().parent
baseline = json.loads((out.parent / "yoga-vhe-run241/manifest.json").read_text())
assert baseline["verification_run"] == "run241"
loader = out / "generated/snapboot-boot.c"
write_text = Path.write_text
anchor = "    const char *no_progress_status = set_boot_arg(boot_args, no_progress_flag, sizeof(no_progress_flag));"
symbols = """    static const char keep_symbols[] = "keepsyms=1";
    const char *symbol_status = set_boot_arg(boot_args, keep_symbols, sizeof(keep_symbols));
    if (!acpi_eq(symbol_status, "ADDED", sizeof("ADDED")) &&
        !acpi_eq(symbol_status, "PRESENT", sizeof("PRESENT"))) {
        say(st, L"YOGA KERNEL SYMBOL BOOT ARG HANDOFF INVALID\\r\\n");
        return EFI_COMPROMISED_DATA;
    }"""
staged = 0


def stage_kernel_symbols(path, source, *args, **kwargs):
    global staged
    if path == loader:
        if source.count(anchor) != 1:
            raise ValueError("Unexpected generated loader source")
        if symbols not in source:
            source = source.replace(anchor, anchor + "\n" + symbols, 1)
        if source.count(symbols) != 1 or "iotrace=0x20" in source:
            raise ValueError("Unexpected kernel diagnostics in generated loader")
        staged += 1
    return write_text(path, source, *args, **kwargs)


recipe = out.parent / "yoga-vhe-run240/build-run240.py"
code = recipe.read_text(encoding="utf-8-sig").replace("240", "242")
with patch.object(Path, "write_text", stage_kernel_symbols):
    exec(compile(code, str(recipe), "exec"), {"__file__": __file__, "__name__": "__main__"})
assert staged and loader.read_text().count(symbols) == 1
assert "snapdiag=242" in (out / "guest-stage.sh").read_text()

manifest_path = out / "manifest.json"
candidate = json.loads(manifest_path.read_text())
assert candidate["verification_run"] == "run242"
for key in ("guest_image_sha256", "guest_bytes", "auxkc_sha256", "trust_cache_sha256",
            "usb_console", "full_console", "guest_time_budget_seconds"):
    assert candidate[key] == baseline[key], key
assert candidate["gui_probe"]["watchdog_s"] == baseline["gui_probe"]["watchdog_s"]
assert candidate["boot_experiment"]["cdc_keepalive_grace_seconds"] == baseline["boot_experiment"]["cdc_keepalive_grace_seconds"]
for key in ("monitor_sha256", "loader_sha256"):
    assert candidate[key] != baseline[key], key
candidate["prior_install_snaplog_seq"] = 175
candidate["boot_experiment"]["parent"] = "run241"
candidate["boot_experiment"]["display_diagnostics"] = ["keepsyms=1"]
candidate["boot_experiment"]["terminal_report"] = "Match device fault frame across stopped vCPUs"
manifest_path.write_text(json.dumps(candidate, indent=2) + "\n")
print("PASS run242 EFI with the same guest and CDC lease settings", flush=True)
