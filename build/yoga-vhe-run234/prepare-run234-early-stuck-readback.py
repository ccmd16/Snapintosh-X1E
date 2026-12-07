#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Read back the exact recovery stackshot reported by run234 spindump."""
from pathlib import Path

here = Path(__file__).resolve().parent
recipe = here / "prepare-run234-readback.py"
source = recipe.read_text(encoding="utf-8")

def replace(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f"Expected one recovery reader anchor: {before!r}")
    return text.replace(before, after)

source = replace(source, 'const std::string path = stem + "-WindowServer.stackshot";',
    'const std::string path = "/private/var/tmp/spindump-stuck-stackshot.2026-12-04-01:16:29.434.buf";')
source = replace(source, '(file.mode & 0777) != 0600 || file.ds_size < 32 || file.ds_size > 8u * 1024 * 1024',
    '(file.mode & 0022) != 0 || file.ds_size < 32 || file.ds_size > 64u * 1024 * 1024')
source = replace(source,
    r'''if (!directory.ReadFile(data.data(), file.private_id, 0, data.size()) ||
        data.compare(0, 4, "\x07\x58\xa2\x59", 4) != 0)''',
    '''if (!directory.ReadFile(data.data(), file.private_id, 0, data.size()))''')
source = replace(source, "const std::string name = path.substr(path.rfind('/') + 1);",
    '''const std::string name = stem.substr(stem.rfind('/') + 1) + "-WindowServer-spindump-stuck-early.buf";''')
source = source.replace("audit-run234.cpp", "audit-run234-stuck.cpp")
source = source.replace('out / "volume-audit-run233"', 'out / "volume-audit-run234-stuck"')
source = source.replace('out / "volume-audit-run234"', 'out / "volume-audit-run234-stuck"')
source = replace(source, '(out / "read-run234-apfs.ps1").write_text(launcher, encoding="utf-8-sig")',
    '(out / "read-run234-stuck-apfs.ps1").write_text(launcher.replace("./volume-audit-run234", '
    '"./volume-audit-run234-stuck"), encoding="utf-8-sig")')
exec(compile(source, str(recipe), "exec"), {"__file__": __file__, "__name__": "__main__"})
