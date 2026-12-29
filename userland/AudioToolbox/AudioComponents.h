/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Between the component registry (AudioUnit.c) and the codecs that are components (AudioCodecComponents.c). */
#ifndef FINCH_AUDIO_COMPONENTS_H
#define FINCH_AUDIO_COMPONENTS_H
#include <AudioToolbox/AudioToolbox.h>

typedef AudioComponent (*FinchRegisterComponent)(const AudioComponentDescription *description, CFStringRef name, UInt32 version,
                                                 AudioComponentFactoryFunction factory);
void _FinchRegisterCodecComponents(FinchRegisterComponent add);

/* The interface of an instance that a factory made; NULL if it isn't one. */
AudioComponentPlugInInterface *_FinchComponentInterface(AudioComponentInstance instance);

#endif
