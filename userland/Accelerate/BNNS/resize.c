/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Resizing: any axes of a tensor, or boxes cut from images. */
#include "internal.h"

/* Resize */

typedef struct {
    bn_filter base;
    View in, out;
    bool linear, corners;
} Resize;

/* One output position along an axis: a share of input `at`, the rest of the next one. */
typedef struct { size_t at; float rest; } Sample;

static Sample sample(double position, size_t n) {
    position = fmin(fmax(position, 0), (double)(n - 1));
    Sample s = {.at = (size_t)position};
    if (s.at + 1 >= n) s.at = n - 1;
    else s.rest = (float)(position - (double)s.at);
    return s;
}

static Sample resize_sample(const Resize *l, size_t i, size_t n, size_t m) {
    if (n == m) return (Sample){i, 0};
    if (!l->linear) return (Sample){i * n / m, 0};
    if (l->corners) return sample(m > 1 ? (double)i * (double)(n - 1) / (double)(m - 1) : 0, n);
    return sample(((double)i + .5) * (double)n / (double)m - .5, n);
}

/* y = the resized x, or dx += what dy gives back. Both are contiguous, first axis fastest. */
static bool resize(const Resize *l, const float *x, float *y, const float *dy, float *dx) {
    int rank = l->in.rank;
    Sample *samples[BN_RANK];
    size_t s[BN_RANK], total = 0, natural = 1;
    for (int k = 0; k < rank; k++) s[k] = natural, natural *= l->in.n[k], total += l->out.n[k];
    Sample *all = malloc((total + 1) * sizeof *all), *next = all;
    if (!all) return false;
    for (int k = 0; k < rank; k++) {
        samples[k] = next;
        for (size_t i = 0; i < l->out.n[k]; i++) *next++ = resize_sample(l, i, l->in.n[k], l->out.n[k]);
    }
    size_t o[BN_RANK] = {0}, flat = 0;
    do {
        float sum = 0;
        for (unsigned corner = 0; corner < 1u << rank; corner++) {
            size_t at = 0;
            float weight = 1;
            for (int k = 0; k < rank && weight; k++) {
                Sample p = samples[k][o[k]];
                bool upper = corner >> k & 1;
                at += (p.at + upper) * s[k];
                weight *= upper ? p.rest : 1 - p.rest;
            }
            if (!weight) continue;
            if (dy) dx[at] += weight * dy[flat];
            else sum += weight * x[at];
        }
        if (!dy) y[flat] = sum;
        flat++;
    } while (bn_next(o, l->out.n, rank));
    free(all);
    return true;
}

static int resize_apply(bn_filter *f, size_t batch, const void *in, size_t in_stride, void *out, size_t out_stride) {
    Resize *l = (Resize *)f;
    if (!in) return BN_FAIL;
    size_t nx = bn_count(&l->in);
    float *x = malloc((nx + bn_count(&l->out)) * sizeof *x);
    bool ok = x;
    for (size_t b = 0; ok && b < batch; b++) {
        bn_at(&l->in, bn_step(in, l->in.type, b * in_stride));
        bn_at(&l->out, bn_step(out, l->out.type, b * out_stride));
        bn_load(&l->in, x);
        ok = resize(l, x, x + nx, NULL, NULL);
        if (ok) bn_store(&l->out, x + nx);
    }
    free(x);
    return ok ? 0 : BN_FAIL;
}

static int resize_backward(bn_filter *f, const bn_backward *b) {
    Resize *l = (Resize *)f;
    const Desc *dx = b->in_delta, *dy = b->out_delta;
    View vdx, vdy;
    if (!dx || !dy || !dx->data || !dy->data || !bn_view(dx, &vdx) || !bn_view(dy, &vdy)) return BN_FAIL;
    if (!bn_is_float(vdx.type) || !bn_is_float(vdy.type)) return BN_FAIL;
    if (!bn_same_sizes(&vdx, &l->in) || !bn_same_sizes(&vdy, &l->out)) return BN_FAIL;
    size_t nx = bn_count(&l->in);
    float *t = malloc((nx + bn_count(&l->out)) * sizeof *t);
    bool ok = t;
    for (size_t k = 0; ok && k < b->batch; k++) {
        bn_at(&vdx, bn_step(dx->data, vdx.type, k * b->in_delta_stride));
        bn_at(&vdy, bn_step(dy->data, vdy.type, k * b->out_delta_stride));
        bn_load(&vdy, t + nx);
        memset(t, 0, nx * sizeof *t);
        ok = resize(l, NULL, NULL, t + nx, t);
        if (ok) bn_store_delta(dx, &vdx, t);
    }
    free(t);
    return ok ? 0 : BN_FAIL;
}

BNNSFilter BNNSFilterCreateLayerResize(const BNNSLayerParametersResize *p, const BNNSFilterParameters *params) {
    View in, out;
    if (!p || !bn_view(&p->i_desc, &in) || !bn_view(&p->o_desc, &out) || in.rank != out.rank) return NULL;
    if (in.type != out.type || (in.type != BN_F32 && in.type != BN_F16) || !bn_count(&in) || !bn_count(&out)) return NULL;
    if (p->method > BNNSInterpolationMethodLinear) return NULL;
    int up = 0, down = 0;
    for (int k = 0; k < in.rank; k++) up += out.n[k] > in.n[k], down += out.n[k] < in.n[k];
    if ((up && down) || (p->method == BNNSInterpolationMethodLinear && up + down > 2)) return NULL;
    Resize *l = bn_filter_new(sizeof *l, BN_RESIZE, params);
    if (!l) return NULL;
    l->base.apply = resize_apply;
    l->base.backward = resize_backward;
    l->in = in;
    l->out = out;
    l->linear = p->method == BNNSInterpolationMethodLinear;
    l->corners = p->align_corners;
    return l;
}

/* Crop and resize */

typedef struct {
    const BNNSLayerParametersCropResize *p;
    View image, roi, out;
} Crop;

/* In single precision, as macOS computes them: it decides what is just inside.
 * Where output i of m falls along an axis of n for a box from `from` to `to`. */
static float crop_position(BNNSLinearSamplingMode mode, float from, float to, size_t i, size_t m, size_t n) {
    float length = to - from, at = (float)i, count = (float)m;
    switch (mode) {
    case BNNSLinearSamplingDefault: return m > 1 ? from + at * (length + 1 - (float)n / count) / (count - 1) : from;
    case BNNSLinearSamplingAlignCorners:
        if (m == 1) return from + length / 2;
        return from + at * length / (count - 1);
    case BNNSLinearSamplingUnalignCorners: return from + (at + .5f) * length / count - .5f;
    case BNNSLinearSamplingStrictAlignCorners: return m > 1 ? from + at * length / (count - 1) : from;
    default: return from + (at + .5f) * fmaxf(1, length) / count;
    }
}

static bool crop_views(Crop *c, const Desc *image, const Desc *roi, const Desc *out) {
    const BNNSLayerParametersCropResize *p = c->p;
    if (!p || !image || !roi || !out || !image->data || !roi->data || !out->data) return false;
    if (!bn_view(image, &c->image) || !bn_view(roi, &c->roi) || !bn_view(out, &c->out)) return false;
    if (c->image.type != BN_F32 || c->roi.type != BN_F32 || c->out.type != BN_F32) return false;
    if (c->image.rank != 4 || c->roi.rank != 2 || c->out.rank != 5) return false;
    if (c->roi.n[0] != 4 && c->roi.n[0] != 5) return false;
    if (c->out.n[4] != c->roi.n[1] || c->out.n[2] != c->image.n[2]) return false;
    if (c->out.n[3] != (c->roi.n[0] == 5 ? 1 : c->image.n[3])) return false;
    if (!bn_count(&c->image) || p->method != BNNSInterpolationMethodLinear) return false;
    return p->sampling_mode <= BNNSLinearSamplingOffsetCorners && p->box_coordinate_mode <= BNNSCenterSizeWidthFirst;
}

/* The boxes' pixels into out, or out's gradient, taken from out, into dx. */
static void crop(const Crop *c, float *dx) {
    const View *in = &c->image, *out = &c->out;
    size_t width = in->n[0], height = in->n[1];
    for (size_t box = 0; box < out->n[4]; box++) {
        float r[5];
        for (size_t k = 0; k < c->roi.n[0]; k++) r[k] = bn_vget(&c->roi, k * c->roi.s[0] + box * c->roi.s[1]);
        bool indexed = c->roi.n[0] == 5;
        if (indexed && !(r[0] >= 0 && r[0] < (float)in->n[3])) continue; /* as in macOS, left as it was */
        const float *b = r + indexed;
        bool wide = c->p->box_coordinate_mode & 1; /* width first */
        float from[2] = {b[!wide], b[wide]}, to[2] = {b[2 + !wide], b[2 + wide]}; /* x, y */
        for (int k = 0; k < 2; k++) {
            if (c->p->box_coordinate_mode >= BNNSCenterSizeHeightFirst) {
                float middle = from[k], size = to[k];
                from[k] = middle - size / 2, to[k] = middle + size / 2;
            }
            float scale = c->p->spatial_scale * (c->p->normalized_coordinates ? (float)(in->n[k] - 1) : 1);
            from[k] *= scale, to[k] *= scale;
        }
        size_t i[5] = {0, 0, 0, 0, box};
        for (i[1] = 0; i[1] < out->n[1]; i[1]++)
            for (i[0] = 0; i[0] < out->n[0]; i[0]++) {
                float x = crop_position(c->p->sampling_mode, from[0], to[0], i[0], out->n[0], width);
                float y = crop_position(c->p->sampling_mode, from[1], to[1], i[1], out->n[1], height);
                bool inside = x >= 0 && y >= 0 && x <= (float)(width - 1) && y <= (float)(height - 1);
                Sample sx = {0}, sy = {0};
                if (inside) sx = sample(x, width), sy = sample(y, height);
                for (i[3] = 0; i[3] < out->n[3]; i[3]++)
                    for (i[2] = 0; i[2] < out->n[2]; i[2]++) {
                        size_t o = bn_off(out, i), batch = indexed ? (size_t)r[0] : i[3];
                        if (!inside) {
                            if (!dx) bn_vput(out, o, c->p->extrapolation_value);
                            continue;
                        }
                        float sum = 0;
                        for (int corner = 0; corner < 4; corner++) {
                            float weight = (corner & 1 ? sx.rest : 1 - sx.rest) * (corner & 2 ? sy.rest : 1 - sy.rest);
                            if (!weight) continue;
                            size_t px = sx.at + (corner & 1), py = sy.at + (corner >> 1);
                            if (dx) dx[px + width * (py + height * (i[2] + in->n[2] * batch))] += weight * bn_vget(out, o);
                            else sum += weight * bn_vget(in, bn_off(in, (size_t[]){px, py, i[2], batch}));
                        }
                        if (!dx) bn_vput(out, o, sum);
                    }
            }
    }
}

int BNNSCropResize(const BNNSLayerParametersCropResize *layer_params, const BNNSNDArrayDescriptor *input,
    const BNNSNDArrayDescriptor *roi, BNNSNDArrayDescriptor *output, const BNNSFilterParameters *params) {
    Crop c = {.p = layer_params};
    if (!crop_views(&c, input, roi, output)) return BN_FAIL;
    crop(&c, NULL);
    return 0;
}

int BNNSCropResizeBackward(const BNNSLayerParametersCropResize *layer_params, BNNSNDArrayDescriptor *in_delta,
    const BNNSNDArrayDescriptor *roi, const BNNSNDArrayDescriptor *out_delta, const BNNSFilterParameters *params) {
    Crop c = {.p = layer_params};
    if (!crop_views(&c, in_delta, roi, out_delta)) return BN_FAIL;
    float *dx = calloc(bn_count(&c.image), sizeof *dx);
    if (!dx) return BN_FAIL;
    crop(&c, dx);
    bn_store_delta(in_delta, &c.image, dx);
    free(dx);
    return 0;
}
