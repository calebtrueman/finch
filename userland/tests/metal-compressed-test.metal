// SPDX-License-Identifier: MIT OR Apache-2.0
// What metal-compressed-test reads its textures with.
#include <metal_stdlib>
using namespace metal;

kernel void texels(texture2d<float> t [[texture(0)]], device float4 *out [[buffer(0)]], constant uint &level [[buffer(1)]], uint2 at [[thread_position_in_grid]])
{
    out[at.y * t.get_width(level) + at.x] = t.read(at, level);
}
kernel void deepTexels(texture3d<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint3 at [[thread_position_in_grid]])
{
    out[(at.z * t.get_height() + at.y) * t.get_width() + at.x] = t.read(at);
}
kernel void sampled(texture2d<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint at [[thread_position_in_grid]])
{
    constexpr sampler s(filter::linear, mip_filter::linear, address::repeat);
    out[at] = t.sample(s, float2(at * 0.137 + 0.05, at * 0.071 - 0.3), level(at % 5 * 0.25));
}
kernel void cube(texturecube<float> t [[texture(0)]], device float4 *out [[buffer(0)]], uint at [[thread_position_in_grid]])
{
    constexpr sampler s(filter::nearest);
    out[at] = t.sample(s, float3(sin(at * 1.7), cos(at * 2.3), sin(at * 0.9 + 1)));
}
