// SPDX-License-Identifier: MIT OR Apache-2.0
// The image filters. Plainly written: each says what the documentation does.
#include <metal_stdlib>
using namespace metal;
#include "MPSKernels.h"
#include "CGFinchConversionSteps.h"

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

/* --- lines: edges are drawn from anchors, then cut into straight parts (Akinlar and Topal, EDLines) ---
   origin and size: the part of the source; a: the least gradient; b: how far a pixel may be from its line; c: how far apart lines may be and be one, in pixels;
   radius: the least length; radius2: the distance between the rows, and the columns, that have anchors; op: the most lines */

kernel void held(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], uint2 i [[thread_position_in_grid]]) { to.write(saturate(from.read(i)), i); }
/* Each pixel's gradient, of the colour in which it's steepest. */
kernel void slopes(From from [[texture(0)]], constant MPSWork &w [[buffer(0)]], device float2 *slope [[buffer(1)]], device uint *marks [[buffer(2)]], uint2 i [[thread_position_in_grid]])
{
    float2x4 g = gradient(from, int2(i));
    float4 m = size(g);
    int c = m.y > m.x ? 1 : 0;
    if (m.z > m[c]) c = 2;
    slope[i.y * w.size.x + i.x] = float2(g[0][c], g[1][c]), marks[i.y * w.size.x + i.x] = 0;
}

struct Slopes {
    device const float2 *all;
    int2 size;
    bool has(int2 p) const { return p.x >= 0 && p.y >= 0 && p.x < size.x && p.y < size.y; }
    float2 at(int2 p) const { return all[p.y * size.x + p.x]; }
    float steep(int2 p) const { return has(p) ? length(at(p)) : 0; }
};
/* From a pixel on, along the edge (it keeps the brighter side on the same hand) to the steepest of the three pixels ahead, or the first of
   equals: an edge between two rows is always drawn in the same one. Returns how many it went. */
constant float EQUAL = 1.0001f;     /* (but for their last bits) */
static int follow(Slopes g, float least, float way, int2 p, device uint *marks, device int2 *chain)
{
    for (int n = 0;; n++) {
        float2 s = g.at(p), t = way * float2(-s.y, s.x);
        bool across = fabs(t.x) >= fabs(t.y);
        int2 ahead = across ? int2(t.x < 0 ? -1 : 1, 0) : int2(0, t.y < 0 ? -1 : 1), aside = across ? int2(0, 1) : int2(1, 0), to = p + ahead - aside;
        for (int k = 0; k <= 1; k++)
            if (g.steep(p + ahead + k * aside) > g.steep(to) * EQUAL) to = p + ahead + k * aside;
        if (!(g.steep(to) > least)) return n;
        /* Where there's an edge already, or right beside, this one ends. */
        for (int k = -1; k <= 1; k++) {
            int2 q = to + k * aside;
            if (g.has(q) && marks[q.y * g.size.x + q.x]) return n;
        }
        marks[to.y * g.size.x + to.x] = 1, chain[n] = p = to;
    }
}
/* The line with the least squares of distances from some pixels. Numbers are from the first pixel on, for they are exact longer so. */
struct Fit {
    float n = 0;
    float2 sum = 0;
    float3 squares = 0;      /* xx, yy, xy */
    float2 middle, way;
    void add(float2 p) { n += 1, sum += p, squares += float3(p.x * p.x, p.y * p.y, p.x * p.y); }
    void solve()
    {
        middle = sum / n;
        float3 v = squares / n - float3(middle.x * middle.x, middle.y * middle.y, middle.x * middle.y);
        float turn = 0.5f * atan2(2 * v.z, v.x - v.y);
        way = float2(cos(turn), sin(turn));
    }
    float off(float2 p) const { p -= middle; return fabs(p.x * way.y - p.y * way.x); }
    float2 on(float2 p) const { return middle + way * dot(p - middle, way); }
};
static float beside(float2 p, float2 a, float2 b)
{
    float2 d = b - a, e = p - a;
    float l = length(d);
    return l > 0 ? fabs(e.x * d.y - e.y * d.x) / l : length(e);
}
/* Two lines as one, if they are no further apart than that. */
static bool joined(thread float4 &a, float4 b, float apart)
{
    float2 p[4] = {a.xy, a.zw, b.xy, b.zw};
    int from = 0, to = 1;
    for (int i = 0; i < 4; i++)
        for (int j = i + 1; j < 4; j++)
            if (distance(p[i], p[j]) > distance(p[from], p[to])) from = i, to = j;
    for (int i = 0; i < 4; i++)
        if (beside(p[i], p[from], p[to]) > apart) return false;
    if (distance(p[from], p[to]) > distance(p[0], p[1]) + distance(p[2], p[3]) + 2 + apart) return false;
    a = float4(p[from], p[to]);
    return true;
}
/* One thread. A chain is a list of an edge's pixels, each beside the next. */
kernel void findLines(constant MPSWork &w [[buffer(0)]], device const float2 *slope [[buffer(1)]], device uint *marks [[buffer(2)]], device int2 *chain [[buffer(3)]], device uint *found [[buffer(4)]])
{
    Slopes g = {slope, int2(w.size)};
    device ushort *numbers = (device ushort *)(found + 1);
    int count = 0, few = max(2, int(ceil(w.radius * M_SQRT1_2_F)));
    for (int y = 0; y < g.size.y; y++)
        for (int x = 0; x < g.size.x; x++) {
            int2 p = int2(x, y);
            if ((x + int(w.origin.x)) % w.radius2 && (y + int(w.origin.y)) % w.radius2) continue;
            float m = g.steep(p);
            if (!(m > w.a) || marks[y * g.size.x + x]) continue;
            int2 d = fabs(g.at(p).x) >= fabs(g.at(p).y) ? int2(1, 0) : int2(0, 1);
            if (m <= g.steep(p - d) * EQUAL || m * EQUAL < g.steep(p + d)) continue;
            bool drawn = false;     /* (beside an edge it's that one, of two equally steep rows) */
            for (int k = 0; k < 9; k++) {
                int2 q = p + int2(k % 3 - 1, k / 3 - 1);
                drawn |= g.has(q) && marks[q.y * g.size.x + q.x];
            }
            if (drawn) continue;
            marks[y * g.size.x + x] = 1;
            int n = follow(g, w.a, -1, p, marks, chain);
            for (int i = 0; i < n / 2; i++) {
                int2 t = chain[i];
                chain[i] = chain[n - 1 - i], chain[n - 1 - i] = t;
            }
            chain[n++] = p;
            n += follow(g, w.a, 1, p, marks, chain + n);
            /* What ends where it began is cut from the end of its first line on, once around. */
            bool closed = n > 8 && all(abs(chain[n - 1] - chain[0]) <= 2);
            for (int s = 0, end = n; s + few <= end;) {
                Fit f;
                int e = s;
                int2 start = chain[s % n];
                for (; e < s + few; e++) f.add(float2(chain[e % n] - start));
                f.solve();
                bool straight = true;
                for (int i = s; i < e && straight; i++) straight = f.off(float2(chain[i % n] - start)) <= w.b;
                if (!straight) {
                    s++;
                    continue;
                }
                for (; e < end && f.off(float2(chain[e % n] - start)) <= w.b; e++) f.add(float2(chain[e % n] - start)), f.solve();
                if (closed && e < n) {
                    closed = false, s = e, end = n + e;
                    continue;
                }
                float2 a = f.on(0), b = f.on(float2(chain[(e - 1) % n] - start)), first = float2(start);
                s = e;
                if (distance(a, b) < w.radius - 1) continue;      /* (between the middles of its pixels) */
                float4 line = float4(a + first, b + first);
                int k = 0;
                for (; k < count; k++) {
                    float4 old = float4(numbers[4 * k], numbers[4 * k + 1], numbers[4 * k + 2], numbers[4 * k + 3]) - float4(float2(w.origin), float2(w.origin));
                    if (w.c > 0 && joined(old, line, w.c)) {
                        line = old;
                        break;
                    }
                }
                if (k >= w.op) continue;
                count = max(count, k + 1);
                line = clamp(round(line), 0.f, float4(float2(g.size), float2(g.size)) - 1);
                for (int i = 0; i < 4; i++) numbers[4 * k + i] = ushort(line[i]) + ushort(w.origin[i & 1]);
            }
        }
    *found = count;
}

kernel void drawn(To to [[texture(0)]], constant MPSWork &w [[buffer(0)]], const device uint *marks [[buffer(1)]], uint2 i [[thread_position_in_grid]])
{
    to.write(float4(float3(marks[i.y * w.size.x + i.x]), 1), i + w.origin);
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

/* --- colours --- */

static float3 times(constant float *m, float3 v) { return float3(dot(float3(m[0], m[1], m[2]), v), dot(float3(m[3], m[4], m[5]), v), dot(float3(m[6], m[7], m[8]), v)); }
static float3 wide(float3 xyz)      /* linear Rec. 2020 */
{
    return float3(dot(float3(1.6472324, -0.3936125, -0.2359668), xyz), dot(float3(-0.6826173, 1.6476124, 0.0128103), xyz), dot(float3(0.0296815, -0.0629493, 1.2538858), xyz));
}
static float brightest(float3 c) { return max(c.x, max(c.y, c.z)); }
static float luminance(float3 xyz) { return dot(wide(xyz), float3(0.2627, 0.6780, 0.0593)); }
static float pq(float y) { float p = pow(max(y, 0.f), 0.1593017578125f); return pow((0.8359375f + 18.8515625f * p) / (1 + 18.6875f * p), 78.84375f); }
static float fromPQ(float x) { float p = pow(max(x, 0.f), 1 / 78.84375f); return pow(max(p - 0.8359375f, 0.f) / (18.8515625f - 18.6875f * p), 1 / 0.1593017578125f); }
/* What HLG's system gamma goes by. */
static float middling(float3 xyz, float3 own) { return max(0.f, (luminance(xyz) + brightest(own)) / 2); }
/* PQ's and HLG's light against white of 203 nits, from the linear signal: by CGColorSpaceToXYZByRule. */
static float light(constant CGFinchConversionStep &s, float3 xyz, float3 own)
{
    bool hlg = s.curve == CGFinchCurveHLG;
    if (s.light != CGFinchLightToWhite) return !hlg ? 10000 / 203.f : 1000 / 203.f * pow(s.light ? max(0.f, xyz.y) : middling(xyz, own), 0.2f);
    if (hlg) {
        float l = middling(xyz, own);
        return l > 0 ? pow(l, -0.0580705f) : 0;       /* 1.2 * 1.111 ^ log2(203 / 1000) - 1 */
    }
    float peak = pq(0.1f), most = pq(0.0203f) / peak, knee = 1.5f * most - 0.5f, y = max(0.f, luminance(xyz)), e = min(1.f, pq(y) / peak);
    if (e <= knee) return 10000 / 203.f;
    float t = (e - knee) / (1 - knee), t2 = t * t, t3 = t2 * t;
    e = (2 * t3 - 3 * t2 + 1) * knee + (t3 - 2 * t2 + t) * (1 - knee) + (3 * t2 - 2 * t3) * most;
    return 10000 / 203.f * fromPQ(e * peak) / y;
}
/* What light is multiplied by to go from one headroom to a lower one: CGToneMapGain's. */
static float gain(float x, float from, float to)
{
    if (x <= 0 || from <= to) return 1;
    float need = clamp(min(log2(from), 3.f) / 3 - 0.6f * (to - 1), 0.f, 1.f), white = 1 - 0.65f * need, slope = 1 - 0.1f * need;
    if (x <= 1) return white * pow(x, slope - 1);
    if (x >= from) return to / x;
    float ym = 0.35f * white + 0.65f * to, xm = 1 + (ym - white) / (white * slope), a = 1 - 2 * xm + from, b = 2 * (xm - 1), c = 1 - x;
    float t = abs(a) < 1e-6f ? -c / b : (sqrt(max(0.f, b * b - 4 * a * c)) - b) / (2 * a);
    return ((1 - t) * (1 - t) * white + 2 * t * (1 - t) * ym + t * t * to) / x;
}
/* The curves of CoreGraphics' colour spaces, and back; below 0 mirrored in extended spaces. */
static float linear(constant CGFinchConversionStep &s, int channel, float x)
{
    constant float *t = s.curves[channel];
    if (s.curve == CGFinchCurvePQ) return fromPQ(x);
    if (s.curve == CGFinchCurveHLG) return x <= 0.5f ? x * x / 3 : (exp((x - 0.55991073f) / 0.17883277f) + 0.28466892f) / 12;
    float v = abs(x);
    if (!s.extended && x < 0) v = x;
    float y = v >= t[4] ? pow(max(t[1] * v + t[2], 0.f), t[0]) + t[5] : t[3] * v + t[6];
    return v == x ? y : -y;
}
static float coded(constant CGFinchConversionStep &s, int channel, float y)
{
    constant float *t = s.curves[channel];
    if (s.curve == CGFinchCurvePQ) return pq(y);
    if (s.curve == CGFinchCurveHLG) return y <= 1 / 12.f ? sqrt(3 * max(y, 0.f)) : 0.17883277f * log(12 * y - 0.28466892f) + 0.55991073f;
    float v = s.extended ? abs(y) : y, border = t[4] > 0 ? pow(t[1] * t[4] + t[2], t[0]) + t[5] : t[6];
    float x = v >= border || t[3] == 0 ? (pow(max(v - t[5], 0.f), 1 / t[0]) - t[2]) / t[1] : (v - t[6]) / t[3];
    return v == y ? x : -x;
}
constant float D50[3] = {0.9642, 1, 0.8249};

static float3 lightOf(constant CGFinchConversionStep &s, float4 v)
{
    if (!s.extended && s.kind != CGFinchStepXYZ && s.kind != CGFinchStepLab) v = saturate(v);
    switch (s.kind) {
    case CGFinchStepXYZ: return v.xyz;
    case CGFinchStepGray: return linear(s, 0, v.x) * float3(D50[0], D50[1], D50[2]);
    case CGFinchStepLab: {
        float y = (v.x * 100 + 16) / 116;
        float3 f = float3(y + (v.y - 0.5f) * 255 / 500, y, y - (v.z - 0.5f) * 255 / 200);
        f = select(3 * (6 / 29.f) * (6 / 29.f) * (f - 4 / 29.f), f * f * f, f > 6 / 29.f);
        return times(s.matrix, f * float3(s.white[0], s.white[1], s.white[2]));
    }
    case CGFinchStepCMYK: v.xyz = (1 - v.xyz) * (1 - v.w); break;
    default: break;
    }
    float3 own = float3(linear(s, 0, v.x), linear(s, 1, v.y), linear(s, 2, v.z)), xyz = times(s.matrix, own);
    return s.curve == CGFinchCurveParametric ? xyz : xyz * light(s, xyz, own);
}
static float4 colourOf(constant CGFinchConversionStep &s, float3 xyz)
{
    switch (s.kind) {
    case CGFinchStepXYZ: return float4(xyz, 1);
    case CGFinchStepGray: {
        float g = coded(s, 0, xyz.y);
        return float4(s.extended ? g : saturate(g), 0, 0, 1);
    }
    case CGFinchStepLab: {
        float3 t = times(s.matrix, xyz) / float3(s.white[0], s.white[1], s.white[2]);
        t = select((24389 / 27.f * t + 16) / 116, pow(max(t, 0.f), 1 / 3.f), t > 216 / 24389.f);
        return float4(saturate(float3((116 * t.y - 16) / 100, 500 * (t.x - t.y) / 255 + 0.5f, 200 * (t.y - t.z) / 255 + 0.5f)), 1);
    }
    default: break;
    }
    float by = 1;
    float3 c = times(s.matrix, xyz);
    if (s.curve == CGFinchCurvePQ) by = 203 / 10000.f;
    if (s.curve == CGFinchCurveHLG) {
        float y = middling(xyz, c) * 203 / 1000;
        by = y > 0 ? 203 / 1000.f * pow(y, 1 / 1.2f - 1) : 0;
    }
    if (!s.extended) c = saturate(c * by);
    c = float3(coded(s, 0, c.x), coded(s, 1, c.y), coded(s, 2, c.z));
    if (!s.extended) c = saturate(c);
    if (s.kind != CGFinchStepCMYK) return float4(c, 1);
    float k = 1 - brightest(c);
    return float4(k >= 1 ? float3(0) : (1 - c - k) / (1 - k), k);
}

/* op and radius: MPSAlphaType of the source and the destination; radius2: how many steps; a and b: headrooms, or 0;
   gray: what's behind, in the source's space. Colours are flattened there, and converted without alpha. */
kernel void conversion(From from [[texture(0)]], To to [[texture(1)]], constant MPSWork &w [[buffer(0)]], constant CGFinchConversionStep *steps [[buffer(1)]], uint2 i [[thread_position_in_grid]])
{
    float4 p = look(from, w.first.offset + int2(i), w.first);
    bool cmyk = w.radius2 && !steps[0].out && steps[0].kind == CGFinchStepCMYK, inks = w.radius2 && steps[w.radius2 - 1].out && steps[w.radius2 - 1].kind == CGFinchStepCMYK;
    float alpha = w.op == 1 || cmyk ? 1 : p.w;
    if (!cmyk) {
        if (w.radius == 1) p.xyz = p.xyz * (w.op == 0 ? alpha : 1) + w.gray.xyz * (1 - alpha), alpha = 1;
        else if (w.op == 2) p.xyz = alpha > 0 ? p.xyz / alpha : 0;
    }
    if (w.radius2) {
        float3 lit = p.xyz;
        float4 v = p;
        bool connected = steps[0].out;
        for (int k = 0; k < w.radius2; k++) {
            if (steps[k].out) {
                v = colourOf(steps[k], connected ? lit : v.xyz), connected = false;
                continue;
            }
            lit = lightOf(steps[k], v), connected = true;
            if (w.a > 0) lit *= gain(brightest(wide(lit)), w.a, w.b);
        }
        p = connected ? float4(lit, 1) : v;
    }
    if (inks) to.write(p, i + w.origin);
    else to.write(float4(p.xyz * (w.radius == 2 ? alpha : 1), alpha), i + w.origin);
}
