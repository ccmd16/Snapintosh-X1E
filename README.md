# macOS Driver & Bring-up Archive for Snapdragon X Elite (Adreno X1-85 / A7xx)

> **Project Status: Archived (Research Handoff)**  
> This repository archives our bring-up work porting the [Snapintosh](https://github.com/Snapintosh/Snapintosh) `AdrenoMetal.bundle` (originally written for Snapdragon X2 Elite / Adreno X2-90 A8xx) and EL2 boot flow to **Lenovo Yoga Slim 7x (Snapdragon X Elite X1E-78-100 / Adreno X1-85, chip ID `0x43050c01`, A7xx)** running stock **macOS 27 (`26A428`)**.
>
> **Why we are archiving this Snapintosh-based port:**  
> Snapdragon X Elite (Oryon v1) lacks hardware 16 KiB translation granule support (`TGran16`). Running stock 16 KiB macOS XNU under Snapintosh's EL2 `q1n1` monitor requires software 16 KiB -> 4 KiB shadow page tables and a constrained physical memory window. With upstream Snapintosh inactive since Oct 2026 and [UniXNU](https://github.com/UniXNU/UniXNU) now supporting native EL1 4 KiB **macOS 27.3 (`26C5035r`)**, full physical RAM, Oryon (SM8750), and native A7xx (`Adreno740` / `NativeMetal`), we are moving future X1 Elite work to a clean UniXNU device port.

---

## 中文简介

本仓库归档了我们在 **Lenovo Yoga Slim 7x（骁龙 X Elite / Adreno X1-85 `0x43050c01`，A7xx 架构）** 上基于 Snapintosh 移植 macOS 27（`26A428`）图形驱动（`AdrenoMetal.bundle`）的源码、GitHub Actions 构建流水线与实机调试记录。

由于骁龙 X Elite（Oryon v1）硬件不支持 16KB 页表粒度，Snapintosh 的 EL2 16KB->4KB 影子页表方案在内存完整利用与性能开销上存在难以绕过的结构性限制，我们决定在此收尾公开全部成果，后续将转向原生 EL1 4KB 内核的 **UniXNU** 路线。

---

## Repository Layout & Branches

| Branch | Contents |
| --- | --- |
| `main` / `codex/yoga-a7xx-run251` | Latest A7xx `AdrenoMetal.bundle` source (`Snapintosh/gpu/adreno-kext/plugin/AdrenoMetal`), A7xx verification scripts (`build/`), and Xcode 27 CI workflow (`.github/workflows/run251-plugin.yml`, `ci/build-a7xx-run251.sh`). |
| `codex/yoga-a7xx-run246` | `libAdrenoCompiler.dylib` (`air2ir3` + Mesa ir3) arm64e rebuild workflow and patch disabling FS texture prefetch (`num_sampler_prefetch = 0`) for A7xx (`ci/compiler-run246.patch`). |
| `codex/yoga-a7xx-kext-build` | Yoga A7xx kernel driver (`AdrenoX2` kext) CI build branch. |
| `snapintosh-x1e` | Full Yoga Slim 7x bring-up workspace snapshot (`Snapintosh`, `q1n1`, `tools`). |

---

## Verified X1-85 (Adreno A7xx, `0x43050c01`) Findings & Fixes

### Working / Fixed in This Repository
1. **A7xx FS Texture Prefetch Hang / Corruption (`run246`)**:
   - Patched Mesa ir3 / `libAdrenoCompiler.dylib` (`has_fs_tex_prefetch = false` / `num_sampler_prefetch = 0`) for A7xx (`CDHash adf6a57befe8905381d88e458687309a48ad3404`).
2. **A7xx vs A8xx Register & State Encoding (`7decc44`, `2314d5b`, `639fe04`, `80aa895`)**:
   - Fixed A7xx rasterizer depth-clamp register encoding and guarded A8xx-only `TPL1_MODE_CNTL.CLAMP_DISABLE`.
   - Fixed A7xx sysmem render-pass `BUFFERS_LOCATION`: set `BUFFERS_IN_SYSMEM` (`3`) on both `GRAS_SC_BIN_CNTL` and `RB_CNTL` in `AdrenoDrawCommands/RenderPass.m` (omitting it left bits `22..23` at `0 = BUFFERS_IN_GMEM` on A7xx).
   - Restored `PC_MODE_CNTL = 0x00001F1F` in `AdrenoDrawCommands/SharedPassState.m`.
   - Added `os_log_error` diagnostics in `AdrenoShader.m` and `AdrenoPipeline.m` for shader compilation and render-pipeline creation failures.
3. **Boot & Platform Bring-up Notes (in `q1n1` / monitor)**:
   - Reached macOS 27 (`26A428`) multi-user `WindowServer` (60 fps display present, hardware cursor) and `Language Chooser` (`Setup Assistant`) on Yoga Slim 7x.
   - Disabling `SNAP_ERET_SNAPSHOT` (`SNAP_ERET_SNAPSHOT=0`) resolved the early `launchd` `ERET 0x0` exit.

### Root-Caused Remaining Issues (as of `run255`, `80aa895`)
If you continue working on Snapintosh A7xx, here are the exact root causes captured on Yoga Slim 7x hardware in `run255`:

1. **`ADRENO_UBO_MIRROR` (`CP_MEMCPY` prelude) Cache Coherency Bug on A7xx**:
   - With `ADRENO_UBO_MIRROR=1` (default), `circle-single` (`TmuaXfc_Ixrg_Icir`) exhibits corner-row corruption (`left:[16,11,9,7,6,5,4,3,3,2,10,11,12,13,14,15]`).
   - Running with **`ADRENO_GPU_PERF_OFF=mirror`** restores `circle-single` to **100% pixel-perfect symmetry** (`left/right: [16,11,9,7,6,5,4,3,3,2,2,1,1,1,1,1]`).
   - Recommendation: disable `ADRENO_UBO_MIRROR` on `ADRENO_TARGET_A7XX` (or fix the A7xx `CP_MEMCPY` prelude cache clean/invalidate sequence).
2. **`Language Chooser` (`Failed to create textPipeline`) — Upstream `air2ir3` Compiler Gap**:
   - Captured via `AdrenoShader.m`:
     ```text
     shader compile failed for textFragment: UNSUPPORTED/ERROR: phi of pointers that are loaded, made from integers or returned by calls: %47 = phi ptr addrspace(1) [ %45, %37 ], [ null, %9 ]
     ```
   - `air2ir3` needs support for `phi ptr addrspace(1)` with a `null` incoming value.
3. **`VTMTSComputeFunction` Compile Failure — Upstream `air2ir3` Intrinsic Gap**:
   - Captured via `AdrenoShader.m`:
     ```text
     shader compile failed for VTMTSComputeFunction: UNSUPPORTED/ERROR: AIR intrinsic not implemented in prototype: air.pack.unorm4x8.v4f16
     ```
4. **Remaining Offscreen Corner Cases**:
   - `circle-group` (`TbdsXfc_Icir_Isrc`), `continuous-group` (`TbdsXfc_Isup_Isrc`), and `continuous-single` (`TmuaXfc_Ixrg_Isup`) still show A7xx rendering discrepancies after `BUFFERS_IN_SYSMEM` and `ADRENO_GPU_PERF_OFF=mirror`.

---

## Building via GitHub Actions

The workflow [`.github/workflows/run251-plugin.yml`](.github/workflows/run251-plugin.yml) builds and verifies the signed `arm64e` `AdrenoMetal.bundle` on a macOS / Xcode 27 runner (`runs-on: xcode-27`):

```bash
bash ci/build-a7xx-run251.sh "$RUNNER_TEMP/a7xx-build" "$RUNNER_TEMP/a7xx-artifact"
```

It outputs `AdrenoMetal-a7xx-run251.tar.gz`, `SHA256SUMS.txt`, and `actions-artifact.json` containing the verified `plugin_cdhash` and `compiler_cdhash`.

---

## Acknowledgements & License

- Built on top of [Snapintosh](https://github.com/Snapintosh/Snapintosh), [SnapMetal](https://github.com/Snapintosh/SnapMetal), [air2ir3](https://github.com/Snapintosh/air2ir3), and Mesa Freedreno/Turnip.
- Individual files retain their upstream SPDX / MIT / original license headers.
