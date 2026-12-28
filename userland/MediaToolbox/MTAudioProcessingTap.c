/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Audio processing taps: a program's callback put in the way of a track's sound (by an
 * AVAudioMix), which asks for what there is and gives back what is to be heard.
 */
#include "MTAudioProcessingTapInternal.h"
#include <dispatch/dispatch.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    CFIndex version;
    const char *className;
    void (*init)(CFTypeRef);
    CFTypeRef (*copy)(CFAllocatorRef, CFTypeRef);
    void (*finalize)(CFTypeRef);
    Boolean (*equal)(CFTypeRef, CFTypeRef);
    CFHashCode (*hash)(CFTypeRef);
    CFStringRef (*copyFormattingDesc)(CFTypeRef, CFDictionaryRef);
    CFStringRef (*copyDebugDesc)(CFTypeRef);
    void (*reclaim)(CFTypeRef);
    uint32_t (*refcount)(intptr_t, CFTypeRef);
    uintptr_t requiredAlignment;
} RuntimeClass;
extern CFTypeID _CFRuntimeRegisterClass(const RuntimeClass *cls);
extern CFTypeRef _CFRuntimeCreateInstance(CFAllocatorRef allocator, CFTypeID typeID, CFIndex extraBytes, unsigned char *category);

enum { kTapInvalidArgument = -12780, kTapNoMemory = -108 };

typedef struct {
    uintptr_t isa;
    uint64_t info;
    MTAudioProcessingTapCallbacks callbacks;
    MTAudioProcessingTapCreationFlags flags;
    void *storage;
    pthread_mutex_t lock;
    const void *owner;     /* NULL when not prepared */
    CMItemCount maxFrames;
    UInt32 channelCount;
    double rate;
    float *own;            /* where the source goes when the callback brings no memory */
    Boolean started;       /* the start of the stream was told */
    MTFinchTapSource source; /* while the callback runs */
} Tap;

/* (with the lock held, or none left to hold it) */
static void
unprepare(Tap *tap)
{
    if (!tap->owner)
        return;
    if (tap->callbacks.unprepare)
        tap->callbacks.unprepare((MTAudioProcessingTapRef)tap);
    tap->owner = NULL;
    free(tap->own);
    tap->own = NULL;
}

static void
finalize_tap(CFTypeRef cf)
{
    Tap *tap = (Tap *)cf;
    unprepare(tap);
    pthread_mutex_destroy(&tap->lock);
    if (tap->callbacks.finalize)
        tap->callbacks.finalize((MTAudioProcessingTapRef)tap);
}

static const RuntimeClass tapClass = {0, "MTAudioProcessingTap", NULL, NULL, finalize_tap, NULL, NULL, NULL, NULL, NULL, NULL, 0};

CFTypeID
MTAudioProcessingTapGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ type = _CFRuntimeRegisterClass(&tapClass); });
    return type;
}

OSStatus
MTAudioProcessingTapCreate(CFAllocatorRef allocator, const MTAudioProcessingTapCallbacks *callbacks, MTAudioProcessingTapCreationFlags flags,
                           MTAudioProcessingTapRef *tapOut)
{
    if (!callbacks || !tapOut || callbacks->version != kMTAudioProcessingTapCallbacksVersion_0 || !callbacks->process ||
        (flags != kMTAudioProcessingTapCreationFlag_PreEffects && flags != kMTAudioProcessingTapCreationFlag_PostEffects))
        return kTapInvalidArgument;
    size_t header = offsetof(Tap, callbacks);
    Tap *tap = (Tap *)_CFRuntimeCreateInstance(allocator, MTAudioProcessingTapGetTypeID(), sizeof(Tap) - header, NULL);
    if (!tap)
        return kTapNoMemory;
    memset((char *)tap + header, 0, sizeof(Tap) - header);
    memcpy(&tap->callbacks, callbacks, sizeof *callbacks);
    tap->flags = flags;
    pthread_mutex_init(&tap->lock, NULL);
    if (tap->callbacks.init)
        tap->callbacks.init((MTAudioProcessingTapRef)tap, tap->callbacks.clientInfo, &tap->storage);
    *tapOut = (MTAudioProcessingTapRef)tap;
    return noErr;
}

void *
MTAudioProcessingTapGetStorage(MTAudioProcessingTapRef tap)
{
    return ((Tap *)tap)->storage;
}

OSStatus
MTAudioProcessingTapGetSourceAudio(MTAudioProcessingTapRef ref, CMItemCount frames, AudioBufferList *list, MTAudioProcessingTapFlags *flagsOut,
                                   CMTimeRange *rangeOut, CMItemCount *framesOut)
{
    Tap *tap = (Tap *)ref;
    if (!tap || !tap->source || !list || list->mNumberBuffers != tap->channelCount || frames < 0 || frames > tap->maxFrames)
        return kTapInvalidArgument;
    float *channels[tap->channelCount];
    for (UInt32 c = 0; c < tap->channelCount; c++) {
        AudioBuffer *b = &list->mBuffers[c];
        if (!b->mData)
            b->mData = tap->own + (size_t)c * (size_t)tap->maxFrames;
        else if (b->mDataByteSize < (size_t)frames * sizeof(float))
            return kTapInvalidArgument;
        b->mDataByteSize = (UInt32)((size_t)frames * sizeof(float));
        channels[c] = b->mData;
    }
    CMTime start = kCMTimeInvalid;
    CMItemCount got = tap->source(frames, channels, &start);
    for (UInt32 c = 0; c < tap->channelCount; c++)
        memset(channels[c] + got, 0, (size_t)(frames - got) * sizeof(float));
    if (flagsOut)
        *flagsOut = (tap->started ? 0 : kMTAudioProcessingTapFlag_StartOfStream) | (got ? 0 : kMTAudioProcessingTapFlag_EndOfStream);
    tap->started = true;
    if (rangeOut)
        *rangeOut = CMTimeRangeMake(start, CMTimeMake(got, (int32_t)tap->rate));
    if (framesOut)
        *framesOut = got;
    return noErr;
}

/* --- for AVFoundation --- */

OSStatus
_MTFinchTapPrepare(MTAudioProcessingTapRef ref, const void *owner, CMItemCount maxFrames, double rate, UInt32 channels)
{
    Tap *tap = (Tap *)ref;
    float *own = maxFrames > 0 && channels ? calloc((size_t)maxFrames * channels, sizeof(float)) : NULL;
    if (!own)
        return kTapNoMemory;
    pthread_mutex_lock(&tap->lock);
    unprepare(tap);
    tap->owner = owner;
    tap->own = own;
    tap->maxFrames = maxFrames;
    tap->channelCount = channels;
    tap->rate = rate;
    tap->started = false;
    AudioStreamBasicDescription format = {rate, kAudioFormatLinearPCM, kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved,
        sizeof(float), 1, sizeof(float), channels, 32, 0};
    if (tap->callbacks.prepare)
        tap->callbacks.prepare(ref, maxFrames, &format);
    pthread_mutex_unlock(&tap->lock);
    return noErr;
}

void
_MTFinchTapUnprepare(MTAudioProcessingTapRef ref, const void *owner)
{
    Tap *tap = (Tap *)ref;
    pthread_mutex_lock(&tap->lock);
    if (tap->owner == owner)
        unprepare(tap);
    pthread_mutex_unlock(&tap->lock);
}

static CMItemCount
process(Tap *tap, CMItemCount frames, float *const *channels, MTFinchTapSource source)
{
    if (frames > tap->maxFrames)
        frames = tap->maxFrames;
    if (frames <= 0)
        return 0;
    size_t bytes = (size_t)frames * sizeof(float);
    AudioBufferList *list = calloc(1, offsetof(AudioBufferList, mBuffers) + tap->channelCount * sizeof(AudioBuffer));
    if (!list)
        return 0;
    list->mNumberBuffers = tap->channelCount;
    for (UInt32 c = 0; c < tap->channelCount; c++)
        list->mBuffers[c] = (AudioBuffer){1, (UInt32)bytes, NULL};
    CMItemCount made = 0;
    MTAudioProcessingTapFlags flagsOut = 0;
    tap->source = source;
    tap->callbacks.process((MTAudioProcessingTapRef)tap, frames, tap->flags, list, &made, &flagsOut);
    tap->source = NULL;
    if (made < 0 || made > frames)
        made = made < 0 ? 0 : frames;
    for (UInt32 c = 0; c < tap->channelCount; c++) {
        const AudioBuffer *b = &list->mBuffers[c];
        size_t have = c < list->mNumberBuffers && b->mData ? (b->mDataByteSize < bytes ? b->mDataByteSize : bytes) : 0;
        if (have > (size_t)made * sizeof(float))
            have = (size_t)made * sizeof(float);
        if (have)
            memcpy(channels[c], b->mData, have);
        memset((char *)channels[c] + have, 0, bytes - have);
    }
    free(list);
    return made;
}

CMItemCount
_MTFinchTapProcess(MTAudioProcessingTapRef ref, const void *owner, CMItemCount frames, float *const *channels, MTFinchTapSource source)
{
    Tap *tap = (Tap *)ref;
    pthread_mutex_lock(&tap->lock);
    CMItemCount made = tap->owner == owner ? process(tap, frames, channels, source) : 0;
    pthread_mutex_unlock(&tap->lock);
    return made;
}
