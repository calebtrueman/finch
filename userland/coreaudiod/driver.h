/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What an audio driver gives finch-audiod, and what it's asked for (docs/design/AUDIO.md).
 * A driver fills a FinchAudioDriver for each device it finds and calls audio_device_add on
 * the main thread. start, stop and setRate come from the main thread; time, write and read
 * from the device's own real-time thread, between start and stop only: they may not block.
 */
#ifndef FINCH_AUDIO_DRIVER_H
#define FINCH_AUDIO_DRIVER_H
#include <stdbool.h>
#include <stdint.h>

typedef struct FinchAudioDriver FinchAudioDriver;
struct FinchAudioDriver {
    /* what the device is; not changed after audio_device_add */
    const char *uid, *model, *name, *maker;
    uint32_t transport;      /* kAudioDeviceTransportType... */
    uint32_t outTerminal, inTerminal;
    uint32_t outChannels, inChannels;
    uint32_t outLatency, inLatency; /* frames, beyond the block handed over */
    uint32_t clockDomain;    /* devices with the same one never drift apart; 0: not known */
    const double *rates;     /* ends with 0 */
    bool hardware;           /* preferred to one that isn't, as the default */
    void *context;

    bool (*start)(FinchAudioDriver *, double rate);
    void (*stop)(FinchAudioDriver *);
    /* The last sample time whose host time is known, and that host time. Counts from 0 at start. */
    void (*time)(FinchAudioDriver *, double *sample, uint64_t *host);
    /* Interleaved floats for [at, at + frames), at most a safety offset ahead of the clock. */
    void (*write)(FinchAudioDriver *, int64_t at, uint32_t frames, const float *samples);
    /* What came in during [at, at + frames), which is over. */
    void (*read)(FinchAudioDriver *, int64_t at, uint32_t frames, float *samples);
    /* Volume (0 to 1, linear gain) in hardware; NULL: the server scales the samples. */
    void (*setGain)(FinchAudioDriver *, float gain);
};

struct Device;
struct Device *audio_device_add(FinchAudioDriver *);
void audio_device_remove(struct Device *);

/* null.c: the device with no hardware. record: a WAVE file to write what it's given to, or NULL. */
FinchAudioDriver *null_driver(const char *uid, const char *name, const char *record);
#endif
