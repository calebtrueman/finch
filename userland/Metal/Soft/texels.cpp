// SPDX-License-Identifier: MIT OR Apache-2.0
// 32 texels at once (texels.h).
#include "texels.h"
#include "formats.h"
#include <cstring>

namespace {

void
eight(const uint8x16_t v, float *out)                        // of 255
{
    const float32x4_t top = vdupq_n_f32(255);
    uint16x8_t a = vmovl_u8(vget_low_u8(v)), b = vmovl_high_u8(v);
    vst1q_f32(out, vdivq_f32(vcvtq_f32_u32(vmovl_u16(vget_low_u16(a))), top)), vst1q_f32(out + 4, vdivq_f32(vcvtq_f32_u32(vmovl_high_u16(a)), top));
    vst1q_f32(out + 8, vdivq_f32(vcvtq_f32_u32(vmovl_u16(vget_low_u16(b))), top)), vst1q_f32(out + 12, vdivq_f32(vcvtq_f32_u32(vmovl_high_u16(b)), top));
}
void
looked(const uint8x16_t v, float *out)                       // sRGB
{
    const float *linear = soft_srgb_linear();
    uint8_t all[16];
    vst1q_u8(all, v);
    for (int i = 0; i < 16; i++) out[i] = linear[all[i]];
}
void
halves(const uint16x8_t v, float *out)
{
    float16x8_t h = vreinterpretq_f16_u16(v);
    vst1q_f32(out, vcvt_f32_f16(vget_low_f16(h))), vst1q_f32(out + 4, vcvt_high_f32_f16(h));
}
void
all(float *out, float v)
{
    for (int i = 0; i < 32; i += 4) vst1q_f32(out + i, vdupq_n_f32(v));
}

// To the nearest of max steps, halves to even, as a double's product has them; no number is 0.
uint32x4_t
steps(float32x4_t v, double max)
{
    v = vminnmq_f32(vmaxnmq_f32(v, vdupq_n_f32(0)), vdupq_n_f32(1));
    uint64x2_t a = vcvtnq_u64_f64(vmulq_n_f64(vcvt_f64_f32(vget_low_f32(v)), max)), b = vcvtnq_u64_f64(vmulq_n_f64(vcvt_high_f64_f32(v), max));
    return vcombine_u32(vmovn_u64(a), vmovn_u64(b));
}
uint8x16_t
bytes(const float *in)
{
    uint16x8_t a = vcombine_u16(vmovn_u32(steps(vld1q_f32(in), 255)), vmovn_u32(steps(vld1q_f32(in + 4), 255)));
    uint16x8_t b = vcombine_u16(vmovn_u32(steps(vld1q_f32(in + 8), 255)), vmovn_u32(steps(vld1q_f32(in + 12), 255)));
    return vcombine_u8(vmovn_u16(a), vmovn_u16(b));
}
// What doesn't fit a half is cut off, and what's too large is the largest.
uint16x4_t
cut(float32x4_t v)
{
    float16x4_t h = vcvt_f16_f32(v);
    uint32x4_t over = vcagtq_f32(vcvt_f32_f16(h), v);
    return vadd_u16(vreinterpret_u16_f16(h), vmovn_u32(over));    // (all ones: one less)
}
uint16x8_t cut(const float *in) { return vcombine_u16(cut(vld1q_f32(in)), cut(vld1q_f32(in + 4))); }

}  // namespace

void
soft_texels_from(const SoftFormat *f, const uint8_t *p, float out[4][32])
{
    switch (f->format) {
    case 10:
        eight(vld1q_u8(p), out[0]), eight(vld1q_u8(p + 16), out[0] + 16);
        all(out[1], 0), all(out[2], 0), all(out[3], 1);
        return;
    case 30:
        for (int i = 0; i < 2; i++) {
            uint8x16x2_t v = vld2q_u8(p + 32 * i);
            eight(v.val[0], out[0] + 16 * i), eight(v.val[1], out[1] + 16 * i);
        }
        all(out[2], 0), all(out[3], 1);
        return;
    case 70: case 71: case 80: case 81: {
        const int red = f->format >= 80 ? 2 : 0;
        for (int i = 0; i < 2; i++) {
            uint8x16x4_t v = vld4q_u8(p + 64 * i);
            for (int c = 0; c < 3; c++) (f->srgb ? looked : eight)(v.val[c == 1 ? 1 : c == red ? 0 : 2], out[c] + 16 * i);
            eight(v.val[3], out[3] + 16 * i);
        }
        return;
    }
    case 25:
        for (int i = 0; i < 4; i++) halves(vld1q_u16((const uint16_t *)(p + 16 * i)), out[0] + 8 * i);
        all(out[1], 0), all(out[2], 0), all(out[3], 1);
        return;
    case 65:
        for (int i = 0; i < 4; i++) {
            uint16x8x2_t v = vld2q_u16((const uint16_t *)(p + 32 * i));
            halves(v.val[0], out[0] + 8 * i), halves(v.val[1], out[1] + 8 * i);
        }
        all(out[2], 0), all(out[3], 1);
        return;
    case 115:
        for (int i = 0; i < 4; i++) {
            uint16x8x4_t v = vld4q_u16((const uint16_t *)(p + 64 * i));
            for (int c = 0; c < 4; c++) halves(v.val[c], out[c] + 8 * i);
        }
        return;
    case 55:
        memcpy(out[0], p, sizeof out[0]);
        all(out[1], 0), all(out[2], 0), all(out[3], 1);
        return;
    case 105:
        for (int i = 0; i < 8; i++) {
            float32x4x2_t v = vld2q_f32((const float *)(p + 32 * i));
            vst1q_f32(out[0] + 4 * i, v.val[0]), vst1q_f32(out[1] + 4 * i, v.val[1]);
        }
        all(out[2], 0), all(out[3], 1);
        return;
    case 125:
        for (int i = 0; i < 8; i++) {
            float32x4x4_t v = vld4q_f32((const float *)(p + 64 * i));
            for (int c = 0; c < 4; c++) vst1q_f32(out[c] + 4 * i, v.val[c]);
        }
        return;
    default:
        for (int l = 0; l < 32; l++) {
            SoftTexel t;
            f->load(p + l * f->bytes, &t);
            for (int c = 0; c < 4; c++) out[c][l] = t.f[c];
        }
    }
}

void
soft_texels_to(const SoftFormat *f, const float in[4][32], uint8_t *p)
{
    switch (f->format) {
    case 10:
        vst1q_u8(p, bytes(in[0])), vst1q_u8(p + 16, bytes(in[0] + 16));
        return;
    case 30:
        for (int i = 0; i < 2; i++) vst2q_u8(p + 32 * i, (uint8x16x2_t{{bytes(in[0] + 16 * i), bytes(in[1] + 16 * i)}}));
        return;
    case 70: case 80: {
        const int red = f->format == 80 ? 2 : 0;
        for (int i = 0; i < 2; i++) vst4q_u8(p + 64 * i, (uint8x16x4_t{{bytes(in[red] + 16 * i), bytes(in[1] + 16 * i), bytes(in[2 - red] + 16 * i), bytes(in[3] + 16 * i)}}));
        return;
    }
    case 25:
        for (int i = 0; i < 4; i++) vst1q_u16((uint16_t *)(p + 16 * i), cut(in[0] + 8 * i));
        return;
    case 65:
        for (int i = 0; i < 4; i++) vst2q_u16((uint16_t *)(p + 32 * i), (uint16x8x2_t{{cut(in[0] + 8 * i), cut(in[1] + 8 * i)}}));
        return;
    case 115:
        for (int i = 0; i < 4; i++) vst4q_u16((uint16_t *)(p + 64 * i), (uint16x8x4_t{{cut(in[0] + 8 * i), cut(in[1] + 8 * i), cut(in[2] + 8 * i), cut(in[3] + 8 * i)}}));
        return;
    case 55:
        memcpy(p, in[0], sizeof in[0]);
        return;
    case 125:
        for (int i = 0; i < 8; i++) vst4q_f32((float *)(p + 64 * i), (float32x4x4_t{{vld1q_f32(in[0] + 4 * i), vld1q_f32(in[1] + 4 * i), vld1q_f32(in[2] + 4 * i), vld1q_f32(in[3] + 4 * i)}}));
        return;
    default:
        for (int l = 0; l < 32; l++) {
            SoftTexel t;
            for (int c = 0; c < 4; c++) t.f[c] = in[c][l];
            f->store(p + l * f->bytes, &t);
        }
    }
}

void
soft_texels_gather(const SoftFormat *f, const uint8_t *base, const uint64_t at[32], float out[4][32])
{
    alignas(16) uint8_t raw[32 * 16];
#define TAKE(T) for (int l = 0; l < 32; l++) memcpy(raw + l * sizeof(T), base + at[l], sizeof(T))
    switch (f->bytes) {
    case 1: TAKE(uint8_t); break;
    case 2: TAKE(uint16_t); break;
    case 4: TAKE(uint32_t); break;
    case 8: TAKE(uint64_t); break;
    case 16: TAKE(uint8x16_t); break;
    }
    soft_texels_from(f, raw, out);
}
