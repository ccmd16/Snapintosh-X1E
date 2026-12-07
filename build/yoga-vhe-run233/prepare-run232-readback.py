#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Reuse the read-only APFS audit for run232's two logs and exact stack sample."""
from pathlib import Path
import subprocess

out = Path(__file__).resolve().parent
audit = out.parent / "adrenometal-volume-audit"

def replace(source, old, new):
    if source.count(old) != 1:
        raise ValueError(f"Expected one readback anchor: {old!r}")
    return source.replace(old, new, 1)

cpp = (audit / "audit.cpp").read_text(encoding="utf-8-sig")
cpp = replace(cpp, 'gui_mode == "--gui-run228") {',
              'gui_mode == "--gui-run228" || gui_mode == "--gui-run232") {')
cpp = replace(cpp, 'gui_mode != "--gui-run228")',
              'gui_mode != "--gui-run228" && gui_mode != "--gui-run232")')
cpp = replace(cpp, '                           "YOGA_GUI_STREAM_BEGIN ", "WINDOWSERVER_STREAM");\n    }\n    if (!windowserver_pid.empty())',
              '                           "YOGA_GUI_STREAM_BEGIN ", "WINDOWSERVER_STREAM");\n'
              '        if (gui_mode == "--gui-run232")\n'
              '            report_gui_runtime(directory, scope, "/Library/Logs/SnapintoshGUIProbe232-1796358738-887481-WindowServer.sample",\n'
              '                               "Analysis of sampling", "WINDOWSERVER_SAMPLE");\n'
              '    }\n    if (!windowserver_pid.empty())')

cache_function = "\nstatic void report_windowserver_cache(ApfsDir &directory)\n{\n    const std::string base =\n        \"/private/var/folders/zz/zyxvpxvq6csfxvn_n00000b000002r/C/WindowServer/\"\n        \"org.snapintosh.AdrenoMetal/shader-cache/b63f434dca5d8c4d/\";\n    for (const std::string prefix : {\"823aab9528fb8ea1\", \"8016be7823f94bcc\"}) {\n        const std::string path = base + prefix.substr(0, 2);\n        uint64_t inode;\n        std::vector<ApfsDir::DirRec> entries;\n        if (!resolve(directory, \"WINDOWSERVER_CACHE_ROOT\", path.c_str(), inode, true) ||\n            !directory.ListDirectory(entries, inode)) {\n            std::cout << \"WINDOWSERVER_CACHE \" << prefix << \" directory_unavailable\\n\";\n            continue;\n        }\n        unsigned candidates = 0;\n        for (const auto &entry : entries) {\n            const auto &name = entry.name;\n            if (name.size() != 69 || name.compare(0, prefix.size(), prefix) ||\n                name.compare(64, 5, \".amse\") ||\n                !std::all_of(name.begin(), name.begin() + 64, [](char c) {\n                    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');\n                }))\n                continue;\n            ++candidates;\n            ApfsDir::Inode file;\n            if (!directory.GetInode(file, entry.file_id) || !S_ISREG(file.mode)) {\n                std::cout << \"WINDOWSERVER_CACHE \" << prefix << \" unexpected_inode\\n\";\n                continue;\n            }\n            std::cout << \"WINDOWSERVER_CACHE \" << prefix << \" present bytes=\" << file.ds_size\n                      << \" modified_unix_s=\" << file.mod_time / 1000000000ULL << '\\n';\n        }\n        if (!candidates)\n            std::cout << \"WINDOWSERVER_CACHE \" << prefix << \" absent\\n\";\n    }\n}\n\n"
cpp = replace(cpp, "static void report_gui_runtime(", cache_function + "static void report_gui_runtime(")
cpp = replace(cpp, '                               "Analysis of sampling", "WINDOWSERVER_SAMPLE");\n    }\n',
              '                               "Analysis of sampling", "WINDOWSERVER_SAMPLE");\n'
              '        if (gui_mode == "--gui-run232")\n'
              '            report_windowserver_cache(directory);\n'
              '    }\n')


# Limit the stack report to its first 24 KiB. Read only the exact root-owned report,
# and leave ordinary GUI report limits and validation unchanged.
cpp = replace(cpp, '    ApfsDir::Inode file;\n    if (!directory.GetInode(file, inode) || !S_ISREG(file.mode) ||\n        (driver_log',
              '    ApfsDir::Inode file;\n'
              '    const bool stack = std::string(label) == "WINDOWSERVER_SAMPLE";\n'
              '    if (!directory.GetInode(file, inode) || !S_ISREG(file.mode) ||\n        (driver_log')
cpp = replace(cpp, '        file.ds_size == 0 || file.ds_size > 65536) {',
              '        file.ds_size == 0 || file.ds_size > (stack ? 1048576u : 65536u)) {')
cpp = replace(cpp, "    std::string report(file.ds_size, '\\0');",
              "    const size_t report_bytes = stack ? std::min<uint64_t>(file.ds_size, 24576) : file.ds_size;\n"
              "    std::string report(report_bytes, '\\0');")

cpp = replace(cpp,
              '    if (!directory.GetInode(file, inode) || !S_ISREG(file.mode) ||\n'
              '        (driver_log ? ((file.mode & 0022) != 0) : (file.owner != 0 || (file.mode & 0777) != 0600)) ||',
              '    const bool have_metadata = directory.GetInode(file, inode);\n'
              '    if (stack && have_metadata)\n'
              '        std::cout << label << "_METADATA owner=" << file.owner << " mode=" << std::oct\n'
              '                  << file.mode << std::dec << " modified_unix_s=" << file.mod_time / 1000000000ULL << \'\\n\';\n'
              '    if (!have_metadata || !S_ISREG(file.mode) ||\n'
              '        (driver_log ? ((file.mode & 0022) != 0) : (file.owner != 0 ||\n'
              '            (stack ? ((file.mode & 0022) != 0 || file.mod_time / 1000000000ULL < 1796358738ULL ||\n'
              '                      file.mod_time / 1000000000ULL > 1796360000ULL) : (file.mode & 0777) != 0600))) ||')
cpp = replace(cpp,
              '        const std::string stem = "/Library/Logs/SnapintoshGUIProbe" + gui_mode.substr(9);',
              '        const std::string stem = "/Library/Logs/SnapintoshGUIProbe" + gui_mode.substr(9) +\n'
              '            (gui_mode == "--gui-run232" ? "-1796358738-887481" : "");')
source = out / "audit-run232.cpp"
source.write_text(cpp)

objects = sorted((audit / "obj").glob("*.o"))
assert objects, "The existing reader build objects are required"
library = audit / "apfs-fuse/ApfsLib"
units = ["ApfsContainer", "ApfsDir", "ApfsNodeMapper", "ApfsNodeMapperBTree", "ApfsVolume", "BlockDumper",
         "BTree", "CheckPointMap", "Crc32", "KeyMgmt", "Util", "Unicode"]
subprocess.run([
    "g++", "-std=c++17", "-O2", "-D_FILE_OFFSET_BITS=64",
    "-I.", "-Ideps/usr/include", "-Iapfs-fuse", "-Iapfs-fuse/3rdparty/lzfse/src",
    source, *(library / (unit + ".cpp") for unit in units), *sorted((audit / "apfs-fuse/Crypto").glob("*.cpp")),
    *objects, "-lz", audit / "deps/usr/lib/aarch64-linux-gnu/libbz2.a", "-o", out / "volume-audit-run232",
], cwd=audit, check=True)

ps = (audit / "read-post-run190-audit.ps1").read_text(encoding="utf-8-sig")
ps = ps.replace("GuiRun228", "GuiRun232").replace("--gui-run228", "--gui-run232")
ps = replace(ps, "'./volume-audit'", "'./volume-audit-run232'")
ps = replace(ps, "../yoga-vhe-run228/gui-runtime.txt", "gui-runtime.txt")
ps = replace(ps, "$ErrorActionPreference = 'Stop'", """$ErrorActionPreference = 'Stop'
function Read-AuditExact([IO.Stream]$Stream,[byte[]]$Buffer,[int]$Offset,[int]$Count) {
    for ($n=0; $n -lt $Count; $n+=$got) {
        $got=$Stream.Read($Buffer,$Offset+$n,$Count-$n)
        if ($got -le 0) { throw 'Short external APFS reader transfer.' }
    }
}""")
ps = replace(ps, "    $start.RedirectStandardError = $true",
             "    $start.RedirectStandardError = $true\n    $argList=[Collections.Generic.List[string]]::new()")
ps = ps.replace("$start.ArgumentList.Add(", "$argList.Add(")
ps = replace(ps, "    $process = [Diagnostics.Process]::Start($start)",
             r"""    foreach ($item in $argList) { if ($item -match '[\x22\x0d\x0a]') { throw 'Invalid APFS helper argument.' } }
    foreach ($item in $argList) { if ($item -match '\s') { throw 'Space in APFS helper argument.' } }
    $start.Arguments = $argList -join ' '
    $process = [Diagnostics.Process]::Start($start)""")
ps = replace(ps, "$output.ReadExactly($header, 1, 15)", "Read-AuditExact $output $header 1 15")
ps = replace(ps, "$file.ReadExactly($buffer, 0, $aligned)", "Read-AuditExact $file $buffer 0 $aligned")
ps = replace(ps, "[IO.FileShare]::ReadWrite, 0)", "[IO.FileShare]::ReadWrite, 4096)")
(out / "read-run232-apfs.ps1").write_text(ps, encoding="utf-8-sig")
print("PASS isolated read-only run232 APFS decoder")
