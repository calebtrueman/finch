// SPDX-License-Identifier: MIT OR Apache-2.0
// What the layers of neural networks need beyond ML Programs' operations. Their names start
// with "@", so that no ML Program can use them: the readers turn such names away.
#include "ops.h"
#include <algorithm>
#include <numeric>

namespace cm::mil {

using T_ = cm::Tensor;
static size_t z(int64_t i) { return static_cast<size_t>(i); }
static Shape tail(const Shape &s, size_t keep) {
    if (s.size() < keep) fail("the input has too few dimensions");
    return Shape(s.end() - static_cast<long>(keep), s.end());
}

// The leading dimensions as one: [batch, the last keep ones]
static void merge(Ctx &c) {
    const T_ &x = c.in("x");
    Shape to = tail(x.shape, z(c.i("keep", 3)));
    int64_t rest = countOf(Shape(x.shape.begin(), x.shape.end() - static_cast<long>(to.size())));
    to.insert(to.begin(), rest);
    c.out(x.reshaped(to));
}
// ... and as they were
static void unmerge(Ctx &c) {
    const T_ &x = c.in("x"), &like = c.in("like");
    auto keep = c.i("keep", 3);
    Shape to = tail(x.shape, z(keep)), from = like.shape;
    tail(from, z(keep));
    to.insert(to.begin(), from.begin(), from.end() - keep);
    c.out(x.reshaped(to));
}
static void innerProduct(Ctx &c) {
    T_ x = c.f32("x"), w = c.f32("weight"), bias = c.optF32("bias");
    Shape s = x.shape;
    size_t rank = s.size(), keep = rank >= 4 ? 3 : 1;
    if (!rank) fail("the input is a scalar");
    int64_t in = countOf(tail(s, keep));
    if (w.rank() != 2 || in != w.shape[1]) fail("the input has %lld channels, not %lld", in, w.rank() == 2 ? w.shape[1] : 0);
    T_ y = k::matmul(x.reshaped({in ? x.count() / in : 0, in}), w, false, true);
    if (bias) y = k::zip<float, float>(y, bias, [](float a, float b) { return a + b; });
    Shape to(s.begin(), s.end() - static_cast<long>(keep));
    to.push_back(w.shape[0]);
    if (keep == 3) to.insert(to.end(), {1, 1});
    c.out(y.reshaped(to));
}
static void embedding(Ctx &c) {
    // weight: [values, channels]. The input's last dimension (or last three) is 1.
    const T_ &x = c.in("x");
    T_ w = c.f32("weight"), bias = c.optF32("bias");
    size_t keep = c.b("vector", false) ? 1 : 3;
    if (countOf(tail(x.shape, keep)) != 1) fail("the input's last dimensions aren't 1");
    T_ y = k::gather(w, x.reshaped({x.count()}), 0, 0);
    if (bias) y = k::zip<float, float>(y, bias, [](float a, float b) { return a + b; });
    Shape to(x.shape.begin(), x.shape.end() - static_cast<long>(keep));
    to.push_back(w.shape[1]);
    if (keep == 3) to.insert(to.end(), {1, 1});
    c.out(y.reshaped(to));
}
static T_ channelsLast(const T_ &x) {        // [..., C, H, W] -> [..., H, W, C]
    std::vector<int64_t> perm(x.rank());
    std::iota(perm.begin(), perm.end(), 0);
    tail(x.shape, 3);
    std::rotate(perm.end() - 3, perm.end() - 2, perm.end());
    return k::transpose(x, perm);
}
static void flatten(Ctx &c) {
    T_ x = c.in("x");
    Shape to(x.shape.begin(), x.shape.end() - static_cast<long>(tail(x.shape, 3).size()));
    to.insert(to.end(), {countOf(tail(x.shape, 3)), 1, 1});
    c.out((c.b("last", false) ? channelsLast(x) : x).reshaped(to));
}
static void reshape5(Ctx &c) {
    T_ x = c.in("x");
    Shape to = c.ints("shape");
    if (x.rank() != 5 || (to.size() != 3 && to.size() != 4)) fail("the shapes aren't of the right rank");
    if (to.size() == 3) to.insert(to.begin(), x.shape[0]);
    to.insert(to.begin() + 1, x.shape[1]);
    int64_t known = 1;
    for (auto v : to) if (v != -1 && (v < 0 || __builtin_mul_overflow(known, v, &known))) fail("the new shape has a bad size");
    for (auto &v : to) if (v == -1) v = known ? x.count() / known : 0;
    if (!c.b("last", false)) return c.out(x.reshaped(to));
    T_ y = channelsLast(x).reshaped({to[0], to[1], to[3], to[4], to[2]});
    c.out(k::transpose(y, {0, 1, 4, 2, 3}));
}
static void softmaxChannels(Ctx &c) {
    T_ x = c.f32("x");
    c.out(k::softmax(x, {x.rank() > 3 ? static_cast<int64_t>(x.rank()) - 3 : static_cast<int64_t>(x.rank()) - 1}));
}
static void crop(Ctx &c) {
    const T_ &x = c.in("x");
    auto by = c.ints("amounts");
    tail(x.shape, 3);
    size_t rank = x.rank();
    Shape begin(rank), size = x.shape;
    if (c.has("like")) {
        const Shape &like = c.in("like").shape;
        if (by.size() != 2 || like.size() < 2) fail("the crop has the wrong length");
        for (size_t i = 0; i < 2; i++) {
            begin[rank - 2 + i] = by[i];
            size[rank - 2 + i] = like[like.size() - 2 + i];
        }
    } else {
        if (by.size() != 4) fail("the crop has the wrong length");
        for (size_t i = 0; i < 2; i++) {
            begin[rank - 2 + i] = by[2 * i];
            size[rank - 2 + i] -= by[2 * i] + by[2 * i + 1];
        }
    }
    c.out(k::slice(x, begin, Shape(rank, 1), size));
}
static void sliceAxis(Ctx &c) {
    const T_ &x = c.in("x");
    auto axis = z(axisOf(c.i("axis", 0), x.rank()));
    int64_t n = x.shape[axis], b = c.i("start", 0), e = c.i("end", 0), by = c.i("stride", 1);
    if (by < 1) fail("the stride isn't positive");
    b = std::clamp<int64_t>(b < 0 ? b + n : b, 0, n);
    e = std::clamp<int64_t>(e < 0 ? e + n : e, 0, n);
    Shape begin(x.rank()), step(x.rank(), 1), size = x.shape;
    size[axis] = e > b ? (e - b - 1) / by + 1 : 0;
    begin[axis] = size[axis] ? b : 0;
    step[axis] = by;
    c.out(k::slice(x, begin, step, size));
}
static void sliceBySize(Ctx &c) {
    const T_ &x = c.in("x");
    auto axis = z(axisOf(c.i("axis", 0), x.rank()));
    int64_t size = c.i("size", 0), b = c.i("begin", 0);
    Shape begin(x.rank()), sizes = x.shape;
    begin[axis] = b < 0 ? b + x.shape[axis] : b;
    sizes[axis] = size;
    c.out(k::slice(x, begin, Shape(x.rank(), 1), sizes));
}
static void dot(Ctx &c) {
    T_ x = c.f32("x"), y = c.f32("y");
    if (x.shape != y.shape) fail("the vectors differ in shape");
    auto t = tail(x.shape, 3);
    int64_t n = countOf(t);
    Shape to(x.shape.begin(), x.shape.end() - 3);
    to.insert(to.end(), 3, 1);
    T_ out(DT::F32, to);
    for (int64_t i = 0; i < out.count(); i++) {
        const float *p = x.data<float>() + i * n, *q = y.data<float>() + i * n;
        double sum = 0, a = 0, b = 0;
        for (int64_t j = 0; j < n; j++) {
            sum += static_cast<double>(p[j]) * q[j];
            a += static_cast<double>(p[j]) * p[j];
            b += static_cast<double>(q[j]) * q[j];
        }
        out.data<float>()[i] = static_cast<float>(c.b("cosine", false) ? sum / std::max(sqrt(a * b), 1e-12) : sum);
    }
    c.out(out);
}
static void broadcastTo(Ctx &c) {
    Shape to = c.has("like") ? c.in("like").shape : c.ints("shape");
    c.out(k::broadcastTo(c.in("x"), k::broadcastShape(c.in("x").shape, to)));
}
static void reshapeLike(Ctx &c) { c.out(c.in("x").reshaped(c.in("like").shape)); }
static void sequenceRepeat(Ctx &c) {
    const T_ &x = c.in("x");
    if (x.rank() < 5) fail("the input has no sequence");
    Shape reps(x.rank(), 1);
    reps[x.rank() - 5] = c.i("count", 1);
    c.out(k::tile(x, reps));
}
static void padTo(Ctx &c) {
    const T_ &x = c.in("x");
    auto p = c.ints("pad");
    if (p.size() != 2 * x.rank()) fail("the padding has the wrong length");
    Shape before(x.rank()), after(x.rank());
    for (size_t i = 0; i < x.rank(); i++) {
        before[i] = p[2 * i];
        after[i] = p[2 * i + 1];
        if (c.b("whole", false)) {        // the size to reach, on one side
            if (before[i] > 0 && after[i] > 0) fail("both sides are padded to a size");
            for (auto *v : {&before[i], &after[i]}) *v = *v > 0 ? std::max<int64_t>(0, *v - x.shape[i]) : 0;
        }
    }
    c.out(k::pad(x, before, after, k::Pad::Constant, c.d("value", 0)));
}
static void unary(Ctx &c) {
    float (*f)(float) = c.s("kind", "") == "asinh" ? asinhf : acoshf;
    c.out(k::map<float>(c.f32("x"), 8, f));
}
static void batchMatmul(Ctx &c) {
    // by a constant matrix [columns, rows], and with a bias
    T_ y = k::matmul(c.f32("x"), c.f32("weight"), c.b("flip", false), true), bias = c.optF32("bias");
    c.out(bias ? k::zip<float, float>(y, bias, [](float a, float b) { return a + b; }) : y);
}
static void meanVariance(Ctx &c) {
    T_ x = c.f32("x"), y(DT::F32, x.shape);
    int64_t n = countOf(tail(x.shape, c.b("across", false) ? 3 : 2));
    tail(x.shape, 3);
    double e = c.d("epsilon", 1e-6);
    for (int64_t i = 0; n && i < x.count(); i += n) {
        const float *p = x.data<float>() + i;
        double mean = 0, variance = 0;
        for (int64_t j = 0; j < n; j++) mean += p[j];
        mean /= static_cast<double>(n);
        for (int64_t j = 0; j < n; j++) variance += (p[j] - mean) * (p[j] - mean);
        double by = c.b("variance", false) ? 1 / sqrt(variance / static_cast<double>(n) + e) : 1;
        for (int64_t j = 0; j < n; j++) y.data<float>()[i + j] = static_cast<float>((p[j] - mean) * by);
    }
    c.out(y);
}

// Recurrent layers over [steps, batch, channels, 1, 1], with states of [1, batch, channels, 1, 1]
static T_ sequence(const T_ &x) {
    if (x.rank() != 5 || x.shape[3] != 1 || x.shape[4] != 1) fail("the input isn't a sequence of vectors");
    return x.reshaped({x.shape[0], x.shape[1], x.shape[2]});
}
static void recurrent(Ctx &c) {
    T_ x = sequence(c.f32("x"));
    std::string kind = c.s("kind", "");
    size_t directions = c.has("weight_ih_back") ? 2 : 1, held = kind == "lstm" ? 2 : 1;
    auto states = c.has("states") ? c.tensors("states") : std::vector<T_>();
    if (!states.empty() && states.size() != directions * held) fail("there are %zu states", states.size());
    std::vector<T_> every, last;
    for (size_t i = 0; i < directions; i++) {
        std::string back = i ? "_back" : "";
        auto name = [&](const char *n) { return n + back; };
        k::Recurrent r;
        r.wx = c.f32(name("weight_ih").c_str());
        r.wh = c.f32(name("weight_hh").c_str());
        r.bias = c.optF32(name("bias").c_str());
        r.peephole = c.optF32(name("peephole").c_str());
        r.gate = c.s(name("gate").c_str(), "sigmoid");
        r.cell = c.s(name("cell").c_str(), "tanh");
        r.output = c.s(name("activation").c_str(), "tanh");
        r.limit = 50;
        r.clip = static_cast<float>(c.d("clip", 50000));
        r.reverse = i || c.b("reverse", false);
        std::vector<T_> s;
        for (size_t j = 0; j < held; j++) {
            Shape shape{x.shape[1], r.wh.dim(1)};
            s.push_back(states.empty() ? T_(DT::F32, shape) : states[i * held + j].cast(DT::F32).reshaped(shape));
        }
        T_ all;
        if (kind == "lstm") k::lstm(x, r, s[0], s[1], all);
        else if (kind == "gru") k::gru(x, r, s[0], all);
        else k::rnn(x, r, s[0], all);
        if (!all.shape[0]) fail("the sequence is empty");
        Shape begin(3), step(3, 1), size = all.shape;
        if (!c.b("sequence", false)) {
            begin[0] = r.reverse ? 0 : size[0] - 1;
            size[0] = 1;
        } else if (r.reverse && !i) {        // (in the order that it was worked out in, as in ML Programs)
            begin[0] = size[0] - 1;
            step[0] = -1;
        }
        every.push_back(k::slice(all, begin, step, size));
        last.insert(last.end(), s.begin(), s.end());
    }
    auto five = [](const T_ &t) {
        Shape s = t.shape;
        if (s.size() == 2) s.insert(s.begin(), 1);
        s.insert(s.end(), {1, 1});
        return t.reshaped(s);
    };
    c.out(five(k::concat(every, 2)));
    for (size_t i = 0; i < last.size() && i + 1 < c.outputs(); i++) c.out(five(last[i]), i + 1);
}

const std::vector<OpInfo> layerOps = {
    {"@merge", "x ?keep", merge}, {"@unmerge", "x like ?keep", unmerge}, {"@inner_product", "x weight ?bias", innerProduct},
    {"@embedding", "x weight ?bias ?vector", embedding}, {"@flatten", "x ?last", flatten}, {"@reshape", "x shape ?last", reshape5},
    {"@softmax", "x", softmaxChannels}, {"@crop", "x amounts ?like", crop}, {"@slice", "x axis start end stride", sliceAxis}, {"@slice_by_size", "x begin size axis", sliceBySize},
    {"@dot", "x y ?cosine", dot}, {"@broadcast", "x ?shape ?like", broadcastTo}, {"@reshape_like", "x like", reshapeLike},
    {"@repeat", "x count", sequenceRepeat}, {"@pad", "x pad ?whole ?value", padTo}, {"@unary", "x kind:asinh|acosh", unary},
    {"@matmul", "x weight ?bias ?flip", batchMatmul}, {"@mean_variance", "x across variance epsilon", meanVariance},
    {"@recurrent", "x kind ?states weight_ih weight_hh ?bias ?peephole ?gate ?cell ?activation ?weight_ih_back ?weight_hh_back ?bias_back "
                   "?peephole_back ?gate_back ?cell_back ?activation_back ?reverse ?sequence ?clip", recurrent},
};

}  // namespace cm::mil
