// SPDX-License-Identifier: MIT OR Apache-2.0
// A dynamic library that Metal's own tools make for metal-dynamic-test: what a source compiled at run time calls in it.
#include <metal_stdlib>
using namespace metal;

constant float table[4] = {1, 2, 3, 4};
struct Pair { float a; float4 b; };
struct Mixed { float2 a; int b; bool c; };
struct Turned { float2x2 m; };

[[visible]] float scaled(float v, uint i) { return v * table[i & 3]; }
float half_of(float v) { return v / 2; }
Pair swapped(Pair p, float add) { return {p.b.x + add, float4(p.a, p.b.yzw)}; }
float mixed(Mixed m, half2 h, uchar q) { return m.c ? m.a.x + m.a.y * m.b + h.x + h.y + q : -1; }
Turned turned(Turned t, array<float, 3> z) { return {transpose(t.m) * z[1]}; }
float4x4 larger(float4x4 m, float by) { return m * by; }
namespace deep { float3 kept(float3 a, thread float3 &b, device float *d, constant uint &k, threadgroup uint *t) { b = a * k; d[0] += 1; *t = k; return a + b; } }
float4 looked(texture2d<float> t, sampler s, float2 at) { return t.sample(s, at); }
float4 looked(array<texture2d<float>, 2> t, uint i) { return t[i].read(uint2(1, 1)); }
