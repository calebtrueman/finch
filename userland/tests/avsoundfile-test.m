/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-avsoundfile-test: sound files as assets (WAVE, AIFF, AIFC, CAF, NeXT/Sun, MP3, FLAC, ADTS and
 * MPEG-4 audio): what the asset, its track and its metadata say, its samples stored and decoded, the
 * formats High-Efficiency AAC is described with, and what files that aren't what they say they are give.
 * The PCM and IMA 4:1 files are written here, the rest are avsoundfile.h's and audiocodec-he.h's.
 * Not compared, as macOS counts them otherwise or differently each time: where in the file a stream's
 * packets are, an ADTS stream's bytes, and how decoded sound is cut into buffers.
 */
#import <AVFoundation/AVFoundation.h>
#include <arpa/inet.h>
#include <dlfcn.h>
#include "audiocodec-he.h"
#include "avsoundfile.h"

static NSString *folder;

static const char *
code(UInt32 c)
{
    static char b[8][8];
    static int k;
    char *p = b[k++ & 7];
    c = htonl(c);
    memcpy(p, &c, 4);
    p[4] = 0;
    return p;
}

static const char *
t(CMTime v)
{
    static char b[16][48];
    static int k;
    char *p = b[k++ & 15];
    if (!CMTIME_IS_NUMERIC(v))
        return CMTIME_IS_INVALID(v) ? "invalid" : CMTIME_IS_INDEFINITE(v) ? "indefinite" : "infinite";
    snprintf(p, 48, "%lld/%d", v.value, v.timescale);
    return p;
}

static NSURL *
place(NSString *name)
{
    return [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]];
}

static void
unpack(NSString *name, const short *from, size_t count)
{
    NSMutableData *d = NSMutableData.data;
    for (size_t i = 0; i < count; i++) {
        if (from[i] < 0) {
            [d increaseLengthBy:(NSUInteger)from[++i]];
            continue;
        }
        uint8_t byte = (uint8_t)from[i];
        [d appendBytes:&byte length:1];
    }
    [d writeToURL:place(name) atomically:NO];
}

static void
write_file(NSString *name, AudioFileTypeID type, UInt32 format, UInt32 flags, UInt32 bits, UInt32 channels, double rate)
{
    enum { Frames = 30000 };
    static SInt16 sound[Frames * 2];
    for (UInt32 i = 0; i < Frames * channels; i++)
        sound[i] = (SInt16)(9000 * sin(i * .04) + (i * 7919 % 97));
    AudioStreamBasicDescription a = {.mSampleRate = rate, .mFormatID = format, .mFormatFlags = flags, .mBitsPerChannel = bits, .mChannelsPerFrame = channels};
    a.mFramesPerPacket = format == kAudioFormatAppleIMA4 ? 64 : 1;
    a.mBytesPerPacket = format == kAudioFormatAppleIMA4 ? 34 * channels : channels * bits / 8;
    a.mBytesPerFrame = format == kAudioFormatAppleIMA4 ? 0 : a.mBytesPerPacket;
    AudioStreamBasicDescription whole = {rate, kAudioFormatLinearPCM, 12, 2 * channels, 1, 2 * channels, channels, 16, 0};
    ExtAudioFileRef x = NULL;
    OSStatus status = ExtAudioFileCreateWithURL((__bridge CFURLRef)place(name), type, &a, NULL, kAudioFileFlags_EraseFile, &x);
    if (!status)
        status = ExtAudioFileSetProperty(x, kExtAudioFileProperty_ClientDataFormat, sizeof whole, &whole);
    AudioBufferList list = {1, {{channels, Frames * 2 * channels, sound}}};
    if (!status)
        status = ExtAudioFileWrite(x, Frames, &list);
    if (x)
        ExtAudioFileDispose(x);
    if (status)
        printf("%s not written: %d\n", name.UTF8String, (int)status);
}

static void
show_description(const char *what, CMFormatDescriptionRef d)
{
    const AudioStreamBasicDescription *a = CMAudioFormatDescriptionGetStreamBasicDescription(d);
    size_t cookie = 0, layout = 0, size = 0;
    CMAudioFormatDescriptionGetMagicCookie(d, &cookie);
    CMAudioFormatDescriptionGetChannelLayout(d, &layout);
    const AudioFormatListItem *list = CMAudioFormatDescriptionGetFormatList(d, &size);
    printf("%s %s %g x%u flags %x bytes %u frames %u bits %u, layout %zu, cookie %s, sizes", what, code(a->mFormatID), a->mSampleRate, a->mChannelsPerFrame,
           a->mFormatFlags, a->mBytesPerPacket, a->mFramesPerPacket, a->mBitsPerChannel, layout, cookie ? "yes" : "no");
    for (size_t i = 0; i < size / sizeof *list; i++)
        printf(" [%s %g x%u %u]", code(list[i].mASBD.mFormatID), list[i].mASBD.mSampleRate, list[i].mASBD.mChannelsPerFrame, list[i].mASBD.mFramesPerPacket);
    printf("\n");
}

static void
show_metadata(const char *what, NSArray<AVMetadataItem *> *items)
{
    NSMutableArray *lines = NSMutableArray.array;
    for (AVMetadataItem *m in items) {
        id v = m.value;
        [lines addObject:[NSString stringWithFormat:@"  %s %@ | %@ | %@ | %@ | %.60s | %@ %@ %s", what, m.identifier, m.commonKey, m.keySpace, m.key,
                          [v description].UTF8String, m.dataType, m.extendedLanguageTag, t(m.time)]];
    }
    [lines sortUsingSelector:@selector(compare:)];
    for (NSString *l in lines)
        printf("%s\n", l.UTF8String);
}

static void
read_track(AVURLAsset *asset, AVAssetTrack *track, NSDictionary *settings, BOOL whole, BOOL counted, const char *what)
{
    NSError *error = nil;
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:&error];
    AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:settings];
    [reader addOutput:output];
    if (![reader startReading]) {
        printf("  %s: not read (%ld)\n", what, (long)reader.error.code);
        return;
    }
    CMSampleBufferRef b;
    long samples = 0, bytes = 0, empty = 0;
    unsigned h = 5381;
    CMTime first = kCMTimeInvalid, end = kCMTimeInvalid;
    BOOL described = NO;
    NSMutableArray *trims = NSMutableArray.array;
    while ((b = [output copyNextSampleBuffer])) {
        long n = CMSampleBufferGetNumSamples(b);
        CMBlockBufferRef data = CMSampleBufferGetDataBuffer(b);
        size_t size = data ? CMBlockBufferGetDataLength(data) : 0;
        CMTime at = CMSampleBufferGetPresentationTimeStamp(b);
        if (!n)
            empty++;
        else {
            if (!described) {
                char title[64];
                snprintf(title, sizeof title, "  %s:", what);
                show_description(title, CMSampleBufferGetFormatDescription(b));
                described = YES, first = at;
            }
            end = CMTimeAdd(at, CMSampleBufferGetDuration(b));
        }
        for (NSString *key in @[ (__bridge NSString *)kCMSampleBufferAttachmentKey_TrimDurationAtStart, (__bridge NSString *)kCMSampleBufferAttachmentKey_TrimDurationAtEnd ]) {
            CFDictionaryRef trim = CMGetAttachment(b, (__bridge CFStringRef)key, NULL);
            if (trim)
                [trims addObject:[NSString stringWithFormat:@"%@ %s", key, t(CMTimeMakeFromDictionary(trim))]];
        }
        NSMutableData *copy = [NSMutableData dataWithLength:size];
        if (size)
            CMBlockBufferCopyDataBytes(data, 0, size, copy.mutableBytes);
        for (size_t i = 0; i < size; i++)
            h = h * 33 ^ ((const uint8_t *)copy.bytes)[i];
        samples += n, bytes += (long)size;
        CFRelease(b);
    }
    if (!counted) { /* (how much a decoder gives after the end varies on macOS) */
        printf("  %s: %s from %s, status %d\n", what, samples ? "sound" : "nothing", t(first), (int)reader.status);
        return;
    }
    printf("  %s: %ld samples, %s to %s, status %d", what, samples, t(first), t(end), (int)reader.status);
    if (whole)
        printf(", %ld bytes %08x, %ld empty", bytes, h, empty);
    printf("%s%s\n", trims.count ? ", " : "", [trims componentsJoinedByString:@", "].UTF8String);
}

static void
show(NSString *name, BOOL precise)
{
    printf("== %s%s\n", name.UTF8String, precise ? ", precisely" : "");
    BOOL adts = [name.pathExtension isEqual:@"aac"], coded = [@[ @"mp3", @"flac", @"m4a", @"aac" ] containsObject:name.pathExtension];
    BOOL high = [name hasPrefix:@"high"], counted = !high && ![name hasSuffix:@"mp3"] && ![name hasPrefix:@"really-mp3"];
    AVURLAsset *a = [AVURLAsset URLAssetWithURL:place(name) options:precise ? @{AVURLAssetPreferPreciseDurationAndTimingKey: @YES} : nil];
    printf("  %s, precise %d playable %d exportable %d readable %d composable %d, rate %g volume %g, %lu tracks, hint %d\n", t(a.duration),
           a.providesPreciseDurationAndTiming, a.playable, a.exportable, a.readable, a.composable, a.preferredRate, a.preferredVolume,
           (unsigned long)a.tracks.count, CMTIME_IS_NUMERIC(a.overallDurationHint));
    NSError *error = nil;
    [a statusOfValueForKey:@"tracks" error:&error];
    if (error)
        printf("  error %s %ld under %ld\n", error.domain.UTF8String, (long)error.code, (long)[error.userInfo[NSUnderlyingErrorKey] code]);
    show_metadata("all", a.metadata);
    show_metadata("common", a.commonMetadata);
    for (AVAssetTrack *k in a.tracks) {
        printf("  track %d %s enabled %d own %d scale %d bytes %lld rate %.0f volume %g language %s %s, %s + %s, least %s\n", k.trackID, k.mediaType.UTF8String,
               k.enabled, k.selfContained, k.naturalTimeScale, k.totalSampleDataLength, k.estimatedDataRate, k.preferredVolume, k.languageCode.UTF8String,
               k.extendedLanguageTag.UTF8String, t(k.timeRange.start), t(k.timeRange.duration), t(k.minFrameDuration));
        show_description("  described:", (__bridge CMFormatDescriptionRef)k.formatDescriptions.firstObject);
        for (AVAssetTrackSegment *s in k.segments)
            printf("  segment %s + %s at %s + %s\n", t(s.timeMapping.source.start), t(s.timeMapping.source.duration), t(s.timeMapping.target.start),
                   t(s.timeMapping.target.duration));
        AVSampleCursor *c = [k makeSampleCursorAtFirstSampleInDecodeOrder], *last = [k makeSampleCursorAtLastSampleInDecodeOrder];
        for (int i = 0; c && i < 2; i++) {
            AVSampleCursorChunkInfo info = c.currentChunkInfo;
            printf("  cursor %s + %s, chunk of %lld %d%d%d, %lld in it", t(c.presentationTimeStamp), t(c.currentSampleDuration), info.chunkSampleCount,
                   info.chunkHasUniformSampleSizes, info.chunkHasUniformSampleDurations, info.chunkHasUniformFormatDescriptions, c.currentSampleIndexInChunk);
            if (!coded)
                printf(", at %lld + %lld", c.currentSampleStorageRange.offset, c.currentSampleStorageRange.length);
            printf("\n");
            [c stepInDecodeOrderByCount:1];
        }
        printf("  last %s + %s\n", t(last.presentationTimeStamp), t(last.currentSampleDuration));
        read_track(a, k, nil, !adts, YES, "stored");
        if (!high)
            read_track(a, k, @{AVFormatIDKey: @(kAudioFormatLinearPCM)}, !coded, counted, "decoded");
        read_track(a, k, @{AVFormatIDKey: @(kAudioFormatLinearPCM), AVLinearPCMBitDepthKey: @32, AVLinearPCMIsFloatKey: @YES, AVLinearPCMIsBigEndianKey: @NO,
                           AVLinearPCMIsNonInterleaved: @NO}, NO, counted, "floats");
    }
}

static void
save(NSString *name, const char *bytes, size_t length)
{
    [[NSData dataWithBytes:bytes length:length] writeToURL:place(name) atomically:NO];
}

int
main(void)
{
    @autoreleasepool {
        Dl_info where;
        if (dladdr((__bridge void *)AVURLAsset.class, &where))
            fprintf(stderr, "AVFoundation: %s\n", where.dli_fname);
        setvbuf(stdout, NULL, _IONBF, 0);
        folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-avsoundfile-%d", getpid()]];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
        write_file(@"pcm.wav", kAudioFileWAVEType, kAudioFormatLinearPCM, 12, 16, 2, 44100);
        write_file(@"deep.wav", kAudioFileWAVEType, kAudioFormatLinearPCM, 12, 24, 1, 48000);
        write_file(@"law.wav", kAudioFileWAVEType, kAudioFormatULaw, 0, 8, 1, 22050);
        write_file(@"pcm.aiff", kAudioFileAIFFType, kAudioFormatLinearPCM, 14, 16, 2, 44100);
        write_file(@"ima.aifc", kAudioFileAIFCType, kAudioFormatAppleIMA4, 0, 0, 2, 44100);
        write_file(@"pcm.caf", kAudioFileCAFType, kAudioFormatLinearPCM, 9, 32, 2, 44100);
        write_file(@"ima.caf", kAudioFileCAFType, kAudioFormatAppleIMA4, 0, 0, 1, 44100);
        write_file(@"pcm.au", kAudioFileNextType, kAudioFormatLinearPCM, 14, 16, 1, 32000);
        unpack(@"tone.mp3", tone_mp3, sizeof tone_mp3 / sizeof *tone_mp3);
        unpack(@"tone.flac", tone_flac, sizeof tone_flac / sizeof *tone_flac);
        unpack(@"tone.m4a", tone_m4a, sizeof tone_m4a / sizeof *tone_m4a);
        unpack(@"high.m4a", wide_m4a, sizeof wide_m4a / sizeof *wide_m4a);
        unpack(@"high2.m4a", parametric_m4a, sizeof parametric_m4a / sizeof *parametric_m4a);
        unpack(@"high.aac", mono_aac, sizeof mono_aac / sizeof *mono_aac);
        for (NSString *name in @[ @"pcm.wav", @"deep.wav", @"law.wav", @"pcm.aiff", @"ima.aifc", @"pcm.caf", @"ima.caf", @"pcm.au", @"tone.mp3", @"tone.flac",
                                  @"tone.m4a", @"high.m4a", @"high2.m4a", @"high.aac" ])
            show(name, NO);
        for (NSString *name in @[ @"tone.mp3", @"tone.flac", @"high.aac" ])
            show(name, YES);
        /* the wrong names, and nothing of the kind */
        [NSFileManager.defaultManager copyItemAtURL:place(@"pcm.wav") toURL:place(@"really-wave.aiff") error:nil];
        [NSFileManager.defaultManager copyItemAtURL:place(@"tone.mp3") toURL:place(@"really-mp3.wav") error:nil];
        save(@"none.wav", "", 0);
        save(@"words.mp3", "only some words, no sound", 25);
        save(@"words.caf", "only some words, no sound", 25);
        for (NSString *name in @[ @"really-wave.aiff", @"really-mp3.wav", @"none.wav", @"words.mp3", @"words.caf", @"missing.wav" ])
            show(name, NO);
        [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
    }
    return 0;
}
