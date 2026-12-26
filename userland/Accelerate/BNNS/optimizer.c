/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Optimizer steps, and the norms and clipping they use. */
#include "internal.h"

/* Norms */

/* src's axes in axis_flags (all of them if 0) are reduced; the others must be dest's, in order. */
typedef struct {
    View in, out;
    size_t onto[BN_RANK]; /* out's stride for each of in's axes, 0 for reduced ones */
} Norms;

static bool norms(Norms *n, const Desc *dest, const Desc *src, BNNSNormType type, uint32_t axes) {
    if (!dest || !src || type != BNNSL2Norm || !bn_view(dest, &n->out) || !bn_view(src, &n->in)) return false;
    if (n->in.type != BN_F32 || n->out.type != BN_F32) return false;
    int kept = 0;
    for (int k = 0; k < n->in.rank; k++) {
        n->onto[k] = 0;
        if (!axes || axes >> k & 1) continue;
        if (kept >= n->out.rank || n->out.n[kept] != n->in.n[k]) return false;
        n->onto[k] = n->out.s[kept++];
    }
    return kept ? kept == n->out.rank : n->out.rank == 1 && n->out.n[0] == 1;
}

static size_t onto(const Norms *n, const size_t *i) {
    size_t o = 0;
    for (int k = 0; k < n->in.rank; k++) o += i[k] * n->onto[k];
    return o;
}

int BNNSComputeNorm(BNNSNDArrayDescriptor *dest, const BNNSNDArrayDescriptor *src, BNNSNormType norm_type, uint32_t axis_flags) {
    Norms n;
    if (!norms(&n, dest, src, norm_type, axis_flags) || !n.in.p || !n.out.p) return BN_FAIL;
    size_t extent = bn_extent(&n.out), i[BN_RANK] = {0};
    double *sums = calloc(extent + 1, sizeof *sums);
    if (!sums) return BN_FAIL;
    if (bn_count(&n.in)) {
        do {
            double x = bn_vget(&n.in, bn_off(&n.in, i));
            sums[onto(&n, i)] += x * x;
        } while (bn_next(i, n.in.n, n.in.rank));
    }
    size_t o[BN_RANK] = {0};
    if (extent) {
        do bn_vput(&n.out, bn_off(&n.out, o), (float)sqrt(sums[bn_off(&n.out, o)]));
        while (bn_next(o, n.out.n, n.out.rank));
    }
    free(sums);
    return 0;
}

int BNNSComputeNormBackward(const void *in, BNNSNDArrayDescriptor *in_delta, const void *out,
    const BNNSNDArrayDescriptor *out_delta, BNNSNormType norm_type, uint32_t axis_flags) {
    Norms n;
    if (!norms(&n, out_delta, in_delta, norm_type, axis_flags) || !in || !out || !n.in.p || !n.out.p) return BN_FAIL;
    size_t i[BN_RANK] = {0};
    if (!bn_count(&n.in)) return 0;
    bool add = in_delta->flags & BNNSNDArrayFlagBackpropAccumulate;
    do {
        size_t x = bn_off(&n.in, i), y = onto(&n, i);
        float norm = ((const float *)out)[y], slope = norm ? ((const float *)in)[x] / norm : 0;
        bn_vput(&n.in, x, bn_vget(&n.out, y) * slope + (add ? bn_vget(&n.in, x) : 0));
    } while (bn_next(i, n.in.n, n.in.rank));
    return 0;
}

/* Clipping */

static bool clip_views(const Desc *dest, const Desc *src, View *to, View *from) {
    return dest && src && bn_view(dest, to) && bn_view(src, from) && to->type == BN_F32 && from->type == BN_F32
        && bn_same_sizes(to, from) && bn_same_strides(to, from) && to->p && from->p;
}

static double squares(const View *v) {
    double sum = 0;
    size_t i[BN_RANK] = {0};
    if (!bn_count(v)) return 0;
    do {
        double x = bn_vget(v, bn_off(v, i));
        sum += x * x;
    } while (bn_next(i, v->n, v->rank));
    return sum;
}

static void scale(const View *to, const View *from, float by) {
    size_t i[BN_RANK] = {0};
    if (!bn_count(to)) return;
    do bn_vput(to, bn_off(to, i), bn_vget(from, bn_off(from, i)) * by);
    while (bn_next(i, to->n, to->rank));
}

int BNNSClipByValue(BNNSNDArrayDescriptor *dest, const BNNSNDArrayDescriptor *src, float min_val, float max_val) {
    View to, from;
    size_t i[BN_RANK] = {0};
    if (!clip_views(dest, src, &to, &from)) return BN_FAIL;
    if (!bn_count(&to)) return 0;
    do bn_vput(&to, bn_off(&to, i), fminf(fmaxf(bn_vget(&from, bn_off(&from, i)), min_val), max_val));
    while (bn_next(i, to.n, to.rank));
    return 0;
}

int BNNSClipByNorm(BNNSNDArrayDescriptor *dest, const BNNSNDArrayDescriptor *src, float max_norm, uint32_t axis_flags) {
    View to, from;
    if (!clip_views(dest, src, &to, &from)) return BN_FAIL;
    size_t i[BN_RANK] = {0}, n = bn_count(&from), s[BN_RANK], groups = 1;
    if (!n) return 0;
    for (int k = 0; k < from.rank; k++) {
        bool reduced = !axis_flags || axis_flags >> k & 1;
        s[k] = reduced ? 0 : groups;
        if (!reduced) groups *= from.n[k];
    }
    double *sums = calloc(groups, sizeof *sums);
    if (!sums) return BN_FAIL;
#define GROUP ({ size_t g = 0; for (int k = 0; k < from.rank; k++) g += i[k] * s[k]; g; })
    do {
        double x = bn_vget(&from, bn_off(&from, i));
        sums[GROUP] += x * x;
    } while (bn_next(i, from.n, from.rank));
    do {
        double norm = sqrt(sums[GROUP]);
        bn_vput(&to, bn_off(&to, i), bn_vget(&from, bn_off(&from, i)) * (norm > max_norm ? (float)(max_norm / norm) : 1));
    } while (bn_next(i, from.n, from.rank));
#undef GROUP
    free(sums);
    return 0;
}

int BNNSClipByGlobalNorm(BNNSNDArrayDescriptor **dest, const BNNSNDArrayDescriptor **src, size_t count, float max_norm, float use_norm) {
    View to, from;
    double norm = 0;
    if (!dest || !src) return BN_FAIL;
    for (size_t k = 0; k < count; k++) {
        if (!clip_views(dest[k], src[k], &to, &from)) return BN_FAIL;
        norm += squares(&from);
    }
    norm = use_norm ? use_norm : sqrt(norm);
    for (size_t k = 0; k < count; k++) {
        clip_views(dest[k], src[k], &to, &from);
        scale(&to, &from, norm > max_norm ? (float)(max_norm / norm) : 1);
    }
    return 0;
}

/* Optimizers */

typedef struct {
    float scale, regularize, min, max, max_norm, use_norm;
    BNNSOptimizerRegularizationFunction regularization;
    BNNSOptimizerClippingFunction clipping;
} Gradient; /* how the gradient is prepared */

typedef struct {
    BNNSOptimizerFunction kind; /* the function without its clipping */
    float rate, momentum, beta1, beta2, step, epsilon, alpha;
    bool nesterov, centered;
    BNNSOptimizerSGDMomentumVariant variant;
    Gradient g;
} Optimizer;

/* Fields every one of the structures has under the same name. */
#define COMMON(p) \
    o->rate = p->learning_rate; \
    o->g.scale = p->gradient_scale; \
    o->g.regularize = p->regularization_scale; \
    o->g.regularization = p->regularization_func; \
    o->g.min = p->clip_gradients_min; \
    o->g.max = p->clip_gradients_max
#define CLIP(p) \
    o->g.clipping = p->clipping_func; \
    o->g.max_norm = p->clip_gradients_max_norm; \
    o->g.use_norm = p->clip_gradients_use_norm
#define SGD(p) COMMON(p); o->momentum = p->momentum; o->nesterov = p->nesterov; o->variant = p->sgd_momentum_variant
#define ADAM(p) COMMON(p); o->beta1 = p->beta1; o->beta2 = p->beta2; o->step = p->time_step; o->epsilon = p->epsilon
#define RMSPROP(p) COMMON(p); o->alpha = p->alpha; o->epsilon = p->epsilon; o->centered = p->centered; o->momentum = p->momentum

/* Reads the fields; the number of accumulators each parameter needs, or -1 if they are not valid. */
static int optimizer(Optimizer *o, BNNSOptimizerFunction function, const void *fields) {
    memset(o, 0, sizeof *o);
    switch (function) {
    case BNNSOptimizerFunctionSGDMomentum: {
        const BNNSOptimizerSGDMomentumFields *p = fields;
        SGD(p);
        o->g.clipping = p->clip_gradients ? BNNSOptimizerClippingByValue : BNNSOptimizerClippingNone;
        o->kind = BNNSOptimizerFunctionSGDMomentum;
        break;
    }
    case BNNSOptimizerFunctionSGDMomentumWithClipping: {
        const BNNSOptimizerSGDMomentumWithClippingFields *p = fields;
        SGD(p);
        CLIP(p);
        o->kind = BNNSOptimizerFunctionSGDMomentum;
        break;
    }
    case BNNSOptimizerFunctionRMSProp: {
        const BNNSOptimizerRMSPropFields *p = fields;
        RMSPROP(p);
        o->g.clipping = p->clip_gradients ? BNNSOptimizerClippingByValue : BNNSOptimizerClippingNone;
        o->kind = BNNSOptimizerFunctionRMSProp;
        break;
    }
    case BNNSOptimizerFunctionRMSPropWithClipping: {
        const BNNSOptimizerRMSPropWithClippingFields *p = fields;
        RMSPROP(p);
        CLIP(p);
        o->kind = BNNSOptimizerFunctionRMSProp;
        break;
    }
    case BNNSOptimizerFunctionAdam: case BNNSOptimizerFunctionAdamW:
    case BNNSOptimizerFunctionAdamAMSGrad: case BNNSOptimizerFunctionAdamWAMSGrad: {
        const BNNSOptimizerAdamFields *p = fields;
        ADAM(p);
        o->g.clipping = p->clip_gradients ? BNNSOptimizerClippingByValue : BNNSOptimizerClippingNone;
        o->kind = function;
        break;
    }
    case BNNSOptimizerFunctionAdamWithClipping: case BNNSOptimizerFunctionAdamWWithClipping:
    case BNNSOptimizerFunctionAdamAMSGradWithClipping: case BNNSOptimizerFunctionAdamWAMSGradWithClipping: {
        const BNNSOptimizerAdamWithClippingFields *p = fields;
        ADAM(p);
        CLIP(p);
        o->kind = function == BNNSOptimizerFunctionAdamWithClipping ? BNNSOptimizerFunctionAdam
            : function == BNNSOptimizerFunctionAdamWWithClipping ? BNNSOptimizerFunctionAdamW
            : function == BNNSOptimizerFunctionAdamAMSGradWithClipping ? BNNSOptimizerFunctionAdamAMSGrad
            : BNNSOptimizerFunctionAdamWAMSGrad;
        break;
    }
    default: return -1;
    }
    if (o->kind == BNNSOptimizerFunctionSGDMomentum) return !o->momentum ? 0 : o->variant > BNNSSGDMomentumVariant2 ? -1 : 1;
    if (o->kind == BNNSOptimizerFunctionRMSProp)
        return !(o->alpha >= 0 && o->alpha <= 1) ? -1 : 1 + o->centered + (o->momentum != 0);
    if (!(o->beta1 >= 0 && o->beta1 < 1 && o->beta2 >= 0 && o->beta2 < 1) || !(o->step >= 1)) return -1;
    return o->kind == BNNSOptimizerFunctionAdamAMSGrad || o->kind == BNNSOptimizerFunctionAdamWAMSGrad ? 3 : 2;
}

/* One parameter's step from w with gradient g; a[] are its accumulators. */
static float step(const Optimizer *o, float w, float g, float *a) {
    switch ((int)o->kind) {
    case BNNSOptimizerFunctionSGDMomentum: {
        float m = o->momentum, v = a[0];
        if (!m) return w - o->rate * g;
        if (o->variant == BNNSSGDMomentumVariant0) {
            a[0] = m * v - g * o->rate;
            return w + a[0] + (o->nesterov ? m * (a[0] - v) : 0);
        }
        if (o->variant == BNNSSGDMomentumVariant2 && !o->nesterov) return w - (a[0] = m * v + o->rate * g);
        a[0] = m * v + g;
        return w - o->rate * (o->nesterov ? m * a[0] + g : a[0]);
    }
    case BNNSOptimizerFunctionRMSProp: {
        a[0] = o->alpha * a[0] + (1 - o->alpha) * g * g;
        float n = a[0], *delta = a + 1;
        if (o->centered) {
            a[1] = o->alpha * a[1] + (1 - o->alpha) * g;
            n -= a[1] * a[1];
            delta++;
        }
        float by = o->rate * g / (sqrtf(n) + o->epsilon);
        if (!o->momentum) return w - by;
        *delta = o->momentum * *delta - by;
        return w + *delta;
    }
    default: {
        bool decoupled = o->kind == BNNSOptimizerFunctionAdamW || o->kind == BNNSOptimizerFunctionAdamWAMSGrad;
        bool maximum = o->kind == BNNSOptimizerFunctionAdamAMSGrad || o->kind == BNNSOptimizerFunctionAdamWAMSGrad;
        a[0] = o->beta1 * a[0] + (1 - o->beta1) * g;
        a[1] = o->beta2 * a[1] + (1 - o->beta2) * g * g;
        float second = a[1];
        if (maximum) second = a[2] = fmaxf(a[2], a[1]);
        float rate = o->rate * sqrtf(1 - powf(o->beta2, o->step)) / (1 - powf(o->beta1, o->step));
        if (decoupled) w -= o->rate * o->g.regularize * w;
        return w - rate * a[0] / (sqrtf(second) + o->epsilon);
    }
    }
}

/* The descriptor must be contiguous floats, of the parameter's sizes and strides. */
static bool accumulator(const Desc *d, const View *like, View *v) {
    return d && bn_view(d, v) && bn_is_float(v->type) && v->p && bn_same_sizes(v, like) && bn_same_strides(v, like);
}

int BNNSOptimizerStep(BNNSOptimizerFunction function, const void *fields, size_t count, BNNSNDArrayDescriptor **parameters,
    const BNNSNDArrayDescriptor **gradients, BNNSNDArrayDescriptor **accumulators, const BNNSFilterParameters *params) {
    Optimizer o;
    if (!fields || !parameters || !gradients) return BN_FAIL;
    int each = optimizer(&o, function, fields);
    if (each < 0 || (each && !accumulators)) return BN_FAIL;
    View w, g, a[3];
    double all = 0;
    for (size_t k = 0; k < count; k++) {
        if (!parameters[k] || !gradients[k] || !bn_view(parameters[k], &w) || !w.p || !bn_is_float(w.type) || !bn_contiguous(&w)
            || !accumulator(gradients[k], &w, &g)) return BN_FAIL;
        for (int i = 0; i < each; i++)
            if (!accumulator(accumulators[k + (size_t)i * count], &w, &a[i])) return BN_FAIL;
        if (o.g.clipping == BNNSOptimizerClippingByGlobalNorm && !o.g.use_norm) all += squares(&g);
    }
    double global = o.g.use_norm ? o.g.use_norm : sqrt(all);
    for (size_t k = 0; k < count; k++) {
        bn_view(parameters[k], &w);
        bn_view(gradients[k], &g);
        for (int i = 0; i < each; i++) bn_view(accumulators[k + (size_t)i * count], &a[i]);
        double norm = o.g.clipping == BNNSOptimizerClippingByNorm ? sqrt(squares(&g)) : global;
        bool by_norm = o.g.clipping == BNNSOptimizerClippingByNorm || o.g.clipping == BNNSOptimizerClippingByGlobalNorm;
        float shrink = by_norm && norm > o.g.max_norm ? (float)(o.g.max_norm / norm) : 1;
        bool decoupled = o.kind == BNNSOptimizerFunctionAdamW || o.kind == BNNSOptimizerFunctionAdamWAMSGrad;
        for (size_t i = 0, n = bn_count(&w); i < n; i++) {
            float x = bn_vget(&w, i), slope = bn_vget(&g, i) * shrink, state[3];
            if (o.g.clipping == BNNSOptimizerClippingByValue) slope = fminf(fmaxf(slope, o.g.min), o.g.max);
            slope *= o.g.scale;
            if (!decoupled && o.g.regularization == BNNSOptimizerRegularizationL1)
                slope += o.g.regularize * (float)((x > 0) - (x < 0));
            if (!decoupled && o.g.regularization == BNNSOptimizerRegularizationL2) slope += o.g.regularize * x;
            for (int j = 0; j < each; j++) state[j] = bn_vget(&a[j], i);
            bn_vput(&w, i, step(&o, x, slope, state));
            for (int j = 0; j < each; j++) bn_vput(&a[j], i, state[j]);
        }
    }
    return 0;
}
