/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * File queues (MTLIOCommandQueue): files into memory, buffers and textures while the program goes on. The files are plain or compressed in chunks
 * (MTLIOCompressor.m says how they are laid out). The processor reads, unpacks and copies; no buffer that waits for an event holds a thread.
 */
#import "MTLSoft.h"
#include <compression.h>
#include <fcntl.h>
#include <sys/stat.h>
#include <unistd.h>

static NSError *
internal(NSString *what) { return [NSError errorWithDomain:MTLIOErrorDomain code:MTLIOErrorInternal userInfo:@{NSLocalizedDescriptionKey : what}]; }

/* All that a file has of these bytes; -1 for an error. */
static ssize_t
read_at(int file, void *to, size_t size, uint64_t offset)
{
    size_t done = 0;
    while (done < size && offset + done <= INT64_MAX) {
        ssize_t n = pread(file, (char *)to + done, MIN(size - done, (size_t)1 << 30), (off_t)(offset + done));
        if (n < 0 && errno == EINTR)
            continue;
        if (n < 0)
            return -1;
        if (!n)
            break;
        done += (size_t)n;
    }
    return (ssize_t)done;
}

struct Chunk { uint64_t compressed, offset, size; };

@interface FinchMTLFile : NSObject <MTLIOFileHandle>
@end
@implementation FinchMTLFile {
    int _file;
    uint64_t _length, _chunkSize, _count;        /* (no chunks: a plain file) */
    struct Chunk *_chunks;
    compression_algorithm _algorithm;
}
@synthesize label = _label;
- (void)dealloc
{
    if (_file >= 0)
        close(_file);
    free(_chunks);
}
- (instancetype)initWithURL:(NSURL *)url compressed:(BOOL)compressed method:(MTLIOCompressionMethod)method error:(NSError **)error
{
    if (!(self = [super init]))
        return nil;
    _file = -1;
    NSError *__autoreleasing none;
    if (!error)
        error = &none;
    if (!url.fileURL) {
        *error = [NSError errorWithDomain:MTLIOErrorDomain code:MTLIOErrorURLInvalid userInfo:@{NSLocalizedDescriptionKey : @"URL is not a file"}];
        return nil;
    }
    _file = open(url.fileSystemRepresentation, O_RDONLY | O_CLOEXEC | O_NONBLOCK);
    if (_file < 0) {
        NSError *posix = [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil];
        NSInteger code = errno == ENOENT ? NSFileReadNoSuchFileError : errno == EACCES || errno == EPERM ? NSFileReadNoPermissionError : NSFileReadUnknownError;
        *error = [NSError errorWithDomain:NSCocoaErrorDomain code:code userInfo:@{NSURLErrorKey : url, NSFilePathErrorKey : url.path ?: @"", NSUnderlyingErrorKey : posix}];
        return nil;
    }
    struct stat s;
    if (fstat(_file, &s) || !S_ISREG(s.st_mode)) {
        *error = internal(@"Not a regular file");
        return nil;
    }
    _length = (uint64_t)s.st_size;
    if (compressed && ![self readTable:method]) {
        *error = internal(@"Failed to create compression context because file was not compressed with MTLIOCompressionContext");
        return nil;
    }
    return self;
}
- (BOOL)readTable:(MTLIOCompressionMethod)method
{
    static const compression_algorithm algorithms[] = {COMPRESSION_ZLIB, COMPRESSION_LZFSE, COMPRESSION_LZ4_RAW, COMPRESSION_LZMA, COMPRESSION_LZBITMAP};
    uint64_t header[3];
    if ((NSUInteger)method >= sizeof algorithms / sizeof *algorithms || read_at(_file, header, sizeof header, 0) != sizeof header || header[0] != 0xbadc0fee)
        return NO;
    _algorithm = algorithms[method], _chunkSize = header[1], _count = header[2];
    /* (what the file says is checked: a table that fits into it, chunks inside of it) */
    if (!_chunkSize || _chunkSize > 1ull << 32 || !_count || _count > (_length - sizeof header) / sizeof *_chunks || _count > UINT64_MAX / _chunkSize)
        return NO;
    size_t table = _count * sizeof *_chunks;
    if (!(_chunks = malloc(table)) || read_at(_file, _chunks, table, sizeof header) != (ssize_t)table)
        return NO;
    for (uint64_t i = 0; i < _count; i++)
        if (_chunks[i].offset > _length || _chunks[i].size > _length - _chunks[i].offset)
            return NO;
    return YES;
}
/* A part of a chunk; what it hasn't isn't touched. */
- (BOOL)chunk:(uint64_t)n from:(uint64_t)from size:(size_t)size to:(uint8_t *)to
{
    const struct Chunk c = _chunks[n];
    if (!c.compressed)
        return from >= c.size || read_at(_file, to, MIN(size, c.size - from), c.offset + from) >= 0;
    if (_algorithm == COMPRESSION_LZBITMAP)
        return NO;                               /* (Finch hasn't the format; not left to whatever libcompression is there) */
    const BOOL whole = !from && size == _chunkSize;
    uint8_t *packed = malloc(c.size ?: 1), *plain = whole ? to : malloc(_chunkSize);
    BOOL ok = packed && plain && read_at(_file, packed, c.size, c.offset) == (ssize_t)c.size;
    size_t length = ok ? compression_decode_buffer(plain, _chunkSize, packed, c.size, NULL, _algorithm) : 0;
    ok = ok && (length == _chunkSize || (length && n == _count - 1));
    if (ok && !whole && from < length)
        memcpy(to, plain + from, MIN(size, length - from));
    free(packed);
    if (!whole)
        free(plain);
    return ok;
}
/* What lies after the file's end leaves the memory as it is: that is no error. */
- (BOOL)read:(uint8_t *)to size:(size_t)size offset:(uint64_t)offset
{
    if (!_chunks)
        return read_at(_file, to, size, offset) >= 0;
    if (!size || offset / _chunkSize >= _count)
        return YES;
    const uint64_t first = offset / _chunkSize, end = _count * _chunkSize, stop = size > end - offset ? end : offset + size, last = (stop - 1) / _chunkSize;
    __block _Atomic BOOL ok = YES;
    dispatch_apply(last - first + 1, DISPATCH_APPLY_AUTO, ^(size_t i) {
        const uint64_t start = (first + i) * self->_chunkSize, from = MAX(start, offset), to_ = MIN(start + self->_chunkSize, stop);
        if (![self chunk:first + i from:from - start size:to_ - from to:to + (from - offset)])
            ok = NO;
    });
    return ok;
}
@end

@class FinchMTLFileCommands;
@interface FinchMTLFileQueue : NSObject <MTLIOCommandQueue> {
@public
    id<MTLIOScratchBufferAllocator> _allocator;
}
- (void)add:(FinchMTLFileCommands *)buffer commit:(BOOL)commit;
- (void)finished:(FinchMTLFileCommands *)buffer;
@end

/* A command: YES when the next can go on at once. NO: it calls -run itself later, or the buffer has ended. */
typedef BOOL (^Command)(FinchMTLFileCommands *);

@interface FinchMTLFileCommands : NSObject <MTLIOCommandBuffer> {
@public
    BOOL _committed, _started;                   /* (the queue's lock) */
}
- (void)run;
@end
@implementation FinchMTLFileCommands {
    FinchMTLFileQueue *_queue;
    NSMutableArray<Command> *_commands;
    NSMutableArray<MTLIOCommandBufferHandler> *_handlers;
    NSCondition *_changed;
    MTLIOStatus _status;
    NSError *_error;
    BOOL _cancels, _waits;
}
@synthesize label = _label;
- (instancetype)initWithQueue:(FinchMTLFileQueue *)queue
{
    if ((self = [super init]))
        _queue = queue, _commands = [NSMutableArray array], _handlers = [NSMutableArray array], _changed = [[NSCondition alloc] init];
    return self;
}
- (MTLIOStatus)status
{
    [_changed lock];
    MTLIOStatus s = _status;
    [_changed unlock];
    return s;
}
- (NSError *)error
{
    [_changed lock];
    NSError *e = _error;
    [_changed unlock];
    return e;
}
- (void)addCompletedHandler:(MTLIOCommandBufferHandler)block { [_handlers addObject:[block copy]]; }
- (void)loadBytes:(void *)pointer size:(NSUInteger)size sourceHandle:(id<MTLIOFileHandle>)from sourceHandleOffset:(NSUInteger)offset
{
    [_commands addObject:^BOOL(FinchMTLFileCommands *b) { return [b loaded:[(FinchMTLFile *)from read:pointer size:size offset:offset]]; }];
}
- (void)loadBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)at size:(NSUInteger)size sourceHandle:(id<MTLIOFileHandle>)from sourceHandleOffset:(NSUInteger)offset
{
    [_commands addObject:^BOOL(FinchMTLFileCommands *b) {
        FinchMTLBuffer *to = (FinchMTLBuffer *)buffer;
        if (at > to.length || size > to.length - at)
            return [b loaded:NO];
        return [b loaded:[(FinchMTLFile *)from read:to->_base + at size:size offset:offset]];
    }];
}
- (void)loadTexture:(id<MTLTexture>)texture slice:(NSUInteger)slice level:(NSUInteger)level size:(MTLSize)size sourceBytesPerRow:(NSUInteger)row
    sourceBytesPerImage:(NSUInteger)image destinationOrigin:(MTLOrigin)origin sourceHandle:(id<MTLIOFileHandle>)from sourceHandleOffset:(NSUInteger)offset
{
    [_commands addObject:^BOOL(FinchMTLFileCommands *b) {
        FinchMTLTexture *to = (FinchMTLTexture *)texture;
        const SoftFormat *f = to->_t.format;
        if (!size.width || !size.height || !size.depth)
            return YES;
        MTLOrigin o = origin;
        NSUInteger width = size.width, height = size.height;
        FinchMTLBlocks(f, &o, &width, &height);
        size_t rows, images, all;
        if (__builtin_mul_overflow(height - 1, row, &rows) || __builtin_mul_overflow(size.depth - 1, image, &images) || __builtin_add_overflow(rows, images, &all) ||
            __builtin_add_overflow(all, width * f->bytes, &all) || (height > 1 && row < width * f->bytes))
            return [b loaded:NO];
        /* the app's own memory on the way there, when it wants that; when it has none the buffer is cancelled */
        id<MTLIOScratchBufferAllocator> allocator = b->_queue->_allocator;
        id<MTLIOScratchBuffer> scratch = [allocator newScratchBufferWithMinimumSize:all];
        if (allocator && scratch.buffer.length < all) {
            [b end:MTLIOStatusCancelled error:nil];
            return NO;
        }
        uint8_t *bytes = allocator ? scratch.buffer.contents ?: ((FinchMTLBuffer *)scratch.buffer)->_base : malloc(all);
        if (!bytes)
            return [b loaded:NO];
        memset(bytes, 0, all);
        BOOL ok = [(FinchMTLFile *)from read:bytes size:all offset:offset];
        if (ok)
            [to replaceRegion:(MTLRegion){origin, size} mipmapLevel:level slice:slice withBytes:bytes bytesPerRow:row bytesPerImage:image];
        if (!allocator)
            free(bytes);
        return [b loaded:ok];
    }];
}
- (BOOL)loaded:(BOOL)ok
{
    if (!ok)
        [self end:MTLIOStatusError error:internal(@"The file couldn't be loaded.")];
    return ok;
}
- (void)copyStatusToBuffer:(id<MTLBuffer>)buffer offset:(NSUInteger)offset
{
    if (offset <= buffer.length && buffer.length - offset >= sizeof(int64_t))
        [_handlers insertObject:^(id<MTLIOCommandBuffer> b) {
            int64_t status = b.status;
            memcpy(((FinchMTLBuffer *)buffer)->_base + offset, &status, sizeof status);
        } atIndex:0];
}
- (void)waitForEvent:(id<MTLSharedEvent>)event value:(uint64_t)value
{
    [_commands addObject:^BOOL(FinchMTLFileCommands *b) {
        if (event.signaledValue >= value)
            return YES;
        [b->_changed lock];
        b->_waits = YES;
        [b->_changed unlock];
        static MTLSharedEventListener *listener;
        static dispatch_once_t once;
        dispatch_once(&once, ^{ listener = [[MTLSharedEventListener alloc] initWithDispatchQueue:dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0)]; });
        [event notifyListener:listener atValue:value block:^(id<MTLSharedEvent> e, uint64_t v) { [b wake]; }];
        return NO;
    }];
}
- (void)signalEvent:(id<MTLSharedEvent>)event value:(uint64_t)value
{
    [_commands addObject:^BOOL(FinchMTLFileCommands *b) {
        event.signaledValue = value;
        return YES;
    }];
}
/* (Commands run one after another, so there's nothing to hold back.) */
- (void)addBarrier {}
- (void)pushDebugGroup:(NSString *)string {}
- (void)popDebugGroup {}
- (void)enqueue { [_queue add:self commit:NO]; }
- (void)commit { [_queue add:self commit:YES]; }
- (void)waitUntilCompleted
{
    [_changed lock];
    while (_status == MTLIOStatusPending)
        [_changed wait];
    [_changed unlock];
}
- (void)tryCancel
{
    [_changed lock];
    _cancels = YES;
    [_changed unlock];
    [self wake];
}
/* Goes on after a wait: once, be it for the event or because it's cancelled. */
- (void)wake
{
    [_changed lock];
    BOOL waited = _waits;
    _waits = NO;
    [_changed unlock];
    if (waited)
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [self run]; });
}
- (void)run
{
    for (;;) @autoreleasepool {
        [_changed lock];
        BOOL cancels = _cancels;
        [_changed unlock];
        if (cancels || !_commands.count)
            return [self end:cancels ? MTLIOStatusCancelled : MTLIOStatusComplete error:nil];
        Command next = _commands.firstObject;
        [_commands removeObjectAtIndex:0];
        if (!next(self)) {
            /* (cancelled just before it began to wait) */
            [_changed lock];
            BOOL again = _waits && _cancels;
            [_changed unlock];
            if (again)
                [self wake];
            return;
        }
    }
}
- (void)end:(MTLIOStatus)status error:(NSError *)error
{
    [_changed lock];
    _error = error, _status = status;
    [_changed unlock];
    [_commands removeAllObjects];
    /* the status in buffers is there when whoever waits goes on */
    NSArray<MTLIOCommandBufferHandler> *handlers = _handlers;
    _handlers = nil;
    for (MTLIOCommandBufferHandler h in handlers)
        h(self);
    [_changed lock];
    [_changed broadcast];
    [_changed unlock];
    [_queue finished:self];
}
@end

@implementation FinchMTLFileQueue {
    BOOL _serial;
    NSUInteger _limit, _running;
    NSMutableArray *_order;                      /* buffers in their order, and NSNull for a barrier */
}
@synthesize label = _label;
- (instancetype)initWithDescriptor:(MTLIOCommandQueueDescriptor *)d
{
    if ((self = [super init]))
        _serial = d.type == MTLIOCommandQueueTypeSerial, _limit = d.maxCommandBufferCount ?: 64, _allocator = d.scratchBufferAllocator, _order = [NSMutableArray array];
    return self;
}
- (id<MTLIOCommandBuffer>)commandBuffer { return [[FinchMTLFileCommands alloc] initWithQueue:self]; }
- (id<MTLIOCommandBuffer>)commandBufferWithUnretainedReferences { return self.commandBuffer; }
- (void)enqueueBarrier
{
    @synchronized(self) {
        if (_order.count)
            [_order addObject:NSNull.null];
    }
}
- (void)add:(FinchMTLFileCommands *)buffer commit:(BOOL)commit
{
    @synchronized(self) {
        if (buffer->_committed)
            return;
        if ([_order indexOfObjectIdenticalTo:buffer] == NSNotFound)
            [_order addObject:buffer];
        buffer->_committed = commit;
        [self start];
    }
}
- (void)finished:(FinchMTLFileCommands *)buffer
{
    @synchronized(self) {
        _running--;
        [_order removeObjectIdenticalTo:buffer];
        [self start];
    }
}
- (void)start
{
    while (_order.firstObject == NSNull.null)
        [_order removeObjectAtIndex:0];
    for (FinchMTLFileCommands *b in _order) {
        if ((id)b == NSNull.null || _running >= _limit)
            return;
        if (b->_committed && !b->_started) {
            b->_started = YES, _running++;
            dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ [b run]; });
        }
        if (_serial)
            return;
    }
}
@end

id<MTLIOFileHandle>
FinchMTLFileNew(NSURL *url, BOOL compressed, MTLIOCompressionMethod method, NSError **error)
{
    return [[FinchMTLFile alloc] initWithURL:url compressed:compressed method:method error:error];
}
id<MTLIOCommandQueue> FinchMTLFileQueueNew(MTLIOCommandQueueDescriptor *d) { return [[FinchMTLFileQueue alloc] initWithDescriptor:d]; }
