/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* An app's icon from IconServices/FinchIconArt.h (Files' archival folder, or -DART=), as an .iconset for iconutil:
   mkicon FOLDER */
#include <CoreFoundation/CoreFoundation.h>
#include <ImageIO/ImageIO.h>
#include <stdio.h>
#include "../../IconServices/FinchIconArt.h"

#ifndef ART
#define ART FinchArtFolder
#endif

int
main(int argc, char **argv)
{
    static const struct { int points, scale; } sizes[] = {{16, 1}, {16, 2}, {32, 1}, {32, 2}, {128, 1}, {128, 2}, {256, 1}, {256, 2}, {512, 1}, {512, 2}};
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    for (size_t i = 0; argc > 1 && i < sizeof sizes / sizeof *sizes; i++) {
        size_t px = (size_t)(sizes[i].points * sizes[i].scale);
        CGContextRef c = CGBitmapContextCreate(NULL, px, px, 8, 0, srgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
        FinchDrawIconArt(c, ART, CGRectMake(0, 0, px, px));
        CGImageRef im = CGBitmapContextCreateImage(c);
        char path[1024];
        snprintf(path, sizeof path, "%s/icon_%dx%d%s.png", argv[1], sizes[i].points, sizes[i].points, sizes[i].scale == 2 ? "@2x" : "");
        CFURLRef u = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), false);
        CGImageDestinationRef d = CGImageDestinationCreateWithURL(u, CFSTR("public.png"), 1, NULL);
        if (!d)
            return 1;
        CGImageDestinationAddImage(d, im, NULL);
        if (!CGImageDestinationFinalize(d))
            return 1;
        CFRelease(d);
        CFRelease(u);
        CGImageRelease(im);
        CGContextRelease(c);
    }
    CGColorSpaceRelease(srgb);
    return argc > 1 ? 0 : 1;
}
