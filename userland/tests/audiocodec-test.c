/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Compressed audio in AudioToolbox, compared with macOS: AudioConverter to and from AAC,
   Apple Lossless, FLAC and Opus, and from MP3; the files that hold them, through AudioFile,
   ExtAudioFile and AudioFileStream. Two encoders needn't make the same bytes, so for those
   that lose something the packets' count and timing are compared, and that what's read back
   is the sound that was written, at the right place. */
#include "audiocodec-mp3.h"
#include <AudioToolbox/AudioToolbox.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { Most = 96000 };
static float sound[Most * 2], heard[Most * 2 + 20000];

static const char *
code(OSStatus s)
{
    static char text[4][16];
    static int next;
    char *t = text[next++ & 3];
    UInt32 u = (UInt32)s;
    if (s && (u >> 24) >= 32 && (u >> 24) < 127)
        snprintf(t, 16, "'%c%c%c%c'", (int)(u >> 24), (int)(u >> 16 & 255), (int)(u >> 8 & 255), (int)(u & 255));
    else
        snprintf(t, 16, "%d", (int)s);
    return t;
}

/* A sweep whose every part differs, louder on the right. */
static void
make_sound(double rate, UInt32 channels)
{
    for (int i = 0; i < Most; i++)
        for (UInt32 c = 0; c < channels; c++) {
            double t = i / rate;
            sound[(UInt32)i * channels + c] = (float)(0.3 * sin(2 * M_PI * (200 + 700 * t) * t) * (1 + 0.3 * c));
        }
}

/* How much later some of the sound is in what was heard, which starts at the frame skipped to; and how near it is, in decibels. */
static int
find(const float *in, int count, UInt32 channels, int from, int skipped, double *decibels)
{
    double best = 1e30, power = 0;
    int place = 0;
    for (int i = 0; i < 400; i++)
        power += sound[(UInt32)(from + i) * channels] * (double)sound[(UInt32)(from + i) * channels];
    for (int lag = -3000; lag < 3000; lag++) {
        double e = 0;
        int at = from - skipped + lag;
        if (at < 0 || at + 400 > count)
            continue;
        for (int i = 0; i < 400 && e < best; i++) {
            double d = in[(UInt32)(at + i) * channels] - sound[(UInt32)(from + i) * channels];
            e += d * d;
        }
        if (e < best)
            best = e, place = lag;
    }
    *decibels = best > 0 ? 10 * log10(power / best) : 200;
    return place;
}

static AudioStreamBasicDescription
floats(double rate, UInt32 channels)
{
    return (AudioStreamBasicDescription){rate, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 4 * channels, 1, 4 * channels, channels, 32, 0};
}

static void
print_format(const AudioStreamBasicDescription *a)
{
    printf("%g %s flags %x bytes %u/%u frames %u channels %u bits %u", a->mSampleRate, code((OSStatus)a->mFormatID), a->mFormatFlags, a->mBytesPerPacket,
           a->mBytesPerFrame, a->mFramesPerPacket, a->mChannelsPerFrame, a->mBitsPerChannel);
}

/* --- converters --- */

static struct {
    int at, total;
    UInt32 channels;
} source;

static OSStatus
give_sound(AudioConverterRef c, UInt32 *n, AudioBufferList *b, AudioStreamPacketDescription **d, void *user)
{
    (void)c, (void)d, (void)user;
    if (*n > (UInt32)(source.total - source.at))
        *n = (UInt32)(source.total - source.at);
    b->mBuffers[0].mData = sound + (UInt32)source.at * source.channels;
    b->mBuffers[0].mDataByteSize = *n * 4 * source.channels;
    source.at += *n;
    return noErr;
}

static struct {
    UInt8 *bytes[1000];
    AudioStreamPacketDescription packet[1000];
    int count, at, stop, calls;
    OSStatus at_stop;
} packets;

static OSStatus
give_packet(AudioConverterRef c, UInt32 *n, AudioBufferList *b, AudioStreamPacketDescription **d, void *user)
{
    (void)c, (void)user;
    packets.calls++;
    if (packets.at >= packets.stop) {
        *n = 0;
        return packets.at_stop;
    }
    *n = 1;
    b->mBuffers[0].mData = packets.bytes[packets.at];
    b->mBuffers[0].mDataByteSize = packets.packet[packets.at].mDataByteSize;
    if (d)
        *d = &packets.packet[packets.at];
    packets.at++;
    return noErr;
}

static void
print_property(AudioConverterRef c, const char *name, AudioConverterPropertyID id)
{
    UInt32 size = 0, value[128] = {0};
    Boolean writable = 9;
    OSStatus e = AudioConverterGetPropertyInfo(c, id, &size, &writable);
    printf(" %s", name);
    if (e) {
        printf(" %s", code(e));
        return;
    }
    if (size > sizeof value)
        size = sizeof value;
    e = AudioConverterGetProperty(c, id, &size, value);
    printf(" %s", e ? code(e) : "");
    for (UInt32 i = 0; !e && i < size / 4 && i < 4; i++)
        printf("%s%u", i ? "," : "", value[i]);
}

static void
test_converter(UInt32 id, double rate, UInt32 channels, UInt32 flags, UInt32 frames, int total, double wanted)
{
    AudioStreamBasicDescription in = floats(rate, channels), out = {rate, id, flags, 0, frames, 0, channels, 0, 0};
    UInt32 size = sizeof out;
    OSStatus e = AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, NULL, &size, &out);
    AudioConverterRef encoder = NULL, decoder = NULL;
    make_sound(rate, channels);
    printf("%s %g x%u: info %s ", code((OSStatus)id), rate, channels, code(e));
    print_format(&out);
    e = AudioConverterNew(&in, &out, &encoder);
    printf("\n  new %s", code(e));
    if (e) {
        printf("\n");
        return;
    }
    print_property(encoder, "in", kAudioConverterPropertyMaximumInputPacketSize);
    print_property(encoder, "out", kAudioConverterPropertyMaximumOutputPacketSize);
    print_property(encoder, "rate", kAudioConverterEncodeBitRate);
    print_property(encoder, "quality", kAudioConverterCodecQuality);
    print_property(encoder, "prime", kAudioConverterPrimeInfo);
    print_property(encoder, "least", kAudioConverterPropertyMinimumOutputBufferSize);
    source.at = 0, source.total = total, source.channels = channels;
    packets.count = 0;
    UInt32 most = 0, varying = 0;
    size = sizeof most;
    AudioConverterGetProperty(encoder, kAudioConverterPropertyMaximumOutputPacketSize, &size, &most);
    UInt8 *room = malloc(most * 3);
    for (;;) {
        AudioStreamPacketDescription d[3];
        AudioBufferList b = {1, {{channels, most * 3, room}}};
        UInt32 n = 3;
        e = AudioConverterFillComplexBuffer(encoder, give_sound, NULL, &n, &b, d);
        for (UInt32 i = 0; i < n; i++) {
            packets.bytes[packets.count] = malloc(d[i].mDataByteSize);
            memcpy(packets.bytes[packets.count], room + d[i].mStartOffset, d[i].mDataByteSize);
            varying += d[i].mVariableFramesInPacket;
            d[i].mStartOffset = 0;
            packets.packet[packets.count++] = d[i];
        }
        if (e || !n)
            break;
    }
    printf("\n  encoded %s packets %d varying %u", code(e), packets.count, varying);
    print_property(encoder, "prime", kAudioConverterPrimeInfo);
    UInt8 cookie[512];
    UInt32 cookieSize = sizeof cookie;
    e = AudioConverterGetProperty(encoder, kAudioConverterCompressionMagicCookie, &cookieSize, cookie);
    printf(" cookie %s %u\n", code(e), e ? 0 : cookieSize);
    AudioConverterPrimeInfo prime = {0, 0};
    size = sizeof prime;
    AudioConverterGetProperty(encoder, kAudioConverterPrimeInfo, &size, &prime);
    AudioConverterDispose(encoder);
    free(room);

    /* all of it; then a pause (an error from the callback) after two packets */
    for (int pass = 0; pass < 2; pass++) {
        int got = 0;
        packets.at = packets.calls = 0;
        packets.stop = pass ? 2 : packets.count, packets.at_stop = pass ? 'wait' : noErr;
        printf("  decode");
        e = AudioConverterNew(&out, &in, &decoder);
        if (!e && cookieSize)
            e = AudioConverterSetProperty(decoder, kAudioConverterDecompressionMagicCookie, cookieSize, cookie);
        printf(" %s", code(e));
        if (!pass) {
            print_property(decoder, "least", kAudioConverterPropertyMinimumOutputBufferSize);
            print_property(decoder, "out", kAudioConverterPropertyMaximumOutputPacketSize);
            print_property(decoder, "prime", kAudioConverterPrimeInfo);
        }
        for (;;) {
            UInt32 n = 5000;
            AudioBufferList b = {1, {{channels, n * 4 * channels, heard + (UInt32)got * channels}}};
            e = AudioConverterFillComplexBuffer(decoder, give_packet, NULL, &n, &b, NULL);
            got += n;
            if (e == 'wait') {
                printf(" paused at %d", got);
                packets.stop = packets.count, packets.at_stop = noErr;
                continue;
            }
            if (e || !n || got > Most)
                break;
        }
        double decibels;
        int place = find(heard, got, channels, total / 2, 0, &decibels);
        printf(" frames %d end %s; sound at %d, %s\n", got, code(e), id == kAudioFormatOpus ? place / 4 * 4 : place, decibels > wanted ? "good" : "bad");
        if (decibels <= wanted)
            printf("    %.1f dB, not %.0f\n", decibels, wanted);
        AudioConverterDispose(decoder);
    }
    for (int i = 0; i < packets.count; i++)
        free(packets.bytes[i]);
}

static void
test_refused(void)
{
    AudioStreamBasicDescription pcm = floats(44100, 2);
    AudioStreamBasicDescription aac = {44100, kAudioFormatMPEG4AAC, 0, 0, 1024, 0, 2, 0, 0}, alac = {44100, kAudioFormatAppleLossless, 1, 0, 4096, 0, 2, 0, 0};
    AudioStreamBasicDescription mp3 = {44100, kAudioFormatMPEGLayer3, 0, 0, 1152, 0, 2, 0, 0}, opus = {44100, kAudioFormatOpus, 0, 0, 882, 0, 2, 0, 0};
    AudioStreamBasicDescription high = {96000, kAudioFormatMPEG4AAC, 0, 0, 1024, 0, 2, 0, 0}, blank = {0, kAudioFormatMPEG4AAC, 0, 0, 0, 0, 2, 0, 0};
    AudioConverterRef c = NULL, d = NULL;
    printf("refused: aac to alac %s,", code(AudioConverterNew(&aac, &alac, &c)));
    printf(" to mp3 %s,", code(AudioConverterNew(&pcm, &mp3, &c)));
    printf(" opus at 44100 %s,", code(AudioConverterNew(&pcm, &opus, &c)));
    printf(" aac at 96000 %s\n", code(AudioConverterNew(&pcm, &high, &c)));
    OSStatus e = AudioConverterNew(&pcm, &blank, &c);
    AudioStreamBasicDescription now = {0};
    UInt32 size = sizeof now;
    if (!e)
        e = AudioConverterGetProperty(c, kAudioConverterCurrentOutputStreamDescription, &size, &now);
    printf("filled in: %s ", code(e));
    print_format(&now);
    AudioConverterDispose(c);
    printf("\nbit rates %s:", code(AudioConverterNew(&pcm, &aac, &d)));
    c = d;
    static const UInt32 rates[] = {64000, 100000, 320000, 63999, 320001};
    for (int i = 0; i < 5; i++) {
        UInt32 got = 0;
        printf(" %u %s", rates[i], code(AudioConverterSetProperty(c, kAudioConverterEncodeBitRate, 4, &rates[i])));
        size = sizeof got;
        AudioConverterGetProperty(c, kAudioConverterEncodeBitRate, &size, &got);
        if (i < 3)
            printf(" (%u)", got);
    }
    AudioConverterDispose(c);
    AudioConverterNew(&pcm, &aac, &c);
    AudioValueRange list[64];
    AudioConverterGetPropertyInfo(c, kAudioConverterApplicableEncodeBitRates, &size, NULL);
    e = AudioConverterGetProperty(c, kAudioConverterApplicableEncodeBitRates, &size, list);
    printf("\napplicable %s:", code(e));
    for (UInt32 i = 0; !e && i < size / sizeof *list; i++)
        printf(" %g", list[i].mMaximum);
    AudioConverterDispose(c);
    printf("\n");
}

/* --- files --- */

static char folder[64];

static CFURLRef
place(const char *name)
{
    char path[128];
    snprintf(path, sizeof path, "%s/%s", folder, name);
    return CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), false);
}

static void
describe_file(CFURLRef url, bool lossless)
{
    AudioFileID f;
    OSStatus e = AudioFileOpenURL(url, kAudioFileReadPermission, 0, &f);
    printf("  open %s", code(e));
    if (e) {
        printf("\n");
        return;
    }
    AudioStreamBasicDescription a;
    AudioFilePacketTableInfo info = {0};
    UInt32 size = sizeof a, type = 0, depth = 0, upper = 0;
    UInt64 count = 0, bytes = 0;
    double seconds = 0;
    AudioFileGetProperty(f, kAudioFilePropertyDataFormat, &size, &a);
    size = 4, AudioFileGetProperty(f, kAudioFilePropertyFileFormat, &size, &type);
    printf(" %s ", code((OSStatus)type));
    print_format(&a);
    size = 8, AudioFileGetProperty(f, kAudioFilePropertyAudioDataPacketCount, &size, &count);
    size = 8, AudioFileGetProperty(f, kAudioFilePropertyAudioDataByteCount, &size, &bytes);
    size = 8, AudioFileGetProperty(f, kAudioFilePropertyEstimatedDuration, &size, &seconds);
    printf("\n  packets %llu lasting %.5f", count, seconds);
    size = sizeof info, e = AudioFileGetProperty(f, kAudioFilePropertyPacketTableInfo, &size, &info);
    printf(" table %s %lld,%d,%d", code(e), info.mNumberValidFrames, info.mPrimingFrames, info.mRemainderFrames);
    size = 4, e = AudioFileGetProperty(f, kAudioFilePropertySourceBitDepth, &size, &depth);
    printf(" depth %s %u", code(e), e ? 0 : depth);
    e = AudioFileGetPropertyInfo(f, kAudioFilePropertyMagicCookieData, &size, NULL);
    printf(" cookie %s %u", code(e), e ? 0 : size);
    AudioChannelLayout layout[4] = {{0}};
    e = AudioFileGetPropertyInfo(f, kAudioFilePropertyChannelLayout, &size, NULL);
    if (!e)
        e = AudioFileGetProperty(f, kAudioFilePropertyChannelLayout, &size, layout);
    printf(" layout %s %x", code(e), e ? 0 : layout->mChannelLayoutTag);
    UInt32 chunks[16];
    e = AudioFileGetPropertyInfo(f, kAudioFilePropertyChunkIDs, &size, NULL);
    if (!e)
        e = AudioFileGetProperty(f, kAudioFilePropertyChunkIDs, &size, chunks);
    printf(" chunks %s", code(e));
    for (UInt32 i = 0; !e && i < size / 4; i++)
        printf(" %s", code((OSStatus)chunks[i]));
    if (type == kAudioFileAAC_ADTSType) {
        size = 4, e = AudioFileGetProperty(f, kAudioFilePropertyPacketSizeUpperBound, &size, &upper);
        printf(" upper %u", upper);
    }

    /* the packets, one by one and together */
    UInt64 sum = 0;
    bool same = true;
    static UInt8 one[70000], many[70000];
    AudioStreamPacketDescription d[4];
    for (SInt64 i = 0; i < (SInt64)count; i++) {
        UInt32 n = 1, room = sizeof one;
        if (AudioFileReadPacketData(f, false, &room, d, i, &n, one) || n != 1)
            same = false;
        sum += d[0].mDataByteSize;
        if (d[0].mVariableFramesInPacket)
            same = false;
    }
    UInt32 n = 4, room = sizeof many;
    e = AudioFileReadPacketData(f, false, &room, d, (SInt64)count - 2, &n, many);
    if (n != 2 || (count && memcmp(many + d[1].mStartOffset, one + 0, d[1].mDataByteSize)))
        same = false;
    printf("\n  the last two %s %u, gap %lld; packets %s; %s bytes besides", code(e), n, d[1].mStartOffset - d[0].mDataByteSize, same ? "agree" : "differ",
           bytes == sum ? "no" : bytes == sum + 7 * count ? "7" : "other");
    AudioFramePacketTranslation t = {5000, 0, 0};
    size = sizeof t, e = AudioFileGetProperty(f, kAudioFilePropertyFrameToPacket, &size, &t);
    printf("; frame 5000 %s %lld+%u", code(e), t.mPacket, t.mFrameOffsetInPacket);
    AudioBytePacketTranslation b = {0, 0, 0, 0};
    size = sizeof b, e = AudioFileGetProperty(f, kAudioFilePropertyPacketToByte, &size, &b);
    printf(" byte %s %lld", code(e), b.mByte);
    if (lossless) {
        UInt32 longest = 0;
        size = 4, AudioFileGetProperty(f, kAudioFilePropertyMaximumPacketSize, &size, &longest);
        printf(" longest %s", longest && longest < a.mFramesPerPacket * a.mChannelsPerFrame * 4 ? "sensible" : "wrong");
    }
    printf("\n");
    AudioFileClose(f);
}

static void
read_file(CFURLRef url, UInt32 channels, double rate, double clientRate, int from, double wanted)
{
    ExtAudioFileRef x;
    SInt64 frames = 0, tell = 0;
    UInt32 size = sizeof frames;
    int got = 0;
    OSStatus e = ExtAudioFileOpenURL(url, &x);
    printf("  read %s", code(e));
    if (e) {
        printf("\n");
        return;
    }
    e = ExtAudioFileGetProperty(x, kExtAudioFileProperty_FileLengthFrames, &size, &frames);
    printf(" length %s %lld", code(e), frames);
    AudioStreamBasicDescription client = floats(clientRate, channels);
    printf(" client %s", code(ExtAudioFileSetProperty(x, kExtAudioFileProperty_ClientDataFormat, sizeof client, &client)));
    if (from)
        printf(" seek %s", code(ExtAudioFileSeek(x, from)));
    for (;;) {
        UInt32 n = 3000;
        AudioBufferList b = {1, {{channels, n * 4 * channels, heard + (UInt32)got * channels}}};
        e = ExtAudioFileRead(x, &n, &b);
        if (e || !n || got > Most)
            break;
        got += n;
        if (got == 3000 && clientRate == rate) {
            ExtAudioFileTell(x, &tell);
            printf(" at %lld", tell);
        }
    }
    if (clientRate == rate) {
        double decibels;
        int at = find(heard, got, channels, from + 5000, from, &decibels);
        printf(" frames %d end %s; sound at %d, %s\n", got, code(e), abs(at) < 4 ? 0 : at, decibels > wanted ? "good" : "bad");
    } else {
        double expected = (double)(frames - from) * clientRate / rate;
        printf(" at another rate %s end %s\n", fabs(got - expected) < 40 ? "as many" : "wrong", code(e));
    }
    ExtAudioFileDispose(x);
}

static void
test_file(const char *name, AudioFileTypeID type, UInt32 id, double rate, UInt32 channels, UInt32 flags, UInt32 perPacket, double wanted)
{
    AudioStreamBasicDescription format = {rate, id, flags, 0, perPacket, 0, channels, 0, 0};
    CFURLRef url = place(name);
    ExtAudioFileRef x = NULL;
    OSStatus e = ExtAudioFileCreateWithURL(url, type, &format, NULL, kAudioFileFlags_EraseFile, &x);
    printf("%s with %s: create %s", code((OSStatus)type), code((OSStatus)id), code(e));
    if (!e) {
        /* planes at the file's rate */
        AudioStreamBasicDescription client = {rate, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved, 4, 1, 4, channels, 32, 0};
        make_sound(rate, channels);
        printf(" client %s", code(ExtAudioFileSetProperty(x, kExtAudioFileProperty_ClientDataFormat, sizeof client, &client)));
        AudioConverterRef converter = NULL;
        UInt32 size = sizeof converter;
        ExtAudioFileGetProperty(x, kExtAudioFileProperty_AudioConverter, &size, &converter);
        if (id == kAudioFormatMPEG4AAC) {
            UInt32 bits = channels == 1 ? 48000 : 96000;
            CFArrayRef none = NULL;
            printf(" rate %s", code(AudioConverterSetProperty(converter, kAudioConverterEncodeBitRate, sizeof bits, &bits)));
            printf(" %s", code(ExtAudioFileSetProperty(x, kExtAudioFileProperty_ConverterConfig, sizeof none, &none)));
        }
        static float left[7000], right[7000];
        struct {
            UInt32 n;
            AudioBuffer b[2];
        } planes = {channels, {{1, 0, left}, {1, 0, right}}};
        for (int at = 0; at < 40000 && !e;) {
            UInt32 n = 40000 - at < 7000 ? (UInt32)(40000 - at) : 7000;
            for (UInt32 i = 0; i < n; i++)
                left[i] = sound[((UInt32)at + i) * channels], right[i] = sound[((UInt32)at + i) * channels + channels - 1];
            planes.b[0].mDataByteSize = planes.b[1].mDataByteSize = n * 4;
            e = ExtAudioFileWrite(x, n, (AudioBufferList *)&planes);
            at += n;
        }
        printf(" write %s", code(e));
        printf(" close %s\n", code(ExtAudioFileDispose(x)));
        describe_file(url, id != kAudioFormatMPEG4AAC && id != kAudioFormatOpus);
        read_file(url, channels, rate, rate, 0, wanted);
        if (type != kAudioFileAAC_ADTSType)
            read_file(url, channels, rate, rate, 12345, wanted);
        read_file(url, channels, rate, 32000, 0, wanted);
    } else {
        printf("\n");
    }
    CFRelease(url);
}

/* (its sound isn't this test's: some of its samples instead) */
static void
read_mp3(CFURLRef url, int from)
{
    ExtAudioFileRef x;
    AudioStreamBasicDescription client = floats(22050, 2);
    int got = 0;
    OSStatus e = ExtAudioFileOpenURL(url, &x);
    printf("  read %s client %s seek %s", code(e), code(ExtAudioFileSetProperty(x, kExtAudioFileProperty_ClientDataFormat, sizeof client, &client)),
           code(from ? ExtAudioFileSeek(x, from) : noErr));
    for (;;) {
        UInt32 n = 1000;
        AudioBufferList b = {1, {{2, n * 8, heard + got * 2}}};
        e = ExtAudioFileRead(x, &n, &b);
        if (e || !n)
            break;
        got += (int)n;
    }
    printf(" frames %d end %s:", got, code(e));
    for (int at = 6000; at < 6400; at += 37)
        printf(" %.3f", heard[(at - from) * 2] + 0.0);
    printf("\n");
    ExtAudioFileDispose(x);
}

static void
test_mp3(void)
{
    CFURLRef url = place("sweep.mp3");
    char path[128];
    snprintf(path, sizeof path, "%s/sweep.mp3", folder);
    FILE *f = fopen(path, "wb");
    fwrite(sweep_mp3, 1, sizeof sweep_mp3, f);
    fclose(f);
    printf("MP3\n");
    describe_file(url, false);
    read_mp3(url, 0);
    read_mp3(url, 3000);
    CFRelease(url);
}

/* --- streams --- */

static struct {
    UInt64 packets, bytes, hash;
} streamed;

static void
stream_property(void *user, AudioFileStreamID s, AudioFileStreamPropertyID id, AudioFileStreamPropertyFlags *flags)
{
    (void)user, (void)s, (void)flags;
    if (id == kAudioFileStreamProperty_ReadyToProducePackets)
        printf(" ready");
}

static void
stream_packets(void *user, UInt32 bytes, UInt32 count, const void *data, AudioStreamPacketDescription *d)
{
    (void)user;
    for (UInt32 i = 0; d && i < count; i++) {
        if (d[i].mStartOffset + d[i].mDataByteSize > bytes)
            printf(" outside!");
        for (UInt32 k = 0; k < d[i].mDataByteSize; k++)
            streamed.hash = streamed.hash * 33 ^ ((const UInt8 *)data)[d[i].mStartOffset + k];
        streamed.bytes += d[i].mDataByteSize;
    }
    streamed.packets += count;
}

static void
test_stream(const char *name, size_t step)
{
    char path[128];
    static UInt8 bytes[400000];
    snprintf(path, sizeof path, "%s/%s", folder, name);
    FILE *f = fopen(path, "rb");
    if (!f)
        return;
    size_t n = fread(bytes, 1, sizeof bytes, f);
    fclose(f);
    AudioFileStreamID s;
    memset(&streamed, 0, sizeof streamed);
    printf("stream %s by %zu:", name, step);
    OSStatus e = AudioFileStreamOpen(NULL, stream_property, stream_packets, 0, &s);
    for (size_t at = 0; at < n && !e; at += step)
        e = AudioFileStreamParseBytes(s, (UInt32)(n - at < step ? n - at : step), bytes + at, 0);
    printf(" parse %s end %s", code(e), code(AudioFileStreamParseBytes(s, 0, NULL, 0)));
    AudioStreamBasicDescription a = {0};
    UInt32 size = sizeof a, cookie = 0;
    printf(" format %s ", code(AudioFileStreamGetProperty(s, kAudioFileStreamProperty_DataFormat, &size, &a)));
    print_format(&a);
    e = AudioFileStreamGetPropertyInfo(s, kAudioFileStreamProperty_MagicCookieData, &cookie, NULL);
    printf(" cookie %u packets %llu", e ? 0 : cookie, streamed.packets);
    /* the same bytes as the file's packets */
    AudioFileID file;
    CFURLRef url = place(name);
    UInt64 count = 0, hash = 0, total = 0;
    if (!AudioFileOpenURL(url, kAudioFileReadPermission, 0, &file)) {
        size = sizeof count;
        AudioFileGetProperty(file, kAudioFilePropertyAudioDataPacketCount, &size, &count);
        for (UInt64 i = 0; i < count; i++) {
            static UInt8 packet[70000];
            AudioStreamPacketDescription d;
            UInt32 room = sizeof packet, one = 1;
            AudioFileReadPacketData(file, false, &room, &d, (SInt64)i, &one, packet);
            for (UInt32 k = 0; k < d.mDataByteSize; k++)
                hash = hash * 33 ^ packet[k];
            total += d.mDataByteSize;
        }
        AudioFileClose(file);
    }
    printf(" %s\n", hash == streamed.hash && total == streamed.bytes ? "as the file's" : "unlike the file's");
    CFRelease(url);
    AudioFileStreamClose(s);
}

int
main(void)
{
    Dl_info image;
    dladdr((void *)AudioConverterNew, &image);
    printf("%s\n", image.dli_fname);

    test_converter(kAudioFormatMPEG4AAC, 44100, 2, 0, 0, 44100, 16);
    test_converter(kAudioFormatMPEG4AAC, 48000, 1, 0, 0, 40960, 16);
    test_converter(kAudioFormatMPEG4AAC, 22050, 2, 0, 0, 10000, 16);
    test_converter(kAudioFormatMPEG4AAC, 8000, 1, 0, 0, 9000, 16);
    test_converter(kAudioFormatAppleLossless, 44100, 2, kAppleLosslessFormatFlag_16BitSourceData, 0, 44100, 70);
    test_converter(kAudioFormatAppleLossless, 96000, 1, kAppleLosslessFormatFlag_24BitSourceData, 0, 30000, 110);
    test_converter(kAudioFormatFLAC, 44100, 2, kAppleLosslessFormatFlag_16BitSourceData, 0, 44100, 70);
    test_converter(kAudioFormatFLAC, 48000, 1, kAppleLosslessFormatFlag_24BitSourceData, 0, 9216, 110);
    test_converter(kAudioFormatOpus, 48000, 2, 0, 960, 48000, 15);
    test_converter(kAudioFormatOpus, 16000, 1, 0, 320, 16000, 15);
    test_refused();

    strcpy(folder, "/tmp/finch-audiocodec-XXXXXX");
    if (!mkdtemp(folder))
        return 1;
    test_file("aac.m4a", kAudioFileM4AType, kAudioFormatMPEG4AAC, 44100, 2, 0, 1024, 16);
    test_file("aac.mp4", kAudioFileMPEG4Type, kAudioFormatMPEG4AAC, 48000, 1, 0, 1024, 16);
    test_file("aac.3gp", kAudioFile3GPType, kAudioFormatMPEG4AAC, 32000, 2, 0, 1024, 16);
    test_file("aac.m4b", kAudioFileM4BType, kAudioFormatMPEG4AAC, 24000, 1, 0, 1024, 16);
    test_file("aac.caf", kAudioFileCAFType, kAudioFormatMPEG4AAC, 44100, 2, 0, 1024, 16);
    test_file("aac.aac", kAudioFileAAC_ADTSType, kAudioFormatMPEG4AAC, 44100, 2, 0, 1024, 16);
    test_file("alac.m4a", kAudioFileM4AType, kAudioFormatAppleLossless, 44100, 2, 1, 4096, 70);
    test_file("alac24.m4a", kAudioFileM4AType, kAudioFormatAppleLossless, 48000, 2, 3, 4096, 110);
    test_file("alac.caf", kAudioFileCAFType, kAudioFormatAppleLossless, 44100, 1, 1, 4096, 70);
    test_file("flac.m4a", kAudioFileM4AType, kAudioFormatFLAC, 44100, 2, 1, 4608, 70);
    test_file("flac.flac", kAudioFileFLACType, kAudioFormatFLAC, 44100, 2, 1, 4608, 70);
    test_file("flac24.flac", kAudioFileFLACType, kAudioFormatFLAC, 48000, 1, 3, 4608, 110);
    test_file("flac.caf", kAudioFileCAFType, kAudioFormatFLAC, 44100, 2, 1, 4608, 70);
    test_file("opus.caf", kAudioFileCAFType, kAudioFormatOpus, 48000, 2, 0, 960, 15);
    test_file("no.wav", kAudioFileWAVEType, kAudioFormatMPEG4AAC, 44100, 2, 0, 1024, 16);
    test_file("no.aac", kAudioFileAAC_ADTSType, kAudioFormatAppleLossless, 44100, 2, 1, 4096, 25);
    test_file("no.m4b", kAudioFileM4BType, kAudioFormatFLAC, 44100, 2, 1, 4608, 25);
    test_mp3();
    static const char *const names[] = {"aac.aac", "aac.m4a", "aac.mp4", "alac.caf", "flac.flac", "sweep.mp3"};
    for (int i = 0; i < 6; i++)
        for (size_t step = 700; step < 500000; step *= 500)
            test_stream(names[i], step);
    char command[128];
    snprintf(command, sizeof command, "rm -rf %s", folder);
    return system(command) != 0;
}
