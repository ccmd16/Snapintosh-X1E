from pathlib import Path
import subprocess
import tempfile

here = Path(__file__).resolve().parent
gate = (here / "late-gui-observer.sh").read_text()
for command in ("pgrep", "ps", "spindump", "sample"):
    directory = "sbin" if command == "spindump" else "bin"
    gate = gate.replace(f"/usr/{directory}/{command}", f"$root/{command}").replace("/bin/ps", "$root/ps")
prereqs = r'''
set -e
root=$1
stream=$root/stream report=$root/report.txt work=$root
: >"$stream"
join_snapshot() {
    local pid=$snapshot_job
    for ((attempt=0; attempt<150; attempt++)); do
        if ! kill -0 "$pid" 2>/dev/null; then return; fi
        /bin/sleep .01
    done
    return 1
}
'''
scenarios = {
    "success": r'''
SECONDS=20
printf 'WindowServer[211] Metal compos' >>"$stream"
late_diagnostic_tick
(( saw_compositor == 0 && late_stage == 0 ))
printf 'itor activated.\n' >>"$stream"
late_diagnostic_tick
(( saw_compositor == 1 && late_due == 65 && late_stage == 0 ))
SECONDS=64
late_diagnostic_tick
[[ ! -e $snapshot_status ]]
SECONDS=65
late_diagnostic_tick
join_snapshot
late_diagnostic_tick
(( late_stage == 2 ))
[[ -s $snapshot_path && ! -e $sample_path && -z $snapshot_job ]]
grep -Eq 'SPINDUMP_END rc=0 saved=yes' "$report"
''',
    "failure": r'''
SECONDS=575
late_diagnostic_tick
join_snapshot
late_diagnostic_tick
join_snapshot
late_diagnostic_tick
(( late_stage == 2 ))
[[ -s $sample_path && -z $snapshot_job ]]
grep -Eq 'SPINDUMP_END rc=42 saved=no' "$report"
grep -Eq 'SAMPLE_END rc=0 saved=yes' "$report"
''',
    "timeout": r'''
SECONDS=575
late_diagnostic_tick
SECONDS=$snapshot_deadline
late_diagnostic_tick
join_snapshot
late_diagnostic_tick
(( late_stage == 2 ))
grep -Eq 'SPINDUMP_END rc=124 saved=no' "$report"
grep -Eq 'SAMPLE_END rc=0 saved=yes' "$report"
''',
    "no-target": r'''
SECONDS=575
late_diagnostic_tick
(( late_stage == 2 ))
[[ -z $snapshot_job ]]
grep -Eq 'SPINDUMP_NO_TARGET' "$report"
''',
}
for mode, scenario in scenarios.items():
    def write(name, shell):
        path = tmp / name
        path.write_text("#!/bin/bash\n" + shell)
        path.chmod(0o700)

    with tempfile.TemporaryDirectory() as directory:
        tmp = Path(directory)
        write("pgrep", "exit 1\n" if mode == "no-target" else "echo 211\n")
        write("ps", 'echo "211 Fri Dec 4 01:00:00 2026"\n')
        write("sample", '[[ "$*" == *"-file"* ]] && echo sample >"$5"\n')
        run_dump = {
            "success": '[[ "$4 $5 $6 $7" == "-onlyTarget -noIPC -noBinary -file" ]] && echo dump >"$8"\n',
            "failure": 'echo "symbol processing failed" >&2; exit 42\n',
            "timeout": "exec /bin/sleep 30\n",
        }
        write("spindump", run_dump.get(mode, "exit 1\n"))
        run = subprocess.run(["bash", "-x", "-c", prereqs + "\n" + gate + "\n" + scenario,
                              "fixture", directory], capture_output=True, text=True, timeout=10)
        if run.returncode:
            status = (tmp / "report-WindowServer.snapshot-status.txt")
            raise RuntimeError(f"{mode}: {run.stderr}\n{status.read_text() if status.exists() else ''}")
        print(f"PASS observer: {mode}")
