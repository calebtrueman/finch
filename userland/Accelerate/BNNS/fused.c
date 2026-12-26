/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Fused filters: a compute or arithmetic layer, then a normalization or (after a compute layer)
 * quantization, with what is between them kept here. */
#include "internal.h"

typedef struct {
    bn_filter base;
    BNNSFilter first, second; /* second is NULL for quantization */
    bn_quantization quantization;
    size_t batch; /* the one quantization has scales for, or 0 for any */
    bool arithmetic, biased; /* biased: the first layer has a bias to train */
    Desc between;
    View view;
} Fused;

static void fused_destroy(bn_filter *f) {
    Fused *l = (Fused *)f;
    BNNSFilterDestroy(l->first);
    BNNSFilterDestroy(l->second);
    bn_filter_release(f, l->quantization.scale.p);
    bn_filter_release(f, l->quantization.bias.p);
}

static bool copy_values(const bn_filter *f, View *v) {
    if (!v->p) return true;
    size_t bytes = v->n[0] * bn_type_size(v->type);
    void *p = bn_filter_alloc(f, bytes);
    if (p) memcpy(p, v->p, bytes);
    v->p = p;
    return p != NULL;
}

BNNSFilter BNNSFilterCreateFusedLayer(const size_t number_of_fused_filters, const BNNSFilterType *filter_type, const void **layer_params,
    const BNNSFilterParameters *filter_params) {
    if (number_of_fused_filters != 2 || !filter_type || !layer_params || !layer_params[0] || !layer_params[1]) return NULL;
    const BNNSLayerParametersNormalization *norm = layer_params[1];
    const BNNSLayerParametersQuantization *quant = layer_params[1];
    bool quantizes = filter_type[1] == BNNSQuantization;
    if (!quantizes && (filter_type[1] < BNNSBatchNorm || filter_type[1] > BNNSGroupNorm)) return NULL;
    Fused *l = bn_filter_new(sizeof *l, BN_FUSED, filter_params);
    if (!l) return NULL;
    l->base.destroy = fused_destroy;
    const Desc *out = NULL;
    switch (filter_type[0]) {
    case BNNSConvolution:
        out = &((const BNNSLayerParametersConvolution *)layer_params[0])->o_desc;
        l->first = BNNSFilterCreateLayerConvolution(layer_params[0], filter_params);
        break;
    case BNNSTransposedConvolution:
        out = &((const BNNSLayerParametersConvolution *)layer_params[0])->o_desc;
        l->first = BNNSFilterCreateLayerTransposedConvolution(layer_params[0], filter_params);
        break;
    case BNNSFullyConnected:
        out = &((const BNNSLayerParametersFullyConnected *)layer_params[0])->o_desc;
        l->first = BNNSFilterCreateLayerFullyConnected(layer_params[0], filter_params);
        break;
    case BNNSArithmetic:
        if (quantizes) break;
        l->arithmetic = true;
        out = bn_arithmetic_out(layer_params[0]);
        l->first = BNNSFilterCreateLayerArithmetic(layer_params[0], filter_params);
        break;
    default: break;
    }
    if (!l->arithmetic && out)
        l->biased = filter_type[0] == BNNSFullyConnected ? ((const BNNSLayerParametersFullyConnected *)layer_params[0])->bias.data != NULL
                                                          : ((const BNNSLayerParametersConvolution *)layer_params[0])->bias.data != NULL;
    View from = {0}, to = {0};
    l->between = quantizes ? quant->i_desc : norm->i_desc;
    bool ok = l->first && out && bn_view(out, &from) && bn_view(&l->between, &to) && out->layout == l->between.layout
        && out->data_type == l->between.data_type && bn_same_sizes(&from, &to) && bn_same_strides(&from, &to);
    l->view = to;
    if (ok && quantizes) {
        bool batches = quant->axis_mask && quant->axis_mask >> to.rank;
        if (batches) l->batch = quant->scale.data ? quant->scale.size[0] : quant->bias.size[0];
        ok = bn_quantizer(quant, l->batch, &l->quantization);
        if (!ok) l->quantization = (bn_quantization){0};
        ok = copy_values(&l->base, &l->quantization.scale) && ok;
        ok = copy_values(&l->base, &l->quantization.bias) && ok;
    } else if (ok) {
        ok = (l->second = BNNSFilterCreateLayerNormalization(filter_type[1], norm, filter_params)) != NULL;
    }
    if (ok) return l;
    BNNSFilterDestroy(l);
    return NULL;
}

static void *between(const Fused *l, size_t batch, Desc *d, size_t *stride) {
    *stride = bn_extent(&l->view);
    *d = l->between;
    return d->data = calloc(batch * *stride + 1, bn_type_size(d->data_type));
}

static int apply(Fused *l, size_t batch, size_t inputs, const void **in, const size_t *in_stride, void *out, size_t out_stride, bool training) {
    if (!in || !out || (l->batch && batch > l->batch)) return BN_FAIL;
    Desc d;
    size_t stride;
    if (!between(l, batch, &d, &stride)) return BN_FAIL;
    int r = l->arithmetic ? BNNSArithmeticFilterApplyBatch(l->first, batch, inputs, in, in_stride, d.data, stride)
                          : BNNSFilterApplyBatch(l->first, batch, in[0], in_stride[0], d.data, stride);
    if (!r && l->second) r = BNNSNormalizationFilterApplyBatch(l->second, batch, d.data, stride, out, out_stride, training);
    else if (!r) bn_quantize(&l->quantization, batch, d.data, stride, out, out_stride);
    free(d.data);
    return r;
}

int BNNSFusedFilterApplyBatch(BNNSFilter filter, size_t batch_size, const void *in, size_t in_stride, void *out, size_t out_stride, bool training) {
    Fused *l = filter;
    if (!l) return BN_FAIL;
    if (!batch_size) return 0;
    if (l->base.kind != BN_FUSED || l->arithmetic || !in) return BN_FAIL;
    return apply(l, batch_size, 1, &in, &in_stride, out, out_stride, training);
}

int BNNSFusedFilterApplyMultiInputBatch(BNNSFilter filter, size_t batch_size, size_t number_of_inputs, const void **in, const size_t *in_stride,
    void *out, size_t out_stride, bool training) {
    Fused *l = filter;
    if (!l) return BN_FAIL;
    if (!batch_size) return 0;
    if (l->base.kind != BN_FUSED || !l->arithmetic) return BN_FAIL;
    return apply(l, batch_size, number_of_inputs, in, in_stride, out, out_stride, training);
}

int BNNSFusedFilterApplyBackwardBatch(BNNSFilter filter, size_t batch_size, const void *in, size_t in_stride, BNNSNDArrayDescriptor *in_delta,
    size_t in_delta_stride, const void *out, size_t out_stride, BNNSNDArrayDescriptor *out_delta, size_t out_delta_stride,
    BNNSNDArrayDescriptor **delta_parameters) {
    Fused *l = filter;
    if (!l) return BN_FAIL;
    if (!batch_size) return 0;
    if (l->base.kind != BN_FUSED || l->arithmetic || !l->second || !out_delta || !delta_parameters) return BN_FAIL;
    if (!delta_parameters[0] || (l->biased && !delta_parameters[1])) return BN_FAIL;
    Desc d;
    size_t stride;
    if (!between(l, batch_size, &d, &stride)) return BN_FAIL;
    int r = BNNSNormalizationFilterApplyBackwardBatch(l->second, batch_size, &d, stride, out, out_stride, out_delta, out_delta_stride,
        delta_parameters[2], delta_parameters[3]);
    if (!r) r = BNNSFilterApplyBackwardBatch(l->first, batch_size, in, in_stride, in_delta, in_delta_stride, NULL, 0, &d, stride,
        delta_parameters[0], delta_parameters[1]);
    free(d.data);
    return r;
}

int BNNSFusedFilterApplyBackwardMultiInputBatch(BNNSFilter filter, size_t batch_size, size_t number_of_inputs, const void **in,
    const size_t *in_stride, BNNSNDArrayDescriptor **in_delta, const size_t *in_delta_stride, const void *out, const size_t out_stride,
    BNNSNDArrayDescriptor *out_delta, size_t out_delta_stride, BNNSNDArrayDescriptor **delta_parameters) {
    Fused *l = filter;
    if (!l) return BN_FAIL;
    if (!batch_size) return 0;
    if (l->base.kind != BN_FUSED || !l->arithmetic || !out_delta || !delta_parameters) return BN_FAIL;
    Desc d;
    size_t stride;
    if (!between(l, batch_size, &d, &stride)) return BN_FAIL;
    int r = BNNSNormalizationFilterApplyBackwardBatch(l->second, batch_size, &d, stride, out, out_stride, out_delta, out_delta_stride,
        delta_parameters[0], delta_parameters[1]);
    if (!r) r = BNNSArithmeticFilterApplyBackwardBatch(l->first, batch_size, number_of_inputs, in, in_stride, in_delta, in_delta_stride,
        NULL, 0, &d, stride);
    free(d.data);
    return r;
}
