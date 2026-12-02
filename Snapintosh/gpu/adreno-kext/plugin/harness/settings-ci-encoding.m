/* SPDX-License-Identifier: MIT */
// CoreImage compute kernels of the System Settings pane icons, one shape per case, on the plug-in device (driven by
// the Snapintosh umbrella's tools/test-adreno-settings-ci-encoding.py). Each sample-FORMAT case wraps a 32x32 texture of that
// pixel format (its bytes written with replaceRegion) in a CIImage and renders it scaled by 0.5 into a BGRA8 texture,
// so CoreImage's kernel samples that format; the composite case renders a BGRA8 image over an RGBA8Unorm_sRGB one, a
// two-input kernel (two sampled textures, two samplers). Native commits are intercepted; nothing is submitted to a GPU.
//   settings-ci-encoding BUNDLE OUT   (SETTINGS_ICONS_CS_SAMPLERS=N: a kext publishing AdrenoIBComputeSamplers = N)
// Output: OUT/report.json (per case: the source textures' format, size and resource IDs, a replaceRegion/getBytes round
// trip of the format on this device and on this Mac's GPU; every commit's
// work report and the CoreImage kernels dispatched) and OUT/CASE/NNN/commands.bin per commit.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <CoreImage/CoreImage.h>
#import <CoreGraphics/CoreGraphics.h>
#import <IOKit/IOKitLib.h>
#import <objc/runtime.h>
#import <objc/message.h>
extern void MTLAddDevice(id<MTLDevice>);
@interface NSObject (SettingsCIEncoding)
- (id)initWithAcceleratorPort:(unsigned int)port;
- (NSDictionary *)adrenoWorkReport;
- (NSDictionary *)adrenoWorkDescriptor;
- (uint32_t)resourceID;
- (void)didScheduleWithStartTime:(unsigned long long)start endTime:(unsigned long long)end error:(id)error;
- (void)didCompleteWithStartTime:(unsigned long long)start endTime:(unsigned long long)end error:(id)error;
@end
static NSString *Out, *Case = @"";
static NSMutableArray *Commits, *Kernels;
static void *ReservedStart; static NSUInteger ReservedLength;
static id clean(id v) {
    if ([v isKindOfClass:[NSDictionary class]]) { NSMutableDictionary *m = [NSMutableDictionary dictionary];
        for (id k in v) m[[k description]] = clean(v[k]); return m; }
    if ([v isKindOfClass:[NSArray class]]) { NSMutableArray *a = [NSMutableArray array]; for (id x in v) [a addObject:clean(x)]; return a; }
    if ([v isKindOfClass:[NSString class]] || [v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSNull class]]) return v;
    return [v description];
}
static NSUInteger BytesPerPixel(MTLPixelFormat f) {
    switch (f) {
        case MTLPixelFormatR8Unorm: case MTLPixelFormatA8Unorm: return 1;
        case MTLPixelFormatRG8Unorm: case MTLPixelFormatR16Float: case MTLPixelFormatR16Unorm: return 2;
        case MTLPixelFormatRG16Float: case MTLPixelFormatRG16Unorm: return 4;
        case MTLPixelFormatRGBA16Unorm: case MTLPixelFormatRGBA16Float: return 8;
        default: return 4;
    }
}
// A source texture with a deterministic pattern: every byte (x * 7 + y * 13 + i) & 0xff, alpha-ish channels kept high.
static id<MTLTexture> Source(id<MTLDevice> device, MTLPixelFormat format, NSUInteger n) {
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:format width:n height:n mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead;
    id<MTLTexture> t = [device newTextureWithDescriptor:d];
    if (!t) return nil;
    NSUInteger bpp = BytesPerPixel(format), row = n * bpp;
    NSMutableData *bytes = [NSMutableData dataWithLength:row * n];
    uint8_t *p = bytes.mutableBytes;
    for (NSUInteger y = 0; y < n; y++) for (NSUInteger i = 0; i < row; i++) p[y * row + i] = (uint8_t)(((i / bpp) * 7 + y * 13 + i) | 0x10);
    [t replaceRegion:MTLRegionMake2D(0, 0, n, n) mipmapLevel:0 withBytes:p bytesPerRow:row];
    return t;
}
// The bytes written with replaceRegion read back with getBytes, on this device and on this Mac's GPU (Apple's
// reference for the CPU layout of the format): both must return exactly what was written.
static NSDictionary *RoundTrip(id<MTLDevice> device, id<MTLDevice> native, MTLPixelFormat format, NSUInteger n) {
    NSMutableDictionary *r = [NSMutableDictionary dictionary];
    NSUInteger bpp = BytesPerPixel(format), row = n * bpp;
    NSMutableData *want = [NSMutableData dataWithLength:row * n];
    uint8_t *p = want.mutableBytes;
    for (NSUInteger y = 0; y < n; y++) for (NSUInteger i = 0; i < row; i++) p[y * row + i] = (uint8_t)(((i / bpp) * 7 + y * 13 + i) | 0x10);
    for (id<MTLDevice> d in @[device, native]) {
        id<MTLTexture> t = Source(d, format, n);
        NSMutableData *got = [NSMutableData dataWithLength:row * n];
        if (t) [t getBytes:got.mutableBytes bytesPerRow:row fromRegion:MTLRegionMake2D(0, 0, n, n) mipmapLevel:0];
        r[d == device ? @"adreno" : @"native"] = @(t && [got isEqualToData:want]);
    }
    return r;
}
static NSDictionary *Describe(id<MTLTexture> t) {
    return @{@"format":@(t.pixelFormat), @"width":@(t.width), @"height":@(t.height),
             @"resource":@([(id)t respondsToSelector:@selector(resourceID)] ? [(id)t resourceID] : 0)};
}
int main(int argc, const char **argv) { @autoreleasepool {
    if (argc != 3) return 64;
    Out = @(argv[2]);
    if (!Out.isAbsolutePath || [[NSFileManager defaultManager] fileExistsAtPath:Out]) return 64;
    [[NSFileManager defaultManager] createDirectoryAtPath:Out withIntermediateDirectories:YES attributes:nil error:NULL];
    Commits = [NSMutableArray array]; Kernels = [NSMutableArray array];
    (void)MTLCopyAllDevices();
    NSBundle *bundle = [NSBundle bundleWithPath:@(argv[1])]; NSError *e = nil;
    if (![bundle loadAndReturnError:&e]) { fprintf(stderr, "bundle: %s\n", e.description.UTF8String); return 65; }
    Class dc = [bundle classNamed:@"AdrenoMTLDevice"];
    Method available = class_getInstanceMethod(NSClassFromString(@"AdrenoCommandBuffer"), NSSelectorFromString(@"adrenoDrawAvailable"));
    Class native = NSClassFromString(@"IOGPUMetalCommandBuffer");
    Method reserve = class_getInstanceMethod(native, NSSelectorFromString(@"_reserveKernelCommandBufferSpace:"));
    Method commit = class_getInstanceMethod(native, @selector(commit));
    if (!dc || !available || !reserve || !commit) return 66;
    method_setImplementation(available, imp_implementationWithBlock(^BOOL(id cb) { (void)cb; return YES; }));
    const char *units = getenv("SETTINGS_ICONS_CS_SAMPLERS");
    Method samplerUnits = class_getInstanceMethod(dc, NSSelectorFromString(@"adrenoComputeSamplerUnits"));
    if (units && samplerUnits) {
        NSUInteger n = (NSUInteger)strtoul(units, NULL, 0);
        method_setImplementation(samplerUnits, imp_implementationWithBlock(^NSUInteger(id d) { (void)d; return n; }));
    }
    IMP reserveIMP = method_getImplementation(reserve); SEL reserveSel = method_getName(reserve);
    method_setImplementation(reserve, imp_implementationWithBlock(^void *(id cb, NSUInteger length) {
        void *p = ((void *(*)(id, SEL, NSUInteger))reserveIMP)(cb, reserveSel, length);
        ReservedStart = p; ReservedLength = length; return p; }));
    method_setImplementation(commit, imp_implementationWithBlock(^(id cb) {
        NSUInteger n = 0; for (NSDictionary *c in Commits) if ([c[@"case"] isEqual:Case]) n++;
        NSString *rel = [NSString stringWithFormat:@"%@/%03lu", Case, (unsigned long)n];
        NSMutableDictionary *entry = [@{@"case":Case, @"dir":rel} mutableCopy];
        if (ReservedStart && ReservedLength) {
            NSString *dir = [Out stringByAppendingPathComponent:rel];
            [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
            [[NSData dataWithBytes:ReservedStart length:ReservedLength] writeToFile:[dir stringByAppendingPathComponent:@"commands.bin"] atomically:NO];
            entry[@"has_commands"] = @YES;
        }
        entry[@"work"] = clean([cb respondsToSelector:@selector(adrenoWorkReport)] ? [cb adrenoWorkReport] ?: @{} : @{});
        [Commits addObject:entry];
        ReservedStart = NULL; ReservedLength = 0;
        [cb didScheduleWithStartTime:0 endTime:0 error:nil];
        [cb didCompleteWithStartTime:0 endTime:0 error:nil];
    }));
    // The kernel each dispatch runs, and the textures bound when it dispatches (Metal index -> resource ID, format).
    Class ce = NSClassFromString(@"AdrenoComputeCommandEncoder");
    static const void *const PipelineKey = &PipelineKey, *const TexturesKey = &TexturesKey;
    Method sp = class_getInstanceMethod(ce, @selector(setComputePipelineState:));
    IMP op = method_getImplementation(sp);
    method_setImplementation(sp, imp_implementationWithBlock(^(id s, id pso) {
        objc_setAssociatedObject(s, PipelineKey, [pso adrenoWorkDescriptor][@"entry"] ?: @"?", OBJC_ASSOCIATION_COPY);
        ((void (*)(id, SEL, id))op)(s, @selector(setComputePipelineState:), pso); }));
    Method st = class_getInstanceMethod(ce, @selector(setTexture:atIndex:));
    IMP ot = method_getImplementation(st);
    method_setImplementation(st, imp_implementationWithBlock(^(id s, id<MTLTexture> t, NSUInteger i) {
        NSMutableDictionary *m = objc_getAssociatedObject(s, TexturesKey);
        if (!m) { m = [NSMutableDictionary dictionary]; objc_setAssociatedObject(s, TexturesKey, m, OBJC_ASSOCIATION_RETAIN); }
        m[[NSString stringWithFormat:@"%lu", (unsigned long)i]] = t ? Describe(t) : [NSNull null];
        ((void (*)(id, SEL, id, NSUInteger))ot)(s, @selector(setTexture:atIndex:), t, i); }));
    for (NSString *sel in @[@"dispatchThreadgroups:threadsPerThreadgroup:", @"dispatchThreads:threadsPerThreadgroup:"]) {
        SEL d = NSSelectorFromString(sel);
        Method m = class_getInstanceMethod(ce, d);
        IMP o = method_getImplementation(m);
        method_setImplementation(m, imp_implementationWithBlock(^(id s, MTLSize g, MTLSize t) {
            [Kernels addObject:@{@"case":Case, @"entry":objc_getAssociatedObject(s, PipelineKey) ?: @"?",
                                 @"textures":[objc_getAssociatedObject(s, TexturesKey) copy] ?: @{}}];
            ((void (*)(id, SEL, MTLSize, MTLSize))o)(s, d, g, t); }));
    }
    io_service_t acc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"));
    id<MTLDevice> device = [[dc alloc] initWithAcceleratorPort:acc]; IOObjectRelease(acc);
    if (!device) return 67;
    MTLAddDevice(device);
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGColorSpaceRef linear = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
    NSArray *formats = @[@(MTLPixelFormatRGBA8Unorm_sRGB), @(MTLPixelFormatBGRA8Unorm_sRGB), @(MTLPixelFormatRG8Unorm),
                         @(MTLPixelFormatRG16Float), @(MTLPixelFormatR8Unorm), @(MTLPixelFormatA8Unorm), @(MTLPixelFormatR16Float),
                         @(MTLPixelFormatR16Unorm), @(MTLPixelFormatRG16Unorm), @(MTLPixelFormatRGBA16Unorm),
                         @(MTLPixelFormatBGR10A2Unorm), @(MTLPixelFormatRGB10A2Unorm), @(MTLPixelFormatBGRA8Unorm)];
    NSMutableArray *cases = [NSMutableArray array];
    NSMutableArray *names = [NSMutableArray array];
    for (NSNumber *f in formats) [names addObject:[NSString stringWithFormat:@"sample-%@", f]];
    [names addObject:@"composite"];
    for (NSString *name in names) @autoreleasepool {
        Case = name;
        NSMutableDictionary *row = [@{@"name":name} mutableCopy];
        @try {
            CIContext *ctx = [CIContext contextWithMTLDevice:device options:@{kCIContextCacheIntermediates:@NO}];
            id<MTLCommandQueue> queue = [device newCommandQueue];
            CIImage *image; NSMutableArray *sources = [NSMutableArray array];
            if ([name hasPrefix:@"sample-"]) {
                MTLPixelFormat f = (MTLPixelFormat)[[name substringFromIndex:7] integerValue];
                id<MTLTexture> t = Source(device, f, 32);
                if (!t) @throw [NSException exceptionWithName:@"Texture" reason:@"source texture" userInfo:nil];
                [sources addObject:Describe(t)];
                row[@"roundtrip"] = RoundTrip(device, MTLCreateSystemDefaultDevice(), f, 32);
                BOOL fl = f == MTLPixelFormatRG16Float || f == MTLPixelFormatR16Float;
                image = [[CIImage imageWithMTLTexture:t options:@{kCIImageColorSpace:(__bridge id)(fl ? linear : srgb)}]
                         imageByApplyingTransform:CGAffineTransformMakeScale(0.5, 0.5)];
            } else {
                id<MTLTexture> a = Source(device, MTLPixelFormatBGRA8Unorm, 32), b = Source(device, MTLPixelFormatRGBA8Unorm_sRGB, 32);
                [sources addObject:Describe(a)]; [sources addObject:Describe(b)];
                CIImage *top = [[CIImage imageWithMTLTexture:a options:@{kCIImageColorSpace:(__bridge id)srgb}]
                                imageByApplyingTransform:CGAffineTransformMakeScale(0.75, 0.75)];
                image = [top imageByCompositingOverImage:[CIImage imageWithMTLTexture:b options:@{kCIImageColorSpace:(__bridge id)srgb}]];
            }
            row[@"sources"] = sources;
            CGRect r = CGRectIntegral(image.extent);
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm
                                        width:(NSUInteger)r.size.width height:(NSUInteger)r.size.height mipmapped:NO];
            td.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget;
            id<MTLTexture> dst = [device newTextureWithDescriptor:td];
            row[@"destination"] = Describe(dst);
            id<MTLCommandBuffer> cb = [queue commandBuffer];
            [ctx render:image toMTLTexture:dst commandBuffer:cb bounds:r colorSpace:srgb];
            [cb commit];
            row[@"status"] = @"committed";
        } @catch (NSException *x) { row[@"status"] = @"exception"; row[@"exception"] = x.reason ?: x.name; }
        NSMutableArray *mine = [NSMutableArray array];
        for (NSDictionary *c in Commits) if ([c[@"case"] isEqual:name]) [mine addObject:c];
        row[@"commits"] = mine;
        NSMutableArray *kernels = [NSMutableArray array];
        for (NSDictionary *k in Kernels) if ([k[@"case"] isEqual:name]) [kernels addObject:k];
        row[@"kernels"] = kernels;
        [cases addObject:row];
    }
    CGColorSpaceRelease(srgb); CGColorSpaceRelease(linear);
    NSDictionary *report = @{@"cases":cases, @"cs_samplers":units ? @(units) : [NSNull null],
                             @"boundary":@"host CoreImage on the Adreno encoder; commits intercepted; no GPU submission"};
    NSData *json = [NSJSONSerialization dataWithJSONObject:clean(report) options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:NULL];
    if (!json || ![json writeToFile:[Out stringByAppendingPathComponent:@"report.json"] atomically:YES]) return 73;
    return 0;
} }
