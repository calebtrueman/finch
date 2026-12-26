/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Fully connected layers, convolutions and transposed convolutions. All three are one
 * bilinear form: a large image X, a small image Y and weights W, where
 *   Y(x, y) pairs with X(x * stride + kx * dilation - pad, ...) through W(kx, ky).
 * A convolution computes Y from X, a transposed one X from Y, and each gradient is the
 * same walk writing to another of the three. A fully connected layer has 1 x 1 images.
 * Bias and activation follow.
 */
#include "internal.h"

typedef struct {
    bn_filter base;
    View in, out, weights, bias;
    BNNSActivation activation;
    void *weights_copy, *bias_copy;
    size_t kernel[2], stride[2], dilation[2], before[2]; /* width, height */
    size_t groups;
    bool transposed, rotated, packed;
} Compute;

/* Closes the gaps between elements, as macOS takes these layers' vectors and gradients.
 * The axes stay in their order in memory. */
static void pack(View *v) {
    size_t natural = 1;
    bool done[BN_RANK] = {false};
    for (int k = 0; k < v->rank; k++) {
        int next = -1;
        for (int j = 0; j < v->rank; j++)
            if (!done[j] && (next < 0 || v->s[j] < v->s[next])) next = j;
        done[next] = true;
        v->s[next] = natural;
        natural *= v->n[next];
    }
}

enum target { TO_Y, TO_X, TO_W };

static void row(enum target to, float *y, float *x, float *w, size_t n, size_t step) {
    float sum = 0, k = *w;
    switch (to) {
    case TO_Y:
        if (step == 1)
            for (size_t i = 0; i < n; i++) y[i] += k * x[i];
        else
            for (size_t i = 0; i < n; i++) y[i] += k * x[i * step];
        break;
    case TO_X:
        if (step == 1)
            for (size_t i = 0; i < n; i++) x[i] += k * y[i];
        else
            for (size_t i = 0; i < n; i++) x[i * step] += k * y[i];
        break;
    case TO_W:
        for (size_t i = 0; i < n; i++) sum += y[i] * x[i * step];
        *w += sum;
        break;
    }
}

/* The positions p of Y whose partner p * stride + reach - before lies in X: [*lo, *hi). */
static void span(const Compute *c, int axis, size_t k, size_t nx, size_t ny, size_t *lo, size_t *hi) {
    size_t reach = k * c->dilation[axis], before = c->before[axis], stride = c->stride[axis];
    *lo = reach >= before ? 0 : (before - reach + stride - 1) / stride;
    size_t end = nx + before; /* p * stride + reach < end */
    *hi = reach >= end ? 0 : (end - reach + stride - 1) / stride;
    if (*hi > ny) *hi = ny;
}

/* in, out: contiguous images of this layer's shapes; one of them or w is added to. */
static void walk(const Compute *c, enum target to, float *in, float *out, float *w) {
    const View *vx = c->transposed ? &c->out : &c->in, *vy = c->transposed ? &c->in : &c->out;
    float *x = c->transposed ? out : in, *y = c->transposed ? in : out;
    size_t g = c->groups, xc = vx->n[2] / g, yc = vy->n[2] / g, area = c->kernel[0] * c->kernel[1];
    size_t planex = vx->n[0] * vx->n[1], planey = vy->n[0] * vy->n[1], inputs = c->in.n[2] / g;
    if (area == 1 && planex == 1 && planey == 1 && g == 1 && !c->transposed && !c->before[0] && !c->before[1]) {
        for (size_t o = 0; o < yc; o++, w += xc) {
            float sum = 0, dy = y[o];
            switch (to) {
            case TO_Y:
                for (size_t i = 0; i < xc; i++) sum += w[i] * x[i];
                y[o] += sum;
                break;
            case TO_X:
                for (size_t i = 0; i < xc; i++) x[i] += dy * w[i];
                break;
            case TO_W:
                for (size_t i = 0; i < xc; i++) w[i] += dy * x[i];
                break;
            }
        }
        return;
    }
    for (size_t ky = 0; ky < c->kernel[1]; ky++)
        for (size_t kx = 0; kx < c->kernel[0]; kx++) {
            size_t x0, x1, y0, y1;
            span(c, 0, kx, vx->n[0], vy->n[0], &x0, &x1);
            span(c, 1, ky, vx->n[1], vy->n[1], &y0, &y1);
            if (x0 >= x1 || y0 >= y1) continue;
            size_t at = kx + c->kernel[0] * ky;
            if (c->rotated) at = area - 1 - at;
            for (size_t j = 0; j < g; j++)
                for (size_t b = 0; b < yc; b++)
                    for (size_t a = 0; a < xc; a++) {
                        size_t o = c->transposed ? j * xc + a : j * yc + b, i = c->transposed ? b : a;
                        float *k = w + at + area * (i + inputs * o);
                        float *px = x + planex * (j * xc + a), *py = y + planey * (j * yc + b);
                        for (size_t r = y0; r < y1; r++) {
                            size_t line = r * c->stride[1] + ky * c->dilation[1] - c->before[1];
                            size_t first = x0 * c->stride[0] + kx * c->dilation[0] - c->before[0];
                            row(to, py + r * vy->n[0] + x0, px + line * vx->n[0] + first, k, x1 - x0, c->stride[0]);
                        }
                    }
        }
}

/* The weights as kernel width, height, inputs of a group, outputs, the first fastest. */
static void load_weights(const Compute *c, float *w) {
    if (!c->packed) {
        bn_load(&c->weights, w);
        for (size_t i = 0; c->weights.type == BNNSDataTypeBoolean && i < bn_count(&c->weights); i++) w[i] = -w[i]; /* as macOS */
        return;
    }
    const size_t *n = c->weights.n;
    size_t inner = n[0] * n[1] * n[2];
    for (size_t o = 0; o < n[3]; o++)
        for (size_t i = 0; i < inner; i++) *w++ = bn_vget(&c->weights, o % 32 + 32 * (i + inner * (o / 32)));
}

/* Softmax runs over a vector, or over each channel's plane; the channels of a single pixel
 * are a vector. (macOS's input gradient alone takes each row by itself, at odds with the
 * layer's output and its other gradients. Finch's agrees with the output.) */
static size_t activation_run(const Compute *c) {
    if (bn_activation_elementwise(c->activation.function)) return bn_count(&c->out);
    size_t plane = c->out.n[0] * c->out.n[1];
    return plane == 1 ? c->out.n[2] : plane;
}

static void activate(const Compute *c, float *y) {
    size_t run = activation_run(c);
    if (!bn_activation_known(c->activation.function)) return; /* macOS ignores it */
    for (size_t i = 0; i < bn_count(&c->out); i += run) bn_activate_n(&c->activation, y + i, run);
}

/* dy, in place, from after the activation to before it. */
static bool activate_backward(const Compute *c, const float *y, float *dy, float *t) {
    size_t run = activation_run(c), n = bn_count(&c->out);
    for (size_t i = 0; i < n; i += run)
        if (!bn_activate_backward(&c->activation, NULL, y + i, dy + i, t + i, run)) return false;
    memcpy(dy, t, n * sizeof(float));
    return true;
}

static bool too_close(const View *v, size_t batch, size_t stride) { return batch > 1 && stride < bn_count(v); }

static int compute_apply(bn_filter *f, size_t batch, const void *in, size_t in_stride, void *out, size_t out_stride) {
    Compute *c = (Compute *)f;
    if (!in) return BN_FAIL;
    if (f->kind != BN_FC && (too_close(&c->in, batch, in_stride) || too_close(&c->out, batch, out_stride))) return BN_FAIL;
    size_t nx = bn_count(&c->in), ny = bn_count(&c->out), nw = bn_count(&c->weights), plane = c->out.n[0] * c->out.n[1];
    float *x = malloc((nx + ny + nw + 1) * sizeof(float)), *y = x + nx, *w = y + ny;
    if (!x) return BN_FAIL;
    View vi = c->in, vo = c->out;
    load_weights(c, w);
    for (size_t b = 0; b < batch; b++) {
        bn_at(&vi, bn_step(in, vi.type, b * in_stride));
        bn_at(&vo, bn_step(out, vo.type, b * out_stride));
        bn_load(&vi, x);
        memset(y, 0, ny * sizeof(float));
        walk(c, c->transposed ? TO_X : TO_Y, x, y, w);
        if (c->bias.p)
            for (size_t i = 0; i < ny; i++) y[i] += bn_vget(&c->bias, i / plane);
        activate(c, y);
        bn_store(&vo, y);
    }
    free(x);
    return 0;
}

/* A gradient's place: the forward tensor's shape, contiguous, with the gradient's type. */
static bool delta(const Desc *d, const View *like, View *v) {
    View given;
    if (!d->data || !bn_view(d, &given) || !bn_contiguous(&given)) return false;
    *v = *like;
    pack(v);
    v->p = d->data;
    v->type = d->data_type;
    v->scale = 1;
    v->bias = 0;
    return true;
}

static bool trains(uint32_t type) { return type == BN_F32 || type == BN_BF16; }

static int compute_backward(bn_filter *f, const bn_backward *b) {
    Compute *c = (Compute *)f;
    bool full = f->kind == BN_FC, active = c->activation.function != BNNSActivationFunctionIdentity;
    int fail = full ? 1 : BN_FAIL; /* macOS's fully connected layers fail with 1 */
    View vdy, vdx, vdw, vdb, vx = c->in, vy = c->out, channels = {.rank = 1, .n = {c->out.n[2]}};
    const Desc *dw = b->weights_delta, *db = full && !c->bias.p ? NULL : b->bias_delta;
    if (!b->out_delta) return BN_FAIL;
    if (!b->in_delta && !dw && !db) return full ? 0 : BN_FAIL;
    if (!trains(b->out_delta->data_type)) return BN_FAIL;
    if (!delta(b->out_delta, &c->out, &vdy)) return fail;
    if (b->in_delta && (!delta(b->in_delta, &c->in, &vdx) || !trains(vdx.type))) return fail;
    if (db && (!delta(db, &channels, &vdb) || !trains(vdb.type))) return fail;
    if (dw && (!b->in || !dw->data || !trains(dw->data_type))) return fail;
    if (active && (!b->out || !bn_activation_known(c->activation.function) || !bn_backward_from_output(&c->activation))) return fail;
    if (full) {
        if (dw && (!bn_view(dw, &vdw) || bn_count(&vdw) != bn_count(&c->weights))) return fail;
        if (dw && dw->layout == BNNSDataLayoutColumnMajorMatrix) {
            View t = vdw;
            vdw.n[0] = t.n[1], vdw.s[0] = t.s[1], vdw.n[1] = t.n[0], vdw.s[1] = t.s[0];
        }
    } else {
        /* training needs the client's own weights, whose gradient isn't accumulated */
        if ((c->groups == 1 && !(f->flags & BNNSFlagsUseClientPtr)) || c->packed) return BN_FAIL;
        if (c->transposed && c->groups > 1) return BN_FAIL;
        uint32_t adds = BNNSNDArrayFlagBackpropAccumulate;
        if ((dw && (dw->flags & adds)) || (db && (db->flags & adds))) return BN_FAIL;
        if (vdy.type != c->out.type || (b->in_delta && vdx.type != c->in.type)) return BN_FAIL;
        if (too_close(&c->out, b->batch, b->out_delta_stride)) return 1;
        if (dw && !delta(dw, &c->weights, &vdw)) return BN_FAIL;
    }
    size_t nx = bn_count(&c->in), ny = bn_count(&c->out), nw = bn_count(&c->weights);
    size_t plane = c->out.n[0] * c->out.n[1], total = 2 * nx + 3 * ny + 2 * nw + c->out.n[2];
    float *x = calloc(total + 1, sizeof(float));
    if (!x) return fail;
    float *dx = x + nx, *y = dx + nx, *dy = y + ny, *w = dy + ny, *gw = w + nw, *gb = gw + nw, *t = gb + c->out.n[2];
    int r = 0;
    load_weights(c, w);
    for (size_t k = 0; k < b->batch && !r; k++) {
        bn_at(&vdy, bn_step(b->out_delta->data, vdy.type, k * b->out_delta_stride));
        bn_load(&vdy, dy);
        if (active) {
            bn_at(&vy, bn_step(b->out, vy.type, k * b->out_stride));
            bn_load(&vy, y);
            if (!activate_backward(c, y, dy, t)) {
                r = fail;
                break;
            }
        }
        if (b->in_delta) {
            memset(dx, 0, nx * sizeof(float));
            walk(c, c->transposed ? TO_Y : TO_X, dx, dy, w);
            bn_at(&vdx, bn_step(b->in_delta->data, vdx.type, k * b->in_delta_stride));
            bn_store_delta(b->in_delta, &vdx, dx);
        }
        if (dw) {
            bn_at(&vx, bn_step(b->in, vx.type, k * b->in_stride));
            bn_load(&vx, x);
            walk(c, TO_W, x, dy, gw);
        }
        for (size_t i = 0; db && i < ny; i++) gb[i / plane] += dy[i];
    }
    if (!r && dw) bn_store_delta(dw, &vdw, gw);
    if (!r && db) bn_store_delta(db, &vdb, gb);
    free(x);
    return r;
}

static void compute_destroy(bn_filter *f) {
    Compute *c = (Compute *)f;
    bn_filter_release(f, c->weights_copy);
    bn_filter_release(f, c->bias_copy);
}

/* 8-bit signed convolutions into these types are done on the plain integers. */
static bool unscaled(uint32_t in, uint32_t weights, uint32_t out) {
    return in == BNNSDataTypeInt8 && weights == BNNSDataTypeInt8
        && (bn_is_float(out) || out == BNNSDataTypeInt8 || out == BNNSDataTypeInt32);
}

static bool output_type(uint32_t in, uint32_t weights, uint32_t out) {
    bool bytes = bn_type_size(in) == 1 && bn_type_size(weights) == 1;
    return bn_is_float(out) || (bytes && bn_is_int(out) && bn_type_size(out) <= 4);
}

/* Copies what the shape in `like` needs of the client's memory and installs it. */
static Compute *make(const Compute *like, enum bn_kind kind, Desc weights, Desc bias, const BNNSFilterParameters *params) {
    Compute *c = bn_filter_new(sizeof *c, kind, params);
    if (!c) return NULL;
    bn_filter base = c->base;
    *c = *like;
    c->base = base;
    c->base.apply = compute_apply;
    c->base.backward = compute_backward;
    c->base.destroy = compute_destroy;
    bias.layout = BNNSDataLayoutVector;
    bias.size[0] = c->out.n[2];
    bias.stride[0] = 0;
    if (!bn_filter_keep(&c->base, &weights, &c->weights_copy)
        || (bias.data && !bn_filter_keep(&c->base, &bias, &c->bias_copy))) {
        BNNSFilterDestroy(c);
        return NULL;
    }
    c->weights.p = weights.data;
    bn_view(&bias, &c->bias);
    return c;
}

/* A vector, or an image with a single axis longer than 1, as an image of that many channels. */
static bool as_channels(const Desc *d, View *v) {
    if (!bn_view(d, v) || (v->rank != 1 && d->layout != BNNSDataLayoutImageCHW)) return false;
    size_t n = bn_count(v);
    if (v->rank == 3 && v->n[0] != n && v->n[2] != n) return false;
    v->rank = 3;
    v->n[0] = v->n[1] = 1;
    v->n[2] = n;
    pack(v);
    return true;
}

BNNSFilter BNNSFilterCreateLayerFullyConnected(const BNNSLayerParametersFullyConnected *p, const BNNSFilterParameters *params) {
    Compute c = {.kernel = {1, 1}, .stride = {1, 1}, .dilation = {1, 1}, .groups = 1};
    View w;
    if (!p || !p->w_desc.data || !as_channels(&p->i_desc, &c.in) || !as_channels(&p->o_desc, &c.out)) return NULL;
    if (p->w_desc.layout == BNNSDataLayoutFullyConnectedSparse) {
        BNNSLayerParametersFullyConnected dense = *p;
        if (!bn_unpack(&p->w_desc, c.in.n[2], c.out.n[2], &dense.w_desc)) return NULL;
        BNNSFilterParameters copy = params ? *params : (BNNSFilterParameters){0};
        copy.flags &= ~(uint32_t)BNNSFlagsUseClientPtr; /* which also means it can't be trained */
        BNNSFilter f = BNNSFilterCreateLayerFullyConnected(&dense, &copy);
        free(dense.w_desc.data);
        return f;
    }
    uint32_t in = c.in.type, wt = p->w_desc.data_type, out = c.out.type;
    bool columns = p->w_desc.layout == BNNSDataLayoutColumnMajorMatrix;
    if ((p->w_desc.layout != BNNSDataLayoutRowMajorMatrix && !columns) || !bn_view(&p->w_desc, &w)) return NULL;
    /* integer inputs are signed, with weights of the same type or floating point */
    if (!bn_is_float(in) && in != BNNSDataTypeInt8 && in != BNNSDataTypeInt16) return NULL;
    if (!bn_is_float(wt) && (bn_is_float(in) ? !bn_is_int(wt) && wt != BNNSDataTypeBoolean : wt != in)) return NULL;
    if (!bn_is_float(out)) return NULL;
    if (p->bias.data && (p->bias.data_type != BN_F32 || out == BN_F16)) return NULL;
    if (w.n[columns] != c.in.n[2] || w.n[!columns] != c.out.n[2]) return NULL;
    c.weights = w;
    c.weights.rank = 4;
    c.weights.n[0] = c.weights.n[1] = c.weights.s[0] = c.weights.s[1] = 1;
    c.weights.n[2] = w.n[columns], c.weights.s[2] = w.s[columns];
    c.weights.n[3] = w.n[!columns], c.weights.s[3] = w.s[!columns];
    c.activation = p->activation;
    return make(&c, BN_FC, p->w_desc, p->bias, params);
}

static bool convolves(uint32_t type) { return bn_is_float(type) || (bn_is_int(type) && bn_type_size(type) <= 4); }

/* Whether `small` positions of the kernel, spaced by the stride, fit in a side of `large`. */
static bool fits(const Compute *c, int axis, size_t large, size_t small, size_t after) {
    if (!large || !small || !c->kernel[axis]) return false;
    return (small - 1) * c->stride[axis] + (c->kernel[axis] - 1) * c->dilation[axis] + 1 <= large + c->before[axis] + after;
}

static BNNSFilter convolution(const BNNSLayerParametersConvolution *p, const BNNSFilterParameters *params, bool transposed) {
    Compute c = {.transposed = transposed};
    if (!p || !p->w_desc.data || p->i_desc.layout != BNNSDataLayoutImageCHW || p->o_desc.layout != BNNSDataLayoutImageCHW)
        return NULL;
    if (!bn_view(&p->i_desc, &c.in) || !bn_view(&p->o_desc, &c.out) || !bn_view(&p->w_desc, &c.weights)) return NULL;
    if (!convolves(c.in.type) || !convolves(c.weights.type) || !output_type(c.in.type, c.weights.type, c.out.type)) return NULL;
    if (unscaled(c.in.type, c.weights.type, c.out.type)) {
        c.in.scale = c.weights.scale = c.out.scale = 1;
        c.in.bias = c.weights.bias = c.out.bias = 0;
    }
    c.groups = p->groups > 1 ? p->groups : 1;
    bool swapped = false;
    switch ((uint32_t)p->w_desc.layout) {
    case BNNSDataLayoutConvolutionWeightsOIHW: c.rotated = false; break;
    case BNNSDataLayoutConvolutionWeightsOIHW_Pack32:
        if (transposed || c.groups > 1) return NULL;
        c.packed = true;
        break;
    case BNNSDataLayoutConvolutionWeightsIOHrWr:
        if (c.groups > 1) return NULL;
        swapped = true; /* fall through */
    case BNNSDataLayoutConvolutionWeightsOIHrWr:
        if (!transposed) return NULL;
        c.rotated = true;
        break;
    default: return NULL;
    }
    if (swapped) {
        View t = c.weights;
        c.weights.n[2] = t.n[3], c.weights.s[2] = t.s[3], c.weights.n[3] = t.n[2], c.weights.s[3] = t.s[2];
    }
    if (c.in.n[2] % c.groups || c.out.n[2] % c.groups || !c.in.n[2] || !c.out.n[2]) return NULL;
    if (c.weights.n[2] != c.in.n[2] / c.groups || c.weights.n[3] != c.out.n[2]) return NULL;
    size_t after[2];
    bool even = p->x_padding || p->y_padding;
    for (int k = 0; k < 2; k++) {
        size_t stride = k ? p->y_stride : p->x_stride, dilation = k ? p->y_dilation_stride : p->x_dilation_stride;
        size_t both = k ? p->y_padding : p->x_padding;
        c.kernel[k] = c.weights.n[k];
        c.stride[k] = stride ? stride : 1;
        c.dilation[k] = dilation ? dilation : 1;
        c.before[k] = even ? both : p->pad[2 * k];
        after[k] = even ? both : p->pad[2 * k + 1];
    }
    const View *large = transposed ? &c.out : &c.in, *small = transposed ? &c.in : &c.out;
    for (int k = 0; k < 2; k++)
        if (!fits(&c, k, large->n[k], small->n[k], after[k])) return NULL;
    c.activation = p->activation;
    return make(&c, transposed ? BN_TCONV : BN_CONV, p->w_desc, p->bias, params);
}

BNNSFilter BNNSFilterCreateLayerConvolution(const BNNSLayerParametersConvolution *p, const BNNSFilterParameters *params) {
    return convolution(p, params, false);
}

BNNSFilter BNNSFilterCreateLayerTransposedConvolution(const BNNSLayerParametersConvolution *p, const BNNSFilterParameters *params) {
    return convolution(p, params, true);
}

/* The first version of the API, by way of the second */

Desc bn_image(const BNNSImageStackDescriptor *d) {
    return (Desc){.layout = BNNSDataLayoutImageCHW, .size = {d->width, d->height, d->channels},
        .stride = {1, d->row_stride, d->image_stride}, .data_type = d->data_type, .data_scale = d->data_scale,
        .data_bias = d->data_bias};
}

Desc bn_layer_data(const BNNSLayerData *d, BNNSDataLayout layout, size_t a, size_t b, size_t c, size_t e) {
    return (Desc){.layout = layout, .size = {a, b, c, e}, .data = (void *)d->data, .data_type = d->data_type,
        .data_scale = d->data_scale, .data_bias = d->data_bias};
}

static Desc vector(const BNNSVectorDescriptor *d) {
    return (Desc){.layout = BNNSDataLayoutVector, .size = {d->size}, .data_type = d->data_type,
        .data_scale = d->data_scale, .data_bias = d->data_bias};
}

BNNSFilter BNNSFilterCreateConvolutionLayer(const BNNSImageStackDescriptor *in_desc, const BNNSImageStackDescriptor *out_desc,
    const BNNSConvolutionLayerParameters *p, const BNNSFilterParameters *params) {
    if (!in_desc || !out_desc || !p || in_desc->channels != p->in_channels || out_desc->channels != p->out_channels) return NULL;
    BNNSLayerParametersConvolution q = {.i_desc = bn_image(in_desc), .o_desc = bn_image(out_desc),
        .w_desc = bn_layer_data(&p->weights, BNNSDataLayoutConvolutionWeightsOIHW, p->k_width, p->k_height,
            p->in_channels, p->out_channels),
        .bias = bn_layer_data(&p->bias, BNNSDataLayoutVector, p->out_channels, 0, 0, 0), .activation = p->activation,
        .x_stride = p->x_stride, .y_stride = p->y_stride, .x_padding = p->x_padding, .y_padding = p->y_padding};
    return convolution(&q, params, false);
}

BNNSFilter BNNSFilterCreateFullyConnectedLayer(const BNNSVectorDescriptor *in_desc, const BNNSVectorDescriptor *out_desc,
    const BNNSFullyConnectedLayerParameters *p, const BNNSFilterParameters *params) {
    if (!in_desc || !out_desc || !p || in_desc->size != p->in_size || out_desc->size != p->out_size) return NULL;
    BNNSLayerParametersFullyConnected q = {.i_desc = vector(in_desc), .o_desc = vector(out_desc),
        .w_desc = bn_layer_data(&p->weights, BNNSDataLayoutRowMajorMatrix, p->in_size, p->out_size, 0, 0),
        .bias = bn_layer_data(&p->bias, BNNSDataLayoutVector, p->out_size, 0, 0, 0), .activation = p->activation};
    return BNNSFilterCreateLayerFullyConnected(&q, params);
}
