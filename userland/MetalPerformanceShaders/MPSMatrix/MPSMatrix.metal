// SPDX-License-Identifier: MIT OR Apache-2.0
// The kernels of MPSMatrix, written plainly: right first.
#include <metal_stdlib>
#include "MPSKernels.h"
using namespace metal;

static float get(const device void *p, constant MPSGrid &g, uint r, uint c, uint m)
{
    uint i = g.at + m * g.matrix + r * g.row + c;
    switch (g.kind) {
    case 0: return ((const device float *)p)[i];
    case 1: return ((const device half *)p)[i];
    case 2: return ((const device short *)p)[i];
    default: return ((const device char *)p)[i];
    }
}
static void put(device void *p, constant MPSGrid &g, uint r, uint c, uint m, float v)
{
    uint i = g.at + m * g.matrix + r * g.row + c;
    if (g.kind) ((device half *)p)[i] = half(v);
    else ((device float *)p)[i] = v;
}

/* --- products --- */

kernel void product(constant MPSMatrixWork &w [[buffer(0)]], const device void *a [[buffer(1)]], const device void *b [[buffer(2)]], device void *c [[buffer(3)]], uint3 i [[thread_position_in_grid]])
{
    float sum = 0;
    for (uint k = 0; k < w.inner; k++) sum += (w.turnA ? get(a, w.a, k, i.y, i.z) : get(a, w.a, i.y, k, i.z)) * (w.turnB ? get(b, w.b, i.x, k, i.z) : get(b, w.b, k, i.x, i.z));
    /* (With beta 0 it doesn't matter what was there, even if it was no number.) */
    put(c, w.c, i.y, i.x, i.z, w.alpha * sum + (w.beta != 0 ? w.beta * get(c, w.c, i.y, i.x, i.z) : 0));
}

/* --- copies --- */

struct Offsets { uint sourceRow, sourceColumn, row, column; };
kernel void copied(constant MPSMatrixWork &w [[buffer(0)]], const device void *a [[buffer(1)]], device void *b [[buffer(2)]], const device Offsets *offsets [[buffer(3)]], const device uint *rows [[buffer(4)]],
                   const device uint *columns [[buffer(5)]], uint3 i [[thread_position_in_grid]])
{
    Offsets o = offsets[0];
    uint2 from = uint2(o.sourceColumn + i.x, o.sourceRow + i.y), to = i.xy, by = uint2(o.column, o.row);
    if (w.turnA) from = from.yx;
    /* First it's transposed, then the rows and columns that came of it change places. */
    if (w.turnB) to = to.yx, by = by.yx;
    if (w.op & 1) to.y = rows[to.y];
    if (w.op & 2) to.x = columns[to.x];
    to += by;
    uint x = w.a.at + i.z * w.a.matrix + from.y * w.a.row + from.x, y = w.b.at + i.z * w.b.matrix + to.y * w.b.row + to.x;
    if (w.size == 8) ((device uint2 *)b)[y] = ((const device uint2 *)a)[x];
    else if (w.size == 4) ((device uint *)b)[y] = ((const device uint *)a)[x];
    else if (w.size == 2) ((device ushort *)b)[y] = ((const device ushort *)a)[x];
    else ((device uchar *)b)[y] = ((const device uchar *)a)[x];
}

/* --- decompositions: one thread, as each step needs the one before. The source is in the result already. --- */

kernel void lu(constant MPSMatrixWork &w [[buffer(0)]], device void *a [[buffer(1)]], device uint *pivots [[buffer(2)]], device int *status [[buffer(3)]])
{
    int state = 0;
    for (uint m = 0; m < w.matrices; m++)
        for (uint k = 0; k < min(w.rows, w.columns); k++) {
            uint top = k;
            for (uint r = k + 1; r < w.rows; r++)
                if (fabs(get(a, w.a, r, k, m)) > fabs(get(a, w.a, top, k, m))) top = r;
            pivots[w.b.at + m * w.b.matrix + k] = top;
            float pivot = get(a, w.a, top, k, m);
            if (pivot == 0) {
                state = -2;
                continue;
            }
            if (top != k)
                for (uint c = 0; c < w.columns; c++) {
                    float v = get(a, w.a, k, c, m);
                    put(a, w.a, k, c, m, get(a, w.a, top, c, m)), put(a, w.a, top, c, m, v);
                }
            for (uint r = k + 1; r < w.rows; r++) {
                float f = get(a, w.a, r, k, m) / pivot;
                put(a, w.a, r, k, m, f);
                for (uint c = k + 1; c < w.columns; c++) put(a, w.a, r, c, m, get(a, w.a, r, c, m) - f * get(a, w.a, k, c, m));
            }
        }
    status[0] = state;
}
/* L below the diagonal, or U = L turned above it. */
static float half_(const device void *a, constant MPSMatrixWork &w, uint r, uint c, uint m) { return w.lower ? get(a, w.a, r, c, m) : get(a, w.a, c, r, m); }
static void setHalf(device void *a, constant MPSMatrixWork &w, uint r, uint c, uint m, float v)
{
    if (w.lower) put(a, w.a, r, c, m, v);
    else put(a, w.a, c, r, m, v);
}
kernel void cholesky(constant MPSMatrixWork &w [[buffer(0)]], device void *a [[buffer(1)]], device int *status [[buffer(2)]])
{
    int state = 0;
    for (uint m = 0; m < w.matrices; m++)
        for (uint k = 0; k < w.rows; k++) {
            float pivot = half_(a, w, k, k, m);
            for (uint j = 0; j < k; j++) pivot -= half_(a, w, k, j, m) * half_(a, w, k, j, m);
            if (!(pivot > 0)) {
                /* What isn't positive is left to be seen, and that's the end of it. */
                setHalf(a, w, k, k, m, pivot), state = -3;
                break;
            }
            pivot = sqrt(pivot), setHalf(a, w, k, k, m, pivot);
            for (uint r = k + 1; r < w.rows; r++) {
                float v = half_(a, w, r, k, m);
                for (uint j = 0; j < k; j++) v -= half_(a, w, r, j, m) * half_(a, w, k, j, m);
                setHalf(a, w, r, k, m, v / pivot);
            }
        }
    status[0] = state;
}
kernel void taken(constant MPSMatrixWork &w [[buffer(0)]], const device void *a [[buffer(1)]], device void *b [[buffer(2)]], uint3 i [[thread_position_in_grid]])
{
    put(b, w.b, i.y, i.x, i.z, get(a, w.a, i.y, i.x, i.z));
}

/* --- solutions: a thread for each right hand side --- */

/* op(A) * x = alpha * b. From the right it's the same with all of it transposed: the sides are rows then. */
kernel void solved(constant MPSMatrixWork &w [[buffer(0)]], const device void *a [[buffer(1)]], const device void *b [[buffer(2)]], device void *x [[buffer(3)]], uint2 i [[thread_position_in_grid]])
{
    bool turned = (w.turnA != 0) != (w.right != 0), forward = (w.lower != 0) != turned;
    uint n = w.inner, m = i.y;
    for (uint k = 0; k < n; k++) {
        uint r = forward ? k : n - 1 - k;
        float v = w.alpha * (w.right ? get(b, w.b, i.x, r, m) : get(b, w.b, r, i.x, m));
        for (uint j = 0; j < k; j++) {
            uint c = forward ? j : n - 1 - j;
            v -= (turned ? get(a, w.a, c, r, m) : get(a, w.a, r, c, m)) * (w.right ? get(x, w.c, i.x, c, m) : get(x, w.c, c, i.x, m));
        }
        if (!w.unit) v /= get(a, w.a, r, r, m);
        if (w.right) put(x, w.c, i.x, r, m, v);
        else put(x, w.c, r, i.x, m, v);
    }
}
/* The rows change places as in the decomposition; back again if op. */
kernel void swapped(constant MPSMatrixWork &w [[buffer(0)]], const device uint *pivots [[buffer(1)]], device void *x [[buffer(2)]], uint2 i [[thread_position_in_grid]])
{
    for (uint j = 0; j < w.inner; j++) {
        uint k = w.op ? w.inner - 1 - j : j, other = min(pivots[w.a.at + i.y * w.a.matrix + k], w.inner - 1);
        float v = get(x, w.c, k, i.x, i.y);
        put(x, w.c, k, i.x, i.y, get(x, w.c, other, i.x, i.y)), put(x, w.c, other, i.x, i.y, v);
    }
}

/* --- softmax: a thread for each row. op: the logarithm of it --- */

kernel void softmax(constant MPSMatrixWork &w [[buffer(0)]], const device void *a [[buffer(1)]], device void *b [[buffer(2)]], uint2 i [[thread_position_in_grid]])
{
    float top = -INFINITY, sum = 0;
    for (uint c = 0; c < w.columns; c++) top = max(top, get(a, w.a, i.x, c, i.y));
    for (uint c = 0; c < w.columns; c++) sum += exp(get(a, w.a, i.x, c, i.y) - top);
    for (uint c = 0; c < w.columns; c++) {
        float v = get(a, w.a, i.x, c, i.y) - top;
        put(b, w.b, i.x, c, i.y, w.op ? v - log(sum) : exp(v) / sum);
    }
}
/* a: the gradient, b: what softmax gave. (The logarithm's is as Apple's header has it, and as macOS does it; the derivative would be g - exp(y) * sum.) */
kernel void softmaxGradient(constant MPSMatrixWork &w [[buffer(0)]], const device void *a [[buffer(1)]], const device void *b [[buffer(2)]], device void *x [[buffer(3)]], uint2 i [[thread_position_in_grid]])
{
    float sum = 0;
    for (uint c = 0; c < w.columns; c++) sum += get(a, w.a, i.x, c, i.y) * (w.op ? 1 : get(b, w.b, i.x, c, i.y));
    for (uint c = 0; c < w.columns; c++) {
        float g = get(a, w.a, i.x, c, i.y), y = get(b, w.b, i.x, c, i.y);
        put(x, w.c, i.x, c, i.y, w.op ? g - exp(y * sum) : y * (g - sum));
    }
}

/* --- the largest of each row: inner of them; of equal ones the first comes first --- */

kernel void largest(constant MPSMatrixWork &w [[buffer(0)]], const device void *a [[buffer(1)]], device uint *places [[buffer(2)]], device void *values [[buffer(3)]], uint2 i [[thread_position_in_grid]])
{
    float value[16];
    uint place[16], n = 0;
    for (uint c = 0; c < w.columns; c++) {
        float v = get(a, w.a, i.x, c, i.y);
        uint k = n;
        for (; k > 0 && value[k - 1] < v; k--)
            if (k < w.inner) value[k] = value[k - 1], place[k] = place[k - 1];
        if (k < w.inner) value[k] = v, place[k] = c, n = min(n + 1, w.inner);
    }
    for (uint k = 0; k < n; k++) places[w.b.at + i.y * w.b.matrix + i.x * w.b.row + k] = place[k] + w.op, put(values, w.c, i.x, k, i.y, value[k]);
}

/* --- random numbers. op: 1 bits, 2 evenly spread, 3 normally --- */

/* Where the normal distribution has reached p: Wichura's algorithm AS 241 (1988), the one with 7 digits. */
static float normal(float p)
{
    float q = p - 0.5f;
    if (fabs(q) <= 0.425f) {
        float r = 0.180625f - q * q;
        return q * (((59.109374720f * r + 159.29113202f) * r + 50.434271938f) * r + 3.3871327179f) / (((67.187563600f * r + 78.757757664f) * r + 17.895169469f) * r + 1);
    }
    float r = sqrt(-log(max(min(p, 1 - p), 1e-10f))), v;
    if (r <= 5) r -= 1.6f, v = (((0.17023821103f * r + 1.3067284816f) * r + 2.7568153900f) * r + 1.4234372777f) / ((0.12021132975f * r + 0.73700164250f) * r + 1);
    else r -= 5, v = (((0.017337203997f * r + 0.42868294337f) * r + 3.0812263860f) * r + 6.6579051150f) / ((0.012258202635f * r + 0.24197894225f) * r + 1);
    return q < 0 ? -v : v;
}
static void number(device uint *to, constant MPSMatrixWork &w, uint i, uint bits)
{
    if (i >= w.columns) return;
    float u = float(bits >> 8) * 0x1p-24f;
    if (w.op == 2) bits = as_type<uint>(min(w.low + u * (w.high - w.low), w.most));
    if (w.op == 3) bits = as_type<uint>(clamp(w.mean + w.deviation * normal(w.from + u * (w.to - w.from)), w.low, w.high));
    to[w.c.at + i] = bits;
}
/* Salmon and others, "Parallel Random Numbers: As Easy as 1, 2, 3" (2011): Philox4x32 with 10 rounds. The numbers go by fours. The key is the seed; of the counter the last word is one of 4096
   generators, and the first how many times that one was used. */
kernel void philox(constant MPSMatrixWork &w [[buffer(0)]], device uint *to [[buffer(1)]], const device uint4 *states [[buffer(2)]], constant uint2 &seed [[buffer(3)]], uint i [[thread_position_in_grid]])
{
    uint4 c = states[i % 4096];
    uint2 k = seed;
    uint before = c.x;
    c.x += i / 4096;
    if (c.x < before) c.y++;
    for (int n = 0; n < 10; n++, k += uint2(0x9E3779B9, 0xBB67AE85))
        c = uint4(mulhi(0xCD9E8D57u, c.z) ^ c.y ^ k.x, 0xCD9E8D57u * c.z, mulhi(0xD2511F53u, c.x) ^ c.w ^ k.y, 0xD2511F53u * c.x);
    for (uint n = 0; n < 4; n++) number(to, w, i * 4 + n, c[n]);
}
kernel void philoxNext(constant MPSMatrixWork &w [[buffer(0)]], device uint4 *states [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    uint4 c = states[i];
    uint before = c.x;
    c.x += (w.inner + 4095 - i) / 4096;
    if (c.x < before) c.y++;
    states[i] = c;
}
/* Saito, "A Variant of Mersenne Twister Suitable for Graphic Processors" (2010). A thread for each of the generators, which take turns. */
struct Twister { uint pos, shift1, shift2, mask, table[16], temper[16]; };
kernel void twister(constant MPSMatrixWork &w [[buffer(0)]], device uint *to [[buffer(1)]], device uint *states [[buffer(2)]], constant Twister *twisters [[buffer(3)]], uint i [[thread_position_in_grid]],
                    uint all [[threads_per_grid]])
{
    constant Twister &t = twisters[i];
    device uint *s = states + i * 352;       /* 351 words, the oldest of which is at the last */
    uint n = s[351];
    for (uint k = i; k < w.columns; k += all) {
        uint x = (s[n] & t.mask) ^ s[(n + 1) % 351], y = s[(n + t.pos) % 351], z = s[(n + t.pos - 1) % 351];
        x ^= x << t.shift1, y = x ^ (y >> t.shift2), y ^= t.table[y & 15];
        s[n] = y, n = (n + 1) % 351;
        z ^= z >> 16, z ^= z >> 8;
        number(to, w, k, y ^ t.temper[z & 15]);
    }
    s[351] = n;
}
