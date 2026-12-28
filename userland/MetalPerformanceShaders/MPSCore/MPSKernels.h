// SPDX-License-Identifier: MIT OR Apache-2.0
// What the kernels' source (compiled when Finch is built) and the code that encodes them agree on.
#ifndef MPSKernels_h
#define MPSKernels_h
#ifdef __METAL_VERSION__
#define MPS_INT2 int2
#define MPS_UINT2 uint2
#define MPS_FLOAT4 float4
#else
#include <simd/simd.h>
#define MPS_INT2 simd_int2
#define MPS_UINT2 simd_uint2
#define MPS_FLOAT4 simd_float4
#endif

/* A source, and where in it the first pixel written looks. */
typedef struct {
    MPS_INT2 offset;
    unsigned clamps;         /* MPSImageEdgeModeClamp; else what's outside is 0 */
    unsigned opaque;         /* no alpha in the format: outside it's 1 */
} MPSLook;
typedef struct {
    MPSLook first, second;
    MPS_UINT2 origin, size;  /* of what's written */
    MPS_UINT2 step, step2;   /* MPSImageArithmetic's strides */
    MPS_INT2 along;          /* the direction of one pass of a separable filter */
    int radius, radius2, op;
    float a, b, c, low, high;
    MPS_FLOAT4 gray;
    MPS_FLOAT4 scale;        /* source = destination * xy + zw */
    MPS_FLOAT4 least, most, over;    /* histograms: the range, and what counts at all */
} MPSWork;

/* Where the numbers of a matrix are, counted in numbers. (A vector is one with a number a row.) */
typedef struct {
    unsigned at, row, matrix;
    unsigned kind;           /* 0: 32-bit floats, 1: 16-bit, 2: 16-bit integers, 3: 8-bit */
} MPSGrid;
typedef struct {
    MPSGrid a, b, c;
    unsigned rows, columns, inner, matrices;
    unsigned turnA, turnB;   /* transposed */
    unsigned lower, unit, right, op;
    unsigned size;           /* bytes of a number that's only moved */
    float alpha, beta;
    float low, high, most;   /* random numbers: the range, and the largest there may be */
    float mean, deviation, from, to;     /* the part of the normal distribution */
} MPSMatrixWork;
#endif
