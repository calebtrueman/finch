// SPDX-License-Identifier: MIT OR Apache-2.0
// Textures in shaders: sampling with filters, levels and comparisons, gathering, reading and
// writing texels, atomics, and what size they are.
#include "program.h"
#include <algorithm>
#include <arm_neon.h>
#include <cmath>
#include <cstring>

namespace air {
namespace {

using half = _Float16;

enum { ClampToEdge, MirrorClampToEdge, Repeat, MirrorRepeat, ClampToZero, ClampToBorder };
enum { Type1D, Type1DArray, Type2D, Type2DArray, Type2DMS, TypeCube, TypeCubeArray, Type3D, Type2DMSArray, TypeBuffer };

// Of 32 bits: read as halves, what a filter makes of them loses the bits that don't fit.
inline bool isLong(unsigned f) { return f == 55 || f == 105 || f == 125; }
inline float
cut(float v)
{
    half h = (half)v;
    uint16_t bits;
    memcpy(&bits, &h, 2);
    if (fabsf((float)h) > fabsf(v)) bits--;
    memcpy(&h, &bits, 2);
    return (float)h;
}
// Formats of floats no longer than a half: what a filter makes of them is one, too.
inline bool
keepsHalves(unsigned f)
{
    return f == 25 || f == 65 || f == 92 || f == 93 || f == 115 || f == 150 || f == 151;
}
// (a color's texture that's compared as if it were of depths is only sampled)
inline bool ofDepth(const SoftTexture &t) { return t.format->kind == SOFT_KIND_DEPTH || t.format->kind == SOFT_KIND_DEPTH_STENCIL; }
inline bool isReal(const SoftTexture &t) { return t.format->kind != SOFT_KIND_UINT && t.format->kind != SOFT_KIND_SINT && t.format->kind != SOFT_KIND_STENCIL; }

void
swizzle(const SoftTexture &t, SoftTexel &x)
{
    SoftTexel from = x;
    for (int c = 0; c < 4; c++) {
        uint8_t s = t.swizzle[c];
        if (s >= 2) x.u[c] = from.u[s - 2];
        else if (s == 1 && isReal(t)) x.f[c] = 1;
        else x.u[c] = s;
    }
}

// A texel that's there.
inline void
texel(const SoftTexture &t, uint32_t level, uint32_t slice, uint32_t x, uint32_t y, uint32_t z, uint32_t sample, SoftTexel &to)
{
    soft_load(&t, level, slice, x, y, z, sample, &to);
    if (t.swizzled) swizzle(t, to);
}

// Where a coordinate that may lie outside goes; -1 is the border.
[[gnu::always_inline]] inline int
address(int x, int size, uint8_t mode)
{
    if (x >= 0 && x < size) return x;
    switch (mode) {
    case ClampToEdge: return x < 0 ? 0 : size - 1;
    case MirrorClampToEdge: x = x < 0 ? -1 - x : x; return std::min(x, size - 1);
    case Repeat: x %= size; return x < 0 ? x + size : x;
    case MirrorRepeat: x %= 2 * size; if (x < 0) x += 2 * size; return x < size ? x : 2 * size - 1 - x;
    default: return -1;
    }
}

// The face of a cube a direction goes to, and where on it (0 to 1).
void
face(const float d[3], uint32_t &f, float &s, float &t)
{
    float x = fabsf(d[0]), y = fabsf(d[1]), z = fabsf(d[2]), m, a, b;
    if (x >= y && x >= z) f = d[0] < 0 ? 1 : 0, m = x, a = d[0] < 0 ? d[2] : -d[2], b = -d[1];
    else if (y >= z) f = d[1] < 0 ? 3 : 2, m = y, a = d[0], b = d[1] < 0 ? -d[2] : d[2];
    else f = d[2] < 0 ? 5 : 4, m = z, a = d[2] < 0 ? -d[0] : d[0], b = -d[1];
    s = m > 0 ? (a / m + 1) / 2 : 0.5f, t = m > 0 ? (b / m + 1) / 2 : 0.5f;
}
void
direction(uint32_t f, float s, float t, float d[3])
{
    float a = 2 * s - 1, b = 2 * t - 1;
    switch (f) {
    case 0: d[0] = 1, d[1] = -b, d[2] = -a; break;
    case 1: d[0] = -1, d[1] = -b, d[2] = a; break;
    case 2: d[0] = a, d[1] = 1, d[2] = b; break;
    case 3: d[0] = a, d[1] = -1, d[2] = -b; break;
    case 4: d[0] = a, d[1] = -b, d[2] = 1; break;
    default: d[0] = -a, d[1] = -b, d[2] = -1; break;
    }
}

struct Sampling {
    const SoftTexture &t;
    const SoftSampler &s;
    uint32_t slice;
    bool cube, compares;
    float reference;
    const int *offset;
};

// The texel at a place that may be outside of the level.
void
fetch(const Sampling &q, uint32_t level, int x, int y, int z, SoftTexel &to)
{
    const SoftLevel &l = q.t.level[level];
    int w = (int)l.width, h = (int)l.height, d = (int)l.depth;
    uint32_t slice = q.slice;
    if (q.cube) {
        bool aside = x < 0 || x >= w, above = y < 0 || y >= h;
        // At a corner are three texels: that of the face across x counts twice, and is to the side of the others.
        if (aside && above) {
            y = std::clamp(y, 0, h - 1);
            if (slice % 6 < 2) x = std::clamp(x, 0, w - 1), aside = false;
            above = false;
        }
        if (aside || above) {
            // Over an edge is the face that's there.
            float dir[3], s, t;
            uint32_t f;
            direction(slice % 6, ((float)x + .5f) / (float)w, ((float)y + .5f) / (float)h, dir);
            face(dir, f, s, t);
            slice = slice / 6 * 6 + f;
            x = std::clamp((int)(s * (float)w), 0, w - 1), y = std::clamp((int)(t * (float)h), 0, h - 1);
        }
    } else {
        x = address(x, w, q.s.s), y = address(y, h, q.s.t), z = address(z, d, q.s.r);
        if ((x | y | z) < 0) {
            bool white = q.s.border == 2, opaque = q.s.border >= 1;
            for (int c = 0; c < 4; c++) {
                bool one = c == 3 ? opaque : white;
                if (isReal(q.t)) to.f[c] = one ? 1 : 0; else to.u[c] = one;
            }
            return;
        }
    }
    texel(q.t, level, slice, (uint32_t)x, (uint32_t)y, (uint32_t)z, 0, to);
}

bool
passes(uint8_t compare, float a, float b)
{
    switch (compare) {
    case 0: return false;
    case 1: return a < b;
    case 2: return a == b;
    case 3: return a <= b;
    case 4: return a > b;
    case 5: return a != b;
    case 6: return a >= b;
    default: return true;
    }
}

inline void
tap(const Sampling &q, uint32_t level, int x, int y, int z, SoftTexel &to)
{
    fetch(q, level, x, y, z, to);
    if (q.compares) {
        float r = q.t.format->kind == SOFT_KIND_DEPTH && q.t.format->bytes == 2 ? std::clamp(q.reference, 0.f, 1.f) : q.reference;
        to.f[0] = passes(q.s.compare, r, to.f[0]);
        to.f[1] = to.f[2] = 0, to.f[3] = 1;
    }
}

// Texels' places to 1/256, as the GPU has them.
struct Position { int at; float part; };
[[gnu::always_inline]] inline Position
between(float x, uint8_t mode)
{
    if (!(fabsf(x) < 1e9f)) {
        // Infinitely far, or nowhere, which is after the end; what repeats has nothing left after the point there.
        if (mode != Repeat && mode != MirrorRepeat) return {x < 0 ? -(1 << 24) : 1 << 24, 0};
        x = 0;
    }
    int i = (int)floorf((x - .5f) * 256 + .5f);
    return {i >> 8, (float)(i & 255) / 256};
}
[[gnu::always_inline]] inline int
nearest(float x, uint8_t mode)
{
    return fabsf(x) < 1e9f ? (int)floorf(x) : mode == Repeat || mode == MirrorRepeat ? 0 : x < 0 ? -(1 << 24) : 1 << 24;
}

void
filtered(const Sampling &q, uint32_t level, const float c[3], bool linear, SoftTexel &to)
{
    const SoftLevel &l = q.t.level[level];
    float x = c[0], y = c[1], z = c[2];
    if (q.s.normalized || q.cube) x *= (float)l.width, y *= (float)l.height, z *= (float)l.depth;
    bool flat = l.depth == 1 && q.t.type != Type3D, line = q.t.type == Type1D || q.t.type == Type1DArray;
    if (!linear || !isReal(q.t)) {
        // (a direction right at a cube's edge stays on its face)
        if (q.cube) x = fminf(x, (float)l.width - .5f), y = fminf(y, (float)l.height - .5f);
        tap(q, level, nearest(x, q.s.s) + q.offset[0], line ? 0 : nearest(y, q.s.t) + q.offset[1], flat ? 0 : nearest(z, q.s.r) + q.offset[2], to);
        return;
    }
    Position px = between(x, q.s.s), py = line ? Position{0, 0} : between(y, q.s.t), pz = flat ? Position{0, 0} : between(z, q.s.r);
    px.at += q.offset[0];
    if (!line) py.at += q.offset[1];
    if (!flat) pz.at += q.offset[2];
    float sum[4] = {0, 0, 0, 0};
    bool first = true;
    for (int k = 0; k < 8; k++) {
        float weight = (k & 1 ? px.part : 1 - px.part) * (k & 2 ? py.part : 1 - py.part) * (k & 4 ? pz.part : 1 - pz.part);
        if (weight == 0) continue;
        SoftTexel v;
        tap(q, level, px.at + (k & 1), py.at + (k >> 1 & 1), pz.at + (k >> 2), v);
        for (int i = 0; i < 4; i++)
            if (q.s.reduction) sum[i] = first ? v.f[i] : q.s.reduction == 1 ? fminf(sum[i], v.f[i]) : fmaxf(sum[i], v.f[i]);
            else sum[i] += weight * v.f[i];
        first = false;
    }
    if (q.compares && !q.s.reduction) sum[0] = floorf(sum[0] * 4080 + .5f) / 4080;   // (what the GPU keeps of it)
    memcpy(to.f, sum, sizeof sum);
}

// How far apart threads' places in a texture are: a level, and for anisotropic filters which way and how often.
struct Detail { float lod = 0; uint32_t taps = 1; float along[3] = {0, 0, 0}; };

// The logarithm the GPU takes of how far apart they are: right at every quarter of an octave's start, straight between.
float
level(float x)
{
    static const float knots[5] = {0, 330 / 1024.f, 599 / 1024.f, 827 / 1024.f, 1};
    if (!(x > 0)) return -INFINITY;
    if (std::isinf(x)) return x;
    int e;
    float m = (frexpf(x, &e) * 2 - 1) * 4;
    int k = std::min((int)m, 3);
    return (float)(e - 1) + knots[k] + (knots[k + 1] - knots[k]) * (m - (float)k);
}

// The length the GPU takes across two axes: two straight lines, up to 2% off.
float
across(float a, float b)
{
    a = fabsf(a), b = fabsf(b);
    float most = fmaxf(a, b), least = fminf(a, b);
    return least * 2 <= most ? most + least * (3 / 16.f) : most * (49 / 64.f) + least * (21 / 32.f);
}
// (and across three: a quarter of the least one more)
float
across(float a, float b, float c)
{
    a = fabsf(a), b = fabsf(b), c = fabsf(c);
    float least = fminf(a, fminf(b, c)), most = fmaxf(a, fmaxf(b, c));
    return across(most, fmaxf(fminf(a, b), fminf(fmaxf(a, b), c))) + least * .25f;
}

// (implicit: these are a quad's own differences, whose diagonals count too)
Detail
detail(const SoftTexture &t, const SoftSampler &s, const float dx[3], const float dy[3], int dimensions, bool implicit)
{
    const SoftLevel &l = t.level[0];
    float size[3] = {(float)l.width, (float)l.height, (float)l.depth}, n[3], x = 0, y = 0;
    for (int i = 0; i < dimensions; i++) {
        n[i] = s.normalized ? size[i] : 1;
        x += dx[i] * dx[i] * n[i] * n[i], y += dy[i] * dy[i] * n[i] * n[i];
    }
    x = sqrtf(x), y = sqrtf(y);
    if (dimensions == 2) x = across(dx[0] * n[0], dx[1] * n[1]), y = across(dy[0] * n[0], dy[1] * n[1]);
    if (dimensions == 3) x = across(dx[0] * n[0], dx[1] * n[1], dx[2] * n[2]), y = across(dy[0] * n[0], dy[1] * n[1], dy[2] * n[2]);
    float major = fmaxf(x, y), minor = fminf(x, y);
    Detail d;
    if (s.anisotropy > 1 && major > 0) {
        float ratio = fminf(major / fmaxf(minor, 1e-20f), s.anisotropy);
        d.taps = (uint32_t)std::max(1.f, ceilf(ratio - 1e-3f));
        for (int i = 0; i < dimensions; i++) d.along[i] = x > y ? dx[i] : dy[i];
        major /= ratio;
        if (major < 1) d.taps = std::max(1u, std::min(d.taps, (uint32_t)ceilf(fmaxf(x, y))));
    }
    else if (implicit && dimensions == 2)
        major = fmaxf(major, fmaxf(across((dx[0] + dy[0]) * n[0], (dx[1] + dy[1]) * n[1]), across((dx[0] - dy[0]) * n[0], (dx[1] - dy[1]) * n[1])) * (11 / 16.f));
    else if (implicit && dimensions == 3)
        major = fmaxf(major, fmaxf(across((dx[0] + dy[0]) * n[0], (dx[1] + dy[1]) * n[1], (dx[2] + dy[2]) * n[2]),
                                   across((dx[0] - dy[0]) * n[0], (dx[1] - dy[1]) * n[1], (dx[2] - dy[2]) * n[2])) * (11 / 16.f));
    d.lod = level(major);
    return d;
}

template <class T> inline T
as(const SoftTexture &t, const SoftTexel &x, int c)
{
    if constexpr (std::is_same_v<T, float> || std::is_same_v<T, half>) return isReal(t) ? (T)x.f[c] : t.format->kind == SOFT_KIND_SINT ? (T)x.i[c] : (T)x.u[c];
    else return isReal(t) ? (T)x.f[c] : (T)x.u[c];
}

// What most sampling is, faster: every thread the same two-dimensional texture of one level and four bytes a texel, and
// the same sampler, with one filter and no border. The numbers are those of the general way. False: it's something else.
template <class T> bool
samplePlain(Wave &w, const TextureOp &op, const uint32_t *list, T *d)
{
    constexpr uint32_t None = TextureOp::None;
    if (op.kind != TextureOp::Sample || op.dimensions != 2 || op.cube || op.slice != None || !w.mask) return false;
    const uint64_t *textures = (const uint64_t *)(w.regs + list[op.texture]), *samplers = (const uint64_t *)(w.regs + list[op.sampler]);
    uint32_t one = (uint32_t)__builtin_ctz(w.mask);
    uint64_t others = 0;
    for (uint32_t l = 0; l < Lanes; l++) others |= w.mask >> l & 1 ? (textures[l] ^ textures[one]) | (samplers[l] ^ samplers[one]) : 0;
    if (others) return false;
    const SoftTexture *t = (const SoftTexture *)soft_handle_get(textures[one], SOFT_HANDLE_TEXTURE);
    const SoftSampler *s = (const SoftSampler *)soft_handle_get(samplers[one], SOFT_HANDLE_SAMPLER);
    if (!t || !s || !t->base || t->levels != 1 || t->swizzled || t->type != Type2D || (t->format->format != 70 && t->format->format != 80) || s->min != s->mag ||
        s->anisotropy > 1 || s->reduction || s->s >= ClampToZero || s->t >= ClampToZero)
        return false;
    const SoftLevel &level = t->level[0];
    const uint8_t *base = soft_texel(t, 0, 0, 0, 0, 0, 0);
    const uint64_t row = level.row_bytes;
    const int width = (int)level.width, height = (int)level.height;
    static const int32_t still[2 * Lanes] = {};
    const int32_t *offset = op.offset != None ? (const int32_t *)(w.regs + list[op.offset]) : still;
    const float *u = (const float *)(w.regs + list[op.coord]), *v = u + Lanes, across = s->normalized ? (float)width : 1, down = s->normalized ? (float)height : 1;
    static const uint8_t orders[2][16] = {{0, 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15}, {2, 1, 0, 3, 6, 5, 4, 7, 10, 9, 8, 11, 14, 13, 12, 15}};
    const uint8x16_t order = vld1q_u8(orders[t->format->format == 80]);
    const float32x4_t top = vdupq_n_f32(255);
    for (uint32_t left = w.mask; left; left &= left - 1) {
        uint32_t l = (uint32_t)__builtin_ctz(left);
        float x = u[l] * across, y = v[l] * down;
        float32x4_t out;
        if (!s->min) {
            uint32_t bits;
            memcpy(&bits, base + (uint64_t)address(nearest(y, s->t) + offset[Lanes + l], height, s->t) * row + (uint64_t)address(nearest(x, s->s) + offset[l], width, s->s) * 4, 4);
            uint8x16_t raw = vqtbl1q_u8(vreinterpretq_u8_u32(vdupq_n_u32(bits)), order);
            out = vdivq_f32(vcvtq_f32_u32(vmovl_u16(vget_low_u16(vmovl_u8(vget_low_u8(raw))))), top);
        } else {
            Position px = between(x, s->s), py = between(y, s->t);
            px.at += offset[l], py.at += offset[Lanes + l];
            const uint8_t *upper = base + (uint64_t)address(py.at, height, s->t) * row, *lower = base + (uint64_t)address(py.at + 1, height, s->t) * row;
            uint64_t x0 = (uint64_t)address(px.at, width, s->s) * 4, x1 = (uint64_t)address(px.at + 1, width, s->s) * 4;
            uint32_t bits[4];
            memcpy(&bits[0], upper + x0, 4), memcpy(&bits[1], upper + x1, 4), memcpy(&bits[2], lower + x0, 4), memcpy(&bits[3], lower + x1, 4);
            uint8x16_t raw = vqtbl1q_u8(vreinterpretq_u8_u32(vld1q_u32(bits)), order);
            uint16x8_t a = vmovl_u8(vget_low_u8(raw)), b = vmovl_high_u8(raw);
            out = vmulq_n_f32(vdivq_f32(vcvtq_f32_u32(vmovl_u16(vget_low_u16(a))), top), (1 - px.part) * (1 - py.part));
            out = vfmaq_n_f32(out, vdivq_f32(vcvtq_f32_u32(vmovl_high_u16(a)), top), px.part * (1 - py.part));
            out = vfmaq_n_f32(out, vdivq_f32(vcvtq_f32_u32(vmovl_u16(vget_low_u16(b))), top), (1 - px.part) * py.part);
            out = vfmaq_n_f32(out, vdivq_f32(vcvtq_f32_u32(vmovl_high_u16(b)), top), px.part * py.part);
        }
        T to[4];
        if constexpr (sizeof(T) == 2) vst1_f16((__fp16 *)to, vcvt_f16_f32(out)); else vst1q_f32((float *)to, out);
        for (uint32_t k = 0; k < op.components; k++) d[k * Lanes + l] = to[k];
    }
    return true;
}

template <class T> void
doSample(Wave &w, const Instr &i)
{
    const TextureOp &op = w.program->textures[(size_t)i.imm];
    const uint32_t *list = &w.program->lists[i.aux];
    if constexpr (std::is_same_v<T, float> || std::is_same_v<T, half>)
        if (samplePlain(w, op, list, w.reg<T>(i.dst))) return;
    auto at = [&](uint32_t k) { return w.regs + list[k]; };
    auto real = [&](uint32_t k, uint32_t l, uint32_t c = 0) { return ((const float *)at(k))[c * Lanes + l]; };
    auto whole = [&](uint32_t k, uint32_t l, uint32_t c = 0) { return ((const int32_t *)at(k))[c * Lanes + l]; };
    const uint64_t *textures = (const uint64_t *)at(op.texture), *samplers = (const uint64_t *)at(op.sampler);
    T *d = w.reg<T>(i.dst);
    uint64_t lastTexture = 0, lastSampler = 0;
    const SoftTexture *t = nullptr;
    const SoftSampler *s = nullptr;
    bool gather = op.kind == TextureOp::Gather || op.kind == TextureOp::GatherCompare;

    // (threads that don't run count for their quad's differences: they were there when the coordinates were worked out)
    for (uint32_t left = w.mask; left; left &= left - 1) {
        uint32_t l = (uint32_t)__builtin_ctz(left);
        if (textures[l] != lastTexture) t = (const SoftTexture *)soft_handle_get(lastTexture = textures[l], SOFT_HANDLE_TEXTURE);
        if (samplers[l] != lastSampler) s = (const SoftSampler *)soft_handle_get(lastSampler = samplers[l], SOFT_HANDLE_SAMPLER);
        SoftTexel out = {};
        float lod = 0;
        if (t && s && t->base) {
            int n = op.dimensions;
            float c[3] = {0, 0, 0};
            for (int k = 0; k < n; k++) c[k] = real(op.coord, l, (uint32_t)k);
            int offset[3] = {0, 0, 0};
            if (op.offset != TextureOp::None) for (int k = 0; k < n; k++) offset[k] = whole(op.offset, l, (uint32_t)k);
            uint32_t slice = op.slice != TextureOp::None ? (uint32_t)std::clamp(whole(op.slice, l), 0, (int)(t->slices / (op.cube ? 6 : 1)) - 1) : 0;
            float side[2] = {c[0], c[1]};
            if (op.cube) {
                uint32_t f;
                face(c, f, side[0], side[1]);
                slice = slice * 6 + f;
            }

            // Which level.
            Detail detailed;
            bool given = op.explicitLevel != TextureOp::None && at(op.explicitLevel)[l];
            if (given) lod = floorf(real(op.level, l) * 64) / 64;     // (as the GPU cuts it)
            // (a sampler that takes the first level with the same filter either way needn't know)
            else if (!gather && (op.kind == TextureOp::LOD || s->mip || s->anisotropy > 1 || s->min != s->mag)) {
                float dx[3] = {0, 0, 0}, dy[3] = {0, 0, 0};
                bool known = true;
                if (op.gradient)
                    for (int k = 0; k < n; k++) dx[k] = real(op.dx, l, (uint32_t)k), dy[k] = real(op.dy, l, (uint32_t)k);
                else if (w.quads) {
                    uint32_t q = l & ~3u;
                    for (int k = 0; k < n; k++) {
                        dx[k] = real(op.coord, q + 1, (uint32_t)k) - real(op.coord, q, (uint32_t)k);
                        dy[k] = real(op.coord, q + 2, (uint32_t)k) - real(op.coord, q, (uint32_t)k);
                    }
                } else
                    known = false;
                if (op.cube && known) {
                    // On the face this thread is on: how much its place changes with the direction.
                    float major = fmaxf(fabsf(c[0]), fmaxf(fabsf(c[1]), fabsf(c[2])));
                    uint32_t f = slice % 6;
                    float mapped[2][2];
                    for (int way = 0; way < 2; way++) {
                        // (by the rule for a quotient: d(a/m) = (da·m - a·dm) / m²)
                        const float *e = way ? dy : dx;
                        static const struct { int8_t s, ssign, t, tsign, m, msign; } axes[6] = {
                            {2, -1, 1, -1, 0, 1}, {2, 1, 1, -1, 0, -1}, {0, 1, 2, 1, 1, 1}, {0, 1, 2, -1, 1, -1}, {0, 1, 1, -1, 2, 1}, {0, -1, 1, -1, 2, -1}};
                        auto &x = axes[f];
                        float dm = e[x.m] * x.msign;
                        mapped[way][0] = (e[x.s] * x.ssign * major - c[x.s] * x.ssign * dm) / (major * major) / 2;
                        mapped[way][1] = (e[x.t] * x.tsign * major - c[x.t] * x.tsign * dm) / (major * major) / 2;
                    }
                    dx[0] = mapped[0][0], dx[1] = mapped[0][1], dy[0] = mapped[1][0], dy[1] = mapped[1][1];
                    detailed = detail(*t, *s, dx, dy, 2, !op.gradient);
                } else if (known)
                    detailed = detail(*t, *s, dx, dy, n, !op.gradient);
                lod = known ? detailed.lod : 0;
                if (op.level != TextureOp::None && op.kind != TextureOp::LOD) lod += real(op.level, l);
                lod += s->lod_bias;
            }
            if (op.kind == TextureOp::LOD) {
                lod = s->mip == 1 && op.clamped ? ceilf(lod - .5f) : floorf(lod * 256 + .5f) / 256;
                if (op.clamped) lod = std::clamp(lod, fmaxf(s->lod_min, 0), fminf(s->lod_max, (float)(t->levels - 1)));
                d[l] = (T)lod;
                continue;
            }
            lod = fminf(fmaxf(lod, s->lod_min), s->lod_max);
            if (op.minLod != TextureOp::None) lod = fmaxf(lod, real(op.minLod, l));

            Sampling q{*t, *s, slice, op.cube, (op.kind == TextureOp::Compare || op.kind == TextureOp::GatherCompare) && ofDepth(*t),
                       op.reference != TextureOp::None ? real(op.reference, l) : 0, offset};
            if (op.cube) c[0] = side[0], c[1] = side[1], c[2] = 0;
            if (gather) {
                float x = c[0], y = c[1];
                if (s->normalized || op.cube) x *= (float)t->level[0].width, y *= (float)t->level[0].height;
                int px = between(x, s->s).at + offset[0], py = between(y, s->t).at + offset[1];
                int which = op.component != TextureOp::None ? whole(op.component, l) & 3 : 0;
                static const int dx[4] = {0, 1, 1, 0}, dy[4] = {1, 1, 0, 0};
                for (int k = 0; k < 4; k++) {
                    SoftTexel v;
                    tap(q, 0, px + dx[k], py + dy[k], 0, v);
                    out.u[k] = v.u[which];
                }
            } else {
                bool linear = lod > 0 ? s->min : s->mag;
                uint32_t last = t->levels - 1, level = 0, next = 0;
                float part = 0;
                lod = fminf(fmaxf(lod, 0), (float)last);
                if (s->mip == 1) level = next = std::min((uint32_t)ceilf(lod - .5f), last);   // (halfway: the finer)
                else if (s->mip == 2) {
                    float e = floorf(lod * 256 + .5f) / 256;
                    level = (uint32_t)e, next = std::min(level + 1, last), part = e - floorf(e);
                }
                float sum[4] = {0, 0, 0, 0};
                for (uint32_t k = 0; k < detailed.taps; k++) {
                    float p[3];
                    float away = detailed.taps > 1 ? ((float)k + .5f) / (float)detailed.taps - .5f : 0;
                    for (int e = 0; e < 3; e++) p[e] = c[e] + detailed.along[e] * away;
                    filtered(q, level, p, linear, out);
                    if (part > 0) {
                        SoftTexel more;
                        filtered(q, next, p, linear, more);
                        for (int e = 0; e < 4; e++)
                            out.f[e] = s->reduction == 1 ? fminf(out.f[e], more.f[e]) : s->reduction == 2 ? fmaxf(out.f[e], more.f[e])
                                                                                                         : out.f[e] + (more.f[e] - out.f[e]) * part;
                    }
                    if (detailed.taps > 1) for (int e = 0; e < 4; e++) sum[e] += out.f[e] / (float)detailed.taps;
                }
                if (detailed.taps > 1 && isReal(*t)) memcpy(out.f, sum, sizeof sum);
                if (keepsHalves(t->format->format)) for (float &f : out.f) f = (float)(half)f;
                if (std::is_same_v<T, half> && isLong(t->format->format)) for (float &f : out.f) f = cut(f);
            }
            for (uint32_t k = 0; k < op.components; k++) d[k * Lanes + l] = as<T>(*t, out, (int)k);
        } else
            for (uint32_t k = 0; k < op.components; k++) d[k * Lanes + l] = (T)0;
    }
}

struct Spot { const SoftTexture *t; uint32_t level, slice, x, y, z, sample; };

// Where a thread's texel is; false when there's none.
bool
spot(const Wave &w, const TextureOp &op, const uint32_t *list, uint32_t l, Spot &p)
{
    auto whole = [&](uint32_t k, uint32_t c = 0) { return ((const uint32_t *)(w.regs + list[k]))[c * Lanes + l]; };
    p.t = (const SoftTexture *)soft_handle_get(((const uint64_t *)(w.regs + list[op.texture]))[l], SOFT_HANDLE_TEXTURE);
    if (!p.t || !p.t->base) return false;
    p.level = op.level != TextureOp::None ? whole(op.level) : 0;
    p.slice = op.slice != TextureOp::None ? whole(op.slice) : 0;
    if (op.cube) {
        uint32_t f = whole(op.face);
        if (f > 5) return false;
        p.slice = p.slice * 6 + f;
    }
    p.sample = op.sample != TextureOp::None ? whole(op.sample) : 0;
    p.x = whole(op.coord), p.y = op.dimensions > 1 ? whole(op.coord, 1) : 0, p.z = op.dimensions > 2 ? whole(op.coord, 2) : 0;
    if (p.level >= p.t->levels || p.slice >= p.t->slices || p.sample >= p.t->samples) return false;
    const SoftLevel &v = p.t->level[p.level];
    return p.x < v.width && p.y < v.height && p.z < v.depth;
}

template <class T> void
doRead(Wave &w, const Instr &i)
{
    const TextureOp &op = w.program->textures[(size_t)i.imm];
    const uint32_t *list = &w.program->lists[i.aux];
    T *d = w.reg<T>(i.dst);
    for (uint32_t left = w.mask; left; left &= left - 1) {
        uint32_t l = (uint32_t)__builtin_ctz(left);
        Spot p;
        SoftTexel x = {};
        bool there = spot(w, op, list, l, p);
        if (there) texel(*p.t, p.level, p.slice, p.x, p.y, p.z, p.sample, x);
        for (uint32_t k = 0; k < op.components; k++) d[k * Lanes + l] = there ? as<T>(*p.t, x, (int)k) : (T)0;
    }
}

template <class T> void
doWrite(Wave &w, const Instr &i)
{
    const TextureOp &op = w.program->textures[(size_t)i.imm];
    const uint32_t *list = &w.program->lists[i.aux];
    const T *v = (const T *)(w.regs + list[op.value]);
    for (uint32_t left = w.writers(); left; left &= left - 1) {
        uint32_t l = (uint32_t)__builtin_ctz(left);
        Spot p;
        if (!spot(w, op, list, l, p) || !p.t->format->store) continue;
        SoftTexel x = {};
        bool real = isReal(*p.t), sign = p.t->format->kind == SOFT_KIND_SINT;
        for (uint32_t k = 0; k < op.components; k++) {
            T e = v[k * Lanes + l];
            if (real) x.f[k] = (float)e;
            else if constexpr (std::is_integral_v<T>) x.i[k] = sign ? (int32_t)(std::make_signed_t<T>)e : (int32_t)(uint32_t)e;
            else x.i[k] = (int32_t)e;
        }
        p.t->format->store(soft_texel(p.t, p.level, p.slice, p.x, p.y, p.z, p.sample), &x);
    }
}

// On textures of one 32-bit integer a texel (or of two, for 64-bit ones: not here).
void
doAtomic(Wave &w, const Instr &i)
{
    const TextureOp &op = w.program->textures[(size_t)i.imm];
    const uint32_t *list = &w.program->lists[i.aux];
    const uint32_t *v = op.value != TextureOp::None ? (const uint32_t *)(w.regs + list[op.value]) : nullptr;
    uint32_t *d = op.atomic == 's' ? nullptr : w.reg<uint32_t>(i.dst);
    for (uint32_t left = w.mask; left; left &= left - 1) {
        uint32_t l = (uint32_t)__builtin_ctz(left), old = 0;
        Spot p;
        if (!(w.helpers >> l & 1) && spot(w, op, list, l, p) && p.t->format->bytes == 4) {
            uint32_t *at = (uint32_t *)soft_texel(p.t, p.level, p.slice, p.x, p.y, p.z, p.sample), x = v ? v[l] : 0;
            bool sign = p.t->format->kind == SOFT_KIND_SINT;
            switch (op.atomic) {
            case 'l': old = __atomic_load_n(at, __ATOMIC_RELAXED); break;
            case 's': __atomic_store_n(at, x, __ATOMIC_RELAXED); break;
            case 'x': old = __atomic_exchange_n(at, x, __ATOMIC_RELAXED); break;
            case '+': old = __atomic_fetch_add(at, x, __ATOMIC_RELAXED); break;
            case '-': old = __atomic_fetch_sub(at, x, __ATOMIC_RELAXED); break;
            case '&': old = __atomic_fetch_and(at, x, __ATOMIC_RELAXED); break;
            case '|': old = __atomic_fetch_or(at, x, __ATOMIC_RELAXED); break;
            case '^': old = __atomic_fetch_xor(at, x, __ATOMIC_RELAXED); break;
            case '?': {
                old = ((const uint32_t *)(w.regs + list[op.expected]))[l];
                __atomic_compare_exchange_n(at, &old, x, false, __ATOMIC_RELAXED, __ATOMIC_RELAXED);
                break;
            }
            case '<': old = sign ? (uint32_t)__atomic_fetch_min((int32_t *)at, (int32_t)x, __ATOMIC_RELAXED) : __atomic_fetch_min(at, x, __ATOMIC_RELAXED); break;
            case '>': old = sign ? (uint32_t)__atomic_fetch_max((int32_t *)at, (int32_t)x, __ATOMIC_RELAXED) : __atomic_fetch_max(at, x, __ATOMIC_RELAXED); break;
            }
        }
        if (d) for (uint32_t k = 0; k < op.components; k++) d[k * Lanes + l] = k ? (k == 3) : old;
    }
}

void
doAsk(Wave &w, const Instr &i)
{
    const TextureOp &op = w.program->textures[(size_t)i.imm];
    const uint32_t *list = &w.program->lists[i.aux];
    const uint64_t *textures = (const uint64_t *)(w.regs + list[op.texture]);
    for (uint32_t l = 0; l < Lanes; l++) {
        const SoftTexture *t = w.mask >> l & 1 ? (const SoftTexture *)soft_handle_get(textures[l], SOFT_HANDLE_TEXTURE) : nullptr;
        if (op.kind == TextureOp::IsNull) { w.reg<uint8_t>(i.dst)[l] = !t; continue; }
        uint32_t level = op.level != TextureOp::None ? ((const uint32_t *)(w.regs + list[op.level]))[l] : 0, v = 0;
        if (t && level < t->levels)
            switch (op.kind) {
            case TextureOp::Width: v = t->level[level].width; break;
            case TextureOp::Height: v = t->level[level].height; break;
            case TextureOp::Depth: v = t->level[level].depth; break;
            case TextureOp::Levels: v = t->levels; break;
            case TextureOp::Samples: v = t->samples; break;
            case TextureOp::Slices: v = t->slices / (op.cube ? 6 : 1); break;
            default: break;
            }
        w.reg<uint32_t>(i.dst)[l] = v;
    }
}

}  // namespace

Handler
textureHandler(const TextureOp &op)
{
#define BY_ELEMENT(f) switch (op.element) { case F32: return f<float>; case F16: return f<half>; case I32: return f<uint32_t>; case I16: return f<uint16_t>; default: return nullptr; }
    switch (op.kind) {
    case TextureOp::Sample: case TextureOp::Compare: case TextureOp::Gather: case TextureOp::GatherCompare: case TextureOp::LOD: BY_ELEMENT(doSample)
    case TextureOp::Read: BY_ELEMENT(doRead)
    case TextureOp::Write: BY_ELEMENT(doWrite)
    case TextureOp::Atomic: return op.element == I32 ? doAtomic : nullptr;
    default: return doAsk;
    }
}

}  // namespace air
