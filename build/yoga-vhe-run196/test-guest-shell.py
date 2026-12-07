"""Exercise the generated observer handoff with the guest's Bash version."""
from pathlib import Path
import shlex
import subprocess
import sys
from tempfile import TemporaryDirectory
import time


shell = Path(sys.argv[1]).resolve(strict=True)
directory = Path(__file__).resolve().parent
run = int(sys.argv[2]) if len(sys.argv) > 2 else 196
test_directory = directory.parent / f"yoga-vhe-run{run}"
version = subprocess.check_output([shell, "--version"], text=True).splitlines()[0]
assert "version 3.2." in version, version
old_stage = directory.parent / "yoga-vhe-run195/guest-stage.sh"
old = subprocess.run([shell, "-n", old_stage], capture_output=True, text=True)
if old.returncode == 0:
    original = old_stage.read_text()
    start = original.index("\nobserver=$(/bin/cat")
    end = original.index("\n(\n    trap '' HUP", start)
    old = subprocess.run([shell, "-c", original[start:end]], capture_output=True, text=True)
assert old.returncode and "unexpected token" in old.stderr, old
print(f"PASS run195 syntax failure reproduced on {version}")

stage = test_directory / "guest-stage.sh"
subprocess.run([shell, "-n", stage], check=True)
body = stage.read_text()
begin = body.index("\ndata=/System/Volumes/Data\nlogs=$data/Library/Logs\n")
with TemporaryDirectory() as path:
    tmp = Path(path)
    data = tmp / "Data"
    logs = data / "Library" / "Logs"
    logs.mkdir(parents=True)
    mocks = {
        "launchctl": r"""printf '\tstate = running\n\tpid = 217\n\truns = 1\n'""",
        "lsof": r"""printf 'n/Library/GPUBundles/AdrenoMetal.bundle/Contents/MacOS/AdrenoMetal\n'""",
        "ioreg": r"""case "$*" in
  *' -c AdrenoAcceleratorX2') printf '<class AdrenoAcceleratorX2>\n"MetalPluginName" = "AdrenoMetal"\n' ;;
  *) exit 9 ;;
esac""",
        "sync": "exit 0",
        "log": r"""printf 'WindowServer[217] sample termination detail\n'""",
        "osascript": r"""grep -q 'MTLCreateSystemDefaultDevice' || exit 8
printf 'YOGA_METAL_PREFLIGHT {"ok":true}\nYOGA_METAL_DEFAULT {"name":"Adreno"}\nYOGA_METAL_LOAD {"ok":true}\n'""",
    }
    if run >= 201:
        first = shlex.quote(str(tmp / "log-first"))
        mocks["log"] = f"""if [ ! -e {first} ]; then
    : > {first}
    printf 'Timestamp               Ty Process[PID:TID]\\n'
    exit 0
fi
printf 'WindowServer[217] sample termination detail\\n'
exec sleep 10
"""
    if run >= 202:
        mocks["ps"] = r"""printf ' 217 R  0:02.50 /System/Library/WindowServer\n 991 S  0:00.75 MTLCompilerService\n   1 Ss 0:00.03 launchd\n'"""
    if run == 216:
        mocks["ioreg"] = """test "$*" = '-r -c AdrenoDisplay -d 1 -l -w 0' || exit 9
printf '%s\\n' '    "AdrenoDisplayStats" = {"CopyTimed"=2,"Presents"=3,"CopyErrors"=0,"PublishedBytes"=8294400,"ConsoleDisabled"=Yes}'
"""
    if run in (218, 219, 220, 221, 222):
        mocks["sysctl"] = "printf 'hw.memsize: 28991029248\\nhw.logicalcpu: 12\\n'"
    for name, commands in mocks.items():
        program = tmp / name
        program.write_text("#!/bin/sh\n" + commands + "\n")
        program.chmod(0o700)
    handoff = "set -Eeuo pipefail\numask 077\n" + body[begin:]
    handoff = handoff.replace("/System/Volumes/Data", str(data))
    handoff = handoff.replace("exec /bin/bash", f"exec {shlex.quote(str(shell))}")
    handoff = handoff.replace("PATH=/usr/bin", f"PATH={shlex.quote(path)}:/usr/bin")
    handoff = handoff.replace("/bin/sync", shlex.quote(str(tmp / "sync")))
    handoff = handoff.replace("sleep 1\n", "sleep 0.05\n").replace("sleep 8", "sleep 0.05")
    handoff = handoff.replace("sleep 45", "sleep 0.05")
    if run >= 201:
        handoff = handoff.replace("SECONDS < 520", "SECONDS < 2")
        handoff = handoff.replace("SECONDS < observer_seconds", "SECONDS < 2")
        handoff = handoff.replace("next_checkpoint=300", "next_checkpoint=0")
        handoff = handoff.replace("/bin/sleep 8", "/bin/sleep 0.05")
    if run >= 202:
        handoff = handoff.replace("next_cpu_sample=430", "next_cpu_sample=0")
    if run == 216:
        handoff = handoff.replace("next_display_sample=520", "next_display_sample=0")
    if run in (218, 219, 220, 221, 222):
        handoff = handoff.replace("next_checkpoint=220", "next_checkpoint=0")
        handoff = handoff.replace("/usr/sbin/sysctl", shlex.quote(str(tmp / "sysctl")))
    if run == 222:
        handoff = handoff.replace("SECONDS >= 20 &&", "SECONDS >= 0 &&")
        handoff = handoff.replace("SECONDS >= 430 &&", "SECONDS >= 0 &&")
        handoff = handoff.replace("/bin/launchctl bootstrap", f"{shlex.quote(str(tmp / 'launchctl'))} bootstrap")
        handoff = handoff.replace("/usr/bin/xcrun", "/bin/false")
    handoff = handoff.replace("sample<=40", "sample<=4").replace("sample == 40", "sample == 4")
    process = subprocess.run([shell, "-c", handoff], capture_output=True, text=True, timeout=4)
    assert process.returncode == 0 and process.stdout.strip() == "YOGA_GUI_STAGED", (
        process.returncode, process.stdout, process.stderr
    )
    assert not list(logs.glob(f".snapdiag{run}-launch.*"))
    report = logs / f"SnapintoshGUIProbe{run}.txt"
    complete = "YOGA_GUI_STREAM_EXIT rc=0" if run == 200 else "YOGA_GUI_COMPLETE"
    for _ in range(120 if run >= 201 else 60):
        result = report.read_text()
        if complete in result:
            break
        time.sleep(0.025)
    assert "YOGA_GUI_READY" in result and complete in result, result
    if run >= 201:
        assert "YOGA_GUI_STREAM_EXIT rc=0" in result and "attempt=2" in result, result
        assert "YOGA_GUI_LAUNCHCTL rc=0" in result and "pid = 217" in result, result
        print("PASS empty stream with exit code 0 reconnects and captures WindowServer")
    if run >= 202:
        assert "YOGA_GUI_PROCESS name=WindowServer pid=217 state=R cpu=0:02.50" in result, result
        assert "YOGA_GUI_PROCESS name=MTLCompilerService pid=991 state=S cpu=0:00.75" in result, result
        assert "name=launchd" not in result, result
        print("PASS WindowServer and Metal compiler CPU samples")
    if run == 216:
        assert "YOGA_GUI_DISPLAY rc=0" in result, result
        assert "YOGA_GUI_PANEL Presents=3 CopyErrors=0 CopyTimed=2 PublishedBytes=8294400 ConsoleDisabled=Yes" in result, result
        print("PASS bounded AdrenoDisplay sample records presentation and scanout copy counters")
    if run in (218, 219, 220, 221, 222):
        assert "YOGA_GUI_LOOP_START" in result, result
        assert "YOGA_GUI_GUEST mem_bytes=28991029248 logicalcpus=12" in result, result
    if run == 222:
        assert "YOGA_USB_SHELL_JOB status=LOADED" in result, result
        assert "YOGA_CC status=NO_CLANG" in result and "YOGA_CC exit=2" in result, result
        print("PASS run222 console staging and compile preflight run alongside the GUI observer")
    if run < 200:
        assert "YOGA_GUI_MAP pid=217 rc=0 match=yes" in result, result
    if run >= 197:
        if run < 200:
            assert '<class AdrenoAcceleratorX2>' in result, result
        stream = (logs / f"SnapintoshGUIProbe{run}-WindowServer.txt").read_text()
        assert stream.startswith("YOGA_GUI_STREAM_BEGIN ") and "WindowServer[217] sample" in stream
    if 198 <= run < 200:
        metal = (logs / f"SnapintoshGUIProbe{run}-Metal.txt").read_text()
        assert metal.startswith("YOGA_METAL_PROBE_BEGIN ") and 'YOGA_METAL_DEFAULT {"name":"Adreno"}' in metal
print("PASS Bash 3.2 parses the full stage and the detached observer completes after staging cleanup")
