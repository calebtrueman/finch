/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What High-Efficiency AAC adds to a Low Complexity decoder (AACReplication.c): spectral band
   replication, which makes the upper half of the spectrum from the lower and doubles the sampling
   rate, and parametric stereo, which makes two channels from one. */
#ifndef FINCH_AAC_REPLICATION_H
#define FINCH_AAC_REPLICATION_H
#include "AACDecoder.h"

typedef struct Replication Replication;

/* For one element of the stream: one or two channels at the core's rate. With `stereo`, one
   channel comes out as two. */
Replication *ReplicationCreate(double coreRate, unsigned channels, bool stereo);
void ReplicationReset(Replication *r);
void ReplicationFree(Replication *r);
/* The element's extension data, from the bit after its extension type; false if it's damaged. */
bool ReplicationRead(Replication *r, const uint8_t *bytes, size_t firstBit, size_t bits, bool checked);
/* AAC_FRAME samples a channel in, twice as many out, `stride` floats apart. An element without
   (good) extension data is only brought to the higher rate. */
void ReplicationRun(Replication *r, float *const in[2], float *const out[2], unsigned stride);
/* Whether the element has had a header of replication's, and of parametric stereo's. */
void ReplicationFound(const Replication *r, bool *replicates, bool *parametric);

#endif
