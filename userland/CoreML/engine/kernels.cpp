// SPDX-License-Identifier: MIT OR Apache-2.0
#include "kernels.h"
#include <Accelerate/Accelerate.h>
#include <algorithm>
#include <numeric>

namespace cm::k {

Shape broadcastShape(const Shape &a, const Shape &b) {
    size_t rank = std::max(a.size(), b.size());
    Shape out(rank);
    for (size_t i = 0; i < rank; i++) {
        int64_t x = i < rank - a.size() ? 1 : a[i - (rank - a.size())];
        int64_t y = i < rank - b.size() ? 1 : b[i - (rank - b.size())];
        if (x != y && x != 1 && y != 1)
            fail("shapes %s and %s can't be broadcast together", describe(a).c_str(), describe(b).c_str());
        out[i] = x == 1 ? y : x;
    }
    return out;
}

// Calls fn with an unsigned integer as wide as the type: for moving elements about.
template <class F> static void withWidth(DT t, F &&fn) {
    switch (sizeOf(t)) {
    case 1: return fn(uint8_t{});
    case 2: return fn(uint16_t{});
    case 4: return fn(uint32_t{});
    case 8: return fn(uint64_t{});
    default: fail("an operation can't work on %s values", nameOf(t));
    }
}

// Copies n-dimensional blocks: dst and src steps in elements.
template <class T>
static void move(T *dst, const Shape &ds, const T *src, const Shape &ss, const Shape &size) {
    int64_t n = countOf(size);
    if (!n) return;
    size_t rank = size.size();
    if (rank == 0) {
        *dst = *src;
        return;
    }
    int64_t inner = size[rank - 1], a = ds[rank - 1], b = ss[rank - 1];
    Shape at(rank);
    for (int64_t done = 0; done < n; done += inner) {
        if (a == 1 && b == 1) memcpy(dst, src, static_cast<size_t>(inner) * sizeof(T));
        else for (int64_t i = 0; i < inner; i++) dst[i * a] = src[i * b];
        for (size_t d = rank - 1; d-- > 0;) {
            dst += ds[d];
            src += ss[d];
            if (++at[d] < size[d]) break;
            dst -= ds[d] * at[d];
            src -= ss[d] * at[d];
            at[d] = 0;
        }
    }
}

Tensor broadcastTo(const Tensor &t, const Shape &shape) {
    if (t.shape == shape) return t;
    if (broadcastShape(t.shape, shape) != shape) fail("%s can't be broadcast to %s", describe(t.shape).c_str(), describe(shape).c_str());
    Shape own = stridesOf(t.shape), s(shape.size());
    for (size_t i = 0; i < t.rank(); i++) s[shape.size() - t.rank() + i] = t.shape[i] == 1 ? 0 : own[i];
    Tensor out(t.type, shape);
    withWidth(t.type, [&](auto w) {
        using T = decltype(w);
        move(static_cast<T *>(out.raw()), stridesOf(shape), static_cast<const T *>(t.raw()), s, shape);
    });
    return out;
}

Tensor transpose(const Tensor &x, const std::vector<int64_t> &perm) {
    size_t rank = x.rank();
    if (perm.size() != rank) fail("a permutation has the wrong length");
    Shape shape(rank), s(rank), own = stridesOf(x.shape);
    std::vector<bool> seen(rank);
    for (size_t i = 0; i < rank; i++) {
        auto p = static_cast<size_t>(axisOf(perm[i], rank));
        if (seen[p]) fail("a permutation repeats an axis");
        seen[p] = true;
        shape[i] = x.shape[p];
        s[i] = own[p];
    }
    Tensor out(x.type, shape);
    withWidth(x.type, [&](auto w) {
        using T = decltype(w);
        auto *dst = static_cast<T *>(out.raw());
        auto *src = static_cast<const T *>(x.raw());
        if (rank < 2 || x.count() < 65536) return move(dst, stridesOf(shape), src, s, shape);
        Shape rest(shape.begin() + 1, shape.end()), rs(s.begin() + 1, s.end()), ds = stridesOf(rest);
        int64_t step = countOf(rest);
        parallel(shape[0], static_cast<double>(step), [&](int64_t a, int64_t b) {
            for (int64_t i = a; i < b; i++) move(dst + i * step, ds, src + i * s[0], rs, rest);
        });
    });
    return out;
}

static int64_t offsets(const Tensor &x, const Shape &begin, const Shape &step, const Shape &size, Shape &s) {
    size_t rank = x.rank();
    if (begin.size() != rank || step.size() != rank || size.size() != rank) fail("a slice has the wrong rank");
    s = stridesOf(x.shape);
    int64_t at = 0;
    for (size_t i = 0; i < rank; i++) {
        if (size[i] < 0) fail("a slice has a negative size");
        if (size[i]) {
            // (begin is in the axis, so the product is only a problem when it is far outside)
            int64_t last;
            if (__builtin_mul_overflow(size[i] - 1, step[i], &last) || __builtin_add_overflow(last, begin[i], &last)
                || begin[i] < 0 || begin[i] >= x.shape[i] || last < 0 || last >= x.shape[i])
                fail("a slice is outside of its tensor");
            at += begin[i] * s[i];
        }
        s[i] = __builtin_mul_overflow(s[i], step[i], &s[i]) ? 0 : s[i];
    }
    return at;
}

Tensor slice(const Tensor &x, const Shape &begin, const Shape &step, const Shape &size) {
    Shape s;
    int64_t at = offsets(x, begin, step, size, s);
    if (x.type == DT::Str) fail("strings can't be sliced");
    Tensor out(x.type, size);
    if (out.count()) withWidth(x.type, [&](auto w) {
        using T = decltype(w);
        move(static_cast<T *>(out.raw()), stridesOf(size), static_cast<const T *>(x.raw()) + at, s, size);
    });
    return out;
}

void sliceStore(Tensor &x, const Tensor &update, const Shape &begin, const Shape &step, const Shape &size) {
    if (update.type != x.type || update.count() != countOf(size)) fail("a slice's update has the wrong type or shape");
    Shape s;
    int64_t at = offsets(x, begin, step, size, s);
    if (update.count()) withWidth(x.type, [&](auto w) {
        using T = decltype(w);
        move(static_cast<T *>(x.raw()) + at, s, static_cast<const T *>(update.raw()), stridesOf(size), size);
    });
}

Tensor concat(const std::vector<Tensor> &parts, int64_t axis) {
    if (parts.empty()) fail("there is nothing to concatenate");
    auto d = static_cast<size_t>(axisOf(axis, parts[0].rank()));
    Shape shape = parts[0].shape;
    shape[d] = 0;
    for (auto &p : parts) {
        if (p.type != parts[0].type || p.rank() != shape.size()) fail("concatenated tensors differ in type or rank");
        for (size_t i = 0; i < shape.size(); i++)
            if (i != d && p.shape[i] != shape[i]) fail("concatenated tensors differ in shape");
        shape[d] += p.shape[d];
    }
    Tensor out(parts[0].type, shape);
    size_t width = sizeOf(out.type), at = 0;
    int64_t outer = countOf(Shape(shape.begin(), shape.begin() + static_cast<long>(d)));
    int64_t inner = countOf(Shape(shape.begin() + static_cast<long>(d) + 1, shape.end()));
    size_t row = static_cast<size_t>(shape[d] * inner) * width;
    for (auto &p : parts) {
        size_t n = static_cast<size_t>(p.shape[d] * inner) * width;
        if (n) for (int64_t i = 0; i < outer; i++)
            memcpy(static_cast<char *>(out.raw()) + static_cast<size_t>(i) * row + at,
                   static_cast<const char *>(p.raw()) + static_cast<size_t>(i) * n, n);
        at += n;
    }
    return out;
}

Tensor tile(const Tensor &x, const Shape &reps) {
    if (reps.size() != x.rank()) fail("tile needs a count for each axis");
    // [a, b] by [m, n] is [1, a, 1, b] broadcast to [m, a, n, b]
    Shape split, wide, shape;
    for (size_t i = 0; i < reps.size(); i++) {
        if (reps[i] < 0) fail("tile has a negative count");
        split.insert(split.end(), {1, x.shape[i]});
        wide.insert(wide.end(), {reps[i], x.shape[i]});
        int64_t n;
        if (__builtin_mul_overflow(reps[i], x.shape[i], &n)) fail("tile's result is too large");
        shape.push_back(n);
    }
    return broadcastTo(x.reshaped(split), wide).reshaped(shape);
}

Tensor gather(const Tensor &x, const Tensor &indices, int64_t axis, int64_t batchDims) {
    auto d = static_cast<size_t>(axisOf(axis, x.rank()));
    if (batchDims < 0) batchDims += static_cast<int64_t>(indices.rank());
    if (batchDims < 0 || static_cast<size_t>(batchDims) > d || static_cast<size_t>(batchDims) > indices.rank())
        fail("gather's batch_dims is out of range");
    auto b = static_cast<size_t>(batchDims);
    for (size_t i = 0; i < b; i++) if (x.shape[i] != indices.shape[i]) fail("gather's batch sizes differ");
    Shape shape(x.shape.begin(), x.shape.begin() + static_cast<long>(d));
    shape.insert(shape.end(), indices.shape.begin() + static_cast<long>(b), indices.shape.end());
    shape.insert(shape.end(), x.shape.begin() + static_cast<long>(d) + 1, x.shape.end());
    Tensor out(x.type, shape);
    if (!out.count()) return out;
    auto product = [](auto from, auto to) { return std::accumulate(from, to, int64_t(1), std::multiplies<>()); };
    int64_t batches = product(x.shape.begin(), x.shape.begin() + static_cast<long>(b));
    int64_t outer = product(x.shape.begin() + static_cast<long>(b), x.shape.begin() + static_cast<long>(d));
    int64_t inner = product(x.shape.begin() + static_cast<long>(d) + 1, x.shape.end());
    int64_t each = indices.count() / batches, size = x.shape[d];
    std::vector<int64_t> at = indices.integers();
    for (auto &i : at) {
        if (i < -size || i >= size) fail("gather's index %lld is out of range for an axis of %lld", i, size);
        if (i < 0) i += size;
    }
    size_t n = static_cast<size_t>(inner) * sizeOf(x.type);
    auto *src = static_cast<const char *>(x.raw());
    auto *dst = static_cast<char *>(out.raw());
    parallel(batches * outer, static_cast<double>(each * inner), [&](int64_t from, int64_t to) {
        for (int64_t o = from; o < to; o++) {
            const int64_t *list = at.data() + o / outer * each;
            for (int64_t i = 0; i < each; i++)
                memcpy(dst + static_cast<size_t>(o * each + i) * n, src + static_cast<size_t>(o * size + list[i]) * n, n);
        }
    });
    return out;
}

Tensor pad(const Tensor &x, const Shape &before, const Shape &after, Pad mode, double value) {
    size_t rank = x.rank();
    Shape shape(rank);
    for (size_t i = 0; i < rank; i++) {
        if (before[i] < 0 || after[i] < 0) fail("negative padding isn't supported");
        if (__builtin_add_overflow(before[i], after[i], &shape[i]) || __builtin_add_overflow(shape[i], x.shape[i], &shape[i]))
            fail("padding is too large");
        int64_t most = mode == Pad::Reflect ? x.shape[i] - 1 : mode == Pad::Symmetric ? x.shape[i]
            : mode == Pad::Replicate && x.shape[i] == 0 ? 0 : INT64_MAX;
        if (before[i] > most || after[i] > most) fail("padding is larger than the tensor it repeats");
    }
    Tensor out(x.type, shape);
    if (!out.count()) return out;
    if (mode == Pad::Constant) {
        if (value != 0) withType(x.type, [&](auto t) {
            auto *q = out.data<decltype(t)>();
            std::fill(q, q + out.count(), convert<decltype(t)>(value));
        });
        if (x.count()) sliceStore(out, x, before, Shape(rank, 1), x.shape);
        return out;
    }
    // One axis after the other
    out = x;
    for (size_t d = 0; d < rank; d++) {
        if (!before[d] && !after[d]) continue;
        std::vector<int32_t> from;
        int64_t n = x.shape[d];
        for (int64_t i = -before[d]; i < n + after[d]; i++) {
            int64_t at = i;
            if (mode == Pad::Replicate) at = std::clamp<int64_t>(i, 0, n - 1);
            else if (i < 0) at = mode == Pad::Reflect ? -i : -i - 1;
            else if (i >= n) at = mode == Pad::Reflect ? 2 * n - 2 - i : 2 * n - 1 - i;
            from.push_back(static_cast<int32_t>(at));
        }
        out = gather(out, Tensor::of<int32_t>({static_cast<int64_t>(from.size())}, from), static_cast<int64_t>(d), 0);
    }
    return out;
}

void gemm(int64_t m, int64_t n, int64_t k, const float *x, int64_t ldx, const float *y, int64_t ldy, float *a, int64_t lda) {
    if (!m || !n) return;
    if (!k) {
        for (int64_t i = 0; i < m; i++) std::fill(a + i * lda, a + i * lda + n, 0.f);
        return;
    }
    if (std::max({m, n, k, ldx, ldy, lda}) > INT32_MAX) fail("a matrix is too large");
    // Large products are split by rows (or columns, when there are few rows)
    auto run = [&](int64_t rows, int64_t cols, const float *p, const float *q, float *r) {
        cblas_sgemm(CblasRowMajor, CblasNoTrans, CblasNoTrans, static_cast<int>(rows), static_cast<int>(cols),
                    static_cast<int>(k), 1, p, static_cast<int>(ldx), q, static_cast<int>(ldy), 0, r, static_cast<int>(lda));
    };
    if (m >= 8 || m >= n) parallel(m, static_cast<double>(n) * static_cast<double>(k) / 8, [&](int64_t s, int64_t e) { run(e - s, n, x + s * ldx, y, a + s * lda); });
    else parallel(n, static_cast<double>(m) * static_cast<double>(k) / 8, [&](int64_t s, int64_t e) { run(m, e - s, x, y + s, a + s); });
}

Tensor matmul(const Tensor &a, const Tensor &b, bool ta, bool tb) {
    if (a.rank() == 0 || b.rank() == 0) fail("matmul needs tensors of rank 1 or more");
    Tensor x = a.rank() == 1 ? a.reshaped({1, a.shape[0]}) : a, y = b.rank() == 1 ? b.reshaped({b.shape[0], 1}) : b;
    auto flip = [](const Tensor &t) {
        std::vector<int64_t> perm(t.rank());
        std::iota(perm.begin(), perm.end(), 0);
        std::swap(perm[perm.size() - 1], perm[perm.size() - 2]);
        return transpose(t, perm);
    };
    if (ta && a.rank() > 1) x = flip(x);
    if (tb && b.rank() > 1) y = flip(y);
    int64_t m = x.dim(-2), k = x.dim(-1), n = y.dim(-1);
    if (y.dim(-2) != k) fail("matmul: %s and %s don't fit together", describe(a.shape).c_str(), describe(b.shape).c_str());
    Shape bx(x.shape.begin(), x.shape.end() - 2), by(y.shape.begin(), y.shape.end() - 2), batch = broadcastShape(bx, by);
    Shape shape = batch;
    shape.insert(shape.end(), {m, n});
    Tensor out(DT::F32, shape);
    if (out.count()) {
        // The batches' places in each operand
        auto places = [&](const Shape &own) {
            int64_t count = countOf(own);
            std::vector<int32_t> ids(static_cast<size_t>(count));
            std::iota(ids.begin(), ids.end(), 0);
            return broadcastTo(Tensor::of<int32_t>(own, ids), batch).integers();
        };
        std::vector<int64_t> px = places(bx), py = places(by);
        if (by.empty() || countOf(by) == 1) {
            // one right matrix for all: a single tall product
            gemm(m * countOf(bx), n, k, x.data<float>(), k, y.data<float>(), n, out.data<float>(), n);
        } else for (size_t i = 0; i < px.size(); i++)
            gemm(m, n, k, x.data<float>() + px[i] * m * k, k, y.data<float>() + py[i] * k * n, n,
                 out.data<float>() + static_cast<int64_t>(i) * m * n, n);
    }
    Shape result = batch;
    if (a.rank() > 1) result.push_back(m);
    if (b.rank() > 1) result.push_back(n);
    return out.reshaped(result);
}

// The axes to reduce moved last and flattened: [rest, reduced]
static Tensor gathered(const Tensor &x, std::vector<int64_t> &axes, bool keep, Shape &shape) {
    size_t rank = x.rank();
    std::vector<bool> gone(rank, axes.empty());
    for (auto a : axes) gone[static_cast<size_t>(axisOf(a, rank))] = true;
    std::vector<int64_t> perm;
    int64_t rest = 1, reduced = 1;
    for (size_t i = 0; i < rank; i++) if (!gone[i]) {
        perm.push_back(static_cast<int64_t>(i));
        shape.push_back(x.shape[i]);
        rest *= x.shape[i];
    } else if (keep) shape.push_back(1);
    for (size_t i = 0; i < rank; i++) if (gone[i]) {
        perm.push_back(static_cast<int64_t>(i));
        reduced *= x.shape[i];
    }
    return (std::is_sorted(perm.begin(), perm.end()) ? x : transpose(x, perm)).reshaped({rest, reduced});
}

Tensor reduce(const Tensor &x, Reduce kind, std::vector<int64_t> axes, bool keep) {
    Shape shape;
    Tensor in = gathered(x, axes, keep, shape);
    int64_t n = in.shape[1];
    Tensor out(x.type, shape);
    if (x.type == DT::I32) {
        const int32_t *p = in.data<int32_t>();
        int32_t *q = out.data<int32_t>();
        for (int64_t o = 0; o < in.shape[0]; o++, p += n) {
            // (wrapping, as 32-bit arithmetic does)
            uint32_t v = kind == Reduce::Prod;
            int32_t m = kind == Reduce::Max ? INT32_MIN : INT32_MAX;
            int64_t wide = 0;
            for (int64_t i = 0; i < n; i++) {
                auto u = static_cast<uint32_t>(p[i]);
                switch (kind) {
                case Reduce::Sum: v += u; break;
                case Reduce::Mean: wide += p[i]; break;
                case Reduce::Prod: v *= u; break;
                case Reduce::Max: m = std::max(m, p[i]); break;
                case Reduce::Min: m = std::min(m, p[i]); break;
                case Reduce::L1: v += p[i] < 0 ? 0u - u : u; break;
                case Reduce::SumSquare: v += u * u; break;
                default: fail("this reduction doesn't work on int32");
                }
            }
            q[o] = kind == Reduce::Max || kind == Reduce::Min ? m
                : kind == Reduce::Mean ? static_cast<int32_t>(n ? wide / n : 0) : static_cast<int32_t>(v);
        }
        return out;
    }
    const float *data = in.data<float>();
    float *q = out.data<float>();
    parallel(in.shape[0], static_cast<double>(n), [&](int64_t s, int64_t e) {
        for (int64_t o = s; o < e; o++) {
            const float *p = data + o * n;
            auto count = static_cast<vDSP_Length>(n);
            double sum = 0;
            float v = 0;
            switch (kind) {
            case Reduce::Max:
                v = -INFINITY;
                for (int64_t i = 0; i < n; i++) v = p[i] > v || p[i] != p[i] ? p[i] : v;
                break;
            case Reduce::Min:
                v = INFINITY;
                for (int64_t i = 0; i < n; i++) v = p[i] < v || p[i] != p[i] ? p[i] : v;
                break;
            case Reduce::Prod:
                v = 1;
                for (int64_t i = 0; i < n; i++) v *= p[i];
                break;
            case Reduce::L1: vDSP_svemg(p, 1, &v, count); break;
            case Reduce::SumSquare: case Reduce::L2:
                for (int64_t i = 0; i < n; i++) sum += static_cast<double>(p[i]) * p[i];
                v = static_cast<float>(kind == Reduce::L2 ? sqrt(sum) : sum);
                break;
            case Reduce::LogSumExp: {
                float most = -INFINITY;
                for (int64_t i = 0; i < n; i++) most = std::max(most, p[i]);
                for (int64_t i = 0; i < n; i++) sum += exp(static_cast<double>(p[i]) - most);
                v = std::isinf(most) ? most : static_cast<float>(most + log(sum));
                break;
            }
            default:
                for (int64_t i = 0; i < n; i++) sum += p[i];
                v = static_cast<float>(kind == Reduce::Mean ? sum / static_cast<double>(n) : kind == Reduce::LogSum ? log(sum) : sum);
            }
            q[o] = v;
        }
    });
    return out;
}

Tensor argReduce(const Tensor &x, bool max, int64_t axis, bool keep) {
    Shape shape;
    std::vector<int64_t> axes{axis};
    axisOf(axis, x.rank());
    Tensor in = gathered(x, axes, keep, shape), out(DT::I32, shape);
    if (!in.shape[1] && in.shape[0]) fail("the largest of no values was asked for");
    withType(x.type, [&](auto t) {
        using T = decltype(t);
        const T *p = in.data<T>();
        for (int64_t o = 0; o < in.shape[0]; o++, p += in.shape[1]) {
            int64_t best = 0;
            for (int64_t i = 1; i < in.shape[1]; i++) if (max ? p[i] > p[best] : p[i] < p[best]) best = i;
            out.data<int32_t>()[o] = static_cast<int32_t>(best);
        }
    });
    return out;
}

Tensor softmax(const Tensor &x, std::vector<int64_t> axes) {
    // [before, over the axis, after]
    if (x.rank() == 0) return Tensor::scalar(1.f);
    if (axes.size() > 1) {
        // Over several (trailing) axes as if they were one
        int64_t first = INT64_MAX, n = 1;
        for (auto a : axes) first = std::min(first, axisOf(a, x.rank()));
        if (static_cast<size_t>(first) + axes.size() != x.rank()) fail("softmax over these axes isn't supported");
        for (auto a : axes) n *= x.dim(a);
        return softmax(x.reshaped({n ? x.count() / n : 0, n}), {1}).reshaped(x.shape);
    }
    auto d = axisOf(axes.at(0), x.rank());
    int64_t n = x.shape[static_cast<size_t>(d)];
    int64_t inner = countOf(Shape(x.shape.begin() + d + 1, x.shape.end()));
    int64_t outer = countOf(Shape(x.shape.begin(), x.shape.begin() + d));
    Tensor out(DT::F32, x.shape);
    const float *p = x.data<float>();
    float *q = out.data<float>();
    parallel(outer, static_cast<double>(n * inner) * 8, [&](int64_t s, int64_t e) {
        std::vector<float> most(static_cast<size_t>(inner)), sum(static_cast<size_t>(inner));
        for (int64_t o = s; o < e; o++) {
            const float *in = p + o * n * inner;
            float *to = q + o * n * inner;
            std::fill(most.begin(), most.end(), -INFINITY);
            std::fill(sum.begin(), sum.end(), 0.f);
            for (int64_t i = 0; i < n; i++) for (int64_t j = 0; j < inner; j++) most[static_cast<size_t>(j)] = std::max(most[static_cast<size_t>(j)], in[i * inner + j]);
            for (int64_t i = 0; i < n; i++) {
                float *row = to + i * inner;
                for (int64_t j = 0; j < inner; j++) row[j] = in[i * inner + j] - most[static_cast<size_t>(j)];
                auto count = static_cast<int>(inner);
                vvexpf(row, row, &count);
                for (int64_t j = 0; j < inner; j++) sum[static_cast<size_t>(j)] += row[j];
            }
            for (int64_t i = 0; i < n; i++) for (int64_t j = 0; j < inner; j++) to[i * inner + j] /= sum[static_cast<size_t>(j)];
        }
    });
    return out;
}

float activation(const std::string &name, float v) {
    if (name == "tanh") return tanhf(v);
    if (name == "sigmoid") return 1 / (1 + expf(-v));
    if (name == "hard_sigmoid" || name == "sigmoid_hard") return std::clamp(0.2f * v + 0.5f, 0.f, 1.f);
    if (name == "scaled_tanh") return 1.7159f * tanhf(v * 2 / 3);
    if (name == "relu") return std::max(v, 0.f);
    if (name == "linear") return v;
    fail("the activation '%s' isn't supported", name.c_str());
}

void samePads(const Shape &in, Window &w, bool lower) {
    w.pads.assign(in.size() * 2, 0);
    for (size_t i = 0; i < in.size(); i++) {
        int64_t reach = (w.kernel[i] - 1) * w.dilations[i] + 1, out = (in[i] + w.strides[i] - 1) / w.strides[i];
        int64_t total = std::max<int64_t>(0, (out - 1) * w.strides[i] + reach - in[i]);
        w.pads[2 * i] = lower ? total - total / 2 : total / 2;
        w.pads[2 * i + 1] = total - w.pads[2 * i];
    }
}

static void checkWindow(const Window &w, size_t n) {
    if (n < 1 || n > 3) fail("windows over %zu dimensions aren't supported", n);
    if (w.kernel.size() != n || w.strides.size() != n || w.dilations.size() != n || w.pads.size() != 2 * n)
        fail("a window's sizes don't match its input's rank");
    for (size_t i = 0; i < n; i++) {
        if (w.kernel[i] < 1 || w.strides[i] < 1 || w.dilations[i] < 1 || w.kernel[i] > INT32_MAX || w.strides[i] > INT32_MAX
            || w.dilations[i] > INT32_MAX) fail("a window has a bad size");
        if (w.pads[2 * i] < 0 || w.pads[2 * i + 1] < 0 || w.pads[2 * i] > INT32_MAX || w.pads[2 * i + 1] > INT32_MAX)
            fail("a window has bad padding");
    }
}

// Everything as three spatial dimensions, of size 1 in front.
static Window three(const Window &w) {
    size_t more = 3 - w.kernel.size();
    Window t{Shape(more, 1), Shape(more, 1), Shape(more, 1), Shape(more * 2, 0)};
    t.kernel.insert(t.kernel.end(), w.kernel.begin(), w.kernel.end());
    t.strides.insert(t.strides.end(), w.strides.begin(), w.strides.end());
    t.dilations.insert(t.dilations.end(), w.dilations.begin(), w.dilations.end());
    t.pads.insert(t.pads.end(), w.pads.begin(), w.pads.end());
    return t;
}
static Shape spatial(const Shape &s) {
    Shape t(5 - s.size(), 1);
    t.insert(t.end(), s.begin() + 2, s.end());
    return t;
}

Tensor conv(const Tensor &x, const Tensor &w, const Tensor &bias, Window win, int64_t groups) {
    size_t n = x.rank() < 2 ? 0 : x.rank() - 2;
    if (w.rank() != x.rank()) fail("a convolution's weight has the wrong rank");
    win.kernel.assign(w.shape.begin() + 2, w.shape.end());
    checkWindow(win, n);
    int64_t batch = x.shape[0], in = x.shape[1], outs = w.shape[0];
    if (groups < 1 || in % groups || outs % groups || w.shape[1] != in / groups)
        fail("a convolution's channels don't match: input %s, weight %s, %lld groups", describe(x.shape).c_str(), describe(w.shape).c_str(), groups);
    if (bias && bias.count() != outs && bias.count() != 1) fail("a convolution's bias has the wrong size");
    Shape shape{batch, outs};
    for (size_t i = 0; i < n; i++) {
        int64_t room = x.shape[i + 2] + win.pads[2 * i] + win.pads[2 * i + 1] - ((win.kernel[i] - 1) * win.dilations[i] + 1);
        if (room < 0) fail("a convolution's kernel is larger than its input");
        shape.push_back(room / win.strides[i] + 1);
    }
    Tensor out(DT::F32, shape);
    if (!out.count()) return out;
    Window t = three(win);
    Shape si = spatial(x.shape), so = spatial(shape);
    int64_t points = so[0] * so[1] * so[2], size = si[0] * si[1] * si[2], kernel = t.kernel[0] * t.kernel[1] * t.kernel[2];
    int64_t cin = in / groups, cout = outs / groups, rows = cin * kernel;
    const float *src = x.data<float>(), *weight = w.data<float>();
    float *dst = out.data<float>();
    bool direct = kernel == 1 && points == size && t.strides == Shape(3, 1);

    // The input's places that an output row's kernel element reads: first and past-the-last
    // output column, so that the loops below need no checks.
    int64_t step = t.strides[2], width = si[2];
    if (cin == 1 && cout == 1) {
        // Depthwise: straight loops
        parallel(batch * groups, static_cast<double>(points * kernel), [&](int64_t s, int64_t e) {
            for (int64_t g = s; g < e; g++) {
                const float *p = src + g * size, *f = weight + g % groups * kernel;
                float *q = dst + g * points;
                for (int64_t kd = 0; kd < t.kernel[0]; kd++) for (int64_t kh = 0; kh < t.kernel[1]; kh++) for (int64_t kw = 0; kw < t.kernel[2]; kw++) {
                    float v = *f++;
                    int64_t shift = kw * t.dilations[2] - t.pads[4];
                    int64_t first = shift < 0 ? (-shift + step - 1) / step : 0;
                    int64_t last = width - shift <= 0 ? 0 : std::min(so[2], (width - shift - 1) / step + 1);
                    for (int64_t d = 0; d < so[0]; d++) for (int64_t h = 0; h < so[1]; h++) {
                        int64_t z = d * t.strides[0] + kd * t.dilations[0] - t.pads[0], y = h * t.strides[1] + kh * t.dilations[1] - t.pads[2];
                        if (z < 0 || z >= si[0] || y < 0 || y >= si[1]) continue;
                        const float *line = p + (z * si[1] + y) * width + shift;
                        float *to = q + (d * so[1] + h) * so[2];
                        if (step == 1) for (int64_t i = first; i < last; i++) to[i] += v * line[i];
                        else for (int64_t i = first; i < last; i++) to[i] += v * line[i * step];
                    }
                }
            }
        });
    } else {
        // The patches under the kernel as the columns of a matrix, a block of output points at a time
        int64_t block = direct ? points : std::clamp<int64_t>((int64_t(1) << 20) / rows, 1, points);
        block = std::max<int64_t>(block, std::min<int64_t>(so[2], points));
        std::vector<float> patches;
        if (!direct) patches.resize(static_cast<size_t>(rows * block));
        for (int64_t b = 0; b < batch; b++) for (int64_t g = 0; g < groups; g++) {
            const float *p = src + (b * in + g * cin) * size;
            float *q = dst + (b * outs + g * cout) * points;
            const float *f = weight + g * cout * rows;
            if (direct) {
                gemm(cout, points, rows, f, rows, p, size, q, points);
                continue;
            }
            int64_t perRow = so[2], lines = points / perRow, most = block / perRow;
            for (int64_t from = 0; from < lines; from += most) {
                int64_t count = std::min(most, lines - from), columns = count * perRow;
                parallel(rows, static_cast<double>(columns), [&](int64_t s, int64_t e) {
                    for (int64_t r = s; r < e; r++) {
                        int64_t c = r / kernel, k3 = r % kernel;
                        int64_t kd = k3 / (t.kernel[1] * t.kernel[2]), kh = k3 / t.kernel[2] % t.kernel[1], kw = k3 % t.kernel[2];
                        int64_t shift = kw * t.dilations[2] - t.pads[4];
                        int64_t first = std::min(perRow, shift < 0 ? (-shift + step - 1) / step : 0);
                        int64_t last = std::max(first, width - shift <= 0 ? 0 : std::min(perRow, (width - shift - 1) / step + 1));
                        float *to = patches.data() + r * columns;
                        for (int64_t l = from; l < from + count; l++, to += perRow) {
                            int64_t z = l / so[1] * t.strides[0] + kd * t.dilations[0] - t.pads[0];
                            int64_t y = l % so[1] * t.strides[1] + kh * t.dilations[1] - t.pads[2];
                            if (z < 0 || z >= si[0] || y < 0 || y >= si[1]) {
                                std::fill(to, to + perRow, 0.f);
                                continue;
                            }
                            const float *line = p + c * size + (z * si[1] + y) * width + shift;
                            std::fill(to, to + first, 0.f);
                            if (step == 1) std::copy(line + first, line + last, to + first);
                            else for (int64_t i = first; i < last; i++) to[i] = line[i * step];
                            std::fill(to + last, to + perRow, 0.f);
                        }
                    }
                });
                gemm(cout, columns, rows, f, rows, patches.data(), columns, q + from * perRow, points);
            }
        }
    }
    if (bias) for (int64_t c = 0; c < batch * outs; c++) {
        float v = bias.data<float>()[bias.count() == 1 ? 0 : c % outs];
        vDSP_vsadd(dst + c * points, 1, &v, dst + c * points, 1, static_cast<vDSP_Length>(points));
    }
    return out;
}

Tensor convTranspose(const Tensor &x, const Tensor &w, const Tensor &bias, const Window &window, int64_t groups, const Shape &outs) {
    size_t n = x.rank() < 2 ? 0 : x.rank() - 2;
    if (w.rank() != x.rank() || outs.size() != n) fail("a transposed convolution's weight has the wrong rank");
    Window win = window;
    win.kernel.assign(w.shape.begin() + 2, w.shape.end());
    checkWindow(win, n);
    int64_t batch = x.shape[0], in = x.shape[1], cout = w.shape[1];
    if (groups < 1 || in % groups || w.shape[0] != in) fail("a transposed convolution's channels don't match");
    int64_t channels, cin = in / groups;
    if (__builtin_mul_overflow(cout, groups, &channels)) fail("a transposed convolution has too many channels");
    if (bias && bias.count() != channels && bias.count() != 1) fail("a transposed convolution's bias has the wrong size");
    Shape shape{batch, channels};
    shape.insert(shape.end(), outs.begin(), outs.end());
    Tensor out(DT::F32, shape);
    if (!out.count() || !x.count()) return out;
    Window t = three(win);
    Shape si = spatial(x.shape), so = spatial(shape);
    int64_t size = si[0] * si[1] * si[2], points = so[0] * so[1] * so[2], kernel = t.kernel[0] * t.kernel[1] * t.kernel[2];
    // Each input point's contribution for every kernel element, then added into place
    Tensor turned = transpose(w.reshaped({groups, cin, cout * kernel}), {0, 2, 1});
    std::vector<float> patches(static_cast<size_t>(countOf({cout, kernel, size})));
    for (int64_t b = 0; b < batch; b++) for (int64_t g = 0; g < groups; g++) {
        gemm(cout * kernel, size, cin, turned.data<float>() + g * cout * kernel * cin, cin,
             x.data<float>() + (b * in + g * cin) * size, size, patches.data(), size);
        parallel(cout, static_cast<double>(kernel * size), [&](int64_t s, int64_t e) {
            for (int64_t c = s; c < e; c++) {
                float *q = out.data<float>() + (b * channels + g * cout + c) * points;
                const float *p = patches.data() + c * kernel * size;
                for (int64_t kd = 0; kd < t.kernel[0]; kd++) for (int64_t kh = 0; kh < t.kernel[1]; kh++) for (int64_t kw = 0; kw < t.kernel[2]; kw++)
                    for (int64_t d = 0; d < si[0]; d++) for (int64_t h = 0; h < si[1]; h++, p += si[2]) {
                        int64_t z = d * t.strides[0] + kd * t.dilations[0] - t.pads[0], y = h * t.strides[1] + kh * t.dilations[1] - t.pads[2];
                        if (z < 0 || z >= so[0] || y < 0 || y >= so[1]) continue;
                        float *to = q + (z * so[1] + y) * so[2];
                        for (int64_t i = 0; i < si[2]; i++) {
                            int64_t at = i * t.strides[2] + kw * t.dilations[2] - t.pads[4];
                            if (at >= 0 && at < so[2]) to[at] += p[i];
                        }
                    }
            }
        });
    }
    if (bias) for (int64_t c = 0; c < batch * channels; c++) {
        float v = bias.data<float>()[bias.count() == 1 ? 0 : c % channels];
        vDSP_vsadd(out.data<float>() + c * points, 1, &v, out.data<float>() + c * points, 1, static_cast<vDSP_Length>(points));
    }
    return out;
}

Tensor pool(const Tensor &x, Pool kind, const Window &window, const Shape &outs, bool excludePadding) {
    size_t n = x.rank() < 2 ? 0 : x.rank() - 2;
    checkWindow(window, n);
    if (outs.size() != n) fail("a pooling's output has the wrong rank");
    Shape shape{x.shape[0], x.shape[1]};
    shape.insert(shape.end(), outs.begin(), outs.end());
    Tensor out(DT::F32, shape);
    if (!out.count()) return out;
    Window t = three(window);
    Shape si = spatial(x.shape), so = spatial(shape);
    int64_t size = si[0] * si[1] * si[2], points = so[0] * so[1] * so[2];
    double kernel = static_cast<double>(t.kernel[0]) * static_cast<double>(t.kernel[1]) * static_cast<double>(t.kernel[2]);
    // The part of each window that is inside the input, along one dimension. An average that
    // counts the padding counts as much of it after the input as there is before (measured).
    struct Span { int64_t first, last, counted; };
    std::vector<Span> spans[3];
    for (size_t i = 0; i < 3; i++) for (int64_t o = 0; o < so[i]; o++) {
        int64_t at = o * t.strides[i] - t.pads[2 * i], d = t.dilations[i];
        int64_t first = at < 0 ? (-at + d - 1) / d : 0;
        int64_t last = si[i] - at <= 0 ? 0 : std::min(t.kernel[i], (si[i] - at - 1) / d + 1);
        int64_t room = si[i] + t.pads[2 * i] - at;
        spans[i].push_back({first, std::max(first, last), room <= 0 ? 0 : std::min(t.kernel[i], (room - 1) / d + 1)});
    }
    parallel(shape[0] * shape[1], static_cast<double>(points) * kernel, [&](int64_t s, int64_t e) {
        for (int64_t c = s; c < e; c++) {
            const float *p = x.data<float>() + c * size;
            float *q = out.data<float>() + c * points;
            for (int64_t d = 0; d < so[0]; d++) for (int64_t h = 0; h < so[1]; h++) for (int64_t w = 0; w < so[2]; w++) {
                Span a = spans[0][static_cast<size_t>(d)], b = spans[1][static_cast<size_t>(h)], r = spans[2][static_cast<size_t>(w)];
                float most = -INFINITY;
                double sum = 0;
                for (int64_t i = a.first; i < a.last; i++) for (int64_t j = b.first; j < b.last; j++) {
                    int64_t z = d * t.strides[0] - t.pads[0] + i * t.dilations[0], y = h * t.strides[1] - t.pads[2] + j * t.dilations[1];
                    const float *line = p + (z * si[1] + y) * si[2] + w * t.strides[2] - t.pads[4];
                    if (kind == Pool::Max) for (int64_t l = r.first; l < r.last; l++) most = std::max(most, line[l * t.dilations[2]]);
                    else if (kind == Pool::Average) for (int64_t l = r.first; l < r.last; l++) sum += line[l * t.dilations[2]];
                    else for (int64_t l = r.first; l < r.last; l++) sum += static_cast<double>(line[l * t.dilations[2]]) * line[l * t.dilations[2]];
                }
                double inside = static_cast<double>((a.last - a.first) * (b.last - b.first) * (r.last - r.first));
                *q++ = kind == Pool::Max ? most : kind == Pool::L2 ? static_cast<float>(sqrt(sum))
                    : static_cast<float>(sum / std::max(1.0, excludePadding ? inside : static_cast<double>(a.counted * b.counted * r.counted)));
            }
        }
    });
    return out;
}

Tensor lrn(const Tensor &x, int64_t size, float alpha, float beta, float k) {
    if (x.rank() < 3 || size < 1) fail("local response normalization needs channels and a size");
    int64_t channels = x.shape[1], inner = countOf(Shape(x.shape.begin() + 2, x.shape.end()));
    Tensor out(DT::F32, x.shape);
    int64_t before = (size - 1) / 2, after = size - 1 - before;
    for (int64_t n = 0; n < x.shape[0]; n++) {
        const float *p = x.data<float>() + n * channels * inner;
        float *q = out.data<float>() + n * channels * inner;
        parallel(channels, static_cast<double>(inner * 16), [&](int64_t s, int64_t e) {
            std::vector<float> sum(static_cast<size_t>(inner));
            for (int64_t c = s; c < e; c++) {
                std::fill(sum.begin(), sum.end(), 0.f);
                for (int64_t o = std::max<int64_t>(0, c - before); o <= std::min(channels - 1, c + after); o++)
                    for (int64_t i = 0; i < inner; i++) sum[static_cast<size_t>(i)] += p[o * inner + i] * p[o * inner + i];
                for (int64_t i = 0; i < inner; i++)
                    q[c * inner + i] = p[c * inner + i] * powf(k + alpha / static_cast<float>(size) * sum[static_cast<size_t>(i)], -beta);
            }
        });
    }
    return out;
}

static double position(const std::string &mode, double x, double length, double out) {
    if (mode == "STRICT_ALIGN_CORNERS" || mode == "ALIGN_CORNERS")
        return out == 1 ? (mode == "ALIGN_CORNERS" ? (length - 1) / 2 : 0) : x * (length - 1) / (out - 1);
    if (mode == "DEFAULT") return x * length / out;
    if (mode == "OFFSET_CORNERS") return (0.5 + x) * std::max(1.0, length - 1) / out;
    if (mode == "UNALIGN_CORNERS") return (x + 0.5) * length / out - 0.5;
    fail("the sampling mode '%s' isn't supported", mode.c_str());
}
static void checkSizes(int64_t in, int64_t out) {
    if (in < 1 || out < 1 || in > INT32_MAX || out > INT32_MAX) fail("an image can't be resized from %lld to %lld", in, out);
}
Line lineWithin(const std::string &mode, int64_t in, int64_t out, double first, double last, bool outside) {
    checkSizes(in, out);
    Line l;
    for (int64_t i = 0; i < out; i++) {
        double at = first + position(mode, static_cast<double>(i), last - first + 1, static_cast<double>(out));
        // (measured: Apple's takes the whole axis, not the part, for the last position here)
        if (mode == "DEFAULT") at = out == 1 ? first : first + static_cast<double>(i) * (last - first + 1 - static_cast<double>(in) / static_cast<double>(out)) / static_cast<double>(out - 1);
        bool gone = !(at >= 0 && at <= static_cast<double>(in - 1));
        at = std::clamp(at != at ? 0 : at, 0.0, static_cast<double>(in - 1));
        auto a = static_cast<int32_t>(at);
        l.a.push_back(gone && outside ? -1 : a);
        l.b.push_back(std::min(a + 1, static_cast<int32_t>(in - 1)));
        l.t.push_back(static_cast<float>(at - a));
    }
    return l;
}
Line line(const std::string &mode, int64_t in, int64_t out) { return lineWithin(mode, in, out, 0, static_cast<double>(in - 1), false); }
Line nearest(int64_t in, int64_t out) {
    checkSizes(in, out);
    Line l;
    for (int64_t i = 0; i < out; i++) {
        auto a = static_cast<int32_t>((2 * i + 1) * in / (2 * out));      // the sample whose centre is nearest
        l.a.push_back(a);
        l.b.push_back(a);
        l.t.push_back(0);
    }
    return l;
}

Tensor resize(const Tensor &x, const Line &rows, const Line &columns) {
    if (x.rank() < 2) fail("an image needs two dimensions");
    int64_t h = x.dim(-2), w = x.dim(-1), images = h && w ? x.count() / (h * w) : 0;
    auto oh = static_cast<int64_t>(rows.t.size()), ow = static_cast<int64_t>(columns.t.size());
    Shape shape = x.shape;
    shape[shape.size() - 2] = oh;
    shape[shape.size() - 1] = ow;
    Tensor out(DT::F32, shape);
    parallel(images, static_cast<double>(oh * ow * 4), [&](int64_t s, int64_t e) {
        for (int64_t i = s; i < e; i++) {
            const float *p = x.data<float>() + i * h * w;
            float *q = out.data<float>() + i * oh * ow;
            for (size_t r = 0; r < rows.t.size(); r++) {
                const float *a = p + rows.a[r] * w, *b = p + rows.b[r] * w;
                float t = rows.t[r];
                for (size_t c = 0; c < columns.t.size(); c++) {
                    float u = columns.t[c];
                    float top = a[columns.a[c]] + u * (a[columns.b[c]] - a[columns.a[c]]);
                    float low = b[columns.a[c]] + u * (b[columns.b[c]] - b[columns.a[c]]);
                    *q++ = t == 0 ? (u == 0 ? a[columns.a[c]] : top) : top + t * (low - top);
                }
            }
        }
    });
    return out;
}

// One step's gates: g[b, gates * h] = x wx' + h wh' + bias
static void gates(const float *x, const Tensor &h, const Recurrent &r, int64_t b, int64_t i, std::vector<float> &wx,
                  std::vector<float> &wh, Tensor &g) {
    int64_t n = r.wx.shape[0], hidden = r.wh.shape[1];
    std::vector<float> more(static_cast<size_t>(b * n));
    gemm(b, n, i, x, i, wx.data(), n, g.data<float>(), n);
    gemm(b, n, hidden, h.data<float>(), hidden, wh.data(), n, more.data(), n);
    float *q = g.data<float>();
    const float *bias = r.bias ? r.bias.data<float>() : nullptr;
    for (int64_t o = 0; o < b; o++) for (int64_t j = 0; j < n; j++) q[o * n + j] += more[static_cast<size_t>(o * n + j)] + (bias ? bias[j] : 0);
}

struct Layout { int64_t s, b, i, h; std::vector<float> wx, wh; };
static Layout prepare(const Tensor &x, const Recurrent &r, const Tensor &h, int64_t count, Tensor &every) {
    if (x.rank() != 3 || r.wx.rank() != 2 || r.wh.rank() != 2) fail("a recurrent layer's inputs have the wrong rank");
    int64_t hidden = r.wh.shape[1];
    if (r.wx.shape[0] != hidden * count || r.wh.shape[0] != hidden * count || r.wx.shape[1] != x.shape[2])
        fail("a recurrent layer's weights don't match its input");
    if (r.bias && r.bias.count() != hidden * count) fail("a recurrent layer's bias has the wrong size");
    if (r.inputBias && r.inputBias.count() != hidden * count) fail("a recurrent layer's input bias has the wrong size");
    if (h.shape != Shape{x.shape[1], hidden}) fail("a recurrent layer's state has the wrong shape");
    every = Tensor(DT::F32, {x.shape[0], x.shape[1], hidden});
    Layout l{x.shape[0], x.shape[1], x.shape[2], hidden, {}, {}};
    auto turn = [](const Tensor &w, std::vector<float> &to) {
        Tensor t = transpose(w, {1, 0});
        to.assign(t.data<float>(), t.data<float>() + t.count());
    };
    turn(r.wx, l.wx);
    turn(r.wh, l.wh);
    return l;
}

void lstm(const Tensor &x, const Recurrent &r, Tensor &h, Tensor &c, Tensor &every) {
    Layout l = prepare(x, r, h, 4, every);
    if (c.shape != h.shape) fail("an LSTM's cell state has the wrong shape");
    if (r.peephole && r.peephole.count() != 3 * l.h) fail("an LSTM's peephole has the wrong size");
    const float *peep = r.peephole ? r.peephole.data<float>() : nullptr;
    h = h.copy();
    c = c.copy();
    Tensor g(DT::F32, {l.b, 4 * l.h});
    auto bound = [&](float v) { return std::clamp(v, -r.limit, r.limit); };
    for (int64_t step = 0; step < l.s; step++) {
        int64_t t = r.reverse ? l.s - 1 - step : step;
        gates(x.data<float>() + t * l.b * l.i, h, r, l.b, l.i, l.wx, l.wh, g);
        for (int64_t b = 0; b < l.b; b++) {
            const float *p = g.data<float>() + b * 4 * l.h;
            float *hp = h.data<float>() + b * l.h, *cp = c.data<float>() + b * l.h;
            for (int64_t j = 0; j < l.h; j++) {
                // the order of the gates: input, forget, output, cell
                float vi = p[j], vf = p[l.h + j], vo = p[2 * l.h + j], vz = p[3 * l.h + j];
                if (peep) {
                    vi += peep[j] * cp[j];
                    vf += peep[l.h + j] * cp[j];
                }
                float forget = activation(r.gate, bound(vf)), take = activation(r.gate, bound(vi));
                float now = forget * cp[j] + take * activation(r.cell, bound(vz));
                now = std::clamp(now, -r.clip, r.clip);
                if (peep) vo += peep[2 * l.h + j] * now;
                cp[j] = now;
                hp[j] = activation(r.gate, bound(vo)) * activation(r.output, now);
            }
        }
        memcpy(every.data<float>() + t * l.b * l.h, h.data<float>(), h.bytes());
    }
}

void gru(const Tensor &x, const Recurrent &r, Tensor &h, Tensor &every) {
    Layout l = prepare(x, r, h, 3, every);
    h = h.copy();
    int64_t n = l.h;
    // the order of the gates: reset, output, update
    std::vector<float> wx = l.wx, wo(static_cast<size_t>(n * n));
    for (int64_t i = 0; i < n; i++) for (int64_t j = 0; j < n; j++) wo[static_cast<size_t>(i * n + j)] = l.wh[static_cast<size_t>(i * 3 * n + n + j)];
    std::vector<float> gated(static_cast<size_t>(l.b * n)), more(gated.size());
    Tensor g(DT::F32, {l.b, 3 * n});
    const float *bias = r.bias ? r.bias.data<float>() : nullptr;
    auto bound = [&](float v) { return std::clamp(v, -r.limit, r.limit); };
    for (int64_t step = 0; step < l.s; step++) {
        int64_t t = r.reverse ? l.s - 1 - step : step;
        const float *in = x.data<float>() + t * l.b * l.i;
        gates(in, h, r, l.b, l.i, l.wx, l.wh, g);
        std::vector<float> plain(static_cast<size_t>(l.b * 3 * n));
        gemm(l.b, 3 * n, l.i, in, l.i, wx.data(), 3 * n, plain.data(), 3 * n);
        float *hp = h.data<float>();
        const float *second = r.inputBias ? r.inputBias.data<float>() : nullptr;
        for (int64_t b = 0; b < l.b; b++) for (int64_t j = 0; j < n; j++) {
            float reset = activation(r.gate, bound(g.data<float>()[b * 3 * n + j] + (second ? second[j] : 0)));
            gated[static_cast<size_t>(b * n + j)] = r.after ? reset : reset * hp[b * n + j];
        }
        gemm(l.b, n, n, r.after ? hp : gated.data(), n, wo.data(), n, more.data(), n);
        for (int64_t b = 0; b < l.b; b++) for (int64_t j = 0; j < n; j++) {
            float o = more[static_cast<size_t>(b * n + j)] + (bias ? bias[n + j] : 0);
            if (r.after) o *= gated[static_cast<size_t>(b * n + j)];
            o += plain[static_cast<size_t>(b * 3 * n + n + j)] + (second ? second[n + j] : 0);
            float z = activation(r.gate, bound(g.data<float>()[b * 3 * n + 2 * n + j] + (second ? second[2 * n + j] : 0)));
            hp[b * n + j] = (1 - z) * activation(r.output, bound(o)) + z * hp[b * n + j];
        }
        memcpy(every.data<float>() + t * l.b * n, hp, h.bytes());
    }
}

void rnn(const Tensor &x, const Recurrent &r, Tensor &h, Tensor &every) {
    Layout l = prepare(x, r, h, 1, every);
    h = h.copy();
    Tensor g(DT::F32, {l.b, l.h});
    auto bound = [&](float v) { return std::clamp(v, -r.limit, r.limit); };
    for (int64_t step = 0; step < l.s; step++) {
        int64_t t = r.reverse ? l.s - 1 - step : step;
        gates(x.data<float>() + t * l.b * l.i, h, r, l.b, l.i, l.wx, l.wh, g);
        for (int64_t j = 0; j < l.b * l.h; j++) h.data<float>()[j] = activation(r.output, bound(g.data<float>()[j]));
        memcpy(every.data<float>() + t * l.b * l.h, h.data<float>(), h.bytes());
    }
}

std::vector<int32_t> suppress(const float *boxes, const float *scores, int64_t n, int64_t k, float iou, float score,
                              int64_t limit, bool perClass) {
    struct Best { float score; int32_t box; int64_t kind; };
    std::vector<Best> best;
    for (int64_t i = 0; i < n; i++) {
        Best b{-INFINITY, static_cast<int32_t>(i), 0};
        for (int64_t c = 0; c < k; c++) if (scores[i * k + c] > b.score) b = {scores[i * k + c], static_cast<int32_t>(i), c};
        if (b.score >= score) best.push_back(b);
    }
    std::stable_sort(best.begin(), best.end(), [](const Best &a, const Best &b) { return a.score > b.score; });
    auto overlap = [&](int32_t a, int32_t b) {
        const float *p = boxes + a * 4, *q = boxes + b * 4;
        float w = std::min(p[0] + p[2] / 2, q[0] + q[2] / 2) - std::max(p[0] - p[2] / 2, q[0] - q[2] / 2);
        float h = std::min(p[1] + p[3] / 2, q[1] + q[3] / 2) - std::max(p[1] - p[3] / 2, q[1] - q[3] / 2);
        float both = std::max(w, 0.f) * std::max(h, 0.f), all = p[2] * p[3] + q[2] * q[3] - both;
        return all > 0 ? both / all : 0;
    };
    std::vector<Best> kept;
    for (auto &b : best) {
        if (static_cast<int64_t>(kept.size()) >= limit) break;
        bool keep = true;
        for (auto &o : kept) if ((!perClass || o.kind == b.kind) && overlap(o.box, b.box) > iou) {
            keep = false;
            break;
        }
        if (keep) kept.push_back(b);
    }
    std::vector<int32_t> out;
    for (auto &b : kept) out.push_back(b.box);
    return out;
}

}  // namespace cm::k
