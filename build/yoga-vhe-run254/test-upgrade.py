"""Exercise the guest upgrade in temporary directories with test-only signatures."""

import hashlib
from pathlib import Path
import shlex
import subprocess
import sys
import tarfile
from tempfile import TemporaryDirectory

build = Path(__file__).resolve().parent.parent
shell = Path(sys.argv[1]).resolve(strict=True)
template = (build / "yoga-vhe-run199/guest-upgrade.in.sh").read_text()
old_plugin, old_compiler = "1" * 40, "2" * 40
new_plugin, new_compiler = "3" * 40, "4" * 40
old = (old_plugin, old_compiler)
new = (new_plugin, new_compiler)


def write_bundle(bundle, hashes):
    plugin, compiler = hashes
    frameworks = bundle / "Contents/Frameworks"
    frameworks.mkdir(parents=True)
    (bundle / "signature").write_text(plugin)
    (frameworks / "libAdrenoCompiler.dylib").write_text(compiler)


def read_bundle(bundle):
    return ((bundle / "signature").read_text(),
            (bundle / "Contents/Frameworks/libAdrenoCompiler.dylib").read_text())


def run_case(name, archive_hashes=new, active_hashes=old, backup_hashes=None, fail_after_move=False):
    with TemporaryDirectory() as directory:
        directory = Path(directory)
        parent = directory / "GPUBundles"
        parent.mkdir()
        bundle = parent / "AdrenoMetal.bundle"
        backup = parent / ".yoga-a7xx-run246-backup" / bundle.name
        if active_hashes is not None:
            write_bundle(bundle, active_hashes)
        if backup_hashes is not None:
            write_bundle(backup, backup_hashes)

        archive_bundle = directory / "package" / bundle.name
        write_bundle(archive_bundle, archive_hashes)
        archive = directory / "upgrade.tar.gz"
        with tarfile.open(archive, "w:gz") as tar:
            tar.add(archive_bundle, arcname=bundle.name)
        digest = hashlib.sha256(archive.read_bytes()).hexdigest()
        script = template
        for key, value in {
            "ARCHIVE_SHA": digest, "OLD_CDHASH": old_plugin, "NEW_CDHASH": new_plugin,
            "NEW_COMPILER_CDHASH": new_compiler, "UPGRADE_RUN": "246",
        }.items():
            script = script.replace(f"@{key}@", value)

        # Replace only macOS-specific commands. The real staging, tar, move and cleanup run.
        script = (script.replace("/usr/bin/codesign", "test_codesign")
                  .replace("/usr/sbin/chown -R root:wheel", "test_chown")
                  .replace("/usr/bin/install -d -o root -g wheel", "/usr/bin/install -d"))
        script = f"""set -Eeuo pipefail
parent={shlex.quote(str(parent))}
bundle="$parent/AdrenoMetal.bundle"
compiler_cdhash={old_compiler}
require_writable_data() {{ test -d "$parent"; }}
fail() {{ printf '%s\\n' "$*" >&2; exit 1; }}
test_chown() {{ test -d "$1"; }}
test_codesign() {{
    if [[ "$1" == --verify ]]; then
        test -f "$4/signature"
    else
        printf 'CDHash=%s\\n' "$(cat "$2/signature")"
    fi
}}
check_signature() {{
    local file=$1
    [[ ! -d "$file" ]] || file="$file/signature"
    local actual
    actual=$(cat "$file")
    [[ "$actual" == "$2" ]] || fail "Unexpected test signature for $1"
    if [[ {1 if fail_after_move else 0} == 1 && "$1" == "$bundle"/Contents/Frameworks/* &&
          "$2" == {new_compiler} ]]; then
        return 1
    fi
}}
""" + script
        guest = directory / "upgrade.sh"
        guest.write_text(script)
        result = subprocess.run([shell, guest, archive], capture_output=True, text=True)
        expected_success = archive_hashes == new and not fail_after_move
        assert (result.returncode == 0) == expected_success, (name, result.stdout, result.stderr)
        assert read_bundle(bundle) == (new if expected_success else old), name
        if expected_success:
            assert read_bundle(backup) == old, name
        else:
            assert not backup.exists(), name
        assert not list(parent.glob(".yoga-a7xx-upgrade.*")), name
        print(f"PASS {name}")


version = subprocess.check_output([shell, "--version"], text=True).splitlines()[0]
assert "version 3.2." in version, version
run_case("install with independently pinned plug-in and compiler signatures")
run_case("existing new pair verifies against its old signed backup", active_hashes=new, backup_hashes=old)
run_case("reject incorrect new compiler before activation", archive_hashes=(new_plugin, old_compiler))
run_case("restore the old pair if the active candidate fails verification", fail_after_move=True)
run_case("resume after interruption between backup and activation", active_hashes=None, backup_hashes=old)
