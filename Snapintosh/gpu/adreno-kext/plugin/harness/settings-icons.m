/* SPDX-License-Identifier: MIT */
// System Settings pane icons on the plug-in device and on this Mac's GPU (driven by the Snapintosh umbrella's
// tools/test-adreno-settings-icons.py, which also states the checks).
// The pane rows draw icons with _IconServices_SwiftUI's AsyncIconImage: the client asks iconservicesagent, which runs
// ISGenerationRequest -generateImage (IconRendering/RenderBox for icon stacks, CoreImage compute for icns/legacy and
// type icons) on the system default Metal device; the client redraws the result on the CPU (IFGraphicsContext
// bitmapContextWithSize:scale:derivePixelFormatFromCGImage:) and WindowServer's Core Animation draws it. Each case
// runs those three stages in this process:
//   generate  ISGenerationRequest -generateImage for the case's ISIcon (bundle URL or type identifier) at SIZE pt @SCALE
//   client    the IFGraphicsContext redraw (CPU)
//   display   a CARenderer on the same device draws the client image 1:1 (frame 0) and at half size (frame 1)
// Cases of kind file/asset/symbol are CPU-decoded images (an image file, a named asset-catalog image, an SF Symbol)
// and run the display stage only.
//   settings-icons --adreno BUNDLE OUT CASES.json   the plug-in device is the system default (default-device-interpose
//                                                   inserted); native commits are intercepted, no GPU runs them
//   settings-icons --host   BUNDLE OUT CASES.json   this Mac's GPU runs everything: Apple's reference (image coverage,
//                                                   CoreImage dispatches and their texture formats)
//   environment: SETTINGS_ICONS_CS_SAMPLERS=N (adreno) stands in for a kext publishing AdrenoIBComputeSamplers = N
//   settings-icons --host-caps BUNDLE OUT CASES.json  this Mac's GPU answering capability queries like the plug-in device
//                                                   (desktop-scenes answerLike), so CoreImage picks the same kernels
// CASES.json: [{"name", "kind": bundle|type|file|asset|symbol, "path"|"type"|"asset"|"symbol", "size", "scale"}].
// Output: OUT/report.json (per case and stage: image description and coverage, commits with their work reports,
// and a census of dispatches by kernel name, draws and bound texture formats); adreno: OUT/CASE/STAGE-NNN/commands.bin per commit, for the kext validator replay.
// stderr: "@@case NAME STAGE" before each stage, so os_log lines (OS_ACTIVITY_DT_MODE=1) can be attributed.
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Metal/Metal.h>
#import <IOSurface/IOSurface.h>
#import <IOKit/IOKitLib.h>
#import <CommonCrypto/CommonDigest.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import <dlfcn.h>

extern void MTLAddDevice(id<MTLDevice>);
@interface NSObject (SettingsIconsHarness)
- (id)initWithAcceleratorPort:(unsigned int)port;
- (NSDictionary *)adrenoWorkReport;
- (void)didScheduleWithStartTime:(unsigned long long)start endTime:(unsigned long long)end error:(id)error;
- (void)didCompleteWithStartTime:(unsigned long long)start endTime:(unsigned long long)end error:(id)error;
- (id)initWithURL:(NSURL *)url;
- (id)initWithType:(NSString *)type;
- (id)initWithSize:(CGSize)size scale:(double)scale;
- (void)setIcon:(id)icon;
- (void)setImageDescriptor:(id)descriptor;
- (id)generateImage;
- (CGImageRef)CGImage;
+ (id)bitmapContextWithSize:(CGSize)size scale:(double)scale derivePixelFormatFromCGImage:(CGImageRef)image;
- (void)drawCGImage:(CGImageRef)image inRect:(CGRect)rect;
- (id)image;
- (uint32_t)resourceID;
@end

static NSString *Out, *Case = @"", *Stage = @"";
static BOOL AdrenoMode;
static NSMutableArray *Commits;            // every commit: case, stage, work report (adreno) or nothing (host)
static NSMutableDictionary *HostCensus;    // "case/stage" -> {dispatches, draws, texture formats}
static void *ReservedStart; static NSUInteger ReservedLength;

static id clean(id v) {
    if ([v isKindOfClass:[NSDictionary class]]) { NSMutableDictionary *m = [NSMutableDictionary dictionary];
        for (id k in v) m[[k description]] = clean(v[k]); return m; }
    if ([v isKindOfClass:[NSArray class]]) { NSMutableArray *a = [NSMutableArray array]; for (id x in v) [a addObject:clean(x)]; return a; }
    if ([v isKindOfClass:[NSString class]] || [v isKindOfClass:[NSNumber class]] || [v isKindOfClass:[NSNull class]]) return v;
    return [v description];
}
static NSString *key(void) { return [NSString stringWithFormat:@"%@/%@", Case, Stage]; }
static NSMutableDictionary *census(void) {
    NSMutableDictionary *c = HostCensus[key()];
    if (!c) { c = [@{@"dispatches":@0, @"draws":@0, @"commits":@0, @"compute_formats":[NSMutableSet set],
                     @"fragment_formats":[NSMutableSet set], @"kernels":[NSMutableArray array]} mutableCopy]; HostCensus[key()] = c; }
    return c;
}
static void bump(NSString *k) { @synchronized (HostCensus) { NSMutableDictionary *c = census(); c[k] = @([c[k] integerValue] + 1); } }
// Kernel census (both modes): the compute function each dispatch runs, so CoreImage's work can be compared by kernel.
static const void *const KernelNameKey = &KernelNameKey;
static void nameObject(id o, NSString *n) { if (o && n) objc_setAssociatedObject(o, KernelNameKey, n, OBJC_ASSOCIATION_COPY); }
static NSString *nameOf(id o) { return o ? objc_getAssociatedObject(o, KernelNameKey) : nil; }
static void noteKernel(id encoder) {
    NSString *n = nameOf(encoder) ?: @"unknown";
    @synchronized (HostCensus) { [census()[@"kernels"] addObject:n]; }
}

// ---- the plug-in device: commits intercepted with their kernel commands and work report, tagged with case/stage
static id adrenoDevice(NSString *bundlePath, BOOL intercept) {
    (void)MTLCopyAllDevices();
    NSBundle *bundle = [NSBundle bundleWithPath:bundlePath]; NSError *e = nil;
    if (![bundle loadAndReturnError:&e]) { fprintf(stderr, "bundle: %s\n", e.description.UTF8String); exit(65); }
    Class dc = [bundle classNamed:@"AdrenoMTLDevice"];
    Method available = class_getInstanceMethod(NSClassFromString(@"AdrenoCommandBuffer"), NSSelectorFromString(@"adrenoDrawAvailable"));
    Method copyAvailable = class_getInstanceMethod(dc, NSSelectorFromString(@"adrenoBufferCopyAvailable"));
    Class native = NSClassFromString(@"IOGPUMetalCommandBuffer");
    Method reserve = class_getInstanceMethod(native, NSSelectorFromString(@"_reserveKernelCommandBufferSpace:"));
    Method commit = class_getInstanceMethod(native, @selector(commit));
    if (!dc || !available || !copyAvailable || !reserve || !commit) { fprintf(stderr, "missing plug-in or native hooks\n"); exit(66); }
    if (intercept) {
    // This Mac's accelerator publishes neither the kext's IB ABI nor its CopyABI (as in the other harnesses).
    method_setImplementation(available, imp_implementationWithBlock(^BOOL(id cb) { (void)cb; return YES; }));
    method_setImplementation(copyAvailable, imp_implementationWithBlock(^BOOL(id d) { (void)d; return YES; }));
    // SETTINGS_ICONS_CS_SAMPLERS=N stands in for a kext that publishes AdrenoIBComputeSamplers = N (ADRENO_SETTINGS_ICONS
    // builds ask the device; older builds have no such method and are unaffected).
    const char *units = getenv("SETTINGS_ICONS_CS_SAMPLERS");
    Method samplerUnits = class_getInstanceMethod(dc, NSSelectorFromString(@"adrenoComputeSamplerUnits"));
    if (units && samplerUnits) {
        NSUInteger n = (NSUInteger)strtoul(units, NULL, 0);
        method_setImplementation(samplerUnits, imp_implementationWithBlock(^NSUInteger(id d) { (void)d; return n; }));
    }
    IMP reserveIMP = method_getImplementation(reserve);
    SEL reserveSel = method_getName(reserve);
    method_setImplementation(reserve, imp_implementationWithBlock(^void *(id cb, NSUInteger length) {
        void *p = ((void *(*)(id, SEL, NSUInteger))reserveIMP)(cb, reserveSel, length);
        ReservedStart = p; ReservedLength = length; return p; }));
    method_setImplementation(commit, imp_implementationWithBlock(^(id cb) {
        NSMutableDictionary *entry;
        @synchronized (Commits) {
            NSUInteger n = 0;
            for (NSDictionary *c in Commits) if ([c[@"case"] isEqual:Case] && [c[@"stage"] isEqual:Stage]) n++;
            NSString *rel = [NSString stringWithFormat:@"%@/%@-%03lu", Case, Stage, (unsigned long)n];
            entry = [@{@"case":Case, @"stage":Stage, @"dir":rel, @"has_commands":@(ReservedStart && ReservedLength)} mutableCopy];
            if (ReservedStart && ReservedLength) {
                NSString *dir = [Out stringByAppendingPathComponent:rel];
                [[NSFileManager defaultManager] createDirectoryAtPath:dir withIntermediateDirectories:YES attributes:nil error:NULL];
                [[NSData dataWithBytes:ReservedStart length:ReservedLength] writeToFile:[dir stringByAppendingPathComponent:@"commands.bin"] atomically:NO];
            }
            entry[@"work"] = clean([cb respondsToSelector:@selector(adrenoWorkReport)] ? [cb adrenoWorkReport] ?: @{} : @{});
            [Commits addObject:entry];
            ReservedStart = NULL; ReservedLength = 0;
        }
        // No GPU runs this: report the buffer scheduled and complete so waits and handlers proceed.
        [cb didScheduleWithStartTime:0 endTime:0 error:nil];
        [cb didCompleteWithStartTime:0 endTime:0 error:nil];
    }));
    }
    io_service_t acc = IOServiceGetMatchingService(kIOMainPortDefault, IOServiceMatching("IOAccelerator"));
    id device = [[dc alloc] initWithAcceleratorPort:acc]; IOObjectRelease(acc);
    if (!device) exit(67);
    return device;
}
// The host GPU answers capability queries like the plug-in device (desktop-scenes.m / ca-generic.m answerLike).
static void answerLike(id<MTLDevice> host, id adreno) {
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

// ---- this Mac's GPU: count what CoreImage and Core Animation ask of it (dispatches, draws, bound texture formats)
static void hookOnce(Class cls, SEL sel, id block) {
    static NSMutableSet *done; static dispatch_once_t once; dispatch_once(&once, ^{ done = [NSMutableSet set]; });
    Method m = class_getInstanceMethod(cls, sel);
    if (!m) return;
    NSValue *k = [NSValue valueWithPointer:m];
    @synchronized (done) {
        if ([done containsObject:k]) return;
        [done addObject:k];
        method_setImplementation(m, imp_implementationWithBlock(block));
    }
}
static void hookComputeClass(Class cc) {
    SEL d1 = @selector(dispatchThreadgroups:threadsPerThreadgroup:), d2 = @selector(dispatchThreads:threadsPerThreadgroup:);
    SEL d3 = @selector(dispatchThreadgroupsWithIndirectBuffer:indirectBufferOffset:threadsPerThreadgroup:);
    Method m1 = class_getInstanceMethod(cc, d1), m2 = class_getInstanceMethod(cc, d2), m3 = class_getInstanceMethod(cc, d3);
    if (m1) { IMP o1 = method_getImplementation(m1);
        hookOnce(cc, d1, ^(id s, MTLSize g, MTLSize t) { bump(@"dispatches"); noteKernel(s); ((void (*)(id, SEL, MTLSize, MTLSize))o1)(s, d1, g, t); }); }
    if (m2) { IMP o2 = method_getImplementation(m2);
        hookOnce(cc, d2, ^(id s, MTLSize g, MTLSize t) { bump(@"dispatches"); noteKernel(s); ((void (*)(id, SEL, MTLSize, MTLSize))o2)(s, d2, g, t); }); }
    if (m3) { IMP o3 = method_getImplementation(m3);
        hookOnce(cc, d3, ^(id s, id b, NSUInteger o, MTLSize t) { bump(@"dispatches"); noteKernel(s); ((void (*)(id, SEL, id, NSUInteger, MTLSize))o3)(s, d3, b, o, t); }); }
    SEL sp = @selector(setComputePipelineState:);
    Method mp = class_getInstanceMethod(cc, sp);
    if (mp) { IMP op = method_getImplementation(mp);
        hookOnce(cc, sp, ^(id s, id pso) {
            NSString *n = nameOf(pso);
            if (!n && [pso respondsToSelector:NSSelectorFromString(@"adrenoWorkDescriptor")])
                n = ((NSDictionary *(*)(id, SEL))objc_msgSend)(pso, NSSelectorFromString(@"adrenoWorkDescriptor"))[@"entry"];
            nameObject(s, n ?: @"unknown");
            ((void (*)(id, SEL, id))op)(s, sp, pso); }); }
    SEL st = @selector(setTexture:atIndex:);
    Method mt = class_getInstanceMethod(cc, st);
    if (mt) { IMP ot = method_getImplementation(mt);
        hookOnce(cc, st, ^(id s, id<MTLTexture> t, NSUInteger i) {
            if (t) @synchronized (HostCensus) { [census()[@"compute_formats"] addObject:@(t.pixelFormat)]; }
            ((void (*)(id, SEL, id, NSUInteger))ot)(s, st, t, i); }); }
}
static void hookRenderClass(Class rc) {
    SEL fs = @selector(setFragmentTexture:atIndex:);
    Method mf = class_getInstanceMethod(rc, fs);
    if (mf) { IMP of = method_getImplementation(mf);
        hookOnce(rc, fs, ^(id s, id<MTLTexture> t, NSUInteger i) {
            if (t) @synchronized (HostCensus) { [census()[@"fragment_formats"] addObject:@(t.pixelFormat)]; }
            ((void (*)(id, SEL, id, NSUInteger))of)(s, fs, t, i); }); }
    SEL dp = @selector(drawPrimitives:vertexStart:vertexCount:instanceCount:);
    Method dpm = class_getInstanceMethod(rc, dp);
    if (dpm) { IMP od = method_getImplementation(dpm);
        hookOnce(rc, dp, ^(id s, MTLPrimitiveType p, NSUInteger a, NSUInteger b, NSUInteger c) { bump(@"draws");
            ((void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger, NSUInteger))od)(s, dp, p, a, b, c); }); }
    SEL dp2 = @selector(drawPrimitives:vertexStart:vertexCount:);
    Method dpm2 = class_getInstanceMethod(rc, dp2);
    if (dpm2) { IMP od2 = method_getImplementation(dpm2);
        hookOnce(rc, dp2, ^(id s, MTLPrimitiveType p, NSUInteger a, NSUInteger b) { bump(@"draws");
            ((void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger))od2)(s, dp2, p, a, b); }); }
    SEL dp3 = @selector(drawPrimitives:vertexStart:vertexCount:instanceCount:baseInstance:);
    Method dpm3 = class_getInstanceMethod(rc, dp3);
    if (dpm3) { IMP od3 = method_getImplementation(dpm3);
        hookOnce(rc, dp3, ^(id s, MTLPrimitiveType p, NSUInteger a, NSUInteger b, NSUInteger c, NSUInteger d) { bump(@"draws");
            ((void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger, NSUInteger, NSUInteger))od3)(s, dp3, p, a, b, c, d); }); }
    SEL di = @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:instanceCount:);
    Method dim = class_getInstanceMethod(rc, di);
    if (dim) { IMP oi = method_getImplementation(dim);
        hookOnce(rc, di, ^(id s, MTLPrimitiveType p, NSUInteger n, MTLIndexType t, id b, NSUInteger o, NSUInteger c) { bump(@"draws");
            ((void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id, NSUInteger, NSUInteger))oi)(s, di, p, n, t, b, o, c); }); }
    SEL di2 = @selector(drawIndexedPrimitives:indexCount:indexType:indexBuffer:indexBufferOffset:);
    Method dim2 = class_getInstanceMethod(rc, di2);
    if (dim2) { IMP oi2 = method_getImplementation(dim2);
        hookOnce(rc, di2, ^(id s, MTLPrimitiveType p, NSUInteger n, MTLIndexType t, id b, NSUInteger o) { bump(@"draws");
            ((void (*)(id, SEL, MTLPrimitiveType, NSUInteger, MTLIndexType, id, NSUInteger))oi2)(s, di2, p, n, t, b, o); }); }
}
// The host's compute pipeline states carry their function's name (the kernel census reads it at dispatch).
static void hookPipelineNames(id<MTLDevice> device) {
    Class dc = object_getClass(device);
    SEL a = @selector(newComputePipelineStateWithFunction:error:);
    SEL b = @selector(newComputePipelineStateWithFunction:options:reflection:error:);
    SEL c = @selector(newComputePipelineStateWithDescriptor:options:reflection:error:);
    SEL d = @selector(newComputePipelineStateWithFunction:completionHandler:);
    SEL e = @selector(newComputePipelineStateWithFunction:options:completionHandler:);
    SEL f = @selector(newComputePipelineStateWithDescriptor:options:completionHandler:);
    Method ma = class_getInstanceMethod(dc, a), mb = class_getInstanceMethod(dc, b), mc = class_getInstanceMethod(dc, c),
           md = class_getInstanceMethod(dc, d), me = class_getInstanceMethod(dc, e), mf = class_getInstanceMethod(dc, f);
    if (ma) { IMP o = method_getImplementation(ma);
        hookOnce(dc, a, ^id(id s, id<MTLFunction> fn, NSError **err) { id p = ((id (*)(id, SEL, id, NSError **))o)(s, a, fn, err); nameObject(p, fn.name); return p; }); }
    if (mb) { IMP o = method_getImplementation(mb);
        hookOnce(dc, b, ^id(id s, id<MTLFunction> fn, NSUInteger opt, id *refl, NSError **err) {
            id p = ((id (*)(id, SEL, id, NSUInteger, id *, NSError **))o)(s, b, fn, opt, refl, err); nameObject(p, fn.name); return p; }); }
    if (mc) { IMP o = method_getImplementation(mc);
        hookOnce(dc, c, ^id(id s, MTLComputePipelineDescriptor *desc, NSUInteger opt, id *refl, NSError **err) {
            id p = ((id (*)(id, SEL, id, NSUInteger, id *, NSError **))o)(s, c, desc, opt, refl, err); nameObject(p, desc.computeFunction.name); return p; }); }
    if (md) { IMP o = method_getImplementation(md);
        hookOnce(dc, d, ^(id s, id<MTLFunction> fn, void (^h)(id, NSError *)) {
            NSString *n = fn.name;
            ((void (*)(id, SEL, id, id))o)(s, d, fn, ^(id p, NSError *err) { nameObject(p, n); h(p, err); }); }); }
    if (me) { IMP o = method_getImplementation(me);
        hookOnce(dc, e, ^(id s, id<MTLFunction> fn, NSUInteger opt, void (^h)(id, id, NSError *)) {
            NSString *n = fn.name;
            ((void (*)(id, SEL, id, NSUInteger, id))o)(s, e, fn, opt, ^(id p, id r, NSError *err) { nameObject(p, n); h(p, r, err); }); }); }
    if (mf) { IMP o = method_getImplementation(mf);
        hookOnce(dc, f, ^(id s, MTLComputePipelineDescriptor *desc, NSUInteger opt, void (^h)(id, id, NSError *)) {
            NSString *n = desc.computeFunction.name;
            ((void (*)(id, SEL, id, NSUInteger, id))o)(s, f, desc, opt, ^(id p, id r, NSError *err) { nameObject(p, n); h(p, r, err); }); }); }
}
// Every encoder class the host's command buffers hand out (serial and concurrent compute, render) is hooked when first
// seen, so CoreImage's and Core Animation's work is counted whichever encoder variant they ask for.
static void hookHost(id<MTLDevice> device) {
    hookPipelineNames(device);
    id<MTLCommandQueue> q = [device newCommandQueue];
    id<MTLCommandBuffer> cb = [q commandBuffer];
    Class bc = object_getClass(cb);
    [cb commit]; [cb waitUntilCompleted];
    SEL c0 = @selector(computeCommandEncoder), c1 = @selector(computeCommandEncoderWithDispatchType:);
    SEL c2 = @selector(computeCommandEncoderWithDescriptor:), r0 = @selector(renderCommandEncoderWithDescriptor:);
    Method m0 = class_getInstanceMethod(bc, c0), m1 = class_getInstanceMethod(bc, c1), m2 = class_getInstanceMethod(bc, c2),
           mr = class_getInstanceMethod(bc, r0);
    if (m0) { IMP o = method_getImplementation(m0);
        hookOnce(bc, c0, ^id(id s) { id e = ((id (*)(id, SEL))o)(s, c0); if (e) hookComputeClass(object_getClass(e)); return e; }); }
    if (m1) { IMP o = method_getImplementation(m1);
        hookOnce(bc, c1, ^id(id s, NSUInteger t) { id e = ((id (*)(id, SEL, NSUInteger))o)(s, c1, t); if (e) hookComputeClass(object_getClass(e)); return e; }); }
    if (m2) { IMP o = method_getImplementation(m2);
        hookOnce(bc, c2, ^id(id s, id d) { id e = ((id (*)(id, SEL, id))o)(s, c2, d); if (e) hookComputeClass(object_getClass(e)); return e; }); }
    if (mr) { IMP o = method_getImplementation(mr);
        hookOnce(bc, r0, ^id(id s, id d) { id e = ((id (*)(id, SEL, id))o)(s, r0, d); if (e) hookRenderClass(object_getClass(e)); return e; }); }
    for (Class c = bc; c && c != [NSObject class]; c = class_getSuperclass(c)) {
        Method m = class_getInstanceMethod(c, @selector(commit));
        if (!m) continue;
        IMP oc = method_getImplementation(m);
        hookOnce(c, @selector(commit), ^(id s) {
            @synchronized (Commits) { [Commits addObject:@{@"case":Case, @"stage":Stage}]; }
            bump(@"commits"); ((void (*)(id, SEL))oc)(s, @selector(commit)); });
        break;
    }
}

// ---- images
static NSDictionary *describe(CGImageRef c) {
    if (!c) return nil;
    CGColorSpaceRef cs = CGImageGetColorSpace(c);
    CFStringRef n = cs ? CGColorSpaceCopyName(cs) : NULL;
    float headroom = CGImageGetContentHeadroom(c);
    NSDictionary *d = @{@"width":@(CGImageGetWidth(c)), @"height":@(CGImageGetHeight(c)), @"bpc":@(CGImageGetBitsPerComponent(c)),
        @"bpp":@(CGImageGetBitsPerPixel(c)), @"bitmap_info":@(CGImageGetBitmapInfo(c)),
        @"float":@((CGImageGetBitmapInfo(c) & kCGBitmapFloatComponents) != 0), @"alpha":@(CGImageGetAlphaInfo(c)),
        @"colorspace":n ? (__bridge NSString *)n : @"", @"headroom":@(headroom)};
    if (n) CFRelease(n);
    return d;
}
// Pixels with alpha above 8/255 after drawing into an 8-bit premultiplied sRGB bitmap (0 for an all-transparent image).
static NSUInteger coverage(CGImageRef c) {
    if (!c) return 0;
    size_t w = CGImageGetWidth(c), h = CGImageGetHeight(c);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, w, h, 8, w * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return 0;
    CGContextDrawImage(ctx, CGRectMake(0, 0, w, h), c);
    const uint8_t *p = CGBitmapContextGetData(ctx);
    NSUInteger n = 0;
    for (size_t i = 0; i < w * h; i++) if (p[4 * i + 3] > 8) n++;
    CGContextRelease(ctx);
    return n;
}
static CGImageRef cgFromNSImage(NSImage *image, CGFloat points, CGFloat scale) {
    if (!image) return NULL;
    NSRect r = NSMakeRect(0, 0, points, points);
    NSGraphicsContext *g = nil;
    CGImageRef c = [image CGImageForProposedRect:&r context:g hints:@{NSImageHintCTM:[NSAffineTransform transform]}];
    if (c && CGImageGetWidth(c) >= points * scale) return c;
    // Rasterize at the requested pixel size (vector assets, symbols).
    size_t px = (size_t)(points * scale);
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, px, px, 8, 0, cs, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    NSGraphicsContext *gc = [NSGraphicsContext graphicsContextWithCGContext:ctx flipped:NO];
    [NSGraphicsContext saveGraphicsState]; [NSGraphicsContext setCurrentContext:gc];
    [image drawInRect:NSMakeRect(0, 0, px, px) fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
    [NSGraphicsContext restoreGraphicsState];
    CGImageRef out = CGBitmapContextCreateImage(ctx); CGContextRelease(ctx);
    return (CGImageRef)CFAutorelease(out);
}

// ---- the display stage: Core Animation draws the image on `device`, as WindowServer does for the pane's layer
static NSDictionary *display(id<MTLDevice> device, id<MTLCommandQueue> queue, CGImageRef image) {
    size_t px = MAX(CGImageGetWidth(image), CGImageGetHeight(image));
    size_t W = MIN((size_t)1024, MAX((size_t)64, ((px * 3 / 2 + 48) + 15) & ~(size_t)15)), H = MIN((size_t)1024, px + 32);
    IOSurfaceRef surface = IOSurfaceCreate((__bridge CFDictionaryRef)@{(id)kIOSurfaceWidth:@(W), (id)kIOSurfaceHeight:@(H),
        (id)kIOSurfaceBytesPerRow:@((W * 4 + 63) & ~63ul), (id)kIOSurfaceBytesPerElement:@4, (id)kIOSurfacePixelFormat:@(0x42475241)});
    MTLTextureDescriptor *desc = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatBGRA8Unorm width:W height:H mipmapped:NO];
    desc.usage = MTLTextureUsageRenderTarget | MTLTextureUsageShaderRead;
    id<MTLTexture> target = [device newTextureWithDescriptor:desc iosurface:surface plane:0];
    CARenderer *r = [CARenderer rendererWithMTLTexture:target options:@{kCARendererMetalCommandQueue:queue}];
    CALayer *root = [CALayer layer];
    [CATransaction begin]; [CATransaction setDisableActions:YES];
    root.frame = CGRectMake(0, 0, W, H);
    root.backgroundColor = CGColorCreateGenericRGB(0.5, 0.5, 0.5, 1); root.opaque = YES;
    CALayer *full = [CALayer layer];
    full.frame = CGRectMake(16, 16, CGImageGetWidth(image), CGImageGetHeight(image));
    full.contents = (__bridge id)image;
    [root addSublayer:full];
    [CATransaction commit];
    r.layer = root; r.bounds = root.bounds;
    NSMutableArray *frames = [NSMutableArray array];
    for (int f = 0; f < 2; f++) {
        if (f == 1) {
            [CATransaction begin]; [CATransaction setDisableActions:YES];
            CALayer *half = [CALayer layer];   // a row icon drawn below its pixel size (trilinear, as Core Animation scales icons)
            half.frame = CGRectMake(32 + CGImageGetWidth(image), 16, CGImageGetWidth(image) / 2.0, CGImageGetHeight(image) / 2.0);
            half.contents = (__bridge id)image; half.minificationFilter = kCAFilterTrilinear;
            [root addSublayer:half];
            [CATransaction commit];
        }
        [CATransaction flush];
        [r beginFrameAtTime:CACurrentMediaTime() timeStamp:NULL];
        [r addUpdateRect:root.bounds];
        [r render];
        [r endFrame];
        id<MTLCommandBuffer> cb = [queue commandBuffer]; [cb commit]; [cb waitUntilCompleted];
        // Coverage of the drawn icons: target pixels that differ from the grey background (meaningful on the host only).
        NSUInteger changed = 0;
        IOSurfaceLock(surface, kIOSurfaceLockReadOnly, NULL);
        const uint8_t *base = IOSurfaceGetBaseAddress(surface); size_t rb = IOSurfaceGetBytesPerRow(surface);
        for (size_t y = 0; y < H; y++) for (size_t x = 0; x < W; x++) {
            const uint8_t *p = base + y * rb + 4 * x;
            if (abs(p[0] - 128) > 10 || abs(p[1] - 128) > 10 || abs(p[2] - 128) > 10) changed++;
        }
        IOSurfaceUnlock(surface, kIOSurfaceLockReadOnly, NULL);
        [frames addObject:@{@"frame":@(f), @"changed_pixels":@(changed)}];
    }
    r = nil; target = nil; CFRelease(surface);
    return @{@"target":@[@(W), @(H)], @"frames":frames};
}

static NSArray *stageCommits(NSString *c, NSString *s) {
    NSMutableArray *a = [NSMutableArray array];
    @synchronized (Commits) { for (NSDictionary *e in Commits) if ([e[@"case"] isEqual:c] && [e[@"stage"] isEqual:s]) [a addObject:e]; }
    return a;
}
static void mark(NSString *c, NSString *s) { Case = c; Stage = s; fprintf(stderr, "@@case %s %s\n", c.UTF8String, s.UTF8String); fflush(stderr); }

int main(int argc, const char **argv) { @autoreleasepool {
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
    if (argc != 5) return 64;
    AdrenoMode = !strcmp(argv[1], "--adreno");
    const BOOL hostCaps = !strcmp(argv[1], "--host-caps");
    if (!AdrenoMode && !hostCaps && strcmp(argv[1], "--host")) return 64;
    Out = @(argv[3]);
    if (!Out.isAbsolutePath || [[NSFileManager defaultManager] fileExistsAtPath:Out]) return 64;
    NSArray *cases = [NSJSONSerialization JSONObjectWithData:[NSData dataWithContentsOfFile:@(argv[4])] options:0 error:NULL];
    if (![cases isKindOfClass:[NSArray class]]) return 64;
    [[NSFileManager defaultManager] createDirectoryAtPath:Out withIntermediateDirectories:YES attributes:nil error:NULL];
    Commits = [NSMutableArray array]; HostCensus = [NSMutableDictionary dictionary];
    id<MTLDevice> device;
    if (AdrenoMode) {
        id adreno = adrenoDevice(@(argv[2]), YES);
        MTLAddDevice(adreno);
        void (*setDefault)(id) = dlsym(RTLD_DEFAULT, "AdrenoSetDefaultDevice");
        if (!setDefault) { fprintf(stderr, "default-device-interpose.dylib is not inserted\n"); return 68; }
        setDefault(adreno);
        if (MTLCreateSystemDefaultDevice() != adreno) { fprintf(stderr, "the default device is not the Adreno device\n"); return 68; }
        device = adreno;
        hookComputeClass(NSClassFromString(@"AdrenoComputeCommandEncoder"));
    } else {
        device = MTLCreateSystemDefaultDevice();
        if (hostCaps) answerLike(device, adrenoDevice(@(argv[2]), NO));
        hookHost(device);
    }
    if (!dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices", RTLD_NOW) ||
        !dlopen("/System/Library/PrivateFrameworks/IconFoundation.framework/IconFoundation", RTLD_NOW)) return 69;
    id<MTLCommandQueue> queue = [device newCommandQueue];
    NSMutableArray *results = [NSMutableArray array];
    for (NSDictionary *spec in cases) @autoreleasepool {
        NSString *name = spec[@"name"], *kind = spec[@"kind"];
        CGFloat size = [spec[@"size"] doubleValue] ?: 20, scale = [spec[@"scale"] doubleValue] ?: 2;
        NSMutableDictionary *res = [@{@"name":name, @"kind":kind, @"size":@(size), @"scale":@(scale)} mutableCopy];
        CGImageRef shown = NULL;
        @try {
            if ([kind isEqual:@"bundle"] || [kind isEqual:@"type"]) {
                mark(name, @"generate");
                id icon = [kind isEqual:@"bundle"] ? [[NSClassFromString(@"ISIcon") alloc] initWithURL:[NSURL fileURLWithPath:spec[@"path"]]]
                                                   : [[NSClassFromString(@"ISIcon") alloc] initWithType:spec[@"type"]];
                id descriptor = [[NSClassFromString(@"ISImageDescriptor") alloc] initWithSize:CGSizeMake(size, size) scale:scale];
                id request = [NSClassFromString(@"ISGenerationRequest") new];
                [request setIcon:icon]; [request setImageDescriptor:descriptor];
                NSDate *t0 = [NSDate date];
                id generated = [request generateImage];
                res[@"generate_ms"] = @((NSInteger)(-t0.timeIntervalSinceNow * 1000));
                res[@"icon_class"] = icon ? @(object_getClassName(icon)) : @"";
                CGImageRef cg = [generated respondsToSelector:@selector(CGImage)] ? [generated CGImage] : NULL;
                res[@"generated"] = describe(cg) ?: [NSNull null];
                res[@"generated_coverage"] = @(coverage(cg));
                mark(name, @"client");
                if (cg) {
                    id ctx = [NSClassFromString(@"IFGraphicsContext") bitmapContextWithSize:CGSizeMake(size, size) scale:scale derivePixelFormatFromCGImage:cg];
                    [ctx drawCGImage:cg inRect:CGRectMake(0, 0, size, size)];
                    id out = [ctx image];
                    shown = [out respondsToSelector:@selector(CGImage)] ? [out CGImage] : NULL;
                    if (shown) CFRetain(shown);
                }
                res[@"client"] = describe(shown) ?: [NSNull null];
                res[@"client_coverage"] = @(coverage(shown));
            } else {
                mark(name, @"decode");
                NSImage *image = nil;
                if ([kind isEqual:@"file"]) image = [[NSImage alloc] initWithContentsOfFile:spec[@"path"]];
                else if ([kind isEqual:@"asset"]) image = [[NSBundle bundleWithPath:spec[@"path"]] imageForResource:spec[@"asset"]];
                else if ([kind isEqual:@"symbol"]) {
                    image = [NSImage imageWithSystemSymbolName:spec[@"symbol"] accessibilityDescription:nil];
                    NSImageSymbolConfiguration *c = [NSImageSymbolConfiguration configurationWithPointSize:size * 0.8 weight:NSFontWeightRegular];
                    if (spec[@"palette"]) c = [c configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationWithPaletteColors:@[NSColor.systemBlueColor, NSColor.systemGrayColor]]];
                    else if (spec[@"multicolor"]) c = [c configurationByApplyingConfiguration:[NSImageSymbolConfiguration configurationPreferringMulticolor]];
                    image = [image imageWithSymbolConfiguration:c];
                }
                shown = cgFromNSImage(image, size, scale);
                if (shown) CFRetain(shown);
                res[@"client"] = describe(shown) ?: [NSNull null];
                res[@"client_coverage"] = @(coverage(shown));
            }
            if (shown) {
                mark(name, @"display");
                res[@"display"] = display(device, queue, shown);
            }
        } @catch (NSException *x) {
            res[@"exception"] = [NSString stringWithFormat:@"%@: %@", x.name, x.reason];
        }
        if (shown) CFRelease(shown);
        mark(name, @"done");
        NSMutableDictionary *stages = [NSMutableDictionary dictionary];
        for (NSString *s in @[@"generate", @"client", @"decode", @"display"]) {
            NSArray *cs = stageCommits(name, s);
            NSDictionary *hc = HostCensus[[NSString stringWithFormat:@"%@/%@", name, s]];
            if (!cs.count && !hc) continue;
            NSMutableDictionary *st = [@{@"commits":cs} mutableCopy];
            if (hc) st[@"census"] = @{@"dispatches":hc[@"dispatches"], @"draws":hc[@"draws"], @"commits":hc[@"commits"],
                                    @"kernels":[hc[@"kernels"] sortedArrayUsingSelector:@selector(compare:)],
                                    @"compute_formats":[[hc[@"compute_formats"] allObjects] sortedArrayUsingSelector:@selector(compare:)],
                                    @"fragment_formats":[[hc[@"fragment_formats"] allObjects] sortedArrayUsingSelector:@selector(compare:)]};
            stages[s] = st;
        }
        res[@"stages"] = stages;
        [results addObject:res];
    }
    NSDictionary *report = @{@"mode":AdrenoMode ? @"adreno" : hostCaps ? @"host-caps" : @"host", @"device":device.name ?: @"", @"cases":results,
        @"boundary":AdrenoMode ? @"plug-in device as the system default; commits intercepted; no GPU submission"
                               : @"this Mac's GPU; Apple's reference"};
    NSData *json = [NSJSONSerialization dataWithJSONObject:clean(report) options:NSJSONWritingPrettyPrinted | NSJSONWritingSortedKeys error:NULL];
    if (!json || ![json writeToFile:[Out stringByAppendingPathComponent:@"report.json"] atomically:YES]) return 73;
    return 0;
} }
