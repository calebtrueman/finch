/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Batch, instance, layer and group normalization. They differ in which elements share a
 * mean and variance (a "cell") and in which share a scale and offset (a "parameter"), so
 * both are computed as an index per element and the rest is common.
 */
#include "internal.h"

typedef struct {
    bn_filter base;
    BNNSFilterType type;
    View in, out, beta, gamma, mean, variance;
    void *beta_copy, *gamma_copy;
    float momentum, epsilon;
    BNNSActivation activation;
    size_t groups, axis;
    /* What training leaves for the gradients: normalized inputs and 1 / deviation by cell */
    size_t batch;
    float *normalized, *inverse;
} Norm;

static size_t cells(const Norm *l) {
    const size_t *n = l->in.n;
    switch (l->type) {
    case BNNSLayerNorm: return l->axis == 0 ? 1 : l->axis == 1 ? n[2] : n[1] * n[2];
    case BNNSGroupNorm: return l->groups;
    default: return n[2];
    }
}

static size_t parameters(const Norm *l) {
    const size_t *n = l->in.n;
    if (l->type != BNNSLayerNorm) return n[2];
    return l->axis == 0 ? n[0] * n[1] * n[2] : l->axis == 1 ? n[0] * n[1] : n[0];
}

/* Batch normalization's cells are shared by the whole batch; the others' are per input. */
static size_t cell_of(const Norm *l, size_t b, size_t i) {
    const size_t *n = l->in.n;
    size_t c = i / (n[0] * n[1]), k = c;
    if (l->type == BNNSBatchNorm) return c;
    if (l->type == BNNSGroupNorm) k = c / (n[2] / l->groups);
    if (l->type == BNNSLayerNorm) k = l->axis == 0 ? 0 : l->axis == 1 ? c : i / n[0];
    return b * cells(l) + k;
}

static size_t parameter_of(const Norm *l, size_t i) {
    return l->type == BNNSLayerNorm ? i % parameters(l) : i / (l->in.n[0] * l->in.n[1]);
}

static void forget(Norm *l) {
    bn_filter_release(&l->base, l->normalized);
    bn_filter_release(&l->base, l->inverse);
    l->normalized = l->inverse = NULL;
    l->batch = 0;
}

static float *parameter_values(const View *v, size_t n, float missing) {
    float *p = malloc((n + 1) * sizeof(float));
    for (size_t i = 0; p && i < n; i++) p[i] = missing;
    if (p && v->p) bn_load(v, p);
    return p;
}

int BNNSNormalizationFilterApplyBatch(BNNSFilter filter, size_t batch_size, const void *in, size_t in_stride, void *out,
    size_t out_stride, bool training) {
    Norm *l = filter;
    if (!l || l->base.kind != BN_NORM || !in || !out) return BN_FAIL;
    if (batch_size > 1 && (!in_stride || !out_stride)) return BN_FAIL;
    if (!batch_size) return 0;
    size_t n = bn_count(&l->in), per = cells(l), all = l->type == BNNSBatchNorm ? per : per * batch_size, params = parameters(l);
    bool moves = l->type == BNNSBatchNorm || l->type == BNNSInstanceNorm;
    float *x = bn_filter_alloc(&l->base, batch_size * n * sizeof(float));
    float *inverse = bn_filter_alloc(&l->base, all * sizeof(float));
    double *sums = calloc(3 * all, sizeof(double)), *squares = sums + all, *counts = squares + all;
    float *gamma = parameter_values(&l->gamma, params, 1), *beta = parameter_values(&l->beta, params, 0);
    float *y = malloc(n * sizeof(float));
    bool ok = x && inverse && sums && gamma && beta && y;
    View vi = l->in, vo = l->out;
    for (size_t b = 0; ok && b < batch_size; b++) {
        bn_at(&vi, bn_step(in, vi.type, b * in_stride));
        bn_load(&vi, x + b * n);
        for (size_t i = 0; i < n; i++) {
            size_t c = cell_of(l, b, i);
            sums[c] += x[b * n + i];
            counts[c]++;
        }
    }
    for (size_t c = 0; ok && c < all; c++) /* a given variance or mean replaces only itself */
        sums[c] = !training && l->mean.p ? bn_vget(&l->mean, c % per * l->mean.s[0]) : sums[c] / counts[c];
    for (size_t b = 0; ok && b < batch_size; b++)
        for (size_t i = 0; i < n; i++) {
            size_t c = cell_of(l, b, i);
            double d = x[b * n + i] - sums[c];
            squares[c] += d * d;
        }
    for (size_t c = 0; ok && c < all; c++) {
        squares[c] /= counts[c];
        if (!training && l->variance.p) squares[c] = bn_vget(&l->variance, c % per * l->variance.s[0]);
        inverse[c] = 1 / sqrtf((float)squares[c] + l->epsilon);
    }
    /* The moving statistics take each cell in turn, instance normalization's input by input.
     * The variance they get is without the sample's bias. */
    for (size_t c = 0; ok && training && moves && c < all; c++) {
        double variance = counts[c] > 1 ? squares[c] * counts[c] / (counts[c] - 1) : squares[c];
        size_t m = c % per * l->mean.s[0], v = c % per * l->variance.s[0];
        float keep = l->momentum;
        if (l->mean.p) bn_vput(&l->mean, m, keep * bn_vget(&l->mean, m) + (1 - keep) * (float)sums[c]);
        if (l->variance.p) bn_vput(&l->variance, v, keep * bn_vget(&l->variance, v) + (1 - keep) * (float)variance);
    }
    for (size_t b = 0; ok && b < batch_size; b++) {
        for (size_t i = 0; i < n; i++) {
            size_t c = cell_of(l, b, i), p = parameter_of(l, i);
            float *v = x + b * n + i;
            *v = (float)(*v - sums[c]) * inverse[c];
            y[i] = *v * gamma[p] + beta[p];
        }
        bn_activate_n(&l->activation, y, n);
        bn_at(&vo, bn_step(out, vo.type, b * out_stride));
        bn_store(&vo, y);
    }
    if (ok && training) {
        forget(l);
        l->normalized = x, l->inverse = inverse, l->batch = batch_size;
        x = inverse = NULL;
    }
    free(sums), free(gamma), free(beta), free(y);
    bn_filter_release(&l->base, x), bn_filter_release(&l->base, inverse);
    return ok ? 0 : BN_FAIL;
}

static bool parameter_delta(const Norm *l, const Desc *d, View *v) {
    if (!d->data || !bn_is_float(d->data_type) || (d->flags & BNNSNDArrayFlagBackpropAccumulate) || !bn_view(d, v)) return false;
    if (l->type == BNNSLayerNorm && v->rank == 3) v->rank = 3 - (int)l->axis;
    return bn_contiguous(v) && bn_count(v) == parameters(l);
}

int BNNSNormalizationFilterApplyBackwardBatch(BNNSFilter filter, size_t batch_size, BNNSNDArrayDescriptor *in_delta,
    size_t in_delta_stride, const void *out, size_t out_stride, BNNSNDArrayDescriptor *out_delta, size_t out_delta_stride,
    BNNSNDArrayDescriptor *beta_delta, BNNSNDArrayDescriptor *gamma_delta) {
    Norm *l = filter;
    if (!l || l->base.kind != BN_NORM) return BN_FAIL;
    if (!batch_size) return 0;
    View vdy, vdx, vdb, vdg, vo = l->out;
    size_t n = bn_count(&l->in), params = parameters(l);
    bool active = l->activation.function != BNNSActivationFunctionIdentity;
    if (!l->normalized || l->batch < batch_size) return BN_FAIL; /* no training run before */
    if (!out_delta || !out_delta->data || !bn_is_float(out_delta->data_type) || !bn_view(out_delta, &vdy) || bn_count(&vdy) != n
        || !bn_contiguous(&vdy))
        return BN_FAIL;
    if (in_delta && (!in_delta->data || !bn_is_float(in_delta->data_type) || !bn_view(in_delta, &vdx) || bn_count(&vdx) != n
        || !bn_contiguous(&vdx)))
        return BN_FAIL;
    if (!l->beta.p != !beta_delta || !l->gamma.p != !gamma_delta) return BN_FAIL; /* all of them, in one call */
    if (beta_delta && !parameter_delta(l, beta_delta, &vdb)) return BN_FAIL;
    if (gamma_delta && !parameter_delta(l, gamma_delta, &vdg)) return BN_FAIL;
    if (active && (!out || !bn_backward_from_output(&l->activation))) return BN_FAIL;
    size_t total = l->type == BNNSBatchNorm ? cells(l) : cells(l) * batch_size;
    float *g = malloc(batch_size * n * sizeof(float)), *y = malloc(2 * n * sizeof(float)), *t = y + n;
    float *db = calloc(2 * params + 1, sizeof(float)), *dg = db + params;
    double *mean = calloc(3 * total, sizeof(double)), *along = mean + total, *counts = along + total;
    float *gamma = parameter_values(&l->gamma, params, 1);
    int r = g && y && db && mean && gamma ? 0 : BN_FAIL;
    for (size_t b = 0; !r && b < batch_size; b++) {
        float *dy = g + b * n;
        bn_at(&vdy, bn_step(out_delta->data, vdy.type, b * out_delta_stride));
        bn_load(&vdy, dy);
        if (active) {
            bn_at(&vo, bn_step(out, vo.type, b * out_stride));
            bn_load(&vo, y);
            bn_activate_backward(&l->activation, NULL, y, dy, t, n);
            memcpy(dy, t, n * sizeof(float));
        }
        for (size_t i = 0; i < n; i++) {
            size_t p = parameter_of(l, i), c = cell_of(l, b, i);
            float hat = l->normalized[b * n + i];
            db[p] += dy[i];
            dg[p] += dy[i] * hat;
            dy[i] *= gamma[p];
            mean[c] += dy[i];
            along[c] += dy[i] * hat;
            counts[c]++;
        }
    }
    for (size_t b = 0; !r && in_delta && b < batch_size; b++) {
        for (size_t i = 0; i < n; i++) {
            size_t c = cell_of(l, b, i);
            t[i] = (float)(g[b * n + i] - mean[c] / counts[c] - l->normalized[b * n + i] * along[c] / counts[c]) * l->inverse[c];
        }
        bn_at(&vdx, bn_step(in_delta->data, vdx.type, b * in_delta_stride));
        bn_store_delta(in_delta, &vdx, t);
    }
    if (!r && beta_delta) bn_store(&vdb, db);
    if (!r && gamma_delta) bn_store(&vdg, dg);
    free(g), free(y), free(db), free(mean), free(gamma);
    return r;
}

static void norm_destroy(bn_filter *f) {
    Norm *l = (Norm *)f;
    forget(l);
    bn_filter_release(f, l->beta_copy);
    bn_filter_release(f, l->gamma_copy);
}

/* A CHW image with adjacent pixels, or a vector as an image of that many channels. */
static bool image(const Desc *d, View *v) {
    if (!bn_view(d, v) || (d->layout != BNNSDataLayoutImageCHW && v->rank != 1) || !bn_is_float(v->type)) return false;
    if (v->rank == 1) {
        v->rank = 3;
        v->n[2] = v->n[0], v->s[2] = v->s[0];
        v->n[0] = v->n[1] = v->s[0] = v->s[1] = 1;
    }
    return v->s[0] == 1 && bn_count(v);
}

/* Layer normalization's parameters are laid out as the input is; only the axes it runs over count. */
static bool parameter(const Norm *l, const BNNSLayerParametersNormalization *p, const Desc *d, View *v) {
    if (!d->data) return true;
    if (!bn_view(d, v) || !bn_is_float(v->type)) return false;
    if (l->type != BNNSLayerNorm) return v->n[0] == l->in.n[2];
    if (d->layout != p->i_desc.layout) return false;
    if (v->rank == 1) return v->n[0] == l->in.n[2];
    v->rank = 3 - (int)l->axis;
    return !memcmp(v->n, l->in.n, sizeof(size_t) * (size_t)v->rank);
}

BNNSFilter BNNSFilterCreateLayerNormalization(BNNSFilterType normType, const BNNSLayerParametersNormalization *p,
    const BNNSFilterParameters *params) {
    if (!p || normType < BNNSBatchNorm || normType > BNNSGroupNorm) return NULL;
    Norm c = {.type = normType, .momentum = p->momentum, .epsilon = p->epsilon, .activation = p->activation,
        .groups = p->num_groups, .axis = p->normalization_axis};
    if (!image(&p->i_desc, &c.in) || !image(&p->o_desc, &c.out) || !bn_same_sizes(&c.in, &c.out)) return NULL;
    if (!bn_activation_elementwise(c.activation.function)) return NULL;
    bool moves = normType == BNNSBatchNorm || normType == BNNSInstanceNorm;
    if (!(p->momentum >= 0 && p->momentum <= 1)) return NULL;
    if (normType == BNNSLayerNorm && c.axis > 2) return NULL;
    if (normType == BNNSGroupNorm && (!c.groups || c.in.n[2] % c.groups)) return NULL;
    size_t channels = c.in.n[2];
    if (!parameter(&c, p, &p->beta_desc, &c.beta) || !parameter(&c, p, &p->gamma_desc, &c.gamma)) return NULL;
    if (p->beta_desc.data && p->gamma_desc.data && c.beta.type != c.gamma.type) return NULL;
    if (moves && p->moving_mean_desc.data
        && (!bn_view(&p->moving_mean_desc, &c.mean) || c.mean.type != BN_F32 || c.mean.n[0] != channels)) return NULL;
    if (moves && p->moving_variance_desc.data
        && (!bn_view(&p->moving_variance_desc, &c.variance) || c.variance.type != BN_F32 || c.variance.n[0] != channels)) return NULL;
    Norm *l = bn_filter_new(sizeof *l, BN_NORM, params);
    if (!l) return NULL;
    c.base = l->base;
    c.base.destroy = norm_destroy;
    *l = c;
    Desc beta = p->beta_desc, gamma = p->gamma_desc;
    if (!bn_filter_keep(&l->base, &beta, &l->beta_copy) || !bn_filter_keep(&l->base, &gamma, &l->gamma_copy)) {
        BNNSFilterDestroy(l);
        return NULL;
    }
    l->beta.p = beta.data;
    l->gamma.p = gamma.data;
    return l;
}
