// SPDX-License-Identifier: MIT OR Apache-2.0
// Compressed constants (palettes, quantized and sparse weights), and quantization.
#include "ops.h"
#include <algorithm>
#include <bit>

namespace cm::mil {

using T_ = cm::Tensor;
static size_t z(int64_t i) { return static_cast<size_t>(i); }

// scale * (data - offset), each entry of scale and offset for a block of data
static T_ dequantized(const T_ &data, const T_ &scale, const T_ &offset, DT type) {
    if (scale.rank() != data.rank() || (offset && offset.shape != scale.shape)) fail("the scale or offset has the wrong shape");
    Shape block(data.rank()), at(data.rank()), s = stridesOf(scale.shape);
    for (size_t i = 0; i < data.rank(); i++) {
        if (scale.shape[i] < 1 || data.shape[i] % scale.shape[i]) fail("the scale's shape doesn't divide the data's");
        block[i] = data.shape[i] / scale.shape[i];
    }
    T_ out(DT::F32, data.shape), by = scale.cast(DT::F32), less = offset ? offset.cast(DT::F32) : T_(), x = data.cast(DT::F32);
    const float *p = x.data<float>(), *f = by.data<float>(), *o = less ? less.data<float>() : nullptr;
    float *q = out.data<float>();
    int64_t n = out.count(), inner = data.rank() ? data.shape.back() : 1, run = data.rank() ? block.back() : 1;
    for (int64_t i = 0; i < n; i += inner) {
        int64_t row = 0;
        for (size_t d = 0; d + 1 < at.size(); d++) row += at[d] / block[d] * s[d];
        for (int64_t j = 0; j < inner; j++) q[i + j] = f[row + j / run] * (p[i + j] - (o ? o[row + j / run] : 0));
        for (size_t d = at.size() < 2 ? 0 : at.size() - 1; d-- > 0;) {
            if (++at[d] < data.shape[d]) break;
            at[d] = 0;
        }
    }
    return out.cast(type);
}
// A scalar, or a value for each index of an axis, as the full shape
static T_ alongAxis(Ctx &c, const T_ &v, const T_ &data) {
    Shape s(data.rank(), 1);
    if (v.count() != 1) {
        if (!c.has("axis")) fail("there is no axis");
        auto axis = z(axisOf(c.i("axis", 0), data.rank()));
        if (data.shape[axis] != v.count()) fail("a parameter has the wrong length");
        s[axis] = v.count();
    }
    return v.reshaped(s);
}
static void affineDequantize(Ctx &c) {
    const T_ &data = c.in("quantized_data");
    T_ scale = alongAxis(c, c.in("scale"), data);
    c.out(dequantized(data, scale, k::broadcastTo(alongAxis(c, c.in("zero_point"), data), scale.shape), scale.type));
}
static void blockwise(Ctx &c) {
    c.out(dequantized(c.in("data"), c.in("scale"), c.opt("offset"), c.in("scale").type));
}
static void dequantize(Ctx &c) {
    const T_ &data = c.in("input");
    T_ scale = alongAxis(c, c.in("scale"), data), zero = c.has("zero_point") ? alongAxis(c, c.in("zero_point"), data) : T_();
    if (zero) {
        Shape both = k::broadcastShape(scale.shape, zero.shape);
        scale = k::broadcastTo(scale, both);
        zero = k::broadcastTo(zero, both);
    }
    c.out(dequantized(data, scale, zero, scale.type));
}
static void quantize(Ctx &c) {
    const T_ &x = c.in("input");
    T_ y = k::zip<float, float>(c.f32("input"), alongAxis(c, c.in("scale"), x).cast(DT::F32), [](float v, float s) { return rintf(v / s); });
    if (c.has("zero_point")) y = k::zip<float, float>(y, alongAxis(c, c.in("zero_point"), x).cast(DT::F32), [](float v, float o) { return v + o; });
    c.out(y.cast(c.s("output_dtype", "int8") == "uint8" ? DT::U8 : DT::I8));      // (which saturates)
}

// Values looked up in tables, one for each block of the indices. entries: how many indices
// there are for which place(i) says where each belongs in the whole.
static T_ looked(const T_ &indices, const T_ &lut, int64_t axis, const Shape &whole, const std::vector<int64_t> *places) {
    size_t rank = whole.size();
    if (lut.rank() != rank + 2) fail("the table has the wrong rank");
    int64_t entries = lut.shape[rank], width = lut.shape[rank + 1];
    if (width != 1 && axis < 0) fail("the table has vectors, but there is no axis for them");
    // A vector axis's blocks count the values that come out, which divide as the indices do
    Shape block(rank), s = stridesOf(whole);
    for (size_t i = 0; i < rank; i++) {
        if (lut.shape[i] < 1 || whole[i] % lut.shape[i]) fail("the table's shape doesn't divide the indices'");
        block[i] = whole[i] / lut.shape[i];
    }
    int64_t n = indices.count();
    T_ out;
    if (places) out = T_(lut.type, {countOf({n, width})});
    else {
        Shape shape = whole;
        if (width != 1 && __builtin_mul_overflow(shape[z(axis)], width, &shape[z(axis)])) fail("the result is too large");
        out = T_(lut.type, shape);
    }
    if (places && width != 1) fail("sparse vectors in tables aren't supported");
    int64_t inner = width == 1 ? 1 : countOf(Shape(whole.begin() + axis + 1, whole.end()));
    std::vector<int64_t> index = indices.integers();
    withType(lut.type, [&](auto t) {
        using T = decltype(t);
        const T *p = lut.data<T>();
        T *q = out.data<T>();
        for (int64_t i = 0; i < n; i++) {
            int64_t place = places ? (*places)[z(i)] : i, table = 0;
            for (size_t d = 0; d < rank; d++) table = table * lut.shape[d] + place / s[d] % whole[d] / block[d];
            if (index[z(i)] < 0 || index[z(i)] >= entries) fail("an index is outside of its table");
            const T *from = p + (table * entries + index[z(i)]) * width;
            if (width == 1) q[i] = *from;
            else for (int64_t v = 0; v < width; v++) q[(place / inner * width + v) * inner + place % inner] = from[v];
        }
    });
    return out;
}
static void lutToDense(Ctx &c) {
    const T_ &indices = c.in("indices"), &lut = c.in("lut");
    if (!c.has("shape")) {
        return c.out(looked(indices, lut, c.has("vector_axis") ? axisOf(c.i("vector_axis", 0), indices.rank()) : -1, indices.shape, nullptr));
    }
    // The first form: packed indices and one table
    auto n = static_cast<uint64_t>(lut.count());
    int bits = std::bit_width(n) - 1;
    if (n < 2 || n > 256 || !std::has_single_bit(n) || bits == 3 || bits == 5 || bits == 7) fail("a table of %lld entries isn't supported", lut.count());
    T_ flat = unpack(DT::U8, bits, c.ints("shape"), indices.data<uint8_t>(), indices.bytes());
    Shape s(flat.rank() + 2, 1);
    s[flat.rank()] = lut.count();
    c.out(looked(flat, lut.reshaped(s), -1, flat.shape, nullptr));
}
static std::vector<int64_t> setBits(const T_ &mask, int64_t expected) {
    std::vector<int64_t> at;
    for (int64_t i = 0; i < mask.count(); i++) if (mask.integer(i)) at.push_back(i);
    if (static_cast<int64_t>(at.size()) != expected) fail("the mask has %zu values set, and there are %lld", at.size(), expected);
    return at;
}
static void sparseToDense(Ctx &c) {
    const T_ &data = c.in("nonzero_data");
    T_ mask = c.in("mask");
    if (c.has("shape")) mask = unpack(DT::U8, 1, c.ints("shape"), mask.data<uint8_t>(), mask.bytes());
    auto at = setBits(mask, data.count());
    T_ out(data.type, mask.shape);
    withType(data.type, [&](auto t) {
        using T = decltype(t);
        for (size_t i = 0; i < at.size(); i++) out.data<T>()[at[i]] = data.data<T>()[i];
    });
    c.out(out);
}
static void lutToSparse(Ctx &c) {
    const T_ &mask = c.in("indices_mask"), &indices = c.in("indices_nonzero_data");
    auto at = setBits(mask, indices.count());
    c.out(looked(indices, c.in("lut"), -1, mask.shape, &at), 1);
    c.out(mask);
}
static void sparseBlockwise(Ctx &c) {
    const T_ &mask = c.in("data_mask"), &data = c.in("nonzero_data"), &scale = c.in("scale");
    auto at = setBits(mask, data.count());
    // Spread out, worked out, and picked up again
    T_ dense(data.type, mask.shape), out(scale.type, {data.count()});
    withType(data.type, [&](auto t) { for (size_t i = 0; i < at.size(); i++) dense.data<decltype(t)>()[at[i]] = data.data<decltype(t)>()[i]; });
    T_ all = dequantized(dense, scale, c.opt("offset"), scale.type);
    withType(scale.type, [&](auto t) { for (size_t i = 0; i < at.size(); i++) out.data<decltype(t)>()[i] = all.data<decltype(t)>()[at[i]]; });
    c.out(mask);
    c.out(out, 1);
}
static void constantCast(Ctx &c) { c.out(c.in("source_val").cast(c.s("output_dtype", "") == "fp16" ? DT::F16 : DT::F32)); }

const std::vector<OpInfo> constantOps = {
    {"constexpr_affine_dequantize", "quantized_data zero_point scale axis", affineDequantize},
    {"constexpr_blockwise_shift_scale", "data scale ?offset", blockwise},
    {"constexpr_lut_to_dense", "indices lut ?shape ?vector_axis", lutToDense},
    {"constexpr_sparse_to_dense", "nonzero_data mask ?shape", sparseToDense},
    {"constexpr_lut_to_sparse", "indices_mask indices_nonzero_data lut ?vector_axis", lutToSparse},
    {"constexpr_sparse_blockwise_shift_scale", "data_mask nonzero_data scale ?offset", sparseBlockwise},
    {"constexpr_cast", "source_val output_dtype:fp16|fp32", constantCast},
    {"quantize", "input scale ?zero_point ?axis output_dtype:int8|uint8", quantize},
    {"dequantize", "input scale ?zero_point ?axis", dequantize},
};

}  // namespace cm::mil
