/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* A track's stored media in the track's time (AVFTimeline.h). */
#import "AVFTimeline.h"
#import <AVFoundation/AVCompositionTrack.h>
#import <AVFoundation/AVCompositionTrackSegment.h>
#import <ImageIO/ImageIO.h>
#import <VideoToolbox/VideoToolbox.h>
#import <math.h>

@interface AVAssetTrack (FinchTimeline)
- (AVFTrack *)_finchTrack;
- (AVFMovie *)_finchTrackMovie;
@end

@interface AVCompositionTrack (FinchTimeline)
- (AVAssetTrack *)_finchSourceForSegment:(AVCompositionTrackSegment *)segment;
@end

#pragma mark - Segments

@implementation AVFSegment
- (CMTime)trackTimeOf:(CMTime)mediaTime { return CMTimeMapTimeFromRangeToRange(mediaTime, source, target); }
- (CMTime)mediaTimeOf:(CMTime)trackTime { return CMTimeMapTimeFromRangeToRange(trackTime, target, source); }
- (double)speed
{
    double played = CMTimeGetSeconds(target.duration);
    /* (an edit's times are rounded to the movie's timescale: that isn't a change of speed) */
    double speed = played > 0 ? CMTimeGetSeconds(source.duration) / played : 1;
    return fabs(speed - 1) * played < 0.002 ? 1 : speed;
}
@end

static AVFSegment *
cut(AVFSegment *segment, CMTimeRange range)
{
    CMTime start = CMTimeMaximum(segment->target.start, range.start);
    CMTime end = CMTimeRangeGetEnd(segment->target);
    BOOL whole = CMTimeCompare(segment->target.start, range.start) >= 0;
    if (!CMTIME_IS_POSITIVE_INFINITY(range.duration) && CMTimeCompare(CMTimeRangeGetEnd(range), end) < 0) {
        end = CMTimeRangeGetEnd(range);
        whole = NO;
    }
    if (CMTimeCompare(start, end) >= 0)
        return nil;
    if (whole)
        return segment;
    AVFSegment *s = [AVFSegment new];
    s->empty = segment->empty;
    s->track = segment->track;
    s->data = segment->data;
    s->target = CMTimeRangeFromTimeToTime(start, end);
    s->source = segment->empty ? kCMTimeRangeInvalid : CMTimeRangeFromTimeToTime([segment mediaTimeOf:start], [segment mediaTimeOf:end]);
    return s;
}

NSArray<AVFSegment *> *
AVFSegmentsInRange(NSArray<AVFSegment *> *segments, CMTimeRange range)
{
    NSMutableArray *out = [NSMutableArray array];
    for (AVFSegment *s in segments) {
        AVFSegment *piece = cut(s, range);
        if (piece)
            [out addObject:piece];
    }
    return out;
}

NSArray<AVFSegment *> *
AVFSegmentsOfTrack(AVAssetTrack *track)
{
    NSMutableArray *out = [NSMutableArray array];
    for (AVAssetTrackSegment *piece in track.segments) {
        CMTimeMapping mapping = piece.timeMapping;
        AVFSegment *s = [AVFSegment new];
        s->target = mapping.target;
        s->source = mapping.source;
        s->empty = piece.empty;
        if (CMTimeCompare(mapping.target.duration, kCMTimeZero) <= 0)
            continue;
        if (![track isKindOfClass:AVCompositionTrack.class]) {
            s->track = [track _finchTrack];
            s->data = [track _finchTrackMovie]->data;
            [out addObject:s];
            continue;
        }
        AVAssetTrack *source = piece.empty ? nil : [(AVCompositionTrack *)track _finchSourceForSegment:(AVCompositionTrackSegment *)piece];
        if (!source) {
            s->empty = YES;
            [out addObject:s];
            continue;
        }
        CMTime played = mapping.target.start;
        for (AVFSegment *stored in AVFSegmentsInRange(AVFSegmentsOfTrack(source), mapping.source)) {
            AVFSegment *t = [AVFSegment new];
            t->empty = stored->empty;
            t->track = stored->track;
            t->data = stored->data;
            t->source = stored->source;
            BOOL whole = CMTimeRangeEqual(stored->target, mapping.source);
            t->target = whole ? mapping.target
                              : CMTimeRangeFromTimeToTime([s trackTimeOf:stored->target.start], [s trackTimeOf:CMTimeRangeGetEnd(stored->target)]);
            [out addObject:t];
            played = CMTimeRangeGetEnd(t->target);
        }
        /* (a segment can ask for more than its source has) */
        CMTime end = CMTimeRangeGetEnd(mapping.target);
        if (CMTimeCompare(played, end) < 0) {
            AVFSegment *rest = [AVFSegment new];
            rest->empty = YES;
            rest->source = kCMTimeRangeInvalid;
            rest->target = CMTimeRangeFromTimeToTime(played, end);
            [out addObject:rest];
        }
    }
    return out;
}

#pragma mark - Pictures

static OSType
wanted_format(NSDictionary *attributes)
{
    id f = attributes[(id)kCVPixelBufferPixelFormatTypeKey];
    if ([f isKindOfClass:NSArray.class])
        f = [f firstObject];
    return f ? (OSType)[f unsignedIntValue] : 0;
}

CVPixelBufferRef
AVFCopyPixelBuffer(CVPixelBufferRef source, OSType format, size_t width, size_t height)
{
    if (!width || !height)
        width = CVPixelBufferGetWidth(source), height = CVPixelBufferGetHeight(source);
    if (CVPixelBufferGetPixelFormatType(source) == format && CVPixelBufferGetWidth(source) == width && CVPixelBufferGetHeight(source) == height)
        return CVPixelBufferRetain(source);
    CVPixelBufferRef out = NULL;
    VTPixelTransferSessionRef transfer = NULL;
    NSDictionary *attributes = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}, (id)kCVPixelBufferCGImageCompatibilityKey : @YES};
    if (CVPixelBufferCreate(NULL, width, height, format, (__bridge CFDictionaryRef)attributes, &out) != kCVReturnSuccess)
        return NULL;
    OSStatus status = VTPixelTransferSessionCreate(NULL, &transfer);
    if (status == noErr)
        status = VTPixelTransferSessionTransferImage(transfer, source, out);
    if (transfer)
        CFRelease(transfer);
    if (status != noErr) {
        CVPixelBufferRelease(out);
        return NULL;
    }
    return out;
}

static uint32_t
bitmap_info(OSType format)
{
    switch (format) {
    case kCVPixelFormatType_32ARGB: return (uint32_t)kCGImageAlphaPremultipliedFirst | (uint32_t)kCGBitmapByteOrder32Big;
    case kCVPixelFormatType_32RGBA: return (uint32_t)kCGImageAlphaPremultipliedLast | (uint32_t)kCGBitmapByteOrder32Big;
    default: return (uint32_t)kCGImageAlphaPremultipliedFirst | (uint32_t)kCGBitmapByteOrder32Little;
    }
}

static void
release_pixels(void *info, const void *data, size_t size)
{
    (void)data; (void)size;
    CVPixelBufferUnlockBaseAddress((CVPixelBufferRef)info, kCVPixelBufferLock_ReadOnly);
    CVPixelBufferRelease((CVPixelBufferRef)info);
}

CGImageRef
AVFCopyImageOfPixelBuffer(CVPixelBufferRef buffer)
{
    OSType format = CVPixelBufferGetPixelFormatType(buffer);
    CVPixelBufferRef rgb = format == kCVPixelFormatType_32BGRA || format == kCVPixelFormatType_32ARGB || format == kCVPixelFormatType_32RGBA
                               ? CVPixelBufferRetain(buffer)
                               : AVFCopyPixelBuffer(buffer, kCVPixelFormatType_32BGRA, 0, 0);
    if (!rgb || CVPixelBufferLockBaseAddress(rgb, kCVPixelBufferLock_ReadOnly) != kCVReturnSuccess) {
        CVPixelBufferRelease(rgb);
        return NULL;
    }
    size_t width = CVPixelBufferGetWidth(rgb), height = CVPixelBufferGetHeight(rgb), row = CVPixelBufferGetBytesPerRow(rgb);
    CGDataProviderRef provider = CGDataProviderCreateWithData(rgb, CVPixelBufferGetBaseAddress(rgb), row * height, release_pixels);
    if (!provider) {
        release_pixels(rgb, NULL, 0);
        return NULL;
    }
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGImageRef image = CGImageCreate(width, height, 8, 32, row, space, bitmap_info(CVPixelBufferGetPixelFormatType(rgb)), provider, NULL, true,
                                     kCGRenderingIntentDefault);
    CGColorSpaceRelease(space);
    CGDataProviderRelease(provider);
    return image;
}

static BOOL
is_jpeg(FourCharCode codec)
{
    return codec == 'jpeg' || codec == 'mjpa' || codec == 'dmb1';
}

static NSError *
decoding_error(OSStatus status)
{
    return AVFError(status == kVTCouldNotFindVideoDecoderErr ? AVErrorDecoderNotFound :
                    status == kVTVideoDecoderUnsupportedDataFormatErr ? AVErrorUndecodableMediaData : AVErrorDecodeFailed,
                    status ? [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil] : nil);
}

NSError *
AVFErrorDecoding(CMVideoFormatDescriptionRef format)
{
    if (is_jpeg(CMFormatDescriptionGetMediaSubType(format)))
        return nil;
    VTDecompressionSessionRef session = NULL;
    OSStatus status = VTDecompressionSessionCreate(NULL, format, NULL, NULL, NULL, &session);
    if (session) {
        VTDecompressionSessionInvalidate(session);
        CFRelease(session);
    }
    return status == noErr ? nil : decoding_error(status);
}

/* JPEG goes through ImageIO, tagged with the colours a JPEG implies, as Apple's decoder tags them. */
static CVPixelBufferRef
decode_jpeg(NSData *data, NSDictionary *attributes)
{
    CGImageSourceRef source = CGImageSourceCreateWithData((__bridge CFDataRef)data, NULL);
    CGImageRef image = source ? CGImageSourceCreateImageAtIndex(source, 0, NULL) : NULL;
    if (source)
        CFRelease(source);
    if (!image)
        return NULL;
    OSType format = wanted_format(attributes) ?: kCVPixelFormatType_32BGRA;
    OSType drawn = format == kCVPixelFormatType_32ARGB || format == kCVPixelFormatType_32RGBA ? format : kCVPixelFormatType_32BGRA;
    size_t width = CGImageGetWidth(image), height = CGImageGetHeight(image);
    CVPixelBufferRef buffer = NULL, out = NULL;
    NSDictionary *surface = @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}};
    if (CVPixelBufferCreate(NULL, width, height, drawn, (__bridge CFDictionaryRef)surface, &buffer) == kCVReturnSuccess) {
        CVPixelBufferLockBaseAddress(buffer, 0);
        CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
        CGContextRef c = CGBitmapContextCreate(CVPixelBufferGetBaseAddress(buffer), width, height, 8, CVPixelBufferGetBytesPerRow(buffer), space,
                                               bitmap_info(drawn));
        CGColorSpaceRelease(space);
        if (c) {
            CGContextSetBlendMode(c, kCGBlendModeCopy);
            CGContextDrawImage(c, CGRectMake(0, 0, width, height), image);
            CGContextRelease(c);
        }
        CVPixelBufferUnlockBaseAddress(buffer, 0);
        CVBufferSetAttachment(buffer, kCVImageBufferColorPrimariesKey, kCVImageBufferColorPrimaries_SMPTE_C, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(buffer, kCVImageBufferTransferFunctionKey, kCVImageBufferTransferFunction_ITU_R_709_2, kCVAttachmentMode_ShouldPropagate);
        CVBufferSetAttachment(buffer, kCVImageBufferYCbCrMatrixKey, kCVImageBufferYCbCrMatrix_ITU_R_601_4, kCVAttachmentMode_ShouldPropagate);
        out = AVFCopyPixelBuffer(buffer, format, [attributes[(id)kCVPixelBufferWidthKey] unsignedLongValue],
                                 [attributes[(id)kCVPixelBufferHeightKey] unsignedLongValue]);
        CVPixelBufferRelease(buffer);
    }
    CGImageRelease(image);
    return out;
}

@implementation AVFVideoSource {
    AVFTrack *_track;
    NSData *_data;
    NSDictionary *_attributes;
    uint32_t *_order;           /* samples by presentation time */
    VTDecompressionSessionRef _session;
    uint32_t _sessionDescription;
    size_t _next;               /* the sample to decode next, when _session exists */
    NSMutableDictionary<NSNumber *, id> *_decoded;  /* pictures decoded ahead of their turn, by sample */
}

static int64_t
presentation(const AVFSample *s)
{
    return s->decodeTime + s->compositionOffset;
}

static int64_t
presentation_at(const AVFTrack *track, size_t index)
{
    AVFSample s = AVFSampleAt(track, index);
    return presentation(&s);
}

- (instancetype)initWithTrack:(AVFTrack *)track data:(NSData *)data attributes:(NSDictionary *)attributes
{
    if ((self = [super init])) {
        _track = track;
        _data = data;
        _count = track->sampleCount;
        _attributes = [attributes copy] ?: @{};
        _decoded = [NSMutableDictionary dictionary];
        _order = calloc(_count ?: 1, sizeof *_order);
        const AVFSample *samples = track->samples;
        BOOL sorted = YES;
        for (size_t i = 0; i < _count; i++) {
            _order[i] = (uint32_t)i;
            sorted = sorted && (!i || presentation(&samples[i]) >= presentation(&samples[i - 1]));
        }
        if (!sorted)
            qsort_b(_order, _count, sizeof *_order, ^int(const void *a, const void *b) {
                uint32_t x = *(const uint32_t *)a, y = *(const uint32_t *)b;
                int64_t p = presentation(&samples[x]), q = presentation(&samples[y]);
                return p < q ? -1 : p > q ? 1 : x < y ? -1 : x > y;
            });
    }
    return self;
}

- (void)dealloc
{
    [self closeSession];
    free(_order);
}

- (void)closeSession
{
    if (_session) {
        VTDecompressionSessionInvalidate(_session);
        CFRelease(_session);
        _session = NULL;
    }
}

- (size_t)sampleAtIndex:(size_t)index { return _order[index]; }
- (CMTime)timeAtIndex:(size_t)index { return CMTimeMake(presentation_at(_track, _order[index]), (int32_t)_track->timescale); }

- (CMTime)endAtIndex:(size_t)index
{
    const AVFSample stored = AVFSampleAt(_track, _order[index]), *s = &stored;
    int64_t end = presentation(s) + s->duration;
    if (index + 1 < _count)
        end = MAX(presentation(s) + 1, presentation_at(_track, _order[index + 1]));
    return CMTimeMake(end, (int32_t)_track->timescale);
}

- (size_t)indexAtTime:(CMTime)mediaTime
{
    size_t low = 0, high = _count;      /* the first that starts after the time */
    while (low < high) {
        size_t middle = (low + high) / 2;
        if (CMTimeCompare([self timeAtIndex:middle], mediaTime) <= 0)
            low = middle + 1;
        else
            high = middle;
    }
    return low ? low - 1 : 0;
}

- (NSData *)bytesOfSample:(size_t)sample
{
    AVFSample s = AVFSampleAt(_track, sample);
    NSData *file = AVFDataOfSample(_track, &s, s.size, _data);
    if (!file)
        return nil;
    return [NSData dataWithBytesNoCopy:(void *)((const uint8_t *)file.bytes + s.offset) length:s.size freeWhenDone:NO];
}

- (CMFormatDescriptionRef)descriptionOfSample:(size_t)sample
{
    NSArray *all = _track->formatDescriptions;
    uint32_t i = AVFSampleAt(_track, sample).description;
    return all.count ? (__bridge CMFormatDescriptionRef)all[i < all.count ? i : 0] : NULL;
}

/* Decodes the next sample, keeping its picture. */
- (OSStatus)decodeNext
{
    size_t sample = _next++;
    CMVideoFormatDescriptionRef format = [self descriptionOfSample:sample];
    NSData *bytes = [self bytesOfSample:sample];
    if (!format || !bytes)
        return kVTVideoDecoderBadDataErr;
    if (_session && _sessionDescription != AVFSampleAt(_track, sample).description && !VTDecompressionSessionCanAcceptFormatDescription(_session, format))
        [self closeSession];
    if (!_session) {
        NSMutableDictionary *attributes = [_attributes mutableCopy];
        attributes[(id)kCVPixelBufferPixelFormatTypeKey] = @(wanted_format(_attributes) ?: kCVPixelFormatType_420YpCbCr8BiPlanarVideoRange);
        if (!attributes[(id)kCVPixelBufferIOSurfacePropertiesKey])
            attributes[(id)kCVPixelBufferIOSurfacePropertiesKey] = @{};
        OSStatus status = VTDecompressionSessionCreate(NULL, format, NULL, (__bridge CFDictionaryRef)attributes, NULL, &_session);
        if (status != noErr) {
            _session = NULL;
            return status;
        }
        _sessionDescription = AVFSampleAt(_track, sample).description;
    }
    CMBlockBufferRef block = NULL;
    CMSampleBufferRef buffer = NULL;
    size_t size = bytes.length;
    CMSampleTimingInfo timing = {kCMTimeInvalid, CMTimeMake((int64_t)sample, 1), kCMTimeInvalid};
    OSStatus status = CMBlockBufferCreateWithMemoryBlock(NULL, (void *)bytes.bytes, size, kCFAllocatorNull, NULL, 0, size, 0, &block);
    if (status == noErr)
        status = CMSampleBufferCreateReady(NULL, block, format, 1, 1, &timing, 1, &size, &buffer);
    __block OSStatus decoded = noErr;
    if (status == noErr)
        status = VTDecompressionSessionDecodeFrameWithOutputHandler(_session, buffer, 0, NULL,
            ^(OSStatus error, VTDecodeInfoFlags flags, CVImageBufferRef image, CMTime pts, CMTime duration) {
                (void)flags; (void)pts; (void)duration;
                decoded = error;
                if (error == noErr && image)
                    self->_decoded[@(sample)] = (__bridge id)image;
            });
    if (status == noErr)
        VTDecompressionSessionWaitForAsynchronousFrames(_session);
    if (buffer)
        CFRelease(buffer);
    if (block)
        CFRelease(block);
    return status ?: decoded;
}

- (CVPixelBufferRef)copyPictureAtIndex:(size_t)index error:(NSError **)error
{
    if (index >= _count) {
        if (error)
            *error = AVFError(AVErrorNoDataCaptured, nil);
        return NULL;
    }
    size_t sample = _order[index];
    CMFormatDescriptionRef format = [self descriptionOfSample:sample];
    OSStatus status = noErr;
    CVPixelBufferRef out = NULL;
    if (format && is_jpeg(CMFormatDescriptionGetMediaSubType(format))) {
        NSData *bytes = [self bytesOfSample:sample];
        out = bytes ? decode_jpeg(bytes, _attributes) : NULL;
        status = kVTVideoDecoderBadDataErr;
    } else {
        NSNumber *key = @(sample);
        if (!_decoded[key]) {
            size_t sync = sample;
            while (sync && !AVFSampleAt(_track, sync).sync)
                sync--;
            if (!_session || _next > sample || _next < sync) {
                [_decoded removeAllObjects];
                [self closeSession];
                _next = sync;
            }
            while (!_decoded[key] && _next <= sample && status == noErr)
                status = [self decodeNext];
        }
        id picture = _decoded[key];
        if (picture)
            out = CVPixelBufferRetain((__bridge CVPixelBufferRef)picture);
        /* pictures shown before this one won't be asked for, unless reading goes back (then they are decoded again) */
        int64_t now = presentation_at(_track, sample);
        for (NSNumber *held in _decoded.allKeys)
            if (presentation_at(_track, held.unsignedLongValue) < now)
                [_decoded removeObjectForKey:held];
    }
    if (!out && error)
        *error = decoding_error(status);
    return out;
}

@end

@implementation AVFVideoTimeline {
    NSArray<AVFSegment *> *_segments;
    NSDictionary *_attributes;
    NSMapTable<AVFTrack *, AVFVideoSource *> *_sources;
    AVFVideoSource *_lastSource;
    size_t _lastIndex;
    CVPixelBufferRef _last;
}

- (instancetype)initWithTrack:(AVAssetTrack *)track attributes:(NSDictionary *)attributes
{
    if ((self = [super init])) {
        _segments = AVFSegmentsOfTrack(track);
        _attributes = [attributes copy];
        _sources = [NSMapTable strongToStrongObjectsMapTable];
    }
    return self;
}

- (void)dealloc { CVPixelBufferRelease(_last); }

- (AVFVideoSource *)sourceOf:(AVFSegment *)s
{
    AVFVideoSource *source = [_sources objectForKey:s->track];
    if (!source) {
        source = [[AVFVideoSource alloc] initWithTrack:s->track data:s->data attributes:_attributes];
        [_sources setObject:source forKey:s->track];
    }
    return source;
}

- (CMTime)timeAfter:(CMTime)time
{
    BOOL here = NO;
    for (AVFSegment *s in _segments) {
        if (here && !s->empty)
            return s->target.start;
        if (!CMTimeRangeContainsTime(s->target, time))
            continue;
        here = YES;
        if (s->empty || !s->track->sampleCount)
            continue;
        AVFVideoSource *source = [self sourceOf:s];
        size_t next = [source indexAtTime:[s mediaTimeOf:time]] + 1;
        CMTime start = next < source.count ? [s trackTimeOf:[source timeAtIndex:next]] : kCMTimeInvalid;
        if (CMTIME_IS_VALID(start) && CMTimeRangeContainsTime(s->target, start) && CMTimeCompare(start, time) > 0)
            return start;
    }
    return kCMTimeInvalid;
}

- (CVPixelBufferRef)copyPictureAtTime:(CMTime)time shown:(CMTime *)shown error:(NSError **)error
{
    if (error)
        *error = nil;
    for (AVFSegment *s in _segments) {
        if (!CMTimeRangeContainsTime(s->target, time))
            continue;
        if (s->empty || !s->track->sampleCount)
            return NULL;
        AVFVideoSource *source = [self sourceOf:s];
        size_t index = [source indexAtTime:[s mediaTimeOf:time]];
        if (shown)
            *shown = [s trackTimeOf:[source timeAtIndex:index]];
        if (source != _lastSource || index != _lastIndex || !_last) {
            CVPixelBufferRef picture = [source copyPictureAtIndex:index error:error];
            CVPixelBufferRelease(_last);
            _last = picture;
            _lastSource = source;
            _lastIndex = index;
        }
        return CVPixelBufferRetain(_last);
    }
    return NULL;
}

@end

CMTime
AVFTimeInTrack(AVAssetTrack *track, CMTime time)
{
    CMTime end = CMTimeRangeGetEnd(track.timeRange);
    if (!CMTIME_IS_NUMERIC(time) || CMTimeCompare(time, kCMTimeZero) < 0)
        time = CMTIME_IS_POSITIVE_INFINITY(time) ? end : kCMTimeZero;
    if (CMTimeCompare(time, end) < 0)
        return time;
    int32_t scale = MAX(end.timescale, track.naturalTimeScale);
    return CMTimeSubtract(CMTimeConvertScale(end, scale, kCMTimeRoundingMethod_RoundTowardNegativeInfinity), CMTimeMake(1, scale));
}

#pragma mark - Sound

/* A stored track's sound as float frames at its own rate, from any frame on. */
@interface AVFAudioSource : NSObject
- (instancetype)initWithTrack:(AVFTrack *)track data:(NSData *)data;
@property (readonly) double rate;
@property (readonly) UInt32 channels;
@property (readonly) CMAudioFormatDescriptionRef format;
- (void)read:(float *)out from:(int64_t)frame count:(UInt32)count;
@end

@implementation AVFAudioSource {
    AVFTrack *_track;
    NSData *_data;
    AudioStreamBasicDescription _format, _float;
    AudioConverterRef _converter;
    uint32_t _description;
    size_t _nextSample;
    NSMutableData *_held;       /* decoded frames from _heldStart */
    int64_t _heldStart;
    AudioStreamPacketDescription _packets[256];
    BOOL _failed;
}

- (instancetype)initWithTrack:(AVFTrack *)track data:(NSData *)data
{
    if ((self = [super init])) {
        _track = track;
        _data = data;
        _held = [NSMutableData data];
        _description = UINT32_MAX;
        const AudioStreamBasicDescription *a =
            track->formatDescriptions.count ? AVFFullestFormat((__bridge CMAudioFormatDescriptionRef)track->formatDescriptions[0]) : NULL;
        if (!a || a->mSampleRate <= 0 || !a->mChannelsPerFrame)
            return nil;
        _format = *a;
        _rate = a->mSampleRate;
        _channels = a->mChannelsPerFrame;
        _float = (AudioStreamBasicDescription){_rate, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                               4 * _channels, 1, 4 * _channels, _channels, 32, 0};
    }
    return self;
}

- (void)dealloc
{
    if (_converter)
        AudioConverterDispose(_converter);
}

- (CMAudioFormatDescriptionRef)format { return (__bridge CMAudioFormatDescriptionRef)_track->formatDescriptions.firstObject; }

- (int64_t)frameOfSample:(size_t)sample
{
    int64_t time = AVFSampleAt(_track, sample).decodeTime;
    return _track->timescale == _rate ? time : (int64_t)llround((double)time * _rate / _track->timescale);
}

- (size_t)sampleAtFrame:(int64_t)frame
{
    size_t low = 0, high = _track->sampleCount;
    while (low < high) {
        size_t middle = (low + high) / 2;
        if ([self frameOfSample:middle] <= frame)
            low = middle + 1;
        else
            high = middle;
    }
    return low ? low - 1 : 0;
}

- (BOOL)openForSample:(size_t)sample
{
    uint32_t description = AVFSampleAt(_track, sample).description;
    if (_converter && description == _description)
        return YES;
    if (_converter)
        AudioConverterDispose(_converter);
    _converter = NULL;
    NSArray *all = _track->formatDescriptions;
    CMAudioFormatDescriptionRef format = (__bridge CMAudioFormatDescriptionRef)all[description < all.count ? description : 0];
    AudioStreamBasicDescription stored = *AVFFullestFormat(format);
    if (AudioConverterNew(&stored, &_float, &_converter) != noErr) {
        _converter = NULL;
        return NO;
    }
    size_t size = 0;
    const void *cookie = CMAudioFormatDescriptionGetMagicCookie(format, &size);
    if (cookie && size)
        AudioConverterSetProperty(_converter, kAudioConverterDecompressionMagicCookie, (UInt32)size, cookie);
    _format = stored;
    _description = description;
    return YES;
}

static OSStatus
supply_packets(AudioConverterRef converter, UInt32 *count, AudioBufferList *io, AudioStreamPacketDescription **descriptions, void *info)
{
    (void)converter;
    AVFAudioSource *self = (__bridge AVFAudioSource *)info;
    const AVFTrack *t = self->_track;
    size_t n = 0, first = self->_nextSample, most = MIN((size_t)*count, 256);
    BOOL pcm = self->_format.mFormatID == kAudioFormatLinearPCM || self->_format.mBytesPerPacket != 0;
    if (pcm)
        most = *count;
    uint64_t start = first < t->sampleCount ? AVFSampleAt(t, first).offset : 0, bytes = 0;
    NSData *file = nil;
    while (n < most && first + n < t->sampleCount) {
        const AVFSample stored = AVFSampleAt(t, first + n), *s = &stored;
        if (s->offset != start + bytes || s->description != self->_description || s->file != AVFSampleAt(t, first).file)
            break;
        if (!file || s->offset + s->size > file.length) {
            NSData *reaching = AVFDataOfSample(t, s, s->size, self->_data);
            if (!reaching)
                break;
            file = reaching;
        }
        if (!pcm)
            self->_packets[n] = (AudioStreamPacketDescription){(SInt64)bytes, 0, s->size};
        bytes += s->size;
        n++;
    }
    *count = (UInt32)n;
    io->mBuffers[0].mData = n ? (void *)((const uint8_t *)file.bytes + start) : NULL;
    io->mBuffers[0].mDataByteSize = (UInt32)bytes;
    io->mBuffers[0].mNumberChannels = self->_format.mChannelsPerFrame;
    if (descriptions)
        *descriptions = pcm ? NULL : self->_packets;
    self->_nextSample += n;
    return noErr;
}

/* Packets that a decoder needs before one, for it to come out right. */
- (size_t)preroll
{
    switch (_format.mFormatID) {
    case kAudioFormatMPEG4AAC: case kAudioFormatMPEG4AAC_HE: case kAudioFormatMPEG4AAC_HE_V2: case kAudioFormatMPEGLayer3: return 2;
    case kAudioFormatOpus: return 4;
    case 'vorb': return 1;
    default: return 0;
    }
}

- (void)read:(float *)out from:(int64_t)frame count:(UInt32)count
{
    const UInt32 frameBytes = 4 * _channels;
    memset(out, 0, (size_t)count * frameBytes);
    if (frame < 0) {
        int64_t before = MIN(-frame, (int64_t)count);
        out += before * _channels;
        count -= (UInt32)before;
        frame += before;
    }
    if (!count || !_track->sampleCount || _failed)
        return;
    int64_t heldEnd = _heldStart + (int64_t)(_held.length / frameBytes);
    if (frame < _heldStart || frame > heldEnd + 32768 || !_converter) {
        size_t sample = [self sampleAtFrame:frame], preroll = [self preroll];
        sample = sample > preroll ? sample - preroll : 0;
        if (![self openForSample:sample]) {
            _failed = YES;
            return;
        }
        AudioConverterReset(_converter);
        _nextSample = sample;
        _held.length = 0;
        _heldStart = heldEnd = [self frameOfSample:sample];
        if (_format.mFormatID == 'vorb' && sample + 1 < _track->sampleCount)
            _heldStart = heldEnd = [self frameOfSample:sample + 1]; /* (Vorbis's decoder gives nothing for the first packet) */
    }
    while (heldEnd < frame + count) {
        /* keep a little of what went before: time stretching looks back */
        int64_t keep = MAX(_heldStart, frame - 8192);
        if (keep - _heldStart > 65536) {
            [_held replaceBytesInRange:NSMakeRange(0, (NSUInteger)(keep - _heldStart) * frameBytes) withBytes:NULL length:0];
            _heldStart = keep;
        }
        UInt32 frames = 8192;
        NSUInteger had = _held.length;
        _held.length = had + frames * frameBytes;
        AudioBufferList list = {1, {{_channels, frames * frameBytes, (uint8_t *)_held.mutableBytes + had}}};
        OSStatus status = AudioConverterFillComplexBuffer(_converter, supply_packets, (__bridge void *)self, &frames, &list, NULL);
        _held.length = had + (status == noErr ? frames : 0) * frameBytes;
        heldEnd = _heldStart + (int64_t)(_held.length / frameBytes);
        if (status != noErr || !frames) {
            /* a new description takes a new converter; otherwise the media ends here */
            if (_nextSample < _track->sampleCount && AVFSampleAt(_track, _nextSample).description != _description &&
                [self openForSample:_nextSample])
                continue;
            break;
        }
    }
    int64_t from = MAX(frame, _heldStart), to = MIN(frame + (int64_t)count, heldEnd);
    if (to > from)
        memcpy(out + (from - frame) * _channels, (const float *)_held.bytes + (from - _heldStart) * _channels, (size_t)(to - from) * frameBytes);
}

@end

/* The sound of one segment, a run of frames at a time, at the output's rate and channels. */
@interface AVFAudioPiece : NSObject
- (instancetype)initWithSegment:(AVFSegment *)segment source:(AVFAudioSource *)source rate:(double)rate channels:(UInt32)channels
                      algorithm:(AVAudioTimePitchAlgorithm)algorithm;
- (void)read:(float *)out count:(UInt32)count;
@end

enum { kGrain = 2048, kHop = kGrain / 2, kSearch = 512 };

@implementation AVFAudioPiece {
    AVFAudioSource *_source;
    double _start, _speed;
    int64_t _at;                /* frames read from the source, or made by the stretcher */
    BOOL _stretches;
    UInt32 _in, _mixed;         /* the source's channels, and those they are mixed to: the same, without a mix */
    NSData *_mix;
    AudioConverterRef _converter;
    NSMutableData *_scratch, *_mixing;
    /* the stretcher: grains of the source laid over each other at half their length */
    int64_t _grain;
    double _previous;           /* where the last grain came from */
    NSMutableData *_tail, *_ready;
    UInt32 _readyAt, _readyCount;
}

- (instancetype)initWithSegment:(AVFSegment *)segment source:(AVFAudioSource *)source rate:(double)rate channels:(UInt32)channels
                      algorithm:(AVAudioTimePitchAlgorithm)algorithm
{
    if ((self = [super init])) {
        _source = source;
        _in = _mixed = source.channels;
        if (_in > 2 && channels <= 2 && (_mix = AVFMixMatrix(source.format, _in, nil, channels)))
            _mixed = channels;
        _start = round(CMTimeGetSeconds(segment->source.start) * source.rate);
        _speed = segment.speed;
        double fromRate = source.rate;
        if (_speed != 1) {
            if ([algorithm isEqualToString:AVAudioTimePitchAlgorithmVarispeed])
                fromRate *= _speed;     /* faster and higher */
            else
                _stretches = YES;
        }
        if (fromRate != rate || _mixed != channels) {
            AudioStreamBasicDescription from = {fromRate, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                                4 * _mixed, 1, 4 * _mixed, _mixed, 32, 0};
            AudioStreamBasicDescription to = {rate, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                              4 * channels, 1, 4 * channels, channels, 32, 0};
            if (AudioConverterNew(&from, &to, &_converter) != noErr)
                return nil;
        }
        _scratch = [NSMutableData data];
        if (_stretches) {
            _tail = [NSMutableData dataWithLength:kHop * 4 * _in];
            _ready = [NSMutableData dataWithLength:kHop * 4 * _in];
        }
    }
    return self;
}

- (void)dealloc
{
    if (_converter)
        AudioConverterDispose(_converter);
}

/* The next half grain: the grain is taken near where the speed puts it, there where it goes on best from the last one. */
- (void)stretch
{
    double want = _start + (double)_grain * kHop * _speed, best = want;
    NSMutableData *window = [NSMutableData dataWithLength:(kGrain + 2 * kSearch) * 4 * _in];
    float *w = window.mutableBytes;
    [_source read:w from:(int64_t)want - kSearch count:kGrain + 2 * kSearch];
    int shift = kSearch;
    if (_grain) {
        NSMutableData *natural = [NSMutableData dataWithLength:kHop * 4 * _in];
        float *n = natural.mutableBytes;
        [_source read:n from:(int64_t)_previous + kHop count:kHop];
        double score = -INFINITY;
        for (int pass = 0; pass < 2; pass++) {
            int from = pass ? MAX(0, shift - 8) : 0, to = pass ? MIN(2 * kSearch, shift + 8) : 2 * kSearch;
            for (int s = from; s <= to; s += pass ? 1 : 8) {
                double dot = 0, energy = 1e-9;
                for (UInt32 i = 0; i < kHop * _in; i += _in * (pass ? 1 : 4)) {
                    double v = w[(UInt32)s * _in + i];
                    dot += v * n[i];
                    energy += v * v;
                }
                double value = dot / sqrt(energy);
                if (value > score) {
                    score = value;
                    shift = s;
                }
            }
        }
    }
    best = (double)((int64_t)want - kSearch + shift);
    const float *g = w + (UInt32)shift * _in;
    float *tail = _tail.mutableBytes, *ready = _ready.mutableBytes;
    for (UInt32 i = 0; i < kHop; i++) {
        float up = _grain ? 0.5f - 0.5f * cosf((float)M_PI * ((float)i + 0.5f) / kHop) : 1;
        for (UInt32 c = 0; c < _in; c++) {
            ready[i * _in + c] = tail[i * _in + c] * (1 - up) + g[i * _in + c] * up;
            tail[i * _in + c] = g[(i + kHop) * _in + c];
        }
    }
    _previous = best;
    _grain++;
    _readyAt = 0;
    _readyCount = kHop;
}

- (void)pull:(float *)out count:(UInt32)count
{
    if (!_mix) {
        [self pullUnmixed:out count:count];
        return;
    }
    if (!_mixing)
        _mixing = [NSMutableData data];
    _mixing.length = (size_t)count * 4 * _in;
    float *from = _mixing.mutableBytes;
    [self pullUnmixed:from count:count];
    const float *gains = _mix.bytes;
    for (UInt32 i = 0; i < count; i++, from += _in)
        for (UInt32 o = 0; o < _mixed; o++) {
            float sum = 0;
            for (UInt32 k = 0; k < _in; k++)
                sum += from[k] * gains[k * _mixed + o];
            *out++ = sum;
        }
}

- (void)pullUnmixed:(float *)out count:(UInt32)count
{
    if (!_stretches) {
        [_source read:out from:(int64_t)_start + _at count:count];
        _at += count;
        return;
    }
    while (count) {
        if (!_readyCount)
            [self stretch];
        UInt32 n = MIN(count, _readyCount);
        memcpy(out, (const float *)_ready.bytes + _readyAt * _in, n * 4 * _in);
        out += n * _in;
        count -= n;
        _readyAt += n;
        _readyCount -= n;
    }
}

static OSStatus
supply_piece(AudioConverterRef converter, UInt32 *count, AudioBufferList *io, AudioStreamPacketDescription **descriptions, void *info)
{
    (void)converter; (void)descriptions;
    AVFAudioPiece *self = (__bridge AVFAudioPiece *)info;
    UInt32 n = MIN(*count, 8192u);
    self->_scratch.length = n * 4 * self->_mixed;
    [self pull:self->_scratch.mutableBytes count:n];
    io->mBuffers[0].mData = self->_scratch.mutableBytes;
    io->mBuffers[0].mDataByteSize = n * 4 * self->_mixed;
    io->mBuffers[0].mNumberChannels = self->_mixed;
    *count = n;
    return noErr;
}

- (void)read:(float *)out count:(UInt32)count
{
    if (!_converter) {
        [self pull:out count:count];
        return;
    }
    AudioStreamBasicDescription to;
    UInt32 size = sizeof to;
    AudioConverterGetProperty(_converter, kAudioConverterCurrentOutputStreamDescription, &size, &to);
    while (count) {
        UInt32 n = count;
        AudioBufferList list = {1, {{to.mChannelsPerFrame, n * to.mBytesPerFrame, out}}};
        if (AudioConverterFillComplexBuffer(_converter, supply_piece, (__bridge void *)self, &n, &list, NULL) != noErr || !n) {
            memset(out, 0, count * to.mBytesPerFrame);
            return;
        }
        out += n * to.mChannelsPerFrame;
        count -= n;
    }
}

@end

@implementation AVFAudioTimeline {
    NSArray<AVFSegment *> *_segments;
    AVAudioTimePitchAlgorithm _algorithm;
    double _rate;
    UInt32 _channels;
    CMTime _start;
    NSUInteger _segment;
    AVFAudioPiece *_piece;
    NSMapTable<AVFTrack *, AVFAudioSource *> *_sources;
}

- (instancetype)initWithSegments:(NSArray<AVFSegment *> *)segments range:(CMTimeRange)range rate:(double)rate channels:(UInt32)channels
                       algorithm:(AVAudioTimePitchAlgorithm)algorithm
{
    if ((self = [super init])) {
        _segments = AVFSegmentsInRange(segments, range);
        _algorithm = [algorithm copy];
        _rate = rate;
        _channels = channels;
        _start = range.start;
        _sources = [NSMapTable strongToStrongObjectsMapTable];
        _count = _segments.count ? [self frameAt:CMTimeRangeGetEnd(_segments.lastObject->target)] : 0;
    }
    return self;
}

- (int64_t)frameAt:(CMTime)time { return (int64_t)llround(CMTimeGetSeconds(CMTimeSubtract(time, _start)) * _rate); }

- (UInt32)read:(float *)frames max:(UInt32)max stopsAtGaps:(BOOL)stops
{
    UInt32 done = 0;
    while (done < max && _segment < _segments.count) {
        AVFSegment *s = _segments[_segment];
        int64_t end = [self frameAt:CMTimeRangeGetEnd(s->target)];
        if (_position >= end) {
            _piece = nil;
            _segment++;
            if (stops && done && _segment < _segments.count && _segments[_segment]->empty)
                break;
            continue;
        }
        UInt32 n = (UInt32)MIN((int64_t)(max - done), end - _position);
        float *out = frames + done * _channels;
        if (!s->empty && !_piece) {
            AVFAudioSource *source = [_sources objectForKey:s->track];
            if (!source && (source = [[AVFAudioSource alloc] initWithTrack:s->track data:s->data]))
                [_sources setObject:source forKey:s->track];
            _piece = source ? [[AVFAudioPiece alloc] initWithSegment:s source:source rate:_rate channels:_channels algorithm:_algorithm] : nil;
        }
        if (_piece)
            [_piece read:out count:n];
        else
            memset(out, 0, (size_t)n * 4 * _channels);
        done += n;
        _position += n;
    }
    return done;
}

@end

/* High-Efficiency AAC says it is its core; it is played as the fullest of what it can be. */
const AudioStreamBasicDescription *
AVFFullestFormat(CMAudioFormatDescriptionRef format)
{
    const AudioFormatListItem *fullest = CMAudioFormatDescriptionGetRichestDecodableFormat(format);
    const AudioStreamBasicDescription *stored = CMAudioFormatDescriptionGetStreamBasicDescription(format);
    return fullest && stored && stored->mFormatID == kAudioFormatMPEG4AAC ? &fullest->mASBD : stored;
}

NSDictionary *
AVFPCMSettingsForSource(NSDictionary *settings, const AudioStreamBasicDescription *source)
{
    if (settings[AVLinearPCMBitDepthKey] || settings[AVLinearPCMIsFloatKey])
        return settings;
    NSMutableDictionary *full = [settings mutableCopy];
    UInt32 bits = 32;
    BOOL floats = YES, big = NO;
    if (source->mFormatID == kAudioFormatLinearPCM) {
        bits = source->mBitsPerChannel;
        floats = (source->mFormatFlags & kAudioFormatFlagIsFloat) != 0;
        big = (source->mFormatFlags & kAudioFormatFlagIsBigEndian) != 0;
    } else if (source->mFormatID == kAudioFormatAppleLossless && source->mFormatFlags) {
        bits = source->mFormatFlags == 1 ? 16 : source->mFormatFlags == 4 ? 32 : 24;
        floats = NO;
    }
    full[AVLinearPCMBitDepthKey] = @(bits);
    full[AVLinearPCMIsFloatKey] = @(floats);
    if (!full[AVLinearPCMIsBigEndianKey])
        full[AVLinearPCMIsBigEndianKey] = @(big);
    return full;
}

const AudioStreamBasicDescription *
AVFAudioFormatOfTrack(AVAssetTrack *track)
{
    CMAudioFormatDescriptionRef format = (__bridge CMAudioFormatDescriptionRef)track.formatDescriptions.firstObject;
    return format && CMFormatDescriptionGetMediaType(format) == kCMMediaType_Audio ? AVFFullestFormat(format) : NULL;
}

AudioStreamBasicDescription
AVFLinearPCMFormat(NSDictionary *settings, double rate, UInt32 channels)
{
    AudioStreamBasicDescription out = {0};
    out.mFormatID = kAudioFormatLinearPCM;
    out.mSampleRate = settings[AVSampleRateKey] ? [settings[AVSampleRateKey] doubleValue] : rate;
    out.mChannelsPerFrame = settings[AVNumberOfChannelsKey] ? [settings[AVNumberOfChannelsKey] unsignedIntValue] : channels;
    BOOL isFloat = [settings[AVLinearPCMIsFloatKey] boolValue], planar = [settings[AVLinearPCMIsNonInterleaved] boolValue];
    out.mBitsPerChannel = settings[AVLinearPCMBitDepthKey] ? [settings[AVLinearPCMBitDepthKey] unsignedIntValue] : (isFloat ? 32 : 16);
    out.mFormatFlags = kAudioFormatFlagIsPacked | (isFloat ? kAudioFormatFlagIsFloat : kAudioFormatFlagIsSignedInteger) |
                       ([settings[AVLinearPCMIsBigEndianKey] boolValue] ? kAudioFormatFlagIsBigEndian : 0) |
                       (planar ? kAudioFormatFlagIsNonInterleaved : 0);
    out.mBytesPerFrame = out.mBitsPerChannel / 8 * (planar ? 1 : out.mChannelsPerFrame);
    out.mBytesPerPacket = out.mBytesPerFrame;
    out.mFramesPerPacket = 1;
    return out;
}

NSData *
AVFMixMatrix(CMAudioFormatDescriptionRef source, UInt32 from, NSData *layout, UInt32 to)
{
    size_t size = 0;
    const AudioChannelLayout *stored = source ? CMAudioFormatDescriptionGetChannelLayout(source, &size) : NULL;
    AudioChannelLayout usual[2] = {{0}, {0}};
    UInt32 counts[2] = {from, to}, bytes = from * to * 4;
    const AudioChannelLayout *pair[2] = {size ? stored : NULL, layout.length ? layout.bytes : NULL};
    for (int i = 0; i < 2; i++)
        if (!pair[i]) {
            if (counts[i] > 2)
                return nil; /* (nobody said which channels these are) */
            usual[i].mChannelLayoutTag = counts[i] == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo;
            pair[i] = &usual[i];
        }
    NSMutableData *mix = [NSMutableData dataWithLength:bytes];
    return AudioFormatGetProperty(kAudioFormatProperty_MatrixMixMap, sizeof pair, pair, &bytes, mix.mutableBytes) == noErr ? mix : nil;
}

CMAudioFormatDescriptionRef
AVFCreatePCMDescription(const AudioStreamBasicDescription *format, CMAudioFormatDescriptionRef source)
{
    CMAudioFormatDescriptionRef description = NULL;
    AudioChannelLayout usual = {.mChannelLayoutTag = format->mChannelsPerFrame == 1 ? kAudioChannelLayoutTag_Mono : kAudioChannelLayoutTag_Stereo};
    const AudioChannelLayout *layout = &usual;
    size_t size = offsetof(AudioChannelLayout, mChannelDescriptions);
    const AudioStreamBasicDescription *from = source ? CMAudioFormatDescriptionGetStreamBasicDescription(source) : NULL;
    size_t own = 0;
    const AudioChannelLayout *sources = from && from->mChannelsPerFrame == format->mChannelsPerFrame ? CMAudioFormatDescriptionGetChannelLayout(source, &own) : NULL;
    if (own >= sizeof usual || format->mChannelsPerFrame > 2) {
        layout = sources, size = own;
        /* (with room for a description, though a tag needs none) */
        if (layout && size < sizeof usual)
            usual = (AudioChannelLayout){.mChannelLayoutTag = layout->mChannelLayoutTag, .mChannelBitmap = layout->mChannelBitmap}, layout = &usual, size = sizeof usual;
    }
    CMAudioFormatDescriptionCreate(NULL, format, layout ? size : 0, layout, 0, NULL, NULL, &description);
    return description;
}

CMSampleBufferRef
AVFCreatePCMSampleBuffer(const float *frames, UInt32 count, const AudioStreamBasicDescription *format, CMAudioFormatDescriptionRef *description,
                         AudioConverterRef *converter, CMTime time)
{
    UInt32 channels = format->mChannelsPerFrame, planes = format->mFormatFlags & kAudioFormatFlagIsNonInterleaved ? channels : 1;
    AudioStreamBasicDescription from = {format->mSampleRate, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked,
                                        4 * channels, 1, 4 * channels, channels, 32, 0};
    if (!*description)
        *description = AVFCreatePCMDescription(format, NULL);
    BOOL same = !memcmp(&from, format, sizeof from);
    if (!same && !*converter && AudioConverterNew(&from, format, converter) != noErr)
        return NULL;
    size_t plane = (size_t)count * format->mBytesPerFrame, size = plane * planes;
    CMBlockBufferRef block = NULL;
    char *bytes = NULL;
    if (CMBlockBufferCreateWithMemoryBlock(NULL, NULL, size, NULL, NULL, 0, size, kCMBlockBufferAssureMemoryNowFlag, &block) != noErr ||
        CMBlockBufferGetDataPointer(block, 0, NULL, NULL, &bytes) != noErr) {
        if (block)
            CFRelease(block);
        return NULL;
    }
    OSStatus status = noErr;
    if (same) {
        memcpy(bytes, frames, size);
    } else {
        AudioBufferList *list = calloc(1, sizeof *list + planes * sizeof(AudioBuffer));
        list->mNumberBuffers = planes;
        for (UInt32 i = 0; i < planes; i++)
            list->mBuffers[i] = (AudioBuffer){planes == 1 ? channels : 1, (UInt32)plane, bytes + i * plane};
        AudioBufferList in = {1, {{channels, count * 4 * channels, (void *)frames}}};
        status = AudioConverterConvertComplexBuffer(*converter, count, &in, list);
        free(list);
    }
    CMSampleBufferRef buffer = NULL;
    if (status == noErr)
        CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, block, *description, count, time, NULL, &buffer);
    CFRelease(block);
    return buffer;
}
