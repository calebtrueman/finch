/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Streams: a filter's content captured at the configuration's frame interval, drawn
 * into pixel buffers of its size, format and colour space (SCPixelBuffer.m), and handed to the outputs as sample buffers carrying Apple's
 * frame info attachments. A frame is delivered when the content changed (the first
 * always). Sound comes as macOS hands it out, 960 float frames a buffer, a buffer per channel: it's
 * what the filter's programs play (SCSound.m), and with no audio device that's nothing. Configuration defaults and presets are Apple's.
 */
#import "SCInternal.h"
#import <AppKit/AppKit.h>
#import <CoreMedia/CoreMedia.h>
#include <mach/mach_time.h>

#pragma mark - Configuration

@implementation SCStreamConfiguration {
    CGColorRef _background;
    CFStringRef _colorMatrix, _colorSpaceName;
    NSString *_streamName, *_microphoneID;
}

@synthesize width = _width, height = _height, minimumFrameInterval = _minimumFrameInterval, pixelFormat = _pixelFormat,
            scalesToFit = _scalesToFit, preservesAspectRatio = _preservesAspectRatio, showsCursor = _showsCursor,
            showMouseClicks = _showMouseClicks, sourceRect = _sourceRect, destinationRect = _destinationRect,
            queueDepth = _queueDepth, capturesAudio = _capturesAudio, sampleRate = _sampleRate,
            channelCount = _channelCount, excludesCurrentProcessAudio = _excludesCurrentProcessAudio,
            ignoreShadowsDisplay = _ignoreShadowsDisplay, ignoreShadowsSingleWindow = _ignoreShadowsSingleWindow,
            captureResolution = _captureResolution, capturesShadowsOnly = _capturesShadowsOnly,
            shouldBeOpaque = _shouldBeOpaque, ignoreGlobalClipDisplay = _ignoreGlobalClipDisplay,
            ignoreGlobalClipSingleWindow = _ignoreGlobalClipSingleWindow,
            presenterOverlayPrivacyAlertSetting = _presenterOverlayPrivacyAlertSetting,
            includeChildWindows = _includeChildWindows, captureMicrophone = _captureMicrophone,
            captureDynamicRange = _captureDynamicRange;

- (instancetype)init
{
    if ((self = [super init])) {
        _width = 1920, _height = 1080;
        _minimumFrameInterval = CMTimeMake(1, 60);
        _pixelFormat = kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange;
        _preservesAspectRatio = YES;
        _streamName = @"";
        _showsCursor = YES;
        _queueDepth = 8;
        _sampleRate = 48000;
        _channelCount = 2;
        _ignoreShadowsSingleWindow = YES;
        _ignoreGlobalClipSingleWindow = YES;
        _includeChildWindows = YES;
    }
    return self;
}

+ (instancetype)streamConfigurationWithPreset:(SCStreamConfigurationPreset)preset
{
    SCStreamConfiguration *c = [[[self alloc] init] autorelease];
    switch (preset) {
    case SCStreamConfigurationPresetCaptureHDRStreamLocalDisplay:
    case SCStreamConfigurationPresetCaptureHDRStreamCanonicalDisplay:
        c.pixelFormat = 'xf44';
        c.colorSpaceName = kCGColorSpaceDisplayP3_PQ;
        c.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_709_2;
        break;
    case SCStreamConfigurationPresetCaptureHDRScreenshotLocalDisplay:
    case SCStreamConfigurationPresetCaptureHDRScreenshotCanonicalDisplay:
        c.pixelFormat = kCVPixelFormatType_64RGBAHalf;
        c.colorSpaceName = kCGColorSpaceExtendedDisplayP3;
        break;
    case SCStreamConfigurationPresetCaptureHDRRecordingPreservedSDRHDR10:
        c.pixelFormat = 'x420';
        c.colorSpaceName = kCGColorSpaceITUR_2100_PQ;
        c.colorMatrix = kCVImageBufferYCbCrMatrix_ITU_R_2020;
        break;
    }
    c.captureDynamicRange = (preset == SCStreamConfigurationPresetCaptureHDRStreamLocalDisplay ||
                             preset == SCStreamConfigurationPresetCaptureHDRScreenshotLocalDisplay)
                                ? SCCaptureDynamicRangeHDRLocalDisplay
                                : SCCaptureDynamicRangeHDRCanonicalDisplay;
    return c;
}

- (void)dealloc
{
    CGColorRelease(_background);
    if (_colorMatrix)
        CFRelease(_colorMatrix);
    if (_colorSpaceName)
        CFRelease(_colorSpaceName);
    [_streamName release];
    [_microphoneID release];
    [super dealloc];
}

- (CGColorRef)backgroundColor { return _background; }
- (void)setBackgroundColor:(CGColorRef)color
{
    CGColorRetain(color);
    CGColorRelease(_background);
    _background = color;
}

- (CFStringRef)colorMatrix { return _colorMatrix; }
- (void)setColorMatrix:(CFStringRef)matrix
{
    if (matrix)
        CFRetain(matrix);
    if (_colorMatrix)
        CFRelease(_colorMatrix);
    _colorMatrix = matrix;
}

- (CFStringRef)colorSpaceName { return _colorSpaceName; }
- (void)setColorSpaceName:(CFStringRef)name
{
    if (name)
        CFRetain(name);
    if (_colorSpaceName)
        CFRelease(_colorSpaceName);
    _colorSpaceName = name;
}

- (NSString *)streamName { return _streamName; }
- (void)setStreamName:(NSString *)name
{
    [_streamName autorelease];
    _streamName = [name copy];
}

- (NSString *)microphoneCaptureDeviceID { return _microphoneID; }
- (void)setMicrophoneCaptureDeviceID:(NSString *)deviceID
{
    [_microphoneID autorelease];
    _microphoneID = [deviceID copy];
}

- (id)copyWithZone:(NSZone *)zone
{
    SCStreamConfiguration *c = [[SCStreamConfiguration alloc] init];
    c->_width = _width, c->_height = _height, c->_minimumFrameInterval = _minimumFrameInterval;
    c->_pixelFormat = _pixelFormat, c->_scalesToFit = _scalesToFit, c->_preservesAspectRatio = _preservesAspectRatio;
    c->_showsCursor = _showsCursor, c->_sourceRect = _sourceRect, c->_destinationRect = _destinationRect;
    c->_queueDepth = _queueDepth, c->_ignoreShadowsDisplay = _ignoreShadowsDisplay;
    c->_ignoreShadowsSingleWindow = _ignoreShadowsSingleWindow, c->_shouldBeOpaque = _shouldBeOpaque;
    c->_capturesAudio = _capturesAudio, c->_captureMicrophone = _captureMicrophone;
    c->_captureDynamicRange = _captureDynamicRange;
    c->_showMouseClicks = _showMouseClicks, c->_sampleRate = _sampleRate, c->_channelCount = _channelCount;
    c->_excludesCurrentProcessAudio = _excludesCurrentProcessAudio, c->_captureResolution = _captureResolution;
    c->_capturesShadowsOnly = _capturesShadowsOnly, c->_ignoreGlobalClipDisplay = _ignoreGlobalClipDisplay;
    c->_ignoreGlobalClipSingleWindow = _ignoreGlobalClipSingleWindow, c->_includeChildWindows = _includeChildWindows;
    c->_presenterOverlayPrivacyAlertSetting = _presenterOverlayPrivacyAlertSetting;
    [c setMicrophoneCaptureDeviceID:_microphoneID];
    [c setBackgroundColor:_background];
    [c setColorMatrix:_colorMatrix];
    [c setColorSpaceName:_colorSpaceName];
    [c setStreamName:_streamName];
    return c;
}

@end

#pragma mark - Streams

@interface _SCOutput : NSObject {
@public
    id<SCStreamOutput> output; /* retained, as Apple's */
    SCStreamOutputType type;
    dispatch_queue_t queue;
}
@end

@implementation _SCOutput
- (void)dealloc
{
    [output release];
    dispatch_release(queue);
    [super dealloc];
}
@end

@implementation SCStream {
    SCContentFilter *_filter;
    SCStreamConfiguration *_config;
    id<SCStreamDelegate> _delegate; /* not retained */
    NSMutableArray *_outputs;
    dispatch_queue_t _queue;
    dispatch_source_t _timer;
    NSData *_last;
    CMSampleBufferRef _shown;       /* the last frame handed out */
    SCRecordingOutput *_recording;
    SCRecordingOutput *_ending;     /* one that is over, but for the sound that is on its way */
    CMTime _end;
    void (^_afterwards)(void);      /* what waits for that */
    dispatch_source_t _sound;
    CMTime _soundStart;
    int64_t _soundFrames;
    SCFinchSound *_heard;
    NSMutableData *_pending; /* heard, and not yet enough for a buffer */
    BOOL _running;
}

- (instancetype)initWithFilter:(SCContentFilter *)contentFilter configuration:(SCStreamConfiguration *)streamConfig
                      delegate:(id<SCStreamDelegate>)delegate
{
    if ((self = [super init])) {
        _filter = [contentFilter retain];
        _config = [streamConfig copy];
        _delegate = delegate;
        _outputs = [[NSMutableArray alloc] init];
        _queue = dispatch_queue_create("com.apple.ScreenCaptureKit.stream", DISPATCH_QUEUE_SERIAL);
    }
    return self;
}

- (void)dealloc
{
    if (_timer) {
        dispatch_source_cancel(_timer);
        dispatch_release(_timer);
    }
    if (_sound) {
        dispatch_source_cancel(_sound);
        dispatch_release(_sound);
    }
    [_heard invalidate];
    [_heard release];
    [_pending release];
    dispatch_release(_queue);
    if (_shown)
        CFRelease(_shown);
    [_recording release];
    [_ending release];
    [_afterwards release];
    [_filter release];
    [_config release];
    [_outputs release];
    [_last release];
    [super dealloc];
}

- (CMClockRef)synchronizationClock { return CMClockGetHostTimeClock(); }

- (BOOL)addStreamOutput:(id<SCStreamOutput>)output type:(SCStreamOutputType)type sampleHandlerQueue:(dispatch_queue_t)queue
                  error:(NSError **)error
{
    _SCOutput *o = [[[_SCOutput alloc] init] autorelease];
    o->output = [output retain];
    o->type = type;
    o->queue = queue ?: dispatch_get_global_queue(QOS_CLASS_USER_INTERACTIVE, 0);
    dispatch_retain(o->queue);
    @synchronized(self) {
        [_outputs addObject:o];
    }
    return YES;
}

- (BOOL)removeStreamOutput:(id<SCStreamOutput>)output type:(SCStreamOutputType)type error:(NSError **)error
{
    @synchronized(self) {
        for (_SCOutput *o in [[_outputs copy] autorelease])
            if (o->output == output && o->type == type) {
                [_outputs removeObject:o];
                return YES;
            }
    }
    if (error)
        *error = SCFinchError(SCStreamErrorRemovingStream, @"The stream output was not added");
    return NO;
}

- (void)updateContentFilter:(SCContentFilter *)contentFilter completionHandler:(void (^)(NSError *))completionHandler
{
    void (^done)(NSError *) = [[completionHandler copy] autorelease];
    dispatch_async(_queue, ^{
        [_filter autorelease];
        _filter = [contentFilter retain];
        [_last release];
        _last = nil;
        if (_heard) {
            BOOL allBut;
            NSArray *programs = [self _finchHeardPrograms:&allBut];
            [_heard setPrograms:programs allBut:allBut];
        }
        if (done)
            dispatch_async(SCFinchQueue(), ^{
                done(nil);
            });
    });
}

- (void)updateConfiguration:(SCStreamConfiguration *)streamConfig completionHandler:(void (^)(NSError *))completionHandler
{
    SCStreamConfiguration *copy = [[streamConfig copy] autorelease];
    void (^done)(NSError *) = [[completionHandler copy] autorelease];
    dispatch_async(_queue, ^{
        [self _finchEndRecordingThen:^{
            [_config autorelease];
            _config = [copy retain];
            [_last release];
            _last = nil;
            NSError *error = nil;
            if (_running) {
                [self _finchSetTimer];
                [self _finchStopSound];
                error = [self _finchStartSound];
            }
            if (done)
                dispatch_async(SCFinchQueue(), ^{
                    done(error);
                });
        }];
    });
}

- (void)_finchSetTimer
{
    CMTime t = _config.minimumFrameInterval;
    double interval = CMTIME_IS_VALID(t) && CMTimeGetSeconds(t) > 0 ? CMTimeGetSeconds(t) : 1.0 / 60;
    interval = MAX(interval, 1.0 / 60);
    dispatch_source_set_timer(_timer, dispatch_time(DISPATCH_TIME_NOW, 0), (uint64_t)(interval * NSEC_PER_SEC),
                              (uint64_t)(interval * NSEC_PER_SEC / 10));
}

static NSDictionary *
rect_dict(CGRect r)
{
    return [(NSDictionary *)CGRectCreateDictionaryRepresentation(r) autorelease];
}

/* One frame: captured, compared with the last, made into a sample buffer and handed out. */
- (void)_finchFrame
{
    SCStreamConfiguration *c = _config;
    BOOL single = [_filter style] == SCShareableContentStyleWindow && [[_filter includedWindows] count] == 1 &&
                  [[_filter includedDisplays] count] == 0;
    BOOL shadows = single ? !c.ignoreShadowsSingleWindow : !c.ignoreShadowsDisplay;
    CGImageRef image = [_filter _finchCopyImageOfRect:CGRectNull cursor:c.showsCursor shadows:shadows];
    if (!image)
        return;
    CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(image));
    BOOL same = _last && data && [(NSData *)data isEqualToData:_last];
    if (!same) {
        [_last release];
        _last = [(NSData *)data copy];
    }
    if (data)
        CFRelease(data);
    if (same) {
        CGImageRelease(image);
        return;
    }
    CGFloat scale = [_filter pointPixelScale];
    CGRect content = CGRectZero;
    CVPixelBufferRef pb = SCFinchPixelBuffer(image, scale, c.pixelFormat, c.width, c.height, c.sourceRect, c.destinationRect,
                                             c.scalesToFit, c.preservesAspectRatio, c.backgroundColor, SCFinchSpaceName(c), c.colorMatrix, &content);
    CGImageRelease(image);
    if (!pb)
        return;
    CMVideoFormatDescriptionRef fd = NULL;
    CMVideoFormatDescriptionCreateForImageBuffer(NULL, pb, &fd);
    CMTime now = CMClockGetTime(CMClockGetHostTimeClock());
    CMSampleTimingInfo timing = {c.minimumFrameInterval, now, kCMTimeInvalid};
    CMSampleBufferRef sb = NULL;
    CMSampleBufferCreateReadyWithImageBuffer(NULL, pb, fd, &timing, &sb);
    if (fd)
        CFRelease(fd);
    CVPixelBufferRelease(pb);
    if (!sb)
        return;
    CFArrayRef atts = CMSampleBufferGetSampleAttachmentsArray(sb, true);
    if (atts && CFArrayGetCount(atts)) {
        CFMutableDictionaryRef d = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(atts, 0);
        CGRect screen = [_filter _finchScreenRect];
        double contentScale = scale > 0 && screen.size.width > 0 ? content.size.width / (screen.size.width * scale) : 1;
        CFDictionarySetValue(d, (CFStringRef)SCStreamFrameInfoStatus, (CFTypeRef)(@(SCFrameStatusComplete)));
        CFDictionarySetValue(d, (CFStringRef)SCStreamFrameInfoDisplayTime, (CFTypeRef)(@(mach_absolute_time())));
        CFDictionarySetValue(d, (CFStringRef)SCStreamFrameInfoScaleFactor, (CFTypeRef)(@(scale)));
        CFDictionarySetValue(d, (CFStringRef)SCStreamFrameInfoContentScale, (CFTypeRef)(@(contentScale)));
        CFDictionarySetValue(d, (CFStringRef)SCStreamFrameInfoContentRect, (CFTypeRef)(rect_dict(CGRectMake(content.origin.x / scale, content.origin.y / scale,
                                                               content.size.width / scale, content.size.height / scale))));
        CFDictionarySetValue(d, (CFStringRef)SCStreamFrameInfoBoundingRect, (CFTypeRef)(rect_dict(CGRectMake(0, 0, screen.size.width, screen.size.height))));
        CFDictionarySetValue(d, (CFStringRef)SCStreamFrameInfoScreenRect, (CFTypeRef)(rect_dict(screen)));
        CFDictionarySetValue(d, (CFStringRef)SCStreamFrameInfoDirtyRects, (CFTypeRef)(@[ rect_dict(CGRectMake(0, 0, c.width, c.height)) ]));
    }
    [self _finchHandOut:sb ofType:SCStreamOutputTypeScreen];
    if (_shown)
        CFRelease(_shown);
    _shown = sb;
}

- (void)_finchHandOut:(CMSampleBufferRef)sb ofType:(SCStreamOutputType)type
{
    [_recording _finchAppend:sb ofType:type with:_config];
    if (type == SCStreamOutputTypeAudio)
        [_ending _finchAppend:sb ofType:type with:_config];
    if (!_running)
        return;
    NSArray *outputs;
    @synchronized(self) {
        outputs = [[_outputs copy] autorelease];
    }
    for (_SCOutput *o in outputs) {
        if (o->type != type || ![o->output respondsToSelector:@selector(stream:didOutputSampleBuffer:ofType:)])
            continue;
        CFRetain(sb);
        [self retain];
        id<SCStreamOutput> out = [o->output retain];
        dispatch_async(o->queue, ^{
            [out stream:self didOutputSampleBuffer:sb ofType:type];
            CFRelease(sb);
            [out release];
            [self release];
        });
    }
}

#pragma mark Sound

enum { kSoundFrames = 960 };

/* Hands out a buffer of sound: interleaved frames, or NULL for silence. */
- (BOOL)_finchSoundBuffer:(const float *)frames
{
    int32_t rate = (int32_t)_config.sampleRate;
    UInt32 channels = (UInt32)_config.channelCount;
    AudioStreamBasicDescription a = {rate, kAudioFormatLinearPCM,
                                     kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked | kAudioFormatFlagIsNonInterleaved, 4, 1, 4, channels, 32, 0};
    CMAudioFormatDescriptionRef fd = NULL;
    CMBlockBufferRef block = NULL;
    CMSampleBufferRef sb = NULL;
    size_t size = (size_t)channels * kSoundFrames * 4;
    float apart[2 * kSoundFrames] = {0};
    for (UInt32 c = 0; frames && c < channels; c++)
        for (UInt32 i = 0; i < kSoundFrames; i++)
            apart[c * kSoundFrames + i] = frames[i * channels + c];
    CMAudioFormatDescriptionCreate(NULL, &a, 0, NULL, 0, NULL, NULL, &fd);
    CMBlockBufferCreateWithMemoryBlock(NULL, NULL, size, NULL, NULL, 0, size, kCMBlockBufferAssureMemoryNowFlag, &block);
    if (block)
        CMBlockBufferReplaceDataBytes(apart, block, 0, size);
    if (block && fd)
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, block, fd, kSoundFrames,
                                                             CMTimeAdd(_soundStart, CMTimeMake(_soundFrames, rate)), NULL, &sb);
    if (block)
        CFRelease(block);
    if (fd)
        CFRelease(fd);
    if (!sb)
        return NO;
    _soundFrames += kSoundFrames;
    [self _finchHandOut:sb ofType:SCStreamOutputTypeAudio];
    CFRelease(sb);
    return YES;
}

/* The buffers due by a time where there is no device: silence. */
- (void)_finchSoundUntil:(CMTime)time
{
    int32_t rate = (int32_t)_config.sampleRate;
    CMTime now = CMTimeSubtract(time, _soundStart);
    while (CMTimeCompare(CMTimeMake(_soundFrames + kSoundFrames, rate), now) <= 0)
        if (![self _finchSoundBuffer:NULL])
            return;
}

/* What has been heard, from a host time on. */
- (void)_finchHeard:(const float *)frames count:(UInt32)count at:(uint64_t)host
{
    size_t each = _config.channelCount * 4;
    CMTime at = CMClockMakeHostTimeFromSystemUnits(host);
    double behind = CMTimeGetSeconds(CMTimeSubtract(at, CMTimeAdd(_soundStart,
        CMTimeMake(_soundFrames + (int64_t)(_pending.length / each), (int32_t)_config.sampleRate))));
    if (!CMTIME_IS_VALID(_soundStart) || fabs(behind) > 60) {
        _soundStart = at;
        _soundFrames = 0;
        _pending.length = 0;
    } else if (behind > 0.05) { /* (another device took over: time goes on, and none is heard twice) */
        [_pending increaseLengthBy:(NSUInteger)(behind * _config.sampleRate) * each];
    } else if (behind < -0.05) {
        UInt32 twice = MIN(count, (UInt32)(-behind * _config.sampleRate));
        frames += twice * _config.channelCount;
        count -= twice;
    }
    [_pending appendBytes:frames length:count * each];
    [self _finchGiveWholeBuffers];
    if (_ending && CMTimeCompare([self _finchSoundReached], _end) >= 0)
        [self _finchEndNow];
}

- (CMTime)_finchSoundReached { return CMTimeAdd(_soundStart, CMTimeMake(_soundFrames, (int32_t)_config.sampleRate)); }

- (void)_finchGiveWholeBuffers
{
    size_t each = _config.channelCount * 4;
    size_t whole = kSoundFrames * each, done = 0;
    for (; done + whole <= _pending.length; done += whole)
        [self _finchSoundBuffer:(const float *)((const char *)_pending.bytes + done)];
    [_pending replaceBytesInRange:NSMakeRange(0, done) withBytes:NULL length:0];
}

/* The programs a stream hears, or (allBut) those it doesn't. */
- (NSArray *)_finchHeardPrograms:(BOOL *)allBut
{
    NSArray *programs = [_filter _finchPrograms:allBut];
    if (!_config.excludesCurrentProcessAudio)
        return programs;
    NSMutableArray *others = [[programs mutableCopy] autorelease];
    NSNumber *us = @(getpid());
    [others removeObject:us];
    if (*allBut)
        [others addObject:us];
    return others;
}

- (NSError *)_finchStartSound
{
    if (_config.captureMicrophone)
        return SCFinchError(SCStreamErrorFailedToStartMicrophoneCapture, @"There is no microphone");
    if (!_config.capturesAudio)
        return nil;
    NSInteger rate = _config.sampleRate;
    if ((rate != 8000 && rate != 16000 && rate != 24000 && rate != 48000) || _config.channelCount < 1 || _config.channelCount > 2)
        return SCFinchError(SCStreamErrorInvalidParameter, @"The sound's sample rate or channel count is not one that's captured");
    BOOL allBut;
    NSArray *programs = [self _finchHeardPrograms:&allBut];
    _soundStart = kCMTimeInvalid;
    _soundFrames = 0;
    [_pending release];
    _pending = [[NSMutableData alloc] init];
    __block SCStream *stream = self;
    _heard = [[SCFinchSound alloc] initWithPrograms:programs allBut:allBut rate:rate channels:(UInt32)_config.channelCount
                                              queue:_queue handler:^(const float *frames, UInt32 count, uint64_t host) {
                                                  [stream _finchHeard:frames count:count at:host];
                                              }];
    if (_heard)
        return nil;
    _soundStart = CMClockGetTime(CMClockGetHostTimeClock());
    _sound = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
    dispatch_source_set_event_handler(_sound, ^{
        @autoreleasepool {
            [self _finchSoundUntil:CMClockGetTime(CMClockGetHostTimeClock())];
        }
    });
    uint64_t each = (uint64_t)kSoundFrames * NSEC_PER_SEC / (uint64_t)rate;
    dispatch_source_set_timer(_sound, dispatch_time(DISPATCH_TIME_NOW, (int64_t)each), each, each / 10);
    dispatch_resume(_sound);
    return nil;
}

- (void)_finchStopSound
{
    [_heard invalidate];
    [_heard release];
    _heard = nil;
    if (!_sound)
        return;
    dispatch_source_cancel(_sound);
    dispatch_release(_sound);
    _sound = NULL;
}

- (void)startCaptureWithCompletionHandler:(void (^)(NSError *))completionHandler
{
    void (^done)(NSError *) = [[completionHandler copy] autorelease];
    dispatch_async(_queue, ^{
        [self _finchEndNow];
        NSError *error = nil;
        OSType f = _config.pixelFormat;
        if (_running)
            error = SCFinchError(SCStreamErrorAttemptToStartStreamState, @"The stream is already running");
        else if (!CGPreflightScreenCaptureAccess())
            error = SCFinchError(SCStreamErrorUserDeclined, @"The user declined TCCs for application, window, display capture");
        else if (!SCFinchHasFormat(f))
            error = SCFinchError(SCStreamErrorInvalidParameter, @"The pixel format is not one Finch captures in");
        else if (!_config.width || !_config.height)
            error = SCFinchError(SCStreamErrorInvalidParameter, @"The output size is empty");
        else
            error = [self _finchStartSound];
        if (!error) {
            _running = YES;
            [_last release];
            _last = nil;
            _timer = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, _queue);
            dispatch_source_set_event_handler(_timer, ^{
                @autoreleasepool {
                    [self _finchFrame];
                }
            });
            [self _finchSetTimer];
            dispatch_resume(_timer);
        }
        if (done)
            dispatch_async(SCFinchQueue(), ^{
                done(error);
            });
    });
}

- (void)stopCaptureWithCompletionHandler:(void (^)(NSError *))completionHandler
{
    void (^done)(NSError *) = [[completionHandler copy] autorelease];
    dispatch_async(_queue, ^{
        NSError *error = nil;
        if (!_running) {
            error = SCFinchError(SCStreamErrorAttemptToStopStreamState, @"The stream is not running");
        } else {
            _running = NO;
            [self _finchEndRecordingThen:^{
                [self _finchStopSound];
            }];
            dispatch_source_cancel(_timer);
            dispatch_release(_timer);
            _timer = NULL;
        }
        if (done)
            dispatch_async(SCFinchQueue(), ^{
                done(error);
            });
    });
}

/* (a movie that has begun ends now, with the sound there is until now, however long that takes to write;
   one that never got a frame says so) */
- (void)_finchEndRecordingThen:(void (^)(void))afterwards
{
    CMTime now = CMClockGetTime(CMClockGetHostTimeClock());
    [self _finchEndNow];
    if (_sound)
        [self _finchSoundUntil:now];
    _ending = _recording;
    _recording = nil;
    _end = now;
    _afterwards = [afterwards copy];
    if (!_heard || !_ending) {
        [self _finchEndNow];
        return;
    }
    /* What was heard until now comes a little later, and much later from a system that can't keep up. (A device that is
       gone gives nothing more.) */
    SCRecordingOutput *ending = _ending;
    dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 5 * NSEC_PER_SEC), _queue, ^{
        if (_ending == ending)
            [self _finchEndNow];
    });
}

- (void)_finchEndNow
{
    SCRecordingOutput *ending = _ending;
    void (^afterwards)(void) = _afterwards;
    if (_heard && ending && CMTIME_IS_VALID(_soundStart) && CMTimeCompare([self _finchSoundReached], _end) < 0) {
        [_pending increaseLengthBy:(NSUInteger)(CMTimeGetSeconds(CMTimeSubtract(_end, [self _finchSoundReached])) * _config.sampleRate + kSoundFrames) * _config.channelCount * 4];
        [self _finchGiveWholeBuffers];
    }
    _ending = nil;
    _afterwards = nil;
    [ending _finchEndAt:_end];
    [ending release];
    if (afterwards)
        afterwards();
    [afterwards release];
}

- (BOOL)addRecordingOutput:(SCRecordingOutput *)recordingOutput error:(NSError **)error
{
    __block NSError *failed = nil;
    dispatch_sync(_queue, ^{
        if (!recordingOutput)
            failed = [SCFinchError(SCStreamErrorInvalidParameter, @"There is no recording output") retain];
        else if (_recording)
            failed = [SCFinchError(SCStreamErrorInvalidParameter, @"The stream has a recording output already") retain];
        else
            failed = [[recordingOutput _finchErrorFor:_config] retain];
        if (failed)
            return;
        _recording = [recordingOutput retain];
        /* (a screen that doesn't change has no new frame to begin with: the last one, now) */
        if (_running && _shown) {
            CMSampleTimingInfo timing = {_config.minimumFrameInterval, CMClockGetTime(CMClockGetHostTimeClock()), kCMTimeInvalid};
            CMSampleBufferRef again = NULL;
            CMSampleBufferCreateCopyWithNewTiming(NULL, _shown, 1, &timing, &again);
            if (again) {
                [_recording _finchAppend:again ofType:SCStreamOutputTypeScreen with:_config];
                CFRelease(again);
            }
        }
    });
    if (error)
        *error = failed;
    [failed autorelease];
    return !failed;
}

- (BOOL)removeRecordingOutput:(SCRecordingOutput *)recordingOutput error:(NSError **)error
{
    __block BOOL found = NO;
    dispatch_sync(_queue, ^{
        found = recordingOutput && recordingOutput == _recording;
        if (found)
            [self _finchEndRecordingThen:nil];
    });
    if (!found && error)
        *error = SCFinchError(SCStreamErrorInvalidParameter, @"The recording output was not added");
    return found;
}

@end
