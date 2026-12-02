// SPDX-License-Identifier: MIT
// The air2ir3 command-line tool (left out when AIR2IR3_NO_MAIN is defined).
// Part of src/air2ir3.cpp's translation unit, #included from it in order; not compiled on its own.

#ifndef AIR2IR3_NO_MAIN
// ---------------------------------------------------------------------------- CLI --
static std::vector<double> parseVals(const std::string &s) {
  std::vector<double> v; size_t p = 0;
  while (p <= s.size()) {
    size_t q = s.find(',', p); if (q == std::string::npos) q = s.size();
    std::string t = s.substr(p, q - p);
    if (t == "true") v.push_back(1); else if (t == "false") v.push_back(0); else if (!t.empty()) v.push_back(strtod(t.c_str(), nullptr));
    p = q + 1;
  }
  return v;
}
static const char *USAGE =
  "usage: air2ir3 [options] fn.bc|lib.air\n"
  "  --chip 0x44070041        target chip id\n"
  "  --entry NAME             entry point (modules with several functions)\n"
  "  --stage vertex|fragment|kernel   expected stage (with no --entry: the first entry of that stage)\n"
  "  --fc IDX=V[,V..]         function constant by index      --fc-name NAME=V[,V..]  by name\n"
  "  --rt-format I=MTLPixelFormat     colour attachment I format (sets the format class)\n"
  "  --blend I=en,rgbOp,aOp,srcRGB,dstRGB,srcA,dstA   Metal blend state of attachment I\n"
  "  --tex-class T=C          draw-time format class of T# T\n"
  "  --samples N              raster sample count (accepted; not key material, the code does not depend on it)\n"
  "  --safe-constlen          build ir3's safe_constlen variant (BINDING-ABI.md 5.2)\n"
  "  --test-ubo-slots N       A16 hardware probe only: accept UBO indices up to N-1 (sidecar ir3.stats.ubo_slots = N)\n"
  "  --key-only               print the cache key without compiling (air2ir3_cache_key)\n"
  "  --list-fcs               print the declared function constants as JSON, without compiling\n"
  "  --trim-constlen VS,FS    print air2ir3_trim_constlen's stage mask (bit0 VS, bit1 FS) and exit\n"
  "  --json side.json         sidecar (key, key_inputs, reflection, ir3)   --variant v.ir3v  blob\n"
  "  --key                    print the cache key                          --compiler-id  print it and exit\n"
  "  --nir / --emit-nir       NIR after / before the ir3 lowering          --quiet\n"
  "  --verify-variant v.ir3v  reload a blob with ir3_retrieve_variant and disassemble it\n";

int main(int argc, char **argv) {
  uint64_t chip = ADRENO_DEFAULT_CHIP_ID;        // Default: X2-90 (0x44070041) or X1-85 (0x43050c01)
  AirOptions o;
  bool keyOnlyMode = false, listFcs = false; std::string trimArg;
  const char *path = nullptr, *jsonOut = nullptr, *variantOut = nullptr, *verifyPath = nullptr;
  bool dumpNir = false, emitNir = false, quiet = false, printKey = false;
  try {
    for (int i = 1; i < argc; i++) {
      std::string a = argv[i];
      auto next = [&]() -> std::string { if (i + 1 >= argc) die("missing value for " + a); return argv[++i]; };
      auto idxval = [&](const std::string &kv, int lim) { int k = atoi(kv.c_str()); if (k < 0 || k >= lim || kv.find('=') == std::string::npos) die("bad " + a + " " + kv); return k; };
      if (a == "--chip") chip = strtoull(next().c_str(), nullptr, 0);
      else if (a == "--fc") { std::string kv = next(); o.fc[atoi(kv.c_str())] = parseVals(kv.substr(kv.find('=') + 1)); }
      else if (a == "--fc-name") { std::string kv = next(); size_t e = kv.find('='); o.fcByName[kv.substr(0, e)] = parseVals(kv.substr(e + 1)); }
      else if (a == "--rt-format") { std::string kv = next(); int k = idxval(kv, 8); o.rtClass[k] = (uint8_t)air2ir3_format_class((uint32_t)atoi(kv.substr(kv.find('=') + 1).c_str())); }
      else if (a == "--rt-class") { std::string kv = next(); int k = idxval(kv, 8); o.rtClass[k] = (uint8_t)atoi(kv.substr(kv.find('=') + 1).c_str()); }
      else if (a == "--blend") {
        std::string kv = next(); int k = idxval(kv, 8); auto v = parseVals(kv.substr(kv.find('=') + 1));
        if (v.size() != 7) die("--blend needs 7 values");
        o.blend[k].enabled = v[0] != 0; o.blend[k].rgbOp = (uint8_t)v[1]; o.blend[k].alphaOp = (uint8_t)v[2];
        o.blend[k].srcRGB = (uint8_t)v[3]; o.blend[k].dstRGB = (uint8_t)v[4]; o.blend[k].srcA = (uint8_t)v[5]; o.blend[k].dstA = (uint8_t)v[6];
      }
      else if (a == "--tex-class") { std::string kv = next(); int k = idxval(kv, 16); o.texClass[k] = (uint8_t)atoi(kv.substr(kv.find('=') + 1).c_str()); }
      else if (a == "--samples") next();     // accepted, not key material and not read by the compile (CACHE-FORMAT.md 2)
      else if (a == "--safe-constlen") o.safeConstlen = true;
      else if (a == "--key-only") keyOnlyMode = true;
      else if (a == "--list-fcs") listFcs = true;
      else if (a == "--trim-constlen") { std::string kv = next(); trimArg = kv; }
      else if (a == "--nir") dumpNir = true;
      else if (a == "--emit-nir") emitNir = true;
      else if (a == "--json") jsonOut = argv[++i];
      else if (a == "--variant") variantOut = argv[++i];
      else if (a == "--quiet") quiet = true;
      else if (a == "--key") printKey = true;
      else if (a == "--entry") o.entry = next();
      else if (a == "--compiler-id") { printf("%s\n", AIR2IR3_COMPILER_ID); return 0; }
      else if (a == "--test-abi-max-ubo") o.testMaxUboIndex = atoi(next().c_str());   // regression test of the fail-loud path only
      else if (a == "--test-ubo-slots") o.testUboSlots = atoi(next().c_str());   // A16 hardware probe of the UBO table only
      else if (a == "--test-pvtmem-budget") o.testPvtmemBudgetMiB = atoi(next().c_str());   // regression test of the pvtmem refusal only
      else if (a == "--help" || a == "-h") { fputs(USAGE, stdout); return 0; }
      else if (a == "--verify-variant") verifyPath = argv[++i];
      else if (a == "--stage") { std::string st = next(); o.expectStage = st == "vertex" ? MESA_SHADER_VERTEX : st == "fragment" ? MESA_SHADER_FRAGMENT : st == "kernel" ? MESA_SHADER_COMPUTE : -1; }
      else if (a.rfind("--", 0) == 0) die("unknown option " + a);
      else path = argv[i];
    }
    if (verifyPath) {
      // Reload a cache payload with Mesa's own ir3_retrieve_variant() and disassemble it: proves the
      // blob is self-contained for a Mesa-derived command-stream builder.
      char *err = nullptr;
      air2ir3_compiler *C = air2ir3_compiler_create(chip, &err);
      if (!C) die(err);
      auto vb = MemoryBuffer::getFile(verifyPath);
      if (!vb) die("cannot read variant blob");
      struct blob_reader br; blob_reader_init(&br, (*vb)->getBufferStart(), (*vb)->getBufferSize());
      ir3_shader_variant *vv = ir3_retrieve_variant(&br, C->c, nullptr);
      if (br.overrun || br.current != br.end) die("variant blob has trailing data or is truncated");
      FILE *nul = fopen("/dev/null", "w");
      unsigned code_dw = vv->info.constant_data_offset ? vv->info.constant_data_offset / 4 : vv->info.sizedwords;
      if (disasm_a3xx((uint32_t *)vv->bin, code_dw, 0, quiet ? nul : stdout, fd_dev_gpu_id(&C->id)) != 0)
        die("variant code does not disassemble");
      printf("variant: stage %s instrs %u dwords %u constlen %u full_regs %d binning %s\n",
             _mesa_shader_stage_to_abbrev((mesa_shader_stage)vv->type), vv->info.instrs_count, vv->info.size / 4, vv->constlen,
             vv->info.max_reg + 1, vv->binning ? "yes" : "no");
      return 0;
    }
    if (!trimArg.empty()) {
      char *err = nullptr;
      air2ir3_compiler *C = air2ir3_compiler_create(chip, &err);
      if (!C) die(err);
      unsigned vsc = atoi(trimArg.c_str()), fsc = atoi(trimArg.substr(trimArg.find(',') + 1).c_str());
      printf("trim: %u\n", air2ir3_trim_constlen(C, vsc, fsc));
      air2ir3_compiler_destroy(C);
      return 0;
    }
    if (!path) { fputs(USAGE, stderr); return 1; }
    setvbuf(stdout, nullptr, _IONBF, 0);
    auto buf = MemoryBuffer::getFile(path);
    if (!buf) die(std::string("cannot read input ") + path);
    char *err = nullptr;
    air2ir3_compiler *C = air2ir3_compiler_create(chip, &err);
    if (!C) die(err);
    if (listFcs) {
      printf("%s\n", fcListJson((*buf)->getBufferStart(), (*buf)->getBufferSize(), o).c_str());
      air2ir3_compiler_destroy(C);
      return 0;
    }
    if (keyOnlyMode) {
      printf("key: %s\n", keyOnly(C->chip, (*buf)->getBufferStart(), (*buf)->getBufferSize(), o).c_str());
      air2ir3_compiler_destroy(C);
      return 0;
    }
    CompileOut out = compile_internal(C, (*buf)->getBufferStart(), (*buf)->getBufferSize(), o, !quiet, emitNir, dumpNir);
    if (!quiet) {
      printf("== %s  (%s)\n", out.function.c_str(), out.stage == MESA_SHADER_VERTEX ? "vertex" : out.stage == MESA_SHADER_FRAGMENT ? "fragment" : "kernel");
      printf("   target: %s  gen %u (chip_id 0x%llx)\n", fd_dev_name(&C->id), C->c->gen, (unsigned long long)chip);
      printf("%s", out.report.c_str());
    }
    if (emitNir) fputs(out.nir_before.c_str(), stdout);
    if (dumpNir) fputs(out.nir_after.c_str(), stdout);
    fputs(out.stats_line.c_str(), stdout);
    if (!quiet) fputs(out.disasm.c_str(), stdout);
    if (printKey) printf("key: %s\n", out.key.c_str());
    if (variantOut) {
      FILE *f = fopen(variantOut, "wb"); if (!f) die("cannot write variant");
      fwrite(out.blob.data(), 1, out.blob.size(), f); fclose(f);
    }
    if (jsonOut) {
      FILE *f = fopen(jsonOut, "w"); if (!f) die("cannot write json");
      fwrite(out.sidecar.data(), 1, out.sidecar.size(), f); fclose(f);
    }
    air2ir3_compiler_destroy(C);
  } catch (const AirError &e) {
    fflush(stdout);
    fprintf(stderr, "air2ir3: UNSUPPORTED/ERROR: %s\n", e.what());
    return 2;
  }
  fflush(stdout);
  return 0;
}
#endif
