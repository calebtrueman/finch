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

// To the nearest of 255 steps, halves to even, as the exact product has them (a double's is exact); no number is 0.
[[gnu::always_inline]] inline uint32x4_t
soft_bytes(float32x4_t v)
{
    v = vminnmq_f32(vmaxnmq_f32(v, vdupq_n_f32(0)), vdupq_n_f32(1));
    const float32x4_t top = vdupq_n_f32(255), p = vmulq_f32(v, top), off = vfmsq_f32(p, v, top);     // (how much too large the product is)
    float32x4_t r = vrndnq_f32(p);
    // a product on a half may have got there by its own rounding: then it goes where it came from
    uint32x4_t half = vceqq_f32(vabdq_f32(p, r), vdupq_n_f32(.5f));
    r = vbslq_f32(vandq_u32(half, vcltzq_f32(off)), vrndpq_f32(p), vbslq_f32(vandq_u32(half, vcgtzq_f32(off)), vrndmq_f32(p), r));
    return vcvtq_u32_f32(r);
}

// The four lanes from 4i on that a mask has.
[[gnu::always_inline]] inline uint32x4_t
soft_lanes(uint32_t mask, uint32_t i)
{
    static const uint32_t bits[4] = {1, 2, 4, 8};
    return vtstq_u32(vdupq_n_u32(mask >> (4 * i)), vld1q_u32(bits));
}
