// SPDX-License-Identifier: MIT OR Apache-2.0
// MetalPerformanceShaders' core: which devices, images and their descriptors, bytes read and written in both layouts, batches,
// temporary images, matrices, vectors and states, command buffers, kernels' copies and archives.
// On macOS's device and Finch's; the first line differs.
#import <MetalPerformanceShaders/MetalPerformanceShaders.h>
#import <dlfcn.h>

static id<MTLDevice> dev;
static id<MTLCommandQueue> queue;

static void
finish(id<MTLCommandBuffer> c)
{
    [c commit], [c waitUntilCompleted];
    if (c.status != MTLCommandBufferStatusCompleted) printf("status %ld: %s\n", (long)c.status, c.error.localizedDescription.UTF8String);
}
static void
image(const char *what, MPSImage *i)
{
    NSRange at = [i.label rangeOfString:@" of 0x"];
    NSString *label = at.length ? [[i.label substringToIndex:at.location] stringByAppendingString:[i.label substringFromIndex:[i.label rangeOfString:@" " options:0 range:NSMakeRange(at.location + 4, i.label.length - at.location - 4)].location]] : i.label;
    printf("%s: %s %lux%lu, %lu channels, %lu images, type %lu, format %lu, precision %lu, usage %lu, channel format %lu, pixel %zu, parent %d, label %s\n", what, object_getClassName(i), i.width, i.height, i.featureChannels, i.numberOfImages, i.textureType, i.pixelFormat, i.precision, i.usage, i.featureChannelFormat, i.pixelSize, i.parent != nil, label.UTF8String);
}
static void
texture(id<MTLTexture> t)
{
    printf("  texture type %lu, format %lu, %lux%lux%lu, array %lu, levels %lu, usage %lu, storage %lu, cache %lu\n", t.textureType, t.pixelFormat, t.width, t.height, t.depth, t.arrayLength, t.mipmapLevelCount, t.usage, t.storageMode, t.cpuCacheMode);
}
static void
descriptor(const char *what, MPSImageDescriptor *d)
{
    printf("%s: %lux%lu, %lu channels, %lu images, format %lu, channel format %lu, cache %lu, storage %lu, usage %lu\n", what, d.width, d.height, d.featureChannels, d.numberOfImages, d.pixelFormat, d.channelFormat, d.cpuCacheMode, d.storageMode, d.usage);
}

static void
images(void)
{
    puts("--- images");
    descriptor("new", [MPSImageDescriptor new]);
    for (NSUInteger f = 1; f <= 4; f++)
        for (NSUInteger n = 1; n <= 9; n += n < 5 ? 1 : 4) {
            MPSImageDescriptor *d = [MPSImageDescriptor imageDescriptorWithChannelFormat:(MPSImageFeatureChannelFormat)f width:7 height:5 featureChannels:n];
            descriptor("short", d);
            MPSImage *i = [[MPSImage alloc] initWithDevice:dev imageDescriptor:d];
            image("  image", i), texture(i.texture);
        }
    MPSImageDescriptor *d = [MPSImageDescriptor imageDescriptorWithChannelFormat:MPSImageFeatureChannelFormatFloat32 width:3 height:2 featureChannels:6 numberOfImages:3 usage:MTLTextureUsageShaderRead];
    descriptor("long", d);
    d.storageMode = MTLStorageModePrivate, d.cpuCacheMode = MTLCPUCacheModeWriteCombined, d.width = 9, d.channelFormat = MPSImageFeatureChannelFormatUnorm8;
    descriptor("changed", d), descriptor("copied", [d copy]);
    d.storageMode = MTLStorageModeShared, d.cpuCacheMode = 0, d.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    MPSImage *three = [[MPSImage alloc] initWithDevice:dev imageDescriptor:d];
    three.label = @"three";
    image("three", three), texture(three.texture);
    printf("label %s, device %d\n", three.texture.label.UTF8String, three.device == dev);
    MPSImageBatch *all = [three batchRepresentation], *some = [three batchRepresentationWithSubRange:NSMakeRange(1, 2)];
    printf("batches %lu %lu\n", all.count, some.count);
    for (MPSImage *i in some) image("  one", i), texture(i.texture);
    MPSImageDescriptor *one = [MPSImageDescriptor imageDescriptorWithChannelFormat:MPSImageFeatureChannelFormatFloat16 width:4 height:4 featureChannels:12];
    MPSImage *whole = [[MPSImage alloc] initWithDevice:dev imageDescriptor:one], *sub = [whole subImageWithFeatureChannelRange:NSMakeRange(4, 8)];
    image("part", sub), texture(sub.texture);
    printf("its parent %d\n", sub.parent == whole);
    MPSImage *slices = [[MPSImage alloc] initWithParentImage:whole sliceRange:NSMakeRange(1, 1) featureChannels:3];
    image("slices", slices), texture(slices.texture);
    const MTLPixelFormat formats[] = {MTLPixelFormatR8Unorm, MTLPixelFormatRG8Unorm, MTLPixelFormatRGBA8Unorm, MTLPixelFormatBGRA8Unorm, MTLPixelFormatRGBA8Unorm_sRGB, MTLPixelFormatR16Unorm, MTLPixelFormatRG16Float, MTLPixelFormatRGBA16Float, MTLPixelFormatR32Float, MTLPixelFormatRGBA32Float};
    const NSUInteger channels[] = {1, 2, 4, 4, 4, 1, 2, 4, 1, 4};
    for (size_t k = 0; k < sizeof formats / sizeof *formats; k++) {
        MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:formats[k] width:6 height:3 mipmapped:NO];
        id<MTLTexture> x = [dev newTextureWithDescriptor:t];
        MPSImage *i = [[MPSImage alloc] initWithTexture:x featureChannels:channels[k]];
        image("of a texture", i);
        printf("  the same %d\n", i.texture == x);
    }
    // What a texel of more components than the image has channels holds after bytes were written.
    for (NSUInteger n = 3; n < 7; n++) {
        MPSImage *i = [[MPSImage alloc] initWithDevice:dev imageDescriptor:[MPSImageDescriptor imageDescriptorWithChannelFormat:MPSImageFeatureChannelFormatUnorm8 width:2 height:1 featureChannels:n]];
        uint8_t in[16], out[16];
        for (int k = 0; k < 16; k++) in[k] = (uint8_t)(k + 1);
        [i writeBytes:in dataLayout:MPSDataLayoutHeightxWidthxFeatureChannels imageIndex:0];
        for (NSUInteger slice = 0; slice < i.texture.arrayLength; slice++) {
            [i.texture getBytes:out bytesPerRow:8 bytesPerImage:8 fromRegion:MTLRegionMake2D(0, 0, 2, 1) mipmapLevel:0 slice:slice];
            printf("%lu channels, slice %lu:", n, slice);
            for (int k = 0; k < 8; k++) printf(" %d", out[k]);
            printf("\n");
        }
    }
    for (NSUInteger f = 1; f <= 4; f++)
        for (NSUInteger n = 1; n <= 5; n++)
            for (NSUInteger m = 1; m <= 2; m++) printf(" %x", MPSGetImageType([[MPSImage alloc] initWithDevice:dev imageDescriptor:[MPSImageDescriptor imageDescriptorWithChannelFormat:(MPSImageFeatureChannelFormat)f width:2 height:1 featureChannels:n numberOfImages:m usage:3]]));
    printf("\n");
    MPSImage *lazy = [[MPSImage alloc] initWithDevice:dev imageDescriptor:one];
    printf("before memory: purgeable %lu, size %lu", [lazy setPurgeableState:MPSPurgeableStateKeepCurrent], lazy.resourceSize);
    printf(", %lu, %lu, %lu\n", [lazy setPurgeableState:MPSPurgeableStateVolatile], [lazy setPurgeableState:MPSPurgeableStateNonVolatile], [lazy setPurgeableState:MPSPurgeableStateKeepCurrent]);
    __block NSInteger sum = 0;
    NSInteger ended = MPSImageBatchIterate(all, ^NSInteger(MPSImage *i, NSUInteger n) { sum += (NSInteger)(n + 1) * (NSInteger)i.width; return n == 1 ? 5 : NSIntegerMin; });
    printf("iterated %ld %ld, read counts %lu\n", ended, sum, MPSImageBatchIncrementReadCount(all, 1));
    printf("purgeable %lu, sizes %d %d\n", [three setPurgeableState:MPSPurgeableStateKeepCurrent], three.resourceSize >= 9 * 2 * 4 * 6, MPSImageBatchResourceSize(all) >= 9 * 2 * 4 * 6);
}

static void
bytes(void)
{
    puts("--- bytes");
    for (int f = 1; f <= 4; f++) {
        size_t size = f == 1 ? 1 : f == 4 ? 4 : 2;
        for (NSUInteger channels = 1; channels <= 8; channels += channels < 3 ? 1 : channels == 3 ? 2 : 3)
            for (int layout = 0; layout < 2; layout++) {
                MPSImage *i = [[MPSImage alloc] initWithDevice:dev imageDescriptor:[MPSImageDescriptor imageDescriptorWithChannelFormat:(MPSImageFeatureChannelFormat)f width:4 height:3 featureChannels:channels numberOfImages:2 usage:MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite]];
                NSUInteger n = 12 * channels;
                uint8_t in[2][12 * 8 * 4], out[12 * 8 * 4];
                for (int k = 0; k < 2; k++) {
                    for (NSUInteger b = 0; b < n; b++) {
                        float v = (float)(b + 1 + (NSUInteger)k * 100) / 4;
                        __fp16 h = (__fp16)v;
                        uint16_t w = (uint16_t)(b * 517 + (NSUInteger)k);
                        uint8_t c = (uint8_t)(b * 3 + (NSUInteger)k);
                        memcpy(in[k] + b * size, f == 1 ? (void *)&c : f == 2 ? (void *)&w : f == 3 ? (void *)&h : (void *)&v, size);
                    }
                    [i writeBytes:in[k] dataLayout:(MPSDataLayout)layout imageIndex:(NSUInteger)k];
                }
                printf("format %d, %lu channels, layout %d:", f, channels, layout);
                for (int other = 0; other < 2; other++) {
                    memset(out, 0xaa, sizeof out);
                    [i readBytes:out dataLayout:(MPSDataLayout)other imageIndex:1];
                    printf(" %d", other == layout ? memcmp(out, in[1], n * size) == 0 : 0);
                    uint32_t h = 0;
                    for (NSUInteger b = 0; b < n * size; b++) h = h * 31 + out[b];
                    printf(" %08x", h);
                }
                // A part, in rows of the app's own length, from the middle of the channels.
                memset(out, 0xaa, sizeof out);
                MPSImageReadWriteParams p = {channels > 5 ? 4 : 0, channels > 5 ? 4 : channels};
                NSUInteger row = layout ? 3 * size : 3 * (p.numberOfFeatureChannelsToReadWrite) * size;
                [i readBytes:out dataLayout:(MPSDataLayout)layout bytesPerRow:row region:MTLRegionMake2D(1, 1, 2, 2) featureChannelInfo:p imageIndex:0];
                printf(" part");
                for (NSUInteger b = 0; b < 48; b++) printf(" %02x", out[b]);
                memset(out, 0, sizeof out);
                [i writeBytes:out dataLayout:(MPSDataLayout)layout bytesPerRow:row region:MTLRegionMake2D(1, 1, 2, 2) featureChannelInfo:p imageIndex:0];
                [i readBytes:out dataLayout:MPSDataLayoutHeightxWidthxFeatureChannels imageIndex:0];
                uint32_t h = 0;
                for (NSUInteger b = 0; b < n * size; b++) h = h * 31 + out[b];
                printf(" %08x\n", h);
            }
    }
}

static void
matrices(void)
{
    puts("--- matrices, vectors");
    const MPSDataType types[] = {MPSDataTypeFloat32, MPSDataTypeFloat16, MPSDataTypeInt8, MPSDataTypeInt16, MPSDataTypeUInt8, MPSDataTypeUInt32, MPSDataTypeUnorm8};
    for (size_t t = 0; t < sizeof types / sizeof *types; t++) {
        printf("type %08x:", types[t]);
        for (NSUInteger n = 1; n < 1200; n += n < 40 ? 1 : n / 3) printf(" %zu/%zu", [MPSMatrixDescriptor rowBytesForColumns:n dataType:types[t]], [MPSVectorDescriptor vectorBytesForLength:n dataType:types[t]]);
        printf(" %zu\n", MPSSizeofMPSDataType(types[t]));
    }
    MPSMatrixDescriptor *m = [MPSMatrixDescriptor matrixDescriptorWithRows:3 columns:5 rowBytes:32 dataType:MPSDataTypeFloat32], *n = [MPSMatrixDescriptor matrixDescriptorWithRows:3 columns:5 matrices:4 rowBytes:32 matrixBytes:128 dataType:MPSDataTypeFloat32];
    printf("%lu %lu %lu %lu %lu %x\n", m.rows, m.columns, m.matrices, m.rowBytes, m.matrixBytes, m.dataType);
    printf("%lu %lu %lu %lu %lu %x\n", n.rows, n.columns, n.matrices, n.rowBytes, n.matrixBytes, n.dataType);
    m.rows = 4, m.rowBytes = 64;
    printf("%lu %lu %lu %lu %lu %x\n", m.rows, m.columns, m.matrices, m.rowBytes, m.matrixBytes, m.dataType);
    MPSVectorDescriptor *v = [MPSVectorDescriptor vectorDescriptorWithLength:9 dataType:MPSDataTypeFloat16], *w = [MPSVectorDescriptor vectorDescriptorWithLength:9 vectors:3 vectorBytes:48 dataType:MPSDataTypeFloat16];
    printf("%lu %lu %lu %x, %lu %lu %lu %x\n", v.length, v.vectors, v.vectorBytes, v.dataType, w.length, w.vectors, w.vectorBytes, w.dataType);
    id<MTLBuffer> b = [dev newBufferWithLength:1024 options:0];
    NSArray *all = @[[[MPSMatrix alloc] initWithBuffer:b descriptor:m], [[MPSMatrix alloc] initWithBuffer:b offset:64 descriptor:n], [[MPSMatrix alloc] initWithDevice:dev descriptor:n]];
    for (MPSMatrix *x in all) printf("matrix %lu %lu %lu %lu %lu %x at %lu, its buffer %d, length %lu, storage %lu, size %d, device %d\n", x.rows, x.columns, x.matrices, x.rowBytes, x.matrixBytes, x.dataType, x.offset, x.data == b, x.data.length, x.data.storageMode, x.resourceSize >= 256, x.device == dev);
    NSArray *more = @[[[MPSVector alloc] initWithBuffer:b descriptor:v], [[MPSVector alloc] initWithBuffer:b offset:64 descriptor:w], [[MPSVector alloc] initWithDevice:dev descriptor:w]];
    for (MPSVector *x in more) printf("vector %lu %lu %lu %x at %lu, its buffer %d, length %lu, storage %lu, size %d, device %d\n", x.length, x.vectors, x.vectorBytes, x.dataType, x.offset, x.data == b, x.data.length, x.data.storageMode, x.resourceSize >= 18, x.device == dev);
    id<MTLCommandBuffer> c = [queue commandBuffer];
    [all[2] synchronizeOnCommandBuffer:c], [more[2] synchronizeOnCommandBuffer:c];
    [MPSTemporaryMatrix prefetchStorageWithCommandBuffer:c matrixDescriptorList:@[n]], [MPSTemporaryVector prefetchStorageWithCommandBuffer:c descriptorList:@[w]];
    MPSTemporaryMatrix *tm = [MPSTemporaryMatrix temporaryMatrixWithCommandBuffer:c matrixDescriptor:n];
    MPSTemporaryVector *tv = [MPSTemporaryVector temporaryVectorWithCommandBuffer:c descriptor:w];
    printf("temporary %lu %lu, count %lu, %s\n", tm.rows, tm.matrixBytes, tm.readCount, object_getClassName(tm));
    printf("temporary %lu %lu, count %lu, %s\n", tv.length, tv.vectorBytes, tv.readCount, object_getClassName(tv));
    printf("storage %lu %lu, long enough %d %d\n", tm.data.storageMode, tv.data.storageMode, tm.data.length >= 512, tv.data.length >= 144);
    id<MTLBlitCommandEncoder> e = [c blitCommandEncoder];
    [e fillBuffer:tm.data range:NSMakeRange(tm.offset, 512) value:7], [e copyFromBuffer:tm.data sourceOffset:tm.offset toBuffer:b destinationOffset:512 size:512], [e endEncoding];
    tm.readCount = 3;
    printf("count %lu\n", tm.readCount);
    tm.readCount = 0, tv.readCount = 0;
    printf("count %lu %lu\n", tm.readCount, tv.readCount);
    finish(c);
    printf("%d %d\n", ((uint8_t *)b.contents)[512], ((uint8_t *)b.contents)[1023]);
}

static void
temporary(void)
{
    puts("--- temporary images");
    id<MTLCommandBuffer> c = [queue commandBuffer];
    MPSImageDescriptor *d = [MPSImageDescriptor imageDescriptorWithChannelFormat:MPSImageFeatureChannelFormatFloat32 width:8 height:4 featureChannels:4];
    d.storageMode = MTLStorageModePrivate;
    [MPSTemporaryImage prefetchStorageWithCommandBuffer:c imageDescriptorList:@[d, d]];
    MPSTemporaryImage *a = [MPSTemporaryImage temporaryImageWithCommandBuffer:c imageDescriptor:d];
    image("temporary", a), texture(a.texture);
    printf("count %lu\n", a.readCount);
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRG16Float width:6 height:5 mipmapped:NO];
    t.storageMode = MTLStorageModePrivate, t.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    MPSTemporaryImage *b = [MPSTemporaryImage temporaryImageWithCommandBuffer:c textureDescriptor:t];
    image("of a texture descriptor", b), texture(b.texture);
    t.textureType = MTLTextureType2DArray, t.arrayLength = 3, t.pixelFormat = MTLPixelFormatRGBA16Float;
    MPSTemporaryImage *e = [MPSTemporaryImage temporaryImageWithCommandBuffer:c textureDescriptor:t featureChannels:4];
    image("with channels", e), texture(e.texture);
    NSArray *batch = @[a, b, e, a];
    printf("unique %lu:", MPSImageBatchIncrementReadCount(batch, 2));
    for (MPSTemporaryImage *i in batch) printf(" %lu", i.readCount);
    a.readCount = 0, b.readCount = 0, e.readCount = 0;
    printf("\nallocators %s %s\n", [(id)[MPSImage defaultAllocator] conformsToProtocol:@protocol(MPSImageAllocator)] ? "yes" : "no", [(id)[MPSTemporaryImage defaultAllocator] conformsToProtocol:@protocol(MPSImageAllocator)] ? "yes" : "no");
    MPSKernel *k = [[MPSKernel alloc] initWithDevice:dev];
    MPSImage *x = [[MPSImage defaultAllocator] imageForCommandBuffer:c imageDescriptor:d kernel:k];
    MPSTemporaryImage *y = (MPSTemporaryImage *)[[MPSTemporaryImage defaultAllocator] imageForCommandBuffer:c imageDescriptor:d kernel:k];
    image("allocated", x), image("allocated", y);
    y.readCount = 0;
    finish(c);
}

static void
states(void)
{
    puts("--- states");
    MTLTextureDescriptor *t = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatR32Float width:6 height:5 mipmapped:NO];
    id<MTLCommandBuffer> c = [queue commandBuffer];
    MPSStateResourceList *l = [MPSStateResourceList resourceListWithBufferSizes:64, 32, nil];
    [l appendTexture:t], [l appendBuffer:16];
    id<MTLBuffer> b = [dev newBufferWithLength:48 options:0];
    id<MTLTexture> x = [dev newTextureWithDescriptor:t];
    t.storageMode = MTLStorageModePrivate, t.usage = MTLTextureUsageShaderRead | MTLTextureUsageShaderWrite;
    NSArray<MPSState *> *all = @[
        [[MPSState alloc] initWithDevice:dev bufferSize:80], [[MPSState alloc] initWithDevice:dev textureDescriptor:t], [[MPSState alloc] initWithDevice:dev resourceList:l], [[MPSState alloc] initWithResource:b], [[MPSState alloc] initWithResource:nil], [[MPSState alloc] initWithResources:@[b, x]],
        [MPSState temporaryStateWithCommandBuffer:c bufferSize:80], [MPSState temporaryStateWithCommandBuffer:c textureDescriptor:t], [MPSState temporaryStateWithCommandBuffer:c], [MPSState temporaryStateWithCommandBuffer:c resourceList:l]];
    for (MPSState *s in all) {
        printf("%s, %lu resources, temporary %d, count %lu, label %s\n", object_getClassName(s), s.resourceCount, s.isTemporary, s.readCount, s.label.UTF8String);
        for (NSUInteger i = 0; i < s.resourceCount; i++) {
            MPSStateResourceType type = [s resourceTypeAtIndex:i];
            MPSStateTextureInfo n = {};
            if (type == MPSStateResourceTypeTexture) n = [s textureInfoAtIndex:i];
            printf("  type %lu, %lu bytes, texture %lux%lux%lu, array %lu, format %lu, type %lu, usage %lu; there %d", type, type == MPSStateResourceTypeBuffer ? [s bufferSizeAtIndex:i] : 0, n.width, n.height, n.depth, n.arrayLength, n.pixelFormat, n.textureType, n.usage, [s resourceAtIndex:i allocateMemory:NO] != nil);
            id<MTLResource> r = [s resourceAtIndex:i allocateMemory:YES];
            printf(" %d, then %d, storage %lu, the app's %d\n", r != nil, [s resourceAtIndex:i allocateMemory:NO] == r, r.storageMode, r == b || r == x);
        }
    }
    printf("unique %lu, size %d\n", MPSStateBatchIncrementReadCount(@[all[6], all[6], all[7]], 1), MPSStateBatchResourceSize(@[all[0], all[3]]) >= 128);
    printf("counts %lu %lu %lu\n", all[0].readCount, all[6].readCount, all[7].readCount);
    MPSStateBatchSynchronize(@[all[0]], c);
    for (NSUInteger i = 6; i < 10; i++) all[i].readCount = 0;
    finish(c);
}

@interface Counted : MPSKernel
@property int n;
@end
@implementation Counted
- (instancetype)copyWithZone:(NSZone *)zone device:(id<MTLDevice>)device
{
    Counted *c = [super copyWithZone:zone device:device];
    c.n = self.n + 1;
    return c;
}
@end

static void
kernels(void)
{
    puts("--- kernels, command buffers");
    printf("supported without one %d, no clip %ld %ld %ld %ld\n", MPSSupportsMTLDevice(nil), MPSRectNoClip.origin.x, MPSRectNoClip.origin.z, MPSRectNoClip.size.width, MPSRectNoClip.size.depth);
    Counted *k = [[Counted alloc] initWithDevice:dev];
    printf("options %lu, label %s, device %d\n", k.options, k.label.UTF8String, k.device == dev);
    k.options = MPSKernelOptionsVerbose | MPSKernelOptionsInsertDebugGroups, k.label = @"mine", k.n = 4;
    Counted *copy = [k copy], *there = [k copyWithZone:nil device:dev];
    printf("copy %lu %s %d %d, %lu %s %d\n", copy.options, copy.label.UTF8String, copy.device == dev, copy.n, there.options, there.label.UTF8String, there.n);
    NSError *error = nil;
    MPSKernel *plain = [[MPSKernel alloc] initWithDevice:dev];
    plain.options = MPSKernelOptionsAllowReducedPrecision, plain.label = @"kept";
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:plain requiringSecureCoding:YES error:&error];
    NSDictionary *archive = [NSPropertyListSerialization propertyListWithData:data options:0 format:nil error:&error];
    NSDictionary *object = archive[@"$objects"][1];
    for (NSString *key in [object.allKeys sortedArrayUsingSelector:@selector(compare:)]) printf("  %s = %s\n", key.UTF8String, [object[key] isKindOfClass:NSNumber.class] ? [object[key] description].UTF8String : "...");
    id original = archive[@"$objects"][[[object[@"MPSKernel.originalDevice"] valueForKey:@"description"] intValue]];
    printf("device kept as %s\n", [original isKindOfClass:NSString.class] ? "a string" : [original isKindOfClass:NSData.class] ? "data" : object_getClassName(original));
    MPSKernel *back = [MPSKeyedUnarchiver unarchivedObjectOfClass:MPSKernel.class fromData:data device:dev error:&error];
    printf("back %s %lu %s %d\n", object_getClassName(back), back.options, back.label.UTF8String, back.device == dev);
    printf("wrong class %d", [MPSKeyedUnarchiver unarchivedObjectOfClass:NSString.class fromData:data device:dev error:&error] == nil);
    printf(", %ld\n", (long)error.code);
    MPSKeyedUnarchiver *u = [[MPSKeyedUnarchiver alloc] initForReadingFromData:data device:dev error:&error];
    printf("unarchiver %d %d\n", u.mpsMTLDevice == dev, u.requiresSecureCoding);

    id<MTLCommandBuffer> c = [queue commandBuffer];
    c.label = @"root";
    MPSCommandBuffer *m = [MPSCommandBuffer commandBufferWithCommandBuffer:c];
    printf("%s, wraps %d, root %d, label %s, predicate %d, heaps %d, status %lu, queue %d\n", object_getClassName(m), m.commandBuffer == c, m.rootCommandBuffer == c, m.label.UTF8String, m.predicate != nil, m.heapProvider != nil, m.status, m.commandQueue == queue);
    MPSCommandBuffer *twice = [MPSCommandBuffer commandBufferWithCommandBuffer:m];
    printf("wrapped again %d %d %d\n", twice == m, twice.commandBuffer == m, twice.rootCommandBuffer == c);
    id<MTLBuffer> b = [dev newBufferWithLength:16 options:0];
    __block int done = 0;
    [m addCompletedHandler:^(id<MTLCommandBuffer> x) { done++; }];
    id<MTLBlitCommandEncoder> e = [m blitCommandEncoder];
    [e fillBuffer:b range:NSMakeRange(0, 8) value:3], [e endEncoding];
    [m commitAndContinue];
    printf("went on %d\n", m.commandBuffer != c);
    e = [m blitCommandEncoder];
    [e fillBuffer:b range:NSMakeRange(8, 8) value:5], [e endEncoding];
    [m commit], [m waitUntilCompleted], [c waitUntilCompleted];
    printf("%d %d, status %lu %lu, done %d\n", ((uint8_t *)b.contents)[0], ((uint8_t *)b.contents)[15], c.status, m.status, done);
    MPSCommandBuffer *q = [MPSCommandBuffer commandBufferFromCommandQueue:queue];
    printf("from a queue: retains %d, status %lu\n", q.retainedReferences, q.status);
    MPSPredicate *p = [MPSPredicate predicateWithBuffer:b offset:8], *empty = [[MPSPredicate alloc] initWithDevice:dev];
    printf("predicate %d %lu, %lu %d\n", p.predicateBuffer == b, p.predicateOffset, empty.predicateBuffer.length, *(int *)empty.predicateBuffer.contents);
    q.predicate = p;
    printf("%d\n", q.predicate == p);
    finish(q);
}

int
main(void)
{
    @autoreleasepool {
        setenv("FINCH_METAL_SOFTWARE", "1", 1);
        dev = MTLCreateSystemDefaultDevice();
        Dl_info where = {};
        dladdr((void *)MPSSupportsMTLDevice, &where);
        printf("%s %s\n", dev.name.UTF8String, where.dli_fname);
        queue = [dev newCommandQueue];
        images(), bytes(), matrices(), temporary(), states(), kernels();
    }
    return 0;
}
