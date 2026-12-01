// SPDX-License-Identifier: MIT
// The owned program exports (AdrenoShader.program): typed accessors, binding and constant-sampler decoding,
// the variant and pipeline checks, and the framebuffer-fetch rewrite of fragment code.
// Part of AdrenoDrawCommands.m's translation unit, #included there in order; never compiled on its own.

// ================================================================================================================
// The owned program exports (AdrenoShader.program: ir3_program_export.h, the p7 exporter's field contract)
// ================================================================================================================
static NSInteger PInt(NSDictionary *d, NSString *key) {
    id v = [d isKindOfClass:[NSDictionary class]] ? d[key] : nil;
    if (![v isKindOfClass:[NSNumber class]] || [v doubleValue] != floor([v doubleValue]))
        AdrenoDrawRefuse(@"program export field %@ is missing or not an integer", key);
    return [v integerValue];
}
static NSDictionary *PDict(NSDictionary *d, NSString *key) {
    id v = [d isKindOfClass:[NSDictionary class]] ? d[key] : nil;
    if (![v isKindOfClass:[NSDictionary class]]) AdrenoDrawRefuse(@"program export field %@ is missing", key);
    return v;
}
static NSArray *PArray(NSDictionary *d, NSString *key) {
    id v = [d isKindOfClass:[NSDictionary class]] ? d[key] : nil;
    if (![v isKindOfClass:[NSArray class]]) AdrenoDrawRefuse(@"program export field %@ is missing", key);
    return v;
}
// Unsigned field value: refuses a negative export (a builder input, not a bug).
static uint64_t PU(NSDictionary *d, NSString *key) {
    NSInteger v = PInt(d, key);
    if (v < 0) AdrenoDrawRefuse(@"program export field %@ is negative (%ld)", key, (long)v);
    return (uint64_t)v;
}
// M.sysval_regid
static uint32_t PSysval(NSDictionary *v, NSString *name) {
    NSDictionary *ids = PDict(v, @"sysval_regids");
    id r = ids[name];
    if (!r) return INVALID_REG;
    if (![r isKindOfClass:[NSNumber class]] || [r integerValue] < 0 || [r integerValue] > 0xFF)
        AdrenoDrawRefuse(@"system value %@ has no valid register", name);
    return (uint32_t)[r unsignedIntValue];
}
// M.output_regid
static uint32_t POutputRegid(NSDictionary *v, NSInteger slot) {
    for (NSDictionary *o in PArray(v, @"outputs"))
        if (PInt(o, @"slot") == slot) return (uint32_t)(PU(o, @"regid") | (PInt(o, @"half") ? 0x100u : 0u));
    return INVALID_REG;
}
static BOOL Valid(uint32_t regid) { return regid != INVALID_REG; }
static NSArray<NSDictionary *> *Bindings(NSDictionary *v, NSString *kind) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *b in PArray(PDict(PDict(v, @"sidecar"), @"reflection"), @"bindings"))
        if (!kind || [b[@"kind"] isEqual:kind]) [out addObject:b];
    return out;
}
static BOOL BoundOrUsed(NSDictionary *b) { return [b[@"present"] boolValue] || [b[@"used"] boolValue]; }
// Whether the code may read the binding: the AIR argument has uses (a binding without the field counts as used).
static BOOL Used(NSDictionary *b) { id u = b[@"used"]; return ![u isKindOfClass:[NSNumber class]] || [u boolValue]; }

// B.driver_table_ubo: the UBO the driver table is bound at, -1 without device buffers.
static NSInteger AdrenoDriverTableUBO(NSDictionary *v) {
    NSMutableSet *at = [NSMutableSet set];
    for (NSDictionary *b in Bindings(v, nil))
        if ([b[@"kind"] isEqual:@"device_buffer"] || [b[@"kind"] isEqual:@"threadgroup_buffer"]) [at addObject:@(PInt(b, @"driver_table_ubo"))];
    if (!at.count) return -1;
    if (at.count != 1) AdrenoDrawRefuse(@"device buffers name different driver tables");
    NSInteger dt = [at.anyObject integerValue];
    NSInteger st = [PDict(PDict(PDict(v, @"sidecar"), @"ir3"), @"stats")[@"driver_table_ubo"] integerValue];
    if (st != -1 && st != dt) AdrenoDrawRefuse(@"bindings name driver table UBO %ld, ir3.stats %ld", (long)dt, (long)st);
    return dt;
}
// B.ubo_min_bytes: the bytes the code may read from UBO slot (the preamble's pushed ranges).
static uint64_t AdrenoUBOMinBytes(NSDictionary *v, NSInteger slot) {
    uint64_t end = 0;
    for (NSDictionary *range in PArray(PDict(v, @"const_state"), @"ubo_ranges"))
        if (PInt(range, @"block") == slot) end = MAX(end, PU(range, @"end"));
    return end;
}
// B.vertex_attributes: {VFD instruction i: Metal attribute index} of the non-sysval VS inputs, in order.
static NSArray<NSNumber *> *AdrenoVertexAttributes(NSDictionary *vs) {
    NSMutableArray *out = [NSMutableArray array];
    for (NSDictionary *input in PArray(vs, @"inputs")) {
        if (PInt(input, @"sysval")) continue;
        NSInteger slot = PInt(input, @"slot");
        if (slot < 15) AdrenoDrawRefuse(@"vertex input slot %ld is not a generic attribute", (long)slot);
        [out addObject:@(slot - 15)];
    }
    return out;
}

static uint32_t AdrenoHexWord(id value) {
    if (![value isKindOfClass:[NSString class]] || ![value hasPrefix:@"0x"] ||
        [value length] < 3 || [value length] > 10)
        AdrenoDrawRefuse(@"constant sampler field must be a hexadecimal 32-bit word");
    uint32_t word = 0;
    for (NSUInteger i = 2; i < [value length]; i++) {
        unichar c = [value characterAtIndex:i];
        unsigned digit;
        if (c >= '0' && c <= '9') digit = c - '0';
        else if (c >= 'a' && c <= 'f') digit = c - 'a' + 10;
        else if (c >= 'A' && c <= 'F') digit = c - 'A' + 10;
        else { AdrenoDrawRefuse(@"invalid hexadecimal constant sampler word"); digit = 0; }
        word = (word << 4) | digit;
    }
    return word;
}

// ABI6 carries finished hardware sampler descriptors, separate from API indices.
static NSArray *AdrenoConstantSamplers(NSDictionary *v) {
    NSDictionary *sidecar = PDict(v, @"sidecar");
    NSDictionary *constant = PDict(sidecar, @"constant_samplers");
    NSDictionary *reflection = PDict(sidecar, @"reflection");
    NSArray *samplers = PArray(constant, @"samplers");
    NSMutableDictionary *bySlot = [NSMutableDictionary dictionary];
    uint32_t mask = 0, reflectedMask = 0;
    uint64_t count = PU(v, @"num_samp");
    for (NSDictionary *sampler in samplers) {
        uint64_t slot = PU(sampler, @"slot");
        if (slot >= ADRENO_DRAW_SAMPLER_SLOTS || slot >= count || (mask & (1u << slot)))
            AdrenoDrawRefuse(@"constant sampler has an invalid or duplicate slot");
        NSArray *words = PArray(sampler, @"a8xx_tex_samp");
        if (words.count != 4) AdrenoDrawRefuse(@"constant sampler descriptor must contain four words");
        for (id word in words) (void)AdrenoHexWord(word);
        bySlot[@(slot)] = sampler;
        mask |= 1u << slot;
    }
    for (NSDictionary *binding in Bindings(v, @"constexpr_sampler")) {
        uint64_t slot = PU(binding, @"slot");
        if (slot >= ADRENO_DRAW_SAMPLER_SLOTS || (reflectedMask & (1u << slot)))
            AdrenoDrawRefuse(@"constant sampler reflection has an invalid or duplicate slot");
        NSDictionary *sampler = bySlot[@(slot)];
        if (!sampler || ![PArray(binding, @"a8xx_tex_samp") isEqual:PArray(sampler, @"a8xx_tex_samp")] ||
            ![binding[@"unique_id"] isEqual:sampler[@"unique_id"]] ||
            ![binding[@"air_word"] isEqual:sampler[@"air_word"]])
            AdrenoDrawRefuse(@"constant sampler reflection differs from its descriptor");
        reflectedMask |= 1u << slot;
    }
    if (mask != reflectedMask || mask != AdrenoHexWord(constant[@"bitmask"]) ||
        mask != AdrenoHexWord(reflection[@"constexpr_sampler_mask"]))
        AdrenoDrawRefuse(@"constant sampler masks disagree");
    for (NSDictionary *binding in Bindings(v, @"sampler")) {
        NSInteger slot = PInt(binding, @"slot");
        if (slot >= 0 && slot < ADRENO_DRAW_SAMPLER_SLOTS && (mask & (1u << slot)))
            AdrenoDrawRefuse(@"API sampler collides with a constant sampler slot");
    }
    return samplers;
}

// B.check_variant (the subset this wave builds) and B.check_pipeline: a variant outside it is refused.
static void AdrenoCheckVariant(NSDictionary *v, BOOL vertex) {
    NSString *stage = vertex ? @"vertex" : @"fragment";
    NSDictionary *sc = PDict(v, @"sidecar"), *ir3 = PDict(sc, @"ir3"), *stats = PDict(ir3, @"stats");
    NSDictionary *cs = PDict(v, @"const_state"), *refl = PDict(sc, @"reflection");
    if (![v[@"type"] isEqual:vertex ? @"VS" : @"FS"]) AdrenoDrawRefuse(@"%@ program has type %@", stage, v[@"type"]);
    if (PInt(sc, @"abi_version") != 6) AdrenoDrawRefuse(@"%@: sidecar ABI %ld, this builder implements 6", stage, (long)PInt(sc, @"abi_version"));
    if (PInt(stats, @"ubo_slots") != ADRENO_UBO_SLOTS) AdrenoDrawRefuse(@"%@: compiled for %ld UBO slots", stage, (long)PInt(stats, @"ubo_slots"));
    if (![sc[@"chip_id"] isEqual:@ADRENO_TARGET_CHIP_ID_STR]) AdrenoDrawRefuse(@"%@: compiled for chip %@, not " ADRENO_TARGET_CHIP_ID_STR, stage, sc[@"chip_id"]);
    if (PInt(cs, @"num_app_ubos") < 0 || PInt(cs, @"num_app_ubos") > ADRENO_UBO_SLOTS)
        AdrenoDrawRefuse(@"%@: %ld UBO descriptors, above the %d a8xx honours", stage, (long)PInt(cs, @"num_app_ubos"), ADRENO_UBO_SLOTS);
    NSInteger dt = AdrenoDriverTableUBO(v);
    if (dt != -1 && (dt < 0 || dt >= ADRENO_UBO_SLOTS)) AdrenoDrawRefuse(@"%@: driver table at UBO %ld", stage, (long)dt);
    for (NSNumber *c in PArray(PDict(sc, @"key_inputs"), @"rt_classes"))
        if (c.integerValue) AdrenoDrawRefuse(@"%@: lowered (XR) attachments are not supported yet", stage);
    NSArray *tclasses = PDict(sc, @"key_inputs")[@"texture_classes"];
    for (NSNumber *c in [tclasses isKindOfClass:[NSArray class]] ? tclasses : @[])
        if (c.integerValue) AdrenoDrawRefuse(@"%@: XR texture classes are not supported yet", stage);
    if (PArray(refl, @"rt_lowering").count) AdrenoDrawRefuse(@"%@: attachment lowering is not supported yet", stage);
    for (NSDictionary *b in PArray(refl, @"bindings")) {
        NSString *kind = b[@"kind"];
        if ([kind isEqual:@"storage_texture"] || [kind isEqual:@"threadgroup_buffer"])
            AdrenoDrawRefuse(@"%@: %@ bindings are not built", stage, kind);
        if (vertex && ([kind isEqual:@"fb_fetch"] || [kind isEqual:@"texture"] || [kind isEqual:@"sampler"] ||
                       [kind isEqual:@"constexpr_sampler"]) && BoundOrUsed(b))
            AdrenoDrawRefuse(@"%@: %@ bindings are not supported yet", stage, kind);
        // Framebuffer fetch (BINDING-ABI 3.6): [[color(n)]] is bindless set 4, descriptor 55 + n, n < 8. The reads are
        // rewritten to non-bindless T# (AdrenoRewriteFramebufferReads); a binding in any other place is refused.
        if (!vertex && [kind isEqual:@"fb_fetch"] && BoundOrUsed(b) &&
            (PInt(b, @"metal_index") < 0 || PInt(b, @"metal_index") >= 8 || PInt(b, @"bindless_set") != ADRENO_FB_SET ||
             PInt(b, @"slot") != ADRENO_FB_DESCRIPTOR + PInt(b, @"metal_index")))
            AdrenoDrawRefuse(@"framebuffer fetch of colour %ld at bindless set %ld, descriptor %ld: not BINDING-ABI 3.6's "
                             @"set %d, descriptor %d + n", (long)PInt(b, @"metal_index"), (long)PInt(b, @"bindless_set"),
                             (long)PInt(b, @"slot"), ADRENO_FB_SET, ADRENO_FB_DESCRIPTOR);
        // Sampled 2D and 3D textures (CoreAnimation's generic fragment function declares three texture3d colour
        // cubes); AdrenoTextureWords builds 3D descriptors for one-slice textures only and refuses deeper ones.
        if (!vertex && [kind isEqual:@"texture"] && BoundOrUsed(b) &&
            ((![(NSString *)b[@"type"] hasPrefix:@"texture2d<"] && ![(NSString *)b[@"type"] hasPrefix:@"texture3d<"]) ||
             ![b[@"access"] isEqual:@"sample"]))
            AdrenoDrawRefuse(@"fragment texture %@ is not a sampled 2D or 3D texture", b[@"arg"]);
        if ([kind isEqual:@"ubo"] && (PInt(b, @"slot") < 0 || PInt(b, @"slot") >= ADRENO_UBO_SLOTS))
            AdrenoDrawRefuse(@"%@: constant buffer slot %ld outside 0..15", stage, (long)PInt(b, @"slot"));
    }
    if (AdrenoConstantSamplers(v).count && vertex)
        AdrenoDrawRefuse(@"vertex constexpr samplers are not supported yet");
    if (PInt(PDict(ir3, @"pvtmem"), @"pvtmem_size") || PInt(v, @"pvtmem_size"))
        AdrenoDrawRefuse(@"%@: private memory (BINDING-ABI 3.10) is not supported", stage);
    for (NSDictionary *d in PArray(ir3, @"driver_ubos"))
        if (![d[@"kind"] isEqual:@"constant_data"]) AdrenoDrawRefuse(@"%@: driver UBO %@ is not built", stage, d[@"kind"]);
    if (PInt(cs, @"driver_params_ubo") != -1 || PInt(cs, @"primitive_map_ubo") != -1 || PInt(cs, @"primitive_param_ubo") != -1)
        AdrenoDrawRefuse(@"%@: ir3 driver-param or primitive UBOs are not built", stage);
    if (PInt(v, @"shared_size") || PInt(v, @"num_uavs") || PInt(v, @"has_ssbo"))
        AdrenoDrawRefuse(@"%@: shared memory, UAVs or SSBOs are not supported", stage);
    if (PInt(v, @"num_samp") < 0 || PInt(v, @"num_samp") > ADRENO_DRAW_TEXTURE_SLOTS || (vertex && PInt(v, @"num_samp")))
        AdrenoDrawRefuse(@"%@: unsupported texture/sampler count", stage);
    // Bindless state: only the framebuffer read's texture (bindless[0] of a fragment variant with fb_read), which the
    // rewrite turns into a non-bindless T#.
    NSArray *bindless = PArray(v, @"bindless");
    for (NSUInteger i = 0; i < bindless.count; i++)
        if ([bindless[i] integerValue] && !(i == 0 && !vertex && PInt(v, @"fb_read")))
            AdrenoDrawRefuse(@"%@: bindless state is not supported yet", stage);
    if (vertex) {
        for (NSDictionary *output in PArray(v, @"outputs"))
            if (PInt(output, @"half"))
                AdrenoDrawRefuse(@"vertex output slot %ld requires a full-register VPC export", (long)PInt(output, @"slot"));
        // Clip and cull distances (VPC/GRAS_CL clip-cull state) and stream output are not built: refused, never dropped.
        // No WindowServer or CoreAnimation function writes them; air2ir3 itself rejects air.clip_distance outputs.
        if (PInt(v, @"clip_mask") || PInt(v, @"cull_mask"))
            AdrenoDrawRefuse(@"vertex function writes clip distances (mask %#lx) or cull distances (mask %#lx): not built",
                             (long)PInt(v, @"clip_mask"), (long)PInt(v, @"cull_mask"));
        if (PInt(v, @"stream_outputs")) AdrenoDrawRefuse(@"vertex function uses stream output: not built");
        // [[point_size]] (CoreAnimation's generic vertex function writes it): exported after position, emit_program_linkage.
        if (PInt(v, @"writes_psize") != Valid(POutputRegid(v, VARYING_SLOT_PSIZ)))
            AdrenoDrawRefuse(@"vertex function's point size flag and its point size output disagree");
    } else {
        NSArray *noAttachment = refl[@"requires_no_attachment"];
        if ([noAttachment isKindOfClass:[NSArray class]] && noAttachment.count)
            AdrenoDrawRefuse(@"fragment function requires attachments %@ to be absent", noAttachment);
        // frag_face (RenderBox's path_interior counts winding with [[front_facing]]) is built: FACEREGID,
        // GRAS_CL_INTERP_CNTL and RB_PS_INPUT_CNTL FACENESS below, GRAS_SU_CNTL FRONT_CW from the encoder's winding.
        NSMutableArray *unbuilt = [NSMutableArray array];
        for (NSString *flag in @[@"num_sampler_prefetch", @"sample_shading", @"reads_primid", @"dual_src_blend",
                                 @"yuv_color", @"color0_mrt", @"post_depth_coverage"])
            if (PInt(v, flag)) [unbuilt addObject:flag];
        if (unbuilt.count)
            AdrenoDrawRefuse(@"fragment function uses prefetch, sample shading, face, primitive id, dual source, yuv, "
                             @"color0_mrt or post-depth coverage (%@)", [unbuilt componentsJoinedByString:@", "]);
        if (PInt(v, @"fb_read") && !Bindings(v, @"fb_fetch").count)
            AdrenoDrawRefuse(@"fragment function reads the framebuffer without an fb_fetch binding");
    }
    NSInteger constlen = PInt(v, @"constlen");
    for (NSDictionary *range in PArray(cs, @"ubo_ranges"))
        if (PInt(range, @"bindless") || PInt(range, @"offset") + (PInt(range, @"end") - PInt(range, @"start")) > 16 * constlen)
            AdrenoDrawRefuse(@"%@: UBO range beyond constlen %ld", stage, (long)constlen);
    if (constlen < 0 || constlen > 512 || constlen % 4) AdrenoDrawRefuse(@"%@: constlen %ld", stage, (long)constlen);
    if (PInt(v, @"instrlen") <= 0 || PU(PDict(v, @"info"), @"size") == 0) AdrenoDrawRefuse(@"%@: empty program", stage);
}
static void AdrenoCheckPipeline(NSDictionary *vs, NSDictionary *fs) {
    if (PInt(vs, @"constlen") + PInt(fs, @"constlen") > 512) AdrenoDrawRefuse(@"VS + FS constlen above 512");
    // The linkage pairs VS outputs and FS inputs by slot (ir3_link_shaders); B.check_pipeline requires every FS
    // varying to be the VS output of the same name, so the slots must agree name by name.
    NSMutableDictionary *vsSlots = [NSMutableDictionary dictionary];
    for (NSDictionary *var in PArray(PDict(PDict(vs, @"sidecar"), @"reflection"), @"varyings")) vsSlots[var[@"name"]] = var[@"slot"];
    for (NSDictionary *var in PArray(PDict(PDict(fs, @"sidecar"), @"reflection"), @"varyings")) {
        if (![vsSlots[var[@"name"]] isEqual:var[@"slot"]])
            AdrenoDrawRefuse(@"varying %@ has no vertex output of that name at slot %@", var[@"name"], var[@"slot"]);
        // Smooth inputs use IR3's perspective or linear pixel barycentric sysval;
        // emit_program assigns/enables both. VPC's per-input flat flag is separate.
        if ((![var[@"interp"] isEqual:@"perspective"] && ![var[@"interp"] isEqual:@"no_perspective"] &&
             ![var[@"interp"] isEqual:@"flat"]) || ![var[@"sampling"] isEqual:@"center"])
            AdrenoDrawRefuse(@"varying %@: %@/%@ interpolation is not built", var[@"name"], var[@"interp"], var[@"sampling"]);
    }
}

// ================================================================================================================
// Framebuffer fetch (docs/ADRENO-DEPTH-STENCIL-20261017.md, "Plug-in: framebuffer fetch")
// ================================================================================================================
// The compiler (BINDING-ABI 3.6; ir3 emit_tex for nir_texop_txf_ms_fb with bindless_fb_read_descriptor 4) reads colour n
// through bindless set 4, descriptor 55 + n, at (frag coord x, y, layer) and the sample id:
//     alias.tex.b32.0 rS.x, (55 + n)       the descriptor index, then rS.y = (0x0), the sampler
//     isamm.a.s2en.uniform.base4 (type)(mask)rD, rC, rS.x
// The kext admits bindless sets only as its empty zero page (compat/adreno-ib-command.c register_field), so the uploaded
// copy of the code takes the non-bindless immediate form ir3 itself emits without bindless_fb_read_descriptor (ir3_cp
// folds its s2en immediates): isamm.a (type)(mask)rD, rC, s#0, t#K, and the draw writes T# K, the attachment's view
// (patch_fb_read_sysmem: fdl6_view_init of the surface's level, identity swizzle). K follows the application's T#/S#
// (max(ntex, nsamp)), one per colour read in ascending order; ir3 counts one num_samp per read, so K < num_samp and
// NTEX = NSAMP = num_samp load it (S#0 below num_samp: isamm does not filter). The alias.tex entries of rS stay in the
// table unread. Any other bindless instruction, or a read in another shape, is refused.
typedef struct { uint32_t count; struct { uint32_t attachment, slot; } read[8]; } AdrenoFBReads;
#define ADRENO_BITS(w, lo, hi) ((uint32_t)(((w) >> (lo)) & ((1ull << ((hi) - (lo) + 1)) - 1)))
static AdrenoFBReads AdrenoRewriteFramebufferReads(NSDictionary *fs, NSMutableData *code) {
    AdrenoFBReads fb;
    memset(&fb, 0, sizeof fb);
    if (!PInt(fs, @"fb_read")) return fb;
    NSDictionary *info = PDict(fs, @"info"), *stats = PDict(PDict(PDict(fs, @"sidecar"), @"ir3"), @"stats");
    const uint64_t size = PU(info, @"size"), data = PU(info, @"constant_data_offset"), end = data ? data : size;
    if (size != code.length || end > size || end % 8)
        AdrenoDrawRefuse(@"framebuffer fetch: code of %llu bytes, constants at %llu", size, data);
    uint32_t bound = 0;
    for (NSDictionary *b in Bindings(fs, @"fb_fetch")) if (BoundOrUsed(b)) bound |= 1u << PInt(b, @"metal_index");
    uint8_t *bytes = code.mutableBytes;
    const NSUInteger count = (NSUInteger)(end / 8);
    NSUInteger at[64];
    uint32_t colourOf[64], colours = 0, reads = 0;
    for (NSUInteger i = 0; i < count; i++) {
        uint64_t w;
        memcpy(&w, bytes + 8 * i, 8);
        if (w >> 61 != 5 || !ADRENO_BITS(w, 51, 51)) continue;                       // cat5, s2en or bindless
        const uint32_t mode = ADRENO_BITS(w, 29, 31), opc = ADRENO_BITS(w, 54, 58);
        const uint32_t set = ADRENO_BITS(w, 19, 20) * 2 | ADRENO_BITS(w, 47, 47), src3 = ADRENO_BITS(w, 21, 28);
        if (mode == 0 || mode == 4) continue;                                         // CAT5_UNIFORM/NONUNIFORM: not bindless
        if (opc != 0x2 || mode != 5 || set != ADRENO_FB_SET)                          // isamm, CAT5_BINDLESS_UNIFORM, base 4
            AdrenoDrawRefuse(@"framebuffer fetch: bindless texture instruction %lu (opcode %#x, descriptor mode %u, set %u) "
                             @"is not the compiler's framebuffer read", (unsigned long)i, opc, mode, set);
        // The alias.tex group directly before it (cat7 alias, scope tex): rS = immediate 55 + n, rS + 1 = immediate 0.
        BOOL seenTex = NO, seenSamp = NO, texImm = NO, sampImm = NO;
        uint32_t texValue = 0, sampValue = 1;
        for (NSUInteger j = i; j-- > 0;) {
            uint64_t a;
            memcpy(&a, bytes + 8 * j, 8);
            if (a >> 61 != 7 || ADRENO_BITS(a, 55, 58) != 0x8 || (ADRENO_BITS(a, 49, 49) << 1 | ADRENO_BITS(a, 47, 47)) != 0) break;
            const uint32_t dst = ADRENO_BITS(a, 32, 39);
            const BOOL imm32 = ADRENO_BITS(a, 51, 52) == 2 && ADRENO_BITS(a, 50, 50) == 1;
            if (dst == src3 && !seenTex) { seenTex = YES; texImm = imm32; texValue = ADRENO_BITS(a, 0, 31); }
            if (dst == src3 + 1 && !seenSamp) { seenSamp = YES; sampImm = imm32; sampValue = ADRENO_BITS(a, 0, 31); }
        }
        if (!texImm || !sampImm || sampValue || texValue < ADRENO_FB_DESCRIPTOR || texValue >= ADRENO_FB_DESCRIPTOR + 8)
            AdrenoDrawRefuse(@"framebuffer fetch: the read at instruction %lu takes its descriptor from r%u.%c, which no alias.tex "
                             @"immediate %d..%d (sampler 0) sets", (unsigned long)i, src3 >> 2, "xyzw"[src3 & 3],
                             ADRENO_FB_DESCRIPTOR, ADRENO_FB_DESCRIPTOR + 7);
        const uint32_t colour = texValue - ADRENO_FB_DESCRIPTOR;
        if (!(bound & (1u << colour)))
            AdrenoDrawRefuse(@"framebuffer fetch: the read at instruction %lu names colour %u, which has no fb_fetch binding",
                             (unsigned long)i, colour);
        if (reads >= 64) AdrenoDrawRefuse(@"framebuffer fetch: more than 64 reads");
        at[reads] = i; colourOf[reads++] = colour;
        colours |= 1u << colour;
    }
    if (!reads) AdrenoDrawRefuse(@"framebuffer fetch: the compiler reports a framebuffer read, the code has none");
    const NSInteger first = MAX(PInt(stats, @"ntex"), PInt(stats, @"nsamp"));
    const uint64_t numSamp = PU(fs, @"num_samp");
    uint32_t slotOf[8] = {0};
    for (uint32_t c = 0; c < 8; c++) {
        if (!(colours & (1u << c))) continue;
        const NSInteger slot = first + (NSInteger)fb.count;
        if (first < 0 || (uint64_t)slot >= numSamp || slot >= (NSInteger)ADRENO_DRAW_TEXTURE_SLOTS)
            AdrenoDrawRefuse(@"framebuffer fetch of colour %u needs T# %ld, outside the %llu ir3 counts", c, (long)slot, numSamp);
        fb.read[fb.count].attachment = c;
        fb.read[fb.count++].slot = slotOf[c] = (uint32_t)slot;
    }
    for (uint32_t k = 0; k < reads; k++) {
        uint64_t w;
        memcpy(&w, bytes + 8 * at[k], 8);
        // S2EN_BINDLESS (51), BASE_LO (47) and BASE_HI (19..20) cleared; SRC3/DESC_MODE (21..31) become SAMP 0, TEX K.
        w = (w & ~((1ull << 51) | (1ull << 47) | (3ull << 19) | (0x7ffull << 21))) | ((uint64_t)slotOf[colourOf[k]] << 25);
        memcpy(bytes + 8 * at[k], &w, 8);
    }
    return fb;
}
