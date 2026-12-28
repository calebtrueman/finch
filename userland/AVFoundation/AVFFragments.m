/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Movie fragments as AVAssetWriter writes them (ISO/IEC 14496-12's 'moof'), laid out as Apple's
 * (macOS 26.4): in a file a fragment comes after its samples and says where they are in the
 * file; in a segment it comes before them, counts from its own start and has the time its samples
 * are decoded at. And the reports that go with segments.
 */
#import "AVFWriting.h"
#import "AVFBoxes.h"

@implementation AVFFragmentTrack
@end

uint32_t
AVFFragmentFlags(const AVFWrittenSample *sample)
{
    return (uint32_t)sample->dependency << 20 | (sample->sync ? 0 : 0x10000);
}

static uint32_t
frames_of(const AVFWrittenSample *s, size_t n)
{
    uint32_t frames = 0;
    for (size_t i = 0; i < n; i++)
        frames += s[i].count;
    return frames;
}

/* How far from their decode times pictures are shown: in QuickTime's files negative numbers need no version of
   their own; in ISO's they do. */
enum { PlainOffsets, NeededOffsets, SignedOffsets };

/* The samples of a chunk; their data from an offset on. */
static NSData *
run_box(const AVFWrittenSample *s, size_t n, const AVFFragmentDefaults *d, int32_t offset, int offsets, BOOL audio)
{
    uint32_t flags = 1;
    BOOL laterDiffer = NO, negative = NO;
    for (size_t i = 0; i < n; i++) {
        flags |= (s[i].duration != d->duration ? 0x100 : 0) | (s[i].size != d->size ? 0x200 : 0) | (s[i].pts != s[i].dts ? 0x800 : 0);
        negative |= s[i].pts < s[i].dts;
        laterDiffer |= i && AVFFragmentFlags(&s[i]) != d->flags;
    }
    if (!audio)
        flags |= laterDiffer ? 0x400 : AVFFragmentFlags(&s[0]) != d->flags ? 4 : 0;
    return full_box('trun', (flags & 0x800 && (offsets == SignedOffsets || (offsets == NeededOffsets && negative)) ? 0x01000000 : 0) | flags, ^(NSMutableData *b) {
        w32(b, frames_of(s, n)), w32(b, (uint32_t)offset);
        if (flags & 4)
            w32(b, AVFFragmentFlags(&s[0]));
        for (size_t i = 0; i < n && flags & 0xF00; i++)
            for (uint32_t k = 0; k < s[i].count; k++) {
                if (flags & 0x100)
                    w32(b, s[i].duration);
                if (flags & 0x200)
                    w32(b, s[i].size);
                if (flags & 0x400)
                    w32(b, AVFFragmentFlags(&s[i]));
                if (flags & 0x800)
                    w32(b, (uint32_t)(int32_t)(s[i].pts - s[i].dts));
            }
    });
}

static NSArray<NSData *> *
run_boxes(AVFFragmentTrack *t, const AVFFragmentDefaults *d, int64_t base, int offsets)
{
    const AVFWrittenSample *s = t->samples.bytes;
    size_t n = t->samples.length / sizeof *s;
    NSMutableArray *out = [NSMutableArray array];
    for (size_t i = 0, j; i < n; i = j) {
        for (j = i; j < n && s[j].chunk == s[i].chunk; j++)
            ;
        [out addObject:run_box(s + i, j - i, d, (int32_t)((int64_t)s[i].offset - base), offsets, t->audio)];
    }
    return out;
}

/* What most of a fragment's samples are. */
static AVFFragmentDefaults
defaults_of(AVFFragmentTrack *t)
{
    const AVFWrittenSample *s = t->samples.bytes;
    size_t n = t->samples.length / sizeof *s;
    return (AVFFragmentDefaults){s[0].duration, s[0].size, AVFFragmentFlags(&s[n > 1])};
}

static NSData *
fragment(uint32_t sequence, NSArray<NSData *> *parts)
{
    NSMutableArray *all = [NSMutableArray arrayWithObject:full_box('mfhd', 0, ^(NSMutableData *d) { w32(d, sequence); })];
    [all addObjectsFromArray:parts];
    return boxes('moof', all);
}

NSData *
AVFFragmentForFile(uint32_t sequence, NSArray<AVFFragmentTrack *> *tracks, BOOL quickTime)
{
    NSMutableArray *parts = [NSMutableArray array];
    for (AVFFragmentTrack *t in tracks) {
        const AVFWrittenSample *s = t->samples.bytes;
        AVFFragmentDefaults d = defaults_of(t);
        BOOL flags = !t->audio && d.flags != t->defaults.flags;
        d.duration = t->defaults.duration;
        NSMutableArray *traf = [NSMutableArray arrayWithObject:full_box('tfhd', 0x11 | (flags ? 0x20 : 0), ^(NSMutableData *b) {
            w32(b, t->trackID), w64(b, s[0].offset), w32(b, d.size);
            if (flags)
                w32(b, d.flags);
        })];
        if (t->rolls)
            [traf addObject:full_box('sbgp', 0, ^(NSMutableData *b) {
                w32(b, 'roll'), w32(b, 1), w32(b, frames_of(s, t->samples.length / sizeof *s)), w32(b, 1);
            })];
        [traf addObjectsFromArray:run_boxes(t, &d, (int64_t)s[0].offset, quickTime ? PlainOffsets : NeededOffsets)];
        [parts addObject:boxes('traf', traf)];
    }
    return fragment(sequence, parts);
}

NSData *
AVFFragmentForSegment(uint32_t sequence, NSArray<AVFFragmentTrack *> *tracks, BOOL combinable)
{
    NSData *out = nil;
    int64_t header = 0;
    for (int pass = 0; pass < 2; pass++) { /* (the offsets need its length) */
        NSMutableArray *parts = [NSMutableArray array];
        for (AVFFragmentTrack *t in tracks) {
            const AVFWrittenSample *s = t->samples.bytes;
            AVFFragmentDefaults d = defaults_of(t);
            BOOL flags = !t->audio || combinable;
            /* (the sample description, said where the movie's default might be another's) */
            BOOL description = combinable || s[0].description || (t->audio && tracks.count > 1);
            NSMutableArray *traf = [NSMutableArray arrayWithObject:full_box('tfhd', 0x20018 | (flags ? 0x20 : 0) | (description ? 2 : 0), ^(NSMutableData *b) {
                w32(b, t->trackID);
                if (description)
                    w32(b, s[0].description + 1);
                w32(b, d.duration), w32(b, d.size);
                if (flags)
                    w32(b, d.flags);
            })];
            [traf addObject:full_box('tfdt', 0x01000000, ^(NSMutableData *b) { w64(b, (uint64_t)t->start); })];
            if (t->rolls) {
                [traf addObject:full_box('sgpd', 0x01000000, ^(NSMutableData *b) { w32(b, 'roll'), w32(b, 2), w32(b, 1), w16(b, 0xffff); })];
                [traf addObject:full_box('sbgp', 0, ^(NSMutableData *b) {
                    w32(b, 'roll'), w32(b, 1), w32(b, frames_of(s, t->samples.length / sizeof *s)), w32(b, 0x10001);
                })];
            }
            [traf addObjectsFromArray:run_boxes(t, &d, -header, SignedOffsets)];
            [parts addObject:boxes('traf', traf)];
        }
        out = fragment(sequence, parts);
        header = (int64_t)out.length + 8;
    }
    return out;
}

#pragma mark - Reports

@interface AVAssetSegmentReport () {
@public
    AVAssetSegmentType _type;
    NSArray *_tracks;
}
- (instancetype)initForFinch;
@end
@interface AVAssetSegmentTrackReport () {
@public
    AVFFragmentTrack *_track;
    size_t _data;
}
- (instancetype)initForFinch;
@end
@interface AVAssetSegmentReportSampleInformation () {
@public
    CMTime _pts;
    NSInteger _offset, _length;
    BOOL _sync;
}
- (instancetype)initForFinch;
@end

@implementation AVAssetSegmentReportSampleInformation
- (instancetype)initForFinch { return [super init]; }
- (CMTime)presentationTimeStamp { return _pts; }
- (NSInteger)offset { return _offset; }
- (NSInteger)length { return _length; }
- (BOOL)isSyncSample { return _sync; }
@end

@implementation AVAssetSegmentTrackReport
- (instancetype)initForFinch { return [super init]; }
- (CMPersistentTrackID)trackID { return (CMPersistentTrackID)_track->trackID; }
- (AVMediaType)mediaType { return _track->mediaType; }

- (CMTime)earliestPresentationTimeStamp
{
    const AVFWrittenSample *s = _track->samples.bytes;
    size_t n = _track->samples.length / sizeof *s;
    if (!n)
        return kCMTimeInvalid;
    int64_t least = INT64_MAX;
    for (size_t i = 0; i < n; i++)
        least = MIN(least, s[i].pts);
    return CMTimeMake(_track->start + least - s[0].dts, _track->timescale);
}

- (CMTime)duration
{
    const AVFWrittenSample *s = _track->samples.bytes;
    size_t n = _track->samples.length / sizeof *s;
    int64_t all = 0;
    for (size_t i = 0; i < n; i++)
        all += (int64_t)s[i].duration * s[i].count;
    return n ? CMTimeMake(all, _track->timescale) : kCMTimeInvalid;
}

- (AVAssetSegmentReportSampleInformation *)firstVideoSampleInformation
{
    if (![_track->mediaType isEqualToString:AVMediaTypeVideo] || !_track->samples.length)
        return nil;
    const AVFWrittenSample *s = _track->samples.bytes;
    AVAssetSegmentReportSampleInformation *first = [[AVAssetSegmentReportSampleInformation alloc] initForFinch];
    first->_pts = CMTimeMake(_track->start + s->pts - s->dts, _track->timescale);
    first->_offset = (NSInteger)(_data + s->offset);
    first->_length = s->size;
    first->_sync = s->sync;
    return first;
}
@end

@implementation AVAssetSegmentReport
- (instancetype)initForFinch { return [super init]; }
- (AVAssetSegmentType)segmentType { return _type; }
- (NSArray<AVAssetSegmentTrackReport *> *)trackReports { return _tracks; }
@end

AVAssetSegmentReport *
AVFSegmentReport(NSArray<AVFFragmentTrack *> *tracks, size_t dataOffset)
{
    AVAssetSegmentReport *report = [[AVAssetSegmentReport alloc] initForFinch];
    NSMutableArray *all = [NSMutableArray array];
    for (AVFFragmentTrack *t in tracks) {
        AVAssetSegmentTrackReport *r = [[AVAssetSegmentTrackReport alloc] initForFinch];
        r->_track = t;
        r->_data = dataOffset;
        [all addObject:r];
    }
    report->_type = AVAssetSegmentTypeSeparable;
    report->_tracks = all;
    return report;
}
