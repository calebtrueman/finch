/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Multihead attention. Tensors are read as [row, column(, head)] in floats, rows fastest. */
#include "internal.h"

enum { QUERY, KEY, VALUE, OUT, PARTS };

typedef struct {
    View target, w, b;
    float *weights, *bias; /* contiguous; bias may be NULL */
} Projection;

typedef struct {
    bn_filter base;
    size_t targets, sources, seen; /* seen: the sources and what is added to them */
    size_t dk, dv, heads, dm;
    size_t in[3]; /* each input's columns */
    bool zero;
    float dropout;
    uint64_t random;
    Projection part[PARTS];
    View extra_view[2];
    float *extra[2]; /* the biases of keys and values */
} Attention;

/* What one application computes, and a cache keeps: the projections, the attention, and the
 * factors of dropout. */
typedef struct {
    float *q, *k, *v, *a, *mask;
} Work;

static size_t work_size(const Attention *l) {
    return l->heads * (l->targets * l->dk + l->seen * (l->dk + l->dv) + 2 * l->targets * l->seen);
}
static Work work_at(const Attention *l, float *p) {
    Work w = {.q = p};
    w.k = w.q + l->heads * l->targets * l->dk;
    w.v = w.k + l->heads * l->seen * l->dk;
    w.a = w.v + l->heads * l->seen * l->dv;
    w.mask = w.a + l->heads * l->targets * l->seen;
    return w;
}

static bool shaped(const Desc *d, View *v, int rank, size_t a, size_t b, size_t c) {
    size_t n[] = {a, b, c};
    if (!bn_view_rows(d, v) || v->rank != rank || !bn_is_float(v->type)) return false;
    for (int i = 0; i < rank; i++) if (v->n[i] != n[i]) return false;
    return true;
}

static void attention_destroy(bn_filter *f) {
    Attention *l = (Attention *)f;
    for (int i = 0; i < PARTS; i++) bn_filter_release(f, l->part[i].weights), bn_filter_release(f, l->part[i].bias);
    bn_filter_release(f, l->extra[0]), bn_filter_release(f, l->extra[1]);
}

static bool keep(const Attention *l, const View *v, float **out) {
    if (!(*out = bn_filter_alloc(&l->base, bn_count(v) * sizeof(float)))) return false;
    bn_load(v, *out);
    return true;
}

BNNSFilter BNNSFilterCreateLayerMultiheadAttention(const BNNSLayerParametersMultiheadAttention *layer_params,
    const BNNSFilterParameters *filter_params) {
    const BNNSLayerParametersMultiheadAttention *p = layer_params;
    if (!p) return NULL;
    Attention *l = bn_filter_new(sizeof *l, BN_ATTENTION, filter_params);
    if (!l) return NULL;
    l->base.destroy = attention_destroy;
    const BNNSMHAProjectionParameters *from[] = {&p->query, &p->key, &p->value, &p->output};
    View q, k, v, o, qw, kw, ow;
    bool ok = bn_view_rows(&p->query.target_desc, &q) && bn_view_rows(&p->key.target_desc, &k) && bn_view_rows(&p->value.target_desc, &v)
        && bn_view_rows(&p->output.target_desc, &o) && bn_view_rows(&p->query.weights, &qw) && bn_view_rows(&p->key.weights, &kw)
        && bn_view_rows(&p->output.weights, &ow) && q.rank == 2 && k.rank == 2 && v.rank == 2 && o.rank == 2 && qw.rank == 3 && kw.rank == 3
        && ow.rank == 2 && !p->key_attn_bias.data == !p->value_attn_bias.data
        && !(p->dropout > 1);
    if (ok) {
        l->targets = q.n[0], l->sources = k.n[0], l->dm = q.n[1], l->heads = qw.n[2], l->dk = kw.n[1];
        l->in[QUERY] = q.n[1], l->in[KEY] = k.n[1], l->in[VALUE] = v.n[1];
        l->dv = l->heads ? ow.n[0] / l->heads : 0;
        l->zero = p->add_zero_attn;
        l->seen = l->sources + (p->key_attn_bias.data != NULL) + l->zero;
        l->dropout = p->dropout > 0 ? p->dropout : 0;
        l->random = p->seed;
        size_t rows[] = {l->targets, l->sources, l->sources, l->targets};
        for (int i = 0; ok && i < PARTS; i++) {
            Projection *t = &l->part[i];
            size_t inner = i == VALUE ? l->dv : l->dk;
            ok = shaped(&from[i]->target_desc, &t->target, 2, rows[i], i == OUT ? l->dm : l->in[i], 0) && from[i]->weights.data
                && (i == OUT ? shaped(&from[i]->weights, &t->w, 2, l->heads * l->dv, l->dm, 0)
                             : shaped(&from[i]->weights, &t->w, 3, l->in[i], inner, l->heads))
                && keep(l, &t->w, &t->weights);
            if (ok && from[i]->bias.data)
                ok = (i == OUT ? shaped(&from[i]->bias, &t->b, 1, l->dm, 0, 0) : shaped(&from[i]->bias, &t->b, 2, inner, l->heads, 0))
                    && keep(l, &t->b, &t->bias);
        }
        if (ok && p->key_attn_bias.data)
            ok = shaped(&p->key_attn_bias, &l->extra_view[0], 2, l->dk, l->heads, 0) && keep(l, &l->extra_view[0], &l->extra[0])
                && shaped(&p->value_attn_bias, &l->extra_view[1], 2, l->dv, l->heads, 0) && keep(l, &l->extra_view[1], &l->extra[1]);
    }
    if (ok) return l;
    BNNSFilterDestroy(l);
    return NULL;
}

/* out[row, inner, head] = in[row, column] w[column, inner, head] + bias[inner, head] */
static void project(const Attention *l, int part, const View *in, const void *data, float *out, size_t rows, size_t stored, size_t inner) {
    View v = *in;
    bn_at(&v, data);
    const Projection *p = &l->part[part];
    size_t columns = l->in[part];
    for (size_t h = 0; h < l->heads; h++)
        for (size_t d = 0; d < inner; d++)
            for (size_t r = 0; r < rows; r++) {
                float sum = p->bias ? p->bias[h * inner + d] : 0;
                for (size_t c = 0; c < columns; c++)
                    sum += bn_vget(&v, r * v.s[0] + c * v.s[1]) * p->weights[(h * inner + d) * columns + c];
                out[(h * inner + d) * stored + r] = sum;
            }
}

/* The rows after the sources: the biases, then zeros. */
static void append(const Attention *l, float *x, const float *bias, size_t inner) {
    for (size_t h = 0; h < l->heads; h++)
        for (size_t d = 0; d < inner; d++)
            for (size_t r = l->sources; r < l->seen; r++)
                x[(h * inner + d) * l->seen + r] = bias && r == l->sources ? bias[h * inner + d] : 0;
}

typedef struct {
    View keys; /* the keys not to use; p is NULL if all may be */
    size_t keys_stride;
    View add;
} Masks;

static bool masks(const Attention *l, size_t batch, const Desc *keys, size_t keys_stride, const Desc *add, Masks *m) {
    memset(m, 0, sizeof *m);
    m->keys_stride = keys_stride;
    if (keys && (!bn_view(keys, &m->keys) || m->keys.rank != 1 || m->keys.type != BNNSDataTypeBoolean || m->keys.n[0] != l->sources)) return false;
    if (!add) return true;
    if (!bn_view_rows(add, &m->add) || m->add.rank < 2 || m->add.rank > 4 || (m->add.type != BNNSDataTypeBoolean && !bn_is_float(m->add.type))) return false;
    const size_t n[] = {batch, l->heads, l->targets, l->sources};
    for (int i = 0; i < m->add.rank; i++) if (m->add.n[i] != n[4 - m->add.rank + i]) return false;
    return true;
}

static float masked(const Masks *m, size_t b, size_t h, size_t t, size_t s, float x) {
    if (m->keys.p && m->keys.p[b * m->keys_stride + s * m->keys.s[0]]) return -INFINITY;
    if (!m->add.p) return x;
    const size_t at[] = {b, h, t, s};
    size_t o = bn_off(&m->add, at + 4 - m->add.rank);
    if (m->add.type == BNNSDataTypeBoolean) return m->add.p[o] ? -INFINITY : x;
    return x + bn_vget(&m->add, o);
}

static void attend(Attention *l, const Work *w, const Masks *m, size_t b, bool training) {
    size_t T = l->targets, S = l->seen;
    float scale = 1 / sqrtf((float)l->dk);
    for (size_t h = 0; h < l->heads; h++)
        for (size_t t = 0; t < T; t++) {
            float *a = w->a + (h * T + t) * S, top = -INFINITY, sum = 0;
            for (size_t s = 0; s < S; s++) {
                float x = 0;
                for (size_t d = 0; d < l->dk; d++) x += w->q[(h * l->dk + d) * T + t] * w->k[(h * l->dk + d) * S + s];
                a[s] = s < l->sources ? masked(m, b, h, t, s, x * scale) : x * scale;
                top = fmaxf(top, a[s]);
            }
            for (size_t s = 0; s < S; s++) sum += a[s] = expf(a[s] - top);
            for (size_t s = 0; s < S; s++) {
                float keep = 1;
                if (l->dropout && training) keep = (float)(bn_random(&l->random) >> 40) * 0x1p-24f < l->dropout ? 0 : 1 / (1 - l->dropout);
                a[s] /= sum;
                w->mask[(h * T + t) * S + s] = keep;
            }
        }
}

/* x[head and value, target] = attention * values */
static void combine(const Attention *l, const Work *w, float *x) {
    size_t T = l->targets, S = l->seen;
    for (size_t h = 0; h < l->heads; h++)
        for (size_t d = 0; d < l->dv; d++)
            for (size_t t = 0; t < T; t++) {
                float sum = 0;
                for (size_t s = 0; s < S; s++)
                    sum += w->a[(h * T + t) * S + s] * w->mask[(h * T + t) * S + s] * w->v[(h * l->dv + d) * S + s];
                x[t * l->heads * l->dv + h * l->dv + d] = sum;
            }
}

int BNNSApplyMultiheadAttention(BNNSFilter F, size_t batch_size, const void *query, size_t query_stride, const void *key, size_t key_stride,
    const BNNSNDArrayDescriptor *key_mask, size_t key_mask_stride, const void *value, size_t value_stride, void *output, size_t output_stride,
    const BNNSNDArrayDescriptor *add_to_attention, size_t *backprop_cache_size, void *backprop_cache, size_t *workspace_size, void *workspace) {
    Attention *l = F;
    if (!l || l->base.kind != BN_ATTENTION) return BN_FAIL;
    size_t each = work_size(l), row = l->heads * l->dv, scratch = (l->targets * row + each) * sizeof(float);
    Masks m;
    if ((backprop_cache && !backprop_cache_size) || (workspace && !workspace_size)
        || !masks(l, batch_size, key_mask, key_mask_stride, add_to_attention, &m)) return BN_FAIL;
    if ((backprop_cache_size && !backprop_cache) || (workspace_size && !workspace)) {
        if (backprop_cache_size && !backprop_cache) *backprop_cache_size = batch_size * each * sizeof(float);
        if (workspace_size && !workspace) *workspace_size = scratch;
        return 0;
    }
    if (!query || !key || !value || !output) return BN_FAIL;
    if (workspace && *workspace_size < scratch) return BN_FAIL;
    bool cached = backprop_cache && *backprop_cache_size >= batch_size * each * sizeof(float);
    float *own = workspace ? NULL : malloc(scratch), *x = workspace ? workspace : own;
    if (!x) return BN_FAIL;
    const Projection *o = &l->part[OUT];
    for (size_t b = 0; b < batch_size; b++) {
        Work w = work_at(l, cached ? (float *)backprop_cache + b * each : x + l->targets * row);
        project(l, QUERY, &l->part[QUERY].target, bn_step(query, l->part[QUERY].target.type, b * query_stride), w.q, l->targets, l->targets, l->dk);
        project(l, KEY, &l->part[KEY].target, bn_step(key, l->part[KEY].target.type, b * key_stride), w.k, l->sources, l->seen, l->dk);
        project(l, VALUE, &l->part[VALUE].target, bn_step(value, l->part[VALUE].target.type, b * value_stride), w.v, l->sources, l->seen, l->dv);
        append(l, w.k, l->extra[0], l->dk);
        append(l, w.v, l->extra[1], l->dv);
        attend(l, &w, &m, b, true);
        combine(l, &w, x);
        View out = o->target;
        bn_at(&out, bn_step(output, out.type, b * output_stride));
        for (size_t t = 0; t < l->targets; t++)
            for (size_t c = 0; c < l->dm; c++) {
                float sum = o->bias ? o->bias[c] : 0;
                for (size_t i = 0; i < row; i++) sum += x[t * row + i] * o->weights[c * row + i];
                bn_vput(&out, t * out.s[0] + c * out.s[1], sum);
            }
    }
    free(own);
    return 0;
}

/* Backward */

typedef struct {
    Desc *d;
    View v;
    float *sum;
} Delta;

/* A gradient that is wanted: a place to add it up. */
static bool delta(Desc *d, int rank, size_t a, size_t b, size_t c, Delta *x) {
    *x = (Delta){.d = d};
    if (!d || !d->data) return true;
    if (!shaped(d, &x->v, rank, a, b, c)) return false;
    return (x->sum = calloc(bn_count(&x->v) + 1, sizeof(float))) != NULL;
}

/* From the gradient of a projection to those of its input, weights and bias. */
static void unproject(const Attention *l, int part, const void *data, const float *dx, size_t rows, size_t stored, size_t inner,
    float *din, float *dw, float *db) {
    const Projection *p = &l->part[part];
    View v = p->target;
    bn_at(&v, data);
    size_t columns = l->in[part];
    for (size_t i = 0; i < l->heads * inner; i++)
        for (size_t r = 0; r < rows; r++) {
            float d = dx[i * stored + r];
            if (db) db[i] += d;
            for (size_t c = 0; c < columns; c++) {
                if (din) din[c * rows + r] += d * p->weights[i * columns + c];
                if (dw) dw[i * columns + c] += d * bn_vget(&v, r * v.s[0] + c * v.s[1]);
            }
        }
}

int BNNSApplyMultiheadAttentionBackward(BNNSFilter F, size_t batch_size, const void *query, size_t query_stride,
    BNNSMHAProjectionParameters *query_param_delta, const void *key, size_t key_stride, const BNNSNDArrayDescriptor *key_mask, size_t key_mask_stride,
    BNNSMHAProjectionParameters *key_param_delta, const void *value, size_t value_stride, BNNSMHAProjectionParameters *value_param_delta,
    const BNNSNDArrayDescriptor *add_to_attention, BNNSNDArrayDescriptor *key_attn_bias_delta, BNNSNDArrayDescriptor *value_attn_bias_delta,
    const void *output, size_t output_stride, BNNSMHAProjectionParameters *output_param_delta, size_t backprop_cache_size, void *backprop_cache,
    size_t *workspace_size, void *workspace) {
    Attention *l = F;
    if (!l || l->base.kind != BN_ATTENTION || !output_param_delta) return BN_FAIL;
    size_t each = work_size(l), row = l->heads * l->dv, T = l->targets, S = l->seen;
    size_t scratch = (2 * T * row + each) * sizeof(float);
    Masks m; /* the cache holds their effect */
    if ((workspace && !workspace_size) || !masks(l, batch_size, key_mask, key_mask_stride, add_to_attention, &m)) return BN_FAIL;
    if (workspace_size && !workspace) {
        *workspace_size = scratch;
        return 0;
    }
    if (workspace && *workspace_size < scratch) return BN_FAIL;
    if (!backprop_cache || backprop_cache_size < batch_size * each * sizeof(float)) return BN_FAIL;
    View dy;
    if (!shaped(&output_param_delta->target_desc, &dy, 2, T, l->dm, 0) || !dy.p) return BN_FAIL;
    BNNSMHAProjectionParameters *to[] = {query_param_delta, key_param_delta, value_param_delta, output_param_delta};
    const void *data[] = {query, key, value};
    size_t stride[] = {query_stride, key_stride, value_stride}, rows[] = {T, l->sources, l->sources};
    Delta in[3] = {{0}}, weights[PARTS] = {{0}}, bias[PARTS] = {{0}}, extra[2] = {{0}};
    bool ok = delta(key_attn_bias_delta, 2, l->dk, l->heads, 0, &extra[0]) && delta(value_attn_bias_delta, 2, l->dv, l->heads, 0, &extra[1]);
    for (int i = 0; ok && i < PARTS; i++) {
        if (!to[i]) continue;
        size_t inner = i == VALUE ? l->dv : l->dk;
        if (i == OUT) ok = delta(&to[i]->weights, 2, row, l->dm, 0, &weights[i]) && delta(&to[i]->bias, 1, l->dm, 0, 0, &bias[i]);
        else ok = delta(&to[i]->target_desc, 2, rows[i], l->in[i], 0, &in[i]) && delta(&to[i]->weights, 3, l->in[i], inner, l->heads, &weights[i])
                && delta(&to[i]->bias, 2, inner, l->heads, 0, &bias[i]) && (!weights[i].sum || data[i]);
    }
    float *own = workspace || !ok ? NULL : malloc(scratch), *x = workspace ? workspace : own;
    ok = ok && x;
    float *dx = x + T * row;
    const Projection *o = &l->part[OUT];
    for (size_t b = 0; ok && b < batch_size; b++) {
        Work w = work_at(l, (float *)backprop_cache + b * each), g = work_at(l, dx + T * row);
        memset(g.q, 0, each * sizeof(float));
        combine(l, &w, x);
        View d = dy;
        bn_at(&d, bn_step(dy.p, dy.type, b * output_param_delta->target_desc.stride[2]));
        for (size_t t = 0; t < T; t++) {
            memset(dx + t * row, 0, row * sizeof(float));
            for (size_t c = 0; c < l->dm; c++) {
                float e = bn_vget(&d, t * d.s[0] + c * d.s[1]);
                if (bias[OUT].sum) bias[OUT].sum[c] += e;
                for (size_t i = 0; i < row; i++) {
                    dx[t * row + i] += e * o->weights[c * row + i];
                    if (weights[OUT].sum) weights[OUT].sum[c * row + i] += e * x[t * row + i];
                }
            }
        }
        float scale = 1 / sqrtf((float)l->dk);
        for (size_t h = 0; h < l->heads; h++)
            for (size_t t = 0; t < T; t++) {
                const float *a = w.a + (h * T + t) * S, *mask = w.mask + (h * T + t) * S;
                float *da = g.a + (h * T + t) * S, mean = 0;
                for (size_t s = 0; s < S; s++) {
                    for (size_t i = 0; i < l->dv; i++) {
                        float e = dx[t * row + h * l->dv + i];
                        da[s] += e * w.v[(h * l->dv + i) * S + s] * mask[s];
                        g.v[(h * l->dv + i) * S + s] += e * a[s] * mask[s];
                    }
                    mean += da[s] * a[s];
                }
                for (size_t s = 0; s < S; s++) {
                    float e = (da[s] - mean) * a[s] * scale;
                    for (size_t i = 0; i < l->dk; i++) {
                        g.q[(h * l->dk + i) * T + t] += e * w.k[(h * l->dk + i) * S + s];
                        g.k[(h * l->dk + i) * S + s] += e * w.q[(h * l->dk + i) * T + t];
                    }
                }
            }
        for (int e = 0; e < 2; e++)
            for (size_t i = 0, n = l->heads * (e ? l->dv : l->dk); extra[e].sum && l->extra[0] && i < n; i++)
                extra[e].sum[i] += (e ? g.v : g.k)[i * S + l->sources];
        const float *from[] = {g.q, g.k, g.v};
        for (int i = 0; i < 3; i++)
            unproject(l, i, bn_step(data[i], l->part[i].target.type, b * stride[i]), from[i], rows[i], i ? S : T, i == VALUE ? l->dv : l->dk,
                in[i].sum, weights[i].sum, bias[i].sum);
        /* Inputs that are the same tensor have the sum of their gradients. */
        for (int i = 0; i < 3; i++) {
            if (!in[i].sum) continue;
            bool done = false;
            for (int j = 0; j < i; j++) done |= in[j].sum && in[j].v.p == in[i].v.p;
            if (done) continue;
            for (int j = i + 1; j < 3; j++)
                for (size_t k = 0; in[j].sum && in[j].v.p == in[i].v.p && k < bn_count(&in[i].v) && k < bn_count(&in[j].v); k++) in[i].sum[k] += in[j].sum[k];
            View v = in[i].v;
            bn_at(&v, bn_step(v.p, v.type, b * in[i].d->stride[2]));
            bn_store_delta(in[i].d, &v, in[i].sum);
        }
        for (int i = 0; i < 3; i++) if (in[i].sum) memset(in[i].sum, 0, bn_count(&in[i].v) * sizeof(float));
    }
    for (int i = 0; ok && i < PARTS; i++) {
        if (weights[i].sum) bn_store_delta(weights[i].d, &weights[i].v, weights[i].sum);
        if (bias[i].sum) bn_store_delta(bias[i].d, &bias[i].v, bias[i].sum);
    }
    for (int e = 0; ok && e < 2; e++) if (extra[e].sum) bn_store_delta(extra[e].d, &extra[e].v, extra[e].sum);
    for (int i = 0; i < 3; i++) free(in[i].sum);
    for (int i = 0; i < PARTS; i++) free(weights[i].sum), free(bias[i].sum);
    free(extra[0].sum), free(extra[1].sum), free(own);
    return ok ? 0 : BN_FAIL;
}
