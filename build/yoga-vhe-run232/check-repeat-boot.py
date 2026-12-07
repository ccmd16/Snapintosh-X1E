from pathlib import Path
import shlex
import subprocess
from tempfile import TemporaryDirectory

stage = Path("guest-stage.sh").read_text()
region = stage.split("boot_stamp=$(/usr/sbin/sysctl -n kern.boottime)\n", 1)[1].split("stage_dir=", 1)[0]
with TemporaryDirectory(dir=".") as temp:
    root = Path(temp).resolve()
    (root / "Library" / "Logs").mkdir(parents=True)
    code = 'set -eu\nfail() { exit 64; }\n' + \
           'data=' + shlex.quote(str(root)) + '\nlogs=$data/Library/Logs\nboot_stamp=$1\n' + \
           region + 'printf "%s\n" "$2" >"$report"\nprintf "%s\n" "$report"\n'
    def simulate(stamp, content):
        return subprocess.run(["bash", "-c", code, "_", stamp, content], text=True, capture_output=True)
    old = simulate("{ sec = 1796309980, usec = 205871 } Thu", "old-probe")
    new = simulate("{ sec = 1796313774, usec = 2 } Fri", "new-probe")
    assert old.returncode == new.returncode == 0, (old, new)
    old_file, new_file = Path(old.stdout.strip()), Path(new.stdout.strip())
    assert old_file != new_file
    assert simulate("{ sec = 1796313774, usec = 2 } Fri", "duplicate").returncode != 0
    assert simulate("malformed", "bad").returncode != 0
    assert old_file.read_text() == "old-probe\n" and new_file.read_text() == "new-probe\n"
print("PASS two distinct boots preserve both reports; duplicate and malformed timestamps are rejected")