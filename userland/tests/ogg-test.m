/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-ogg-test: Ogg files of Vorbis, Opus and FLAC, read by AudioFile, ExtAudioFile, AudioConverter,
 * AudioFileStream, AVAudioFile and AVFoundation; and sound of more than two channels, read as PCM
 * and mixed down by AVAssetReader. Compared with macOS. Nothing is played.
 *
 * Not compared, as Finch does better: macOS leaves 128 frames out at the start of Vorbis, reads only
 * the first page of FLAC in Ogg, and says nothing of a file whose last page is missing (see
 * docs/design/MEDIA.md). Those are checked for Finch alone, with --finch.
 */
#import <AVFoundation/AVFoundation.h>
#import <AudioToolbox/AudioToolbox.h>
#include <dlfcn.h>
#include "ogg-samples.h"

enum { OggType = 'Oggf', Vorbis = 'vorb' };
static NSString *folder;

static NSString *
code(OSStatus s)
{
    uint32_t c = CFSwapInt32HostToBig((uint32_t)s);
    char t[5] = "";
    memcpy(t, &c, 4);
    for (int i = 0; i < 4; i++)
        if (t[i] < 32 || t[i] > 126)
            return [NSString stringWithFormat:@"%d", (int)s];
    return @(t);
}

static uint32_t
hash(const void *p, size_t n)
{
    const uint8_t *b = p;
    uint32_t h = 5381;
    while (n--)
        h = h * 33 + *b++;
    return h;
}

static NSData *
sample(const char *text)
{
    return [[NSData alloc] initWithBase64EncodedString:@(text) options:0];
}

static NSURL *
write_data(NSString *name, NSData *data)
{
    NSURL *url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]];
    [data writeToURL:url atomically:NO];
    return url;
}

/* A page of whole packets. */
static NSData *
page(uint8_t flags, int64_t position, uint32_t serial, uint32_t number, NSArray<NSData *> *packets)
{
    NSMutableData *sizes = [NSMutableData data], *body = [NSMutableData data];
    for (NSData *p in packets) {
        NSUInteger left = p.length;
        for (; left >= 255; left -= 255)
            [sizes appendBytes:"\xff" length:1];
        [sizes appendBytes:&(uint8_t){(uint8_t)left} length:1];
        [body appendData:p];
    }
    uint8_t head[27] = {'O', 'g', 'g', 'S', 0, flags};
    memcpy(head + 6, &position, 8);
    memcpy(head + 14, &serial, 4);
    memcpy(head + 18, &number, 4);
    head[26] = (uint8_t)sizes.length;
    NSMutableData *all = [NSMutableData dataWithBytes:head length:27];
    [all appendData:sizes];
    [all appendData:body];
    return all;
}

static NSData *
opus_head(uint8_t channels, uint16_t skip, uint8_t family)
{
    uint8_t h[19] = "OpusHead\1";
    h[9] = channels, h[10] = (uint8_t)skip, h[11] = (uint8_t)(skip >> 8);
    h[12] = 0x80, h[13] = 0xbb, h[18] = family;
    return [NSData dataWithBytes:h length:19];
}

static NSData *
tags(NSString *vendor, NSArray<NSString *> *list)
{
    NSMutableData *d = [NSMutableData dataWithBytes:"OpusTags" length:8];
    void (^text)(NSString *) = ^(NSString *s) {
        NSData *b = [s dataUsingEncoding:NSUTF8StringEncoding];
        uint32_t n = (uint32_t)b.length;
        [d appendBytes:&n length:4];
        [d appendData:b];
    };
    text(vendor);
    uint32_t count = (uint32_t)list.count;
    [d appendBytes:&count length:4];
    for (NSString *s in list)
        text(s);
    return d;
}

/* An Opus file whose packets are of the lengths their first bytes say, and silence or nonsense. */
static NSData *
made_opus(NSArray<NSNumber *> *kinds, int64_t first, int64_t last, NSArray<NSString *> *list)
{
    NSMutableData *all = [NSMutableData data];
    [all appendData:page(2, 0, 9, 0, @[ opus_head(2, 312, 0) ])];
    [all appendData:page(0, 0, 9, 1, @[ tags(@"finch", list) ])];
    NSMutableArray *packets = [NSMutableArray array];
    for (NSNumber *k in kinds)
        [packets addObject:[NSData dataWithBytes:(uint8_t[]){(uint8_t)k.intValue, 2, 0xff, 0xfe} length:4]];
    NSUInteger half = kinds.count / 2;
    [all appendData:page(0, first, 9, 2, [packets subarrayWithRange:NSMakeRange(0, half)])];
    [all appendData:page(4, last, 9, 3, [packets subarrayWithRange:NSMakeRange(half, kinds.count - half)])];
    return all;
}

static void
print_format(const AudioStreamBasicDescription *a)
{
    printf("%s %g Hz flags %u bpp %u fpp %u bpf %u ch %u bits %u\n", code((OSStatus)a->mFormatID).UTF8String, a->mSampleRate, a->mFormatFlags, a->mBytesPerPacket,
           a->mFramesPerPacket, a->mBytesPerFrame, a->mChannelsPerFrame, a->mBitsPerChannel);
}

static void
print_dictionary(NSDictionary *d)
{
    for (NSString *k in [d.allKeys sortedArrayUsingSelector:@selector(compare:)])
        printf("    %s = %s\n", k.UTF8String, [d[k] description].UTF8String);
}

#pragma mark AudioFile

static void
test_file(NSURL *url)
{
    printf("%s\n", url.lastPathComponent.UTF8String);
    AudioFileID f = NULL;
    OSStatus s = AudioFileOpenURL((__bridge CFURLRef)url, kAudioFileReadPermission, 0, &f);
    printf("  open %s\n", code(s).UTF8String);
    if (s)
        return;
    static const AudioFilePropertyID ids[] = {kAudioFilePropertyFileFormat, kAudioFilePropertyIsOptimized, kAudioFilePropertyMagicCookieData,
        kAudioFilePropertyAudioDataByteCount, kAudioFilePropertyAudioDataPacketCount, kAudioFilePropertyMaximumPacketSize, kAudioFilePropertyPacketSizeUpperBound,
        kAudioFilePropertyDataOffset, kAudioFilePropertyChannelLayout, kAudioFilePropertyEstimatedDuration, kAudioFilePropertyBitRate,
        kAudioFilePropertyFormatList, kAudioFilePropertyChunkIDs, kAudioFilePropertyID3Tag, kAudioFilePropertySourceBitDepth,
        kAudioFilePropertyMarkerList, kAudioFilePropertyRegionList};
    for (size_t i = 0; i < sizeof ids / sizeof *ids; i++) {
        UInt32 size = 0, writable = 9;
        s = AudioFileGetPropertyInfo(f, ids[i], &size, &writable);
        printf("  %s: %s", code((OSStatus)ids[i]).UTF8String, code(s).UTF8String);
        if (!s) {
            NSMutableData *d = [NSMutableData dataWithLength:size];
            UInt32 got = size;
            s = AudioFileGetProperty(f, ids[i], &got, d.mutableBytes);
            printf(" %u %u, %s %u %08x", size, writable, code(s).UTF8String, got, hash(d.bytes, got));
            if (got == 8 && ids[i] != kAudioFilePropertyEstimatedDuration)
                printf(" %lld", *(SInt64 *)d.bytes);
            else if (got == 8)
                printf(" %.6f", *(double *)d.bytes);
            else if (got == 4)
                printf(" %u", *(UInt32 *)d.bytes);
        }
        printf("\n");
    }
    AudioStreamBasicDescription a = {0};
    UInt32 size = sizeof a;
    AudioFileGetProperty(f, kAudioFilePropertyDataFormat, &size, &a);
    printf("  ");
    print_format(&a);
    AudioFilePacketTableInfo info = {0};
    size = sizeof info;
    s = AudioFileGetProperty(f, kAudioFilePropertyPacketTableInfo, &size, &info);
    printf("  table: %s %lld valid, %d before, %d after\n", code(s).UTF8String, info.mNumberValidFrames, info.mPrimingFrames, info.mRemainderFrames);
    CFDictionaryRef d = NULL;
    size = sizeof d;
    if (!AudioFileGetProperty(f, kAudioFilePropertyInfoDictionary, &size, &d))
        print_dictionary(CFBridgingRelease(d));

    static UInt8 bytes[65536];
    AudioStreamPacketDescription p[64];
    SInt64 at = 0;
    for (UInt32 n = 7;; at += n) {
        UInt32 room = sizeof bytes;
        n = 7;
        s = AudioFileReadPacketData(f, false, &room, p, at, &n, bytes);
        printf("  packets at %lld: %s %u, %u bytes %08x:", at, code(s).UTF8String, n, room, hash(bytes, n ? room : 0));
        for (UInt32 i = 0; i < n; i++)
            printf(" %lld+%u/%u", p[i].mStartOffset, p[i].mDataByteSize, p[i].mVariableFramesInPacket);
        printf("\n");
        if (s || !n)
            break;
    }
    for (SInt64 k = 0; k < at; k += at > 12 ? 6 : 1) {
        AudioFramePacketTranslation t = {.mPacket = k};
        size = sizeof t;
        s = AudioFileGetProperty(f, kAudioFilePropertyPacketToFrame, &size, &t);
        printf("  packet %lld starts at frame %s %lld;", k, code(s).UTF8String, t.mFrame);
        t = (AudioFramePacketTranslation){.mFrame = t.mFrame + 77};
        size = sizeof t;
        s = AudioFileGetProperty(f, kAudioFilePropertyFrameToPacket, &size, &t);
        printf(" 77 on: %s %lld+%u;", code(s).UTF8String, t.mPacket, t.mFrameOffsetInPacket);
        if (k > 9) { /* (from the second page on macOS counts the pages' own bytes too, though not in the sound's size) */
            printf("\n");
            continue;
        }
        AudioBytePacketTranslation b = {.mPacket = k};
        size = sizeof b;
        s = AudioFileGetProperty(f, kAudioFilePropertyPacketToByte, &size, &b);
        printf(" byte %s %lld\n", code(s).UTF8String, b.mByte);
    }
    AudioFileClose(f);
}

#pragma mark Decoded

static void
test_extended(NSURL *url, bool seeks)
{
    ExtAudioFileRef f = NULL;
    OSStatus s = ExtAudioFileOpenURL((__bridge CFURLRef)url, &f);
    printf("ExtAudioFile %s: %s", url.lastPathComponent.UTF8String, code(s).UTF8String);
    if (s) {
        printf("\n");
        return;
    }
    AudioStreamBasicDescription a = {0};
    SInt64 length = 0;
    UInt32 size = sizeof a, eight = 8;
    ExtAudioFileGetProperty(f, kExtAudioFileProperty_FileDataFormat, &size, &a);
    ExtAudioFileGetProperty(f, kExtAudioFileProperty_FileLengthFrames, &eight, &length);
    UInt32 channels = a.mChannelsPerFrame;
    AudioStreamBasicDescription out = {a.mSampleRate, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 4 * channels, 1, 4 * channels, channels, 32, 0};
    s = ExtAudioFileSetProperty(f, kExtAudioFileProperty_ClientDataFormat, sizeof out, &out);
    static float b[4096 * 8];
    double sum = 0;
    SInt64 count = 0;
    for (;;) {
        UInt32 n = 1000;
        AudioBufferList list = {1, {{channels, n * 4 * channels, b}}};
        if (ExtAudioFileRead(f, &n, &list) || !n)
            break;
        for (UInt32 i = 0; i < n * channels; i++)
            sum += b[i] * b[i];
        count += n;
    }
    printf(" client %s, %lld frames, %lld read, level %.2f\n", code(s).UTF8String, length, count, sqrt(sum / (double)(count * channels)));
    static const SInt64 places[] = {0, 2000, 5000, 100};
    for (int i = 0; seeks && i < 4; i++) {
        UInt32 n = 300;
        AudioBufferList list = {1, {{channels, n * 4 * channels, b}}};
        s = ExtAudioFileSeek(f, places[i]);
        OSStatus r = ExtAudioFileRead(f, &n, &list);
        SInt64 now = 0;
        ExtAudioFileTell(f, &now);
        printf("  from %lld: %s %s %u, now at %lld\n", places[i], code(s).UTF8String, code(r).UTF8String, n, now);
    }
    ExtAudioFileDispose(f);
}

typedef struct {
    AudioFileID file;
    SInt64 at, end;
    UInt32 most;
    UInt8 bytes[8192];
    AudioStreamPacketDescription packets[32];
} Feed;

static OSStatus
feed(AudioConverterRef c, UInt32 *count, AudioBufferList *list, AudioStreamPacketDescription **described, void *user)
{
    Feed *in = user;
    UInt32 n = in->most, size = sizeof in->bytes;
    if (in->at + n > in->end)
        n = (UInt32)(in->end - in->at);
    AudioFileReadPacketData(in->file, false, &size, in->packets, in->at, &n, in->bytes);
    in->at += n;
    *count = n;
    list->mBuffers[0].mData = in->bytes;
    list->mBuffers[0].mDataByteSize = n ? size : 0;
    if (described)
        *described = in->packets;
    return noErr;
}

/* The converter by itself: it's given one packet or many at a time, and what the packets hold comes out. */
static void
test_converter(NSURL *url)
{
    Feed in = {0};
    AudioStreamBasicDescription a = {0};
    UInt32 size = sizeof a;
    AudioFileOpenURL((__bridge CFURLRef)url, kAudioFileReadPermission, 0, &in.file);
    AudioFileGetProperty(in.file, kAudioFilePropertyDataFormat, &size, &a);
    UInt32 channels = a.mChannelsPerFrame;
    AudioStreamBasicDescription out = {a.mSampleRate, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 4 * channels, 1, 4 * channels, channels, 32, 0};
    UInt8 cookie[8192];
    UInt32 cookieSize = sizeof cookie;
    AudioFileGetProperty(in.file, kAudioFilePropertyMagicCookieData, &cookieSize, cookie);
    for (int most = 1; most <= 8; most += 7) {
        AudioConverterRef c = NULL;
        OSStatus made = AudioConverterNew(&a, &out, &c), set = AudioConverterSetProperty(c, kAudioConverterDecompressionMagicCookie, cookieSize, cookie);
        UInt32 largest = 0;
        size = 4;
        OSStatus told = AudioConverterGetProperty(c, kAudioConverterPropertyMaximumInputPacketSize, &size, &largest);
        for (int again = 0; again < 2; again++) {
            in.at = 0, in.most = (UInt32)most, in.end = 8; /* (in the first page) */
            static float b[1000 * 8];
            UInt64 total = 0;
            OSStatus s;
            double sum = 0;
            for (;;) {
                UInt32 n = 333;
                AudioBufferList list = {1, {{channels, n * 4 * channels, b}}};
                s = AudioConverterFillComplexBuffer(c, feed, &in, &n, &list, NULL);
                if (s || !n)
                    break;
                for (UInt32 i = 0; i < n * channels; i++)
                    sum += b[i] * b[i];
                total += n;
            }
            printf("converter %s, %d at a time: %s %s, largest %s %u, %llu frames %s, level %.2f\n", url.lastPathComponent.UTF8String, most, code(made).UTF8String,
                   code(set).UTF8String, code(told).UTF8String, largest, total, code(s).UTF8String, total ? sqrt(sum / (double)(total * channels)) : 0);
            AudioConverterReset(c);
        }
        AudioConverterDispose(c);
    }
    AudioFileClose(in.file);
}

#pragma mark A stream

static SInt64 streamPackets, streamBytes;

static void
stream_property(void *user, AudioFileStreamID stream, AudioFileStreamPropertyID property, AudioFileStreamPropertyFlags *flags)
{
    /* (what the headers name; macOS tells of more) */
    static const AudioFileStreamPropertyID known[] = {kAudioFileStreamProperty_FileFormat, kAudioFileStreamProperty_DataFormat, kAudioFileStreamProperty_MagicCookieData,
        kAudioFileStreamProperty_FormatList, kAudioFileStreamProperty_ChannelLayout, kAudioFileStreamProperty_DataOffset, kAudioFileStreamProperty_AudioDataPacketCount,
        kAudioFileStreamProperty_PacketTableInfo, kAudioFileStreamProperty_ReadyToProducePackets};
    for (size_t i = 0; i < sizeof known / sizeof *known; i++)
        if (known[i] == property) {
            UInt32 size = 0;
            Boolean writable = 0;
            OSStatus s = AudioFileStreamGetPropertyInfo(stream, property, &size, &writable);
            NSMutableData *d = [NSMutableData dataWithLength:size];
            OSStatus g = AudioFileStreamGetProperty(stream, property, &size, d.mutableBytes);
            if (property == kAudioFileStreamProperty_FormatList) /* (its last four bytes aren't set) */
                size -= 4;
            printf("  %s: %s %s %u %08x\n", code((OSStatus)property).UTF8String, code(s).UTF8String, code(g).UTF8String, size, hash(d.bytes, size));
        }
}

static void
stream_packets(void *user, UInt32 bytes, UInt32 count, const void *data, AudioStreamPacketDescription *p)
{
    printf("  %u packets, %u bytes %08x: %lld+%u/%u to %lld+%u/%u\n", count, bytes, hash(data, bytes), p[0].mStartOffset, p[0].mDataByteSize,
           p[0].mVariableFramesInPacket, p[count - 1].mStartOffset, p[count - 1].mDataByteSize, p[count - 1].mVariableFramesInPacket);
    streamPackets += count, streamBytes += bytes;
}

static void
test_stream(NSString *name, NSData *data, UInt32 step, AudioFileTypeID hint)
{
    printf("stream %s, %u bytes at a time\n", name.UTF8String, step);
    AudioFileStreamID stream = NULL;
    streamPackets = streamBytes = 0;
    OSStatus s = AudioFileStreamOpen(NULL, stream_property, stream_packets, hint, &stream);
    for (NSUInteger at = 0; !s && at < data.length; at += step)
        s = AudioFileStreamParseBytes(stream, (UInt32)MIN((NSUInteger)step, data.length - at), (const UInt8 *)data.bytes + at, 0);
    SInt64 offset = 0;
    AudioFileStreamSeekFlags flags = 0;
    OSStatus seek = AudioFileStreamSeek(stream, 5, &offset, &flags);
    printf("  %s, %lld packets, %lld bytes; packet 5 by %s %lld, flags %u\n", code(s).UTF8String, streamPackets, streamBytes, code(seek).UTF8String, offset, flags);
    AudioFileStreamClose(stream);
}

#pragma mark What is known of the type

static void
test_types(void)
{
    AudioFileTypeID type = OggType;
    static const struct {
        AudioFilePropertyID id;
        const char *name;
    } asked[] = {{kAudioFileGlobalInfo_FileTypeName, "name"}, {kAudioFileGlobalInfo_ExtensionsForType, "extensions"}, {kAudioFileGlobalInfo_UTIsForType, "types"},
                 {kAudioFileGlobalInfo_MIMETypesForType, "MIME types"}};
    for (int i = 0; i < 4; i++) {
        CFTypeRef o = NULL;
        UInt32 size = sizeof o;
        OSStatus s = AudioFileGetGlobalInfo(asked[i].id, sizeof type, &type, &size, &o);
        id value = CFBridgingRelease(o);
        printf("%s: %s %s\n", asked[i].name, code(s).UTF8String, [value isKindOfClass:NSArray.class] ? [value componentsJoinedByString:@" "].UTF8String : [value description].UTF8String);
    }
    for (NSArray *q in @[ @[ @"text", @"ogg" ], @[ @"text", @"oga" ], @[ @"text", @"opus" ], @[ @"tuti", @"org.xiph.ogg-audio" ], @[ @"tmim", @"audio/ogg" ] ]) {
        CFStringRef text = (__bridge CFStringRef)q[1];
        UInt32 found[8], size = sizeof found, id = CFSwapInt32BigToHost(*(const UInt32 *)[q[0] UTF8String]);
        OSStatus s = AudioFileGetGlobalInfo(id, sizeof text, &text, &size, found);
        printf("%s: %s", [q[1] UTF8String], code(s).UTF8String);
        for (UInt32 i = 0; i < size / 4; i++)
            printf(" %s", code((OSStatus)found[i]).UTF8String);
        printf("\n");
    }
    UInt32 ids[16], size = sizeof ids;
    AudioFileGetGlobalInfo(kAudioFileGlobalInfo_AvailableFormatIDs, sizeof type, &type, &size, ids);
    for (UInt32 i = 0; i < size / 4; i++) {
        AudioFileTypeAndFormatID q = {type, ids[i]};
        AudioStreamBasicDescription a[4];
        UInt32 room = sizeof a;
        OSStatus s = AudioFileGetGlobalInfo(kAudioFileGlobalInfo_AvailableStreamDescriptionsForFormat, sizeof q, &q, &room, a);
        printf("holds %s: %s ", code((OSStatus)ids[i]).UTF8String, code(s).UTF8String);
        print_format(a);
    }
    for (UInt32 channels = 1; channels <= 8; channels++) {
        AudioStreamBasicDescription a = {44100, Vorbis, 0, 0, 0, 0, channels, 0, 0};
        CFStringRef name = NULL;
        size = sizeof name;
        OSStatus s = AudioFormatGetProperty(kAudioFormatProperty_FormatName, sizeof a, &a, &size, &name);
        UInt32 varies = 9;
        size = 4;
        OSStatus v = AudioFormatGetProperty(kAudioFormatProperty_FormatIsVBR, sizeof a, &a, &size, &varies);
        AudioStreamBasicDescription out = {44100, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 4 * channels, 1, 4 * channels, channels, 32, 0};
        AudioConverterRef c = NULL;
        OSStatus made = AudioConverterNew(&a, &out, &c);
        AudioChannelLayout l = {0};
        size = sizeof l;
        OSStatus got = c ? AudioConverterGetProperty(c, kAudioConverterInputChannelLayout, &size, &l) : 0;
        printf("vorbis, %u: %s %s, varies %s %u, converter %s, layout %s %x\n", channels, code(s).UTF8String, [CFBridgingRelease(name) UTF8String], code(v).UTF8String,
               varies, code(made).UTF8String, code(got).UTF8String, l.mChannelLayoutTag);
        if (c)
            AudioConverterDispose(c);
    }
}

#pragma mark AVFoundation

static NSString *
time_text(CMTime t)
{
    return [NSString stringWithFormat:@"%lld/%d", t.value, t.timescale];
}

static void
read_out(AVAsset *asset, AVAssetTrack *track, NSDictionary *settings, const char *what)
{
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:NULL];
    AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:track outputSettings:settings];
    [reader addOutput:output];
    [reader startReading];
    NSInteger samples = 0, bytes = 0;
    NSString *first = nil;
    double sums[8] = {0};
    UInt32 channels = 0;
    NSString *layout = @"";
    CMSampleBufferRef b;
    while ((b = [output copyNextSampleBuffer])) {
        NSInteger n = CMSampleBufferGetNumSamples(b);
        if (!first && n) {
            first = time_text(CMSampleBufferGetPresentationTimeStamp(b));
            CMFormatDescriptionRef format = CMSampleBufferGetFormatDescription(b);
            channels = CMAudioFormatDescriptionGetStreamBasicDescription(format)->mChannelsPerFrame;
            size_t size = 0;
            const AudioChannelLayout *l = CMAudioFormatDescriptionGetChannelLayout(format, &size);
            layout = [NSString stringWithFormat:@"%zu %x", size, l ? l->mChannelLayoutTag : 0];
        }
        CMBlockBufferRef data = CMSampleBufferGetDataBuffer(b);
        if (settings && data) {
            NSMutableData *d = [NSMutableData dataWithLength:CMBlockBufferGetDataLength(data)];
            CMBlockBufferCopyDataBytes(data, 0, d.length, d.mutableBytes);
            const float *v = d.bytes;
            for (NSUInteger i = 0; i < d.length / 4; i++)
                sums[i % channels] += v[i] * v[i];
        }
        samples += n;
        bytes += (NSInteger)CMSampleBufferGetTotalSampleSize(b);
        CFRelease(b);
    }
    printf("    %s: status %ld, %ld samples, %ld bytes, from %s, %u channels, layout %s, levels", what, (long)reader.status, samples, bytes, first.UTF8String, channels,
           layout.UTF8String);
    for (UInt32 c = 0; settings && c < channels; c++)
        printf(" %.2f", sqrt(sums[c] / (double)MAX(samples, 1)));
    printf("\n");
}

static NSDictionary *
floats(int channels)
{
    NSMutableDictionary *d = [@{AVFormatIDKey : @(kAudioFormatLinearPCM), AVLinearPCMIsFloatKey : @YES, AVLinearPCMBitDepthKey : @32,
                                AVLinearPCMIsBigEndianKey : @NO, AVLinearPCMIsNonInterleaved : @NO} mutableCopy];
    if (channels)
        d[AVNumberOfChannelsKey] = @(channels);
    return d;
}

static void
test_asset(NSURL *url, bool guessed, bool decodes)
{
    for (int precise = guessed ? 0 : 1; precise < 2; precise++) {
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:precise ? @{AVURLAssetPreferPreciseDurationAndTimingKey : @YES} : nil];
        printf("%s%s: %s, precise %d, playable %d, readable %d, %lu tracks\n", url.lastPathComponent.UTF8String, precise ? ", precise" : "", time_text(asset.duration).UTF8String,
               asset.providesPreciseDurationAndTiming, asset.playable, asset.readable, asset.tracks.count);
        AVAssetTrack *track = asset.tracks.firstObject;
        if (!track)
            continue;
        printf("    %s, %s + %s, scale %d, %lu segments, rate %.0f, format %s\n", track.mediaType.UTF8String, time_text(track.timeRange.start).UTF8String,
               time_text(track.timeRange.duration).UTF8String, track.naturalTimeScale, track.segments.count, track.estimatedDataRate,
               code((OSStatus)CMFormatDescriptionGetMediaSubType((__bridge CMFormatDescriptionRef)track.formatDescriptions[0])).UTF8String);
        if (precise) {
            printf("    metadata in %s\n", [asset.availableMetadataFormats componentsJoinedByString:@" "].UTF8String);
            for (AVMetadataItem *item in asset.metadata)
                printf("      %s (%s) = %s\n", item.identifier.UTF8String, item.commonKey.UTF8String, [item.value description].UTF8String);
        }
        read_out(asset, track, nil, "as stored");
        if (decodes)
            read_out(asset, track, floats(0), "as floats");
    }
}

static void
test_audio_file(NSURL *url)
{
    NSError *error = nil;
    AVAudioFile *f = [[AVAudioFile alloc] initForReading:url error:&error];
    printf("AVAudioFile %s: %lld frames, %ld\n", url.lastPathComponent.UTF8String, f.length, (long)error.code);
    if (!f)
        return;
    NSString *text = f.fileFormat.description;
    printf("  %s\n  settings %s\n", [text substringFromIndex:[text rangeOfString:@": "].location + 2].UTF8String,
           [[f.fileFormat.settings.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
    AVAudioPCMBuffer *b = [[AVAudioPCMBuffer alloc] initWithPCMFormat:f.processingFormat frameCapacity:1024];
    AVAudioFramePosition count = 0;
    while (f.framePosition < f.length && [f readIntoBuffer:b error:NULL] && b.frameLength)
        count += b.frameLength;
    printf("  read %lld, at %lld\n", count, f.framePosition);
}

/* Six channels of different levels in a WAVE file that says which they are. */
static NSURL *
many_channels(NSString *name, AudioFileTypeID type, UInt32 channels, AudioChannelLayoutTag tag)
{
    NSURL *url = [NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]];
    AudioStreamBasicDescription a = {48000, kAudioFormatLinearPCM, kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked, 2 * channels, 1, 2 * channels, channels, 16, 0};
    AudioFileID f = NULL;
    AudioFileCreateWithURL((__bridge CFURLRef)url, type, &a, kAudioFileFlags_EraseFile, &f);
    AudioChannelLayout l = {.mChannelLayoutTag = tag};
    if (tag)
        AudioFileSetProperty(f, kAudioFilePropertyChannelLayout, sizeof l, &l);
    NSMutableData *d = [NSMutableData dataWithLength:12000 * 2 * channels];
    int16_t *v = d.mutableBytes;
    for (UInt32 i = 0; i < 12000; i++)
        for (UInt32 c = 0; c < channels; c++)
            v[i * channels + c] = (int16_t)(1500 * (c + 1) * sin(i * 0.02 * (c + 1)));
    UInt32 n = (UInt32)d.length;
    AudioFileWriteBytes(f, false, 0, &n, d.bytes);
    AudioFileClose(f);
    return url;
}

static void
test_channels(void)
{
    NSArray *files = @[ many_channels(@"six.wav", kAudioFileWAVEType, 6, kAudioChannelLayoutTag_WAVE_5_1_A), many_channels(@"five.wav", kAudioFileWAVEType, 5, kAudioChannelLayoutTag_WAVE_5_0_A),
                        many_channels(@"three.wav", kAudioFileWAVEType, 3, kAudioChannelLayoutTag_WAVE_3_0) ];
    for (NSURL *url in files) {
        AVURLAsset *asset = [AVURLAsset URLAssetWithURL:url options:nil];
        AVAssetTrack *track = asset.tracks.firstObject;
        printf("%s\n", url.lastPathComponent.UTF8String);
        read_out(asset, track, floats(0), "all channels");
        read_out(asset, track, floats(2), "stereo");
        read_out(asset, track, floats(1), "mono");
    }
}

#pragma mark Only Finch's

/* Where macOS does less. */
static int
finch_alone(NSDictionary<NSString *, NSData *> *files)
{
    int failed = 0;
#define CHECK(what, x) (printf("%s %s\n", (x) ? "ok  " : "FAIL", what), failed += !(x))
    /* all of the Vorbis file is read, its tone from the first frame: 0.02 of 0.4 loud for an eighth of the time */
    ExtAudioFileRef f = NULL;
    NSURL *url = write_data(@"alone.ogg", files[@"vorbis.ogg"]);
    ExtAudioFileOpenURL((__bridge CFURLRef)url, &f);
    AudioStreamBasicDescription out = {8000, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 4, 1, 4, 1, 32, 0};
    ExtAudioFileSetProperty(f, kExtAudioFileProperty_ClientDataFormat, sizeof out, &out);
    static float all[16384], part[512];
    UInt32 n = 16384;
    AudioBufferList list = {1, {{1, sizeof all, all}}};
    ExtAudioFileRead(f, &n, &list);
    UInt32 loud = 0;
    while (loud < n && fabsf(all[loud]) < 0.1f)
        loud++;
    CHECK("the loud part of the tone starts where it was put", n == 9528 && loud > 990 && loud < 1010);
    float worst = 0;
    for (SInt64 at = 3000; at < 9000; at += 777) {
        UInt32 m = 512;
        AudioBufferList one = {1, {{1, sizeof part, part}}};
        ExtAudioFileSeek(f, at);
        ExtAudioFileRead(f, &m, &one);
        for (UInt32 i = 0; i < m; i++)
            worst = fmaxf(worst, fabsf(part[i] - all[at + i]));
    }
    CHECK("a seek comes to the same sound", worst < 1e-5f);
    ExtAudioFileDispose(f);

    /* a file that ends in the middle of a page */
    NSData *whole = files[@"vorbis.ogg"];
    url = write_data(@"cut.ogg", [whole subdataWithRange:NSMakeRange(0, whole.length - 400)]);
    AudioFileID cut = NULL;
    UInt64 packets = 0;
    UInt32 size = sizeof packets;
    AudioFileOpenURL((__bridge CFURLRef)url, kAudioFileReadPermission, 0, &cut);
    AudioFileGetProperty(cut, kAudioFilePropertyAudioDataPacketCount, &size, &packets);
    AudioFilePacketTableInfo info = {0};
    size = sizeof info;
    AudioFileGetProperty(cut, kAudioFilePropertyPacketTableInfo, &size, &info);
    printf("     %llu packets, %lld frames\n", packets, info.mNumberValidFrames);
    CHECK("what there is of a cut file counts", packets > 24 && packets < 35 && info.mNumberValidFrames == (SInt64)(packets - 1) * 256);
    AudioFileClose(cut);
    return failed;
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        Dl_info where;
        if (dladdr(AudioFileOpenURL, &where))
            fprintf(stderr, "AudioToolbox: %s\n", where.dli_fname);
        if (dladdr((__bridge void *)AVURLAsset.class, &where))
            fprintf(stderr, "AVFoundation: %s\n", where.dli_fname);
        setvbuf(stdout, NULL, _IONBF, 0);
        folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-ogg-%d", getpid()]];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:nil];
        NSData *vorbis = sample(ogg_vorbis), *opus = sample(ogg_opus), *flac = sample(ogg_flac);
        if (argc > 1 && !strcmp(argv[1], "--finch")) {
            int failed = finch_alone(@{@"vorbis.ogg" : vorbis});
            [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
            return failed != 0;
        }
        test_types();

        /* after the end of a stream another starts; a stream of something else comes between */
        NSMutableData *chained = [opus mutableCopy], *between = [NSMutableData data];
        [chained appendData:made_opus(@[ @0x78, @0x78 ], 960, 1920, @[])];
        NSRange second = [opus rangeOfData:[NSData dataWithBytes:"OggS" length:4] options:0 range:NSMakeRange(4, opus.length - 4)];
        [between appendData:[opus subdataWithRange:NSMakeRange(0, second.location)]];
        [between appendData:page(0, 5, 1234, 0, @[ [NSData dataWithBytes:"other" length:5] ])];
        [between appendData:[opus subdataWithRange:NSMakeRange(second.location, opus.length - second.location)]];
        NSArray *list = @[ @"TITLE=A title", @"artist=Someone", @"ALBUM=An album", @"Composer=Someone else", @"GENRE=Tones", @"DATE=2026-12-27", @"TRACKNUMBER=3",
                           @"COPYRIGHT=None", @"ISRC=XX0000000000", @"COMMENT=A comment", @"DESCRIPTION=A description", @"EMPTY=" ];
        /* packets of every length: 10, 20, 40, 60, 2.5, 5 milliseconds, and two or more in one */
        NSArray *kinds = @[ @0x00, @0x08, @0x10, @0x18, @0x60, @0x68, @0x80, @0x88, @0x90, @0x98, @0x01, @0x9a, @0x83, @0xfb ];
        NSArray<NSURL *> *files = @[
            write_data(@"vorbis.ogg", vorbis), write_data(@"opus.opus", opus), write_data(@"flac.oga", flac), write_data(@"chained.ogg", chained),
            write_data(@"between.ogg", between), write_data(@"lengths.opus", made_opus(kinds, 13000, 19320, list)),
            write_data(@"later.opus", made_opus(kinds, 100000, 110000, @[])), write_data(@"trimmed.opus", made_opus(kinds, 10000, 15000, @[])),
        ];
        for (NSURL *url in files)
            test_file(url);
        NSMutableData *surround = [NSMutableData dataWithData:page(2, 0, 1, 0, @[ opus_head(6, 312, 1) ])];
        [surround appendData:page(0, 0, 1, 1, @[ tags(@"finch", @[]) ])];
        test_file(write_data(@"surround.opus", surround));

        for (int i = 0; i < 5; i++)
            test_extended(files[(NSUInteger)i], i == 1);
        for (int i = 0; i < 2; i++)
            test_converter(files[(NSUInteger)i]);
        test_stream(@"vorbis", vorbis, 500, OggType);
        test_stream(@"opus", opus, 100000, 0);
        test_stream(@"flac", flac, 100, 0);
        for (int i = 0; i < 3; i++)
            test_audio_file(files[(NSUInteger)i]);
        test_asset(files[0], false, true);
        test_asset(files[1], true, true);
        test_asset(files[2], true, true);
        test_asset(files[5], false, false);
        test_channels();
        [NSFileManager.defaultManager removeItemAtPath:folder error:nil];
    }
    return 0;
}
