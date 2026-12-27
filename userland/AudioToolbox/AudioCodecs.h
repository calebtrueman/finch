/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The compressed formats AudioToolbox converts (AudioCodecs.cpp), packet by packet. */
#ifndef FINCH_AUDIO_CODECS_H
#define FINCH_AUDIO_CODECS_H
#include <AudioToolbox/AudioToolbox.h>
#include <stdbool.h>
#ifdef __cplusplus
extern "C" {
#endif

typedef struct FinchCodec FinchCodec;

/* Whether a compressed format can be decoded, or encoded, here. */
bool FinchCodecSupports(UInt32 formatID, bool encoding);
/* The rest of a compressed format, from its ID, rate, channels and flags; false if there is no such stream. */
bool FinchCodecComplete(AudioStreamBasicDescription *format, bool encoding);

OSStatus FinchCodecCreate(const AudioStreamBasicDescription *format, bool encoding, FinchCodec **codec);
void FinchCodecFree(FinchCodec *codec);
OSStatus FinchCodecReset(FinchCodec *codec);

/* The PCM the codec takes or gives: always interleaved. */
void FinchCodecGetPCM(FinchCodec *codec, AudioStreamBasicDescription *pcm);
UInt32 FinchCodecMaximumPacket(FinchCodec *codec);
void FinchCodecGetPrime(FinchCodec *codec, AudioConverterPrimeInfo *info);

/* Decoding: one packet's PCM, valid until the next call; no packet, what the decoder still holds. */
OSStatus FinchCodecSetCookie(FinchCodec *codec, const void *cookie, UInt32 size);
OSStatus FinchCodecDecode(FinchCodec *codec, const void *packet, UInt32 size, const void **pcm, UInt32 *frames);

/* Encoding: PCM goes in, whole packets come out as they are ready; finishing gives the last. */
OSStatus FinchCodecEncode(FinchCodec *codec, const void *pcm, UInt32 frames);
OSStatus FinchCodecFinish(FinchCodec *codec);
bool FinchCodecNextPacket(FinchCodec *codec, const void **bytes, UInt32 *size, UInt32 *variableFrames);
void FinchCodecDropPacket(FinchCodec *codec);
UInt32 FinchCodecCopyCookie(FinchCodec *codec, UInt8 out[256]);

/* An encoder's bit rate, in the range Apple's takes for the format; quality as each codec counts it. */
bool FinchCodecBitRateRange(FinchCodec *codec, UInt32 *least, UInt32 *most);
SInt32 FinchCodecBitRate(FinchCodec *codec);
OSStatus FinchCodecSetBitRate(FinchCodec *codec, SInt32 rate);
UInt32 FinchCodecQuality(FinchCodec *codec);
OSStatus FinchCodecSetQuality(FinchCodec *codec, UInt32 quality);

/* The rates Apple's converter lists for an encoder's format; the count. */
UInt32 FinchCodecListBitRates(FinchCodec *codec, AudioValueRange *out, UInt32 most);
UInt32 FinchCodecListSampleRates(FinchCodec *codec, AudioValueRange *out, UInt32 most);

/* AAC's magic cookie (an elementary stream descriptor) around an AudioSpecificConfig, and back. */
UInt32 FinchAACMakeCookie(const UInt8 *config, UInt32 configSize, UInt32 maximumPacket, UInt32 peakRate, UInt32 rate, UInt8 out[256]);
const UInt8 *FinchAACFindConfig(const void *cookie, UInt32 size, UInt32 *configSize);
/* The formats AAC with such a cookie can be decoded as, the fullest first and its Low Complexity core last; how many. */
UInt32 FinchAACListFormats(const void *cookie, UInt32 size, AudioFormatListItem list[3]);

#ifdef __cplusplus
}
#endif
#endif
