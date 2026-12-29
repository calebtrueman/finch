/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVAssetReader and AVAssetReaderTrackOutput over Finch's movie reader. As Apple's
 * (macOS 26.4, avreader-test.m):
 *   - Without output settings a track's samples come as they are stored: video a sample
 *     a buffer, the first marked ResetDecoderBeforeDecoding, after an EditBoundary marker
 *     at the start of the range; audio a chunk a buffer (PCM cut to the range). Then
 *     DrainAfterDecoding, for video PostNotificationWhenConsumed (from the range's end
 *     onwards), and EmptyMedia at the range's end (with PermanentEmptyMedia for video, and
 *     for audio read over less than the whole asset).
 *     A track of edits or segments (a composition's) starts each with an EditBoundary (and
 *     the samples before it that its first are decoded from, marked DoNotDisplay), ends it
 *     with DrainAfterDecoding, and has EmptyMedia where nothing plays; output times are the
 *     track's. Compressed audio comes a segment a buffer, with what to trim.
 *   - With output settings video is decoded to pixel buffers in the order shown, its
 *     buffers' durations left invalid; audio is converted (AudioToolbox) to the linear PCM
 *     asked for, 8192 frames a buffer, gaps silent and segments at another speed stretched.
 *     Decoded outputs carry no markers.
 *   - The reader completes when every output has given its last buffer; outputs can't
 *     be added once it has started (NSInternalInconsistencyException). An asset that
 *     can't be read gives no reader, and its error.
 */
#import "AVFTimeline.h"
#import <math.h>

@interface AVURLAsset (FinchReading)
- (AVFMovie *)_finchMovie;
- (NSError *)_finchError;
@end

@interface AVAssetTrack (FinchReading)
- (AVFTrack *)_finchTrack;
@end

@interface AVAssetReaderOutput ()
- (void)_finchStartWithReader:(AVAssetReader *)reader movie:(AVFMovie *)movie range:(CMTimeRange)range;
- (BOOL)_finchFinished;
- (BOOL)_finchHasStarted;
- (AVAssetReader *)_finchReader;
- (void)_finchQueueSampleBuffer:(CMSampleBufferRef)sampleBuffer;
@end

#pragma mark - Sample buffers

static CMSampleBufferRef
marker(CMTime pts, CFStringRef key, CFTypeRef value)
{
    CMSampleTimingInfo t = {kCMTimeZero, pts, kCMTimeInvalid};
    CMSampleBufferRef sb = NULL;
    CMSampleBufferCreate(NULL, NULL, true, NULL, NULL, NULL, 0, CMTIME_IS_VALID(pts), &t, 0, NULL, &sb);
    if (sb && key)
        CMSetAttachment(sb, key, value, kCMAttachmentMode_ShouldPropagate);
    return sb;
}

static CMBlockBufferRef
block_of(NSData *file, uint64_t offset, size_t size)
{
    CMBlockBufferRef bb = NULL;
    if (offset + size > file.length)
        return NULL;
    if (CMBlockBufferCreateWithMemoryBlock(NULL, NULL, size, NULL, NULL, 0, size, kCMBlockBufferAssureMemoryNowFlag, &bb))
        return NULL;
    CMBlockBufferReplaceDataBytes((const uint8_t *)file.bytes + offset, bb, 0, size);
    return bb;
}

#pragma mark - Outputs

@implementation AVAssetReaderOutput {
@protected
    NSMutableArray *_queue;     /* CMSampleBufferRef, prepared */
    __weak AVAssetReader *_reader;
    BOOL _started, _finished, _copies;
    BOOL _random, _final;       /* ranges can be asked for again; that is over */
    BOOL _drained, _failing;    /* all that was asked for has been read; what was asked for can't be */
    BOOL _again, _lastRange;    /* reading what was asked for later; the last range of it */
    NSMutableArray<NSValue *> *_ranges; /* still to read */
    BOOL _startedRange;
    AVFMovie *_startMovie;
}

- (instancetype)init
{
    if ((self = [super init]))
        _copies = YES;
    return self;
}

- (NSString *)mediaType { return nil; }
- (BOOL)alwaysCopiesSampleData { return _copies; }
- (void)setAlwaysCopiesSampleData:(BOOL)flag { _copies = flag; }
- (BOOL)supportsRandomAccess { return _random; }
- (void)setSupportsRandomAccess:(BOOL)flag
{
    if (_started)
        [NSException raise:NSInternalInconsistencyException format:@"*** -[%@ %@] cannot be called after reading has started", self.class, NSStringFromSelector(_cmd)];
    _random = flag;
}

- (void)resetForReadingTimeRanges:(NSArray<NSValue *> *)timeRanges
{
    NSString *wrong = nil, *early = nil;
    if (!timeRanges)
        wrong = @"invalid parameter not satisfying: timeRanges != nil";
    CMTime over = kCMTimeNegativeInfinity;
    for (NSValue *v in timeRanges) {
        if (wrong)
            break;
        if (![v isKindOfClass:NSValue.class])
            wrong = @"Each entry in timeRanges must be an instance of NSValue";
        else if (!CMTIME_IS_NUMERIC(v.CMTimeRangeValue.start))
            wrong = @"Start time of each time range must be numeric - see CMTIME_IS_NUMERIC";
        else if (CMTimeCompare(v.CMTimeRangeValue.start, over) < 0)
            wrong = @"Start time of each time range must be greater than or equal to the end time of the previous time range";
        else
            over = CMTimeRangeGetEnd(v.CMTimeRangeValue);
    }
    if (wrong)
        [NSException raise:NSInvalidArgumentException format:@"*** -[%@ %@] %@", self.class, NSStringFromSelector(_cmd), wrong];
    if (!_started)
        early = @"cannot be called before reading has started";
    else if (!_drained && _reader.status == AVAssetReaderStatusReading)
        early = @"cannot be called until all samples have been read (i.e. copyNextSampleBuffer returns NULL)";
    else if (!_random)
        early = @"cannot be called without setting supportsRandomAccess to YES";
    else if (_final)
        early = @"cannot be called after calling markConfigurationAsFinal";
    else if (_reader.status == AVAssetReaderStatusFailed)
        early = @"cannot be called after the asset reader has entered a failure state";
    if (early)
        [NSException raise:NSInternalInconsistencyException format:@"*** -[%@ %@] %@", self.class, NSStringFromSelector(_cmd), early];
    _again = YES;
    _drained = NO;
    _failing = !timeRanges.count;
    _ranges = [timeRanges mutableCopy];
}

- (void)markConfigurationAsFinal
{
    _final = YES;
    if (_drained)
        [self _finchFinish];
}

- (void)_finchFinish
{
    _finished = YES;
    [_reader performSelector:@selector(_finchOutputFinished)];
}

/* The next range that was asked for; NO after the last. */
- (BOOL)_finchReadNextRange
{
    if (!_ranges.count)
        return NO;
    CMTimeRange range = _ranges[0].CMTimeRangeValue;
    [_ranges removeObjectAtIndex:0];
    _lastRange = !_ranges.count;
    [self _finchStartWithReader:_reader movie:_startMovie range:range];
    return _reader.status == AVAssetReaderStatusReading;
}

- (BOOL)_finchFinished { return _finished || !_started; }
- (BOOL)_finchHasStarted { return _started; }
- (AVAssetReader *)_finchReader { return _reader; }
- (void)_finchQueueSampleBuffer:(CMSampleBufferRef)sampleBuffer
{
    if (sampleBuffer)
        [_queue addObject:(__bridge id)sampleBuffer];
}

- (void)_finchStartWithReader:(AVAssetReader *)reader movie:(AVFMovie *)movie range:(CMTimeRange)range
{
    _reader = reader;
    _startMovie = movie;
    _started = YES;
    _queue = [NSMutableArray array];
}

/* More buffers for the queue; NO when there are none. */
- (BOOL)_finchFill { return NO; }

- (CMSampleBufferRef)copyNextSampleBuffer
{
    AVAssetReader *r = _reader;
    if (!_started || _finished || _drained || !r || r.status != AVAssetReaderStatusReading)
        return NULL;
    if (_failing) {
        [r performSelector:@selector(_finchFailWithError:) withObject:AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:-12405 userInfo:nil])];
        return NULL;
    }
    while (![_queue count] || (_again && !_startedRange))
        if (_again && !_startedRange) {
            _startedRange = [self _finchReadNextRange];
            if (!_startedRange)
                break;
        } else if (![self _finchFill]) {
            _startedRange = NO;
            if (!_again || !_ranges.count)
                break;
        }
    if (![_queue count]) {
        _startedRange = NO;
        _drained = YES;
        if (!_random || _final)
            [self _finchFinish];
        return NULL;
    }
    CMSampleBufferRef sb = (__bridge_retained CMSampleBufferRef)_queue[0];
    [_queue removeObjectAtIndex:0];
    return sb;
}

@end

static CMTime
media_time(AVFTrack *t, int64_t value)
{
    return CMTimeMake(value, (int32_t)t->timescale);
}

@implementation AVAssetReaderTrackOutput {
    AVAssetTrack *_ftrack;
    NSDictionary *_settings;
    AVAudioTimePitchAlgorithm _pitchAlgorithm;
    CMTimeRange _range;
    BOOL _wholeAsset, _video, _likeVideo; /* (metadata, text and time codes are read as pictures are) */
    NSArray<AVFSegment *> *_segments;       /* the range's */
    NSUInteger _segment;
    int _phase;                             /* within a segment: 0 before it, 1 its samples */
    BOOL _ended, _queuedAny, _afterGap, _reorders;
    size_t _next, _last;                    /* stored samples: the next, and the one after the last */
    NSMapTable<AVFTrack *, AVFVideoSource *> *_pictures;
    AVFVideoSource *_source;
    /* decoded sound */
    AVFAudioTimeline *_sound;
    AudioConverterRef _converter;
    AudioStreamBasicDescription _outFormat;
    CMAudioFormatDescriptionRef _outDesc;
    int64_t _audioFrame, _audioEnd, _batchStart;
    BOOL _nothing;                          /* a range of no length */
    BOOL _resumes, _resets;                 /* the next sample is the first of the last range, or of any, asked for later */
    BOOL _asStored;                         /* the samples come out as they are, no more at a time than when stored */
    NSMutableData *_frames;
}

+ (instancetype)assetReaderTrackOutputWithTrack:(AVAssetTrack *)track outputSettings:(NSDictionary<NSString *, id> *)outputSettings
{
    return [[self alloc] initWithTrack:track outputSettings:outputSettings];
}

- (instancetype)initWithTrack:(AVAssetTrack *)track outputSettings:(NSDictionary<NSString *, id> *)outputSettings
{
    if ([track.mediaType isEqualToString:AVMediaTypeAudio] && [outputSettings[AVFormatIDKey] unsignedIntValue] == kAudioFormatLinearPCM &&
        !outputSettings[AVLinearPCMIsFloatKey] != !outputSettings[AVLinearPCMBitDepthKey])
        [NSException raise:NSInvalidArgumentException
                    format:@"*** -[%@ %@] If one of AVLinearPCMIsFloatKey and AVLinearPCMBitDepthKey is specified, both must be specified",
                           NSStringFromClass(self.class), NSStringFromSelector(_cmd)];
    if ((self = [super init])) {
        _ftrack = track;
        _settings = [outputSettings copy];
        _pitchAlgorithm = AVAudioTimePitchAlgorithmSpectral;
        _pictures = [NSMapTable strongToStrongObjectsMapTable];
    }
    return self;
}

- (void)dealloc
{
    if (_converter)
        AudioConverterDispose(_converter);
    if (_outDesc)
        CFRelease(_outDesc);
}

- (AVAssetTrack *)track { return _ftrack; }
- (NSDictionary *)outputSettings { return _settings; }
- (NSString *)mediaType { return _ftrack.mediaType; }
- (AVAudioTimePitchAlgorithm)audioTimePitchAlgorithm { return _pitchAlgorithm; }
- (void)setAudioTimePitchAlgorithm:(AVAudioTimePitchAlgorithm)algorithm
{
    if (![@[ AVAudioTimePitchAlgorithmTimeDomain, AVAudioTimePitchAlgorithmSpectral, AVAudioTimePitchAlgorithmVarispeed ] containsObject:algorithm])
        [NSException raise:NSInvalidArgumentException format:@"The audio time pitch algorithm is invalid"];
    _pitchAlgorithm = [algorithm copy];
}

- (void)_finchStartWithReader:(AVAssetReader *)reader movie:(AVFMovie *)movie range:(CMTimeRange)range
{
    [super _finchStartWithReader:reader movie:movie range:range];
    _segment = _next = _last = 0;
    _phase = 0;
    _ended = _asStored = NO;
    _sound = nil;
    if (_converter)
        AudioConverterDispose(_converter);
    _converter = NULL;
    if (_outDesc)
        CFRelease(_outDesc);
    _outDesc = NULL;
    _likeVideo = ![_ftrack.mediaType isEqualToString:AVMediaTypeAudio];
    _video = [_ftrack.mediaType isEqualToString:AVMediaTypeVideo];
    _range = range;
    _wholeAsset = CMTIME_IS_POSITIVE_INFINITY(range.duration) || CMTimeCompare(CMTimeRangeGetEnd(range), reader.asset.duration) >= 0;
    NSArray<AVFSegment *> *segments = AVFSegmentsOfTrack(_ftrack);
    AVFTrack *stored = segments.count == 1 ? segments[0]->track : nil;
    if (stored && stored->readsWhole && ![_ftrack isKindOfClass:AVCompositionTrack.class]) {
        segments[0]->source = segments[0]->target = CMTimeRangeMake(kCMTimeZero, media_time(stored, (int64_t)stored->mediaDuration));
        if (stored->validFrames && _settings) {
            segments[0]->source = CMTimeRangeMake(media_time(stored, stored->validStart), media_time(stored, stored->validFrames));
            segments[0]->target.duration = segments[0]->source.duration;
        }
    }
    AVFSegment *last = segments.lastObject;
    if (last && last->track && (last->track->skipped || last->track->hidden) && ![_ftrack isKindOfClass:AVCompositionTrack.class]) {
        /* (what's read is what the edit says) */
        CMTime more = media_time(last->track, last->track->hidden);
        last->source.start = CMTimeAdd(last->source.start, media_time(last->track, last->track->skipped));
        last->source.duration = CMTimeAdd(last->source.duration, more);
        last->target.duration = CMTimeAdd(last->target.duration, more);
    }
    _segments = AVFSegmentsInRange(segments, range);
    _nothing = _again && !CMTIME_IS_INDEFINITE(range.duration) && CMTimeCompare(range.duration, kCMTimeZero) == 0;
    _resets = _again;
    _resumes = _again && _lastRange;
    _queuedAny = _again && !_likeVideo;
    if (_resumes && !_settings && (!_likeVideo || (!_segments.count && !_nothing))) {
        [self _finchQueueMarker:kCMSampleBufferAttachmentKey_ResumeOutput value:(__bridge CFTypeRef)@0 at:_likeVideo ? range.start : kCMTimeInvalid];
        _resumes = NO;
    }
    if (_settings && !_video)
        [self _finchSetUpConverter];
}

/* The track's end as a reading range sees it. */
- (CMTime)_finchEnd
{
    CMTime end = CMTimeRangeGetEnd(_ftrack.timeRange);
    AVFSegment *last = _wholeAsset ? _segments.lastObject : nil;
    if (last && last->track && last->track->hidden)
        end = CMTimeRangeGetEnd(last->target);
    if (!CMTIME_IS_POSITIVE_INFINITY(_range.duration) && CMTimeCompare(CMTimeRangeGetEnd(_range), end) < 0)
        end = CMTimeRangeGetEnd(_range);
    return end;
}

- (BOOL)_finchFill
{
    if (_settings)
        return _video ? [self _finchFillDecodedVideo] : [self _finchFillDecodedAudio];
    return [self _finchFillStored];
}

/* The time in the track of a time in a segment's media; a time that is the same in both comes back as it is. */
static CMTime
output_time(AVFSegment *s, CMTime time)
{
    if (CMTimeCompare(s->source.start, s->target.start) == 0 && s.speed == 1)
        return time;
    return [s trackTimeOf:time];
}

#pragma mark Stored samples

static CMFormatDescriptionRef
description_of(AVFTrack *t, uint32_t index)
{
    NSArray *all = t->formatDescriptions;
    return all.count ? (__bridge CMFormatDescriptionRef)all[index < all.count ? index : 0] : NULL;
}

static void
set_time(CMSampleBufferRef buffer, CFStringRef key, CMTime time)
{
    CFDictionaryRef d = CMTimeCopyAsDictionary(time, NULL);
    CMSetAttachment(buffer, key, d, kCMAttachmentMode_ShouldPropagate);
    CFRelease(d);
}

- (void)_finchSetAttachment:(CFStringRef)key on:(CMSampleBufferRef)buffer
{
    CMSetAttachment(buffer, key, kCFBooleanTrue, kCMAttachmentMode_ShouldPropagate);
}

/* Whether a picture is on screen in a segment. */
static BOOL
displayed(AVFSegment *s, const AVFSample *sample)
{
    int64_t pts = sample->decodeTime + sample->compositionOffset;
    return CMTimeCompare(media_time(s->track, pts), CMTimeRangeGetEnd(s->source)) < 0 &&
           CMTimeCompare(media_time(s->track, pts + sample->duration), s->source.start) > 0;
}

/* A file that is cut short is read up to where it ends. */
- (void)_finchStopShort
{
    _segment = _segments.count;
    _ended = YES;
}

/* The samples to read for a segment: those it shows, and what they are decoded from. */
- (void)_finchFindSamplesOf:(AVFSegment *)s
{
    AVFTrack *t = s->track;
    _next = _last = 0;
    _reorders = NO;
    BOOL any = NO;
    for (size_t i = 0; i < t->sampleCount; i++) {
        AVFSample sample = AVFSampleAt(t, i);
        _reorders = _reorders || sample.compositionOffset;
        if (displayed(s, &sample)) {
            if (!any)
                _next = i;
            any = YES;
            _last = i + 1;
        }
    }
    while (any && _next && !AVFSampleAt(t, _next).sync)
        _next--;
}

- (void)_finchQueueStoredVideo:(AVFSegment *)segment
{
    AVFTrack *t = segment->track;
    AVFSample s = AVFSampleAt(t, _next++);
    BOOL shown = displayed(segment, &s);
    BOOL disposable = (s.dependency & 0x0C) == 0x08;
    if (!shown && disposable)
        return;
    CMBlockBufferRef block = block_of(AVFDataOfSample(t, &s, s.size, segment->data), s.offset, s.size);
    if (!block && !s.file) {
        [self _finchStopShort];
        return;
    }
    CMTime pts = media_time(t, s.decodeTime + s.compositionOffset);
    CMSampleTimingInfo timing = {media_time(t, s.duration), pts, _reorders || t->hasDependencies ? media_time(t, s.decodeTime) : kCMTimeInvalid};
    size_t size = s.size;
    CMSampleBufferRef buffer = NULL;
    CMSampleBufferCreate(NULL, block, true, NULL, NULL, description_of(t, s.description), 1, 1, &timing, 1, &size, &buffer);
    if (block)
        CFRelease(block);
    if (!buffer)
        return;
    /* (as Apple's, every stored sample has its attachments dictionary) */
    CFArrayRef all = CMSampleBufferGetSampleAttachmentsArray(buffer, true);
    CFMutableDictionaryRef a = all && CFArrayGetCount(all) ? (CFMutableDictionaryRef)CFArrayGetValueAtIndex(all, 0) : NULL;
    if (a) {
        if (!s.sync)
            CFDictionarySetValue(a, kCMSampleAttachmentKey_NotSync, kCFBooleanTrue);
        if (t->hasDependencies) {
            CFDictionarySetValue(a, kCMSampleAttachmentKey_EarlierDisplayTimesAllowed, s.dependency & 0x40 ? kCFBooleanTrue : kCFBooleanFalse);
            if (s.dependency & 0x30)
                CFDictionarySetValue(a, kCMSampleAttachmentKey_DependsOnOthers, s.dependency & 0x10 ? kCFBooleanTrue : kCFBooleanFalse);
            if (disposable)
                CFDictionarySetValue(a, kCMSampleAttachmentKey_IsDependedOnByOthers, kCFBooleanFalse);
        }
        if (!shown)
            CFDictionarySetValue(a, kCMSampleAttachmentKey_DoNotDisplay, kCFBooleanTrue);
    }
    if (!_queuedAny)
        [self _finchSetAttachment:kCMSampleBufferAttachmentKey_ResetDecoderBeforeDecoding on:buffer];
    if (_resumes)
        CMSetAttachment(buffer, kCMSampleBufferAttachmentKey_ResumeOutput, (__bridge CFNumberRef)@0, kCMAttachmentMode_ShouldPropagate);
    _resumes = NO;
    if (shown && !_again) { /* (what's asked for later is given whole) */
        CMTime before = CMTimeSubtract(segment->source.start, pts);
        CMTime after = CMTimeSubtract(CMTimeAdd(pts, timing.duration), CMTimeRangeGetEnd(segment->source));
        if (CMTimeCompare(before, kCMTimeZero) > 0)
            set_time(buffer, kCMSampleBufferAttachmentKey_TrimDurationAtStart, before);
        if (CMTimeCompare(after, kCMTimeZero) > 0)
            set_time(buffer, kCMSampleBufferAttachmentKey_TrimDurationAtEnd, after);
    }
    CMTime out = _again && segment.speed == 1 ? CMTimeAdd(pts, CMTimeSubtract(segment->target.start, segment->source.start)) : output_time(segment, pts);
    if (CMTimeCompare(out, pts) != 0)
        CMSampleBufferSetOutputPresentationTimeStamp(buffer, out);
    if (CMTimeCompare(segment->source.duration, segment->target.duration) != 0) {
        double lasts = CMTimeGetSeconds(CMTimeSubtract(output_time(segment, CMTimeAdd(pts, timing.duration)), out));
        if (lasts > 0) {
            double speed = CMTimeGetSeconds(timing.duration) / lasts;
            CMSetAttachment(buffer, kCMSampleBufferAttachmentKey_SpeedMultiplier, (__bridge CFNumberRef)@(speed), kCMAttachmentMode_ShouldPropagate);
        }
    }
    [_queue addObject:(__bridge_transfer id)buffer];
    _queuedAny = YES;
}

/* Whether sound read together is enough before a sample: two seconds, and in a movie the rest of a chunk. */
static BOOL
full_batch(const AVFTrack *t, const AVFSample *first, const AVFSample *next)
{
    int64_t frames = next->decodeTime - first->decodeTime, enough = 2 * (int64_t)t->timescale;
    return t->soundFile ? frames > enough : frames >= enough && (!next->chunkSampleIndex || !next->chunkSampleCount);
}

/* Packets of compressed sound: a segment's in a few buffers, with one more to start the decoder on, and what to cut. */
- (void)_finchQueueStoredPackets:(AVFSegment *)segment
{
    AVFTrack *t = segment->track;
    size_t first = 0, end = t->sampleCount;
    CMTime stop = CMTimeRangeGetEnd(segment->source);
    if (t->implied) /* (the file's length counted it) */
        stop = CMTimeAdd(stop, media_time(t, t->implied));
    while (first + 1 < end && CMTimeCompare(media_time(t, AVFSampleAt(t, first).decodeTime + AVFSampleAt(t, first).duration), segment->source.start) <= 0)
        first++;
    while (end > first + 1 && CMTimeCompare(media_time(t, AVFSampleAt(t, end - 1).decodeTime), stop) >= 0)
        end--;
    if (t->gapless && _wholeAsset && _segment + 1 == _segments.count)
        end = t->sampleCount; /* (what follows the sound is cut off, not left out) */
    CMFormatDescriptionRef format = description_of(t, AVFSampleAt(t, first).description);
    FourCharCode codec = CMFormatDescriptionGetMediaSubType(format);
    BOOL low = codec == kAudioFormatMPEG4AAC_LD || codec == kAudioFormatMPEG4AAC_ELD;
    BOOL refreshes = low || codec == kAudioFormatMPEG4AAC || codec == kAudioFormatOpus || codec == kAudioFormatMPEGLayer3 || codec == 'vorb';
    const AudioStreamBasicDescription *fullest = refreshes ? AVFFullestFormat(format) : NULL;
    int refresh = fullest && (fullest->mFormatID == kAudioFormatMPEG4AAC_HE || fullest->mFormatID == kAudioFormatMPEG4AAC_HE_V2) ? 3 : 1;
    if (t->rolls)
        refresh = t->rolls;
    if (refreshes) {
        /* from the start of the media, when that is where the edit starts too */
        size_t edit = t->editCount > 1 && t->edits[0].mediaTime < 0; /* (after an empty one) */
        int64_t priming = t->editCount && t->edits[edit].mediaTime > 0 ? t->edits[edit].mediaTime : 0;
        if (!t->gapless && !t->soundFile && AVFAACPriming(codec))
            priming = MIN(priming, AVFAACPriming(codec));
        if (t->skipped) /* (with all of the packets that it's in) */
            priming = (priming + 1023) / 1024 * 1024 - 1;
        if (CMTimeCompare(segment->source.start, media_time(t, priming)) <= 0)
            first = 0;
        else
            first -= MIN(first, (size_t)refresh);
    }
    for (size_t at = first; at < end;) {
        AVFSample head = AVFSampleAt(t, at);
        size_t n = 1, bytes = head.size;
        for (AVFSample next; at + n < end; bytes += next.size, n++) {
            next = AVFSampleAt(t, at + n);
            if (next.description != head.description || (!t->soundFile && next.offset != head.offset + bytes) || next.file != head.file || full_batch(t, &head, &next))
                break;
        }
        BOOL cut = NO;
        for (size_t i = 0; i < n && !cut; i++) {
            const AVFSample s = AVFSampleAt(t, at + i);
            if (!s.file && !AVFDataOfSample(t, &s, s.size, segment->data)) {
                n = i, end = at + i;
                cut = YES;
                [self _finchStopShort];
            }
        }
        if (cut && !n)
            return;
        if (cut) {
            bytes = 0;
            for (size_t i = 0; i < n; i++)
                bytes += AVFSampleAt(t, at + i).size;
        }
        CMBlockBufferRef block = NULL;
        if (CMBlockBufferCreateWithMemoryBlock(NULL, NULL, bytes, NULL, NULL, 0, bytes, kCMBlockBufferAssureMemoryNowFlag, &block) != noErr)
            return;
        size_t offset = 0;
        NSMutableData *sizes = [NSMutableData dataWithLength:n * sizeof(size_t)];
        for (size_t i = 0; i < n; i++) {
            const AVFSample stored = AVFSampleAt(t, at + i), *s = &stored;
            NSData *file = AVFDataOfSample(t, s, s->size, segment->data);
            if (file)
                CMBlockBufferReplaceDataBytes((const uint8_t *)file.bytes + s->offset, block, offset, s->size);
            ((size_t *)sizes.mutableBytes)[i] = s->size;
            offset += s->size;
        }
        CMTime pts = media_time(t, AVFSampleAt(t, at).decodeTime);
        CMTime over = media_time(t, AVFSampleAt(t, at + n - 1).decodeTime + AVFSampleAt(t, at + n - 1).duration);
        CMSampleBufferRef buffer = NULL;
        format = description_of(t, AVFSampleAt(t, at).description);
        /* (one time for all, unless some last longer than others) */
        NSMutableData *times = [NSMutableData dataWithLength:n * sizeof(CMSampleTimingInfo)];
        CMSampleTimingInfo *timing = times.mutableBytes;
        BOOL alike = YES;
        for (size_t i = 0; i < n; i++) {
            AVFSample s = AVFSampleAt(t, at + i);
            timing[i].duration = media_time(t, s.duration);
            timing[i].presentationTimeStamp = timing[i].decodeTimeStamp = media_time(t, s.decodeTime);
            alike &= s.duration == head.duration;
        }
        CMSampleBufferCreateReady(NULL, block, format, (CMItemCount)n, alike ? 1 : (CMItemCount)n, timing, (CMItemCount)n, sizes.bytes, &buffer);
        CFRelease(block);
        if (!buffer)
            return;
        CMTime before = CMTimeSubtract(segment->source.start, pts), after = CMTimeSubtract(over, stop);
        if (CMTimeCompare(before, kCMTimeZero) > 0)
            set_time(buffer, kCMSampleBufferAttachmentKey_TrimDurationAtStart,
                     CMTimeConvertScale(before, (int32_t)t->timescale, kCMTimeRoundingMethod_RoundHalfAwayFromZero));
        if (CMTimeCompare(after, kCMTimeZero) > 0)
            set_time(buffer, kCMSampleBufferAttachmentKey_TrimDurationAtEnd,
                     CMTimeConvertScale(after, (int32_t)t->timescale, kCMTimeRoundingMethod_RoundHalfAwayFromZero));
        if (refreshes) {
            CFNumberRef packetsToRefresh = CFNumberCreate(NULL, kCFNumberIntType, &refresh);
            CMSetAttachment(buffer, kCMSampleBufferAttachmentKey_GradualDecoderRefresh, packetsToRefresh, kCMAttachmentMode_ShouldPropagate);
            CFRelease(packetsToRefresh);
            CMSetAttachment(buffer, CFSTR("IsGradualDecoderRefreshAuthoritative"), t->rolls ? kCFBooleanTrue : kCFBooleanFalse,
                            kCMAttachmentMode_ShouldPropagate);
        }
        if (_queuedAny && at == first) {
            [self _finchSetAttachment:kCMSampleBufferAttachmentKey_ResetDecoderBeforeDecoding on:buffer];
            if (_afterGap)
                [self _finchSetAttachment:kCMSampleBufferAttachmentKey_FillDiscontinuitiesWithSilence on:buffer];
        }
        double speed = segment.speed;
        if (speed != 1)
            CMSetAttachment(buffer, kCMSampleBufferAttachmentKey_SpeedMultiplier, (__bridge CFNumberRef)@(speed), kCMAttachmentMode_ShouldPropagate);
        CMSampleBufferSetOutputPresentationTimeStamp(buffer, CMTimeCompare(before, kCMTimeZero) > 0 ? segment->target.start : output_time(segment, pts));
        [_queue addObject:(__bridge_transfer id)buffer];
        _queuedAny = YES;
        at += n;
    }
}

/* PCM (or any sound stored in frames): a buffer of the samples stored together, cut to the segment. */
- (void)_finchQueueStoredFrames:(AVFSegment *)segment
{
    AVFTrack *t = segment->track;
    AVFSample s0 = AVFSampleAt(t, _next);
    size_t n = 0;
    uint64_t bytes = 0;
    while (_next + n < _last) {
        const AVFSample stored = AVFSampleAt(t, _next + n), *s = &stored;
        if (s->offset != s0.offset + bytes || s->description != s0.description || s->file != s0.file || (n && full_batch(t, &s0, s)))
            break;
        bytes += s->size;
        n++;
    }
    CMBlockBufferRef block = block_of(AVFDataOfSample(t, &s0, bytes, segment->data), s0.offset, (size_t)bytes);
    CMSampleTimingInfo timing = {media_time(t, s0.duration), media_time(t, s0.decodeTime), kCMTimeInvalid};
    size_t size = s0.size;
    CMSampleBufferRef buffer = NULL;
    CMSampleBufferCreate(NULL, block, true, NULL, NULL, description_of(t, s0.description), (CMItemCount)n, 1, &timing, 1, &size, &buffer);
    if (block)
        CFRelease(block);
    _next += n;
    if (!buffer)
        return;
    if (_resets) {
        [self _finchSetAttachment:kCMSampleBufferAttachmentKey_ResetDecoderBeforeDecoding on:buffer];
        if (_afterGap)
            [self _finchSetAttachment:kCMSampleBufferAttachmentKey_FillDiscontinuitiesWithSilence on:buffer];
    }
    _resets = NO;
    double speed = segment.speed;
    if (speed != 1)
        CMSetAttachment(buffer, kCMSampleBufferAttachmentKey_SpeedMultiplier, (__bridge CFNumberRef)@(speed), kCMAttachmentMode_ShouldPropagate);
    CMTime out = output_time(segment, timing.presentationTimeStamp);
    if (CMTimeCompare(out, timing.presentationTimeStamp) != 0)
        CMSampleBufferSetOutputPresentationTimeStamp(buffer, out);
    [_queue addObject:(__bridge_transfer id)buffer];
    _queuedAny = YES;
}

- (void)_finchQueueMarker:(CFStringRef)key value:(CFTypeRef)value at:(CMTime)time
{
    [_queue addObject:(__bridge_transfer id)marker(time, key, value)];
}

- (BOOL)_finchFillStored
{
    if (_segment < _segments.count) {
        AVFSegment *s = _segments[_segment];
        if (s->empty) {
            [self _finchQueueMarker:kCMSampleBufferAttachmentKey_EmptyMedia value:kCFBooleanTrue at:CMTimeCompare(s->target.start, kCMTimeZero) ? s->target.start : kCMTimeZero];
            _afterGap = YES;
            _segment++;
            return YES;
        }
        AVFTrack *t = s->track;
        const AudioStreamBasicDescription *sound = NULL;
        if (t->handler == 'soun' && t->formatDescriptions.count)
            sound = CMAudioFormatDescriptionGetStreamBasicDescription((__bridge CMAudioFormatDescriptionRef)t->formatDescriptions[0]);
        BOOL packets = sound && (!sound->mBytesPerPacket || sound->mFramesPerPacket != 1);
        if (_phase == 0) {
            _phase = 1;
            if (_likeVideo) {
                CMSampleBufferRef edit = marker(s->source.start, CFSTR("EditBoundary"), kCFBooleanTrue);
                if (CMTimeCompare(s->source.start, s->target.start) != 0)
                    CMSampleBufferSetOutputPresentationTimeStamp(edit, s->target.start);
                [_queue addObject:(__bridge_transfer id)edit];
                [self _finchFindSamplesOf:s];
                _queuedAny = NO;
                CMTime first = _next < _last ? CMTimeSubtract(media_time(t, AVFSampleAt(t, _next).decodeTime), s->source.start) : kCMTimeZero;
                if (t->soundFile && first.value > 0) { /* (captions of a file of their own say how long there are none) */
                    CMSampleTimingInfo none = {first, CMTimeCompare(s->source.start, kCMTimeZero) ? s->source.start : kCMTimeZero, kCMTimeInvalid};
                    CMSampleBufferRef gap = NULL;
                    CMSampleBufferCreate(NULL, NULL, true, NULL, NULL, NULL, 0, 1, &none, 0, NULL, &gap);
                    if (gap) {
                        CMSetAttachment(gap, kCMSampleBufferAttachmentKey_EmptyMedia, kCFBooleanTrue, kCMAttachmentMode_ShouldPropagate);
                        [self _finchSetAttachment:kCMSampleBufferAttachmentKey_ResetDecoderBeforeDecoding on:gap];
                        [_queue addObject:(__bridge_transfer id)gap];
                        _queuedAny = YES;
                    }
                }
            } else if (packets) {
                _next = 0;
                _last = t->sampleCount ? 1 : 0;
            } else {
                /* whole samples only */
                _next = _last = 0;
                while (_next < t->sampleCount && CMTimeCompare(media_time(t, sound ? AVFSampleAt(t, _next).decodeTime
                                                                                   : AVFSampleAt(t, _next).decodeTime + AVFSampleAt(t, _next).duration - 1),
                                                               s->source.start) < 0)
                    _next++;
                _last = _next;
                while (_last < t->sampleCount && CMTimeCompare(media_time(t, AVFSampleAt(t, _last).decodeTime), CMTimeRangeGetEnd(s->source)) < 0)
                    _last++;
            }
        }
        if (_next < _last) {
            if (packets) {
                [self _finchQueueStoredPackets:s];
                _next = _last;
            } else if (sound) {
                [self _finchQueueStoredFrames:s];
            } else {
                [self _finchQueueStoredVideo:s];
            }
            return YES;
        }
        [self _finchQueueMarker:kCMSampleBufferAttachmentKey_DrainAfterDecoding value:kCFBooleanTrue at:kCMTimeInvalid];
        _afterGap = NO;
        _phase = 0;
        _segment++;
        return YES;
    }
    if (_ended)
        return NO;
    _ended = YES;
    if (_nothing) {
        [self _finchQueueMarker:_likeVideo ? CFSTR("EditBoundary") : kCMSampleBufferAttachmentKey_DrainAfterDecoding value:kCFBooleanTrue at:_likeVideo ? _range.start : kCMTimeInvalid];
        return YES;
    }
    AVFTrack *whole = _segments.count == 1 && _wholeAsset ? _segments[0]->track : nil;
    if (whole && whole->soundFile && !whole->endsEmpty)
        return NO;
    CMTime end = [self _finchEnd];
    if (_random && (!_again || _lastRange)) {
        /* what was asked for has an end only where the track has one; more may be asked for */
        if (![self _finchGoesPastEnd])
            return NO;
        [self _finchQueueMarker:kCMSampleBufferAttachmentKey_EmptyMedia value:kCFBooleanTrue at:CMTimeMaximum(CMTimeRangeGetEnd(_ftrack.timeRange), _range.start)];
        _afterGap = YES;
        return YES;
    }
    _afterGap = YES;
    if (_likeVideo) {
        NSDictionary *note = @{
            @"StartPresentationTimesStamp" : (__bridge_transfer NSDictionary *)CMTimeCopyAsDictionary(end, NULL),
            @"EndPresentationTimesStamp" : (__bridge_transfer NSDictionary *)CMTimeCopyAsDictionary(kCMTimePositiveInfinity, NULL)
        };
        [self _finchQueueMarker:kCMSampleBufferAttachmentKey_PostNotificationWhenConsumed value:(__bridge CFTypeRef)note at:kCMTimeInvalid];
    }
    CMSampleBufferRef empty = marker(end, kCMSampleBufferAttachmentKey_EmptyMedia, kCFBooleanTrue);
    if (_likeVideo || !_wholeAsset)
        [self _finchSetAttachment:kCMSampleBufferAttachmentKey_PermanentEmptyMedia on:empty];
    if (whole && whole->implied) { /* (at the end of the media itself) */
        [self _finchQueueMarker:kCMSampleBufferAttachmentKey_EmptyMedia value:kCFBooleanTrue at:CMTimeRangeGetEnd(_segments[0]->source)];
        CFRelease(empty);
        return YES;
    }
    [_queue addObject:(__bridge_transfer id)empty];
    if (whole && whole->gapless)
        [self _finchQueueMarker:kCMSampleBufferAttachmentKey_EmptyMedia value:kCFBooleanTrue at:media_time(whole, (int64_t)whole->mediaDuration)];
    return YES;
}

#pragma mark Decoded video

static CMSampleBufferRef
picture_buffer(CVPixelBufferRef picture, CMTime time)
{
    CMVideoFormatDescriptionRef format = NULL;
    CMSampleBufferRef buffer = NULL;
    CMSampleTimingInfo timing = {kCMTimeInvalid, time, kCMTimeInvalid};
    if (CMVideoFormatDescriptionCreateForImageBuffer(NULL, picture, &format) == noErr) {
        CMSampleBufferCreateReadyWithImageBuffer(NULL, picture, format, &timing, &buffer);
        CFRelease(format);
    }
    return buffer;
}

/* What a gap shows. */
static CVPixelBufferRef
black_picture(CGSize size, OSType format)
{
    CVPixelBufferRef black = NULL, out;
    NSDictionary *attributes = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}};
    if (size.width < 1 || size.height < 1 ||
        CVPixelBufferCreate(NULL, (size_t)size.width, (size_t)size.height, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef)attributes, &black) != kCVReturnSuccess)
        return NULL;
    CVPixelBufferLockBaseAddress(black, 0);
    uint32_t opaque = 0xFF000000;
    memset_pattern4(CVPixelBufferGetBaseAddress(black), &opaque, CVPixelBufferGetBytesPerRow(black) * CVPixelBufferGetHeight(black));
    CVPixelBufferUnlockBaseAddress(black, 0);
    out = AVFCopyPixelBuffer(black, format, 0, 0);
    CVPixelBufferRelease(black);
    return out;
}

- (CVPixelBufferRef)_finchCopyBlack CF_RETURNS_RETAINED
{
    id format = _settings[(id)kCVPixelBufferPixelFormatTypeKey];
    if ([format isKindOfClass:NSArray.class])
        format = [format firstObject];
    return black_picture(_ftrack.naturalSize, format ? [format unsignedIntValue] : kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
}

/* Whether the last of what is read, when more can be asked for, goes on after the track. */
- (BOOL)_finchGoesPastEnd
{
    return _random && (!_again || _lastRange) && !_nothing && CMTimeCompare(CMTimeRangeGetEnd(_range), CMTimeRangeGetEnd(_ftrack.timeRange)) > 0;
}

- (BOOL)_finchFillDecodedVideo
{
    while (_segment < _segments.count) {
        AVFSegment *s = _segments[_segment];
        CVPixelBufferRef picture = NULL;
        CMTime time = s->target.start;
        if (s->empty) {
            picture = [self _finchCopyBlack];
            _segment++;
            if (!picture)
                continue;
        } else {
            if (_phase == 0) {
                _phase = 1;
                _source = [_pictures objectForKey:s->track];
                if (!_source) {
                    _source = [[AVFVideoSource alloc] initWithTrack:s->track data:s->data attributes:_settings];
                    [_pictures setObject:_source forKey:s->track];
                }
                _next = [_source indexAtTime:s->source.start];
            }
            if (_next >= _source.count || CMTimeCompare([_source timeAtIndex:_next], CMTimeRangeGetEnd(s->source)) >= 0) {
                _phase = 0;
                _segment++;
                continue;
            }
            /* (the picture already showing starts with the segment) */
            CMTime pts = [_source timeAtIndex:_next];
            if (CMTimeCompare(pts, s->source.start) > 0)
                time = output_time(s, pts);
            else if (CMTimeCompare(s->source.start, s->target.start) == 0 && CMTimeCompare(pts, s->source.start) == 0)
                time = pts;
            else if (_segment == 0 && s->target.start.value > 0 && CMTimeCompare(pts, s->source.start) == 0)
                time = CMTimeConvertScale(s->target.start, pts.timescale, kCMTimeRoundingMethod_RoundHalfAwayFromZero);  /* (cut by the range) */
            NSError *error = nil;
            picture = [_source copyPictureAtIndex:_next++ error:&error];
            if (!picture) {
                [_reader performSelector:@selector(_finchFailWithError:) withObject:error];
                return NO;
            }
        }
        CMSampleBufferRef buffer = picture_buffer(picture, time);
        CVPixelBufferRelease(picture);
        if (buffer) {
            [_queue addObject:(__bridge_transfer id)buffer];
            return YES;
        }
    }
    CVPixelBufferRef after = !_ended && [self _finchGoesPastEnd] ? [self _finchCopyBlack] : NULL;
    _ended = YES;
    if (!after)
        return NO;
    CMSampleBufferRef buffer = picture_buffer(after, CMTimeMaximum(CMTimeRangeGetEnd(_ftrack.timeRange), _range.start));
    CVPixelBufferRelease(after);
    [_queue addObject:(__bridge_transfer id)buffer];
    return YES;
}

#pragma mark Decoded audio

- (void)_finchSetUpConverter
{
    const AudioStreamBasicDescription *in = NULL;
    AVFSegment *only = nil;
    for (AVFSegment *s in _segments)
        if (!s->empty && s->track->formatDescriptions.count) {
            in = AVFFullestFormat((__bridge CMAudioFormatDescriptionRef)s->track->formatDescriptions[0]);
            only = s;
            break;
        }
    if (!in)
        in = AVFAudioFormatOfTrack(_ftrack);
    if (!in || in->mSampleRate <= 0 || !in->mChannelsPerFrame)
        return;
    _outFormat = AVFLinearPCMFormat(AVFPCMSettingsForSource(_settings, in), in->mSampleRate, in->mChannelsPerFrame);
    if (in->mFormatID == kAudioFormatLinearPCM && in->mBitsPerChannel == 8 && !_settings[AVLinearPCMBitDepthKey])
        _outFormat.mFormatFlags = (_outFormat.mFormatFlags & ~kAudioFormatFlagIsSignedInteger) | (in->mFormatFlags & kAudioFormatFlagIsSignedInteger);
    /* sound stored in frames and played as it is keeps all its bits: no floats in between */
    if (_segments.count == 1 && only && in->mFormatID == kAudioFormatLinearPCM && in->mSampleRate == _outFormat.mSampleRate &&
        only->track->timescale == in->mSampleRate &&
        (in->mChannelsPerFrame <= 2 || in->mChannelsPerFrame == _outFormat.mChannelsPerFrame) && only.speed == 1 && CMTimeCompare(only->source.start, only->target.start) == 0 &&
        AudioConverterNew(in, &_outFormat, &_converter) == noErr) {
        _outDesc = AVFCreatePCMDescription(&_outFormat, (__bridge CMAudioFormatDescriptionRef)only->track->formatDescriptions[0]);
        int32_t scale = (int32_t)only->track->timescale;
        _audioFrame = CMTimeConvertScale(only->source.start, scale, kCMTimeRoundingMethod_RoundHalfAwayFromZero).value;
        _audioEnd = CMTimeConvertScale(CMTimeRangeGetEnd(only->source), scale, kCMTimeRoundingMethod_RoundHalfAwayFromZero).value;
        _audioEnd = MIN(_audioEnd, (int64_t)only->track->sampleCount);
        _batchStart = _audioFrame;
        _asStored = !memcmp(in, &_outFormat, sizeof *in);
        return;
    }
    if (_converter)
        AudioConverterDispose(_converter);
    _converter = NULL;
    _outDesc = AVFCreatePCMDescription(&_outFormat, only ? (__bridge CMAudioFormatDescriptionRef)only->track->formatDescriptions[0] : NULL);
    _sound = [[AVFAudioTimeline alloc] initWithSegments:_segments range:_range rate:_outFormat.mSampleRate channels:_outFormat.mChannelsPerFrame
                                              algorithm:_pitchAlgorithm];
    _frames = [NSMutableData dataWithLength:8192 * 4 * _outFormat.mChannelsPerFrame];
}

typedef struct {
    const uint8_t *data;
    UInt32 bytes, bytesPerFrame;
    bool used;
} ConverterInput;

static OSStatus
supply(AudioConverterRef c, UInt32 *packets, AudioBufferList *io, AudioStreamPacketDescription **descs, void *info)
{
    ConverterInput *in = info;
    if (in->used || !in->bytes) {
        *packets = 0;
        return noErr;
    }
    io->mBuffers[0].mData = (void *)in->data;
    io->mBuffers[0].mDataByteSize = in->bytes;
    *packets = in->bytes / in->bytesPerFrame;
    in->used = true;
    return noErr;
}

- (BOOL)_finchFillDecodedAudio
{
    if (_sound) {
        int32_t rate = (int32_t)_outFormat.mSampleRate;
        int64_t start = CMTimeConvertScale(_range.start, rate, kCMTimeRoundingMethod_RoundHalfAwayFromZero).value + _sound.position;
        UInt32 frames = [_sound read:_frames.mutableBytes max:8192 stopsAtGaps:YES];
        CMSampleBufferRef buffer =
            frames ? AVFCreatePCMSampleBuffer(_frames.bytes, frames, &_outFormat, &_outDesc, &_converter, CMTimeMake(start, rate)) : NULL;
        if (buffer)
            [_queue addObject:(__bridge_transfer id)buffer];
        return buffer != NULL;
    }
    if (!_converter || _audioFrame >= _audioEnd)
        return NO;
    /* (PCM stored a frame a sample: 8192 frames at a time, from their places in the file) */
    AVFTrack *t = _segments[0]->track;
    NSData *own = _segments[0]->data;
    const AudioStreamBasicDescription *in =
        CMAudioFormatDescriptionGetStreamBasicDescription((__bridge CMAudioFormatDescriptionRef)t->formatDescriptions[0]);
    UInt32 frames = (UInt32)MIN((int64_t)8192, _audioEnd - _audioFrame);
    NSMutableData *src = [NSMutableData dataWithCapacity:frames * in->mBytesPerFrame];
    for (UInt32 i = 0; i < frames; i++) {
        AVFSample s = AVFSampleAt(t, (size_t)_audioFrame + i);
        if (_asStored) {
            AVFSample head = AVFSampleAt(t, (size_t)_batchStart);
            if (_audioFrame + i > _batchStart && full_batch(t, &head, &s)) {
                _batchStart = _audioFrame + i;
                frames = i;
                break;
            }
        }
        NSData *file = AVFDataOfSample(t, &s, s.size, own);
        if (!file)
            break;
        [src appendBytes:(const uint8_t *)file.bytes + s.offset length:s.size];
    }
    UInt32 outBytes = frames * _outFormat.mBytesPerFrame;
    UInt32 channels = (_outFormat.mFormatFlags & kAudioFormatFlagIsNonInterleaved) ? _outFormat.mChannelsPerFrame : 1;
    NSMutableData *dst = [NSMutableData dataWithLength:outBytes * channels];
    AudioBufferList *abl = calloc(1, sizeof(AudioBufferList) + channels * sizeof(AudioBuffer));
    abl->mNumberBuffers = channels;
    for (UInt32 c = 0; c < channels; c++) {
        abl->mBuffers[c].mNumberChannels = channels == 1 ? _outFormat.mChannelsPerFrame : 1;
        abl->mBuffers[c].mData = (uint8_t *)dst.mutableBytes + c * outBytes;
        abl->mBuffers[c].mDataByteSize = outBytes;
    }
    ConverterInput ci = {src.bytes, (UInt32)src.length, in->mBytesPerFrame, false};
    UInt32 packets = frames;
    AudioConverterFillComplexBuffer(_converter, supply, &ci, &packets, abl, NULL);
    AudioConverterReset(_converter);
    free(abl);
    if (!packets)
        return NO;
    CMBlockBufferRef bb = NULL;
    CMBlockBufferCreateWithMemoryBlock(NULL, NULL, dst.length, NULL, NULL, 0, dst.length, kCMBlockBufferAssureMemoryNowFlag, &bb);
    CMBlockBufferReplaceDataBytes(dst.bytes, bb, 0, dst.length);
    CMSampleBufferRef sb = NULL;
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, bb, _outDesc, packets, CMTimeMake(_audioFrame, (int32_t)t->timescale), NULL, &sb);
    if (bb)
        CFRelease(bb);
    _audioFrame += frames;
    if (!sb)
        return NO;
    [_queue addObject:(__bridge_transfer id)sb];
    return YES;
}

@end

@implementation AVAssetReaderSampleReferenceOutput {
    AVAssetTrack *_ftrack;
    AVFTrack *_t;
    AVAssetReaderTrackOutput *_storedOutput;
}

+ (instancetype)assetReaderSampleReferenceOutputWithTrack:(AVAssetTrack *)track
{
    return [[self alloc] initWithTrack:track];
}

- (instancetype)initWithTrack:(AVAssetTrack *)track
{
    if ((self = [super init]))
        _ftrack = track;
    return self;
}

- (AVAssetTrack *)track { return _ftrack; }
- (NSString *)mediaType { return _ftrack.mediaType; }

- (void)_finchStartWithReader:(AVAssetReader *)reader movie:(AVFMovie *)movie range:(CMTimeRange)range
{
    [super _finchStartWithReader:reader movie:movie range:range];
    _t = [_ftrack _finchTrack];
    _storedOutput = [[AVAssetReaderTrackOutput alloc] initWithTrack:_ftrack outputSettings:nil];
    [_storedOutput _finchStartWithReader:reader movie:movie range:range];
}

- (BOOL)_finchFill
{
    CMSampleBufferRef stored = [_storedOutput copyNextSampleBuffer];
    if (!stored)
        return NO;

    CMItemCount sampleCount = CMSampleBufferGetNumSamples(stored);
    if (!sampleCount) {
        [_queue addObject:(__bridge_transfer id)stored];
        return YES;
    }

    AVURLAsset *asset = (AVURLAsset *)_reader.asset;
    NSURL *url = [asset isKindOfClass:[AVURLAsset class]] ? asset.URL : nil;
    if (!url || !url.isFileURL || !_t) {
        CFRelease(stored);
        [_reader performSelector:@selector(_finchFailWithError:) withObject:AVFError(AVErrorOperationNotSupportedForAsset, nil)];
        return NO;
    }

    CMTime pts = CMSampleBufferGetPresentationTimeStamp(stored);
    CMTime dts = CMSampleBufferGetDecodeTimeStamp(stored);
    CMTime firstTime = CMTIME_IS_VALID(dts) ? dts : pts;
    int64_t target = CMTimeConvertScale(firstTime, (int32_t)_t->timescale, kCMTimeRoundingMethod_RoundHalfAwayFromZero).value;
    size_t first = 0;
    for (; first < _t->sampleCount; first++) {
        AVFSample sample = AVFSampleAt(_t, first);
        int64_t time = CMTIME_IS_VALID(dts) ? sample.decodeTime : sample.decodeTime + sample.compositionOffset;
        if (time == target)
            break;
    }
    if (first == _t->sampleCount || AVFSampleAt(_t, first).offset > INT64_MAX) {
        CFRelease(stored);
        [_reader performSelector:@selector(_finchFailWithError:) withObject:AVFError(AVErrorOperationNotSupportedForAsset, nil)];
        return NO;
    }

    CMItemCount timingCount = 0;
    CMSampleBufferGetSampleTimingInfoArray(stored, 0, NULL, &timingCount);
    CMSampleTimingInfo *timings = timingCount ? calloc((size_t)timingCount, sizeof(*timings)) : NULL;
    if (timingCount && (!timings || CMSampleBufferGetSampleTimingInfoArray(stored, timingCount, timings, NULL))) {
        free(timings);
        CFRelease(stored);
        [_reader performSelector:@selector(_finchFailWithError:) withObject:AVFError(AVErrorOperationNotSupportedForAsset, nil)];
        return NO;
    }
    if (timingCount == 1)
        timings[0].decodeTimeStamp = CMTimeMake(AVFSampleAt(_t, first).decodeTime, (int32_t)_t->timescale);
    else if (timingCount == sampleCount)
        for (CMItemCount i = 0; i < timingCount && first + (size_t)i < _t->sampleCount; i++)
            timings[i].decodeTimeStamp = CMTimeMake(AVFSampleAt(_t, first + (size_t)i).decodeTime, (int32_t)_t->timescale);

    size_t size = CMSampleBufferGetSampleSize(stored, 0);
    CMSampleBufferRef sampleReference = NULL;
    OSStatus status = CMSampleBufferCreate(NULL, NULL, true, NULL, NULL, CMSampleBufferGetFormatDescription(stored), sampleCount,
                                           timingCount, timings, size ? 1 : 0, size ? &size : NULL, &sampleReference);
    free(timings);
    if (status || !sampleReference) {
        CFRelease(stored);
        [_reader performSelector:@selector(_finchFailWithError:) withObject:AVFError(AVErrorOperationNotSupportedForAsset, nil)];
        return NO;
    }
    uint16_t other = AVFSampleAt(_t, first).file;
    if (other && other <= _t->files.count && _t->files[other - 1u]->url)
        url = _t->files[other - 1u]->url;
    CMSetAttachment(sampleReference, kCMSampleBufferAttachmentKey_SampleReferenceURL, (__bridge CFURLRef)url,
                    kCMAttachmentMode_ShouldPropagate);
    NSNumber *offset = @(AVFSampleAt(_t, first).offset);
    CMSetAttachment(sampleReference, kCMSampleBufferAttachmentKey_SampleReferenceByteOffset, (__bridge CFNumberRef)offset,
                    kCMAttachmentMode_ShouldPropagate);
    CFRelease(stored);
    [_queue addObject:(__bridge_transfer id)sampleReference];
    return YES;
}

@end

@implementation AVAssetReaderVideoCompositionOutput {
    NSArray<AVAssetTrack *> *_videoTracks;
    NSDictionary *_videoSettings;
    AVVideoComposition *_videoComposition;
    AVAssetReaderTrackOutput *_decodedOutput;   /* without a composition */
    AVFCompositor *_compositor;
    OSType _format;
    CMTime _start, _end;
    int64_t _frame;
    NSArray<NSValue *> *_times;                 /* the frames', when a track gives them */
}

+ (instancetype)assetReaderVideoCompositionOutputWithVideoTracks:(NSArray<AVAssetTrack *> *)videoTracks
                                                   videoSettings:(NSDictionary<NSString *, id> *)videoSettings
{
    return [[self alloc] initWithVideoTracks:videoTracks videoSettings:videoSettings];
}

- (instancetype)initWithVideoTracks:(NSArray<AVAssetTrack *> *)videoTracks videoSettings:(NSDictionary<NSString *, id> *)videoSettings
{
    if (!videoTracks.count)
        [NSException raise:NSInvalidArgumentException format:@"AVAssetReaderVideoCompositionOutput requires at least one video track"];
    for (AVAssetTrack *track in videoTracks)
        if (![track.mediaType isEqualToString:AVMediaTypeVideo])
            [NSException raise:NSInvalidArgumentException format:@"AVAssetReaderVideoCompositionOutput tracks must be video tracks"];
    if (videoSettings[AVVideoCodecKey])
        [NSException raise:NSInvalidArgumentException format:@"AVAssetReaderVideoCompositionOutput does not support compressed video settings"];
    if ((self = [super init])) {
        _videoTracks = [videoTracks copy];
        _videoSettings = [videoSettings copy];
    }
    return self;
}

- (NSArray<AVAssetTrack *> *)videoTracks { return _videoTracks; }
- (NSDictionary<NSString *, id> *)videoSettings { return _videoSettings; }
- (AVVideoComposition *)videoComposition { return _videoComposition; }
- (void)setVideoComposition:(AVVideoComposition *)videoComposition
{
    if ([self _finchHasStarted])
        [NSException raise:NSInternalInconsistencyException format:@"-[AVAssetReaderVideoCompositionOutput setVideoComposition:] cannot be called after reading has started"];
    if (videoComposition && videoComposition.renderScale != 1)
        [NSException raise:NSInvalidArgumentException
                    format:@"*** -[AVAssetReaderVideoCompositionOutput _setVideoComposition:] AVAssetReaderVideoCompositionOutput can't use a "
                           @"video composition with a renderScale other than 1.0"];
    _videoComposition = [videoComposition copy];
    _compositor = videoComposition ? [[AVFCompositor alloc] initWithComposition:_videoComposition tracks:_videoTracks] : nil;
}
- (id<AVVideoCompositing>)customVideoCompositor { return _compositor.customCompositor; }

/* Whether the frames come out as the track has them. */
- (BOOL)_finchCanPassThroughComposition
{
    if (!_videoComposition)
        return YES;
    NSArray<id<AVVideoCompositionInstruction>> *instructions = _videoComposition.instructions;
    if (!instructions.count || _videoComposition.animationTool)
        return NO;
    CGSize size = _videoComposition.renderSize;
    CGSize sourceSize = _videoTracks[0].naturalSize;
    if (size.width != sourceSize.width || size.height != sourceSize.height || _videoComposition.renderScale != 1.0)
        return NO;
    for (id<AVVideoCompositionInstruction> instruction in instructions) {
        AVVideoCompositionInstruction *concrete = (AVVideoCompositionInstruction *)instruction;
        if (concrete.layerInstructions.count != 1 || concrete.backgroundColor)
            return NO;
        AVVideoCompositionLayerInstruction *layer = concrete.layerInstructions[0];
        if (layer.trackID != _videoTracks[0].trackID)
            return NO;
        CGAffineTransform startTransform, endTransform;
        if ([layer getTransformRampForTime:instruction.timeRange.start startTransform:&startTransform endTransform:&endTransform timeRange:NULL] &&
            (!CGAffineTransformEqualToTransform(startTransform, CGAffineTransformIdentity) ||
             !CGAffineTransformEqualToTransform(endTransform, CGAffineTransformIdentity)))
            return NO;
        float startOpacity, endOpacity;
        if ([layer getOpacityRampForTime:instruction.timeRange.start startOpacity:&startOpacity endOpacity:&endOpacity timeRange:NULL] &&
            (startOpacity != 1.0f || endOpacity != 1.0f))
            return NO;
        CGRect startCrop, endCrop;
        if ([layer getCropRectangleRampForTime:instruction.timeRange.start startCropRectangle:&startCrop endCropRectangle:&endCrop timeRange:NULL] &&
            (!CGRectIsInfinite(startCrop) || !CGRectIsInfinite(endCrop)))
            return NO;
    }
    return YES;
}

/* When the frames are: as a track's pictures come, or every frameDuration. */
- (NSArray<NSValue *> *)_finchTimesOfTrack:(CMPersistentTrackID)trackID
{
    AVAssetTrack *track = nil;
    for (AVAssetTrack *t in _videoTracks)
        if (t.trackID == trackID)
            track = t;
    if (trackID == kCMPersistentTrackID_Invalid || !track)
        return nil;
    NSMutableArray *times = [NSMutableArray array];
    for (AVFSegment *s in AVFSegmentsInRange(AVFSegmentsOfTrack(track), CMTimeRangeFromTimeToTime(_start, _end))) {
        [times addObject:[NSValue valueWithCMTime:s->target.start]];
        if (s->empty)
            continue;
        AVFVideoSource *source = [[AVFVideoSource alloc] initWithTrack:s->track data:s->data attributes:nil];
        for (size_t i = [source indexAtTime:s->source.start]; i < source.count; i++) {
            CMTime pts = [source timeAtIndex:i];
            if (CMTimeCompare(pts, CMTimeRangeGetEnd(s->source)) >= 0)
                break;
            if (CMTimeCompare(pts, s->source.start) > 0)
                [times addObject:[NSValue valueWithCMTime:output_time(s, pts)]];
        }
    }
    return times;
}

- (void)_finchStartWithReader:(AVAssetReader *)reader movie:(AVFMovie *)movie range:(CMTimeRange)range
{
    [super _finchStartWithReader:reader movie:movie range:range];
    if (!_videoComposition) {
        if (_videoTracks.count != 1) {
            [reader performSelector:@selector(_finchFailWithError:) withObject:AVFError(AVErrorInvalidVideoComposition, nil)];
            return;
        }
        NSDictionary *settings = _videoSettings ?: @{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_420YpCbCr8BiPlanarFullRange)};
        _decodedOutput = [[AVAssetReaderTrackOutput alloc] initWithTrack:_videoTracks[0] outputSettings:settings];
        [_decodedOutput _finchStartWithReader:reader movie:movie range:range];
        return;
    }
    _start = range.start;
    _frame = 0;
    _end = reader.asset.duration;
    if (!CMTIME_IS_POSITIVE_INFINITY(range.duration))
        _end = CMTimeMinimum(_end, CMTimeRangeGetEnd(range));
    if (![_videoComposition isValidForTracks:_videoTracks assetDuration:reader.asset.duration timeRange:CMTimeRangeFromTimeToTime(_start, _end)
                          validationDelegate:nil] ||
        !CMTIME_IS_NUMERIC(_videoComposition.frameDuration) || _videoComposition.frameDuration.value <= 0) {
        [reader performSelector:@selector(_finchFailWithError:) withObject:AVFError(AVErrorInvalidVideoComposition, nil)];
        return;
    }
    id format = _videoSettings[(id)kCVPixelBufferPixelFormatTypeKey];
    if ([format isKindOfClass:NSArray.class])
        format = [format firstObject];
    _format = format ? [format unsignedIntValue]
              : [self _finchCanPassThroughComposition] ? kCVPixelFormatType_420YpCbCr8BiPlanarFullRange : kCVPixelFormatType_32BGRA;
    _times = [self _finchTimesOfTrack:_videoComposition.sourceTrackIDForFrameTiming];
}

- (BOOL)_finchFill
{
    if (_decodedOutput) {
        CMSampleBufferRef sample = [_decodedOutput copyNextSampleBuffer];
        if (!sample)
            return NO;
        [_queue addObject:(__bridge_transfer id)sample];
        return YES;
    }
    CMTime time;
    if (_times) {
        if (_frame >= (int64_t)_times.count)
            return NO;
        time = _times[(NSUInteger)_frame].CMTimeValue;
    } else {
        /* the first frame where reading starts, then those of the composition's own grid */
        CMTime step = _videoComposition.frameDuration;
        time = _start;
        if (_frame) {
            CMTime from = CMTimeConvertScale(_start, step.timescale, kCMTimeRoundingMethod_RoundTowardNegativeInfinity);
            time = CMTimeMake((from.value / step.value + _frame) * step.value, step.timescale);
        }
        if (CMTimeCompare(time, _end) >= 0)
            return NO;
    }
    _frame++;
    NSError *error = nil;
    CVPixelBufferRef composed = [_compositor copyFrameAtTime:time error:&error];
    CVPixelBufferRef out = composed ? AVFCopyPixelBuffer(composed, _format, [_videoSettings[(id)kCVPixelBufferWidthKey] unsignedLongValue],
                                                         [_videoSettings[(id)kCVPixelBufferHeightKey] unsignedLongValue])
                                    : NULL;
    CVPixelBufferRelease(composed);
    CMSampleBufferRef buffer = out ? picture_buffer(out, time) : NULL;
    CVPixelBufferRelease(out);
    if (!buffer) {
        [_reader performSelector:@selector(_finchFailWithError:) withObject:error ?: AVFError(AVErrorUnknown, nil)];
        return NO;
    }
    [_queue addObject:(__bridge_transfer id)buffer];
    return YES;
}

@end

#pragma mark - The reader

@implementation AVAssetReader {
    AVAsset *_fasset;
    AVFMovie *_fmovie;
    NSMutableArray *_foutputs;
    AVAssetReaderStatus _fstatus;
    NSError *_ferror;
    CMTimeRange _frange;
}

+ (instancetype)assetReaderWithAsset:(AVAsset *)asset error:(NSError **)outError
{
    return [[self alloc] initWithAsset:asset error:outError];
}

- (instancetype)initWithAsset:(AVAsset *)asset error:(NSError **)outError
{
    if (!(self = [super init]))
        return nil;
    _fasset = asset;
    _foutputs = [NSMutableArray array];
    _frange = CMTimeRangeMake(kCMTimeZero, kCMTimePositiveInfinity);
    if ([asset respondsToSelector:@selector(_finchMovie)])
        _fmovie = [(AVURLAsset *)asset _finchMovie];
    if (!_fmovie && ![asset isKindOfClass:AVComposition.class]) {
        NSError *e = [asset respondsToSelector:@selector(_finchError)] ? [(AVURLAsset *)asset _finchError] : nil;
        if (outError)
            *outError = e ?: AVFError(AVErrorUnknown, nil);
        return nil;
    }
    return self;
}

- (AVAsset *)asset { return _fasset; }
- (AVAssetReaderStatus)status { return _fstatus; }
- (NSError *)error { return _ferror; }
- (CMTimeRange)timeRange { return _frange; }

- (void)setTimeRange:(CMTimeRange)timeRange
{
    if (_fstatus != AVAssetReaderStatusUnknown)
        [NSException raise:NSInternalInconsistencyException format:@"-[AVAssetReader setTimeRange:] cannot be called after reading has started"];
    _frange = timeRange;
}

- (NSArray<AVAssetReaderOutput *> *)outputs { return [_foutputs copy]; }

- (BOOL)canAddOutput:(AVAssetReaderOutput *)output
{
    return _fstatus == AVAssetReaderStatusUnknown && output && ![_foutputs containsObject:output];
}

- (void)addOutput:(AVAssetReaderOutput *)output
{
    if (_fstatus != AVAssetReaderStatusUnknown)
        [NSException raise:NSInternalInconsistencyException format:@"-[AVAssetReader addOutput:] cannot add an output after reading has started"];
    if (output && ![_foutputs containsObject:output])
        [_foutputs addObject:output];
}

- (BOOL)startReading
{
    if (_fstatus != AVAssetReaderStatusUnknown)
        [NSException raise:NSInternalInconsistencyException format:@"-[AVAssetReader startReading] cannot be called again after reading has already started"];
    _fstatus = AVAssetReaderStatusReading;
    /* (video that is to be decoded, and can't be) */
    for (AVAssetReaderOutput *o in _foutputs) {
        AVAssetReaderTrackOutput *output = (AVAssetReaderTrackOutput *)o;
        if (![o isKindOfClass:AVAssetReaderTrackOutput.class] || !output.outputSettings || ![output.track.mediaType isEqualToString:AVMediaTypeVideo])
            continue;
        id description = output.track.formatDescriptions.firstObject;
        NSError *error = description ? AVFErrorDecoding((__bridge CMVideoFormatDescriptionRef)description) : nil;
        if (error) {
            [self _finchFailWithError:error];
            return NO;
        }
    }
    for (AVAssetReaderOutput *o in _foutputs)
        if (_fstatus == AVAssetReaderStatusReading)
            [o _finchStartWithReader:self movie:_fmovie range:_frange];
    return _fstatus == AVAssetReaderStatusReading;
}

- (void)cancelReading
{
    if (_fstatus == AVAssetReaderStatusReading || _fstatus == AVAssetReaderStatusUnknown)
        _fstatus = AVAssetReaderStatusCancelled;
}

- (void)_finchOutputFinished
{
    for (AVAssetReaderOutput *o in _foutputs)
        if (![o _finchFinished])
            return;
    if (_fstatus == AVAssetReaderStatusReading)
        _fstatus = AVAssetReaderStatusCompleted;
}

- (void)_finchFailWithError:(NSError *)error
{
    _ferror = error;
    _fstatus = AVAssetReaderStatusFailed;
}

@end
