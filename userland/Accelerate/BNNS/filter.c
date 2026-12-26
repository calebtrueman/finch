/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The filter object: making, applying and destroying any kind of layer. */
#include "internal.h"

void *bn_filter_alloc(const bn_filter *f, size_t size) {
    void *p = NULL;
    int failed = (f->alloc ? f->alloc : posix_memalign)(&p, 64, size ? size : 1);
    return failed ? NULL : p;
}

void bn_filter_release(const bn_filter *f, void *p) {
    if (p) (f->free ? f->free : free)(p);
}

void *bn_filter_new(size_t size, enum bn_kind kind, const BNNSFilterParameters *params) {
    bn_filter with = {.kind = kind};
    if (params) {
        with.flags = params->flags;
        with.alloc = params->alloc_memory;
        with.free = params->free_memory;
    }
    bn_filter *f = bn_filter_alloc(&with, size);
    if (!f) return NULL;
    memset(f, 0, size);
    *f = with;
    return f;
}

bool bn_filter_keep(const bn_filter *f, Desc *d, void **copy) {
    if (!d->data || (f->flags & BNNSFlagsUseClientPtr)) return true;
    View v;
    size_t bytes = d->layout == BNNSDataLayoutConvolutionWeightsOIHW_Pack32 ? BNNSNDArrayGetDataSize(d)
        : bn_view(d, &v) ? bn_extent(&v) * bn_type_size(d->data_type) : 0;
    if (!(*copy = bn_filter_alloc(f, bytes))) return false;
    memcpy(*copy, d->data, bytes);
    d->data = *copy;
    return true;
}

void BNNSFilterDestroy(BNNSFilter filter) {
    bn_filter *f = filter;
    if (!f) return;
    if (f->destroy) f->destroy(f);
    bn_filter_release(f, f);
}

int BNNSFilterApplyBatch(BNNSFilter filter, size_t batch_size, const void *in, size_t in_stride, void *out, size_t out_stride) {
    bn_filter *f = filter;
    if (!f || !out || !f->apply) return BN_FAIL;
    return f->apply(f, batch_size, in, in_stride, out, out_stride);
}

int BNNSFilterApply(BNNSFilter filter, const void *in, void *out) { return BNNSFilterApplyBatch(filter, 1, in, 0, out, 0); }

int BNNSFilterApplyTwoInputBatch(BNNSFilter filter, size_t batch_size, const void *inA, size_t inA_stride,
    const void *inB, size_t inB_stride, void *out, size_t out_stride) {
    bn_filter *f = filter;
    if (!f || !out || !f->apply2) return BN_FAIL;
    return f->apply2(f, batch_size, inA, inA_stride, inB, inB_stride, out, out_stride);
}

int BNNSFilterApplyTwoInput(BNNSFilter filter, const void *inA, const void *inB, void *out) {
    return BNNSFilterApplyTwoInputBatch(filter, 1, inA, 0, inB, 0, out, 0);
}

int BNNSFilterApplyBackwardBatch(BNNSFilter filter, size_t batch_size, const void *in, size_t in_stride,
    BNNSNDArrayDescriptor *in_delta, size_t in_delta_stride, const void *out, size_t out_stride,
    const BNNSNDArrayDescriptor *out_delta, size_t out_delta_stride, BNNSNDArrayDescriptor *weights_delta,
    BNNSNDArrayDescriptor *bias_delta) {
    bn_filter *f = filter;
    if (!f || !f->backward) return BN_FAIL;
    bn_backward b = {.batch = batch_size, .in = in, .in_stride = in_stride, .in_delta = in_delta,
        .in_delta_stride = in_delta_stride, .out = out, .out_stride = out_stride, .out_delta = out_delta,
        .out_delta_stride = out_delta_stride, .weights_delta = weights_delta, .bias_delta = bias_delta};
    return f->backward(f, &b);
}

int BNNSFilterApplyBackwardTwoInputBatch(BNNSFilter filter, size_t batch_size, const void *inA, size_t inA_stride,
    BNNSNDArrayDescriptor *inA_delta, size_t inA_delta_stride, const void *inB, size_t inB_stride,
    BNNSNDArrayDescriptor *inB_delta, size_t inB_delta_stride, const void *out, size_t out_stride,
    const BNNSNDArrayDescriptor *out_delta, size_t out_delta_stride, BNNSNDArrayDescriptor *weights_delta,
    BNNSNDArrayDescriptor *bias_delta) {
    bn_filter *f = filter;
    if (!f || !f->backward || !f->apply2) return BN_FAIL;
    bn_backward b = {.batch = batch_size, .in = inA, .in_stride = inA_stride, .in_delta = inA_delta,
        .in_delta_stride = inA_delta_stride, .in2 = inB, .in2_stride = inB_stride, .in2_delta = inB_delta,
        .in2_delta_stride = inB_delta_stride, .out = out, .out_stride = out_stride, .out_delta = out_delta,
        .out_delta_stride = out_delta_stride, .weights_delta = weights_delta, .bias_delta = bias_delta};
    return f->backward(f, &b);
}
