// SPDX-License-Identifier: MIT
// Queued copies and mipmap generation (AdrenoBlitPass): resource backing ranges, 2D blit formats, copy streams.
// Part of AdrenoDrawCommands.m's translation unit, #included there in order; never compiled on its own.

// ================================================================================================================
// Queued copies. Failure inventory: docs/ADRENO-BLIT-ENCODING-E2E-20261019.md.
// ================================================================================================================
enum { ADRENO_BLIT_BOUNDARY_DWORDS = 64 };
_Static_assert(ADRENO_BLIT_MAX_SPANS * 2u <= ADRENO_IB_MAX_RELOCS, "blit relocation capacity");
_Static_assert(ADRENO_BLIT_BOUNDARY_DWORDS + ADRENO_BLIT_MAX_SPANS * 6u <= ADRENO_IB_MAX_DWORDS,
               "blit packet capacity");

// Record mapped-address metadata only; never inspect the bytes. This detects
// overlapping no-copy buffers whose native resource IDs differ.
static void AdrenoBlitMappedRange(NSMutableArray *ranges, const void *pointer, uint64_t bytes, BOOL destination) {
    if (!pointer || !bytes) return;
    uint64_t start=(uintptr_t)pointer;
    if (bytes>UINTPTR_MAX-start) AdrenoDrawRefuse(@"blit mapped backing range overflows");
    [ranges addObject:@[@(start),@(start+bytes),@(destination)]];
}

static void AdrenoBlitBacking(id resource, id<MTLDevice> device, NSMutableSet *tokens,
                              NSHashTable *seen, NSMutableArray *ranges, BOOL destination, unsigned depth) {
    if (!resource || [seen containsObject:resource]) return;
    if (depth>=16 || ![resource isKindOfClass:[IOGPUMetalResource class]] ||
        [(IOGPUMetalResource *)resource device]!=device)
        AdrenoDrawRefuse(@"blit backing chain is too deep, foreign or not native");
    [seen addObject:resource];
    [tokens addObject:[NSString stringWithFormat:@"object:%p",(__bridge void *)resource]];
    uint32_t rid=[(IOGPUMetalResource *)resource resourceID];
    if (!rid) AdrenoDrawRefuse(@"blit backing has no resource identifier");
    [tokens addObject:[NSString stringWithFormat:@"resource:%u",rid]];
    if ([resource isKindOfClass:[IOGPUMetalBuffer class]]) {
        id<MTLBuffer> buffer=resource;
        AdrenoBlitMappedRange(ranges,buffer.contents,buffer.length,destination);
    } else if ([resource isKindOfClass:[IOGPUMetalTexture class]]) {
        id<MTLTexture> texture=resource;
        IOSurfaceRef surface=texture.iosurface;
        if (surface) {
            [tokens addObject:[NSString stringWithFormat:@"surface:%u",IOSurfaceGetID(surface)]];
            AdrenoBlitMappedRange(ranges,IOSurfaceGetBaseAddress(surface),IOSurfaceGetAllocSize(surface),destination);
        }
        AdrenoBlitBacking(texture.buffer,device,tokens,seen,ranges,destination,depth+1);
        AdrenoBlitBacking(texture.parentTexture,device,tokens,seen,ranges,destination,depth+1);
    } else {
        AdrenoDrawRefuse(@"blit supports native buffer and texture backing only");
    }
}

// generateMipmapsForTexture: (agents/gfx-correctness FAILURE-MODES.md F1). The 2D engine's formats for a filtered copy
// between two levels of one texture: Turnip blit_format_color / format_to_ifmt (tu_clear_blit.cc), fd6_format_table.c.
// src: TPL1_A2D_SRC_TEXTURE_INFO format; dst: RB_A2D_BLT_CNTL / RB_A2D_DEST_BUFFER_INFO format; out:
// SP_A2D_OUTPUT_INFO format (16_16_16_16_FLOAT for a 10_10_10_2 destination, emit_blit_setup).
typedef struct { uint64_t src, dst, out, swap, ifmt; BOOL srgb, half; } AdrenoBlit2DFormat;
static BOOL AdrenoBlit2DFormatOf(MTLPixelFormat f, AdrenoBlit2DFormat *o) {
    const uint64_t WZYX = E(WZYX), WXYZ = E(WXYZ);
#define B2D(FMT, SWAP, IFMT, SRGB, HALF) do { *o = (AdrenoBlit2DFormat){E(FMT), E(FMT), E(FMT), (SWAP), E(IFMT), (SRGB), (HALF)}; return YES; } while (0)
    switch (f) {
        case MTLPixelFormatBGRA8Unorm: B2D(FMT6_8_8_8_8_UNORM, WXYZ, R2D_UNORM8, NO, NO);
        case MTLPixelFormatBGRA8Unorm_sRGB: B2D(FMT6_8_8_8_8_UNORM, WXYZ, R2D_UNORM8_SRGB, YES, NO);
        case MTLPixelFormatRGBA8Unorm: B2D(FMT6_8_8_8_8_UNORM, WZYX, R2D_UNORM8, NO, NO);
        case MTLPixelFormatRGBA8Unorm_sRGB: B2D(FMT6_8_8_8_8_UNORM, WZYX, R2D_UNORM8_SRGB, YES, NO);
        case MTLPixelFormatR8Unorm: case MTLPixelFormatA8Unorm: B2D(FMT6_8_UNORM, WZYX, R2D_UNORM8, NO, NO);
        case MTLPixelFormatRG8Unorm: B2D(FMT6_8_8_UNORM, WZYX, R2D_UNORM8, NO, NO);
        case MTLPixelFormatR16Float: B2D(FMT6_16_FLOAT, WZYX, R2D_FLOAT16, NO, YES);
        case MTLPixelFormatRG16Float: B2D(FMT6_16_16_FLOAT, WZYX, R2D_FLOAT16, NO, YES);
        case MTLPixelFormatRGBA16Float: B2D(FMT6_16_16_16_16_FLOAT, WZYX, R2D_FLOAT16, NO, YES);
        case MTLPixelFormatR16Unorm: B2D(FMT6_16_UNORM, WZYX, R2D_FLOAT32, NO, NO);
        case MTLPixelFormatRG16Unorm: B2D(FMT6_16_16_UNORM, WZYX, R2D_FLOAT32, NO, NO);
        case MTLPixelFormatRGBA16Unorm: B2D(FMT6_16_16_16_16_UNORM, WZYX, R2D_FLOAT32, NO, NO);
        case MTLPixelFormatR32Float: B2D(FMT6_32_FLOAT, WZYX, R2D_FLOAT32, NO, NO);
        case MTLPixelFormatRG32Float: B2D(FMT6_32_32_FLOAT, WZYX, R2D_FLOAT32, NO, NO);
        case MTLPixelFormatRGBA32Float: B2D(FMT6_32_32_32_32_FLOAT, WZYX, R2D_FLOAT32, NO, NO);
        case MTLPixelFormatBGR10A2Unorm: case MTLPixelFormatRGB10A2Unorm:
            *o = (AdrenoBlit2DFormat){E(FMT6_10_10_10_2_UNORM), E(FMT6_10_10_10_2_UNORM_DEST), E(FMT6_16_16_16_16_FLOAT),
                                      f == MTLPixelFormatBGR10A2Unorm ? WXYZ : WZYX, E(R2D_FLOAT16), NO, NO};
            return YES;
        default: return NO;
    }
#undef B2D
}

@implementation AdrenoBlitPass {
    AdrenoCS *_cs;
}
// F1: level k from level k-1, k = 1..levels-1, each a scaled 2D-engine copy with the bilinear filter (q1n1's
// hardware-proven emit_2d_copy inside emit_nondraw_batch; Turnip tu6_blit_image's r2d path for a scaled linear blit).
// Every level's layout is the one AdrenoTextureWords derives the T#'s level chain from (AdrenoLinearLayoutAtLevel).
+ (instancetype)adrenoMipmapPassWithDevice:(id<MTLDevice>)device texture:(id<MTLTexture>)texture {
    const NSUInteger levels = texture.mipmapLevelCount;
    if (!device || ![texture isKindOfClass:[IOGPUMetalTexture class]] || texture.device != device ||
        texture.textureType != MTLTextureType2D || texture.sampleCount != 1 || texture.arrayLength != 1 ||
        texture.depth != 1 || texture.parentTexture || texture.buffer || levels < 2 || levels > 16 ||
        ![texture respondsToSelector:@selector(adrenoGetLinearLayout:)])
        AdrenoDrawRefuse(@"GPU mipmap generation needs a native single-slice 2D texture of 2..16 levels; texture %@",
                         AdrenoDescribeTarget(texture));
    AdrenoBlit2DFormat bf;
    if (!AdrenoBlit2DFormatOf(texture.pixelFormat, &bf))
        AdrenoDrawRefuse(@"GPU mipmap generation of format %lu is not supported yet", (unsigned long)texture.pixelFormat);
    AdrenoLinearTextureLayout L[16];
    const uint64_t backing = AdrenoGPUBackingSize(texture);
    for (NSUInteger k = 0; k < levels; k++) {
        AdrenoLinearTextureLayout *l = &L[k];
        if (!AdrenoLinearLayoutAtLevel(texture, k, l) || l->format != texture.pixelFormat ||
            l->width != MAX((NSUInteger)1, texture.width >> k) || l->height != MAX((NSUInteger)1, texture.height >> k) ||
            !l->width || !l->height || l->width > 16384 || l->height > 16384 || !l->rowBytes || l->rowBytes % 64 ||
            l->offset % 64 || l->rowBytes > (1u << 21) - 1 || l->allocationBytes != backing || l->offset > backing ||
            l->height > (backing - l->offset) / l->rowBytes)
            AdrenoDrawRefuse(@"GPU mipmap generation: level %lu has no aligned linear layout inside the allocation; texture %@",
                             (unsigned long)k, AdrenoDescribeTarget(texture));
    }
    AdrenoBlitPass *pass = [[self alloc] init];
    AdrenoCS *cs = [AdrenoCS new];
    AdrenoRegs r;
    // emit_nondraw_batch's prologue (restore, LRZ flush, CCU config, static binning regs, render control, LRZ off)
    emit_restore(cs, AdrenoZeroAddr());
    cs_event(cs, E(LRZ_CACHE_FLUSH));
    emit_gmem_cache_cntl_sysmem(cs);
    emit_static_binning_regs(cs);
    regs_reset(&r);
    REG32(&r, RB_RENDER_CNTL, 0, AF(RB_RENDER_CNTL, RASTER_MODE, E(TYPE_TILED)) | AF(RB_RENDER_CNTL, RASTER_DIRECTION, E(LR_TB)));
    REG32(&r, GRAS_SU_RENDER_CNTL, 0, 0);
    cs_crb(cs, &r);
    emit_lrz_off(cs);
    for (NSUInteger k = 1; k < levels; k++) {
        const AdrenoLinearTextureLayout *s = &L[k - 1], *d = &L[k];
        AdrenoAddr src = AdrenoResourceAddr(texture, s->offset, s->rowBytes * s->height, ADRENO_IB_ACCESS_READ,
                                            ADRENO_IB_ALIGN_LOG2_TEXTURE, @"mipmap source level");
        AdrenoAddr dst = AdrenoResourceAddr(texture, d->offset, d->rowBytes * d->height, ADRENO_IB_ACCESS_WRITE,
                                            ADRENO_IB_ALIGN_LOG2_TEXTURE, @"mipmap destination level");
        // emit_2d_copy: emit_setup's flushes, BLIT2DSCALE, sysmem CCU; coordinates (the source rectangle is level k-1,
        // the destination level k: the 2D engine scales) and setup; source (FILTER: bilinear) and destination.
        emit_flushes(cs, (AdrenoFlushes){.ccuColor = YES, .invCcuColor = YES, .ccuDepth = YES, .invCcuDepth = YES});
        cs_marker(cs, E(RM6_BLIT2DSCALE));
        emit_gmem_cache_cntl_sysmem(cs);
        regs_reset(&r);
        REG32(&r, GRAS_A2D_SRC_XMIN, 0, AF(GRAS_A2D_SRC_XMIN, VALUE, 0));
        REG32(&r, GRAS_A2D_SRC_XMAX, 0, AF(GRAS_A2D_SRC_XMAX, VALUE, s->width - 1));
        REG32(&r, GRAS_A2D_SRC_YMIN, 0, AF(GRAS_A2D_SRC_YMIN, VALUE, 0));
        REG32(&r, GRAS_A2D_SRC_YMAX, 0, AF(GRAS_A2D_SRC_YMAX, VALUE, s->height - 1));
        REG32(&r, GRAS_A2D_DEST_TL, 0, AF(GRAS_A2D_DEST_TL, X, 0) | AF(GRAS_A2D_DEST_TL, Y, 0));
        REG32(&r, GRAS_A2D_DEST_BR, 0, AF(GRAS_A2D_DEST_BR, X, d->width - 1) | AF(GRAS_A2D_DEST_BR, Y, d->height - 1));
        REG32(&r, RB_A2D_BLT_CNTL, 0, AF(RB_A2D_BLT_CNTL, ROTATE, E(ROTATE_0)) | AF(RB_A2D_BLT_CNTL, COLOR_FORMAT, bf.dst) |
              AF(RB_A2D_BLT_CNTL, MASK, 0xF) | AF(RB_A2D_BLT_CNTL, IFMT, bf.ifmt));
        REG32(&r, GRAS_A2D_BLT_CNTL, 0, AF(GRAS_A2D_BLT_CNTL, ROTATE, E(ROTATE_0)) | AF(GRAS_A2D_BLT_CNTL, COLOR_FORMAT, bf.dst) |
              AF(GRAS_A2D_BLT_CNTL, MASK, 0xF) | AF(GRAS_A2D_BLT_CNTL, IFMT, bf.ifmt));
        REG32(&r, TPL1_A2D_BLT_CNTL, 0, AF(TPL1_A2D_BLT_CNTL, TYPE, E(A6XX_TEX_2D)));
        REG32(&r, SP_A2D_OUTPUT_INFO, 0, AF(SP_A2D_OUTPUT_INFO, HALF_PRECISION, bf.half) |
              AF(SP_A2D_OUTPUT_INFO, IFMT_TYPE, E(OUTPUT_IFMT_2D_FLOAT)) | AF(SP_A2D_OUTPUT_INFO, COLOR_FORMAT, bf.out) |
              AF(SP_A2D_OUTPUT_INFO, SRGB, bf.srgb) | AF(SP_A2D_OUTPUT_INFO, MASK, 0xF));
        REG32(&r, RB_A2D_PIXEL_CNTL, 0, AF(RB_A2D_PIXEL_CNTL, PIXEL_OP, E(PIXEL_OP_DISABLED)));
        cs_ncrb(cs, &r);
        regs_reset(&r);
        REG32(&r, TPL1_A2D_SRC_TEXTURE_INFO, 0, AF(TPL1_A2D_SRC_TEXTURE_INFO, COLOR_FORMAT, bf.src) |
              AF(TPL1_A2D_SRC_TEXTURE_INFO, TILE_MODE, E(TILE6_LINEAR)) | AF(TPL1_A2D_SRC_TEXTURE_INFO, COLOR_SWAP, bf.swap) |
              AF(TPL1_A2D_SRC_TEXTURE_INFO, SRGB, bf.srgb) | AF(TPL1_A2D_SRC_TEXTURE_INFO, SAMPLES, E(MSAA_ONE)) |
              AF(TPL1_A2D_SRC_TEXTURE_INFO, FILTER, 1) | AF(TPL1_A2D_SRC_TEXTURE_INFO, UNK20, 1) |
              AF(TPL1_A2D_SRC_TEXTURE_INFO, UNK22, 1));
        REG32(&r, TPL1_A2D_SRC_TEXTURE_SIZE, 0, AF(TPL1_A2D_SRC_TEXTURE_SIZE, WIDTH, s->width) |
              AF(TPL1_A2D_SRC_TEXTURE_SIZE, HEIGHT, s->height));
        REGADDR(&r, TPL1_A2D_SRC_TEXTURE_BASE, 0, 0, src);
        REG32(&r, TPL1_A2D_SRC_TEXTURE_PITCH, 0, AF(TPL1_A2D_SRC_TEXTURE_PITCH, PITCH, s->rowBytes));
        REG64(&r, TPL1_A2D_SRC_TEXTURE_FLAG_BASE, 0, 0);
        REG32(&r, TPL1_A2D_SRC_TEXTURE_FLAG_PITCH, 0, 0);
        REG32(&r, RB_A2D_DEST_BUFFER_INFO, 0, AF(RB_A2D_DEST_BUFFER_INFO, COLOR_FORMAT, bf.dst) |
              AF(RB_A2D_DEST_BUFFER_INFO, TILE_MODE, E(TILE6_LINEAR)) | AF(RB_A2D_DEST_BUFFER_INFO, COLOR_SWAP, bf.swap) |
              AF(RB_A2D_DEST_BUFFER_INFO, SRGB, bf.srgb) | AF(RB_A2D_DEST_BUFFER_INFO, SAMPLES, E(MSAA_ONE)));
        REGADDR(&r, RB_A2D_DEST_BUFFER_BASE, 0, 0, dst);
        REG32(&r, RB_A2D_DEST_BUFFER_PITCH, 0, AFS(RB_A2D_DEST_BUFFER_PITCH, VALUE, d->rowBytes));
        cs_ncrb(cs, &r);
        cs_event(cs, E(DEBUG_LABEL));
        PKT7(cs, E(CP_BLIT), PF(CP_BLIT_0, OP, E(BLIT_OP_SCALE)));
        // Level k is the next copy's source: clean CCU into memory, invalidate the texture caches, wait.
        emit_flushes(cs, (AdrenoFlushes){.ccuColor = YES, .invCcuColor = YES, .cache = YES, .invCache = YES, .invCche = YES,
                                         .wfi = YES});
    }
    // The render pass epilogue (fd6_emit_sysmem_fini): later passes and the CPU see every level.
    emit_flushes(cs, (AdrenoFlushes){.ccuColor = YES, .invCcuColor = YES, .ccuDepth = YES, .invCcuDepth = YES,
                                     .cache = YES, .invCche = YES, .wfi = YES});
    cs_event(cs, E(CACHE_CLEAN));
    PKT7(cs, E(CP_SKIP_IB2_ENABLE_GLOBAL), 0);
    if (cs_dwords(cs) > ADRENO_IB_MAX_DWORDS || cs->_data.length || cs->_relocs.length / sizeof(AdrenoRelocDraft) > ADRENO_IB_MAX_RELOCS)
        AdrenoDrawBug(@"mipmap pass exceeds one package");
    pass->_cs = cs;
    return pass;
}
- (instancetype)initWithDevice:(id<MTLDevice>)device copies:(const AdrenoBlitCopySpan *)copies count:(NSUInteger)count {
    if (!(self=[super init])) return nil;
    if (!device || !copies || !count || count>ADRENO_BLIT_MAX_SPANS)
        AdrenoDrawRefuse(@"blit copy requires 1..%u spans",ADRENO_BLIT_MAX_SPANS);
    typedef struct { AdrenoAddr source,destination; } CopyAddresses;
    NSMutableData *storage=[NSMutableData dataWithLength:count*sizeof(CopyAddresses)];
    CopyAddresses *addresses=storage.mutableBytes;
    NSMutableSet *sources=[NSMutableSet set],*destinations=[NSMutableSet set];
    NSPointerFunctionsOptions identity=NSPointerFunctionsStrongMemory|NSPointerFunctionsObjectPointerPersonality;
    NSHashTable *sourceOwners=[NSHashTable hashTableWithOptions:identity];
    NSHashTable *destinationOwners=[NSHashTable hashTableWithOptions:identity];
    NSMutableArray *mappedRanges=[NSMutableArray array];
    // Complete validation precedes any packet emission. Strong owner tables
    // also hold the borrowed argument resources until CS relocations retain them.
    for (NSUInteger i=0;i<count;i++) {
        AdrenoBlitCopySpan span=copies[i];
        if (!span.bytes || (span.bytes&3) || span.bytes/4>UINT32_MAX ||
            (span.sourceOffset&3) || (span.destinationOffset&3) ||
            span.source.device!=device || span.destination.device!=device)
            AdrenoDrawRefuse(@"blit span %lu is empty, unaligned, foreign or exceeds CP_MEMCPY",(unsigned long)i);
        id<MTLResource> owners[2]={span.source,span.destination};
        uint64_t offsets[2]={span.sourceOffset,span.destinationOffset};
        for (unsigned n=0;n<2;n++) {
            if ([owners[n] isKindOfClass:[IOGPUMetalBuffer class]]) {
                uint64_t length=[(id<MTLBuffer>)owners[n] length];
                if (offsets[n]>length || span.bytes>length-offsets[n])
                    AdrenoDrawRefuse(@"blit span %lu exceeds the logical buffer length",(unsigned long)i);
            }
        }
        addresses[i].source=AdrenoResourceAddr(span.source,span.sourceOffset,span.bytes,ADRENO_IB_ACCESS_READ,2,@"blit source");
        addresses[i].destination=AdrenoResourceAddr(span.destination,span.destinationOffset,span.bytes,ADRENO_IB_ACCESS_WRITE,2,@"blit destination");
        AdrenoBlitBacking(span.source,device,sources,sourceOwners,mappedRanges,NO,0);
        AdrenoBlitBacking(span.destination,device,destinations,destinationOwners,mappedRanges,YES,0);
    }
    if ([sources intersectsSet:destinations])
        AdrenoDrawRefuse(@"blit source and destination share a backing allocation; aliased copies are not supported");
    [mappedRanges sortUsingComparator:^NSComparisonResult(NSArray *a,NSArray *b) { return [a[0] compare:b[0]]; }];
    uint64_t ends[2]={0,0};
    for (NSArray *range in mappedRanges) {
        unsigned side=[range[2] boolValue];
        uint64_t start=[range[0] unsignedLongLongValue],end=[range[1] unsignedLongLongValue];
        if (start<ends[!side]) AdrenoDrawRefuse(@"blit source and destination have overlapping mapped backing");
        ends[side]=MAX(ends[side],end);
    }
    AdrenoCS *cs=[AdrenoCS new];
    // BR first (cs_thread_br): a copy pass has no emit_restore, and opening a package it would otherwise copy on BV
    // and BR at once, BV unsynchronised with BR's later passes until the post-IB fence.
    cs_thread_br(cs);
    emit_flushes(cs,(AdrenoFlushes){.ccuColor=YES,.ccuDepth=YES,.cache=YES,.wfi=YES});
    cs_pkt7(cs,E(CP_WAIT_MEM_WRITES),NULL,0);
    for (NSUInteger i=0;i<count;i++) {
        uint64_t at=cs_dwords(cs);
        PKT7(cs,E(CP_MEMCPY),(uint32_t)(addresses[i].source.length/4),0,0,0,0);
        cs_reloc(cs,ADRENO_SPACE_IB,at+2,ADRENO_SPACE_IB,at+3,ADRENO_IB_HI_BITS_REG64,addresses[i].source);
        cs_reloc(cs,ADRENO_SPACE_IB,at+4,ADRENO_SPACE_IB,at+5,ADRENO_IB_HI_BITS_REG64,addresses[i].destination);
    }
    cs_pkt7(cs,E(CP_WAIT_MEM_WRITES),NULL,0);
    // Include the A8xx DUMMY/SUBPASS_FENCE/DUMMY sequence when invalidating
    // previous render/image consumers, exactly as the shared barrier helper does.
    emit_flushes(cs,(AdrenoFlushes){.invCcuColor=YES,.invCcuDepth=YES,.invCache=YES,.invCche=YES,.wfi=YES});
    if (cs_dwords(cs)>ADRENO_BLIT_BOUNDARY_DWORDS+6*count ||
        cs->_relocs.length!=2*count*sizeof(AdrenoRelocDraft) || cs->_data.length)
        AdrenoDrawBug(@"blit boundary changed beyond its preflight capacity contract");
    _cs=cs;
    return self;
}
- (void)finish { _finished=YES; }
- (BOOL)empty { return NO; }
- (void)enumerateResources:(void (^)(id resource,MTLResourceUsage usage))block {
    for (id resource in _cs->_usage) block(resource,[[_cs->_usage objectForKey:resource] unsignedIntegerValue]);
}
- (AdrenoCS *)adrenoCS { return _cs; }
@end
