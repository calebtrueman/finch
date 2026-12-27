/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-metal-layer-test: what shows Metal's drawings, without a window: CAMetalLayer's state,
 * drawables and presenting, MTKView's passes and when it draws, and MTKTextureLoader's textures.
 * On Finch it asks for the software device.
 */
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#import <IOSurface/IOSurface.h>
#import <MetalKit/MetalKit.h>
#import <QuartzCore/QuartzCore.h>
#include <dlfcn.h>

static id<MTLDevice> dev;

/* --- the layer --- */

static const char *
space_name(CGColorSpaceRef space)
{
    NSString *name = space ? CFBridgingRelease(CGColorSpaceCopyName(space)) : @"none";
    return name.UTF8String;
}
static void
drawable(const char *what, id<CAMetalDrawable> d)
{
    id<MTLTexture> t = d.texture;
    printf("%s: %d, %lux%lu, format %lu, usage %lu, storage %lu, only a target %d, on a surface %d, id %lu, time %g, layer %d, %s\n", what, d != nil, (unsigned long)t.width,
           (unsigned long)t.height, (unsigned long)t.pixelFormat, (unsigned long)t.usage, (unsigned long)t.storageMode, t.framebufferOnly, t.iosurface != NULL,
           (unsigned long)d.drawableID, d.presentedTime, d.layer != nil, t.label.UTF8String);
}

static void
layers(void)
{
    puts("--- the layer");
    CAMetalLayer *l = [CAMetalLayer layer];
    printf("size %g, most %lu, format %lu, device %d, opaque %d, only targets %d, sync %d, timeout %d, transaction %d, space %s\n", l.drawableSize.width,
           (unsigned long)l.maximumDrawableCount, (unsigned long)l.pixelFormat, l.device != nil, l.opaque, l.framebufferOnly, l.displaySyncEnabled,
           l.allowsNextDrawableTimeout, l.presentsWithTransaction, space_name(l.colorspace));
    drawable("no device", [l nextDrawable]);
    l.device = dev;
    drawable("no size", [l nextDrawable]);
    static const CGSize sizes[] = {{16.6, 8}, {-5, 8}, {20000, 8}, {0.5, 8}, {16384, 1}, {16, 8}};
    for (int i = 0; i < 6; i++) {
        l.drawableSize = sizes[i];
        printf("size %g %g\n", l.drawableSize.width, l.drawableSize.height);
    }
    drawable("a target", [l nextDrawable]);
    l.framebufferOnly = NO;
    id<CAMetalDrawable> kept = [l nextDrawable];
    drawable("any use", kept);
    printf("its texture stays %d\n", kept.texture == kept.texture);
    l.drawableSize = CGSizeMake(32, 8);
    drawable("another size", [l nextDrawable]);
    for (NSUInteger f = 0; f < 700; f++) {
        @try {
            l.pixelFormat = f;
            printf("format %lu, %s\n", (unsigned long)f, space_name(l.colorspace));
        } @catch (NSException *e) {
            if (f == MTLPixelFormatRGBA32Float)
                printf("%s: %s\n", e.name.UTF8String, e.reason.UTF8String);
        }
    }
    CGColorSpaceRef p3 = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3);
    l.colorspace = p3, l.pixelFormat = MTLPixelFormatRGBA16Float;
    printf("%s\n", space_name(l.colorspace));
    l.colorspace = nil;
    printf("%s\n", space_name(l.colorspace));
    CGColorSpaceRelease(p3);
    for (NSUInteger n = 1; n < 5; n++) {
        @try {
            l.maximumDrawableCount = n;
            printf("most %lu\n", (unsigned long)l.maximumDrawableCount);
        } @catch (NSException *e) {
            printf("%s: %s\n", e.name.UTF8String, e.reason.UTF8String);
        }
    }

    /* Frames. */
    l.pixelFormat = MTLPixelFormatBGRA8Unorm;
    id<MTLCommandQueue> queue = [dev newCommandQueue];
    __block int told = 0, itself = 0;
    for (int i = 0; i < 6; i++) {
        @autoreleasepool {
            id<CAMetalDrawable> d = [l nextDrawable];
            NSUInteger number = d.drawableID;
            [d addPresentedHandler:^(id<MTLDrawable> which) { told++, itself += which.drawableID == number && which.presentedTime == 0; }];
            MTLRenderPassDescriptor *r = [MTLRenderPassDescriptor new];
            r.colorAttachments[0].texture = d.texture, r.colorAttachments[0].loadAction = MTLLoadActionClear, r.colorAttachments[0].storeAction = MTLStoreActionStore;
            r.colorAttachments[0].clearColor = MTLClearColorMake(i / 5.0, 0.5, 0, 1);
            id<MTLCommandBuffer> b = [queue commandBuffer];
            [[b renderCommandEncoderWithDescriptor:r] endEncoding];
            if (i != 3)
                [b presentDrawable:d];
            [b commit];
            if (i == 3)
                [d present];
            [b waitUntilCompleted];
            [CATransaction flush];
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
        }
    }
    /* (off screen the handlers may be called late, with no time) */
    for (int k = 0; k < 500 && told < 6; k++)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    printf("told %d, of itself %d, contents %d\n", told, itself, l.contents != nil);

    /* The size, if it's never set. */
    l = [CAMetalLayer layer];
    l.device = dev, l.bounds = CGRectMake(0, 0, 10.5, 8), l.contentsScale = 2;
    printf("size %g\n", l.drawableSize.width);
    drawable("its own size", [l nextDrawable]);
    l.bounds = CGRectMake(0, 0, 30, 8);
    drawable("which stays", [l nextDrawable]);
}

/* --- the view --- */

@interface Counter : NSObject <MTKViewDelegate> {
@public
    int draws;
}
@end
@implementation Counter
- (void)drawInMTKView:(MTKView *)view { draws++; }
- (void)mtkView:(MTKView *)view drawableSizeWillChange:(CGSize)size { printf("  the size will be %g %g\n", size.width, size.height); }
@end
@interface Drawer : MTKView {
@public
    int draws;
}
@end
@implementation Drawer
- (void)drawRect:(NSRect)rect { draws++; }
@end

static void
attachment(const char *what, MTLRenderPassAttachmentDescriptor *a)
{
    printf("%s: %d, load %lu, store %lu, resolves %d", what, a.texture != nil, (unsigned long)a.loadAction, (unsigned long)a.storeAction, a.resolveTexture != nil);
    if (a.texture)
        printf(", %lux%lu, format %lu, samples %lu, usage %lu, storage %lu", (unsigned long)a.texture.width, (unsigned long)a.texture.height,
               (unsigned long)a.texture.pixelFormat, (unsigned long)a.texture.sampleCount, (unsigned long)a.texture.usage, (unsigned long)a.texture.storageMode);
    puts("");
}
static void
pass(MTKView *v)
{
    MTLRenderPassDescriptor *d = v.currentRenderPassDescriptor;
    printf("pass %d, shows the drawable %d\n", d != nil,
           (d.colorAttachments[0].resolveTexture ?: d.colorAttachments[0].texture) == v.currentDrawable.texture);
    if (!d)
        return;
    attachment("color", d.colorAttachments[0]), attachment("depth", d.depthAttachment), attachment("stencil", d.stencilAttachment);
    printf("clear %g %g, %g, %u\n", d.colorAttachments[0].clearColor.red, d.colorAttachments[0].clearColor.alpha, d.depthAttachment.clearDepth, d.stencilAttachment.clearStencil);
}

static void
views(void)
{
    puts("--- the view");
    pass([[MTKView alloc] initWithFrame:NSMakeRect(0, 0, 64, 32) device:nil]);
    MTKView *v = [[MTKView alloc] initWithFrame:NSMakeRect(0, 0, 64, 32) device:dev];
    v.autoResizeDrawable = NO, v.drawableSize = CGSizeMake(48, 24);
    printf("layer %s, its delegate %d, opaque %d, prefers %d\n", object_getClassName(v.layer), v.layer.delegate == (id)v, v.opaque, v.preferredDevice != nil);
    pass(v);
    printf("one drawable a frame %d\n", v.currentDrawable == v.currentDrawable);
    static const struct { MTLPixelFormat format; NSUInteger samples; } ways[] = {
        {MTLPixelFormatDepth32Float_Stencil8, 4}, {MTLPixelFormatDepth32Float, 1}, {MTLPixelFormatStencil8, 2}, {MTLPixelFormatInvalid, 1}};
    v.clearColor = MTLClearColorMake(0.5, 0, 0, 0.25), v.clearDepth = 0.5, v.clearStencil = 7;
    for (int i = 0; i < 4; i++) {
        v.depthStencilPixelFormat = ways[i].format, v.sampleCount = ways[i].samples;
        pass(v);
    }
    Counter *c = [Counter new];
    v.delegate = c;
    v.drawableSize = CGSizeMake(33, 44);
    v.paused = YES;
    [v draw];
    pass(v);
    v.autoResizeDrawable = YES;
    [v setFrameSize:NSMakeSize(100, 50)];
    printf("size %g %g\n", v.drawableSize.width, v.drawableSize.height);
    [v draw];
    pass(v);
    for (int kind = 0; kind < 2; kind++)
        for (int told = 0; told < 2; told++)
            for (int mode = 0; mode < 4; mode++) {
                MTKView *w = [[kind ? Drawer.class : MTKView.class alloc] initWithFrame:NSMakeRect(0, 0, 64, 32) device:dev];
                w.autoResizeDrawable = NO;
                w.delegate = told ? c : nil, w.paused = mode & 1, w.enableSetNeedsDisplay = mode >> 1;
                c->draws = 0;
                [w draw];
                printf("draws itself %d, delegate %d, paused %d, by need %d: delegate %d, drawRect: %d\n", kind, told, mode & 1, mode >> 1, c->draws, kind ? ((Drawer *)w)->draws : 0);
            }
}

/* --- the loader --- */

static CGImageRef CF_RETURNS_RETAINED
image(int kind)
{
    /* RGBA, RGBx, BGRA, gray, P3; then what's only for files: gray with alpha, 16 bits, 16-bit gray */
    static const struct { int bits, pixel; CGBitmapInfo info; int space; } kinds[] = {
        {8, 32, (CGBitmapInfo)kCGImageAlphaPremultipliedLast, 0}, {8, 32, (CGBitmapInfo)kCGImageAlphaNoneSkipLast, 0},
        {8, 32, (CGBitmapInfo)kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little, 0}, {8, 8, 0, 1}, {8, 32, (CGBitmapInfo)kCGImageAlphaPremultipliedLast, 2},
        {8, 16, (CGBitmapInfo)kCGImageAlphaPremultipliedLast, 1}, {16, 64, (CGBitmapInfo)kCGImageAlphaPremultipliedLast | kCGBitmapByteOrder16Little, 0}, {16, 16, kCGBitmapByteOrder16Little, 1}};
    const size_t w = 4, h = 3, row = w * (size_t)kinds[kind].pixel / 8;
    NSMutableData *d = [NSMutableData dataWithLength:row * h];
    uint8_t *p = d.mutableBytes;
    uint16_t *deep = d.mutableBytes;
    for (size_t i = 0; i < d.length; i++)
        p[i] = kinds[kind].pixel == 32 && i % 4 == 3 ? 255 : kinds[kind].pixel == 16 && i % 2 ? 255 : (uint8_t)(i * 37);
    if (kinds[kind].bits == 16)
        for (size_t i = 0; i < d.length / 2; i++)
            deep[i] = kinds[kind].pixel == 64 && i % 4 == 3 ? 65535 : (uint16_t)(i * 1777);
    if (kind == 0)
        p[0] = 100, p[1] = 50, p[2] = 20, p[3] = 128;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kinds[kind].space == 0 ? kCGColorSpaceSRGB : kinds[kind].space == 1 ? kCGColorSpaceGenericGrayGamma2_2 : kCGColorSpaceDisplayP3);
    CGDataProviderRef provider = CGDataProviderCreateWithCFData((__bridge CFDataRef)d);
    CGImageRef made = CGImageCreate(w, h, (size_t)kinds[kind].bits, (size_t)kinds[kind].pixel, row, space, kinds[kind].info, provider, NULL, false, kCGRenderingIntentDefault);
    CGColorSpaceRelease(space), CGDataProviderRelease(provider);
    return made;
}
static void
texture(const char *what, id<MTLTexture> t, NSError *e)
{
    if (!t) {
        printf("%s: %s %ld: %s\n", what, e.domain.UTF8String, (long)e.code, e.localizedDescription.UTF8String);
        return;
    }
    printf("%s: %lux%lu, format %lu, levels %lu, usage %lu, storage %lu", what, (unsigned long)t.width, (unsigned long)t.height, (unsigned long)t.pixelFormat,
           (unsigned long)t.mipmapLevelCount, (unsigned long)t.usage, (unsigned long)t.storageMode);
    for (NSUInteger level = 0; t.storageMode != MTLStorageModePrivate && level < MIN(t.mipmapLevelCount, 2ul); level++) {
        uint8_t b[256] = {0};
        NSUInteger w = MAX(t.width >> level, 1ul), h = MAX(t.height >> level, 1ul);
        [t getBytes:b bytesPerRow:32 fromRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:level];
        printf(" ");
        for (NSUInteger i = 0; i < 32 * h; i++)
            if (i % 32 < 16)
                printf("%02x", b[i]);
    }
    puts("");
}

static void
loads(void)
{
    puts("--- the loader");
    MTKTextureLoader *l = [[MTKTextureLoader alloc] initWithDevice:dev];
    NSError *e = nil;
    char name[64];
    for (int kind = 0; kind < 8; kind++) {
        CGImageRef i = image(kind);
        NSMutableData *file = [NSMutableData data];
        CGImageDestinationRef to = CGImageDestinationCreateWithData((__bridge CFMutableDataRef)file, CFSTR("public.png"), 1, NULL);
        CGImageDestinationAddImage(to, i, NULL), CGImageDestinationFinalize(to), CFRelease(to);
        for (int s = 0; s < 3; s++) {
            NSDictionary *o = s ? @{MTKTextureLoaderOptionSRGB : @(s == 1)} : nil;
            snprintf(name, sizeof name, "image %d %d", kind, s), e = nil;
            texture(name, [l newTextureWithCGImage:i options:o error:&e], e);
            snprintf(name, sizeof name, "file %d %d", kind, s), e = nil;
            texture(name, [l newTextureWithData:file options:o error:&e], e);
        }
        CGImageRelease(i);
    }
    CGImageRef i = image(0);
    NSArray *options = @[
        @{MTKTextureLoaderOptionAllocateMipmaps : @YES}, @{MTKTextureLoaderOptionGenerateMipmaps : @YES}, @{MTKTextureLoaderOptionTextureUsage : @(MTLTextureUsageRenderTarget)},
        @{MTKTextureLoaderOptionTextureStorageMode : @(MTLStorageModePrivate)}, @{MTKTextureLoaderOptionTextureStorageMode : @(MTLStorageModeShared)},
        @{MTKTextureLoaderOptionOrigin : MTKTextureLoaderOriginTopLeft}, @{MTKTextureLoaderOptionOrigin : MTKTextureLoaderOriginBottomLeft},
        @{MTKTextureLoaderOptionOrigin : MTKTextureLoaderOriginFlippedVertically}
    ];
    for (NSUInteger k = 0; k < options.count; k++) {
        snprintf(name, sizeof name, "option %lu", (unsigned long)k), e = nil;
        texture(name, [l newTextureWithCGImage:i options:options[k] error:&e], e);
    }
    CGImageRelease(i);
    e = nil, texture("no data", [l newTextureWithData:[NSData data] options:nil error:&e], e);
    e = nil, texture("no image", [l newTextureWithData:[@"this isn't an image" dataUsingEncoding:NSUTF8StringEncoding] options:nil error:&e], e);
    e = nil, texture("no file", [l newTextureWithContentsOfURL:[NSURL fileURLWithPath:@"/nonexistent.png"] options:nil error:&e], e);
    e = nil, texture("no catalog", [l newTextureWithName:@"nothing" scaleFactor:1 bundle:nil options:nil error:&e], e);
}

/* --- texture files --- */

static NSMutableData *
bytes(NSUInteger length)
{
    NSMutableData *d = [NSMutableData dataWithLength:length];
    for (NSUInteger i = 0; i < length; i++)
        ((uint8_t *)d.mutableBytes)[i] = (uint8_t)(i * 37 + 5);
    return d;
}
typedef struct { uint32_t format, bw, bh, bytes, w, h, depth, layers, faces, levels; const char *orientation; } Kind;
static NSData *
ktx(Kind k)
{
    NSMutableData *d = [NSMutableData dataWithBytes:"\xabKTX 11\xbb\r\n\x1a\n" length:12], *keys = [NSMutableData data];
    if (k.orientation) {
        uint32_t n = (uint32_t)(15 + strlen(k.orientation) + 1);
        [keys appendBytes:&n length:4], [keys appendBytes:"KTXorientation" length:15], [keys appendBytes:k.orientation length:n - 15];
        [keys increaseLengthBy:(4 - keys.length % 4) % 4];
    }
    uint32_t header[13] = {0x04030201, k.bw > 1 ? 0 : 0x1401, 1, k.bw > 1 ? 0 : 0x1908, k.format, 0x1908, k.w, k.h, k.depth, k.layers, k.faces, k.levels, (uint32_t)keys.length};
    [d appendBytes:header length:sizeof header], [d appendData:keys];
    for (uint32_t l = 0; l < k.levels; l++) {
        uint32_t w = MAX(k.w >> l, 1u), h = MAX(k.h >> l, 1u), row = ((w + k.bw - 1) / k.bw * k.bytes + 3) / 4 * 4;
        uint32_t size = row * ((h + k.bh - 1) / k.bh) * MAX(k.depth >> l, 1u) * MAX(k.layers, 1u);
        [d appendBytes:&size length:4], [d appendData:bytes(size * k.faces)];
    }
    return d;
}
static NSData *
pvr(uint32_t code, uint32_t srgb, uint32_t size)
{
    uint32_t header[13] = {0x03525650, 0, code, 0, srgb, 0, 16, 16, 1, 1, 1, 1, 0};
    NSMutableData *d = [NSMutableData dataWithBytes:header length:sizeof header];
    [d appendData:bytes(size)];
    return d;
}
static void
file(MTKTextureLoader *l, const char *what, NSData *data, NSDictionary *options)
{
    NSError *e = nil;
    id<MTLTexture> t = [l newTextureWithData:data options:options error:&e];
    if (!t) {
        printf("%s: %s\n", what, e.localizedDescription.UTF8String);
        return;
    }
    uint8_t b[1024] = {0};
    [t getBytes:b bytesPerRow:256 bytesPerImage:0 fromRegion:MTLRegionMake2D(0, 0, MIN(t.width, 4ul), MIN(t.height, 4ul)) mipmapLevel:0 slice:0];
    printf("%s: format %lu, type %lu, %lux%lux%lu, layers %lu, levels %lu, usage %lu:", what, (unsigned long)t.pixelFormat, (unsigned long)t.textureType, (unsigned long)t.width,
           (unsigned long)t.height, (unsigned long)t.depth, (unsigned long)t.arrayLength, (unsigned long)t.mipmapLevelCount, (unsigned long)t.usage);
    for (int i = 0; i < 16; i++)
        printf(" %02x", b[i]);
    puts("");
}

static void
files(void)
{
    puts("--- files of textures");
    MTKTextureLoader *l = [[MTKTextureLoader alloc] initWithDevice:dev];
    static const uint32_t names[][4] = {
        {0x83f0, 4, 4, 8}, {0x83f1, 4, 4, 8}, {0x83f2, 4, 4, 16}, {0x83f3, 4, 4, 16}, {0x8c4c, 4, 4, 8}, {0x8c4d, 4, 4, 8}, {0x8c4e, 4, 4, 16}, {0x8c4f, 4, 4, 16},
        {0x8dbb, 4, 4, 8}, {0x8dbc, 4, 4, 8}, {0x8dbd, 4, 4, 16}, {0x8dbe, 4, 4, 16}, {0x8e8c, 4, 4, 16}, {0x8e8d, 4, 4, 16}, {0x8e8e, 4, 4, 16}, {0x8e8f, 4, 4, 16},
        {0x9270, 4, 4, 8}, {0x9271, 4, 4, 8}, {0x9272, 4, 4, 16}, {0x9273, 4, 4, 16}, {0x9274, 4, 4, 8}, {0x9275, 4, 4, 8}, {0x9276, 4, 4, 8}, {0x9277, 4, 4, 8},
        {0x9278, 4, 4, 16}, {0x9279, 4, 4, 16}, {0x8d64, 4, 4, 8}, {0x93b0, 4, 4, 16}, {0x93b1, 5, 4, 16}, {0x93b2, 5, 5, 16}, {0x93b3, 6, 5, 16}, {0x93b4, 6, 6, 16},
        {0x93b5, 8, 5, 16}, {0x93b6, 8, 6, 16}, {0x93b7, 8, 8, 16}, {0x93b8, 10, 5, 16}, {0x93b9, 10, 6, 16}, {0x93ba, 10, 8, 16}, {0x93bb, 10, 10, 16}, {0x93bc, 12, 10, 16},
        {0x93bd, 12, 12, 16}, {0x93d0, 4, 4, 16}, {0x93d5, 8, 5, 16}, {0x93dd, 12, 12, 16}, {0x8229, 1, 1, 1}, {0x822b, 1, 1, 2}, {0x8058, 1, 1, 4}, {0x8c43, 1, 1, 4},
        {0x822d, 1, 1, 2}, {0x822f, 1, 1, 4}, {0x881a, 1, 1, 8}, {0x822e, 1, 1, 4}, {0x8230, 1, 1, 8}, {0x8814, 1, 1, 16}, {0x8059, 1, 1, 4}, {0x8c3a, 1, 1, 4}, {0x8c3d, 1, 1, 4}};
    char name[32];
    for (size_t i = 0; i < sizeof names / sizeof *names; i++) {
        snprintf(name, sizeof name, "%04x", names[i][0]);
        file(l, name, ktx((Kind){names[i][0], names[i][1], names[i][2], names[i][3], 16, 16, 0, 0, 1, 1, NULL}), nil);
    }
    NSDictionary *srgb = @{MTKTextureLoaderOptionSRGB : @YES}, *plain = @{MTKTextureLoaderOptionSRGB : @NO}, *turned = @{MTKTextureLoaderOptionOrigin : MTKTextureLoaderOriginBottomLeft},
                 *top = @{MTKTextureLoaderOptionOrigin : MTKTextureLoaderOriginTopLeft}, *generated = @{MTKTextureLoaderOptionGenerateMipmaps : @YES};
    Kind bc = {0x83f1, 4, 4, 8, 16, 16, 0, 0, 1, 1, NULL}, k = bc;
    k.levels = 5, file(l, "levels", ktx(k), nil), file(l, "sRGB", ktx(k), srgb), file(l, "cut short", [ktx(k) subdataWithRange:NSMakeRange(0, 90)], nil);
    k = bc, k.format = 0x8c4d, file(l, "not sRGB", ktx(k), plain);
    file(l, "room for levels", ktx(bc), @{MTKTextureLoaderOptionAllocateMipmaps : @YES}), file(l, "levels made", ktx(bc), generated), file(l, "turned", ktx(bc), turned);
    k = bc, k.faces = 6, file(l, "cube", ktx(k), nil);
    k = bc, k.layers = 3, file(l, "array", ktx(k), nil), k.layers = 1, file(l, "array of one", ktx(k), nil);
    k = bc, k.depth = 4, file(l, "3D", ktx(k), nil);
    k = bc, k.w = 18, k.h = 14, file(l, "18x14", ktx(k), nil);
    k = bc, k.orientation = "S=r,T=u", file(l, "up", ktx(k), nil), file(l, "up, from the top", ktx(k), top);
    k = (Kind){0x8058, 1, 1, 4, 16, 16, 0, 0, 1, 1, NULL}, file(l, "RGBA turned", ktx(k), turned), file(l, "RGBA, levels made", ktx(k), generated);
    file(l, "PVR BC1", pvr(7, 0, 128), nil), file(l, "PVR ETC2", pvr(22, 0, 128), nil), file(l, "PVR ASTC", pvr(27, 0, 256), nil), file(l, "PVR ASTC sRGB", pvr(27, 1, 256), nil);
}

int
main(void)
{
    @autoreleasepool {
        setenv("FINCH_METAL_SOFTWARE", "1", 1);
        setvbuf(stdout, NULL, _IOLBF, 0);
        dev = MTLCreateSystemDefaultDevice();
        Dl_info info[2] = {{0}, {0}};
        dladdr((__bridge const void *)CAMetalLayer.class, &info[0]), dladdr((__bridge const void *)MTKView.class, &info[1]);
        printf("%s, %s, %s\n", dev.name.UTF8String, info[0].dli_fname, info[1].dli_fname);
        if (!dev)
            return 1;
        layers(), views(), loads(), files();
    }
    return 0;
}
