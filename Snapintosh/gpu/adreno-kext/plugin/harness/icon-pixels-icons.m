/* SPDX-License-Identifier: MIT */
// icon-pixels icons: a handful of real system icons at a fixed size, summarised as numbers (no image leaves the
// machine). Two sources:
//   gen  IconServices' ISGenerationRequest -generateImage in this process, as iconservicesagent runs it (CoreImage
//        compute for icns and type icons, RenderBox for icon stacks) on the system default Metal device: in the guest
//        that is the plug-in on the Adreno GPU, so this shows the GPU's result with no cache in between (the same call
//        settings-icons.m drives on this Mac)
//   ws   NSWorkspace's icon drawn into a bitmap: what an application gets, through iconservicesagent and its caches
//        (run it as the logged-in user, in that user's bootstrap context, after the caches were moved aside)
// Per icon: "I SRC-NAME WxH st=STATUS cls=CLASS cov=PERMILLE rgb=RRGGBB a=AA h=HASH ag=ALPHA-GRID lg=LUMA-GRID ms=T"
//   cov   pixels with alpha above 8/255, per mille; rgb the mean straight (unpremultiplied) colour of those pixels;
//   a     the mean alpha of all pixels; ag / lg  8x8 grids, one hex digit per cell: mean alpha, and mean luminance of
//         the icon composited over mid grey (so an empty cell reads 8 in lg and 0 in ag)
// followed by a K line (the kernels the gen source dispatched in this process; empty for ws).
#import <AppKit/AppKit.h>
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#import <CoreGraphics/CoreGraphics.h>
#import <dlfcn.h>
#import "icon-pixels.h"

@interface NSObject (IconPixelsIcons)
- (id)initWithURL:(NSURL *)url;
- (id)initWithType:(NSString *)type;
- (id)initWithSize:(CGSize)size scale:(double)scale;
- (void)setIcon:(id)icon;
- (void)setImageDescriptor:(id)descriptor;
- (id)generateImage;
- (CGImageRef)CGImage;
@end

// Icons inside System Settings panes: the Battery, Headphones and Home extensions' icns (RGBA8Unorm_sRGB sources,
// Lanczos downscales through RGBA16Float intermediates), device and display type icons (About, Displays, Bluetooth),
// the folder and document type icons (grey+alpha sources, multi-input composites of up to six textures), Safari (an
// alias icon composited from two inputs) and the General gear.
static NSArray<NSDictionary *> *IconList(void) {
    NSString *ext = @"/System/Library/ExtensionKit/Extensions";
    return @[@{@"name":@"battery", @"path":[ext stringByAppendingPathComponent:@"PowerPreferences.appex"]},
             @{@"name":@"headphones", @"path":[ext stringByAppendingPathComponent:@"HeadphoneSettingsExtension.appex"]},
             @{@"name":@"home", @"path":[ext stringByAppendingPathComponent:@"HomePrivacySettingsExtension.appex"]},
             @{@"name":@"display", @"type":@"public.display"},
             @{@"name":@"macbook", @"type":@"com.apple.macbookpro-16-space-gray"},
             @{@"name":@"airpods", @"type":@"com.apple.airpods-pro"},
             @{@"name":@"folder", @"type":@"public.folder"},
             @{@"name":@"document", @"type":@"public.plain-text"},
             @{@"name":@"safari", @"path":@"/Applications/Safari.app"},
             @{@"name":@"general", @"path":[ext stringByAppendingPathComponent:@"GeneralSettings.appex"]}];
}

static CGImageRef Generate(NSDictionary *spec, double size, double scale, NSString **cls) {
    Class iconClass = NSClassFromString(@"ISIcon"), descClass = NSClassFromString(@"ISImageDescriptor"),
          requestClass = NSClassFromString(@"ISGenerationRequest");
    if (!iconClass || !descClass || !requestClass) @throw [NSException exceptionWithName:@"IconServices" reason:@"classes absent" userInfo:nil];
    id icon = spec[@"path"] ? [[iconClass alloc] initWithURL:[NSURL fileURLWithPath:spec[@"path"]]]
                            : [[iconClass alloc] initWithType:spec[@"type"]];
    *cls = icon ? @(object_getClassName(icon)) : @"nil";
    id descriptor = [[descClass alloc] initWithSize:CGSizeMake(size, size) scale:scale];
    id request = [requestClass new];
    [request setIcon:icon]; [request setImageDescriptor:descriptor];
    id generated = [request generateImage];
    CGImageRef cg = [generated respondsToSelector:@selector(CGImage)] ? [generated CGImage] : NULL;
    return cg ? CGImageRetain(cg) : NULL;
}
static CGImageRef Workspace(NSDictionary *spec, size_t px, NSString **cls) {
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    NSImage *image = spec[@"path"] ? [ws iconForFile:spec[@"path"]]
                                   : [ws iconForContentType:[UTType typeWithIdentifier:spec[@"type"]] ?: UTTypeData];
    *cls = image.representations.count ? @(object_getClassName(image.representations.firstObject)) : @"none";
    if (!image) return NULL;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, px, px, 8, px * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return NULL;
    NSGraphicsContext *gc = [NSGraphicsContext graphicsContextWithCGContext:ctx flipped:NO];
    [NSGraphicsContext saveGraphicsState];
    [NSGraphicsContext setCurrentContext:gc];
    [image drawInRect:NSMakeRect(0, 0, px, px) fromRect:NSZeroRect operation:NSCompositingOperationCopy fraction:1];
    [NSGraphicsContext restoreGraphicsState];
    CGImageRef out = CGBitmapContextCreateImage(ctx);
    CGContextRelease(ctx);
    return out;
}
// The image drawn 1:1 (scaled when its size differs) into a px x px premultiplied sRGB RGBA8 bitmap, then summarised.
static NSString *Stats(CGImageRef image, size_t px) {
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef ctx = CGBitmapContextCreate(NULL, px, px, 8, px * 4, cs, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(cs);
    if (!ctx) return @"st=nocontext";
    CGContextSetBlendMode(ctx, kCGBlendModeCopy);
    CGContextDrawImage(ctx, CGRectMake(0, 0, px, px), image);
    const uint8_t *p = CGBitmapContextGetData(ctx);
    uint64_t covered = 0, sum[3] = {0}, alpha = 0;
    for (size_t i = 0; i < px * px; i++) {
        const uint8_t *q = p + 4 * i;
        alpha += q[3];
        if (q[3] <= 8) continue;
        covered++;
        for (int c = 0; c < 3; c++) sum[c] += MIN(255u, (q[c] * 255u + q[3] / 2) / q[3]);
    }
    uint8_t mean[3];
    for (int c = 0; c < 3; c++) mean[c] = covered ? (uint8_t)(sum[c] / covered) : 0;
    NSMutableString *ag = [NSMutableString string], *lg = [NSMutableString string];
    const size_t cell = px / 8;
    for (size_t cy = 0; cy < 8; cy++) for (size_t cx = 0; cx < 8; cx++) {
        double a = 0, l = 0;
        for (size_t y = cy * cell; y < (cy + 1) * cell; y++) for (size_t x = cx * cell; x < (cx + 1) * cell; x++) {
            const uint8_t *q = p + 4 * (y * px + x);
            double af = q[3] / 255.0;
            // premultiplied colour over mid grey (128), then Rec. 709 luma of the 8-bit values
            double r = q[0] + 128 * (1 - af), g = q[1] + 128 * (1 - af), b = q[2] + 128 * (1 - af);
            a += af; l += (0.2126 * r + 0.7152 * g + 0.0722 * b) / 255.0;
        }
        const double n = (double)(cell * cell);
        [ag appendFormat:@"%x", (unsigned)MIN(15.0, floor(a / n * 15 + 0.5))];
        [lg appendFormat:@"%x", (unsigned)MIN(15.0, floor(l / n * 15 + 0.5))];
    }
    NSString *s = [NSString stringWithFormat:@"cov=%llu rgb=%02x%02x%02x a=%02x h=%016llx ag=%@ lg=%@",
                   covered * 1000 / (px * px), mean[0], mean[1], mean[2], (unsigned)(alpha / (px * px)), IPHash(p, px * px * 4), ag, lg];
    CGContextRelease(ctx);
    return s;
}

int IPRunIcons(id<MTLDevice> device, NSRegularExpression *filter, NSString *source, double size, double scale, int *count) {
    (void)device;   // gen renders on the system default device, which is `device` unless --plugin/--bundle replaced it
    if (!dlopen("/System/Library/PrivateFrameworks/IconServices.framework/IconServices", RTLD_NOW) ||
        !dlopen("/System/Library/PrivateFrameworks/IconFoundation.framework/IconFoundation", RTLD_NOW)) {
        IPEmit(@"E icons IconServices did not load");
        return 1;
    }
    const size_t px = (size_t)(size * scale);
    int errors = 0; *count = 0;
    NSArray *sources = [source isEqual:@"both"] ? @[@"gen", @"ws"] : @[source];
    for (NSString *src in sources) for (NSDictionary *spec in IconList()) @autoreleasepool {
        NSString *name = [NSString stringWithFormat:@"%@-%@", src, spec[@"name"]];
        if (filter && ![filter firstMatchInString:name options:0 range:NSMakeRange(0, name.length)]) continue;
        (*count)++;
        IPBeginCase(name);
        NSString *cls = @"?", *fields = @"", *status = @"ok";
        NSDate *t0 = [NSDate date];
        CGImageRef image = NULL;
        @try {
            if (spec[@"path"] && ![[NSFileManager defaultManager] fileExistsAtPath:spec[@"path"]]) status = @"absent";
            else image = [src isEqual:@"gen"] ? Generate(spec, size, scale, &cls) : Workspace(spec, px, &cls);
            if (image) fields = Stats(image, px);
            else if ([status isEqual:@"ok"]) status = @"noimage";
        } @catch (NSException *x) {
            status = @"exception";
            IPEmit([NSString stringWithFormat:@"E %@ %@: %@", name, x.name, x.reason]);
        }
        if (image) CGImageRelease(image);
        if (![status isEqual:@"ok"]) errors++;
        IPEmit([NSString stringWithFormat:@"I %@ %zux%zu st=%@ cls=%@ %@ ms=%ld", name, px, px, status, cls, fields,
                (long)(-t0.timeIntervalSinceNow * 1000)]);
        IPEmitCensus(name);
    }
    return errors;
}
