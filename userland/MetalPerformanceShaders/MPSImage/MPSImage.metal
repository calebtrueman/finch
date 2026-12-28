// SPDX-License-Identifier: MIT OR Apache-2.0
// The image filters. Plainly written: each says what the documentation does.
#include <metal_stdlib>
using namespace metal;
#include "MPSKernels.h"

typedef texture2d<float, access::read> From;
typedef texture2d<float, access::write> To;

static float4 look(From t, int2 p, MPSLook l)
{
    int2 size = int2(t.get_width(), t.get_height());
    if (l.clamps) p = clamp(p, int2(0), size - 1);
    else if (any(p < 0) || any(p >= size)) return float4(0, 0, 0, l.opaque);
    return t.read(uint2(p));
}
static float gray(float4 p, float4 by) { return dot(p.xyz, by.xyz); }

kernel void arithmetic(From a [[texture(0)]], From b [[texture(1)]], To to [[texture(2)]], constant MPSWork &w [[buffer(0)]], uint2 i [[thread_position_in_grid]])
{
    float4 x = look(a, w.first.offset + int2(i * w.step), w.first) * w.a, y = look(b, w.second.offset + int2(i * w.step2), w.second) * w.b, r;
    switch (w.op) {
    case 0: r = x + y; break;
    case 1: r = x - y; break;
    case 2: r = x * y; break;
    default: r = x / y;
    }
    to.write(clamp(r + w.c, w.low, w.high), i + w.origin);
}

/* op: which of the five; b: there is more than one channel, so what decides is the gray value and alpha stays. */
kernel void threshold(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], uint2 i [[thread_position_in_grid]])
{
    float4 p = look(from, w.first.offset + int2(i), w.first);
    float v = w.b ? gray(p, w.gray) : p.x, r;
    bool over = v > w.a;
    switch (w.op) {
    case 0: r = over ? w.high : 0; break;
    case 1: r = over ? 0 : w.high; break;
    case 2: r = over ? w.a : v; break;
    case 3: r = over ? v : 0; break;
    default: r = over ? 0 : v;
    }
    to.write(float4(float3(r), p.w), i + w.origin);
}

/* The largest (op 0) or smallest of a line; twice makes a rectangle. */
kernel void area(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], uint2 i [[thread_position_in_grid]])
{
    int2 at = w.first.offset + int2(i);
    float4 r = look(from, at, w.first);
    for (int k = -w.radius; k <= w.radius; k++) {
        float4 v = look(from, at + k * w.along, w.first);
        r = w.op ? min(r, v) : max(r, v);
    }
    to.write(r, i + w.origin);
}
kernel void probe(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], constant float *values [[buffer(1)]], uint2 i [[thread_position_in_grid]])
{
    int2 at = w.first.offset + int2(i);
    float4 r = w.op ? INFINITY : -INFINITY;
    for (int y = -w.radius2; y <= w.radius2; y++)
        for (int x = -w.radius; x <= w.radius; x++) {
            float4 v = look(from, at + int2(x, y), w.first);
            float by = *values++;
            r = w.op ? min(r, v + by) : max(r, v - by);
        }
    to.write(r, i + w.origin);
}

/* radius and radius2: half of the width and height. */
kernel void convolution(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], constant float *weights [[buffer(1)]], uint2 i [[thread_position_in_grid]])
{
    int2 at = w.first.offset + int2(i);
    float4 r = 0;
    for (int y = -w.radius2; y <= w.radius2; y++)
        for (int x = -w.radius; x <= w.radius; x++) r += look(from, at + int2(x, y), w.first) * *weights++;
    to.write(r + w.a, i + w.origin);
}

/* b: the source is made gray first. */
kernel void sobel(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], uint2 i [[thread_position_in_grid]])
{
    float4 p[9];
    for (int k = 0; k < 9; k++) {
        p[k] = look(from, w.first.offset + int2(i) + int2(k % 3 - 1, k / 3 - 1), w.first);
        if (w.b) p[k] = gray(p[k], w.gray);
    }
    float4 x = p[2] - p[0] + 2 * (p[5] - p[3]) + p[8] - p[6], y = p[6] - p[0] + 2 * (p[7] - p[1]) + p[8] - p[2];
    to.write(float4(sqrt(x * x + y * y).xyz, 1), i + w.origin);
}

/* Of bytes (b: alpha stays as it is): how many are below each half of what's left finds the middle one in eight steps. */
kernel void median(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], uint2 i [[thread_position_in_grid]])
{
    int2 at = w.first.offset + int2(i);
    int half_ = ((2 * w.radius + 1) * (2 * w.radius + 1)) / 2;
    int4 low = 0;
    for (int bit = 128; bit; bit >>= 1) {
        int4 middle = low + bit, below = 0;
        for (int y = -w.radius; y <= w.radius; y++)
            for (int x = -w.radius; x <= w.radius; x++) below += select(int4(0), int4(1), int4(rint(look(from, at + int2(x, y), w.first) * 255)) < middle);
        low = select(low, middle, below <= half_);
    }
    float4 r = float4(low) / 255;
    if (w.b) r.w = look(from, at, w.first).w;
    to.write(r, i + w.origin);
}

kernel void transpose(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], uint2 i [[thread_position_in_grid]])
{
    to.write(look(from, w.first.offset + int2(i.yx), w.first), i + w.origin);
}

/* Sums up to each pixel along lines, then of those lines: a thread a line. op: of squares. */
kernel void sums(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], uint line [[thread_position_in_grid]])
{
    float4 sum = 0;
    int2 across = 1 - w.along;
    int n = w.along.x ? w.size.x : w.size.y;
    for (int k = 0; k < n; k++) {
        int2 i = k * w.along + int(line) * across;
        float4 v = look(from, w.first.offset + i, w.first);
        sum += w.op ? v * v : v;
        to.write(sum, uint2(i) + w.origin);
    }
}

/* What the reductions and statistics know of a line, a thread a line. (Lines outside the source are 0.) */
struct Line { float4 low, high, sum, squares; };
kernel void lines(From from [[texture(0)]], constant MPSWork &w [[buffer(0)]], device Line *all [[buffer(1)]], uint line [[thread_position_in_grid]])
{
    Line l = {INFINITY, -INFINITY, 0, 0};
    int n = w.along.x ? w.size.x : w.size.y;
    for (int k = 0; k < n; k++) {
        float4 v = look(from, w.first.offset + k * w.along + int(line) * (1 - w.along), w.first);
        l.low = min(l.low, v), l.high = max(l.high, v), l.sum += v, l.squares += v * v;
    }
    all[line] = l;
}
/* op: smallest, largest, mean, sum. a: how many pixels a line has. */
kernel void reduced(To to [[texture(0)]], constant MPSWork &w [[buffer(0)]], const device Line *all [[buffer(1)]], uint line [[thread_position_in_grid]])
{
    const device Line &l = all[line];
    to.write(w.op == 0 ? l.low : w.op == 1 ? l.high : w.op == 2 ? l.sum / w.a : l.sum, w.origin + uint2(w.along * int(line)));
}
/* op: smallest and largest, mean and variance, mean. size.y lines of size.x pixels. */
kernel void statistics(To to [[texture(0)]], constant MPSWork &w [[buffer(0)]], const device Line *all [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    Line l = {INFINITY, -INFINITY, 0, 0};
    for (uint k = 0; k < w.size.y; k++) {
        const device Line &one = all[k];
        l.low = min(l.low, one.low), l.high = max(l.high, one.high), l.sum += one.sum, l.squares += one.squares;
    }
    float n = float(w.size.x) * w.size.y;
    float4 mean = l.sum / n;
    float4 r = w.op == 0 ? (i ? l.high : l.low) : i ? l.squares / n - mean * mean : mean;
    to.write(r, w.origin + uint2(i, 0));
}

kernel void bilinear(texture2d<float> from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], sampler s [[sampler(0)]], uint2 i [[thread_position_in_grid]])
{
    float2 at = (float2(i) + 0.5f) * w.scale.xy + w.scale.zw;
    to.write(from.sample(s, at / float2(from.get_width(), from.get_height()), level(0)), i + w.origin);
}

static float lanczos(float x)
{
    x = fabs(x);
    if (x < 1e-5f) return 1;
    if (x >= 3) return 0;
    float a = x * M_PI_F;
    return 3 * sin(a) * sin(a / 3) / (a * a);
}
/* One direction. a: source pixels to one of the destination, b: where the first looks, c: how wide the filter is stretched. */
kernel void resample(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], uint2 i [[thread_position_in_grid]])
{
    int2 across = 1 - w.along;
    int k = w.along.x ? i.x : i.y;
    float at = (float(k) + 0.5f) * w.a + w.b - 0.5f, reach = 3 * w.c, total = 0;
    float4 r = 0;
    for (int n = int(ceil(at - reach)); n <= int(floor(at + reach)); n++) total += lanczos((float(n) - at) / w.c);
    for (int n = int(ceil(at - reach)); n <= int(floor(at + reach)); n++)
        r += look(from, w.first.offset + n * w.along + int2(i) * across, w.first) * lanczos((float(n) - at) / w.c) / total;
    to.write(r, i + w.origin);
}
