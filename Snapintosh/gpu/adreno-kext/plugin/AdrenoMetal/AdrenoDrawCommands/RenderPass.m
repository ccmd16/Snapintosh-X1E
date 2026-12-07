// SPDX-License-Identifier: MIT
// Render pass setup: bindings, segments, AdrenoRenderPass's state, attachments, headroom and the pass prologue.
// AdrenoRenderPass's @implementation continues in DrawEncoding.m.
// Part of AdrenoDrawCommands.m's translation unit, #included there in order; never compiled on its own.

// ================================================================================================================
// The render pass (RD.build_ib: prologue, per-draw section, epilogue)
// ================================================================================================================
void AdrenoDrawBindingsInit(AdrenoDrawBindings *b) {
    memset(b, 0, sizeof *b);
    b->cullMode = MTLCullModeNone;
    b->winding = MTLWindingClockwise;
    b->fillMode = MTLTriangleFillModeFill;
    b->depthClipMode = MTLDepthClipModeClip;
    b->visibilityMode = MTLVisibilityResultModeDisabled;
}

BOOL AdrenoDrawSubmissionAvailable(id<MTLDevice> device) {
    static const void *const key = &key;
    if (!device) return NO;
    @synchronized ((id)device) {
        NSNumber *cached = objc_getAssociatedObject(device, key);
        if (cached) return cached.boolValue;
        long long abi = 0;
        if ([(id)device respondsToSelector:@selector(acceleratorPort)]) {
            io_service_t port = [(IOGPUMetalDevice *)device acceleratorPort];
            CFTypeRef value = port ? IORegistryEntryCreateCFProperty(port, CFSTR(ADRENO_IB_REGISTRY_PROPERTY), kCFAllocatorDefault, 0) : NULL;
            if (value && CFGetTypeID(value) == CFNumberGetTypeID()) CFNumberGetValue((CFNumberRef)value, kCFNumberLongLongType, &abi);
            if (value) CFRelease(value);
        }
        BOOL available = abi == ADRENO_GUEST_IB_ABI;
        objc_setAssociatedObject(device, key, @(available), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        return available;
    }
}

// fd6_emit_sysmem_fini<A8XX> + emit_common_fini, without the batch fence (design 5.3): the end of a pass, and of each
// continuation segment of one (turnip-audit P2).
static void emit_pass_epilogue(AdrenoCS *cs) {
    emit_flushes(cs, (AdrenoFlushes){.ccuColor = YES, .invCcuColor = YES, .ccuDepth = YES, .invCcuDepth = YES,
                                     .cache = YES, .invCche = YES, .wfi = YES});
    cs_event(cs, E(CACHE_CLEAN));
    PKT7(cs, E(CP_SKIP_IB2_ENABLE_GLOBAL), 0);
    cs_event(cs, E(LRZ_CACHE_FLUSH));
}

// A finished, earlier segment of a render pass larger than one IB package (turnip-audit P2): its own stream, packaged
// before the pass's later segments, with its own resource uses and staging arenas.
@interface AdrenoPassSegment : NSObject <AdrenoFinishedPass> {
@public
    AdrenoCS *_cs;
}
@end
@implementation AdrenoPassSegment
- (BOOL)finished { return YES; }
- (BOOL)empty { return NO; }
- (void)enumerateResources:(void (^)(id resource, MTLResourceUsage usage))block {
    for (id resource in _cs->_usage) block(resource, [[_cs->_usage objectForKey:resource] unsignedIntegerValue]);
}
- (AdrenoCS *)adrenoCS { return _cs; }
@end

#if ADRENO_UBO_MIRROR
// The prelude of a pass that created mirrors (FAILURE-MODES.md U2, U10): BR first (P1's rule for a stream without
// emit_restore), the in-pass copy's bracket once (earlier GPU writes reach memory, the CP waits for its own), one
// CP_MEMCPY per region, then the copies are made visible to UBO reads (UCHE and CCHE invalidated). It is packaged
// immediately before the pass's first segment.
static AdrenoPassSegment *AdrenoMirrorPrelude(NSArray *copies, NSArray *arenas) {
    AdrenoCS *cs = [AdrenoCS new];
    cs_thread_br(cs);
    emit_flushes(cs, (AdrenoFlushes){.ccuColor = YES, .ccuDepth = YES, .cache = YES, .wfi = YES});
    cs_pkt7(cs, E(CP_WAIT_MEM_WRITES), NULL, 0);
    for (NSArray *c in copies) {
        id<MTLBuffer> buffer = c[0], arena = c[2];
        AdrenoUBOMirror *m = c[1];
        AdrenoAddr source = AdrenoResourceAddr(buffer, m->_start, m->_length, ADRENO_IB_ACCESS_READ, 2, @"UBO mirror source");
        AdrenoAddr destination = AdrenoResourceAddr(arena, m->_offset, m->_length, ADRENO_IB_ACCESS_READ | ADRENO_IB_ACCESS_WRITE,
                                                    ADRENO_IB_ALIGN_LOG2_UBO, @"UBO mirror");
        uint64_t at = cs_dwords(cs);
        PKT7(cs, E(CP_MEMCPY), (uint32_t)(m->_length / 4), 0, 0, 0, 0);
        cs_reloc(cs, ADRENO_SPACE_IB, at + 2, ADRENO_SPACE_IB, at + 3, ADRENO_IB_HI_BITS_REG64, source);
        cs_reloc(cs, ADRENO_SPACE_IB, at + 4, ADRENO_SPACE_IB, at + 5, ADRENO_IB_HI_BITS_REG64, destination);
        atomic_fetch_add(&gAdrenoMirrorCopies, 1);
        atomic_fetch_add(&gAdrenoMirrorCopyBytes, m->_length);
    }
    cs_pkt7(cs, E(CP_WAIT_MEM_WRITES), NULL, 0);
    cs_event(cs, E(CACHE_INVALIDATE7));
    cs_wfi(cs);
    cs_pkt7(cs, E(CP_CCHE_INVALIDATE), NULL, 0);
    if (cs_dwords(cs) > ADRENO_IB_MAX_DWORDS || cs->_relocs.length / sizeof(AdrenoRelocDraft) > ADRENO_IB_MAX_RELOCS)
        AdrenoDrawBug(@"UBO mirror prelude exceeds one package");
    if (arenas.count) cs->_arenas = [arenas mutableCopy];
    AdrenoPassSegment *prelude = [AdrenoPassSegment new];
    prelude->_cs = cs;
    return prelude;
}
#endif

@interface AdrenoRenderPass ()
- (void)adrenoEnsureHeadroom;
- (void)adrenoEmitPrologue:(AdrenoCS *)cs clears:(BOOL)clears;
@end

@implementation AdrenoRenderPass {
    id<MTLDevice> _device;
    AdrenoCS *_cs;
    id<MTLTexture> _target;
    id<MTLTexture> _fragmentTextures[ADRENO_DRAW_TEXTURE_SLOTS];
    id<MTLSamplerState> _fragmentSamplers[ADRENO_DRAW_SAMPLER_SLOTS];
    uint32_t _width, _height;
    uint64_t _pitch, _targetOffset;
    AdrenoTargetFormat _format;
    BOOL _clear;
    NSUInteger _draws;
    // Colour attachments 1..7 (attachment 0 is _target/_format/_pitch/_targetOffset/_clear above); _mrtCount counts
    // attachment 0 too. Attachments are contiguous from 0.
    NSUInteger _mrtCount;
    struct { __unsafe_unretained id<MTLTexture> texture; AdrenoTargetFormat format; uint64_t pitch, offset, bytes;
             BOOL clear; uint32_t words[4]; } _mrt[8];
    id<MTLTexture> _mrtTextures[8];         // owns _mrt[i].texture
    id<MTLTexture> _zsTexture;              // the depth and/or stencil attachment's texture (one packed buffer)
    AdrenoZSLayout _zs;
    BOOL _depthAttached, _stencilAttached, _zsClear;
    uint32_t _zsWords[4];                   // the 2D clear words of the buffer (emit_clear_color)
    int _zsKeep;                            // emit_2d_clear_zs: 0 all bytes, 1 keep stencil, 2 keep depth
    BOOL _anyMrtClear;                      // an attachment 1..7 clears
    id<MTLDepthStencilState> _depthStencil; // the encoder's current state (nil: Metal's default)
    uint32_t _stencilFront, _stencilBack;
    AdrenoAttachmentView _views[8];         // colour attachments 0.._mrtCount-1 as rendered (framebuffer fetch reads them)
    id _lastPipeline;                       // programForPipeline's last answer for this pass (held: the key stays valid)
    AdrenoDrawProgram *_lastProgram;
    // Continuation segments (turnip-audit P2): the attachments' addresses and clear words the prologue needs, computed
    // once; the earlier, finished segments of a pass larger than one IB package; the draws in the current segment.
    AdrenoAddr _rtRW, _zsRW, _mrtRW[8];
    uint32_t _clearRGBA[4];
    NSMutableArray<id<AdrenoFinishedPass>> *_segments;
    NSUInteger _segmentDraws;
#if ADRENO_UBO_MIRROR
    // gpu-perf U: the command buffer's mirror table; the regions this pass's prelude copies and the arenas it took; set
    // when the pass may write some buffer (an attachment stored in a buffer, a program that may store): from then on
    // its constants are copied in the pass, and the table is emptied when it ends.
    AdrenoUBOMirrors *_mirrors;
    NSMutableArray *_mirrorCopies, *_mirrorArenas;
    BOOL _mirrorOff;
    AdrenoPassSegment *_mirrorPrelude;
#endif
}

- (NSString *)adrenoDropRefusedDraw:(void (^)(void))draw {
    // A continuation segment opens before the rollback point: a refused draw rolls back the segment it was emitted in.
    [self adrenoEnsureHeadroom];
    AdrenoCS *cs = _cs;
    const NSUInteger w = cs->_w.length, d = cs->_data.length, r = cs->_relocs.length, n = _draws, s = _segmentDraws;
    @try { draw(); return nil; }
    @catch (NSException *e) {
        if (![e.name isEqualToString:NSInvalidArgumentException]) @throw;
        [cs->_w setLength:w]; [cs->_data setLength:d]; [cs->_relocs setLength:r]; _draws = n; _segmentDraws = s;
        return e.reason ?: @"draw refused";
    }
}

// The headroom a draw needs in the current stream before it starts (turnip-audit P2). A draw section is about 550
// dwords, 20-40 relocations and a few hundred data bytes; inline setBytes copies and staging add to the data. With less
// than this left, a segment that already holds a draw ends and the pass continues in a new one (its own package)
// instead of refusing the draws that no longer fit ("a render pass larger than one IB package").
// (A test build may lower the room a segment keeps for itself, e.g. -DADRENO_SPLIT_DWORDS=250000u, to split every pass.)
#ifndef ADRENO_SPLIT_DWORDS
#define ADRENO_SPLIT_DWORDS 8192u
#endif
#ifndef ADRENO_SPLIT_DATA
#define ADRENO_SPLIT_DATA (64u * 1024u)
#endif
#ifndef ADRENO_SPLIT_RELOCS
#define ADRENO_SPLIT_RELOCS 512u
#endif
- (void)adrenoEnsureHeadroom {
    AdrenoCS *cs = _cs;
    if (_finished || !cs || !_segmentDraws) return;
    const uint64_t relocs = cs->_relocs.length / sizeof(AdrenoRelocDraft);
    if (cs_dwords(cs) + ADRENO_SPLIT_DWORDS <= ADRENO_IB_MAX_DWORDS && cs->_data.length + ADRENO_SPLIT_DATA <= ADRENO_IB_MAX_DATA &&
        relocs + ADRENO_SPLIT_RELOCS <= ADRENO_IB_MAX_RELOCS)
        return;
    // End this segment as -finish ends a pass (its writes clean, caches invalidated), keep it, and continue the pass
    // in a new stream: the same prologue without the clears (sysmem: the attachments already hold what this pass drew),
    // staging from where this segment stopped (AdrenoPassContinueStaging's A10 rule: the arena stays on the list of
    // the stream that took it).
    emit_pass_epilogue(cs);
    AdrenoPassSegment *segment = [AdrenoPassSegment new];
    segment->_cs = cs;
    if (!_segments) _segments = [NSMutableArray array];
    [_segments addObject:segment];
    AdrenoCS *next = [AdrenoCS new];
    if (cs->_staging && cs->_stagingUsed <= cs->_staging.length && !(cs->_stagingUsed & 63)) {
        next->_staging = cs->_staging;
        next->_stagingUsed = cs->_stagingUsed;
    }
    _cs = next;
    _segmentDraws = 0;
    [self adrenoEmitPrologue:next clears:NO];
}
- (NSArray<id<AdrenoFinishedPass>> *)adrenoSegments {
#if ADRENO_UBO_MIRROR
    // U2: the prelude goes before every segment of the pass.
    if (_mirrorPrelude) return [@[_mirrorPrelude] arrayByAddingObjectsFromArray:_segments ?: @[]];
#endif
    return _segments ?: @[];
}
#if ADRENO_UBO_MIRROR
- (void)adrenoUseMirrors:(AdrenoUBOMirrors *)mirrors {
    if (_mirrors || !mirrors || _draws) return;
    _mirrors = mirrors;
    _mirrorCopies = [NSMutableArray array];
    _mirrorArenas = [NSMutableArray array];
}
// U2: the regions this pass created become everyone's; U1(a)(b): a pass that may have written a buffer empties the
// table. Runs once, in -finish, after the epilogue.
- (void)adrenoFinishMirrors {
    if (!_mirrors) return;
    if (_mirrorCopies.count) _mirrorPrelude = AdrenoMirrorPrelude(_mirrorCopies, _mirrorArenas);
    for (NSArray *c in _mirrorCopies) ((AdrenoUBOMirror *)c[1])->_owner = nil;
    if (_mirrorOff && _mirrors->_entries.count) {
        atomic_fetch_add(&gAdrenoMirrorDrops, _mirrors->_entries.count);
        [_mirrors->_entries removeAllObjects];
    }
    _mirrorCopies = nil; _mirrorArenas = nil;
}
#endif

- (void)adrenoSetDepthStencil:(id<MTLDepthStencilState>)state front:(uint32_t)front back:(uint32_t)back {
    _depthStencil = state; _stencilFront = front; _stencilBack = back;
}

- (void)adrenoSetFragmentTextures:(id<MTLTexture> const __strong *)textures
                         samplers:(id<MTLSamplerState> const __strong *)samplers {
    for (NSUInteger i = 0; i < ADRENO_DRAW_TEXTURE_SLOTS; i++) _fragmentTextures[i] = textures[i];
    for (NSUInteger i = 0; i < ADRENO_DRAW_SAMPLER_SLOTS; i++) _fragmentSamplers[i] = samplers[i];
}

// The depth and stencil attachments (docs/ADRENO-DEPTH-STENCIL-20261017.md): one texture (a combined format, or
// one aspect), single-level 2D, in its own allocation, which AdrenoNewTexture sizes for the TILE6_3 buffer of
// AdrenoZSLayoutOf. Clear load actions become one 2D clear of the buffer; bytes of an aspect this pass does not
// attach (or loads) keep their contents, except Stencil8's depth bits, which nothing reads.
- (void)adrenoAttachDepthStencil:(MTLRenderPassDescriptor *)pass {
    MTLRenderPassDepthAttachmentDescriptor *da = pass.depthAttachment;
    MTLRenderPassStencilAttachmentDescriptor *sa = pass.stencilAttachment;
    id<MTLTexture> depth = da.texture, stencil = sa.texture;
    if (!depth && !stencil) return;
    if (depth && stencil && depth != stencil)
        AdrenoDrawRefuse(@"separate depth and stencil textures are not supported yet (one packed buffer); depth %@; stencil %@",
                         AdrenoDescribeTarget(depth), AdrenoDescribeTarget(stencil));
    id<MTLTexture> zs = depth ?: stencil;
    if (!AdrenoZSLayoutOf(zs.pixelFormat, zs.width, zs.height, &_zs))
        AdrenoDrawRefuse(@"depth/stencil format %lu is not supported yet; target %@", (unsigned long)zs.pixelFormat,
                         AdrenoDescribeTarget(zs));
    if ((depth && !_zs.hasDepth) || (stencil && !_zs.hasStencil))
        AdrenoDrawRefuse(@"depth/stencil format %lu lacks an attached aspect; target %@", (unsigned long)zs.pixelFormat,
                         AdrenoDescribeTarget(zs));
    for (MTLRenderPassAttachmentDescriptor *a in @[da, sa]) {
        if (!a.texture) continue;
        if (a.level || a.slice || a.depthPlane || a.resolveTexture ||
            (a.storeAction != MTLStoreActionStore && a.storeAction != MTLStoreActionDontCare))
            AdrenoDrawRefuse(@"depth/stencil attachments must be level/slice 0, unresolved, stored or discarded; target %@",
                             AdrenoDescribeTarget(zs));
    }
    if (![zs isKindOfClass:[IOGPUMetalTexture class]] || zs.textureType != MTLTextureType2D || zs.sampleCount != 1 ||
        zs.mipmapLevelCount != 1 || zs.arrayLength != 1 || zs.depth != 1 || !(zs.usage & MTLTextureUsageRenderTarget) ||
        zs.parentTexture || zs.iosurface || zs.buffer || [(IOGPUMetalTexture *)zs resourceSize] < _zs.layerBytes ||
        zs.width < _width || zs.height < _height)
        AdrenoDrawRefuse(@"the depth/stencil attachment must be a single-level 2D render target of its own allocation "
                         @"(%llu bytes for its tiled buffer) covering the render area %ux%u; target %@", _zs.layerBytes,
                         _width, _height, AdrenoDescribeTarget(zs));
    _zsTexture = zs;
    _depthAttached = depth != nil;
    _stencilAttached = stencil != nil;
    const BOOL clearDepth = depth && da.loadAction == MTLLoadActionClear;
    const BOOL clearStencil = stencil && sa.loadAction == MTLLoadActionClear;
    if (!clearDepth && !clearStencil) return;
    const BOOL keepDepth = _zs.hasDepth && !(depth && da.loadAction != MTLLoadActionLoad);
    const BOOL keepStencil = _zs.hasStencil && !(stencil && sa.loadAction != MTLLoadActionLoad);
    _zsKeep = _zs.packed && keepStencil ? 1 : _zs.packed && keepDepth ? 2 : 0;
    // emit_clear_color: Z24_UNORM_S8_UINT packs depth * (2^24 - 1) little endian and the stencil byte; Z32_FLOAT and
    // Z16_UNORM (R2D_FLOAT32) take the depth's float bits, with the clear stencil in the second word.
    const float d = (float)fmin(fmax(da.clearDepth, 0.0), 1.0);
    if (_zs.packed) {
        const uint32_t z24 = (uint32_t)(d * (float)((1u << 24) - 1));
        _zsWords[0] = z24 & 0xff; _zsWords[1] = (z24 >> 8) & 0xff; _zsWords[2] = (z24 >> 16) & 0xff;
        _zsWords[3] = sa.clearStencil & 0xff;
    } else {
        _zsWords[0] = AdrenoF32(d); _zsWords[1] = sa.clearStencil; _zsWords[2] = _zsWords[3] = 0;
    }
    _zsClear = YES;
}

- (instancetype)initWithDescriptor:(MTLRenderPassDescriptor *)pass device:(id<MTLDevice>)device {
    if (!(self = [super init])) return nil;
    _device = device;
    if (!pass || pass.renderTargetArrayLength > 1 || pass.defaultRasterSampleCount > 1 || pass.visibilityResultBuffer)
        AdrenoDrawRefuse(@"layered rendering, MSAA and visibility results are not supported yet");
    _mrtCount = 1;
    for (NSUInteger n = 1; n < 8; n++)
        if (pass.colorAttachments[n].texture) {
            if (n != _mrtCount) AdrenoDrawRefuse(@"colour attachments with gaps (attachment %lu after %lu) are not supported yet",
                                                 (unsigned long)n, (unsigned long)_mrtCount);
            _mrtCount = n + 1;
        }
    MTLRenderPassColorAttachmentDescriptor *attachment = pass.colorAttachments[0];
    id<MTLTexture> texture = attachment.texture;
    if (!texture) AdrenoDrawRefuse(@"render passes without colour attachment 0 are not supported yet");
    // Any mip level of a 2D target: its own layout inside the allocation (AdrenoLinearLayoutAtLevel).
    const NSUInteger level = attachment.level;
    if (![texture isKindOfClass:[IOGPUMetalTexture class]] || ![texture respondsToSelector:@selector(adrenoGetLinearLayout:)] ||
        level >= texture.mipmapLevelCount || attachment.slice || attachment.depthPlane || attachment.resolveTexture ||
        (attachment.storeAction != MTLStoreActionStore && attachment.storeAction != MTLStoreActionDontCare) ||
        texture.textureType != MTLTextureType2D || texture.sampleCount != 1 ||
        texture.arrayLength != 1 || texture.depth != 1 || !(texture.usage & MTLTextureUsageRenderTarget))
        AdrenoDrawRefuse(@"the colour attachment must be a linear 2D render target, slice 0, "
                         @"stored or discarded; target %@ level %lu", AdrenoDescribeTarget(texture), (unsigned long)level);
    AdrenoLinearTextureLayout layout = {0};
    if (!AdrenoLinearLayoutAtLevel(texture, level, &layout) || layout.width != MAX((NSUInteger)1, texture.width >> level) ||
        layout.height != MAX((NSUInteger)1, texture.height >> level) || layout.format != texture.pixelFormat ||
        !layout.width || !layout.height ||
        layout.allocationBytes != AdrenoGPUBackingSize(texture) ||
        pass.renderTargetWidth > layout.width || pass.renderTargetHeight > layout.height)
        AdrenoDrawRefuse(@"the colour attachment's linear layout is unknown or inconsistent; target %@", AdrenoDescribeTarget(texture));
    if (!AdrenoTargetFormatOf(layout.format, &_format))
        AdrenoDrawRefuse(@"render target format %lu is not supported yet; target %@", (unsigned long)layout.format,
                         AdrenoDescribeTarget(texture));
    // RB_MRT_PITCH / RB_A2D_DEST_BUFFER_PITCH count 64-byte units; the scissor and 2D fields hold 14 bits.
    if (layout.rowBytes % 64 || layout.offset % 64 || layout.width > 16384 || layout.height > 16384 ||
        layout.rowBytes < layout.width * _format.cpp || layout.offset > layout.allocationBytes ||
        layout.rowBytes * layout.height > layout.allocationBytes - layout.offset)
        AdrenoDrawRefuse(@"render target rows (%llu bytes at %llu) need 64-byte alignment inside the allocation; target %@",
                         layout.rowBytes, layout.offset, AdrenoDescribeTarget(texture));
    _target = texture;
    // CA pools rounded-up textures and constrains each pass to its used area.
    // Zero means the attachment dimension; pitch still describes the allocation.
    _width = (uint32_t)(pass.renderTargetWidth ?: layout.width);
    _height = (uint32_t)(pass.renderTargetHeight ?: layout.height);
    _pitch = layout.rowBytes; _targetOffset = layout.offset;
    _views[0] = (AdrenoAttachmentView){_target, layout.format, layout.offset, layout.rowBytes, layout.width, layout.height};
    [self adrenoAttachDepthStencil:pass];
    // emit_mrt for attachments 1..n-1: each the same kind of target as attachment 0, covering the render area.
    for (NSUInteger n = 1; n < _mrtCount; n++) {
        MTLRenderPassColorAttachmentDescriptor *a = pass.colorAttachments[n];
        id<MTLTexture> t = a.texture;
        AdrenoLinearTextureLayout l = {0};
        if (![t isKindOfClass:[IOGPUMetalTexture class]] || ![t respondsToSelector:@selector(adrenoGetLinearLayout:)] ||
            a.level >= t.mipmapLevelCount || a.slice || a.depthPlane || a.resolveTexture ||
            (a.storeAction != MTLStoreActionStore && a.storeAction != MTLStoreActionDontCare) ||
            t.textureType != MTLTextureType2D || t.sampleCount != 1 || t.arrayLength != 1 ||
            t.depth != 1 || !(t.usage & MTLTextureUsageRenderTarget) ||
            !AdrenoLinearLayoutAtLevel(t, a.level, &l) || l.width != MAX((NSUInteger)1, t.width >> a.level) ||
            l.height != MAX((NSUInteger)1, t.height >> a.level) ||
            l.format != t.pixelFormat || l.allocationBytes != AdrenoGPUBackingSize(t) ||
            l.width < _width || l.height < _height)
            AdrenoDrawRefuse(@"colour attachment %lu must be a single-level linear 2D render target covering the render area; "
                             @"target %@", (unsigned long)n, AdrenoDescribeTarget(t));
        if (!AdrenoTargetFormatOf(l.format, &_mrt[n].format))
            AdrenoDrawRefuse(@"render target format %lu (attachment %lu) is not supported yet; target %@", (unsigned long)l.format,
                             (unsigned long)n, AdrenoDescribeTarget(t));
        if (l.rowBytes % 64 || l.offset % 64 || l.rowBytes < l.width * _mrt[n].format.cpp || l.offset > l.allocationBytes ||
            l.rowBytes * l.height > l.allocationBytes - l.offset)
            AdrenoDrawRefuse(@"render target rows of attachment %lu need 64-byte alignment inside the allocation; target %@",
                             (unsigned long)n, AdrenoDescribeTarget(t));
        _mrtTextures[n] = t; _mrt[n].texture = t;
        _mrt[n].pitch = l.rowBytes; _mrt[n].offset = l.offset; _mrt[n].bytes = l.rowBytes * l.height;
        _views[n] = (AdrenoAttachmentView){t, l.format, l.offset, l.rowBytes, l.width, l.height};
        _mrt[n].clear = a.loadAction == MTLLoadActionClear;
        if (_mrt[n].clear) AdrenoClearWords(&_mrt[n].format, a.clearColor, _mrt[n].words);
    }
    _clear = attachment.loadAction == MTLLoadActionClear;
    if (_clear) AdrenoClearWords(&_format, attachment.clearColor, _clearRGBA);
    const uint64_t rtBytes = _pitch * layout.height;
    // The attachments' addresses, once: the first segment's prologue and every continuation's use the same ones.
    _rtRW = AdrenoResourceAddr(_target, _targetOffset, rtBytes, ADRENO_IB_ACCESS_READ | ADRENO_IB_ACCESS_WRITE,
                               ADRENO_IB_ALIGN_LOG2_TEXTURE, @"render target 0");
    _zsRW = AdrenoZeroAddr();
    if (_zsTexture)
        _zsRW = AdrenoResourceAddr(_zsTexture, 0, _zs.layerBytes, ADRENO_IB_ACCESS_READ | ADRENO_IB_ACCESS_WRITE,
                                   ADRENO_IB_ALIGN_LOG2_TEXTURE, @"depth/stencil buffer");
    for (NSUInteger n = 1; n < _mrtCount; n++)
        _mrtRW[n] = AdrenoResourceAddr(_mrt[n].texture, _mrt[n].offset, _mrt[n].bytes, ADRENO_IB_ACCESS_READ | ADRENO_IB_ACCESS_WRITE,
                                       ADRENO_IB_ALIGN_LOG2_TEXTURE, [NSString stringWithFormat:@"render target %lu", (unsigned long)n]);
    BOOL mrtClear = NO;
    for (NSUInteger n = 1; n < _mrtCount; n++) mrtClear |= _mrt[n].clear;
    _anyMrtClear = mrtClear;
#if ADRENO_UBO_MIRROR
    // U1(b): an attachment stored in a buffer (or a view of one) writes that buffer: no mirror in this pass.
    for (NSUInteger n = 0; n <= _mrtCount; n++) {
        id<MTLTexture> t = n == _mrtCount ? _zsTexture : n ? _mrtTextures[n] : _target;
        if (t && (t.buffer || t.parentTexture.buffer || t.parentTexture.parentTexture)) _mirrorOff = YES;
    }
#endif
    _cs = [AdrenoCS new];
    [self adrenoEmitPrologue:_cs clears:YES];
    return self;
}

// The pass prologue (RD.build_ib's prologue): emit_restore, fd6_emit_sysmem_prep<A8XX>, the attachments, and
// fd6_emit_sysmem<A8XX> with the load-action clears. A continuation segment (turnip-audit P2) runs it without the clears.
- (void)adrenoEmitPrologue:(AdrenoCS *)cs clears:(BOOL)clears {
    const uint32_t W = _width, H = _height;
    AdrenoAddr rtRW = _rtRW;
    AdrenoAddr rtR = rtRW, rtW = rtRW;
    rtR.access = ADRENO_IB_ACCESS_READ;
    rtW.access = ADRENO_IB_ACCESS_WRITE;
    AdrenoRegs r;
    emit_restore(cs, AdrenoZeroAddr());
    // fd6_emit_sysmem_prep<A8XX>
    cs_event(cs, E(LRZ_CACHE_FLUSH));
    cs_marker(cs, E(RM6_DIRECT_RENDER));
    regs_reset(&r);
    REG32(&r, GRAS_SC_WINDOW_SCISSOR_TL, 0, AF(GRAS_SC_WINDOW_SCISSOR_TL, X, 0) | AF(GRAS_SC_WINDOW_SCISSOR_TL, Y, 0));
    REG32(&r, GRAS_SC_WINDOW_SCISSOR_BR, 0, AF(GRAS_SC_WINDOW_SCISSOR_BR, X, W - 1) | AF(GRAS_SC_WINDOW_SCISSOR_BR, Y, H - 1));
    cs_pkt4(cs, &r);
    regs_reset(&r);
    REG32(&r, GRAS_A2D_SCISSOR_TL, 0, AF(GRAS_A2D_SCISSOR_TL, X, 0) | AF(GRAS_A2D_SCISSOR_TL, Y, 0));
    REG32(&r, GRAS_A2D_SCISSOR_BR, 0, AF(GRAS_A2D_SCISSOR_BR, X, W - 1) | AF(GRAS_A2D_SCISSOR_BR, Y, H - 1));
    cs_pkt4(cs, &r);
    regs_reset(&r);
    REG32(&r, RB_RESOLVE_CNTL_1, 0, AF(RB_RESOLVE_CNTL_1, X, 0) | AF(RB_RESOLVE_CNTL_1, Y, 0));
    REG32(&r, RB_RESOLVE_CNTL_2, 0, AF(RB_RESOLVE_CNTL_2, X, W - 1) | AF(RB_RESOLVE_CNTL_2, Y, H - 1));
    cs_pkt4(cs, &r);
    regs_reset(&r);
    REG32(&r, GRAS_MODE_CNTL, 0, 0x2);
    cs_pkt4(cs, &r);
    regs_reset(&r);
    REG32(&r, RB_WINDOW_OFFSET, 0, AF(RB_WINDOW_OFFSET, X, 0) | AF(RB_WINDOW_OFFSET, Y, 0));
    REG32(&r, RB_RESOLVE_WINDOW_OFFSET, 0, AF(RB_RESOLVE_WINDOW_OFFSET, X, 0) | AF(RB_RESOLVE_WINDOW_OFFSET, Y, 0));
    REG32(&r, SP_WINDOW_OFFSET, 0, AF(SP_WINDOW_OFFSET, X, 0) | AF(SP_WINDOW_OFFSET, Y, 0));
    REG32(&r, TPL1_WINDOW_OFFSET, 0, AF(TPL1_WINDOW_OFFSET, X, 0) | AF(TPL1_WINDOW_OFFSET, Y, 0));
    REG32(&r, TPL1_A2D_WINDOW_OFFSET, 0, AF(TPL1_A2D_WINDOW_OFFSET, X, 0) | AF(TPL1_A2D_WINDOW_OFFSET, Y, 0));
#if defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX
    REG32(&r, GRAS_SC_BIN_CNTL, 0, AFS(GRAS_SC_BIN_CNTL, BINW, 0) | AFS(GRAS_SC_BIN_CNTL, BINH, 0) |
          AF(GRAS_SC_BIN_CNTL, RENDER_MODE, E(RENDERING_PASS)) |
          AF(GRAS_SC_BIN_CNTL, BUFFERS_LOCATION, E(BUFFERS_IN_SYSMEM)) |
          AF(GRAS_SC_BIN_CNTL, LRZ_FEEDBACK_ZMODE_MASK, E(LRZ_FEEDBACK_EARLY_Z_LATE_Z)));
    REG32(&r, RB_CNTL, 0, AFS(RB_CNTL, BINW, 0) | AFS(RB_CNTL, BINH, 0) | AF(RB_CNTL, RENDER_MODE, E(RENDERING_PASS)) |
          AF(RB_CNTL, BUFFERS_LOCATION, E(BUFFERS_IN_SYSMEM)) |
          AF(RB_CNTL, LRZ_FEEDBACK_ZMODE_MASK, E(LRZ_FEEDBACK_EARLY_Z_LATE_Z)));
    REG32(&r, VFD_RENDER_MODE, 0, AF(VFD_RENDER_MODE, RENDER_MODE, E(RENDERING_PASS)));
#else
    REG32(&r, GRAS_SC_BIN_CNTL, 0, AFS(GRAS_SC_BIN_CNTL, BINW, 0) | AFS(GRAS_SC_BIN_CNTL, BINH, 0) |
          AF(GRAS_SC_BIN_CNTL, FORCE_BI_DIR_LRZ_DISABLE, 1) | AF(GRAS_SC_BIN_CNTL, RENDER_MODE, E(RENDERING_PASS)) |
          AF(GRAS_SC_BIN_CNTL, LRZ_FEEDBACK_ZMODE_MASK, E(LRZ_FEEDBACK_EARLY_Z_LATE_Z)));
    REG32(&r, RB_CNTL, 0, AFS(RB_CNTL, BINW, 0) | AFS(RB_CNTL, BINH, 0) | AF(RB_CNTL, RENDER_MODE, E(RENDERING_PASS)) |
          AF(RB_CNTL, LRZ_FEEDBACK_ZMODE_MASK, E(LRZ_FEEDBACK_EARLY_Z_LATE_Z)));
    REG32(&r, VFD_RENDER_MODE, 0, AF(VFD_RENDER_MODE, RENDER_MODE, E(RENDERING_PASS)));
    REG32(&r, TPL1_BIN_SIZE, 0, AFS(TPL1_BIN_SIZE, BINW, 0) | AFS(TPL1_BIN_SIZE, BINH, 0));
    REG32(&r, TPL1_A2D_BIN_SIZE, 0, AFS(TPL1_A2D_BIN_SIZE, BINW, 0) | AFS(TPL1_A2D_BIN_SIZE, BINH, 0));
    REG32(&r, SP_BIN_SIZE, 0, AFS(SP_BIN_SIZE, BINW, 0) | AFS(SP_BIN_SIZE, BINH, 0));
    for (unsigned i = 0; i < 8; i++)
        REG32(&r, RB_MRT_GMEM_DIMENSION_REG, i, AF(RB_MRT_GMEM_DIMENSION_REG, WIDTH, 0) | AF(RB_MRT_GMEM_DIMENSION_REG, HEIGHT, 0));
    REG32(&r, RB_DEPTH_GMEM_DIMENSION, 0, AF(RB_DEPTH_GMEM_DIMENSION, WIDTH, 0) | AF(RB_DEPTH_GMEM_DIMENSION, HEIGHT, 0));
    REG32(&r, RB_STENCIL_GMEM_DIMENSION, 0, AF(RB_STENCIL_GMEM_DIMENSION, WIDTH, 0) | AF(RB_STENCIL_GMEM_DIMENSION, HEIGHT, 0));
#endif
    REG32(&r, RB_RESOLVE_CNTL_3, 0, AFS(RB_RESOLVE_CNTL_3, BINW, 0) | AFS(RB_RESOLVE_CNTL_3, BINH, 0));
    REG32(&r, RB_BUFFER_CNTL, 0, rb_buffer_cntl_sysmem());
    REG32(&r, GRAS_LRZ_CB_CNTL, 0, 0);
    REG32(&r, VPC_SO_OVERRIDE, 0, AF(VPC_SO_OVERRIDE, DISABLE, 0));
    cs_crb(cs, &r);
    cs_marker(cs, E(RM6_DIRECT_RENDER));
    PKT7(cs, E(CP_SKIP_IB2_ENABLE_GLOBAL), 0);
    PKT7(cs, E(CP_SKIP_IB2_ENABLE_LOCAL), 1);
    PKT7(cs, E(CP_SET_VISIBILITY_OVERRIDE), 1);
    // emit_zs, emit_mrt (attachment 0: RD.RT_HW bgra8), emit_msaa
    regs_reset(&r);
    const AdrenoAddr zsRW = _zsRW;
    if (_zsTexture) {
        // emit_zs with a depth (or packed depth/stencil) buffer: TILE6_3, no UBWC, no separate stencil.
        REG32(&r, RB_DEPTH_BUFFER_INFO, 0, AF(RB_DEPTH_BUFFER_INFO, DEPTH_FORMAT, _zs.depthFormat) |
              AF(RB_DEPTH_BUFFER_INFO, TILEMODE, E(TILE6_3)));
        REG32(&r, RB_DEPTH_BUFFER_PITCH, 0, AFS(RB_DEPTH_BUFFER_PITCH, VALUE, _zs.pitch));
        REG32(&r, RB_DEPTH_BUFFER_ARRAY_PITCH, 0, AFS(RB_DEPTH_BUFFER_ARRAY_PITCH, VALUE, _zs.layerBytes));
        REGADDR(&r, RB_DEPTH_BUFFER_BASE, 0, 0, zsRW);
        REG32(&r, RB_DEPTH_GMEM_BASE, 0, 0);
        REG32(&r, GRAS_SU_DEPTH_BUFFER_INFO, 0, AF(GRAS_SU_DEPTH_BUFFER_INFO, DEPTH_FORMAT, _zs.depthFormat));
        REG32(&r, RB_STENCIL_BUFFER_INFO, 0, 0);
    } else {
        REG32(&r, RB_DEPTH_BUFFER_INFO, 0, AF(RB_DEPTH_BUFFER_INFO, DEPTH_FORMAT, E(DEPTH6_NONE)) |
              AF(RB_DEPTH_BUFFER_INFO, TILEMODE, E(TILE6_LINEAR)));
        REG32(&r, RB_DEPTH_BUFFER_PITCH, 0, AFS(RB_DEPTH_BUFFER_PITCH, VALUE, 0));
        REG32(&r, RB_DEPTH_BUFFER_ARRAY_PITCH, 0, AFS(RB_DEPTH_BUFFER_ARRAY_PITCH, VALUE, 0));
        REG64(&r, RB_DEPTH_BUFFER_BASE, 0, 0);
        REG32(&r, RB_DEPTH_GMEM_BASE, 0, 0);
        REG32(&r, GRAS_SU_DEPTH_BUFFER_INFO, 0, AF(GRAS_SU_DEPTH_BUFFER_INFO, DEPTH_FORMAT, E(DEPTH6_NONE)));
        REG32(&r, RB_STENCIL_BUFFER_INFO, 0, AF(RB_STENCIL_BUFFER_INFO, TILEMODE, E(TILE6_LINEAR)));
    }
    REG32(&r, RB_MRT_BUF_INFO, 0, AF(RB_MRT_BUF_INFO, COLOR_FORMAT, _format.rb) |
          AF(RB_MRT_BUF_INFO, COLOR_TILE_MODE, E(TILE6_LINEAR)) | AF(RB_MRT_BUF_INFO, COLOR_SWAP, _format.swap));
    REG32(&r, RB_MRT_PITCH, 0, AFS(RB_MRT_PITCH, VALUE, _pitch));
    REG32(&r, RB_MRT_ARRAY_PITCH, 0, AFS(RB_MRT_ARRAY_PITCH, VALUE, _rtRW.length));
    REGADDR(&r, RB_MRT_BASE, 0, 0, rtRW);
    REG32(&r, RB_MRT_BASE_GMEM, 0, 0);
    REG32(&r, SP_PS_MRT_REG, 0, AF(SP_PS_MRT_REG, COLOR_FORMAT, _format.rb) | AF(SP_PS_MRT_REG, COLOR_UINT, _format.integer == 1) |
          AF(SP_PS_MRT_REG, COLOR_SINT, _format.integer == 2));                  // F2: fd6 emit_mrt
    REGADDR(&r, RB_COLOR_FLAG_BUFFER_ADDR, 0, 0, rtR);
    REG32(&r, RB_COLOR_FLAG_BUFFER_PITCH, 0, AFS(RB_COLOR_FLAG_BUFFER_PITCH, PITCH, 0) | AFS(RB_COLOR_FLAG_BUFFER_PITCH, ARRAY_PITCH, 0));
    REG32(&r, GRAS_LRZ_MRT_BUFFER_INFO_0, 0, AF(GRAS_LRZ_MRT_BUFFER_INFO_0, COLOR_FORMAT, _format.rb));
    uint64_t srgb = AF(RB_SRGB_CNTL, SRGB_MRT0, _format.srgb);
    const AdrenoAddr *mrtRW = _mrtRW;
    for (NSUInteger n = 1; n < _mrtCount; n++) {
        AdrenoAddr rd = mrtRW[n]; rd.access = ADRENO_IB_ACCESS_READ;
        REG32(&r, RB_MRT_BUF_INFO, n, AF(RB_MRT_BUF_INFO, COLOR_FORMAT, _mrt[n].format.rb) |
              AF(RB_MRT_BUF_INFO, COLOR_TILE_MODE, E(TILE6_LINEAR)) | AF(RB_MRT_BUF_INFO, COLOR_SWAP, _mrt[n].format.swap));
        REG32(&r, RB_MRT_PITCH, n, AFS(RB_MRT_PITCH, VALUE, _mrt[n].pitch));
        REG32(&r, RB_MRT_ARRAY_PITCH, n, AFS(RB_MRT_ARRAY_PITCH, VALUE, _mrt[n].bytes));
        REGADDR(&r, RB_MRT_BASE, n, 0, mrtRW[n]);
        REG32(&r, RB_MRT_BASE_GMEM, n, 0);
        REG32(&r, SP_PS_MRT_REG, n, AF(SP_PS_MRT_REG, COLOR_FORMAT, _mrt[n].format.rb) |
              AF(SP_PS_MRT_REG, COLOR_UINT, _mrt[n].format.integer == 1) | AF(SP_PS_MRT_REG, COLOR_SINT, _mrt[n].format.integer == 2));
        REGADDR(&r, RB_COLOR_FLAG_BUFFER_ADDR, n, 0, rd);
        REG32(&r, RB_COLOR_FLAG_BUFFER_PITCH, n, AFS(RB_COLOR_FLAG_BUFFER_PITCH, PITCH, 0) | AFS(RB_COLOR_FLAG_BUFFER_PITCH, ARRAY_PITCH, 0));
        srgb |= (uint64_t)(_mrt[n].format.srgb ? 1 : 0) << n;      // SRGB_MRTn is bit n of both sRGB controls
    }
    REG32(&r, RB_SRGB_CNTL, 0, srgb);                                         // fd6 emit_mrt: srgb_cntl |= 1 << i
    REG32(&r, SP_SRGB_CNTL, 0, srgb);
    REG32(&r, GRAS_CL_ARRAY_SIZE, 0, AF(GRAS_CL_ARRAY_SIZE, VALUE, 0));
    REG32(&r, TPL1_RAS_MSAA_CNTL, 0, AF(TPL1_RAS_MSAA_CNTL, SAMPLES, E(MSAA_ONE)));
    REG32(&r, TPL1_DEST_MSAA_CNTL, 0, AF(TPL1_DEST_MSAA_CNTL, SAMPLES, E(MSAA_ONE)) | AF(TPL1_DEST_MSAA_CNTL, MSAA_DISABLE, 1));
    REG32(&r, GRAS_SC_RAS_MSAA_CNTL, 0, AF(GRAS_SC_RAS_MSAA_CNTL, SAMPLES, E(MSAA_ONE)));
    REG32(&r, GRAS_SC_DEST_MSAA_CNTL, 0, AF(GRAS_SC_DEST_MSAA_CNTL, SAMPLES, E(MSAA_ONE)) | AF(GRAS_SC_DEST_MSAA_CNTL, MSAA_DISABLE, 1));
    REG32(&r, RB_RAS_MSAA_CNTL, 0, AF(RB_RAS_MSAA_CNTL, SAMPLES, E(MSAA_ONE)));
    REG32(&r, RB_DEST_MSAA_CNTL, 0, AF(RB_DEST_MSAA_CNTL, SAMPLES, E(MSAA_ONE)) | AF(RB_DEST_MSAA_CNTL, MSAA_DISABLE, 1));
    REG32(&r, RB_RESOLVE_GMEM_BUFFER_INFO, 0, AF(RB_RESOLVE_GMEM_BUFFER_INFO, SAMPLES, E(MSAA_ONE)));
    cs_crb(cs, &r);
    // fd6_emit_sysmem<A8XX>; MTLLoadActionClear = build_p7_ib's emit_sysmem_clears block (2D engine)
    emit_gmem_cache_cntl_sysmem(cs);
    emit_static_binning_regs(cs);
    if (clears && (_clear || _zsClear || _anyMrtClear)) {
        // A depth/stencil buffer is written through the 2D engine's colour path and then read through CCU depth:
        // the bracket cleans and invalidates both (fd6_emit_flushes' FD6_FLUSH_CCU_DEPTH | FD6_INVALIDATE_CCU_DEPTH).
        emit_flushes(cs, (AdrenoFlushes){.ccuColor = YES, .invCcuColor = YES, .ccuDepth = _zsClear, .invCcuDepth = _zsClear,
                                         .invCche = YES, .wfi = YES});
        if (_clear) emit_2d_clear(cs, rtW, _pitch, &_format, 0, 0, W, H, _clearRGBA);
        for (NSUInteger n = 1; n < _mrtCount; n++)
            if (_mrt[n].clear) {
                AdrenoAddr w = mrtRW[n]; w.access = ADRENO_IB_ACCESS_WRITE;
                emit_2d_clear(cs, w, _mrt[n].pitch, &_mrt[n].format, 0, 0, W, H, _mrt[n].words);
            }
        if (_zsClear) {
            AdrenoAddr zsW = zsRW;
            zsW.access = ADRENO_IB_ACCESS_WRITE;
            emit_2d_clear_zs(cs, zsW, &_zs, (uint32_t)_zsTexture.width, (uint32_t)_zsTexture.height, _zsWords, _zsKeep);
        }
        emit_flushes(cs, (AdrenoFlushes){.ccuColor = YES, .invCcuColor = YES});
        emit_flushes(cs, (AdrenoFlushes){.ccuColor = YES, .invCcuColor = YES, .ccuDepth = _zsClear, .invCcuDepth = _zsClear,
                                         .invCche = YES, .wfi = YES});
        cs_marker(cs, E(RM6_DIRECT_RENDER));
    }
    regs_reset(&r);
    REG32(&r, RB_RENDER_CNTL, 0, AF(RB_RENDER_CNTL, RASTER_MODE, E(TYPE_TILED)) | AF(RB_RENDER_CNTL, RASTER_DIRECTION, E(LR_TB)));
    REG32(&r, GRAS_SU_RENDER_CNTL, 0, 0);
    cs_crb(cs, &r);
    emit_lrz_off(cs);
}
