/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Layers that move elements rather than compute with them: padding, permute, embedding and dropout. */
#include "internal.h"

/* The view of a gradient that must look like `like`. */
static bool delta_view(const Desc *d, const View *like, View *v) {
    return d && d->data && bn_is_float(d->data_type) && bn_view(d, v) && bn_same_sizes(v, like);
}

/* Padding */

typedef struct {
    bn_filter base;
    View in, out;
    size_t before[BN_RANK];
    BNNSPaddingMode mode;
    uint32_t value;
} Padding;

/* Where in the input an output element comes from; false in a constant's area. */
static bool padding_source(const Padding *l, const size_t *o, size_t *i) {
    for (int k = 0; k < l->in.rank; k++) {
        ptrdiff_t at = (ptrdiff_t)o[k] - (ptrdiff_t)l->before[k], n = (ptrdiff_t)l->in.n[k];
        int odd = l->mode == BNNSPaddingModeReflect;
        if ((at < 0 || at >= n) && l->mode == BNNSPaddingModeConstant) return false;
        if (at < 0) at = -at - !odd;
        else if (at >= n) at = 2 * n - 1 - at - odd;
        i[k] = (size_t)at;
    }
    return true;
}

static int padding_apply(bn_filter *f, size_t batch, const void *in, size_t in_stride, void *out, size_t out_stride) {
    Padding *l = (Padding *)f;
    if (!in || (batch > 1 && (!in_stride || !out_stride))) return BN_FAIL;
    size_t bytes = bn_type_size(l->in.type);
    int64_t value = (int32_t)l->value; /* the first bytes are the element, extended for wider types */
    if (!bn_count(&l->out)) return 0;
    for (size_t b = 0; b < batch; b++) {
        const uint8_t *x = bn_step(in, l->in.type, b * in_stride);
        uint8_t *y = (uint8_t *)bn_step(out, l->out.type, b * out_stride);
        size_t o[BN_RANK] = {0}, i[BN_RANK];
        do memcpy(y + bn_off(&l->out, o) * bytes,
            padding_source(l, o, i) ? (const void *)(x + bn_off(&l->in, i) * bytes) : &value, bytes);
        while (bn_next(o, l->out.n, l->out.rank));
    }
    return 0;
}

static int padding_backward(bn_filter *f, const bn_backward *b) {
    Padding *l = (Padding *)f;
    View vdx, vdy;
    if (!delta_view(b->in_delta, &l->in, &vdx) || !delta_view(b->out_delta, &l->out, &vdy) || b->bias_delta) return BN_FAIL;
    if (b->batch > 1 && (!b->in_delta_stride || !b->out_delta_stride)) return BN_FAIL;
    size_t nx = bn_count(&l->in);
    float *dx = malloc((nx + 1) * sizeof *dx);
    if (!dx) return BN_FAIL;
    for (size_t k = 0; k < b->batch && bn_count(&l->out); k++) {
        bn_at(&vdx, bn_step(b->in_delta->data, vdx.type, k * b->in_delta_stride));
        bn_at(&vdy, bn_step(b->out_delta->data, vdy.type, k * b->out_delta_stride));
        memset(dx, 0, nx * sizeof *dx);
        size_t o[BN_RANK] = {0}, i[BN_RANK];
        do {
            if (!padding_source(l, o, i)) continue;
            size_t at = 0;
            for (int a = l->in.rank; a-- > 0;) at = at * l->in.n[a] + i[a];
            dx[at] += bn_vget(&vdy, bn_off(&vdy, o));
        } while (bn_next(o, l->out.n, l->out.rank));
        bn_store_delta(b->in_delta, &vdx, dx);
    }
    free(dx);
    return 0;
}

BNNSFilter BNNSFilterCreateLayerPadding(const BNNSLayerParametersPadding *p, const BNNSFilterParameters *params) {
    View in, out;
    if (!p || !bn_view(&p->i_desc, &in) || !bn_view(&p->o_desc, &out)) return NULL;
    if (in.rank > 4 || in.rank != out.rank || p->padding_mode > BNNSPaddingModeSymmetric) return NULL;
    if (bn_first_major(p->i_desc.layout) || p->i_desc.layout == BNNSDataLayoutRowMajorMatrix) return NULL;
    if (in.type != out.type || !(bn_is_float(in.type) || bn_is_int(in.type))) return NULL;
    for (int k = 0; k < in.rank; k++) {
        size_t before = p->padding_size[k][0], after = p->padding_size[k][1], most = before > after ? before : after;
        if (in.n[k] + before + after != out.n[k]) return NULL;
        if (p->padding_mode != BNNSPaddingModeConstant && most
            && most + (p->padding_mode == BNNSPaddingModeReflect) > in.n[k]) return NULL;
    }
    Padding *l = bn_filter_new(sizeof *l, BN_PADDING, params);
    if (!l) return NULL;
    l->base.apply = padding_apply;
    l->base.backward = padding_backward;
    l->in = in;
    l->out = out;
    l->mode = p->padding_mode;
    l->value = p->padding_value;
    for (int k = 0; k < in.rank; k++) l->before[k] = p->padding_size[k][0];
    return l;
}

/* Permute */

typedef struct {
    bn_filter base;
    View in, out;
    size_t axis[BN_RANK]; /* the input's for each of the output's */
} Permute;

/* The input's (or its gradient's) axes in the output's order. */
static View permuted(const Permute *l, const View *v) {
    View w = *v;
    for (int k = 0; k < v->rank; k++) w.n[k] = v->n[l->axis[k]], w.s[k] = v->s[l->axis[k]];
    return w;
}

static int permute_apply(bn_filter *f, size_t batch, const void *in, size_t in_stride, void *out, size_t out_stride) {
    Permute *l = (Permute *)f;
    if (!in) return BN_FAIL;
    View from = permuted(l, &l->in), to = l->out;
    int r = 0;
    for (size_t b = 0; b < batch && !r; b++) {
        bn_at(&from, bn_step(in, from.type, b * in_stride));
        bn_at(&to, bn_step(out, to.type, b * out_stride));
        r = bn_copy(&to, &from);
    }
    return r;
}

static int permute_backward(bn_filter *f, const bn_backward *b) {
    Permute *l = (Permute *)f;
    View vdx, vdy;
    if (!delta_view(b->in_delta, &l->in, &vdx) || !delta_view(b->out_delta, &l->out, &vdy)) return BN_FAIL;
    if (b->in_delta->data == b->out_delta->data) return BN_FAIL;
    View to = permuted(l, &vdx);
    float *t = malloc((bn_count(&vdy) + 1) * sizeof *t);
    if (!t) return BN_FAIL;
    for (size_t k = 0; k < b->batch; k++) {
        bn_at(&to, bn_step(b->in_delta->data, vdx.type, k * b->in_delta_stride));
        bn_at(&vdy, bn_step(b->out_delta->data, vdy.type, k * b->out_delta_stride));
        bn_load(&vdy, t);
        bn_store_delta(b->in_delta, &to, t);
    }
    free(t);
    return 0;
}

int BNNSPermuteFilterApplyBackwardBatch(BNNSFilter filter, size_t batch_size, BNNSNDArrayDescriptor *in_delta,
    size_t in_delta_stride, const BNNSNDArrayDescriptor *out_delta, size_t out_delta_stride) {
    bn_filter *f = filter;
    if (!f || f->kind != BN_PERMUTE) return BN_FAIL;
    return permute_backward(f, &(bn_backward){.batch = batch_size, .in_delta = in_delta, .in_delta_stride = in_delta_stride,
        .out_delta = out_delta, .out_delta_stride = out_delta_stride});
}

BNNSFilter BNNSFilterCreateLayerPermute(const BNNSLayerParametersPermute *p, const BNNSFilterParameters *params) {
    View in, out;
    if (!p || !bn_view(&p->i_desc, &in) || !bn_view(&p->o_desc, &out) || in.rank != out.rank) return NULL;
    if (!bn_convertible(in.type, out.type)) return NULL;
    unsigned seen = 0;
    for (int k = 0; k < in.rank; k++) {
        size_t a = p->permutation[k];
        if (a >= (size_t)in.rank || (seen & 1u << a) || out.n[k] != in.n[a]) return NULL;
        seen |= 1u << a;
    }
    Permute *l = bn_filter_new(sizeof *l, BN_PERMUTE, params);
    if (!l) return NULL;
    l->base.apply = permute_apply;
    l->base.backward = permute_backward;
    l->in = in;
    l->out = out;
    memcpy(l->axis, p->permutation, sizeof(size_t) * (size_t)in.rank);
    return l;
}

/* Embedding: the output's first axes are an item's, its last ones the input's. */

enum { BAD_INDEX = -1005 };

typedef struct {
    bn_filter base;
    View in, out, dictionary;
    size_t padding;
    float max_norm, norm_type;
    bool by_frequency;
} Embedding;

/* The first `rank` axes of v. */
static View first_axes(View v, int rank) {
    v.rank = rank;
    return v;
}

/* Negative indices count from the end. */
static bool item_at(const Embedding *l, const void *in, size_t i, size_t *at) {
    int64_t n = (int64_t)l->dictionary.n[l->dictionary.rank - 1], x = bn_get_int(l->in.type, in, i);
    if (x < 0 && l->in.type != BNNSDataTypeUInt64) x += n;
    *at = (size_t)x;
    return x >= 0 && x < n;
}

/* Scales an item, in the client's dictionary, to the largest norm allowed. */
static void renormalize(const Embedding *l, const View *item) {
    size_t i[BN_RANK] = {0};
    double p = l->norm_type == 0 ? 2 : l->norm_type, norm = 0;
    do {
        double x = fabs(bn_vget(item, bn_off(item, i)));
        norm = isinf(p) ? fmax(norm, x) : norm + pow(x, p);
    } while (bn_next(i, item->n, item->rank));
    if (!isinf(p)) norm = pow(norm, 1 / p);
    if (!(norm > l->max_norm)) return;
    do {
        size_t o = bn_off(item, i);
        bn_vput(item, o, (float)(bn_vget(item, o) * (l->max_norm / norm)));
    } while (bn_next(i, item->n, item->rank));
}

static int embedding_apply(bn_filter *f, size_t batch, const void *in, size_t in_stride, void *out, size_t out_stride) {
    Embedding *l = (Embedding *)f;
    int rank = l->dictionary.rank - 1;
    if (!in || !l->dictionary.p) return BN_FAIL;
    if (!bn_count(&l->out)) return 0;
    for (size_t b = 0; b < batch; b++) {
        const void *x = bn_step(in, l->in.type, b * in_stride);
        size_t i[BN_RANK] = {0}, at;
        do {
            if (!item_at(l, x, bn_off(&l->in, i), &at)) return BAD_INDEX;
            View from = first_axes(l->dictionary, rank), to = first_axes(l->out, rank);
            size_t o = b * out_stride;
            for (int k = 0; k < l->in.rank; k++) o += i[k] * l->out.s[rank + k];
            bn_at(&to, bn_step(out, to.type, o));
            bn_at(&from, bn_step(from.p, from.type, at * l->dictionary.s[rank]));
            if (at == l->padding) {
                size_t j[BN_RANK] = {0};
                do memset(to.p + bn_off(&to, j) * bn_type_size(to.type), 0, bn_type_size(to.type));
                while (bn_next(j, to.n, rank));
                continue;
            }
            if (l->max_norm > 0) renormalize(l, &from);
            int r = bn_copy(&to, &from);
            if (r) return r;
        } while (bn_next(i, l->in.n, l->in.rank));
    }
    return 0;
}

static int embedding_backward(bn_filter *f, const bn_backward *b) {
    Embedding *l = (Embedding *)f;
    View vdw, vdy;
    if (!b->in || (b->in_delta && b->in_delta->data) || b->bias_delta) return BN_FAIL;
    if (!delta_view(b->weights_delta, &l->dictionary, &vdw) || !delta_view(b->out_delta, &l->out, &vdy)) return BN_FAIL;
    int rank = l->dictionary.rank - 1;
    size_t items = l->dictionary.n[rank], each = bn_count(&l->dictionary) / (items ? items : 1), at;
    float *dw = calloc(items * each + 1, sizeof *dw);
    size_t *uses = calloc(items + 1, sizeof *uses);
    bool ok = dw && uses;
    for (size_t k = 0; ok && k < b->batch && bn_count(&l->out); k++) {
        const void *x = bn_step(b->in, l->in.type, k * b->in_stride);
        size_t i[BN_RANK] = {0};
        do {
            if (!item_at(l, x, bn_off(&l->in, i), &at) || at == l->padding) continue;
            uses[at]++;
            size_t o = k * b->out_delta_stride, j[BN_RANK] = {0};
            for (int a = 0; a < l->in.rank; a++) o += i[a] * vdy.s[rank + a];
            View item = first_axes(vdy, rank);
            float *to = dw + at * each;
            do *to++ += bn_vget(&vdy, o + bn_off(&item, j));
            while (bn_next(j, item.n, rank));
        } while (bn_next(i, l->in.n, l->in.rank));
    }
    if (ok && l->by_frequency)
        for (size_t i = 0; i < items * each; i++) if (uses[i / each]) dw[i] /= (float)uses[i / each];
    if (ok) bn_store_delta(b->weights_delta, &vdw, dw);
    free(dw);
    free(uses);
    return ok ? 0 : BN_FAIL;
}

BNNSFilter BNNSFilterCreateLayerEmbedding(const BNNSLayerParametersEmbedding *p, const BNNSFilterParameters *params) {
    View in, out, dictionary;
    if (!p || !bn_view(&p->i_desc, &in) || !bn_view(&p->o_desc, &out) || !bn_view(&p->dictionary, &dictionary)) return NULL;
    if (!bn_is_int(in.type) || in.type == BNNSDataTypeBoolean || !bn_convertible(dictionary.type, out.type)) return NULL;
    if (p->o_desc.layout == BNNSDataLayoutRowMajorMatrix || p->dictionary.layout == BNNSDataLayoutRowMajorMatrix) return NULL;
    int rank = dictionary.rank - 1;
    if (out.rank != in.rank + rank || !dictionary.n[rank]) return NULL;
    if (memcmp(out.n, dictionary.n, sizeof(size_t) * (size_t)rank) || memcmp(out.n + rank, in.n, sizeof(size_t) * (size_t)in.rank)) return NULL;
    Embedding *l = bn_filter_new(sizeof *l, BN_EMBEDDING, params);
    if (!l) return NULL;
    l->base.apply = embedding_apply;
    l->base.backward = embedding_backward;
    l->in = in;
    l->out = out;
    l->dictionary = dictionary; /* the client's: renormalizing changes it, as documented */
    l->padding = p->padding_idx;
    l->max_norm = p->max_norm;
    l->norm_type = p->norm_type;
    l->by_frequency = p->flags & BNNSEmbeddingFlagScaleGradientByFrequency;
    return l;
}

/* Dropout. The backward pass repeats the mask of the last forward one, or makes the one the
 * first will have. */

typedef struct {
    bn_filter base;
    View in, out;
    float rate;
    uint8_t shared;
    uint64_t state, used;
} Dropout;

/* values[] times the mask of one tensor: 0, or 1 / (1 - rate). Axes in `shared` are decided together. */
static void drop(const Dropout *l, uint64_t *state, float *values) {
    const View *v = &l->in;
    size_t i[BN_RANK] = {0}, n[BN_RANK], s[BN_RANK], groups = 1;
    for (int k = 0; k < v->rank; k++) {
        bool together = k < 8 && (l->shared >> k & 1);
        n[k] = v->n[k];
        s[k] = together ? 0 : groups;
        if (!together) groups *= v->n[k];
    }
    uint64_t seed = bn_random(state);
    do {
        size_t at = 0;
        for (int k = 0; k < v->rank; k++) at += i[k] * s[k];
        uint64_t own = seed + at * 0xd1342543de82ef95;
        double u = (double)(bn_random(&own) >> 11) * 0x1p-53;
        *values = u < l->rate ? 0 : *values / (1 - l->rate);
        values++;
    } while (bn_next(i, n, v->rank));
}

static int dropout_apply(bn_filter *f, size_t batch, const void *in, size_t in_stride, void *out, size_t out_stride) {
    Dropout *l = (Dropout *)f;
    if (!in) return BN_FAIL;
    if (!bn_count(&l->in)) return 0;
    float *t = malloc(bn_count(&l->in) * sizeof *t);
    if (!t) return BN_FAIL;
    l->used = l->state;
    for (size_t b = 0; b < batch; b++) {
        bn_at(&l->in, bn_step(in, l->in.type, b * in_stride));
        bn_at(&l->out, bn_step(out, l->out.type, b * out_stride));
        bn_load(&l->in, t);
        drop(l, &l->state, t);
        bn_store(&l->out, t);
    }
    free(t);
    return 0;
}

static int dropout_backward(bn_filter *f, const bn_backward *b) {
    Dropout *l = (Dropout *)f;
    View vdx, vdy;
    if (!delta_view(b->in_delta, &l->in, &vdx) || !delta_view(b->out_delta, &l->out, &vdy)) return BN_FAIL;
    if (!bn_count(&l->in)) return 0;
    float *t = malloc(bn_count(&l->in) * sizeof *t);
    if (!t) return BN_FAIL;
    uint64_t state = l->used;
    for (size_t k = 0; k < b->batch; k++) {
        bn_at(&vdx, bn_step(b->in_delta->data, vdx.type, k * b->in_delta_stride));
        bn_at(&vdy, bn_step(b->out_delta->data, vdy.type, k * b->out_delta_stride));
        bn_load(&vdy, t);
        drop(l, &state, t);
        bn_store_delta(b->in_delta, &vdx, t);
    }
    free(t);
    return 0;
}

BNNSFilter BNNSFilterCreateLayerDropout(const BNNSLayerParametersDropout *p, const BNNSFilterParameters *params) {
    View in, out;
    if (!p || !bn_view(&p->i_desc, &in) || !bn_view(&p->o_desc, &out) || !bn_same_sizes(&in, &out)) return NULL;
    if (in.type != out.type || !bn_is_float(in.type) || !(p->rate >= 0 && p->rate <= 1)) return NULL;
    Dropout *l = bn_filter_new(sizeof *l, BN_DROPOUT, params);
    if (!l) return NULL;
    l->base.apply = dropout_apply;
    l->base.backward = dropout_backward;
    l->in = in;
    l->out = out;
    l->rate = p->rate;
    l->shared = p->control;
    l->state = p->seed;
    if (!p->seed) arc4random_buf(&l->state, sizeof l->state);
    l->used = l->state;
    return l;
}
