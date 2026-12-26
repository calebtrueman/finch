/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Pooling and max unpooling, with their bias, activation and gradients. */
#include "internal.h"

typedef struct {
    bn_filter base;
    View in, out, bias;
    void *bias_copy;
    BNNSActivation activation;
    BNNSPoolingFunction function;
    size_t kernel[2], stride[2], dilation[2], before[2], after[2]; /* width, height */
} Pooling;

/* Where maxima were, as offsets in memory from the start of their channel's plane. */
typedef struct {
    uint32_t type; /* UInt32 or UInt64 */
    void *p;
    size_t stride;
} Indices;

static size_t index_get(const Indices *x, size_t i) {
    return x->type == BNNSDataTypeUInt32 ? ((uint32_t *)x->p)[i] : ((uint64_t *)x->p)[i];
}
static void index_put(const Indices *x, size_t i, size_t v) {
    if (x->type == BNNSDataTypeUInt32) ((uint32_t *)x->p)[i] = (uint32_t)v;
    else ((uint64_t *)x->p)[i] = v;
}

/* From a position in the plane, rows closed up, to its offset and back; SIZE_MAX if none. */
static size_t to_offset(const View *v, size_t flat) {
    return flat == SIZE_MAX ? 0 : flat % v->n[0] * v->s[0] + flat / v->n[0] * v->s[1];
}
static size_t from_offset(const View *v, size_t offset) {
    size_t x = offset % v->s[1] / v->s[0], y = offset / v->s[1];
    return x < v->n[0] && y < v->n[1] ? x + y * v->n[0] : SIZE_MAX;
}

/* The part of the window at `at` inside the image, as kernel positions [*from, *to), and
 * how many positions are inside the padded one. */
static size_t window(const Pooling *l, int axis, size_t at, size_t n, size_t *from, size_t *to) {
    size_t start = at * l->stride[axis], step = l->dilation[axis], before = l->before[axis], k = l->kernel[axis];
    size_t end = n + before, padded = end + l->after[axis];
    *from = start >= before ? 0 : (before - start + step - 1) / step;
    *to = start >= end ? 0 : (end - start + step - 1) / step;
    size_t inside = start >= padded ? 0 : (padded - start + step - 1) / step;
    if (*from > k) *from = k;
    if (*to > k) *to = k;
    if (*to < *from) *to = *from;
    return inside < k ? inside : k;
}

/* One output from a window of plane x, before bias and activation. With dy, adds the
 * window's gradient to dx. `best` is the position in the plane of a maximum: given when
 * *best is not SIZE_MAX, found otherwise. */
static float pool(const Pooling *l, const float *x, size_t ox, size_t oy, size_t *best, const float *dy, float *dx) {
    size_t w = l->in.n[0], x0, x1, y0, y1;
    size_t inside = window(l, 0, ox, w, &x0, &x1) * window(l, 1, oy, l->in.n[1], &y0, &y1);
    size_t left = ox * l->stride[0], top = oy * l->stride[1];
#define EACH for (size_t ky = y0; ky < y1; ky++) for (size_t kx = x0; kx < x1; kx++)
#define AT ((top + ky * l->dilation[1] - l->before[1]) * w + left + kx * l->dilation[0] - l->before[0])
    if (l->function == BNNSPoolingFunctionMax) {
        if (*best == SIZE_MAX) EACH if (*best == SIZE_MAX || x[AT] > x[*best]) *best = AT;
        if (*best == SIZE_MAX || x0 == x1 || y0 == y1) return -INFINITY;
        if (dy) dx[*best] += *dy;
        return x[*best];
    }
    float r = 0;
    if (l->function == BNNSPoolingFunctionL2Norm) {
        EACH r += x[AT] * x[AT];
        r = sqrtf(r);
        if (dy && r) EACH dx[AT] += *dy * x[AT] / r;
        return r;
    }
    size_t count = l->function == BNNSPoolingFunctionAverageCountIncludePadding ? inside : (x1 - x0) * (y1 - y0);
    if (!count) return 0;
    if (dy) EACH dx[AT] += *dy / (float)count;
    else EACH r += x[AT];
    return r / (float)count;
#undef EACH
#undef AT
}

/* Softmax runs over each channel's plane. (macOS's gradient is only y * dy.) */
static size_t activation_run(const Pooling *l) {
    return bn_activation_elementwise(l->activation.function) ? bn_count(&l->out) : l->out.n[0] * l->out.n[1];
}

static int pooling_apply(Pooling *l, size_t batch, const void *in, size_t in_stride, void *out, size_t out_stride,
    Indices *indices) {
    bool unmax = l->function == BNNSPoolingFunctionUnMax;
    if (!in || !out || (unmax && !indices->p)) return BN_FAIL;
    if (indices->p && indices->type != BNNSDataTypeUInt32 && indices->type != BNNSDataTypeUInt64) return BN_FAIL;
    if (batch > 1 && (in_stride < bn_count(&l->in) || out_stride < bn_count(&l->out))) return BN_FAIL;
    size_t nx = bn_count(&l->in), ny = bn_count(&l->out);
    size_t planex = l->in.n[0] * l->in.n[1], planey = l->out.n[0] * l->out.n[1];
    float *x = malloc((nx + ny + 1) * sizeof(float)), *y = x + nx;
    if (!x) return BN_FAIL;
    View vi = l->in, vo = l->out, at = unmax ? l->in : l->out; /* indices lie as the smaller image does */
    for (size_t b = 0; b < batch; b++) {
        bn_at(&vi, bn_step(in, vi.type, b * in_stride));
        bn_at(&vo, bn_step(out, vo.type, b * out_stride));
        bn_load(&vi, x);
        memset(y, 0, ny * sizeof(float));
        size_t i[3];
        for (i[2] = 0; i[2] < at.n[2]; i[2]++)
            for (i[1] = 0; i[1] < at.n[1]; i[1]++)
                for (i[0] = 0; i[0] < at.n[0]; i[0]++) {
                    size_t flat = i[0] + at.n[0] * i[1], mark = b * indices->stride + bn_off(&at, i);
                    if (unmax) {
                        size_t to = from_offset(&l->out, index_get(indices, mark));
                        if (to != SIZE_MAX) y[i[2] * planey + to] = x[i[2] * planex + flat];
                        continue;
                    }
                    size_t best = SIZE_MAX;
                    y[i[2] * planey + flat] = pool(l, x + i[2] * planex, i[0], i[1], &best, NULL, NULL);
                    if (indices->p && l->function == BNNSPoolingFunctionMax) index_put(indices, mark, to_offset(&l->in, best));
                }
        if (l->bias.p)
            for (size_t k = 0; k < ny; k++) y[k] += bn_vget(&l->bias, k / planey);
        if (bn_activation_known(l->activation.function))
            for (size_t k = 0, run = activation_run(l); k < ny; k += run) bn_activate_n(&l->activation, y + k, run);
        bn_store(&vo, y);
    }
    free(x);
    return 0;
}

static bool trains(uint32_t type) { return type == BN_F32 || type == BN_BF16; }

static int pooling_backward(Pooling *l, const bn_backward *b, const Indices *indices) {
    bool unmax = l->function == BNNSPoolingFunctionUnMax, active = l->activation.function != BNNSActivationFunctionIdentity;
    View vi = l->in, vo = l->out, vdy, vdx, vdb, at = unmax ? l->in : l->out;
    if (!b->out_delta || !b->out_delta->data || !trains(b->out_delta->data_type)) return BN_FAIL;
    if (!bn_view(b->out_delta, &vdy) || !bn_same_sizes(&vdy, &l->out)) return BN_FAIL;
    if (b->in_delta && (!b->in_delta->data || !trains(b->in_delta->data_type) || !bn_view(b->in_delta, &vdx)
        || !bn_same_sizes(&vdx, &l->in))) return BN_FAIL;
    if (b->bias_delta && (!b->bias_delta->data || !trains(b->bias_delta->data_type) || !bn_view(b->bias_delta, &vdb)
        || bn_count(&vdb) != l->out.n[2])) return BN_FAIL;
    if (active && (!b->out || !bn_activation_known(l->activation.function) || !bn_backward_from_output(&l->activation)))
        return BN_FAIL;
    if (indices->p && indices->type != BNNSDataTypeUInt32 && indices->type != BNNSDataTypeUInt64) return BN_FAIL;
    if (unmax && !indices->p) return BN_FAIL;
    bool given = indices->p && l->function == BNNSPoolingFunctionMax;
    bool average = l->function == BNNSPoolingFunctionAverageCountIncludePadding
        || l->function == BNNSPoolingFunctionAverageCountExcludePadding;
    if (b->in_delta && !b->in && !given && !unmax && !average) return BN_FAIL;
    size_t nx = bn_count(&l->in), ny = bn_count(&l->out), channels = l->out.n[2];
    size_t planex = l->in.n[0] * l->in.n[1], planey = l->out.n[0] * l->out.n[1];
    float *x = calloc(2 * nx + 3 * ny + channels + 1, sizeof(float));
    if (!x) return BN_FAIL;
    float *dx = x + nx, *y = dx + nx, *dy = y + ny, *t = dy + ny, *db = t + ny;
    int r = 0;
    for (size_t k = 0; k < b->batch && !r; k++) {
        bn_at(&vdy, bn_step(b->out_delta->data, vdy.type, k * b->out_delta_stride));
        bn_load(&vdy, dy);
        if (active) {
            size_t run = activation_run(l);
            bn_at(&vo, bn_step(b->out, vo.type, k * b->out_stride));
            bn_load(&vo, y);
            for (size_t i = 0; i < ny; i += run) bn_activate_backward(&l->activation, NULL, y + i, dy + i, t + i, run);
            memcpy(dy, t, ny * sizeof(float));
        }
        for (size_t i = 0; i < ny; i++) db[i / planey] += dy[i];
        if (!b->in_delta) continue;
        if (b->in) {
            bn_at(&vi, bn_step(b->in, vi.type, k * b->in_stride));
            bn_load(&vi, x);
        }
        memset(dx, 0, nx * sizeof(float));
        size_t i[3];
        for (i[2] = 0; i[2] < at.n[2]; i[2]++)
            for (i[1] = 0; i[1] < at.n[1]; i[1]++)
                for (i[0] = 0; i[0] < at.n[0]; i[0]++) {
                    size_t flat = i[0] + at.n[0] * i[1], best = SIZE_MAX;
                    if (given || unmax) best = from_offset(unmax ? &l->out : &l->in, index_get(indices, k * indices->stride + bn_off(&at, i)));
                    if (unmax) {
                        if (best != SIZE_MAX) dx[i[2] * planex + flat] = dy[i[2] * planey + best];
                        continue;
                    }
                    pool(l, x + i[2] * planex, i[0], i[1], &best, dy + i[2] * planey + flat, dx + i[2] * planex);
                }
        bn_at(&vdx, bn_step(b->in_delta->data, vdx.type, k * b->in_delta_stride));
        bn_store_delta(b->in_delta, &vdx, dx);
    }
    if (!r && b->bias_delta) bn_store_delta(b->bias_delta, &vdb, db);
    free(x);
    return r;
}

static int plain_apply(bn_filter *f, size_t batch, const void *in, size_t in_stride, void *out, size_t out_stride) {
    Indices none = {0};
    return pooling_apply((Pooling *)f, batch, in, in_stride, out, out_stride, &none);
}

static int plain_backward(bn_filter *f, const bn_backward *b) {
    Indices none = {0};
    return pooling_backward((Pooling *)f, b, &none);
}

static void pooling_destroy(bn_filter *f) { bn_filter_release(f, ((Pooling *)f)->bias_copy); }

/* Whether the last of n windows still starts inside the padded image. */
static bool starts_inside(const Pooling *l, int axis, size_t image, size_t n) {
    return image && n && (n - 1) * l->stride[axis] < image + l->before[axis] + l->after[axis];
}

BNNSFilter BNNSFilterCreateLayerPooling(const BNNSLayerParametersPooling *p, const BNNSFilterParameters *params) {
    Pooling c = {0};
    if (!p || p->i_desc.layout != BNNSDataLayoutImageCHW || p->o_desc.layout != BNNSDataLayoutImageCHW) return NULL;
    if (!bn_view(&p->i_desc, &c.in) || !bn_view(&p->o_desc, &c.out)) return NULL;
    if (c.in.type != c.out.type || !bn_is_float(c.in.type) || c.in.n[2] != c.out.n[2] || !c.in.n[2]) return NULL;
    if (!p->k_width || !p->k_height || p->pooling_function > BNNSPoolingFunctionL2Norm) return NULL;
    bool dilates = p->pooling_function == BNNSPoolingFunctionMax || p->pooling_function == BNNSPoolingFunctionUnMax;
    if (!dilates && (p->x_dilation_stride > 1 || p->y_dilation_stride > 1)) return NULL;
    c.function = p->pooling_function;
    c.activation = p->activation;
    bool even = p->x_padding || p->y_padding, unmax = c.function == BNNSPoolingFunctionUnMax;
    for (int k = 0; k < 2; k++) {
        size_t stride = k ? p->y_stride : p->x_stride, dilation = k ? p->y_dilation_stride : p->x_dilation_stride;
        size_t both = k ? p->y_padding : p->x_padding;
        c.kernel[k] = k ? p->k_height : p->k_width;
        c.stride[k] = stride ? stride : 1;
        c.dilation[k] = dilation ? dilation : 1;
        c.before[k] = even ? both : p->pad[2 * k];
        c.after[k] = even ? both : p->pad[2 * k + 1];
        if (!unmax && !starts_inside(&c, k, c.in.n[k], c.out.n[k])) return NULL;
        if (!c.in.n[k] || !c.out.n[k]) return NULL;
    }
    Pooling *l = bn_filter_new(sizeof *l, BN_POOL, params);
    if (!l) return NULL;
    c.base = l->base;
    c.base.apply = plain_apply;
    c.base.backward = plain_backward;
    c.base.destroy = pooling_destroy;
    *l = c;
    Desc bias = p->bias;
    bias.layout = BNNSDataLayoutVector;
    bias.size[0] = l->out.n[2];
    bias.stride[0] = 0;
    if (bias.data && !bn_filter_keep(&l->base, &bias, &l->bias_copy)) {
        BNNSFilterDestroy(l);
        return NULL;
    }
    bn_view(&bias, &l->bias);
    return l;
}

BNNSFilter BNNSFilterCreatePoolingLayer(const BNNSImageStackDescriptor *in_desc, const BNNSImageStackDescriptor *out_desc,
    const BNNSPoolingLayerParameters *p, const BNNSFilterParameters *params) {
    if (!in_desc || !out_desc || !p || in_desc->channels != p->in_channels || out_desc->channels != p->out_channels) return NULL;
    BNNSLayerParametersPooling q = {.i_desc = bn_image(in_desc), .o_desc = bn_image(out_desc),
        .activation = p->activation, /* macOS ignores the bias here */
        .pooling_function = p->pooling_function, .k_width = p->k_width, .k_height = p->k_height, .x_stride = p->x_stride,
        .y_stride = p->y_stride, .x_padding = p->x_padding, .y_padding = p->y_padding};
    return BNNSFilterCreateLayerPooling(&q, params);
}

int BNNSPoolingFilterApplyBatchEx(BNNSFilter filter, size_t batch_size, const void *in, size_t in_stride, void *out,
    size_t out_stride, const BNNSDataType indices_data_type, void *indices, size_t idx_stride) {
    Pooling *l = filter;
    if (!l || l->base.kind != BN_POOL) return BN_FAIL;
    Indices x = {.type = indices_data_type, .p = indices, .stride = idx_stride};
    return pooling_apply(l, batch_size, in, in_stride, out, out_stride, &x);
}

int BNNSPoolingFilterApplyBatch(BNNSFilter filter, size_t batch_size, const void *in, size_t in_stride, void *out,
    size_t out_stride, size_t *indices, size_t idx_stride) {
    return BNNSPoolingFilterApplyBatchEx(filter, batch_size, in, in_stride, out, out_stride, BNNSDataTypeUInt64, indices, idx_stride);
}

int BNNSPoolingFilterApplyBackwardBatchEx(BNNSFilter filter, size_t batch_size, const void *in, size_t in_stride,
    BNNSNDArrayDescriptor *in_delta, size_t in_delta_stride, const void *out, size_t out_stride,
    BNNSNDArrayDescriptor *out_delta, size_t out_delta_stride, BNNSNDArrayDescriptor *bias_delta,
    const BNNSDataType indices_data_type, const void *indices, size_t idx_stride) {
    Pooling *l = filter;
    if (!l || l->base.kind != BN_POOL) return BN_FAIL;
    Indices x = {.type = indices_data_type, .p = (void *)indices, .stride = idx_stride};
    bn_backward b = {.batch = batch_size, .in = in, .in_stride = in_stride, .in_delta = in_delta,
        .in_delta_stride = in_delta_stride, .out = out, .out_stride = out_stride, .out_delta = out_delta,
        .out_delta_stride = out_delta_stride, .bias_delta = bias_delta};
    return pooling_backward(l, &b, &x);
}

int BNNSPoolingFilterApplyBackwardBatch(BNNSFilter filter, size_t batch_size, const void *in, size_t in_stride,
    BNNSNDArrayDescriptor *in_delta, size_t in_delta_stride, const void *out, size_t out_stride,
    BNNSNDArrayDescriptor *out_delta, size_t out_delta_stride, BNNSNDArrayDescriptor *bias_delta,
    const size_t *indices, size_t idx_stride) {
    return BNNSPoolingFilterApplyBackwardBatchEx(filter, batch_size, in, in_stride, in_delta, in_delta_stride, out,
        out_stride, out_delta, out_delta_stride, bias_delta, BNNSDataTypeUInt64, indices, idx_stride);
}
