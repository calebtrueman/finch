/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Shared by libBNNS's files: descriptors as strided views, element conversion and the
 * filter object. A view lists a tensor's axes in the order of the descriptor's size[], so
 * "axis k" means the same in every layout; its strides are per axis and in elements.
 */
#pragma once
#include <Accelerate/Accelerate.h>
#include <math.h>
#include <stdbool.h>
#include <stdint.h>
#include <stdlib.h>
#include <string.h>

#define BN_RANK 9 /* a tensor and its batch dimension */
#define BN_FAIL (-1)
#define BN_UNSUPPORTED (-2)

typedef BNNSNDArrayDescriptor Desc;

typedef struct {
    int rank;
    size_t n[BN_RANK];
    size_t s[BN_RANK];
    uint8_t *p;
    uint32_t type;
    float scale, bias; /* integer x stands for scale * x + bias */
} View;

/* Types */
#define BN_F32 BNNSDataTypeFloat32
#define BN_F16 BNNSDataTypeFloat16
#define BN_BF16 BNNSDataTypeBFloat16
size_t bn_type_size(uint32_t type); /* bytes, 0 if not whole bytes or unknown */
static inline bool bn_is_float(uint32_t t) { return t == BN_F32 || t == BN_F16 || t == BN_BF16; }
static inline bool bn_is_int(uint32_t t) {
    return (t & (BNNSDataTypeIntBit | BNNSDataTypeUIntBit)) != 0 && bn_type_size(t) != 0;
}

static inline float bn_from_bf16(uint16_t v) {
    union { uint32_t u; float f; } x = {.u = (uint32_t)v << 16};
    return x.f;
}
/* Round to nearest, ties to even; NaNs stay NaNs. */
static inline uint16_t bn_to_bf16(float f) {
    union { float f; uint32_t u; } x = {.f = f};
    if (f != f) return (uint16_t)((x.u >> 16) | 0x40);
    uint32_t low = x.u & 0xffff, high = x.u >> 16;
    if (low > 0x8000 || (low == 0x8000 && (high & 1))) high++;
    return (uint16_t)high;
}

/* One element. The float forms apply scale and bias to integer types. */
float bn_get(uint32_t type, const void *p, size_t i, float scale, float bias);
void bn_put(uint32_t type, void *p, size_t i, float v, float scale, float bias);
int64_t bn_get_int(uint32_t type, const void *p, size_t i); /* integer and boolean types */
static inline float bn_vget(const View *v, size_t i) { return bn_get(v->type, v->p, i, v->scale, v->bias); }
static inline void bn_vput(const View *v, size_t i, float x) { bn_put(v->type, v->p, i, x, v->scale, v->bias); }

/* Descriptors */
int bn_rank(uint32_t layout); /* 0 if the layout isn't known */
bool bn_first_major(uint32_t layout);
/* False if the layout is unknown or a stride is too small for the sizes. */
bool bn_view(const Desc *d, View *v);
/* The same, but with a row-major matrix's axes swapped, rows first, as in macOS's newer
 * functions (its size[0] is the columns). */
bool bn_view_rows(const Desc *d, View *v);
size_t bn_count(const View *v);
size_t bn_extent(const View *v); /* elements from the first to the last, inclusive */
bool bn_same_sizes(const View *a, const View *b);
bool bn_same_strides(const View *a, const View *b);
bool bn_contiguous(const View *v);
static inline size_t bn_off(const View *v, const size_t *idx) {
    size_t o = 0;
    for (int k = 0; k < v->rank; k++) o += idx[k] * v->s[k];
    return o;
}
/* Steps idx through n, the first axis fastest; false once it wraps to all zeros. */
static inline bool bn_next(size_t *idx, const size_t *n, int rank) {
    for (int k = 0; k < rank; k++) {
        if (++idx[k] < n[k]) return true;
        idx[k] = 0;
    }
    return false;
}
static inline void bn_at(View *v, const void *data) { v->p = (uint8_t *)data; }
/* The same tensor `count` elements further on, for a batch. */
static inline const void *bn_step(const void *p, uint32_t type, size_t count) {
    return (const uint8_t *)p + bn_type_size(type) * count;
}

/* Reads a tensor into, or writes one from, contiguous floats with the first axis fastest. */
void bn_load(const View *v, float *out);
void bn_store(const View *v, const float *in);
void bn_add(const View *v, const float *in); /* v += in */
/* Stores a gradient as its descriptor's flags ask: set or accumulate. */
void bn_store_delta(const Desc *d, const View *v, const float *in);

/* The conversions BNNSCopy makes, and a copy over to's sizes. */
bool bn_convertible(uint32_t from, uint32_t to);
int bn_copy(const View *to, const View *from);

/* A small generator for what needs no documented sequence (Steele, Lea and Flood's SplitMix64). */
static inline uint64_t bn_random(uint64_t *state) {
    uint64_t z = *state += 0x9e3779b97f4a7c15;
    z = (z ^ (z >> 30)) * 0xbf58476d1ce4e5b9;
    z = (z ^ (z >> 27)) * 0x94d049bb133111eb;
    return z ^ (z >> 31);
}

/* Activations */
bool bn_activation_known(uint32_t function);
bool bn_activation_elementwise(uint32_t function);
float bn_activate(const BNNSActivation *a, float x);
/* In place over n values; softmax and log softmax run over the whole vector. */
void bn_activate_n(const BNNSActivation *a, float *x, size_t n);
/* dy * f'(x), from the output y when x is NULL. False if that function needs x. */
bool bn_activate_backward(const BNNSActivation *a, const float *x, const float *y, const float *dy, float *dx, size_t n);
bool bn_backward_from_output(const BNNSActivation *a);

/* Filters */
typedef struct bn_filter bn_filter;
typedef struct {
    size_t batch;
    const void *in, *in2;
    size_t in_stride, in2_stride;
    Desc *in_delta, *in2_delta;
    size_t in_delta_stride, in2_delta_stride;
    const void *out;
    size_t out_stride;
    const Desc *out_delta;
    size_t out_delta_stride;
    Desc *weights_delta, *bias_delta;
} bn_backward;

enum bn_kind {
    BN_FC = 1, BN_CONV, BN_TCONV, BN_POOL, BN_ACTIVATION, BN_NORM, BN_ARITHMETIC, BN_PERMUTE, BN_DROPOUT,
    BN_PADDING, BN_MATMUL, BN_CONTRACTION, BN_RESIZE, BN_ATTENTION, BN_REDUCTION, BN_FUSED, BN_EMBEDDING,
    BN_LOSS, BN_NEIGHBORS,
};

struct bn_filter {
    enum bn_kind kind;
    uint32_t flags;
    BNNSAlloc alloc;
    BNNSFree free;
    int (*apply)(bn_filter *f, size_t batch, const void *in, size_t in_stride, void *out, size_t out_stride);
    int (*apply2)(bn_filter *f, size_t batch, const void *a, size_t a_stride, const void *b, size_t b_stride,
        void *out, size_t out_stride);
    int (*backward)(bn_filter *f, const bn_backward *b);
    void (*destroy)(bn_filter *f);
};

/* A zeroed filter of `size` bytes, allocated as params ask. */
void *bn_filter_new(size_t size, enum bn_kind kind, const BNNSFilterParameters *params);
void *bn_filter_alloc(const bn_filter *f, size_t size);
void bn_filter_release(const bn_filter *f, void *p);
/* The first API's descriptors as the second's. */
Desc bn_image(const BNNSImageStackDescriptor *d);
Desc bn_layer_data(const BNNSLayerData *d, BNNSDataLayout layout, size_t a, size_t b, size_t c, size_t e);
/* Keeps weights: a copy, unless the client asked for its own pointer to be used. */
bool bn_filter_keep(const bn_filter *f, Desc *d, void **copy);

/* The output descriptor among an arithmetic layer's, or NULL. */
const Desc *bn_arithmetic_out(const BNNSLayerParametersArithmetic *p);

/* The size in bytes of sparse weights, or 0 if they weren't packed by this library. */
size_t bn_packed_size(const Desc *w);
/* Sparse weights as a dense row-major matrix, whose data is to be freed. */
bool bn_unpack(const Desc *w, size_t inputs, size_t outputs, Desc *dense);

/* Quantization, for its own function and for fused filters */
typedef struct {
    View in, out, scale, bias; /* scale and bias have p NULL if there is none */
    int axis;                  /* the axis they go along: rank for the batch, -1 for none */
    bool back;
} bn_quantization;
bool bn_quantizer(const BNNSLayerParametersQuantization *p, size_t batch, bn_quantization *q);
void bn_quantize(const bn_quantization *q, size_t batch, const void *in, size_t in_stride, void *out, size_t out_stride);
