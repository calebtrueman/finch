/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Audio tracks mixed: each rendered in its own time (AVFTimeline.m) as float frames, with the
 * AVAudioMix's volumes and ramps, added up and given in the linear PCM asked for, 8192 frames
 * a buffer (float at the first track's rate when nothing is asked for).
 */
#import "AVFTimeline.h"
#import <AVFoundation/AVAssetReaderOutput.h>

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

- (void)dealloc
{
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
        UInt32 count = [_finchSounds[i] read:one max:8192 stopsAtGaps:_finchSounds.count == 1];
        AVFAudioMixApply(_finchAudioMix, _finchAudioTracks[i].trackID, one, count, channels, rate, time);
        for (UInt32 k = 0; k < count * channels; k++)
            mixed[k] += one[k];
        most = MAX(most, count);
    }
    if (!most)
        return NO;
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
