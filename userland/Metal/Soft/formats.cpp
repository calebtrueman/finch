// SPDX-License-Identifier: MIT OR Apache-2.0
// The software Metal device's pixel formats: how each lies in memory and what shaders
// read from it and write to it; texture layout; mipmaps.
#include "formats.h"
#include <algorithm>
#include <cmath>
#include <cstring>

namespace {

template <class T> T get(const uint8_t *p, int i = 0) { T v; memcpy(&v, p + i * sizeof(T), sizeof(T)); return v; }
template <class T> void put(uint8_t *p, T v, int i = 0) { memcpy(p + i * sizeof(T), &v, sizeof(T)); }

// (a NaN stores as 0)
float sat(float v) { return v > 0 ? (v < 1 ? v : 1) : 0; }
uint32_t unorm(float v, uint32_t max) { return (uint32_t)lrint((double)sat(v) * max); }
int32_t snorm(float v, int32_t max) { return (int32_t)lrint((double)(v > -1 ? (v < 1 ? v : 1) : v <= -1 ? -1 : 0) * max); }
float unsnorm(int32_t v, int32_t max) { return std::max(-1.0f, (float)v / max); }

// What's written to floats of fewer bits loses the bits that don't fit; what's too large is
// the largest there is.
__fp16 short_float(float v)
{
    __fp16 h = (__fp16)v;
    if (std::isinf(v) || std::isnan(v) || fabsf((float)h) <= fabsf(v))
        return h;
    uint16_t bits;
    memcpy(&bits, &h, 2);
    bits--;
    memcpy(&h, &bits, 2);
    return h;
}

// (to 12 bits, as the M4's texture units do)
struct SRGB {
    float linear[256];
    SRGB()
    {
        for (int i = 0; i < 256; i++) {
            double c = i / 255.0;
            linear[i] = (float)lrint((c <= 0.04045 ? c / 12.92 : pow((c + 0.055) / 1.055, 2.4)) * 4095) / 4095;
        }
    }
};
const float *srgb_linear() { return soft_srgb_linear(); }
float to_srgb(float v) { v = sat(v); return v <= 0.0031308f ? v * 12.92f : 1.055f * powf(v, 1 / 2.4f) - 0.055f; }

// Small unsigned floats: 5 exponent bits, M of mantissa (11- and 10-bit channels).
template <int M> float small_float(uint32_t v)
{
    uint32_t e = v >> M, m = v & ((1u << M) - 1);
    if (e == 31)
        return m ? NAN : INFINITY;
    return e ? ldexpf(1 + (float)m / (1 << M), (int)e - 15) : ldexpf((float)m / (1 << M), -14);
}
template <int M> uint32_t to_small_float(float v)
{
    if (std::isnan(v))
        return (31u << M) | 1;
    if (!(v > 0))
        return 0;
    if (std::isinf(v))
        return 31u << M;
    int e;
    frexpf(v, &e);
    e = std::max(e - 1, -14);
    uint32_t m = (uint32_t)ldexpf(v, M - e);            // with the leading one, when there is one
    uint32_t bits = ((uint32_t)(e + 14) << M) + m;
    return std::min(bits, (31u << M) - 1);             // (too large: the largest finite)
}

// N channels, stored in the order ORDER gives (BGRA: channel 2 first).
enum Norm { UNORM, SNORM, SRGB_, UINT, SINT, FLOAT, BFLOAT };
template <class T, int N, Norm K, bool BGR = false> struct Channels {
    static int at(int c) { return BGR && c != 3 ? 2 - c : c; }
    static void load(const uint8_t *p, SoftTexel *t)
    {
        t->u[0] = t->u[1] = t->u[2] = 0;
        if constexpr (K == UINT || K == SINT) t->u[3] = 1; else t->f[3] = 1;
        for (int c = 0; c < N; c++) {
            T v = get<T>(p, at(c));
            if constexpr (K == UNORM) t->f[c] = (float)v / (T)~(T)0;
            else if constexpr (K == SRGB_) t->f[c] = c == 3 ? v / 255.0f : srgb_linear()[(uint8_t)v];
            else if constexpr (K == SNORM) t->f[c] = unsnorm(v, sizeof(T) == 1 ? 127 : 32767);
            else if constexpr (K == UINT) t->u[c] = (uint32_t)v;
            else if constexpr (K == SINT) t->i[c] = (int32_t)v;
            else if constexpr (K == BFLOAT) t->u[c] = (uint32_t)v << 16;
            else t->f[c] = (float)v;
        }
    }
    static void store(uint8_t *p, const SoftTexel *t)
    {
        for (int c = 0; c < N; c++) {
            T v;
            if constexpr (K == UNORM) v = (T)unorm(t->f[c], (T)~(T)0);
            else if constexpr (K == SRGB_) v = (T)unorm(c == 3 ? t->f[c] : to_srgb(t->f[c]), 255);
            else if constexpr (K == SNORM) v = (T)snorm(t->f[c], sizeof(T) == 1 ? 127 : 32767);
            else if constexpr (K == UINT) v = (T)std::min<uint32_t>(t->u[c], (T)~(T)0);
            else if constexpr (K == SINT) {
                const int64_t top = (int64_t)1 << (8 * sizeof(T) - 1);
                v = (T)std::min<int64_t>(std::max<int64_t>(t->i[c], -top), top - 1);
            } else if constexpr (K == BFLOAT) {
                uint32_t u = t->u[c];
                v = (T)((u + 0x7fff + ((u >> 16) & 1)) >> 16);
            } else if constexpr (std::is_same_v<T, __fp16>) v = short_float(t->f[c]);
            else v = (T)t->f[c];
            put<T>(p, v, at(c));
        }
    }
};

void load_a8(const uint8_t *p, SoftTexel *t) { t->f[0] = t->f[1] = t->f[2] = 0; t->f[3] = p[0] / 255.0f; }
void store_a8(uint8_t *p, const SoftTexel *t) { p[0] = (uint8_t)unorm(t->f[3], 255); }

// Packed unsigned normalized channels: bits and shifts of R, G, B, A in a T.
template <class T, int RB, int RS, int GB, int GS, int BB, int BS, int AB, int AS, bool INTEGER = false> struct Packed {
    static void load(const uint8_t *p, SoftTexel *t)
    {
        const uint32_t v = get<T>(p);
        const int bits[4] = {RB, GB, BB, AB}, shift[4] = {RS, GS, BS, AS};
        for (int c = 0; c < 4; c++) {
            uint32_t max = (1u << bits[c]) - 1, x = (v >> shift[c]) & max;
            if (INTEGER) t->u[c] = bits[c] ? x : 1;
            else t->f[c] = bits[c] ? (float)x / max : 1;
        }
    }
    static void store(uint8_t *p, const SoftTexel *t)
    {
        const int bits[4] = {RB, GB, BB, AB}, shift[4] = {RS, GS, BS, AS};
        uint32_t v = 0;
        for (int c = 0; c < 4; c++) {
            uint32_t max = (1u << bits[c]) - 1;
            if (bits[c])
                v |= (INTEGER ? std::min(t->u[c], max) : unorm(t->f[c], max)) << shift[c];
        }
        put<T>(p, (T)v);
    }
};

void load_rg11b10(const uint8_t *p, SoftTexel *t)
{
    uint32_t v = get<uint32_t>(p);
    t->f[0] = small_float<6>(v & 0x7ff), t->f[1] = small_float<6>((v >> 11) & 0x7ff), t->f[2] = small_float<5>(v >> 22), t->f[3] = 1;
}
void store_rg11b10(uint8_t *p, const SoftTexel *t)
{
    put<uint32_t>(p, to_small_float<6>(t->f[0]) | to_small_float<6>(t->f[1]) << 11 | to_small_float<5>(t->f[2]) << 22);
}

void load_rgb9e5(const uint8_t *p, SoftTexel *t)
{
    uint32_t v = get<uint32_t>(p);
    float scale = ldexpf(1, (int)(v >> 27) - 15 - 9);
    for (int c = 0; c < 3; c++)
        t->f[c] = ((v >> (9 * c)) & 511) * scale;
    t->f[3] = 1;
}
void store_rgb9e5(uint8_t *p, const SoftTexel *t)
{
    float c[3], top = 0;
    for (int i = 0; i < 3; i++)
        top = std::max(top, c[i] = t->f[i] > 0 ? std::min(t->f[i], 65408.0f) : 0);
    int e = 0;
    if (top > 0) {
        frexpf(top, &e);                               // top = m * 2^e, m in [0.5, 1)
        e = std::max(e, -15);
    } else
        e = -15;
    uint32_t v = (uint32_t)(e + 15) << 27;
    for (int i = 0; i < 3; i++)
        v |= (uint32_t)ldexpf(c[i], 9 - e) << (9 * i);
    put<uint32_t>(p, v);
}

// Extended range: 10 bits a channel, 384 is 0 and 510 a unit.
float from_xr(uint32_t v) { return ((int)v - 384) / 510.0f; }
uint32_t to_xr(float v) { return (uint32_t)std::min(1023L, std::max(0L, std::isnan(v) ? 384 : lrintf(v * 510 + 384))); }
float xr_linear(float v) { float a = fabsf(v); return copysignf(a <= 0.04045f ? a / 12.92f : powf((a + 0.055f) / 1.055f, 2.4f), v); }
float xr_srgb(float v) { float a = fabsf(v); return copysignf(a <= 0.0031308f ? a * 12.92f : 1.055f * powf(a, 1 / 2.4f) - 0.055f, v); }
template <bool GAMMA> void load_bgr10_xr(const uint8_t *p, SoftTexel *t)
{
    uint32_t v = get<uint32_t>(p);
    for (int c = 0; c < 3; c++) {
        float x = from_xr((v >> (10 * (2 - c))) & 1023);
        t->f[c] = GAMMA ? xr_linear(x) : x;
    }
    t->f[3] = 1;
}
template <bool GAMMA> void store_bgr10_xr(uint8_t *p, const SoftTexel *t)
{
    uint32_t v = 0;
    for (int c = 0; c < 3; c++)
        v |= to_xr(GAMMA ? xr_srgb(t->f[c]) : t->f[c]) << (10 * (2 - c));
    put<uint32_t>(p, v);
}
template <bool GAMMA> void load_bgra10_xr(const uint8_t *p, SoftTexel *t)
{
    for (int c = 0; c < 4; c++) {
        float x = from_xr(get<uint16_t>(p, c == 3 ? 3 : 2 - c) >> 6);
        t->f[c] = GAMMA && c < 3 ? xr_linear(x) : x;
    }
}
template <bool GAMMA> void store_bgra10_xr(uint8_t *p, const SoftTexel *t)
{
    for (int c = 0; c < 4; c++)
        put<uint16_t>(p, (uint16_t)(to_xr(GAMMA && c < 3 ? xr_srgb(t->f[c]) : t->f[c]) << 6), c == 3 ? 3 : 2 - c);
}

void load_d16(const uint8_t *p, SoftTexel *t) { t->f[0] = get<uint16_t>(p) / 65535.0f; t->f[1] = t->f[2] = 0; t->f[3] = 1; }
void store_d16(uint8_t *p, const SoftTexel *t) { put<uint16_t>(p, (uint16_t)unorm(t->f[0], 65535)); }
void load_d32(const uint8_t *p, SoftTexel *t) { t->f[0] = get<float>(p); t->f[1] = t->f[2] = 0; t->f[3] = 1; }
void store_d32(uint8_t *p, const SoftTexel *t) { put<float>(p, t->f[0]); }
// Depth and stencil together: the depth, then the stencil in the next byte.
void load_x32s8(const uint8_t *p, SoftTexel *t) { t->u[0] = p[4]; t->u[1] = t->u[2] = 0; t->u[3] = 1; }
void store_x32s8(uint8_t *p, const SoftTexel *t) { p[4] = (uint8_t)t->u[0]; }

#define F(number, kind, bytes, srgb, ...) {number, SOFT_KIND_##kind, bytes, srgb, __VA_ARGS__::load, __VA_ARGS__::store, 0, 0, nullptr}
#define G(number, kind, bytes, srgb, name) {number, SOFT_KIND_##kind, bytes, srgb, load_##name, store_##name, 0, 0, nullptr}
const SoftFormat formats[] = {
    G(1, FLOAT, 1, 0, a8),
    F(10, FLOAT, 1, 0, Channels<uint8_t, 1, UNORM>),
    F(11, FLOAT, 1, 1, Channels<uint8_t, 1, SRGB_>),
    F(12, FLOAT, 1, 0, Channels<int8_t, 1, SNORM>),
    F(13, UINT, 1, 0, Channels<uint8_t, 1, UINT>),
    F(14, SINT, 1, 0, Channels<int8_t, 1, SINT>),
    F(20, FLOAT, 2, 0, Channels<uint16_t, 1, UNORM>),
    F(22, FLOAT, 2, 0, Channels<int16_t, 1, SNORM>),
    F(23, UINT, 2, 0, Channels<uint16_t, 1, UINT>),
    F(24, SINT, 2, 0, Channels<int16_t, 1, SINT>),
    F(25, FLOAT, 2, 0, Channels<__fp16, 1, FLOAT>),
    F(30, FLOAT, 2, 0, Channels<uint8_t, 2, UNORM>),
    F(31, FLOAT, 2, 1, Channels<uint8_t, 2, SRGB_>),
    F(32, FLOAT, 2, 0, Channels<int8_t, 2, SNORM>),
    F(33, UINT, 2, 0, Channels<uint8_t, 2, UINT>),
    F(34, SINT, 2, 0, Channels<int8_t, 2, SINT>),
    F(40, FLOAT, 2, 0, Packed<uint16_t, 5, 11, 6, 5, 5, 0, 0, 0>),
    F(41, FLOAT, 2, 0, Packed<uint16_t, 5, 11, 5, 6, 5, 1, 1, 0>),
    F(42, FLOAT, 2, 0, Packed<uint16_t, 4, 12, 4, 8, 4, 4, 4, 0>),
    F(43, FLOAT, 2, 0, Packed<uint16_t, 5, 10, 5, 5, 5, 0, 1, 15>),
    F(53, UINT, 4, 0, Channels<uint32_t, 1, UINT>),
    F(54, SINT, 4, 0, Channels<int32_t, 1, SINT>),
    F(55, FLOAT, 4, 0, Channels<float, 1, FLOAT>),
    F(60, FLOAT, 4, 0, Channels<uint16_t, 2, UNORM>),
    F(62, FLOAT, 4, 0, Channels<int16_t, 2, SNORM>),
    F(63, UINT, 4, 0, Channels<uint16_t, 2, UINT>),
    F(64, SINT, 4, 0, Channels<int16_t, 2, SINT>),
    F(65, FLOAT, 4, 0, Channels<__fp16, 2, FLOAT>),
    F(70, FLOAT, 4, 0, Channels<uint8_t, 4, UNORM>),
    F(71, FLOAT, 4, 1, Channels<uint8_t, 4, SRGB_>),
    F(72, FLOAT, 4, 0, Channels<int8_t, 4, SNORM>),
    F(73, UINT, 4, 0, Channels<uint8_t, 4, UINT>),
    F(74, SINT, 4, 0, Channels<int8_t, 4, SINT>),
    F(80, FLOAT, 4, 0, Channels<uint8_t, 4, UNORM, true>),
    F(81, FLOAT, 4, 1, Channels<uint8_t, 4, SRGB_, true>),
    F(90, FLOAT, 4, 0, Packed<uint32_t, 10, 0, 10, 10, 10, 20, 2, 30>),
    F(91, UINT, 4, 0, Packed<uint32_t, 10, 0, 10, 10, 10, 20, 2, 30, true>),
    G(92, FLOAT, 4, 0, rg11b10),
    G(93, FLOAT, 4, 0, rgb9e5),
    F(94, FLOAT, 4, 0, Packed<uint32_t, 10, 20, 10, 10, 10, 0, 2, 30>),
    F(103, UINT, 8, 0, Channels<uint32_t, 2, UINT>),
    F(104, SINT, 8, 0, Channels<int32_t, 2, SINT>),
    F(105, FLOAT, 8, 0, Channels<float, 2, FLOAT>),
    F(110, FLOAT, 8, 0, Channels<uint16_t, 4, UNORM>),
    F(112, FLOAT, 8, 0, Channels<int16_t, 4, SNORM>),
    F(113, UINT, 8, 0, Channels<uint16_t, 4, UINT>),
    F(114, SINT, 8, 0, Channels<int16_t, 4, SINT>),
    F(115, FLOAT, 8, 0, Channels<__fp16, 4, FLOAT>),
    F(123, UINT, 16, 0, Channels<uint32_t, 4, UINT>),
    F(124, SINT, 16, 0, Channels<int32_t, 4, SINT>),
    F(125, FLOAT, 16, 0, Channels<float, 4, FLOAT>),
    G(250, DEPTH, 2, 0, d16),
    G(252, DEPTH, 4, 0, d32),
    F(253, STENCIL, 1, 0, Channels<uint8_t, 1, UINT>),
    G(260, DEPTH_STENCIL, 8, 0, d32),
    G(261, STENCIL, 8, 0, x32s8),
    G(552, FLOAT, 8, 0, bgra10_xr<false>),
    G(553, FLOAT, 8, 1, bgra10_xr<true>),
    G(554, FLOAT, 4, 0, bgr10_xr<false>),
    G(555, FLOAT, 4, 1, bgr10_xr<true>),
};

}  // namespace

const float *soft_srgb_linear() { static const SRGB s; return s.linear; }

const SoftFormat *
soft_format(unsigned format)
{
    const SoftFormat *end = std::end(formats);
    const SoftFormat *f = std::lower_bound(std::begin(formats), end, format, [](const SoftFormat &a, unsigned b) { return a.format < b; });
    return f != end && f->format == format ? f : soft_compressed_format(format);
}

uint64_t
soft_texture_layout(SoftTexture *t, uint32_t width, uint32_t height, uint32_t depth)
{
    uint64_t at = 0;
    for (uint32_t i = 0; i < t->levels; i++) {
        SoftLevel *l = &t->level[i];
        l->width = std::max(1u, width >> i), l->height = std::max(1u, height >> i), l->depth = std::max(1u, depth >> i);
        l->offset = at;
        l->row_bytes = ((uint64_t)soft_columns(t->format, l->width) * t->samples * t->format->bytes + 15) & ~15ull;
        l->image_bytes = l->row_bytes * soft_rows(t->format, l->height);
        at += l->image_bytes * l->depth;
    }
    t->slice_bytes = (at + 127) & ~127ull;
    return t->slice_bytes * t->slices;
}

void
soft_generate_mipmaps(const SoftTexture *t)
{
    if (!t->base || t->format->kind != SOFT_KIND_FLOAT || t->format->decode)
        return;
    for (uint32_t slice = 0; slice < t->slices; slice++)
        for (uint32_t n = 1; n < t->levels; n++) {
            const SoftLevel &from = t->level[n - 1], &to = t->level[n];
            // Where a texel's centre falls in the larger level, and the two texels around it.
            auto axis = [](uint32_t i, uint32_t size, uint32_t full, uint32_t at[2]) {
                float c = (i + 0.5f) * full / size - 0.5f;
                float low = floorf(c);
                at[0] = (uint32_t)std::max(0.0f, low), at[1] = std::min(full - 1, (uint32_t)(low + 1));
                return c - low;
            };
            for (uint32_t z = 0; z < to.depth; z++)
                for (uint32_t y = 0; y < to.height; y++)
                    for (uint32_t x = 0; x < to.width; x++) {
                        uint32_t xs[2], ys[2], zs[2];
                        float fx = axis(x, to.width, from.width, xs), fy = axis(y, to.height, from.height, ys),
                              fz = axis(z, to.depth, from.depth, zs);
                        SoftTexel sum = {{0, 0, 0, 0}};
                        for (int k = 0; k < 8; k++) {
                            float w = (k & 1 ? fx : 1 - fx) * (k & 2 ? fy : 1 - fy) * (k & 4 ? fz : 1 - fz);
                            if (w == 0)
                                continue;
                            SoftTexel v;
                            t->format->load(soft_texel(t, n - 1, slice, xs[k & 1], ys[k >> 1 & 1], zs[k >> 2], 0), &v);
                            for (int c = 0; c < 4; c++)
                                sum.f[c] += w * v.f[c];
                        }
                        t->format->store(soft_texel(t, n, slice, x, y, z, 0), &sum);
                    }
        }
}
