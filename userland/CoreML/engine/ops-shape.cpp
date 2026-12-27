// SPDX-License-Identifier: MIT OR Apache-2.0
// Shapes and places: rearranging, slicing, gathering and scattering, sorting, reducing,
// lists, states and control flow.
#include "ops.h"
#include <algorithm>
#include <numeric>
#include <random>

namespace cm::mil {

using T_ = cm::Tensor;
static T_ i32s(const Shape &v) {
    std::vector<int32_t> out;
    for (auto i : v) out.push_back(convert<int32_t>(static_cast<double>(i)));
    return T_::of<int32_t>({static_cast<int64_t>(v.size())}, out);
}
static size_t z(int64_t i) { return static_cast<size_t>(i); }

std::vector<int64_t> axesOf(const std::vector<int64_t> &axes, size_t rank) {
    std::vector<int64_t> out;
    for (auto a : axes) out.push_back(axisOf(a, rank));
    std::sort(out.begin(), out.end());
    if (std::adjacent_find(out.begin(), out.end()) != out.end()) fail("an axis is given twice");
    return out;
}
static int64_t span(const Shape &s, size_t from, size_t to) {
    int64_t n = 1;
    for (size_t i = from; i < to; i++) n *= s[i];
    return n;
}

static void identity(Ctx &c) { c.outAny(c.any("x")); }
static void shape(Ctx &c) { c.out(i32s(c.in("x").shape).cast(c.want())); }
static void reshape(Ctx &c) {
    const T_ &x = c.in("x");
    Shape to = c.ints("shape");
    int64_t known = 1;
    size_t free = SIZE_MAX;
    for (size_t i = 0; i < to.size(); i++) {
        if (to[i] == 0 && x.count() != 0) {
            if (to.size() != x.rank()) fail("a size of 0 needs the same rank");
            to[i] = x.shape[i];
        }
        if (to[i] == -1) {
            if (free != SIZE_MAX) fail("two sizes are -1");
            free = i;
        } else if (to[i] < 0 || __builtin_mul_overflow(known, to[i], &known)) fail("the new shape has a bad size");
    }
    if (free != SIZE_MAX) to[free] = known ? x.count() / known : 0;
    c.out(x.reshaped(to));
}
static void reshapeLike(Ctx &c) {
    auto refs = c.tensors("ref_tensors");
    auto begins = c.ints("begins"), ends = c.ints("ends"), masks = c.ints("end_masks");
    if (begins.size() != refs.size() || ends.size() != refs.size() || masks.size() != refs.size()) fail("the lists differ in length");
    Shape to;
    for (size_t i = 0; i < refs.size(); i++) {
        auto n = static_cast<int64_t>(refs[i].rank());
        int64_t b = begins[i] < 0 ? begins[i] + n : begins[i], e = masks[i] ? n : ends[i] < 0 ? ends[i] + n : ends[i];
        if (b < 0 || e > n || b > e) fail("a range of axes is out of bounds");
        to.insert(to.end(), refs[i].shape.begin() + b, refs[i].shape.begin() + e);
    }
    c.out(c.in("x").reshaped(to));
}
static void expandDims(Ctx &c) {
    const T_ &x = c.in("x");
    auto axes = c.ints("axes");
    axes = axesOf(axes, x.rank() + axes.size());
    Shape to = x.shape;
    for (auto a : axes) to.insert(to.begin() + a, 1);
    c.out(x.reshaped(to));
}
static void squeeze(Ctx &c) {
    const T_ &x = c.in("x");
    auto axes = axesOf(c.ints("axes"), x.rank());
    Shape to;
    for (size_t i = 0; i < x.rank(); i++) {
        bool gone = c.has("axes") ? std::binary_search(axes.begin(), axes.end(), static_cast<int64_t>(i)) : x.shape[i] == 1;
        if (gone && x.shape[i] != 1) fail("an axis of size %lld can't be squeezed", x.shape[i]);
        if (!gone) to.push_back(x.shape[i]);
    }
    c.out(x.reshaped(to));
}
static void flatten2d(Ctx &c) {
    const T_ &x = c.in("x");
    int64_t axis = c.i("axis", 1), rank = static_cast<int64_t>(x.rank());
    if (axis < 0) axis += rank;
    if (axis < 0 || axis > rank) fail("the axis is out of range");
    int64_t before = span(x.shape, 0, z(axis));
    c.out(x.reshaped({before, span(x.shape, z(axis), x.rank())}));
}
static void transpose(Ctx &c) { c.out(k::transpose(c.in("x"), c.ints("perm"))); }
static void concat(Ctx &c) {
    auto parts = c.tensors("values");
    if (!c.b("interleave", false)) return c.out(k::concat(parts, c.i("axis", 0)));
    // Taken in turns: stacked after the axis, then merged into it
    int64_t axis = axisOf(c.i("axis", 0), parts.at(0).rank());
    Shape to = parts[0].shape, split = to;
    split.insert(split.begin() + axis + 1, 1);
    for (auto &p : parts) {
        if (p.shape != to) fail("interleaved tensors have to have one shape");
        p = p.reshaped(split);
    }
    to[z(axis)] *= static_cast<int64_t>(parts.size());
    c.out(k::concat(parts, axis + 1).reshaped(to));
}
static void stack(Ctx &c) {
    auto parts = c.tensors("values");
    if (parts.empty()) fail("there is nothing to stack");
    int64_t axis = axisOf(c.i("axis", 0), parts[0].rank() + 1);
    const Shape one = parts[0].shape;
    for (auto &p : parts) {
        if (p.shape != one) fail("stacked tensors have to have one shape");
        Shape s = one;
        s.insert(s.begin() + axis, 1);
        p = p.reshaped(s);
    }
    c.out(k::concat(parts, axis));
}
static T_ part(const T_ &x, int64_t axis, int64_t begin, int64_t size) {
    Shape b(x.rank()), s = x.shape;
    b[z(axis)] = begin;
    s[z(axis)] = size;
    return k::slice(x, b, Shape(x.rank(), 1), s);
}
static void split(Ctx &c) {
    const T_ &x = c.in("x");
    int64_t axis = axisOf(c.i("axis", 0), x.rank()), n = x.shape[z(axis)];
    std::vector<int64_t> sizes = c.ints("split_sizes");
    if (sizes.empty()) {
        int64_t count = c.i("num_splits", 0);
        if (count < 1 || count != static_cast<int64_t>(c.outputs()) || n % count) fail("%lld can't be split in %lld", n, count);
        sizes.assign(z(count), n / count);
    }
    if (sizes.size() != c.outputs() || std::accumulate(sizes.begin(), sizes.end(), int64_t(0)) != n) fail("the parts' sizes don't add up");
    int64_t at = 0;
    for (size_t i = 0; i < sizes.size(); i++) {
        c.out(part(x, axis, at, sizes[i]), i);
        at += sizes[i];
    }
}

Slice sliceOf(Ctx &c, const Shape &shape) {
    size_t rank = shape.size();
    auto begin = c.ints("begin"), end = c.ints("end"), step = c.ints("stride", Shape(rank, 1));
    auto noBegin = c.ints("begin_mask", Shape(rank)), noEnd = c.ints("end_mask", Shape(rank)), index = c.ints("squeeze_mask", Shape(rank));
    for (auto *v : {&begin, &end, &step, &noBegin, &noEnd, &index}) if (v->size() != rank) fail("a slice's parameter has the wrong length");
    Slice s;
    for (size_t i = 0; i < rank; i++) {
        int64_t n = shape[i], b = begin[i], e = end[i], by = step[i];
        if (index[i]) {
            if (noBegin[i]) b = 0;
            if (b < 0) b += n;
            if (b < 0 || b >= n) fail("index %lld is out of range for a size of %lld", begin[i], n);
            s.begin.push_back(b);
            s.step.push_back(1);
            s.size.push_back(1);
            continue;
        }
        if (by == 0) fail("a slice's stride is 0");
        // (Python's rules)
        int64_t low = by > 0 ? 0 : -1, high = by > 0 ? n : n - 1;
        auto place = [&](int64_t v) { return std::clamp(v < 0 ? v + n : v, low, high); };
        b = noBegin[i] ? (by > 0 ? 0 : n - 1) : place(b);
        e = noEnd[i] ? (by > 0 ? n : -1) : place(e);
        int64_t size = by > 0 ? (e > b ? (e - b - 1) / by + 1 : 0) : (e < b ? (b - e - 1) / (by == INT64_MIN ? INT64_MAX : -by) + 1 : 0);
        s.begin.push_back(size ? b : 0);
        s.step.push_back(by);
        s.size.push_back(size);
        s.squeezed.push_back(size);
    }
    return s;
}
static void sliceByIndex(Ctx &c) {
    const T_ &x = c.in("x");
    Slice s = sliceOf(c, x.shape);
    c.out(k::slice(x, s.begin, s.step, s.size).reshaped(s.squeezed));
}
static void sliceUpdate(Ctx &c) {
    Slice s = sliceOf(c, c.in("x").shape);
    T_ update = c.in("update");
    if (update.shape != s.squeezed) fail("the update has the shape [%s], and the slice [%s]", describe(update.shape).c_str(), describe(s.squeezed).c_str());
    T_ x = c.take("x");
    k::sliceStore(x, update, s.begin, s.step, s.size);
    c.out(x);
}
static void sliceBySize(Ctx &c) {
    const T_ &x = c.in("x");
    auto begin = c.ints("begin"), size = c.ints("size");
    if (begin.size() != x.rank() || size.size() != x.rank()) fail("a slice's parameter has the wrong length");
    for (size_t i = 0; i < x.rank(); i++) {
        if (begin[i] < 0) begin[i] += x.shape[i];
        if (size[i] == -1) size[i] = x.shape[i] - begin[i];
    }
    c.out(k::slice(x, begin, Shape(x.rank(), 1), size));
}
static void tile(Ctx &c) { c.out(k::tile(c.in("x"), c.ints("reps"))); }
static void pad(Ctx &c) {
    const T_ &x = c.in("x");
    auto p = c.ints("pad");
    if (p.size() % 2 || p.size() / 2 > x.rank()) fail("the padding has the wrong length");
    Shape before(x.rank()), after(x.rank());
    size_t skip = x.rank() - p.size() / 2;
    for (size_t i = 0; i < p.size() / 2; i++) {
        before[skip + i] = p[2 * i];
        after[skip + i] = p[2 * i + 1];
    }
    std::string mode = c.s("mode", "constant");
    c.out(k::pad(x, before, after, mode == "constant" ? k::Pad::Constant : mode == "reflect" ? k::Pad::Reflect : k::Pad::Replicate,
                 c.d("constant_val", 0)));
}
static void reverse(Ctx &c) {
    const T_ &x = c.in("x");
    Shape begin(x.rank()), step(x.rank(), 1);
    std::vector<int64_t> all(x.rank());
    std::iota(all.begin(), all.end(), 0);
    for (auto a : axesOf(c.ints("axes", all), x.rank())) {
        begin[z(a)] = std::max<int64_t>(x.shape[z(a)] - 1, 0);
        step[z(a)] = -1;
    }
    c.out(k::slice(x, begin, step, x.shape));
}
static void reverseSequence(Ctx &c) {
    T_ x = c.take("x");
    int64_t seq = axisOf(c.i("seq_axis", 0), x.rank()), batch = axisOf(c.i("batch_axis", 0), x.rank());
    auto lengths = c.ints("lengths");
    if (seq == batch || static_cast<int64_t>(lengths.size()) != x.shape[z(batch)]) fail("the lengths don't match the batch");
    for (size_t b = 0; b < lengths.size(); b++) {
        if (lengths[b] < 0 || lengths[b] > x.shape[z(seq)]) fail("a length is out of range");
        if (!lengths[b]) continue;
        Shape begin(x.rank()), step(x.rank(), 1), size = x.shape;
        begin[z(batch)] = static_cast<int64_t>(b);
        size[z(batch)] = 1;
        size[z(seq)] = lengths[b];
        Shape from = begin;
        from[z(seq)] = lengths[b] - 1;
        step[z(seq)] = -1;
        T_ turned = k::slice(x, from, step, size);
        k::sliceStore(x, turned, begin, Shape(x.rank(), 1), size);
    }
    c.out(x);
}

static const T_ &image(Ctx &c) {
    if (c.in("x").rank() != 4) fail("the input isn't of rank 4");
    return c.in("x");
}
static int64_t block(Ctx &c, const char *name) {
    int64_t b = c.i(name, 0);
    if (b < 1 || b > INT32_MAX) fail("'%s' is out of range", name);
    return b;
}
static void depthToSpace(Ctx &c) {
    const T_ &x = image(c);
    int64_t b = block(c, "block_size"), n = x.shape[0], d = x.shape[1] / b / b, h = x.shape[2], w = x.shape[3];
    c.out(k::transpose(x.reshaped({n, b, b, d, h, w}), {0, 3, 4, 1, 5, 2}).reshaped({n, d, h * b, w * b}));
}
static void spaceToDepth(Ctx &c) {
    const T_ &x = image(c);
    int64_t b = block(c, "block_size"), n = x.shape[0], d = x.shape[1], h = x.shape[2] / b, w = x.shape[3] / b;
    c.out(k::transpose(x.reshaped({n, d, h, b, w, b}), {0, 3, 5, 1, 2, 4}).reshaped({n, d * b * b, h, w}));
}
static void pixelShuffle(Ctx &c) {
    const T_ &x = image(c);
    int64_t b = block(c, "upscale_factor"), n = x.shape[0], d = x.shape[1] / b / b, h = x.shape[2], w = x.shape[3];
    c.out(k::transpose(x.reshaped({n, d, b, b, h, w}), {0, 1, 4, 2, 5, 3}).reshaped({n, d, h * b, w * b}));
}
static void pixelUnshuffle(Ctx &c) {
    const T_ &x = image(c);
    int64_t b = block(c, "downscale_factor"), n = x.shape[0], d = x.shape[1], h = x.shape[2] / b, w = x.shape[3] / b;
    c.out(k::transpose(x.reshaped({n, d, h, b, w, b}), {0, 1, 3, 5, 2, 4}).reshaped({n, d * b * b, h, w}));
}
static void blocks(Ctx &c, const char *edges, Shape &b, Shape &p) {
    b = c.ints("block_shape");
    p = c.in(edges).integers();
    if (b.size() != 2 || p.size() != 4) fail("the blocks have the wrong length");
    for (auto v : b) if (v < 1 || v > INT32_MAX) fail("a block's size is out of range");
    for (auto v : p) if (v < 0) fail("'%s' is negative", edges);
}
static void spaceToBatch(Ctx &c) {
    Shape b, p;
    blocks(c, "paddings", b, p);
    T_ x = k::pad(image(c), {0, 0, p[0], p[2]}, {0, 0, p[1], p[3]}, k::Pad::Constant, 0);
    int64_t n = x.shape[0], d = x.shape[1], h = x.shape[2] / b[0], w = x.shape[3] / b[1];
    c.out(k::transpose(x.reshaped({n, d, h, b[0], w, b[1]}), {3, 5, 0, 1, 2, 4}).reshaped({countOf({n, b[0], b[1]}), d, h, w}));
}
static void batchToSpace(Ctx &c) {
    Shape b, p;
    blocks(c, "crops", b, p);
    const T_ &x = image(c);
    int64_t n = x.shape[0] / b[0] / b[1], d = x.shape[1], h = x.shape[2], w = x.shape[3];
    T_ y = k::transpose(x.reshaped({b[0], b[1], n, d, h, w}), {2, 3, 4, 0, 5, 1}).reshaped({n, d, h * b[0], w * b[1]});
    c.out(k::slice(y, {0, 0, p[0], p[2]}, Shape(4, 1), {n, d, y.shape[2] - p[0] - p[1], y.shape[3] - p[2] - p[3]}));
}
static void crop(Ctx &c) {
    const T_ &x = image(c);
    auto h = c.ints("crop_height"), w = c.ints("crop_width");
    if (h.size() != 2 || w.size() != 2) fail("the crop has the wrong length");
    c.out(k::slice(x, {0, 0, h[0], w[0]}, Shape(4, 1), {x.shape[0], x.shape[1], x.shape[2] - h[0] - h[1], x.shape[3] - w[0] - w[1]}));
}
static void slidingWindows(Ctx &c) {
    const T_ &x = c.in("x");
    int64_t axis = axisOf(c.i("axis", 0), x.rank()), size = c.i("size", 0), stride = c.i("stride", 1), n = x.shape[z(axis)];
    if (size < 1 || stride < 1 || size > n) fail("the window doesn't fit");
    int64_t count = (n - size) / stride + 1;
    std::vector<int32_t> at;
    for (int64_t i = 0; i < count; i++) for (int64_t j = 0; j < size; j++) at.push_back(static_cast<int32_t>(i * stride + j));
    c.out(k::gather(x, T_::of<int32_t>({count, size}, at), axis, 0));
}

static void gather(Ctx &c) { c.out(k::gather(c.in("x"), c.in("indices"), c.i("axis", 0), c.i("batch_dims", 0))); }
static int64_t within(int64_t i, int64_t size) {
    if (i < -size || i >= size) fail("index %lld is out of range for a size of %lld", i, size);
    return i < 0 ? i + size : i;
}
// Where each element of indices points along the axis: fn(place in x, place in indices)
template <class F> static void alongAxis(const T_ &x, const T_ &indices, int64_t a, F fn) {
    size_t axis = z(axisOf(a, x.rank()));
    if (indices.rank() != x.rank()) fail("the indices have a different rank");
    for (size_t i = 0; i < x.rank(); i++) if (i != axis && indices.shape[i] > x.shape[i]) fail("the indices have a larger shape");
    Shape s = stridesOf(x.shape), at(x.rank());
    int64_t n = indices.count();
    for (int64_t i = 0; i < n; i++) {
        int64_t p = 0;
        for (size_t d = 0; d < at.size(); d++) p += s[d] * (d == axis ? within(indices.integer(i), x.shape[d]) : at[d]);
        fn(p, i);
        for (size_t d = at.size(); d-- > 0;) {
            if (++at[d] < indices.shape[d]) break;
            at[d] = 0;
        }
    }
}
static void gatherAlongAxis(Ctx &c) {
    const T_ &x = c.in("x"), &indices = c.in("indices");
    T_ out(x.type, indices.shape);
    withType(x.type, [&](auto t) {
        using T = decltype(t);
        const T *p = x.data<T>();
        T *q = out.data<T>();
        alongAxis(x, indices, c.i("axis", 0), [&](int64_t from, int64_t to) { q[to] = p[from]; });
    });
    c.out(out);
}
template <class F> static void updating(const std::string &mode, F fn) {
    if (mode == "update") fn([](auto, auto b) { return b; });
    else if (mode == "add") fn([](auto a, auto b) { return static_cast<decltype(a)>(a + b); });
    else if (mode == "sub") fn([](auto a, auto b) { return static_cast<decltype(a)>(a - b); });
    else if (mode == "mul") fn([](auto a, auto b) { return static_cast<decltype(a)>(a * b); });
    else if (mode == "max") fn([](auto a, auto b) { return std::max(a, b); });
    else if (mode == "min") fn([](auto a, auto b) { return std::min(a, b); });
    else fn([](auto a, auto b) {
        if constexpr (std::is_integral_v<decltype(a)>) if (b == 0 || (b == static_cast<decltype(b)>(-1))) fail("integers can't be divided by %d", static_cast<int>(b));
        return static_cast<decltype(a)>(a / b);
    });
}
// Calls fn(data, updates, combine) with the right types
template <class F> static void scattering(Ctx &c, const char *missing, F fn) {
    T_ updates = c.in("updates"), data = c.take("data");
    if (updates.type != data.type) fail("the updates have a different type");
    withType(data.type, [&](auto t) {
        using T = decltype(t);
        if constexpr (std::is_same_v<T, bool>) fail("bool values aren't supported");
        else updating(c.s("mode", missing), [&](auto combine) { fn(data, data.template data<T>(), updates, updates.template data<T>(), combine); });
    });
    c.out(data);
}
static void scatterAlongAxis(Ctx &c) {
    T_ indices = c.in("indices");
    scattering(c, "add", [&](T_ &data, auto *p, const T_ &updates, const auto *u, auto combine) {
        if (updates.shape != indices.shape) fail("the updates and indices differ in shape");
        alongAxis(data, indices, c.i("axis", 0), [&](int64_t to, int64_t from) { p[to] = combine(p[to], u[from]); });
    });
}
static void scatter(Ctx &c) {
    T_ indices = c.in("indices");
    scattering(c, "update", [&](T_ &data, auto *p, const T_ &updates, const auto *u, auto combine) {
        size_t axis = z(axisOf(c.i("axis", 0), data.rank()));
        Shape want(data.shape.begin(), data.shape.begin() + static_cast<long>(axis));
        want.insert(want.end(), indices.shape.begin(), indices.shape.end());
        want.insert(want.end(), data.shape.begin() + static_cast<long>(axis) + 1, data.shape.end());
        if (updates.shape != want) fail("the updates have the wrong shape");
        int64_t outer = span(data.shape, 0, axis), inner = span(data.shape, axis + 1, data.rank()), n = data.shape[axis], each = indices.count();
        for (int64_t o = 0; o < outer; o++) for (int64_t i = 0; i < each; i++) {
            int64_t to = (o * n + within(indices.integer(i), n)) * inner, from = (o * each + i) * inner;
            for (int64_t j = 0; j < inner; j++) p[to + j] = combine(p[to + j], u[from + j]);
        }
    });
}
// Indices whose last dimension is a place in x: how many elements each covers, and where
static std::vector<int64_t> places(const Shape &x, const T_ &indices, size_t batch, int64_t &inner) {
    if (!indices.rank()) fail("the indices are a scalar");
    int64_t depth = indices.shape.back();
    if (batch >= indices.rank() || batch + z(depth) > x.size()) fail("the indices are too deep");
    for (size_t i = 0; i < batch; i++) if (x[i] != indices.shape[i]) fail("the batch sizes differ");
    Shape s = stridesOf(x);
    int64_t n = depth ? indices.count() / depth : span(indices.shape, 0, indices.rank() - 1), batches = span(x, 0, batch);
    int64_t each = batches ? n / batches : 0, whole = span(x, batch, x.size());
    inner = span(x, batch + z(depth), x.size());
    std::vector<int64_t> out;
    for (int64_t i = 0; i < n; i++) {
        int64_t at = i / each * whole;
        for (int64_t d = 0; d < depth; d++) at += s[batch + z(d)] * within(indices.integer(i * depth + d), x[batch + z(d)]);
        out.push_back(at);
    }
    return out;
}
static void gatherNd(Ctx &c) {
    const T_ &x = c.in("x"), &indices = c.in("indices");
    int64_t batch = c.i("batch_dims", 0), inner = 0;
    if (batch < 0) fail("batch_dims is negative");
    auto at = places(x.shape, indices, z(batch), inner);
    Shape shape(indices.shape.begin(), indices.shape.end() - 1);
    shape.insert(shape.end(), x.shape.begin() + batch + indices.shape.back(), x.shape.end());
    T_ out(x.type, shape);
    size_t n = z(inner) * sizeOf(x.type);
    if (n) for (size_t i = 0; i < at.size(); i++)
        memcpy(static_cast<char *>(out.raw()) + i * n, static_cast<const char *>(x.raw()) + z(at[i]) * sizeOf(x.type), n);
    c.out(out);
}
static void scatterNd(Ctx &c) {
    T_ indices = c.in("indices");
    scattering(c, "add", [&](T_ &data, auto *p, const T_ &updates, const auto *u, auto combine) {
        int64_t inner = 0;
        auto at = places(data.shape, indices, 0, inner);
        Shape want(indices.shape.begin(), indices.shape.end() - 1);
        want.insert(want.end(), data.shape.begin() + indices.shape.back(), data.shape.end());
        if (updates.shape != want) fail("the updates have the wrong shape");
        for (size_t i = 0; i < at.size(); i++) for (int64_t j = 0; j < inner; j++)
            p[at[i] + j] = combine(p[at[i] + j], u[static_cast<int64_t>(i) * inner + j]);
    });
}

static void bandPart(Ctx &c) {
    T_ x = c.take("x");
    if (x.rank() < 2) fail("the input has no matrices");
    int64_t lower = c.i("lower", -1), upper = c.i("upper", -1), h = x.dim(-2), w = x.dim(-1);
    withType(x.type, [&](auto t) {
        auto *p = x.data<decltype(t)>();
        for (int64_t i = 0; i < x.count(); i++) {
            int64_t m = i / w % h, n = i % w;
            if (!((lower < 0 || m - n <= lower) && (upper < 0 || n - m <= upper))) p[i] = {};
        }
    });
    c.out(x);
}
static void cumsum(Ctx &c) {
    T_ x = c.in("x"), in = isFloat(x.type) ? c.f32("x") : x, out(in.type, in.shape);
    size_t axis = z(axisOf(c.i("axis", 0), x.rank()));
    bool exclusive = c.b("exclusive", false), reverse = c.b("reverse", false);
    int64_t n = x.shape[axis], inner = span(x.shape, axis + 1, x.rank()), outer = span(x.shape, 0, axis);
    withType(in.type, [&](auto t) {
        using T = decltype(t);
        if constexpr (std::is_same_v<T, bool>) fail("bool values aren't supported");
        else {
            const T *p = in.data<T>();
            T *q = out.data<T>();
            for (int64_t o = 0; o < outer; o++) for (int64_t j = 0; j < inner; j++) {
                std::conditional_t<std::is_integral_v<T>, uint64_t, double> sum = 0;
                for (int64_t i = 0; i < n; i++) {
                    int64_t at = (o * n + (reverse ? n - 1 - i : i)) * inner + j;
                    if (exclusive) q[at] = static_cast<T>(sum);
                    sum += static_cast<decltype(sum)>(p[at]);
                    if (!exclusive) q[at] = static_cast<T>(sum);
                }
            }
        }
    });
    c.out(out);
}
static T_ filled(DT type, const Shape &shape, double v) {
    T_ out(type, shape);
    if (v != 0) withType(type, [&](auto t) { std::fill_n(out.data<decltype(t)>(), out.count(), convert<decltype(t)>(v)); });
    return out;
}
static void fill(Ctx &c) { c.out(filled(c.has("value") ? c.in("value").type : c.want(), c.ints("shape"), c.d("value", 0))); }
static void fillLike(Ctx &c) { c.out(filled(c.has("value") ? c.in("value").type : c.want(), c.in("ref_tensor").shape, c.d("value", 0))); }
static void oneHot(Ctx &c) {
    const T_ &indices = c.in("indices");
    int64_t depth = c.i("one_hot_vector_size", 0), axis = axisOf(c.i("axis", -1), indices.rank() + 1);
    if (depth < 0) fail("the vectors' size is negative");
    DT type = c.has("on_value") ? c.in("on_value").type : c.has("off_value") ? c.in("off_value").type : c.want();
    Shape shape = indices.shape;
    shape.insert(shape.begin() + axis, depth);
    T_ out = filled(type, shape, c.d("off_value", 0));
    int64_t inner = span(shape, z(axis) + 1, shape.size());
    withType(type, [&](auto t) {
        using T = decltype(t);
        T on = convert<T>(c.d("on_value", 1));
        for (int64_t i = 0; i < indices.count(); i++) {
            int64_t v = indices.integer(i);
            if (v < 0 || v >= depth) continue;
            out.data<T>()[(i / inner * depth + v) * inner + i % inner] = on;
        }
    });
    c.out(out);
}
static void range1d(Ctx &c) {
    const T_ &start = c.in("start");
    double a = c.d("start", 0), e = c.d("end", 0), by = c.d("step", 0), count = ceil((e - a) / by);
    if (by == 0 || !(count < 1e12)) fail("the range has no end");
    T_ out(start.type, {count > 0 ? static_cast<int64_t>(count) : 0});
    withType(start.type, [&](auto t) {
        using T = decltype(t);
        for (int64_t i = 0; i < out.count(); i++) out.data<T>()[i] = convert<T>(a + static_cast<double>(i) * by);
    });
    c.out(out);
}
static void nonZero(Ctx &c) {
    const T_ &x = c.in("x");
    std::vector<int32_t> found;
    Shape s = stridesOf(x.shape);
    int64_t rows = 0;
    for (int64_t i = 0; i < x.count(); i++) if (x.number(i) != 0) {
        rows++;
        for (size_t d = 0; d < x.rank(); d++) found.push_back(static_cast<int32_t>(i / s[d] % x.shape[d]));
    }
    c.out(T_::of<int32_t>({rows, static_cast<int64_t>(x.rank())}, found));
}

// The order of the values along an axis: calls each(line, order) with places along the line
template <class F> static void sorted(const T_ &x, size_t axis, bool ascending, F each) {
    int64_t n = x.shape[axis], inner = span(x.shape, axis + 1, x.rank()), outer = span(x.shape, 0, axis);
    withType(x.type, [&](auto t) {
        using T = decltype(t);
        const T *p = x.data<T>();
        std::vector<int32_t> order(z(n));
        for (int64_t o = 0; o < outer; o++) for (int64_t j = 0; j < inner; j++) {
            std::iota(order.begin(), order.end(), 0);
            const T *line = p + o * n * inner + j;
            // (not-a-number last, so that the order is always a valid one)
            auto less = [&](int32_t a, int32_t b) {
                T u = line[a * inner], v = line[b * inner];
                if constexpr (!std::is_integral_v<T>) if (u != u || v != v) return u == u && v != v;
                return ascending ? u < v : u > v;
            };
            std::stable_sort(order.begin(), order.end(), less);
            each(o, j, line, order);
        }
    });
}
static void argsort(Ctx &c) {
    const T_ &x = c.in("x");
    size_t axis = z(axisOf(c.i("axis", -1), x.rank()));
    T_ out(DT::I32, x.shape);
    int64_t n = x.shape[axis], inner = span(x.shape, axis + 1, x.rank());
    sorted(x, axis, c.b("ascending", false), [&](int64_t o, int64_t j, const auto *, const std::vector<int32_t> &order) {
        for (int64_t i = 0; i < n; i++) out.data<int32_t>()[(o * n + i) * inner + j] = order[z(i)];
    });
    c.out(out.cast(c.want()));
}
static void topk(Ctx &c) {
    const T_ &x = c.in("x");
    size_t axis = z(axisOf(c.i("axis", -1), x.rank()));
    int64_t n = x.shape[axis], count = c.i("k", 1), inner = span(x.shape, axis + 1, x.rank());
    if (count == -1) count = n;
    if (count < 0 || count > n) fail("k is %lld, for a size of %lld", count, n);
    Shape shape = x.shape;
    shape[axis] = count;
    T_ values(x.type, shape), indices(DT::I32, shape);
    sorted(x, axis, c.b("ascending", false), [&](int64_t o, int64_t j, const auto *line, const std::vector<int32_t> &order) {
        using T = std::remove_cv_t<std::remove_pointer_t<decltype(line)>>;
        for (int64_t i = 0; i < count; i++) {
            int64_t to = (o * count + i) * inner + j;
            indices.data<int32_t>()[to] = order[z(i)];
            values.data<T>()[to] = line[order[z(i)] * inner];
        }
    });
    c.out(values);
    if (c.b("return_indices", true)) c.out(indices.cast(c.want(1)), 1);
}

template <k::Reduce R> static void reduce(Ctx &c) {
    const T_ &x = c.in("x");
    if (!isFloat(x.type) && x.type != DT::I32) fail("%s values aren't supported", nameOf(x.type));
    c.out(k::reduce(isFloat(x.type) ? c.f32("x") : x, R, axesOf(c.ints("axes"), x.rank()), c.b("keep_dims", false)));
}
template <bool Max> static void argReduce(Ctx &c) {
    c.out(k::argReduce(c.in("x"), Max, c.i("axis", -1), c.b("keep_dims", false)).cast(c.want()));
}

// Control flow, lists and states
static void cond(Ctx &c) {
    auto out = c.block(c.b("pred", false) ? 0 : 1, {});
    if (out.size() != c.outputs()) fail("a branch has the wrong number of results");
    for (size_t i = 0; i < out.size(); i++) c.outAny(out[i], i);
}
static void whileLoop(Ctx &c) {
    auto v = c.anys("loop_vars");
    for (;;) {
        auto go = c.block(0, v);
        if (go.size() != 1 || go[0].tensor.count() != 1) fail("the condition isn't a single value");
        if (!go[0].tensor.integer(0)) break;
        v = c.block(1, v);
    }
    if (v.size() != c.outputs()) fail("the body has the wrong number of results");
    for (size_t i = 0; i < v.size(); i++) c.outAny(v[i], i);
}
static void makeList(Ctx &c) {
    int64_t n = c.i("init_length", 1);
    if (n < 0 || n > 1 << 24) fail("the list's length is out of range");
    Any a;
    a.list = std::make_shared<std::vector<T_>>(z(n));
    // Elements of a known shape start as zeros
    const Type &t = c.node.types.at(0);
    if (t.kind == Type::List && !t.inner.empty() && !t.inner[0].anyRank
        && std::all_of(t.inner[0].shape.begin(), t.inner[0].shape.end(), [](int64_t d) { return d >= 0; }) && n) {
        T_ zero(t.inner[0].dt, t.inner[0].shape);
        std::fill(a.list->begin(), a.list->end(), zero);
    }
    c.outAny(a);
}
static std::vector<T_> &list(Ctx &c) {
    auto &l = c.any("ls").list;
    if (!l) fail("'ls' isn't a list");
    return *l;
}
static void listLength(Ctx &c) { c.out(T_::scalar(static_cast<int32_t>(list(c).size()))); }
static const T_ &element(const std::vector<T_> &l, int64_t i) {
    const T_ &t = l[z(within(i, static_cast<int64_t>(l.size())))];
    if (!t) fail("element %lld of the list was never written", i);
    return t;
}
static void listRead(Ctx &c) { c.out(element(list(c), c.i("index", 0))); }
static void store(std::vector<T_> &l, int64_t i, const T_ &v) {
    if (i < 0) i += static_cast<int64_t>(l.size());
    if (i < 0 || i > 1 << 24) fail("the index is out of range");
    if (z(i) >= l.size()) l.resize(z(i) + 1);
    l[z(i)] = v;
}
static void listWrite(Ctx &c) {
    Any a;
    a.list = std::make_shared<std::vector<T_>>(list(c));
    store(*a.list, c.i("index", 0), c.in("value"));
    c.outAny(a);
}
static void listGather(Ctx &c) {
    std::vector<T_> parts;
    for (auto i : c.in("indices").integers()) {
        const T_ &t = element(list(c), i);
        Shape s = t.shape;
        s.insert(s.begin(), 1);
        parts.push_back(t.reshaped(s));
    }
    c.out(k::concat(parts, 0));
}
static void listScatter(Ctx &c) {
    Any a;
    a.list = std::make_shared<std::vector<T_>>(list(c));
    const T_ &value = c.in("value");
    auto at = c.in("indices").integers();
    if (!value.rank() || value.shape[0] != static_cast<int64_t>(at.size())) fail("the value has the wrong shape");
    for (size_t i = 0; i < at.size(); i++)
        store(*a.list, at[i], part(value, 0, static_cast<int64_t>(i), 1).reshaped(Shape(value.shape.begin() + 1, value.shape.end())));
    c.outAny(a);
}
static StateBox &state(Ctx &c) {
    auto &s = c.any("input").state;
    if (!s) fail("the input isn't a state");
    return *s;
}
static void readState(Ctx &c) { c.out(state(c).value.copy()); }
static void writeState(Ctx &c) {
    StateBox &s = state(c);
    const T_ &v = c.in("data");
    if (v.type != s.value.type || v.shape != s.value.shape) fail("the new value has the wrong type or shape");
    if (v.bytes()) memcpy(s.value.raw(), v.raw(), v.bytes());       // in place: others look at this memory
    if (c.outputs()) c.out(v);
}

// Random numbers come from the system, or repeat when there is a seed. They aren't the
// numbers that Apple's framework gives for the same seed.
template <class D> static void random(Ctx &c, D distribution) {
    int64_t seed = c.i("seed", -1);
    std::mt19937_64 g(seed < 0 ? std::random_device{}() : static_cast<uint64_t>(seed));
    T_ out(DT::F32, c.ints("shape"));
    for (int64_t i = 0; i < out.count(); i++) out.data<float>()[i] = static_cast<float>(distribution(g));
    c.out(out);
}
static void randomUniform(Ctx &c) {
    double low = c.d("low", 0), high = c.d("high", 1);
    if (!(low <= high) || !(high - low <= 3e38)) fail("the range is empty");
    random(c, [d = std::uniform_real_distribution<double>(0, 1), low, high](auto &g) mutable { return low + (high - low) * d(g); });
}
static void randomNormal(Ctx &c) {
    double mean = c.d("mean", 0), deviation = c.d("stddev", 1);
    random(c, [d = std::normal_distribution<double>(), mean, deviation](auto &g) mutable { return mean + deviation * d(g); });
}
static void randomBernoulli(Ctx &c) {
    double p = c.d("prob", 0.5);
    random(c, [d = std::uniform_real_distribution<double>(0, 1), p](auto &g) mutable { return d(g) < p ? 1. : 0.; });
}

const std::vector<OpInfo> shapeOps = {
    {"identity", "x", identity}, {"shape", "x", shape}, {"reshape", "x shape", reshape},
    {"reshape_like", "x ref_tensors begins ends end_masks", reshapeLike}, {"expand_dims", "x axes", expandDims},
    {"squeeze", "x ?axes", squeeze}, {"flatten2d", "x ?axis", flatten2d}, {"transpose", "x perm", transpose},
    {"concat", "values axis ?interleave", concat}, {"stack", "values axis", stack}, {"split", "x axis ?num_splits ?split_sizes", split},
    {"slice_by_index", "x begin end ?stride ?begin_mask ?end_mask ?squeeze_mask", sliceByIndex},
    {"slice_update", "x update begin end ?stride ?begin_mask ?end_mask ?squeeze_mask", sliceUpdate},
    {"slice_by_size", "x begin size", sliceBySize}, {"tile", "x reps", tile},
    {"pad", "x pad ?mode:constant|reflect|replicate ?constant_val", pad}, {"reverse", "x ?axes", reverse},
    {"reverse_sequence", "x lengths ?seq_axis ?batch_axis", reverseSequence}, {"depth_to_space", "x block_size", depthToSpace},
    {"space_to_depth", "x block_size", spaceToDepth}, {"pixel_shuffle", "x upscale_factor", pixelShuffle},
    {"pixel_unshuffle", "x downscale_factor", pixelUnshuffle}, {"space_to_batch", "x block_shape paddings", spaceToBatch},
    {"batch_to_space", "x block_shape crops", batchToSpace}, {"crop", "x crop_height crop_width", crop},
    {"sliding_windows", "x axis size ?stride", slidingWindows},
    // (indices are always checked, so validate_indices changes nothing)
    {"gather", "x indices ?axis ?batch_dims ?validate_indices", gather},
    {"gather_along_axis", "x indices ?axis ?validate_indices", gatherAlongAxis},
    {"gather_nd", "x indices ?batch_dims ?validate_indices", gatherNd},
    {"scatter", "data indices updates ?axis ?mode:update|add|sub|mul|div|max|min ?validate_indices", scatter},
    {"scatter_along_axis", "data indices updates ?axis ?mode:update|add|sub|mul|div|max|min ?validate_indices", scatterAlongAxis},
    {"scatter_nd", "data indices updates ?mode:update|add|sub|mul|div|max|min ?validate_indices", scatterNd},
    {"band_part", "x ?lower ?upper", bandPart}, {"cumsum", "x ?axis ?exclusive ?reverse", cumsum}, {"fill", "shape ?value", fill},
    {"fill_like", "ref_tensor ?value", fillLike}, {"one_hot", "indices one_hot_vector_size ?axis ?on_value ?off_value", oneHot},
    {"range_1d", "start end step", range1d}, {"non_zero", "x", nonZero}, {"argsort", "x ?axis ?ascending", argsort},
    {"topk", "x ?k ?axis ?ascending ?sort ?return_indices ?output_indices_dtype:int32|uint16", topk},
    {"reduce_sum", "x ?axes ?keep_dims", reduce<k::Reduce::Sum>}, {"reduce_mean", "x ?axes ?keep_dims", reduce<k::Reduce::Mean>},
    {"reduce_max", "x ?axes ?keep_dims", reduce<k::Reduce::Max>}, {"reduce_min", "x ?axes ?keep_dims", reduce<k::Reduce::Min>},
    {"reduce_prod", "x ?axes ?keep_dims", reduce<k::Reduce::Prod>}, {"reduce_l1_norm", "x ?axes ?keep_dims", reduce<k::Reduce::L1>},
    {"reduce_l2_norm", "x ?axes ?keep_dims", reduce<k::Reduce::L2>}, {"reduce_sum_square", "x ?axes ?keep_dims", reduce<k::Reduce::SumSquare>},
    {"reduce_log_sum", "x ?axes ?keep_dims", reduce<k::Reduce::LogSum>}, {"reduce_log_sum_exp", "x ?axes ?keep_dims", reduce<k::Reduce::LogSumExp>},
    {"reduce_argmax", "x ?axis ?keep_dims ?output_dtype:int32|uint16", argReduce<true>},
    {"reduce_argmin", "x ?axis ?keep_dims ?output_dtype:int32|uint16", argReduce<false>},
    {"cond", "pred", cond}, {"while_loop", "loop_vars", whileLoop},
    {"make_list", "?init_length ?dynamic_length elem_shape ?dtype", makeList}, {"list_length", "ls", listLength},
    {"list_read", "ls index", listRead}, {"list_write", "ls index value", listWrite}, {"list_gather", "ls indices", listGather},
    {"list_scatter", "ls indices value", listScatter}, {"read_state", "input", readState}, {"write_state", "input data", writeState},
    {"random_uniform", "shape ?low ?high ?seed", randomUniform}, {"random_normal", "shape ?mean ?stddev ?seed", randomNormal},
    {"random_bernoulli", "shape ?prob ?seed", randomBernoulli},
};

}  // namespace cm::mil
