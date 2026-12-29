/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Metal textures over pixel buffers' surfaces. As on macOS a texture shares the memory of the buffer it's made
 * from, and counts as a use of the surface for as long as it lives: a pool gives the surface to no one else until
 * then. macOS may answer a texture it still has for the same buffer; here every call makes one, which costs
 * little, so nothing is kept in the cache and there is nothing to flush.
 */
#include "CVInternal.h"
#import <CoreVideo/CVMetalTexture.h>
#import <CoreVideo/CVMetalTextureCache.h>
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>

typedef struct {
    CFRuntimeBase base;
    __strong id<MTLTexture> texture;
    IOSurfaceRef surface;
} Texture;

typedef struct {
    CFRuntimeBase base;
    __strong id<MTLDevice> device;
    CFDictionaryRef textureAttributes;
} Cache;

static void
texture_finalize(CFTypeRef object)
{
    Texture *t = (Texture *)object;
    t->texture = nil;
    if (t->surface) {
        IOSurfaceDecrementUseCount(t->surface);
        CFRelease(t->surface);
    }
}

static void
cache_finalize(CFTypeRef object)
{
    Cache *c = (Cache *)object;
    c->device = nil;
    if (c->textureAttributes)
        CFRelease(c->textureAttributes);
}

CV_DEFINE_TYPE(CVMetalTextureCacheGetTypeID, "CVMetalTextureCache", cache_finalize, NULL)
CV_DEFINE_TYPE(CVMetalTextureGetTypeID, "CVMetalTexture", texture_finalize, NULL)

CVReturn
CVMetalTextureCacheCreate(CFAllocatorRef allocator, CFDictionaryRef cacheAttributes, id<MTLDevice> metalDevice, CFDictionaryRef textureAttributes,
                          CVMetalTextureCacheRef *cacheOut)
{
    if (cacheOut)
        *cacheOut = NULL;
    if (!cacheOut || !metalDevice)
        return kCVReturnInvalidArgument;
    Cache *c = (Cache *)cv_create(allocator, CVMetalTextureCacheGetTypeID(), sizeof *c);
    if (!c)
        return kCVReturnAllocationFailed;
    c->device = metalDevice;
    c->textureAttributes = textureAttributes ? CFDictionaryCreateCopy(allocator, textureAttributes) : NULL;
    *cacheOut = (CVMetalTextureCacheRef)c;
    return kCVReturnSuccess;
}

/* An attribute of textures: this one's own, else the cache's for all of its. (macOS passes over one among the cache's own attributes.) */
static id
attribute(const Cache *c, CFDictionaryRef own, NSString *key, Class kind)
{
    CFDictionaryRef from[] = {own, c->textureAttributes};
    for (int i = 0; i < 2; i++) {
        id value = ((__bridge NSDictionary *)from[i])[key];
        if ([value isKindOfClass:kind])
            return value;
    }
    return nil;
}

CVReturn
CVMetalTextureCacheCreateTextureFromImage(CFAllocatorRef allocator, CVMetalTextureCacheRef textureCache, CVImageBufferRef sourceImage,
                                          CFDictionaryRef textureAttributes, MTLPixelFormat pixelFormat, size_t width, size_t height,
                                          size_t planeIndex, CVMetalTextureRef *textureOut)
{
    if (!textureCache || CFGetTypeID(textureCache) != CVMetalTextureCacheGetTypeID() || !sourceImage || !textureOut ||
        CFGetTypeID(sourceImage) != CVPixelBufferGetTypeID())
        return kCVReturnInvalidArgument;
    size_t planes = CVPixelBufferGetPlaneCount(sourceImage);
    if (planeIndex >= (planes ?: 1))
        return kCVReturnInvalidArgument;
    *textureOut = NULL;
    IOSurfaceRef surface = CVPixelBufferGetIOSurface(sourceImage);
    if (!surface)
        return kCVReturnError;
    if (!width || !height)
        return kCVReturnPixelBufferNotMetalCompatible;
    const Cache *c = (const Cache *)textureCache;
    MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:pixelFormat width:width height:height mipmapped:NO];
    NSNumber *usage = attribute(c, textureAttributes, (__bridge NSString *)kCVMetalTextureUsage, NSNumber.class);
    NSNumber *storage = attribute(c, textureAttributes, (__bridge NSString *)kCVMetalTextureStorageMode, NSNumber.class);
    d.usage = usage ? usage.unsignedIntegerValue
                    : MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite | MTLTextureUsageRenderTarget | MTLTextureUsagePixelFormatView;
    d.storageMode = storage ? storage.unsignedIntegerValue : MTLStorageModeManaged;
    id<MTLTexture> made = [c->device newTextureWithDescriptor:d iosurface:surface plane:planeIndex];
    if (!made)
        return kCVReturnPixelBufferNotMetalCompatible;
    Texture *t = (Texture *)cv_create(allocator, CVMetalTextureGetTypeID(), sizeof *t);
    if (!t)
        return kCVReturnAllocationFailed;
    t->texture = made;
    t->surface = (IOSurfaceRef)CFRetain(surface);
    IOSurfaceIncrementUseCount(surface);
    *textureOut = (CVMetalTextureRef)t;
    return kCVReturnSuccess;
}

void
CVMetalTextureCacheFlush(CVMetalTextureCacheRef textureCache, CVOptionFlags options)
{
}

static bool
is_texture(CVMetalTextureRef image)
{
    return image && CFGetTypeID(image) == CVMetalTextureGetTypeID();
}

id<MTLTexture>
CVMetalTextureGetTexture(CVMetalTextureRef image)
{
    return is_texture(image) ? ((Texture *)image)->texture : nil;
}

/* (A surface's first row is the picture's top.) */
Boolean
CVMetalTextureIsFlipped(CVMetalTextureRef image)
{
    return is_texture(image);
}

/* The whole texture, whatever the buffer's clean aperture. */
void
CVMetalTextureGetCleanTexCoords(CVMetalTextureRef image, float lowerLeft[2], float lowerRight[2], float upperRight[2], float upperLeft[2])
{
    if (!is_texture(image))
        return;
    lowerLeft[0] = 0, lowerLeft[1] = 1;
    lowerRight[0] = 1, lowerRight[1] = 1;
    upperRight[0] = 1, upperRight[1] = 0;
    upperLeft[0] = 0, upperLeft[1] = 0;
}
