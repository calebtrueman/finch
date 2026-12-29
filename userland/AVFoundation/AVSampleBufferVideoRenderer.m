/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVSampleBufferVideoRenderer: what AVSampleBufferDisplayLayer has behind it since macOS 14. Pictures, decoded here when
 * they come compressed, are shown at their times on the timebase of the synchronizer it was added to, or on one of its own
 * that runs with the host's clock.
 *
 * Not done: showing several layers the same pictures (addVideoTarget:), and pictures protected by keys.
 */
#import "AVFInternal.h"
#import "AVFVideoRendering.h"
#import <QuartzCore/QuartzCore.h>
#import <VideoToolbox/VideoToolbox.h>

@implementation AVVideoPerformanceMetrics {
@public
    NSInteger _total, _dropped, _corrupted;
    NSTimeInterval _delay;
}
+ (instancetype)_finchMake { return [[super alloc] init]; }
- (NSInteger)totalNumberOfFrames { return _total; }
- (NSInteger)numberOfDroppedFrames { return _dropped; }
- (NSInteger)numberOfCorruptedFrames { return _corrupted; }
- (NSInteger)numberOfFramesDisplayedUsingOptimizedCompositing { return 0; }
- (NSTimeInterval)totalAccumulatedFrameDelay { return _delay; }
/* (WebKit asks by the names they had before they were public) */
- (unsigned long)totalNumberOfVideoFrames { return (unsigned long)_total; }
- (unsigned long)numberOfDroppedVideoFrames { return (unsigned long)_dropped; }
- (unsigned long)numberOfCorruptedVideoFrames { return (unsigned long)_corrupted; }
- (unsigned long)numberOfDisplayCompositedVideoFrames { return 0; }
- (unsigned long)numberOfNonDisplayCompositedVideoFrames { return (unsigned long)(_total - _dropped); }
- (double)totalFrameDelay { return _delay; }
@end

/* A picture that waits to be shown. */
@interface AVFWaitingPicture : NSObject {
@public
    CVPixelBufferRef pixels;
    CMTime time;
    BOOL now; /* whatever its time is */
}
@end
@implementation AVFWaitingPicture
- (void)dealloc { CVPixelBufferRelease(pixels); }
@end

/* How many pictures are kept decoded, and before that: a second's worth or so. Who enqueues more without asking may, up to
   a limit; what comes after that is lost, up to a key frame that there's room for. */
enum { DecodedAhead = 4, CodedAhead = 30, CodedAtMost = 600 };

@implementation AVSampleBufferVideoRenderer {
    __weak AVSampleBufferDisplayLayer *_layer;
    __weak AVSampleBufferRenderSynchronizer *_synchronizer;
    CMTimebaseRef _own;
    dispatch_queue_t _work;     /* what follows is used on it, or, where marked, under @synchronized(self) */
    dispatch_source_t _tick;
    VTDecompressionSessionRef _session;
    CMFormatDescriptionRef _format;
    BOOL _shownAny;
    NSMutableArray *_coded;     /* synchronized: sample buffers, in the order they're decoded in */
    NSMutableArray<AVFWaitingPicture *> *_pictures; /* synchronized: in the order they're shown in */
    CVPixelBufferRef _displayed; /* synchronized */
    BOOL _onItsWay;             /* synchronized: to the layer */
    BOOL _skipping;             /* synchronized: to the next key frame, for too many were enqueued */
    AVVideoPerformanceMetrics *_metrics; /* synchronized; nil before the first picture */
    AVQueuedSampleBufferRenderingStatus _status; /* synchronized */
    NSError *_error;            /* synchronized */
    NSUInteger _generation;     /* synchronized: one more with every flush */
    dispatch_queue_t _askOn;    /* synchronized */
    dispatch_block_t _ask;      /* synchronized */
    BOOL _asked;                /* synchronized */
}

- (instancetype)init
{
    if ((self = [super init])) {
        if (CMTimebaseCreateWithSourceClock(NULL, CMClockGetHostTimeClock(), &_own) != noErr)
            return nil;
        CMTimebaseSetTime(_own, CMClockGetTime(CMClockGetHostTimeClock()));
        CMTimebaseSetRate(_own, 1);
        _work = dispatch_queue_create("org.finch.videorenderer", dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
        _coded = [NSMutableArray array];
        _pictures = [NSMutableArray array];
    }
    return self;
}

- (void)dealloc
{
    if (_tick)
        dispatch_source_cancel(_tick);
    [self _finchCloseSession];
    CVPixelBufferRelease(_displayed);
    if (_own)
        CFRelease(_own);
}

- (void)_finchSetLayer:(AVSampleBufferDisplayLayer *)layer { _layer = layer; }
- (void)_finchSetRenderSynchronizer:(AVSampleBufferRenderSynchronizer *)synchronizer { _synchronizer = synchronizer; }

- (CMTimebaseRef)timebase { return _synchronizer.timebase ?: _layer.controlTimebase ?: _own; }

- (AVQueuedSampleBufferRenderingStatus)status
{
    @synchronized(self) {
        return _status;
    }
}

- (NSError *)error
{
    @synchronized(self) {
        return _error;
    }
}

- (BOOL)requiresFlushToResumeDecoding { return NO; }

- (BOOL)isReadyForMoreMediaData
{
    @synchronized(self) {
        return _layer && _status != AVQueuedSampleBufferRenderingStatusFailed && _coded.count < CodedAhead && (_coded.count || _pictures.count < DecodedAhead);
    }
}

- (BOOL)hasSufficientMediaDataForReliablePlaybackStart
{
    @synchronized(self) {
        return _pictures.count > 1;
    }
}

- (NSDictionary<NSString *, id> *)recommendedPixelBufferAttributes
{
    return @{ (id)kCVPixelBufferIOSurfacePropertiesKey : @{}, (id)kCVPixelBufferIOSurfaceCoreAnimationCompatibilityKey : @YES };
}

/* (they allow savings that aren't made here: every picture is handled the same way) */
- (void)expectMinimumUpcomingSampleBufferPresentationTime:(CMTime)time {}
- (void)expectMonotonicallyIncreasingUpcomingSampleBufferPresentationTimes {}
- (void)resetUpcomingSampleBufferPresentationTimeExpectations {}

- (BOOL)preventsDisplaySleepDuringVideoPlayback { return _layer.preventsDisplaySleepDuringVideoPlayback; }
- (void)setPreventsDisplaySleepDuringVideoPlayback:(BOOL)prevents { _layer.preventsDisplaySleepDuringVideoPlayback = prevents; }

- (AVVideoPerformanceMetrics *)videoPerformanceMetrics
{
    @synchronized(self) {
        if (!_metrics)
            return nil;
        AVVideoPerformanceMetrics *m = [AVVideoPerformanceMetrics _finchMake];
        m->_total = _metrics->_total, m->_dropped = _metrics->_dropped, m->_corrupted = _metrics->_corrupted, m->_delay = _metrics->_delay;
        return m;
    }
}

- (void)loadVideoPerformanceMetricsWithCompletionHandler:(void (^)(AVVideoPerformanceMetrics *))completionHandler
{
    AVVideoPerformanceMetrics *m = [self videoPerformanceMetrics];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{ completionHandler(m); });
}

- (CVPixelBufferRef)copyDisplayedPixelBuffer
{
    if (CMTimebaseGetRate(self.timebase)) /* (as the header has it) */
        return NULL;
    @synchronized(self) {
        return CVPixelBufferRetain(_displayed);
    }
}

/* (the layer says the same of itself; who observes an error takes any change of it for one) */
- (void)_finchWillChangeStatusAndError:(BOOL)error
{
    AVSampleBufferDisplayLayer *layer = _layer;
    if (error)
        [self willChangeValueForKey:@"error"], [layer willChangeValueForKey:@"error"];
    [self willChangeValueForKey:@"status"], [layer willChangeValueForKey:@"status"];
}

- (void)_finchDidChangeStatusAndError:(BOOL)error
{
    AVSampleBufferDisplayLayer *layer = _layer;
    [layer didChangeValueForKey:@"status"], [self didChangeValueForKey:@"status"];
    if (error)
        [layer didChangeValueForKey:@"error"], [self didChangeValueForKey:@"error"];
}

+ (BOOL)automaticallyNotifiesObserversForKey:(NSString *)key
{
    return [key isEqualToString:@"status"] || [key isEqualToString:@"error"] ? NO : [super automaticallyNotifiesObserversForKey:key];
}

#pragma mark Decoding

- (void)_finchCloseSession
{
    if (_session) {
        VTDecompressionSessionInvalidate(_session);
        CFRelease(_session);
    }
    if (_format)
        CFRelease(_format);
    _session = NULL, _format = NULL;
}

/* One that can't be decoded is left out, and the next key frame may do better; without a decoder nothing will. */
- (void)_finchCouldNotDecode:(OSStatus)code for:(NSUInteger)generation giveUp:(BOOL)giveUp
{
    NSError *error = AVFError(AVErrorDecodeFailed, [NSError errorWithDomain:NSOSStatusErrorDomain code:code userInfo:nil]);
    @synchronized(self) {
        if (generation != _generation)
            return;
        _metrics->_corrupted++;
    }
    if (giveUp) {
        [self _finchWillChangeStatusAndError:YES];
        @synchronized(self) {
            _error = error, _status = AVQueuedSampleBufferRenderingStatusFailed;
            [_coded removeAllObjects];
            _ask = nil, _askOn = nil;
        }
        [self _finchDidChangeStatusAndError:YES];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:AVSampleBufferVideoRendererDidFailToDecodeNotification
                                                      object:self
                                                    userInfo:@{ AVSampleBufferVideoRendererDidFailToDecodeNotificationErrorKey : error }];
}

static BOOL
says(CMSampleBufferRef s, CFStringRef key)
{
    CFArrayRef each = CMSampleBufferGetSampleAttachmentsArray(s, false);
    return each && CFArrayGetCount(each) && CFDictionaryGetValue(CFArrayGetValueAtIndex(each, 0), key) == kCFBooleanTrue;
}

- (void)_finchKeep:(CVPixelBufferRef)pixels of:(CMSampleBufferRef)sample generation:(NSUInteger)generation
{
    if (says(sample, kCMSampleAttachmentKey_DoNotDisplay))
        return;
    AVFWaitingPicture *p = [AVFWaitingPicture new];
    p->pixels = CVPixelBufferRetain(pixels);
    p->time = CMSampleBufferGetOutputPresentationTimeStamp(sample);
    p->now = says(sample, kCMSampleAttachmentKey_DisplayImmediately) || !CMTIME_IS_NUMERIC(p->time);
    @synchronized(self) {
        if (generation != _generation)
            return;
        NSUInteger at = _pictures.count;
        while (at && !p->now && !_pictures[at - 1]->now && CMTimeCompare(_pictures[at - 1]->time, p->time) > 0)
            at--;
        [_pictures insertObject:p atIndex:at];
        _metrics->_total++;
    }
}

- (void)_finchDecode:(CMSampleBufferRef)sample generation:(NSUInteger)generation
{
    CVPixelBufferRef ready = CMSampleBufferGetImageBuffer(sample);
    if (ready) {
        [self _finchKeep:ready of:sample generation:generation];
        return;
    }
    CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(sample);
    if (!format || !CMSampleBufferGetDataBuffer(sample))
        return; /* (a marker, with nothing to show) */
    if (_session && !CMFormatDescriptionEqual(format, _format) && !VTDecompressionSessionCanAcceptFormatDescription(_session, format))
        [self _finchCloseSession];
    if (!_session) {
        OSStatus err = VTDecompressionSessionCreate(NULL, format, NULL, (__bridge CFDictionaryRef)[self recommendedPixelBufferAttributes], NULL, &_session);
        if (err) {
            _session = NULL;
            [self _finchCouldNotDecode:err for:generation giveUp:YES];
            return;
        }
        _format = (CMFormatDescriptionRef)CFRetain(format);
    }
    __block OSStatus result = noErr;
    __block CVPixelBufferRef pixels = NULL;
    OSStatus err = VTDecompressionSessionDecodeFrameWithOutputHandler(_session, sample, 0, NULL, ^(OSStatus status, VTDecodeInfoFlags info, CVImageBufferRef image, CMTime pts, CMTime duration) {
        result = status;
        pixels = CVPixelBufferRetain(image);
    });
    if (!err)
        VTDecompressionSessionWaitForAsynchronousFrames(_session);
    if (pixels)
        [self _finchKeep:pixels of:sample generation:generation];
    else if (err || result)
        [self _finchCouldNotDecode:err ?: result for:generation giveUp:NO];
    CVPixelBufferRelease(pixels);
}

#pragma mark Showing

- (void)_finchShow:(AVFWaitingPicture *)p generation:(NSUInteger)generation
{
    BOOL onItsWay;
    _shownAny = YES;
    @synchronized(self) {
        if (generation != _generation)
            return;
        CVPixelBufferRelease(_displayed);
        _displayed = CVPixelBufferRetain(p->pixels);
        onItsWay = _onItsWay;
        _onItsWay = YES;
    }
    if (onItsWay) /* (a main thread that is busy gets the last one, not all of them) */
        return;
    dispatch_async(dispatch_get_main_queue(), ^{
        CVPixelBufferRef pixels;
        @synchronized(self) {
            pixels = CVPixelBufferRetain(self->_displayed);
            self->_onItsWay = NO;
        }
        if (!pixels) /* (removed since) */
            return;
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        AVSampleBufferDisplayLayer *layer = self->_layer;
        BOOL shown = !layer || [layer _finchShow:pixels];
        [CATransaction commit];
        CVPixelBufferRelease(pixels);
        if (!shown)
            [self _finchCouldNotDecode:kCVReturnInvalidPixelFormat for:generation giveUp:YES];
    });
}

/* Decodes ahead, shows what is due, and asks for more. */
- (void)_finchStep
{
    CMTimebaseRef timebase = self.timebase;
    for (;;) {
        CMTime now = CMTimebaseGetTime(timebase);
        AVFWaitingPicture *due = nil;
        id next = nil;
        NSUInteger generation;
        @synchronized(self) {
            generation = _generation;
            while (_pictures.count && (_pictures[0]->now || CMTimeCompare(_pictures[0]->time, now) <= 0)) {
                if (due)
                    _metrics->_dropped++;
                due = _pictures[0];
                [_pictures removeObjectAtIndex:0];
                if (due->now)
                    break;
            }
            if (due && !due->now)
                _metrics->_delay += MAX(0, CMTimeGetSeconds(CMTimeSubtract(now, due->time)));
            /* (the very first is shown before its time, so that there is something to see) */
            if (!due && !_shownAny && _pictures.count && !_coded.count)
                due = _pictures[0];
            if (_pictures.count < DecodedAhead && _coded.count) {
                next = _coded[0];
                [_coded removeObjectAtIndex:0];
            }
        }
        if (due)
            [self _finchShow:due generation:generation];
        if (next)
            @autoreleasepool {
                [self _finchDecode:(__bridge CMSampleBufferRef)next generation:generation];
            }
        if (!next && !(due && due->now))
            break;
    }
    dispatch_block_t ask = nil;
    dispatch_queue_t on = nil;
    BOOL ready = self.isReadyForMoreMediaData, idle;
    @synchronized(self) {
        if (_ask && !_asked && ready)
            ask = _ask, on = _askOn, _asked = YES;
        idle = !_ask && !_coded.count && !_pictures.count;
    }
    if (ask)
        dispatch_async(on, ^{
            BOOL still;
            @synchronized(self) {
                still = self->_ask == ask;
            }
            if (still)
                ask();
            @synchronized(self) {
                self->_asked = NO;
            }
        });
    if (idle && _tick) {
        dispatch_source_cancel(_tick);
        _tick = nil;
    }
}

- (void)_finchWake
{
    dispatch_async(_work, ^{
        if (!self->_tick) {
            self->_tick = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, self->_work);
            dispatch_source_set_timer(self->_tick, dispatch_time(DISPATCH_TIME_NOW, 8 * NSEC_PER_MSEC), 8 * NSEC_PER_MSEC, NSEC_PER_MSEC);
            __weak AVSampleBufferVideoRenderer *weakSelf = self;
            dispatch_source_set_event_handler(self->_tick, ^{ [weakSelf _finchStep]; });
            dispatch_resume(self->_tick);
        }
        [self _finchStep];
    });
}

- (void)enqueueSampleBuffer:(CMSampleBufferRef)sampleBuffer
{
    if (!sampleBuffer)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVSampleBufferVideoRenderer enqueueSampleBuffer:] sampleBuffer must not be NULL"];
    if (!_layer)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVSampleBufferVideoRenderer enqueueSampleBuffer:] An AVSampleBufferDisplayLayer or video target must be "
                                                             @"added to the AVSampleBufferVideoRenderer prior to enqueueing sample buffers."];
    BOOL starts;
    @synchronized(self) {
        if (_status == AVQueuedSampleBufferRenderingStatusFailed)
            return;
        starts = _status != AVQueuedSampleBufferRenderingStatusRendering;
    }
    if (starts)
        [self _finchWillChangeStatusAndError:NO];
    @synchronized(self) {
        _status = AVQueuedSampleBufferRenderingStatusRendering;
        if (!_metrics)
            _metrics = [AVVideoPerformanceMetrics _finchMake];
        BOOL full = _coded.count >= CodedAtMost;
        _skipping = full || (_skipping && says(sampleBuffer, kCMSampleAttachmentKey_NotSync));
        if (_skipping)
            _metrics->_total++, _metrics->_dropped++;
        else
            [_coded addObject:(__bridge id)sampleBuffer];
    }
    if (starts)
        [self _finchDidChangeStatusAndError:NO];
    [self _finchWake];
}

- (void)flush { [self flushWithRemovalOfDisplayedImage:NO completionHandler:nil]; }

- (void)flushWithRemovalOfDisplayedImage:(BOOL)remove completionHandler:(void (^)(void))handler
{
    BOOL failed;
    @synchronized(self) {
        failed = _status == AVQueuedSampleBufferRenderingStatusFailed;
    }
    if (failed)
        [self _finchWillChangeStatusAndError:YES];
    @synchronized(self) {
        _generation++;
        _skipping = NO;
        [_coded removeAllObjects];
        [_pictures removeAllObjects];
        if (failed)
            _error = nil, _status = AVQueuedSampleBufferRenderingStatusUnknown;
        if (remove) {
            CVPixelBufferRelease(_displayed);
            _displayed = NULL;
        }
    }
    if (failed)
        [self _finchDidChangeStatusAndError:YES];
    dispatch_async(_work, ^{
        [self _finchCloseSession];
        if (remove)
            self->_shownAny = NO;
        if (!remove) {
            if (handler)
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), handler);
            return;
        }
        dispatch_async(dispatch_get_main_queue(), ^{
            BOOL again;
            @synchronized(self) {
                again = self->_displayed != NULL;
            }
            if (!again) {
                [CATransaction begin];
                [CATransaction setDisableActions:YES];
                [self->_layer _finchShowNothing];
                [CATransaction commit];
            }
            if (handler)
                dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), handler);
        });
    });
}

- (void)requestMediaDataWhenReadyOnQueue:(dispatch_queue_t)queue usingBlock:(dispatch_block_t)block
{
    if (!queue || !block)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVSampleBufferVideoRenderer requestMediaDataWhenReadyOnQueue:usingBlock:] queue and block must not be nil"];
    @synchronized(self) {
        _askOn = queue, _ask = [block copy], _asked = NO;
    }
    [self _finchWake];
}

- (void)stopRequestingMediaData
{
    @synchronized(self) {
        _ask = nil, _askOn = nil;
    }
}
@end
