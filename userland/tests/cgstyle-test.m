/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What WebKit asks of CoreGraphics beyond its public calls, against Apple's:
 * styles (shadow, focus ring, blur, colour matrix), contexts drawn into a
 * delegate and the graphics state it reads, gradients interpolated
 * premultiplied, conic shadings, patterns from images, rounded paths, IOSurface
 * contexts, region enumeration and image flags. Run it on both and diff.
 */
#import <CoreGraphics/CoreGraphics.h>
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>
#include <math.h>
#include <stdlib.h>

typedef struct CGStyle *CGStyleRef;
typedef struct CGContextDelegate *CGContextDelegateRef;
typedef struct CGGState *CGGStateRef;
typedef struct CGColorTransform *CGColorTransformRef;
typedef struct Region *RegionRef;
typedef struct Enumerator *EnumeratorRef;

typedef struct {
    unsigned version;
    CGFloat elevation, azimuth, ambient, height, radius, saturation;
} ShadowStyle;
typedef struct {
    unsigned version;
    int tint, ordering;
    CGFloat alpha, radius, threshold;
    CGRect bounds;
    int accumulate;
} FocusRingStyle;
typedef struct {
    unsigned version;
    CGFloat radius;
} BlurStyle;
typedef struct {
    unsigned version;
    CGFloat matrix[20];
} MatrixStyle;

extern CGStyleRef CGStyleCreateShadow(const ShadowStyle *style);
extern CGStyleRef CGStyleCreateShadow2(CGSize offset, CGFloat radius, CGColorRef color);
extern CGStyleRef CGStyleCreateFocusRingWithColor(const FocusRingStyle *style, CGColorRef color);
extern CGStyleRef CGStyleCreateGaussianBlur(const BlurStyle *style);
extern CGStyleRef CGStyleCreateColorMatrix(const MatrixStyle *style);
extern int32_t CGStyleGetType(CGStyleRef s);
extern const void *CGStyleGetData(CGStyleRef s);
extern CGColorRef CGStyleGetColor(CGStyleRef s);
extern void CGContextSetStyle(CGContextRef c, CGStyleRef s);
extern CGContextDelegateRef CGContextDelegateCreate(void *info);
extern void CGContextDelegateSetCallback(CGContextDelegateRef d, int32_t name, void (*callback)(void));
extern void *CGContextDelegateGetInfo(CGContextDelegateRef d);
extern CGContextRef CGContextCreateWithDelegate(CGContextDelegateRef d, int type, void *rstate, void *gstate);
extern CGFloat CGGStateGetAlpha(CGGStateRef g);
extern CGFontRef CGGStateGetFont(CGGStateRef g);
extern CGFloat CGGStateGetFontSize(CGGStateRef g);
extern const CGAffineTransform *CGGStateGetCTM(CGGStateRef g);
extern CGColorRef CGGStateGetFillColor(CGGStateRef g);
extern CGColorRef CGGStateGetStrokeColor(CGGStateRef g);
extern CGStyleRef CGGStateGetStyle(CGGStateRef g);
extern CGColorRef CGContextGetFillColorAsColor(CGContextRef c);
extern CGColorRef CGContextGetStrokeColorAsColor(CGContextRef c);
extern bool CGContextGetAllowsFontSubpixelPositioning(CGContextRef c);
extern bool CGContextGetAllowsFontSubpixelQuantization(CGContextRef c);
extern void CGContextDrawPathDirect(CGContextRef c, CGPathDrawingMode mode, CGPathRef path, const CGRect *bounds);
extern int CGContextGetType(CGContextRef c);
extern CGDataProviderRef CGDataProviderCreateWithCopyOfData(const void *data, size_t size);
extern const CFStringRef kCGGradientInterpolatesPremultiplied;
extern CGGradientRef CGGradientCreateWithColorComponentsAndOptions(CGColorSpaceRef s, const CGFloat *c, const CGFloat *l, size_t n,
                                                                   CFDictionaryRef options);
extern CGShadingRef CGShadingCreateConic(CGColorSpaceRef s, CGPoint center, CGFloat angle, CGFunctionRef f);
extern CGPatternRef CGPatternCreateWithImage2(CGImageRef image, CGAffineTransform m, CGPatternTiling tiling);
extern void CGPathAddUnevenCornersRoundedRect(CGMutablePathRef p, const CGAffineTransform *m, CGRect r, const CGSize corners[4]);
extern void CGPathAddContinuousRoundedRect(CGMutablePathRef p, const CGAffineTransform *m, CGRect r, CGFloat w, CGFloat h);
extern CGContextRef CGIOSurfaceContextCreate(IOSurfaceRef s, size_t w, size_t h, size_t bpc, size_t bpp, CGColorSpaceRef space,
                                             CGBitmapInfo info);
extern CGImageRef CGIOSurfaceContextCreateImage(CGContextRef c);
extern CGImageRef CGIOSurfaceContextCreateImageReference(CGContextRef c);
extern CGColorSpaceRef CGIOSurfaceContextGetColorSpace(CGContextRef c);
extern size_t CGIOSurfaceContextGetBitmapInfo(CGContextRef c);
extern IOSurfaceRef CGIOSurfaceContextGetSurface(CGContextRef c);
extern int32_t CGSNewRegionWithRect(const CGRect *r, RegionRef *out);
extern int32_t CGSUnionRegion(RegionRef a, RegionRef b, RegionRef *out);
extern int32_t CGSReleaseRegion(RegionRef r);
extern EnumeratorRef CGSRegionEnumerator(RegionRef r);
extern CGRect *CGSNextRect(EnumeratorRef e);
extern int32_t CGSReleaseRegionEnumerator(EnumeratorRef e);
extern uint32_t CGImageGetCachingFlags(CGImageRef i);
extern void CGImageSetCachingFlags(CGImageRef i, uint32_t flags);
extern void CGImageSetProperty(CGImageRef i, CFStringRef key, CFTypeRef value);
extern unsigned CGImageGetContentAverageLightLevelNits(CGImageRef i);
extern CGColorTransformRef CGColorTransformCreate(CGColorSpaceRef s, CFDictionaryRef options);
extern bool CGColorTransformConvertColorComponents(CGColorTransformRef t, CGColorSpaceRef from, CGColorRenderingIntent i,
                                                   const CGFloat *in, CGFloat *out);

void CGContextSetBaseCTM(CGContextRef c, CGAffineTransform base);

static CGColorSpaceRef srgb;

#pragma mark - Pixels

static uint8_t pixels[64][64][4];

static CGContextRef
bitmap(void)
{
    memset(pixels, 0, sizeof pixels);
    return CGBitmapContextCreate(pixels, 64, 64, 8, 256, srgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
}

/* The pixels of a few rows and columns: exact, or (for blurs, which round differently) in steps of `step`. */
static void
show(const char *label, int step)
{
    printf("%s:", label);
    for (int y = 4; y < 64; y += 14)
        for (int x = 4; x < 64; x += 14) {
            const uint8_t *p = pixels[y][x];
            printf(" %x/%x/%x/%x", (p[0] + step / 2) / step, (p[1] + step / 2) / step, (p[2] + step / 2) / step, (p[3] + step / 2) / step);
        }
    printf("\n");
}

static void
color(const char *label, CGColorRef c)
{
    printf("%s", label);
    if (!c) {
        printf(" none");
        return;
    }
    for (size_t i = 0; i < CGColorGetNumberOfComponents(c); i++)
        printf("%c%.3f", i ? ',' : ' ', CGColorGetComponents(c)[i]);
}

static void
element(void *info, const CGPathElement *e)
{
    (void)info;
    static const int count[] = {1, 1, 2, 3, 0};
    printf(" %c", "MLQCZ"[e->type]);
    for (int i = 0; i < count[e->type]; i++)
        printf("%s%.2f,%.2f", i ? " " : "", e->points[i].x + 0.0, e->points[i].y + 0.0);
}

#pragma mark - Styles

static void
styles(void)
{
    CGColorRef red = CGColorCreate(srgb, (CGFloat[]){1, 0, 0, 0.5});
    CGStyleRef s = CGStyleCreateShadow2(CGSizeMake(3, -4), 5, red);
    const ShadowStyle *d = CGStyleGetData(s);
    printf("shadow2: type %d, azimuth %.3f, height %.3f, radius %.3f;", CGStyleGetType(s), d->azimuth, d->height, d->radius);
    color(" colour", CGStyleGetColor(s));
    printf("\n");
    CGContextRef c = bitmap();
    CGContextSetStyle(c, s);
    CGContextSetRGBFillColor(c, 0, 0, 1, 1);
    CGContextFillRect(c, CGRectMake(20, 20, 24, 24));
    show("shadow2 drawn", 32);
    CGContextSetStyle(c, NULL);
    CGContextClearRect(c, CGRectMake(0, 0, 64, 64));
    CGContextFillRect(c, CGRectMake(20, 20, 24, 24));
    show("no style", 1);
    CFRelease(c);
    CFRelease(s);
    s = CGStyleCreateShadow2(CGSizeZero, 0, red);
    d = CGStyleGetData(s);
    printf("shadow2, nowhere: azimuth %.3f, height %.3f, radius %.3f\n", d->azimuth, d->height, d->radius);
    CFRelease(s);

    FocusRingStyle ring = {0, 0, 0, 1, 4, 0.1, CGRectZero, -1};
    s = CGStyleCreateFocusRingWithColor(&ring, red);
    const FocusRingStyle *f = CGStyleGetData(s);
    printf("focus ring: type %d, ordering %d, alpha %.2f, radius %.2f, threshold %.2f;", CGStyleGetType(s), f->ordering, f->alpha,
           f->radius, f->threshold);
    color(" colour", CGStyleGetColor(s));
    printf("\n");
    c = bitmap();
    CGContextSetStyle(c, s);
    CGContextFillRect(c, CGRectMake(20, 20, 24, 24));
    show("focus ring drawn", 64);
    CFRelease(c);
    CFRelease(s);

    /* one ring around all that a transparency layer has, with the drawing and without it */
    for (int ordering = 0; ordering < 3; ordering++) {
        ring = (FocusRingStyle){0, 0, ordering, 0.5, 2, 0.1, CGRectZero, -1};
        s = CGStyleCreateFocusRingWithColor(&ring, red);
        c = bitmap();
        CGContextSaveGState(c);
        CGContextTranslateCTM(c, 4, 0);
        CGContextSetStyle(c, s);
        CGContextBeginTransparencyLayer(c, NULL);
        CGContextSetRGBFillColor(c, 0, 0, 1, 1);
        CGContextFillRect(c, CGRectMake(16, 20, 14, 24));
        CGContextTranslateCTM(c, 10, 0);
        CGContextFillRect(c, CGRectMake(18, 26, 12, 12));
        CGContextEndTransparencyLayer(c);
        CGContextRestoreGState(c);
        CGContextFillRect(c, CGRectMake(2, 2, 4, 4)); /* (nothing around this) */
        show("focus ring around a layer", 64);
        CFRelease(c);
        CFRelease(s);
    }

    s = CGStyleCreateGaussianBlur(&(BlurStyle){1, 4});
    printf("blur: type %d, radius %.2f, colour %d\n", CGStyleGetType(s), ((const BlurStyle *)CGStyleGetData(s))->radius,
           CGStyleGetColor(s) != NULL);
    c = bitmap();
    CGContextSetStyle(c, s);
    CGContextSetRGBFillColor(c, 0, 0, 1, 1);
    CGContextFillRect(c, CGRectMake(20, 20, 24, 24));
    show("blur drawn", 10);
    CFRelease(c);
    CFRelease(s);

    MatrixStyle m = {1, {0, 0, 1, 0, 0, 0, 1, 0, 0, 0.25, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0}};
    s = CGStyleCreateColorMatrix(&m);
    printf("matrix: type %d, [2] %.2f\n", CGStyleGetType(s), ((const MatrixStyle *)CGStyleGetData(s))->matrix[2]);
    c = bitmap();
    CGContextSetStyle(c, s);
    CGContextSetRGBFillColor(c, 0, 0, 1, 1);
    CGContextFillRect(c, CGRectMake(20, 20, 24, 24));
    show("matrix drawn", 8);
    CFRelease(c);
    CFRelease(s);
    printf("no style: type %d\n", CGStyleGetType(NULL));
    CGColorRelease(red);
}

#pragma mark - Delegates

static void
state(CGGStateRef g)
{
    const CGAffineTransform *m = CGGStateGetCTM(g);
    printf(" ctm %.2f,%.2f,%.2f,%.2f,%.2f,%.2f alpha %.2f", m->a, m->b, m->c, m->d, m->tx, m->ty, CGGStateGetAlpha(g));
    color(" fill", CGGStateGetFillColor(g));
    color(" stroke", CGGStateGetStrokeColor(g));
    printf(" style %d font %d size %.1f", CGStyleGetType(CGGStateGetStyle(g)), CGGStateGetFont(g) != NULL, CGGStateGetFontSize(g));
}

static CGError
drawPath(CGContextDelegateRef d, void *r, CGGStateRef g, CGPathDrawingMode mode, CGPathRef path)
{
    (void)r;
    ++*(int *)CGContextDelegateGetInfo(d);
    printf("  path mode %d", mode);
    state(g);
    CGPathApply(path, NULL, element);
    printf("\n");
    return kCGErrorSuccess;
}

static CGError
drawImage(CGContextDelegateRef d, void *r, CGGStateRef g, CGRect rect, CGImageRef image)
{
    (void)r;
    ++*(int *)CGContextDelegateGetInfo(d);
    printf("  image %zu in %.1f,%.1f %.1fx%.1f", CGImageGetWidth(image), rect.origin.x, rect.origin.y, rect.size.width, rect.size.height);
    state(g);
    printf("\n");
    return kCGErrorSuccess;
}

static CGError
drawGlyphs(CGContextDelegateRef d, void *r, CGGStateRef g, const CGAffineTransform *tm, const CGGlyph glyphs[],
           const CGPoint positions[], size_t count)
{
    (void)r;
    (void)tm;
    ++*(int *)CGContextDelegateGetInfo(d);
    printf("  glyphs %zu", count);
    for (size_t i = 0; i < count; i++)
        printf(" %d@%.2f,%.2f", glyphs[i], positions[i].x, positions[i].y);
    state(g);
    printf("\n");
    return kCGErrorSuccess;
}

static CGContextDelegateRef
beginLayer(CGContextDelegateRef d, void *r, CGGStateRef g, CGRect rect, CFDictionaryRef aux, CGContextDelegateRef other)
{
    (void)r;
    (void)aux;
    (void)other;
    printf("  begin layer%s", CGRectIsInfinite(rect) ? " everywhere" : CGRectIsNull(rect) ? " null" : "");
    state(g);
    printf("\n");
    return d;
}

static CGContextDelegateRef
endLayer(CGContextDelegateRef d, void *r, CGGStateRef g)
{
    (void)r;
    printf("  end layer");
    state(g);
    printf("\n");
    return d;
}

static CGImageRef
checks(void)
{
    static const uint8_t p[] = {255, 0, 0, 255, 0, 255, 0, 255, 0, 0, 255, 255, 255, 255, 255, 255};
    CGDataProviderRef provider = CGDataProviderCreateWithCopyOfData(p, sizeof p);
    CGImageRef i = CGImageCreate(2, 2, 8, 32, 8, srgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast, provider, NULL, false, kCGRenderingIntentDefault);
    CFRelease(provider);
    return i;
}

static void
delegates(void)
{
    int calls = 0;
    CGContextDelegateRef d = CGContextDelegateCreate(&calls);
    CGContextDelegateSetCallback(d, 6, (void (*)(void))drawPath);
    CGContextDelegateSetCallback(d, 7, (void (*)(void))drawImage);
    CGContextDelegateSetCallback(d, 8, (void (*)(void))drawGlyphs);
    CGContextDelegateSetCallback(d, 17, (void (*)(void))beginLayer);
    CGContextDelegateSetCallback(d, 18, (void (*)(void))endLayer);
    CGContextRef c = CGContextCreateWithDelegate(d, 0, NULL, NULL);
    printf("delegate context: type %d, info %d\n", CGContextGetType(c), CGContextDelegateGetInfo(d) == &calls);
    printf(" fill rect\n");
    CGContextFillRect(c, CGRectMake(1, 2, 3, 4));
    printf(" transformed, coloured\n");
    CGContextSaveGState(c);
    CGContextScaleCTM(c, 2, 2);
    CGContextTranslateCTM(c, 5, 6);
    CGContextSetFillColorSpace(c, srgb);
    CGContextSetFillColor(c, (CGFloat[]){1, 0.5, 0, 1});
    CGContextSetRGBStrokeColor(c, 0, 1, 0, 0.5);
    CGContextSetAlpha(c, 0.5);
    CGContextMoveToPoint(c, 1, 1);
    CGContextAddLineToPoint(c, 4, 1);
    CGContextAddLineToPoint(c, 4, 5);
    CGContextDrawPath(c, kCGPathEOFillStroke);
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathAddEllipseInRect(p, NULL, CGRectMake(0, 0, 2, 2));
    printf(" direct\n");
    CGContextDrawPathDirect(c, kCGPathFill, p, NULL);
    printf(" stroked\n");
    CGContextAddPath(c, p);
    CGContextStrokePath(c);
    CFRelease(p);
    CGContextRestoreGState(c);
    printf(" restored, shadow\n");
    CGContextSetShadow(c, CGSizeMake(1, 1), 2);
    CGContextFillRect(c, CGRectMake(1, 2, 3, 4));
    CGContextSetShadowWithColor(c, CGSizeZero, 0, NULL);
    printf(" image\n");
    CGImageRef i = checks();
    CGContextDrawImage(c, CGRectMake(3, 3, 8, 8), i);
    CFRelease(i);
    printf(" layer\n");
    CGContextSetAlpha(c, 0.25);
    CGContextBeginTransparencyLayer(c, NULL);
    CGContextFillRect(c, CGRectMake(0, 0, 1, 1));
    CGContextEndTransparencyLayer(c);
    printf(" glyphs\n");
    CGFontRef f = CGFontCreateWithFontName(CFSTR("Helvetica"));
    CGContextSetFont(c, f);
    CGContextSetFontSize(c, 12);
    CGContextSetTextMatrix(c, CGAffineTransformMakeScale(1, -1));
    CGContextSetTextPosition(c, 7, 8);
    CGGlyph g[] = {40, 41};
    CGPoint at[] = {{0, 0}, {10, 0}};
    CGContextShowGlyphsAtPositions(c, g, at, 2);
    CGContextSetTextDrawingMode(c, kCGTextInvisible);
    CGContextShowGlyphsAtPositions(c, g, at, 2);
    CFRelease(f);
    CFRelease(c);
    CFRelease(d);
    printf(" drawn %d\n", calls);
}

#pragma mark - Gradients, shadings, patterns

static void
ramp(void *info, const CGFloat *in, CGFloat *out)
{
    (void)info;
    out[0] = in[0], out[1] = 0, out[2] = 1 - in[0], out[3] = 1;
}

static void
paints(void)
{
    const CGFloat comps[] = {1, 0, 0, 1, 0, 0, 1, 0}, locations[] = {0, 1};
    for (int pre = 0; pre < 2; pre++) {
        NSDictionary *o = pre ? @{(__bridge id)kCGGradientInterpolatesPremultiplied : @YES} : nil;
        CGGradientRef g = CGGradientCreateWithColorComponentsAndOptions(srgb, comps, locations, 2, (__bridge CFDictionaryRef)o);
        CGContextRef c = bitmap();
        CGContextDrawLinearGradient(c, g, CGPointMake(0, 0), CGPointMake(64, 0), 0);
        show(pre ? "gradient, premultiplied" : "gradient", 16);
        CFRelease(c);
        CFRelease(g);
    }
    CGFunctionRef f = CGFunctionCreate(NULL, 1, (CGFloat[]){0, 1}, 4, (CGFloat[]){0, 1, 0, 1, 0, 1, 0, 1}, &(CGFunctionCallbacks){0, ramp, NULL});
    for (int turn = 0; turn < 2; turn++) {
        CGShadingRef s = CGShadingCreateConic(srgb, CGPointMake(27.3, 37.9), turn * M_PI / 2, f);
        CGContextRef c = bitmap();
        CGContextDrawShading(c, s);
        /* against the angle itself (away from the centre and the seam, where edges are smoothed) */
        int looked = 0, off = 0;
        for (int y = 0; y < 64; y++)
            for (int x = 0; x < 64; x++) {
                double dx = x + 0.5 - 27.3, dy = 63.5 - y - 37.9;
                double t = atan2(dy, dx) / (2 * M_PI) - turn * 0.25;
                t -= floor(t);
                if (hypot(dx, dy) < 6 || t < 0.04 || t > 0.96)
                    continue;
                looked++;
                off += fabs(pixels[y][x][0] - 255 * t) > 3 || fabs(pixels[y][x][2] - 255 * (1 - t)) > 3 || pixels[y][x][3] < 254;
            }
        printf("conic%s: %d pixels, %d off\n", turn ? ", turned" : "", looked, off);
        CFRelease(c);
        CFRelease(s);
    }
    CFRelease(f);
    CGImageRef i = checks();
    for (int k = 0; k < 2; k++) {
        CGPatternRef p = CGPatternCreateWithImage2(i, k ? CGAffineTransformMake(7, 0, 0, 7, 3, 2) : CGAffineTransformMakeScale(5, 5),
                                                   kCGPatternTilingConstantSpacing);
        CGColorSpaceRef space = CGColorSpaceCreatePattern(NULL);
        CGContextRef c = bitmap();
        CGContextSetInterpolationQuality(c, kCGInterpolationNone);
        CGContextSetFillColorSpace(c, space);
        CGContextSetFillPattern(c, p, (CGFloat[]){1});
        CGContextFillRect(c, CGRectMake(0, 0, 50, 64));
        show("image pattern", 1);
        CFRelease(c);
        CFRelease(space);
        CFRelease(p);
    }
    CFRelease(i);
}

#pragma mark - Paths, regions, colours, images

static void
paths(void)
{
    CGMutablePathRef p = CGPathCreateMutable();
    CGPathAddUnevenCornersRoundedRect(p, NULL, CGRectMake(0, 0, 100, 60),
                                      (CGSize[]){{10, 12}, {20, 8}, {0, 0}, {30, 30}});
    printf("uneven:");
    CGPathApply(p, NULL, element);
    printf("\n");
    CFRelease(p);
    CGSize sizes[] = {{10, 10}, {20, 12}, {40, 40}, {0, 0}};
    for (int i = 0; i < 4; i++) {
        p = CGPathCreateMutable();
        CGPathAddContinuousRoundedRect(p, NULL, CGRectMake(0, 0, 100, 60), sizes[i].width, sizes[i].height);
        printf("continuous %g,%g:", sizes[i].width, sizes[i].height);
        CGPathApply(p, NULL, element);
        printf("\n");
        CFRelease(p);
    }
}

static void
others(void)
{
    RegionRef a, b, u;
    CGSNewRegionWithRect(&(CGRect){{0, 0}, {10, 10}}, &a);
    CGSNewRegionWithRect(&(CGRect){{5, 5}, {10, 10}}, &b);
    CGSUnionRegion(a, b, &u);
    EnumeratorRef e = CGSRegionEnumerator(u);
    printf("region:");
    for (CGRect *r; (r = CGSNextRect(e));)
        printf(" %g,%g %gx%g", r->origin.x, r->origin.y, r->size.width, r->size.height);
    printf("\n");
    CGSReleaseRegionEnumerator(e);
    CGSReleaseRegion(a);
    CGSReleaseRegion(b);
    CGSReleaseRegion(u);

    CGColorSpaceRef p3 = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    CGColorTransformRef t = CGColorTransformCreate(p3, NULL);
    CGFloat out[4] = {9, 9, 9, 9};
    bool ok = CGColorTransformConvertColorComponents(t, srgb, kCGRenderingIntentDefault, (CGFloat[]){1, 0.5, 0, 0.5}, out);
    printf("colour transform: %d %.3f %.3f %.3f\n", ok, out[0], out[1], out[2]);
    CFRelease(t);
    CFRelease(p3);

    CGImageRef i = checks();
    printf("image flags %u, light %u", CGImageGetCachingFlags(i), CGImageGetContentAverageLightLevelNits(i));
    CGImageSetCachingFlags(i, 1);
    CGImageSetProperty(i, CFSTR("FinchTest"), kCFBooleanTrue);
    printf(", then %u\n", CGImageGetCachingFlags(i));
    CFRelease(i);

    CGContextRef c = bitmap();
    color("context fill", CGContextGetFillColorAsColor(c));
    CGColorRef red = CGColorCreate(srgb, (CGFloat[]){1, 0, 0, 1});
    CGContextSetStrokeColorWithColor(c, red);
    printf(", stroke the same object %d", CGContextGetStrokeColorAsColor(c) == red);
    CGContextSetAllowsFontSubpixelPositioning(c, false);
    CGContextSetAllowsFontSubpixelQuantization(c, false);
    printf(", subpixel %d %d\n", CGContextGetAllowsFontSubpixelPositioning(c), CGContextGetAllowsFontSubpixelQuantization(c));
    CGColorRelease(red);
    CFRelease(c);
}

static void
surfaces(void)
{
    NSDictionary *props = @{(id)kIOSurfaceWidth : @32, (id)kIOSurfaceHeight : @16, (id)kIOSurfaceBytesPerElement : @4,
                            (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')};
    IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef)props);
    CGBitmapInfo info = (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | (CGBitmapInfo)kCGBitmapByteOrder32Host;
    CGContextRef c = CGIOSurfaceContextCreate(s, 32, 16, 8, 32, srgb, info);
    printf("surface context: type %d, info %zx, space %d, surface %d\n", CGContextGetType(c), CGIOSurfaceContextGetBitmapInfo(c),
           CFEqual(CGIOSurfaceContextGetColorSpace(c), srgb), CGIOSurfaceContextGetSurface(c) == s);
    CGContextSetFillColorSpace(c, srgb);
    CGContextSetFillColor(c, (CGFloat[]){1, 0, 0, 1});
    CGContextFillRect(c, CGRectMake(0, 0, 32, 16));
    CGImageRef copy = CGIOSurfaceContextCreateImage(c), reference = CGIOSurfaceContextCreateImageReference(c);
    CGContextSetFillColor(c, (CGFloat[]){0, 0, 1, 1});
    CGContextFillRect(c, CGRectMake(0, 0, 16, 16));
    CGContextFlush(c);
    IOSurfaceLock(s, kIOSurfaceLockReadOnly, NULL);
    const uint8_t *base = IOSurfaceGetBaseAddress(s);
    printf("surface pixels: %02x%02x%02x%02x %02x%02x%02x%02x\n", base[0], base[1], base[2], base[3], base[80], base[81], base[82],
           base[83]);
    IOSurfaceUnlock(s, kIOSurfaceLockReadOnly, NULL);
    CGContextRef to = bitmap();
    CGContextDrawImage(to, CGRectMake(0, 0, 32, 16), copy);
    printf("image: %zux%zu %02x%02x%02x\n", CGImageGetWidth(copy), CGImageGetHeight(copy), pixels[60][4][0], pixels[60][4][1],
           pixels[60][4][2]);
    printf("reference: %zux%zu\n", CGImageGetWidth(reference), CGImageGetHeight(reference));
    CFRelease(to);
    CFRelease(copy);
    CFRelease(reference);
    CFRelease(c);
    CFRelease(s);
}

static void
corner(void *info __unused, CGContextRef c)
{
    CGContextSetRGBFillColor(c, 1, 0, 0, 1);
    CGContextFillRect(c, CGRectMake(0, 0, 3, 3));
}

/* What a context's base matrix does: shadows' offsets, blurs, rings and patterns are measured in it, where they are drawn. */
static void
bases(void)
{
    CGAffineTransform all[] = {{1, 0, 0, 1, 0, 0}, {2, 0, 0, 2, 0, 0}, {2, 0, 0, -2, 0, 64}, {1, 0, 0, -1, 0, 64}, {3, 0, 0, 1, 0, 0}, {0, 1, -1, 0, 64, 0}};
    static const char *const kinds[] = {"shadow", "style", "blur", "ring", "layer", "pattern"};
    static const CGPatternCallbacks cell = {0, corner, NULL};
    CGColorRef red = CGColorCreateSRGB(1, 0, 0, 1);
    for (int m = 0; m < 6; m++)
        for (int kind = 0; kind < 6; kind++) {
            CGContextRef c = bitmap();
            CGContextSetBaseCTM(c, all[m]);
            CGContextSetRGBFillColor(c, kind == 2, 0, 0, 1);
            CGStyleRef style = NULL;
            if (kind == 0 || kind == 4)
                CGContextSetShadowWithColor(c, CGSizeMake(6, 3), 0, red);
            if (kind == 1)
                style = CGStyleCreateShadow2(CGSizeMake(6, 3), 0, red);
            if (kind == 2)
                style = CGStyleCreateGaussianBlur(&(BlurStyle){0, 4});
            if (kind == 3)
                style = CGStyleCreateFocusRingWithColor(&(FocusRingStyle){0, 0, 1, 1, 4, .5, CGRectNull, 0}, red);
            if (style)
                CGContextSetStyle(c, style);
            if (kind == 4)
                CGContextBeginTransparencyLayer(c, NULL);
            if (kind == 5) {
                CGPatternRef p = CGPatternCreate(NULL, CGRectMake(0, 0, 3, 3), CGAffineTransformIdentity, 40, 40, kCGPatternTilingConstantSpacing, true, &cell);
                CGColorSpaceRef space = CGColorSpaceCreatePattern(NULL);
                CGContextSetFillColorSpace(c, space);
                CGContextSetFillPattern(c, p, &(CGFloat){1});
                CGColorSpaceRelease(space);
                CGPatternRelease(p);
            }
            CGContextFillRect(c, kind == 5 ? CGRectMake(0, 0, 40, 40) : CGRectMake(24, 24, 12, 8));
            if (kind == 4)
                CGContextEndTransparencyLayer(c);
            int x0 = 64, x1 = -1, y0 = 64, y1 = -1;
            for (int y = 0; y < 64; y++)
                for (int x = 0; x < 64; x++)
                    if (pixels[y][x][0] > 100)
                        x0 = MIN(x0, x), x1 = MAX(x1, x), y0 = MIN(y0, y), y1 = MAX(y1, y);
            printf("base %d, %s: %d..%d %d..%d\n", m, kinds[kind], x0, x1, y0, y1);
            if (style)
                CFRelease(style);
            CGContextRelease(c);
        }
    CGColorRelease(red);
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        printf("finch-cgstyle-test\n");
        srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        styles();
        delegates();
        paints();
        paths();
        others();
        surfaces();
        bases();
    }
    return 0;
}
