# Codex Global Rules (Scoped)

## Scope: `C:\Users\12\Documents\工程机\Snapintosh-X1E` (WSL: `/mnt/c/Users/12/Documents/工程机/Snapintosh-X1E`)

The rules below apply **ONLY** when working inside `Snapintosh-X1E`. Ignore this section in all other directories/repositories.

### 1. Project Context
`Snapintosh-X1E` is an experimental, MIT-licensed ARM64 EL2 virtualization monitor and UEFI preflight loader (`Snapintosh/` and `q1n1/`) for OS interoperability and hypervisor state-machine research on the owner's personal hardware (Lenovo Yoga Slim 7x, Snapdragon X1E-78-100).

### 2. Mandatory First Step
Before inspecting code or editing files for debugging tasks, read **`YOGA-STATE.md`** first.

### 3. Scope & File Access Boundaries
1. **NEVER read, parse, dump, or disassemble binary images** (`*.bin`, `*.efi`, `*.elf`, `*.img`, `guest_image.bin`), whether via file tools or via shell commands (`python`, `python3`, `objdump`, `hexdump`, `strings`). If instruction-level context at a guest PC is needed, ask the user instead of inspecting binaries.
2. **Do NOT read excluded/unrelated modules or bulk logs/docs:**
   - `apple/`, `archive/`, `Snapintosh/downloads/`, `Snapintosh/build/`, `q1n1/build/`, `build/snapboot-esp-*/`, `wsl-tools/`, `python-packages/`
   - `Snapintosh/compat/pauth*`, `Snapintosh/compat/aes*`, `Snapintosh/compat/sep-*`, `Snapintosh/compat/sptm*`, `Snapintosh/compat/txm*`, `Snapintosh/compat/adreno-ib-tables.h`
   - `Snapintosh/probes/xnuboot/pauth.c`, `Snapintosh/probes/xnuboot/sptm_dispatch.c` (unless explicitly requested for a specific endpoint), `Snapintosh/launcher/`, `q1n1/tools/build-slbounce.sh`
   - `Snapintosh/tools/kc-*.py`, `Snapintosh/tools/extract-*.py`, `Snapintosh/tools/gen-*.py`, `Snapintosh/tools/recover-*.py`, `read-ipsw.py`, `decode-basesystem.py`, `extract-firmware.py`
   - `README.md`, `Snapintosh/docs/`, `Snapintosh/evidence/`, `q1n1/docs/`, top-level `*.log` / `*.runtime.json` / `*.runtime-evidence.txt`
3. **Read only the subsystem files relevant to the current task:**
   - **Monitor trap / stage-2 / single-step state machine:** `Snapintosh/probes/xnuboot/{trap_entry.c,trap_dispatch.c,stage2.c,setup.c,context.c,async.c,mmio_dispatch.c}`, `prepare.c` (relevant line range only), `Snapintosh/probes/xnuboot.S`, `Snapintosh/compat/exception.{c,h}`, `Snapintosh/shadow/{stage2.c,mmu.c}`
   - **Timer / exit latency / UEFI loader:** `Snapintosh/probes/xnuboot/{clock_timer.c,report.c}`, `q1n1/platform/uefi/{snapboot-boot.c,snapboot-collect.c,fbcon.c,fbcon.h,efi.h,gicv3.c,gicv3.h,sha256.c,sha256.h}`
   - **Build, manifest & QEMU baseline:** `build/<run>/build-monitor.sh`, `build/<run>/manifest.json`, `Snapintosh/probes/run.py`, `q1n1/tools/build-snapboot-check.py`, `build/snapboot-qemu/{run-*.sh,*.py,el2pt-case-*/serial.log}`

### 4. Hardware & Workflow Safety Constraints
- **Never touch internal NVMe (Disk 0).** Deploy only to the designated external USB boot drive (`F:`). Before writing, confirm that `F:` is on USB Disk 1 and that the disk is neither the Windows boot nor system disk.
- **Separate code debugging from USB deployment:** Do not run USB drive writes (`F:\EFI\...`, `F:\Snapboot\...`) during low-level C debugging sessions unless explicitly requested.
- **No `.bss` / `.data` in probe images:** Store mutable state in `struct context`, registers, or file-scope `static const`.
- **Keep `manifest.json` synced:** After rebuilding `xnuboot.bin`, update `monitor_bytes` and `monitor_sha256` in `build/<run>/manifest.json` before rebuilding `snapboot-boot-yoga.efi`.
- **Do not modify `guest_image.bin`.**
- **Report honestly:** Always mark hardware status as `NOT RUN` when only host builds or QEMU checks were performed.
