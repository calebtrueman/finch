// SPDX-License-Identifier: MIT OR Apache-2.0
// The functions of metal-functions-test, which compiles them itself and also has them from Metal's own tools.
#include <metal_stdlib>
using namespace metal;
typedef visible_function_table<float(float, uint)> Table;
struct Pair { float a; float4 b; };
constant float by [[function_constant(0)]];
[[visible]] float twice(float v, uint i) { return v * 2; }
[[visible]] float plus(float v, uint i) { return v + i; }
[[visible]] float looped(float v, uint i) { for (uint k = 0; k < i % 5; k++) v = v * 1.5 + 1; return v; }
[[visible]] float scaled(float v, uint i) { return v * by; }
kernel void constants(device float *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = by * i; }
[[visible]] float counted(float v, uint i, device atomic_uint *n) { atomic_fetch_add_explicit(n, i, memory_order_relaxed); return -v; }
[[visible]] Pair turned(Pair p) { return {p.b.x, float4(p.a, p.b.yzw)}; }
[[visible]] float4 looked(texture2d<float> t, sampler s, float2 at) { return t.sample(s, at); }
[[visible]] float through(float v, uint i, Table t) { return t[1](v, i) + 100; }
[[visible]] float outer(float v, uint i);
[[visible]] float calls(float v, uint i) { return outer(v, i) + 1000; }
float hidden(float v, uint i) { return v; }
kernel void sizes(device uint *out [[buffer(0)]], Table t [[buffer(1)]], uint i [[thread_position_in_grid]]) { out[i] = i < t.size() ? (t[i] ? 1 : 0) + 10 * t.size() : 99; }
kernel void each(device float *out [[buffer(0)]], Table t [[buffer(1)]], uint i [[thread_position_in_grid]]) { out[i] = t[i % 3](i, i); }
kernel void first(device float *out [[buffer(0)]], Table t [[buffer(1)]], uint i [[thread_position_in_grid]]) { out[i] = t[0](i, i); }
kernel void direct(device float *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = twice(i, i) + calls(i, i); }
kernel void many(device float *out [[buffer(0)]], Table t [[buffer(1)]], visible_function_table<float(float, uint, device atomic_uint *)> c [[buffer(2)]],
  visible_function_table<Pair(Pair)> p [[buffer(3)]], visible_function_table<float(float, uint, Table)> d [[buffer(4)]], visible_function_table<float4(texture2d<float>, sampler, float2)> l [[buffer(5)]],
  device atomic_uint *n [[buffer(6)]], texture2d<float> x [[texture(0)]], sampler s [[sampler(0)]], uint i [[thread_position_in_grid]]) {
  Pair r = p[0]({float(i), float4(1, 2, 3, 4)}); out[i] = c[0](i, i, n) + r.a * 10 + r.b.x * 100; out[i + 8] = d[0](i, i, t); out[i + 16] = l[0](x, s, float2(i / 8.0, 0.5)).x;
  auto f = t[i & 1]; out[i + 24] = f ? f(f(i, i), i) : -1; }
struct Held { Table t [[id(0)]]; float k [[id(1)]]; array<Table, 2> more [[id(2)]]; };
kernel void held(device float *out [[buffer(0)]], constant Held &h [[buffer(1)]], uint i [[thread_position_in_grid]]) { out[i] = is_null_visible_function_table(h.more[1]) ? h.t[i % 3](i, i) + h.more[0][0](h.k, i) : -1; }
struct Raw { Table t; };
kernel void raw(device float *out [[buffer(0)]], constant Raw &h [[buffer(1)]], uint i [[thread_position_in_grid]]) { out[i] = h.t[i % 3](i, i); }
struct V { float4 at [[position]]; float v [[flat]]; };
vertex V corner(uint i [[vertex_id]], Table t [[buffer(1)]]) { V v; v.at = float4(i == 1 ? 3 : -1, i == 2 ? 3 : -1, 0, 1); v.v = t[0](4, i); return v; }
fragment float4 colour(V v [[stage_in]], Table t [[buffer(2)]]) { uint x = uint(v.at.x); return float4(t[x % 3](x, x) / 16, v.v / 16, 0, 1); }
