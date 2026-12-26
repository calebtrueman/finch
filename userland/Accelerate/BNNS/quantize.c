/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Quantization, y = scale x + bias, and back, with one scale and bias or one of each per index
 * of an axis or per tensor of a batch. */
#include "internal.h"

/* As in macOS, a stride has no effect. */
static bool per_axis(const Desc *d, size_t n, View *v) {
    if (!d->data) return true;
    return d->layout == BNNSDataLayoutVector && bn_view(d, v) && v->n[0] == n && (bn_is_float(v->type) || bn_is_int(v->type));
}

bool bn_quantizer(const BNNSLayerParametersQuantization *p, size_t batch, bn_quantization *q) {
    if (!p) return false;
    memset(q, 0, sizeof *q);
    const Desc *i = &p->i_desc, *o = &p->o_desc;
    /* As in macOS, none of the general first-major layouts. */
    if ((i->layout & 0xffff) == 0x8001 || i->layout != o->layout || !bn_view(i, &q->in) || !bn_view(o, &q->out) || !bn_same_sizes(&q->in, &q->out)) return false;
    q->in.scale = q->out.scale = 1, q->in.bias = q->out.bias = 0;
    q->back = p->function == BNNSQuantizerFunctionDequantize;
    if (p->function > BNNSQuantizerFunctionDequantize) return false;
    uint32_t real = q->back ? q->out.type : q->in.type, whole = q->back ? q->in.type : q->out.type;
    if (!bn_is_float(real) && real != BNNSDataTypeInt32) return false;
    if (!bn_is_int(whole) || whole == BNNSDataTypeBoolean || bn_type_size(whole) > 4) return false;
    if (p->axis_mask & (p->axis_mask - 1) || p->axis_mask >> q->in.rank > 1) return false;
    q->axis = p->axis_mask ? __builtin_ctzll(p->axis_mask) : -1;
    size_t n = q->axis < 0 ? 1 : q->axis == q->in.rank ? batch : q->in.n[q->axis];
    return per_axis(&p->scale, n, &q->scale) && per_axis(&p->bias, n, &q->bias);
}

void bn_quantize(const bn_quantization *q, size_t batch, const void *in, size_t in_stride, void *out, size_t out_stride) {
    View x = q->in, y = q->out;
    for (size_t b = 0; b < batch; b++) {
        bn_at(&x, bn_step(in, x.type, b * in_stride));
        bn_at(&y, bn_step(out, y.type, b * out_stride));
        size_t i[BN_RANK] = {0};
        if (!bn_count(&x)) return;
        do {
            size_t k = q->axis < 0 ? 0 : q->axis == x.rank ? b : i[q->axis];
            float scale = q->scale.p ? bn_vget(&q->scale, k) : 1, bias = q->bias.p ? bn_vget(&q->bias, k) : 0;
            float v = bn_vget(&x, bn_off(&x, i));
            bn_vput(&y, bn_off(&y, i), q->back ? (v - bias) / scale : scale * v + bias);
        } while (bn_next(i, x.n, x.rank));
    }
}

int BNNSDirectApplyQuantizer(const BNNSLayerParametersQuantization *layer_params, const BNNSFilterParameters *filter_params,
    size_t batch_size, size_t input_stride, size_t output_stride) {
    bn_quantization q;
    if (!bn_quantizer(layer_params, batch_size, &q) || !q.in.p || !q.out.p) return BN_FAIL;
    bn_quantize(&q, batch_size, q.in.p, input_stride, q.out.p, output_stride);
    return 0;
}
