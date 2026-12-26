/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Activation functions, their gradients and the activation and conversion layer. */
#include "internal.h"

#define SELU_SCALE 1.0507009873554804934193349852946f
#define SELU_ALPHA 1.6732632423543772848170429916717f

bool bn_activation_known(uint32_t function) { return function <= BNNSActivationFunctionGELUApproximationSigmoid; }

bool bn_activation_elementwise(uint32_t function) {
    switch (function) {
    case BNNSActivationFunctionSoftmax: case BNNSActivationFunctionLogSoftmax: case BNNSActivationFunctionGumbel:
    case BNNSActivationFunctionGumbelMax: case BNNSActivationFunctionPReLUPerChannel:
    case BNNSActivationFunctionIntegerLinearSaturatePerChannel:
        return false;
    default: return bn_activation_known(function);
    }
}

static float sigmoid(float x) { return 1 / (1 + expf(-x)); }
static float relu6(float x) { return fminf(fmaxf(x, 0), 6); }
static float softplus(float x) { return x > 0 ? x + log1pf(expf(-x)) : log1pf(expf(x)); }

float bn_activate(const BNNSActivation *f, float x) {
    float a = f->alpha, b = f->beta;
    switch (f->function) {
    case BNNSActivationFunctionRectifiedLinear: return x < 0 ? 0 : x;
    case BNNSActivationFunctionLeakyRectifiedLinear: return x < 0 ? a * x : x;
    case BNNSActivationFunctionSigmoid: return sigmoid(x);
    case BNNSActivationFunctionTanh: return tanhf(x);
    case BNNSActivationFunctionScaledTanh: return a * tanhf(x * b);
    case BNNSActivationFunctionAbs: return fabsf(x);
    case BNNSActivationFunctionLinear: return a * x;
    case BNNSActivationFunctionClamp: return fminf(fmaxf(x, a), b);
    case BNNSActivationFunctionGELUApproximation: return 0.5f * x * (1 + tanhf(a * (x + b * x * x * x)));
    case BNNSActivationFunctionHardSigmoid: return fmaxf(0, fminf(1, a * x + b));
    case BNNSActivationFunctionSoftplus: return a * softplus(b * x);
    case BNNSActivationFunctionSoftsign: return x / (1 + fabsf(x));
    case BNNSActivationFunctionELU: return x < 0 ? a * expm1f(x) : x;
    case BNNSActivationFunctionClampedLeakyRectifiedLinear: return fminf(x < 0 ? a * x : x, b);
    case BNNSActivationFunctionLinearWithBias: return a * x + b;
    case BNNSActivationFunctionLogSigmoid: return -softplus(-x);
    case BNNSActivationFunctionSELU: return SELU_SCALE * (x < 0 ? SELU_ALPHA * expm1f(x) : x);
    case BNNSActivationFunctionCELU: return x < 0 ? a * expm1f(x / a) : x;
    case BNNSActivationFunctionHardShrink: return fabsf(x) <= fabsf(a) ? 0 : x;
    case BNNSActivationFunctionSoftShrink: return fabsf(x) <= fabsf(a) ? 0 : x - copysignf(a, x);
    case BNNSActivationFunctionTanhShrink: return x - tanhf(x);
    case BNNSActivationFunctionThreshold: return x <= a ? b : x;
    case BNNSActivationFunctionGELUApproximation2: return x * relu6(x + 3) / 6;
    case BNNSActivationFunctionSiLU: return x * sigmoid(x);
    case BNNSActivationFunctionReLU6: return relu6(x);
    case BNNSActivationFunctionErf: return erff(x);
    case BNNSActivationFunctionGELU: return 0.5f * x * (1 + erff(x * (float)M_SQRT1_2));
    case BNNSActivationFunctionGELUApproximationSigmoid: return x * sigmoid(1.702f * x);
    default: return x;
    }
}

static void softmax(float *x, size_t n, bool log) {
    float top = -INFINITY, sum = 0;
    for (size_t i = 0; i < n; i++) top = fmaxf(top, x[i]);
    for (size_t i = 0; i < n; i++) sum += expf(x[i] - top);
    if (log) sum = logf(sum);
    for (size_t i = 0; i < n; i++) x[i] = log ? x[i] - top - sum : expf(x[i] - top) / sum;
}

static float gumbel_noise(const BNNSActivation *f) {
    float u = (float)arc4random() * 0x1p-32f;
    return -logf(-logf(f->alpha * u + f->beta) + f->beta);
}

void bn_activate_n(const BNNSActivation *a, float *x, size_t n) {
    switch (a->function) {
    case BNNSActivationFunctionIdentity: return;
    case BNNSActivationFunctionSoftmax: softmax(x, n, false); return;
    case BNNSActivationFunctionLogSoftmax: softmax(x, n, true); return;
    case BNNSActivationFunctionGumbel:
        for (size_t i = 0; i < n; i++) x[i] = gumbel_noise(a);
        return;
    case BNNSActivationFunctionGumbelMax:
        for (size_t i = 0; i < n; i++) x[i] += gumbel_noise(a);
        return;
    default:
        for (size_t i = 0; i < n; i++) x[i] = bn_activate(a, x[i]);
    }
}

bool bn_backward_from_output(const BNNSActivation *a) {
    switch (a->function) {
    case BNNSActivationFunctionLeakyRectifiedLinear: case BNNSActivationFunctionClampedLeakyRectifiedLinear:
        return a->alpha > 0;
    case BNNSActivationFunctionThreshold: return a->beta <= a->alpha;
    case BNNSActivationFunctionIdentity: case BNNSActivationFunctionRectifiedLinear: case BNNSActivationFunctionSigmoid:
    case BNNSActivationFunctionLogSigmoid: case BNNSActivationFunctionTanh: case BNNSActivationFunctionLinear:
    case BNNSActivationFunctionClamp: case BNNSActivationFunctionSoftmax: case BNNSActivationFunctionHardSigmoid:
    case BNNSActivationFunctionSoftplus: case BNNSActivationFunctionSoftsign: case BNNSActivationFunctionELU:
    case BNNSActivationFunctionSELU: case BNNSActivationFunctionCELU: case BNNSActivationFunctionLinearWithBias:
    case BNNSActivationFunctionLogSoftmax: case BNNSActivationFunctionHardShrink:
    case BNNSActivationFunctionSoftShrink:
    case BNNSActivationFunctionReLU6: case BNNSActivationFunctionScaledTanh:
        return true;
    default: return false;
    }
}

static float slope(const BNNSActivation *f, const float *px, float y) {
    float a = f->alpha, b = f->beta, x = px ? *px : 0, s;
    switch (f->function) {
    case BNNSActivationFunctionIdentity: return 1;
    case BNNSActivationFunctionRectifiedLinear: return (px ? x : y) > 0;
    case BNNSActivationFunctionLeakyRectifiedLinear: return (px ? x : y) > 0 ? 1 : a;
    case BNNSActivationFunctionSigmoid: return y * (1 - y);
    case BNNSActivationFunctionTanh: return 1 - y * y;
    case BNNSActivationFunctionScaledTanh: s = y / a; return a * b * (1 - s * s);
    case BNNSActivationFunctionAbs: return x < 0 ? -1 : x > 0;
    case BNNSActivationFunctionLinear: case BNNSActivationFunctionLinearWithBias: return a;
    case BNNSActivationFunctionClamp: return px ? x > a && x < b : y > a && y < b;
    case BNNSActivationFunctionGELUApproximation: {
        float t = tanhf(a * (x + b * x * x * x));
        return 0.5f * (1 + t) + 0.5f * x * (1 - t * t) * a * (1 + 3 * b * x * x);
    }
    case BNNSActivationFunctionHardSigmoid:
        return (px ? x > -b / a && x < (1 - b) / a : y > 0 && y < 1) ? a : 0;
    case BNNSActivationFunctionSoftplus: return a * b * -expm1f(-y / a);
    case BNNSActivationFunctionSoftsign: s = 1 - fabsf(y); return s * s;
    case BNNSActivationFunctionELU: return (px ? x : y) > 0 ? 1 : y + a;
    case BNNSActivationFunctionClampedLeakyRectifiedLinear:
        if (!px) x = y > 0 ? y : y / a;
        return x > 0 ? x < b : a * x < b ? a : 0;
    case BNNSActivationFunctionLogSigmoid: return -expm1f(y);
    case BNNSActivationFunctionSELU: return (px ? x : y) > 0 ? SELU_SCALE : y + SELU_SCALE * SELU_ALPHA;
    case BNNSActivationFunctionCELU: return (px ? x : y) > 0 ? 1 : y / a + 1;
    case BNNSActivationFunctionHardShrink: case BNNSActivationFunctionSoftShrink: return y != 0;
    case BNNSActivationFunctionTanhShrink: s = tanhf(x); return s * s;
    case BNNSActivationFunctionThreshold: return px ? x > a : y != b;
    case BNNSActivationFunctionGELUApproximation2: return x <= -3 ? 0 : x >= 3 ? 1 : (2 * x + 3) / 6;
    case BNNSActivationFunctionSiLU: s = sigmoid(x); return s + x * s * (1 - s);
    case BNNSActivationFunctionReLU6: return y > 0 && y < 6;
    case BNNSActivationFunctionErf: return (float)M_2_SQRTPI * expf(-x * x);
    case BNNSActivationFunctionGELU:
        return 0.5f * (1 + erff(x * (float)M_SQRT1_2)) + x * expf(-x * x / 2) * 0.3989422804014327f;
    case BNNSActivationFunctionGELUApproximationSigmoid:
        s = sigmoid(1.702f * x);
        return s + 1.702f * x * s * (1 - s);
    default: return 1;
    }
}

bool bn_activate_backward(const BNNSActivation *a, const float *x, const float *y, const float *dy, float *dx, size_t n) {
    if (!x && !bn_backward_from_output(a)) return false;
    if (a->function == BNNSActivationFunctionSoftmax || a->function == BNNSActivationFunctionLogSoftmax) {
        bool log = a->function == BNNSActivationFunctionLogSoftmax;
        float sum = 0;
        for (size_t i = 0; i < n; i++) sum += log ? dy[i] : dy[i] * y[i];
        for (size_t i = 0; i < n; i++) dx[i] = log ? dy[i] - expf(y[i]) * sum : y[i] * (dy[i] - sum);
        return true;
    }
    for (size_t i = 0; i < n; i++) dx[i] = dy[i] * slope(a, x ? x + i : NULL, y ? y[i] : bn_activate(a, x[i]));
    return true;
}

/* The layer */

typedef struct {
    bn_filter f;
    BNNSActivation a;
    uint32_t axes;
    View in, out;
    float *alphas; /* PReLU's */
} Activation;

/* Integer inputs are converted without their scale when the output holds all their values
 * in the same signedness (up to 32 bits), as on macOS. */
static bool plain_copy(uint32_t in, uint32_t out) {
    uint32_t sign = BNNSDataTypeIntBit | BNNSDataTypeUIntBit;
    if (in == out) return true;
    return (in & sign) && (in & sign) == (out & sign) && bn_type_size(out) >= bn_type_size(in) && bn_type_size(out) <= 4;
}

static void convert(const Activation *l, const View *in, const View *out, size_t i, size_t o) {
    if (in->type == BNNSDataTypeBoolean && out->type != BNNSDataTypeBoolean) {
        /* macOS reads true as -1 here (and so unsigned types saturate to 0) */
        bn_put(out->type, out->p, o, in->p[i] ? -1 : 0, 1, 0);
    } else if (in->type == out->type) {
        size_t bytes = bn_type_size(in->type);
        memmove(out->p + o * bytes, in->p + i * bytes, bytes);
    } else if (plain_copy(in->type, out->type)) {
        int64_t x = bn_get_int(in->type, in->p, i);
        if (bn_type_size(out->type) == 2) ((int16_t *)out->p)[o] = (int16_t)x;
        else ((int32_t *)out->p)[o] = (int32_t)x;
    } else {
        bn_vput(out, o, bn_vget(in, i));
    }
}

/* An input, where macOS reads true as -1. */
static float input(const View *v, size_t i) {
    float x = bn_vget(v, i);
    return v->type == BNNSDataTypeBoolean ? -x : x;
}

static bool per_axis(uint32_t function) {
    return function == BNNSActivationFunctionSoftmax || function == BNNSActivationFunctionLogSoftmax;
}

/* The views of a whole batch: the batch is one more, slowest axis. */
static void batched(View *v, const void *data, size_t batch, size_t stride) {
    bn_at(v, data);
    v->n[v->rank] = batch;
    v->s[v->rank] = stride;
    v->rank++;
}

/* Runs a softmax, or its gradient, over each group of elements along the chosen axes. */
static int run_groups(Activation *l, const View *x, const View *y, const View *dy, const View *dx, bool accumulate) {
    const View *shape = x ? x : y;
    bool over[BN_RANK];
    size_t inner[BN_RANK], outer[BN_RANK], a[BN_RANK] = {0}, b[BN_RANK], at[BN_RANK], n = 1;
    for (int k = 0; k < shape->rank; k++) over[k] = l->axes >> k & 1;
    for (int k = 0; k < shape->rank; k++) {
        inner[k] = over[k] ? shape->n[k] : 1;
        outer[k] = over[k] ? 1 : shape->n[k];
        n *= inner[k];
    }
    if (!bn_count(shape)) return 0;
    float *buffer = malloc(3 * n * sizeof(float));
    if (!buffer) return BN_FAIL;
    float *value = buffer, *up = buffer + n, *down = up + n;
#define EACH(statement) do { \
        size_t i = 0; \
        memset(b, 0, sizeof b); \
        do { \
            for (int k = 0; k < shape->rank; k++) at[k] = a[k] + b[k]; \
            statement; \
            i++; \
        } while (bn_next(b, inner, shape->rank)); \
    } while (0)
    do {
        if (dy) {
            if (y) EACH(value[i] = bn_vget(y, bn_off(y, at)));
            else {
                EACH(value[i] = input(x, bn_off(x, at)));
                bn_activate_n(&l->a, value, n);
            }
            EACH(up[i] = bn_vget(dy, bn_off(dy, at)));
            bn_activate_backward(&l->a, NULL, value, up, down, n);
            EACH({
                size_t o = bn_off(dx, at);
                bn_vput(dx, o, down[i] + (accumulate ? bn_vget(dx, o) : 0));
            });
        } else {
            EACH(value[i] = input(x, bn_off(x, at)));
            bn_activate_n(&l->a, value, n);
            EACH(bn_vput(y, bn_off(y, at), value[i]));
        }
    } while (bn_next(a, outer, shape->rank));
#undef EACH
    free(buffer);
    return 0;
}

static int apply(bn_filter *f, size_t batch, const void *in, size_t in_stride, void *out, size_t out_stride) {
    Activation *l = (Activation *)f;
    if (!in || !out) return BN_FAIL;
    if (in == out && bn_type_size(l->out.type) > bn_type_size(l->in.type)) return BN_FAIL;
    View x = l->in, y = l->out;
    batched(&x, in, batch, in_stride);
    batched(&y, out, batch, out_stride);
    size_t idx[BN_RANK] = {0};
    if (!bn_count(&x)) return 0;
    if (per_axis(l->a.function)) return run_groups(l, &x, &y, NULL, NULL, false);
    size_t extent = bn_count(&x);
    bool dense = bn_contiguous(&x) && bn_contiguous(&y) && bn_same_strides(&x, &y);
    if (dense && x.type == BN_F32 && y.type == BN_F32 && bn_activation_elementwise(l->a.function)) {
        const float *px = in;
        float *py = out;
        if (l->a.function == BNNSActivationFunctionIdentity) memmove(py, px, extent * 4);
        else
            for (size_t i = 0; i < extent; i++) py[i] = bn_activate(&l->a, px[i]);
        return 0;
    }
    do {
        size_t i = bn_off(&x, idx), o = bn_off(&y, idx), c = x.rank > 3 ? idx[2] : idx[0];
        BNNSActivation a = l->a;
        switch (a.function) {
        case BNNSActivationFunctionIdentity: convert(l, &x, &y, i, o); continue;
        case BNNSActivationFunctionPReLUPerChannel:
            a.function = BNNSActivationFunctionLeakyRectifiedLinear;
            a.alpha = l->alphas[c];
            break;
        default: break;
        }
        float v = input(&x, i);
        bn_activate_n(&a, &v, 1);
        bn_vput(&y, o, v);
    } while (bn_next(idx, x.n, x.rank));
    return 0;
}

static int backward(bn_filter *f, const bn_backward *b) {
    Activation *l = (Activation *)f;
    const BNNSActivation *a = &l->a;
    bool prelu = a->function == BNNSActivationFunctionPReLUPerChannel;
    bool leaky = a->function == BNNSActivationFunctionLeakyRectifiedLinear;
    if ((!b->in && !b->out) || !b->out_delta || !b->out_delta->data || b->bias_delta) return BN_FAIL;
    if (b->weights_delta && !prelu && !leaky) return BN_FAIL;
    if (!b->in && (!bn_backward_from_output(a) || b->weights_delta || prelu)) return BN_FAIL;
    View x = l->in, y = l->out, dx, dy, dw;
    if (!bn_view(b->out_delta, &dy) || !bn_same_sizes(&dy, &y)) return BN_FAIL;
    bool want = b->in_delta && b->in_delta->data;
    if (want && (!bn_view(b->in_delta, &dx) || !bn_same_sizes(&dx, &x))) return BN_FAIL;
    batched(&x, b->in, b->batch, b->in_stride);
    batched(&y, b->out, b->batch, b->out_stride);
    batched(&dy, b->out_delta->data, b->batch, b->out_delta_stride);
    if (want) batched(&dx, b->in_delta->data, b->batch, b->in_delta_stride);
    bool accumulate = want && (b->in_delta->flags & BNNSNDArrayFlagBackpropAccumulate);
    if (!bn_count(&dy)) return 0;
    if (per_axis(a->function))
        return want ? run_groups(l, b->in ? &x : NULL, b->out ? &y : NULL, &dy, &dx, accumulate) : 0;
    size_t channels = prelu ? l->in.n[2] : 1, idx[BN_RANK] = {0};
    if (b->weights_delta) {
        if (!b->weights_delta->data || !bn_view(b->weights_delta, &dw) || bn_count(&dw) != channels) return BN_FAIL;
        if (!(b->weights_delta->flags & BNNSNDArrayFlagBackpropAccumulate))
            for (size_t c = 0; c < channels; c++) bn_vput(&dw, c * dw.s[0], 0);
    }
    do {
        float in = b->in ? bn_vget(&x, bn_off(&x, idx)) : 0, up = bn_vget(&dy, bn_off(&dy, idx)), down;
        float out = b->out && !prelu ? bn_vget(&y, bn_off(&y, idx)) : 0;
        size_t c = prelu ? idx[2] : 0;
        BNNSActivation one = *a;
        if (prelu) {
            one.function = BNNSActivationFunctionLeakyRectifiedLinear;
            one.alpha = l->alphas[c];
        }
        bn_activate_backward(&one, b->in ? &in : NULL, b->out && !prelu ? &out : NULL, &up, &down, 1);
        if (want) {
            size_t o = bn_off(&dx, idx);
            bn_vput(&dx, o, down + (accumulate ? bn_vget(&dx, o) : 0));
        }
        /* Not times out_delta: macOS's gradient of the slope leaves that out. */
        if (b->weights_delta && in < 0) bn_vput(&dw, c * dw.s[0], bn_vget(&dw, c * dw.s[0]) + in);
    } while (bn_next(idx, dy.n, dy.rank));
    return 0;
}

static void destroy(bn_filter *f) {
    Activation *l = (Activation *)f;
    bn_filter_release(f, l->alphas);
}

BNNSFilter BNNSFilterCreateLayerActivation(const BNNSLayerParametersActivation *p, const BNNSFilterParameters *params) {
    View in, out;
    if (!p || !bn_view(&p->i_desc, &in) || !bn_view(&p->o_desc, &out)) return NULL;
    if (p->i_desc.layout != p->o_desc.layout || !bn_same_sizes(&in, &out)) return NULL;
    uint32_t function = p->activation.function;
    if (!bn_activation_known(function) || !bn_type_size(in.type) || !bn_type_size(out.type)) return NULL;
    if (function == BNNSActivationFunctionGumbel || function == BNNSActivationFunctionGumbelMax)
        if (!isfinite(p->activation.alpha) || !isfinite(p->activation.beta) || p->activation.beta <= 0) return NULL;
    if (function == BNNSActivationFunctionPReLUPerChannel && p->i_desc.layout != BNNSDataLayoutImageCHW) return NULL;
    Activation *l = bn_filter_new(sizeof *l, BN_ACTIVATION, params);
    if (!l) return NULL;
    l->a = p->activation;
    /* On its own (not fused to an integer convolution) macOS's integer scaling is the
     * identity: the values are converted and the scale, offset and shift ignored. */
    if (function == BNNSActivationFunctionIntegerLinearSaturate ||
        function == BNNSActivationFunctionIntegerLinearSaturatePerChannel)
        l->a.function = BNNSActivationFunctionIdentity;
    /* softmax's axes: by default a CHW image's channels, otherwise axis 0 */
    l->axes = p->axis_flags ? p->axis_flags : p->i_desc.layout == BNNSDataLayoutImageCHW ? 4 : 1;
    l->in = in;
    l->out = out;
    l->f.apply = apply;
    l->f.backward = backward;
    l->f.destroy = destroy;
    size_t channels = in.rank >= 3 ? in.n[2] : in.n[0];
    if (function == BNNSActivationFunctionPReLUPerChannel) {
        if (!(l->alphas = bn_filter_alloc(&l->f, channels * sizeof(float)))) goto fail;
        for (size_t c = 0; c < channels; c++) l->alphas[c] = p->activation.alpha;
    }
    return l;
fail:
    BNNSFilterDestroy(l);
    return NULL;
}

int BNNSDirectApplyActivationBatch(const BNNSLayerParametersActivation *p, const BNNSFilterParameters *params,
    size_t batch, size_t in_stride, size_t out_stride) {
    BNNSFilter f = BNNSFilterCreateLayerActivation(p, params);
    if (!f) return BN_FAIL;
    int result = apply(f, batch, p->i_desc.data, in_stride, p->o_desc.data, out_stride);
    BNNSFilterDestroy(f);
    return result;
}

BNNSFilter BNNSFilterCreateVectorActivationLayer(const BNNSVectorDescriptor *in, const BNNSVectorDescriptor *out,
    const BNNSActivation *activation, const BNNSFilterParameters *params) {
    if (!in || !out || !activation) return NULL;
    BNNSLayerParametersActivation p = {.activation = *activation};
    p.i_desc = (Desc){.layout = BNNSDataLayoutVector, .size = {in->size}, .data_type = in->data_type,
        .data_scale = in->data_scale, .data_bias = in->data_bias};
    p.o_desc = (Desc){.layout = BNNSDataLayoutVector, .size = {out->size}, .data_type = out->data_type,
        .data_scale = out->data_scale, .data_bias = out->data_bias};
    return BNNSFilterCreateLayerActivation(&p, params);
}

BNNSNDArrayDescriptor BNNSGetPointer(BNNSFilter filter, BNNSPointerSpecifier target) {
    Desc d = {0};
    Activation *l = filter;
    if (!l || l->f.kind != BN_ACTIVATION || target > BNNSPointerSpecifierBeta) return d;
    d.layout = BNNSDataLayoutVector;
    d.size[0] = 1;
    d.data_type = BN_F32;
    d.data = target == BNNSPointerSpecifierAlpha ? &l->a.alpha : &l->a.beta;
    if (l->alphas && target == BNNSPointerSpecifierAlpha) {
        d.size[0] = l->in.n[2];
        d.data = l->alphas;
    }
    return d;
}
