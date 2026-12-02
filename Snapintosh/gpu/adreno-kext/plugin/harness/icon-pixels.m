/* SPDX-License-Identifier: MIT */
// icon-pixels: the CoreImage kernels behind the System Settings pane icons, executed on a Metal device and read back,
// so the guest's Adreno GPU (the AdrenoMetal plug-in is its system default device) can be checked against this Mac's
// GPU without moving images: one checksummed text line per case. The Snapintosh umbrella builds it
// (tools/build-icon-pixels.py), runs it in the guest over the console (tools/run-icon-pixels.py) and compares the
// lines with this Mac's (tools/compare-icon-pixels.py).
//
//   icon-pixels version                                  the identity line only: the binary runs, which device
//   icon-pixels synth [--repeat N] [--cases REGEX]      synthetic inputs through CoreImage kernels (cases below)
//   icon-pixels icons [--source gen|ws|both] [--size PT] [--scale S] [--cases REGEX]   system icons (icon-pixels-icons.m)
//   device: the system default device (the plug-in in the guest, this Mac's GPU here), or, on this Mac only:
//     --plugin BUNDLE     the plug-in device, commits intercepted and never executed: the encoding path (census lines
//                         are meaningful, pixels are not); --cs-samplers N stands in for a kext publishing
//                         AdrenoIBComputeSamplers = N, as the settings-icons harnesses do
//     --host-caps BUNDLE  this Mac's GPU answering capability queries like the plug-in device, so CoreImage picks the
//                         kernels it picks in the guest
//   A second plug-in in the same process is not offered: CoreImage dispatches nothing on a device Metal's list does not
//   hold, and that list exists only once MTLCopyAllDevices has loaded the installed plug-in, whose classes have the same
//   names. A candidate plug-in is checked by installing it (tools/deploy-guest-plugin.py) and running this again.
//
// synth cases: every input is generated here (gradients, checkers, stripes); nothing is read from Apple's images.
//   tex-FMT-lin / tex-FMT-near   a 64x64 texture of pixel format FMT (written with replaceRegion), scaled 2x by
//                                CoreImage's affine kernel with linear / nearest sampling, into a 128x128 BGRA8 texture
//   cg-KIND                      the same pattern as a CGImage CoreImage uploads itself (as iconservicesagent's icns and
//                                grey+alpha images reach it): rgba8 sRGB, ga8 grey+alpha, ga16f half-float grey+alpha, g8
//   lanczos-rgba8s, blur-rgba8   multi-pass chains through RGBA16Float intermediates (storage image, then sampled)
//   fill                         a generator (CoreImage's fill kernel: no sampled texture)
//   multi-N[-FMT]                N layers (2..6) of 96x96 in one srcOver chain, which CoreImage fuses into kernels
//                                sampling several textures: layer k is opaque in vertical stripe k (top 3/4) and 50%
//                                transparent across the bottom quarter, so each stripe shows whether its input was read
//   filter-srcover-2, mixed-3    CISourceOverCompositing explicitly; grey+alpha, RGBA8 sRGB and BGRA8 layers in one chain
// Each case: the destination is filled with a sentinel colour first (pixels still holding it were never written), the
// command buffer is committed and waited for, and the destination is read twice: getBytes (A) and a blit into a shared
// buffer (B). The whole case runs --repeat times from new inputs; differing hashes mean nondeterministic output.
//
// Output lines (stdout; every line ends with " *CRC", the zlib CRC-32 of the text before it, so console noise is found):
//   V  identity: tool version, mode, device, OS build, pid, the loaded plug-in's path and SHA-256 prefix
//   C  case: size, status, hashes per run (A), hash of B, sentinel pixels, 9 points, 16 samples of the middle row,
//      the 8x8 tile means, per-stripe means (multi cases); all pixel values as RRGGBBAA (8-bit, straight from BGRA8)
//   K  census of the case: dispatches, draws, and per distinct dispatch its kernel, its textures (Metal index =
//      format:origin, origin i<k> input k, o destination, v<k> a view of input k, x CoreImage's own) and samplers (s<i>)
//   I  icon (icons mode): size, coverage, mean colour, 8x8 alpha and luminance grids
//   D  the plug-in's diagnostics file for this process (/private/var/tmp/adreno-NAME-PID.log): counts and first lines
//   E  error;  END  counts
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <CoreImage/CoreImage.h>
#import <CoreGraphics/CoreGraphics.h>
#import <CommonCrypto/CommonDigest.h>
#import <IOKit/IOKitLib.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <mach-o/dyld.h>
#import <sys/sysctl.h>
#import <dlfcn.h>
#import <zlib.h>
#import "icon-pixels.h"

#define ICON_PIXELS_VERSION "1"
extern void MTLAddDevice(id<MTLDevice>);
@interface NSObject (IconPixels)
- (id)initWithAcceleratorPort:(unsigned int)port;
- (void)didScheduleWithStartTime:(unsigned long long)start endTime:(unsigned long long)end error:(id)error;
- (void)didCompleteWithStartTime:(unsigned long long)start endTime:(unsigned long long)end error:(id)error;
@end

// ---------------------------------------------------------------------------------------------------------------
// Output
// ---------------------------------------------------------------------------------------------------------------
void IPEmit(NSString *line) {
    NSString *flat = [[line stringByReplacingOccurrencesOfString:@"\n" withString:@" "]
                      stringByReplacingOccurrencesOfString:@"\r" withString:@" "];
    NSData *d = [flat dataUsingEncoding:NSUTF8StringEncoding allowLossyConversion:YES];
    uLong crc = crc32(0L, d.bytes, (uInt)d.length);
    printf("%s *%08lx\n", flat.UTF8String, crc);
    fflush(stdout);
}
NSString *IPSquash(NSString *s, NSUInteger max) {
    NSString *t = [[s ?: @"" componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]]
                   componentsJoinedByString:@"_"];
    return t.length > max ? [t substringToIndex:max] : t;
}
uint64_t IPHash(const uint8_t *p, size_t n) {
    uint64_t h = 0xcbf29ce484222325ull;                      // FNV-1a 64
    for (size_t i = 0; i < n; i++) { h ^= p[i]; h *= 0x100000001b3ull; }
    return h;
}
NSString *IPHex(const uint8_t *rgba) { return [NSString stringWithFormat:@"%02x%02x%02x%02x", rgba[0], rgba[1], rgba[2], rgba[3]]; }

// ---------------------------------------------------------------------------------------------------------------
// Devices
// ---------------------------------------------------------------------------------------------------------------
// The plug-in bundle's device, as settings-ci-encoding.m makes it. intercept: commits are captured and reported
// complete without reaching a GPU (this Mac's accelerator has neither the kext's IB ABI nor its copy ABI). add: the
// device joins MTLCopyAllDevices' list (CoreImage dispatches nothing on a device that list does not hold); a device only
// asked for its capabilities (--host-caps) must not, or frameworks that pick a device from that list (IconServices) may
// render on it.
static id PluginDevice(NSString *path, BOOL intercept, const char *csSamplers, BOOL add) {
    path = [NSURL fileURLWithPath:path].path;      // NSBundle wants an absolute path
    if (intercept) (void)MTLCopyAllDevices();
    else dlopen("/System/Library/PrivateFrameworks/IOGPU.framework/IOGPU", RTLD_NOW);
    NSBundle *bundle = [NSBundle bundleWithPath:path]; NSError *e = nil;
    if (![bundle loadAndReturnError:&e]) { IPEmit([NSString stringWithFormat:@"E bundle %@", IPSquash(e.description, 300)]); exit(65); }
    Class dc = [bundle classNamed:@"AdrenoMTLDevice"];
    if (!dc) { IPEmit(@"E bundle has no AdrenoMTLDevice"); exit(66); }
    if (intercept) {
        Method available = class_getInstanceMethod(NSClassFromString(@"AdrenoCommandBuffer"), NSSelectorFromString(@"adrenoDrawAvailable"));
        Method copyAvailable = class_getInstanceMethod(dc, NSSelectorFromString(@"adrenoBufferCopyAvailable"));
        Method commit = class_getInstanceMethod(NSClassFromString(@"IOGPUMetalCommandBuffer"), @selector(commit));
        if (!available || !commit) { IPEmit(@"E plug-in or IOGPU hooks are missing"); exit(66); }
        method_setImplementation(available, imp_implementationWithBlock(^BOOL(id cb) { (void)cb; return YES; }));
        if (copyAvailable) method_setImplementation(copyAvailable, imp_implementationWithBlock(^BOOL(id d) { (void)d; return YES; }));
        method_setImplementation(commit, imp_implementationWithBlock(^(id cb) {
            [cb didScheduleWithStartTime:0 endTime:0 error:nil];
            [cb didCompleteWithStartTime:0 endTime:0 error:nil]; }));
        Method samplerUnits = class_getInstanceMethod(dc, NSSelectorFromString(@"adrenoComputeSamplerUnits"));
        if (csSamplers && samplerUnits) {
            NSUInteger n = (NSUInteger)strtoul(csSamplers, NULL, 0);
            method_setImplementation(samplerUnits, imp_implementationWithBlock(^NSUInteger(id d) { (void)d; return n; }));
        }
    }
    io_service_t acc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"));
    id device = [[dc alloc] initWithAcceleratorPort:acc]; IOObjectRelease(acc);
    if (!device) { IPEmit(@"E the plug-in device did not initialise"); exit(67); }
    if (add) MTLAddDevice(device);
    return device;
}
// This Mac's GPU answers capability queries like the plug-in device (settings-icons.m answerLike).
static void AnswerLike(id<MTLDevice> host, id adreno) {
    NSArray *selectors = @[@"supportsTileShaders", @"supportsImageBlocks", @"areRasterOrderGroupsSupported",
        @"supportsRasterOrderGroups", @"supportsSIMDGroup", @"supportsSIMDReduction", @"supportsSIMDShuffleAndFill",
        @"isFramebufferReadSupported", @"supportsMemorylessRenderTargets", @"supportsNativeHardwareFP16",
        @"supportsBinaryArchives", @"supportsDynamicLibraries", @"supportsFunctionPointers", @"supportsRaytracing"];
    for (Class c = object_getClass(host); c; c = class_getSuperclass(c)) {
        for (NSString *n in selectors) {
            SEL sel = NSSelectorFromString(n);
            Method m = class_getInstanceMethod(c, sel);
            if (!m || strcmp(method_getTypeEncoding(m) ?: "", "B16@0:8") || ![adreno respondsToSelector:sel]) continue;
            BOOL answer = ((BOOL (*)(id, SEL))objc_msgSend)(adreno, sel);
            method_setImplementation(m, imp_implementationWithBlock(^BOOL(id s) { (void)s; return answer; }));
        }
        Method f = class_getInstanceMethod(c, @selector(supportsFamily:));
        if (f) method_setImplementation(f, imp_implementationWithBlock(^BOOL(id s, MTLGPUFamily fam) { (void)s; return [adreno supportsFamily:fam]; }));
        Method a = class_getInstanceMethod(c, @selector(argumentBuffersSupport));
        MTLArgumentBuffersTier tier = [adreno argumentBuffersSupport];
        if (a) method_setImplementation(a, imp_implementationWithBlock(^MTLArgumentBuffersTier(id s) { (void)s; return tier; }));
    }
}
// The AdrenoMetal images this process loaded, with their executables' SHA-256 prefix.
static NSArray<NSString *> *LoadedPlugins(void) {
    NSMutableArray *out = [NSMutableArray array];
    for (uint32_t i = 0; i < _dyld_image_count(); i++) {
        const char *name = _dyld_get_image_name(i);
        if (!name || !strstr(name, "/AdrenoMetal")) continue;
        if (!strstr(name, "/Contents/MacOS/AdrenoMetal")) continue;
        NSData *bytes = [NSData dataWithContentsOfFile:@(name) options:NSDataReadingMappedIfSafe error:NULL];
        uint8_t digest[CC_SHA256_DIGEST_LENGTH] = {0};
        if (bytes) CC_SHA256(bytes.bytes, (CC_LONG)bytes.length, digest);
        NSMutableString *hex = [NSMutableString string];
        for (int k = 0; k < 8; k++) [hex appendFormat:@"%02x", digest[k]];
        // System locations are printed whole; a bundle elsewhere (a host build) only by its name, so a committed
        // reference carries no local path.
        NSString *path = @(name);
        if (![path hasPrefix:@"/Library/"] && ![path hasPrefix:@"/System/"])
            path = [@"local:" stringByAppendingString:[[[path stringByDeletingLastPathComponent] stringByDeletingLastPathComponent]
                                                       stringByDeletingLastPathComponent].lastPathComponent];
        [out addObject:[NSString stringWithFormat:@"%@@%@", IPSquash(path, 160), bytes ? hex : @"unreadable"]];
    }
    return out;
}

// ---------------------------------------------------------------------------------------------------------------
// Synthetic inputs. Pattern at (x, y) of a 64x64 source: R = 4x (x gradient), G = 4y (y gradient), B a 8x8 checker of
// 64/192, A = 255; one- and two-channel formats keep R / R,G; A8 holds the x gradient as alpha.
// ---------------------------------------------------------------------------------------------------------------
static void SourcePattern(unsigned x, unsigned y, uint8_t v[4]) {
    v[0] = (uint8_t)(x * 4); v[1] = (uint8_t)(y * 4); v[2] = (((x >> 3) + (y >> 3)) & 1) ? 192 : 64; v[3] = 255;
}
static NSUInteger BytesPerPixel(MTLPixelFormat f) {
    switch (f) {
        case MTLPixelFormatR8Unorm: case MTLPixelFormatA8Unorm: return 1;
        case MTLPixelFormatRG8Unorm: case MTLPixelFormatR16Float: return 2;
        case MTLPixelFormatRGBA16Float: case MTLPixelFormatRGBA16Unorm: return 8;
        default: return 4;
    }
}
static void Encode(MTLPixelFormat f, const uint8_t v[4], uint8_t *o) {
    _Float16 h[4]; uint16_t u[4];
    for (int c = 0; c < 4; c++) { h[c] = (_Float16)(v[c] / 255.0f); u[c] = (uint16_t)(v[c] * 257u); }
    switch (f) {
        case MTLPixelFormatBGRA8Unorm: case MTLPixelFormatBGRA8Unorm_sRGB: o[0] = v[2]; o[1] = v[1]; o[2] = v[0]; o[3] = v[3]; break;
        case MTLPixelFormatRG8Unorm: o[0] = v[0]; o[1] = v[1]; break;
        case MTLPixelFormatR8Unorm: case MTLPixelFormatA8Unorm: o[0] = v[0]; break;
        case MTLPixelFormatR16Float: memcpy(o, h, 2); break;
        case MTLPixelFormatRG16Float: memcpy(o, h, 4); break;
        case MTLPixelFormatRGBA16Float: memcpy(o, h, 8); break;
        case MTLPixelFormatRGBA16Unorm: memcpy(o, u, 8); break;
        case MTLPixelFormatRGB10A2Unorm: {
            uint32_t w = (uint32_t)((v[0] * 1023u + 127u) / 255u) | (uint32_t)((v[1] * 1023u + 127u) / 255u) << 10 |
                         (uint32_t)((v[2] * 1023u + 127u) / 255u) << 20 | 3u << 30;
            memcpy(o, &w, 4); break;
        }
        default: memcpy(o, v, 4); break;       // RGBA8Unorm(_sRGB)
    }
}
static id<MTLTexture> Upload(id<MTLDevice> device, MTLPixelFormat f, NSUInteger w, NSUInteger h,
                             void (^pixel)(unsigned x, unsigned y, uint8_t v[4])) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:w height:h mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> t = [device newTextureWithDescriptor:d];
    if (!t) @throw [NSException exceptionWithName:@"texture" reason:[NSString stringWithFormat:@"no %@ texture", IPFormatName(f)] userInfo:nil];
    NSUInteger bpp = BytesPerPixel(f), row = w * bpp;
    NSMutableData *bytes = [NSMutableData dataWithLength:row * h];
    uint8_t *p = bytes.mutableBytes, v[4];
    for (unsigned y = 0; y < h; y++) for (unsigned x = 0; x < w; x++) { pixel(x, y, v); Encode(f, v, p + y * row + x * bpp); }
    [t replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:p bytesPerRow:row];
    return t;
}
static CGColorSpaceRef Space(CFStringRef name) {
    static NSMutableDictionary *spaces; static dispatch_once_t once; dispatch_once(&once, ^{ spaces = [NSMutableDictionary dictionary]; });
    @synchronized (spaces) {
        id s = spaces[(__bridge NSString *)name];
        if (!s) { CGColorSpaceRef c = CGColorSpaceCreateWithName(name); s = (__bridge_transfer id)c; spaces[(__bridge NSString *)name] = s; }
        return (__bridge CGColorSpaceRef)s;
    }
}
static BOOL FloatFormat(MTLPixelFormat f) {
    return f == MTLPixelFormatR16Float || f == MTLPixelFormatRG16Float || f == MTLPixelFormatRGBA16Float;
}
static CIImage *TextureImage(id<MTLTexture> t) {
    CGColorSpaceRef cs = FloatFormat(t.pixelFormat) ? Space(kCGColorSpaceExtendedLinearSRGB) : Space(kCGColorSpaceSRGB);
    return [CIImage imageWithMTLTexture:t options:@{kCIImageColorSpace:(__bridge id)cs}];
}
// CGImage inputs CoreImage uploads itself: rgba8 (sRGB, premultiplied), ga8 (grey gamma 2.2 + alpha), ga16f (linear grey +
// alpha, half floats), g8 (grey gamma 2.2). Grey = 4x; alpha = 255 - 2y (premultiplied grey), so both channels move.
static CGImageRef PatternCGImage(NSString *kind) {
    const size_t n = 64;
    size_t bpc = 8, comps = 4; CGColorSpaceRef cs = Space(kCGColorSpaceSRGB);
    CGBitmapInfo info = (CGBitmapInfo)kCGImageAlphaPremultipliedLast;
    if ([kind isEqual:@"ga8"]) { comps = 2; cs = Space(kCGColorSpaceGenericGrayGamma2_2); }
    else if ([kind isEqual:@"g8"]) { comps = 1; cs = Space(kCGColorSpaceGenericGrayGamma2_2); info = (CGBitmapInfo)kCGImageAlphaNone; }
    else if ([kind isEqual:@"ga16f"]) {
        comps = 2; bpc = 16; cs = Space(kCGColorSpaceExtendedLinearGray);
        info = (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapFloatComponents | kCGBitmapByteOrder16Little;
    }
    size_t row = n * comps * bpc / 8;
    NSMutableData *data = [NSMutableData dataWithLength:row * n];
    uint8_t *p = data.mutableBytes, v[4];
    for (unsigned y = 0; y < n; y++) for (unsigned x = 0; x < n; x++) {
        SourcePattern(x, y, v);
        uint8_t *o = p + y * row + x * comps * bpc / 8;
        if (comps == 4) { memcpy(o, v, 4); continue; }
        unsigned a = 255 - 2 * y, g = comps == 1 ? v[0] : (v[0] * a + 127) / 255;
        if (bpc == 16) { _Float16 h[2] = {(_Float16)(g / 255.0f), (_Float16)(a / 255.0f)}; memcpy(o, h, 4); }
        else { o[0] = (uint8_t)g; if (comps == 2) o[1] = (uint8_t)a; }
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGImageRef image = CGImageCreate(n, n, bpc, comps * bpc, row, cs, info, provider, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    return image;
}
// Stripe layers: layer k of N (W x W) is opaque colour k in stripe k above the bottom quarter, and colour k at alpha
// 128 (premultiplied) across the whole bottom quarter; transparent black elsewhere.
static const uint8_t LayerColour[6][3] = {{230, 40, 40}, {40, 200, 60}, {50, 80, 230}, {240, 200, 30}, {180, 60, 200}, {30, 210, 210}};
static void LayerPixel(unsigned k, unsigned n, unsigned w, unsigned x, unsigned y, uint8_t v[4]) {
    const unsigned stripe = w / n, band = w * 3 / 4;
    memset(v, 0, 4);
    if (y >= band) { for (int c = 0; c < 3; c++) v[c] = (uint8_t)((LayerColour[k][c] * 128u + 127u) / 255u); v[3] = 128; }
    else if (x >= k * stripe && x < (k + 1) * stripe) { memcpy(v, LayerColour[k], 3); v[3] = 255; }
}
static CGImageRef LayerCGImageGA8(unsigned k, unsigned n, unsigned w) {
    NSMutableData *data = [NSMutableData dataWithLength:w * w * 2];
    uint8_t *p = data.mutableBytes, v[4];
    for (unsigned y = 0; y < w; y++) for (unsigned x = 0; x < w; x++) {
        LayerPixel(k, n, w, x, y, v);
        p[(y * w + x) * 2] = (uint8_t)((v[0] * 77u + v[1] * 150u + v[2] * 29u) >> 8);   // premultiplied grey
        p[(y * w + x) * 2 + 1] = v[3];
    }
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)data);
    CGImageRef image = CGImageCreate(w, w, 8, 16, w * 2, Space(kCGColorSpaceGenericGrayGamma2_2),
                                     (CGBitmapInfo)kCGImageAlphaPremultipliedLast, provider, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    return image;
}

// ---------------------------------------------------------------------------------------------------------------
// One render and its two readbacks
// ---------------------------------------------------------------------------------------------------------------
static const uint8_t Sentinel[4] = {0x5a, 0xa5, 0x3c, 0xc3};   // BGRA bytes; RGBA 3ca55ac3
typedef struct { NSData *a, *b; NSString *status; } IPRender;
static IPRender RenderOnce(id<MTLDevice> device, id<MTLCommandQueue> queue, CIContext *ctx, CIImage *image, CGRect r) {
    IPRender out = {nil, nil, @"ok"};
    const NSUInteger w = (NSUInteger)r.size.width, h = (NSUInteger)r.size.height, row = w * 4;
    MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:w height:h mipmapped:NO];
    td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
    id<MTLTexture> dst = [device newTextureWithDescriptor:td];
    if (!dst) { out.status = @"nodst"; return out; }
    IPSetOrigin(dst, @"o");
    NSMutableData *fill = [NSMutableData dataWithLength:row * h];
    for (NSUInteger i = 0; i < w * h; i++) memcpy((uint8_t *)fill.mutableBytes + 4 * i, Sentinel, 4);
    [dst replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:fill.bytes bytesPerRow:row];
    id<MTLCommandBuffer> cb = [queue commandBuffer];
    [ctx render:image toMTLTexture:dst commandBuffer:cb bounds:r colorSpace:Space(kCGColorSpaceSRGB)];
    [cb commit]; [cb waitUntilCompleted];
    if (cb.status != MTLCommandBufferStatusCompleted)
        out.status = [NSString stringWithFormat:@"cb%ld:%ld", (long)cb.status, (long)cb.error.code];
    NSMutableData *a = [NSMutableData dataWithLength:row * h];
    [dst getBytes:a.mutableBytes bytesPerRow:row fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0];
    out.a = a;
    @try {
        id<MTLBuffer> buffer = [device newBufferWithLength:row * h options:MTLResourceStorageModeShared];
        id<MTLCommandBuffer> copy = [queue commandBuffer];
        id<MTLBlitCommandEncoder> blit = [copy blitCommandEncoder];
        [blit copyFromTexture:dst sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1)
                     toBuffer:buffer destinationOffset:0 destinationBytesPerRow:row destinationBytesPerImage:row * h];
        [blit endEncoding];
        [copy commit]; [copy waitUntilCompleted];
        if (copy.status == MTLCommandBufferStatusCompleted && buffer.contents) out.b = [NSData dataWithBytes:buffer.contents length:row * h];
    } @catch (NSException *x) { (void)x; }
    return out;
}
// BGRA8 rows -> RGBA8.
static NSData *ToRGBA(NSData *bgra) {
    NSMutableData *o = [bgra mutableCopy];
    uint8_t *p = o.mutableBytes;
    for (NSUInteger i = 0; i + 3 < o.length; i += 4) { uint8_t t = p[i]; p[i] = p[i + 2]; p[i + 2] = t; }
    return o;
}
static void Mean(const uint8_t *p, unsigned w, unsigned x0, unsigned y0, unsigned x1, unsigned y1, uint8_t out[4]) {
    uint64_t s[4] = {0}, n = 0;
    for (unsigned y = y0; y < y1; y++) for (unsigned x = x0; x < x1; x++, n++) for (int c = 0; c < 4; c++) s[c] += p[(y * w + x) * 4 + c];
    for (int c = 0; c < 4; c++) out[c] = n ? (uint8_t)((s[c] + n / 2) / n) : 0;
}
// "C" line fields from a readback: points, middle-row samples, tile means, stripe means.
static NSString *PixelFields(NSData *rgba, unsigned w, unsigned h, unsigned stripes) {
    const uint8_t *p = rgba.bytes;
    NSMutableArray *pts = [NSMutableArray array], *row = [NSMutableArray array];
    const unsigned px[9][2] = {{0, 0}, {w - 1, 0}, {0, h - 1}, {w - 1, h - 1}, {w / 2, h / 2},
                               {w / 4, h / 4}, {3 * w / 4, h / 4}, {w / 4, 3 * h / 4}, {3 * w / 4, 3 * h / 4}};
    for (int i = 0; i < 9; i++) [pts addObject:IPHex(p + (px[i][1] * w + px[i][0]) * 4)];
    for (unsigned i = 0; i < 16; i++) [row addObject:IPHex(p + ((h / 2) * w + (2 * i + 1) * w / 32) * 4)];
    NSMutableString *tiles = [NSMutableString string];
    uint8_t m[4];
    for (unsigned ty = 0; ty < 8; ty++) for (unsigned tx = 0; tx < 8; tx++) {
        Mean(p, w, tx * w / 8, ty * h / 8, (tx + 1) * w / 8, (ty + 1) * h / 8, m);
        [tiles appendString:IPHex(m)];
    }
    NSMutableString *s = [NSMutableString stringWithFormat:@"p=%@ g=%@ t=%@", [pts componentsJoinedByString:@","],
                          [row componentsJoinedByString:@","], tiles];
    if (stripes) {
        NSMutableArray *top = [NSMutableArray array], *band = [NSMutableArray array];
        const unsigned sw = w / stripes, b = h * 3 / 4;
        // Inset by 2 pixels so a stripe's mean never mixes in its neighbours' filtered edge.
        for (unsigned k = 0; k < stripes; k++) {
            Mean(p, w, k * sw + 2, 2, (k + 1) * sw - 2, b - 2, m); [top addObject:IPHex(m)];
            Mean(p, w, k * sw + 2, b + 2, (k + 1) * sw - 2, h - 2, m); [band addObject:IPHex(m)];
        }
        [s appendFormat:@" s=%@/%@", [top componentsJoinedByString:@","], [band componentsJoinedByString:@","]];
    }
    return s;
}

// ---------------------------------------------------------------------------------------------------------------
// synth cases
// ---------------------------------------------------------------------------------------------------------------
typedef struct { CIImage *image; CGRect rect; unsigned stripes; NSString *inputs; } IPCaseImage;
typedef IPCaseImage (^IPCaseBuilder)(id<MTLDevice> device);

static IPCaseImage FormatCase(id<MTLDevice> device, MTLPixelFormat f, BOOL nearest) {
    id<MTLTexture> t = Upload(device, f, 64, 64, ^(unsigned x, unsigned y, uint8_t v[4]) {
        SourcePattern(x, y, v);
        if (f == MTLPixelFormatA8Unorm) v[0] = (uint8_t)(x * 4);
    });
    IPSetOrigin(t, @"i0");
    CIImage *image = TextureImage(t);
    if (nearest) image = [image imageBySamplingNearest];
    image = [image imageByApplyingTransform:CGAffineTransformMakeScale(2, 2)];
    return (IPCaseImage){image, CGRectMake(0, 0, 128, 128), 0, IPFormatName(f)};
}
static IPCaseImage CGCase(NSString *kind) {
    CGImageRef cg = PatternCGImage(kind);
    CIImage *image = [[CIImage imageWithCGImage:cg options:nil] imageByApplyingTransform:CGAffineTransformMakeScale(2, 2)];
    CGImageRelease(cg);
    return (IPCaseImage){image, CGRectMake(0, 0, 128, 128), 0, [@"cg-" stringByAppendingString:kind]};
}
static IPCaseImage MultiCase(id<MTLDevice> device, unsigned n, MTLPixelFormat f, BOOL filter, BOOL mixed) {
    const unsigned w = 96;
    CIImage *out = nil;
    NSMutableArray *inputs = [NSMutableArray array];
    for (unsigned k = 0; k < n; k++) {
        CIImage *layer;
        if (mixed && k == 0) {
            CGImageRef cg = LayerCGImageGA8(k, n, w);
            layer = [CIImage imageWithCGImage:cg options:nil];
            CGImageRelease(cg);
            [inputs addObject:@"cg-ga8"];
        } else {
            MTLPixelFormat lf = mixed ? (k == 1 ? MTLPixelFormatRGBA8Unorm_sRGB : MTLPixelFormatBGRA8Unorm) : f;
            id<MTLTexture> t = Upload(device, lf, w, w, ^(unsigned x, unsigned y, uint8_t v[4]) { LayerPixel(k, n, w, x, y, v); });
            IPSetOrigin(t, [NSString stringWithFormat:@"i%u", k]);
            layer = TextureImage(t);
            [inputs addObject:IPFormatName(lf)];
        }
        if (!out) out = layer;
        else if (filter) out = [CIFilter filterWithName:@"CISourceOverCompositing"
                                     withInputParameters:@{kCIInputImageKey:layer, kCIInputBackgroundImageKey:out}].outputImage;
        else out = [layer imageByCompositingOverImage:out];
    }
    return (IPCaseImage){out, CGRectMake(0, 0, w, w), n, [inputs componentsJoinedByString:@"+"]};
}
static NSArray<NSArray *> *SynthCases(void) {
    NSMutableArray *cases = [NSMutableArray array];
    const MTLPixelFormat formats[] = {MTLPixelFormatRGBA8Unorm_sRGB, MTLPixelFormatBGRA8Unorm_sRGB, MTLPixelFormatRGBA8Unorm,
        MTLPixelFormatBGRA8Unorm, MTLPixelFormatRG8Unorm, MTLPixelFormatRG16Float, MTLPixelFormatR8Unorm, MTLPixelFormatR16Float,
        MTLPixelFormatA8Unorm, MTLPixelFormatRGBA16Float, MTLPixelFormatRGBA16Unorm, MTLPixelFormatRGB10A2Unorm};
    for (size_t i = 0; i < sizeof formats / sizeof formats[0]; i++)
        for (int nearest = 0; nearest < 2; nearest++) {
            MTLPixelFormat f = formats[i];
            [cases addObject:@[[NSString stringWithFormat:@"tex-%@-%@", IPFormatName(f), nearest ? @"near" : @"lin"],
                               ^IPCaseImage(id<MTLDevice> d) { return FormatCase(d, f, nearest); }]];
        }
    for (NSString *kind in @[@"rgba8", @"ga8", @"ga16f", @"g8"])
        [cases addObject:@[[@"cg-" stringByAppendingString:kind], ^IPCaseImage(id<MTLDevice> d) { (void)d; return CGCase(kind); }]];
    // Multi-pass chains, as the icons' downscales run: CoreImage writes RGBA16Float intermediates as storage images and
    // samples them in the next pass (Lanczos: a horizontal then a vertical pass; blur: separable passes).
    [cases addObject:@[@"lanczos-rgba8s", ^IPCaseImage(id<MTLDevice> d) {
        IPCaseImage c = FormatCase(d, MTLPixelFormatRGBA8Unorm_sRGB, NO);
        CIFilter *f = [CIFilter filterWithName:@"CILanczosScaleTransform"];
        [f setValue:[c.image imageByApplyingTransform:CGAffineTransformMakeScale(0.5, 0.5)] forKey:kCIInputImageKey];
        [f setValue:@0.625 forKey:kCIInputScaleKey];
        return (IPCaseImage){f.outputImage, CGRectMake(0, 0, 40, 40), 0, c.inputs}; }]];
    [cases addObject:@[@"blur-rgba8", ^IPCaseImage(id<MTLDevice> d) {
        IPCaseImage c = FormatCase(d, MTLPixelFormatRGBA8Unorm, NO);
        CIImage *b = [[c.image imageByClampingToExtent] imageByApplyingGaussianBlurWithSigma:2];
        return (IPCaseImage){[b imageByCroppingToRect:c.rect], c.rect, 0, c.inputs}; }]];
    [cases addObject:@[@"fill", ^IPCaseImage(id<MTLDevice> d) { (void)d;
        CIImage *c = [[CIImage imageWithColor:[CIColor colorWithRed:0.25 green:0.5 blue:0.75 alpha:1 colorSpace:Space(kCGColorSpaceSRGB)]]
                      imageByCroppingToRect:CGRectMake(0, 0, 64, 64)];
        return (IPCaseImage){c, CGRectMake(0, 0, 64, 64), 0, @"none"}; }]];
    for (unsigned n = 2; n <= 6; n++) {
        if (n == 5) continue;
        [cases addObject:@[[NSString stringWithFormat:@"multi-%u", n],
                           ^IPCaseImage(id<MTLDevice> d) { return MultiCase(d, n, MTLPixelFormatRGBA8Unorm_sRGB, NO, NO); }]];
    }
    [cases addObject:@[@"multi-6-bgra8", ^IPCaseImage(id<MTLDevice> d) { return MultiCase(d, 6, MTLPixelFormatBGRA8Unorm, NO, NO); }]];
    [cases addObject:@[@"filter-srcover-2", ^IPCaseImage(id<MTLDevice> d) { return MultiCase(d, 2, MTLPixelFormatRGBA8Unorm_sRGB, YES, NO); }]];
    [cases addObject:@[@"mixed-3", ^IPCaseImage(id<MTLDevice> d) { return MultiCase(d, 3, MTLPixelFormatRGBA8Unorm_sRGB, NO, YES); }]];
    return cases;
}
static NSUInteger CountSentinel(NSData *bgra) {
    const uint8_t *p = bgra.bytes; NSUInteger n = 0;
    for (NSUInteger i = 0; i + 3 < bgra.length; i += 4) if (!memcmp(p + i, Sentinel, 4)) n++;
    return n;
}
static int RunSynth(id<MTLDevice> device, NSRegularExpression *filter, unsigned repeat, int *count) {
    id<MTLCommandQueue> queue = [device newCommandQueue];
    CIContext *ctx = [CIContext contextWithMTLDevice:device options:@{kCIContextCacheIntermediates:@NO,
        kCIContextWorkingColorSpace:(__bridge id)Space(kCGColorSpaceExtendedLinearSRGB),
        kCIContextOutputColorSpace:(__bridge id)Space(kCGColorSpaceSRGB), kCIContextName:@"icon-pixels"}];
    int errors = 0;
    *count = 0;
    for (NSArray *c in SynthCases()) @autoreleasepool {
        NSString *name = c[0];
        if (filter && ![filter firstMatchInString:name options:0 range:NSMakeRange(0, name.length)]) continue;
        (*count)++;
        IPBeginCase(name);
        IPCaseBuilder build = c[1];
        NSMutableArray *hashes = [NSMutableArray array];
        NSString *status = @"ok", *fields = @"", *inputs = @"?", *hb = @"na";
        NSUInteger sentinel = 0; unsigned w = 0, h = 0;
        NSDate *t0 = [NSDate date];
        @try {
            for (unsigned r = 0; r < repeat; r++) @autoreleasepool {
                IPCaseImage ci = build(device);
                inputs = ci.inputs;
                w = (unsigned)ci.rect.size.width; h = (unsigned)ci.rect.size.height;
                IPRender out = RenderOnce(device, queue, ctx, ci.image, ci.rect);
                if (![out.status isEqual:@"ok"]) status = out.status;
                if (!out.a) continue;
                [hashes addObject:[NSString stringWithFormat:@"%016llx", IPHash(ToRGBA(out.a).bytes, out.a.length)]];
                if (r == 0) {
                    NSData *rgba = ToRGBA(out.a);
                    fields = PixelFields(rgba, w, h, ci.stripes);
                    sentinel = CountSentinel(out.a);
                    hb = out.b ? [NSString stringWithFormat:@"%016llx", IPHash(ToRGBA(out.b).bytes, out.b.length)] : @"na";
                }
            }
        } @catch (NSException *x) {
            status = @"exception";
            IPEmit([NSString stringWithFormat:@"E %@ %@: %@", name, IPSquash(x.name, 40), IPSquash(x.reason, 300)]);
        }
        if (![status isEqual:@"ok"]) errors++;
        IPEmit([NSString stringWithFormat:@"C %@ %ux%u st=%@ in=%@ h=%@ hb=%@ sent=%lu %@ ms=%ld", name, w, h, status, inputs,
                hashes.count ? [hashes componentsJoinedByString:@","] : @"none", hb, (unsigned long)sentinel, fields,
                (long)(-t0.timeIntervalSinceNow * 1000)]);
        IPEmitCensus(name);
    }
    return errors;
}

// ---------------------------------------------------------------------------------------------------------------
// The plug-in's diagnostics file for this process (AdrenoCommandBuffer.m): drop/refusal lines once per reason.
// ---------------------------------------------------------------------------------------------------------------
static void EmitDiagnostics(void) {
    NSString *path = [NSString stringWithFormat:@"/private/var/tmp/adreno-%s-%d.log", getprogname(), (int)getpid()];
    NSString *text = [NSString stringWithContentsOfFile:path encoding:NSUTF8StringEncoding error:NULL];
    if (!text) { IPEmit([NSString stringWithFormat:@"D diag=%@ absent", path]); return; }
    NSUInteger lines = 0, dropped = 0, refused = 0, zero = 0, shown = 0;
    NSMutableArray *first = [NSMutableArray array];
    for (NSString *l in [text componentsSeparatedByString:@"\n"]) {
        if (!l.length) continue;
        lines++;
        BOOL d = [l containsString:@"dropped:"], r = [l containsString:@"refused:"], z = [l containsString:@"zero texture:"];
        dropped += d; refused += r; zero += z;
        if ((d || r || z) && shown < 6) { [first addObject:l]; shown++; }
    }
    IPEmit([NSString stringWithFormat:@"D diag=%@ lines=%lu dropped=%lu refused=%lu zero=%lu", path, (unsigned long)lines,
            (unsigned long)dropped, (unsigned long)refused, (unsigned long)zero]);
    for (NSString *l in first) IPEmit([@"D " stringByAppendingString:l.length > 400 ? [l substringToIndex:400] : l]);
}

static void Usage(void) {
    fprintf(stderr, "usage: icon-pixels version|synth|icons [--repeat N] [--cases REGEX] [--source gen|ws|both] [--size PT] "
                    "[--scale S] [--plugin BUNDLE [--cs-samplers N] | --host-caps BUNDLE]\n");
    exit(64);
}

int main(int argc, const char **argv) { @autoreleasepool {
    if (argc < 2) Usage();
    NSString *command = @(argv[1]);
    NSString *plugin = nil, *hostCaps = nil, *source = @"both", *casesRegex = nil;
    const char *csSamplers = getenv("SETTINGS_ICONS_CS_SAMPLERS");
    unsigned repeat = 2; double size = 20, scale = 2;   // 20 pt @2x: the Settings rows' icons
    for (int i = 2; i < argc; i++) {
        NSString *a = @(argv[i]);
        if (i + 1 >= argc) Usage();
        NSString *v = @(argv[++i]);
        if ([a isEqual:@"--repeat"]) repeat = (unsigned)MAX(1, MIN(8, v.intValue));
        else if ([a isEqual:@"--cases"]) casesRegex = v;
        else if ([a isEqual:@"--plugin"]) plugin = v;
        else if ([a isEqual:@"--host-caps"]) hostCaps = v;
        else if ([a isEqual:@"--cs-samplers"]) csSamplers = argv[i];
        else if ([a isEqual:@"--source"]) source = v;
        else if ([a isEqual:@"--size"]) size = v.doubleValue;
        else if ([a isEqual:@"--scale"]) scale = v.doubleValue;
        else Usage();
    }
    if ((plugin && hostCaps) || size < 8 || size > 512 || scale < 1 || scale > 4) Usage();
    if (![@[@"version", @"synth", @"icons"] containsObject:command]) Usage();
    NSRegularExpression *filter = casesRegex ? [NSRegularExpression regularExpressionWithPattern:casesRegex options:0 error:NULL] : nil;
    if (casesRegex && !filter) Usage();

    id<MTLDevice> device; NSString *mode = @"default";
    // icons render on the system default device (IconServices picks it), which --plugin does not replace.
    if (plugin && [command isEqual:@"icons"]) Usage();
    if (plugin) { device = PluginDevice(plugin, YES, csSamplers, YES); mode = @"plugin-intercepted"; }
    else {
        device = MTLCreateSystemDefaultDevice();
        if (hostCaps) { AnswerLike(device, PluginDevice(hostCaps, NO, NULL, NO)); mode = @"host-caps"; }
    }
    if (!device) { IPEmit(@"E no Metal device"); return 70; }
    char build[64] = "?"; size_t bl = sizeof build;
    sysctlbyname("kern.osversion", build, &bl, NULL, 0);
    NSArray *loaded = LoadedPlugins();
    IPEmit([NSString stringWithFormat:@"V icon-pixels %s mode=%@ device=%@ os=%s pid=%d repeat=%u cs=%s plugin=%@", ICON_PIXELS_VERSION,
            mode, IPSquash(device.name, 60), build, (int)getpid(), repeat, csSamplers ?: "-",
            loaded.count ? [loaded componentsJoinedByString:@"|"] : @"none"]);
    if ([command isEqual:@"version"]) { IPEmit(@"END command=version cases=0 errors=0"); return 0; }
    IPCensusInstall(device);
    int errors = 0, cases = 0;
    if ([command isEqual:@"synth"]) {
        errors = RunSynth(device, filter, repeat, &cases);
    } else {
        errors = IPRunIcons(device, filter, source, size, scale, &cases);
    }
    EmitDiagnostics();
    IPEmit([NSString stringWithFormat:@"END command=%@ cases=%d errors=%d", command, cases, errors]);
    return errors ? 1 : 0;
} }
