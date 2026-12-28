/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The mixer: a real-time thread for each device that runs. Every BLOCK frames it adds up
 * what programs have put in their rings for the block that's due next, scales it and gives
 * it to the driver; then it fills the input rings with what the device and the taps heard.
 */
#include "internal.h"
#include <mach/mach_time.h>
#include <mach/thread_policy.h>
#include <math.h>
#include <string.h>

os_unfair_lock io_lock = OS_UNFAIR_LOCK_INIT;

double
ticks_per_second(void)
{
    static mach_timebase_info_data_t t;
    if (!t.denom)
        mach_timebase_info(&t);
    return 1e9 * t.denom / t.numer;
}

static uint64_t
host_of(const Clock *c, double sample)
{
    double ticks = (sample - c->zeroSample) * c->ticks;
    return ticks < 0 && (uint64_t)-ticks > c->zeroHost ? 0 : c->zeroHost + (uint64_t)(int64_t)ticks;
}

/* The sample time in clock b of a sample time in clock a: they meet in host time. */
static double
translate(const Clock *a, const Clock *b, double sample)
{
    double apart = (double)(int64_t)(a->zeroHost - b->zeroHost);
    return b->zeroSample + (apart + (sample - a->zeroSample) * a->ticks) / b->ticks;
}

void
publish(Context *c)
{
    FinchAudioShared *s = c->shared;
    const Clock *k = &c->device->main->clock;
    uint32_t q = atomic_load_explicit(&s->sequence, memory_order_relaxed) | 1;
    atomic_store_explicit(&s->sequence, q, memory_order_relaxed);
    atomic_thread_fence(memory_order_release);
    s->seed = k->seed;
    s->zeroSample = k->zeroSample;
    s->ticksPerFrame = k->ticks;
    s->zeroHost = k->zeroHost;
    s->sampleRate = c->device->main->rate;
    s->running = c->device->main->running;
    atomic_store_explicit(&s->sequence, q + 1, memory_order_release);
}

/* --- reading programs' rings --- */

/* What of the ring holds sound: [*from, *to). The program writes these, so they may be anything. */
static bool
ring_range(const Context *c, int64_t *from, int64_t *to)
{
    FinchAudioShared *s = c->shared;
    int64_t written = atomic_load_explicit(&s->outWritten, memory_order_acquire);
    int64_t start = atomic_load_explicit(&s->outStart, memory_order_relaxed);
    if (atomic_load_explicit(&s->outSeed, memory_order_relaxed) != c->device->main->clock.seed)
        return false;
    if (written <= 0 || written > INT64_MAX / 4 || start < 0 || start >= written)
        return false;
    *to = written;
    *from = start > written - FINCH_AUDIO_RING ? start : written - FINCH_AUDIO_RING;
    return true;
}

/* Adds channels [first, first + count) of a ring, [at, at + frames) in clock's time, to out
   (stride channels wide). Another clock's time is read between the samples. */
static void
add_ring(const Context *c, const Clock *clock, int64_t at, uint32_t frames, uint32_t first, uint32_t count, float *out,
         uint32_t stride)
{
    int64_t from, to;
    if (!ring_range(c, &from, &to))
        return;
    const float *ring = (const float *)((const char *)c->shared + c->outOffset);
    const Clock *own = &c->device->main->clock;
    const uint32_t mask = FINCH_AUDIO_RING - 1;
    if (own == clock) {
        int64_t a = at > from ? at : from, b = at + frames < to ? at + frames : to;
        for (int64_t i = a; i < b; i++) {
            const float *in = ring + (size_t)((uint64_t)i & mask) * c->outs + first;
            float *o = out + (size_t)(i - at) * stride;
            for (uint32_t ch = 0; ch < count; ch++)
                o[ch] += in[ch];
        }
        return;
    }
    double position = translate(clock, own, (double)at), step = clock->ticks / own->ticks;
    if (!isfinite(position) || fabs(position) > 1e15 || !(step > 0.01 && step < 100))
        return;
    /* a sinc of 16 zero crossings each side in a Blackman window, cut off at the lower rate */
    double cut = step > 1 ? 1 / step : 1;
    int half = (int)fmin(ceil(16 / cut), 128);
    for (uint32_t i = 0; i < frames; i++) {
        double p = position + i * step;
        int64_t k = (int64_t)floor(p);
        double fraction = p - (double)k;
        float *o = out + (size_t)i * stride;
        for (int t = 1 - half; t <= half; t++) {
            int64_t n = k + t;
            if (n < from || n >= to)
                continue;
            double x = t - fraction, w = M_PI * x / half, y = M_PI * x * cut;
            double g = (fabs(y) < 1e-9 ? 1 : sin(y) / y) * cut * (0.42 + 0.5 * cos(w) + 0.08 * cos(2 * w));
            const float *in = ring + (size_t)((uint64_t)n & mask) * c->outs + first;
            for (uint32_t ch = 0; ch < count; ch++)
                o[ch] += (float)(g * in[ch]);
        }
    }
}

/* --- taps --- */

bool
tap_selects(const Tap *t, const Context *c)
{
    bool listed = false;
    for (uint32_t i = 0; i < t->processCount && !listed; i++)
        listed = t->processes[i] == c->process;
    for (uint32_t i = 0; i < t->bundleCount && !listed; i++)
        listed = c->bundle[0] && !strcmp(t->bundles[i], c->bundle);
    return listed != t->exclusive;
}

static bool
muted_by_tap(const Context *c)
{
    for (const Tap *t = taps; t; t = t->next) {
        if (!t->mute || !tap_selects(t, c) || (!t->others && t->process != c->process))
            continue;
        if (t->mute == 1)
            return true;
        for (const Context *r = contexts; r; r = r->next)
            for (uint32_t i = 0; r->input && i < r->device->partCount; i++)
                if (r->device->parts[i].tap == t)
                    return true;
    }
    return false;
}

/* Adds what a tap heard during [at, at + frames) of clock to out, for a reader: of other programs
   only if it may. (Looked at for each block, as what a tap selects can change at any time.) */
static void
add_tap(const Tap *t, const Context *reader, const Clock *clock, int64_t at, uint32_t frames, float *out, uint32_t stride)
{
    static __thread float part[BLOCK * FINCH_AUDIO_MAX_CHANNELS];
    for (const Context *c = contexts; c; c = c->next) {
        if ((!c->output && !c->draining) || !tap_selects(t, c) || (!reader->others && c->process != reader->process))
            continue;
        /* the channels it sends to the tap's device, or all of them */
        uint32_t first = 0, count = c->outs;
        if (t->device && t->device != c->device) {
            count = 0;
            for (uint32_t i = 0; i < c->device->partCount; i++)
                if (c->device->parts[i].device == t->device)
                    first = c->device->parts[i].outFirst, count = c->device->parts[i].outs;
        }
        if (!count)
            continue;
        memset(part, 0, (size_t)frames * count * sizeof(float));
        add_ring(c, clock, at, frames, first, count, part, count);
        for (uint32_t i = 0; i < frames; i++) {
            const float *in = part + (size_t)i * count;
            float *o = out + (size_t)i * stride;
            if (!t->mixdown) {
                for (uint32_t ch = 0; ch < count && ch < t->channels; ch++)
                    o[ch] += in[ch];
            } else if (t->mono) {
                float sum = 0;
                for (uint32_t ch = 0; ch < count; ch++)
                    sum += in[ch];
                o[0] += sum / count;
            } else if (count == 1) {
                o[0] += in[0], o[1] += in[0];
            } else {
                for (uint32_t ch = 0; ch < count; ch++) /* (left and right in turn) */
                    o[ch & 1] += in[ch];
            }
        }
    }
}

/* --- a block --- */

static void
mix_output(Device *d, int64_t at, float *mix)
{
    uint32_t outs = d->driver->outChannels;
    memset(mix, 0, (size_t)BLOCK * outs * sizeof(float));
    for (Context *c = contexts; c; c = c->next) {
        if ((!c->output && !c->draining) || (d->hog != -1 && d->hog != c->pid) || muted_by_tap(c))
            continue;
        if (c->device == d) {
            add_ring(c, &d->clock, at, BLOCK, 0, outs, mix, outs);
            continue;
        }
        for (uint32_t i = 0; i < c->device->partCount; i++) {
            const Part *p = &c->device->parts[i];
            if (p->device == d && p->outs)
                add_ring(c, &d->clock, at, BLOCK, p->outFirst, p->outs, mix, outs);
        }
    }
    if (!d->driver->setGain && (d->gain != 1 || d->lastGain != 1)) {
        float g = d->lastGain, step = (d->gain - g) / BLOCK; /* (a ramp: no clicks) */
        for (uint32_t i = 0; i < BLOCK; i++) {
            g += step;
            for (uint32_t ch = 0; ch < outs; ch++)
                mix[i * outs + ch] *= i == BLOCK - 1 ? d->gain : g;
        }
        d->lastGain = d->gain;
    }
    d->driver->write(d->driver, at, BLOCK, mix);
}

/* Fills [at, at + BLOCK), which is over, of the rings that listen on this device's clock. */
static void
fill_inputs(Device *d, int64_t at, float *heard)
{
    if (d->ins)
        d->driver->read(d->driver, at, BLOCK, heard);
    for (Context *c = contexts; c; c = c->next) {
        if (!c->input || !c->ins || c->device->main != d)
            continue;
        float *ring = (float *)((char *)c->shared + c->inOffset);
        float *block = ring + (size_t)((uint64_t)at & (FINCH_AUDIO_RING - 1)) * c->ins; /* (BLOCK divides the ring) */
        memset(block, 0, (size_t)BLOCK * c->ins * sizeof(float));
        if (!c->silent) {
            const Device *a = c->device;
            if (a == d)
                memcpy(block, heard, (size_t)BLOCK * c->ins * sizeof(float));
            for (uint32_t i = 0; i < a->partCount; i++) {
                const Part *p = &a->parts[i];
                if (p->tap)
                    add_tap(p->tap, c, &d->clock, at, BLOCK, block + p->inFirst, c->ins);
                else if (p->device == d)
                    for (uint32_t f = 0; f < BLOCK; f++)
                        memcpy(block + (size_t)f * c->ins + p->inFirst, heard + (size_t)f * d->ins, p->ins * sizeof(float));
            }
        }
        atomic_store_explicit(&c->shared->inWritten, at + BLOCK, memory_order_release);
    }
}

/* What listens finds silence where nothing was heard, not what the rings had the last time round. */
static void
forget_inputs(Device *d)
{
    for (Context *c = contexts; c; c = c->next)
        if (c->input && c->ins && c->device->main == d)
            memset((char *)c->shared + c->inOffset, 0, (size_t)FINCH_AUDIO_RING * c->ins * sizeof(float));
}

static bool
uses(const Context *c, const Device *d)
{
    if (c->device->main == d)
        return true;
    for (uint32_t i = 0; i < c->device->partCount; i++)
        if (c->device->parts[i].device == d)
            return true;
    return false;
}

/* A context that stopped goes on until its last sound is out. */
static void
end_drained(Device *d, int64_t mixed)
{
    bool ended = false;
    for (Context *c = contexts; c; c = c->next)
        if (c->draining && c->device->main == d && mixed >= c->drainTo + (c->device == d ? 0 : SAFETY_FAR)) {
            c->draining = false;
            ended = true;
        }
    if (ended)
        context_drained();
}

static void
make_realtime(void)
{
    double s = ticks_per_second();
    thread_time_constraint_policy_data_t p = {
        .period = (uint32_t)(s * BLOCK / 48000),
        .computation = (uint32_t)(s * 0.001),
        .constraint = (uint32_t)(s * 0.003),
        .preemptible = 1,
    };
    mach_port_t self = mach_thread_self();
    thread_policy_set(self, THREAD_TIME_CONSTRAINT_POLICY, (thread_policy_t)&p, THREAD_TIME_CONSTRAINT_POLICY_COUNT);
    mach_port_deallocate(mach_task_self(), self);
}

static void
update_clock(Device *d)
{
    double sample;
    uint64_t host;
    d->driver->time(d->driver, &sample, &host);
    if (sample == d->clock.zeroSample && host == d->clock.zeroHost)
        return;
    if (sample > d->clock.zeroSample && host > d->clock.zeroHost)
        d->clock.ticks = (double)(host - d->clock.zeroHost) / (sample - d->clock.zeroSample);
    d->clock.zeroSample = sample;
    d->clock.zeroHost = host;
    for (Context *c = contexts; c; c = c->next)
        if (c->device->main == d)
            publish(c);
}

static void *
device_thread(void *arg)
{
    Device *d = arg;
    static __thread float mix[BLOCK * FINCH_AUDIO_MAX_CHANNELS], heard[BLOCK * FINCH_AUDIO_MAX_CHANNELS];
    pthread_setname_np("org.finch.audio.device");
    make_realtime();
    for (;;) {
        dispatch_semaphore_wait(d->wake, DISPATCH_TIME_FOREVER);
        int64_t next = 0;
        uint32_t seed = 0;
        for (;;) {
            os_unfair_lock_lock(&io_lock);
            if (!d->running) {
                os_unfair_lock_unlock(&io_lock);
                break;
            }
            if (d->clock.seed != seed)
                seed = d->clock.seed, next = 0;
            uint64_t due = host_of(&d->clock, (double)(next - BLOCK));
            uint64_t now = mach_absolute_time();
            if (now < due) {
                os_unfair_lock_unlock(&io_lock);
                mach_wait_until(due);
                continue; /* (what's running may have changed meanwhile) */
            }
            update_clock(d);
            /* (far behind, as after sleep: what's past is lost) */
            double late = (double)(now - due) / d->clock.ticks;
            if (late > FINCH_AUDIO_RING / 2) {
                next += (int64_t)late / BLOCK * BLOCK;
                forget_inputs(d);
            }
            if (d->driver->outChannels)
                mix_output(d, next, mix);
            if (next >= 2 * BLOCK)
                fill_inputs(d, next - 2 * BLOCK, heard);
            next += BLOCK;
            end_drained(d, next);
            os_unfair_lock_unlock(&io_lock);
        }
    }
    return NULL;
}

/* --- starting and stopping (the main thread) --- */

static bool
start_driver(Device *d) /* under io_lock */
{
    if (!d->driver->start(d->driver, d->rate))
        return false;
    d->clock.seed++;
    d->clock.ticks = ticks_per_second() / d->rate;
    d->driver->time(d->driver, &d->clock.zeroSample, &d->clock.zeroHost);
    d->running = true;
    return true;
}

bool
device_start(Device *d)
{
    if (d->running)
        return true;
    if (!d->threaded) {
        pthread_t t;
        d->wake = dispatch_semaphore_create(0);
        if (pthread_create(&t, NULL, device_thread, d))
            return false;
        pthread_detach(t);
        d->threaded = true;
    }
    os_unfair_lock_lock(&io_lock);
    d->lastGain = d->gain;
    bool ok = start_driver(d);
    os_unfair_lock_unlock(&io_lock);
    if (ok)
        dispatch_semaphore_signal(d->wake);
    return ok;
}

void
device_stop(Device *d)
{
    os_unfair_lock_lock(&io_lock);
    bool used = false;
    for (Context *c = contexts; c && !used; c = c->next)
        used = (c->output || c->input || c->draining) && uses(c, d);
    if (!used && d->running) {
        d->running = false;
        d->driver->stop(d->driver);
        for (Context *c = contexts; c; c = c->next)
            if (c->device->main == d)
                publish(c);
    }
    os_unfair_lock_unlock(&io_lock);
}

bool
device_set_rate(Device *d, double rate)
{
    os_unfair_lock_lock(&io_lock);
    d->rate = rate;
    bool ok = true;
    if (d->running) {
        d->driver->stop(d->driver);
        ok = start_driver(d);
        d->running = ok;
        for (Context *c = contexts; c; c = c->next)
            if (c->device->main == d) {
                c->draining = false;
                publish(c);
            }
    }
    os_unfair_lock_unlock(&io_lock);
    return ok;
}
