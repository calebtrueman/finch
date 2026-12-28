/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Recording a stream into a movie: its frames as H.264 and its sound as AAC, through
 * AVAssetWriter. The movie starts at the first frame; a frame lasts until the next one, and
 * the last until the recording ends (when it's removed, the stream stops, or the stream's
 * configuration changes). Everything here runs on the stream's queue; the delegate hears on
 * ScreenCaptureKit's.
 */
#import "SCInternal.h"
#import <AVFoundation/AVFoundation.h>

@implementation SCRecordingOutputConfiguration {
    NSURL *_url;
    AVVideoCodecType _codec;
    AVFileType _fileType;
}

- (instancetype)init
{
    if ((self = [super init])) {
        _codec = [@"avc1" copy];
        _fileType = [@"public.mpeg-4" copy];
    }
    return self;
}

- (void)dealloc
{
    [_url release];
    [_codec release];
    [_fileType release];
    [super dealloc];
}

- (NSURL *)outputURL { return _url; }
- (void)setOutputURL:(NSURL *)url
{
    [_url autorelease];
    _url = [url copy];
}
- (AVVideoCodecType)videoCodecType { return _codec; }
- (void)setVideoCodecType:(AVVideoCodecType)codec
{
    [_codec autorelease];
    _codec = [codec copy];
}
- (AVFileType)outputFileType { return _fileType; }
- (void)setOutputFileType:(AVFileType)type
{
    [_fileType autorelease];
    _fileType = [type copy];
}
/* (macOS has HEVC too; Finch has no encoder for it) */
- (NSArray<AVVideoCodecType> *)availableVideoCodecTypes { return @[ @"avc1" ]; }
- (NSArray<AVFileType> *)availableOutputFileTypes { return @[ @"public.mpeg-4", @"com.apple.quicktime-movie" ]; }

@end

@implementation SCRecordingOutput {
    SCRecordingOutputConfiguration *_config;
    id<SCRecordingOutputDelegate> _delegate; /* not retained */
    AVAssetWriter *_writer;
    AVAssetWriterInput *_video, *_audio;
    CMTime _start, _reached, _shown; /* _shown: when the last picture came */
    BOOL _began, _ended;
}

- (instancetype)initWithConfiguration:(SCRecordingOutputConfiguration *)configuration delegate:(id<SCRecordingOutputDelegate>)delegate
{
    if ((self = [super init])) {
        _config = [configuration retain];
        _delegate = delegate;
        _start = _reached = _shown = kCMTimeInvalid;
    }
    return self;
}

- (void)dealloc
{
    [_config release];
    [_writer release];
    [_video release];
    [_audio release];
    [super dealloc];
}

- (CMTime)recordedDuration
{
    @synchronized(self) {
        return CMTIME_IS_VALID(_start) ? CMTimeSubtract(_reached, _start) : kCMTimeZero;
    }
}

- (NSInteger)recordedFileSize
{
    @synchronized(self) {
        if (!_began)
            return 0;
    }
    return (NSInteger)[[NSFileManager.defaultManager attributesOfItemAtPath:_config.outputURL.path error:nil] fileSize];
}

- (void)_finchTell:(SEL)what error:(NSError *)error
{
    id<SCRecordingOutputDelegate> delegate = _delegate;
    if (![delegate respondsToSelector:what])
        return;
    dispatch_async(SCFinchQueue(), ^{
        if (error)
            [delegate recordingOutput:self didFailWithError:error];
        else if (what == @selector(recordingOutputDidStartRecording:))
            [delegate recordingOutputDidStartRecording:self];
        else
            [delegate recordingOutputDidFinishRecording:self];
    });
}

- (void)_finchFail:(NSError *)error
{
    _ended = YES;
    [_writer cancelWriting];
    [self _finchTell:@selector(recordingOutput:didFailWithError:)
               error:error ?: SCFinchError(SCStreamErrorInternalError, @"The recording could not be written")];
}

- (NSError *)_finchErrorFor:(SCStreamConfiguration *)c
{
    if (!_config.outputURL)
        return SCFinchError(SCStreamErrorInvalidParameter, @"The recording output has no URL");
    if (![_config.availableVideoCodecTypes containsObject:_config.videoCodecType])
        return SCFinchError(SCStreamErrorInvalidParameter, @"There is no encoder for the recording's video codec");
    if (![_config.availableOutputFileTypes containsObject:_config.outputFileType])
        return SCFinchError(SCStreamErrorInvalidParameter, @"The recording's file type is not one that can be written");
    if (c.captureDynamicRange != SCCaptureDynamicRangeSDR)
        return SCFinchError(SCStreamErrorInvalidParameter, @"A stream with a high dynamic range can't be recorded");
    return nil;
}

- (BOOL)_finchBeginAt:(CMTime)time with:(SCStreamConfiguration *)c
{
    NSError *error = nil;
    _writer = [[AVAssetWriter alloc] initWithURL:_config.outputURL fileType:_config.outputFileType error:&error];
    if (!_writer) {
        [self _finchFail:error];
        return NO;
    }
    /* (H.264 has even sizes) */
    _video = [[AVAssetWriterInput alloc] initWithMediaType:AVMediaTypeVideo outputSettings:@{
        AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @(MAX(2, c.width & ~(size_t)1)), AVVideoHeightKey : @(MAX(2, c.height & ~(size_t)1))
    }];
    _video.expectsMediaDataInRealTime = YES;
    [_writer addInput:_video];
    if (c.capturesAudio) {
        _audio = [[AVAssetWriterInput alloc] initWithMediaType:AVMediaTypeAudio outputSettings:@{
            AVFormatIDKey : @(kAudioFormatMPEG4AAC), AVSampleRateKey : @(c.sampleRate), AVNumberOfChannelsKey : @(c.channelCount)
        }];
        _audio.expectsMediaDataInRealTime = YES;
        [_writer addInput:_audio];
    }
    if (![_writer startWriting]) {
        [self _finchFail:_writer.error];
        return NO;
    }
    [_writer startSessionAtSourceTime:time];
    @synchronized(self) {
        _start = _reached = time;
        _began = YES;
    }
    [self _finchTell:@selector(recordingOutputDidStartRecording:) error:nil];
    return YES;
}

- (void)_finchAppend:(CMSampleBufferRef)sample ofType:(SCStreamOutputType)type with:(SCStreamConfiguration *)c
{
    if (_ended)
        return;
    CMTime time = CMSampleBufferGetPresentationTimeStamp(sample);
    if (!_began && (type != SCStreamOutputTypeScreen || ![self _finchBeginAt:time with:c]))
        return;
    AVAssetWriterInput *input = type == SCStreamOutputTypeScreen ? _video : type == SCStreamOutputTypeAudio ? _audio : nil;
    if (!input)
        return;
    /* (nothing is left out: what comes meanwhile waits on the stream's queue) */
    while (!input.readyForMoreMediaData && _writer.status == AVAssetWriterStatusWriting)
        usleep(1000);
    if (![input appendSampleBuffer:sample]) {
        [self _finchFail:_writer.error];
        return;
    }
    if (type == SCStreamOutputTypeScreen)
        _shown = time;
    CMTime end = type == SCStreamOutputTypeAudio ? CMTimeAdd(time, CMSampleBufferGetDuration(sample)) : time;
    @synchronized(self) {
        _reached = CMTimeMaximum(_reached, end);
    }
}

- (void)_finchEndAt:(CMTime)time
{
    if (_ended)
        return;
    if (!_began) {
        [self _finchFail:SCFinchError(SCStreamErrorNoCaptureSource, @"Nothing was captured to record")];
        return;
    }
    _ended = YES;
    [_video markAsFinished];
    [_audio markAsFinished];
    @synchronized(self) {
        _reached = CMTimeMaximum(_shown, time); /* (sound comes in pieces, the last of which may go on) */
    }
    [_writer endSessionAtSourceTime:_reached];
    [_writer finishWritingWithCompletionHandler:^{
        if (_writer.status == AVAssetWriterStatusCompleted)
            [self _finchTell:@selector(recordingOutputDidFinishRecording:) error:nil];
        else
            [self _finchTell:@selector(recordingOutput:didFailWithError:)
                       error:_writer.error ?: SCFinchError(SCStreamErrorInternalError, @"The recording could not be written")];
    }];
}

@end
