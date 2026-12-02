// SPDX-License-Identifier: MIT
// The library behind air2ir3_api.h: cache key, ir3 compile and sidecar JSON, the extern "C" API.
// Part of src/air2ir3.cpp's translation unit, #included from it in order; not compiled on its own.

// ============================================================== library (air2ir3_api.h) ==
struct air2ir3_compiler {
  uint64_t chip = 0;
  fd_dev_id id = {};
  ir3_compiler *c = nullptr;
};

static std::string hexs(const uint8_t *d, size_t n) {
  static const char *h = "0123456789abcdef"; std::string o;
  for (size_t i = 0; i < n; i++) { o += h[d[i] >> 4]; o += h[d[i] & 15]; }
  return o;
}
static std::array<uint8_t, 32> sha256(const void *d, size_t n) {
  SHA256 h; h.update(ArrayRef<uint8_t>((const uint8_t *)d, n)); return h.final();
}
static char *dupstr(const std::string &s) { char *p = (char *)malloc(s.size() + 1); memcpy(p, s.c_str(), s.size() + 1); return p; }

// MTLDataType numbers (Metal/MTLArgument.h); same table as tools/cachekey.py
static int mtlDataType(const std::string &t) {
  static const std::map<std::string, int> m = {
    {"float", 3}, {"float2", 4}, {"float3", 5}, {"float4", 6}, {"half", 16}, {"half2", 17}, {"half3", 18}, {"half4", 19},
    {"int", 29}, {"int2", 30}, {"int3", 31}, {"int4", 32}, {"uint", 33}, {"uint2", 34}, {"uint3", 35}, {"uint4", 36},
    {"short", 37}, {"short2", 38}, {"short3", 39}, {"short4", 40}, {"ushort", 41}, {"ushort2", 42}, {"ushort3", 43}, {"ushort4", 44},
    {"char", 45}, {"char2", 46}, {"char3", 47}, {"char4", 48}, {"uchar", 49}, {"uchar2", 50}, {"uchar3", 51}, {"uchar4", 52},
    {"bool", 53}, {"bool2", 54}, {"bool3", 55}, {"bool4", 56}, {"long", 81}, {"ulong", 85}};
  auto it = m.find(t);
  if (it == m.end()) die("function-constant type " + t + " has no MTLDataType in the key table");
  return it->second;
}
// Key bytes of a function-constant value (CACHE-FORMAT.md 2): each component in its declared type,
// little-endian, from the canonical value (fcCanon): integers of their width, bool one byte 0/1,
// float / half their IEEE bit pattern (NaN, inf and -0 included).
static void fcBytes(const std::string &t, const std::vector<double> &vals0, std::string &out) {
  unsigned n = 1; std::string base = fcScalarBase(t, n);
  std::vector<double> vals = fcCanon(t, vals0);
  for (unsigned i = 0; i < n; i++) {
    double v = vals[i];
    auto put = [&](const void *p, size_t k) { out.append((const char *)p, k); };
    uint64_t u = base == "float" || base == "half" ? 0 : fcIntBits(v);
    if (base == "bool" || base == "uchar" || base == "char") { uint8_t x = (uint8_t)u; put(&x, 1); }
    else if (base == "ushort" || base == "short") { uint16_t x = (uint16_t)u; put(&x, 2); }
    else if (base == "uint" || base == "int") { uint32_t x = (uint32_t)u; put(&x, 4); }
    else if (base == "ulong" || base == "long") { put(&u, 8); }
    else if (base == "float") { float x = (float)v; put(&x, 4); }
    else if (base == "half") { _Float16 x = (_Float16)v; put(&x, 2); }
  }
}
// The sidecar's value of a function constant (reflection.function_constants[].value, cache format 5):
// valid JSON that holds the value exactly in its declared type.  Integers and bool are JSON integers
// (64-bit exact); float / half are the shortest decimal that reads back to the same float / half,
// always with a '.' or an exponent ("-0.0" for negative zero), and the strings "nan", "-nan", "inf",
// "-inf" where JSON has no number.  float / half constants also carry "bits": the IEEE bit pattern of
// each component ("0x7fc00000"), from which a reader rebuilds the key bytes (tools/cachekey.py).
static std::string fcValueJson(const AirFc &f) {
  unsigned n = 1; std::string base = fcScalarBase(f.type, n);
  bool fp = base == "float" || base == "half";
  std::string v = "[", bits = "[";
  for (double x : f.value) {
    if (v.size() > 1) { v += ","; bits += ","; }
    char b[64];
    if (!fp) {
      if (base == "ulong" || base == "uint" || base == "ushort" || base == "uchar" || base == "bool") snprintf(b, sizeof b, "%llu", (unsigned long long)fcIntBits(x));
      else snprintf(b, sizeof b, "%lld", (long long)(int64_t)fcIntBits(x));
      v += b; continue;
    }
    if (std::isnan(x)) v += std::signbit(x) ? "\"-nan\"" : "\"nan\"";
    else if (std::isinf(x)) v += x < 0 ? "\"-inf\"" : "\"inf\"";
    else if (x == 0) v += std::signbit(x) ? "-0.0" : "0.0";
    else {
      // the shortest decimal that reads back as the same float (a half's value is a float value, so a
      // half prints as the float it is: 65504.0, 0.099975586 for half(0.1))
      for (int prec = 1; prec <= 17; prec++) {
        snprintf(b, sizeof b, "%.*g", prec, x);
        if ((float)strtod(b, nullptr) == (float)x) break;
      }
      std::string s = b;
      if (s.find_first_of(".en") == std::string::npos) s += ".0";
      v += s;
    }
    if (base == "float") { float y = (float)x; uint32_t u; memcpy(&u, &y, 4); snprintf(b, sizeof b, "\"0x%08x\"", u); }
    else { _Float16 y = (_Float16)x; uint16_t u; memcpy(&u, &y, 2); snprintf(b, sizeof b, "\"0x%04x\"", u); }
    bits += b;
  }
  return "\"value\":" + v + "]" + (fp ? ",\"bits\":" + bits + "]" : std::string());
}
static void u32le(std::string &m, uint32_t v) { m.append((const char *)&v, 4); }
static void u16le(std::string &m, uint16_t v) { m.append((const char *)&v, 2); }

struct KeyInputs {
  std::array<uint8_t, 32> air_hash;
  unsigned stage = 0;                 // 1 vertex, 2 fragment, 3 kernel
  std::string entry;
  std::vector<AirFc> fcs;
  uint8_t rtClass[8] = {0};
  AirBlend blend[8];
  uint8_t texClass[16] = {0};         // masked to the declared texture(n) arguments
  bool safeConstlen = false;
};
// CACHE-FORMAT.md section 2 (key format 3); tools/cachekey.py is the reference implementation.
// Format 3 vs 2: + u8 safe_constlen (ir3 key bit, BINDING-ABI.md 5.2); texture classes masked to the
// declared texture(n) arguments; the raster sample count is no longer key material (no stage of the
// compile reads it: ir3's key.msaa exists only below a6xx, and the front end ignores it).
static std::string keyMaterial(uint64_t chip, const KeyInputs &k) {
  std::string m("AIR2IR3-CACHE-KEY\0", 18);
  u32le(m, CACHE_FORMAT_VERSION); u32le(m, ABI_VERSION); u32le(m, (uint32_t)chip);
  m.append((const char *)k.air_hash.data(), 32);
  u32le(m, k.stage);
  u32le(m, (uint32_t)k.entry.size()); m += k.entry;
  std::vector<AirFc> f = k.fcs;
  std::sort(f.begin(), f.end(), [](const AirFc &a, const AirFc &b) { return a.index < b.index; });
  u32le(m, (uint32_t)f.size());
  for (auto &x : f) {
    std::string vb; if (x.defined) fcBytes(x.type, x.value, vb);
    u16le(m, (uint16_t)x.index); u16le(m, (uint16_t)mtlDataType(x.type));
    m += (char)(x.defined ? 1 : 0); m += (char)0; u16le(m, (uint16_t)vb.size()); m += vb;
  }
  bool frag = k.stage == 2;
  u32le(m, 8);
  for (int i = 0; i < 8; i++) m += (char)(frag ? k.rtClass[i] : 0);
  for (int i = 0; i < 8; i++) {
    if (!frag || !k.rtClass[i]) continue;
    const AirBlend &b = k.blend[i];
    uint8_t r[7] = {(uint8_t)(b.enabled ? 1 : 0), 0, 0, 0, 0, 0, 0};
    if (b.enabled) { r[1] = b.rgbOp; r[2] = b.alphaOp; r[3] = b.srcRGB; r[4] = b.dstRGB; r[5] = b.srcA; r[6] = b.dstA; }
    m.append((const char *)r, 7);
  }
  u32le(m, 16);
  for (int i = 0; i < 16; i++) m += (char)k.texClass[i];
  m += (char)(k.safeConstlen ? 1 : 0);
  return m;
}
static std::string keyInputsJson(const KeyInputs &k) {
  bool frag = k.stage == 2;
  std::string ki = "{\"air_hash\":\"" + hexs(k.air_hash.data(), 32) + "\",\"stage\":\"" + (k.stage == 1 ? "vertex" : k.stage == 2 ? "fragment" : "kernel") +
                   "\",\"entry\":\"" + jesc(k.entry) + "\",\"rt_classes\":[";
  for (int i = 0; i < 8; i++) ki += std::string(i ? "," : "") + std::to_string(frag ? k.rtClass[i] : 0);
  ki += "],\"blend\":{";
  bool first = true;
  for (int i = 0; i < 8; i++) {
    if (!frag || !k.rtClass[i]) continue;
    const AirBlend &b = k.blend[i];
    char bb[200];
    snprintf(bb, sizeof bb, "%s\"%d\":{\"enabled\":%s,\"rgb_op\":%u,\"alpha_op\":%u,\"src_rgb\":%u,\"dst_rgb\":%u,\"src_alpha\":%u,\"dst_alpha\":%u}",
             first ? "" : ",", i, b.enabled ? "true" : "false", b.enabled ? b.rgbOp : 0, b.enabled ? b.alphaOp : 0, b.enabled ? b.srcRGB : 0,
             b.enabled ? b.dstRGB : 0, b.enabled ? b.srcA : 0, b.enabled ? b.dstA : 0);
    ki += bb; first = false;
  }
  ki += "},\"texture_classes\":[";
  for (int i = 0; i < 16; i++) ki += std::string(i ? "," : "") + std::to_string(k.texClass[i]);
  ki += std::string("],\"safe_constlen\":") + (k.safeConstlen ? "true" : "false") + "}";
  return ki;
}
static KeyInputs keyInputsOf(const void *air, size_t airSize, const AirOptions &o, const std::string &entry, mesa_shader_stage stage,
                             const std::vector<AirFc> &fcs, uint16_t declaredTex) {
  KeyInputs k;
  k.air_hash = sha256(air, airSize);
  k.stage = stage == MESA_SHADER_VERTEX ? 1 : stage == MESA_SHADER_FRAGMENT ? 2 : 3;
  k.entry = entry; k.fcs = fcs;
  for (int i = 0; i < 8; i++) { k.rtClass[i] = o.rtClass[i]; k.blend[i] = o.blend[i]; }
  for (int i = 0; i < 16; i++) k.texClass[i] = (declaredTex >> i) & 1 ? o.texClass[i] : 0;
  k.safeConstlen = o.safeConstlen;
  return k;
}
// The key without compiling: parse the module's metadata only (entry, function-constant
// declarations, texture arguments).  air2ir3_cache_key(); the same KeyInputs compile_internal builds.
static std::string keyOnly(uint64_t chip, const void *air, size_t airSize, const AirOptions &o) {
  LLVMContext Ctx;
  MemoryBufferRef mref(StringRef((const char *)air, airSize), "air");
  auto modOr = parseBitcodeFile(mref, Ctx);
  if (!modOr) die("bitcode parse failed: " + toString(modOr.takeError()));
  std::unique_ptr<Module> M = std::move(*modOr);
  AirEntry E = findEntry(M.get(), o);
  std::vector<ArgInfo> inArgs;
  for (unsigned i = 0; E.ins && i < E.ins->getNumOperands(); i++) inArgs.push_back(parseArg(cast<MDNode>(E.ins->getOperand(i)), false));
  std::map<int, std::vector<double>> fc;
  std::vector<AirFc> fcs = resolveFcs(parseFcDecls(*M), o, E.F->getName().str(), fc);
  KeyInputs k = keyInputsOf(air, airSize, o, E.F->getName().str(), E.stage, fcs, declaredTextures(inArgs));
  std::string km = keyMaterial(chip, k);
  auto kd = sha256(km.data(), km.size());
  return hexs(kd.data(), 32);
}

// The function constants a function declares, without compiling (CLI --list-fcs).  ABI v4 refuses
// a variant whose unset constants decide something, so tools can no longer learn the declarations
// from a compile with nothing set.
static std::string fcListJson(const void *air, size_t airSize, const AirOptions &o) {
  LLVMContext Ctx;
  MemoryBufferRef mref(StringRef((const char *)air, airSize), "air");
  auto modOr = parseBitcodeFile(mref, Ctx);
  if (!modOr) die("bitcode parse failed: " + toString(modOr.takeError()));
  std::unique_ptr<Module> M = std::move(*modOr);
  AirEntry E = findEntry(M.get(), o);
  std::string j = "{\"function\":\"" + jesc(E.F->getName().str()) + "\",\"function_constants\":[";
  bool first = true;
  for (auto &d : parseFcDecls(*M)) {
    j += std::string(first ? "" : ",") + "{\"index\":" + std::to_string(d.index) + ",\"name\":\"" + jesc(d.name) + "\",\"type\":\"" + jesc(d.type) + "\"}";
    first = false;
  }
  return j + "]}";
}

struct CompileOut {
  std::string blob, sidecar, key, stats_line, disasm, report, nir_before, nir_after, function;
  std::string machine_code, program_json;
  mesa_shader_stage stage = MESA_SHADER_NONE;
};

static std::string driverUboJson(const ir3_shader_variant *v, mesa_shader_stage stage, std::string &constDp, int maxUbo) {
  const struct ir3_const_state *cs = ir3_const_state(v);
  auto chk = [&](int idx, const char *what) {
    if (idx > maxUbo) die(std::string(what) + " landed at UBO " + std::to_string(idx) + ", beyond the ABI v6 limit " + std::to_string(maxUbo) + " (a8xx honours UBO 0..15)");
  };
  if (cs->primitive_map_ubo.idx >= 0 || cs->primitive_param_ubo.idx >= 0)
    die("ir3 allocated a primitive map/param driver UBO (geometry/tessellation): not in ABI v5");
  if (cs->driver_params_ubo.idx >= 0 && stage != MESA_SHADER_FRAGMENT && stage != MESA_SHADER_VERTEX && stage != MESA_SHADER_COMPUTE)
    die("ir3 allocated a driver-params UBO for a stage without a driver-param layout in ABI v5");
  std::string j = "[";
  if (cs->consts_ubo.idx >= 0) {
    chk(cs->consts_ubo.idx, "the constant-data UBO");
    j += "{\"kind\":\"constant_data\",\"ubo\":" + std::to_string(cs->consts_ubo.idx) + ",\"size_vec4\":" + std::to_string((v->constant_data_size + 15) / 16) +
         ",\"address\":\"code_iova + constant_data_offset\",\"constant_data_offset\":" + std::to_string(v->info.constant_data_offset) + "}";
  }
  if (cs->driver_params_ubo.idx >= 0) {
    // a8xx loads driver params through the preamble from this UBO (load_shader_consts_via_preamble);
    // the command stream fills Mesa's struct for the stage, as Turnip tu_emit_compute_driver_params /
    // freedreno fd6 emit_driver_params do (BINDING-ABI.md 3.9).
    chk(cs->driver_params_ubo.idx, "the driver-params UBO");
    const char *st = stage == MESA_SHADER_VERTEX ? "ir3_driver_params_vs" : stage == MESA_SHADER_COMPUTE ? "ir3_driver_params_cs" : "ir3_driver_params_fs";
    if (j.size() > 1) j += ",";
    j += std::string("{\"kind\":\"driver_params\",\"struct\":\"") + st + "\",\"ubo\":" + std::to_string(cs->driver_params_ubo.idx) +
         ",\"size_dwords\":" + std::to_string(cs->driver_params_ubo.size) + ",\"subgroup_size\":" + std::to_string(v->info.subgroup_size) + "}";
  }
  j += "]";
  const auto &dp = cs->allocs.consts[IR3_CONST_ALLOC_DRIVER_PARAMS];
  constDp = "null";
  if (cs->num_driver_params > 0 || dp.size_vec4 > 0) {
    const char *st = stage == MESA_SHADER_VERTEX ? "ir3_driver_params_vs" : stage == MESA_SHADER_COMPUTE ? "ir3_driver_params_cs"
                   : stage == MESA_SHADER_FRAGMENT ? "ir3_driver_params_fs" : nullptr;
    if (!st) die("driver params for this stage are not in ABI v5");
    constDp = std::string("{\"struct\":\"") + st + "\",\"offset_vec4\":" + std::to_string(dp.offset_vec4) + ",\"size_vec4\":" + std::to_string(dp.size_vec4) +
              ",\"num_driver_params\":" + std::to_string(cs->num_driver_params) + "}";
  }
  return j;
}

// Item 9 (A16 Stage 3 run 3): the facts ir3 derives from shader_info must be gathered before ir3
// sees the shader, as Turnip (tu_shader.cc: nir_shader_gather_info after tu_lower_io, then
// ir3_finalize_nir) and gallium freedreno (the GL linker) do.  Without it SkyLight
// SimpleTextureFragment reported num_samp 0 (SP_PS_CONFIG NTEX/NSAMP) and need_pixlod 0
// (RB_PS_CNTL PIXLODENABLE) although it samples T#0 with S#0 and implicit derivatives.
static void gatherInfo(nir_shader *nir) {
  // The front end declares no sampler/image variables (Metal resources are bound by index), so the
  // counts gather_info would rebuild from variables (0) are the front end's.
  unsigned nt = nir->info.num_textures, ni = nir->info.num_images;
  nir_shader_gather_info(nir, nir_shader_get_entrypoint(nir));
  nir->info.num_textures = nt; nir->info.num_images = ni;
  // textures_used: ir3 sets num_samp = BITSET_LAST_BIT(textures_used) (ir3_compiler_nir.c), which
  // the command stream programs as NTEX and NSAMP.  A Metal T# and S# are independent indices, so
  // both count (Turnip sets the bits per descriptor in tu_lower_io; gallium's GL samplers are combined).
  BITSET_ZERO(nir->info.textures_used); BITSET_ZERO(nir->info.textures_used_by_txf); BITSET_ZERO(nir->info.samplers_used);
  nir_foreach_function_impl(impl, nir) nir_foreach_block(blk, impl) nir_foreach_instr(ins, blk) {
    if (ins->type != nir_instr_type_tex) continue;
    nir_tex_instr *t = nir_instr_as_tex(ins);
    if (nir_tex_instr_src_index(t, nir_tex_src_texture_handle) < 0 && nir_tex_instr_src_index(t, nir_tex_src_texture_offset) < 0) {
      BITSET_SET(nir->info.textures_used, t->texture_index);
      if (t->op == nir_texop_txf || t->op == nir_texop_txf_ms) BITSET_SET(nir->info.textures_used_by_txf, t->texture_index);
    }
    if (nir_tex_instr_need_sampler(t) && nir_tex_instr_src_index(t, nir_tex_src_sampler_handle) < 0 &&
        nir_tex_instr_src_index(t, nir_tex_src_sampler_offset) < 0) {
      BITSET_SET(nir->info.textures_used, t->sampler_index);
      BITSET_SET(nir->info.samplers_used, t->sampler_index);
    }
  }
}

// ABI v4 descriptor counts (BINDING-ABI.md 3.4, verify3 item 3).  ir3's num_samp is one number for
// both NTEX and NSAMP (BITSET_LAST_BIT(textures_used), where gatherInfo sets every T# and S#), and it
// adds one per framebuffer read even though that read uses the bindless descriptor of 3.6.  The
// command stream programs NTEX and NSAMP separately from these counts instead: 1 + the highest
// non-bindless T# (texture_index) and 1 + the highest S# (sampler_index) a texture instruction
// names, taken from the NIR ir3 compiles (before ir3 adds its own framebuffer-read instructions).
// ABI v5 (verify4 item 4): EVERY texture instruction counts for NSAMP, including the ones that do
// not sample (isam for read(), getsize, getinfo): ir3 encodes an s# in each of them (the
// sampler_index, get_tex_samp_tex_src), and Turnip / freedreno program NSAMP = num_samp >= 1 + that
// s#.  ABI v4 skipped them (nir_tex_instr_need_sampler), so a read()-only function reported NSAMP 0
// while its isam named s#0.  The S# slots below NSAMP that no API or constexpr sampler fills hold
// the driver's default sampler descriptor (BINDING-ABI.md 3.4).
struct DescCounts { int ntex = 0, nsamp = 0; };
static DescCounts descriptorCounts(nir_shader *nir) {
  DescCounts d;
  nir_foreach_function_impl(impl, nir) nir_foreach_block(blk, impl) nir_foreach_instr(ins, blk) {
    if (ins->type == nir_instr_type_tex) {
      nir_tex_instr *t = nir_instr_as_tex(ins);
      if (nir_tex_instr_src_index(t, nir_tex_src_texture_handle) >= 0 || nir_tex_instr_src_index(t, nir_tex_src_texture_offset) >= 0)
        die("internal: bindless or indirect texture instruction in the front end's NIR (not in ABI v5)");
      d.ntex = std::max(d.ntex, (int)t->texture_index + 1);
      d.nsamp = std::max(d.nsamp, (int)t->sampler_index + 1);             // every cat5 carries an s# (ABI v5)
    }
    if (ins->type == nir_instr_type_intrinsic) {
      nir_intrinsic_instr *ii = nir_instr_as_intrinsic(ins);
      // image loads through the texture path would take T#/S# slots after the textures (ir3_image_to_tex)
      if (ii->intrinsic == nir_intrinsic_image_load || ii->intrinsic == nir_intrinsic_image_sparse_load)
        die("image load (texture read through an image): not in ABI v5");
    }
  }
  return d;
}
// ABI v4 per-sample shading (BINDING-ABI.md 4.6, verify3 item 4).  The code does not depend on the
// raster sample count, but on a multisampled pipeline the fragment shader must run per sample when
// it reads the sample id or a sample-interpolated varying, or reads a colour attachment (framebuffer
// fetch, which includes the XR blending of 4.5: ir3 reads the attachment at load_sample_id).  Metal
// runs such functions per sample (tests/fixtures/msaa_probe.swift on the M3 Max: [[color(0)]] input
// -> per sample, a plain function -> per pixel).  ir3's own sample_shading flag comes from
// shader_info.fs.uses_sample_shading, which only API front ends set, so it misses all of these.
struct SampleShading { bool perSample = false; std::vector<std::string> reasons; };
static SampleShading sampleShading(nir_shader *nir, const AirFrontendResult &R) {
  SampleShading ss;
  if (nir->info.stage != MESA_SHADER_FRAGMENT) return ss;
  auto add = [&](const char *r) { ss.reasons.push_back(r); ss.perSample = true; };
  if (BITSET_TEST(nir->info.system_values_read, SYSTEM_VALUE_SAMPLE_ID)) add("sample_id");
  if (BITSET_TEST(nir->info.system_values_read, SYSTEM_VALUE_SAMPLE_POS) || BITSET_TEST(nir->info.system_values_read, SYSTEM_VALUE_SAMPLE_POS_OR_CENTER))
    add("sample_position");
  bool sampleVarying = nir->info.fs.uses_sample_qualifier;
  for (auto &v : R.varyings) if (v.sampling == "sample") sampleVarying = true;
  if (sampleVarying) add("sample_interpolation");
  bool xrShader = false;
  for (auto &l : R.rt_lowering) if (l.blend_in_shader) xrShader = true;
  bool appFetch = false;
  for (auto &b : R.bindings) if (b.kind == "fb_fetch" && b.arg_name != "(xr blend: destination)") appFetch = true;
  if (appFetch) add("framebuffer_fetch");
  if (xrShader) add("xr_shader_blend");
  if (!ss.perSample && (nir->info.fs.uses_fbfetch_output || R.uses_fb_fetch)) add("framebuffer_fetch");
  return ss;
}

// ABI v3 private memory (BINDING-ABI.md 3.10).  The command stream sizes one device-wide per-fiber
// pvtmem BO the way Turnip's tu_setup_pvtmem does: per_fiber = next_pow2(align(pvtmem_size, 512)),
// per_sp = align(per_fiber * fibers_per_sp, 4 KiB), total = num_sp_cores * per_sp.  X2-90:
// fibers_per_sp 4096, num_sp_cores 8.  A variant whose total exceeds the budget is refused.
// Budget 512 MiB = 16 KiB per fiber: every WindowServer variant fits (the worst, a Shadow*Blur
// with radius >= 612 and an inner rim, spills 11,264 bytes per fiber -> 16 KiB -> 512 MiB); the
// BO is allocated lazily and grown in powers of two, so it costs memory only once such a pipeline
// exists.  Measured distribution: COVERAGE.md 3.4.
static const uint64_t ABI_PVTMEM_BUDGET = 512ull << 20;

#include "ir3_program_export.h"

// The whole compile: AIR -> NIR -> ir3 variant, blob, sidecar and key.  Throws AirError.
static CompileOut compile_internal(air2ir3_compiler *C, const void *air, size_t airSize, const AirOptions &o,
                                   bool wantText, bool emitNir, bool dumpNir, bool wantProgram = false) {
  CompileOut out;
  AirFrontendResult R = air_frontend_mem(air, airSize, o, ir3_get_compiler_options(C->c));
  nir_shader *nir = R.nir;
  mesa_shader_stage stage = R.stage;
  out.function = R.function; out.stage = stage; out.report = R.report;
  if (emitNir) { char *t = nullptr; size_t n = 0; FILE *f = open_memstream(&t, &n); nir_print_shader(nir, f); fclose(f); out.nir_before = t; free(t); }
  nir_assign_io_var_locations(nir, nir_var_shader_in);
  nir_assign_io_var_locations(nir, nir_var_shader_out);
  if (stage == MESA_SHADER_COMPUTE) {
    nir_lower_compute_system_values_options csv = {};
    csv.has_base_workgroup_id = false;
    NIR_PASS(_, nir, nir_lower_compute_system_values, &csv);
  }
  ir3_nir_lower_io_vars_to_temporaries(nir);
  ir3_nir_lower_io(nir);
  gatherInfo(nir);
  DescCounts dc = descriptorCounts(nir);
  SampleShading ss = sampleShading(nir, R);
  unsigned driverUboBase = nir->info.num_ubos;
  ir3_shader_nir_options nopts = {};
  ir3_finalize_nir(C->c, &nopts, nir);
  if (dumpNir) { char *t = nullptr; size_t n = 0; FILE *f = open_memstream(&t, &n); nir_print_shader(nir, f); fclose(f); out.nir_after = t; free(t); }

  ir3_shader_options sopts = {};
  sopts.api_wavesize = IR3_SINGLE_OR_DOUBLE; sopts.real_wavesize = IR3_SINGLE_OR_DOUBLE;
  ir3_shader *shader = ir3_shader_from_nir(C->c, nir, &sopts);
  struct Guard { ir3_shader *s; ~Guard() { ir3_shader_destroy(s); } } guard{shader};
  ir3_shader_key key = {};
  key.safe_constlen = o.safeConstlen;
  // Disassembly (and the NIR text kept for it) only when a caller prints it: the C API never returns it, and
  // writing it was about a tenth of a large fragment compile (docs/SHADER-COMPILE-PATH-20260928.md section 7).
  ir3_shader_variant *v = ir3_shader_create_variant(shader, &key, wantText);
  if (!v || !v->bin) die("ir3 compile failed");
  const struct ir3_const_state *cs = ir3_const_state(v);
  // ir3's num_samp = max(T#, S#) + 1, plus one per framebuffer-read instruction (bindless, 3.6):
  // anything else would mean a T#/S# the counts above do not cover.
  if (v->num_samp < std::max(dc.ntex, dc.nsamp) || (!v->fb_read && v->num_samp != std::max(dc.ntex, dc.nsamp)))
    die("internal: ir3 num_samp " + std::to_string(v->num_samp) + " not explained by NTEX " + std::to_string(dc.ntex) + " / NSAMP " + std::to_string(dc.nsamp));
  int maxUbo = o.testMaxUboIndex >= 0 ? o.testMaxUboIndex : uboSlots(o) - 1;
  std::string constDp, dubos = driverUboJson(v, stage, constDp, maxUbo);
  // Highest UBO descriptor index the variant needs: the app's constant buffers (read by the
  // preamble even when pushed to consts), the driver table and ir3's driver UBOs.  (ir3's
  // const_state->num_ubos only counts UBOs still read by the main shader after the push.)
  int maxUboIdx = std::max(cs->consts_ubo.idx, cs->driver_params_ubo.idx);
  bool usesDriverTable = false;
  for (auto &bd : R.bindings) {
    if ((bd.kind == "device_buffer" || bd.kind == "threadgroup_buffer") && bd.used) usesDriverTable = true;
    if (bd.kind == "ubo" && bd.used) maxUboIdx = std::max(maxUboIdx, bd.slot);
    if ((bd.kind == "device_buffer" || bd.kind == "threadgroup_buffer") && bd.used) maxUboIdx = std::max(maxUboIdx, R.driver_table_ubo);
  }
  // Const budget (BINDING-ABI.md 5.2): Turnip builds a safe_constlen variant of every stage whose
  // constlen exceeds max_const_safe and swaps it in when ir3_trim_constlen says the pipeline's
  // stages do not fit max_const_pipeline together.
  bool exceedsSafe = ir3_exceeds_safe_constlen(v);
  if (o.safeConstlen && v->constlen > C->c->max_const_safe)
    die("safe_constlen variant still has constlen " + std::to_string(v->constlen) + " > max_const_safe " + std::to_string(C->c->max_const_safe));
  // Private memory (BINDING-ABI.md 3.10), including the binning variant as Turnip does.
  unsigned pvt = v->pvtmem_size; bool perWave = v->pvtmem_per_wave;
  if (v->binning) { pvt = std::max(pvt, v->binning->pvtmem_size); if (v->binning->pvtmem_size && !v->binning->pvtmem_per_wave) perWave = false; }
  if (!pvt) perWave = false;
  uint64_t perFiber = 0, perSp = 0, pvtTotal = 0;
  const struct fd_dev_info *di = C->c->info;
  if (pvt) {
    perFiber = 512; while (perFiber < pvt) perFiber <<= 1;              // util_next_power_of_two(align(pvt, 512))
    perSp = ((uint64_t)perFiber * di->fibers_per_sp + 4095) & ~4095ull;
    pvtTotal = (uint64_t)di->num_sp_cores * perSp;
  }
  uint64_t budget = o.testPvtmemBudgetMiB >= 0 ? (uint64_t)o.testPvtmemBudgetMiB << 20 : ABI_PVTMEM_BUDGET;
  if (pvtTotal > budget)
    die("private memory " + std::to_string(pvt) + " bytes per fiber needs a " + std::to_string(pvtTotal >> 20) + " MiB pvtmem BO, over the ABI v5 budget of " +
        std::to_string(budget >> 20) + " MiB (BINDING-ABI.md 3.10)");
  char stats[2000];
  snprintf(stats, sizeof stats,
           "{\"instrs\":%u,\"dwords\":%u,\"full_regs\":%d,\"half_regs\":%d,\"constlen\":%u,\"branchstack\":%u,"
           "\"nops\":%u,\"mov\":%u,\"cov\":%u,\"sstall\":%u,\"systall\":%u,\"ss\":%u,\"sy\":%u,\"loops\":%u,"
           "\"max_waves\":%d,\"double_threadsize\":%s,\"preamble_instrs\":%u,\"early_preamble\":%s,"
           "\"ubos_in_main\":%u,\"num_app_ubos\":%u,\"max_ubo_index\":%d,\"ubo_slots\":%d,\"driver_table_ubo\":%d,\"driver_ubo_base\":%u,\"consts_ubo\":%d,\"driver_params_ubo\":%d,\"num_driver_params\":%u,\"constant_data_offset\":%u,"
           "\"constant_data_size\":%u,\"shared_size\":%u,\"binning_variant\":%s,\"fb_read\":%s,\"bindless_tex\":%s,\"dual_src_blend\":%s,"
           "\"num_samp\":%d,\"ntex\":%d,\"nsamp\":%d,\"need_pixlod\":%s,\"need_full_quad\":%s,\"has_kill\":%s,\"pvtmem_size\":%u,\"pvtmem_per_wave\":%s,"
           "\"per_sample_shading_if_msaa\":%s}",
           v->info.instrs_count, v->info.size / 4, v->info.max_reg + 1, v->info.max_half_reg + 1, v->constlen, v->branchstack,
           v->info.nops_count, v->info.mov_count, v->info.cov_count, v->info.sstall, v->info.systall, v->info.ss, v->info.sy, v->info.loops,
           v->info.max_waves, v->info.double_threadsize ? "true" : "false", v->info.preamble_instrs_count, v->info.early_preamble ? "true" : "false",
           cs->num_ubos, cs->num_app_ubos, maxUboIdx, uboSlots(o), usesDriverTable ? R.driver_table_ubo : -1, driverUboBase, cs->consts_ubo.idx, cs->driver_params_ubo.idx, cs->num_driver_params, v->info.constant_data_offset,
           v->constant_data_size, v->shared_size, v->binning ? "true" : "false", v->fb_read ? "true" : "false", v->bindless_tex ? "true" : "false",
           v->dual_src_blend ? "true" : "false", v->num_samp, dc.ntex, dc.nsamp, v->need_pixlod ? "true" : "false", v->need_full_quad ? "true" : "false",
           v->has_kill ? "true" : "false", v->pvtmem_size, v->pvtmem_per_wave ? "true" : "false", ss.perSample ? "true" : "false");
  if (maxUboIdx > maxUbo) die("variant uses UBO index " + std::to_string(maxUboIdx) + ", beyond the ABI v6 limit " + std::to_string(maxUbo) + " (a8xx honours UBO 0..15)");
  char cb[400];
  snprintf(cb, sizeof cb, "{\"constlen\":%u,\"safe_constlen\":%s,\"exceeds_safe_constlen\":%s,\"max_const_safe\":%u,\"max_const_pipeline\":%u,\"max_const_stage\":%u}",
           v->constlen, o.safeConstlen ? "true" : "false", exceedsSafe ? "true" : "false", C->c->max_const_safe, C->c->max_const_pipeline,
           stage == MESA_SHADER_FRAGMENT ? C->c->max_const_frag : stage == MESA_SHADER_COMPUTE ? C->c->max_const_compute : C->c->max_const_geom);
  char pv[400];
  snprintf(pv, sizeof pv, "{\"pvtmem_size\":%u,\"pvtmem_per_wave\":%s,\"per_fiber_size\":%llu,\"per_sp_size\":%llu,\"total_size\":%llu,"
           "\"fibers_per_sp\":%u,\"num_sp_cores\":%u,\"budget\":%llu}",
           pvt, perWave ? "true" : "false", (unsigned long long)perFiber, (unsigned long long)perSp, (unsigned long long)pvtTotal,
           di->fibers_per_sp, di->num_sp_cores, (unsigned long long)ABI_PVTMEM_BUDGET);
  char line[300];
  snprintf(line, sizeof line, "   ir3: %u instructions, %u dwords, full regs %d, half regs %d, constlen %u, branchstack %u\n",
           v->info.instrs_count, v->info.size / 4, v->info.max_reg + 1, v->info.max_half_reg + 1, v->constlen, v->branchstack);
  out.stats_line = line;
  if (wantText) out.disasm = v->disasm_info.disasm ? v->disasm_info.disasm : "(no disasm)\n";

  struct blob blob; blob_init(&blob);
  ir3_store_variant(&blob, v);
  out.blob.assign((const char *)blob.data, blob.size); blob_finish(&blob);
  auto bh = sha256(out.blob.data(), out.blob.size());

  std::string inl = "[";
  for (unsigned i = 0; i < v->inputs_count; i++) {
    if (inl.size() > 1) inl += ",";
    inl += "{\"slot\":" + std::to_string(v->inputs[i].slot) + ",\"regid\":" + std::to_string(v->inputs[i].regid) +
           ",\"compmask\":" + std::to_string(v->inputs[i].compmask) + ",\"inloc\":" + std::to_string(v->inputs[i].inloc) + "}";
  }
  inl += "]";
  std::string outl = "[";
  for (unsigned i = 0; i < v->outputs_count; i++) {
    if (outl.size() > 1) outl += ",";
    outl += "{\"slot\":" + std::to_string(v->outputs[i].slot) + ",\"regid\":" + std::to_string(v->outputs[i].regid) +
            ",\"half\":" + (v->outputs[i].half ? "true" : "false") + "}";
  }
  outl += "]";

  KeyInputs k = keyInputsOf(air, airSize, o, R.function, stage, R.fcs, R.declared_textures);
  std::string km = keyMaterial(C->chip, k);
  auto kd = sha256(km.data(), km.size());
  out.key = hexs(kd.data(), 32);

  // Constant samplers (getConstantSamplersBitmasks): the bitmask and a set id over the samplers'
  // unique ids, CACHE-FORMAT.md 3.2.  In the library (verify2 item 4) so an online compile carries
  // the same sidecar as the cache entry.
  std::vector<const AirBinding *> csamp;
  for (auto &bd : R.bindings) if (bd.kind == "constexpr_sampler") {
    air_sampler as_repack; air_sampler_decode(bd.sampler_word, &as_repack);
    air_sampler_pack(C->c->gen, &as_repack, bd.a8xx_desc);
    csamp.push_back(&bd);
  }
  std::sort(csamp.begin(), csamp.end(), [](const AirBinding *x, const AirBinding *y) { return x->slot < y->slot; });
  std::string sidm, csl = "[";
  for (auto *bd : csamp) {
    for (int i = 7; i >= 0; i--) sidm += (char)((bd->unique_id >> (8 * i)) & 0xff);
    sidm += (char)bd->slot;
    char bb[400]; air_sampler as; air_sampler_decode(bd->sampler_word, &as); char dec[640]; air_sampler_json(&as, dec, sizeof dec);
    snprintf(bb, sizeof bb, "{\"slot\":%d,\"unique_id\":\"0x%016llx\",\"air_word\":\"0x%016llx\",\"a8xx_tex_samp\":[\"0x%08x\",\"0x%08x\",\"0x%08x\",\"0x%08x\"],\"state\":",
             bd->slot, (unsigned long long)bd->unique_id, (unsigned long long)bd->sampler_word, bd->a8xx_desc[0], bd->a8xx_desc[1], bd->a8xx_desc[2], bd->a8xx_desc[3]);
    if (csl.size() > 1) csl += ",";
    csl += std::string(bb) + dec + "}";
  }
  csl += "]";
  auto sh = sha256(sidm.data(), sidm.size());
  char msk[16]; snprintf(msk, sizeof msk, "0x%04x", R.constexpr_sampler_mask);
  std::string csj = std::string("{\"bitmask\":\"") + msk + "\",\"set_id\":\"0x" + hexs(sh.data(), 8) + "\",\"samplers\":" + csl + "}";

  char hdr[400];
  snprintf(hdr, sizeof hdr, "{\"format_version\":%d,\"abi_version\":%d,\"compiler_id\":\"%s\",\"chip_id\":\"0x%llx\",\"key\":\"%s\",\"variant_id\":\"0x%.16s\",",
           CACHE_FORMAT_VERSION, ABI_VERSION, AIR2IR3_COMPILER_ID, (unsigned long long)C->chip, out.key.c_str(), out.key.c_str());
  out.sidecar = std::string(hdr) + "\"key_inputs\":" + keyInputsJson(k) + ",\"reflection\":" + air_reflection_json(R) +
                ",\"constant_samplers\":" + csj +
                ",\"blob\":{\"sha256\":\"" + hexs(bh.data(), 32) + "\",\"size\":" + std::to_string(out.blob.size()) +
                ",\"format\":\"mesa ir3_store_variant (ir3_disk_cache.c)\",\"path\":\"blobs/" + hexs(bh.data(), 32) + ".ir3v\"}" +
                ",\"ir3\":{\"chip_id\":\"0x" + [&] { char b2[20]; snprintf(b2, sizeof b2, "%llx", (unsigned long long)C->chip); return std::string(b2); }() +
                "\",\"gen\":" + std::to_string(C->c->gen) + ",\"stats\":" + stats + ",\"const_budget\":" + cb + ",\"pvtmem\":" + pv +
                ",\"driver_ubos\":" + dubos + ",\"const_driver_params\":" + constDp +
                ",\"sample_shading\":{\"per_sample_if_msaa\":" + (ss.perSample ? "true" : "false") + ",\"reasons\":[" +
                [&] { std::string r; for (auto &x : ss.reasons) r += (r.empty() ? "\"" : ",\"") + x + "\""; return r; }() +
                "],\"ir3_sample_shading\":" + (v->sample_shading ? "true" : "false") + "}" +
                ",\"inputs\":" + inl + ",\"outputs\":" + outl + "}}\n";
  if (wantProgram) {
    if (!v->info.size || v->info.size > (16u << 20)) die("GPU program exceeds export size limit");
    out.machine_code.assign((const char *)v->bin, v->info.size);
    out.program_json = air2ir3_program_json(v, out.sidecar);
  }
  return out;
}

static AirOptions optionsFromInfo(const air2ir3_compile_info *info) {
  AirOptions o;
  if (info->entry) o.entry = info->entry;
  o.expectStage = info->stage == AIR2IR3_STAGE_VERTEX ? MESA_SHADER_VERTEX : info->stage == AIR2IR3_STAGE_FRAGMENT ? MESA_SHADER_FRAGMENT
                : info->stage == AIR2IR3_STAGE_KERNEL ? MESA_SHADER_COMPUTE : -1;
  for (uint32_t i = 0; i < info->num_constants; i++) {
    const air2ir3_constant &c = info->constants[i];
    std::vector<double> v(c.values, c.values + std::min<uint32_t>(c.num_values, 4));
    if (c.name) o.fcByName[c.name] = v; else o.fc[c.index] = v;
  }
  for (int i = 0; i < 8; i++) {
    o.rtClass[i] = (uint8_t)air2ir3_format_class(info->color_pixel_format[i]);
    const air2ir3_blend &b = info->blend[i];
    o.blend[i].enabled = b.enabled; o.blend[i].rgbOp = b.rgb_op; o.blend[i].alphaOp = b.alpha_op;
    o.blend[i].srcRGB = b.src_rgb; o.blend[i].dstRGB = b.dst_rgb; o.blend[i].srcA = b.src_alpha; o.blend[i].dstA = b.dst_alpha;
  }
  for (int i = 0; i < 16; i++) o.texClass[i] = info->texture_class[i];
  if (info->struct_size >= offsetof(air2ir3_compile_info, safe_constlen) + sizeof(info->safe_constlen)) o.safeConstlen = info->safe_constlen != 0;
  return o;
}
static bool infoOk(const air2ir3_compile_info *info) {
  return info && info->struct_size >= offsetof(air2ir3_compile_info, safe_constlen) && info->air;
}

extern "C" {
uint32_t air2ir3_api_version(void) { return AIR2IR3_API_VERSION; }
uint32_t air2ir3_abi_version(void) { return ABI_VERSION; }
uint32_t air2ir3_cache_format_version(void) { return CACHE_FORMAT_VERSION; }
const char *air2ir3_compiler_id(void) { return AIR2IR3_COMPILER_ID; }
uint32_t air2ir3_format_class(uint32_t f) {
  switch (f) {
  case 554: return AIR_FMT_XR10_BGR32;          // BGR10_XR
  case 552: return AIR_FMT_XR10_BGRA64;         // BGRA10_XR
  case 550: case 551: return AIR_FMT_XR10_RGB10A8_2P;
  case 508: case 510: return AIR_FMT_YCBCR10_PACKED;
  case 553: case 555: return AIR_FMT_XR10_SRGB;
  default: return AIR_FMT_NATIVE;
  }
}
#ifndef ADRENO_DEFAULT_CHIP_ID
#define ADRENO_DEFAULT_CHIP_ID 0x44070041ULL
#endif
air2ir3_compiler *air2ir3_compiler_create(uint64_t chip, char **error) {
  nirValidationPolicy();
  if (!chip) chip = ADRENO_DEFAULT_CHIP_ID;     // Default: X2-90 (0x44070041) or X1-85 (0x43050c01)
  auto *C = new air2ir3_compiler;
  C->chip = chip; C->id.chip_id = chip;
  const struct fd_dev_info *info = fd_dev_info_raw(&C->id);
  if (!info) { if (error) *error = dupstr("chip id not known to this Mesa"); delete C; return nullptr; }
  glsl_type_singleton_init_or_ref();
  ir3_compiler_options copts = {};
  // BINDING-ABI.md: FS bindless set 4 carries the framebuffer-fetch descriptors at
  // 32 + 32 - 1 - max_rts + rt (Mesa gallium ir3_screen_init / fd6_build_bindless_state).
  copts.bindless_fb_read_descriptor = ABI_FS_BINDLESS_SET;
  copts.bindless_fb_read_slot = ABI_FB_READ_SLOT;
  copts.lower_base_vertex = true;
  copts.push_ubo_with_preamble = true;
  copts.disable_cache = true;
  C->c = ir3_compiler_create(nullptr, &C->id, info, &copts);
  if (!C->c) { glsl_type_singleton_decref(); if (error) *error = dupstr("ir3_compiler_create failed"); delete C; return nullptr; }
  return C;
}
void air2ir3_compiler_destroy(air2ir3_compiler *C) {
  if (!C) return;
  ir3_compiler_destroy(C->c);
  glsl_type_singleton_decref();
  delete C;
}
static int compile_result(air2ir3_compiler *C, const air2ir3_compile_info *info,
                          air2ir3_result *res, air2ir3_program_result *program) {
  if (!res) return 1;
  memset(res, 0, sizeof *res);
  if (program) memset(program, 0, sizeof *program);
  auto t0 = std::chrono::steady_clock::now();
  if (!C || !infoOk(info)) { res->error = dupstr("UNSUPPORTED/ERROR: bad arguments"); return 1; }
  try {
    CompileOut o = compile_internal(C, info->air, info->air_size, optionsFromInfo(info), false, false, false, program != nullptr);
    res->blob = malloc(o.blob.size());
    if (!res->blob) throw std::bad_alloc();
    memcpy(res->blob, o.blob.data(), o.blob.size()); res->blob_size = o.blob.size();
    res->sidecar_json = dupstr(o.sidecar); res->sidecar_size = o.sidecar.size();
    if (!res->sidecar_json) throw std::bad_alloc();
    memcpy(res->key_hex, o.key.c_str(), 65);
    if (program) {
      program->code = malloc(o.machine_code.size());
      if (!program->code) throw std::bad_alloc();
      memcpy(program->code, o.machine_code.data(), o.machine_code.size());
      program->code_size = o.machine_code.size();
      program->program_json = dupstr(o.program_json);
      if (!program->program_json) throw std::bad_alloc();
      program->program_size = o.program_json.size();
    }
  } catch (const AirError &e) {
    res->error = dupstr(std::string("UNSUPPORTED/ERROR: ") + e.what());
  } catch (const std::exception &e) {
    res->error = dupstr(std::string("UNSUPPORTED/ERROR: internal: ") + e.what());
  }
  res->compile_ms = std::chrono::duration<double, std::milli>(std::chrono::steady_clock::now() - t0).count();
  return res->error ? 1 : 0;
}
int air2ir3_compile(air2ir3_compiler *C, const air2ir3_compile_info *info, air2ir3_result *res) {
  return compile_result(C, info, res, nullptr);
}
int air2ir3_compile_program(air2ir3_compiler *C, const air2ir3_compile_info *info,
                           air2ir3_result *res, air2ir3_program_result *program) {
  if (!program) {
    if (res) { memset(res, 0, sizeof *res); res->error = dupstr("UNSUPPORTED/ERROR: missing program output"); }
    return 1;
  }
  if (!res) { memset(program, 0, sizeof *program); return 1; }
  return compile_result(C, info, res, program);
}
int air2ir3_cache_key(air2ir3_compiler *C, const air2ir3_compile_info *info, char key_hex[65], char **error) {
  if (error) *error = nullptr;
  if (!C || !infoOk(info) || !key_hex) { if (error) *error = dupstr("bad arguments"); return 1; }
  try {
    std::string k = keyOnly(C->chip, info->air, info->air_size, optionsFromInfo(info));
    memcpy(key_hex, k.c_str(), 65);
    return 0;
  } catch (const std::exception &e) {
    if (error) *error = dupstr(e.what());
    return 1;
  }
}
// ir3_trim_constlen (ir3_shader.c) for a VS+FS pipeline without shared consts: first the geometry
// group (VS) against max_const_geom, then VS+FS against max_const_pipeline; each step trims the
// largest stage to max_const_safe until the sum fits.
static uint32_t trimGroup(unsigned *cl, unsigned first, unsigned last, unsigned limit, unsigned safe) {
  unsigned tot = 0; uint32_t trimmed = 0;
  for (unsigned i = first; i <= last; i++) tot += cl[i];
  while (tot > limit) {
    unsigned ms = first, mc = 0;
    for (unsigned i = first; i <= last; i++) if (cl[i] >= mc) { ms = i; mc = cl[i]; }
    if (mc <= safe) break;
    trimmed |= 1u << ms; tot = tot - mc + safe; cl[ms] = safe;
  }
  return trimmed;
}
uint32_t air2ir3_trim_constlen(const air2ir3_compiler *C, uint32_t vs_constlen, uint32_t fs_constlen) {
  if (!C) return 0;
  unsigned cl[2] = {vs_constlen, fs_constlen};
  uint32_t t = trimGroup(cl, 0, 0, C->c->max_const_geom, C->c->max_const_safe);
  t |= trimGroup(cl, 0, 1, C->c->max_const_pipeline, C->c->max_const_safe);
  return t;     // bit 0: use the vertex function's safe_constlen variant, bit 1: the fragment function's
}
void air2ir3_result_free(air2ir3_result *r) { if (!r) return; free(r->blob); free(r->sidecar_json); free(r->error); memset(r, 0, sizeof *r); }
void air2ir3_program_result_free(air2ir3_program_result *r) {
  if (!r) return;
  free(r->code); free(r->program_json); memset(r, 0, sizeof *r);
}
void air2ir3_free(void *p) { free(p); }
}   // extern "C"
