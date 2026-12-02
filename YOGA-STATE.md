# Yoga X1E bring-up: current state and handoff notes

Read this before touching anything. It records what has been verified on
hardware, the constraints that must not be broken, and the next tasks.
It is a working document, not a specification.

## What this tree is

`Snapintosh/` is the EL2 monitor (hypervisor) plus its page-table shadowing and
device models. `q1n1/` supplies the UEFI-side tooling and the standalone
`snapboot` loader. Together they run Apple's stock XNU kernel at EL1 on a
non-Apple ARM64 laptop by providing the platform contracts that kernel expects.

Target machine: **Lenovo Yoga Slim 7x, Snapdragon X1E-78-100**, 32 GB.
Everything below is that machine unless stated otherwise.

## run222 built offline — Yoga USB-C console and guest C compile check (2026-12-02)

- run221 **Hardware RAN**, slot 147 sequence 148. The monitor ran 721.355 s. The first captured WindowServer output was 265.155 s after early boot, and the Metal device milestone was 389.926 s. The display probe launched at observer +524 s and was stopped at +583 s with `rc=124`. There was no intermediate probe progress in that build. GPU IB errors and faults were zero. The three panel samples still showed unpublished presentation statistics.
- run222 is a local EFI-only trial, 384,000 bytes, SHA-256 `e9dc9c61865ea48c345bc69789447a44ceed8f14930603d6a7a5b08d14f1a8e1`. It references the run221 monitor, guest image, and signed display probe pins. USB CDC ACM uses the front-left connector and the X1E80100 SS1 controller. The loader checks that firmware left the relevant clocks on and selected the peripheral role. Host and OTG modes are skipped. It leaves the PD policy, clock programming and other USB controllers alone.
- The CDC port `YOGA-SNAPBOOT-CDC` sends existing DockChannel output. It forwards input after both GUI staging and a transient launchd shell signal readiness. The job loads from an observer work directory for the trial and requires `snapdiag=222`. The x86 host client is `tools/yoga-usb-console.py`. With pySerial, pass an explicit `COM` or `/dev/ttyACM*` device, `--log` and, for command input, `--interactive`. Reopen the client after a disconnect. Link re-enumeration is modeled with a retained peripheral role.
- The same observation window runs the SDK/Clang check and compiles and executes a small C program at observer +430 s. `YOGA_CC status=PASS` proves all three stages in the guest. The tool does not install dependencies. `NO_CLANG`, `NO_SDK`, `COMPILE_FAILED`, `EXEC_FAILED` and `TIMEOUT` identify the failure phase. The display probe at +520 s retains read, digest, CDHash, signature and execution markers on timeout. `-GuiRun222` reads those logs, and the `YOGACDC1` SNAPLOG header record includes CDC initialization, I/O and shell counters even if there is no live link.
- ARM64 QEMU passed the real front-left CDC driver against a register model, the 25 default A16 checks, the Bash 3.2 launch and compile smoke, and existing signed payload bounds and trust table checks. The workstation fixture really compiled and ran the small C program with Linux tools through the same shell control flow. The guest SDK, Type-C peripheral negotiation and physical enumeration still need validation. **Hardware NOT RUN. USB not deployed.** For a future trial, place the boot drive on the right-hand port, connect the front-left port to the second host, and collect sequence above 148.

## run221 deployed — isolate the first display swap on Yoga (2026-12-02)

- run220 **Hardware RAN**, slot 146 sequence 147. The guarded arithmetic path processed 122,584,332 instructions in 67,874,874 batches, up to seven instructions per batch. From early boot completion to first captured WindowServer output was 271.470 s, down from 304.255 s in run219. The Metal device milestone moved from 398.402 s to 357.311 s. These are one pair of hardware observations. In monitor time 60–375 s, lock acquisitions fell from 196.3 million to 165.2 million, while cumulative hold rose from 183.117 s to 201.501 s. ARM64 QEMU passed 6,105 guard and cache cases against the existing stage-2 translation helper.
- run220 retired the first 4,619-dword GPU render in 31.736 ms, with no GPU faults or IB errors. The observer found active mapped scanout and unpublished display statistics. WindowServer logged `0xe00002c7` for the digital-mode query and a 250 ms submit acknowledgement warning. No OLED frame was established. Guest sysctl reported 28,990,504,960 bytes and 12 logical CPUs.
- run221 reuses the run220 monitor, 27 GiB guest configuration and installed GPU components. The EFI carries a signed one-shot CPU-generated color pattern probe. The observer starts it at elapsed 520 s with a separate deadline, after the startup measurement interval. It records the main display lookup, service and size checks, failed swap stage, wait timeout or `PRESENTED`. Completion acknowledges the probe's swap; a visible OLED image is a separate observation.
- GitHub Actions run `46879943057` built the arm64e probe, verified the ad-hoc signature and generated a 4,096-color sample in its no-swap test. ARM64 QEMU passed payload integrity and bounds, the six observer success/refusal/timeout paths, and Bash 3.2 handoff. Pinned trust table and loader link checks passed.
- The 370,176-byte EFI at SHA-256 `856cd54be3868d59399fe491fe92ad010fe0fba0fc146851d97d94fcf9d14cc6` passed readback on verified external USB Disk 1 partition 2. The run220 monitor passed readback in place. Backups and receipt are in `build/yoga-vhe-run221/usb-backup-20261202-202932-005-run220/`. **Hardware NOT RUN.** Collect a sequence above 147 with the APFS reader's `-GuiRun221` and check `YOGA_GUI_PROBE_START`, `YOGA_GUI_PROBE_EXIT` and `ADRENO-VERDICT display`.

## run220 deployed — measure guarded arithmetic batching on Yoga (2026-12-02)

- run219 **Hardware RAN**, slot 145 sequence 146. The monitor ran 721.354 s. The fixed guest observer read 28,990,504,960 bytes of usable memory and 12 logical CPUs. The reported amount is 512 KiB below its 27 GiB configuration. The EFI conventional tail continues to end at `0x1000000000`. WindowServer PID 216 activated the Metal compositor. The first 4,619-dword GPU render retired in 46.038 ms with no faults or IB errors. Three display samples found active mapped scanout, with unpublished presentation statistics. WindowServer's current digital-mode query still returned `0xe00002c7`.
- run219 monitor time 60–375 s accumulated 183.117 s of lock hold. There were 139.252 s in the single-step exception path (which can include monitor calls), 20.861 s in data aborts, 14.335 s in instruction aborts, and 4.247 s in system-register traps. Synchronous USB storage accounted for 9.917 s and can overlap the lock measurement. This identifies where to compare costs. It does not predict the reduction in elapsed boot time.
- run220 enables the existing `SNAP_STEP_ALU` option on the guarded step path. The report adds `step_alu` totals for batch count, instructions and maximum batch to the same timing reader. The generated loader retains the same 27 GiB guest image and GPU components. The ARM64 QEMU instruction comparison passed 10,507,282 assertions across 1,990 instruction cases, including existing page-edge, refusal and state checks. Offline ARM64 builds reproduced run219 before enabling the flag. Bash staging, the ARM64 loader link, and decoder tests passed.
- An independent 28 GiB projection passed loader pin validation and mapped its RAM with 30 of 64 L2 table pages in ARM64 QEMU. The 29 GiB projection hit the address-range guard. This checks the measured host window with unchanged auxiliary overhead. A full 28 GiB guest layout, reservation on Yoga, and the guest's actual capacity remain unqualified. See `build/yoga-vhe-run220/ram-window-qemu.txt`.
- Both run220 files are deployed on verified external USB Disk 1 partition 2. Their SHA-256 values read back correctly. Backups and receipt are under `build/yoga-vhe-run220/usb-backup-20261202-191553-923-run219/`. **Hardware NOT RUN.** Collect a sequence above 146, use `read-gpu-report.ps1 -FaultDetails -BootTimeline` and the APFS reader's `-GuiRun220`. Compare the same 60–375 s window and fresh WindowServer milestones, check the new batch counters and continue to verify the panel state.

## run219 deployed — split lock hold by exception class and recover guest memory output (2026-12-02)

- run218 **Hardware RAN**, slot 144 sequence 145. It completed the 721.360 s monitor window and the GUI observer completed with all three IORegistry samples. They found an active AdrenoDisplay with mapped scanout and color/timing attributes but no published presentation statistics. WindowServer finished the software power-on transition. The current digital-mode query returned `0xe00002c7`. The first 4,619-dword render retired in 37.548 ms with zero faults and IB errors. No hardware frame is established.
- The guest metadata child returned rc=0 and its parser failed. run219 uses Bash 3.2 builtins for the three sysctl fields with digit validation and retains the child deadline. ARM64 QEMU passed success, partial output and timeout with an intentionally failing awk. This build preserves the signed GPU components and display code.
- run218 early boot complete was 02:10:44.950863. The observer at 10:10:25Z saw WindowServer running by +250 s, about 230 s after early boot. Its first captured WindowServer output at 02:16:01.651 was 316.700 s after early boot. The process start can be earlier than the first successful poll. Monitor time 60–375 s accumulated 182.883 s of global-lock hold, 9.914 s of synchronous ANS xHCI time, 303,668 page-table update entries and 1,234,111 shadow TLB syncs. The lock and storage buckets can overlap.
- The monitor's `BOOTTIM2` record adds five existing service-profile buckets, sampled under the same token every 15 s. These separate undefined instruction, HVC, system register, data abort and instruction single-step hold times. They do not turn all undefined-instruction time into SPTM time. The loader still uses 27 GiB. run218 repeated the same conventional-memory tail and valid zero FastChannel levels for three domains at both boundaries. No frequency request was sent.
- Monitor/loader links, virtual timing and Bash tests passed. The old monolithic monitor reproduced both prior hashes with the new option off. Static checks preserve the table arena and constrain the report extent. PowerShell parsed both timeline formats and independently reread the run218 hardware record. The documented hardware-walk differential test and restricted display notes remain pending scope approval.
- Both boot files were swapped on verified external USB Disk 1 partition 2 and passed size and SHA-256 readback. The receipt and run218 backups are under `build/yoga-vhe-run219/usb-backup-20261202-183513-046-run218/`. **Hardware NOT RUN.** Look for sequence above 145, `YOGA_GUI_GUEST`, `YOGA_GUI_PANEL`, and per-class columns from `read-gpu-report.ps1 -BootTimeline`. The APFS log reader supports `-GuiRun219`.

## run218 deployed — keep display observation running during system queries (2026-12-02)

- run217 **Hardware RAN** at slot 143 sequence 144. The monitor ran 721.353 s. AdrenoDisplay started, IOMFB opened four user clients, and its mode-related block requests returned `0xe00002c7`. WindowServer PID 205 submitted the same 4,619-dword render, which retired in 49.30 ms with zero faults and IB errors. The fresh driver report has one commit with four render passes and six draws. The panel statistics were unpublished at its sample. No OLED frame was confirmed.
- Both GUI reports stopped at their headers. The last observer line was `YOGA_GUI_READY`. The next operation was a synchronous sysctl pipeline before the stream and sample loop, and its stderr was discarded. The capture cannot distinguish a blocked command from an early error. run218 moves sysctl into a bounded child, records its status, records errors from the main observer, and starts WindowServer status sampling earlier. ARM64 QEMU exercised successful, partial-failure and hung sysctl with the complete observer. Bash 3.2 staging and the display fixture both passed.
- Across run217's 60–375 s monitor interval, the global lock was held for 185.398 s, synchronous ANS xHCI calls took 12.650 s, and the report counted 319,504 page-table update entries and 1,207,965 shadow TLB syncs. Buckets can overlap. The time interval is measured in monitor time. It does not locate the exact start of WindowServer. The P-state level samples were valid zero for all three domains before and after EL2. No requests were sent.
- Antigravity session `db7ff1c2-4870-44a7-b5b8-43fec31f7266` step 5065 contains an offline sweep: the old 28 GiB trial layout exceeded the address window by 8 MiB and 29 GiB failed the range guard. Step 6642 records the prior 27 GiB shadow-table limit and a larger class-proof configuration. No direct `hw.memsize` result was found in that session. run217 booted the 27 GiB configuration. Its EFI descriptor map records a conventional range of 1,051.8125 MiB at `[0xfbe430000, 0x1000000000)`. A linear 1 GiB expansion with identical auxiliary overhead would leave 27.8125 MiB in that range. A complete 28 GiB guest layout has yet to be constructed and tested.
- The opt-in hardware user-walk context pointer now sits behind the optional profiles, using tail padding. Independent ARM64 links passed with 12 vCPUs, both with and without the boot timeline. The feature remains offline. Fine locks still require native calls compatible with the guest image.
- The run218 EFI (311,296 bytes, SHA-256 `6771763f2d2c3750132f626afad2abf5aa89140272910b3eb28262d8bc43f4bb`) is on verified external USB Disk 1 partition 2. The same run217 monitor was verified in place. The signed plug-in and compiler, guest image and 27 GiB trial setting were retained. The receipt and verified backup are under `build/yoga-vhe-run218/usb-backup-20261202-180159-123-run217/`. **Hardware NOT RUN.** Collect sequence above 144. The APFS reader supports `-GuiRun218`. Check `YOGA_GUI_LOOP_START`, `YOGA_GUI_FACTS`, `YOGA_GUI_GUEST`, and `YOGA_GUI_PANEL`.

## run217 deployed — first-frame, boot timing, and platform diagnostics (2026-12-02)

- run216 **Hardware RAN**, slot 142 sequence 143. The installed signed plug-in and compiler were reused. AdrenoDisplay started and IOMFB opened its user client. Its current digital-mode query returned `0xe00002c7`. The first 4,619-dword WindowServer IB retired in 40.953 ms with zero GPU faults and IB errors. The observer saw an unpublished presentation dictionary. No successful mode set, buffer swap or first panel frame was established. WindowServer's 250 ms wait concerns the userspace submit acknowledgement.
- run216 early boot completed at 01:00:51.046961. A timestamped ACM event appeared about 95 s later. WindowServer was already running at the first successful observer check around 01:06:14, about 323 s after early boot and 29 s before the first filtered WindowServer line. These are observation bounds. Attribution needs the next timeline.
- run217 keeps the installed compiler, guest size (27 GiB), guest image and the 720 s observation window. The guest observer reports boot epoch, memory, logical CPUs and three display snapshots. The monitor logs 15 s samples for 12 vCPUs covering lock hold, instruction-abort dispatch, page-table and TLB counts and synchronous ANS xHCI time. The endpoint hold subtotal covers instruction aborts. Interpret it with the overall hold and page-table counts because direct calls can use a separate path. EFI records valid bits and passive FastChannel values for three performance domains around EL2 and reuses the final ExitBootServices map to record physical ranges and totals by type.
- ARM64 QEMU passed the boot timeline, 77,468 Stage-2 cases, 120,000 lock test critical sections, GUI observer, EFI memory map and DVFS sampling fixtures. The legacy monitor build reproduced run216 exactly with the timeline option off. The read-only host decoders, Bash 3.2 stage and ARM64 EFI link passed. Isolated alternative builds identified two blockers. Fine locks require native calls that the current guest configuration does not advertise. Hardware user walk with 12 CPUs grows the context by one page and hits the table-arena guard. The run217 monitor uses the existing execution paths.
- Both run217 files are on verified external USB Disk 1 partition 2. Size and SHA-256 readback passed. The run216 backups and receipt are in `build/yoga-vhe-run217/usb-backup-20261202-173735-323-run216/`. **Hardware NOT RUN.** Collect a sequence above 143 with `read-run190-log.ps1`, `read-gpu-report.ps1 -FaultDetails -BootTimeline`, and the APFS reader's `-GuiRun217`. Look for `YOGA_GUI_PANEL`, `YOGA_GUI_GUEST`, `slotN-host-profile.json` and the boot intervals. Physical output and any active frequency request remain unverified.

## run216 deployed — warm start with presentation counters (2026-12-02)

- The loader checks the installed run215 bundle and compiler CDHashes and boots without sending installation chunks. It keeps the same GPU monitor and 720 s observation window. The late observer takes two bounded, read-only AdrenoDisplay snapshots. It records whether the property was published, along with presents, copy errors, completed copies and bytes published to scanout.
- The arm64 EFI build, Bash 3.2 observer fixture and QEMU trust checks passed. The read-only APFS tool was rebuilt and now reads the exact WindowServer PID driver log as bounded text when requested. Linux fixture coverage does not establish the result of a macOS IORegistry query or a physical OLED frame.
- EFI swapped on verified external USB Disk 1 partition 2. It passed size and SHA-256 readback. The monitor digest remains 8d7d9c4249b28077b37d16ba45ac2c1471bb43991f6e586bf8b420df4aee9e74. Receipt and verified run215 backups are under build/yoga-vhe-run216/usb-backup-20261202-155348-378-run215. **Hardware NOT RUN.** Collect sequence above 142 and run the APFS reader with -GuiRun216. Compare install-free timing, the number of retired draws and YOGA_GUI_PANEL before interpreting a blank panel.

## run215 result — the first compositor commands retire without a GPU fault (2026-12-02)

- **Hardware RAN (SNAPLOG slot 141, sequence 142).** Confirmed snapdiag=215, successful install of the predicted plug-in and compiler CDHashes, and a WindowServer compiler ID matching the Actions build. The same 4,619-dword render retired all checkpoints and the final BR fence 0x534e7002 in 30.693 ms. There were zero GPU translation faults and zero IB errors. Total retired dwords were 4,620 across the startup self-test and the render. The physical panel frame remains unverified.
- WindowServer PID 417 logged a bounded 250 ms submission wait. The bounded APFS driver log contains one commit with four render passes and six draws to 2,880-wide targets of heights 60–192 pixels. AdrenoDisplayStats was unpublished when the driver sampled before the commit. The warning and snapshot leave the subsequent presentation and userspace submission notification unresolved. See build/yoga-vhe-run215/windowserver-driver-audit.txt.
- UEFI preflight took 6.279 s with 27 reads. Launchd boot arguments to observer startup took 92.946 s on the install boot. Early boot complete to first captured WindowServer output was 347.474 s, then 169.561 s to the Metal device. The sum was 517.035 s compared with 412.682 s on run214. The monitor completed at 721.353 s. See build/yoga-vhe-run215/.

## run215 deployed — signed global-address compiler with the run214 monitor (2026-12-02)

- Actions 46830430775 at b43c2f152f09e9a0de9ef24d11208dfbae2ee81c passed on xcode-27 with LLVM 22.1.8, pinned Mesa and the exact run209 plug-in source. The arm64e compiler compiled the empty fragment and both synthetic device-buffer programs on the X1-85 target. The concurrent API check reported no mismatches. Both the bundle and compiler passed strict signature checks. The verified archive and its manifest are in build/yoga-vhe-run215/. Plug-in CDHash 5d2070eef48690771db7b75c882fc2087ac5f1c2 and compiler CDHash f009a76d3938d00b88a30efe1444a3dee2fbcf03.
- QEMU passed 13 LLVM address cases, 27,028 async GPU checks and 55,328 pipeline checks. It also passed atomic insertion of the pinned signing entries and reconstructed the exact signed archive from all 20 transfer chunks with a SHA-256 match. Bash 3.2 passed fresh install, already installed, wrong compiler rejection, rollback, interruption recovery and observer handoff.
- Swapped the EFI on verified external USB Disk 1 partition 2 and read it back with SHA-256 84eedaa3600bf20b413bad8bd92bc46464732f0bd2e122eb20cd61b5e3bb3553. The run214 monitor was verified in place. Backup and receipt are in build/yoga-vhe-run215/usb-backup-20261202-152629-813-run214. **Hardware NOT RUN.** Collect sequence above 141 and look for snapdiag=215, the upgraded plug-in and compiler CDHashes, then the first real draw result after checkpoint 3 and an actual panel frame. The monitor and plug-in source were held constant for this compiler comparison.

## Offline AIR pointer fix after run214 (2026-12-02)

- The device-buffer lowering truncated LLVM GEP byte offsets to 32 bits and then zero-extended them before adding them to the GPU base. A displacement of -16 at 0x404d4be0 therefore produced 0x1404d4bd0 instead of 0x404d4bd0. The compiler source now carries a full 64-bit global address through GEP, pointer phi/select and memory operations. It preserves upper address bits for layouts with narrower GEP indices and leaves the UBO offset representation at 32 bits.
- The ARM64 QEMU fixture uses the production GEP arithmetic and LLVM 18 offset decomposition. It models the NIR integer builder and adapts the LLVM container type only in the fixture. It passed 13 cases including negative indices, a displacement above 4 GiB, struct layout, nested GEP and narrow-index wrap. Command and output are in build/yoga-x1e-metal-audit/check-global-gep.sh and global-gep-qemu.txt.
- The run214 fault address is outside the reported reference ranges. The isolated interval does not yet link its requester to this compiler defect. Run215 is the hardware comparison for the repaired compiler.

## run214 result — the first draw raises the SMMU read fault (2026-12-02)

- **Hardware RAN (SNAPLOG slot 140, sequence 141).** Fresh console confirmed snapdiag=214. WindowServer PID 213 initialized Metal and activated the compositor. Its first render (4,619 dwords, marker 0x534e7002) stopped with -75 after 8.338 ms. Only the one-dword startup self-test retired. No panel frame was confirmed.
- The monitor parked at checkpoint 3, after the copy prelude, preparation and first draw and before releasing draw 2. The GPU fault was a read at IOVA 0xd384eb00, FSR 0x80000402 and FSYNR0 0x1b0003. IB1 base 0x4000cd30 is package dword 844. No mapping, retained alias or sampled input range matched the faulting address. The interval is isolated. The hardware requester and exact evaluated pointer remain unknown.
- UEFI preflight took 6.294 s with 27 reads. Early boot complete to the first captured WindowServer log took 313.180 s, then 99.502 s to the first Metal device log, for 412.682 s total. The corresponding run213 interval was 430.807 s. Both used the installed compiler and plug-in. See build/yoga-vhe-run214/.

## run214 deployment — check SMMU status at every first-render boundary (2026-12-02)

- run213 first observed the fault at the check before the guest epilogue. run214 requires CPU acknowledgement after each interval of the first recognized render. On the observed shape, checkpoints 1 and 2 follow copies and render preparation, 3–8 follow draws 1–6, and 9 follows the guest epilogue. Report fence 0 if no checkpoint was reached. A sticky fault blocks the next interval. A fence and a fault record identify the first interval in which the monitor detected the fault. The final submission marker still represents the normal completion sequence.
- Only the traced flight has the 250 ms budget. ARM64 QEMU passed 27,028 async checks and 55,328 pipeline checks. The model injected both stopping and non-stopping faults in each of nine intervals, tested faults during CPU settling and checked expiration while parked. A normal slow-poll test completed after the ordinary 100 ms budget. Historical mode reproduced the run213 monitor hash and passed 26,895 async checks. The EFI link, Bash 3.2 guest stage and APFS text reader build passed. QEMU modeled the CP and fault registers. X1-85 shader execution and the panel still require hardware.
- The run214 monitor and EFI are deployed to external USB Disk 1 partition 2. Both passed size and SHA-256 readback. Backups and receipt are in build/yoga-vhe-run214/usb-backup-20261202-141211-420-run213. **Hardware NOT RUN.** Collect a SNAPLOG sequence above 140 with snapdiag=214 and read the fresh GUI report with build/adrenometal-volume-audit/read-post-run190-audit.ps1 -GuiRun214. Compare checkpoint fence, FSR, IB1 position and first visible frame. An expired wait without an FSR record is a handshake result.
- Source review also found that air2ir3 narrows global GEP offsets to 32 bits and zero-extends them when forming GPU addresses. A negative cumulative byte offset or one exceeding 32 bits can yield the wrong address. No sampled run213 pointer and offset established this as the fault source. The installed compiler was kept for the interval comparison.

## run213 result — SMMU read fault present before the guest epilogue (2026-12-02)

- **Hardware RAN (SNAPLOG slot 139, sequence 140).** Fresh console confirmed snapdiag=213. WindowServer PID 214 created a Metal device and activated the compositor. Its first render (4,619 dwords, 126 relocations, marker 0x534e7002) returned -75 after 5.978 ms. Only the startup self-test retired. The panel frame remains unverified.
- The fault was a read at IOVA 0xd082ef40 (FSR 0x80000402, FSYNR0 0x1f0003). In the run213 plan the monitor observed the fault at checkpoint 8, before it released either epilogue. Earlier intervals still ran without CPU acknowledgement. The recorded IB1 base was package dword 3730. It gives the GPU's state at capture and leaves the first faulty interval unresolved. No retained page mapping, alias, pointer base or sampled copy/input range matched the address.
- UEFI preflight took 6.249 s with 27 reads. Early boot complete to the first captured WindowServer log was 330.185 s, then 100.622 s to Metal device initialization, 430.807 s total. run212 measured 450.420 s on the same milestones once. Monitor time was 661.347 s. See build/yoga-vhe-run213/.

## run213 build — observe SMMU fault status before executing each completion stage (2026-12-02)

- In the QEMU CP model a non-stalling read error latched during copying, during drawing or in the 25-word epilogue can leave the same final BR marker. The run212 snapshot establishes the fault and final write, with timing inside the render unresolved.
- The checkpointed first render waits for monitor acknowledgement before entering the guest epilogue and again before entering the monitor's completion packets. The normal packet sequence and both final fences are retained. At each wait the monitor checks SMMU status and holds the ring for at least 250 us before acknowledging. An error or expired budget leaves the later commands pending. A fault that first appears during the final retirement check is now captured during both START and POLL.
- QEMU passed 26,895 asynchronous checks, including latched faults in three positions, faults and expiry while parked, and the final retirement race. The 55,328 pipeline checks, ARM64 EFI link, Bash 3.2 observer and APFS reader build also passed. Historical mode reproduced the run212 monitor digest exactly. The modified handshake's timing and visibility on the real GPU are hardware questions.
- Deployed the matching pair to external USB Disk 1 partition 2. Both sizes and SHA-256 hashes passed readback. run212 backups and the receipt are in build/yoga-vhe-run213/usb-backup-20261202-134424-757-run212. **Hardware NOT RUN.** Read a sequence above 139. For the expected eight checkpoints, phase 8 means waiting before the guest epilogue and phase 9 means waiting after it. The full marker indicates that the monitor completion path ran. Interpret an expired wait with no FSR entry as a handshake timeout.

## run212 result — final BR fence written with a latched translation fault (2026-12-02)

- **Hardware RAN (SNAPLOG slot 138, sequence 139).** Fresh console confirmed snapdiag=212. WindowServer PID 215 activated the Metal compositor. The first render used 4,619 dwords and 126 relocations. All eight checkpoints armed, with copy prelude ending at dword 27, and the final BR fence was 0x534e7002. Monitor status was still -75 at 6.804 ms, with GPU Timeout in the observer and only the self-test counted as retired. The panel frame remains unverified.
- The retained record is a read at 0xc282e700 (FSR 0x80000402, FSYNR0 0x1f0003). The MULTI bit is set and the stalled-status bit is clear. DART, the mirror, the history and all tested aliases are absent. No declared shader, UBO, texture-level-zero, index, fixed-function vertex, pointer base or copy range matched. IB1 BASE 0x400107c8 is package dword 4594. The last 25 dwords are consistent with the plug-in's epilogue length. A final fence and late IB base do not date the fault to that epilogue.
- Preflight was 6.084 s with 27 reads. Launchd boot arguments to observer was 35.626 s. Early boot complete to the first captured WindowServer log was 323.412 s, then 127.008 s to Metal initialization. Total 450.420 s, versus 455.117 s in the first complete run211 sample. See build/yoga-vhe-run212/.

## run212 deployment after a repeated run211 boot (2026-12-02)

- The USB still held the run211 pair before replacement. The repeat is SNAPLOG slot 137, sequence 138, with snapdiag=211 in the fresh console. WindowServer PID 199 submitted the same 4,619-dword IB, 126 relocations. Marker 0x534e7002 failed with -75 after 12.379 ms on the read at IOVA 0xc072e340 with FSYNR0 0x1f0003. The same prefix at dword 0 caused ordinary submission. No copy or previously sampled reference matched the fault address. Only the self-test retired.
- Repeat UEFI preflight was 6.080 s with 27 reads. The read-only APFS session report still contains the original run211 guest timestamps and PID 212. It cannot measure the new multi-user startup. The fresh console, GPU data, preflight and old guest report are under build/yoga-vhe-run211/retest-seq138.
- run212 is now on external USB Disk 1 partition 2. Both boot files passed size and SHA-256 readback. Verified run211 backups and receipt are under build/yoga-vhe-run212/usb-backup-20261202-131823-756-run211. **Hardware NOT RUN.** Collect SNAPLOG sequence greater than 138 and confirm snapdiag=212. Check the first submission result, the last BR fence and first visible frame. Compare startup timing with a fresh run212 guest report.

## run212 offline — reproduce and cover the real compositor prefix (2026-12-02)

- The old planner rejected the synthetic run211 shape at dword 0, exactly matching hardware. The new planner recognizes either a direct render prologue or a BR-only copy prelude followed by render restores. It accepts only direct mode and BR-only thread control. A transfer to BOTH is still rejected. It places a separate checkpoint after a copy prelude when the render's SET_MODE follows it, before the usual preparation, draw and finish checks.
- ARM64 QEMU covered a 4,619-dword synthetic package with the observed first header, three copies, six indexed draws using 16- and 32-bit indices, a packet crossing a 16 KiB page and ring wrap. It ran the complete path and verified fault markers at each of nine positions. The model exercises submission and mapping, without executing X1-85 shader instructions or panel scanout. The exact guest packet payload and GPU requester remain hardware evidence.
- Passed 26,734 asynchronous and 55,328 pipeline assertions, plus 755 wide-window checks and the isolated A7 high-address relocation test. The legacy mode reproduced the run211 monitor hash. ARM64 EFI link, trust fixture, Bash 3.2 observer, APFS text reader and all eight report sizes plus truncation passed. Results and a local matching loader and monitor are in build/yoga-vhe-run212/. **Hardware NOT RUN.** Offline only, no deployment.
- If a later run reports a nonzero prelude_end_dword, BR fence 0 covers staging, 1 covers render setup up to the first draw, 2–7 cover draws one through six, and 8 covers the epilogue. A final submission marker certifies the complete packet. With no separate copy prelude use the run210 fence numbering.
- The synthetic 206 MB EFI input still takes 27 reads when the firmware caps a request at 8 MiB, including with a 16 MiB buffer. A firmware model that returns 16 MiB needs 15 reads. Keep the current buffer for this candidate. The measured hardware delay was concentrated in multi-user startup.

## run211 result — captured the compositor package prefix rejection (2026-12-02)

- **Hardware RAN (SNAPLOG slot 136, sequence 137).** WindowServer PID 212 activated the Metal compositor. The first render had 4,619 dwords, 126 relocations, six draws and three CP_MEMCPY packets. Marker 0x534e7002 failed with -75 after 12.210 ms and WindowServer reported GPU Timeout. Only the one-dword startup self-test retired. No frame was verified.
- Checkpoint count 0, reason prefix, dword 0, word 0x70970001. Generated A7xx definitions decode this word as CP_THREAD_CONTROL with one payload dword. The payload was not logged. The source can put the BR-only uniform-staging prelude ahead of the render's SET_MODE. AdrenoIBPackage concatenates pass streams in order. The faulting IOVA 0xf274e340 is absent from DART, the mirror and the installation history. It lies outside all three copy ranges and all previously sampled references.
- UEFI preflight took 6.096 s with 27 reads. Launchd arguments to guest observer took 34.479 s. Early boot complete to first captured WindowServer log took 354.581 s, then 100.536 s to first Metal device. Their sum was 455.117 s, versus 391.933 s on run210. Monitor time was 661.354 s. See build/yoga-vhe-run211/.

## run211 build — admit inline UBO copies in the checkpoint planner (2026-12-02)

- CoreAnimation can stage an unaligned uniform-buffer binding with an inline CP_MEMCPY bracketed by write waits. The kext already validates this packet and both relocated extents. The run210 planner omitted CP_MEMCPY. This is a verified shape mismatch with the encoder, and the exact reason for the hardware fallback remains unknown.
- A structurally valid copy stays inside its original draw interval. The fault snapshot includes the number of copies, their highest encoded source and destination bases and match bits 6 and 7 for addresses within the corresponding source or destination ranges. If the planner falls back, it reports a reason, dword index and packet word. Count 0 still means no checkpoint was armed.
- The historical monitor mode reproduced run210 exactly. The candidate passed 26,544 A7xx async checks and 55,328 submission pipeline checks in ARM64 QEMU, including an inline copy, an unmapped copy source after the first draw, and fallback for a second thread-control packet. The seven report sizes, truncation fixture, APFS text reader, ARM64 EFI link and Bash 3.2 guest observer passed.
- Deployed the matching run211 pair to USB Disk 1 partition 2. Size and SHA-256 readback passed. The two run210 backups and receipt are in build/yoga-vhe-run211/usb-backup-20261202-121953-640-run210. **Hardware NOT RUN.** Collect the next SNAPLOG after sequence 136, plus the run211 observer. Match the last reached fence to the incomplete draw interval, then compare the fault address against the copy ranges. If the submission used the ordinary path, use the first recorded planner rejection.

## run210 result — first render faulted and the checkpoint planner fell back (2026-12-02)

- **Hardware RAN (SNAPLOG slot 135, sequence 136).** The guest verified the installed run209 plug-in and WindowServer PID 214 activated Metal compositing. The six-draw IB had 4,619 dwords and 126 relocations. Marker 0x534e7002 returned -75 after 5.474 ms. WindowServer reported GPU Timeout. Only the startup self-test retired. No panel frame was verified.
- The fault was a read at IOVA 0xc372e700 with FSR 0x80000402 and FSYNR0 0x1b0003. DART, SMMU, higher aliases, and earlier mapping history were absent. The six candidate pointer bases were mapped and none of the sampled ranges or pointer pages matched. Checkpoint count 0 and ring WPTR 89 confirm ordinary submission. The fallback reason was unavailable in the run210 layout.
- Preflight was 6.275 s with 27 reads. Launchd boot arguments to observer startup took 34.945 s with the bundle already installed (94.023 s on run209 during installation). Early boot complete to first captured WindowServer log took 299.312 s. Metal device initialization followed 92.621 s later. The two intervals total 391.933 s compared with 399.157 s on already-installed run208. This is a single comparison. The monitor returned at 661.351 s. See build/yoga-vhe-run210/.

## run210 build — locate the first fault within the compositor's draw sequence (2026-12-01)

- Keep the installed signed run209 Metal bundle and check its CDHash in the guest. The loader transfers zero upgrade chunks. The monitor budget is 660 s. Compare run210 boot timing with prior already-installed runs. run209 spent 94.023 s between the launchd boot-args log and observer startup during the one-time upgrade.
- On the first render after the startup IB, a bounded A7xx packet check can divide a direct BR pass at the first draw and at subsequent draw boundaries. The commands run from their original GPU addresses. Checkpoints use the existing BR fence with waits and clean writes, and the standard BR/BV completion sequence still ends the submission. Unsupported packet shapes use the original submission. The extra waits can change hardware timing.
- The extended IBFAULT1 record reports the trace marker, checkpoint count, last BR fence and status. On the six-draw workload, fence 0 means preparation failed before the first checkpoint, 1 means preparation finished, 2–6 mean one to five draws finished, and 7 means all six draws reached their checkpoint. Correlate the last marker with the start, draw/state group or epilogue that had not reached its checkpoint. The full submission marker is the final fence. Count 0 indicates the packet pattern was not traced.
- With checkpoints disabled the monitor reproduced the run209 digest and byte count. ARM64 QEMU passed 26,523 async IB assertions, including the injected faults before drawing, during drawing and at the end, and 55,328 pipeline checks. The six report sizes, truncation check, trust fixture, Bash 3.2 guest stage and APFS text reader build passed. QEMU modeled the ring and fences. GPU execution, presentation and boot timing are hardware measurements.
- Deployed the matching pair to USB Disk 1 partition 2 and verified sizes and SHA-256 hashes on readback. run209 backups and receipt are under build/yoga-vhe-run210/usb-backup-20261201-232657-239-run209. **Hardware NOT RUN.** Read the next SNAPLOG after sequence 135 and the run210 observer with build/adrenometal-volume-audit/read-post-run190-audit.ps1 -GuiRun210.

## run209 result — corrected render state reached the GPU and still faulted (2026-12-01)

- **Hardware RAN (SNAPLOG slot 134, sequence 135).** The stage installed and verified AdrenoMetal CDHash `b6a8ad052c83d1909c9de72cc55f9edc4ff611d3`. WindowServer PID 418 activated the Metal compositor. The first real render used 4,619 dwords and 126 relocations. Marker `0x534e7002` returned monitor status `-75` after 8.516 ms. WindowServer reported a GPU command-buffer timeout. Only the one-dword startup self-test retired. No frame or panel output was verified.
- CB0 faulted reading IOVA `0xd082e300` with FSR `0x80000402`, FSYNR0 `0x1b0003`, FSYNR1 `0x3`, and UCHE client selector `0x81`. The fault page was absent in the native DART and adopted SMMU, with no matching higher alias or earlier mirror installation. No invalidations were counted during the flight. The complete packet scan found six draws without fixed-function vertex fetch and six plausible driver-table pointer bases, all mapped. None of the sampled ranges or pointer pages matched the fault. The requester and draw remain unknown.
- EFI preflight took 6.084 s with 27 reads. From launchd boot arguments to observer start was 94.023 s, including the one-time upgrade. The first recorded WindowServer message followed guest early boot complete by 310.227 s. The first Metal device followed it by 97.655 s. The monitor returned at 727.358 s. Logs are in `build/yoga-vhe-run209/`.

## run209 build — install the corrected X1-85 render-state plug-in (2026-12-01)

- GitHub Actions run 46672000514 built and verified the signed arm64e bundle. The run209 loader pins its archive and CDHash `b6a8ad052c83d1909c9de72cc55f9edc4ff611d3`. The single-user stage checks the target Data volume UUID and old CDHash, installs the new bundle, and keeps the prior bundle under `/Library/GPUBundles/.yoga-a7xx-run209-backup` on that volume. The 20-chunk transfer round-trip, trust fixture, Bash 3.2 observer, signature-failure rollback, and interrupted upgrade retry passed. The asynchronous pipeline model passed 55,328 checks.
- The verified run208 monitor is paired with the new 18,782,720-byte EFI. Replaced the EFI on external USB Disk 1 partition 2 and verified both file sizes and SHA-256 hashes. The receipt and run208 pair backup are in `build/yoga-vhe-run209/usb-backup-20261201-225536-632-run208/`. **Hardware NOT RUN.**
- Collect the SNAPLOG after sequence 134 and the run209 observer. Confirm `YOGA_A7XX_UPGRADED`, then a retired real render IB and a visible first frame. The installation trial has a 720 s monitor window. Measure its one-time install separately when comparing startup time.

## X1-85 render-state correction and Metal input validation (2026-12-01)

- Pinned Mesa `bbeb2dca9feed6ac88d71234a9dc5ae8aeed4275` selects A7xx gen2 for chip ID `0x43050c01`. Its sysmem layout starts depth at 0 and color at `6 * 256 KiB = 0x180000`. The previous plug-in used half-size depth at `0x1e0000` and half-size color at `0x240000`. With the chip's cache sizes, color occupied 192 KiB within the old depth interval. The X1-85 device profile lacks the GMEM VPC attribute buffer enabled by newer variants.
- The plug-in now emits `RB_CCU_CACHE_CNTL=0xc0000000` for X1-85 in a type-4 packet, without the three GMEM VPC attribute writes. Context restore also clears queued UAV and bindless loads through the named A7xx `SP_UPDATE_CNTL` fields. Per-draw stage state still uses the stage mask. The A8xx packing and restore tests pass.
- The QEMU kernel validator passed the corrected register packets, followed by a VS address table relocation and indexed draws with both index widths, nonzero offsets, and pointers above 4 GiB. It also rejected index extents smaller than the declared DMA range. These are 755 ARM64 model checks. GPU execution, pixels and panel output require the physical X1-85. See `build/yoga-x1e-metal-audit/ccu-state.txt`, `rasterizer.txt` and `render-inputs-qemu.txt`. Build commit `2314d5bb1df16dd8373b3b7a3ad5daeb402ab7d5` was submitted to the private build repository, action run 46672000514.

## run208 result — first render still faults with mapped input pointer bases (2026-12-01)

- **Hardware RAN (SNAPLOG slot 133, sequence 134).** The compositor activated in WindowServer PID 214. The 4,675-dword render with 126 relocations stopped at read IOVA `0xc372eb40` with status `-75`, FSR `0x80000402` and FSYNR0 `0x1b0003`. The fault page has no recorded mirror installation, DART leaf, SMMU leaf or higher alias. The sole retired IB was the one-dword self-test.
- The complete scan decoded six draws with no fixed-function vertex fetches. It located six candidate graphics driver tables with six nonzero base pointers. All six passed both DART and SMMU checks. The fault matched none of the encoded ranges or pointer pages. The evidence leaves address arithmetic, other render state and hardware behavior in scope.
- EFI preflight was 6.080 s. The gap from early boot complete to the first captured WindowServer log was 300.937 s, then 98.220 s until the Metal device. Observer-to-compositor was 426.832 s and observer-to-GPU-timeout was 464.685 s. One sample at observer 491 s reported 159.92 s of cumulative WindowServer CPU time. Scope for boot optimization is in the multi-user interval. Monitor return was at 667.353 s. Logs are in `build/yoga-vhe-run208/`.

## run208 build — compare vertex and shader input addresses at the first render fault (2026-12-01)

- Compare the fault address with the vertex buffers selected by the draw's VFD fetch instructions. The scan records the number of draws with fixed-function fetching and the maximum declared vertex buffer base. Match bit 4 indicates a hit in a declared vertex buffer extent.
- Sample up to 64 inline VS/FS constant-buffer descriptors with the size, alignment and zero tail of the 384-byte graphics driver address table. Count nonzero candidate pointers and verify their bases against the readable DART bounds and corresponding SMMU leaf, without dereferencing the resources. Match bit 5 indicates a pointer base on the same 16 KiB page as the fault. The table shape is a heuristic. This sample does not derive shader-generated offsets or the lengths of device buffers. Treat the extra fields as partial when `input_refs_complete` is zero.
- With input sampling disabled the monitor reproduced run207 byte for byte. QEMU passed 26,444 ARM64 checks, including a vertex range above 4 GiB, read-only and writable mapped table pointers, absent or mismatched leaves, and packet and table boundaries. The synthetic report tests decoded 112-, 248-, 280-, 360- and 424-byte fault records and rejected truncation. The EFI link, trust fixture, Bash 3.2 observer and volume audit reader build passed.
- Deployed the matched run208 pair to USB Disk 1 partition 2 and verified both sizes and SHA-256 hashes on readback. The receipt and verified run207 backup are in `build/yoga-vhe-run208/usb-backup-20261201-221542-866-run207/`. **Hardware NOT RUN.** Collect the next SNAPLOG after sequence 133 and the run208 guest observer. If the first draw faults again, read `input_refs_complete`, match bits 4 and 5, and the count and first base of the candidate pointers that fail mapping validation.

## run207 result — no GUI, fault outside the four encoded reference classes (2026-12-01)

- **Hardware RAN (SNAPLOG slot 132, sequence 133).** WindowServer PID 215 brought up the signed A7xx Metal plug-in and activated the compositor. The one-dword self-test retired. The first actual render (4,675 dwords, 126 relocations) faulted reading `0xd354eb40` and WindowServer reported a GPU command buffer timeout. The fault page was absent from DART and the adopted SMMU, with no preceding mirror install recorded for the page.
- The run207 scanner decoded six draws and matched none of the declared shader, constant-buffer, linear texture level-zero or index ranges. The maximum reported shader base was `0x40c0c000`. The log leaves open VFD access and shader-computed addresses through device pointers.
- EFI preflight was 6.081 s with 27 reads. First EL2 sync took 7.105 s. Guest early boot completed 55.302 s after the launchd boot-args line. The first recorded WindowServer message followed 296.460 s later, and the Metal device followed that message by 103.559 s. The observer-to-Metal-device, compositor and GPU-timeout times were 420.037, 431.402 and 468.775 s. Both process-CPU probes timed out. The next speed experiment needs evidence from the multi-user interval, where the largest observed delays are. Recorded temperature was 42.8 °C before entry and 76.4 °C at return. See `build/yoga-vhe-run207/slot132-summary.json`, `gpu-fault.json`, `slot132.txt`, and `gui-runtime.txt`.

## run207 build — compare first render package addresses with the GPU fault (2026-12-01)

- At the first asynchronous GPU translation fault, the monitor records the package geometry and scans the hardware-command metadata for shader instruction ranges, direct constant-buffer descriptors, linear 2D level-zero texture ranges, and index buffers. It validates each metadata read against a readable, read-only native DART leaf and the corresponding adopted SMMU mirror entry within guest RAM. It reports the maximum base in each class, the number of decoded draw packets, and a fault address match mask. Bits 0–3 are shader, constant buffer, texture and index. `refs_complete=0` means the scan did not finish. A complete scan covers these encoded fields. Dynamic shader addresses and other texture levels are outside this sample.
- The ARM64 build reproduced run206 byte for byte with address sampling disabled. QEMU passed 26,418 asynchronous IB checks, including four reference classes, a UBO above 4 GiB, an address outside all tested references, and refusal for truncated, bad-parity or unmapped metadata. PowerShell decoded 112-, 248-, 280- and 360-byte fault layouts and rejected a truncated record. The existing signed plug-in and 8 MiB EFI pre-read remain selected. Bash 3.2 and the signed-bundle staging path passed their host checks.
- Deployed the matched pair to external USB Disk 1 partition 2 and verified both SHA-256 digests on readback. The backup of run206 is in `build/yoga-vhe-run207/usb-backup-20261201-214423-779-run206/`. **Hardware NOT RUN.** Read the next SNAPLOG after sequence 132 and collect the run207 GUI observer. Compare `refs_matches` only after validating the package and `refs_complete`. The nominal monitor budget remains 660 s.

## run206 result — first render faulted at a page that had never been mirrored (2026-12-01)

- **Hardware RAN (slot131/seq132).** WindowServer PID 214 activated the Metal compositor. The first render repeated 4,675 dwords and 126 relocations. The monitor returned `-75` for marker `0x534e7002` after 5.278 ms. WindowServer reported a GPU command-buffer timeout. One self-test dword retired and the first rendered frame remains unverified.
- The GPU read translation fault moved to `0xd372eb00`. Its DART leaf and neighbors, all four SMMU leaves, and all six higher alias samples were empty. The low-window mirror history reports `valid=1`, `seen=0`, `lower=0x40c0c000`, and `upper=0`. No TLB invalidations were counted during the flight. This rules out an earlier valid mirror mapping for this 16 KiB page in this boot. The extent of the intended render resources and the origin of the requested address are still unknown. See `build/yoga-vhe-run206/gpu-fault.json` and `gui-runtime.txt`.
- The actual Yoga EFI accepted the 8 MiB reads. The file read count dropped from 52 to 27, read time from 5.276 s to 5.226 s and total preflight from 6.329 s to 6.284 s. Observer-to-Metal-device was 436.230 s, compositor activation 443.599 s and GPU timeout 483.749 s. The observer began 36.269 s after the launchd boot-args line. See `build/yoga-vhe-run206/slot131-summary.json` and `slot131.txt`.

## X1-85 GPU port audit and startup breakdown (2026-12-01)

- The Yoga uses X1-85 `0x43050c01`. The installed compiler reports `a7xx-43050c01`, and the A7xx register encoder and CCU packing have dedicated paths. Real hardware verified ring startup, a fence and a one-DWORD IB, along with kext, display service and Metal bundle startup. Runs203–205 submitted the first 4,675-DWORD render IB. None of these runs verified that render's fence, output pixels or panel presentation.
- A first rendering read failed address translation in runs203–205. Run205 had neither a native DART leaf nor SMMU leaves for the faulting page, no corresponding high aliases, and no TLB invalidations during the flight. The faulting virtual address varied across boots. The evidence leaves open a missing or previously removed mapping and a generated GPU address outside the intended resource. The monitor gets the package base and length after kext resolution and cannot attribute the fault to a particular resource from that alone.
- Correction to the requester attribution. The generic Linux decoder reads UCHE client ID 1 as `BR_SP` for MID 3. `q1n1/platform/uefi/yoga-gpu-sqe.h` also initializes `UCHE_CLIENT_PF` to the exact captured `0x81`, and Mesa's register definition identifies the low byte as `PERFSEL`. The capture does not independently establish the exact client or shader. Keep the raw fields in the report and use the address and resource information for attribution.
- The current CPU-side suite passed 741 wide-address checks, 55,328 asynchronous kext-pipeline model checks, two targeted CCU packing cases with reproduction of the original A7xx error, eight rasterizer cases per family, and 47 display-copy plus 351 cursor checks. The display fixture used a host-only CommonCrypto-to-OpenSSL header shim for hashes. See `build/yoga-x1e-port-audit/`. The QEMU command processor is a model and has no X1-85 shader execution or panel output. The existing host CoreAnimation package capture also requires macOS build 26A428 for the matching pipeline.
- Run202/203/204/205 observer-to-Metal-device times were 434.91/442.80/426.81/446.28 s, and observer-to-compositor was 442.91/456.47/437.58/457.58 s. The run205 cache appeared at 483.71 s and the first command-buffer timeout at 496.92 s. The run205 monitor reached its deadline at 661.35 s. The current signed bundle is verified from single-user boot each trial, while the new device and compositor appear several minutes later. Run205 AMU deltas over 36 full intervals ending at 135–660 s correspond to 2.98–3.30 GHz average per interval on the sampled core. This does not represent an all-core frequency trace.
- Keep the installed plug-in and run206 as the next controlled hardware measurement. The new page-history field and the EFI read-count comparison require the actual Yoga. Use the exact matching build and preserve the same plug-in. That run can establish whether the fault page ever had a mirror leaf. A known earlier leaf calls for lifetime and range tracing. An unseen page calls for resolving the first render's shader, UBO and texture intervals and comparing with the actual command buffer. A separate CPU-authored surface followed by clear, untextured shader and textured/indexed shader probes can establish pixel output independently of WindowServer.
- For runtime boot optimization, profile the multi-user interval up to the first Metal device before tuning shader cache or changing P-states. Compare normal boot of the already-qualified plug-in against the diagnostic single-user path as a separate trial with per-stage timestamps. The optional built-in shader cache pack may reduce late compile time once the render path is correct. It does not cover the measured time before the first device.

## run206 build — preserve GPU mapping history and test wider EFI reads (2026-12-01)

- The monitor records each low-window 16 KiB page that received a valid SMMU mirror entry. This covers `[0x40000000, 0x100000000)`. On the first recorded fault in that window, the report includes `history_valid`, `history_seen`, and the nearest preceding and following pages ever mirrored. The bitmap survives unmap and only tracks the current boot. Its granularity is 16 KiB, so a set bit can come from another 4 KiB slice in the same page. Submission, translation and recovery still follow the existing paths.
- The EFI loader tries an 8 MiB pre-read allocation, falls back to 4 MiB if that allocation fails, and retains direct reads if both allocations fail. EFI verifies the full image digest as before. With the run205 byte count, QEMU recorded 27 file reads when the modeled firmware returned 8 MiB and 52 reads with a 4 MiB cap. Actual Yoga read counts and time remain hardware measurements.
- `build/yoga-vhe-run204/build-monitor.py --run 206` reproduced the run205 monitor with the new option off before building run206. `build/yoga-vhe-run199/build-run199.py --observe-installed=206` passed the ARM64 EFI link and pinned trust fixtures. QEMU passed 2,500 Adreno mirror checks and 26,397 A7xx wide-window asynchronous IB checks. All three report layouts and the Bash 3.2 guest-stage fixture passed. Evidence is in `build/yoga-vhe-run206/`.
- Deployed the matched run206 monitor and loader to USB Disk 1 partition 2, with size and SHA-256 verified on readback. The verified run205 pair and receipt are in `build/yoga-vhe-run206/usb-backup-20261201-200605-739-run205/`.
- The hardware capture is recorded above. `history_valid=1` and `history_seen=0` means the monitor never published a mirror leaf for that 16 KiB page in this boot.

## run205 result — GPU read from an unmapped page during the first render (2026-12-01)

- **Hardware RAN (slot130/seq131).** WindowServer PID 215 activated the Metal compositor. The first rendering IB contained 4,675 dwords and 126 relocations. Marker `0x534e7002` returned `-75` after 6.478 ms and WindowServer reported a command-buffer timeout. The one-dword startup IB retired. A displayed frame is unverified.
- The rendering read fault was at `0xd372e300` with FSR `0x80000402`, FSYNR1 `0x3` and UCHE client register `0x81`. The register value matches the loader's initialization value. The native DART page and its immediate neighbors, all four mirror leaves and all three tested higher aliases were absent. No invalidations were counted during the flight. The exact requester and resource are still unknown. See `build/yoga-vhe-run205/gpu-fault.json`, `gui-runtime.txt`, and `slot130.txt`.
- EFI preflight took 6.329 s, guest load 6.239 s, firmware reads 5.276 s across 52 calls, and the image hash 0.869 s. The observer started about 35 s after the launchd boot-args log. Metal compositor activation followed about 458 s after observer startup. The monitor returned at 661.355 s. See `build/yoga-vhe-run205/slot130-summary.json`.

## run205 build — identify the GPU request and compare native DART with SMMU (2026-12-01)

- The first-fault report now includes CB0 FSYNR1, powered A7xx UCHE and CP IB progress registers, and the native DART descriptor for the fault page and its two neighbors. The native lookup bypasses the DART memo. For a fault below 4 GiB, it also captures native and SMMU leaf entries at the same low 32 bits in each higher 4 GiB region. The SMMU alias reads require the corresponding parent descriptors to point to the known active tables.
- QEMU passed 26,395 A7xx wide-window IB assertions, including a missing low leaf with an active high alias and the source register snapshot. The extracted native DART sampling function passed 11 cases with memo enabled and 11 with memo disabled. Synthetic 112-byte and 248-byte `IBFAULT1` records both passed the reader. The build with detailed diagnostics disabled reproduced run204 byte for byte. The ARM64 monitor/EFI build and Bash 3.2 guest-stage fixture passed.
- An isolated QEMU A7xx relocation fixture retained the high address bits above 4 GiB for both a UBO with a size tag and a color render target. See `build/yoga-vhe-run205/qemu-a7xx-wide-reloc.txt`. The fault's actual resource and GPU requester are still pending the hardware capture.
- Deployed both run205 files on external USB Disk 1 partition 2 and verified their SHA-256 digests on readback. The previous pair and receipt are under `build/yoga-vhe-run205/usb-backup-20261201-192320-034-run204`. The trial verifies the existing plug-in and uses a 660 s monitor budget.
- The hardware capture is recorded above. A valid readable DART descriptor covering the faulting slice alongside an empty mirror would indicate a mirror gap. A valid high alias would justify checking for lost high bits.

## run204 result — the first rendering read had no SMMU leaf mapping (2026-12-01)

- **Hardware RAN (slot129/seq130).** The guest verified the already installed plug-in. WindowServer PID 213 activated the Metal compositor. The first rendering IB again contained 4,675 dwords and 126 relocations, with marker `0x534e7002`. It reported monitor status `-75` after 8.001 ms and the GUI log reported a command-buffer timeout. GPU telemetry counted one retired dword from the startup IB and one rendering IB error. A panel frame remains unverified.
- The captured CB0 fault is a read translation fault at IOVA `0xd082eb00`, FSR `0x80000402`, FSYNR0 `0x1f0003`, sGFSR zero. Adopted TTBR0/TCR matched, L1 and L2 were valid table entries, and all four 4 KiB leaf entries in the 16 KiB guest page were zero. The active-flight counters record zero invalidations. This identifies the absent mapping at the fault. The native guest DART descriptor and requesting GPU client were not in run204's report. See `build/yoga-vhe-run204/gpu-fault.json`, `gui-runtime.txt` and `slot129.txt`.
- Launchd boot args to observer startup fell from about 94.5 s in run203 to 34.1 s in run204 after skipping the initial transfer and install. UEFI preflight was 6.320 s, including 6.237 s for guest load. Both builds used 52 EFI reads and the monitor returned after 661.349 s in run204.

## run204 build — capture the SMMU mirror at the first rendering fault (2026-12-01)

- The optional `IBFAULT1` report captures the first async IB fault's marker, FSR, FAR, syndrome, CB0 TTBR0/TCR and the known mirror L1/L2 entries plus all four 4 KiB leaf entries in the faulting 16 KiB guest page. The capture happens in the failed poll or START while the fault is latched. It reads only the adopted table and known pool slots. `IBASYNC1` retains its previous format and the command return and recovery behavior remain intact.
- QEMU passed 26,390 async IB model assertions with A7xx and the wide VA window. The injected single missing 4 KiB leaf is retained after the modeled fault clears. The standard model passed with and without the diagnostic enabled. The host passed both report decoders with synthetic data, the ARM64 monitor/EFI build, and the Bash 3.2 observer fixture. The build without diagnostics exactly reproduced the run203 monitor hash. Evidence is in `build/yoga-vhe-run204/qemu-a7xx-fault.txt`, `qemu-ib-fault.txt`, `monitor-build.txt` and `host-validation.txt`.
- The monitor and EFI were deployed as a matched pair to external USB Disk 1 partition 2. Both SHA-256 values were verified after replacement. The previous pair and receipt are under `build/yoga-vhe-run204/usb-backup-20261201-172930-009-run203`. The 660 s trial verifies the already installed plug-in and skips package transfer.
- **Hardware NOT RUN.** Read the first new SNAPLOG after sequence 129 with `read-gpu-report.ps1 -FaultDetails` and collect the GUI log with `read-post-run190-audit.ps1 -GuiRun204`. Compare the recorded FAR against the captured translating levels and monitor the first actual rendering completion and panel frame.

## run203 result — first rendering IB reached the GPU and faulted (2026-12-01)

- **Hardware RAN (slot128/seq129).** The guest installed AdrenoMetal CDHash `3462b7c65c02ec9c71d80505ef36bb9d4f251ec3`. WindowServer PID 420 activated the Metal compositor and compiled shaders. The first rendering IB reached the ring with 4,675 dwords and 126 relocations. The previous rasterizer exception is absent from the captured stream.
- Marker `0x534e7002` returned monitor status `-75` after 9.231 ms. CB0 recorded a read translation fault at IOVA `0xd372ef40` with FSR `0x80000402`, FSYNR0 `0x1b0003` and sGFSR zero. The IB package started at IOVA `0x4000c000`. The active-flight counters record zero TLB invalidations. WindowServer reported the result as a command-buffer timeout. The report counted two ring submissions, one retired dword from the startup IB and one IB error. A panel frame is unverified. See `build/yoga-vhe-run203/slot128.txt`, `gui-runtime.txt` and `gpu-fault.json`.
- The UEFI preflight took 6.337 s, including 6.241 s for guest loading. The 52 firmware reads took 5.276 s and SHA-256 took 0.869 s. From the launchd boot-args line to the observer start elapsed about 94.5 s on the first plug-in upgrade. Monitor runtime was 721.356 s and endpoint temperatures were 37.2°C and 80.8°C.

## run202 result — successful shader compilation followed by an A7xx draw exception (2026-12-01)

- **Hardware RAN (slot127/seq128).** WindowServer PID 211 activated the Metal compositor 442.9 s after the observer started. MTLCompilerService logged four successful requests, including the first specialization at 26.229 s. AdrenoMetal compiled two local shader cache misses and reached the indexed draw encoder. At observer elapsed 551.7 s, `RB_VIEWPORT_ZCLAMP_MIN[1] outside its 1 entries` raised `NSInternalInconsistencyException`. A new WindowServer PID 391 then appeared. Evidence is in `build/yoga-vhe-run202/gui-runtime.txt`.
- GPU counters still showed one one-dword startup IB, one fence and zero IB errors or faults. Panel presentation remains unverified. The monitor returned after 661.350 s. The 6.338 s UEFI preflight included 6.243 s of guest loading with 52 EFI reads, 5.279 s in the read calls and 0.870 s in SHA-256. Endpoint temperatures were 46.0°C and 82.8°C.

## Next A7xx plug-in — QEMU regression before hardware (2026-12-01)

- `DrawEncoding.m` emits the A7xx RB depth clamp pair once and retains the per-viewport GRAS writes and the A8xx RB arrays. `build/yoga-vhe-run203/check-rasterizer.py` reproduced the run202 exception with the original source in `qemu-aarch64` 8.2.2. Both corrected GPU families passed eight rasterizer state combinations with exact register address, value and multiplicity checks. This runs the extracted CPU-side register encoder with synthetic Metal state and checks its emitted register list. GPU submission and panel presentation are hardware checks.
- The production EFI read-ahead routine passed refill, error, short-read and fallback tests under QEMU. A synthetic 206,258,888-byte stream confirmed that increasing the buffer from 4 MiB to 8 MiB reduces count from 52 to 27 if the firmware returns 8 MiB, and stays at 52 if it caps requests at 4 MiB. Actual transfer speed awaits hardware measurements. The output is in `build/yoga-vhe-run203/qemu-image-read.txt`.
- The dedicated build branch `codex/yoga-a7xx-zclamp` at `7decc44` passed the native C fixture, arm64e build and signing checks in [Actions run 46582756206](https://github.com/ccmd16/macos-driver-for-xelite/actions/runs/46582756206). The artifact and archive SHA-256 values were rechecked after download. Running `python3 build/yoga-vhe-run199/build-run199.py --upgrade=203` with the signed archive passed the EFI link, pinned trust checks, exact 20-chunk transfer, Bash 3.2 observer, and installation retry/rollback tests. The installer preserves the previous bundle under `/Library/GPUBundles/.yoga-a7xx-run203-backup` on Data.
- The 18,782,720-byte run203 EFI was deployed to external USB Disk 1 partition 2 and read back with SHA-256 `cbdc04c8a5f6513fe9bf26a5b91d38238f203aa3f3f84358639e0abfa9f2d2e3`. The loader receipt and verified run202 backup are under `build/yoga-vhe-run203/usb-backup-20261201-133555-922-1463ec7e`. The first upgrade trial has a 720 s monitor budget to allow for the transfer.
- **Hardware NOT RUN** for the corrected plug-in. After hardware boot, read SNAPLOG sequence greater than 128 and use `read-post-run190-audit.ps1 -GuiRun203` to collect GUI reports. Check `YOGA_A7XX_UPGRADED`, the first indexed rendering submission, a completed fence and a presented frame.

## run202 build — measure late shader compilation progress (2026-12-01)

- The monitor budget is 660 s, up from 540 s. The guest observer runs for up to 640 s after launch, subject to the monitor budget. It records bounded WindowServer and MTLCompilerService process state and cumulative CPU samples from observer elapsed 430 s, and includes compiler messages in the existing filtered stream.
- ARM64 EFI, pinned trust table, Data volume, Bash 3.2 run201/run202 observer fixtures, and the read-only APFS audit build passed. The manifest pins the same monitor and installed plugin as run201.
- Deployed the 303,616-byte EFI to external USB Disk 1 partition 2. Readback SHA-256 `1463ec7e9b41ffae9b4b655b0d39f4cf46110f8e5af7b9b7962ebfe67766161a`. Receipt and verified run201 backup are in `build/yoga-vhe-run202/usb-backup-20261201-125424-217-65593344`. **Hardware NOT RUN.**
- After boot, read SNAPLOG sequence greater than 127 and fetch the Data observer reports with `build/adrenometal-volume-audit/read-post-run190-audit.ps1 -GuiRun202`. Compare CPU deltas for matching PIDs and correlate them with shader messages, GPU submissions and panel presentation.

## run201 result — compositor active and Metal compiling a shader (2026-12-01)

- **Hardware RAN (slot126/seq127).** The observer reconnected after the first stream exited with status 0. WindowServer PID 215 was running at the first completed checkpoint with one launch and no previous exit. It created the Adreno Metal device, activated the Metal compositor, reported `Metal failed to load binary archive`, and logged `Metal Compiling Shader`. The shader event arrived about 450 s after the observer started. The captured stream contains no recurrence of the CCU encoding exception.
- GPU counters recorded one one-dword startup IB, one fence and zero IB errors or faults. The monitor returned after 541.360 s. A completed shader compile, real rendering submission and panel image are unverified.
- UEFI preflight was 6.533 s. Image load was 6.437 s across 52 reads, including 0.871 s for SHA-256. Endpoint temperatures were 46.4°C and 82.8°C. Evidence is in `build/yoga-vhe-run201/slot126.txt`, `slot126-summary.json`, `gui-runtime.txt` and `gpu-report.json`.

## run201 build — keep the WindowServer observer running across early log exits (2026-12-01)

- The GUI observer reopens the filtered live stream after any exit until the time or file-size limit. Three bounded, asynchronous `launchctl print system/com.apple.WindowServer` checkpoints record PID, state and last exit code. The installed signed bundle checks and 540 s monitor budget remain as in run200.
- Host validation reproduced a log child that writes only a header and exits with status 0. Under Bash 3.2.57 the observer reconnected, recovered the mock WindowServer line, and reported PID 217. Trust-table and Data-volume checks, the ARM64 EFI build, and read-only audit builds passed.
- The 302,080-byte run201 EFI was deployed to external USB Disk 1 partition 2 and verified with SHA-256 `65593344032bd82d7c777984fe63576e0daa0d2cfee35f2ee3d799ba351e7390`. Receipt and run200 backup are in `build/yoga-vhe-run201/usb-backup-20261201-123211-0f20f2f2`.

## run200 result — loginwindow and display driver started (2026-12-01)

- **Hardware RAN (slot125/seq126).** The loader entered the guest and the single-user stage verified the installed fixed plug-in. It reported `YOGA_A7XX_ALREADY_INSTALLED` and `YOGA_GUI_STAGED`. Serial shows `loginwindow[211]`, AdrenoDisplay startup and four IOMFB clients. GPU counters show one one-dword startup IB, one fence and zero IB errors or faults. No real rendering submission or panel image was confirmed.
- The Data observer started at 04:05:14 UTC, about 34 s after the launchd boot-args line. Run199 took about 94 s over the same interval. The run200 `log stream` child exited with status 0 at observer elapsed 47 s. Its 661-byte report holds only the predicate and table header. This leaves WindowServer's later state and the run198 exception unobserved in run200.
- The monitor returned after 541.355 s. Image load was 6.408 s including 0.871 s for SHA-256, with 52 reads. UEFI preflight took 6.503 s and endpoint temperatures were 46.4°C and 82.8°C. See `build/yoga-vhe-run200/slot125.txt`, `slot125-summary.json`, `gui-runtime.txt` and `gpu-report.json`.

## run200 build — observe the installed A7xx fix without reinstalling (2026-12-01)

- The loader verifies the same image and trust pins as run199. The single-user stage checks the existing signed bundle and immediately starts the focused WindowServer log stream. This loader has zero archive chunks. Periodic `lsof` and registry polling are omitted. The 540 s monitor budget is unchanged.
- The ARM64 EFI build, Bash 3.2.57 detached observer fixture, trust-table check and Data-volume fixtures passed. Deployed EFI SHA-256 `0f20f2f22263d40d66d5aed5dcd1d7d5717735ac2bf5541a2dec4b3cec6fd58e`, 300,544 bytes, verified on external USB Disk 1 partition 2. Receipt and run199 EFI backup are in `build/yoga-vhe-run200/usb-backup-20261201-120140-e2ad3542`.

## run199 result — installed bundle loaded before the trial ended (2026-12-01)

- **Hardware RAN (slot124/seq125).** The guest received all 18,471,319 bytes and confirmed `YOGA_A7XX_UPGRADED 95f21ca8597fbb6fccf9da24678e0d64d6e16e82` and `YOGA_GUI_STAGED`. WindowServer PID 428 created the Adreno Metal device. The captured stream has no compositor activation or recurrence of the run198 CCU exception. GPU counters show one startup IB of one dword, one fence and zero GPU faults. Panel output and the first real render remain unverified.
- From launchd's boot-args log to the observer start, elapsed time was about 94 s, compared with about 30 s in run198. The monitor returned after 541.356 s. Run199 image load was 6.240 s including 0.869 s for SHA-256, with 52 reads. Preflight took 6.335 s and endpoint temperatures were 44.8°C and 82.4°C. See `build/yoga-vhe-run199/slot124.txt`, `slot124-summary.json`, `gui-runtime.txt` and `gpu-report.json`.

## run199 handoff — try the signed A7xx CCU fix on the Yoga (2026-12-01)

- The EFI verifies the run198 guest image SHA-256 and matches the in-memory trust cache against the pinned stock cache plus both run172 entries. It adds exactly the CDHash `95f21ca8597fbb6fccf9da24678e0d64d6e16e82` and retains both existing entries. The on-disk guest image and monitor are unchanged. EFI reports `YOGA METAL TRUST INPUT MISMATCH` if validation fails before guest entry.
- The single-user installer verifies the Data UUID, archive SHA-256 and strict code signatures. It backs up the previous plug-in at `/Library/GPUBundles/.yoga-a7xx-run199-backup/AdrenoMetal.bundle` on Data, checks the installed candidate, and restores the old bundle if the install fails. It reuses run198's WindowServer log collection and the 540 s monitor budget.
- The host passed the 20-chunk transfer round-trip, exact trust row insertion and rejection, Data volume checks, Bash 3.2.57 script parsing and upgrade/rollback scenarios, and the ARM64 EFI build. The EFI was installed on external USB Disk 1 partition 2 at `F:\EFI\q1n1\snapboot-boot-yoga.efi`, verified at 18,783,232 bytes and SHA-256 `e2ad35420da0ccde8d96fbb0b481e0f5ad46cb70077cab2f4de74fcd1eb9971d`. The run198 backup and receipt are in `build/yoga-vhe-run199/usb-backup-20261201-113649-0d25ddb6`.

## run198 result — WindowServer reached the Metal compositor (2026-12-01)

- **Hardware RAN (slot123/seq124).** WindowServer PID 213 created `AdrenoMTLDevice` and logged `Metal compositor activated`. Its first render-pass setup raised `NSInternalInconsistencyException` in `AdrenoDrawBug → emit_restore → adrenoEmitPrologue` with `RB_CCU_CACHE_CNTL.COLOR_OFFSET: 0x240000 does not fit in 9 bits`. WindowServer restarted as PID 369. The GPU recorded one 1-dword startup submit and one fence. Panel output is unverified.
- The read-only APFS report reader now retains complete lines before invalid or missing bytes. It recovered 1728 of 1810 bytes from the observer report and 11149 of 11704 bytes from the WindowServer stream. Crash evidence is in `build/yoga-vhe-run198/gui-runtime-recovered.txt`, lines 145–163.
- The A7xx Metal plug-in now packs color and depth GMEM address bit 21 in the dedicated high fields of `RB_CCU_CACHE_CNTL`. The Linux ARM64 host regression exercises the production packing function and generated register definitions. `python3 build/yoga-vhe-run198/check-ccu-packing.py` reproduced the old field error and verified `0x203e0404` for A7xx and `0xd0c01240` for A8xx. The patch is in `Snapintosh/gpu/adreno-kext/plugin/AdrenoMetal/AdrenoDrawCommands/SharedPassState.m`.
- The monitor returned normally at 541.357 s. UEFI preflight took 5.429 s and guest load took 5.341 s. The buffered reader issued 52 firmware reads. Endpoint temperatures were 44.0°C and 79.6°C. See `build/yoga-vhe-run198/slot123-summary.json` and `gpu-report.json`.
- **GPU fix hardware status: NOT RUN.** The signed replacement built successfully in the private [A7xx Actions run](https://github.com/ccmd16/macos-driver-for-xelite/actions/runs/46568335176). The `xcode-27` runner verified the arm64e bundle, strict signatures and the CCU packing regression. The job reused the qualified compiler runtime byte for byte.
- The [build artifact](https://github.com/ccmd16/macos-driver-for-xelite/actions/runs/46568335176/artifacts/15448253915) contains `AdrenoMetal-a7xx-ccu-fix.tar.gz`. Build SHA-256 `764372448302abc4b2b49ae2cec1e06229c8e6bb548762a4030bbe648ab8a9d6`. The new plug-in CDHash is `95f21ca8597fbb6fccf9da24678e0d64d6e16e82`. The compiler runtime CDHash remains `d1237ab64032690d7bb7241d2532c36f0327fc50`. Guest acceptance of the new plug-in CDHash is unverified. No new EFI or Metal bundle was deployed.
- The downloaded ZIP and bundle archive passed SHA-256 verification. The local bundle archive is `build/yoga-a7xx-actions/artifacts/46568335176/AdrenoMetal-a7xx-ccu-fix.tar.gz`.

## run198 build — narrow crash logging and verify Metal loading independently (2026-12-01)

- The unified-log predicate keeps WindowServer graphics, error and termination messages, plus the project's Adreno subsystem and WindowServer messages from launchd, ReportCrash and ReportCrashService. Routine mode listings exceeded the run197 capture's useful window.
- Once WindowServer reaches running, a separate `osascript` process checks AdrenoMetal bundle preflight, `MTLCreateSystemDefaultDevice()`, and explicit `NSBundle` load in that order. Results record the returned Metal device name or the bundle error domain, code and message. These observations describe the diagnostic process. PID-scoped WindowServer sampling continues independently.
- ARM64 EFI, Bash 3.2.57 with mocked macOS commands, JavaScript syntax, PowerShell syntax and the read-only APFS auditor build passed. The 304128-byte EFI was deployed and verified on external USB Disk 1 partition 2. SHA-256 `0d25ddb6aedd4bbb01a199962b8d94371eba5334dded59328a1c953919ca810e`. Backup and receipt are in `build/yoga-vhe-run198/usb-backup-20261201-102235-56101713`.
- The build retained the 540 s monitor budget and 4 MiB image reader. It captured three fixed Data report paths through `build/adrenometal-volume-audit/read-post-run190-audit.ps1 -GuiRun198`.

## run197 handoff — capture the WindowServer failure and correct the GPU registry selector (2026-12-01)

- The detached sampler queries IOKit class `AdrenoAcceleratorX2` for the published Metal plugin properties. A separate, size-capped unified-log stream filters WindowServer, the project's Adreno subsystem, and WindowServer-related launchd and ReportCrash messages. The stream starts before the first job poll and can retry if the early log stream exits.
- ARM64 EFI and read-only APFS auditor builds passed. The GNU Bash 3.2.57 fixture verified the generated stage, simulated plugin mapping, corrected registry selector, and the independently written WindowServer stream. The monitor budget is 540 s and the 4 MiB reader is enabled.
- The 301568-byte EFI was deployed and verified on external USB Disk 1 partition 2. SHA-256 `561017139434d2db0965bb238bab4abbea0a912330e9c6543bf2fe5c7430d48e`. Backup and receipt: `build/yoga-vhe-run197/usb-backup-20261201-100141-df58d5e0`. **Run197 hardware status: NOT RUN.**
- **Hardware RAN (slot122/seq123):** the IOKit service was registered and active with `MetalPluginName=AdrenoMetal` and `MetalPluginClassName=AdrenoMTLDevice`. Three `lsof` polls for WindowServer PID 213 found no matching path. The unified log captured display-mode enumeration and reached 61,373 bytes close to its file cap. Routine messages used most of the capture before the console recorded WindowServer's core-dump denial and display-client teardown. No WindowServer report was found in the two DiagnosticReports directories.
- The GPU recorded one fence and one 1-dword startup submit. Guest load took 5.341 s with 52 firmware reads and the monitor returned at 541.362 s. Windows regained access to the USB after unplug and reinsert. Evidence: `build/yoga-vhe-run197/gui-runtime.txt`, `slot122.txt` and `gpu-report.json` in that directory.

## run196 handoff — fix guest Bash 3.2 observer staging (2026-11-30)

- The single-user launcher writes the observer via a top-level heredoc to a private temporary file and invokes it with `/bin/bash`. It waits for the matching READY PID before deleting the temporary launcher and exiting single-user mode. The Data-volume helper checks remain in a subshell, with nested ERR logging disabled so the accepted APFS utility return status does not emit a false failure.
- The Linux ARM64 GNU Bash 3.2.57 build reproduced the run195 syntax failure. It parsed the complete run196 stage, launched the observer with mocked macOS tools, and verified that it reported a simulated Metal mapping and completed after staging cleanup. See `build/yoga-vhe-run196/bash32-validation.txt`. ARM64 EFI link and preboot APFS reader checks passed.
- The 300544-byte EFI was deployed and verified on external USB Disk 1 partition 2. SHA-256 `df58d5e033f4fd744721b36b1b1420f54e33d1a5002c22af53d7e55d9ced0111`. Backup and receipt: `build/yoga-vhe-run196/usb-backup-20261130-234221-e4a0a3f9`. **Run196 hardware status: NOT RUN.**
- **Hardware RAN (slot121/seq122):** the 1698-byte Data report confirmed seven samples and three completed `lsof` queries for WindowServer PID 210 with no matching AdrenoMetal path. Both registry queries returned 0 with no relevant lines. They used the log label `AdrenoX2` as an IOKit class selector, while the kext personality registers `AdrenoAcceleratorX2`. A negative mapping query is insufficient to establish whether the plug-in was opened briefly.
- UART later recorded a user crash event adjacent to AMFI's denial of a core dump for PID 210 and display-client cleanup. The register value `x16=0x148` matches `__pthread_kill` in Apple's public XNU table. The existing trace has no signal argument or termination reason. The audited DiagnosticReports directories contained no WindowServer report. GPU counters show one fence and one 1-dword self-test submission.
- Guest load took 5.342 s and UEFI preflight took 5.431 s. The buffered path issued 52 reads for 206258888 bytes, and the monitor returned at 541.358 s. See `build/yoga-vhe-run196/gui-runtime.txt`, `slot121.txt`, `slot121-summary.json` and `gpu-report.json` in the run196 directory.

## run195 handoff — collect Metal mapping alongside WindowServer sampling (2026-11-30)

- The observer starts a PID-scoped `lsof` check as soon as launchd reports WindowServer running. It keeps polling launchd while the mapping check and Adreno registry query execute in the background. It also checks the plugin's process-specific marker `/private/var/tmp/adreno-WindowServer-<pid>.log`. The observer uses `/Library/Logs/SnapintoshGUIProbe195.txt` and the test retains the 4 MiB guest read buffer and 540 s monitor budget.
- Host fixture passed with a delayed `lsof` result, continued sampling and captured the PID-scoped marker. Bash syntax, ARM64 EFI link, PowerShell reader syntax, and APFS auditor compilation passed. The 300032-byte EFI was deployed and verified on external USB Disk 1 partition 2. SHA-256 `e4a0a3f903673962ae150913961a7560264e1a2ba0ea5897f957d9a5aab58a25`. Backup and receipt: `build/yoga-vhe-run195/usb-backup-20261130-230151-f6884e65`. **Run195 hardware status: NOT RUN.**
- **Hardware RAN (slot120/seq121):** guest reached its single-user shell and mounted Data. The boot console then reported `syntax error near unexpected token ';;'` in the observer's case statement embedded in the stage's command-substitution heredoc. The observer never wrote its report. The console returned to the single-user prompt and the 541.365 s test recorded zero GPU submissions. See `build/yoga-vhe-run195/slot120.txt` and `gui-runtime.txt` in that directory.
- The buffered loader still processed 206258888 bytes in 52 reads. Guest load took 5.341 s and UEFI preflight took 5.429 s.

## run194 handoff — trace WindowServer job and executable across startup (2026-11-30)

- Run194 retains the verified 4 MiB buffered reader and 540 s test budget. The staged worker polls launchd's WindowServer job directly and records PID, state, process name, Metal mappings after the job reports running, and Adreno registry data. Each diagnostic command records its start and result with an 8 s timeout. The observer requests filesystem flushes asynchronously. The Data report is `/Library/Logs/SnapintoshGUIProbe194.txt`.
- **Hardware RAN (slot119/seq120):** The Data report contains three samples. Launchd reported `state = running`, PID 217 and one run. `ps` returned the actual WindowServer executable path for PID 217. `vmmap` began at observer elapsed 236 s and reached timeout at 436 s. The report ends after `lsof` began at 453 s, with no mapping result. See `build/yoga-vhe-run194/gui-runtime.txt`.
- The offline Data audit found no `/private/var/tmp/adreno-WindowServer-217.log`. The mapping result remains unknown. See `build/yoga-vhe-run194/adreno-pid217.txt`.
- Serial confirmed loginwindow PID 225, the GPU probe and display driver initialization. GPU counters show one fence and one 1-dword startup submit. Monitor returned normally at 541.357 s. Endpoint temperatures were 40.4°C and 80.8°C.
- The buffered path issued 52 reads for 206258888 bytes. Guest load took 5.342 s, of which firmware reads took 5.248 s. UEFI preflight took 5.430 s. The run193 comparison used the same loader read path.

## run193 handoff — buffered firmware reads and explicit GUI sampling (2026-11-30)

- Guest loading reads ahead in a 4 MiB buffer allocated after the guest range is reserved. Allocation failure falls back to direct reads. The reader retains placement, length and end-of-file checks. The `guest_buffered` flag in the SNAPLOG decoder records which path ran. Compare total guest load and firmware read counts against run192.
- **Hardware RAN (slot118/seq119):** Data contained `/Library/Logs/SnapintoshGUIProbe193.txt` (491 bytes), with `YOGA_GUI_READY pid=33` and one sample. `launchctl print system/com.apple.WindowServer` returned 0 with `state = xpcproxy`, PID 206 and one run. Earlier `pgrep` could not obtain a process list because sysmond was unavailable. No later sample or completion marker persisted, so WindowServer execution and its Metal mapping remain unverified. See `build/yoga-vhe-run193/gui-runtime.txt`.
- Serial confirmed `YOGA_GUI_STAGED`, loginwindow PID 213, the GPU self-test and AdrenoDisplay initialization. The GPU report contains one fence and one 1-dword submission. The test returned normally at 541.520 s. Endpoint temperatures were 44.8°C and 82.8°C.
- Run193 used the buffered path and read all 206258888 bytes in 52 firmware calls versus 4611 in run192. Firmware read time fell from 7.665 s to 5.449 s. Total guest load fell from 7.687 s to 5.543 s (2.144 s or 27.89%), and UEFI preflight fell from 7.776 s to 5.632 s. See `build/yoga-vhe-run193/slot118-summary.json`.
- Sanitized host tests covered read refill boundaries, valid short reads, direct fallback, trailing data and I/O errors. ARM64 EFI, Bash syntax, PowerShell syntax and the read-only APFS auditor build passed. The 298496-byte EFI was deployed and verified on external USB Disk 1 partition 2. SHA-256 `98fa71b4edc82a64c9b325e146394c09e8f6678fbc8917a3ac008c9462273bd8`. Backup and receipt: `build/yoga-vhe-run193/usb-backup-20261130-184148-05e71893`.

## run192 handoff — normal boot with staged graphics diagnostics (2026-11-30)

- Run192 restores the run190 normal boot sequence and 540 s test budget. The loader passes `snapdiag=191` so launchd can start the job already staged by run191. The Stage 6 `GUI BOOT ARG` row shows whether the loader added the argument successfully. The job writes `/Library/Logs/SnapintoshGUIProbe191.txt` once it starts.
- SNAPLOG `YOIMGIO1` records guest file read calls, bytes and duration, SHA-256 duration and enablement, and EFI page reservation duration. Run190, run191, and this fast-load run192 use `SNAPBOOT_SKIP_GUEST_SHA=1`. The earlier 7.67 s figure is total guest load time, which includes page reservation and cache synchronization.
- **Hardware RAN (slot117/seq118):** Serial showed `snapdiag=191`, reached loginwindow PID 156, and finished at 541.521 s. AdrenoDisplay opened four clients. The GPU recorded one fence and one single-dword submission matching the startup probe. The run191 job plist persisted and the report remained absent. WindowServer/plugin mapping and panel output remain unverified. See `slot117.txt`, `gui-runtime.txt` and `gpu-report.json` under `build/yoga-vhe-run192`.
- UEFI preflight took 7.776 s, guest loading 7.687 s. Firmware reads took 7.665 s across 4611 calls for 206258888 bytes. EFI reservation took 0.005 ms and sparse cache sync 13.459 ms. Endpoint temperatures were 46.8°C and 81.6°C.

## run191 handoff — observe WindowServer and Metal at runtime (2026-11-30)

- The probe uses the verified single-user console and a SHA-256-pinned script in the virtual ANS tail. It verifies the Data UUID, stages one gated launchd job, and exits single-user. The job checks for the run's boot argument, samples WindowServer PID and launchctl state, Adreno graphics registry properties, plugin mappings by vmmap/lsof, and selected graphics errors. It writes `/Library/Logs/SnapintoshGUIProbe191.txt` and removes its own plist on exit. The monitor budget is 270 s.
- **Hardware RAN (slot116/seq117):** UART confirmed `YOGA_GUI_STAGED`, reached loginwindow PID 194, and the watchdog returned at 271.515 s. GPU reported zero fences and zero IB submissions. The Data-volume read confirmed the plist persisted and the job report was absent. WindowServer, plugin mapping and panel output remain unverified. See `build/yoga-vhe-run191/slot116.txt`, `gui-runtime.txt` and `gpu-report.json` in that directory.
- UEFI preflight took 7.756 s, including 7.668 s of guest load and 13.456 ms of sparse cache sync. Endpoint temperatures were 44.4°C and 80.8°C. The run190 EFI backup and run191 receipt are under `build/yoga-vhe-run191/usb-backup-20261130-174055-4e93935a`.
- Startup follow-up: the portable SHA-256 loop hashed a synthetic buffer matching the image length in 1.150–1.194 CPU s in WSL. This is a host estimate. The loader presently issues separate EFI file reads for each chunk header and payload. Split the firmware read time from SHA on hardware before testing buffered reads.

## run190 handoff — normal boot with installed A7xx Metal (2026-11-30)

- **Hardware RAN (slot115/seq116):** the verified run186 normal EFI booted with the installed A7xx Metal bundle. It reached loginwindow PID 155, started AdrenoDisplay, and accepted four IOMFB connections. GPU counters showed one fence, one single-dword IB matching the startup self-test, and no IB errors or SMMU faults. The run completed at the monitor deadline of 541.521 s. No WindowServer Metal mapping or panel frame was confirmed.
- Read-only Data metadata confirmed that the installed bundle executable, plist, and compiler runtime persist. No WindowServer or AdrenoMetal match appeared in the two checked DiagnosticReports directories. Results: build/yoga-vhe-run190/post-boot-volume.txt, gpu-report.json and slot115.txt.
- UEFI preflight was 7.762 s, including 7.674 s of guest load with 13.494 ms of sparse cache synchronization. The fast-load build skipped the full-image SHA-256. Monitor entry to first XNU synchronous trap was 1.259 s. Endpoint thermal measurements were 45.2°C and 82.0°C, each with 35 valid sensors.

## run189 handoff — Data identity without Disk Arbitration (2026-11-30)

- **Hardware RAN (slot114/seq115):** verified the exact Data UUID, received all 18,466,209 archive bytes, and reported both expected CDHashes before and after install. `YOGA_A7XX_INSTALLED` in `build/yoga-vhe-run189/slot114.txt` confirms the install. The read-only APFS check after return confirmed the persisted bundle, executable and compiler runtime on Data in `build/yoga-vhe-run189/post-install-volume.txt`.
- Run189 continued into multi-user boot and hit the 181.513 s watchdog during launchd cache-tag and service startup. It recorded zero fences and zero rendering IBs, and has no verified WindowServer plugin mapping or first frame. GPU report and comparison are in `build/yoga-vhe-run189/gpu-control-and-install.json`.
- Run188 mounted the correct Data volume, then failed at the single-user `diskutil` check before receiving any package chunks. Run189 resolves the mounted APFS root Data device from `mount` and checks the pinned UUID using `apfs.util -k`, with an IOKit registry lookup by exact BSD name as a fallback. It refuses read-only, ownership-disabled, ambiguous, or mismatched mounts. The same gate runs before the transfer and again before installation.
- The host fixture passed valid and invalid UUIDs, legacy APFS utility return status 253, exact BSD matching, wrong role, duplicate mounts, read-only, and noowners. All 20 archived chunks round-tripped with the pinned SHA-256. ARM64 EFI build passed.
- Run189 is verified on external USB Disk 1 partition 2 at `F:\EFI\q1n1\snapboot-boot-yoga.efi` (18,764,288 bytes, SHA-256 `9a1e6490010c39de0019474563de6540bb295d366c02e4b85c134457a2593f66`). Receipt and previous loader are in `build/yoga-vhe-run189/usb-backup-20261130-120339-21ca3316`. After manual boot read the first new SNAPLOG sequence above 114 and look for `YOGA_A7XX_VOLUME_OK`, `YOGA_A7XX_TRANSFERRED` and `YOGA_A7XX_INSTALLED`, then render and display evidence.

## run188 handoff — install Yoga A7xx Metal from the native shell (2026-11-30)

- **Hardware RAN (slot113/seq114):** run188 used the verified single-user shell and read the SHA-256-pinned bootstrap from the virtual disk tail. The native mount sequence mounted the exact Data UUID on `/System/Volumes/Data`. `diskutil info` then failed because `diskarbitrationd` was unavailable in single-user mode. `YOGA_A7XX_ERROR phase=volume line=20 rc=1` precedes any archive request or install. See `build/yoga-vhe-run188/slot113.txt`. The monitor exited normally at its 181.513 s budget.
- The loader embeds the signed A7xx package and a SHA-256 pinned installer. It reuses the run187 single-user console and the unused part of the **in-memory** ANS backup-GPT window. It checks the synthesized partition boundaries before staging and serves 20 acknowledged pieces to the guest's raw virtual disk. Package staging uses no physical partition sectors. The backup GPT table and header are outside the staging range.
- The macOS guest follows the native Data mount sequence, verifies the exact Data UUID and mount flags, reconstructs the archive, verifies its SHA-256 and both signatures/CDHashes, and installs `/Library/GPUBundles/AdrenoMetal.bundle`. The existing installer refuses to replace a different bundle. Success prints `YOGA_A7XX_INSTALLED` and exits single-user mode, so the same boot can continue to multi-user within the 180 s monitor budget. The bootstrap uses guest `/dev/rdisk0`, identified as the virtual ANS disk in run187. Stage 6 also shows installation state and chunk count.
- Bash syntax, the sanitized C transport test, a complete archive SHA-256 round-trip, and the LLVM 18 ARM64 EFI link passed. Installed bundle, full archive delivery, and desktop rendering remain unverified on hardware.
- The run188 EFI (18,762,240 bytes, SHA-256 `21ca331629fe3ba5c338d9d8b0863a50b6c7d6ea607757f6e27611c3adc3c9c2`) is verified at `F:\EFI\q1n1\snapboot-boot-yoga.efi` on external USB Disk 1 partition 2. Monitor and guest-image pins are unchanged. Previous loader and receipt: `build/yoga-vhe-run188/usb-backup-20261130-113652-ba854a6b`. Read a new SNAPLOG sequence above 113 and check `YOGA_A7XX_*`, rendering IBs, and display evidence after the next manual boot.

## run187 handoff — Yoga single-user console check (2026-11-30)

- **Hardware RAN (slot112/seq113):** macOS read `-s`, exposed a native `-sh-3.2#` prompt and answered `YOGA_SU_READY uid=0` over DockChannel. The normal host-requested exit followed at 31.932 s. Read-only root boot through the external USB backing is confirmed. The native banner lists `mount -P 1`, `init_data_protection`, then `mount -P 2` for Data. Evidence is in `build/yoga-vhe-run187/slot112.txt` and its summary.
- Upstream installs the Metal bundle from the guest's single-user shell over q1n1's live console. Yoga's run186 loader has only the saved UART output path and its paired Data volume lacks `/Library/LaunchDaemons/org.snapintosh.console-shell.plist`. The volume check is in `build/adrenometal-volume-audit/console-audit.txt`.
- The opt-in run187 EFI app appends `-s` to the loaded boot arguments and supplies a local callback to the existing monitor console view. It sends a fixed identity check through DockChannel RX and requests a normal monitor exit when the console returns `YOGA_SU_READY uid=0`. Stage 6 displays the result, accepted console polls and input attempts. The watchdog budget is 180 s. The probe does not mount Data, install the bundle, or open a host network port.
- LLVM 18 ARM64 EFI build and the sanitized console host test passed. Tests covered echo rejection, a wrapped ring, transmit room, and a malformed view. The disabled build excludes the feature and matches run186's loader size, but the archived run186 SHA-256 did not reproduce. See `build/yoga-vhe-run187/validation.txt`.
- The EFI was deployed and verified on external USB Disk 1 partition 2. Only `F:\EFI\q1n1\snapboot-boot-yoga.efi` was changed. The run186 EFI backup and receipt are in `build/yoga-vhe-run187/usb-backup-20261130-110654-4e93935a`. Monitor and guest-image pins are unchanged.

## run186 handoff — X1E temperature samples (2026-11-30)

- **run186 hardware (slot110/seq111):** the monitor reached its watchdog budget at 541.518 s. Both thermal samples had 35 valid TSENS entries. Maximum sampled die temperature was 39.2 C before monitor entry and 76.4 C after return. These are endpoint readings. Peak temperature and fan RPM remain unavailable.
- **GUI narrowed to before rendering submissions:** slots 108, 109 and 110 each carried exactly one IB submission with one retired dword, matching the driver's one-`CP_NOP` startup probe. Each reported zero IB errors and zero SMMU faults. All three ran AdrenoDisplay and opened IOMFB clients. See `build/yoga-vhe-run186/gpu-slots108-110.json`.
- **Metal installation gap verified:** the read-only APFS check on external USB Disk 1 partition 4 matched the run186 container UUID, System snapshot XID 482, and paired Data volume UUID. Data's `/Library/GPUBundles` was empty. The System snapshot and Data volume also lacked the bundle at the other checked extension and framework paths. The slot110 console carries no `AdrenoMetal` or `AdrenoMTLDevice` activation, and the GPU counters show only the startup `CP_NOP`. Historical WindowServer process mappings are unavailable. See `build/adrenometal-volume-audit/volume-audit.txt`.
- **Next GUI validation:** the AdrenoX2 personality advertises `AdrenoMetal` and `AdrenoMTLDevice`, and the A7xx archive contains the full signed bundle and compiler runtime. Both recorded CDHashes match run172's trust additions. `build/adrenometal-volume-audit/yoga-adrenometal.sh` prepares first-time installation on the exact Data UUID and checks live WindowServer mappings. The archive SHA-256, layout, plist, recorded CDHashes, and script syntax passed host checks. Installation and the post-install GUI test need a writable guest macOS shell. **Post-install hardware status: NOT RUN.**

- **run185 hardware (slot109/seq110):** the full trial completed at 541.360 s with a matching `EV_WATCHDOG` record. The previous terminal `ANS_E_DIRECTION` was absent. `loginwindow` and AdrenoDisplay started and four IOMFB clients opened. The operator saw no GUI. First-present reporting was not enabled. The run carries no temperature history (the A16 thermal report magic was zero).
- **Thermal evidence:** earlier Yoga-only TSENS probes in runs 176/178/179 returned valid readings of 42.4–44.4 C in their short probe runs. Those are not run185 temperatures. The existing A16/Glymur runtime guard uses different TSENS status addresses. Windows exposed no Win32_Fan instances, and its ACPI temperature provider denied the query. Both current Windows AC and battery power presets were Best Performance at the time of the query, with AC connected and Energy Saver off.
- **run186 loader-only:** uses the known Yoga TSENS read path before full monitor entry and shortly after normal return. The existing run185 monitor and trial budget are pinned. No SCMI, EC or PWM settings are changed. `YOTHERM1` at slot header offset `0xa80` precedes signed deci-C and valid-sensor-count pairs for entry and exit. Two snapshots do not measure peak temperature or fan RPM. Next GUI instrumentation boundary is the opt-in property pair on `/device-tree/arm-io/adreno` plus the early-stop monitor params. The existing properties are only added by the guest-image builder.
- ARM64 loader build passed and the EFI was deployed/verified to external F: USB Disk 1 after backing up run185. **Run186 hardware status: RAN (slot110)**. Receipt: `build/yoga-vhe-run186/usb-backup-20261130-092412-1e14745b/deployment.txt`.

## run185 handoff — single-PRP admin DMA direction (2026-11-30)

- run184 slot108 reported `ANS_E_DIRECTION` in admin `MAP_PAGES` with one PRP and both directions set. The exact transfer word and submitted opcode are still unverified. Public Linux Apple ANS code confirms the two direction bits.
- The run185 opt-in accepts the exact `0x300` combination on admin queue 0 with one PRP and keeps the existing frame admission, writable reference accounting, and opcode-specific completions. Both token and converted mapping paths use the same check. A rejected `MAP_PAGES` direction reports its masked template flags in the final event's sixth word, if its refusal matches the terminal CID.
- The strict, synchronous, asynchronous and converted NVMe host suites passed with sanitizers. The monitor and sparse-timing EFI cross-built. The pair was deployed and verified on external F: USB Disk 1 with the previous run184 pair backed up under `build/yoga-vhe-run185/usb-backup-20261130-090129-d9cc78ba`. **Run185 hardware status: NOT RUN.**

## run184 handoff — boot-time comparison and GUI evidence (2026-11-29)

- **Sparse hardware run, 2026-11-30 (slot108, sequence 109):** `YOBTIME1` confirms sparse sync. UEFI preflight 7758.116 ms, guest load 7676.603 ms including 13.469 ms image sync, EL2 preparation 49.451 ms, and full monitor entry to first boot-CPU synchronous trap 1096.043 ms. The full monitor stopped at 405.487 s, before its 540 s budget. Wide control has not been run on hardware.
- **NVMe cause recovered:** the terminal event and synchronous register capture agree at `0xfffffe000c5eb1a0`. `EV_ANS` reason 16 (`ANS_E_DIRECTION`), table 6 function 1 (`MAP_PAGES`), QID 0, CID 38, one PRP. In the built token path, this reason from `map_pages` means both direction bits `0x100` and `0x200` were set in the command template. The check precedes DMA reference admission. The result confirms the new reporting path; it does not establish the intended semantics of that template combination. See `build/yoga-vhe-run184/slot108-summary.json`.
- **Display:** AuxKC, GPU fence and IB probe, and `AdrenoDisplay` all succeeded. The log shows four IOMFB client opens and a display power-change request. A WindowServer submission or OLED first frame is still unverified. See `build/yoga-vhe-run184/slot108.txt`.

- **Last hardware evidence:** run182 slot107 reached `loginwindow`, loaded the in-memory AuxKC, verified an Adreno GPU fence and IB probe, started `AdrenoDisplay`, and opened three IOMFB clients. A compositor submission and a scanout frame are still unverified. The Adreno first-present callback is opt-in, and this slot has no enable or first-present message. The `set_display_device(0)`, color remap, and `get_block(0x79)` results came from the inherited IOMFB methods. Their role in the missing frame is unverified.
- **Run181/182 stop:** both ended on virtual NVMe `MAP_PAGES` at `0xfffffe000c5eb1a0`, with QID 0 and CIDs 5 and 31. Both saved logs filled all 512 event slots. The async snapshots had different PCs, and neither slot preserved an `EV_ANS` cause. Run183 retains the refusal reason and matches the terminal registers across vCPUs. Its normal NVMe path commits or rejects a command's DMA references as a batch. The synchronous, asynchronous, and converted host tests passed.
- **Run184 A/B:** `build/yoga-vhe-run184/snapboot-boot-yoga-wide.efi` and `snapboot-boot-yoga-sparse.efi` share the run183 monitor and manifest. The wide loader retains the 28.70 GiB sync range. The sparse loader syncs validated loaded chunks plus explicit ranges patched by the loader. Both record UEFI preflight, guest load, image cache sync, EL2 preparation, and time from monitor entry to the first synchronous trap on the boot CPU. The SNAPLOG slot header extension starts at byte `0xa40` with magic `YOBTIME1`. Its eight words are magic, flags (bit 0 = sparse), UEFI counter Hz, UEFI preflight ticks, guest load ticks, image sync ticks, EL2 preparation ticks, and first synchronous trap ticks. In sparse mode the guest-load interval includes the image sync. The EL2 durations use the existing profile timer frequency. Zero first-trap ticks means the marker was unavailable. Time inside EBS is outside these intervals.
- **Validation:** both loaders and the sparse/deferred-DT compile configuration passed the LLVM 18 ARM64 build. **Hardware status: NOT RUN.** Run183/184 were built locally. No USB deployment took place.

## Verified on hardware

| Step | Evidence |
| --- | --- |
| Firmware hands off at EL2 with `HCR_EL2 = 0x488000000` (E2H=1, TGE=1) | screen `ENTRY HCR` |
| Loader places and verifies the bundle at 0x880000000 | `SNAPSHOT PREFLIGHT PASS`, 356 chunks |
| Monitor builds and installs its own EL2 page tables, then clears E2H | `PT ROOT`, `PT TCR`, `PT STAGE 3` |
| `ERET` into the guest at EL1 | `GUEST ENTERED 0x1`, `WDT SPSR 0x...C5` (EL1h) |
| Entry VA translates to the expected PA | `ENTRY PA MATCH 1` (PAR 0xFF000008852E0B00) |
| GIC PPI 26 (CNTHP) configured and hardware-tested | `GIC WAKER 0X0`, `PRIO 0XA080A0A0`, `CNTHP GSIV 26 FLG 0X4 IST 1 ISP 1 HP1 0X1A` |
| Guest exits single-step loop (`EC 0x32`) cleanly across stub calls | `TRAPS` grew to `0x6F` (111), `step_arm(c,0)` (`0xE100`), `guards_close` (`0xF200`), enters `0x6019` (`HCR_EL2=0x80000019`) |
| 15 s monitor deadline delivers `async_irq` and finishes `xnuboot_report` | `0x7000 -> 0x7101 -> 0x7102 -> 0x7201 -> 0x7205 -> 0x7206 -> 0x7103 -> 0x7800`, then `0x8001 -> 0x8101..0x8106 -> 0x8002 -> 0x8201` |
| `.Lel2_pt_exit_restore` switches MMU off/on back to UEFI `orig_*` (`E2H=1, TGE=1`) | Upper-right `pt_bar` 1–4 (white, cyan, magenta, green) all drawn on screen |

## Current handoff — Gate 2 ACHIEVED: run71 6-core macOS 27.0 SMP runs 180 s with zero panics! (2026-11-25)

- **run71 hardware MILESTONE (`media_1795570111146_8b77e108.jpg` — Gate 2 PASS!):**
  - **All 6 Oryon cores online and executing stock macOS 27.0 (`j700ap-26A428`) + `launchd` + `/usr/libexec/bs-data-tasks -p 1` for full 180 s (`MONITOR RAN 180255 MS`) with ZERO panics and ZERO quarantine (`MONITOR RETURN 0x0`, `REPORT STATUS 0x0`)!**
  - `SMP6 ACQ 13464773 / 4290828 / 4335348 / 4346392 / 2385626 / 2304740` (all 6 CPUs active, cleanly retired via PSCI `CPU_OFF` at deadline).
  - `TRAPS 12462638`, `CALLS 120236`, `MAP PAGE DONE 82091 FAILED 0`, `UART TX 76199`, `EXCEPTIONS 3870`.
  - Root fix confirmed: waking `GICR_WAKER`, clearing PSCI-left SGI/PPI enable/pending/active bits & PPI 26 edge bit, and using 32-bit RMW for `GICR_IPRIORITYR` in `Snapintosh/probes/secondary.c`.
- **Next roadmap phase (user-selected `2 → 3a (Plan B persistent crash/log dump) → 3b (real storage + input) → 1 + GPU`):**
  - Bring up Plan B persistent raw-sector log dump on Yoga Slim 7x so monitor exits/crashes write full report + console tail to dedicated storage readable from Windows (ending photo-based debugging).

## run71 fixes secondary GICv3 startup on Yoga Slim 7x + adds fallback step diag & 6-core ACQ counter (180 s) (2026-11-25)

- **run70 hardware finding (`media_1795568203638_14e5ac9e.jpg`):**
  - Stage 6 at `10.166 s`: `SMP STOP 0X200000002` (`SERVICE_STOP_FAULT` from CPU 1), `LIFE 0X8000000000000003`, `REG 0X3F`, `REUSE 1`, `SMP ACQ 5544540/0/0`, `FLT 0X0/0X0`, `P1 0 E1 0`, `C1 PR 0X0 CP 0 FL 0X0 ES 0X0 PC 0X0`.
  - Proves CPU 1 passed `secondary_entry` (`secondary.S`) and `guest_service_arrive()`, and returned `0` inside `secondary_gic_start(s)` before reaching `runtime_enter()`.
- **Changes (`run71` — monitor + loader, `guest_image.bin` unchanged from `run69`):**
  - `Snapintosh/probes/secondary.c`: in `secondary_gic_start()`, wake `GICR_WAKER` first, clear any PSCI/firmware-left SGI/PPI enable/pending/active bits (`ICENABLER0/ICPENDR0/ICACTIVER0 = 0xFFFFFFFF`) and PPI 26 edge bit (`ICFGR1` bit 21) before checking, switch `IPRIORITYR` writes in both `secondary_gic_start()` and `secondary_gic_stop()` to 32-bit RMW (`g+0x418`), and record exact failing step code (`0x10..0x50`) + value in `s->cleanup` / `s->waker` if any check still fails.
  - `Snapintosh/probes/xnuboot/cpu_boot.c`: on `!secondary_gic_start(s)`, propagate `s->cleanup` -> `v->bad_elr` and `s->waker` -> `v->bad_far` into CPU 1's `v1_out`.
  - `q1n1/platform/uefi/snapboot-boot.c`: removed colliding row 19 draw, added `C1 BAD / VAL` on row 18, and added unconditional 6-core `SMP6 ACQ c0/c1/c2/c3/c4/c5` on row 46 col 52.
- **Validation:**
  - Built `build/yoga-vhe-run71/xnuboot.bin` (`408,414` bytes, SHA-256 `104ef9eaaf6b84630c81df1513f154e7b69f58dc9e3c774d976dca85540e6ddf`, zero `.bss`/`.data`) and `build/yoga-vhe-run71/snapboot-boot-yoga.efi` (`45,568` bytes, SHA-256 `acfdaf615aa34b050c875c8ce610c8a8f0f37c9b4caea74f89fdffedd57fcd28`, `-Wall -Wextra -Werror` zero warnings), pinned to `build/yoga-vhe-run71/manifest.json` (`guest_image.bin` unchanged from `run69`).
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.

## run70 adds Stage 6 SMP secondary stop diagnostics (loader-only, 180 s) (2026-11-25)

- **run69 hardware finding (`media_1795541026535_eab3159d.jpg`):**
  - **`secondary_prepare_records()` PASSED on the first try** (`REPORT STATUS 0x0`, `MONITOR RETURN 0x0` — zero quarantine!).
  - Booted through `disk2s1` (`macOS Base System`) APFS mount and `ApplePPM::start success` in **10.761 s** (`TRAPS 225168`, `CALLS 68677`, `MAP PAGE DONE 64335 FAILED 0`, `UART TX 39445`).
  - Stopped cleanly at `10.761 s` right after `ApplePPM::start` when XNU released CPU 1 (`WDT PC 0xFFFFFE00097A3530`, `WDT ESR 0x93970045` = PMGR MMIO 32-bit write, `WDT CAP 1`, `last[0] != REPORT_EVENT_WATCHDOG`). Because `MONITOR RETURN == 0` (non-quarantined), CPU 1 **successfully entered EL2 via PSCI `CPU_ON`**, installed Yoga's `el2_pt`, ran `secondary_run()`, hit a stop/error condition, called `guest_service_finish()`, and cleanly powered off via PSCI `CPU_OFF` (`AFFINITY_INFO == 1`).
- **Changes (`run70` — loader-only, zero changes to `guest_image.bin` or `xnuboot.bin`):**
  - `q1n1/platform/uefi/snapboot-boot.c`: added `show_yoga_smp_diag()` (`#if SNAPBOOT_YOGA_SMP`) printing 4 diagnostic lines at Stage 6 rows 16–19, col 52 (whenever `last[0] != REPORT_EVENT_WATCHDOG`): `OUT_SERVICE_FLOW` (`stopped`, `lifecycle`, `reusable`, `acquires[0..2]`, `fault[0..1]`), `OUT_CPU_FLOW` (`registered`, `last_slot`), `OUT_VCPU_FLOW[1]` (`prepared`, `exceptions`), CPU 1's private `v1_out` (`prepare_result`, `async_captured`, `service_fault`, `fault_esr`, `pc`), and CPU 1's GICR SGI/PPI registers (`ISENABLER0`, `ISPENDR0`, `ISACTIVER0`, `ICFGR1`, `WAKER`).
- **Validation:**
  - `build-snapboot-check.py` (`-Wall -Wextra -Werror`) compiled `build/yoga-vhe-run70/snapboot-boot-yoga.efi` (`46,080` bytes, SHA-256 `7deece8013a8c01b6d99a1ee69606f945181f65671e7639bb7294f72928f30c3`) pinned to `build/yoga-vhe-run69/manifest.json`.
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.

## run69 enables 6-core SMP (`SNAPSMP1` + `SNAP_SMP=1`) on Yoga Slim 7x (180 s) (2026-11-25)

- **run68 hardware finding (`media_1795539539871_fe10dda6.jpg`):**
  - **100% COMPATIBLE WITH STOCK `run58` `xnuboot.bin`!**
  - `GICD BASE 0x17000000`, `GICD CTLR 0x12`, `BOOT GICR 0x17080000`, `MADT GICC COUNT 12` (CPUs 0..11, `GICR` `0x17080000..0x17340000`, exact `0x40000` stride, all `W 0x0`, `F 0x1`) — exact match to `Snapintosh/probes/secondary.c` and `cpu_boot.c` bounds (`0x17000000`, `0x17080000..0x17500000`, stride `0x40000`).
  - Live PSCI `CPU_ON` -> `CPU_OFF` roundtrip on CPU 1 (`MPIDR 0x100`): `PSCI VER 0x10001` (v1.1), `FEAT ON 0x0`, `AFF PRE 0x1`, `ON RC 0x0`, `SEC DONE 0x2`, **`CUR_EL 0x8` (EL2!)**, `MPIDR 0x80000100`, `MIDR 0x512F0011` (Oryon), `PFR0 0x1201201023111111`, `AFF POST 0x1`.
- **Changes (`run69` — Gate 2: 6-core SMP):**
  - `q1n1/platform/uefi/snapboot-boot.c`:
    - Added `#if SNAPBOOT_YOGA_SMP`: dynamically collects 5 secondary CPUs from ACPI MADT (`mask=0x3e`, CPUs 1..5), maps all 5 secondary GICRs (`[r, r + 0x40000)`) as Device-nGnRnE XN in `el2_pt`, clears stale PPI enable/pending/active bits on each secondary SGI frame, populates 160-byte `SNAPSMP1` (`struct yoga_secondary_config`) with `el2_pt`'s `{sctlr_val, tcr_nvhe, l0_pa, mair_val}`, and passes its address in `x4` to `enter_monitor()`.
    - Gated `monitor_trace_record()` to boot CPU (`trace_boot_affinity`) so secondary CPUs never race on `trace_history` / `trace_ring` / `fbcon` / `apss_wdt_last_pet`.
  - Exported `build/yoga-vhe-run69/guest_image.bin` with `SNAP_SMP=1` (keeping stock XNU `processor_start` untouched so XNU genuinely releases vCPUs 1..5), using `build/yoga-vhe-run66/isc-xart.apfs` and `build/yoga-vhe-run58/xnuboot.bin`.
  - Cross-built `build/yoga-vhe-run69/snapboot-boot-yoga.efi` pinned to `build/yoga-vhe-run69/manifest.json` (`SNAPBOOT_YOGA_SMP=1`, `SNAPBOOT_YOGA_BOOT_TRIAL=1`, `SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=180`, `SNAPBOOT_YOGA_PANEL_CONSOLE=0`, `SNAPBOOT_YOGA_APFS_LOG_FILTER=0`).
- **Validation:**
  - `export-yoga-ramdisk-bundle.py` (`SNAP_SMP=1`): 548 raw -> 545 disjoint chunks (invariants PASS, no uniprocessor `processor_start` patch); `build-snapboot-check.py --source snapboot-boot --allow-ramdisk` (`-Wall -Wextra -Werror`) compiled cleanly with zero warnings (`43,520` bytes).
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run69 deploy set (`Z:\Snapboot\xnuboot.bin` unchanged from `run58`; update `guest_image.bin` + `snapboot-boot-yoga.efi`, do not eject USB):**
  - `build/yoga-vhe-run69/guest_image.bin`: `2,133,684,528` bytes (~1.99 GiB), SHA-256 `2bca2d0b239628dba03be2fa63a631a51ebed520ac66d834be1cc2d594ab4906` -> `Z:\Snapboot\guest_image.bin`.
  - `build/yoga-vhe-run69/snapboot-boot-yoga.efi`: `43,520` bytes, SHA-256 `bbe91ea361eeb23f146b025d84cd580ebaf521697e060495736be40c3fc6a3cc` -> `Z:\EFI\q1n1\snapboot-boot-yoga.efi`.
  - `Z:\Snapboot\xnuboot.bin` (unchanged): `410,518` bytes, SHA-256 `2df1accddcbacafd3517f125b5fe37c8db301b631c9ba49cc8d53fd2cd02002b`.

## run68 SMP Step 1: MADT CPU/GICR map + live PSCI `CPU_ON` 1-core roundtrip probe (2026-11-25)

- **Goal (Gate 2 — Multi-core SMP on Yoga Slim 7x):**
  - `Snapintosh/probes/secondary.{h,c,S}` and `Snapintosh/probes/xnuboot/cpu_boot.c` already implement full 6-vCPU SMP via `struct secondary_config` (`SNAPSMP1`, passed in `x4` to `xnuboot`).
  - Before adapting `secondary.c` / `cpu_boot.c` GICD/GICR bounds and wiring `SNAPSMP1` in `snapboot-boot.c`, we need exact hardware facts from Yoga Slim 7x: (1) ACPI MADT `GICD`, `GICR` ranges/stride, and all CPU `MPIDR` affinities; (2) `PSCI_VERSION` / `PSCI_FEATURES(CPU_ON)`; (3) whether `PSCI_CPU_ON (0xC4000003)` via `SMC #0` enters a secondary core at **EL2** (`CurrentEL == 8`) and cleanly powers it back off via `PSCI_CPU_OFF (0x84000002)`.
- **Changes (`run68`, loader-only 28.5 KiB diagnostic probe):**
  - `q1n1/platform/uefi/snapboot-boot.c`: added `#if SNAPBOOT_YOGA_SMP_PROBE` (`run_yoga_smp_probe()` + stackless `yoga_psci_probe_secondary()`), invoked right after `init_gic_ppi26_only()`, printing full ACPI MADT GICD/GICR/CPU table and 1-core PSCI `CPU_ON` -> `CPU_OFF` roundtrip report (`CurrentEL`, `MPIDR`, `SCTLR_EL2`, `HCR_EL2`, `MIDR_EL1`, `ID_AA64PFR0_EL1`, `AFFINITY_INFO` pre/post) in 3x font, then disarming APSS WDT and holding 30 s before reset.
  - Cross-built `build/yoga-vhe-run68/snapboot-boot-yoga.efi` pinned to `build/yoga-vhe-run66/manifest.json` with `-DSNAPBOOT_YOGA_SMP_PROBE=1`.
- **Validation:**
  - `build-snapboot-check.py --source snapboot-boot --allow-ramdisk` (`-Wall -Wextra -Werror`) compiled cleanly with zero warnings (`29,184` bytes).
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run68 deploy set (loader-only update — `Z:\Snapboot\` untouched, do not eject USB):**
  - `build/yoga-vhe-run68/snapboot-boot-yoga.efi`: `29,184` bytes, SHA-256 `94bc73000b64b8ce5498d76a9294f50a7f8105405d539e6161d232817591ed7f` -> `Z:\EFI\q1n1\snapboot-boot-yoga.efi`.

## run67 MILESTONE: `mount-phase-1` PASSED, full 180 s zero-panic macOS 27.0 userspace (`launchd`, `sh`, `bash`, `bs-data-tasks`)! (2026-11-25)

- **run67 hardware MILESTONE (`media_1795537909091_196e00a1.jpg`):**
  - **100% CLEAN FULL-BUDGET 180 s RUN (`MONITOR RAN 180256 MS`, `WDT CAP 1`, `MAP PAGE DONE 82259 FAILED 0`, ZERO PANICS)!**
  - Stopped cleanly at EL0 userspace (`WDT SPSR 0X0000000040000000`, `LAST PC 0X0000000192B18B08`, `TRAPS 1514965`, `CALLS 132198`, `EXCEPTIONS 9313`, `UART TX 55737`).
  - **macOS 27.0.1 native `newfs_apfs` xART ISC (`disk0s2`) PASSED `mount-phase-1` on the VERY FIRST TRY!**
  - Verified `launchd` boot tasks progressing sequentially past `mount-phase-1`:
    - `select-boot-mode` -> `commit-boot-mode` (`BOOT-MODE COMMITTED: (NULL)`) -> `auto-pivot-root` -> `allow-non-platform-code` -> `restore-datapartition`
    - Real macOS 27.0 userspace processes executed live at EL0: `/bin/sh` (PID 4), `/bin/bash` (PID 4), `rc.temporarydatavolume`, `/usr/libexec/bs-data-tasks -p 1` (with shared-region unnest working cleanly!).
  - **Gates 1, 3, 4, and 5 are now ALL VERIFIED ON HARDWARE on Lenovo Yoga Slim 7x (Snapdragon X1E-78-100)!**
- **Next options:**
  1. **Push BaseSystem further toward Gate 6 (`WindowServer`)**: loader-only 42 KiB update extending trial budget to 300–420 s (and optionally re-enabling `SNAPBOOT_YOGA_PANEL_CONSOLE=1` for live OLED `-v` output).
  2. **Bring up SMP (multi-core, Gate 2)**: drastically speeds up BaseSystem userspace boot (currently uniprocessor).
  3. **Plan Installed macOS + Adreno X1-85 GPU path (Gates 7–11)**.

## run67 builds full Yoga loader defines (180 s, `QUIET_TRACE`, `PMU_RTC`, `PROGRESS_DIAG`) for `run66` Apple-native ISC bundle (2026-11-25)

- **run66 hardware finding (`media_1795537042299_c1931851.jpg`):**
  - `run66/snapboot-boot-yoga.efi` (`36,352` bytes) was accidentally built without `SNAPBOOT_YOGA_BOOT_TRIAL=1`, `SNAPBOOT_YOGA_QUIET_TRACE=1`, `SNAPBOOT_YOGA_BATCH_TRACE=1`, `SNAPBOOT_YOGA_PMU_RTC=1`, `SNAPBOOT_YOGA_PROGRESS_DIAG=1`, `SNAPBOOT_YOGA_NO_PROGRESS=1`. As a result, it fell back to the default 15 s watchdog (`MONITOR WATCHDOG SEC 15`, `MONITOR RAN 16450 MS`, `TRAPS 108`, `CALLS 50`) and never reached XNU serial/userspace.
  - `Z:\Snapboot\guest_image.bin` (`run66`, with the macOS 27.0.1 `newfs_apfs` xART ISC) and `Z:\Snapboot\xnuboot.bin` (`run58`) passed preflight and remain completely valid on USB `Z:`.
- **Changes (`run67`, loader-only 41.5 KiB update):**
  - Rebuilt `build/yoga-vhe-run67/snapboot-boot-yoga.efi` pinned to `build/yoga-vhe-run66/manifest.json` with the full Yoga define set: `SNAPBOOT_YOGA_BOOT_TRIAL=1`, `SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=180`, `SNAPBOOT_YOGA_QUIET_TRACE=1`, `SNAPBOOT_YOGA_BATCH_TRACE=1`, `SNAPBOOT_YOGA_PMU_RTC=1`, `SNAPBOOT_YOGA_RTC_BUILD_EPOCH_US=1795537000000000ULL`, `SNAPBOOT_YOGA_PROGRESS_DIAG=1`, `SNAPBOOT_YOGA_NO_PROGRESS=1`, `SNAPBOOT_YOGA_PANEL_CONSOLE=0`, `SNAPBOOT_YOGA_APFS_LOG_FILTER=0`.
- **Validation:**
  - `build-snapboot-check.py --source snapboot-boot --allow-ramdisk` (`-Wall -Wextra -Werror`) compiled cleanly with zero warnings (`42,496` bytes).
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run67 deploy set (loader-only update — `Z:\Snapboot\guest_image.bin` from `run66` and `Z:\Snapboot\xnuboot.bin` from `run58` untouched, do not eject USB):**
  - `build/yoga-vhe-run67/snapboot-boot-yoga.efi`: `42,496` bytes, SHA-256 `4302ff382b04f687804720a1d972804dbd9dae6407c6f67a8ac86ff438132287` -> `Z:\EFI\q1n1\snapboot-boot-yoga.efi`.

## run66 replaces `mkapfs` ISC with genuine macOS 27.0.1 `newfs_apfs` xART image (180 s, crisp Stage 6 tail) (2026-11-25)

- **run65 hardware finding (`media_1795531386022_f7d1c421.jpg`):**
  - Clean 25 s diagnostic run (`UART TX 46462` of `65536` ring capacity). The 20-line raw unfiltered context dump around `7C3457EF`/`IOGUID` immediately exposed the exact root cause of `disk0s2` (ISC) mount failure on lines 1–2:
    - `NX_CHECKPOINT_FIND_VALID_CHECKPOINT:564: DISK0S2 XID 1 DATA FOR CHECKPOINT AT INDEX 0 COULDN'T BE LOADED: 92` (`EILSEQ`)
    - `NX_MOUNT:1478: DISK0S2 FAILED TO FIND VALID CHECKPOINT: 2`
  - Confirms our GPT RAMDisk (`bootmedia.py`), `IOGUIDPartitionScheme`, and `disk0s2` (`69646961-6700-11AA-AA11-00306543ECAC`) wiring are 100% correct: macOS 27.0 `apfs.kext` probed `disk0s2` and rejected Linux `apfsprogs` `mkapfs`'s legacy unversioned `spaceman_phys_t` (`sm_flags=0`, `sm_version=0`, `sm_struct_size=0`, out-of-order CPM blocks).
- **Changes (`run66`):**
  - Generated a genuine 128 MiB raw APFS empty container (`build/yoga-vhe-run66/isc-scratch.apfs`, `134,217,728` bytes, SHA-256 `f80411d4c470191595f44769e9b7b8ef63a9c7dceee47aa5f0ec29592a41a5aa`) on GitHub Actions `xcode-27` ARM64 runner (macOS 27.0.1 `26A434`) using Apple's native `newfs_apfs -v Snapintosh-xART`.
  - Applied `Snapintosh/tools/make-isc-fixture.py` -> `build/yoga-vhe-run66/isc-xart.apfs` (`134,217,728` bytes, SHA-256 `8d7889002ad8f4983fe96695a526f9f9989fdd595389e0dcd4aa6fb1252650b9`, `superblock_offset=1400832`, `role=256` / `xART`).
  - Exported `build/yoga-vhe-run66/guest_image.bin` via `q1n1/tools/export-yoga-ramdisk-bundle.py` (`548` raw -> `545` disjoint chunks, invariants PASS, pinned to `run58` `xnuboot.bin`).
  - Cross-built `build/yoga-vhe-run66/snapboot-boot-yoga.efi` pinned to `build/yoga-vhe-run66/manifest.json` (`SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=180`, `SNAPBOOT_YOGA_PANEL_CONSOLE=0` for full `serial=3` UART capture, `SNAPBOOT_YOGA_APFS_LOG_FILTER=0` for crisp 3x Stage 6 `XNU CONSOLE TAIL`).
- **Validation:**
  - `isc-scratch.apfs` SHA-256 matched runner `.sha256` file; `make-isc-fixture.py` validated `NXSB`/`APSB` checksums and set `role=256`; `verify_snapboot_invariants()` passed on all 545 disjoint chunks; `build-snapboot-check.py --source snapboot-boot --allow-ramdisk` (`-Wall -Wextra -Werror`) compiled cleanly with zero warnings.
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run66 deploy set (`Z:\Snapboot\xnuboot.bin` unchanged from `run58`; update `guest_image.bin` + `snapboot-boot-yoga.efi`, do not eject USB):**
  - `build/yoga-vhe-run66/guest_image.bin`: `2,133,684,528` bytes (~1.99 GiB), SHA-256 `f54fc4c5c6ec16c547f21291b3c1b2a74fbcba816428bb8c08425ea854f9dd9e` -> `Z:\Snapboot\guest_image.bin`.
  - `build/yoga-vhe-run66/snapboot-boot-yoga.efi`: `36,352` bytes, SHA-256 `522ab17a0fd78ce077ab7875503ee04f11f666bcdeb70187ddb57ee5192ef83b` -> `Z:\EFI\q1n1\snapboot-boot-yoga.efi`.
  - `Z:\Snapboot\xnuboot.bin` (unchanged): `410,518` bytes, SHA-256 `2df1accddcbacafd3517f125b5fe37c8db301b631c9ba49cc8d53fd2cd02002b`.

## run65 dumps 20 raw unfiltered lines around GPT/APFS probe (25 s fast run) (2026-11-24)

- **run64 hardware finding (`media_1795529126387_81878912.jpg`):**
  - Clean 45 s run (`UART TX 47740` of `65536` ring capacity — 100% full capture from byte 0 without wrap!).
  - Surprisingly, only 2 lines in the entire 47,740-byte kernel log matched our `APFS/DISK/NX_/ISC/...` filter:
    - `FINDAPPROPRIATEIOMEDIAOBJECT: .. 7C3457EF-0000-11AA-AA11-00306543ECAC (GPT APFS)..`
    - `NUB/IOHDIXHDDRIVEINKERNEL/IODISKIMAGEBLOCKSTORAGEDEVICEINKERNEL/IOBLOCKSTORAGEDRIVER/APPLE DISK IMAGE MEDIA/IOGUIDPARTIT`
  - That proves `IOGUIDPartitionScheme` mounted cleanly on the RAMDisk and matched partition 1 (`7C3457EF-...`), while any message about partition 2 (`69646961-...`, `isc-xart.apfs`) either used different wording or occurred immediately around those lines.
- **Changes (`run65`, loader-only 42.5 KiB update, 25 s run):**
  - `q1n1/platform/uefi/snapboot-boot.c`: added `SNAPBOOT_YOGA_APFS_LOG_FILTER == 2`, which locates the first `7C3457EF`/`IOGUID` line in the UART ring buffer, backs up 3 lines, and prints **20 consecutive raw unfiltered lines** in large 3x Stage 6 font.
  - Cross-built `build/yoga-vhe-run65/snapboot-boot-yoga.efi` pinned to `build/yoga-vhe-run62/manifest.json` (`SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=25`, `SNAPBOOT_YOGA_PANEL_CONSOLE=0`, `SNAPBOOT_YOGA_APFS_LOG_FILTER=2`).
- **Validation:**
  - `build-snapboot-check.py --source snapboot-boot --allow-ramdisk` (`-Wall -Wextra -Werror`) compiled cleanly with zero warnings.
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run65 deploy set (loader-only update — `Z:\Snapboot\` from `run62` untouched, do not eject USB):**
  - `build/yoga-vhe-run65/snapboot-boot-yoga.efi`: `43,520` bytes, SHA-256 `7466dd10725ebeaf5f925e4b47f03a73e8dbdc8ebf0f4e6b9bfa7e2f2dee3ac7` -> `Z:\EFI\q1n1\snapboot-boot-yoga.efi`.

## run64 adds full-ring APFS/ISC log filter on Stage 6 (45 s diagnostic run) (2026-11-24)

- **run63 hardware finding (`media_1795528067149_b00efaeb.jpg`, `media_1795528069269_e53eb065.jpg`):**
  - 15-second post-exit OLED hold worked cleanly and captured the exact verbatim failure lines from `apfs_boot_util`:
    - `get_apfs_node:351: Timed out waiting for node with role 5 on 69646961-6700-11AA-AA11-00306543ECAC`
    - `mount_by_role:409: failed to get path for role 256 on ISC: No such file or directory`
    - `mount_phase_one:1922: xART volume mount failed - error 49154 (errno 2)`
  - Notice `root device /dev/disk1s1` mounted cleanly from GPT partition 1 (`7C3457EF-...`), proving `IOGUIDPartitionScheme` parsed our GPT RAMDisk, while GPT partition 2 (`69646961-6700-11AA-AA11-00306543ECAC`, our `mkapfs`-created `isc-xart.apfs`) never exposed a `role 256` (`xART`) APFS IOKit node — almost certainly because macOS 27's APFS kext logged a probe/mount rejection earlier in boot (scrolled off the OLED screen).
- **Changes (`run64`, loader-only 44 KiB diagnostic update):**
  - `q1n1/platform/uefi/snapboot-boot.c`: added `SNAPBOOT_YOGA_APFS_LOG_FILTER` in `show_guest_console_tail()`, scanning the entire UART capture ring buffer (`0..end`) for lines matching `APFS`/`DISK0`/`DISK1`/`DISK2`/`NX_`/`ISC`/`69646961`/`GUID`/`PARTITION`/`CONTAINER`/`SUPERBLOCK`/`MOUNT_` (excluding repetitive `WAIT_FOR_NODE`/`RETRYING` lines) and printing them in large 3x Stage 6 font.
  - Cross-built `build/yoga-vhe-run64/snapboot-boot-yoga.efi` pinned to `build/yoga-vhe-run62/manifest.json` with `SNAPBOOT_YOGA_PANEL_CONSOLE=0` (`serial=3` full UART capture), `SNAPBOOT_YOGA_APFS_LOG_FILTER=1`, and `SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=45` (fast 45 s run, no 108 s wait).
- **Validation:**
  - `build-snapboot-check.py --source snapboot-boot --allow-ramdisk` (`-Wall -Wextra -Werror`) compiled cleanly with zero warnings.
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run64 deploy set (loader-only update — `Z:\Snapboot\` from `run62` untouched, do not eject USB):**
  - `build/yoga-vhe-run64/snapboot-boot-yoga.efi`: `44,032` bytes, SHA-256 `69c0c633b665807aec3769c280acaa61869b2a617b0c768f684ef136c61bd3fb` -> `Z:\EFI\q1n1\snapboot-boot-yoga.efi`.

## run63 freezes XNU's final OLED `-v` screen for 15 s before Stage 6 (2026-11-24)

- **run62 hardware milestone (`media_1795526712996_cb028d5d.jpg`):**
  - **GOAL #1 ACHIEVED ON HARDWARE: LIVE STOCK APPLE macOS 27.0 XNU `-v` VERBOSE CONSOLE WATERFALL ON THE YOGA SLIM 7x `2944×1840` OLED PANEL!**
  - `BOOT VIDEO W 2944 H 1840 BASE 0X00000000E4800000` confirmed clean GOP framebuffer handoff to XNU; user visually confirmed the live scrolling XNU verbose text on the OLED panel.
  - Userspace progressed further than `run61` (`MONITOR RAN 108943 MS` vs `104161 MS`, `MAP PAGE DONE 80621 FAILED 0` — **+3,511 more mapped pages**), then still hit `panic()` (`LAST PC 0XFFFFFE000B8C22A0`, `STOP LR 0XFFFFFE000B8C2288`).
  - Because `serial=2` routes XNU console exclusively to the OLED framebuffer (`UART TX 0`, `CONSOLE EMPTY`), Stage 6 immediately cleared the OLED screen on exit and wiped the final panic lines before they could be read.
- **Changes (`run63`, loader-only 44 KiB update):**
  - `q1n1/platform/uefi/snapboot-boot.c`: after `apss_disarm_quiet()` disarms the APSS hardware watchdog on monitor return, hold the OLED framebuffer untouched for **15 seconds** when `boot_video_base && console_gone && timer_hz` before clearing to draw Stage 6. This lets the user photograph the exact final ~80 lines of XNU's `-v` errors and panic backtrace without losing the live panel waterfall.
  - Cross-built `build/yoga-vhe-run63/snapboot-boot-yoga.efi` pinned to `build/yoga-vhe-run62/manifest.json` (`Z:\Snapboot\guest_image.bin` and `Z:\Snapboot\xnuboot.bin` from `run62` stay untouched!).
- **Validation:**
  - `build-snapboot-check.py --source snapboot-boot --allow-ramdisk` (`-Wall -Wextra -Werror`) compiled cleanly with zero warnings.
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run63 deploy set (loader-only update — `Z:\Snapboot\` from `run62` untouched):**
  - `build/yoga-vhe-run63/snapboot-boot-yoga.efi`: `44,032` bytes, SHA-256 `6294b4283cb4ced4ad9c4634c27a41c5a51ca52e38520640061ea1849886b17b` -> `Z:\EFI\q1n1\snapboot-boot-yoga.efi`.

## run62 bundles 128 MiB APFS xART ISC partition in GPT RAMDisk + fixes 16 KiB panel console handoff (2026-11-24)

- **run61 hardware feedback (`media_1795525401521_d1a79a07.jpg`):**
  - Ran cleanly to **104,161 ms** (`TRAPS 1008420`, `CALLS 117027`, `MAP PAGE DONE 77110 FAILED 0`, `UART TX 51103`) — proving APSS WDT petting works well past 100 s!
  - Pinpointed the exact userspace blocker: after `WAIT_FOR_NODE` exhausted all 10 retries, `MOUNT-PHASE-1` exited with `SIGABRT`, and `launchd` panicked 3 s later (`BOOT TASK FAILED: MOUNT-PHASE-1 - EXITED DUE TO SIGABRT` -> `PANICKING IN 3 SECONDS` -> `panic_trap_pc = 0XFFFFFE000B8C22A0`).
  - Also explained why live panel console did not appear (`BOOT VIDEO W 0 H 0`): Yoga's `2944x1840x32` GOP framebuffer is `0x14AA000` bytes (4 KiB-aligned, 8 KiB short of a 16 KiB multiple), so `panel_span = 0x14AC000 > fb_bytes` tripped `enable_yoga_panel_console()`'s strict guard and safely skipped handoff.
- **Changes (`run62`):**
  - Generated a 128 MiB APFS xART (`role=0x100`) `iBootSystemContainer` image (`build/yoga-vhe-run62/isc-xart.apfs`, SHA-256 `e35a8126b5f4966c82f22b21ff8f36fd5fd0d2ae9b6b65bceef72b131b1f4aee`) using `apfsprogs` (`mkapfs -L Snapintosh-xART`), `Snapintosh/tools/make-isc-fixture.py`, and verified both source and output cleanly with `apfsck`.
  - `q1n1/tools/export-yoga-ramdisk-bundle.py`: added `--isc-image` support passing `isc_image` into `xb.build()` (`bootmedia.assemble()` GPT RAMDisk with stock BaseSystem + 128 MiB ISC partition).
  - `q1n1/platform/uefi/snapboot-boot.c`: updated `enable_yoga_panel_console()` and `el2_pt_map_dev()` to round `[fb_base, fb_base + raw_bytes)` to 16 KiB granules matching `bootcontract.py:54-55` instead of rejecting `panel_span > fb_bytes`.
  - Exported `build/yoga-vhe-run62/` (`548` raw -> `545` disjoint chunks, invariants PASS) and cross-built `build/yoga-vhe-run62/snapboot-boot-yoga.efi` (`-Wall -Wextra -Werror`, `SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=180`, `SNAPBOOT_YOGA_PANEL_CONSOLE=1`).
- **Validation:**
  - `apfsck` passed on both `isc-scratch.apfs` and `isc-xart.apfs`; `verify_snapboot_invariants()` passed on all 545 disjoint chunks; `build-snapboot-check.py --allow-ramdisk` compiled cleanly with zero warnings.
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run62 deploy set (`Z:\Snapboot\xnuboot.bin` unchanged from `run58`; update `guest_image.bin` + `snapboot-boot-yoga.efi`):**
  - `build/yoga-vhe-run62/guest_image.bin`: `2,133,684,528` bytes (~1.99 GiB), SHA-256 `51a82e3c04200abcda93fd3d5d4514f6bfc17b9b4fbcaa10fdae6a3658414afd` -> `Z:\Snapboot\guest_image.bin`.
  - `build/yoga-vhe-run62/snapboot-boot-yoga.efi`: `45,568` bytes, SHA-256 `74ef1550940ecafaaa5cb6d474d2d51327fb2d1153bb5a23d969b2e35acdb4f7` -> `Z:\EFI\q1n1\snapboot-boot-yoga.efi`.
  - `Z:\Snapboot\xnuboot.bin` (unchanged): `410,518` bytes, SHA-256 `2df1accddcbacafd3517f125b5fe37c8db301b631c9ba49cc8d53fd2cd02002b`.

## run61 extends budget to 180 s past `WAIT_FOR_NODE` + hands Yoga GOP framebuffer to XNU (`-v` panel console) (2026-11-24)

- **run60 hardware milestone (`media_1795522123186_c74c3e90.jpg`):**
  - **100% CLEAN FULL-BUDGET 90 s RUN (`WDT CAP 1`, `MONITOR RAN 90255 MS`, `MONITOR WATCHDOG SEC 90`)!**
  - Periodic APSS WDT petting (`0x17410004 = 1` every 8 s inside `monitor_trace_record()`) worked on the first try — cleanly sailed past the 32 s Qualcomm hardware WDT ceiling with zero errors, zero faults, and zero `MAP PAGE FAILED` (`MAP PAGE DONE 77149 FAILED 0`).
  - `TRAPS 928606`, `CALLS 116978`, `EXCEPTIONS 4862`, `UART TX 48202`, `LAST PC 0X0000000192E30C20`, `LAST ESR 0X0000000056000080` (`SVC #0x80`).
  - `XNU CONSOLE TAIL` proved macOS userspace advanced past `launchd` + `dyld` into `apfs_boot_util` (`MOUNT_PHASE_ONE:1914`), where it had already completed 6 of 10 retries (`WAIT_FOR_NODE:272: RETRYING (4 RETRIES LEFT)....`) at the 90 s cutoff.
- **Changes (`run61`, loader-only 44.5 KiB update):**
  - `q1n1/platform/uefi/snapboot-boot.c`:
    - Added `SNAPBOOT_YOGA_PANEL_CONSOLE` (`enable_yoga_panel_console()`): after strict alignment/bounds/layout self-checks (`fb_base` 16 KiB aligned, clear of `[pins.base, pins.guest_end)`, `params[30..33]` verified), fills `params.fb_pa`/`params.fb_span` (mapped into Stage-2 by the existing `run58` `xnuboot.bin`), populates `boot_args.Video` (`v_baseAddr`, `v_display=0` `kPETextMode`, `v_rowBytes`, `v_width`, `v_height`, `v_depth=32`), and switches `serial=3` -> `serial=2` in `boot_args.cmdline` so XNU draws live `-v` macOS boot text directly on the Yoga OLED panel.
    - Cross-built `build/yoga-vhe-run61/snapboot-boot-yoga.efi` with `SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=180` (clears remaining 4 `WAIT_FOR_NODE` retries + ~50 s of post-`MOUNT_PHASE_ONE` userspace) and `SNAPBOOT_YOGA_PANEL_CONSOLE=1`, pinned to `build/yoga-vhe-run58/manifest.json`.
- **Validation:**
  - `build-snapboot-check.py --source snapboot-boot --allow-ramdisk` (`-Wall -Wextra -Werror`) compiled cleanly with zero warnings.
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run61 deploy set (loader-only update — `Z:\Snapboot\` from `run58` untouched):**
  - `build/yoga-vhe-run61/snapboot-boot-yoga.efi`: `45,568` bytes, SHA-256 `80273cd12953a83674864a36f72c4244aba76c6c5bb73a80859b50a43b0844e5` -> `Z:\EFI\q1n1\snapboot-boot-yoga.efi`.

## run60 adds periodic APSS WDT petting and extends trial budget to 90 s (2026-11-24)

- **run59 hardware milestone (`media_1795521260562_15d930f1.jpg`):**
  - **100% CLEAN FULL-BUDGET 28 s RUN (`WDT CAP 1`, `MONITOR RAN 28256 MS`) IN REAL macOS EL0 USERSPACE!**
  - `PT TCR 0X0000000080843518` (`T0SZ=24`, L0-rooted 4-level EL2 PT) worked on the first try: `SPTM_FN_BATCH_SIGN_USER_POINTER` passed completely!
  - `TRAPS 413105`, `CALLS 88823`, `MAP PAGE DONE 66591 FAILED 0`, `EXCEPTIONS 1773`, `UART TX 45727`, **zero** faults/refusals.
  - At the 28 s cutoff, `/sbin/launchd` was actively executing inside the dyld shared cache (`LAST PC 0X000000019E9779B0`, `EL1 LAST ELR 0X000000019E9779B0`) and issuing real macOS Unix/Mach syscalls (`LAST ESR 0X0000000056000080` = `EC 0x15`, `SVC #0x80`)!
- **Root cause of early stop:** `MONITOR WATCHDOG SEC 28` simply ran out of time while `launchd` was still booting (`CALLS` climbed from 78,911 at 20 s to 88,823 at 28 s). The 28 s cap existed only because the Qualcomm X1E APSS hardware watchdog (`0x17410000`) has a 20-bit max bite interval (~32 s at 32,764 Hz) and was not being petted during the monitor run.
- **Changes:**
  - `q1n1/platform/uefi/snapboot-boot.c`: map APSS WDT (`0x17410000..0x17411000`) as Device-nGnRnE XN in the EL2 page table when `console_gone && watchdog_ok`, and pet `WDT_RST` (`*(volatile uint32_t *)0x17410004 = 1`) every 8 s inside `monitor_trace_record()` (only when the monitor is alive and publishing trace ticks — a real >32 s hang still triggers a hardware reset).
  - Cross-built `build/yoga-vhe-run60/snapboot-boot-yoga.efi` with `SNAPBOOT_YOGA_BOOT_TRIAL_SECONDS=90` pinned to the exact same `run58` `manifest.json` (loader-only 44 KiB update; `xnuboot.bin` and 1.86 GiB `guest_image.bin` unchanged).
- **Validation:**
  - `build-snapboot-check.py --source snapboot-boot --allow-ramdisk` (`-Wall -Wextra -Werror`) compiled cleanly with zero warnings.
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run60 deploy set (loader-only update — `Z:\Snapboot\` from `run58` untouched):**
  - `build/yoga-vhe-run60/snapboot-boot-yoga.efi`: `44,032` bytes, SHA-256 `50b1efe2b42b84e3aa4c8ce4fa9fd12a1b71e0562f703abb86fda30b75157495` -> `Z:\EFI\q1n1\snapboot-boot-yoga.efi`.

## run59 upgrades EL2 page table to 4-level L0 (`T0SZ=24`) so `pauth_native_user` signs dyld GOTs (2026-11-24)

- **run58 hardware milestone (`media_1795519615178_0ccdca0a.jpg`):**
  - **HUGE MILESTONE — FIRST REAL macOS EL0 USERSPACE (`/sbin/launchd` PID 1) ON YOGA SLIM 7x (X1E)!**
  - `/sbin/launchd` and `/usr/lib/dyld` passed AMFI via the 1,103-entry static trust cache!
  - `LAST PC 0X00000001026EF650` (EL0 userspace), `LAST ESR 0X0000000092000006` (normal EL0 demand-paging), `MAP PAGE DONE 63776 FAILED 0`, `TRAPS 333656`, `CALLS 80432`, `UART TX 45653`, `MONITOR RAN 21565 MS`.
  - XNU console tail proved full early userspace bring-up:
    - `LIBIGNITION: 1: HELLO: HELLO FROM LAUNCHD.1.` -> `OPENED SHARED CACHE DIRECTORY: /SYSTEM/LIBRARY/DYLD.` -> `GOODBYE: IGNITION SEQUENCE COMPLETE.`
    - `ASP: AMFI POINTER INITIALIZED`
    - `DYLD.1,: DYLD CACHE MAPPED SYSTEM-WIDE: DEVELOPMENT, AUTH GOTS: MAPPED.`
    - `DYLD.1,: DYLD: SIMULATOR STATUS (/ RW: FALSE, KERNEL: FALSE, PLATFORM: FALSE, PTHREAD: FALSE,`
  - Stopped at `21,565 ms` with `WDT CAP 2` (`REPORT_CAPTURE_TERMINAL_SYNC`), `WDT PC 0XFFFFFE000C22BC74`, `WDT ESR 0`, `WDT FAR 0`, `TRACE TAIL: ... 0X3032 0X11000022 0X2FC74 0XC001 0XE328 0XE100 0XE201 0XF200 0X6019 0XC300 0X8001 0X8002` — i.e., `monitor_request` failed on `SPTM_FN_BATCH_SIGN_USER_POINTER` (selector `40 = 0x28`, traced as `0xE328`).
- **Root cause:** `Snapintosh/compat/pauth-native.S:48-51` requires `17 <= TCR_EL2.T0SZ <= 24` (4-level L0-rooted 4K EL2 translation) because `pauth_native_user` temporarily sets `T0SZ=17` (47-bit VA) inside the same L0 table to run native `pacia`/`autia` and `pacda`/`autda`. `q1n1/platform/uefi/snapboot-boot.c` built a 3-level L1-rooted EL2 page table with `T0SZ=25` (`PT TCR 0x80843519`), so `pauth_native_user` immediately returned `1` (`SPTM_SHADOW_FAILED`) on the very first `SPTM_FN_BATCH_SIGN_USER_POINTER` call from `dyld`.
- **Changes:**
  - `q1n1/platform/uefi/snapboot-boot.c`: allocate one 4 KiB L0 root page (`l0_pa`) from `pt_pool`, set `l0[0] = l1_pa | 0x3ull` (covering `[0, 512 GiB)` identically for every `T0SZ` in `16..24`), change `tcr_nvhe` (and `tcr_vhe`) from `T0SZ=25` (`0x19`) to `T0SZ=24` (`0x18`, 40-bit VA, `PT TCR 0x80843518`), and pass `pt_handoff[1] = l0_pa`.
  - Cross-built `build/yoga-vhe-run59/snapboot-boot-yoga.efi` pinned to the exact same `run58` `manifest.json` (`xnuboot.bin` and 1.86 GiB `guest_image.bin` are **unchanged** — no 1.86 GiB USB recopy needed!), with `-DSNAPBOOT_YOGA_STOP_EVENT_DIAG=1` added so any future terminal stop displays `show_terminal_event`.
- **Validation:**
  - `build-snapboot-check.py --source snapboot-boot --allow-ramdisk` compiled cleanly with `-Wall -Wextra -Werror`.
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run59 deploy set (loader-only update — `Z:\Snapboot\guest_image.bin` and `Z:\Snapboot\xnuboot.bin` from `run58` stay untouched!):**
  - `build/yoga-vhe-run59/snapboot-boot-yoga.efi`: `44,032` bytes, SHA-256 `1737a35147abe9902dd26a3daf6ee0f0696fdbdda2584547aec4a7ed31b903b2` -> `Z:\EFI\q1n1\snapboot-boot-yoga.efi`.
  - Unchanged on `Z:\Snapboot\` (verified pinned by `run59` loader):
    - `guest_image.bin`: `1,997,369,600` bytes, SHA-256 `2b79fb1e0559e6f0a969a54987a7156e2c2edc940ff5f8e5bc4317128746b36f`.
    - `xnuboot.bin`: `410,518` bytes, SHA-256 `2df1accddcbacafd3517f125b5fe37c8db301b631c9ba49cc8d53fd2cd02002b`.

## run58 attaches BaseSystem static trust cache so `/sbin/launchd` passes AMFI (2026-11-24)

- **run57 hardware milestone (`media_1795516231431_26add5d3.jpg`):**
  - **MAJOR MILESTONE:** 1.86 GiB `guest_image.bin` loaded cleanly, verified SHA-256, entered XNU (`STAGE 6`), **mounted the `26A428` `macOS Base System` APFS RAMDisk**, and XNU reached PID 1 execution (`/sbin/launchd` + `/usr/lib/dyld`) in **12,994 ms** (`TRAPS 254494`, `CALLS 71054`, `MAP PAGE DONE 62407 FAILED 0`, `UART TX 44558`).
  - Blocked cleanly on AMFI code-signature validation:
    `AMFI: WHEN VALIDATING /SBIN/LAUNCHD: PLATFORM BINARY WITH PLATFORM IDENTIFIER NOT IN TRUST CACHE`
    `AMFI: /USR/LIB/DYLD: REJECTING SIGNATURE. BINARY HAS PLATFORM IDENTIFIER BUT IS NOT IN THE TRUSTCACHE`
    `AMFI: HOOK..EXECVE() KILLING INIT (PID 1): ATTEMPT TO EXECUTE COMPLETELY UNSIGNED CODE (MUST BE AT LEAST AD-HOC SIGNED).`
    followed by XNU panic trap at `0xFFFFFE000B8C22A0`.
- **Root cause:** `J700_26A428` in `Snapintosh/probes/guestprofile.py` has `trust_cache=None`, so `run57` left `trust_cache = (0, 0, 0)` (0 entries) even though `Snapintosh/downloads/extracted/j700ap/basesystem-26A428.trustcache` (26,496 B, 1,103 Apple entries) is present and `xnuboot.bin` already implements `txm_trust_bootstrap` / `txm_trust_query`.
- **Changes:**
  - `q1n1/tools/export-yoga-ramdisk-bundle.py`: added `--trust-cache` and `--trust-cache-sha256` options; parses and validates the v2 sorted trust cache via `trustcache.parse_v2()`, binds `TrustCacheSpec` onto `xb.GUEST_PROFILE` (without modifying `guestprofile.py`), and records `trust_cache_entries` / `trust_cache_sha256` in `manifest.json`.
  - Exported `build/yoga-vhe-run58/` (`1103` Apple static trust cache entries, `545` raw chunks -> `542` disjoint chunks, invariants PASS) and cross-built `build/yoga-vhe-run58/snapboot-boot-yoga.efi` (`-Wall -Wextra -Werror`). Monitor `xnuboot.bin` is unchanged (`2df1accd…`).
- **Validation:**
  - `parse_trustcache_v2()` verified 1,103 sorted entries in `basesystem-26A428.trustcache` (SHA-256 `09c90cd2bbd3dec0902341a73720da0bd36ce48427e0c1717875ffc4a9bd4ffd`).
  - `verify_snapboot_invariants()` passed on all 542 disjoint chunks; `build-snapboot-check.py --allow-ramdisk` compiled cleanly with zero warnings.
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run58 deploy set:**
  - `build/yoga-vhe-run58/guest_image.bin`: `1,997,369,600` bytes (~1.86 GiB), SHA-256 `2b79fb1e0559e6f0a969a54987a7156e2c2edc940ff5f8e5bc4317128746b36f`.
  - `build/yoga-vhe-run58/snapboot-boot-yoga.efi`: `42,496` bytes, SHA-256 `1d65b4c849e8ea2accb67a516c2049a62e454f90711fcdf487de1b9f3c873c50`.
  - `build/yoga-vhe-run58/xnuboot.bin`: `410,518` bytes, SHA-256 `2df1accddcbacafd3517f125b5fe37c8db301b631c9ba49cc8d53fd2cd02002b` (unchanged from `run54`/`run55`/`run57`).

## run57 coalesces overlapping handoff chunks for BaseSystem RAMDisk (2026-11-24)

- **run56 hardware feedback (`media_1795514323660_a20dcea6.jpg`):**
  - New 12 GB FAT32 `Z:` partition booted cleanly through `slbounce-always.efi`, `MONITOR FILE SHA256 PASS`, and `CONTIGUOUS MEMORY RESERVATION PASS` (`0x880000000`, `0xDC010000` = 3.52 GiB contiguous RAM reserved!).
  - Failed immediately on `LOADING GUEST IMAGE GUEST IMAGE LOAD OR VERIFICATION FAILED` (0 progress dots).
- **Root cause:** `xb.build()` emits two small overlay chunks (`0x880005000+0x28` and `0x880006000+0x30`) inside the earlier `0x880004000+0x4000` handoff page. `export-yoga-ramdisk-bundle.py` serialized `sorted(chunks.items())` without coalescing overlaps, violating `snapboot-boot.c`'s strict `load_image()` invariant (`chunk.address >= previous_end`) at chunk #4.
- **Changes:**
  - `q1n1/tools/export-yoga-ramdisk-bundle.py`: added `coalesce_chunks()` (merges overlapping chunks in insertion order so later writes win, without copying the 1.86 GiB mmap'd RAMDisk) and `verify_snapboot_invariants()` (mirrors every `load_image()` check at build time).
  - Exported `build/yoga-vhe-run57/` (`544` raw chunks -> `541` strictly disjoint chunks, invariants PASS) and cross-built `build/yoga-vhe-run57/snapboot-boot-yoga.efi` (`-Wall -Wextra -Werror`).
- **Validation:**
  - `verify_snapboot_invariants()` passed on all 541 chunks (`entry_pa`, `params_pa`, `ttbr1_pa` all covered, strictly increasing non-overlapping within `[0x880000000, 0x94d000000)`).
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run57 deploy set:**
  - `build/yoga-vhe-run57/guest_image.bin`: `1,997,320,432` bytes (~1.86 GiB), SHA-256 `01a56e67bfec2584a13c9a65b8b7feb7cb601dc2c4ba797287f123c831a2cceb`.
  - `build/yoga-vhe-run57/snapboot-boot-yoga.efi`: `42,496` bytes, SHA-256 `401c738d2ee9d2805ef1bf59f4df2b6cda441def026bf933d29dea290bd0c907`.
  - `build/yoga-vhe-run57/xnuboot.bin`: `410,518` bytes, SHA-256 `2df1accddcbacafd3517f125b5fe37c8db301b631c9ba49cc8d53fd2cd02002b` (unchanged from `run54`/`run55`).

## run56 attaches 26A428 BaseSystem IOKit RAMDisk (2026-11-24)

- **Purpose:** Advance past `run55`'s `Waiting on IOMedia / Apple_HFS` by bundling the authenticated `26A428` BaseSystem APFS RAMDisk (`basesystem-26A428.apfs`, `1,862,270,976` B, `vol_uuid=a9037730-2821-4f3a-90dc-91ba521bb080`) + 208 B `system-volume-auth-blob` (`basesystem-26A428.root-hash`, SHA-256 `e3d407cc…`) using profile `j700ap-26A428-no-clpc` (which already defers `clpc`, `avd`, `scaler0`, `apr` and enables ACM software mode + SEP reply transport).
- **Changes:**
  - `q1n1/tools/export-yoga-ramdisk-bundle.py`: new Yoga standalone bundle exporter targeting `0x880000000` with 3 GiB guest DRAM (`guest_end=0x94d000000`, `work=0x94d000000`, `work_bytes=240 MiB`, `report=0x95c000000`, `reserve=3520.1 MiB`), `ramdisk_mode='iokit'`, and optional `--image-sha256` host-side container pin override while keeping `root-hash` strictly pinned.
  - `q1n1/tools/build-snapboot-check.py`: added opt-in `--allow-ramdisk` flag allowing `ramdisk_included=true` and `image_bytes <= 4 GiB - 1` (default kernel-only guard unchanged and verified).
  - `q1n1/platform/uefi/snapboot-boot.c`: added live `.` progress output every 64 MiB during `load_image()` when `pins.image_bytes > 256 MiB` (verified `q1n1_sha256` uses 64-bit byte/bit counters).
- **Validation:**
  - Negative check: `build-snapboot-check.py` rejects `build/yoga-vhe-run56/manifest.json` without `--allow-ramdisk`.
  - Regression check: `build/yoga-vhe-run55/manifest.json` still builds cleanly without `--allow-ramdisk`.
  - Cross-built `build/yoga-vhe-run56/snapboot-boot-yoga.efi` cleanly (`-Wall -Wextra -Werror`) with `--allow-ramdisk` and Yoga trial/RTC/diag defines (no `SNAPBOOT_YOGA_DEFER_MINIMAL` needed because `j700ap-26A428-no-clpc` defers those 4 nodes at bundle build time).
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run56 deploy set:**
  - `build/yoga-vhe-run56/guest_image.bin`: `1,997,320,552` bytes (~1.86 GiB), SHA-256 `dfeb6fc86c386d2ec4e79b4600623067980db42f9453e4a60becc4a37e028324`.
  - `build/yoga-vhe-run56/snapboot-boot-yoga.efi`: `42,496` bytes, SHA-256 `7c57c3812e3423d9f5525b34f50b7aec09c008514a0c27a5f084d4450711d61b`.
  - `build/yoga-vhe-run56/xnuboot.bin`: `410,518` bytes, SHA-256 `2df1accddcbacafd3517f125b5fe37c8db301b631c9ba49cc8d53fd2cd02002b` (unchanged from `run54`/`run55`).

## run55 reaches XNU root-mount wait cleanly (2026-11-24)

- **run55 hardware milestone (`media_1795495836243_cf395ba8.jpg`):**
  - **Stage 6 after 28,221 ms, `WDT CAP 1`** (clean full-budget watchdog exit — **zero** Stage-2 faults, **zero** device failures, **zero** DART/ACC/AVD refusals!).
  - **`DT DEFER OK 4/4 350572/342224`**: all 4 pinned leaf nodes (`avd`, `apr`, `clpc`, `scaler0`) passed SHA-256 + phandle + zero-ref validation and were pruned cleanly in memory before `flush_code()`.
  - `TRAPS = 217,933`, `CALLS = 63,845`, `MAP PAGE DONE 59,811 FAILED 0`, `UART TX = 36,539` bytes.
  - PC samples show XNU finished kernel/IOKit/BSD bring-up before 12,000 ms (`CALLS` flat at `63,845` at 12 s / 16 s / 20 s, idling cleanly at `0xfffffe000b8716a8`).
  - Console tail confirms `APFS`, `ASP`, `IOMFB` (`AppleDCPExpert`), `NFS`, `L2TP` initialized, ending at:
    `Waiting on <dict ID="0"><key>IOProviderClass</key><string ID="1">IOMedia</string><key>Content</key><string ID="2">Apple_HFS</string></dict>`.
  - `LOGVAR SET 0X8000000000000003` (`EFI_UNSUPPORTED`) confirms post-EBS `SetVariable` is unsupported by Yoga UEFI runtime services (resolving Task #3's diagnosis).
  - **Next milestone:** attach a root filesystem (ramdisk or disk image / ANS storage backing) to `guest_image.bin` (currently `ramdisk_included: false`, kernel-only) so XNU mounts root and launches `/sbin/launchd`.
- **Offline audit of run54 guest ADT (`guest_image.bin` offset `0xd4e0`, 350,572 B, 395 nodes):**
  - `/device-tree/arm-io/avd` (1 node, 804 B, `AAPL,phandle=0xF0`): SHA-256 `d4eb61ee06b63100f54717f31ed7b10103145737a9c9b558973d2ed3597c5a80` (matches `guestprofile.py`), 0 incoming references.
  - `/device-tree/arm-io/apr` (1 node, 460 B, `AAPL,phandle=0xF5`): SHA-256 `6665b7e5141c8b7566b18b1408dd328c61dd1bb2093b23146e9352992ad5404c` (matches `guestprofile.py`), 0 incoming references.
  - `/device-tree/arm-io/pmgr/clpc` (1 node, 6240 B, `AAPL,phandle=0x6B`): SHA-256 `237b1e098b513132301b288ef9adba814ebdc0c446acf6ab21558d3993a7f6ca` (differs from reference tree `1fe6f4fa...` only because `function-ane_perf_ctr` was already stripped at bundle build time), 0 incoming references.
  - `/device-tree/arm-io/scaler0` (1 node, 844 B, `AAPL,phandle=0xDB`): SHA-256 `ae49797bf337ccfbbb91b8b77dbc7f537fde77b497d4d6a31229427db145181a` (matches `guestprofile.py`), 0 incoming references.
- **Changes (loader-only, `SNAPBOOT_YOGA_DEFER_MINIMAL=1`):**
  - `q1n1/platform/uefi/snapboot-boot.c`: added `defer_adt_minimal_nodes()` and `defer_yoga_minimal_subtrees()`, running after `load_guest()` and before `flush_code()`. Performs full-tree read-only validation (exact path, leaf check, placeholder check, phandle match, per-node SHA-256 match, zero phandle alias or live provider reference) before decrementing parent `nchildren`, compacting in place, zeroing the freed tail, and updating `boot_args->deviceTreeLength` (`+0x68`). Stage 6 row 5 prints `DT DEFER <status> <old>/<new>` (expected `OK 4/4 350572/342224`).
- **Validation:**
  - ARM64 loader cross-built cleanly (`build/yoga-vhe-run55/snapboot-boot-yoga.efi`, 51200 bytes, SHA-256 `c65f8152b44baee6414d2b7ac665ddf201d9b24cfce18f7d95a2fba608e42713`). Monitor `xnuboot.bin` and `manifest.json` are unchanged from `run54` (`2df1accd...`).
  - Host C unit test against `appledt.DeviceTree` passed all 7 cases (`ok_4_nodes`, `hash_mismatch`, `live_func_ref`, `live_parent_ref`, `phandle_alias`, `not_leaf`, `missing_apr`).
  - **Hardware status: NOT RUN.** No USB deployment performed in this session.
- **run55 deploy pair:**
  - `build/yoga-vhe-run55/xnuboot.bin`: 410518 bytes, SHA-256 `2df1accddcbacafd3517f125b5fe37c8db301b631c9ba49cc8d53fd2cd02002b` (unchanged from run54).
  - `build/yoga-vhe-run55/snapboot-boot-yoga.efi`: 51200 bytes, SHA-256 `c65f8152b44baee6414d2b7ac665ddf201d9b24cfce18f7d95a2fba608e42713`.

## run54 compares ACC configuration and sample records (2026-11-24)

- **run54 hardware follow-up, user photo `IMG_7175.JPG`:** Stage 6 after
  9782 ms, CAP 3, `EV_S2_FAULT` at AVD version-read PC
  `0xfffffe0008bdea1c`, LR `0xfffffe0008bc4470`, ESR `0x93930005`,
  resolved IPA `0x381100000`. X0 is `0xfffffe9a68a70000`,
  W1 and W8 are both `0x1100000`, and X0 + W8 is the saved FAR
  `0xfffffe9a69b70000`. The supplied disassembly therefore took the
  caller-provided offset. 60947 mappings completed and zero failed.
  Driver initialization was visible; root mount and launchd remain
  unverified. Neither the ACC comparison nor the APR panel was exercised.
- **AVD address and caller confirmed by the user's offline extract:**
  Both trees use the `arm-io/ranges` tuple
  `<0x0, 0x210000000, 0x2f0000000>` for raw AVD
  `reg=<0x170000000, 0x1404000>`. The entire translated window is
  `[0x380000000, 0x381404000)`; the fault at `0x381100000` is its
  `+0x1100000` register. The call at `0xfffffe0008bc446c` reaches
  the version read after a non-null map. The caller also reads
  `+0x1100004`. A null map has a separate cleanup/false branch;
  the behavior of that cleanup has not been tested on the Yoga.
- **AVD offline resource audit:** The base profile in the run54
  manifest is `j700ap-26A428`. The separate
  `j700ap-26A428-no-clpc` profile already omits the hash-pinned
  `/device-tree/arm-io/avd` subtree via `defer_subtrees()`. It also
  changes other platform and service settings. A synthetic host
  fixture confirmed AVD-only omission, preservation of the sibling
  DART and bus ranges, and rejection before mutation for a hash
  mismatch or recognized live provider reference. Explicit removal
  of a known function reference also passed. The real run54 subtree
  hash and full set of incoming references have not been audited.
- **Candidate intervention:** Omit only AVD from the presented
  device tree after the current-tree identity and dependency checks.
  Retain the separate `dart-avd` and its PMGR/PMP binding. The loader
  can locate the loaded tree through boot_args but currently only
  inspects it here. It has no AVD filter. A local MAP_PAGE refusal
  is not a verified way to make AppleAVD's caller receive a null
  IOKit map. No production code change, new build or USB deployment
  was made for this audit.
- **Writer disassembly supplied by the user:** Guest PC
  `0xfffffe0009b6e658` writes immediate `0x8c0f` and PC
  `0xfffffe0009b6e664` writes immediate `0x9c0f`. Each store target
  uses the base loaded from writer X8 `+0x08` and the offset loaded
  from X8 `+0x54` or `+0x58`, respectively. These constants differ
  only in bit 12. Their event encoding and sample pairing remain unknown.
- **Caller evidence:** `0xfffffe0009b6e708` is the BL to
  `0xfffffe0009b6e5ac`, explaining the shared saved LR. The caller's
  mask load resolves to `0xfffffe000c911000 + 0x600 + 0xcb8 =
  0xfffffe000c9122b8`, then selects the lowest set bit. The consumer
  uses the same algorithm and member offset. The consumer's X0 would
  have to be `0xfffffe000c911600` for both loads to use the same VA.
  The supplied writer code does not show initialization of the sampler record.
- **Stage 6:** Below the run53 ACC rows, show writer X8 and X9 for each
  of the two confirmed PCs. Compare X8 `+0x08` with the sampler X24
  and writer X9 with sampler X16 independently. A later write at a
  different PC suppresses that row's interpretation. This uses only
  saved registers and retains the current ACC device behavior.
- **Validation:** ARM64 monitor and loader linked. Disabling the new
  diagnostics reproduced both run53 hashes. Host tests covered both
  match checks, cases where only one matches, an unexpected writer PC,
  and legacy report filtering. ACC comparison display remains
  unverified on hardware.
- **run54 deploy pair:** `build/yoga-vhe-run54/xnuboot.bin`, 410518 bytes,
  SHA-256 `2df1accddcbacafd3517f125b5fe37c8db301b631c9ba49cc8d53fd2cd02002b`.
  `build/yoga-vhe-run54/snapboot-boot-yoga.efi`, 46592 bytes,
  SHA-256 `0f7b88e2c3eaa4b7c49aa667c3dda9c631de108ca559a467c5b53105bb21e4f2`.
  The 28 s deadline and guest pin are unchanged. No USB deployment.

## run53 traces ACC selector write sites (2026-11-24)

- **run53 hardware, user photo `IMG_7174.JPG`:** Stage 6 after 8623 ms,
  CAP 3. The same ACC read at PC `0xfffffe0009b9fb0c`, IPA
  `0x211e44040`, ESR `0x93da8005`, returned RC 3. Restore bit is 1,
  the written mask is `0x3ff`, and the two selector values are unchanged.
  58931 page mappings completed, zero failed. Root mount and launchd
  remain unverified. The APR stop panel was not exercised.
- **Accepted writes, raw guest PCs:** restore `+0xf8` at
  `0xfffffe0009b6e5e8`, selector `+0x38` at `0xfffffe0009b6e658`,
  selector `+0x48` at `0xfffffe0009b6e664`. Each saved LR is
  `0xfffffe0009b6e70c`; check the instruction at `0xfffffe0009b6e708`
  before attributing this to a particular call site.
- **Sampling record:** X12 is 1, X11 is `0xfffffe000c914a38`, and X24
  is `0xfffffe000c914ab0`. The difference is `0x78`, matching the
  120-byte record stride in the supplied disassembly. X16
  `0xfffffe02005e0000` plus X9 `0x40` equals X23
  `0xfffffe02005e0040`. The supplying record's field at X24
  `+0x28` is therefore the observed offset `0x40`. The capture fixes
  the writer and reader locations; it does not determine which
  selector controls that sample or its reset behavior.
- **Scope:** For the P-cluster ACC model at `0x211e44000`, capture the
  last accepted write PC and raw LR for restore `+0xf8` and adjacent
  selector slots `+0x38/+0x48`. These writes are tracked independently
  of the generic event buffer.
- **Stage 6:** At the matching `STOP ACC READ`, `ACC LAST ACCEPTED
  WRITES` displays the three write sites, followed by stopped X12 (index),
  X16 (base VA), X9 (offset), X23 (sample VA) and X24 (record VA).
  This panel uses the PC-sample display rows and preserves the sample
  data in the report. APR diagnostics remain available. The new
  diagnostics do not read guest record memory or change MMIO results.
- **Validation:** ARM64 monitor and loader linked. Disabling the ACC
  write diagnostics reproduced both run52 hashes. Host fixtures verified
  latest-write selection, unrelated address and cluster filtering,
  missing writes, and stale terminal event handling. The ACC write panel
  is confirmed on hardware in the photo above.
- **run53 deploy pair:** `build/yoga-vhe-run53/xnuboot.bin`, 410518 bytes,
  SHA-256 `74428a1f4437331d5a9585a32aaa8aa9bb37a90686775ac9217f4cadf086410f`.
  `build/yoga-vhe-run53/snapboot-boot-yoga.efi`, 46080 bytes,
  SHA-256 `4491fbdae2f503a663cba2880f67bf6faff4658a65d09a25b727de18aaf3d4cd`.
  The 28 s deadline and guest pin are unchanged. No USB deployment.

## run52 captures DART APR model state (2026-11-23)

- **run52 hardware follow-up, user photo `IMG_7172.JPG` (2026-11-24):**
  Stage 6, 8976 ms, CAP 3. `STOP ACC READ` at PC
  `0xfffffe0009b9fb0c`, IPA `0x211e44040`, ESR `0x93da8005`,
  RC 3 (`DEVICE_UNKNOWN_REGISTER`). `RESTORED=1`, `WRITTEN=0x3ff`,
  `SEL +38=0x8c0f`, `SEL +48=0x9c0f`, and stop X12 is 1.
  59349 page mappings completed with zero failures. The console tail
  shows driver startup and no confirmed root mount or launchd. The
  terminal event does not exercise the APR panel.
- **ACC finding:** The monitor accepted the restore command and a write
  to all ten selector slots. Both adjacent selector values match the
  admitted values in the ACC boot-policy model. Its MMIO decoder has no
  counter register at `+0x40` and refuses the read before the restore-state
  checks. The capture does not identify which selector backs that read,
  the event unit, or its baseline and reset semantics.
- **Purpose:** Capture the emulated state on the exact terminal
  `POWERUP` refusal for DART ID 3 at base `0x295020000`. The existing
  backend still refuses this policy before restoring streams.
- **Stage 6:** Below `STOP DART POWERUP`, the `DART APR SID 0 MODEL STATE`
  panel shows SID 0 TCR, TTBR and enable, ID 3 INIT and POWERED bits,
  ERROR, ERROR MASK, ERROR STREAMS 0, PMGR ProRes level, and PMP ProRes
  request/ack (bit 14). Missing or ambiguous power-model owners are
  displayed as `UNAVAILABLE`. The panel takes the PC sample rows only
  for the matching APR stop. The stored PC samples remain in the report.
- **Interpretation:** This is a snapshot of the monitor's model. A
  zero POWERED bit shows that the transition did not complete. TTBR
  attachment and stream enable are separate services. The snapshot cannot
  establish the values the original Apple implementation would restore.
- **Validation:** ARM64 monitor and loader linked. With the APR diagnostic
  disabled, both output hashes match run51. A host fixture exercised the
  capture, masks, hex display, stale-event suppression, non-APR exclusion,
  and missing or duplicate model handling. APR stop display remains
  unverified on hardware.
- **run52 deploy pair:** `build/yoga-vhe-run52/xnuboot.bin`, 410518 bytes,
  SHA-256 `5cf040e36faef89fd25ae43938e4333cdff2718920f1d6afe4625c51403cb92f`.
  `build/yoga-vhe-run52/snapboot-boot-yoga.efi`, 45056 bytes,
  SHA-256 `2e9c8f3888232e3a03901d1f1fb3e05377fdfb1575d04f5c85e753bf209181cb`.
  The 28 s deadline and guest pin are unchanged. No USB deployment.

## run51 identifies DART ID 3 policy refusal (2026-11-23)

- **run51 hardware, user photo `IMG_7171.JPG`:** 10075 ms, CAP 2,
  `STOP DART POWERUP` at `0xfffffe000c22c35c`. ID 3, RC 2
  (`DEVICE_BAD_CONFIG`), one model match, base `0x295020000`,
  policy `0x2c`, INIT bitmap `0x8`, powered bitmap `0x0`. The
  model admits INIT and lacks an admitted POWERUP policy. Host fixtures
  with this identity reproduced the refusal after successful INIT
  and verified that model state stayed intact. The ACC read diagnostic
  was not exercised on this boot.
  61165 mappings completed with zero failures; the console shows
  an `IOMedia / Apple_HFS` root-media match request, not a mount.
- **DART ID 3 follow-up:** The supplied J700 extract identifies
  `/device-tree/arm-io/dart-apr` (`dart,t8110`). The `arm-io` range
  translates its `reg` base from `0x85020000` to `0x295020000`; the
  span is `0x20000`, the page size is `0x4000`, the interrupt is `0x4e9`,
  and the node declares SID 0 only (`sid-count=1`, `dart-options=0x25`).
  The model's one-stream MMIO configuration exposes one TCR/TTBR pair
  (`+0x1000/+0x1400`), and a host test verified SID 0 read/write,
  SID 1 rejection and the single-bit enable mask. The existing ProRes
  PMGR/PMP binding already covers this exact DART, although the node
  has no power-domain property. POWERUP lacks an APR restore policy.
  Capture the first POWERUP's SID 0 TCR/TTBR and enable state, and the
  APR power state at the call, before changing the model. Device-tree
  `dart-options=0x25` and monitor policy `0x2c` are separate fields.
- **run51 configuration:** for the exact ACC `+0x40` refusal,
  Stage 6 now displays the runtime ACC restore state, selector-write
  bitmap, and the stored values for adjacent selectors `+0x38/+0x48`.
  This retains the reported `DEVICE_UNKNOWN_REGISTER` outcome. AVD and
  DART stop displays remain available.
- **Validation:** ARM64 monitor and loader built. Disabling the ACC
  diagnostic reproduced both run50 hashes. Host fixtures verified
  active, explicitly zero and unwritten selector display, stale-event
  fallback, and the AVD and DART panels.
- **run51 deploy pair:** `build/yoga-vhe-run51/xnuboot.bin`, 410518 bytes,
  SHA-256 `576b66980cabab6653f6c25942207207f6d645d53df7f654a34c77fa3a9f8ad6`.
  `build/yoga-vhe-run51/snapboot-boot-yoga.efi`, 44032 bytes,
  SHA-256 `dc816cce5ff59be56b267a944afbe828b70749992a558371eefe93d833b9d5a3`.
  The 28 s deadline and guest pin are unchanged. No USB deployment.

- **User photo `IMG_7169.JPG` after the run50 handoff:** 10085 ms,
  CAP 3, `EV_DEVICE_FAILED (0x22)` at `0xfffffe0009b9fb0c`.
  Model `0x25` returned `DEVICE_UNKNOWN_REGISTER (3)` at IPA
  `0x211e44040`, ESR `0x93da8005`. This reproduces the run47 ACC
  refusal (64-bit read into X26). The AVD version-read diagnostic was not
  exercised on this boot. 61128 page mappings completed, zero failed.
  The console tail includes ApplePPM and AppleEpochManager startup.
  The root-volume mount and `launchd` are still unverified.
- **ACC guest instruction context supplied by the user:** the faulting
  function starts at `0xfffffe0009b9f850`. It walks 120-byte records and
  copies three MMIO reads into parallel arrays. The first result is
  stored unchanged from X26. Record offsets `+0x28`, `+0x40`, and
  `+0x1c` contain MMIO offsets; they are not register offsets themselves.
  The P-cluster ACC model at `0x211e44000` admits selector writes at
  `+0x38/+0x48`; the failed `+0x40` read sits between them. The separate
  ACC counter-restore window at `0x211e20000` does not cover this read.
  Event-counter sampling is plausible. The array consumer and full
  register semantics remain unverified.
- **Caller context supplied by the user:** the BL at
  `0xfffffe0009b87e70` passes a zeroed 160-byte local buffer as X1.
  That buffer is the first output array and is reused for later sample
  groups. The supplied scan found no direct stack read of it after
  the call. Its contents may be temporary; a different consumer
  would require an alias, pointer escape, or a second copy. X2 is
  object-relative (`X19 + 0x5468`).
- **Second caller context supplied by the user:** the sampling function
  derives the first three array destinations from incoming X1 at
  offsets `0`, `0x10`, and `0x20`. It derives a separate group of
  pointers from incoming X2. At BL `0xfffffe0009b9d298`, X1 is the
  containing stack structure plus `0x10`. The containing structure is
  then passed to `0xfffffe0009b9eb60` and `0xfffffe0009b9ecc0`.
  The first-array sample for index 1 (X12 in IMG_7169) would be at
  structure offset `+0x18` through this call site. The signed-clamped
  difference at structure offset zero is computed before the sample
  and uses an earlier X2 value.
- **Consumer context supplied by the user:** `0xfffffe0009b9eb60` selects
  the first-array entry by a device bitmap, converts the 64-bit sample
  to floating point, and divides it by the value from structure
  offset `+0x08`. The supplied scale bits `0x447a0000` encode
  1000.0; the reported FMOV passes floating-point bits. The initial
  caller clears `+0x08` before sampling. Its final value, the event
  source, counting unit, and reset/wrap rules remain to be established.
- **run50 configuration:** loader-only diagnostic for the matching
  run49 AVD version-read fault. Stage 6 shows the original IPA and the
  saved `X0`, `W1`, `W8`, plus whether `X0 + uxtw(W8)` equals the
  saved FAR. The line is gated on a matching CAP 3 event, PC and ESR.
  The run49 monitor, guest pin and 28 s deadline remain in use.
- **Validation:** ARM64 loader cross-built. With this diagnostic disabled,
  the loader reproduced the run49 hash. Host fixtures covered effective
  VA match/mismatch, unrelated and stale CAP 3 events, and DART CAP 2.
- **run50 loader:** `build/yoga-vhe-run50/snapboot-boot-yoga.efi`, 44032
  bytes, SHA-256
  `d265cef5ad21737c1d46dd2abc40c21ad45a22c1a1daf384c86147fdb8685610`.
  Requires the unchanged run49 monitor (410518 bytes,
  `6f4e072269bbfbf78bd3ccee1f1a8a33bc345e9a9cb06e3853973622e4211b83`).
- **AVD evidence supplied by the user:** the faulting PC is the AVD
  version-register load. Both the 412-node reference and 395-node guest
  tree carry raw `avd` reg base `0x170000000`, span `0x1404000`.
  The project uses parent bus range translation. If the `+0x210000000`
  delta seen on the supplied SEP/ANE examples also covers AVD's raw
  range, its physical base is `0x380000000`; the stop is at offset
  `0x1100000`, consistent with the saved W8 in IMG_7168. Confirm the
  exact applicable arm-io range before treating the address as undeclared.

- **run49 hardware, user photo `IMG_7168.JPG`:** 10039 ms, CAP 3,
  terminal event `EV_S2_FAULT (0x2)` at `0xfffffe0008bdea1c`, ESR
  `0x93930005`, resolved IPA `0x381100000`. The syndrome describes a
  four-byte read into X19, with DFSC 5 and S1PTW clear. This matches the
  PC and syndrome of the earlier run45 read abort and now supplies its IPA.
  The generic stage-2 stop means no existing emulation path handled the
  access. The guest driver is AVD per the supplied instruction context.
  The translated J700 window and the caller's recovery contract still
  need confirmation.
  61051 page mappings completed, zero failed. The tail includes PMGR
  startup and ApplePPM initialization. DART POWERUP diagnostics did not
  trigger on this stop. Root mount and userspace remain unverified.
- **run49 configuration:** the run48 pair adds opt-in
  `SNAP_YOGA_DART_POWERUP_DIAG=1` on the monitor and loader. When the
  exact POWERUP selector is refused, Stage 6 displays its backend result,
  DART ID, matching model count, and the first candidate's base, policy,
  INIT and powered bitmaps. The refusal and guest-visible behavior remain
  as before. Existing terminal reports remain active for other stops.
- **Validation:** both ARM64 components cross-built, and rebuilding with
  diagnostics off reproduced both run48 hashes. Host tests exercised
  missing and duplicate models, invalid INIT and powered state, a valid
  power-up, old CAP 3 panel decoding, and classification with a full log.
- **run49 deploy pair:** `build/yoga-vhe-run49/xnuboot.bin`, 410518 bytes,
  SHA-256 `6f4e072269bbfbf78bd3ccee1f1a8a33bc345e9a9cb06e3853973622e4211b83`.
  `build/yoga-vhe-run49/snapboot-boot-yoga.efi`, 43520 bytes,
  SHA-256 `1ebb8c1eb507108f0aa83292729d9857d98b07ad03c7a70365035e371ce823c4`.
  The 28 s deadline and guest image pin are unchanged. Capture the full
  Stage 6 screen, especially `STOP DART POWERUP`, `ID / RC / MATCHES`,
  and `FIRST BASE / POLICY / INIT / POWERED` if present.

- **run48 hardware, user photo `IMG_7167.JPG`:** Stage 6 after 10075 ms
  with CAP 2, 61094 mappings completed and zero failed. The terminal
  event is `EV_MONITOR (0x1)` at `0xfffffe000c22c35c`, with
  `X16=0x0000000300000005`, `X0=0x3`, `X1=0x8117`.
  The existing transcript decoder resolves command 0, domain 0, table 3
  (`T8110_DART`), endpoint `0x5` (`POWERUP`). Only `X0` is an input to
  this operation, selecting DART ID 3. The generic event does not carry
  the backend result. Host fixtures confirmed that a missing owner, an
  unsupported or duplicate model, and invalid INIT or MMIO state each
  cause refusal. Run48 does not identify which case occurred on the Yoga.
  Console tail reached ANS provider probes and AppleT8140PMGR startup.
  Root-volume mount and userspace remain unverified. The truncated console
  tail cannot establish whether the earlier `F703` retries went away.
- **run48 configuration:** the run45 monitor configuration adds
  `SNAP_SPMI_SCRATCH=1`. This enables the existing volatile SID 14 scratchpad
  for the `F703` reads and writes seen in run47; the RTC and ACC device
  contracts are unchanged. The run47 loader configuration keeps the 28 s
  watchdog and terminal event panel, with the new monitor size and SHA pinned.
- **Host verification:** replaying the SPMI FIFO requests for `F703` produced
  NACK with the flag off and ACK plus stored-value readback with the flag on.
  Model restart cleared scratch, `F704` RTC offset reads/writes and `F802`
  counter advancement still passed, and a cross-boundary write and a wrong
  slave still failed. Rebuilt control monitor and loader matched the run45
  and run47 hashes. The EFI pair was linked with the same PE timestamp
  (`1795435636`). No USB deployment.
- **run48 deploy pair:** `build/yoga-vhe-run48/xnuboot.bin`, 410518 bytes,
  SHA-256 `6164300d98d35318b5ec5b985e5033cf2a07c13388097f4405043b089077c188`.
  `build/yoga-vhe-run48/snapboot-boot-yoga.efi`, 43008 bytes,
  SHA-256 `4d12f2c68f85252978ec72438f1c946e39b5c51ba586a3efbef203a8b79ee081`.
  The guest image pin is unchanged. Compare actual `F703` messages if the
  capture covers the PMU block, then record the terminal event and boot
  milestone independently. Absence from a truncated tail is inconclusive.

- **run47 hardware, user photo `IMG_7160.JPG`:** Stage 6 after 9761 ms
  (`CAP 3`), 60901 mappings complete, zero failed, `TLB` 1331 ms. The
  terminal event is `0x22` (virtual device operation rejected), PC
  `0xfffffe0009b9fb0c`, A `0x0000002500000003`, B `0x211e44040`, C
  `0x93da8005`. This is an 8-byte read into X26 from IPA `0x211e44040`;
  model kind `0x25` returned 3 (`unknown register` in the host decoder).
  Host replay confirmed `PMGR_ACC_BOOT_POLICY_V1` at `0x211e44000` rejects
  reads at `+0x40` without changing model state. The guest use of the loaded
  value and the register contract are still unknown. The SPMI `F703` errors
  come from a different device, the Yoga RTC model at `0x308700000` (kind
  `0x30`). No root-volume mount or userspace proof.

- **User photo `IMG_7159.JPG` after the run46 handoff:** Stage 6 after
  10188 ms with CAP 2, PC `0xfffffe000c22c35c`, ESR/FAR zero. This is not
  the earlier CAP 3 read-abort snapshot. A monitor call refusal is a lead;
  CAP 2 alone does not identify the call or the reason it stopped.
  `MAP PAGE DONE` 61103, `FAILED` 0, `TLB` 1356 ms, console 60311 bytes.
  The log now visibly waits for the `IOMedia` / `Apple_HFS` match; it does
  not show a mount or tie the early stop to storage.
- **run47 loader (hardware result above):** keeps run45 monitor and 28 s
  window. Shows terminal event kind, saved event PC and full X16 on both
  CAP 2 and CAP 3. An unrelated last event is explicitly marked `LAST
  EVENT`; no IPA is attributed to a mismatched capture.
  `build/yoga-vhe-run47/snapboot-boot-yoga.efi`: 43008 bytes, SHA-256
  `3c121097759ab15034dae3df1abd7987b87cdea54f496d5492c9b2a38532acfb`.
  ARM64 build and synthetic panel tests PASS; no deployment.

- **28 s reuse trial result, user photo `IMG_7158.JPG` (run45 B by test
  sequence):** Stage 6, monitor return and report status zero, but stopped at
  10149 ms with `WDT CAP 3`, not the watchdog deadline. 61106 maps completed,
  zero failed; dispatch 1481 ms, sync subtotal 1400 ms. The 60627-byte console
  tail includes AppleDCPExpert, I2C and AppleSEPManager driver messages. No
  root mount or userspace observed. This is one A/B observation, not a
  fixed-work benchmark or a qualified speedup.
- **New terminal capture:** PC `0xfffffe0008bdea1c`, ESR `0x93930005`, FAR
  `0xfffffe5e58210000`. Lower-EL data abort, read, level-1 translation fault;
  the shown FAR does not identify the IPA or backing device. CAP 3 can record
  a raw stage-2 abort or a model-dispatch refusal. Determine the event kind
  and the IPA before changing a mapping, permission, or device model.
- **run46 loader only, previous diagnostic:** same run45 monitor pins and 28 s
  window, adds `SNAPBOOT_YOGA_STOP_EVENT_DIAG=1` with terminal event kind and
  resolved IPA (when available). Monitor and report layout are unchanged.
  `build/yoga-vhe-run46/snapboot-boot-yoga.efi`: 42496 bytes, SHA-256
  `f0c3f8328956c0fa762e2e399adc0fc64328657df5534f3b0be4c16ce2801393`.
  Cross-build and synthetic event-panel tests PASS; no USB writes.

- **run44 A hardware result, confirmed by the user (`IMG_7157.JPG`):**
  reached Stage 6 in the 28 s trial with both monitor return and report
  status zero. `MONITOR RAN`
  28222 ms; `MAP PAGE DONE` 50096, `FAILED` 0; dispatch 22019 ms
  (`WALK 6 / INS 8 / TLB 21947 / OTHER 56` ms). WDT PC is unchanged from
  run43 (`0xfffffe000c22b408`), but `STOP X19` advanced to `0x24e324000`.
  The 22832-byte log reaches AES and AppleSecureRepair driver messages;
  root mount and userspace remain unconfirmed. Do not count the
  different-duration run43 comparison as a speedup.
- Both loaders extend the diagnostic watchdog from 26 to 28 seconds. APSS
  remains at ~32 seconds and arms before monitor entry; the nominal
  four-second difference is not a measured return margin.
- **run44 A (window only):** loader is 41984 bytes, SHA-256
  `42c8c42c523c629a90516d736ce499965706328cb22468814112b5d6583b3c22`.
  It uses the original run43 monitor; the same size and emitted SHA-256 were
  reproduced with the reuse flag off.
- **run45 B (window + reuse):** opts into `SNAP_KERNEL_VIEW_REUSE=1` only.
  Exact hits keep the existing live copies; misses refresh and publish as
  before. Both use the identical final `DSB ISHST; TLBI ALLE1IS; DSB ISH; ISB`
  on success. Monitor is 410158 bytes, SHA-256
  `a1fa1bc517a04807eaea3bcf6530bd24ca72954aeb7bb62f25e9314773dcb844`.
  Loader is 41984 bytes, SHA-256
  `5fbf94a1a4d6e44732e5b2b36966039213abf3fee8ccfbcd733d07c1434aea1f`.
- **Build:** `bash build/yoga-vhe-run44/build-monitor.sh` emits both versions
  in fresh output directories. Both keep the same guest pins, Stage 6 timing
  instrumentation and software stop/report path. No USB deployment in this
  code session.

- **run32–42, prior hardware evidence:** restoring host PAN fixed the loader
  return (`STAGE 6`). run37 printed `Darwin Kernel Version`. run39's
  `-noprogress` bypassed the framebuffer progress loop and reached IOKit;
  run41's virtual PMU RTC used UEFI UTC and logging reached later drivers.
  There is still no verified root-volume mount, `launchd`, or desktop.
- **run42, prior hardware baseline:** in the 26 s watchdog window, `MAP_PAGE`
  dispatch accumulated 19.94 s while the sampled cursor was still advancing.
  Of 45,354 completed mappings, 43,033 were counted outside declared memory;
  the failure counter was zero. The outside count alone does not identify the
  target device or the slow operation.
- **run43 hardware, user photo `IMG_7155.JPG`:** Stage 6 passed in the same
  26 s window (`MONITOR RAN 26221 MS`). `MAP PAGE DISPATCH` was 20581 ms:
  `WALK 5`, `INS 8`, `TLB 20514`, `OTHER 53` ms (truncated individually).
  `TLB` times the whole `shadow_tlb_sync()` call, not a hardware TLBI alone.
  `MAP PAGE DONE` was 46783, `FAILED` 0, `OUTSIDE` 45087, `DEVICE` 488.
  The largest recorded outside span starts at `0x2207b0000`, covers 44082
  16 KiB pages (~689 MiB), and ends just after `STOP X19 = 0x24b874000`.
  This locates a large contiguous mapping series; it does not identify the
  backing device or prove the loop completed. `WDT PC = 0xfffffe000c22b408`;
  the 20013-byte console tail still shows audio DMA initialization. No
  root-volume mount or userspace milestone is visible in the photo.
- **Artifacts:** `build/yoga-vhe-run43/xnuboot.bin` is 408110 bytes,
  SHA-256 `1dd3f216d44dbd00c3251b69ef5ea556dc75c554eb314412bd828ef92a6b1b1f`;
  `build/yoga-vhe-run43/snapboot-boot-yoga.efi` is 41984 bytes,
  SHA-256 `a84dff98f7310a27bbd465d5a79d98e1fc9c0251f12dbecbef6d5c975968b573`.
  `bash build/yoga-vhe-run43/build-monitor.sh` built and pinned the pair.
  No deployment or USB verification was performed in the code session.

## Historical blocker — run29, resolved on hardware by run32

`STAGE 4` reaches `0x8201` and `.Lel2_pt_exit_restore` in `Snapintosh/probes/xnuboot.S` finishes restoring UEFI's `HCR_EL2` (`E2H=1, TGE=1`), `MAIR_EL2`, `TCR_EL2`, `TTBR0_EL2`, and `SCTLR_EL2` (Bar 4 green lights up), **then immediately crashes/stalls on the first jump or access into `snapboot-boot.efi` (`loader_base`) or `stack`**, leaving yellow `STAGE 4` frozen until the 32 s APSS watchdog resets:

- Without `0x8202`: returning from `.Lel2_pt_exit_restore` toward `enter_monitor` / `apss_disarm_quiet()` never reaches green `STAGE 6` (`media_1795412211556_ca2b386d.jpg`).
- With `0x8202`: Bar 1–4 light up, then `bl xnuboot_yoga_trace` -> `monitor_trace(0x8202)` in `snapboot-boot.efi` faults before Bar 5 or drawing `0x8202` (`media_1795413954801_0214739b.jpg`). Because `xnuboot_restore_host` already restored post-EBS UEFI `VBAR_EL2`, any fault after `0x8106` spins in UEFI vectors until APSS reset.

**Historical run29 diagnostic pair** (archive details; not a statement of the
current contents of USB `Z:`):
- `build/yoga-vhe-run29/xnuboot.bin` == `Z:\Snapboot\xnuboot.bin` == `manifest.json` (`monitor_sha256`): `c19ec4295e94aa9041d7085db4a86e31688a6d7a741016713290f2d171749466` (`406062` bytes)
- `build/yoga-vhe-run29/snapboot-boot-yoga.efi` == `Z:\EFI\q1n1\snapboot-boot-yoga.efi`: `25490a3bb276b3b4d0b6660dda0f89a71c72c9425eec7c41ad804dfbf91a9ebf` (`31744` bytes)
- `Z:\Snapboot\guest_image.bin`: `ae2848ecf77e5b88b9415dca8b5a98bdf680a6090b36d89904ab275df9054715` (untouched)
- What this deployed build adds:
  - `Snapintosh/probes/xnuboot.S` (`597-614`): Bar 5 (`ldr x1, [sp, #-16]`, yellow `0x00FFFF00`), Bar 6 (`ldr w1, [x30]`, orange `0x00FF8800`), Bar 7 (after `0x8202`, blue/red `0x000000FF`) at upper-right (`y=20..27`).
  - `q1n1/platform/uefi/snapboot-boot.c` (`1870-1877`): prints `UEFI TCR`, `UEFI TTBR0`, `UEFI SCTLR` at right-column rows 12–14 (`col 40`) before `enter_monitor`.

## Hard constraints

1. **Never touch the internal NVMe** (disk 0). Only the USB stick is written.
2. **USB layout** — the loader lives at `\EFI\q1n1\snapboot-boot-yoga.efi`,
   not `\EFI\BOOT\BOOTAA64.EFI`. `startup.nsh` runs:
   collector -> `load slbounce-always.efi` -> pause -> loader.
3. **Manifest is pinned.** After rebuilding the monitor, update
   `build/<run>/manifest.json` `monitor_bytes` and `monitor_sha256`, then rebuild
   the loader (the loader embeds the expected hash of both monitor and guest).
   A mismatch prints `MONITOR FILE VERIFICATION FAILED`.
4. **`guest_image.bin` hash** `ae2848ecf77e5b88b9415dca8b5a98bdf680a6090b36d89904ab275df9054715`
   must not change.
5. **The probe image has no `.bss` and no `.data`.** The linker script rejects
   both ("probe has bss/data; keep state in the work area"). Keep diagnostic
   state in `struct context`, in file-scope `static const`, or in registers.
6. **No cross-boot DRAM.** RAM does not survive this platform's firmware boot,
   so the only persistence is UEFI variables (runtime services work after
   `ExitBootServices`). Files can only be written before EBS or on the next boot.

## Build commands

Monitor (WSL Ubuntu-24.04):

```sh
cd /mnt/c/Users/12/Documents/工程机/Snapintosh-X1E
bash build/<run>/build-monitor.sh          # copies build-monitor.sh from any earlier run dir
```

Loader and collector (need `clang`/`lld-link` from `/usr/lib/llvm-18/bin`):

```sh
PATH=/usr/lib/llvm-18/bin:/usr/local/bin:/usr/bin:/bin \
  python3 q1n1/tools/build-snapboot-check.py build/<run>/manifest.json \
          build/<run>/snapboot-boot-yoga.efi --source snapboot-boot
# same for --source snapboot-collect
```

The tool refuses to overwrite an existing output; delete it first.

Deploy to USB, then verify every hash with `Get-FileHash` before booting:

```powershell
Copy-Item <built> 'Z:\Snapboot\xnuboot.bin'
Copy-Item <built> 'Z:\EFI\q1n1\snapboot-boot-yoga.efi'
```

Keep the previous file as `<name>-<first 8 hex>.bin/.efi` next to it.

## What the screen means

The loader owns the framebuffer. The monitor draws only through the loader's
callback, one line of text and a 20-entry history list.

| Marker range | Meaning |
| --- | --- |
| `0x2000 + n` | trap index (`n` is `c->traps`) |
| `0x3000 + EC` | exception class |
| `0x10000000 + ISS` | full ISS of a system-register trap |
| `0x5000 + PC` | guest PC low 20 bits |
| `0x6000` | `HCR_EL2` low 6 bits |
| `0xC000` / `0xC300` | `MDSCR_EL1` low 3 bits at entry / exit |
| `0xE100` / `0xE101` | `step_arm(c,0)` / `step_arm(c,1)` |
| `0xE200 + n` | `open_guards` count |
| `0xF000 + mode` | `guard_open`, mode in low 4 bits |
| `0xF100 + (pa>>12)` | guarded page number, low 12 bits |
| `0xF200` | `guards_close` (bypasses 10 Hz screen throttle) |
| `0x50`-`0x3A` (hex) | first-trap phases inside `xnuboot_trap` |
| `0x7000..0x7800` | `xnuboot_async` entry (`0x7000+which`), `0x7101..0x7109` enter/leave, `0x7201..0x7206` locked timer/watchdog, `0x7800+which` return |
| `0x8001` / `0x8002` | `xnuboot.S` `exit` before / after `xnuboot_report` |
| `0x8101..0x8109` | `xnuboot_report` phases (`0x8105/8106` wrap `xnuboot_restore_host`) |
| `0x8201` / `0x8202` | `xnuboot.S` before `.Lel2_pt_exit_restore` / after MMU+VHE restore |
| `0x8301` / `0x8302` | `snapboot-boot.c` after `enter_monitor` return / after `apss_disarm_quiet` |
| Upper-right bars (`y=20..27`) | `.Lel2_pt_exit_restore` 1–7: white (pre M=0), cyan (M=0+E2H=1), magenta (`ttbr0`+`tlbi`), green (`sctlr` M=1), yellow (`ldr [sp,-16]`), orange (`ldr [x30]`), blue/red (post `0x8202`) |

`PT STAGE` is the page-table handoff: 1 = tables installed, 2 = regime
switched, 3 = monitor main flow running.

## Next tasks

### 1. Why the step loop never ends — DONE (verified on hardware 2026-11-23)

Resolved by fixing `guard_step()`/`monitor_request()`/`vcpu_debug_prepare()`:
guest steps through multiple stub calls (`TRAPS` 59 -> 111) and reaches
`guards_close` (`0xF200`) cleanly.

### 2. Identify the early exits (ACTIVE)

1. For AVD, audit the exact presented subtree hash and the retained
   references to every phandle in it using a supplied text extract.
   Establish whether the driver can match another provider before
   publishing an AVD-only tree variant. Preserve `dart-avd` and the
   independent power bindings. The null-map cleanup remains untested.
2. For CAP 2, verify the first `dart-apr` POWERUP's SID 0 TCR, TTBR and
   enable state, and whether APR's existing PMGR/PMP state is ready at
   the call. Its ID, translated MMIO range and one-stream geometry are
   established by the J700 extract and run51.
3. For the ACC `+0x40` refusal, use run54 to compare the programming
   and sampling pointers, and trace references to table
   `0xfffffe000c914a38` for the index-1 record's initialization.
   Establish the selector and sample pairing, baseline/reset behavior,
   and denominator at structure `+0x08` before adding a count source.
4. Keep run44/run45 available for the performance comparison. A speed claim
   requires repeat boots per variant with equivalent mapping work. `TLB`
   includes refresh and publication, not only TLBI.

### 3. Get the run's evidence off the machine

run33 returned `EFI_UNSUPPORTED` from `SetVariable("SNAPBOOT-LOG", ...)` on
this firmware. Use the Stage 6 photo as primary evidence. `CONSOLE BYTES`
reflects the legacy 1024-byte field; use `XNU CONSOLE TAIL` for the total and
latest output. The bundle is still kernel-only (no ramdisk).

## Working with a coding model on this tree

- Point it at this file first, then at one subsystem directory. Do not have it
  read the whole tree; the interesting code is `Snapintosh/probes/xnuboot/`
  (trap, stage 2, prepare) and `q1n1/platform/uefi/` (loader, collector).
- Give the acceptance criterion, not the implementation: "the screen must show
  X", "QEMU must still reach `Darwin Kernel Version` for modes A and B".
- QEMU validates everything except hardware-specific behaviour: its TCG does
  not raise architectural software-step exceptions, does not implement VHE
  entry, and has no APSS watchdog.
- One hardware run costs a reboot plus a two-boot cycle; batch independent
  changes into one build.
