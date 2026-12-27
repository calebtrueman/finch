/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The device for a machine with no audio driver: an output with a real clock (the host's)
 * that discards what it's given, so that programs play as they would and end when they
 * should. For tests it can write the sound to a WAVE file (32-bit float) instead: from a
 * thread of its own, as a disk that is busy may not hold up the device's.
 */
#include "driver.h"
#include <CoreAudio/AudioHardware.h>
#include <dispatch/dispatch.h>
#include <mach/mach_time.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define FIFO (1u << 21) /* samples: ten seconds and more of stereo */

typedef struct {
    uint64_t started;
    double rate;
    const char *path;
    FILE *file;
    uint32_t bytes;
    FinchAudioDriver *driver;
    float *fifo; /* the device's thread puts sound in, the writer takes it out */
    _Atomic uint64_t put, taken;
    dispatch_semaphore_t more;
} Null;

static const double null_rates[] = {44100, 48000, 88200, 96000, 0};

static void
le32(uint8_t *p, uint32_t v)
{
    for (int i = 0; i < 4; i++)
        p[i] = (uint8_t)(v >> (8 * i));
}

/* The header, for the sound so far; the file goes on after what it holds. */
static void
write_header(FinchAudioDriver *d, Null *n)
{
    uint32_t frame = d->outChannels * 4;
    uint8_t h[44] = "RIFF\0\0\0\0WAVEfmt \x10\0\0\0\x03";
    le32(h + 4, 36 + n->bytes);
    h[22] = (uint8_t)d->outChannels;
    le32(h + 24, (uint32_t)n->rate);
    le32(h + 28, (uint32_t)n->rate * frame);
    h[32] = (uint8_t)frame;
    h[34] = 32;
    memcpy(h + 36, "data", 4);
    le32(h + 40, n->bytes);
    fseek(n->file, 0, SEEK_SET);
    fwrite(h, 1, sizeof h, n->file);
    fseek(n->file, 0, SEEK_END);
    fflush(n->file);
}

static void *
writer(void *arg)
{
    Null *n = arg;
    pthread_setname_np("org.finch.audio.recording");
    for (;;) {
        dispatch_semaphore_wait(n->more, DISPATCH_TIME_FOREVER);
        uint64_t taken = atomic_load_explicit(&n->taken, memory_order_relaxed);
        uint64_t put = atomic_load_explicit(&n->put, memory_order_acquire);
        if (taken == put)
            continue;
        for (uint64_t at = taken; at < put;) {
            size_t from = at % FIFO, count = put - at < FIFO - from ? put - at : FIFO - from;
            if (n->file)
                n->bytes += (uint32_t)(fwrite(n->fifo + from, 4, count, n->file) * 4);
            at += count;
        }
        if (n->file)
            write_header(n->driver, n);
        atomic_store_explicit(&n->taken, put, memory_order_release);
    }
    return NULL;
}

static bool
null_start(FinchAudioDriver *d, double rate)
{
    Null *n = d->context;
    n->started = mach_absolute_time();
    if (n->path && (!n->file || rate != n->rate)) { /* (another rate: the file starts again) */
        while (atomic_load_explicit(&n->taken, memory_order_acquire) != atomic_load(&n->put))
            usleep(1000); /* (the device is stopped, so there is an end to it) */
        if (n->file)
            fclose(n->file);
        n->bytes = 0;
        n->rate = rate;
        if ((n->file = fopen(n->path, "wb")))
            write_header(d, n);
    }
    n->rate = rate;
    return true;
}

static void
null_stop(FinchAudioDriver *d)
{
    (void)d;
}

static void
null_time(FinchAudioDriver *d, double *sample, uint64_t *host)
{
    *sample = 0;
    *host = ((Null *)d->context)->started;
}

static void
null_write(FinchAudioDriver *d, int64_t at, uint32_t frames, const float *samples)
{
    Null *n = d->context;
    (void)at;
    if (!n->fifo)
        return;
    uint64_t put = atomic_load_explicit(&n->put, memory_order_relaxed);
    size_t count = (size_t)frames * d->outChannels;
    if (put + count - atomic_load_explicit(&n->taken, memory_order_acquire) > FIFO)
        return; /* (a disk that stood still for ten seconds: this is lost to the file) */
    for (size_t i = 0; i < count; i++)
        n->fifo[(put + i) % FIFO] = samples[i];
    atomic_store_explicit(&n->put, put + count, memory_order_release);
    dispatch_semaphore_signal(n->more);
}

FinchAudioDriver *
null_driver(const char *uid, const char *name, const char *record)
{
    FinchAudioDriver *d = calloc(1, sizeof *d);
    Null *n = calloc(1, sizeof *n);
    n->path = record;
    *d = (FinchAudioDriver){
        .uid = uid, .model = "org.finch.audio.null", .name = name, .maker = "Finch",
        .transport = kAudioDeviceTransportTypeVirtual, .outTerminal = kAudioStreamTerminalTypeUnknown,
        .outChannels = 2, .clockDomain = 1, .rates = null_rates, .context = n,
        .start = null_start, .stop = null_stop, .time = null_time, .write = null_write,
    };
    n->driver = d;
    pthread_t t;
    if (record && (n->fifo = calloc(FIFO, sizeof(float)))) {
        n->more = dispatch_semaphore_create(0);
        if (pthread_create(&t, NULL, writer, n))
            free(n->fifo), n->fifo = NULL;
        else
            pthread_detach(t);
    }
    return d;
}
