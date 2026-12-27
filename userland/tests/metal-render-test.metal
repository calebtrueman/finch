// SPDX-License-Identifier: MIT OR Apache-2.0
// The functions metal-render-test draws with.
#include <metal_stdlib>
using namespace metal;

struct In { float4 at; float4 color; };
struct Out {
    float4 at [[position]];
    float4 color;
    float4 straight [[center_no_perspective]];
    uint id [[flat]];
};
vertex Out plain(const device In *in [[buffer(0)]], uint i [[vertex_id]], uint n [[instance_id]])
{
    return {in[i].at, in[i].color, in[i].color, i + n * 1000};
}
fragment float4 white() { return 1; }
fragment float4 colored(Out in [[stage_in]]) { return in.color; }
fragment float4 straight(Out in [[stage_in]]) { return in.straight; }
fragment uint numbered(Out in [[stage_in]], uint p [[primitive_id]], bool front [[front_facing]]) { return in.id * 2 + p * 65536 + front; }
fragment float4 places(Out in [[stage_in]]) { return in.at; }
fragment float4 corners(Out in [[stage_in]], float3 b [[barycentric_coord]]) { return float4(b, 1); }
fragment float4 changes(Out in [[stage_in]]) { return float4(dfdx(in.color.x), dfdy(in.color.x), fwidth(in.color.y), dfdx(in.at.y)); }

struct PointOut { float4 at [[position]]; float size [[point_size]]; float4 color; };
vertex PointOut points(const device In *in [[buffer(0)]], uint i [[vertex_id]]) { return {float4(in[i].at.xy, 0.5, 1), in[i].at.z, in[i].color}; }
fragment float4 pointed(PointOut in [[stage_in]], float2 c [[point_coord]]) { return float4(c, in.color.x, 1); }

struct ClipOut { float4 at [[position]]; float cut [[clip_distance]][2]; float4 color; };
struct ClipIn { float4 at [[position]]; float4 color; };
vertex ClipOut clipped(const device In *in [[buffer(0)]], uint i [[vertex_id]])
{
    ClipOut o;
    o.at = in[i].at, o.color = in[i].color, o.cut[0] = in[i].at.x + 0.25, o.cut[1] = 0.5 - in[i].at.y;
    return o;
}
fragment float4 clippedColor(ClipIn in [[stage_in]]) { return in.color; }

// Textures.
struct TexOut { float4 at [[position]]; float2 uv; half2 h; };
vertex TexOut textured(const device In *in [[buffer(0)]], uint i [[vertex_id]]) { return {in[i].at, in[i].color.xy, half2(in[i].color.zw)}; }
fragment float4 texel(TexOut in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]]) { return t.sample(s, in.uv); }
fragment float4 levels(TexOut in [[stage_in]], texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]])
{
    return float4(t.calculate_clamped_lod(s, in.uv), t.sample(s, in.uv, bias(1)).x, t.sample(s, in.uv, level(1)).x, in.h.x);
}

// What comes out.
struct Many { float4 a [[color(0)]]; uint4 b [[color(1)]]; float2 c [[color(2)]]; };
fragment Many several(Out in [[stage_in]]) { return {in.color, uint4(in.at.x, in.at.y, 300, 70000), in.color.yx * 2 - 1}; }
struct Two { float4 a [[color(0), index(0)]]; float4 b [[color(0), index(1)]]; };
fragment Two dual(Out in [[stage_in]]) { return {in.color, 1 - in.color.wzyx}; }
fragment float4 reading(Out in [[stage_in]], float4 was [[color(0)]]) { return was.gbra * 0.5 + in.color * 0.25; }
struct Deep { float4 color [[color(0)]]; float depth [[depth(any)]]; };
fragment Deep deep(Out in [[stage_in]]) { return {in.color, in.at.x / 64}; }
fragment float4 holes(Out in [[stage_in]])
{
    uint2 p = uint2(in.at.xy);
    if ((p.x / 3 + p.y / 5) % 2) discard_fragment();
    return in.color + float4(dfdx(in.color.x) * 4, 0, 0, 0);
}
struct Masked { float4 color [[color(0)]]; uint mask [[sample_mask]]; };
fragment Masked masked(Out in [[stage_in]], uint cover [[sample_mask]]) { return {in.color, cover & (uint(in.at.x) & 15)}; }
fragment float4 sampled(Out in [[stage_in]], uint s [[sample_id]]) { return float4(s / 4.0, in.color.x, fract(in.at.x), 1); }
struct CentroidIn { float4 at [[position]]; float4 color [[centroid_perspective]]; };
fragment float4 centroid(CentroidIn in [[stage_in]]) { return in.color; }

// Layers and views.
struct LayerOut { float4 at [[position]]; float4 color; uint layer [[render_target_array_index]]; uint view [[viewport_array_index]]; };
vertex LayerOut layered(const device In *in [[buffer(0)]], uint i [[vertex_id]], uint n [[instance_id]]) { return {in[i].at, in[i].color, n % 3, n / 3}; }
struct LayerIn { float4 at [[position]]; float4 color; uint layer [[render_target_array_index]]; uint view [[viewport_array_index]]; };
fragment float4 layerColor(LayerIn in [[stage_in]]) { return float4(in.layer / 4.0, in.view / 4.0, in.color.x, 1); }

// Vertex descriptors: what each attribute reads as.
struct Fetched { float4 a [[attribute(0)]]; float4 b [[attribute(1)]]; int4 c [[attribute(2)]]; uint2 d [[attribute(3)]]; half3 e [[attribute(4)]]; float f [[attribute(5)]]; };
struct Fetches { float4 a, b; int4 c; uint2 d; packed_half3 e; float f; uint ids[4]; };
vertex void fetch(Fetched in [[stage_in]], device Fetches *out [[buffer(10)]], device atomic_uint *count [[buffer(11)]], uint i [[vertex_id]], uint n [[instance_id]],
                  uint bv [[base_vertex]], uint bi [[base_instance]])
{
    uint k = (i - bv) + (n - bi) * 8;
    out[k].a = in.a, out[k].b = in.b, out[k].c = in.c, out[k].d = in.d, out[k].e = in.e, out[k].f = in.f;
    out[k].ids[0] = i, out[k].ids[1] = n, out[k].ids[2] = bv, out[k].ids[3] = bi;
    atomic_fetch_add_explicit(count, 1, memory_order_relaxed);
}
vertex Out described(Fetched in [[stage_in]]) { return {in.a, in.b, in.b, 0}; }
struct Unmatched { float4 at [[position]]; float4 other [[user(nobody)]]; };
fragment float4 unmatched(Unmatched in [[stage_in]]) { return in.other; }
