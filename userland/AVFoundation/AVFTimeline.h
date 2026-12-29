/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What a track plays, when (AVFTimeline.m): the pieces of stored media behind a track of a
 * file or of a composition, and their pictures and sound decoded in the track's time. The
 * reader's outputs, the video compositor, the image generator, exports and the player all
 * read media through these.
 */
#import "AVFInternal.h"
#import <AudioToolbox/AudioToolbox.h>
#import <CoreVideo/CoreVideo.h>

/* A piece of a track: media from a file (source, in the media's time), or nothing (empty). */
@interface AVFSegment : NSObject {
@public
    BOOL empty;
    AVFTrack *track;
    NSData *data;           /* the file */
    CMTimeRange source;     /* media time */
    CMTimeRange target;     /* the track's time */
}
/* The time in the track of a time in the media. */
- (CMTime)trackTimeOf:(CMTime)mediaTime;
- (CMTime)mediaTimeOf:(CMTime)trackTime;
/* How much faster than recorded: 2 when a second plays in half of one. */
- (double)speed;
@end

/* A track's pieces, in order: the file's edits, or a composition's segments through the edits of their sources. */
NSArray<AVFSegment *> *AVFSegmentsOfTrack(AVAssetTrack *track);
/* The pieces of a range of the track's time, cut to it. */
NSArray<AVFSegment *> *AVFSegmentsInRange(NSArray<AVFSegment *> *segments, CMTimeRange range);

/* The pictures of a stored track, in presentation order. */
NSError *AVFErrorDecoding(CMVideoFormatDescriptionRef format); /* why pictures of a format can't be decoded, or nil */

@interface AVFVideoSource : NSObject
/* attributes: pixel buffer attributes (a format, a size), or nil for the decoder's own format. */
- (instancetype)initWithTrack:(AVFTrack *)track data:(NSData *)data attributes:(NSDictionary *)attributes;
@property (readonly) size_t count;
/* The picture on screen at a media time: the last that starts by then, or the first. */
- (size_t)indexAtTime:(CMTime)mediaTime;
- (size_t)sampleAtIndex:(size_t)index;
- (CMTime)timeAtIndex:(size_t)index;
- (CMTime)endAtIndex:(size_t)index;
- (CVPixelBufferRef)copyPictureAtIndex:(size_t)index error:(NSError **)error CF_RETURNS_RETAINED;
@end

/* A whole track's pictures by the track's time, for compositing and thumbnails. */
@interface AVFVideoTimeline : NSObject
- (instancetype)initWithTrack:(AVAssetTrack *)track attributes:(NSDictionary *)attributes;
/* The picture on screen at a time; NULL without an error in a gap. shown is the picture's own time in the track. */
- (CVPixelBufferRef)copyPictureAtTime:(CMTime)time shown:(CMTime *)shown error:(NSError **)error CF_RETURNS_RETAINED;
/* When the next picture after the one on screen at a time starts, or invalid. */
- (CMTime)timeAfter:(CMTime)time;
@end

/* A time within a track: the time itself, 0 before it, and just before its end from there on. */
CMTime AVFTimeInTrack(AVAssetTrack *track, CMTime time);

/* A track's sound over a range, as interleaved float frames at a rate, silent in its gaps. */
@interface AVFAudioTimeline : NSObject
- (instancetype)initWithSegments:(NSArray<AVFSegment *> *)segments range:(CMTimeRange)range rate:(double)rate channels:(UInt32)channels
                       algorithm:(AVAudioTimePitchAlgorithm)algorithm;
@property (readonly) int64_t count;         /* frames in all */
@property (readonly) int64_t position;
/* Up to max frames; fewer at the end, and (with stopsAtGaps) where a gap starts. */
- (UInt32)read:(float *)frames max:(UInt32)max stopsAtGaps:(BOOL)stops;
@end

/* The first stored sound's format in a track, or NULL. */
const AudioStreamBasicDescription *AVFAudioFormatOfTrack(AVAssetTrack *track);
/* The fullest format a description's sound can be decoded as. */
const AudioStreamBasicDescription *AVFFullestFormat(CMAudioFormatDescriptionRef format);
/* Output settings that don't say what the samples are, with the source's own: linear PCM's or Apple Lossless's, and else floats. */
NSDictionary *AVFPCMSettingsForSource(NSDictionary *settings, const AudioStreamBasicDescription *source);
/* Linear PCM as output settings ask for it, over a source's rate and channels. */
AudioStreamBasicDescription AVFLinearPCMFormat(NSDictionary *settings, double rate, UInt32 channels);
/* PCM's description, with the usual layout of one or two channels, and of more the one of the sound it's from (or NULL), as Apple's readers give it. */
CMAudioFormatDescriptionRef AVFCreatePCMDescription(const AudioStreamBasicDescription *format, CMAudioFormatDescriptionRef source);
/* The gains from one sound's channels to another's, for each of the first a row; nil where their layouts don't say which they are.
   The second's layout is an AudioChannelLayout, or nil for the usual one. */
NSData *AVFMixMatrix(CMAudioFormatDescriptionRef source, UInt32 from, NSData *layout, UInt32 to);
/* A sample buffer of float frames in a linear PCM format; the format description is made once. */
CMSampleBufferRef AVFCreatePCMSampleBuffer(const float *frames, UInt32 count, const AudioStreamBasicDescription *format,
                                           CMAudioFormatDescriptionRef *description, AudioConverterRef *converter, CMTime time) CF_RETURNS_RETAINED;

/* One pixel buffer drawn or converted into a new one of a format (and size: 0 for its own), its colours kept. */
CVPixelBufferRef AVFCopyPixelBuffer(CVPixelBufferRef source, OSType format, size_t width, size_t height) CF_RETURNS_RETAINED;
/* A BGRA, ARGB or RGBA pixel buffer's pixels as an image, held by the image. */
CGImageRef AVFCopyImageOfPixelBuffer(CVPixelBufferRef buffer) CF_RETURNS_RETAINED;

/* The layers of a video composition's tool (AVVideoCompositionCoreAnimationTool.m). */
@interface AVVideoCompositionCoreAnimationTool (FinchCompositor)
/* Whether its layer is what's shown as a track. */
- (BOOL)finchIsTrack:(CMPersistentTrackID)trackID;
/* Its layers at a time, in BGRA: around a composed frame (the frame itself where they are a track), or for NULL alone. */
- (CVPixelBufferRef)copyFinchLayersAt:(CMTime)time around:(CVPixelBufferRef)frame size:(CGSize)size scale:(CGFloat)scale CF_RETURNS_RETAINED;
@end

/* The frames of a video composition (AVFCompositor.m). */
@interface AVFCompositor : NSObject
- (instancetype)initWithComposition:(AVVideoComposition *)composition tracks:(NSArray<AVAssetTrack *> *)tracks;
@property (readonly) id<AVVideoCompositing> customCompositor;
- (CGSize)size;
/* The composed frame (BGRA, or as a custom compositor made it) at a time. */
- (CVPixelBufferRef)copyFrameAtTime:(CMTime)time error:(NSError **)error CF_RETURNS_RETAINED;
@end
