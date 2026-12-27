/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* AVAudioFile, AVAudioConverter and AVAudioPlayer with compressed audio, compared with macOS. */
#import <AVFAudio/AVFAudio.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <unistd.h>

static AVAudioPCMBuffer *
tone(AVAudioFormat *format, AVAudioFrameCount frames, AVAudioFrameCount from)
{
    AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:format frameCapacity:frames];
    b.frameLength = frames;
    for (AVAudioChannelCount c = 0; c < format.channelCount; c++)
        for (AVAudioFrameCount i = 0; i < frames; i++)
            b.floatChannelData[c][i] = 0.3f * sinf((from + i) * 0.05f);
    return b;
}

/* Whether a buffer holds the tone from a frame of it. */
static const char *
check(AVAudioPCMBuffer *b, AVAudioFrameCount from, AVAudioFrameCount start)
{
    double error = 0;
    for (AVAudioFrameCount i = start; i < b.frameLength; i++)
        error = fmax(error, fabs(b.floatChannelData[0][i] - 0.3 * sin((from + i) * 0.05)));
    return error < 0.05 ? "the tone" : "something else";
}

static void
test_file(NSString *name, NSDictionary *settings)
{
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
    NSError *error = nil;
    AVAudioFile *file = [[AVAudioFile alloc] initForWriting:url settings:settings error:&error];
    printf("%s: %s %ld", name.pathExtension.UTF8String, file ? "made" : "refused", (long)error.code);
    if (!file) {
        printf("\n");
        return;
    }
    printf(" client %lu %s", (unsigned long)file.processingFormat.commonFormat, file.processingFormat.interleaved ? "interleaved" : "planes");
    BOOL wrote = YES;
    for (AVAudioFrameCount at = 0; at < 40000; at += 8000)
        wrote &= [file writeFromBuffer:tone(file.processingFormat, 8000, at) error:&error];
    printf(" wrote %d\n", wrote);
    file = nil;
    file = [[AVAudioFile alloc] initForReading:url error:&error];
    printf("  length %lld format %u rate %g channels %u", file.length, (unsigned)[file.fileFormat.settings[AVFormatIDKey] unsignedIntValue],
           file.fileFormat.sampleRate, file.fileFormat.channelCount);
    AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat frameCapacity:20000];
    printf(" read %d", [file readIntoBuffer:b error:&error]);
    printf(" %u of %s", b.frameLength, check(b, 0, 100));
    file.framePosition = 30000;
    printf("; from 30000 read %d", [file readIntoBuffer:b error:&error]);
    b.frameLength = b.frameLength > 100 ? b.frameLength - 100 : 0; /* (a lossy tone's end is rough) */
    printf(" %u of %s, at %lld", b.frameLength + 100, check(b, 30000, 0), file.framePosition);
    BOOL more = [file readIntoBuffer:b error:&error];
    printf("; then %d %u\n", more, b.frameLength);
    AVAudioPlayer *player = [[AVAudioPlayer alloc] initWithContentsOfURL:url error:&error];
    printf("  player %d lasting %.4f channels %lu\n", player != nil, player.duration, (unsigned long)player.numberOfChannels);
    [[NSFileManager defaultManager] removeItemAtURL:url error:NULL];
}

static void
test_converter(AudioStreamBasicDescription packed, NSInteger rate)
{
    AVAudioFormat *pcm = [[AVAudioFormat alloc] initStandardFormatWithSampleRate:packed.mSampleRate channels:packed.mChannelsPerFrame];
    AVAudioFormat *coded = [[AVAudioFormat alloc] initWithStreamDescription:&packed];
    AVAudioConverter *encoder = [[AVAudioConverter alloc] initFromFormat:pcm toFormat:coded];
    printf("converter %u: %d", packed.mFormatID, encoder != nil);
    printf(" largest %ld rate %ld", (long)encoder.maximumOutputPacketSize, (long)encoder.bitRate);
    if (rate)
        encoder.bitRate = rate;
    printf(" then %ld", (long)encoder.bitRate);
    printf(" rates %lu prime %u\n", (unsigned long)encoder.applicableEncodeBitRates.count, encoder.primeInfo.leadingFrames);

    /* packets, with a pause for want of input */
    NSMutableArray<AVAudioCompressedBuffer *> *made = [NSMutableArray array];
    __block int calls = 0;
    __block AVAudioFrameCount fed = 0;
    AVAudioPacketCount packets = 0;
    for (;;) {
        AVAudioCompressedBuffer *b = [[AVAudioCompressedBuffer alloc] initWithFormat:coded packetCapacity:8 maximumPacketSize:encoder.maximumOutputPacketSize];
        NSError *error = nil;
        AVAudioConverterOutputStatus status = [encoder convertToBuffer:b error:&error withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount n, AVAudioConverterInputStatus *out) {
            (void)n;
            if (++calls == 3) {
                *out = AVAudioConverterInputStatus_NoDataNow;
                return nil;
            }
            if (fed >= 20000) {
                *out = AVAudioConverterInputStatus_EndOfStream;
                return nil;
            }
            *out = AVAudioConverterInputStatus_HaveData;
            fed += 4000;
            return tone(pcm, 4000, fed - 4000);
        }];
        packets += b.packetCount;
        if (b.packetCount)
            [made addObject:b];
        if (status == AVAudioConverterOutputStatus_InputRanDry)
            printf("  ran dry\n");
        if (status == AVAudioConverterOutputStatus_EndOfStream || status == AVAudioConverterOutputStatus_Error) {
            printf("  ends %ld with %u packets, cookie %lu, trailing %u\n", (long)status, packets, (unsigned long)encoder.magicCookie.length, encoder.primeInfo.trailingFrames);
            break;
        }
    }
    if (packed.mFormatID != kAudioFormatMPEG4AAC) /* (Apple's AVAudioConverter doesn't read its own Apple Lossless packets back; Finch's does) */
        return;
    AVAudioConverter *decoder = [[AVAudioConverter alloc] initFromFormat:coded toFormat:pcm];
    decoder.magicCookie = encoder.magicCookie;
    AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:pcm frameCapacity:30000];
    __block NSUInteger next = 0;
    NSError *error = nil;
    AVAudioConverterOutputStatus status = [decoder convertToBuffer:b error:&error withInputFromBlock:^AVAudioBuffer *(AVAudioPacketCount n, AVAudioConverterInputStatus *out) {
        (void)n;
        if (next >= made.count) {
            *out = AVAudioConverterInputStatus_EndOfStream;
            return nil;
        }
        *out = AVAudioConverterInputStatus_HaveData;
        return made[next++];
    }];
    printf("  decoded %ld %ld %u", (long)status, (long)error.code, b.frameLength);
    AVAudioFrameCount lead = encoder.primeInfo.leadingFrames;
    double most = 0;
    for (AVAudioFrameCount i = 200; i < 19000; i++)
        most = fmax(most, fabs(b.floatChannelData[0][lead + i] - 0.3 * sin(i * 0.05)));
    printf(" the tone %s\n", most < 0.02 ? "is there" : "isn't");
}

int
main(void)
{
    @autoreleasepool {
        Dl_info image;
        dladdr((__bridge void *)[AVAudioFile class], &image);
        printf("%s\n", image.dli_fname);
        NSString *stem = [NSString stringWithFormat:@"finch-avaudio-codec-%d", getpid()];
        test_file([stem stringByAppendingString:@"-a.m4a"],
                  @{AVFormatIDKey: @(kAudioFormatMPEG4AAC), AVSampleRateKey: @44100, AVNumberOfChannelsKey: @2, AVEncoderBitRateKey: @128000});
        test_file([stem stringByAppendingString:@"-b.caf"], @{AVFormatIDKey: @(kAudioFormatMPEG4AAC), AVSampleRateKey: @48000, AVNumberOfChannelsKey: @1});
        test_file([stem stringByAppendingString:@"-c.m4a"],
                  @{AVFormatIDKey: @(kAudioFormatAppleLossless), AVSampleRateKey: @44100, AVNumberOfChannelsKey: @2, AVEncoderBitDepthHintKey: @24});
        test_file([stem stringByAppendingString:@"-d.flac"], @{AVFormatIDKey: @(kAudioFormatFLAC), AVSampleRateKey: @44100, AVNumberOfChannelsKey: @1});
        test_converter((AudioStreamBasicDescription){48000, kAudioFormatMPEG4AAC, 0, 0, 1024, 0, 2, 0, 0}, 160000);
        test_converter((AudioStreamBasicDescription){44100, kAudioFormatAppleLossless, kAppleLosslessFormatFlag_16BitSourceData, 0, 4096, 0, 2, 0, 0}, 0);
    }
    return 0;
}
