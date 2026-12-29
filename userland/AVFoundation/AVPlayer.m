/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Playback: AVPlayerItem, AVPlayerItemTrack, AVPlayer, AVQueuePlayer, AVPlayerLooper,
 * AVPlayerItemVideoOutput and AVPlayerLayer. A player's clock is the host time clock; a
 * main-thread timer at 60 Hz moves the current item, runs time observers and stops at
 * the end. Frames are decoded from the asset (AVFTimeline.m) when asked for, through the
 * item's video composition when it has one.
 * Sound is played by an audio queue from the moment that clock starts (AVFPlayerSound.m), at
 * rates from half to double; faster or slower is silent. As Apple's (macOS 26.4,
 * avplayer-test.m):
 *   - An item's duration is indefinite and its status unknown until its asset has
 *     loaded (asynchronously); then it's ready (a player becomes ready with it) or failed
 *     with the asset's error. The player is ready either way.
 *   - Playing goes waiting, then playing (timeControlStatus, observable); at the end the
 *     item's time is its duration, AVPlayerItemDidPlayToEndTimeNotification is posted
 *     once, and by default the player pauses.
 *   - A seek ends at the time asked for (with zero tolerance, or none given) and calls
 *     its completion with YES; seeking to zero gives kCMTimeZero.
 *   - A video output has a frame once the item's time has moved (a seek or playing).
 *   - A layer fits the presentation size into its bounds by its gravity (aspect by
 *     default); an empty layer's video rect is empty.
 */
#import "AVFPlayerSound.h"
#import "AVFTimeline.h"
#import "AVFPlaybackLog.h"
#import "AVFInterstitials.h"

/* (the initialisers chain as Apple's headers allow, not as they mark them) */
#pragma clang diagnostic ignored "-Wobjc-designated-initializers"
#import <CoreVideo/CoreVideo.h>
#import <objc/message.h>
#import <QuartzCore/QuartzCore.h>
#import <AVFoundation/AVPlayerMediaSelectionCriteria.h>
#import <AVFoundation/AVMediaSelectionGroup.h>
#import <AVFoundation/AVPlayerItemProtectedContentAdditions.h>

@interface AVURLAsset (FinchPlayback)
- (AVFMovie *)_finchMovie;
- (NSError *)_finchError;
@end

/* (CoreMedia's, not in its header) */
OSStatus CMTimebaseCreateReadOnlyTimebase(CFAllocatorRef allocator, CMTimebaseRef timebase, CMTimebaseRef *readOnlyTimebaseOut);

@interface AVAssetTrack (FinchPlayback)
- (AVFTrack *)_finchTrack;
@end

@interface AVPlayerItem ()
- (void)_finchAttachPlayer:(AVPlayer *)player;
- (void)_finchDetachPlayer:(AVPlayer *)player;
- (void)_finchTimeJumped;
- (void)_finchSetTime:(CMTime)time;
/* The time is sought, and what is to be done when its outputs' delegates have heard of that. */
- (void)_finchJumpToTime:(CMTime)time then:(dispatch_block_t)then;
- (BOOL)_finchIsRunning;
/* Its timebase runs at a rate from a time, starting at a host time (seconds). */
- (void)_finchRunFrom:(CMTime)time atHost:(double)host rate:(double)rate;
- (CMTime)_finchPictureTimeAfter:(CMTime)time;
/* The frame on screen at a time (the last one past the end), and the time it started. */
- (CVPixelBufferRef)_finchCopyPictureAtTime:(CMTime)time shown:(CMTime *)shown CF_RETURNS_RETAINED;
@end

@interface AVPlayerItemMediaDataCollector (FinchAssociation)
- (AVPlayerItem *)_finchAttachedItem;
- (void)_finchSetAttachedItem:(AVPlayerItem *)item;
@end

@interface AVPlayerItemOutput ()
- (void)_finchItemTimeMoved;
- (void)_finchItemTimeWillJump;
@end

@interface AVPlayer (FinchMediaSelection)
- (void)_finchApplyMediaSelectionCriteriaToItem:(AVPlayerItem *)item characteristic:(AVMediaCharacteristic)characteristic;
@end

@interface AVMutableMediaSelection (FinchAutomaticSelection)
- (void)_finchSetOption:(AVMediaSelectionOption *)option inGroup:(AVMediaSelectionGroup *)group automatic:(BOOL)automatic;
@end

@interface AVMediaSelectionOption (FinchPlayback)
- (AVAssetTrack *)_finchTrack;
@end

@interface AVMediaSelectionGroup (FinchCustomMediaSelection)
- (AVCustomMediaSelectionScheme *)customMediaSelectionScheme;
@end

@implementation AVPlayerMediaSelectionCriteria {
    NSArray<NSString *> *_fpreferredLanguages;
    NSArray<AVMediaCharacteristic> *_fpreferredCharacteristics;
    NSArray<AVMediaCharacteristic> *_fprincipalCharacteristics;
}

- (instancetype)initWithPreferredLanguages:(NSArray<NSString *> *)languages preferredMediaCharacteristics:(NSArray<AVMediaCharacteristic> *)characteristics
{
    return [self initWithPrincipalMediaCharacteristics:nil preferredLanguages:languages preferredMediaCharacteristics:characteristics];
}

- (instancetype)initWithPrincipalMediaCharacteristics:(NSArray<AVMediaCharacteristic> *)principal preferredLanguages:(NSArray<NSString *> *)languages preferredMediaCharacteristics:(NSArray<AVMediaCharacteristic> *)characteristics
{
    if ((self = [super init])) {
        _fprincipalCharacteristics = [principal copy];
        _fpreferredLanguages = [languages copy];
        _fpreferredCharacteristics = [characteristics copy];
    }
    return self;
}

- (NSArray<NSString *> *)preferredLanguages { return _fpreferredLanguages; }
- (NSArray<AVMediaCharacteristic> *)preferredMediaCharacteristics { return _fpreferredCharacteristics; }
- (NSArray<AVMediaCharacteristic> *)principalMediaCharacteristics { return _fprincipalCharacteristics; }

@end

#pragma mark - Item tracks

@implementation AVPlayerItemTrack {
    AVAssetTrack *_fassetTrack;
    BOOL _fenabled;
}

- (instancetype)initWithFinchAssetTrack:(AVAssetTrack *)track
{
    if ((self = [super init])) {
        _fassetTrack = track;
        _fenabled = YES;
    }
    return self;
}

- (AVAssetTrack *)assetTrack { return _fassetTrack; }
- (BOOL)isEnabled { return _fenabled; }
- (void)setEnabled:(BOOL)enabled { _fenabled = enabled; }
- (float)currentVideoFrameRate { return _fassetTrack.nominalFrameRate; }

@end

#pragma mark - Items

@implementation AVPlayerItem {
    AVAsset *_fasset;
    AVPlayerItemStatus _fstatus;
    NSError *_ferror;
    NSArray *_ftracks;
    NSMutableArray *_foutputs;
    NSMutableArray *_fmediaDataCollectors;
    __weak AVPlayer *_fplayer;
    CMTime _ftime, _fforwardEnd, _freverseEnd;
    BOOL _floaded;
    AVContentAuthorizationStatus _fcontentAuthorizationStatus;
    AVAudioMix *_faudioMix;
    AVVideoComposition *_fvideoComposition;
    AVFCompositor *_fcompositor;
    AVFVideoTimeline *_ftimeline;
    AVMediaSelection *_fmediaSelection;
    NSArray<AVCustomMediaSelectionScheme *> *_fpreferredCustomSchemes;
    NSMutableDictionary<NSValue *, id> *_fselectedLanguages;
    NSMutableDictionary<NSValue *, id> *_fselectedPresentationSettings;
    NSTimeInterval _fbufferDuration;
    double _fpeakBitRate;
    CGSize _fmaxResolution;
    CMTimebaseRef _fclock, _ftimebase; /* the time played, and what others see of it */
    AVFPlaybackLog *_flog;
    double _fmade; /* host seconds */
    AVPlayerItemIntegratedTimeline *_fintegrated;
    NSArray<AVPlayerInterstitialEvent *> *_fschedule;
    BOOL _fignoresInterstitials;
}

- (void)dealloc
{
    if (_ftimebase) CFRelease(_ftimebase);
    if (_fclock) CFRelease(_fclock);
}

+ (instancetype)playerItemWithURL:(NSURL *)URL { return [[self alloc] initWithURL:URL]; }
+ (instancetype)playerItemWithAsset:(AVAsset *)asset { return [[self alloc] initWithAsset:asset]; }
+ (instancetype)playerItemWithAsset:(AVAsset *)asset automaticallyLoadedAssetKeys:(NSArray<NSString *> *)keys
{
    return [[self alloc] initWithAsset:asset automaticallyLoadedAssetKeys:keys];
}

- (instancetype)initWithURL:(NSURL *)URL { return [self initWithAsset:[AVURLAsset URLAssetWithURL:URL options:nil]]; }
- (instancetype)initWithAsset:(AVAsset *)asset { return [self initWithAsset:asset automaticallyLoadedAssetKeys:nil]; }

- (instancetype)initWithAsset:(AVAsset *)asset automaticallyLoadedAssetKeys:(NSArray<NSString *> *)keys
{
    if ((self = [super init])) {
        _fasset = asset;
        _flog = [[AVFPlaybackLog alloc] initWithItem:self];
        _fmade = CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()));
        _ftime = kCMTimeZero;
        _fforwardEnd = kCMTimeInvalid;
        _freverseEnd = kCMTimeInvalid;
        _foutputs = [NSMutableArray array];
        _fmediaDataCollectors = [NSMutableArray array];
        _ftracks = @[];
        _fpreferredCustomSchemes = @[];
        _fselectedLanguages = [NSMutableDictionary dictionary];
        _fselectedPresentationSettings = [NSMutableDictionary dictionary];
        if (CMTimebaseCreateWithSourceClock(NULL, CMClockGetHostTimeClock(), &_fclock) == noErr)
            CMTimebaseCreateReadOnlyTimebase(NULL, _fclock, &_ftimebase);
        __weak AVPlayerItem *weakSelf = self;
        [asset loadValuesAsynchronouslyForKeys:@[ @"tracks", @"duration", @"playable" ] completionHandler:^{
            dispatch_async(dispatch_get_main_queue(), ^{
                [weakSelf _finchAssetLoaded];
            });
        }];
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone { return [[AVPlayerItem alloc] initWithAsset:_fasset]; }
- (id)copy { return [self copyWithZone:nil]; }

- (void)_finchAssetLoaded
{
    NSError *e = nil;
    AVKeyValueStatus s = [_fasset statusOfValueForKey:@"tracks" error:&e];
    NSMutableArray *tracks = [NSMutableArray array];
    if (s == AVKeyValueStatusLoaded)
        for (AVAssetTrack *t in _fasset.tracks)
            [tracks addObject:[[AVPlayerItemTrack alloc] initWithFinchAssetTrack:t]];
    NSArray *follow = @[ @"hasEnabledAudio", @"hasEnabledVideo", @"loadedTimeRanges", @"seekableTimeRanges", @"canPlayFastForward", @"canPlayFastReverse",
                         @"playbackLikelyToKeepUp", @"playbackBufferFull" ];
    for (NSString *key in follow)
        [self willChangeValueForKey:key];
    [self willChangeValueForKey:@"tracks"];
    [self willChangeValueForKey:@"duration"];
    [self willChangeValueForKey:@"presentationSize"];
    _ftracks = tracks;
    if (!_fmediaSelection)
        _fmediaSelection = [_fasset.preferredMediaSelection mutableCopy];
    _floaded = YES;
    [self didChangeValueForKey:@"presentationSize"];
    [self didChangeValueForKey:@"duration"];
    [self didChangeValueForKey:@"tracks"];
    for (NSString *key in follow.reverseObjectEnumerator)
        [self didChangeValueForKey:key];
    [self willChangeValueForKey:@"status"];
    if (s == AVKeyValueStatusLoaded && _fasset.playable) {
        _fstatus = AVPlayerItemStatusReadyToPlay;
        [_flog readyAfter:CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock())) - _fmade];
    } else {
        _fstatus = AVPlayerItemStatusFailed;
        _ferror = e ?: AVFError(AVErrorUnknown, nil);
    }
    [self didChangeValueForKey:@"status"];
    [_fplayer performSelector:@selector(_finchItemLoaded:) withObject:self];
    if (_fstatus == AVPlayerItemStatusReadyToPlay) {
        [_fintegrated _finchLayOut];
        [self _finchTimeJumped];
    }
}

- (AVAsset *)asset { return _fasset; }
- (BOOL)isAuthorizationRequiredForPlayback { return _fasset.hasProtectedContent; }
- (BOOL)isApplicationAuthorizedForPlayback { return !_fasset.hasProtectedContent; }
- (BOOL)isContentAuthorizedForPlayback { return !_fasset.hasProtectedContent; }
- (AVContentAuthorizationStatus)contentAuthorizationRequestStatus { return _fcontentAuthorizationStatus; }

- (void)requestContentAuthorizationAsynchronouslyWithTimeoutInterval:(NSTimeInterval)timeoutInterval
                                                   completionHandler:(void (^)(void))handler
{
    /* Finch has no protected-content authorization service. */
    _fcontentAuthorizationStatus = AVContentAuthorizationNotAvailable;
    if (handler)
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), handler);
}

- (void)cancelContentAuthorizationRequest
{
}

- (AVPlayerItemStatus)status { return _fstatus; }
- (NSError *)error { return _ferror; }
/* (for WebKit) */
- (BOOL)_finchHasEnabled:(AVMediaType)type
{
    for (AVPlayerItemTrack *t in _ftracks)
        if (t.enabled && [t.assetTrack.mediaType isEqualToString:type])
            return YES;
    return NO;
}
- (BOOL)hasEnabledAudio { return [self _finchHasEnabled:AVMediaTypeAudio]; }
- (BOOL)hasEnabledVideo { return [self _finchHasEnabled:AVMediaTypeVideo]; }
/* (a live stream's; there are none) */
- (NSTimeInterval)seekableTimeRangesLastModifiedTime { return 0; }
- (NSTimeInterval)liveUpdateInterval { return 0; }
- (NSArray<AVPlayerItemTrack *> *)tracks { return _ftracks; }
- (NSArray<NSString *> *)automaticallyLoadedAssetKeys { return @[]; }
/* (known as soon as the asset knows it, before the item is ready) */
- (CMTime)duration
{
    return _fstatus != AVPlayerItemStatusFailed && [_fasset statusOfValueForKey:@"duration" error:NULL] == AVKeyValueStatusLoaded ? _fasset.duration
                                                                                                                                 : kCMTimeIndefinite;
}

- (CGSize)presentationSize
{
    if (!_floaded)
        return CGSizeZero;
    for (AVPlayerItemTrack *t in _ftracks)
        if ([t.assetTrack.mediaType isEqualToString:AVMediaTypeVideo]) {
            CGSize s = CGSizeApplyAffineTransform(t.assetTrack.naturalSize, t.assetTrack.preferredTransform);
            return CGSizeMake(fabs(s.width), fabs(s.height));
        }
    return CGSizeZero;
}

- (CMTime)currentTime
{
    AVPlayer *p = _fplayer;
    if (p && p.currentItem == self)
        return p.currentTime;
    return _ftime;
}

- (NSDate *)currentDate { return nil; }
- (CMTime)_finchStoredTime { return _ftime; }
- (CMTimebaseRef)timebase { return _ftimebase; }
- (BOOL)_finchIsComposed { return _fcompositor != nil; } /* (AVPlayerVideoOutput.m) */
- (BOOL)_finchIsRunning { return _fclock && CMTimebaseGetRate(_fclock) != 0; }
- (void)_finchRunFrom:(CMTime)time atHost:(double)host rate:(double)rate
{
    [_flog runsAt:rate from:time];
    if (_fclock)
        CMTimebaseSetRateAndAnchorTime(_fclock, rate, time, CMTimeMakeWithSeconds(host, 1000000000));
}
- (void)_finchSetTime:(CMTime)time
{
    _ftime = time;
    if (_fclock && CMTimebaseGetRate(_fclock) == 0)
        CMTimebaseSetTime(_fclock, time);
    for (AVPlayerItemOutput *o in _foutputs)
        [o _finchItemTimeMoved];
}
- (void)_finchJumpToTime:(CMTime)time then:(dispatch_block_t)then
{
    if (CMTimeCompare(time, _ftime) != 0) {
        for (AVPlayerItemOutput *o in _foutputs)
            [o _finchItemTimeWillJump];
        [self _finchSetTime:time];
    }
    if (!then)
        return;
    dispatch_group_t told = dispatch_group_create();
    for (AVPlayerItemOutput *o in _foutputs) {
        dispatch_queue_t queue = [o isKindOfClass:AVPlayerItemVideoOutput.class] ? ((AVPlayerItemVideoOutput *)o).delegateQueue : nil;
        if (!queue)
            continue;
        dispatch_group_enter(told); /* (it is told of the jump, asks for more, and is told of that) */
        dispatch_async(queue, ^{
            dispatch_async(queue, ^{
                dispatch_group_leave(told);
            });
        });
    }
    dispatch_group_notify(told, dispatch_get_main_queue(), then);
}
- (AVPlayer *)_finchPlayer { return _fplayer; }
- (void)_finchAttachPlayer:(AVPlayer *)player
{
    _fplayer = player;
    [_fintegrated _finchPlayerChanged];
}
- (AVPlayerItemIntegratedTimeline *)integratedTimeline
{
    @synchronized(self) {
        if (!_fintegrated)
            _fintegrated = [[AVPlayerItemIntegratedTimeline alloc] _initWithFinchItem:self];
        return _fintegrated;
    }
}
- (NSArray<AVPlayerInterstitialEvent *> *)_finchSchedule { return _fschedule; }
- (void)_finchSetSchedule:(NSArray<AVPlayerInterstitialEvent *> *)schedule
{
    _fschedule = [schedule copy];
    [_fintegrated _finchLayOut];
}
- (BOOL)automaticallyHandlesInterstitialEvents { return !_fignoresInterstitials; }
- (void)setAutomaticallyHandlesInterstitialEvents:(BOOL)handles { _fignoresInterstitials = !handles; }
- (AVPlayerItem *)templatePlayerItem { return nil; } /* (no interstitial player plays any) */
- (NSString *)interstitialEventIdentifier { return nil; }
- (void)_finchTimeJumped /* (told when it can be played, too) */
{
    [_fintegrated _finchJumped];
    dispatch_async(dispatch_get_main_queue(), ^{
        [NSNotificationCenter.defaultCenter postNotificationName:AVPlayerItemTimeJumpedNotification object:self];
    });
}
- (void)_finchDetachPlayer:(AVPlayer *)player
{
    if (_fplayer != player) /* (another has it now) */
        return;
    _fplayer = nil;
    _fschedule = nil; /* (what the timeline shows stays) */
    [_fintegrated _finchPlayerChanged];
    [_flog left];
}

- (CMTime)forwardPlaybackEndTime { return _fforwardEnd; }
- (void)setForwardPlaybackEndTime:(CMTime)t { _fforwardEnd = t; }
- (CMTime)reversePlaybackEndTime { return _freverseEnd; }
- (void)setReversePlaybackEndTime:(CMTime)t { _freverseEnd = t; }
- (BOOL)canPlayFastForward { return _floaded; }
- (BOOL)canPlaySlowForward { return _floaded; }
- (BOOL)canPlayReverse { return _floaded; }
- (BOOL)canPlaySlowReverse { return _floaded; }
- (BOOL)canPlayFastReverse { return _floaded; }
- (BOOL)canStepForward { return _floaded; }
- (BOOL)canStepBackward { return _floaded; }
- (BOOL)isPlaybackLikelyToKeepUp { return _floaded && _ftracks.count && _fstatus != AVPlayerItemStatusFailed; }
- (BOOL)isPlaybackBufferFull { return _floaded && _ftracks.count && _fstatus != AVPlayerItemStatusFailed; }
- (BOOL)isPlaybackBufferEmpty { return NO; }
- (NSTimeInterval)preferredForwardBufferDuration { return _fbufferDuration; }
- (void)setPreferredForwardBufferDuration:(NSTimeInterval)d { _fbufferDuration = d; }
- (double)preferredPeakBitRate { return _fpeakBitRate; }
- (void)setPreferredPeakBitRate:(double)r { _fpeakBitRate = r; }
- (CGSize)preferredMaximumResolution { return _fmaxResolution; }
- (void)setPreferredMaximumResolution:(CGSize)s { _fmaxResolution = s; }
- (AVAudioMix *)audioMix { return _faudioMix; }
- (void)setAudioMix:(AVAudioMix *)mix { _faudioMix = mix; }
- (AVVideoComposition *)videoComposition { return _fvideoComposition; }
- (void)setVideoComposition:(AVVideoComposition *)c
{
    if (c.animationTool)
        [NSException raise:NSInvalidArgumentException
                    format:@"*** -[AVPlayerItem setVideoComposition:] AVVideoCompositions using AVVideoCompositionCoreAnimationTool cannot be "
                           @"used with AVPlayerItem. AVVideoCompositionCoreAnimationTool is for offline rendering only."];
    _fvideoComposition = [c copy];
    _fcompositor = c ? [[AVFCompositor alloc] initWithComposition:_fvideoComposition tracks:[_fasset tracksWithMediaType:AVMediaTypeVideo]] : nil;
}
- (id<AVVideoCompositing>)customVideoCompositor { return _fcompositor.customCompositor; }
- (BOOL)seekingWaitsForVideoCompositionRendering { return NO; }
- (void)setSeekingWaitsForVideoCompositionRendering:(BOOL)flag {}
- (AVAudioTimePitchAlgorithm)audioTimePitchAlgorithm { return AVAudioTimePitchAlgorithmTimeDomain; }
- (void)setAudioTimePitchAlgorithm:(AVAudioTimePitchAlgorithm)a {}
- (AVPlayerItemAccessLog *)accessLog { return [_flog accessLogAt:self.currentTime]; }
- (AVPlayerItemErrorLog *)errorLog { return nil; } /* (HTTP Live Streaming's) */
- (AVFPlaybackLog *)_finchLog { return _flog; }
- (void)_finchAddStream:(AVMetricEventStream *)stream { [_flog addStream:stream]; }
- (NSArray<AVMetadataItem *> *)externalMetadata { return @[]; }
- (void)setExternalMetadata:(NSArray<AVMetadataItem *> *)m {}
- (NSArray<AVTimedMetadataGroup *> *)navigationMarkerGroups { return @[]; }
- (void)setNavigationMarkerGroups:(NSArray<AVTimedMetadataGroup *> *)g {}

- (AVMediaSelection *)currentMediaSelection { return _fmediaSelection; }

- (AVMediaSelectionOption *)selectedMediaOptionInMediaSelectionGroup:(AVMediaSelectionGroup *)group
{
    return [_fmediaSelection selectedMediaOptionInMediaSelectionGroup:group];
}

- (void)selectMediaOption:(AVMediaSelectionOption *)option inMediaSelectionGroup:(AVMediaSelectionGroup *)group
{
    if (!group || !_fmediaSelection)
        return;
    [(AVMutableMediaSelection *)_fmediaSelection selectMediaOption:option inMediaSelectionGroup:group];
}

- (void)selectMediaOptionAutomaticallyInMediaSelectionGroup:(AVMediaSelectionGroup *)group
{
    if (!_fmediaSelection || !_fplayer.appliesMediaSelectionCriteriaAutomatically)
        return;
    for (AVMediaCharacteristic characteristic in @[AVMediaCharacteristicAudible, AVMediaCharacteristicLegible, AVMediaCharacteristicVisual]) {
        if ([self.asset mediaSelectionGroupForMediaCharacteristic:characteristic] == group) {
            [_fplayer _finchApplyMediaSelectionCriteriaToItem:self characteristic:characteristic];
            return;
        }
    }
}

- (NSArray<AVCustomMediaSelectionScheme *> *)preferredCustomMediaSelectionSchemes { return _fpreferredCustomSchemes; }
- (void)setPreferredCustomMediaSelectionSchemes:(NSArray<AVCustomMediaSelectionScheme *> *)schemes
{
    _fpreferredCustomSchemes = [schemes copy] ?: @[];
}

- (NSValue *)_finchKeyForSelectionGroup:(AVMediaSelectionGroup *)group
{
    return [NSValue valueWithNonretainedObject:group];
}

- (void)selectMediaPresentationLanguage:(NSString *)language forMediaSelectionGroup:(AVMediaSelectionGroup *)group
{
    AVCustomMediaSelectionScheme *scheme = group.customMediaSelectionScheme;
    if (!language || ![scheme.availableLanguages containsObject:language])
        return;
    NSValue *key = [self _finchKeyForSelectionGroup:group];
    _fselectedLanguages[key] = language;
    for (AVMediaSelectionOption *option in group.options) {
        if ([option.extendedLanguageTag caseInsensitiveCompare:language] == NSOrderedSame) {
            [self selectMediaOption:option inMediaSelectionGroup:group];
            break;
        }
    }
}

- (NSString *)selectedMediaPresentationLanguageForMediaSelectionGroup:(AVMediaSelectionGroup *)group
{
    return _fselectedLanguages[[self _finchKeyForSelectionGroup:group]];
}

- (void)selectMediaPresentationSetting:(AVMediaPresentationSetting *)setting forMediaSelectionGroup:(AVMediaSelectionGroup *)group
{
    AVCustomMediaSelectionScheme *scheme = group.customMediaSelectionScheme;
    BOOL offered = NO;
    for (AVMediaPresentationSelector *selector in scheme.selectors)
        if ([selector.settings containsObject:setting]) { offered = YES; break; }
    if (!offered)
        return;
    NSValue *key = [self _finchKeyForSelectionGroup:group];
    NSMutableDictionary *selected = _fselectedPresentationSettings[key];
    if (!selected) {
        selected = [NSMutableDictionary dictionary];
        _fselectedPresentationSettings[key] = selected;
    }
    for (AVMediaPresentationSelector *selector in scheme.selectors)
        if ([selector.settings containsObject:setting]) { selected[selector] = setting; break; }
    for (AVMediaSelectionOption *option in group.options) {
        if ([option hasMediaCharacteristic:setting.mediaCharacteristic]) {
            [self selectMediaOption:option inMediaSelectionGroup:group];
            break;
        }
    }
}

- (NSDictionary<AVMediaPresentationSelector *,id> *)selectedMediaPresentationSettingsForMediaSelectionGroup:(AVMediaSelectionGroup *)group
{
    return [_fselectedPresentationSettings[[self _finchKeyForSelectionGroup:group]] copy] ?: @{};
}

- (NSDictionary<AVMediaPresentationSelector *,id> *)effectiveMediaPresentationSettingsForMediaSelectionGroup:(AVMediaSelectionGroup *)group
{
    NSMutableDictionary *effective = [NSMutableDictionary dictionary];
    AVMediaSelectionOption *selected = [_fmediaSelection selectedMediaOptionInMediaSelectionGroup:group];
    NSDictionary *choices = _fselectedPresentationSettings[[self _finchKeyForSelectionGroup:group]];
    for (AVMediaPresentationSelector *selector in group.customMediaSelectionScheme.selectors) {
        AVMediaPresentationSetting *setting = choices[selector];
        effective[selector] = setting && [selected hasMediaCharacteristic:setting.mediaCharacteristic] ? setting : NSNull.null;
    }
    return effective;
}

- (NSArray<NSValue *> *)loadedTimeRanges
{
    return _floaded ? @[ [NSValue valueWithCMTimeRange:CMTimeRangeMake(kCMTimeZero, _fasset.duration)] ] : @[];
}

- (NSArray<NSValue *> *)seekableTimeRanges
{
    return _floaded ? @[ [NSValue valueWithCMTimeRange:CMTimeRangeMake(kCMTimeZero, _fasset.duration)] ] : @[];
}

- (NSArray<AVPlayerItemOutput *> *)outputs { return [_foutputs copy]; }

- (NSArray<AVPlayerItemMediaDataCollector *> *)mediaDataCollectors { return [_fmediaDataCollectors copy]; }

- (void)addMediaDataCollector:(AVPlayerItemMediaDataCollector *)collector
{
    if (!collector)
        return;
    if ([_fmediaDataCollectors containsObject:collector] || [collector _finchAttachedItem])
        [NSException raise:NSInvalidArgumentException format:@"Cannot attach a collector that is already attached"];
    [collector _finchSetAttachedItem:self];
    [_fmediaDataCollectors addObject:collector];
}

- (void)removeMediaDataCollector:(AVPlayerItemMediaDataCollector *)collector
{
    if (collector && [_fmediaDataCollectors containsObject:collector]) {
        [collector _finchSetAttachedItem:nil];
        [_fmediaDataCollectors removeObjectIdenticalTo:collector];
    }
}

- (void)addOutput:(AVPlayerItemOutput *)output
{
    if (output && ![_foutputs containsObject:output]) {
        [_foutputs addObject:output];
        [output setValue:self forKey:@"_finchItem"];
        [output _finchItemTimeMoved]; /* (what it was asked for before it had an item) */
    }
}

- (void)removeOutput:(AVPlayerItemOutput *)output
{
    if ([_foutputs containsObject:output]) {
        [_foutputs removeObject:output];
        [output setValue:nil forKey:@"_finchItem"];
    }
}

- (void)seekToTime:(CMTime)time completionHandler:(void (^)(BOOL))completionHandler
{
    [self seekToTime:time toleranceBefore:kCMTimePositiveInfinity toleranceAfter:kCMTimePositiveInfinity completionHandler:completionHandler];
}

- (void)seekToTime:(CMTime)time toleranceBefore:(CMTime)before toleranceAfter:(CMTime)after completionHandler:(void (^)(BOOL))handler
{
    AVPlayer *p = _fplayer;
    if (p && p.currentItem == self) {
        [p seekToTime:time toleranceBefore:before toleranceAfter:after completionHandler:handler];
        return;
    }
    [self _finchJumpToTime:time then:handler ? ^{ handler(YES); } : nil];
}

- (void)seekToTime:(CMTime)time { [self seekToTime:time completionHandler:nil]; }
- (void)seekToTime:(CMTime)time toleranceBefore:(CMTime)before toleranceAfter:(CMTime)after
{
    [self seekToTime:time toleranceBefore:before toleranceAfter:after completionHandler:nil];
}
- (BOOL)seekToDate:(NSDate *)date { return NO; }
- (BOOL)seekToDate:(NSDate *)date completionHandler:(void (^)(BOOL))handler { return NO; }
- (void)cancelPendingSeeks {}

- (void)stepByCount:(NSInteger)stepCount
{
    AVAssetTrack *v = [_fasset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    float rate = v.nominalFrameRate;
    if (rate <= 0)
        return;
    CMTime step = CMTimeMultiplyByRatio(CMTimeMake(1, (int32_t)lroundf(rate * 600)), 600 * (int32_t)stepCount, 1);
    [self seekToTime:CMTimeAdd(self.currentTime, step) toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero completionHandler:nil];
}

/* (the layer asks on the main thread, and an output on whatever thread its owner likes) */
- (CVPixelBufferRef)_finchCopyPictureAtTime:(CMTime)time shown:(CMTime *)shown
{
    @synchronized(_foutputs) {
        return [self _finchPictureAtTime:time shown:shown];
    }
}

/* When the picture after the one on screen at a time comes up, or invalid. */
- (CMTime)_finchPictureTimeAfter:(CMTime)time
{
    AVAssetTrack *track = [_fasset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    if (!track)
        return kCMTimeInvalid;
    if (_fcompositor) {
        CMTime step = _fvideoComposition.frameDuration, next = CMTimeAdd(time, step);
        return CMTIME_IS_NUMERIC(step) && step.value > 0 && CMTimeCompare(next, CMTimeRangeGetEnd(track.timeRange)) < 0 ? next : kCMTimeInvalid;
    }
    @synchronized(_foutputs) {
        if (!_ftimeline)
            _ftimeline = [[AVFVideoTimeline alloc] initWithTrack:track attributes:@{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)}];
        return [_ftimeline timeAfter:time];
    }
}

- (CVPixelBufferRef)_finchPictureAtTime:(CMTime)time shown:(CMTime *)shown CF_RETURNS_RETAINED
{
    AVAssetTrack *track = [_fasset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    if (!track || CMTimeCompare(track.timeRange.duration, kCMTimeZero) <= 0)
        return NULL;
    time = AVFTimeInTrack(track, time);
    if (_fcompositor) {
        /* a frame every frameDuration */
        CMTime step = _fvideoComposition.frameDuration;
        if (CMTIME_IS_NUMERIC(step) && step.value > 0) {
            int64_t frames = CMTimeConvertScale(time, step.timescale, kCMTimeRoundingMethod_RoundTowardNegativeInfinity).value / step.value;
            time = CMTimeMake(frames * step.value, step.timescale);
        }
        *shown = time;
        return [_fcompositor copyFrameAtTime:time error:NULL];
    }
    if (!_ftimeline)
        _ftimeline = [[AVFVideoTimeline alloc] initWithTrack:track attributes:@{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)}];
    *shown = time;
    return [_ftimeline copyPictureAtTime:time shown:shown error:NULL];
}

@end

#pragma mark - Outputs

@implementation AVPlayerItemOutput {
@protected
    __weak AVPlayerItem *_fitem;
    BOOL _fsuppresses;
}
- (void)set_finchItem:(AVPlayerItem *)item { _fitem = item; }
- (AVPlayerItem *)_finchItem { return _fitem; }
- (void)_finchItemTimeMoved {}
- (void)_finchItemTimeWillJump {}
- (BOOL)suppressesPlayerRendering { return _fsuppresses; }
- (void)setSuppressesPlayerRendering:(BOOL)flag { _fsuppresses = flag; }
- (CMTime)itemTimeForHostTime:(CFTimeInterval)hostTimeInSeconds
{
    AVPlayerItem *i = _fitem;
    return i ? i.currentTime : kCMTimeInvalid;
}
- (CMTime)itemTimeForMachAbsoluteTime:(int64_t)machAbsoluteTime
{
    AVPlayerItem *i = _fitem;
    return i ? i.currentTime : kCMTimeInvalid;
}
- (CMTime)itemTimeForCVTimeStamp:(CVTimeStamp)timestamp
{
    AVPlayerItem *i = _fitem;
    return i ? i.currentTime : kCMTimeInvalid;
}
@end

@implementation AVPlayerItemVideoOutput {
    NSDictionary *_fattributes;
    BOOL _fmoved;
    CMTime _flast, _fseen;
    BOOL _fcopiedAny;
    CMTime _fearliest;           /* the next that -earliestAvailablePixelBufferItemTime gives, or invalid: the one on screen */
    BOOL _fwaiting;              /* the delegate is to hear of the next change */
    __weak id<AVPlayerItemOutputPullDelegate> _fdelegate;
    dispatch_queue_t _fdelegateQueue;
}

- (instancetype)initWithPixelBufferAttributes:(NSDictionary<NSString *, id> *)pixelBufferAttributes
{
    if ((self = [super init])) {
        _fattributes = [pixelBufferAttributes copy];
        _fseen = _fearliest = kCMTimeInvalid;
    }
    return self;
}

- (instancetype)initWithOutputSettings:(NSDictionary<NSString *, id> *)outputSettings
{
    return [self initWithPixelBufferAttributes:outputSettings];
}

- (void)_finchItemTimeMoved
{
    CMTime now = [_fitem _finchStoredTime];
    BOOL jumped = CMTIME_IS_VALID(_fseen) && (CMTimeCompare(now, _fseen) < 0 || CMTimeGetSeconds(CMTimeSubtract(now, _fseen)) > 1), waiting;
    @synchronized(self) {
        _fmoved = YES;
        _fseen = now;
        if (jumped)
            _fearliest = kCMTimeInvalid;
        waiting = _fwaiting;
        _fwaiting = NO;
    }
    if (jumped)
        [self _finchTell:@selector(outputSequenceWasFlushed:)];
    if (waiting)
        [self _finchTell:@selector(outputMediaDataWillChange:)];
}

- (void)_finchItemTimeWillJump
{
    @synchronized(self) {
        _fseen = kCMTimePositiveInfinity;
    }
}

- (void)_finchTell:(SEL)what
{
    id<AVPlayerItemOutputPullDelegate> d = _fdelegate;
    if ([d respondsToSelector:what])
        dispatch_async(_fdelegateQueue ?: dispatch_get_main_queue(), ^{
            ((void (*)(id, SEL, id))objc_msgSend)(d, what, self);
        });
}

/* (for WebKit) The time of the first picture that hasn't been copied: the one on screen, or while playing one
   that comes up within half a second; invalid when there is none. */
- (CMTime)earliestAvailablePixelBufferItemTime
{
    AVPlayerItem *item = _fitem;
    if (item.status != AVPlayerItemStatusReadyToPlay)
        return kCMTimeInvalid;
    CMTime now = item.currentTime, next;
    @synchronized(self) {
        next = _fearliest;
    }
    if (CMTIME_IS_VALID(next) && CMTimeCompare(next, now) < 0) { /* (those that were missed are over) */
        CMTime after = [item _finchPictureTimeAfter:next];
        if (CMTIME_IS_VALID(after) && CMTimeCompare(after, now) <= 0)
            next = kCMTimeInvalid;
    }
    if (!CMTIME_IS_VALID(next)) {
        CVPixelBufferRef picture = [item _finchCopyPictureAtTime:now shown:&next];
        if (!picture)
            return kCMTimeInvalid;
        CVPixelBufferRelease(picture);
        @synchronized(self) {
            _fearliest = next;
        }
    }
    double ahead = [item _finchIsRunning] ? 0.5 : 0;
    return CMTIME_IS_NUMERIC(next) && CMTimeGetSeconds(CMTimeSubtract(next, now)) <= ahead ? next : kCMTimeInvalid;
}

- (void)requestNotificationOfMediaDataChangeAsSoonAsPossible
{
    if (CMTIME_IS_VALID([self earliestAvailablePixelBufferItemTime]))
        [self _finchTell:@selector(outputMediaDataWillChange:)];
    else
        @synchronized(self) {
            _fwaiting = YES;
        }
}
- (id<AVPlayerItemOutputPullDelegate>)delegate { return _fdelegate; }
- (dispatch_queue_t)delegateQueue { return _fdelegateQueue; }
- (void)setDelegate:(id<AVPlayerItemOutputPullDelegate>)delegate queue:(dispatch_queue_t)queue
{
    _fdelegate = delegate;
    _fdelegateQueue = queue;
}
- (void)requestNotificationOfMediaDataChangeWithAdvanceInterval:(NSTimeInterval)interval
{
    id<AVPlayerItemOutputPullDelegate> d = _fdelegate;
    dispatch_queue_t q = _fdelegateQueue ?: dispatch_get_main_queue();
    if ([d respondsToSelector:@selector(outputMediaDataWillChange:)])
        dispatch_async(q, ^{
            [d outputMediaDataWillChange:self];
        });
}

- (BOOL)hasNewPixelBufferForItemTime:(CMTime)itemTime
{
    AVPlayerItem *item = _fitem;
    if (!item || !_fmoved)
        return NO;
    CMTime shown;
    CVPixelBufferRef picture = [item _finchCopyPictureAtTime:itemTime shown:&shown];
    if (!picture)
        return NO;
    CVPixelBufferRelease(picture);
    return !_fcopiedAny || CMTimeCompare(shown, _flast) != 0;
}

- (CVPixelBufferRef)copyPixelBufferForItemTime:(CMTime)itemTime itemTimeForDisplay:(CMTime *)outItemTimeForDisplay
{
    AVPlayerItem *item = _fitem;
    if (!item || !(_fmoved || CMTIME_IS_VALID(_fearliest)))
        return NULL;
    CMTime shown;
    CVPixelBufferRef picture = [item _finchCopyPictureAtTime:itemTime shown:&shown];
    if (!picture)
        return NULL;
    id format = _fattributes[(id)kCVPixelBufferPixelFormatTypeKey];
    if ([format isKindOfClass:NSArray.class])
        format = [format firstObject];
    CVPixelBufferRef pb = AVFCopyPixelBuffer(picture, format ? [format unsignedIntValue] : kCVPixelFormatType_32BGRA,
                                             [_fattributes[(id)kCVPixelBufferWidthKey] unsignedLongValue],
                                             [_fattributes[(id)kCVPixelBufferHeightKey] unsignedLongValue]);
    CVPixelBufferRelease(picture);
    if (!pb)
        return NULL;
    _flast = shown;
    _fcopiedAny = YES;
    BOOL expected;
    @synchronized(self) {
        expected = CMTIME_IS_VALID(_fearliest) && CMTimeCompare(shown, _fearliest) >= 0;
    }
    if (expected) {
        CMTime after = [item _finchPictureTimeAfter:shown];
        @synchronized(self) {
            _fearliest = CMTIME_IS_VALID(after) ? after : kCMTimePositiveInfinity;
        }
    }
    if (outItemTimeForDisplay)
        *outItemTimeForDisplay = itemTime;
    return pb;
}

@end

#pragma mark - Players

@interface AVFTimeObserver : NSObject {
@public
    CMTime interval;
    NSArray<NSValue *> *times;
    dispatch_queue_t queue;
    void (^periodic)(CMTime);
    void (^boundary)(void);
    double (^next)(double, BOOL); /* instead of an interval or times */
    double at; /* what was crossed up to here has been told */
}
@end
@implementation AVFTimeObserver
@end

@implementation AVPlayer {
@protected
    AVPlayerItem *_fitem;
    float _frate, _fvolume, _fdefaultRate;
    BOOL _fmuted, _fwaits, _fprevents;
    AVPlayerStatus _fstatus;
    AVPlayerTimeControlStatus _fcontrol;
    AVPlayerActionAtItemEnd _faction;
    BOOL _fappliesMediaSelectionCriteriaAutomatically;
    NSMutableDictionary<AVMediaCharacteristic, AVPlayerMediaSelectionCriteria *> *_fmediaSelectionCriteria;
    NSMutableArray<AVFTimeObserver *> *_fobservers;
    NSTimer *_ftimer;
    dispatch_source_t _fdue; /* for the observers' next time */
    CMTime _fanchorTime;   /* item time when the clock started */
    double _fanchorHost;   /* host seconds then */
    double _fstartHost;    /* when it was asked to start, or 0 */
    AVFPlayerSound *_fsound;
    NSString *_foutputDevice, *_fvideoRange;
    BOOL _fsuppressesSound;
    NSInteger _fconservation;
}

+ (BOOL)automaticallyNotifiesObserversOfRate { return NO; } /* (-setRate: tells them) */
+ (instancetype)playerWithURL:(NSURL *)URL { return [[self alloc] initWithURL:URL]; }
+ (instancetype)playerWithPlayerItem:(AVPlayerItem *)item { return [[self alloc] initWithPlayerItem:item]; }
- (instancetype)init { return [self initWithPlayerItem:nil]; }
- (instancetype)initWithURL:(NSURL *)URL { return [self initWithPlayerItem:[AVPlayerItem playerItemWithURL:URL]]; }

- (instancetype)initWithPlayerItem:(AVPlayerItem *)item
{
    if ((self = [super init])) {
        _fvolume = 1;
        _fdefaultRate = 1;
        _fwaits = YES;
        _fappliesMediaSelectionCriteriaAutomatically = YES;
        _fmediaSelectionCriteria = [NSMutableDictionary dictionary];
        _faction = AVPlayerActionAtItemEndPause;
        _fobservers = [NSMutableArray array];
        [self _finchSetItem:item];
    }
    return self;
}

- (void)dealloc
{
    [_ftimer invalidate];
    if (_fdue)
        dispatch_source_cancel(_fdue);
    [_fsound stop];
}

static double
host_seconds(void)
{
    return CMTimeGetSeconds(CMClockGetTime(CMClockGetHostTimeClock()));
}

- (void)_finchSetItem:(AVPlayerItem *)item
{
    if (_fitem != item)
        [_fitem _finchDetachPlayer:self];
    [self willChangeValueForKey:@"currentItem"];
    _fitem = item;
    [self didChangeValueForKey:@"currentItem"];
    [item _finchAttachPlayer:self];
    if (item._finchSchedule.count)
        AVFTellInterstitialMonitors(self);
    if (item && item.status != AVPlayerItemStatusUnknown)
        [self _finchItemLoaded:item];
}

- (void)_finchItemLoaded:(AVPlayerItem *)item
{
    if (item != _fitem)
        return;
    if (_fstatus == AVPlayerStatusUnknown) {
        [self willChangeValueForKey:@"status"];
        _fstatus = AVPlayerStatusReadyToPlay;
        [self didChangeValueForKey:@"status"];
    }
    if (_frate > 0 && item.status == AVPlayerItemStatusReadyToPlay)
        [self _finchStartClock];
    if (_fappliesMediaSelectionCriteriaAutomatically)
        for (AVMediaCharacteristic characteristic in item.asset.availableMediaCharacteristicsWithMediaSelectionOptions)
            [self _finchApplyMediaSelectionCriteriaToItem:item characteristic:characteristic];
}

- (AVPlayerStatus)status { return _fstatus; }
- (NSError *)error { return nil; }
- (AVPlayerItem *)currentItem { return _fitem; }
- (float)rate { return _frate; }
- (float)defaultRate { return _fdefaultRate; }
- (void)setDefaultRate:(float)r { _fdefaultRate = r; }
- (float)volume { return _fvolume; }
- (void)setVolume:(float)v
{
    _fvolume = v;
    _fsound.volume = _fmuted ? 0 : _fvolume;
}
- (BOOL)isMuted { return _fmuted; }
- (void)setMuted:(BOOL)m
{
    _fmuted = m;
    _fsound.volume = _fmuted ? 0 : _fvolume;
}
- (AVPlayerTimeControlStatus)timeControlStatus { return _fcontrol; }
- (AVPlayerWaitingReason)reasonForWaitingToPlay
{
    return _fcontrol != AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate ? nil : _fitem ? AVPlayerWaitingToMinimizeStallsReason : AVPlayerWaitingWithNoItemToPlayReason;
}
- (AVPlayerActionAtItemEnd)actionAtItemEnd { return _faction; }
- (void)setActionAtItemEnd:(AVPlayerActionAtItemEnd)a { _faction = a; }
- (BOOL)automaticallyWaitsToMinimizeStalling { return _fwaits; }
- (void)setAutomaticallyWaitsToMinimizeStalling:(BOOL)w { _fwaits = w; }
- (BOOL)preventsDisplaySleepDuringVideoPlayback { return _fprevents; }
- (void)setPreventsDisplaySleepDuringVideoPlayback:(BOOL)p { _fprevents = p; }
- (BOOL)isExternalPlaybackActive { return NO; }
- (BOOL)allowsExternalPlayback { return NO; }
- (void)setAllowsExternalPlayback:(BOOL)a {}
- (NSString *)audioOutputDeviceUniqueID { return _foutputDevice; }
- (void)setAudioOutputDeviceUniqueID:(NSString *)uid
{
    _foutputDevice = [uid copy];
    if (_fsound)
        [self _finchRestartSound];
}
- (BOOL)appliesMediaSelectionCriteriaAutomatically { return _fappliesMediaSelectionCriteriaAutomatically; }
- (void)setAppliesMediaSelectionCriteriaAutomatically:(BOOL)flag
{
    _fappliesMediaSelectionCriteriaAutomatically = flag;
}
+ (BOOL)eligibleForHDRPlayback { return NO; }
/* (for WebKit) Which range to play in: Finch plays the standard one whatever is asked for. */
- (NSString *)videoRangeOverride { return _fvideoRange; }
- (void)setVideoRangeOverride:(NSString *)range { _fvideoRange = [range copy]; }
/* (for WebKit) How much to let go of while paused: Finch has nothing buffered to let go of. */
- (NSInteger)resourceConservationLevelWhilePaused { return _fconservation; }
- (void)setResourceConservationLevelWhilePaused:(NSInteger)level { _fconservation = level; }
/* Nothing is played, or decoded, of the sound: unlike a volume of zero. */
- (BOOL)_suppressesAudioRendering { return _fsuppressesSound; }
- (void)_setSuppressesAudioRendering:(BOOL)suppresses
{
    if (suppresses == _fsuppressesSound)
        return;
    _fsuppressesSound = suppresses;
    if (_ftimer)
        [self _finchRestartSound];
}
/* (for WebKit) The best range to play for displays: standard, as Finch plays no other; nil without displays. */
+ (NSString *)preferredVideoRangeForDisplays:(NSArray<NSNumber *> *)displays { return displays.count ? AVVideoRangeSDR : nil; }

- (void)setMediaSelectionCriteria:(AVPlayerMediaSelectionCriteria *)criteria forMediaCharacteristic:(AVMediaCharacteristic)characteristic
{
    if (criteria)
        _fmediaSelectionCriteria[characteristic] = criteria;
    else
        [_fmediaSelectionCriteria removeObjectForKey:characteristic];
    if (self.appliesMediaSelectionCriteriaAutomatically && _fitem)
        [self _finchApplyMediaSelectionCriteriaToItem:_fitem characteristic:characteristic];
}

- (AVPlayerMediaSelectionCriteria *)mediaSelectionCriteriaForMediaCharacteristic:(AVMediaCharacteristic)characteristic
{
    return _fmediaSelectionCriteria[characteristic];
}

- (void)_finchApplyMediaSelectionCriteriaToItem:(AVPlayerItem *)item characteristic:(AVMediaCharacteristic)characteristic
{
    if (!_fappliesMediaSelectionCriteriaAutomatically || !item.currentMediaSelection)
        return;
    AVMediaSelectionGroup *group = [item.asset mediaSelectionGroupForMediaCharacteristic:characteristic];
    if (!group || !group.options.count)
        return;
    AVPlayerMediaSelectionCriteria *criteria = _fmediaSelectionCriteria[characteristic];
    AVMediaSelectionOption *best = nil;
    NSArray *options = group.options;
    if (criteria.principalMediaCharacteristics.count) {
        for (AVMediaSelectionOption *option in options) {
            BOOL matches = YES;
            for (AVMediaCharacteristic required in criteria.principalMediaCharacteristics)
                if (![option hasMediaCharacteristic:required]) { matches = NO; break; }
            if (matches) { best = option; break; }
        }
    }
    if (!best && criteria.preferredLanguages.count) {
        NSArray *ranked = [AVMediaSelectionGroup mediaSelectionOptionsFromArray:options
            filteredAndSortedAccordingToPreferredLanguages:criteria.preferredLanguages];
        best = ranked.firstObject;
    }
    if (!best && criteria.preferredMediaCharacteristics.count) {
        for (AVMediaCharacteristic preferred in criteria.preferredMediaCharacteristics) {
            for (AVMediaSelectionOption *option in options)
                if ([option hasMediaCharacteristic:preferred]) { best = option; break; }
            if (best) break;
        }
    }
    if (!best)
        best = group.defaultOption;
    if (best)
        [(AVMutableMediaSelection *)item.currentMediaSelection _finchSetOption:best inGroup:group automatic:YES];
}

- (void)_finchSetControl:(AVPlayerTimeControlStatus)c
{
    if (c == _fcontrol)
        return;
    [self willChangeValueForKey:@"timeControlStatus"];
    [self willChangeValueForKey:@"reasonForWaitingToPlay"];
    _fcontrol = c;
    [self didChangeValueForKey:@"reasonForWaitingToPlay"];
    [self didChangeValueForKey:@"timeControlStatus"];
}

- (CMTime)currentTime
{
    if (!_fitem)
        return kCMTimeZero;
    if (!_ftimer)
        return [_fitem _finchStoredTime];
    double elapsed = fmax(0, host_seconds() - _fanchorHost) * _frate; /* (it may be about to start) */
    if (elapsed == 0)
        return _fanchorTime;
    CMTime t = CMTimeMakeWithSeconds(CMTimeGetSeconds(_fanchorTime) + elapsed, 1000000000);
    CMTime d = _fitem.duration;
    if (CMTIME_IS_NUMERIC(d) && CMTimeCompare(t, d) > 0)
        t = d;
    return CMTimeCompare(t, kCMTimeZero) < 0 ? kCMTimeZero : t;
}

/* The tracks heard: enabled in the item, and of alternatives the one selected. */
- (NSArray<AVAssetTrack *> *)_finchSoundTracks
{
    NSMutableArray<AVAssetTrack *> *tracks = [NSMutableArray array];
    if (_fsuppressesSound)
        return tracks;
    for (AVPlayerItemTrack *t in _fitem.tracks)
        if (t.enabled && [t.assetTrack.mediaType isEqualToString:AVMediaTypeAudio])
            [tracks addObject:t.assetTrack];
    if (tracks.count < 2)
        return tracks;
    AVMediaSelectionGroup *group = [_fitem.asset mediaSelectionGroupForMediaCharacteristic:AVMediaCharacteristicAudible];
    AVMediaSelectionOption *chosen = group ? [_fitem.currentMediaSelection selectedMediaOptionInMediaSelectionGroup:group] : nil;
    for (AVMediaSelectionOption *option in group.options) {
        AVAssetTrack *track = [option _finchTrack];
        if (option != chosen && ![option isEqual:chosen] && track)
            for (AVAssetTrack *t in [tracks copy])
                if (t.trackID == track.trackID)
                    [tracks removeObject:t];
    }
    return tracks;
}

/* The sound from a time on, read and queued, that starts when it's told. */
- (AVFPlayerSound *)_finchSoundFrom:(CMTime)from
{
    NSArray *tracks = _frate > 0 ? [self _finchSoundTracks] : nil;
    if (!tracks.count)
        return nil;
    AVFPlayerSound *sound = [[AVFPlayerSound alloc] initWithAsset:_fitem.asset tracks:tracks mix:_fitem.audioMix from:from
        rate:_frate device:_foutputDevice];
    sound.volume = _fmuted ? 0 : _fvolume;
    return sound;
}

- (void)_finchPlay:(AVFPlayerSound *)sound atHost:(double)host
{
    [sound startAtHostTime:CMClockConvertHostTimeToSystemUnits(CMTimeMakeWithSeconds(host, 1000000000))];
    _fsound = sound;
}

/* The sound again, where the running clock is, when what is heard changes: from where the clock will be when it's ready. */
- (void)_finchRestartSound
{
    [self _finchStopSound];
    for (double lead = 0.05;; lead *= 4) {
        double start = MAX(host_seconds() + lead, _fanchorHost);
        AVFPlayerSound *sound = [self _finchSoundFrom:CMTimeAdd(_fanchorTime, CMTimeMakeWithSeconds((start - _fanchorHost) * _frate, 48000))];
        if (!sound)
            return;
        if (host_seconds() < start || lead > 2) {
            [self _finchPlay:sound atHost:start];
            return;
        }
        [sound stop]; /* (it took longer: the time has passed) */
    }
}

- (void)_finchStopSound
{
    [_fsound stop];
    _fsound = nil;
}

- (void)_finchStartClock { [self _finchStartClockTelling:YES]; }
- (void)_finchStartClockTelling:(BOOL)tells
{
    if (_ftimer || !_fitem || _fitem.status != AVPlayerItemStatusReadyToPlay || _frate == 0)
        return;
    CMTime d = _fitem.duration;
    if (_frate > 0 && CMTIME_IS_NUMERIC(d) && CMTimeCompare([_fitem _finchStoredTime], d) >= 0)
        return;
    _fanchorTime = [_fitem _finchStoredTime];
    /* (the clock starts when the sound is ready, however long that takes, so that none of it is lost) */
    AVFPlayerSound *sound = [self _finchSoundFrom:_fanchorTime];
    _fanchorHost = host_seconds();
    if (_fstartHost > _fanchorHost) /* (told when) */
        _fanchorHost = _fstartHost;
    else if (sound)
        _fanchorHost += 0.05; /* (a device takes a moment to start) */
    _fstartHost = 0;
    [_fitem _finchRunFrom:_fanchorTime atHost:_fanchorHost rate:_frate];
    [_fitem._finchLog rate:_frate at:_fanchorTime];
    if (tells)
        [self _finchTellTime:_fanchorTime];
    [self _finchPlay:sound atHost:_fanchorHost];
    __weak AVPlayer *weakSelf = self;
    _ftimer = [NSTimer timerWithTimeInterval:1.0 / 60 repeats:YES block:^(NSTimer *timer) {
        [weakSelf _finchTick];
    }];
    [[NSRunLoop mainRunLoop] addTimer:_ftimer forMode:NSRunLoopCommonModes];
    [self _finchAwaitObservers];
    dispatch_async(dispatch_get_main_queue(), ^{
        AVPlayer *s = weakSelf;
        if (s && s->_frate != 0 && s->_ftimer)
            [s _finchSetControl:AVPlayerTimeControlStatusPlaying];
    });
}

- (void)_finchStopClock
{
    if (!_ftimer)
        return;
    CMTime now = [self currentTime];
    [self _finchFireObserversAt:now];
    [_ftimer invalidate];
    _ftimer = nil;
    [self _finchAwaitObservers];
    [self _finchStopSound];
    [_fitem _finchRunFrom:now atHost:host_seconds() rate:0];
    [_fitem _finchSetTime:now];
}

/* Periodic observers are also told when time jumps, starts or stops. */
- (void)_finchTellTime:(CMTime)time
{
    for (AVFTimeObserver *o in [_fobservers copy]) {
        void (^block)(CMTime) = o->periodic;
        o->at = CMTimeGetSeconds(time);
        if (block)
            dispatch_async(o->queue, ^{
                block(time);
            });
    }
}

/* The next time an observer waits for, past where it is, the way the clock goes; infinite if there is none. */
static double
next_time(AVFTimeObserver *o, BOOL forward)
{
    const double close = 1e-7;
    if (o->next)
        return o->next(o->at, forward);
    if (o->periodic) { /* (the interval's multiples) */
        double step = CMTimeGetSeconds(o->interval);
        return step * (forward ? floor(o->at / step + close) + 1 : ceil(o->at / step - close) - 1);
    }
    double next = forward ? INFINITY : -INFINITY;
    for (NSValue *v in o->times) {
        double t = CMTimeGetSeconds(v.CMTimeValue);
        if (forward ? t > o->at + close && t < next : t < o->at - close && t > next)
            next = t;
    }
    return next;
}

- (void)_finchFireObserversAt:(CMTime)time
{
    BOOL forward = _frate > 0;
    double now = CMTimeGetSeconds(time);
    for (AVFTimeObserver *o in [_fobservers copy]) {
        double next = next_time(o, forward);
        BOOL crossed = forward ? next <= now : next >= now;
        o->at = now;
        if (!crossed)
            continue;
        void (^periodic)(CMTime) = o->periodic;
        dispatch_block_t boundary = o->boundary;
        dispatch_async(o->queue, ^{
            if (periodic) periodic(time);
            else boundary();
        });
    }
}

/* A timer for the first of these times, so that they are told of when they come and not at the next look at the clock. */
- (void)_finchAwaitObservers
{
    if (_fdue)
        dispatch_source_cancel(_fdue);
    _fdue = nil;
    if (!_ftimer)
        return;
    double wait = INFINITY;
    for (AVFTimeObserver *o in _fobservers)
        wait = fmin(wait, (next_time(o, _frate > 0) - CMTimeGetSeconds(_fanchorTime)) / _frate);
    if (!isfinite(wait))
        return;
    wait += _fanchorHost - host_seconds();
    __weak AVPlayer *weakSelf = self;
    dispatch_source_t due = _fdue = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, DISPATCH_TIMER_STRICT, dispatch_get_main_queue());
    dispatch_source_set_timer(due, dispatch_time(DISPATCH_TIME_NOW, (int64_t)((fmin(fmax(wait, 0), 1e6) + 1e-5) * NSEC_PER_SEC)), DISPATCH_TIME_FOREVER, 0);
    dispatch_source_set_event_handler(due, ^{
        AVPlayer *s = weakSelf;
        if (!s || s->_fdue != due) /* (another took its place) */
            return;
        [s _finchFireObserversAt:[s currentTime]];
        [s _finchAwaitObservers];
    });
    dispatch_resume(due);
}

- (void)_finchTick
{
    CMTime now = [self currentTime];
    [_fitem _finchSetTime:now];
    if (_fsound && (_fsound.mix != _fitem.audioMix || ![_fsound.tracks isEqual:[self _finchSoundTracks]]))
        [self _finchRestartSound];
    CMTime d = _fitem.duration;
    if (_frate > 0 ? CMTIME_IS_NUMERIC(d) && CMTimeCompare(now, d) >= 0 : CMTimeCompare(now, kCMTimeZero) <= 0)
        [self _finchReachedEnd];
}

- (void)_finchReachedEnd
{
    AVPlayerItem *item = _fitem;
    [_ftimer invalidate];
    _ftimer = nil;
    [self _finchStopSound];
    CMTime end = _frate > 0 ? item.duration : kCMTimeZero;
    [self _finchFireObserversAt:end];
    [self _finchAwaitObservers];
    [item _finchRunFrom:end atHost:host_seconds() rate:0];
    [item _finchSetTime:end];
    [self _finchTellTime:end];
    dispatch_async(dispatch_get_main_queue(), ^{ /* (once the observers were told, who see it playing) */
        if (item != self->_fitem || self->_ftimer || CMTimeCompare([item _finchStoredTime], end) != 0)
            return; /* (one of them went elsewhere) */
        [self _finchItemEnded:item];
    });
}

/* What happens at an item's end (AVQueuePlayer advances). */
- (void)_finchItemEnded:(AVPlayerItem *)item
{
    BOOL pauses = _faction == AVPlayerActionAtItemEndPause;
    if (pauses)
        [item._finchLog rate:0 at:[item _finchStoredTime]];
    [item._finchLog endedAt:[item _finchStoredTime]];
    if (pauses && _frate != 0) {
        [self willChangeValueForKey:@"rate"];
        _frate = 0;
        [self didChangeValueForKey:@"rate"];
    }
    [[NSNotificationCenter defaultCenter] postNotificationName:AVPlayerItemDidPlayToEndTimeNotification object:item];
    if (pauses && _frate == 0)
        [self _finchSetControl:AVPlayerTimeControlStatusPaused];
}

- (void)setRate:(float)rate
{
    if (rate == _frate)
        return;
    BOOL playing = _ftimer != nil, turns = rate * _frate <= 0;
    [self _finchStopClock];
    [self willChangeValueForKey:@"rate"];
    _frate = rate;
    [self didChangeValueForKey:@"rate"];
    if (rate == 0) {
        [_fitem._finchLog rate:0 at:[_fitem _finchStoredTime]];
        [self _finchSetControl:AVPlayerTimeControlStatusPaused];
        if (playing)
            [self _finchTellTime:[_fitem _finchStoredTime]];
        return;
    }
    CMTime d = _fitem.duration;
    if (rate > 0 && CMTIME_IS_NUMERIC(d) && CMTimeCompare([_fitem _finchStoredTime], d) >= 0)
        return;
    if (!playing)
        [self _finchSetControl:_fwaits || _fitem.status != AVPlayerItemStatusReadyToPlay ? AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate :
                                                                                           AVPlayerTimeControlStatusPlaying];
    [self _finchStartClockTelling:!playing || turns]; /* (another speed the same way isn't told) */
}

- (void)play { [self setRate:_fdefaultRate > 0 ? _fdefaultRate : 1]; }
- (void)pause { [self setRate:0]; }
- (void)playImmediatelyAtRate:(float)rate { [self setRate:rate]; }
- (void)setRate:(float)rate time:(CMTime)itemTime atHostTime:(CMTime)hostClockTime
{
    if (CMTIME_IS_NUMERIC(itemTime))
        [_fitem _finchSetTime:itemTime];
    _fstartHost = CMTIME_IS_NUMERIC(hostClockTime) ? CMTimeGetSeconds(hostClockTime) : 0;
    [self setRate:rate];
}
- (void)prerollAtRate:(float)rate completionHandler:(void (^)(BOOL))handler
{
    if (handler)
        dispatch_async(dispatch_get_main_queue(), ^{
            handler(YES);
        });
}
- (void)cancelPendingPrerolls {}

- (void)replaceCurrentItemWithPlayerItem:(AVPlayerItem *)item
{
    [self _finchStopClock];
    [self _finchSetItem:item];
    if (_frate > 0)
        [self _finchStartClock];
}

- (void)seekToTime:(CMTime)time { [self seekToTime:time completionHandler:^(BOOL f){}]; }
- (void)seekToTime:(CMTime)time toleranceBefore:(CMTime)before toleranceAfter:(CMTime)after
{
    [self seekToTime:time toleranceBefore:before toleranceAfter:after completionHandler:^(BOOL f){}];
}
- (void)seekToTime:(CMTime)time completionHandler:(void (^)(BOOL))handler
{
    [self seekToTime:time toleranceBefore:kCMTimePositiveInfinity toleranceAfter:kCMTimePositiveInfinity completionHandler:handler];
}
- (void)seekToDate:(NSDate *)date {}
- (void)seekToDate:(NSDate *)date completionHandler:(void (^)(BOOL))handler
{
    if (handler)
        dispatch_async(dispatch_get_main_queue(), ^{
            handler(NO);
        });
}

- (void)seekToTime:(CMTime)time toleranceBefore:(CMTime)before toleranceAfter:(CMTime)after completionHandler:(void (^)(BOOL))handler
{
    BOOL playing = _ftimer != nil;
    [self _finchStopClock];
    CMTime d = _fitem.duration;
    CMTime t = time;
    if (CMTIME_IS_NUMERIC(d) && CMTimeCompare(t, d) > 0)
        t = d;
    if (CMTimeCompare(t, kCMTimeZero) < 0)
        t = kCMTimeZero;
    BOOL jumps = _fitem && CMTimeCompare(t, [_fitem _finchStoredTime]) != 0;
    dispatch_block_t then = handler ? ^{ handler(YES); } : nil;
    [_fitem._finchLog seeksFrom:[_fitem _finchStoredTime]];
    if (_fitem)
        [_fitem _finchJumpToTime:t then:nil];
    if (jumps && !playing) /* (after the outputs' delegates, so that these forget no picture of the new time) */
        [self _finchTellTime:t];
    if (_fitem)
        [_fitem _finchJumpToTime:t then:then];
    else if (then)
        dispatch_async(dispatch_get_main_queue(), then);
    [_fitem._finchLog soughtTo:t];
    [_fitem _finchTimeJumped];
    if (playing) {
        [self _finchStartClock];
        if (jumps && !_ftimer) /* (it was sought to the end) */
            [self _finchTellTime:t];
    }
}

- (id)addPeriodicTimeObserverForInterval:(CMTime)interval queue:(dispatch_queue_t)queue usingBlock:(void (^)(CMTime))block
{
    if (!CMTIME_IS_NUMERIC(interval) || CMTimeCompare(interval, kCMTimeZero) <= 0)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVPlayer addPeriodicTimeObserverForInterval:queue:usingBlock:] the interval must be greater than zero"];
    AVFTimeObserver *o = [AVFTimeObserver new];
    o->interval = interval;
    o->queue = queue ?: dispatch_get_main_queue();
    o->periodic = [block copy];
    o->at = CMTimeGetSeconds([self currentTime]);
    [_fobservers addObject:o];
    [self _finchAwaitObservers];
    if (!_ftimer)
        return o;
    CMTime now = [self currentTime];
    void (^b)(CMTime) = o->periodic;
    dispatch_async(o->queue, ^{
        b(now);
    });
    return o;
}

- (id)_finchObserveTimes:(double (^)(double, BOOL))next jumps:(BOOL)jumps queue:(dispatch_queue_t)queue usingBlock:(void (^)(CMTime))block
{
    AVFTimeObserver *o = [AVFTimeObserver new];
    o->next = [next copy];
    o->queue = queue;
    __weak AVPlayer *weakSelf = self;
    if (jumps)
        o->periodic = [block copy];
    else
        o->boundary = ^{ block([weakSelf currentTime]); };
    o->at = CMTimeGetSeconds([self currentTime]);
    [_fobservers addObject:o];
    [self _finchAwaitObservers];
    return o;
}

- (id)addBoundaryTimeObserverForTimes:(NSArray<NSValue *> *)times queue:(dispatch_queue_t)queue usingBlock:(void (^)(void))block
{
    AVFTimeObserver *o = [AVFTimeObserver new];
    o->times = [times copy];
    o->queue = queue ?: dispatch_get_main_queue();
    o->boundary = [block copy];
    o->at = CMTimeGetSeconds([self currentTime]);
    [_fobservers addObject:o];
    [self _finchAwaitObservers];
    return o;
}

- (void)removeTimeObserver:(id)observer { [_fobservers removeObject:observer]; }

@end

@implementation AVQueuePlayer {
    NSMutableArray<AVPlayerItem *> *_fitems;
}

+ (instancetype)queuePlayerWithItems:(NSArray<AVPlayerItem *> *)items { return [[self alloc] initWithItems:items]; }

- (instancetype)initWithItems:(NSArray<AVPlayerItem *> *)items
{
    if ((self = [super initWithPlayerItem:items.firstObject])) {
        _fitems = [items mutableCopy] ?: [NSMutableArray array];
        _faction = AVPlayerActionAtItemEndAdvance;
    }
    return self;
}

- (instancetype)initWithPlayerItem:(AVPlayerItem *)item
{
    if ((self = [super initWithPlayerItem:item])) {
        _fitems = item ? [NSMutableArray arrayWithObject:item] : [NSMutableArray array];
        _faction = AVPlayerActionAtItemEndAdvance;
    }
    return self;
}

- (NSArray<AVPlayerItem *> *)items { return [_fitems copy]; }

- (void)advanceToNextItem
{
    if (_fitems.count)
        [_fitems removeObjectAtIndex:0];
    [self replaceCurrentItemWithPlayerItem:_fitems.firstObject];
}

- (BOOL)canInsertItem:(AVPlayerItem *)item afterItem:(AVPlayerItem *)afterItem
{
    return item && ![_fitems containsObject:item];
}

- (void)insertItem:(AVPlayerItem *)item afterItem:(AVPlayerItem *)afterItem
{
    if (![self canInsertItem:item afterItem:afterItem])
        return;
    NSUInteger i = afterItem ? [_fitems indexOfObject:afterItem] : NSNotFound;
    if (i == NSNotFound)
        [_fitems addObject:item];
    else
        [_fitems insertObject:item atIndex:i + 1];
    if (!_fitem)
        [self replaceCurrentItemWithPlayerItem:item];
}

- (void)removeItem:(AVPlayerItem *)item
{
    BOOL current = item == _fitem;
    [_fitems removeObject:item];
    if (current)
        [self replaceCurrentItemWithPlayerItem:_fitems.firstObject];
}

- (void)removeAllItems
{
    [_fitems removeAllObjects];
    [self replaceCurrentItemWithPlayerItem:nil];
}

- (void)_finchItemEnded:(AVPlayerItem *)item
{
    if (_faction == AVPlayerActionAtItemEndAdvance) { /* (told while it's still the current item; the rate stays, for an item that may come) */
        [item._finchLog endedAt:[item _finchStoredTime]];
        [[NSNotificationCenter defaultCenter] postNotificationName:AVPlayerItemDidPlayToEndTimeNotification object:item];
        if (_fitem != item) /* (who was told went elsewhere) */
            return;
        [self advanceToNextItem];
        if (!_fitem && _frate != 0)
            [self _finchSetControl:AVPlayerTimeControlStatusWaitingToPlayAtSpecifiedRate];
        return;
    }
    [super _finchItemEnded:item];
}

@end

@implementation AVPlayerLooper {
    AVQueuePlayer *_fplayer;
    AVPlayerItem *_ftemplate;
    AVPlayerLooperStatus _fstatus;
    NSInteger _floops;
    id _fobserver;
}

+ (instancetype)playerLooperWithPlayer:(AVQueuePlayer *)player templateItem:(AVPlayerItem *)itemToLoop
{
    return [[self alloc] initWithPlayer:player templateItem:itemToLoop timeRange:kCMTimeRangeInvalid];
}

+ (instancetype)playerLooperWithPlayer:(AVQueuePlayer *)player templateItem:(AVPlayerItem *)itemToLoop timeRange:(CMTimeRange)loopRange
{
    return [[self alloc] initWithPlayer:player templateItem:itemToLoop timeRange:loopRange];
}

- (instancetype)initWithPlayer:(AVQueuePlayer *)player templateItem:(AVPlayerItem *)itemToLoop timeRange:(CMTimeRange)loopRange
{
    if ((self = [super init])) {
        _fplayer = player;
        _ftemplate = itemToLoop;
        [player removeAllItems];
        [player insertItem:[itemToLoop copy] afterItem:nil];
        [player insertItem:[itemToLoop copy] afterItem:nil];
        __weak AVPlayerLooper *weakSelf = self;
        _fobserver = [[NSNotificationCenter defaultCenter] addObserverForName:AVPlayerItemDidPlayToEndTimeNotification object:nil queue:nil
                                                                   usingBlock:^(NSNotification *n) {
                                                                       AVPlayerLooper *s = weakSelf;
                                                                       if (!s || ![s->_fplayer.items containsObject:n.object])
                                                                           return;
                                                                       s->_floops++;
                                                                       [s->_fplayer insertItem:[s->_ftemplate copy] afterItem:nil];
                                                                   }];
        _fstatus = AVPlayerLooperStatusReady;
    }
    return self;
}

- (instancetype)initWithPlayer:(AVQueuePlayer *)player
                  templateItem:(AVPlayerItem *)itemToLoop
                     timeRange:(CMTimeRange)loopRange
            existingItemsOrdering:(AVPlayerLooperItemOrdering)itemOrdering
{
    return [self initWithPlayer:player templateItem:itemToLoop timeRange:loopRange];
}

- (void)dealloc
{
    if (_fobserver)
        [[NSNotificationCenter defaultCenter] removeObserver:_fobserver];
}

- (AVPlayerLooperStatus)status { return _fstatus; }
- (NSError *)error { return nil; }
- (NSInteger)loopCount { return _floops; }
- (NSArray<AVPlayerItem *> *)loopingPlayerItems { return _fplayer.items; }
- (void)disableLooping
{
    [[NSNotificationCenter defaultCenter] removeObserver:_fobserver];
    _fobserver = nil;
}

@end

#pragma mark - The layer

@implementation AVPlayerLayer {
    AVPlayer *_fplayer;
    AVLayerVideoGravity _fgravity;
    BOOL _fready;
    NSTimer *_ftimer;
    CMTime _fshown;
    BOOL _fshownAny;
    NSDictionary *_fattributes;
}

+ (AVPlayerLayer *)playerLayerWithPlayer:(AVPlayer *)player
{
    AVPlayerLayer *l = [self layer];
    l.player = player;
    return l;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _fgravity = AVLayerVideoGravityResizeAspect;
        self.contentsGravity = kCAGravityResizeAspect;
    }
    return self;
}

- (instancetype)initWithLayer:(id)layer
{
    if ((self = [super initWithLayer:layer])) {
        AVPlayerLayer *o = layer;
        _fgravity = [layer isKindOfClass:[AVPlayerLayer class]] ? o->_fgravity : AVLayerVideoGravityResizeAspect;
    }
    return self;
}

- (void)dealloc { [_ftimer invalidate]; }

- (AVPlayer *)player { return _fplayer; }

- (void)setPlayer:(AVPlayer *)player
{
    _fplayer = player;
    [_ftimer invalidate];
    _ftimer = nil;
    if (player) {
        __weak AVPlayerLayer *weakSelf = self;
        _ftimer = [NSTimer timerWithTimeInterval:1.0 / 30 repeats:YES block:^(NSTimer *t) {
            [weakSelf _finchShowFrame];
        }];
        [[NSRunLoop mainRunLoop] addTimer:_ftimer forMode:NSRunLoopCommonModes];
    }
}

- (AVLayerVideoGravity)videoGravity { return _fgravity; }

- (void)setVideoGravity:(AVLayerVideoGravity)gravity
{
    _fgravity = [gravity copy];
    self.contentsGravity = [gravity isEqualToString:AVLayerVideoGravityResize]           ? kCAGravityResize
                           : [gravity isEqualToString:AVLayerVideoGravityResizeAspectFill] ? kCAGravityResizeAspectFill
                                                                                         : kCAGravityResizeAspect;
}

- (BOOL)isReadyForDisplay { return _fready; }
/* (for WebKit; pictures that came late or not at all aren't counted) */
- (id)videoPerformanceMetrics { return nil; }
- (NSDictionary *)pixelBufferAttributes { return _fattributes; }
- (void)setPixelBufferAttributes:(NSDictionary *)attributes { _fattributes = [attributes copy]; }

- (CGRect)videoRect
{
    CGSize p = _fplayer.currentItem.presentationSize;
    CGRect b = self.bounds;
    if (p.width <= 0 || p.height <= 0 || CGRectIsEmpty(b))
        return CGRectZero;
    if ([_fgravity isEqualToString:AVLayerVideoGravityResize])
        return b;
    if ([_fgravity isEqualToString:AVLayerVideoGravityResizeAspectFill]) {
        double scale = MAX(b.size.width / p.width, b.size.height / p.height);
        CGSize s = CGSizeMake(p.width * scale, p.height * scale);
        return CGRectMake(CGRectGetMidX(b) - s.width / 2, CGRectGetMidY(b) - s.height / 2, s.width, s.height);
    }
    return AVMakeRectWithAspectRatioInsideRect(p, b);
}

- (void)_finchShowFrame
{
    AVPlayerItem *item = _fplayer.currentItem;
    if (!item || item.status != AVPlayerItemStatusReadyToPlay || !self.superlayer)
        return;
    CMTime shown;
    CVPixelBufferRef picture = [item _finchCopyPictureAtTime:item.currentTime shown:&shown];
    if (!picture)
        return;
    if (!_fshownAny || CMTimeCompare(shown, _fshown) != 0) {
        CGImageRef im = AVFCopyImageOfPixelBuffer(picture);
        [CATransaction begin];
        [CATransaction setDisableActions:YES];
        self.contents = (__bridge id)im;
        [CATransaction commit];
        CGImageRelease(im);
        _fshown = shown;
        _fshownAny = YES;
        if (!_fready) {
            [self willChangeValueForKey:@"readyForDisplay"];
            _fready = YES;
            [self didChangeValueForKey:@"readyForDisplay"];
        }
    }
    CVPixelBufferRelease(picture);
}

- (CVPixelBufferRef)copyDisplayedPixelBuffer { return NULL; }
- (void)setCaptionPreviewProfileID:(NSString *)profileID position:(CGPoint)position text:(NSString *)text {}
- (void)stopShowingCaptionPreview {}

@end
