#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Prepare a read-only APFS reader for the exact recorded run237 display reports."""
from pathlib import Path
import subprocess

out = Path(__file__).resolve().parent
parent = out.parent / "yoga-vhe-run233"
audit = out.parent / "adrenometal-volume-audit"
cpp = (parent / "audit-run233.cpp").read_text(encoding="utf-8-sig")
cpp = (cpp.replace("--gui-run233", "--gui-run237")
       .replace('"-1796372480-583374"', '"-1796456430-503417"')
       .replace("1796372480ULL", "1796456430ULL")
       .replace("1796373800ULL", "1796457750ULL"))
old = '''        if (gui_mode == "--gui-run237")
            report_gui_runtime(directory, scope, "/Library/Logs/SnapintoshGUIProbe233-1796372480-583374-WindowServer.live-retry.txt",
                               "Analysis of sampling", "WINDOWSERVER_SAMPLE");
'''
new = '''        if (gui_mode == "--gui-run237")
            report_gui_runtime(directory, scope, (stem + "-WindowServer.live-sample.txt").c_str(),
                               "Analysis of sampling", "WINDOWSERVER_SAMPLE");
'''
assert cpp.count(old) == 1
cpp = cpp.replace(old, new)
old = '''            report_gui_runtime(directory, scope, (stem + "-NativeAlloc.txt").c_str(),
                               "YOGA_NATIVE_IO_READ_BEGIN", "NATIVE_ALLOC");'''
new = '''            report_gui_runtime(directory, scope, (stem + "-NativePresent.txt").c_str(),
                               "YOGA237_NATIVE_PRESENT_EXIT", "NATIVE_PRESENT");
            report_gui_runtime(directory, scope, (stem + "-WindowServer.snapshot-status.txt").c_str(),
                               "YOGA237_SAMPLE_BEGIN", "SAMPLE_STATUS");'''
assert cpp.count(old) == 1
source = out / "audit-run237.cpp"
source.write_text(cpp.replace(old, new))
objects = sorted((audit / "obj").glob("*.o"))
assert objects, "missing isolated APFS objects"
library = audit / "apfs-fuse/ApfsLib"
units = ("ApfsContainer", "ApfsDir", "ApfsNodeMapper", "ApfsNodeMapperBTree", "ApfsVolume",
         "BlockDumper", "BTree", "CheckPointMap", "Crc32", "KeyMgmt", "Util", "Unicode")
subprocess.run([
    "g++", "-std=c++17", "-O2", "-D_FILE_OFFSET_BITS=64",
    "-I.", "-Ideps/usr/include", "-Iapfs-fuse", "-Iapfs-fuse/3rdparty/lzfse/src",
    source, *(library / (unit + ".cpp") for unit in units), *sorted((audit / "apfs-fuse/Crypto").glob("*.cpp")),
    *objects, "-lz", audit / "deps/usr/lib/aarch64-linux-gnu/libbz2.a", "-o", out / "volume-audit-run237",
], cwd=audit, check=True)
launcher = (parent / "read-run233-apfs.ps1").read_text(encoding="utf-8-sig")
launcher = launcher.replace("GuiRun233", "GuiRun237").replace("run233", "run237")
launcher = launcher.replace("if ($esp.DiskNumber -ne 1 -or $esp.PartitionNumber -ne 2)",
                            "if ($esp.DiskNumber -ne 1 -or $esp.PartitionNumber -ne 2 -or "
                            "$esp.Guid -ne '{e300ac96-0da1-4d83-a027-8d00832e892d}')")
launcher = launcher.replace("if ($part.Offset -ne 3506438144",
                            "if ($part.Guid -ne '{992ef378-40a7-4144-bf74-92c243ebcfc9}' -or $part.Offset -ne 3506438144")
(out / "read-run237-apfs.ps1").write_text(launcher, encoding="utf-8-sig")
print("PASS read-only APFS reader for run237 display reports")
