/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Metal's file queues ("fast resource loading"): files, plain and compressed, into memory, buffers and textures; order, events, status, errors. */
#import "metal-device.h"
#import <Foundation/Foundation.h>

enum { Length = 300000 };
static id<MTLDevice> dev;
static NSString *folder;
static NSURL *file(NSString *name) { return [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]]; }

static NSString *
said(NSError *e)
{
    if (!e) return @"no error";
    NSString *s = [NSString stringWithFormat:@"%@ %ld: %@", e.domain, (long)e.code, e.localizedDescription];
    return [s stringByReplacingOccurrencesOfString:folder withString:@"(folder)"];
}
static unsigned
sum(const void *p, size_t n)
{
    unsigned h = 2166136261u;
    for (size_t i = 0; i < n; i++) h = (h ^ ((const uint8_t *)p)[i]) * 16777619u;
    return h;
}
static id<MTLIOCommandQueue>
newQueue(MTLIOCommandQueueType type)
{
    MTLIOCommandQueueDescriptor *d = [[MTLIOCommandQueueDescriptor alloc] init];
    d.type = type;
    NSError *e = nil;
    id<MTLIOCommandQueue> q = [dev newIOCommandQueueWithDescriptor:d error:&e];
    if (!q) printf("no queue: %s\n", said(e).UTF8String);
    return q;
}
static void
handle(const char *what, id<MTLIOFileHandle> h, NSError *e)
{
    printf("handle, %s: %s, %s\n", what, h ? "made" : "nil", said(e).UTF8String);
}

@interface Scratch : NSObject <MTLIOScratchBuffer>
@property (readonly) id<MTLBuffer> buffer;
@end
@implementation Scratch
- (instancetype)initWithSize:(NSUInteger)size { if ((self = [super init])) _buffer = [dev newBufferWithLength:size options:0]; return self; }
@end
@interface Allocator : NSObject <MTLIOScratchBufferAllocator>
@property BOOL refuses;
@end
@implementation Allocator
- (id<MTLIOScratchBuffer>)newScratchBufferWithMinimumSize:(NSUInteger)size { return self.refuses ? nil : [[Scratch alloc] initWithSize:size]; }
@end

static void
load(const char *what, id<MTLIOCommandQueue> q, id<MTLIOFileHandle> h, size_t offset, size_t size)
{
    const size_t there = offset >= Length ? 0 : MIN(size, Length - offset);          /* (what's past a file's end is left open: macOS gives any memory's) */
    uint8_t *to = malloc(size + 16);
    memset(to, 0xee, size + 16);
    id<MTLBuffer> buffer = [dev newBufferWithLength:size + 32 options:0], status = [dev newBufferWithLength:64 options:0];
    memset(buffer.contents, 0xee, size + 32), memset(status.contents, 0xee, 64);
    id<MTLIOCommandBuffer> b = [q commandBuffer];
    __block int called = 0;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [b addCompletedHandler:^(id<MTLIOCommandBuffer> x) { called += x.status != MTLIOStatusPending; dispatch_semaphore_signal(done); }];
    [b loadBytes:to size:size sourceHandle:h sourceHandleOffset:offset];
    [b loadBuffer:buffer offset:16 size:size sourceHandle:h sourceHandleOffset:offset];
    [b copyStatusToBuffer:status offset:8];
    long before = (long)b.status;
    [b commit], [b waitUntilCompleted];
    dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 10 * NSEC_PER_SEC));
    const uint8_t *in = buffer.contents;
    BOOL ok = b.status == MTLIOStatusComplete;
    printf("%s: status %ld then %ld, %s; handler %d; in the buffer %lld, after it %x\n", what, before, (long)b.status, said(b.error).UTF8String, called,
           *(long long *)((char *)status.contents + 8), ((uint8_t *)status.contents)[16]);
    if (ok) printf("  bytes %08x %08x, around %x %x %x\n", sum(to, there), sum(in + 16, there), to[size], in[15], in[16 + size]);
    free(to);
}

int
main(void)
{
    @autoreleasepool {
        dev = TEST_DEVICE();
        folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-metal-files-%d", getpid()]];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        uint8_t *data = malloc(Length);
        unsigned seed = 7;
        for (int i = 0; i < Length; i++) data[i] = i / 1000 % 3 == 2 ? (uint8_t)((seed = seed * 1103515245 + 12345) >> 16) : (uint8_t)(i / 64 + 1);
        [[NSData dataWithBytes:data length:Length] writeToURL:file(@"plain") atomically:NO];
        [NSData.data writeToURL:file(@"empty") atomically:NO];
        static const char *const methods[] = {"zlib", "lzfse", "lz4", "lzma"};         /* (LZBitmap: metal-missing-test) */

        NSError *e = nil;
        id<MTLIOFileHandle> plain = [dev newIOFileHandleWithURL:file(@"plain") error:&e];
        handle("plain", plain, e);
        printf("label %s\n", plain.label.UTF8String ?: "nil");
        plain.label = @"of mine";
        printf("label %s\n", plain.label.UTF8String ?: "nil");
        e = nil, handle("missing", [dev newIOFileHandleWithURL:file(@"missing") error:&e], e);
        e = nil, handle("missing, compressed", [dev newIOFileHandleWithURL:file(@"missing") compressionMethod:MTLIOCompressionMethodLZ4 error:&e], e);
        e = nil, handle("a folder", [dev newIOFileHandleWithURL:[NSURL fileURLWithPath:folder] error:&e], e);
        e = nil, handle("empty", [dev newIOFileHandleWithURL:file(@"empty") error:&e], e);
        e = nil, handle("of the web", [dev newIOFileHandleWithURL:[NSURL URLWithString:@"https://example.com/a"] error:&e], e);
        e = nil, handle("plain as compressed", [dev newIOFileHandleWithURL:file(@"plain") compressionMethod:MTLIOCompressionMethodLZ4 error:&e], e);
        e = nil, handle("empty as compressed", [dev newIOFileHandleWithURL:file(@"empty") compressionMethod:MTLIOCompressionMethodLZ4 error:&e], e);

        id<MTLIOCommandQueue> serial = newQueue(MTLIOCommandQueueTypeSerial), concurrent = newQueue(MTLIOCommandQueueTypeConcurrent);
        printf("queue's label %s\n", serial.label.UTF8String ?: "nil");
        load("all of it", serial, plain, 0, Length);
        load("a part", concurrent, plain, 12345, 70001);
        load("the last byte", serial, plain, Length - 1, 1);
        load("over the end", serial, plain, Length - 100, 200);
        load("after the end", serial, plain, Length + 100, 100);
        for (int m = 0; m < 4; m++) {
            NSURL *u = file(@(methods[m]));
            for (size_t chunk = 0; chunk < 2; chunk++) {
                MTLIOCompressionContext c = MTLIOCreateCompressionContext(u.fileSystemRepresentation, m, chunk ? 5000 : MTLIOCompressionContextDefaultChunkSize());
                MTLIOCompressionContextAppendData(c, data, Length);
                printf("%s, %s chunks: written %ld\n", methods[m], chunk ? "small" : "usual", (long)MTLIOFlushAndDestroyCompressionContext(c));
                e = nil;
                id<MTLIOFileHandle> h = [dev newIOFileHandleWithURL:u compressionMethod:m error:&e];
                handle(methods[m], h, e);
                if (!h) continue;
                load("  all", serial, h, 0, Length);
                load("  across chunks", concurrent, h, 4990, 140000);
                load("  over the end", serial, h, Length - 10, 20);
            }
        }

        /* textures */
        struct { const char *name; MTLPixelFormat format; MTLTextureType type; MTLSize size; NSUInteger row, image, slice, level; MTLOrigin origin; MTLSize whole; } t[] = {
            {"2D", MTLPixelFormatRGBA8Unorm, MTLTextureType2D, {64, 32, 1}, 256, 256 * 32, 0, 0, {0, 0, 0}, {64, 32, 1}},
            {"a part, wide rows", MTLPixelFormatRGBA8Unorm, MTLTextureType2D, {10, 7, 1}, 300, 2100, 0, 0, {5, 6, 0}, {64, 32, 1}},
            {"slice and level", MTLPixelFormatR16Unorm, MTLTextureType2DArray, {16, 8, 1}, 32, 256, 2, 1, {4, 2, 0}, {64, 32, 1}},
            {"3D", MTLPixelFormatRG8Unorm, MTLTextureType3D, {8, 8, 3}, 16, 150, 0, 0, {1, 2, 3}, {16, 16, 8}},
            {"blocks", MTLPixelFormatBC1_RGBA, MTLTextureType2D, {32, 16, 1}, 64, 256, 0, 0, {16, 4, 0}, {64, 32, 1}},
        };
        for (int compressed = 0; compressed < 2; compressed++)
            for (size_t i = 0; i < sizeof t / sizeof *t; i++) {
                MTLTextureDescriptor *d = [[MTLTextureDescriptor alloc] init];
                d.pixelFormat = t[i].format, d.textureType = t[i].type, d.width = t[i].whole.width, d.height = t[i].whole.height, d.depth = t[i].whole.depth;
                d.arrayLength = t[i].slice + 1, d.mipmapLevelCount = t[i].level + 1, d.storageMode = MTLStorageModeShared, d.usage = MTLTextureUsageShaderRead;
                id<MTLTexture> x = [dev newTextureWithDescriptor:d];
                NSUInteger w = MAX(d.width >> t[i].level, 1u), h = MAX(d.height >> t[i].level, 1u), z = d.depth;
                NSUInteger row = i == 4 ? w / 4 * 8 : w * (i < 2 ? 4 : 2), all = row * (i == 4 ? h / 4 : h) * z;
                NSMutableData *m = [NSMutableData dataWithLength:all];
                MTLRegion whole = MTLRegionMake3D(0, 0, 0, w, h, z);
                [x replaceRegion:whole mipmapLevel:t[i].level slice:t[i].slice withBytes:m.bytes bytesPerRow:row bytesPerImage:all / z];
                id<MTLIOFileHandle> from = compressed ? [dev newIOFileHandleWithURL:file(@"lz4") compressionMethod:MTLIOCompressionMethodLZ4 error:NULL] : plain;
                id<MTLIOCommandBuffer> b = [serial commandBuffer];
                [b loadTexture:x slice:t[i].slice level:t[i].level size:t[i].size sourceBytesPerRow:t[i].row sourceBytesPerImage:t[i].image destinationOrigin:t[i].origin sourceHandle:from
                    sourceHandleOffset:4096];
                [b commit], [b waitUntilCompleted];
                [x getBytes:m.mutableBytes bytesPerRow:row bytesPerImage:all / z fromRegion:whole mipmapLevel:t[i].level slice:t[i].slice];
                printf("texture, %s: %ld %s, %08x\n", t[i].name, (long)b.status, said(b.error).UTF8String, sum(m.bytes, all));
            }

        /* the app's own memory for textures */
        for (int refuses = 0; refuses < 2; refuses++) {
            MTLIOCommandQueueDescriptor *d = [[MTLIOCommandQueueDescriptor alloc] init];
            Allocator *a = [[Allocator alloc] init];
            a.refuses = refuses, d.scratchBufferAllocator = a, d.type = MTLIOCommandQueueTypeSerial;
            id<MTLIOCommandQueue> q = [dev newIOCommandQueueWithDescriptor:d error:NULL];
            MTLTextureDescriptor *td = [MTLTextureDescriptor texture2DDescriptorWithPixelFormat:MTLPixelFormatRGBA8Unorm width:64 height:32 mipmapped:NO];
            td.storageMode = MTLStorageModePrivate;
            id<MTLIOCommandBuffer> b = [q commandBuffer];
            [b loadTexture:[dev newTextureWithDescriptor:td] slice:0 level:0 size:MTLSizeMake(64, 32, 1) sourceBytesPerRow:256 sourceBytesPerImage:8192 destinationOrigin:MTLOriginMake(0, 0, 0)
                sourceHandle:plain sourceHandleOffset:0];
            [b commit], [b waitUntilCompleted];
            printf("own memory, %s: %ld %s\n", refuses ? "refused" : "given", (long)b.status, said(b.error).UTF8String);
        }

        /* events and order */
        id<MTLSharedEvent> event = [dev newSharedEvent];
        uint8_t first[64] = {0}, second[64] = {0};
        id<MTLIOCommandBuffer> waits = [serial commandBuffer], next = [serial commandBuffer];
        waits.label = @"waits";
        [waits pushDebugGroup:@"group"], [waits waitForEvent:event value:5], [waits loadBytes:first size:64 sourceHandle:plain sourceHandleOffset:0], [waits addBarrier];
        [waits signalEvent:event value:6], [waits popDebugGroup];
        [next loadBytes:second size:64 sourceHandle:plain sourceHandleOffset:64];
        [waits enqueue], [next enqueue], [next commit], [waits commit];
        usleep(50000);
        printf("before the event: %ld %ld, %d %d\n", (long)waits.status, (long)next.status, !memcmp(first, data, 64), !memcmp(second, data + 64, 64));
        event.signaledValue = 5;
        [next waitUntilCompleted];
        printf("after it: %ld %ld, %d %d, event %llu, %s\n", (long)waits.status, (long)next.status, !memcmp(first, data, 64), !memcmp(second, data + 64, 64), event.signaledValue, waits.label.UTF8String);

        /* cancelled while it waits; the next goes on */
        uint8_t third[64] = {0};
        waits = [serial commandBuffer], next = [serial commandBuffer];
        id<MTLBuffer> status = [dev newBufferWithLength:16 options:0];
        [waits waitForEvent:event value:100], [waits loadBytes:third size:64 sourceHandle:plain sourceHandleOffset:0], [waits copyStatusToBuffer:status offset:0];
        [next loadBytes:second size:64 sourceHandle:plain sourceHandleOffset:128];
        [waits signalEvent:event value:101], [waits commit], [next commit];
        usleep(20000);
        [waits tryCancel];
        usleep(100000);
        printf("cancelled, before the event: %s\n", waits.status == MTLIOStatusPending ? "pending" : "ended");
        event.signaledValue = 100;
        [waits waitUntilCompleted], [next waitUntilCompleted];
        /* (macOS says cancelled one time and error another, and may load all the same) */
        printf("cancelled: %s, %s, in the buffer %s; next %ld %d\n", waits.status == 1 || waits.status == 2 ? "yes" : "no", said(waits.error).UTF8String,
               *(long long *)status.contents == waits.status ? "the same" : "something else", (long)next.status, !memcmp(second, data + 128, 64));

        /* many at once, and work of the GPU after a load */
        id<MTLBuffer> many = [dev newBufferWithLength:Length options:0], copy = [dev newBufferWithLength:Length options:0];
        id<MTLSharedEvent> loaded = [dev newSharedEvent];
        for (int i = 0; i < 100; i++) {
            id<MTLIOCommandBuffer> b = [concurrent commandBufferWithUnretainedReferences];
            [b loadBuffer:many offset:i * 3000 size:3000 sourceHandle:plain sourceHandleOffset:i * 3000], [b commit];
        }
        [concurrent enqueueBarrier];
        id<MTLIOCommandBuffer> last = [concurrent commandBuffer];
        [last signalEvent:loaded value:1];
        id<MTLCommandBuffer> work = [[dev newCommandQueue] commandBuffer];
        [work encodeWaitForEvent:loaded value:1];
        id<MTLBlitCommandEncoder> blit = [work blitCommandEncoder];
        [blit copyFromBuffer:many sourceOffset:0 toBuffer:copy destinationOffset:0 size:Length], [blit endEncoding];
        [work commit], [last commit], [work waitUntilCompleted];
        printf("a hundred, then the GPU: %d %d\n", !memcmp(many.contents, data, Length), !memcmp(copy.contents, data, Length));
        id<MTLIOCommandBuffer> nothing = [serial commandBuffer];
        [nothing commit], [nothing waitUntilCompleted];
        printf("nothing: %ld %s\n", (long)nothing.status, said(nothing.error).UTF8String);
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
    }
    return 0;
}
