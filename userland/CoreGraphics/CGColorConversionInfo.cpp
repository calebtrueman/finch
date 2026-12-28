/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CGColorConversionInfo (a conversion between colour spaces, prepared once and used on
 * buffers of pixels), CGConvertColorDataWithFormat, and what an HDR image's pixels say
 * about its headroom and average light level.
 *
 * Light is measured against reference white (CGColorSpace.cpp), as Apple's does here.
 */
#include "CGColorSpaceInternal.h"
#include "CGFinchConversionSteps.h"
#include "CGImageInternal.h"
#include "CGPixels.h"
#include <CoreGraphics/CGConvertColorDataWithFormat.h>
#include <math.h>
#include <stdarg.h>
#include <stdlib.h>
#include <vector>

static const double kReferenceWhite = 203;

/* To linear Rec. 2020 (D65, adapted to the D50 of CG's XYZ). */
static const double kXYZToRec2020[9] = {1.6472324, -0.3936125, -0.2359668, -0.6826173, 1.6476124, 0.0128103, 0.0296815, -0.0629493, 1.2538858};

static void
multiply(const double m[9], const double v[3], double out[3])
{
    for (int i = 0; i < 3; i++)
        out[i] = m[3 * i] * v[0] + m[3 * i + 1] * v[1] + m[3 * i + 2] * v[2];
}

#pragma mark - The conversion

/* Into the connection space (light, as XYZ) from a space, or out of it to one. */
struct Step {
    CGColorSpaceRef space;
    bool out;
};

struct CGColorConversionInfo {
    CGRuntimeBase base;
    std::vector<Step> *steps;
    float source, target;       /* the headrooms of a tone map, or 0 */
    CFDictionaryRef options;
};

static void
info_finalize(CFTypeRef cf)
{
    CGColorConversionInfo *i = (CGColorConversionInfo *)cf;
    for (Step &s : *i->steps)
        CGColorSpaceRelease(s.space);
    delete i->steps;
    if (i->options)
        CFRelease(i->options);
}

static Boolean
info_equal(CFTypeRef a, CFTypeRef b)
{
    const CGColorConversionInfo *x = (const CGColorConversionInfo *)a, *y = (const CGColorConversionInfo *)b;
    if (x->steps->size() != y->steps->size() || x->source != y->source || x->target != y->target)
        return false;
    if (x->options != y->options && !(x->options && y->options && CFEqual(x->options, y->options)))
        return false;
    for (size_t i = 0; i < x->steps->size(); i++)
        if ((*x->steps)[i].out != (*y->steps)[i].out || !CFEqual((*x->steps)[i].space, (*y->steps)[i].space))
            return false;
    return true;
}

static CFHashCode
info_hash(CFTypeRef cf)
{
    CFHashCode h = 0;
    for (const Step &s : *((const CGColorConversionInfo *)cf)->steps)
        h = h * 31 + CFHash(s.space);
    return h;
}

static CFStringRef
info_desc(CFTypeRef cf)
{
    const CGColorConversionInfo *i = (const CGColorConversionInfo *)cf;
    CFMutableStringRef s = CFStringCreateMutable(NULL, 0);
    CFStringAppendFormat(s, NULL, CFSTR("<CGColorConversionInfo %p> transform:<ColorSyncTransform %p> options:"), cf, i->steps);
    if (i->options)
        CFStringAppendFormat(s, NULL, CFSTR("%@"), i->options);
    else
        CFStringAppend(s, CFSTR("(null)"));
    CFStringAppend(s, CFSTR("\n"));
    return s;
}

static const CGRuntimeClass info_class = {
    0, "CGColorConversionInfo", NULL, NULL, info_finalize, info_equal, info_hash, NULL, info_desc, NULL, NULL, 0,
};
static CFTypeID info_type;

CFTypeID
CGColorConversionInfoGetTypeID(void)
{
    return CGTypeRegister(&info_class, &info_type);
}

/* A device space means whatever the device does, so nothing converts to or from one. */
static bool
convertible(CGColorSpaceRef s)
{
    return s && s->kind != CG_SPACE_DEVICE_RGB && s->kind != CG_SPACE_DEVICE_GRAY && s->kind != CG_SPACE_DEVICE_CMYK &&
           s->kind != CG_SPACE_PATTERN && s->kind != CG_SPACE_INDEXED;
}

static CGColorConversionInfo *
info_create(const std::vector<Step> &steps, CFDictionaryRef options)
{
    if (steps.empty())
        return NULL;
    for (const Step &s : steps)
        if (!convertible(s.space))
            return NULL;
    bool nothing = steps.size() % 2 == 0;
    for (size_t i = 0; nothing && i < steps.size(); i += 2)
        nothing = steps[i].out != steps[i + 1].out && CFEqual(steps[i].space, steps[i + 1].space);
    if (nothing)
        return NULL;
    CGColorConversionInfo *info =
        (CGColorConversionInfo *)CGTypeCreateInstance(CGColorConversionInfoGetTypeID(), sizeof(CGColorConversionInfo));
    info->steps = new std::vector<Step>(steps);
    for (Step &s : *info->steps)
        CGColorSpaceRetain(s.space);
    info->options = options ? CFDictionaryCreateCopy(NULL, options) : NULL;
    return info;
}

CGColorConversionInfoRef
CGColorConversionInfoCreateWithOptions(CGColorSpaceRef src, CGColorSpaceRef dst, CFDictionaryRef options)
{
    return info_create({{src, false}, {dst, true}}, options);
}

CGColorConversionInfoRef
CGColorConversionInfoCreate(CGColorSpaceRef src, CGColorSpaceRef dst)
{
    return CGColorConversionInfoCreateWithOptions(src, dst, NULL);
}

static CGColorConversionInfoRef
create_from_list(CFDictionaryRef options, CGColorSpaceRef space, CGColorConversionInfoTransformType type, va_list ap)
{
    std::vector<Step> steps;
    while (space) {
        if (type == kCGColorConversionTransformToSpace || type == kCGColorConversionTransformApplySpace)
            steps.push_back({space, true});
        if (type == kCGColorConversionTransformFromSpace || type == kCGColorConversionTransformApplySpace)
            steps.push_back({space, false});
        space = va_arg(ap, CGColorSpaceRef);
        if (!space)
            break;
        type = (CGColorConversionInfoTransformType)va_arg(ap, uint32_t);
        (void)va_arg(ap, int); /* the intent: every conversion is colorimetric */
    }
    return info_create(steps, options);
}

CGColorConversionInfoRef
CGColorConversionInfoCreateFromListWithArguments(CFDictionaryRef options, CGColorSpaceRef space, CGColorConversionInfoTransformType type,
                                                 CGColorRenderingIntent intent, va_list arguments)
{
    va_list ap;
    va_copy(ap, arguments);
    CGColorConversionInfoRef info = create_from_list(options, space, type, ap);
    va_end(ap);
    return info;
}

CGColorConversionInfoRef
CGColorConversionInfoCreateFromList(CFDictionaryRef options, CGColorSpaceRef space, CGColorConversionInfoTransformType type,
                                    CGColorRenderingIntent intent, ...)
{
    va_list ap;
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wvarargs" /* (Apple's signature: an enum as wide as an int) */
    va_start(ap, intent);
#pragma clang diagnostic pop
    CGColorConversionInfoRef info = create_from_list(options, space, type, ap);
    va_end(ap);
    return info;
}

static bool
past_white(CGColorSpaceRef s)
{
    return CGColorSpaceUsesExtendedRange(s) || CGColorSpaceIsHDR(s);
}

static CGColorConversionInfoRef
refuse(CFErrorRef *error, CGColorSpaceRef from, float source, CGColorSpaceRef to, float target, CGToneMapping method,
       CFDictionaryRef options, CFStringRef why)
{
    static const char *const names[] = {"Default", "ImageSpecificLumaScaling", "ReferenceWhiteBased", "ITURecommended", "EXRGamma", "NoToneMapping"};
    if (error) {
        CFMutableStringRef text = CFStringCreateMutable(NULL, 0);
        CFStringAppendFormat(text, NULL,
                             CFSTR("\ninvalid parameters: %@\nparameters:\n\tmethod: %s\n\tsource: %@\n\tsource headroom: %f\n\ttarget: %@\n\t"
                                   "target headroom: %f\n\toptions:\n\t\t "),
                             why, method <= kCGToneMappingNone ? names[method] : "unknown", from, source, to, target);
        if (options)
            CFStringAppendFormat(text, NULL, CFSTR("%@\n"), options);
        else
            CFStringAppend(text, CFSTR("<NULL>\n"));
        CFStringRef key = CFSTR("NSDescription");
        *error = CFErrorCreateWithUserInfoKeysAndValues(NULL, CFSTR("CGColorConversionInfoCreateForToneMapping"), -1,
                                                        (const void *const *)&key, (const void *const *)&text, 1);
        CFRelease(text);
    }
    CFRelease(why);
    return NULL;
}

/* Apple's rules, as observed: a headroom of 0 is invalid, one below 1 is 1, a space that
   stops at white has a headroom of 1, and only mapping down works. The last three methods
   take no headrooms, and without them nothing is left to map, so they always fail here. */
CGColorConversionInfoRef
CGColorConversionInfoCreateForToneMapping(CGColorSpaceRef from, float source_headroom, CGColorSpaceRef to, float target_headroom,
                                          CGToneMapping method, CFDictionaryRef options, CFErrorRef *error)
{
    if (error)
        *error = NULL;
    if (!from || !to || method > kCGToneMappingNone)
        return NULL;
    float source = fmaxf(0, source_headroom), target = fmaxf(0, target_headroom);
#define REFUSE(...) refuse(error, from, source_headroom, to, target_headroom, method, options, CFStringCreateWithFormat(NULL, NULL, __VA_ARGS__))
    if (method >= kCGToneMappingITURecommended) {
        const char *name = method == kCGToneMappingITURecommended ? "ITURecommended" : method == kCGToneMappingEXRGamma ? "EXRGamma" : "NoToneMapping";
        if (source != 0 || target != 0)
            return REFUSE(CFSTR("%s does not handle headroom; both headroom values shall be set to 0.0f"), name);
        source = target = 1;
    }
    if (source == 0 || (source > 1 && !past_white(from)))
        return REFUSE(CFSTR("source headroom = %f is invalid"), source);
    if (target == 0)
        return REFUSE(CFSTR("target headroom = %f is invalid"), target);
    if (!convertible(from) || !convertible(to))
        return NULL;
    if (CGColorSpaceGetModel(from) != kCGColorSpaceModelRGB || CGColorSpaceGetModel(to) != kCGColorSpaceModelRGB)
        return REFUSE(CFSTR(" conversion from %@ to %@ is not supported"), from, to);
    if (method == kCGToneMappingImageSpecificLumaScaling)
        return REFUSE(CFSTR("source color space does not contain luma scaling information"));
    source = fmaxf(1, source);
    target = fmaxf(1, target);
    if (source <= target)
        return REFUSE(CFSTR("cannot tone map from source headroom = %f to target headroom = %f"), source, target);
    if (target > 1 && !past_white(to))
        return REFUSE(CFSTR("incorrect target headroom %f for EDR to SDR"), target);
#undef REFUSE
    /* (from a space to itself still maps) */
    CGColorConversionInfo *info =
        (CGColorConversionInfo *)CGTypeCreateInstance(CGColorConversionInfoGetTypeID(), sizeof(CGColorConversionInfo));
    info->steps = new std::vector<Step>{{CGColorSpaceRetain(from), false}, {CGColorSpaceRetain(to), true}};
    info->options = options ? CFDictionaryCreateCopy(NULL, options) : NULL;
    info->source = source;
    info->target = target;
    return info;
}

/* The space that light goes to from step `i`, or NULL if it stays light. */
static CGColorSpaceRef
next_space(const std::vector<Step> &steps, size_t i)
{
    return i + 1 < steps.size() && steps[i + 1].out ? steps[i + 1].space : NULL;
}

/* Spaces that aren't extended have nothing outside of 0...1. `coded`: Lab's components are L/100, a/255 + 0.5 and b/255 + 0.5. */
static void
convert(const CGColorConversionInfo *info, const CGFloat *in, CGFloat *out, bool coded)
{
    const std::vector<Step> &steps = *info->steps;
    CGFloat v[CG_MAX_COMPONENTS] = {0};
    for (size_t i = 0; i < steps[0].space->n; i++)
        v[i] = in[i];
    double light[3] = {in[0], in[1], in[2]};
    bool connected = steps[0].out;
    for (size_t i = 0; i < steps.size(); i++) {
        CGColorSpaceRef space = steps[i].space;
        if (steps[i].out) {
            if (!connected)
                light[0] = v[0], light[1] = v[1], light[2] = v[2];
            CGColorSpaceFromXYZ(space, light, v);
            if (space->kind == CG_SPACE_LAB && coded)
                v[0] /= 100, v[1] = v[1] / 255 + 0.5, v[2] = v[2] / 255 + 0.5;
            connected = false;
            continue;
        }
        if (space->kind == CG_SPACE_LAB && coded)
            v[0] *= 100, v[1] = (v[1] - 0.5) * 255, v[2] = (v[2] - 0.5) * 255;
        else if (space->kind != CG_SPACE_LAB && space->kind != CG_SPACE_XYZ && !space->extended)
            for (size_t k = 0; k < space->n; k++)
                v[k] = fmin(1, fmax(0, v[k]));
        CGColorSpaceToXYZByRule(space, v, CGColorSpaceLightRule(space, next_space(steps, i), info->source > 0), light);
        connected = true;
        if (info->source) {
            double rgb[3];
            multiply(kXYZToRec2020, light, rgb);
            double gain = CGToneMapGain(fmax(rgb[0], fmax(rgb[1], rgb[2])), info->source, info->target);
            for (double &l : light)
                l *= gain;
        }
    }
    if (connected)
        out[0] = light[0], out[1] = light[1], out[2] = light[2];
    else
        for (size_t i = 0; i < steps.back().space->n; i++)
            out[i] = v[i];
}

/* What convert() does, told as data. */
size_t
CGColorConversionInfoFinchGetSteps(CGColorConversionInfoRef info, CGFinchConversionStep *steps, size_t most, float headrooms[2])
{
    size_t n = 0;
    for (size_t i = 0; i < info->steps->size(); i++) {
        const Step &s = (*info->steps)[i];
        CGColorSpaceRef cs = CGColorSpaceRetain(s.space);
        CGFinchConversionStep to = {};
        double m[9] = {1, 0, 0, 0, 1, 0, 0, 0, 1};
        to.out = s.out;
        if (!s.out)
            to.light = CGColorSpaceLightRule(cs, next_space(*info->steps, i), info->source > 0);
        switch (cs->kind) {
        case CG_SPACE_XYZ: to.kind = CGFinchStepXYZ; break;
        case CG_SPACE_LAB:
            to.kind = CGFinchStepLab;
            CGColorSpaceWhiteToD50(cs->white, s.out, m);
            for (int k = 0; k < 3; k++)
                to.white[k] = (float)cs->white[k];
            break;
        case CG_SPACE_CMYK:
            to.kind = CGFinchStepCMYK;
            CGColorSpaceRelease(cs);
            cs = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
            break;
        case CG_SPACE_MATRIX: to.kind = cs->model == kCGColorSpaceModelMonochrome ? CGFinchStepGray : CGFinchStepRGB; break;
        default: CGColorSpaceRelease(cs); return 0;
        }
        if (cs->kind == CG_SPACE_MATRIX) {
            to.extended = cs->extended;
            to.curve = cs->trc[0].kind == CG_TF_PQ ? CGFinchCurvePQ : cs->trc[0].kind == CG_TF_HLG ? CGFinchCurveHLG : CGFinchCurveParametric;
            for (int c = 0; c < 3; c++) {
                const CGTransferFn &t = cs->trc[to.kind == CGFinchStepGray ? 0 : c];
                const double all[7] = {t.g, t.a, t.b, t.c, t.d, t.e, t.f};
                for (int k = 0; k < 7; k++)
                    to.curves[c][k] = (float)all[k];
            }
            if (to.kind != CGFinchStepGray)
                memcpy(m, s.out ? cs->fromXYZ : cs->toXYZ, sizeof m);
        }
        for (int k = 0; k < 9; k++)
            to.matrix[k] = (float)m[k];
        if (n < most)
            steps[n] = to;
        n++;
        CGColorSpaceRelease(cs);
    }
    headrooms[0] = info->source, headrooms[1] = info->target;
    return n;
}

#pragma mark - Buffers of pixels

struct Buffer {
    CGPixelLayout layout;
    uint8_t *data;
    const CGFloat *decode;
};

/* The layouts that can be converted: whole pixels of 8, 16 (integer or half) or 32 (float)
   bits a component, the wider ones with their byte order given. */
static bool
make_buffer(Buffer *b, void *data, size_t width, size_t components, size_t bpc, size_t bpp, size_t bpr, CGBitmapInfo info, const CGFloat *decode)
{
    b->layout = CGPixelLayout::make(bpc, bpp, bpr, components, info);
    b->data = (uint8_t *)data;
    b->decode = decode;
    const CGPixelLayout &l = b->layout;
    if (!data || l.alpha == kCGImageAlphaOnly || l.alpha > kCGImageAlphaOnly)
        return false;
    if (bpp != bpc * (components + (l.has_slot() ? 1 : 0)) || bpr < width * bpp / 8)
        return false;
    bool order16 = l.order == kCGBitmapByteOrder16Little || l.order == kCGBitmapByteOrder16Big;
    bool order32 = l.order == kCGBitmapByteOrder32Little || l.order == kCGBitmapByteOrder32Big;
    switch (bpc) {
    case 8: return !l.fl && (l.order == kCGBitmapByteOrderDefault || (order32 && bpp == 32));
    case 16: return order16;
    case 32: return order32 && l.fl;
    default: return false;
    }
}

/* `skipped`: what the unused slot of a layout without alpha is given. `flatten`: colours
   for a layout without a slot at all go over black. `copy`: components pass unconverted. */
template <typename Convert>
static void
convert_buffers(size_t width, size_t height, const Buffer &dst, const Buffer &src, double skipped, bool flatten, bool copy, Convert convert)
{
    const CGPixelLayout &s = src.layout, &d = dst.layout;
    CGFloat last[CG_MAX_COMPONENTS], in[CG_MAX_COMPONENTS] = {0}, out[CG_MAX_COMPONENTS] = {0};
    bool have = false;
    bool premultiplied = copy && s.premultiplied() && d.premultiplied();
    for (size_t y = 0; y < height; y++) {
        const uint8_t *from = src.data + y * s.bpr;
        uint8_t *to = dst.data + y * d.bpr;
        for (size_t x = 0; x < width; x++) {
            double alpha = s.has_alpha() ? s.get(from, x, s.ncomp) : 1;
            for (size_t k = 0; k < s.ncomp; k++) {
                double v = s.get(from, x, k);
                if (s.premultiplied() && !premultiplied)
                    v = alpha > 0 ? v / alpha : 0;
                if (!s.fl)
                    v = fmin(1, v);
                if (src.decode)
                    v = src.decode[2 * k] + v * (src.decode[2 * k + 1] - src.decode[2 * k]);
                in[k] = v;
            }
            /* (neighbours are often the same colour) */
            if (!have || memcmp(in, last, s.ncomp * sizeof(CGFloat))) {
                convert(in, out);
                memcpy(last, in, s.ncomp * sizeof(CGFloat));
                have = true;
            }
            for (size_t k = 0; k < d.ncomp; k++) {
                double v = out[k];
                if (dst.decode)
                    v = dst.decode[2 * k] + v * (dst.decode[2 * k + 1] - dst.decode[2 * k]);
                d.set(to, x, k, (d.premultiplied() && !premultiplied) || (flatten && !d.has_slot()) ? v * alpha : v);
            }
            if (d.has_slot())
                d.set(to, x, d.ncomp, d.has_alpha() ? alpha : skipped);
        }
    }
}

bool
CGColorConversionInfoConvertData(CGColorConversionInfoRef info, size_t width, size_t height, void *dst_data, CGColorBufferFormat dst_format,
                                 const void *src_data, CGColorBufferFormat src_format, CFDictionaryRef options)
{
    if (!info || dst_format.version || src_format.version)
        return false;
    /* (a list may begin or end in the connection space) */
    const Step &first = info->steps->front(), &last = info->steps->back();
    Buffer dst, src;
    if (!make_buffer(&dst, dst_data, width, last.out ? last.space->n : 3, dst_format.bitsPerComponent, dst_format.bitsPerPixel,
                     dst_format.bytesPerRow, dst_format.bitmapInfo, NULL) ||
        !make_buffer(&src, (void *)src_data, width, first.out ? 3 : first.space->n, src_format.bitsPerComponent, src_format.bitsPerPixel,
                     src_format.bytesPerRow, src_format.bitmapInfo, NULL))
        return false;
    convert_buffers(width, height, dst, src, 0, false, false, [info](const CGFloat *in, CGFloat *out) { convert(info, in, out, true); });
    return true;
}

static bool
data_buffer(Buffer *b, void *data, size_t width, const CGColorDataFormat &f)
{
    if (!f.colorspace_info || CFGetTypeID(f.colorspace_info) != CGColorSpaceGetTypeID())
        return false;
    size_t n = CGColorSpaceGetNumberOfComponents((CGColorSpaceRef)f.colorspace_info);
    CGImageAlphaInfo a = (CGImageAlphaInfo)(f.bitmap_info & kCGBitmapAlphaInfoMask);
    return make_buffer(b, data, width, n, f.bits_per_component, f.bits_per_component * (n + (a == kCGImageAlphaNone ? 0 : 1)), f.bytes_per_row,
                       f.bitmap_info, f.decode);
}

/* As above for spaces given with the buffers: device spaces are taken as they are. */
bool
CGConvertColorDataWithFormat(size_t width, size_t height, void *dst_data, CGColorDataFormat dst_format, void *src_data,
                             CGColorDataFormat src_format, CFDictionaryRef options)
{
    Buffer dst, src;
    if (!data_buffer(&dst, dst_data, width, dst_format) || !data_buffer(&src, src_data, width, src_format))
        return false;
    CGColorSpaceRef from = (CGColorSpaceRef)src_format.colorspace_info, to = (CGColorSpaceRef)dst_format.colorspace_info;
    CGColorConversionInfoRef info = CGColorConversionInfoCreate(from, to);
    size_t n = to->n;
    bool same = !info && (CFEqual(from, to) || from->n == n);
    bool copy = same && !src_format.decode && !dst_format.decode;
    convert_buffers(width, height, dst, src, 1, true, copy, [=](const CGFloat *in, CGFloat *out) {
        if (info)
            convert(info, in, out, false);
        else if (same)
            memcpy(out, in, n * sizeof(CGFloat));
        else
            CGColorSpaceConvertComponents(from, in, to, out);
    });
    if (info)
        CFRelease(info);
    return true;
}

#pragma mark - HDR statistics

/* The brightest component (in linear Rec. 2020, against reference white) of the brightest
   pixel, and the pixels' mean of it in whole nits, at least one; 0 for images that aren't RGB. */
static bool
light_levels(CGImageRef im, float *headroom, float *average)
{
    *headroom = *average = 0;
    if (!im || im->is_mask || !im->space || CGColorSpaceGetModel(im->space) != kCGColorSpaceModelRGB)
        return false;
    CFDataRef data = CGImageCopyBytes(im);
    if (!data || (size_t)CFDataGetLength(data) < im->bpr * (im->height - 1) + (im->width * im->bpp + 7) / 8) {
        if (data)
            CFRelease(data);
        return false;
    }
    CGPixelLayout l = CGPixelLayout::make(im->bpc, im->bpp, im->bpr, im->space->n, im->info);
    double top = 0, sum = 0, level = 0;
    CGFloat last[4] = {NAN}, v[4];
    for (size_t y = 0; y < im->height; y++) {
        const uint8_t *row = CFDataGetBytePtr(data) + y * im->bpr;
        for (size_t x = 0; x < im->width; x++) {
            for (size_t k = 0; k < 3; k++) {
                v[k] = l.get(row, x, k);
                if (im->decode)
                    v[k] = im->decode[2 * k] + v[k] * (im->decode[2 * k + 1] - im->decode[2 * k]);
            }
            if (v[0] != last[0] || v[1] != last[1] || v[2] != last[2]) {
                double xyz[3], rgb[3];
                CGColorSpaceToXYZ(im->space, v, xyz);
                multiply(kXYZToRec2020, xyz, rgb);
                level = fmax(0, fmax(rgb[0], fmax(rgb[1], rgb[2])));
                last[0] = v[0], last[1] = v[1], last[2] = v[2];
            }
            top = fmax(top, level);
            sum += level;
        }
    }
    CFRelease(data);
    *headroom = (float)top;
    double nits = fmax(1, round(sum / ((double)im->width * (double)im->height) * kReferenceWhite));
    *average = (float)(nits / kReferenceWhite);
    return true;
}

float
CGImageCalculateContentHeadroom(CGImageRef im)
{
    float headroom, average;
    light_levels(im, &headroom, &average);
    return headroom;
}

float
CGImageCalculateContentAverageLightLevel(CGImageRef im)
{
    float headroom, average;
    light_levels(im, &headroom, &average);
    return average;
}

float CGImageGetContentAverageLightLevel(CGImageRef im) { return im ? im->average_light : 0; }

CG_PRIVATE struct CGImage *image_clone(CGImageRef im);

/* (kept in 16 bits of whole nits, as Apple's: a negative level wraps) */
CGImageRef
CGImageCreateCopyWithContentAverageLightLevel(CGImageRef im, float avll)
{
    if (!im || !im->space || CGColorSpaceGetModel(im->space) != kCGColorSpaceModelRGB)
        return NULL;
    struct CGImage *c = image_clone(im);
    if (c)
        c->average_light = (float)((uint16_t)(int32_t)fmax(-65536, fmin(65535, round(avll * kReferenceWhite))) / kReferenceWhite);
    return c;
}

CGImageRef
CGImageCreateCopyWithCalculatedHDRStats(CGImageRef im)
{
    float headroom, average;
    if (!light_levels(im, &headroom, &average))
        return NULL;
    struct CGImage *c = image_clone(im);
    if (c) {
        c->headroom = !past_white(im->space) ? 1 : headroom >= 1 ? headroom : 0;
        c->average_light = average;
    }
    return c;
}

CGImageRef
CGImageCreateWithContentHeadroom(float headroom, size_t width, size_t height, size_t bitsPerComponent, size_t bitsPerPixel, size_t bytesPerRow,
                                 CGColorSpaceRef space, CGBitmapInfo bitmapInfo, CGDataProviderRef provider, const CGFloat *decode,
                                 bool shouldInterpolate, CGColorRenderingIntent intent)
{
    if (!space || !past_white(space) || (headroom != 0 && !(headroom >= 1)))
        return NULL;
    CGImageRef im = CGImageCreate(width, height, bitsPerComponent, bitsPerPixel, bytesPerRow, space, bitmapInfo, provider, decode,
                                  shouldInterpolate, intent);
    if (im && CGColorSpaceGetModel(space) == kCGColorSpaceModelRGB)
        ((struct CGImage *)im)->headroom = headroom;
    return im;
}
