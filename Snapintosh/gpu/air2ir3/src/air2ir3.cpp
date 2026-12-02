/* SPDX-License-Identifier: MIT */
// air2ir3 — offline compiler: Metal AIR (LLVM bitcode from a .metallib) -> NIR (Mesa) -> ir3
//           (Adreno A8xx / X2-90 ISA).  Stage-6 hardened version.
//
// Scope: WindowServer-class shaders (SkyLight, CoreDisplay, QuartzCore): vertex + fragment (+ simple
// kernels), constant buffers, device buffers, sampled/read textures, constexpr samplers, function
// constants (scalar + vector, by index or by name), function-constant-gated arguments/outputs,
// function-constant attribute index expressions, framebuffer fetch, unstructured CFG.
// Unsupported constructs abort with "air2ir3: UNSUPPORTED/ERROR: <exact missing feature>".
//
// The binding ABI implemented here is BINDING-ABI.md (abi_version 5); the cache key and sidecar are
// described in CACHE-FORMAT.md (format 4).  The compiler is a library (air2ir3_api.h); the CLI at the
// end of this translation unit (air2ir3/cli.cpp) is a thin wrapper over the same entry point.
//
// Usage: air2ir3 --help
#include "llvm/ADT/DepthFirstIterator.h"
#include "llvm/ADT/PostOrderIterator.h"
#include "llvm/ADT/APSInt.h"
#include "llvm/ADT/StringRef.h"
#include "llvm/Analysis/ConstantFolding.h"
#include "llvm/Analysis/InstructionSimplify.h"
#include "llvm/Analysis/PostDominators.h"
#include "llvm/Analysis/ValueTracking.h"
#include "llvm/IR/ConstantRange.h"
#include "llvm/Analysis/TargetLibraryInfo.h"
#include "llvm/IR/Dominators.h"
#include "llvm/Transforms/Utils/Local.h"
#include "llvm/IR/CFG.h"
#include "llvm/Bitcode/BitcodeReader.h"
#include "llvm/IR/Constants.h"
#include "llvm/IR/DataLayout.h"
#include "llvm/IR/GetElementPtrTypeIterator.h"
#include "llvm/IR/IRBuilder.h"
#include "llvm/IR/Instructions.h"
#include "llvm/IR/IntrinsicInst.h"
#include "llvm/IR/LLVMContext.h"
#include "llvm/IR/Module.h"
#include "llvm/IR/Operator.h"
#include "llvm/IR/Verifier.h"
#include "llvm/Passes/PassBuilder.h"
#include "llvm/Support/MemoryBuffer.h"
#include "llvm/Support/SHA256.h"
#include "llvm/Support/raw_ostream.h"
#include "llvm/Transforms/Utils/Cloning.h"
#include "llvm/Transforms/Utils/Evaluator.h"

#include <algorithm>
#include <array>
#include <chrono>
#include <cmath>
#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <functional>
#include <map>
#include <mutex>
#include <set>
#include <string>
#include <unordered_map>
#include <vector>

#include "nir.h"
#include "nir_builder.h"
#include "nir_builtin_builder.h"
#include "glsl_types.h"
#include "util/blob.h"
#include "freedreno_dev_info.h"
#include "ir3_compiler.h"
#include "ir3_nir.h"
#include "ir3_shader.h"
#include "a8xx_sampler.h"
extern "C" {
#include "disasm.h"
}
#include "air2ir3.h"
#include "air2ir3_api.h"
#ifndef AIR2IR3_COMPILER_ID
#define AIR2IR3_COMPILER_ID "air2ir3-unversioned-build"
#endif

using namespace llvm;

// The rest of this translation unit, in order. The parts in air2ir3/ are not compiled on their own.
#include "air2ir3/abi_metadata.cpp"
#include "air2ir3/fc_ctor_eval.cpp"
#include "air2ir3/unset_body.cpp"
#include "air2ir3/specialize.cpp"
#include "air2ir3/translator.cpp"
#include "air2ir3/translator_rt.cpp"
#include "air2ir3/translator_args.cpp"
#include "air2ir3/translator_calls.cpp"
#include "air2ir3/translator_insts.cpp"
#include "air2ir3/frontend.cpp"
#include "air2ir3/library.cpp"
#include "air2ir3/cli.cpp"
