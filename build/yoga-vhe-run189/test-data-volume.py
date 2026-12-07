#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Exercise the volume gate with kernel-mount and APFS utility fixtures."""

import json
import os
from pathlib import Path
import shlex
import subprocess
from tempfile import TemporaryDirectory

folder = Path(__file__).resolve().parent
installer = (folder / "yoga-adrenometal.sh").read_text(encoding="utf-8")
subprocess.run(["bash", "-n", folder / "yoga-adrenometal.sh"], check=True)
functions = installer.split("check_signature() {", 1)[0]
assert "verify_data_volume()" in functions
if os.geteuid() != 0:
    # These tests never run the installer or mount a filesystem.
    functions = functions.replace('[[ $EUID -eq 0 ]]', '[[ 0 -eq 0 ]]')

expected = "B216175B-3BD5-40B6-94CD-268A7E01556E"
wrong = "F9F607EC-4DC4-4A0A-AA1A-90E08336ACC9"
mount = "/dev/disk2s5 on /System/Volumes/Data (apfs, local, journaled, nobrowse, root data)"
fixtures = {
    "/sbin/mount": '#!/bin/bash\nprintf "%s\\n" "$FIXTURE_MOUNT"\n',
    "/System/Library/Filesystems/apfs.fs/Contents/Resources/apfs.util":
        '#!/bin/bash\n[[ "$1 $2" == "-k disk2s5" ]] || exit 1\n'
        'printf "%s\\n" "$FIXTURE_UUID"\nexit "$FIXTURE_STATUS"\n',
    "/usr/sbin/ioreg": '#!/bin/bash\nprintf "%s\\n" "$FIXTURE_REGISTRY"\n',
    "/usr/bin/plutil": """#!/usr/bin/env python3
import json
import sys

try:
    entry = json.load(sys.stdin)
    key = sys.argv[2]
    if isinstance(entry, list):
        value = entry[int(key)]
    else:
        value = entry[key]
    print(json.dumps(value) if sys.argv[3] == 'xml1' else value)
except (ValueError, KeyError, IndexError, TypeError):
    sys.exit(1)
""",
}
with TemporaryDirectory(dir=folder) as work:
    temp = Path(work)
    for index, (path, stub) in enumerate(fixtures.items()):
        command = temp / f"stub-{index}"
        command.write_text(stub, encoding="utf-8")
        command.chmod(0o755)
        functions = functions.replace(path, shlex.quote(str(command)))
    # Stub the second optional lookup so the test is independent of the host.
    functions = functions.replace("/usr/sbin/apfs.util", shlex.quote(str(temp / "no-apfs-util")))
    cases = [
        ("canonical APFS UUID", mount, expected, 0, [], True),
        ("legacy APFS utility success", mount, expected.lower(), 253, [], True),
        ("valid but wrong UUID is refused", mount, wrong, 0,
         [{"BSD Name": "disk2s5", "UUID": expected}], False),
        ("kernel registry fallback selects the mounted BSD name", mount, "", 254,
         [{"UUID": expected}, {"BSD Name": "disk2s6", "UUID": wrong},
          {"BSD Name": "disk2s5", "UUID": expected.lower()}], True),
        ("wrong BSD name is refused", mount, "", 254,
         [{"BSD Name": "disk2s6", "UUID": expected}], False),
        ("read-only mount is refused", mount.replace("local", "local, read-only"), expected, 0, [], False),
        ("ignored ownership is refused", mount.replace("local", "local, noowners"), expected, 0, [], False),
        ("incorrect APFS role is refused", mount.replace(", root data", ""), expected, 0, [], False),
        ("duplicate mount is refused", f"{mount}\n{mount}", expected, 0, [], False),
    ]
    for name, line, uuid, status, registry, success in cases:
        result = subprocess.run(
            ["bash", "-c", functions + "\nverify_data_volume\nrequire_writable_data\n"],
            env=dict(os.environ, FIXTURE_MOUNT=line, FIXTURE_UUID=uuid,
                     FIXTURE_STATUS=str(status), FIXTURE_REGISTRY=json.dumps(registry)),
            capture_output=True, text=True,
        )
        assert (result.returncode == 0) == success, f"{name}: {result.stdout}{result.stderr}"
        print(f"PASS {name}")