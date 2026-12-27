/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What CoreAudio and finch-audiod say to each other (docs/design/AUDIO.md). */
#ifndef FINCH_AUDIO_PROTOCOL_H
#define FINCH_AUDIO_PROTOCOL_H
#include <CoreAudio/AudioHardware.h>
#include <mach/mach.h>
#include <stdatomic.h>
#include <stdint.h>

#define FINCH_AUDIO_SERVICE "com.apple.audio.audiohald"
/* Names a private server, for tests. */
#define FINCH_AUDIO_SERVICE_ENV "FINCH_AUDIO_SERVICE"
/* The service above is Finch's only where this file is: elsewhere it is macOS's own. */
#define FINCH_AUDIO_MARKER "/System/Library/Finch/LaunchDaemons/com.apple.audio.coreaudiod.plist"

#define FINCH_AUDIO_MESSAGE 0x46415544 /* requests; replies +1; property changes +2 */
#define FINCH_AUDIO_BYTES 16384
#define FINCH_AUDIO_VERSION 1

enum {
    FinchAudioConnect = 1,     /* port: where changes go; bytes: bundle ID -> port: the program's own */
    FinchAudioProperty,        /* flags; bytes: qualifier, then data */
    FinchAudioCreateAggregate, /* bytes: composition (plist) -> value: ID */
    FinchAudioDestroyAggregate,
    FinchAudioCreateTap,       /* bytes: description (plist) -> value: ID */
    FinchAudioDestroyTap,
    FinchAudioOpenIO,          /* object: device -> port: memory entry; value: its size */
    FinchAudioStartIO,         /* object: device; selector: directions used (1 output, 2 input) */
    FinchAudioStopIO,
    FinchAudioCloseIO,
    FinchAudioListen,          /* the program wants changes in the list of processes too */
    FinchAudioTest,            /* private servers only: selector 1 plugs the extra device in, 0 takes it out;
                                  3 grants audio capture, 2 takes that back */
};
enum { FinchAudioInfo, FinchAudioGet, FinchAudioSet }; /* a property request's mode */
/* What a value is: plain bytes, or a CF object as text or a binary plist. */
enum { FinchAudioRaw, FinchAudioString, FinchAudioPlist };

typedef struct {
    mach_msg_header_t header;
    mach_msg_body_t body;
    mach_msg_port_descriptor_t port;
    uint32_t op, object, selector, scope, element, mode;
    uint32_t qualifierSize, dataSize, capacity;
    uint8_t bytes[FINCH_AUDIO_BYTES];
} FinchAudioRequest;

typedef struct {
    mach_msg_header_t header;
    mach_msg_body_t body;
    mach_msg_port_descriptor_t port;
    int32_t status;
    uint32_t kind, settable, size;
    uint64_t value;
    uint8_t bytes[FINCH_AUDIO_BYTES];
} FinchAudioReply;

typedef struct {
    mach_msg_header_t header;
    uint32_t object;
    AudioObjectPropertyAddress address;
} FinchAudioChange;

/* A program's IO with a device: this, then the output ring, then the input ring (interleaved
   floats). Sample times are the device's. */
typedef struct {
    /* the server's; the first group is read under sequence (odd: being written) */
    _Atomic uint32_t sequence;
    uint32_t seed; /* another one: another timeline; positions start again */
    double zeroSample, ticksPerFrame, sampleRate;
    uint64_t zeroHost;
    uint32_t running;
    uint32_t ringFrames, outChannels, inChannels, safetyOut, safetyIn;
    uint64_t outOffset, inOffset;
    _Atomic int64_t inWritten;
    /* the program's */
    _Atomic uint32_t outSeed __attribute__((aligned(128)));
    _Atomic int64_t outStart, outWritten;
} FinchAudioShared;

#define FINCH_AUDIO_RING 32768 /* frames; a power of two */
#define FINCH_AUDIO_MAX_CHANNELS 64
#define FINCH_AUDIO_MAX_BUFFER 4096
#endif
