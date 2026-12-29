/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-metal-device-test: a Metal device without shaders, run on Apple's and on Finch's
 * software one (it asks for it) and compared: buffers, textures and views,
 * heaps, queues and the order things run in, blits, mipmaps, events, residency sets.
 * Off screen; what differs between any two GPUs (names, limits, sizes) isn't printed.
 */
#import "metal-device.h"
#import <IOSurface/IOSurface.h>
#import <Metal/Metal.h>
#include <dlfcn.h>
#include <math.h>

#define P(e) printf("%s = %lld\n", #e, (long long)(e))
static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;

static uint32_t
sum(const void *bytes, size_t length)
{
    uint32_t h = 2166136261u;
    for (size_t i = 0; i < length; i++)
        h = (h ^ ((const uint8_t *)bytes)[i]) * 16777619u;
    return h;
}

static void
blit(void (^work)(id<MTLBlitCommandEncoder>))
{
    id<MTLCommandBuffer> c = [queue commandBuffer];
    id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
    work(e);
    [e endEncoding];
    [c commit];
    [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted)
        printf("blit status %lu\n", (unsigned long)c.status);
}

static MTLTextureDescriptor *
descriptor(MTLTextureType type, MTLPixelFormat format, NSUInteger w, NSUInteger h, NSUInteger d, NSUInteger layers, NSUInteger levels)
{
    MTLTextureDescriptor *t = [MTLTextureDescriptor new];
    t.textureType = type, t.pixelFormat = format, t.width = w, t.height = h, t.depth = d, t.arrayLength = layers, t.mipmapLevelCount = levels;
    t.storageMode = MTLStorageModeShared;
    t.usage = MTLTextureUsageShaderRead | MTLTextureUsagePixelFormatView;
    return t;
}

static void
buffers(void)
{
    puts("--- buffers");
    id<MTLBuffer> b = [dev newBufferWithLength:100 options:0];
    P(b.length), P(b.storageMode), P(b.cpuCacheMode), P(b.hazardTrackingMode), P(b.resourceOptions), P(b.heap == nil), P(b.isAliasable);
    P(b.gpuAddress != 0), P(b.device == dev), P(sum(b.contents, 100)), P(b.label == nil);
    P([b setPurgeableState:MTLPurgeableStateKeepCurrent]);
    b.label = @"mine";
    printf("%s\n", b.label.UTF8String);
    P([dev newBufferWithLength:100 options:MTLResourceStorageModePrivate].storageMode);
    P([dev newBufferWithLength:100 options:MTLResourceStorageModeManaged | MTLResourceCPUCacheModeWriteCombined].resourceOptions);
    P([dev newBufferWithLength:100 options:MTLResourceHazardTrackingModeUntracked].hazardTrackingMode);
    b = [dev newBufferWithBytes:"hello, world" length:13 options:0];
    printf("%s\n", (char *)b.contents);
    __block int freed = 0;
    void *pages = NULL;
    posix_memalign(&pages, vm_page_size, vm_page_size);
    memset(pages, 7, vm_page_size);
    @autoreleasepool {
        id<MTLBuffer> mine = [dev newBufferWithBytesNoCopy:pages length:vm_page_size options:0 deallocator:^(void *p, NSUInteger n) {
          freed += p == pages && n == vm_page_size;
        }];
        P(mine.contents == pages);
    }
    P(freed);
    free(pages);
}

static void
textures(void)
{
    puts("--- textures");
    struct { MTLPixelFormat f; int size; } formats[] = {
        {MTLPixelFormatA8Unorm, 1}, {MTLPixelFormatR8Unorm, 1}, {MTLPixelFormatR8Uint, 1}, {MTLPixelFormatRG8Snorm, 2}, {MTLPixelFormatB5G6R5Unorm, 2},
        {MTLPixelFormatABGR4Unorm, 2}, {MTLPixelFormatR16Float, 2}, {MTLPixelFormatRGBA8Unorm, 4}, {MTLPixelFormatBGRA8Unorm_sRGB, 4},
        {MTLPixelFormatRGB10A2Unorm, 4}, {MTLPixelFormatBGR10A2Unorm, 4}, {MTLPixelFormatRG11B10Float, 4}, {MTLPixelFormatRGB9E5Float, 4},
        {MTLPixelFormatR32Float, 4}, {MTLPixelFormatRGBA16Float, 8}, {MTLPixelFormatRG32Uint, 8}, {MTLPixelFormatRGBA32Float, 16},
        {MTLPixelFormatBGRA10_XR, 8}, {MTLPixelFormatBGR10_XR, 4}};
    uint8_t in[17 * 9 * 16], out[17 * 9 * 16];
    for (size_t i = 0; i < sizeof in; i++)
        in[i] = (uint8_t)(i * 37 + i / 251);
    for (size_t i = 0; i < sizeof formats / sizeof *formats; i++) {
        size_t row = 17 * formats[i].size;
        id<MTLTexture> t = [dev newTextureWithDescriptor:descriptor(MTLTextureType2D, formats[i].f, 17, 9, 1, 1, 1)];
        [t replaceRegion:MTLRegionMake2D(0, 0, 17, 9) mipmapLevel:0 withBytes:in bytesPerRow:row];
        memset(out, 0, sizeof out);
        [t getBytes:out bytesPerRow:row fromRegion:MTLRegionMake2D(0, 0, 17, 9) mipmapLevel:0];
        bool same = !memcmp(in, out, row * 9);
        [t replaceRegion:MTLRegionMake2D(5, 3, 4, 2) mipmapLevel:0 withBytes:in bytesPerRow:64];
        [t getBytes:out bytesPerRow:row fromRegion:MTLRegionMake2D(0, 0, 17, 9) mipmapLevel:0];
        printf("format %lu: same %d, part %08x\n", (unsigned long)formats[i].f, same, sum(out, row * 9));
    }
    struct { MTLTextureType type; int w, h, d, layers, levels; } shapes[] = {
        {MTLTextureType1D, 33, 1, 1, 1, 1}, {MTLTextureType1DArray, 33, 1, 1, 3, 1}, {MTLTextureType2D, 33, 20, 1, 1, 6}, {MTLTextureType2DArray, 16, 16, 1, 5, 3},
        {MTLTextureTypeCube, 16, 16, 1, 1, 5}, {MTLTextureTypeCubeArray, 8, 8, 1, 2, 1}, {MTLTextureType3D, 8, 9, 10, 1, 4}, {MTLTextureTypeTextureBuffer, 1000, 1, 1, 1, 1}};
    for (size_t i = 0; i < sizeof shapes / sizeof *shapes; i++) {
        typeof(shapes[0]) s = shapes[i];
        id<MTLTexture> t = [dev newTextureWithDescriptor:descriptor(s.type, MTLPixelFormatR32Uint, s.w, s.h, s.d, s.layers, s.levels)];
        printf("type %lu: %lux%lux%lu layers %lu levels %lu samples %lu usage %lu storage %lu tracking %lu shareable %d\n", (unsigned long)t.textureType,
               (unsigned long)t.width, (unsigned long)t.height, (unsigned long)t.depth, (unsigned long)t.arrayLength,
               (unsigned long)t.mipmapLevelCount, (unsigned long)t.sampleCount, (unsigned long)t.usage, (unsigned long)t.storageMode,
               (unsigned long)t.hazardTrackingMode, t.shareable);
        int slices = s.layers * (s.type == MTLTextureTypeCube || s.type == MTLTextureTypeCubeArray ? 6 : 1);
        uint32_t *v = calloc(4, (size_t)s.w * s.h * s.d);
        for (int slice = 0; slice < slices; slice++)
            for (int l = 0; l < s.levels; l++) {
                int w = MAX(s.w >> l, 1), h = MAX(s.h >> l, 1), d = MAX(s.d >> l, 1);
                for (int k = 0; k < w * h * d; k++)
                    v[k] = (uint32_t)(slice << 24 | l << 16 | k);
                [t replaceRegion:MTLRegionMake3D(0, 0, 0, w, h, d) mipmapLevel:l slice:slice withBytes:v bytesPerRow:s.type == MTLTextureType1D || s.type == MTLTextureType1DArray ? 0 : w * 4
                    bytesPerImage:s.type == MTLTextureType3D ? w * h * 4 : 0];
            }
        uint32_t h1 = 0;
        for (int slice = 0; slice < slices; slice++)
            for (int l = 0; l < s.levels; l++) {
                int w = MAX(s.w >> l, 1), h = MAX(s.h >> l, 1), d = MAX(s.d >> l, 1);
                memset(v, 0, (size_t)w * h * d * 4);
                [t getBytes:v bytesPerRow:s.type == MTLTextureType1D || s.type == MTLTextureType1DArray ? 0 : w * 4 bytesPerImage:s.type == MTLTextureType3D ? w * h * 4 : 0
                      fromRegion:MTLRegionMake3D(0, 0, 0, w, h, d) mipmapLevel:l slice:slice];
                h1 = h1 * 31 + sum(v, (size_t)w * h * d * 4);
            }
        printf("  contents %08x\n", h1);
        free(v);
    }

    puts("--- views");
    id<MTLTexture> t = [dev newTextureWithDescriptor:descriptor(MTLTextureType2DArray, MTLPixelFormatRGBA8Unorm, 16, 16, 1, 6, 5)];
    id<MTLTexture> v = [t newTextureViewWithPixelFormat:MTLPixelFormatR32Uint textureType:MTLTextureType2D levels:NSMakeRange(1, 2) slices:NSMakeRange(3, 1)];
    printf("%lux%lu levels %lu layers %lu format %lu type %lu parent %d level %lu slice %lu root %d\n", (unsigned long)v.width, (unsigned long)v.height,
           (unsigned long)v.mipmapLevelCount, (unsigned long)v.arrayLength, (unsigned long)v.pixelFormat, (unsigned long)v.textureType, v.parentTexture == t,
           (unsigned long)v.parentRelativeLevel, (unsigned long)v.parentRelativeSlice, v.rootResource == (id)t);
    uint32_t px[64];
    for (int i = 0; i < 64; i++)
        px[i] = 0x01020304u * (unsigned)i;
    [v replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:px bytesPerRow:32];
    uint32_t back[64] = {0};
    [t getBytes:back bytesPerRow:32 bytesPerImage:256 fromRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:1 slice:3];
    P(!memcmp(px, back, 256));
    id<MTLTexture> cube = [t newTextureViewWithPixelFormat:MTLPixelFormatRGBA8Unorm_sRGB textureType:MTLTextureTypeCube levels:NSMakeRange(0, 5) slices:NSMakeRange(0, 6)
                                                   swizzle:MTLTextureSwizzleChannelsMake(MTLTextureSwizzleBlue, MTLTextureSwizzleOne, MTLTextureSwizzleRed, MTLTextureSwizzleZero)];
    printf("cube %lu layers %lu swizzle %d %d %d %d\n", (unsigned long)cube.textureType, (unsigned long)cube.arrayLength, cube.swizzle.red, cube.swizzle.green, cube.swizzle.blue, cube.swizzle.alpha);

    id<MTLBuffer> b = [dev newBufferWithLength:4096 options:0];
    id<MTLTexture> linear = [b newTextureWithDescriptor:descriptor(MTLTextureType2D, MTLPixelFormatR32Uint, 10, 8, 1, 1, 1) offset:256 bytesPerRow:64];
    [linear replaceRegion:MTLRegionMake2D(0, 0, 8, 8) mipmapLevel:0 withBytes:px bytesPerRow:32];
    printf("linear offset %lu row %lu buffer %d root %d: %08x\n", (unsigned long)linear.bufferOffset, (unsigned long)linear.bufferBytesPerRow, linear.buffer == b,
           linear.rootResource == (id)b, sum(b.contents, 4096));

    IOSurfaceRef s = IOSurfaceCreate((__bridge CFDictionaryRef) @{(id)kIOSurfaceWidth : @32, (id)kIOSurfaceHeight : @16, (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
    id<MTLTexture> on = [dev newTextureWithDescriptor:descriptor(MTLTextureType2D, MTLPixelFormatBGRA8Unorm, 32, 16, 1, 1, 1) iosurface:s plane:0];
    [on replaceRegion:MTLRegionMake2D(3, 2, 8, 8) mipmapLevel:0 withBytes:px bytesPerRow:32];
    uint8_t *base = IOSurfaceGetBaseAddress(s);
    P(on.iosurface == s), P(!memcmp(base + 2 * IOSurfaceGetBytesPerRow(s) + 12, px, 32)), P(on.iosurfacePlane), P(IOSurfaceGetUseCount(s)), P(IOSurfaceIsInUse(s));
    CFRelease(s);
}

static void
heaps(void)
{
    puts("--- heaps");
    MTLHeapDescriptor *d = [MTLHeapDescriptor new];
    d.size = 100000, d.storageMode = MTLStorageModeShared;
    id<MTLHeap> h = [dev newHeapWithDescriptor:d];
    P(h.size), P(h.usedSize), P([h maxAvailableSizeWithAlignment:256]), P(h.type), P(h.hazardTrackingMode), P(h.resourceOptions);
    @autoreleasepool {
        id<MTLBuffer> a = [h newBufferWithLength:1024 options:0], b = [h newBufferWithLength:3000 options:0];
        P(a.heap == h), P(b.heapOffset != a.heapOffset), P(b.hazardTrackingMode), P(b.length), P(h.usedSize >= 4024);
        memset(a.contents, 1, 1024), memset(b.contents, 2, 3000);
        P(((char *)a.contents)[1023]);
        [a makeAliasable];
        P(a.isAliasable), P(b.isAliasable);
        P([h newBufferWithLength:1 << 20 options:0] == nil);
    }
    P(h.usedSize);
    d.type = MTLHeapTypePlacement;
    h = [dev newHeapWithDescriptor:d];
    id<MTLBuffer> a = [h newBufferWithLength:512 options:0 offset:4096], b = [h newBufferWithLength:512 options:0 offset:4096];
    ((char *)a.contents)[5] = 9;
    P(a.heapOffset), P(((char *)b.contents)[5]), P(h.type);
    id<MTLTexture> t = [h newTextureWithDescriptor:descriptor(MTLTextureType2D, MTLPixelFormatRGBA8Unorm, 32, 32, 1, 1, 1) offset:16384];
    P(t.heapOffset), P(t.heap == h), P([dev heapBufferSizeAndAlignWithLength:100 options:0].align);
}

static void
commands(void)
{
    puts("--- commands");
    id<MTLCommandBuffer> first = [queue commandBuffer], second = [queue commandBuffer];
    P(first.status), P(first.retainedReferences), P([queue commandBufferWithUnretainedReferences].retainedReferences), P(first.commandQueue == queue), P(first.GPUStartTime == 0);
    NSMutableArray *order = [NSMutableArray array];
    void (^note)(NSString *) = ^(NSString *s) { @synchronized(order) { [order addObject:s]; } };
    [first enqueue], [second enqueue];
    P(first.status);
    [first addScheduledHandler:^(id<MTLCommandBuffer> b) { note([NSString stringWithFormat:@"scheduled %d", b.status >= MTLCommandBufferStatusScheduled]); }];
    [first addCompletedHandler:^(id<MTLCommandBuffer> b) { note([NSString stringWithFormat:@"first %lu", (unsigned long)b.status]); }];
    [second addCompletedHandler:^(id<MTLCommandBuffer> b) { note([NSString stringWithFormat:@"second %lu", (unsigned long)b.status]); }];
    /* (committed last, but enqueued first) */
    id<MTLBuffer> v = [dev newBufferWithLength:64 options:0];
    id<MTLBlitCommandEncoder> e = [second blitCommandEncoder];
    [e fillBuffer:v range:NSMakeRange(8, 8) value:2];
    [e endEncoding];
    [second commit];
    e = [first blitCommandEncoder];
    [e fillBuffer:v range:NSMakeRange(0, 16) value:1];
    [e endEncoding];
    [first commit];
    [second waitUntilCompleted];
    P(second.status), P(second.error == nil), P(second.GPUEndTime >= second.GPUStartTime), P(second.GPUStartTime > 0);
    printf("%s; %d %d\n", [order componentsJoinedByString:@", "].UTF8String, ((char *)v.contents)[7], ((char *)v.contents)[8]);

    /* two queues, ordered by an event */
    id<MTLCommandQueue> other = [dev newCommandQueueWithMaxCommandBufferCount:2];
    id<MTLSharedEvent> event = [dev newSharedEvent];
    P(event.signaledValue);
    dispatch_semaphore_t told = dispatch_semaphore_create(0);
    __block uint64_t value = 0;
    MTLSharedEventListener *listener = [[MTLSharedEventListener alloc] initWithDispatchQueue:dispatch_queue_create("listener", NULL)];
    [event notifyListener:listener atValue:2 block:^(id<MTLSharedEvent> ev, uint64_t n) { value = n; dispatch_semaphore_signal(told); }];
    id<MTLCommandBuffer> waits = [other commandBuffer], signals = [queue commandBuffer];
    [waits encodeWaitForEvent:event value:1];
    e = [waits blitCommandEncoder];
    [e copyFromBuffer:v sourceOffset:0 toBuffer:v destinationOffset:32 size:16];
    [e endEncoding];
    [waits encodeSignalEvent:event value:2];
    [waits commit];
    e = [signals blitCommandEncoder];
    [e fillBuffer:v range:NSMakeRange(0, 16) value:5];
    [e endEncoding];
    [signals encodeSignalEvent:event value:1];
    [signals commit];
    P([event waitUntilSignaledValue:2 timeoutMS:5000]);
    dispatch_semaphore_wait(told, DISPATCH_TIME_FOREVER);
    [waits waitUntilCompleted];
    P(value), P(event.signaledValue), P(((char *)v.contents)[40]);
    P([event waitUntilSignaledValue:3 timeoutMS:20]);
    event.signaledValue = 7;
    P(event.signaledValue);
    id<MTLSharedEvent> same = [dev newSharedEventWithHandle:[event newSharedEventHandle]];
    P(same.signaledValue);

    MTLResidencySetDescriptor *rd = [MTLResidencySetDescriptor new];
    rd.label = @"set";
    id<MTLResidencySet> set = [dev newResidencySetWithDescriptor:rd error:NULL];
    [set addAllocation:v];
    P(set.allocationCount), P([set containsAllocation:v]), P(set.allocatedSize);
    [set commit];
    P(set.allocatedSize > 0);
    [set removeAllAllocations];
    P(set.allocationCount), P(set.allAllocations.count);
}

static void
blits(void)
{
    puts("--- blits");
    id<MTLBuffer> b = [dev newBufferWithLength:65536 options:0], o = [dev newBufferWithLength:65536 options:0];
    for (int i = 0; i < 65536; i++)
        ((uint8_t *)b.contents)[i] = (uint8_t)(i * 7 + i / 253);
    blit(^(id<MTLBlitCommandEncoder> e) { [e copyFromBuffer:b sourceOffset:12 toBuffer:o destinationOffset:100 size:5000]; });
    printf("buffer %08x\n", sum(o.contents, 65536));

    MTLTextureDescriptor *d = descriptor(MTLTextureType2DArray, MTLPixelFormatRGBA8Unorm, 40, 30, 1, 3, 4);
    d.storageMode = MTLStorageModePrivate;
    id<MTLTexture> a = [dev newTextureWithDescriptor:d], c = [dev newTextureWithDescriptor:d];
    blit(^(id<MTLBlitCommandEncoder> e) {
      for (int s = 0; s < 3; s++)
          for (int l = 0; l < 4; l++)
              [e copyFromBuffer:b sourceOffset:s * 1024 + l * 256 sourceBytesPerRow:256 sourceBytesPerImage:0 sourceSize:MTLSizeMake(40 >> l, 30 >> l, 1) toTexture:a destinationSlice:s
                  destinationLevel:l destinationOrigin:MTLOriginMake(0, 0, 0)];
      [e copyFromTexture:a toTexture:c];
      [e copyFromTexture:a sourceSlice:1 sourceLevel:0 sourceOrigin:MTLOriginMake(4, 5, 0) sourceSize:MTLSizeMake(11, 9, 1) toTexture:c destinationSlice:2 destinationLevel:0
          destinationOrigin:MTLOriginMake(20, 13, 0)];
      [e fillBuffer:o range:NSMakeRange(0, 65536) value:0];
      [e copyFromTexture:c sourceSlice:2 sourceLevel:0 sourceOrigin:MTLOriginMake(0, 0, 0) sourceSize:MTLSizeMake(40, 30, 1) toBuffer:o destinationOffset:0 destinationBytesPerRow:192
          destinationBytesPerImage:0];
      [e copyFromTexture:c sourceSlice:0 sourceLevel:2 sourceOrigin:MTLOriginMake(1, 1, 0) sourceSize:MTLSizeMake(9, 6, 1) toBuffer:o destinationOffset:16384 destinationBytesPerRow:64
          destinationBytesPerImage:0];
    });
    printf("textures %08x\n", sum(o.contents, 65536));

    d = descriptor(MTLTextureType2D, MTLPixelFormatDepth32Float_Stencil8, 16, 16, 1, 1, 1);
    d.storageMode = MTLStorageModePrivate;
    id<MTLTexture> ds = [dev newTextureWithDescriptor:d];
    float *z = o.contents;
    for (int i = 0; i < 256; i++)
        z[i] = i / 256.0f;
    blit(^(id<MTLBlitCommandEncoder> e) {
      MTLSize n = MTLSizeMake(16, 16, 1);
      MTLOrigin zero = MTLOriginMake(0, 0, 0);
      [e copyFromBuffer:o sourceOffset:0 sourceBytesPerRow:64 sourceBytesPerImage:0 sourceSize:n toTexture:ds destinationSlice:0 destinationLevel:0 destinationOrigin:zero options:MTLBlitOptionDepthFromDepthStencil];
      [e copyFromBuffer:b sourceOffset:0 sourceBytesPerRow:16 sourceBytesPerImage:0 sourceSize:n toTexture:ds destinationSlice:0 destinationLevel:0 destinationOrigin:zero options:MTLBlitOptionStencilFromDepthStencil];
      [e copyFromTexture:ds sourceSlice:0 sourceLevel:0 sourceOrigin:zero sourceSize:n toBuffer:o destinationOffset:8192 destinationBytesPerRow:64 destinationBytesPerImage:0 options:MTLBlitOptionDepthFromDepthStencil];
      [e copyFromTexture:ds sourceSlice:0 sourceLevel:0 sourceOrigin:zero sourceSize:n toBuffer:o destinationOffset:16384 destinationBytesPerRow:16 destinationBytesPerImage:0 options:MTLBlitOptionStencilFromDepthStencil];
    });
    printf("depth %08x stencil %08x\n", sum((char *)o.contents + 8192, 1024), sum((char *)o.contents + 16384, 256));
}

/* Each level is the one before it, filtered: of an even size, the mean of four texels. (How a mean between
   two values rounds is up to the GPU, so what's compared is whether each is within one of it.) */
static void
mipmaps(void)
{
    puts("--- mipmaps");
    struct { MTLPixelFormat f; int size; } formats[] = {{MTLPixelFormatR8Unorm, 1}, {MTLPixelFormatRG8Unorm, 2}, {MTLPixelFormatRGBA8Unorm, 4}, {MTLPixelFormatBGRA8Unorm, 4},
                                                        {MTLPixelFormatRGBA8Unorm_sRGB, 4}};
    uint8_t px[16 * 16 * 4];
    for (size_t i = 0; i < sizeof px; i++)
        px[i] = (uint8_t)(i * i / 7 + i * 13);
    for (size_t i = 0; i < sizeof formats / sizeof *formats; i++) {
        int size = formats[i].size;
        bool srgb = formats[i].f == MTLPixelFormatRGBA8Unorm_sRGB;
        if (srgb)   /* (squares of one colour in the first level, two colours side by side in the second) */
            for (int k = 0; k < 16 * 16 * 4; k++)
                px[k] = (k / 8) & 1 ? 200 : 40;
        MTLTextureDescriptor *d = descriptor(MTLTextureType2D, formats[i].f, 16, 16, 1, 1, 5);
        d.usage |= MTLTextureUsageRenderTarget;
        id<MTLTexture> t = [dev newTextureWithDescriptor:d];
        [t replaceRegion:MTLRegionMake2D(0, 0, 16, 16) mipmapLevel:0 withBytes:px bytesPerRow:16 * size];
        blit(^(id<MTLBlitCommandEncoder> e) { [e generateMipmapsForTexture:t]; });
        printf("format %lu:", (unsigned long)formats[i].f);
        uint8_t from[16 * 16 * 4], to[16 * 16 * 4];
        memcpy(from, px, sizeof px);
        for (int l = 1; l < 5; l++) {
            int w = 16 >> l, off = 0;
            [t getBytes:to bytesPerRow:w * size fromRegion:MTLRegionMake2D(0, 0, w, w) mipmapLevel:l];
            for (int y = 0; y < w; y++)
                for (int x = 0; x < w * size; x++) {
                    int c = x % size, a = (x / size * 2) * size + c, row = 2 * w * size;
                    float mean = (from[2 * y * row + a] + from[2 * y * row + a + size] + from[(2 * y + 1) * row + a] + from[(2 * y + 1) * row + a + size]) / 4.0f;
                    off += fabsf(to[y * w * size + x] - mean) > 1;
                }
            if (srgb)
                printf(" %d %d", to[0], to[3]);
            else
                printf(" off %d", off);
            memcpy(from, to, sizeof to);
        }
        puts("");
    }
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info info = {0};
        dladdr((const void *)MTLCreateSystemDefaultDevice, &info);
        dev = TEST_DEVICE();
        printf("%s: %s\n", info.dli_fname, dev.name.UTF8String);
        if (!dev)
            return 1;
        queue = [dev newCommandQueue];
        P(dev.hasUnifiedMemory), P(dev.isRemovable), P(MTLCopyAllDevices().count), P([dev supportsTextureSampleCount:4]), P([dev supportsTextureSampleCount:3]);
        for (int n = 1; n <= 4; n *= 2) {
            MTLSamplePosition s[4];
            [dev getDefaultSamplePositions:s count:n];
            for (int i = 0; i < n; i++)
                printf("(%g %g) ", s[i].x, s[i].y);
        }
        puts("");
        buffers();
        textures();
        heaps();
        commands();
        blits();
        mipmaps();
    }
    return 0;
}
