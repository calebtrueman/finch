/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* IMA 4:1 sound in AudioToolbox, compared with macOS: AudioConverter's packets and sound (to the bit),
   the AIFC and CAF files that hold it through AudioFile and ExtAudioFile, the channel layouts such
   files keep, and what AudioFile says of file types without a file. */
#include <AudioToolbox/AudioToolbox.h>
#include <CoreFoundation/CoreFoundation.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

enum { Frames = 64 * 40 + 20 };
static SInt16 sound[Frames * 2], heard[Frames * 2 + 512];
static Float32 real[Frames * 2];
static char folder[64];

static const char *
code(OSStatus s)
{
    static char text[8][16];
    static int next;
    char *t = text[next++ & 7];
    UInt32 u = (UInt32)s;
    if (s && (u >> 24) >= 32 && (u >> 24) < 127)
        snprintf(t, 16, "'%c%c%c%c'", (int)(u >> 24), (int)(u >> 16 & 255), (int)(u >> 8 & 255), (int)(u & 255));
    else
        snprintf(t, 16, "%d", (int)s);
    return t;
}

static unsigned
sum(const void *p, size_t n)
{
    unsigned h = 5381;
    for (size_t i = 0; i < n; i++)
        h = h * 33 ^ ((const UInt8 *)p)[i];
    return h;
}

struct source {
    const char *at;
    UInt32 left, each, most;
};

static OSStatus
supply(AudioConverterRef c, UInt32 *packets, AudioBufferList *data, AudioStreamPacketDescription **described, void *user)
{
    (void)c;
    (void)described;
    struct source *s = user;
    UInt32 n = *packets < s->left ? *packets : s->left;
    if (s->most) /* (as much as there is, whatever was asked for; or a little at a time) */
        n = s->most > s->left ? s->left : s->most;
    data->mBuffers[0].mData = (void *)s->at;
    data->mBuffers[0].mDataByteSize = n * s->each;
    s->at += n * s->each, s->left -= n, *packets = n;
    return noErr;
}

static void
make_sound(int kind, UInt32 channels)
{
    unsigned seed = 7;
    for (int i = 0; i < Frames; i++)
        for (UInt32 k = 0; k < channels; k++) {
            seed = seed * 1103515245 + 12345;
            double v = kind == 0 ? 8000 * sin(i * .05 * (k + 1)) : kind == 1 ? 30000 * sin(i * i * 1e-4)
                       : kind == 2 ? (i / 200 & 1 ? 20000 : -20000) : kind == 3 ? (double)(seed >> 16 & 0xffff) - 32768 : i * 3;
            sound[(UInt32)i * channels + k] = (SInt16)v;
        }
    for (UInt32 i = 0; i < Frames * channels; i++)
        real[i] = sound[i] / 32768.f;
}

static void
convert(void)
{
    static UInt8 coded[34 * 2 * 60];
    for (UInt32 channels = 1; channels <= 2; channels++)
        for (int kind = 0; kind < 5; kind++) {
            make_sound(kind, channels);
            AudioStreamBasicDescription whole = {44100, kAudioFormatLinearPCM, 12, 2 * channels, 1, 2 * channels, channels, 16, 0};
            AudioStreamBasicDescription floats = {44100, kAudioFormatLinearPCM, 9, 4 * channels, 1, 4 * channels, channels, 32, 0};
            AudioStreamBasicDescription ima = {44100, kAudioFormatAppleIMA4, 0, 0, 0, 0, channels, 0, 0};
            for (int from = 0; from < 2; from++) {
                AudioConverterRef c = NULL;
                OSStatus status = AudioConverterNew(from ? &floats : &whole, &ima, &c);
                struct source s = {from ? (char *)real : (char *)sound, Frames, from ? 4 * channels : 2 * channels, 0};
                UInt32 packets = 60;
                AudioBufferList list = {1, {{channels, sizeof coded, coded}}};
                OSStatus filled = AudioConverterFillComplexBuffer(c, supply, &s, &packets, &list, NULL);
                printf("ima %u ch, sound %d, %s: %s %s %u packets %u bytes %08x\n", channels, kind, from ? "float" : "16 bit", code(status),
                       code(filled), packets, list.mBuffers[0].mDataByteSize, sum(coded, list.mBuffers[0].mDataByteSize));
                AudioConverterDispose(c);
            }
            for (int to = 0; to < 3; to++) {
                static Float32 out[Frames * 2 + 512];
                AudioConverterRef c = NULL;
                AudioConverterNew(&ima, to == 1 ? &floats : &whole, &c);
                struct source s = {(char *)coded, 41, 34 * channels, to == 2 ? 41 : 0};
                UInt32 frames = 41 * 64;
                AudioBufferList list = {1, {{channels, sizeof out, out}}};
                OSStatus filled = AudioConverterFillComplexBuffer(c, supply, &s, &frames, &list, NULL);
                printf("  back %d: %s %u frames %08x\n", to, code(filled), frames, sum(out, list.mBuffers[0].mDataByteSize));
                AudioConverterDispose(c);
            }
        }
    /* packets of anything, whose headers don't go on from the packet before */
    UInt8 any[34 * 64];
    unsigned seed = 3;
    for (size_t i = 0; i < sizeof any; i++)
        any[i] = (UInt8)((seed = seed * 1103515245 + 12345) >> 16);
    AudioStreamBasicDescription ima = {44100, kAudioFormatAppleIMA4, 0, 34, 64, 0, 1, 0, 0}, whole = {44100, kAudioFormatLinearPCM, 12, 2, 1, 2, 1, 16, 0};
    AudioConverterRef c = NULL;
    AudioConverterNew(&ima, &whole, &c);
    static SInt16 out[64 * 64];
    struct source s = {(char *)any, 64, 34, 0};
    UInt32 frames = 64 * 64;
    AudioBufferList list = {1, {{1, sizeof out, out}}};
    OSStatus filled = AudioConverterFillComplexBuffer(c, supply, &s, &frames, &list, NULL);
    printf("any packets: %s %u %08x\n", code(filled), frames, sum(out, sizeof out));
    AudioConverterDispose(c);
    ima.mChannelsPerFrame = 3, ima.mBytesPerPacket = 0, whole.mChannelsPerFrame = 3, whole.mBytesPerFrame = whole.mBytesPerPacket = 6;
    printf("three channels: %s %s\n", code(AudioConverterNew(&ima, &whole, &c)), code(AudioConverterNew(&whole, &ima, &c)));
}

static void
converter_properties(void)
{
    static const UInt32 asked[] = {'mibs', 'xips', 'xops', 'cibs', 'cobs', 'prim', 'cmgc', 'brat', 'vebr', 'aebr', 'vesr', 'aesr', 'cdqu',
                                   'acbf', 'flst', 'aecl', 'icl ', 'ocl '};
    for (int encoding = 0; encoding < 2; encoding++)
        for (UInt32 channels = 1; channels <= 2; channels++) {
            AudioStreamBasicDescription whole = {44100, kAudioFormatLinearPCM, 12, 2 * channels, 1, 2 * channels, channels, 16, 0};
            AudioStreamBasicDescription ima = {44100, kAudioFormatAppleIMA4, 0, 0, 0, 0, channels, 0, 0}, told;
            AudioConverterRef c = NULL;
            AudioConverterNew(encoding ? &whole : &ima, encoding ? &ima : &whole, &c);
            UInt32 size = sizeof told;
            AudioConverterGetProperty(c, encoding ? kAudioConverterCurrentOutputStreamDescription : kAudioConverterCurrentInputStreamDescription, &size, &told);
            printf("%s %u ch: %u bytes %u frames\n", encoding ? "encoder" : "decoder", channels, told.mBytesPerPacket, told.mFramesPerPacket);
            for (size_t i = 0; i < sizeof asked / sizeof *asked; i++) {
                UInt32 value[64] = {10000}, bytes = 0;
                Boolean writable = 9;
                OSStatus status = AudioConverterGetPropertyInfo(c, asked[i], &bytes, &writable);
                printf("  %s: %s", code((OSStatus)asked[i]), code(status));
                if (!status) {
                    printf(" %u writable %d", bytes, writable);
                    bytes = bytes ? bytes : 4;
                    status = AudioConverterGetProperty(c, asked[i], &bytes, value);
                    printf(", %s %u", code(status), bytes);
                    for (UInt32 k = 0; k < bytes / 4 && !status; k++)
                        printf(" %x", value[k]);
                }
                printf("\n");
            }
            AudioConverterDispose(c);
        }
}

static void
show_file(const char *path)
{
    static UInt8 b[1 << 16];
    FILE *f = fopen(path, "rb");
    size_t n = f ? fread(b, 1, sizeof b, f) : 0;
    if (f)
        fclose(f);
    printf("  file: %zu bytes %08x, first", n, sum(b, n));
    for (size_t i = 0; i < 100 && i < n; i++)
        printf("%s%02x", i % 4 ? "" : " ", b[i]);
    printf("\n");
}

static void
show_properties(AudioFileID f)
{
    static const UInt32 asked[] = {'ffmt', 'dfmt', 'flst', 'bcnt', 'pcnt', 'psze', 'pkub', 'doff', 'cmap', 'edur', 'brat', 'pnfo', 'optm'};
    for (size_t i = 0; i < sizeof asked / sizeof *asked; i++) {
        UInt32 value[64], bytes = 0;
        OSStatus status = AudioFileGetPropertyInfo(f, asked[i], &bytes, NULL);
        if (!status)
            status = AudioFileGetProperty(f, asked[i], &bytes, value);
        printf("  %s: %s", code((OSStatus)asked[i]), code(status));
        for (UInt32 k = 0; k < (asked[i] == 'flst' ? 11 : bytes / 4) && !status; k++) /* (a list's item ends in padding) */
            printf(" %x", value[k]);
        printf("\n");
    }
    CFDictionaryRef info = NULL;
    UInt32 size = sizeof info;
    if (!AudioFileGetProperty(f, kAudioFilePropertyInfoDictionary, &size, &info) && info) {
        char text[64] = "";
        CFStringRef took = CFDictionaryGetValue(info, CFSTR(kAFInfoDictionary_ApproximateDurationInSeconds));
        if (took)
            CFStringGetCString(took, text, sizeof text, kCFStringEncodingUTF8);
        printf("  info: %ld, %s s\n", CFDictionaryGetCount(info), text);
        CFRelease(info);
    }
}

static void
files(void)
{
    static const AudioFileTypeID types[] = {kAudioFileAIFCType, kAudioFileCAFType};
    char path[128];
    snprintf(path, sizeof path, "%s/ima", folder);
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), false);
    for (int t = 0; t < 2; t++)
        for (int how = 0; how < 4; how++) {
            UInt32 channels = how == 1 ? 1 : 2;
            AudioStreamBasicDescription ima = {22050, kAudioFormatAppleIMA4, 0, 34 * channels, 64, 0, channels, 0, 0};
            AudioStreamBasicDescription whole = {22050, kAudioFormatLinearPCM, 12, 2 * channels, 1, 2 * channels, channels, 16, 0};
            printf("%s way %d\n", code((OSStatus)types[t]), how);
            if (how < 2) {
                AudioFileID f = NULL;
                UInt8 bytes[34 * 40];
                for (size_t i = 0; i < sizeof bytes; i++)
                    bytes[i] = (UInt8)(i * 7);
                UInt32 n = how ? 20 : 7;
                OSStatus made = AudioFileCreateWithURL(url, types[t], &ima, kAudioFileFlags_EraseFile, &f);
                OSStatus wrote = AudioFileWritePackets(f, false, n * 34 * channels, NULL, 0, &n, bytes);
                printf("  made %s, wrote %s %u\n", code(made), code(wrote), n);
                if (how) {
                    n = 3;
                    wrote = AudioFileWritePackets(f, false, n * 34, NULL, 20, &n, bytes);
                    printf("  more %s %u\n", code(wrote), n);
                }
                printf("  closed %s\n", code(AudioFileClose(f)));
            } else {
                /* (at once, or in pieces that aren't whole packets) */
                ExtAudioFileRef x = NULL;
                make_sound(0, 2);
                OSStatus made = ExtAudioFileCreateWithURL(url, types[t], &ima, NULL, kAudioFileFlags_EraseFile, &x);
                OSStatus set = ExtAudioFileSetProperty(x, kExtAudioFileProperty_ClientDataFormat, sizeof whole, &whole), wrote = noErr;
                for (UInt32 at = 0, step = how == 2 ? 1000 : 77; at < 1000 && !wrote; at += step) {
                    UInt32 n = step < 1000 - at ? step : 1000 - at;
                    AudioBufferList list = {1, {{2, n * 4, sound + 2 * at}}};
                    wrote = ExtAudioFileWrite(x, n, &list);
                }
                printf("  made %s, set %s, wrote %s, closed %s\n", code(made), code(set), code(wrote), code(ExtAudioFileDispose(x)));
            }
            show_file(path);
            AudioFileID f = NULL;
            OSStatus opened = AudioFileOpenURL(url, kAudioFileReadPermission, 0, &f);
            printf("  opened %s\n", code(opened));
            if (!opened) {
                show_properties(f);
                UInt8 bytes[1000];
                UInt32 n = 5, size = sizeof bytes;
                AudioStreamPacketDescription described[5];
                OSStatus got = AudioFileReadPacketData(f, false, &size, described, 3, &n, bytes);
                printf("  read %s %u bytes %u packets %08x\n", code(got), size, n, sum(bytes, size));
                AudioFileClose(f);
            }
            ExtAudioFileRef x = NULL;
            opened = ExtAudioFileOpenURL(url, &x);
            if (opened) {
                printf("  not opened to convert: %s\n", code(opened));
                continue;
            }
            SInt64 length = 0;
            UInt32 size = sizeof length;
            ExtAudioFileGetProperty(x, kExtAudioFileProperty_FileLengthFrames, &size, &length);
            ExtAudioFileSetProperty(x, kExtAudioFileProperty_ClientDataFormat, sizeof whole, &whole);
            printf("  %lld frames\n", length);
            for (int go = 0; go < 3; go++) {
                if (go)
                    printf("  to %d: %s\n", go == 1 ? 100 : 0, code(ExtAudioFileSeek(x, go == 1 ? 100 : 0)));
                AudioBufferList list = {1, {{channels, sizeof heard, heard}}};
                UInt32 n = go == 1 ? 100 : 2000;
                OSStatus got = ExtAudioFileRead(x, &n, &list);
                printf("  heard %s %u %08x\n", code(got), n, sum(heard, (size_t)n * channels * 2));
            }
            ExtAudioFileDispose(x);
        }
    CFRelease(url);
}

/* The layouts AIFF, AIFC and CAF files keep, as long as they were given. */
static void
layouts(void)
{
    static const AudioFileTypeID types[] = {kAudioFileAIFFType, kAudioFileAIFCType, kAudioFileCAFType};
    struct {
        AudioChannelLayout l;
        AudioChannelDescription more;
    } described = {{0, 0, 2, {{1, 0, {0, 0, 0}}}}, {2, 0, {0, 0, 0}}};
    char path[128];
    snprintf(path, sizeof path, "%s/layout", folder);
    CFURLRef url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), false);
    for (int t = 0; t < 3; t++)
        for (int how = 0; how < 4; how++) {
            AudioStreamBasicDescription a = {22050, kAudioFormatLinearPCM, t == 2 ? 12 : 14, 4, 1, 4, 2, 16, 0};
            AudioChannelLayout tagged = {.mChannelLayoutTag = how == 1 ? kAudioChannelLayoutTag_Stereo : kAudioChannelLayoutTag_Binaural};
            SInt16 bytes[8] = {1, 2, 3, 4, 5, 6, 7, 8};
            AudioFileID f = NULL;
            UInt32 n = 4, size = how == 1 ? 32 : 12;
            AudioFileCreateWithURL(url, types[t], &a, kAudioFileFlags_EraseFile, &f);
            OSStatus set = noErr;
            if (how)
                set = AudioFileSetProperty(f, kAudioFilePropertyChannelLayout, how == 3 ? sizeof described : size, how == 3 ? (void *)&described : &tagged);
            AudioFileWritePackets(f, false, 16, NULL, 0, &n, bytes);
            AudioFileClose(f);
            printf("%s layout %d: %s\n", code((OSStatus)types[t]), how, code(set));
            show_file(path);
            if (how) {
                UInt32 value[20] = {0};
                AudioFileOpenURL(url, kAudioFileReadPermission, 0, &f);
                AudioFileGetPropertyInfo(f, kAudioFilePropertyChannelLayout, &size, NULL);
                OSStatus got = AudioFileGetProperty(f, kAudioFilePropertyChannelLayout, &size, value);
                printf("  kept: %s %u", code(got), size);
                for (UInt32 i = 0; i < size / 4 && !got; i++)
                    printf(" %x", value[i]);
                printf("\n");
                AudioFileClose(f);
            }
        }
    CFRelease(url);
}

static void
print_names(CFArrayRef names)
{
    for (CFIndex i = 0; names && i < CFArrayGetCount(names); i++) {
        char text[128] = "";
        CFStringGetCString(CFArrayGetValueAtIndex(names, i), text, sizeof text, kCFStringEncodingUTF8);
        printf(" %s", text);
    }
    printf("\n");
    if (names)
        CFRelease(names);
}

/* What there is to know of the types of file both systems have. */
static void
types(void)
{
    static const AudioFileTypeID all[] = {'3gp2', '3gpp', 'AIFC', 'AIFF', 'MPG1', 'MPG2', 'MPG3', 'NeXT', 'WAVE', 'adts', 'caff', 'flac', 'm4af', 'm4bf', 'mp4f', 'zzzz'};
    static const UInt32 formats[] = {'lpcm', 'ulaw', 'alaw', 'ima4', 'aac ', 'alac', 'flac', '.mp3', 'zzzz'};
    static const UInt32 lists[] = {'fext', 'futi', 'fmim'};
    for (size_t t = 0; t < sizeof all / sizeof *all; t++) {
        AudioFileTypeID type = all[t];
        printf("%s\n", code((OSStatus)type));
        for (int k = 0; k < 3; k++) {
            CFArrayRef names = NULL;
            UInt32 size = sizeof names;
            OSStatus status = AudioFileGetGlobalInfo(lists[k], sizeof type, &type, &size, &names);
            printf("  %s: %s", code((OSStatus)lists[k]), code(status));
            print_names(names);
        }
        UInt32 codes[80], size = sizeof codes;
        OSStatus status = AudioFileGetGlobalInfo(kAudioFileGlobalInfo_HFSTypeCodesForType, sizeof type, &type, &size, codes);
        printf("  codes: %s", code(status));
        for (UInt32 i = 0; !status && i < size / 4; i++)
            printf(" %s", code((OSStatus)codes[i]));
        size = sizeof codes;
        status = AudioFileGetGlobalInfo(kAudioFileGlobalInfo_AvailableFormatIDs, sizeof type, &type, &size, codes);
        printf("\n  formats: %s\n", code(status)); /* (macOS has more of them) */
        for (size_t i = 0; i < sizeof formats / sizeof *formats; i++) {
            if (type == 'm4af' || type == 'mp4f') /* (which hold PCM on macOS) */
                if (formats[i] == 'lpcm' || formats[i] == '.mp3')
                    continue;
            AudioFileTypeAndFormatID asked = {type, formats[i]};
            AudioStreamBasicDescription d[20];
            size = sizeof d;
            status = AudioFileGetGlobalInfo(kAudioFileGlobalInfo_AvailableStreamDescriptionsForFormat, sizeof asked, &asked, &size, d);
            printf("  %s: %s", code((OSStatus)formats[i]), code(status));
            for (UInt32 k = 0; !status && k < size / sizeof *d; k++)
                printf(" %g/%x/%u/%u/%u/%u/%u", d[k].mSampleRate, d[k].mFormatFlags, d[k].mBytesPerPacket, d[k].mFramesPerPacket, d[k].mBytesPerFrame,
                       d[k].mChannelsPerFrame, d[k].mBitsPerChannel);
            printf("\n");
        }
    }
    static const struct {
        UInt32 kind;
        const char *name;
    } named[] = {{'text', "mp3"}, {'text', "aif"}, {'text', "m4a"}, {'text', "mpeg"}, {'text', "MP3"}, {'text', "zzz"}, {'tmim', "audio/mpeg"}, {'tmim', "audio/x-m4a"},
                 {'tmim', "audio/aiff"}, {'tuti', "public.mp3"}, {'tuti', "com.apple.m4a-audio"}, {'tuti', "public.audio"}};
    for (size_t i = 0; i < sizeof named / sizeof *named; i++) {
        CFStringRef name = CFStringCreateWithCString(NULL, named[i].name, kCFStringEncodingUTF8);
        UInt32 found[20], size = sizeof found;
        OSStatus status = AudioFileGetGlobalInfo(named[i].kind, sizeof name, &name, &size, found);
        printf("types for %s: %s", named[i].name, code(status));
        for (UInt32 k = 0; !status && k < size / 4; k++)
            printf(" %s", code((OSStatus)found[k]));
        printf("\n");
        CFRelease(name);
    }
    OSType old = 'AIFF';
    UInt32 found[20], size = sizeof found;
    printf("types for 'AIFF': %s", code(AudioFileGetGlobalInfo(kAudioFileGlobalInfo_TypesForHFSTypeCode, sizeof old, &old, &size, found)));
    for (UInt32 k = 0; k < size / 4; k++)
        printf(" %s", code((OSStatus)found[k]));
    printf("\n");
}

int
main(void)
{
    Dl_info where;
    if (dladdr((void *)AudioFileOpenURL, &where))
        fprintf(stderr, "AudioToolbox: %s\n", where.dli_fname);
    setvbuf(stdout, NULL, _IONBF, 0);
    strcpy(folder, "/tmp/finch-ima.XXXXXX");
    if (!mkdtemp(folder))
        return 1;
    convert();
    converter_properties();
    files();
    layouts();
    types();
    char path[128];
    snprintf(path, sizeof path, "%s/ima", folder);
    unlink(path);
    snprintf(path, sizeof path, "%s/layout", folder);
    unlink(path);
    rmdir(folder);
    return 0;
}
