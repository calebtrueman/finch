/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * How AVFoundation runs an audio processing tap. One owner at a time has it: another's
 * preparing takes it away, after which what the first asks does nothing.
 */
#ifndef FINCH_MTAUDIOPROCESSINGTAP_INTERNAL_H
#define FINCH_MTAUDIOPROCESSINGTAP_INTERNAL_H

#include <MediaToolbox/MediaToolbox.h>

/* Gives the next frames, as separate floats a channel: how many it had, and when they start. */
typedef CMItemCount (^MTFinchTapSource)(CMItemCount frames, float *const *channels, CMTime *startOut);

/* The tap is told the format it gets (floats, a buffer a channel), and no longer to expect any. */
extern OSStatus _MTFinchTapPrepare(MTAudioProcessingTapRef tap, const void *owner, CMItemCount maxFrames, double rate, UInt32 channels);
extern void _MTFinchTapUnprepare(MTAudioProcessingTapRef tap, const void *owner);
/* Has the tap make frames (at most maxFrames), and returns how many it made. */
extern CMItemCount _MTFinchTapProcess(MTAudioProcessingTapRef tap, const void *owner, CMItemCount frames, float *const *channels,
                                      MTFinchTapSource source);

#endif
