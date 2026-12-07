#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Read the exact run233 GUI and live diagnostic reports on the external Data volume."""
from pathlib import Path
import subprocess

out = Path(__file__).resolve().parent
audit = out.parent / "adrenometal-volume-audit"

def replace(text, original, updated):
    if text.count(original) != 1:
        raise ValueError(f"Expected one readback anchor: {original!r}")
    return text.replace(original, updated)

cpp = (out / "audit-run232.cpp").read_text(encoding="utf-8-sig")
cpp = (cpp.replace("--gui-run232", "--gui-run233")
          .replace("232-1796358738-887481", "233-1796372480-583374")
          .replace('"-1796358738-887481"', '"-1796372480-583374"')
          .replace("-WindowServer.sample", "-WindowServer.live-retry.txt")
          .replace("1796358738ULL", "1796372480ULL")
          .replace("1796360000ULL", "1796373800ULL"))
cpp = replace(cpp, 'const bool stack = std::string(label) == "WINDOWSERVER_SAMPLE";',
              '''const std::string kind(label);
    const bool stack = kind == "WINDOWSERVER_SAMPLE" || kind == "WINDOWSERVER_KERNEL" ||
                       kind == "WINDOWSERVER_KERNEL_STATUS" || kind == "IOSURFACE_REGISTRY";''')
cpp = replace(cpp, '<< file.mode << std::dec << " modified_unix_s="',
              '<< file.mode << std::dec << " bytes=" << file.ds_size << " modified_unix_s="')
cpp = replace(cpp, "(stack ? 1048576u : 65536u)", "(stack ? 33554432u : 65536u)")
cpp = replace(cpp, "std::min<uint64_t>(file.ds_size, 24576)",
              "std::min<uint64_t>(file.ds_size, 196608)")
anchor = '''        if (gui_mode == "--gui-run233")
            report_windowserver_cache(directory);'''
block = '''        if (gui_mode == "--gui-run233") {
            report_gui_runtime(directory, scope, (stem + "-NativeAlloc.txt").c_str(),
                               "YOGA_NATIVE_IO_READ_BEGIN", "NATIVE_ALLOC");
            report_gui_runtime(directory, scope, (stem + "-WindowServer.kernel.status").c_str(),
                               "", "WINDOWSERVER_KERNEL_STATUS");
            report_gui_runtime(directory, scope, (stem + "-WindowServer.kernel.txt").c_str(),
                               "", "WINDOWSERVER_KERNEL");
            report_gui_runtime(directory, scope, (stem + "-IOSurfaceRoot.txt").c_str(),
                               "", "IOSURFACE_REGISTRY");
            report_windowserver_cache(directory);
        }'''
cpp = replace(cpp, anchor, block)
source = out / "audit-run233.cpp"
source.write_text(cpp)

objects = sorted((audit / "obj").glob("*.o"))
assert objects, "Existing isolated reader objects are required"
library = audit / "apfs-fuse/ApfsLib"
units = ["ApfsContainer", "ApfsDir", "ApfsNodeMapper", "ApfsNodeMapperBTree", "ApfsVolume", "BlockDumper",
         "BTree", "CheckPointMap", "Crc32", "KeyMgmt", "Util", "Unicode"]
subprocess.run([
    "g++", "-std=c++17", "-O2", "-D_FILE_OFFSET_BITS=64",
    "-I.", "-Ideps/usr/include", "-Iapfs-fuse", "-Iapfs-fuse/3rdparty/lzfse/src",
    source, *(library / (unit + ".cpp") for unit in units), *sorted((audit / "apfs-fuse/Crypto").glob("*.cpp")),
    *objects, "-lz", audit / "deps/usr/lib/aarch64-linux-gnu/libbz2.a", "-o", out / "volume-audit-run233",
], cwd=audit, check=True)
script = (out / "read-run232-apfs.ps1").read_text(encoding="utf-8-sig")
script = script.replace("GuiRun232", "GuiRun233").replace("run232", "run233")
(out / "read-run233-apfs.ps1").write_text(script, encoding="utf-8-sig")
print("PASS isolated read-only run233 APFS report extractor")
