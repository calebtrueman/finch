/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The device for a machine with no audio driver: an output with a real clock (the host's)
 * that discards what it's given, so that programs play as they would and end when they
 * should. For tests it can write the sound to a WAVE file (32-bit float) instead.
 */
#include "driver.h"
#include <CoreAudio/AudioHardware.h>
#include <mach/mach_time.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

typedef struct {
    uint64_t started;
    double rate;
    const char *path;
    FILE *file;
    uint32_t bytes;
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

static bool
null_start(FinchAudioDriver *d, double rate)
{
    Null *n = d->context;
    n->started = mach_absolute_time();
    if (n->path && (!n->file || rate != n->rate)) { /* (another rate: the file starts again) */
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
    Null *n = d->context;
    if (n->file)
        write_header(d, n);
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
    if (n->file)
        n->bytes += (uint32_t)(fwrite(samples, 4, (size_t)frames * d->outChannels, n->file) * 4);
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
    return d;
}
