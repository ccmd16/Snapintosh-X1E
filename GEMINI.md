# GEMINI.md

## 1. Project Scope & Engineering Context
This workspace contains an experimental, MIT-licensed ARM64 EL2 virtualization monitor and UEFI preflight loader (`Snapintosh/` and `q1n1/`) developed for OS interoperability and hypervisor state-machine research on the owner's personal hardware (Lenovo Yoga Slim 7x, Snapdragon X1E-78-100).

- All agent tasks focus strictly on clean-room C/Assembly/Python engineering for virtualized exception handling, stage-2 page-table management, timer/watchdog accounting, build tooling, and UEFI framebuffer diagnostics.
- No proprietary vendor binaries, firmware, or keys are distributed or modified by coding agents.

## 2. Mandatory First Step
Before inspecting code or proposing edits for debugging tasks, read **`YOGA-STATE.md`** first (focusing on current blocker, hard constraints, build commands, screen marker legend, and next tasks).

## 3. Scope & File Access Boundaries
To keep context concise and strictly focused on relevant virtualization/driver code:

1. **NEVER read, parse, dump, or disassemble binary images** (`*.bin`, `*.efi`, `*.elf`, `*.img`, `guest_image.bin`), whether via `read_file` or via shell commands (`python`, `python3`, `objdump`, `hexdump`, `strings`). If instruction-level context at a guest PC is needed, ask the user rather than inspecting binaries.
2. **Do NOT read excluded/unrelated modules or bulk logs/docs:**
   - `apple/`, `archive/`, `Snapintosh/downloads/`, `Snapintosh/build/`, `q1n1/build/`, `build/snapboot-esp-*/`
   - `Snapintosh/compat/pauth*`, `Snapintosh/compat/aes*`, `Snapintosh/compat/sep-*`, `Snapintosh/compat/sptm*`, `Snapintosh/compat/txm*`, `Snapintosh/compat/adreno-ib-tables.h`
   - `Snapintosh/probes/xnuboot/pauth.c`, `Snapintosh/probes/xnuboot/sptm_dispatch.c` (unless explicitly asked to inspect a specific endpoint), `Snapintosh/launcher/`, `q1n1/tools/build-slbounce.sh`
   - `Snapintosh/tools/kc-*.py`, `Snapintosh/tools/extract-*.py`, `read-ipsw.py`, `decode-basesystem.py`, `extract-firmware.py`
   - `README.md`, `Snapintosh/docs/`, `Snapintosh/evidence/`, `q1n1/docs/`, top-level `*.log` / `*.runtime.json` / `*.runtime-evidence.txt`
3. **Read only the subsystem files relevant to the current task:**
   - **Monitor trap / stage-2 / single-step state machine:**
     - `Snapintosh/probes/xnuboot/trap_entry.c`
     - `Snapintosh/probes/xnuboot/trap_dispatch.c`
     - `Snapintosh/probes/xnuboot/stage2.c`
     - `Snapintosh/probes/xnuboot/prepare.c` (read only relevant functions by line range)
     - `Snapintosh/probes/xnuboot/setup.c`, `context.c`, `async.c`, `mmio_dispatch.c`
     - `Snapintosh/probes/xnuboot.S`
     - `Snapintosh/compat/exception.c`, `Snapintosh/compat/exception.h`
     - `Snapintosh/shadow/stage2.c`, `Snapintosh/shadow/mmu.c`
   - **Timer / exit latency / UEFI loader:**
     - `Snapintosh/probes/xnuboot/clock_timer.c`
     - `Snapintosh/probes/xnuboot/report.c`
     - `q1n1/platform/uefi/snapboot-boot.c` (read relevant functions by line range)
     - `q1n1/platform/uefi/snapboot-collect.c`, `fbcon.c`, `fbcon.h`, `efi.h`, `gicv3.c`, `gicv3.h`, `sha256.c`, `sha256.h`
   - **Build, manifest & QEMU baseline:**
     - `build/<run>/build-monitor.sh`, `build/<run>/manifest.json`
     - `Snapintosh/probes/run.py`, `q1n1/tools/build-snapboot-check.py`
     - `build/snapboot-qemu/run-*.sh`, `build/snapboot-qemu/*.py`, `build/snapboot-qemu/el2pt-case-*/serial.log`

## 4. Hardware & Workflow Safety Constraints
- **Never touch internal NVMe (Disk 0).** Deploy only to the designated external USB boot drive (`F:`). Before writing, confirm that `F:` is on USB Disk 1 and that the disk is neither the Windows boot nor system disk.
- **Separate code debugging from USB deployment:** Do not run USB drive write/deploy steps (`F:\EFI\...`, `F:\Snapboot\...`) during low-level C debugging sessions unless the user explicitly asks to deploy.
- **No `.bss` / `.data` in probe images:** Store mutable state in `struct context`, registers, or file-scope `static const`.
- **Keep `manifest.json` synced:** After rebuilding `xnuboot.bin`, update `monitor_bytes` and `monitor_sha256` in `build/<run>/manifest.json` before rebuilding `snapboot-boot-yoga.efi`.
- **Do not modify `guest_image.bin`.**
- **Report honestly:** Always state `NOT RUN` for hardware status when only host builds or QEMU checks were executed.
