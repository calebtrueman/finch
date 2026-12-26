/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Element-wise arithmetic on one to three tensors, with broadcasting and an activation. */
#include "internal.h"

typedef struct {
    bn_filter f;
    uint32_t function;
    int inputs;
    View in[3], out;
    BNNSDescriptorType in_type[3], out_type;
    BNNSActivation activation;
} Arithmetic;

static int inputs_of(uint32_t function) {
    switch (function) {
    case BNNSArithmeticAdd: case BNNSArithmeticSubtract: case BNNSArithmeticMultiply: case BNNSArithmeticDivide:
    case BNNSArithmeticPow: case BNNSArithmeticMultiplyNoNaN: case BNNSArithmeticDivideNoNaN:
    case BNNSArithmeticMinimum: case BNNSArithmeticMaximum: case BNNSArithmeticFloorDivide:
    case BNNSArithmeticTruncDivide: case BNNSArithmeticTruncRemainder:
        return 2;
    case BNNSArithmeticMultiplyAdd: case BNNSArithmeticSelect: return 3;
    default: return function <= BNNSArithmeticErf ? 1 : 0;
    }
}

static float compute(uint32_t function, float a, float b, float c) {
    switch (function) {
    case BNNSArithmeticAdd: return a + b;
    case BNNSArithmeticSubtract: return a - b;
    case BNNSArithmeticMultiply: return a * b;
    case BNNSArithmeticDivide: return a / b;
    case BNNSArithmeticSquareRoot: return sqrtf(a);
    case BNNSArithmeticReciprocalSquareRoot: return 1 / sqrtf(a);
    case BNNSArithmeticCeil: return ceilf(a);
    case BNNSArithmeticFloor: return floorf(a);
    case BNNSArithmeticRound: return rintf(a);
    case BNNSArithmeticSin: return sinf(a);
    case BNNSArithmeticCos: return cosf(a);
    case BNNSArithmeticTan: return tanf(a);
    case BNNSArithmeticAsin: return asinf(a);
    case BNNSArithmeticAcos: return acosf(a);
    case BNNSArithmeticAtan: return atanf(a);
    case BNNSArithmeticSinh: return sinhf(a);
    case BNNSArithmeticCosh: return coshf(a);
    case BNNSArithmeticTanh: return tanhf(a);
    case BNNSArithmeticAsinh: return asinhf(a);
    case BNNSArithmeticAcosh: return acoshf(a);
    case BNNSArithmeticAtanh: return atanhf(a);
    case BNNSArithmeticPow: return powf(a, b);
    case BNNSArithmeticExp: return expf(a);
    case BNNSArithmeticExp2: return exp2f(a);
    case BNNSArithmeticLog: return logf(a);
    case BNNSArithmeticLog2: return log2f(a);
    case BNNSArithmeticMultiplyNoNaN: return b == 0 ? 0 : a * b;
    case BNNSArithmeticDivideNoNaN: return b == 0 ? 0 : a / b;
    case BNNSArithmeticMultiplyAdd: return a * b + c;
    case BNNSArithmeticMinimum: return a < b ? a : b;
    case BNNSArithmeticMaximum: return a > b ? a : b;
    case BNNSArithmeticSelect: return a != 0 ? b : c;
    case BNNSArithmeticAbs: return fabsf(a);
    case BNNSArithmeticSign: return (float)((a > 0) - (a < 0));
    case BNNSArithmeticNegate: return -a;
    case BNNSArithmeticReciprocal: return 1 / a;
    case BNNSArithmeticSquare: return a * a;
    case BNNSArithmeticFloorDivide: return floorf(a / b);
    case BNNSArithmeticTruncDivide: return truncf(a / b);
    case BNNSArithmeticTruncRemainder: return fmodf(a, b);
    default: return erff(a);
    }
}

/* The derivatives by each input. */
static void slopes(uint32_t function, float a, float b, float d[3]) {
    float t;
    d[0] = d[1] = d[2] = 0;
    switch (function) {
    case BNNSArithmeticAdd: d[0] = d[1] = 1; break;
    case BNNSArithmeticSubtract: d[0] = 1; d[1] = -1; break;
    case BNNSArithmeticMultiply: case BNNSArithmeticMultiplyNoNaN: d[0] = b; d[1] = a; break;
    case BNNSArithmeticDivideNoNaN: if (b == 0) break; /* fall through */
    case BNNSArithmeticDivide: d[0] = 1 / b; d[1] = -a / (b * b); break;
    case BNNSArithmeticSquareRoot: d[0] = 0.5f / sqrtf(a); break;
    case BNNSArithmeticReciprocalSquareRoot: t = 1 / sqrtf(a); d[0] = -0.5f * t * t * t; break;
    case BNNSArithmeticSin: d[0] = cosf(a); break;
    case BNNSArithmeticCos: d[0] = -sinf(a); break;
    case BNNSArithmeticTan: t = cosf(a); d[0] = 1 / (t * t); break;
    case BNNSArithmeticAsin: d[0] = 1 / sqrtf(1 - a * a); break;
    case BNNSArithmeticAcos: d[0] = -1 / sqrtf(1 - a * a); break;
    case BNNSArithmeticAtan: d[0] = 1 / (1 + a * a); break;
    case BNNSArithmeticSinh: d[0] = coshf(a); break;
    case BNNSArithmeticCosh: d[0] = sinhf(a); break;
    case BNNSArithmeticTanh: t = tanhf(a); d[0] = 1 - t * t; break;
    case BNNSArithmeticAsinh: d[0] = 1 / sqrtf(a * a + 1); break;
    case BNNSArithmeticAcosh: d[0] = 1 / sqrtf(a * a - 1); break;
    case BNNSArithmeticAtanh: d[0] = 1 / (1 - a * a); break;
    case BNNSArithmeticPow: d[0] = b * powf(a, b - 1); d[1] = a == 0 ? 0 : powf(a, b) * logf(a); break;
    case BNNSArithmeticExp: d[0] = expf(a); break;
    case BNNSArithmeticExp2: d[0] = exp2f(a) * (float)M_LN2; break;
    case BNNSArithmeticLog: d[0] = 1 / a; break;
    case BNNSArithmeticLog2: d[0] = (float)M_LOG2E / a; break;
    case BNNSArithmeticMultiplyAdd: d[0] = b; d[1] = a; d[2] = 1; break;
    case BNNSArithmeticMinimum: d[0] = a < b; d[1] = !(a < b); break;
    case BNNSArithmeticMaximum: d[0] = a > b; d[1] = !(a > b); break;
    case BNNSArithmeticSelect: d[1] = a != 0; d[2] = a == 0; break;
    case BNNSArithmeticAbs: d[0] = (float)((a > 0) - (a < 0)); break;
    case BNNSArithmeticNegate: d[0] = -1; break;
    case BNNSArithmeticReciprocal: d[0] = -1 / (a * a); break;
    case BNNSArithmeticSquare: d[0] = 2 * a; break;
    case BNNSArithmeticErf: d[0] = (float)M_2_SQRTPI * expf(-a * a); break;
    default: break; /* ceil, floor, round and sign are flat */
    }
}

static size_t broadcast(const View *v, const size_t *idx) {
    size_t o = 0;
    for (int k = 0; k < v->rank; k++)
        if (v->n[k] != 1) o += idx[k] * v->s[k];
    return o;
}

static bool batched(BNNSDescriptorType type) { return type == BNNSSample; }

static int apply(Arithmetic *l, size_t batch, const void *const *in, const size_t *stride, void *out, size_t out_stride) {
    View a[3], y = l->out;
    if (!bn_count(&y)) return 0;
    for (size_t b = 0; b < batch; b++) {
        size_t idx[BN_RANK] = {0};
        for (int k = 0; k < l->inputs; k++) {
            a[k] = l->in[k];
            bn_at(&a[k], bn_step(in[k], a[k].type, batched(l->in_type[k]) ? b * stride[k] : 0));
        }
        bn_at(&y, bn_step(out, y.type, batched(l->out_type) ? b * out_stride : 0));
        do {
            float x[3] = {0};
            for (int k = 0; k < l->inputs; k++) x[k] = bn_vget(&a[k], broadcast(&a[k], idx));
            float v = compute(l->function, x[0], x[1], x[2]);
            if (l->activation.function != BNNSActivationFunctionIdentity) v = bn_activate(&l->activation, v);
            bn_vput(&y, bn_off(&y, idx), v);
        } while (bn_next(idx, y.n, y.rank));
    }
    return 0;
}

int BNNSArithmeticFilterApplyBatch(BNNSFilter filter, size_t batch_size, size_t number_of_inputs, const void **in,
    const size_t *in_stride, void *out, size_t out_stride) {
    Arithmetic *l = filter;
    if (!l) return BN_FAIL;
    if (!batch_size) return 0;
    if (l->f.kind != BN_ARITHMETIC || !in || !out || number_of_inputs != (size_t)l->inputs) return BN_FAIL;
    for (int k = 0; k < l->inputs; k++) {
        if (!in[k]) return BN_FAIL;
        if (batch_size > 1 && batched(l->in_type[k]) && (!in_stride || !in_stride[k])) return BN_FAIL;
    }
    if (batch_size > 1 && batched(l->out_type) && !out_stride) return BN_FAIL;
    return apply(l, batch_size, in, in_stride, out, out_stride);
}

int BNNSArithmeticFilterApplyBackwardBatch(BNNSFilter filter, size_t batch_size, size_t number_of_inputs, const void **in,
    const size_t *in_stride, BNNSNDArrayDescriptor **in_delta, const size_t *in_delta_stride, const void *out,
    const size_t out_stride, BNNSNDArrayDescriptor *out_delta, const size_t out_delta_stride) {
    Arithmetic *l = filter;
    if (!l) return BN_FAIL;
    if (!batch_size) return 0;
    if (l->f.kind != BN_ARITHMETIC || !in || !in_delta || !out_delta || number_of_inputs != (size_t)l->inputs) return BN_FAIL;
    if (l->function == BNNSArithmeticFloorDivide || l->function == BNNSArithmeticTruncDivide ||
        l->function == BNNSArithmeticTruncRemainder)
        return BN_FAIL;
    bool activated = l->activation.function != BNNSActivationFunctionIdentity;
    View x[3], dx[3], y = l->out, dy;
    if (!bn_view(out_delta, &dy) || !dy.p || !bn_is_float(dy.type) || !bn_same_sizes(&dy, &y)) return BN_FAIL;
    if (activated && !out) return BN_FAIL;
    float *sum[3] = {NULL};
    int result = 0;
    for (int k = 0; k < l->inputs; k++) {
        if (!in[k]) return BN_FAIL;
        if (l->in_type[k] == BNNSConstant || (l->function == BNNSArithmeticSelect && k == 0)) continue;
        if (!in_delta[k] || !bn_view(in_delta[k], &dx[k]) || !dx[k].p || !bn_is_float(dx[k].type) ||
            !bn_same_sizes(&dx[k], &l->in[k]) || !(sum[k] = calloc(bn_count(&dx[k]) + 1, sizeof(float)))) {
            result = BN_FAIL;
            goto done;
        }
    }
    if (!bn_count(&y)) goto done;
    for (size_t b = 0; b < batch_size; b++) {
        size_t idx[BN_RANK] = {0};
        for (int k = 0; k < l->inputs; k++) {
            x[k] = l->in[k];
            bn_at(&x[k], bn_step(in[k], x[k].type, batched(l->in_type[k]) ? b * in_stride[k] : 0));
        }
        bn_at(&dy, bn_step(out_delta->data, dy.type, batched(l->out_type) ? b * out_delta_stride : 0));
        if (out) bn_at(&y, bn_step(out, y.type, batched(l->out_type) ? b * out_stride : 0));
        do {
            float v[3] = {0}, d[3], up = bn_vget(&dy, bn_off(&dy, idx));
            for (int k = 0; k < l->inputs; k++) v[k] = bn_vget(&x[k], broadcast(&x[k], idx));
            if (activated) {
                float before = compute(l->function, v[0], v[1], v[2]), after = bn_vget(&y, bn_off(&y, idx));
                bn_activate_backward(&l->activation, &before, &after, &up, &up, 1);
            }
            slopes(l->function, v[0], v[1], d);
            for (int k = 0; k < l->inputs; k++) {
                size_t o = 0;
                if (!sum[k]) continue;
                for (int j = dx[k].rank - 1; j >= 0; j--) o = o * dx[k].n[j] + (dx[k].n[j] == 1 ? 0 : idx[j]);
                sum[k][o] += up * d[k];
            }
        } while (bn_next(idx, y.n, y.rank));
        for (int k = 0; k < l->inputs; k++) {
            if (!sum[k] || (!batched(l->in_type[k]) && b + 1 < batch_size)) continue;
            bn_at(&dx[k], bn_step(in_delta[k]->data, dx[k].type, batched(l->in_type[k]) ? b * in_delta_stride[k] : 0));
            bn_store_delta(in_delta[k], &dx[k], sum[k]);
            memset(sum[k], 0, bn_count(&dx[k]) * sizeof(float));
        }
    }
done:
    for (int k = 0; k < 3; k++) free(sum[k]);
    return result;
}

const Desc *bn_arithmetic_out(const BNNSLayerParametersArithmetic *p) {
    const void *fields = p->arithmetic_function_fields;
    if (!fields) return NULL;
    switch (inputs_of(p->arithmetic_function)) {
    case 1: return &((const BNNSArithmeticUnary *)fields)->out;
    case 2: return &((const BNNSArithmeticBinary *)fields)->out;
    case 3: return &((const BNNSArithmeticTernary *)fields)->out;
    default: return NULL;
    }
}

BNNSFilter BNNSFilterCreateLayerArithmetic(const BNNSLayerParametersArithmetic *p, const BNNSFilterParameters *params) {
    if (!p || !p->arithmetic_function_fields) return NULL;
    Arithmetic l = {.function = p->arithmetic_function, .inputs = inputs_of(p->arithmetic_function), .activation = p->activation};
    const Desc *in[3] = {0}, *out;
    const BNNSArithmeticUnary *one = p->arithmetic_function_fields;
    const BNNSArithmeticBinary *two = p->arithmetic_function_fields;
    const BNNSArithmeticTernary *three = p->arithmetic_function_fields;
    switch (l.inputs) {
    case 1:
        in[0] = &one->in; out = &one->out;
        l.in_type[0] = one->in_type; l.out_type = one->out_type;
        break;
    case 2:
        in[0] = &two->in1; in[1] = &two->in2; out = &two->out;
        l.in_type[0] = two->in1_type; l.in_type[1] = two->in2_type; l.out_type = two->out_type;
        break;
    case 3:
        in[0] = &three->in1; in[1] = &three->in2; in[2] = &three->in3; out = &three->out;
        l.in_type[0] = three->in1_type; l.in_type[1] = three->in2_type; l.in_type[2] = three->in3_type;
        l.out_type = three->out_type;
        break;
    default: return NULL;
    }
    if (!bn_view(out, &l.out) || !bn_is_float(l.out.type) || !bn_activation_known(l.activation.function)) return NULL;
    size_t largest[BN_RANK] = {0};
    for (int k = 0; k < l.inputs; k++) {
        bool condition = l.function == BNNSArithmeticSelect && k == 0;
        if (!bn_view(in[k], &l.in[k]) || l.in[k].rank != l.out.rank) return NULL;
        if (l.in[k].type != (condition ? (uint32_t)BNNSDataTypeBoolean : l.out.type)) return NULL;
        for (int j = 0; j < l.out.rank; j++) {
            if (l.in[k].n[j] != l.out.n[j] && l.in[k].n[j] != 1) return NULL;
            if (l.in[k].n[j] > largest[j]) largest[j] = l.in[k].n[j];
        }
    }
    for (int j = 0; j < l.out.rank; j++)
        if (largest[j] != l.out.n[j]) return NULL;
    Arithmetic *made = bn_filter_new(sizeof *made, BN_ARITHMETIC, params);
    if (!made) return NULL;
    l.f = made->f;
    *made = l;
    return made;
}
