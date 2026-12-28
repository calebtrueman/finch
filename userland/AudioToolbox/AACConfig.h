/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What MPEG-4 AAC's descriptions say (AACConfig.c). */
#ifndef FINCH_AAC_CONFIG_H
#define FINCH_AAC_CONFIG_H
#include <CoreAudioTypes/CoreAudioTypes.h>
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#ifdef __cplusplus
extern "C" {
#endif
#pragma GCC visibility push(hidden)

typedef struct {
    unsigned objectType;    /* 2: Low Complexity */
    unsigned rateIndex;     /* of the thirteen sampling rates */
    double sampleRate;
    unsigned channelConfig; /* 0: the stream's own program config */
    unsigned channels;      /* from channelConfig, or the program config in the description */
    /* High Efficiency, as far as the description tells: */
    bool replicates;        /* the upper half of the spectrum is made from the lower */
    bool parametric;        /* two channels are made from one */
    double fullRate;        /* the rate with replication, or 0 */
} AACConfig;

/* An AudioSpecificConfig (ISO/IEC 14496-3), or false if it can't be read. */
bool AACParseConfig(const uint8_t *bytes, size_t size, AACConfig *config);
/* The two bytes that describe Low Complexity audio; false for a rate or channel count they can't. */
bool AACMakeConfig(double sampleRate, unsigned channels, uint8_t out[2]);
int AACRateIndex(double sampleRate);

/* The AudioSpecificConfig in a magic cookie (an elementary stream descriptor, or bare). */
const UInt8 *FinchAACFindConfig(const void *cookie, UInt32 size, UInt32 *configSize);
/* The formats AAC with such a cookie can be decoded as, the fullest first and its Low Complexity core last; how many. */
UInt32 FinchAACListFormats(const void *cookie, UInt32 size, AudioFormatListItem list[3]);

#pragma GCC visibility pop
#ifdef __cplusplus
}
#endif

#endif
