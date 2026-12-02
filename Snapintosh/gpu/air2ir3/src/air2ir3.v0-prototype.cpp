/* SPDX-License-Identifier: MIT */
// air2ir3 — prototype offline compiler: Metal AIR (LLVM bitcode from a .metallib)
//           -> NIR (Mesa) -> ir3 (Adreno A8xx / X2-90 ISA).
//
// Scope: proof of the AIR->NIR->ir3 path for WindowServer/SkyLight-class shaders
// (vertex + fragment, constant buffers, sampled textures, constexpr samplers,
// function constants, framebuffer fetch, CFG via unstructured NIR + goto lowering).
// Not a product: unsupported constructs abort with a clear message.
//
// Usage: air2ir3 [--chip 0x44070041] [--fc idx=val ...] [--vs-slots name,name] file.bc
#include "llvm/ADT/PostOrderIterator.h"
#include "llvm/ADT/StringRef.h"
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
#include "llvm/Support/raw_ostream.h"
#include "llvm/Transforms/Utils/Cloning.h"

#include <cstdio>
#include <cstdlib>
#include <cstring>
#include <map>
#include <set>
#include <string>
#include <unordered_map>
#include <vector>

#include "nir.h"
#include "nir_builder.h"
#include "nir_builtin_builder.h"
#include "glsl_types.h"
#include "freedreno_dev_info.h"
#include "ir3_compiler.h"
#include "ir3_nir.h"
#include "ir3_shader.h"

using namespace llvm;

// The rest of this translation unit, in order. The parts in air2ir3.v0-prototype/ are not compiled on their own.
#include "air2ir3.v0-prototype/metadata.cpp"
#include "air2ir3.v0-prototype/specialize.cpp"
#include "air2ir3.v0-prototype/translator.cpp"
#include "air2ir3.v0-prototype/translator_calls.cpp"
#include "air2ir3.v0-prototype/cli.cpp"
