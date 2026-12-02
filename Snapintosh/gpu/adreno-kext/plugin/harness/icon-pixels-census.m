/* SPDX-License-Identifier: MIT */
// icon-pixels' census (the K lines): which kernels CoreImage dispatches on the device and which textures (format,
// origin) and samplers each dispatch binds. Swizzles the device's own encoder classes in this process only.
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#import <objc/runtime.h>
#import <objc/message.h>
#import "icon-pixels.h"

@interface NSObject (IconPixelsCensus)
- (NSDictionary *)adrenoWorkDescriptor;
@end

// The hooks wrap the device's own encoder classes (AGX here, AdrenoComputeCommandEncoder in the guest) the first time
// one is handed out.
static NSString *CurrentCase = @"";
static NSMutableArray<NSDictionary *> *Dispatches;      // {case, sig}
static NSMutableDictionary<NSString *, NSNumber *> *Draws;
static NSMapTable *Origins;                              // texture -> "i0".."i5", "o" (weak keys)
static const void *const KernelKey = &KernelKey, *const TexturesKey = &TexturesKey;

NSString *IPFormatName(MTLPixelFormat f) {
    switch (f) {
        case MTLPixelFormatRGBA8Unorm_sRGB: return @"rgba8s";  case MTLPixelFormatBGRA8Unorm_sRGB: return @"bgra8s";
        case MTLPixelFormatRGBA8Unorm: return @"rgba8";        case MTLPixelFormatBGRA8Unorm: return @"bgra8";
        case MTLPixelFormatRG8Unorm: return @"rg8";            case MTLPixelFormatR8Unorm: return @"r8";
        case MTLPixelFormatA8Unorm: return @"a8";              case MTLPixelFormatRG16Float: return @"rg16f";
        case MTLPixelFormatR16Float: return @"r16f";           case MTLPixelFormatRGBA16Float: return @"rgba16f";
        case MTLPixelFormatRGBA16Unorm: return @"rgba16u";     case MTLPixelFormatRG16Unorm: return @"rg16u";
        case MTLPixelFormatR16Unorm: return @"r16u";           case MTLPixelFormatRGB10A2Unorm: return @"rgb10a2";
        case MTLPixelFormatBGR10A2Unorm: return @"bgr10a2";    case MTLPixelFormatRGBA32Float: return @"rgba32f";
        case MTLPixelFormatR32Float: return @"r32f";           case MTLPixelFormatRG32Float: return @"rg32f";
        default: return [NSString stringWithFormat:@"f%lu", (unsigned long)f];
    }
}
void IPSetOrigin(id<MTLTexture> t, NSString *origin) {
    static dispatch_once_t once; dispatch_once(&once, ^{ Origins = [NSMapTable weakToStrongObjectsMapTable]; });
    if (t) [Origins setObject:origin forKey:t];
}
static NSString *OriginOf(id<MTLTexture> t) {
    NSString *o = [Origins objectForKey:t];
    if (o) return o;
    id<MTLTexture> parent = [(id)t respondsToSelector:@selector(parentTexture)] ? t.parentTexture : nil;
    NSString *p = parent ? [Origins objectForKey:parent] : nil;
    return p ? [@"v" stringByAppendingString:[p substringFromIndex:1]] : @"x";
}
static void HookOnce(Class cls, SEL sel, id block) {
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
static void NoteDispatch(id encoder) {
    NSString *kernel = objc_getAssociatedObject(encoder, KernelKey) ?: @"?";
    NSDictionary *bound = objc_getAssociatedObject(encoder, TexturesKey);
    NSMutableArray *parts = [NSMutableArray array];
    // Textures as INDEX=FORMAT:ORIGIN in index order, then samplers as sINDEX.
    NSArray *keys = [bound.allKeys sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) {
        BOOL sa = [a hasPrefix:@"s"], sb = [b hasPrefix:@"s"];
        if (sa != sb) return sa ? NSOrderedDescending : NSOrderedAscending;
        NSInteger x = [sa ? [a substringFromIndex:1] : a integerValue], y = [sb ? [b substringFromIndex:1] : b integerValue];
        return x < y ? NSOrderedAscending : x > y ? NSOrderedDescending : NSOrderedSame; }];
    for (NSString *k in keys) [parts addObject:[k stringByAppendingString:bound[k]]];
    NSString *sig = [NSString stringWithFormat:@"%@[%@]", IPSquash(kernel, 40), [parts componentsJoinedByString:@","]];
    @synchronized (Dispatches) { [Dispatches addObject:@{@"case":CurrentCase, @"sig":sig}]; }
}
static void HookComputeClass(Class cc) {
    SEL d1 = @selector(dispatchThreadgroups:threadsPerThreadgroup:), d2 = @selector(dispatchThreads:threadsPerThreadgroup:);
    Method m1 = class_getInstanceMethod(cc, d1), m2 = class_getInstanceMethod(cc, d2);
    if (m1) { IMP o = method_getImplementation(m1);
        HookOnce(cc, d1, ^(id s, MTLSize g, MTLSize t) { NoteDispatch(s); ((void (*)(id, SEL, MTLSize, MTLSize))o)(s, d1, g, t); }); }
    if (m2) { IMP o = method_getImplementation(m2);
        HookOnce(cc, d2, ^(id s, MTLSize g, MTLSize t) { NoteDispatch(s); ((void (*)(id, SEL, MTLSize, MTLSize))o)(s, d2, g, t); }); }
    SEL sp = @selector(setComputePipelineState:);
    Method mp = class_getInstanceMethod(cc, sp);
    if (mp) { IMP o = method_getImplementation(mp);
        HookOnce(cc, sp, ^(id s, id pso) {
            NSString *n = objc_getAssociatedObject(pso, KernelKey);
            if (!n && [pso respondsToSelector:@selector(adrenoWorkDescriptor)]) n = [pso adrenoWorkDescriptor][@"entry"];
            if (!n && [pso respondsToSelector:@selector(label)]) n = [pso label];
            objc_setAssociatedObject(s, KernelKey, n ?: @"?", OBJC_ASSOCIATION_COPY);
            ((void (*)(id, SEL, id))o)(s, sp, pso); }); }
    SEL ss = @selector(setSamplerState:atIndex:);
    Method ms = class_getInstanceMethod(cc, ss);
    if (ms) { IMP o = method_getImplementation(ms);
        HookOnce(cc, ss, ^(id s, id sampler, NSUInteger i) {
            NSMutableDictionary *m = objc_getAssociatedObject(s, TexturesKey);
            if (!m) { m = [NSMutableDictionary dictionary]; objc_setAssociatedObject(s, TexturesKey, m, OBJC_ASSOCIATION_RETAIN); }
            NSString *k = [NSString stringWithFormat:@"s%lu", (unsigned long)i];
            if (sampler) m[k] = @""; else [m removeObjectForKey:k];
            ((void (*)(id, SEL, id, NSUInteger))o)(s, ss, sampler, i); }); }
    SEL st = @selector(setTexture:atIndex:);
    Method mt = class_getInstanceMethod(cc, st);
    if (mt) { IMP o = method_getImplementation(mt);
        HookOnce(cc, st, ^(id s, id<MTLTexture> t, NSUInteger i) {
            NSMutableDictionary *m = objc_getAssociatedObject(s, TexturesKey);
            if (!m) { m = [NSMutableDictionary dictionary]; objc_setAssociatedObject(s, TexturesKey, m, OBJC_ASSOCIATION_RETAIN); }
            NSString *k = [NSString stringWithFormat:@"%lu", (unsigned long)i];
            if (t) m[k] = [NSString stringWithFormat:@"=%@:%@", IPFormatName(t.pixelFormat), OriginOf(t)];
            else [m removeObjectForKey:k];
            ((void (*)(id, SEL, id, NSUInteger))o)(s, st, t, i); }); }
}
static void HookRenderClass(Class rc) {
    for (NSString *name in @[@"drawPrimitives:vertexStart:vertexCount:", @"drawPrimitives:vertexStart:vertexCount:instanceCount:"]) {
        SEL sel = NSSelectorFromString(name);
        Method m = class_getInstanceMethod(rc, sel);
        if (!m) continue;
        IMP o = method_getImplementation(m);
        if ([name hasSuffix:@"instanceCount:"])
            HookOnce(rc, sel, ^(id s, MTLPrimitiveType p, NSUInteger a, NSUInteger b, NSUInteger c) {
                @synchronized (Draws) { Draws[CurrentCase] = @(Draws[CurrentCase].integerValue + 1); }
                ((void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger, NSUInteger))o)(s, sel, p, a, b, c); });
        else
            HookOnce(rc, sel, ^(id s, MTLPrimitiveType p, NSUInteger a, NSUInteger b) {
                @synchronized (Draws) { Draws[CurrentCase] = @(Draws[CurrentCase].integerValue + 1); }
                ((void (*)(id, SEL, MTLPrimitiveType, NSUInteger, NSUInteger))o)(s, sel, p, a, b); });
    }
}
// Compute pipeline states carry their function's name, for devices whose pipeline objects do not report it.
static void HookPipelineNames(id<MTLDevice> device) {
    Class dc = object_getClass(device);
    SEL a = @selector(newComputePipelineStateWithFunction:error:);
    SEL b = @selector(newComputePipelineStateWithFunction:options:reflection:error:);
    SEL c = @selector(newComputePipelineStateWithDescriptor:options:reflection:error:);
    SEL d = @selector(newComputePipelineStateWithFunction:completionHandler:);
    Method ma = class_getInstanceMethod(dc, a), mb = class_getInstanceMethod(dc, b), mc = class_getInstanceMethod(dc, c),
           md = class_getInstanceMethod(dc, d);
    if (ma) { IMP o = method_getImplementation(ma);
        HookOnce(dc, a, ^id(id s, id<MTLFunction> fn, NSError **err) {
            id p = ((id (*)(id, SEL, id, NSError **))o)(s, a, fn, err);
            if (p && fn.name) objc_setAssociatedObject(p, KernelKey, fn.name, OBJC_ASSOCIATION_COPY); return p; }); }
    if (mb) { IMP o = method_getImplementation(mb);
        HookOnce(dc, b, ^id(id s, id<MTLFunction> fn, NSUInteger opt, id *refl, NSError **err) {
            id p = ((id (*)(id, SEL, id, NSUInteger, id *, NSError **))o)(s, b, fn, opt, refl, err);
            if (p && fn.name) objc_setAssociatedObject(p, KernelKey, fn.name, OBJC_ASSOCIATION_COPY); return p; }); }
    if (mc) { IMP o = method_getImplementation(mc);
        HookOnce(dc, c, ^id(id s, MTLComputePipelineDescriptor *desc, NSUInteger opt, id *refl, NSError **err) {
            id p = ((id (*)(id, SEL, id, NSUInteger, id *, NSError **))o)(s, c, desc, opt, refl, err);
            NSString *n = desc.computeFunction.name;
            if (p && n) objc_setAssociatedObject(p, KernelKey, n, OBJC_ASSOCIATION_COPY); return p; }); }
    if (md) { IMP o = method_getImplementation(md);
        HookOnce(dc, d, ^(id s, id<MTLFunction> fn, void (^h)(id, NSError *)) {
            NSString *n = fn.name;
            ((void (*)(id, SEL, id, id))o)(s, d, fn, ^(id p, NSError *err) {
                if (p && n) objc_setAssociatedObject(p, KernelKey, n, OBJC_ASSOCIATION_COPY); h(p, err); }); }); }
}
// Every encoder class the device's command buffers hand out is hooked when first seen.
void IPCensusInstall(id<MTLDevice> device) {
    Dispatches = [NSMutableArray array]; Draws = [NSMutableDictionary dictionary];
    HookPipelineNames(device);
    id<MTLCommandQueue> q = [device newCommandQueue];
    id<MTLCommandBuffer> cb = [q commandBuffer];
    Class bc = object_getClass(cb);
    [cb commit]; [cb waitUntilCompleted];
    SEL c0 = @selector(computeCommandEncoder), c1 = @selector(computeCommandEncoderWithDispatchType:);
    SEL c2 = @selector(computeCommandEncoderWithDescriptor:), r0 = @selector(renderCommandEncoderWithDescriptor:);
    Method m0 = class_getInstanceMethod(bc, c0), m1 = class_getInstanceMethod(bc, c1), m2 = class_getInstanceMethod(bc, c2),
           mr = class_getInstanceMethod(bc, r0);
    if (m0) { IMP o = method_getImplementation(m0);
        HookOnce(bc, c0, ^id(id s) { id e = ((id (*)(id, SEL))o)(s, c0); if (e) HookComputeClass(object_getClass(e)); return e; }); }
    if (m1) { IMP o = method_getImplementation(m1);
        HookOnce(bc, c1, ^id(id s, NSUInteger t) { id e = ((id (*)(id, SEL, NSUInteger))o)(s, c1, t); if (e) HookComputeClass(object_getClass(e)); return e; }); }
    if (m2) { IMP o = method_getImplementation(m2);
        HookOnce(bc, c2, ^id(id s, id d) { id e = ((id (*)(id, SEL, id))o)(s, c2, d); if (e) HookComputeClass(object_getClass(e)); return e; }); }
    if (mr) { IMP o = method_getImplementation(mr);
        HookOnce(bc, r0, ^id(id s, id d) { id e = ((id (*)(id, SEL, id))o)(s, r0, d); if (e) HookRenderClass(object_getClass(e)); return e; }); }
    Class adreno = NSClassFromString(@"AdrenoComputeCommandEncoder");
    if (adreno) HookComputeClass(adreno);
}
void IPBeginCase(NSString *name) { CurrentCase = name; }
// "K CASE n=DISPATCHES d=DRAWS SIG*COUNT;..." (at most 900 characters of signatures).
void IPEmitCensus(NSString *name) {
    NSMutableArray *order = [NSMutableArray array];
    NSMutableDictionary *count = [NSMutableDictionary dictionary];
    NSUInteger n = 0;
    @synchronized (Dispatches) {
        for (NSDictionary *d in Dispatches) {
            if (![d[@"case"] isEqual:name]) continue;
            n++;
            if (!count[d[@"sig"]]) [order addObject:d[@"sig"]];
            count[d[@"sig"]] = @([count[d[@"sig"]] integerValue] + 1);
        }
    }
    NSMutableString *sigs = [NSMutableString string];
    for (NSString *s in order) {
        NSString *part = [NSString stringWithFormat:@"%@%@*%@", sigs.length ? @";" : @"", s, count[s]];
        if (sigs.length + part.length > 900) { [sigs appendString:@";..."]; break; }
        [sigs appendString:part];
    }
    NSInteger draws;
    @synchronized (Draws) { draws = Draws[name].integerValue; }
    IPEmit([NSString stringWithFormat:@"K %@ n=%lu d=%ld %@", name, (unsigned long)n, (long)draws, sigs.length ? sigs : @"-"]);
}
