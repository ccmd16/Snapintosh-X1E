#!/usr/bin/env python3
from concurrent.futures import ThreadPoolExecutor
from pathlib import Path
from queue import Queue
import re
import subprocess
from tempfile import TemporaryDirectory

import yoga_hotpush as module

module.ROOT = "./guest"
module.ACK_TIMEOUT = 5


def send(source, work):
    commands = Queue()
    push = module.HotPush(commands, lambda line: None)
    with ThreadPoolExecutor(max_workers=1) as worker:
        pending = worker.submit(push.push, source)
        while True:
            line = commands.get(timeout=8)
            test_line = line.replace("/usr/bin/base64 -D", "/usr/bin/base64 -d")
            test_line = test_line.replace("/usr/bin/shasum -a 256", "/usr/bin/sha256sum")
            result = subprocess.run(["/bin/bash", "-c", test_line], cwd=work, capture_output=True, timeout=5)
            if result.returncode:
                raise RuntimeError(f"{line}: {result.stderr!r}")
            token, step = line.rsplit(" ", 2)[-2:]
            assert re.search(rb"YOGA_HOTPUSH " + token.encode() + b" " + step.encode(), result.stdout)
            for i in range(0, len(result.stdout), 11):
                push.observe(result.stdout[i:i+11])
            if step == "cleanup":
                break
        return work / pending.result(timeout=5)


with TemporaryDirectory(dir=".") as name:
    work = Path(name).resolve()
    assert work.is_relative_to(Path.cwd().resolve())
    source = work / "revision.sh"
    revisions = [b"printf '%s\\n' HOT_VERSION_ONE\n", b"printf '%s\\n' HOT_VERSION_TWO\n"]
    installed = []
    for content in revisions:
        source.write_bytes(content)
        installed.append(send(source, work))
    assert installed[0] != installed[1]
    for target, payload in zip(installed, revisions):
        assert target.read_bytes() == payload
    for index in [0, 1, 0]:
        actual = subprocess.check_output(["/bin/sh", installed[index].name], cwd=installed[index].parent)
        assert actual.decode().strip() == ["HOT_VERSION_ONE", "HOT_VERSION_TWO"][index]
    source.write_bytes(bytes(range(256))*6 + b"\x00\x01tail")
    assert send(source, work).read_bytes() == source.read_bytes()
    source.write_bytes(b"")
    assert send(source, work).read_bytes() == b""
    assert not list((work / "guest").glob(".incoming-*"))
    print("PASS shell transfer, binary and empty payload, two immutable versions and one-two-one rollback")
