/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * AVMutableMovie and AVMutableMovieTrack: movies that are edited, over an AVFMovie of their own.
 * A track's edits say what of its media plays when; inserting always adds samples to the media,
 * by reference (where they are, in the file they are in) or copied to the track's or the movie's
 * storage. AVFMovieHeader.m writes the result, and the media data.
 *
 * What macOS does is in avmutable-movie-test. One thing of its is not done here: what is inserted
 * in a track that has no time scale or is in an alternate group goes there into a track that isn't
 * shown until the movie is written; here it goes into the track.
 */
#import "AVFMovieInternal.h"
#import "AVFTimeline.h"
#import <AudioToolbox/AudioToolbox.h>

@interface AVAssetTrackSegment (AVMutableMovieFinch)
- (instancetype)initWithFinchMapping:(CMTimeMapping)mapping empty:(BOOL)empty;
@end

@interface AVMutableMovie (Finch)
- (void)_finchEdited; /* the durations follow the edits */
- (BOOL)_finchInsert:(NSArray *)plans at:(CMTime)start copy:(BOOL)copy error:(NSError **)error;
@end

@interface AVMutableMovieTrack (Finch)
- (void)_finchTakeSettings:(AVAssetTrack *)track;
- (void)_finchPad:(int64_t)from length:(int64_t)length;
@end

#pragma mark - Edits

static int64_t
rescaled(int64_t v, int64_t to, int64_t from)
{
    if (to == from || !from)
        return v;
    __int128 n = (__int128)v * to;
    return (int64_t)((n + (n < 0 ? -from / 2 : from / 2)) / from);
}

static int64_t
in_scale(CMTime t, uint32_t scale)
{
    return CMTimeConvertScale(t, (int32_t)scale, kCMTimeRoundingMethod_RoundHalfAwayFromZero).value;
}

static int64_t
edits_end(const AVFTrack *t)
{
    int64_t end = 0;
    for (size_t i = 0; i < t->editCount; i++)
        end += t->edits[i].duration;
    return end;
}

static void
put_edits(AVFTrack *t, size_t at, const AVFEdit *edits, size_t count)
{
    AVFEdit *all = malloc((t->editCount + count + 1) * sizeof *all);
    memcpy(all, t->edits, at * sizeof *all);
    memcpy(all + at, edits, count * sizeof *all);
    memcpy(all + at + count, t->edits + at, (t->editCount - at) * sizeof *all);
    free(t->edits);
    t->edits = all;
    t->editCount += count;
}

static void
drop_edits(AVFTrack *t, size_t from, size_t to)
{
    memmove(t->edits + from, t->edits + to, (t->editCount - to) * sizeof *t->edits);
    t->editCount -= to - from;
}

/* The index of the edit that starts at a time, one being cut in two for it. */
static size_t
cut_edits(AVFTrack *t, uint32_t movieScale, int64_t time)
{
    int64_t at = 0;
    for (size_t i = 0; i < t->editCount; at += t->edits[i++].duration) {
        if (time <= at)
            return i;
        int64_t into = time - at;
        if (into >= t->edits[i].duration)
            continue;
        AVFEdit rest = t->edits[i];
        rest.duration -= into;
        if (rest.mediaTime >= 0)
            rest.mediaTime += llround((double)into * rest.rate * t->timescale / movieScale);
        t->edits[i].duration = into;
        put_edits(t, i + 1, &rest, 1);
        return i + 1;
    }
    return t->editCount;
}

/* An edit that goes on where the one before it stops joins it. */
static void
join_edits(AVFTrack *t, uint32_t movieScale, size_t at)
{
    if (!at || at >= t->editCount)
        return;
    AVFEdit *a = &t->edits[at - 1], *b = &t->edits[at];
    if ((a->mediaTime < 0) != (b->mediaTime < 0) || a->rate != b->rate)
        return;
    if (a->mediaTime >= 0 && b->mediaTime != a->mediaTime + llround((double)a->duration * a->rate * t->timescale / movieScale))
        return;
    a->duration += b->duration;
    drop_edits(t, at, at + 1);
}

/* Edits put in at a time, after nothing if the track isn't that long. */
static void
insert_edits(AVFTrack *t, uint32_t movieScale, int64_t time, const AVFEdit *edits, size_t count)
{
    int64_t end = edits_end(t);
    if (time > end) {
        AVFEdit nothing = {time - end, -1, 0};
        put_edits(t, t->editCount, &nothing, 1);
    }
    size_t at = cut_edits(t, movieScale, time);
    put_edits(t, at, edits, count);
    join_edits(t, movieScale, at + count);
    join_edits(t, movieScale, at);
}

/* A range in the movie's scale, within a track; NO if none of it is. */
static BOOL
range_within(const AVFTrack *t, uint32_t scale, CMTimeRange range, int64_t *from, int64_t *to)
{
    if (!CMTIMERANGE_IS_VALID(range) || !CMTIME_IS_NUMERIC(range.start))
        return NO;
    int64_t end = edits_end(t);
    CMTime stop = CMTimeRangeGetEnd(range);
    *from = MAX(0, in_scale(range.start, scale));
    *to = CMTIME_IS_NUMERIC(stop) ? MIN(end, in_scale(stop, scale)) : end;
    return *to > *from;
}

static BOOL
remove_range(AVFTrack *t, uint32_t scale, CMTimeRange range)
{
    int64_t from, to;
    if (!range_within(t, scale, range, &from, &to))
        return NO;
    size_t first = cut_edits(t, scale, from);
    drop_edits(t, first, cut_edits(t, scale, to));
    return YES;
}

static BOOL
insert_empty(AVFTrack *t, uint32_t scale, CMTimeRange range)
{
    if (!CMTIMERANGE_IS_VALID(range) || !CMTIME_IS_NUMERIC(range.start) || !CMTIME_IS_NUMERIC(range.duration))
        return NO;
    int64_t at = MAX(0, in_scale(range.start, scale));
    AVFEdit nothing = {in_scale(range.duration, scale), -1, 1};
    if (nothing.duration <= 0 || at >= edits_end(t))
        return NO;
    put_edits(t, cut_edits(t, scale, at), &nothing, 1);
    return YES;
}

static BOOL
scale_range(AVFTrack *t, uint32_t scale, CMTimeRange range, CMTime duration)
{
    int64_t from, to;
    if (!CMTIME_IS_NUMERIC(duration) || !range_within(t, scale, range, &from, &to))
        return NO;
    int64_t now = in_scale(duration, scale), was = in_scale(range.duration, scale);
    if (now <= 0 || was <= 0)
        return NO;
    size_t first = cut_edits(t, scale, from), last = cut_edits(t, scale, to);
    int64_t at = 0;
    for (size_t i = first; i < last; i++) {
        AVFEdit *e = &t->edits[i];
        int64_t start = rescaled(at, now, was), end = rescaled(at + e->duration, now, was);
        at += e->duration;
        if (e->mediaTime >= 0)
            e->rate *= (double)was / now;
        e->duration = end - start;
    }
    for (size_t i = last; i-- > first;)
        if (t->edits[i].duration <= 0)
            drop_edits(t, i, i + 1);
    return YES;
}

static BOOL
some_time(CMTimeRange range)
{
    return CMTIMERANGE_IS_VALID(range) && CMTimeCompare(range.duration, kCMTimeZero) > 0;
}

#pragma mark - Samples

static AVFSample *
room_for_samples(AVFTrack *t, size_t count)
{
    if (t->sampleCount + count > t->sampleRoom) {
        size_t room = MAX(t->sampleCount + count, t->sampleRoom * 2);
        AVFSample *all = malloc(MAX(room, 16) * sizeof *all);
        memcpy(all, t->samples, t->sampleCount * sizeof *all);
        if (t->samples) {
            /* (a reader may still be in the old ones) */
            if (!t->oldSamples)
                t->oldSamples = [NSMutableArray array];
            [t->oldSamples addObject:[NSData dataWithBytesNoCopy:t->samples length:t->sampleCount * sizeof *all freeWhenDone:YES]];
        }
        t->samples = all;
        t->sampleRoom = MAX(room, 16);
    }
    return t->samples + t->sampleCount;
}

/* What the samples of a chunk say of it, from a sample on (and from the start of that one's chunk). */
static void
describe_chunks(AVFTrack *t, size_t from)
{
    AVFSample *s = t->samples;
    while (from && from < t->sampleCount && s[from - 1].chunkIndex == s[from].chunkIndex)
        from--;
    while (from < t->sampleCount) {
        size_t end = from;
        uint64_t length = 0;
        bool uniform = true;
        for (; end < t->sampleCount && s[end].chunkIndex == s[from].chunkIndex; end++) {
            length += s[end].size;
            uniform &= s[end].size == s[from].size;
        }
        for (size_t i = from; i < end; i++) {
            s[i].chunkOffset = s[from].offset;
            s[i].chunkLength = length;
            s[i].chunkSampleIndex = (uint32_t)(i - from);
            s[i].chunkSampleCount = (uint32_t)(end - from);
            s[i].chunkHasUniformSampleSizes = uniform;
        }
        from = end;
    }
}

static uint32_t
description_index(AVFTrack *t, CMFormatDescriptionRef format, id stored)
{
    for (NSUInteger i = 0; i < t->formatDescriptions.count; i++)
        if (CMFormatDescriptionEqual((__bridge CMFormatDescriptionRef)t->formatDescriptions[i], format))
            return (uint32_t)i;
    [t->formatDescriptions addObject:(__bridge id)format];
    [t->storedDescriptions addObject:stored ?: NSNull.null];
    return (uint32_t)t->formatDescriptions.count - 1;
}

/* A file's number in a track; 0 if there are too many. */
static uint16_t
file_index(AVFTrack *t, NSURL *url, NSURL *base)
{
    for (NSUInteger i = 0; i < t->files.count; i++)
        if (AVFSameFile(t->files[i]->url, url))
            return (uint16_t)(i + 1);
    if (t->files.count >= UINT16_MAX)
        return 0;
    AVFMediaFile *f = [AVFMediaFile fileWithURL:url];
    if (base.isFileURL && url.isFileURL) {
        /* (said from the base on, so that the files can move together) */
        NSString *folder = base.URLByStandardizingPath.path, *path = url.URLByStandardizingPath.path;
        if (![folder hasSuffix:@"/"])
            folder = [folder stringByAppendingString:@"/"];
        if ([path hasPrefix:folder])
            f->location = [[path substringFromIndex:folder.length]
                stringByAddingPercentEncodingWithAllowedCharacters:NSCharacterSet.URLPathAllowedCharacterSet];
    }
    [t->files addObject:f];
    return (uint16_t)t->files.count;
}

/* The media's end, with samples added after it. */
static void
added_samples(AVFTrack *t, size_t count)
{
    size_t from = t->sampleCount;
    t->sampleCount += count;
    for (size_t i = from; i < t->sampleCount; i++) {
        t->totalBytes += t->samples[i].size;
        t->mediaDuration += t->samples[i].duration;
        t->hasDependencies |= t->samples[i].dependency != 0;
        if (t->samples[i].file && !AVFSameFile(t->files[t->samples[i].file - 1u]->url, t->url))
            t->selfContained = NO;
    }
    describe_chunks(t, from);
}

/* What is to go into one track: samples of a source, and the edits that play them. */
@interface AVFInsertion : NSObject {
@public
    AVFTrack *target;
    AVMutableMovieTrack *owner;
    NSMutableData *samples, *edits; /* AVFSample, with the offsets and files of the source; AVFEdit */
    NSMutableData *sources;         /* for each sample, which of these it is from */
    NSMutableArray<AVFTrack *> *tracks;
    NSMutableArray<NSData *> *data;
    int64_t duration;               /* of the media, as the edits have it */
}
@end
@implementation AVFInsertion
@end

/* A sample's data must be there even before the first that is seen: the last sync sample. */
static void
samples_of(const AVFTrack *t, int64_t from, int64_t to, size_t *first, size_t *end)
{
    size_t a = SIZE_MAX, b = 0;
    for (size_t i = 0; i < t->sampleCount; i++) {
        int64_t shown = AVFSampleAt(t, i).decodeTime + AVFSampleAt(t, i).compositionOffset;
        if (shown < to && shown + (int64_t)AVFSampleAt(t, i).duration > from) {
            a = MIN(a, i);
            b = i + 1;
        }
    }
    if (a == SIZE_MAX)
        a = b = 0;
    while (a < b && a && !AVFSampleAt(t, a).sync)
        a--;
    const AudioStreamBasicDescription *f = t->handler == 'soun' && a < b && AVFSampleAt(t, a).description < t->formatDescriptions.count ?
        CMAudioFormatDescriptionGetStreamBasicDescription((__bridge CMAudioFormatDescriptionRef)t->formatDescriptions[AVFSampleAt(t, a).description]) : NULL;
    if (a && f && f->mFormatID != kAudioFormatLinearPCM && f->mFramesPerPacket != 1)
        a--; /* (a decoder needs the packet before) */
    *first = a, *end = b;
}

static AVFInsertion *
plan_insertion(AVMutableMovieTrack *owner, uint32_t movieScale, AVAssetTrack *source, CMTimeRange range)
{
    AVFInsertion *p = [AVFInsertion new];
    AVFTrack *t = p->target = [owner _finchTrack];
    p->owner = owner;
    p->samples = [NSMutableData data];
    p->sources = [NSMutableData data];
    p->edits = [NSMutableData data];
    p->tracks = [NSMutableArray array];
    p->data = [NSMutableArray array];
    int64_t at = 0;
    for (AVFSegment *s in AVFSegmentsInRange(AVFSegmentsOfTrack(source), range)) {
        int64_t until = in_scale(CMTimeSubtract(CMTimeRangeGetEnd(s->target), range.start), movieScale);
        if (until <= at)
            continue;
        AVFEdit e = {until - at, -1, 1};
        at = until;
        size_t first = 0, end = 0;
        AVFTrack *from = s->track;
        if (!s->empty && from->timescale) {
            int64_t start = in_scale(s->source.start, from->timescale), stop = in_scale(CMTimeRangeGetEnd(s->source), from->timescale);
            samples_of(from, start, MAX(stop, start + 1), &first, &end);
            if (first < end) {
                if (!t->timescale)
                    t->timescale = from->timescale;
                int64_t base = (int64_t)t->mediaDuration + p->duration, zero = AVFSampleAt(from, first).decodeTime;
                e.mediaTime = MAX(0, base + rescaled(start - zero, t->timescale, from->timescale));
                e.rate = [s speed];
                uint32_t number = (uint32_t)p->tracks.count;
                [p->tracks addObject:from];
                [p->data addObject:s->data ?: NSData.data];
                for (size_t i = first; i < end; i++) {
                    AVFSample x = AVFSampleAt(from, i);
                    int64_t a = rescaled(x.decodeTime - zero, t->timescale, from->timescale);
                    int64_t b = rescaled(x.decodeTime - zero + x.duration, t->timescale, from->timescale);
                    x.decodeTime = base + a;
                    x.duration = (uint32_t)(b - a);
                    x.compositionOffset = (int32_t)rescaled(x.compositionOffset, t->timescale, from->timescale);
                    [p->samples appendBytes:&x length:sizeof x];
                    [p->sources appendBytes:&number length:sizeof number];
                    p->duration += x.duration;
                }
            }
        }
        [p->edits appendBytes:&e length:sizeof e];
    }
    return p;
}

#pragma mark - AVMutableMovie

static FourCharCode
handler_of(AVMediaType type)
{
    const char *c = type.length == 4 ? type.UTF8String : NULL;
    return c && strlen(c) == 4 ? (FourCharCode)(uint8_t)c[0] << 24 | (FourCharCode)(uint8_t)c[1] << 16 | (FourCharCode)(uint8_t)c[2] << 8 | (uint8_t)c[3] : 0;
}

static AVFTrack *
new_track(void)
{
    AVFTrack *t = [AVFTrack new];
    t->flags = 1;
    t->matrix = CGAffineTransformIdentity;
    t->language = @"und";
    t->formatDescriptions = [NSMutableArray array];
    t->storedDescriptions = [NSMutableArray array];
    t->files = [NSMutableArray array];
    t->userData = [NSMutableArray array];
    t->metadata = [NSMutableArray array];
    t->trackAssociationTypes = [NSMutableArray array];
    t->trackReferences = [NSMutableDictionary dictionary];
    t->selfContained = YES;
    return t;
}

AVFMovie *
AVFCopyMovie(AVFMovie *m, BOOL metadata)
{
    AVFMovie *c = [AVFMovie new];
    c->data = m->data;
    c->majorBrand = m->majorBrand;
    c->quickTime = m->quickTime;
    c->nextTrackID = m->nextTrackID;
    c->timescale = m->timescale;
    c->duration = m->duration;
    c->grown = m->grown, c->durationHint = m->durationHint;
    c->takesFragments = m->takesFragments, c->fragments = m->fragments;
    c->creationTime = m->creationTime;
    c->rate = m->rate;
    c->volume = m->volume;
    c->matrix = m->matrix;
    c->tracks = [NSMutableArray array];
    c->userData = metadata ? [m->userData mutableCopy] : [NSMutableArray array];
    c->metadata = metadata ? [m->metadata mutableCopy] : [NSMutableArray array];
    for (AVFTrack *t in m->tracks) {
        AVFTrack *n = new_track();
        n->trackID = t->trackID;
        n->handler = t->handler;
        n->flags = t->flags;
        n->timescale = t->timescale;
        n->mediaDuration = t->mediaDuration;
        n->duration = t->duration;
        n->grown = t->grown, n->grownMedia = t->grownMedia;
        n->layer = t->layer, n->alternateGroup = t->alternateGroup;
        n->volume = t->volume;
        n->matrix = t->matrix;
        n->dimensions = t->dimensions;
        n->language = t->language, n->extendedLanguage = t->extendedLanguage;
        [n->formatDescriptions addObjectsFromArray:t->formatDescriptions];
        [n->storedDescriptions addObjectsFromArray:t->storedDescriptions];
        n->mediaHeader = t->mediaHeader;
        n->url = t->url;
        [n->files addObjectsFromArray:t->files];
        n->cleanAperture = t->cleanAperture, n->productionAperture = t->productionAperture, n->encodedPixels = t->encodedPixels;
        memcpy(room_for_samples(n, t->sampleCount), t->samples, t->sampleCount * sizeof *t->samples);
        n->sampleCount = t->sampleCount;
        n->totalBytes = t->totalBytes;
        n->hasDependencies = t->hasDependencies;
        put_edits(n, 0, t->edits, t->editCount);
        [n->userData addObjectsFromArray:t->userData];
        [n->metadata addObjectsFromArray:t->metadata];
        [n->trackAssociationTypes addObjectsFromArray:t->trackAssociationTypes];
        [n->trackReferences addEntriesFromDictionary:t->trackReferences];
        n->selfContained = t->selfContained;
        [c->tracks addObject:n];
    }
    return c;
}

static NSArray<AVMetadataFormat> *
formats_of(NSArray<AVMetadataItem *> *items)
{
    NSMutableArray *formats = [NSMutableArray array];
    for (AVMetadataItem *item in items) {
        NSString *format = [item.keySpace isEqualToString:AVMetadataKeySpaceQuickTimeUserData] ? AVMetadataFormatQuickTimeUserData
            : [item.keySpace isEqualToString:AVMetadataKeySpaceQuickTimeMetadata] ? AVMetadataFormatQuickTimeMetadata
            : [item.keySpace isEqualToString:AVMetadataKeySpaceiTunes] ? AVMetadataFormatiTunesMetadata : nil;
        if (format && ![formats containsObject:format])
            [formats addObject:format];
    }
    return formats;
}

/* Metadata is given with values that don't change; what is said in user data comes first. */
static NSArray<AVMetadataItem *> *
kept_metadata(NSArray<AVMetadataItem *> *items)
{
    NSMutableArray *user = [NSMutableArray array], *others = [NSMutableArray array];
    for (AVMetadataItem *item in items)
        [[item.keySpace isEqualToString:AVMetadataKeySpaceQuickTimeUserData] ? user : others addObject:[item copy]];
    [user addObjectsFromArray:others];
    return user;
}

/* Whether a track could take another's media without anything that is shown of either changing. */
static BOOL
settings_agree(const AVFTrack *t, const AVFTrack *source, AVAssetTrack *track)
{
    NSString *language = track.languageCode ?: @"und", *tag = track.extendedLanguageTag;
    return t->handler == handler_of(track.mediaType) && (!t->timescale || (CMTimeScale)t->timescale == track.naturalTimeScale) &&
        (t->flags & 1) == (track.enabled ? 1u : 0u) && t->alternateGroup == (source ? source->alternateGroup : 0) &&
        CGAffineTransformEqualToTransform(t->matrix, track.preferredTransform) && [t->language ?: @"und" isEqualToString:language] &&
        (t->extendedLanguage == tag || [t->extendedLanguage isEqualToString:tag]) &&
        (t->handler != 'soun' || t->volume == track.preferredVolume);
}

static AVFTrack *
stored_track(AVAssetTrack *track)
{
    return [track isKindOfClass:AVCompositionTrack.class] ? nil : [track _finchTrack];
}

@implementation AVMutableMovie {
    NSArray<AVMetadataItem *> *_metadata;
    AVMediaDataStorage *_storage;
    CMTime _interleaving;
    BOOL _modified;
}
@dynamic tracks;

+ (Class)_finchTrackClass { return AVMutableMovieTrack.class; }

+ (instancetype)movieWithURL:(NSURL *)URL options:(NSDictionary<NSString *, id> *)options error:(NSError **)outError
{
    return [[self alloc] initWithURL:URL options:options error:outError];
}
+ (instancetype)movieWithData:(NSData *)data options:(NSDictionary<NSString *, id> *)options error:(NSError **)outError
{
    return [[self alloc] initWithData:data options:options error:outError];
}
+ (instancetype)movieWithSettingsFromMovie:(AVMovie *)movie options:(NSDictionary<NSString *, id> *)options error:(NSError **)outError
{
    return [[self alloc] initWithSettingsFromMovie:movie options:options error:outError];
}

- (instancetype)_finchReady:(NSError *)failure error:(NSError **)outError
{
    if (failure || ![self _finchMovie]) {
        if (outError)
            *outError = failure ?: AVFError(AVErrorUnknown, nil);
        return nil;
    }
    return self;
}

- (instancetype)initWithURL:(NSURL *)URL options:(NSDictionary<NSString *, id> *)options error:(NSError **)outError
{
    if (!(self = [super initWithURL:URL options:options])) {
        if (outError)
            *outError = AVFError(AVErrorUnknown, nil);
        return nil;
    }
    NSError *e = [self _finchError];
    return [self _finchReady:e.code == AVErrorUnknown || !e ? e : AVFError(AVErrorInvalidSourceMedia, e.userInfo[NSUnderlyingErrorKey]) error:outError];
}

- (instancetype)initWithData:(NSData *)data options:(NSDictionary<NSString *, id> *)options error:(NSError **)outError
{
    if (!(self = [super initWithData:data options:options])) {
        if (outError)
            *outError = AVFError(AVErrorUnknown, nil);
        return nil;
    }
    NSError *e = [self _finchError];
    return [self _finchReady:e ? AVFError(AVErrorInvalidSourceMedia, e.userInfo[NSUnderlyingErrorKey]) : nil error:outError];
}

#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wobjc-designated-initializers" /* (AVMovie's is initWithFinchMovie:) */
- (instancetype)initWithSettingsFromMovie:(AVMovie *)movie options:(NSDictionary<NSString *, id> *)options error:(NSError **)outError
{
    AVFMovie *m = [AVFMovie new];
    m->quickTime = YES;
    m->timescale = 600;
    m->nextTrackID = 1;
    m->rate = 1, m->volume = 1;
    m->matrix = CGAffineTransformIdentity;
    m->tracks = [NSMutableArray array];
    m->userData = [NSMutableArray array];
    m->metadata = [NSMutableArray array];
    AVFMovie *like = [movie _finchMovie];
    if (like) {
        if (like->timescale)
            m->timescale = like->timescale;
        m->rate = like->rate, m->volume = like->volume;
        m->matrix = like->matrix;
    }
    if ((self = [self initWithFinchMovie:m URL:nil data:nil]) && movie) {
        _metadata = kept_metadata(movie.metadata);
        _modified = YES;
    }
    return self;
}
#pragma clang diagnostic pop

- (instancetype)initWithURL:(NSURL *)URL options:(NSDictionary<NSString *, id> *)options { return [self initWithURL:URL options:options error:NULL]; }
- (instancetype)initWithData:(NSData *)data options:(NSDictionary<NSString *, id> *)options { return [self initWithData:data options:options error:NULL]; }

- (void)_finchTakeMovie:(AVFMovie *)movie
{
    _interleaving = CMTimeMake(5, 10);
    if (!movie->timescale)
        movie->timescale = 600;
    for (AVFTrack *t in movie->tracks) {
        movie->nextTrackID = MAX(movie->nextTrackID, t->trackID + 1);
        if (!t->editCount && t->sampleCount) {
            AVFEdit all = {(int64_t)t->duration, 0, 1};
            put_edits(t, 0, &all, 1);
        }
    }
    [super _finchTakeMovie:movie];
}

- (id)copyWithZone:(NSZone *)zone
{
    AVMovie *copy = [[AVMovie allocWithZone:zone] initWithFinchMovie:AVFCopyMovie([self _finchMovie], YES) URL:self.URL data:self.data];
    return copy;
}

- (void)_finchEdited
{
    AVFMovie *m = [self _finchMovie];
    m->duration = 0;
    m->grown = kCMTimeInvalid;
    for (AVFTrack *t in m->tracks) {
        t->grown = t->grownMedia = kCMTimeInvalid;
        t->duration = (uint64_t)edits_end(t);
        m->duration = MAX(m->duration, t->duration);
    }
}

#pragma mark Settings

- (float)preferredRate { return [super preferredRate]; }
- (void)setPreferredRate:(float)rate { [self _finchMovie]->rate = rate, _modified = YES; }
- (float)preferredVolume { return [super preferredVolume]; }
- (void)setPreferredVolume:(float)volume { [self _finchMovie]->volume = volume, _modified = YES; }
- (CGAffineTransform)preferredTransform { return [super preferredTransform]; }
- (void)setPreferredTransform:(CGAffineTransform)transform { [self _finchMovie]->matrix = transform, _modified = YES; }
- (CMTimeScale)timescale { return (CMTimeScale)[self _finchMovie]->timescale; }
- (void)setTimescale:(CMTimeScale)timescale
{
    AVFMovie *m = [self _finchMovie];
    if (timescale <= 0 || (uint32_t)timescale == m->timescale)
        return;
    for (AVFTrack *t in m->tracks)
        if (t->editCount) /* (what plays has its times) */
            return;
    m->timescale = (uint32_t)timescale;
    _modified = YES;
}
- (BOOL)isModified { return _modified; }
- (void)setModified:(BOOL)modified { _modified = modified; }
- (AVMediaDataStorage *)defaultMediaDataStorage { return _storage; }
- (void)setDefaultMediaDataStorage:(AVMediaDataStorage *)storage { _storage = storage; }
- (CMTime)interleavingPeriod { return _interleaving; }
- (void)setInterleavingPeriod:(CMTime)period { _interleaving = period; }

- (NSArray<AVMetadataItem *> *)metadata { return _metadata ?: [super metadata]; }
- (void)setMetadata:(NSArray<AVMetadataItem *> *)metadata { _metadata = kept_metadata(metadata), _modified = YES; }
- (NSArray<AVMetadataFormat> *)availableMetadataFormats { return formats_of(self.metadata); }

#pragma mark Tracks

- (AVMutableMovieTrack *)trackWithTrackID:(CMPersistentTrackID)trackID { return (AVMutableMovieTrack *)[super trackWithTrackID:trackID]; }
- (NSArray<AVMutableMovieTrack *> *)tracksWithMediaType:(AVMediaType)mediaType { return (NSArray *)[super tracksWithMediaType:mediaType]; }
- (NSArray<AVMutableMovieTrack *> *)tracksWithMediaCharacteristic:(AVMediaCharacteristic)c { return (NSArray *)[super tracksWithMediaCharacteristic:c]; }

- (AVMutableMovieTrack *)mutableTrackCompatibleWithTrack:(AVAssetTrack *)track
{
    AVFTrack *source = stored_track(track);
    for (AVMutableMovieTrack *mine in [self _finchTracks]) {
        AVFTrack *t = [mine _finchTrack];
        if (!settings_agree(t, source, track))
            continue;
        /* one that has media only takes more of its own file */
        if (!t->sampleCount || (t->selfContained && source && source->selfContained && AVFSameFile(t->url, source->url)))
            return mine;
    }
    return nil;
}

- (AVMutableMovieTrack *)addMutableTrackWithMediaType:(AVMediaType)mediaType copySettingsFromTrack:(AVAssetTrack *)track options:(NSDictionary<NSString *, id> *)options
{
    FourCharCode handler = handler_of(mediaType);
    if (!handler)
        [NSException raise:NSInvalidArgumentException format:@"*** -[%@ %@] %@ isn't a media type", self.class, NSStringFromSelector(_cmd), mediaType];
    if (track && ![track.mediaType isEqualToString:mediaType])
        [NSException raise:NSInvalidArgumentException format:@"*** -[%@ %@] settings of a track of type %@ don't suit one of type %@", self.class,
                                                             NSStringFromSelector(_cmd), track.mediaType, mediaType];
    AVFMovie *m = [self _finchMovie];
    AVFTrack *t = new_track();
    t->trackID = m->nextTrackID++;
    t->handler = handler;
    t->volume = handler == 'soun' ? 1 : 0;
    AVMutableMovieTrack *mine = [[AVMutableMovieTrack alloc] initWithFinchTrack:t movie:m asset:self];
    if (track)
        [mine _finchTakeSettings:track];
    [m->tracks addObject:t];
    [[self _finchTracks] addObject:mine];
    _modified = YES;
    return mine;
}

- (NSArray<AVMutableMovieTrack *> *)addMutableTracksCopyingSettingsFromTracks:(NSArray<AVAssetTrack *> *)existingTracks options:(NSDictionary<NSString *, id> *)options
{
    NSMutableArray *added = [NSMutableArray array];
    for (AVAssetTrack *track in existingTracks)
        [added addObject:[self addMutableTrackWithMediaType:track.mediaType copySettingsFromTrack:track options:options]];
    /* what is associated among them stays so */
    [existingTracks enumerateObjectsUsingBlock:^(AVAssetTrack *track, NSUInteger i, BOOL *stop) {
        for (AVTrackAssociationType type in track.availableTrackAssociationTypes)
            for (AVAssetTrack *other in [track associatedTracksOfType:type]) {
                NSUInteger j = [existingTracks indexOfObjectIdenticalTo:other];
                if (j != NSNotFound)
                    [added[i] addTrackAssociationToTrack:added[j] type:type];
            }
    }];
    return added;
}

- (void)removeTrack:(AVMovieTrack *)track
{
    NSUInteger i = [[self _finchTracks] indexOfObjectIdenticalTo:track];
    if (i == NSNotFound)
        return;
    _modified = YES;
    [[self _finchTracks] removeObjectAtIndex:i];
    [[self _finchMovie]->tracks removeObjectIdenticalTo:[track _finchTrack]];
    for (AVMutableMovieTrack *other in [self _finchTracks])
        for (AVTrackAssociationType type in other.availableTrackAssociationTypes)
            [other removeTrackAssociationToTrack:track type:type];
    [self _finchEdited];
}

#pragma mark Editing

- (void)insertEmptyTimeRange:(CMTimeRange)timeRange
{
    AVFMovie *m = [self _finchMovie];
    for (AVFTrack *t in m->tracks)
        insert_empty(t, m->timescale, timeRange);
    [self _finchEdited];
    _modified |= some_time(timeRange);
}

- (void)removeTimeRange:(CMTimeRange)timeRange
{
    AVFMovie *m = [self _finchMovie];
    for (AVFTrack *t in m->tracks)
        remove_range(t, m->timescale, timeRange);
    [self _finchEdited];
    _modified |= some_time(timeRange);
}

- (void)scaleTimeRange:(CMTimeRange)timeRange toDuration:(CMTime)duration
{
    AVFMovie *m = [self _finchMovie];
    for (AVFTrack *t in m->tracks)
        scale_range(t, m->timescale, timeRange, duration);
    [self _finchEdited];
    _modified |= some_time(timeRange) && some_time(CMTimeRangeMake(kCMTimeZero, duration));
}

- (BOOL)insertTimeRange:(CMTimeRange)timeRange ofAsset:(AVAsset *)asset atTime:(CMTime)startTime copySampleData:(BOOL)copySampleData error:(NSError **)outError
{
    AVFMovie *m = [self _finchMovie];
    CMTimeRange range = CMTimeRangeGetIntersection(timeRange, CMTimeRangeMake(kCMTimeZero, asset.duration));
    if (!asset || !CMTIMERANGE_IS_VALID(timeRange)) {
        if (outError)
            *outError = AVFError(AVErrorInvalidSourceMedia, nil);
        return NO;
    }
    if (CMTIMERANGE_IS_EMPTY(range) || !CMTIMERANGE_IS_VALID(range)) { /* (nothing of it is no failure) */
        _modified |= some_time(timeRange);
        return YES;
    }
    if (!CMTIME_IS_NUMERIC(startTime))
        startTime = self.duration;
    /* each of its tracks goes into one that is like it, or a new one */
    NSMutableArray *free = [[self _finchTracks] mutableCopy], *plans = [NSMutableArray array], *made = [NSMutableArray array];
    for (AVAssetTrack *track in asset.tracks) {
        AVMutableMovieTrack *mine = nil;
        AVFTrack *source = stored_track(track);
        for (AVMutableMovieTrack *each in free)
            if (settings_agree([each _finchTrack], source, track)) {
                mine = each;
                break;
            }
        if (mine) {
            [free removeObjectIdenticalTo:mine];
        } else {
            mine = [self addMutableTrackWithMediaType:track.mediaType copySettingsFromTrack:track options:nil];
            [made addObject:mine];
        }
        [plans addObject:plan_insertion(mine, m->timescale, track, range)];
    }
    if (![self _finchInsert:plans at:startTime copy:copySampleData error:outError]) {
        for (AVMutableMovieTrack *track in made)
            [self removeTrack:track];
        return NO;
    }
    /* the tracks that got less or nothing keep up with the others */
    int64_t at = in_scale(startTime, m->timescale), length = in_scale(range.duration, m->timescale);
    for (AVMutableMovieTrack *track in free)
        [track _finchPad:at length:length];
    for (AVFInsertion *p in plans) {
        int64_t got = 0;
        const AVFEdit *e = p->edits.bytes;
        for (size_t i = 0; i < p->edits.length / sizeof *e; i++)
            got += e[i].duration;
        [p->owner _finchPad:at + got length:length - got];
    }
    [self _finchEdited];
    _modified = YES;
    return YES;
}

/* Puts samples and edits into tracks. Nothing changes if it fails, but for the end of the storage. */
- (BOOL)_finchInsert:(NSArray<AVFInsertion *> *)plans at:(CMTime)start copy:(BOOL)copy error:(NSError **)outError
{
    AVFMovie *m = [self _finchMovie];
    NSError *error = nil;
    NSMutableDictionary<NSString *, AVFMediaWriter *> *writers = [NSMutableDictionary dictionary];
    for (AVFInsertion *p in plans) {
        const AVFSample *s = p->samples.bytes;
        const uint32_t *from = p->sources.bytes;
        size_t count = p->samples.length / sizeof *s;
        /* where they are now */
        for (size_t i = 0; i < count && !error; i++) {
            AVFTrack *source = p->tracks[from[i]];
            if (copy) {
                if (!AVFDataOfSample(source, &s[i], s[i].size, p->data[from[i]]))
                    error = AVFError(AVErrorInvalidSourceMedia, nil);
            } else if (!(s[i].file ? s[i].file <= source->files.count && source->files[s[i].file - 1u]->url
                                   : source->url || p->data[from[i]] == m->data)) {
                error = AVFError(AVErrorOperationNotSupportedForAsset, nil); /* it isn't in a file */
            }
        }
        if (copy && count && !error) {
            NSURL *url = (p->owner.mediaDataStorage ?: _storage).URL;
            NSString *path = url.path;
            if (!path)
                error = AVFError(AVErrorUnknown, nil);
            else if (!writers[path])
                writers[path] = [AVFMediaWriter writerForURL:url make:YES error:&error];
        }
    }
    /* copied: each track's chunks take turns, by the interleaving period */
    if (copy && !error) {
        size_t n = plans.count;
        size_t *next = calloc(n + 1, sizeof *next);
        uint32_t *chunk = calloc(n + 1, sizeof *chunk);
        double period = CMTIME_IS_NUMERIC(_interleaving) && CMTimeGetSeconds(_interleaving) > 0 ? CMTimeGetSeconds(_interleaving) : 0.5;
        for (BOOL more = YES; more && !error;) {
            more = NO;
            for (size_t k = 0; k < n && !error; k++) {
                AVFInsertion *p = plans[k];
                AVFSample *s = p->samples.mutableBytes;
                const uint32_t *from = p->sources.bytes;
                size_t count = p->samples.length / sizeof *s;
                if (next[k] >= count)
                    continue;
                AVMutableMovieTrack *owner = p->owner;
                double longest = n > 1 ? period : INFINITY;
                CMTime most = owner.preferredMediaChunkDuration;
                if (CMTIME_IS_NUMERIC(most) && CMTimeGetSeconds(most) > 0)
                    longest = MIN(longest, CMTimeGetSeconds(most));
                uint64_t largest = owner.preferredMediaChunkSize > 0 ? (uint64_t)owner.preferredMediaChunkSize : UINT64_MAX;
                AVFMediaWriter *w = writers[(owner.mediaDataStorage ?: _storage).URL.path];
                BOOL ok = [w align:owner.preferredMediaChunkAlignment];
                NSMutableData *bytes = [NSMutableData data];
                size_t first = next[k], i = first;
                int64_t ticks = 0;
                for (; i < count; i++) {
                    if (i > first && ((double)ticks / p->target->timescale >= longest - 1e-9 || bytes.length + s[i].size > largest))
                        break;
                    NSData *file = AVFDataOfSample(p->tracks[from[i]], &s[i], s[i].size, p->data[from[i]]);
                    [bytes appendBytes:(const uint8_t *)file.bytes + s[i].offset length:s[i].size];
                    ticks += s[i].duration;
                }
                uint64_t offset = 0;
                ok = ok && [w write:bytes.bytes length:bytes.length offset:&offset];
                if (!ok)
                    error = AVFError(errno == ENOSPC ? AVErrorDiskFull : AVErrorUnknown, [NSError errorWithDomain:NSPOSIXErrorDomain code:errno userInfo:nil]);
                for (size_t j = first; j < i; j++) {
                    s[j].offset = offset;
                    s[j].chunkIndex = chunk[k];
                    offset += s[j].size;
                }
                chunk[k]++;
                next[k] = i;
                more = YES;
            }
        }
        free(next), free(chunk);
        for (NSString *path in writers) {
            NSError *e = nil;
            if (![writers[path] finish:&e] && !error)
                error = e;
        }
    }
    if (error) {
        if (outError)
            *outError = error;
        return NO;
    }

    for (AVFInsertion *p in plans) {
        AVFTrack *t = p->target;
        const AVFSample *s = p->samples.bytes;
        const uint32_t *from = p->sources.bytes;
        size_t count = p->samples.length / sizeof *s;
        BOOL first = !t->sampleCount;
        AVFSample *to = room_for_samples(t, count);
        uint32_t chunk = t->sampleCount ? t->samples[t->sampleCount - 1].chunkIndex : (uint32_t)-1;
        uint32_t lastSource = UINT32_MAX, lastDescription = UINT32_MAX, description = 0, lastFile = UINT32_MAX;
        uint16_t file = 0;
        for (size_t i = 0; i < count; i++) {
            AVFTrack *source = p->tracks[from[i]];
            BOOL fresh = from[i] != lastSource;
            if (fresh || s[i].description != lastDescription) {
                id stored = s[i].description < source->storedDescriptions.count ? source->storedDescriptions[s[i].description] : nil;
                if (s[i].description < source->formatDescriptions.count)
                    description = description_index(t, (__bridge CMFormatDescriptionRef)source->formatDescriptions[s[i].description],
                                                    t->handler == 'vide' || t->handler == 'soun' ? nil : stored);
                if (!t->mediaHeader)
                    t->mediaHeader = source->mediaHeader;
                lastDescription = s[i].description;
            }
            if (fresh || s[i].file != lastFile) {
                lastFile = s[i].file;
                if (copy)
                    file = file_index(t, (p->owner.mediaDataStorage ?: _storage).URL, nil);
                else if (s[i].file)
                    file = file_index(t, source->files[s[i].file - 1u]->url, p->owner.sampleReferenceBaseURL);
                else
                    file = m->data && p->data[from[i]] == m->data ? 0 : file_index(t, source->url, p->owner.sampleReferenceBaseURL);
            }
            to[i] = s[i];
            to[i].file = file;
            to[i].description = description;
            if (!i || fresh || s[i].chunkIndex != s[i - 1].chunkIndex)
                chunk++;
            to[i].chunkIndex = chunk;
            lastSource = from[i];
        }
        added_samples(t, count);
        if (first && count && CGSizeEqualToSize(t->dimensions, CGSizeZero)) {
            AVFTrack *source = p->tracks[0];
            t->dimensions = source->dimensions;
            if (CGSizeEqualToSize(t->cleanAperture, CGSizeZero))
                t->cleanAperture = source->cleanAperture;
            if (CGSizeEqualToSize(t->productionAperture, CGSizeZero))
                t->productionAperture = source->productionAperture;
            if (CGSizeEqualToSize(t->encodedPixels, CGSizeZero))
                t->encodedPixels = source->encodedPixels;
        }
        size_t editCount = p->edits.length / sizeof(AVFEdit);
        if (editCount)
            insert_edits(t, m->timescale, CMTIME_IS_NUMERIC(start) ? MAX(0, in_scale(start, m->timescale)) : edits_end(t), p->edits.bytes, editCount);
    }
    return YES;
}

@end

#pragma mark - AVMutableMovieTrack

@implementation AVMutableMovieTrack {
    AVMediaDataStorage *_storage;
    NSURL *_base;
    NSArray<AVMetadataItem *> *_metadata;
    NSInteger _chunkSize, _chunkAlignment;
    CMTime _chunkDuration;
    BOOL _modified;
}

- (instancetype)initWithFinchTrack:(AVFTrack *)track movie:(AVFMovie *)movie asset:(AVAsset *)asset
{
    if ((self = [super initWithFinchTrack:track movie:movie asset:asset])) {
        _chunkSize = 1 << 20;
        _chunkDuration = CMTimeMake(1, 1);
    }
    return self;
}

- (void)_finchTakeSettings:(AVAssetTrack *)track
{
    AVFTrack *t = [self _finchTrack], *source = stored_track(track);
    t->timescale = (uint32_t)MAX(0, track.naturalTimeScale);
    t->flags = track.enabled ? 1 : 0;
    t->language = track.languageCode ?: @"und";
    t->extendedLanguage = track.extendedLanguageTag;
    t->volume = track.preferredVolume;
    t->matrix = track.preferredTransform;
    if (source) {
        t->layer = source->layer;
        t->alternateGroup = source->alternateGroup;
        t->mediaHeader = source->mediaHeader;
    }
    if (track.metadata.count)
        _metadata = kept_metadata(track.metadata);
}

- (AVMutableMovie *)_finchOwner { return (AVMutableMovie *)self.asset; }
- (uint32_t)_finchScale { return [self _finchTrackMovie]->timescale; }

- (void)_finchPad:(int64_t)from length:(int64_t)length
{
    AVFTrack *t = [self _finchTrack];
    if (length > 0 && from < edits_end(t)) {
        AVFEdit nothing = {length, -1, 1};
        put_edits(t, cut_edits(t, [self _finchScale], from), &nothing, 1);
    }
}

#pragma mark Settings

- (AVMediaDataStorage *)mediaDataStorage { return _storage; }
- (void)setMediaDataStorage:(AVMediaDataStorage *)storage { _storage = storage; }
- (NSURL *)sampleReferenceBaseURL { return _base; }
- (void)setSampleReferenceBaseURL:(NSURL *)url { _base = [url copy]; }
- (BOOL)isModified { return _modified; }
- (void)setModified:(BOOL)modified { _modified = modified; }
- (BOOL)hasProtectedContent { return NO; }
- (BOOL)isEnabled { return [super isEnabled]; }
- (void)setEnabled:(BOOL)enabled
{
    AVFTrack *t = [self _finchTrack];
    t->flags = (t->flags & ~1u) | (enabled ? 1 : 0);
    _modified = YES;
}
- (NSInteger)alternateGroupID { return [super alternateGroupID]; }
- (void)setAlternateGroupID:(NSInteger)group { [self _finchTrack]->alternateGroup = (int16_t)group, _modified = YES; }
- (CMTimeScale)timescale { return (CMTimeScale)[self _finchTrack]->timescale; }
- (void)setTimescale:(CMTimeScale)timescale
{
    AVFTrack *t = [self _finchTrack];
    if (timescale <= 0)
        return;
    if (!t->sampleCount) /* (media that is there has its times) */
        t->timescale = (uint32_t)timescale;
    _modified = YES;
}
- (NSString *)languageCode { return [super languageCode]; }
- (void)setLanguageCode:(NSString *)code { [self _finchTrack]->language = [code copy] ?: @"und", _modified = YES; }
- (NSString *)extendedLanguageTag { return [super extendedLanguageTag]; }
- (void)setExtendedLanguageTag:(NSString *)tag { [self _finchTrack]->extendedLanguage = [tag copy], _modified = YES; }
- (CGSize)naturalSize { return [super naturalSize]; }
- (void)setNaturalSize:(CGSize)size { [self _finchTrack]->dimensions = size, _modified = YES; }
- (CGAffineTransform)preferredTransform { return [super preferredTransform]; }
- (void)setPreferredTransform:(CGAffineTransform)transform { [self _finchTrack]->matrix = transform, _modified = YES; }
- (NSInteger)layer { return [self _finchTrack]->layer; }
- (void)setLayer:(NSInteger)layer { [self _finchTrack]->layer = (int16_t)layer, _modified = YES; }
- (CGSize)_finchAperture:(CGSize)size { return CGSizeEqualToSize(size, CGSizeZero) ? [self _finchTrack]->dimensions : size; }
- (CGSize)cleanApertureDimensions { return [self _finchAperture:[self _finchTrack]->cleanAperture]; }
- (void)setCleanApertureDimensions:(CGSize)size { [self _finchTrack]->cleanAperture = size, _modified = YES; }
- (CGSize)productionApertureDimensions { return [self _finchAperture:[self _finchTrack]->productionAperture]; }
- (void)setProductionApertureDimensions:(CGSize)size { [self _finchTrack]->productionAperture = size, _modified = YES; }
- (CGSize)encodedPixelsDimensions { return [self _finchAperture:[self _finchTrack]->encodedPixels]; }
- (void)setEncodedPixelsDimensions:(CGSize)size { [self _finchTrack]->encodedPixels = size, _modified = YES; }
- (float)preferredVolume { return [super preferredVolume]; }
- (void)setPreferredVolume:(float)volume { [self _finchTrack]->volume = volume, _modified = YES; }
- (NSInteger)preferredMediaChunkSize { return _chunkSize; }
- (void)setPreferredMediaChunkSize:(NSInteger)size { _chunkSize = size, _modified = YES; }
- (CMTime)preferredMediaChunkDuration { return _chunkDuration; }
- (void)setPreferredMediaChunkDuration:(CMTime)duration { _chunkDuration = duration, _modified = YES; }
- (NSInteger)preferredMediaChunkAlignment { return _chunkAlignment; }
- (void)setPreferredMediaChunkAlignment:(NSInteger)alignment { _chunkAlignment = alignment, _modified = YES; }

- (NSArray<AVMetadataItem *> *)metadata { return _metadata ?: [super metadata]; }
- (void)setMetadata:(NSArray<AVMetadataItem *> *)metadata { _metadata = kept_metadata(metadata), _modified = YES; }
- (NSArray<AVMetadataFormat> *)availableMetadataFormats { return formats_of(self.metadata); }

#pragma mark Times

- (CMTimeRange)timeRange { return [self _finchTrack]->editCount ? [super timeRange] : kCMTimeRangeInvalid; }

- (CMTimeRange)mediaDecodeTimeRange
{
    AVFTrack *t = [self _finchTrack];
    if (t->sampleCount)
        return [super mediaDecodeTimeRange];
    return CMTimeRangeMake(kCMTimeZero, t->timescale ? CMTimeMake(0, (int32_t)t->timescale) : kCMTimeInvalid);
}

- (NSArray<AVAssetTrackSegment *> *)segments
{
    AVFTrack *t = [self _finchTrack];
    if (!t->editCount)
        return @[];
    NSMutableArray *all = [[super segments] mutableCopy];
    for (size_t i = 0; i < t->editCount; i++)
        if (t->edits[i].mediaTime < 0 && !t->edits[i].rate) { /* (what only fills a gap says it is from no time) */
            AVAssetTrackSegment *s = all[i];
            all[i] = [[AVAssetTrackSegment alloc] initWithFinchMapping:(CMTimeMapping){CMTimeRangeMake(kCMTimeInvalid, kCMTimeZero), s.timeMapping.target}
                                                                 empty:YES];
        }
    return all;
}

- (void)_finchEdited
{
    [[self _finchOwner] _finchEdited];
    _modified = YES;
}

- (BOOL)insertTimeRange:(CMTimeRange)timeRange ofTrack:(AVAssetTrack *)track atTime:(CMTime)startTime copySampleData:(BOOL)copySampleData error:(NSError **)outError
{
    AVMutableMovie *movie = [self _finchOwner];
    NSError *error = nil;
    CMTimeRange range = CMTimeRangeGetIntersection(timeRange, track.timeRange);
    if (!movie || !track || !CMTIMERANGE_IS_VALID(timeRange))
        error = AVFError(AVErrorInvalidSourceMedia, nil);
    else if (![track.mediaType isEqualToString:self.mediaType])
        error = AVFError(AVErrorOperationNotSupportedForAsset, nil);
    if (error) {
        if (outError)
            *outError = error;
        return NO;
    }
    if (CMTIMERANGE_IS_EMPTY(range) || !CMTIMERANGE_IS_VALID(range))
        return YES;
    if (![movie _finchInsert:@[ plan_insertion(self, [self _finchScale], track, range) ] at:startTime copy:copySampleData error:outError])
        return NO;
    [self _finchEdited];
    return YES;
}

- (void)insertEmptyTimeRange:(CMTimeRange)timeRange
{
    insert_empty([self _finchTrack], [self _finchScale], timeRange);
    [self _finchEdited];
}

- (void)removeTimeRange:(CMTimeRange)timeRange
{
    remove_range([self _finchTrack], [self _finchScale], timeRange);
    [self _finchEdited];
}

- (void)scaleTimeRange:(CMTimeRange)timeRange toDuration:(CMTime)duration
{
    scale_range([self _finchTrack], [self _finchScale], timeRange, duration);
    [self _finchEdited];
}

#pragma mark Associations and formats

- (void)addTrackAssociationToTrack:(AVMovieTrack *)movieTrack type:(AVTrackAssociationType)type
{
    AVFTrack *t = [self _finchTrack];
    NSNumber *other = @(movieTrack.trackID);
    if (!movieTrack || !type || movieTrack.asset != self.asset || [t->trackReferences[type] containsObject:other])
        return;
    if (!t->trackReferences[type])
        [t->trackAssociationTypes addObject:type];
    t->trackReferences[type] = [t->trackReferences[type] ?: @[] arrayByAddingObject:other];
    _modified = YES;
}

- (void)removeTrackAssociationToTrack:(AVMovieTrack *)movieTrack type:(AVTrackAssociationType)type
{
    AVFTrack *t = [self _finchTrack];
    NSMutableArray *left = [t->trackReferences[type ?: @""] mutableCopy];
    if (!left || ![left containsObject:@(movieTrack.trackID)])
        return;
    [left removeObject:@(movieTrack.trackID)];
    t->trackReferences[type] = left.count ? left : nil;
    if (!left.count)
        [t->trackAssociationTypes removeObject:type];
    _modified = YES;
}

- (void)replaceFormatDescription:(CMFormatDescriptionRef)formatDescription withFormatDescription:(CMFormatDescriptionRef)newFormatDescription
{
    if (!formatDescription || !newFormatDescription || CMFormatDescriptionGetMediaType(newFormatDescription) != CMFormatDescriptionGetMediaType(formatDescription))
        [NSException raise:NSInvalidArgumentException format:@"*** -[%@ %@] the new format description must be of the media type of the old", self.class,
                                                             NSStringFromSelector(_cmd)];
    AVFTrack *t = [self _finchTrack];
    for (NSUInteger i = 0; i < t->formatDescriptions.count; i++)
        if (CMFormatDescriptionEqual((__bridge CMFormatDescriptionRef)t->formatDescriptions[i], formatDescription)) {
            t->formatDescriptions[i] = (__bridge id)newFormatDescription;
            t->storedDescriptions[i] = NSNull.null;
            _modified = YES;
        }
}

#pragma mark Samples

- (BOOL)appendSampleBuffer:(CMSampleBufferRef)buffer decodeTime:(CMTime *)outDecodeTime presentationTime:(CMTime *)outPresentationTime error:(NSError **)outError
{
    NSError *error = nil;
    if ([self _finchAppend:buffer decode:outDecodeTime presentation:outPresentationTime error:&error])
        return YES;
    if (outError)
        *outError = error ?: AVFError(AVErrorUnknown, nil);
    return NO;
}

- (BOOL)_finchAppend:(CMSampleBufferRef)buffer decode:(CMTime *)outDecode presentation:(CMTime *)outPresentation error:(NSError **)error
{
    AVMutableMovie *movie = [self _finchOwner];
    AVFTrack *t = [self _finchTrack];
    CMFormatDescriptionRef format = buffer ? CMSampleBufferGetFormatDescription(buffer) : NULL;
    size_t count = buffer ? (size_t)CMSampleBufferGetNumSamples(buffer) : 0;
    if (!movie || !format || !count || CMFormatDescriptionGetMediaType(format) != t->handler) {
        *error = AVFError(AVErrorUnknown, [NSError errorWithDomain:NSOSStatusErrorDomain code:-16430 userInfo:nil]);
        return NO;
    }
    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(buffer);
    size_t length = block ? CMBlockBufferGetDataLength(block) : 0;
    /* samples that are in a file, and are only told of */
    NSURL *elsewhere = nil;
    uint64_t offset = 0;
    if (!block) {
        CFTypeRef url = CMGetAttachment(buffer, kCMSampleBufferAttachmentKey_SampleReferenceURL, NULL);
        CFTypeRef at = CMGetAttachment(buffer, kCMSampleBufferAttachmentKey_SampleReferenceByteOffset, NULL);
        if (url && CFGetTypeID(url) == CFURLGetTypeID() && at && CFGetTypeID(at) == CFNumberGetTypeID()) {
            elsewhere = (__bridge NSURL *)url;
            offset = [(__bridge NSNumber *)at unsignedLongLongValue];
        } else {
            *error = AVFError(AVErrorOperationNotSupportedForAsset, nil);
            return NO;
        }
    }
    CMSampleTimingInfo timing;
    if (CMSampleBufferGetSampleTimingInfo(buffer, 0, &timing) || !CMTIME_IS_NUMERIC(timing.presentationTimeStamp)) {
        *error = AVFError(AVErrorUnknown, nil);
        return NO;
    }
    if (!t->timescale) {
        const AudioStreamBasicDescription *f = t->handler == 'soun' ? CMAudioFormatDescriptionGetStreamBasicDescription(format) : NULL;
        t->timescale = f && f->mSampleRate > 0 ? (uint32_t)llround(f->mSampleRate)
            : CMTIME_IS_NUMERIC(timing.duration) && timing.duration.value ? (uint32_t)timing.duration.timescale : (uint32_t)timing.presentationTimeStamp.timescale;
    }

    NSMutableData *made = [NSMutableData dataWithLength:count * sizeof(AVFSample)];
    AVFSample *s = made.mutableBytes;
    CFArrayRef attachments = CMSampleBufferGetSampleAttachmentsArray(buffer, false);
    int64_t base = (int64_t)t->mediaDuration, at = base;
    CMTime zero = CMTIME_IS_NUMERIC(timing.decodeTimeStamp) ? timing.decodeTimeStamp : timing.presentationTimeStamp;
    uint64_t bytes = 0;
    double played = 0;
    for (size_t i = 0; i < count; i++) {
        CMTime decode, duration;
        if (CMSampleBufferGetSampleTimingInfo(buffer, (CMItemIndex)i, &timing))
            break;
        decode = CMTIME_IS_NUMERIC(timing.decodeTimeStamp) ? timing.decodeTimeStamp : timing.presentationTimeStamp;
        duration = timing.duration;
        size_t size = CMSampleBufferGetSampleSize(buffer, (CMItemIndex)i);
        if (!size && count == 1)
            size = length;
        if (size > UINT32_MAX)
            size = 0;
        s[i].size = (uint32_t)size;
        s[i].decodeTime = at;
        int64_t end = CMTIME_IS_NUMERIC(duration) ? base + in_scale(CMTimeSubtract(CMTimeAdd(decode, duration), zero), t->timescale)
            : at + (i ? s[i - 1].duration : t->sampleCount ? t->samples[t->sampleCount - 1].duration : 0);
        s[i].duration = (uint32_t)MAX(0, MIN(end - at, UINT32_MAX));
        at += s[i].duration;
        s[i].compositionOffset = (int32_t)in_scale(CMTimeSubtract(timing.presentationTimeStamp, decode), t->timescale);
        s[i].sync = true;
        CFDictionaryRef a = attachments && (CFIndex)i < CFArrayGetCount(attachments) ? CFArrayGetValueAtIndex(attachments, (CFIndex)i) : NULL;
        if (a) {
            CFTypeRef v;
#define SAYS(key) ((v = CFDictionaryGetValue(a, key)) != NULL)
            s[i].sync = !(SAYS(kCMSampleAttachmentKey_NotSync) && CFEqual(v, kCFBooleanTrue));
            if (SAYS(kCMSampleAttachmentKey_DependsOnOthers))
                s[i].dependency |= CFEqual(v, kCFBooleanTrue) ? 1 << 4 : 2 << 4;
            if (SAYS(kCMSampleAttachmentKey_IsDependedOnByOthers))
                s[i].dependency |= CFEqual(v, kCFBooleanTrue) ? 1 << 2 : 2 << 2;
            if (SAYS(kCMSampleAttachmentKey_HasRedundantCoding))
                s[i].dependency |= CFEqual(v, kCFBooleanTrue) ? 1 : 2;
#undef SAYS
        }
        bytes += size;
    }
    if (!elsewhere && bytes != length) {
        *error = AVFError(AVErrorUnknown, nil);
        return NO;
    }

    NSURL *url = elsewhere ?: (_storage ?: movie.defaultMediaDataStorage).URL;
    if (!elsewhere) {
        AVFMediaWriter *w = url ? [AVFMediaWriter writerForURL:url make:NO error:error] : nil;
        NSMutableData *flat = [NSMutableData dataWithLength:length];
        if (!w || CMBlockBufferCopyDataBytes(block, 0, length, flat.mutableBytes) || ![w align:_chunkAlignment] ||
            ![w write:flat.bytes length:length offset:&offset] || ![w finish:error]) {
            if (!*error)
                *error = AVFError(AVErrorUnknown, nil);
            return NO;
        }
    }
    uint16_t file = file_index(t, url, elsewhere ? _base : nil);
    uint32_t description = description_index(t, format, nil);
    AVFSample *to = room_for_samples(t, count);
    BOOL first = !t->sampleCount;
    /* it goes on in the last chunk if it is next to it and there is room */
    size_t start = t->sampleCount;
    uint64_t held = 0;
    while (start && t->samples[start - 1].chunkIndex == t->samples[t->sampleCount - 1].chunkIndex) {
        start--;
        played += t->samples[start].duration;
        held += t->samples[start].size;
    }
    double longest = CMTIME_IS_NUMERIC(_chunkDuration) && CMTimeGetSeconds(_chunkDuration) > 0 ? CMTimeGetSeconds(_chunkDuration) * t->timescale : INFINITY;
    uint64_t largest = _chunkSize > 0 ? (uint64_t)_chunkSize : UINT64_MAX;
    for (size_t i = 0; i < count; i++) {
        AVFSample *last = i ? &to[i - 1] : first ? NULL : &t->samples[t->sampleCount - 1];
        to[i] = s[i];
        to[i].offset = offset;
        to[i].file = file;
        to[i].description = description;
        offset += s[i].size;
        BOOL joins = last && last->file == file && last->description == description && last->offset + last->size == to[i].offset &&
            played + s[i].duration <= longest && held + s[i].size <= largest;
        to[i].chunkIndex = joins ? last->chunkIndex : last ? last->chunkIndex + 1 : 0;
        played = joins ? played + s[i].duration : s[i].duration;
        held = joins ? held + s[i].size : s[i].size;
    }
    added_samples(t, count);
    if (first && t->handler == 'vide' && CGSizeEqualToSize(t->dimensions, CGSizeZero))
        t->dimensions = CMVideoFormatDescriptionGetPresentationDimensions(format, true, true);
    [self _finchEdited];
    if (outDecode)
        *outDecode = CMTimeMake(base, (int32_t)t->timescale);
    if (outPresentation)
        *outPresentation = CMTimeMake(base + s[0].compositionOffset, (int32_t)t->timescale);
    return YES;
}

- (BOOL)insertMediaTimeRange:(CMTimeRange)mediaTimeRange intoTimeRange:(CMTimeRange)trackTimeRange
{
    AVFTrack *t = [self _finchTrack];
    uint32_t scale = [self _finchScale];
    if (!CMTIMERANGE_IS_VALID(mediaTimeRange) || !CMTIME_IS_NUMERIC(mediaTimeRange.duration) || !CMTIME_IS_NUMERIC(mediaTimeRange.start) || !t->timescale)
        return NO;
    CMTime length = CMTIME_IS_NUMERIC(trackTimeRange.duration) ? trackTimeRange.duration : mediaTimeRange.duration;
    AVFEdit e = {in_scale(length, scale), in_scale(mediaTimeRange.start, t->timescale),
                 CMTimeGetSeconds(mediaTimeRange.duration) / CMTimeGetSeconds(length)};
    if (e.duration <= 0 || e.mediaTime < 0 || !(e.rate > 0))
        return NO;
    insert_edits(t, scale, CMTIME_IS_NUMERIC(trackTimeRange.start) ? MAX(0, in_scale(trackTimeRange.start, scale)) : edits_end(t), &e, 1);
    [self _finchEdited];
    return YES;
}

@end
