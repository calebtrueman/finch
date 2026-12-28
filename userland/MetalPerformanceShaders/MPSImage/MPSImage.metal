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
    int2 at = w.first.offset + int2(i * w.step);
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

/* --- histograms. radius: how many bins; op: how many channels --- */

static uint4 bins(float4 v, float4 least, float4 most, int n)
{
    return min(uint4((clamp(v, least, most) - least) / (most - least) * n), uint4(n - 1));
}
/* op with 256 added: the range is also what's in the 2 pixels of a texture. */
kernel void counted(From from [[texture(0)]], From ends [[texture(1)]], constant MPSWork &w [[buffer(0)]], device atomic_uint *all [[buffer(1)]], uint2 i [[thread_position_in_grid]])
{
    float4 v = from.read(uint2(w.first.offset + int2(i))), least = w.least, most = w.most;
    if (w.op & 256) least = max(least, ends.read(uint2(0, 0))), most = min(most, ends.read(uint2(1, 0)));
    uint4 bin = bins(v, least, most, w.radius);
    for (int c = 0; c < (w.op & 255); c++)
        if (v[c] >= w.over[c]) atomic_fetch_add_explicit(&all[c * w.radius + bin[c]], 1, memory_order_relaxed);
}
/* A thread a channel: how much of all is in each bin or below. */
kernel void cumulative(constant MPSWork &w [[buffer(0)]], const device uint *all [[buffer(1)]], device float *table [[buffer(2)]], uint c [[thread_position_in_grid]])
{
    uint total = 0, sum = 0;
    for (int i = 0; i < w.radius; i++) total += all[c * w.radius + i];
    for (int i = 0; i < w.radius; i++) sum += all[c * w.radius + i], table[c * w.radius + i] = total ? float(sum) / total : 0;
}
/* Where another picture has as much below. */
kernel void specified(constant MPSWork &w [[buffer(0)]], const device uint *source [[buffer(1)]], const device uint *wanted [[buffer(2)]], device float *table [[buffer(3)]], uint c [[thread_position_in_grid]])
{
    source += c * w.radius, wanted += c * w.radius;
    float total = 0, all = 0, sum = 0, below = 0;
    for (int i = 0; i < w.radius; i++) total += source[i], all += wanted[i];
    int z = 0;
    below = wanted[0];
    for (int i = 0; i < w.radius; i++) {
        sum += source[i];
        while (z < w.radius - 1 && below * total < sum * all) below += wanted[++z];
        table[c * w.radius + i] = float(z) / w.radius;
    }
}
kernel void looked(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], const device float *table [[buffer(1)]], uint2 i [[thread_position_in_grid]])
{
    float4 v = look(from, w.first.offset + int2(i), w.first);
    uint4 bin = bins(v, w.least, w.most, w.radius);
    for (int c = 0; c < w.op; c++) v[c] = w.least[c] + table[c * w.radius + bin[c]] * (w.most[c] - w.least[c]);
    to.write(v, i + w.origin);
}

/* --- pyramids --- */

/* The smaller picture (small) with zeros between its pixels, filtered: taken from (op 0) or added to a level. a: scale, b: bias. */
kernel void between(From from [[texture(0)]], From small [[texture(1)]], To to [[texture(2)]], constant MPSWork &w [[buffer(0)]], constant float *weights [[buffer(1)]], uint2 i [[thread_position_in_grid]])
{
    float4 r = 0, v = from.read(i);
    for (int y = -w.radius2; y <= w.radius2; y++)
        for (int x = -w.radius; x <= w.radius; x++) {
            int2 at = int2(i) + int2(x, y);
            float by = *weights++;
            if (!((at.x | at.y) & 1)) r += look(small, at >> 1, w.second) * by;
        }
    to.write(w.op ? (v - w.b) / w.a + r : (v - r) * w.a + w.b, i);
}

/* --- distances --- */

/* How far the next pixel that isn't 0 is in the column, a thread a column; then in all. radius: farther than any. */
kernel void apart(From from [[texture(0)]], constant MPSWork &w [[buffer(0)]], device int *column [[buffer(1)]], uint x [[thread_position_in_grid]])
{
    int width = from.get_width(), height = from.get_height(), last = w.radius;
    for (int y = 0; y < height; y++) last = from.read(uint2(x, y)).x != 0 ? 0 : min(last + 1, w.radius), column[y * width + x] = last;
    for (int y = height - 1, near = w.radius; y >= 0; y--) near = min(column[y * width + x], min(near + 1, w.radius)), column[y * width + x] = near;
}
kernel void distances(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], const device int *column [[buffer(1)]], uint2 i [[thread_position_in_grid]])
{
    int width = from.get_width();
    int2 at = int2(i + w.origin);
    float best = INFINITY;
    if (at.y < int(from.get_height()))
        for (int x = 0; x < width; x++) {
            float down = column[at.y * width + x], across = x - at.x;
            if (down < w.radius) best = min(best, across * across + down * down);
        }
    to.write(best == INFINITY ? FLT_MAX : sqrt(best), i + w.origin);
}

/* --- keypoints --- */

struct Place { int2 origin, size; };
struct Keypoint { ushort2 at; float value; };
/* A thread a region, line by line. radius: how many there's room for. */
kernel void keypoints(From from [[texture(0)]], constant MPSWork &w [[buffer(0)]], const device Place *places [[buffer(1)]], device uint *counts [[buffer(2)]], device Keypoint *all [[buffer(3)]], uint r [[thread_position_in_grid]])
{
    Place p = places[r];
    int n = 0;
    for (int y = p.origin.y; y < p.origin.y + p.size.y; y++)
        for (int x = p.origin.x; x < p.origin.x + p.size.x; x++) {
            float v = from.read(uint2(x, y)).x;
            if (v < w.a || n == w.radius) continue;
            all[int(r) * w.radius + n++] = {ushort2(x, y), v * 255};
        }
    counts[r] = n;
}

/* --- the guided filter --- */

/* What's in a window of radius, with the nearest pixels of the edge for what's outside, or without that when there are weights, as on macOS: the line of guidance that comes nearest the source. a: epsilon; b: there are weights. */
kernel void regression(From from [[texture(0)]], From guide [[texture(1)]], To to [[texture(2)]], From trust [[texture(3)]], constant MPSWork &w [[buffer(0)]], uint2 i [[thread_position_in_grid]])
{
    int2 last = int2(from.get_width(), from.get_height()) - 1;
    float n = 0, p = 0;
    float3 g = 0, gp = 0, rx = 0, ry = 0;     /* sums: rx is rr rg rb, ry is gg gb bb */
    for (int y = -w.radius; y <= w.radius; y++)
        for (int x = -w.radius; x <= w.radius; x++) {
            int2 place = int2(i) + int2(x, y), near = clamp(place, int2(0), last);
            if (w.b && any(place != near)) continue;
            uint2 at = uint2(near);
            float t = w.b ? trust.read(at).x : 1, s = from.read(at).x;
            float3 c = guide.read(at).xyz;
            n += t, p += t * s, g += t * c, gp += t * s * c, rx += t * c.x * c, ry += t * float3(c.y * c.y, c.y * c.z, c.z * c.z);
        }
    if (n <= 0) {
        to.write(float4(0), i);
        return;
    }
    p /= n, g /= n, gp = gp / n - g * p, rx = rx / n - g.x * g, ry = ry / n - float3(g.y * g.y, g.y * g.z, g.z * g.z);
    rx.x += w.a, ry.x += w.a, ry.z += w.a;
    float3 c0 = float3(rx.x, rx.y, rx.z), c1 = float3(rx.y, ry.x, ry.y), c2 = float3(rx.z, ry.y, ry.z);
    float3 i0 = cross(c1, c2), i1 = cross(c2, c0), i2 = cross(c0, c1);
    float d = dot(c0, i0);
    float3 a = d != 0 ? float3(dot(i0, gp), dot(i1, gp), dot(i2, gp)) / d : float3(0);
    to.write(float4(a, p - dot(a, g)), i);
}
/* The same with each channel for itself. */
kernel void regressions(From from [[texture(0)]], From guide [[texture(1)]], To toA [[texture(2)]], To toB [[texture(3)]], From trust [[texture(4)]], constant MPSWork &w [[buffer(0)]], uint2 i [[thread_position_in_grid]])
{
    int2 last = int2(from.get_width(), from.get_height()) - 1;
    float n = 0;
    float4 p = 0, g = 0, gp = 0, gg = 0;
    for (int y = -w.radius; y <= w.radius; y++)
        for (int x = -w.radius; x <= w.radius; x++) {
            int2 place = int2(i) + int2(x, y), near = clamp(place, int2(0), last);
            if (w.b && any(place != near)) continue;
            uint2 at = uint2(near);
            float t = w.b ? trust.read(at).x : 1;
            float4 s = from.read(at), c = guide.read(at);
            n += t, p += t * s, g += t * c, gp += t * s * c, gg += t * c * c;
        }
    n = n > 0 ? n : 1;
    p /= n, g /= n;
    float4 a = (gp / n - g * p) / (gg / n - g * g + w.a);
    a = select(float4(0), a, isfinite(a));
    toA.write(a, i), toB.write(p - a * g, i);
}
/* The mean of as much of the window as there is. */
kernel void mean(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], uint2 i [[thread_position_in_grid]])
{
    int2 size = int2(from.get_width(), from.get_height()), low = max(int2(i) - w.radius, int2(0)), high = min(int2(i) + w.radius, size - 1), n = high - low + 1;
    float4 r = 0;
    for (int y = low.y; y <= high.y; y++)
        for (int x = low.x; x <= high.x; x++) r += from.read(uint2(x, y));
    to.write(r / float(n.x * n.y), i);
}
/* b: with one texture for each channel's factor, and another for what's added. a: scale, c: offset. */
kernel void reconstruction(From guide [[texture(0)]], texture2d<float> a [[texture(1)]], texture2d<float> b [[texture(2)]], To to [[texture(3)]], constant MPSWork &w [[buffer(0)]], sampler s [[sampler(0)]], uint2 i [[thread_position_in_grid]])
{
    float2 at = (float2(i) + 0.5f) / float2(w.size);
    float4 c = guide.read(i), f = a.sample(s, at, level(0));
    float4 r = w.b ? c * f + b.sample(s, at, level(0)) : float4(dot(c.xyz, f.xyz) + f.w);
    to.write(r * w.a + w.c, i);
}

/* --- Canny's edges --- */

static float2x4 gradient(From t, int2 at)
{
    float4 p[9];
    int2 last = int2(t.get_width(), t.get_height()) - 1;
    for (int k = 0; k < 9; k++) p[k] = t.read(uint2(clamp(at + int2(k % 3 - 1, k / 3 - 1), int2(0), last)));
    return float2x4(p[2] - p[0] + 2 * (p[5] - p[3]) + p[8] - p[6], p[6] - p[0] + 2 * (p[7] - p[1]) + p[8] - p[2]);
}
static float4 size(float2x4 g) { return sqrt(g[0] * g[0] + g[1] * g[1]); }
/* What each pixel is in each channel (planes of marks): 0 nothing, 1 perhaps an edge, 2 an edge. a: the lower threshold, b: the higher; op: channels. */
kernel void thinned(From from [[texture(0)]], constant MPSWork &w [[buffer(0)]], device uint *marks [[buffer(1)]], uint2 i [[thread_position_in_grid]])
{
    int2 at = int2(i);
    float2x4 g = gradient(from, at);
    float4 m = size(g);
    for (int c = 0; c < w.op; c++) {
        /* Across the edge, in steps of 45 degrees. */
        float x = g[0][c], y = g[1][c];
        int2 d = fabs(y) <= fabs(x) * 0.41421356f ? int2(1, 0) : fabs(x) <= fabs(y) * 0.41421356f ? int2(0, 1) : x * y > 0 ? int2(1, 1) : int2(-1, 1);
        bool top = m[c] > w.a && m[c] >= size(gradient(from, at - d))[c] && m[c] > size(gradient(from, at + d))[c];
        marks[(c * w.size.y + i.y) * w.size.x + i.x] = top ? m[c] > w.b ? 2 : 1 : 0;
    }
}
/* What touches an edge is one: a thread a channel, with a list of what's still to be looked around. */
kernel void tracked(constant MPSWork &w [[buffer(0)]], device uint *marks [[buffer(1)]], device uint *list [[buffer(2)]], uint c [[thread_position_in_grid]])
{
    int width = w.size.x, height = w.size.y, n = 0;
    marks += c * width * height, list += c * width * height;
    for (int k = 0; k < width * height; k++)
        if (marks[k] == 2) list[n++] = k;
    while (n) {
        int k = list[--n], x = k % width, y = k / width;
        for (int v = max(y - 1, 0); v <= min(y + 1, height - 1); v++)
            for (int u = max(x - 1, 0); u <= min(x + 1, width - 1); u++)
                if (marks[v * width + u] == 1) marks[v * width + u] = 2, list[n++] = v * width + u;
    }
}
kernel void marked(To to [[texture(0)]], constant MPSWork &w [[buffer(0)]], const device uint *marks [[buffer(1)]], uint2 i [[thread_position_in_grid]])
{
    float4 r = float4(0, 0, 0, 1);
    for (int c = 0; c < w.op; c++) r[c] = marks[(c * w.size.y + i.y) * w.size.x + i.x] == 2;
    to.write(r, i + w.origin);
}
kernel void grayed(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], uint2 i [[thread_position_in_grid]])
{
    to.write(gray(from.read(i), w.gray), i);
}

/* --- to and from the rows of a matrix. radius: channels in all, op: the first of these 4; b: 16-bit numbers; c: channels are the last to vary --- */

static uint numberAt(constant MPSWork &w, uint2 i, uint c) { return w.c ? c * w.size.x * w.size.y + i.y * w.size.x + i.x : (i.y * w.size.x + i.x) * w.radius + c; }
kernel void toRow(From from [[texture(0)]], constant MPSWork &w [[buffer(0)]], device float *row [[buffer(1)]], device half *halves [[buffer(2)]], uint2 i [[thread_position_in_grid]])
{
    float4 v = from.read(i);
    for (int c = w.op; c < min(w.op + 4, w.radius); c++) {
        uint k = numberAt(w, i, c);
        if (w.b) halves[k] = half(v[c - w.op]);
        else row[k] = v[c - w.op];
    }
}
kernel void fromRow(To to [[texture(0)]], constant MPSWork &w [[buffer(0)]], const device float *row [[buffer(1)]], const device half *halves [[buffer(2)]], uint2 i [[thread_position_in_grid]])
{
    float4 v = float4(0, 0, 0, 1);
    for (int c = w.op; c < min(w.op + 4, w.radius); c++) {
        uint k = numberAt(w, i, c);
        v[c - w.op] = w.b ? float(halves[k]) : row[k];
    }
    to.write(v, i);
}
