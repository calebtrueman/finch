/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Sound from every layer reaches the device: output units, audio queues, AVAudioEngine,
 * AVAudioPlayer, NSSound, system sounds, AVPlayer and AVSampleBufferAudioRenderer play into a
 * server of the test's own (audioserver.h), and what it got is measured. Nothing is heard.
 *
 * A Mac that is too slow or too busy (an emulated one above all) loses sound that no layer dropped. CoreAudio tells
 * of it: kAudioDeviceProcessorOverload, for a cycle that came or ended too late. A part of the test that fails while
 * the device says so is done again, a few times; one that fails without it has failed. Nothing but the right sound
 * passes.
 */
#import <AVFoundation/AVFoundation.h>
#import <AppKit/AppKit.h>
#import <AudioToolbox/AudioToolbox.h>
#include <stdatomic.h>
#import <ScreenCaptureKit/ScreenCaptureKit.h>
#include <objc/message.h>
#include "audioserver.h"

static int failures;
static NSMutableString *lines; /* of the part that is being done */
static int failed;             /* and how many of its checks */
static const char *program;
static _Atomic int overloads;

static void
say(NSString *format, ...)
{
    va_list a;
    va_start(a, format);
    [lines appendString:[[NSString alloc] initWithFormat:format arguments:a]];
    va_end(a);
}

static void
check(BOOL ok, NSString *what)
{
    say(@"%s: %@\n", ok ? "ok" : "FAILED", what);
    failed += !ok;
}

static OSStatus
overloaded(AudioObjectID device, UInt32 n, const AudioObjectPropertyAddress *which, void *data)
{
    overloads++;
    return noErr;
}

static void
part(void (^test)(void))
{
    for (int tries = 1;; tries++) {
        lines = [NSMutableString string];
        failed = 0;
        overloads = 0;
        @autoreleasepool {
            test();
        }
        usleep(20000); /* (notifications on their way) */
        if (!failed || !overloads || tries == 4)
            break;
        fprintf(stderr, "the device was kept waiting %d times: again\n%s", (int)overloads, lines.UTF8String);
        usleep(500000);
    }
    if (failed && overloads)
        say(@"  (the device was kept waiting %d times, each time this was tried)\n", (int)overloads);
    printf("%s", lines.UTF8String);
    fflush(stdout);
    failures += failed;
}

static void
run_for(double seconds)
{
    /* (a run loop with nothing to wait for returns at once) */
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (end.timeIntervalSinceNow > 0)
        if (CFRunLoopRunInMode(kCFRunLoopDefaultMode, end.timeIntervalSinceNow, false) == kCFRunLoopRunFinished)
            usleep(2000);
}

static BOOL
run_until(double seconds, BOOL (^done)(void))
{
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while (!done() && end.timeIntervalSinceNow > 0)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, false);
    return done();
}

/* What was played since the last look. */
static size_t seen;
typedef struct { double left, right, seconds; size_t gap; } Heard;

static Heard
heard(double frequency)
{
    size_t frames, from, to;
    double rate = 0;
    float *p = audio_played(&frames, &rate);
    Heard h = {0};
    if (p && frames > seen) {
        const float *q = p + seen * 2;
        sounding(q, frames - seen, 2, &from, &to);
        h.seconds = (double)(to - from) / rate;
        /* (its middle, where it neither starts nor stops) */
        size_t edge = (to - from) / 10;
        h.left = tone(q + (from + edge) * 2, to - from - 2 * edge, 2, 0, frequency, rate);
        h.right = tone(q + (from + edge) * 2, to - from - 2 * edge, 2, 1, frequency, rate);
        h.gap = longest_gap(q, from, to, 2);
    }
    seen = frames;
    free(p);
    return h;
}

static BOOL about(double a, double b, double by) { return fabs(a - b) <= by; }

/* (The file is written behind the device, on a busy Mac well behind: what isn't as it should
   be, or still grows, is looked at again for a while.) */
static void
heard_is(NSString *what, double frequency, double left, double right, double seconds)
{
    size_t before = seen;
    double last = -1;
    Heard h;
    BOOL ok = NO;
    for (int tries = 0; tries < 20; tries++) {
        usleep(150000); /* (what is on its way) */
        seen = before;
        h = heard(frequency);
        ok = about(h.left, left, 0.02) && about(h.right, right, 0.02) && about(h.seconds, seconds, 0.12) && h.gap < 32;
        if (ok && h.seconds == last)
            break;
        last = h.seconds;
    }
    check(ok, what);
    if (!ok)
        say(@"  heard %.3f %.3f for %.3f s, gap %zu; wanted %.3f %.3f for %.3f s\n", h.left, h.right, h.seconds, h.gap,
            left, right, seconds);
}

/* --- output units --- */

struct Source {
    double phase, step;
    float level;
    _Atomic int calls, notified;
    _Atomic double sample;
    bool ints;
};

static OSStatus
source(void *data, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time, UInt32 bus, UInt32 frames, AudioBufferList *io)
{
    struct Source *s = data;
    double phase = s->phase;
    for (UInt32 b = 0; b < io->mNumberBuffers; b++) {
        phase = s->phase;
        for (UInt32 i = 0; i < frames; i++, phase += s->step)
            for (UInt32 c = 0; c < io->mBuffers[b].mNumberChannels; c++) {
                double v = sin(phase) * s->level;
                if (s->ints)
                    ((SInt16 *)io->mBuffers[b].mData)[i * io->mBuffers[b].mNumberChannels + c] = (SInt16)lrint(v * 32767);
                else
                    ((float *)io->mBuffers[b].mData)[i * io->mBuffers[b].mNumberChannels + c] = (float)v;
            }
    }
    s->phase = phase;
    s->calls++;
    s->sample = time->mSampleTime + frames;
    return noErr;
}

static OSStatus
notified(void *data, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time, UInt32 bus, UInt32 frames, AudioBufferList *io)
{
    ((struct Source *)data)->notified++;
    return noErr;
}

static AudioUnit
output_unit(OSType subtype)
{
    AudioComponentDescription d = {kAudioUnitType_Output, subtype, kAudioUnitManufacturer_Apple, 0, 0};
    AudioUnit u = NULL;
    AudioComponentInstanceNew(AudioComponentFindNext(NULL, &d), &u);
    return u;
}

static UInt32
unit_u32(AudioUnit u, AudioUnitPropertyID p, AudioUnitScope scope, AudioUnitElement e)
{
    UInt32 v = 99, size = sizeof v;
    return AudioUnitGetProperty(u, p, scope, e, &v, &size) ? 99 : v;
}

static void
units(void)
{
    AudioUnit u = output_unit(kAudioUnitSubType_DefaultOutput);
    AudioStreamBasicDescription f = {0}, hardware = {0};
    UInt32 size = sizeof f;
    OSStatus e = AudioUnitGetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &hardware, &size);
    check(!e && hardware.mSampleRate == 48000 && hardware.mChannelsPerFrame == 2, @"the default output unit has the device's format");
    struct Source s = {.step = 2 * M_PI * 440 / 22050, .level = 0.5f, .ints = true};
    f = (AudioStreamBasicDescription){22050, kAudioFormatLinearPCM, kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        2, 1, 2, 1, 16, 0};
    AURenderCallbackStruct c = {source, &s};
    e = AudioUnitSetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f);
    if (!e)
        e = AudioUnitSetProperty(u, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &c, sizeof c);
    AudioUnitAddRenderNotify(u, notified, &s);
    if (!e)
        e = AudioUnitInitialize(u);
    check(!e && !unit_u32(u, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0), @"it takes 22.05 kHz mono integers");
    e = AudioOutputUnitStart(u);
    check(!e && unit_u32(u, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0) == 1, @"it starts");
    run_for(0.6);
    e = AudioOutputUnitStop(u);
    int calls = s.calls;
    usleep(50000);
    check(!e && calls > 5 && calls == s.calls && s.notified == 2 * calls &&
        !unit_u32(u, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0),
        @"it stops, and its render notifications came before and after each call");
    heard_is(@"  440 Hz at 0.5 on both sides", 440, 0.5, 0.5, 0.6);
    AudioUnitSetParameter(u, kHALOutputParam_Volume, kAudioUnitScope_Global, 0, 0.5f, 0);
    AudioOutputUnitStart(u);
    run_for(0.4);
    AudioComponentInstanceDispose(u);
    heard_is(@"  and again at half its volume", 440, 0.25, 0.25, 0.4);

    u = output_unit(kAudioUnitSubType_HALOutput);
    s = (struct Source){.step = 2 * M_PI * 1000 / 48000, .level = 0.4f};
    SInt32 map[2] = {-1, 0};
    check(unit_u32(u, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0) == 1 &&
        unit_u32(u, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1) == 0 &&
        unit_u32(u, kAudioOutputUnitProperty_HasIO, kAudioUnitScope_Output, 0) == 1 &&
        unit_u32(u, kAudioOutputUnitProperty_HasIO, kAudioUnitScope_Input, 1) == 0, @"the HAL output unit has output on, and no input here");
    AudioObjectID device = unit_u32(u, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0);
    e = AudioUnitSetProperty(u, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, 4);
    if (!e)
        e = AudioUnitSetProperty(u, kAudioOutputUnitProperty_ChannelMap, kAudioUnitScope_Output, 0, map, sizeof map);
    if (!e)
        e = AudioUnitSetProperty(u, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &c, sizeof c);
    f = (AudioStreamBasicDescription){48000, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 8, 1, 8, 2, 32, 0};
    if (!e)
        e = AudioUnitSetProperty(u, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f);
    if (!e)
        e = AudioUnitInitialize(u);
    if (!e)
        e = AudioOutputUnitStart(u);
    run_for(0.4);
    AudioOutputUnitStop(u);
    AudioUnitUninitialize(u);
    AudioComponentInstanceDispose(u);
    check(!e, @"it plays on a device it is told, through a channel map");
    heard_is(@"  the first channel, on the right", 1000, 0, 0.4, 0.4);
}

/* --- audio queues --- */

struct QueueState {
    double phase, step;
    int left, calls, running;
    BOOL ran;
};

static void
fill(struct QueueState *s, AudioQueueBufferRef b)
{
    SInt16 *p = b->mAudioData;
    UInt32 frames = b->mAudioDataBytesCapacity / 4;
    for (UInt32 i = 0; i < frames; i++, s->phase += s->step)
        p[2 * i] = p[2 * i + 1] = (SInt16)lrint(sin(s->phase) * 0.5 * 32767);
    b->mAudioDataByteSize = frames * 4;
}

static void
queue_wants(void *data, AudioQueueRef q, AudioQueueBufferRef b)
{
    struct QueueState *s = data;
    s->calls++;
    if (s->left-- > 0) {
        fill(s, b);
        AudioQueueEnqueueBuffer(q, b, 0, NULL);
    } else if (s->left == -1) {
        AudioQueueStop(q, false);
    }
}

static void
queue_ran(void *data, AudioQueueRef q, AudioQueuePropertyID p)
{
    struct QueueState *s = data;
    UInt32 v = 0, size = sizeof v;
    AudioQueueGetProperty(q, p, &v, &size);
    s->running = (int)v;
    s->ran |= v;
}

static void
queues(void)
{
    AudioStreamBasicDescription f = {44100, kAudioFormatLinearPCM, kAudioFormatFlagIsSignedInteger | kAudioFormatFlagIsPacked,
        4, 1, 4, 2, 16, 0};
    struct QueueState s = {.step = 2 * M_PI * 600 / 44100, .left = 7}, *state = &s;
    AudioQueueRef q = NULL;
    OSStatus e = AudioQueueNewOutput(&f, queue_wants, &s, CFRunLoopGetCurrent(), kCFRunLoopCommonModes, 0, &q);
    AudioQueueAddPropertyListener(q, kAudioQueueProperty_IsRunning, queue_ran, &s);
    for (int i = 0; i < 3; i++) {
        AudioQueueBufferRef b;
        AudioQueueAllocateBuffer(q, 4410 * 4 / 2, &b); /* 50 ms */
        fill(&s, b);
        AudioQueueEnqueueBuffer(q, b, 0, NULL);
    }
    AudioTimeStamp now = {0};
    check(!e && AudioQueueGetCurrentTime(q, NULL, &now, NULL) == kAudioQueueErr_InvalidRunState, @"a queue has no time before it starts");
    e = AudioQueueStart(q, NULL);
    check(!e, @"it starts");
    run_for(0.25);
    AudioQueueGetCurrentTime(q, NULL, &now, NULL);
    check(s.ran && now.mSampleTime > 0.1 * 44100 && now.mSampleTime < 0.27 * 44100, @"it runs, and its time goes on");
    check(run_until(3, ^{ return (BOOL)(state->ran && !state->running); }) && s.calls == 10, @"it stops when its last buffer has played, every buffer having come back");
    if (s.calls != 10 || s.running)
        say(@"  %d came back, running %d\n", s.calls, s.running);
    AudioQueueDispose(q, true);
    heard_is(@"  600 Hz for ten buffers, unbroken", 600, 0.5, 0.5, 0.5);

    /* volume, pan, pausing and a dispatch queue */
    f = (AudioStreamBasicDescription){48000, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked, 4, 1, 4, 1, 32, 0};
    __block int back = 0;
    e = AudioQueueNewOutputWithDispatchQueue(&q, &f, 0, dispatch_get_main_queue(), ^(AudioQueueRef x, AudioQueueBufferRef b) { back++; });
    AudioQueueBufferRef b;
    AudioQueueAllocateBuffer(q, 48000 * 4, &b);
    for (int i = 0; i < 48000; i++)
        ((float *)b->mAudioData)[i] = (float)(0.8 * sin(2 * M_PI * 500 * i / 48000));
    b->mAudioDataByteSize = 48000 * 4;
    AudioQueueSetParameter(q, kAudioQueueParam_Volume, 0.5f);
    AudioQueueSetParameter(q, kAudioQueueParam_Pan, 1);
    UInt32 on = 1;
    AudioQueueSetProperty(q, kAudioQueueProperty_EnableLevelMetering, &on, 4);
    AudioQueueEnqueueBufferWithParameters(q, b, 0, NULL, 4800, 9600, 0, NULL, NULL, NULL);
    e = e ?: AudioQueueStart(q, NULL);
    run_for(0.3);
    AudioQueueLevelMeterState level = {0};
    UInt32 size = sizeof level;
    AudioQueueGetProperty(q, kAudioQueueProperty_CurrentLevelMeter, &level, &size);
    AudioQueuePause(q);
    AudioTimeStamp t1 = {0}, t2 = {0};
    AudioQueueGetCurrentTime(q, NULL, &t1, NULL);
    usleep(150000);
    AudioQueueGetCurrentTime(q, NULL, &t2, NULL);
    check(!e && t1.mSampleTime == t2.mSampleTime && t1.mSampleTime > 0.15 * 48000, @"a paused queue's time stands still");
    heard_is(@"  half volume, to the right, until it paused", 500, 0, 0.4, 0.3);
    AudioQueueStart(q, NULL);
    AudioQueueStop(q, false);
    size = sizeof on;
    check(run_until(3, ^{ UInt32 v = 1, n = 4; AudioQueueGetProperty(q, kAudioQueueProperty_IsRunning, &v, &n); return (BOOL)(!v); }) && back == 1,
        @"it goes on, and its buffer comes back on the dispatch queue");
    heard_is(@"  what was left of it, without the frames trimmed", 500, 0, 0.4, 0.4);
    check(about(level.mPeakPower, 0.4, 0.05), @"it metered its level");
    AudioQueueDispose(q, true);
}

/* --- files, engine, players --- */

static NSURL *
write_tone(NSString *name, OSType format, double frequency, double seconds)
{
    NSURL *url = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:name]];
    NSDictionary *settings = format == kAudioFormatLinearPCM ?
        @{AVFormatIDKey: @(format), AVSampleRateKey: @44100, AVNumberOfChannelsKey: @2, AVLinearPCMBitDepthKey: @16,
            AVLinearPCMIsFloatKey: @NO, AVLinearPCMIsBigEndianKey: @([name hasSuffix:@"aiff"])} :
        @{AVFormatIDKey: @(format), AVSampleRateKey: @44100, AVNumberOfChannelsKey: @2};
    @autoreleasepool {
        AVAudioFile *file = [[AVAudioFile alloc] initForWriting:url settings:settings error:NULL];
        AVAudioFrameCount n = (AVAudioFrameCount)(seconds * 44100);
        AVAudioPCMBuffer *buffer = [[AVAudioPCMBuffer alloc] initWithPCMFormat:file.processingFormat frameCapacity:n];
        buffer.frameLength = n;
        for (AVAudioFrameCount i = 0; i < n; i++)
            buffer.floatChannelData[0][i] = buffer.floatChannelData[1][i] = (float)(0.5 * sin(2 * M_PI * frequency * i / 44100));
        [file writeFromBuffer:buffer error:NULL];
    }
    return url;
}

static void
compressed_queue(NSURL *url)
{
    AudioFileID file = NULL;
    OSStatus e = AudioFileOpenURL((__bridge CFURLRef)url, kAudioFileReadPermission, 0, &file);
    AudioStreamBasicDescription f = {0};
    UInt32 size = sizeof f, most = 0;
    AudioFileGetProperty(file, kAudioFilePropertyDataFormat, &size, &f);
    size = sizeof most;
    AudioFileGetProperty(file, kAudioFilePropertyPacketSizeUpperBound, &size, &most);
    AudioQueueRef q = NULL;
    __block SInt64 packet = 0;
    __block BOOL ended = NO;
    e = e ?: AudioQueueNewOutputWithDispatchQueue(&q, &f, 0, dispatch_get_main_queue(), ^(AudioQueueRef x, AudioQueueBufferRef b) {
        UInt32 n = b->mPacketDescriptionCapacity, bytes = b->mAudioDataBytesCapacity;
        AudioFileReadPacketData(file, false, &bytes, b->mPacketDescriptions, packet, &n, b->mAudioData);
        packet += n;
        b->mAudioDataByteSize = bytes;
        b->mPacketDescriptionCount = n;
        if (n)
            AudioQueueEnqueueBuffer(x, b, 0, NULL);
        else if (!ended)
            ended = YES, AudioQueueStop(x, false);
    });
    AudioFileGetPropertyInfo(file, kAudioFilePropertyMagicCookieData, &size, NULL);
    void *cookie = malloc(size + 1);
    AudioFileGetProperty(file, kAudioFilePropertyMagicCookieData, &size, cookie);
    e = e ?: AudioQueueSetProperty(q, kAudioQueueProperty_MagicCookie, cookie, size);
    free(cookie);
    for (int i = 0; i < 3; i++) {
        AudioQueueBufferRef b;
        AudioQueueAllocateBufferWithPacketDescriptions(q, most * 8, 8, &b);
        UInt32 n = 8, bytes = most * 8;
        AudioFileReadPacketData(file, false, &bytes, b->mPacketDescriptions, packet, &n, b->mAudioData);
        packet += n;
        b->mAudioDataByteSize = bytes;
        b->mPacketDescriptionCount = n;
        e = e ?: AudioQueueEnqueueBuffer(q, b, 0, NULL);
    }
    e = e ?: AudioQueueStart(q, NULL);
    run_until(4, ^{ UInt32 v = 1, n = 4; AudioQueueGetProperty(q, kAudioQueueProperty_IsRunning, &v, &n); return (BOOL)(!v); });
    AudioQueueDispose(q, true);
    AudioFileClose(file);
    check(!e, @"a queue plays AAC packets");
    heard_is(@"  700 Hz", 700, 0.5, 0.5, 0.7);
}

static void
engine(NSURL *url)
{
    AVAudioEngine *engine = [AVAudioEngine new];
    AVAudioPlayerNode *node = [AVAudioPlayerNode new];
    AVAudioFile *file = [[AVAudioFile alloc] initForReading:url error:NULL];
    [engine attachNode:node];
    [engine connect:node to:engine.mainMixerNode format:file.processingFormat];
    engine.mainMixerNode.outputVolume = 0.5f;
    check([engine.outputNode outputFormatForBus:0].sampleRate == 48000, @"the engine's output node has the device's rate");
    __block _Atomic BOOL done = NO;
    [node scheduleFile:file atTime:nil completionCallbackType:AVAudioPlayerNodeCompletionDataPlayedBack
        completionHandler:^(AVAudioPlayerNodeCompletionCallbackType t) { done = YES; }];
    NSError *error = nil;
    BOOL ok = [engine startAndReturnError:&error];
    [node play];
    BOOL ended = run_until(4, ^{ return (BOOL)done; });
    run_for(0.1);
    [engine stop];
    check(ok && ended, @"AVAudioEngine plays a file to its end");
    heard_is(@"  300 Hz at half its volume", 300, 0.25, 0.25, 0.7);
}

/* A file on a disk that takes its time: longer for a read than the device has for a cycle. */
@interface SlowFile : AVAudioFile
@end
@implementation SlowFile
- (BOOL)readIntoBuffer:(AVAudioPCMBuffer *)buffer frameCount:(AVAudioFrameCount)frames error:(NSError **)error
{
    usleep(25000);
    return [super readIntoBuffer:buffer frameCount:frames error:error];
}
@end

static void
slow_file(NSURL *url)
{
    AVAudioEngine *engine = [AVAudioEngine new];
    AVAudioPlayerNode *node = [AVAudioPlayerNode new];
    SlowFile *file = [[SlowFile alloc] initForReading:url error:NULL];
    [engine attachNode:node];
    [engine connect:node to:engine.mainMixerNode format:file.processingFormat];
    /* (300 Hz is 147 frames, so that the pieces fit) */
    AVAudioFrameCount first = 147 * 450, each = 147 * 15;
    __block _Atomic int done = 0;
    AVAudioPlayerNodeCompletionHandler count = ^(AVAudioPlayerNodeCompletionCallbackType t) { done++; };
    [node scheduleSegment:file startingFrame:0 frameCount:first atTime:nil completionCallbackType:AVAudioPlayerNodeCompletionDataPlayedBack completionHandler:count];
    for (AVAudioFrameCount i = 0; i < 12; i++)
        [node scheduleSegment:file startingFrame:first + i * each frameCount:each atTime:nil completionCallbackType:AVAudioPlayerNodeCompletionDataPlayedBack completionHandler:count];
    BOOL ok = [engine startAndReturnError:NULL];
    [node play];
    BOOL ended = run_until(6, ^{ return (BOOL)(done == 13); });
    run_for(0.1);
    [engine stop];
    check(ok && ended, @"a file that is slow to read plays in thirteen pieces");
    heard_is(@"  300 Hz, unbroken", 300, 0.5, 0.5, 2.1);
}

@interface Ended : NSObject <AVAudioPlayerDelegate, NSSoundDelegate>
@property BOOL done;
@end
@implementation Ended
- (void)audioPlayerDidFinishPlaying:(AVAudioPlayer *)p successfully:(BOOL)f { self.done = f; }
- (void)sound:(NSSound *)s didFinishPlaying:(BOOL)f { self.done = f; }
@end

static void
audio_player(NSURL *aac)
{
    Ended *ended = [Ended new];
    AVAudioPlayer *p = [[AVAudioPlayer alloc] initWithContentsOfURL:aac error:NULL];
    p.delegate = ended;
    p.volume = 0.6f;
    p.pan = -1;
    [p play];
    run_for(0.3);
    NSTimeInterval at = p.currentTime;
    check(p.playing && at > 0.1 && at < 0.35, @"AVAudioPlayer plays, and its time goes on");
    check(run_until(3, ^{ return ended.done; }), @"it says when it has finished");
    heard_is(@"  700 Hz at 0.6, on the left", 700, 0.3, 0, 0.7);
}

static void
sound(NSURL *wave)
{
    Ended *ended = [Ended new];
    NSSound *sound = [[NSSound alloc] initWithContentsOfURL:wave byReference:YES];
    sound.delegate = ended;
    sound.volume = 0.5f;
    check([sound play] && sound.playing && about(sound.duration, 0.7, 0.01), @"NSSound plays");
    check(run_until(3, ^{ return ended.done; }) && !sound.playing, @"it says when it has finished");
    heard_is(@"  300 Hz at half its volume", 300, 0.25, 0.25, 0.7);
}

static void
system_sound(NSURL *wave)
{
    SystemSoundID ID = 0;
    AudioServicesCreateSystemSoundID((__bridge CFURLRef)wave, &ID);
    __block BOOL done = NO;
    AudioServicesPlaySystemSoundWithCompletion(ID, ^{ dispatch_async(dispatch_get_main_queue(), ^{ done = YES; }); });
    NSDate *start = [NSDate date];
    run_until(3, ^{ return done; });
    check(done && -start.timeIntervalSinceNow > 0.6, @"a system sound plays to its end before its completion");
    AudioServicesDisposeSystemSoundID(ID);
    heard_is(@"  300 Hz", 300, 0.5, 0.5, 0.7);
}

static void
av_player(NSURL *aac)
{
    AVPlayer *player = [AVPlayer playerWithURL:aac];
    player.volume = 0.5f;
    run_until(5, ^{ return (BOOL)(player.currentItem.status == AVPlayerItemStatusReadyToPlay); });
    __block BOOL finished = NO;
    id token = [NSNotificationCenter.defaultCenter addObserverForName:AVPlayerItemDidPlayToEndTimeNotification
        object:player.currentItem queue:nil usingBlock:^(NSNotification *n) { finished = YES; }];
    [player play];
    check(run_until(4, ^{ return finished; }), @"AVPlayer plays a sound file to its end");
    [NSNotificationCenter.defaultCenter removeObserver:token];
    heard_is(@"  700 Hz at half its volume", 700, 0.25, 0.25, 0.7);
    [player seekToTime:kCMTimeZero toleranceBefore:kCMTimeZero toleranceAfter:kCMTimeZero];
    player.muted = YES;
    [player play];
    run_for(0.3);
    [player pause];
    usleep(150000);
    Heard h = heard(700);
    check(h.left == 0 && h.right == 0, @"muted, it can't be heard");
}

/* Compressed and linear sample buffers, at their times on a synchronizer's clock. */
static void
renderer(NSURL *aac, BOOL linear)
{
    AVURLAsset *asset = [AVURLAsset URLAssetWithURL:aac options:nil];
    NSDictionary *pcm = @{AVFormatIDKey: @(kAudioFormatLinearPCM), AVLinearPCMBitDepthKey: @16, AVLinearPCMIsFloatKey: @NO};
    AVAssetReader *reader = [AVAssetReader assetReaderWithAsset:asset error:NULL];
    AVAssetReaderTrackOutput *output = [AVAssetReaderTrackOutput assetReaderTrackOutputWithTrack:
        [asset tracksWithMediaType:AVMediaTypeAudio].firstObject outputSettings:linear ? pcm : nil];
    [reader addOutput:output];
    [reader startReading];
    AVSampleBufferAudioRenderer *r = [AVSampleBufferAudioRenderer new];
    AVSampleBufferRenderSynchronizer *sync = [AVSampleBufferRenderSynchronizer new];
    [sync addRenderer:r];
    r.volume = 0.5f;
    __block int given = 0;
    __block BOOL all = NO;
    [r requestMediaDataWhenReadyOnQueue:dispatch_get_main_queue() usingBlock:^{
        while (r.readyForMoreMediaData && !all) {
            CMSampleBufferRef s = [output copyNextSampleBuffer];
            if (!s) {
                [r stopRequestingMediaData];
                all = YES;
                break;
            }
            [r enqueueSampleBuffer:s];
            CFRelease(s);
            given++;
        }
    }];
    run_until(3, ^{ return all; });
    [sync setRate:1 time:kCMTimeZero];
    run_for(0.9);
    BOOL going = r.status == AVQueuedSampleBufferRenderingStatusRendering;
    [sync setRate:0];
    check(all && given && going, linear ? @"the sample buffer renderer plays linear buffers" : @"  and AAC ones");
    /* (it catches the clock up: the first moments may be lost) */
    heard_is(@"  700 Hz at half its volume", 700, 0.25, 0.25, 0.68);
}

@interface Listener : NSObject <SCStreamOutput>
@property NSMutableData *left;
@property BOOL broken;
@property CMTime next;
@end
@implementation Listener
- (void)stream:(SCStream *)stream didOutputSampleBuffer:(CMSampleBufferRef)sb ofType:(SCStreamOutputType)type
{
    CMTime at = CMSampleBufferGetPresentationTimeStamp(sb);
    self.broken |= CMTIME_IS_VALID(self.next) && CMTimeCompare(at, self.next) != 0;
    self.next = CMTimeAdd(at, CMSampleBufferGetDuration(sb));
    size_t bytes = (size_t)CMSampleBufferGetNumSamples(sb) * 4;
    void *p = malloc(bytes);
    CMBlockBufferCopyDataBytes(CMSampleBufferGetDataBuffer(sb), 0, bytes, p);
    [self.left appendBytes:p length:bytes];
    free(p);
}
@end

/* Runs a program, and doesn't wait for it. */
static pid_t
run_program(const char *path, const char *a, const char *b)
{
    pid_t pid = 0;
    posix_spawn(&pid, path, NULL, NULL, (char *const[]){(char *)path, (char *)a, (char *)b, NULL}, environ);
    return pid;
}

/* Another program plays, and this one, which captures it, doesn't run at all for a while in the middle: the sound comes
   later then, and is whole. */
static void
late_capture(NSURL *wave)
{
    Listener *l = [Listener new];
    l.left = [NSMutableData data];
    l.next = kCMTimeInvalid;
    SCStreamConfiguration *c = [SCStreamConfiguration new];
    c.width = c.height = 16;
    c.capturesAudio = YES;
    SCStream *stream = [[SCStream alloc] initWithFilter:[SCContentFilter new] configuration:c delegate:nil];
    [stream addStreamOutput:l type:SCStreamOutputTypeAudio sampleHandlerQueue:dispatch_get_main_queue() error:NULL];
    tell_server(3); /* (hearing other programs takes the user's leave) */
    __block BOOL started = NO, stopped = NO;
    [stream startCaptureWithCompletionHandler:^(NSError *e) { started = YES; }];
    run_until(5, ^{ return started; });
    run_for(0.2);
    pid_t player = run_program(program, "play", wave.path.UTF8String);
    run_until(10, ^{
        const float *q = l.left.bytes;
        size_t n = l.left.length / 4;
        return (BOOL)(n > 4800 && fabsf(q[n - 1]) + fabsf(q[n - 7]) + fabsf(q[n - 29]) > 0.1);
    });
    char stop[128];
    snprintf(stop, sizeof stop, "kill -STOP %d; sleep 0.15; kill -CONT %d", getpid(), getpid());
    pid_t stopper = run_program("/bin/sh", "-c", stop);
    run_for(1.2);
    waitpid(stopper, NULL, 0);
    [stream stopCaptureWithCompletionHandler:^(NSError *e) { stopped = YES; }];
    run_until(10, ^{ return stopped; });
    waitpid(player, NULL, 0);
    size_t from, to, frames = l.left.length / 4;
    const float *q = l.left.bytes;
    sounding(q, frames, 1, &from, &to);
    double level = to > from ? tone(q + from, to - from, 1, 0, 300, 48000) : 0, seconds = (double)(to - from) / 48000;
    size_t gap = to > from ? longest_gap(q, from, to, 1) : 0;
    BOOL ok = !l.broken && about(level, 0.5, 0.03) && about(seconds, 0.7, 0.05) && gap < 32;
    check(ok, @"  and all of it, also when it couldn't listen for a while");
    if (!ok)
        say(@"  %.3f for %.3f s, a gap of %zu, broken %d\n", level, seconds, gap, l.broken);
    heard(300);
}

/* (what the program does that late_capture runs) */
static int
play(const char *path)
{
    audio_need_finch();
    if (!getenv("FINCH_AUDIO_SERVICE"))
        return 1;
    AVAudioPlayer *p = [[AVAudioPlayer alloc] initWithContentsOfURL:[NSURL fileURLWithPath:@(path)] error:NULL];
    [p play];
    run_for(1);
    return 0;
}

/* A capture's sound is what programs play: here this one's, with and without itself. */
static void
capture(NSURL *wave, BOOL without)
{
    Listener *l = [Listener new];
    l.left = [NSMutableData data];
    l.next = kCMTimeInvalid;
    SCStreamConfiguration *c = [SCStreamConfiguration new];
    c.width = c.height = 16;
    c.capturesAudio = YES;
    c.excludesCurrentProcessAudio = without;
    SCStream *stream = [[SCStream alloc] initWithFilter:[SCContentFilter new] configuration:c delegate:nil];
    [stream addStreamOutput:l type:SCStreamOutputTypeAudio sampleHandlerQueue:dispatch_get_main_queue() error:NULL];
    __block BOOL started = NO, stopped = NO;
    __block NSError *error = nil;
    [stream startCaptureWithCompletionHandler:^(NSError *e) { error = e; started = YES; }];
    run_until(5, ^{ return started; });
    if (error)
        say(@"  start: %s\n", error.localizedDescription.UTF8String);
    run_for(0.2);
    AVAudioPlayer *p = [[AVAudioPlayer alloc] initWithContentsOfURL:wave error:NULL];
    [p play];
    run_for(1);
    [stream stopCaptureWithCompletionHandler:^(NSError *e) { stopped = YES; }];
    run_until(5, ^{ return stopped; });
    size_t from, to, frames = l.left.length / 4;
    const float *q = l.left.bytes;
    sounding(q, frames, 1, &from, &to);
    double level = to > from ? tone(q + from, to - from, 1, 0, 300, 48000) : 0;
    double seconds = (double)(to - from) / 48000;
    BOOL ok = !error && !l.broken && frames > 48000 && (without ? level == 0 :
        about(level, 0.5, 0.03) && about(seconds, 0.7, 0.05) && longest_gap(q, from, to, 1) < 32);
    check(ok, without ? @"  but not itself, if it asks" : @"ScreenCaptureKit records what programs play");
    if (!ok)
        say(@"  %.3f for %.3f s of %.3f, broken %d\n", level, seconds, frames / 48000.0, l.broken);
    heard(300);
}

/* AVAudioSession's route and hardware values are the default output's (Catalyst's class: by name). */
static void
session(void)
{
    id s = ((id(*)(id, SEL))objc_msgSend)(NSClassFromString(@"AVAudioSession"), sel_registerName("sharedInstance"));
    NSArray *outputs = [s valueForKeyPath:@"currentRoute.outputs"];
    id port = outputs.firstObject;
    BOOL ok = outputs.count == 1 && [[port valueForKey:@"UID"] isEqual:@"org.finch.audio.null"] &&
        [[port valueForKey:@"channels"] count] == 2 && [[s valueForKeyPath:@"currentRoute.inputs"] count] == 0;
    check(ok, @"the audio session's route is the default output");
    if (!ok)
        say(@"  %s\n", outputs.description.UTF8String);
    ok = [[s valueForKey:@"sampleRate"] doubleValue] == 48000 && [[s valueForKey:@"outputNumberOfChannels"] intValue] == 2 &&
        [[s valueForKey:@"IOBufferDuration"] doubleValue] > 0 && [[s valueForKey:@"outputVolume"] floatValue] == 1;
    check(ok, @"  with its rate, channels, buffer and volume");
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc > 2 && !strcmp(argv[1], "play"))
            return play(argv[2]);
        program = argv[0];
        /* (in a process of its own: late_capture stops it for a while, which a shell would take for its end) */
        if (!getenv("FINCH_TEST_INNER")) {
            setenv("FINCH_TEST_INNER", "1", 1);
            pid_t inner = 0;
            int status = 1;
            if (posix_spawn(&inner, program, NULL, NULL, argv, environ) || waitpid(inner, &status, 0) != inner)
                return 1;
            return WIFEXITED(status) ? WEXITSTATUS(status) : 128 + WTERMSIG(status);
        }
        const char *only = argc > 1 ? argv[1] : "";
        audio_server_start();
        AudioObjectPropertyAddress a = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, 0};
        AudioObjectID device = kAudioObjectUnknown;
        UInt32 size = sizeof device;
        AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, &device);
        a.mSelector = kAudioDeviceProcessorOverload;
        AudioObjectAddPropertyListener(device, &a, overloaded, NULL);
#define PART(name) (!*only || !strcmp(only, name))
        NSURL *wave = write_tone(@"finch-playback.wav", kAudioFormatLinearPCM, 300, 0.7);
        NSURL *aac = write_tone(@"finch-playback.m4a", kAudioFormatMPEG4AAC, 700, 0.7);
        if (PART("units"))
            part(^{ units(); });
        if (PART("queues"))
            part(^{ queues(); });
        if (PART("aac"))
            part(^{ compressed_queue(aac); });
        if (PART("engine")) {
            part(^{ engine(wave); });
            NSURL *slow = write_tone(@"finch-playback-slow.wav", kAudioFormatLinearPCM, 300, 2.2);
            part(^{ slow_file(slow); });
            [NSFileManager.defaultManager removeItemAtURL:slow error:NULL];
        }
        if (PART("players")) {
            part(^{ audio_player(aac); });
            part(^{ sound(wave); });
            part(^{ system_sound(wave); });
            part(^{ av_player(aac); });
        }
        if (PART("session"))
            part(^{ session(); });
        if (PART("renderer"))
            for (int linear = 1; linear >= 0; linear--)
                part(^{ renderer(aac, linear); });
        if (PART("capture"))
            for (int without = 0; without < 2; without++)
                part(^{ capture(wave, without); });
        if (PART("capture"))
            part(^{ late_capture(wave); });
        [NSFileManager.defaultManager removeItemAtURL:wave error:NULL];
        [NSFileManager.defaultManager removeItemAtURL:aac error:NULL];
        printf("%d failures\n", failures);
    }
    return failures != 0;
}
