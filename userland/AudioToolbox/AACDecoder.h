/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* An MPEG-4 AAC decoder, Finch's own: Low Complexity (AACDecoder.c) and High Efficiency (with
   AACReplication.c). */
#ifndef FINCH_AAC_DECODER_H
#define FINCH_AAC_DECODER_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

#define AAC_FRAME 1024
#define AAC_MAX_CHANNELS 8

typedef struct AACDecoder AACDecoder;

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

/* NULL unless the configuration is Low Complexity with 1024-frame packets. With `replicates`, packets
   give twice the frames at twice the rate, and with `parametric` two channels from one. */
AACDecoder *AACDecoderCreate(const AACConfig *config);
void AACDecoderReset(AACDecoder *d);
void AACDecoderFree(AACDecoder *d);
/* What a packet gives. */
unsigned AACDecoderFrames(const AACDecoder *d);
unsigned AACDecoderChannels(const AACDecoder *d);
/* One packet (a raw data block) to that many frames, interleaved, full scale at 1; false for a
   damaged packet (the output is then silence). */
bool AACDecoderDecode(AACDecoder *d, const uint8_t *packet, size_t size, float *out);
/* What a stream's packet says it needs, where its description doesn't: sets replicates and parametric. */
void AACFindReplication(const AACConfig *config, const uint8_t *packet, size_t size, bool *replicates, bool *parametric);

#endif
