// SPDX-License-Identifier: MIT
// A draw's samplers, texture descriptors and fragment textures, and the per-program draw plan decoded from its
// bindings (AdrenoDrawPlanOf).
// Part of AdrenoDrawCommands.m's translation unit, #included there in order; never compiled on its own.

// Fragment texture state follows fdl6_view_init<A8XX> and fd6_sampler_state_create<A8XX>.
// Resource addresses stay symbolic until the kernel has retained and mapped the command's resources.
static uint32_t AdrenoSamplerWrap(MTLSamplerAddressMode mode) {
    switch (mode) {
        case MTLSamplerAddressModeClampToEdge: return E(A6XX_TEX_CLAMP_TO_EDGE);
        case MTLSamplerAddressModeRepeat: return E(A6XX_TEX_REPEAT);
        case MTLSamplerAddressModeMirrorRepeat: return E(A6XX_TEX_MIRROR_REPEAT);
        case MTLSamplerAddressModeMirrorClampToEdge: return E(A6XX_TEX_MIRROR_CLAMP);
        case MTLSamplerAddressModeClampToZero:
        case MTLSamplerAddressModeClampToBorderColor: return E(A6XX_TEX_CLAMP_TO_BORDER);
        default: AdrenoDrawRefuse(@"sampler address mode %lu", (unsigned long)mode);
    }
}
static uint32_t AdrenoSamplerCompare(MTLCompareFunction compare) {
    switch (compare) {
        case MTLCompareFunctionNever: return E(FUNC_NEVER);
        case MTLCompareFunctionLess: return E(FUNC_LESS);
        case MTLCompareFunctionEqual: return E(FUNC_EQUAL);
        case MTLCompareFunctionLessEqual: return E(FUNC_LEQUAL);
        case MTLCompareFunctionGreater: return E(FUNC_GREATER);
        case MTLCompareFunctionNotEqual: return E(FUNC_NOTEQUAL);
        case MTLCompareFunctionGreaterEqual: return E(FUNC_GEQUAL);
        case MTLCompareFunctionAlways: return E(FUNC_ALWAYS);
        default: AdrenoDrawRefuse(@"sampler compare function %lu", (unsigned long)compare);
    }
}
static void AdrenoSamplerWords(MTLSamplerDescriptor *s, uint32_t d[4]) {
    // The LOD fields hold [0, 4095/256]: an infinite or NaN clamp is the same as the field's end (v29: the Dock's icon
    // renderer). lodAverage (quad-averaged LOD) has no A8XX bit and is approximated by per-pixel LOD.
    if (!s || s.minFilter > MTLSamplerMinMagFilterLinear || s.magFilter > MTLSamplerMinMagFilterLinear ||
        s.mipFilter > MTLSamplerMipFilterLinear)
        AdrenoDrawRefuse(@"unsupported sampler filter %lu/%lu/%lu", (unsigned long)s.minFilter, (unsigned long)s.magFilter,
                         (unsigned long)s.mipFilter);
    const double lodMin = isnan(s.lodMinClamp) ? 0 : s.lodMinClamp;
    const double lodMax = isnan(s.lodMaxClamp) ? 4095.0 / 256.0 : s.lodMaxClamp;
    if (lodMin > lodMax) AdrenoDrawRefuse(@"sampler LOD clamp %g > %g", lodMin, lodMax);
    // Anisotropy rounds down to the power of two A8XX encodes (1..16).
    NSUInteger aniso = MIN(MAX(s.maxAnisotropy, (NSUInteger)1), (NSUInteger)16);
    while (aniso & (aniso - 1)) aniso &= aniso - 1;
    unsigned anisoBits = (unsigned)__builtin_ctz((unsigned)aniso);
    uint32_t linear = aniso > 1 ? E(A6XX_TEX_ANISO) : E(A6XX_TEX_LINEAR);
#if defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX
    d[0] = DF(A6XX_TEX_SAMP_0, MIPFILTER_LINEAR_NEAR, s.mipFilter == MTLSamplerMipFilterLinear) |
           DF(A6XX_TEX_SAMP_0, XY_MAG, s.magFilter == MTLSamplerMinMagFilterLinear ? linear : E(A6XX_TEX_NEAREST)) |
           DF(A6XX_TEX_SAMP_0, XY_MIN, s.minFilter == MTLSamplerMinMagFilterLinear ? linear : E(A6XX_TEX_NEAREST)) |
           DF(A6XX_TEX_SAMP_0, WRAP_S, AdrenoSamplerWrap(s.sAddressMode)) |
           DF(A6XX_TEX_SAMP_0, WRAP_T, AdrenoSamplerWrap(s.tAddressMode)) |
           DF(A6XX_TEX_SAMP_0, WRAP_R, AdrenoSamplerWrap(s.rAddressMode)) |
           DF(A6XX_TEX_SAMP_0, ANISO, anisoBits);
    double limit = s.mipFilter == MTLSamplerMipFilterNotMipmapped ? 0.25 : 4095.0 / 256.0;
    double lo = s.normalizedCoordinates ? fmin(fmax(lodMin, 0), limit) : 0;
    double hi = s.normalizedCoordinates ? fmin(fmax(lodMax, 0), limit) : 0;
    d[1] = DFIX(A6XX_TEX_SAMP_1, MAX_LOD, 8, hi) | DFIX(A6XX_TEX_SAMP_1, MIN_LOD, 8, lo) |
           DF(A6XX_TEX_SAMP_1, COMPARE_FUNC, AdrenoSamplerCompare(s.compareFunction)) |
           DF(A6XX_TEX_SAMP_1, UNNORM_COORDS, !s.normalizedCoordinates);
    d[2] = DF(A6XX_TEX_SAMP_2, REDUCTION_MODE, E(A6XX_REDUCTION_MODE_AVERAGE)) |
           DF(A6XX_TEX_SAMP_2, CHROMA_LINEAR, s.magFilter == MTLSamplerMinMagFilterLinear && s.minFilter == MTLSamplerMinMagFilterLinear);
    d[3] = 0;
#else
    d[0] = DF(A8XX_TEX_SAMP_0, MIPFILTER_LINEAR_NEAR, s.mipFilter == MTLSamplerMipFilterLinear) |
           DF(A8XX_TEX_SAMP_0, MIPMAPING_DIS, s.mipFilter == MTLSamplerMipFilterNotMipmapped) |
           DF(A8XX_TEX_SAMP_0, XY_MAG, s.magFilter == MTLSamplerMinMagFilterLinear ? linear : E(A6XX_TEX_NEAREST)) |
           DF(A8XX_TEX_SAMP_0, XY_MIN, s.minFilter == MTLSamplerMinMagFilterLinear ? linear : E(A6XX_TEX_NEAREST)) |
           DF(A8XX_TEX_SAMP_0, WRAP_S, AdrenoSamplerWrap(s.sAddressMode)) |
           DF(A8XX_TEX_SAMP_0, WRAP_T, AdrenoSamplerWrap(s.tAddressMode)) |
           DF(A8XX_TEX_SAMP_0, WRAP_R, AdrenoSamplerWrap(s.rAddressMode)) |
           DF(A8XX_TEX_SAMP_0, ANISO, anisoBits);
    double limit = s.mipFilter == MTLSamplerMipFilterNotMipmapped ? 0.25 : 4095.0 / 256.0;
    double lo = s.normalizedCoordinates ? fmin(fmax(lodMin, 0), limit) : 0;
    double hi = s.normalizedCoordinates ? fmin(fmax(lodMax, 0), limit) : 0;
    d[1] = DFIX(A8XX_TEX_SAMP_1, MAX_LOD, 8, hi) | DFIX(A8XX_TEX_SAMP_1, MIN_LOD, 8, lo) |
           DF(A8XX_TEX_SAMP_1, REDUCTION_MODE, E(A6XX_REDUCTION_MODE_AVERAGE)) |
           DF(A8XX_TEX_SAMP_1, COMPARE_FUNC, AdrenoSamplerCompare(s.compareFunction)) |
           DF(A8XX_TEX_SAMP_1, CHROMA_LINEAR, s.magFilter == MTLSamplerMinMagFilterLinear && s.minFilter == MTLSamplerMinMagFilterLinear) |
           DF(A8XX_TEX_SAMP_1, UNNORM_COORDS, !s.normalizedCoordinates);
    d[2] = d[3] = 0;
#endif
    BOOL zero = s.sAddressMode == MTLSamplerAddressModeClampToZero || s.tAddressMode == MTLSamplerAddressModeClampToZero ||
                s.rAddressMode == MTLSamplerAddressModeClampToZero;
    BOOL border = s.sAddressMode == MTLSamplerAddressModeClampToBorderColor || s.tAddressMode == MTLSamplerAddressModeClampToBorderColor ||
                  s.rAddressMode == MTLSamplerAddressModeClampToBorderColor;
    if (zero && border && s.borderColor != MTLSamplerBorderColorTransparentBlack)
        AdrenoDrawRefuse(@"different border colors on sampler axes are not supported");
    if (zero || border) {
        uint32_t color = E(A6XX_BORDER_COLOR_0_0_0_0);
        if (border) switch (s.borderColor) {
            case MTLSamplerBorderColorTransparentBlack: break;
            case MTLSamplerBorderColorOpaqueBlack: color = E(A6XX_BORDER_COLOR_0_0_0_1); break;
            case MTLSamplerBorderColorOpaqueWhite: color = E(A6XX_BORDER_COLOR_1_1_1_1); break;
            default: AdrenoDrawRefuse(@"sampler border color %lu", (unsigned long)s.borderColor);
        }
#if defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX
        d[2] |= DF(A6XX_TEX_SAMP_2, FASTBORDERCOLOR, color) | DF(A6XX_TEX_SAMP_2, FASTBORDERCOLOREN, 1);
#else
        d[2] = DF(A8XX_TEX_SAMP_2, FASTBORDERCOLOR, color) | DF(A8XX_TEX_SAMP_2, FASTBORDERCOLOREN, 1);
#endif
    }
}
// The linear TEX formats (fd6_format_table.c) of what the plug-in samples or fetches: TEX format, bytes per pixel, swap,
// the format's own channel mapping (missing colour channels 0, alpha 1; A8 in W) and sRGB decode.
typedef struct { uint32_t fmt, cpp, swap, swiz[4]; BOOL srgb; } AdrenoTexFormat;
static BOOL AdrenoTexFormatOf(MTLPixelFormat format, AdrenoTexFormat *out) {
#if defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX
    const uint32_t X = E(A6XX_TEX_X), Y = E(A6XX_TEX_Y), Z = E(A6XX_TEX_Z), W = E(A6XX_TEX_W);
    const uint32_t O = E(A6XX_TEX_ZERO), I = E(A6XX_TEX_ONE), WZYX = E(WZYX), WXYZ = E(WXYZ);
#else
    const uint32_t X = E(A8XX_SWIZ_X), Y = E(A8XX_SWIZ_Y), Z = E(A8XX_SWIZ_Z), W = E(A8XX_SWIZ_W);
    const uint32_t O = E(A8XX_SWIZ_ZERO), I = E(A8XX_SWIZ_ONE), WZYX = E(WZYX), WXYZ = E(WXYZ);
#endif
    switch (format) {
        case MTLPixelFormatRGBA8Unorm_sRGB: *out = (AdrenoTexFormat){E(FMT6_8_8_8_8_UNORM), 4, WZYX, {X, Y, Z, W}, YES}; return YES;
        case MTLPixelFormatRGBA8Unorm: *out = (AdrenoTexFormat){E(FMT6_8_8_8_8_UNORM), 4, WZYX, {X, Y, Z, W}, NO}; return YES;
        case MTLPixelFormatBGRA8Unorm_sRGB: *out = (AdrenoTexFormat){E(FMT6_8_8_8_8_UNORM), 4, WXYZ, {X, Y, Z, W}, YES}; return YES;
        case MTLPixelFormatBGRA8Unorm: *out = (AdrenoTexFormat){E(FMT6_8_8_8_8_UNORM), 4, WXYZ, {X, Y, Z, W}, NO}; return YES;
        case MTLPixelFormatR8Unorm: *out = (AdrenoTexFormat){E(FMT6_8_UNORM), 1, WZYX, {X, O, O, I}, NO}; return YES;
        case MTLPixelFormatRG8Unorm: *out = (AdrenoTexFormat){E(FMT6_8_8_UNORM), 2, WZYX, {X, Y, O, I}, NO}; return YES;
        case MTLPixelFormatRGBA16Float: *out = (AdrenoTexFormat){E(FMT6_16_16_16_16_FLOAT), 8, WZYX, {X, Y, Z, W}, NO}; return YES;
        case MTLPixelFormatR16Float: *out = (AdrenoTexFormat){E(FMT6_16_FLOAT), 2, WZYX, {X, O, O, I}, NO}; return YES;
        case MTLPixelFormatRG16Float: *out = (AdrenoTexFormat){E(FMT6_16_16_FLOAT), 4, WZYX, {X, Y, O, I}, NO}; return YES;
        // v31: WindowServer samples A8 masks (text, shapes) and 384x384 RGBA16Unorm images (Dock icons).
        case MTLPixelFormatA8Unorm: *out = (AdrenoTexFormat){E(FMT6_8_UNORM), 1, WZYX, {O, O, O, X}, NO}; return YES;
        case MTLPixelFormatR16Unorm: *out = (AdrenoTexFormat){E(FMT6_16_UNORM), 2, WZYX, {X, O, O, I}, NO}; return YES;
        case MTLPixelFormatRG16Unorm: *out = (AdrenoTexFormat){E(FMT6_16_16_UNORM), 4, WZYX, {X, Y, O, I}, NO}; return YES;
        case MTLPixelFormatRGBA16Unorm: *out = (AdrenoTexFormat){E(FMT6_16_16_16_16_UNORM), 8, WZYX, {X, Y, Z, W}, NO}; return YES;
        case MTLPixelFormatR32Float: *out = (AdrenoTexFormat){E(FMT6_32_FLOAT), 4, WZYX, {X, O, O, I}, NO}; return YES;
        case MTLPixelFormatRG32Float: *out = (AdrenoTexFormat){E(FMT6_32_32_FLOAT), 8, WZYX, {X, Y, O, I}, NO}; return YES;
        case MTLPixelFormatRGBA32Float: *out = (AdrenoTexFormat){E(FMT6_32_32_32_32_FLOAT), 16, WZYX, {X, Y, Z, W}, NO}; return YES;
        // v35: 'l10r' surfaces (fd6_format_table.c B10G10R10A2_UNORM / R10G10B10A2_UNORM: FMT6_10_10_10_2_UNORM).
        case MTLPixelFormatBGR10A2Unorm: *out = (AdrenoTexFormat){E(FMT6_10_10_10_2_UNORM), 4, WXYZ, {X, Y, Z, W}, NO}; return YES;
        case MTLPixelFormatRGB10A2Unorm: *out = (AdrenoTexFormat){E(FMT6_10_10_10_2_UNORM), 4, WZYX, {X, Y, Z, W}, NO}; return YES;
        // F2: integer textures (read with read()/txf; Core Animation's brim passes read RG16Uint): the format's channels,
        // 0 and 1 for the rest.
#define INT_TEX(MTL, FMT, CPP, SX, SY, SZ, SW) case MTLPixelFormat##MTL: \
            *out = (AdrenoTexFormat){E(FMT), CPP, WZYX, {SX, SY, SZ, SW}, NO}; return YES;
        INT_TEX(R8Uint, FMT6_8_UINT, 1, X, O, O, I) INT_TEX(R8Sint, FMT6_8_SINT, 1, X, O, O, I)
        INT_TEX(RG8Uint, FMT6_8_8_UINT, 2, X, Y, O, I) INT_TEX(RG8Sint, FMT6_8_8_SINT, 2, X, Y, O, I)
        INT_TEX(RGBA8Uint, FMT6_8_8_8_8_UINT, 4, X, Y, Z, W) INT_TEX(RGBA8Sint, FMT6_8_8_8_8_SINT, 4, X, Y, Z, W)
        INT_TEX(R16Uint, FMT6_16_UINT, 2, X, O, O, I) INT_TEX(R16Sint, FMT6_16_SINT, 2, X, O, O, I)
        INT_TEX(RG16Uint, FMT6_16_16_UINT, 4, X, Y, O, I) INT_TEX(RG16Sint, FMT6_16_16_SINT, 4, X, Y, O, I)
        INT_TEX(RGBA16Uint, FMT6_16_16_16_16_UINT, 8, X, Y, Z, W) INT_TEX(RGBA16Sint, FMT6_16_16_16_16_SINT, 8, X, Y, Z, W)
        INT_TEX(R32Uint, FMT6_32_UINT, 4, X, O, O, I) INT_TEX(R32Sint, FMT6_32_SINT, 4, X, O, O, I)
        INT_TEX(RG32Uint, FMT6_32_32_UINT, 8, X, Y, O, I) INT_TEX(RG32Sint, FMT6_32_32_SINT, 8, X, Y, O, I)
        INT_TEX(RGBA32Uint, FMT6_32_32_32_32_UINT, 16, X, Y, Z, W) INT_TEX(RGBA32Sint, FMT6_32_32_32_32_SINT, 16, X, Y, Z, W)
#undef INT_TEX
        default: return NO;
    }
}
// fdl6_view_init<A8XX> for one linear level (a 2D image, or a one-slice 3D one): the T# words except the base address
// (dwords 0 and 1's BASE_HI stay zero for the relocation). Returns the bytes the view covers (rows * pitch).
static uint64_t AdrenoLinearViewWords(uint32_t d[16], const AdrenoTexFormat *f, const uint32_t swiz[4], uint64_t rowBytes,
                                      uint64_t width, uint64_t height, BOOL volume) {
    uint64_t size = rowBytes * height;
    // Level 0 has an explicit pitch; MIN_LINE_OFFSET is the lower levels' pitch alignment, the one AdrenoLevelLayout
    // lays them out with (AdrenoMipLineShift: 256 bytes where the pitch allows it).
    uint32_t minLine = (uint32_t)AdrenoMipLineShift((NSUInteger)rowBytes);
    memset(d, 0, 64);
    uint64_t slice = (size + 4095) & ~4095ull;
#if defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX
    d[0] = DF(A6XX_TEX_MEMOBJ_0, TILE_MODE, E(TILE6_LINEAR)) | DF(A6XX_TEX_MEMOBJ_0, SRGB, f->srgb) |
           DF(A6XX_TEX_MEMOBJ_0, SWIZ_X, swiz[0]) | DF(A6XX_TEX_MEMOBJ_0, SWIZ_Y, swiz[1]) |
           DF(A6XX_TEX_MEMOBJ_0, SWIZ_Z, swiz[2]) | DF(A6XX_TEX_MEMOBJ_0, SWIZ_W, swiz[3]) |
           DF(A6XX_TEX_MEMOBJ_0, SAMPLES, E(MSAA_ONE)) | DF(A6XX_TEX_MEMOBJ_0, FMT, f->fmt) |
           DF(A6XX_TEX_MEMOBJ_0, SWAP, f->swap);
    d[1] = DF(A6XX_TEX_MEMOBJ_1, WIDTH, width) | DF(A6XX_TEX_MEMOBJ_1, HEIGHT, height);
    d[2] = DF(A6XX_TEX_MEMOBJ_2, PITCHALIGN, minLine) | DF(A6XX_TEX_MEMOBJ_2, PITCH, rowBytes) |
           DF(A6XX_TEX_MEMOBJ_2, TYPE, volume ? E(A6XX_TEX_3D) : E(A6XX_TEX_2D));
    d[3] = DFS(A6XX_TEX_MEMOBJ_3, ARRAY_PITCH, slice);
    if (volume) {
        if (slice > (15ull << 12)) AdrenoDrawRefuse(@"one-slice 3D texture of %llu bytes exceeds the 60 KiB minimum slice field", slice);
        d[3] |= DFS(A6XX_TEX_MEMOBJ_3, MIN_LAYERSZ, slice);
    }
    d[5] = DF(A6XX_TEX_MEMOBJ_5, DEPTH, 1);
#else
    d[1] = DF(A8XX_TEX_MEMOBJ_1, TYPE, volume ? E(A6XX_TEX_3D) : E(A6XX_TEX_2D)) | DF(A8XX_TEX_MEMOBJ_1, DEPTH, 1);
    d[2] = DF(A8XX_TEX_MEMOBJ_2, WIDTH, width) | DF(A8XX_TEX_MEMOBJ_2, HEIGHT, height) |
           DF(A8XX_TEX_MEMOBJ_2, SAMPLES, E(MSAA_ONE));
    d[3] = DF(A8XX_TEX_MEMOBJ_3, FMT, f->fmt) | DF(A8XX_TEX_MEMOBJ_3, SWAP, f->swap) |
           DF(A8XX_TEX_MEMOBJ_3, SWIZ_X, swiz[0]) | DF(A8XX_TEX_MEMOBJ_3, SWIZ_Y, swiz[1]) |
           DF(A8XX_TEX_MEMOBJ_3, SWIZ_Z, swiz[2]) | DF(A8XX_TEX_MEMOBJ_3, SWIZ_W, swiz[3]);
    d[4] = DF(A8XX_TEX_MEMOBJ_4, TILE_MODE, E(TILE6_LINEAR)) | DF(A8XX_TEX_MEMOBJ_4, SRGB, f->srgb);
    d[6] = DF(A8XX_TEX_MEMOBJ_6, TEX_LINE_OFFSET, rowBytes * 8) | DF(A8XX_TEX_MEMOBJ_6, MIN_LINE_OFFSET, minLine);
    // Array stride is unused for this single layer, but its field still requires 4 KiB alignment.
    d[7] = DFS(A8XX_TEX_MEMOBJ_7, ARRAY_SLICE_OFFSET, slice);
    if (volume) {
        // fd6_view.cc (A8XX): a 3D view also carries MIN_ARRAY_SLIZE_OFFSET, the last level's slice size (fd6_layout.c:
        // level 0 of a 3D layout is align(rows * pitch, 4096)); this one level is that slice. 4 bits of 4 KiB units.
        if (slice > (15ull << 12)) AdrenoDrawRefuse(@"one-slice 3D texture of %llu bytes exceeds the 60 KiB minimum slice field", slice);
        d[7] |= DFS(A8XX_TEX_MEMOBJ_7, MIN_ARRAY_SLIZE_OFFSET, slice);
    }
#endif
    return size;
}
static AdrenoAddr AdrenoTextureWords(id<MTLTexture> texture, id<MTLDevice> device, uint32_t d[16]) {
    // A 3D texture one slice deep (CoreAnimation binds 1x1x1 ones to its generic shader's colour cubes) is that
    // slice's 2D layout sampled through a TEX_3D descriptor; deeper volumes need the 4 KiB slice layout
    // (fd6_layout.c) that our texture allocations do not have yet, so they are refused.
    const BOOL volume = texture.textureType == MTLTextureType3D;
    if (volume && texture.depth != 1)
        AdrenoDrawRefuse(@"sampled 3D texture is %lu slices deep: only one-slice 3D textures are built", (unsigned long)texture.depth);
    // A mipmapped 2D texture (or a view of a parent's levels) names all of its levels in the T# (MIPLVLS) when each
    // recorded level is where the GPU derives it; otherwise it samples its first level only, as before
    // (docs/USERSPACE-GRAPHICS-20261019.md, "Fix: mip levels the GPU can sample").
    if (![texture isKindOfClass:[IOGPUMetalTexture class]] || texture.device != device ||
        ![texture respondsToSelector:@selector(adrenoGetLinearLayout:)] || (texture.textureType != MTLTextureType2D && !volume) ||
        texture.sampleCount != 1 || (volume && texture.mipmapLevelCount != 1) || texture.arrayLength != 1 || texture.depth != 1 ||
        (texture.usage != MTLTextureUsageUnknown && !(texture.usage & MTLTextureUsageShaderRead)))
        AdrenoDrawRefuse(@"sampled texture must be a native single-level linear 2D (or one-slice 3D) texture on this device; "
                         @"texture %@", AdrenoDescribeTarget(texture));
    AdrenoLinearTextureLayout l = {0};
    if (![(id<AdrenoLinearTexture>)texture adrenoGetLinearLayout:&l] || l.width != texture.width ||
        l.height != texture.height || l.format != texture.pixelFormat || !l.width || !l.height ||
        l.width > 16384 || l.height > 16384 || l.allocationBytes != AdrenoGPUBackingSize(texture))
        AdrenoDrawRefuse(@"sampled texture has an unknown or inconsistent linear layout; texture %@", AdrenoDescribeTarget(texture));
    AdrenoTexFormat tf;
    if (!AdrenoTexFormatOf(l.format, &tf)) AdrenoDrawRefuse(@"sampled texture format %lu is not supported yet", (unsigned long)l.format);
    // The texture's swizzle (MTLTextureDescriptor.swizzle) applied after the format's own channel mapping
    // (fd6_view.cc: the view swizzle composed with the format swizzle into SWIZ_X..W).
    uint32_t swiz[4];
    {
        const MTLTextureSwizzleChannels sw = texture.swizzle;
        const MTLTextureSwizzle pick[4] = {sw.red, sw.green, sw.blue, sw.alpha};
        for (int c = 0; c < 4; c++) switch (pick[c]) {
#if defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX
            case MTLTextureSwizzleZero: swiz[c] = E(A6XX_TEX_ZERO); break;
            case MTLTextureSwizzleOne: swiz[c] = E(A6XX_TEX_ONE); break;
#else
            case MTLTextureSwizzleZero: swiz[c] = E(A8XX_SWIZ_ZERO); break;
            case MTLTextureSwizzleOne: swiz[c] = E(A8XX_SWIZ_ONE); break;
#endif
            case MTLTextureSwizzleRed: case MTLTextureSwizzleGreen: case MTLTextureSwizzleBlue: case MTLTextureSwizzleAlpha:
                swiz[c] = tf.swiz[pick[c] - MTLTextureSwizzleRed]; break;
            default: AdrenoDrawRefuse(@"sampled texture swizzle %u is not a Metal swizzle", (unsigned)pick[c]);
        }
    }
    if (!l.rowBytes || l.rowBytes % 64 || l.offset % 64 || l.rowBytes < l.width * tf.cpp ||
        l.rowBytes > 0xffffff / 8 || l.offset > l.allocationBytes ||
        l.height > (l.allocationBytes - l.offset) / l.rowBytes)
        AdrenoDrawRefuse(@"sampled texture rows need 64-byte alignment and must fit the allocation");
    uint64_t size = AdrenoLinearViewWords(d, &tf, swiz, l.rowBytes, l.width, l.height, volume);
    // Mip levels: level k's pitch is align(max(1, pitch0 >> k), 64 << MIN_LINE_OFFSET) and the levels follow level 0
    // back to back (Mesa fdl_pitch / fd6_layout.c). The T# names them only when every recorded level is exactly there;
    // the relocation then spans all of them. At most 16 levels (MIPLVLS has 4 bits).
    const NSUInteger levels = texture.mipmapLevelCount;
    if (!volume && levels > 1 && levels <= 16) {
        const uint64_t align = 64ull << AdrenoMipLineShift((NSUInteger)l.rowBytes);
        uint64_t at = l.offset + l.rowBytes * l.height;
        BOOL same = YES;
        for (NSUInteger k = 1; k < levels && same; k++) {
            AdrenoLinearTextureLayout m = {0};
            const uint64_t pitch = (MAX(1ull, (uint64_t)l.rowBytes >> k) + align - 1) & ~(align - 1);
            same = AdrenoLinearLayoutAtLevel(texture, k, &m) && m.offset == at && m.rowBytes == pitch &&
                   m.width == MAX((NSUInteger)1, l.width >> k) && m.height == MAX((NSUInteger)1, l.height >> k) &&
                   m.format == l.format && m.allocationBytes == l.allocationBytes && m.offset <= m.allocationBytes &&
                   m.height <= (m.allocationBytes - m.offset) / m.rowBytes;
            if (same) at = m.offset + m.rowBytes * m.height;
        }
        if (same) {
#if defined(ADRENO_TARGET_A7XX) && ADRENO_TARGET_A7XX
            d[0] |= DF(A6XX_TEX_MEMOBJ_0, MIPLVLS, levels - 1);
#else
            d[6] |= DF(A8XX_TEX_MEMOBJ_6, MIPLVLS, levels - 1);
#endif
            size = at - l.offset;
        } else {
            static dispatch_once_t once;
            dispatch_once(&once, ^{ os_log_error(OS_LOG_DEFAULT, "AdrenoMetal: mipmapped texture levels are not where the GPU "
                                                 "derives them: sampling level 0 only (%{public}@)", AdrenoDescribeTarget(texture)); });
        }
    }
    return AdrenoResourceAddr(texture, l.offset, size, ADRENO_IB_ACCESS_READ, ADRENO_IB_ALIGN_LOG2_TEXTURE, @"sampled texture");
}
// One colour attachment as the pass renders it: its level's linear layout inside the texture's allocation.
typedef struct {
    __unsafe_unretained id<MTLTexture> texture;
    MTLPixelFormat format;
    uint64_t offset, pitch, width, height;
} AdrenoAttachmentView;
// The framebuffer-fetch T# of colour attachment n (patch_fb_read_sysmem: fdl6_view_init of the surface, level and
// layer as rendered, the format's own channel mapping with an identity view swizzle, 2D, one level).
static AdrenoAddr AdrenoAttachmentViewWords(const AdrenoAttachmentView *v, uint32_t n, uint32_t d[16]) {
    AdrenoTexFormat tf;
    if (!AdrenoTexFormatOf(v->format, &tf))
        AdrenoDrawRefuse(@"framebuffer fetch of colour %u: format %lu has no texture view", n, (unsigned long)v->format);
    if (v->pitch % 64 || v->pitch > 0xffffff / 8 || v->pitch < v->width * tf.cpp)
        AdrenoDrawRefuse(@"framebuffer fetch of colour %u: rows of %llu bytes", n, v->pitch);
    uint64_t size = AdrenoLinearViewWords(d, &tf, tf.swiz, v->pitch, v->width, v->height, NO);
    return AdrenoResourceAddr(v->texture, v->offset, size, ADRENO_IB_ACCESS_READ, ADRENO_IB_ALIGN_LOG2_TEXTURE,
                              [NSString stringWithFormat:@"framebuffer fetch view of colour %u", n]);
}

// The T# of a used texture binding the draw leaves unbound: a 1x1 RGBA8 image on the kext's zero page (4 KiB of zeros,
// GPU read-only), 2D or, for a texture3d binding, one-slice 3D, so a read returns transparent black and never touches
// unmapped memory.
static AdrenoAddr AdrenoZeroTextureWordsOf(BOOL texture3d, uint32_t d[16]) {
    AdrenoTexFormat tf;
    if (!AdrenoTexFormatOf(MTLPixelFormatRGBA8Unorm, &tf)) AdrenoDrawBug(@"RGBA8 texture format");
    (void)AdrenoLinearViewWords(d, &tf, tf.swiz, 64, 1, 1, texture3d);
    return AdrenoZeroAddr();
}
static AdrenoAddr AdrenoZeroTextureWords(NSDictionary *binding, uint32_t d[16]) {
    return AdrenoZeroTextureWordsOf([binding[@"type"] hasPrefix:@"texture3d<"], d);
}
static void emit_texture_load(AdrenoCS *cs, uint32_t type, uint32_t count, AdrenoAddr address) {
    uint64_t start = cs_dwords(cs);
    PKT7(cs, E(CP_LOAD_STATE6_FRAG), PF(CP_LOAD_STATE6_0, DST_OFF, 0) | PF(CP_LOAD_STATE6_0, STATE_TYPE, type) |
         PF(CP_LOAD_STATE6_0, STATE_SRC, E(SS6_INDIRECT)) | PF(CP_LOAD_STATE6_0, STATE_BLOCK, E(SB6_FS_TEX)) |
         PF(CP_LOAD_STATE6_0, NUM_UNIT, count), 0, 0);
    cs_reloc(cs, ADRENO_SPACE_IB, start + 2, ADRENO_SPACE_IB, start + 3, ADRENO_IB_HI_BITS_REG64, address);
}
static void emit_fragment_textures(AdrenoCS *cs, NSDictionary *fs, id<MTLDevice> device,
                                    id<MTLTexture> const __strong *textures, id<MTLSamplerState> const __strong *samplers,
                                    const AdrenoFBReads *fb, const AdrenoAttachmentView *views, NSUInteger attachments) {
    uint32_t count = (uint32_t)PU(fs, @"num_samp");
    AdrenoRegs r;
    regs_reset(&r);
    if (!count) {
        REG64(&r, SP_PS_SAMPLER_BASE, 0, 0);
        REG64(&r, SP_PS_TEXMEMOBJ_BASE, 0, 0);
        REG32(&r, SP_PS_TSIZE, 0, AF(SP_PS_TSIZE, VALUE, 0));
        cs_crb(cs, &r);
        return;
    }
    if (count > ADRENO_DRAW_TEXTURE_SLOTS) AdrenoDrawBug(@"fragment texture count %u", count);
    uint32_t td[ADRENO_DRAW_TEXTURE_SLOTS][16] = {0}, sd[ADRENO_DRAW_TEXTURE_SLOTS][4] = {0};
    AdrenoAddr addresses[ADRENO_DRAW_TEXTURE_SLOTS] = {0};
    BOOL usedT[ADRENO_DRAW_TEXTURE_SLOTS] = {NO}, usedS[ADRENO_DRAW_TEXTURE_SLOTS] = {NO};
    // v38 (com.apple.dock.extra, loginwindow): textures and samplers a function declares but the draw does not supply.
    // ir3's ntex / nsamp are 1 + the highest T# / S# a texture instruction names (BINDING-ABI 3.4), so a binding at or
    // above them is never read; an argument without uses (reflection `used` false) is never read either and stays a
    // hole. A used one left unbound (Metal leaves what it reads undefined) gets a 1x1 transparent-black texture on the
    // kext's zero page, or Metal's default sampler state.
    NSDictionary *stats = PDict(PDict(PDict(fs, @"sidecar"), @"ir3"), @"stats");
    const NSInteger namedT = PInt(stats, @"ntex"), namedS = PInt(stats, @"nsamp");
    for (NSDictionary *b in Bindings(fs, @"texture")) {
        if (!BoundOrUsed(b)) continue;
        NSInteger slot = PInt(b, @"slot"), index = PInt(b, @"metal_index");
        if (slot >= 0 && slot >= namedT) continue;
        if (slot < 0 || slot >= count || index < 0 || index >= ADRENO_DRAW_TEXTURE_SLOTS || usedT[slot])
            AdrenoDrawRefuse(@"fragment texture(%ld) maps to invalid or duplicate slot %ld", (long)index, (long)slot);
        if (!textures[index]) {
            if (!Used(b)) continue;
            AdrenoLogZeroTexture(PDict(PDict(fs, @"sidecar"), @"reflection")[@"function"], b[@"arg"], index);
            addresses[slot] = AdrenoZeroTextureWords(b, td[slot]);
        } else {
            addresses[slot] = AdrenoTextureWords(textures[index], device, td[slot]);
        }
        usedT[slot] = YES;
    }
    for (uint32_t k = 0; k < fb->count; k++) {         // framebuffer fetch: the attachment's view at the rewritten T#
        const uint32_t slot = fb->read[k].slot, n = fb->read[k].attachment;
        if (slot >= count || usedT[slot])
            AdrenoDrawRefuse(@"framebuffer fetch of colour %u: T# %u is outside the %u loaded or holds a texture binding", n, slot, count);
        if (n >= attachments)
            AdrenoDrawRefuse(@"framebuffer fetch of colour %u, which the render pass does not attach (%lu attachments)", n,
                             (unsigned long)attachments);
        addresses[slot] = AdrenoAttachmentViewWords(&views[n], n, td[slot]);
        usedT[slot] = YES;
    }
    for (NSDictionary *b in Bindings(fs, @"sampler")) {
        if (!BoundOrUsed(b)) continue;
        NSInteger slot = PInt(b, @"slot"), index = PInt(b, @"metal_index");
        if (slot >= 0 && slot >= namedS) continue;
        if (slot < 0 || slot >= count || index < 0 || index >= ADRENO_DRAW_SAMPLER_SLOTS || usedS[slot])
            AdrenoDrawRefuse(@"fragment sampler(%ld) maps to invalid or duplicate slot %ld", (long)index, (long)slot);
        id<MTLSamplerState> sampler = samplers[index];
        if (!sampler) {
            if (!Used(b)) continue;
            static MTLSamplerDescriptor *standard;
            static dispatch_once_t once;
            dispatch_once(&once, ^{ standard = [MTLSamplerDescriptor new]; });   // nearest, clamp to edge, no mips
            AdrenoSamplerWords(standard, sd[slot]);
            usedS[slot] = YES;
            continue;
        }
        if (sampler.device != device || ![(id)sampler respondsToSelector:@selector(adrenoSamplerDescriptor)])
            AdrenoDrawRefuse(@"fragment sampler(%ld) is missing or belongs to another device", (long)index);
        AdrenoSamplerWords([(id)sampler adrenoSamplerDescriptor], sd[slot]);
        usedS[slot] = YES;
    }
    for (NSDictionary *constant in AdrenoConstantSamplers(fs)) {
        NSUInteger slot = (NSUInteger)PU(constant, @"slot");
        if (usedS[slot]) AdrenoDrawRefuse(@"constant sampler would overwrite an API sampler");
        NSArray *words = PArray(constant, @"a8xx_tex_samp");
        for (unsigned i = 0; i < 4; i++) sd[slot][i] = AdrenoHexWord(words[i]);
        usedS[slot] = YES;
    }
    uint64_t ta = cs_data(cs, td, count * 64, count * 64);
    uint64_t sa = cs_data(cs, sd, count * 16, (count * 16 + 63) & ~63u);
    for (uint32_t i = 0; i < count; i++) if (usedT[i])
        cs_reloc(cs, ADRENO_SPACE_DATA, ta + i * 64 + ADRENO_TEX_DESC_BASE_LO_OFF,
                 ADRENO_SPACE_DATA, ta + i * 64 + ADRENO_TEX_DESC_BASE_HI_OFF, ADRENO_IB_HI_BITS_DESC, addresses[i]);
    AdrenoAddr tex = AdrenoPackageAddr(ta, count * 64, ADRENO_IB_ALIGN_LOG2_TEXTURE);
    AdrenoAddr samp = AdrenoPackageAddr(sa, count * 16, ADRENO_IB_ALIGN_LOG2_TEXTURE);
    emit_texture_load(cs, E(ST6_SHADER), count, samp);
    emit_texture_load(cs, E(ST6_CONSTANTS), count, tex);
    REGADDR(&r, SP_PS_SAMPLER_BASE, 0, 0, samp);
    REGADDR(&r, SP_PS_TEXMEMOBJ_BASE, 0, 0, tex);
    REG32(&r, SP_PS_TSIZE, 0, AF(SP_PS_TSIZE, VALUE, count));
    cs_crb(cs, &r);
}
// emit_fragment_textures from the plan: the same loops, checks and helpers over the decoded tables.
static void emit_fragment_textures_planned(AdrenoCS *cs, const AdrenoTexturePlan *t, id<MTLDevice> device,
                                           id<MTLTexture> const __strong *textures, id<MTLSamplerState> const __strong *samplers,
                                           const AdrenoFBReads *fb, const AdrenoAttachmentView *views, NSUInteger attachments) {
    uint32_t count = t->count;
    AdrenoRegs r;
    regs_reset(&r);
    if (!count) {
        REG64(&r, SP_PS_SAMPLER_BASE, 0, 0);
        REG64(&r, SP_PS_TEXMEMOBJ_BASE, 0, 0);
        REG32(&r, SP_PS_TSIZE, 0, AF(SP_PS_TSIZE, VALUE, 0));
        cs_crb(cs, &r);
        return;
    }
    if (count > ADRENO_DRAW_TEXTURE_SLOTS) AdrenoDrawBug(@"fragment texture count %u", count);
    uint32_t td[ADRENO_DRAW_TEXTURE_SLOTS][16] = {0}, sd[ADRENO_DRAW_TEXTURE_SLOTS][4] = {0};
    AdrenoAddr addresses[ADRENO_DRAW_TEXTURE_SLOTS] = {0};
    BOOL usedT[ADRENO_DRAW_TEXTURE_SLOTS] = {NO}, usedS[ADRENO_DRAW_TEXTURE_SLOTS] = {NO};
    const NSInteger namedT = t->namedT, namedS = t->namedS;
    for (uint32_t k = 0; k < t->nTexture; k++) {
        const AdrenoPlanTexture *b = &t->texture[k];
        NSInteger slot = b->slot, index = b->index;
        if (slot >= 0 && slot >= namedT) continue;
        if (slot < 0 || slot >= count || index < 0 || index >= ADRENO_DRAW_TEXTURE_SLOTS || usedT[slot])
            AdrenoDrawRefuse(@"fragment texture(%ld) maps to invalid or duplicate slot %ld", (long)index, (long)slot);
        if (!textures[index]) {
            if (!b->used) continue;
            AdrenoLogZeroTexture(t->function, b->arg, index);
            addresses[slot] = AdrenoZeroTextureWordsOf(b->texture3d, td[slot]);
        } else {
            addresses[slot] = AdrenoTextureWords(textures[index], device, td[slot]);
        }
        usedT[slot] = YES;
    }
    for (uint32_t k = 0; k < fb->count; k++) {         // framebuffer fetch: the attachment's view at the rewritten T#
        const uint32_t slot = fb->read[k].slot, n = fb->read[k].attachment;
        if (slot >= count || usedT[slot])
            AdrenoDrawRefuse(@"framebuffer fetch of colour %u: T# %u is outside the %u loaded or holds a texture binding", n, slot, count);
        if (n >= attachments)
            AdrenoDrawRefuse(@"framebuffer fetch of colour %u, which the render pass does not attach (%lu attachments)", n,
                             (unsigned long)attachments);
        addresses[slot] = AdrenoAttachmentViewWords(&views[n], n, td[slot]);
        usedT[slot] = YES;
    }
    for (uint32_t k = 0; k < t->nSampler; k++) {
        const AdrenoPlanSampler *b = &t->sampler[k];
        NSInteger slot = b->slot, index = b->index;
        if (slot >= 0 && slot >= namedS) continue;
        if (slot < 0 || slot >= count || index < 0 || index >= ADRENO_DRAW_SAMPLER_SLOTS || usedS[slot])
            AdrenoDrawRefuse(@"fragment sampler(%ld) maps to invalid or duplicate slot %ld", (long)index, (long)slot);
        id<MTLSamplerState> sampler = samplers[index];
        if (!sampler) {
            if (!b->used) continue;
            static MTLSamplerDescriptor *standard;
            static dispatch_once_t once;
            dispatch_once(&once, ^{ standard = [MTLSamplerDescriptor new]; });   // nearest, clamp to edge, no mips
            AdrenoSamplerWords(standard, sd[slot]);
            usedS[slot] = YES;
            continue;
        }
        if (sampler.device != device || ![(id)sampler respondsToSelector:@selector(adrenoSamplerDescriptor)])
            AdrenoDrawRefuse(@"fragment sampler(%ld) is missing or belongs to another device", (long)index);
        AdrenoSamplerWords([(id)sampler adrenoSamplerDescriptor], sd[slot]);
        usedS[slot] = YES;
    }
    for (uint32_t k = 0; k < t->nConstant; k++) {
        NSUInteger slot = t->constant[k].slot;
        if (usedS[slot]) AdrenoDrawRefuse(@"constant sampler would overwrite an API sampler");
        for (unsigned i = 0; i < 4; i++) sd[slot][i] = t->constant[k].words[i];
        usedS[slot] = YES;
    }
    uint64_t ta = cs_data(cs, td, count * 64, count * 64);
    uint64_t sa = cs_data(cs, sd, count * 16, (count * 16 + 63) & ~63u);
    for (uint32_t i = 0; i < count; i++) if (usedT[i])
        cs_reloc(cs, ADRENO_SPACE_DATA, ta + i * 64 + ADRENO_TEX_DESC_BASE_LO_OFF,
                 ADRENO_SPACE_DATA, ta + i * 64 + ADRENO_TEX_DESC_BASE_HI_OFF, ADRENO_IB_HI_BITS_DESC, addresses[i]);
    AdrenoAddr tex = AdrenoPackageAddr(ta, count * 64, ADRENO_IB_ALIGN_LOG2_TEXTURE);
    AdrenoAddr samp = AdrenoPackageAddr(sa, count * 16, ADRENO_IB_ALIGN_LOG2_TEXTURE);
    emit_texture_load(cs, E(ST6_SHADER), count, samp);
    emit_texture_load(cs, E(ST6_CONSTANTS), count, tex);
    REGADDR(&r, SP_PS_SAMPLER_BASE, 0, 0, samp);
    REGADDR(&r, SP_PS_TEXMEMOBJ_BASE, 0, 0, tex);
    REG32(&r, SP_PS_TSIZE, 0, AF(SP_PS_TSIZE, VALUE, count));
    cs_crb(cs, &r);
}
// The fragment texture tables as emit_fragment_textures reads them; throws where reading the export throws.
static BOOL AdrenoDecodeTextures(NSDictionary *fs, AdrenoTexturePlan *t, NSMutableArray *keep) {
    uint64_t count = PU(fs, @"num_samp");
    t->count = (uint32_t)count;
    t->nTexture = t->nSampler = t->nConstant = 0;
    t->namedT = t->namedS = 0;
    t->function = nil;
    if (!count) return YES;
    if (count > ADRENO_DRAW_TEXTURE_SLOTS) return NO;     // the export path reports it (a builder bug at every draw)
    NSDictionary *stats = PDict(PDict(PDict(fs, @"sidecar"), @"ir3"), @"stats");
    t->namedT = PInt(stats, @"ntex"); t->namedS = PInt(stats, @"nsamp");
    for (NSDictionary *b in Bindings(fs, @"texture")) {
        if (!BoundOrUsed(b)) continue;
        if (t->nTexture >= ADRENO_PLAN_BINDINGS) return NO;
        AdrenoPlanTexture *e = &t->texture[t->nTexture++];
        e->slot = PInt(b, @"slot"); e->index = PInt(b, @"metal_index"); e->used = Used(b);
        id type = b[@"type"];
        if (type && ![type isKindOfClass:[NSString class]]) return NO;
        e->texture3d = [type hasPrefix:@"texture3d<"];
        e->arg = b[@"arg"];
        if (e->arg) [keep addObject:e->arg];
    }
    id function = PDict(PDict(fs, @"sidecar"), @"reflection")[@"function"];
    t->function = function;
    if (function) [keep addObject:function];
    for (NSDictionary *b in Bindings(fs, @"sampler")) {
        if (!BoundOrUsed(b)) continue;
        if (t->nSampler >= ADRENO_PLAN_BINDINGS) return NO;
        AdrenoPlanSampler *e = &t->sampler[t->nSampler++];
        e->slot = PInt(b, @"slot"); e->index = PInt(b, @"metal_index"); e->used = Used(b);
    }
    for (NSDictionary *constant in AdrenoConstantSamplers(fs)) {
        if (t->nConstant >= ADRENO_DRAW_SAMPLER_SLOTS) return NO;
        AdrenoPlanConstantSampler *e = &t->constant[t->nConstant++];
        e->slot = (NSUInteger)PU(constant, @"slot");
        NSArray *words = PArray(constant, @"a8xx_tex_samp");
        if (words.count < 4 || e->slot >= ADRENO_DRAW_SAMPLER_SLOTS) return NO;
        for (unsigned i = 0; i < 4; i++) e->words[i] = AdrenoHexWord(words[i]);
    }
    return YES;
}

// A recording stream's dwords and relocations, when they can be replayed anywhere: IB-space positions only, no data
// area (whose offsets would move), every relocation's resource logged.
static BOOL AdrenoRecordOf(AdrenoCS *rec, NSData **words, NSData **relocs, NSArray **resources) {
    const AdrenoRelocDraft *d = rec->_relocs.bytes;
    const NSUInteger n = rec->_relocs.length / sizeof *d;
    if (rec->_data.length || rec->_record.count != n) return NO;
    for (NSUInteger i = 0; i < n; i++)
        if (d[i].loSpace != ADRENO_SPACE_IB || (d[i].hiSpace != ADRENO_SPACE_IB && d[i].hiSpace != ADRENO_SPACE_NONE) ||
            d[i].kind == ADRENO_IB_RELOC_PACKAGE)
            return NO;
    *words = [rec->_w copy]; *relocs = [rec->_relocs copy]; *resources = [rec->_record copy];
    return YES;
}
static AdrenoCS *AdrenoRecordingCS(void) {
    AdrenoCS *rec = [AdrenoCS new];
    rec->_record = [NSMutableArray array];
    return rec;
}
// The plan: decoded and recorded with the draw path's own functions and arguments; nil when anything does not decode.
static AdrenoDrawPlan *AdrenoBuildDrawPlan(AdrenoDrawProgram *program) {
    NSDictionary *vs = program.vertexProgram, *fs = program.fragmentProgram;
    AdrenoDrawPlan *p = [AdrenoDrawPlan new];
    NSMutableArray *keep = [NSMutableArray array];
    // emitDraw's program groups, exactly as it calls them.
    AdrenoCS *rec = AdrenoRecordingCS();
    AdrenoAddr vsCode = AdrenoResourceAddr(program.vertexCodeBuffer, 0, program.vertexCodeBuffer.length,
                                           ADRENO_IB_ACCESS_READ, ADRENO_IB_ALIGN_LOG2_SHADER, @"vertex code");
    AdrenoAddr fsCode = AdrenoResourceAddr(program.fragmentCodeBuffer, 0, program.fragmentCodeBuffer.length,
                                           ADRENO_IB_ACCESS_READ, ADRENO_IB_ALIGN_LOG2_SHADER, @"fragment code");
    uint64_t ntex = PU(fs, @"num_samp"), nsamp = ntex;
    BOOL pixlod = PInt(fs, @"need_pixlod") != 0;
    emit_program_config(rec, vs, fs, ntex, nsamp, program->_fb.count != 0);
    emit_shader_regs(rec, vs, YES, vsCode, pixlod);
    emit_shader_regs(rec, fs, NO, fsCode, pixlod);
    p->_mrt = emit_program_linkage(rec, vs, fs, program.linkage);
    emit_interp_regs(rec, vs, fs);
    NSData *words, *relocs; NSArray *resources;
    if (!AdrenoRecordOf(rec, &words, &relocs, &resources)) return nil;
    p->_progWords = words; p->_progRelocs = relocs; p->_progResources = resources;
    p->_writesZ = Valid(POutputRegid(fs, FRAG_RESULT_DEPTH));
    p->_writesStencil = Valid(POutputRegid(fs, FRAG_RESULT_STENCIL));
    NSArray<NSNumber *> *attributes = AdrenoVertexAttributes(vs);
    if (attributes.count > 32) return nil;
    p->_attributeCount = attributes.count;
    for (NSUInteger i = 0; i < attributes.count; i++) p->_attributes[i] = attributes[i].unsignedIntegerValue;
    if (!AdrenoDecodeStage(vs, &p->_vs) || !AdrenoDecodeStage(fs, &p->_fs)) return nil;
    if (!AdrenoDecodeTextures(fs, &p->_textures, keep)) return nil;
    p->_pointSize = Valid(POutputRegid(vs, VARYING_SLOT_PSIZ));
    // emitDraw's driver constant-data UBO loads.
    AdrenoCS *tail = AdrenoRecordingCS();
    emit_driver_ubos(tail, vs, YES, program.vertexCodeBuffer);
    emit_driver_ubos(tail, fs, NO, program.fragmentCodeBuffer);
    if (!AdrenoRecordOf(tail, &words, &relocs, &resources)) return nil;
    p->_tailWords = words; p->_tailRelocs = relocs; p->_tailResources = resources;
    p->_keep = keep;
    return p;
}
// ADRENO_DRAW_PLAN=0 (read once): every draw takes the export path (an A/B switch for the tests).
static BOOL AdrenoDrawPlansEnabled(void) {
    static BOOL enabled; static dispatch_once_t once;
    dispatch_once(&once, ^{ const char *e = getenv("ADRENO_DRAW_PLAN"); enabled = !e || strcmp(e, "0"); });
    return enabled;
}
// The program's plan, built at its first draw (under the program's lock, once; immutable afterwards).
static AdrenoDrawPlan *AdrenoDrawPlanOf(AdrenoDrawProgram *program) {
    if (!AdrenoDrawPlansEnabled()) return nil;
    os_unfair_lock_lock(&program->_planLock);
    if (!program->_planTried) {
        program->_planTried = YES;
        @try { program->_plan = AdrenoBuildDrawPlan(program); }
        @catch (id error) { program->_plan = nil; }      // the export path refuses (or reports) the same way at each draw
    }
    AdrenoDrawPlan *plan = program->_plan;
    os_unfair_lock_unlock(&program->_planLock);
    return plan;
}
