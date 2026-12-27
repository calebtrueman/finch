/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * An AVPlayer's sound: the item's audio tracks, mixed as its audio mix says by an asset reader,
 * into an audio queue started at the host time the player's clock counts from.
 */
#import "AVFPlayerSound.h"
#import <AudioToolbox/AudioToolbox.h>
#import <CoreAudio/CoreAudio.h>

#define SOUND_RATE 48000.0
#define SOUND_FRAMES 4800

BOOL
AVFHasSoundDevice(NSString *uid)
{
    CFStringRef name = (__bridge CFStringRef)uid;
    AudioObjectPropertyAddress a = {uid ? kAudioHardwarePropertyTranslateUIDToDevice : kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
    AudioObjectID device = kAudioObjectUnknown;
    UInt32 size = sizeof device;
    return !AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, uid ? sizeof name : 0, uid ? &name : NULL, &size, &device) &&
        device != kAudioObjectUnknown;
}

@implementation AVFPlayerSound {
    AVAssetReader *_reader;
    AVAssetReaderOutput *_output;
    AudioQueueRef _queue;
    dispatch_queue_t _feeding;
    CMSampleBufferRef _sample; /* being taken from, and how far */
    size_t _taken;
    BOOL _ended;
}

- (instancetype)initWithAsset:(AVAsset *)asset tracks:(NSArray<AVAssetTrack *> *)tracks mix:(AVAudioMix *)mix
                         from:(CMTime)time rate:(float)rate device:(NSString *)uid
{
    if (!(self = [super init]) || !tracks.count || rate < 0.5f || rate > 2)
        return nil;
    _tracks = [tracks copy];
    _mix = mix;
    _feeding = dispatch_queue_create("org.finch.avplayer.sound", dispatch_queue_attr_make_with_qos_class(
        DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    AudioStreamBasicDescription f = {SOUND_RATE, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 8, 1, 8, 2, 32, 0};
    __weak AVFPlayerSound *weakSelf = self;
    if (AudioQueueNewOutputWithDispatchQueue(&_queue, &f, 0, _feeding, ^(AudioQueueRef queue, AudioQueueBufferRef b) {
            [weakSelf _feed:b];
        }))
        return nil;
    CFStringRef device = (__bridge CFStringRef)uid;
    UInt32 size = 0, on = 1;
    if (device)
        AudioQueueSetProperty(_queue, kAudioQueueProperty_CurrentDevice, &device, sizeof device);
    if (AudioQueueGetPropertySize(_queue, kAudioQueueProperty_CurrentDevice, &size)) /* (there is none) */
        return nil;
    if (rate != 1) {
        AudioQueueSetProperty(_queue, kAudioQueueProperty_EnableTimePitch, &on, sizeof on);
        AudioQueueSetParameter(_queue, kAudioQueueParam_PlayRate, rate);
    }
    _reader = [AVAssetReader assetReaderWithAsset:asset error:NULL];
    AVAssetReaderAudioMixOutput *output = [AVAssetReaderAudioMixOutput assetReaderAudioMixOutputWithAudioTracks:tracks
        audioSettings:@{AVFormatIDKey: @(kAudioFormatLinearPCM), AVSampleRateKey: @SOUND_RATE, AVNumberOfChannelsKey: @2,
            AVLinearPCMBitDepthKey: @32, AVLinearPCMIsFloatKey: @YES, AVLinearPCMIsBigEndianKey: @NO,
            AVLinearPCMIsNonInterleaved: @NO}];
    /* (the output takes no parameters for tracks it hasn't) */
    NSMutableArray *parameters = [NSMutableArray array];
    for (AVAudioMixInputParameters *p in mix.inputParameters)
        for (AVAssetTrack *t in tracks)
            if (t.trackID == p.trackID)
                [parameters addObject:p];
    if (parameters.count) {
        AVMutableAudioMix *ours = [AVMutableAudioMix audioMix];
        ours.inputParameters = parameters;
        output.audioMix = ours;
    }
    _output = output;
    if (!_reader || ![_reader canAddOutput:_output])
        return nil;
    [_reader addOutput:_output];
    _reader.timeRange = CMTimeRangeMake(time, kCMTimePositiveInfinity);
    if (![_reader startReading])
        return nil;
    for (int i = 0; i < 3 && !_ended; i++) {
        AudioQueueBufferRef b;
        if (AudioQueueAllocateBuffer(_queue, SOUND_FRAMES * 8, &b))
            return nil;
        [self _feed:b];
    }
    self.volume = 1;
    return self;
}

- (void)dealloc
{
    [self stop];
    if (_sample)
        CFRelease(_sample);
}

- (void)_feed:(AudioQueueBufferRef)b
{
    if (_ended)
        return;
    size_t room = b->mAudioDataBytesCapacity, done = 0;
    while (done < room) {
        @autoreleasepool {
            if (!_sample) {
                _taken = 0;
                if (!(_sample = [_output copyNextSampleBuffer]))
                    break;
            }
            CMBlockBufferRef block = CMSampleBufferGetDataBuffer(_sample);
            size_t have = block ? CMBlockBufferGetDataLength(block) : 0, n = have - _taken;
            if (n > room - done)
                n = room - done;
            if (n && CMBlockBufferCopyDataBytes(block, _taken, n, (char *)b->mAudioData + done))
                n = 0, _taken = have;
            done += n;
            _taken += n;
            if (_taken >= have) {
                CFRelease(_sample);
                _sample = NULL;
            }
        }
    }
    b->mAudioDataByteSize = (UInt32)done;
    if (done)
        AudioQueueEnqueueBuffer(_queue, b, 0, NULL);
    else {
        _ended = YES;
        AudioQueueStop(_queue, false);
    }
}

- (void)setVolume:(float)volume
{
    _volume = volume;
    AudioQueueSetParameter(_queue, kAudioQueueParam_Volume, volume);
}

- (void)startAtHostTime:(uint64_t)host
{
    AudioTimeStamp t = {.mHostTime = host, .mFlags = kAudioTimeStampHostTimeValid};
    AudioQueueStart(_queue, &t);
}

- (void)stop
{
    if (_queue)
        AudioQueueDispose(_queue, true);
    _queue = NULL;
}

@end
