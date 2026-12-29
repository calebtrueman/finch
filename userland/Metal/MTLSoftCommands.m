/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The software Metal device's commands: queues, command buffers, events, fences and the
 * blit encoder. Encoding makes a list of work; a queue runs its buffers' work one buffer
 * at a time, in the order they were enqueued, on a thread of its own.
 */
#import "MTLSoft.h"
#import <mach/mach_time.h>

/* --- fences and events --- */

@interface FinchMTLFence : NSObject <MTLFence>
@end
/* (A queue runs its encoders in order, one at a time: a fence never has to wait.) */
@implementation FinchMTLFence
@synthesize label = _label;
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
@end

@implementation FinchMTLEvent {
    NSCondition *_changed;
    uint64_t _value;
    NSMutableArray<NSArray *> *_waiting;   /* value, listener, block */
}
@synthesize label = _label;
- (instancetype)init
{
    if ((self = [super init])) {
        _changed = [[NSCondition alloc] init];
        _waiting = [NSMutableArray array];
    }
    return self;
}
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (uint64_t)signaledValue
{
    [_changed lock];
    uint64_t v = _value;
    [_changed unlock];
    return v;
}
- (void)notify:(NSArray *)waiting value:(uint64_t)value
{
    MTLSharedEventNotificationBlock block = waiting[2];
    dispatch_async([(MTLSharedEventListener *)waiting[1] dispatchQueue] ?: dispatch_get_global_queue(0, 0), ^{ block(self, value); });
}
- (void)setSignaledValue:(uint64_t)value
{
    NSMutableArray *reached = [NSMutableArray array];
    [_changed lock];
    _value = value;
    for (NSArray *w in _waiting)
        if ([w[0] unsignedLongLongValue] <= value)
            [reached addObject:w];
    [_waiting removeObjectsInArray:reached];
    [_changed broadcast];
    [_changed unlock];
    for (NSArray *w in reached)
        [self notify:w value:value];
}
- (void)waitFor:(uint64_t)value
{
    [_changed lock];
    while (_value < value)
        [_changed wait];
    [_changed unlock];
}
- (BOOL)waitUntilSignaledValue:(uint64_t)value timeoutMS:(uint64_t)ms
{
    NSDate *until = ms > 1000ull * 86400 * 365 ? NSDate.distantFuture : [NSDate dateWithTimeIntervalSinceNow:ms / 1000.0];
    [_changed lock];
    while (_value < value && [_changed waitUntilDate:until])
        ;
    BOOL reached = _value >= value;
    [_changed unlock];
    return reached;
}
- (void)notifyListener:(MTLSharedEventListener *)listener atValue:(uint64_t)value block:(MTLSharedEventNotificationBlock)block
{
    NSArray *w = @[ @(value), listener, [block copy] ];
    [_changed lock];
    uint64_t now = _value;
    if (now < value)
        [_waiting addObject:w];
    [_changed unlock];
    if (now >= value)
        [self notify:w value:now];
}
/* A handle leads back to its event, in this process. */
static NSMapTable *
events(void)
{
    static NSMapTable *t;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ t = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality
                                                      valueOptions:NSPointerFunctionsStrongMemory]; });
    return t;
}
- (MTLSharedEventHandle *)newSharedEventHandle
{
    MTLSharedEventHandle *h = [[MTLSharedEventHandle alloc] init];
    @synchronized(events()) {
        [events() setObject:self forKey:h];
    }
    return h;
}
+ (FinchMTLEvent *)eventForHandle:(MTLSharedEventHandle *)handle
{
    @synchronized(events()) {
        return handle ? [events() objectForKey:handle] : nil;
    }
}
@end

/* --- queues --- */

/* (libdispatch's, not in its headers) */
extern dispatch_queue_attr_t dispatch_queue_attr_make_with_overcommit(dispatch_queue_attr_t attr, bool overcommit);

@interface FinchMTLCommandQueue ()
- (void)add:(FinchMTLCommandBuffer *)buffer;
- (void)runReady;
@property (readonly) dispatch_semaphore_t slots;
@end

@interface FinchMTLCommandBuffer ()
- (instancetype)initWithQueue:(FinchMTLCommandQueue *)queue retained:(BOOL)retained options:(MTLCommandBufferErrorOption)options;
- (void)run;
@end

@implementation FinchMTLCommandQueue {
    dispatch_queue_t _thread;
    @public
    dispatch_queue_t _threads;
    uint64_t _limit;                                   /* of a buffer's time, in ns; 0: none */
    @private
    NSMutableArray<FinchMTLCommandBuffer *> *_order;   /* enqueued, and not yet given to the thread */
}
@synthesize label = _label;
- (instancetype)initWithLimit:(NSUInteger)limit
{
    if (!(self = [super init]) || !limit)
        return nil;
    /* Below the window server and what an app's main thread does, or windows would stand still while a picture is worked out. The work is shared
       out on threads of the queue's own, as many as it wants whatever others do: so one that's slow or never ends holds up only itself. */
    _thread = dispatch_queue_create("com.apple.Metal.CommandQueue", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL_WITH_AUTORELEASE_POOL, QOS_CLASS_DEFAULT, 0));
    _threads = dispatch_queue_create("com.apple.Metal.CommandQueue.work",
                                     dispatch_queue_attr_make_with_overcommit(dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_CONCURRENT, QOS_CLASS_DEFAULT, 0), true));
    _order = [NSMutableArray array];
    /* (made empty and filled: a semaphore may not go away with less than it started with) */
    _slots = dispatch_semaphore_create(0);
    for (NSUInteger i = 0; i < limit; i++)
        dispatch_semaphore_signal(_slots);
    return self;
}
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
/* (Waits while as many buffers as the queue may have are in use.) */
- (id<MTLCommandBuffer>)commandBuffer
{
    return [[FinchMTLCommandBuffer alloc] initWithQueue:self retained:YES options:MTLCommandBufferErrorOptionNone];
}
- (id<MTLCommandBuffer>)commandBufferWithUnretainedReferences
{
    return [[FinchMTLCommandBuffer alloc] initWithQueue:self retained:NO options:MTLCommandBufferErrorOptionNone];
}
- (id<MTLCommandBuffer>)commandBufferWithDescriptor:(MTLCommandBufferDescriptor *)d
{
    return [[FinchMTLCommandBuffer alloc] initWithQueue:self retained:d.retainedReferences options:d.errorOptions];
}
- (void)insertDebugCaptureBoundary {}
/* (All memory is resident.) */
- (void)addResidencySet:(id<MTLResidencySet>)set {}
- (void)addResidencySets:(const id<MTLResidencySet>[])sets count:(NSUInteger)count {}
- (void)removeResidencySet:(id<MTLResidencySet>)set {}
- (void)removeResidencySets:(const id<MTLResidencySet>[])sets count:(NSUInteger)count {}
- (void)add:(FinchMTLCommandBuffer *)buffer
{
    @synchronized(_order) {
        [_order addObject:buffer];
    }
}
- (void)runReady
{
    @synchronized(_order) {
        while (_order.count && _order[0].status == MTLCommandBufferStatusCommitted) {
            FinchMTLCommandBuffer *b = _order[0];
            [_order removeObjectAtIndex:0];
            dispatch_async(_thread, ^{ [b run]; });
        }
    }
}
@end

/* (private) How long one of a queue's buffers may run before it ends in MTLCommandBufferErrorTimeout; 0: as long as it takes, as from the
   start. Honest work takes this device many times what it takes a GPU, so only who knows what they run should set it: a browser for its pages. */
extern void FinchMTLCommandQueueSetTimeLimit(id<MTLCommandQueue> queue, NSTimeInterval seconds);
void
FinchMTLCommandQueueSetTimeLimit(id<MTLCommandQueue> queue, NSTimeInterval seconds)
{
    if ([(id)queue isKindOfClass:FinchMTLCommandQueue.class])
        ((FinchMTLCommandQueue *)queue)->_limit = seconds > 0 ? (uint64_t)(MIN(seconds, 1e9) * 1e9) : 0;
}

/* --- command buffers --- */

@implementation FinchMTLCommandBuffer {
    FinchMTLCommandQueue *_queue;
    NSMutableArray<dispatch_group_t> *_waiters;  /* who waits for all that's committed */
    NSCondition *_changed;
    MTLCommandBufferStatus _status;
    NSMutableArray<void (^)(void)> *_work;
    NSMutableArray<MTLCommandBufferHandler> *_scheduled, *_completed;
    NSMutableSet *_kept;
    FinchMTLMemory *_bytes;
    NSUInteger _bytesUsed;
    NSError *_error;
    CFTimeInterval _start, _end;
    BOOL _retained, _finished, _scheduledDone, _allDone;
    MTLCommandBufferErrorOption _options;
    SoftRun _run;
    __weak FinchMTLEncoder *_encoder;
}
@synthesize label = _label;

static CFTimeInterval
now(void)
{
    static mach_timebase_info_data_t base;
    if (!base.denom)
        mach_timebase_info(&base);
    return (double)mach_absolute_time() * base.numer / base.denom / 1e9;
}

- (instancetype)initWithQueue:(FinchMTLCommandQueue *)queue retained:(BOOL)retained options:(MTLCommandBufferErrorOption)options
{
    dispatch_semaphore_wait(queue.slots, DISPATCH_TIME_FOREVER);
    if (!(self = [super init]))
        return nil;
    _queue = queue, _retained = retained, _options = options;
    _changed = [[NSCondition alloc] init];
    _work = [NSMutableArray array];
    _scheduled = [NSMutableArray array], _completed = [NSMutableArray array], _kept = [NSMutableSet set];
    return self;
}
- (void)dealloc
{
    if (!_finished)
        dispatch_semaphore_signal(_queue.slots);
}
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (id<MTLCommandQueue>)commandQueue { return _queue; }
- (BOOL)retainedReferences { return _retained; }
- (MTLCommandBufferErrorOption)errorOptions { return _options; }
- (CFTimeInterval)kernelStartTime { return self.GPUStartTime; }
- (CFTimeInterval)kernelEndTime { return self.GPUEndTime; }
- (id<MTLLogContainer>)logs { return (id<MTLLogContainer>)@[]; }
- (CFTimeInterval)GPUStartTime
{
    [_changed lock];
    CFTimeInterval t = _finished ? _start : 0;
    [_changed unlock];
    return t;
}
- (CFTimeInterval)GPUEndTime
{
    [_changed lock];
    CFTimeInterval t = _finished ? _end : 0;
    [_changed unlock];
    return t;
}
- (MTLCommandBufferStatus)status
{
    [_changed lock];
    MTLCommandBufferStatus s = _status;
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
- (void)failWith:(NSError *)error
{
    [_changed lock];
    _error = _error ?: error;
    [_changed unlock];
}
/* What takes too long is ended, and the buffer fails as on macOS. */
- (void)failTimedOut
{
    if (_run.deep) {
        [self failWith:[NSError errorWithDomain:MTLCommandBufferErrorDomain
                                           code:MTLCommandBufferErrorStackOverflow
                                       userInfo:@{NSLocalizedDescriptionKey : @"Caused GPU Stack Overflow Error: functions called others through pointers from deeper than the pipeline's maxCallStackDepth"}]];
        return;
    }
    [self failWith:[NSError errorWithDomain:MTLCommandBufferErrorDomain
                                       code:MTLCommandBufferErrorTimeout
                                   userInfo:@{NSLocalizedDescriptionKey : @"Caused GPU Timeout Error (00000002:kIOGPUCommandBufferCallbackErrorTimeout)"}]];
}
- (void)setStatus:(MTLCommandBufferStatus)status
{
    [_changed lock];
    _status = status;
    [_changed broadcast];
    [_changed unlock];
}

- (void)enqueue
{
    if (self.status != MTLCommandBufferStatusNotEnqueued)
        return;
    [self setStatus:MTLCommandBufferStatusEnqueued];
    [_queue add:self];
}
/* What's committed and hasn't run yet. */
static NSMutableArray<FinchMTLCommandBuffer *> *
unfinished(void)
{
    static NSMutableArray *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ all = [NSMutableArray array]; });
    return all;
}
/* Whether it may draw in a texture, as far as it says. */
- (BOOL)uses:(FinchMTLTexture *)texture
{
    if (!_retained)
        return YES;
    @synchronized(_kept) {
        for (id each in _kept)
            if (each == texture || ([each isKindOfClass:FinchMTLTexture.class] && texture.iosurface && ((FinchMTLTexture *)each).iosurface == texture.iosurface))
                return YES;
    }
    return NO;
}
+ (void)afterCommittedWorkOn:(FinchMTLTexture *)texture do:(dispatch_block_t)block
{
    dispatch_group_t group = nil;
    @synchronized(unfinished()) {
        for (FinchMTLCommandBuffer *b in unfinished()) {
            if (![b uses:texture])
                continue;
            group = group ?: dispatch_group_create();
            dispatch_group_enter(group);
            b->_waiters = b->_waiters ?: [NSMutableArray array];
            [b->_waiters addObject:group];
        }
    }
    if (group)
        dispatch_group_notify(group, dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0), block);
    else
        block();
}

- (void)commit
{
    if (self.status >= MTLCommandBufferStatusCommitted)
        return;
    [_encoder endEncoding];
    @synchronized(unfinished()) {
        [unfinished() addObject:self];
    }
    [self enqueue];
    [self setStatus:MTLCommandBufferStatusCommitted];
    [_queue runReady];
}

- (void)run
{
    [self setStatus:MTLCommandBufferStatusScheduled];
    for (MTLCommandBufferHandler handler in _scheduled)
        handler(self);
    [_changed lock];
    _scheduledDone = YES;
    [_changed broadcast];
    [_changed unlock];
    /* (work that runs uses the surfaces it draws in and reads) */
    NSMutableArray *surfaces = [NSMutableArray array];
    @synchronized(_kept) {
        for (id each in _kept)
            if ([each isKindOfClass:FinchMTLTexture.class] && ((FinchMTLTexture *)each).iosurface)
                [surfaces addObject:(__bridge id)((FinchMTLTexture *)each).iosurface];
    }
    for (id each in surfaces)
        IOSurfaceIncrementUseCount((__bridge IOSurfaceRef)each);
    _start = now();
    uint64_t limit = _queue->_limit;
    _run = (SoftRun){.threads = (__bridge void *)_queue->_threads, .until = limit ? clock_gettime_nsec_np(CLOCK_UPTIME_RAW) + limit : 0};
    soft_run_in(&_run);
    for (void (^work)(void) in _work) {
        /* (after an error, the rest of the buffer isn't run) */
        if (soft_run_over(&_run))
            [self failTimedOut];
        if (self.error)
            break;
        @autoreleasepool {
            work();
        }
    }
    soft_run_in(NULL);
    [_work removeAllObjects];
    [_kept removeAllObjects];
    for (id each in surfaces)
        IOSurfaceDecrementUseCount((__bridge IOSurfaceRef)each);
    _bytes = nil;
    [_changed lock];
    _end = now();
    _finished = YES;
    _status = _error ? MTLCommandBufferStatusError : MTLCommandBufferStatusCompleted;
    [_changed unlock];
    @synchronized(unfinished()) {
        [unfinished() removeObjectIdenticalTo:self];
        for (dispatch_group_t group in _waiters)
            dispatch_group_leave(group);
        _waiters = nil;
    }
    for (MTLCommandBufferHandler handler in _completed)
        handler(self);
    [_scheduled removeAllObjects];
    [_completed removeAllObjects];
    dispatch_semaphore_signal(_queue.slots);
    /* (a thread waiting for the buffer goes on after its handlers have run) */
    [_changed lock];
    _allDone = YES;
    [_changed broadcast];
    [_changed unlock];
}

- (void)addScheduledHandler:(MTLCommandBufferHandler)block { [_scheduled addObject:[block copy]]; }
- (void)addCompletedHandler:(MTLCommandBufferHandler)block { [_completed addObject:[block copy]]; }
- (void)waitUntilScheduled
{
    [_changed lock];
    while (!_scheduledDone)
        [_changed wait];
    [_changed unlock];
}
- (void)waitUntilCompleted
{
    [_changed lock];
    while (!_allDone)
        [_changed wait];
    [_changed unlock];
}

- (void)presentDrawable:(id<MTLDrawable>)drawable { [self addCompletedHandler:^(id<MTLCommandBuffer> b) { [drawable present]; }]; }
- (void)presentDrawable:(id<MTLDrawable>)drawable atTime:(CFTimeInterval)time
{
    [self addCompletedHandler:^(id<MTLCommandBuffer> b) { [drawable presentAtTime:time]; }];
}
- (void)presentDrawable:(id<MTLDrawable>)drawable afterMinimumDuration:(CFTimeInterval)duration
{
    [self addCompletedHandler:^(id<MTLCommandBuffer> b) { [drawable presentAfterMinimumDuration:duration]; }];
}

/* --- encoding --- */

- (void)encode:(void (^)(void))work { [_work addObject:[work copy]]; }
/* (Encoders of a parallel pass are filled by several threads at once.) */
- (void *)copyBytes:(const void *)bytes length:(NSUInteger)length
{
    @synchronized(_kept) {
        NSUInteger at = (_bytesUsed + 255) & ~255ul;
        if (!_bytes || at + length > _bytes->_length) {
            _bytes = [[FinchMTLMemory alloc] initWithLength:MAX(length, 65536u)];
            if (!_bytes)
                return NULL;
            [_kept addObject:_bytes];
            at = 0;
        }
        _bytesUsed = at + length;
        return memcpy(_bytes->_bytes + at, bytes, length);
    }
}
- (void)keep:(id)object
{
    if (object && _retained)
        @synchronized(_kept) {
            [_kept addObject:object];
        }
}
- (id)begin:(FinchMTLEncoder *)encoder
{
    _encoder = encoder;
    return encoder;
}
- (id<MTLBlitCommandEncoder>)blitCommandEncoder { return [self begin:[[FinchMTLBlitEncoder alloc] initWithBuffer:self]]; }
- (id<MTLBlitCommandEncoder>)blitCommandEncoderWithDescriptor:(MTLBlitPassDescriptor *)d { return [self blitCommandEncoder]; }
- (void)encodeWaitForEvent:(id<MTLEvent>)event value:(uint64_t)value
{
    __unsafe_unretained FinchMTLCommandBuffer *me = self;    /* (which runs this) */
    [self encode:^{
      /* (it's not the buffer's own time) */
      uint64_t from = clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
      [(FinchMTLEvent *)event waitFor:value];
      if (me->_run.until)
          me->_run.until += clock_gettime_nsec_np(CLOCK_UPTIME_RAW) - from;
    }];
}
- (void)encodeSignalEvent:(id<MTLEvent>)event value:(uint64_t)value
{
    [self encode:^{ [(FinchMTLEvent *)event setSignaledValue:value]; }];
}
- (id<MTLResourceStateCommandEncoder>)resourceStateCommandEncoder { return nil; }
- (id<MTLResourceStateCommandEncoder>)resourceStateCommandEncoderWithDescriptor:(MTLResourceStatePassDescriptor *)d { return nil; }
- (id<MTLAccelerationStructureCommandEncoder>)accelerationStructureCommandEncoder { return nil; }
- (void)pushDebugGroup:(NSString *)string {}
- (void)popDebugGroup {}
- (void)useResidencySet:(id<MTLResidencySet>)set {}
- (void)useResidencySets:(const id<MTLResidencySet>[])sets count:(NSUInteger)count {}
@end

/* CAMetalLayer shows a drawable when what draws in it has run. */
@implementation FinchMTLDevice (Presenting)
- (void)_finchAfterCommittedWorkOn:(id<MTLTexture>)texture do:(dispatch_block_t)block { [FinchMTLCommandBuffer afterCommittedWorkOn:(FinchMTLTexture *)texture do:block]; }
@end

/* --- encoders --- */

@implementation FinchMTLEncoder
@synthesize label = _label;
- (instancetype)initWithBuffer:(FinchMTLCommandBuffer *)buffer
{
    if ((self = [super init]))
        _buffer = buffer;
    return self;
}
- (id<MTLDevice>)device { return FinchMTLDevice.shared; }
- (void)endEncoding { _ended = YES; }
- (void)barrierAfterQueueStages:(MTLStages)after beforeStages:(MTLStages)before {}
- (void)insertDebugSignpost:(NSString *)string {}
- (void)pushDebugGroup:(NSString *)string {}
- (void)popDebugGroup {}
/* (Encoders run in order, and all memory is there: nothing to wait for or bring in.) */
- (void)updateFence:(id<MTLFence>)fence {}
- (void)waitForFence:(id<MTLFence>)fence {}
@end

@implementation FinchMTLBlitEncoder

- (void)resetCommandsInBuffer:(id<MTLIndirectCommandBuffer>)buffer withRange:(NSRange)range
{
    [_buffer keep:buffer];
    [_buffer encode:^{ [buffer resetWithRange:range]; }];
}
- (void)copyIndirectCommandBuffer:(id<MTLIndirectCommandBuffer>)source sourceRange:(NSRange)range destination:(id<MTLIndirectCommandBuffer>)destination
                 destinationIndex:(NSUInteger)index
{
    [_buffer keep:source], [_buffer keep:destination];
    [_buffer encode:^{
      const SoftCommands *from = &((FinchMTLCommands *)source)->_commands, *to = &((FinchMTLCommands *)destination)->_commands;
      NSRange r = NSIntersectionRange(range, NSMakeRange(0, from->count));
      BOOL back = from == to && index > r.location;
      for (NSUInteger i = 0; i < r.length; i++) {
          NSUInteger k = back ? r.length - 1 - i : i;
          soft_command_copy(from, r.location + k, to, index + k);
      }
    }];
}
/* (There's nothing to gain.) */
- (void)optimizeIndirectCommandBuffer:(id<MTLIndirectCommandBuffer>)buffer withRange:(NSRange)range {}

- (void)synchronizeResource:(id<MTLResource>)resource {}
- (void)synchronizeTexture:(id<MTLTexture>)texture slice:(NSUInteger)slice level:(NSUInteger)level {}
- (void)optimizeContentsForGPUAccess:(id<MTLTexture>)texture {}
- (void)optimizeContentsForGPUAccess:(id<MTLTexture>)texture slice:(NSUInteger)slice level:(NSUInteger)level {}
- (void)optimizeContentsForCPUAccess:(id<MTLTexture>)texture {}
- (void)optimizeContentsForCPUAccess:(id<MTLTexture>)texture slice:(NSUInteger)slice level:(NSUInteger)level {}

/* The part of a size from an origin that lies in a level. */
static BOOL
clip(const SoftTexture *t, NSUInteger slice, NSUInteger level, MTLOrigin o, MTLSize *size)
{
    if (!t->base || slice >= t->slices || level >= t->levels)
        return NO;
    const SoftLevel *l = &t->level[level];
    if (o.x >= l->width || o.y >= l->height || o.z >= l->depth)
        return NO;
    size->width = MIN(size->width, l->width - o.x);
    size->height = MIN(size->height, l->height - o.y);
    size->depth = MIN(size->depth, l->depth - o.z);
    return size->width && size->height && size->depth;
}

- (void)copyFromTexture:(id<MTLTexture>)source sourceSlice:(NSUInteger)sourceSlice sourceLevel:(NSUInteger)sourceLevel
           sourceOrigin:(MTLOrigin)source_origin sourceSize:(MTLSize)size toTexture:(id<MTLTexture>)destination destinationSlice:(NSUInteger)slice
       destinationLevel:(NSUInteger)level destinationOrigin:(MTLOrigin)destination_origin
{
    [_buffer encode:^{
      const SoftTexture *s = &((FinchMTLTexture *)source)->_t, *d = &((FinchMTLTexture *)destination)->_t;
      MTLSize n = size;
      if (!clip(s, sourceSlice, sourceLevel, source_origin, &n) || !clip(d, slice, level, destination_origin, &n) || s->format->bytes != d->format->bytes ||
          s->samples != d->samples || s->format->block_width != d->format->block_width || s->format->block_height != d->format->block_height)
          return;
      MTLOrigin from = source_origin, to = destination_origin;
      MTLSize whole = n;
      FinchMTLBlocks(s->format, &from, &n.width, &n.height);
      FinchMTLBlocks(d->format, &to, &whole.width, &whole.height);
      /* (texel by texel nothing changes; between overlapping rows, the last row first) */
      for (NSUInteger z = 0; z < n.depth; z++)
          for (NSUInteger i = 0; i < n.height; i++) {
              NSUInteger y = to.y > from.y ? n.height - 1 - i : i;
              memmove(soft_texel(d, (uint32_t)level, (uint32_t)slice, (uint32_t)to.x, (uint32_t)(to.y + y), (uint32_t)(to.z + z), 0),
                      soft_texel(s, (uint32_t)sourceLevel, (uint32_t)sourceSlice, (uint32_t)from.x, (uint32_t)(from.y + y), (uint32_t)(from.z + z), 0),
                      n.width * s->format->bytes * s->samples);
          }
    }];
}
- (void)copyFromTexture:(id<MTLTexture>)source sourceSlice:(NSUInteger)sourceSlice sourceLevel:(NSUInteger)sourceLevel
              toTexture:(id<MTLTexture>)destination destinationSlice:(NSUInteger)slice destinationLevel:(NSUInteger)level
             sliceCount:(NSUInteger)slices levelCount:(NSUInteger)levels
{
    for (NSUInteger i = 0; i < slices; i++)
        for (NSUInteger l = 0; l < levels; l++) {
            NSUInteger n = sourceLevel + l;
            [self copyFromTexture:source sourceSlice:sourceSlice + i sourceLevel:n sourceOrigin:MTLOriginMake(0, 0, 0)
                       sourceSize:MTLSizeMake(MAX(source.width >> n, 1u), MAX(source.height >> n, 1u), MAX(source.depth >> n, 1u))
                        toTexture:destination destinationSlice:slice + i destinationLevel:level + l destinationOrigin:MTLOriginMake(0, 0, 0)];
        }
}
- (void)copyFromTexture:(id<MTLTexture>)source toTexture:(id<MTLTexture>)destination
{
    const SoftTexture *s = &((FinchMTLTexture *)source)->_t, *d = &((FinchMTLTexture *)destination)->_t;
    /* (the levels both have: those of the smaller one, found in the larger by size) */
    NSUInteger from = 0, to = 0;
    while (from < s->levels && s->level[from].width > d->level[0].width)
        from++;
    while (to < d->levels && from < s->levels && d->level[to].width > s->level[from].width)
        to++;
    if (from >= s->levels || to >= d->levels)
        return;
    [self copyFromTexture:source sourceSlice:0 sourceLevel:from toTexture:destination destinationSlice:0 destinationLevel:to
               sliceCount:MIN(s->slices, d->slices) levelCount:MIN(s->levels - from, d->levels - to)];
}

/* Between a buffer and a texture. Of a format with depth and stencil, one of the two is copied. */
static void
transfer(FinchMTLBuffer *buffer, NSUInteger offset, NSUInteger row, NSUInteger image, FinchMTLTexture *texture, NSUInteger slice,
         NSUInteger level, MTLOrigin o, MTLSize size, MTLBlitOption options, BOOL toTexture)
{
    const SoftTexture *t = &texture->_t;
    if (!clip(t, slice, level, o, &size))
        return;
    FinchMTLBlocks(t->format, &o, &size.width, &size.height);
    size_t texel = (size_t)t->format->bytes * t->samples, at = 0, part = texel;
    if (t->format->kind == SOFT_KIND_DEPTH_STENCIL || t->format->format == MTLPixelFormatX32_Stencil8) {
        BOOL stencil = (options & MTLBlitOptionStencilFromDepthStencil) || t->format->kind == SOFT_KIND_STENCIL;
        at = stencil ? 4 : 0, part = stencil ? 1 : 4;
    }
    for (NSUInteger z = 0; z < size.depth; z++)
        for (NSUInteger y = 0; y < size.height; y++) {
            NSUInteger start = offset + z * image + y * row;
            if (start + size.width * part > buffer->_size)
                return;
            uint8_t *b = buffer->_base + start;
            uint8_t *p = soft_texel(t, (uint32_t)level, (uint32_t)slice, (uint32_t)o.x, (uint32_t)(o.y + y), (uint32_t)(o.z + z), 0);
            if (part == texel)
                memmove(toTexture ? p : b, toTexture ? b : p, size.width * texel);
            else
                for (NSUInteger x = 0; x < size.width; x++)
                    memcpy(toTexture ? p + x * texel + at : b + x * part, toTexture ? b + x * part : p + x * texel + at, part);
        }
}
- (void)copyFromBuffer:(id<MTLBuffer>)source sourceOffset:(NSUInteger)offset sourceBytesPerRow:(NSUInteger)row
    sourceBytesPerImage:(NSUInteger)image sourceSize:(MTLSize)size toTexture:(id<MTLTexture>)destination destinationSlice:(NSUInteger)slice
       destinationLevel:(NSUInteger)level destinationOrigin:(MTLOrigin)origin options:(MTLBlitOption)options
{
    [_buffer encode:^{
      transfer((FinchMTLBuffer *)source, offset, row, image, (FinchMTLTexture *)destination, slice, level, origin, size, options, YES);
    }];
}
- (void)copyFromBuffer:(id<MTLBuffer>)source sourceOffset:(NSUInteger)offset sourceBytesPerRow:(NSUInteger)row
    sourceBytesPerImage:(NSUInteger)image sourceSize:(MTLSize)size toTexture:(id<MTLTexture>)destination destinationSlice:(NSUInteger)slice
       destinationLevel:(NSUInteger)level destinationOrigin:(MTLOrigin)origin
{
    [self copyFromBuffer:source sourceOffset:offset sourceBytesPerRow:row sourceBytesPerImage:image sourceSize:size toTexture:destination
        destinationSlice:slice destinationLevel:level destinationOrigin:origin options:MTLBlitOptionNone];
}
- (void)copyFromTexture:(id<MTLTexture>)source sourceSlice:(NSUInteger)slice sourceLevel:(NSUInteger)level sourceOrigin:(MTLOrigin)origin
             sourceSize:(MTLSize)size toBuffer:(id<MTLBuffer>)destination destinationOffset:(NSUInteger)offset
    destinationBytesPerRow:(NSUInteger)row destinationBytesPerImage:(NSUInteger)image options:(MTLBlitOption)options
{
    [_buffer encode:^{
      transfer((FinchMTLBuffer *)destination, offset, row, image, (FinchMTLTexture *)source, slice, level, origin, size, options, NO);
    }];
}
- (void)copyFromTexture:(id<MTLTexture>)source sourceSlice:(NSUInteger)slice sourceLevel:(NSUInteger)level sourceOrigin:(MTLOrigin)origin
             sourceSize:(MTLSize)size toBuffer:(id<MTLBuffer>)destination destinationOffset:(NSUInteger)offset
    destinationBytesPerRow:(NSUInteger)row destinationBytesPerImage:(NSUInteger)image
{
    [self copyFromTexture:source sourceSlice:slice sourceLevel:level sourceOrigin:origin sourceSize:size toBuffer:destination
           destinationOffset:offset destinationBytesPerRow:row destinationBytesPerImage:image options:MTLBlitOptionNone];
}

- (void)generateMipmapsForTexture:(id<MTLTexture>)texture
{
    [_buffer encode:^{ soft_generate_mipmaps(&((FinchMTLTexture *)texture)->_t); }];
}
- (void)fillBuffer:(id<MTLBuffer>)buffer range:(NSRange)range value:(uint8_t)value
{
    [_buffer encode:^{
      FinchMTLBuffer *b = (FinchMTLBuffer *)buffer;
      if (range.location < b->_size)
          memset(b->_base + range.location, value, MIN(range.length, b->_size - range.location));
    }];
}
- (void)copyFromBuffer:(id<MTLBuffer>)source sourceOffset:(NSUInteger)from toBuffer:(id<MTLBuffer>)destination destinationOffset:(NSUInteger)to
                  size:(NSUInteger)size
{
    [_buffer encode:^{
      FinchMTLBuffer *s = (FinchMTLBuffer *)source, *d = (FinchMTLBuffer *)destination;
      if (from < s->_size && to < d->_size)
          memmove(d->_base + to, s->_base + from, MIN(size, MIN(s->_size - from, d->_size - to)));
    }];
}
@end
