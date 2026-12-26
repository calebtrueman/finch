/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Reductions along the axes where the output has size 1. */
#include "internal.h"

typedef struct {
    bn_filter f;
    uint32_t function;
    float epsilon;
    View in, out, weights;
    bool weighted;
} Reduction;

static bool arg(uint32_t function) { return function == BNNSReduceFunctionArgMax || function == BNNSReduceFunctionArgMin; }

/* Reduces the n values v, each an input times its weight. */
static float reduce(const Reduction *l, const float *v, const float *w, size_t n) {
    float r = 0, count = 0, top = -INFINITY;
    size_t at = 0;
    switch (l->function) {
    case BNNSReduceFunctionMax: case BNNSReduceFunctionArgMax:
        for (size_t i = 1; i < n; i++)
            if (v[i] > v[at]) at = i;
        return arg(l->function) ? (float)at : v[at];
    case BNNSReduceFunctionMin: case BNNSReduceFunctionArgMin:
        for (size_t i = 1; i < n; i++)
            if (v[i] < v[at]) at = i;
        return arg(l->function) ? (float)at : v[at];
    case BNNSReduceFunctionMean: case BNNSReduceFunctionSum: case BNNSReduceFunctionLogSum: case BNNSReduceFunctionNone:
    case BNNSReduceFunctionMeanNonZero:
        for (size_t i = 0; i < n; i++) {
            r += v[i];
            count += w[i] != 0;
        }
        switch (l->function) {
        case BNNSReduceFunctionMean: return r / (float)n;
        case BNNSReduceFunctionLogSum: return logf(r);
        case BNNSReduceFunctionMeanNonZero:
            return !l->weighted ? r : count ? r / count : 0; /* without weights macOS only sums */
        default: return r;
        }
    case BNNSReduceFunctionSumSquare: case BNNSReduceFunctionL2Norm:
        for (size_t i = 0; i < n; i++) r += v[i] * v[i];
        return l->function == BNNSReduceFunctionL2Norm ? sqrtf(r) : r;
    case BNNSReduceFunctionSumLog:
        for (size_t i = 0; i < n; i++) r += logf(v[i] + l->epsilon);
        return r;
    case BNNSReduceFunctionL1Norm:
        for (size_t i = 0; i < n; i++) r += fabsf(v[i]);
        return r;
    case BNNSReduceFunctionLogicalOr:
        for (size_t i = 0; i < n; i++) r = r != 0 || v[i] != 0;
        return r;
    case BNNSReduceFunctionLogicalAnd:
        for (size_t i = 0; i < n; i++) count += v[i] != 0;
        return count == (float)n;
    case BNNSReduceFunctionLogSumExp:
        for (size_t i = 0; i < n; i++) top = fmaxf(top, v[i]);
        for (size_t i = 0; i < n; i++) r += expf(v[i] - top);
        return logf(r) + top;
    default:
        r = 1;
        for (size_t i = 0; i < n; i++) r *= v[i];
        return r;
    }
}

/* The derivative by v[i], given the output y. */
static float slope(const Reduction *l, const float *v, size_t n, float y, size_t i) {
    float r = 1;
    switch (l->function) {
    case BNNSReduceFunctionMax: case BNNSReduceFunctionMin: return v[i] == y;
    case BNNSReduceFunctionMean: return 1 / (float)n;
    case BNNSReduceFunctionSumSquare: return 2 * v[i];
    case BNNSReduceFunctionSumLog: return 1 / (v[i] + l->epsilon);
    case BNNSReduceFunctionL1Norm: return v[i] < 0 ? -1 : 1;
    case BNNSReduceFunctionL2Norm: return v[i] / y;
    case BNNSReduceFunctionLogSumExp: return expf(v[i] - y);
    case BNNSReduceFunctionLogSum: return expf(-y);
    case BNNSReduceFunctionProduct:
        for (size_t j = 0; j < n; j++)
            if (j != i) r *= v[j];
        return r;
    default: return 1;
    }
}

/* The elements that one output, at `at`, stands for; axis 0 is the fastest. */
static size_t collect(const View *in, const View *out, const size_t *at, const View *v, float *x) {
    size_t idx[BN_RANK] = {0}, n[BN_RANK], i = 0;
    for (int k = 0; k < in->rank; k++) n[k] = out->n[k] == 1 ? in->n[k] : 1;
    do {
        size_t o = 0;
        for (int k = 0; k < in->rank; k++) o += (at[k] + idx[k]) * v->s[k];
        x[i++] = bn_vget(v, o);
    } while (bn_next(idx, n, in->rank));
    return i;
}

static void spread(const View *in, const View *out, const size_t *at, const View *v, const float *x, float up, bool set) {
    size_t idx[BN_RANK] = {0}, n[BN_RANK], i = 0;
    for (int k = 0; k < in->rank; k++) n[k] = out->n[k] == 1 ? in->n[k] : 1;
    do {
        size_t o = 0;
        for (int k = 0; k < in->rank; k++) o += (at[k] + idx[k]) * v->s[k];
        bn_vput(v, o, x[i++] * up + (set ? 0 : bn_vget(v, o)));
    } while (bn_next(idx, n, in->rank));
}

static void ones(float *w, size_t n) {
    for (size_t i = 0; i < n; i++) w[i] = 1;
}

static int apply(bn_filter *f, size_t batch, const void *in, size_t in_stride, void *out, size_t out_stride) {
    Reduction *l = (Reduction *)f;
    if (!in || !out) return BN_FAIL;
    size_t n = bn_count(&l->in);
    if (!n) return 0;
    float *x = malloc(2 * n * sizeof(float));
    if (!x) return BN_FAIL;
    ones(x + n, n);
    for (size_t b = 0; b < batch; b++) {
        View vi = l->in, vo = l->out;
        bn_at(&vi, bn_step(in, vi.type, b * in_stride));
        bn_at(&vo, bn_step(out, vo.type, b * out_stride));
        size_t at[BN_RANK] = {0};
        do {
            size_t count = collect(&vi, &vo, at, &vi, x);
            if (l->weighted) collect(&vi, &vo, at, &l->weights, x + n);
            for (size_t i = 0; i < count; i++) x[i] *= x[n + i];
            float y = reduce(l, x, x + n, count);
            bn_put(vo.type, vo.p, bn_off(&vo, at), bn_is_float(vo.type) ? y : truncf(y), 1, 0);
        } while (bn_next(at, vo.n, vo.rank));
    }
    free(x);
    return 0;
}

static int backward(bn_filter *f, const bn_backward *b) {
    Reduction *l = (Reduction *)f;
    View dy, dx, dw;
    if (b->bias_delta || !b->out_delta || !bn_view(b->out_delta, &dy) || !dy.p || !bn_same_sizes(&dy, &l->out)) return BN_FAIL;
    bool want_x = b->in_delta != NULL, want_w = b->weights_delta != NULL;
    if (want_x && (!bn_view(b->in_delta, &dx) || !dx.p || !bn_same_sizes(&dx, &l->in))) return BN_FAIL;
    if (want_w && (!l->weighted || !bn_view(b->weights_delta, &dw) || !dw.p || !bn_same_sizes(&dw, &l->weights))) return BN_FAIL;
    bool needs_y = l->function == BNNSReduceFunctionMax || l->function == BNNSReduceFunctionMin || l->function == BNNSReduceFunctionL2Norm ||
        l->function == BNNSReduceFunctionLogSumExp || l->function == BNNSReduceFunctionLogSum;
    bool needs_x = l->function != BNNSReduceFunctionSum && l->function != BNNSReduceFunctionMean && l->function != BNNSReduceFunctionLogSum;
    if (arg(l->function) || l->function == BNNSReduceFunctionMeanNonZero || l->function == BNNSReduceFunctionLogicalOr || l->function == BNNSReduceFunctionLogicalAnd) return BN_FAIL;
    if ((needs_y && !b->out) || ((needs_x || want_w) && !b->in)) return BN_FAIL;
    size_t n = bn_count(&l->in);
    if (!n) return 0;
    float *x = calloc(5 * n, sizeof(float)), *w = x + n, *sx = w + n, *sw = sx + n, *v = sw + n;
    if (!x) return BN_FAIL;
    ones(w, n);
    for (size_t k = 0; k < b->batch; k++) {
        View vi = l->in, vo = l->out;
        bn_at(&vi, bn_step(b->in, vi.type, b->in ? k * b->in_stride : 0));
        bn_at(&vo, bn_step(b->out, vo.type, b->out ? k * b->out_stride : 0));
        bn_at(&dy, bn_step(b->out_delta->data, dy.type, k * b->out_delta_stride));
        if (want_x) bn_at(&dx, bn_step(b->in_delta->data, dx.type, k * b->in_delta_stride));
        size_t at[BN_RANK] = {0};
        do {
            size_t count = 1;
            for (int j = 0; j < vi.rank; j++) count *= vo.n[j] == 1 ? vi.n[j] : 1;
            if (b->in) collect(&vi, &vo, at, &vi, x);
            if (l->weighted) collect(&vi, &vo, at, &l->weights, w);
            float y = b->out ? bn_vget(&vo, bn_off(&vo, at)) : 0;
            for (size_t i = 0; i < count; i++) v[i] = x[i] * w[i];
            for (size_t i = 0; i < count; i++) {
                float d = slope(l, v, count, y, i);
                sx[i] = d * w[i];
                sw[i] = d * x[i];
            }
            float up = bn_vget(&dy, bn_off(&dy, at));
            if (want_x) spread(&vi, &vo, at, &dx, sx, up, !(b->in_delta->flags & BNNSNDArrayFlagBackpropAccumulate));
            if (want_w) spread(&vi, &vo, at, &dw, sw, up, k == 0 && !(b->weights_delta->flags & BNNSNDArrayFlagBackpropAccumulate));
        } while (bn_next(at, vo.n, vo.rank));
    }
    free(x);
    return 0;
}

static bool check(const BNNSLayerParametersReduction *p, Reduction *l) {
    if (!p || p->reduce_func > BNNSReduceFunctionLogSum) return false;
    if (!bn_view(&p->i_desc, &l->in) || !bn_view(&p->o_desc, &l->out) || l->in.rank != l->out.rank) return false;
    l->function = p->reduce_func;
    l->epsilon = p->epsilon;
    int reduced = 0;
    for (int k = 0; k < l->in.rank; k++) {
        if (l->out.n[k] != l->in.n[k] && l->out.n[k] != 1) return false;
        reduced += l->out.n[k] != l->in.n[k];
    }
    if (arg(l->function) && reduced > 1) return false;
    if (l->function == BNNSReduceFunctionNone && reduced) return false;
    l->weighted = p->w_desc.data != NULL;
    if (l->weighted && (!bn_view(&p->w_desc, &l->weights) || !bn_same_sizes(&l->weights, &l->in) || l->weights.type != l->in.type))
        return false;
    return bn_type_size(l->in.type) && bn_type_size(l->out.type);
}

BNNSFilter BNNSFilterCreateLayerReduction(const BNNSLayerParametersReduction *p, const BNNSFilterParameters *params) {
    Reduction l = {0};
    if (!check(p, &l) || l.function == BNNSReduceFunctionNone) return NULL;
    Reduction *made = bn_filter_new(sizeof *made, BN_REDUCTION, params);
    if (!made) return NULL;
    l.f = made->f;
    *made = l;
    made->f.apply = apply;
    made->f.backward = backward;
    return made;
}

int BNNSDirectApplyReduction(const BNNSLayerParametersReduction *p, const BNNSFilterParameters *params) {
    Reduction l = {0};
    if (!check(p, &l) || !p->i_desc.data || !p->o_desc.data) return BN_FAIL;
    return apply(&l.f, 1, p->i_desc.data, 0, p->o_desc.data, 0);
}
