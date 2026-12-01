/* SPDX-License-Identifier: MIT */
// AdrenoDrawCommands.m - a8xx sysmem draw packets for ADRENO_KCMD_IB packages. See AdrenoDrawCommands.h.
//
// Function names follow q1n1 (3f2966d): RD = tools/a16gpu_render.py, M = tools/a16gpu_p6p7.py,
// B = tools/a16gpu_bindings.py. Register sequences are M/RD's (gallium's a8xx sysmem batch), in their order, so
// a package's IB equals RD.build_ib dword for dword once addresses are normalised (tools/test-adreno-draw-package.py).
#import "AdrenoDrawCommands.h"
#import "AdrenoTextureBindings.h"
#import <os/log.h>
#import "AdrenoShader.h"
extern void AdrenoLogZeroTexture(NSString *function, NSString *argument, NSInteger index);   // AdrenoCommandBuffer.m
#import <objc/runtime.h>
#include <os/lock.h>
#include <stdatomic.h>
#include <math.h>
#include <stdarg.h>
#include <string.h>
#include <time.h>
#include "AdrenoStagingPolicy.h"
#if ADRENO_UBO_MIRROR
#include "AdrenoCodeScan.h"
#endif

#if ADRENO_PERF_COUNTERS
static _Atomic uint64_t gAdrenoPerfRenderPasses, gAdrenoPerfDraws, gAdrenoPerfDwords, gAdrenoPerfOtherPasses;
void AdrenoPerfCounters(uint64_t out[4]) {
    out[0] = atomic_load(&gAdrenoPerfRenderPasses); out[1] = atomic_load(&gAdrenoPerfDraws);
    out[2] = atomic_load(&gAdrenoPerfOtherPasses); out[3] = atomic_load(&gAdrenoPerfDwords) / 1000;
}
#endif

// The rest of this translation unit lives in AdrenoDrawCommands/, split into parts that are #included here in their
// original order, so the compiler still sees one unit (build.sh compiles only this file). Tools that read the
// source as text expand the parts with the Snapintosh umbrella's tools/source_text.py.
// Clang checks nullability completeness in included files but never in the main file. The parts are this file's
// text, so they keep its diagnostics: CommandStream.m annotates one pointer, which would flag all the others.
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wnullability-completeness"
#include "AdrenoDrawCommands/CommandStream.m"
#include "AdrenoDrawCommands/SharedPassState.m"
#include "AdrenoDrawCommands/ProgramExports.m"
#include "AdrenoDrawCommands/ProgramState.m"
#include "AdrenoDrawCommands/DrawPlan.m"
#include "AdrenoDrawCommands/UniformBuffers.m"
#include "AdrenoDrawCommands/Textures.m"
#include "AdrenoDrawCommands/RenderPass.m"
#include "AdrenoDrawCommands/DrawEncoding.m"
#include "AdrenoDrawCommands/Compute.m"
#include "AdrenoDrawCommands/Blit.m"
#include "AdrenoDrawCommands/IBPackage.m"
#pragma clang diagnostic pop
