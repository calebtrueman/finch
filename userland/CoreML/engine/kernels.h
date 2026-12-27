// SPDX-License-Identifier: MIT OR Apache-2.0
// The computations that ML Programs and neural networks share. Unless said otherwise,
// tensors of numbers are fp32: half precision is widened on the way in and rounded on the
// way out.
#pragma once
#include "tensor.h"
#include <cmath>

namespace cm::k {

Shape broadcastShape(const Shape &a, const Shape &b);
Tensor broadcastTo(const Tensor &t, const Shape &shape);    // any type

template <class T, class F> Tensor map(const Tensor &x, double cost, F f) {
    Tensor out(dtOf<T>(), x.shape);
    const T *p = x.data<T>();
    T *q = out.data<T>();
    parallel(x.count(), cost, [&](int64_t a, int64_t b) {
        for (int64_t i = a; i < b; i++) q[i] = f(p[i]);
    });
    return out;
}

// f over every pair of elements of a and b, broadcast against each other.
template <class T, class R, class F> Tensor zip(const Tensor &a, const Tensor &b, F f, double cost = 1) {
    const T *p = a.data<T>(), *q = b.data<T>();
    Tensor out(dtOf<R>(), broadcastShape(a.shape, b.shape));
    R *r = out.data<R>();
    int64_t n = out.count();
    if (a.shape == b.shape) parallel(n, cost, [&](int64_t s, int64_t e) { for (int64_t i = s; i < e; i++) r[i] = f(p[i], q[i]); });
    else if (b.count() == 1) parallel(n, cost, [&](int64_t s, int64_t e) { T y = q[0]; for (int64_t i = s; i < e; i++) r[i] = f(p[i], y); });
    else if (a.count() == 1) parallel(n, cost, [&](int64_t s, int64_t e) { T x = p[0]; for (int64_t i = s; i < e; i++) r[i] = f(x, q[i]); });
    else if (n) {
        size_t rank = out.rank();
        Shape sa(rank), sb(rank), at(rank);
        auto steps = [&](const Tensor &t, Shape &s) {
            Shape own = stridesOf(t.shape);
            for (size_t i = 0; i < t.rank(); i++) s[rank - t.rank() + i] = t.shape[i] == 1 ? 0 : own[i];
        };
        steps(a, sa);
        steps(b, sb);
        int64_t inner = out.shape[rank - 1], da = sa[rank - 1], db = sb[rank - 1], ia = 0, ib = 0;
        for (int64_t o = 0; o < n; o += inner) {
            for (int64_t i = 0; i < inner; i++) r[o + i] = f(p[ia + i * da], q[ib + i * db]);
            for (size_t d = rank - 1; d-- > 0;) {
                ia += sa[d];
                ib += sb[d];
                if (++at[d] < out.shape[d]) break;
                ia -= sa[d] * at[d];
                ib -= sb[d] * at[d];
                at[d] = 0;
            }
        }
    }
    return out;
}

// Rearranging: any type
Tensor transpose(const Tensor &x, const std::vector<int64_t> &perm);
Tensor slice(const Tensor &x, const Shape &begin, const Shape &step, const Shape &size);   // in range already
void sliceStore(Tensor &x, const Tensor &update, const Shape &begin, const Shape &step, const Shape &size);
Tensor concat(const std::vector<Tensor> &parts, int64_t axis);
Tensor tile(const Tensor &x, const Shape &reps);
Tensor gather(const Tensor &x, const Tensor &indices, int64_t axis, int64_t batchDims);
enum class Pad { Constant, Reflect, Replicate, Symmetric };
Tensor pad(const Tensor &x, const Shape &before, const Shape &after, Pad mode, double value);

Tensor matmul(const Tensor &a, const Tensor &b, bool ta, bool tb);
// a[m,n] = x[m,k] y[k,n], rows ldx, ldy, lda apart
void gemm(int64_t m, int64_t n, int64_t k, const float *x, int64_t ldx, const float *y, int64_t ldy, float *a, int64_t lda);

enum class Reduce { Sum, Mean, Max, Min, Prod, L1, L2, SumSquare, LogSum, LogSumExp };
Tensor reduce(const Tensor &x, Reduce kind, std::vector<int64_t> axes, bool keep);          // fp32 or int32
Tensor argReduce(const Tensor &x, bool max, int64_t axis, bool keep);                        // int32
Tensor softmax(const Tensor &x, std::vector<int64_t> axes);
float activation(const std::string &name, float v);     // the recurrent layers' choices

struct Window {          // one entry a spatial dimension; pads before and after in turn
    Shape kernel, strides, dilations, pads;
};
// x [n, c, spatial...], w [out, c / groups, spatial...]
Tensor conv(const Tensor &x, const Tensor &w, const Tensor &bias, Window window, int64_t groups);
// w [c, out / groups, spatial...]; out: the output's spatial sizes
Tensor convTranspose(const Tensor &x, const Tensor &w, const Tensor &bias, const Window &window, int64_t groups, const Shape &out);
enum class Pool { Max, Average, L2 };
Tensor pool(const Tensor &x, Pool kind, const Window &window, const Shape &out, bool excludePadding);
// "same" padding: out = ceil(in / stride), the odd element after (or before, for lower)
void samePads(const Shape &in, Window &window, bool lower);

Tensor lrn(const Tensor &x, int64_t size, float alpha, float beta, float k);

// Sampling positions along one axis: which two samples, and how much of the second.
struct Line { std::vector<int32_t> a, b; std::vector<float> t; };
Line line(const std::string &mode, int64_t in, int64_t out);     // MIL's sampling modes
// The same within a part of the axis, from its first to its last position. Positions outside
// the axis get a = -1 when outside is true, and the nearest sample otherwise.
Line lineWithin(const std::string &mode, int64_t in, int64_t out, double first, double last, bool outside);
Line nearest(int64_t in, int64_t out);
Tensor resize(const Tensor &x, const Line &rows, const Line &columns);

struct Recurrent {
    Tensor wx, wh, bias, peephole;      // gates one after the other along the first axis
    std::string gate = "sigmoid", cell = "tanh", output = "tanh";
    float clip = INFINITY;              // of an LSTM's cell state
    float limit = INFINITY;             // of what goes into the activations
    bool reverse = false;
    bool after = false;                 // a GRU that applies its reset gate after the product
    Tensor inputBias;                   // ... which has a second bias then
};
// x [s, b, i]; h, c [b, h] in and out; every: [s, b, h]
void lstm(const Tensor &x, const Recurrent &r, Tensor &h, Tensor &c, Tensor &every);
void gru(const Tensor &x, const Recurrent &r, Tensor &h, Tensor &every);
void rnn(const Tensor &x, const Recurrent &r, Tensor &h, Tensor &every);

// Boxes [n, 4] (x, y, width, height), scores [n, k]: the indices kept, best first.
std::vector<int32_t> suppress(const float *boxes, const float *scores, int64_t n, int64_t k, float iou, float score,
                              int64_t limit, bool perClass);

}  // namespace cm::k
