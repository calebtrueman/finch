/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CGIOSurfaceContext: a bitmap context over an IOSurface's memory. Drawing
 * goes straight there; flushing marks the surface changed, for who shows it.
 * IOSurface sits above CoreGraphics on Finch, so it is looked up when a
 * context is made, as CGDisplayStream does.
 */
#include "CGContextInternal.h"
#include <dispatch/dispatch.h>
#include <dlfcn.h>

#define CG_EXTERN_C extern "C" __attribute__((visibility("default")))

typedef struct __IOSurface *IOSurfaceRef;

static struct {
    int32_t (*lock)(IOSurfaceRef, uint32_t, uint32_t *);
    int32_t (*unlock)(IOSurfaceRef, uint32_t, uint32_t *);
    void *(*base)(IOSurfaceRef);
    size_t (*row)(IOSurfaceRef);
    size_t (*width)(IOSurfaceRef);
    size_t (*height)(IOSurfaceRef);
    bool found;
} surface;

static bool
find_surface(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *lib = dlopen("/System/Library/Frameworks/IOSurface.framework/IOSurface", RTLD_LAZY | RTLD_LOCAL);
        if (!lib)
            return;
        *(void **)&surface.lock = dlsym(lib, "IOSurfaceLock");
        *(void **)&surface.unlock = dlsym(lib, "IOSurfaceUnlock");
        *(void **)&surface.base = dlsym(lib, "IOSurfaceGetBaseAddress");
        *(void **)&surface.row = dlsym(lib, "IOSurfaceGetBytesPerRow");
        *(void **)&surface.width = dlsym(lib, "IOSurfaceGetWidth");
        *(void **)&surface.height = dlsym(lib, "IOSurfaceGetHeight");
        surface.found = surface.lock && surface.unlock && surface.base && surface.row && surface.width && surface.height;
    });
    return surface.found;
}

static void
release_surface(void *info, void *data)
{
    CFRelease((CFTypeRef)info);
}

CG_EXTERN_C CGContextRef
CGIOSurfaceContextCreate(IOSurfaceRef s, size_t width, size_t height, size_t bpc, size_t bpp, CGColorSpaceRef space, uint32_t info)
{
    if (!s || !find_surface() || width > surface.width(s) || height > surface.height(s))
        return NULL;
    surface.lock(s, 0, NULL);
    void *base = surface.base(s);
    CGContextRef c = base ? CGBitmapContextCreateWithData(base, width, height, bpc, surface.row(s), space, info, release_surface,
                                                          (void *)CFRetain((CFTypeRef)s))
                          : NULL;
    surface.unlock(s, 0, NULL);
    if (!c) {
        if (base)
            CFRelease((CFTypeRef)s);
        return NULL;
    }
    if (c->bpp != bpp) {
        CFRelease(c);
        return NULL;
    }
    c->io_surface = s;
    return c;
}

void
CGIOSurfaceContextFlush(CGContextRef c)
{
    surface.lock((IOSurfaceRef)c->io_surface, 0, NULL);
    surface.unlock((IOSurfaceRef)c->io_surface, 0, NULL);
}

CG_EXTERN_C IOSurfaceRef CGIOSurfaceContextGetSurface(CGContextRef c) { return c ? (IOSurfaceRef)c->io_surface : NULL; }
CG_EXTERN_C CGColorSpaceRef CGIOSurfaceContextGetColorSpace(CGContextRef c) { return c && c->io_surface ? c->space : NULL; }
CG_EXTERN_C size_t CGIOSurfaceContextGetBitmapInfo(CGContextRef c) { return c && c->io_surface ? c->info : 0; }

/* (which GPUs a display hangs off; drawing here is the CPU's) */
CG_EXTERN_C void
CGIOSurfaceContextSetDisplayMask(CGContextRef c, uint32_t mask)
{
    if (c)
        c->display_mask = mask;
}

CG_EXTERN_C CGImageRef
CGIOSurfaceContextCreateImage(CGContextRef c)
{
    return c && c->io_surface ? CGBitmapContextCopyImage(c) : NULL;
}

/* What the surface holds now. (Apple's shares its memory until the context draws again.) */
CG_EXTERN_C CGImageRef
CGIOSurfaceContextCreateImageReference(CGContextRef c)
{
    return CGIOSurfaceContextCreateImage(c);
}
