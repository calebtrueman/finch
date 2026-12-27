/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The output units' device side: an IOProc on their device (the default one, followed as it
 * changes, or for the HAL output unit any) that pulls the unit's render callback in the
 * program's format, converts it to the device's rate and lays it on the device's channels;
 * and the other way, its input for the program's input callback.
 *
 * Element 0 is output: its input scope has the program's format, its output scope the device's.
 * Element 1 is input: its output scope has the program's format, its input scope the device's.
 */
#include "AudioOutputUnit.h"
#include <dispatch/dispatch.h>
#include <math.h>
#include <os/lock.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

#define MAX_CHANNELS 64
#define CHUNK 4096 /* frames an IOProc gets at most */

typedef struct {
    AudioBufferList list;
    AudioBuffer more[MAX_CHANNELS - 1];
} BufferList;

struct FinchOutput {
    struct FinchOutputHost host;
    OSType subtype;
    os_unfair_lock lock; /* the callbacks, which may be set while it plays */
    AURenderCallbackStruct render, inputCallback;
    AudioStreamBasicDescription client[2], hardware[2]; /* output, input */
    bool formatSet[2];
    bool enabled[2];
    SInt32 map[2][MAX_CHANNELS];
    UInt32 mapped[2];
    AudioObjectID device;
    AudioDeviceIOProcID proc;
    bool initialized, running, atZero, following; /* (following the default device) */
    AudioTimeStamp startTime;
    _Atomic Float32 volume;
    /* while it plays */
    AudioConverterRef converter, inputConverter;
    UInt8 *pulled;
    UInt32 pulledFrames;
    float *converted; /* a channel after another */
    double clientTime;
    bool clientTimeSet;
    OSStatus pullError;
    AudioTimeStamp cycleTime;
    const AudioBufferList *input;
    _Atomic uintptr_t cycleThread; /* the thread its IOProc is being called on, or 0 */
    UInt32 inputFrames;
    UInt8 *inputBuffer;
    AudioObjectPropertyListenerBlock defaultChanged, deviceChanged;
};

static const void *const on_queue = &on_queue;

/* Where units follow changes of their devices, one at a time. */
static dispatch_queue_t
output_queue(void)
{
    static dispatch_once_t once;
    static dispatch_queue_t queue;
    dispatch_once(&once, ^{
        queue = dispatch_queue_create("org.finch.audio.outputunits", DISPATCH_QUEUE_SERIAL);
        dispatch_queue_set_specific(queue, on_queue, (void *)1, NULL);
    });
    return queue;
}

static void
in_order(void (^work)(void))
{
    if (dispatch_get_specific(on_queue))
        work();
    else
        dispatch_sync(output_queue(), work);
}

/* --- the device --- */

static bool
device_value(AudioObjectID object, AudioObjectPropertySelector selector, AudioObjectPropertyScope scope, void *value, UInt32 size)
{
    AudioObjectPropertyAddress a = {selector, scope, kAudioObjectPropertyElementMain};
    return !AudioObjectGetPropertyData(object, &a, 0, NULL, &size, value);
}

static UInt32
device_channels(AudioObjectID device, bool input)
{
    union {
        AudioBufferList list;
        UInt8 room[sizeof(BufferList)];
    } b = {0};
    UInt32 channels = 0;
    if (device_value(device, kAudioDevicePropertyStreamConfiguration,
            input ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput, &b, sizeof b))
        for (UInt32 i = 0; i < b.list.mNumberBuffers; i++)
            channels += b.list.mBuffers[i].mNumberChannels;
    return channels < MAX_CHANNELS ? channels : MAX_CHANNELS;
}

static AudioStreamBasicDescription
planar(double rate, UInt32 channels)
{
    return (AudioStreamBasicDescription){rate, kAudioFormatLinearPCM,
        kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved, 4, 1, 4, channels, 32, 0};
}

/* Learns the device's formats; the program's follow until it sets its own. */
static void
learn_device(struct FinchOutput *o)
{
    Float64 rate = 0;
    if (o->device)
        device_value(o->device, kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, &rate, sizeof rate);
    for (int i = 0; i < 2; i++) {
        UInt32 channels = o->device && rate > 0 ? device_channels(o->device, i) : 0;
        o->hardware[i] = channels ? planar(rate, channels) : (AudioStreamBasicDescription){0};
        if (!o->formatSet[i])
            o->client[i] = planar(rate > 0 ? rate : 44100, i && channels ? channels : 2);
    }
}

static AudioObjectID
default_device(struct FinchOutput *o)
{
    AudioObjectID device = kAudioObjectUnknown;
    device_value(kAudioObjectSystemObject, o->subtype == kAudioUnitSubType_SystemOutput ?
        kAudioHardwarePropertyDefaultSystemOutputDevice : kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal, &device, sizeof device);
    return device;
}

/* --- playing --- */

static size_t
sample_bytes(const AudioStreamBasicDescription *f)
{
    return f->mFormatFlags & kAudioFormatFlagIsNonInterleaved ? f->mBytesPerFrame : f->mBytesPerFrame / f->mChannelsPerFrame;
}

/* Lays frames of a format out in memory as a buffer list. */
static void
lay_out(BufferList *b, const AudioStreamBasicDescription *f, UInt32 frames, UInt8 *memory)
{
    bool apart = f->mFormatFlags & kAudioFormatFlagIsNonInterleaved;
    b->list.mNumberBuffers = apart ? f->mChannelsPerFrame : 1;
    for (UInt32 i = 0; i < b->list.mNumberBuffers; i++)
        b->list.mBuffers[i] = (AudioBuffer){apart ? 1 : f->mChannelsPerFrame, frames * f->mBytesPerFrame,
            memory ? memory + (size_t)i * frames * f->mBytesPerFrame : NULL};
}

/* Pulls the program's sound for the converter, at most a slice at a time. */
static OSStatus
pull(AudioConverterRef converter, UInt32 *ioPackets, AudioBufferList *ioData, AudioStreamPacketDescription **descriptions, void *data)
{
    struct FinchOutput *o = data;
    const AudioStreamBasicDescription *f = &o->client[0];
    UInt32 frames = *ioPackets < o->pulledFrames ? *ioPackets : o->pulledFrames;
    BufferList b;
    os_unfair_lock_lock(&o->lock);
    AURenderCallbackStruct callback = o->render;
    os_unfair_lock_unlock(&o->lock);
    lay_out(&b, f, frames, o->pulled);
    AudioTimeStamp time = o->cycleTime;
    time.mSampleTime = o->clientTime;
    AudioUnitRenderActionFlags flags = kAudioUnitRenderAction_PreRender;
    OSStatus error = o->host.notifyRender(o->host.unit, &flags, &time, 0, frames, &b.list);
    flags = 0;
    if (!error)
        error = callback.inputProc ? callback.inputProc(callback.inputProcRefCon, &flags, &time, 0, frames, &b.list) :
            kAudioUnitErr_NoConnection;
    if (error || (flags & kAudioUnitRenderAction_OutputIsSilence))
        for (UInt32 i = 0; i < b.list.mNumberBuffers; i++)
            if (b.list.mBuffers[i].mData)
                memset(b.list.mBuffers[i].mData, f->mFormatFlags & (kAudioFormatFlagIsFloat | kAudioFormatFlagIsSignedInteger) ||
                    f->mBitsPerChannel != 8 ? 0 : 0x80, b.list.mBuffers[i].mDataByteSize);
    flags |= kAudioUnitRenderAction_PostRender | (error ? kAudioUnitRenderAction_PostRenderError : 0);
    o->host.notifyRender(o->host.unit, &flags, &time, 0, frames, &b.list);
    o->pullError = error;
    /* (the callback may give fewer frames, or buffers of its own) */
    UInt32 given = frames;
    for (UInt32 i = 0; i < b.list.mNumberBuffers && i < ioData->mNumberBuffers; i++) {
        UInt32 n = b.list.mBuffers[i].mData ? b.list.mBuffers[i].mDataByteSize / f->mBytesPerFrame : 0;
        given = n < given ? n : given;
        ioData->mBuffers[i] = b.list.mBuffers[i];
    }
    for (UInt32 i = 0; i < ioData->mNumberBuffers; i++)
        ioData->mBuffers[i].mDataByteSize = given * f->mBytesPerFrame;
    o->clientTime += frames;
    *ioPackets = given;
    return noErr;
}

static void
play_cycle(struct FinchOutput *o, AudioBufferList *out, const AudioTimeStamp *time)
{
    UInt32 channels = o->client[0].mChannelsPerFrame, frames = 0;
    for (UInt32 i = 0; i < out->mNumberBuffers && !frames; i++)
        if (out->mBuffers[i].mData)
            frames = out->mBuffers[i].mDataByteSize / 4 / out->mBuffers[i].mNumberChannels;
    if (!frames || frames > CHUNK || !o->converter)
        return;
    o->cycleTime = *time;
    if (!o->clientTimeSet) {
        o->clientTime = o->atZero ? 0 : floor(time->mSampleTime * o->client[0].mSampleRate / o->hardware[0].mSampleRate);
        o->clientTimeSet = true;
    }
    BufferList b;
    AudioStreamBasicDescription f = planar(o->hardware[0].mSampleRate, channels);
    lay_out(&b, &f, frames, (UInt8 *)o->converted);
    UInt32 packets = frames;
    if (AudioConverterFillComplexBuffer(o->converter, pull, o, &packets, &b.list, NULL))
        packets = 0;
    /* on the device's channels: as mapped, or one after another (one channel: on the first two) */
    Float32 volume = atomic_load_explicit(&o->volume, memory_order_relaxed);
    UInt32 channel = 0;
    for (UInt32 i = 0; i < out->mNumberBuffers; i++) {
        AudioBuffer *to = &out->mBuffers[i];
        for (UInt32 c = 0; c < to->mNumberChannels; c++, channel++) {
            SInt32 from = o->mapped[0] ? (channel < o->mapped[0] ? o->map[0][channel] : -1) :
                channel < channels ? (SInt32)channel : channels == 1 && channel == 1 ? 0 : -1;
            if (from < 0 || from >= (SInt32)channels || !to->mData)
                continue;
            const float *in = o->converted + (size_t)from * frames;
            float *samples = (float *)to->mData + c;
            for (UInt32 n = 0; n < packets; n++)
                samples[(size_t)n * to->mNumberChannels] = in[n] * volume;
        }
    }
}

static OSStatus
io_proc(AudioObjectID device, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *inTime,
    AudioBufferList *out, const AudioTimeStamp *outTime, void *data)
{
    struct FinchOutput *o = data;
    atomic_store(&o->cycleThread, (uintptr_t)pthread_self());
    if (o->enabled[1] && in->mNumberBuffers) {
        os_unfair_lock_lock(&o->lock);
        AURenderCallbackStruct callback = o->inputCallback;
        os_unfair_lock_unlock(&o->lock);
        o->input = in;
        o->inputFrames = in->mBuffers[0].mDataByteSize / 4 / in->mBuffers[0].mNumberChannels;
        AudioUnitRenderActionFlags flags = 0;
        if (callback.inputProc)
            callback.inputProc(callback.inputProcRefCon, &flags, inTime, 1, o->inputFrames, NULL);
    }
    if (o->enabled[0])
        play_cycle(o, out, outTime);
    o->input = NULL;
    atomic_store(&o->cycleThread, 0);
    return noErr;
}

typedef struct {
    BufferList list;
    bool given;
    UInt32 frames;
} InputFeed;

static OSStatus
feed_input(AudioConverterRef converter, UInt32 *ioPackets, AudioBufferList *ioData, AudioStreamPacketDescription **descriptions, void *data)
{
    InputFeed *feed = data;
    *ioPackets = feed->given ? 0 : feed->frames;
    for (UInt32 i = 0; i < ioData->mNumberBuffers; i++)
        ioData->mBuffers[i] = feed->list.list.mBuffers[i];
    feed->given = true;
    return noErr;
}

OSStatus
_FinchOutputRenderInput(struct FinchOutput *o, UInt32 frames, AudioBufferList *data)
{
    const AudioStreamBasicDescription *f = &o->client[1];
    if (!o->enabled[1] || !o->inputConverter)
        return kAudioUnitErr_NoConnection;
    if (!o->input)
        return kAudioUnitErr_CannotDoInCurrentContext;
    if (frames != o->inputFrames)
        return kAudioUnitErr_TooManyFramesToProcess;
    BufferList mine;
    lay_out(&mine, f, frames, o->inputBuffer);
    if (data->mNumberBuffers != mine.list.mNumberBuffers)
        return kAudio_ParamError;
    for (UInt32 i = 0; i < data->mNumberBuffers; i++) {
        if (!data->mBuffers[i].mData) /* (none given: ours) */
            data->mBuffers[i] = mine.list.mBuffers[i];
        else if (data->mBuffers[i].mDataByteSize < mine.list.mBuffers[i].mDataByteSize)
            return kAudio_ParamError;
    }
    /* the device's channels, as mapped, one buffer each */
    InputFeed feed = {.frames = frames};
    AudioStreamBasicDescription planes = planar(f->mSampleRate, f->mChannelsPerFrame);
    lay_out(&feed.list, &planes, frames, (UInt8 *)o->converted);
    memset(o->converted, 0, (size_t)frames * f->mChannelsPerFrame * sizeof(float));
    for (UInt32 c = 0; c < f->mChannelsPerFrame; c++) {
        SInt32 from = o->mapped[1] ? (c < o->mapped[1] ? o->map[1][c] : -1) : (SInt32)c;
        for (UInt32 i = 0; i < o->input->mNumberBuffers && from >= 0; i++) {
            const AudioBuffer *b = &o->input->mBuffers[i];
            if (from >= (SInt32)b->mNumberChannels) {
                from -= (SInt32)b->mNumberChannels;
                continue;
            }
            for (UInt32 n = 0; b->mData && n < frames; n++)
                o->converted[(size_t)c * frames + n] = ((const float *)b->mData)[(size_t)n * b->mNumberChannels + (UInt32)from];
            break;
        }
    }
    UInt32 packets = frames;
    AudioConverterReset(o->inputConverter);
    return AudioConverterFillComplexBuffer(o->inputConverter, feed_input, &feed, &packets, data, NULL);
}

/* --- starting and stopping --- */

static void
free_memory(struct FinchOutput *o)
{
    if (o->converter)
        AudioConverterDispose(o->converter);
    if (o->inputConverter)
        AudioConverterDispose(o->inputConverter);
    free(o->pulled);
    free(o->converted);
    free(o->inputBuffer);
    o->converter = o->inputConverter = NULL;
    o->pulled = o->inputBuffer = NULL;
    o->converted = NULL;
}

static OSStatus
allocate_memory(struct FinchOutput *o)
{
    free_memory(o);
    if (!o->device)
        return noErr; /* (it initializes, and can't start) */
    UInt32 channels = MAX_CHANNELS;
    o->pulledFrames = *o->host.maximumFrames;
    if (o->enabled[0] && o->hardware[0].mChannelsPerFrame) {
        AudioStreamBasicDescription to = planar(o->hardware[0].mSampleRate, o->client[0].mChannelsPerFrame);
        if (AudioConverterNew(&o->client[0], &to, &o->converter))
            return kAudioUnitErr_FormatNotSupported;
        o->pulled = calloc(o->pulledFrames, sample_bytes(&o->client[0]) * o->client[0].mChannelsPerFrame);
    }
    if (o->enabled[1]) {
        AudioStreamBasicDescription from = planar(o->client[1].mSampleRate, o->client[1].mChannelsPerFrame);
        if (o->client[1].mSampleRate != o->hardware[1].mSampleRate || AudioConverterNew(&from, &o->client[1], &o->inputConverter))
            return kAudioUnitErr_FormatNotSupported; /* (input isn't converted to another rate, as with Apple's) */
        o->inputBuffer = calloc(CHUNK, sample_bytes(&o->client[1]) * o->client[1].mChannelsPerFrame);
    }
    o->converted = calloc((size_t)CHUNK * channels, sizeof(float));
    return noErr;
}

static OSStatus
start_device(struct FinchOutput *o)
{
    if (!o->device || (o->enabled[0] && !o->converter && !o->enabled[1]))
        return kAudioUnitErr_NoConnection;
    o->clientTimeSet = false;
    OSStatus error = AudioDeviceCreateIOProcID(o->device, io_proc, o, &o->proc);
    if (error)
        return error;
    /* (streams of a side that isn't used are off: listening to nobody's microphone) */
    for (int i = 0; i < 2; i++) {
        AudioObjectPropertyAddress a = {kAudioDevicePropertyIOProcStreamUsage,
            i ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput, kAudioObjectPropertyElementMain};
        UInt32 size = 0;
        if (o->enabled[i] || AudioObjectGetPropertyDataSize(o->device, &a, 0, NULL, &size) || !size)
            continue;
        AudioHardwareIOProcStreamUsage *usage = calloc(1, size);
        usage->mIOProc = (void *)o->proc;
        usage->mNumberStreams = (UInt32)((size - offsetof(AudioHardwareIOProcStreamUsage, mStreamIsOn)) / sizeof(UInt32));
        if (usage->mNumberStreams)
            AudioObjectSetPropertyData(o->device, &a, 0, NULL, size, usage);
        free(usage);
    }
    if (o->startTime.mFlags & (kAudioTimeStampSampleTimeValid | kAudioTimeStampHostTimeValid)) {
        AudioTimeStamp when = o->startTime;
        error = AudioDeviceStartAtTime(o->device, o->proc, &when, 0);
    } else {
        error = AudioDeviceStart(o->device, o->proc);
    }
    if (error) {
        AudioDeviceDestroyIOProcID(o->device, o->proc);
        o->proc = NULL;
    }
    return error;
}

static void
stop_device(struct FinchOutput *o)
{
    if (!o->proc)
        return;
    AudioDeviceStop(o->device, o->proc);
    AudioDeviceDestroyIOProcID(o->device, o->proc);
    o->proc = NULL;
}

/* --- following the device --- */

static void
watch(struct FinchOutput *o, bool on)
{
    AudioObjectPropertyAddress a = {kAudioDevicePropertyNominalSampleRate, kAudioObjectPropertyScopeGlobal, 0};
    if (!o->device)
        return;
    if (on)
        AudioObjectAddPropertyListenerBlock(o->device, &a, output_queue(), o->deviceChanged);
    else
        AudioObjectRemovePropertyListenerBlock(o->device, &a, output_queue(), o->deviceChanged);
}

/* Moves to a device, or takes in what changed about this one, without the program noticing more
   than that the format of the device is another. (On the queue.) */
static OSStatus
use_device(struct FinchOutput *o, AudioObjectID device)
{
    bool moved = device != o->device;
    AudioStreamBasicDescription before = o->hardware[0];
    bool running = o->running;
    if (running)
        stop_device(o);
    if (moved) {
        watch(o, false);
        o->device = device;
        watch(o, true);
    }
    learn_device(o);
    OSStatus error = noErr;
    if (o->initialized)
        error = allocate_memory(o);
    if (running && !error)
        error = start_device(o);
    if (running && error)
        o->running = false;
    if (moved)
        o->host.notifyProperty(o->host.unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0);
    if (memcmp(&before, &o->hardware[0], sizeof before))
        o->host.notifyProperty(o->host.unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0);
    if (running && !o->running)
        o->host.notifyProperty(o->host.unit, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0);
    return error;
}

static AudioObjectPropertyAddress
default_address(const struct FinchOutput *o)
{
    return (AudioObjectPropertyAddress){o->subtype == kAudioUnitSubType_SystemOutput ?
        kAudioHardwarePropertyDefaultSystemOutputDevice : kAudioHardwarePropertyDefaultOutputDevice,
        kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
}

static void
follow(struct FinchOutput *o, bool on)
{
    AudioObjectPropertyAddress a = default_address(o);
    if (on == o->following)
        return;
    o->following = on;
    if (on)
        AudioObjectAddPropertyListenerBlock(kAudioObjectSystemObject, &a, output_queue(), o->defaultChanged);
    else
        AudioObjectRemovePropertyListenerBlock(kAudioObjectSystemObject, &a, output_queue(), o->defaultChanged);
}

/* (Units that still exist: a change may be on its way to one that's just gone.) */
static struct FinchOutput *living[256];

static bool
lives(const struct FinchOutput *o)
{
    for (size_t i = 0; i < sizeof living / sizeof *living; i++)
        if (living[i] == o)
            return true;
    return false;
}

struct FinchOutput *
_FinchOutputNew(OSType subtype, struct FinchOutputHost host)
{
    struct FinchOutput *o = calloc(1, sizeof *o);
    if (!o)
        return NULL;
    o->host = host;
    o->subtype = subtype;
    o->lock = OS_UNFAIR_LOCK_INIT;
    o->enabled[0] = true;
    atomic_init(&o->volume, 1);
    o->defaultChanged = Block_copy(^(UInt32 n, const AudioObjectPropertyAddress *a) {
        if (lives(o) && o->following)
            use_device(o, default_device(o));
    });
    o->deviceChanged = Block_copy(^(UInt32 n, const AudioObjectPropertyAddress *a) {
        if (lives(o))
            use_device(o, o->device);
    });
    in_order(^{
        for (size_t i = 0; i < sizeof living / sizeof *living; i++)
            if (!living[i]) {
                living[i] = o;
                break;
            }
        o->device = default_device(o);
        watch(o, true);
        learn_device(o);
        if (subtype != kAudioUnitSubType_HALOutput)
            follow(o, true);
    });
    return o;
}

void
_FinchOutputDispose(struct FinchOutput *o)
{
    if (!o)
        return;
    in_order(^{
        for (size_t i = 0; i < sizeof living / sizeof *living; i++)
            if (living[i] == o)
                living[i] = NULL;
        follow(o, false);
        watch(o, false);
        stop_device(o);
        free_memory(o);
    });
    Block_release(o->defaultChanged);
    Block_release(o->deviceChanged);
    free(o);
}

OSStatus
_FinchOutputInitialize(struct FinchOutput *o)
{
    __block OSStatus error;
    in_order(^{
        error = !o->enabled[0] && !o->enabled[1] ? kAudioUnitErr_FailedInitialization :
            o->enabled[1] && o->device && !o->hardware[1].mChannelsPerFrame ? kAudioUnitErr_FormatNotSupported : allocate_memory(o);
        o->initialized = !error;
    });
    return error;
}

void
_FinchOutputUninitialize(struct FinchOutput *o)
{
    in_order(^{
        stop_device(o);
        o->running = o->initialized = false;
        free_memory(o);
    });
}

OSStatus
_FinchOutputStart(struct FinchOutput *o)
{
    __block OSStatus error = noErr;
    __block bool started = false;
    in_order(^{
        if (o->running)
            return;
        error = start_device(o);
        started = o->running = !error;
    });
    if (started)
        o->host.notifyProperty(o->host.unit, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0);
    return error;
}

OSStatus
_FinchOutputStop(struct FinchOutput *o)
{
    /* (from the render callback: the IOProc is stopped where it is, not by the queue, which may be
       waiting for this very cycle to end) */
    bool stopped = o->running;
    if (atomic_load(&o->cycleThread) == (uintptr_t)pthread_self()) {
        AudioObjectID device = o->device;
        AudioDeviceIOProcID proc = o->proc;
        o->running = false;
        if (proc)
            AudioDeviceStop(device, proc);
        dispatch_async(output_queue(), ^{
            if (lives(o) && !o->running && o->proc == proc)
                stop_device(o);
        });
    } else {
        in_order(^{
            stop_device(o);
            o->running = false;
        });
    }
    if (stopped)
        o->host.notifyProperty(o->host.unit, kAudioOutputUnitProperty_IsRunning, kAudioUnitScope_Global, 0);
    return noErr;
}

bool _FinchOutputHasDevice(struct FinchOutput *o) { return o->device != kAudioObjectUnknown; }
bool _FinchOutputRunning(struct FinchOutput *o) { return o->running; }

Float32
_FinchOutputVolume(struct FinchOutput *o, const Float32 *set)
{
    if (set)
        atomic_store(&o->volume, *set);
    return atomic_load(&o->volume);
}

/* --- properties --- */

OSStatus
_FinchOutputPropertyInfo(struct FinchOutput *o, AudioUnitPropertyID property, AudioUnitScope scope, AudioUnitElement element,
    UInt32 *size, Boolean *writable)
{
    bool hal = o->subtype == kAudioUnitSubType_HALOutput, write = true;
    UInt32 bytes;
    switch (property) {
    case kAudioUnitProperty_StreamFormat:
        if (scope != kAudioUnitScope_Input && scope != kAudioUnitScope_Output)
            return kAudioUnitErr_InvalidScope;
        if (element > (hal ? 1 : 0))
            return kAudioUnitErr_InvalidElement;
        bytes = sizeof(AudioStreamBasicDescription);
        write = (scope == kAudioUnitScope_Input) == (element == 0);
        break;
    case kAudioUnitProperty_SetRenderCallback:
        if (scope != kAudioUnitScope_Input && scope != kAudioUnitScope_Global)
            return kAudioUnitErr_InvalidScope;
        if (element)
            return kAudioUnitErr_InvalidElement;
        bytes = sizeof(AURenderCallbackStruct);
        break;
    case kAudioUnitProperty_ElementCount:
        bytes = sizeof(UInt32), write = false;
        break;
    case kAudioUnitProperty_SampleRate:
    case kAudioUnitProperty_Latency:
        bytes = sizeof(Float64), write = false;
        break;
    case kAudioOutputUnitProperty_CurrentDevice:
        bytes = sizeof(AudioObjectID);
        write = hal;
        break;
    case kAudioOutputUnitProperty_IsRunning:
        bytes = sizeof(UInt32), write = false;
        break;
    case FINCH_FOLLOW_DEFAULT:
        if (!hal)
            return kAudioUnitErr_InvalidProperty; /* fall through */
    case kAudioOutputUnitProperty_StartTimestampsAtZero:
        bytes = sizeof(UInt32);
        break;
    case kAudioOutputUnitProperty_EnableIO:
    case kAudioOutputUnitProperty_HasIO:
        if (!hal)
            return kAudioUnitErr_InvalidProperty;
        if (scope != (element ? kAudioUnitScope_Input : kAudioUnitScope_Output))
            return kAudioUnitErr_InvalidScope;
        if (element > 1)
            return kAudioUnitErr_InvalidElement;
        bytes = sizeof(UInt32);
        write = property == kAudioOutputUnitProperty_EnableIO;
        break;
    case kAudioOutputUnitProperty_SetInputCallback:
        if (!hal)
            return kAudioUnitErr_InvalidProperty;
        bytes = sizeof(AURenderCallbackStruct);
        break;
    case kAudioOutputUnitProperty_StartTime:
        bytes = sizeof(AudioOutputUnitStartAtTimeParams);
        break;
    case kAudioOutputUnitProperty_ChannelMap:
        if (element > (hal ? 1 : 0))
            return kAudioUnitErr_InvalidElement;
        bytes = (UInt32)sizeof(SInt32) * (element ? o->client[1].mChannelsPerFrame : o->hardware[0].mChannelsPerFrame);
        break;
    default:
        return kAudioUnitErr_InvalidProperty;
    }
    if (size)
        *size = bytes;
    if (writable)
        *writable = write;
    return noErr;
}

OSStatus
_FinchOutputGetProperty(struct FinchOutput *o, AudioUnitPropertyID property, AudioUnitScope scope, AudioUnitElement element,
    void *data, UInt32 *size)
{
    UInt32 need;
    OSStatus error = _FinchOutputPropertyInfo(o, property, scope, element, &need, NULL);
    if (error)
        return error;
    if (!data || !size)
        return kAudio_ParamError;
    if (*size < need)
        return kAudioUnitErr_InvalidPropertyValue;
    *size = need;
    switch (property) {
    case kAudioUnitProperty_StreamFormat: {
        bool client = (scope == kAudioUnitScope_Input) == (element == 0);
        AudioStreamBasicDescription f = client || !o->hardware[element].mChannelsPerFrame ? o->client[element] : o->hardware[element];
        memcpy(data, &f, sizeof f);
        return noErr;
    }
    case kAudioUnitProperty_SetRenderCallback: memcpy(data, &o->render, sizeof o->render); return noErr;
    case kAudioOutputUnitProperty_SetInputCallback: memcpy(data, &o->inputCallback, sizeof o->inputCallback); return noErr;
    case kAudioUnitProperty_ElementCount: *(UInt32 *)data = o->subtype == kAudioUnitSubType_HALOutput ? 2 : 1; return noErr;
    case kAudioUnitProperty_SampleRate:
        *(Float64 *)data = o->hardware[0].mChannelsPerFrame ? o->hardware[0].mSampleRate : o->client[0].mSampleRate;
        return noErr;
    case kAudioUnitProperty_Latency: {
        UInt32 latency = 0;
        if (o->device)
            device_value(o->device, kAudioDevicePropertyLatency, kAudioObjectPropertyScopeOutput, &latency, sizeof latency);
        *(Float64 *)data = o->hardware[0].mSampleRate > 0 ? latency / o->hardware[0].mSampleRate : 0;
        return noErr;
    }
    case kAudioOutputUnitProperty_CurrentDevice: *(AudioObjectID *)data = o->device; return noErr;
    case kAudioOutputUnitProperty_IsRunning: *(UInt32 *)data = o->running; return noErr;
    case kAudioOutputUnitProperty_StartTimestampsAtZero: *(UInt32 *)data = o->atZero; return noErr;
    case kAudioOutputUnitProperty_EnableIO: *(UInt32 *)data = o->enabled[element]; return noErr;
    case kAudioOutputUnitProperty_HasIO: *(UInt32 *)data = o->hardware[element].mChannelsPerFrame > 0; return noErr;
    case kAudioOutputUnitProperty_StartTime:
        *(AudioOutputUnitStartAtTimeParams *)data = (AudioOutputUnitStartAtTimeParams){o->startTime, 0};
        return noErr;
    case kAudioOutputUnitProperty_ChannelMap:
        for (UInt32 i = 0; i < need / 4; i++)
            ((SInt32 *)data)[i] = o->mapped[element] ? (i < o->mapped[element] ? o->map[element][i] : -1) :
                i < (element ? o->hardware[1] : o->client[0]).mChannelsPerFrame ? (SInt32)i : -1;
        return noErr;
    }
    return kAudioUnitErr_InvalidProperty;
}

OSStatus
_FinchOutputSetProperty(struct FinchOutput *o, AudioUnitPropertyID property, AudioUnitScope scope, AudioUnitElement element,
    const void *data, UInt32 size)
{
    UInt32 need;
    Boolean writable;
    OSStatus error = _FinchOutputPropertyInfo(o, property, scope, element, &need, &writable);
    if (error)
        return error;
    if (!writable)
        return kAudioUnitErr_PropertyNotWritable;
    if (property == kAudioOutputUnitProperty_ChannelMap) {
        if ((size && !data) || size > sizeof o->map[0] || size % 4)
            return kAudioUnitErr_InvalidPropertyValue;
        os_unfair_lock_lock(&o->lock);
        memcpy(o->map[element], data, size);
        o->mapped[element] = size / 4;
        os_unfair_lock_unlock(&o->lock);
        o->host.notifyProperty(o->host.unit, property, scope, element);
        return noErr;
    }
    if (!data || size < need)
        return kAudioUnitErr_InvalidPropertyValue;
    if (property == FINCH_FOLLOW_DEFAULT) {
        in_order(^{
            follow(o, true);
            AudioObjectID device = default_device(o);
            if (device != o->device)
                use_device(o, device);
        });
        return noErr;
    }
    UInt32 value;
    memcpy(&value, data, sizeof value);
    switch (property) {
    case kAudioUnitProperty_StreamFormat:
        if (o->initialized)
            return kAudioUnitErr_Initialized;
        memcpy(&o->client[element], data, sizeof o->client[element]);
        o->formatSet[element] = true;
        break;
    case kAudioUnitProperty_SetRenderCallback:
    case kAudioOutputUnitProperty_SetInputCallback:
        os_unfair_lock_lock(&o->lock);
        memcpy(property == kAudioUnitProperty_SetRenderCallback ? &o->render : &o->inputCallback, data, sizeof o->render);
        os_unfair_lock_unlock(&o->lock);
        break;
    case kAudioOutputUnitProperty_CurrentDevice: {
        AudioClassID class = 0;
        if (!device_value(value, kAudioObjectPropertyClass, kAudioObjectPropertyScopeGlobal, &class, sizeof class) ||
            (class != kAudioDeviceClassID && class != kAudioAggregateDeviceClassID))
            return kAudioUnitErr_InvalidPropertyValue;
        __block OSStatus used = noErr;
        in_order(^{
            follow(o, false);
            if (value != o->device)
                used = use_device(o, value);
        });
        return used;
    }
    case kAudioOutputUnitProperty_StartTimestampsAtZero: o->atZero = value != 0; break;
    case kAudioOutputUnitProperty_EnableIO:
        if (o->initialized)
            return kAudioUnitErr_Initialized;
        o->enabled[element] = value != 0;
        break;
    case kAudioOutputUnitProperty_StartTime: {
        AudioOutputUnitStartAtTimeParams p;
        memcpy(&p, data, sizeof p);
        o->startTime = p.mTimestamp;
        break;
    }
    }
    o->host.notifyProperty(o->host.unit, property, scope, element);
    return noErr;
}
