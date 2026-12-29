/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVSampleBufferAudioRenderer: sample buffers played at their times on its timebase (or its
 * synchronizer's), by an audio queue in their format. The queue is opened when the timebase
 * runs, from the buffers not yet heard, and again when its rate or time changes. Without an
 * audio device enqueueing fails with AVErrorDeviceNotConnected.
 */
#import "AVFInternal.h"
#import "AVFTimeline.h"
#import "AVFPlayerSound.h"
#import <AudioToolbox/AudioToolbox.h>
#import <AVFoundation/AVQueuedSampleBufferRendering.h>
#import <AVFoundation/AVSampleBufferAudioRenderer.h>
#import <AVFoundation/AVSampleBufferRenderSynchronizer.h>

@interface AVSampleBufferAudioRenderer ()
- (void)_finchSetRenderSynchronizer:(AVSampleBufferRenderSynchronizer *)synchronizer;
@end

@implementation AVSampleBufferAudioRenderer {
    CMTimebaseRef _finchTimebase;
    __weak AVSampleBufferRenderSynchronizer *_finchSynchronizer;
    NSError *_finchError;
    AVQueuedSampleBufferRenderingStatus _finchStatus;
    NSString *_finchOutputDeviceID;
    AVAudioTimePitchAlgorithm _finchPitchAlgorithm;
    AVAudioSpatializationFormats _finchSpatializationFormats;
    float _finchVolume;
    BOOL _finchMuted;
    dispatch_queue_t _finchRequestQueue;
    dispatch_block_t _finchRequestBlock;
    /* playing, all on _work */
    dispatch_queue_t _work;
    dispatch_source_t _tick;
    NSMutableArray *_samples; /* those not yet heard to their end */
    AudioQueueRef _queue;
    CMFormatDescriptionRef _queueFormat;
    double _queueRate, _anchorTime, _anchorHost; /* what the queue was started for */
    double _queueStart; /* the time its first frame is of */
    double _enqueuedEnd;
    BOOL _asked;
}

- (instancetype)init
{
    if ((self = [super init])) {
        if (CMTimebaseCreateWithSourceClock(kCFAllocatorDefault, CMClockGetHostTimeClock(), &_finchTimebase) != noErr)
            return nil;
        _finchStatus = AVQueuedSampleBufferRenderingStatusUnknown;
        _work = dispatch_queue_create("org.finch.audiorenderer", dispatch_queue_attr_make_with_qos_class(
            DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
        _samples = [NSMutableArray array];
        _finchVolume = 1.0f;
        _finchPitchAlgorithm = AVAudioTimePitchAlgorithmTimeDomain;
        _finchSpatializationFormats = AVAudioSpatializationFormatMultichannel;
    }
    return self;
}

- (void)dealloc
{
    if (_tick)
        dispatch_source_cancel(_tick);
    [self _closeQueue];
    if (_finchTimebase)
        CFRelease(_finchTimebase);
}

- (AVQueuedSampleBufferRenderingStatus)status { return _finchStatus; }
- (NSError *)error { return _finchError; }
- (NSString *)audioOutputDeviceUniqueID { return _finchOutputDeviceID; }
- (void)setAudioOutputDeviceUniqueID:(NSString *)identifier 
{
    _finchOutputDeviceID = [identifier copy];
    dispatch_async(_work, ^{ [self _closeQueue]; });
}
- (AVAudioTimePitchAlgorithm)audioTimePitchAlgorithm { return _finchPitchAlgorithm; }
- (void)setAudioTimePitchAlgorithm:(AVAudioTimePitchAlgorithm)algorithm { _finchPitchAlgorithm = [algorithm copy]; }
- (AVAudioSpatializationFormats)allowedAudioSpatializationFormats { return _finchSpatializationFormats; }
- (void)setAllowedAudioSpatializationFormats:(AVAudioSpatializationFormats)formats { _finchSpatializationFormats = formats; }
- (float)volume { return _finchVolume; }
- (void)setVolume:(float)volume
{
    _finchVolume = volume;
    [self _setQueueVolume];
}
- (BOOL)isMuted { return _finchMuted; }
- (void)setMuted:(BOOL)muted
{
    _finchMuted = muted;
    [self _setQueueVolume];
}
- (CMTimebaseRef)timebase { return _finchSynchronizer.timebase ?: _finchTimebase; }
- (BOOL)isReadyForMoreMediaData
{
    return _finchStatus != AVQueuedSampleBufferRenderingStatusFailed && [self _secondsQueued] < 2;
}
- (BOOL)hasSufficientMediaDataForReliablePlaybackStart { return [self _secondsQueued] >= 0.5; }

/* --- playing --- */

/* (when what is left of a buffer is heard: a codec's first and last frames may be trimmed) */
static double
start_of(CMSampleBufferRef s)
{
    return CMTimeGetSeconds(CMSampleBufferGetOutputPresentationTimeStamp(s));
}

static double
end_of(CMSampleBufferRef s)
{
    return start_of(s) + CMTimeGetSeconds(CMSampleBufferGetOutputDuration(s));
}

static UInt32
trimmed(CMSampleBufferRef s, CFStringRef key, double rate)
{
    CFTypeRef value = CMGetAttachment(s, key, NULL);
    CMTime t = value && CFGetTypeID(value) == CFDictionaryGetTypeID() ? CMTimeMakeFromDictionary(value) : kCMTimeZero;
    return CMTIME_IS_NUMERIC(t) && t.value > 0 ? (UInt32)lrint(CMTimeGetSeconds(t) * rate) : 0;
}

static double
host_now(void)
{
    return CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()));
}

- (double)_secondsQueued
{
    @synchronized (_samples) {
        double seconds = 0;
        for (id s in _samples)
            seconds += CMTimeGetSeconds(CMSampleBufferGetDuration((__bridge CMSampleBufferRef)s));
        return seconds;
    }
}

- (void)_setQueueVolume
{
    dispatch_async(_work, ^{
        if (self->_queue)
            AudioQueueSetParameter(self->_queue, kAudioQueueParam_Volume, self->_finchMuted ? 0 : self->_finchVolume);
    });
}

- (void)_closeQueue
{
    if (_queue)
        AudioQueueDispose(_queue, true);
    _queue = NULL;
    if (_queueFormat)
        CFRelease(_queueFormat);
    _queueFormat = NULL;
}

/* Puts a sample buffer's data in the queue, without its first frames, at its own time. */
- (void)_queueSample:(CMSampleBufferRef)s trim:(UInt32)trim
{
    const AudioStreamBasicDescription *f = AVFFullestFormat(_queueFormat);
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(s);
    size_t bytes = block ? CMBlockBufferGetDataLength(block) : 0, size = 0;
    const AudioStreamPacketDescription *packets = NULL;
    AudioQueueBufferRef b;
    if (!bytes || AudioQueueAllocateBuffer(_queue, (UInt32)bytes, &b))
        return;
    CMBlockBufferCopyDataBytes(block, 0, bytes, b->mAudioData);
    b->mAudioDataByteSize = (UInt32)bytes;
    CMSampleBufferGetAudioStreamPacketDescriptionsPtr(s, &packets, &size);
    CMItemCount count = (CMItemCount)(size / sizeof *packets);
    NSMutableData *made = nil;
    if (!count && !(f->mBytesPerPacket && f->mFramesPerPacket)) { /* (only the packets' sizes are given) */
        count = CMSampleBufferGetNumSamples(s);
        made = [NSMutableData dataWithLength:(NSUInteger)count * sizeof *packets];
        AudioStreamPacketDescription *p = made.mutableBytes;
        SInt64 offset = 0;
        for (CMItemCount i = 0; i < count; i++) {
            p[i].mStartOffset = offset;
            p[i].mDataByteSize = (UInt32)CMSampleBufferGetSampleSize(s, i);
            offset += p[i].mDataByteSize;
        }
        packets = p;
    }
    AudioTimeStamp at = {.mFlags = kAudioTimeStampSampleTimeValid};
    double begins = start_of(s) + trim / f->mSampleRate;
    BOOL gap = begins - _enqueuedEnd > 0.002; /* (what follows on needs no time) */
    at.mSampleTime = (begins - _queueStart) * f->mSampleRate;
    if (AudioQueueEnqueueBufferWithParameters(_queue, b, (UInt32)count, packets,
            trim + trimmed(s, kCMSampleBufferAttachmentKey_TrimDurationAtStart, f->mSampleRate),
            trimmed(s, kCMSampleBufferAttachmentKey_TrimDurationAtEnd, f->mSampleRate), 0, NULL,
            gap ? &at : NULL, NULL))
        AudioQueueFreeBuffer(_queue, b);
    _enqueuedEnd = end_of(s);
}

- (void)_openQueue:(NSArray *)samples at:(double)time rate:(double)rate host:(double)host
{
    CMSampleBufferRef first = (__bridge CMSampleBufferRef)samples.firstObject;
    CMFormatDescriptionRef description = CMSampleBufferGetFormatDescription(first);
    const AudioStreamBasicDescription *f = description ? AVFFullestFormat(description) : NULL; /* (High Efficiency AAC describes its core) */
    /* (from where the time will be when it can be heard) */
    double from = time + 0.03 * rate, starts = start_of(first);
    if (from < starts)
        from = starts;
    if (!f || AudioQueueNewOutputWithDispatchQueue(&_queue, f, 0, _work, ^(AudioQueueRef queue, AudioQueueBufferRef b) {
            AudioQueueFreeBuffer(queue, b);
        })) {
        _queue = NULL;
        [self _failWith:AVFError(AVErrorDecodeFailed, nil)];
        return;
    }
    _queueFormat = (CMFormatDescriptionRef)CFRetain(description);
    size_t cookieSize = 0;
    UInt32 on = 1;
    const void *cookie = CMAudioFormatDescriptionGetMagicCookie(description, &cookieSize);
    if (cookie && cookieSize)
        AudioQueueSetProperty(_queue, kAudioQueueProperty_MagicCookie, cookie, (UInt32)cookieSize);
    CFStringRef uid = (__bridge CFStringRef)_finchOutputDeviceID;
    if (uid)
        AudioQueueSetProperty(_queue, kAudioQueueProperty_CurrentDevice, &uid, sizeof uid);
    if (rate != 1) {
        AudioQueueSetProperty(_queue, kAudioQueueProperty_EnableTimePitch, &on, sizeof on);
        AudioQueueSetParameter(_queue, kAudioQueueParam_PlayRate, (Float32)rate);
    }
    AudioQueueSetParameter(_queue, kAudioQueueParam_Volume, _finchMuted ? 0 : _finchVolume);
    _queueRate = rate;
    _anchorTime = time;
    _anchorHost = host;
    _queueStart = _enqueuedEnd = from;
    for (id s in samples) {
        CMSampleBufferRef sample = (__bridge CMSampleBufferRef)s;
        if (CMSampleBufferGetFormatDescription(sample) != _queueFormat &&
            !CMFormatDescriptionEqual(CMSampleBufferGetFormatDescription(sample), _queueFormat))
            break;
        double skip = from - start_of(sample);
        if (end_of(sample) > from)
            [self _queueSample:sample trim:skip > 0 ? (UInt32)(skip * f->mSampleRate) : 0];
    }
    AudioTimeStamp when = {.mFlags = kAudioTimeStampHostTimeValid,
        .mHostTime = CMClockConvertHostTimeToSystemUnits(CMTimeMakeWithSeconds(host + (from - time) / rate, 1000000000))};
    if (AudioQueueStart(_queue, &when)) {
        [self _closeQueue];
        [self _failWith:AVFError(AVErrorDeviceNotConnected, nil)];
    }
}

- (void)_failWith:(NSError *)error
{
    [self willChangeValueForKey:@"error"];
    [self willChangeValueForKey:@"status"];
    _finchError = error;
    _finchStatus = AVQueuedSampleBufferRenderingStatusFailed;
    [self didChangeValueForKey:@"status"];
    [self didChangeValueForKey:@"error"];
}

/* Follows the timebase, lets go of what has been heard, and asks for more. */
- (void)_step
{
    CMTimebaseRef timebase = self.timebase;
    double rate = CMTimebaseGetRate(timebase), time = CMTimeGetSeconds(CMTimebaseGetTime(timebase)), host = host_now();
    NSArray *samples;
    @synchronized (_samples) {
        while (rate > 0 && _samples.count && end_of((__bridge CMSampleBufferRef)_samples[0]) <= time)
            [_samples removeObjectAtIndex:0];
        samples = [_samples copy];
    }
    if (_queue) {
        double expected = _anchorTime + (host - _anchorHost) * _queueRate;
        CMFormatDescriptionRef now = samples.count ? CMSampleBufferGetFormatDescription((__bridge CMSampleBufferRef)samples[0]) : NULL;
        if (rate != _queueRate || fabs(expected - time) > 0.02 || (now && !CMFormatDescriptionEqual(now, _queueFormat)))
            [self _closeQueue];
    }
    if (!_queue && rate > 0 && samples.count && _finchStatus == AVQueuedSampleBufferRenderingStatusRendering &&
        start_of((__bridge CMSampleBufferRef)samples[0]) - time < 1 * rate)
        [self _openQueue:samples at:time rate:rate host:host];
    if (_finchRequestBlock && !_asked && self.isReadyForMoreMediaData) {
        dispatch_block_t block = _finchRequestBlock;
        _asked = YES;
        dispatch_async(_finchRequestQueue, ^{
            block();
            dispatch_async(self->_work, ^{ self->_asked = NO; });
        });
    }
}

- (void)_startSteps
{
    if (_tick)
        return;
    _tick = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _work);
    dispatch_source_set_timer(_tick, DISPATCH_TIME_NOW, 10 * NSEC_PER_MSEC, NSEC_PER_MSEC);
    __weak AVSampleBufferAudioRenderer *weakSelf = self;
    dispatch_source_set_event_handler(_tick, ^{ [weakSelf _step]; });
    dispatch_resume(_tick);
}

- (void)_finchSetRenderSynchronizer:(AVSampleBufferRenderSynchronizer *)synchronizer
{
    _finchSynchronizer = synchronizer;
}

- (void)enqueueSampleBuffer:(CMSampleBufferRef)sampleBuffer
{
    if (!sampleBuffer)
        [NSException raise:NSInvalidArgumentException format:@"sampleBuffer must not be NULL"];
    if (_finchStatus == AVQueuedSampleBufferRenderingStatusFailed)
        return;
    if (!AVFHasSoundDevice(_finchOutputDeviceID)) {
        [self _failWith:AVFError(AVErrorDeviceNotConnected, nil)];
        [self stopRequestingMediaData];
        return;
    }
    if (_finchStatus != AVQueuedSampleBufferRenderingStatusRendering) {
        [self willChangeValueForKey:@"status"];
        _finchStatus = AVQueuedSampleBufferRenderingStatusRendering;
        [self didChangeValueForKey:@"status"];
    }
    id sample = (__bridge id)sampleBuffer;
    @synchronized (_samples) {
        [_samples addObject:sample];
    }
    dispatch_async(_work, ^{
        [self _startSteps];
        CMFormatDescriptionRef f = CMSampleBufferGetFormatDescription((__bridge CMSampleBufferRef)sample);
        if (self->_queue && CMFormatDescriptionEqual(f, self->_queueFormat) &&
            start_of((__bridge CMSampleBufferRef)sample) >= self->_enqueuedEnd - 0.002)
            [self _queueSample:(__bridge CMSampleBufferRef)sample trim:0];
    });
}

- (void)flush
{
    if (_finchStatus == AVQueuedSampleBufferRenderingStatusFailed)
        return;
    @synchronized (_samples) {
        [_samples removeAllObjects];
    }
    dispatch_sync(_work, ^{ [self _closeQueue]; });
}

- (void)flushFromSourceTime:(CMTime)time completionHandler:(void (^)(BOOL))completionHandler
{
    BOOL success = _finchStatus != AVQueuedSampleBufferRenderingStatusFailed &&
        CMTIME_IS_NUMERIC(time) && CMTimeCompare(time, self.timebase ? CMTimebaseGetTime(self.timebase) : kCMTimeZero) >= 0;
    if (success) {
        double from = CMTimeGetSeconds(time);
        @synchronized (_samples) {
            for (id s in [_samples copy])
                if (start_of((__bridge CMSampleBufferRef)s) >= from)
                    [_samples removeObject:s];
        }
        dispatch_async(_work, ^{ [self _closeQueue]; }); /* (the next step opens one with what is left) */
    }
    if (completionHandler)
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{ completionHandler(success); });
}

- (void)requestMediaDataWhenReadyOnQueue:(dispatch_queue_t)queue usingBlock:(dispatch_block_t)block
{
    [self stopRequestingMediaData];
    if (!queue || !block)
        [NSException raise:NSInvalidArgumentException format:@"queue and block must not be nil"];
    if (!self.isReadyForMoreMediaData)
        return;
    _finchRequestQueue = queue;
    _finchRequestBlock = [block copy];
    dispatch_async(_work, ^{
        [self _startSteps];
        [self _step];
    });
}

- (void)stopRequestingMediaData
{
    _finchRequestBlock = nil;
    _finchRequestQueue = nil;
}

@end
