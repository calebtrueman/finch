/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-coreimage-test: CoreImage's colors, vectors, images, contexts and filters, one
 * result per line so runs against Apple's CoreImage and Finch's can be diffed. Each
 * filter is applied to a small test image and its pixels printed as 8-bit sRGB
 * (premultiplied, as CIContext writes them), rounded to steps of 8 (Apple's renders in
 * half floats on the GPU, so an 8-bit value can differ by one).
 */
#import <CoreImage/CoreImage.h>
#import <CoreImage/CIFilterBuiltins.h>
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <objc/message.h>

static CIContext *ctx;

static NSString *
rect_string(CGRect r)
{
    if (CGRectIsInfinite(r))
        return @"infinite";
    if (CGRectIsNull(r))
        return @"null";
    return [NSString stringWithFormat:@"[%g %g %g %g]", r.origin.x, r.origin.y, r.size.width, r.size.height];
}

/* The pixels of r, top row first. coarse: rounded to steps of 8. */
static void
pixels(const char *label, CIImage *image, CGRect r, BOOL coarse)
{
    if (!image) {
        printf("%s: nil\n", label);
        return;
    }
    size_t w = (size_t)r.size.width, h = (size_t)r.size.height;
    uint8_t *b = calloc(w * h, 4);
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    [ctx render:image toBitmap:b rowBytes:(ptrdiff_t)(w * 4) bounds:r format:kCIFormatRGBA8 colorSpace:srgb];
    CGColorSpaceRelease(srgb);
    printf("%s: extent %s |", label, rect_string(image.extent).UTF8String);
    for (size_t i = 0; i < w * h * 4; i++) {
        int v = b[i];
        if (coarse)
            v = (v + 4) / 8 * 8;
        printf("%s%d", i % 4 ? "," : " ", v);
    }
    printf("\n");
    free(b);
}

/* A 4x2 test image: red, green, blue, white (opaque); half-transparent orange,
   grey, clear and dark teal. */
static CIImage *
test_image(void)
{
    static const uint8_t px[8][4] = {
        {255, 0, 0, 255}, {0, 255, 0, 255}, {0, 0, 255, 255}, {255, 255, 255, 255},
        {128, 64, 0, 128}, {128, 128, 128, 255}, {0, 0, 0, 0}, {0, 51, 51, 102},
    };
    NSData *d = [NSData dataWithBytes:px length:sizeof px];
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CIImage *im = [CIImage imageWithBitmapData:d bytesPerRow:16 size:CGSizeMake(4, 2) format:kCIFormatRGBA8 colorSpace:srgb];
    CGColorSpaceRelease(srgb);
    return im;
}

static CIImage *
background(void)
{
    return [[CIImage imageWithColor:[CIColor colorWithRed:0.25 green:0.5 blue:0.75 alpha:0.75]]
        imageByCroppingToRect:CGRectMake(0, 0, 4, 2)];
}

static void
filter(NSString *name, NSDictionary *params, BOOL coarse, CGRect r)
{
    coarse = YES; /* Apple's renders in half floats on the GPU: values can differ by one */
    CIFilter *f = [CIFilter filterWithName:name];
    if (!f) {
        printf("%s: no filter\n", name.UTF8String);
        return;
    }
    if ([f.inputKeys containsObject:kCIInputImageKey])
        [f setValue:test_image() forKey:kCIInputImageKey];
    if ([f.inputKeys containsObject:kCIInputBackgroundImageKey])
        [f setValue:background() forKey:kCIInputBackgroundImageKey];
    [f setValuesForKeysWithDictionary:params ?: @{}];
    pixels(name.UTF8String, f.outputImage, r, coarse);
}

static void
builtin_float(NSString *factory, NSString *property, NSString *inputKey, float value)
{
    CIFilter *f = ((id (*)(id, SEL))objc_msgSend)([CIFilter class], NSSelectorFromString(factory));
    SEL setter = NSSelectorFromString([NSString stringWithFormat:@"set%@:",
                                      [[property substringToIndex:1].uppercaseString stringByAppendingString:
                                          [property substringFromIndex:1]]]);
    SEL getter = NSSelectorFromString(property);
    ((void (*)(id, SEL, float))objc_msgSend)(f, setter, value);
    float typed = ((float (*)(id, SEL))objc_msgSend)(f, getter);
    printf("typed %s %s: %.3f %.3f\n", f.name.UTF8String, property.UTF8String, typed,
           [[f valueForKey:inputKey] floatValue]);
}

static void
builtin_point(NSString *factory, NSString *property, NSString *inputKey, CGPoint value)
{
    CIFilter *f = ((id (*)(id, SEL))objc_msgSend)([CIFilter class], NSSelectorFromString(factory));
    SEL setter = NSSelectorFromString([NSString stringWithFormat:@"set%@:",
                                      [[property substringToIndex:1].uppercaseString stringByAppendingString:
                                          [property substringFromIndex:1]]]);
    SEL getter = NSSelectorFromString(property);
    ((void (*)(id, SEL, CGPoint))objc_msgSend)(f, setter, value);
    CGPoint typed = ((CGPoint (*)(id, SEL))objc_msgSend)(f, getter);
    CIVector *viaKey = [f valueForKey:inputKey];
    printf("typed %s %s: %.3f %.3f | %.3f %.3f\n", f.name.UTF8String, property.UTF8String,
           typed.x, typed.y, [viaKey valueAtIndex:0], [viaKey valueAtIndex:1]);
}

static void
builtin_rect(NSString *factory, NSString *property, NSString *inputKey, CGRect value)
{
    CIFilter *f = ((id (*)(id, SEL))objc_msgSend)([CIFilter class], NSSelectorFromString(factory));
    id<CIAreaAverage> typedFilter = (id<CIAreaAverage>)f;
    typedFilter.extent = value;
    CGRect typed = typedFilter.extent;
    CGRect viaKey = [[f valueForKey:inputKey] CGRectValue];
    printf("typed %s %s: %.3f %.3f %.3f %.3f | %.3f %.3f %.3f %.3f\n", f.name.UTF8String,
           property.UTF8String, typed.origin.x, typed.origin.y, typed.size.width, typed.size.height,
           viaKey.origin.x, viaKey.origin.y, viaKey.size.width, viaKey.size.height);
}

static void
builtin_transform(NSString *factory, NSString *property, NSString *inputKey, CGAffineTransform value)
{
    CIFilter *f = ((id (*)(id, SEL))objc_msgSend)([CIFilter class], NSSelectorFromString(factory));
    SEL setter = NSSelectorFromString([NSString stringWithFormat:@"set%@:",
                                      [[property substringToIndex:1].uppercaseString stringByAppendingString:
                                          [property substringFromIndex:1]]]);
    SEL getter = NSSelectorFromString(property);
    ((void (*)(id, SEL, CGAffineTransform))objc_msgSend)(f, setter, value);
    CGAffineTransform typed = ((CGAffineTransform (*)(id, SEL))objc_msgSend)(f, getter);
    id raw = [f valueForKey:inputKey];
    CGAffineTransform viaKey = CGAffineTransformIdentity;
    SEL transformStruct = NSSelectorFromString(@"transformStruct");
    if ([raw respondsToSelector:transformStruct]) {
        typedef struct { CGFloat m11, m12, m21, m22, tX, tY; } CIFilterAffineStruct;
        CIFilterAffineStruct s = ((CIFilterAffineStruct (*)(id, SEL))objc_msgSend)(raw, transformStruct);
        viaKey = CGAffineTransformMake(s.m11, s.m12, s.m21, s.m22, s.tX, s.tY);
    } else
        [raw getValue:&viaKey];
    printf("typed %s %s: %.3f %.3f %.3f %.3f %.3f %.3f | %.3f %.3f %.3f %.3f %.3f %.3f\n",
           f.name.UTF8String, property.UTF8String, typed.a, typed.b, typed.c, typed.d, typed.tx, typed.ty,
           viaKey.a, viaKey.b, viaKey.c, viaKey.d, viaKey.tx, viaKey.ty);
}

static void
builtin_object(NSString *factory, NSString *property, NSString *inputKey, id value)
{
    CIFilter *f = ((id (*)(id, SEL))objc_msgSend)([CIFilter class], NSSelectorFromString(factory));
    SEL setter = NSSelectorFromString([NSString stringWithFormat:@"set%@:",
                                      [[property substringToIndex:1].uppercaseString stringByAppendingString:
                                          [property substringFromIndex:1]]]);
    SEL getter = NSSelectorFromString(property);
    ((void (*)(id, SEL, id))objc_msgSend)(f, setter, value);
    id typed = ((id (*)(id, SEL))objc_msgSend)(f, getter);
    printf("typed %s %s: same %d\n", f.name.UTF8String, property.UTF8String,
           typed == [f valueForKey:inputKey]);
}

static void
builtin_colorspace(void)
{
    CIFilter *f = ((id (*)(id, SEL))objc_msgSend)([CIFilter class], NSSelectorFromString(@"colorCubeWithColorSpaceFilter"));
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceLinearSRGB);
    ((void (*)(id, SEL, CGColorSpaceRef))objc_msgSend)(f, @selector(setColorSpace:), space);
    CGColorSpaceRef typed = ((CGColorSpaceRef (*)(id, SEL))objc_msgSend)(f, @selector(colorSpace));
    BOOL sameValue = (__bridge id)typed == [f valueForKey:@"inputColorSpace"];
    printf("typed %s colorSpace: same %d %d\n", f.name.UTF8String, typed == space, sameValue);
    CGColorSpaceRelease(space);
}

static void
describe_filter(NSString *name)
{
    CIFilter *f = [CIFilter filterWithName:name];
    NSDictionary *a = f.attributes;
    printf("%s: class %s inputs %s outputs %s\n", name.UTF8String, NSStringFromClass([f class]).UTF8String,
           [[f.inputKeys componentsJoinedByString:@","] UTF8String], [[f.outputKeys componentsJoinedByString:@","] UTF8String]);
    printf("  %s | %s\n", [a[kCIAttributeFilterDisplayName] UTF8String],
           [[a[kCIAttributeFilterCategories] componentsJoinedByString:@","] UTF8String]);
    for (NSString *k in f.inputKeys) {
        NSDictionary *d = a[k];
        NSMutableString *s = [NSMutableString stringWithFormat:@"  %@: %@ %@", k, d[kCIAttributeClass], d[kCIAttributeType] ?: @"-"];
        for (NSString *kk in @[ kCIAttributeDefault, kCIAttributeMin, kCIAttributeMax, kCIAttributeSliderMin,
                                kCIAttributeSliderMax, kCIAttributeIdentity ]) {
            id v = d[kk];
            if ([v isKindOfClass:[NSNumber class]])
                [s appendFormat:@" %@=%g", [kk substringFromIndex:11], [v doubleValue]];
            else if ([v isKindOfClass:[CIVector class]] || [v isKindOfClass:[CIColor class]])
                [s appendFormat:@" %@=%@", [kk substringFromIndex:11], [v stringRepresentation]];
        }
        printf("%s\n", s.UTF8String);
    }
}

/* --- pixel buffers and surfaces --- */

static CVPixelBufferRef
flat_buffer(OSType format, BOOL tagged, const uint8_t bytes[4])
{
    CVPixelBufferRef buffer = NULL;
    CVPixelBufferCreate(NULL, 8, 4, format, (__bridge CFDictionaryRef)@{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}}, &buffer);
    if (tagged) {
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    }
    CVPixelBufferLockBaseAddress(buffer, 0);
    size_t planes = CVPixelBufferGetPlaneCount(buffer);
    for (size_t p = 0; p < MAX(planes, (size_t)1); p++) {
        uint8_t *base = planes ? CVPixelBufferGetBaseAddressOfPlane(buffer, p) : CVPixelBufferGetBaseAddress(buffer);
        size_t row = planes ? CVPixelBufferGetBytesPerRowOfPlane(buffer, p) : CVPixelBufferGetBytesPerRow(buffer);
        size_t rows = planes ? CVPixelBufferGetHeightOfPlane(buffer, p) : 4, width = planes ? 8 : format == kCVPixelFormatType_422YpCbCr8 ? 16 : 32;
        for (size_t y = 0; y < rows; y++)
            for (size_t x = 0; x < width; x++)
                base[y * row + x] = planes ? (p ? bytes[1 + (x & 1)] : bytes[0]) : bytes[x & 3];
    }
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    return buffer;
}

static void
show_buffer(const char *what, CVPixelBufferRef buffer)
{
    CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    printf("%s:", what);
    size_t planes = CVPixelBufferGetPlaneCount(buffer);
    for (size_t p = 0; p < MAX(planes, (size_t)1); p++) {
        const uint8_t *base = planes ? CVPixelBufferGetBaseAddressOfPlane(buffer, p) : CVPixelBufferGetBaseAddress(buffer);
        size_t row = planes ? CVPixelBufferGetBytesPerRowOfPlane(buffer, p) : CVPixelBufferGetBytesPerRow(buffer);
        size_t last = planes ? CVPixelBufferGetHeightOfPlane(buffer, p) - 1 : 3, step = planes ? 1 : 4;
        size_t at[2] = {0, last * row + (planes ? 6 : 7) * step};
        for (int i = 0; i < 2; i++)
            printf(" %d,%d,%d,%d", base[at[i]], base[at[i] + 1], planes ? 0 : base[at[i] + 2], planes ? 0 : base[at[i] + 3]);
    }
    printf("\n");
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
}

static void
buffers(void)
{
    CIContext *context = [CIContext contextWithOptions:nil];
    const uint8_t color[4] = {60, 170, 90, 255}, luma[4] = {120, 110, 140, 0}, packed[4] = {110, 120, 140, 120}, none[4] = {0};
    const struct {
        const char *name;
        OSType format;
        const uint8_t *bytes;
    } kinds[] = {{"BGRA", kCVPixelFormatType_32BGRA, color}, {"420v", kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange, luma},
                 {"420f", kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, luma}, {"2vuy", kCVPixelFormatType_422YpCbCr8, packed}};
    for (size_t i = 0; i < 4; i++)
        for (int tagged = 0; tagged < 2; tagged++) {
            CVPixelBufferRef buffer = flat_buffer(kinds[i].format, tagged, kinds[i].bytes), out = flat_buffer(kCVPixelFormatType_32BGRA, NO, none);
            CIImage *image = [CIImage imageWithCVPixelBuffer:buffer];
            CFStringRef space = image.colorSpace ? CGColorSpaceCopyName(image.colorSpace) : NULL;
            printf("%s%s %gx%g its buffer %d opaque %d %s\n", kinds[i].name, tagged ? " 709" : "", image.extent.size.width,
                   image.extent.size.height, image.pixelBuffer == buffer, image.opaque, ((__bridge NSString *)space).UTF8String);
            if (space)
                CFRelease(space);
            [context render:image toCVPixelBuffer:out];
            show_buffer(" as BGRA", out);
            CVPixelBufferRef back = flat_buffer(kinds[i].format, tagged, none);
            [context render:image toCVPixelBuffer:back];
            if (i < 3)
                show_buffer(" and back", back);
            CVPixelBufferRelease(back);
            CVPixelBufferRelease(out);
            CVPixelBufferRelease(buffer);
        }
    CVPixelBufferRef buffer = flat_buffer(kCVPixelFormatType_32BGRA, NO, color), out = flat_buffer(kCVPixelFormatType_32BGRA, NO, luma);
    CIImage *image = [CIImage imageWithIOSurface:CVPixelBufferGetIOSurface(buffer)];
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    [context render:image toCVPixelBuffer:out bounds:CGRectMake(4, 0, 4, 2) colorSpace:srgb];
    show_buffer("a corner", out);
    [context render:[image imageByCroppingToRect:CGRectMake(0, 0, 4, 4)] toIOSurface:CVPixelBufferGetIOSurface(out) bounds:CGRectMake(0, 0, 8, 4) colorSpace:srgb];
    show_buffer("half, into a surface", out);
    NSError *error = nil;
    CIRenderDestination *destination = [[CIRenderDestination alloc] initWithPixelBuffer:out];
    CIRenderTask *task = [context startTaskToRender:[CIImage imageWithColor:[CIColor colorWithRed:0 green:1 blue:0]] toDestination:destination error:&error];
    printf("a task %d done %d size %lux%lu\n", task != nil, [task waitUntilCompletedAndReturnError:&error] != nil, (unsigned long)destination.width,
           (unsigned long)destination.height);
    show_buffer("a destination", out);
    CGColorSpaceRelease(srgb);
    CVPixelBufferRelease(buffer);
    CVPixelBufferRelease(out);
}

/* Observers of a filter's inputs, and what a subclass says of its own. */
@interface Watcher : NSObject
@end
@implementation Watcher
- (void)observeValueForKeyPath:(NSString *)path ofObject:(id)object change:(NSDictionary *)change context:(void *)context
{
    if ([path isEqualToString:@"outputImage"]) /* how often differs with what else changes */
        return;
    printf("  %s %s -> %s\n", path.UTF8String, [change[NSKeyValueChangeOldKey] description].UTF8String,
           [change[NSKeyValueChangeNewKey] description].UTF8String);
}
@end

@interface OwnFilter : CIFilter {
    CIImage *inputImage;
    NSNumber *inputSpeedRGB;
}
@property float inputLevel;
@property(strong) CIVector *inputPlace;
@end
@implementation OwnFilter
+ (NSDictionary *)customAttributes
{
    return @{
        kCIAttributeFilterDisplayName : @"Own",
        @"inputLevel" : @{kCIAttributeDefault : @3, kCIAttributeMin : @1},
        @"inputPlace" : @{kCIAttributeDisplayName : @"Where"},
    };
}
- (CIImage *)outputImage { return nil; }
@end

static void
observed(void)
{
    Watcher *watcher = [Watcher new];
    CIFilter<CIColorControls> *f = [CIFilter colorControlsFilter];
    for (NSString *key in @[ @"inputSaturation", @"inputContrast", @"contrast", @"outputImage" ])
        [f addObserver:watcher forKeyPath:key options:NSKeyValueObservingOptionOld | NSKeyValueObservingOptionNew context:NULL];
    [f setValue:@1.5 forKey:@"inputSaturation"];
    [f setValue:@1.5 forKey:@"inputSaturation"];
    [f setValue:@3 forKey:@"inputContrast"];
    f.contrast = 2;
    [f setValue:nil forKey:@"inputSaturation"];
    for (NSString *key in @[ @"inputSaturation", @"inputContrast", @"contrast", @"outputImage" ])
        [f removeObserver:watcher forKeyPath:key];

    NSDictionary *about = [[OwnFilter new] attributes];
    for (NSString *key in [about.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        id value = about[key];
        if (![value isKindOfClass:[NSDictionary class]]) {
            printf("  %s %s\n", key.UTF8String, [value isKindOfClass:[NSArray class]] ? "a list" : [value description].UTF8String);
            continue;
        }
        printf("  %s:", key.UTF8String);
        for (NSString *k in [[value allKeys] sortedArrayUsingSelector:@selector(compare:)])
            printf(" %s=%s", k.UTF8String, [value[k] description].UTF8String);
        printf("\n");
    }
}

int
main(void)
{
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge void *)[CIImage class], &info);
        printf("CoreImage: %s\n", info.dli_fname);
        ctx = [CIContext contextWithOptions:nil];

        printf("== colors and vectors\n");
        CIColor *c = [CIColor colorWithRed:0.2 green:0.4 blue:0.6 alpha:0.8];
        printf("%s | %zu | %g %g %g %g\n", c.stringRepresentation.UTF8String, c.numberOfComponents, c.red, c.green, c.blue, c.alpha);
        CIColor *parsed = [CIColor colorWithString:@"0.1 0.2 0.3"];
        printf("parsed %s equal %d\n", parsed.stringRepresentation.UTF8String,
               [parsed isEqual:[CIColor colorWithRed:0.1 green:0.2 blue:0.3]]);
        printf("red %s clear %s\n", [CIColor redColor].stringRepresentation.UTF8String, [CIColor clearColor].stringRepresentation.UTF8String);
        CGColorRef gray = CGColorCreateGenericGray(0.5, 1);
        printf("from gray %s\n", [CIColor colorWithCGColor:gray].stringRepresentation.UTF8String);
        CGColorRelease(gray);
        CIVector *v = [CIVector vectorWithX:1 Y:2.5 Z:3];
        printf("%s | %zu | %s | %s\n", v.stringRepresentation.UTF8String, v.count,
               [CIVector vectorWithCGRect:CGRectMake(1, 2, 3, 4)].stringRepresentation.UTF8String,
               [CIVector vectorWithString:@"[5 6]"].stringRepresentation.UTF8String);
        CGAffineTransform t = [[CIVector vectorWithCGAffineTransform:CGAffineTransformMakeScale(2, 3)] CGAffineTransformValue];
        printf("transform %g %g %g %g %g %g\n", t.a, t.b, t.c, t.d, t.tx, t.ty);
        NSData *archived = [NSKeyedArchiver archivedDataWithRootObject:c requiringSecureCoding:YES error:nil];
        CIColor *back = [NSKeyedUnarchiver unarchivedObjectOfClass:[CIColor class] fromData:archived error:nil];
        printf("archived %s\n", back.stringRepresentation.UTF8String);

        printf("== images\n");
        CIImage *color = [CIImage imageWithColor:c];
        printf("color extent %s\n", rect_string(color.extent).UTF8String);
        CIImage *crop = [color imageByCroppingToRect:CGRectMake(0, 0, 2, 2)];
        printf("crop extent %s empty %s\n", rect_string(crop.extent).UTF8String, rect_string([CIImage emptyImage].extent).UTF8String);
        pixels("color", crop, CGRectMake(0, 0, 2, 1), NO);
        CIImage *im = test_image();
        printf("test extent %s opaque %d\n", rect_string(im.extent).UTF8String, im.opaque);
        pixels("test", im, CGRectMake(0, 0, 4, 2), NO);
        pixels("around", im, CGRectMake(-1, -1, 6, 4), NO);
        pixels("translated", [im imageByApplyingTransform:CGAffineTransformMakeTranslation(1, 0)], CGRectMake(0, 0, 5, 2), NO);
        pixels("flipped", [im imageByApplyingOrientation:2], CGRectMake(0, 0, 4, 2), NO);
        pixels("rotated", [im imageByApplyingOrientation:6], CGRectMake(0, 0, 2, 4), NO);
        printf("orientation 6 extent %s\n", rect_string([im imageByApplyingOrientation:6].extent).UTF8String);
        pixels("scaled", [im imageByApplyingTransform:CGAffineTransformMakeScale(2, 2)], CGRectMake(0, 0, 8, 4), YES);
        pixels("clamped", [im imageByClampingToExtent], CGRectMake(-1, 0, 6, 1), NO);
        printf("clamped extent %s\n", rect_string([im imageByClampingToExtent].extent).UTF8String);
        pixels("over", [im imageByCompositingOverImage:background()], CGRectMake(0, 0, 4, 2), NO);
        pixels("unpremultiplied", [[im imageByUnpremultiplyingAlpha] imageByPremultiplyingAlpha], CGRectMake(0, 0, 4, 2), NO);
        pixels("alpha one", [im imageBySettingAlphaOneInExtent:im.extent], CGRectMake(0, 0, 4, 2), NO);

        printf("== context\n");
        printf("offline GPUs %u\n", [CIContext offlineGPUCount]);
        CGImageRef cg = [ctx createCGImage:im fromRect:im.extent];
        printf("cgimage %zux%zu bpc %zu bpp %zu alpha %d\n", CGImageGetWidth(cg), CGImageGetHeight(cg),
               CGImageGetBitsPerComponent(cg), CGImageGetBitsPerPixel(cg), (int)CGImageGetAlphaInfo(cg));
        CIImage *again = [CIImage imageWithCGImage:cg];
        CGImageRelease(cg);
        pixels("round trip", again, CGRectMake(0, 0, 4, 2), NO);
        float fl[4] = {0};
        [ctx render:crop toBitmap:fl rowBytes:16 bounds:CGRectMake(0, 0, 1, 1) format:kCIFormatRGBAf colorSpace:nil];
        printf("float, unmatched %.3f %.3f %.3f %.3f\n", fl[0], fl[1], fl[2], fl[3]);
        CGColorSpaceRef linear = CGColorSpaceCreateWithName(kCGColorSpaceLinearSRGB);
        [ctx render:crop toBitmap:fl rowBytes:16 bounds:CGRectMake(0, 0, 1, 1) format:kCIFormatRGBAf colorSpace:linear];
        printf("float, linear %.3f %.3f %.3f %.3f\n", fl[0], fl[1], fl[2], fl[3]);
        CGColorSpaceRelease(linear);
        uint8_t bgra[4];
        CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        [ctx render:crop toBitmap:bgra rowBytes:4 bounds:CGRectMake(0, 0, 1, 1) format:kCIFormatBGRA8 colorSpace:srgb];
        printf("BGRA8 %d %d %d %d\n", bgra[0], bgra[1], bgra[2], bgra[3]);
        uint8_t a8;
        [ctx render:crop toBitmap:&a8 rowBytes:1 bounds:CGRectMake(0, 0, 1, 1) format:kCIFormatA8 colorSpace:srgb];
        printf("A8 %d\n", a8);
        NSData *png = [ctx PNGRepresentationOfImage:im format:kCIFormatRGBA8 colorSpace:srgb options:@{}];
        CIImage *fromPNG = [CIImage imageWithData:png];
        pixels("png", fromPNG, CGRectMake(0, 0, 4, 2), NO);
        CGColorSpaceRelease(srgb);

        printf("== filters\n");
        NSArray *names = @[
            @"CIColorControls", @"CIExposureAdjust", @"CIGammaAdjust", @"CIColorMatrix", @"CIColorInvert",
            @"CIColorMonochrome", @"CISepiaTone", @"CIColorClamp", @"CIMaximumComponent", @"CIMinimumComponent",
            @"CIFalseColor", @"CIHueAdjust", @"CIWhitePointAdjust", @"CILinearToSRGBToneCurve", @"CISRGBToneCurveToLinear",
            @"CIColorPolynomial", @"CIColorCrossPolynomial", @"CIColorThreshold", @"CIMaskToAlpha",
            @"CISourceOverCompositing", @"CISourceInCompositing", @"CISourceOutCompositing", @"CISourceAtopCompositing",
            @"CIMultiplyCompositing", @"CIAdditionCompositing", @"CIMinimumCompositing", @"CIMaximumCompositing",
            @"CIScreenBlendMode", @"CIOverlayBlendMode", @"CIDarkenBlendMode", @"CILightenBlendMode",
            @"CIColorDodgeBlendMode", @"CIColorBurnBlendMode", @"CISoftLightBlendMode", @"CIHardLightBlendMode",
            @"CIDifferenceBlendMode", @"CIExclusionBlendMode", @"CIMultiplyBlendMode", @"CISubtractBlendMode",
            @"CIDivideBlendMode", @"CIHueBlendMode", @"CISaturationBlendMode", @"CIColorBlendMode",
            @"CILuminosityBlendMode", @"CILinearBurnBlendMode", @"CILinearDodgeBlendMode", @"CIBlendWithMask",
            @"CIBlendWithAlphaMask", @"CIGaussianBlur", @"CIBoxBlur", @"CIDiscBlur", @"CIMotionBlur", @"CIUnsharpMask",
            @"CIMorphologyMaximum", @"CIMorphologyMinimum", @"CIAffineTransform", @"CICrop", @"CILanczosScaleTransform",
            @"CIStraightenFilter", @"CIAffineClamp", @"CIConstantColorGenerator", @"CICheckerboardGenerator",
            @"CIStripesGenerator", @"CILinearGradient", @"CISmoothLinearGradient", @"CIRadialGradient", @"CIPixellate",
            @"CIAreaAverage", @"CIAreaMaximum", @"CIAreaMinimum"
        ];
        NSArray *builtIn = [CIFilter filterNamesInCategory:kCICategoryBuiltIn];
        for (NSString *n in names)
            if (![builtIn containsObject:n])
                printf("not built in: %s\n", n.UTF8String);
        for (NSString *n in names)
            describe_filter(n);

        CGRect r = CGRectMake(0, 0, 4, 2);
        filter(@"CIColorControls", @{@"inputSaturation" : @0}, NO, r);
        filter(@"CIColorControls", @{@"inputBrightness" : @0.2, @"inputContrast" : @1.5}, NO, r);
        filter(@"CIExposureAdjust", @{@"inputEV" : @1}, NO, r);
        filter(@"CIGammaAdjust", @{@"inputPower" : @2}, NO, r);
        filter(@"CIColorMatrix", @{@"inputRVector" : [CIVector vectorWithX:0 Y:1 Z:0 W:0],
                                   @"inputBiasVector" : [CIVector vectorWithX:0.1 Y:0 Z:0 W:0]}, NO, r);
        filter(@"CIColorInvert", nil, NO, r);
        filter(@"CIColorMonochrome", nil, NO, r);
        filter(@"CISepiaTone", nil, NO, r);
        filter(@"CIColorClamp", @{@"inputMaxComponents" : [CIVector vectorWithX:0.5 Y:0.5 Z:0.5 W:1]}, NO, r);
        filter(@"CIMaximumComponent", nil, NO, r);
        filter(@"CIMinimumComponent", nil, NO, r);
        filter(@"CIFalseColor", nil, NO, r);
        filter(@"CIHueAdjust", @{@"inputAngle" : @1}, NO, r);
        filter(@"CIWhitePointAdjust", @{@"inputColor" : [CIColor colorWithRed:1 green:0.5 blue:0.25]}, NO, r);
        filter(@"CILinearToSRGBToneCurve", nil, NO, r);
        filter(@"CISRGBToneCurveToLinear", nil, NO, r);
        filter(@"CIColorPolynomial", @{@"inputRedCoefficients" : [CIVector vectorWithX:0.1 Y:0.5 Z:0.2 W:0]}, NO, r);
        filter(@"CIColorThreshold", nil, NO, r);
        filter(@"CIMaskToAlpha", nil, NO, r);
        for (NSString *n in [names subarrayWithRange:NSMakeRange(19, 29)])
            filter(n, nil, NO, r);
        filter(@"CIGaussianBlur", @{@"inputRadius" : @1}, YES, CGRectMake(-1, -1, 6, 4));
        filter(@"CIBoxBlur", @{@"inputRadius" : @1}, YES, CGRectMake(-1, -1, 6, 4));
        filter(@"CIBoxBlur", @{@"inputRadius" : @3}, YES, CGRectMake(-1, -1, 6, 4));
        filter(@"CIUnsharpMask", nil, YES, r);
        filter(@"CIMorphologyMaximum", @{@"inputRadius" : @1}, YES, CGRectMake(-1, -1, 6, 4));
        filter(@"CIAffineTransform", @{@"inputTransform" : [NSValue valueWithBytes:&(CGAffineTransform){1, 0, 0, 1, 2, 1}
                                                                           objCType:@encode(CGAffineTransform)]},
               NO, CGRectMake(0, 0, 6, 3));
        filter(@"CICrop", @{@"inputRectangle" : [CIVector vectorWithCGRect:CGRectMake(1, 0, 2, 1)]}, NO, r);
        filter(@"CILanczosScaleTransform", @{@"inputScale" : @0.5}, YES, CGRectMake(0, 0, 2, 1));
        filter(@"CIConstantColorGenerator", @{@"inputColor" : c}, NO, CGRectMake(0, 0, 1, 1));
        filter(@"CICheckerboardGenerator", @{@"inputWidth" : @2, @"inputCenter" : [CIVector vectorWithX:0 Y:0]}, NO,
               CGRectMake(0, 0, 4, 4));
        filter(@"CIStripesGenerator", @{@"inputWidth" : @2, @"inputCenter" : [CIVector vectorWithX:0 Y:0]}, NO,
               CGRectMake(0, 0, 4, 1));
        filter(@"CILinearGradient", @{@"inputPoint0" : [CIVector vectorWithX:0 Y:0], @"inputPoint1" : [CIVector vectorWithX:4 Y:0]},
               YES, CGRectMake(0, 0, 4, 1));
        filter(@"CIRadialGradient", @{@"inputCenter" : [CIVector vectorWithX:0 Y:0], @"inputRadius0" : @0,
                                      @"inputRadius1" : @4}, YES, CGRectMake(0, 0, 4, 1));
        filter(@"CIPixellate", @{@"inputScale" : @2, @"inputCenter" : [CIVector vectorWithX:0 Y:0]}, NO, r);
        filter(@"CIAreaAverage", @{@"inputExtent" : [CIVector vectorWithCGRect:CGRectMake(0, 0, 4, 2)]}, YES, CGRectMake(0, 0, 1, 1));
        filter(@"CIAreaMaximum", @{@"inputExtent" : [CIVector vectorWithCGRect:CGRectMake(0, 0, 4, 2)]}, NO, CGRectMake(0, 0, 1, 1));
        filter(@"CIAreaMinimum", @{@"inputExtent" : [CIVector vectorWithCGRect:CGRectMake(0, 0, 4, 2)]}, NO, CGRectMake(0, 0, 1, 1));

        printf("== builtins and kernels\n");
        CIFilter *blur = ((id (*)(id, SEL))objc_msgSend)([CIFilter class], NSSelectorFromString(@"gaussianBlurFilter"));
        [(id)blur setValue:@3 forKey:@"inputRadius"];
        printf("radius %g\n", ((float (*)(id, SEL))objc_msgSend)(blur, NSSelectorFromString(@"radius")));
        ((void (*)(id, SEL, float))objc_msgSend)(blur, NSSelectorFromString(@"setRadius:"), 4.5f);
        printf("inputRadius %s\n", [[blur valueForKey:@"inputRadius"] description].UTF8String);
        CIFilter *made = ((id (*)(id, SEL))objc_msgSend)([CIFilter class], NSSelectorFromString(@"sepiaToneFilter"));
        printf("factory %s\n", made.name.UTF8String);
        builtin_float(@"colorPosterizeFilter", @"levels", @"inputLevels", 4.25f);
        builtin_float(@"colorCubeFilter", @"cubeDimension", @"inputCubeDimension", 3.5f);
        builtin_float(@"vignetteFilter", @"intensity", @"inputIntensity", 0.75f);
        builtin_point(@"vignetteEffectFilter", @"center", @"inputCenter", CGPointMake(1.25, -2.5));
        builtin_point(@"toneCurveFilter", @"point0", @"inputPoint0", CGPointMake(0.1, 0.2));
        builtin_rect(@"areaAverageFilter", @"extent", @"inputExtent", CGRectMake(1.25, 2.5, 3.75, 4.5));
        builtin_transform(@"affineClampFilter", @"transform", @"inputTransform",
                          CGAffineTransformMake(1, 2, 3, 4, 5, 6));
        builtin_object(@"gaussianBlurFilter", @"inputImage", @"inputImage", im);
        builtin_object(@"convolution3X3Filter", @"weights", @"inputWeights",
                       [CIVector vectorWithString:@"[0 0 0 0 1 0 0 0 0]"]);
        builtin_colorspace();
        pixels("blend kernel", [[CIBlendKernel multiply] applyWithForeground:im background:background()], r, NO);
        pixels("blend kernel xor", [[CIBlendKernel exclusiveOr] applyWithForeground:im background:background()], r, NO);
        CIImageAccumulator *acc = [CIImageAccumulator imageAccumulatorWithExtent:r format:kCIFormatRGBA8];
        [acc setImage:im];
        pixels("accumulator", acc.image, r, NO);

        printf("== added filters\n");
        filter(@"CIColorPosterize", @{@"inputLevels" : @4}, YES, r);
        filter(@"CIVibrance", @{@"inputAmount" : @0.5}, YES, r);
        filter(@"CIMorphologyRectangleMaximum", @{@"inputWidth" : @3, @"inputHeight" : @1}, YES, CGRectMake(-1, -1, 6, 4));
        filter(@"CIColorCube", nil, YES, r);
        filter(@"CIConvolution3X3", nil, YES, r);

        printf("== pixel buffers\n");
        buffers();
    }
    @autoreleasepool {
        printf("== observing and describing\n");
        observed();
    }
    return 0;
}
