/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Types, layouts and conversions, and the queries about them. */
#include "internal.h"

size_t bn_type_size(uint32_t type) {
    switch (type) {
    case BNNSDataTypeFloat32: case BNNSDataTypeInt32: case BNNSDataTypeUInt32: return 4;
    case BNNSDataTypeFloat16: case BNNSDataTypeBFloat16: case BNNSDataTypeInt16: case BNNSDataTypeUInt16: return 2;
    case BNNSDataTypeInt8: case BNNSDataTypeUInt8: case BNNSDataTypeIndexed8: case BNNSDataTypeBoolean: return 1;
    case BNNSDataTypeInt64: case BNNSDataTypeUInt64: return 8;
    default: return 0;
    }
}

int64_t bn_get_int(uint32_t type, const void *p, size_t i) {
    switch (type) {
    case BNNSDataTypeInt8: return ((const int8_t *)p)[i];
    case BNNSDataTypeInt16: return ((const int16_t *)p)[i];
    case BNNSDataTypeInt32: return ((const int32_t *)p)[i];
    case BNNSDataTypeInt64: case BNNSDataTypeUInt64: return ((const int64_t *)p)[i];
    case BNNSDataTypeUInt8: return ((const uint8_t *)p)[i];
    case BNNSDataTypeUInt16: return ((const uint16_t *)p)[i];
    case BNNSDataTypeUInt32: return ((const uint32_t *)p)[i];
    case BNNSDataTypeBoolean: return ((const uint8_t *)p)[i] != 0;
    default: return 0;
    }
}

float bn_get(uint32_t type, const void *p, size_t i, float scale, float bias) {
    float x;
    switch (type) {
    case BNNSDataTypeFloat32: return ((const float *)p)[i];
    case BNNSDataTypeFloat16: return ((const __fp16 *)p)[i];
    case BNNSDataTypeBFloat16: return bn_from_bf16(((const uint16_t *)p)[i]);
    case BNNSDataTypeUInt64: x = (float)((const uint64_t *)p)[i]; break;
    case BNNSDataTypeBoolean: return ((const uint8_t *)p)[i] != 0;
    default: x = (float)bn_get_int(type, p, i); break;
    }
    return scale * x + bias;
}

/* Conversions saturate (as arm64's do) and send NaN to 0. */
void bn_put(uint32_t type, void *p, size_t i, float v, float scale, float bias) {
    switch (type) {
    case BNNSDataTypeFloat32: ((float *)p)[i] = v; return;
    case BNNSDataTypeFloat16: ((__fp16 *)p)[i] = (__fp16)v; return;
    case BNNSDataTypeBFloat16: ((uint16_t *)p)[i] = bn_to_bf16(v); return;
    case BNNSDataTypeBoolean: ((uint8_t *)p)[i] = v != 0; return;
    default: break;
    }
    if (scale != 1 || bias != 0) v = (v - bias) / scale;
    v = v != v ? 0 : rintf(v);
#define CLAMP(lo, hi) (v <= (float)(lo) ? (lo) : v >= (float)(hi) ? (hi) : v)
    switch (type) {
    case BNNSDataTypeInt8: ((int8_t *)p)[i] = (int8_t)CLAMP(INT8_MIN, INT8_MAX); break;
    case BNNSDataTypeInt16: ((int16_t *)p)[i] = (int16_t)CLAMP(INT16_MIN, INT16_MAX); break;
    case BNNSDataTypeUInt8: ((uint8_t *)p)[i] = (uint8_t)CLAMP(0, UINT8_MAX); break;
    case BNNSDataTypeUInt16: ((uint16_t *)p)[i] = (uint16_t)CLAMP(0, UINT16_MAX); break;
    case BNNSDataTypeInt32:
        ((int32_t *)p)[i] = v >= 0x1p31f ? INT32_MAX : v <= -0x1p31f ? INT32_MIN : (int32_t)v;
        break;
    case BNNSDataTypeUInt32: ((uint32_t *)p)[i] = v >= 0x1p32f ? UINT32_MAX : v <= 0 ? 0 : (uint32_t)v; break;
    case BNNSDataTypeInt64:
        ((int64_t *)p)[i] = v >= 0x1p63f ? INT64_MAX : v <= -0x1p63f ? INT64_MIN : (int64_t)v;
        break;
    case BNNSDataTypeUInt64: ((uint64_t *)p)[i] = v >= 0x1p64f ? UINT64_MAX : v <= 0 ? 0 : (uint64_t)v; break;
    default: break;
    }
#undef CLAMP
}

int bn_rank(uint32_t layout) {
    switch (layout) {
    case BNNSDataLayoutVector: return 1;
    case BNNSDataLayoutRowMajorMatrix: case BNNSDataLayoutColumnMajorMatrix: case BNNSDataLayoutFullyConnectedSparse:
        return 2;
    case BNNSDataLayoutImageCHW: case BNNSDataLayoutSNE: case BNNSDataLayoutNSE: case BNNSDataLayoutMHA_DHK:
        return 3;
    case BNNSDataLayoutConvolutionWeightsOIHW: case BNNSDataLayoutConvolutionWeightsOIHrWr:
    case BNNSDataLayoutConvolutionWeightsIOHrWr: case BNNSDataLayoutConvolutionWeightsOIHW_Pack32:
        return 4;
    default: break;
    }
    uint32_t rank = layout >> 16, form = layout & 0xffff;
    return rank >= 1 && rank <= BNNS_MAX_TENSOR_DIMENSION && (form == 0x8000 || form == 0x8001) ? (int)rank : 0;
}

bool bn_first_major(uint32_t layout) { return (layout & 0xffff) == 0x8001; }

bool bn_view(const Desc *d, View *v) {
    memset(v, 0, sizeof *v);
    int rank = d ? bn_rank(d->layout) : 0;
    if (!rank || d->layout == BNNSDataLayoutFullyConnectedSparse) return false;
    v->rank = rank;
    v->p = d->data;
    v->type = d->data_type;
    v->scale = d->data_scale == 0 ? 1 : d->data_scale;
    v->bias = d->data_bias;
    bool reversed = bn_first_major(d->layout), ok = true;
    size_t natural = 1;
    for (int k = 0; k < rank; k++) {
        int axis = reversed ? rank - 1 - k : k;
        size_t stride = d->stride[k] ? d->stride[k] : natural;
        if (stride < natural && d->size[axis] > 1) ok = false;
        v->n[axis] = d->size[axis];
        v->s[axis] = stride;
        natural = stride * d->size[axis];
    }
    return ok;
}

bool bn_view_rows(const Desc *d, View *v) {
    bool ok = bn_view(d, v);
    if (ok && d->layout == BNNSDataLayoutRowMajorMatrix) {
        View w = *v;
        v->n[0] = w.n[1];
        v->s[0] = w.s[1];
        v->n[1] = w.n[0];
        v->s[1] = w.s[0];
    }
    return ok;
}

size_t bn_count(const View *v) {
    size_t n = 1;
    for (int k = 0; k < v->rank; k++) n *= v->n[k];
    return n;
}

size_t bn_extent(const View *v) {
    size_t last = 0;
    for (int k = 0; k < v->rank; k++) {
        if (!v->n[k]) return 0;
        last += (v->n[k] - 1) * v->s[k];
    }
    return last + 1;
}

bool bn_same_sizes(const View *a, const View *b) {
    return a->rank == b->rank && !memcmp(a->n, b->n, sizeof(size_t) * (size_t)a->rank);
}

bool bn_same_strides(const View *a, const View *b) {
    return a->rank == b->rank && !memcmp(a->s, b->s, sizeof(size_t) * (size_t)a->rank);
}

bool bn_contiguous(const View *v) { return bn_extent(v) == bn_count(v); }

static bool in_order(const View *v) {
    size_t natural = 1;
    for (int k = 0; k < v->rank; k++) {
        if (v->s[k] != natural) return false;
        natural *= v->n[k];
    }
    return true;
}

void bn_load(const View *v, float *out) {
    size_t n = bn_count(v), idx[BN_RANK] = {0};
    if (!n) return;
    if (in_order(v)) {
        if (v->type == BN_F32) memcpy(out, v->p, n * 4);
        else
            for (size_t i = 0; i < n; i++) out[i] = bn_vget(v, i);
        return;
    }
    do *out++ = bn_vget(v, bn_off(v, idx));
    while (bn_next(idx, v->n, v->rank));
}

void bn_store(const View *v, const float *in) {
    size_t n = bn_count(v), idx[BN_RANK] = {0};
    if (!n) return;
    if (in_order(v)) {
        if (v->type == BN_F32) memcpy(v->p, in, n * 4);
        else
            for (size_t i = 0; i < n; i++) bn_vput(v, i, in[i]);
        return;
    }
    do bn_vput(v, bn_off(v, idx), *in++);
    while (bn_next(idx, v->n, v->rank));
}

void bn_add(const View *v, const float *in) {
    size_t idx[BN_RANK] = {0};
    if (!bn_count(v)) return;
    do {
        size_t o = bn_off(v, idx);
        bn_vput(v, o, bn_vget(v, o) + *in++);
    } while (bn_next(idx, v->n, v->rank));
}

void bn_store_delta(const Desc *d, const View *v, const float *in) {
    if (d->flags & BNNSNDArrayFlagBackpropAccumulate) bn_add(v, in);
    else bn_store(v, in);
}

/* Queries */

size_t BNNSDataLayoutGetRank(BNNSDataLayout layout) {
    int rank = bn_rank(layout);
    return rank ? (size_t)rank : SIZE_MAX;
}

/* macOS pairs a row-major matrix's strides with its sizes the other way round here than
 * everywhere else, and ignores a vector's stride. */
size_t BNNSNDArrayGetDataSize(const BNNSNDArrayDescriptor *array) {
    int rank = array ? bn_rank(array->layout) : 0;
    size_t bytes = array ? bn_type_size(array->data_type) : 0;
    if (!rank || !bytes) return 0;
    if (array->layout == BNNSDataLayoutVector) return array->size[0] * bytes;
    if (array->layout == BNNSDataLayoutFullyConnectedSparse) return bn_packed_size(array);
    if (array->layout == BNNSDataLayoutMHA_DHK) return 0;
    if (array->layout == BNNSDataLayoutConvolutionWeightsOIHW_Pack32)
        return 32 * array->size[0] * array->size[1] * array->size[2] * ((array->size[3] + 31) / 32);
    bool reversed = bn_first_major(array->layout) || array->layout == BNNSDataLayoutRowMajorMatrix;
    size_t natural = 1, last = 0;
    for (int k = 0; k < rank; k++) {
        size_t size = array->size[reversed ? rank - 1 - k : k];
        size_t stride = array->stride[k] ? array->stride[k] : natural;
        if (!size) return 0;
        last += (size - 1) * stride;
        natural = stride * size;
    }
    return (last + 1) * bytes;
}

size_t BNNSTensorGetAllocationSize(const BNNSTensor *tensor) {
    size_t last = 0;
    int rank = tensor->rank < BNNS_MAX_TENSOR_DIMENSION ? tensor->rank : BNNS_MAX_TENSOR_DIMENSION;
    for (int k = 0; k < rank; k++) {
        ssize_t span;
        if (tensor->shape[k] < 0 || tensor->stride[k] < 0) return SIZE_MAX;
        if (__builtin_mul_overflow(tensor->shape[k] - 1, tensor->stride[k], &span) || span < 0) return SIZE_MAX;
        if (__builtin_add_overflow(last, (size_t)span, &last)) return SIZE_MAX;
    }
    size_t bytes;
    return __builtin_mul_overflow(last + 1, bn_type_size(tensor->data_type), &bytes) ? SIZE_MAX : bytes;
}
