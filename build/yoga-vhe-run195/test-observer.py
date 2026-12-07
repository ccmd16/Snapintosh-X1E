"""Verify that a delayed mapping check runs alongside WindowServer sampling."""
from pathlib import Path
import shlex
import subprocess
from tempfile import TemporaryDirectory


source = Path(__file__).with_name("gui-observe.in.sh").read_text().replace("@RUN@", "195")
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    tools = {
        "launchctl": r"""printf '\tstate = running\n\tpid = 217\n\truns = 1\n'""",
        "lsof": r"""/bin/sleep 0.35
printf 'n/Library/GPUBundles/AdrenoMetal.bundle/Contents/MacOS/AdrenoMetal\n'""",
        "ioreg": r"""printf '<class AdrenoX2>\n"MetalPluginName" = "AdrenoMetal"\n'""",
        "sync": "exec /bin/sleep 3",
        "vmmap": "exit 98",
    }
    for name, commands in tools.items():
        program = root / name
        program.write_text("#!/bin/sh\n" + commands + "\n")
        program.chmod(0o700)
    (root / "adreno-WindowServer-217.log").write_text("open pid 217 WindowServer wall 1234\n")
    script = source.replace("PATH=/usr/bin", f"PATH={shlex.quote(tmp)}:/usr/bin")
    script = script.replace("/System/Volumes/Data/Library/Logs/.snapdiag195.", f"{tmp}/work.")
    script = script.replace("/private/var/tmp/", f"{tmp}/")
    script = script.replace("/bin/sync", shlex.quote(str(root / "sync")))
    script = script.replace("sleep 1\n", "sleep 0.04\n").replace("sleep 8", "sleep 0.08")
    script = script.replace("sample<=40", "sample<=8").replace("sample == 40", "sample == 8")
    report = root / "report"
    subprocess.run(["bash", "-c", script, "gui-observer", report], check=True, timeout=3,
                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    text = report.read_text()
    start = text.index("YOGA_GUI_MAP_START pid=217")
    next_sample = text.index("YOGA_GUI_TICK sample=2")
    result = text.index("YOGA_GUI_MAP pid=217 rc=0 match=yes")
    assert start < next_sample < result, text
    assert "YOGA_GUI_ADRENO_LOG pid=217 first=open pid 217 WindowServer" in text, text
    assert "YOGA_GUI_COMPLETE" in text and "vmmap" not in text, text

print("PASS delayed lsof does not stop sampling; PID-scoped Adreno and registry evidence captured")
