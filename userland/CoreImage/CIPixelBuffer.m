/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Images from CoreVideo's pixel buffers and IOSurfaces, and rendering into them. A
 * buffer's colours are what its attachments say (sRGB without any); Y'CbCr goes
 * through its own matrix. BGRA, ARGB, half floats, 8-bit 4:2:0 in
 * two planes, 4:2:2 (2vuy) and gray are known; others give no image, and PQ and HLG
 * are open.
 */
#import "CoreImage_Finch.h"
#import <CoreVideo/CoreVideo.h>
#import <IOSurface/IOSurface.h>

enum { kCurveSRGB, kCurve709, kCurve22, kCurveLinear };

typedef struct {
    int curve;
    BOOL convert;               /* other primaries than sRGB's */
    float toWorking[9], fromWorking[9];
    float kr, kb;               /* the matrix's weights */
} BufferColors;

static float
linear_from(int curve, float v)
{
    switch (curve) {
    case kCurve709: return copysignf(powf(fabsf(v), 1.961f), v);    /* what CoreMedia's 709 decodes with */
    case kCurve22: return copysignf(powf(fabsf(v), 2.2f), v);
    case kCurveLinear: return v;
    default: return ci_linear_from_srgb(v);
    }
}

static float
encoded_from(int curve, float v)
{
    switch (curve) {
    case kCurve709: return copysignf(powf(fabsf(v), 1 / 1.961f), v);
    case kCurve22: return copysignf(powf(fabsf(v), 1 / 2.2f), v);
    case kCurveLinear: return v;
    default: return ci_srgb_from_linear(v);
    }
}

static void
invert(const double m[9], double out[9])
{
    double d = m[0] * (m[4] * m[8] - m[5] * m[7]) - m[1] * (m[3] * m[8] - m[5] * m[6]) + m[2] * (m[3] * m[7] - m[4] * m[6]);
    for (int r = 0; r < 3; r++)
        for (int c = 0; c < 3; c++) {
            int a = (c + 1) % 3, b = (c + 2) % 3, e = (r + 1) % 3, f = (r + 2) % 3;
            out[r * 3 + c] = (m[a * 3 + e] * m[b * 3 + f] - m[a * 3 + f] * m[b * 3 + e]) / d;
        }
}

static void
multiply(const double a[9], const double b[9], double out[9])
{
    for (int r = 0; r < 3; r++)
        for (int c = 0; c < 3; c++)
            out[r * 3 + c] = a[r * 3] * b[c] + a[r * 3 + 1] * b[3 + c] + a[r * 3 + 2] * b[6 + c];
}

/* Primaries (red, green and blue x and y, D65 white) to XYZ. */
static void
xyz_from(const double p[6], double out[9])
{
    double m[9], inverse[9], white[3] = {0.3127 / 0.3290, 1, (1 - 0.3127 - 0.3290) / 0.3290};
    for (int c = 0; c < 3; c++) {
        m[c] = p[c * 2] / p[c * 2 + 1];
        m[3 + c] = 1;
        m[6 + c] = (1 - p[c * 2] - p[c * 2 + 1]) / p[c * 2 + 1];
    }
    invert(m, inverse);
    for (int c = 0; c < 3; c++) {
        double s = inverse[c * 3] * white[0] + inverse[c * 3 + 1] * white[1] + inverse[c * 3 + 2] * white[2];
        for (int r = 0; r < 3; r++)
            out[r * 3 + c] = m[r * 3 + c] * s;
    }
}

static BOOL
attachment_is(CVPixelBufferRef buffer, CFStringRef key, CFStringRef value)
{
    CFTypeRef v = CVBufferCopyAttachment(buffer, key, NULL);
    BOOL same = v && CFEqual(v, value);
    if (v)
        CFRelease(v);
    return same;
}

static void
apply(const float m[9], float *c)
{
    float r = c[0], g = c[1], b = c[2];
    for (int i = 0; i < 3; i++)
        c[i] = m[i * 3] * r + m[i * 3 + 1] * g + m[i * 3 + 2] * b;
}

static BufferColors
colors_of(CVPixelBufferRef buffer, CGColorSpaceRef space, BOOL given)
{
    BufferColors out = {.curve = kCurveSRGB, .kr = 0.2126f, .kb = 0.0722f};
    if (attachment_is(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_601_4))
        out.kr = 0.299f, out.kb = 0.114f;
    else if (attachment_is(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_SMPTE_240M_1995))
        out.kr = 0.212f, out.kb = 0.087f;
    else if (attachment_is(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_2020))
        out.kr = 0.2627f, out.kb = 0.0593f;
    else if (!attachment_is(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_709_2)) {
        OSType format = CVPixelBufferGetPixelFormatType(buffer);
        if (format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange || format == kCVPixelFormatType_422YpCbCr8)
            out.kr = 0.299f, out.kb = 0.114f;       /* what macOS takes these for without a matrix */
    }
    if (given) {
        out.curve = ci_space_is_linear(space) ? kCurveLinear : kCurveSRGB;
        return out;
    }
    CFStringRef key = kCVImageBufferTransferFunctionKey;
    if (attachment_is(buffer, key, kCVImageBufferTransferFunction_ITU_R_709_2) ||
        attachment_is(buffer, key, kCVImageBufferTransferFunction_ITU_R_2020) ||
        attachment_is(buffer, key, kCVImageBufferTransferFunction_SMPTE_240M_1995))
        out.curve = kCurve709;
    else if (attachment_is(buffer, key, kCVImageBufferTransferFunction_UseGamma))
        out.curve = kCurve22;
    else if (attachment_is(buffer, key, kCVImageBufferTransferFunction_Linear))
        out.curve = kCurveLinear;
    static const double srgb[6] = {0.64, 0.33, 0.30, 0.60, 0.15, 0.06}, smpteC[6] = {0.630, 0.340, 0.310, 0.595, 0.155, 0.070},
                        ebu[6] = {0.64, 0.33, 0.29, 0.60, 0.15, 0.06}, p3[6] = {0.680, 0.320, 0.265, 0.690, 0.150, 0.060},
                        bt2020[6] = {0.708, 0.292, 0.170, 0.797, 0.131, 0.046};
    const double *primaries = NULL;
    key = kCVImageBufferColorPrimariesKey;
    if (attachment_is(buffer, key, kCVImageBufferColorPrimaries_SMPTE_C))
        primaries = smpteC;
    else if (attachment_is(buffer, key, kCVImageBufferColorPrimaries_EBU_3213))
        primaries = ebu;
    else if (attachment_is(buffer, key, kCVImageBufferColorPrimaries_P3_D65))
        primaries = p3;
    else if (attachment_is(buffer, key, kCVImageBufferColorPrimaries_ITU_R_2020))
        primaries = bt2020;
    if (primaries) {
        double a[9], b[9], inverse[9], m[9];
        xyz_from(primaries, a);
        xyz_from(srgb, b);
        invert(b, inverse);
        multiply(inverse, a, m);
        invert(m, inverse);
        for (int i = 0; i < 9; i++) {
            out.toWorking[i] = (float)m[i];
            out.fromWorking[i] = (float)inverse[i];
        }
        out.convert = YES;
    }
    return out;
}

static BOOL
is_ycbcr(OSType format)
{
    return format == kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange || format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange ||
           format == kCVPixelFormatType_422YpCbCr8;
}

BOOL
ci_buffer_is_known(CVPixelBufferRef buffer)
{
    OSType format = buffer ? CVPixelBufferGetPixelFormatType(buffer) : 0;
    return format == kCVPixelFormatType_32BGRA || format == kCVPixelFormatType_32ARGB || format == kCVPixelFormatType_64RGBAHalf ||
           format == kCVPixelFormatType_OneComponent8 || is_ycbcr(format);
}

BOOL
ci_buffer_is_opaque(CVPixelBufferRef buffer)
{
    OSType format = CVPixelBufferGetPixelFormatType(buffer);
    return format == kCVPixelFormatType_OneComponent8 || is_ycbcr(format);
}

CGColorSpaceRef
ci_buffer_copy_space(CVPixelBufferRef buffer)
{
    if (CVPixelBufferGetPixelFormatType(buffer) == kCVPixelFormatType_OneComponent8)
        return CGColorSpaceCreateWithName(kCGColorSpaceGenericGrayGamma2_2);
    BufferColors colors = colors_of(buffer, NULL, NO);
    if (!colors.convert && colors.curve == kCurve709)
        return CGColorSpaceCreateWithName(kCGColorSpaceCoreMedia709);
    if (!colors.convert && colors.curve == kCurveSRGB)
        return CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    if (!colors.convert && colors.curve == kCurveLinear)
        return CGColorSpaceCreateWithName(kCGColorSpaceLinearSRGB);
    CFDictionaryRef attachments = CVBufferCopyAttachments(buffer, kCVAttachmentMode_ShouldPropagate);
    CGColorSpaceRef space = attachments ? CVImageBufferCreateColorSpaceFromAttachments(attachments) : NULL;
    if (attachments)
        CFRelease(attachments);
    return space;
}

typedef struct {
    OSType format;
    uint8_t *base[2];
    size_t row[2], width, height;
} BufferView;

static BufferView
view_of(CVPixelBufferRef buffer)
{
    BufferView v = {.format = CVPixelBufferGetPixelFormatType(buffer), .width = CVPixelBufferGetWidth(buffer),
                    .height = CVPixelBufferGetHeight(buffer)};
    if (CVPixelBufferIsPlanar(buffer))
        for (size_t i = 0; i < 2; i++) {
            v.base[i] = CVPixelBufferGetBaseAddressOfPlane(buffer, i);
            v.row[i] = CVPixelBufferGetBytesPerRowOfPlane(buffer, i);
        }
    else {
        v.base[0] = CVPixelBufferGetBaseAddress(buffer);
        v.row[0] = CVPixelBufferGetBytesPerRow(buffer);
    }
    return v;
}

static float
chroma_at(const BufferView *v, size_t x, size_t y, int which)
{
    size_t cx = x / 2, nx = MIN(cx + (x & 1), (v->width + 1) / 2 - 1);
    if (v->format == kCVPixelFormatType_422YpCbCr8) {
        const uint8_t *row = v->base[0] + y * v->row[0];
        return (row[cx * 4 + which * 2] + row[nx * 4 + which * 2]) / 2.0f;
    }
    /* sited on the left pixels, between the rows */
    size_t rows = (v->height + 1) / 2, cy = y / 2, ny = y & 1 ? MIN(cy + 1, rows - 1) : cy ? cy - 1 : 0;
    const uint8_t *near = v->base[1] + cy * v->row[1], *far = v->base[1] + ny * v->row[1];
    return ((near[cx * 2 + which] + near[nx * 2 + which]) * 3 + far[cx * 2 + which] + far[nx * 2 + which]) / 8.0f;
}

CIBuf
ci_buffer_render(CVPixelBufferRef buffer, CGRect r, CGColorSpaceRef space, BOOL given)
{
    CIBuf b = ci_buf_alloc(r);
    if (!b.w || !b.h || CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly))
        return b;
    BufferView v = view_of(buffer);
    BufferColors colors = colors_of(buffer, space, given);
    BOOL full = v.format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, coded = is_ycbcr(v.format);
    float kg = 1 - colors.kr - colors.kb;
    float table[256];
    for (int i = 0; i < 256; i++)
        table[i] = v.format == kCVPixelFormatType_OneComponent8 ? powf(i / 255.0f, 2.2f) : linear_from(colors.curve, i / 255.0f);
    for (size_t j = 0; j < b.h; j++) {
        size_t y = v.height - 1 - ((size_t)r.origin.y + j);
        const uint8_t *row = v.base[0] + y * v.row[0];
        for (size_t i = 0; i < b.w; i++) {
            size_t x = (size_t)r.origin.x + i;
            float *p = ci_buf_at(b, i, j), a = 1;
            if (coded) {
                float luma = v.format == kCVPixelFormatType_422YpCbCr8 ? row[x * 2 + 1] : row[x];
                float cb = chroma_at(&v, x, y, 0) - 128, cr = chroma_at(&v, x, y, 1) - 128;
                luma = full ? luma / 255 : (luma - 16) / 219;
                cb /= full ? 255 : 224;
                cr /= full ? 255 : 224;
                p[0] = luma + 2 * (1 - colors.kr) * cr;
                p[2] = luma + 2 * (1 - colors.kb) * cb;
                p[1] = (luma - colors.kr * p[0] - colors.kb * p[2]) / kg;
                for (int c = 0; c < 3; c++)
                    p[c] = linear_from(colors.curve, MAX(0, MIN(1, p[c])));
            } else if (v.format == kCVPixelFormatType_OneComponent8) {
                p[0] = p[1] = p[2] = table[row[x]];
            } else if (v.format == kCVPixelFormatType_64RGBAHalf) {
                const _Float16 *s = (const _Float16 *)(row + x * 8);
                a = s[3];
                for (int c = 0; c < 3; c++)
                    p[c] = a > 0 ? linear_from(colors.curve, s[c] / a) : 0;
            } else {
                const uint8_t *s = row + x * 4;
                BOOL bgra = v.format == kCVPixelFormatType_32BGRA;
                uint8_t alpha = s[bgra ? 3 : 0], color[3] = {s[bgra ? 2 : 1], s[bgra ? 1 : 2], s[bgra ? 0 : 3]};
                a = alpha / 255.0f;
                for (int c = 0; c < 3; c++)
                    p[c] = alpha == 255 ? table[color[c]] : alpha ? linear_from(colors.curve, colors.convert ? MIN(1, color[c] / 255.0f / a) : color[c] / 255.0f / a) : 0;
            }
            if (colors.convert)
                apply(colors.toWorking, p);
            for (int c = 0; c < 3; c++)
                p[c] *= a;
            p[3] = a;
        }
    }
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    return b;
}

static uint8_t
to8(float v)
{
    return (uint8_t)floorf(MAX(0, MIN(1, v)) * 255 + 0.5f);
}

static uint8_t
code(float v, float scale, float offset)
{
    return (uint8_t)MAX(0, MIN(255, floorf(v * scale + offset + 0.5f)));
}

/* The part of an image in bounds, at its own place in a buffer; what's outside it, or the image, stays. */
BOOL
ci_buffer_write(CIImage *image, CVPixelBufferRef buffer, CGRect bounds, CGColorSpaceRef space, BOOL given)
{
    if (!image || !ci_buffer_is_known(buffer))
        return NO;
    CGRect r = CGRectIntersection(CGRectIntegral(bounds), CGRectMake(0, 0, CVPixelBufferGetWidth(buffer), CVPixelBufferGetHeight(buffer)));
    r = CGRectIntersection(r, CGRectIntegral(image.extent));
    if (CGRectIsEmpty(r))
        return YES;
    CIBuf b = ci_render(image, r);
    if (CVPixelBufferLockBaseAddress(buffer, 0)) {
        ci_buf_free(b);
        return NO;
    }
    BufferView v = view_of(buffer);
    BufferColors colors = colors_of(buffer, space, given);
    BOOL full = v.format == kCVPixelFormatType_420YpCbCr8BiPlanarFullRange, coded = is_ycbcr(v.format);
    for (size_t j = 0; j < b.h; j++) {
        size_t y = v.height - 1 - ((size_t)r.origin.y + j);
        uint8_t *row = v.base[0] + y * v.row[0];
        for (size_t i = 0; i < b.w; i++) {
            size_t x = (size_t)r.origin.x + i;
            float *p = ci_buf_at(b, i, j), a = (float)(_Float16)p[3], c[3];
            for (int k = 0; k < 3; k++)
                c[k] = a > 0 ? (float)(_Float16)p[k] / a : 0;
            if (v.format == kCVPixelFormatType_OneComponent8) {
                row[x] = to8(encoded_from(kCurve22, 0.2126f * c[0] + 0.7152f * c[1] + 0.0722f * c[2]) * a);
                continue;
            }
            if (colors.convert)
                apply(colors.fromWorking, c);
            BOOL half = v.format == kCVPixelFormatType_64RGBAHalf;
            for (int k = 0; k < 3; k++) {
                float e = encoded_from(colors.curve, c[k]);
                c[k] = (coded ? MAX(0, MIN(1, e)) : e) * a;     /* (the product is clamped as it's written) */
            }
            if (half) {
                _Float16 *o = (_Float16 *)(row + x * 8);
                o[0] = c[0], o[1] = c[1], o[2] = c[2], o[3] = a;
            } else if (v.format == kCVPixelFormatType_32BGRA) {
                uint8_t *o = row + x * 4;
                o[0] = to8(c[2]), o[1] = to8(c[1]), o[2] = to8(c[0]), o[3] = to8(a);
            } else if (v.format == kCVPixelFormatType_32ARGB) {
                uint8_t *o = row + x * 4;
                o[0] = to8(a), o[1] = to8(c[0]), o[2] = to8(c[1]), o[3] = to8(c[2]);
            } else {
                float luma = colors.kr * c[0] + (1 - colors.kr - colors.kb) * c[1] + colors.kb * c[2];
                row[v.format == kCVPixelFormatType_422YpCbCr8 ? x * 2 + 1 : x] = full ? code(luma, 255, 0) : code(luma, 219, 16);
                p[0] = (c[2] - luma) / (2 * (1 - colors.kb));       /* the chroma, for below */
                p[1] = (c[0] - luma) / (2 * (1 - colors.kr));
            }
        }
    }
    if (coded) {
        BOOL packed = v.format == kCVPixelFormatType_422YpCbCr8;
        size_t left = (size_t)r.origin.x, top = v.height - (size_t)CGRectGetMaxY(r), high = packed ? 1 : 2;
        for (size_t cy = top / high; cy * high < top + b.h; cy++)
            for (size_t cx = left / 2; cx * 2 < left + b.w; cx++) {
                float sum[2] = {0, 0};
                int n = 0;
                for (size_t y = cy * high; y < (cy + 1) * high; y++)
                    for (size_t x = cx * 2; x < cx * 2 + 2; x++)
                        if (y >= top && y < top + b.h && x >= left && x < left + b.w) {
                            const float *p = ci_buf_at(b, x - left, b.h - 1 - (y - top));
                            sum[0] += p[0], sum[1] += p[1], n++;
                        }
                for (int k = 0; k < 2 && n; k++) {
                    uint8_t *o = packed ? v.base[0] + cy * v.row[0] + cx * 4 + k * 2 : v.base[1] + cy * v.row[1] + cx * 2 + k;
                    *o = code(sum[k] / n, full ? 255 : 224, 128);
                }
            }
    }
    CVPixelBufferUnlockBaseAddress(buffer, 0);
    ci_buf_free(b);
    return YES;
}
