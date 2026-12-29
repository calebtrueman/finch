/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVStreamDataParser: movies in fragments (ISO/IEC 14496-12), given in pieces of any size, as WebKit's MediaSource gets
 * them from a page. The delegate hears of each movie header as an asset, and gets the samples as soon as their bytes are
 * there: pictures one by one, sound in half seconds. Nothing is kept that has been handed on. The class isn't in the
 * SDK; how it behaves was measured on macOS 26.4 (avstreamparser-test).
 *
 * It reads fragmented MPEG-4 and QuickTime only, and says so when asked: Apple's takes transport streams, MP3, ADTS and
 * WebVTT too, and HEVC whose parameter sets are among the samples ('hev1').
 */
#import "AVFInternal.h"
#import "AVFTimeline.h"

@interface AVAssetTrack (StreamDataFinch)
- (instancetype)initWithFinchTrack:(AVFTrack *)track movie:(AVFMovie *)movie asset:(AVAsset *)asset;
@end

/* What has been read of the stream: its header. */
@interface AVStreamDataAsset : AVAsset
@end

@implementation AVStreamDataAsset {
@public
    AVFMovie *_movie;
    NSArray<AVAssetTrack *> *_tracks;
}

- (instancetype)initWithMovie:(AVFMovie *)movie
{
    if ((self = [super init])) {
        _movie = movie;
        NSMutableArray *tracks = [NSMutableArray array];
        for (AVFTrack *t in movie->tracks)
            [tracks addObject:[[AVAssetTrack alloc] initWithFinchTrack:t movie:movie asset:self]];
        _tracks = tracks;
    }
    return self;
}

- (NSArray<AVAssetTrack *> *)tracks { return _tracks; }
- (CMTime)duration { return CMTimeMake((int64_t)_movie->duration, (int32_t)(_movie->timescale ?: 600)); }
- (CMTime)overallDurationHint { return _movie->durationHint; }
- (float)preferredRate { return (float)_movie->rate; }
- (float)preferredVolume { return _movie->volume; }
- (CGAffineTransform)preferredTransform { return _movie->matrix; }
- (BOOL)isPlayable { return _tracks.count > 0; }
- (BOOL)canContainFragments { return _movie->takesFragments; }
@end

typedef NS_ENUM(NSInteger, AVStreamDataParserStatus) {
    AVStreamDataParserStatusUnknown,  /* nothing yet that is a movie's */
    AVStreamDataParserStatusWaiting,  /* a movie, whose header isn't there yet */
    AVStreamDataParserStatusReady,
    AVStreamDataParserStatusFailed,
};

@class AVStreamDataParser;
@protocol AVStreamDataParserOutputHandling <NSObject>
@optional
- (void)streamDataParser:(AVStreamDataParser *)parser didParseStreamDataAsAsset:(AVAsset *)asset;
- (void)streamDataParser:(AVStreamDataParser *)parser didParseStreamDataAsAsset:(AVAsset *)asset withDiscontinuity:(BOOL)discontinuity;
- (void)streamDataParser:(AVStreamDataParser *)parser didFailToParseStreamDataWithError:(NSError *)error;
- (void)streamDataParser:(AVStreamDataParser *)parser didProvideMediaData:(CMSampleBufferRef)sample forTrackID:(CMPersistentTrackID)track
               mediaType:(AVMediaType)type flags:(NSUInteger)flags;
- (void)streamDataParser:(AVStreamDataParser *)parser didReachEndOfTrackWithTrackID:(CMPersistentTrackID)track mediaType:(AVMediaType)type;
@end

@interface AVStreamDataParser : NSObject
@property (nonatomic, weak) id<AVStreamDataParserOutputHandling> delegate;
@property (nonatomic, readonly) AVAsset *asset;
@property (nonatomic, readonly) AVStreamDataParserStatus status;
@property (nonatomic, readonly) NSError *error;
@end

typedef struct {
    uint32_t track, description, duration, size, flags;
} Defaults;

typedef struct {
    uint32_t size, duration, flags;
    int32_t offset; /* from when it's decoded to when it's shown */
} Sample;

/* Samples handed on together, as soon as the last of them is there. */
@interface AVFStreamGroup : NSObject {
@public
    AVFTrack *track;
    AVMediaType type;
    CMFormatDescriptionRef format; /* the track's */
    uint64_t start, end;           /* where in the stream */
    int64_t decodeTime;
    NSData *samples;               /* of Sample */
}
@end
@implementation AVFStreamGroup
@end

#pragma mark - Boxes

typedef struct {
    const uint8_t *p, *end;
    bool bad;
} Reader;

static uint32_t
r32(Reader *r)
{
    if (r->end - r->p < 4) {
        r->bad = true;
        return 0;
    }
    uint32_t v = (uint32_t)r->p[0] << 24 | (uint32_t)r->p[1] << 16 | (uint32_t)r->p[2] << 8 | r->p[3];
    r->p += 4;
    return v;
}

static uint64_t
r64(Reader *r)
{
    uint64_t high = r32(r);
    return high << 32 | r32(r);
}

/* A box's size (0: to the end of the file) and header, if they are there. */
static bool
box_at(const uint8_t *p, size_t n, uint32_t *type, uint64_t *size, size_t *header)
{
    Reader r = {p, p + n, false};
    *size = r32(&r);
    *type = r32(&r);
    *header = 8;
    if (*size == 1)
        *size = r64(&r), *header = 16;
    return !r.bad;
}

/* The next box in a box. */
static bool
next_box(Reader *r, uint32_t *type, Reader *body)
{
    uint64_t size;
    size_t header, left = (size_t)(r->end - r->p);
    if (!left)
        return false;
    if (!box_at(r->p, left, type, &size, &header) || (size && size < header) || size > left) {
        r->bad = true;
        return false;
    }
    if (!size)
        size = left;
    *body = (Reader){r->p + header, r->p + size, false};
    r->p += size;
    return true;
}

#pragma mark -

@implementation AVStreamDataParser {
    NSMutableData *_bytes;  /* those of the stream from _from on */
    uint64_t _from, _next;  /* and where its next box begins */
    BOOL _isMovie, _isNot;  /* what its first bytes said */
    NSData *_kind;          /* its 'ftyp' */
    AVStreamDataAsset *_asset;
    AVFMovie *_movie;
    NSData *_defaults;      /* of Defaults: what the header says of the tracks' fragments; nil: there are to be none */
    NSMutableArray<AVFStreamGroup *> *_waiting; /* for their bytes, in the stream's order */
    NSMutableSet<NSNumber *> *_unwanted;
    NSMutableDictionary<NSNumber *, id> *_inStream; /* tracks' descriptions with the parameter sets found last among their samples */
}

+ (NSArray<NSString *> *)audiovisualMIMETypes
{
    return @[ @"application/mp4", @"audio/3gpp", @"audio/3gpp2", @"audio/mp4", @"audio/x-m4a", @"audio/x-m4b", @"audio/x-m4p", @"audio/x-m4r", @"audio/x-quicktime",
              @"video/3gpp", @"video/3gpp2", @"video/mp4", @"video/quicktime", @"video/x-m4v" ];
}

/* The codecs a type names, or nil if it names none. */
static NSString *
codecs_of(NSString *type)
{
    NSCharacterSet *spaces = NSCharacterSet.whitespaceCharacterSet;
    NSArray<NSString *> *parts = [type componentsSeparatedByString:@";"];
    for (NSString *part in [parts subarrayWithRange:NSMakeRange(1, parts.count - 1)]) {
        NSString *p = [part stringByTrimmingCharactersInSet:spaces];
        if ([p.lowercaseString hasPrefix:@"codecs="])
            return [[p substringFromIndex:7] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@"\" "]];
    }
    return nil;
}

+ (BOOL)canParseExtendedMIMEType:(NSString *)extendedMIMEType
{
    NSString *type = [extendedMIMEType componentsSeparatedByString:@";"].firstObject;
    type = [type stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].lowercaseString;
    if (!type || ![[self audiovisualMIMETypes] containsObject:type])
        return NO;
    NSString *codecs = codecs_of(extendedMIMEType);
    if (!codecs.length)
        return YES;
    for (NSString *named in [codecs componentsSeparatedByString:@","]) {
        NSString *codec = [named stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
        if ([codec hasPrefix:@"avc3"]) /* (a player doesn't take it from a file; here it comes out as 'avc1') */
            codec = [@"avc1" stringByAppendingString:[codec substringFromIndex:4]];
        if (![AVURLAsset isPlayableExtendedMIMEType:[NSString stringWithFormat:@"video/mp4; codecs=\"%@\"", codec]])
            return NO;
    }
    return YES;
}

/* What the samples are, for a stream whose codecs are these: their parameter sets are in the format description. */
+ (NSString *)outputMIMECodecParameterForInputMIMECodecParameter:(NSString *)codecs
{
    NSMutableArray<NSString *> *out = [NSMutableArray array];
    for (NSString *codec in [codecs componentsSeparatedByString:@","]) {
        NSString *c = codec;
        for (NSArray<NSString *> *pair in @[ @[ @"avc3", @"avc1" ], @[ @"hev1", @"hvc1" ] ]) {
            NSRange named = [codec rangeOfString:pair[0]];
            if (named.length && ![[codec substringToIndex:named.location] stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet].length)
                c = [codec stringByReplacingCharactersInRange:named withString:pair[1]];
        }
        [out addObject:c];
    }
    return codecs ? [out componentsJoinedByString:@","] : nil;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _bytes = [NSMutableData data];
        _waiting = [NSMutableArray array];
        _unwanted = [NSMutableSet set];
    }
    return self;
}

- (AVAsset *)asset { return _asset; }

- (BOOL)shouldProvideMediaDataForTrackID:(CMPersistentTrackID)track { return ![_unwanted containsObject:@(track)]; }

- (void)setShouldProvideMediaData:(BOOL)provide forTrackID:(CMPersistentTrackID)track
{
    if (provide)
        [_unwanted removeObject:@(track)];
    else
        [_unwanted addObject:@(track)];
}

/* (samples are handed on when they are whole, so none are ever held back) */
- (void)providePendingMediaData {}

- (void)appendStreamData:(NSData *)data { [self appendStreamData:data withFlags:0]; }

- (void)appendStreamData:(NSData *)data withFlags:(NSUInteger)flags
{
    if (_status == AVStreamDataParserStatusFailed) {
        NSLog(@"AVStreamDataParser: what comes after an error isn't read");
        return;
    }
    if (_isNot)
        return;
    if (flags & 1 && _isMovie) {
        /* what follows has nothing to do with what isn't whole yet */
        _from += _bytes.length;
        _next = _from;
        _bytes.length = 0;
        [_waiting removeAllObjects];
    }
    [_bytes appendData:data];
    if (![self _finchReadOn]) {
        _error = AVFError(AVErrorFailedToParse, nil);
        _status = AVStreamDataParserStatusFailed;
        _bytes = nil;
        [_waiting removeAllObjects];
        id<AVStreamDataParserOutputHandling> delegate = _delegate;
        if ([delegate respondsToSelector:@selector(streamDataParser:didFailToParseStreamDataWithError:)])
            [delegate streamDataParser:self didFailToParseStreamDataWithError:_error];
        return;
    }
    _status = _asset ? AVStreamDataParserStatusReady : _isMovie ? AVStreamDataParserStatusWaiting : AVStreamDataParserStatusUnknown;
    /* let go of what nothing needs any more */
    uint64_t needed = _next, end = _from + _bytes.length;
    for (AVFStreamGroup *g in _waiting)
        needed = MIN(needed, g->start);
    size_t gone = (size_t)(MIN(needed, end) - _from);
    if (gone) {
        [_bytes replaceBytesInRange:NSMakeRange(0, gone) withBytes:NULL length:0];
        _from += gone;
    }
}

/* false: it's malformed. */
- (bool)_finchReadOn
{
    for (;;) {
        [self _finchHandOn];
        uint64_t end = _from + _bytes.length, size;
        if (_next >= end)
            return true;
        const uint8_t *p = (const uint8_t *)_bytes.bytes + (_next - _from);
        size_t n = (size_t)(end - _next), header;
        uint32_t type;
        if (!box_at(p, n, &type, &size, &header))
            return true;
        if (!_isMovie && type != 'ftyp') {
            _isNot = YES;
            _bytes.length = 0;
            return true;
        }
        if (size && size < header)
            return false;
        if (type == 'ftyp' || type == 'moov' || type == 'moof') {
            if (!size || size > n)
                return true;
            _isMovie = YES;
            NSData *box = [NSData dataWithBytes:p length:(size_t)size];
            if (type == 'ftyp')
                _kind = box;
            else if (type == 'moov' ? ![self _finchReadHeader:box] : ![self _finchReadFragment:box at:_next headerSize:header])
                return false;
        }
        _next = size && size <= UINT64_MAX - _next ? _next + size : UINT64_MAX;
    }
}

- (bool)_finchReadHeader:(NSData *)moov
{
    NSMutableData *head = [NSMutableData dataWithData:_kind];
    [head appendData:moov];
    AVFMovie *movie = [AVFMovie movieWithData:head error:NULL];
    if (!movie)
        return false;
    /* AVFMovie counts sound's edits from after what its encoder added, for files; here they are as the header has them */
    for (AVFTrack *t in movie->tracks)
        if (t->hidden && t->editCount) {
            AVFEdit *last = &t->edits[t->editCount - 1];
            last->mediaTime -= t->hidden;
            t->hidden = t->skipped = 0;
            t->grown = t->grownMedia = kCMTimeInvalid;
        }
    NSMutableData *defaults = nil;
    uint32_t type;
    uint64_t size;
    size_t header;
    box_at(moov.bytes, moov.length, &type, &size, &header);
    Reader r = {(const uint8_t *)moov.bytes + header, (const uint8_t *)moov.bytes + moov.length, false}, body, inner;
    while (next_box(&r, &type, &body)) {
        if (type != 'mvex')
            continue;
        defaults = [NSMutableData data];
        while (next_box(&body, &type, &inner))
            if (type == 'trex') {
                r32(&inner);
                Defaults d;
                d.track = r32(&inner), d.description = r32(&inner), d.duration = r32(&inner), d.size = r32(&inner), d.flags = r32(&inner);
                if (!inner.bad)
                    [defaults appendBytes:&d length:sizeof d];
            }
    }
    id<AVStreamDataParserOutputHandling> delegate = _delegate;
    BOOL another = _asset != nil;
    if (another && [delegate respondsToSelector:@selector(streamDataParser:didReachEndOfTrackWithTrackID:mediaType:)])
        for (AVAssetTrack *t in _asset.tracks)
            [delegate streamDataParser:self didReachEndOfTrackWithTrackID:t.trackID mediaType:t.mediaType];
    _inStream = nil;
    _movie = movie;
    _defaults = defaults;
    _asset = [[AVStreamDataAsset alloc] initWithMovie:movie];
    if ([delegate respondsToSelector:@selector(streamDataParser:didParseStreamDataAsAsset:withDiscontinuity:)])
        [delegate streamDataParser:self didParseStreamDataAsAsset:_asset withDiscontinuity:another];
    else if ([delegate respondsToSelector:@selector(streamDataParser:didParseStreamDataAsAsset:)])
        [delegate streamDataParser:self didParseStreamDataAsAsset:_asset];
    return true;
}

- (bool)_finchReadFragment:(NSData *)moof at:(uint64_t)at headerSize:(size_t)header
{
    if (!_defaults)
        return !_asset; /* (before any header there's nothing to say of it) */
    [_waiting removeAllObjects];
    Reader r = {(const uint8_t *)moof.bytes + header, (const uint8_t *)moof.bytes + moof.length, false}, traf;
    uint32_t type;
    uint64_t dataEnd = at; /* of the track before */
    while (next_box(&r, &type, &traf))
        if (type == 'traf' && ![self _finchReadTrack:traf at:at dataEnd:&dataEnd])
            return false;
    [_waiting sortWithOptions:NSSortStable usingComparator:^(AVFStreamGroup *a, AVFStreamGroup *b) {
        return a->end < b->end ? NSOrderedAscending : a->end > b->end ? NSOrderedDescending : NSOrderedSame;
    }];
    return !r.bad;
}

- (bool)_finchReadTrack:(Reader)traf at:(uint64_t)at dataEnd:(uint64_t *)dataEnd
{
    Reader s = traf, body, head = {0}, times = {0};
    uint32_t type;
    while (next_box(&s, &type, &body))
        if (type == 'tfhd')
            head = body;
        else if (type == 'tfdt')
            times = body;
    if (s.bad || !head.p)
        return false;
    uint32_t flags = r32(&head) & 0xFFFFFF, trackID = r32(&head);
    Defaults d = {0};
    const Defaults *all = _defaults.bytes;
    for (size_t i = 0; i < _defaults.length / sizeof *all; i++)
        if (all[i].track == trackID)
            d = all[i];
    AVAssetTrack *track = nil;
    AVFTrack *t = nil;
    for (NSUInteger i = 0; i < _movie->tracks.count; i++)
        if (_movie->tracks[i]->trackID == trackID)
            t = _movie->tracks[i], track = _asset.tracks[i];
    uint64_t base = flags & 0x20000 ? at : *dataEnd;
    if (flags & 1)
        base = r64(&head);
    if (flags & 2)
        d.description = r32(&head);
    if (flags & 8)
        d.duration = r32(&head);
    if (flags & 0x10)
        d.size = r32(&head);
    if (flags & 0x20)
        d.flags = r32(&head);
    if (head.bad || !t || !d.description || d.description > t->formatDescriptions.count)
        return false;
    int64_t time = 0;
    if (times.p) {
        time = r32(&times) >> 24 ? (int64_t)r64(&times) : r32(&times);
        if (times.bad)
            return false;
    }
    BOOL sound = t->handler == 'soun';
    int64_t enough = t->timescale / 2;
    uint64_t place = base;
    s = traf;
    while (next_box(&s, &type, &body)) {
        if (type != 'trun')
            continue;
        uint32_t run = r32(&body) & 0xFFFFFF, count = r32(&body), first = d.flags;
        if (run & 1)
            place = base + (uint64_t)(int64_t)(int32_t)r32(&body);
        if (run & 4)
            first = r32(&body);
        size_t row = 4 * (size_t)(!!(run & 0x100) + !!(run & 0x200) + !!(run & 0x400) + !!(run & 0x800));
        /* (one that says nothing of its samples could claim any number of them) */
        if (body.bad || (row ? count > (size_t)(body.end - body.p) / row : count > 1u << 20) || place < at)
            return false;
        NSMutableData *samples = [NSMutableData data];
        uint64_t start = place;
        int64_t from = time;
        for (uint32_t i = 0; i < count; i++) {
            Sample one = {d.size, d.duration, i ? d.flags : first, 0};
            if (run & 0x100)
                one.duration = r32(&body);
            if (run & 0x200)
                one.size = r32(&body);
            if (run & 0x400)
                one.flags = r32(&body);
            if (run & 0x800)
                one.offset = (int32_t)r32(&body);
            [samples appendBytes:&one length:sizeof one];
            place += one.size;
            if (__builtin_add_overflow(time, (int64_t)one.duration, &time))
                return false;
            if (sound && i + 1 < count && time - from < enough)
                continue;
            AVFStreamGroup *g = [AVFStreamGroup new];
            g->track = t, g->type = track.mediaType;
            g->format = (__bridge CMFormatDescriptionRef)t->formatDescriptions[d.description - 1];
            g->start = start, g->end = place, g->decodeTime = from, g->samples = samples;
            [_waiting addObject:g];
            samples = [NSMutableData data];
            start = place, from = time;
        }
    }
    *dataEnd = place;
    return !s.bad;
}

#pragma mark Samples

/* A time in a track's media as one in the movie: from where its edit starts. */
static CMTime
movie_time(const AVFMovie *m, const AVFTrack *t, int64_t media)
{
    CMTime time = media ? CMTimeMake(media, (int32_t)t->timescale) : kCMTimeZero;
    if (t->editCount != 1 && (t->editCount != 2 || t->edits[0].mediaTime >= 0))
        return time;
    int64_t starts = t->edits[t->editCount - 1].mediaTime;
    if (starts > 0)
        return CMTimeSubtract(time, CMTimeMake(starts, (int32_t)t->timescale));
    return !media && !starts && t->editCount == 1 ? CMTimeMake(0, (int32_t)m->timescale) : time;
}

/* H.264 whose parameter sets may be among its samples ('avc3'): its description, as 'avc1' with the sets that hold for these
   samples. As on macOS the size stays the one the track is described with, and the sets' places in the samples are filled
   with filler (NAL units of type 12). */
static CMFormatDescriptionRef
copy_with_sets(CMFormatDescriptionRef format, const AVFStreamGroup *g, uint8_t *bytes) CF_RETURNS_RETAINED
{
    int lengthSize = 4;
    size_t had = 0;
    CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, 0, NULL, NULL, &had, &lengthSize);
    NSMutableArray<NSData *> *sps = [NSMutableArray array], *pps = [NSMutableArray array];
    const Sample *s = g->samples.bytes;
    uint8_t *p = bytes;
    for (size_t i = 0; i < g->samples.length / sizeof *s; i++) {
        uint8_t *end = p + s[i].size;
        for (uint8_t *q = p; end - q > lengthSize;) {
            size_t n = 0;
            for (int b = 0; b < lengthSize; b++)
                n = n << 8 | *q++;
            if (!n || n > (size_t)(end - q))
                break;
            NSMutableArray *kind = (*q & 31) == 7 && n > 3 ? sps : (*q & 31) == 8 ? pps : nil;
            NSData *set = kind ? [NSData dataWithBytes:q length:n] : nil;
            if (set && ![kind containsObject:set])
                [kind addObject:set];
            if (set) {
                memset(q, 0xff, n);
                q[0] = 12;
                if (n > 1)
                    q[n - 1] = 0x80;
            }
            q += n;
        }
        p = end;
    }
    BOOL found = sps.count || pps.count;
    if (!found && CMFormatDescriptionGetMediaSubType(format) == kCMVideoCodecType_H264)
        return (CMFormatDescriptionRef)CFRetain(format);
    CFDictionaryRef all = CMFormatDescriptionGetExtensions(format);
    NSMutableDictionary *extensions = [(__bridge NSDictionary *)all mutableCopy] ?: [NSMutableDictionary dictionary];
    if (found) {
        /* (of a kind that isn't there, those from before still hold) */
        BOOL newSPS = sps.count, newPPS = pps.count;
        for (size_t i = 0; i < had; i++) {
            const uint8_t *set;
            size_t n;
            if (CMVideoFormatDescriptionGetH264ParameterSetAtIndex(format, i, &set, &n, NULL, NULL) != noErr || !n)
                continue;
            if ((*set & 31) == 7 ? !newSPS : !newPPS)
                [(*set & 31) == 7 ? sps : pps addObject:[NSData dataWithBytes:set length:n]];
        }
        NSArray<NSData *> *sets = [sps arrayByAddingObjectsFromArray:pps];
        const uint8_t *pointers[64];
        size_t sizes[64], n = MIN(sets.count, 64u);
        for (size_t i = 0; i < n; i++)
            pointers[i] = sets[i].bytes, sizes[i] = sets[i].length;
        CMFormatDescriptionRef made = NULL;
        if (CMVideoFormatDescriptionCreateFromH264ParameterSets(NULL, n, pointers, sizes, lengthSize, &made) != noErr)
            return (CMFormatDescriptionRef)CFRetain(format); /* (broken ones: the decoder says so) */
        NSDictionary *atoms = (__bridge NSDictionary *)CMFormatDescriptionGetExtension(made, kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms);
        NSMutableDictionary *mine = [NSMutableDictionary dictionaryWithDictionary:extensions[(id)kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms]];
        [mine addEntriesFromDictionary:atoms];
        extensions[(id)kCMFormatDescriptionExtension_SampleDescriptionExtensionAtoms] = mine;
        CFRelease(made);
    }
    CMVideoDimensions size = CMVideoFormatDescriptionGetDimensions(format);
    CMFormatDescriptionRef out = NULL;
    CMVideoFormatDescriptionCreate(NULL, kCMVideoCodecType_H264, size.width, size.height, (__bridge CFDictionaryRef)extensions, &out);
    return out ?: (CMFormatDescriptionRef)CFRetain(format);
}

static CMSampleBufferRef
copy_samples(const AVFMovie *m, const AVFStreamGroup *g, CMFormatDescriptionRef format, const uint8_t *bytes)
{
    const AVFTrack *t = g->track;
    const Sample *s = g->samples.bytes;
    size_t n = g->samples.length / sizeof *s, length = (size_t)(g->end - g->start);
    NSMutableData *timingData = [NSMutableData dataWithLength:n * sizeof(CMSampleTimingInfo)], *sizeData = [NSMutableData dataWithLength:n * sizeof(size_t)];
    CMSampleTimingInfo *timing = timingData.mutableBytes;
    size_t *sizes = sizeData.mutableBytes;
    bool alikeTimes = true, alikeSizes = true;
    int64_t at = g->decodeTime;
    for (size_t i = 0; i < n; i++) {
        timing[i] = (CMSampleTimingInfo){CMTimeMake(s[i].duration, (int32_t)t->timescale), movie_time(m, t, at + s[i].offset), movie_time(m, t, at)};
        sizes[i] = s[i].size;
        at += s[i].duration;
        alikeTimes &= s[i].duration == s[0].duration && s[i].offset == s[0].offset;
        alikeSizes &= s[i].size == s[0].size;
    }
    CMBlockBufferRef block = NULL;
    CMSampleBufferRef out = NULL;
    if (CMBlockBufferCreateWithMemoryBlock(NULL, NULL, length, NULL, NULL, 0, length, kCMBlockBufferAssureMemoryNowFlag, &block) != noErr)
        return NULL;
    if (length)
        CMBlockBufferReplaceDataBytes(bytes, block, 0, length);
    CMSampleBufferCreateReady(NULL, block, format, (CMItemCount)n, alikeTimes ? 1 : (CMItemCount)n, timing, alikeSizes ? 1 : (CMItemCount)n, sizes, &out);
    CFRelease(block);
    if (!out)
        return NULL;
    if (t->handler == 'soun') {
        FourCharCode codec = CMFormatDescriptionGetMediaSubType(g->format);
        if (codec == kAudioFormatMPEG4AAC || codec == kAudioFormatMPEG4AAC_LD || codec == kAudioFormatMPEG4AAC_ELD || codec == kAudioFormatOpus || codec == kAudioFormatMPEGLayer3) {
            const AudioStreamBasicDescription *fullest = AVFFullestFormat(g->format);
            int refresh = t->rolls ?: fullest && (fullest->mFormatID == kAudioFormatMPEG4AAC_HE || fullest->mFormatID == kAudioFormatMPEG4AAC_HE_V2) ? 3 : 1;
            CMSetAttachment(out, kCMSampleBufferAttachmentKey_GradualDecoderRefresh, (__bridge CFNumberRef)@(refresh), kCMAttachmentMode_ShouldPropagate);
        }
        /* what comes before the start isn't heard */
        CMTime before = CMTimeSubtract(kCMTimeZero, timing[0].presentationTimeStamp);
        if (CMTimeCompare(before, kCMTimeZero) > 0) {
            CMTime lasts = CMSampleBufferGetDuration(out);
            BOOL none = CMTimeCompare(before, lasts) >= 0;
            CFDictionaryRef trim = CMTimeCopyAsDictionary(none ? lasts : before, NULL);
            CMSetAttachment(out, kCMSampleBufferAttachmentKey_TrimDurationAtStart, trim, kCMAttachmentMode_ShouldPropagate);
            CFRelease(trim);
            CMSampleBufferSetOutputPresentationTimeStamp(out, none ? CMTimeAdd(timing[0].presentationTimeStamp, lasts) : CMTimeMake(0, (int32_t)t->timescale));
        }
        return out;
    }
    CFArrayRef each = CMSampleBufferGetSampleAttachmentsArray(out, true);
    for (size_t i = 0; each && i < n; i++) {
        CFMutableDictionaryRef a = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(each, (CFIndex)i);
        uint32_t depends = s[i].flags >> 24 & 3, isDependedOn = s[i].flags >> 22 & 3;
        if (s[i].flags & 0x10000)
            CFDictionarySetValue(a, kCMSampleAttachmentKey_NotSync, kCFBooleanTrue);
        CFDictionarySetValue(a, kCMSampleAttachmentKey_EarlierDisplayTimesAllowed, s[i].flags >> 26 & 1 ? kCFBooleanTrue : kCFBooleanFalse);
        if (depends)
            CFDictionarySetValue(a, kCMSampleAttachmentKey_DependsOnOthers, depends == 1 ? kCFBooleanTrue : kCFBooleanFalse);
        if (isDependedOn == 2)
            CFDictionarySetValue(a, kCMSampleAttachmentKey_IsDependedOnByOthers, kCFBooleanFalse);
    }
    return out;
}

/* Hands on what is whole. */
- (void)_finchHandOn
{
    uint64_t end = _from + _bytes.length;
    NSUInteger done = 0;
    for (AVFStreamGroup *g in _waiting) {
        if (g->end > end)
            break;
        done++;
    }
    if (!done)
        return;
    NSArray<AVFStreamGroup *> *whole = [_waiting subarrayWithRange:NSMakeRange(0, done)];
    [_waiting removeObjectsInRange:NSMakeRange(0, done)];
    id<AVStreamDataParserOutputHandling> delegate = _delegate;
    for (AVFStreamGroup *g in whole) {
        CMPersistentTrackID track = (CMPersistentTrackID)g->track->trackID;
        if (![self shouldProvideMediaDataForTrackID:track])
            continue;
        uint8_t *bytes = (uint8_t *)_bytes.mutableBytes + (g->start - _from);
        id format = (__bridge id)g->format;
        if (CMFormatDescriptionGetMediaSubType(g->format) == 'avc3') {
            format = (__bridge_transfer id)copy_with_sets((__bridge CMFormatDescriptionRef)(_inStream[@(track)] ?: format), g, bytes);
            if (!_inStream)
                _inStream = [NSMutableDictionary dictionary];
            _inStream[@(track)] = format;
        }
        CMSampleBufferRef sample = copy_samples(_movie, g, (__bridge CMFormatDescriptionRef)format, bytes);
        if (!sample)
            continue;
        if ([delegate respondsToSelector:@selector(streamDataParser:didProvideMediaData:forTrackID:mediaType:flags:)])
            [delegate streamDataParser:self didProvideMediaData:sample forTrackID:track mediaType:g->type flags:0];
        CFRelease(sample);
    }
}
@end
