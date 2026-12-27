// SPDX-License-Identifier: MIT OR Apache-2.0
// The kernels metal-compute-test runs.
#include <metal_stdlib>
using namespace metal;

// Each thread writes a row of numbers.
kernel void integers(device const int4 *in [[buffer(0)]], device uint *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    int a = in[i].x, b = in[i].y, c = in[i].z;
    uint ua = a, ub = b, uc = c;
    device uint *o = out + i * 64;
    int k = 0;
    o[k++] = a + b, o[k++] = a - b, o[k++] = a * b, o[k++] = b ? a / b : 0, o[k++] = b ? a % b : 0, o[k++] = ub ? ua / ub : 0, o[k++] = ub ? ua % ub : 0;
    o[k++] = a << (b & 31), o[k++] = a >> (b & 31), o[k++] = ua >> (b & 31), o[k++] = (a & b) ^ (~c | a);
    o[k++] = abs(a), o[k++] = absdiff(a, b), o[k++] = absdiff(ua, ub), o[k++] = addsat(a, b), o[k++] = addsat(ua, ub), o[k++] = subsat(a, b), o[k++] = subsat(ua, ub);
    o[k++] = clamp(a, min(b, c), max(b, c)), o[k++] = clamp(ua, min(ub, uc), max(ub, uc)), o[k++] = clz(ua), o[k++] = ctz(ua), o[k++] = popcount(ua);
    o[k++] = hadd(a, b), o[k++] = hadd(ua, ub), o[k++] = rhadd(a, b), o[k++] = rhadd(ua, ub), o[k++] = mulhi(a, b), o[k++] = mulhi(ua, ub);
    o[k++] = madhi(a, b, c), o[k++] = madsat(a, b, c), o[k++] = madsat(ua, ub, uc), o[k++] = max3(a, b, c), o[k++] = min3(a, b, c), o[k++] = median3(a, b, c);
    o[k++] = median3(ua, ub, uc), o[k++] = reverse_bits(ua), o[k++] = rotate(ua, ub & 31), o[k++] = extract_bits(a, 5, 9), o[k++] = extract_bits(ua, 5, 9);
    o[k++] = insert_bits(ua, ub, 4, 11), o[k++] = a < b, o[k++] = ua < ub, o[k++] = select(a, b, a > c);
    short sa = short(a), sb = short(b);
    ushort usa = ushort(a), usb = ushort(b);
    char ca = char(a), cb = char(b);
    o[k++] = sa * sb, o[k++] = short(sa + sb), o[k++] = ushort(usa * usb), o[k++] = addsat(sa, sb), o[k++] = addsat(ca, cb), o[k++] = subsat(uchar(a), uchar(b));
    o[k++] = clz(usa), o[k++] = rotate(usa, ushort(3)), o[k++] = reverse_bits(uchar(a)), o[k++] = mulhi(ca, cb);
    long la = long(a) * b;
    ulong l2 = ulong(ua) * ub + ulong(uc);
    o[k++] = uint(la >> 7), o[k++] = uint(l2 >> 32), o[k++] = uint(l2 % 1000003ul), o[k++] = uint(popcount(l2)), o[k++] = as_type<uint2>(la).y;
}

kernel void exact(device const float4 *in [[buffer(0)]], device uint *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    float a = in[i].x, b = in[i].y, c = in[i].z;
    device uint *o = out + i * 64;
    int k = 0;
    float r[] = {a + b, a - b, a * b, floor(a), ceil(a), trunc(a), rint(a), round(a), fract(a), fabs(a), copysign(a, b), fmin(a, b), fmax(a, b), sign(a), saturate(a),
                 clamp(a, -1.0f, 2.0f), step(a, b), min3(a, b, c), max3(a, b, c), median3(a, b, c), float(half(a)), float(as_type<ushort>(half(half(a) * half(b)))), float(floor(half(a))),
                 a < b ? c : a, float(int(a)), float(uint(fabs(a))), float(short(a)), float(uchar(clamp(a, 0.0f, 255.0f))), ldexp(a, 3), abs(a - b), fma(a, b, c)};
    for (uint j = 0; j < sizeof(r) / sizeof(r[0]); j++)
        o[k++] = as_type<uint>(r[j] + 0.0f);
    int e;
    float m = frexp(a, e), w;
    float f = modf(a, w);
    o[k++] = as_type<uint>(m), o[k++] = e, o[k++] = as_type<uint>(f + 0.0f), o[k++] = as_type<uint>(w + 0.0f);
    o[k++] = signbit(b), o[k++] = as_type<uint>(half2(half(a), half(b)));
    o[k++] = int(a), o[k++] = uint(fabs(b)), o[k++] = as_type<uint>(float(in[i].w)), o[k++] = any(in[i] > 1.0f), o[k++] = all(in[i] > -100.0f);
    float3x3 M = float3x3(float3(a, b, c), float3(b, c, a), float3(1, 2, 3));
    float3 v = M * float3(1, 2, in[i].w), u = float3(2, 1, 0) * M;
    float3x3 T = transpose(M);
    o[k++] = as_type<uint>(v.x + 0.0f), o[k++] = as_type<uint>(u.y + 0.0f), o[k++] = as_type<uint>(T[2].x + 0.0f), o[k++] = as_type<uint>(cross(v, float3(0, 0, 1)).y + 0.0f);
}

// What's only right to a few digits: the test works these out too.
kernel void functions(device const float2 *in [[buffer(0)]], device float *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    float a = in[i].x, b = in[i].y, p = fabs(a) + 0.01f, u = clamp(a / 8, -1.0f, 1.0f);
    device float *o = out + i * 48;
    int k = 0;
    o[k++] = sin(a), o[k++] = cos(a), o[k++] = tan(u), o[k++] = asin(u), o[k++] = acos(u), o[k++] = atan(a), o[k++] = atan2(a, b);
    o[k++] = sinh(u), o[k++] = cosh(u), o[k++] = tanh(u), o[k++] = asinh(a), o[k++] = acosh(p + 1), o[k++] = atanh(u * 0.9f), o[k++] = exp(u), o[k++] = exp2(u), o[k++] = exp10(u);
    o[k++] = log(p), o[k++] = log2(p), o[k++] = log10(p), o[k++] = pow(p, b), o[k++] = powr(p, b), o[k++] = sqrt(p), o[k++] = rsqrt(p), o[k++] = fmod(a, 1.7f);
    o[k++] = sinpi(u), o[k++] = cospi(u), o[k++] = tanpi(u * 0.4f), o[k++] = mix(a, b, 0.3f), o[k++] = smoothstep(-2.0f, 3.0f, a), o[k++] = a / (p + 1);
    o[k++] = length(float3(a, b, 1)), o[k++] = distance(float2(a, b), float2(1, 2)), o[k++] = normalize(float3(a, b, 1)).x, o[k++] = dot(float4(a, b, a, 1), float4(b, a, 1, b));
    o[k++] = reflect(float2(a, b), normalize(float2(1, 1))).x, o[k++] = determinant(float2x2(float2(a, b), float2(1, 3)));
    o[k++] = precise::sin(a), o[k++] = precise::exp(u), o[k++] = precise::pow(p, b), o[k++] = float(sin(half(u))), o[k++] = float(sqrt(half(p)));
    float cs, sn = sincos(a, cs);
    o[k++] = sn, o[k++] = cs;
}

// Threads that go different ways.
static int climb(int n)
{
    int steps = 0;
    while (n != 1 && steps < 500) {
        n = n & 1 ? n * 3 + 1 : n / 2;
        steps++;
    }
    return steps;
}
kernel void ways(device uint *out [[buffer(0)]], uint i [[thread_position_in_grid]])
{
    device uint *o = out + i * 8;
    o[0] = climb(i + 1);
    uint sum = 0;
    for (uint a = 0; a < i % 13; a++) {
        if (a == 5) continue;
        for (uint b = 0; b < 20; b++) {
            if ((a * b + i) % 17 == 3) break;
            sum += a ^ b;
            if (sum > 900) { o[5] = b; break; }
        }
        if (sum > 1000) break;
    }
    o[1] = sum;
    uint s = 7;
    switch (i % 9) {
    case 0: s = 1; break;
    case 1: s = 2;
    case 2: s *= 3; break;
    case 5: for (uint k = 0; k < i; k++) s = s * 31 + k; break;
    case 7: if (i > 20) { s = 99; break; } s = 5;
    default: s += i;
    }
    o[2] = s;
    uint table[12];
    for (uint k = 0; k < 12; k++) table[k] = k * i;
    for (uint k = 0; k < 12; k++) table[(k * 5 + i) % 12] += table[k];
    o[3] = table[i % 12] ^ table[11];
    uint x = i, y = 1, last = 0;
    do { uint t = x; x = y; y = t + y; last++; } while (y < 1000 && last < i % 30);
    o[4] = x * 3 + y;
    if (i % 3 == 0) return;
    if (i % 5 == 0) { o[6] = 5; return; }
    o[6] = i;
    o[7] = as_type<uint>(float(x) / 4);
}

struct Ids {
    uint3 grid, group, inGroup;
    uint index, simd, inSimd, quad, inQuad, simds, quads, width;
    uint3 threads, dispatch, size, groups;
};
kernel void ids(device Ids *out [[buffer(0)]], uint3 g [[thread_position_in_grid]], uint3 t [[threadgroup_position_in_grid]], uint3 p [[thread_position_in_threadgroup]],
                uint i [[thread_index_in_threadgroup]], uint s [[simdgroup_index_in_threadgroup]], uint is [[thread_index_in_simdgroup]],
                uint q [[quadgroup_index_in_threadgroup]], uint iq [[thread_index_in_quadgroup]], uint ns [[simdgroups_per_threadgroup]],
                uint nq [[quadgroups_per_threadgroup]], uint w [[thread_execution_width]], uint3 n [[threads_per_threadgroup]],
                uint3 d [[dispatch_threads_per_threadgroup]], uint3 all [[threads_per_grid]], uint3 gs [[threadgroups_per_grid]])
{
    out[g.x + all.x * (g.y + all.y * g.z)] = {g, t, p, i, s, is, q, iq, ns, nq, w, n, d, all, gs};
}

constant uint kCount = 64;
kernel void groups(device const uint *in [[buffer(0)]], device uint *out [[buffer(1)]], threadgroup uint *mine [[threadgroup(0)]], uint i [[thread_position_in_grid]],
                   uint l [[thread_index_in_threadgroup]], uint n [[threads_per_threadgroup]], uint g [[threadgroup_position_in_grid]])
{
    threadgroup uint kept[kCount];
    threadgroup atomic_uint total;
    if (l == 0) atomic_store_explicit(&total, 0, memory_order_relaxed);
    mine[l] = in[i];
    threadgroup_barrier(mem_flags::mem_threadgroup);
    // Sums of all before, by doubling.
    for (uint step = 1; step < n; step *= 2) {
        kept[l] = mine[l] + (l >= step ? mine[l - step] : 0);
        threadgroup_barrier(mem_flags::mem_threadgroup);
        mine[l] = kept[l];
        threadgroup_barrier(mem_flags::mem_threadgroup);
    }
    atomic_fetch_add_explicit(&total, mine[l], memory_order_relaxed);
    threadgroup_barrier(mem_flags::mem_threadgroup);
    out[i] = mine[l] + atomic_load_explicit(&total, memory_order_relaxed) * 1000 + g;
}

kernel void atomics(device atomic_uint *u [[buffer(0)]], device atomic_int *s [[buffer(1)]], device atomic_float *f [[buffer(2)]], device uint *seen [[buffer(3)]],
                    uint i [[thread_position_in_grid]])
{
    atomic_fetch_add_explicit(&u[0], i, memory_order_relaxed), atomic_fetch_sub_explicit(&u[1], 3, memory_order_relaxed);
    atomic_fetch_and_explicit(&u[2], ~(1u << (i % 7)), memory_order_relaxed), atomic_fetch_or_explicit(&u[3], 1u << (i % 11), memory_order_relaxed);
    atomic_fetch_xor_explicit(&u[4], i * 2654435761u, memory_order_relaxed), atomic_fetch_max_explicit(&u[5], i ^ 0x55, memory_order_relaxed);
    atomic_fetch_min_explicit(&u[6], i ^ 0x55, memory_order_relaxed);
    atomic_fetch_min_explicit(&s[0], int(i) - 100, memory_order_relaxed), atomic_fetch_max_explicit(&s[1], int(i) - 100, memory_order_relaxed);
    atomic_fetch_add_explicit(f, 0.5f, memory_order_relaxed);
    uint slot = atomic_fetch_add_explicit(&u[7], 1, memory_order_relaxed);
    seen[slot] = 1;
    // A lock-free multiplication.
    uint old = atomic_load_explicit(&u[8], memory_order_relaxed);
    while (!atomic_compare_exchange_weak_explicit(&u[8], &old, old * 3, memory_order_relaxed, memory_order_relaxed)) {}
}

kernel void together(device const float *in [[buffer(0)]], device float *out [[buffer(1)]], uint i [[thread_position_in_grid]], uint l [[thread_index_in_simdgroup]])
{
    float x = in[i];
    int n = int(x * 4);
    device float *o = out + i * 40;
    int k = 0;
    o[k++] = simd_sum(x), o[k++] = simd_max(x), o[k++] = simd_min(x), o[k++] = simd_product(n & 1 ? 1 : 2), o[k++] = simd_prefix_inclusive_sum(n), o[k++] = simd_prefix_exclusive_sum(x);
    o[k++] = simd_and(n | 1), o[k++] = simd_or(n), o[k++] = simd_xor(n), o[k++] = simd_broadcast(x, ushort(3)), o[k++] = simd_broadcast_first(x), o[k++] = simd_shuffle(x, ushort(31 - l));
    float up = simd_shuffle_up(x, ushort(2)), down = simd_shuffle_down(x, ushort(3));
    o[k++] = simd_shuffle_xor(x, ushort(5)), o[k++] = l < 2 ? 0 : up, o[k++] = l > 28 ? 0 : down;
    o[k++] = simd_shuffle_rotate_up(x, ushort(4)), o[k++] = simd_shuffle_rotate_down(x, ushort(7));
    o[k++] = simd_shuffle_and_fill_up(x, -x, ushort(3)), o[k++] = simd_shuffle_and_fill_down(x, -x, ushort(5)), o[k++] = simd_shuffle_and_fill_down(x, -x, ushort(1), ushort(8));
    o[k++] = simd_any(x > 9), o[k++] = simd_all(x > -100), o[k++] = simd_is_first(), o[k++] = popcount(uint(ulong(simd_ballot(x > 1)))), o[k++] = popcount(uint(ulong(simd_active_threads_mask())));
    o[k++] = quad_sum(x), o[k++] = quad_max(x), o[k++] = quad_broadcast(x, ushort(2)), o[k++] = quad_shuffle_xor(x, ushort(1)), o[k++] = quad_prefix_exclusive_sum(x);
    if (l % 3 == 1) o[k++] = simd_sum(x * 2 + 1), o[k++] = simd_is_first(), o[k++] = simd_prefix_inclusive_sum(1), o[k++] = quad_sum(1);
    else k += 4;
    float4 v = simd_sum(float4(x, 1, l, -1)), w = simd_shuffle(float4(x, 1, l, -1), ushort(l ^ 1));
    o[k++] = v.y + v.z * 2 + v.w, o[k++] = w.x + w.z;
}

struct Inner { float2 a; int b[3]; };
struct Outer { Inner one; packed_float3 packed; bool flag; uchar4 bytes; half3 h; ulong l; float4x4 m; Inner many[2]; };
kernel void structs(device Outer *io [[buffer(0)]], constant Inner &c [[buffer(1)]], device uint *sizes [[buffer(2)]], uint i [[thread_position_in_grid]])
{
    Outer o = io[i];
    o.one.a += c.a, o.one.b[i % 3] = c.b[(i + 1) % 3];
    float3 p = o.packed;
    o.packed = p.zxy * 2, o.flag = !o.flag, o.bytes = o.bytes.wzyx + uchar4(i), o.h = half3(p) / 2, o.l += 1ul << 40, o.m = o.m * float4x4(2.0f);
    o.many[i & 1] = o.one;
    io[i] = o;
    if (i == 0) sizes[0] = sizeof(Outer), sizes[1] = alignof(Outer), sizes[2] = __builtin_offsetof(Outer, m);
}

constant bool wanted [[function_constant(0)]];
constant float scale [[function_constant(1)]];
constant int2 pair [[function_constant(2)]];
constant bool hasPair = is_function_constant_defined(pair);
constant int count = wanted ? 3 : 5;
constant bool both = wanted && hasPair;
kernel void constants(device float *out [[buffer(0)]], device float *more [[buffer(1), function_constant(wanted)]], constant float &less [[buffer(2), function_constant(both)]],
                      uint i [[thread_position_in_grid]])
{
    float x = scale * i;
    for (int k = 0; k < count; k++) x += k;
    if (hasPair) x += pair.y;
    out[i] = x;
    if (wanted) more[i] = -x;
    if (both) more[i] -= less;
}

struct Arguments {
    device float *numbers [[id(0)]];
    texture2d<float> picture [[id(2)]];
    array<texture2d<float>, 3> pictures [[id(3)]];
    sampler s [[id(8)]];
    float scale [[id(9)]];
    constant Inner *inner [[id(10)]];
    float4 v [[id(11)]];
};
kernel void arguments(constant Arguments &a [[buffer(0)]], device float4 *out [[buffer(1)]], array<texture2d<float>, 2> t [[texture(3)]], uint i [[thread_position_in_grid]])
{
    out[i] = a.numbers[i] * a.scale + a.picture.read(uint2(i % 4, 1)) + a.pictures[i % 3].sample(a.s, float2(i % 4 + 0.5f, 0.5f) / 4) + a.inner->b[i % 3] + a.v + t[i & 1].read(uint2(i % 4, 2));
}

kernel void packs(device const float4 *in [[buffer(0)]], device uint *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    float4 v = in[i];
    device uint *o = out + i * 24;
    o[0] = pack_float_to_unorm4x8(v), o[1] = pack_float_to_snorm4x8(v), o[2] = pack_float_to_unorm2x16(v.xy), o[3] = pack_float_to_snorm2x16(v.zw);
    o[4] = pack_float_to_srgb_unorm4x8(v), o[5] = pack_float_to_unorm10a2(v), o[6] = pack_half_to_unorm4x8(half4(half(i) / 4, 0.5h, 1, 0.125h)), o[7] = pack_float_to_unorm565(v.xyz);
    uint p = 0x9b40e07fu * (i + 1);
    float4 a = unpack_unorm4x8_to_float(p), b = unpack_snorm4x8_to_float(p), c = unpack_unorm10a2_to_float(p), d = unpack_unorm4x8_srgb_to_float(p);
    float2 e = unpack_unorm2x16_to_float(p), f = unpack_snorm2x16_to_float(p);
    o[8] = uint(a.x * 255 + .5f), o[9] = int(b.y * 1000), o[10] = uint(c.z * 1023 + .5f), o[11] = uint(d.y * 1000), o[12] = uint(e.y * 65535 + .5f), o[13] = int(f.x * 10000), o[14] = uint(c.w * 3 + .5f);
    o[15] = uint(unpack_unorm565_to_float(ushort(p)).x * 31 + .5f);
}

// --- textures ---

kernel void copies(texture2d<float> in [[texture(0)]], texture2d<float, access::write> out [[texture(1)]], texture2d<uint, access::read_write> count [[texture(2)]], uint2 p [[thread_position_in_grid]])
{
    out.write(in.read(p).bgra * 0.5f + 0.25f, p);
    count.write(count.read(p) + p.x * 10 + p.y, p);
}
kernel void sizes(texture2d<float> a [[texture(0)]], texture3d<float> b [[texture(1)]], texturecube_array<float> c [[texture(2)]], texture1d<float> d [[texture(3)]],
                  texture2d_array<float> e [[texture(4)]], texture2d<float> none [[texture(5)]], device uint *o [[buffer(0)]])
{
    int k = 0;
    o[k++] = a.get_width(), o[k++] = a.get_height(), o[k++] = a.get_width(2), o[k++] = a.get_num_mip_levels(), o[k++] = b.get_depth(), o[k++] = b.get_depth(1), o[k++] = c.get_array_size();
    o[k++] = c.get_width(), o[k++] = d.get_width(), o[k++] = e.get_array_size(), o[k++] = is_null_texture(none), o[k++] = is_null_texture(a);
    o[k++] = as_type<uint>(a.read(uint2(1000, 0)).x + 0.0f);
}
struct Where { float4 at; float level; float slice; float reference; float bias; };
kernel void samples(texture2d<float> t [[texture(0)]], sampler s [[sampler(0)]], constant Where *w [[buffer(0)]], device float4 *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    out[i * 4] = t.sample(s, w[i].at.xy, level(w[i].level));
    out[i * 4 + 1] = t.sample(s, w[i].at.xy, level(w[i].level), int2(1, -2));
    out[i * 4 + 2] = t.gather(s, w[i].at.xy);
    out[i * 4 + 3] = t.sample(s, w[i].at.xy, gradient2d(float2(w[i].at.z, 0), float2(0, w[i].at.w)));
}
kernel void shapes(texture3d<float> t3 [[texture(0)]], texturecube<float> tc [[texture(1)]], texture2d_array<float> ta [[texture(2)]], texture1d<float> t1 [[texture(3)]],
                   texturecube_array<float> tca [[texture(4)]], depth2d<float> d [[texture(5)]], texture_buffer<float> tb [[texture(6)]],
                   sampler s [[sampler(0)]], sampler c [[sampler(1)]], constant Where *w [[buffer(0)]], device float4 *out [[buffer(1)]], uint i [[thread_position_in_grid]])
{
    constexpr sampler pixel(coord::pixel, filter::linear, address::clamp_to_edge), less(compare_func::less, filter::linear);
    device float4 *o = out + i * 10;
    float4 at = w[i].at;
    o[0] = t3.sample(s, at.xyz), o[1] = tc.sample(s, at.xyz * 2 - 1), o[2] = ta.sample(s, at.xy, uint(w[i].slice)), o[3] = t1.sample(s, at.x);
    o[4] = tca.sample(s, at.zyx * 2 - 1, uint(w[i].slice)), o[5] = float4(d.sample(s, at.xy), d.sample_compare(c, at.xy, w[i].reference), d.sample_compare(less, at.yx, w[i].reference), 0);
    o[6] = d.gather(s, at.xy), o[7] = tb.read(i % 8), o[8] = ta.sample(pixel, at.xy * 6, 1), o[9] = d.gather_compare(less, at.xy, w[i].reference);
}
kernel void writes(texture3d<float, access::write> t3 [[texture(0)]], texture2d_array<half, access::write> ta [[texture(1)]], texture2d<uint, access::read_write> at [[texture(2)]],
                   texture2d<int, access::write> ti [[texture(3)]], uint2 p [[thread_position_in_grid]])
{
    t3.write(float4(p.x, p.y, 1, 2) / 8, uint3(p, p.x & 1)), ta.write(half4(p.x / 4.0h, 0.5h, p.y / 4.0h, 1), p, p.y & 1);
    at.atomic_fetch_add(uint2(p.x & 1, 0), p.y + 1), at.atomic_fetch_max(uint2(2, 0), p.x * p.y);
    if (all(p == 0)) at.atomic_store(uint4(77), uint2(3, 0));
    ti.write(int4(p.x, -int(p.y), 300, -300), p), ti.write(int4(1), uint2(99, 99));
}
