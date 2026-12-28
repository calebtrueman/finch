/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What AVAssetWriter (AVAssetWriter.m) and its movie fragments (AVFFragments.m) share. */
#import <AVFoundation/AVFoundation.h>
#import <Foundation/Foundation.h>

typedef struct {
    uint64_t offset;         /* in the chunk until that is written, then in the file */
    uint32_t size, count;    /* count > 1: a run of frames of the same size (PCM) */
    int64_t pts, dts;        /* media timescale */
    uint32_t duration;       /* per sample; 0: until the next */
    uint32_t chunk;
    uint32_t description;    /* which of the track's, from 0 */
    BOOL sync;
    uint8_t dependency;      /* as in 'sdtp'; 0: not known */
} AVFWrittenSample;

/* What the samples of a track are taken to be when a fragment doesn't say ('trex'). */
typedef struct {
    uint32_t duration, size, flags;
} AVFFragmentDefaults;

/* A track's part of a fragment. */
@interface AVFFragmentTrack : NSObject {
@public
    uint32_t trackID;
    BOOL audio, rolls;       /* rolls: every packet needs the one before it */
    AVMediaType mediaType;
    int32_t timescale;
    NSData *samples;         /* AVFWrittenSample: offsets in the data that comes with the fragment (or the file), every duration set */
    int64_t start;           /* when the first is decoded, in the movie */
    AVFFragmentDefaults defaults;
}
@end

/* A sample's flags, as fragments have them. */
uint32_t AVFFragmentFlags(const AVFWrittenSample *sample);

/* 'moof' for a file, whose samples are where they say; or for a segment, whose samples are in the 'mdat'
   that comes after it (combinable: nothing in it relies on the movie's defaults). */
NSData *AVFFragmentForFile(uint32_t sequence, NSArray<AVFFragmentTrack *> *tracks, BOOL quickTime);
NSData *AVFFragmentForSegment(uint32_t sequence, NSArray<AVFFragmentTrack *> *tracks, BOOL combinable);

/* What a segment has in it, whose data starts at an offset. */
AVAssetSegmentReport *AVFSegmentReport(NSArray<AVFFragmentTrack *> *tracks, size_t dataOffset);
