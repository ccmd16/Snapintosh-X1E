#include <algorithm>
#include <array>
#include <cerrno>
#include <cstdlib>
#include <iomanip>
#include <cstdio>
#include <fstream>
#include <iostream>
#include <memory>
#include <sstream>
#include <string>
#include <vector>
#include <sys/stat.h>
#include <unistd.h>

#include "ApfsLib/ApfsContainer.h"
#include "ApfsLib/ApfsDir.h"
#include "ApfsLib/ApfsVolume.h"

Device::Device() : m_sector_size(512) {}
Device::~Device() = default;

static bool transfer(int fd, void *data, size_t size, bool writing)
{
    auto *next = static_cast<char *>(data);
    while (size) {
        const auto count = writing ? write(fd, next, size) : read(fd, next, size);
        if (count < 0 && errno == EINTR)
            continue;
        if (count <= 0)
            return false;
        next += count;
        size -= count;
    }
    return true;
}

class PartitionReader : public Device {
public:
    PartitionReader(int out, uint64_t bytes) : output(out), length(bytes) {}
    bool Open(const char *) override { return false; }
    void Close() override {}
    uint64_t GetSize() const override { return length; }
    bool Read(void *data, uint64_t offset, uint64_t count) override
    {
        if (offset > length || !count || count > length - offset || count > (1 << 20))
            return false;
        uint64_t request[] = {offset, count};
        return transfer(output, request, sizeof request, true) &&
               transfer(STDIN_FILENO, data, count, false);
    }

private:
    int output;
    uint64_t length;
};

static std::string uuid(const uint8_t *data)
{
    std::ostringstream output;
    for (size_t i = 0; i < 16; ++i) {
        if (i == 4 || i == 6 || i == 8 || i == 10)
            output << '-';
        output << std::hex << std::setfill('0') << std::setw(2) << unsigned(data[i]);
    }
    return output.str();
}

static bool resolve(ApfsDir &directory, const char *scope, const char *path,
                    uint64_t &inode, bool report)
{
    std::istringstream parts(path);
    std::string name;
    inode = ROOT_DIR_INO_NUM;
    while (std::getline(parts, name, '/')) {
        if (name.empty())
            continue;
        std::vector<ApfsDir::DirRec> entries;
        if (!directory.ListDirectory(entries, inode)) {
            if (report)
                std::cout << scope << ' ' << path << " UNREADABLE parent of " << name << '\n';
            return false;
        }
        const auto found = std::find_if(entries.begin(), entries.end(), [&](const auto &entry) {
            return entry.name == name;
        });
        if (found == entries.end()) {
            if (report)
                std::cout << scope << ' ' << path << " ABSENT at " << name
                          << " parent_entries=" << entries.size() << '\n';
            return false;
        }
        inode = found->file_id;
    }
    if (report) {
        ApfsDir::Inode metadata;
        std::cout << scope << ' ' << path << " PRESENT inode=" << inode;
        if (directory.GetInode(metadata, inode))
            std::cout << " bytes=" << metadata.ds_size;
        std::cout << '\n';
    }
    return true;
}


static void report_windowserver_cache(ApfsDir &directory)
{
    const std::string base =
        "/private/var/folders/zz/zyxvpxvq6csfxvn_n00000b000002r/C/WindowServer/"
        "org.snapintosh.AdrenoMetal/shader-cache/b63f434dca5d8c4d/";
    for (const std::string prefix : {"823aab9528fb8ea1", "8016be7823f94bcc"}) {
        const std::string path = base + prefix.substr(0, 2);
        uint64_t inode;
        std::vector<ApfsDir::DirRec> entries;
        if (!resolve(directory, "WINDOWSERVER_CACHE_ROOT", path.c_str(), inode, true) ||
            !directory.ListDirectory(entries, inode)) {
            std::cout << "WINDOWSERVER_CACHE " << prefix << " directory_unavailable\n";
            continue;
        }
        unsigned candidates = 0;
        for (const auto &entry : entries) {
            const auto &name = entry.name;
            if (name.size() != 69 || name.compare(0, prefix.size(), prefix) ||
                name.compare(64, 5, ".amse") ||
                !std::all_of(name.begin(), name.begin() + 64, [](char c) {
                    return (c >= '0' && c <= '9') || (c >= 'a' && c <= 'f');
                }))
                continue;
            ++candidates;
            ApfsDir::Inode file;
            if (!directory.GetInode(file, entry.file_id) || !S_ISREG(file.mode)) {
                std::cout << "WINDOWSERVER_CACHE " << prefix << " unexpected_inode\n";
                continue;
            }
            std::cout << "WINDOWSERVER_CACHE " << prefix << " present bytes=" << file.ds_size
                      << " modified_unix_s=" << file.mod_time / 1000000000ULL << '\n';
        }
        if (!candidates)
            std::cout << "WINDOWSERVER_CACHE " << prefix << " absent\n";
    }
}

static void export_wait_snapshot(ApfsDir &directory, const char *scope, const std::string &stem)
{
    const std::string path = "/private/var/tmp/spindump-stuck-stackshot.2026-12-05-01:17:53.647.buf";
    uint64_t inode;
    if (!resolve(directory, scope, path.c_str(), inode, true))
        return;
    ApfsDir::Inode file;
    if (!directory.GetInode(file, inode) || !S_ISREG(file.mode) || file.owner != 0 ||
        (file.mode & 0022) != 0 || file.ds_size < 16 || file.ds_size > 4ULL * 1024 * 1024 ||
        file.mod_time / 1000000000ULL < 1796461099ULL || file.mod_time / 1000000000ULL > 1796462899ULL) {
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

static void report_gui_runtime(ApfsDir &directory, const char *scope, const char *path,
                               const char *prefix = "YOGA_GUI_BEGIN ", const char *label = "GUI_RUNTIME",
                               bool driver_log = false)
{
    uint64_t inode;
    if (!resolve(directory, scope, path, inode, true))
        return;
    ApfsDir::Inode file;
    const std::string kind(label);
    const bool stack = kind == "WINDOWSERVER_SAMPLE" || kind == "WINDOWSERVER_KERNEL" ||
                       kind == "WINDOWSERVER_KERNEL_STATUS" || kind == "IOSURFACE_REGISTRY";
    const bool have_metadata = directory.GetInode(file, inode);
    if (stack && have_metadata)
        std::cout << label << "_METADATA owner=" << file.owner << " mode=" << std::oct
                  << file.mode << std::dec << " bytes=" << file.ds_size << " modified_unix_s=" << file.mod_time / 1000000000ULL << '\n';
    if (!have_metadata || !S_ISREG(file.mode) ||
        (driver_log ? ((file.mode & 0022) != 0) : (file.owner != 0 ||
            (stack ? ((file.mode & 0022) != 0 || file.mod_time / 1000000000ULL < 1796461099ULL ||
                      file.mod_time / 1000000000ULL > 1796462899ULL) : (file.mode & 0777) != 0600))) ||
        file.ds_size == 0 || file.ds_size > (stack ? 33554432u : 65536u)) {
        std::cout << label << " unexpected report metadata\n";
        return;
    }
    const size_t report_bytes = stack ? std::min<uint64_t>(file.ds_size, 196608) : file.ds_size;
    std::string report(report_bytes, '\0');
    const bool complete = directory.ReadFile(report.data(), file.private_id, 0, report.size());
    const auto invalid = std::find_if(report.begin(), report.end(), [](unsigned char c) {
        return c < 32 && c != '\t' && c != '\r' && c != '\n';
    });
    if (report.rfind(prefix, 0) != 0) {
        std::cout << label << " missing expected header, read_complete=" << complete
                  << " valid_bytes=" << invalid - report.begin() << '\n';
        return;
    }
    if (!complete || invalid != report.end()) {
        const auto valid_bytes = static_cast<size_t>(invalid - report.begin());
        const auto boundary = valid_bytes ? report.rfind('\n', valid_bytes - 1) : std::string::npos;
        if (boundary == std::string::npos) {
            std::cout << label << " no complete textual record\n";
            return;
        }
        std::cout << label << " partial report, retained=" << boundary + 1
                  << " of " << report.size() << " bytes, read_complete=" << complete << '\n';
        report.resize(boundary + 1);
    }
    std::cout << label << "_BEGIN\n" << report << '\n' << label << "_END\n";
}

static void scan(ApfsVolume &volume, const char *scope, bool data_volume,
                 const std::string &gui_mode, const std::string &windowserver_pid)
{
    ApfsDir directory(volume);
    uint64_t inode;
    const char *roots[] = {
        "/Library/GPUBundles/AdrenoMetal.bundle",
        "/System/Library/GPUBundles/AdrenoMetal.bundle",
        "/Library/Extensions/AdrenoMetal.bundle",
        "/System/Library/Extensions/AdrenoMetal.bundle",
        "/System/Library/Extensions/AdrenoX2.kext/Contents/PlugIns/AdrenoMetal.bundle",
        "/Library/Extensions/AdrenoX2.kext/Contents/PlugIns/AdrenoMetal.bundle",
        "/System/Library/PrivateFrameworks/IOGPU.framework/Versions/A/Resources/AdrenoMetal.bundle",
        "/System/Library/Frameworks/Metal.framework/Versions/A/Resources/AdrenoMetal.bundle",
    };
    resolve(directory, scope, data_volume ? "/Library" : "/System/Library/CoreServices/SystemVersion.plist",
            inode, true);
    for (const char *root : roots) {
        if (!resolve(directory, scope, root, inode, true))
            continue;
        for (const char *file : {"/Contents/Info.plist", "/Contents/MacOS/AdrenoMetal",
                                 "/Contents/Frameworks/libAdrenoCompiler.dylib"}) {
            const auto path = std::string(root) + file;
            resolve(directory, scope, path.c_str(), inode, true);
        }
    }
    if (!data_volume)
        return;
    resolve(directory, scope, "/Library/LaunchDaemons/org.snapintosh.console-shell.plist", inode, true);
    if (gui_mode == "--gui-run191") {
        resolve(directory, scope, "/Library/LaunchDaemons/org.snapintosh.yoga.gui-probe.run191.plist",
                inode, true);
        report_gui_runtime(directory, scope, "/Library/Logs/SnapintoshGUIProbe191.txt");
    } else if (gui_mode == "--gui-run193") {
        report_gui_runtime(directory, scope, "/Library/Logs/SnapintoshGUIProbe193.txt");
    } else if (gui_mode == "--gui-run194") {
        report_gui_runtime(directory, scope, "/Library/Logs/SnapintoshGUIProbe194.txt");
    } else if (gui_mode == "--gui-run195") {
        report_gui_runtime(directory, scope, "/Library/Logs/SnapintoshGUIProbe195.txt");
    } else if (gui_mode == "--gui-run196") {
        report_gui_runtime(directory, scope, "/Library/Logs/SnapintoshGUIProbe196.txt");
    } else if (gui_mode == "--gui-run197") {
        report_gui_runtime(directory, scope, "/Library/Logs/SnapintoshGUIProbe197.txt");
        report_gui_runtime(directory, scope, "/Library/Logs/SnapintoshGUIProbe197-WindowServer.txt",
                           "YOGA_GUI_STREAM_BEGIN ", "WINDOWSERVER_STREAM");
    } else if (gui_mode == "--gui-run198") {
        report_gui_runtime(directory, scope, "/Library/Logs/SnapintoshGUIProbe198.txt");
        report_gui_runtime(directory, scope, "/Library/Logs/SnapintoshGUIProbe198-WindowServer.txt",
                           "YOGA_GUI_STREAM_BEGIN ", "WINDOWSERVER_STREAM");
        report_gui_runtime(directory, scope, "/Library/Logs/SnapintoshGUIProbe198-Metal.txt",
                           "YOGA_METAL_PROBE_BEGIN ", "METAL_PROBE");
    } else if (gui_mode == "--gui-run199" || gui_mode == "--gui-run200" ||
               gui_mode == "--gui-run201" || gui_mode == "--gui-run202" || gui_mode == "--gui-run203" ||
               gui_mode == "--gui-run204" || gui_mode == "--gui-run205" || gui_mode == "--gui-run206" ||
               gui_mode == "--gui-run207" || gui_mode == "--gui-run208" ||
               gui_mode == "--gui-run209" || gui_mode == "--gui-run210" || gui_mode == "--gui-run211" ||
               gui_mode == "--gui-run212" || gui_mode == "--gui-run213" || gui_mode == "--gui-run214" ||
               gui_mode == "--gui-run215" || gui_mode == "--gui-run216" || gui_mode == "--gui-run217" ||
               gui_mode == "--gui-run218" || gui_mode == "--gui-run219" || gui_mode == "--gui-run220" ||
               gui_mode == "--gui-run221" || gui_mode == "--gui-run222" || gui_mode == "--gui-run223" ||
               gui_mode == "--gui-run224" || gui_mode == "--gui-run225" || gui_mode == "--gui-run226" || gui_mode == "--gui-run227" || gui_mode == "--gui-run228" || gui_mode == "--gui-run239") {
        const std::string stem = "/Library/Logs/SnapintoshGUIProbe" + gui_mode.substr(9) +
            (gui_mode == "--gui-run239" ? "-1796461099-763336" : "");
        report_gui_runtime(directory, scope, (stem + ".txt").c_str());
        report_gui_runtime(directory, scope, (stem + "-WindowServer.txt").c_str(),
                           "YOGA_GUI_STREAM_BEGIN ", "WINDOWSERVER_STREAM");
        if (gui_mode == "--gui-run239") {
            report_gui_runtime(directory, scope, (stem + "-NativeAlloc.txt").c_str(),
                               "YOGA_NATIVE_IO_READ_BEGIN", "NATIVE_ALLOC");
            report_gui_runtime(directory, scope, (stem + "-WindowServer.snapshot-status.txt").c_str(),
                               "", "WINDOWSERVER_KERNEL_STATUS");
            report_gui_runtime(directory, scope, (stem + "-WindowServer.spindump.txt").c_str(),
                               "", "WINDOWSERVER_KERNEL");
            report_gui_runtime(directory, scope, (stem + "-WindowServer.live-sample.txt").c_str(),
                               "Analysis of sampling", "WINDOWSERVER_SAMPLE");
            report_gui_runtime(directory, scope, (stem + "-PanelLive.txt").c_str(),
                               "", "PANEL_LIVE");
            if (gui_mode == "--gui-run239") {
                report_gui_runtime(directory, scope, (stem + "-WindowServer.waitinfo.txt").c_str(),
                                   "", "WINDOWSERVER_WAITINFO");
                report_gui_runtime(directory, scope, (stem + "-WindowServer.symbols.txt").c_str(),
                                   "", "WINDOWSERVER_SYMBOLS");
                export_wait_snapshot(directory, scope, stem);
            }
            report_windowserver_cache(directory);
        }
    }
    if (!windowserver_pid.empty()) {
        const auto path = "/private/var/tmp/adreno-WindowServer-" + windowserver_pid + ".log";
        const auto prefix = "open pid " + windowserver_pid + " WindowServer wall ";
        report_gui_runtime(directory, scope, path.c_str(), prefix.c_str(), "ADRENO_DRIVER", true);
    }
    for (const char *path : {"/Library/Logs/DiagnosticReports",
                             "/Library/Logs/DiagnosticReports/Retired",
                             "/private/var/db/diagnostics/Persist"}) {
        if (!resolve(directory, scope, path, inode, true))
            continue;
        std::vector<ApfsDir::DirRec> entries;
        if (!directory.ListDirectory(entries, inode))
            continue;
        size_t matches = 0;
        for (const auto &entry : entries) {
            if (entry.name.rfind("WindowServer", 0) == 0 ||
                entry.name.rfind("AdrenoMetal", 0) == 0) {
                if (matches < 20)
                    std::cout << "REPORT " << path << '/' << entry.name << '\n';
                ++matches;
            }
        }
        std::cout << "REPORT_TOTAL " << path << " matches=" << matches
                  << " entries=" << entries.size() << '\n';
    }
}

int main(int argc, char **argv)
{
    if (argc < 6 || argc > 8)
        return 2;
    const std::string gui_mode = argc >= 7 ? argv[6] : "";
    const std::string pid = argc == 8 ? argv[7] : "";
    if (argc >= 7 && gui_mode != "--gui-run191" && gui_mode != "--gui-run193" &&
        gui_mode != "--gui-run194" && gui_mode != "--gui-run195" && gui_mode != "--gui-run196" &&
        gui_mode != "--gui-run197" && gui_mode != "--gui-run198" &&
        gui_mode != "--gui-run199" && gui_mode != "--gui-run200" &&
        gui_mode != "--gui-run201" && gui_mode != "--gui-run202" && gui_mode != "--gui-run203" &&
        gui_mode != "--gui-run204" && gui_mode != "--gui-run205" && gui_mode != "--gui-run206" &&
        gui_mode != "--gui-run207" && gui_mode != "--gui-run208" &&
        gui_mode != "--gui-run209" && gui_mode != "--gui-run210" && gui_mode != "--gui-run211" &&
        gui_mode != "--gui-run212" && gui_mode != "--gui-run213" && gui_mode != "--gui-run214" &&
        gui_mode != "--gui-run215" && gui_mode != "--gui-run216" && gui_mode != "--gui-run217" &&
        gui_mode != "--gui-run218" && gui_mode != "--gui-run219" && gui_mode != "--gui-run220" &&
        gui_mode != "--gui-run221" && gui_mode != "--gui-run222" && gui_mode != "--gui-run223" &&
        gui_mode != "--gui-run224" && gui_mode != "--gui-run225" && gui_mode != "--gui-run226" && gui_mode != "--gui-run227" && gui_mode != "--gui-run228" && gui_mode != "--gui-run239")
        return 2;
    if (argc == 8 && (pid.empty() || pid.size() > 10 || pid[0] == '0' ||
                      pid.find_first_not_of("0123456789") != std::string::npos ||
                      std::strtoul(pid.c_str(), nullptr, 10) > 2147483647UL))
        return 2;
    const int protocol = dup(STDOUT_FILENO);
    if (protocol < 0 || dup2(STDERR_FILENO, STDOUT_FILENO) < 0)
        return 2;
    const auto length = std::strtoull(argv[1], nullptr, 10);
    const auto snapshot = std::strtoull(argv[5], nullptr, 10);
    PartitionReader device(protocol, length);
    std::array<uint8_t, 4096> block{};
    if (!device.Read(block.data(), 0, block.size()))
        return 3;
    const auto *header = reinterpret_cast<const nx_superblock_t *>(block.data());
    const auto container_id = uuid(header->nx_uuid);
    if (header->nx_magic != NX_MAGIC || container_id != argv[2]) {
        std::cerr << "Unexpected APFS container " << container_id << '\n';
        return 4;
    }
    std::cout << "CONTAINER " << container_id << '\n';
    ApfsContainer container(&device, 0, length);
    if (!container.Init())
        return 5;
    bool system_checked = false;
    bool data_checked = false;
    for (unsigned index = 0; index < NX_MAX_FILE_SYSTEMS; ++index) {
        apfs_superblock_t info{};
        if (!container.GetVolumeInfo(index, info))
            continue;
        const auto volume_id = uuid(info.apfs_vol_uuid);
        const auto group_id = uuid(info.apfs_volume_group_id);
        const auto role = static_cast<uint16_t>(info.apfs_role);
        if (group_id != argv[3] || (role != APFS_VOL_ROLE_SYSTEM && role != APFS_VOL_ROLE_DATA))
            continue;
        if (role == APFS_VOL_ROLE_SYSTEM && volume_id != argv[4])
            continue;
        const auto xid = role == APFS_VOL_ROLE_SYSTEM ? snapshot : 0;
        std::cout << "VOLUME role=" << role << " uuid=" << volume_id
                  << " group=" << group_id << " snapshot=" << xid << '\n';
        if ((info.apfs_fs_flags & 3) != APFS_FS_UNENCRYPTED) {
            std::cerr << "VOLUME flags indicate encryption. Query skipped.\n";
            continue;
        }
        const std::unique_ptr<ApfsVolume> volume(container.GetVolume(index, {}, xid));
        if (!volume) {
            std::cerr << "VOLUME open failed\n";
            continue;
        }
        if (role == APFS_VOL_ROLE_SYSTEM) {
            scan(*volume, "SYSTEM_SNAPSHOT", false, {}, {});
            system_checked = true;
        } else {
            scan(*volume, "DATA", true, gui_mode, pid);
            data_checked = true;
        }
    }
    return system_checked && data_checked ? 0 : 6;
}
