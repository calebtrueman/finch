/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* An audio converter whose input or output is compressed (AudioConverterCodec.c). AudioConverter.c
   hands such a converter's calls here. */
#ifndef FINCH_AUDIO_CONVERTER_CODEC_H
#define FINCH_AUDIO_CONVERTER_CODEC_H
#include "AudioCodecs.h"

typedef struct CodedConverter CodedConverter;

bool CodedConverterWanted(const AudioStreamBasicDescription *input, const AudioStreamBasicDescription *output);
OSStatus CodedConverterNew(AudioConverterRef owner, const AudioStreamBasicDescription *input, const AudioStreamBasicDescription *output,
                           CodedConverter **result);
void CodedConverterFree(CodedConverter *c);
OSStatus CodedConverterReset(CodedConverter *c);
OSStatus CodedConverterFill(CodedConverter *c, AudioConverterComplexInputDataProc callback, void *user, UInt32 *packets,
                            AudioBufferList *output, AudioStreamPacketDescription *descriptions);
OSStatus CodedConverterGetPropertyInfo(CodedConverter *c, AudioConverterPropertyID property, UInt32 *size, Boolean *writable);
OSStatus CodedConverterGetProperty(CodedConverter *c, AudioConverterPropertyID property, UInt32 *size, void *data);
OSStatus CodedConverterSetProperty(CodedConverter *c, AudioConverterPropertyID property, UInt32 size, const void *data);

/* For ExtAudioFile (AudioConverter.c): how much of a decoder's sound to pass over, then to give (-1, all), once it's reset. */
void FinchConverterSetRange(AudioConverterRef converter, SInt64 skip, SInt64 keep);
void CodedConverterSetRange(CodedConverter *c, SInt64 skip, SInt64 keep);

#endif
