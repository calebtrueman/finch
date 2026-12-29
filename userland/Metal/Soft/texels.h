// SPDX-License-Identifier: MIT OR Apache-2.0
// A wave's texels at once: 32 of them, a channel after the other, for formats that shaders see as floats.
#pragma once
#include "soft.h"
#include <arm_neon.h>

// From texels that lie side by side, and to them. The numbers are those of the format's own load and store.
void soft_texels_from(const SoftFormat *f, const uint8_t *from, float out[4][32]);
void soft_texels_to(const SoftFormat *f, const float in[4][32], uint8_t *to);
// 32 texels from anywhere.
void soft_texels_gather(const SoftFormat *f, const uint8_t *base, const uint64_t at[32], float out[4][32]);

// The four lanes from 4i on that a mask has.
[[gnu::always_inline]] inline uint32x4_t
soft_lanes(uint32_t mask, uint32_t i)
{
    static const uint32_t bits[4] = {1, 2, 4, 8};
    return vtstq_u32(vdupq_n_u32(mask >> (4 * i)), vld1q_u32(bits));
}
