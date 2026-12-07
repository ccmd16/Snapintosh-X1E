#!/usr/bin/env python3
# SPDX-License-Identifier: MIT
"""Build run247 monitor with j614sap native calls, ERET snapshot, HW user walk, and fine locks."""
import json
import runpy
from pathlib import Path
from tempfile import TemporaryDirectory

out = Path(__file__).resolve().parent
build_dir = out.parent
root = build_dir.parent

helper = runpy.run_path(str(build_dir / "yoga-vhe-run204/build-monitor.py"))
assignment, build_monitor = helper["assignment"], helper["build"]
flags = assignment(build_dir / "yoga-vhe-run172/build-run172.py", "flags")
flags += [
    "-DSNAP_ANS_ADMIN_BIDIR=1",
    "-DSNAP_ADRENO_IB_FAULT_DIAG=1",
    "-DSNAP_ADRENO_IB_FAULT_DETAIL=1",
    "-DSNAP_ADRENO_MAP_HISTORY=1",
    "-DSNAP_ADRENO_IB_REFS=1",
    "-DSNAP_ADRENO_IB_INPUT_REFS=1",
    "-DSNAP_ADRENO_IB_CHECKPOINTS=5",
    "-DSNAP_YOGA_STEP_REARM_WRITES=1",
    "-DSNAP_YOGA_CDC_FAST_POLL=1",
    "-DSNAP_YOGA_FULL_CONSOLE=1",
    "-DSNAP_YOGA_CDC_LEASE_SECONDS=300",
    "-DSNAP_YOGA_CDC_LEASE_ACK=1",
    "-DSNAP_YOGA_SERVICE_STOP_DIAG=1",
    "-DSNAP_NATIVE_CALLS=1",
    "-DSNAP_NATIVE_WRITER_ADMISSION=1",
    "-DSNAP_NATIVE_WRITER_BREAKPOINTS=1",
    "-DSNAP_ERET_SNAPSHOT=1",
    "-DSNAP_USER_HW_WALK=1",
    "-DSNAP_FINE_LOCKS=1",
    "-DSNAP_FINE_SWITCH=1",
    "-DSNAP_FINE_HW=1",
    "-DSNAP_FINE_SWITCH_HW=1",
    "-DSNAP_FAST_PAUTH_CALLS=1",
    "-DSNAP_DART_CONVERTED=1",
    "-DSNAP_SPTM_FINE=1",
    "-DSNAP_SPTM_FINE_RETYPE=1",
    "-DSNAP_SPTM_FINE_KERNEL=1",
]
flags += [
    "-iquote" + str(out / "generated-monitor"),
    "-iquote" + str(root / "Snapintosh/probes"),
]

probes = root / "Snapintosh/probes/run.py"
sources = list(assignment(probes, "MULTI")["xnuboot"])
sources.extend(source for flag, source in assignment(probes, "OPTIONAL")["xnuboot"] if flag in flags)
main = sources.index("probes/xnuboot.c")
sources[main] = str(out / "generated-monitor/xnuboot.c")

with TemporaryDirectory(dir=out) as work:
    scratch = Path(work)
    image = scratch / "xnuboot.bin"
    pins = build_monitor(flags, sources, image, scratch)
    image.replace(out / image.name)
    (out / "monitor-pins.json").write_text(json.dumps(pins, indent=2) + "\n")
    print(f"PASS run250 monitor {pins}", flush=True)
