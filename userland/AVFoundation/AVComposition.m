/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Compositions keep a real timeline of source and empty ranges. The source movie stays
 * on disk; each segment records its URL, track, source range, and place in the new track.
 */
#import "AVFInternal.h"
#import <AVFoundation/AVComposition.h>
#import <AVFoundation/AVCompositionTrack.h>
#import <AVFoundation/AVCompositionTrackSegment.h>
#import <AVFoundation/AVError.h>
#import <math.h>

#pragma clang diagnostic ignored "-Wobjc-designated-initializers"

@interface AVAssetTrack (FinchCompositionInit)
- (instancetype)_finchInit;
@end

@interface AVAssetTrackSegment (FinchCompositionInit)
- (instancetype)_finchInit;
@end

@interface AVCompositionTrack (FinchComposition)
- (instancetype)initWithFinchComposition:(AVComposition *)composition mediaType:(AVMediaType)mediaType trackID:(CMPersistentTrackID)trackID;
- (BOOL)_finchTakesTrack:(AVAssetTrack *)track;
- (void)_finchInsertEmptyRange:(CMTimeRange)range;
- (void)_finchRemoveRange:(CMTimeRange)range;
- (void)_finchScaleRange:(CMTimeRange)range toDuration:(CMTime)duration;
- (BOOL)_finchInsertTrack:(AVAssetTrack *)track timeRange:(CMTimeRange)timeRange atTime:(CMTime)time error:(NSError **)error;
- (void)_finchInsertSegment:(AVCompositionTrackSegment *)segment sourceTrack:(nullable AVAssetTrack *)sourceTrack;
- (void)_finchAssociateTrack:(AVCompositionTrack *)track withType:(AVTrackAssociationType)type;
@end

@interface AVMutableCompositionTrack (FinchComposition)
- (BOOL)insertTimeRange:(CMTimeRange)timeRange ofTrack:(AVAssetTrack *)track atTime:(CMTime)startTime error:(NSError **)error;
- (BOOL)insertTimeRanges:(NSArray<NSValue *> *)timeRanges ofTracks:(NSArray<AVAssetTrack *> *)tracks atTime:(CMTime)startTime error:(NSError **)error;
- (void)insertEmptyTimeRange:(CMTimeRange)timeRange;
- (void)removeTimeRange:(CMTimeRange)timeRange;
- (void)scaleTimeRange:(CMTimeRange)timeRange toDuration:(CMTime)duration;
- (BOOL)validateTrackSegments:(NSArray<AVCompositionTrackSegment *> *)trackSegments error:(NSError **)outError;
- (void)addTrackAssociationToTrack:(AVCompositionTrack *)compositionTrack type:(AVTrackAssociationType)trackAssociationType;
- (void)removeTrackAssociationToTrack:(AVCompositionTrack *)compositionTrack type:(AVTrackAssociationType)trackAssociationType;
- (void)replaceFormatDescription:(CMFormatDescriptionRef)originalFormatDescription withFormatDescription:(nullable CMFormatDescriptionRef)replacementFormatDescription;
- (void)setNaturalTimeScale:(CMTimeScale)value;
- (void)setLanguageCode:(nullable NSString *)value;
- (void)setExtendedLanguageTag:(nullable NSString *)value;
- (void)setPreferredTransform:(CGAffineTransform)value;
- (void)setPreferredVolume:(float)value;
- (void)setSegments:(NSArray<AVCompositionTrackSegment *> *)segments;
@end

@interface AVComposition (FinchComposition)
- (instancetype)initWithFinchOptions:(nullable NSDictionary *)options;
- (AVMutableCompositionTrack *)_finchAddTrack:(AVMediaType)mediaType trackID:(CMPersistentTrackID)trackID;
- (void)_finchRemoveTrack:(AVCompositionTrack *)track;
@end

@interface AVMutableComposition (FinchComposition)
- (void)setNaturalSize:(CGSize)size;
@end

static CMTimeRange
intersection(CMTimeRange a, CMTimeRange b)
{
    if (!CMTIMERANGE_IS_VALID(a) || !CMTIMERANGE_IS_VALID(b))
        return kCMTimeRangeInvalid;
    if (CMTimeRangeContainsTimeRange(b, a))
        return a;
    if (CMTimeRangeContainsTimeRange(a, b))
        return b;
    CMTime start = CMTimeMaximum(a.start, b.start), end = CMTimeMinimum(CMTimeRangeGetEnd(a), CMTimeRangeGetEnd(b));
    if (CMTimeCompare(end, start) <= 0)
        return kCMTimeRangeInvalid;
    return CMTimeRangeFromTimeToTime(start, end);
}

/* A segment with other times: the same media, or as empty. */
static AVCompositionTrackSegment *
retimed(AVCompositionTrackSegment *segment, CMTimeRange source, CMTimeRange target)
{
    if (segment.empty)
        return [[AVCompositionTrackSegment alloc] initWithTimeRange:target];
    return [[AVCompositionTrackSegment alloc] initWithURL:segment.sourceURL trackID:segment.sourceTrackID sourceTimeRange:source
                                          targetTimeRange:target];
}

static BOOL
set_error(NSError **error, NSInteger code)
{
    if (error)
        *error = AVFError(code, nil);
    return NO;
}

@implementation AVCompositionTrackSegment {
    CMTimeMapping _timeMapping;
    BOOL _empty;
    NSURL *_sourceURL;
    CMPersistentTrackID _sourceTrackID;
}

+ (instancetype)compositionTrackSegmentWithURL:(NSURL *)URL trackID:(CMPersistentTrackID)trackID
                               sourceTimeRange:(CMTimeRange)sourceTimeRange targetTimeRange:(CMTimeRange)targetTimeRange
{
    return [[self alloc] initWithURL:URL trackID:trackID sourceTimeRange:sourceTimeRange targetTimeRange:targetTimeRange];
}

+ (instancetype)compositionTrackSegmentWithTimeRange:(CMTimeRange)timeRange
{
    return [[self alloc] initWithTimeRange:timeRange];
}

- (instancetype)initWithURL:(NSURL *)URL trackID:(CMPersistentTrackID)trackID
            sourceTimeRange:(CMTimeRange)sourceTimeRange targetTimeRange:(CMTimeRange)targetTimeRange
{
    if (!URL || !CMTIMERANGE_IS_VALID(sourceTimeRange) || !CMTIMERANGE_IS_VALID(targetTimeRange))
        return nil;
    CMTimeMapping mapping = { sourceTimeRange, targetTimeRange };
    if ((self = [super _finchInit])) {
        _timeMapping = mapping;
        _empty = NO;
        _sourceURL = [URL copy];
        _sourceTrackID = trackID;
    }
    return self;
}

- (instancetype)initWithTimeRange:(CMTimeRange)timeRange
{
    if (!CMTIMERANGE_IS_VALID(timeRange))
        return nil;
    CMTimeMapping mapping = { CMTimeRangeMake(kCMTimeInvalid, kCMTimeInvalid), timeRange };
    if ((self = [super _finchInit])) {
        _timeMapping = mapping;
        _empty = YES;
        _sourceTrackID = kCMPersistentTrackID_Invalid;
    }
    return self;
}

- (CMTimeMapping)timeMapping { return _timeMapping; }
- (BOOL)isEmpty { return _empty; }
- (NSURL *)sourceURL { return _sourceURL; }
- (CMPersistentTrackID)sourceTrackID { return _sourceTrackID; }

@end

static NSData *
format_description_data(CMFormatDescriptionRef description)
{
    if (!description)
        return nil;
    CMBlockBufferRef buffer = NULL;
    OSStatus status = noErr;
    if (CMFormatDescriptionGetMediaType(description) == kCMMediaType_Video)
        status = CMVideoFormatDescriptionCopyAsBigEndianImageDescriptionBlockBuffer(kCFAllocatorDefault,
            (CMVideoFormatDescriptionRef)description, kCFStringEncodingUTF8, NULL, &buffer);
    else if (CMFormatDescriptionGetMediaType(description) == kCMMediaType_Audio)
        status = CMAudioFormatDescriptionCopyAsBigEndianSoundDescriptionBlockBuffer(kCFAllocatorDefault,
            (CMAudioFormatDescriptionRef)description, NULL, &buffer);
    else
        return nil;
    if (status != noErr || !buffer)
        return nil;
    size_t size = CMBlockBufferGetDataLength(buffer);
    NSMutableData *data = [NSMutableData dataWithLength:size];
    status = CMBlockBufferCopyDataBytes(buffer, 0, size, data.mutableBytes);
    CFRelease(buffer);
    return status == noErr ? data : nil;
}

static CMFormatDescriptionRef
format_description_from_data(NSString *key, NSCoder *coder)
{
    NSData *data = [coder decodeObjectOfClass:[NSData class] forKey:key];
    if (!data.length)
        return NULL;
    int32_t mediaType = [coder decodeInt32ForKey:[key stringByAppendingString:@"Type"]];
    CMFormatDescriptionRef description = NULL;
    OSStatus status;
    if (mediaType == kCMMediaType_Video)
        status = CMVideoFormatDescriptionCreateFromBigEndianImageDescriptionData(kCFAllocatorDefault, data.bytes, data.length,
            kCFStringEncodingUTF8, NULL, (CMVideoFormatDescriptionRef *)&description);
    else if (mediaType == kCMMediaType_Audio)
        status = CMAudioFormatDescriptionCreateFromBigEndianSoundDescriptionData(kCFAllocatorDefault, data.bytes, data.length,
            NULL, (CMAudioFormatDescriptionRef *)&description);
    else
        return NULL;
    return status == noErr ? description : NULL;
}

@interface AVCompositionTrackFormatDescriptionReplacement (FinchComposition)
- (instancetype)initWithFinchOriginal:(CMFormatDescriptionRef)original replacement:(CMFormatDescriptionRef)replacement;
@end

@implementation AVCompositionTrackFormatDescriptionReplacement {
    CMFormatDescriptionRef _originalFormatDescription;
    CMFormatDescriptionRef _replacementFormatDescription;
}

+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)initWithFinchOriginal:(CMFormatDescriptionRef)original replacement:(CMFormatDescriptionRef)replacement
{
    if ((self = [super init])) {
        _originalFormatDescription = original ? CFRetain(original) : NULL;
        _replacementFormatDescription = replacement ? CFRetain(replacement) : NULL;
    }
    return self;
}
- (instancetype)initWithCoder:(NSCoder *)coder
{
    CMFormatDescriptionRef original = format_description_from_data(@"original", coder);
    if (!original)
        return nil;
    CMFormatDescriptionRef replacement = format_description_from_data(@"replacement", coder);
    self = [self initWithFinchOriginal:original replacement:replacement];
    CFRelease(original);
    if (replacement)
        CFRelease(replacement);
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder
{
    CMFormatDescriptionRef values[] = { _originalFormatDescription, _replacementFormatDescription };
    NSString *keys[] = { @"original", @"replacement" };
    for (NSUInteger i = 0; i < 2; i++) {
        CMFormatDescriptionRef value = values[i];
        NSData *data = format_description_data(value);
        if (data) {
            [coder encodeObject:data forKey:keys[i]];
            [coder encodeInt32:CMFormatDescriptionGetMediaType(value) forKey:[keys[i] stringByAppendingString:@"Type"]];
        }
    }
}
- (void)dealloc
{
    if (_originalFormatDescription)
        CFRelease(_originalFormatDescription);
    if (_replacementFormatDescription)
        CFRelease(_replacementFormatDescription);
}
- (CMFormatDescriptionRef)originalFormatDescription { return _originalFormatDescription; }
- (CMFormatDescriptionRef)replacementFormatDescription { return _replacementFormatDescription; }
@end

@implementation AVCompositionTrack {
    __weak AVComposition *_finchComposition;
    AVMediaType _finchMediaType;
    CMPersistentTrackID _finchTrackID;
    NSMutableArray<AVCompositionTrackSegment *> *_finchSegments;
    NSMapTable<AVCompositionTrackSegment *, AVAssetTrack *> *_finchSources;
    NSMutableArray<AVCompositionTrackFormatDescriptionReplacement *> *_finchReplacements;
    NSMutableDictionary<AVTrackAssociationType, NSHashTable<AVCompositionTrack *> *> *_finchAssociations;
    NSString *_finchLanguageCode;
    NSString *_finchExtendedLanguageTag;
    CGAffineTransform _finchTransform;
    float _finchVolume;
    CMTimeScale _finchNaturalTimeScale;
    BOOL _finchEnabled;
}

- (instancetype)initWithFinchComposition:(AVComposition *)composition mediaType:(AVMediaType)mediaType trackID:(CMPersistentTrackID)trackID
{
    if ((self = [super _finchInit])) {
        _finchComposition = composition;
        _finchMediaType = [mediaType copy];
        _finchTrackID = trackID;
        _finchSegments = [NSMutableArray array];
        _finchSources = [NSMapTable strongToStrongObjectsMapTable];
        _finchReplacements = [NSMutableArray array];
        _finchAssociations = [NSMutableDictionary dictionary];
        _finchTransform = CGAffineTransformIdentity;
        _finchVolume = 1.0f;
        _finchEnabled = YES;
    }
    return self;
}

- (AVAsset *)asset { return _finchComposition; }
- (CMPersistentTrackID)trackID { return _finchTrackID; }
- (AVMediaType)mediaType { return _finchMediaType; }
- (NSArray<AVCompositionTrackSegment *> *)segments { return [_finchSegments copy]; }
- (NSArray<AVCompositionTrackFormatDescriptionReplacement *> *)formatDescriptionReplacements { return [_finchReplacements copy]; }

- (CMTimeRange)timeRange
{
    if (!_finchSegments.count)
        return kCMTimeRangeInvalid;
    CMTime end = CMTimeRangeGetEnd(_finchSegments.lastObject.timeMapping.target);
    return CMTimeRangeFromTimeToTime(kCMTimeZero, end);
}

- (AVCompositionTrackSegment *)segmentForTrackTime:(CMTime)trackTime
{
    if (!_finchSegments.count)
        return nil;
    AVCompositionTrackSegment *nearest = _finchSegments.firstObject;
    double nearestDistance = DBL_MAX;
    for (AVCompositionTrackSegment *segment in _finchSegments) {
        CMTimeRange range = segment.timeMapping.target;
        if (CMTimeRangeContainsTime(range, trackTime))
            return segment;
        double start = CMTimeGetSeconds(range.start), end = CMTimeGetSeconds(CMTimeRangeGetEnd(range));
        double time = CMTimeGetSeconds(trackTime);
        double distance = time < start ? start - time : time > end ? time - end : 0;
        if (distance < nearestDistance) {
            nearest = segment;
            nearestDistance = distance;
        }
    }
    return nearest;
}

- (AVAssetTrack *)_finchSourceForSegment:(AVCompositionTrackSegment *)segment
{
    AVAssetTrack *track = [_finchSources objectForKey:segment];
    if (!track && segment.sourceURL) {
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:segment.sourceURL options:nil];
        track = [asset trackWithTrackID:segment.sourceTrackID];
        if (track)
            [_finchSources setObject:track forKey:segment];
    }
    return track;
}

- (AVAssetTrack *)_finchFirstSource
{
    for (AVCompositionTrackSegment *segment in _finchSegments) {
        AVAssetTrack *track = [self _finchSourceForSegment:segment];
        if (track)
            return track;
    }
    return nil;
}

/* Whether another track's media can go on in this one: an empty track, or one with the same media or formats. */
- (BOOL)_finchTakesTrack:(AVAssetTrack *)track
{
    if (![_finchMediaType isEqualToString:track.mediaType])
        return NO;
    AVAssetTrack *source = [self _finchFirstSource];
    if (!source || source == track)
        return YES;
    if ([source.asset isKindOfClass:AVURLAsset.class] && [track.asset isKindOfClass:AVURLAsset.class] && source.trackID == track.trackID &&
        [((AVURLAsset *)source.asset).URL isEqual:((AVURLAsset *)track.asset).URL])
        return YES;
    return track.formatDescriptions.count && [self.formatDescriptions isEqual:track.formatDescriptions];
}

- (NSArray *)formatDescriptions
{
    NSMutableArray *descriptions = [NSMutableArray array];
    for (AVCompositionTrackSegment *segment in _finchSegments)
        for (id description in [self _finchSourceForSegment:segment].formatDescriptions ?: @[])
            if (![descriptions containsObject:description])
                [descriptions addObject:description];
    return descriptions;
}

- (BOOL)isPlayable { return self.formatDescriptions.count > 0; }
- (BOOL)isDecodable { return self.playable; }
- (BOOL)isEnabled { return _finchEnabled; }
- (void)setEnabled:(BOOL)value { _finchEnabled = value; }
- (BOOL)isSelfContained
{
    for (AVCompositionTrackSegment *segment in _finchSegments)
        if (!segment.empty && !segment.sourceURL.isFileURL)
            return NO;
    return YES;
}
- (long long)totalSampleDataLength { return 0; }
- (CMTimeScale)naturalTimeScale
{
    if (_finchNaturalTimeScale > 0)
        return _finchNaturalTimeScale;
    CMTimeScale sourceScale = [self _finchFirstSource].naturalTimeScale;
    return sourceScale > 0 ? sourceScale : 600;
}
- (void)setNaturalTimeScale:(CMTimeScale)value { _finchNaturalTimeScale = MAX(0, value); }
- (NSString *)languageCode { return _finchLanguageCode ?: [self _finchFirstSource].languageCode; }
- (void)setLanguageCode:(NSString *)value { _finchLanguageCode = [value copy]; }
- (NSString *)extendedLanguageTag { return _finchExtendedLanguageTag ?: [self _finchFirstSource].extendedLanguageTag; }
- (void)setExtendedLanguageTag:(NSString *)value { _finchExtendedLanguageTag = [value copy]; }
- (CGAffineTransform)preferredTransform
{
    return CGAffineTransformIsIdentity(_finchTransform) ? [self _finchFirstSource].preferredTransform : _finchTransform;
}
- (void)setPreferredTransform:(CGAffineTransform)value { _finchTransform = value; }
- (float)preferredVolume { return _finchVolume; }
- (void)setPreferredVolume:(float)value { _finchVolume = value; }
- (CGSize)naturalSize { return [self _finchFirstSource].naturalSize; }
/* The sources' frames over the time they play in. */
- (float)nominalFrameRate
{
    double frames = 0, seconds = 0;
    for (AVCompositionTrackSegment *segment in _finchSegments) {
        AVAssetTrack *source = segment.empty ? nil : [self _finchSourceForSegment:segment];
        if (!source)
            continue;
        frames += source.nominalFrameRate * CMTimeGetSeconds(segment.timeMapping.source.duration);
        seconds += CMTimeGetSeconds(segment.timeMapping.target.duration);
    }
    return seconds > 0 ? (float)(frames / seconds) : 0;
}
- (float)estimatedDataRate
{
    double bits = 0, seconds = 0;
    for (AVCompositionTrackSegment *segment in _finchSegments) {
        AVAssetTrack *source = segment.empty ? nil : [self _finchSourceForSegment:segment];
        if (!source)
            continue;
        bits += source.estimatedDataRate * CMTimeGetSeconds(segment.timeMapping.source.duration);
        seconds += CMTimeGetSeconds(segment.timeMapping.target.duration);
    }
    return seconds > 0 ? (float)(bits / seconds) : 0;
}
- (CMTime)minFrameDuration { return [self _finchFirstSource].minFrameDuration; }
- (BOOL)requiresFrameReordering { return NO; }
- (BOOL)hasAudioSampleDependencies { return NO; }
- (CMTime)samplePresentationTimeForTrackTime:(CMTime)trackTime
{
    AVCompositionTrackSegment *segment = [self segmentForTrackTime:trackTime];
    if (!segment || segment.empty)
        return kCMTimeInvalid;
    CMTime sourceTime = CMTimeMapTimeFromRangeToRange(trackTime, segment.timeMapping.target, segment.timeMapping.source);
    AVAssetTrack *source = [self _finchSourceForSegment:segment];
    return source ? [source samplePresentationTimeForTrackTime:sourceTime] : sourceTime;
}
- (BOOL)hasMediaCharacteristic:(AVMediaCharacteristic)characteristic
{
    for (AVCompositionTrackSegment *segment in _finchSegments) {
        AVAssetTrack *source = [self _finchSourceForSegment:segment];
        if (source && [source hasMediaCharacteristic:characteristic])
            return YES;
    }
    if ([characteristic isEqualToString:AVMediaCharacteristicVisual])
        return [_finchMediaType isEqualToString:AVMediaTypeVideo];
    if ([characteristic isEqualToString:AVMediaCharacteristicAudible])
        return [_finchMediaType isEqualToString:AVMediaTypeAudio];
    if ([characteristic isEqualToString:AVMediaCharacteristicLegible])
        return [_finchMediaType isEqualToString:AVMediaTypeText] || [_finchMediaType isEqualToString:AVMediaTypeSubtitle] ||
               [_finchMediaType isEqualToString:AVMediaTypeClosedCaption];
    return NO;
}
- (NSArray<AVMetadataItem *> *)metadata { return [self _finchFirstSource].metadata ?: @[]; }
- (NSArray<AVMetadataItem *> *)commonMetadata { return [self _finchFirstSource].commonMetadata ?: @[]; }
- (NSArray<AVMetadataFormat> *)availableMetadataFormats { return [self _finchFirstSource].availableMetadataFormats ?: @[]; }
- (NSArray<AVMetadataItem *> *)metadataForFormat:(AVMetadataFormat)format
{
    return [[self _finchFirstSource] metadataForFormat:format] ?: @[];
}
- (NSArray<AVTrackAssociationType> *)availableTrackAssociationTypes { return _finchAssociations.allKeys; }
- (NSArray<AVAssetTrack *> *)associatedTracksOfType:(AVTrackAssociationType)type
{
    return [_finchAssociations[type] allObjects] ?: @[];
}
- (BOOL)canProvideSampleCursors
{
    for (AVCompositionTrackSegment *segment in _finchSegments)
        if ([self _finchSourceForSegment:segment].canProvideSampleCursors)
            return YES;
    return NO;
}

- (BOOL)validateTrackSegments:(NSArray<AVCompositionTrackSegment *> *)trackSegments error:(NSError **)outError
{
    CMTime expected = kCMTimeZero;
    for (AVCompositionTrackSegment *segment in trackSegments) {
        CMTimeRange target = segment.timeMapping.target;
        if (!CMTIMERANGE_IS_VALID(target) || CMTimeCompare(target.duration, kCMTimeZero) <= 0) {
            if (outError)
                *outError = AVFError(AVErrorInvalidCompositionTrackSegmentDuration, nil);
            return NO;
        }
        if (CMTimeCompare(target.start, expected) != 0) {
            if (outError)
                *outError = AVFError(AVErrorCompositionTrackSegmentsNotContiguous, nil);
            return NO;
        }
        if (!segment.empty && (!CMTIME_IS_VALID(segment.timeMapping.source.start) ||
                               !CMTIME_IS_VALID(segment.timeMapping.source.duration) ||
                               CMTimeCompare(segment.timeMapping.source.duration, kCMTimeZero) <= 0)) {
            if (outError)
                *outError = AVFError(AVErrorInvalidCompositionTrackSegmentSourceDuration, nil);
            return NO;
        }
        expected = CMTimeRangeGetEnd(target);
    }
    if (outError)
        *outError = nil;
    return YES;
}

- (void)setSegments:(NSArray<AVCompositionTrackSegment *> *)segments
{
    NSError *error = nil;
    if (![self validateTrackSegments:segments error:&error])
        return;
    _finchSegments = [segments mutableCopy] ?: [NSMutableArray array];
    _finchSources = [NSMapTable strongToStrongObjectsMapTable];
}

- (void)_finchReplaceSegmentAtIndex:(NSUInteger)index with:(NSArray<AVCompositionTrackSegment *> *)pieces
{
    AVAssetTrack *source = [_finchSources objectForKey:_finchSegments[index]];
    [_finchSources removeObjectForKey:_finchSegments[index]];
    [_finchSegments replaceObjectsInRange:NSMakeRange(index, 1) withObjectsFromArray:pieces];
    if (source)
        for (AVCompositionTrackSegment *piece in pieces)
            [_finchSources setObject:source forKey:piece];
}

/* The index of the first segment from a time on; the segment that the time is in is cut in two. */
- (NSUInteger)_finchCutAtTime:(CMTime)time
{
    for (NSUInteger i = 0; i < _finchSegments.count; i++) {
        AVCompositionTrackSegment *segment = _finchSegments[i];
        CMTimeRange target = segment.timeMapping.target, source = segment.timeMapping.source;
        if (CMTimeCompare(target.start, time) >= 0)
            return i;
        CMTime end = CMTimeRangeGetEnd(target);
        if (CMTimeCompare(end, time) <= 0)
            continue;
        CMTimeRange before = CMTimeRangeFromTimeToTime(target.start, time), after = CMTimeRangeFromTimeToTime(time, end);
        CMTimeRange first = source, second = source;
        if (!segment.empty) {
            CMTime at = CMTimeMapTimeFromRangeToRange(time, target, source);
            first = CMTimeRangeFromTimeToTime(source.start, at);
            second = CMTimeRangeFromTimeToTime(at, CMTimeRangeGetEnd(source));
        }
        [self _finchReplaceSegmentAtIndex:i with:@[ retimed(segment, first, before), retimed(segment, second, after) ]];
        return i + 1;
    }
    return _finchSegments.count;
}

/* Segments one after the other again after an edit, and gaps next to each other made one. */
- (void)_finchJoinSegments
{
    CMTime at = kCMTimeZero;
    for (NSUInteger i = 0; i < _finchSegments.count; i++) {
        AVCompositionTrackSegment *segment = _finchSegments[i];
        CMTimeRange target = segment.timeMapping.target;
        CMTime duration = target.duration;
        while (segment.empty && i + 1 < _finchSegments.count && _finchSegments[i + 1].empty) {
            duration = CMTimeAdd(duration, _finchSegments[i + 1].timeMapping.target.duration);
            [_finchSegments removeObjectAtIndex:i + 1];
        }
        if (CMTimeCompare(target.start, at) != 0 || CMTimeCompare(target.duration, duration) != 0)
            [self _finchReplaceSegmentAtIndex:i with:@[ retimed(segment, segment.timeMapping.source, CMTimeRangeMake(at, duration)) ]];
        at = CMTimeRangeGetEnd(_finchSegments[i].timeMapping.target);
    }
}

- (void)_finchInsertSegment:(AVCompositionTrackSegment *)segment sourceTrack:(AVAssetTrack *)sourceTrack
{
    CMTime time = segment.timeMapping.target.start, end = _finchSegments.count ? CMTimeRangeGetEnd(self.timeRange) : kCMTimeZero;
    if (CMTimeCompare(end, time) < 0)
        [_finchSegments addObject:[[AVCompositionTrackSegment alloc] initWithTimeRange:CMTimeRangeFromTimeToTime(end, time)]];
    [_finchSegments insertObject:segment atIndex:[self _finchCutAtTime:time]];
    if (sourceTrack)
        [_finchSources setObject:sourceTrack forKey:segment];
    [self _finchJoinSegments];
}

- (void)_finchInsertEmptyRange:(CMTimeRange)range
{
    [self _finchInsertSegment:[[AVCompositionTrackSegment alloc] initWithTimeRange:range] sourceTrack:nil];
}

- (void)_finchRemoveRange:(CMTimeRange)range
{
    NSUInteger first = [self _finchCutAtTime:range.start], end = [self _finchCutAtTime:CMTimeRangeGetEnd(range)];
    for (NSUInteger i = first; i < end; i++)
        [_finchSources removeObjectForKey:_finchSegments[i]];
    [_finchSegments removeObjectsInRange:NSMakeRange(first, end - first)];
    [self _finchJoinSegments];
}

- (void)_finchScaleRange:(CMTimeRange)range toDuration:(CMTime)newDuration
{
    if (!CMTIMERANGE_IS_VALID(range) || !CMTIME_IS_NUMERIC(newDuration) || CMTimeCompare(range.duration, kCMTimeZero) <= 0)
        return;
    if (CMTimeCompare(newDuration, kCMTimeZero) <= 0) {
        [self _finchRemoveRange:range];
        return;
    }
    NSUInteger first = [self _finchCutAtTime:range.start], end = [self _finchCutAtTime:CMTimeRangeGetEnd(range)];
    for (NSUInteger i = first; i < end; i++) {
        AVCompositionTrackSegment *segment = _finchSegments[i];
        CMTimeRange target = segment.timeMapping.target;
        CMTime duration = CMTimeRangeEqual(target, range) ? newDuration
                                                        : CMTimeMultiplyByFloat64(target.duration, CMTimeGetSeconds(newDuration) / CMTimeGetSeconds(range.duration));
        [self _finchReplaceSegmentAtIndex:i with:@[ retimed(segment, segment.timeMapping.source, CMTimeRangeMake(target.start, duration)) ]];
    }
    [self _finchJoinSegments];
}

- (BOOL)_finchInsertTrack:(AVAssetTrack *)track timeRange:(CMTimeRange)timeRange atTime:(CMTime)time error:(NSError **)error
{
    if (!track || !CMTIMERANGE_IS_VALID(timeRange) || CMTimeCompare(timeRange.duration, kCMTimeZero) <= 0)
        return set_error(error, AVErrorInvalidCompositionTrackSegmentDuration);
    if (!CMTIME_IS_VALID(time))
        time = _finchSegments.count ? CMTimeRangeGetEnd(self.timeRange) : kCMTimeZero;
    if (CMTimeCompare(time, kCMTimeZero) < 0)
        return set_error(error, AVErrorInvalidCompositionTrackSegmentSourceStartTime);
    if ([track isKindOfClass:AVCompositionTrack.class]) {
        /* a composition's track brings its own sources */
        AVCompositionTrack *other = (AVCompositionTrack *)track;
        CMTime at = time;
        for (AVCompositionTrackSegment *segment in other.segments) {
            CMTimeRange target = segment.timeMapping.target, piece = intersection(target, timeRange);
            if (!CMTIMERANGE_IS_VALID(piece))
                continue;
            CMTimeRange source = segment.timeMapping.source;
            if (!segment.empty && !CMTimeRangeEqual(piece, target))
                source = CMTimeRangeFromTimeToTime(CMTimeMapTimeFromRangeToRange(piece.start, target, source),
                                                   CMTimeMapTimeFromRangeToRange(CMTimeRangeGetEnd(piece), target, source));
            CMTimeRange placed = CMTimeRangeMake(at, piece.duration);
            [self _finchInsertSegment:retimed(segment, source, placed)
                          sourceTrack:segment.empty ? nil : [other _finchSourceForSegment:segment]];
            at = CMTimeRangeGetEnd(placed);
        }
        if (error)
            *error = nil;
        return YES;
    }
    NSURL *URL = [track.asset isKindOfClass:[AVURLAsset class]] ? [(AVURLAsset *)track.asset URL] : nil;
    if (!URL)
        return set_error(error, AVErrorNoSourceTrack);
    AVCompositionTrackSegment *segment = [[AVCompositionTrackSegment alloc] initWithURL:URL trackID:track.trackID sourceTimeRange:timeRange
                                                                        targetTimeRange:CMTimeRangeMake(time, timeRange.duration)];
    if (!segment)
        return set_error(error, AVErrorInvalidCompositionTrackSegmentSourceDuration);
    [self _finchInsertSegment:segment sourceTrack:track];
    if (error)
        *error = nil;
    return YES;
}

- (void)insertEmptyTimeRange:(CMTimeRange)timeRange
{
    if (!CMTIMERANGE_IS_VALID(timeRange) || CMTimeCompare(timeRange.duration, kCMTimeZero) <= 0)
        return;
    [self _finchInsertEmptyRange:timeRange];
}
- (void)removeTimeRange:(CMTimeRange)timeRange
{
    if (CMTIMERANGE_IS_VALID(timeRange) && CMTimeCompare(timeRange.duration, kCMTimeZero) > 0)
        [self _finchRemoveRange:timeRange];
}
- (void)scaleTimeRange:(CMTimeRange)timeRange toDuration:(CMTime)duration
{
    [self _finchScaleRange:timeRange toDuration:duration];
}
- (BOOL)insertTimeRange:(CMTimeRange)timeRange ofTrack:(AVAssetTrack *)track atTime:(CMTime)startTime error:(NSError **)error
{
    return [self _finchInsertTrack:track timeRange:timeRange atTime:startTime error:error];
}
- (BOOL)insertTimeRanges:(NSArray<NSValue *> *)timeRanges ofTracks:(NSArray<AVAssetTrack *> *)tracks atTime:(CMTime)startTime error:(NSError **)error
{
    if (timeRanges.count != tracks.count)
        return set_error(error, AVErrorInvalidCompositionTrackSegmentDuration);
    if (!CMTIME_IS_VALID(startTime))
        startTime = _finchSegments.count ? CMTimeRangeGetEnd(self.timeRange) : kCMTimeZero;
    CMTime offset = kCMTimeZero;
    for (NSUInteger i = 0; i < timeRanges.count; i++) {
        CMTimeRange range = timeRanges[i].CMTimeRangeValue;
        if (![self _finchInsertTrack:tracks[i] timeRange:range atTime:CMTimeAdd(startTime, offset) error:error])
            return NO;
        offset = CMTimeAdd(offset, range.duration);
    }
    return YES;
}
- (void)_finchAssociateTrack:(AVCompositionTrack *)track withType:(AVTrackAssociationType)type
{
    if (!track || track == self || !type.length)
        return;
    NSHashTable *tracks = _finchAssociations[type];
    if (!tracks) {
        tracks = [NSHashTable hashTableWithOptions:NSPointerFunctionsStrongMemory];
        _finchAssociations[type] = tracks;
    }
    [tracks addObject:track];
}
- (void)addTrackAssociationToTrack:(AVCompositionTrack *)track type:(AVTrackAssociationType)type
{
    if (![track isKindOfClass:[AVCompositionTrack class]] || track.asset != self.asset)
        return;
    [self _finchAssociateTrack:track withType:type];
    [(AVCompositionTrack *)track _finchAssociateTrack:self withType:type];
}
- (void)removeTrackAssociationToTrack:(AVCompositionTrack *)track type:(AVTrackAssociationType)type
{
    [_finchAssociations[type] removeObject:track];
    if ([track isKindOfClass:[AVCompositionTrack class]])
        [((AVCompositionTrack *)track)->_finchAssociations[type] removeObject:self];
}
- (void)replaceFormatDescription:(CMFormatDescriptionRef)originalFormatDescription withFormatDescription:(CMFormatDescriptionRef)replacementFormatDescription
{
    if (!originalFormatDescription)
        return;
    NSUInteger index = [_finchReplacements indexOfObjectPassingTest:^BOOL(AVCompositionTrackFormatDescriptionReplacement *item, NSUInteger idx, BOOL *stop) {
        (void)idx;
        (void)stop;
        return CFEqual(item.originalFormatDescription, originalFormatDescription);
    }];
    AVCompositionTrackFormatDescriptionReplacement *replacement =
        [[AVCompositionTrackFormatDescriptionReplacement alloc] initWithFinchOriginal:originalFormatDescription replacement:replacementFormatDescription];
    if (!replacement)
        return;
    if (index == NSNotFound)
        [_finchReplacements addObject:replacement];
    else
        _finchReplacements[index] = replacement;
}
- (id)copyWithZone:(NSZone *)zone { return self; }
@end

@implementation AVMutableCompositionTrack
- (void)addTrackAssociationToTrack:(AVCompositionTrack *)track type:(AVTrackAssociationType)type
{
    [super addTrackAssociationToTrack:track type:type];
}
- (void)removeTrackAssociationToTrack:(AVCompositionTrack *)track type:(AVTrackAssociationType)type
{
    [super removeTrackAssociationToTrack:track type:type];
}
- (BOOL)insertTimeRange:(CMTimeRange)timeRange ofTrack:(AVAssetTrack *)track atTime:(CMTime)startTime error:(NSError **)error
{
    return [super insertTimeRange:timeRange ofTrack:track atTime:startTime error:error];
}
- (BOOL)insertTimeRanges:(NSArray<NSValue *> *)timeRanges ofTracks:(NSArray<AVAssetTrack *> *)tracks atTime:(CMTime)startTime error:(NSError **)error
{
    return [super insertTimeRanges:timeRanges ofTracks:tracks atTime:startTime error:error];
}
- (void)insertEmptyTimeRange:(CMTimeRange)timeRange { [super insertEmptyTimeRange:timeRange]; }
- (void)removeTimeRange:(CMTimeRange)timeRange { [super removeTimeRange:timeRange]; }
- (void)scaleTimeRange:(CMTimeRange)timeRange toDuration:(CMTime)duration { [super scaleTimeRange:timeRange toDuration:duration]; }
- (BOOL)validateTrackSegments:(NSArray<AVCompositionTrackSegment *> *)segments error:(NSError **)error
{
    return [super validateTrackSegments:segments error:error];
}
- (void)replaceFormatDescription:(CMFormatDescriptionRef)originalFormatDescription withFormatDescription:(CMFormatDescriptionRef)replacementFormatDescription
{
    [super replaceFormatDescription:originalFormatDescription withFormatDescription:replacementFormatDescription];
}
@dynamic enabled, naturalTimeScale, languageCode, extendedLanguageTag, preferredTransform, preferredVolume, segments;
@end

@implementation AVComposition {
    NSMutableArray<AVMutableCompositionTrack *> *_finchTracks;
    NSDictionary *_finchURLAssetOptions;
    CGSize _finchNaturalSize;
}

- (instancetype)init { return [self initWithFinchOptions:nil]; }
- (instancetype)initWithFinchOptions:(NSDictionary *)options
{
    if ((self = [super init])) {
        _finchTracks = [NSMutableArray array];
        _finchURLAssetOptions = [options copy] ?: @{};
    }
    return self;
}
- (NSArray<AVCompositionTrack *> *)tracks { return [_finchTracks copy]; }
- (NSDictionary *)URLAssetInitializationOptions { return _finchURLAssetOptions; }
- (CGSize)naturalSize
{
    if (!CGSizeEqualToSize(_finchNaturalSize, CGSizeZero))
        return _finchNaturalSize;
    for (AVCompositionTrack *track in _finchTracks)
        if ([track.mediaType isEqualToString:AVMediaTypeVideo])
            return track.naturalSize;
    return CGSizeZero;
}
- (void)setNaturalSize:(CGSize)size { _finchNaturalSize = size; }
- (CMTime)duration
{
    CMTime end = kCMTimeZero;
    for (AVCompositionTrack *track in _finchTracks)
        if (track.segments.count && CMTimeCompare(CMTimeRangeGetEnd(track.timeRange), end) > 0)
            end = CMTimeRangeGetEnd(track.timeRange);
    return end;
}
- (BOOL)isPlayable
{
    for (AVCompositionTrack *track in _finchTracks)
        if (track.playable)
            return YES;
    return NO;
}
- (BOOL)isReadable { return self.playable; }
- (BOOL)isExportable { return self.playable; }
- (BOOL)isComposable { return self.playable; }
- (BOOL)hasProtectedContent { return NO; }
- (BOOL)providesPreciseDurationAndTiming { return YES; }
- (CMPersistentTrackID)unusedTrackID
{
    CMPersistentTrackID highest = 0;
    for (AVCompositionTrack *track in _finchTracks)
        highest = MAX(highest, track.trackID);
    return highest < INT32_MAX - 1 ? highest + 2 : INT32_MAX;
}
- (AVMutableCompositionTrack *)_finchAddTrack:(AVMediaType)mediaType trackID:(CMPersistentTrackID)trackID
{
    if (trackID == kCMPersistentTrackID_Invalid) {
        trackID = 1;
        while ([self trackWithTrackID:trackID])
            trackID++;
    } else if ([self trackWithTrackID:trackID]) {
        return nil;
    }
    AVMutableCompositionTrack *track = [[AVMutableCompositionTrack alloc] initWithFinchComposition:self mediaType:mediaType trackID:trackID];
    if (track)
        [_finchTracks addObject:track];
    return track;
}
- (void)_finchRemoveTrack:(AVCompositionTrack *)track { [_finchTracks removeObjectIdenticalTo:(AVMutableCompositionTrack *)track]; }
- (AVCompositionTrack *)trackWithTrackID:(CMPersistentTrackID)trackID
{
    for (AVCompositionTrack *track in _finchTracks)
        if (track.trackID == trackID)
            return track;
    return nil;
}
- (AVMutableCompositionTrack *)addMutableTrackWithMediaType:(AVMediaType)mediaType preferredTrackID:(CMPersistentTrackID)preferredTrackID
{
    if (!mediaType.length)
        return nil;
    return [self _finchAddTrack:mediaType trackID:preferredTrackID];
}
- (void)removeTrack:(AVCompositionTrack *)track { [self _finchRemoveTrack:track]; }
- (AVMutableCompositionTrack *)mutableTrackCompatibleWithTrack:(AVAssetTrack *)track
{
    if (!track)
        return nil;
    for (AVMutableCompositionTrack *candidate in _finchTracks)
        if ([candidate _finchTakesTrack:track])
            return candidate;
    return [self addMutableTrackWithMediaType:track.mediaType preferredTrackID:kCMPersistentTrackID_Invalid];
}
- (BOOL)insertTimeRange:(CMTimeRange)timeRange ofAsset:(AVAsset *)asset atTime:(CMTime)startTime error:(NSError **)error
{
    if (!asset || !CMTIMERANGE_IS_VALID(timeRange) || CMTimeCompare(timeRange.duration, kCMTimeZero) <= 0 ||
        !CMTIME_IS_VALID(startTime) || CMTimeCompare(startTime, kCMTimeZero) < 0)
        return set_error(error, AVErrorInvalidCompositionTrackSegmentDuration);
    NSMutableSet<AVCompositionTrack *> *used = [NSMutableSet set];
    for (AVAssetTrack *source in asset.tracks) {
        CMTimeRange available = intersection(timeRange, source.timeRange);
        if (!CMTIMERANGE_IS_VALID(available))
            continue;
        AVMutableCompositionTrack *target = nil;
        for (AVMutableCompositionTrack *candidate in _finchTracks)
            if (![used containsObject:candidate] && [candidate _finchTakesTrack:source]) {
                target = candidate;
                break;
            }
        if (!target) {
            target = [self addMutableTrackWithMediaType:source.mediaType preferredTrackID:kCMPersistentTrackID_Invalid];
            target.naturalTimeScale = source.naturalTimeScale;
            target.languageCode = source.languageCode;
            target.extendedLanguageTag = source.extendedLanguageTag;
            target.preferredTransform = source.preferredTransform;
            target.preferredVolume = source.preferredVolume;
        }
        [used addObject:target];
        CMTime lead = CMTimeSubtract(available.start, timeRange.start), rest = CMTimeSubtract(timeRange.duration, available.duration);
        BOOL last = !CMTIMERANGE_IS_VALID(target.timeRange) || CMTimeCompare(CMTimeRangeGetEnd(target.timeRange), startTime) <= 0;
        if (![target _finchInsertTrack:source timeRange:available atTime:CMTimeAdd(startTime, lead) error:error])
            return NO;
        if (!last) {        /* what was after the time moves by the whole range */
            if (CMTimeCompare(lead, kCMTimeZero) > 0)
                [target _finchInsertEmptyRange:CMTimeRangeMake(startTime, lead)];
            rest = CMTimeSubtract(rest, lead);
            if (CMTimeCompare(rest, kCMTimeZero) > 0)
                [target _finchInsertEmptyRange:CMTimeRangeMake(CMTimeAdd(startTime, CMTimeAdd(lead, available.duration)), rest)];
        }
    }
    for (AVMutableCompositionTrack *track in _finchTracks)
        if (![used containsObject:track] && CMTIMERANGE_IS_VALID(track.timeRange) &&
            CMTimeCompare(CMTimeRangeGetEnd(track.timeRange), startTime) > 0)
            [track _finchInsertEmptyRange:CMTimeRangeMake(startTime, timeRange.duration)];
    if (error)
        *error = nil;
    return YES;
}
- (void)insertTimeRange:(CMTimeRange)timeRange ofAsset:(AVAsset *)asset atTime:(CMTime)startTime completionHandler:(void (^)(NSError *))completionHandler
{
    NSError *error = nil;
    [self insertTimeRange:timeRange ofAsset:asset atTime:startTime error:&error];
    if (completionHandler)
        dispatch_async(dispatch_get_main_queue(), ^{ completionHandler(error); });
}
- (void)insertEmptyTimeRange:(CMTimeRange)timeRange
{
    for (AVMutableCompositionTrack *track in _finchTracks)
        [track insertEmptyTimeRange:timeRange];
}
- (void)removeTimeRange:(CMTimeRange)timeRange
{
    for (AVMutableCompositionTrack *track in _finchTracks)
        [track removeTimeRange:timeRange];
}
- (void)scaleTimeRange:(CMTimeRange)timeRange toDuration:(CMTime)duration
{
    for (AVMutableCompositionTrack *track in _finchTracks)
        [track scaleTimeRange:timeRange toDuration:duration];
}
- (id)copyWithZone:(NSZone *)zone
{
    AVComposition *copy = [[AVComposition alloc] initWithFinchOptions:_finchURLAssetOptions];
    copy->_finchNaturalSize = _finchNaturalSize;
    for (AVMutableCompositionTrack *track in _finchTracks) {
        AVMutableCompositionTrack *newTrack = [copy _finchAddTrack:track.mediaType trackID:track.trackID];
        newTrack.naturalTimeScale = track.naturalTimeScale;
        newTrack.languageCode = track.languageCode;
        newTrack.extendedLanguageTag = track.extendedLanguageTag;
        newTrack.preferredTransform = track.preferredTransform;
        newTrack.preferredVolume = track.preferredVolume;
        newTrack.enabled = track.enabled;
        newTrack.segments = track.segments;
    }
    return copy;
}
- (id)mutableCopyWithZone:(NSZone *)zone
{
    AVMutableComposition *copy = [[AVMutableComposition alloc] initWithFinchOptions:_finchURLAssetOptions];
    copy.naturalSize = _finchNaturalSize;
    for (AVMutableCompositionTrack *track in _finchTracks) {
        AVMutableCompositionTrack *newTrack = [copy _finchAddTrack:track.mediaType trackID:track.trackID];
        newTrack.naturalTimeScale = track.naturalTimeScale;
        newTrack.languageCode = track.languageCode;
        newTrack.extendedLanguageTag = track.extendedLanguageTag;
        newTrack.preferredTransform = track.preferredTransform;
        newTrack.preferredVolume = track.preferredVolume;
        newTrack.enabled = track.enabled;
        newTrack.segments = track.segments;
    }
    return copy;
}
@end

@implementation AVMutableComposition
@dynamic naturalSize;
+ (instancetype)composition { return [[self alloc] init]; }
+ (instancetype)compositionWithURLAssetInitializationOptions:(NSDictionary *)options
{
    return [[self alloc] initWithFinchOptions:options];
}
@end
