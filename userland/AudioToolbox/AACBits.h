/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Reading bits, the first the highest of its byte. */
#ifndef FINCH_AAC_BITS_H
#define FINCH_AAC_BITS_H
#include <stdbool.h>
#include <stddef.h>
#include <stdint.h>

typedef struct {
    const uint8_t *p;
    size_t bits, at;
    bool over;
} Bits;

static inline uint32_t
get(Bits *b, unsigned n)
{
    uint32_t v = 0;
    if (b->at + n > b->bits) {
        b->over = true;
        b->at = b->bits;
        return 0;
    }
    for (; n; n--, b->at++)
        v = v << 1 | (b->p[b->at >> 3] >> (7 - (b->at & 7)) & 1);
    return v;
}

/* A program config element; its channel count (AACConfig.c). */
__attribute__((visibility("hidden"))) unsigned AACReadProgramConfig(Bits *b);

#endif
