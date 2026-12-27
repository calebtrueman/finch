/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Clips for the AVFoundation tests, made with AVAssetWriter from pictures and tones the
 * test draws: 160x120 at 30 a second, the picture's number in its colour, and a tone on
 * two channels at 44.1 kHz. And what the tests read back from any asset: which picture a
 * frame is, how loud samples are, and what tracks and segments there are.
 */
#import <AVFoundation/AVFoundation.h>
#include <math.h>

static const char *
time_text(CMTime t)
{
    static char text[16][64];
    static int at;
    char *b = text[at++ & 15];
    if (!CMTIME_IS_VALID(t))
        return "invalid";
    if (!CMTIME_IS_NUMERIC(t))
        return "not a number";
    snprintf(b, 64, "%lld/%d", t.value, t.timescale);
    return b;
}

static NSURL *
clip_url(NSString *name)
{
    static NSString *directory;
    if (!directory) {
        directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-avclips-%d", getpid()]];
        [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:nil];
    }
    return [NSURL fileURLWithPath:[directory stringByAppendingPathComponent:name]];
}

static void
remove_clips(void)
{
    [NSFileManager.defaultManager removeItemAtURL:clip_url(@"").URLByStandardizingPath error:nil];
}

/* Picture i's colour as it's drawn, blue first; pictures up to 24 are told apart by it. */
static void
drawn_color(int i, int bgr[3])
{
    bgr[0] = 30 + i * 8;
    bgr[1] = 220 - i * 6;
    bgr[2] = 110;
}

/* And as it comes back from a clip, whose encoder can move colours a little (learn_colors). */
static int learned[24][3];
static int learned_count;

static void
picture_color(int i, int bgr[3])
{
    if (i < learned_count)
        memcpy(bgr, learned[i], sizeof learned[i]);
    else
        drawn_color(i, bgr);
}

static void
draw_color(CVPixelBufferRef buffer, const int color[3])
{
    CVPixelBufferLockBaseAddress(buffer, 0);
    uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
    size_t row = CVPixelBufferGetBytesPerRow(buffer);
    for (size_t y = 0; y < CVPixelBufferGetHeight(buffer); y++)
        for (size_t x = 0; x < CVPixelBufferGetWidth(buffer); x++) {
            uint8_t *p = base + y * row + x * 4;
            p[0] = (uint8_t)color[0], p[1] = (uint8_t)color[1], p[2] = (uint8_t)color[2], p[3] = 255;
        }
    CVPixelBufferUnlockBaseAddress(buffer, 0);
}

/* The mean colour of the 8x8 pixels around a point (from the top left). */
static BOOL
color_at(CVPixelBufferRef buffer, size_t x, size_t y, int bgr[3])
{
    if (CVPixelBufferGetPixelFormatType(buffer) != kCVPixelFormatType_32BGRA)
        return NO;
    CVPixelBufferLockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    const uint8_t *base = CVPixelBufferGetBaseAddress(buffer);
    size_t row = CVPixelBufferGetBytesPerRow(buffer), width = CVPixelBufferGetWidth(buffer), height = CVPixelBufferGetHeight(buffer);
    int sum[3] = {0, 0, 0}, n = 0;
    for (size_t j = y < 4 ? 0 : y - 4; j < y + 4 && j < height; j++)
        for (size_t i = x < 4 ? 0 : x - 4; i < x + 4 && i < width; i++, n++)
            for (int c = 0; c < 3; c++)
                sum[c] += base[j * row + i * 4 + (size_t)c];
    CVPixelBufferUnlockBaseAddress(buffer, kCVPixelBufferLock_ReadOnly);
    for (int c = 0; c < 3; c++)
        bgr[c] = n ? sum[c] / n : -1;
    return YES;
}

static BOOL
near_color(const int a[3], const int b[3], int off)
{
    return abs(a[0] - b[0]) <= off && abs(a[1] - b[1]) <= off && abs(a[2] - b[2]) <= off;
}

/* The picture that is at a point, -1 when it's none. */
static int
picture_at(CVPixelBufferRef buffer, size_t x, size_t y)
{
    int seen[3], best = -1, least = 24;
    if (!color_at(buffer, x, y, seen))
        return -1;
    for (int i = 0; i < 24; i++) {
        int color[3];
        picture_color(i, color);
        int off = abs(seen[0] - color[0]) + abs(seen[1] - color[1]) + abs(seen[2] - color[2]);
        if (off < least)
            least = off, best = i;
    }
    return best;
}

/* The tone, from frame at on: 0.3 loud on the left, the octave on the right. */
static CMSampleBufferRef
copy_tone(int64_t at, int frames)
{
    AudioStreamBasicDescription a = {44100, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, 8, 1, 8, 2, 32, 0};
    CMAudioFormatDescriptionRef format = NULL;
    CMBlockBufferRef block = NULL;
    CMSampleBufferRef buffer = NULL;
    size_t size = (size_t)frames * 8;
    char *bytes = NULL;
    CMAudioFormatDescriptionCreate(NULL, &a, 0, NULL, 0, NULL, NULL, &format);
    CMBlockBufferCreateWithMemoryBlock(NULL, NULL, size, NULL, NULL, 0, size, kCMBlockBufferAssureMemoryNowFlag, &block);
    CMBlockBufferGetDataPointer(block, 0, NULL, NULL, &bytes);
    float *f = (float *)bytes;
    for (int i = 0; i < frames; i++) {
        f[i * 2] = 0.3f * sinf((float)((at + i) % 88200) * 0.05f);
        f[i * 2 + 1] = 0.3f * sinf((float)((at + i) % 88200) * 0.1f);
    }
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, block, format, frames, CMTimeMake(at, 44100), NULL, &buffer);
    CFRelease(block);
    CFRelease(format);
    return buffer;
}

static NSDictionary *
bgra(void)
{
    return @{(id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA)};
}

static NSDictionary *
float_audio(void)
{
    return @{AVFormatIDKey : @(kAudioFormatLinearPCM), AVLinearPCMIsFloatKey : @YES, AVLinearPCMBitDepthKey : @32,
             AVLinearPCMIsNonInterleaved : @NO, AVLinearPCMIsBigEndianKey : @NO};
}

static NSDictionary *
jpeg_video(void)
{
    return @{AVVideoCodecKey : AVVideoCodecTypeJPEG, AVVideoWidthKey : @160, AVVideoHeightKey : @120,
             AVVideoCompressionPropertiesKey : @{AVVideoQualityKey : @0.95}};
}

static NSDictionary *
pcm_audio(void)
{
    return @{AVFormatIDKey : @(kAudioFormatLinearPCM), AVSampleRateKey : @44100, AVNumberOfChannelsKey : @2, AVLinearPCMBitDepthKey : @16,
             AVLinearPCMIsFloatKey : @NO, AVLinearPCMIsBigEndianKey : @NO, AVLinearPCMIsNonInterleaved : @NO};
}

/* A clip of so many pictures and as much tone; either's settings can be nil for none. */
static AVURLAsset *
make_clip(NSString *name, AVFileType type, NSDictionary *video, NSDictionary *audio, int pictures)
{
    NSURL *url = clip_url(name);
    NSError *error = nil;
    [NSFileManager.defaultManager removeItemAtURL:url error:nil];
    AVAssetWriter *writer = [AVAssetWriter assetWriterWithURL:url fileType:type error:&error];
    AVAssetWriterInput *v = video ? [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeVideo outputSettings:video] : nil;
    AVAssetWriterInput *a = audio ? [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio outputSettings:audio] : nil;
    AVAssetWriterInputPixelBufferAdaptor *adaptor = nil;
    if (v) {
        adaptor = [AVAssetWriterInputPixelBufferAdaptor assetWriterInputPixelBufferAdaptorWithAssetWriterInput:v
                                                                                    sourcePixelBufferAttributes:@{
            (id)kCVPixelBufferPixelFormatTypeKey : @(kCVPixelFormatType_32BGRA), (id)kCVPixelBufferWidthKey : video[AVVideoWidthKey],
            (id)kCVPixelBufferHeightKey : video[AVVideoHeightKey]
        }];
        if ([writer canAddInput:v])
            [writer addInput:v];
        else
            printf("%s: can't add the video\n", name.UTF8String);
    }
    if (a) {
        if ([writer canAddInput:a])
            [writer addInput:a];
        else
            printf("%s: can't add the audio\n", name.UTF8String);
    }
    if (![writer startWriting]) {
        printf("%s: not started, %ld\n", name.UTF8String, (long)writer.error.code);
        return nil;
    }
    [writer startSessionAtSourceTime:kCMTimeZero];
    int picture = 0;
    int64_t frame = 0, frames = (int64_t)pictures * 1470;
    while (writer.status == AVAssetWriterStatusWriting && ((v && picture < pictures) || (a && frame < frames))) {
        BOOL waited = YES;
        if (v && picture < pictures && v.readyForMoreMediaData) {
            CVPixelBufferRef buffer = NULL;
            /* (held: macOS's writer may change it meanwhile) */
            CVPixelBufferPoolRef pool = CVPixelBufferPoolRetain(adaptor.pixelBufferPool);
            CVPixelBufferPoolCreatePixelBuffer(NULL, pool, &buffer);
            CVPixelBufferPoolRelease(pool);
            int color[3];
            drawn_color(picture, color);
            draw_color(buffer, color);
            [adaptor appendPixelBuffer:buffer withPresentationTime:CMTimeMake(picture, 30)];
            CVPixelBufferRelease(buffer);
            if (++picture == pictures)
                [v markAsFinished];
            waited = NO;
        }
        if (a && frame < frames && a.readyForMoreMediaData) {
            int n = (int)MIN(4096, frames - frame);
            CMSampleBufferRef tone = copy_tone(frame, n);
            [a appendSampleBuffer:tone];
            CFRelease(tone);
            if ((frame += n) == frames)
                [a markAsFinished];
            waited = NO;
        }
        if (waited)
            usleep(1000);
    }
    [writer endSessionAtSourceTime:CMTimeMake(pictures, 30)];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [writer finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    if (writer.status != AVAssetWriterStatusCompleted) {
        printf("%s: status %ld error %ld\n", name.UTF8String, (long)writer.status, (long)writer.error.code);
        return nil;
    }
    return [AVURLAsset assetWithURL:url];
}

static AVAssetTrack *
track_of(AVAsset *asset, AVMediaType type)
{
    return [asset tracksWithMediaType:type].firstObject;
}

/* The colours a clip's pictures come back with. */
static void
learn_colors(AVAsset *clip)
{
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:clip error:nil];
    AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track_of(clip, AVMediaTypeVideo) outputSettings:bgra()];
    [reader addOutput:output];
    [reader startReading];
    CMSampleBufferRef sample;
    int count = 0, worst = 0;
    learned_count = 0;
    while ((sample = [output copyNextSampleBuffer])) {
        CVPixelBufferRef buffer = CMSampleBufferGetImageBuffer(sample);
        if (buffer && count < 24 && color_at(buffer, 80, 60, learned[count])) {
            int drawn[3];
            drawn_color(count, drawn);
            for (int c = 0; c < 3; c++)
                worst = MAX(worst, abs(learned[count][c] - drawn[c]));
            count++;
        }
        CFRelease(sample);
    }
    learned_count = count;
    printf("%d pictures, their colours %s\n", count, worst <= 30 ? "kept" : "changed");
}

static void
print_tracks(AVAsset *asset)
{
    printf("duration %s size %gx%g\n", time_text(asset.duration), asset.naturalSize.width, asset.naturalSize.height);
    for (AVAssetTrack *t in asset.tracks) {
        FourCharCode codec = t.formatDescriptions.count ? CMFormatDescriptionGetMediaSubType((__bridge CMFormatDescriptionRef)t.formatDescriptions.firstObject) : 0;
        printf(" track %d %s %c%c%c%c scale %d range %s+%s rate %.3f least %s size %gx%g enabled %d reorder %d data %d\n", t.trackID,
               t.mediaType.UTF8String, codec ? codec >> 24 : '-', codec ? codec >> 16 & 255 : '-', codec ? codec >> 8 & 255 : '-',
               codec ? codec & 255 : '-', t.naturalTimeScale, time_text(t.timeRange.start), time_text(t.timeRange.duration),
               t.nominalFrameRate, time_text(t.minFrameDuration), t.naturalSize.width, t.naturalSize.height, t.enabled,
               t.requiresFrameReordering, t.totalSampleDataLength > 0);
        for (AVAssetTrackSegment *s in t.segments)
            if (s.empty)
                printf("  empty -> %s+%s\n", time_text(s.timeMapping.target.start), time_text(s.timeMapping.target.duration));
            else
                printf("  %s+%s -> %s+%s\n", time_text(s.timeMapping.source.start), time_text(s.timeMapping.source.duration),
                       time_text(s.timeMapping.target.start), time_text(s.timeMapping.target.duration));
    }
}

/* Every frame of an output: when, for how long, and which picture is at a point. */
static void
print_frames(AVAsset *asset, AVAssetReaderOutput *output, CMTimeRange range, size_t x, size_t y)
{
    NSError *error = nil;
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:&error];
    if (!reader || ![reader canAddOutput:output]) {
        printf(" can't read: %ld\n", (long)error.code);
        return;
    }
    [reader addOutput:output];
    if (CMTIMERANGE_IS_VALID(range))
        reader.timeRange = range;
    if (![reader startReading]) {
        printf(" not started: %s %ld\n", reader.error.domain.UTF8String, (long)reader.error.code);
        return;
    }
    CMSampleBufferRef sample;
    int count = 0;
    while ((sample = [output copyNextSampleBuffer])) {
        CVPixelBufferRef buffer = CMSampleBufferGetImageBuffer(sample);
        if (buffer)
            printf("%s%s:%d", count++ % 8 ? "  " : count > 1 ? "\n " : " ", time_text(CMSampleBufferGetOutputPresentationTimeStamp(sample)),
                   picture_at(buffer, x, y));
        CFRelease(sample);
    }
    printf("\n %d frames, status %ld error %s %ld\n", count, (long)reader.status, reader.error ? reader.error.domain.UTF8String : "-",
           (long)reader.error.code);
}

/* All of an output's audio as interleaved floats on a timeline from 0. */
static NSMutableData *
read_audio(AVAsset *asset, AVAssetReaderOutput *output, int channels, double rate)
{
    NSMutableData *all = [NSMutableData data];
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:nil];
    if (![reader canAddOutput:output])
        return nil;
    [reader addOutput:output];
    if (![reader startReading])
        return nil;
    CMSampleBufferRef sample;
    while ((sample = [output copyNextSampleBuffer])) {
        CMBlockBufferRef block = CMSampleBufferGetDataBuffer(sample);
        size_t size = block ? CMBlockBufferGetDataLength(block) : 0;
        size_t at = (size_t)llround(CMTimeGetSeconds(CMSampleBufferGetPresentationTimeStamp(sample)) * rate) * 4 * (size_t)channels;
        if (size) {
            if (all.length < at + size)
                all.length = at + size;
            CMBlockBufferCopyDataBytes(block, 0, size, (char *)all.mutableBytes + at);
        }
        CFRelease(sample);
    }
    return reader.status == AVAssetReaderStatusCompleted ? all : nil;
}

/* How loud a channel is in each tenth of a second, away from the edges, to a twentieth. */
static void
print_loudness(NSData *audio, int channels, double rate, int channel)
{
    const float *f = audio.bytes;
    size_t frames = audio.length / 4 / (size_t)channels, step = (size_t)(rate / 10);
    printf(" %.2f s, loud:", frames / rate);
    for (size_t at = 0; at + step <= frames; at += step) {
        double sum = 0;
        for (size_t i = at + step / 4; i < at + step * 3 / 4; i++)
            sum += f[i * (size_t)channels + (size_t)channel] * f[i * (size_t)channels + (size_t)channel];
        printf(" %.2f", round(sqrt(sum / (step / 2) * 2) * 20) / 20);
    }
    printf("\n");
}
