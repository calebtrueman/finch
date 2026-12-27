/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * ImageIO decoding HEIC and HEICS. macOS's ImageIO makes the files when the
 * test runs, from pictures drawn here, and its own pixels for them; the
 * framework being tested must give the same layout and pixels within two
 * levels, and none for files that were damaged. Without the HEVC module there
 * must be the same images with no pixels at all.
 *
 *   finch-imageio-heic-test [--without]
 */
#include "hevc-test.h"
#include <math.h>

typedef struct {
    const char *name, *type;
    int frames, w, h, bits;
    const char *space;
    double quality;  /* 1 is lossless in Apple's encoder's eyes: 4:4:4 */
    int alpha, orientation, thumbnail;
    double damage;   /* how far into the coded data a byte is changed */
} Case;

#define HEIC "public.heic"
#define HEICS "public.heics"
static const Case cases[] = {
    {"plain", HEIC, 1, 120, 80, 8, "srgb", .7, 0, 1, 0, 0},
    {"low", HEIC, 1, 300, 200, 8, "srgb", .1, 0, 1, 0, 0},
    {"high", HEIC, 1, 300, 200, 8, "srgb", 1, 0, 1, 0, 0},
    {"p3", HEIC, 1, 128, 96, 8, "p3", .7, 0, 1, 0, 0},
    {"odd", HEIC, 1, 61, 37, 8, "srgb", .7, 0, 1, 0, 0},
    {"tiny", HEIC, 1, 7, 5, 8, "srgb", .7, 0, 1, 0, 0},
    {"rotated", HEIC, 1, 61, 37, 8, "srgb", .7, 0, 6, 0, 0},
    {"mirrored", HEIC, 1, 120, 80, 8, "srgb", .7, 0, 5, 0, 0},
    {"alpha", HEIC, 1, 120, 80, 8, "srgb", .7, 1, 1, 0, 0},
    {"gray", HEIC, 1, 300, 200, 8, "gray", .7, 0, 1, 0, 0},
    {"grid", HEIC, 1, 1300, 700, 8, "srgb", .7, 0, 1, 0, 0},
    {"grid-alpha", HEIC, 1, 1100, 600, 8, "srgb", .7, 1, 6, 0, 0},
    {"thumbnail", HEIC, 1, 1100, 700, 8, "srgb", .7, 0, 1, 1, 0},
    {"several", HEIC, 3, 120, 80, 8, "srgb", .7, 0, 1, 0, 0},
    {"ten-bits", HEIC, 1, 160, 120, 16, "p3", .8, 0, 1, 0, 0},
    {"ten-bits-odd", HEIC, 1, 301, 203, 16, "p3", .8, 0, 1, 0, 0},
    {"ten-bits-large", HEIC, 1, 300, 200, 16, "p3", .8, 0, 1, 0, 0},
    {"ten-bits-high", HEIC, 1, 300, 200, 16, "p3", 1, 0, 1, 0, 0},
    {"ten-bits-grid", HEIC, 1, 1100, 600, 16, "pq", .8, 0, 1, 0, 0},
    {"ten-bits-alpha", HEIC, 1, 160, 120, 16, "p3", .8, 1, 1, 0, 0},
    {"ten-bits-grid-alpha", HEIC, 1, 1100, 600, 16, "p3", .8, 1, 1, 0, 0},
    {"ten-bits-gray", HEIC, 1, 300, 200, 16, "gray", .8, 0, 1, 0, 0},
    {"sequence", HEICS, 8, 200, 150, 8, "srgb", .7, 0, 1, 0, 0},
    {"sequence-p3", HEICS, 3, 96, 64, 8, "p3", .7, 0, 1, 0, 0},
    {"sequence-alpha", HEICS, 4, 96, 64, 8, "srgb", .7, 1, 1, 0, 0},
    {"sequence-ten-bits", HEICS, 3, 96, 64, 16, "pq", .7, 0, 1, 0, 0},
    {"damaged-early", HEIC, 1, 300, 200, 8, "srgb", .7, 0, 1, 0, .1},
    {"damaged-midway", HEIC, 1, 300, 200, 16, "p3", .7, 0, 1, 0, .5},
    {"damaged-late", HEIC, 1, 300, 200, 8, "gray", .7, 0, 1, 0, .8},
    {"damaged-grid", HEIC, 1, 1300, 700, 8, "srgb", .7, 0, 1, 0, .6},
};
enum { kCases = sizeof cases / sizeof cases[0] };

static CGImageRef
draw(const Case *c, int frame)
{
    bool gray = !strcmp(c->space, "gray");
    size_t n = gray ? 1 : 4, bytes = (size_t)c->bits / 8, row = (size_t)c->w * n * bytes;
    uint8_t *p = malloc(row * (size_t)c->h);
    uint32_t noise = 1;
    for (int y = 0; y < c->h; y++)
        for (int x = 0; x < c->w; x++) {
            int X = x + frame * 5, Y = y + frame * 3;
            double v[4] = {X % 97 / 96., Y % 61 / 60., (X / 13 + Y / 11) % 3 / 2., c->alpha ? .3 + .7 * ((x + y) % 50) / 49. : 1};
            noise = noise * 1103515245 + 12345;
            for (size_t k = 0; k < n; k++) {
                double e = k < 3 ? fmin(1, fmax(0, v[k] + ((noise >> 16 & 15) - 7.5) / 200)) : v[k];
                size_t at = (size_t)y * row + ((size_t)x * n + k) * bytes;
                uint16_t wide = (uint16_t)lround(e * 65535);
                if (bytes == 2)
                    memcpy(p + at, &wide, 2);
                else
                    p[at] = (uint8_t)lround(e * 255);
            }
        }
    CFDataRef d = CFDataCreateWithBytesNoCopy(NULL, p, (CFIndex)(row * (size_t)c->h), kCFAllocatorMalloc);
    CGColorSpaceRef space = CGColorSpaceCreateWithName(gray ? kCGColorSpaceGenericGrayGamma2_2 : !strcmp(c->space, "p3") ? kCGColorSpaceDisplayP3
                                                       : !strcmp(c->space, "pq") ? kCGColorSpaceITUR_2100_PQ : kCGColorSpaceSRGB);
    uint32_t info = (bytes == 2 ? (uint32_t)kCGBitmapByteOrder16Little : 0) |
                    (uint32_t)(gray ? kCGImageAlphaNone : c->alpha ? kCGImageAlphaLast : kCGImageAlphaNoneSkipLast);
    return CGImageCreate((size_t)c->w, (size_t)c->h, (size_t)c->bits, (size_t)c->bits * n, row, space, info,
                         CGDataProviderCreateWithCFData(d), NULL, false, kCGRenderingIntentDefault);
}

/* An image's layout and pixels, one after another in a file. */
typedef struct { uint32_t w, h, bpc, bpp, row, info, size; } Layout;

static CFDataRef
copy_image(CGImageRef im, Layout *l)
{
    memset(l, 0, sizeof *l);
    CFDataRef d = im ? CGDataProviderCopyData(CGImageGetDataProvider(im)) : NULL;
    if (im)
        *l = (Layout){(uint32_t)CGImageGetWidth(im), (uint32_t)CGImageGetHeight(im), (uint32_t)CGImageGetBitsPerComponent(im),
                      (uint32_t)CGImageGetBitsPerPixel(im), (uint32_t)CGImageGetBytesPerRow(im), CGImageGetBitmapInfo(im),
                      d ? (uint32_t)CFDataGetLength(d) : 0};
    return d;
}

/* The images of a source, then its first one's thumbnails: the file's own, and a small one. */
static CGImageRef
copy_nth(CGImageSourceRef s, size_t k)
{
    size_t n = CGImageSourceGetCount(s);
    if (k < n)
        return CGImageSourceCreateImageAtIndex(s, k, NULL);
    int most = 50;
    const void *key = kCGImageSourceThumbnailMaxPixelSize, *value = CFNumberCreate(NULL, kCFNumberIntType, &most);
    return CGImageSourceCreateThumbnailAtIndex(s, 0, k == n ? NULL : CFDictionaryCreate(NULL, &key, &value, 1, &kCFTypeDictionaryKeyCallBacks,
                                                                                       &kCFTypeDictionaryValueCallBacks));
}

/* In macOS's: the file at `path`, and what it reads there at `path`.px. */
static void
make(const Case *c, const char *path)
{
    CFMutableDataRef d = CFDataCreateMutable(NULL, 0);
    CGImageDestinationRef out = CGImageDestinationCreateWithData(d, CFStringCreateWithCString(NULL, c->type, kCFStringEncodingUTF8),
                                                                 (size_t)c->frames, NULL);
    CFMutableDictionaryRef o = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(o, kCGImageDestinationLossyCompressionQuality, CFNumberCreate(NULL, kCFNumberDoubleType, &c->quality));
    CFDictionarySetValue(o, kCGImagePropertyOrientation, CFNumberCreate(NULL, kCFNumberIntType, &c->orientation));
    if (c->thumbnail)
        CFDictionarySetValue(o, kCGImageDestinationEmbedThumbnail, kCFBooleanTrue);
    for (int i = 0; i < c->frames; i++)
        CGImageDestinationAddImage(out, draw(c, i), o);
    if (!CGImageDestinationFinalize(out))
        exit(1);
    if (c->damage) {
        uint8_t *p = CFDataGetMutableBytePtr(d);
        CFRange mdat = CFDataFind(d, CFDataCreate(NULL, (const UInt8 *)"mdat", 4), CFRangeMake(0, CFDataGetLength(d)), 0);
        p[mdat.location + 4 + (CFIndex)((double)(CFDataGetLength(d) - mdat.location - 4) * c->damage)] ^= 0xff;
    }
    FILE *f = fopen(path, "wb");
    fwrite(CFDataGetBytePtr(d), 1, (size_t)CFDataGetLength(d), f);
    fclose(f);

    char px[1100];
    snprintf(px, sizeof px, "%s.px", path);
    f = fopen(px, "wb");
    CGImageSourceRef s = CGImageSourceCreateWithData(d, NULL);
    for (size_t k = 0; k < CGImageSourceGetCount(s) + 2; k++) {
        Layout l;
        CFDataRef pixels = copy_image(copy_nth(s, k), &l);
        fwrite(&l, sizeof l, 1, f);
        if (pixels)
            fwrite(CFDataGetBytePtr(pixels), 1, l.size, f);
    }
    fclose(f);
}

/* The furthest any sample is from its other, in steps of the image's own depth. */
static long
furthest(const uint8_t *a, const uint8_t *b, const Layout *l)
{
    long worst = 0;
    size_t step = l->bpc == 16 ? 2 : l->bpc == 10 ? 4 : 1;
    for (size_t k = 0; k + step <= l->size; k += step) {
        uint32_t x = 0, y = 0;
        memcpy(&x, a + k, step), memcpy(&y, b + k, step);
        for (int c = 0; c < (step == 4 ? 3 : 1); c++) {
            long off = step == 4 ? labs((long)(x >> (10 * c) & 1023) - (long)(y >> (10 * c) & 1023)) : labs((long)x - (long)y);
            worst = off > worst ? off : worst;
        }
    }
    return worst;
}

static long worst[17];

static void
check(const Case *c, const char *path, bool decodes)
{
    run_macos("make", c->name, path);
    char px[1100];
    snprintf(px, sizeof px, "%s.px", path);
    CGDataProviderRef from = CGDataProviderCreateWithFilename(path);
    CGImageSourceRef s = from ? CGImageSourceCreateWithDataProvider(from, NULL) : NULL;
    FILE *f = fopen(px, "rb");
    if (!s || !f) {
        printf("%s: no file\n", c->name);
        return;
    }
    size_t n = CGImageSourceGetCount(s);
    printf("%s: %zu images\n", c->name, n);
    for (size_t k = 0; k < n + 2; k++) {
        Layout mine, theirs;
        CFDataRef d = copy_image(copy_nth(s, k), &mine);
        if (fread(&theirs, sizeof theirs, 1, f) != 1)
            break;
        uint8_t *p = malloc(theirs.size + 1u);
        if (fread(p, 1, theirs.size, f) != theirs.size)
            break;
        const char *what = k < n ? "image" : k == n ? "thumbnail" : "at most 50";
        if (!decodes) {
            /* (thumbnails that would be made of pixels are of another layout then) */
            uint32_t size = theirs.size;
            theirs.size = 0;
            if (d || (k < n && memcmp(&mine, &theirs, sizeof mine)))
                printf("  %s %zu: %ux%u %u/%u info %x, %u bytes without a decoder\n", what, k, mine.w, mine.h, mine.bpc, mine.bpp, mine.info, mine.size);
            theirs.size = size;
        } else if (memcmp(&mine, &theirs, sizeof mine)) {
            printf("  %s %zu: %ux%u %u/%u info %x, %u bytes; macOS's %ux%u %u/%u info %x, %u bytes\n", what, k, mine.w, mine.h, mine.bpc,
                   mine.bpp, mine.info, mine.size, theirs.w, theirs.h, theirs.bpc, theirs.bpp, theirs.info, theirs.size);
        } else if (d && k <= n) {
            long off = furthest(CFDataGetBytePtr(d), p, &mine);
            worst[mine.bpc] = off > worst[mine.bpc] ? off : worst[mine.bpc];
            if (off > 2)
                printf("  %s %zu: off by %ld\n", what, k, off);
        }
        printf("  %s %zu: %ux%u %u/%u info %x %s\n", what, k, theirs.w, theirs.h, theirs.bpc, theirs.bpp, theirs.info,
               theirs.size ? "with data" : "without");
        free(p);
        if (d)
            CFRelease(d);
    }
    fclose(f);
}

int
main(int argc, char **argv)
{
    if (argc == 4 && !strcmp(argv[1], "make")) {
        for (int i = 0; i < kCases; i++)
            if (!strcmp(cases[i].name, argv[2]))
                make(&cases[i], argv[3]);
        return 0;
    }
    drop_module(argc, argv);
    print_loaded();
    bool decodes = can_decode((void *)CGImageSourceCreateWithData);
    char folder[] = "/tmp/finch-heic-XXXXXX", path[64], px[64];
    if (!mkdtemp(folder))
        return 1;
    snprintf(path, sizeof path, "%s/file", folder);
    snprintf(px, sizeof px, "%s.px", path);
    for (int i = 0; i < kCases; i++) {
        check(&cases[i], path, decodes);
        unlink(path), unlink(px);
    }
    rmdir(folder);
    if (decodes)
        fprintf(stderr, "furthest from macOS's: %ld of 255, %ld of 1023, %ld of 65535\n", worst[8], worst[10], worst[16]);
    return 0;
}
