#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build the signed A7xx upgrade or the trial of the installed bundle."""

import ast
import hashlib
import json
from pathlib import Path
import re
import runpy
import shutil
import subprocess
import sys
from tempfile import TemporaryDirectory

original = Path(__file__).resolve().parent
build = original.parent
args = sys.argv[1:]
if args not in ([], ["--observe-installed"], ["--observe-installed=201"], ["--observe-installed=202"],
                ["--upgrade=203"], ["--observe-installed=204"], ["--observe-installed=205"],
                ["--observe-installed=206"], ["--observe-installed=207"], ["--observe-installed=208"],
                ["--upgrade=209"], ["--observe-installed=210"], ["--observe-installed=211"],
                ["--observe-installed=212"], ["--observe-installed=213"], ["--observe-installed=214"],
                ["--upgrade=215"], ["--observe-installed=216"], ["--observe-installed=217"],
                ["--observe-installed=218"], ["--observe-installed=219"], ["--observe-installed=220"],
                ["--observe-installed=221"], ["--observe-installed=222"], ["--observe-installed=223"], ["--observe-installed=224"], ["--observe-installed=225"], ["--observe-installed=226"], ["--observe-installed=227"], ["--observe-installed=228"]):
    raise SystemExit("usage: build-run199.py [--observe-installed[=201|=202|=204|=205|=206|=207|=208|=210|=211|=212|=213|=214|=216|=217|=218|=219|=220|=221|=222|=223|=224|=225|=226|=227|=228] | --upgrade=203|209|215]")
observe_installed = bool(args) and args[0].startswith("--observe-installed")
run = int(args[0].partition("=")[2] or "200") if args else 199
watchdog_s = {202: 660, 203: 720, 209: 720, **dict.fromkeys(range(215, 229), 720)}.get(run, 660 if run >= 204 else 540)
out = build / f"yoga-vhe-run{run}"
out.mkdir(exist_ok=True)
root = build.parent
uefi = root / "q1n1/platform/uefi"
llvm = Path("/usr/lib/llvm-18/bin")
archive = build / "yoga-a7xx-actions/artifacts/46568335176/AdrenoMetal-a7xx-ccu-fix.tar.gz"
archive_sha = "764372448302abc4b2b49ae2cec1e06229c8e6bb548762a4030bbe648ab8a9d6"
plugin_cdhash = "95f21ca8597fbb6fccf9da24678e0d64d6e16e82"
old_cdhash = "042679cdf0cb84f15bce15b776f2b2d3c611247b"
old_compiler_cdhash = "d1237ab64032690d7bb7241d2532c36f0327fc50"
compiler_cdhash = old_compiler_cdhash
if run in (203, 209):
    artifact = json.loads((out / "actions-artifact.json").read_text())
    expected_run = 46582756206 if run == 203 else 46672000514
    assert artifact["run_id"] == expected_run
    if run == 209:
        assert artifact["commit_sha"] == "2314d5bb1df16dd8373b3b7a3ad5daeb402ab7d5"
        assert artifact["compiler_cdhash"] == "d1237ab64032690d7bb7241d2532c36f0327fc50"
        plugin_cdhash = "3462b7c65c02ec9c71d80505ef36bb9d4f251ec3"
    archive = build / f"yoga-a7xx-actions/artifacts/{expected_run}/AdrenoMetal-a7xx-zclamp-fix.tar.gz"
    archive_sha = artifact["archive_sha256"]
    old_cdhash, plugin_cdhash = plugin_cdhash, artifact["plugin_cdhash"]
    assert re.fullmatch(r"[0-9a-f]{64}", archive_sha)
    assert re.fullmatch(r"[0-9a-f]{40}", plugin_cdhash) and old_cdhash != plugin_cdhash
elif run == 215:
    artifact = json.loads((out / "actions-artifact.json").read_text())
    ci = json.loads((out / "ci-run.json").read_text(encoding="utf-8-sig"))
    assert ci["status"] == "completed" and ci["conclusion"] == "success"
    assert artifact["run_id"] == ci["id"] == 46830430775
    assert artifact["commit_sha"] == ci["head_sha"] == "b43c2f152f09e9a0de9ef24d11208dfbae2ee81c"
    assert artifact["architecture"] == "arm64e" and artifact["chip_id"] == "0x43050c01"
    assert artifact["compiler_api_jobs"] == 3
    assert artifact["compiler_patch_sha256"] == "5141ed64fcbd811d1c011fd00b54ef8deba1f061bab3a5d294fc47965bb89d97"
    assert artifact["archive_name"] == "AdrenoMetal-a7xx-global-gep.tar.gz"
    archive = out / artifact["archive_name"]
    assert archive.stat().st_size == artifact["archive_bytes"]
    archive_sha = artifact["archive_sha256"]
    old_cdhash = "b6a8ad052c83d1909c9de72cc55f9edc4ff611d3"
    plugin_cdhash = artifact["plugin_cdhash"]
    compiler_cdhash = artifact["compiler_cdhash"]
    assert re.fullmatch(r"[0-9a-f]{64}", archive_sha)
    assert re.fullmatch(r"[0-9a-f]{40}", plugin_cdhash) and plugin_cdhash != old_cdhash
    assert re.fullmatch(r"[0-9a-f]{40}", compiler_cdhash) and compiler_cdhash != old_compiler_cdhash


def sha(path):
    with path.open("rb") as stream:
        return hashlib.file_digest(stream, "sha256").hexdigest()


def text(run, file):
    return (build / f"yoga-vhe-run{run}" / file).read_text(encoding="ascii")


def emit_constants(values):
    return "".join(f"#define {key} {value}\n" for key, value in values.items())


manifest = json.loads(text(run - 1, "manifest.json"))
assert manifest["guest_image_sha256"] == "db94d8b80eecba174dbcef93d0d8fbcea15a51b677cb5913984cadedc3e752d3"
prior_monitor = {205: "1ef10b2e75bb499482a7cb25cca7c9f7564a584f054ec91539db99c22f31fcac",
                 206: "659abef77cbaced323a4baa1222a65b7951959dc03267443ec3b1da5644debf9",
                 207: "b813332fecbde7ed87dee4d34683ebabf2de5db1507f2c265bab23c89f2a634c",
                 208: "0e08a156be7d76d13d0a25bc4b8de9082c2d661bba0c7ee94f1d06dd655879ee",
                 209: "58961101a3259c1487ff2abb66a482e0db43dda6c1f9fdafce6a2a1c80ff29fd",
                 210: "58961101a3259c1487ff2abb66a482e0db43dda6c1f9fdafce6a2a1c80ff29fd",
                 211: "f3200bba386182ca2e5c6b62350a5a6897b82bb9c8f06706ed50a2411a3b3ce9",
                 212: "900642fb9881fe24c508fb2221cf50827fff57c036e64bd0a4b079912afedd25",
                 213: "d223c494b4c47805f07a5080646877ec71c3db9eb989c3a8973733bc4cb94ec8",
                 214: "3e0f3c57e1b0a153dc5c8ad197c6b4da5425cb8475a63399f317c50e8a24e1d2",
                 215: "8d7d9c4249b28077b37d16ba45ac2c1471bb43991f6e586bf8b420df4aee9e74",
                 216: "8d7d9c4249b28077b37d16ba45ac2c1471bb43991f6e586bf8b420df4aee9e74",
                 217: "8d7d9c4249b28077b37d16ba45ac2c1471bb43991f6e586bf8b420df4aee9e74",
                 218: "a0864459d1e45001374e28166013e09717708863f2440a5168488e3d815a0415",
                 219: "a0864459d1e45001374e28166013e09717708863f2440a5168488e3d815a0415",
                 220: "74ae23dccd4aa3f4168f501ec4311e23718f0f3652464ad347ffb827dacf154e",
                 221: "c9cf3c15507c5561b95f18670d00d248c4fe8cfd8d033abc8308afc9612abb17",
                 222: "c9cf3c15507c5561b95f18670d00d248c4fe8cfd8d033abc8308afc9612abb17",
                  223: "c9cf3c15507c5561b95f18670d00d248c4fe8cfd8d033abc8308afc9612abb17",
                  224: "c9cf3c15507c5561b95f18670d00d248c4fe8cfd8d033abc8308afc9612abb17",
                  225: "c9cf3c15507c5561b95f18670d00d248c4fe8cfd8d033abc8308afc9612abb17",
                  226: "c9cf3c15507c5561b95f18670d00d248c4fe8cfd8d033abc8308afc9612abb17",
                  227: "c9cf3c15507c5561b95f18670d00d248c4fe8cfd8d033abc8308afc9612abb17",
                  228: "c28c237a7d85fb6f605d4f3d25e7c44eb8a44610ab2d4a3ed08f4924b78a6564"}.get(
                     run, "cf171f4b97ce1232c67cbb21c2f214fbe95e7ae8c65739be1068ffbd0abbe621")
assert manifest["monitor_sha256"] == prior_monitor
assert manifest["trust_cache_entries"] == 18375
assert manifest["trust_cache_sha256"] == "6b88077c887eea721ca465d294bee558b58c6e37772032cda72bcfdc82619274"
if run in (209, *range(215, 229)):
    monitor = out / "xnuboot.bin"
    if run in (222, 223, 224, 225, 226):
        # EFI-only trials use the monitor pinned by their predecessor.
        assert manifest["verification_run"] == f"run{run - 1}"
    elif run in (217, 219, 220, 227, 228):
        monitor_pins = json.loads((out / "monitor-pins.json").read_text())
        assert set(monitor_pins) == {"monitor_bytes", "monitor_sha256"}
        assert monitor_pins["monitor_sha256"] != prior_monitor
        manifest.update(monitor_pins)
    else:
        previous = build / f"yoga-vhe-run{run - 1}/xnuboot.bin"
        assert previous.stat().st_size == manifest["monitor_bytes"] and sha(previous) == prior_monitor
        shutil.copyfile(previous, monitor)
    if run not in (222, 223, 224, 225, 226):
        assert monitor.stat().st_size == manifest["monitor_bytes"] and sha(monitor) == manifest["monitor_sha256"]
    if run in range(216, 229):
        install = manifest["a7xx_install"]
        assert install["actions_run"] == 46830430775
        assert install["plugin_cdhash"] == "5d2070eef48690771db7b75c882fc2087ac5f1c2"
        assert install["compiler_cdhash"] == "f009a76d3938d00b88a30efe1444a3dee2fbcf03"
        plugin_cdhash = install["plugin_cdhash"]
        compiler_cdhash = install["compiler_cdhash"]
        old_cdhash = install["previous_plugin_cdhash"]
elif run >= 204:
    plugin_cdhash = manifest["a7xx_install"]["plugin_cdhash"]
    expected_cdhash = ("b6a8ad052c83d1909c9de72cc55f9edc4ff611d3" if run >= 210
                       else "3462b7c65c02ec9c71d80505ef36bb9d4f251ec3")
    assert plugin_cdhash == expected_cdhash
    monitor_pins = json.loads((out / "monitor-pins.json").read_text())
    monitor = out / "xnuboot.bin"
    assert monitor.stat().st_size == monitor_pins["monitor_bytes"]
    assert sha(monitor) == monitor_pins["monitor_sha256"]
    manifest.update(monitor_pins)

window = runpy.run_path(str(root / "Snapintosh/probes/answindow.py"))
block, edge = window["BLOCK"], window["EDGE_BLOCKS"]
disk_blocks = manifest["ans_window_bytes"] // block
tail_lba = disk_blocks - edge
tail_pa = int(manifest["ans_reservation_pa"], 16) + window["WINDOW_TAIL"]
layout = window["layout"](manifest["ans_window_bytes"], 1 << 20, 512 << 20, 513 << 20)
control, data_start, chunk = 16, 17, 230
assert block == 4096 and disk_blocks == 28448768 and edge == 256
assert data_start + chunk <= edge - 5 and layout["container"][1] + 1 == tail_lba
display_probe = None
if run == 227:
    retained_probe_cdhash = manifest.pop("display_probe")["cdhash"]
elif run == 228:
    retained_probe_cdhash = json.loads(text(226, "manifest.json"))["display_probe"]["cdhash"]
if run in (221, 222, 223, 224, 225, 226):
    probe_dir = build / "yoga-vhe-run221"
    display_probe = probe_dir / "display-probe"
    probe_commit = "22facad66f86f9360739f2fb345547df21b23e59"
    probe_sha = "055f8c86267c4d0f814d381e289534b0ee960abcb63962b94fb209113b54eb00"
    probe_cdhash = "c0f4f0dae6341b884b7b71620649ee6984b7b3a0"
    probe_bytes = 55712
    assert (probe_dir / "commit.txt").read_text().strip() == probe_commit
    assert f"CDHash={probe_cdhash}" in (probe_dir / "signing.txt").read_text().splitlines()
    assert display_probe.stat().st_size == probe_bytes and sha(display_probe) == probe_sha
    probe_end = control * block + ((probe_bytes + block - 1) // block) * block
    assert probe_end <= (edge - 5) * block
    manifest["display_probe"] = dict(actions_run=46879943057, commit=probe_commit,
                                    artifact=15600914475, sha256=probe_sha, cdhash=probe_cdhash,
                                    bytes=probe_bytes, lba=tail_lba + control)
base_installer, marker, _ = text(189, "yoga-adrenometal.sh").partition('case "$1" in')
assert marker and '\nverify_data_volume\n' in base_installer
template = text(196, "guest-stage.in.sh")
if run >= 201:
    observer = text(201, "gui-observe.sh")
    if run == 217:
        instrument_first_frame = runpy.run_path(str(out / "gui-observer.py"))["instrument_first_frame"]
        observer = instrument_first_frame(observer)
    if run in (218, 219, 220, 221, 222, 223, 224, 225, 226, 227, 228):
        observer_run = min(219, run)
        observer_module = build / f"yoga-vhe-run{observer_run}/gui-observer.py"
        observer = runpy.run_path(str(observer_module))["instrument_observer"](observer)
    if display_probe is not None:
        configure_probe = runpy.run_path(str(probe_dir / "probe-observer.py"))["configure_probe"]
        observer = configure_probe(observer, tail_lba + control, probe_bytes, probe_sha, probe_cdhash)
    if run in (222, 223, 224, 225, 226, 227, 228):
        console_module = build / "yoga-vhe-run222/console-observer.py"
        configure_console = runpy.run_path(str(console_module))["configure"]
        observer = configure_console(observer, root, run=run, display_probe=display_probe is not None)
    if run in (223, 224, 225, 226):
        verify_module = runpy.run_path(str(out / "probe-observer.py"))
        observer = verify_module["configure"](observer, probe_sha)
        if run == 226:
            watchdog_s = verify_module["WATCHDOG"]
    if run in (227, 228):
        native_module = runpy.run_path(str(out / "gui-observer.py"))
        observer = native_module["configure"](observer)
        watchdog_s = native_module["WATCHDOG"]
    if run >= 202:
        observer = observer.removeprefix("#!/bin/bash\n")
        observer_seconds = 640
        if run == 226:
            observer_seconds = verify_module["OBSERVER_SECONDS"]
        elif run in (227, 228):
            observer_seconds = native_module["OBSERVER_SECONDS"]
        observer_flags = f"#!/bin/bash\nYOGA_OBSERVER_SECONDS={observer_seconds}\nYOGA_COMPILER_CPU=1\n"
        if run in range(216, 229):
            observer_flags += "YOGA_DISPLAY_STATS=1\n"
        observer = observer_flags + observer
elif run == 200:
    observer = text(200, "gui-observe.sh")
else:
    observer = text(195, "gui-observe.in.sh")
    observer = observer.replace('        if (( @RUN@ >= 198 )); then start_metal_probe; fi\n', '')

if observe_installed:
    assert manifest["a7xx_install"]["plugin_cdhash"] == plugin_cdhash
    archive_size = chunks = 0
    check = base_installer.removeprefix("#!/bin/bash\n").replace(
        "plugin_cdhash=042679cdf0cb84f15bce15b776f2b2d3c611247b", f"plugin_cdhash={plugin_cdhash}"
    ).replace(f"compiler_cdhash={old_compiler_cdhash}", f"compiler_cdhash={compiler_cdhash}")
    check += "require_writable_data\nverify_installed\nprintf 'YOGA_A7XX_ALREADY_INSTALLED\\n'"
    script = template.replace("@VERIFY_VOLUME@", check).replace("@OBSERVER@", observer.rstrip("\n"))
else:
    if run in (203, 209, 215):
        assert manifest["a7xx_install"]["plugin_cdhash"] == old_cdhash
    assert sha(archive) == archive_sha
    archive_size = archive.stat().st_size
    chunks = (archive_size + chunk * block - 1) // (chunk * block)
    assert 0 < chunks <= 99
    upgrade = (original / "guest-upgrade.in.sh").read_text(encoding="ascii")
    upgrade = (upgrade.replace("@ARCHIVE_SHA@", archive_sha).replace("@NEW_CDHASH@", plugin_cdhash)
               .replace("@NEW_COMPILER_CDHASH@", compiler_cdhash)
               .replace("@OLD_CDHASH@", old_cdhash).replace("@UPGRADE_RUN@", str(run)))
    installer = base_installer + """if [[ "$1" == check-volume ]]; then
    require_writable_data
    printf 'YOGA_A7XX_VOLUME_OK %s %s\n' "$data_device" "$expected_uuid"
    exit 0
fi
[[ "$1" == install ]]
shift
""" + upgrade
    receiver = text(189, "receive-a7xx.sh").replace("@INSTALLER@", installer.rstrip("\n"))
    _, marker, observe_stage = template.partition("\ndata=/System/Volumes/Data\n")
    assert marker and "\nYOGA_GUI_OBSERVER\n" not in observer
    observe_stage = marker + observe_stage.replace("@OBSERVER@", observer.rstrip("\n"))
    script = (f"archive_bytes={archive_size}\nchunk_bytes={chunk * block}\n"
              f"control_lba={tail_lba + control}\ndata_lba={tail_lba + data_start}\n"
              + receiver + "\nphase=observer\n" + observe_stage)
script = script.replace("@RUN@", str(run)).rstrip("\n")
script_path = out / "guest-stage.sh"
script_path.write_text(script, encoding="ascii")
subprocess.run(["bash", "-n", script_path], check=True)
assert 0 < len(script) <= control * block
script_blocks = (len(script) + block - 1) // block
script_sha = sha(script_path)
stage_arguments = " gui-stage check-volume" if observe_installed else ""
command = (
    f's=$(/bin/dd if=/dev/rdisk0 bs={block} skip={tail_lba} count={script_blocks} 2>/dev/null'
    r''' | /usr/bin/tr -d '\000'); h=$(printf %s "$s" | /usr/bin/shasum -a 256); '''
    f'''if [ "${{h%% *}}" = {script_sha} ]; then /bin/bash -c "$s"{stage_arguments} && exit; '''
    r'''else printf 'YOGA_A7XX_%s\n' BOOTSTRAP_FAIL; fi''' + "\r"
)
assert len(command) <= 512
subprocess.run(["bash", "-n", "-c", command.rstrip("\r")], check=True)
pins = {
    "YOGA_METAL_SCRIPT_BYTES": len(script),
    "YOGA_METAL_ARCHIVE_BYTES": archive_size,
    "YOGA_METAL_CHUNKS": chunks,
    "YOGA_METAL_CHUNK_BYTES": chunk * block if chunks else 0,
    "YOGA_METAL_CONTROL_BYTES": control * block,
    "YOGA_METAL_DATA_BYTES": (data_start if chunks else script_blocks) * block,
    "YOGA_METAL_BOOTSTRAP": json.dumps(command),
    "YOGA_METAL_DISK_BLOCKS": disk_blocks,
    "YOGA_METAL_TAIL_LBA": tail_lba,
    "YOGA_METAL_TAIL_PA": f"0x{tail_pa:x}ULL",
}
if display_probe is not None:
    pins.update(YOGA_DISPLAY_PROBE_BYTES=probe_bytes, YOGA_DISPLAY_PROBE_OFFSET=control * block,
                YOGA_METAL_DATA_BYTES=probe_end)
if observe_installed:
    pins.update(YOGA_METAL_SUCCESS_TAG='"YOGA_GUI_STAGED"',
                YOGA_METAL_FAILURE_TAG='"YOGA_GUI_STAGE_FAILED"',
                YOGA_METAL_BOOTSTRAP_FAILURE_TAG='"YOGA_A7XX_BOOTSTRAP_FAIL"')

layout_c = (root / "Snapintosh/probes/xnuboot/report_layout.c").read_text()
assert ("struct device_model models[DEVICE_MODEL_MAX];\n"
        "    uint64_t clock_host_hz, clock_guest_hz;\n"
        "    uint64_t const_begin, const_end;") in layout_c
# The UEFI loader already pins model_count to word 90 in this ABI.
trust_word = 90 + 1 + 128 * 8 + 4


def byte_array(value):
    return "{" + ", ".join(f"0x{byte:02x}" for byte in value) + "}"


entry = runpy.run_path(str(root / "Snapintosh/probes/trustcache.py"))["entry"]
old_rows = json.loads((build / "yoga-drivers-a7xx/gpu-trust-a7xx.json").read_text())
assert len(old_rows) == 2
old = ", ".join(byte_array(entry(bytes.fromhex(row["cdhash"]), category=row["category"])) for row in old_rows)
trust_pins = emit_constants({
    "YOGA_TRUST_PARAM_WORD": trust_word,
    "YOGA_TRUST_PARAMS_PA": manifest["params_pa"] + "ULL",
    "YOGA_TRUST_BASE_COUNT": manifest["trust_cache_entries"],
})
trust_pins += (
    f'static const uint8_t yoga_trust_base_sha[32] = {byte_array(bytes.fromhex(manifest["trust_cache_sha256"]))};\n'
    f'static const uint8_t yoga_trust_old[2][24] = {{{old}}};\n'
)
if run in range(215, 229):
    # Retain the predecessor plugin so that the existing compiler and plugin still load after rollback.
    extra_cdhash = probe_cdhash if display_probe is not None else old_cdhash
    if run in (227, 228):
        extra_cdhash = retained_probe_cdhash
    hashes = sorted({extra_cdhash, plugin_cdhash, compiler_cdhash})
    assert len(hashes) == 3 and not set(hashes) & {row["cdhash"] for row in old_rows}
    rows = b"".join(entry(bytes.fromhex(cdhash)) for cdhash in hashes)
    trust_pins += '#define YOGA_TRUST_ADDITIONS 3\n'
    trust_pins += f'static const uint8_t yoga_trust_next[3 * 24] = {byte_array(rows)};\n'
else:
    trust_pins += f'static const uint8_t yoga_trust_next[24] = {byte_array(entry(bytes.fromhex(plugin_cdhash)))};\n'

source = ast.parse(text(185, "build-run185.py"))
defines, = [ast.literal_eval(node.value) for node in ast.walk(source)
            if isinstance(node, ast.Assign) and any(
                isinstance(target, ast.Name) and target.id == "defines" for target in node.targets)]
defines.remove("SNAPBOOT_SKIP_GUEST_SHA=1")
defines.remove("SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=540")
defines += [
    f"SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS={watchdog_s}",
    "SNAPBOOT_YOGA_THERMAL_PROFILE=1", "SNAPBOOT_YOGA_SINGLE_USER_PROBE=1",
    "SNAPBOOT_YOGA_METAL_INSTALL=1", "SNAPBOOT_YOGA_METAL_UPGRADE=1",
    "SNAPBOOT_YOGA_BUFFERED_IMAGE=1", f'SNAPBOOT_YOGA_SINGLE_USER_ARGS=" -s snapdiag={run}"',
    f"SNAPBOOT_YOGA_EARLY_STOP_WORD={json.loads(text(187, 'manifest.json'))['single_user_probe']['early_stop_word']}",
]
if run >= 206:
    cache_bytes = 8 << 20
    defines.append(f"SNAPBOOT_YOGA_IMAGE_CACHE_BYTES={cache_bytes}")
    manifest["image_io_profile"].update(buffer_capacity=cache_bytes, buffer_fallback_capacity=4 << 20)
if run in range(217, 229):
    defines += ["SNAPBOOT_YOGA_LAYOUT_PROFILE=1", "SNAPBOOT_YOGA_DVFS_PROFILE=1"]
if run in (222, 223, 224, 225, 226, 227, 228):
    defines += ["SNAPBOOT_YOGA_USB_CONSOLE=1", "Q1N1_YOGA_CDC=1"]
    manifest["usb_console"] = {"port": "left-front", "protocol": "cdc-acm", "serial": "YOGA-SNAPBOOT-CDC",
                               "requires_firmware_device_role": True, "console_input": "after guest shell marker"}
    if run in (224, 225, 226, 227, 228):
        defines.append("SNAPBOOT_YOGA_USB_ROLE_RETRY=1")
        manifest["usb_console"].update(role_retry_seconds=90, role_retry_interval_seconds=1)
    if run in (226, 227, 228):
        defines.append("SNAPBOOT_YOGA_USB_ROLE_TRACE=1")
        manifest["usb_console"]["role_trace_record"] = "YOGAROL1"
    if run in (227, 228):
        usb_role_seconds = native_module["USB_ROLE_SECONDS"]
        defines.append(f"SNAPBOOT_YOGA_USB_ROLE_RETRY_SECONDS={usb_role_seconds}")
        manifest["usb_console"]["role_retry_seconds"] = usb_role_seconds
    if run == 228:
        defines.append("SNAPBOOT_YOGA_FW_PREFLIGHT=1")


def payload(section):
    assembly = (f"{section}\n.balign 16\n.globl yoga_metal_script\nyoga_metal_script:\n"
                f".incbin {json.dumps(str(script_path), ensure_ascii=False)}\n")
    if chunks:
        assembly += (".balign 16\n.globl yoga_metal_archive\nyoga_metal_archive:\n"
                     f".incbin {json.dumps(str(archive), ensure_ascii=False)}\n")
    if display_probe is not None:
        assembly += (".balign 16\n.globl yoga_display_probe\nyoga_display_probe:\n"
                     f".incbin {json.dumps(str(display_probe), ensure_ascii=False)}\n")
    return assembly


efi = out / "snapboot-boot-yoga.efi"
with TemporaryDirectory(dir=out) as work:
    scratch = Path(work)
    (scratch / "yoga-metal-pins.h").write_text(emit_constants(pins))
    (scratch / "yoga-metal-trust-pins.h").write_text(trust_pins)
    host_flags = [llvm / "clang", "-O1", "-g", "-Wall", "-Wextra", "-Werror",
                  "-fsanitize=address,undefined", "-I", scratch, "-I", uefi]
    test = scratch / "test-stage"
    if display_probe is not None:
        host = scratch / "payload-host.S"
        host.write_text(payload(".section .rodata") + '.section .note.GNU-stack,"",%progbits\n')
        subprocess.run([llvm / "clang", "-static", "-O2", "-Wall", "-Wextra", "-Werror",
                        "-I", scratch, "-I", uefi, probe_dir / "test-probe-transport.c", host, "-o", test], check=True)
        subprocess.run(["qemu-aarch64", test], check=True)
    if chunks:
        host = scratch / "payload-host.S"
        host.write_text(payload(".section .rodata") + '.section .note.GNU-stack,"",%progbits\n')
        subprocess.run([*host_flags, build / "yoga-vhe-run188/test-metal-stage.c", host, "-o", test], check=True)
        recovered = scratch / "round-trip.tar.gz"
        subprocess.run([test, recovered], check=True)
        assert sha(recovered) == archive_sha
        if run == 215:
            qemu_test = scratch / "test-stage-qemu"
            stage_source = build / "yoga-vhe-run188/test-metal-stage.c"
            subprocess.run([llvm / "clang", "-static", "-O2", "-Wall", "-Wextra", "-Werror",
                            "-I", scratch, "-I", uefi, stage_source, host, "-o", qemu_test], check=True)
            qemu_archive = scratch / "round-trip-qemu.tar.gz"
            subprocess.run(["qemu-aarch64", qemu_test, qemu_archive], check=True)
            assert sha(qemu_archive) == archive_sha
            print("PASS ARM64 QEMU signed archive transport and SHA-256 round trip", flush=True)
    subprocess.run([*host_flags, original / "test-metal-trust.c", uefi / "sha256.c", "-o", test], check=True)
    subprocess.run([test], check=True)

    write_pins = runpy.run_path(str(root / "q1n1/tools/build-snapboot-check.py"))["write_pins"]
    write_pins(manifest, scratch / "snapboot-pins.h", allow_ramdisk=True)
    assembly = scratch / "payload.S"
    assembly.write_text(payload('.section .rdata,"dr"'))
    common = [llvm / "clang", "--target=aarch64-pc-windows-msvc", "-O2", "-ffreestanding",
              "-fno-builtin", "-fno-stack-protector", "-fshort-wchar", "-mgeneral-regs-only",
              "-Wall", "-Wextra", "-Werror", "-I", scratch, *(f"-D{item}" for item in defines)]
    objects = []
    units = ["snapboot-boot", "sha256", "fbcon", "xhci", "usb-msc-log"]
    if run in (222, 223, 224, 225, 226, 227, 228):
        units.extend(["qcom-dwc3", "yoga-usb-console"])
    for source in [assembly, *(uefi / f"{name}.c" for name in units)]:
        obj = scratch / f"{source.stem}.obj"
        subprocess.run([*common, "-c", source, "-o", obj], check=True)
        objects.append(obj)
    subprocess.run([llvm / "lld-link", "/subsystem:efi_application", "/entry:efi_main", "/nodefaultlib",
                    "/machine:arm64", "/dynamicbase", "/timestamp:0", f"/out:{efi}", *objects], check=True)

manifest["loader_bytes"] = efi.stat().st_size
manifest["loader_sha256"] = sha(efi)
manifest["verification_run"] = f"run{run}"
manifest["loader_source"] = f"yoga-vhe-run{run}/snapboot-boot-yoga.efi"
if observe_installed:
    manifest["a7xx_install"].update(archive_bytes=0, chunks=0)
else:
    manifest["a7xx_install"] = {"archive_sha256": archive_sha, "archive_bytes": archive_size,
                                "plugin_cdhash": plugin_cdhash, "chunks": chunks}
    if run in (209, 215):
        manifest["a7xx_install"].update(actions_run=artifact["run_id"], commit_sha=artifact["commit_sha"],
                                       previous_plugin_cdhash=old_cdhash, compiler_cdhash=compiler_cdhash)
manifest["image_io_profile"]["guest_sha_enabled"] = True
manifest["guest_time_budget_seconds"] = watchdog_s
manifest["gui_probe"].update(script_sha256=script_sha, watchdog_s=watchdog_s,
                             report=f"/Library/Logs/SnapintoshGUIProbe{run}.txt")
if run in (223, 224, 225, 226):
    manifest["usb_console"]["snaplog_record"] = "YOGACDC2"
    manifest["display_probe"].update(prepare_at_seconds=390, verify_deadline_seconds=65,
                                     launch_at_seconds=520)
if run in (224, 225, 226):
    manifest["display_probe"].update(capture_result_json=True, last_panel_sample_after_probe=True)
if run in (225, 226):
    manifest["display_probe"].update(prepare_at_seconds=verify_module["PREPARE_AT"],
                                     prepare_budget_seconds=verify_module["PREPARE_BUDGET"],
                                     minimum_prepare_budget_seconds=verify_module["MIN_PREPARE_BUDGET"],
                                     verified_result_committed=True)
if run in (227, 228):
    manifest["usb_console"]["snaplog_record"] = "YOGACDC2"
    manifest["gui_probe"].pop("windowserver_sample_at_seconds", None)
    manifest["gui_probe"].update(observer_seconds=observer_seconds, native_presentation_only=True,
                                 network_sample_targets=native_module["NETWORK_SAMPLES"],
                                 display_sample_targets=native_module["DISPLAY_SAMPLES"], network_configured=False)
    manifest["monitor_step_rearm_writes"] = "changed_registers_only"
if run == 228:
    manifest["yoga_firmware_preflight"] = dict(snaplog_record="YOGAFW01", extra_ram_bytes=1 << 30,
                                               usb_protocol_inventory_only=True)
    manifest["monitor_service_detail"] = False
if run == 226:
    manifest["gui_probe"].update(observer_seconds=observer_seconds, windowserver_sample_at_seconds=verify_module["STACK_AT"])
    manifest["display_probe"]["launch_at_seconds"] = verify_module["LAUNCH_AT"]
(out / "manifest.json").write_text(json.dumps(manifest, indent=2) + "\n")
print(f"PASS {chunks} chunks and ARM64 EFI link, {manifest['loader_bytes']} bytes")
print(f"SHA-256 {manifest['loader_sha256']}")
