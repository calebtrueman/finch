/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-avwriter-sound-test: AVAssetWriter's sound: WAVE, AIFF, AIFC and CAF files, what they
 * take and refuse, how channels are mixed, and coded sound in them and in movies. Compared with
 * macOS; coded sound is lossy, so only its format, length and level are.
 */
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#include <dlfcn.h>

#define COUNT(a) (sizeof(a) / sizeof *(a))

static NSURL *
file(NSString *extension)
{
    NSURL *u = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[@"finch-avwriter-sound-test." stringByAppendingString:extension]]];
    [NSFileManager.defaultManager removeItemAtURL:u error:nil];
    return u;
}

static const char *
code(uint32_t c)
{
    static char t[4][8];
    static int next;
    char *s = t[next++ & 3];
    for (int i = 0; i < 4; i++)
        s[i] = (char)(c >> (24 - 8 * i));
    return s;
}

static const struct Kind {
    __unsafe_unretained NSString *type, *extension;
} kinds[] = {{@"com.microsoft.waveform-audio", @"wav"}, {@"public.aiff-audio", @"aiff"}, {@"public.aifc-audio", @"aifc"}, {@"com.apple.coreaudio-format", @"caf"},
             {@"com.apple.quicktime-movie", @"mov"}, {@"public.mpeg-4", @"mp4"}, {@"com.apple.m4v-video", @"m4v"}, {@"com.apple.m4a-audio", @"m4a"}, {@"public.3gpp", @"3gp"}};

static NSMutableDictionary *
settings(uint32_t format, double rate, int channels)
{
    NSMutableDictionary *d = [@{AVFormatIDKey : @(format), AVSampleRateKey : @(rate), AVNumberOfChannelsKey : @(channels)} mutableCopy];
    if (format == kAudioFormatAppleLossless)
        d[AVEncoderBitDepthHintKey] = @16;
    return d;
}

static NSMutableDictionary *
pcm_settings(double rate, int channels, int bits, BOOL isFloat, BOOL big)
{
    NSMutableDictionary *d = settings(kAudioFormatLinearPCM, rate, channels);
    d[AVLinearPCMBitDepthKey] = @(bits), d[AVLinearPCMIsFloatKey] = @(isFloat), d[AVLinearPCMIsBigEndianKey] = @(big), d[AVLinearPCMIsNonInterleaved] = @NO;
    return d;
}

static NSData *
layout_data(AudioChannelLayoutTag tag)
{
    AudioChannelLayout l = {.mChannelLayoutTag = tag};
    return [NSData dataWithBytes:&l length:12];
}

/* 16-bit sound: each frame its number, a thousand more in each channel; or a tone; or one channel only. */
enum { Numbers = -1, Tone = -2 };
static CMSampleBufferRef CF_RETURNS_RETAINED
sound(double rate, int channels, AudioChannelLayoutTag tag, int64_t start, int frames, int what)
{
    AudioStreamBasicDescription a = {rate, kAudioFormatLinearPCM, kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, 2 * channels, 1, 2 * channels, channels, 16, 0};
    AudioChannelLayout l = {.mChannelLayoutTag = tag};
    CMFormatDescriptionRef format = NULL;
    CMAudioFormatDescriptionCreate(NULL, &a, tag ? 12 : 0, tag ? &l : NULL, 0, NULL, NULL, &format);
    size_t bytes = (size_t)frames * 2 * channels;
    CMBlockBufferRef block = NULL;
    CMBlockBufferCreateWithMemoryBlock(NULL, NULL, bytes, NULL, NULL, 0, bytes, kCMBlockBufferAssureMemoryNowFlag, &block);
    NSMutableData *d = [NSMutableData dataWithLength:bytes];
    int16_t *s = d.mutableBytes;
    for (int i = 0; i < frames; i++)
        for (int c = 0; c < channels; c++)
            *s++ = what == Numbers ? (int16_t)(start + i + c * 1000 + 1) : what == Tone ? (int16_t)(8000 * sin((start + i) * 0.05 * (c + 1))) : c == what ? 8192 : 0;
    CMBlockBufferReplaceDataBytes(d.bytes, block, 0, bytes);
    CMSampleBufferRef buffer = NULL;
    CMAudioSampleBufferCreateReadyWithPacketDescriptions(NULL, block, format, frames, CMTimeMake(start, (int32_t)rate), NULL, &buffer);
    CFRelease(block);
    CFRelease(format);
    return buffer;
}

static NSString *
said(NSError *e)
{
    if (!e)
        return @"no error";
    NSError *under = e.userInfo[NSUnderlyingErrorKey];
    return [NSString stringWithFormat:@"%@ %ld (%@ %ld) %@", e.domain, (long)e.code, under.domain, (long)under.code, e.localizedFailureReason];
}

static void
finish(AVAssetWriter *w)
{
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    [w finishWritingWithCompletionHandler:^{ dispatch_semaphore_signal(done); }];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
}

static void
print_bytes(NSURL *u)
{
    NSData *d = [NSData dataWithContentsOfURL:u];
    const uint8_t *b = d.bytes;
    printf("    %zu bytes: ", (size_t)d.length);
    size_t shown = 0;
    for (size_t i = 0; i < d.length && shown < 170; shown++) {
        size_t zeros = 0;
        while (i + zeros < d.length && !b[i + zeros])
            zeros++;
        if (zeros > 1) {
            printf("[%zu]", zeros);
            i += zeros;
            continue;
        }
        printf(b[i] >= 32 && b[i] < 127 && b[i] != '<' ? "%c" : "<%02x>", b[i]);
        i++;
    }
    uint32_t sum = 0;
    for (size_t i = 0; i < d.length; i++)
        sum = sum * 31 + b[i];
    printf(" sum %08x\n", sum);
}

static void
test_types(void)
{
    @try {
        (void)[AVAssetWriter assetWriterWithURL:file(@"au") fileType:@"public.au-audio" error:nil];
        printf("au: a writer\n");
    } @catch (NSException *e) {
        printf("au: %s\n", e.name.UTF8String);
    }
    uint32_t formats[] = {kAudioFormatULaw, kAudioFormatALaw, kAudioFormatAppleIMA4, kAudioFormatOpus, kAudioFormatFLAC, kAudioFormatAppleLossless, kAudioFormatMPEG4AAC, kAudioFormatiLBC};
    for (size_t k = 0; k < COUNT(kinds); k++) {
        AVAssetWriter *w = [AVAssetWriter assetWriterWithURL:file(kinds[k].extension) fileType:kinds[k].type error:nil];
        printf("%s: media", kinds[k].extension.UTF8String);
        for (AVMediaType t in [w.availableMediaTypes sortedArrayUsingSelector:@selector(compare:)])
            printf(" %s", t.UTF8String);
        printf("; nothing to apply %d; pictures %d\n   ", [w canApplyOutputSettings:nil forMediaType:AVMediaTypeAudio],
               [w canApplyOutputSettings:@{AVVideoCodecKey : AVVideoCodecTypeH264, AVVideoWidthKey : @64, AVVideoHeightKey : @64} forMediaType:AVMediaTypeVideo]);
        for (int bits = 8; bits <= 64; bits += bits < 32 ? 8 : 32)
            for (int f = bits >= 32; f >= 0; f--)
                if (bits < 64 || f)
                    printf(" %s%d: %d%d", f ? "float" : "", bits, [w canApplyOutputSettings:pcm_settings(48000, 2, bits, f, NO) forMediaType:AVMediaTypeAudio],
                           [w canApplyOutputSettings:pcm_settings(48000, 2, bits, f, YES) forMediaType:AVMediaTypeAudio]);
        printf("\n   ");
        for (size_t i = 0; i < COUNT(formats); i++) {
            /* stereo, mono, with a depth, six channels */
            NSMutableDictionary *d[4];
            for (int v = 0; v < 4; v++) {
                d[v] = settings(formats[i], formats[i] == kAudioFormatOpus ? 48000 : 44100, v == 1 ? 1 : 2);
                if (v == 2)
                    d[v][AVEncoderBitDepthHintKey] = @16;
                if (v == 3)
                    [d[v] removeObjectForKey:AVNumberOfChannelsKey], d[v][AVChannelLayoutKey] = layout_data(kAudioChannelLayoutTag_MPEG_5_1_A);
            }
            printf(" %s: ", code(formats[i]));
            for (int v = 0; v < 4; v++)
                printf("%d", [w canApplyOutputSettings:d[v] forMediaType:AVMediaTypeAudio]);
        }
        printf("\n");
        if (k >= 4)
            continue;
        /* sound as it comes, by its hint */
        struct {
            const char *name;
            AudioStreamBasicDescription a;
        } hints[] = {{"none", {0}}, {"16", {48000, 'lpcm', 12, 4, 1, 4, 2, 16, 0}}, {"16 big", {48000, 'lpcm', 14, 4, 1, 4, 2, 16, 0}},
                     {"float", {48000, 'lpcm', 9, 8, 1, 8, 2, 32, 0}}, {"float big", {48000, 'lpcm', 11, 8, 1, 8, 2, 32, 0}},
                     {"u8", {48000, 'lpcm', 8, 1, 1, 1, 1, 8, 0}}, {"8", {48000, 'lpcm', 12, 1, 1, 1, 1, 8, 0}}, {"8 big", {48000, 'lpcm', 14, 1, 1, 1, 1, 8, 0}},
                     {"apart", {48000, 'lpcm', 41, 4, 1, 4, 2, 32, 0}}, {"ulaw", {8000, 'ulaw', 0, 1, 1, 1, 1, 8, 0}}, {"alaw", {8000, 'alaw', 0, 1, 1, 1, 1, 8, 0}},
                     {"ima4", {44100, 'ima4', 0, 68, 64, 0, 2, 0, 0}}, {"aac", {44100, 'aac ', 0, 0, 1024, 0, 2, 0, 0}}, {"alac", {44100, 'alac', 1, 0, 4096, 0, 2, 0, 0}},
                     {"flac", {44100, 'flac', 1, 0, 4608, 0, 2, 0, 0}}, {"mp3", {44100, '.mp3', 0, 0, 1152, 0, 2, 0, 0}}};
        printf("    as it comes:");
        for (size_t i = 0; i < COUNT(hints); i++) {
            CMFormatDescriptionRef hint = NULL;
            if (i)
                CMAudioFormatDescriptionCreate(NULL, &hints[i].a, 0, NULL, 0, NULL, NULL, &hint);
            printf(" %s %d", hints[i].name, [w canAddInput:[AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio outputSettings:nil sourceFormatHint:hint]]);
            if (hint)
                CFRelease(hint);
        }
        printf("\n");
    }
}

typedef struct {
    int64_t start;
    int frames;
} Piece;

static AVAssetWriter *
write_sound(NSURL *u, AVFileType type, NSDictionary *d, double rate, int channels, AudioChannelLayoutTag tag, const Piece *pieces, size_t count, int what, CMTime from, CMTime to)
{
    AVAssetWriter *w = [AVAssetWriter assetWriterWithURL:u fileType:type error:nil];
    CMSampleBufferRef first = sound(rate, channels, tag, 0, 1, what);
    AVAssetWriterInput *in = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio outputSettings:d
                                                              sourceFormatHint:d ? NULL : CMSampleBufferGetFormatDescription(first)];
    CFRelease(first);
    [w addInput:in];
    if (![w startWriting])
        return w;
    [w startSessionAtSourceTime:from];
    for (size_t i = 0; i < count; i++) {
        CMSampleBufferRef s = sound(rate, channels, tag, pieces[i].start, pieces[i].frames, what);
        while (!in.readyForMoreMediaData && w.status == AVAssetWriterStatusWriting)
            usleep(1000);
        [in appendSampleBuffer:s];
        CFRelease(s);
    }
    [in markAsFinished];
    if (CMTIME_IS_VALID(to))
        [w endSessionAtSourceTime:to];
    finish(w);
    return w;
}

static void
test_files(void)
{
    Piece whole = {0, 3000}, broken[] = {{0, 1000}, {2000, 1000}, {2500, 1000}}, none = {0, 0};
    for (size_t k = 0; k < 4; k++) {
        struct {
            const char *name;
            NSDictionary *d;
            int channels;
            AudioChannelLayoutTag tag;
            const Piece *pieces;
            size_t count;
            CMTime from, to;
        } cases[] = {
            {"16-bit", pcm_settings(44100, 2, 16, NO, k == 1 || k == 2), 2, 0, &whole, 1, kCMTimeZero, kCMTimeInvalid},
            {"mono 24-bit", pcm_settings(44100, 1, 24, NO, k == 1 || k == 2), 1, 0, &whole, 1, kCMTimeZero, kCMTimeInvalid},
            {"32-bit", pcm_settings(44100, 2, 32, NO, k == 1 || k == 2), 2, 0, &whole, 1, kCMTimeZero, kCMTimeInvalid},
            {"8-bit", pcm_settings(44100, 1, 8, NO, k == 1 || k == 2), 1, 0, &whole, 1, kCMTimeZero, kCMTimeInvalid},
            {"as it comes", nil, 2, 0, &whole, 1, kCMTimeZero, kCMTimeInvalid},
            {"as it comes, laid out", nil, 6, kAudioChannelLayoutTag_MPEG_5_1_A, &whole, 1, kCMTimeZero, kCMTimeInvalid},
            {"pieces", pcm_settings(44100, 2, 16, NO, k == 1 || k == 2), 2, 0, broken, 3, CMTimeMake(500, 44100), CMTimeMake(2800, 44100)},
            {"nothing", pcm_settings(44100, 2, 16, NO, k == 1 || k == 2), 2, 0, &none, 0, kCMTimeZero, kCMTimeInvalid},
        };
        for (size_t i = 0; i < COUNT(cases); i++) {
            if (!cases[i].d && (k == 1 || k == 2))
                continue; /* (little-endian) */
            NSURL *u = file(kinds[k].extension);
            AVAssetWriter *w = write_sound(u, kinds[k].type, cases[i].d, 44100, cases[i].channels, cases[i].tag, cases[i].pieces, cases[i].count, Numbers, cases[i].from, cases[i].to);
            printf("%s, %s: status %ld, %s\n", kinds[k].extension.UTF8String, cases[i].name, (long)w.status, said(w.error).UTF8String);
            print_bytes(u);
        }
        /* a layout asked for, and metadata, which is left out */
        NSMutableDictionary *d = pcm_settings(44100, 2, 16, NO, k == 1 || k == 2);
        d[AVChannelLayoutKey] = layout_data(kAudioChannelLayoutTag_Binaural);
        NSURL *u = file(kinds[k].extension);
        AVAssetWriter *w = write_sound(u, kinds[k].type, d, 44100, 2, 0, &whole, 1, Numbers, kCMTimeZero, kCMTimeInvalid);
        printf("%s, for headphones: status %ld\n", kinds[k].extension.UTF8String, (long)w.status);
        print_bytes(u);
        /* two tracks don't fit */
        w = [AVAssetWriter assetWriterWithURL:file(kinds[k].extension) fileType:kinds[k].type error:nil];
        AVAssetWriterInput *in[2];
        for (int i = 0; i < 2; i++) {
            in[i] = [AVAssetWriterInput assetWriterInputWithMediaType:AVMediaTypeAudio outputSettings:cases[0].d];
            printf("track %d can be added: %d\n", i + 1, [w canAddInput:in[i]]);
            [w addInput:in[i]];
        }
        BOOL started = [w startWriting];
        CMSampleBufferRef s = sound(44100, 2, 0, 0, 100, Numbers);
        BOOL took = [in[0] appendSampleBuffer:s];
        CFRelease(s);
        printf("started %d, appended %d, status %ld, %s\n", started, took, (long)w.status, said(w.error).UTF8String);
    }
}

static void
test_mix(void)
{
    struct {
        int from;
        AudioChannelLayoutTag fromTag;
        int to;
        AudioChannelLayoutTag toTag;
    } cases[] = {{1, 0, 2, 0}, {2, 0, 1, 0}, {2, kAudioChannelLayoutTag_Stereo, 1, 0}, {2, 0, 2, 0}, {6, kAudioChannelLayoutTag_MPEG_5_1_A, 2, 0},
                 {6, kAudioChannelLayoutTag_MPEG_5_1_A, 1, 0}, {6, kAudioChannelLayoutTag_MPEG_5_1_D, 2, 0}, {4, kAudioChannelLayoutTag_Quadraphonic, 2, 0},
                 {4, kAudioChannelLayoutTag_MPEG_4_0_A, 2, 0}, {5, kAudioChannelLayoutTag_MPEG_5_0_A, 1, 0}, {2, 0, 6, kAudioChannelLayoutTag_MPEG_5_1_A},
                 {1, 0, 6, kAudioChannelLayoutTag_MPEG_5_1_A}, {6, kAudioChannelLayoutTag_MPEG_5_1_D, 6, kAudioChannelLayoutTag_MPEG_5_1_A},
                 {8, kAudioChannelLayoutTag_MPEG_7_1_A, 2, 0}, {8, kAudioChannelLayoutTag_MPEG_7_1_C, 6, kAudioChannelLayoutTag_MPEG_5_1_A}};
    Piece piece = {0, 500};
    for (size_t i = 0; i < COUNT(cases); i++) {
        printf("%d channels (%x) to %d (%x):", cases[i].from, (unsigned)cases[i].fromTag, cases[i].to, (unsigned)cases[i].toTag);
        for (int c = 0; c < cases[i].from; c++) {
            NSMutableDictionary *d = pcm_settings(44100, cases[i].to, 32, YES, NO);
            if (cases[i].toTag)
                d[AVChannelLayoutKey] = layout_data(cases[i].toTag);
            NSURL *u = file(@"caf");
            write_sound(u, AVFileTypeCoreAudioFormat, d, 44100, cases[i].from, cases[i].fromTag, &piece, 1, c, kCMTimeZero, kCMTimeInvalid);
            AudioFileID f = NULL;
            float out[16] = {0};
            UInt32 bytes = 4 * (UInt32)cases[i].to;
            if (!AudioFileOpenURL((__bridge CFURLRef)u, kAudioFileReadPermission, 0, &f)) {
                AudioFileReadBytes(f, false, 200 * bytes, &bytes, out);
                AudioFileClose(f);
            }
            printf(" |");
            for (int o = 0; o < cases[i].to; o++)
                if (out[o])
                    printf(" %d:%.4f", o, out[o] * 4);
        }
        printf("\n");
    }
}

static void
test_coded(void)
{
    uint32_t formats[] = {kAudioFormatULaw, kAudioFormatALaw, kAudioFormatAppleIMA4, kAudioFormatOpus, kAudioFormatFLAC};
    Piece piece = {0, 20000};
    for (size_t k = 0; k < 7; k++)
        for (size_t i = 0; i < COUNT(formats); i++)
            @autoreleasepool {
                double rate = formats[i] == kAudioFormatULaw ? 8000 : formats[i] == kAudioFormatOpus ? 48000 : 44100;
                int channels = formats[i] == kAudioFormatULaw ? 1 : 2;
                NSDictionary *d = settings(formats[i], rate, channels);
                NSURL *u = file(kinds[k].extension);
                if (![[AVAssetWriter assetWriterWithURL:u fileType:kinds[k].type error:nil] canApplyOutputSettings:d forMediaType:AVMediaTypeAudio])
                    continue;
                AVAssetWriter *w = write_sound(u, kinds[k].type, d, rate, channels, 0, &piece, 1, Tone, kCMTimeZero, kCMTimeInvalid);
                printf("%s in %s: status %ld, %s\n", code(formats[i]), kinds[k].extension.UTF8String, (long)w.status, said(w.error).UTF8String);
                if (w.status != AVAssetWriterStatusCompleted)
                    continue;
                AVURLAsset *asset = [AVURLAsset URLAssetWithURL:u options:nil];
                _Pragma("clang diagnostic push") _Pragma("clang diagnostic ignored \"-Wdeprecated-declarations\"")
                AVAssetTrack *t = [asset tracksWithMediaType:AVMediaTypeAudio].firstObject;
                CMFormatDescriptionRef format = (__bridge CMFormatDescriptionRef)t.formatDescriptions.firstObject;
                CMTimeRange range = t.timeRange;
                _Pragma("clang diagnostic pop")
                const AudioStreamBasicDescription *a = format ? CMAudioFormatDescriptionGetStreamBasicDescription(format) : NULL;
                if (!a) {
                    printf("    no sound\n");
                    continue;
                }
                printf("    %s %g Hz flags %x, %u bytes and %u frames a packet, %u channels, %u bits\n", code(a->mFormatID), a->mSampleRate, (unsigned)a->mFormatFlags,
                       (unsigned)a->mBytesPerPacket, (unsigned)a->mFramesPerPacket, (unsigned)a->mChannelsPerFrame, (unsigned)a->mBitsPerChannel);
                /* (macOS keeps the lead-in and tail in a CAF file's Opus and FLAC; Finch's packet table leaves them out) */
                BOOL table = k == 3 && (formats[i] == kAudioFormatOpus || formats[i] == kAudioFormatFLAC);
                if (!table)
                    printf("    from %lld, %lld long, of %d\n", range.start.value, range.duration.value, range.duration.timescale);
                AVAssetReader *r = [AVAssetReader assetReaderWithAsset:asset error:nil];
                AVAssetReaderTrackOutput *out = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:t outputSettings:pcm_settings(rate, channels, 16, NO, NO)];
                [r addOutput:out];
                [r startReading];
                long frames = 0;
                double power = 0;
                CMSampleBufferRef s;
                while ((s = [out copyNextSampleBuffer])) {
                    CMBlockBufferRef block = CMSampleBufferGetDataBuffer(s);
                    NSMutableData *bytes = [NSMutableData dataWithLength:block ? CMBlockBufferGetDataLength(block) : 0];
                    if (block)
                        CMBlockBufferCopyDataBytes(block, 0, bytes.length, bytes.mutableBytes);
                    const int16_t *v = bytes.bytes;
                    for (size_t j = 0; j < bytes.length / 2; j++)
                        power += (double)v[j] * v[j];
                    frames += CMSampleBufferGetNumSamples(s);
                    CFRelease(s);
                }
                if (!table)
                    printf("    %ld frames,", frames);
                printf("    level %.1f of the tone's\n", sqrt(power / (20000.0 * channels)) / (8000 / M_SQRT2));
            }
}

int
main(void)
{
    @autoreleasepool {
        Dl_info info;
        if (dladdr((__bridge void *)[AVAssetWriter class], &info))
            fprintf(stderr, "AVFoundation: %s\n", info.dli_fname);
        test_types();
        test_files();
        test_mix();
        test_coded();
        for (size_t k = 0; k < COUNT(kinds); k++)
            file(kinds[k].extension);
    }
    return 0;
}
