// SPDX-License-Identifier: MIT OR Apache-2.0
// A library that Metal's own tools link with the one of metal-dynamic-test-lib.metal.
#include <metal_stdlib>
using namespace metal;
[[visible]] float scaled(float v, uint i);
extern float half_of(float v);
kernel void go(device float *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = scaled(float(i), i) + half_of(1); }
kernel void alone(device float *out [[buffer(0)]], uint i [[thread_position_in_grid]]) { out[i] = i; }
