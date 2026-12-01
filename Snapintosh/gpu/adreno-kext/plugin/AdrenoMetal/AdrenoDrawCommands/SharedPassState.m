// SPDX-License-Identifier: MIT
// Register state every pass shares (GMEM cache and LRZ setup, restore, flushes, 2D clears of colour and
// depth/stencil targets) and the format, compare, stencil and clear-value helpers.
// Part of AdrenoDrawCommands.m's translation unit, #included there in order; never compiled on its own.

// ================================================================================================================
// Pieces every pass shares (M: emit_gmem_cache_cntl_sysmem, emit_lrz_inv, emit_restore, emit_static_binning_regs,
// emit_lrz_off, emit_flushes, emit_2d_clear)
// ================================================================================================================
// M.emit_gmem_cache_cntl_sysmem: fd6_calc_gmem_cache_offsets sysmem half.
static void emit_gmem_cache_cntl_sysmem(AdrenoCS *cs) {
#if defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX
    // Adreno X1-85 (gen70500): 6 CCUs, 3 MiB GMEM.
    const uint64_t numCCU = 6, gmem = 3ull * 1024 * 1024;
    const uint64_t colorFraction = 1, colorSize = 64 * 1024, depthFraction = 1, depthSize = 64 * 1024;
    const uint64_t attrSize = 65536;
    uint64_t offset = gmem;
    const uint64_t attrOffset = offset = offset - numCCU * attrSize;
    const uint64_t colorOffset = offset = offset - numCCU * colorSize;
    const uint64_t depthOffset = offset - numCCU * depthSize;
    // A7xx stores GMEM address bit 21 in a separate field for each cache.
    const unsigned offsetHighShift = 21;
    const uint64_t offsetLowMask = (1ull << offsetHighShift) - 1;
    AdrenoRegs r; regs_reset(&r);
    REG32(&r, RB_CCU_CACHE_CNTL, 0, AF(RB_CCU_CACHE_CNTL, DEPTH_CACHE_SIZE, depthFraction) |
          AF(RB_CCU_CACHE_CNTL, DEPTH_OFFSET_HI, depthOffset >> offsetHighShift) |
          AFS(RB_CCU_CACHE_CNTL, DEPTH_OFFSET, depthOffset & offsetLowMask) |
          AF(RB_CCU_CACHE_CNTL, COLOR_CACHE_SIZE, colorFraction) |
          AF(RB_CCU_CACHE_CNTL, COLOR_OFFSET_HI, colorOffset >> offsetHighShift) |
          AFS(RB_CCU_CACHE_CNTL, COLOR_OFFSET, colorOffset & offsetLowMask));
    REG32(&r, VPC_ATTR_BUF_GMEM_SIZE, 0, AF(VPC_ATTR_BUF_GMEM_SIZE, VALUE, attrSize));
    REG32(&r, VPC_ATTR_BUF_GMEM_BASE, 0, AF(VPC_ATTR_BUF_GMEM_BASE, VALUE, attrOffset));
    REG32(&r, PC_ATTR_BUF_GMEM_SIZE, 0, AF(PC_ATTR_BUF_GMEM_SIZE, VALUE, attrSize));
    cs_crb(cs, &r);
#else
    const uint64_t numCCU = 8, gmem = 21ull * 1024 * 1024;
    const uint64_t colorFraction = 0, colorSize = 128 * 1024, depthFraction = 3, depthSize = 192 * 1024;
    const uint64_t attrSize = 131072, posSize = 65536, bvPosSize = 32768;
    uint64_t offset = gmem;
    const uint64_t bvPosOffset = offset = offset - numCCU * bvPosSize;
    const uint64_t attrOffset = offset = offset - numCCU * attrSize;
    const uint64_t posOffset = offset = offset - numCCU * posSize;
    const uint64_t colorOffset = offset = offset - numCCU * colorSize;
    const uint64_t depthOffset = offset - numCCU * depthSize;
    AdrenoRegs r; regs_reset(&r);
    REG32(&r, RB_CCU_CACHE_CNTL, 0, AF(RB_CCU_CACHE_CNTL, DEPTH_CACHE_SIZE, depthFraction) |
          AFS(RB_CCU_CACHE_CNTL, DEPTH_OFFSET, depthOffset) | AF(RB_CCU_CACHE_CNTL, COLOR_CACHE_SIZE, colorFraction) |
          AFS(RB_CCU_CACHE_CNTL, COLOR_OFFSET, colorOffset));
    REG32(&r, VPC_ATTR_BUF_GMEM_SIZE, 0, AF(VPC_ATTR_BUF_GMEM_SIZE, VALUE, attrSize));
    REG32(&r, VPC_ATTR_BUF_GMEM_BASE, 0, AF(VPC_ATTR_BUF_GMEM_BASE, VALUE, attrOffset));
    REG32(&r, PC_ATTR_BUF_GMEM_SIZE, 0, AF(PC_ATTR_BUF_GMEM_SIZE, VALUE, attrSize));
    REG32(&r, VPC_POS_BUF_GMEM_SIZE, 0, AF(VPC_POS_BUF_GMEM_SIZE, VALUE, posSize));
    REG32(&r, VPC_POS_BUF_GMEM_BASE, 0, AF(VPC_POS_BUF_GMEM_BASE, VALUE, posOffset));
    REG32(&r, PC_POS_BUF_GMEM_SIZE, 0, AF(PC_POS_BUF_GMEM_SIZE, VALUE, posSize));
    REG32(&r, VPC_BV_POS_BUF_GMEM_BASE, 0, AF(VPC_BV_POS_BUF_GMEM_BASE, VALUE, bvPosOffset));
    REG32(&r, VPC_BV_POS_BUF_GMEM_SIZE, 0, AF(VPC_BV_POS_BUF_GMEM_SIZE, VALUE, bvPosSize));
    REG32(&r, PC_BV_POS_BUF_GMEM_SIZE, 0, AF(PC_BV_POS_BUF_GMEM_SIZE, VALUE, bvPosSize));
    cs_crb(cs, &r);
#endif
}

// M.emit_lrz_inv: fd6_lrz_inv<A8XX>.
static void emit_lrz_inv(AdrenoCS *cs) {
    AdrenoRegs r; regs_reset(&r);
    REG32(&r, GRAS_LRZ_CNTL, 0, AF(GRAS_LRZ_CNTL, ENABLE, 1));
    REG32(&r, GRAS_LRZ_CNTL2, 0, AF(GRAS_LRZ_CNTL2, DISABLE_ON_WRONG_DIR, 1) | AF(GRAS_LRZ_CNTL2, FC_ENABLE, 1));
    REG32(&r, RB_LRZ_CNTL2, 0, 0);
    cs_crb(cs, &r);
    cs_event(cs, E(LRZ_CACHE_FLUSH));
    regs_reset(&r);
    REG32(&r, GRAS_LRZ_CNTL, 0, 0);
    REG32(&r, GRAS_LRZ_CNTL2, 0, 0);
    REG32(&r, RB_LRZ_CNTL2, 0, 0);
    cs_crb(cs, &r);
}

static uint64_t sp_update_all(void) {
    return AF(SP_UPDATE_CNTL, VS_STATE, 1) | AF(SP_UPDATE_CNTL, HS_STATE, 1) | AF(SP_UPDATE_CNTL, DS_STATE, 1) |
           AF(SP_UPDATE_CNTL, GS_STATE, 1) | AF(SP_UPDATE_CNTL, FS_STATE, 1) | AF(SP_UPDATE_CNTL, CS_STATE, 1);
}

// M.emit_restore: fd6_emit_restore<A8XX> + fd6_emit_static_regs<A8XX> + the sysmem gmem cache config.
static void emit_restore(AdrenoCS *cs, AdrenoAddr border) {
    AdrenoRegs r;
    PKT7(cs, E(CP_SET_MODE), 0);
    cs_thread_br(cs);
    emit_lrz_inv(cs);
    cs_event(cs, E(CCU_INVALIDATE_COLOR));
    cs_event(cs, E(CCU_INVALIDATE_DEPTH));
    cs_pkt7(cs, E(CP_CCHE_INVALIDATE), NULL, 0);
    cs_event(cs, E(CACHE_INVALIDATE7));
    cs_wfi(cs);
    regs_reset(&r);
    REG32(&r, SP_UPDATE_CNTL, 0, sp_update_all());
    cs_pkt4(cs, &r);
    cs_wfi(cs);
    // fd6_emit_static_non_context_regs
    regs_reset(&r);
#if !(defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX)
    for (unsigned i = 0; i < 6; i++) REG32(&r, GRAS_BIN_FOVEAT_XY_FDM_OFFSET, i, 0);
#endif
    REG32(&r, RB_UNKNOWN_8818, 0, 0);
    REG32(&r, RB_UNKNOWN_8819, 0, 0);
    REG32(&r, RB_UNKNOWN_881A, 0, 0);
    REG32(&r, RB_UNKNOWN_881B, 0, 0);
    REG32(&r, RB_UNKNOWN_881C, 0, 0);
    REG32(&r, RB_UNKNOWN_881D, 0, 0);
    REG32(&r, RB_UNKNOWN_881E, 0, 0);
    REG32(&r, RB_LRZ_CNTL2, 0, 0);
#if !(defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX)
    REG32(&r, RB_RESOLVE_CNTL_5, 0, 1);
#endif
    REG32(&r, SP_UNKNOWN_AB01, 0, 0);
    REG32(&r, SP_HLSQ_MODE_CNTL, 0, 0);
#if !(defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX)
    REG32(&r, SP_UNKNOWN_AB23, 0, 0);
#endif
    REG32(&r, TPL1_PS_ROTATION_CNTL, 0, 4);
    REG32(&r, TPL1_PS_SWIZZLE_CNTL, 0, 0);
#if defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX
    REG32(&r, PC_MODE_CNTL, 0, 0x00001F1F);
#else
    REG32(&r, PC_UNKNOWN_980B, 0, 0x00800280);
    REG32(&r, PC_MODE_CNTL, 0, 0x00003F00);
#endif
    REG32(&r, SP_PERFCTR_SHADER_MASK, 0, AF(SP_PERFCTR_SHADER_MASK, VS, 1) | AF(SP_PERFCTR_SHADER_MASK, HS, 1) |
          AF(SP_PERFCTR_SHADER_MASK, DS, 1) | AF(SP_PERFCTR_SHADER_MASK, GS, 1) | AF(SP_PERFCTR_SHADER_MASK, FS, 1) |
          AF(SP_PERFCTR_SHADER_MASK, CS, 1));
    REG32(&r, GRAS_SC_SCREEN_SCISSOR_CNTL, 0, 0);
    REG32(&r, GRAS_BIN_FOVEAT, 0, 0);
    REG32(&r, RB_BIN_FOVEAT, 0, 0);
    REG32(&r, RB_A2D_DEST_BUFFER_ARRAY_PITCH, 0, 0);
    cs_ncrb(cs, &r);
    // fd6_emit_static_context_regs<A8XX>
    regs_reset(&r);
    REG32(&r, SP_GFX_USIZE, 0, 0);
    REG32(&r, TPL1_PS_ROTATION_CNTL, 0, 0);
    REG32(&r, SP_UNKNOWN_A9A8, 0, 0);
    REG32(&r, VFD_MODE_CNTL, 0, AF(VFD_MODE_CNTL, VERTEX, 1) | AF(VFD_MODE_CNTL, INSTANCE, 1));
    REG32(&r, RB_MODE_CNTL, 0, 0x10);
    REG32(&r, GRAS_LRZ_PS_INPUT_CNTL, 0, 0);
    REG32(&r, GRAS_LRZ_PS_SAMPLEFREQ_CNTL, 0, 0);
    REG32(&r, GRAS_MODE_CNTL, 0, 0x2);
    REG32(&r, RB_UNKNOWN_8818, 0, 0);
    REG32(&r, VPC_REPLACE_MODE_CNTL, 0, 0);
    REG32(&r, VPC_ROTATION_CNTL, 0, 0);
    REG32(&r, VPC_SO_OVERRIDE, 0, AF(VPC_SO_OVERRIDE, DISABLE, 1));
    REG32(&r, VPC_RAST_STREAM_CNTL, 0, 0);
    REG32(&r, PC_STEREO_RENDERING_CNTL, 0, 0);
    REG32(&r, TPL1_PS_SWIZZLE_CNTL, 0, 0);
    REG32(&r, GRAS_SU_CONSERVATIVE_RAS_CNTL, 0, 0);
    REG32(&r, GRAS_SU_VS_SIV_CNTL, 0, 0);
    REG32(&r, GRAS_SC_CNTL, 0, 0);
    REG32(&r, SP_REG_PROG_ID_3, 0, AF(SP_REG_PROG_ID_3, LINELENGTHREGID, 0xFC) |
          AF(SP_REG_PROG_ID_3, FOVEATIONQUALITYREGID, 0xFC));
    REG32(&r, VFD_RENDER_MODE, 0, AF(VFD_RENDER_MODE, RENDER_MODE, E(RENDERING_PASS)));
    REG32(&r, VFD_STEREO_RENDERING_CNTL, 0, 0);
    REG32(&r, VPC_SO_CNTL, 0, 0);
    REG32(&r, GRAS_LRZ_CNTL, 0, 0);
    REG32(&r, GRAS_LRZ_CNTL2, 0, 0);
    REG32(&r, RB_LRZ_CNTL, 0, 0);
    REG32(&r, RB_DEPTH_PLANE_CNTL, 0, 0);
    REG32(&r, GRAS_SU_DEPTH_PLANE_CNTL, 0, 0);
    for (unsigned i = 0; i < 32; i++) REG32(&r, VFD_VERTEX_BUFFER_SIZE, i, AF(VFD_VERTEX_BUFFER_SIZE, VALUE, 0));
    REGADDR(&r, TPL1_GFX_BORDER_COLOR_BASE, 0, 0, border);
    REGADDR(&r, TPL1_CS_BORDER_COLOR_BASE, 0, 0, border);
    REG32(&r, PC_DGEN_SU_CONSERVATIVE_RAS_CNTL, 0, 0);
    REG32(&r, VPC_UNKNOWN_CNTL, 0, 0);
    REG32(&r, PC_HS_BUFFER_SIZE, 0, 0x40000);
    REG32(&r, PC_TF_BUFFER_SIZE, 0, 0x4040);
    REG32(&r, GRAS_LRZ_QUALITY_LOOKUP_TABLE_REG, 0, 0x09510840);
    REG32(&r, GRAS_LRZ_QUALITY_LOOKUP_TABLE_REG, 1, 0x00000A62);
    REG32(&r, SP_PS_CNTL_0, 0, 0);
    cs_crb(cs, &r);
    PKT7(cs, E(CP_SET_DRAW_STATE), PF(CP_SET_DRAW_STATE__0, DISABLE_ALL_GROUPS, 1), 0, 0);
    emit_gmem_cache_cntl_sysmem(cs);
}

static uint64_t rb_buffer_cntl_sysmem(void) {
    return AF(RB_BUFFER_CNTL, Z_SYSMEM, 1) | AF(RB_BUFFER_CNTL, S_SYSMEM, 1) | AF(RB_BUFFER_CNTL, RT0_SYSMEM, 1) |
           AF(RB_BUFFER_CNTL, RT1_SYSMEM, 1) | AF(RB_BUFFER_CNTL, RT2_SYSMEM, 1) | AF(RB_BUFFER_CNTL, RT3_SYSMEM, 1) |
           AF(RB_BUFFER_CNTL, RT4_SYSMEM, 1) | AF(RB_BUFFER_CNTL, RT5_SYSMEM, 1) | AF(RB_BUFFER_CNTL, RT6_SYSMEM, 1) |
           AF(RB_BUFFER_CNTL, RT7_SYSMEM, 1);
}

// M.emit_static_binning_regs: fd7_emit_static_binning_regs<A8XX>(gmem=false).
static void emit_static_binning_regs(AdrenoCS *cs) {
    AdrenoRegs r; regs_reset(&r);
    REG32(&r, RB_BUFFER_CNTL, 0, rb_buffer_cntl_sysmem());
    REG32(&r, GRAS_LRZ_CB_CNTL, 0, 0);
    REG32(&r, GRAS_MODE_CNTL, 0, 0x2);
    REG32(&r, RB_CLEAR_TARGET, 0, AF(RB_CLEAR_TARGET, CLEAR_MODE, E(CLEAR_MODE_SYSMEM)));
    cs_ncrb(cs, &r);
}

// M.emit_lrz_off: emit_lrz with no depth buffer, every LRZ buffer register zero.
static void emit_lrz_off(AdrenoCS *cs) {
    AdrenoRegs r; regs_reset(&r);
    REG64(&r, GRAS_LRZ_BUFFER_BASE, 0, 0);
    REG32(&r, GRAS_LRZ_BUFFER_PITCH, 0, 0);
    REG32(&r, GRAS_LRZ_VIEW_INFO, 0, 0);
    REG64(&r, GRAS_LRZ_FAST_CLEAR_BUFFER_BASE, 0, 0);
    REG32(&r, GRAS_LRZ_DEPTH_BUFFER_INFO, 0, 0);
    REG32(&r, GRAS_LRZ_CNTL2, 0, 0);
#if !(defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX)
    REG32(&r, GRAS_LRZ_BUFFER_SLICE_PITCH, 0, 0);
#endif
    cs_crb(cs, &r);
}

// M.emit_flushes: fd6_emit_flushes<A8XX>. invCache is FD6_INVALIDATE_CACHE (FD_CACHE_INVALIDATE: CACHE_INVALIDATE7 on
// a7xx/a8xx), which only the framebuffer-fetch barrier uses.
typedef struct { BOOL ccuColor, invCcuColor, ccuDepth, invCcuDepth, cache, invCche, wfi, invCache; } AdrenoFlushes;
static void emit_flushes(AdrenoCS *cs, AdrenoFlushes f) {
    if (f.ccuColor || f.invCcuColor) cs_event(cs, E(CCU_CLEAN_COLOR));
    if (f.ccuDepth || f.invCcuDepth) cs_event(cs, E(CCU_CLEAN_DEPTH));
    if (f.invCcuColor) cs_event(cs, E(CCU_INVALIDATE_COLOR));
    if (f.invCcuDepth) cs_event(cs, E(CCU_INVALIDATE_DEPTH));
    if (f.cache) cs_event(cs, E(CACHE_CLEAN));
    if (f.invCache) cs_event(cs, E(CACHE_INVALIDATE7));
    cs_event(cs, E(DUMMY_EVENT));
    cs_event(cs, E(SUBPASS_FENCE));
    cs_event(cs, E(DUMMY_EVENT));
    if (f.invCche) { cs_wfi(cs); cs_pkt7(cs, E(CP_CCHE_INVALIDATE), NULL, 0); }
    if (f.wfi) cs_wfi(cs);
}

// docs/ADRENO-WINDOWSERVER-TARGETS-20261017.md C: the render-target formats the IB builder renders, from q1n1's
// RT_HW/TEX_HW (fd6_format_table.c): RB format, swap, bytes per pixel, 2D IFMT, and whether MRT0 is sRGB-encoded
// (RB_SRGB_CNTL/SP_SRGB_CNTL). RGBA swaps WZYX, BGRA swaps WXYZ.
// integer (agents/gfx-correctness FAILURE-MODES.md F2): 1 UINT, 2 SINT targets (SP_PS_MRT_REG COLOR_UINT/COLOR_SINT, the
// 2D clear's integer output type, blending off); 0 for every normalised and float format.
typedef struct { uint64_t rb, swap, cpp, ifmt; BOOL srgb; uint8_t integer; } AdrenoTargetFormat;
static BOOL AdrenoTargetFormatOf(MTLPixelFormat f, AdrenoTargetFormat *out) {
    switch (f) {
        case MTLPixelFormatBGRA8Unorm: *out = (AdrenoTargetFormat){E(FMT6_8_8_8_8_UNORM), E(WXYZ), 4, E(R2D_UNORM8), NO}; return YES;
        case MTLPixelFormatBGRA8Unorm_sRGB: *out = (AdrenoTargetFormat){E(FMT6_8_8_8_8_UNORM), E(WXYZ), 4, E(R2D_UNORM8), YES}; return YES;
        case MTLPixelFormatRGBA8Unorm: *out = (AdrenoTargetFormat){E(FMT6_8_8_8_8_UNORM), E(WZYX), 4, E(R2D_UNORM8), NO}; return YES;
        case MTLPixelFormatRGBA8Unorm_sRGB: *out = (AdrenoTargetFormat){E(FMT6_8_8_8_8_UNORM), E(WZYX), 4, E(R2D_UNORM8), YES}; return YES;
        case MTLPixelFormatRGBA16Float:
            *out = (AdrenoTargetFormat){E(FMT6_16_16_16_16_FLOAT), E(WZYX), 8, E(R2D_FLOAT16), NO}; return YES;
        // One- and two-channel targets (CoreAnimation's masks, WindowServer's second attachments; v18): the RB format
        // carries the channels, the clear words' unused channels are ignored.
        case MTLPixelFormatR8Unorm: *out = (AdrenoTargetFormat){E(FMT6_8_UNORM), E(WZYX), 1, E(R2D_UNORM8), NO}; return YES;
        case MTLPixelFormatRG8Unorm: *out = (AdrenoTargetFormat){E(FMT6_8_8_UNORM), E(WZYX), 2, E(R2D_UNORM8), NO}; return YES;
        case MTLPixelFormatR16Float: *out = (AdrenoTargetFormat){E(FMT6_16_FLOAT), E(WZYX), 2, E(R2D_FLOAT16), NO}; return YES;
        case MTLPixelFormatRG16Float: *out = (AdrenoTargetFormat){E(FMT6_16_16_FLOAT), E(WZYX), 4, E(R2D_FLOAT16), NO}; return YES;
        // Packed 10:10:10:2 (v35: ControlCenter's 'l10r' status items). fd6_format_table.c: B10G10R10A2_UNORM and
        // R10G10B10A2_UNORM render as FMT6_10_10_10_2_UNORM_DEST, swap WXYZ / WZYX; fd6_ifmt gives R2D_FLOAT16. Metal
        // (measured on the M3 Max): BGR10A2Unorm keeps blue in bits 0..9 and red in 20..29, RGB10A2Unorm red in 0..9.
        case MTLPixelFormatBGR10A2Unorm:
            *out = (AdrenoTargetFormat){E(FMT6_10_10_10_2_UNORM_DEST), E(WXYZ), 4, E(R2D_FLOAT16), NO}; return YES;
        case MTLPixelFormatRGB10A2Unorm:
            *out = (AdrenoTargetFormat){E(FMT6_10_10_10_2_UNORM_DEST), E(WZYX), 4, E(R2D_FLOAT16), NO}; return YES;
        // F2: integer targets (Core Animation's rim/brim passes render RG16Uint; fd6_format_table.c, fd6_ifmt).
#define INT_TARGET(MTL, FMT, CPP, IFMT, KIND) case MTLPixelFormat##MTL: \
            *out = (AdrenoTargetFormat){E(FMT), E(WZYX), CPP, E(IFMT), NO, KIND}; return YES;
        INT_TARGET(R8Uint, FMT6_8_UINT, 1, R2D_INT8, 1) INT_TARGET(R8Sint, FMT6_8_SINT, 1, R2D_INT8, 2)
        INT_TARGET(RG8Uint, FMT6_8_8_UINT, 2, R2D_INT8, 1) INT_TARGET(RG8Sint, FMT6_8_8_SINT, 2, R2D_INT8, 2)
        INT_TARGET(RGBA8Uint, FMT6_8_8_8_8_UINT, 4, R2D_INT8, 1) INT_TARGET(RGBA8Sint, FMT6_8_8_8_8_SINT, 4, R2D_INT8, 2)
        INT_TARGET(R16Uint, FMT6_16_UINT, 2, R2D_INT16, 1) INT_TARGET(R16Sint, FMT6_16_SINT, 2, R2D_INT16, 2)
        INT_TARGET(RG16Uint, FMT6_16_16_UINT, 4, R2D_INT16, 1) INT_TARGET(RG16Sint, FMT6_16_16_SINT, 4, R2D_INT16, 2)
        INT_TARGET(RGBA16Uint, FMT6_16_16_16_16_UINT, 8, R2D_INT16, 1) INT_TARGET(RGBA16Sint, FMT6_16_16_16_16_SINT, 8, R2D_INT16, 2)
        INT_TARGET(R32Uint, FMT6_32_UINT, 4, R2D_INT32, 1) INT_TARGET(R32Sint, FMT6_32_SINT, 4, R2D_INT32, 2)
        INT_TARGET(RG32Uint, FMT6_32_32_UINT, 8, R2D_INT32, 1) INT_TARGET(RG32Sint, FMT6_32_32_SINT, 8, R2D_INT32, 2)
        INT_TARGET(RGBA32Uint, FMT6_32_32_32_32_UINT, 16, R2D_INT32, 1) INT_TARGET(RGBA32Sint, FMT6_32_32_32_32_SINT, 16, R2D_INT32, 2)
#undef INT_TARGET
        default: return NO;
    }
}
// M.emit_2d_clear: fd6_clear_surface<A8XX> as emit_sysmem_clears calls it (8888 linear destination).
static void emit_2d_clear(AdrenoCS *cs, AdrenoAddr destination, uint64_t pitch, const AdrenoTargetFormat *f, uint32_t x,
                          uint32_t y, uint32_t w, uint32_t h, const uint32_t rgba[4]) {
    AdrenoRegs r;
    cs_marker(cs, E(RM6_BLIT2DSCALE));
    regs_reset(&r);
    REG32(&r, GRAS_A2D_DEST_TL, 0, AF(GRAS_A2D_DEST_TL, X, x) | AF(GRAS_A2D_DEST_TL, Y, y));
    REG32(&r, GRAS_A2D_DEST_BR, 0, AF(GRAS_A2D_DEST_BR, X, x + w - 1) | AF(GRAS_A2D_DEST_BR, Y, y + h - 1));
    REG32(&r, RB_A2D_CLEAR_COLOR_DW0, 0, rgba[0]);
    REG32(&r, RB_A2D_CLEAR_COLOR_DW1, 0, rgba[1]);
    REG32(&r, RB_A2D_CLEAR_COLOR_DW2, 0, rgba[2]);
    REG32(&r, RB_A2D_CLEAR_COLOR_DW3, 0, rgba[3]);
    // M.blit_setup_regs(solid): emit_blit_setup<A8XX>(format, IFMT); 8888 is FMT6_8_8_8_8_UNORM with R2D_UNORM8
    REG32(&r, RB_A2D_BLT_CNTL, 0, AF(RB_A2D_BLT_CNTL, ROTATE, E(ROTATE_0)) | AF(RB_A2D_BLT_CNTL, SOLID_COLOR, 1) |
          AF(RB_A2D_BLT_CNTL, COLOR_FORMAT, f->rb) | AF(RB_A2D_BLT_CNTL, MASK, 0xF) | AF(RB_A2D_BLT_CNTL, IFMT, f->ifmt));
    REG32(&r, GRAS_A2D_BLT_CNTL, 0, AF(GRAS_A2D_BLT_CNTL, ROTATE, E(ROTATE_0)) | AF(GRAS_A2D_BLT_CNTL, SOLID_COLOR, 1) |
          AF(GRAS_A2D_BLT_CNTL, COLOR_FORMAT, f->rb) | AF(GRAS_A2D_BLT_CNTL, MASK, 0xF) | AF(GRAS_A2D_BLT_CNTL, IFMT, f->ifmt));
    REG32(&r, TPL1_A2D_BLT_CNTL, 0, AF(TPL1_A2D_BLT_CNTL, TYPE, E(A6XX_TEX_2D)));
    // emit_blit_setup: SP_A2D_OUTPUT_INFO takes FMT6_16_16_16_16_FLOAT for a 10_10_10_2_UNORM_DEST destination.
    const uint64_t outFormat = f->rb == E(FMT6_10_10_10_2_UNORM_DEST) ? E(FMT6_16_16_16_16_FLOAT) : f->rb;
    // F2: integer targets take the raw words through the 2D engine's integer output (Turnip r2d_setup_common).
    const uint64_t outType = f->integer == 1 ? E(OUTPUT_IFMT_2D_UINT) : f->integer == 2 ? E(OUTPUT_IFMT_2D_SINT) : E(OUTPUT_IFMT_2D_FLOAT);
    REG32(&r, SP_A2D_OUTPUT_INFO, 0, AF(SP_A2D_OUTPUT_INFO, IFMT_TYPE, outType) |
          AF(SP_A2D_OUTPUT_INFO, COLOR_FORMAT, outFormat) | AF(SP_A2D_OUTPUT_INFO, MASK, 0xF));
    REG32(&r, RB_A2D_PIXEL_CNTL, 0, AF(RB_A2D_PIXEL_CNTL, PIXEL_OP, E(PIXEL_OP_DISABLED)));
    cs_ncrb(cs, &r);
    // M.dst_regs: emit_blit_dst<A8XX> for a linear surface (no UBWC)
    regs_reset(&r);
    REG32(&r, RB_A2D_DEST_BUFFER_INFO, 0, AF(RB_A2D_DEST_BUFFER_INFO, COLOR_FORMAT, f->rb) |
          AF(RB_A2D_DEST_BUFFER_INFO, TILE_MODE, E(TILE6_LINEAR)) | AF(RB_A2D_DEST_BUFFER_INFO, COLOR_SWAP, f->swap) |
          AF(RB_A2D_DEST_BUFFER_INFO, SAMPLES, E(MSAA_ONE)));
    REGADDR(&r, RB_A2D_DEST_BUFFER_BASE, 0, 0, destination);
    REG32(&r, RB_A2D_DEST_BUFFER_PITCH, 0, AFS(RB_A2D_DEST_BUFFER_PITCH, VALUE, pitch));
    cs_ncrb(cs, &r);
    cs_event(cs, E(DEBUG_LABEL));
    PKT7(cs, E(CP_BLIT), PF(CP_BLIT_0, OP, E(BLIT_OP_SCALE)));
}

// AdrenoTextureBindings.h. fd6_pipe2depth, fd6_color_format and fd6_ifmt per format; fdl6_tile_alignment and
// fdl6_layout_image for one TILE6_3 level: pitch align(width * cpp, 256), rows align(height, 16).
BOOL AdrenoZSLayoutOf(MTLPixelFormat f, NSUInteger w, NSUInteger h, AdrenoZSLayout *out) {
    AdrenoZSLayout z;
    switch (f) {
        case MTLPixelFormatDepth16Unorm:
            z = (AdrenoZSLayout){E(DEPTH6_16), E(FMT6_16_UNORM), E(FMT6_16_UNORM), E(R2D_FLOAT32), 2, 0, 0, YES, NO, NO}; break;
        case MTLPixelFormatDepth32Float:
            z = (AdrenoZSLayout){E(DEPTH6_32), E(FMT6_32_FLOAT), E(FMT6_32_FLOAT), E(R2D_FLOAT32), 4, 0, 0, YES, NO, NO}; break;
        case MTLPixelFormatStencil8:
            z = (AdrenoZSLayout){E(DEPTH6_24_8), E(FMT6_Z24_UNORM_S8_UINT_AS_R8G8B8A8), E(FMT6_Z24_UNORM_S8_UINT), E(R2D_INT8),
                                 4, 0, 0, NO, YES, YES}; break;
        case MTLPixelFormatDepth32Float_Stencil8:
            z = (AdrenoZSLayout){E(DEPTH6_24_8), E(FMT6_Z24_UNORM_S8_UINT_AS_R8G8B8A8), E(FMT6_Z24_UNORM_S8_UINT), E(R2D_INT8),
                                 4, 0, 0, YES, YES, YES}; break;
        default: return NO;
    }
    if (!w || !h || w > 16384 || h > 16384) return NO;
    z.pitch = ((uint64_t)w * z.cpp + 255) & ~(uint64_t)255;
    z.layerBytes = z.pitch * (((uint64_t)h + 15) & ~(uint64_t)15);
    if (out) *out = z;
    return YES;
}

// emit_sysmem_clears' depth/stencil half: fd6_clear_surface on the zsbuf (emit_clear_color's words, emit_blit_setup,
// emit_blit_dst on the TILE6_3 buffer, which takes WZYX like every tiled destination). keep: 0 writes every byte;
// 1 keeps the packed stencil byte (a depth-only clear), 2 keeps the depth bytes (a stencil-only clear), with
// emit_blit_setup's Z24_UNORM_S8_UINT PIXEL_OP_BLENDING factors.
static void emit_2d_clear_zs(AdrenoCS *cs, AdrenoAddr destination, const AdrenoZSLayout *z, uint32_t w, uint32_t h,
                             const uint32_t words[4], int keep) {
    AdrenoRegs r;
    cs_marker(cs, E(RM6_BLIT2DSCALE));
    regs_reset(&r);
    REG32(&r, GRAS_A2D_DEST_TL, 0, AF(GRAS_A2D_DEST_TL, X, 0) | AF(GRAS_A2D_DEST_TL, Y, 0));
    REG32(&r, GRAS_A2D_DEST_BR, 0, AF(GRAS_A2D_DEST_BR, X, w - 1) | AF(GRAS_A2D_DEST_BR, Y, h - 1));
    REG32(&r, RB_A2D_CLEAR_COLOR_DW0, 0, words[0]);
    REG32(&r, RB_A2D_CLEAR_COLOR_DW1, 0, words[1]);
    REG32(&r, RB_A2D_CLEAR_COLOR_DW2, 0, words[2]);
    REG32(&r, RB_A2D_CLEAR_COLOR_DW3, 0, words[3]);
    REG32(&r, RB_A2D_BLT_CNTL, 0, AF(RB_A2D_BLT_CNTL, ROTATE, E(ROTATE_0)) | AF(RB_A2D_BLT_CNTL, SOLID_COLOR, 1) |
          AF(RB_A2D_BLT_CNTL, COLOR_FORMAT, z->blitFormat) | AF(RB_A2D_BLT_CNTL, MASK, 0xF) | AF(RB_A2D_BLT_CNTL, IFMT, z->ifmt));
    REG32(&r, GRAS_A2D_BLT_CNTL, 0, AF(GRAS_A2D_BLT_CNTL, ROTATE, E(ROTATE_0)) | AF(GRAS_A2D_BLT_CNTL, SOLID_COLOR, 1) |
          AF(GRAS_A2D_BLT_CNTL, COLOR_FORMAT, z->blitFormat) | AF(GRAS_A2D_BLT_CNTL, MASK, 0xF) | AF(GRAS_A2D_BLT_CNTL, IFMT, z->ifmt));
    REG32(&r, TPL1_A2D_BLT_CNTL, 0, AF(TPL1_A2D_BLT_CNTL, TYPE, E(A6XX_TEX_2D)));
    REG32(&r, SP_A2D_OUTPUT_INFO, 0, AF(SP_A2D_OUTPUT_INFO, IFMT_TYPE, E(OUTPUT_IFMT_2D_FLOAT)) |
          AF(SP_A2D_OUTPUT_INFO, COLOR_FORMAT, z->blitFormat) | AF(SP_A2D_OUTPUT_INFO, MASK, 0xF));
    uint64_t pixel = AF(RB_A2D_PIXEL_CNTL, PIXEL_OP, E(PIXEL_OP_DISABLED));
    if (keep == 1)         // FD_BUFFER_DEPTH: preserve the stencil channel
        pixel = AF(RB_A2D_PIXEL_CNTL, PIXEL_OP, E(PIXEL_OP_BLENDING)) | AF(RB_A2D_PIXEL_CNTL, COLOR_SRC_FACTOR, E(FACTOR_ONE)) |
                AF(RB_A2D_PIXEL_CNTL, ALPHA_DST_FACTOR, E(FACTOR_ONE));
    else if (keep == 2)    // FD_BUFFER_STENCIL: preserve the depth channels
        pixel = AF(RB_A2D_PIXEL_CNTL, PIXEL_OP, E(PIXEL_OP_BLENDING)) | AF(RB_A2D_PIXEL_CNTL, COLOR_DST_FACTOR, E(FACTOR_ONE)) |
                AF(RB_A2D_PIXEL_CNTL, ALPHA_SRC_FACTOR, E(FACTOR_ONE));
    REG32(&r, RB_A2D_PIXEL_CNTL, 0, pixel);
    cs_ncrb(cs, &r);
    regs_reset(&r);
    REG32(&r, RB_A2D_DEST_BUFFER_INFO, 0, AF(RB_A2D_DEST_BUFFER_INFO, COLOR_FORMAT, z->destFormat) |
          AF(RB_A2D_DEST_BUFFER_INFO, TILE_MODE, E(TILE6_3)) | AF(RB_A2D_DEST_BUFFER_INFO, COLOR_SWAP, E(WZYX)) |
          AF(RB_A2D_DEST_BUFFER_INFO, SAMPLES, E(MSAA_ONE)));
    REGADDR(&r, RB_A2D_DEST_BUFFER_BASE, 0, 0, destination);
    REG32(&r, RB_A2D_DEST_BUFFER_PITCH, 0, AFS(RB_A2D_DEST_BUFFER_PITCH, VALUE, z->pitch));
    cs_ncrb(cs, &r);
    cs_event(cs, E(DEBUG_LABEL));
    PKT7(cs, E(CP_BLIT), PF(CP_BLIT_0, OP, E(BLIT_OP_SCALE)));
}

// Metal's colour write mask (Red 8, Green 4, Blue 2, Alpha 1) as RB_MRT_CONTROL.COMPONENT_ENABLE / pipe colormask
// (R 1, G 2, B 4, A 8).
static uint64_t AdrenoComponentMask(MTLColorWriteMask m) {
    return ((m & MTLColorWriteMaskRed) ? 1 : 0) | ((m & MTLColorWriteMaskGreen) ? 2 : 0) |
           ((m & MTLColorWriteMaskBlue) ? 4 : 0) | ((m & MTLColorWriteMaskAlpha) ? 8 : 0);
}
static uint64_t AdrenoCompareFunc(MTLCompareFunction f) {       // adreno_compare_func, the same order as Metal's
    switch (f) {
        case MTLCompareFunctionNever: return E(FUNC_NEVER);
        case MTLCompareFunctionLess: return E(FUNC_LESS);
        case MTLCompareFunctionEqual: return E(FUNC_EQUAL);
        case MTLCompareFunctionLessEqual: return E(FUNC_LEQUAL);
        case MTLCompareFunctionGreater: return E(FUNC_GREATER);
        case MTLCompareFunctionNotEqual: return E(FUNC_NOTEQUAL);
        case MTLCompareFunctionGreaterEqual: return E(FUNC_GEQUAL);
        case MTLCompareFunctionAlways: return E(FUNC_ALWAYS);
    }
    AdrenoDrawRefuse(@"compare function %lu", (unsigned long)f);
}
static uint64_t AdrenoStencilOp(MTLStencilOperation o) {         // adreno_stencil_op (fd_stencil_op's targets)
    switch (o) {
        case MTLStencilOperationKeep: return E(STENCIL_KEEP);
        case MTLStencilOperationZero: return E(STENCIL_ZERO);
        case MTLStencilOperationReplace: return E(STENCIL_REPLACE);
        case MTLStencilOperationIncrementClamp: return E(STENCIL_INCR_CLAMP);
        case MTLStencilOperationDecrementClamp: return E(STENCIL_DECR_CLAMP);
        case MTLStencilOperationInvert: return E(STENCIL_INVERT);
        case MTLStencilOperationIncrementWrap: return E(STENCIL_INCR_WRAP);
        case MTLStencilOperationDecrementWrap: return E(STENCIL_DECR_WRAP);
    }
    AdrenoDrawRefuse(@"stencil operation %lu", (unsigned long)o);
}

// M.guardband: fd_calc_guardband (freedreno_guardband.h), a4xx+ limits.
static uint32_t AdrenoGuardband(double offset, double scale) {
    const double gbMin = -32768.0, gbMax = 32767.0;
    double lo = (gbMin - offset) / fabs(scale), hi = (gbMax - offset) / fabs(scale);
    double adj = fmin(-lo, hi);
    if (adj < 1.0 || isinf(adj)) return 0x1FF;
    int exp = 0;
    double mant = frexp(adj, &exp);
    if (exp <= 0 || exp > 8) return 0x1FF;
    return (uint32_t)(((exp - 1) << 6) | ((int)trunc(mant * (1 << 7)) - (1 << 6)));
}

// The measured Metal clear conversion (AdrenoFillCommands.m clearChannel, qualified against AGX in
// qualify-adreno-texture-clear.py): float before UNorm packing. q1n1's unorm8 rounds the same way in double
// precision; the two differ only where x * 255 rounds differently in float and double.
static uint32_t AdrenoClearByte(double value) {
    if (!isfinite(value)) AdrenoDrawRefuse(@"clear colour components must be finite");
    float clipped = (float)fmin(1.0, fmax(0.0, value));
    return (uint32_t)floorf(clipped * 255.0f + 0.5f);
}

// IEC 61966-2-1 encoding of a linear clear component, the value a sRGB target stores.
static double AdrenoLinearToSRGB(double value) {
    if (!isfinite(value)) AdrenoDrawRefuse(@"clear colour components must be finite");
    double x = fmin(1.0, fmax(0.0, value));
    return x <= 0.0031308 ? 12.92 * x : 1.055 * pow(x, 1.0 / 2.4) - 0.055;
}
// RB_A2D_CLEAR_COLOR_DWn for the target: RGBA order (the swap applies on output). UNORM8 targets take Metal's byte
// rounding, sRGB ones the encoded value written through the plain UNORM path (the 2D destination's SRGB bit stays
// clear, so nothing encodes twice), RGBA16Float one IEEE half per word (Mesa r2d_clear_value, R2D_FLOAT16).
static void AdrenoClearWords(const AdrenoTargetFormat *f, MTLClearColor c, uint32_t words[4]) {
    const double rgba[4] = {c.red, c.green, c.blue, c.alpha};
    for (int i = 0; i < 4; i++) {
        if (f->integer) {
            // F2: the integer value (Metal converts the double clear colour to the integer format: truncation toward zero,
            // clamped to the channel's range), as raw words (Turnip r2d_clear_value: color.uint32).
            if (!isfinite(rgba[i])) AdrenoDrawRefuse(@"clear colour components must be finite");
            const unsigned bits = f->ifmt == E(R2D_INT8) ? 8 : f->ifmt == E(R2D_INT16) ? 16 : 32;
            const double lo = f->integer == 2 ? -ldexp(1.0, (int)bits - 1) : 0.0;
            const double hi = f->integer == 2 ? ldexp(1.0, (int)bits - 1) - 1 : ldexp(1.0, (int)bits) - 1;
            const double v = fmin(hi, fmax(lo, trunc(rgba[i])));
            words[i] = f->integer == 2 ? (uint32_t)(int32_t)v : (uint32_t)v;
        } else if (f->ifmt == E(R2D_FLOAT16)) {
            if (!isfinite(rgba[i])) AdrenoDrawRefuse(@"clear colour components must be finite");
            // A UNORM 10:10:10:2 target clears through the half path: the value Metal stores is the clamped one.
            const double v = f->rb == E(FMT6_10_10_10_2_UNORM_DEST) ? fmin(1.0, fmax(0.0, rgba[i])) : rgba[i];
            _Float16 h = (_Float16)v;
            uint16_t bits; memcpy(&bits, &h, sizeof bits);
            words[i] = bits;
        } else {
            words[i] = AdrenoClearByte(f->srgb && i < 3 ? AdrenoLinearToSRGB(rgba[i]) : rgba[i]);
        }
    }
}
