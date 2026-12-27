/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * IOSurfaces as layers' contents: an image over the surface's own memory for the formats
 * CoreGraphics reads, and converted once per change of the surface for the ones it doesn't
 * (biplanar YCbCr, video's).
 */
#import "CAPlay_Finch.h"
#import <objc/runtime.h>
#include <dlfcn.h>

IOSurfaceRef
FinchContentsSurface(id contents)
{
    CFTypeID type = CFGetTypeID((CFTypeRef)contents);
    if (type == IOSurfaceGetTypeID())
        return (IOSurfaceRef)contents;
    if (type == CGImageGetTypeID())
        return NULL;
    /* (CoreVideo's pixel buffers: only a process that has CoreVideo has one) */
    static CFTypeID (*pixel_buffer_type)(void);
    static IOSurfaceRef (*pixel_buffer_surface)(CFTypeRef);
    if (!pixel_buffer_type) {
        CFTypeID (*t)(void) = (CFTypeID(*)(void))dlsym(RTLD_DEFAULT, "CVPixelBufferGetTypeID");
        pixel_buffer_surface = (IOSurfaceRef(*)(CFTypeRef))dlsym(RTLD_DEFAULT, "CVPixelBufferGetIOSurface");
        if (!t || !pixel_buffer_surface)
            return NULL;
        pixel_buffer_type = t;
    }
    return type == pixel_buffer_type() ? pixel_buffer_surface((CFTypeRef)contents) : NULL;
}

/* A surface's colour space, from its attachment: a name, a profile or a property list. */
static CGColorSpaceRef
surface_space(IOSurfaceRef s, CGColorSpaceRef untagged)
{
    static NSMutableDictionary *known;
    static CGColorSpaceRef srgb;
    id value = [(id)IOSurfaceCopyValue(s, CFSTR("IOSurfaceColorSpace")) autorelease];
    FinchLayerLock();
    if (!srgb) {
        srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        known = [[NSMutableDictionary alloc] init];
    }
    CGColorSpaceRef space = NULL;
    if (value) {
        space = (CGColorSpaceRef)known[value];
        if (!space) {
            space = [value isKindOfClass:[NSString class]] ? CGColorSpaceCreateWithName((CFStringRef)value)
                    : [value isKindOfClass:[NSData class]] ? CGColorSpaceCreateWithICCData((CFDataRef)value)
                                                           : CGColorSpaceCreateWithPropertyList((CFPropertyListRef)value);
            if (space && CGColorSpaceGetModel(space) == kCGColorSpaceModelRGB) {
                if ([known count] > 16)
                    [known removeAllObjects];
                known[value] = (id)space;
                [(id)space autorelease];
            } else {
                CGColorSpaceRelease(space);
                space = NULL;
            }
        }
    }
    space = space ?: untagged ?: srgb;
    CGColorSpaceRetain(space);
    FinchLayerUnlock();
    return space;
}

static void
release_info(void *p, void *info)
{
    CFRelease(info);
}

static const void *
retain_info(const void *info)
{
    return CFRetain(info);
}

static CGImageRef
image_over(CFTypeRef owner, const void *base, size_t w, size_t h, size_t bpc, size_t bpp, size_t row, CGColorSpaceRef space, CGBitmapInfo info)
{
    CFAllocatorContext ctx = {0, (void *)owner, retain_info, CFRelease, NULL, NULL, NULL, release_info, NULL};
    CFAllocatorRef keep = CFAllocatorCreate(NULL, &ctx); /* (whose "freeing" gives the surface up) */
    CFRetain(owner);
    CFDataRef data = CFDataCreateWithBytesNoCopy(NULL, base, (CFIndex)(row * (h - 1) + (w * bpp + 7) / 8), keep);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData(data);
    CGImageRef image = CGImageCreate(w, h, bpc, bpp, row, space, info, provider, NULL, true, kCGRenderingIntentDefault);
    CGDataProviderRelease(provider);
    CFRelease(data);
    CFRelease(keep);
    return image;
}

enum { kMostPixels = 16384 }; /* a side */

static inline uint8_t
clamp(int v)
{
    return v < 0 ? 0 : v > 255 ? 255 : (uint8_t)v;
}

/* 4:2:0, a plane of Y and one of CbCr, to BGRA (each chroma sample for its four pixels). */
static CFDataRef
convert_420(IOSurfaceRef s, BOOL full)
{
    size_t w = IOSurfaceGetWidthOfPlane(s, 0), h = IOSurfaceGetHeightOfPlane(s, 0);
    size_t cw = IOSurfaceGetWidthOfPlane(s, 1), ch = IOSurfaceGetHeightOfPlane(s, 1);
    size_t yrow = IOSurfaceGetBytesPerRowOfPlane(s, 0), crow = IOSurfaceGetBytesPerRowOfPlane(s, 1);
    const uint8_t *luma = IOSurfaceGetBaseAddressOfPlane(s, 0), *chroma = IOSurfaceGetBaseAddressOfPlane(s, 1);
    if (IOSurfaceGetPlaneCount(s) != 2 || cw * 2 < w || ch * 2 < h || yrow < w || crow < cw * 2 || w > kMostPixels || h > kMostPixels)
        return NULL;
    for (size_t i = 0; i < 2; i++) /* (see FinchSurfaceCreateImage) */
        if (IOSurfaceGetElementWidthOfPlane(s, i) != 1 || IOSurfaceGetElementHeightOfPlane(s, i) != 1)
            return NULL;
    /* the matrix the surface names (Rec. 709 if none), as fractions of 65536 */
    NSString *matrix = [[(id)IOSurfaceCopyValue(s, CFSTR("IOSurfaceYCbCrMatrix")) autorelease] description];
    double kr = 0.2126, kb = 0.0722;
    if ([matrix rangeOfString:@"601"].length) kr = 0.299, kb = 0.114;
    else if ([matrix rangeOfString:@"2020"].length) kr = 0.2627, kb = 0.0593;
    else if ([matrix rangeOfString:@"240M"].length) kr = 0.212, kb = 0.087;
    double kg = 1 - kr - kb, ys = full ? 1 : 255.0 / 219, cs = full ? 1 : 255.0 / 224;
    const int yf = (int)(ys * 65536), y0 = full ? 0 : 16;
    const int rv = (int)(2 * (1 - kr) * cs * 65536), bu = (int)(2 * (1 - kb) * cs * 65536);
    const int gu = (int)(2 * (1 - kb) * kb / kg * cs * 65536), gv = (int)(2 * (1 - kr) * kr / kg * cs * 65536);
    CFMutableDataRef out = CFDataCreateMutable(NULL, (CFIndex)(w * h * 4));
    CFDataSetLength(out, (CFIndex)(w * h * 4));
    uint8_t *pixels = CFDataGetMutableBytePtr(out);
    dispatch_apply((h + 63) / 64, DISPATCH_APPLY_AUTO, ^(size_t band) {
        for (size_t y = band * 64; y < MIN(h, band * 64 + 64); y++) {
            const uint8_t *l = luma + y * yrow, *c = chroma + y / 2 * crow;
            uint8_t *p = pixels + y * w * 4;
            for (size_t x = 0; x < w; x++, p += 4) {
                int Y = (l[x] - y0) * yf + 32768, u = c[x & ~(size_t)1] - 128, v = c[x | 1] - 128;
                p[0] = clamp((Y + bu * u) >> 16);
                p[1] = clamp((Y - gu * u - gv * v) >> 16);
                p[2] = clamp((Y + rv * v) >> 16);
                p[3] = 255;
            }
        }
    });
    return out;
}

/* What was converted, kept with the surface until its seed moves on. */
@interface FinchConverted : NSObject {
@public
    uint32_t seed;
    CGImageRef image;
}
@end
@implementation FinchConverted
- (void)dealloc
{
    CGImageRelease(image);
    [super dealloc];
}
@end

CGImageRef
FinchSurfaceCreateImage(IOSurfaceRef s, BOOL opaque, CGColorSpaceRef untagged)
{
    size_t w = IOSurfaceGetWidth(s), h = IOSurfaceGetHeight(s), row = IOSurfaceGetBytesPerRow(s), bpe = IOSurfaceGetBytesPerElement(s);
    const void *base = IOSurfaceGetBaseAddress(s);
    size_t bpc = 8, bpp = 32;
    CGBitmapInfo info;
    switch (IOSurfaceGetPixelFormat(s)) {
    case 'BGRA':
    case 0:
        info = kCGBitmapByteOrder32Little | (opaque ? kCGImageAlphaNoneSkipFirst : kCGImageAlphaPremultipliedFirst);
        break;
    case 'RGBA':
        info = kCGBitmapByteOrder32Big | (opaque ? kCGImageAlphaNoneSkipLast : kCGImageAlphaPremultipliedLast);
        break;
    case 'ARGB':
        info = kCGBitmapByteOrder32Big | (opaque ? kCGImageAlphaNoneSkipFirst : kCGImageAlphaPremultipliedFirst);
        break;
    case 'RGhA':
        bpc = 16, bpp = 64;
        info = kCGBitmapFloatComponents | kCGBitmapByteOrder16Little | (opaque ? kCGImageAlphaNoneSkipLast : kCGImageAlphaPremultipliedLast);
        break;
    case 'l10r':
        bpc = 10;
        info = kCGImagePixelFormatRGB101010 | kCGBitmapByteOrder32Little | (opaque ? kCGImageAlphaNoneSkipFirst : kCGImageAlphaPremultipliedFirst);
        break;
    case '420v':
    case '420f': {
        static const char key;
        FinchConverted *had = [[objc_getAssociatedObject((id)s, &key) retain] autorelease];
        uint32_t seed = IOSurfaceGetSeed(s);
        if (!had || had->seed != seed) {
            CFDataRef data = convert_420(s, IOSurfaceGetPixelFormat(s) == '420f');
            if (!data)
                return NULL;
            size_t vw = IOSurfaceGetWidthOfPlane(s, 0), vh = IOSurfaceGetHeightOfPlane(s, 0);
            CGColorSpaceRef space = surface_space(s, untagged);
            had = [[[FinchConverted alloc] init] autorelease];
            had->seed = seed;
            had->image = image_over(data, CFDataGetBytePtr(data), vw, vh, 8, 32, vw * 4, space, kCGBitmapByteOrder32Little | (CGBitmapInfo)kCGImageAlphaNoneSkipFirst);
            CGColorSpaceRelease(space);
            CFRelease(data);
            objc_setAssociatedObject((id)s, &key, had, OBJC_ASSOCIATION_RETAIN);
        }
        return CGImageRetain(had->image);
    }
    default:
        return NULL;
    }
    /* (a surface may be another process's, which said what it is: its memory holds its rows of
       elements, which are its pixels only if each is one, and it has no planes) */
    if (bpe * 8 != bpp || row < w * bpe || !base || IOSurfaceGetPlaneCount(s) || IOSurfaceGetElementWidth(s) != 1 ||
        IOSurfaceGetElementHeight(s) != 1 || w > kMostPixels || h > kMostPixels)
        return NULL;
    CGColorSpaceRef space = surface_space(s, untagged);
    CGImageRef image = image_over(s, base, w, h, bpc, bpp, row, space, info);
    CGColorSpaceRelease(space);
    return image;
}
