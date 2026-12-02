// SPDX-License-Identifier: MIT
// The prototype command-line tool (main).
// Part of src/air2ir3.v0-prototype.cpp's translation unit, #included from it in order; not compiled on its own.

// ----------------------------------------------------------------------------
int main(int argc, char **argv) {
  uint64_t chip = 0x44070041;        // Adreno X2-90 (Mesa freedreno_devices.py)
  std::map<int, int64_t> fc;
  const char *path = nullptr; bool dumpNir = false;
  for (int i = 1; i < argc; i++) {
    std::string a = argv[i];
    if (a == "--chip") chip = strtoull(argv[++i], nullptr, 0);
    else if (a == "--fc") { std::string kv = argv[++i]; fc[atoi(kv.c_str())] = atoll(kv.substr(kv.find('=') + 1).c_str()); }
    else if (a == "--nir") dumpNir = true;
    else path = argv[i];
  }
  if (!path) { fprintf(stderr, "usage: air2ir3 [--chip 0x44070041] [--fc idx=val] [--nir] fn.bc\n"); return 1; }

  LLVMContext Ctx;
  auto buf = MemoryBuffer::getFile(path);
  if (!buf) die("cannot read input");
  auto modOr = parseBitcodeFile((*buf)->getMemBufferRef(), Ctx);
  if (!modOr) die("bitcode parse failed: " + toString(modOr.takeError()));
  std::unique_ptr<Module> M = std::move(*modOr);

  // Find the entry point via !air.vertex / !air.fragment / !air.kernel.
  Function *F = nullptr; mesa_shader_stage stage = MESA_SHADER_NONE; const MDNode *ins = nullptr, *outs = nullptr;
  for (auto [md, st] : {std::pair{"air.vertex", MESA_SHADER_VERTEX}, {"air.fragment", MESA_SHADER_FRAGMENT}, {"air.kernel", MESA_SHADER_COMPUTE}}) {
    if (NamedMDNode *N = M->getNamedMetadata(md)) {
      MDNode *E = N->getOperand(0);
      F = cast<Function>(cast<ValueAsMetadata>(E->getOperand(0))->getValue());
      stage = st;
      if (st == MESA_SHADER_COMPUTE) { ins = cast<MDNode>(E->getOperand(2)); }
      else { outs = cast<MDNode>(E->getOperand(1)); ins = cast<MDNode>(E->getOperand(2)); }
    }
  }
  if (!F) die("no AIR entry point");
  setvbuf(stdout, nullptr, _IONBF, 0);
  printf("== %s  (%s, triple %s)\n", F->getName().str().c_str(), stage == MESA_SHADER_VERTEX ? "vertex" : stage == MESA_SHADER_FRAGMENT ? "fragment" : "kernel",
         M->getTargetTriple().str().c_str());
  specialize_and_inline(*M, F, fc);
  if (getenv("AIR2IR3_DUMP_LL")) { std::error_code ec; raw_fd_ostream os(getenv("AIR2IR3_DUMP_LL"), ec); M->print(os, nullptr); }

  // ir3 for the requested chip.
  glsl_type_singleton_init_or_ref();
  fd_dev_id dev_id = {}; dev_id.chip_id = chip;
  const struct fd_dev_info *info = fd_dev_info_raw(&dev_id);
  if (!info) die("chip id not known to this Mesa");
  ir3_compiler_options copts = {};
  // Our driver's layout (same shape as gallium freedreno): FS bindless set 4, last image slot = fb-read.
  copts.bindless_fb_read_descriptor = 4;
  copts.bindless_fb_read_slot = 32 + 32 - 1;
  copts.lower_base_vertex = true;
  copts.push_ubo_with_preamble = true;
  copts.disable_cache = true;
  ir3_compiler *compiler = ir3_compiler_create(nullptr, &dev_id, info, &copts);
  printf("   target: %s  gen %u (chip_id 0x%llx)\n", fd_dev_name(&dev_id), compiler->gen, (unsigned long long)chip);

  Translator T(*M, F, stage);
  nir_shader *nir = T.run(ir3_get_compiler_options(compiler), ins, outs);
  printf("%s", T.report.c_str());

  nir_assign_io_var_locations(nir, nir_var_shader_in);
  nir_assign_io_var_locations(nir, nir_var_shader_out);
  if (stage == MESA_SHADER_COMPUTE) {
    nir_lower_compute_system_values_options csv = {};
    csv.has_base_workgroup_id = false;
    NIR_PASS(_, nir, nir_lower_compute_system_values, &csv);
  }
  ir3_nir_lower_io_vars_to_temporaries(nir);
  ir3_nir_lower_io(nir);
  ir3_shader_nir_options nopts = {};
  ir3_finalize_nir(compiler, &nopts, nir);
  if (dumpNir) nir_print_shader(nir, stdout);

  ir3_shader_options sopts = {};
  sopts.api_wavesize = IR3_SINGLE_OR_DOUBLE; sopts.real_wavesize = IR3_SINGLE_OR_DOUBLE;
  ir3_shader *shader = ir3_shader_from_nir(compiler, nir, &sopts);
  ir3_shader_key key = {};
  ir3_shader_variant *v = ir3_shader_create_variant(shader, &key, true);
  if (!v || !v->bin) die("ir3 compile failed");
  printf("   ir3: %u instructions, %u dwords, full regs %d, half regs %d, constlen %u, branchstack %u\n",
         v->info.instrs_count, v->info.size / 4, v->info.max_reg + 1, v->info.max_half_reg + 1, v->constlen, v->branchstack);
  fputs(v->disasm_info.disasm ? v->disasm_info.disasm : "(no disasm)\n", stdout);
  fflush(stdout);
  return 0;
}
