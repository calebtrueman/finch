/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Audio queues. An output queue decodes its buffers a little ahead, on a dispatch queue of its
 * own, into a ring its output unit plays from; an input queue's unit fills the ring and its
 * buffers are filled from there. Buffer callbacks run on the program's run loop or dispatch
 * queue if it gave one, else on the queue's own, and never with the queue locked. The device's
 * thread takes no locks: it has the ring's positions and the atomics below.
 */
#include <AudioToolbox/AudioToolbox.h>
#include <Block.h>
#include <CoreAudio/AudioHardware.h>
#include <CoreAudio/HostTime.h>
#include <dispatch/dispatch.h>
#include <math.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define FINCH_QUEUE_COUNT 256
#define FINCH_QUEUE_BUFFER_COUNT 512
#define FINCH_QUEUE_BUFFER_BYTES (64U * 1024U * 1024U)
#define FINCH_QUEUE_TOTAL_BYTES (512U * 1024U * 1024U)
#define FINCH_QUEUE_MAX_FRAMES 65536U
#define FINCH_QUEUE_SIGNATURE UINT32_C(0x46415131)
#define FINCH_PARAM_ERROR (-50)
#define FINCH_MEMORY_ERROR (-108)
#define NO_DATA_NOW 'nodt' /* a converter's input has none yet, which isn't its end */
#define MAX_CHANNELS 32
#define CHUNK 1024U /* frames decoded at a time */
#define RING 32768U /* frames */
#define MAX_EVENTS 64
#define MAX_TAPS 8

typedef struct {
    AudioBufferList list;
    AudioBuffer more[MAX_CHANNELS - 1];
} BufferList;

struct BufferRecord {
    AudioQueueBufferRef buffer;
    struct BufferRecord *allNext;
    struct BufferRecord *queueNext;
    UInt32 packets, offsetPackets; /* in it, and already taken */
    AudioStreamPacketDescription *descriptions; /* when packets differ in size */
    UInt32 trimStart, trimEnd;
    bool startSet;
    Float64 startSample;
    AudioQueueParameterEvent *events;
    UInt32 eventCount;
    AudioTimeStamp inputTime;
    UInt32 inputPackets;
    Boolean queued;
    Boolean callbackPending;
};

struct ListenerRecord {
    AudioQueuePropertyID property;
    AudioQueuePropertyListenerProc callback;
    void *userData;
    struct ListenerRecord *next;
};

struct OpaqueAudioQueueTimeline {
    AudioQueueRef owner;
    UInt64 discontinuityGeneration;
    struct OpaqueAudioQueueTimeline *next;
};

struct OpaqueAudioQueueProcessingTap {
    AudioQueueRef owner;
    AudioQueueProcessingTapCallback callback;
    void *clientData;
    UInt32 flags;
    bool active, started;
    Float64 sampleTime;
    UInt32 stage;
    BufferList memory;
};

/* A parameter's value from a frame of the ring on, for the device's thread. */
struct Event {
    UInt64 frame;
    AudioQueueParameterID parameter;
    Float32 value;
};

struct OpaqueAudioQueue {
    UInt32 signature;
    _Atomic int references;
    pthread_mutex_t lock;
    Boolean isInput;
    Boolean started; /* playing or paused */
    Boolean paused;
    Boolean resetting;
    Boolean offlineActive;
    Boolean notifying;
    Boolean disposing;
    Boolean draining; /* (everything is in the ring) */
    Boolean flush;
    AudioQueueOutputCallback outputCallback;
    AudioQueueInputCallback inputCallback;
    AudioQueueOutputCallbackBlock outputBlock;
    AudioQueueInputCallbackBlock inputBlock;
    void *userData;
    CFRunLoopRef runLoop;
    CFStringRef runLoopMode;
    dispatch_queue_t callbackQueue;
    AudioStreamBasicDescription format;
    AudioStreamBasicDescription offlineFormat;
    AudioConverterRef converter; /* offline's */
    Boolean offlineConfigured;
    UInt32 decodeBufferFrames;
    UInt32 converterError;
    UInt32 bufferCount;
    UInt32 queuedCount;
    UInt64 allocatedBytes;
    struct BufferRecord *buffers;
    struct BufferRecord *queueHead;
    struct BufferRecord *queueTail;
    struct ListenerRecord *listeners;
    struct OpaqueAudioQueueTimeline *timelines;
    Float64 sampleTime;
    Boolean sampleTimeValid;
    Boolean rendered;
    /* playing */
    AudioUnit unit;
    CFStringRef deviceUID;
    dispatch_queue_t work;
    dispatch_source_t wake;
    AudioConverterRef decoder; /* to and from the ring's format */
    void *cookie;
    UInt32 cookieSize;
    AudioChannelLayout *layout;
    UInt32 layoutSize;
    UInt32 channels;
    float *scratch, *staging;
    UInt64 decodedFrames, providedFrames; /* what has left the decoder, and gone in */
    struct { UInt64 start, end; } trims[MAX_EVENTS];
    UInt32 trimCount;
    AudioStreamPacketDescription *packetScratch;
    UInt32 packetScratchCount;
    AudioUnit timePitch;
    UInt32 timePitchEnabled, timePitchBypassed, timePitchAlgorithm;
    Float64 timePitchTime;
    bool timePitchHeard;
    UInt32 timePitchTail;
    struct OpaqueAudioQueueProcessingTap *taps[MAX_TAPS];
    UInt32 tapCount;
    Float32 rate, pitch;
    Float64 inputSampleTime;
    /* shared with the device's thread */
    float *ring; /* a channel after another */
    _Atomic UInt64 written, read, discardTo;
    _Atomic UInt64 discontinuities;
    _Atomic Float32 volume, pan, rampTime;
    _Atomic bool ending, metering;
    struct Event events[MAX_EVENTS];
    _Atomic UInt32 eventsWritten, eventsRead;
    _Atomic Float32 average[MAX_CHANNELS], peak[MAX_CHANNELS];
    _Atomic UInt32 timeSequence;
    Float64 played; /* the queue's time, in frames, at... */
    UInt64 playedHost;
    Float64 playedScalar;
    Float64 soundEnd; /* when the last there was in the ring has played */
    /* the device's thread's */
    Float32 gain, gainTarget, gainStep;
    bool heard;
};

static _Atomic(AudioQueueRef) queues[FINCH_QUEUE_COUNT];
static pthread_mutex_t registryLock = PTHREAD_MUTEX_INITIALIZER;

static Boolean
valid_pcm_format(const AudioStreamBasicDescription *format)
{
    if (!format || format->mFormatID != kAudioFormatLinearPCM ||
        !isfinite(format->mSampleRate) || format->mSampleRate <= 0.0 ||
        !format->mChannelsPerFrame || format->mChannelsPerFrame > 32 ||
        (format->mFormatFlags & kAudioFormatFlagIsNonInterleaved) ||
        format->mFramesPerPacket != 1 || !format->mBytesPerFrame ||
        format->mBytesPerPacket != format->mBytesPerFrame)
        return false;

    Boolean floating = (format->mFormatFlags & kAudioFormatFlagIsFloat) != 0;
    UInt32 bits = format->mBitsPerChannel;
    if (floating ? (bits != 32 && bits != 64) :
        (bits != 8 && bits != 16 && bits != 20 && bits != 24 && bits != 32))
        return false;
    UInt32 bytes = (bits + 7) / 8;
    if (!(format->mFormatFlags & kAudioFormatFlagIsPacked) && bits < 32)
        bytes = 4;
    if (format->mBytesPerFrame != bytes * format->mChannelsPerFrame)
        return false;
    if ((format->mFormatFlags & kAudioFormatFlagIsPacked) && bits % 8)
        return false;
    return true;
}

static bool
is_pcm(const AudioQueueRef queue)
{
    return queue->format.mFormatID == kAudioFormatLinearPCM;
}

static bool
has_descriptions(const AudioQueueRef queue)
{
    return !queue->format.mBytesPerPacket || !queue->format.mFramesPerPacket;
}

/* Locking the registry while taking the queue lock keeps dispose from racing a call. */
static AudioQueueRef
lock_queue(AudioQueueRef handle)
{
    if (!handle)
        return NULL;
    pthread_mutex_lock(&registryLock);
    AudioQueueRef found = NULL;
    for (UInt32 i = 0; i < FINCH_QUEUE_COUNT; i++) {
        AudioQueueRef candidate = atomic_load_explicit(&queues[i], memory_order_acquire);
        if (candidate == handle) {
            found = candidate;
            pthread_mutex_lock(&found->lock);
            break;
        }
    }
    pthread_mutex_unlock(&registryLock);
    if (found && found->signature != FINCH_QUEUE_SIGNATURE) {
        pthread_mutex_unlock(&found->lock);
        return NULL;
    }
    return found;
}

static void
unlock_queue(AudioQueueRef queue)
{
    pthread_mutex_unlock(&queue->lock);
}

static void
free_record(struct BufferRecord *record)
{
    free(record->buffer->mPacketDescriptions);
    free(record->buffer->mAudioData);
    free(record->buffer);
    free(record->descriptions);
    free(record->events);
    free(record);
}

static AudioQueueRef
retain_queue(AudioQueueRef queue)
{
    atomic_fetch_add(&queue->references, 1);
    return queue;
}

static void
release_queue(AudioQueueRef queue)
{
    if (atomic_fetch_sub(&queue->references, 1) != 1)
        return;
    for (struct BufferRecord *record = queue->buffers, *next; record; record = next) {
        next = record->allNext;
        free_record(record);
    }
    for (struct ListenerRecord *listener = queue->listeners, *next; listener; listener = next) {
        next = listener->next;
        free(listener);
    }
    for (struct OpaqueAudioQueueTimeline *timeline = queue->timelines, *next; timeline; timeline = next) {
        next = timeline->next;
        free(timeline);
    }
    for (UInt32 i = 0; i < queue->tapCount; i++) {
        free(queue->taps[i]->memory.list.mBuffers[0].mData);
        free(queue->taps[i]);
    }
    if (queue->converter)
        AudioConverterDispose(queue->converter);
    if (queue->decoder)
        AudioConverterDispose(queue->decoder);
    if (queue->timePitch)
        AudioComponentInstanceDispose(queue->timePitch);
    if (queue->runLoop)
        CFRelease(queue->runLoop);
    if (queue->runLoopMode)
        CFRelease(queue->runLoopMode);
    if (queue->deviceUID)
        CFRelease(queue->deviceUID);
    if (queue->callbackQueue)
        dispatch_release(queue->callbackQueue);
    if (queue->outputBlock)
        Block_release(queue->outputBlock);
    if (queue->inputBlock)
        Block_release(queue->inputBlock);
    if (queue->work)
        dispatch_release(queue->work);
    free(queue->cookie);
    free(queue->layout);
    free(queue->scratch);
    free(queue->staging);
    free(queue->packetScratch);
    free(queue->ring);
    pthread_mutex_destroy(&queue->lock);
    free(queue);
}

static OSStatus
create_queue(const AudioStreamBasicDescription *format, Boolean isInput, void *userData, CFRunLoopRef runLoop,
    CFStringRef runLoopMode, UInt32 flags, AudioQueueRef *outQueue)
{
    if (outQueue)
        *outQueue = NULL;
    if (!outQueue || flags || !format)
        return kAudioQueueErr_InvalidPropertyValue;
    if (format->mFormatID == kAudioFormatLinearPCM ? !valid_pcm_format(format) :
        !isfinite(format->mSampleRate) || format->mSampleRate <= 0 || !format->mChannelsPerFrame ||
        format->mChannelsPerFrame > MAX_CHANNELS)
        return kAudioQueueErr_InvalidPropertyValue;
    AudioStreamBasicDescription samples = {format->mSampleRate, kAudioFormatLinearPCM,
        kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved, 4, 1, 4, format->mChannelsPerFrame, 32, 0};
    AudioConverterRef decoder = NULL;
    if (!isInput && AudioConverterNew(format, &samples, &decoder))
        return kAudioFormatUnsupportedDataFormatError;
    AudioQueueRef queue = calloc(1, sizeof(*queue));
    if (!queue) {
        if (decoder)
            AudioConverterDispose(decoder);
        return FINCH_MEMORY_ERROR;
    }
    queue->signature = FINCH_QUEUE_SIGNATURE;
    atomic_init(&queue->references, 1);
    queue->isInput = isInput;
    queue->userData = userData;
    queue->format = *format;
    queue->channels = format->mChannelsPerFrame;
    queue->decodeBufferFrames = 4096;
    queue->decoder = decoder;
    queue->timePitchAlgorithm = kAudioQueueTimePitchAlgorithm_Spectral;
    queue->rate = 1;
    atomic_init(&queue->volume, 1);
    if (runLoop) {
        queue->runLoop = (CFRunLoopRef)CFRetain(runLoop);
        queue->runLoopMode = CFStringCreateCopy(NULL, runLoopMode ? runLoopMode : kCFRunLoopCommonModes);
    }
    pthread_mutex_init(&queue->lock, NULL);

    pthread_mutex_lock(&registryLock);
    UInt32 slot;
    for (slot = 0; slot < FINCH_QUEUE_COUNT; slot++)
        if (!atomic_load_explicit(&queues[slot], memory_order_relaxed))
            break;
    if (slot < FINCH_QUEUE_COUNT)
        atomic_store_explicit(&queues[slot], queue, memory_order_release);
    pthread_mutex_unlock(&registryLock);
    if (slot == FINCH_QUEUE_COUNT) {
        release_queue(queue);
        return kAudioQueueErr_CannotStart;
    }
    *outQueue = queue;
    return noErr;
}

OSStatus
AudioQueueNewOutput(const AudioStreamBasicDescription *format, AudioQueueOutputCallback callback,
    void *userData, CFRunLoopRef runLoop, CFStringRef runLoopMode, UInt32 flags,
    AudioQueueRef *outQueue)
{
    OSStatus status = create_queue(format, false, userData, runLoop, runLoopMode, flags, outQueue);
    if (!status)
        (*outQueue)->outputCallback = callback;
    return status;
}

OSStatus
AudioQueueNewInput(const AudioStreamBasicDescription *format, AudioQueueInputCallback callback,
    void *userData, CFRunLoopRef runLoop, CFStringRef runLoopMode, UInt32 flags,
    AudioQueueRef *outQueue)
{
    OSStatus status = create_queue(format, true, userData, runLoop, runLoopMode, flags, outQueue);
    if (!status)
        (*outQueue)->inputCallback = callback;
    return status;
}

OSStatus
AudioQueueNewOutputWithDispatchQueue(AudioQueueRef *outQueue, const AudioStreamBasicDescription *format,
    UInt32 flags, dispatch_queue_t dispatchQueue, AudioQueueOutputCallbackBlock callback)
{
    if (!dispatchQueue || !callback)
        return FINCH_PARAM_ERROR;
    OSStatus status = create_queue(format, false, NULL, NULL, NULL, flags, outQueue);
    if (!status) {
        dispatch_retain(dispatchQueue);
        (*outQueue)->callbackQueue = dispatchQueue;
        (*outQueue)->outputBlock = Block_copy(callback);
    }
    return status;
}

OSStatus
AudioQueueNewInputWithDispatchQueue(AudioQueueRef *outQueue, const AudioStreamBasicDescription *format,
    UInt32 flags, dispatch_queue_t dispatchQueue, AudioQueueInputCallbackBlock callback)
{
    if (!dispatchQueue || !callback)
        return FINCH_PARAM_ERROR;
    OSStatus status = create_queue(format, true, NULL, NULL, NULL, flags, outQueue);
    if (!status) {
        dispatch_retain(dispatchQueue);
        (*outQueue)->callbackQueue = dispatchQueue;
        (*outQueue)->inputBlock = Block_copy(callback);
    }
    return status;
}

/* --- buffers --- */

static struct BufferRecord *
find_buffer(AudioQueueRef queue, AudioQueueBufferRef buffer)
{
    for (struct BufferRecord *record = queue->buffers; record; record = record->allNext)
        if (record->buffer == buffer)
            return record;
    return NULL;
}

OSStatus
AudioQueueAllocateBufferWithPacketDescriptions(AudioQueueRef handle, UInt32 capacity,
    UInt32 descriptions, AudioQueueBufferRef *outBuffer)
{
    if (outBuffer)
        *outBuffer = NULL;
    if (!outBuffer || !capacity)
        return kAudioQueueErr_InvalidPropertyValue;
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    if (queue->resetting || queue->offlineActive) {
        unlock_queue(queue);
        return kAudioQueueErr_InvalidRunState;
    }
    if (queue->bufferCount >= FINCH_QUEUE_BUFFER_COUNT || capacity > FINCH_QUEUE_BUFFER_BYTES ||
        capacity > FINCH_QUEUE_TOTAL_BYTES - queue->allocatedBytes) {
        unlock_queue(queue);
        return kAudioQueueErr_CannotStart;
    }
    void *data = calloc(1, capacity);
    AudioQueueBufferRef buffer = malloc(sizeof(*buffer));
    struct BufferRecord *record = calloc(1, sizeof(*record));
    AudioStreamPacketDescription *packets = descriptions ? calloc(descriptions, sizeof *packets) : NULL;
    if (!data || !buffer || !record || (descriptions && !packets)) {
        free(data); free(buffer); free(record); free(packets);
        unlock_queue(queue);
        return FINCH_MEMORY_ERROR;
    }
    AudioQueueBuffer initial = {capacity, data, 0, NULL, descriptions, packets, 0};
    memcpy(buffer, &initial, sizeof(initial));
    record->buffer = buffer;
    record->allNext = queue->buffers;
    queue->buffers = record;
    queue->bufferCount++;
    queue->allocatedBytes += capacity;
    *outBuffer = buffer;
    unlock_queue(queue);
    return noErr;
}

OSStatus
AudioQueueAllocateBuffer(AudioQueueRef queue, UInt32 capacity, AudioQueueBufferRef *outBuffer)
{
    return AudioQueueAllocateBufferWithPacketDescriptions(queue, capacity, 0, outBuffer);
}

OSStatus
AudioQueueFreeBuffer(AudioQueueRef handle, AudioQueueBufferRef buffer)
{
    if (!buffer)
        return kAudioQueueErr_InvalidBuffer;
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    struct BufferRecord **link = &queue->buffers;
    while (*link && (*link)->buffer != buffer)
        link = &(*link)->allNext;
    struct BufferRecord *record = *link;
    if (!record) {
        unlock_queue(queue);
        return kAudioQueueErr_InvalidBuffer;
    }
    if (record->queued || record->callbackPending) {
        unlock_queue(queue);
        return kAudioQueueErr_BufferInQueue;
    }
    *link = record->allNext;
    queue->bufferCount--;
    queue->allocatedBytes -= buffer->mAudioDataBytesCapacity;
    free_record(record);
    unlock_queue(queue);
    return noErr;
}

/* The queue's time that a frame of the ring will play at. */
static Float64 time_of_frame(AudioQueueRef queue, UInt64 frame);
static void wake(AudioQueueRef queue);

OSStatus
AudioQueueEnqueueBufferWithParameters(AudioQueueRef handle, AudioQueueBufferRef buffer, UInt32 count,
    const AudioStreamPacketDescription *descriptions, UInt32 trimStart, UInt32 trimEnd,
    UInt32 eventCount, const AudioQueueParameterEvent *events, const AudioTimeStamp *startTime,
    AudioTimeStamp *actualStartTime)
{
    if (eventCount && !events)
        return FINCH_PARAM_ERROR;
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    OSStatus status = noErr;
    struct BufferRecord *record = find_buffer(queue, buffer);
    UInt32 packets = 0;
    if (queue->resetting)
        status = kAudioQueueErr_EnqueueDuringReset;
    else if (!record)
        status = kAudioQueueErr_InvalidBuffer;
    else if (record->queued)
        status = queue->isInput ? kAudioQueueErr_BufferEnqueuedTwice : kAudioQueueErr_BufferInQueue;
    else if (queue->isInput)
        buffer->mAudioDataByteSize = buffer->mPacketDescriptionCount = 0;
    else if (!buffer->mAudioDataByteSize)
        status = kAudioQueueErr_BufferEmpty;
    else if (buffer->mAudioDataByteSize > buffer->mAudioDataBytesCapacity)
        status = kAudioQueueErr_InvalidPropertyValue;
    else if (!has_descriptions(queue)) {
        packets = buffer->mAudioDataByteSize / queue->format.mBytesPerPacket;
        if (!packets || (is_pcm(queue) && buffer->mAudioDataByteSize % queue->format.mBytesPerPacket))
            status = kAudioQueueErr_InvalidPropertyValue;
    } else {
        if (!descriptions && buffer->mPacketDescriptionCapacity)
            descriptions = buffer->mPacketDescriptions, count = buffer->mPacketDescriptionCount;
        packets = count;
        if (!count || !descriptions)
            status = kAudioQueueErr_InvalidPropertyValue;
        for (UInt32 i = 0; !status && i < count; i++)
            if (descriptions[i].mStartOffset < 0 || descriptions[i].mStartOffset + descriptions[i].mDataByteSize >
                buffer->mAudioDataByteSize || (i && descriptions[i].mStartOffset < descriptions[i - 1].mStartOffset))
                status = kAudioQueueErr_InvalidPropertyValue;
    }
    if (status) {
        unlock_queue(queue);
        return status;
    }
    free(record->descriptions);
    free(record->events);
    record->descriptions = NULL;
    record->events = NULL;
    if (packets && has_descriptions(queue) && (record->descriptions = malloc(packets * sizeof *descriptions)))
        memcpy(record->descriptions, descriptions, packets * sizeof *descriptions);
    if (eventCount && (record->events = malloc(eventCount * sizeof *events)))
        memcpy(record->events, events, eventCount * sizeof *events);
    record->eventCount = record->events ? eventCount : 0;
    record->trimStart = trimStart;
    record->trimEnd = trimEnd;
    record->startSet = startTime && startTime->mFlags & kAudioTimeStampSampleTimeValid;
    record->startSample = record->startSet ? startTime->mSampleTime : 0;
    record->packets = packets;
    record->offsetPackets = 0;
    if (actualStartTime) {
        UInt64 ahead = 0;
        for (struct BufferRecord *r = queue->queueHead; r; r = r->queueNext) {
            UInt64 frames = (UInt64)(r->packets - r->offsetPackets) * queue->format.mFramesPerPacket;
            UInt64 trims = (UInt64)(r->offsetPackets ? 0 : r->trimStart) + r->trimEnd;
            ahead += frames > trims ? frames - trims : 0;
        }
        Float64 at = time_of_frame(queue, atomic_load(&queue->written) + ahead);
        *actualStartTime = (AudioTimeStamp){.mSampleTime = record->startSet && record->startSample > at ? record->startSample : at,
            .mFlags = kAudioTimeStampSampleTimeValid};
    }
    record->queued = true;
    record->queueNext = NULL;
    if (queue->queueTail)
        queue->queueTail->queueNext = record;
    else
        queue->queueHead = record;
    queue->queueTail = record;
    queue->queuedCount++;
    if (queue->started)
        wake(queue);
    unlock_queue(queue);
    return noErr;
}

OSStatus
AudioQueueEnqueueBuffer(AudioQueueRef queue, AudioQueueBufferRef buffer, UInt32 packetCount,
    const AudioStreamPacketDescription *packetDescriptions)
{
    return AudioQueueEnqueueBufferWithParameters(queue, buffer, packetCount, packetDescriptions, 0, 0, 0, NULL, NULL, NULL);
}

/* --- callbacks --- */

/* Runs a callback for a queue that may be gone by then. */
static void
call_back(AudioQueueRef queue, struct BufferRecord *record)
{
    pthread_mutex_lock(&queue->lock);
    if (queue->signature != FINCH_QUEUE_SIGNATURE) {
        pthread_mutex_unlock(&queue->lock);
        return;
    }
    record->callbackPending = false;
    AudioQueueBufferRef buffer = record->buffer;
    AudioTimeStamp time = record->inputTime;
    UInt32 packets = record->inputPackets;
    pthread_mutex_unlock(&queue->lock);
    const AudioStreamPacketDescription *descriptions = packets && has_descriptions(queue) ? record->descriptions : NULL;
    if (queue->inputBlock)
        queue->inputBlock(queue, buffer, &time, packets, descriptions);
    else if (queue->inputCallback)
        queue->inputCallback(queue->userData, queue, buffer, &time, packets, descriptions);
    else if (queue->outputBlock)
        queue->outputBlock(queue, buffer);
    else if (queue->outputCallback)
        queue->outputCallback(queue->userData, queue, buffer);
}

/* On the program's run loop or queue, or (from the queue's own, or a reset) right here. */
static void
give_back(AudioQueueRef queue, struct BufferRecord *record, bool now)
{
    if (queue->callbackQueue || (queue->runLoop && !now)) {
        void (^call)(void) = ^{
            call_back(queue, record);
            release_queue(queue);
        };
        retain_queue(queue);
        if (queue->callbackQueue) {
            dispatch_async(queue->callbackQueue, call);
        } else {
            CFRunLoopPerformBlock(queue->runLoop, queue->runLoopMode, call);
            CFRunLoopWakeUp(queue->runLoop);
        }
    } else {
        call_back(queue, record);
    }
}

struct ListenerCall { AudioQueuePropertyListenerProc callback; void *userData; };

/* Called with the queue lock held; listeners always run with it released. */
static void
notify_property_locked(AudioQueueRef queue, AudioQueuePropertyID property)
{
    struct ListenerCall calls[FINCH_QUEUE_BUFFER_COUNT];
    UInt32 count = 0;
    if (queue->notifying) {
        return;
    }
    queue->notifying = true;
    for (struct ListenerRecord *item = queue->listeners; item && count < FINCH_QUEUE_BUFFER_COUNT; item = item->next)
        if (item->property == property)
            calls[count++] = (struct ListenerCall){item->callback, item->userData};
    pthread_mutex_unlock(&queue->lock);
    for (UInt32 i = 0; i < count; i++)
        calls[i].callback(calls[i].userData, queue, property);
    pthread_mutex_lock(&queue->lock);
    queue->notifying = false;
}

/* Tells of the queue starting or stopping. (With the lock held.) */
static void
tell_running(AudioQueueRef queue)
{
    bool listened = false;
    for (struct ListenerRecord *item = queue->listeners; item; item = item->next)
        listened |= item->property == kAudioQueueProperty_IsRunning;
    if (!listened || queue->disposing)
        return;
    void (^tell)(void) = ^{
        struct ListenerCall calls[32];
        UInt32 count = 0;
        pthread_mutex_lock(&queue->lock);
        for (struct ListenerRecord *item = queue->signature ? queue->listeners : NULL; item && count < 32; item = item->next)
            if (item->property == kAudioQueueProperty_IsRunning)
                calls[count++] = (struct ListenerCall){item->callback, item->userData};
        pthread_mutex_unlock(&queue->lock);
        for (UInt32 i = 0; i < count; i++)
            calls[i].callback(calls[i].userData, queue, kAudioQueueProperty_IsRunning);
        release_queue(queue);
    };
    retain_queue(queue);
    if (queue->callbackQueue) {
        dispatch_async(queue->callbackQueue, tell);
    } else if (queue->runLoop) {
        CFRunLoopPerformBlock(queue->runLoop, queue->runLoopMode, tell);
        CFRunLoopWakeUp(queue->runLoop);
    } else {
        dispatch_async(queue->work, tell);
    }
}

/* --- decoding --- */

struct Feed {
    AudioQueueRef queue;
    UInt32 eligible; /* buffers it may take */
    bool ends; /* running out is the end */
    struct BufferRecord *completed[FINCH_QUEUE_BUFFER_COUNT];
    UInt32 completedCount;
};

static void
take_head(AudioQueueRef queue)
{
    struct BufferRecord *record = queue->queueHead;
    queue->queueHead = record->queueNext;
    if (!queue->queueHead)
        queue->queueTail = NULL;
    record->queueNext = NULL;
    record->queued = false;
    record->callbackPending = true;
    queue->queuedCount--;
}

static void
add_event(AudioQueueRef queue, AudioQueueParameterID parameter, Float32 value)
{
    UInt32 w = atomic_load(&queue->eventsWritten);
    if (w - atomic_load(&queue->eventsRead) >= MAX_EVENTS)
        return;
    queue->events[w % MAX_EVENTS] = (struct Event){atomic_load(&queue->written), parameter, value};
    atomic_store_explicit(&queue->eventsWritten, w + 1, memory_order_release);
}

static void set_time_pitch(AudioQueueRef queue);

/* Hands a converter the queued buffers' packets. */
static OSStatus
provide_packets(AudioConverterRef converter, UInt32 *packetCount, AudioBufferList *data,
    AudioStreamPacketDescription **outDescriptions, void *userData)
{
    struct Feed *feed = userData;
    AudioQueueRef queue = feed->queue;
    const AudioStreamBasicDescription *f = &queue->format;
    UInt32 requested = *packetCount;
    *packetCount = 0;
    if (outDescriptions)
        *outDescriptions = NULL;
    struct BufferRecord *record = queue->queueHead;
    if (!requested)
        return noErr;
    if (!feed->eligible || !record)
        return feed->ends ? noErr : NO_DATA_NOW;
    if (!record->offsetPackets && !queue->offlineActive) {
        /* (one that is to start later lets what is before it out first) */
        if (record->startSet && queue->decodedFrames < queue->providedFrames)
            return NO_DATA_NOW;
        for (UInt32 i = 0; i < record->eventCount; i++) {
            AudioQueueParameterEvent e = record->events[i];
            if (e.mID == kAudioQueueParam_PlayRate)
                queue->rate = e.mValue, set_time_pitch(queue);
            else if (e.mID == kAudioQueueParam_Pitch)
                queue->pitch = e.mValue, set_time_pitch(queue);
            else
                add_event(queue, e.mID, e.mValue);
        }
        UInt64 frames = (UInt64)record->packets * f->mFramesPerPacket;
        UInt64 at = queue->providedFrames;
        for (int end = 0; end < 2; end++) {
            UInt64 trim = end ? record->trimEnd : record->trimStart;
            if (trim && queue->trimCount < MAX_EVENTS) {
                trim = trim < frames ? trim : frames;
                queue->trims[queue->trimCount].start = end ? at + frames - trim : at;
                queue->trims[queue->trimCount++].end = end ? at + frames : at + trim;
            }
        }
    }
    UInt32 available = record->packets - record->offsetPackets;
    UInt32 packets = requested < available ? requested : available, first = record->offsetPackets;
    data->mNumberBuffers = 1;
    data->mBuffers[0].mNumberChannels = f->mChannelsPerFrame;
    if (record->descriptions) {
        if (queue->packetScratchCount < packets) {
            free(queue->packetScratch);
            queue->packetScratch = malloc(packets * sizeof *queue->packetScratch);
            queue->packetScratchCount = queue->packetScratch ? packets : 0;
            if (!queue->packetScratch)
                return FINCH_MEMORY_ERROR;
        }
        SInt64 base = record->descriptions[first].mStartOffset;
        for (UInt32 i = 0; i < packets; i++) {
            queue->packetScratch[i] = record->descriptions[first + i];
            queue->packetScratch[i].mStartOffset -= base;
        }
        const AudioStreamPacketDescription *last = &queue->packetScratch[packets - 1];
        data->mBuffers[0].mData = (UInt8 *)record->buffer->mAudioData + base;
        data->mBuffers[0].mDataByteSize = (UInt32)last->mStartOffset + last->mDataByteSize;
        if (outDescriptions)
            *outDescriptions = queue->packetScratch;
    } else {
        data->mBuffers[0].mData = (UInt8 *)record->buffer->mAudioData + (size_t)first * f->mBytesPerPacket;
        data->mBuffers[0].mDataByteSize = packets * f->mBytesPerPacket;
    }
    record->offsetPackets += packets;
    queue->providedFrames += (UInt64)packets * f->mFramesPerPacket;
    *packetCount = packets;
    if (record->offsetPackets == record->packets) {
        take_head(queue);
        feed->eligible--;
        feed->completed[feed->completedCount++] = record;
    }
    return noErr;
}

static void
planes(AudioQueueRef queue, BufferList *b, float *memory, UInt32 stride, UInt32 frames)
{
    b->list.mNumberBuffers = queue->channels;
    for (UInt32 c = 0; c < queue->channels; c++)
        b->list.mBuffers[c] = (AudioBuffer){1, frames * 4, memory + (size_t)c * stride};
}

/* Frames as they come from the buffers, trimmed: fewer than asked for when there are no more. */
static UInt32
decode(struct Feed *feed, UInt32 frames, float *out)
{
    AudioQueueRef queue = feed->queue;
    for (;;) {
        struct BufferRecord *head = queue->queueHead;
        if (head && head->startSet && !head->offsetPackets && queue->decodedFrames >= queue->providedFrames) {
            Float64 wait = head->startSample - time_of_frame(queue, atomic_load(&queue->written));
            if (wait >= 1) { /* silence until it is to start */
                if (wait < frames)
                    frames = (UInt32)wait;
                for (UInt32 c = 0; c < queue->channels; c++)
                    memset(out + (size_t)c * CHUNK, 0, frames * 4);
                return frames;
            }
            head->startSet = false;
        }
        BufferList b;
        planes(queue, &b, out, CHUNK, frames);
        UInt32 got = frames;
        feed->ends = (queue->flush || atomic_load(&queue->ending)) && !queue->queueHead;
        OSStatus status = AudioConverterFillComplexBuffer(queue->decoder, provide_packets, feed, &got, &b.list, NULL);
        if (status && status != NO_DATA_NOW) {
            queue->converterError = (UInt32)status;
            got = 0;
        }
        UInt64 at = queue->decodedFrames;
        queue->decodedFrames += got;
        if (feed->ends && got < frames) { /* its end came out: it can begin again */
            AudioConverterReset(queue->decoder);
            queue->decodedFrames = queue->providedFrames;
            queue->flush = false;
        }
        /* what is trimmed goes */
        UInt32 kept = 0;
        for (UInt32 n = 0; queue->trimCount && n < got; n++) {
            bool drop = false;
            for (UInt32 t = 0; t < queue->trimCount; t++)
                drop |= at + n >= queue->trims[t].start && at + n < queue->trims[t].end;
            if (drop)
                continue;
            for (UInt32 c = 0; c < queue->channels && kept != n; c++)
                out[(size_t)c * CHUNK + kept] = out[(size_t)c * CHUNK + n];
            kept++;
        }
        if (!queue->trimCount)
            kept = got;
        UInt32 left = 0;
        for (UInt32 t = 0; t < queue->trimCount; t++)
            if (queue->trims[t].end > queue->decodedFrames)
                queue->trims[left++] = queue->trims[t];
        queue->trimCount = left;
        if (kept || !got)
            return kept;
    }
}

/* The chain a frame passes: the decoder, taps, time and pitch, and more taps. */
enum { StageDecoder, StageBefore, StageTimePitch, StageAfter };

static struct Feed *current_feed(AudioQueueRef queue, struct Feed *set);

static UInt32
run_tap(struct OpaqueAudioQueueProcessingTap *tap, UInt32 frames, float *out)
{
    AudioQueueRef queue = tap->owner;
    BufferList b;
    planes(queue, &b, out, CHUNK, frames);
    AudioTimeStamp time = {.mSampleTime = tap->sampleTime, .mRateScalar = 1,
        .mFlags = kAudioTimeStampSampleTimeValid | kAudioTimeStampRateScalarValid};
    UInt32 given = frames;
    AudioQueueProcessingTapFlags flags = tap->flags | (tap->started ? 0 : kAudioQueueProcessingTap_StartOfStream);
    tap->started = tap->active = true;
    if (tap->flags & kAudioQueueProcessingTap_Siphon) { /* sees it, and can't change it */
        AudioQueueProcessingTapGetSourceAudio(tap, frames, &time, &flags, &given, &b.list);
        BufferList copy = b;
        size_t bytes = (size_t)CHUNK * queue->channels * 4;
        memcpy(queue->staging, out, bytes);
        for (UInt32 c = 0; c < queue->channels; c++)
            copy.list.mBuffers[c].mData = queue->staging + (size_t)c * CHUNK;
        UInt32 seen = given;
        if (given)
            tap->callback(tap->clientData, tap, given, &time, &flags, &seen, &copy.list);
    } else {
        tap->callback(tap->clientData, tap, frames, &time, &flags, &given, &b.list);
        for (UInt32 c = 0; c < queue->channels && c < b.list.mNumberBuffers; c++)
            if (b.list.mBuffers[c].mData && b.list.mBuffers[c].mData != out + (size_t)c * CHUNK)
                memcpy(out + (size_t)c * CHUNK, b.list.mBuffers[c].mData, given * 4);
    }
    tap->active = false;
    tap->sampleTime += given;
    return given < frames ? given : frames;
}

/* What comes out of the chain before a stage, counted in taps from its end. */
static UInt32
produce(AudioQueueRef queue, UInt32 stage, UInt32 frames, float *out)
{
    for (UInt32 i = stage; i-- > 0;)
        if (queue->taps[i]->flags & kAudioQueueProcessingTap_PreEffects || queue->isInput) {
            queue->taps[i]->stage = i;
            return run_tap(queue->taps[i], frames, out);
        }
    struct Feed *feed = current_feed(queue, NULL);
    return feed ? decode(feed, frames, out) : 0;
}

static OSStatus
time_pitch_input(void *data, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time, UInt32 bus, UInt32 frames,
    AudioBufferList *io)
{
    AudioQueueRef queue = data;
    UInt32 done = 0;
    while (done < frames) {
        UInt32 want = frames - done < CHUNK ? frames - done : CHUNK;
        UInt32 got = produce(queue, queue->tapCount, want, queue->scratch);
        for (UInt32 c = 0; c < io->mNumberBuffers; c++)
            memcpy((float *)io->mBuffers[c].mData + done, queue->scratch + (size_t)c * CHUNK, got * 4);
        done += got;
        if (got)
            queue->timePitchHeard = true;
        else
            break;
    }
    for (UInt32 c = 0; c < io->mNumberBuffers; c++)
        memset((float *)io->mBuffers[c].mData + done, 0, (frames - done) * 4);
    return noErr;
}

static bool
time_pitched(AudioQueueRef queue)
{
    return queue->timePitchEnabled && !queue->timePitchBypassed && queue->timePitch && (queue->rate != 1 || queue->pitch != 0);
}

static void
set_time_pitch(AudioQueueRef queue)
{
    if (!queue->timePitchEnabled || queue->isInput)
        return;
    bool speed = queue->timePitchAlgorithm == kAudioQueueTimePitchAlgorithm_Varispeed;
    if (!queue->timePitch) {
        AudioComponentDescription d = {kAudioUnitType_FormatConverter,
            speed ? kAudioUnitSubType_Varispeed : kAudioUnitSubType_NewTimePitch, kAudioUnitManufacturer_Apple, 0, 0};
        AudioStreamBasicDescription f = {queue->format.mSampleRate, kAudioFormatLinearPCM,
            kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved, 4, 1, 4, queue->channels, 32, 0};
        AURenderCallbackStruct input = {time_pitch_input, queue};
        UInt32 most = CHUNK;
        AudioComponent component = AudioComponentFindNext(NULL, &d);
        if (!component || AudioComponentInstanceNew(component, &queue->timePitch))
            return;
        AudioUnitSetProperty(queue->timePitch, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f);
        AudioUnitSetProperty(queue->timePitch, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 0, &f, sizeof f);
        AudioUnitSetProperty(queue->timePitch, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &most, 4);
        AudioUnitSetProperty(queue->timePitch, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0, &input, sizeof input);
        if (AudioUnitInitialize(queue->timePitch)) {
            AudioComponentInstanceDispose(queue->timePitch);
            queue->timePitch = NULL;
            return;
        }
    }
    if (speed) {
        AudioUnitSetParameter(queue->timePitch, kVarispeedParam_PlaybackRate, kAudioUnitScope_Global, 0, queue->rate, 0);
    } else {
        AudioUnitSetParameter(queue->timePitch, kNewTimePitchParam_Rate, kAudioUnitScope_Global, 0, queue->rate, 0);
        AudioUnitSetParameter(queue->timePitch, kNewTimePitchParam_Pitch, kAudioUnitScope_Global, 0, queue->pitch, 0);
    }
}

/* After the time and pitch, for the taps that come after them. */
static UInt32
produce_after(AudioQueueRef queue, UInt32 stage, UInt32 frames, float *out)
{
    for (UInt32 i = stage; i-- > 0;)
        if (queue->taps[i]->flags & kAudioQueueProcessingTap_PostEffects) {
            queue->taps[i]->stage = i;
            return run_tap(queue->taps[i], frames, out);
        }
    if (!time_pitched(queue))
        return produce(queue, queue->tapCount, frames, out);
    BufferList b;
    planes(queue, &b, out, CHUNK, frames);
    AudioUnitRenderActionFlags flags = 0;
    AudioTimeStamp time = {.mSampleTime = queue->timePitchTime, .mFlags = kAudioTimeStampSampleTimeValid};
    bool more = queue->queueHead != NULL;
    queue->timePitchHeard = false;
    if (!more && !queue->timePitchTail)
        return 0;
    if (AudioUnitRender(queue->timePitch, &flags, &time, 0, frames, &b.list))
        return 0;
    queue->timePitchTime += frames;
    if (more || queue->timePitchHeard)
        queue->timePitchTail = 4; /* chunks that let out what it still holds */
    else
        queue->timePitchTail--;
    return frames;
}

/* (The queue's lock is held while anything here runs, so one is enough for each queue's.) */
static struct Feed *
current_feed(AudioQueueRef queue, struct Feed *set)
{
    static _Thread_local struct Feed *feed;
    if (set)
        feed = set->queue ? set : NULL;
    return feed;
}

/* --- the device's side --- */

static UInt64
begin_time(AudioQueueRef queue)
{
    UInt32 s = atomic_load_explicit(&queue->timeSequence, memory_order_relaxed);
    atomic_store_explicit(&queue->timeSequence, s + 1, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    return s + 2;
}

static void
read_time(AudioQueueRef queue, Float64 *played, UInt64 *host, Float64 *scalar)
{
    UInt32 before, after;
    do {
        before = atomic_load_explicit(&queue->timeSequence, memory_order_acquire);
        *played = queue->played;
        *host = queue->playedHost;
        *scalar = queue->playedScalar;
        atomic_thread_fence(memory_order_acquire);
        after = atomic_load_explicit(&queue->timeSequence, memory_order_relaxed);
    } while (before != after || before & 1);
}

static void
meter(AudioQueueRef queue, const float *samples, UInt32 stride, UInt32 frames, UInt32 channel)
{
    float peak = 0, sum = 0;
    for (UInt32 n = 0; n < frames; n++) {
        float v = samples[(size_t)n * stride];
        peak = fmaxf(peak, fabsf(v));
        sum += v * v;
    }
    /* (falling back over about a third of a second) */
    float fall = expf(-(float)frames / (0.3f * (float)queue->format.mSampleRate));
    float before = atomic_load_explicit(&queue->peak[channel], memory_order_relaxed) * fall;
    float mean = atomic_load_explicit(&queue->average[channel], memory_order_relaxed);
    mean = sqrtf(mean * mean * fall + (frames ? sum / frames : 0) * (1 - fall));
    atomic_store_explicit(&queue->peak[channel], fmaxf(peak, before), memory_order_relaxed);
    atomic_store_explicit(&queue->average[channel], mean, memory_order_relaxed);
}

static OSStatus
play(void *data, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time, UInt32 bus, UInt32 frames, AudioBufferList *io)
{
    AudioQueueRef queue = data;
    UInt64 r = atomic_load(&queue->read), drop = atomic_load(&queue->discardTo);
    if (drop > r)
        r = drop;
    UInt64 w = atomic_load_explicit(&queue->written, memory_order_acquire);
    UInt32 n = w - r < frames ? (UInt32)(w - r) : frames, outputs = io->mNumberBuffers;
    /* its time goes on through what is missing */
    UInt64 s = begin_time(queue);
    if (time->mHostTime != queue->playedHost) {
        queue->playedHost = time->mHostTime;
        queue->playedScalar = time->mFlags & kAudioTimeStampRateScalarValid ? time->mRateScalar : 1;
        queue->played = queue->sampleTime;
    }
    if (n)
        queue->soundEnd = queue->sampleTime + n;
    queue->sampleTime += frames;
    atomic_store_explicit(&queue->timeSequence, (UInt32)s, memory_order_release);
    Float32 rampFrames = atomic_load_explicit(&queue->rampTime, memory_order_relaxed) * (Float32)queue->format.mSampleRate;
    for (UInt32 done = 0; done < n;) {
        UInt32 e = atomic_load(&queue->eventsRead), run = n - done;
        while (e != atomic_load_explicit(&queue->eventsWritten, memory_order_acquire)) {
            struct Event event = queue->events[e % MAX_EVENTS];
            if (event.frame > r + done) {
                run = event.frame - (r + done) < run ? (UInt32)(event.frame - (r + done)) : run;
                break;
            }
            _Atomic Float32 *to = event.parameter == kAudioQueueParam_Volume ? &queue->volume :
                event.parameter == kAudioQueueParam_Pan ? &queue->pan :
                event.parameter == kAudioQueueParam_VolumeRampTime ? &queue->rampTime : NULL;
            if (to)
                atomic_store_explicit(to, event.value, memory_order_relaxed);
            if (to == &queue->rampTime)
                rampFrames = event.value * (Float32)queue->format.mSampleRate;
            atomic_store(&queue->eventsRead, ++e);
        }
        Float32 volume = atomic_load_explicit(&queue->volume, memory_order_relaxed);
        Float32 pan = atomic_load_explicit(&queue->pan, memory_order_relaxed);
        if (!queue->heard)
            queue->heard = true, queue->gain = queue->gainTarget = volume, queue->gainStep = 0;
        if (volume != queue->gainTarget) {
            queue->gainTarget = volume;
            queue->gainStep = rampFrames >= 1 ? (volume - queue->gain) / rampFrames : 0;
            if (!queue->gainStep)
                queue->gain = volume;
        }
        for (UInt32 c = 0; c < outputs; c++) {
            const float *in = queue->ring + (size_t)(c < queue->channels ? c : 0) * RING;
            float *out = (float *)io->mBuffers[c].mData + done;
            float side = queue->channels > 2 ? 1 : c == 0 ? fminf(1, 1 - pan) : fminf(1, 1 + pan), gain = queue->gain;
            for (UInt32 i = 0; i < run; i++) {
                out[i] = in[(r + done + i) % RING] * gain * side;
                if (queue->gainStep) {
                    gain += queue->gainStep;
                    if ((queue->gainStep > 0) == (gain >= queue->gainTarget))
                        gain = queue->gainTarget;
                }
            }
            if (c + 1 == outputs) {
                queue->gain = gain;
                if (gain == queue->gainTarget)
                    queue->gainStep = 0;
            }
        }
        done += run;
    }
    for (UInt32 c = 0; c < outputs; c++)
        memset((float *)io->mBuffers[c].mData + n, 0, (frames - n) * 4);
    if (atomic_load_explicit(&queue->metering, memory_order_relaxed))
        for (UInt32 c = 0; c < queue->channels; c++)
            /* (one channel may be on one side) */
            meter(queue, io->mBuffers[queue->channels == 1 && atomic_load(&queue->pan) > 0 ? 1 : c].mData, 1, frames, c);
    if (n < frames && !atomic_load(&queue->ending))
        atomic_fetch_add(&queue->discontinuities, 1);
    atomic_store_explicit(&queue->read, r + n, memory_order_release);
    if (w - r - n < queue->decodeBufferFrames)
        dispatch_source_merge_data(queue->wake, 1);
    return noErr;
}

static OSStatus
record(void *data, AudioUnitRenderActionFlags *flags, const AudioTimeStamp *time, UInt32 bus, UInt32 frames, AudioBufferList *io)
{
    AudioQueueRef queue = data;
    BufferList b;
    if (frames > CHUNK * 4)
        return noErr;
    planes(queue, &b, queue->scratch, CHUNK * 4, frames);
    if (AudioUnitRender(queue->unit, flags, time, 1, frames, &b.list))
        return noErr;
    UInt64 w = atomic_load(&queue->written), r = atomic_load_explicit(&queue->read, memory_order_acquire);
    if (atomic_load_explicit(&queue->metering, memory_order_relaxed))
        for (UInt32 c = 0; c < queue->channels; c++)
            meter(queue, b.list.mBuffers[c].mData, 1, frames, c);
    UInt64 s = begin_time(queue);
    queue->playedHost = time->mHostTime;
    queue->playedScalar = time->mFlags & kAudioTimeStampRateScalarValid ? time->mRateScalar : 1;
    queue->played = queue->sampleTime;
    queue->sampleTime += frames;
    atomic_store_explicit(&queue->timeSequence, (UInt32)s, memory_order_release);
    if (w + frames - r > RING) { /* nobody takes it */
        atomic_fetch_add(&queue->discontinuities, 1);
        return noErr;
    }
    for (UInt32 c = 0; c < queue->channels; c++)
        for (UInt32 n = 0; n < frames; n++)
            queue->ring[(size_t)c * RING + (w + n) % RING] = ((float *)b.list.mBuffers[c].mData)[n];
    atomic_store_explicit(&queue->written, w + frames, memory_order_release);
    dispatch_source_merge_data(queue->wake, 1);
    return noErr;
}

/* The queue's time that is heard now: the cycle it knows of may not be yet. */
static Float64
heard_time(AudioQueueRef queue, UInt64 now, Float64 *scalar)
{
    Float64 played;
    UInt64 host;
    read_time(queue, &played, &host, scalar);
    if (*scalar <= 0)
        *scalar = 1;
    if (!queue->paused && host)
        played += ((Float64)now - (Float64)host) / AudioGetHostClockFrequency() * queue->format.mSampleRate / *scalar;
    return fmax(0, played);
}

static Float64
time_of_frame(AudioQueueRef queue, UInt64 frame)
{
    UInt64 r = atomic_load(&queue->read), drop = atomic_load(&queue->discardTo);
    return queue->sampleTime + (Float64)(frame - (drop > r ? drop : r));
}

/* --- the queue's own thread --- */

static void
wake(AudioQueueRef queue)
{
    if (queue->wake)
        dispatch_source_merge_data(queue->wake, 1);
}

/* Decodes until the ring is as full as it should be; true if buffers were finished.
   (With the lock held, which it lets go of for callbacks.) */
static void
fill_ring(AudioQueueRef queue, UInt32 frames)
{
    struct Feed *feed = calloc(1, sizeof *feed);
    if (!feed)
        return;
    while (queue->signature || queue->disposing) {
        if (queue->resetting)
            break;
        UInt64 w = atomic_load(&queue->written), r = atomic_load_explicit(&queue->read, memory_order_acquire);
        UInt64 drop = atomic_load(&queue->discardTo);
        UInt64 have = w - (drop > r ? drop : r);
        if (have >= frames)
            break;
        *feed = (struct Feed){.queue = queue, .eligible = FINCH_QUEUE_BUFFER_COUNT};
        current_feed(queue, feed);
        UInt32 want = frames - have < CHUNK ? (UInt32)(frames - have) : CHUNK;
        /* (an unread ring's room, whatever was dropped) */
        if (w + want - r > RING)
            want = 0;
        UInt32 got = want ? produce_after(queue, queue->tapCount, want, queue->scratch + (size_t)CHUNK * queue->channels) : 0;
        current_feed(queue, &(struct Feed){0});
        for (UInt32 c = 0; c < queue->channels; c++)
            for (UInt32 n = 0; n < got; n++)
                queue->ring[(size_t)c * RING + (w + n) % RING] =
                    queue->scratch[(size_t)(queue->channels + c) * CHUNK + n];
        atomic_store_explicit(&queue->written, w + got, memory_order_release);
        if (!got && !queue->queueHead)
            queue->draining = atomic_load(&queue->ending);
        if (feed->completedCount) {
            pthread_mutex_unlock(&queue->lock);
            for (UInt32 i = 0; i < feed->completedCount; i++)
                give_back(queue, feed->completed[i], false);
            pthread_mutex_lock(&queue->lock);
        } else if (!got) {
            break;
        }
    }
    free(feed);
}

static OSStatus
take_ring(AudioConverterRef converter, UInt32 *packets, AudioBufferList *data, AudioStreamPacketDescription **descriptions, void *user)
{
    AudioQueueRef queue = user;
    UInt64 r = atomic_load(&queue->read);
    UInt64 have = atomic_load_explicit(&queue->written, memory_order_acquire) - r;
    UInt32 n = *packets < CHUNK ? *packets : CHUNK;
    n = have < n ? (UInt32)have : n;
    *packets = n;
    if (!n)
        return atomic_load(&queue->ending) ? noErr : NO_DATA_NOW;
    float *out = queue->staging;
    for (UInt32 c = 0; c < queue->channels; c++)
        for (UInt32 i = 0; i < n; i++)
            out[(size_t)c * CHUNK + i] = queue->ring[(size_t)c * RING + (r + i) % RING];
    atomic_store_explicit(&queue->read, r + n, memory_order_release);
    BufferList b;
    planes(queue, &b, out, CHUNK, n);
    data->mNumberBuffers = queue->channels;
    memcpy(data->mBuffers, b.list.mBuffers, queue->channels * sizeof(AudioBuffer));
    return noErr;
}

/* Fills input buffers with what has come in. (With the lock held.) */
static void
fill_buffers(AudioQueueRef queue)
{
    const AudioStreamBasicDescription *f = &queue->format;
    UInt32 most = 0, size = sizeof most;
    if (!f->mBytesPerPacket)
        AudioConverterGetProperty(queue->decoder, kAudioConverterPropertyMaximumOutputPacketSize, &size, &most);
    else
        most = f->mBytesPerPacket;
    while (queue->started && !queue->resetting && queue->queueHead && most) {
        struct BufferRecord *record = queue->queueHead;
        AudioQueueBufferRef buffer = record->buffer;
        UInt32 room = (buffer->mAudioDataBytesCapacity - buffer->mAudioDataByteSize) / most, got = room;
        AudioStreamPacketDescription *descriptions = NULL;
        if (!room)
            goto finished;
        if (!buffer->mAudioDataByteSize) {
            record->inputPackets = 0;
            record->inputTime = (AudioTimeStamp){.mSampleTime = queue->inputSampleTime, .mFlags = kAudioTimeStampSampleTimeValid};
            Float64 played, scalar;
            UInt64 host;
            read_time(queue, &played, &host, &scalar);
            if (host) {
                Float64 behind = (played - queue->inputSampleTime) / queue->format.mSampleRate;
                record->inputTime.mHostTime = host - (UInt64)(behind * AudioGetHostClockFrequency());
                record->inputTime.mFlags |= kAudioTimeStampHostTimeValid;
            }
        }
        if (has_descriptions(queue)) {
            descriptions = calloc(room, sizeof *descriptions);
            record->descriptions = realloc(record->descriptions, (record->inputPackets + room) * sizeof *descriptions);
        }
        AudioBufferList out = {1, {{f->mChannelsPerFrame, room * most, (UInt8 *)buffer->mAudioData + buffer->mAudioDataByteSize}}};
        OSStatus status = AudioConverterFillComplexBuffer(queue->decoder, take_ring, queue, &got, &out, descriptions);
        if (status && status != NO_DATA_NOW) {
            queue->converterError = (UInt32)status;
            got = 0;
        }
        for (UInt32 i = 0; descriptions && i < got; i++) {
            record->descriptions[record->inputPackets + i] = descriptions[i];
            record->descriptions[record->inputPackets + i].mStartOffset += buffer->mAudioDataByteSize;
            if (record->inputPackets + i < buffer->mPacketDescriptionCapacity) {
                buffer->mPacketDescriptions[record->inputPackets + i] = record->descriptions[record->inputPackets + i];
                buffer->mPacketDescriptionCount = record->inputPackets + i + 1;
            }
        }
        for (UInt32 i = 0; i < got; i++)
            buffer->mAudioDataByteSize += descriptions ? descriptions[i].mDataByteSize : f->mBytesPerPacket;
        free(descriptions);
        record->inputPackets += got;
        queue->inputSampleTime += (Float64)got * f->mFramesPerPacket;
        if (got < room) {
            if (!atomic_load(&queue->ending))
                break;
            queue->draining = true;
            if (!buffer->mAudioDataByteSize)
                break;
        }
    finished:
        take_head(queue);
        pthread_mutex_unlock(&queue->lock);
        give_back(queue, record, false);
        pthread_mutex_lock(&queue->lock);
    }
    if (atomic_load(&queue->ending) && !queue->queueHead)
        queue->draining = true;
}

static OSStatus reset_queue_locked(AudioQueueRef queue, bool now);

static void
stop_unit(AudioQueueRef queue)
{
    if (queue->unit)
        AudioOutputUnitStop(queue->unit);
}

/* (With the lock held.) */
static void
stopped(AudioQueueRef queue)
{
    bool was = queue->started;
    stop_unit(queue);
    queue->started = queue->paused = queue->draining = false;
    atomic_store(&queue->ending, false);
    queue->sampleTime = 0;
    queue->inputSampleTime = 0;
    queue->playedHost = 0;
    queue->played = queue->soundEnd = 0;
    queue->heard = false;
    if (was)
        tell_running(queue);
}

static void close_device(AudioQueueRef queue);

static void
work(AudioQueueRef queue)
{
    pthread_mutex_lock(&queue->lock);
    if (queue->started && !queue->paused) {
        if (queue->isInput)
            fill_buffers(queue);
        else
            fill_ring(queue, queue->decodeBufferFrames + CHUNK);
        /* an asynchronous stop, when the last of it has played */
        Float64 scalar;
        if (queue->started && queue->draining && atomic_load(&queue->ending) &&
            (queue->isInput || (atomic_load(&queue->read) >= atomic_load(&queue->written) &&
                heard_time(queue, AudioGetCurrentHostTime(), &scalar) >= queue->soundEnd))) {
            stopped(queue);
            reset_queue_locked(queue, false);
            if (queue->disposing) {
                close_device(queue);
                pthread_mutex_unlock(&queue->lock);
                release_queue(queue);
                return;
            }
        }
    }
    pthread_mutex_unlock(&queue->lock);
}

/* --- the output unit --- */

static AudioObjectID
unit_device(AudioQueueRef queue)
{
    AudioObjectID device = kAudioObjectUnknown;
    UInt32 size = sizeof device;
    if (queue->unit)
        AudioUnitGetProperty(queue->unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, &size);
    return device;
}

static AudioObjectID
device_with_uid(CFStringRef uid)
{
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyTranslateUIDToDevice, kAudioObjectPropertyScopeGlobal, 0};
    AudioObjectID device = kAudioObjectUnknown;
    UInt32 size = sizeof device;
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, sizeof uid, &uid, &size, &device);
    return device;
}

/* Takes the queue's hold of its device away. (With the lock held.) */
static void
close_device(AudioQueueRef queue)
{
    if (queue->unit)
        AudioComponentInstanceDispose(queue->unit);
    queue->unit = NULL;
    if (queue->wake) {
        dispatch_source_cancel(queue->wake);
        dispatch_release(queue->wake);
        queue->wake = NULL;
    }
}

static OSStatus
open_device(AudioQueueRef queue)
{
    if (queue->unit)
        return unit_device(queue) ? noErr : kAudioQueueErr_InvalidDevice;
    bool chosen = queue->deviceUID || queue->isInput;
    AudioObjectID device = kAudioObjectUnknown;
    if (queue->deviceUID)
        device = device_with_uid(queue->deviceUID);
    else if (queue->isInput) {
        AudioObjectPropertyAddress a = {kAudioHardwarePropertyDefaultInputDevice, kAudioObjectPropertyScopeGlobal, 0};
        UInt32 size = sizeof device;
        AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, &device);
    }
    if (chosen && !device)
        return kAudioQueueErr_InvalidDevice;
    AudioComponentDescription d = {kAudioUnitType_Output,
        chosen ? kAudioUnitSubType_HALOutput : kAudioUnitSubType_DefaultOutput, kAudioUnitManufacturer_Apple, 0, 0};
    AudioComponent component = AudioComponentFindNext(NULL, &d);
    if (!component || AudioComponentInstanceNew(component, &queue->unit))
        return kAudioQueueErr_InvalidDevice;
    OSStatus status = noErr;
    if (chosen)
        status = AudioUnitSetProperty(queue->unit, kAudioOutputUnitProperty_CurrentDevice, kAudioUnitScope_Global, 0, &device, 4);
    if (status || !unit_device(queue)) {
        close_device(queue);
        return kAudioQueueErr_InvalidDevice;
    }
    UInt32 channels = queue->isInput || queue->channels > 1 ? queue->channels : 2, on = 1, off = 0;
    AudioStreamBasicDescription f = {queue->format.mSampleRate, kAudioFormatLinearPCM,
        kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved, 4, 1, 4, channels, 32, 0};
    if (queue->isInput) {
        AudioStreamBasicDescription hardware = {0};
        UInt32 size = sizeof hardware, most = CHUNK * 4;
        AURenderCallbackStruct callback = {record, queue};
        AudioUnitGetProperty(queue->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 1, &hardware, &size);
        f.mSampleRate = hardware.mSampleRate;
        status = AudioUnitSetProperty(queue->unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Input, 1, &on, 4);
        if (!status)
            status = AudioUnitSetProperty(queue->unit, kAudioOutputUnitProperty_EnableIO, kAudioUnitScope_Output, 0, &off, 4);
        if (!status)
            status = AudioUnitSetProperty(queue->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Output, 1, &f, sizeof f);
        if (!status)
            status = AudioUnitSetProperty(queue->unit, kAudioOutputUnitProperty_SetInputCallback, kAudioUnitScope_Global, 0,
                &callback, sizeof callback);
        AudioUnitSetProperty(queue->unit, kAudioUnitProperty_MaximumFramesPerSlice, kAudioUnitScope_Global, 0, &most, 4);
        if (queue->decoder)
            AudioConverterDispose(queue->decoder);
        queue->decoder = NULL;
        if (!status && AudioConverterNew(&f, &queue->format, &queue->decoder))
            status = kAudioFormatUnsupportedDataFormatError;
    } else {
        AURenderCallbackStruct callback = {play, queue};
        status = AudioUnitSetProperty(queue->unit, kAudioUnitProperty_StreamFormat, kAudioUnitScope_Input, 0, &f, sizeof f);
        if (!status)
            status = AudioUnitSetProperty(queue->unit, kAudioUnitProperty_SetRenderCallback, kAudioUnitScope_Input, 0,
                &callback, sizeof callback);
    }
    if (!status)
        status = AudioUnitInitialize(queue->unit);
    if (status) {
        close_device(queue);
        return status;
    }
    return noErr;
}

/* What playing (or priming) takes besides the device. */
static OSStatus
open_ring(AudioQueueRef queue)
{
    if (!queue->ring)
        queue->ring = calloc((size_t)RING * queue->channels, 4);
    if (!queue->scratch)
        queue->scratch = calloc((size_t)CHUNK * 4 * queue->channels, 4);
    if (!queue->staging)
        queue->staging = calloc((size_t)CHUNK * queue->channels, 4);
    if (!queue->work)
        queue->work = dispatch_queue_create("org.finch.audioqueue",
            dispatch_queue_attr_make_with_qos_class(DISPATCH_QUEUE_SERIAL, QOS_CLASS_USER_INTERACTIVE, 0));
    if (!queue->wake) {
        queue->wake = dispatch_source_create(DISPATCH_SOURCE_TYPE_DATA_OR, 0, 0, queue->work);
        retain_queue(queue);
        dispatch_source_set_event_handler(queue->wake, ^{
            work(queue);
        });
        dispatch_source_set_cancel_handler(queue->wake, ^{
            release_queue(queue);
        });
        dispatch_resume(queue->wake);
    }
    return queue->ring && queue->scratch && queue->staging ? noErr : FINCH_MEMORY_ERROR;
}

/* --- control --- */

OSStatus
AudioQueueStart(AudioQueueRef handle, const AudioTimeStamp *time)
{
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    if (queue->started && !queue->paused) {
        if (atomic_load(&queue->ending)) { /* (it was going to stop: it goes on) */
            atomic_store(&queue->ending, false);
            queue->draining = false;
            wake(queue);
        }
        unlock_queue(queue);
        return noErr;
    }
    if (queue->offlineActive || queue->resetting || queue->offlineConfigured) {
        unlock_queue(queue);
        return kAudioQueueErr_InvalidRunState;
    }
    OSStatus status = open_device(queue);
    if (!status)
        status = open_ring(queue);
    if (status) {
        unlock_queue(queue);
        return status;
    }
    if (!queue->isInput)
        fill_ring(queue, queue->decodeBufferFrames);
    if (!queue->signature || !queue->unit) { /* (a callback disposed of it) */
        unlock_queue(queue);
        return kAudioQueueErr_QueueInvalidated;
    }
    AudioOutputUnitStartAtTimeParams when = {0};
    if (time)
        when.mTimestamp = *time;
    AudioUnitSetProperty(queue->unit, kAudioOutputUnitProperty_StartTime, kAudioUnitScope_Global, 0, &when, sizeof when);
    status = AudioOutputUnitStart(queue->unit);
    if (!status) {
        bool resumed = queue->paused;
        queue->started = true;
        queue->paused = false;
        wake(queue);
        if (!resumed)
            tell_running(queue);
    } else if (status == kAudioUnitErr_NoConnection) {
        status = kAudioQueueErr_InvalidDevice;
    }
    unlock_queue(queue);
    return status;
}

/* Called with the queue lock held. Returns with it held after callbacks run unlocked. */
static OSStatus
reset_queue_locked(AudioQueueRef queue, bool now)
{
    struct BufferRecord **completed;
    UInt32 completedCount = 0;
    if (queue->offlineActive || queue->resetting || queue->notifying) {
        return kAudioQueueErr_InvalidRunState;
    }
    completed = calloc(queue->bufferCount + 1, sizeof *completed);
    if (!completed)
        return FINCH_MEMORY_ERROR;
    queue->resetting = true;
    while (queue->queueHead) {
        struct BufferRecord *record = queue->queueHead;
        take_head(queue);
        record->offsetPackets = 0;
        if (queue->isInput && !record->buffer->mAudioDataByteSize) {
            record->inputTime = (AudioTimeStamp){0};
            record->inputPackets = 0;
        }
        completed[completedCount++] = record;
    }
    if (queue->converter)
        AudioConverterReset(queue->converter);
    if (queue->decoder)
        AudioConverterReset(queue->decoder);
    if (queue->timePitch)
        AudioUnitReset(queue->timePitch, kAudioUnitScope_Global, 0);
    queue->timePitchTail = 0;
    queue->decodedFrames = queue->providedFrames;
    queue->trimCount = 0;
    queue->flush = false;
    if (queue->isInput)
        atomic_store(&queue->read, atomic_load(&queue->written));
    else
        atomic_store(&queue->discardTo, atomic_load(&queue->written));
    if (!queue->started) {
        if (!queue->isInput)
            atomic_store(&queue->read, atomic_load(&queue->written));
        queue->sampleTime = 0;
        atomic_store(&queue->eventsRead, atomic_load(&queue->eventsWritten));
    }
    for (UInt32 i = 0; i < queue->tapCount; i++)
        queue->taps[i]->started = false;
    queue->sampleTimeValid = false;
    queue->rendered = false;
    atomic_fetch_add(&queue->discontinuities, 1);
    pthread_mutex_unlock(&queue->lock);

    for (UInt32 i = 0; i < completedCount; i++)
        give_back(queue, completed[i], now);
    free(completed);

    pthread_mutex_lock(&queue->lock);
    queue->resetting = false;
    return noErr;
}

OSStatus
AudioQueueStop(AudioQueueRef handle, Boolean immediate)
{
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    OSStatus status = noErr;
    if (!immediate && queue->started) {
        atomic_store(&queue->ending, true);
        if (queue->paused) /* (nothing will play what is left) */
            stopped(queue), status = reset_queue_locked(queue, true);
        else
            wake(queue);
    } else {
        retain_queue(queue);
        stopped(queue);
        status = reset_queue_locked(queue, true);
        unlock_queue(queue);
        release_queue(queue);
        return status;
    }
    unlock_queue(queue);
    return status;
}

OSStatus
AudioQueueReset(AudioQueueRef handle)
{
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    retain_queue(queue);
    OSStatus status = reset_queue_locked(queue, true);
    if (queue->started)
        wake(queue);
    unlock_queue(queue);
    release_queue(queue);
    return status;
}

OSStatus
AudioQueuePause(AudioQueueRef handle)
{
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    OSStatus status = queue->started ? noErr : kAudioQueueErr_InvalidRunState;
    if (queue->started && !queue->paused) {
        stop_unit(queue);
        queue->paused = true;
    }
    unlock_queue(queue);
    return status;
}

OSStatus
AudioQueueFlush(AudioQueueRef handle)
{
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    if (queue->started && !queue->isInput) {
        queue->flush = true;
        wake(queue);
    }
    unlock_queue(queue);
    return noErr;
}

OSStatus
AudioQueuePrime(AudioQueueRef handle, UInt32 requestedFrames, UInt32 *preparedFrames)
{
    if (preparedFrames)
        *preparedFrames = 0;
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    if (queue->isInput) {
        unlock_queue(queue);
        return kAudioQueueErr_InvalidQueueType;
    }
    UInt64 frames = 0;
    if (queue->offlineConfigured) { /* (it decodes as it is asked to render) */
        for (struct BufferRecord *record = queue->queueHead; record; record = record->queueNext)
            frames += (UInt64)(record->packets - record->offsetPackets) * queue->format.mFramesPerPacket;
        if (requestedFrames && frames > requestedFrames)
            frames = requestedFrames;
    } else if (!queue->started) {
        OSStatus status = open_ring(queue);
        if (status) {
            unlock_queue(queue);
            return status;
        }
        fill_ring(queue, requestedFrames && requestedFrames < RING / 2 ? requestedFrames :
            requestedFrames ? RING / 2 : queue->decodeBufferFrames);
        UInt64 r = atomic_load(&queue->read), drop = atomic_load(&queue->discardTo);
        frames = atomic_load(&queue->written) - (drop > r ? drop : r);
    }
    if (preparedFrames)
        *preparedFrames = frames > UINT32_MAX ? UINT32_MAX : (UInt32)frames;
    unlock_queue(queue);
    return noErr;
}

/* --- parameters and properties --- */

OSStatus
AudioQueueGetParameter(AudioQueueRef handle, AudioQueueParameterID parameter, AudioQueueParameterValue *value)
{
    if (value)
        *value = 0;
    AudioQueueRef queue = lock_queue(handle);
    if (!queue || !value) {
        if (queue)
            unlock_queue(queue);
        return FINCH_PARAM_ERROR;
    }
    OSStatus status = queue->isInput ? kAudioQueueErr_InvalidParameter : noErr;
    switch (parameter) {
    case kAudioQueueParam_Volume: *value = atomic_load(&queue->volume); break;
    case kAudioQueueParam_Pan: *value = atomic_load(&queue->pan); break;
    case kAudioQueueParam_VolumeRampTime: *value = atomic_load(&queue->rampTime); break;
    case kAudioQueueParam_PlayRate: *value = queue->rate; break;
    case kAudioQueueParam_Pitch: *value = queue->pitch; break;
    default: status = kAudioQueueErr_InvalidParameter;
    }
    if (status)
        *value = 0;
    unlock_queue(queue);
    return status;
}

OSStatus
AudioQueueSetParameter(AudioQueueRef handle, AudioQueueParameterID parameter, AudioQueueParameterValue value)
{
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    OSStatus status = queue->isInput || !isfinite(value) ? kAudioQueueErr_InvalidParameter : noErr;
    if (!status)
        switch (parameter) {
        case kAudioQueueParam_Volume: atomic_store(&queue->volume, value < 0 ? 0 : value); break;
        case kAudioQueueParam_Pan: atomic_store(&queue->pan, fminf(1, fmaxf(-1, value))); break;
        case kAudioQueueParam_VolumeRampTime: atomic_store(&queue->rampTime, value < 0 ? 0 : value); break;
        case kAudioQueueParam_PlayRate: queue->rate = fminf(2, fmaxf(0.5f, value)); set_time_pitch(queue); break;
        case kAudioQueueParam_Pitch: queue->pitch = fminf(2400, fmaxf(-2400, value)); set_time_pitch(queue); break;
        default: status = kAudioQueueErr_InvalidParameter;
        }
    unlock_queue(queue);
    return status;
}

static OSStatus
property_size(AudioQueueRef queue, AudioQueuePropertyID property, UInt32 *size)
{
    switch (property) {
        case kAudioQueueProperty_IsRunning:
        case kAudioQueueProperty_EnableLevelMetering:
        case kAudioQueueProperty_ConverterError: *size = sizeof(UInt32); return noErr;
        case kAudioQueueProperty_StreamDescription: *size = sizeof(AudioStreamBasicDescription); return noErr;
        case kAudioQueueProperty_MaximumOutputPacketSize: *size = sizeof(UInt32); return noErr;
        case kAudioQueueProperty_DecodeBufferSizeFrames:
        case kAudioQueueProperty_EnableTimePitch:
        case kAudioQueueProperty_TimePitchAlgorithm:
        case kAudioQueueProperty_TimePitchBypass:
            if (queue->isInput) return kAudioQueueErr_InvalidQueueType;
            *size = sizeof(UInt32); return noErr;
        case kAudioQueueProperty_CurrentLevelMeter:
        case kAudioQueueProperty_CurrentLevelMeterDB:
            *size = (UInt32)sizeof(AudioQueueLevelMeterState) * queue->channels; return noErr;
        case kAudioQueueProperty_MagicCookie: {
            if (!queue->isInput) {
                *size = queue->cookieSize;
                return noErr;
            }
            open_device(queue);
            *size = 0;
            if (queue->decoder)
                AudioConverterGetPropertyInfo(queue->decoder, kAudioConverterCompressionMagicCookie, size, NULL);
            return noErr;
        }
        case kAudioQueueProperty_ChannelLayout:
            if (!queue->layout) return kAudioQueueErr_InvalidPropertyValue;
            *size = queue->layoutSize; return noErr;
        case kAudioQueueDeviceProperty_SampleRate:
        case kAudioQueueDeviceProperty_NumberChannels:
        case kAudioQueueProperty_CurrentDevice: {
            OSStatus status = open_device(queue);
            *size = property == kAudioQueueDeviceProperty_NumberChannels ? 4 : 8;
            return status;
        }
        default: return kAudioQueueErr_InvalidProperty;
    }
}

OSStatus
AudioQueueGetPropertySize(AudioQueueRef handle, AudioQueuePropertyID property, UInt32 *size)
{
    if (!size)
        return FINCH_PARAM_ERROR;
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    OSStatus status = property_size(queue, property, size);
    unlock_queue(queue);
    return status;
}

OSStatus
AudioQueueGetProperty(AudioQueueRef handle, AudioQueuePropertyID property, void *data, UInt32 *size)
{
    if (!data || !size)
        return FINCH_PARAM_ERROR;
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    UInt32 need = 0;
    OSStatus status = property_size(queue, property, &need);
    if (status) {
        unlock_queue(queue);
        return status;
    }
    if (*size < need) {
        *size = need;
        unlock_queue(queue);
        return kAudioQueueErr_InvalidPropertySize;
    }
    UInt32 value = 0;
    const void *from = &value;
    AudioStreamBasicDescription hardware = {0};
    AudioQueueLevelMeterState levels[MAX_CHANNELS];
    switch (property) {
        case kAudioQueueProperty_IsRunning: value = queue->started; break;
        case kAudioQueueProperty_StreamDescription: from = &queue->format; break;
        case kAudioQueueProperty_MaximumOutputPacketSize: {
            UInt32 bytes = sizeof value;
            value = queue->format.mBytesPerPacket;
            if (!value && (!queue->isInput || !open_device(queue)))
                AudioConverterGetProperty(queue->decoder, queue->isInput ? kAudioConverterPropertyMaximumOutputPacketSize :
                    kAudioConverterPropertyMaximumInputPacketSize, &bytes, &value);
            break;
        }
        case kAudioQueueProperty_DecodeBufferSizeFrames: value = queue->decodeBufferFrames; break;
        case kAudioQueueProperty_ConverterError: value = queue->converterError; break;
        case kAudioQueueProperty_EnableLevelMetering: value = atomic_load(&queue->metering); break;
        case kAudioQueueProperty_EnableTimePitch: value = queue->timePitchEnabled; break;
        case kAudioQueueProperty_TimePitchAlgorithm: value = queue->timePitchAlgorithm; break;
        case kAudioQueueProperty_TimePitchBypass: value = queue->timePitchBypassed; break;
        case kAudioQueueProperty_CurrentLevelMeter:
        case kAudioQueueProperty_CurrentLevelMeterDB:
            for (UInt32 c = 0; c < queue->channels; c++) {
                Float32 a = atomic_load(&queue->average[c]), p = atomic_load(&queue->peak[c]);
                if (property == kAudioQueueProperty_CurrentLevelMeterDB)
                    a = fmaxf(-120, 20 * log10f(fmaxf(a, 1e-7f))), p = fmaxf(-120, 20 * log10f(fmaxf(p, 1e-7f)));
                levels[c] = (AudioQueueLevelMeterState){a, p};
            }
            from = levels;
            break;
        case kAudioQueueProperty_MagicCookie:
            if (queue->isInput) {
                status = need ? AudioConverterGetProperty(queue->decoder, kAudioConverterCompressionMagicCookie, &need, data) : noErr;
                *size = need;
                unlock_queue(queue);
                return status;
            }
            from = queue->cookie;
            break;
        case kAudioQueueProperty_ChannelLayout: from = queue->layout; break;
        case kAudioQueueDeviceProperty_SampleRate:
        case kAudioQueueDeviceProperty_NumberChannels: {
            UInt32 bytes = sizeof hardware;
            AudioUnitGetProperty(queue->unit, kAudioUnitProperty_StreamFormat,
                queue->isInput ? kAudioUnitScope_Input : kAudioUnitScope_Output, queue->isInput, &hardware, &bytes);
            value = hardware.mChannelsPerFrame;
            if (property == kAudioQueueDeviceProperty_SampleRate)
                from = &hardware.mSampleRate;
            break;
        }
        case kAudioQueueProperty_CurrentDevice: {
            AudioObjectPropertyAddress a = {kAudioDevicePropertyDeviceUID, kAudioObjectPropertyScopeGlobal, 0};
            *size = sizeof(CFStringRef);
            status = AudioObjectGetPropertyData(unit_device(queue), &a, 0, NULL, size, data);
            unlock_queue(queue);
            return status;
        }
    }
    if (need)
        memcpy(data, from, need);
    *size = need;
    unlock_queue(queue);
    return noErr;
}

OSStatus
AudioQueueSetProperty(AudioQueueRef handle, AudioQueuePropertyID property, const void *data, UInt32 size)
{
    if (!data)
        return FINCH_PARAM_ERROR;
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    OSStatus status = noErr;
    UInt32 value = 0;
    if (size >= sizeof value)
        memcpy(&value, data, sizeof value);
    switch (property) {
    case kAudioQueueProperty_DecodeBufferSizeFrames:
    case kAudioQueueProperty_EnableTimePitch:
    case kAudioQueueProperty_TimePitchAlgorithm:
    case kAudioQueueProperty_TimePitchBypass:
        if (queue->isInput) {
            status = kAudioQueueErr_InvalidQueueType;
            break;
        } /* fall through */
    case kAudioQueueProperty_EnableLevelMetering:
        if (size != sizeof(UInt32)) {
            status = kAudioQueueErr_InvalidPropertySize;
            break;
        }
        if (property == kAudioQueueProperty_DecodeBufferSizeFrames) {
            if (!value || value > FINCH_QUEUE_MAX_FRAMES) {
                status = kAudioQueueErr_InvalidPropertyValue;
                break;
            }
            queue->decodeBufferFrames = value < RING / 2 ? value : RING / 2;
            notify_property_locked(queue, property);
        } else if (property == kAudioQueueProperty_EnableLevelMetering) {
            atomic_store(&queue->metering, value != 0);
        } else if (property == kAudioQueueProperty_TimePitchBypass) {
            queue->timePitchBypassed = value != 0;
        } else if (queue->started) {
            status = kAudioQueueErr_InvalidRunState;
        } else if (property == kAudioQueueProperty_EnableTimePitch) {
            queue->timePitchEnabled = value != 0;
            set_time_pitch(queue);
        } else if (value != kAudioQueueTimePitchAlgorithm_Spectral && value != kAudioQueueTimePitchAlgorithm_TimeDomain &&
            value != kAudioQueueTimePitchAlgorithm_Varispeed) {
            status = kAudioQueueErr_InvalidPropertyValue;
        } else {
            queue->timePitchAlgorithm = value;
            if (queue->timePitch)
                AudioComponentInstanceDispose(queue->timePitch);
            queue->timePitch = NULL;
            set_time_pitch(queue);
        }
        break;
    case kAudioQueueProperty_MagicCookie: {
        if (queue->isInput) {
            status = kAudioQueueErr_InvalidQueueType;
            break;
        }
        status = AudioConverterSetProperty(queue->decoder, kAudioConverterDecompressionMagicCookie, size, data);
        void *copy = status || !size ? NULL : malloc(size);
        if (copy) {
            memcpy(copy, data, size);
            free(queue->cookie);
            queue->cookie = copy;
            queue->cookieSize = size;
        }
        break;
    }
    case kAudioQueueProperty_ChannelLayout: {
        AudioChannelLayout *copy = size >= offsetof(AudioChannelLayout, mChannelDescriptions) ? malloc(size) : NULL;
        if (!copy) {
            status = kAudioQueueErr_InvalidPropertySize;
            break;
        }
        memcpy(copy, data, size);
        free(queue->layout);
        queue->layout = copy;
        queue->layoutSize = size;
        break;
    }
    case kAudioQueueProperty_CurrentDevice: {
        if (size != sizeof(CFStringRef)) {
            status = kAudioQueueErr_InvalidPropertySize;
            break;
        }
        CFStringRef uid;
        memcpy(&uid, data, sizeof uid);
        AudioObjectID device = uid ? device_with_uid(uid) : 0;
        if (!device) {
            status = kAudioQueueErr_InvalidDevice;
            break;
        }
        if (queue->started && !queue->paused) {
            status = kAudioQueueErr_InvalidRunState;
            break;
        }
        CFStringRef copy = CFStringCreateCopy(NULL, uid);
        if (queue->deviceUID)
            CFRelease(queue->deviceUID);
        queue->deviceUID = copy;
        if (queue->unit)
            AudioComponentInstanceDispose(queue->unit);
        queue->unit = NULL;
        status = open_device(queue);
        break;
    }
    case kAudioQueueDeviceProperty_SampleRate:
    case kAudioQueueDeviceProperty_NumberChannels:
        status = open_device(queue) ? kAudioQueueErr_InvalidDevice : kAudioQueueErr_InvalidProperty;
        break;
    default:
        status = kAudioQueueErr_InvalidProperty;
    }
    unlock_queue(queue);
    return status;
}

OSStatus
AudioQueueAddPropertyListener(AudioQueueRef handle, AudioQueuePropertyID property,
    AudioQueuePropertyListenerProc callback, void *userData)
{
    if (!callback)
        return FINCH_PARAM_ERROR;
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    if (property != kAudioQueueProperty_IsRunning && property != kAudioQueueProperty_DecodeBufferSizeFrames) {
        unlock_queue(queue);
        return kAudioQueueErr_InvalidProperty;
    }
    struct ListenerRecord *item = malloc(sizeof(*item));
    if (!item) {
        unlock_queue(queue);
        return FINCH_MEMORY_ERROR;
    }
    *item = (struct ListenerRecord){property, callback, userData, queue->listeners};
    queue->listeners = item;
    unlock_queue(queue);
    return noErr;
}

OSStatus
AudioQueueRemovePropertyListener(AudioQueueRef handle, AudioQueuePropertyID property,
    AudioQueuePropertyListenerProc callback, void *userData)
{
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    struct ListenerRecord **link = &queue->listeners;
    while (*link && ((*link)->property != property || (*link)->callback != callback || (*link)->userData != userData))
        link = &(*link)->next;
    if (*link) {
        struct ListenerRecord *found = *link;
        *link = found->next;
        free(found);
    }
    unlock_queue(queue);
    return noErr;
}

/* --- time --- */

OSStatus
AudioQueueCreateTimeline(AudioQueueRef handle, AudioQueueTimelineRef *outTimeline)
{
    if (outTimeline)
        *outTimeline = NULL;
    if (!outTimeline)
        return FINCH_PARAM_ERROR;
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    struct OpaqueAudioQueueTimeline *timeline = calloc(1, sizeof(*timeline));
    if (!timeline) {
        unlock_queue(queue);
        return FINCH_MEMORY_ERROR;
    }
    timeline->owner = queue;
    timeline->next = queue->timelines;
    queue->timelines = timeline;
    *outTimeline = timeline;
    unlock_queue(queue);
    return noErr;
}

OSStatus
AudioQueueDisposeTimeline(AudioQueueRef handle, AudioQueueTimelineRef timeline)
{
    if (!timeline)
        return FINCH_PARAM_ERROR;
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    struct OpaqueAudioQueueTimeline **link = &queue->timelines;
    while (*link && *link != timeline)
        link = &(*link)->next;
    if (!*link) {
        unlock_queue(queue);
        return FINCH_PARAM_ERROR;
    }
    *link = timeline->next;
    free(timeline);
    unlock_queue(queue);
    return noErr;
}

OSStatus
AudioQueueGetCurrentTime(AudioQueueRef handle, AudioQueueTimelineRef timeline,
    AudioTimeStamp *time, Boolean *discontinuity)
{
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    if (timeline) {
        Boolean found = false;
        for (struct OpaqueAudioQueueTimeline *item = queue->timelines; item; item = item->next)
            found |= item == timeline;
        if (!found) {
            unlock_queue(queue);
            return FINCH_PARAM_ERROR;
        }
    }
    if (!queue->started && !queue->sampleTimeValid) {
        if (time)
            memset(time, 0, sizeof *time);
        unlock_queue(queue);
        return kAudioQueueErr_InvalidRunState;
    }
    if (time) {
        memset(time, 0, sizeof(*time));
        time->mSampleTime = queue->sampleTime;
        time->mFlags = kAudioTimeStampSampleTimeValid;
        if (queue->started) {
            time->mHostTime = AudioGetCurrentHostTime();
            time->mSampleTime = heard_time(queue, time->mHostTime, &time->mRateScalar);
            time->mFlags |= kAudioTimeStampHostTimeValid | kAudioTimeStampRateScalarValid;
        }
    }
    UInt64 generation = atomic_load(&queue->discontinuities);
    if (timeline && discontinuity) {
        *discontinuity = timeline->discontinuityGeneration != generation;
        timeline->discontinuityGeneration = generation;
    }
    unlock_queue(queue);
    return noErr;
}

static OSStatus
queue_device(AudioQueueRef handle, AudioObjectID *device)
{
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    OSStatus status = open_device(queue);
    *device = status ? kAudioObjectUnknown : unit_device(queue);
    unlock_queue(queue);
    return status;
}

OSStatus
AudioQueueDeviceGetCurrentTime(AudioQueueRef handle, AudioTimeStamp *time)
{
    AudioObjectID device;
    OSStatus status = queue_device(handle, &device);
    if (status)
        return status;
    status = AudioDeviceGetCurrentTime(device, time);
    return status == kAudioHardwareNotRunningError ? kAudioQueueErr_InvalidRunState : status;
}

OSStatus
AudioQueueDeviceTranslateTime(AudioQueueRef handle, const AudioTimeStamp *time, AudioTimeStamp *outTime)
{
    AudioObjectID device;
    OSStatus status = queue_device(handle, &device);
    if (status)
        return status;
    status = AudioDeviceTranslateTime(device, time, outTime);
    return status == kAudioHardwareNotRunningError ? kAudioQueueErr_InvalidRunState : status;
}

OSStatus
AudioQueueDeviceGetNearestStartTime(AudioQueueRef handle, AudioTimeStamp *time, UInt32 flags)
{
    AudioObjectID device;
    OSStatus status = queue_device(handle, &device);
    return status ? status : AudioDeviceGetNearestStartTime(device, time, flags);
}

/* --- offline --- */

OSStatus
AudioQueueSetOfflineRenderFormat(AudioQueueRef handle, const AudioStreamBasicDescription *format,
    const AudioChannelLayout *layout)
{
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    if (queue->isInput) {
        unlock_queue(queue);
        return kAudioQueueErr_InvalidQueueType;
    }
    if (queue->offlineActive || queue->resetting || queue->started) {
        unlock_queue(queue);
        return kAudioQueueErr_InvalidRunState;
    }
    if (!format) {
        if (layout) {
            unlock_queue(queue);
            return kAudioQueueErr_InvalidPropertyValue;
        }
        if (queue->converter)
            AudioConverterDispose(queue->converter);
        queue->converter = NULL;
        queue->offlineConfigured = false;
        unlock_queue(queue);
        return noErr;
    }
    if (!valid_pcm_format(format) || format->mSampleRate != queue->format.mSampleRate ||
        format->mChannelsPerFrame != queue->format.mChannelsPerFrame) {
        unlock_queue(queue);
        return kAudioQueueErr_InvalidPropertyValue;
    }
    AudioConverterRef converter = NULL;
    OSStatus status = AudioConverterNew(&queue->format, format, &converter);
    if (!status && queue->cookieSize)
        AudioConverterSetProperty(converter, kAudioConverterDecompressionMagicCookie, queue->cookieSize, queue->cookie);
    if (status) {
        unlock_queue(queue);
        return status;
    }
    if (queue->converter)
        AudioConverterDispose(queue->converter);
    queue->converter = converter;
    queue->offlineFormat = *format;
    queue->offlineConfigured = true;
    queue->sampleTimeValid = false;
    queue->rendered = false;
    unlock_queue(queue);
    return noErr;
}

OSStatus
AudioQueueOfflineRender(AudioQueueRef handle, const AudioTimeStamp *time,
    AudioQueueBufferRef outputBuffer, UInt32 frames)
{
    if (!time || !(time->mFlags & kAudioTimeStampSampleTimeValid) || !isfinite(time->mSampleTime) ||
        time->mSampleTime < 0.0 || !outputBuffer || frames > FINCH_QUEUE_MAX_FRAMES)
        return FINCH_PARAM_ERROR;
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    if (queue->isInput) {
        unlock_queue(queue);
        return kAudioQueueErr_InvalidQueueType;
    }
    if (!queue->offlineConfigured || !queue->converter) {
        unlock_queue(queue);
        return kAudioQueueErr_InvalidOfflineMode;
    }
    if (queue->offlineActive || queue->resetting || queue->started) {
        unlock_queue(queue);
        return kAudioQueueErr_InvalidRunState;
    }
    struct BufferRecord *renderRecord = find_buffer(queue, outputBuffer);
    if (!renderRecord || renderRecord->queued || renderRecord->callbackPending) {
        unlock_queue(queue);
        return kAudioQueueErr_InvalidBuffer;
    }
    UInt32 frameBytes = queue->offlineFormat.mBytesPerFrame;
    if (frames > UINT32_MAX / frameBytes || frames * frameBytes > outputBuffer->mAudioDataBytesCapacity) {
        unlock_queue(queue);
        return kAudioQueueErr_InvalidBuffer;
    }
    struct Feed *feed = calloc(1, sizeof *feed);
    if (!feed) {
        unlock_queue(queue);
        return FINCH_MEMORY_ERROR;
    }
    queue->offlineActive = true;
    *feed = (struct Feed){.queue = queue, .eligible = queue->queuedCount};
    AudioBufferList output = {1, {{queue->offlineFormat.mChannelsPerFrame,
        frames * frameBytes, outputBuffer->mAudioData}}};
    UInt32 renderedFrames = frames;
    OSStatus status = frames ? AudioConverterFillComplexBuffer(queue->converter, provide_packets, feed,
        &renderedFrames, &output, NULL) : noErr;
    if (status == NO_DATA_NOW)
        status = noErr;
    outputBuffer->mAudioDataByteSize = renderedFrames * frameBytes;
    queue->converterError = (UInt32)status;
    if (!queue->rendered) {
        queue->sampleTime = time->mSampleTime;
        queue->rendered = true;
    } else if (time->mSampleTime != queue->sampleTime) {
        atomic_fetch_add(&queue->discontinuities, 1);
        queue->sampleTime = time->mSampleTime;
    }
    queue->sampleTime += renderedFrames;
    queue->sampleTimeValid = true;
    unlock_queue(queue);

    for (UInt32 i = 0; i < feed->completedCount; i++)
        give_back(queue, feed->completed[i], true);
    free(feed);

    pthread_mutex_lock(&queue->lock);
    queue->offlineActive = false;
    pthread_mutex_unlock(&queue->lock);
    return status;
}

OSStatus
AudioQueueDispose(AudioQueueRef handle, Boolean immediate)
{
    if (!handle)
        return FINCH_PARAM_ERROR;
    pthread_mutex_lock(&registryLock);
    UInt32 slot;
    AudioQueueRef queue = NULL;
    for (slot = 0; slot < FINCH_QUEUE_COUNT; slot++) {
        AudioQueueRef candidate = atomic_load_explicit(&queues[slot], memory_order_acquire);
        if (candidate == handle) {
            queue = candidate;
            pthread_mutex_lock(&queue->lock);
            break;
        }
    }
    if (!queue) {
        pthread_mutex_unlock(&registryLock);
        return FINCH_PARAM_ERROR;
    }
    if (queue->offlineActive || queue->notifying) {
        pthread_mutex_unlock(&queue->lock);
        pthread_mutex_unlock(&registryLock);
        return kAudioQueueErr_DisposalPending;
    }
    atomic_store_explicit(&queues[slot], NULL, memory_order_release);
    queue->signature = 0; /* (no more callbacks) */
    pthread_mutex_unlock(&registryLock);
    if (!immediate && queue->started && !queue->paused) {
        queue->disposing = true;
        atomic_store(&queue->ending, true);
        wake(queue);
        pthread_mutex_unlock(&queue->lock);
        return noErr;
    }
    queue->started = false;
    close_device(queue);
    pthread_mutex_unlock(&queue->lock);
    release_queue(queue);
    return noErr;
}

/* --- processing taps --- */

OSStatus
AudioQueueProcessingTapNew(AudioQueueRef handle, AudioQueueProcessingTapCallback callback,
    void *clientData, AudioQueueProcessingTapFlags flags, UInt32 *maxFrames,
    AudioStreamBasicDescription *format, AudioQueueProcessingTapRef *tap)
{
    if (tap)
        *tap = NULL;
    if (!tap || !callback)
        return FINCH_PARAM_ERROR;
    bool before = flags & kAudioQueueProcessingTap_PreEffects, after = flags & kAudioQueueProcessingTap_PostEffects;
    AudioQueueRef queue = lock_queue(handle);
    if (!queue)
        return FINCH_PARAM_ERROR;
    /* (an input queue has no effects, and Finch's leave its sound to the program) */
    OSStatus status = before == after || queue->isInput ? kAudioQueueErr_InvalidTapType :
        queue->started ? kAudioQueueErr_InvalidRunState : queue->tapCount == MAX_TAPS ? kAudioQueueErr_TooManyTaps : noErr;
    struct OpaqueAudioQueueProcessingTap *t = status ? NULL : calloc(1, sizeof *t);
    if (!status && !t)
        status = FINCH_MEMORY_ERROR;
    if (t) {
        t->owner = queue;
        t->callback = callback;
        t->clientData = clientData;
        t->flags = flags & (kAudioQueueProcessingTap_PreEffects | kAudioQueueProcessingTap_PostEffects |
            kAudioQueueProcessingTap_Siphon);
        planes(queue, &t->memory, calloc((size_t)CHUNK * queue->channels, 4), CHUNK, CHUNK);
        queue->taps[queue->tapCount++] = t;
        if (maxFrames)
            *maxFrames = CHUNK;
        if (format)
            *format = (AudioStreamBasicDescription){queue->format.mSampleRate, kAudioFormatLinearPCM,
                kAudioFormatFlagsNativeFloatPacked | kAudioFormatFlagIsNonInterleaved, 4, 1, 4, queue->channels, 32, 0};
        *tap = t;
    }
    unlock_queue(queue);
    return status;
}

static bool
has_tap(AudioQueueRef queue, AudioQueueProcessingTapRef tap)
{
    for (UInt32 i = 0; i < queue->tapCount; i++)
        if (queue->taps[i] == tap)
            return true;
    return false;
}

OSStatus
AudioQueueProcessingTapDispose(AudioQueueProcessingTapRef tap)
{
    /* (the queue it's of may be gone, and it with it) */
    AudioQueueRef queue = NULL;
    for (UInt32 i = 0; tap && i < FINCH_QUEUE_COUNT && !queue; i++) {
        AudioQueueRef candidate = lock_queue(atomic_load(&queues[i]));
        if (candidate && has_tap(candidate, tap))
            queue = candidate;
        else if (candidate)
            unlock_queue(candidate);
    }
    if (!queue)
        return kAudioQueueErr_InvalidTapContext;
    if (queue->started) {
        unlock_queue(queue);
        return kAudioQueueErr_InvalidRunState;
    }
    UInt32 left = 0;
    for (UInt32 i = 0; i < queue->tapCount; i++)
        if (queue->taps[i] != tap)
            queue->taps[left++] = queue->taps[i];
    queue->tapCount = left;
    unlock_queue(queue);
    free(tap->memory.list.mBuffers[0].mData);
    free(tap);
    return noErr;
}

OSStatus
AudioQueueProcessingTapGetSourceAudio(AudioQueueProcessingTapRef tap, UInt32 frames,
    AudioTimeStamp *time, AudioQueueProcessingTapFlags *flags, UInt32 *outFrames,
    AudioBufferList *data)
{
    if (outFrames)
        *outFrames = 0;
    if (!tap || !tap->active || !data)
        return kAudioQueueErr_InvalidTapContext;
    AudioQueueRef queue = tap->owner;
    if (frames > CHUNK || data->mNumberBuffers < queue->channels)
        return FINCH_PARAM_ERROR;
    float *memory = tap->memory.list.mBuffers[0].mData;
    UInt32 got = tap->flags & kAudioQueueProcessingTap_PreEffects ? produce(queue, tap->stage, frames, memory) :
        produce_after(queue, tap->stage, frames, memory);
    for (UInt32 c = 0; c < queue->channels; c++) {
        if (data->mBuffers[c].mData)
            memcpy(data->mBuffers[c].mData, memory + (size_t)c * CHUNK, got * 4);
        else
            data->mBuffers[c].mData = memory + (size_t)c * CHUNK;
        data->mBuffers[c].mDataByteSize = got * 4;
    }
    if (flags) {
        *flags = 0;
        if (!tap->sampleTime)
            *flags |= kAudioQueueProcessingTap_StartOfStream;
        if (got < frames && !queue->queueHead && atomic_load(&queue->ending))
            *flags |= kAudioQueueProcessingTap_EndOfStream;
    }
    if (outFrames)
        *outFrames = got;
    return noErr;
}

OSStatus
AudioQueueProcessingTapGetQueueTime(AudioQueueProcessingTapRef tap, Float64 *sampleTime, UInt32 *frames)
{
    if (!tap || !tap->active)
        return kAudioQueueErr_InvalidTapContext;
    AudioQueueRef queue = tap->owner;
    if (sampleTime)
        *sampleTime = time_of_frame(queue, atomic_load(&queue->written));
    if (frames)
        *frames = CHUNK;
    return noErr;
}
