/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-audiofile-layout-test: channel layouts in WAVE, AIFF, AIFC and CAF files, how a layout is
 * mixed to another, the headers those files start with, files with room for 64-bit sizes, audio
 * that isn't page-aligned, files that can't grow, and what opening something that isn't sound says.
 * Compared with macOS.
 *
 * finch-audiofile-far-test (FAR): audio past 4 GB. Its files are mostly holes, which HFS+ hasn't, so it isn't for the VM,
 * whose disk of 1 GB is that.
 */
#include <AudioToolbox/AudioToolbox.h>
#include <dlfcn.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/resource.h>
#include <unistd.h>

#define COUNT(a) (sizeof(a) / sizeof *(a))

static CFURLRef url;
static char path[1024];

static const char *
code(OSStatus s)
{
    static char text[4][24];
    static int next;
    char *t = text[next++ & 3];
    uint32_t c = (uint32_t)s;
    for (int i = 0; i < 4; i++) {
        t[i] = (char)(c >> (24 - 8 * i));
        if (t[i] < 32 || t[i] > 126) {
            snprintf(t, sizeof text[0], "%d", (int)s);
            return t;
        }
    }
    t[4] = 0;
    return t;
}

static AudioStreamBasicDescription
pcm(UInt32 bits, UInt32 channels, AudioFormatFlags flags)
{
    UInt32 bytes = bits / 8 * channels;
    return (AudioStreamBasicDescription){48000, kAudioFormatLinearPCM, flags | kAudioFormatFlagIsPacked, bytes, 1, bytes, channels, bits, 0};
}

static AudioStreamBasicDescription
law(AudioFormatID format)
{
    return (AudioStreamBasicDescription){8000, format, 0, 1, 1, 1, 1, 8, 0};
}

/* The file's first bytes, runs of zeros as their count. */
static void
print_start(size_t most)
{
    static UInt8 b[8192];
    FILE *f = fopen(path, "rb");
    size_t n = fread(b, 1, sizeof b, f);
    fseek(f, 0, SEEK_END);
    printf("    %ld bytes: ", ftell(f));
    fclose(f);
    size_t shown = 0;
    for (size_t i = 0; i < n && shown < most; shown++) {
        size_t zeros = 0;
        while (i + zeros < n && !b[i + zeros])
            zeros++;
        if (zeros > 1) {
            printf("[%zu]", zeros);
            i += zeros;
            continue;
        }
        printf(b[i] >= 32 && b[i] < 127 && b[i] != '<' ? "%c" : "<%02x>", b[i]);
        i++;
    }
    printf("\n");
}

static void
print_layout(void)
{
    AudioFileID f = NULL;
    OSStatus e = AudioFileOpenURL(url, kAudioFileReadPermission, 0, &f);
    if (e) {
        printf("    reading: %s\n", code(e));
        return;
    }
    AudioStreamBasicDescription a = {0};
    UInt32 size = sizeof a, type = 0, writable = 9;
    AudioFileGetProperty(f, kAudioFilePropertyDataFormat, &size, &a);
    size = sizeof type;
    AudioFileGetProperty(f, kAudioFilePropertyFileFormat, &size, &type);
    printf("    read: %s %s flags %x bits %u", code((OSStatus)type), code((OSStatus)a.mFormatID), (unsigned)a.mFormatFlags, (unsigned)a.mBitsPerChannel);
    size = 7;
    e = AudioFileGetPropertyInfo(f, kAudioFilePropertyChannelLayout, &size, &writable);
    union {
        AudioChannelLayout l;
        UInt8 bytes[2048];
    } all = {0};
    printf(", layout %s size %u: ", code(e), (unsigned)size);
    e = AudioFileGetProperty(f, kAudioFilePropertyChannelLayout, &size, &all.l);
    printf("%s %x %x", code(e), (unsigned)all.l.mChannelLayoutTag, (unsigned)all.l.mChannelBitmap);
    for (UInt32 i = 0; i < all.l.mNumberChannelDescriptions && i < 32; i++)
        printf(" %u", (unsigned)all.l.mChannelDescriptions[i].mChannelLabel);
    printf("\n");
    AudioFileClose(f);
}

static OSStatus
create(AudioFileTypeID type, AudioStreamBasicDescription a, AudioFileFlags flags, AudioFileID *f)
{
    *f = NULL;
    return AudioFileCreateWithURL(url, type, &a, flags | kAudioFileFlags_EraseFile, f);
}

static void
finish(AudioFileID f, UInt32 bytes)
{
    UInt8 some[256] = {1, 2, 3};
    AudioFileWriteBytes(f, false, 0, &bytes, some);
    AudioFileClose(f);
}

static void
test_headers(void)
{
    enum { Big = kAudioFormatFlagIsBigEndian, Int = kAudioFormatFlagIsSignedInteger, Float = kAudioFormatFlagIsFloat };
    struct {
        const char *name;
        AudioStreamBasicDescription a;
    } formats[] = {{"8", pcm(8, 1, Int)},         {"8 big", pcm(8, 1, Int | Big)},   {"u8", pcm(8, 1, 0)},         {"16", pcm(16, 2, Int)},
                   {"16 big", pcm(16, 2, Int | Big)}, {"24", pcm(24, 2, Int)},       {"24 big", pcm(24, 2, Int | Big)}, {"32 big", pcm(32, 2, Int | Big)},
                   {"float big", pcm(32, 2, Float | Big)}, {"ulaw", law(kAudioFormatULaw)}, {"alaw", law(kAudioFormatALaw)}};
    AudioFileTypeID types[] = {kAudioFileWAVEType, kAudioFileRF64Type, kAudioFileAIFFType, kAudioFileAIFCType, kAudioFileCAFType};
    for (size_t t = 0; t < COUNT(types); t++)
        for (size_t k = 0; k < COUNT(formats); k++)
            for (AudioFileFlags flags = 0; flags <= kAudioFileFlags_DontPageAlignAudioData; flags += kAudioFileFlags_DontPageAlignAudioData) {
                AudioFileID f;
                OSStatus e = create(types[t], formats[k].a, flags, &f);
                printf("%s of %s%s: %s", code((OSStatus)types[t]), formats[k].name, flags ? " unaligned" : "", code(e));
                if (e) {
                    printf("\n");
                    break;
                }
                UInt32 type = 0, size = sizeof type;
                AudioFileGetProperty(f, kAudioFilePropertyFileFormat, &size, &type);
                printf(", %s while it's written\n", code((OSStatus)type));
                finish(f, 21 * formats[k].a.mBytesPerFrame);
                print_start(120);
                print_layout();
            }
}

static void
try_layout(const char *name, UInt32 channels, const AudioChannelLayout *layout, UInt32 size)
{
    AudioFileID f;
    OSStatus e = create(kAudioFileWAVEType, pcm(16, channels, kAudioFormatFlagIsSignedInteger), 0, &f);
    if (!e)
        e = AudioFileSetProperty(f, kAudioFilePropertyChannelLayout, size, layout);
    finish(f, 2 * channels);
    printf("%s: %s\n", name, code(e));
    if (!e) {
        print_start(60);
        print_layout();
    }
}

static void
test_wave_layouts(void)
{
    char name[128];
    for (UInt32 t = 100; t <= 200; t++)
        for (UInt32 n = 1; n <= 16; n++) {
            AudioChannelLayout l = {.mChannelLayoutTag = t << 16 | n};
            UInt32 size = 0;
            if (AudioFormatGetPropertyInfo(kAudioFormatProperty_ChannelLayoutForTag, sizeof(UInt32), &l.mChannelLayoutTag, &size))
                continue;
            snprintf(name, sizeof name, "layout %u of %u", (unsigned)t, (unsigned)n);
            try_layout(name, n, &l, 12);
        }
    UInt32 maps[] = {0x3, 0x4, 0x1, 0x7, 0x3f, 0x60f, 0x33, 0x603, 0x107, 0x63f, 0xff, 0x2d03f};
    for (size_t i = 0; i < COUNT(maps); i++) {
        AudioChannelLayout l = {.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelBitmap, .mChannelBitmap = maps[i]};
        snprintf(name, sizeof name, "bitmap %x", (unsigned)maps[i]);
        try_layout(name, (UInt32)__builtin_popcount(maps[i]), &l, 12);
    }
    UInt32 sets[][7] = {{2, 1, 2}, {2, 2, 1}, {1, 42}, {1, 3}, {1, 1}, {2, 301, 302}, {4, 1, 2, 5, 6}, {4, 1, 2, 33, 34},
                        {6, 1, 2, 3, 4, 5, 6}, {6, 1, 2, 3, 4, 33, 34}, {2, 1, 100}, {2, 1, 0}, {2, 38, 39}};
    for (size_t i = 0; i < COUNT(sets); i++) {
        union {
            AudioChannelLayout l;
            UInt8 room[12 + 6 * 20];
        } d = {0};
        UInt32 n = d.l.mNumberChannelDescriptions = sets[i][0];
        int at = snprintf(name, sizeof name, "speakers");
        for (UInt32 k = 0; k < n; k++) {
            d.l.mChannelDescriptions[k].mChannelLabel = sets[i][k + 1];
            at += snprintf(name + at, sizeof name - (size_t)at, " %u", (unsigned)sets[i][k + 1]);
        }
        try_layout(name, n, &d.l, 12 + 20 * n);
    }
    AudioChannelLayout stereo = {.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo}, two = {.mChannelLayoutTag = kAudioChannelLayoutTag_UseChannelBitmap, .mChannelBitmap = 3};
    try_layout("stereo for one channel", 1, &stereo, 12);
    try_layout("stereo for six", 6, &stereo, 12);
    try_layout("two bits for four", 4, &two, 12);
    try_layout("with room for a speaker", 2, &stereo, 32);
    try_layout("cut short", 2, &stereo, 8);
}

/* Masks as other programs write them. */
static void
test_wave_masks(void)
{
    UInt32 masks[] = {0x637, 0x70b, 0x30f, 0x200, 0x600, 0x707, 0x1, 0x2, 0x8, 0xc, 0x30, 0x13f, 0xff, 0x6cf, 0x2d60f, 0x2d63f, 0x5603, 0x40000, 0x1f, 0x7ff,
                      0x733, 0xcf, 0x3ffff, 0x63f, 0x73f, 0x83f, 0x13b, 0x133, 0x137, 0xf3, 0x60f000, 0x80000003};
    for (size_t i = 0; i < 2 * COUNT(masks); i++) {
        UInt32 mask = masks[i / 2], channels = i & 1 ? 2 : (UInt32)__builtin_popcount(mask);
        UInt32 h[17] = {0};
        memcpy(h, "RIFF\xff\0\0\0WAVEfmt \x28\0\0\0", 20);
        h[5] = 0xfffe | channels << 16, h[6] = 48000, h[7] = 96000 * channels, h[8] = 2 * channels | 16 << 16, h[9] = 22 | 16 << 16;
        h[10] = mask, h[11] = 1;
        memcpy(h + 12, "\0\0\x10\0\x80\0\0\xaa\0\x38\x9b\x71", 12);
        memcpy(h + 15, "data", 4);
        h[16] = 128;
        UInt8 silence[128] = {0};
        FILE *f = fopen(path, "wb");
        fwrite(h, 1, sizeof h, f);
        fwrite(silence, 1, sizeof silence, f);
        fclose(f);
        printf("mask %x for %u channels\n", (unsigned)mask, (unsigned)channels);
        print_layout();
    }
}

static void
test_other_layouts(void)
{
    AudioFileTypeID types[] = {kAudioFileWAVEType, kAudioFileRF64Type, kAudioFileAIFCType, kAudioFileCAFType, kAudioFileNextType};
    AudioChannelLayout l = {.mChannelLayoutTag = kAudioChannelLayoutTag_Mono};
    for (size_t t = 0; t < COUNT(types); t++) {
        AudioFileID f;
        create(types[t], law(kAudioFormatULaw), 0, &f);
        OSStatus e = AudioFileSetProperty(f, kAudioFilePropertyChannelLayout, 12, &l);
        printf("a layout for %s: %s\n", code((OSStatus)types[t]), code(e));
        finish(f, 20);
        print_start(120);
        print_layout();
    }
}

static void
test_not_sound(void)
{
    const char *texts[] = {"", "words that aren't sound of any kind, not even a little"};
    AudioFileTypeID hints[] = {0, kAudioFileWAVEType, kAudioFileCAFType, kAudioFileMP3Type};
    for (size_t t = 0; t < COUNT(texts); t++) {
        FILE *f = fopen(path, "wb");
        fputs(texts[t], f);
        fclose(f);
        for (size_t h = 0; h < COUNT(hints); h++) {
            AudioFileID file = NULL;
            printf("\"%.9s\" as %s: %s\n", texts[t], code((OSStatus)hints[h]), code(AudioFileOpenURL(url, kAudioFileReadPermission, hints[h], &file)));
        }
    }
}

/* What is written past the size a file can have, all of it or in part. */
static void
test_full(void)
{
    AudioFileTypeID types[] = {kAudioFileWAVEType, kAudioFileCAFType};
    static UInt8 bytes[40000];
    struct rlimit before, limit;
    signal(SIGXFSZ, SIG_IGN);
    getrlimit(RLIMIT_FSIZE, &before);
    for (size_t t = 0; t < COUNT(types); t++) {
        AudioFileID f;
        struct { SInt64 at; UInt32 size; } writes[] = {{40000, 64}, {0, 40000}, {0, 64}};
        create(types[t], pcm(16, 2, kAudioFormatFlagIsSignedInteger), 0, &f);
        limit = before;
        limit.rlim_cur = 20000;
        setrlimit(RLIMIT_FSIZE, &limit);
        printf("%s in 20000 bytes:", code((OSStatus)types[t]));
        for (size_t w = 0; w < COUNT(writes); w++) {
            UInt32 size = writes[w].size;
            OSStatus e = AudioFileWriteBytes(f, false, writes[w].at, &size, bytes);
            printf(" %u at %lld: %s %u;", (unsigned)writes[w].size, writes[w].at, code(e), (unsigned)size);
        }
        UInt32 packets = 10000;
        OSStatus e = AudioFileWritePackets(f, false, sizeof bytes, NULL, 0, &packets, bytes);
        printf(" packets %s %u", code(e), (unsigned)packets);
        printf(" close %s\n", code(AudioFileClose(f)));
        setrlimit(RLIMIT_FSIZE, &before);
    }
}

/* Audio put past the end, as far as sizes of more than 32 bits. */
static void
test_far(const SInt64 *places, size_t count)
{
    AudioFileTypeID types[] = {kAudioFileWAVEType, kAudioFileRF64Type, kAudioFileCAFType};
    for (size_t t = 0; t < COUNT(types); t++)
        for (size_t p = 0; p < count; p++) {
            if (types[t] == kAudioFileWAVEType && places[p] > UINT32_MAX)
                continue; /* (WAVE's sizes end there) */
            AudioFileID f;
            create(types[t], pcm(16, 2, kAudioFormatFlagIsSignedInteger), 0, &f);
            UInt8 some[64] = {1, 2, 3};
            UInt32 bytes = sizeof some;
            OSStatus e = AudioFileWriteBytes(f, false, places[p], &bytes, some);
            printf("%s, bytes at %lld: %s %u", code((OSStatus)types[t]), places[p], code(e), (unsigned)bytes);
            AudioFileClose(f);
            f = NULL;
            e = AudioFileOpenURL(url, kAudioFileReadPermission, 0, &f);
            UInt64 count = 0;
            UInt32 size = sizeof count, type = 0;
            AudioFileGetProperty(f, kAudioFilePropertyAudioDataByteCount, &size, &count);
            size = sizeof type;
            AudioFileGetProperty(f, kAudioFilePropertyFileFormat, &size, &type);
            printf(", opened %s: %s of %llu\n", code(e), code((OSStatus)type), count);
            AudioFileClose(f);
            print_start(60);
        }
}

static void
mix(const char *name, const AudioChannelLayout *in, UInt32 channels, AudioChannelLayoutTag to)
{
    AudioChannelLayout out = {.mChannelLayoutTag = to};
    const AudioChannelLayout *pair[2] = {in, &out};
    Float32 gains[400] = {0};
    UInt32 size = 0, n = to & 0xffff;
    OSStatus info = AudioFormatGetPropertyInfo(kAudioFormatProperty_MatrixMixMap, sizeof pair, pair, &size), e;
    UInt32 had = size;
    e = AudioFormatGetProperty(kAudioFormatProperty_MatrixMixMap, sizeof pair, pair, &size, gains);
    printf("%s to %u.%u: %s %u %s", name, (unsigned)(to >> 16), (unsigned)n, code(info), (unsigned)had, code(e));
    for (UInt32 i = 0; !e && i < channels; i++) {
        printf(" |");
        for (UInt32 o = 0; o < n; o++)
            if (gains[i * n + o])
                printf(" %u:%.4f", (unsigned)o, gains[i * n + o]);
    }
    printf("\n");
}

static void
test_mixes(void)
{
    AudioChannelLayoutTag outs[] = {kAudioChannelLayoutTag_Mono,         kAudioChannelLayoutTag_Stereo,     kAudioChannelLayoutTag_MPEG_3_0_A,
                                    kAudioChannelLayoutTag_ITU_2_1,      kAudioChannelLayoutTag_Quadraphonic, kAudioChannelLayoutTag_MPEG_4_0_A,
                                    kAudioChannelLayoutTag_MPEG_5_0_A,   kAudioChannelLayoutTag_MPEG_5_1_A, kAudioChannelLayoutTag_WAVE_4_0_B,
                                    kAudioChannelLayoutTag_MPEG_7_1_A,   kAudioChannelLayoutTag_MPEG_7_1_C, kAudioChannelLayoutTag_WAVE_7_1,
                                    kAudioChannelLayoutTag_Atmos_7_1_4};
    UInt32 labels[] = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 18, 33, 34, 35, 36, 37, 38, 39, 42, 49, 51, 52, 54, 200, 301, 302, 304, 100, 0};
    char name[64];
    for (size_t i = 0; i < COUNT(labels); i++)
        for (size_t o = 0; o < COUNT(outs); o++) {
            AudioChannelLayout one = {.mNumberChannelDescriptions = 1, .mChannelDescriptions = {{.mChannelLabel = labels[i]}}};
            snprintf(name, sizeof name, "speaker %u", (unsigned)labels[i]);
            mix(name, &one, 1, outs[o]);
        }
    AudioChannelLayoutTag ins[] = {kAudioChannelLayoutTag_Mono, kAudioChannelLayoutTag_Stereo, kAudioChannelLayoutTag_StereoHeadphones, kAudioChannelLayoutTag_Binaural,
                                   kAudioChannelLayoutTag_MPEG_3_0_A, kAudioChannelLayoutTag_MPEG_5_1_A, kAudioChannelLayoutTag_MPEG_5_1_D,
                                   kAudioChannelLayoutTag_MPEG_6_1_A, kAudioChannelLayoutTag_MPEG_7_1_A, kAudioChannelLayoutTag_MPEG_7_1_C, kAudioChannelLayoutTag_Atmos_7_1_4};
    AudioChannelLayoutTag usual[] = {kAudioChannelLayoutTag_Mono, kAudioChannelLayoutTag_Stereo, kAudioChannelLayoutTag_MPEG_5_1_A, kAudioChannelLayoutTag_Binaural};
    for (size_t i = 0; i < COUNT(ins); i++)
        for (size_t o = 0; o < COUNT(usual); o++) {
            AudioChannelLayout l = {.mChannelLayoutTag = ins[i]};
            snprintf(name, sizeof name, "layout %u.%u", (unsigned)(ins[i] >> 16), (unsigned)(ins[i] & 0xffff));
            mix(name, &l, ins[i] & 0xffff, usual[o]);
        }
    AudioChannelLayout stereo = {.mChannelLayoutTag = kAudioChannelLayoutTag_Stereo};
    const AudioChannelLayout *pair[2] = {&stereo, &stereo};
    Float32 gains[8];
    UInt32 sizes[] = {8, 32};
    for (size_t i = 0; i < COUNT(sizes); i++)
        printf("a mix into %u bytes: %s\n", (unsigned)sizes[i], code(AudioFormatGetProperty(kAudioFormatProperty_MatrixMixMap, sizeof pair, pair, &sizes[i], gains)));
    /* ambisonics have a whole order's channels */
    for (UInt32 n = 0; n <= 16; n++) {
        AudioChannelLayoutTag tags[] = {kAudioChannelLayoutTag_HOA_ACN_SN3D | n, kAudioChannelLayoutTag_HOA_ACN_N3D | n};
        for (size_t t = 0; t < COUNT(tags); t++) {
            union {
                AudioChannelLayout l;
                UInt8 room[1024];
            } all = {0};
            UInt32 size = sizeof all;
            OSStatus e = AudioFormatGetProperty(kAudioFormatProperty_ChannelLayoutForTag, sizeof tags[t], &tags[t], &size, &all.l);
            printf("ambisonics %x: %s", (unsigned)tags[t], code(e));
            for (UInt32 i = 0; !e && i < all.l.mNumberChannelDescriptions; i++)
                printf(" %x", (unsigned)all.l.mChannelDescriptions[i].mChannelLabel);
            printf("\n");
        }
    }
}

int
main(void)
{
    const char *folder = getenv("TMPDIR");
    snprintf(path, sizeof path, "%s/finch-audiofile-layout-test-%d", folder ? folder : "/tmp", getpid());
    url = CFURLCreateFromFileSystemRepresentation(NULL, (const UInt8 *)path, (CFIndex)strlen(path), false);
    Dl_info info;
    if (dladdr((void *)AudioFileCreateWithURL, &info))
        fprintf(stderr, "AudioToolbox: %s\n", info.dli_fname);
#ifdef FAR
    test_far((const SInt64[]){4294963100, 4300000000}, 2);
#else
    test_headers();
    test_wave_layouts();
    test_wave_masks();
    test_other_layouts();
    test_not_sound();
    test_far((const SInt64[]){4000}, 1);
    test_full();
    test_mixes();
#endif
    remove(path);
    return 0;
}
