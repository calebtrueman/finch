// SPDX-License-Identifier: MIT OR Apache-2.0
// Copies of MPSNDArray's numbers: between arrays, buffers and images, from one type to another.
#include <metal_stdlib>
using namespace metal;
#include "MPSKernels.h"

/* A number on its way: integers stay whole, through 32 bits. */
struct Number { float f; uint i; bool isFloat, isSigned; };

static Number load(device const uchar *p, uint kind)
{
    switch (kind) {
    case MPSNumberInt8: return {0, uint(int(*(device const char *)p)), false, true};
    case MPSNumberUInt8: return {0, *p, false, false};
    case MPSNumberInt16: return {0, uint(int(*(device const short *)p)), false, true};
    case MPSNumberUInt16: return {0, *(device const ushort *)p, false, false};
    case MPSNumberInt32: return {0, *(device const uint *)p, false, true};
    case MPSNumberUInt32: return {0, *(device const uint *)p, false, false};
    case MPSNumberFloat16: return {float(*(device const half *)p), 0, true, true};
    case MPSNumberBFloat16: return {as_type<float>(uint(*(device const ushort *)p) << 16), 0, true, true};
    default: return {*(device const float *)p, 0, true, true};
    }
}
static float asFloat(Number n) { return n.isFloat ? n.f : n.isSigned ? float(int(n.i)) : float(n.i); }
/* Toward zero, and no further than 32 bits go. */
static uint whole(Number n, bool isSigned)
{
    if (!n.isFloat) return n.i;
    if (isnan(n.f)) return 0;
    if (isSigned) return n.f >= 2147483648.f ? 0x7fffffffu : n.f <= -2147483648.f ? 0x80000000u : uint(int(n.f));
    return n.f <= 0 ? 0 : n.f >= 4294967296.f ? 0xffffffffu : uint(n.f);
}
static void store(device uchar *p, uint kind, Number n)
{
    switch (kind) {
    case MPSNumberInt8: *p = uchar(whole(n, true)); break;
    case MPSNumberUInt8: *p = uchar(whole(n, false)); break;
    case MPSNumberInt16: *(device ushort *)p = ushort(whole(n, true)); break;
    case MPSNumberUInt16: *(device ushort *)p = ushort(whole(n, false)); break;
    case MPSNumberInt32: *(device uint *)p = whole(n, true); break;
    case MPSNumberUInt32: *(device uint *)p = whole(n, false); break;
    case MPSNumberFloat16: *(device half *)p = half(asFloat(n)); break;
    case MPSNumberBFloat16: {
        uint b = as_type<uint>(asFloat(n));
        if (!isnan(asFloat(n))) b += 0x7fff + ((b >> 16) & 1);
        *(device ushort *)p = ushort(b >> 16);
        break;
    }
    default: *(device float *)p = asFloat(n);
    }
}

kernel void copyNumbers(constant MPSCopyWork &w [[buffer(0)]], device const uchar *from [[buffer(1)]], device uchar *to [[buffer(2)]], uint3 i [[thread_position_in_grid]])
{
    long a = long(i.x) * w.from[0] + long(i.y) * w.from[1], b = long(i.x) * w.to[0] + long(i.y) * w.to[1];
    uint rest = i.z;
    for (uint d = 2; d < w.dimensions; d++) {
        uint k = rest % w.lengths[d];
        rest /= w.lengths[d], a += long(k) * w.from[d], b += long(k) * w.to[d];
    }
    /* (Numbers of the same kind are moved as they are, whatever they are.) */
    if (w.fromKind >= MPSNumberRaw8) for (uint k = 0; k < w.toKind; k++) to[b + k] = from[a + k];
    else store(to + b, w.toKind, load(from + a, w.fromKind));
}

static long place(constant MPSCopyWork &w, constant int *strides, uint2 i, uint c)
{
    return long(w.channel + c) * strides[0] + long(i.x) * strides[1] + long(i.y) * strides[2] + long(w.image) * strides[3];
}
kernel void toImage(constant MPSCopyWork &w [[buffer(0)]], device const uchar *from [[buffer(1)]], texture2d<float, access::write> to [[texture(0)]], uint2 i [[thread_position_in_grid]])
{
    float4 v = 0;
    for (uint c = 0; c < w.channels; c++) v[c] = asFloat(load(from + place(w, w.from, i, c), w.fromKind));
    to.write(v, i + uint2(w.x, w.y));
}
kernel void fromImage(constant MPSCopyWork &w [[buffer(0)]], device uchar *to [[buffer(1)]], texture2d<float, access::read> from [[texture(0)]], uint2 i [[thread_position_in_grid]])
{
    float4 v = from.read(i + uint2(w.x, w.y));
    for (uint c = 0; c < w.channels; c++) store(to + place(w, w.to, i, c), w.toKind, {v[c], 0, true, true});
}
