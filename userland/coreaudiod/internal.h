/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* finch-audiod's own structures. Objects belong to the main thread; what a device's thread
   reads as well (contexts, clocks, gains, taps' choices) changes only under io_lock. */
#ifndef FINCH_AUDIOD_INTERNAL_H
#define FINCH_AUDIOD_INTERNAL_H
#include "FinchAudioProtocol.h"
#include "driver.h"
#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#include <os/lock.h>
#include <pthread.h>

#define BLOCK 256    /* frames the server mixes at a time */
#define SAFETY 512   /* how far ahead of its due time a program's sound must be in its ring */
#define SAFETY_FAR 1024 /* the same when a part goes to a device with another clock */
#define MAX_PARTS 16

typedef struct {
    double zeroSample, ticks; /* host ticks per frame */
    uint64_t zeroHost;
    uint32_t seed;
} Clock;

typedef struct {
    AudioObjectID id;
    bool input;
    uint32_t channels, first; /* first: its channel in the device, from 0 */
} Stream;

/* A program connected to the server, and its process object. */
typedef struct Client {
    struct Client *next;
    AudioObjectID id;
    pid_t pid;
    audit_token_t token;
    char bundle[256];
    mach_port_t port;   /* receive: its requests */
    mach_port_t notify; /* send: property changes */
    bool processes;     /* it listens to changes in processes */
} Client;

typedef struct Tap {
    struct Tap *next;
    AudioObjectID id;
    pid_t owner;        /* whose it is; it goes with that program */
    Client *client;
    bool private, exclusive, mono, mixdown;
    int mute;           /* CATapMuteBehavior */
    AudioObjectID process; /* its program */
    bool others;        /* it may act on other programs */
    char uid[64], name[256];
    CFDictionaryRef description;
    struct Device *device; /* only what goes to this one (NULL: any) */
    AudioObjectID processes[64];
    uint32_t processCount;
    char bundles[16][256];
    uint32_t bundleCount;
    uint32_t channels;
} Tap;

typedef struct {
    AudioObjectID id;       /* the AudioSubDevice or AudioSubTap */
    struct Device *device;
    Tap *tap;
    uint32_t outFirst, outs, inFirst, ins;
} Part;

typedef struct Device {
    struct Device *next;
    AudioObjectID id, volumeID, muteID;
    char uid[256], name[256], model[128], maker[64];
    FinchAudioDriver *driver; /* NULL: an aggregate */
    double rate;
    float volume;
    bool mute;
    pid_t hog;
    Stream streams[MAX_PARTS * 2];
    uint32_t streamCount, outs, ins;
    uint32_t safety;
    /* the running device */
    bool running, threaded;
    Clock clock;
    float gain, lastGain;
    dispatch_semaphore_t wake;
    /* an aggregate */
    bool private;
    Client *client;
    CFDictionaryRef composition;
    struct Device *main; /* whose clock it has; a plain device's is itself */
    Part parts[MAX_PARTS];
    uint32_t partCount;
} Device;

/* A program's IO with a device. */
typedef struct Context {
    struct Context *next;
    Client *client;  /* NULL: gone, and only its last sound is left */
    AudioObjectID process;
    pid_t pid;
    char bundle[256];
    Device *device;
    FinchAudioShared *shared;
    mach_vm_size_t size;
    mach_port_t entry;
    uint64_t outOffset, inOffset;
    uint32_t outs, ins;
    bool output, input, draining, silent;
    bool others; /* its taps may hear other programs */
    int64_t drainTo;
} Context;

extern os_unfair_lock io_lock;
extern Device *devices;
extern Context *contexts;
extern Tap *taps;
extern Client *clients;

/* mixer.c */
double ticks_per_second(void);
bool device_start(Device *);         /* main thread */
void device_stop(Device *);
bool device_set_rate(Device *, double rate);
void publish(Context *);             /* its device's timeline, into its shared memory; under io_lock */
bool tap_selects(const Tap *, const Context *);
/* server.c */
void context_drained(void);          /* any thread: a draining context has ended */
#endif
