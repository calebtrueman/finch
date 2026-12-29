/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* CoreVideo's Metal textures: which pixel buffers give one, what it is, its live memory, and how it counts as a use of the surface. No shaders. */
#import "metal-device.h"
#import <CoreVideo/CoreVideo.h>
#import <Foundation/Foundation.h>
#import <IOSurface/IOSurface.h>

static NSDictionary *const kNone = nil;

static CVPixelBufferRef
buffer(OSType format, BOOL surface)
{
    CVPixelBufferRef p = NULL;
    NSDictionary *with = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}, (id)kCVPixelBufferMetalCompatibilityKey : @YES};
    CVPixelBufferCreate(NULL, 64, 48, format, (__bridge CFDictionaryRef)(surface ? with : @{}), &p);
    return p;
}

static CVMetalTextureRef
texture(CVMetalTextureCacheRef cache, CVPixelBufferRef p, NSDictionary *attributes, CVReturn *e)
{
    CVMetalTextureRef x = NULL;
    CVReturn r = CVMetalTextureCacheCreateTextureFromImage(NULL, cache, p, (__bridge CFDictionaryRef)attributes, MTLPixelFormatBGRA8Unorm, 64, 48, 0, &x);
    if (e)
        *e = r;
    return x;
}

static void
formats(CVMetalTextureCacheRef cache)
{
    static const struct { const char *name; OSType format; MTLPixelFormat as; size_t width, height, plane; BOOL surface; } cases[] = {
        {"BGRA", 'BGRA', MTLPixelFormatBGRA8Unorm, 64, 48, 0, YES},
        {"BGRA as sRGB", 'BGRA', MTLPixelFormatBGRA8Unorm_sRGB, 64, 48, 0, YES},
        {"a smaller texture", 'BGRA', MTLPixelFormatBGRA8Unorm, 32, 24, 0, YES},
        {"a wider texture", 'BGRA', MTLPixelFormatBGRA8Unorm, 128, 48, 0, YES},
        {"no width", 'BGRA', MTLPixelFormatBGRA8Unorm, 0, 48, 0, YES},
        {"plane 1 of a buffer without planes", 'BGRA', MTLPixelFormatBGRA8Unorm, 64, 48, 1, YES},
        {"BGRA as R8", 'BGRA', MTLPixelFormatR8Unorm, 64, 48, 0, YES},
        {"BGRA as half floats", 'BGRA', MTLPixelFormatRGBA16Float, 64, 48, 0, YES},
        {"no surface", 'BGRA', MTLPixelFormatBGRA8Unorm, 64, 48, 0, NO},
        {"luma", '420v', MTLPixelFormatR8Unorm, 64, 48, 0, YES},
        {"chroma", '420v', MTLPixelFormatRG8Unorm, 32, 24, 1, YES},
        {"a plane past the last", '420v', MTLPixelFormatRG8Unorm, 32, 24, 2, YES},
        {"ten bit luma", 'x420', MTLPixelFormatR16Unorm, 64, 48, 0, YES},
        {"ten bit chroma", 'x420', MTLPixelFormatRG16Unorm, 32, 24, 1, YES},
        {"half floats", 'RGhA', MTLPixelFormatRGBA16Float, 64, 48, 0, YES},
        {"one component", 'L008', MTLPixelFormatR8Unorm, 64, 48, 0, YES},
    };
    for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
        CVPixelBufferRef p = buffer(cases[i].format, cases[i].surface);
        CVMetalTextureRef x = (CVMetalTextureRef)kCFNull;
        CVReturn r = CVMetalTextureCacheCreateTextureFromImage(NULL, cache, p, NULL, cases[i].as, cases[i].width, cases[i].height, cases[i].plane, &x);
        printf("%s: %d", cases[i].name, r);
        if (x && x != (CVMetalTextureRef)kCFNull) {
            id<MTLTexture> t = CVMetalTextureGetTexture(x);
            printf(", %lux%lu, format %lu, usage %lu, storage %lu, type %lu, plane %lu, the buffer's surface %d", t.width, t.height, t.pixelFormat,
                   t.usage, t.storageMode, t.textureType, t.iosurfacePlane, t.iosurface == CVPixelBufferGetIOSurface(p));
            CFRelease(x);
        } else
            printf(", %s", x ? "untouched" : "NULL");
        printf("\n");
        CVPixelBufferRelease(p);
    }
}

int
main(void)
{
    @autoreleasepool {
        id<MTLDevice> device = TEST_DEVICE();
        CVMetalTextureCacheRef cache = NULL, none = NULL;
        printf("a cache: %d\n", CVMetalTextureCacheCreate(NULL, NULL, device, NULL, &cache));
        id<MTLDevice> no = nil;
        printf("without a device: %d %d\n", CVMetalTextureCacheCreate(NULL, NULL, no, NULL, &none), none != NULL);
        printf("the types: %s, %s\n", [CFBridgingRelease(CFCopyTypeIDDescription(CVMetalTextureCacheGetTypeID())) UTF8String],
               [CFBridgingRelease(CFCopyTypeIDDescription(CVMetalTextureGetTypeID())) UTF8String]);
        formats(cache);

        CVPixelBufferRef p = buffer('BGRA', YES);
        CVBufferSetAttachment(p, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(p, kCVImageBufferCleanApertureKey, (__bridge CFDictionaryRef)@{
            (id)kCVImageBufferCleanApertureWidthKey : @32, (id)kCVImageBufferCleanApertureHeightKey : @24,
            (id)kCVImageBufferCleanApertureHorizontalOffsetKey : @4, (id)kCVImageBufferCleanApertureVerticalOffsetKey : @2}, kCVAttachmentMode_ShouldPropagate);
        CVMetalTextureRef x = texture(cache, p, kNone, NULL);
        float c[8] = {0};
        CVMetalTextureGetCleanTexCoords(x, c, c + 2, c + 4, c + 6);
        printf("corners: %g %g, %g %g, %g %g, %g %g; flipped %d\n", c[0], c[1], c[2], c[3], c[4], c[5], c[6], c[7], CVMetalTextureIsFlipped(x));
        CFTypeRef attachment = CVBufferCopyAttachment(x, kCVImageBufferColorPrimariesKey, NULL);
        printf("attachments go along: %d\n", attachment != NULL);

        CVPixelBufferLockBaseAddress(p, 0);
        *(uint32_t *)CVPixelBufferGetBaseAddress(p) = 0x11223344;
        CVPixelBufferUnlockBaseAddress(p, 0);
        uint32_t v = 0;
        [CVMetalTextureGetTexture(x) getBytes:&v bytesPerRow:256 fromRegion:MTLRegionMake2D(0, 0, 1, 1) mipmapLevel:0];
        printf("the same memory: %x\n", v);
        printf("a pixel buffer is no texture: %d %d\n", CVMetalTextureGetTexture((CVMetalTextureRef)p) == nil, CVMetalTextureIsFlipped((CVMetalTextureRef)p));
        CFRelease(x);

        NSDictionary *asked = @{(id)kCVMetalTextureUsage : @(MTLTextureUsageShaderRead), (id)kCVMetalTextureStorageMode : @(MTLStorageModeShared)};
        CVMetalTextureCacheRef other = NULL;
        CVMetalTextureCacheCreate(NULL, (__bridge CFDictionaryRef)asked, device, NULL, &other);
        x = texture(other, p, kNone, NULL);
        printf("usage and storage by the cache: %lu %lu\n", CVMetalTextureGetTexture(x).usage, CVMetalTextureGetTexture(x).storageMode);
        CFRelease(x), CFRelease(other), other = NULL;
        CVMetalTextureCacheCreate(NULL, NULL, device, (__bridge CFDictionaryRef)asked, &other);
        x = texture(other, p, kNone, NULL);
        printf("by the cache, for its textures: %lu %lu\n", CVMetalTextureGetTexture(x).usage, CVMetalTextureGetTexture(x).storageMode);
        CFRelease(x), CFRelease(other);
        x = texture(cache, p, asked, NULL);
        printf("by the texture: %lu %lu\n", CVMetalTextureGetTexture(x).usage, CVMetalTextureGetTexture(x).storageMode);
        CFRelease(x);
        CVPixelBufferRelease(p);

        /* uses of the surface */
        p = buffer('BGRA', YES);
        IOSurfaceRef s = (IOSurfaceRef)CFRetain(CVPixelBufferGetIOSurface(p));
        /* (how many two textures count as isn't the same twice on macOS) */
        printf("uses: a buffer %d", IOSurfaceGetUseCount(s));
        x = texture(cache, p, kNone, NULL);
        CVMetalTextureRef y = texture(cache, p, kNone, NULL);
        printf(", textures too %d", IOSurfaceGetUseCount(s) > 1);
        CFRelease(y);
        CVPixelBufferRelease(p);
        printf(", only a texture %d", IOSurfaceGetUseCount(s));
        CFRelease(x);
        CVMetalTextureCacheFlush(cache, 0);
        printf(", nothing %d\n", IOSurfaceGetUseCount(s));
        p = NULL;
        CVPixelBufferCreateWithIOSurface(NULL, s, NULL, &p);
        printf("a buffer for a surface: %d", IOSurfaceGetUseCount(s));
        CVPixelBufferRelease(p);
        printf(", released %d\n", IOSurfaceGetUseCount(s));
        CFRelease(s);

        CVPixelBufferPoolRef pool = NULL;
        CVPixelBufferPoolCreate(NULL, NULL, (__bridge CFDictionaryRef)@{(id)kCVPixelBufferWidthKey : @64, (id)kCVPixelBufferHeightKey : @48,
            (id)kCVPixelBufferPixelFormatTypeKey : @((int)'BGRA'), (id)kCVPixelBufferIOSurfacePropertiesKey : @{}}, &pool);
        CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &p);
        IOSurfaceID first = IOSurfaceGetID(CVPixelBufferGetIOSurface(p));
        x = texture(cache, p, kNone, NULL);
        CVPixelBufferRelease(p);
        CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &p);
        printf("a pool gives a surface again while a texture shows it: %d", IOSurfaceGetID(CVPixelBufferGetIOSurface(p)) == first);
        CVPixelBufferRef q = NULL;
        CFRelease(x);
        CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &q);
        printf(", when it's gone: %d\n", IOSurfaceGetID(CVPixelBufferGetIOSurface(q)) == first);
        CVPixelBufferRelease(p), CVPixelBufferRelease(q), CVPixelBufferPoolRelease(pool);
        CFRelease(cache);
    }
    return 0;
}
