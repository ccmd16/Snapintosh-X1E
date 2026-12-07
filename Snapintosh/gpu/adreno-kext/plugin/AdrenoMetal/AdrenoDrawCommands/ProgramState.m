// SPDX-License-Identifier: MIT
// The render pipeline's draw program (descriptor capture, code buffers, AdrenoDrawProgram) and the program
// state it emits: program config, shader registers, VPC linkage and interpolation.
// Part of AdrenoDrawCommands.m's translation unit, #included there in order; never compiled on its own.

// ================================================================================================================
// The pipeline: descriptor capture, code buffers (category on AdrenoPipeline.m's AdrenoRenderPipelineState)
// ================================================================================================================
@interface _MTLRenderPipelineState : NSObject
- (instancetype)initWithDevice:(id)device pipelineStateDescriptor:(id)descriptor;
- (id<MTLDevice>)device;
@end
@interface AdrenoRenderPipelineState : _MTLRenderPipelineState
@property (nonatomic, readonly) AdrenoShader *vertexCode, *fragmentCode;
@property (nonatomic, readonly) NSDictionary *programLinkage;
@end
@interface _MTLComputePipelineState : NSObject
- (id<MTLDevice>)device;
@end
@interface AdrenoComputePipelineState : _MTLComputePipelineState
@property (nonatomic, readonly) AdrenoShader *kernelCode;
@end

// What a draw needs from the MTLRenderPipelineDescriptor (_MTLRenderPipelineState keeps none of it).
typedef struct {
    BOOL captured;
    MTLPixelFormat color[8];
    BOOL blend[8];
    MTLBlendOperation rgbOp[8], alphaOp[8];
    MTLBlendFactor srcRGB[8], dstRGB[8], srcAlpha[8], dstAlpha[8];
    MTLColorWriteMask writeMask[8];
    NSUInteger rasterSampleCount;
    BOOL alphaToCoverage, alphaToOne, rasterization;
    MTLPixelFormat depth, stencil;
    BOOL vertexDescriptor;
    struct { MTLVertexFormat format; NSUInteger offset, bufferIndex; } attribute[31];
    struct { NSUInteger stride; MTLVertexStepFunction step; NSUInteger rate; } layout[31];
} AdrenoFixedState;

static NSData *AdrenoCaptureFixedState(id descriptor) {
    AdrenoFixedState s;
    memset(&s, 0, sizeof s);
    if ([descriptor isKindOfClass:[MTLRenderPipelineDescriptor class]]) {
        MTLRenderPipelineDescriptor *d = descriptor;
        for (NSUInteger i = 0; i < 8; i++) {
            MTLRenderPipelineColorAttachmentDescriptor *a = d.colorAttachments[i];
            s.color[i] = a.pixelFormat; s.blend[i] = a.blendingEnabled;
            s.rgbOp[i] = a.rgbBlendOperation; s.alphaOp[i] = a.alphaBlendOperation;
            s.srcRGB[i] = a.sourceRGBBlendFactor; s.dstRGB[i] = a.destinationRGBBlendFactor;
            s.srcAlpha[i] = a.sourceAlphaBlendFactor; s.dstAlpha[i] = a.destinationAlphaBlendFactor;
            s.writeMask[i] = a.writeMask;
            // Without a fragment function Metal writes no colour (the built-in empty stage runs instead).
            if (!d.fragmentFunction) { s.writeMask[i] = MTLColorWriteMaskNone; s.blend[i] = NO; }
        }
        s.rasterSampleCount = d.rasterSampleCount;
        s.alphaToCoverage = d.alphaToCoverageEnabled; s.alphaToOne = d.alphaToOneEnabled;
        s.rasterization = d.rasterizationEnabled;
        s.depth = d.depthAttachmentPixelFormat; s.stencil = d.stencilAttachmentPixelFormat;
        MTLVertexDescriptor *vd = d.vertexDescriptor;
        s.vertexDescriptor = vd != nil;
        for (NSUInteger i = 0; vd && i < 31; i++) {
            s.attribute[i].format = vd.attributes[i].format;
            s.attribute[i].offset = vd.attributes[i].offset;
            s.attribute[i].bufferIndex = vd.attributes[i].bufferIndex;
            s.layout[i].stride = vd.layouts[i].stride;
            s.layout[i].step = vd.layouts[i].stepFunction;
            s.layout[i].rate = vd.layouts[i].stepRate;
        }
        s.captured = YES;
    }
    return [NSData dataWithBytes:&s length:sizeof s];
}

static const void *const kAdrenoFixedStateKey = &kAdrenoFixedStateKey;
static const void *const kAdrenoDrawProgramKey = &kAdrenoDrawProgramKey;

@interface AdrenoDrawProgram () {
@public
    AdrenoFixedState _fixed;
    AdrenoFBReads _fb;              // the fragment function's framebuffer reads, rewritten to these T# slots
    os_unfair_lock _planLock;       // guards _plan/_planTried (AdrenoDrawPlanOf)
    id _plan;                       // AdrenoDrawPlan, built at the first draw; nil: draws take the export path
    BOOL _planTried;
#if ADRENO_UBO_MIRROR
    BOOL _mayStore;                 // gpu-perf U4: the vertex or fragment code may write memory (AdrenoCodeScan.h)
#endif
}
- (instancetype)initWithPipeline:(AdrenoRenderPipelineState *)pipeline;
@end

@implementation AdrenoRenderPipelineState (AdrenoDraw)
// AdrenoPipeline.m creates every render pipeline with this initializer; the category keeps the descriptor's
// fixed-function state the draw needs (blend, write mask, formats, vertex descriptor).
- (instancetype)initWithDevice:(id)device pipelineStateDescriptor:(id)descriptor {
    NSData *fixed = AdrenoCaptureFixedState(descriptor);
    if ((self = [super initWithDevice:device pipelineStateDescriptor:descriptor]))
        objc_setAssociatedObject(self, kAdrenoFixedStateKey, fixed, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
    return self;
}
- (AdrenoDrawProgram *)adrenoDrawProgram {
    @synchronized (self) {
        AdrenoDrawProgram *program = objc_getAssociatedObject(self, kAdrenoDrawProgramKey);
        if (!program) {
            program = [[AdrenoDrawProgram alloc] initWithPipeline:self];
            objc_setAssociatedObject(self, kAdrenoDrawProgramKey, program, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        }
        return program;
    }
}
@end

static uint64_t AdrenoBlendFactor(MTLBlendFactor f) {
    switch (f) {                       // RD.MTL_BLEND_FACTOR -> RD.BLEND_FACTOR
        case MTLBlendFactorZero: return E(FACTOR_ZERO);
        case MTLBlendFactorOne: return E(FACTOR_ONE);
        case MTLBlendFactorSourceAlpha: return E(FACTOR_SRC_ALPHA);
        case MTLBlendFactorOneMinusSourceAlpha: return E(FACTOR_ONE_MINUS_SRC_ALPHA);
        case MTLBlendFactorDestinationAlpha: return E(FACTOR_DST_ALPHA);
        case MTLBlendFactorOneMinusDestinationAlpha: return E(FACTOR_ONE_MINUS_DST_ALPHA);
        // The rest of Metal's single-source factors (fd6_blend: util_blend_factor_to_rb). The constant factors read
        // RB_BLEND_CONSTANT_*_FP32, which every draw writes from setBlendColor. v27: the Dock's icon draws use
        // OneMinusSourceColor. Dual-source (Source1*) needs DUAL_COLOR_IN_ENABLE and stays refused.
        case MTLBlendFactorSourceColor: return E(FACTOR_SRC_COLOR);
        case MTLBlendFactorOneMinusSourceColor: return E(FACTOR_ONE_MINUS_SRC_COLOR);
        case MTLBlendFactorDestinationColor: return E(FACTOR_DST_COLOR);
        case MTLBlendFactorOneMinusDestinationColor: return E(FACTOR_ONE_MINUS_DST_COLOR);
        case MTLBlendFactorSourceAlphaSaturated: return E(FACTOR_SRC_ALPHA_SATURATE);
        case MTLBlendFactorBlendColor: return E(FACTOR_CONSTANT_COLOR);
        case MTLBlendFactorOneMinusBlendColor: return E(FACTOR_ONE_MINUS_CONSTANT_COLOR);
        case MTLBlendFactorBlendAlpha: return E(FACTOR_CONSTANT_ALPHA);
        case MTLBlendFactorOneMinusBlendAlpha: return E(FACTOR_ONE_MINUS_CONSTANT_ALPHA);
        default: AdrenoDrawRefuse(@"blend factor %lu is not supported yet", (unsigned long)f);
    }
}
static uint64_t AdrenoBlendOp(MTLBlendOperation op) {
    switch (op) {                      // RD.MTL_BLEND_OP -> RD.BLEND_OP
        case MTLBlendOperationAdd: return E(BLEND_DST_PLUS_SRC);
        case MTLBlendOperationSubtract: return E(BLEND_SRC_MINUS_DST);
        case MTLBlendOperationReverseSubtract: return E(BLEND_DST_MINUS_SRC);
        case MTLBlendOperationMin: return E(BLEND_MIN_DST_SRC);
        case MTLBlendOperationMax: return E(BLEND_MAX_DST_SRC);
        default: AdrenoDrawRefuse(@"blend operation %lu is not supported yet", (unsigned long)op);
    }
}
static uint64_t AdrenoVertexFormat(MTLVertexFormat f) {
    switch (f) {                       // RD.VTX_HW (the formats q1n1 proved)
        case MTLVertexFormatFloat: return E(FMT6_32_FLOAT);
        case MTLVertexFormatFloat2: return E(FMT6_32_32_FLOAT);
        case MTLVertexFormatFloat3: return E(FMT6_32_32_32_FLOAT);
        case MTLVertexFormatFloat4: return E(FMT6_32_32_32_32_FLOAT);
        default: AdrenoDrawRefuse(@"vertex format %lu is not supported yet", (unsigned long)f);
    }
}

@implementation AdrenoDrawProgram
- (instancetype)initWithPipeline:(AdrenoRenderPipelineState *)pipeline {
    if (!(self = [super init])) return nil;
    AdrenoShader *vs = pipeline.vertexCode, *fs = pipeline.fragmentCode;
    NSDictionary *linkage = pipeline.programLinkage;
    if (!vs.program || !vs.machineCode.length) AdrenoDrawRefuse(@"the pipeline owns no vertex program");
    if (!fs.program || !fs.machineCode.length) AdrenoDrawRefuse(@"render pipelines without a fragment function are not supported yet");
    if (![linkage isKindOfClass:[NSDictionary class]]) AdrenoDrawRefuse(@"the pipeline has no program linkage");
    NSData *fixed = objc_getAssociatedObject(pipeline, kAdrenoFixedStateKey);
    if (fixed.length != sizeof _fixed) AdrenoDrawRefuse(@"the pipeline's descriptor state was not captured");
    memcpy(&_fixed, fixed.bytes, sizeof _fixed);
    if (!_fixed.captured) AdrenoDrawRefuse(@"the pipeline was not created from an MTLRenderPipelineDescriptor");
    _vertexProgram = vs.program; _fragmentProgram = fs.program; _linkage = linkage;
    AdrenoCheckVariant(_vertexProgram, YES);
    AdrenoCheckVariant(_fragmentProgram, NO);
    AdrenoCheckPipeline(_vertexProgram, _fragmentProgram);
    // Framebuffer fetch: the reads are rewritten in the uploaded copy of the fragment code (the shader cache keeps the
    // compiler's bytes).
    NSMutableData *fragmentCode = [fs.machineCode mutableCopy];
    _fb = AdrenoRewriteFramebufferReads(_fragmentProgram, fragmentCode);
    // Fixed-function state this wave builds: one attachment in a target format (AdrenoTargetFormatOf), one sample,
    // no depth/stencil.
    AdrenoTargetFormat targetFormat;
    if (!AdrenoTargetFormatOf(_fixed.color[0], &targetFormat))
        AdrenoDrawRefuse(@"colour attachment format %lu is not supported yet", (unsigned long)_fixed.color[0]);
    BOOL gap = NO;
    for (NSUInteger i = 1; i < 8; i++) {
        if (_fixed.color[i] == MTLPixelFormatInvalid) { gap = YES; continue; }
        if (gap) AdrenoDrawRefuse(@"colour attachments with gaps are not supported yet");
        if (!AdrenoTargetFormatOf(_fixed.color[i], &targetFormat))
            AdrenoDrawRefuse(@"colour attachment %lu format %lu is not supported yet", (unsigned long)i, (unsigned long)_fixed.color[i]);
        if (_fixed.blend[i]) {
            (void)AdrenoBlendFactor(_fixed.srcRGB[i]); (void)AdrenoBlendFactor(_fixed.dstRGB[i]);
            (void)AdrenoBlendFactor(_fixed.srcAlpha[i]); (void)AdrenoBlendFactor(_fixed.dstAlpha[i]);
            (void)AdrenoBlendOp(_fixed.rgbOp[i]); (void)AdrenoBlendOp(_fixed.alphaOp[i]);
        }
    }
    if (_fixed.rasterSampleCount > 1 || _fixed.alphaToCoverage || _fixed.alphaToOne || !_fixed.rasterization)
        AdrenoDrawRefuse(@"MSAA, alpha-to-coverage and disabled rasterization are not supported yet");
    if ((_fixed.depth != MTLPixelFormatInvalid && !AdrenoZSLayoutOf(_fixed.depth, 1, 1, NULL)) ||
        (_fixed.stencil != MTLPixelFormatInvalid && !AdrenoZSLayoutOf(_fixed.stencil, 1, 1, NULL)))
        AdrenoDrawRefuse(@"depth/stencil attachment formats %lu/%lu are not supported yet", (unsigned long)_fixed.depth,
                         (unsigned long)_fixed.stencil);
    if (_fixed.blend[0]) {
        (void)AdrenoBlendFactor(_fixed.srcRGB[0]); (void)AdrenoBlendFactor(_fixed.dstRGB[0]);
        (void)AdrenoBlendFactor(_fixed.srcAlpha[0]); (void)AdrenoBlendFactor(_fixed.dstAlpha[0]);
        (void)AdrenoBlendOp(_fixed.rgbOp[0]); (void)AdrenoBlendOp(_fixed.alphaOp[0]);
    }
    // Code buffers: machine code zero-padded to max(size, instrlen * 128) (the SP fetches instrlen * 128 bytes;
    // RD.plan) rounded to 256 (SP_xS_BASE alignment). Recorded READ by every command buffer that draws with them.
    id<MTLDevice> device = [pipeline device];
    id<MTLBuffer> buffers[2];
    NSDictionary *programs[2] = {_vertexProgram, _fragmentProgram};
    NSData *codes[2] = {vs.machineCode, fragmentCode};
    for (int s = 0; s < 2; s++) {
        uint64_t size = PU(PDict(programs[s], @"info"), @"size"), fetch = 128 * PU(programs[s], @"instrlen");
        if (size != codes[s].length) AdrenoDrawRefuse(@"program export size %llu differs from the machine code", size);
        uint64_t length = (MAX(size, fetch) + 255) & ~255ull;
        if (length > (16u << 20)) AdrenoDrawRefuse(@"shader code of %llu bytes", length);
        buffers[s] = [device newBufferWithLength:(NSUInteger)length options:MTLResourceStorageModeShared];
        if (!buffers[s].contents || buffers[s].length < length) AdrenoDrawRefuse(@"shader code buffer allocation failed");
        memset(buffers[s].contents, 0, (size_t)length);
        memcpy(buffers[s].contents, codes[s].bytes, codes[s].length);
        buffers[s].label = s ? @"Adreno fragment code" : @"Adreno vertex code";
    }
    _vertexCodeBuffer = buffers[0]; _fragmentCodeBuffer = buffers[1];
#if ADRENO_UBO_MIRROR
    // gpu-perf U4: scan the instructions (the code up to its constant data) of both programs as uploaded; an export
    // without a usable constant-data offset counts as storing.
    for (int s = 0; s < 2; s++) {
        id cdo = [PDict(programs[s], @"info") objectForKey:@"constant_data_offset"];
        uint64_t scan = [cdo isKindOfClass:[NSNumber class]] ? [cdo unsignedLongLongValue] : UINT64_MAX;
        if (!scan) scan = codes[s].length;
        if (scan > codes[s].length || (scan & 7) || adreno_ir3_code_may_store(codes[s].bytes, (size_t)scan)) _mayStore = YES;
    }
#endif
    return self;
}
@end

// ================================================================================================================
// Program state (M.program_config / RD.program_config, M.shader_regs, RD.program_linkage over M.program_linkage,
// RD.fs_outputs, M.link_vpc, RD.interp_regs)
// ================================================================================================================
static uint64_t AdrenoBindlessBits(NSDictionary *v, BOOL vertex) {
    NSArray *b = PArray(v, @"bindless");
    if (b.count != 4) AdrenoDrawRefuse(@"bindless export");
    if (vertex)
        return AF(SP_VS_CONFIG, BINDLESS_TEX, [b[0] boolValue]) | AF(SP_VS_CONFIG, BINDLESS_SAMP, [b[1] boolValue]) |
               AF(SP_VS_CONFIG, BINDLESS_UAV, [b[2] boolValue]) | AF(SP_VS_CONFIG, BINDLESS_UBO, [b[3] boolValue]);
    return AF(SP_PS_CONFIG, BINDLESS_TEX, [b[0] boolValue]) | AF(SP_PS_CONFIG, BINDLESS_SAMP, [b[1] boolValue]) |
           AF(SP_PS_CONFIG, BINDLESS_UAV, [b[2] boolValue]) | AF(SP_PS_CONFIG, BINDLESS_UBO, [b[3] boolValue]);
}

// setup_config_stateobj<A8XX> (group PROG_CONFIG) with the variants' BINDLESS_* bits.
static void emit_program_config(AdrenoCS *cs, NSDictionary *vs, NSDictionary *fs, uint64_t ntex, uint64_t nsamp,
                                BOOL fbRewritten) {
    AdrenoRegs r; regs_reset(&r);
    REG32(&r, SP_UPDATE_CNTL, 0, sp_update_all());
    REG32(&r, SP_VS_CONST_CONFIG, 0, AFS(SP_VS_CONST_CONFIG, CONSTLEN, PU(vs, @"constlen")) | AF(SP_VS_CONST_CONFIG, ENABLED, 1));
    REG32(&r, SP_HS_CONST_CONFIG, 0, 0);
    REG32(&r, SP_DS_CONST_CONFIG, 0, 0);
    REG32(&r, SP_GS_CONST_CONFIG, 0, 0);
    REG32(&r, SP_PS_CONST_CONFIG, 0, AFS(SP_PS_CONST_CONFIG, CONSTLEN, PU(fs, @"constlen")) | AF(SP_PS_CONST_CONFIG, ENABLED, 1));
    REG32(&r, SP_VS_CONFIG, 0, AF(SP_VS_CONFIG, ENABLED, 1) | AF(SP_VS_CONFIG, NTEX, PU(vs, @"num_samp")) |
          AF(SP_VS_CONFIG, NSAMP, PU(vs, @"num_samp")) | AF(SP_VS_CONFIG, NUAV, PU(vs, @"num_uavs")) | AdrenoBindlessBits(vs, YES));
    REG32(&r, SP_HS_CONFIG, 0, 0);
    REG32(&r, SP_DS_CONFIG, 0, 0);
    REG32(&r, SP_GS_CONFIG, 0, 0);
    REG32(&r, SP_PS_CONFIG, 0, AF(SP_PS_CONFIG, ENABLED, 1) | AF(SP_PS_CONFIG, NTEX, ntex) | AF(SP_PS_CONFIG, NSAMP, nsamp) |
          AF(SP_PS_CONFIG, NUAV, PU(fs, @"num_uavs")) |
          (AdrenoBindlessBits(fs, NO) & ~(fbRewritten ? AF(SP_PS_CONFIG, BINDLESS_TEX, 1) : 0)));
    REG32(&r, SP_GFX_USIZE, 0, AF(SP_GFX_USIZE, VALUE, PU(fs, @"num_uavs")));
    cs_crb(cs, &r);
}

// M.shader_regs: emit_shader_regs<A8XX> for the VS or the FS, no private memory.
static void emit_shader_regs(AdrenoCS *cs, NSDictionary *v, BOOL vertex, AdrenoAddr code, BOOL pixlod) {
    AdrenoRegs r; regs_reset(&r);
    REG32(&r, SP_MODE_CNTL, 0, AF(SP_MODE_CNTL, CONSTANT_DEMOTION_ENABLE, 1) | AF(SP_MODE_CNTL, ISAMMODE, E(ISAMMODE_GL)));
    REG32(&r, TPL1_MODE_CNTL, 0, AF(TPL1_MODE_CNTL, ISAMMODE, E(ISAMMODE_GL)) |
          AF(TPL1_MODE_CNTL, TEXCOORDROUNDMODE, E(COORD_TRUNCATE)) | AF(TPL1_MODE_CNTL, ARRAYCOORDROUNDMODE, E(COORD_TRUNCATE)) |
          AF(TPL1_MODE_CNTL, NEARESTMIPSNAP, E(CLAMP_ROUND_TRUNCATE)) | AF(TPL1_MODE_CNTL, DESTDATATYPEOVERRIDE, 1)
#if !(defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX)
          | AF(TPL1_MODE_CNTL, CLAMP_DISABLE, 1)
#endif
          );
    NSDictionary *info = PDict(v, @"info");
    NSInteger half = PInt(info, @"max_half_reg") + 1, full = PInt(info, @"max_reg") + 1;
    if (half < 0 || full < 0) AdrenoDrawRefuse(@"register footprint");
    uint64_t branch = PU(v, @"branchstack_hw"), merged = PInt(v, @"mergedregs") ? 1 : 0, early = PInt(v, @"early_preamble") ? 1 : 0;
    if (vertex) {
        REG32(&r, SP_VS_CNTL_0, 0, AF(SP_VS_CNTL_0, MERGEDREGS, merged) | AF(SP_VS_CNTL_0, EARLYPREAMBLE, early) |
              AF(SP_VS_CNTL_0, HALFREGFOOTPRINT, half) | AF(SP_VS_CNTL_0, FULLREGFOOTPRINT, full) |
              AF(SP_VS_CNTL_0, BRANCHSTACK, branch));
        REG32(&r, SP_VS_INSTR_SIZE, 0, AF(SP_VS_INSTR_SIZE, VALUE, PU(v, @"instrlen")));
        REG32(&r, SP_VS_PROGRAM_COUNTER_OFFSET, 0, 0);
        REGADDR(&r, SP_VS_BASE, 0, 0, code);
        REG32(&r, SP_VS_PVT_MEM_PARAM, 0, AFS(SP_VS_PVT_MEM_PARAM, MEMSIZEPERITEM, 0));
        REG64(&r, SP_VS_PVT_MEM_BASE, 0, 0);
        REG32(&r, SP_VS_PVT_MEM_SIZE, 0, AFS(SP_VS_PVT_MEM_SIZE, TOTALPVTMEMSIZE, 0) | AF(SP_VS_PVT_MEM_SIZE, PERWAVEMEMLAYOUT, 0));
        REG32(&r, SP_VS_PVT_MEM_STACK_OFFSET, 0, AFS(SP_VS_PVT_MEM_STACK_OFFSET, OFFSET, 0));
        REG32(&r, SP_VS_VGS_CNTL, 0, 0);
    } else {
        uint64_t fullQuad = PInt(v, @"need_full_quad") ? 1 : 0;
        REG32(&r, SP_PS_CNTL_0, 0, AF(SP_PS_CNTL_0, THREADSIZE, PInt(info, @"double_threadsize") ? E(THREAD128) : E(THREAD64)) |
              AF(SP_PS_CNTL_0, VARYING, PInt(v, @"total_in") != 0) | AF(SP_PS_CNTL_0, LODPIXMASK, fullQuad) |
              AF(SP_PS_CNTL_0, INOUTREGOVERLAP, 1) | AF(SP_PS_CNTL_0, PIXLODENABLE, pixlod) |
              AF(SP_PS_CNTL_0, EARLYPREAMBLE, early) | AF(SP_PS_CNTL_0, MERGEDREGS, merged) |
              AF(SP_PS_CNTL_0, HALFREGFOOTPRINT, half) | AF(SP_PS_CNTL_0, FULLREGFOOTPRINT, full) |
              AF(SP_PS_CNTL_0, BRANCHSTACK, branch));
#if !(defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX)
        REG32(&r, RB_PS_CNTL, 0, AF(RB_PS_CNTL, PIXLODENABLE, pixlod) | AF(RB_PS_CNTL, LODPIXMASK, fullQuad));
#endif
        REG32(&r, SP_PS_INSTR_SIZE, 0, AF(SP_PS_INSTR_SIZE, VALUE, PU(v, @"instrlen")));
        REG32(&r, SP_PS_PROGRAM_COUNTER_OFFSET, 0, 0);
        REGADDR(&r, SP_PS_BASE, 0, 0, code);
        REG32(&r, SP_PS_PVT_MEM_PARAM, 0, AFS(SP_PS_PVT_MEM_PARAM, MEMSIZEPERITEM, 0));
        REG64(&r, SP_PS_PVT_MEM_BASE, 0, 0);
        REG32(&r, SP_PS_PVT_MEM_SIZE, 0, AFS(SP_PS_PVT_MEM_SIZE, TOTALPVTMEMSIZE, 0) | AF(SP_PS_PVT_MEM_SIZE, PERWAVEMEMLAYOUT, 0));
        REG32(&r, SP_PS_PVT_MEM_STACK_OFFSET, 0, AFS(SP_PS_PVT_MEM_STACK_OFFSET, OFFSET, 0));
        REG32(&r, SP_PS_VGS_CNTL, 0, 0);
    }
    cs_crb(cs, &r);
}

// M.link_vpc: ir3_link_shaders' export plus position appended at max_loc (ir3_link_add), then the point size
// after it as fd6_program.cc emit_vpc links VARYING_SLOT_PSIZ (compmask 0x1 at the new max_loc); fs_varmask is the
// varmask before position (emit_vpc writes VPC_VARYING_LM_TRANSFER_CNTL_DISABLE from it).
typedef struct {
    uint32_t maxLoc, cnt, positionLoc, psizeLoc, primidLoc, viewidLoc, clip0Loc, clip1Loc;
    uint32_t varmask[4], fsVarmask[4];
    struct { uint32_t regid, compmask, loc; } var[34];
} AdrenoLink;
static AdrenoLink AdrenoLinkVPC(NSDictionary *vs, NSDictionary *linkage) {
    AdrenoLink l;
    memset(&l, 0, sizeof l);
    l.maxLoc = (uint32_t)PU(linkage, @"max_loc");
    l.primidLoc = (uint32_t)PU(linkage, @"primid_loc"); l.viewidLoc = (uint32_t)PU(linkage, @"viewid_loc");
    l.clip0Loc = (uint32_t)PU(linkage, @"clip0_loc"); l.clip1Loc = (uint32_t)PU(linkage, @"clip1_loc");
    NSArray *mask = PArray(linkage, @"varmask"), *vars = PArray(linkage, @"var");
    if (mask.count != 4 || vars.count > 32 || PU(linkage, @"cnt") != vars.count) AdrenoDrawRefuse(@"program linkage shape");
    for (NSUInteger i = 0; i < 4; i++) {
        if (![mask[i] isKindOfClass:[NSNumber class]]) AdrenoDrawRefuse(@"program linkage varmask");
        l.varmask[i] = l.fsVarmask[i] = [mask[i] unsignedIntValue];
    }
    for (NSDictionary *v in vars) {
        l.var[l.cnt].regid = (uint32_t)PU(v, @"regid");
        l.var[l.cnt].compmask = (uint32_t)PU(v, @"compmask");
        l.var[l.cnt].loc = (uint32_t)PU(v, @"loc");
        l.cnt++;
    }
    uint32_t pos = POutputRegid(vs, SLOT_POS);
    l.positionLoc = 0xFF;
    if (pos != INVALID_REG) {
        l.positionLoc = l.maxLoc;
        for (uint32_t j = 0; j < 4; j++) {
            uint32_t loc = l.positionLoc + j;
            if (loc >= 128) AdrenoDrawRefuse(@"position location %u", loc);
            l.varmask[loc / 32] |= 1u << (loc % 32);
        }
        l.maxLoc = MAX(l.maxLoc, l.positionLoc + 4);
        l.var[l.cnt].regid = pos; l.var[l.cnt].compmask = 0xF; l.var[l.cnt].loc = l.positionLoc;
        l.cnt++;
    }
    uint32_t psize = POutputRegid(vs, VARYING_SLOT_PSIZ);
    l.psizeLoc = 0xFF;
    if (psize != INVALID_REG) {
        l.psizeLoc = l.maxLoc;
        if (l.psizeLoc >= 128) AdrenoDrawRefuse(@"point size location %u", l.psizeLoc);
        l.varmask[l.psizeLoc / 32] |= 1u << (l.psizeLoc % 32);
        l.maxLoc = MAX(l.maxLoc, l.psizeLoc + 1);
        l.var[l.cnt].regid = psize; l.var[l.cnt].compmask = 0x1; l.var[l.cnt].loc = l.psizeLoc;
        l.cnt++;
    }
    // SP_VS_OUTPUT_REG / SP_VS_VPC_DEST_REG hold 32 exports (emit_vpc asserts linkage.cnt <= 32).
    if (l.cnt > 32) AdrenoDrawRefuse(@"%u vertex exports, above the VPC's 32", l.cnt);
    return l;
}

// RD.fs_outputs: emit_fs_outputs<A8XX> with the alias.rt constants.
typedef struct { uint32_t regs[8], count, alias, mrt; } AdrenoFSOutputs;
static AdrenoFSOutputs AdrenoFSOutputsOf(NSDictionary *fs) {
    AdrenoFSOutputs o;
    memset(&o, 0, sizeof o);
    for (uint32_t i = 0; i < 8; i++) {
        NSDictionary *out = nil;
        for (NSDictionary *candidate in PArray(fs, @"outputs"))
            if (PInt(candidate, @"slot") == FRAG_RESULT_DATA0 + (NSInteger)i) { out = candidate; break; }
        uint32_t r = out ? (uint32_t)(PU(out, @"regid") | (PInt(out, @"half") ? 0x100u : 0u)) : INVALID_REG;
        uint32_t a = out ? (uint32_t)PU(out, @"aliased_components") : 0;
        o.regs[i] = r;
        if ((r & 0xFF) != INVALID_REG || a) {
            o.count = i + 1;
            o.alias |= a << (4 * i);
            o.mrt |= 0xFu << (4 * i);
        }
    }
    return o;
}

// RD.program_linkage: M.program_linkage (setup_stateobj<A8XX>: emit_vfd_dest, emit_vpc, emit_vs_system_values,
// emit_fs_inputs, emit_fs_outputs) with the vertex-id/instance-id sideband and RD.fs_outputs' alias.rt constants.
static uint32_t emit_program_linkage(AdrenoCS *cs, NSDictionary *vs, NSDictionary *fs, NSDictionary *linkage) {
    AdrenoRegs r; regs_reset(&r);
    REG32(&r, PC_STEREO_RENDERING_CNTL, 0, 0);
    NSMutableArray<NSDictionary *> *attrs = [NSMutableArray array];
    for (NSDictionary *input in PArray(vs, @"inputs")) if (!PInt(input, @"sysval")) [attrs addObject:input];
    uint32_t vtx = PSysval(vs, @"SYSTEM_VALUE_VERTEX_ID"), inst = PSysval(vs, @"SYSTEM_VALUE_INSTANCE_ID");
    REG32(&r, VFD_CNTL_0, 0, AF(VFD_CNTL_0, FETCH_CNT, attrs.count) | AF(VFD_CNTL_0, DECODE_CNT, attrs.count));
#if !(defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX)
    REG32(&r, PC_VS_INPUT_CNTL, 0, AF(PC_VS_INPUT_CNTL, INSTR_CNT, attrs.count) |
          AF(PC_VS_INPUT_CNTL, SIDEBAND_CNT, (uint64_t)Valid(vtx) + (uint64_t)Valid(inst)));
#endif
    for (NSUInteger n = 0; n < attrs.count; n++)
        REG32(&r, VFD_DEST_CNTL_INSTR, n, AF(VFD_DEST_CNTL_INSTR, WRITEMASK, PU(attrs[n], @"compmask")) |
              AF(VFD_DEST_CNTL_INSTR, REGID, PU(attrs[n], @"regid")));
    AdrenoLink link = AdrenoLinkVPC(vs, linkage);
    REG32(&r, VFD_CNTL_1, 0, AF(VFD_CNTL_1, REGID4VTX, vtx) | AF(VFD_CNTL_1, REGID4INST, inst) |
          AF(VFD_CNTL_1, REGID4PRIMID, INVALID_REG) | AF(VFD_CNTL_1, REGID4VIEWID, INVALID_REG));
    REG32(&r, VFD_CNTL_2, 0, AF(VFD_CNTL_2, REGID_HSRELPATCHID, INVALID_REG) | AF(VFD_CNTL_2, REGID_INVOCATIONID, INVALID_REG));
    REG32(&r, VFD_CNTL_3, 0, AF(VFD_CNTL_3, REGID_DSPRIMID, INVALID_REG) | AF(VFD_CNTL_3, REGID_DSRELPATCHID, INVALID_REG) |
          AF(VFD_CNTL_3, REGID_TESSX, INVALID_REG) | AF(VFD_CNTL_3, REGID_TESSY, INVALID_REG));
    REG32(&r, VFD_CNTL_4, 0, AF(VFD_CNTL_4, REGID_DSVIEWID, INVALID_REG));
    REG32(&r, VFD_CNTL_5, 0, AF(VFD_CNTL_5, REGID_GSHEADER, INVALID_REG) | AF(VFD_CNTL_5, REGID_GSVIEWID, INVALID_REG));
    REG32(&r, VFD_CNTL_6, 0, AF(VFD_CNTL_6, PRIMID4PSEN, PInt(fs, @"reads_primid") ? 1 : 0));
    for (unsigned i = 0; i < 4; i++) REG32(&r, VPC_VARYING_LM_TRANSFER_CNTL_DISABLE, i, ~link.fsVarmask[i]);
    uint32_t spOut[34] = {0}, spVpc[36] = {0};
    for (uint32_t i = 0; i < link.cnt; i++) {
        spOut[i] = (link.var[i].regid & 0xFF) | (link.var[i].compmask & 0xF) << 8;
        spVpc[i] = link.var[i].loc & 0xFF;
    }
    for (uint32_t i = 0; i < (link.cnt + 1) / 2; i++) REG32(&r, SP_VS_OUTPUT_REG, i, spOut[2 * i] | spOut[2 * i + 1] << 16);
    for (uint32_t i = 0; i < (link.cnt + 3) / 4; i++)
        REG32(&r, SP_VS_VPC_DEST_REG, i, spVpc[4 * i] | spVpc[4 * i + 1] << 8 | spVpc[4 * i + 2] << 16 | spVpc[4 * i + 3] << 24);
    // emit_vpc: .psizeloc = pointsize_loc (0xff without a point size export)
    REG32(&r, VPC_VS_CNTL, 0, AF(VPC_VS_CNTL, STRIDE_IN_VPC, link.maxLoc) | AF(VPC_VS_CNTL, POSITIONLOC, link.positionLoc) |
          AF(VPC_VS_CNTL, PSIZELOC, link.psizeLoc));
    REG32(&r, VPC_VS_CLIP_CULL_CNTL, 0, AF(VPC_VS_CLIP_CULL_CNTL, CLIP_MASK, 0) |
          AF(VPC_VS_CLIP_CULL_CNTL, CLIP_DIST_03_LOC, link.clip0Loc) | AF(VPC_VS_CLIP_CULL_CNTL, CLIP_DIST_47_LOC, link.clip1Loc));
    REG32(&r, GRAS_CL_VS_CLIP_CULL_DISTANCE, 0, AF(GRAS_CL_VS_CLIP_CULL_DISTANCE, CLIP_MASK, 0) |
          AF(GRAS_CL_VS_CLIP_CULL_DISTANCE, CULL_MASK, 0));
    // emit_vpc: PC_VS_CNTL .psize = VALIDREG(pointsize_regid)
    REG32(&r, PC_VS_CNTL, 0, AF(PC_VS_CNTL, STRIDE_IN_VPC, link.maxLoc) | AF(PC_VS_CNTL, PSIZE, link.psizeLoc != 0xFF) |
          AF(PC_VS_CNTL, LAYER, 0) |
          AF(PC_VS_CNTL, VIEW, 0) | AF(PC_VS_CNTL, PRIMITIVE_ID, 0) | AF(PC_VS_CNTL, CLIP_MASK, 0));
    REG32(&r, SP_VS_OUTPUT_CNTL, 0, AF(SP_VS_OUTPUT_CNTL, OUT, link.cnt));
    REG32(&r, VPC_VS_SIV_CNTL, 0, AF(VPC_VS_SIV_CNTL, LAYERLOC, 0xFF) | AF(VPC_VS_SIV_CNTL, VIEWLOC, 0xFF) |
          AF(VPC_VS_SIV_CNTL, SHADINGRATELOC, 0xFF));
    REG32(&r, GRAS_SU_VS_SIV_CNTL, 0, AF(GRAS_SU_VS_SIV_CNTL, WRITES_LAYER, 0) | AF(GRAS_SU_VS_SIV_CNTL, WRITES_VIEW, 0));
    REG32(&r, PC_PS_CNTL, 0, AF(PC_PS_CNTL, PRIMITIVEIDEN, PInt(fs, @"reads_primid") ? 1 : 0));
    REG32(&r, GRAS_MODE_CNTL, 0, 0x2);
    REG32(&r, SP_RENDER_CNTL, 0, AF(SP_RENDER_CNTL, FS_DISABLE, 0));
    uint64_t totalIn = PU(fs, @"total_in");
    REG32(&r, VPC_PS_CNTL, 0, AF(VPC_PS_CNTL, NUMNONPOSVAR, totalIn) | AF(VPC_PS_CNTL, PRIMIDLOC, link.primidLoc) |
          AF(VPC_PS_CNTL, VARYING, totalIn != 0) | AF(VPC_PS_CNTL, VIEWIDLOC, link.viewidLoc));
    // emit_fs_inputs<A8XX>
    uint32_t perspPixel = PSysval(fs, @"SYSTEM_VALUE_BARYCENTRIC_PERSP_PIXEL");
    uint32_t perspSample = PSysval(fs, @"SYSTEM_VALUE_BARYCENTRIC_PERSP_SAMPLE");
    uint32_t perspCentroid = PSysval(fs, @"SYSTEM_VALUE_BARYCENTRIC_PERSP_CENTROID");
    uint32_t perspCenterRHW = PSysval(fs, @"SYSTEM_VALUE_BARYCENTRIC_PERSP_CENTER_RHW");
    uint32_t linearPixel = PSysval(fs, @"SYSTEM_VALUE_BARYCENTRIC_LINEAR_PIXEL");
    uint32_t linearCentroid = PSysval(fs, @"SYSTEM_VALUE_BARYCENTRIC_LINEAR_CENTROID");
    uint32_t linearSample = PSysval(fs, @"SYSTEM_VALUE_BARYCENTRIC_LINEAR_SAMPLE");
    uint32_t face = PSysval(fs, @"SYSTEM_VALUE_FRONT_FACE"), sampid = PSysval(fs, @"SYSTEM_VALUE_SAMPLE_ID");
    uint32_t smask = PSysval(fs, @"SYSTEM_VALUE_SAMPLE_MASK_IN"), coord = PSysval(fs, @"SYSTEM_VALUE_FRAG_COORD");
    uint32_t zwcoord = Valid(coord) ? coord + 2 : INVALID_REG;
    REG32(&r, SP_PS_INITIAL_TEX_LOAD_CNTL, 0, AF(SP_PS_INITIAL_TEX_LOAD_CNTL, COUNT, 0) |
          AF(SP_PS_INITIAL_TEX_LOAD_CNTL, IJ_WRITE_DISABLE, !Valid(perspPixel)) | AF(SP_PS_INITIAL_TEX_LOAD_CNTL, ENDOFQUAD, 0) |
          AF(SP_PS_INITIAL_TEX_LOAD_CNTL, CONSTSLOTID, 0x1FF) | AF(SP_PS_INITIAL_TEX_LOAD_CNTL, CONSTSLOTID4COORD, 0x1FF));
    REG32(&r, SP_LB_PARAM_LIMIT, 0, AF(SP_LB_PARAM_LIMIT, PRIMALLOCTHRESHOLD, 7));
#if !(defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX)
    REG32(&r, RB_LB_PARAM_LIMIT, 0, AF(RB_LB_PARAM_LIMIT, PRIMALLOCTHRESHOLD, 7));
#endif
    REG32(&r, SP_REG_PROG_ID_0, 0, AF(SP_REG_PROG_ID_0, FACEREGID, face) | AF(SP_REG_PROG_ID_0, SAMPLEID, sampid) |
          AF(SP_REG_PROG_ID_0, SAMPLEMASK, smask) | AF(SP_REG_PROG_ID_0, CENTERRHW, perspCenterRHW));
    REG32(&r, SP_REG_PROG_ID_1, 0, AF(SP_REG_PROG_ID_1, IJ_PERSP_PIXEL, perspPixel) | AF(SP_REG_PROG_ID_1, IJ_LINEAR_PIXEL, linearPixel) |
          AF(SP_REG_PROG_ID_1, IJ_PERSP_CENTROID, perspCentroid) | AF(SP_REG_PROG_ID_1, IJ_LINEAR_CENTROID, linearCentroid));
    REG32(&r, SP_REG_PROG_ID_2, 0, AF(SP_REG_PROG_ID_2, IJ_PERSP_SAMPLE, perspSample) |
          AF(SP_REG_PROG_ID_2, IJ_LINEAR_SAMPLE, linearSample) | AF(SP_REG_PROG_ID_2, XYCOORDREGID, coord) |
          AF(SP_REG_PROG_ID_2, ZWCOORDREGID, zwcoord));
    REG32(&r, SP_REG_PROG_ID_3, 0, AF(SP_REG_PROG_ID_3, LINELENGTHREGID, INVALID_REG) |
          AF(SP_REG_PROG_ID_3, FOVEATIONQUALITYREGID, INVALID_REG));
    uint64_t sysvalRegs = 0;
    const uint32_t ij[7] = {perspPixel, perspSample, perspCentroid, perspCenterRHW, linearPixel, linearCentroid, linearSample};
    for (unsigned i = 0; i < 7; i++) if (Valid(ij[i])) sysvalRegs += i == 3 ? 1 : 2;
    sysvalRegs += (uint64_t)Valid(face) + (uint64_t)Valid(sampid) + (uint64_t)Valid(smask);
    sysvalRegs += 2 * ((uint64_t)Valid(coord) + (uint64_t)Valid(zwcoord));
    REG32(&r, SP_PS_CNTL_1, 0, AF(SP_PS_CNTL_1, SYSVAL_REGS_COUNT, sysvalRegs) | AF(SP_PS_CNTL_1, DEFER_WAVE_ALLOC_DIS, 1) |
          AF(SP_PS_CNTL_1, EVICT_BUF_MODE, 1));
    REG32(&r, SP_PS_WAVE_CNTL, 0, AF(SP_PS_WAVE_CNTL, VARYINGS, totalIn > 0)
#if defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX
          | AF(SP_PS_WAVE_CNTL, THREADSIZE, PInt(PDict(fs, @"info"), @"double_threadsize") ? E(THREAD128) : E(THREAD64))
#endif
          );
    BOOL needSize = Valid(perspCenterRHW);
    uint64_t coordMask = PU(fs, @"fragcoord_compmask");
#define INTERP_FIELDS(REG) (AF(REG, IJ_PERSP_PIXEL, Valid(perspPixel)) | AF(REG, IJ_PERSP_CENTROID, Valid(perspCentroid)) | \
    AF(REG, IJ_PERSP_SAMPLE, Valid(perspSample)) | AF(REG, IJ_LINEAR_PIXEL, Valid(linearPixel) || needSize) | \
    AF(REG, IJ_LINEAR_CENTROID, Valid(linearCentroid)) | AF(REG, IJ_LINEAR_SAMPLE, Valid(linearSample)) | \
    AF(REG, COORD_MASK, coordMask))
    REG32(&r, GRAS_CL_INTERP_CNTL, 0, AF(GRAS_CL_INTERP_CNTL, FACENESS, PInt(fs, @"frag_face") ? 1 : 0) |
          AF(GRAS_CL_INTERP_CNTL, CENTERRHW, Valid(perspCenterRHW)) | INTERP_FIELDS(GRAS_CL_INTERP_CNTL));
    REG32(&r, RB_INTERP_CNTL, 0, AF(RB_INTERP_CNTL, INTERP_EN, totalIn > 0) | INTERP_FIELDS(RB_INTERP_CNTL));
#undef INTERP_FIELDS
    REG32(&r, RB_PS_INPUT_CNTL, 0, AF(RB_PS_INPUT_CNTL, SAMPLEMASK, Valid(smask)) |
          AF(RB_PS_INPUT_CNTL, POSTDEPTHCOVERAGE, PInt(fs, @"post_depth_coverage") ? 1 : 0) |
          AF(RB_PS_INPUT_CNTL, FACENESS, PInt(fs, @"frag_face") ? 1 : 0) | AF(RB_PS_INPUT_CNTL, SAMPLEID, Valid(sampid)) |
          AF(RB_PS_INPUT_CNTL, FRAGCOORDSAMPLEMODE, E(FRAGCOORD_CENTER)) | AF(RB_PS_INPUT_CNTL, CENTERRHW, Valid(perspCenterRHW)));
    REG32(&r, RB_PS_SAMPLEFREQ_CNTL, 0, AF(RB_PS_SAMPLEFREQ_CNTL, PER_SAMP_MODE, 0));
    REG32(&r, GRAS_LRZ_PS_INPUT_CNTL, 0, AF(GRAS_LRZ_PS_INPUT_CNTL, SAMPLEID, Valid(sampid)) |
          AF(GRAS_LRZ_PS_INPUT_CNTL, FRAGCOORDSAMPLEMODE, E(FRAGCOORD_CENTER)));
    REG32(&r, GRAS_LRZ_PS_SAMPLEFREQ_CNTL, 0, AF(GRAS_LRZ_PS_SAMPLEFREQ_CNTL, PER_SAMP_MODE, 0));
    // emit_fs_outputs<A8XX> (no MSAA), with RD.fs_outputs' output registers and alias.rt constants
    REG32(&r, SP_PS_OUTPUT_CNTL, 0, AF(SP_PS_OUTPUT_CNTL, DUAL_COLOR_IN_ENABLE, 0) |
          AF(SP_PS_OUTPUT_CNTL, DEPTH_REGID, POutputRegid(fs, FRAG_RESULT_DEPTH) & 0xFF) |
          AF(SP_PS_OUTPUT_CNTL, SAMPMASK_REGID, INVALID_REG) |
          AF(SP_PS_OUTPUT_CNTL, STENCILREF_REGID, POutputRegid(fs, FRAG_RESULT_STENCIL) & 0xFF));
    AdrenoFSOutputs outputs = AdrenoFSOutputsOf(fs);
    for (uint32_t i = 0; i < outputs.count; i++)
        REG32(&r, SP_PS_OUTPUT_REG, i, AF(SP_PS_OUTPUT_REG, REGID, outputs.regs[i] & 0xFF) |
              AF(SP_PS_OUTPUT_REG, HALF_PRECISION, (outputs.regs[i] & 0x100) != 0));
    REG32(&r, SP_PS_OUTPUT_CONST_CNTL, 0, AF(SP_PS_OUTPUT_CONST_CNTL, ENABLED, outputs.alias != 0));
    REG32(&r, SP_PS_OUTPUT_CONST_MASK, 0, outputs.alias);
    cs_crb(cs, &r);
    return outputs.mrt;
}

// RD.interp_regs: emit_interp_state<A8XX> without rasterflat. [[point_coord]] (VARYING_SLOT_PNTC, never a vertex
// output: the linkage only reserves its locations) is the point sprite input: per packed component location the VPC
// replaces .x with S and .y with T and interpolates .z as 0 and .w as 1 (fd6_program.cc emit_interp_state). Metal's
// point_coord has its origin at the point's top-left and grows downward like Vulkan's PointCoord (measured on the
// host AGX), so .y is T, not 1 - T: turnip's tu6_vpc_varying_mode (PS_REPL_S, PS_REPL_T) with
// VPC_REPLACE_MODE_CNTL.INVERT 0 (tu_cmd_buffer.cc; emit_static_context_regs here).
static void emit_interp_regs(AdrenoCS *cs, NSDictionary *vs, NSDictionary *fs) {
    NSMutableSet *vsSlots = [NSMutableSet set];
    for (NSDictionary *o in PArray(vs, @"outputs")) [vsSlots addObject:@(PInt(o, @"slot"))];
    uint32_t vinterp[8] = {0}, vpsrepl[8] = {0};
    for (NSDictionary *input in PArray(fs, @"inputs")) {
        uint32_t compmask = (uint32_t)PU(input, @"compmask");
        if (!compmask || !PInt(input, @"bary")) continue;
        uint32_t loc = (uint32_t)PU(input, @"inloc");
        NSInteger slot = PInt(input, @"slot");
        if (slot == VARYING_SLOT_PNTC) {
            if ([vsSlots containsObject:@(slot)]) AdrenoDrawRefuse(@"the vertex function exports a point coordinate");
            static const uint32_t replace[4] = {PS_REPL_S, PS_REPL_T, 0, 0}, interp[4] = {0, 0, INTERP_ZERO, INTERP_ONE};
            for (uint32_t i = 0; i < 4; i++)
                if (compmask & (1u << i)) {
                    if (loc / 16 >= 8) AdrenoDrawRefuse(@"varying location %u", loc);
                    vpsrepl[loc / 16] |= replace[i] << ((loc % 16) * 2);
                    vinterp[loc / 16] |= interp[i] << ((loc % 16) * 2);
                    loc++;
                }
        } else if (slot == VARYING_SLOT_LAYER || slot == VARYING_SLOT_VIEWPORT) {
            uint32_t mode = (![vsSlots containsObject:@(slot)] && (compmask & 1)) ? INTERP_ZERO : INTERP_FLAT;
            if (loc / 16 >= 8) AdrenoDrawRefuse(@"varying location %u", loc);
            vinterp[loc / 16] |= mode << ((loc % 16) * 2);
        } else if (PInt(input, @"flat")) {
            for (uint32_t i = 0; i < 4; i++)
                if (compmask & (1u << i)) {
                    if (loc / 16 >= 8) AdrenoDrawRefuse(@"varying location %u", loc);
                    vinterp[loc / 16] |= INTERP_FLAT << ((loc % 16) * 2);
                    loc++;
                }
        }
    }
    AdrenoRegs r; regs_reset(&r);
    for (unsigned i = 0; i < 8; i++) REG32(&r, VPC_VARYING_INTERP_MODE_MODE, i, vinterp[i]);
    for (unsigned i = 0; i < 8; i++) REG32(&r, VPC_VARYING_REPLACE_MODE_MODE, i, vpsrepl[i]);
    cs_crb(cs, &r);
}
