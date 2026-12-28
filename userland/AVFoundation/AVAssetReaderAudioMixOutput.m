/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Audio tracks mixed: each rendered in its own time (AVFTimeline.m) as float frames, with the
 * AVAudioMix's volumes and ramps, added up and given in the linear PCM asked for, 8192 frames
 * a buffer (float at the first track's rate when nothing is asked for).
 */
#import "AVFTimeline.h"
#import <AVFoundation/AVAssetReaderOutput.h>
#include "../MediaToolbox/MTAudioProcessingTapInternal.h"

/* Frames a tap is asked for at a time, and at most (macOS's numbers). */
#define TAP_FRAMES 512
#define TAP_MOST 4096

@interface AVAssetReaderOutput (FinchAudioMixOutput)
- (void)_finchStartWithReader:(AVAssetReader *)reader movie:(AVFMovie *)movie range:(CMTimeRange)range;
- (BOOL)_finchFill;
- (BOOL)_finchHasStarted;
- (AVAssetReader *)_finchReader;
- (void)_finchQueueSampleBuffer:(CMSampleBufferRef)sampleBuffer;
@end

@interface AVAssetReader (FinchAudioMixOutput)
- (void)_finchFailWithError:(NSError *)error;
@end

@implementation AVAssetReaderAudioMixOutput {
    NSArray<AVAssetTrack *> *_finchAudioTracks;
    NSDictionary *_finchAudioSettings;
    AVAudioMix *_finchAudioMix;
    AVAudioTimePitchAlgorithm _finchPitchAlgorithm;
    NSMutableArray<AVFAudioTimeline *> *_finchSounds;
    AudioStreamBasicDescription _finchFormat;
    CMAudioFormatDescriptionRef _finchDescription;
    AudioConverterRef _finchConverter;
    CMTime _finchStart;
    int64_t _finchPosition;
    NSMutableData *_finchMixed, *_finchOne;
}

+ (instancetype)assetReaderAudioMixOutputWithAudioTracks:(NSArray<AVAssetTrack *> *)audioTracks audioSettings:(NSDictionary<NSString *,id> *)audioSettings
{
    return [[self alloc] initWithAudioTracks:audioTracks audioSettings:audioSettings];
}

- (instancetype)initWithAudioTracks:(NSArray<AVAssetTrack *> *)audioTracks audioSettings:(NSDictionary<NSString *,id> *)audioSettings
{
    if (!audioTracks.count)
        [NSException raise:NSInvalidArgumentException format:@"At least one audio track is required"];
    for (AVAssetTrack *track in audioTracks)
        if (![track.mediaType isEqualToString:AVMediaTypeAudio])
            [NSException raise:NSInvalidArgumentException format:@"Every track must be an audio track"];
    if (audioSettings && [audioSettings[AVFormatIDKey] unsignedIntValue] != kAudioFormatLinearPCM)
        [NSException raise:NSInvalidArgumentException format:@"Audio mix output supports linear PCM only"];
    if ((self = [super init])) {
        _finchAudioTracks = [audioTracks copy];
        _finchAudioSettings = [audioSettings copy];
        _finchPitchAlgorithm = [AVAudioTimePitchAlgorithmSpectral copy];
    }
    return self;
}

- (NSArray<AVAssetTrack *> *)audioTracks { return _finchAudioTracks; }
- (NSDictionary<NSString *,id> *)audioSettings { return _finchAudioSettings; }
- (AVAudioMix *)audioMix { return _finchAudioMix; }
- (AVAudioTimePitchAlgorithm)audioTimePitchAlgorithm { return _finchPitchAlgorithm; }
- (NSString *)mediaType { return AVMediaTypeAudio; }

- (void)setAudioMix:(AVAudioMix *)audioMix
{
    AVAssetReader *reader = [self _finchReader];
    if ([self _finchHasStarted] || (reader && reader.status != AVAssetReaderStatusUnknown))
        [NSException raise:NSInvalidArgumentException format:@"The audio mix cannot be set after reading starts"];
    for (AVAudioMixInputParameters *parameters in audioMix.inputParameters) {
        BOOL found = NO;
        for (AVAssetTrack *track in _finchAudioTracks)
            if (parameters.trackID == track.trackID) {
                found = YES;
                break;
            }
        if (!found)
            [NSException raise:NSInvalidArgumentException format:@"The audio mix contains a track not used by this output"];
        AVAudioTimePitchAlgorithm algorithm = parameters.audioTimePitchAlgorithm;
        if (algorithm && ![@[AVAudioTimePitchAlgorithmTimeDomain, AVAudioTimePitchAlgorithmSpectral,
                             AVAudioTimePitchAlgorithmVarispeed] containsObject:algorithm])
            [NSException raise:NSInvalidArgumentException format:@"The audio mix contains an invalid pitch algorithm"];
    }
    _finchAudioMix = [audioMix copy];
}

- (void)setAudioTimePitchAlgorithm:(AVAudioTimePitchAlgorithm)algorithm
{
    if (![@[AVAudioTimePitchAlgorithmTimeDomain, AVAudioTimePitchAlgorithmSpectral,
            AVAudioTimePitchAlgorithmVarispeed] containsObject:algorithm])
        [NSException raise:NSInvalidArgumentException format:@"The audio time pitch algorithm is invalid"];
    _finchPitchAlgorithm = [algorithm copy];
}

/* The tap a track's sound goes through, if any. */
- (MTAudioProcessingTapRef)_finchTapOfTrack:(AVAssetTrack *)track
{
    for (AVAudioMixInputParameters *p in _finchAudioMix.inputParameters)
        if (p.trackID == track.trackID)
            return p.audioTapProcessor;
    return NULL;
}

- (void)_finchLetGoOfTaps
{
    for (AVAudioMixInputParameters *p in _finchAudioMix.inputParameters)
        if (p.audioTapProcessor)
            _MTFinchTapUnprepare(p.audioTapProcessor, (__bridge void *)self);
}

/* A track's next frames as its tap makes them of what the track has: a tap may take more or fewer. */
- (UInt32)_finchRead:(AVFAudioTimeline *)sound through:(MTAudioProcessingTapRef)tap into:(float *)frames max:(UInt32)max at:(CMTime)time
{
    const UInt32 channels = _finchFormat.mChannelsPerFrame;
    const int32_t rate = (int32_t)_finchFormat.mSampleRate;
    NSMutableData *space = [NSMutableData dataWithLength:(TAP_MOST + 2 * TAP_FRAMES) * 4 * channels];
    float *taken = space.mutableBytes, *ahead = taken + TAP_MOST * channels, *made = ahead + TAP_FRAMES * channels;
    float *split[channels];
    for (UInt32 c = 0; c < channels; c++)
        split[c] = made + c * TAP_FRAMES;
    UInt32 done = 0;
    __block int64_t used = 0;
    while (done < max) {
        /* (read ahead, to ask for no more than there is) */
        __block UInt32 left = [sound read:ahead max:MIN(max - done, TAP_FRAMES) stopsAtGaps:NO];
        __block const float *next = ahead;
        if (!left)
            break;
        CMItemCount got = _MTFinchTapProcess(tap, (__bridge void *)self, left, split, ^CMItemCount(CMItemCount count, float *const *out, CMTime *start) {
            *start = CMTimeAdd(time, CMTimeMake(used, rate));
            CMItemCount given = 0;
            while (given < count) {
                if (!left) {
                    left = [sound read:taken max:(UInt32)MIN(count - given, TAP_MOST) stopsAtGaps:NO];
                    next = taken;
                    if (!left)
                        break;
                }
                UInt32 n = (UInt32)MIN((CMItemCount)left, count - given);
                for (UInt32 i = 0; i < n; i++)
                    for (UInt32 c = 0; c < channels; c++)
                        out[c][given + i] = next[i * channels + c];
                next += n * channels;
                left -= n;
                given += n;
            }
            used += given;
            return given;
        });
        if (!got)
            break;
        for (CMItemCount i = 0; i < got; i++)
            for (UInt32 c = 0; c < channels; c++)
                frames[(done + i) * channels + c] = split[c][i];
        done += got;
    }
    return done;
}

- (void)dealloc
{
    [self _finchLetGoOfTaps];
    if (_finchDescription)
        CFRelease(_finchDescription);
    if (_finchConverter)
        AudioConverterDispose(_finchConverter);
}

- (void)_finchStartWithReader:(AVAssetReader *)reader movie:(AVFMovie *)movie range:(CMTimeRange)range
{
    [super _finchStartWithReader:reader movie:movie range:range];
    const AudioStreamBasicDescription *source = NULL;
    for (AVAssetTrack *track in _finchAudioTracks) {
        const AudioStreamBasicDescription *format = AVFAudioFormatOfTrack(track);
        AudioStreamBasicDescription pcm = format ? AVFLinearPCMFormat(@{}, format->mSampleRate, format->mChannelsPerFrame) : (AudioStreamBasicDescription){0};
        AudioConverterRef decoder = NULL;
        if (format && AudioConverterNew(format, &pcm, &decoder) != noErr) {
            [reader _finchFailWithError:AVFError(AVErrorDecoderNotFound, nil)];
            return;
        }
        if (decoder)
            AudioConverterDispose(decoder);
        source = source ?: format;
    }
    if (!source)
        return;
    _finchFormat = AVFLinearPCMFormat(_finchAudioSettings ?: @{AVLinearPCMIsFloatKey : @YES}, source->mSampleRate, source->mChannelsPerFrame);
    _finchStart = range.start;
    _finchPosition = 0;
    _finchSounds = [NSMutableArray array];
    for (AVAssetTrack *track in _finchAudioTracks) {
        AVAudioTimePitchAlgorithm algorithm = _finchPitchAlgorithm;
        for (AVAudioMixInputParameters *p in _finchAudioMix.inputParameters)
            if (p.trackID == track.trackID && p.audioTimePitchAlgorithm)
                algorithm = p.audioTimePitchAlgorithm;
        [_finchSounds addObject:[[AVFAudioTimeline alloc] initWithSegments:AVFSegmentsOfTrack(track) range:range rate:_finchFormat.mSampleRate
                                                                  channels:_finchFormat.mChannelsPerFrame algorithm:algorithm]];
    }
    _finchMixed = [NSMutableData dataWithLength:8192 * 4 * _finchFormat.mChannelsPerFrame];
    _finchOne = [NSMutableData dataWithLength:_finchMixed.length];
    for (AVAssetTrack *track in _finchAudioTracks) {
        MTAudioProcessingTapRef tap = [self _finchTapOfTrack:track];
        if (tap)
            _MTFinchTapPrepare(tap, (__bridge void *)self, TAP_MOST, _finchFormat.mSampleRate, _finchFormat.mChannelsPerFrame);
    }
}

- (BOOL)_finchFill
{
    if (!_finchSounds.count)
        return NO;
    const UInt32 channels = _finchFormat.mChannelsPerFrame;
    int32_t rate = (int32_t)_finchFormat.mSampleRate;
    CMTime time = CMTimeMake(CMTimeConvertScale(_finchStart, rate, kCMTimeRoundingMethod_RoundHalfAwayFromZero).value + _finchPosition, rate);
    float *mixed = _finchMixed.mutableBytes, *one = _finchOne.mutableBytes;
    UInt32 most = 0;
    memset(mixed, 0, _finchMixed.length);
    for (NSUInteger i = 0; i < _finchSounds.count; i++) {
        /* (a track alone gives what it has where a gap starts) */
        MTAudioProcessingTapRef tap = [self _finchTapOfTrack:_finchAudioTracks[i]];
        UInt32 count = tap ? [self _finchRead:_finchSounds[i] through:tap into:one max:8192 at:time]
                           : [_finchSounds[i] read:one max:8192 stopsAtGaps:_finchSounds.count == 1];
        AVFAudioMixApply(_finchAudioMix, _finchAudioTracks[i].trackID, one, count, channels, rate, time);
        for (UInt32 k = 0; k < count * channels; k++)
            mixed[k] += one[k];
        most = MAX(most, count);
    }
    if (!most) {
        [self _finchLetGoOfTaps];
        return NO;
    }
    _finchPosition += most;
    CMSampleBufferRef buffer = AVFCreatePCMSampleBuffer(mixed, most, &_finchFormat, &_finchDescription, &_finchConverter, time);
    if (!buffer) {
        [[self _finchReader] _finchFailWithError:AVFError(AVErrorUnknown, nil)];
        return NO;
    }
    [self _finchQueueSampleBuffer:buffer];
    CFRelease(buffer);
    return YES;
}
@end
