#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Exercise helper control flow on Linux, with the real small C source."""

import io
import os
from pathlib import Path
import queue
import runpy
import subprocess
import sys
from tempfile import TemporaryDirectory


here = Path(__file__).resolve().parent
compile_probe = (here / "guest-compile-smoke.sh").read_text()
launcher = sys.argv[1:] or ["bash"]

with TemporaryDirectory() as directory:
    root = Path(directory)
    sdk = root / "sdk/usr/include"
    sdk.mkdir(parents=True)
    (sdk / "stdio.h").touch()
    xcrun = root / "xcrun"
    xcrun.write_text('''#!/bin/sh
if [ "$1 $2" = "--find clang" ]; then
    test "$CASE" != no_clang || exit 1
    printf '%s/clang\n' "$ROOT"
else
    test "$CASE" != no_sdk || exit 1
    printf '%s/sdk\n' "$ROOT"
fi
''')
    clang = root / "clang"
    clang.write_text('''#!/bin/sh
test "$1" = -isysroot || exit 61
shift 2
if [ "$CASE" = compile_fail ]; then exit 9; fi
if [ "$CASE" = exec_fail ]; then
    for output do :; done
    printf '#!/bin/sh\nexit 7\n' >"$output"
    chmod +x "$output"
    exit 0
fi
exec /usr/bin/cc "$@"
''')
    for command in (xcrun, clang):
        command.chmod(0o700)
    script = compile_probe.replace("/usr/bin/xcrun", str(xcrun)) + '\nyoga_compile_smoke "$ROOT"\n'
    for case, rc, status in [("no_clang", 2, "NO_CLANG"), ("no_sdk", 3, "NO_SDK"),
                             ("compile_fail", 4, "COMPILE_FAILED"), ("exec_fail", 5, "EXEC_FAILED"),
                             ("ok", 0, "PASS")]:
        result = subprocess.run([*launcher, "-c", script], timeout=15, capture_output=True, text=True,
                                env={**os.environ, "CASE": case, "ROOT": directory})
        assert result.returncode == rc and f"YOGA_CC status={status}" in result.stdout, (case, result)
    print("PASS compile helper: missing tool, missing SDK, compile and exec failures, real C compile and run on Linux")


class Replay:
    def __init__(self):
        self.replies = iter((b"boot\r\n", b"YOGA_USB_SHELL_", b"READY\r\n", b"reply\r\n"))
        self.sent = []

    def read(self, _limit):
        return next(self.replies)

    def write(self, data):
        self.sent.append(data)
        return len(data)


connect_console = runpy.run_path(str(here.parents[1] / "tools/yoga-usb-console.py"))["connect_console"]
port = Replay()
commands, log, display = queue.Queue(), io.BytesIO(), io.BytesIO()
for line in ("before-shell", "partial-marker", "printf 'hello\\n'"):
    commands.put(line)
try:
    connect_console(port, display, log, commands)
except StopIteration:
    pass
assert port.sent == [b"printf 'hello\\n'\r"], port.sent
assert log.getvalue() == display.getvalue() == b"boot\r\nYOGA_USB_SHELL_READY\r\nreply\r\n"
print("PASS host client saves bytes and sends commands after a split shell-ready marker")
