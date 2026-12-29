/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The Opus and Vorbis decoders as audio components, found and fed by hand with the AudioCodec calls: what they are, their
 * properties before and after they start, which formats and cookies they take, and the sound of a stream packet by packet.
 * And a codec the program registers, reached by its selectors. Compared with macOS; nothing is played.
 *
 * Not compared: Opus in four channels, which Finch lacks; and what macOS does with a packet offered while it holds another, or
 * with too little room for the sound: it loses the one it holds. Finch keeps it (checked with --finch).
 */
#import <AudioToolbox/AudioToolbox.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include "ogg-samples.h"

enum { Vorbis = 'vorb' };

static const char *
code(OSStatus v)
{
    static char text[8][16];
    static int n;
    char *s = text[n++ & 7], c[4] = {(char)(v >> 24), (char)(v >> 16), (char)(v >> 8), (char)v};
    if (isprint(c[0]) && isprint(c[3])) snprintf(s, 16, "%.4s", c);
    else snprintf(s, 16, "%d", (int)v);
    return s;
}

typedef struct {
    AudioStreamBasicDescription format;
    NSData *cookie;
    NSMutableArray<NSData *> *packets;
} Stream;

static Stream
stream(const char *base64)
{
    Stream r = {.packets = [NSMutableArray array]};
    NSString *path = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-decoder-%d.ogg", getpid()]];
    [[[NSData alloc] initWithBase64EncodedString:@(base64) options:NSDataBase64DecodingIgnoreUnknownCharacters] writeToFile:path atomically:NO];
    AudioFileID file = NULL;
    AudioFileOpenURL((__bridge CFURLRef)[NSURL fileURLWithPath:path], kAudioFileReadPermission, 0, &file);
    UInt32 size = sizeof r.format, writable;
    AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &size, &r.format);
    AudioFileGetPropertyInfo(file, kAudioFilePropertyMagicCookieData, &size, &writable);
    NSMutableData *cookie = [NSMutableData dataWithLength:size];
    AudioFileGetProperty(file, kAudioFilePropertyMagicCookieData, &size, cookie.mutableBytes);
    r.cookie = cookie;
    for (SInt64 i = 0; i < 8; i++) {
        static char bytes[9000];
        UInt32 length = sizeof bytes, one = 1;
        AudioStreamPacketDescription d;
        if (AudioFileReadPacketData(file, false, &length, &d, i, &one, bytes) || !one) break;
        [r.packets addObject:[NSData dataWithBytes:bytes length:length]];
    }
    AudioFileClose(file);
    [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
    return r;
}

static UInt32
number(AudioCodec codec, AudioCodecPropertyID property)
{
    UInt32 value = 0, size = 4;
    AudioCodecGetProperty(codec, property, &size, &value);
    return value;
}

static void
say_formats(AudioCodec codec)
{
    for (int i = 0; i < 2; i++) {
        AudioStreamBasicDescription a = {0};
        UInt32 size = sizeof a;
        AudioCodecGetProperty(codec, i ? kAudioCodecPropertyCurrentOutputFormat : kAudioCodecPropertyCurrentInputFormat, &size, &a);
        printf("%s{%g %s %x %u %u %u %u %u}", i ? " -> " : "    ", a.mSampleRate, code((OSStatus)a.mFormatID), (unsigned)a.mFormatFlags, (unsigned)a.mBytesPerPacket,
               (unsigned)a.mFramesPerPacket, (unsigned)a.mBytesPerFrame, (unsigned)a.mChannelsPerFrame, (unsigned)a.mBitsPerChannel);
    }
    printf(" of %u frames\n", (unsigned)number(codec, kAudioCodecPropertyPacketFrameSize));
}

static void
append(AudioCodec codec, NSData *packet, BOOL described)
{
    UInt32 size = (UInt32)packet.length, count = 1;
    AudioStreamPacketDescription d = {0, 0, size};
    OSStatus status = AudioCodecAppendInputData(codec, packet.bytes, &size, &count, described ? &d : NULL);
    printf("    append %lu: %s, took %u in %u, holds %u\n", (unsigned long)packet.length, code(status), (unsigned)size, (unsigned)count,
           (unsigned)number(codec, kAudioCodecPropertyUsedInputBufferSize));
}

/* (the sound to a thousandth: the decoders' arithmetic isn't the same to the last bit) */
static void
produce(AudioCodec codec, UInt32 channels, UInt32 room)
{
    float *sound = calloc((size_t)room * channels + 1, 4);
    UInt32 size = room * channels * 4, count = room, told = 99;
    OSStatus status = AudioCodecProduceOutputPackets(codec, sound, &size, &count, NULL, &told);
    double sum = 0;
    if (!status)
        for (UInt32 i = 0; i < size / 4; i++) sum += fabs(sound[i]);
    printf("    produce: %s, %u bytes, %u frames, status %u, sum %.2f, holds %u\n", code(status), (unsigned)size, (unsigned)count, (unsigned)told, sum,
           (unsigned)number(codec, kAudioCodecPropertyUsedInputBufferSize));
    free(sound);
}

static AudioCodec
make(UInt32 format)
{
    AudioComponentDescription wanted = {kAudioDecoderComponentType, format, 'appl', 0, 0};
    AudioCodec codec = NULL;
    AudioComponentInstanceNew(AudioComponentFindNext(NULL, &wanted), &codec);
    return codec;
}

static void
properties(AudioCodec codec, BOOL opus)
{
    static const UInt32 all[] = {'lnam', 'lfor', 'ifm#', 'ofm#', 'aisr', 'aosr', 'abrt', 'mnip', 'mnop', 'cmnc', 'lmrc', 'aicl', 'aocl', 'if4o', 'of4i', 'acfi', 'tbuf',
                                 'pakf', 'vpk?', 'dpk?', 'pakb', 'pakl', 'ifmt', 'ofmt', 'kuki', 'ubuf', 'init', 'brat', 'cisr', 'cosr', 'srcq', 'brta', 'pad0', 'prmm',
                                 'prim', 'icl ', 'ocl ', 'acs ', 'acbf', 'vbrq', 'dmod', 'mdrc', 'pakd', 'zzzz'};
    for (size_t i = 0; i < sizeof all / 4; i++) {
        UInt32 size = 0;
        Boolean writable = false;
        OSStatus status = AudioCodecGetPropertyInfo(codec, all[i], &size, &writable);
        if (status) {
            printf("  %s %s\n", code((OSStatus)all[i]), code(status));
            continue;
        }
        UInt32 shown = 0;
        BOOL counted = all[i] >> 24 == 'i' && size > 1000, channels = opus && (strchr("ca", (int)(all[i] >> 24)) && (size == 8 || size == 12) && all[i] != 'cisr' && all[i] != 'cosr');
        if (opus && (counted || all[i] == 'ofm#' || all[i] == 'of4i')) { /* (macOS's list also has four channels, at its end) */
            printf("  %s lists\n", code((OSStatus)all[i]));
            shown = all[i] >> 24 == 'i' ? 70 * 40 : 10 * 40;
        } else if (channels) {
            shown = 8;
            printf("  %s channels\n", code((OSStatus)all[i]));
        } else
            printf("  %s size %u writable %d\n", code((OSStatus)all[i]), (unsigned)size, writable);
        UInt8 *data = calloc(1, size + 8);
        status = AudioCodecGetProperty(codec, all[i], &size, data);
        size = shown && size > shown ? shown : size;
        printf("    %s %u", code(status), (unsigned)size);
        if (!status && all[i] >> 24 == 'l' && size == 8 && all[i] != 'lmrc') printf(" %s", [CFBridgingRelease(CFRetain(*(CFStringRef *)(void *)data)) UTF8String]);
        else if (!status)
            for (UInt32 k = 0; k + 4 <= size && k < 400; k += 4) printf(" %x", *(UInt32 *)(void *)(data + k));
        puts("");
        free(data);
    }
}

static void
decoder(const char *name, UInt32 format, Stream s, BOOL finch)
{
    BOOL opus = format == kAudioFormatOpus;
    UInt32 channels = s.format.mChannelsPerFrame;
    const void *cookie = s.cookie.bytes;
    UInt32 cookieSize = (UInt32)s.cookie.length;
    AudioStreamBasicDescription pcm = {s.format.mSampleRate, kAudioFormatLinearPCM, kAudioFormatFlagIsFloat | kAudioFormatFlagIsPacked, 4 * channels, 1, 4 * channels, channels, 32, 0}, a;
    printf("-- %s\n", name);
    AudioComponentDescription wanted = {kAudioDecoderComponentType, format, 'appl', 0, 0}, is;
    AudioComponent component = AudioComponentFindNext(NULL, &wanted);
    CFStringRef called = NULL;
    UInt32 version = 0;
    AudioComponentGetDescription(component, &is);
    AudioComponentCopyName(component, &called);
    AudioComponentGetVersion(component, &version);
    printf("count %u, \"%s\" version %x flags %x\n", (unsigned)AudioComponentCount(&wanted), [(__bridge NSString *)called UTF8String], (unsigned)version, (unsigned)is.componentFlags);
    CFRelease(called);

    AudioCodec codec = make(format);
    puts("before it starts");
    append(codec, s.packets[0], YES);
    printf("    %s %s\n", code(AudioCodecUninitialize(codec)), code(AudioCodecReset(codec)));
    properties(codec, opus);

    printf("starts %s\n", code(AudioCodecInitialize(codec, &s.format, &pcm, cookie, cookieSize)));
    say_formats(codec);
    printf("again %s\n", code(AudioCodecInitialize(codec, &s.format, &pcm, cookie, cookieSize)));
    properties(codec, opus);
    produce(codec, channels, 9000);
    append(codec, s.packets[0], NO);
    for (NSData *packet in s.packets) {
        append(codec, packet, YES);
        produce(codec, channels, 9000);
    }
    printf("reset %s\n", code(AudioCodecReset(codec)));
    for (NSUInteger i = 0; i < 3; i++) {
        append(codec, s.packets[i], YES);
        produce(codec, channels, 9000);
    }
    NSMutableData *junk = [NSMutableData dataWithLength:40];
    memset(junk.mutableBytes, 0xff, 40);
    append(codec, junk, YES);
    produce(codec, channels, 9000);
    append(codec, s.packets[3], YES);
    produce(codec, channels, 9000);
    append(codec, [NSMutableData dataWithLength:5000], YES);
    UInt32 none = 0, zero = 0;
    printf("nothing at all %s\n", code(AudioCodecAppendInputData(codec, NULL, &none, &zero, NULL)));
    AudioBufferList list = {1, {{channels, (UInt32)s.packets[0].length, (void *)s.packets[0].bytes}}};
    AudioStreamPacketDescription one = {0, 0, (UInt32)s.packets[0].length};
    UInt32 count = 1, used = 99;
    printf("buffer lists %s\n", code(AudioCodecAppendInputBufferList(codec, &list, &count, &one, &used)));
    printf("ends %s\n", code(AudioCodecUninitialize(codec)));
    say_formats(codec);

    for (int running = 0; running < 2; running++) {
        printf("set, %s\n", running ? "started" : "not started");
        AudioComponentInstanceDispose(codec); /* (macOS's Vorbis decoder crashes when one is started again) */
        codec = make(format);
        if (running) AudioCodecInitialize(codec, &s.format, &pcm, cookie, cookieSize);
        struct { const char *name; UInt32 property, size; const void *data; } sets[] = {
            {"in", 'ifmt', 40, &s.format}, {"in, PCM", 'ifmt', 40, &pcm}, {"in, short", 'ifmt', 39, &s.format}, {"out", 'ofmt', 40, &pcm}, {"out, coded", 'ofmt', 40, &s.format},
            {"cookie", 'kuki', cookieSize, cookie}, {"cookie, junk", 'kuki', 5, "abcde"}, {"rate", 'cisr', 8, &(Float64){16000}}, {"out rate", 'cosr', 8, &(Float64){16000}},
            {"frames", 'pakf', 4, &(UInt32){960}}, {"unknown", 'zzzz', 4, &(UInt32){1}},
        };
        for (size_t i = 0; i < sizeof sets / sizeof *sets; i++)
            printf("  %s %s\n", sets[i].name, code(AudioCodecSetProperty(codec, sets[i].property, sets[i].size, sets[i].data)));
        say_formats(codec);
        UInt8 data[4096];
        UInt32 size = 39;
        OSStatus status = AudioCodecGetProperty(codec, 'ifmt', &size, data);
        printf("  short %s %u", code(status), (unsigned)size);
        size = 80;
        status = AudioCodecGetProperty(codec, 'ifmt', &size, data);
        printf(", long %s %u", code(status), (unsigned)size);
        size = 95;
        status = AudioCodecGetProperty(codec, 'ifm#', &size, data);
        printf(", part of a list %s %u\n", code(status), (unsigned)size);
        size = sizeof data;
        memcpy(data, &s.format, 40);
        status = AudioCodecGetProperty(codec, 'of4i', &size, data);
        printf("  out for in %s %u\n", code(status), (unsigned)size);
    }
    AudioCodecUninitialize(codec);
    AudioComponentInstanceDispose(codec);

    puts("formats alone");
#define TRY(what, change)                                                                                 \
    codec = make(format), a = s.format, change;                                                           \
    printf("  %s %s\n", what, code(AudioCodecInitialize(codec, &a, NULL, NULL, 0)));                      \
    AudioComponentInstanceDispose(codec)
    TRY("as it is", (void)0);
    TRY("two channels", a.mChannelsPerFrame = 2);
    TRY("no channels", a.mChannelsPerFrame = 0);
    TRY("nine", a.mChannelsPerFrame = 9);
    TRY("44100", a.mSampleRate = 44100);
    TRY("rate 0", a.mSampleRate = 0);
    TRY("960 frames", a.mFramesPerPacket = 960);
    TRY("1024 frames", a.mFramesPerPacket = 1024);
    TRY("123 frames", a.mFramesPerPacket = 123);
    TRY("PCM", a = pcm);
#define OUT(what, change)                                                                                 \
    codec = make(format), a = pcm, change;                                                                \
    printf("  out %s: set %s,", what, code(AudioCodecSetProperty(codec, 'ofmt', 40, &a)));                \
    printf(" start %s\n", code(AudioCodecInitialize(codec, &s.format, &a, NULL, 0)));                     \
    AudioComponentInstanceDispose(codec)
    OUT("the same", (void)0);
    OUT("16 bits", (a.mFormatFlags = 12, a.mBitsPerChannel = 16, a.mBytesPerFrame = a.mBytesPerPacket = 2 * channels));
    OUT("stereo", (a.mChannelsPerFrame = 2, a.mBytesPerFrame = a.mBytesPerPacket = 8));
    OUT("24000", a.mSampleRate = 24000);
    codec = make(format);
    printf("  nothing %s\n", code(AudioCodecInitialize(codec, NULL, NULL, NULL, 0)));
    say_formats(codec);
    AudioComponentInstanceDispose(codec);
    codec = make(format);
    AudioCodecInitialize(codec, &s.format, &pcm, NULL, 0);
    append(codec, s.packets[0], YES);
    if (opus) produce(codec, channels, 9000);
    AudioComponentInstanceDispose(codec);

    if (opus) {
        puts("cookies");
        UInt32 own[7] = {CFSwapInt32(0x800), CFSwapInt32(24000), CFSwapInt32(480), CFSwapInt32((UInt32)-1000), CFSwapInt32(2), 0, 0};
        codec = make(format);
        printf("  Apple's %s\n", code(AudioCodecInitialize(codec, NULL, NULL, own, sizeof own)));
        say_formats(codec);
        AudioComponentInstanceDispose(codec);
        for (int i = 0; i < 3; i++) {
            NSMutableData *head = [s.cookie mutableCopy];
            UInt32 rate = (UInt32[]){44100, 16000, 48000}[i];
            memcpy((UInt8 *)head.mutableBytes + 12, &rate, 4);
            ((UInt8 *)head.mutableBytes)[9] = i == 2 ? 2 : 1;
            codec = make(format);
            printf("  OpusHead, %u %s\n", (unsigned)rate, code(AudioCodecInitialize(codec, &s.format, NULL, head.bytes, (UInt32)head.length)));
            say_formats(codec);
            append(codec, s.packets[0], YES);
            produce(codec, 2, 9000);
            AudioComponentInstanceDispose(codec);
        }
    }

    if (finch) {
        puts("Finch keeps what it holds");
        codec = make(format);
        AudioCodecInitialize(codec, NULL, NULL, cookie, cookieSize);
        append(codec, s.packets[0], YES);
        produce(codec, channels, 9000);
        append(codec, s.packets[1], YES);
        append(codec, s.packets[2], YES);
        produce(codec, channels, 100);
        produce(codec, channels, 9000);
        AudioComponentInstanceDispose(codec);
    }
}

/* --- a program's own --- */

static OSStatus own_open(void *self, AudioComponentInstance instance) { return noErr; }
static OSStatus own_close(void *self) { puts("  closed"); return noErr; }
static OSStatus own_initialize(void *self, const AudioStreamBasicDescription *in, const AudioStreamBasicDescription *out, const void *cookie, UInt32 size)
{
    printf("  initialize %g %d, cookie of %u\n", in->mSampleRate, out != NULL, (unsigned)size);
    return noErr;
}
static OSStatus own_get(void *self, AudioCodecPropertyID property, UInt32 *size, void *data)
{
    *(UInt32 *)data = property + 1;
    return noErr;
}
static OSStatus own_reset(void *self) { return -7; }
static AudioComponentMethod
own_lookup(SInt16 selector)
{
    return selector == kAudioCodecInitializeSelect ? (AudioComponentMethod)(void *)own_initialize : selector == kAudioCodecGetPropertySelect ? (AudioComponentMethod)(void *)own_get :
           selector == kAudioCodecResetSelect ? (AudioComponentMethod)(void *)own_reset : NULL;
}
static AudioComponentPlugInInterface own = {own_open, own_close, own_lookup, NULL};
static AudioComponentPlugInInterface *own_factory(const AudioComponentDescription *d) { return &own; }

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info info;
        dladdr((void *)AudioCodecInitialize, &info);
        fprintf(stderr, "AudioCodec: %s\n", info.dli_fname);
        BOOL finch = argc > 1 && !strcmp(argv[1], "--finch");
        decoder("Opus", kAudioFormatOpus, stream(ogg_opus), finch);
        decoder("Vorbis", Vorbis, stream(ogg_vorbis), finch);
        puts("-- a program's own");
        AudioComponentDescription d = {kAudioDecoderComponentType, 'fnch', 'Fnch', 0, 0};
        AudioComponentRegister(&d, CFSTR("Finch: a decoder"), 1, own_factory);
        AudioCodec codec = NULL;
        printf("new %d\n", (int)AudioComponentInstanceNew(AudioComponentFindNext(NULL, &d), &codec));
        AudioStreamBasicDescription in = {.mSampleRate = 8000};
        printf("%d\n", (int)AudioCodecInitialize(codec, &in, NULL, "abc", 3));
        printf("%s, %d, %d\n", code((OSStatus)number(codec, 'pakf')), (int)AudioCodecReset(codec), (int)AudioCodecUninitialize(codec));
        AudioComponentInstanceDispose(codec);
    }
    return 0;
}
