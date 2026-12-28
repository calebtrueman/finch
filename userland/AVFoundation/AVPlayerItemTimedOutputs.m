/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVPlayerItemLegibleOutput and AVPlayerItemMetadataOutput: an item's subtitles and its
 * timed metadata, told to a delegate as they come up (or earlier, by the advance interval).
 * Both read their tracks' samples from the file. Subtitles are QuickTime text and 3GPP
 * timed text, given as plain strings (Apple's add the styles the file has), and any other
 * kind whose subtype was asked for, given as sample buffers; metadata is boxed ('mebx').
 */
#import "AVFTimeline.h"
#import <AVFoundation/AVMediaSelectionGroup.h>

@interface AVPlayerItemOutput (FinchItem)
- (AVPlayerItem *)_finchItem;
@end

@interface AVPlayerItem (FinchTimedOutputs)
- (CMTime)_finchStoredTime;
@end

@interface AVMediaSelectionOption (FinchTimedOutputs)
- (AVAssetTrack *)_finchTrack;
@end

@interface AVAssetTrack (FinchTimedOutputs)
- (AVFTrack *)_finchTrack;
@end

/* One sample, when it is on. */
@interface AVFTimedSample : NSObject {
@public
    AVFSegment *segment;
    AVFSample sample;
    CMTimeRange range;
}
- (NSData *)data;
@end
@implementation AVFTimedSample
- (NSData *)data
{
    NSData *file = AVFDataOfSample(segment->track, &sample, sample.size, segment->data);
    return file && sample.offset + sample.size <= file.length ? [file subdataWithRange:NSMakeRange((NSUInteger)sample.offset, sample.size)] : nil;
}
@end

/* A track's samples by the track's time; asked for again as time goes on, it gives those that have newly come up. */
@interface AVFTimedTrack : NSObject
- (instancetype)initWithTrack:(AVAssetTrack *)track;
- (NSArray<AVFTimedSample *> *)samplesAt:(CMTime)time until:(CMTime)horizon jumped:(BOOL *)jumped;
@end

@implementation AVFTimedTrack {
    NSArray<AVFTimedSample *> *_samples;
    NSUInteger _next;
    CMTime _last;
}

- (instancetype)initWithTrack:(AVAssetTrack *)track
{
    if (!(self = [super init]))
        return nil;
    _last = kCMTimeInvalid;
    NSMutableArray *samples = [NSMutableArray array];
    for (AVFSegment *s in AVFSegmentsOfTrack(track)) {
        if (s->empty)
            continue;
        for (size_t i = 0; i < s->track->sampleCount; i++) {
            AVFTimedSample *t = [AVFTimedSample new];
            t->segment = s;
            t->sample = AVFSampleAt(s->track, i);
            CMTime start = CMTimeMake(t->sample.decodeTime + t->sample.compositionOffset, (int32_t)s->track->timescale);
            CMTimeRange media = CMTimeRangeGetIntersection(CMTimeRangeMake(start, CMTimeMake(t->sample.duration, start.timescale)), s->source);
            if (CMTIMERANGE_IS_EMPTY(media))
                continue;
            t->range = CMTimeRangeFromTimeToTime([s trackTimeOf:media.start], [s trackTimeOf:CMTimeRangeGetEnd(media)]);
            [samples addObject:t];
        }
    }
    _samples = samples;
    return self;
}

- (NSArray<AVFTimedSample *> *)samplesAt:(CMTime)time until:(CMTime)horizon jumped:(BOOL *)jumped
{
    /* (time that goes back, or on by more than a moment, was moved) */
    *jumped = CMTIME_IS_VALID(_last) && (CMTimeCompare(time, _last) < 0 || CMTimeGetSeconds(CMTimeSubtract(time, _last)) > 1);
    if (*jumped || !CMTIME_IS_VALID(_last))
        for (_next = 0; _next < _samples.count && CMTimeCompare(CMTimeRangeGetEnd(_samples[_next]->range), time) <= 0;)
            _next++;
    _last = time;
    NSMutableArray *up = [NSMutableArray array];
    for (; _next < _samples.count && CMTimeCompare(_samples[_next]->range.start, horizon) <= 0; _next++)
        [up addObject:_samples[_next]];
    return up;
}

@end

static CMTime
horizon_of(CMTime time, NSTimeInterval advance)
{
    return advance > 0 ? CMTimeAdd(time, CMTimeMakeWithSeconds(advance, 600)) : time;
}

#pragma mark - Subtitles

@implementation AVPlayerItemLegibleOutput {
    NSArray<NSNumber *> *_fsubtypes;
    __weak id<AVPlayerItemLegibleOutputPushDelegate> _fdelegate;
    dispatch_queue_t _fdelegateQueue;
    NSTimeInterval _fadvance;
    AVPlayerItemLegibleOutputTextStylingResolution _fstyling;
    AVAssetTrack *_ftrack;
    AVFTimedTrack *_ftimed;
}

- (instancetype)init { return [self initWithMediaSubtypesForNativeRepresentation:@[]]; }

- (instancetype)initWithMediaSubtypesForNativeRepresentation:(NSArray<NSNumber *> *)subtypes
{
    if ((self = [super init])) {
        _fsubtypes = [subtypes copy];
        _fstyling = AVPlayerItemLegibleOutputTextStylingResolutionDefault;
    }
    return self;
}

- (void)setDelegate:(id<AVPlayerItemLegibleOutputPushDelegate>)delegate queue:(dispatch_queue_t)queue
{
    @synchronized(self) {
        _fdelegate = delegate;
        _fdelegateQueue = queue;
    }
}
- (id<AVPlayerItemLegibleOutputPushDelegate>)delegate { return _fdelegate; }
- (dispatch_queue_t)delegateQueue { return _fdelegateQueue; }
- (NSTimeInterval)advanceIntervalForDelegateInvocation { return _fadvance; }
- (void)setAdvanceIntervalForDelegateInvocation:(NSTimeInterval)interval { _fadvance = interval; }
- (AVPlayerItemLegibleOutputTextStylingResolution)textStylingResolution { return _fstyling; }
- (void)setTextStylingResolution:(AVPlayerItemLegibleOutputTextStylingResolution)resolution { _fstyling = [resolution copy]; }

/* A sample of text is its length and its characters, with what styles there are after them. */
static NSAttributedString *
text_of(NSData *data)
{
    const uint8_t *p = data.bytes;
    if (data.length < 2)
        return nil;
    NSUInteger length = (NSUInteger)p[0] << 8 | p[1];
    if (!length || length > data.length - 2)
        return nil;
    BOOL wide = length >= 2 && ((p[2] == 0xfe && p[3] == 0xff) || (p[2] == 0xff && p[3] == 0xfe));
    NSString *s = [[NSString alloc] initWithBytes:p + 2 length:length encoding:wide ? NSUTF16StringEncoding : NSUTF8StringEncoding];
    return s ? [[NSAttributedString alloc] initWithString:s] : nil;
}

static CMSampleBufferRef
sample_buffer(AVFTimedSample *t, NSData *data)
{
    CMBlockBufferRef block = NULL;
    CMSampleBufferRef buffer = NULL;
    if (CMBlockBufferCreateWithMemoryBlock(NULL, NULL, data.length, NULL, NULL, 0, data.length, kCMBlockBufferAssureMemoryNowFlag, &block) != noErr)
        return NULL;
    CMBlockBufferReplaceDataBytes(data.bytes, block, 0, data.length);
    CMSampleTimingInfo timing = {t->range.duration, t->range.start, kCMTimeInvalid};
    size_t size = data.length;
    CMSampleBufferCreateReady(NULL, block, (__bridge CMFormatDescriptionRef)t->segment->track->formatDescriptions[t->sample.description], 1, 1, &timing, 1, &size, &buffer);
    CFRelease(block);
    return buffer;
}

- (void)_finchItemTimeMoved
{
    AVPlayerItem *item = [self _finchItem];
    id<AVPlayerItemLegibleOutputPushDelegate> delegate;
    dispatch_queue_t queue;
    @synchronized(self) {
        delegate = _fdelegate;
        queue = _fdelegateQueue ?: dispatch_get_main_queue();
    }
    if (!item || !delegate)
        return;
    AVMediaSelectionGroup *group = [item.asset mediaSelectionGroupForMediaCharacteristic:AVMediaCharacteristicLegible];
    AVAssetTrack *track = group ? [[item.currentMediaSelection selectedMediaOptionInMediaSelectionGroup:group] _finchTrack] : nil;
    BOOL jumped = NO;
    if (track.trackID != _ftrack.trackID || !track) {
        jumped = _ftrack != nil;
        _ftrack = track;
        _ftimed = track ? [[AVFTimedTrack alloc] initWithTrack:track] : nil;
    }
    CMTime time = [item _finchStoredTime];
    BOOL moved = NO;
    NSArray<AVFTimedSample *> *samples = [_ftimed samplesAt:time until:horizon_of(time, _fadvance) jumped:&moved];
    if ((jumped || moved) && [delegate respondsToSelector:@selector(outputSequenceWasFlushed:)])
        dispatch_async(queue, ^{ [delegate outputSequenceWasFlushed:self]; });
    if (![delegate respondsToSelector:@selector(legibleOutput:didOutputAttributedStrings:nativeSampleBuffers:forItemTime:)])
        return;
    for (AVFTimedSample *t in samples) {
        NSArray *descriptions = t->segment->track->formatDescriptions;
        NSData *data = [t data];
        if (!data || t->sample.description >= descriptions.count)
            continue;
        FourCharCode kind = CMFormatDescriptionGetMediaSubType((__bridge CMFormatDescriptionRef)descriptions[t->sample.description]);
        NSMutableArray *strings = [NSMutableArray array], *buffers = [NSMutableArray array];
        if ([_fsubtypes containsObject:@(kind)]) {
            id buffer = CFBridgingRelease(sample_buffer(t, data));
            if (buffer)
                [buffers addObject:buffer];
        } else if (kind == kCMSubtitleFormatType_3GText || kind == kCMTextFormatType_QTText) {
            NSAttributedString *text = text_of(data);
            if (text)
                [strings addObject:text];
        } else {
            continue;
        }
        CMTime start = t->range.start;
        dispatch_async(queue, ^{
            [delegate legibleOutput:self didOutputAttributedStrings:strings nativeSampleBuffers:buffers forItemTime:start];
        });
    }
}

@end

#pragma mark - Metadata

@implementation AVPlayerItemMetadataOutput {
    NSArray<NSString *> *_fidentifiers;
    __weak id<AVPlayerItemMetadataOutputPushDelegate> _fdelegate;
    dispatch_queue_t _fdelegateQueue;
    NSTimeInterval _fadvance;
    NSMapTable<AVPlayerItemTrack *, AVFTimedTrack *> *_ftracks;
}

- (instancetype)init { return [self initWithIdentifiers:nil]; }

- (instancetype)initWithIdentifiers:(NSArray<NSString *> *)identifiers
{
    if ((self = [super init])) {
        _fidentifiers = [identifiers copy];
        _ftracks = [NSMapTable strongToStrongObjectsMapTable];
    }
    return self;
}

- (void)setDelegate:(id<AVPlayerItemMetadataOutputPushDelegate>)delegate queue:(dispatch_queue_t)queue
{
    @synchronized(self) {
        _fdelegate = delegate;
        _fdelegateQueue = queue;
    }
}
- (id<AVPlayerItemMetadataOutputPushDelegate>)delegate { return _fdelegate; }
- (dispatch_queue_t)delegateQueue { return _fdelegateQueue; }
- (NSTimeInterval)advanceIntervalForDelegateInvocation { return _fadvance; }
- (void)setAdvanceIntervalForDelegateInvocation:(NSTimeInterval)interval { _fadvance = interval; }

static uint32_t
be32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

/* A value of one of the types whose values are objects of their own; else its bytes. */
static id
value_of(NSData *data, NSString *type)
{
    const uint8_t *p = data.bytes;
    if ([type isEqualToString:(id)kCMMetadataBaseDataType_UTF8])
        return [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding];
    if ([type isEqualToString:(id)kCMMetadataBaseDataType_UTF16])
        return [[NSString alloc] initWithData:data encoding:NSUTF16BigEndianStringEncoding];
    uint64_t bits = 0;
    for (NSUInteger i = 0; i < data.length && i < 8; i++)
        bits = bits << 8 | p[i];
    BOOL is = NO, isUnsigned = NO;
    for (NSString *t in @[ (id)kCMMetadataBaseDataType_SInt8, (id)kCMMetadataBaseDataType_SInt16, (id)kCMMetadataBaseDataType_SInt32, (id)kCMMetadataBaseDataType_SInt64 ])
        is |= [t isEqualToString:type];
    for (NSString *t in @[ (id)kCMMetadataBaseDataType_UInt8, (id)kCMMetadataBaseDataType_UInt16, (id)kCMMetadataBaseDataType_UInt32, (id)kCMMetadataBaseDataType_UInt64 ])
        isUnsigned |= [t isEqualToString:type];
    if (isUnsigned && data.length <= 8)
        return @(bits);
    if (is && data.length && data.length <= 8) {
        int unused = 64 - 8 * (int)data.length;
        return @((int64_t)(bits << unused) >> unused);
    }
    if ([type isEqualToString:(id)kCMMetadataBaseDataType_Float32] && data.length == 4) {
        uint32_t b = (uint32_t)bits;
        float f;
        memcpy(&f, &b, sizeof f);
        return @(f);
    }
    if ([type isEqualToString:(id)kCMMetadataBaseDataType_Float64] && data.length == 8) {
        double d;
        memcpy(&d, &bits, sizeof d);
        return @(d);
    }
    return data;
}

/* A boxed sample: values, each with its size and the number its key has in the format. */
- (NSArray<AVMetadataItem *> *)itemsIn:(NSData *)data format:(CMMetadataFormatDescriptionRef)format range:(CMTimeRange)range
{
    NSMutableArray *items = [NSMutableArray array];
    const uint8_t *p = data.bytes;
    for (size_t at = 0; at + 8 <= data.length;) {
        uint32_t size = be32(p + at), localID = be32(p + at + 4);
        if (size < 8 || size > data.length - at)
            break;
        NSDictionary *key = (__bridge NSDictionary *)CMMetadataFormatDescriptionGetKeyWithLocalID(format, localID);
        NSString *identifier = nil;
        id name = key[(id)kCMMetadataFormatDescriptionKey_Value], space = key[(id)kCMMetadataFormatDescriptionKey_Namespace];
        if ([name isKindOfClass:[NSData class]])
            name = [[NSString alloc] initWithData:name encoding:NSUTF8StringEncoding];
        if ([space isKindOfClass:[NSNumber class]])
            space = AVFKeyString([space unsignedIntValue]);
        if (name && space)
            identifier = [AVMetadataItem identifierForKey:name keySpace:space];
        if (identifier && (!_fidentifiers.count || [_fidentifiers containsObject:identifier])) {
            AVMutableMetadataItem *item = [AVMutableMetadataItem metadataItem];
            NSString *type = key[(id)kCMMetadataFormatDescriptionKey_ConformingDataTypes][0] ?: (id)kCMMetadataBaseDataType_RawData;
            NSDictionary *described = key[(id)kCMMetadataFormatDescriptionKey_DataType];
            if ([described isKindOfClass:[NSString class]])
                type = (NSString *)described;
            item.identifier = identifier;
            item.dataType = type;
            item.extendedLanguageTag = key[(id)kCMMetadataFormatDescriptionKey_LanguageTag];
            item.time = range.start;
            item.duration = range.duration;
            item.value = value_of([data subdataWithRange:NSMakeRange(at + 8, size - 8)], type);
            [items addObject:[item copy]];
        }
        at += size;
    }
    return items;
}

- (void)_finchItemTimeMoved
{
    AVPlayerItem *item = [self _finchItem];
    id<AVPlayerItemMetadataOutputPushDelegate> delegate;
    dispatch_queue_t queue;
    @synchronized(self) {
        delegate = _fdelegate;
        queue = _fdelegateQueue ?: dispatch_get_main_queue();
    }
    if (!item || !delegate)
        return;
    CMTime time = [item _finchStoredTime];
    BOOL flushed = NO;
    for (AVPlayerItemTrack *track in item.tracks) {
        if (!track.enabled || ![track.assetTrack.mediaType isEqualToString:AVMediaTypeMetadata])
            continue;
        AVFTimedTrack *timed = [_ftracks objectForKey:track];
        if (!timed)
            [_ftracks setObject:timed = [[AVFTimedTrack alloc] initWithTrack:track.assetTrack] forKey:track];
        BOOL jumped = NO;
        NSArray<AVFTimedSample *> *samples = [timed samplesAt:time until:horizon_of(time, _fadvance) jumped:&jumped];
        if (jumped && !flushed && [delegate respondsToSelector:@selector(outputSequenceWasFlushed:)]) {
            flushed = YES;
            dispatch_async(queue, ^{ [delegate outputSequenceWasFlushed:self]; });
        }
        NSMutableArray *groups = [NSMutableArray array];
        for (AVFTimedSample *t in samples) {
            NSArray *descriptions = t->segment->track->formatDescriptions;
            NSData *data = [t data];
            if (!data || t->sample.description >= descriptions.count)
                continue;
            CMFormatDescriptionRef format = (__bridge CMFormatDescriptionRef)descriptions[t->sample.description];
            if (CMFormatDescriptionGetMediaSubType(format) != kCMMetadataFormatType_Boxed)
                continue;
            [groups addObject:[[AVTimedMetadataGroup alloc] initWithItems:[self itemsIn:data format:format range:t->range] timeRange:t->range]];
        }
        if (groups.count && [delegate respondsToSelector:@selector(metadataOutput:didOutputTimedMetadataGroups:fromPlayerItemTrack:)])
            dispatch_async(queue, ^{ [delegate metadataOutput:self didOutputTimedMetadataGroups:groups fromPlayerItemTrack:track]; });
    }
}

@end
