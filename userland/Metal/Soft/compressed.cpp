// SPDX-License-Identifier: MIT OR Apache-2.0
// Compressed textures: BC, EAC, ETC2 and ASTC (LDR) blocks into the texels shaders read.
// Mesa's decoders (mesa/) read BC6H, BC7, ETC2, EAC and ASTC; how many bits of a value count is as on the M4.
#include "soft.h"
#include "formats.h"
#include <algorithm>
#include <memory>
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wunused-function"
#pragma clang diagnostic ignored "-Wunused-parameter"
#pragma clang diagnostic ignored "-Wsign-compare"
#pragma clang diagnostic ignored "-Wsign-conversion"
#pragma clang diagnostic ignored "-Wshorten-64-to-32"
#pragma clang diagnostic ignored "-Wmissing-field-initializers"
namespace {
#include "mesa/bptc.h"
#include "mesa/etc2.h"
#include "mesa/astc.h"
}
#pragma clang diagnostic pop

namespace {

inline void
set(SoftTexel &t, float r, float g, float b, float a) { t.f[0] = r, t.f[1] = g, t.f[2] = b, t.f[3] = a; }
template <bool SRGB> inline void
set8(SoftTexel &t, const uint8_t c[4])
{
    const float *linear = soft_srgb_linear();
    for (int i = 0; i < 3; i++) t.f[i] = SRGB ? linear[c[i]] : c[i] / 255.0f;
    t.f[3] = c[3] / 255.0f;
}

// --- BC1 to BC5 ---

// Two colours of 5, 6 and 5 bits, and what's between them, in 8 bits. With three colours the fourth is nothing.
template <bool SRGB, bool THREE> void
bc_color(const uint8_t *p, SoftTexel *t)
{
    uint8_t c[4][4];
    unsigned v[2] = {p[0] | (unsigned)p[1] << 8, p[2] | (unsigned)p[3] << 8};
    for (int i = 0; i < 2; i++) {
        unsigned r = v[i] >> 11, g = v[i] >> 5 & 63, b = v[i] & 31;
        c[i][0] = (uint8_t)(r << 3 | r >> 2), c[i][1] = (uint8_t)(g << 2 | g >> 4), c[i][2] = (uint8_t)(b << 3 | b >> 2), c[i][3] = 255;
    }
    bool three = THREE && v[0] <= v[1];
    for (int k = 0; k < 3; k++) {
        unsigned a = c[0][k], b = c[1][k];
        c[2][k] = (uint8_t)(three ? (a + b + 1) / 2 : (43 * a + 21 * b + 32) / 64);
        c[3][k] = (uint8_t)(three ? 0 : (21 * a + 43 * b + 32) / 64);
    }
    c[2][3] = 255, c[3][3] = three ? 0 : 255;
    for (int i = 0; i < 16; i++)
        set8<SRGB>(t[i], c[p[4 + i / 4] >> (i % 4 * 2) & 3]);
}

// One channel of 8 bits: two values, and six between them, or four, the least and the most. In-betweens aren't rounded.
template <class T> void
bc_channel(const uint8_t *p, SoftTexel *t, int channel)
{
    const bool is_signed = (T)-1 < 0;
    const float most = is_signed ? 127 : 255;
    static const uint8_t eight[8] = {0, 64, 9, 18, 27, 37, 46, 55}, six[6] = {0, 64, 13, 26, 38, 51};
    int a = (T)p[0], b = (T)p[1];
    bool more = a > b;
    float v[8];
    for (int i = 0; i < 8; i++) {
        int w = more ? eight[i] : i < 6 ? six[i] : 0;
        v[i] = !more && i >= 6 ? (i == 7 ? 1.0f : is_signed ? -1.0f : 0.0f) : std::max(-1.0f, (float)(a * (64 - w) + b * w) / (64 * most));
    }
    uint64_t indices = 0;
    for (int i = 0; i < 6; i++) indices |= (uint64_t)p[2 + i] << (8 * i);
    for (int i = 0; i < 16; i++) t[i].f[channel] = v[indices >> (3 * i) & 7];
}

template <bool SRGB> void bc1(const uint8_t *p, SoftTexel *t) { bc_color<SRGB, true>(p, t); }
template <bool SRGB> void
bc2(const uint8_t *p, SoftTexel *t)
{
    bc_color<SRGB, false>(p + 8, t);
    for (int i = 0; i < 16; i++) t[i].f[3] = (float)(p[i / 2] >> (i % 2 * 4) & 15) / 15;
}
template <bool SRGB> void
bc3(const uint8_t *p, SoftTexel *t)
{
    bc_color<SRGB, false>(p + 8, t), bc_channel<uint8_t>(p, t, 3);
    for (int i = 0; i < 16; i++) t[i].f[3] = (float)(int)(t[i].f[3] * 255 + 0.5f) / 255;       // (here they are)
}
template <class T> void
bc4(const uint8_t *p, SoftTexel *t)
{
    for (int i = 0; i < 16; i++) set(t[i], 0, 0, 0, 1);
    bc_channel<T>(p, t, 0);
}
template <class T> void bc5(const uint8_t *p, SoftTexel *t) { bc4<T>(p, t), bc_channel<T>(p + 8, t, 1); }

// --- BC6H and BC7 ---

template <bool SIGNED> void
bc6(const uint8_t *p, SoftTexel *t)
{
    float c[16][4];
    decompress_rgb_float_block(4, 4, p, c[0], sizeof c[0] * 4, SIGNED);
    for (int i = 0; i < 16; i++) set(t[i], c[i][0] + 0.0f, c[i][1] + 0.0f, c[i][2] + 0.0f, 1);     // (no -0)
}
template <bool SRGB> void
bc7(const uint8_t *p, SoftTexel *t)
{
    uint8_t c[16][4];
    decompress_rgba_unorm_block(4, 4, p, c[0], sizeof c[0] * 4);
    for (int i = 0; i < 16; i++) set8<SRGB>(t[i], c[i]);
}

// --- ETC2 and EAC ---

template <bool SIGNED> void
eac_channel(const uint8_t *p, SoftTexel *t, int channel)
{
    etc2_block b;
    etc2_r11_parse_block(&b, p);
    for (int i = 0; i < 16; i++) {
        int16_t v;
        if (SIGNED) etc2_signed_r11_fetch_texel(&b, i % 4, i / 4, (uint8_t *)&v), t[i].f[channel] = v / 1023.0f;
        else etc2_r11_fetch_texel(&b, i % 4, i / 4, (uint8_t *)&v), t[i].f[channel] = v / 2047.0f;
    }
}
template <bool SIGNED> void
eac_r(const uint8_t *p, SoftTexel *t)
{
    for (int i = 0; i < 16; i++) set(t[i], 0, 0, 0, 1);
    eac_channel<SIGNED>(p, t, 0);
}
template <bool SIGNED> void eac_rg(const uint8_t *p, SoftTexel *t) { eac_r<SIGNED>(p, t), eac_channel<SIGNED>(p + 8, t, 1); }

enum Alpha { NoAlpha, OneBit, Whole };
template <bool SRGB, Alpha A> void
etc2(const uint8_t *p, SoftTexel *t)
{
    etc2_block b;
    etc2_rgb8_parse_block(&b, A == Whole ? p + 8 : p, A == OneBit);
    if (A == Whole) etc2_alpha8_parse_block(&b, p);
    for (int i = 0; i < 16; i++) {
        uint8_t c[4] = {0, 0, 0, 255};
        etc2_rgb8_fetch_texel(&b, i % 4, i / 4, c, A == OneBit);
        if (A == Whole) etc2_alpha8_fetch_texel(&b, i % 4, i / 4, c);
        set8<SRGB>(t[i], c);
    }
}

// --- ASTC ---

template <int W, int H, bool SRGB> void
astc(const uint8_t *p, SoftTexel *t)
{
    uint16_t c[W * H][4];
    if (Decoder(W, H, 1, SRGB).decode(p, c[0]) != decode_error::ok) {
        for (int i = 0; i < W * H; i++) set(t[i], 1, 0, 1, 1);
        return;
    }
    for (int i = 0; i < W * H; i++) {
        if (SRGB) {
            const uint8_t high[4] = {(uint8_t)(c[i][0] >> 8), (uint8_t)(c[i][1] >> 8), (uint8_t)(c[i][2] >> 8), (uint8_t)(c[i][3] >> 8)};
            set8<true>(t[i], high);
        } else
            for (int k = 0; k < 4; k++) t[i].f[k] = (float)(c[i][k] >> 4) / 4095;
    }
}

#define B(number, bytes, w, h, srgb, ...) {number, SOFT_KIND_FLOAT, bytes, srgb, nullptr, nullptr, w, h, __VA_ARGS__}
#define ASTC(number, w, h) B(number, 16, w, h, 1, astc<w, h, true>)
#define ASTC_LDR(number, w, h) B(number, 16, w, h, 0, astc<w, h, false>)
const SoftFormat formats[] = {
    B(130, 8, 4, 4, 0, bc1<false>), B(131, 8, 4, 4, 1, bc1<true>), B(132, 16, 4, 4, 0, bc2<false>), B(133, 16, 4, 4, 1, bc2<true>),
    B(134, 16, 4, 4, 0, bc3<false>), B(135, 16, 4, 4, 1, bc3<true>), B(140, 8, 4, 4, 0, bc4<uint8_t>), B(141, 8, 4, 4, 0, bc4<int8_t>),
    B(142, 16, 4, 4, 0, bc5<uint8_t>), B(143, 16, 4, 4, 0, bc5<int8_t>), B(150, 16, 4, 4, 0, bc6<true>), B(151, 16, 4, 4, 0, bc6<false>),
    B(152, 16, 4, 4, 0, bc7<false>), B(153, 16, 4, 4, 1, bc7<true>),
    B(170, 8, 4, 4, 0, eac_r<false>), B(172, 8, 4, 4, 0, eac_r<true>), B(174, 16, 4, 4, 0, eac_rg<false>), B(176, 16, 4, 4, 0, eac_rg<true>),
    B(178, 16, 4, 4, 0, etc2<false, Whole>), B(179, 16, 4, 4, 1, etc2<true, Whole>), B(180, 8, 4, 4, 0, etc2<false, NoAlpha>),
    B(181, 8, 4, 4, 1, etc2<true, NoAlpha>), B(182, 8, 4, 4, 0, etc2<false, OneBit>), B(183, 8, 4, 4, 1, etc2<true, OneBit>),
    ASTC(186, 4, 4), ASTC(187, 5, 4), ASTC(188, 5, 5), ASTC(189, 6, 5), ASTC(190, 6, 6), ASTC(192, 8, 5), ASTC(193, 8, 6), ASTC(194, 8, 8),
    ASTC(195, 10, 5), ASTC(196, 10, 6), ASTC(197, 10, 8), ASTC(198, 10, 10), ASTC(199, 12, 10), ASTC(200, 12, 12),
    ASTC_LDR(204, 4, 4), ASTC_LDR(205, 5, 4), ASTC_LDR(206, 5, 5), ASTC_LDR(207, 6, 5), ASTC_LDR(208, 6, 6), ASTC_LDR(210, 8, 5), ASTC_LDR(211, 8, 6),
    ASTC_LDR(212, 8, 8), ASTC_LDR(213, 10, 5), ASTC_LDR(214, 10, 6), ASTC_LDR(215, 10, 8), ASTC_LDR(216, 10, 10), ASTC_LDR(217, 12, 10), ASTC_LDR(218, 12, 12),
};

// Blocks this thread has read, by where they are. One counts only while its bytes are the same: what's written to the
// texture is seen without anyone telling.
struct Cached {
    const SoftFormat *format;
    uint64_t bytes[2];
    SoftTexel texel[144];
};
constexpr size_t Slots = 64;

}  // namespace

const SoftFormat *
soft_compressed_format(unsigned format)
{
    const SoftFormat *f = std::lower_bound(std::begin(formats), std::end(formats), format, [](const SoftFormat &a, unsigned b) { return a.format < b; });
    return f != std::end(formats) && f->format == format ? f : nullptr;
}

void
soft_compressed_texel(const SoftFormat *format, const uint8_t *block, unsigned x, unsigned y, SoftTexel *to)
{
    static thread_local std::unique_ptr<Cached[]> cache;
    if (!cache) cache.reset(new Cached[Slots]());
    Cached &c = cache[((uintptr_t)block >> 3 ^ (uintptr_t)block >> 9) % Slots];
    uint64_t bytes[2] = {0, 0};
    memcpy(bytes, block, format->bytes);
    if (c.format != format || c.bytes[0] != bytes[0] || c.bytes[1] != bytes[1]) {
        format->decode((const uint8_t *)bytes, c.texel);
        c.format = format, c.bytes[0] = bytes[0], c.bytes[1] = bytes[1];
    }
    *to = c.texel[y * format->block_width + x];
}
