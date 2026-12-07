#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Reproduce the monitor builds and compare their compiler-generated code."""

from difflib import unified_diff
from pathlib import Path
import json
import re
import runpy
import shutil
import subprocess
from tempfile import TemporaryDirectory
from unittest.mock import patch


ROOT = Path.cwd()
BUILD = ROOT / "build"
PREVIOUS = BUILD / "yoga-vhe-run248"
RUN249 = BUILD / "yoga-vhe-run249"
RUN250 = BUILD / "yoga-vhe-run250"


def read(path):
    return path.read_text(encoding="utf-8-sig")


def json_file(path):
    return json.loads(read(path))


def source_audit():
    old = read(PREVIOUS / "generated-monitor/xnuboot.c")
    new = read(RUN250 / "generated-monitor/xnuboot.c")
    if new != old.replace('#include "xnuboot/report.c"', '#include "yoga-service-stop.c"', 1):
        raise ValueError("Monitor translation unit has additional changes")
    for name in ("stage2.c", "trap_dispatch.c", "native-call-j614sap.h", "native-writer-j614sap.h"):
        if read(PREVIOUS / "generated-monitor" / name) != read(RUN250 / "generated-monitor" / name):
            raise ValueError(f"Generated {name} differs")
    for name in ("generated/snapboot-boot.c", "generated/yoga-usb-console.c", "guest-stage.sh", "gui-observer.py"):
        old = read(RUN249 / name)
        new = read(RUN250 / name)
        state = "identical" if old == new else "run labels only" if old.replace("249", "250") == new else "different"
        print(f"SOURCE {name}: {state}", flush=True)
    print("PASS trap, stage-2 and saved-state generated sources match", flush=True)


def compiled_monitor(work, source, expected):
    recipe = work / "build-monitor.py"
    shutil.copyfile(source / recipe.name, recipe)
    (work / "generated-monitor").mkdir()
    names = ["xnuboot.c", "stage2.c", "trap_dispatch.c", "native-call-j614sap.h", "native-writer-j614sap.h"]
    if (source / "generated-monitor/yoga-service-stop.c").is_file():
        names.append("yoga-service-stop.c")
    for name in names:
        shutil.copyfile(source / "generated-monitor" / name, work / "generated-monitor" / name)
    assembly = work / "compiler-output.s"
    execute = subprocess.run

    def build_and_capture(args, *positional, **options):
        completed = execute(args, *positional, **options)
        if Path(args[0]).name == "ld.lld" and "--oformat=binary" in args:
            text_link = list(args)
            text_link[text_link.index("--oformat=binary")] = "--lto-emit-asm"
            text_link[text_link.index("-o") + 1] = assembly
            execute(text_link, check=True)
        return completed

    with patch.object(subprocess, "run", side_effect=build_and_capture):
        run = runpy.run_path(str(recipe))
    result = json_file(work / "monitor-pins.json")
    if any(result[key] != expected[key] for key in ("monitor_sha256", "monitor_bytes")):
        raise ValueError(f"Monitor pins differ for {expected['verification_run']}: {result}")
    print(f"PASS reproduced {expected['verification_run']} monitor pins", flush=True)
    flags = [flag for flag in run["flags"] if not flag.startswith("-iquote")]
    emitted = sorted(work.glob("compiler-output.s*.s"))
    if assembly.is_file():
        emitted.insert(0, assembly)
    if not emitted:
        raise ValueError(f"No LTO compiler assembly was emitted: {[path.name for path in work.iterdir()]}")
    return flags, "\n".join(read(path) for path in emitted)


def functions(text):
    result = {}
    for match in re.finditer(r"^[ \t]*\.type[ \t]+([\w.$]+)[ \t]*,[ \t]*[@%]function\b[^\n]*$", text, re.M):
        name = match.group(1)
        end = re.compile(r"^[ \t]*\.size[ \t]+" + re.escape(name) + r"[ \t]*,[^\n]*$", re.M).search(text, match.end())
        if end is None or name in result:
            raise ValueError(f"Unexpected compiler output for {name}")
        block = text[match.end():end.start()]
        block = re.sub(r"(?m)//[^\n]*$", "", block)
        block = re.sub(r"\.L(BB|JTI|CPI)\d+(?=_)|\.L(func_begin|func_end|tmp)\d+", lambda m: ".L" + (m[1] or m[2]), block)
        result[name] = tuple(line.strip() for line in block.splitlines() if line.strip())
    return result


def main():
    source_audit()
    old = json_file(RUN249 / "manifest.json")
    new = json_file(RUN250 / "manifest.json")
    with (TemporaryDirectory(prefix="yoga-run249-audit-", dir=BUILD) as old_dir,
          TemporaryDirectory(prefix="yoga-run250-audit-", dir=BUILD) as new_dir):
        old_flags, old_assembly = compiled_monitor(Path(old_dir), PREVIOUS, old)
        new_flags, new_assembly = compiled_monitor(Path(new_dir), RUN250, new)
    if [f for f in new_flags if f != "-DSNAP_YOGA_SERVICE_STOP_DIAG=1"] != old_flags:
        raise ValueError("Unexpected monitor compile flag changes")
    before, after = functions(old_assembly), functions(new_assembly)
    required = {"xnuboot_trap", "xnuboot_report"}
    if not required <= before.keys() & after.keys():
        example = [line.strip() for line in old_assembly.splitlines() if ".type" in line][:4]
        raise ValueError(f"Critical symbols missing from compiler output: {example}")
    changed = sorted(name for name in before.keys() & after.keys() if before[name] != after[name])
    print(json.dumps({
        "old_functions": len(before), "new_functions": len(after),
        "changed": changed, "added": sorted(after.keys() - before.keys()),
        "removed": sorted(before.keys() - after.keys()),
    }), flush=True)
    for name in changed:
        if name == "xnuboot_report":
            continue
        delta = list(unified_diff(before[name], after[name], fromfile="run249", tofile="run250", lineterm="", n=1))
        print(f"DIFF {name}: {len(delta)} lines", flush=True)
        print("\n".join(delta[:32]), flush=True)


if __name__ == "__main__":
    main()
