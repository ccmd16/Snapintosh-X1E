#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Recover the single diagnostic stackshot and associated wait report from run239."""
from pathlib import Path
import runpy
import sys

out = Path(__file__).resolve().parent
template = out.parent / "yoga-vhe-run235" / "prepare-run235-readback.py"
code = template.read_text(encoding="utf-8-sig")
changes = (
    ("2026-12-04-03:38:55.401.buf", "2026-12-05-01:17:53.647.buf"),
    ("file.ds_size != 366448", "file.ds_size < 16 || file.ds_size > 4ULL * 1024 * 1024"),
    ("epoch + 1320", "epoch + 1800"),
    ('            export_wait_snapshot(directory, scope, stem);', '''            if (gui_mode == "--gui-run239") {
                report_gui_runtime(directory, scope, (stem + "-WindowServer.waitinfo.txt").c_str(),
                                   "", "WINDOWSERVER_WAITINFO");
                report_gui_runtime(directory, scope, (stem + "-WindowServer.symbols.txt").c_str(),
                                   "", "WINDOWSERVER_SYMBOLS");
                export_wait_snapshot(directory, scope, stem);
            }'''),
    ('(out / "read-run235-apfs.ps1").write_text', '''launcher = launcher.replace(
    "if ($esp.DiskNumber -ne 1 -or $esp.PartitionNumber -ne 2)",
    "if ($esp.DiskNumber -ne 1 -or $esp.PartitionNumber -ne 2 -or "
    "$esp.Guid -ne '{e300ac96-0da1-4d83-a027-8d00832e892d}')")
launcher = launcher.replace(
    "if ($part.Offset -ne 3506438144",
    "if ($part.Guid -ne '{992ef378-40a7-4144-bf74-92c243ebcfc9}' -or $part.Offset -ne 3506438144")
(out / "read-run235-apfs.ps1").write_text'''),
)
for before, after in changes:
    if before not in code:
        raise ValueError(f"Missing APFS reader anchor: {before}")
    code = code.replace(before, after)
generated = out / "prepare-run239-readback.generated.py"
generated.write_text(code.replace("run235", "run239").replace("GuiRun235", "GuiRun239"))
sys.argv = [str(generated), "1796461099-763336"]
runpy.run_path(str(generated), run_name="__main__")
