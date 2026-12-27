/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * ImageIO's GIFs: what CGImageDestination writes (palettes, transparency,
 * delays, loops, frames of several sizes) and what CGImageSource says of
 * hand-made files, damaged ones among them. The encoded bytes are each
 * implementation's own; decoded pixels and properties are compared, read by
 * the framework under test and by macOS's.
 *
 *   finch-imageio-gif-test
 */
#include "imageio-dump.h"
#include <fcntl.h>

typedef void (^Painter)(int x, int y, unsigned char *p);

static CGImageRef
paint(int w, int h, CGColorSpaceRef space, uint32_t info, Painter f)
{
    size_t n = CGColorSpaceGetModel(space) == kCGColorSpaceModelRGB ? 4 : info == kCGImageAlphaLast ? 2 : 1;
    CFMutableDataRef d = CFDataCreateMutable(NULL, 0);
    CFDataSetLength(d, (CFIndex)((size_t)(w * h) * n));
    for (int y = 0; y < h; y++)
        for (int x = 0; x < w; x++)
            f(x, y, CFDataGetMutableBytePtr(d) + (size_t)(y * w + x) * n);
    CGDataProviderRef p = CGDataProviderCreateWithCFData(d);
    CGImageRef im = CGImageCreate(w, h, 8, 8 * n, (size_t)w * n, space, info, p, NULL, false, kCGRenderingIntentDefault);
    CGDataProviderRelease(p);
    CFRelease(d);
    return im;
}

static CGImageRef
picture(int w, int h, const char *kind, int seed)
{
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGColorSpaceRef gray = CGColorSpaceCreateWithName(kCGColorSpaceGenericGrayGamma2_2);
    if (!strcmp(kind, "few"))
        return paint(w, h, srgb, kCGImageAlphaNoneSkipLast, ^(int x, int y, unsigned char *p) {
            p[0] = (unsigned char)(x % 4 * 80 + seed), p[1] = (unsigned char)(y % 4 * 60), p[2] = 30, p[3] = 255;
        });
    if (!strcmp(kind, "alpha"))
        return paint(w, h, srgb, kCGImageAlphaLast, ^(int x, int y, unsigned char *p) {
            p[0] = (unsigned char)(x % 4 * 80), p[1] = (unsigned char)(y % 4 * 60 + seed), p[2] = 9;
            p[3] = (x + y + seed) % 3 ? 255 : 0;
        });
    if (!strcmp(kind, "opaque-alpha"))
        return paint(w, h, srgb, kCGImageAlphaLast, ^(int x, int y, unsigned char *p) {
            p[0] = (unsigned char)(x * 16 + seed), p[1] = (unsigned char)(y * 16), p[2] = 9, p[3] = 255;
        });
    if (!strcmp(kind, "threshold"))
        return paint(w, h, srgb, kCGImageAlphaLast, ^(int x, int y, unsigned char *p) {
            p[0] = p[1] = p[2] = 0, p[3] = (unsigned char)(60 + x);
        });
    if (!strcmp(kind, "gray"))
        return paint(w, h, gray, kCGImageAlphaNone, ^(int x, int y, unsigned char *p) {
            p[0] = (unsigned char)(y * w + x + seed);
        });
    if (!strcmp(kind, "gray-alpha"))
        return paint(w, h, gray, kCGImageAlphaLast, ^(int x, int y, unsigned char *p) {
            p[0] = (unsigned char)(200 + y), p[1] = (unsigned char)(x * 255 / (w - 1));
        });
    if (!strcmp(kind, "black-white"))
        return paint(w, h, srgb, kCGImageAlphaNoneSkipLast, ^(int x, int y, unsigned char *p) {
            p[0] = p[1] = p[2] = (x ^ y) & 1 ? 251 : 6, p[3] = 255;
        });
    if (!strcmp(kind, "mapped"))  /* near the entries of a small table */
        return paint(w, h, srgb, kCGImageAlphaNoneSkipLast, ^(int x, int y, unsigned char *p) {
            p[0] = p[1] = p[2] = 5, p[3] = 255;
            if ((x + y) % 4 < 3)
                p[(x + y) % 4] = (unsigned char)(250 - x);
        });
    if (!strcmp(kind, "cells"))
        return paint(w, h, srgb, kCGImageAlphaNoneSkipLast, ^(int x, int y, unsigned char *p) {
            p[0] = (unsigned char)(x * 3), p[1] = (unsigned char)(y * 5), p[2] = (unsigned char)seed, p[3] = 255;
        });
    if (!strcmp(kind, "indexed")) {
        unsigned char table[9] = {255, 0, 0, 0, 250, 0, 1, 2, 254};
        return paint(w, h, CGColorSpaceCreateIndexed(srgb, 2, table), kCGImageAlphaNone,
                     ^(int x, int y, unsigned char *p) { p[0] = (unsigned char)((x + y + seed) % 3); });
    }
    if (!strcmp(kind, "p3"))
        return paint(w, h, CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3), kCGImageAlphaNoneSkipLast,
                     ^(int x, int y, unsigned char *p) { p[0] = 200, p[1] = 50, p[2] = 90, p[3] = 255; });
    /* "smooth": more colours than a GIF holds */
    return paint(w, h, srgb, kCGImageAlphaNoneSkipLast, ^(int x, int y, unsigned char *p) {
        p[0] = (unsigned char)(x * 255 / (w - 1)), p[1] = (unsigned char)(y * 255 / (h - 1));
        p[2] = (unsigned char)((x + y) * 255 / (w + h - 2)), p[3] = 255;
    });
}

static CFDictionaryRef
gif(const void *key, const void *value, const void *key2, const void *value2)
{
    return dict(kCGImagePropertyGIFDictionary, dict(key, value, key2, value2, NULL), NULL);
}

#define UTI CFSTR("com.compuserve.gif")
#define DELAY kCGImagePropertyGIFDelayTime
#define UNCLAMPED kCGImagePropertyGIFUnclampedDelayTime
#define LOOPS kCGImagePropertyGIFLoopCount
#define GLOBAL kCGImagePropertyGIFHasGlobalColorMap

static const char *const cases[] = {
    "few", "alpha", "opaque-alpha", "threshold", "gray", "gray-alpha", "black-white", "cells", "indexed", "p3",
    "two", "forever", "five", "once", "loop-on-frame", "delays", "own-palettes", "color-map", "color-map-false",
    "alpha-then-opaque", "opaque-then-alpha", "same", "gray-frames", "indexed-frames", "background", "negative",
};
enum { kCases = sizeof cases / sizeof cases[0] };

static CFMutableDataRef
encode(const char *name)
{
    CFMutableDataRef d = CFDataCreateMutable(NULL, 0);
    int n = 2;
    for (int i = 0; i < 10; i++)
        if (!strcmp(name, cases[i]))
            n = 1;
    CGImageDestinationRef x = CGImageDestinationCreateWithData(d, UTI, 0, NULL);
    /* macOS's prints an empty line for each indexed image it converts */
    fflush(stdout);
    int out = dup(1), null = open("/dev/null", O_WRONLY);
    dup2(null, 1);
    close(null);
#define IS(s) (!strcmp(name, s))
    if (n == 1) {
        int w = IS("threshold") || IS("gray") ? 16 : IS("cells") ? 40 : 8;
        CGImageDestinationAddImage(x, picture(w, 6, name, 3), NULL);
    } else if (IS("two")) {
        CGImageDestinationAddImage(x, picture(8, 6, "few", 3), NULL);
        CGImageDestinationAddImage(x, picture(8, 6, "few", 4), NULL);
    } else if (IS("forever")) {
        CGImageDestinationSetProperties(x, gif(LOOPS, whole(0), NULL, NULL));
        CGImageDestinationAddImage(x, picture(8, 6, "few", 3), gif(DELAY, real(0.25), NULL, NULL));
        CGImageDestinationAddImage(x, picture(8, 6, "few", 20), gif(DELAY, real(0.5), NULL, NULL));
    } else if (IS("five") || IS("once")) {
        CGImageDestinationAddImage(x, picture(8, 6, "few", 3), gif(DELAY, real(0.1), NULL, NULL));
        CGImageDestinationSetProperties(x, gif(LOOPS, whole(IS("five") ? 5 : 1), NULL, NULL));
        CGImageDestinationAddImage(x, picture(8, 6, "few", 20), gif(DELAY, real(0.1), NULL, NULL));
    } else if (IS("loop-on-frame")) {
        CGImageDestinationAddImage(x, picture(8, 6, "few", 3), gif(LOOPS, whole(7), NULL, NULL));
        CGImageDestinationAddImage(x, picture(8, 6, "few", 20), NULL);
    } else if (IS("delays")) {
        CGImageDestinationAddImage(x, picture(8, 6, "few", 3), gif(DELAY, real(0.02), UNCLAMPED, real(0.01)));
        CGImageDestinationAddImage(x, picture(8, 6, "few", 20), gif(UNCLAMPED, real(0.037), NULL, NULL));
        CGImageDestinationAddImage(x, picture(8, 6, "few", 3), gif(DELAY, real(12.5), NULL, NULL));
        CGImageDestinationAddImage(x, picture(8, 6, "few", 20), gif(DELAY, real(0.004), NULL, NULL));
    } else if (IS("own-palettes")) {
        CGImageDestinationSetProperties(x, gif(GLOBAL, kCFBooleanFalse, LOOPS, whole(3)));
        CGImageDestinationAddImage(x, picture(8, 6, "few", 3), NULL);
        CGImageDestinationAddImage(x, picture(8, 6, "few", 5), NULL);
    } else if (IS("color-map") || IS("color-map-false")) {
        unsigned char map[12] = {255, 0, 0, 0, 255, 0, 0, 0, 255, 9, 9, 9};
        CFDataRef colors = CFDataCreate(NULL, map, 12);
        if (IS("color-map-false"))
            CGImageDestinationSetProperties(x, gif(GLOBAL, kCFBooleanFalse, NULL, NULL));
        CGImageDestinationAddImage(x, picture(8, 6, "mapped", 3), gif(kCGImagePropertyGIFImageColorMap, colors, NULL, NULL));
    } else if (IS("alpha-then-opaque") || IS("opaque-then-alpha")) {
        CGImageDestinationAddImage(x, picture(8, 6, IS("alpha-then-opaque") ? "alpha" : "few", 0), NULL);
        CGImageDestinationAddImage(x, picture(8, 6, IS("alpha-then-opaque") ? "few" : "alpha", 0), NULL);
    } else if (IS("same")) {
        for (int i = 0; i < 3; i++)
            CGImageDestinationAddImage(x, picture(8, 6, "few", 3), NULL);
    } else if (IS("gray-frames") || IS("indexed-frames")) {
        for (int i = 0; i < 2; i++)
            CGImageDestinationAddImage(x, picture(8, 6, IS("gray-frames") ? "gray" : "indexed", i), NULL);
    } else if (IS("background")) {
        CGColorRef green = CGColorCreateSRGB(0, 1, 0, 1);
        CGImageDestinationAddImage(x, picture(8, 6, "alpha", 1), dict(kCGImageDestinationBackgroundColor, green, NULL));
    } else if (IS("negative")) {
        CGImageDestinationSetProperties(x, gif(LOOPS, whole(-4), NULL, NULL));
        CGImageDestinationAddImage(x, picture(8, 6, "few", 3), gif(DELAY, real(-1), NULL, NULL));
        CGImageDestinationAddImage(x, picture(8, 6, "few", 20), NULL);
    }
#undef IS
    if (!CGImageDestinationFinalize(x))
        CFDataSetLength(d, 0);
    fflush(stdout);
    dup2(out, 1);
    close(out);
    CFRelease(x);
    return d;
}

static const unsigned char *
pixels(CGImageRef im)
{
    return CFDataGetBytePtr(CGDataProviderCopyData(CGImageGetDataProvider(im)));
}

/* `exact`: pixel by pixel; otherwise colours to the nearest 4 levels are close enough */
static void
dump(const char *name, CFDataRef d, bool exact)
{
    CGImageSourceRef s = CGImageSourceCreateWithData(d, NULL);
    size_t n = CGImageSourceGetCount(s);
    printf("%s: ", name);
    print_value(CGImageSourceGetType(s));
    printf(" %zu frames, status %d\n", n, CGImageSourceGetStatus(s));
    CFDictionaryRef all = CGImageSourceCopyProperties(s, NULL);
    if (all) {
        CFMutableDictionaryRef m = CFDictionaryCreateMutableCopy(NULL, 0, all);
        CFDictionaryRemoveValue(m, kCGImagePropertyFileSize);  /* the encoders' own */
        printf("  ");
        print_value(m);
        printf("\n");
    }
    for (size_t i = 0; i < n; i++) {
        printf("  %zu ", i);
        print_value(CGImageSourceCopyPropertiesAtIndex(s, i, NULL));
        CGImageRef im = CGImageSourceCreateImageAtIndex(s, i, NULL);
        if (!im) {
            printf(" no image\n");
            continue;
        }
        size_t w = CGImageGetWidth(im), h = CGImageGetHeight(im);
        printf(" %zux%zu info %x", w, h, CGImageGetBitmapInfo(im));
        const unsigned char *p = pixels(im);
        for (size_t k = 0; k < w * h; k++, p += 4)
            if (exact)
                printf(" %02x%02x%02x%02x", p[0], p[1], p[2], p[3]);
        printf("\n");
        CGImageRelease(im);
    }
    CFRelease(s);
}

/* How far a decoded frame is from what was drawn: within a bound or not. */
static void
closeness(const char *name, CGImageRef drawn, CFDictionaryRef options, CGImageRef expected, double most)
{
    CFMutableDataRef d = CFDataCreateMutable(NULL, 0);
    CGImageDestinationRef x = CGImageDestinationCreateWithData(d, UTI, 1, NULL);
    CGImageDestinationAddImage(x, drawn, options);
    bool ok = CGImageDestinationFinalize(x);
    CGImageRef im = CGImageSourceCreateImageAtIndex(CGImageSourceCreateWithData(d, NULL), 0, NULL);
    if (!ok || !im) {
        printf("%s: failed\n", name);
        return;
    }
    size_t w = CGImageGetWidth(im), h = CGImageGetHeight(im);
    double sum = 0;
    if (w == CGImageGetWidth(expected) && h == CGImageGetHeight(expected)) {
        const unsigned char *p = pixels(im), *q = pixels(expected);
        for (size_t i = 0; i < w * h * 4; i++)
            sum += (p[i] - q[i]) * (p[i] - q[i]);
    }
    printf("%s: %zux%zu, mean square error at most %g: %s\n", name, w, h, most, sum / (double)(w * h * 3) <= most ? "yes" : "no");
}

static void
rules(void)
{
    const CFStringRef types[] = {CFSTR("public.jpeg"), CFSTR("public.tiff"), UTI};
    for (int t = 0; t < 3; t++)
        for (size_t count = 0; count < 4; count++)
            for (int n = 0; n < 4; n++) {
                CFMutableDataRef d = CFDataCreateMutable(NULL, 0);
                CGImageDestinationRef x = CGImageDestinationCreateWithData(d, types[t], count, NULL);
                printf("type %d of %zu: ", t, count);
                if (!x) {
                    printf("NULL\n");
                    break;
                }
                for (int i = 0; i < n; i++)
                    CGImageDestinationAddImage(x, picture(3, 3, "few", i), NULL);
                bool ok = CGImageDestinationFinalize(x);
                CGImageSourceRef s = CGImageSourceCreateWithData(d, NULL);
                printf("%d images: %d, wrote %d, read %zu, again %d\n", n, ok, CFDataGetLength(d) > 0,
                       CGImageSourceGetCount(s), CGImageDestinationFinalize(x));
            }
    CFArrayRef a = CGImageDestinationCopyTypeIdentifiers();
    printf("GIF among the types: %d\n", CFArrayContainsValue(a, CFRangeMake(0, CFArrayGetCount(a)), UTI));
}

/* A 4x2 GIF of two-colour frames, a byte string at a time. */
static CFMutableDataRef
handmade(int w, int h, bool table)
{
    CFMutableDataRef d = CFDataCreateMutable(NULL, 0);
    const UInt8 head[] = {'G', 'I', 'F', '8', '9', 'a', (UInt8)w, 0, (UInt8)h, 0, table ? 0x80 : 0, 0, 0};
    CFDataAppendBytes(d, head, sizeof head);
    if (table)
        CFDataAppendBytes(d, (const UInt8 *)"\xff\0\0\0\0\xff", 6);
    return d;
}

static void
control(CFMutableDataRef d, int disposal, int transparent, int delay)
{
    const UInt8 b[] = {0x21, 0xf9, 4, (UInt8)(disposal << 2 | (transparent >= 0)), (UInt8)delay, (UInt8)(delay >> 8),
                       (UInt8)(transparent >= 0 ? transparent : 0), 0};
    CFDataAppendBytes(d, b, sizeof b);
}

/* A w x h frame at (x, 0), its pixels 0 1 0 1 ... or all `fill`. */
static void
frame(CFMutableDataRef d, int x, int w, int h, bool table, int fill)
{
    const UInt8 b[] = {0x2c, (UInt8)x, 0, 0, 0, (UInt8)w, 0, (UInt8)h, 0, table ? 0x80 : 0};
    CFDataAppendBytes(d, b, sizeof b);
    if (table)
        CFDataAppendBytes(d, (const UInt8 *)"\0\xff\0\xff\xff\0", 6);
    /* LZW of 2-bit codes, cleared before every pixel so that they stay 3 bits */
    UInt8 out[64] = {2};
    unsigned acc = 0;
    int held = 0, n = 2;
    for (int i = 0; i <= 2 * w * h; i++) {
        int code = i == 2 * w * h ? 5 : i & 1 ? (fill >= 0 ? fill : i / 2 & 1) : 4;
        acc |= (unsigned)code << held;
        for (held += 3; held >= 8; held -= 8, acc >>= 8)
            out[n++] = (UInt8)acc;
    }
    out[n++] = (UInt8)acc;
    out[1] = (UInt8)(n - 2);
    out[n++] = 0;
    CFDataAppendBytes(d, out, n);
}

static void
loops(CFMutableDataRef d, int n)
{
    const UInt8 b[] = {0x21, 0xff, 11, 'N', 'E', 'T', 'S', 'C', 'A', 'P', 'E', '2', '.', '0', 3, 1, (UInt8)n, (UInt8)(n >> 8), 0};
    CFDataAppendBytes(d, b, sizeof b);
}

static void
finish(const char *name, CFMutableDataRef d)
{
    CFDataAppendBytes(d, (const UInt8 *)";", 1);
    dump(name, d, true);
}

static void
handmade_files(void)
{
    CFMutableDataRef d = handmade(4, 2, true);
    frame(d, 0, 4, 2, false, -1);
    finish("no control extension", d);

    d = handmade(4, 2, false);
    control(d, 0, -1, 0);
    frame(d, 0, 4, 2, true, -1);
    finish("a local table", d);

    d = handmade(4, 2, true);
    control(d, 0, -1, 9);
    frame(d, 1, 2, 2, false, 0);
    finish("part of the canvas", d);

    d = handmade(4, 2, true);
    control(d, 0, 1, 10);
    frame(d, 0, 4, 2, false, -1);
    finish("transparent", d);

    const int counts[] = {0, 1, 3, 65535};
    for (int i = 0; i < 4; i++) {
        d = handmade(4, 2, true);
        loops(d, counts[i]);
        control(d, 1, i & 1 ? 0 : -1, i);
        frame(d, 0, 4, 2, false, -1);
        control(d, 1, -1, 500);
        frame(d, 1, 2, 1, false, 1);
        frame(d, 0, 1, 2, true, 0);
        finish("a loop count", d);
    }
}

/* Cut short and with bytes changed, a file must only ever fail quietly. */
static void
damage(void)
{
    size_t frames = 0;
    for (int c = 0; c < kCases; c++) {
        CFMutableDataRef whole_file = encode(cases[c]);
        CFIndex n = CFDataGetLength(whole_file);
        for (CFIndex i = 0; i < n; i += 1 + n / 60) {
            CFMutableDataRef d = CFDataCreateMutableCopy(NULL, 0, whole_file);
            if (i & 1)
                CFDataSetLength(d, i);
            else
                CFDataGetMutableBytePtr(d)[i] ^= (UInt8)(0x55 + i);
            CGImageSourceRef s = CGImageSourceCreateWithData(d, NULL);
            for (size_t k = 0; k < CGImageSourceGetCount(s) && k < 4; k++) {
                CFDictionaryRef p = CGImageSourceCopyPropertiesAtIndex(s, k, NULL);
                if (p)
                    CFRelease(p);
                CGImageRef im = CGImageSourceCreateImageAtIndex(s, k, NULL);
                if (im)
                    frames++, CGImageRelease(im);
            }
            CFRelease(s);
            CFRelease(d);
        }
        CFRelease(whole_file);
    }
    printf("damaged files read: %s\n", frames ? "some frames" : "none");
}

int
main(int argc, char **argv)
{
    print_loaded();
    if (argc == 4) {
        if (!strcmp(argv[1], "write"))
            write_file(argv[3], encode(argv[2]));
        else
            dump(argv[2], read_file(argv[3]), true);
        return 0;
    }
    char dir[] = "/tmp/finch-gif-test.XXXXXX", path[128];
    if (!mkdtemp(dir))
        return 1;
    snprintf(path, sizeof path, "%s/a.gif", dir);
    for (int c = 0; c < kCases; c++) {
        CFDataRef d = encode(cases[c]);
        dump(cases[c], d, true);
        write_file(path, d);
        run_macos("read", cases[c], path);
        run_macos("write", cases[c], path);
        dump(cases[c], read_file(path), true);
    }
    unlink(path);
    rmdir(dir);

    CGImageRef smooth = picture(64, 64, "smooth", 0), few = picture(8, 6, "few", 0);
    closeness("smooth", smooth, NULL, smooth, 40);
    closeness("half size", smooth, dict(kCGImageDestinationImageMaxPixelSize, whole(32), NULL), picture(32, 32, "smooth", 0), 60);
    CGImageRef turned = paint(6, 8, CGColorSpaceCreateWithName(kCGColorSpaceSRGB), kCGImageAlphaNoneSkipLast,
                              ^(int x, int y, unsigned char *p) { memcpy(p, pixels(few) + ((5 - x) * 8 + y) * 4, 4); });
    closeness("orientation 6", few, dict(kCGImagePropertyOrientation, whole(6), NULL), turned, 1);
    rules();
    handmade_files();
    damage();
    return 0;
}
