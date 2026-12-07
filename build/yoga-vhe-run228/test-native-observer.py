#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Exercise the generated native-only observer with controlled interface data."""

import os
from pathlib import Path
import shlex
import subprocess
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
shebang = "#!/bin/bash\nYOGA_OBSERVER_SECONDS=620\n"


def main():
    staged = (HERE / "guest-stage.sh").read_text()
    assert staged.count(shebang) == 1
    observer = shebang + staged.split(shebang, 1)[1].split("\nYOGA_GUI_OBSERVER\n", 1)[0]
    assert "probe-verified" not in observer and "SnapintoshDisplayProbe" not in observer
    with TemporaryDirectory() as directory:
        work = Path(directory)

        def stub(name, body):
            path = work / name
            path.write_text("#!/bin/sh\n" + body + "\n")
            path.chmod(0o700)
            return str(path)

        interfaces = stub("ifconfig", """test "$1" = '-a' || exit 1
cat <<'IFCONFIG'
lo0: flags=8049<UP,LOOPBACK,RUNNING,MULTICAST> mtu 16384
    inet 127.0.0.1 netmask 0xff000000
    inet6 ::1 prefixlen 128
en0: flags=8863<UP,BROADCAST,RUNNING,SIMPLEX,MULTICAST> mtu 1500
    status: inactive
en3: flags=8863<UP,BROADCAST,RUNNING,SIMPLEX,MULTICAST> mtu 1500
    inet 192.0.2.4 netmask 0xffffff00
    inet6 2001:db8::4 prefixlen 64
    status: active
IFCONFIG""")
        registry = stub("ioreg", """cat <<'REGISTRY'
+-o AdrenoDisplay <class AdrenoDisplay, id 0x1, registered, matched, active, busy 0>
    "AdrenoScanoutPhysical" = 4096
    "IOFBCurrentDisplayMode" = 1
    "AdrenoDisplayStats" = {"Presents"=2, "Drops"=0, "CopyErrors"=0}
REGISTRY""")
        launchctl = stub("launchctl", "exit 0")
        sync = stub("sync", "exit 0")
        sysctl = stub("sysctl", "printf 'kern.boottime: { sec = 1, usec = 0 }\\n'")
        stub("log", "exit 0")
        script = (observer.replace("export PATH=/usr/bin", f"export PATH={shlex.quote(directory)}:/usr/bin")
                  .replace("/sbin/ifconfig", interfaces)
                  .replace("/usr/sbin/sysctl", sysctl)
                  .replace("/bin/launchctl", launchctl)
                  .replace("/bin/sync", sync)
                  .replace("net_targets=(70 410)", "net_targets=(400 401)")
                  .replace("display_targets=(300 440 550)", "display_targets=(400 401 402)")
                  .replace("while (( SECONDS < observer_seconds )); do",
                           "SECONDS=400\nwhile (( SECONDS < 404 )); do")
                  .replace("/bin/sleep 8", "/bin/sleep 0.10"))
        worker = work / "observer.sh"
        worker.write_text(script)
        report = work / "report.txt"
        result = subprocess.run(["bash", worker, report], cwd=HERE,
                                capture_output=True, text=True, timeout=15, env=os.environ)
        text = report.read_text()
        assert result.returncode == 0 and "YOGA_GUI_COMPLETE" in text, (text, result.stderr)
        assert "YOGA_GUI_NATIVE_ONLY" in text and text.count("Presents=2") == 3, text
        assert text.count("IOFBCurrentDisplayMode=1") == 3, text
        for index in (1, 2):
            assert f"YOGA_NET_SAMPLE sample={index} rc=0" in text, text
            assert f"sample={index} name=en0 link=inactive ipv4=none ipv6=none" in text, text
            assert f"sample={index} name=en3 link=active ipv4=192.0.2.4 ipv6=2001:db8::4" in text, text
        assert "127.0.0.1" not in text and "YOGA_GUI_PROBE_START" not in text, text
        print("PASS native presentation reports and inactive/active interface sampling")


if __name__ == "__main__":
    main()
