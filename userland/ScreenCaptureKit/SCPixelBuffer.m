/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Captured images as pixel buffers: placed and scaled as a configuration asks, in its
 * colour space, in BGRA, 10-bit RGB, half floats, or biplanar YCbCr of 8 or 10 bits.
 *
 * The window server composites sRGB with 8 bits a channel, so what a capture with a high
 * dynamic range holds is standard range content in a high-range encoding: SDR white is where
 * Core Graphics puts it on macOS, 203 cd/m2 in PQ and 75% in HLG (whose system gamma, 1.2,
 * goes by the mean of a colour's luminance and its largest component there).
 */
#import "SCInternal.h"

enum { kSRGB, kRec1886, kLinear, kPQ, kHLG };
enum { k709, kP3, k2020 };

typedef struct {
    int primaries, transfer;
} Space;

/* Linear light from sRGB's primaries to the others' (D65 all). */
static const float to_primaries[3][3][3] = {
    {{1, 0, 0}, {0, 1, 0}, {0, 0, 1}},
    {{0.822462f, 0.177538f, 0}, {0.033194f, 0.966806f, 0}, {0.017083f, 0.072397f, 0.910520f}},
    {{0.627404f, 0.329283f, 0.043313f}, {0.069097f, 0.919540f, 0.011362f}, {0.016391f, 0.088013f, 0.895595f}},
};
static const float luminance[3][3] = {{0.2126f, 0.7152f, 0.0722f}, {0.2289746f, 0.6917385f, 0.0792869f}, {0.2627f, 0.6780f, 0.0593f}};

/* The spaces a capture can be converted to; another is left to Core Graphics. */
static BOOL
space_named(CFStringRef name, Space *s)
{
    const struct {
        CFStringRef name;
        Space space;
    } known[] = {
        {kCGColorSpaceSRGB, {k709, kSRGB}},
        {kCGColorSpaceExtendedSRGB, {k709, kSRGB}},
        {kCGColorSpaceLinearSRGB, {k709, kLinear}},
        {kCGColorSpaceExtendedLinearSRGB, {k709, kLinear}},
        {kCGColorSpaceDisplayP3, {kP3, kSRGB}},
        {kCGColorSpaceExtendedDisplayP3, {kP3, kSRGB}},
        {kCGColorSpaceLinearDisplayP3, {kP3, kLinear}},
        {kCGColorSpaceExtendedLinearDisplayP3, {kP3, kLinear}},
        {kCGColorSpaceITUR_709, {k709, kRec1886}},
        {kCGColorSpaceITUR_2020, {k2020, kRec1886}},
        {kCGColorSpaceExtendedITUR_2020, {k2020, kRec1886}},
        {kCGColorSpaceLinearITUR_2020, {k2020, kLinear}},
        {kCGColorSpaceExtendedLinearITUR_2020, {k2020, kLinear}},
        {kCGColorSpaceITUR_709_PQ, {k709, kPQ}},
        {kCGColorSpaceDisplayP3_PQ, {kP3, kPQ}},
        {kCGColorSpaceITUR_2100_PQ, {k2020, kPQ}},
        {kCGColorSpaceITUR_709_HLG, {k709, kHLG}},
        {kCGColorSpaceDisplayP3_HLG, {kP3, kHLG}},
        {kCGColorSpaceITUR_2100_HLG, {k2020, kHLG}},
    };
    if (!name)
        return NO;
    for (size_t i = 0; i < sizeof known / sizeof *known; i++)
        if (CFEqual(name, known[i].name)) {
            *s = known[i].space;
            return YES;
        }
    return NO;
}

/* A component of linear light (1: SDR white) encoded. */
static double
encode(int transfer, double v)
{
    if (v <= 0)
        return 0;
    switch (transfer) {
    case kSRGB: return v <= 0.0031308 ? v * 12.92 : 1.055 * pow(v, 1 / 2.4) - 0.055;
    case kRec1886: return pow(v, 1 / 2.4);
    case kPQ: {
        double p = pow(v * 203 / 10000, 2610.0 / 16384);
        return pow((3424.0 / 4096 + 2413.0 / 128 * p) / (1 + 2392.0 / 128 * p), 2523.0 / 32);
    }
    case kHLG: return v <= 1.0 / 12 ? sqrt(3 * v) : 0.17883277 * log(12 * v - 0.28466892) + 0.55991073;
    default: return v;
    }
}

/* (curves as tables over the square root, which is nearly even to the eye) */
enum { kSteps = 4096 };

static float
look_up(const float *table, float v)
{
    float at = sqrtf(MAX(0, MIN(1, v))) * kSteps;
    int i = MIN((int)at, kSteps - 1);
    return table[i] + (table[i + 1] - table[i]) * (at - (float)i);
}

/* A row of premultiplied sRGB BGRA as premultiplied, encoded RGBA floats. */
static void
encode_row(const uint8_t *in, size_t w, Space s, const float *linear, const float *table, float *out)
{
    const float(*m)[3] = to_primaries[s.primaries];
    for (size_t x = 0; x < w; x++, in += 4, out += 4) {
        float a = in[3] / 255.0f;
        out[3] = a;
        if (s.primaries == k709 && s.transfer == kSRGB) {
            out[0] = in[2] / 255.0f, out[1] = in[1] / 255.0f, out[2] = in[0] / 255.0f;
            continue;
        }
        if (!in[3]) {
            out[0] = out[1] = out[2] = 0;
            continue;
        }
        if (x && !memcmp(in, in - 4, 4)) {
            memcpy(out, out - 4, 3 * sizeof *out);
            continue;
        }
        float rgb[3];
        for (int c = 0; c < 3; c++)
            rgb[c] = in[3] == 255 ? linear[in[2 - c]] : linear[MIN(255, (in[2 - c] * 255 + in[3] / 2) / in[3])];
        float v[3], k = 1;
        for (int c = 0; c < 3; c++)
            v[c] = m[c][0] * rgb[0] + m[c][1] * rgb[1] + m[c][2] * rgb[2];
        if (s.transfer == kHLG) {
            /* (white at 75%: 0.265 of the peak in scene light) */
            const float *l = luminance[s.primaries];
            float bright = (l[0] * v[0] + l[1] * v[1] + l[2] * v[2] + MAX(v[0], MAX(v[1], v[2]))) / 2;
            k = bright > 0 ? 0.26496256f * powf(bright, -1 / 6.0f) : 0;
        }
        for (int c = 0; c < 3; c++)
            out[c] = look_up(table, v[c] * k) * a;
    }
}

static uint16_t
half(float f)
{
    __fp16 h = (__fp16)f;
    uint16_t bits;
    memcpy(&bits, &h, 2);
    return bits;
}

typedef struct {
    int bits;       /* 8 or 10, for YCbCr */
    BOOL full;      /* full range */
    int across, down; /* pixels a chroma sample covers */
} YCbCr;

static BOOL
ycbcr_format(OSType format, YCbCr *y)
{
    switch (format) {
    case kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange: *y = (YCbCr){8, NO, 2, 2}; return YES;
    case kCVPixelFormatType_420YpCbCr8BiPlanarFullRange: *y = (YCbCr){8, YES, 2, 2}; return YES;
    case kCVPixelFormatType_420YpCbCr10BiPlanarVideoRange: *y = (YCbCr){10, NO, 2, 2}; return YES;
    case kCVPixelFormatType_420YpCbCr10BiPlanarFullRange: *y = (YCbCr){10, YES, 2, 2}; return YES;
    case kCVPixelFormatType_444YpCbCr10BiPlanarVideoRange: *y = (YCbCr){10, NO, 1, 1}; return YES;
    case kCVPixelFormatType_444YpCbCr10BiPlanarFullRange: *y = (YCbCr){10, YES, 1, 1}; return YES;
    default: return NO;
    }
}

BOOL
SCFinchHasFormat(OSType format)
{
    YCbCr y;
    return format == kCVPixelFormatType_32BGRA || format == kCVPixelFormatType_ARGB2101010LEPacked ||
           format == kCVPixelFormatType_64RGBAHalf || ycbcr_format(format, &y);
}

CFStringRef
SCFinchSpaceName(SCStreamConfiguration *c)
{
    if (c.colorSpaceName)
        return c.colorSpaceName;
    if (c.captureDynamicRange == SCCaptureDynamicRangeSDR)
        return kCGColorSpaceSRGB;
    return c.pixelFormat == kCVPixelFormatType_64RGBAHalf ? kCGColorSpaceExtendedDisplayP3 : kCGColorSpaceDisplayP3_PQ;
}

static void
put_sample(uint8_t *row, size_t at, const YCbCr *f, double v, BOOL chroma)
{
    int top = f->bits == 8 ? 255 : 1023, unit = f->bits == 8 ? 1 : 4;
    double code = f->full ? v * top + (chroma ? 128 * unit : 0) : v * (chroma ? 224 : 219) * unit + (chroma ? 128 : 16) * unit;
    long whole = MAX(0, MIN(top, lround(code)));
    if (f->bits == 8)
        row[at] = (uint8_t)whole;
    else
        ((uint16_t *)(void *)row)[at] = (uint16_t)(whole << 6);
}

static void
fill_ycbcr(const uint8_t *bgra, size_t bpr, size_t w, size_t h, Space s, const float *linear, const float *table, CFStringRef matrix,
           YCbCr f, CVPixelBufferRef out)
{
    double kr = 0.2126, kb = 0.0722;
    if (matrix && CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_601_4))
        kr = 0.299, kb = 0.114;
    else if (matrix && CFEqual(matrix, kCVImageBufferYCbCrMatrix_ITU_R_2020))
        kr = 0.2627, kb = 0.0593;
    else if (matrix && CFEqual(matrix, kCVImageBufferYCbCrMatrix_SMPTE_240M_1995))
        kr = 0.212, kb = 0.087;
    double kg = 1 - kr - kb;
    uint8_t *yp = CVPixelBufferGetBaseAddressOfPlane(out, 0), *cp = CVPixelBufferGetBaseAddressOfPlane(out, 1);
    size_t ybpr = CVPixelBufferGetBytesPerRowOfPlane(out, 0), cbpr = CVPixelBufferGetBytesPerRowOfPlane(out, 1);
    float *rows = malloc(w * 4 * sizeof *rows * 2);
    size_t across = (size_t)f.across, down = (size_t)f.down;
    for (size_t y = 0; y < h; y += down) {
        for (size_t dy = 0; dy < down; dy++) {
            /* (an odd last row is its own neighbour) */
            float *row = rows + dy * w * 4;
            encode_row(bgra + MIN(y + dy, h - 1) * bpr, w, s, linear, table, row);
            for (size_t x = 0; x < w && y + dy < h; x++)
                put_sample(yp + (y + dy) * ybpr, x, &f, kr * row[x * 4] + kg * row[x * 4 + 1] + kb * row[x * 4 + 2], NO);
        }
        if (y / down >= CVPixelBufferGetHeightOfPlane(out, 1))
            continue;
        for (size_t x = 0; x / across < CVPixelBufferGetWidthOfPlane(out, 1) && x < w; x += across) {
            double r = 0, g = 0, b = 0;
            for (size_t dy = 0; dy < down; dy++)
                for (size_t dx = 0; dx < across; dx++) {
                    const float *p = rows + (dy * w + MIN(x + dx, w - 1)) * 4;
                    r += p[0], g += p[1], b += p[2];
                }
            r /= (double)(across * down), g /= (double)(across * down), b /= (double)(across * down);
            double luma = kr * r + kg * g + kb * b;
            put_sample(cp + y / down * cbpr, x / across * 2, &f, (b - luma) / (2 * (1 - kb)), YES);
            put_sample(cp + y / down * cbpr, x / across * 2 + 1, &f, (r - luma) / (2 * (1 - kr)), YES);
        }
    }
    free(rows);
}

/* What says how a buffer's colours are meant. */
static void
tag(CVPixelBufferRef pb, CFStringRef name, BOOL known, Space s, BOOL ycbcr, CFStringRef matrix)
{
    if (known) {
        CFStringRef primaries[] = {kCVImageBufferColorPrimaries_ITU_R_709_2, kCVImageBufferColorPrimaries_P3_D65,
                                   kCVImageBufferColorPrimaries_ITU_R_2020};
        CFStringRef transfers[] = {kCVImageBufferTransferFunction_sRGB, kCVImageBufferTransferFunction_ITU_R_709_2,
                                   kCVImageBufferTransferFunction_Linear, kCVImageBufferTransferFunction_SMPTE_ST_2084_PQ,
                                   kCVImageBufferTransferFunction_ITU_R_2100_HLG};
        CVBufferSetAttachment(pb, kCVImageBufferColorPrimariesKey, primaries[s.primaries], kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(pb, kCVImageBufferTransferFunctionKey, transfers[s.transfer], kCVAttachmentMode_ShouldPropagate);
    }
    if (ycbcr)
        CVBufferSetAttachment(pb, kCVImageBufferYCbCrMatrixKey, matrix ?: kCVImageBufferYCbCrMatrix_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
    CGColorSpaceRef space = known && s.primaries == k709 && s.transfer == kSRGB ? NULL : CGColorSpaceCreateWithName(name);
    if (space)
        CVBufferSetAttachment(pb, kCVImageBufferCGColorSpaceKey, space, kCVAttachmentMode_ShouldPropagate);
    CGColorSpaceRelease(space);
}

CVPixelBufferRef
SCFinchPixelBuffer(CGImageRef image, CGFloat scale, OSType format, size_t width, size_t height, CGRect sourceRect,
                   CGRect destinationRect, BOOL scalesToFit, BOOL preservesAspectRatio, CGColorRef background,
                   CFStringRef spaceName, CFStringRef matrix, CGRect *contentRectOut)
{
    YCbCr yuv;
    BOOL ycbcr = ycbcr_format(format, &yuv);
    if (!image || !width || !height || !SCFinchHasFormat(format))
        return NULL;
    Space space = {k709, kSRGB};
    BOOL known = !spaceName || space_named(spaceName, &space);
    size_t iw = CGImageGetWidth(image), ih = CGImageGetHeight(image);
    /* the part of the image (pixels, top-left origin) */
    CGRect src = CGRectMake(0, 0, iw, ih);
    if (!CGRectIsNull(sourceRect) && !CGRectIsEmpty(sourceRect))
        src = CGRectIntersection(src, CGRectMake(sourceRect.origin.x * scale, sourceRect.origin.y * scale,
                                                 sourceRect.size.width * scale, sourceRect.size.height * scale));
    /* where it goes (pixels, top-left origin) */
    CGRect dst = CGRectMake(0, 0, width, height);
    if (!CGRectIsNull(destinationRect) && !CGRectIsEmpty(destinationRect))
        dst = destinationRect;
    CGRect place = CGRectMake(dst.origin.x, dst.origin.y, src.size.width, src.size.height);
    if (scalesToFit || src.size.width > dst.size.width || src.size.height > dst.size.height) {
        if (preservesAspectRatio) {
            double k = MIN(dst.size.width / src.size.width, dst.size.height / src.size.height);
            double w = src.size.width * k, h = src.size.height * k;
            place = CGRectMake(dst.origin.x + (dst.size.width - w) / 2, dst.origin.y + (dst.size.height - h) / 2, w, h);
        } else {
            place = dst;
        }
    }
    if (contentRectOut)
        *contentRectOut = place;

    size_t bpr = width * 4;
    uint8_t *pixels = calloc(height, bpr);
    CGColorSpaceRef drawn = CGColorSpaceCreateWithName(known ? kCGColorSpaceSRGB : spaceName);
    CGContextRef ctx = drawn ? CGBitmapContextCreate(pixels, width, height, 8, bpr, drawn,
                                                     (uint32_t)kCGImageAlphaPremultipliedFirst | (uint32_t)kCGBitmapByteOrder32Little)
                             : NULL;
    CGColorSpaceRelease(drawn);
    if (!ctx) {
        free(pixels);
        return NULL;
    }
    if (background) {
        CGContextSetFillColorWithColor(ctx, background);
        CGContextFillRect(ctx, CGRectMake(0, 0, width, height));
    } else if (ycbcr) {
        CGContextSetRGBFillColor(ctx, 0, 0, 0, 1);
        CGContextFillRect(ctx, CGRectMake(0, 0, width, height));
    }
    CGImageRef part = CGImageCreateWithImageInRect(image, src);
    CGContextSetInterpolationQuality(ctx, kCGInterpolationHigh);
    /* (bitmap contexts are bottom-up) */
    CGContextDrawImage(ctx, CGRectMake(place.origin.x, (CGFloat)height - CGRectGetMaxY(place), place.size.width, place.size.height),
                       part);
    CGImageRelease(part);
    CGContextRelease(ctx);

    CVPixelBufferRef pb = NULL;
    NSDictionary *attrs = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}};
    if (CVPixelBufferCreate(NULL, width, height, format, (CFDictionaryRef)attrs, &pb) != kCVReturnSuccess) {
        free(pixels);
        return NULL;
    }
    float linear[256];
    for (int i = 0; i < 256; i++)
        linear[i] = (float)(i <= 10 ? i / 255.0 / 12.92 : pow((i / 255.0 + 0.055) / 1.055, 2.4));
    float *table = malloc((kSteps + 1) * sizeof *table);
    for (int i = 0; i <= kSteps; i++)
        table[i] = (float)encode(space.transfer, (double)i / kSteps * i / kSteps);
    CVPixelBufferLockBaseAddress(pb, 0);
    if (ycbcr) {
        fill_ycbcr(pixels, bpr, width, height, space, linear, table, matrix, yuv, pb);
    } else {
        uint8_t *base = CVPixelBufferGetBaseAddress(pb);
        size_t obpr = CVPixelBufferGetBytesPerRow(pb);
        float *row = malloc(bpr * sizeof *row);
        for (size_t y = 0; y < height; y++) {
            uint8_t *to = base + y * obpr;
            if (format == kCVPixelFormatType_32BGRA && space.primaries == k709 && space.transfer == kSRGB) {
                memcpy(to, pixels + y * bpr, bpr);
                continue;
            }
            encode_row(pixels + y * bpr, width, space, linear, table, row);
            for (size_t x = 0; x < width; x++) {
                const float *p = row + x * 4;
                if (format == kCVPixelFormatType_64RGBAHalf) {
                    for (int c = 0; c < 4; c++)
                        ((uint16_t *)(void *)to)[x * 4 + (size_t)c] = half(p[c]);
                } else if (format == kCVPixelFormatType_32BGRA) {
                    to[x * 4] = (uint8_t)lroundf(p[2] * 255), to[x * 4 + 1] = (uint8_t)lroundf(p[1] * 255);
                    to[x * 4 + 2] = (uint8_t)lroundf(p[0] * 255), to[x * 4 + 3] = (uint8_t)lroundf(p[3] * 255);
                } else {
                    ((uint32_t *)(void *)to)[x] = (uint32_t)lroundf(p[3] * 3) << 30 | (uint32_t)lroundf(p[0] * 1023) << 20 |
                                                  (uint32_t)lroundf(p[1] * 1023) << 10 | (uint32_t)lroundf(p[2] * 1023);
                }
            }
        }
        free(row);
    }
    CVPixelBufferUnlockBaseAddress(pb, 0);
    tag(pb, spaceName, known, space, ycbcr, matrix);
    free(table);
    free(pixels);
    return pb;
}

CGImageRef
SCFinchImage(CVPixelBufferRef pb, CFStringRef spaceName)
{
    BOOL deep = CVPixelBufferGetPixelFormatType(pb) == kCVPixelFormatType_64RGBAHalf;
    CVPixelBufferLockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    size_t w = CVPixelBufferGetWidth(pb), h = CVPixelBufferGetHeight(pb), bpr = CVPixelBufferGetBytesPerRow(pb);
    CFDataRef data = CFDataCreate(NULL, CVPixelBufferGetBaseAddress(pb), (CFIndex)(bpr * h));
    CVPixelBufferUnlockBaseAddress(pb, kCVPixelBufferLock_ReadOnly);
    CGDataProviderRef prov = CGDataProviderCreateWithCFData(data);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(spaceName ?: kCGColorSpaceSRGB);
    uint32_t info = deep ? (uint32_t)kCGImageAlphaPremultipliedLast | (uint32_t)kCGBitmapFloatComponents | (uint32_t)kCGBitmapByteOrder16Little
                         : (uint32_t)kCGImageAlphaPremultipliedFirst | (uint32_t)kCGBitmapByteOrder32Little;
    CGImageRef im = CGImageCreate(w, h, deep ? 16 : 8, deep ? 64 : 32, bpr, space, info, prov, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(prov);
    CFRelease(data);
    return im;
}
