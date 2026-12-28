// SPDX-License-Identifier: MIT OR Apache-2.0
// MPSImageConversion: between colour spaces, kinds of alpha and formats. Prints what it gives, to be compared with macOS's.
#import "mps-image-test.h"
#import <CoreGraphics/CoreGraphics.h>

static float colours[][4] = {{0, 0, 0, 1}, {1, 1, 1, 1}, {1, 0, 0, 1}, {0, 1, 0, 0.5}, {0, 0, 1, 0.25}, {0.5, 0.5, 0.5, 0.75}, {0.02, 0.2, 0.8, 0.5}, {0.25, 0.125, 0.0625, 0.5}, {0.3, 0.6, 0.1, 0},
                             {-0.25, 0.5, 1.5, 1}, {2, 3, 0.5, 0.5}, {0.9, 0.01, 0.35, 1}};
enum { N = sizeof colours / sizeof *colours };
static id<MTLTexture>
strip(MTLPixelFormat f, BOOL filled)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:f width:N height:1 mipmapped:NO];
    d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    id<MTLTexture> t = [dev newTextureWithDescriptor:d];
    float v[N * 4];
    uint8_t b[N * 4];
    NSUInteger n = channels(f);
    for (int i = 0; i < N * (int)n; i++) v[i] = filled ? colours[i / n][i % n] : -7, b[i] = filled ? (uint8_t)lroundf(fminf(1, fmaxf(0, v[i])) * 255) : 0;
    [t replaceRegion:MTLRegionMake2D(0, 0, N, 1) mipmapLevel:0 withBytes:bytes(f) ? (void *)b : v bytesPerRow:n * N * (bytes(f) ? 1 : 4)];
    return t;
}
static void
convert(const char *what, CGColorConversionInfoRef info, MPSAlphaType a, MPSAlphaType b, CGFloat *background, MTLPixelFormat f, MTLPixelFormat g)
{
    printf("%s, alpha %d to %d%s\n", what, (int)a, (int)b, background ? ", over a colour" : "");
    MPSImageConversion *k = [[MPSImageConversion alloc] initWithDevice:dev srcAlpha:a destAlpha:b backgroundColor:background conversionInfo:info];
    if (!k) { printf("  none\n"); return; }
    if (k.sourceAlpha != a || k.destinationAlpha != b) printf("  has %d %d\n", (int)k.sourceAlpha, (int)k.destinationAlpha);
    id<MTLTexture> x = strip(f, YES), y = strip(g, NO);
    id<MTLCommandBuffer> c = [queue commandBuffer];
    [k encodeToCommandBuffer:c sourceTexture:x destinationTexture:y];
    finish(c), show(y);
}
static CGColorConversionInfoRef
between(CFStringRef a, CFStringRef b)
{
    CGColorSpaceRef x = CGColorSpaceCreateWithName(a), y = CGColorSpaceCreateWithName(b);
    CGColorConversionInfoRef i = CGColorConversionInfoCreate(x, y);
    CGColorSpaceRelease(x), CGColorSpaceRelease(y);
    return i;
}
int
main(void)
{
    @autoreleasepool {
        begin();
        BOOL finch = ![dev.name hasPrefix:@"Apple"];
        int failures = 0;
        CGFloat back[4] = {0.2, 0.4, 0.8, 1};
        MTLPixelFormat F = MTLPixelFormatRGBA32Float;
        for (int a = 0; a < 3; a++)
            for (int b = 0; b < 3; b++) for (int o = 0; o < 2; o++) convert("nothing", NULL, (MPSAlphaType)a, (MPSAlphaType)b, o ? back : NULL, F, F);
        CGColorConversionInfoRef p3 = between(kCGColorSpaceDisplayP3, kCGColorSpaceSRGB);
        for (int a = 0; a < 3; a++)
            for (int b = 0; b < 3; b++) for (int o = 0; o < 2; o++) convert("P3 to sRGB", p3, (MPSAlphaType)a, (MPSAlphaType)b, o ? back : NULL, F, F);
        CFStringRef names[] = {kCGColorSpaceSRGB, kCGColorSpaceDisplayP3, kCGColorSpaceExtendedSRGB, kCGColorSpaceLinearSRGB, kCGColorSpaceExtendedLinearSRGB, kCGColorSpaceExtendedLinearDisplayP3, kCGColorSpaceITUR_709, kCGColorSpaceITUR_2020, kCGColorSpaceAdobeRGB1998,
                               kCGColorSpaceROMMRGB, kCGColorSpaceGenericRGBLinear, kCGColorSpaceGenericXYZ, kCGColorSpaceGenericLab, kCGColorSpaceGenericGrayGamma2_2, kCGColorSpaceLinearGray, kCGColorSpaceExtendedGray, kCGColorSpaceITUR_2100_PQ,
                               kCGColorSpaceITUR_2100_HLG, kCGColorSpaceDisplayP3_PQ};
        for (size_t i = 0; i < sizeof names / sizeof *names; i++)
            for (int way = 0; way < 2; way++) {
                CGColorConversionInfoRef info = way ? between(kCGColorSpaceDisplayP3, names[i]) : between(names[i], kCGColorSpaceSRGB);
                char what[200];
                snprintf(what, sizeof what, "%s %s%s", way ? "P3 to" : "to sRGB from", [(__bridge NSString *)names[i] UTF8String], info ? "" : " (no conversion)");
                places = names[i] == kCGColorSpaceGenericRGBLinear ? 100 : 1000;
                convert(what, info, MPSAlphaTypeNonPremultiplied, MPSAlphaTypeNonPremultiplied, NULL, F, F);
                if (info) CFRelease(info);
            }
        /* (Finch's generic CMYK has no profile of a press; paper is paper.) */
        CGColorConversionInfoRef inks = between(kCGColorSpaceSRGB, kCGColorSpaceGenericCMYK);
        id<MTLTexture> ones = strip(F, NO), press = strip(F, NO);
        float white[N * 4];
        for (int i = 0; i < N * 4; i++) white[i] = 1;
        [ones replaceRegion:MTLRegionMake2D(0, 0, N, 1) mipmapLevel:0 withBytes:white bytesPerRow:N * 16];
        id<MTLCommandBuffer> printing = [queue commandBuffer];
        [[[MPSImageConversion alloc] initWithDevice:dev srcAlpha:MPSAlphaTypeAlphaIsOne destAlpha:MPSAlphaTypeAlphaIsOne backgroundColor:NULL conversionInfo:inks] encodeToCommandBuffer:printing sourceTexture:ones destinationTexture:press];
        puts("white in CMYK"), finish(printing), show(press);
        places = 100;
        CGColorSpaceRef pq = CGColorSpaceCreateWithName(kCGColorSpaceITUR_2100_PQ), srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB), wide = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
        struct { const char *what; CGColorSpaceRef a; float x; CGColorSpaceRef b; float y; } maps[] = {{"PQ of 4.9 mapped to 1", pq, 4.9f, srgb, 1}, {"PQ of 10 mapped to 2", pq, 10, wide, 2}, {"wide of 3 mapped to 1.5", wide, 3, wide, 1.5f}};
        for (int i = 0; i < 3; i++) {
            CFErrorRef error = NULL;
            CGColorConversionInfoRef info = CGColorConversionInfoCreateForToneMapping(maps[i].a, maps[i].x, maps[i].b, maps[i].y, kCGToneMappingReferenceWhiteBased, NULL, &error);
            if (!info) { printf("%s: no conversion\n", maps[i].what); continue; }
            places = i == 1 ? 40 : 100;
            convert(maps[i].what, info, MPSAlphaTypeNonPremultiplied, MPSAlphaTypeNonPremultiplied, NULL, F, F);
            CFRelease(info);
        }
        CGColorConversionInfoRef three = CGColorConversionInfoCreateFromList(NULL, pq, kCGColorConversionTransformFromSpace, kCGRenderingIntentDefault, srgb, kCGColorConversionTransformToSpace, kCGRenderingIntentDefault, srgb, kCGColorConversionTransformFromSpace,
                                                                             kCGRenderingIntentDefault, wide, kCGColorConversionTransformToSpace, kCGRenderingIntentDefault, NULL);
        if (three) convert("PQ to sRGB to linear", three, MPSAlphaTypeNonPremultiplied, MPSAlphaTypeNonPremultiplied, NULL, F, F);
        places = 1000;
        /* (One with a conversion isn't copied here: macOS's copy gives wrong colours. Finch's own is held against its original.) */
        for (int i = 0; i < (finch ? 2 : 1); i++) {
            MPSImageConversion *k = [[MPSImageConversion alloc] initWithDevice:dev srcAlpha:MPSAlphaTypePremultiplied destAlpha:MPSAlphaTypeAlphaIsOne backgroundColor:back conversionInfo:i ? p3 : NULL], *b = [k copyWithZone:NULL device:dev];
            id<MTLTexture> x = strip(F, YES), y = strip(F, NO), z = strip(F, NO);
            id<MTLCommandBuffer> c = [queue commandBuffer];
            [k encodeToCommandBuffer:c sourceTexture:x destinationTexture:y], [b encodeToCommandBuffer:c sourceTexture:x destinationTexture:z];
            finish(c);
            if (!i) printf("a copy, alpha %d to %d\n", (int)b.sourceAlpha, (int)b.destinationAlpha), show(z);
            float v[2][N * 4];
            [y getBytes:v[0] bytesPerRow:N * 16 fromRegion:MTLRegionMake2D(0, 0, N, 1) mipmapLevel:0], [z getBytes:v[1] bytesPerRow:N * 16 fromRegion:MTLRegionMake2D(0, 0, N, 1) mipmapLevel:0];
            if (memcmp(v[0], v[1], sizeof v[0])) printf("the copy converts otherwise (%d)\n", i), failures++;
        }
        convert("of bytes", p3, MPSAlphaTypeNonPremultiplied, MPSAlphaTypePremultiplied, NULL, MTLPixelFormatRGBA8Unorm, MTLPixelFormatRGBA8Unorm);
        convert("one channel", NULL, MPSAlphaTypeNonPremultiplied, MPSAlphaTypePremultiplied, NULL, MTLPixelFormatR32Float, F);
        convert("into one channel", NULL, MPSAlphaTypeNonPremultiplied, MPSAlphaTypePremultiplied, NULL, F, MTLPixelFormatR32Float);
        return failures ? 1 : 0;
    }
}
