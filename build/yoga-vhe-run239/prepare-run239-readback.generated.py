#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Prepare a read-only APFS extractor for one recorded run239 boot ID."""
from pathlib import Path
import re
import subprocess
import sys

out = Path(__file__).resolve().parent
parent = out.parent / "yoga-vhe-run233"
audit = out.parent / "adrenometal-volume-audit"
boot_id, = sys.argv[1:]
if not re.fullmatch(r"[0-9]{10}-[0-9]{1,6}", boot_id):
    raise SystemExit("Expected the timestamp and microseconds from YOGA_GUI_REPORT.")
epoch = int(boot_id.split("-", 1)[0])

def replace(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f"Expected one run239 APFS anchor: {before!r}")
    return text.replace(before, after)

cpp = (parent / "audit-run233.cpp").read_text(encoding="utf-8-sig")
cpp = (cpp.replace("--gui-run233", "--gui-run239")
       .replace('"-1796372480-583374"', f'"-{boot_id}"')
       .replace("1796372480ULL", f"{epoch}ULL")
       .replace("1796373800ULL", f"{epoch + 1800}ULL"))
cpp = replace(cpp, "#include <iomanip>", "#include <iomanip>\n#include <cstdio>\n#include <fstream>")
cpp = replace(cpp,
    '''        if (gui_mode == "--gui-run239")
            report_gui_runtime(directory, scope, "/Library/Logs/SnapintoshGUIProbe233-1796372480-583374-WindowServer.live-retry.txt",
                               "Analysis of sampling", "WINDOWSERVER_SAMPLE");
''', "")
cpp = replace(cpp, '"-WindowServer.kernel.status"', '"-WindowServer.snapshot-status.txt"')
cpp = replace(cpp, '"-WindowServer.kernel.txt"', '"-WindowServer.spindump.txt"')
cpp = replace(cpp,
    '''            report_gui_runtime(directory, scope, (stem + "-IOSurfaceRoot.txt").c_str(),
                               "", "IOSURFACE_REGISTRY");''',
    '''            report_gui_runtime(directory, scope, (stem + "-WindowServer.live-sample.txt").c_str(),
                               "Analysis of sampling", "WINDOWSERVER_SAMPLE");
            report_gui_runtime(directory, scope, (stem + "-PanelLive.txt").c_str(),
                               "", "PANEL_LIVE");
            if (gui_mode == "--gui-run239") {
                report_gui_runtime(directory, scope, (stem + "-WindowServer.waitinfo.txt").c_str(),
                                   "", "WINDOWSERVER_WAITINFO");
                report_gui_runtime(directory, scope, (stem + "-WindowServer.symbols.txt").c_str(),
                                   "", "WINDOWSERVER_SYMBOLS");
                export_wait_snapshot(directory, scope, stem);
            }''')
exporter = r'''static void export_wait_snapshot(ApfsDir &directory, const char *scope, const std::string &stem)
{
    const std::string path = "/private/var/tmp/spindump-stuck-stackshot.2026-12-05-01:17:53.647.buf";
    uint64_t inode;
    if (!resolve(directory, scope, path.c_str(), inode, true))
        return;
    ApfsDir::Inode file;
    if (!directory.GetInode(file, inode) || !S_ISREG(file.mode) || file.owner != 0 ||
        (file.mode & 0022) != 0 || file.ds_size < 16 || file.ds_size > 4ULL * 1024 * 1024 ||
        file.mod_time / 1000000000ULL < @EPOCH@ || file.mod_time / 1000000000ULL > @END@) {
        std::cout << "WINDOWSERVER_STACKSHOT invalid metadata\n";
        return;
    }
    std::string data(file.ds_size, '\0');
    if (!directory.ReadFile(data.data(), file.private_id, 0, data.size()) ||
        data.compare(0, 4, "\x07\x58\xa2\x59", 4) != 0) {
        std::cout << "WINDOWSERVER_STACKSHOT incomplete or unsupported capture\n";
        return;
    }
    const std::string name = stem.substr(stem.rfind('/') + 1) + "-WindowServer-spindump-stuck.buf";
    const std::string partial = name + ".partial";
    std::ofstream output(partial, std::ios::binary | std::ios::trunc);
    output.write(data.data(), data.size());
    output.close();
    if (!output || std::rename(partial.c_str(), name.c_str()) != 0) {
        std::remove(partial.c_str());
        std::cout << "WINDOWSERVER_STACKSHOT unable to export\n";
        return;
    }
    std::cout << "WINDOWSERVER_STACKSHOT_READY " << name << " bytes=" << data.size() << '\n';
}

'''
exporter = exporter.replace("@EPOCH@", str(epoch) + "ULL").replace("@END@", str(epoch + 1800) + "ULL")
cpp = replace(cpp, "static void report_gui_runtime(", exporter + "static void report_gui_runtime(")
source = out / "audit-run239.cpp"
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
    *objects, "-lz", audit / "deps/usr/lib/aarch64-linux-gnu/libbz2.a", "-o", out / "volume-audit-run239",
], cwd=audit, check=True)
launcher = (parent / "read-run233-apfs.ps1").read_text(encoding="utf-8-sig")
launcher = launcher.replace("GuiRun233", "GuiRun239").replace("run233", "run239")
launcher = launcher.replace(
    "if ($esp.DiskNumber -ne 1 -or $esp.PartitionNumber -ne 2)",
    "if ($esp.DiskNumber -ne 1 -or $esp.PartitionNumber -ne 2 -or "
    "$esp.Guid -ne '{e300ac96-0da1-4d83-a027-8d00832e892d}')")
launcher = launcher.replace(
    "if ($part.Offset -ne 3506438144",
    "if ($part.Guid -ne '{992ef378-40a7-4144-bf74-92c243ebcfc9}' -or $part.Offset -ne 3506438144")
(out / "read-run239-apfs.ps1").write_text(launcher, encoding="utf-8-sig")
print("PASS read-only APFS extractor for the exact run239 report and stackshot")
