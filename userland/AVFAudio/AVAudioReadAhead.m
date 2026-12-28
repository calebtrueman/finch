/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#import "AVAudioReadAhead.h"
#include <os/lock.h>
#include <stdatomic.h>

enum {
    Chunks = 6,      /* a stretch's, together a second or more */
    Stretches = 4,   /* how many are read before their turn */
    LeastFrames = 4096,
};

/* A ring of chunks: one thread fills them and one empties them. */
@interface FinchChunks : NSObject {
@public
    AVAudioPCMBuffer *chunks[Chunks];
    AVAudioFrameCount size, base, next; /* base: the stretch's frame the first starts at; next: the one to be asked for (by who empties) */
    _Atomic uint64_t filled, emptied;
}
@end

@implementation FinchChunks
- (void)dealloc
{
    for (int i = 0; i < Chunks; i++)
        [chunks[i] release];
    [super dealloc];
}
@end

@interface FinchFileStretch () {
@public
    AVAudioFile *_file;
    AVAudioFramePosition _start;
    AVAudioPCMBuffer *_now; /* what is read while rendering, where that waits */
    FinchChunks *_Atomic _ring;
    _Atomic BOOL _again;    /* the ring is for another place: the reader is to start one at _from */
    _Atomic AVAudioFrameCount _from;
    _Atomic BOOL _finished;
}
@end

@implementation FinchFileStretch

- (instancetype)initWithFile:(AVAudioFile *)file from:(AVAudioFramePosition)start frames:(AVAudioFrameCount)count
{
    if ((self = [super init])) {
        _file = [file retain];
        _start = start;
        frames = count;
    }
    return self;
}

- (void)dealloc
{
    [atomic_load(&_ring) release];
    [_now release];
    [_file release];
    [super dealloc];
}

- (void)finish { atomic_store(&_finished, YES); }

/* (a file may be scheduled with several players) */
- (void)read:(AVAudioFrameCount)count from:(AVAudioFrameCount)at into:(AVAudioPCMBuffer *)buffer
{
    @synchronized(_file) {
        buffer.frameLength = 0;
        _file.framePosition = _start + at;
        if (![_file readIntoBuffer:buffer frameCount:count error:nil])
            buffer.frameLength = 0;
    }
}

static void
copy_frames(AVAudioPCMBuffer *from, AVAudioFrameCount at, AVAudioPCMBuffer *to, AVAudioFrameCount offset, AVAudioFrameCount count)
{
    if (at >= from.frameLength)
        return;
    count = MIN(count, from.frameLength - at);
    AVAudioChannelCount channels = MIN(to.format.channelCount, from.format.channelCount);
    float *const *source = from.floatChannelData, *const *target = to.floatChannelData;
    for (AVAudioChannelCount c = 0; source && c < channels; c++)
        memcpy(target[c] + offset, source[c] + at, count * sizeof(float));
}

- (AVAudioFrameCount)copy:(AVAudioFrameCount)count from:(AVAudioFrameCount)at into:(AVAudioPCMBuffer *)out offset:(AVAudioFrameCount)offset wait:(BOOL)wait
{
    if (wait) {
        if (_now.frameCapacity < count) {
            [_now release];
            _now = [[AVAudioPCMBuffer alloc] initWithPCMFormat:_file.processingFormat frameCapacity:MAX(count, (AVAudioFrameCount)LeastFrames)];
        }
        [self read:count from:at into:_now];
        copy_frames(_now, 0, out, offset, count);
        return count;
    }
    if (atomic_load(&_again))
        return 0;
    FinchChunks *ring = atomic_load(&_ring);
    if (!ring || ring->next != at) {
        atomic_store(&_from, at);
        atomic_store(&_again, YES);
        wants = YES;
        return 0;
    }
    AVAudioFrameCount given = 0;
    while (given < count) {
        uint64_t k = (ring->next - ring->base) / ring->size;
        if (k >= atomic_load_explicit(&ring->filled, memory_order_acquire))
            break;
        AVAudioFrameCount in = (ring->next - ring->base) % ring->size, n = MIN(count - given, ring->size - in);
        copy_frames(ring->chunks[k % Chunks], in, out, offset + given, n);
        given += n;
        ring->next += n;
        if (in + n == ring->size) {
            atomic_store_explicit(&ring->emptied, k + 1, memory_order_release);
            wants = YES;
        }
    }
    return given;
}

#pragma mark For the reader

/* How many chunks are there, or -1 when there is no use for more. */
- (int)waiting
{
    if (atomic_load(&_finished))
        return -1;
    FinchChunks *ring = atomic_load(&_ring);
    if (!ring || atomic_load(&_again))
        return 0;
    uint64_t filled = atomic_load(&ring->filled), there = filled - atomic_load_explicit(&ring->emptied, memory_order_acquire);
    return there >= Chunks || ring->base + filled * ring->size >= frames ? -1 : (int)there;
}

- (void)readChunk
{
    FinchChunks *ring = atomic_load(&_ring);
    BOOL again = atomic_load(&_again);
    if (!ring || again) {
        AVAudioFormat *format = _file.processingFormat;
        FinchChunks *new = [FinchChunks new];
        new->size = MAX((AVAudioFrameCount)(format.sampleRate / Chunks) + 1, (AVAudioFrameCount)LeastFrames);
        for (int i = 0; i < Chunks; i++)
            new->chunks[i] = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:new->size];
        new->base = new->next = again ? atomic_load(&_from) : 0;
        atomic_store(&_ring, new);
        atomic_store(&_again, NO); /* (until now the old one isn't used) */
        [ring release];
        ring = new;
    }
    uint64_t k = atomic_load(&ring->filled), at = ring->base + k * ring->size;
    if (at < frames)
        [self read:(AVAudioFrameCount)MIN(frames - at, (uint64_t)ring->size) from:(AVAudioFrameCount)at into:ring->chunks[k % Chunks]];
    atomic_store_explicit(&ring->filled, k + 1, memory_order_release);
}
@end

@implementation FinchFileReader {
    os_unfair_lock _lock; /* of the list, which who renders has no part in */
    NSMutableArray<FinchFileStretch *> *_stretches;
    dispatch_queue_t _queue;
    dispatch_source_t _more;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _lock = OS_UNFAIR_LOCK_INIT;
        _stretches = [NSMutableArray new];
        _queue = dispatch_queue_create("org.finch.AVAudioPlayerNode.files", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
        _more = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_OR, 0, 0, _queue);
        __block FinchFileReader *reader = self;
        dispatch_source_set_event_handler(_more, ^{ [reader readOne:NO]; });
        dispatch_resume(_more);
    }
    return self;
}

- (void)dealloc
{
    dispatch_source_cancel(_more);
    dispatch_sync(_queue, ^{ }); /* (nothing more is read) */
    dispatch_release(_more);
    dispatch_release(_queue);
    [_stretches release];
    [super dealloc];
}

/* Those to be read, without the ones that are over. */
- (NSArray<FinchFileStretch *> *)next
{
    NSMutableArray *next = [NSMutableArray array], *over = [NSMutableArray array];
    os_unfair_lock_lock(&_lock);
    for (FinchFileStretch *s in _stretches)
        if (atomic_load(&s->_finished))
            [over addObject:s];
        else if (next.count < Stretches)
            [next addObject:s];
    [_stretches removeObjectsInArray:over];
    os_unfair_lock_unlock(&_lock);
    return next;
}

/* One chunk, of what has the least; the source is for the others. */
- (void)readOne:(BOOL)first
{
    @autoreleasepool {
        FinchFileStretch *least = nil;
        int has = Chunks;
        for (FinchFileStretch *s in [self next]) {
            int n = s.waiting;
            if (n >= 0 && n < has)
                has = n, least = s;
        }
        if (!least)
            return;
        if (!first || !has)
            [least readChunk];
        [self wake];
    }
}

- (FinchFileStretch *)stretchOf:(AVAudioFile *)file from:(AVAudioFramePosition)start frames:(AVAudioFrameCount)frames
{
    FinchFileStretch *s = [[[FinchFileStretch alloc] initWithFile:file from:start frames:frames] autorelease];
    [self next];
    os_unfair_lock_lock(&_lock);
    [_stretches addObject:s];
    os_unfair_lock_unlock(&_lock);
    return s;
}

- (void)prepare
{
    dispatch_sync(_queue, ^{
      for (int i = 0; i < Stretches; i++)
          [self readOne:YES];
    });
}

- (void)wake { dispatch_source_merge_data(_more, 1); }
@end
