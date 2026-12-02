// SPDX-License-Identifier: MIT
// Prototype LLVM-level preparation: function-constant specialisation and inlining into the entry.
// Part of src/air2ir3.v0-prototype.cpp's translation unit, #included from it in order; not compiled on its own.

// ----------------------------------------------------- LLVM-level preparation --
// 1) function-constant specialisation, 2) inline everything into the entry,
// 3) cleanup pipeline so the translator sees small SSA code.
static void specialize_and_inline(Module &M, Function *entry, const std::map<int, int64_t> &fc) {
  // Replace loads of "*.MTL_FC_INIT_<idx>_<ty>" constants with the chosen values.
  for (GlobalVariable &G : M.globals()) {
    if (G.getSection() != "air.fc_initializer") continue;
    StringRef nm = G.getName();
    size_t p = nm.find(".MTL_FC_INIT_");
    if (p == StringRef::npos) continue;
    int idx = std::atoi(nm.substr(p + 13).str().c_str());
    int64_t v = fc.count(idx) ? fc.at(idx) : 0;
    for (User *U : make_early_inc_range(G.users()))
      if (auto *LI = dyn_cast<LoadInst>(U)) {
        Type *T = LI->getType();
        Constant *C = T->isFloatingPointTy() ? ConstantFP::get(T, (double)v) : ConstantInt::get(T, v);
        LI->replaceAllUsesWith(C);
        LI->eraseFromParent();
      }
  }
  // is_function_constant_defined(@fc) -> whether the caller supplied a value; fold predicates.
  for (Function &Fn : M) {
    if (!Fn.isDeclaration()) continue;
    StringRef fn = Fn.getName();
    for (User *U : make_early_inc_range(Fn.users())) {
      auto *CI = dyn_cast<CallInst>(U); if (!CI) continue;
      if (fn == "air.is_function_constant_defined") {
        auto *G = dyn_cast<GlobalVariable>(CI->getArgOperand(0)->stripPointerCasts());
        int idx = -1; if (G) { size_t q = G->getName().find(".MTL_FC_INIT_"); if (q != StringRef::npos) idx = atoi(G->getName().substr(q + 13).str().c_str()); }
        CI->replaceAllUsesWith(ConstantInt::getBool(CI->getContext(), fc.count(idx) != 0)); CI->eraseFromParent();
      } else if (fn.starts_with("air.normalize_function_constant_predicate")) {
        if (auto *C = dyn_cast<ConstantInt>(CI->getArgOperand(0))) {
          CI->replaceAllUsesWith(ConstantInt::get(CI->getType(), C->isZero() ? 0 : 1)); CI->eraseFromParent();
        }
      }
    }
  }
  // Let GlobalOpt evaluate the (now constant) static initialisers into global initialisers.
  {
    LoopAnalysisManager LAM0; FunctionAnalysisManager FAM0; CGSCCAnalysisManager CGAM0; ModuleAnalysisManager MAM0;
    PassBuilder PB0;
    PB0.registerModuleAnalyses(MAM0); PB0.registerCGSCCAnalyses(CGAM0); PB0.registerFunctionAnalyses(FAM0);
    PB0.registerLoopAnalyses(LAM0); PB0.crossRegisterProxies(LAM0, FAM0, CGAM0, MAM0);
    ModulePassManager MPM0;
    if (auto Err = PB0.parsePassPipeline(MPM0, "function(instcombine),globalopt")) die(toString(std::move(Err)));
    MPM0.run(M, MAM0);
  }
  // Run any remaining static initialisers (air.static_init) at the top of the entry point.
  if (GlobalVariable *ctors = M.getGlobalVariable("llvm.global_ctors")) {
    if (auto *CA = dyn_cast<ConstantArray>(ctors->getInitializer())) {
      IRBuilder<> B(&*entry->getEntryBlock().getFirstInsertionPt());
      for (Use &U : CA->operands())
        if (auto *CS = dyn_cast<ConstantStruct>(U.get()))
          if (auto *Fn = dyn_cast<Function>(CS->getOperand(1)->stripPointerCasts()))
            B.CreateCall(Fn);
    }
  }
  for (Function &F : M)
    if (!F.isDeclaration() && &F != entry) {
      F.removeFnAttr(Attribute::NoInline);
      F.removeFnAttr(Attribute::OptimizeNone);
      F.addFnAttr(Attribute::AlwaysInline);
    }
  LoopAnalysisManager LAM; FunctionAnalysisManager FAM; CGSCCAnalysisManager CGAM; ModuleAnalysisManager MAM;
  PassBuilder PB;
  PB.registerModuleAnalyses(MAM); PB.registerCGSCCAnalyses(CGAM); PB.registerFunctionAnalyses(FAM);
  PB.registerLoopAnalyses(LAM); PB.crossRegisterProxies(LAM, FAM, CGAM, MAM);
  ModulePassManager MPM;
  if (auto Err = PB.parsePassPipeline(MPM,
        "always-inline,function(sroa,early-cse<memssa>,instcombine,gvn,simplifycfg,instcombine,adce,simplifycfg)"))
    die(toString(std::move(Err)));
  MPM.run(M, MAM);
  // Function-constant shadows (_ZL<name>) are internal addrspace(2) globals written once by the
  // static initialiser. After inlining + GVN the loads are forwarded; forward any remaining
  // loads from the single constant store and drop the now-dead stores.
  bool changed = true;
  while (changed) {
    changed = false;
    for (GlobalVariable &G : M.globals()) {
      if (!G.hasLocalLinkage() || G.isConstant()) continue;
      SmallVector<StoreInst *, 4> stores; SmallVector<LoadInst *, 4> loads; bool other = false;
      for (User *U : G.users()) {
        if (auto *S = dyn_cast<StoreInst>(U)) stores.push_back(S);
        else if (auto *L = dyn_cast<LoadInst>(U)) loads.push_back(L);
        else if (!isa<Constant>(U)) other = true;
      }
      if (other || stores.empty()) continue;
      if (!loads.empty()) {
        bool same = isa<Constant>(stores[0]->getValueOperand());
        for (StoreInst *S : stores) same = same && S->getValueOperand() == stores[0]->getValueOperand();
        if (!same) continue;   // all stores write the same constant (the ctor can be duplicated by simplifycfg)
        for (LoadInst *L : loads)
          if (L->getType() == stores[0]->getValueOperand()->getType()) { L->replaceAllUsesWith(stores[0]->getValueOperand()); L->eraseFromParent(); }
      }
      bool anyLoad = false; for (User *U : G.users()) if (isa<LoadInst>(U)) anyLoad = true;
      if (!anyLoad) { for (StoreInst *S : stores) S->eraseFromParent(); changed = true; }
    }
  }
  {
    ModulePassManager MPM2;
    if (auto Err = PB.parsePassPipeline(MPM2, "function(instcombine,simplifycfg,adce,simplifycfg)")) die(toString(std::move(Err)));
    MPM2.run(M, MAM);
  }
  if (verifyModule(M, &errs())) die("module failed verification after specialisation");
}
