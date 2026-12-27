/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-avexport-media-test: H.264 and compressed audio written by AVAssetWriter, and
 * compositions exported with presets, video compositions, audio mixes and time ranges, each
 * file read back: its tracks, when every frame is shown and which picture it is, and how
 * loud its sound is. Run against Apple's and Finch's to compare (tools/host-tests.sh).
 * What only an encoder decides (B-frames, sizes, media times) isn't printed.
 */
#import "avclips.h"
#include <dlfcn.h>

#define RANGE(a, b, c, d) CMTimeRangeMake(CMTimeMake(a, b), CMTimeMake(c, d))

static NSDictionary *
h264(int width, int height)
{
    return @{AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @(width), AVVideoHeightKey : @(height)};
}

static NSDictionary *
coded(UInt32 format, double rate, int channels)
{
    NSMutableDictionary *d = [@{AVFormatIDKey : @(format), AVSampleRateKey : @(rate), AVNumberOfChannelsKey : @(channels)} mutableCopy];
    if (format == kAudioFormatAppleLossless)
        d[AVEncoderBitDepthHintKey] = @16;
    return d;
}

/* Every picture of a track: when in milliseconds, and which (or only that it's not black). */
static BOOL which_picture = YES;
static void
print_pictures(AVAsset *asset, AVAssetTrack *track)
{
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
    AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:bgra()];
    [reader addOutput:output];
    [reader startReading];
    CMSampleBufferRef sample;
    int count = 0;
    while ((sample = [output copyNextSampleBuffer])) {
        CVPixelBufferRef buffer = CMSampleBufferGetImageBuffer(sample);
        if (buffer) {
            size_t x = (size_t)track.naturalSize.width / 2, y = (size_t)track.naturalSize.height / 2;
            int seen[3], picture = picture_at(buffer, x, y);
            printf("%s%.0f", count++ % 12 ? " " : count > 1 ? "\n  " : "  ", CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)) * 1000);
            color_at(buffer, x, y, seen);
            if (seen[0] + seen[1] + seen[2] < 60)
                printf(":black");
            else if (which_picture)
                printf(":%d", picture);
        }
        CFRelease(sample);
    }
    printf("\n  %d pictures, status %ld\n", count, (long)reader.status);
}

static void
print_file(AVAsset *asset)
{
    printf(" duration %.4f size %gx%g\n", CMTimeGetSeconds(asset.duration), asset.naturalSize.width, asset.naturalSize.height);
    for (AVAssetTrack *t in asset.tracks) {
        FourCharCode codec = CMFormatDescriptionGetMediaSubType((__bridge CMFormatDescriptionRef)t.formatDescriptions.firstObject);
        CGAffineTransform m = t.preferredTransform;
        printf(" track %d %s %c%c%c%c scale %d size %gx%g enabled %d transform %g %g %g %g %g %g\n", t.trackID, t.mediaType.UTF8String, codec >> 24,
               codec >> 16 & 255, codec >> 8 & 255, codec & 255, t.naturalTimeScale, t.naturalSize.width, t.naturalSize.height, t.enabled, m.a,
               m.b, m.c, m.d, m.tx, m.ty);
        for (AVAssetTrackSegment *s in t.segments)
            printf("  %s %.4f+%.4f\n", s.empty ? "empty" : "media", CMTimeGetSeconds(s.timeMapping.target.start),
                   CMTimeGetSeconds(s.timeMapping.target.duration));
        if ([t.mediaType isEqualToString:AVMediaTypeVideo]) {
            print_pictures(asset, t);
        } else {
            const AudioStreamBasicDescription *a =
                CMAudioFormatDescriptionGetStreamBasicDescription((__bridge CMFormatDescriptionRef)t.formatDescriptions.firstObject);
            printf("  %g Hz, %u channels", a->mSampleRate, a->mChannelsPerFrame);
            NSMutableData *sound = read_audio(asset, [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:t outputSettings:float_audio()],
                                       (int)a->mChannelsPerFrame, a->mSampleRate);
            /* (some decoders give a packet's tail past the track's end) */
            sound.length = MIN(sound.length, (NSUInteger)llround(CMTimeGetSeconds(t.timeRange.duration) * a->mSampleRate +
                                                                 CMTimeGetSeconds(t.timeRange.start) * a->mSampleRate) * 4 * a->mChannelsPerFrame);
            print_loudness(sound, (int)a->mChannelsPerFrame, a->mSampleRate, 0);
        }
    }
}

static void
export(const char *what, AVAsset *asset, NSString *preset, AVFileType type, AVVideoComposition *video, AVAudioMix *mix, CMTimeRange range)
{
    @autoreleasepool {
        NSURL *url = clip_url([type isEqualToString:AVFileTypeAppleM4A] ? @"out.m4a" : [type isEqualToString:AVFileTypeMPEG4] ? @"out.mp4" : @"out.mov");
        [NSFileManager.defaultManager removeItemAtURL:url error:nil];
        AVAssetExportSession *session = [AVAssetExportSession exportSessionWithAsset:asset presetName:preset];
        session.outputFileType = type;
        session.outputURL = url;
        session.videoComposition = video;
        session.audioMix = mix;
        if (CMTIMERANGE_IS_VALID(range))
            session.timeRange = range;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [session exportAsynchronouslyWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        printf("%s: status %ld error %ld\n", what, (long)session.status, (long)session.error.code);
        if (session.status == AVAssetExportSessionStatusCompleted)
            print_file([AVURLAsset assetWithURL:url]);
    }
}

/* Four bands of colour, stretched to twice the width: rows and columns must stay where they are. */
static void
bands(void)
{
    NSURL *url = clip_url(@"bands.mov");
    AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeQuickTimeMovie error:nil];
    AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:h264(320, 120)];
    AVAssetWriterInputPixelBufferAdaptor *adaptor =
        [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:input sourcePixelBufferAttributes:nil];
    [writer addInput:input];
    [writer startWriting];
    [writer startSessionAtSourceTime:kCMTimeZero];
    CVPixelBufferRef picture = NULL;
    CVPixelBufferCreate(NULL, 160, 120, kCVPixelFormatType_32BGRA, (__bridge CFDictionaryRef) @{(id)kCVPixelBufferIOSurfacePropertiesKey : @{}},
                        &picture);
    static const uint8_t colors[4][2][3] = {
        {{100, 200, 100}, {180, 90, 60}}, {{100, 150, 100}, {60, 90, 180}}, {{100, 100, 100}, {60, 180, 90}}, {{100, 50, 100}, {200, 200, 200}}
    };
    CVPixelBufferLockBaseAddress(picture, 0);
    uint8_t *base = CVPixelBufferGetBaseAddress(picture);
    for (int y = 0; y < 120; y++)
        for (int x = 0; x < 160; x++) {
            uint8_t *p = base + (size_t)y * CVPixelBufferGetBytesPerRow(picture) + x * 4;
            memcpy(p, colors[y / 30][x / 80], 3);
            p[3] = 255;
        }
    CVPixelBufferUnlockBaseAddress(picture, 0);
    while (!input.readyForMoreMediaData)
        usleep(1000);
    [adaptor appendPixelBuffer:picture withPresentationTime:kCMTimeZero];
    CVPixelBufferRelease(picture);
    [input markAsFinished];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    AVAsset *asset = [AVURLAsset assetWithURL:url];
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
    AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track_of(asset, AVMediaTypeVideo) outputSettings:bgra()];
    [reader addOutput:output];
    [reader startReading];
    CMSampleBufferRef sample = [output copyNextSampleBuffer];
    CVPixelBufferRef back = sample ? CMSampleBufferGetImageBuffer(sample) : NULL;
    printf("bands: %zux%zu", back ? CVPixelBufferGetWidth(back) : 0, back ? CVPixelBufferGetHeight(back) : 0);
    for (int i = 0; i < 8 && back; i++) {
        /* (untagged colours move, the same way everywhere; within ten of macOS's) */
        static const int expected[8][3] = {{103, 216, 109}, {176, 87, 62}, {102, 159, 104}, {63, 83, 172},
                                           {98, 101, 100}, {64, 197, 98}, {98, 41, 96}, {200, 200, 200}};
        int seen[3];
        color_at(back, i & 1 ? 240 : 80, (size_t)(i / 2) * 30 + 15, seen);
        printf(" %s", near_color(seen, expected[i], 12) ? "right" : "wrong");
    }
    printf("\n");
    if (sample)
        CFRelease(sample);
}

/* Media that starts late, or is cut by the session. */
static void
sessions(void)
{
    for (int k = 0; k < 3; k++) {
        NSURL *url = clip_url([NSString stringWithFormat:@"late%d.mov", k]);
        AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:url fileType:AVFileTypeQuickTimeMovie error:nil];
        AVAssetWriterInput *v = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:h264(160, 120)];
        AVAssetWriterInput *a = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio outputSettings:coded(kAudioFormatMPEG4AAC, 44100, 2)];
        AVAssetWriterInputPixelBufferAdaptor *adaptor = [AVAssetWriterInputPixelBufferAdaptor
            assetWriterInputPixelBufferAdaptorWithAssetWriterInput:v sourcePixelBufferAttributes:@{
                (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA), (id)kCVPixelBufferWidthKey : @160, (id)kCVPixelBufferHeightKey : @120
            }];
        [writer addInput:v];
        [writer addInput:a];
        [writer startWriting];
        [writer startSessionAtSourceTime:k == 1 ? CMTimeMake(3, 10) : kCMTimeZero];
        static const int times[] = {5, 6, 8, 12, 15};
        for (int i = 0; i < 5; i++) {
            while (!v.readyForMoreMediaData)
                usleep(1000);
            CVPixelBufferRef buffer = NULL;
            CVPixelBufferPoolRef pool = CVPixelBufferPoolRetain(adaptor.pixelBufferPool);
            CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &buffer);
            CVPixelBufferPoolRelease(pool);
            int color[3];
            drawn_color(i, color);
            draw_color(buffer, color);
            [adaptor appendPixelBuffer:buffer withPresentationTime:CMTimeMake(k == 1 ? times[i] - 4 : times[i], 10)];
            CVPixelBufferRelease(buffer);
        }
        [v markAsFinished];
        for (int i = 0; i < 2; i++) {
            while (!a.readyForMoreMediaData)
                usleep(1000);
            CMSampleBufferRef tone = copy_tone(8820 + i * 20000, 20000);
            [a appendSampleBuffer:tone];
            CFRelease(tone);
        }
        [a markAsFinished];
        [writer endSessionAtSourceTime:CMTimeMake(k == 1 ? 10 : k ? 11 : 17, 10)];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        printf("session %d: status %ld\n", k, (long)writer.status);
        print_file([AVURLAsset assetWithURL:url]);
    }
}

static void
settings(void)
{
    struct {
        AVMediaType type;
        NSDictionary *settings;
    } all[] = {
        {AVMediaTypeAudio, @{}},
        {AVMediaTypeAudio, @{AVFormatIDKey : @(kAudioFormatMPEG4AAC)}},
        {AVMediaTypeAudio, @{AVFormatIDKey : @(kAudioFormatMPEG4AAC), AVSampleRateKey : @44100}},
        {AVMediaTypeAudio, coded(kAudioFormatMPEG4AAC, 12345, 2)},
        {AVMediaTypeAudio, coded(kAudioFormatMPEG4AAC, 44100, 6)},
        {AVMediaTypeAudio, @{AVFormatIDKey : @(kAudioFormatAppleLossless), AVSampleRateKey : @44100, AVNumberOfChannelsKey : @2}},
        {AVMediaTypeAudio, @{AVFormatIDKey : @(kAudioFormatLinearPCM)}},
        {AVMediaTypeAudio, @{AVFormatIDKey : @(kAudioFormatLinearPCM), AVLinearPCMIsBigEndianKey : @NO, AVLinearPCMIsFloatKey : @NO}},
        {AVMediaTypeVideo, @{}},
        {AVMediaTypeVideo, @{AVVideoCodecKey : AVVideoCodecTypeH264}},
        {AVMediaTypeVideo, @{AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @160}},
        {AVMediaTypeVideo, h264(0, 120)},
        {AVMediaTypeVideo, @{AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @160, AVVideoHeightKey : @120, AVVideoScalingModeKey : @"x"}},
        {AVMediaTypeVideo, @{AVVideoCodecKey : AVVideoCodecTypeJPEG, AVVideoWidthKey : @160, AVVideoHeightKey : @120,
                             AVVideoCompressionPropertiesKey : @{AVVideoAverageBitRateKey : @1000}}},
        {AVMediaTypeVideo, @{AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @160, AVVideoHeightKey : @120,
                             AVVideoCompressionPropertiesKey : @{@"nonsense" : @1}}},
        {AVMediaTypeVideo, h264(160, 120)},
        {AVMediaTypeAudio, coded(kAudioFormatMPEG4AAC, 48000, 1)},
    };
    for (size_t i = 0; i < sizeof all / sizeof *all; i++) {
        @try {
            AVAssetWriterInput *input = [AVAssetWriterInput assetWriterInputWithMediaType:all[i].type outputSettings:all[i].settings];
            printf("settings %zu: %s\n", i, input ? "an input" : "nil");
        } @catch (NSException *e) {
            printf("settings %zu: %s: %s\n", i, e.name.UTF8String, e.reason.UTF8String);
        }
    }
    AVFileType types[] = {AVFileTypeQuickTimeMovie, AVFileTypeMPEG4, AVFileTypeAppleM4A, AVFileType3GPP};
    for (int i = 0; i < 4; i++) {
        AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:clip_url(@"never") fileType:types[i] error:nil];
        printf("%s can write: H.264 %d JPEG %d AAC %d lossless %d FLAC %d PCM %d, as they are %d\n", types[i].UTF8String,
               [writer canApplyOutputSettings:h264(160, 120) forMediaType:AVMediaTypeVideo],
               [writer canApplyOutputSettings:jpeg_video() forMediaType:AVMediaTypeVideo],
               [writer canApplyOutputSettings:coded(kAudioFormatMPEG4AAC, 44100, 2) forMediaType:AVMediaTypeAudio],
               [writer canApplyOutputSettings:coded(kAudioFormatAppleLossless, 44100, 2) forMediaType:AVMediaTypeAudio],
               [writer canApplyOutputSettings:coded(kAudioFormatFLAC, 44100, 2) forMediaType:AVMediaTypeAudio],
               [writer canApplyOutputSettings:pcm_audio() forMediaType:AVMediaTypeAudio],
               [writer canAddInput:[AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:nil]]);
    }
}

/* What a session says and refuses. */
static void
session_rules(AVAsset *clip)
{
    NSArray *mine = @[
        AVAssetExportPreset640x480, AVAssetExportPreset960x540, AVAssetExportPreset1280x720, AVAssetExportPreset1920x1080,
        AVAssetExportPreset3840x2160, AVAssetExportPresetAppleM4A, AVAssetExportPresetLowQuality, AVAssetExportPresetMediumQuality,
        AVAssetExportPresetHighestQuality, AVAssetExportPresetAppleM4VCellular, AVAssetExportPresetAppleM4ViPod, AVAssetExportPresetAppleM4V480pSD,
        AVAssetExportPresetAppleM4VAppleTV, AVAssetExportPresetAppleM4VWiFi, AVAssetExportPresetAppleM4V720pHD, AVAssetExportPresetAppleM4V1080pHD
    ];
    NSArray *all = [AVAssetExportSession allExportPresets], *fit = [AVAssetExportSession exportPresetsCompatibleWithAsset:clip];
    for (NSString *preset in mine) {
        AVAssetExportSession *s = [AVAssetExportSession exportSessionWithAsset:clip presetName:preset];
        printf("%s: listed %d fits %d mov %d mp4 %d m4v %d m4a %d wav %d\n", preset.UTF8String, [all containsObject:preset], [fit containsObject:preset],
               [s.supportedFileTypes containsObject:AVFileTypeQuickTimeMovie], [s.supportedFileTypes containsObject:AVFileTypeMPEG4],
               [s.supportedFileTypes containsObject:AVFileTypeAppleM4V], [s.supportedFileTypes containsObject:AVFileTypeAppleM4A], [s.supportedFileTypes containsObject:AVFileTypeWAVE]);
    }
    printf("passthrough listed %d, nonsense %s\n", [all containsObject:AVAssetExportPresetPassthrough],
           [AVAssetExportSession exportSessionWithAsset:clip presetName:@"nonsense"] ? "a session" : "nil");
    AVAssetExportSession *s = [AVAssetExportSession exportSessionWithAsset:clip presetName:AVAssetExportPreset640x480];
    printf("at first: type %s status %ld progress %g limit %lld from %s\n", s.outputFileType.UTF8String ?: "none", (long)s.status, s.progress,
           s.fileLengthLimit, time_text(s.timeRange.start));
#define TRY(what, ...)                                                               \
    @try {                                                                           \
        __VA_ARGS__;                                                                 \
        printf("%s: fine\n", what);                                                  \
    } @catch (NSException * e) {                                                     \
        printf("%s: %s: %s\n", what, e.name.UTF8String, e.reason.UTF8String);        \
    }
    TRY("a sound file", s.outputFileType = AVFileTypeWAVE);
    TRY("no URL", [s exportAsynchronouslyWithCompletionHandler:^{}]);
    TRY("no frame duration", s.videoComposition = [AVMutableVideoComposition videoComposition]);
    s.outputFileType = AVFileTypeQuickTimeMovie;
    s.outputURL = ((AVURLAsset *)clip).URL;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [s exportAsynchronouslyWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    printf("over a file: status %ld error %s %ld\n", (long)s.status, s.error.domain.UTF8String, (long)s.error.code);
    TRY("again", [s exportAsynchronouslyWithCompletionHandler:^{}]);
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info info;
        dladdr((__bridge const void *)AVAssetExportSession.class, &info);
        fprintf(stderr, "AVFoundation is %s\n", info.dli_fname);
        settings();
        AVAsset *x = make_clip(@"x.mov", AVFileTypeQuickTimeMovie, h264(160, 120), coded(kAudioFormatMPEG4AAC, 44100, 2), 24);
        learn_colors(x);
        print_file(x);
        AVAsset *y = make_clip(@"y.mp4", AVFileTypeMPEG4, h264(160, 120), coded(kAudioFormatAppleLossless, 44100, 2), 24);
        print_file(y);
        print_file(make_clip(@"z.mov", AVFileTypeQuickTimeMovie, nil, coded(kAudioFormatFLAC, 44100, 2), 15));
        print_file(make_clip(@"z.m4a", AVFileTypeAppleM4A, nil, coded(kAudioFormatMPEG4AAC, 22050, 1), 15));
        AVAsset *plain = make_clip(@"plain.mov", AVFileTypeQuickTimeMovie, jpeg_video(), pcm_audio(), 24);
        bands();
        sessions();
        session_rules(x);

        /* two pieces of a clip with a gap */
        AVMutableComposition *c = [AVMutableComposition composition];
        AVMutableCompositionTrack *v = [c addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
        AVMutableCompositionTrack *a = [c addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid];
        for (int i = 0; i < 2; i++) {
            CMTimeRange piece = i ? RANGE(2, 5, 3, 10) : RANGE(1, 10, 3, 10);
            [v insertTimeRange:piece ofTrack:track_of(x, AVMediaTypeVideo) atTime:CMTimeMake(i * 5, 10) error:nil];
            [a insertTimeRange:piece ofTrack:track_of(x, AVMediaTypeAudio) atTime:CMTimeMake(i * 5, 10) error:nil];
        }
        CMTimeRange whole = kCMTimeRangeInvalid;
        export("the clip as it is", x, AVAssetExportPresetPassthrough, AVFileTypeQuickTimeMovie, nil, nil, whole);
        export("part of it", x, AVAssetExportPresetPassthrough, AVFileTypeMPEG4, nil, nil, RANGE(1, 5, 2, 5));
        export("only its sound", x, AVAssetExportPresetPassthrough, AVFileTypeAppleM4A, nil, nil, whole);
        export("highest", x, AVAssetExportPresetHighestQuality, AVFileTypeQuickTimeMovie, nil, nil, whole);
        export("low", x, AVAssetExportPresetLowQuality, AVFileTypeQuickTimeMovie, nil, nil, whole);
        learn_colors(plain);
        export("encoded", plain, AVAssetExportPreset640x480, AVFileTypeMPEG4, nil, nil, whole);
        export("encoded in part", plain, AVAssetExportPresetMediumQuality, AVFileTypeQuickTimeMovie, nil, nil, RANGE(1, 5, 2, 5));
        learn_colors(x);
        export("M4A", plain, AVAssetExportPresetAppleM4A, AVFileTypeAppleM4A, nil, nil, whole);
        export("pieces as they are", c, AVAssetExportPresetPassthrough, AVFileTypeQuickTimeMovie, nil, nil, whole);
        export("pieces, highest", c, AVAssetExportPresetHighestQuality, AVFileTypeMPEG4, nil, nil, whole);
        export("pieces, M4A", c, AVAssetExportPresetAppleM4A, AVFileTypeAppleM4A, nil, nil, whole);

        /* the pieces turned */
        AVMutableComposition *turned = [c mutableCopy];
        ((AVMutableCompositionTrack *)track_of(turned, AVMediaTypeVideo)).preferredTransform = CGAffineTransformMake(0, 1, -1, 0, 120, 0);
        which_picture = NO; /* (Apple's turning changes the colours a little) */
        export("turned", turned, AVAssetExportPresetHighestQuality, AVFileTypeQuickTimeMovie, nil, nil, whole);
        which_picture = YES;
        export("turned, as it is", turned, AVAssetExportPresetPassthrough, AVFileTypeQuickTimeMovie, nil, nil, whole);

        /* one picture over another, and two sounds in a mix */
        c = [AVMutableComposition composition];
        v = [c addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
        AVMutableCompositionTrack *under = [c addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
        a = [c addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid];
        AVMutableCompositionTrack *b = [c addMutableTrackWithMediaType:AVMediaTypeAudio preferredTrackID:kCMPersistentTrackID_Invalid];
        [v insertTimeRange:RANGE(0, 1, 4, 5) ofTrack:track_of(x, AVMediaTypeVideo) atTime:kCMTimeZero error:nil];
        [under insertTimeRange:RANGE(0, 1, 4, 5) ofTrack:track_of(y, AVMediaTypeVideo) atTime:kCMTimeZero error:nil];
        [a insertTimeRange:RANGE(0, 1, 4, 5) ofTrack:track_of(x, AVMediaTypeAudio) atTime:kCMTimeZero error:nil];
        [b insertTimeRange:RANGE(0, 1, 2, 5) ofTrack:track_of(x, AVMediaTypeAudio) atTime:kCMTimeZero error:nil];
        AVMutableVideoComposition *video = [AVMutableVideoComposition videoComposition];
        video.renderSize = CGSizeMake(320, 240);
        video.frameDuration = CMTimeMake(1, 10);
        AVMutableVideoCompositionInstruction *first = [AVMutableVideoCompositionInstruction videoCompositionInstruction];
        first.timeRange = RANGE(0, 1, 4, 5);
        AVMutableVideoCompositionLayerInstruction *top = [AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:v];
        [top setTransform:CGAffineTransformMakeScale(2, 2) atTime:kCMTimeZero];
        [top setOpacity:0 atTime:CMTimeMake(2, 5)];
        AVMutableVideoCompositionLayerInstruction *below =
            [AVMutableVideoCompositionLayerInstruction videoCompositionLayerInstructionWithAssetTrack:under];
        [below setTransform:CGAffineTransformMakeTranslation(100, 80) atTime:kCMTimeZero];
        first.layerInstructions = @[ top, below ];
        video.instructions = @[ first ];
        AVMutableAudioMix *mix = [AVMutableAudioMix audioMix];
        AVMutableAudioMixInputParameters *quiet = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:a];
        [quiet setVolume:0.6f atTime:kCMTimeZero];
        [quiet setVolumeRampFromStartVolume:0.6f toEndVolume:0.1f timeRange:RANGE(1, 2, 3, 10)];
        AVMutableAudioMixInputParameters *other = [AVMutableAudioMixInputParameters audioMixInputParametersWithTrack:b];
        [other setVolume:0.9f atTime:kCMTimeZero];
        mix.inputParameters = @[ quiet, other ];
        export("composed and mixed", c, AVAssetExportPresetHighestQuality, AVFileTypeMPEG4, video, mix, whole);
        export("composed, tracks apart", c, AVAssetExportPreset640x480, AVFileTypeQuickTimeMovie, video, nil, whole);
        export("mixed, M4A", c, AVAssetExportPresetAppleM4A, AVFileTypeAppleM4A, nil, mix, whole);

        /* faster, and pieces of different formats */
        c = [AVMutableComposition composition];
        v = [c addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
        [v insertTimeRange:RANGE(0, 1, 4, 5) ofTrack:track_of(x, AVMediaTypeVideo) atTime:kCMTimeZero error:nil];
        [v scaleTimeRange:RANGE(0, 1, 4, 5) toDuration:CMTimeMake(2, 5)];
        export("twice as fast", c, AVAssetExportPresetPassthrough, AVFileTypeQuickTimeMovie, nil, nil, whole);
        AVAsset *wide = make_clip(@"wide.mov", AVFileTypeQuickTimeMovie, h264(240, 180), nil, 24);
        [v insertTimeRange:RANGE(0, 1, 2, 5) ofTrack:track_of(wide, AVMediaTypeVideo) atTime:CMTimeMake(2, 5) error:nil];
        export("two formats", c, AVAssetExportPresetPassthrough, AVFileTypeQuickTimeMovie, nil, nil, whole);
        export("two formats, encoded", c, AVAssetExportPresetHighestQuality, AVFileTypeQuickTimeMovie, nil, nil, whole);
        /* half as fast (15 pictures a second), then at most ten a second */
        AVMutableComposition *slow = [AVMutableComposition composition];
        v = [slow addMutableTrackWithMediaType:AVMediaTypeVideo preferredTrackID:kCMPersistentTrackID_Invalid];
        [v insertTimeRange:RANGE(0, 1, 4, 5) ofTrack:track_of(x, AVMediaTypeVideo) atTime:kCMTimeZero error:nil];
        [v scaleTimeRange:RANGE(0, 1, 4, 5) toDuration:CMTimeMake(8, 5)];
        export("ten pictures a second", slow, AVAssetExportPresetAppleM4VCellular, AVFileTypeAppleM4V, nil, nil, whole);
        export("nothing", [AVMutableComposition composition], AVAssetExportPresetHighestQuality, AVFileTypeQuickTimeMovie, nil, nil, whole);
        remove_clips();
    }
    return 0;
}
