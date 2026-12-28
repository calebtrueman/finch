/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * A program's IO with a device: its IOProcs, called by one real-time thread for each device, a
 * buffer at a time, with the device's time; the rings the audio server mixes and fills
 * (docs/design/AUDIO.md); and the times of the device's clock.
 */
#include "HALInternal.h"
#include <Block.h>
#include <CoreAudio/AudioHardwareDeprecated.h>
#include <CoreAudio/HostTime.h>
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <mach/mach_vm.h>
#include <mach/thread_policy.h>
#include <math.h>
#include <pthread.h>
#include <stdlib.h>
#include <string.h>

#define MAX_STREAMS 32

typedef struct Proc {
    struct Proc *next;
    AudioDeviceIOProc proc;
    void *data;
    AudioDeviceIOBlock block;
    dispatch_queue_t queue;
    bool added; /* by AudioDeviceAddIOProc: named by the function itself */
    bool running;
    double from; /* the output sample time to start at (0: at once) */
    bool off[2][MAX_STREAMS]; /* output, input streams it doesn't use */
} Proc;

typedef struct {
    double zeroSample, ticks, rate;
    uint64_t zeroHost;
    uint32_t seed, running;
} Timeline;

typedef struct Engine {
    struct Engine *next;
    AudioObjectID device;
    pthread_mutex_t lock;  /* held through a cycle, so that a stopped IOProc has returned */
    int wanting; /* threads that wait for it */
    pthread_t caller;      /* the thread an IOProc is being called on */
    bool calling;
    Proc *procs;
    uint32_t bare;         /* starts without an IOProc */
    uint32_t frames;
    Float32 usage;
    UInt32 muted;
    bool active, reopen, threaded;
    dispatch_semaphore_t wake;
    FinchAudioShared *shared;
    mach_vm_size_t size;
    uint32_t outs, ins;
    AudioBufferList *lists[2]; /* output, input: a buffer for each stream */
    float *buffers[2][MAX_STREAMS];
    float *mix;
} Engine;

static pthread_mutex_t engines_lock = PTHREAD_MUTEX_INITIALIZER;
static Engine *engines; /* one for each device used; kept */

/* The device's engine; NULL if there's no such device. */
static Engine *
engine_of(AudioObjectID device, bool make)
{
    pthread_mutex_lock(&engines_lock);
    Engine *e = engines;
    while (e && e->device != device)
        e = e->next;
    pthread_mutex_unlock(&engines_lock);
    if (e || !make || !HALIsDevice(device))
        return e;
    e = calloc(1, sizeof *e);
    e->device = device;
    e->frames = 512;
    e->usage = 1;
    e->wake = dispatch_semaphore_create(0);
    pthread_mutex_init(&e->lock, NULL);
    pthread_mutex_lock(&engines_lock);
    Engine *other = engines;
    while (other && other->device != device)
        other = other->next;
    if (!other) {
        e->next = engines;
        engines = e;
    }
    pthread_mutex_unlock(&engines_lock);
    if (other) {
        free(e);
        return other;
    }
    return e;
}

static void
lock(Engine *e)
{
    __atomic_add_fetch(&e->wanting, 1, __ATOMIC_ACQ_REL);
    pthread_mutex_lock(&e->lock);
    __atomic_sub_fetch(&e->wanting, 1, __ATOMIC_ACQ_REL);
}

/* (An IOProc may stop or change its own device: it's in the lock already.) */
static bool
enter(Engine *e)
{
    if (__atomic_load_n(&e->calling, __ATOMIC_ACQUIRE) && pthread_equal(e->caller, pthread_self()))
        return false;
    lock(e);
    return true;
}

static void
leave(Engine *e, bool entered)
{
    if (entered)
        pthread_mutex_unlock(&e->lock);
}

/* --- time --- */

static bool
timeline(const Engine *e, Timeline *t)
{
    const FinchAudioShared *s = e->shared;
    if (!s)
        return false;
    for (int i = 0; i < 1000; i++) {
        uint32_t q = atomic_load_explicit(&s->sequence, memory_order_acquire);
        if (q & 1)
            continue;
        *t = (Timeline){s->zeroSample, s->ticksPerFrame, s->sampleRate, s->zeroHost, s->seed, s->running};
        atomic_thread_fence(memory_order_acquire);
        if (atomic_load_explicit(&s->sequence, memory_order_relaxed) == q)
            return t->running && t->ticks > 0;
    }
    return false;
}

static double
sample_at(const Timeline *t, uint64_t host)
{
    return t->zeroSample + (double)(int64_t)(host - t->zeroHost) / t->ticks;
}

static uint64_t
host_at(const Timeline *t, double sample)
{
    return t->zeroHost + (uint64_t)(int64_t)((sample - t->zeroSample) * t->ticks);
}

static AudioTimeStamp
stamp(const Timeline *t, double sample)
{
    return (AudioTimeStamp){.mSampleTime = sample, .mHostTime = host_at(t, sample), .mRateScalar = t->ticks * t->rate / AudioGetHostClockFrequency(),
                            .mFlags = kAudioTimeStampSampleHostTimeValid | kAudioTimeStampRateScalarValid};
}

/* --- the connection to the device --- */

static void
unmap(Engine *e)
{
    if (e->shared)
        mach_vm_deallocate(mach_task_self(), (mach_vm_address_t)e->shared, e->size);
    e->shared = NULL;
    for (int d = 0; d < 2; d++) {
        for (int i = 0; i < MAX_STREAMS; i++)
            free(e->buffers[d][i]), e->buffers[d][i] = NULL;
        free(e->lists[d]);
        e->lists[d] = NULL;
    }
    free(e->mix);
    e->mix = NULL;
}

static OSStatus
map(Engine *e)
{
    FinchAudioReply r;
    if (e->shared)
        return noErr;
    OSStatus error = HALRequest(FinchAudioOpenIO, 0, e->device, NULL, NULL, 0, NULL, 0, &r);
    if (error)
        return error == HALNoServer ? kAudioHardwareBadDeviceError : error;
    mach_vm_address_t at = 0;
    kern_return_t kr = mach_vm_map(mach_task_self(), &at, r.value, 0, VM_FLAGS_ANYWHERE, r.port.name, 0, false,
                                   VM_PROT_READ | VM_PROT_WRITE, VM_PROT_READ | VM_PROT_WRITE, VM_INHERIT_NONE);
    mach_port_deallocate(mach_task_self(), r.port.name);
    if (kr)
        return kAudioHardwareUnspecifiedError;
    e->shared = (FinchAudioShared *)at;
    e->size = r.value;
    e->outs = e->shared->outChannels;
    e->ins = e->shared->inChannels;
    for (int d = 0; d < 2; d++) {
        AudioObjectPropertyAddress a = {kAudioDevicePropertyStreamConfiguration,
                                        d ? kAudioObjectPropertyScopeInput : kAudioObjectPropertyScopeOutput, 0};
        if (HALRequest(FinchAudioProperty, FinchAudioGet, e->device, &a, NULL, 0, NULL, 0, &r) ||
            r.size > sizeof(AudioBufferList) + MAX_STREAMS * sizeof(AudioBuffer)) {
            unmap(e);
            return kAudioHardwareUnspecifiedError;
        }
        e->lists[d] = calloc(1, sizeof(AudioBufferList) + r.size);
        memcpy(e->lists[d], r.bytes, r.size);
        uint32_t channels = 0;
        for (UInt32 i = 0; i < e->lists[d]->mNumberBuffers; i++) {
            uint32_t n = e->lists[d]->mBuffers[i].mNumberChannels;
            channels += n;
            e->buffers[d][i] = calloc((size_t)FINCH_AUDIO_MAX_BUFFER * n, sizeof(float));
        }
        if (channels != (d ? e->ins : e->outs)) { /* (it changed in between) */
            unmap(e);
            return kAudioHardwareNotReadyError;
        }
    }
    e->mix = calloc((size_t)FINCH_AUDIO_MAX_BUFFER * (e->outs + 1), sizeof(float));
    return noErr;
}

/* What of the device the running IOProcs use: 1 output, 2 input. */
static uint32_t
directions(const Engine *e)
{
    uint32_t used = 0;
    for (const Proc *p = e->procs; p; p = p->next)
        for (int d = 0; p->running && d < 2; d++)
            for (UInt32 i = 0; e->lists[d] && i < e->lists[d]->mNumberBuffers; i++)
                if (!p->off[d][i])
                    used |= 1u << d;
    return used;
}

/* Whether what runs only takes sound in. That can be done late: what was heard stays in the ring for a while. */
static bool
listens(const Engine *e)
{
    return e->ins && e->shared && directions(e) == 2;
}

static OSStatus
connect_device(Engine *e)
{
    OSStatus error = map(e);
    if (error)
        return error;
    AudioObjectPropertyAddress a = {.mSelector = directions(e)};
    return HALRequest(FinchAudioStartIO, 0, e->device, &a, NULL, 0, NULL, 0, NULL);
}

/* --- a cycle --- */

static void
call(Engine *e, Proc *p, const AudioTimeStamp *now, const AudioBufferList *in, const AudioTimeStamp *inTime,
     AudioBufferList *out, const AudioTimeStamp *outTime)
{
    if (!p->block) {
        e->caller = pthread_self();
        __atomic_store_n(&e->calling, true, __ATOMIC_RELEASE);
        p->proc(e->device, now, in, inTime, out, outTime, p->data);
        __atomic_store_n(&e->calling, false, __ATOMIC_RELEASE);
        return;
    }
    void (^run)(void) = ^{
        e->caller = pthread_self();
        __atomic_store_n(&e->calling, true, __ATOMIC_RELEASE);
        p->block(now, in, inTime, out, outTime);
        __atomic_store_n(&e->calling, false, __ATOMIC_RELEASE);
    };
    if (p->queue)
        dispatch_sync(p->queue, run);
    else
        run();
}

static void
take_input(Engine *e, int64_t from, uint32_t frames)
{
    int64_t written = atomic_load_explicit(&e->shared->inWritten, memory_order_acquire);
    const float *ring = (const float *)((const char *)e->shared + e->shared->inOffset);
    bool deaf = atomic_load(&HALProcessDeaf);
    uint32_t first = 0;
    for (UInt32 s = 0; s < e->lists[1]->mNumberBuffers; s++) {
        uint32_t n = e->lists[1]->mBuffers[s].mNumberChannels;
        float *to = e->buffers[1][s];
        for (uint32_t i = 0; i < frames; i++, to += n) {
            int64_t at = from + i;
            if (at < 0 || at >= written || deaf)
                memset(to, 0, n * sizeof(float));
            else
                memcpy(to, ring + (size_t)(at & (FINCH_AUDIO_RING - 1)) * e->ins + first, n * sizeof(float));
        }
        first += n;
    }
}

static void
give_output(Engine *e, uint32_t seed, int64_t at, uint32_t frames)
{
    FinchAudioShared *s = e->shared;
    float *ring = (float *)((char *)s + s->outOffset);
    int64_t written = atomic_load_explicit(&s->outWritten, memory_order_relaxed);
    bool continues = atomic_load_explicit(&s->outSeed, memory_order_relaxed) == seed && written <= at &&
                     written > at - FINCH_AUDIO_RING / 2 && written > 0;
    if (!continues) {
        atomic_store(&s->outWritten, 0);
        atomic_store(&s->outStart, at);
        atomic_store(&s->outSeed, seed);
        written = at;
    }
    size_t frame = e->outs * sizeof(float);
    for (int64_t i = written; i < at; i++) /* (what a late cycle missed) */
        memset(ring + (size_t)(i & (FINCH_AUDIO_RING - 1)) * e->outs, 0, frame);
    uint32_t start = (uint32_t)(at & (FINCH_AUDIO_RING - 1)), first = FINCH_AUDIO_RING - start < frames ? FINCH_AUDIO_RING - start : frames;
    memcpy(ring + (size_t)start * e->outs, e->mix, first * frame);
    memcpy(ring, e->mix + (size_t)first * e->outs, (frames - first) * frame);
    atomic_store_explicit(&s->outWritten, at + frames, memory_order_release);
}

static void
cycle(Engine *e, const Timeline *t, double start)
{
    uint32_t frames = e->frames;
    double inAt = start - frames - e->shared->safetyIn, outAt = start + frames + e->shared->safetyOut;
    AudioTimeStamp now = stamp(t, sample_at(t, mach_absolute_time())), inTime = {0}, outTime = {0};
    if (e->ins) {
        inTime = stamp(t, inAt);
        take_input(e, (int64_t)inAt, frames);
    }
    if (e->outs)
        outTime = stamp(t, outAt);
    size_t samples = (size_t)frames * e->outs;
    memset(e->mix, 0, samples * sizeof(float));
    for (Proc *p = e->procs, *next; p; p = next) {
        next = p->next; /* (an IOProc may destroy itself) */
        if (!p->running || p->from > outAt)
            continue;
        for (int d = 0; d < 2; d++)
            for (UInt32 i = 0; i < e->lists[d]->mNumberBuffers; i++) {
                AudioBuffer *b = &e->lists[d]->mBuffers[i];
                b->mDataByteSize = frames * b->mNumberChannels * (UInt32)sizeof(float);
                b->mData = p->off[d][i] ? NULL : e->buffers[d][i];
                if (!d)
                    memset(e->buffers[d][i], 0, b->mDataByteSize);
            }
        call(e, p, &now, e->lists[1], &inTime, e->lists[0], &outTime);
        uint32_t first = 0;
        for (UInt32 s = 0; s < e->lists[0]->mNumberBuffers; s++) {
            const AudioBuffer *b = &e->lists[0]->mBuffers[s];
            const float *from = b->mData;
            for (uint32_t i = 0; from && i < frames; i++)
                for (uint32_t ch = 0; ch < b->mNumberChannels; ch++)
                    e->mix[(size_t)i * e->outs + first + ch] += from[(size_t)i * b->mNumberChannels + ch];
            first += b->mNumberChannels;
        }
    }
    if (e->muted || atomic_load(&HALProcessSilent))
        memset(e->mix, 0, samples * sizeof(float));
    if (e->outs && e->shared && !listens(e))
        give_output(e, t->seed, (int64_t)outAt, frames);
}

static void
changed(Engine *e, AudioObjectPropertySelector selector)
{
    AudioObjectID device = e->device;
    dispatch_async(HALNotificationQueue(), ^{
        AudioObjectPropertyAddress a = {selector, kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        HALNotify(device, &a);
    });
}

static void *
io_thread(void *arg)
{
    Engine *e = arg;
    pthread_setname_np("com.apple.audio.IOThread.client");
    double second = AudioGetHostClockFrequency();
    thread_time_constraint_policy_data_t policy = {(uint32_t)(second * 0.0106), (uint32_t)(second * 0.002), (uint32_t)(second * 0.0106), 1};
    mach_port_t self = mach_thread_self();
    thread_policy_set(self, THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&policy, THREAD_TIME_CONSTRAINT_POLICY_COUNT);
    mach_port_deallocate(mach_task_self(), self);
    for (;;) {
        dispatch_semaphore_wait(e->wake, DISPATCH_TIME_FOREVER);
        double next = 0;
        uint32_t seed = 0;
        for (;;) {
            Timeline t;
            pthread_mutex_lock(&e->lock);
            if (!e->active) {
                pthread_mutex_unlock(&e->lock);
                break;
            }
            if (e->reopen) { /* (the device's channels changed, or the server is another) */
                e->reopen = false;
                unmap(e);
                seed = 0;
                if (connect_device(e)) {
                    e->active = false;
                    e->bare = 0;
                    for (Proc *p = e->procs; p; p = p->next)
                        p->running = false;
                    pthread_mutex_unlock(&e->lock);
                    changed(e, kAudioDevicePropertyIOStoppedAbnormally);
                    changed(e, kAudioDevicePropertyDeviceIsRunning);
                    break;
                }
            }
            if (!timeline(e, &t)) {
                pthread_mutex_unlock(&e->lock);
                mach_wait_until(mach_absolute_time() + (uint64_t)(second * 0.005));
                continue;
            }
            uint64_t now = mach_absolute_time();
            if (t.seed != seed) {
                seed = t.seed;
                next = ceil(fmax(sample_at(&t, now), 0));
            }
            uint64_t due = host_at(&t, next);
            if (now < due) {
                pthread_mutex_unlock(&e->lock);
                mach_wait_until(due);
                continue;
            }
            double late = sample_at(&t, now) - next;
            if (late <= FINCH_AUDIO_RING / 2 && listens(e)) {
                /* nothing is lost, whether this thread or the server is behind */
                if (atomic_load_explicit(&e->shared->inWritten, memory_order_acquire) < (int64_t)(next - e->shared->safetyIn)) {
                    pthread_mutex_unlock(&e->lock);
                    mach_wait_until(now + (uint64_t)(second * 0.002));
                    continue;
                }
                late = 0;
            }
            if (late > e->frames) { /* (its sound would come after it was due) */
                next += ceil(late);
                changed(e, kAudioDeviceProcessorOverload);
            }
            uint32_t frames = e->frames;
            cycle(e, &t, next);
            /* (it took so long that the device had passed where its sound begins) */
            if (late <= frames && e->shared && e->outs && sample_at(&t, mach_absolute_time()) > next + frames + e->shared->safetyOut)
                changed(e, kAudioDeviceProcessorOverload);
            next += frames;
            pthread_mutex_unlock(&e->lock);
            /* A mutex goes to whoever asks first: when each cycle is late, this thread would always be the first, and
             * one that wants to stop the device would wait for ever. */
            for (int n = 0; n < 100 && __atomic_load_n(&e->wanting, __ATOMIC_ACQUIRE); n++)
                usleep(50);
        }
    }
    return NULL;
}

/* --- IOProcs --- */

static Proc *
proc_of(Engine *e, AudioDeviceIOProcID procID)
{
    for (Proc *p = e->procs; p; p = p->next)
        if (p->added ? p->proc == procID : (AudioDeviceIOProcID)(void *)p == procID)
            return p;
    return NULL;
}

static OSStatus
add(AudioObjectID device, const Proc *like, AudioDeviceIOProcID *outProcID)
{
    if (outProcID)
        *outProcID = NULL;
    Engine *e = engine_of(device, true);
    if (!e)
        return kAudioHardwareBadDeviceError;
    if (!like->proc && !like->block)
        return kAudioHardwareIllegalOperationError;
    Proc *p = calloc(1, sizeof *p);
    *p = *like;
    bool in = enter(e);
    Proc **last = &e->procs;
    while (*last)
        last = &(*last)->next;
    *last = p;
    leave(e, in);
    if (outProcID)
        *outProcID = (AudioDeviceIOProcID)(void *)p;
    return noErr;
}

OSStatus
AudioDeviceCreateIOProcID(AudioObjectID device, AudioDeviceIOProc proc, void *clientData, AudioDeviceIOProcID *outProcID)
{
    return add(device, &(Proc){.proc = proc, .data = clientData}, outProcID);
}

OSStatus
AudioDeviceCreateIOProcIDWithBlock(AudioDeviceIOProcID *outProcID, AudioObjectID device, dispatch_queue_t queue,
                                   AudioDeviceIOBlock block)
{
    Proc p = {.block = block ? Block_copy(block) : NULL, .queue = queue};
    if (queue)
        dispatch_retain(queue);
    OSStatus error = add(device, &p, outProcID);
    if (error) {
        if (p.block)
            Block_release(p.block);
        if (queue)
            dispatch_release(queue);
    }
    return error;
}

OSStatus
AudioDeviceAddIOProc(AudioDeviceID device, AudioDeviceIOProc proc, void *clientData)
{
    return add(device, &(Proc){.proc = proc, .data = clientData, .added = true}, NULL);
}

/* Starts or stops the device as what runs on it has changed (in the engine's lock). */
static OSStatus
settle(Engine *e)
{
    bool wanted = e->bare > 0;
    for (Proc *p = e->procs; p; p = p->next)
        wanted |= p->running;
    if (!wanted) {
        if (e->active) {
            e->active = false;
            HALRequest(FinchAudioStopIO, 0, e->device, NULL, NULL, 0, NULL, 0, NULL);
        }
        return noErr;
    }
    OSStatus error = connect_device(e);
    if (error || e->active)
        return error;
    e->active = true;
    e->reopen = false;
    if (!e->threaded) {
        pthread_t t;
        if (pthread_create(&t, NULL, io_thread, e))
            return kAudioHardwareUnspecifiedError;
        pthread_detach(t);
        e->threaded = true;
    }
    dispatch_semaphore_signal(e->wake);
    return noErr;
}

OSStatus
AudioDeviceDestroyIOProcID(AudioObjectID device, AudioDeviceIOProcID procID)
{
    Engine *e = engine_of(device, true);
    if (!e)
        return kAudioHardwareBadDeviceError;
    bool in = enter(e);
    Proc *p = proc_of(e, procID);
    if (p) {
        p->running = false;
        for (Proc **q = &e->procs; *q; q = &(*q)->next)
            if (*q == p) {
                *q = p->next;
                break;
            }
        settle(e);
    }
    leave(e, in);
    if (!p)
        return kAudioHardwareIllegalOperationError;
    /* (it may be what's calling this) */
    dispatch_async(HALNotificationQueue(), ^{
        if (p->block)
            Block_release(p->block);
        if (p->queue)
            dispatch_release(p->queue);
        free(p);
    });
    return noErr;
}

OSStatus AudioDeviceRemoveIOProc(AudioDeviceID device, AudioDeviceIOProc proc) { return AudioDeviceDestroyIOProcID(device, proc); }

static OSStatus
start(AudioObjectID device, AudioDeviceIOProcID procID, double from)
{
    Engine *e = engine_of(device, true);
    if (!e)
        return kAudioHardwareBadDeviceError;
    OSStatus error = kAudioHardwareIllegalOperationError;
    bool in = enter(e);
    Proc *p = procID ? proc_of(e, procID) : NULL;
    if (p) {
        bool was = p->running;
        p->running = true;
        p->from = from;
        error = settle(e);
        if (error)
            p->running = was;
    } else if (!procID) {
        e->bare++;
        error = settle(e);
        if (error)
            e->bare--;
    }
    leave(e, in);
    return error;
}

OSStatus AudioDeviceStart(AudioObjectID device, AudioDeviceIOProcID procID) { return start(device, procID, 0); }

OSStatus
AudioDeviceStop(AudioObjectID device, AudioDeviceIOProcID procID)
{
    Engine *e = engine_of(device, true);
    if (!e)
        return kAudioHardwareBadDeviceError;
    OSStatus error = noErr;
    bool in = enter(e);
    Proc *p = procID ? proc_of(e, procID) : NULL;
    if (p)
        p->running = false;
    else if (!procID && e->bare)
        e->bare--;
    else if (procID)
        error = kAudioHardwareIllegalOperationError;
    settle(e);
    leave(e, in);
    return error;
}

/* --- device time --- */

/* The running device's timeline: noErr, or why there's none. */
static OSStatus
running_timeline(AudioObjectID device, Timeline *t, uint32_t *frames, uint32_t *safety)
{
    Engine *e = engine_of(device, true);
    if (!e)
        return kAudioHardwareBadDeviceError;
    bool in = enter(e);
    bool ok = e->active && timeline(e, t);
    if (frames)
        *frames = e->frames, *safety = e->shared ? e->shared->safetyOut : 0;
    leave(e, in);
    return ok ? noErr : kAudioHardwareNotRunningError;
}

static void
fill(const Timeline *t, double sample, AudioTimeStamp *out)
{
    AudioTimeStampFlags wanted = out->mFlags;
    AudioTimeStamp all = stamp(t, sample);
    all.mFlags &= wanted;
    *out = all;
}

OSStatus
AudioDeviceGetCurrentTime(AudioObjectID device, AudioTimeStamp *outTime)
{
    Timeline t;
    OSStatus error = running_timeline(device, &t, NULL, NULL);
    if (error)
        return error;
    if (!outTime)
        return kAudioHardwareIllegalOperationError;
    fill(&t, sample_at(&t, mach_absolute_time()), outTime);
    return noErr;
}

static bool
sample_of(const Timeline *t, const AudioTimeStamp *time, double *sample)
{
    if (time->mFlags & kAudioTimeStampSampleTimeValid)
        *sample = time->mSampleTime;
    else if (time->mFlags & kAudioTimeStampHostTimeValid)
        *sample = sample_at(t, time->mHostTime);
    else
        return false;
    return true;
}

OSStatus
AudioDeviceTranslateTime(AudioObjectID device, const AudioTimeStamp *inTime, AudioTimeStamp *outTime)
{
    Timeline t;
    double sample;
    OSStatus error = running_timeline(device, &t, NULL, NULL);
    if (error)
        return error;
    if (!inTime || !outTime || !sample_of(&t, inTime, &sample))
        return kAudioHardwareIllegalOperationError;
    fill(&t, sample, outTime);
    return noErr;
}

OSStatus
AudioDeviceGetNearestStartTime(AudioObjectID device, AudioTimeStamp *time, UInt32 flags)
{
    Timeline t;
    uint32_t frames, safety;
    double sample;
    OSStatus error = running_timeline(device, &t, &frames, &safety);
    if (error)
        return error;
    if (!time || !sample_of(&t, time, &sample))
        return kAudioHardwareIllegalOperationError;
    double soonest = sample_at(&t, mach_absolute_time()) + 2.0 * frames + safety;
    *time = stamp(&t, ceil(fmax(sample, soonest)));
    return noErr;
}

OSStatus
AudioDeviceStartAtTime(AudioObjectID device, AudioDeviceIOProcID procID, AudioTimeStamp *time, UInt32 flags)
{
    Timeline t;
    double sample = 0;
    if (!time)
        return AudioDeviceStart(device, procID);
    /* The clock has to run for a time to mean something: started on its own first. */
    OSStatus error = start(device, NULL, 0);
    if (error)
        return error;
    error = running_timeline(device, &t, NULL, NULL);
    if (!error && !sample_of(&t, time, &sample))
        error = kAudioHardwareIllegalOperationError;
    if (!error) {
        *time = stamp(&t, ceil(sample));
        error = start(device, procID, ceil(sample));
    }
    AudioDeviceStop(device, NULL);
    return error;
}

OSStatus
AudioDeviceRead(AudioDeviceID device, const AudioTimeStamp *inStartTime, AudioBufferList *outData)
{
    return HALIsDevice(device) ? kAudioHardwareUnsupportedOperationError : kAudioHardwareBadDeviceError;
}

/* Older applications still use this SPI: other sound made quieter. Finch's server has no ducking. */
OSStatus
AudioDeviceDuck(AudioDeviceID device, Float32 duckedLevel, const AudioTimeStamp *startTime, Float32 rampDuration)
{
    return HALIsDevice(device) ? kAudioHardwareUnsupportedOperationError : kAudioHardwareBadDeviceError;
}

/* --- the program's own properties of a device --- */

static OSStatus
stream_usage(Engine *e, int direction, bool set, UInt32 *size, AudioHardwareIOProcStreamUsage *u)
{
    if (map(e))
        return kAudioHardwareUnspecifiedError;
    UInt32 n = e->lists[direction]->mNumberBuffers;
    UInt32 need = (UInt32)(offsetof(AudioHardwareIOProcStreamUsage, mStreamIsOn) + n * sizeof(UInt32));
    if (!u) {
        *size = need;
        return noErr;
    }
    if (*size < need)
        return kAudioHardwareBadPropertySizeError;
    Proc *p = proc_of(e, (AudioDeviceIOProcID)u->mIOProc);
    if (!p)
        return kAudioHardwareIllegalOperationError;
    for (UInt32 i = 0; i < n; i++) {
        if (set && i < u->mNumberStreams)
            p->off[direction][i] = !u->mStreamIsOn[i];
        else if (!set)
            u->mStreamIsOn[i] = !p->off[direction][i];
    }
    if (!set)
        u->mNumberStreams = n, *size = need;
    return set && p->running ? connect_device(e) : noErr;
}

OSStatus
HALDeviceProperty(AudioObjectID device, const AudioObjectPropertyAddress *a, bool set, UInt32 *size, void *data, bool *known,
                  Boolean *settable)
{
    *known = true;
    *settable = true;
    switch (a->mSelector) {
    case kAudioDevicePropertyBufferFrameSize:
    case kAudioDevicePropertyIOCycleUsage:
    case kAudioDevicePropertyProcessMute:
    case kAudioDevicePropertyIOProcStreamUsage:
        break;
    default:
        *known = false;
        return noErr;
    }
    Engine *e = engine_of(device, true);
    if (!e) {
        *known = false; /* (some other object: the server says) */
        return noErr;
    }
    OSStatus error = noErr;
    bool in = enter(e), told = false;
    if (a->mSelector == kAudioDevicePropertyIOProcStreamUsage) {
        error = stream_usage(e, a->mScope == kAudioObjectPropertyScopeInput, set, size, data);
    } else if (data && *size < 4) {
        error = kAudioHardwareBadPropertySizeError;
    } else if (data && set) {
        UInt32 v;
        Float32 f;
        memcpy(&v, data, 4);
        memcpy(&f, data, 4);
        if (a->mSelector == kAudioDevicePropertyBufferFrameSize) {
            v = v < 16 ? 16 : v > FINCH_AUDIO_MAX_BUFFER ? FINCH_AUDIO_MAX_BUFFER : v;
            told = v != e->frames;
            e->frames = v;
        } else if (a->mSelector == kAudioDevicePropertyProcessMute) {
            told = !v != !e->muted;
            e->muted = v != 0;
        } else if (f > 0 && f <= 1) {
            e->usage = f;
        } else {
            error = kAudioHardwareIllegalOperationError;
        }
    } else {
        if (data)
            memcpy(data, a->mSelector == kAudioDevicePropertyBufferFrameSize ? (void *)&e->frames
                         : a->mSelector == kAudioDevicePropertyProcessMute   ? (void *)&e->muted
                                                                             : (void *)&e->usage, 4);
        *size = 4;
    }
    leave(e, in);
    if (told)
        changed(e, a->mSelector);
    return error;
}

/* The server's news of a device (on the notification queue). */
void
HALDeviceChanged(AudioObjectID device, AudioObjectPropertySelector selector)
{
    Engine *e = engine_of(device, false);
    if (!e || (selector != kAudioDevicePropertyStreams && selector != kAudioDevicePropertyDeviceIsAlive))
        return;
    lock(e);
    if (e->active)
        e->reopen = true; /* (a device that's gone can't be opened, and the thread stops) */
    else
        unmap(e);
    pthread_mutex_unlock(&e->lock);
}

void
HALServerDied(void)
{
    pthread_mutex_lock(&engines_lock);
    Engine *all = engines;
    pthread_mutex_unlock(&engines_lock);
    for (Engine *e = all; e; e = e->next) {
        lock(e);
        if (e->active)
            e->reopen = true;
        else
            unmap(e);
        pthread_mutex_unlock(&e->lock);
    }
    static const AudioObjectPropertySelector news[] = {
        kAudioHardwarePropertyServiceRestarted, kAudioHardwarePropertyDevices, kAudioHardwarePropertyDefaultOutputDevice,
        kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultSystemOutputDevice};
    for (size_t i = 0; i < sizeof news / sizeof *news; i++) {
        AudioObjectPropertyAddress a = {news[i], kAudioObjectPropertyScopeGlobal, kAudioObjectPropertyElementMain};
        HALNotify(kAudioObjectSystemObject, &a);
    }
}
