/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SDR's white in PQ and HLG (203 nits), HDR brought below white in SDR, the display curve
 * of BT.709 and BT.2020, and reference white tone mapping: matched colours, drawn images
 * and fills. Compared with macOS.
 */
#include <CoreGraphics/CoreGraphics.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <string.h>

static const CGFloat colours[][3] = {{1, 1, 1}, {.5, .5, .5}, {.2, .5, .8}, {0, 0, 0}, {.9, .1, .05}, {.75, .75, .75}, {.02, .04, .06}};
enum { COLOURS = sizeof colours / sizeof *colours };

static void
match(const char *name, CFStringRef from, CFStringRef to, int first)
{
    CGColorSpaceRef a = CGColorSpaceCreateWithName(from), b = CGColorSpaceCreateWithName(to);
    printf("%s:", name);
    for (int i = first; i < COLOURS; i++) {
        CGFloat in[4] = {colours[i][0], colours[i][1], colours[i][2], 1};
        CGColorRef c = CGColorCreate(a, in), m = CGColorCreateCopyByMatchingToColorSpace(b, kCGRenderingIntentDefault, c, NULL);
        const CGFloat *v = CGColorGetComponents(m);
        printf(" (%.2f %.2f %.2f)", v[0] + 0.0, v[1] + 0.0, v[2] + 0.0);
        CGColorRelease(c);
        CGColorRelease(m);
    }
    puts("");
    CGColorSpaceRelease(a);
    CGColorSpaceRelease(b);
}

/* Greys of an image and of fills, in 8 bits. */
static void
draw(const char *name, CFStringRef from, CFStringRef to)
{
    enum { N = 9 };
    CGColorSpaceRef a = CGColorSpaceCreateWithName(from), b = CGColorSpaceCreateWithName(to);
    float in[N][4];
    for (int i = 0; i < N; i++)
        in[i][0] = in[i][1] = in[i][2] = i / (float)(N - 1), in[i][3] = 1;
    CGBitmapInfo floats = (CGBitmapInfo)((uint32_t)kCGImageAlphaPremultipliedLast | kCGBitmapFloatComponents | kCGBitmapByteOrder32Little);
    CGDataProviderRef p = CGDataProviderCreateWithData(NULL, in, sizeof in, NULL);
    CGImageRef image = CGImageCreate(N, 1, 32, 128, sizeof in, a, floats, p, NULL, false, kCGRenderingIntentDefault);
    unsigned char out[2][N][4];
    memset(out, 0, sizeof out);
    CGContextRef c = CGBitmapContextCreate(out, N, 2, 8, sizeof out[0], b, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGContextSetInterpolationQuality(c, kCGInterpolationNone);
    CGContextDrawImage(c, CGRectMake(0, 1, N, 1), image);
    for (int i = 0; i < N; i++) {
        CGFloat v[4] = {in[i][0], in[i][0], in[i][0], 1};
        CGColorRef colour = CGColorCreate(a, v);
        CGContextSetFillColorWithColor(c, colour);
        CGContextFillRect(c, CGRectMake(i, 0, 1, 1));
        CGColorRelease(colour);
    }
    for (int row = 0; row < 2; row++) {
        printf("%s %s:", name, row ? "filled" : "drawn");
        for (int i = 0; i < N; i++)
            printf(" %d", (out[row][i][1] + 4) / 8);
        puts("");
    }
    CGContextRelease(c);
    CGImageRelease(image);
    CGDataProviderRelease(p);
    CGColorSpaceRelease(a);
    CGColorSpaceRelease(b);
}

static void
tone(float from, float to)
{
    CGColorSpaceRef s = CGColorSpaceCreateWithName(kCGColorSpaceExtendedLinearSRGB);
    CGColorConversionInfoRef info =
        CGColorConversionInfoCreateForToneMapping(s, from, s, to, kCGToneMappingReferenceWhiteBased, NULL, NULL);
    CGColorBufferFormat f = {0, (CGBitmapInfo)((uint32_t)kCGImageAlphaPremultipliedLast | kCGBitmapFloatComponents | kCGBitmapByteOrder32Little), 32, 128, 16};
    printf("tone %.2f to %.2f:", from, to);
    const float light[] = {.01f, .1f, .5f, 1};
    for (int i = 0; i < 5; i++) {
        float v = i < 4 ? light[i] : from, in[4] = {v, v, v, 1}, out[4] = {0};
        CGColorConversionInfoConvertData(info, 1, 1, out, f, in, f, NULL);
        printf(" %.3f", out[0]);
    }
    puts("");
    CFRelease(info);
    CGColorSpaceRelease(s);
}

/* A conversion of whole buffers has rules of its own: PQ and HLG end at white as BT.2390 says where the space does, floats
   beyond what isn't extended are clamped, and Lab is 0...1. */
static void
buffers(const char *what, CFStringRef from, CFStringRef to)
{
    CGColorSpaceRef a = CGColorSpaceCreateWithName(from), b = CGColorSpaceCreateWithName(to);
    CGColorConversionInfoRef info = CGColorConversionInfoCreate(a, b);
    const float in[8][4] = {{.25f, .25f, .25f, 1}, {.5f, .5f, .5f, 1}, {.6f, .6f, .6f, 1}, {.7f, .6f, .4f, 1}, {.2f, .2f, .65f, 1}, {.5f, .3f, .1f, 1}, {1.1f, 1.1f, 1.1f, 1}, {-.25f, .5f, .5f, 1}};
    float out[8][4] = {{0}};
    CGColorBufferFormat f = {0, (CGBitmapInfo)((uint32_t)kCGImageAlphaLast | kCGBitmapFloatComponents | kCGBitmapByteOrder32Little), 32, 128, sizeof in};
    printf("buffer, %s %d:", what, CGColorConversionInfoConvertData(info, 8, 1, out, f, in, f, NULL));
    for (int i = 0; i < 8; i++)
        printf(" %.2f,%.2f,%.2f", out[i][0] + 0.f, out[i][1] + 0.f, out[i][2] + 0.f);
    puts("");
    CFRelease(info);
    CGColorSpaceRelease(a);
    CGColorSpaceRelease(b);
}

int
main(void)
{
    Dl_info where;
    if (dladdr((void *)CGColorCreateCopyByMatchingToColorSpace, &where))
        fprintf(stderr, "CoreGraphics: %s\n", where.dli_fname);

    match("sRGB to 709 PQ", kCGColorSpaceSRGB, kCGColorSpaceITUR_709_PQ, 0);
    match("sRGB to 2100 PQ", kCGColorSpaceSRGB, kCGColorSpaceITUR_2100_PQ, 0);
    match("sRGB to P3 PQ", kCGColorSpaceSRGB, kCGColorSpaceDisplayP3_PQ, 0);
    match("sRGB to 2100 HLG", kCGColorSpaceSRGB, kCGColorSpaceITUR_2100_HLG, 0);
    match("extended linear to 2100 PQ", kCGColorSpaceExtendedLinearSRGB, kCGColorSpaceITUR_2100_PQ, 0);
    match("extended linear to 2100 HLG", kCGColorSpaceExtendedLinearSRGB, kCGColorSpaceITUR_2100_HLG, 0);
    match("2100 PQ to sRGB", kCGColorSpaceITUR_2100_PQ, kCGColorSpaceSRGB, 0);
    match("2100 HLG to sRGB", kCGColorSpaceITUR_2100_HLG, kCGColorSpaceSRGB, 0);
    match("2100 PQ to extended sRGB", kCGColorSpaceITUR_2100_PQ, kCGColorSpaceExtendedSRGB, 1);
    match("2100 HLG to extended sRGB", kCGColorSpaceITUR_2100_HLG, kCGColorSpaceExtendedSRGB, 0);
    match("2100 HLG to 2100 PQ", kCGColorSpaceITUR_2100_HLG, kCGColorSpaceITUR_2100_PQ, 0);

    match("sRGB to 709", kCGColorSpaceSRGB, kCGColorSpaceITUR_709, 0);
    match("709 to sRGB", kCGColorSpaceITUR_709, kCGColorSpaceSRGB, 0);
    match("sRGB to 2020", kCGColorSpaceSRGB, kCGColorSpaceITUR_2020, 0);
    match("2020 to sRGB", kCGColorSpaceITUR_2020, kCGColorSpaceSRGB, 0);
    match("sRGB to CoreMedia 709", kCGColorSpaceSRGB, kCGColorSpaceCoreMedia709, 0);
    match("709 to 2100 PQ", kCGColorSpaceITUR_709, kCGColorSpaceITUR_2100_PQ, 0);

    draw("PQ in sRGB", kCGColorSpaceITUR_2100_PQ, kCGColorSpaceSRGB);
    draw("HLG in sRGB", kCGColorSpaceITUR_2100_HLG, kCGColorSpaceSRGB);
    draw("sRGB in PQ", kCGColorSpaceSRGB, kCGColorSpaceITUR_2100_PQ);
    draw("sRGB in HLG", kCGColorSpaceSRGB, kCGColorSpaceITUR_2100_HLG);
    draw("709 in sRGB", kCGColorSpaceITUR_709, kCGColorSpaceSRGB);
    draw("sRGB in 709", kCGColorSpaceSRGB, kCGColorSpaceITUR_709);

    tone(1.5f, 1);
    tone(2, 1);
    tone(3, 2);
    tone(1000 / 203.f, 1);
    tone(1000 / 203.f, 2);
    tone(10000 / 203.f, 1);

    buffers("PQ to sRGB", kCGColorSpaceITUR_2100_PQ, kCGColorSpaceSRGB);
    buffers("PQ to P3", kCGColorSpaceITUR_2100_PQ, kCGColorSpaceDisplayP3);
    buffers("PQ to linear", kCGColorSpaceITUR_2100_PQ, kCGColorSpaceExtendedLinearSRGB);
    buffers("HLG to sRGB", kCGColorSpaceITUR_2100_HLG, kCGColorSpaceSRGB);
    buffers("HLG to linear", kCGColorSpaceITUR_2100_HLG, kCGColorSpaceExtendedLinearSRGB);
    buffers("HLG to P3 HLG", kCGColorSpaceITUR_2100_HLG, kCGColorSpaceDisplayP3_HLG);
    buffers("P3 to extended sRGB", kCGColorSpaceDisplayP3, kCGColorSpaceExtendedSRGB);
    buffers("Lab to sRGB", kCGColorSpaceGenericLab, kCGColorSpaceSRGB);
    buffers("sRGB to Lab", kCGColorSpaceSRGB, kCGColorSpaceGenericLab);
    return 0;
}
