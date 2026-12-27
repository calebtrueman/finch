/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Shared pieces: CF type registration, decoded pixels to CGImage and back
 * (any CGImage layout read as floats, for thumbnails and encoders), ICC
 * profile names.
 */
#include "ImageIOInternal.h"
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string>

/* ---- CF types ------------------------------------------------------------ */

static pthread_mutex_t register_lock = PTHREAD_MUTEX_INITIALIZER;

CFTypeID
IIOTypeRegister(const IIORuntimeClass *cls, CFTypeID *slot)
{
    CFTypeID id = __atomic_load_n(slot, __ATOMIC_ACQUIRE);
    if (id)
        return id;
    pthread_mutex_lock(&register_lock);
    id = __atomic_load_n(slot, __ATOMIC_RELAXED);
    if (!id) {
        id = _CFRuntimeRegisterClass(cls);
        __atomic_store_n(slot, id, __ATOMIC_RELEASE);
    }
    pthread_mutex_unlock(&register_lock);
    return id;
}

void *
IIOTypeCreateInstance(CFTypeID type, size_t size)
{
    void *obj = (void *)_CFRuntimeCreateInstance(NULL, type, size - sizeof(IIORuntimeBase), NULL);
    if (obj)
        memset((char *)obj + sizeof(IIORuntimeBase), 0, size - sizeof(IIORuntimeBase));
    return obj;
}

CFNumberRef
IIONumberI32(int32_t v)
{
    return CFNumberCreate(NULL, kCFNumberSInt32Type, &v);
}

CFNumberRef
IIONumberF64(double v)
{
    return CFNumberCreate(NULL, kCFNumberFloat64Type, &v);
}

bool
IIOGetDouble(CFDictionaryRef d, CFStringRef key, double *out)
{
    CFTypeRef v = d ? CFDictionaryGetValue(d, key) : NULL;
    if (!v)
        return false;
    if (CFGetTypeID(v) == CFNumberGetTypeID())
        return CFNumberGetValue((CFNumberRef)v, kCFNumberDoubleType, out);
    if (CFGetTypeID(v) == CFBooleanGetTypeID()) {
        *out = CFBooleanGetValue((CFBooleanRef)v);
        return true;
    }
    if (CFGetTypeID(v) == CFStringGetTypeID()) {
        *out = CFStringGetDoubleValue((CFStringRef)v);
        return true;
    }
    return false;
}

bool
IIOGetBool(CFDictionaryRef d, CFStringRef key)
{
    double v;
    return IIOGetDouble(d, key, &v) && v != 0;
}

void
IIOAddDelay(IIODict &d, double unclamped)
{
    d.f64(kCGImagePropertyGIFDelayTime, unclamped < 0.011 ? 0.1 : unclamped);
    d.f64(kCGImagePropertyGIFUnclampedDelayTime, unclamped);
}

IIOCodec::~IIOCodec()
{
    reset();
}

void
IIOCodec::reset()
{
    for (CFDictionaryRef p : props)
        if (p)
            CFRelease(p);
    props.clear();
    for (CGMutableImageMetadataRef m : metadata)
        if (m)
            CFRelease(m);
    metadata.clear();
    ready.clear();
    orientation.clear();
    count = 0;
    if (container)
        CFRelease(container);
    container = NULL;
}

/* ---- pixels ---------------------------------------------------------------- */

static const void *
no_bytes(void *info)
{
    return NULL;
}

CGImageRef
IIOPixels::image()
{
    if (missing) {
        static const CGDataProviderDirectCallbacks none = {0, no_bytes, NULL, NULL, NULL};
        CGDataProviderRef p = CGDataProviderCreateDirect(NULL, (off_t)(bpr * h), &none);
        CGImageRef im = CGImageCreate(w, h, bpc, bpp, bpr, space, info, p, NULL, true, intent);
        CGDataProviderRelease(p);
        return im;
    }
    CFDataRef d = CFDataCreate(NULL, data.data(), (CFIndex)data.size());
    std::vector<uint8_t>().swap(data);
    CGDataProviderRef p = CGDataProviderCreateWithCFData(d);
    CFRelease(d);
    CGImageRef im = CGImageCreate(w, h, bpc, bpp, bpr, space, info, p, NULL, true, intent);
    CGDataProviderRelease(p);
    return im;
}

static double
half_to_double(uint16_t v)
{
    int e = (v >> 10) & 31, m = v & 1023;
    double f = e == 0 ? ldexp(m, -24) : e == 31 ? (m ? NAN : INFINITY) : ldexp(m + 1024, e - 25);
    return v & 0x8000 ? -f : f;
}

bool
IIOReadImage(CGImageRef im, IIOFloatImage &out)
{
    size_t w = CGImageGetWidth(im), h = CGImageGetHeight(im), bpc = CGImageGetBitsPerComponent(im),
           bpp = CGImageGetBitsPerPixel(im), bpr = CGImageGetBytesPerRow(im);
    CGColorSpaceRef cs = CGImageGetColorSpace(im);
    CGBitmapInfo info = CGImageGetBitmapInfo(im);
    if (!cs || !w || !h)
        return false;
    CGImageAlphaInfo ai = (CGImageAlphaInfo)(info & kCGBitmapAlphaInfoMask);
    uint32_t order = info & kCGBitmapByteOrderMask;
    bool fl = info & kCGBitmapFloatComponents;
    bool indexed = CGColorSpaceGetModel(cs) == kCGColorSpaceModelIndexed;
    CGColorSpaceRef base = indexed ? CGColorSpaceGetBaseColorSpace(cs) : cs;
    size_t nb = CGColorSpaceGetNumberOfComponents(base);
    size_t nc = indexed ? 1 : nb;
    std::vector<uint8_t> table;
    if (indexed) {
        table.resize(CGColorSpaceGetColorTableCount(cs) * nb);
        CGColorSpaceGetColorTable(cs, table.data());
    }
    bool has_alpha = ai == kCGImageAlphaPremultipliedLast || ai == kCGImageAlphaPremultipliedFirst ||
                     ai == kCGImageAlphaLast || ai == kCGImageAlphaFirst;
    bool premul = ai == kCGImageAlphaPremultipliedLast || ai == kCGImageAlphaPremultipliedFirst;
    bool slot = ai != kCGImageAlphaNone && ai != kCGImageAlphaOnly;
    bool first = ai == kCGImageAlphaPremultipliedFirst || ai == kCGImageAlphaFirst || ai == kCGImageAlphaNoneSkipFirst;
    size_t nslots = nc + (slot ? 1 : 0);
    bool packed = bpc == 10;  /* three components in 32 bits, and two bits before or after them */
    if (bpc != 1 && bpc != 2 && bpc != 4 && bpc != 8 && bpc != 16 && bpc != 32 && !packed)
        return false;
    if (packed ? bpp != 32 || nc != 3 : bpp < nslots * bpc)
        return false;

    CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(im));
    if (!data)
        return false;
    if ((size_t)CFDataGetLength(data) < bpr * (h - 1) + (w * bpp + 7) / 8) {
        CFRelease(data);
        return false;
    }
    const uint8_t *bytes = CFDataGetBytePtr(data);
    out.w = w, out.h = h, out.n = nb, out.alpha = has_alpha;
    out.px.assign(w * h * (nb + 1), 0);
    if (out.space)
        CGColorSpaceRelease(out.space);
    out.space = CGColorSpaceRetain(base);
    bool little = order == kCGBitmapByteOrder16Little || order == kCGBitmapByteOrder32Little;
    if (bpc == 32 && order == kCGBitmapByteOrderDefault)
        little = true;  /* host order */
    size_t pixel_bytes = bpp / 8;
    double v[8];
    for (size_t y = 0; y < h; y++) {
        const uint8_t *row = bytes + y * bpr;
        for (size_t x = 0; x < w; x++) {
            uint8_t px[16];
            if (packed) {
                memcpy(px, row + 4 * x, 4);
                uint32_t u = little ? (uint32_t)(px[0] | px[1] << 8 | px[2] << 16 | (uint32_t)px[3] << 24)
                                    : ((uint32_t)px[0] << 24 | px[1] << 16 | px[2] << 8 | px[3]);
                for (size_t k = 0; k < 3; k++)
                    v[k + (first ? 1 : 0)] = (u >> ((first ? 20 : 22) - 10 * k) & 1023) / 1023.0;
                v[first ? 0 : 3] = (first ? u >> 30 : u & 3) / 3.0;
            } else if (bpc < 8) {
                for (size_t s = 0; s < nslots; s++) {
                    size_t bit = x * bpp + s * bpc;
                    unsigned u = 0;
                    for (size_t i = 0; i < bpc; i++, bit++)
                        u = u << 1 | ((row[bit / 8] >> (7 - bit % 8)) & 1);
                    v[s] = indexed ? u : u / (double)((1u << bpc) - 1);
                }
            } else {
                memcpy(px, row + x * pixel_bytes, pixel_bytes > 16 ? 16 : pixel_bytes);
                if (bpc == 8 && little && (pixel_bytes == 2 || pixel_bytes == 4))
                    for (size_t i = 0; i < pixel_bytes / 2; i++) {
                        uint8_t t = px[i];
                        px[i] = px[pixel_bytes - 1 - i];
                        px[pixel_bytes - 1 - i] = t;
                    }
                for (size_t s = 0; s < nslots; s++) {
                    const uint8_t *c = px + s * (bpc / 8);
                    if (bpc == 8) {
                        v[s] = indexed ? c[0] : c[0] / 255.0;
                    } else if (bpc == 16) {
                        uint16_t u = little ? (uint16_t)(c[0] | c[1] << 8) : (uint16_t)(c[0] << 8 | c[1]);
                        v[s] = fl ? half_to_double(u) : indexed ? u : u / 65535.0;
                    } else {
                        uint32_t u = little ? (uint32_t)(c[0] | c[1] << 8 | c[2] << 16 | (uint32_t)c[3] << 24)
                                            : (uint32_t)((uint32_t)c[0] << 24 | c[1] << 16 | c[2] << 8 | c[3]);
                        float f;
                        memcpy(&f, &u, 4);
                        v[s] = fl ? f : u / 4294967295.0;
                    }
                }
            }
            double *o = out.at(x, y);
            double a = 1;
            size_t c0 = first && slot ? 1 : 0;
            if (has_alpha)
                a = first ? v[0] : v[nc];
            if (indexed) {
                size_t idx = (size_t)v[c0];
                for (size_t k = 0; k < nb; k++)
                    o[k] = idx * nb + k < table.size() ? table[idx * nb + k] / 255.0 : 0;
            } else {
                for (size_t k = 0; k < nb; k++) {
                    double c = v[c0 + k];
                    if (premul)
                        c = a > 0 ? c / a : 0;
                    o[k] = c > 1 && !fl ? 1 : c;
                }
            }
            o[nb] = a;
        }
    }
    CFRelease(data);
    return true;
}

/* ---- colour ------------------------------------------------------------ */

static uint32_t
be32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | p[1] << 16 | p[2] << 8 | p[3];
}

static CFStringRef copy_icc_tag_text(const uint8_t *p, size_t n, const char *sig);

/* The profile's name: Apple's localized 'dscm' tag when it has one, else 'desc'. */
CFStringRef
IIOCopyICCDescription(const uint8_t *p, size_t n)
{
    CFStringRef s = copy_icc_tag_text(p, n, "dscm");
    return s ? s : copy_icc_tag_text(p, n, "desc");
}

static CFStringRef
copy_icc_tag_text(const uint8_t *p, size_t n, const char *sig)
{
    if (n < 132)
        return NULL;
    uint32_t count = be32(p + 128);
    for (uint32_t i = 0; i < count && 132 + 12 * (i + 1) <= n; i++) {
        const uint8_t *e = p + 132 + 12 * i;
        if (memcmp(e, sig, 4))
            continue;
        uint32_t off = be32(e + 4), size = be32(e + 8);
        if (off > n || size > n - off || size < 12)
            return NULL;
        const uint8_t *t = p + off;
        if (!memcmp(t, "desc", 4)) {
            uint32_t len = be32(t + 8);
            if (len > size - 12)
                len = size - 12;
            while (len && !t[12 + len - 1])
                len--;
            return CFStringCreateWithBytes(NULL, t + 12, len, kCFStringEncodingISOLatin1, false);
        }
        if (!memcmp(t, "mluc", 4) && size >= 28) {
            uint32_t nrec = be32(t + 8), rsize = be32(t + 12);
            if (!nrec || rsize < 12)
                return NULL;
            /* prefer en-US, else the first record */
            const uint8_t *r = t + 16;
            for (uint32_t k = 0; k < nrec && 16 + (k + 1) * rsize <= size; k++)
                if (!memcmp(t + 16 + k * rsize, "enUS", 4)) {
                    r = t + 16 + k * rsize;
                    break;
                }
            uint32_t len = be32(r + 4), o = be32(r + 8);
            if (o > size || len > size - o)
                return NULL;
            while (len >= 2 && !t[o + len - 1] && !t[o + len - 2])
                len -= 2;
            return CFStringCreateWithBytes(NULL, t + o, len, kCFStringEncodingUTF16BE, false);
        }
        return NULL;
    }
    return NULL;
}

CFStringRef
IIOCopyProfileName(CGColorSpaceRef cs)
{
    if (!cs)
        return NULL;
    CFDataRef icc = CGColorSpaceCopyICCData(cs);
    if (!icc)
        return NULL;
    CFStringRef s = IIOCopyICCDescription(CFDataGetBytePtr(icc), CFDataGetLength(icc));
    CFRelease(icc);
    return s;
}

CGColorSpaceRef
IIOSpaceFromICC(const uint8_t *p, size_t n, CGColorSpaceModel want)
{
    CFDataRef d = CFDataCreate(NULL, p, (CFIndex)n);
    CGColorSpaceRef cs = CGColorSpaceCreateWithICCData(d);
    CFRelease(d);
    if (cs && CGColorSpaceGetModel(cs) != want) {
        CGColorSpaceRelease(cs);
        cs = NULL;
    }
    return cs;
}
