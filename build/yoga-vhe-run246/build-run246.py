#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build run246: upgrade AdrenoMetal.bundle with num_sampler_prefetch=0 for A7xx, clear stale shader-cache, keep sRGB gamut & CA prefs."""
import ast
import hashlib
import json
from pathlib import Path
import runpy
import subprocess
from tempfile import TemporaryDirectory

out = Path(__file__).resolve().parent
build = out.parent
root = build.parent
uefi = root / "q1n1/platform/uefi"
generated = out / "generated"
llvm = Path("/usr/lib/llvm-18/bin")


def sha(path: Path) -> str:
    h = hashlib.sha256()
    with path.open("rb") as f:
        while True:
            b = f.read(1 << 20)
            if not b:
                break
            h.update(b)
    return h.hexdigest()


def emit_constants(values):
    return "".join(f"#define {k} {v}\n" for k, v in values.items())


def byte_array(value):
    return "{" + ", ".join(f"0x{b:02x}" for b in value) + "}"


artifact = json.loads((out / "actions-artifact.json").read_text())
archive = out / artifact["archive_name"]
archive_sha = artifact["archive_sha256"]
archive_bytes = int(artifact["archive_bytes"])
plugin_cdhash = artifact["plugin_cdhash"]
compiler_cdhash = artifact["compiler_cdhash"]
assert archive.stat().st_size == archive_bytes
assert sha(archive) == archive_sha

old_plugin_cdhash = "5d2070eef48690771db7b75c882fc2087ac5f1c2"
old_compiler_cdhash = "f009a76d3938d00b88a30efe1444a3dee2fbcf03"
assert plugin_cdhash != old_plugin_cdhash
assert compiler_cdhash != old_compiler_cdhash

baseline = json.loads((build / "yoga-vhe-run245/manifest.json").read_text())
assert baseline["verification_run"] == "run245"
manifest = json.loads(json.dumps(baseline))

monitor_pins = json.loads((out / "monitor-pins.json").read_text())
monitor = out / "xnuboot.bin"
assert monitor.stat().st_size == monitor_pins["monitor_bytes"]
assert sha(monitor) == monitor_pins["monitor_sha256"]

window = runpy.run_path(str(root / "Snapintosh/probes/answindow.py"))
block, edge = window["BLOCK"], window["EDGE_BLOCKS"]
disk_blocks = manifest["ans_window_bytes"] // block
tail_lba = disk_blocks - edge
tail_pa = int(manifest["ans_reservation_pa"], 16) + window["WINDOW_TAIL"]
control, data_start, chunk = 16, 17, 230
assert block == 4096 and disk_blocks == 28448768 and edge == 256
chunks = (archive_bytes + chunk * block - 1) // (chunk * block)
assert 0 < chunks <= 99

base_installer, marker, _ = (build / "yoga-vhe-run189/yoga-adrenometal.sh").read_text(encoding="ascii").partition('case "$1" in')
assert marker and "\nverify_data_volume\n" in base_installer
assert "compiler_cdhash=d1237ab64032690d7bb7241d2532c36f0327fc50" in base_installer
base_installer = base_installer.replace(
    "compiler_cdhash=d1237ab64032690d7bb7241d2532c36f0327fc50",
    f"compiler_cdhash={old_compiler_cdhash}",
    1,
)

upgrade = (build / "yoga-vhe-run199/guest-upgrade.in.sh").read_text(encoding="ascii")
upgrade = (
    upgrade.replace("@ARCHIVE_SHA@", archive_sha)
    .replace("@NEW_CDHASH@", plugin_cdhash)
    .replace("@NEW_COMPILER_CDHASH@", compiler_cdhash)
    .replace("@OLD_CDHASH@", old_plugin_cdhash)
    .replace("@UPGRADE_RUN@", "246")
)
installer = (
    base_installer
    + """if [[ "$1" == check-volume ]]; then
    require_writable_data
    printf 'YOGA_A7XX_VOLUME_OK %s %s\\n' "$data_device" "$expected_uuid"
    exit 0
fi
[[ "$1" == install ]]
shift
"""
    + upgrade
)
receiver = (build / "yoga-vhe-run189/receive-a7xx.sh").read_text(encoding="ascii").replace("@INSTALLER@", installer.rstrip("\n"))

ca_and_cache_prep = """
for pref in "$data/Library/Preferences/com.apple.coreanimation.plist" "$data/Library/Preferences/.GlobalPreferences.plist" "$data/Library/Preferences/com.apple.WindowServer.plist"; do
    [ -f "$pref" ] || /usr/bin/plutil -create xml1 "$pref"
    for key in CAEnableDisplayICC CAEnableIOSurfaceCompression CAEnableFramebufferCompression CAEnableDeepFramebuffer; do
        /usr/bin/plutil -replace "$key" -bool false "$pref"
    done
    /bin/chmod 0644 "$pref"
done
/bin/rm -rf "$data"/private/var/folders/*/*/C/org.snapintosh.AdrenoMetal/shader-cache "$data"/private/var/folders/*/*/C/*/org.snapintosh.AdrenoMetal/shader-cache 2>/dev/null || :
printf 'YOGA_CA_PREFS_SET\\n'
"""

run245_stage = (build / "yoga-vhe-run245/guest-stage.sh").read_text(encoding="ascii")
_, obs_marker, observe_stage = run245_stage.partition("\ndata=/System/Volumes/Data\nlogs=")
assert obs_marker
observe_stage = (obs_marker + observe_stage).replace("245", "246")
assert "probe_started=0\n" in observe_stage
observe_stage = observe_stage.replace("probe_started=0\n", "probe_started=1\n", 1)
assert "arm_display_probe() {\n" in observe_stage
observe_stage = observe_stage.replace("arm_display_probe() {\n", "arm_display_probe() {\n    return 0\n", 1)
assert "umask 077\n" in observe_stage
observe_stage = observe_stage.replace(
    "umask 077\n",
    "umask 077\n[ -x /usr/bin/caffeinate ] && /usr/bin/caffeinate -d -i -m -s </dev/null >/dev/null 2>&1 &\n",
    1,
)

script = (
    f"archive_bytes={archive_bytes}\n"
    f"chunk_bytes={chunk * block}\n"
    f"control_lba={tail_lba + control}\n"
    f"data_lba={tail_lba + data_start}\n"
    + receiver
    + ca_and_cache_prep
    + "\nphase=observer\n"
    + observe_stage
)
script_path = out / "guest-stage.sh"
script_path.write_text(script.rstrip("\n"), encoding="ascii")
subprocess.run(["bash", "-n", script_path], check=True)
observer_body = script.split("<<'YOGA_GUI_OBSERVER'\n", 1)[1].split("\nYOGA_GUI_OBSERVER\n", 1)[0]
subprocess.run(["bash", "-n"], input=observer_body, text=True, check=True)
assert 0 < len(script_path.read_bytes()) <= control * block
script_blocks = (len(script_path.read_bytes()) + block - 1) // block
script_sha = sha(script_path)

command = (
    f's=$(/bin/dd if=/dev/rdisk0 bs={block} skip={tail_lba} count={script_blocks} 2>/dev/null'
    r''' | /usr/bin/tr -d '\000'); h=$(printf %s "$s" | /usr/bin/shasum -a 256); '''
    f'''if [ "${{h%% *}}" = {script_sha} ]; then /bin/bash -c "$s" && exit; '''
    r'''else printf 'YOGA_A7XX_%s\n' BOOTSTRAP_FAIL; fi''' + "\r"
)
assert len(command) <= 512
subprocess.run(["bash", "-n", "-c", command.rstrip("\r")], check=True)

pins = {
    "YOGA_METAL_SCRIPT_BYTES": len(script_path.read_bytes()),
    "YOGA_METAL_ARCHIVE_BYTES": archive_bytes,
    "YOGA_METAL_CHUNKS": chunks,
    "YOGA_METAL_CHUNK_BYTES": chunk * block,
    "YOGA_METAL_CONTROL_BYTES": control * block,
    "YOGA_METAL_DATA_BYTES": data_start * block,
    "YOGA_METAL_BOOTSTRAP": json.dumps(command),
    "YOGA_METAL_DISK_BLOCKS": disk_blocks,
    "YOGA_METAL_TAIL_LBA": tail_lba,
    "YOGA_METAL_TAIL_PA": f"0x{tail_pa:x}ULL",
}

layout_c = (root / "Snapintosh/probes/xnuboot/report_layout.c").read_text()
assert ("struct device_model models[DEVICE_MODEL_MAX];\n"
        "    uint64_t clock_host_hz, clock_guest_hz;\n"
        "    uint64_t const_begin, const_end;") in layout_c
trust_word = 90 + 1 + 128 * 8 + 4

entry = runpy.run_path(str(root / "Snapintosh/probes/trustcache.py"))["entry"]
old_rows = json.loads((build / "yoga-drivers-a7xx/gpu-trust-a7xx.json").read_text())
assert len(old_rows) == 2
old = ", ".join(byte_array(entry(bytes.fromhex(row["cdhash"]), category=row["category"])) for row in old_rows)
hashes = sorted({old_plugin_cdhash, plugin_cdhash, compiler_cdhash})
assert len(hashes) == 3 and not (set(hashes) & {row["cdhash"] for row in old_rows})
rows = b"".join(entry(bytes.fromhex(h)) for h in hashes)
trust_pins = emit_constants({
    "YOGA_TRUST_PARAM_WORD": trust_word,
    "YOGA_TRUST_PARAMS_PA": manifest["params_pa"] + "ULL",
    "YOGA_TRUST_BASE_COUNT": manifest["trust_cache_entries"],
}) + (
    f'static const uint8_t yoga_trust_base_sha[32] = {byte_array(bytes.fromhex(manifest["trust_cache_sha256"]))};\n'
    f'static const uint8_t yoga_trust_old[2][24] = {{{old}}};\n'
    f'#define YOGA_TRUST_ADDITIONS 3\n'
    f'static const uint8_t yoga_trust_next[3 * 24] = {byte_array(rows)};\n'
)

source = ast.parse((build / "yoga-vhe-run185/build-run185.py").read_text())
defines, = [
    ast.literal_eval(node.value)
    for node in ast.walk(source)
    if isinstance(node, ast.Assign)
    and any(isinstance(t, ast.Name) and t.id == "defines" for t in node.targets)
]
defines.remove("SNAPBOOT_SKIP_GUEST_SHA=1")
defines.remove("SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=540")
defines += [
    "SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=1200",
    "SNAPBOOT_YOGA_THERMAL_PROFILE=1",
    "SNAPBOOT_YOGA_SINGLE_USER_PROBE=1",
    "SNAPBOOT_YOGA_METAL_INSTALL=1",
    "SNAPBOOT_YOGA_METAL_UPGRADE=1",
    "SNAPBOOT_YOGA_BUFFERED_IMAGE=1",
    'SNAPBOOT_YOGA_SINGLE_USER_ARGS=" -s snapdiag=246"',
    f"SNAPBOOT_YOGA_EARLY_STOP_WORD={json.loads((build / 'yoga-vhe-run187/manifest.json').read_text())['single_user_probe']['early_stop_word']}",
    f"SNAPBOOT_YOGA_IMAGE_CACHE_BYTES={8 << 20}",
    "SNAPBOOT_YOGA_LAYOUT_PROFILE=1",
    "SNAPBOOT_YOGA_DVFS_PROFILE=1",
    "SNAPBOOT_YOGA_USB_CONSOLE=1",
    "Q1N1_YOGA_CDC=1",
    "SNAPBOOT_YOGA_USB_ROLE_RETRY=1",
    "SNAPBOOT_YOGA_USB_ROLE_TRACE=1",
    "SNAPBOOT_YOGA_USB_ROLE_RETRY_SECONDS=180",
    "SNAPBOOT_YOGA_FW_PREFLIGHT=1",
    "SNAPBOOT_YOGA_FULL_CONSOLE=1",
    "SNAPBOOT_YOGA_CDC_LEASE=1",
]


def payload(section):
    return (
        f"{section}\n.balign 16\n.globl yoga_metal_script\nyoga_metal_script:\n"
        f".incbin {json.dumps(str(script_path), ensure_ascii=False)}\n"
        ".balign 16\n.globl yoga_metal_archive\nyoga_metal_archive:\n"
        f".incbin {json.dumps(str(archive), ensure_ascii=False)}\n"
    )


efi = out / "snapboot-boot-yoga.efi"
with TemporaryDirectory(dir=out) as work:
    scratch = Path(work)
    (scratch / "yoga-metal-pins.h").write_text(emit_constants(pins))
    (scratch / "yoga-metal-trust-pins.h").write_text(trust_pins)

    host_flags = [llvm / "clang", "-O1", "-g", "-Wall", "-Wextra", "-Werror",
                  "-fsanitize=address,undefined", "-I", scratch, "-I", generated, "-I", uefi]
    test = scratch / "test-stage"
    host = scratch / "payload-host.S"
    host.write_text(payload(".section .rodata") + '.section .note.GNU-stack,"",%progbits\n')

    # 1. Host ASan/UBSan + ARM64 QEMU 20-chunk archive round-trip
    subprocess.run([*host_flags, build / "yoga-vhe-run188/test-metal-stage.c", host, "-o", test], check=True)
    rec = scratch / "round-trip.tar.gz"
    subprocess.run([test, rec], check=True)
    assert sha(rec) == archive_sha
    qtest = scratch / "test-stage-qemu"
    subprocess.run([llvm / "clang", "-static", "-O2", "-Wall", "-Wextra", "-Werror",
                    "-I", scratch, "-I", uefi, build / "yoga-vhe-run188/test-metal-stage.c", host, "-o", qtest], check=True)
    qrec = scratch / "round-trip-qemu.tar.gz"
    subprocess.run(["qemu-aarch64", qtest, qrec], check=True)
    assert sha(qrec) == archive_sha
    print("PASS ARM64 QEMU 20-chunk archive transport and SHA-256 round trip", flush=True)

    # 2. Trust insertion regression
    subprocess.run([*host_flags, build / "yoga-vhe-run199/test-metal-trust.c", uefi / "sha256.c", "-o", test], check=True)
    subprocess.run([test], check=True)
    print("PASS trust 3-row insertion regression", flush=True)

    # 3. ADT VRAM prune + sRGB gamut patch regression
    import struct as _st
    def _aprop(name, val):
        return name.encode("ascii") + b"\x00" * (32 - len(name)) + _st.pack("<I", len(val)) + val + b"\x00" * ((4 - len(val) % 4) % 4)
    def _anode(props, children):
        return _st.pack("<II", len(props), len(children)) + b"".join(_aprop(k, v) for k, v in props) + b"".join(children)
    _vram = _anode([("name", b"vram\x00"), ("reg", b"\x00" * 16), ("pad", b"\x00" * 48)], [])
    assert len(_vram) == 188
    _prod = _anode([("name", b"product\x00"), ("artwork-display-gamut", b"P3\x00")], [])
    (scratch / "test.adt").write_bytes(_anode([("name", b"device-tree\x00")], [_vram, _prod]))
    tadt = scratch / "test-adt"
    subprocess.run([*host_flags, out / "test-adt-run245.c", "-o", tadt], check=True)
    subprocess.run([tadt, scratch / "test.adt"], check=True)
    print("PASS ADT VRAM prune + sRGB gamut patch regression", flush=True)

    # 4. Active CDC lease & upgrade script regressions
    subprocess.run(["python3", str(out / "test-active-cdc-lease.py")], check=True)
    print("PASS active CDC lease regression", flush=True)
    subprocess.run(["python3", str(out / "test-upgrade.py"), str(build / "yoga-vhe-run196/compat-test/bash-3.2.57/bash")], check=True)
    print("PASS guest-stage upgrade/rollback regression", flush=True)

    # 5. Link ARM64 EFI
    write_pins = runpy.run_path(str(root / "q1n1/tools/build-snapboot-check.py"))["write_pins"]
    write_pins(manifest, scratch / "snapboot-pins.h", allow_ramdisk=True)
    assembly = scratch / "payload.S"
    assembly.write_text(payload('.section .rdata,"dr"'))
    common = [llvm / "clang", "--target=aarch64-pc-windows-msvc", "-O2", "-ffreestanding",
              "-fno-builtin", "-fno-stack-protector", "-fshort-wchar", "-mgeneral-regs-only",
              "-Wall", "-Wextra", "-Werror", "-I", scratch, "-I", generated, "-I", uefi,
              *(f"-D{item}" for item in defines)]
    units = ["snapboot-boot", "sha256", "fbcon", "xhci", "usb-msc-log", "qcom-dwc3", "yoga-usb-console", "usb1-device"]
    objects = []
    for unit_src in [assembly, *((generated / f"{n}.c") if (generated / f"{n}.c").exists() else (uefi / f"{n}.c") for n in units)]:
        obj = scratch / f"{unit_src.stem}.obj"
        subprocess.run([*common, "-c", unit_src, "-o", obj], check=True)
        objects.append(obj)
    subprocess.run([llvm / "lld-link", "/subsystem:efi_application", "/entry:efi_main", "/nodefaultlib",
                    "/machine:arm64", "/dynamicbase", "/timestamp:0", f"/out:{efi}", *objects], check=True)

manifest.pop("display_probe", None)
manifest["verification_run"] = "run246"
manifest["loader_source"] = "yoga-vhe-run246/snapboot-boot-yoga.efi"
manifest["loader_bytes"] = efi.stat().st_size
manifest["loader_sha256"] = sha(efi)
manifest["prior_install_snaplog_seq"] = 180
manifest["a7xx_install"] = {
    "archive_sha256": archive_sha,
    "archive_bytes": archive_bytes,
    "plugin_cdhash": plugin_cdhash,
    "compiler_cdhash": compiler_cdhash,
    "previous_plugin_cdhash": old_plugin_cdhash,
    "previous_compiler_cdhash": old_compiler_cdhash,
    "chunks": chunks,
    "actions_run": artifact["run_id"],
    "commit_sha": artifact["commit_sha"],
}
manifest["gui_probe"].update(
    script_sha256=script_sha,
    watchdog_s=1200,
    report="/Library/Logs/SnapintoshGUIProbe246-{boot_seconds}-{boot_microseconds}.txt",
)
manifest["boot_experiment"]["parent"] = "run245"
manifest["boot_experiment"]["gui_fix"] = (
    "Upgrade AdrenoMetal.bundle with has_fs_tex_prefetch=false (num_sampler_prefetch=0 on X1-85 a7xx), "
    "clear stale shader-cache, retain sRGB gamut + CA compression & DisplayICC disabled, and run caffeinate"
)
(out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
print(f"PASS run246 {chunks} chunks and ARM64 EFI link, {manifest['loader_bytes']} bytes")
print(f"SHA-256 {manifest['loader_sha256']}")
