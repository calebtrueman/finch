/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CGStyle: an effect every drawing goes through until another is set: a
 * shadow, a focus ring, a blur or a colour matrix. A shadow is kept as the
 * graphics state's own (CGContextSetShadow's); the others are kept as styles
 * and applied where a drawing operation is bracketed (CGContext.cpp).
 *
 * A focus ring is the shape grown by the radius, rounded at corners, without
 * the shape itself but for its edge pixels, over or under the drawing or in
 * its place (the ordering).
 */
#include "CGStyleInternal.h"
#include <math.h>
#include <string.h>
#include <algorithm>

#define CG_EXTERN_C extern "C" __attribute__((visibility("default")))

static void
style_finalize(CFTypeRef cf)
{
    if (((CGStyleRef)cf)->color)
        CFRelease(((CGStyleRef)cf)->color);
}

static Boolean
style_equal(CFTypeRef x, CFTypeRef y)
{
    CGStyleRef a = (CGStyleRef)x, b = (CGStyleRef)y;
    if (a->type != b->type || (a->color != b->color && (!a->color || !b->color || !CGColorEqualToColor(a->color, b->color))))
        return false;
    switch (a->type) {
    case CG_STYLE_SHADOW: {
        const CGShadowStyle &p = a->shadow, &q = b->shadow;
        return p.elevation == q.elevation && p.azimuth == q.azimuth && p.ambient == q.ambient && p.height == q.height &&
               p.radius == q.radius && p.saturation == q.saturation;
    }
    case CG_STYLE_FOCUS_RING: {
        const CGFocusRingStyle &p = a->ring, &q = b->ring;
        return p.tint == q.tint && p.ordering == q.ordering && p.alpha == q.alpha && p.radius == q.radius &&
               p.threshold == q.threshold && CGRectEqualToRect(p.bounds, q.bounds) && p.accumulate == q.accumulate;
    }
    case CG_STYLE_BLUR: return a->blur.radius == b->blur.radius;
    case CG_STYLE_MATRIX: return std::equal(a->matrix.matrix, a->matrix.matrix + 20, b->matrix.matrix);
    }
    return true;
}

static CFHashCode
style_hash(CFTypeRef cf)
{
    return (CFHashCode)((CGStyleRef)cf)->type;
}

static const CGRuntimeClass style_class = {
    0, "CGStyle", NULL, NULL, style_finalize, style_equal, style_hash, NULL, NULL, NULL, NULL, 0,
};
static CFTypeID style_type;

CG_EXTERN_C CFTypeID
CGStyleGetTypeID(void)
{
    return CGTypeRegister(&style_class, &style_type);
}

static CGStyleRef
style_new(int type, CGColorRef color)
{
    CGStyleRef s = (CGStyleRef)CGTypeCreateInstance(CGStyleGetTypeID(), sizeof(struct CGStyle));
    s->type = type;
    s->color = color ? (CGColorRef)CFRetain(color) : NULL;
    return s;
}

CG_EXTERN_C CGStyleRef
CGStyleCreateShadow(const CGShadowStyle *style)
{
    if (!style)
        return NULL;
    /* black, as much of it as the ambient light leaves */
    CGColorSpaceRef rgb = CGColorSpaceCreateDeviceRGB();
    CGFloat comps[4] = {0, 0, 0, fmin(1, fmax(0, 1 - style->ambient))};
    CGColorRef color = CGColorCreate(rgb, comps);
    CGStyleRef s = style_new(CG_STYLE_SHADOW, color);
    s->shadow = *style;
    CFRelease(color);
    CFRelease(rgb);
    return s;
}

CG_EXTERN_C CGStyleRef
CGStyleCreateShadow2(CGSize offset, CGFloat radius, CGColorRef color)
{
    CGStyleRef s = style_new(CG_STYLE_SHADOW, color);
    /* the direction the light comes from, in degrees, and how far the shadow falls */
    s->shadow.azimuth = atan2(0 - offset.height, -offset.width) * 180 / M_PI;
    s->shadow.height = hypot(offset.width, offset.height);
    s->shadow.radius = radius;
    return s;
}

CG_EXTERN_C CGStyleRef
CGStyleCreateFocusRingWithColor(const CGFocusRingStyle *style, CGColorRef color)
{
    if (!style)
        return NULL;
    CGStyleRef s = style_new(CG_STYLE_FOCUS_RING, color);
    s->ring = *style;
    return s;
}

CG_EXTERN_C CGStyleRef
CGStyleCreateGaussianBlur(const CGGaussianBlurStyle *style)
{
    if (!style)
        return NULL;
    CGStyleRef s = style_new(CG_STYLE_BLUR, NULL);
    s->blur = *style;
    return s;
}

CG_EXTERN_C CGStyleRef
CGStyleCreateColorMatrix(const CGColorMatrixStyle *style)
{
    if (!style)
        return NULL;
    CGStyleRef s = style_new(CG_STYLE_MATRIX, NULL);
    s->matrix = *style;
    return s;
}

CG_EXTERN_C CGStyleRef CGStyleRetain(CGStyleRef s) { return s ? (CGStyleRef)CFRetain(s) : NULL; }
CG_EXTERN_C void CGStyleRelease(CGStyleRef s) { if (s) CFRelease(s); }
CG_EXTERN_C bool CGStyleEqualToStyle(CGStyleRef a, CGStyleRef b) { return a == b || (a && b && CFEqual(a, b)); }
CG_EXTERN_C int32_t CGStyleGetType(CGStyleRef s) { return s ? s->type : 0; }
CG_EXTERN_C CGColorRef CGStyleGetColor(CGStyleRef s) { return s ? s->color : NULL; }

CG_EXTERN_C const void *
CGStyleGetData(CGStyleRef s)
{
    return s ? &s->shadow : NULL;
}

CG_EXTERN_C void
CGContextSetStyle(CGContextRef c, CGStyleRef style)
{
    if (!c)
        return;
    if (style && style->type == CG_STYLE_SHADOW) {
        const CGShadowStyle &s = style->shadow;
        double a = (s.azimuth + 180.0) * M_PI / 180.0;
        CGContextSetShadowWithColor(c, CGSizeMake(s.height * cos(a), s.height * sin(a)), s.radius, style->color);
        return;
    }
    CGContextSetShadowWithColor(c, CGSizeZero, 0, NULL);
    CGContextState(c).style = style ? (CGStyleRef)CFRetain(style) : NULL;
}

/* The state's style; a shadow set by its parts is made into one when asked for. */
CGStyleRef
CGGStateCopyStyle(CGGState &g)
{
    if (g.shadow_color)
        return CGStyleCreateShadow2(g.shadow_offset, g.shadow_blur, g.shadow_color);
    return g.style ? (CGStyleRef)CFRetain(g.style) : NULL;
}

/* The ring around what `drawing` covers: an image over `bounds` (which has room for it), in device pixels. */
sk_sp<SkImage>
CGStyleMakeFocusRing(CGStyleRef style, const SkPicture *drawing, const SkIRect &bounds, float scale, SkColor4f color, sk_sp<SkColorSpace> space)
{
    const CGFocusRingStyle &ring = style->ring;
    int w = bounds.width(), h = bounds.height(), r = (int)lrint(ceil(ring.radius) * scale);
    if (w <= 0 || h <= 0 || r <= 0 || ring.threshold <= 0 || ring.accumulate > 0)
        return nullptr;
    SkBitmap shape;
    shape.allocPixels(SkImageInfo::MakeA8(w, h));
    shape.eraseColor(SK_ColorTRANSPARENT);
    SkCanvas canvas(shape);
    canvas.translate((float)-bounds.left(), (float)-bounds.top());
    drawing->playback(&canvas);
    auto at = [&](int x, int y) { return x < 0 || y < 0 || x >= w || y >= h ? 0 : (int)*shape.getAddr8(x, y); };
    /* the pixels in reach, and how much of the ring reaches them */
    struct Reach {
        int x, y;
        float weight;
    };
    std::vector<Reach> reach;
    for (int y = -r - 1; y <= r + 1; y++)
        for (int x = -r - 1; x <= r + 1; x++) {
            float weight = std::min(1.0f, (float)(r + 0.976 - hypot(x, y)));
            if (weight > 0)
                reach.push_back({x, y, weight});
        }
    std::vector<uint8_t> grown((size_t)w * (size_t)h);
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) {
            int a = at(x, y);
            if (!a)
                continue;
            /* (pixels inside reach nothing their neighbours don't) */
            if (a == 255 && at(x - 1, y) == 255 && at(x + 1, y) == 255 && at(x, y - 1) == 255 && at(x, y + 1) == 255) {
                grown[(size_t)(y * w + x)] = 255;
                continue;
            }
            for (const Reach &p : reach) {
                int px = x + p.x, py = y + p.y;
                if (px < 0 || py < 0 || px >= w || py >= h)
                    continue;
                uint8_t &out = grown[(size_t)(py * w + px)];
                out = std::max(out, (uint8_t)lround(a * p.weight));
            }
        }
    SkBitmap out;
    out.allocPixels(SkImageInfo::Make(w, h, kRGBA_F32_SkColorType, kPremul_SkAlphaType, std::move(space)));
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++) {
            int inside = 255;
            for (int k = 0; k < 9; k++)
                inside = std::min(inside, at(x + k % 3 - 1, y + k / 3 - 1));
            float a = grown[(size_t)(y * w + x)] / 255.0f * (float)(255 - inside) / 255.0f * (float)ring.alpha;
            float *p = (float *)out.getAddr(x, y);
            p[0] = color.fR * a, p[1] = color.fG * a, p[2] = color.fB * a, p[3] = a;
        }
    out.setImmutable();
    return out.asImage();
}
