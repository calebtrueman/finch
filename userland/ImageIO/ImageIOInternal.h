/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Finch ImageIO internals: CF runtime registration (ImageIO's types are CF
 * types, as on macOS), property-dictionary helpers, the decoded-pixel buffer
 * that becomes a CGImage, and the per-format codec interface.
 */
#ifndef IIO_INTERNAL_H
#define IIO_INTERNAL_H

#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <ImageIO/ImageIO.h>
#include <stdint.h>
#include <string.h>

#ifdef __cplusplus
#include <memory>
#include <string>
#include <vector>
#endif

#define IIO_PRIVATE __attribute__((visibility("hidden")))

#ifdef __cplusplus
extern "C" {
#endif

/* Finch's CoreFoundation's runtime (swift-corelibs CFRuntime.h layout). */
typedef struct {
    uintptr_t cfisa;
    uint64_t cfinfoa;
} IIORuntimeBase;

typedef struct {
    CFIndex version;
    const char *className;
    void (*init)(CFTypeRef cf);
    CFTypeRef (*copy)(CFAllocatorRef allocator, CFTypeRef cf);
    void (*finalize)(CFTypeRef cf);
    Boolean (*equal)(CFTypeRef cf1, CFTypeRef cf2);
    CFHashCode (*hash)(CFTypeRef cf);
    CFStringRef (*copyFormattingDesc)(CFTypeRef cf, CFDictionaryRef formatOptions);
    CFStringRef (*copyDebugDesc)(CFTypeRef cf);
    void (*reclaim)(CFTypeRef cf);
    uint32_t (*refcount)(intptr_t op, CFTypeRef cf);
    uintptr_t requiredAlignment;
} IIORuntimeClass;

CFTypeID _CFRuntimeRegisterClass(const IIORuntimeClass *cls);
CFTypeRef _CFRuntimeCreateInstance(CFAllocatorRef allocator, CFTypeID typeID, CFIndex extraBytes,
                                   unsigned char *category);

IIO_PRIVATE CFTypeID IIOTypeRegister(const IIORuntimeClass *cls, CFTypeID *slot);
IIO_PRIVATE void *IIOTypeCreateInstance(CFTypeID type, size_t size);

#ifdef __cplusplus
}

/* ---- dictionaries, with the CFNumber types Apple's carry ---------------- */

struct IIODict {
    CFMutableDictionaryRef d;
    IIODict() : d(CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks)) {}
    ~IIODict() { if (d) CFRelease(d); }
    IIODict(const IIODict &) = delete;
    IIODict &operator=(const IIODict &) = delete;
    void set(CFStringRef k, CFTypeRef v) { if (v) { CFDictionarySetValue(d, k, v); CFRelease(v); } }
    void i32(CFStringRef k, int32_t v) { set(k, CFNumberCreate(NULL, kCFNumberSInt32Type, &v)); }
    void i64(CFStringRef k, int64_t v) { set(k, CFNumberCreate(NULL, kCFNumberSInt64Type, &v)); }
    void f32(CFStringRef k, float v) { set(k, CFNumberCreate(NULL, kCFNumberFloat32Type, &v)); }
    void f64(CFStringRef k, double v) { set(k, CFNumberCreate(NULL, kCFNumberFloat64Type, &v)); }
    void b(CFStringRef k, bool v) { CFDictionarySetValue(d, k, v ? kCFBooleanTrue : kCFBooleanFalse); }
    void str(CFStringRef k, const char *s, size_t n, CFStringEncoding enc = kCFStringEncodingUTF8)
    {
        CFStringRef v = CFStringCreateWithBytes(NULL, (const UInt8 *)s, (CFIndex)n, enc, false);
        if (!v)
            v = CFStringCreateWithBytes(NULL, (const UInt8 *)s, (CFIndex)n, kCFStringEncodingISOLatin1, false);
        set(k, v);
    }
    /* Merge a sub-dictionary in (only when it has entries). */
    void sub(CFStringRef k, IIODict &s)
    {
        if (CFDictionaryGetCount(s.d))
            CFDictionarySetValue(d, k, s.d);
    }
    CFDictionaryRef copy() const { return CFDictionaryCreateCopy(NULL, d); }
};

IIO_PRIVATE CFNumberRef IIONumberI32(int32_t v);
IIO_PRIVATE CFNumberRef IIONumberF64(double v);
IIO_PRIVATE bool IIOGetDouble(CFDictionaryRef d, CFStringRef key, double *out);
IIO_PRIVATE bool IIOGetBool(CFDictionaryRef d, CFStringRef key);

/* ---- pixels ----------------------------------------------------------- */

/* A decoded image in the layout the CGImage will have. */
struct IIOPixels {
    size_t w = 0, h = 0, bpc = 8, bpp = 32, bpr = 0;
    CGBitmapInfo info = 0;
    CGColorSpaceRef space = NULL;  /* owned */
    CGColorRenderingIntent intent = kCGRenderingIntentPerceptual;
    std::vector<uint8_t> data;
    bool missing = false;  /* it can't be decoded: an image without data, as macOS gives for HEIF */

    IIOPixels() = default;
    IIOPixels(const IIOPixels &) = delete;
    IIOPixels &operator=(const IIOPixels &) = delete;
    ~IIOPixels() { if (space) CGColorSpaceRelease(space); }
    void alloc(size_t width, size_t height, size_t bits_pc, size_t bits_pp, size_t align = 1)
    {
        w = width, h = height, bpc = bits_pc, bpp = bits_pp;
        bpr = (w * bpp / 8 + align - 1) / align * align;
        data.assign(bpr * h, 0);
    }
    void set_space(CGColorSpaceRef s) { if (space) CGColorSpaceRelease(space); space = s; }
    CGImageRef image();  /* consumes data */
};

/*
 * Any CGImage's pixels as unpremultiplied doubles in [0, 1]: n colour
 * components (1 gray, 3 RGB, 4 CMYK) plus alpha (1 when it has none).
 * Indexed images come out as their base space.
 */
struct IIOFloatImage {
    size_t w = 0, h = 0, n = 0;
    bool alpha = false;
    std::vector<double> px;  /* w * h * (n + 1) */
    CGColorSpaceRef space = NULL;  /* colour space of the components (owned) */
    ~IIOFloatImage() { if (space) CGColorSpaceRelease(space); }
    double *at(size_t x, size_t y) { return &px[(y * w + x) * (n + 1)]; }
};
IIO_PRIVATE bool IIOReadImage(CGImageRef im, IIOFloatImage &out);

/* ---- colour ------------------------------------------------------------ */

IIO_PRIVATE CFStringRef IIOCopyICCDescription(const uint8_t *p, size_t n);
IIO_PRIVATE CFStringRef IIOCopyProfileName(CGColorSpaceRef cs);
IIO_PRIVATE CGColorSpaceRef IIOSpaceFromICC(const uint8_t *p, size_t n, CGColorSpaceModel want);

/* ---- codecs ------------------------------------------------------------ */

/*
 * How macOS makes thumbnails: ARGB, sides to the nearest pixel; and for HEIF,
 * sides to the nearest even one, and (but for HEIC sequences) RGBA.
 */
enum IIOThumbnailStyle { kIIOPlainThumbnail, kIIOARGBThumbnail, kIIORGBAThumbnail, kIIOReducedThumbnail /* from one in the file */ };

struct IIOCodec {
    size_t count = 0;
    std::vector<bool> ready;            /* the frame's header is complete */
    std::vector<CFDictionaryRef> props; /* owned */
    CFDictionaryRef container = NULL;   /* format sub-dictionaries for CopyProperties */
    std::vector<int> orientation;
    std::vector<CGMutableImageMetadataRef> metadata; /* owned; NULL or short where a frame has none */

    size_t primary = 0;
    bool quiet_until_final = false;     /* say nothing of a file until all of it is there */

    virtual ~IIOCodec();
    void reset();
    /* (Re)read headers from the bytes so far. */
    virtual void parse(const uint8_t *p, size_t n, bool final) = 0;
    /* Decode frame i from the bytes so far (partial images are allowed). */
    virtual bool decode(size_t i, const uint8_t *p, size_t n, IIOPixels &out) = 0;

    /* The smaller image the file has of image i, when it has one. */
    virtual bool thumbnail_size(size_t i, size_t *w, size_t *h) { return false; }
    virtual bool decode_thumbnail(size_t i, IIOPixels &out) { return false; }
    /* With no size asked for, the thumbnail is the whole image. */
    virtual bool shows_whole_image_as_thumbnail() { return true; }
    virtual IIOThumbnailStyle thumbnail_style() { return kIIOPlainThumbnail; }
};

IIO_PRIVATE IIOCodec *IIOCodecCreatePNG();
IIO_PRIVATE IIOCodec *IIOCodecCreateJPEG();
IIO_PRIVATE IIOCodec *IIOCodecCreateGIF();
IIO_PRIVATE IIOCodec *IIOCodecCreateWebP();
IIO_PRIVATE IIOCodec *IIOCodecCreateBMP();
IIO_PRIVATE IIOCodec *IIOCodecCreateICO();
IIO_PRIVATE IIOCodec *IIOCodecCreateICNS();
IIO_PRIVATE IIOCodec *IIOCodecCreateTIFF();

/* The kinds of HEIF file ImageIO tells apart, each a type of its own. */
enum IIOHEIFType { kIIONotHEIF, kIIOAVCI, kIIOAVIF, kIIOAVIS, kIIOHEIC, kIIOHEICS, kIIOHEIF };
IIO_PRIVATE IIOHEIFType IIOHEIFSniff(const uint8_t *p, size_t n);
IIO_PRIVATE IIOCodec *IIOCodecCreateHEIF(IIOHEIFType type);

/* PNG and BMP helpers shared with ICO. */
IIO_PRIVATE CFDictionaryRef IIOPNGCopyProperties(const uint8_t *p, size_t n, bool *ready, int *orientation,
                                                 CGMutableImageMetadataRef *tags = NULL);
IIO_PRIVATE bool IIOPNGDecode(const uint8_t *p, size_t n, IIOPixels &out);

/* The bytes a source has so far (to release), or NULL. */
IIO_PRIVATE CFDataRef IIOSourceCopyData(CGImageSourceRef s);

/* Encoders (CGImageDestination). */
struct IIOWriteBlocks;  /* IIOMetadata.h */
struct IIOEncodeOptions {
    double quality = -1;
    int interlace = 0;
    const IIOWriteBlocks *blocks = NULL;  /* metadata; never NULL when encoding */
};
IIO_PRIVATE bool IIOEncodePNG(CGImageRef im, const IIOEncodeOptions &o, std::vector<uint8_t> &out);
IIO_PRIVATE bool IIOEncodeJPEG(CGImageRef im, const IIOEncodeOptions &o, std::vector<uint8_t> &out);
/* TIFF: one image per IFD, in Apple's layout; compression 1 (none), 5 (LZW) or 32773 (PackBits). */
IIO_PRIVATE bool IIOEncodeTIFF(const std::vector<CGImageRef> &images, const std::vector<IIOEncodeOptions> &o, int compression,
                               std::vector<uint8_t> &out);

/*
 * GIF: every image a frame. `loops` as {GIF} LoopCount says it (0 for ever, 1
 * for no loop extension); one palette for all when `shared`.
 */
struct IIOGIFFrame {
    double delay = 0;           /* seconds */
    CFDataRef colors = NULL;    /* {GIF} ImageColorMap: RGB triples (borrowed) */
    std::string xmp;            /* a packet, or empty */
};
IIO_PRIVATE bool IIOEncodeGIF(const std::vector<CGImageRef> &images, const std::vector<IIOGIFFrame> &frames, int loops,
                              bool shared, std::vector<uint8_t> &out);

/*
 * The image turned upright from an EXIF orientation (0 or 1: as it is) and
 * scaled down to at most `max` pixels on its longer side (0: any size).
 */
IIO_PRIVATE CGImageRef IIOCreateScaledImage(CGImageRef im, int orientation, size_t max,
                                             IIOThumbnailStyle style = kIIOPlainThumbnail);

/* Delay times, as GIF and WebP report them. */
IIO_PRIVATE void IIOAddDelay(IIODict &d, double unclamped);

#endif /* __cplusplus */

#endif
