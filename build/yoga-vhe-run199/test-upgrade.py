"""Exercise the staged bundle transition without a guest filesystem."""

import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
from tempfile import TemporaryDirectory

HERE = Path(__file__).resolve().parent
OLD = "042679cdf0cb84f15bce15b776f2b2d3c611247b"
NEW = "95f21ca8597fbb6fccf9da24678e0d64d6e16e82"
RUN = int(sys.argv[1]) if len(sys.argv) > 1 else 199
if RUN == 203:
    manifest = json.loads((HERE.parent / "yoga-vhe-run203/manifest.json").read_text())
    OLD, NEW = NEW, manifest["a7xx_install"]["plugin_cdhash"]
elif RUN == 209:
    manifest = json.loads((HERE.parent / f"yoga-vhe-run{RUN}/manifest.json").read_text())
    install = manifest["a7xx_install"]
    OLD, NEW = install["previous_plugin_cdhash"], install["plugin_cdhash"]
RUNTIME = "known-runtime"
BUNDLE = "AdrenoMetal.bundle"
PART = "Contents/Frameworks/libAdrenoCompiler.dylib"

with TemporaryDirectory() as work:
    root = Path(work)
    candidate = root / "payload" / BUNDLE
    (candidate / PART).parent.mkdir(parents=True)
    (candidate / "cdhash").write_text(NEW)
    (candidate / PART).write_text(RUNTIME)
    archive = root / "signed.tar"
    with tarfile.open(archive, "w") as pack:
        pack.add(candidate, arcname=BUNDLE)

    codesign = root / "codesign"
    codesign.write_text("""#!/bin/bash
path=${@: -1}
if [[ -d "$path" ]]; then
    cdhash=$(cat "$path/cdhash") || exit 1
else
    cdhash=$(cat "$path") || exit 1
fi
if [[ $1 == -dvvv ]]; then
    printf 'CDHash=%s\n' "$cdhash"
elif [[ "$cdhash" == "$NEXT" ]]; then
    [[ "$path" != "$REJECT" ]]
fi
""")
    codesign.chmod(0o755)
    source = (HERE / "guest-upgrade.in.sh").read_text()
    for anchor, replacement in (
        ("@ARCHIVE_SHA@", hashlib.sha256(archive.read_bytes()).hexdigest()),
        ("@OLD_CDHASH@", OLD),
        ("@NEW_CDHASH@", NEW),
        ("@UPGRADE_RUN@", str(RUN)),
        ("/usr/bin/codesign", str(codesign)),
        ("/usr/sbin/chown", "true"),
        ("/bin/sync", "true"),
        ("-o root -g wheel ", ""),
    ):
        source = source.replace(anchor, replacement)
    script = root / "installer"
    script.write_text("""set -euo pipefail
parent=$DEST
bundle=$parent/AdrenoMetal.bundle
compiler_cdhash=known-runtime
fail() { echo "$*" >&2; exit 1; }
require_writable_data() { :; }
check_signature() { [[ "$("$SIGN" -dvvv "$1")" == "CDHash=$2" ]]; }
""" + source)

    def fixture(name):
        folder = root / name
        live = folder / BUNDLE
        rollback = folder / f".yoga-a7xx-run{RUN}-backup" / BUNDLE
        (live / PART).parent.mkdir(parents=True)
        (live / "cdhash").write_text(OLD)
        (live / PART).write_text(RUNTIME)
        return folder, live, rollback

    def run(folder, reject=""):
        return subprocess.run(
            [os.environ.get("BASH_TEST", "bash"), script, archive],
            env=dict(os.environ, DEST=str(folder), SIGN=str(codesign),
                     REJECT=str(reject), NEXT=NEW), capture_output=True, text=True,
        )

    folder, live, rollback = fixture("normal")
    result = run(folder)
    assert result.returncode == 0, result.stderr
    assert (live / "cdhash").read_text() == NEW and (rollback / "cdhash").read_text() == OLD
    assert run(folder).returncode == 0

    folder, live, rollback = fixture("rejected")
    result = run(folder, live)
    assert result.returncode != 0
    assert (live / "cdhash").read_text() == OLD and not rollback.exists()

    folder, live, rollback = fixture("interrupted")
    rollback.parent.mkdir()
    live.rename(rollback)
    result = run(folder)
    assert result.returncode == 0, result.stderr
    assert (live / "cdhash").read_text() == NEW and (rollback / "cdhash").read_text() == OLD
    print("PASS bundle upgrade, retry, verification rollback and interrupted move recovery")
