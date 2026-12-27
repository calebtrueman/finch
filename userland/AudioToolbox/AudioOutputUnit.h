/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The device side of the output units (AudioOutputUnit.c), for AudioUnit.c. */
#ifndef FINCH_AUDIO_OUTPUT_UNIT_H
#define FINCH_AUDIO_OUTPUT_UNIT_H
#include <AudioToolbox/AudioToolbox.h>
#include <CoreAudio/AudioHardware.h>
#include <stdbool.h>

#define FINCH_HIDDEN __attribute__((visibility("hidden")))

/* (Finch's own) A HAL output unit that is on the default output device, and moves with it, until
   it is given a device: AVAudioEngine's. Set to 1 (UInt32, global). */
#define FINCH_FOLLOW_DEFAULT 'fdef'

struct FinchOutput;
/* What it needs of the unit it is part of. */
struct FinchOutputHost {
    void *unit;
    const UInt32 *maximumFrames;
    OSStatus (*notifyRender)(void *unit, AudioUnitRenderActionFlags *, const AudioTimeStamp *, UInt32 bus, UInt32 frames,
        AudioBufferList *);
    void (*notifyProperty)(void *unit, AudioUnitPropertyID, AudioUnitScope, AudioUnitElement);
};

FINCH_HIDDEN struct FinchOutput *_FinchOutputNew(OSType subtype, struct FinchOutputHost host);
FINCH_HIDDEN void _FinchOutputDispose(struct FinchOutput *);
FINCH_HIDDEN OSStatus _FinchOutputInitialize(struct FinchOutput *);
FINCH_HIDDEN void _FinchOutputUninitialize(struct FinchOutput *);
FINCH_HIDDEN OSStatus _FinchOutputStart(struct FinchOutput *);
FINCH_HIDDEN OSStatus _FinchOutputStop(struct FinchOutput *);
FINCH_HIDDEN bool _FinchOutputHasDevice(struct FinchOutput *);
FINCH_HIDDEN bool _FinchOutputRunning(struct FinchOutput *);
/* The input bus, from the unit's input callback. */
FINCH_HIDDEN OSStatus _FinchOutputRenderInput(struct FinchOutput *, UInt32 frames, AudioBufferList *);
/* The properties it has: kAudioUnitErr_InvalidProperty for those that are AudioUnit.c's. */
FINCH_HIDDEN OSStatus _FinchOutputPropertyInfo(struct FinchOutput *, AudioUnitPropertyID, AudioUnitScope, AudioUnitElement,
    UInt32 *size, Boolean *writable);
FINCH_HIDDEN OSStatus _FinchOutputGetProperty(struct FinchOutput *, AudioUnitPropertyID, AudioUnitScope, AudioUnitElement,
    void *data, UInt32 *size);
FINCH_HIDDEN OSStatus _FinchOutputSetProperty(struct FinchOutput *, AudioUnitPropertyID, AudioUnitScope, AudioUnitElement,
    const void *data, UInt32 size);
FINCH_HIDDEN Float32 _FinchOutputVolume(struct FinchOutput *, const Float32 *set);
#endif
