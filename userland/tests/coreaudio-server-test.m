/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Finch's audio server and CoreAudio over it (docs/design/AUDIO.md): devices and their
 * properties, IOProcs and their times, the mix of several programs, volume, mute, rates, taps,
 * aggregate devices, changes and a server that restarts. With a server of its own
 * (audioserver.h): nothing is heard, and macOS's server isn't involved.
 */
#import <CoreAudio/AudioHardwareTapping.h>
#import <CoreAudio/CATapDescription.h>
#import <CoreAudio/HostTime.h>
#import <Foundation/Foundation.h>
#include <mach/mach.h>
#include <stdatomic.h>
#include "audioserver.h"
#include "../coreaudiod/FinchAudioProtocol.h"

static int failures;
static void
check(BOOL ok, NSString *what)
{
    printf("%s: %s\n", ok ? "ok" : "FAILED", what.UTF8String);
    failures += !ok;
}

static AudioObjectPropertyAddress
at(AudioObjectPropertySelector s, AudioObjectPropertyScope scope)
{
    return (AudioObjectPropertyAddress){s, scope, 0};
}

static UInt32
u32(AudioObjectID o, AudioObjectPropertySelector s, AudioObjectPropertyScope scope)
{
    AudioObjectPropertyAddress a = at(s, scope);
    UInt32 v = 0xffffffff, size = sizeof v;
    return AudioObjectGetPropertyData(o, &a, 0, NULL, &size, &v) ? 0xffffffff : v;
}

static OSStatus
set(AudioObjectID o, AudioObjectPropertySelector s, AudioObjectPropertyScope scope, const void *v, UInt32 size)
{
    AudioObjectPropertyAddress a = at(s, scope);
    return AudioObjectSetPropertyData(o, &a, 0, NULL, size, v);
}

static NSString *
str(AudioObjectID o, AudioObjectPropertySelector s)
{
    AudioObjectPropertyAddress a = at(s, kAudioObjectPropertyScopeGlobal);
    CFStringRef v = NULL;
    UInt32 size = sizeof v;
    return AudioObjectGetPropertyData(o, &a, 0, NULL, &size, &v) ? nil : CFBridgingRelease(v);
}

static NSArray<NSNumber *> *
ids(AudioObjectID o, AudioObjectPropertySelector s, AudioObjectPropertyScope scope)
{
    AudioObjectPropertyAddress a = at(s, scope);
    AudioObjectID v[64];
    UInt32 size = sizeof v;
    NSMutableArray *r = [NSMutableArray array];
    if (!AudioObjectGetPropertyData(o, &a, 0, NULL, &size, v))
        for (UInt32 i = 0; i < size / 4; i++)
            [r addObject:@(v[i])];
    return r;
}

static AudioObjectID default_output(void) { return u32(kAudioObjectSystemObject, kAudioHardwarePropertyDefaultOutputDevice, 'glob'); }

static float
f32(AudioObjectID o, AudioObjectPropertySelector s, Float32 v)
{
    AudioObjectPropertyAddress a = at(s, kAudioObjectPropertyScopeOutput);
    UInt32 size = sizeof v;
    return AudioObjectGetPropertyData(o, &a, 0, NULL, &size, &v) ? NAN : v;
}

static double
f64(AudioObjectID o, AudioObjectPropertySelector s)
{
    AudioObjectPropertyAddress a = at(s, kAudioObjectPropertyScopeGlobal);
    Float64 v = 0;
    UInt32 size = sizeof v;
    return AudioObjectGetPropertyData(o, &a, 0, NULL, &size, &v) ? NAN : v;
}

/* Waits (at most seconds) for something to become true. */
static BOOL
within(double seconds, BOOL (^test)(void))
{
    for (int i = 0; i < seconds * 100; i++) {
        if (test())
            return YES;
        usleep(10000);
    }
    return test();
}

/* --- an IOProc that plays a tone --- */

typedef struct {
    double frequency, amplitude, rate, phase;
    _Atomic int calls, badTimes, lateTimes;
    AudioTimeStamp last;
    UInt32 frames, buffers;
} Player;

static OSStatus
play(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *inTime, AudioBufferList *out,
     const AudioTimeStamp *outTime, void *data)
{
    Player *p = data;
    float *f = out->mBuffers[0].mData;
    UInt32 frames = out->mBuffers[0].mDataByteSize / 8;
    for (UInt32 i = 0; i < frames; i++) {
        f[2 * i] = (float)(p->amplitude * sin(p->phase));
        f[2 * i + 1] = f[2 * i] / 2;
        p->phase += 2 * M_PI * p->frequency / p->rate;
    }
    if ((outTime->mFlags & kAudioTimeStampSampleHostTimeValid) != kAudioTimeStampSampleHostTimeValid || outTime->mHostTime <= now->mHostTime ||
        now->mSampleTime >= outTime->mSampleTime)
        p->badTimes++;
    if (p->calls && outTime->mSampleTime - p->last.mSampleTime != frames)
        p->lateTimes++;
    p->last = *outTime;
    p->frames = frames;
    p->buffers = out->mNumberBuffers;
    p->calls++;
    return noErr;
}

/* Plays a tone on a device for some seconds. */
static Player
play_for(AudioObjectID device, double frequency, double amplitude, double rate, double seconds)
{
    Player p = {.frequency = frequency, .amplitude = amplitude, .rate = rate};
    AudioDeviceIOProcID proc = NULL;
    AudioDeviceCreateIOProcID(device, play, &p, &proc);
    AudioDeviceStart(device, proc);
    usleep((useconds_t)(seconds * 1e6));
    AudioDeviceStop(device, proc);
    AudioDeviceDestroyIOProcID(device, proc);
    return p;
}

/* What was played since frame *from, once the device is quiet; *from moves on. */
static float *
heard(AudioObjectID device, size_t *from, size_t *frames, double *rate)
{
    within(3, ^{ return (BOOL)(u32(device, kAudioDevicePropertyDeviceIsRunningSomewhere, 'glob') == 0); });
    audio_settle();
    size_t all;
    float *p = audio_played(&all, rate), *part = NULL;
    *frames = all > *from ? all - *from : 0;
    if (*frames) {
        part = malloc(*frames * 8);
        memcpy(part, p + *from * 2, *frames * 8);
    }
    *from = all;
    free(p);
    return part;
}

static NSString *
level(double v)
{
    return [NSString stringWithFormat:@"%.2f", v < 0.005 ? 0 : v];
}

/* Tones left and right in the middle of the sound. */
static NSString *
levels(const float *p, size_t frames, double rate, double frequency)
{
    size_t from, to;
    sounding(p, frames, 2, &from, &to);
    size_t part = (to - from) / 4;
    return [NSString stringWithFormat:@"%@ %@", level(tone(p + 2 * (from + part), 2 * part, 2, 0, frequency, rate)),
                                      level(tone(p + 2 * (from + part), 2 * part, 2, 1, frequency, rate))];
}

/* Where our own tone is loudest, for a fifth of a second. */
static size_t
loudest(const float *p, size_t frames, double rate)
{
    size_t best = 0;
    for (size_t i = 0; i + 9600 < frames; i += 480)
        if (tone(p + 2 * i, 9600, 2, 0, 1000, rate) > tone(p + 2 * best, 9600, 2, 0, 1000, rate) + 0.001)
            best = i;
    return best;
}

/* --- reading an input --- */

typedef struct {
    float *samples;
    size_t frames, room;
    UInt32 channels;
    _Atomic int badTimes;
} Recorder;

static OSStatus
record(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *inTime, AudioBufferList *out,
       const AudioTimeStamp *outTime, void *data)
{
    Recorder *r = data;
    const AudioBuffer *b = &in->mBuffers[in->mNumberBuffers - 1];
    r->channels = b->mNumberChannels;
    size_t frames = b->mDataByteSize / 4 / b->mNumberChannels;
    if (inTime->mSampleTime + frames > now->mSampleTime + 1)
        r->badTimes++;
    if (r->frames + frames <= r->room)
        memcpy(r->samples + r->frames * r->channels, b->mData, b->mDataByteSize), r->frames += frames;
    return noErr;
}

/* --- another program: this one, run as "play FREQUENCY AMPLITUDE SECONDS" --- */

static pid_t
other_program(const char *path, double frequency, double amplitude, double seconds)
{
    char f[32], a[32], s[32];
    snprintf(f, sizeof f, "%g", frequency), snprintf(a, sizeof a, "%g", amplitude), snprintf(s, sizeof s, "%g", seconds);
    char *args[] = {(char *)path, "play", f, a, s, NULL};
    pid_t pid = 0;
    posix_spawn(&pid, path, NULL, NULL, args, environ);
    return pid;
}

static void
tell_server(uint32_t what)
{
    /* (a request only a private server takes: FinchAudioTest) */
    extern kern_return_t bootstrap_look_up(mach_port_t, const char *, mach_port_t *);
    static mach_port_t mine;
    mach_port_t reply = MACH_PORT_NULL;
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &reply);
    for (int i = mine ? 1 : 0; i < 2; i++) {
        mach_port_t to = mine;
        if (!i)
            bootstrap_look_up(bootstrap_port, audio_service, &to);
        static union { FinchAudioRequest q; FinchAudioReply r; uint8_t room[FINCH_AUDIO_BYTES + 1024]; } m;
        memset(&m, 0, sizeof m);
#define q m.q
        q.header = (mach_msg_header_t){MACH_MSGH_BITS_SET(MACH_MSG_TYPE_COPY_SEND, MACH_MSG_TYPE_MAKE_SEND_ONCE, 0, MACH_MSGH_BITS_COMPLEX),
                                       offsetof(FinchAudioRequest, bytes), to, reply, 0, FINCH_AUDIO_MESSAGE};
        q.body.msgh_descriptor_count = 1;
        q.port.type = MACH_MSG_PORT_DESCRIPTOR;
        q.port.disposition = MACH_MSG_TYPE_COPY_SEND;
        q.op = i ? FinchAudioTest : FinchAudioConnect;
        q.selector = what;
        mach_msg(&q.header, MACH_SEND_MSG | MACH_RCV_MSG | MACH_RCV_TIMEOUT, q.header.msgh_size, sizeof m, reply, 2000, MACH_PORT_NULL);
        if (!i)
            mine = m.r.port.name;
#undef q
    }
    mach_port_mod_refs(mach_task_self(), reply, MACH_PORT_RIGHT_RECEIVE, -1);
}

static void plug(BOOL in) { tell_server(in); }
static void grant_capture(BOOL yes) { tell_server(yes ? 3 : 2); }

/* Without the user's leave a tap neither hears nor silences another program, however it is made;
   this one it hears. */
static void
refused_taps(const char *path, AudioObjectID device, size_t *from)
{
    AudioObjectPropertyAddress pidTo = at(kAudioHardwarePropertyTranslatePIDToProcessObject, 'glob');
    static const char *const names[] = {"of another", "of all", "of itself, then of all"};
    for (int way = 0; way < 3; way++) {
        pid_t other = other_program(path, 2000, 0.4, 2), us = getpid();
        __block AudioObjectID process = 0;
        AudioObjectID mine = 0;
        UInt32 n = 4;
        within(5, ^{
            UInt32 size = 4;
            AudioObjectGetPropertyData(1, &pidTo, sizeof other, &other, &size, &process);
            return (BOOL)(process && u32(process, kAudioProcessPropertyIsRunningOutput, 'glob') == 1);
        });
        AudioObjectGetPropertyData(1, &pidTo, sizeof us, &us, &n, &mine);
        CATapDescription *all = [[CATapDescription alloc] initStereoGlobalTapButExcludeProcesses:@[]];
        CATapDescription *d = way == 0 ? [[CATapDescription alloc] initStereoMixdownOfProcesses:@[ @(process) ]] :
            way == 1 ? all : [[CATapDescription alloc] initStereoMixdownOfProcesses:@[ @(mine) ]];
        d.privateTap = all.privateTap = YES;
        d.muteBehavior = all.muteBehavior = way == 0 ? CATapMuted : CATapUnmuted;
        AudioObjectID tap = 0, aggregate = 0;
        AudioHardwareCreateProcessTap(d, &tap);
        AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)@{
            @kAudioAggregateDeviceUIDKey : @"org.finch.test.refused", @kAudioAggregateDeviceIsPrivateKey : @YES,
            @kAudioAggregateDeviceMainSubDeviceKey : @"org.finch.audio.null",
            @kAudioAggregateDeviceSubDeviceListKey : @[ @{@kAudioSubDeviceUIDKey : @"org.finch.audio.null"} ],
            @kAudioAggregateDeviceTapListKey : @[ @{@kAudioSubTapUIDKey : str(tap, kAudioTapPropertyUID) ?: @""} ],
        }, &aggregate);
        Recorder r = {.samples = calloc(48000 * 4, 8), .room = 48000 * 4};
        AudioDeviceIOProcID proc;
        AudioDeviceCreateIOProcID(aggregate, record, &r, &proc);
        OSStatus started = AudioDeviceStart(aggregate, proc), changed = 0;
        if (way == 2) {
            all.UUID = d.UUID;
            AudioObjectPropertyAddress a = at(kAudioTapPropertyDescription, 'glob');
            changed = AudioObjectSetPropertyData(tap, &a, 0, NULL, sizeof all, &all);
        }
        play_for(device, 1000, 0.5, 48000, 0.6);
        AudioDeviceStop(aggregate, proc);
        AudioDeviceDestroyIOProcID(aggregate, proc);
        const float *p = r.samples + 2 * (r.frames / 4);
        printf("refused, a tap %s: started %d %d, heard the program %.2f and us %s\n", names[way], started, changed,
               tone(p, r.frames / 2, 2, 0, 2000, 48000), tone(p, r.frames / 2, 2, 0, 1000, 48000) > 0.2 ? "too" : "not");
        AudioHardwareDestroyAggregateDevice(aggregate);
        AudioHardwareDestroyProcessTap(tap);
        free(r.samples);
        waitpid(other, NULL, 0);
        size_t frames;
        double rate;
        float *played = heard(device, from, &frames, &rate);
        size_t when = loudest(played, frames, rate);
        printf("  the device played it at %.2f\n", tone(played + 2 * when, 9600, 2, 0, 2000, rate));
        free(played);
    }
}

int
main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    if (argc == 5 && !strcmp(argv[1], "play")) {
        AudioObjectID d = default_output();
        play_for(d, atof(argv[2]), atof(argv[3]), f64(d, kAudioDevicePropertyNominalSampleRate), atof(argv[4]));
        return 0;
    }
    @autoreleasepool {
        audio_server_start();
        size_t from = 0, frames;
        double rate = 0;
        float *p;

        /* --- the devices --- */
        AudioObjectID device = default_output();
        printf("devices: %lu, default output in the list: %d, default input: %u\n",
               (unsigned long)ids(1, kAudioHardwarePropertyDevices, 'glob').count,
               [ids(1, kAudioHardwarePropertyDevices, 'glob') containsObject:@(device)], u32(1, kAudioHardwarePropertyDefaultInputDevice, 'glob'));
        printf("%s; %s; %s; %s\n", str(device, kAudioObjectPropertyName).UTF8String, str(device, kAudioObjectPropertyManufacturer).UTF8String,
               str(device, kAudioDevicePropertyDeviceUID).UTF8String, str(device, kAudioDevicePropertyModelUID).UTF8String);
        check(u32(device, kAudioDevicePropertyTransportType, 'glob') == kAudioDeviceTransportTypeVirtual, @"its transport is virtual");
        check(u32(device, kAudioObjectPropertyClass, 'glob') == kAudioDeviceClassID, @"its class is a device's");
        check(ids(device, kAudioDevicePropertyStreams, 'outp').count == 1 && !ids(device, kAudioDevicePropertyStreams, 'inpt').count,
              @"one output stream, no input");
        check(f64(device, kAudioDevicePropertyNominalSampleRate) == 48000, @"48 kHz");
        AudioObjectPropertyAddress uidToDevice = at(kAudioHardwarePropertyTranslateUIDToDevice, 'glob');
        CFStringRef uid = CFSTR("org.finch.audio.null"), wrong = CFSTR("nothing");
        AudioObjectID found = 9;
        UInt32 size = 4;
        AudioObjectGetPropertyData(1, &uidToDevice, sizeof uid, &uid, &size, &found);
        check(found == device, @"found by its UID");
        AudioObjectGetPropertyData(1, &uidToDevice, sizeof wrong, &wrong, &size, &found);
        check(found == kAudioObjectUnknown, @"another UID finds none");
        AudioObjectPropertyAddress a = at(kAudioDevicePropertyStreamConfiguration, 'outp');
        AudioBufferList list;
        size = sizeof list;
        AudioObjectGetPropertyData(device, &a, 0, NULL, &size, &list);
        printf("output buffers %u of %u channels\n", list.mNumberBuffers, list.mBuffers[0].mNumberChannels);
        AudioStreamBasicDescription f;
        size = sizeof f;
        a = at(kAudioStreamPropertyVirtualFormat, 'glob');
        AudioObjectGetPropertyData(ids(device, kAudioDevicePropertyStreams, 'outp')[0].unsignedIntValue, &a, 0, NULL, &size, &f);
        printf("stream: %g Hz, %u channels, %u bits, flags %u\n", f.mSampleRate, f.mChannelsPerFrame, f.mBitsPerChannel, f.mFormatFlags);
        a = at('zzzz', 'glob');
        printf("an unknown property: %d\n", AudioObjectGetPropertyDataSize(device, &a, 0, NULL, &size) == kAudioHardwareUnknownPropertyError);
        a = at(kAudioDevicePropertyNominalSampleRate, 'glob');
        printf("a bad object: %d\n", AudioObjectGetPropertyDataSize(0x7ffffff0, &a, 0, NULL, &size) == kAudioHardwareBadObjectError);

        /* --- playing --- */
        Player played = play_for(device, 1000, 0.5, 48000, 0.6);
        p = heard(device, &from, &frames, &rate);
        size_t s0, s1;
        sounding(p, frames, 2, &s0, &s1);
        printf("a tone of 0.5: %s at %g Hz\n", levels(p, frames, rate, 1000).UTF8String, rate);
        printf("cycles of %u frames, %u buffer\n", played.frames, played.buffers);
        check(played.calls > 40 && !played.badTimes, @"output is due after now");
        check(played.lateTimes || longest_gap(p, s0, s1, 2) < 3, @"without a gap (unless a cycle was late)");
        check(s1 - s0 > (size_t)(played.calls - 1) * 512 - 2 || played.lateTimes, @"all of it, to the end");
        free(p);

        /* --- buffer size, time --- */
        UInt32 want = 256;
        check(!set(device, kAudioDevicePropertyBufferFrameSize, 'glob', &want, 4) &&
                  u32(device, kAudioDevicePropertyBufferFrameSize, 'glob') == 256, @"the buffer size is the program's to set");
        AudioTimeStamp now = {.mFlags = kAudioTimeStampSampleHostTimeValid}, later = {.mFlags = kAudioTimeStampHostTimeValid};
        printf("time while stopped: %d\n", AudioDeviceGetCurrentTime(device, &now) == kAudioHardwareNotRunningError);
        AudioDeviceStart(device, NULL);
        check(!AudioDeviceGetCurrentTime(device, &now) && now.mHostTime > 0, @"time while started without an IOProc");
        now.mSampleTime += 48000;
        now.mFlags = kAudioTimeStampSampleTimeValid;
        AudioDeviceTranslateTime(device, &now, &later);
        check(llabs((long long)(AudioConvertHostTimeToNanos(later.mHostTime) - AudioConvertHostTimeToNanos(now.mHostTime)) - 1000000000) < 100000,
              @"48000 frames are a second of host time");
        played = play_for(device, 1000, 0.5, 48000, 0.2);
        check(played.frames == 256, @"cycles of 256 frames");
        AudioDeviceStop(device, NULL);
        want = 512;
        set(device, kAudioDevicePropertyBufferFrameSize, 'glob', &want, 4);
        free(heard(device, &from, &frames, &rate));

        /* --- volume and mute --- */
        dispatch_queue_t queue = dispatch_queue_create("changes", NULL);
        __block int volumes = 0;
        a = at(kAudioDevicePropertyVolumeScalar, 'outp');
        AudioObjectPropertyListenerBlock listener = ^(UInt32 n, const AudioObjectPropertyAddress *which) { volumes++; };
        AudioObjectAddPropertyListenerBlock(device, &a, queue, listener);
        Float32 v = -6.0206f;
        set(device, kAudioDevicePropertyVolumeDecibels, 'outp', &v, 4);
        printf("-6 dB: %.2f, scalar %.3f, and back %.2f\n", f32(device, kAudioDevicePropertyVolumeDecibels, 0),
               f32(device, kAudioDevicePropertyVolumeScalar, 0),
               f32(device, kAudioDevicePropertyVolumeScalarToDecibels, f32(device, kAudioDevicePropertyVolumeScalar, 0)));
        play_for(device, 1000, 0.5, 48000, 0.3);
        p = heard(device, &from, &frames, &rate);
        printf("at -6 dB: %s\n", levels(p, frames, rate, 1000).UTF8String);
        free(p);
        want = 1;
        set(device, kAudioDevicePropertyMute, 'outp', &want, 4);
        play_for(device, 1000, 0.5, 48000, 0.2);
        p = heard(device, &from, &frames, &rate);
        printf("muted: %.2f\n", tone(p, frames, 2, 0, 1000, rate));
        free(p);
        want = 0, v = 1;
        set(device, kAudioDevicePropertyMute, 'outp', &want, 4);
        set(device, kAudioDevicePropertyVolumeScalar, 'outp', &v, 4);
        within(1, ^{ return (BOOL)(volumes == 2); });
        check(volumes == 2, @"the volume's listener heard both changes");
        AudioObjectRemovePropertyListenerBlock(device, &a, queue, listener);

        /* --- other programs --- */
        pid_t other = other_program(argv[0], 3000, 0.25, 1.2);
        AudioObjectPropertyAddress pidTo = at(kAudioHardwarePropertyTranslatePIDToProcessObject, 'glob');
        __block AudioObjectID process = 0;
        within(5, ^{
            UInt32 n = 4;
            AudioObjectGetPropertyData(1, &pidTo, sizeof other, &other, &n, &process);
            return (BOOL)(process && u32(process, kAudioProcessPropertyIsRunningOutput, 'glob') == 1);
        });
        check(u32(process, kAudioProcessPropertyPID, 'glob') == (UInt32)other, @"another program is a process object");
        check(u32(device, kAudioDevicePropertyDeviceIsRunning, 'glob') == 0 &&
                  u32(device, kAudioDevicePropertyDeviceIsRunningSomewhere, 'glob') == 1, @"the device runs, but not here");
        usleep(200000);
        play_for(device, 1000, 0.5, 48000, 0.5);
        waitpid(other, NULL, 0);
        p = heard(device, &from, &frames, &rate);
        size_t both = loudest(p, frames, rate); /* (both play there) */
        printf("two programs: %.2f and %.2f\n", tone(p + 2 * both, 9600, 2, 0, 1000, rate), tone(p + 2 * both, 9600, 2, 0, 3000, rate));
        free(p);
        check(within(2, ^{ UInt32 n = 4; AudioObjectID o = 9; AudioObjectGetPropertyData(1, &pidTo, sizeof other, &other, &n, &o); return (BOOL)(o == 0); }),
              @"its object goes with it");

        /* --- taps --- */
        refused_taps(argv[0], device, &from);
        grant_capture(YES);
        for (int muted = 0; muted < 2; muted++) {
            other = other_program(argv[0], 2000, 0.4, 1.5);
            process = 0;
            within(5, ^{
                UInt32 n = 4;
                AudioObjectGetPropertyData(1, &pidTo, sizeof other, &other, &n, &process);
                return (BOOL)(process && u32(process, kAudioProcessPropertyIsRunningOutput, 'glob') == 1);
            });
            CATapDescription *d = [[CATapDescription alloc] initStereoMixdownOfProcesses:@[ @(process) ]];
            d.privateTap = YES;
            d.muteBehavior = muted ? CATapMuted : CATapUnmuted;
            AudioObjectID tap = 0, aggregate = 0;
            OSStatus e = AudioHardwareCreateProcessTap(d, &tap);
            NSString *tapUID = str(tap, kAudioTapPropertyUID);
            NSDictionary *composition = @{
                @kAudioAggregateDeviceUIDKey : @"org.finch.test.aggregate", @kAudioAggregateDeviceNameKey : @"Test", @kAudioAggregateDeviceIsPrivateKey : @YES,
                @kAudioAggregateDeviceMainSubDeviceKey : @"org.finch.audio.null",
                @kAudioAggregateDeviceSubDeviceListKey : @[ @{@kAudioSubDeviceUIDKey : @"org.finch.audio.null"} ],
                @kAudioAggregateDeviceTapListKey : @[ @{@kAudioSubTapUIDKey : tapUID ?: @""} ],
            };
            OSStatus made = AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)composition, &aggregate);
            printf("tap %d, aggregate %d, class %d, streams in %lu out %lu\n", e, made,
                   u32(aggregate, kAudioObjectPropertyClass, 'glob') == kAudioAggregateDeviceClassID,
                   (unsigned long)ids(aggregate, kAudioDevicePropertyStreams, 'inpt').count,
                   (unsigned long)ids(aggregate, kAudioDevicePropertyStreams, 'outp').count);
            Recorder r = {.samples = calloc(48000 * 4, 8), .room = 48000 * 4};
            AudioDeviceIOProcID proc;
            AudioDeviceCreateIOProcID(aggregate, record, &r, &proc);
            e = AudioDeviceStart(aggregate, proc);
            if (e) printf("start %d\n", e);
            play_for(device, 1000, 0.5, 48000, 0.6);
            AudioDeviceStop(aggregate, proc);
            AudioDeviceDestroyIOProcID(aggregate, proc);
            printf("%s: the tap heard the program %.2f and us %.2f, times bad %d\n", muted ? "muted" : "not muted",
                   tone(r.samples + 2 * (r.frames / 4), r.frames / 2, 2, 0, 2000, 48000), tone(r.samples + 2 * (r.frames / 4), r.frames / 2, 2, 0, 1000, 48000) + 1e-9, r.badTimes);
            free(r.samples);
            printf("destroyed %d %d, seen %d\n", AudioHardwareDestroyAggregateDevice(aggregate), AudioHardwareDestroyProcessTap(tap),
                   u32(aggregate, kAudioObjectPropertyClass, 'glob') != 0xffffffff);
            waitpid(other, NULL, 0);
            p = heard(device, &from, &frames, &rate);
            size_t when = loudest(p, frames, rate);
            printf("the device played it at %.2f\n", tone(p + 2 * when, 9600, 2, 0, 2000, rate));
            free(p);
        }

        /* --- another device comes and goes --- */
        __block int lists = 0, defaults = 0;
        a = at(kAudioHardwarePropertyDevices, 'glob');
        AudioObjectAddPropertyListenerBlock(1, &a, queue, ^(UInt32 n, const AudioObjectPropertyAddress *w) { lists++; });
        a = at(kAudioHardwarePropertyDefaultOutputDevice, 'glob');
        AudioObjectAddPropertyListenerBlock(1, &a, queue, ^(UInt32 n, const AudioObjectPropertyAddress *w) { defaults++; });
        plug(YES);
        within(2, ^{ return (BOOL)(lists == 1); });
        NSArray *devices = ids(1, kAudioHardwarePropertyDevices, 'glob');
        AudioObjectID extra = [devices.lastObject unsignedIntValue];
        printf("plugged in: %lu devices, news %d, the default stays %d\n", (unsigned long)devices.count, lists, default_output() == device);
        printf("chosen as default: %d", set(1, kAudioHardwarePropertyDefaultOutputDevice, 'glob', &extra, 4));
        within(2, ^{ return (BOOL)(defaults == 1); });
        printf(", news %d, is %d\n", defaults, default_output() == extra);

        /* an aggregate of both, at different rates: the second hears it converted */
        Float64 cd = 44100;
        set(extra, kAudioDevicePropertyNominalSampleRate, 'glob', &cd, 8);
        NSDictionary *composition = @{
            @kAudioAggregateDeviceUIDKey : @"org.finch.test.both", @kAudioAggregateDeviceIsPrivateKey : @YES,
            @kAudioAggregateDeviceMainSubDeviceKey : @"org.finch.audio.extra",
            @kAudioAggregateDeviceSubDeviceListKey : @[ @{@"uid" : @"org.finch.audio.null"}, @{@"uid" : @"org.finch.audio.extra"} ],
        };
        AudioObjectID aggregate = 0;
        AudioHardwareCreateAggregateDevice((__bridge CFDictionaryRef)composition, &aggregate);
        printf("both: %lu streams at %g Hz\n", (unsigned long)ids(aggregate, kAudioDevicePropertyStreams, 'outp').count,
               f64(aggregate, kAudioDevicePropertyNominalSampleRate));
        play_for(aggregate, 1000, 0.5, 44100, 0.5);
        p = heard(device, &from, &frames, &rate);
        printf("at 48 kHz: %s\n", levels(p, frames, rate, 1000).UTF8String);
        free(p);
        AudioHardwareDestroyAggregateDevice(aggregate);
        plug(NO);
        within(2, ^{ return (BOOL)(defaults == 2); });
        printf("unplugged: news %d, the default is back %d\n", defaults, default_output() == device);

        /* --- another rate, while playing --- */
        Player across = {.frequency = 1000, .amplitude = 0.5, .rate = 48000};
        AudioDeviceIOProcID proc;
        AudioDeviceCreateIOProcID(device, play, &across, &proc);
        AudioDeviceStart(device, proc);
        usleep(200000);
        across.rate = 44100;
        OSStatus e = set(device, kAudioDevicePropertyNominalSampleRate, 'glob', &cd, 8);
        usleep(500000);
        AudioDeviceStop(device, proc);
        from = 0;
        p = heard(device, &from, &frames, &rate);
        printf("44.1 kHz: %d, heard %s at %g Hz\n", e, levels(p, frames, rate, 1000).UTF8String, rate);
        free(p);
        cd = 12345;
        printf("a rate it hasn't got: %d\n", set(device, kAudioDevicePropertyNominalSampleRate, 'glob', &cd, 8) != noErr);

        /* --- the server goes and comes back --- */
        __block int restarts = 0;
        a = at(kAudioHardwarePropertyServiceRestarted, 'glob');
        AudioObjectAddPropertyListenerBlock(1, &a, queue, ^(UInt32 n, const AudioObjectPropertyAddress *w) { restarts++; });
        audio_server_stop();
        within(2, ^{ return (BOOL)(restarts > 0); });
        printf("the server went: news %d, default output %u\n", restarts > 0, default_output());
        audio_server_launch();
        within(3, ^{ return (BOOL)(default_output() != 0); });
        across = (Player){.frequency = 1000, .amplitude = 0.5, .rate = 48000};
        device = default_output();
        from = 0;
        play_for(device, 1000, 0.5, 48000, 0.4);
        p = heard(device, &from, &frames, &rate);
        printf("and came back: heard %s\n", levels(p, frames, rate, 1000).UTF8String);
        free(p);
        printf("%s\n", failures ? "FAILED" : "passed");
    }
    return failures != 0;
}
