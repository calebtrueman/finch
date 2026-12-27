/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Drawing through filters: what a layer's (or a view's) filters and compositing filter
 * name is applied by drawing the content into a bitmap of its own, changing the bitmap's
 * pixels, and compositing it with the blend mode. There is no render server, so this is
 * done wherever a tree is drawn: by CALayer's rendering, AppKit's view drawing and
 * SwiftUI's graphics contexts.
 *
 * Colour filters are 4 x 5 matrices over sRGB values that aren't premultiplied, as Core
 * Animation's are. The blur is a Gaussian whose deviation is the radius, made of three box
 * blurs. Filters Finch doesn't know leave the content as it is.
 */
#import <QuartzCore/QuartzCore.h>
#import <objc/message.h>
#include <math.h>

#define CA_EXPORT __attribute__((visibility("default")))

typedef struct { float m[20]; } Matrix; /* rows r g b a; the fifth column is added */

static const float LR = 0.2126f, LG = 0.7152f, LB = 0.0722f;

static NSString *
filter_type(id f)
{
    if ([f isKindOfClass:[NSString class]])
        return f;
    if ([f respondsToSelector:@selector(type)])
        return ((id (*)(id, SEL))objc_msgSend)(f, @selector(type));
    return @"";
}

static float
number(id f, NSString *key, float fallback)
{
    id v = [f valueForKey:key];
    return [v respondsToSelector:@selector(floatValue)] ? [v floatValue] : fallback;
}

/* A colour input's sRGB components (white without one). */
static void
color_input(id f, float out[4])
{
    out[0] = out[1] = out[2] = out[3] = 1;
    id v = [f valueForKey:@"inputColor"];
    if (!v || CFGetTypeID((CFTypeRef)v) != CGColorGetTypeID())
        return;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceExtendedSRGB);
    CGColorRef c = CGColorCreateCopyByMatchingToColorSpace(cs, kCGRenderingIntentDefault, (CGColorRef)v, NULL);
    CGColorSpaceRelease(cs);
    if (!c)
        return;
    const CGFloat *p = CGColorGetComponents(c);
    for (int i = 0; i < 4 && p; i++)
        out[i] = p[i];
    CGColorRelease(c);
}

/* A colour filter as a matrix; NO for one that isn't. */
static BOOL
matrix_of(id f, NSString *type, Matrix *out, BOOL *premultiplied)
{
    Matrix m = {{1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 1, 0}};
    float *a = m.m, c[4];
    *premultiplied = NO;
    if ([type isEqualToString:@"colorMatrix"] || [type isEqualToString:@"vibrantColorMatrix"]) {
        id v = [f valueForKey:@"inputColorMatrix"];
        NSUInteger size = 0;
        if (![v isKindOfClass:[NSValue class]])
            return NO;
        NSGetSizeAndAlignment([v objCType], &size, NULL);
        if (size != sizeof m)
            return NO;
        [v getValue:&m size:sizeof m];
        *premultiplied = [[f valueForKey:@"inputPremultipliedValues"] boolValue];
    } else if ([type isEqualToString:@"multiplyColor"]) {
        color_input(f, c);
        a[0] = c[0], a[6] = c[1], a[12] = c[2], a[18] = c[3];
    } else if ([type isEqualToString:@"colorBrightness"]) {
        a[4] = a[9] = a[14] = number(f, @"inputAmount", 0);
    } else if ([type isEqualToString:@"colorContrast"]) {
        float k = number(f, @"inputAmount", 1);
        a[0] = a[6] = a[12] = k;
        a[4] = a[9] = a[14] = (1 - k) / 2;
    } else if ([type isEqualToString:@"colorInvert"]) {
        a[0] = a[6] = a[12] = -1;
        a[4] = a[9] = a[14] = 1;
    } else if ([type isEqualToString:@"colorSaturate"]) {
        float s = MAX(number(f, @"inputAmount", 1), 0);
        const float l[3] = {LR, LG, LB};
        for (int r = 0; r < 3; r++)
            for (int k = 0; k < 3; k++)
                a[r * 5 + k] = l[k] * (1 - s) + (r == k ? s : 0);
    } else if ([type isEqualToString:@"colorMonochrome"]) {
        float k = number(f, @"inputAmount", 1), bias = number(f, @"inputBias", 0);
        const float l[3] = {LR, LG, LB};
        color_input(f, c);
        for (int r = 0; r < 3; r++) {
            for (int j = 0; j < 3; j++)
                a[r * 5 + j] = c[r] * l[j] * k + (r == j ? 1 - k : 0);
            a[r * 5 + 4] = c[r] * bias * k;
        }
        a[18] = c[3] * k + (1 - k);
    } else if ([type isEqualToString:@"colorHueRotate"]) {
        /* the W3C filter effects' hue rotation: the luminance kept, the chroma turned */
        float t = number(f, @"inputAngle", 0), cs = cosf(t), sn = sinf(t);
        const float h[9] = {
            .213f + cs * .787f - sn * .213f, .715f - cs * .715f - sn * .715f, .072f - cs * .072f + sn * .928f,
            .213f - cs * .213f + sn * .143f, .715f + cs * .285f + sn * .140f, .072f - cs * .072f - sn * .283f,
            .213f - cs * .213f - sn * .787f, .715f - cs * .715f + sn * .715f, .072f + cs * .928f + sn * .072f,
        };
        for (int r = 0; r < 3; r++)
            for (int k = 0; k < 3; k++)
                a[r * 5 + k] = h[r * 3 + k];
    } else if ([type isEqualToString:@"luminanceToAlpha"]) {
        const float l[20] = {[15] = LR, LG, LB};
        memcpy(a, l, sizeof l);
    } else {
        return NO;
    }
    *out = m;
    return YES;
}

typedef struct {
    uint8_t *data; /* BGRA, premultiplied */
    size_t w, h, row;
} Pixels;

static inline uint8_t
byte(float v)
{
    return v <= 0 ? 0 : v >= 1 ? 255 : (uint8_t)(v * 255 + .5f);
}

static void
apply_matrix(Pixels p, const Matrix *m, BOOL premultiplied)
{
    const float *a = m->m;
    /* (a matrix that gives clear pixels some alpha changes them too) */
    BOOL clears = a[19] <= 0;
    for (size_t y = 0; y < p.h; y++) {
        uint8_t *q = p.data + y * p.row;
        for (size_t x = 0; x < p.w; x++, q += 4) {
            if (!q[3] && clears)
                continue;
            float al = q[3] / 255.f, k = premultiplied || !q[3] ? 1 / 255.f : 1.f / q[3];
            float r = q[2] * k, g = q[1] * k, b = q[0] * k, o[4];
            for (int i = 0; i < 4; i++)
                o[i] = a[i * 5] * r + a[i * 5 + 1] * g + a[i * 5 + 2] * b + a[i * 5 + 3] * al + a[i * 5 + 4];
            float na = MIN(MAX(o[3], 0), 1);
            for (int i = 0; i < 3; i++)
                o[i] = premultiplied ? MIN(MAX(o[i], 0), na) : MIN(MAX(o[i], 0), 1) * na;
            q[2] = byte(o[0]), q[1] = byte(o[1]), q[0] = byte(o[2]), q[3] = byte(na);
        }
    }
}

/* One box blur along a line of n pixels, `step` bytes apart. */
static void
box_line(const uint8_t *in, uint8_t *out, size_t n, ptrdiff_t step, int left, int right)
{
    int width = left + right + 1;
    int32_t sum[4] = {0};
    for (int i = -left; i <= right; i++)
        if (i >= 0 && (size_t)i < n)
            for (int c = 0; c < 4; c++)
                sum[c] += in[i * step + c];
    for (size_t i = 0; i < n; i++) {
        for (int c = 0; c < 4; c++)
            out[(ptrdiff_t)i * step + c] = (uint8_t)((sum[c] + width / 2) / width);
        ptrdiff_t gone = (ptrdiff_t)i - left, next = (ptrdiff_t)i + right + 1;
        for (int c = 0; c < 4; c++) {
            if (gone >= 0)
                sum[c] -= in[gone * step + c];
            if (next < (ptrdiff_t)n)
                sum[c] += in[next * step + c];
        }
    }
}

/* A Gaussian blur as three box blurs (the SVG specification's box sizes). With
   `normalize`, what's outside the content isn't clear but absent: alpha is kept. */
static void
blur(Pixels p, float sigma, BOOL normalize)
{
    int d = (int)floorf(sigma * 3 * sqrtf(2 * (float)M_PI) / 4 + .5f);
    if (d < 2)
        return;
    int sides[3][2];
    if (d & 1) {
        for (int i = 0; i < 3; i++)
            sides[i][0] = sides[i][1] = d / 2;
    } else {
        sides[0][0] = d / 2, sides[0][1] = d / 2 - 1;
        sides[1][0] = d / 2 - 1, sides[1][1] = d / 2;
        sides[2][0] = sides[2][1] = d / 2;
    }
    uint8_t *other = malloc(p.row * p.h), *alpha = NULL;
    if (!other)
        return;
    if (normalize && (alpha = malloc(p.w * p.h)))
        for (size_t i = 0; i < p.w * p.h; i++)
            alpha[i] = p.data[i / p.w * p.row + i % p.w * 4 + 3];
    uint8_t *a = p.data, *b = other;
    for (int pass = 0; pass < 6; pass++) {
        const int *s = sides[pass % 3];
        if (pass < 3)
            for (size_t y = 0; y < p.h; y++)
                box_line(a + y * p.row, b + y * p.row, p.w, 4, s[0], s[1]);
        else
            for (size_t x = 0; x < p.w; x++)
                box_line(a + x * 4, b + x * 4, p.h, (ptrdiff_t)p.row, s[0], s[1]);
        uint8_t *t = a;
        a = b, b = t;
    }
    /* (an even number of passes: the result is back in p.data) */
    for (size_t i = 0; alpha && i < p.w * p.h; i++) {
        uint8_t *q = p.data + i / p.w * p.row + i % p.w * 4;
        float k = q[3] ? (float)alpha[i] / q[3] : 0;
        for (int c = 0; c < 4; c++)
            q[c] = (uint8_t)MIN(q[c] * k + .5f, 255);
    }
    free(alpha);
    free(other);
}

static void
alpha_threshold(Pixels p, id f)
{
    float c[4], lo = number(f, @"inputAmount", .5f), hi = number(f, @"inputMaximumAmount", 1);
    color_input(f, c);
    if (![f valueForKey:@"inputColor"])
        c[0] = c[1] = c[2] = 0;
    for (size_t i = 0; i < p.w * p.h; i++) {
        uint8_t *q = p.data + i / p.w * p.row + i % p.w * 4;
        BOOL in = q[3] / 255.f >= lo && q[3] / 255.f <= hi && q[3];
        q[2] = in ? byte(c[0] * c[3]) : 0;
        q[1] = in ? byte(c[1] * c[3]) : 0;
        q[0] = in ? byte(c[2] * c[3]) : 0;
        q[3] = in ? byte(c[3]) : 0;
    }
}

static CGBlendMode
blend_mode(id filter)
{
    static NSDictionary *modes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        modes = [@{
            @"multiply" : @(kCGBlendModeMultiply), @"screen" : @(kCGBlendModeScreen), @"overlay" : @(kCGBlendModeOverlay),
            @"darken" : @(kCGBlendModeDarken), @"lighten" : @(kCGBlendModeLighten), @"colorDodge" : @(kCGBlendModeColorDodge),
            @"colorBurn" : @(kCGBlendModeColorBurn), @"softLight" : @(kCGBlendModeSoftLight),
            @"hardLight" : @(kCGBlendModeHardLight), @"difference" : @(kCGBlendModeDifference),
            @"exclusion" : @(kCGBlendModeExclusion), @"hue" : @(kCGBlendModeHue), @"saturation" : @(kCGBlendModeSaturation),
            @"color" : @(kCGBlendModeColor), @"luminosity" : @(kCGBlendModeLuminosity), @"clear" : @(kCGBlendModeClear),
            @"copy" : @(kCGBlendModeCopy), @"sourceIn" : @(kCGBlendModeSourceIn), @"sourceOut" : @(kCGBlendModeSourceOut),
            @"sourceAtop" : @(kCGBlendModeSourceAtop), @"destOver" : @(kCGBlendModeDestinationOver),
            @"destIn" : @(kCGBlendModeDestinationIn), @"destOut" : @(kCGBlendModeDestinationOut),
            @"destAtop" : @(kCGBlendModeDestinationAtop), @"xor" : @(kCGBlendModeXOR),
            @"plusD" : @(kCGBlendModePlusDarker), @"plusL" : @(kCGBlendModePlusLighter),
            @"linearDodge" : @(kCGBlendModePlusLighter),
        } retain];
    });
    NSString *type = filter_type(filter);
    if ([type hasSuffix:@"BlendMode"])
        type = [type substringToIndex:type.length - 9];
    return (CGBlendMode)[modes[type] intValue];
}

/* How far beyond its content a filtered drawing reaches, in the content's units. */
CA_EXPORT CGFloat
FinchCAFiltersOutset(NSArray *filters)
{
    CGFloat out = 0;
    for (id f in filters)
        if ([filter_type(f) isEqualToString:@"gaussianBlur"])
            out += 3 * MAX(number(f, @"inputRadius", 0), 0);
    return out;
}

/* Draws what `draw` does, in the context's coordinates, through the filters in order and
   the compositing filter's blend mode, at `alpha`. */
CA_EXPORT void
FinchCADrawFiltered(CGContextRef cg, NSArray *filters, id compositing, CGFloat alpha, void (^draw)(CGContextRef))
{
    CGBlendMode mode = blend_mode(compositing);
    if (![filters count]) {
        CGContextSaveGState(cg);
        CGContextSetBlendMode(cg, mode);
        CGContextSetAlpha(cg, alpha);
        CGContextBeginTransparencyLayer(cg, NULL);
        draw(cg);
        CGContextEndTransparencyLayer(cg);
        CGContextRestoreGState(cg);
        return;
    }
    CGAffineTransform device = CGContextGetUserSpaceToDeviceSpaceTransform(cg);
    CGFloat scale = sqrt(fabs(device.a * device.d - device.b * device.c));
    CGRect clip = CGContextConvertRectToDeviceSpace(cg, CGContextGetClipBoundingBox(cg));
    CGFloat reach = ceil(FinchCAFiltersOutset(filters) * scale);
    /* what's just outside the visible part blurs into it */
    CGRect r = CGRectIntegral(CGRectInset(clip, -reach, -reach));
    if (CGRectIsEmpty(clip) || CGRectIsInfinite(clip) || r.size.width > 16384 || r.size.height > 16384 || !(scale > 0)) {
        if (!CGRectIsEmpty(clip))
            draw(cg);
        return;
    }
    size_t w = (size_t)r.size.width, h = (size_t)r.size.height;
    CGColorSpaceRef cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef bitmap = CGBitmapContextCreate(NULL, w, h, 8, w * 4, cs,
                                                kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGColorSpaceRelease(cs);
    if (!bitmap)
        return;
    CGContextTranslateCTM(bitmap, -r.origin.x, -r.origin.y);
    CGContextConcatCTM(bitmap, device);
    draw(bitmap);
    Pixels p = {CGBitmapContextGetData(bitmap), w, h, CGBitmapContextGetBytesPerRow(bitmap)};
    for (id f in filters) {
        NSString *type = filter_type(f);
        Matrix m;
        BOOL premultiplied;
        if ([f respondsToSelector:@selector(isEnabled)] && ![f isEnabled])
            continue;
        if (matrix_of(f, type, &m, &premultiplied))
            apply_matrix(p, &m, premultiplied);
        else if ([type isEqualToString:@"gaussianBlur"])
            blur(p, number(f, @"inputRadius", 0) * scale, [[f valueForKey:@"inputNormalizeEdges"] boolValue]);
        else if ([type isEqualToString:@"alphaThreshold"])
            alpha_threshold(p, f);
    }
    CGImageRef image = CGBitmapContextCreateImage(bitmap);
    CGContextRelease(bitmap);
    CGContextSaveGState(cg);
    CGContextConcatCTM(cg, CGAffineTransformInvert(device));
    CGContextSetBlendMode(cg, mode);
    CGContextSetAlpha(cg, alpha);
    CGContextSetInterpolationQuality(cg, kCGInterpolationNone);
    CGContextDrawImage(cg, r, image);
    CGContextRestoreGState(cg);
    CGImageRelease(image);
}
