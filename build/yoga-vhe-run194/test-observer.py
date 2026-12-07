"""Exercise the observer with a blocked flush and unavailable guest tools."""
from pathlib import Path
import shlex
import subprocess
from tempfile import TemporaryDirectory


source = Path(__file__).with_name("gui-observe.in.sh").read_text()
with TemporaryDirectory() as tmp:
    root = Path(tmp)
    state = shlex.quote(str(root / "launchctl-called"))
    tools = {
        "launchctl": f"""if [ ! -f {state} ]; then
    touch {state}
    exec /bin/sleep 4
fi
printf '\\tstate = running\\n\\tpid = 206\\n\\truns = 1\\n'
""",
        "ps": 'printf "206 /System/Library/PrivateFrameworks/SkyLight.framework/Resources/WindowServer\\n"\n',
        "vmmap": "exec /bin/sleep 4\n",
        "lsof": 'printf "/Library/GPUBundles/AdrenoMetal.bundle/Contents/MacOS/AdrenoMetal\\n"\n',
        "ioreg": 'printf "AdrenoX2 <class AdrenoX2>\\n"\n',
        "sync": "exec /bin/sleep 4\n",
    }
    for name, body in tools.items():
        path = root / name
        path.write_text("#!/bin/sh\n" + body)
        path.chmod(0o700)

    body = source.replace("PATH=/usr/bin", f"PATH={shlex.quote(tmp)}:/usr/bin")
    body = body.replace("/System/Volumes/Data/Library/Logs/.snapdiag194.", f"{tmp}/work.")
    body = body.replace("/bin/sync", shlex.quote(str(root / "sync")))
    body = body.replace("sleep 1\n", "sleep 0.05\n").replace("sleep 10", "sleep 0.05")
    body = body.replace("sample<=40", "sample<=3").replace("sample == 40", "sample == 3")
    report = root / "report"
    subprocess.run(["bash", "-c", body, "gui-observer", report], check=True, timeout=3,
                   stdin=subprocess.DEVNULL, stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)
    result = report.read_text()
    for marker in ("name=launchctl rc=124", "name=vmmap rc=124", "YOGA_GUI_TICK sample=3",
                   "YOGA_GUI_MAP tool=lsof pid=206 match=yes", "YOGA_GUI_COMPLETE"):
        assert marker in result, result

print("PASS sampling continues after launchctl and vmmap timeouts and a blocked flush")
