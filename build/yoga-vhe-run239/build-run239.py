#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build the run239 startup candidate with a same-UID native allocation check."""
import ast
import json
from pathlib import Path
import re

out = Path(__file__).resolve().parent
parent = out.parent / "yoga-vhe-run238"


def replace(text, before, after):
    if text.count(before) != 1:
        raise ValueError(f"Expected one run239 anchor: {before!r}")
    return text.replace(before, after, 1)


uid_probe = r'''
probe_uid=
probe_pid=$(/usr/bin/pgrep -x WindowServer | /usr/bin/head -n 1) || probe_pid=
if [[ "$probe_pid" =~ ^[1-9][0-9]*$ ]]; then
    probe_uid=$(/bin/ps -p "$probe_pid" -o uid= | /usr/bin/tr -d ' ') || probe_uid=
fi
if [[ "$probe_uid" =~ ^[1-9][0-9]*$ ]]; then
    uid_dir=$(/usr/bin/mktemp -d /private/var/tmp/snap239-native.XXXXXXXX) || uid_dir=
    if [[ -n "$uid_dir" ]] && /bin/chmod 755 "$uid_dir" &&
        /usr/bin/install -m 755 "$probe_file" "$uid_dir/display-probe"; then
        printf 'YOGA239_UID_PROBE_BEGIN uid=%s pid=%s path=%s\n' "$probe_uid" "$probe_pid" "$uid_dir/display-probe"
        /usr/bin/sudo -n -u "#$probe_uid" -- "$uid_dir/display-probe" --no-swap </dev/null &
        uid_job=$!
        uid_deadline=$((SECONDS + 40))
        uid_rc=0
        while kill -0 "$uid_job" 2>/dev/null; do
            if (( SECONDS >= uid_deadline )); then
                kill -TERM "$uid_job" 2>/dev/null || :
                uid_rc=124
                break
            fi
            /bin/sleep 1
        done
        if (( uid_rc == 0 )); then wait "$uid_job" || uid_rc=$?; fi
        printf 'YOGA239_UID_PROBE_EXIT uid=%s rc=%s\n' "$probe_uid" "$uid_rc"
    else
        printf 'YOGA239_UID_PROBE_COPY_FAILED uid=%s\n' "$probe_uid"
    fi
else
    printf 'YOGA239_UID_PROBE_NO_TARGET\n'
fi
'''.strip()


def add_uid_probe(source):
    line, = re.findall(r"(?m)^present = .+$", source)
    command = ast.literal_eval(line.split(" = ", 1)[1])
    native_end = 'echo "YOGA239_NATIVE_PRESENT_EXIT rc=$rc"; '
    # The inherited recipe pastes this into a single-quoted Python stage literal.
    extra = ("\n" + uid_probe + "\n").replace("\\", "\\\\").replace("'", "\\'").replace("\n", "\\n")
    command = replace(command, native_end, native_end + extra)
    return replace(source, line, "present = " + repr(command))


recipe = parent / "build-run238.py"
text = recipe.read_text(encoding="utf-8-sig").replace("run238", "run239").replace("YOGA238", "YOGA239")
text = replace(text, '"233", "238"', '"233", "239"')
text = replace(text, """source = replace(source, '"yoga-vhe-run236"', '"yoga-vhe-run237"')""",
                 """source = replace(source, '"yoga-vhe-run236"', '"yoga-vhe-run238"')""")
text = replace(text, """source = replace(source, '"parent": "run236"', '"parent": "run237"')""",
                 """source = replace(source, '"parent": "run236"', '"parent": "run238"')""")
text = replace(text,
               """source = replace(source, 'assert pins["monitor_sha256"] != baseline["monitor_sha256"]',
                 'assert pins["monitor_sha256"] == baseline["monitor_sha256"]')""",
               "source = add_uid_probe(source)")
exec(compile(text, str(recipe), "exec"),
     {"__file__": __file__, "__name__": "__main__", "add_uid_probe": add_uid_probe})

stage = (out / "guest-stage.sh").read_text()
for marker in ("YOGA239_UID_PROBE_BEGIN", 'sudo -n -u "#$probe_uid"', '"$uid_dir/display-probe" --no-swap'):
    if marker not in stage:
        raise RuntimeError(f"Missing late native probe path in the actual guest stage: {marker}")
manifest_path = out / "manifest.json"
manifest = json.loads(manifest_path.read_text())
manifest["boot_experiment"]["startup_optimization"] = "SNAP_YOGA_STEP_BITFIELD=1"
manifest["boot_experiment"]["native_uid_probe"] = "Same verified probe, WindowServer UID, no swap, 40 s"
manifest_path.write_text(json.dumps(manifest, indent=2) + "\n")
print("PASS run239 opt-in step-ALU and staged same-UID native probe", flush=True)
