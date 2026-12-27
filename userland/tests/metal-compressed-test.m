/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-metal-compressed-test: BC, ETC2, EAC and ASTC textures: every texel of thousands of blocks
 * (as a sum of their bits, so they must be the same to the last one), levels, filters, cubes, arrays,
 * 3D, copies, and views. On Finch it asks for the software device.
 */
#import <Foundation/Foundation.h>
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <mach-o/getsect.h>

extern const struct mach_header_64 _mh_execute_header;
static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;
static id<MTLLibrary> library;

static const struct Format { MTLPixelFormat format; unsigned w, h, bytes; } formats[] = {
    {130, 4, 4, 8}, {131, 4, 4, 8}, {132, 4, 4, 16}, {133, 4, 4, 16}, {134, 4, 4, 16}, {135, 4, 4, 16}, {140, 4, 4, 8}, {141, 4, 4, 8}, {142, 4, 4, 16}, {143, 4, 4, 16},
    {150, 4, 4, 16}, {151, 4, 4, 16}, {152, 4, 4, 16}, {153, 4, 4, 16}, {170, 4, 4, 8}, {172, 4, 4, 8}, {174, 4, 4, 16}, {176, 4, 4, 16}, {178, 4, 4, 16}, {179, 4, 4, 16},
    {180, 4, 4, 8}, {181, 4, 4, 8}, {182, 4, 4, 8}, {183, 4, 4, 8}, {186, 4, 4, 16}, {187, 5, 4, 16}, {188, 5, 5, 16}, {189, 6, 5, 16}, {190, 6, 6, 16}, {192, 8, 5, 16},
    {193, 8, 6, 16}, {194, 8, 8, 16}, {195, 10, 5, 16}, {196, 10, 6, 16}, {197, 10, 8, 16}, {198, 10, 10, 16}, {199, 12, 10, 16}, {200, 12, 12, 16}, {204, 4, 4, 16},
    {205, 5, 4, 16}, {206, 5, 5, 16}, {207, 6, 5, 16}, {208, 6, 6, 16}, {210, 8, 5, 16}, {211, 8, 6, 16}, {212, 8, 8, 16}, {213, 10, 5, 16}, {214, 10, 6, 16}, {215, 10, 8, 16},
    {216, 10, 10, 16}, {217, 12, 10, 16}, {218, 12, 12, 16}};

/* Blocks of any bits. ASTC's mostly mean nothing: a quarter are made ones that do (one color, or one pair of ends). */
static NSMutableData *
blocks(struct Format f, size_t count, uint64_t seed)
{
    NSMutableData *d = [NSMutableData dataWithLength:count * f.bytes];
    uint8_t *b = d.mutableBytes;
    for (size_t i = 0; i < d.length; i++)
        seed = seed * 6364136223846793005ull + 1442695040888963407ull, b[i] = (uint8_t)(seed >> 40);
    for (size_t i = 0; f.format >= 186 && i < count; i += 4) {
        uint8_t *p = b + i * 16;
        if (i % 16 == 0)
            p[0] = 0xfc, p[1] = 0xfd, memset(p + 2, 255, 6);
        else {
            static const uint8_t ends[] = {0, 1, 4, 5, 6, 8, 9, 10, 12, 13};
            uint8_t m = ends[i / 4 % 10];
            p[1] = (uint8_t)((p[1] & 7) | m << 5), p[2] = (uint8_t)((p[2] & 0xfe) | m >> 3);
        }
    }
    return d;
}
static uint64_t
sum(const void *bytes, size_t length)
{
    uint64_t h = 0xcbf29ce484222325;
    for (size_t i = 0; i < length; i++)
        h = (h ^ ((const uint8_t *)bytes)[i]) * 0x100000001b3;
    return h;
}
static id<MTLBuffer>
run(NSString *name, id<MTLTexture> t, MTLSize grid, uint32_t level)
{
    id<MTLComputePipelineState> p = [dev newComputePipelineStateWithFunction:[library newFunctionWithName:name] error:NULL];
    id<MTLBuffer> out = [dev newBufferWithLength:grid.width * grid.height * grid.depth * 16 options:MTLResourceStorageModeShared];
    id<MTLCommandBuffer> b = [queue commandBuffer];
    id<MTLComputeCommandEncoder> e = [b computeCommandEncoder];
    [e setComputePipelineState:p], [e setTexture:t atIndex:0], [e setBuffer:out offset:0 atIndex:0], [e setBytes:&level length:4 atIndex:1];
    [e dispatchThreads:grid threadsPerThreadgroup:MTLSizeMake(MIN(grid.width, 32ul), 1, 1)];
    [e endEncoding], [b commit], [b waitUntilCompleted];
    return out;
}
static void
show(const char *what, id<MTLTexture> t, uint32_t level)
{
    NSUInteger w = MAX(t.width >> level, 1ul), h = MAX(t.height >> level, 1ul);
    id<MTLBuffer> out = run(@"texels", t, MTLSizeMake(w, h, 1), level);
    const float *f = (const float *)out.contents + (h / 2 * w + w / 2) * 4;
    printf("%s: %lux%lu, %016llx, in the middle %.6f %.6f %.6f %.6f\n", what, (unsigned long)w, (unsigned long)h, sum(out.contents, out.length), f[0], f[1], f[2], f[3]);
}
static id<MTLTexture>
make(struct Format f, MTLTextureType type, NSUInteger w, NSUInteger h, NSUInteger levels, NSUInteger layers)
{
    MTLTextureDescriptor *d = [MTLTextureDescriptor new];
    d.textureType = type, d.pixelFormat = f.format, d.width = w, d.height = h, d.mipmapLevelCount = levels, d.storageMode = MTLStorageModeShared;
    if (type == MTLTextureType3D) d.depth = layers; else d.arrayLength = layers;
    return [dev newTextureWithDescriptor:d];
}

static void
every(struct Format f)
{
    enum { N = 48 };
    char name[64];
    NSMutableData *b = blocks(f, N * N, 77 + (f.format < 186 ? f.format : 0));
    id<MTLTexture> t = make(f, MTLTextureType2D, N * f.w, N * f.h, 1, 1);
    [t replaceRegion:MTLRegionMake2D(0, 0, N * f.w, N * f.h) mipmapLevel:0 withBytes:b.bytes bytesPerRow:N * f.bytes];
    snprintf(name, sizeof name, "format %lu", (unsigned long)f.format);
    show(name, t, 0);
}

static void
uses(struct Format f)
{
    printf("--- uses of format %lu\n", (unsigned long)f.format);
    char name[64];
    const NSUInteger w = 37, h = 26, levels = 6;
    id<MTLTexture> t = make(f, MTLTextureType2D, w, h, levels, 1);
    for (NSUInteger l = 0; l < levels; l++) {
        NSUInteger lw = MAX(w >> l, 1ul), lh = MAX(h >> l, 1ul), columns = (lw + f.w - 1) / f.w, rows = (lh + f.h - 1) / f.h;
        NSData *b = blocks(f, columns * rows, 5 + l);
        [t replaceRegion:MTLRegionMake2D(0, 0, lw, lh) mipmapLevel:l withBytes:b.bytes bytesPerRow:columns * f.bytes];
        snprintf(name, sizeof name, "level %lu", (unsigned long)l);
        show(name, t, (uint32_t)l);
    }
    id<MTLBuffer> s = run(@"sampled", t, MTLSizeMake(24, 1, 1), 0);
    for (int i = 0; i < 24; i += 4) {
        const float *v = (const float *)s.contents + i * 4;
        printf("sampled %d: %.2f %.2f %.2f %.2f\n", i, v[0] + 0.0, v[1] + 0.0, v[2] + 0.0, v[3] + 0.0);
    }
    /* A few blocks from the CPU, and back. */
    NSData *b = blocks(f, 4, 99);
    [t replaceRegion:MTLRegionMake2D(f.w, f.h, 2 * f.w, 2 * f.h > h - f.h ? h - f.h : 2 * f.h) mipmapLevel:0 withBytes:b.bytes bytesPerRow:2 * f.bytes];
    show("some blocks replaced", t, 0);
    uint8_t back[4096] = {0};
    [t getBytes:back bytesPerRow:256 fromRegion:MTLRegionMake2D(f.w, 0, 2 * f.w, 2 * f.h) mipmapLevel:0];
    printf("read back %016llx\n", sum(back, sizeof back));

    /* Blits: to a buffer, from it, and between textures and levels. */
    NSUInteger columns = (w + f.w - 1) / f.w, rows = (h + f.h - 1) / f.h, row = columns * f.bytes;
    id<MTLBuffer> buffer = [dev newBufferWithLength:row * rows + 64 options:MTLResourceStorageModeShared];
    memset(buffer.contents, 0, buffer.length);
    id<MTLTexture> other = make(f, MTLTextureType2D, w, h, levels, 1);
    NSData *fill = blocks(f, columns * rows, 1234);
    [other replaceRegion:MTLRegionMake2D(0, 0, w, h) mipmapLevel:0 withBytes:fill.bytes bytesPerRow:row];
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
    [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(w, h, 1) toBuffer:buffer destinationOffset:0
        destinationBytesPerRow:row destinationBytesPerImage:row * rows];
    [e copyFromTexture:t sourceSlice:0 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(f.w, f.h, 1) toTexture:other destinationSlice:0
        destinationLevel:0 destinationOrigin:MTLOriginMake(f.w, f.h, 0)];
    [e copyFromBuffer:buffer sourceOffset:f.bytes sourceBytesPerRow:row sourceBytesPerImage:row * rows sourceSize:MTLSizeMake(w >> 1, h >> 1, 1) toTexture:other
        destinationSlice:0 destinationLevel:1 destinationOrigin:MTLOriginMake(0, 0, 0)];
    [e endEncoding], [c commit], [c waitUntilCompleted];
    printf("in a buffer %016llx\n", sum(buffer.contents, buffer.length));
    show("a block copied", other, 0), show("a level copied", other, 1);

    /* A cube, an array through a view of one slice, and the other view of the same blocks. */
    id<MTLTexture> cube = make(f, MTLTextureTypeCube, 4 * f.w * f.h, 4 * f.w * f.h, 1, 1), array = make(f, MTLTextureType2DArray, 16, 16, 1, 3);
    for (NSUInteger i = 0; i < 6; i++) {
        NSUInteger x = 4 * f.h, y = 4 * f.w;
        NSData *face = blocks(f, x * y, i);
        [cube replaceRegion:MTLRegionMake2D(0, 0, cube.width, cube.height) mipmapLevel:0 slice:i withBytes:face.bytes bytesPerRow:x * f.bytes bytesPerImage:0];
        if (i < 3)
            [array replaceRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0 slice:i withBytes:face.bytes bytesPerRow:(16 + f.w - 1) / f.w * f.bytes bytesPerImage:0];
    }
    id<MTLBuffer> faces = run(@"cube", cube, MTLSizeMake(8, 1, 1), 0);
    for (int i = 0; i < 8; i++)
        printf("%.3f ", ((const float *)faces.contents)[i * 4]);
    puts("");
    show("a slice", [array newTextureViewWithPixelFormat:f.format textureType:MTLTextureType2D levels:NSMakeRange(0, 1) slices:NSMakeRange(2, 1)], 0);
    if (f.format < 140 || f.format >= 152) {
        MTLPixelFormat twin = f.format >= 204 ? f.format - 18 : f.format >= 186 ? f.format + 18 : f.format ^ 1;
        if (f.format < 170 || f.format >= 178)
            show("its twin", [t newTextureViewWithPixelFormat:twin], 0);
    }
    if (f.format < 170 || f.format >= 186) {
        id<MTLTexture> deep = make(f, MTLTextureType3D, 16, 16, 1, 3);
        NSUInteger x = (16 + f.w - 1) / f.w, y = (16 + f.h - 1) / f.h;
        NSData *all = blocks(f, x * y * 3, 3);
        [deep replaceRegion:MTLRegionMake3D(0, 0, 0, 16, 16, 3) mipmapLevel:0 slice:0 withBytes:all.bytes bytesPerRow:x * f.bytes bytesPerImage:x * y * f.bytes];
        id<MTLBuffer> out = run(@"deepTexels", deep, MTLSizeMake(16, 16, 3), 0);
        printf("3D %016llx\n", sum(out.contents, out.length));
    }
}

/* What's kept of a filter's result: halves, for formats that have no more. */
static void
halves(void)
{
    static const struct { MTLPixelFormat format; unsigned channels; } floats[] = {
        {MTLPixelFormatRGBA16Float, 4}, {MTLPixelFormatRG16Float, 2}, {MTLPixelFormatR16Float, 1}};
    for (int k = 0; k < 3; k++) {
        MTLTextureDescriptor *d = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:floats[k].format width:8 height:8 mipmapped:NO];
        d.storageMode = MTLStorageModeShared;
        id<MTLTexture> t = [dev newTextureWithDescriptor:d];
        __fp16 v[256];
        for (int i = 0; i < 256; i++)
            v[i] = (__fp16)(((i * 7919) % 4001) * 1.5 - 3000);
        [t replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:v bytesPerRow:16 * floats[k].channels];
        id<MTLBuffer> s = run(@"sampled", t, MTLSizeMake(24, 1, 1), 0);
        printf("filtered %lu:", (unsigned long)floats[k].format);
        for (int i = 0; i < 24; i += 3)
            printf(" %.6g", ((const float *)s.contents)[i * 4]);
        puts("");
    }
}

int
main(void)
{
    @autoreleasepool {
        setenv("FINCH_METAL_SOFTWARE", "1", 1);
        setvbuf(stdout, NULL, _IOLBF, 0);
        dev = MTLCreateSystemDefaultDevice();
        Dl_info info = {0};
        dladdr((const void *)MTLCreateSystemDefaultDevice, &info);
        printf("%s in %s\n", dev.name.UTF8String, info.dli_fname);
        if (!dev)
            return 1;
        queue = [dev newCommandQueue];
        unsigned long size = 0;
        const uint8_t *data = getsectiondata(&_mh_execute_header, "__DATA", "__metallib", &size);
        library = [dev newLibraryWithData:dispatch_data_create(data, size, NULL, NULL) error:NULL];
        printf("BC %d\n", dev.supportsBCTextureCompression);
        for (size_t i = 0; i < sizeof formats / sizeof *formats; i++)
            @autoreleasepool { every(formats[i]); }
        static const int used[] = {0, 5, 6, 9, 10, 11, 12, 14, 19, 20, 22, 24, 38, 42, 45, 51};
        for (size_t i = 0; i < sizeof used / sizeof *used; i++)
            @autoreleasepool { uses(formats[used[i]]); }
        halves();
    }
    return 0;
}
