// SPDX-License-Identifier: MIT
// Prototype helpers (die, str) and the AIR argument/output metadata parser.
// Part of src/air2ir3.v0-prototype.cpp's translation unit, #included from it in order; not compiled on its own.

[[noreturn]] static void die(const std::string &m) {
  fprintf(stderr, "air2ir3: UNSUPPORTED/ERROR: %s\n", m.c_str());
  exit(2);
}
static std::string str(const Value *v) {
  std::string s; raw_string_ostream os(s); v->print(os); return s;
}

// ---------------------------------------------------------------- metadata --
struct ArgInfo {
  std::string kind;          // air.vertex_input, air.fragment_input, air.position,
                             // air.render_target, air.buffer, air.texture, air.sampler ...
  std::string name;          // user(...) / generated(...) varying name
  int location = -1;         // air.location_index / render target index
  int addrspace = -1;        // for buffers
  std::string interp = "perspective", sampling = "center";
  int fc_index = -1;         // argument is conditional on a function constant
};
static std::string mdstr(const Metadata *m) {
  if (auto *s = dyn_cast_or_null<MDString>(m)) return s->getString().str();
  return "";
}
static int mdint(const Metadata *m) {
  if (auto *c = dyn_cast_or_null<ConstantAsMetadata>(m))
    if (auto *ci = dyn_cast<ConstantInt>(c->getValue())) return (int)ci->getSExtValue();
  return -1;
}
static ArgInfo parseArg(const MDNode *n, bool isOutput) {
  ArgInfo a;
  unsigned i = isOutput ? 0 : 1;               // inputs start with the arg number
  if (i < n->getNumOperands()) a.kind = mdstr(n->getOperand(i));
  for (unsigned j = i + 1; j < n->getNumOperands(); j++) {
    std::string s = mdstr(n->getOperand(j));
    if (s == "air.location_index" && j + 1 < n->getNumOperands()) a.location = mdint(n->getOperand(j + 1));
    else if (s == "air.address_space") a.addrspace = mdint(n->getOperand(j + 1));
    else if (s == "air.perspective" || s == "air.no_perspective" || s == "air.flat") a.interp = s.substr(4);
    else if (s == "air.center" || s == "air.centroid" || s == "air.sample") a.sampling = s.substr(4);
    else if (s.rfind("user(", 0) == 0 || s.rfind("generated(", 0) == 0) a.name = s;
  }
  if (a.kind == "air.function_constant") {        // [idx, air.function_constant, !fc, <real kind>...]
    a.kind = mdstr(n->getOperand(i + 2));
    for (unsigned j = i + 3; j < n->getNumOperands(); j++) {
      std::string s = mdstr(n->getOperand(j));
      if (s == "air.location_index") a.location = mdint(n->getOperand(j + 1));
      if (s == "air.address_space") a.addrspace = mdint(n->getOperand(j + 1));
    }
  }
  if (a.kind == "air.render_target" && a.location < 0) a.location = mdint(n->getOperand(i + 1));
  return a;
}
