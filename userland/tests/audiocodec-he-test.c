/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* High-Efficiency AAC in AudioToolbox, compared with macOS: files whose sound is coded at half its
   rate (and, in version 2, as one channel of its two) through AudioFile, AudioFileStream, ExtAudioFile
   and AudioConverter. The decoded sound is compared as its power in sixteen bands and in time, which
   shows the replicated half of the spectrum, the noise and tones in it, and the stereo picture. */
#include "audiocodec-he.h"
#include <AudioToolbox/AudioToolbox.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { Most = 100000 };
static float heard[Most * 2], again[Most * 2];
static char folder[64];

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

static void
print_format(const AudioStreamBasicDescription *a)
{
    printf("%s %g Hz x%u, %u frames %x", code((OSStatus)a->mFormatID), a->mSampleRate, a->mChannelsPerFrame, a->mFramesPerPacket, a->mFormatFlags);
    if (a->mFormatID == kAudioFormatLinearPCM)
        printf(" %u bits", a->mBitsPerChannel);
}

static CFURLRef
place(const char *name)
{
    char path[128];
    snprintf(path, sizeof path, "%s/%s", folder, name);
    return CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), false);
}

static void
unpack(const char *name, const short *from, size_t count)
{
    char path[128];
    snprintf(path, sizeof path, "%s/%s", folder, name);
    FILE *f = fopen(path, "wb");
    for (size_t i = 0; f && i < count; i++) {
        if (from[i] >= 0)
            fputc(from[i], f);
        else
            for (int n = from[++i]; n > 0; n--)
                fputc(0, f);
    }
    if (f)
        fclose(f);
}

static void
print_list(const AudioFormatListItem *list, UInt32 size)
{
    for (UInt32 i = 0; i < size / sizeof *list; i++) {
        printf("\n    ");
        print_format(&list[i].mASBD);
        printf(" layout %x", list[i].mChannelLayoutTag);
    }
}

/* The sound's power in sixteen bands of the spectrum, and in eight parts of its time, in decibels. */
static void
measure(const float *x, int frames, UInt32 channels, double rate)
{
    int n = 1024;
    for (UInt32 c = 0; c < channels; c++) {
        double bands[16] = {0}, parts[8] = {0};
        for (int at = 0; at + n <= frames; at += n)
            for (int k = 8; k < n / 2; k += 5) {
                double re = 0, im = 0;
                for (int i = 0; i < n; i++) {
                    double v = x[(at + i) * (int)channels + (int)c] * (0.5 - 0.5 * cos(2 * M_PI * i / n)), a = 2 * M_PI * k * i / n;
                    re += v * cos(a), im += v * sin(a);
                }
                bands[k * 32 / n] += re * re + im * im;
            }
        for (int i = 0; i < frames; i++)
            parts[(long)i * 8 / frames] += x[i * (int)channels + (int)c] * (double)x[i * (int)channels + (int)c];
        printf("    %u:", c);
        for (int i = 0; i < 16 && i / 16.0 * rate / 2 < 21000; i++)
            printf(" %.0f", fmax(-60, 10 * log10(bands[i] + 1e-30)));
        printf(" |");
        for (int i = 0; i < 8; i++)
            printf(" %.1f", 10 * log10(parts[i] + 1e-30));
        printf("\n");
    }
}

static void
test_file(const char *name)
{
    CFURLRef url = place(name);
    AudioFileID f;
    printf("%s\n", name);
    OSStatus e = AudioFileOpenURL(url, kAudioFileReadPermission, 0, &f);
    if (e) {
        printf("  open %s\n", code(e));
        CFRelease(url);
        return;
    }
    AudioStreamBasicDescription a = {0};
    UInt32 size = sizeof a;
    e = AudioFileGetProperty(f, kAudioFilePropertyDataFormat, &size, &a);
    printf("  format %s ", code(e));
    print_format(&a);
    AudioFormatListItem list[8];
    UInt32 writable = 9;
    e = AudioFileGetPropertyInfo(f, kAudioFilePropertyFormatList, &size, &writable);
    printf("\n  formats %s %u %u", code(e), size, writable);
    size = sizeof list, e = AudioFileGetProperty(f, kAudioFilePropertyFormatList, &size, list);
    printf(" %s %u", code(e), size);
    if (!e) {
        print_list(list, size);
        UInt32 first = 99, n = sizeof first;
        e = AudioFormatGetProperty(kAudioFormatProperty_FirstPlayableFormatFromList, size, list, &n, &first);
        printf("\n  first playable %s %u", code(e), first);
    }
    UInt64 count = 0, bytes = 0;
    double seconds = 0;
    UInt32 rate = 0, longest = 0;
    AudioFilePacketTableInfo info = {0};
    size = 8, AudioFileGetProperty(f, kAudioFilePropertyAudioDataPacketCount, &size, &count);
    size = 8, AudioFileGetProperty(f, kAudioFilePropertyAudioDataByteCount, &size, &bytes);
    size = 8, AudioFileGetProperty(f, kAudioFilePropertyEstimatedDuration, &size, &seconds);
    size = 4, AudioFileGetProperty(f, kAudioFilePropertyBitRate, &size, &rate);
    size = 4, AudioFileGetProperty(f, kAudioFilePropertyMaximumPacketSize, &size, &longest);
    size = sizeof info, e = AudioFileGetProperty(f, kAudioFilePropertyPacketTableInfo, &size, &info);
    printf("\n  packets %llu bytes %llu lasting %.5f rate %u longest %u table %s %lld,%d,%d\n", count, bytes, seconds, rate, longest, code(e),
           info.mNumberValidFrames, info.mPrimingFrames, info.mRemainderFrames);
    UInt8 cookie[256];
    AudioFileGetPropertyInfo(f, kAudioFilePropertyMagicCookieData, &size, NULL);
    e = AudioFileGetProperty(f, kAudioFilePropertyMagicCookieData, &size, cookie);
    printf("  cookie %s", code(e));
    for (UInt32 i = 0; !e && i < size; i++)
        printf(" %02x", cookie[i]);
    printf("\n");
    if (!e) {
        AudioFormatInfo about = {a, cookie, size};
        for (int i = 0; i < 2; i++) {
            UInt32 n = sizeof list;
            e = AudioFormatGetProperty(kAudioFormatProperty_FormatList, sizeof about, &about, &n, list);
            printf("  AudioFormat's list %s", code(e));
            if (!e)
                print_list(list, n);
            printf("\n");
            about.mMagicCookie = NULL, about.mMagicCookieSize = 0;
        }
    }
    AudioFileClose(f);
    CFRelease(url);
}

static void
test_reading(const char *name)
{
    CFURLRef url = place(name);
    ExtAudioFileRef f;
    OSStatus e = ExtAudioFileOpenURL(url, &f);
    CFRelease(url);
    printf("%s, read: open %s\n", name, code(e));
    if (e)
        return;
    AudioStreamBasicDescription a = {0};
    UInt32 size = sizeof a;
    SInt64 frames = 0, told = 0;
    ExtAudioFileGetProperty(f, kExtAudioFileProperty_FileDataFormat, &size, &a);
    printf("  file ");
    print_format(&a);
    size = 8, e = ExtAudioFileGetProperty(f, kExtAudioFileProperty_FileLengthFrames, &size, &frames);
    printf(" length %s %lld", code(e), frames);
    AudioChannelLayout layout = {0};
    size = sizeof layout, e = ExtAudioFileGetProperty(f, kExtAudioFileProperty_FileChannelLayout, &size, &layout);
    printf(" layout %s %x\n", code(e), e ? 0 : layout.mChannelLayoutTag);
    AudioStreamBasicDescription pcm = {a.mSampleRate, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 4 * a.mChannelsPerFrame, 1,
                                       4 * a.mChannelsPerFrame, a.mChannelsPerFrame, 32, 0};
    e = ExtAudioFileSetProperty(f, kExtAudioFileProperty_ClientDataFormat, sizeof pcm, &pcm);
    size = 8, ExtAudioFileGetProperty(f, kExtAudioFileProperty_FileLengthFrames, &size, &frames);
    printf("  as sound %s length %lld", code(e), frames);
    int total = 0;
    for (UInt32 n = 1000; !e && n && total < Most - 1000; total += (int)n) {
        AudioBufferList b = {1, {{a.mChannelsPerFrame, n * pcm.mBytesPerFrame, heard + total * (int)a.mChannelsPerFrame}}};
        e = ExtAudioFileRead(f, &n, &b);
    }
    ExtAudioFileTell(f, &told);
    printf(" read %s %d told %lld\n", code(e), total, told);
    measure(heard, total, a.mChannelsPerFrame, a.mSampleRate);
    /* From somewhere else it is the same sound, once the decoder's memory has filled. */
    SInt64 to = frames / 2 + 77;
    e = ExtAudioFileSeek(f, to);
    ExtAudioFileTell(f, &told);
    UInt32 n = 6000;
    AudioBufferList b = {1, {{a.mChannelsPerFrame, n * pcm.mBytesPerFrame, again}}};
    OSStatus r = ExtAudioFileRead(f, &n, &b);
    /* (the low half of the spectrum: what is made for the high one goes on from what was there before) */
    double least = 1e30, power = 1e-30;
    int best = 0;
    for (int lag = -2400; lag <= 2400; lag++) {
        double error = 0;
        for (UInt32 i = 3000; i < 3800; i++) {
            double x = 0, y = 0;
            for (UInt32 k = 0; k < 8; k++) {
                x += heard[((int)(to + i + k) + lag) * (int)a.mChannelsPerFrame];
                y += again[(i + k) * a.mChannelsPerFrame];
            }
            error += (x - y) * (x - y);
            if (!lag)
                power += y * y;
        }
        if (error < least)
            least = error, best = lag;
    }
    printf("  from %lld: %s told %lld, read %s %u, the same from %d%s\n", to, code(e), told, code(r), n, best, least < power / 10 ? "" : ", nearly");
    ExtAudioFileDispose(f);
}

struct supply {
    AudioFileID f;
    SInt64 at;
    UInt8 bytes[8000];
    AudioStreamPacketDescription described;
};

static OSStatus
give(AudioConverterRef c, UInt32 *packets, AudioBufferList *data, AudioStreamPacketDescription **described, void *user)
{
    (void)c;
    struct supply *s = user;
    UInt32 size = sizeof s->bytes, n = 1;
    OSStatus e = AudioFileReadPacketData(s->f, false, &size, &s->described, s->at, &n, s->bytes);
    if (e == kAudioFileEndOfFileError)
        e = noErr;
    s->at += n;
    *packets = n;
    data->mBuffers[0].mData = s->bytes, data->mBuffers[0].mDataByteSize = size;
    if (described)
        *described = &s->described;
    return e;
}

/* A format from the file's list, straight through a converter. */
static void
test_converting(const char *name, UInt32 which, bool withCookie)
{
    CFURLRef url = place(name);
    struct supply s = {0};
    OSStatus e = AudioFileOpenURL(url, kAudioFileReadPermission, 0, &s.f);
    CFRelease(url);
    AudioFormatListItem list[8];
    UInt32 size = sizeof list;
    if (e || AudioFileGetProperty(s.f, kAudioFilePropertyFormatList, &size, list) || which >= size / sizeof *list) {
        printf("  no format %u\n", which);
        return;
    }
    AudioStreamBasicDescription a = list[which].mASBD;
    AudioStreamBasicDescription pcm = {a.mSampleRate, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 4 * a.mChannelsPerFrame, 1,
                                       4 * a.mChannelsPerFrame, a.mChannelsPerFrame, 32, 0};
    AudioConverterRef c;
    e = AudioConverterNew(&a, &pcm, &c);
    printf("%s, converted from ", name);
    print_format(&a);
    printf("%s: new %s", withCookie ? "" : " without its cookie", code(e));
    if (e) {
        printf("\n");
        return;
    }
    UInt8 cookie[256];
    size = sizeof cookie;
    if (withCookie && !AudioFileGetProperty(s.f, kAudioFilePropertyMagicCookieData, &size, cookie))
        printf(" cookie %s", code(AudioConverterSetProperty(c, kAudioConverterDecompressionMagicCookie, size, cookie)));
    AudioStreamBasicDescription now = {0};
    size = sizeof now, e = AudioConverterGetProperty(c, kAudioConverterCurrentInputStreamDescription, &size, &now);
    printf(" input %s ", code(e));
    print_format(&now);
    AudioConverterPrimeInfo prime = {9, 9};
    size = sizeof prime, e = AudioConverterGetProperty(c, kAudioConverterPrimeInfo, &size, &prime);
    printf(" prime %s %u,%u", code(e), prime.leadingFrames, prime.trailingFrames);
    UInt32 upper = 0;
    size = 4, e = AudioConverterGetProperty(c, kAudioConverterPropertyMaximumInputPacketSize, &size, &upper);
    printf(" longest %s %u\n", code(e), upper);
    int total = 0;
    e = noErr;
    for (UInt32 n = 700; !e && n && total < Most - 700; total += (int)n) {
        n = 700;
        AudioBufferList b = {1, {{a.mChannelsPerFrame, n * pcm.mBytesPerFrame, heard + total * (int)a.mChannelsPerFrame}}};
        e = AudioConverterFillComplexBuffer(c, give, &s, &n, &b, NULL);
    }
    printf("  %s %d frames\n", code(e), total);
    measure(heard, total, a.mChannelsPerFrame, a.mSampleRate);
    AudioConverterDispose(c);
    AudioFileClose(s.f);
}

static void
heard_property(void *user, AudioFileStreamID s, AudioFileStreamPropertyID id, AudioFileStreamPropertyFlags *flags)
{
    (void)user, (void)flags;
    printf(" %s", code((OSStatus)id));
    if (id == kAudioFileStreamProperty_FormatList) {
        AudioFormatListItem list[8];
        UInt32 size = sizeof list;
        if (!AudioFileStreamGetProperty(s, id, &size, list))
            print_list(list, size);
    }
}

static void
heard_packets(void *user, UInt32 bytes, UInt32 packets, const void *data, AudioStreamPacketDescription *described)
{
    (void)data, (void)described, (void)bytes;
    *(UInt32 *)user += packets;
}

static void
test_stream(const char *name)
{
    char path[128];
    static UInt8 all[20000];
    snprintf(path, sizeof path, "%s/%s", folder, name);
    FILE *f = fopen(path, "rb");
    size_t size = f ? fread(all, 1, sizeof all, f) : 0;
    if (f)
        fclose(f);
    UInt32 packets = 0;
    AudioFileStreamID s;
    OSStatus e = AudioFileStreamOpen(&packets, heard_property, heard_packets, 0, &s);
    printf("%s, streamed: %s", name, code(e));
    for (size_t at = 0; !e && at < size; at += 600)
        e = AudioFileStreamParseBytes(s, (UInt32)(size - at < 600 ? size - at : 600), all + at, 0);
    printf(" %s %u packets\n", code(e), packets);
    AudioFileStreamClose(s);
}

/* What is known of the formats without a stream. */
static void
test_formats(void)
{
    static const UInt32 ids[] = {kAudioFormatMPEG4AAC_HE, kAudioFormatMPEG4AAC_HE_V2};
    for (int i = 0; i < 2; i++)
        for (UInt32 channels = 0; channels < 3; channels++)
            for (int rated = 0; rated < 2; rated++) {
                AudioStreamBasicDescription a = {rated ? 44100 : 0, ids[i], 0, 0, 0, 0, channels, 0, 0};
                UInt32 size = sizeof a;
                OSStatus e = AudioFormatGetProperty(kAudioFormatProperty_FormatInfo, 0, NULL, &size, &a);
                printf("info %s ", code(e));
                print_format(&a);
                CFStringRef text = NULL;
                char bytes[128] = "";
                size = sizeof text, e = AudioFormatGetProperty(kAudioFormatProperty_FormatName, sizeof a, &a, &size, &text);
                if (!e && text)
                    CFStringGetCString(text, bytes, sizeof bytes, kCFStringEncodingUTF8), CFRelease(text);
                printf(" named %s \"%s\"", code(e), bytes);
                a.mFramesPerPacket = 2048;
                AudioStreamBasicDescription pcm = {44100, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 4 * channels, 1, 4 * channels, channels, 32, 0};
                AudioConverterRef c = NULL;
                e = AudioConverterNew(&a, &pcm, &c);
                printf(" decoder %s\n", code(e));
                if (!e)
                    AudioConverterDispose(c);
            }
    UInt32 have[200], size = sizeof have;
    AudioFormatGetProperty(kAudioFormatProperty_DecodeFormatIDs, 0, NULL, &size, have);
    int found = 0;
    for (UInt32 i = 0; i < size / 4; i++)
        found += have[i] == ids[0] || have[i] == ids[1];
    printf("both among the formats decoded: %d\n", found);
}

int
main(void)
{
    Dl_info image;
    dladdr((void *)AudioConverterNew, &image);
    printf("%s\n", image.dli_fname);
    strcpy(folder, "/tmp/finch-audiocodec-he-XXXXXX");
    if (!mkdtemp(folder))
        return 1;
    unpack("wide.m4a", wide_m4a, sizeof wide_m4a / sizeof *wide_m4a);
    unpack("parametric.m4a", parametric_m4a, sizeof parametric_m4a / sizeof *parametric_m4a);
    unpack("mono.aac", mono_aac, sizeof mono_aac / sizeof *mono_aac);
    static const char *const names[] = {"wide.m4a", "parametric.m4a", "mono.aac"};
    test_formats();
    for (int i = 0; i < 3; i++) {
        test_file(names[i]);
        test_stream(names[i]);
        test_reading(names[i]);
        for (UInt32 k = 0; k < 3; k++)
            test_converting(names[i], k, true);
        test_converting(names[i], 0, false);
    }
    char command[128];
    snprintf(command, sizeof command, "rm -rf %s", folder);
    return system(command) != 0;
}
