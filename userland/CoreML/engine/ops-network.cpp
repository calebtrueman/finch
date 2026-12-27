// SPDX-License-Identifier: MIT OR Apache-2.0
// Neural network operations: convolutions, pooling, normalization, products, recurrent
// layers, attention, image sampling, detection and classification.
#include "ops.h"
#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <numeric>

namespace cm::mil {

using T_ = cm::Tensor;
static size_t z(int64_t i) { return static_cast<size_t>(i); }

// The window parameters of convolutions and pooling
static k::Window window(Ctx &c, const Shape &kernel, const Shape &in, const char *missingPad) {
    size_t n = kernel.size();
    k::Window w;
    w.kernel = kernel;
    w.strides = c.ints("strides", Shape(n, 1));
    w.dilations = c.ints("dilations", Shape(n, 1));
    if (w.strides.size() != n || w.dilations.size() != n) fail("the strides or dilations have the wrong length");
    for (size_t i = 0; i < n; i++) if (w.strides[i] < 1 || w.dilations[i] < 1 || w.kernel[i] < 1) fail("a window has a bad size");
    std::string type = c.s("pad_type", missingPad);
    w.pads.assign(2 * n, 0);
    if (type == "custom") w.pads = c.ints("pad", w.pads);
    else if (type != "valid") k::samePads(in, w, type == "same_lower");
    return w;
}
static Shape spatial(const T_ &x) {
    if (x.rank() < 3 || x.rank() > 5) fail("inputs of rank %zu aren't supported", x.rank());
    return Shape(x.shape.begin() + 2, x.shape.end());
}

static void conv(Ctx &c) {
    T_ x = c.f32("x"), w = c.f32("weight");
    if (w.rank() != x.rank()) fail("the weight has the wrong rank");
    c.out(k::conv(x, w, c.optF32("bias"), window(c, spatial(w), spatial(x), "valid"), c.i("groups", 1)));
}
static void convTranspose(Ctx &c) {
    T_ x = c.f32("x"), w = c.f32("weight");
    if (w.rank() != x.rank()) fail("the weight has the wrong rank");
    Shape in = spatial(x), out(in.size());
    k::Window win = window(c, spatial(w), in, "valid");
    if (win.pads.size() != 2 * in.size()) fail("the padding has the wrong length");
    std::string type = c.s("pad_type", "valid");
    Shape asked = c.ints("output_shape");
    if (!asked.empty() && asked.size() != x.rank()) fail("the output's shape has the wrong length");
    for (size_t i = 0; i < in.size(); i++) {
        int64_t natural = (in[i] - 1) * win.strides[i] + (win.kernel[i] - 1) * win.dilations[i] + 1;
        out[i] = asked.empty() ? (type == "same" || type == "same_lower" ? in[i] * win.strides[i] : natural - (type == "custom" ? win.pads[2 * i] + win.pads[2 * i + 1] : 0))
                               : asked[i + 2];
        if (out[i] < 0) fail("the padding is larger than the output");
        if (type == "same" || type == "same_lower") {
            int64_t total = std::max<int64_t>(0, natural - out[i]);
            win.pads[2 * i] = type == "same" ? total / 2 : total - total / 2;
            win.pads[2 * i + 1] = 0;
        }
    }
    c.out(k::convTranspose(x, w, c.optF32("bias"), win, c.i("groups", 1), out));
}

template <k::Pool Kind> static void pool(Ctx &c) {
    T_ x = c.f32("x");
    Shape in = spatial(x), kernel = c.ints("kernel_sizes"), out(in.size());
    if (kernel.size() != in.size()) fail("the kernel has the wrong length");
    k::Window w = window(c, kernel, in, "valid");
    bool up = c.b("ceil_mode", false);
    if (w.pads.size() != 2 * in.size()) fail("the padding has the wrong length");
    for (size_t i = 0; i < in.size(); i++) {
        int64_t pads = w.pads[2 * i] + w.pads[2 * i + 1], room = in[i] + pads - kernel[i];
        if (room < 0) fail("the kernel is larger than the input");
        out[i] = (up ? room + w.strides[i] - 1 : room) / w.strides[i] + 1;
        if (up && pads > 0 && (out[i] - 1) * w.strides[i] >= in[i] + w.pads[2 * i]) out[i]--;
    }
    c.out(k::pool(x, Kind, w, out, c.b("exclude_padding_from_average", false)));
}

// y = x * scale + offset, with a value of each for every channel
static T_ perChannel(const T_ &v, const T_ &x) {
    if (v.count() != x.shape[1]) fail("a parameter doesn't have a value for each channel");
    Shape s(x.rank(), 1);
    s[1] = v.count();
    return v.reshaped(s);
}
static T_ scaled(T_ y, const T_ &gamma, const T_ &beta) {
    if (gamma) y = k::zip<float, float>(y, gamma, [](float v, float g) { return v * g; });
    if (beta) y = k::zip<float, float>(y, beta, [](float v, float b) { return v + b; });
    return y;
}
static void batchNorm(Ctx &c) {
    T_ x = c.f32("x"), mean = c.f32("mean"), variance = c.f32("variance"), gamma = c.optF32("gamma"), beta = c.optF32("beta");
    if (x.rank() < 2) fail("the input has no channels");
    auto e = static_cast<float>(c.d("epsilon", 1e-5));
    int64_t n = mean.count();
    if (variance.count() != n || (gamma && gamma.count() != n) || (beta && beta.count() != n)) fail("the parameters differ in length");
    // One factor and offset a channel
    T_ factor(DT::F32, {n}), offset(DT::F32, {n});
    for (int64_t i = 0; i < n; i++) {
        float f = (gamma ? gamma.data<float>()[i] : 1) / sqrtf(variance.data<float>()[i] + e);
        factor.data<float>()[i] = f;
        offset.data<float>()[i] = (beta ? beta.data<float>()[i] : 0) - mean.data<float>()[i] * f;
    }
    c.out(scaled(x, perChannel(factor, x), perChannel(offset, x)));
}
// Mean 0 and variance 1 over the trailing elements, count at a time
static T_ standardized(const T_ &x, int64_t count, float e) {
    T_ y(DT::F32, x.shape);
    if (!count) return y;
    parallel(x.count() / count, static_cast<double>(count) * 2, [&](int64_t s, int64_t end) {
        for (int64_t i = s; i < end; i++) {
            const float *p = x.data<float>() + i * count;
            float *q = y.data<float>() + i * count;
            double sum = 0, squares = 0;
            for (int64_t j = 0; j < count; j++) sum += p[j];
            double mean = sum / static_cast<double>(count);
            for (int64_t j = 0; j < count; j++) squares += (p[j] - mean) * (p[j] - mean);
            double by = 1 / sqrt(squares / static_cast<double>(count) + static_cast<double>(e));
            for (int64_t j = 0; j < count; j++) q[j] = static_cast<float>((p[j] - mean) * by);
        }
    });
    return y;
}
static void instanceNorm(Ctx &c) {
    T_ x = c.f32("x"), gamma = c.optF32("gamma"), beta = c.optF32("beta");
    if (x.rank() < 3) fail("the input has no instances");
    T_ y = standardized(x, countOf(Shape(x.shape.begin() + 2, x.shape.end())), static_cast<float>(c.d("epsilon", 1e-5)));
    c.out(scaled(y, gamma ? perChannel(gamma, x) : gamma, beta ? perChannel(beta, x) : beta));
}
static void layerNorm(Ctx &c) {
    T_ x = c.f32("x"), gamma = c.optF32("gamma"), beta = c.optF32("beta");
    std::vector<int64_t> all(x.rank());
    std::iota(all.begin(), all.end(), 0);
    auto axes = axesOf(c.ints("axes", all), x.rank());
    // The axes moved last
    std::vector<int64_t> perm, back(x.rank());
    Shape over;
    for (auto i : all) if (!std::binary_search(axes.begin(), axes.end(), i)) perm.push_back(i);
    for (auto a : axes) {
        perm.push_back(a);
        over.push_back(x.shape[z(a)]);
    }
    bool moved = perm != all;
    for (size_t i = 0; i < perm.size(); i++) back[z(perm[i])] = static_cast<int64_t>(i);
    if ((gamma && gamma.shape != over) || (beta && beta.shape != over)) fail("gamma or beta has the wrong shape");
    T_ y = standardized(moved ? k::transpose(x, perm) : x, countOf(over), static_cast<float>(c.d("epsilon", 1e-5)));
    y = scaled(y, gamma, beta);
    c.out(moved ? k::transpose(y, back) : y);
}
static void l2Norm(Ctx &c) {
    T_ x = c.f32("x"), y(DT::F32, x.shape);
    if (x.rank() < 3) fail("inputs of rank %zu aren't supported", x.rank());
    int64_t count = countOf(Shape(x.shape.end() - 3, x.shape.end()));
    double e = c.d("epsilon", 1e-6);
    for (int64_t i = 0; count && i < x.count(); i += count) {
        double sum = 0;
        for (int64_t j = 0; j < count; j++) sum += static_cast<double>(x.data<float>()[i + j]) * x.data<float>()[i + j];
        double by = 1 / sqrt(sum + e);
        for (int64_t j = 0; j < count; j++) y.data<float>()[i + j] = static_cast<float>(x.data<float>()[i + j] * by);
    }
    c.out(y);
}
static void localResponseNorm(Ctx &c) {
    int64_t size = c.i("size", 1);
    if (size < 1 || size > INT32_MAX) fail("the size is out of range");
    c.out(k::lrn(c.f32("x"), size, static_cast<float>(c.d("alpha", 1e-4)), static_cast<float>(c.d("beta", 0.75)), static_cast<float>(c.d("k", 1))));
}

static T_ integerProduct(const T_ &x, const T_ &y, bool tx, bool ty) {
    // (rare: exact through doubles, whose sums hold every int32 product of this size)
    if (x.type != DT::I32 || y.type != DT::I32) fail("%s and %s inputs aren't supported", nameOf(x.type), nameOf(y.type));
    auto turn = [](const T_ &t, bool flip, bool left) {
        T_ m = t.rank() == 1 ? t.reshaped(left ? Shape{1, t.shape[0]} : Shape{t.shape[0], 1}) : t;
        if (!flip || t.rank() < 2) return m;
        std::vector<int64_t> perm(m.rank());
        std::iota(perm.begin(), perm.end(), 0);
        std::swap(perm[perm.size() - 1], perm[perm.size() - 2]);
        return k::transpose(m, perm);
    };
    T_ a = turn(x, tx, true), b = turn(y, ty, false);
    int64_t m = a.dim(-2), n = b.dim(-1), inner = a.dim(-1);
    if (b.dim(-2) != inner) fail("the shapes don't fit together");
    Shape batch = k::broadcastShape(Shape(a.shape.begin(), a.shape.end() - 2), Shape(b.shape.begin(), b.shape.end() - 2));
    auto wide = [&](const T_ &t) {
        Shape s = batch;
        s.insert(s.end(), t.shape.end() - 2, t.shape.end());
        return k::broadcastTo(t, s);
    };
    a = wide(a);
    b = wide(b);
    Shape s = batch;
    if (x.rank() > 1) s.push_back(m);
    if (y.rank() > 1) s.push_back(n);
    T_ out(DT::I32, s);
    for (int64_t i = 0; i < out.count(); i++) {
        int64_t at = i / (m * n), r = i / n % m, col = i % n;
        uint32_t sum = 0;
        for (int64_t j = 0; j < inner; j++)
            sum += static_cast<uint32_t>(a.data<int32_t>()[(at * m + r) * inner + j]) * static_cast<uint32_t>(b.data<int32_t>()[(at * inner + j) * n + col]);
        out.data<int32_t>()[i] = static_cast<int32_t>(sum);
    }
    return out;
}
static void matmul(Ctx &c) {
    bool tx = c.b("transpose_x", false), ty = c.b("transpose_y", false);
    if (isInt(c.in("x").type)) return c.out(integerProduct(c.in("x"), c.in("y"), tx, ty));
    c.out(k::matmul(c.f32("x"), c.f32("y"), tx, ty));
}
static void linear(Ctx &c) {
    if (c.f32("weight").rank() != 2) fail("the weight isn't a matrix");
    T_ y = k::matmul(c.f32("x"), c.f32("weight"), false, true), bias = c.optF32("bias");
    if (bias && bias.count() != 1 && bias.count() != y.dim(-1)) fail("the bias has the wrong size");
    c.out(bias ? scaled(y, {}, bias.reshaped({bias.count()})) : y);
}
static void einsum(Ctx &c) {
    std::string e = c.s("equation", "");
    e.erase(std::remove(e.begin(), e.end(), ' '), e.end());
    size_t comma = e.find(','), arrow = e.find("->");
    auto v = c.tensors("values");
    if (v.size() != 2 || comma == std::string::npos || arrow == std::string::npos || arrow < comma || e.find('.') != std::string::npos
        || e.find(',', comma + 1) != std::string::npos) fail("the equation '%s' isn't supported", e.c_str());
    std::string in[2] = {e.substr(0, comma), e.substr(comma + 1, arrow - comma - 1)}, out = e.substr(arrow + 2);
    std::map<char, int64_t> sizes;
    T_ t[2];
    for (size_t i = 0; i < 2; i++) {
        t[i] = v[i].cast(DT::F32);
        if (t[i].rank() != in[i].size()) fail("the equation '%s' doesn't match its inputs", e.c_str());
        for (size_t d = 0; d < in[i].size(); d++) {
            if (in[i].find(in[i][d], d + 1) != std::string::npos) fail("the equation '%s' isn't supported", e.c_str());
            int64_t &n = sizes.emplace(in[i][d], t[i].shape[d]).first->second;
            if (n == 1) n = t[i].shape[d];
            else if (t[i].shape[d] != n && t[i].shape[d] != 1) fail("the equation's sizes differ");
        }
    }
    for (size_t d = 0; d < out.size(); d++)
        if (!sizes.count(out[d]) || out.find(out[d], d + 1) != std::string::npos) fail("the equation '%s' isn't supported", e.c_str());
    // As a batched matrix product: [shared and kept, left only, summed] by [shared and kept, summed, right only]
    std::string batch, left, right, summed;
    for (auto &[l, n] : sizes) {
        bool a = in[0].find(l) != std::string::npos, b = in[1].find(l) != std::string::npos, o = out.find(l) != std::string::npos;
        (a && b ? (o ? batch : summed) : a ? left : right) += l;
    }
    auto arranged = [&](size_t i, const std::string &order) {
        // (labels of only one input that aren't in the result are summed first)
        std::string l = in[i];
        T_ x = t[i];
        for (size_t d = l.size(); d-- > 0;) if ((l[d] == '\0' || (left + right).find(l[d]) != std::string::npos) && out.find(l[d]) == std::string::npos) {
            x = k::reduce(x, k::Reduce::Sum, {static_cast<int64_t>(d)}, false);
            l.erase(d, 1);
        }
        std::vector<int64_t> perm;
        Shape wide;
        for (char ch : order) if (l.find(ch) != std::string::npos) {
            perm.push_back(static_cast<int64_t>(l.find(ch)));
            wide.push_back(sizes[ch]);
        }
        return k::broadcastTo(k::transpose(x, perm), wide);
    };
    T_ a = arranged(0, batch + left + summed), b = arranged(1, batch + summed + right);
    auto size = [&](const std::string &labels, bool kept) {
        int64_t n = 1;
        for (char ch : labels) if (!kept || out.find(ch) != std::string::npos) n *= sizes[ch];
        return n;
    };
    int64_t nb = size(batch, false), nl = size(left, true), nr = size(right, true), ns = size(summed, false);
    T_ y = k::matmul(a.reshaped({nb, nl, ns}), b.reshaped({nb, ns, nr}), false, false);
    std::string have;
    for (char ch : batch + left + right) if (out.find(ch) != std::string::npos) have += ch;
    Shape shape;
    for (char ch : have) shape.push_back(sizes[ch]);
    std::vector<int64_t> perm;
    for (char ch : out) perm.push_back(static_cast<int64_t>(have.find(ch)));
    c.out(k::transpose(y.reshaped(shape), perm));
}
static void attention(Ctx &c) {
    T_ q = c.f32("query"), key = c.f32("key"), v = c.f32("value");
    if (q.rank() < 2) fail("the query's rank is too low");
    float by = 1 / sqrtf(static_cast<float>(q.dim(-1)));
    T_ weights = k::map<float>(k::matmul(q, key, false, true), 1, [by](float x) { return x * by; });
    if (c.has("attn_mask")) {
        const T_ &mask = c.in("attn_mask");
        if (mask.type == DT::Bool) {
            T_ m = k::map<bool>(mask, 1, [](bool b) { return b; });
            T_ add(DT::F32, mask.shape);
            for (int64_t i = 0; i < mask.count(); i++) add.data<float>()[i] = m.data<bool>()[i] ? 0 : -INFINITY;
            weights = scaled(weights, {}, add);
        } else weights = scaled(weights, {}, c.f32("attn_mask"));
    }
    c.out(k::matmul(k::softmax(weights, {-1}), v, false, false));
}

// Recurrent layers
static k::Recurrent layer(Ctx &c, const std::string &back) {
    k::Recurrent r;
    r.wx = c.f32(("weight_ih" + back).c_str());
    r.wh = c.f32(("weight_hh" + back).c_str());
    r.bias = c.optF32(("bias" + back).c_str());
    return r;
}
// The results asked for. A layer that only runs in reverse gives them in the order that it
// worked them out in, the last step's first (measured).
static T_ lastOnly(Ctx &c, const T_ &every, bool reverse) {
    Shape begin(3), size = every.shape;
    if (!size[0]) fail("the sequence is empty");
    if (c.b("output_sequence", false)) {
        if (!reverse || c.s("direction", "") == "bidirectional") return every;
        begin[0] = size[0] - 1;
        return k::slice(every, begin, {-1, 1, 1}, size);
    }
    begin[0] = reverse ? 0 : size[0] - 1;
    size[0] = 1;
    return k::slice(every, begin, Shape(3, 1), size);
}
static void lstm(Ctx &c) {
    T_ x = c.f32("x"), h = c.f32("initial_h"), cell = c.f32("initial_c");
    std::string direction = c.s("direction", "forward");
    std::vector<T_> every, hs, cs;
    size_t count = direction == "bidirectional" ? 2 : 1;
    if (h.rank() != 2 || cell.shape != h.shape || h.shape[1] % static_cast<int64_t>(count)) fail("the initial state has the wrong shape");
    int64_t n = h.shape[1] / static_cast<int64_t>(count);
    for (size_t i = 0; i < count; i++) {
        k::Recurrent r = layer(c, i ? "_back" : "");
        r.peephole = c.optF32(i ? "peephole_back" : "peephole");
        r.gate = c.s("recurrent_activation", "sigmoid");
        r.cell = c.s("cell_activation", "tanh");
        r.output = c.s("activation", "tanh");
        r.clip = static_cast<float>(c.d("clip", INFINITY));
        if (!(r.clip > 0)) fail("the clip isn't positive");
        r.reverse = i || direction == "reverse";
        Shape begin{0, static_cast<int64_t>(i) * n}, one{1, 1}, size{h.shape[0], n};
        T_ hi = k::slice(h, begin, one, size), ci = k::slice(cell, begin, one, size), all;
        k::lstm(x, r, hi, ci, all);
        every.push_back(lastOnly(c, all, r.reverse));
        hs.push_back(hi);
        cs.push_back(ci);
    }
    c.out(k::concat(every, 2), 0);
    c.out(k::concat(hs, 1), 1);
    c.out(k::concat(cs, 1), 2);
}
static void gru(Ctx &c) {
    k::Recurrent r = layer(c, "");
    r.gate = c.s("recurrent_activation", "sigmoid");
    r.output = c.s("activation", "tanh");
    r.reverse = c.s("direction", "forward") == "reverse";
    r.inputBias = c.optF32("input_bias");
    r.after = c.b("reset_after", false);
    // Apple's CPU has a fast path, for the usual activations, that always resets after the
    // product (without the bias): it takes it but for a whole sequence in Float32
    bool usual = r.gate == "sigmoid" && r.output == "tanh";
    if (!r.after && usual && (c.in("x").type == DT::F16 || !c.b("output_sequence", false))) {
        r.after = true;
        std::swap(r.inputBias, r.bias);
    }
    T_ h = c.f32("initial_h"), every;
    k::gru(c.f32("x"), r, h, every);
    c.out(lastOnly(c, every, r.reverse), 0);
    c.out(h, 1);
}
static void rnn(Ctx &c) {
    k::Recurrent r = layer(c, "");
    r.output = c.s("activation", "tanh");
    r.reverse = c.s("direction", "forward") == "reverse";
    T_ h = c.f32("initial_h"), every;
    k::rnn(c.f32("x"), r, h, every);
    c.out(lastOnly(c, every, r.reverse), 0);
    c.out(h, 1);
}

// Images
static int64_t target(double v) {
    if (!(v >= 1 && v <= 1 << 24)) fail("the new size is out of range");
    return static_cast<int64_t>(v);
}
static void upsampleNearest(Ctx &c) {
    T_ x = c.f32("x");
    int64_t h = x.dim(-2), w = x.dim(-1);
    c.out(k::resize(x, k::nearest(h, target(static_cast<double>(h) * c.d("scale_factor_height", 1))),
                    k::nearest(w, target(static_cast<double>(w) * c.d("scale_factor_width", 1)))));
}
static void resizeNearest(Ctx &c) {
    T_ x = c.f32("x");
    c.out(k::resize(x, k::nearest(x.dim(-2), c.i("target_size_height", 1)), k::nearest(x.dim(-1), c.i("target_size_width", 1))));
}
static void upsampleBilinear(Ctx &c) {
    T_ x = c.f32("x");
    bool corners = c.b("align_corners", true), half = c.b("half_pixel_centers", !corners);
    if (corners && half) fail("corners and pixel centres can't both be aligned");
    const char *mode = corners ? "STRICT_ALIGN_CORNERS" : half ? "UNALIGN_CORNERS" : "DEFAULT";
    int64_t h = x.dim(-2), w = x.dim(-1);
    c.out(k::resize(x, k::line(mode, h, target(static_cast<double>(h) * c.d("scale_factor_height", 1))),
                    k::line(mode, w, target(static_cast<double>(w) * c.d("scale_factor_width", 1)))));
}
static void resizeBilinear(Ctx &c) {
    T_ x = c.f32("x");
    std::string mode = c.s("sampling_mode", "DEFAULT");
    c.out(k::resize(x, k::line(mode, x.dim(-2), c.i("target_size_height", 1)), k::line(mode, x.dim(-1), c.i("target_size_width", 1))));
}
static void resize(Ctx &c) {
    T_ x = c.f32("x");
    auto shape = c.ints("shape");
    int64_t dims = c.i("resized_dims", 0);
    size_t n = shape.size();
    if (dims != 2 || n < 2 || n > x.rank()) fail("only the last two dimensions can be resized");
    std::string mode = c.s("sampling_mode", "DEFAULT");
    bool near = c.s("interpolation_mode", "LINEAR") == "NEAREST_NEIGHBOR";
    if (near && mode != "DEFAULT") fail("the sampling mode '%s' isn't supported for the nearest neighbour", mode.c_str());
    int64_t h = shape[n - 2] ? shape[n - 2] : x.dim(-2), w = shape[n - 1] ? shape[n - 1] : x.dim(-1);
    auto line = [&](int64_t in, int64_t out) { return near ? k::nearest(in, out) : k::line(mode, in, out); };
    T_ y = k::resize(x, line(x.dim(-2), h), line(x.dim(-1), w));
    c.out(isInt(c.in("x").type) ? y.cast(c.in("x").type) : y);
}
static void cropResize(Ctx &c) {
    T_ x = c.f32("x");
    if (x.rank() != 4) fail("the input isn't of rank 4");
    bool newer = c.has("boxes");
    T_ boxes = c.f32(newer ? "boxes" : "roi"), which = c.opt("box_indices");
    int64_t oh = c.i("target_height", 1), ow = c.i("target_width", 1), n, each;
    std::string order = c.s("box_coordinate_mode", "CORNERS_HEIGHT_FIRST"), mode = c.s("sampling_mode", "DEFAULT");
    if (newer) {
        if (boxes.rank() != 2 || boxes.shape[1] != 4) fail("the boxes have the wrong shape");
        n = boxes.shape[0];
        each = 4;
        if (which && which.count() != n) fail("there isn't an index for every box");
    } else {
        if (boxes.rank() != 5 || boxes.shape[1] != 1 || (boxes.shape[2] != 4 && boxes.shape[2] != 5) || boxes.count() != boxes.shape[0] * boxes.shape[2])
            fail("the boxes have the wrong shape");
        n = boxes.shape[0];
        each = boxes.shape[2];
    }
    bool all = !newer && each == 4;
    int64_t d = x.shape[1], h = x.shape[2], w = x.shape[3], images = all ? x.shape[0] : 1;
    if (oh < 1 || ow < 1) fail("the new size is out of range");
    double scale = c.d("spatial_scale", 1);
    bool normal = c.b("normalized_coordinates", false);
    auto fill = static_cast<float>(c.d("pad_value", 0));
    T_ out(DT::F32, newer ? Shape{n, d, oh, ow} : Shape{n, images, d, oh, ow});
    float *q = out.data<float>();
    for (int64_t b = 0; b < n; b++) {
        const float *p = boxes.data<float>() + b * each + (each - 4);
        double v[4] = {p[0] * scale, p[1] * scale, p[2] * scale, p[3] * scale};
        bool heightFirst = order == "CORNERS_HEIGHT_FIRST" || order == "CENTER_SIZE_HEIGHT_FIRST";
        if (!heightFirst) {
            std::swap(v[0], v[1]);
            std::swap(v[2], v[3]);
        }
        if (normal) {
            v[0] *= static_cast<double>(h - 1);
            v[2] *= static_cast<double>(h - 1);
            v[1] *= static_cast<double>(w - 1);
            v[3] *= static_cast<double>(w - 1);
        }
        if (order.compare(0, 6, "CENTER") == 0) for (int i = 0; i < 2; i++) {
            double centre = v[i], size = v[i + 2];
            v[i] = centre - size / 2;
            v[i + 2] = centre + size / 2;
        }
        k::Line rows = k::lineWithin(mode, h, oh, v[0], v[2], true), columns = k::lineWithin(mode, w, ow, v[1], v[3], true);
        int64_t first = all ? 0 : each == 5 ? convert<int64_t>(p[-1]) : which ? which.integer(b) : newer ? b : 0;
        for (int64_t i = 0; i < images; i++) {
            int64_t from = first + i;
            if (from < 0 || from >= x.shape[0]) fail("a box is for image %lld, which doesn't exist", from);
            T_ one = k::slice(x, {from, 0, 0, 0}, Shape(4, 1), {1, d, h, w});
            k::Line r = rows, s = columns;
            for (auto &a : r.a) a = std::max(a, 0);
            for (auto &a : s.a) a = std::max(a, 0);
            T_ y = k::resize(one, r, s);
            memcpy(q, y.raw(), y.bytes());
            for (int64_t e = 0; e < y.count(); e++)
                if (rows.a[z(e / ow % oh)] < 0 || columns.a[z(e % ow)] < 0) q[e] = fill;
            q += y.count();
        }
    }
    c.out(out);
}

// Values at places given in pixels, outside of the image as the padding mode has it
struct Sampler { std::string padding; float value; bool near; };
static double inside(double v, double n, const std::string &padding) {
    if (v != v) return 0;
    if (padding == "border") return std::clamp(v, 0.0, n - 1);
    if (padding == "reflection") {
        if (n == 1) return 0;
        double p = 2 * (n - 1);
        v = fmod(fabs(v), p);
        return v > n - 1 ? p - v : v;
    }
    if (padding == "symmetric") {
        double p = 2 * n;
        v = fmod(fabs(v + 0.5), p);
        v = (v > n ? p - v : v) - 0.5;
        return std::clamp(v, 0.0, n - 1);
    }
    return v;
}
static void sample(const float *p, int64_t d, int64_t h, int64_t w, double y, double x, const Sampler &s, float *q, int64_t step) {
    if (s.near) {
        y = round(y);
        x = round(x);
    }
    y = inside(y, static_cast<double>(h), s.padding);
    x = inside(x, static_cast<double>(w), s.padding);
    // (positions far away are all the same: outside)
    y = std::clamp(y, -4.0, static_cast<double>(h) + 4);
    x = std::clamp(x, -4.0, static_cast<double>(w) + 4);
    double fy = floor(y), fx = floor(x);
    auto ty = static_cast<float>(y - fy), tx = static_cast<float>(x - fx);
    auto iy = static_cast<int64_t>(fy), ix = static_cast<int64_t>(fx);
    for (int64_t i = 0; i < d; i++, p += h * w) {
        auto at = [&](int64_t r, int64_t col) { return r < 0 || r >= h || col < 0 || col >= w ? s.value : p[r * w + col]; };
        float v = at(iy, ix) * (1 - tx) * (1 - ty);
        if (tx > 0) v += at(iy, ix + 1) * tx * (1 - ty);
        if (ty > 0) v += at(iy + 1, ix) * (1 - tx) * ty;
        if (tx > 0 && ty > 0) v += at(iy + 1, ix + 1) * tx * ty;
        q[i * step] = v;
    }
}
static double pixels(double v, int64_t n, const std::string &mode, bool corners) {
    auto size = static_cast<double>(n);
    if (mode == "unnormalized") return v;
    if (mode == "normalized_zero_to_one") v = v * 2 - 1;
    return corners ? (v + 1) / 2 * (size - 1) : ((v + 1) * size - 1) / 2;
}
static void resample(Ctx &c) {
    T_ x = c.f32("x"), at = c.f32("coordinates");
    if (x.rank() != 4 || at.rank() != 4 || at.shape[3] != 2 || at.shape[0] != x.shape[0]) fail("the coordinates have the wrong shape");
    int64_t n = x.shape[0], d = x.shape[1], h = x.shape[2], w = x.shape[3], oh = at.shape[1], ow = at.shape[2];
    Sampler s{c.s("padding_mode", ""), static_cast<float>(c.d("padding_value", 0)), c.s("sampling_mode", "") == "nearest"};
    std::string mode = c.s("coordinates_mode", "");
    bool corners = c.b("align_corners", false);
    if (!h || !w) fail("the image is empty");
    T_ out(DT::F32, {n, d, oh, ow});
    parallel(n * oh, static_cast<double>(ow * d * 8), [&](int64_t a, int64_t e) {
        for (int64_t r = a; r < e; r++) for (int64_t i = 0; i < ow; i++) {
            int64_t b = r / oh;
            const float *p = at.data<float>() + (r * ow + i) * 2;
            sample(x.data<float>() + b * d * h * w, d, h, w, pixels(p[1], h, mode, corners), pixels(p[0], w, mode, corners), s,
                   out.data<float>() + (b * d * oh + r % oh) * ow + i, oh * ow);
        }
    });
    c.out(out);
}
static void affine(Ctx &c) {
    T_ x = c.f32("x"), m = c.f32("transform_matrix");
    if (x.rank() != 4 || m.rank() != 2 || m.shape[1] != 6 || (m.shape[0] != 1 && m.shape[0] != x.shape[0])) fail("the matrix has the wrong shape");
    if (!c.b("align_corners", true) || c.d("padding_value", 0) != 0) fail("this padding or alignment isn't supported");
    int64_t n = x.shape[0], d = x.shape[1], h = x.shape[2], w = x.shape[3];
    auto oh = target(c.d("output_height", 0)), ow = target(c.d("output_width", 0));
    if (!h || !w) fail("the image is empty");
    T_ out(DT::F32, {n, d, oh, ow});
    Sampler s{"constant", 0, false};
    auto place = [](int64_t i, int64_t size) { return size > 1 ? 2 * static_cast<double>(i) / static_cast<double>(size - 1) - 1 : 0; };
    parallel(n * oh, static_cast<double>(ow * d * 8), [&](int64_t a, int64_t e) {
        for (int64_t r = a; r < e; r++) for (int64_t i = 0; i < ow; i++) {
            int64_t b = r / oh;
            const float *t = m.data<float>() + (m.shape[0] == 1 ? 0 : b * 6);
            double u = place(i, ow), v = place(r % oh, oh);
            sample(x.data<float>() + b * d * h * w, d, h, w, pixels(t[3] * u + t[4] * v + t[5], h, "", true),
                   pixels(t[0] * u + t[1] * v + t[2], w, "", true), s, out.data<float>() + (b * d * oh + r % oh) * ow + i, oh * ow);
        }
    });
    c.out(out);
}

static void suppress(Ctx &c) {
    // Older: [n, boxes, 4] with a score threshold and a count; newer: [n, 4, boxes]
    bool newer = c.outputs() == 3;
    T_ boxes = c.f32("boxes"), scores = c.f32("scores");
    if (boxes.rank() != 3 || scores.rank() != 3) fail("the inputs aren't of rank 3");
    if (!newer && !c.has("score_threshold")) fail("there is no score threshold");
    if (newer) {
        boxes = k::transpose(boxes, {0, 2, 1});
        scores = k::transpose(scores, {0, 2, 1});
    }
    int64_t n = boxes.shape[0], count = boxes.shape[1], kinds = scores.shape[2], most = c.i("max_boxes", 0);
    if (boxes.shape[2] != 4 || scores.shape[0] != n || scores.shape[1] != count || most < 0) fail("the shapes don't fit together");
    T_ outBoxes(DT::F32, {n, most, 4}), outScores(DT::F32, {n, most, kinds}), indices(DT::I32, {n, most}), counts(DT::I32, {n});
    auto least = static_cast<float>(c.d("score_threshold", -INFINITY));
    for (int64_t i = 0; i < n; i++) {
        const float *b = boxes.data<float>() + i * count * 4, *s = scores.data<float>() + i * count * kinds;
        auto kept = k::suppress(b, s, count, kinds, static_cast<float>(c.d("iou_threshold", 0)), least, most, c.b("per_class_suppression", false));
        counts.data<int32_t>()[i] = static_cast<int32_t>(kept.size());
        for (int64_t j = 0; j < most; j++) {
            bool real = z(j) < kept.size();
            int32_t at = real ? kept[z(j)] : -1;
            indices.data<int32_t>()[i * most + j] = at;
            float *q = outBoxes.data<float>() + (i * most + j) * 4, *t = outScores.data<float>() + (i * most + j) * kinds;
            for (int64_t e = 0; e < 4; e++) q[e] = real ? b[at * 4 + e] : 0;
            for (int64_t e = 0; e < kinds; e++) t[e] = real ? s[at * kinds + e] : 0;
        }
    }
    if (newer) {
        outBoxes = k::transpose(outBoxes, {0, 2, 1});
        outScores = k::transpose(outScores, {0, 2, 1});
    }
    c.out(outBoxes, 0);
    c.out(outScores, 1);
    c.out(indices.cast(c.want(2)), 2);
    if (!newer) c.out(counts, 3);
}

static void classify(Ctx &c) {
    T_ p = c.in("probabilities"), classes;
    Any list = c.any("classes");
    if (list.list) {
        std::vector<std::string> names;
        std::vector<int64_t> numbers;
        for (auto &t : *list.list) {
            if (t.type == DT::Str) names.insert(names.end(), t.strs().begin(), t.strs().end());
            else numbers.push_back(t.integer(0));
        }
        if (!names.empty() && !numbers.empty()) fail("the classes are of two types");
        classes = numbers.empty() ? T_::strings({static_cast<int64_t>(names.size())}, names)
                                  : T_::of<int64_t>({static_cast<int64_t>(numbers.size())}, numbers);
    } else classes = list.tensor.type == DT::Str ? list.tensor : list.tensor.cast(DT::I64);
    if (p.count() != classes.count() || !p.count()) fail("%lld probabilities were given for %lld classes", p.count(), classes.count());
    int64_t best = 0;
    for (int64_t i = 1; i < p.count(); i++) if (p.number(i) > p.number(best)) best = i;
    if (classes.type == DT::Str) c.out(T_::strings({}, {classes.strs()[z(best)]}));
    else c.out(T_::scalar(classes.data<int64_t>()[best]).cast(c.want()));
    Any dict;
    dict.dict = std::make_shared<Dict>(Dict{classes, p});
    c.outAny(dict, 1);
}

#define MODES "DEFAULT|STRICT_ALIGN_CORNERS|ALIGN_CORNERS|OFFSET_CORNERS|UNALIGN_CORNERS"
#define PADS "?pad_type:valid|same|same_lower|custom ?pad"
#define ACTIVATIONS "hard_sigmoid|linear|relu|scaled_tanh|sigmoid|tanh"
const std::vector<OpInfo> networkOps = {
    {"conv", "x weight ?bias ?strides " PADS " ?dilations ?groups", conv},
    {"conv_transpose", "x weight ?bias ?strides " PADS " ?dilations ?groups ?output_shape", convTranspose},
    {"max_pool", "x kernel_sizes ?strides " PADS " ?ceil_mode", pool<k::Pool::Max>},
    {"avg_pool", "x kernel_sizes ?strides " PADS " ?ceil_mode ?exclude_padding_from_average", pool<k::Pool::Average>},
    {"l2_pool", "x kernel_sizes ?strides " PADS " ?ceil_mode", pool<k::Pool::L2>},
    {"batch_norm", "x mean variance ?gamma ?beta ?epsilon", batchNorm}, {"instance_norm", "x ?gamma ?beta ?epsilon", instanceNorm},
    {"layer_norm", "x ?axes ?gamma ?beta ?epsilon", layerNorm}, {"l2_norm", "x ?epsilon", l2Norm},
    {"local_response_norm", "x size ?alpha ?beta ?k", localResponseNorm},
    {"linear", "x weight ?bias", linear}, {"matmul", "x y ?transpose_x ?transpose_y", matmul}, {"einsum", "values equation", einsum},
    {"scaled_dot_product_attention", "query key value ?attn_mask", attention},
    {"lstm", "x initial_h initial_c weight_ih weight_hh ?bias ?peephole ?weight_ih_back ?weight_hh_back ?bias_back ?peephole_back "
             "?direction:forward|reverse|bidirectional ?output_sequence ?recurrent_activation:" ACTIVATIONS " ?cell_activation:" ACTIVATIONS
             " ?activation:" ACTIVATIONS " ?clip", lstm},
    {"gru", "x initial_h weight_ih weight_hh ?bias ?direction:forward|reverse ?output_sequence ?recurrent_activation:" ACTIVATIONS
            " ?activation:" ACTIVATIONS " ?reset_after ?input_bias", gru},
    {"rnn", "x initial_h weight_ih weight_hh ?bias ?direction:forward|reverse ?output_sequence ?activation:" ACTIVATIONS, rnn},
    {"upsample_nearest_neighbor", "x ?scale_factor_height ?scale_factor_width", upsampleNearest},
    {"resize_nearest_neighbor", "x target_size_height target_size_width", resizeNearest},
    {"upsample_bilinear", "x ?scale_factor_height ?scale_factor_width ?align_corners ?half_pixel_centers", upsampleBilinear},
    {"resize_bilinear", "x ?target_size_height ?target_size_width ?sampling_mode:" MODES, resizeBilinear},
    {"resize", "x shape resized_dims ?interpolation_mode:LINEAR|NEAREST_NEIGHBOR ?sampling_mode:" MODES, resize},
    {"crop_resize", "x ?roi ?boxes ?box_indices ?target_height ?target_width ?normalized_coordinates ?spatial_scale "
                    "?box_coordinate_mode:CORNERS_HEIGHT_FIRST|CORNERS_WIDTH_FIRST|CENTER_SIZE_HEIGHT_FIRST|CENTER_SIZE_WIDTH_FIRST "
                    "?sampling_mode:DEFAULT|STRICT_ALIGN_CORNERS|ALIGN_CORNERS|OFFSET_CORNERS ?pad_value", cropResize},
    {"resample", "x coordinates sampling_mode:bilinear|nearest padding_mode:constant|border|reflection|symmetric padding_value "
                 "coordinates_mode:unnormalized|normalized_minus_one_to_one|normalized_zero_to_one align_corners "
                 "?coordinates_format:xy ?coordinates_type:absolute", resample},
    {"affine", "x transform_matrix output_height output_width sampling_mode:bilinear padding_mode:constant padding_value "
               "coordinates_mode:normalized_minus_one_to_one align_corners", affine},
    {"non_maximum_suppression", "boxes scores iou_threshold ?score_threshold max_boxes ?per_class_suppression", suppress},
    {"classify", "probabilities classes", classify},
};

}  // namespace cm::mil
