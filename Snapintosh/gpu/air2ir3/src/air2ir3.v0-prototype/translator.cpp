// SPDX-License-Identifier: MIT
// The prototype AIR -> NIR translator: PtrVal and struct Translator (the intrinsic-call members
// are defined out of class in translator_calls.cpp).
// Part of src/air2ir3.v0-prototype.cpp's translation unit, #included from it in order; not compiled on its own.

// ------------------------------------------------------------- translator ---
struct PtrVal {
  enum Kind { UBO, GLOBAL, SHARED, SAMPLER_CONST, CONSTDATA, PRIVATE } kind;
  nir_variable *var = nullptr;     // PRIVATE: uint8 array
  int index = -1;                 // UBO index
  nir_def *addr64 = nullptr;      // GLOBAL base
  nir_def *off = nullptr;         // 32-bit byte offset
  const GlobalVariable *gv = nullptr;
};

struct Translator {
  Module &M; const DataLayout &DL; Function *F; mesa_shader_stage stage;
  nir_shader *s = nullptr; nir_builder b;
  std::unordered_map<const Value *, std::vector<nir_def *>> vals;
  std::unordered_map<const Value *, PtrVal> ptrs;
  std::unordered_map<const Value *, int> tex, smp;
  std::map<const GlobalVariable *, int> constSamplers;       // constexpr sampler -> slot
  std::map<const BasicBlock *, nir_block *> blocks;
  std::map<const PHINode *, nir_variable *> phiVars;
  std::vector<std::pair<nir_variable *, unsigned>> outs;     // per return scalar: var, comp
  std::map<std::string, int> varyingSlot;                    // name -> VAR slot
  int maxUbo = -1;
  std::map<const GlobalVariable *, unsigned> sharedOff; unsigned sharedSize = 0;
  std::map<const GlobalVariable *, unsigned> constOff; std::vector<uint8_t> constData;
  std::map<const GlobalVariable *, nir_variable *> privVars;
  std::string report;

  Translator(Module &m, Function *f, mesa_shader_stage st) : M(m), DL(m.getDataLayout()), F(f), stage(st) {}

  // ---- types ----
  static void flatten(Type *T, std::vector<Type *> &o) {
    if (auto *V = dyn_cast<FixedVectorType>(T)) { for (unsigned i = 0; i < V->getNumElements(); i++) o.push_back(V->getElementType()); }
    else if (auto *S = dyn_cast<StructType>(T)) { for (Type *E : S->elements()) flatten(E, o); }
    else if (auto *A = dyn_cast<ArrayType>(T)) { for (unsigned i = 0; i < A->getNumElements(); i++) flatten(A->getElementType(), o); }
    else o.push_back(T);
  }
  static unsigned nflat(Type *T) { std::vector<Type *> v; flatten(T, v); return v.size(); }
  static unsigned bits(Type *T) {
    if (T->isIntegerTy()) return T->getIntegerBitWidth();
    if (T->isHalfTy()) return 16; if (T->isFloatTy()) return 32; if (T->isDoubleTy()) return 64;
    if (T->isPointerTy()) return 64;
    die("unsupported scalar type");
  }

  // ---- values ----
  std::vector<nir_def *> cst(Constant *C) {
    std::vector<nir_def *> r;
    Type *T = C->getType();
    if (isa<UndefValue>(C) || isa<PoisonValue>(C) || isa<ConstantAggregateZero>(C) || isa<ConstantPointerNull>(C)) {
      std::vector<Type *> ts; flatten(T, ts);
      for (Type *e : ts) r.push_back(isa<ConstantAggregateZero>(C) || isa<ConstantPointerNull>(C)
                                       ? nir_imm_zero(&b, 1, bits(e)) : nir_undef(&b, 1, bits(e)));
      return r;
    }
    if (auto *CF = dyn_cast<ConstantFP>(C)) { r.push_back(nir_imm_floatN_t(&b, CF->getValueAPF().convertToDouble(), bits(T))); return r; }
    if (auto *CI = dyn_cast<ConstantInt>(C)) {
      if (bits(T) == 1) r.push_back(nir_imm_bool(&b, CI->isOne()));
      else r.push_back(nir_imm_intN_t(&b, CI->getSExtValue(), bits(T)));
      return r;
    }
    if (auto *CDS = dyn_cast<ConstantDataSequential>(C)) {
      for (unsigned i = 0; i < CDS->getNumElements(); i++) { auto v = cst(CDS->getElementAsConstant(i)); r.insert(r.end(), v.begin(), v.end()); }
      return r;
    }
    if (isa<ConstantVector>(C) || isa<ConstantStruct>(C) || isa<ConstantArray>(C)) {
      for (Use &U : C->operands()) { auto v = cst(cast<Constant>(U.get())); r.insert(r.end(), v.begin(), v.end()); }
      return r;
    }
    die("unsupported constant: " + str(C));
  }
  std::vector<nir_def *> get(Value *V) {
    auto it = vals.find(V);
    if (it != vals.end()) return it->second;
    if (auto *C = dyn_cast<Constant>(V)) if (!isa<GlobalValue>(C)) return cst(C);
    die("value not translated: " + str(V));
  }
  nir_def *get1(Value *V) { auto v = get(V); if (v.size() != 1) die("expected scalar: " + str(V)); return v[0]; }
  nir_def *vec(const std::vector<nir_def *> &c) { return nir_vec(&b, const_cast<nir_def **>(c.data()), c.size()); }
  std::vector<nir_def *> split(nir_def *d) { std::vector<nir_def *> r; for (unsigned i = 0; i < d->num_components; i++) r.push_back(nir_channel(&b, d, i)); return r; }

  // Serialise a constant initialiser to bytes (little endian, DataLayout offsets).
  void bytesOf(Constant *C, std::vector<uint8_t> &o, size_t at) {
    Type *T = C->getType();
    if (isa<ConstantAggregateZero>(C) || isa<UndefValue>(C) || isa<ConstantPointerNull>(C)) return;
    if (auto *CI = dyn_cast<ConstantInt>(C)) { APInt v = CI->getValue(); unsigned n = (T->getIntegerBitWidth() + 7) / 8;
      for (unsigned i = 0; i < n; i++) o[at + i] = (uint8_t)v.extractBitsAsZExtValue(std::min(8u, T->getIntegerBitWidth() - i * 8), i * 8); return; }
    if (auto *CF = dyn_cast<ConstantFP>(C)) { APInt v = CF->getValueAPF().bitcastToAPInt(); unsigned n = v.getBitWidth() / 8;
      for (unsigned i = 0; i < n; i++) o[at + i] = (uint8_t)v.extractBitsAsZExtValue(8, i * 8); return; }
    if (auto *CDS = dyn_cast<ConstantDataSequential>(C)) { StringRef raw = CDS->getRawDataValues();
      uint64_t es = DL.getTypeAllocSize(CDS->getElementType());
      for (unsigned i = 0; i < CDS->getNumElements(); i++) memcpy(&o[at + i * es], raw.data() + i * CDS->getElementByteSize(), CDS->getElementByteSize());
      return; }
    if (auto *CS = dyn_cast<ConstantStruct>(C)) { const StructLayout *SL = DL.getStructLayout(CS->getType());
      for (unsigned i = 0; i < CS->getNumOperands(); i++) bytesOf(CS->getOperand(i), o, at + SL->getElementOffset(i)); return; }
    if (isa<ConstantArray>(C) || isa<ConstantVector>(C)) { Type *E = isa<ArrayType>(T) ? T->getArrayElementType() : cast<VectorType>(T)->getElementType();
      uint64_t es = DL.getTypeAllocSize(E);
      for (unsigned i = 0; i < C->getNumOperands(); i++) bytesOf(cast<Constant>(C->getOperand(i)), o, at + i * es); return; }
    die("cannot serialise initialiser: " + str(C));
  }

  // ---- pointers ----
  PtrVal ptr(Value *V) {
    auto it = ptrs.find(V);
    if (it != ptrs.end()) return it->second;
    if (auto *GV = dyn_cast<GlobalVariable>(V)) {
      if (GV->getName().starts_with("__air_sampler_state")) { PtrVal p{PtrVal::SAMPLER_CONST}; p.gv = GV; return p; }
      if (GV->getAddressSpace() == 3) {             // threadgroup (static) -> shared memory
        auto it2 = sharedOff.find(GV);
        if (it2 == sharedOff.end()) {
          unsigned al = std::max<unsigned>(16, GV->getAlign() ? GV->getAlign()->value() : 16);
          sharedSize = (sharedSize + al - 1) & ~(al - 1);
          it2 = sharedOff.emplace(GV, sharedSize).first;
          sharedSize += DL.getTypeAllocSize(GV->getValueType());
        }
        PtrVal p{PtrVal::SHARED}; p.off = nir_imm_int(&b, it2->second); return p;
      }
      if (GV->hasInitializer() && GV->isConstant()) {      // constant table -> shader constant data (ir3 const UBO)
        auto it2 = constOff.find(GV);
        if (it2 == constOff.end()) {
          size_t at = (constData.size() + 15) & ~size_t(15); uint64_t sz = DL.getTypeAllocSize(GV->getValueType());
          constData.resize(at + sz, 0); bytesOf(GV->getInitializer(), constData, at);
          it2 = constOff.emplace(GV, at).first;
          report += "  constant table " + GV->getName().str() + " (" + std::to_string(sz) + " bytes) -> constant data @" + std::to_string(at) + "\n";
        }
        PtrVal p{PtrVal::CONSTDATA}; p.off = nir_imm_int(&b, it2->second); return p;
      }
      if (GV->hasInitializer() && GV->hasLocalLinkage()) {  // mutable per-invocation state (fc shadows, statics)
        auto it2 = privVars.find(GV);
        if (it2 == privVars.end()) {
          uint64_t sz = DL.getTypeAllocSize(GV->getValueType());
          nir_variable *v = nir_local_variable_create(b.impl, glsl_array_type(glsl_uint8_t_type(), sz, 1), GV->getName().str().c_str());
          std::vector<uint8_t> init(sz, 0); bytesOf(GV->getInitializer(), init, 0);
          nir_builder ib = nir_builder_at(nir_before_impl(b.impl));
          for (uint64_t i = 0; i < sz; i++)
            nir_store_deref(&ib, nir_build_deref_array_imm(&ib, nir_build_deref_var(&ib, v), i), nir_imm_intN_t(&ib, init[i], 8), 1);
          it2 = privVars.emplace(GV, v).first;
        }
        PtrVal p{PtrVal::PRIVATE}; p.var = it2->second; p.off = nir_imm_int(&b, 0); return p;
      }
      die("global variable access not supported: " + GV->getName().str());
    }
    if (auto *GEP = dyn_cast<GEPOperator>(V)) {
      PtrVal p = ptr(GEP->getPointerOperand());
      unsigned bw = DL.getIndexTypeSizeInBits(GEP->getType());
      APInt constOff(bw, 0);
      SmallMapVector<Value *, APInt, 4> varOffs;
      if (!GEP->collectOffset(DL, bw, varOffs, constOff)) die("GEP offset: " + str(V));
      nir_def *o = nir_iadd_imm(&b, p.off, (int64_t)constOff.getSExtValue());
      for (auto &kv : varOffs) {
        nir_def *iv = get1(kv.first);
        iv = iv->bit_size == 32 ? iv : nir_i2i32(&b, iv);
        o = nir_iadd(&b, o, nir_imul_imm(&b, iv, kv.second.getSExtValue()));
      }
      p.off = o; ptrs[V] = p; return p;
    }
    if (auto *C = dyn_cast<ConstantExpr>(V)) if (C->getOpcode() == Instruction::AddrSpaceCast || C->getOpcode() == Instruction::BitCast) return ptr(C->getOperand(0));
    die("unsupported pointer: " + str(V));
  }
  void loadScalars(const PtrVal &p, Type *T, int64_t extra, unsigned align, std::vector<nir_def *> &out) {
    if (auto *S = dyn_cast<StructType>(T)) {
      const StructLayout *SL = DL.getStructLayout(S);
      for (unsigned i = 0; i < S->getNumElements(); i++) loadScalars(p, S->getElementType(i), extra + SL->getElementOffset(i), 4, out);
      return;
    }
    if (auto *A = dyn_cast<ArrayType>(T)) {
      uint64_t es = DL.getTypeAllocSize(A->getElementType());
      for (unsigned i = 0; i < A->getNumElements(); i++) loadScalars(p, A->getElementType(), extra + i * es, 4, out);
      return;
    }
    Type *E = T->getScalarType();
    unsigned n = isa<FixedVectorType>(T) ? cast<FixedVectorType>(T)->getNumElements() : 1;
    unsigned bs = bits(E);
    nir_def *off = nir_iadd_imm(&b, p.off, extra);
    if (bs < 16 && (p.kind == PtrVal::PRIVATE)) {
      for (unsigned i = 0; i < n; i++) {
        nir_def *byte = load(p, nir_iadd_imm(&b, off, i), 1, 8, 1);
        out.push_back(bs == 1 ? nir_ine_imm(&b, byte, 0) : byte);
      }
      return;
    }
    if (bs < 16) {                                    // bool / i8: load the containing dword, extract bytes
      for (unsigned i = 0; i < n; i++) {
        nir_def *o = nir_iadd_imm(&b, off, i);
        nir_def *dw = load(p, nir_iand_imm(&b, o, ~3u), 1, 32, 4);
        nir_def *byte = nir_ubitfield_extract(&b, dw, nir_imul_imm(&b, nir_iand_imm(&b, o, 3), 8), nir_imm_int(&b, 8));
        out.push_back(bs == 1 ? nir_ine_imm(&b, byte, 0) : nir_u2uN(&b, byte, bs));
      }
      return;
    }
    nir_def *v = load(p, off, n, bs, std::max(align, bs / 8));
    for (unsigned i = 0; i < n; i++) out.push_back(nir_channel(&b, v, i));
  }
  nir_def *load(const PtrVal &p, nir_def *off, unsigned n, unsigned bs, unsigned align) {
    if (p.kind == PtrVal::UBO) {
      _nir_load_ubo_indices ix = {}; ix.align_mul = align; ix.align_offset = 0; ix.range_base = 0; ix.range = ~0u;
      return _nir_build_load_ubo(&b, n, bs, nir_imm_int(&b, p.index), off, ix);
    }
    if (p.kind == PtrVal::GLOBAL) {
      _nir_load_global_indices ix = {}; ix.align_mul = align; ix.align_offset = 0;
      return _nir_build_load_global(&b, n, bs, nir_iadd(&b, p.addr64, nir_u2u64(&b, off)), ix);
    }
    if (p.kind == PtrVal::CONSTDATA) {
      _nir_load_constant_indices ix = {}; ix.base = 0; ix.range = ~0u; ix.align_mul = align;
      return _nir_build_load_constant(&b, n, bs, off, ix);
    }
    if (p.kind == PtrVal::PRIVATE) {                 // byte-granular private storage
      std::vector<nir_def *> by;
      for (unsigned i = 0; i < n * bs / 8; i++)
        by.push_back(nir_load_deref(&b, nir_build_deref_array(&b, nir_build_deref_var(&b, p.var), nir_iadd_imm(&b, off, i))));
      return nir_extract_bits(&b, by.data(), by.size(), 0, n, bs);
    }
    if (p.kind == PtrVal::SHARED) {
      _nir_load_shared_indices ix = {}; ix.align_mul = align; ix.align_offset = 0;
      return _nir_build_load_shared(&b, n, bs, off, ix);
    }
    die("load from unsupported pointer kind");
  }

  void store(const PtrVal &p, nir_def *off, nir_def *v, unsigned align) {
    if (p.kind == PtrVal::GLOBAL) {
      _nir_store_global_indices ix = {}; ix.write_mask = (1u << v->num_components) - 1; ix.align_mul = align;
      _nir_build_store_global(&b, v, nir_iadd(&b, p.addr64, nir_u2u64(&b, off)), ix); return;
    }
    if (p.kind == PtrVal::SHARED) {
      _nir_store_shared_indices ix = {}; ix.write_mask = (1u << v->num_components) - 1; ix.align_mul = align;
      _nir_build_store_shared(&b, v, off, ix); return;
    }
    if (p.kind == PtrVal::PRIVATE) {
      nir_def *by = nir_extract_bits(&b, &v, 1, 0, v->num_components * v->bit_size / 8, 8);
      for (unsigned i = 0; i < by->num_components; i++)
        nir_store_deref(&b, nir_build_deref_array(&b, nir_build_deref_var(&b, p.var), nir_iadd_imm(&b, off, i)), nir_channel(&b, by, i), 1);
      return;
    }
    die("store to read-only (constant address space) pointer");
  }
  void storeScalars(const PtrVal &p, Type *T, const std::vector<nir_def *> &v, unsigned &idx, int64_t extra, unsigned align) {
    if (auto *S = dyn_cast<StructType>(T)) { const StructLayout *SL = DL.getStructLayout(S);
      for (unsigned i = 0; i < S->getNumElements(); i++) storeScalars(p, S->getElementType(i), v, idx, extra + SL->getElementOffset(i), 4); return; }
    if (auto *A = dyn_cast<ArrayType>(T)) { uint64_t es = DL.getTypeAllocSize(A->getElementType());
      for (unsigned i = 0; i < A->getNumElements(); i++) storeScalars(p, A->getElementType(), v, idx, extra + i * es, 4); return; }
    unsigned n = isa<FixedVectorType>(T) ? cast<FixedVectorType>(T)->getNumElements() : 1;
    std::vector<nir_def *> c(v.begin() + idx, v.begin() + idx + n); idx += n;
    for (auto &d : c) if (d->bit_size == 1) d = nir_b2i8(&b, d);
    store(p, nir_iadd_imm(&b, p.off, extra), vec(c), std::max<unsigned>(align, c[0]->bit_size / 8));
  }
  // Convert loaded/system values to the bit sizes of the LLVM argument type.
  std::vector<nir_def *> coerce(std::vector<nir_def *> v, Type *T) {
    std::vector<Type *> ts; flatten(T, ts);
    if (v.size() > ts.size()) v.resize(ts.size());
    for (unsigned i = 0; i < v.size(); i++) {
      unsigned bs = bits(ts[i]);
      if (v[i]->bit_size == bs) continue;
      v[i] = ts[i]->isFloatingPointTy() ? nir_f2fN(&b, v[i], bs) : nir_u2uN(&b, v[i], bs);
    }
    return v;
  }

  // ---- IO ----
  int slotFor(const std::string &name) {
    auto it = varyingSlot.find(name);
    if (it != varyingSlot.end()) return it->second;
    int s = varyingSlot.size(); varyingSlot[name] = s; return s;
  }
  nir_variable *mkvar(nir_variable_mode mode, Type *T, int loc, const char *nm, bool force32 = false) {
    std::vector<Type *> ts; flatten(T, ts);
    Type *E = ts[0];
    unsigned eb = force32 ? 32 : bits(E);
    glsl_base_type bt = E->isFloatingPointTy() ? (eb == 16 ? GLSL_TYPE_FLOAT16 : GLSL_TYPE_FLOAT)
                                               : (eb == 16 ? GLSL_TYPE_UINT16 : GLSL_TYPE_UINT);
    nir_variable *v = nir_variable_create(s, mode, glsl_vector_type(bt, ts.size()), nm);
    v->data.location = loc;
    return v;
  }

  void setupArgs(const MDNode *inputs, const MDNode *outputs) {
    // Outputs: return value (vertex outputs / render targets).
    Type *RT = F->getReturnType();
    std::vector<Type *> rts;
    if (auto *ST = dyn_cast<StructType>(RT)) for (Type *e : ST->elements()) rts.push_back(e);
    else if (!RT->isVoidTy()) rts.push_back(RT);
    for (unsigned i = 0; outputs && i < outputs->getNumOperands(); i++) {
      ArgInfo a = parseArg(cast<MDNode>(outputs->getOperand(i)), true);
      int loc;
      if (a.kind == "air.position") loc = VARYING_SLOT_POS;
      else if (a.kind == "air.vertex_output") loc = VARYING_SLOT_VAR0 + slotFor(a.name);
      else if (a.kind == "air.render_target") loc = FRAG_RESULT_DATA0 + a.location;
      else if (a.kind == "air.depth") loc = FRAG_RESULT_DEPTH;
      else if (a.kind == "air.point_size") loc = VARYING_SLOT_PSIZ;
      else die("output kind " + a.kind);
      nir_variable *v = mkvar(nir_var_shader_out, rts[i], loc, a.kind.c_str(), a.kind == "air.render_target");
      if (a.kind == "air.render_target") v->data.index = 0;
      for (unsigned c = 0; c < nflat(rts[i]); c++) outs.push_back({v, c});
      report += "  out  " + a.kind + " " + a.name + " -> location " + std::to_string(loc) + "\n";
    }
    // Inputs.
    for (unsigned i = 0; inputs && i < inputs->getNumOperands(); i++) {
      const MDNode *n = cast<MDNode>(inputs->getOperand(i));
      int argno = mdint(n->getOperand(0));
      Argument *A = F->getArg(argno);
      ArgInfo a = parseArg(n, false);
      std::string line = "  in   #" + std::to_string(argno) + " " + a.kind;
      if (a.kind == "air.vertex_input") {
        nir_variable *v = mkvar(nir_var_shader_in, A->getType(), VERT_ATTRIB_GENERIC0 + a.location, "attr");
        vals[A] = split(nir_load_var(&b, v));
        line += " attribute " + std::to_string(a.location);
      } else if (a.kind == "air.fragment_input") {
        nir_variable *v = mkvar(nir_var_shader_in, A->getType(), VARYING_SLOT_VAR0 + slotFor(a.name), a.name.c_str());
        v->data.interpolation = a.interp == "flat" ? INTERP_MODE_FLAT : a.interp == "no_perspective" ? INTERP_MODE_NOPERSPECTIVE : INTERP_MODE_SMOOTH;
        v->data.centroid = a.sampling == "centroid"; v->data.sample = a.sampling == "sample";
        vals[A] = split(nir_load_var(&b, v));
        line += " " + a.name + " varying slot " + std::to_string(v->data.location - VARYING_SLOT_VAR0) + " " + a.interp;
      } else if (a.kind == "air.position" && stage == MESA_SHADER_FRAGMENT) {
        vals[A] = coerce(split(nir_load_frag_coord(&b)), A->getType());
      } else if (a.kind == "air.render_target") {        // framebuffer fetch: read the colour attachment
        nir_variable *v = nullptr;
        for (auto &o : outs) if (o.first->data.location == (int)(FRAG_RESULT_DATA0 + a.location)) v = o.first;
        if (!v) v = mkvar(nir_var_shader_out, A->getType(), FRAG_RESULT_DATA0 + a.location, "fbfetch", true);
        v->data.fb_fetch_output = 1;
        s->info.fs.uses_fbfetch_output = true;
        vals[A] = coerce(split(nir_load_var(&b, v)), A->getType());
        line += " (framebuffer fetch, colour " + std::to_string(a.location) + ")";
      } else if (a.kind == "air.buffer") {
        PtrVal p{};
        if (a.addrspace == 2) { p.kind = PtrVal::UBO; p.index = a.location; maxUbo = std::max(maxUbo, a.location); }
        else {                     // device buffer: 64-bit GPU VA from the driver's argument-address table (UBO 31)
          p.kind = PtrVal::GLOBAL;
          _nir_load_ubo_indices ix = {}; ix.align_mul = 8; ix.range = ~0u;
          p.addr64 = nir_pack_64_2x32(&b, _nir_build_load_ubo(&b, 2, 32, nir_imm_int(&b, 31), nir_imm_int(&b, 8 * a.location), ix));
          maxUbo = 31;
        }
        p.off = nir_imm_int(&b, 0);
        ptrs[A] = p;
        line += " buffer(" + std::to_string(a.location) + ") addrspace " + std::to_string(a.addrspace) +
                (a.addrspace == 2 ? " -> UBO" : " -> global (VA from UBO31)");
      } else if (a.kind == "air.texture") {
        tex[A] = a.location; line += " texture(" + std::to_string(a.location) + ")";
      } else if (a.kind == "air.sampler") {
        smp[A] = a.location; line += " sampler(" + std::to_string(a.location) + ")";
      } else if (a.kind == "air.vertex_id") { vals[A] = coerce({nir_load_vertex_id(&b)}, A->getType()); }
      else if (a.kind == "air.instance_id") { vals[A] = coerce({nir_load_instance_id(&b)}, A->getType()); }
      else if (a.kind == "air.front_facing") { vals[A] = {nir_load_front_face(&b, 1)}; }
      else if (a.kind == "air.point_coord") {
        nir_variable *v = mkvar(nir_var_shader_in, A->getType(), VARYING_SLOT_PNTC, "pntc");
        vals[A] = coerce(split(nir_load_var(&b, v)), A->getType());
      }
      else if (a.kind == "air.thread_position_in_grid") vals[A] = coerce(split(nir_load_global_invocation_id(&b, 32)), A->getType());
      else if (a.kind == "air.thread_position_in_threadgroup") vals[A] = coerce(split(nir_load_local_invocation_id(&b)), A->getType());
      else if (a.kind == "air.threadgroup_position_in_grid") vals[A] = coerce(split(nir_load_workgroup_id(&b)), A->getType());
      else if (a.kind == "air.threads_per_threadgroup") vals[A] = coerce(split(nir_load_workgroup_size(&b)), A->getType());
      else if (a.kind == "air.threadgroups_per_grid") vals[A] = coerce(split(nir_load_num_workgroups(&b)), A->getType());
      else if (a.kind == "air.thread_index_in_threadgroup") vals[A] = coerce({nir_load_local_invocation_index(&b)}, A->getType());
      else if (a.kind == "air.thread_index_in_simdgroup") vals[A] = coerce({nir_load_subgroup_invocation(&b)}, A->getType());
      else if (a.kind == "air.simdgroup_index_in_threadgroup") vals[A] = coerce({nir_load_subgroup_id(&b)}, A->getType());
      else if (a.kind == "air.simdgroups_per_threadgroup") vals[A] = coerce({nir_load_num_subgroups(&b)}, A->getType());
      else if (a.kind == "air.thread_index_in_quadgroup") vals[A] = coerce({nir_iand_imm(&b, nir_load_subgroup_invocation(&b), 3)}, A->getType());
      else die("input kind " + a.kind);
      report += line + "\n";
    }
  }

  // ---- texture ops ----
  int texOf(Value *V) { auto it = tex.find(V); if (it == tex.end()) die("texture operand not an argument"); return it->second; }
  int smpOf(Value *V) {
    auto it = smp.find(V); if (it != smp.end()) return it->second;
    if (auto *CI = dyn_cast<CallInst>(V)) if (CI->getCalledFunction() && CI->getCalledFunction()->getName().starts_with("air.get_read_sampler")) return -1;
    if (auto *GV = dyn_cast<GlobalVariable>(V->stripPointerCasts())) {
      auto c = constSamplers.find(GV); if (c != constSamplers.end()) return c->second;
      int slot = 16 + constSamplers.size();          // constexpr samplers live after the 16 API slots
      constSamplers[GV] = slot;
      auto *CA = cast<ConstantDataArray>(GV->getInitializer());
      char buf[128]; snprintf(buf, sizeof buf, "  constexpr sampler %s = 0x%016llx -> sampler slot %d\n",
                              GV->getName().str().c_str(), (unsigned long long)CA->getElementAsInteger(0), slot);
      report += buf;
      return slot;
    }
    die("sampler operand");
  }
  std::vector<nir_def *> texop(nir_texop op, glsl_sampler_dim dim, bool array, int t, int sm, nir_def *coord,
                               nir_def *lod, nir_def *bias, nir_def *offset, nir_def *minlod,
                               nir_def *ddx, nir_def *ddy, unsigned bs, nir_alu_type dt, unsigned ncomp = 4) {
    std::vector<std::pair<nir_tex_src_type, nir_def *>> srcs;
    if (coord) srcs.push_back({nir_tex_src_coord, coord});
    if (lod) srcs.push_back({nir_tex_src_lod, lod});
    if (bias) srcs.push_back({nir_tex_src_bias, bias});
    if (offset) srcs.push_back({nir_tex_src_offset, offset});
    if (minlod) srcs.push_back({nir_tex_src_min_lod, minlod});
    if (ddx) srcs.push_back({nir_tex_src_ddx, ddx});
    if (ddy) srcs.push_back({nir_tex_src_ddy, ddy});
    nir_tex_instr *ti = nir_tex_instr_create(s, srcs.size());
    ti->op = op; ti->sampler_dim = dim; ti->is_array = array; ti->dest_type = dt;
    ti->texture_index = t; ti->sampler_index = sm < 0 ? 0 : sm;
    ti->coord_components = coord ? coord->num_components : 0;
    for (unsigned i = 0; i < srcs.size(); i++) ti->src[i] = nir_tex_src_for_ssa(srcs[i].first, srcs[i].second);
    nir_def_init(&ti->instr, &ti->def, ncomp, bs);
    nir_builder_instr_insert(&b, &ti->instr);
    s->info.num_textures = std::max<unsigned>(s->info.num_textures, t + 1);
    return split(&ti->def);
  }
  bool isZeroConst(Value *v) { auto *c = dyn_cast<Constant>(v); return c && c->isNullValue(); }

  std::vector<nir_def *> callAir(CallInst *CI);

  std::vector<nir_def *> callLLVM(CallInst *CI);

  // ---- instructions ----
  void inst(Instruction &I) {
    auto set = [&](std::vector<nir_def *> v) {
      std::vector<Type *> ts; flatten(I.getType(), ts);
      if (ts.size() != v.size()) die("component count mismatch (" + std::to_string(v.size()) + " vs " + std::to_string(ts.size()) + ") for " + str(&I));
      for (unsigned k = 0; k < v.size(); k++) if (!ts[k]->isPointerTy() && v[k]->bit_size != bits(ts[k])) die("bit size mismatch comp " + std::to_string(k) + " for " + str(&I));
      vals[&I] = std::move(v); };
    if (auto *BO = dyn_cast<BinaryOperator>(&I)) {
      auto x = get(BO->getOperand(0)), y = get(BO->getOperand(1)); std::vector<nir_def *> r;
      for (unsigned c = 0; c < x.size(); c++) {
        nir_def *a = x[c], *d = y[c], *o;
        switch (BO->getOpcode()) {
        case Instruction::FAdd: o = nir_fadd(&b, a, d); break; case Instruction::FSub: o = nir_fsub(&b, a, d); break;
        case Instruction::FMul: o = nir_fmul(&b, a, d); break; case Instruction::FDiv: o = nir_fdiv(&b, a, d); break;
        case Instruction::FRem: o = nir_fsub(&b, a, nir_fmul(&b, d, nir_ftrunc(&b, nir_fdiv(&b, a, d)))); break;
        case Instruction::Add: o = nir_iadd(&b, a, d); break; case Instruction::Sub: o = nir_isub(&b, a, d); break;
        case Instruction::Mul: o = nir_imul(&b, a, d); break; case Instruction::UDiv: o = nir_udiv(&b, a, d); break;
        case Instruction::SDiv: o = nir_idiv(&b, a, d); break; case Instruction::URem: o = nir_umod(&b, a, d); break;
        case Instruction::SRem: o = nir_irem(&b, a, d); break;
        case Instruction::Shl: o = nir_ishl(&b, a, nir_u2u32(&b, d)); break; case Instruction::LShr: o = nir_ushr(&b, a, nir_u2u32(&b, d)); break;
        case Instruction::AShr: o = nir_ishr(&b, a, nir_u2u32(&b, d)); break;
        case Instruction::And: o = nir_iand(&b, a, d); break; case Instruction::Or: o = nir_ior(&b, a, d); break;
        case Instruction::Xor: o = nir_ixor(&b, a, d); break;
        default: die("binop " + str(&I));
        }
        r.push_back(o);
      }
      return set(r);
    }
    if (auto *UO = dyn_cast<UnaryOperator>(&I)) { std::vector<nir_def *> r; for (nir_def *a : get(UO->getOperand(0))) r.push_back(nir_fneg(&b, a)); return set(r); }
    if (auto *C = dyn_cast<CmpInst>(&I)) {
      auto x = get(C->getOperand(0)), y = get(C->getOperand(1)); std::vector<nir_def *> r;
      for (unsigned c = 0; c < x.size(); c++) {
        nir_def *a = x[c], *d = y[c], *o;
        switch (C->getPredicate()) {
        case CmpInst::FCMP_OEQ: case CmpInst::FCMP_UEQ: o = nir_feq(&b, a, d); break;
        case CmpInst::FCMP_ONE: case CmpInst::FCMP_UNE: o = nir_fneu(&b, a, d); break;
        case CmpInst::FCMP_OLT: case CmpInst::FCMP_ULT: o = nir_flt(&b, a, d); break;
        case CmpInst::FCMP_OLE: case CmpInst::FCMP_ULE: o = nir_fge(&b, d, a); break;
        case CmpInst::FCMP_OGT: case CmpInst::FCMP_UGT: o = nir_flt(&b, d, a); break;
        case CmpInst::FCMP_OGE: case CmpInst::FCMP_UGE: o = nir_fge(&b, a, d); break;
        case CmpInst::FCMP_ORD: o = nir_iand(&b, nir_feq(&b, a, a), nir_feq(&b, d, d)); break;
        case CmpInst::FCMP_UNO: o = nir_ior(&b, nir_fneu(&b, a, a), nir_fneu(&b, d, d)); break;
        case CmpInst::FCMP_TRUE: o = nir_imm_true(&b); break; case CmpInst::FCMP_FALSE: o = nir_imm_false(&b); break;
        case CmpInst::ICMP_EQ: o = nir_ieq(&b, a, d); break; case CmpInst::ICMP_NE: o = nir_ine(&b, a, d); break;
        case CmpInst::ICMP_ULT: o = nir_ult(&b, a, d); break; case CmpInst::ICMP_ULE: o = nir_uge(&b, d, a); break;
        case CmpInst::ICMP_UGT: o = nir_ult(&b, d, a); break; case CmpInst::ICMP_UGE: o = nir_uge(&b, a, d); break;
        case CmpInst::ICMP_SLT: o = nir_ilt(&b, a, d); break; case CmpInst::ICMP_SLE: o = nir_ige(&b, d, a); break;
        case CmpInst::ICMP_SGT: o = nir_ilt(&b, d, a); break; case CmpInst::ICMP_SGE: o = nir_ige(&b, a, d); break;
        default: die("cmp " + str(&I));
        }
        r.push_back(o);
      }
      return set(r);
    }
    if (auto *S = dyn_cast<SelectInst>(&I)) {
      auto c = get(S->getCondition()), t = get(S->getTrueValue()), f = get(S->getFalseValue()); std::vector<nir_def *> r;
      for (unsigned i = 0; i < t.size(); i++) r.push_back(nir_bcsel(&b, c.size() == 1 ? c[0] : c[i], t[i], f[i]));
      return set(r);
    }
    if (auto *CI = dyn_cast<CastInst>(&I)) {
      auto x = get(CI->getOperand(0)); Type *DT = CI->getDestTy(); unsigned db = bits(DT->getScalarType()); std::vector<nir_def *> r;
      if (CI->getOpcode() == Instruction::BitCast || CI->getOpcode() == Instruction::AddrSpaceCast) {
        if (DT->isPointerTy()) { ptrs[&I] = ptr(CI->getOperand(0)); return; }
        unsigned n = nflat(DT);
        if (x.size() == n && x[0]->bit_size == db) return set(x);
        nir_def *packed = nir_extract_bits(&b, x.data(), x.size(), 0, n, db);
        return set(split(packed));
      }
      for (nir_def *a : x) {
        nir_def *o;
        switch (CI->getOpcode()) {
        case Instruction::FPTrunc: case Instruction::FPExt: o = nir_f2fN(&b, a, db); break;
        case Instruction::SIToFP: o = a->bit_size == 1 ? nir_fneg(&b, nir_b2fN(&b, a, db)) : nir_i2fN(&b, a, db); break;
        case Instruction::UIToFP: o = a->bit_size == 1 ? nir_b2fN(&b, a, db) : nir_u2fN(&b, a, db); break;
        case Instruction::FPToSI: case Instruction::FPToUI:
          o = db == 1 ? nir_fneu_imm(&b, nir_ftrunc(&b, a), 0.0)
                      : CI->getOpcode() == Instruction::FPToSI ? nir_f2iN(&b, a, db) : nir_f2uN(&b, a, db); break;
        case Instruction::ZExt: o = a->bit_size == 1 ? nir_b2iN(&b, a, db) : nir_u2uN(&b, a, db); break;
        case Instruction::SExt: o = a->bit_size == 1 ? nir_ineg(&b, nir_b2iN(&b, a, db)) : nir_i2iN(&b, a, db); break;
        case Instruction::Trunc: o = db == 1 ? nir_ine_imm(&b, nir_iand_imm(&b, a, 1), 0) : nir_u2uN(&b, a, db); break;
        default: die("cast " + str(&I));
        }
        r.push_back(o);
      }
      return set(r);
    }
    if (auto *EE = dyn_cast<ExtractElementInst>(&I)) {
      auto v = get(EE->getVectorOperand());
      if (auto *ci = dyn_cast<ConstantInt>(EE->getIndexOperand())) return set({v[ci->getZExtValue()]});
      nir_def *idx = get1(EE->getIndexOperand()), *o = v[0];
      for (unsigned i = 1; i < v.size(); i++) o = nir_bcsel(&b, nir_ieq_imm(&b, idx, i), v[i], o);
      return set({o});
    }
    if (auto *IE = dyn_cast<InsertElementInst>(&I)) {
      auto v = get(IE->getOperand(0)); nir_def *e = get1(IE->getOperand(1));
      auto *ci = dyn_cast<ConstantInt>(IE->getOperand(2)); if (!ci) die("dynamic insertelement");
      v[ci->getZExtValue()] = e; return set(v);
    }
    if (auto *SV = dyn_cast<ShuffleVectorInst>(&I)) {
      auto x = get(SV->getOperand(0)), y = get(SV->getOperand(1)); std::vector<nir_def *> r;
      for (int m : SV->getShuffleMask())
        r.push_back(m < 0 ? nir_undef(&b, 1, x[0]->bit_size) : (unsigned)m < x.size() ? x[m] : y[m - x.size()]);
      return set(r);
    }
    if (auto *EV = dyn_cast<ExtractValueInst>(&I)) {
      auto v = get(EV->getAggregateOperand()); Type *T = EV->getAggregateOperand()->getType(); unsigned off = 0;
      for (unsigned idx : EV->getIndices()) {
        if (auto *ST = dyn_cast<StructType>(T)) { for (unsigned i = 0; i < idx; i++) off += nflat(ST->getElementType(i)); T = ST->getElementType(idx); }
        else { T = T->getArrayElementType(); off += idx * nflat(T); }
      }
      return set(std::vector<nir_def *>(v.begin() + off, v.begin() + off + nflat(T)));
    }
    if (auto *IV = dyn_cast<InsertValueInst>(&I)) {
      auto v = get(IV->getAggregateOperand()), e = get(IV->getInsertedValueOperand()); Type *T = IV->getType(); unsigned off = 0;
      for (unsigned idx : IV->getIndices()) {
        if (auto *ST = dyn_cast<StructType>(T)) { for (unsigned i = 0; i < idx; i++) off += nflat(ST->getElementType(i)); T = ST->getElementType(idx); }
        else { T = T->getArrayElementType(); off += idx * nflat(T); }
      }
      for (unsigned i = 0; i < e.size(); i++) v[off + i] = e[i];
      return set(v);
    }
    if (isa<GetElementPtrInst>(&I)) { ptrs[&I] = ptr(&I); return; }
    if (auto *LI = dyn_cast<LoadInst>(&I)) {
      PtrVal p = ptr(LI->getPointerOperand());
      if (p.kind == PtrVal::SAMPLER_CONST) die("load from constexpr sampler");
      std::vector<nir_def *> out; loadScalars(p, LI->getType(), 0, LI->getAlign().value(), out); return set(out);
    }
    if (auto *CI = dyn_cast<CallInst>(&I)) {
      Function *Fn = CI->getCalledFunction();
      if (!Fn) die("indirect call");
      if (Fn->getName().starts_with("air.get_read_sampler")) { smp[&I] = -1; return; }
      if (Fn->getName().starts_with("air.")) { auto r = callAir(CI); if (!CI->getType()->isVoidTy()) set(r); return; }
      if (Fn->isIntrinsic()) { auto r = callLLVM(CI); if (!CI->getType()->isVoidTy()) set(r); return; }
      die("call to non-inlined function " + Fn->getName().str());
    }
    if (auto *PN = dyn_cast<PHINode>(&I)) {
      std::vector<nir_def *> r; unsigned n = nflat(PN->getType());
      nir_variable *v = phiVars.at(PN);
      nir_def *l = nir_load_var(&b, v);
      for (unsigned i = 0; i < n; i++) r.push_back(nir_channel(&b, l, i));
      return set(r);
    }
    if (auto *SI = dyn_cast<StoreInst>(&I)) {
      PtrVal p = ptr(SI->getPointerOperand()); auto v = get(SI->getValueOperand()); unsigned idx = 0;
      storeScalars(p, SI->getValueOperand()->getType(), v, idx, 0, SI->getAlign().value()); return;
    }
    if (isa<AllocaInst>(&I)) die("alloca survived SROA: " + str(&I));
    die("instruction " + str(&I));
  }

  void storePhis(BasicBlock *from, BasicBlock *to) {
    for (PHINode &PN : to->phis()) {
      auto v = get(PN.getIncomingValueForBlock(from));
      nir_store_var(&b, phiVars.at(&PN), vec(v), (1u << v.size()) - 1);
    }
  }

  void terminator(Instruction *T) {
    if (auto *R = dyn_cast<ReturnInst>(T)) {
      if (Value *rv = R->getReturnValue()) {
        auto v = get(rv);
        std::map<nir_variable *, std::vector<nir_def *>> per;
        for (unsigned i = 0; i < outs.size(); i++) {
          nir_def *d = v[i]; unsigned vb = glsl_get_bit_size(glsl_without_array(outs[i].first->type));
          if (d->bit_size != vb) d = glsl_base_type_is_integer(glsl_get_base_type(outs[i].first->type)) ? nir_u2uN(&b, d, vb) : nir_f2fN(&b, d, vb);
          per[outs[i].first].push_back(d);
        }
        for (auto &kv : per) nir_store_var(&b, kv.first, vec(kv.second), (1u << kv.second.size()) - 1);
      }
      nir_goto(&b, b.impl->end_block);
      return;
    }
    if (auto *Br = dyn_cast<BranchInst>(T)) {
      BasicBlock *cur = Br->getParent();
      if (Br->isUnconditional()) { storePhis(cur, Br->getSuccessor(0)); nir_goto(&b, blocks.at(Br->getSuccessor(0))); return; }
      nir_def *c = get1(Br->getCondition());
      BasicBlock *t = Br->getSuccessor(0), *f = Br->getSuccessor(1);
      bool tp = !t->phis().empty(), fp = !f->phis().empty();
      if (!tp && !fp) { nir_goto_if(&b, blocks.at(t), c, blocks.at(f)); return; }
      // Edge blocks carry the phi stores.
      nir_block *te = newBlock(), *fe = newBlock();
      nir_goto_if(&b, te, c, fe);
      b.cursor = nir_after_block(te); storePhis(cur, t); nir_goto(&b, blocks.at(t));
      b.cursor = nir_after_block(fe); storePhis(cur, f); nir_goto(&b, blocks.at(f));
      return;
    }
    if (auto *SW = dyn_cast<SwitchInst>(T)) {
      nir_def *c = get1(SW->getCondition());
      BasicBlock *cur = SW->getParent();
      for (auto &Case : SW->cases()) {
        nir_block *hit = newBlock(), *next = newBlock();
        nir_goto_if(&b, hit, nir_ieq_imm(&b, c, Case.getCaseValue()->getSExtValue()), next);
        b.cursor = nir_after_block(hit); storePhis(cur, Case.getCaseSuccessor()); nir_goto(&b, blocks.at(Case.getCaseSuccessor()));
        b.cursor = nir_after_block(next);
      }
      storePhis(cur, SW->getDefaultDest()); nir_goto(&b, blocks.at(SW->getDefaultDest()));
      return;
    }
    if (isa<UnreachableInst>(T)) { nir_goto(&b, b.impl->end_block); return; }
    die("terminator " + str(T));
  }

  nir_block *newBlock() {
    nir_block *n = nir_block_create(b.impl);
    exec_list_push_tail(&b.impl->body, &n->cf_node.node);
    n->cf_node.parent = &b.impl->cf_node;
    return n;
  }

  nir_shader *run(const nir_shader_compiler_options *opts, const MDNode *inputs, const MDNode *outputs) {
    b = nir_builder_init_simple_shader(stage, opts, "%s", F->getName().str().c_str());
    s = b.shader;
    b.impl->structured = false;
    setupArgs(inputs, outputs);
    // phi temporaries
    for (BasicBlock &BB : *F)
      for (PHINode &PN : BB.phis()) {
        std::vector<Type *> ts; flatten(PN.getType(), ts);
        Type *E = ts[0];
        glsl_base_type bt = bits(E) == 1 ? GLSL_TYPE_BOOL : E->isFloatingPointTy() ? (bits(E) == 16 ? GLSL_TYPE_FLOAT16 : GLSL_TYPE_FLOAT)
                                                                                 : bits(E) == 16 ? GLSL_TYPE_UINT16 : bits(E) == 8 ? GLSL_TYPE_UINT8 : GLSL_TYPE_UINT;
        phiVars[&PN] = nir_local_variable_create(b.impl, glsl_vector_type(bt, ts.size()), "phi");
      }
    // blocks: the LLVM entry continues the start block; the others are new unstructured blocks
    bool first = true;
    for (BasicBlock &BB : *F) { blocks[&BB] = first ? nir_start_block(b.impl) : newBlock(); first = false; }
    ReversePostOrderTraversal<Function *> RPOT(F);        // defs before uses
    for (BasicBlock *BB : RPOT) {
      b.cursor = nir_after_block(blocks[BB]);
      for (Instruction &I : *BB) { if (I.isTerminator()) terminator(&I); else inst(I); }
    }
    s->info.num_ubos = maxUbo + 1;
    s->info.shared_size = sharedSize;
    if (!constData.empty()) { s->constant_data_size = constData.size(); s->constant_data = ralloc_size(s, constData.size()); memcpy(s->constant_data, constData.data(), constData.size()); }
    if (stage == MESA_SHADER_COMPUTE) s->info.workgroup_size_variable = true;
    nir_progress(true, b.impl, nir_metadata_none);
    nir_sort_unstructured_blocks(b.impl);
    nir_index_blocks(b.impl);
    nir_validate_shader(s, "after AIR translation");
    NIR_PASS(_, s, nir_lower_goto_ifs);
    NIR_PASS(_, s, nir_lower_returns);
    NIR_PASS(_, s, nir_lower_vars_to_ssa);
    NIR_PASS(_, s, nir_opt_dce);
    nir_validate_shader(s, "after structurisation");
    return s;
  }
};
