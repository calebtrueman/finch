/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVPlayerVideoOutput: a player's pictures by host time, as tagged buffer groups. What a
 * client can use is said in an AVVideoOutputSpecification, as tag collections in order of
 * preference with settings for their pixel buffers; the first that an item's video fits is
 * the one that's given. Finch decodes no stereo video, so an item has one channel, without
 * an eye. The pictures are decoded when they are asked for, in the decoder's own format
 * unless the settings name another.
 */
#import "AVFTimeline.h"
#import <objc/runtime.h>

@interface AVPlayerItem (FinchVideoOutput)
- (BOOL)_finchIsComposed;
- (CMTimebaseRef)timebase;
- (CVPixelBufferRef)_finchCopyPictureAtTime:(CMTime)time shown:(CMTime *)shown CF_RETURNS_RETAINED;
@end

@interface AVVideoOutputSpecification ()
- (NSDictionary *)_finchSettingsAtIndex:(NSUInteger)place;
@end

@interface AVPlayerVideoOutput ()
- (NSString *)_finchAttachToPlayer:(AVPlayer *)player; /* why it can't be, or nil */
- (void)_finchDetach;
@end

OSStatus
CMTagCollectionCreateWithVideoOutputPreset(CFAllocatorRef allocator, CMTagCollectionVideoOutputPreset preset, CMTagCollectionRef *newCollectionOut)
{
    if (!newCollectionOut || preset > kCMTagCollectionVideoOutputPreset_Stereoscopic)
        return kCMTagCollectionError_ParamErr;
    CMTag tags[] = { kCMTagMediaTypeVideo, kCMTagPackingTypeNone, kCMTagProjectionTypeRectangular,
                     preset == kCMTagCollectionVideoOutputPreset_Stereoscopic ? kCMTagStereoLeftAndRightEye : kCMTagStereoNone };
    return CMTagCollectionCreate(allocator, tags, sizeof tags / sizeof *tags, newCollectionOut);
}

#pragma mark - Specifications

@implementation AVVideoOutputSpecification {
    NSArray *_ftags;
    NSDictionary *_fdefault;
    NSMutableDictionary<NSNumber *, NSDictionary *> *_fsettings; /* by the collection's place */
}

- (instancetype)initWithTagCollections:(NSArray *)tagCollections
{
    if (!tagCollections.count)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVVideoOutputSpecification initWithTagCollections:] tagCollections must not be nil or empty"];
    for (id c in tagCollections)
        if (CFGetTypeID((__bridge CFTypeRef)c) != CMTagCollectionGetTypeID())
            [NSException raise:NSInvalidArgumentException format:@"*** -[AVVideoOutputSpecification initWithTagCollections:] tagCollections can only contains elements of type CMTagCollectionRef"];
    if ((self = [super init])) {
        _ftags = [tagCollections copy];
        _fsettings = [NSMutableDictionary dictionary];
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone
{
    AVVideoOutputSpecification *copy = [[self.class allocWithZone:zone] initWithTagCollections:_ftags];
    copy->_fdefault = _fdefault;
    [copy->_fsettings setDictionary:_fsettings];
    return copy;
}

static BOOL
is_pixel_buffer_key(NSString *key)
{
    static NSSet<NSString *> *keys;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        keys = [NSSet setWithArray:@[
            (id)kCVPixelBufferPixelFormatTypeKey, (id)kCVPixelBufferMemoryAllocatorKey, (id)kCVPixelBufferWidthKey, (id)kCVPixelBufferHeightKey,
            (id)kCVPixelBufferExtendedPixelsLeftKey, (id)kCVPixelBufferExtendedPixelsTopKey, (id)kCVPixelBufferExtendedPixelsRightKey,
            (id)kCVPixelBufferExtendedPixelsBottomKey, (id)kCVPixelBufferBytesPerRowAlignmentKey, (id)kCVPixelBufferCGBitmapContextCompatibilityKey,
            (id)kCVPixelBufferCGImageCompatibilityKey, (id)kCVPixelBufferOpenGLCompatibilityKey, (id)kCVPixelBufferPlaneAlignmentKey,
            (id)kCVPixelBufferIOSurfacePropertiesKey, (id)kCVPixelBufferMetalCompatibilityKey ]];
    });
    return [keys containsObject:key];
}

/* Why settings can't be used, or nil. */
static NSString *
trouble_with(NSDictionary<NSString *, id> *settings)
{
    if (!settings)
        return nil;
    if (settings[AVVideoCodecKey])
        return @"*** -[AVVideoOutputSpecification _videoOutputSettingsFromDictionaryRepresentation:exceptionReason:] AVVideoOutputSpecification does not support compressed output";
    NSArray *encoding = @[ AVVideoWidthKey, AVVideoHeightKey, AVVideoCleanApertureKey, AVVideoPixelAspectRatioKey, AVVideoColorPropertiesKey,
                           AVVideoCompressionPropertiesKey ];
    BOOL known = NO;
    NSMutableArray<NSString *> *unknown = [NSMutableArray array];
    for (NSString *key in settings) {
        if ([encoding containsObject:key])
            return @"AVVideoSettings dictionary must contain AVVideoCodecKey";
        if (is_pixel_buffer_key(key) || [key isEqual:AVVideoAllowWideColorKey] || [key isEqual:AVVideoScalingModeKey])
            known = YES;
        else
            [unknown addObject:key];
    }
    if (!known)
        return @"Output settings dictionary does not contain any recognized keys";
    return unknown.count ? [@"Output settings dictionary contains one or more invalid keys: " stringByAppendingString:[unknown componentsJoinedByString:@", "]] : nil;
}

- (void)setOutputSettings:(NSDictionary<NSString *, id> *)outputSettings forTagCollection:(CMTagCollectionRef)tagCollection
{
    NSUInteger place = tagCollection ? [_ftags indexOfObject:(__bridge id)tagCollection] : NSNotFound;
    if (place == NSNotFound)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVVideoOutputSpecification setOutputSettings:forTagCollection:] Invalid mapping, called with tagCollection (%@) that does not match any tagCollection in preferredTagCollections (%@)", (__bridge id)tagCollection, _ftags];
    NSString *trouble = trouble_with(outputSettings);
    if (trouble)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVVideoOutputSpecification setOutputSettings:forTagCollection:] %@", trouble];
    @synchronized(self) {
        _fsettings[@(place)] = [outputSettings copy];
    }
}

- (void)setOutputPixelBufferAttributes:(NSDictionary<NSString *, id> *)attributes forTagCollection:(CMTagCollectionRef)tagCollection
{
    [self setOutputSettings:attributes forTagCollection:tagCollection];
}

- (NSArray *)preferredTagCollections { return _ftags; }
- (NSDictionary<NSString *, id> *)defaultOutputSettings { return _fdefault; }
- (void)setDefaultOutputSettings:(NSDictionary<NSString *, id> *)settings
{
    NSString *trouble = trouble_with(settings);
    _fdefault = trouble ? nil : [settings copy]; /* (those before are gone either way) */
    if (trouble)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVVideoOutputSpecification setDefaultOutputSettings:] %@", trouble];
}

- (NSDictionary<NSString *, id> *)defaultPixelBufferAttributes
{
    NSMutableDictionary *attributes = [_fdefault mutableCopy];
    for (NSString *key in _fdefault)
        if (!is_pixel_buffer_key(key))
            [attributes removeObjectForKey:key];
    return [attributes copy];
}
- (void)setDefaultPixelBufferAttributes:(NSDictionary<NSString *, id> *)attributes { self.defaultOutputSettings = attributes; }

- (NSDictionary *)_finchSettingsAtIndex:(NSUInteger)place
{
    @synchronized(self) {
        return _fsettings[@(place)] ?: _fdefault;
    }
}

@end

#pragma mark - Configurations

@implementation AVPlayerVideoOutputConfiguration {
@public
    __weak AVPlayerItem *_fitem;
    NSArray *_fchannels;
    CGAffineTransform _ftransform;
    CMTime _factivation;
}
- (AVPlayerItem *)sourcePlayerItem { return _fitem; }
- (NSArray *)dataChannelDescriptions { return _fchannels; }
- (CGAffineTransform)preferredTransform { return _ftransform; }
- (CMTime)activationTime { return _factivation; }
@end

#pragma mark - Outputs

/* The tags of the pictures an item gives for a request, or NULL when its video doesn't fit that. As macOS does it, a
   request for video fits unless it is for an eye, whatever its other tags say; one that doesn't name the medium fits
   only when it has nothing but "no eye" in it, and gets everything that is known. (An empty one fits a film that has
   nothing but video.) Where there is a choice of requests, the one that fits gets everything too. */
static CMTagCollectionRef CF_RETURNS_RETAINED
copy_channel(CMTagCollectionRef wanted, BOOL only, AVAssetTrack *track)
{
    CMTag tag;
    CMItemCount found = 0, count = CMTagCollectionGetCount(wanted), eyes = 0;
    if (CMTagCollectionGetTagsWithCategory(wanted, kCMTagCategory_StereoView, &tag, 1, &eyes) == noErr && eyes && !CMTagEqualToTag(tag, kCMTagStereoNone))
        return NULL;
    BOOL named = CMTagCollectionGetTagsWithCategory(wanted, kCMTagCategory_MediaType, &tag, 1, &found) == noErr && found;
    if (named ? !CMTagEqualToTag(tag, kCMTagMediaTypeVideo) : count > eyes || (!count && track.asset.tracks.count > 1))
        return NULL;
    CMTag tags[9] = { kCMTagMediaTypeVideo, kCMTagStereoNone, CMTagMakeWithSInt64Value(kCMTagCategory_ChannelID, 1) };
    CMItemCount n = 3;
    if (!named || !only) {
        CMFormatDescriptionRef format = (__bridge CMFormatDescriptionRef)track.formatDescriptions.firstObject;
        tags[n++] = CMTagMakeWithSInt64Value(kCMTagCategory_TrackID, track.trackID);
        tags[n++] = CMTagMakeWithSInt64Value('indx', 1);
        if (format)
            tags[n++] = CMTagMakeWithOSTypeValue(kCMTagCategory_MediaSubType, CMFormatDescriptionGetMediaSubType(format));
        tags[n++] = kCMTagPackingTypeNone;
        tags[n++] = kCMTagProjectionTypeRectangular;
    }
    CMTagCollectionRef channel = NULL;
    CMTagCollectionCreate(NULL, tags, n, &channel);
    return channel;
}

@implementation AVPlayerVideoOutput {
    AVVideoOutputSpecification *_fspecification;
    __weak AVPlayer *_fplayer;
    /* of the item that is shown */
    __weak AVPlayerItem *_fitem;
    AVPlayerVideoOutputConfiguration *_fconfiguration;
    NSDictionary *_fsettings;
    AVFVideoTimeline *_ftimeline;
    /* the picture given last */
    CMTaggedBufferGroupRef _fgroup;
    CMTime _fshown;
    CVPixelBufferRef _fsource; /* what it was made of */
}

- (instancetype)initWithSpecification:(AVVideoOutputSpecification *)specification
{
    if (!specification)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVPlayerVideoOutput initWithSpecification:] *** -[AVPlayerVideoOutput _setupWithOutputSpecification:exceptionReasonOut:] AVPlayerVideoOutput: outputSpecification cannot be nil."];
    if ((self = [super init]))
        _fspecification = [specification copy];
    return self;
}

- (void)dealloc
{
    if (_fgroup)
        CFRelease(_fgroup);
    CVPixelBufferRelease(_fsource);
}

- (NSString *)_finchAttachToPlayer:(AVPlayer *)player
{
    @synchronized(self) {
        if (_fplayer)
            return @"*** -[AVPlayerVideoOutput _attachToPlayer:exceptionReason:] This output is already attached to a player, and AVPlayerVideoOutput cannot be attached to more than one player at a time";
        _fplayer = player;
        return nil;
    }
}

- (void)_finchDetach
{
    @synchronized(self) {
        _fplayer = nil;
    }
}

- (void)_finchForgetPicture
{
    if (_fgroup)
        CFRelease(_fgroup);
    _fgroup = NULL;
    CVPixelBufferRelease(_fsource);
    _fsource = NULL;
    _fshown = kCMTimeInvalid;
}

/* The output turns to an item: which of the wanted collections its video fits, and how its pictures are to be. */
- (void)_finchTakeItem:(AVPlayerItem *)item
{
    [self _finchForgetPicture];
    _fitem = item;
    _fconfiguration = nil;
    _ftimeline = nil;
    AVAssetTrack *track = [item.asset tracksWithMediaType:AVMediaTypeVideo].firstObject;
    if (!track)
        return;
    NSArray *wanted = _fspecification.preferredTagCollections;
    for (NSUInteger i = 0; i < wanted.count && !_fconfiguration; i++) {
        CMTagCollectionRef channel = copy_channel((__bridge CMTagCollectionRef)wanted[i], wanted.count == 1, track);
        if (!channel)
            continue;
        _fsettings = [_fspecification _finchSettingsAtIndex:i];
        _fconfiguration = class_createInstance(AVPlayerVideoOutputConfiguration.class, 0);
        _fconfiguration->_fitem = item;
        _fconfiguration->_fchannels = @[ (__bridge_transfer id)channel ];
        _fconfiguration->_ftransform = track.preferredTransform;
        _fconfiguration->_factivation = CMClockGetTime(CMClockGetHostTimeClock());
    }
    if (!_fconfiguration)
        return;
    NSMutableDictionary *attributes = [NSMutableDictionary dictionaryWithObject:@{} forKey:(id)kCVPixelBufferIOSurfacePropertiesKey];
    CMFormatDescriptionRef format = (__bridge CMFormatDescriptionRef)track.formatDescriptions.firstObject;
    BOOL jpeg = format && CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_JPEG; /* (Finch's is ImageIO's, in RGB) */
    attributes[(id)kCVPixelBufferPixelFormatTypeKey] = _fsettings[(id)kCVPixelBufferPixelFormatTypeKey]
        ?: jpeg ? @(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange) : nil;
    _ftimeline = [[AVFVideoTimeline alloc] initWithTrack:track attributes:attributes];
}

/* The item's time at a host time, not before the one it is at. */
static CMTime
item_time(AVPlayerItem *item, CMTime host)
{
    CMTimebaseRef timebase = item.timebase;
    double rate = timebase ? CMTimebaseGetRate(timebase) : 0;
    CMTime now = item.currentTime, ahead = CMTimeSubtract(host, CMClockGetTime(CMClockGetHostTimeClock()));
    if (rate == 0 || CMTimeCompare(ahead, kCMTimeZero) <= 0)
        return now;
    return CMTimeAdd(now, CMTimeMultiplyByFloat64(ahead, rate));
}

- (CMTaggedBufferGroupRef)copyTaggedBufferGroupForHostTime:(CMTime)hostTime presentationTimeStamp:(CMTime *)presentationTimeStampOut
                                       activeConfiguration:(AVPlayerVideoOutputConfiguration **)activeConfigurationOut
{
    if (!CMTIME_IS_NUMERIC(hostTime))
        return NULL;
    @synchronized(self) {
        AVPlayer *player = _fplayer;
        AVPlayerItem *item = player.currentItem;
        if (player && !item)
            [self _finchTakeItem:nil];
        else if (item && item.status == AVPlayerItemStatusReadyToPlay) { /* (until then, and when it has no player, the last picture stays) */
            if (item != _fitem)
                [self _finchTakeItem:item];
            [self _finchShowTime:item_time(item, hostTime) ofItem:item];
        }
        if (!_fgroup)
            return NULL;
        if (presentationTimeStampOut)
            *presentationTimeStampOut = _fshown;
        if (activeConfigurationOut)
            *activeConfigurationOut = !item || item == _fitem ? _fconfiguration : nil;
        return (CMTaggedBufferGroupRef)CFRetain(_fgroup);
    }
}

- (void)_finchShowTime:(CMTime)time ofItem:(AVPlayerItem *)item
{
    if (!_fconfiguration)
        return;
    CMTime shown = kCMTimeInvalid;
    CVPixelBufferRef source;
    if ([item _finchIsComposed])
        source = [item _finchCopyPictureAtTime:time shown:&shown];
    else
        source = [_ftimeline copyPictureAtTime:AVFTimeInTrack([item.asset tracksWithMediaType:AVMediaTypeVideo].firstObject, time) shown:&shown error:NULL];
    if (!source)
        return;
    shown = CMTimeConvertScale(shown, 90000, kCMTimeRoundingMethod_RoundHalfAwayFromZero); /* as macOS gives it, always marked so */
    shown.flags |= kCMTimeFlags_HasBeenRounded;
    if (source == _fsource && _fgroup && CMTimeCompare(shown, _fshown) == 0) {
        CVPixelBufferRelease(source);
        return;
    }
    id format = _fsettings[(id)kCVPixelBufferPixelFormatTypeKey];
    if ([format isKindOfClass:NSArray.class])
        format = [format firstObject];
    CVPixelBufferRef picture = AVFCopyPixelBuffer(source, format ? [format unsignedIntValue] : CVPixelBufferGetPixelFormatType(source),
                                                  [_fsettings[(id)kCVPixelBufferWidthKey] unsignedLongValue], [_fsettings[(id)kCVPixelBufferHeightKey] unsignedLongValue]);
    CMTaggedBufferGroupRef group = NULL;
    if (picture)
        CMTaggedBufferGroupCreate(NULL, (__bridge CFArrayRef)_fconfiguration->_fchannels, (__bridge CFArrayRef)@[ (__bridge id)picture ], &group);
    CVPixelBufferRelease(picture);
    if (group) {
        [self _finchForgetPicture];
        _fgroup = group;
        _fshown = shown;
        _fsource = CVPixelBufferRetain(source);
    }
    CVPixelBufferRelease(source);
}

@end

@implementation AVPlayer (AVPlayerOutputSupport)

static char video_output_key;

- (AVPlayerVideoOutput *)videoOutput { return objc_getAssociatedObject(self, &video_output_key); }

- (void)setVideoOutput:(AVPlayerVideoOutput *)output
{
    AVPlayerVideoOutput *old = self.videoOutput;
    if (output == old)
        return;
    [old _finchDetach];
    objc_setAssociatedObject(self, &video_output_key, nil, OBJC_ASSOCIATION_RETAIN);
    NSString *trouble = [output _finchAttachToPlayer:self];
    if (trouble)
        [NSException raise:NSInvalidArgumentException format:@"*** -[AVPlayer setVideoOutput:withOwningTaggedBufferOutput:] %@", trouble];
    objc_setAssociatedObject(self, &video_output_key, output, OBJC_ASSOCIATION_RETAIN);
}

@end
