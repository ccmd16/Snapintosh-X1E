// SPDX-License-Identifier: MIT
// Draw encoding: the rest of AdrenoRenderPass's @implementation (pipeline checks, the per-draw section, draws,
// -finish) and the UBO mirror's pass hooks.
// Part of AdrenoDrawCommands.m's translation unit, #included there in order; never compiled on its own.

- (AdrenoDrawProgram *)programForPipeline:(id<MTLRenderPipelineState>)pipeline {
    // The checks below depend only on the pipeline and this pass: a pipeline already accepted here is accepted again.
    if (pipeline && pipeline == _lastPipeline) return _lastProgram;
    AdrenoDrawProgram *program = [self adrenoCheckedProgramForPipeline:pipeline];
    _lastPipeline = pipeline; _lastProgram = program;
    return program;
}
- (AdrenoDrawProgram *)adrenoCheckedProgramForPipeline:(id<MTLRenderPipelineState>)pipeline {
    if (![(id)pipeline respondsToSelector:@selector(adrenoDrawProgram)] || [(id)pipeline device] != _device)
        AdrenoDrawRefuse(@"the render pipeline state does not belong to this Adreno device");
    AdrenoDrawProgram *program = [(AdrenoRenderPipelineState *)pipeline adrenoDrawProgram];
    if (program->_fixed.color[0] != _target.pixelFormat)
        AdrenoDrawRefuse(@"the pipeline's colour format %lu differs from the attachment's %lu",
                         (unsigned long)program->_fixed.color[0], (unsigned long)_target.pixelFormat);
    for (NSUInteger n = 1; n < 8; n++) {
        MTLPixelFormat want = n < _mrtCount ? _mrt[n].texture.pixelFormat : MTLPixelFormatInvalid;
        if (program->_fixed.color[n] != want)
            AdrenoDrawRefuse(@"the pipeline's colour format %lu for attachment %lu differs from the pass's %lu",
                             (unsigned long)program->_fixed.color[n], (unsigned long)n, (unsigned long)want);
    }
    return program;
}

// One draw: RD.build_ib's draw section (fd6_draw_vbo: vertex params, non-group state, the draw-state groups
// inline in group order, the driver constant loads, CP_DRAW_INDX_OFFSET).
- (void)emitDraw:(MTLPrimitiveType)type count:(NSUInteger)count instances:(NSUInteger)instances
     vertexStart:(NSUInteger)vertexStart indexBuffer:(id<MTLBuffer>)indexBuffer indexOffset:(NSUInteger)indexOffset
         index32:(BOOL)index32 bindings:(const AdrenoDrawBindings *)b {
    if (_finished) AdrenoDrawBug(@"draw after the pass ended");
    [self adrenoEnsureHeadroom];      // a no-op when adrenoDropRefusedDraw: already made room
    if (!b->pipeline) AdrenoDrawRefuse(@"no render pipeline state is set");
    AdrenoDrawProgram *program = [self programForPipeline:b->pipeline];
    NSDictionary *vs = program.vertexProgram, *fs = program.fragmentProgram;
    const AdrenoFixedState *fixed = &program->_fixed;
    uint64_t primType;
    BOOL strip = NO;
    switch (type) {
        case MTLPrimitiveTypePoint: primType = E(DI_PT_POINTLIST); break;           // fd6_screen.cc primtypes[]
        case MTLPrimitiveTypeTriangle: primType = E(DI_PT_TRILIST); break;
        case MTLPrimitiveTypeTriangleStrip: primType = E(DI_PT_TRISTRIP); strip = YES; break;
        // v80 (WindowServer). One-pixel lines: GRAS_SU_CNTL's LINEHALFWIDTH 0.5 and Bresenham LINE_MODE below; the kext
        // validator admits both. Indexed line strips restart like triangle strips (Metal always restarts strips).
        case MTLPrimitiveTypeLine: primType = E(DI_PT_LINELIST); break;
        case MTLPrimitiveTypeLineStrip: primType = E(DI_PT_LINESTRIP); strip = YES; break;
        default: AdrenoDrawRefuse(@"primitive type %lu is not supported yet", (unsigned long)type);
    }
    if (b->cullMode != MTLCullModeNone) AdrenoDrawRefuse(@"culling is not supported yet");
    if (b->fillMode != MTLTriangleFillModeFill) AdrenoDrawRefuse(@"line fill mode is not supported yet");
    if (b->depthClipMode != MTLDepthClipModeClip) AdrenoDrawRefuse(@"depth clamping is not supported yet");
    if (b->depthBias != 0 || b->depthSlopeScale != 0 || b->depthBiasClamp != 0) AdrenoDrawRefuse(@"depth bias is not supported yet");
    if (b->visibilityMode != MTLVisibilityResultModeDisabled) AdrenoDrawRefuse(@"visibility results are not supported yet");
    if (count > UINT32_MAX || instances > UINT32_MAX || vertexStart > UINT32_MAX) AdrenoDrawRefuse(@"draw counts exceed 32 bits");
    // Viewport (BINDING-ABI 4.3: Metal NDC y up, z in [0, 1]) and its scissor, clamped to the target.
    const double W = _width, H = _height;
    MTLViewport vp = b->viewportSet ? b->viewport : (MTLViewport){0, 0, W, H, 0, 1};
    if (!(vp.width > 0) || !(vp.height > 0) || !isfinite(vp.originX) || !isfinite(vp.originY) ||
        !isfinite(vp.width) || !isfinite(vp.height) || !isfinite(vp.znear) || !isfinite(vp.zfar))
        AdrenoDrawRefuse(@"viewport must have a positive finite size");
    double xs = vp.width / 2, xo = vp.originX + vp.width / 2, ys = -vp.height / 2, yo = vp.originY + vp.height / 2;
    double zs = vp.zfar - vp.znear, zo = vp.znear;
    int64_t vx0 = (int64_t)fmax(0, floor(vp.originX)), vy0 = (int64_t)fmax(0, floor(vp.originY));
    int64_t vx1 = (int64_t)fmin(W, ceil(vp.originX + vp.width)), vy1 = (int64_t)fmin(H, ceil(vp.originY + vp.height));
    MTLScissorRect sc = b->scissorSet ? b->scissor : (MTLScissorRect){0, 0, _width, _height};
    NSUInteger sx1 = MIN((NSUInteger)_width, sc.x + sc.width), sy1 = MIN((NSUInteger)_height, sc.y + sc.height);
    if (vx1 <= vx0 || vy1 <= vy0 || sc.x >= sx1 || sc.y >= sy1) return;      // nothing inside the target
    AdrenoCS *cs = _cs;
    AdrenoRegs r;
    const AdrenoFBReads *fb = &program->_fb;
    for (uint32_t k = 0; k < fb->count; k++)
        if (fb->read[k].attachment >= _mrtCount)
            AdrenoDrawRefuse(@"framebuffer fetch of colour %u, which the render pass does not attach (%lu attachments)",
                             fb->read[k].attachment, (unsigned long)_mrtCount);
    // The framebuffer-fetch barrier: this draw's fragments read what the clear or an earlier draw of the pass wrote
    // through CCU. Gallium's PIPE_TEXTURE_BARRIER_FRAMEBUFFER (fd6_texture_barrier: CCU colour clean, cache clean and
    // invalidate, wait for idle; CP_WAIT_FOR_ME is not an IB packet the kext admits) and turnip's sysmem colour-write ->
    // fragment-read barrier (CCU_CLEAN_COLOR, CACHE_INVALIDATE, WFI). Overlapping primitives of the draw itself are
    // ordered by SINGLE_PRIM_MODE below. A pass's first draw reads what the previous pass stored, which that pass's
    // finish and this pass's restore already flushed and invalidated.
    if (fb->count && (_clear || _anyMrtClear || _draws))
        emit_flushes(cs, (AdrenoFlushes){.ccuColor = YES, .cache = YES, .invCache = YES, .invCche = YES, .wfi = YES});
    const BOOL indexed = indexBuffer != nil;
    const BOOL restart = indexed && strip;       // Metal: primitive restart is always on for indexed strips
    // fd6_draw_vbo vertex params
    regs_reset(&r);
    REG32(&r, VFD_INDEX_OFFSET, 0, indexed ? 0 : vertexStart);
    REG32(&r, VFD_INSTANCE_START_OFFSET, 0, 0);
    REG32(&r, PC_RESTART_INDEX, 0, AF(PC_RESTART_INDEX, VALUE, restart && !index32 ? 0xFFFFu : 0xFFFFFFFFu));
    cs_crb(cs, &r);
    // fd6_emit_non_group
    regs_reset(&r);
    REG32(&r, RB_STENCIL_REF_CNTL, 0, AF(RB_STENCIL_REF_CNTL, REF, _stencilFront & 0xFF) |
          AF(RB_STENCIL_REF_CNTL, BFREF, _stencilBack & 0xFF));
    REG32(&r, GRAS_CL_VIEWPORT_XOFFSET, 0, AdrenoF32(xo));
    REG32(&r, GRAS_CL_VIEWPORT_XSCALE, 0, AdrenoF32(xs));
    REG32(&r, GRAS_CL_VIEWPORT_YOFFSET, 0, AdrenoF32(yo));
    REG32(&r, GRAS_CL_VIEWPORT_YSCALE, 0, AdrenoF32(ys));
    REG32(&r, GRAS_CL_VIEWPORT_ZOFFSET, 0, AdrenoF32(zo));
    REG32(&r, GRAS_CL_VIEWPORT_ZSCALE, 0, AdrenoF32(zs));
    REG32(&r, GRAS_SC_VIEWPORT_SCISSOR_TL, 0, AF(GRAS_SC_VIEWPORT_SCISSOR_TL, X, vx0) | AF(GRAS_SC_VIEWPORT_SCISSOR_TL, Y, vy0));
    REG32(&r, GRAS_SC_VIEWPORT_SCISSOR_BR, 0, AF(GRAS_SC_VIEWPORT_SCISSOR_BR, X, vx1 - 1) | AF(GRAS_SC_VIEWPORT_SCISSOR_BR, Y, vy1 - 1));
    REG32(&r, GRAS_CL_GUARDBAND_CLIP_ADJ, 0, AF(GRAS_CL_GUARDBAND_CLIP_ADJ, HORZ, AdrenoGuardband(xo, xs)) |
          AF(GRAS_CL_GUARDBAND_CLIP_ADJ, VERT, AdrenoGuardband(yo, ys)));
    cs_crb(cs, &r);
    AdrenoDrawPlan *plan = AdrenoDrawPlanOf(program);   // nil: this program's draws read its export (the path below)
    uint32_t mrt;
    if (plan) {
        cs_replay(cs, plan->_progWords, plan->_progRelocs, plan->_progResources);  // PROG_CONFIG .. PROG_INTERP
        mrt = plan->_mrt;
    } else {
        AdrenoAddr vsCode = AdrenoResourceAddr(program.vertexCodeBuffer, 0, program.vertexCodeBuffer.length,
                                               ADRENO_IB_ACCESS_READ, ADRENO_IB_ALIGN_LOG2_SHADER, @"vertex code");
        AdrenoAddr fsCode = AdrenoResourceAddr(program.fragmentCodeBuffer, 0, program.fragmentCodeBuffer.length,
                                               ADRENO_IB_ACCESS_READ, ADRENO_IB_ALIGN_LOG2_SHADER, @"fragment code");
        // B.texture_counts: NTEX = NSAMP = num_samp (0: the variant checks refuse texture state in this wave)
        uint64_t ntex = PU(fs, @"num_samp"), nsamp = ntex;
        BOOL pixlod = PInt(fs, @"need_pixlod") != 0;
        emit_program_config(cs, vs, fs, ntex, nsamp, fb->count != 0);                 // PROG_CONFIG
        emit_shader_regs(cs, vs, YES, vsCode, pixlod);                                // PROG
        emit_shader_regs(cs, fs, NO, fsCode, pixlod);
        mrt = emit_program_linkage(cs, vs, fs, program.linkage);
        emit_interp_regs(cs, vs, fs);                                                 // PROG_INTERP
    }
    const uint32_t nr = (uint32_t)_mrtCount;                                          // PROG_FB_RAST
    const uint32_t comps = (uint32_t)(mrt & ((nr >= 8 ? 0 : (UINT64_C(1) << (4 * nr))) - 1));
    regs_reset(&r);
    const BOOL writesZ = plan ? plan->_writesZ : Valid(POutputRegid(fs, FRAG_RESULT_DEPTH));
    const BOOL writesStencil = plan ? plan->_writesStencil : Valid(POutputRegid(fs, FRAG_RESULT_STENCIL));
    REG32(&r, RB_PS_OUTPUT_CNTL, 0, AF(RB_PS_OUTPUT_CNTL, FRAG_WRITES_Z, writesZ) |
          AF(RB_PS_OUTPUT_CNTL, FRAG_WRITES_STENCILREF, writesStencil));
    REG32(&r, RB_PS_MRT_CNTL, 0, AF(RB_PS_MRT_CNTL, MRT, nr));
    REG32(&r, SP_PS_MRT_CNTL, 0, AF(SP_PS_MRT_CNTL, MRT, nr));
    REG32(&r, SP_PS_OUTPUT_MASK, 0, comps);
    REG32(&r, RB_PS_OUTPUT_MASK, 0, comps);
    cs_crb(cs, &r);
    regs_reset(&r);                                                                   // LRZ
    REG32(&r, GRAS_LRZ_CNTL, 0, 0);
    REG32(&r, RB_LRZ_CNTL, 0, 0);
    REG32(&r, RB_DEPTH_PLANE_CNTL, 0, AF(RB_DEPTH_PLANE_CNTL, Z_MODE, E(A6XX_LATE_Z)));
    REG32(&r, GRAS_SU_DEPTH_PLANE_CNTL, 0, AF(GRAS_SU_DEPTH_PLANE_CNTL, Z_MODE, E(A6XX_LATE_Z)));
    cs_crb(cs, &r);
    // VTXSTATE, VBO: one VFD fetch per VS generic input from one vertex buffer (RD programs VFD buffer 0)
    NSArray<NSNumber *> *attributes = plan ? nil : AdrenoVertexAttributes(vs);
    const NSUInteger attributeCount = plan ? plan->_attributeCount : attributes.count;
    if (attributeCount) {
        if (!fixed->vertexDescriptor) AdrenoDrawRefuse(@"the vertex function reads attributes but the pipeline has no vertex descriptor");
        NSUInteger bufferIndex = NSUIntegerMax;
        regs_reset(&r);
        for (NSUInteger i = 0; i < attributeCount; i++) {
            NSUInteger a = plan ? plan->_attributes[i] : attributes[i].unsignedIntegerValue;
            if (a >= 31 || fixed->attribute[a].format == MTLVertexFormatInvalid)
                AdrenoDrawRefuse(@"the vertex function reads attribute %lu, the vertex descriptor has none", (unsigned long)a);
            if (bufferIndex != NSUIntegerMax && fixed->attribute[a].bufferIndex != bufferIndex)
                AdrenoDrawRefuse(@"attributes from more than one vertex buffer are not supported yet");
            bufferIndex = fixed->attribute[a].bufferIndex;
            REG32(&r, VFD_FETCH_INSTR_INSTR, i, AF(VFD_FETCH_INSTR_INSTR, IDX, 0) |
                  AF(VFD_FETCH_INSTR_INSTR, OFFSET, fixed->attribute[a].offset) |
                  AF(VFD_FETCH_INSTR_INSTR, FORMAT, AdrenoVertexFormat(fixed->attribute[a].format)) |
                  AF(VFD_FETCH_INSTR_INSTR, SWAP, E(WZYX)) | AF(VFD_FETCH_INSTR_INSTR, UNK30, 1) | AF(VFD_FETCH_INSTR_INSTR, FLOAT, 1));
            REG32(&r, VFD_FETCH_INSTR_STEP_RATE, i, AF(VFD_FETCH_INSTR_STEP_RATE, VALUE, 1));
        }
        if (bufferIndex >= ADRENO_DRAW_BUFFER_SLOTS) AdrenoDrawRefuse(@"vertex buffer index %lu", (unsigned long)bufferIndex);
        if (fixed->layout[bufferIndex].step != MTLVertexStepFunctionPerVertex || fixed->layout[bufferIndex].rate != 1 ||
            !fixed->layout[bufferIndex].stride)
            AdrenoDrawRefuse(@"only per-vertex vertex buffers with a stride are supported yet");
        REG32(&r, VFD_VERTEX_BUFFER_STRIDE, 0, AF(VFD_VERTEX_BUFFER_STRIDE, VALUE, fixed->layout[bufferIndex].stride));
        cs_crb(cs, &r);
        uint64_t bytes = 0;
        AdrenoAddr vbo = AdrenoBindingAddr(cs, &b->vertex[bufferIndex], 1, ADRENO_IB_ACCESS_READ, ADRENO_IB_ALIGN_LOG2_VERTEX,
                                           UINT32_MAX, &bytes, AdrenoSlotName(AdrenoSlotVertexBuffer, (NSInteger)bufferIndex));
        regs_reset(&r);
        REGADDR(&r, VFD_VERTEX_BUFFER_BASE, 0, 0, vbo);
        REG32(&r, VFD_VERTEX_BUFFER_SIZE, 0, AF(VFD_VERTEX_BUFFER_SIZE, VALUE, bytes));
        cs_crb(cs, &r);
    }
#if ADRENO_UBO_MIRROR
    // U1(a): a program that may store can write any buffer it binds: this draw and the rest of the pass copy their
    // unaligned constants in the pass, and the table is emptied when the pass ends.
    if (program->_mayStore) _mirrorOff = YES;
    const AdrenoMirrorContext mirrorContext = {_mirrors, self, _mirrorCopies, _mirrorArenas, _mirrorOff};
    const AdrenoMirrorContext *mc = &mirrorContext;
#endif
    if (plan) {                                                                        // CONST
        emit_app_ubos_planned(cs, &plan->_vs, YES, b->vertex, _device MIRROR_ARG(mc));
        emit_app_ubos_planned(cs, &plan->_fs, NO, b->fragment, _device MIRROR_ARG(mc));
        emit_fragment_textures_planned(cs, &plan->_textures, _device, _fragmentTextures, _fragmentSamplers, fb, _views,
                                       _mrtCount);                                     // FS_TEX
    } else {
        emit_app_ubos(cs, vs, YES, b->vertex, _device MIRROR_ARG(mc));
        emit_app_ubos(cs, fs, NO, b->fragment, _device MIRROR_ARG(mc));
        emit_fragment_textures(cs, fs, _device, _fragmentTextures, _fragmentSamplers, fb, _views, _mrtCount);
    }
    regs_reset(&r);                                                                   // RASTERIZER
    REG32(&r, GRAS_CL_CNTL, 0, AF(GRAS_CL_CNTL, Z_CLAMP_ENABLE, 1) | AF(GRAS_CL_CNTL, ZERO_GB_SCALE_Z, 1) |
          AF(GRAS_CL_CNTL, VP_CLIP_CODE_IGNORE, 1));
    REG32(&r, GRAS_SU_CNTL, 0, AF(GRAS_SU_CNTL, FRONT_CW, b->winding == MTLWindingClockwise) |
          AFIX(GRAS_SU_CNTL, LINEHALFWIDTH, 2, 0.5) | AF(GRAS_SU_CNTL, LINE_MODE, E(BRESENHAM)));
    // fd6_rasterizer.cc: a per-vertex point size is clamped to [MIN, MAX] (gallium: 0 for sprites .. 4092), here
    // Metal's measured range; without one, MIN = MAX = GRAS_SU_POINT_SIZE = 1 pixel.
    const BOOL pointSize = plan ? plan->_pointSize : Valid(POutputRegid(vs, VARYING_SLOT_PSIZ));
    REG32(&r, GRAS_SU_POINT_MINMAX, 0, AFIX(GRAS_SU_POINT_MINMAX, MIN, 4, pointSize ? ADRENO_POINT_SIZE_MIN : 1.0) |
          AFIX(GRAS_SU_POINT_MINMAX, MAX, 4, pointSize ? ADRENO_POINT_SIZE_MAX : 1.0));
    REG32(&r, GRAS_SU_POINT_SIZE, 0, AFIX(GRAS_SU_POINT_SIZE, VALUE, 4, 1.0));
    REG32(&r, GRAS_SU_POLY_OFFSET_SCALE, 0, AdrenoF32(0.0));
    REG32(&r, GRAS_SU_POLY_OFFSET_OFFSET, 0, AdrenoF32(0.0));
    REG32(&r, GRAS_SU_POLY_OFFSET_OFFSET_CLAMP, 0, AdrenoF32(0.0));
    REG32(&r, PC_CNTL, 0, AF(PC_CNTL, PRIMITIVE_RESTART, restart) | AF(PC_CNTL, PROVOKING_VTX_LAST, 0));
    REG32(&r, VPC_PC_CNTL, 0, AF(VPC_PC_CNTL, PRIMITIVE_RESTART, restart) | AF(VPC_PC_CNTL, PROVOKING_VTX_LAST, 0));
    REG32(&r, VPC_RAST_CNTL, 0, AF(VPC_RAST_CNTL, MODE, E(POLYMODE6_TRIANGLES)));
    REG32(&r, PC_DGEN_RAST_CNTL, 0, AF(PC_DGEN_RAST_CNTL, MODE, E(POLYMODE6_TRIANGLES)));
#if !(defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX)
    REG32(&r, GRAS_RAST_CNTL, 0, AF(GRAS_RAST_CNTL, MODE, E(POLYMODE6_TRIANGLES)));
#endif
    REG32(&r, VPC_PS_RAST_CNTL, 0, AF(VPC_PS_RAST_CNTL, MODE, E(POLYMODE6_TRIANGLES)));
    // GRAS has per-viewport bounds on both targets. A7xx has one shared RB pair.
    for (unsigned i = 0; i < A8XX_REG_GRAS_CL_VIEWPORT_ZCLAMP_MIN__ARRAY_COUNT; i++) {
        REG32(&r, GRAS_CL_VIEWPORT_ZCLAMP_MIN, i, AdrenoF32(0.0));
        REG32(&r, GRAS_CL_VIEWPORT_ZCLAMP_MAX, i, AdrenoF32(1.0));
#if !(defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX)
        REG32(&r, RB_VIEWPORT_ZCLAMP_MIN_REG, i, AdrenoF32(0.0));
        REG32(&r, RB_VIEWPORT_ZCLAMP_MAX_REG, i, AdrenoF32(1.0));
#endif
    }
#if defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX
    REG32(&r, RB_VIEWPORT_ZCLAMP_MIN, 0, AdrenoF32(0.0));
    REG32(&r, RB_VIEWPORT_ZCLAMP_MAX, 0, AdrenoF32(1.0));
#endif
    cs_crb(cs, &r);
    // ZSA: fd6_zsa_state_create<A8XX> for the bound MTLDepthStencilState. Metal tests only attached aspects: without a
    // depth attachment depth is off, without a stencil attachment stencil is off; compare Always with no write (depth)
    // or Always with Keep everywhere (stencil, both faces) has no effect and stays off, as in the default state.
    MTLDepthStencilDescriptor *ds = _depthStencil ? [(id)_depthStencil adrenoDepthStencilDescriptor] : nil;
    BOOL zTest = NO, zWrite = NO, sOn = NO;
    uint64_t zfunc = E(FUNC_NEVER), stencilCntl = 0, stencilMask = 0, stencilWrite = 0;
    if (_depthAttached && ds && (ds.depthCompareFunction != MTLCompareFunctionAlways || ds.depthWriteEnabled)) {
        zTest = YES; zWrite = ds.depthWriteEnabled; zfunc = AdrenoCompareFunc(ds.depthCompareFunction);
    }
    if (_stencilAttached && ds) {
        MTLStencilDescriptor *f = ds.frontFaceStencil ?: [MTLStencilDescriptor new];
        MTLStencilDescriptor *k = ds.backFaceStencil ?: [MTLStencilDescriptor new];
        for (MTLStencilDescriptor *x in @[f, k])
            if (x.stencilCompareFunction != MTLCompareFunctionAlways || x.stencilFailureOperation != MTLStencilOperationKeep ||
                x.depthFailureOperation != MTLStencilOperationKeep || x.depthStencilPassOperation != MTLStencilOperationKeep)
                sOn = YES;
        if (sOn) {
            stencilCntl = AF(RB_STENCIL_CNTL, STENCIL_ENABLE, 1) | AF(RB_STENCIL_CNTL, STENCIL_ENABLE_BF, 1) |
                          AF(RB_STENCIL_CNTL, STENCIL_READ, 1) |
                          AF(RB_STENCIL_CNTL, FUNC, AdrenoCompareFunc(f.stencilCompareFunction)) |
                          AF(RB_STENCIL_CNTL, FAIL, AdrenoStencilOp(f.stencilFailureOperation)) |
                          AF(RB_STENCIL_CNTL, ZPASS, AdrenoStencilOp(f.depthStencilPassOperation)) |
                          AF(RB_STENCIL_CNTL, ZFAIL, AdrenoStencilOp(f.depthFailureOperation)) |
                          AF(RB_STENCIL_CNTL, FUNC_BF, AdrenoCompareFunc(k.stencilCompareFunction)) |
                          AF(RB_STENCIL_CNTL, FAIL_BF, AdrenoStencilOp(k.stencilFailureOperation)) |
                          AF(RB_STENCIL_CNTL, ZPASS_BF, AdrenoStencilOp(k.depthStencilPassOperation)) |
                          AF(RB_STENCIL_CNTL, ZFAIL_BF, AdrenoStencilOp(k.depthFailureOperation));
            stencilMask = AF(RB_STENCIL_MASK, MASK, f.readMask & 0xFF) | AF(RB_STENCIL_MASK, BFMASK, k.readMask & 0xFF);
            stencilWrite = AF(RB_STENCIL_WRITE_MASK, WRMASK, f.writeMask & 0xFF) |
                           AF(RB_STENCIL_WRITE_MASK, BFWRMASK, k.writeMask & 0xFF);
        }
    }
    regs_reset(&r);                                                                   // ZSA
    REG32(&r, RB_ALPHA_TEST_CNTL, 0, AF(RB_ALPHA_TEST_CNTL, ALPHA_TEST_FUNC, E(FUNC_NEVER)));
#if !(defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX)
    REG32(&r, SP_ALPHA_TEST_CNTL, 0, 0);
#endif
    REG32(&r, RB_STENCIL_CNTL, 0, stencilCntl);
    REG32(&r, GRAS_SU_STENCIL_CNTL, 0, AF(GRAS_SU_STENCIL_CNTL, STENCIL_ENABLE, sOn));
    REG32(&r, RB_STENCIL_MASK, 0, stencilMask);
    REG32(&r, RB_STENCIL_WRITE_MASK, 0, stencilWrite);
    REG32(&r, RB_DEPTH_CNTL, 0, AF(RB_DEPTH_CNTL, Z_TEST_ENABLE, zTest) | AF(RB_DEPTH_CNTL, Z_WRITE_ENABLE, zWrite) |
          AF(RB_DEPTH_CNTL, ZFUNC, zfunc) | AF(RB_DEPTH_CNTL, Z_CLAMP_ENABLE, 1) | AF(RB_DEPTH_CNTL, Z_READ_ENABLE, zTest) |
          AF(RB_DEPTH_CNTL, O_DEPTH_01_CLAMP_EN, 1));
    REG32(&r, GRAS_SU_DEPTH_CNTL, 0, AF(GRAS_SU_DEPTH_CNTL, Z_TEST_ENABLE, zTest));
    REG32(&r, RB_DEPTH_BOUND_MIN, 0, AdrenoF32(0.0));
    REG32(&r, RB_DEPTH_BOUND_MAX, 0, AdrenoF32(1.0));
    cs_crb(cs, &r);
    // BLEND: Metal's per-attachment state (RD.effective_blend, native attachments; fd6_blend_state_create for MRTs)
    regs_reset(&r);
    uint64_t blendMask = 0;
    for (NSUInteger n = 0; n < _mrtCount; n++) {
        // F2: Metal does not blend integer attachments (Gallium and Turnip force it off): never read the destination.
        const BOOL on = fixed->blend[n] && !(n ? _mrt[n].format.integer : _format.integer);
        const uint64_t mask = AdrenoComponentMask(fixed->writeMask[n]);
        uint64_t factors = on
            ? AF(RB_MRT_BLEND_CONTROL, RGB_SRC_FACTOR, AdrenoBlendFactor(fixed->srcRGB[n])) |
              AF(RB_MRT_BLEND_CONTROL, RGB_BLEND_OPCODE, AdrenoBlendOp(fixed->rgbOp[n])) |
              AF(RB_MRT_BLEND_CONTROL, RGB_DEST_FACTOR, AdrenoBlendFactor(fixed->dstRGB[n])) |
              AF(RB_MRT_BLEND_CONTROL, ALPHA_SRC_FACTOR, AdrenoBlendFactor(fixed->srcAlpha[n])) |
              AF(RB_MRT_BLEND_CONTROL, ALPHA_BLEND_OPCODE, AdrenoBlendOp(fixed->alphaOp[n])) |
              AF(RB_MRT_BLEND_CONTROL, ALPHA_DEST_FACTOR, AdrenoBlendFactor(fixed->dstAlpha[n]))
            : AF(RB_MRT_BLEND_CONTROL, RGB_SRC_FACTOR, E(FACTOR_ZERO)) | AF(RB_MRT_BLEND_CONTROL, RGB_BLEND_OPCODE, E(BLEND_DST_PLUS_SRC)) |
              AF(RB_MRT_BLEND_CONTROL, RGB_DEST_FACTOR, E(FACTOR_ZERO)) | AF(RB_MRT_BLEND_CONTROL, ALPHA_SRC_FACTOR, E(FACTOR_ZERO)) |
              AF(RB_MRT_BLEND_CONTROL, ALPHA_BLEND_OPCODE, E(BLEND_DST_PLUS_SRC)) | AF(RB_MRT_BLEND_CONTROL, ALPHA_DEST_FACTOR, E(FACTOR_ZERO));
        REG32(&r, RB_MRT_BLEND_CONTROL, n, factors);
        REG32(&r, RB_MRT_CONTROL, n, AF(RB_MRT_CONTROL, COLOR_BLEND_EN, on) | AF(RB_MRT_CONTROL, ALPHA_BLEND_EN, on) |
              AF(RB_MRT_CONTROL, ROP_CODE, E(ROP_COPY)) | AF(RB_MRT_CONTROL, COMPONENT_ENABLE, mask));
#if !(defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX)
        REG32(&r, SP_MRT_BLEND_CNTL_REG, n, AF(SP_MRT_BLEND_CNTL_REG, COLOR_BLEND_EN, on) |
              AF(SP_MRT_BLEND_CNTL_REG, ALPHA_BLEND_EN, on) | AF(SP_MRT_BLEND_CNTL_REG, COMPONENT_WRITE_MASK, mask));
#endif
        if (on) blendMask |= UINT64_C(1) << n;
    }
    const uint64_t independent = _mrtCount > 1 ? 1 : 0;
    REG32(&r, RB_DITHER_CNTL, 0, 0);
    REG32(&r, SP_BLEND_CNTL, 0, AF(SP_BLEND_CNTL, ENABLE_BLEND, blendMask) | AF(SP_BLEND_CNTL, INDEPENDENT_BLEND_EN, independent));
    REG32(&r, RB_BLEND_CNTL, 0, AF(RB_BLEND_CNTL, BLEND_READS_DEST, blendMask) | AF(RB_BLEND_CNTL, INDEPENDENT_BLEND, independent) |
          AF(RB_BLEND_CNTL, SAMPLE_MASK, 0xFFFF));
    cs_crb(cs, &r);
    regs_reset(&r);                                                                   // SCISSOR
    REG32(&r, GRAS_SC_SCREEN_SCISSOR_TL, 0, AF(GRAS_SC_SCREEN_SCISSOR_TL, X, sc.x) | AF(GRAS_SC_SCREEN_SCISSOR_TL, Y, sc.y));
    REG32(&r, GRAS_SC_SCREEN_SCISSOR_BR, 0, AF(GRAS_SC_SCREEN_SCISSOR_BR, X, sx1 - 1) | AF(GRAS_SC_SCREEN_SCISSOR_BR, Y, sy1 - 1));
    cs_crb(cs, &r);
    regs_reset(&r);                                                                   // BLEND_COLOR
    REG32(&r, RB_BLEND_CONSTANT_RED_FP32, 0, AdrenoF32(b->blendColor[0]));
    REG32(&r, RB_BLEND_CONSTANT_GREEN_FP32, 0, AdrenoF32(b->blendColor[1]));
    REG32(&r, RB_BLEND_CONSTANT_BLUE_FP32, 0, AdrenoF32(b->blendColor[2]));
    REG32(&r, RB_BLEND_CONSTANT_ALPHA_FP32, 0, AdrenoF32(b->blendColor[3]));
    cs_crb(cs, &r);
    regs_reset(&r);                                                                   // SAMPLE_LOCATIONS
    REG32(&r, GRAS_SC_MSAA_SAMPLE_POS_CNTL, 0, 0);
    REG32(&r, RB_MSAA_SAMPLE_POS_CNTL, 0, 0);
    cs_crb(cs, &r);
    for (unsigned i = 0; i < 5; i++) {                                                // BINDLESS 0..4: the zero page
        regs_reset(&r);
        REG32(&r, SP_UPDATE_CNTL, 0, 0);
        REGADDR(&r, SP_GFX_BINDLESS_BASE_DESCRIPTOR, i,
                AF(SP_GFX_BINDLESS_BASE_DESCRIPTOR, DESC_SIZE, E(BINDLESS_DESCRIPTOR_64B)), AdrenoZeroAddr());
        cs_crb(cs, &r);
    }
    // PRIM_MODE_SYSMEM: build_prim_mode (fd6_emit.cc) / tu6_emit_prim_mode_sysmem: a fragment function that reads its
    // attachments in sysmem flushes per overlapping primitive (Metal's raster-order framebuffer fetch).
    regs_reset(&r);
    REG32(&r, GRAS_SC_CNTL, 0, AF(GRAS_SC_CNTL, SINGLE_PRIM_MODE, fb->count ? E(FLUSH_PER_OVERLAP_AND_OVERWRITE) : E(NO_FLUSH))
#if defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX
          | AF(GRAS_SC_CNTL, CCUSINGLECACHELINESIZE, 2)
#endif
          );
    cs_crb(cs, &r);
    if (plan) cs_replay(cs, plan->_tailWords, plan->_tailRelocs, plan->_tailResources);   // driver constant data
    else {
        emit_driver_ubos(cs, vs, YES, program.vertexCodeBuffer);
        emit_driver_ubos(cs, fs, NO, program.fragmentCodeBuffer);
    }
    uint32_t draw0 = PF(CP_DRAW_INDX_OFFSET_0, PRIM_TYPE, primType) |
                     PF(CP_DRAW_INDX_OFFSET_0, SOURCE_SELECT, indexed ? E(DI_SRC_SEL_DMA) : E(DI_SRC_SEL_AUTO_INDEX)) |
                     PF(CP_DRAW_INDX_OFFSET_0, VIS_CULL, E(USE_VISIBILITY)) |
                     PF(CP_DRAW_INDX_OFFSET_0, INDEX_SIZE, !indexed ? E(INDEX4_SIZE_8_BIT) :
                                                           index32 ? E(INDEX4_SIZE_32_BIT) : E(INDEX4_SIZE_16_BIT)) |
                     PF(CP_DRAW_INDX_OFFSET_0, PATCH_TYPE, E(TESS_QUADS));
    if (!indexed) {
        PKT7(cs, E(CP_DRAW_INDX_OFFSET), draw0, PF(CP_DRAW_INDX_OFFSET_1, NUM_INSTANCES, instances),
             PF(CP_DRAW_INDX_OFFSET_2, NUM_INDICES, count));
    } else {
        // fd6_draw.cc draw_emit<DRAW_DIRECT_OP_INDEXED>: FIRST_INDX, INDX_BASE (reg64), MAX_INDICES
        uint64_t available = indexBuffer.length > indexOffset ? indexBuffer.length - indexOffset : 0;
        const uint64_t indexBytes = index32 ? 4 : 2;
        uint64_t maxIndices = available / indexBytes;
        if (count > maxIndices) AdrenoDrawRefuse(@"%lu indices at offset %lu exceed the index buffer", (unsigned long)count, (unsigned long)indexOffset);
        AdrenoAddr indices = AdrenoResourceAddr(indexBuffer, indexOffset, indexBytes * maxIndices, ADRENO_IB_ACCESS_READ,
                                                index32 ? 2 : ADRENO_IB_ALIGN_LOG2_INDEX16, @"index buffer");
        uint64_t start = cs_dwords(cs);
        PKT7(cs, E(CP_DRAW_INDX_OFFSET), draw0, PF(CP_DRAW_INDX_OFFSET_1, NUM_INSTANCES, instances),
             PF(CP_DRAW_INDX_OFFSET_2, NUM_INDICES, count), PF(CP_DRAW_INDX_OFFSET_3, FIRST_INDX, 0), 0, 0,
             PF(A5XX_CP_DRAW_INDX_OFFSET_6, MAX_INDICES, maxIndices));
        cs_reloc(cs, ADRENO_SPACE_IB, start + 1 + A8XX_PKT_A5XX_CP_DRAW_INDX_OFFSET_INDX_BASE, ADRENO_SPACE_IB,
                 start + 2 + A8XX_PKT_A5XX_CP_DRAW_INDX_OFFSET_INDX_BASE, ADRENO_IB_HI_BITS_REG64, indices);
    }
    _draws++;
    _segmentDraws++;
    // A segment is one package; adrenoEnsureHeadroom opened a new one before this draw when this one was nearly full,
    // so this refuses only a single draw larger than an empty segment's room.
    if (cs_dwords(cs) + 64 > ADRENO_IB_MAX_DWORDS || cs->_data.length > ADRENO_IB_MAX_DATA ||
        cs->_relocs.length / sizeof(AdrenoRelocDraft) + 8 > ADRENO_IB_MAX_RELOCS)
        AdrenoDrawRefuse(@"a render pass larger than one IB package is not supported yet");
}

- (void)drawPrimitives:(MTLPrimitiveType)type vertexStart:(NSUInteger)start vertexCount:(NSUInteger)count
         instanceCount:(NSUInteger)instances bindings:(const AdrenoDrawBindings *)bindings {
    if (!count || !instances) return;
    [self emitDraw:type count:count instances:instances vertexStart:start indexBuffer:nil indexOffset:0 index32:NO
          bindings:bindings];
}
- (void)drawIndexedPrimitives:(MTLPrimitiveType)type indexCount:(NSUInteger)count indexType:(MTLIndexType)indexType
                  indexBuffer:(id<MTLBuffer>)indexBuffer indexBufferOffset:(NSUInteger)offset
                instanceCount:(NSUInteger)instances bindings:(const AdrenoDrawBindings *)bindings {
    if (!count || !instances) return;
    // fd6_draw.cc: INDEX4_SIZE_16_BIT or INDEX4_SIZE_32_BIT; Metal's restart index is the type's all-ones value.
    const BOOL index32 = indexType == MTLIndexTypeUInt32;
    if (indexType != MTLIndexTypeUInt16 && !index32) AdrenoDrawRefuse(@"index type %lu", (unsigned long)indexType);
    if (!indexBuffer || offset % (index32 ? 4 : 2))
        AdrenoDrawRefuse(@"indexed draws need an index buffer and an offset aligned to the index size");
    [self emitDraw:type count:count instances:instances vertexStart:0 indexBuffer:indexBuffer indexOffset:offset
           index32:index32 bindings:bindings];
}

// fd6_emit_sysmem_fini<A8XX> + emit_common_fini, without the batch fence (design 5.3).
- (void)finish {
    if (_finished) return;
    emit_pass_epilogue(_cs);
#if ADRENO_UBO_MIRROR
    [self adrenoFinishMirrors];
#endif
#if ADRENO_PERF_COUNTERS
    atomic_fetch_add(&gAdrenoPerfRenderPasses, 1);
    atomic_fetch_add(&gAdrenoPerfDraws, _draws);
#endif
    _finished = YES;
}
- (BOOL)empty { return !_clear && !_zsClear && !_anyMrtClear && !_draws; }
- (void)enumerateResources:(void (^)(id resource, MTLResourceUsage usage))block {
    for (id resource in _cs->_usage) block(resource, [[_cs->_usage objectForKey:resource] unsignedIntegerValue]);
}
- (AdrenoCS *)adrenoCS { return _cs; }
@end

#if ADRENO_UBO_MIRROR
void AdrenoPassUseMirrors(AdrenoRenderPass *pass, id commandBuffer) {
    if (!pass || !commandBuffer || !AdrenoMirrorOn()) return;
    [pass adrenoUseMirrors:AdrenoMirrorsOf(commandBuffer, YES)];
}
// U1(c): render passes and their segments and preludes settle their own writes in -finish; any other finished pass
// (blit copies, mipmaps, compute) drops the mirrors of everything it relocates for writing.
void AdrenoMirrorsAfterPass(id commandBuffer, id<AdrenoFinishedPass> pass) {
    AdrenoUBOMirrors *t = AdrenoMirrorsOf(commandBuffer, NO);
    if (!t || !t->_entries.count || !pass || [(id)pass isKindOfClass:[AdrenoRenderPass class]] ||
        [(id)pass isKindOfClass:[AdrenoPassSegment class]])
        return;
    NSMutableArray *written = [NSMutableArray array];
    [pass enumerateResources:^(id resource, MTLResourceUsage usage) { if (usage & MTLResourceUsageWrite) [written addObject:resource]; }];
    for (id resource in written) AdrenoMirrorsDropWritten(t, resource);
}
#endif
