/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * libBNNS, run on Apple's Accelerate and Finch's and compared (tools/host-tests.sh).
 * The first line names the image that was loaded. Without arguments every section runs;
 * otherwise only the named ones do.
 */
#include <Accelerate/Accelerate.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#define F32 BNNSDataTypeFloat32
#define F16 BNNSDataTypeFloat16
#define BF16 BNNSDataTypeBFloat16
#define I8 BNNSDataTypeInt8
#define U8 BNNSDataTypeUInt8
#define I16 BNNSDataTypeInt16
#define U16 BNNSDataTypeUInt16
#define I32 BNNSDataTypeInt32
#define U32 BNNSDataTypeUInt32
#define I64 BNNSDataTypeInt64
#define U64 BNNSDataTypeUInt64
#define BOOLE BNNSDataTypeBoolean
#define VEC BNNSDataLayoutVector
#define RM BNNSDataLayoutRowMajorMatrix
#define CM BNNSDataLayoutColumnMajorMatrix
#define CHW BNNSDataLayoutImageCHW
#define OIHW BNNSDataLayoutConvolutionWeightsOIHW
#define FM1 BNNSDataLayout1DFirstMajor
#define FM2 BNNSDataLayout2DFirstMajor
#define FM3 BNNSDataLayout3DFirstMajor
#define FM4 BNNSDataLayout4DFirstMajor
#define FM5 BNNSDataLayout5DFirstMajor
#define LM2 BNNSDataLayout2DLastMajor
#define LM3 BNNSDataLayout3DLastMajor
#define LM4 BNNSDataLayout4DLastMajor
#define COUNT(a) (sizeof(a) / sizeof *(a))

typedef BNNSNDArrayDescriptor Desc;

static const BNNSDataType types[] = {F32, F16, BF16, I8, U8, I16, U16, I32, U32, I64, U64, BOOLE};

static const char *tn(BNNSDataType t) {
    switch (t) {
    case F32: return "f32"; case F16: return "f16"; case BF16: return "bf16"; case I8: return "i8";
    case U8: return "u8"; case I16: return "i16"; case U16: return "u16"; case I32: return "i32";
    case U32: return "u32"; case I64: return "i64"; case U64: return "u64"; case BOOLE: return "bool";
    default: return "?";
    }
}

static double el(BNNSDataType t, const void *p, size_t i) {
    union { uint32_t u; float f; } x;
    switch (t) {
    case F32: return ((const float *)p)[i];
    case F16: return ((const __fp16 *)p)[i];
    case BF16: x.u = (uint32_t)((const uint16_t *)p)[i] << 16; return x.f;
    case I8: return ((const int8_t *)p)[i];
    case U8: case BOOLE: return ((const uint8_t *)p)[i];
    case I16: return ((const int16_t *)p)[i];
    case U16: return ((const uint16_t *)p)[i];
    case I32: return ((const int32_t *)p)[i];
    case U32: return ((const uint32_t *)p)[i];
    case I64: return (double)((const int64_t *)p)[i];
    case U64: return (double)((const uint64_t *)p)[i];
    default: return 0;
    }
}

static void set(BNNSDataType t, void *p, size_t i, double v) {
    union { uint32_t u; float f; } x;
    switch (t) {
    case F32: ((float *)p)[i] = (float)v; break;
    case F16: ((__fp16 *)p)[i] = (__fp16)v; break;
    case BF16: x.f = (float)v; ((uint16_t *)p)[i] = (uint16_t)(x.u >> 16); break;
    case I8: ((int8_t *)p)[i] = (int8_t)v; break;
    case U8: case BOOLE: ((uint8_t *)p)[i] = (uint8_t)(int64_t)v; break;
    case I16: ((int16_t *)p)[i] = (int16_t)v; break;
    case U16: ((uint16_t *)p)[i] = (uint16_t)v; break;
    case I32: ((int32_t *)p)[i] = (int32_t)v; break;
    case U32: ((uint32_t *)p)[i] = (uint32_t)v; break;
    case I64: ((int64_t *)p)[i] = (int64_t)v; break;
    case U64: ((uint64_t *)p)[i] = (uint64_t)v; break;
    default: break;
    }
}

static Desc desc(BNNSDataLayout layout, BNNSDataType type, const void *data, size_t a, size_t b, size_t c, size_t d) {
    Desc r = {.layout = layout, .size = {a, b, c, d}, .data = (void *)data, .data_type = type};
    return r;
}

static bool first_major(BNNSDataLayout layout) { return (layout & 0xffff) == 0x8001; }

static void fill(BNNSDataType t, void *p, size_t n, double v) {
    for (size_t i = 0; i < n; i++) set(t, p, i, v);
}

/* Small repeatable values with a fractional part. */
static double value(size_t i) { return (double)((i * 37 + 11) % 23) * 0.25 - 2.5; }
static void values(BNNSDataType t, void *p, size_t n) {
    bool whole = t != F32 && t != F16 && t != BF16;
    for (size_t i = 0; i < n; i++) {
        double v = value(i);
        if (whole) v = t == BOOLE ? v > 0 : t == U8 || t == U16 || t == U32 || t == U64 ? fabs(trunc(v * 4)) : trunc(v * 4);
        set(t, p, i, v);
    }
}

/* Numbers to a precision both libraries' arithmetic agrees to, relative to the largest. */
static void show(const char *name, BNNSDataType t, const void *p, size_t n) {
    double top = 0, unit = 0;
    for (size_t i = 0; i < n; i++)
        if (isfinite(el(t, p, i))) top = fmax(top, fabs(el(t, p, i)));
    if (top && (t == F32 || t == F16 || t == BF16)) unit = pow(10, floor(log10(top * 1.01)) - (t == F32 ? 3 : 1));
    printf("%s:", name);
    for (size_t i = 0; i < n; i++) {
        double v = t == F32 && top < 3e-6 ? 0 : el(t, p, i); /* what is left of a sum of 0 */
        if (unit && isfinite(v)) v = floor(v / unit + .637) * unit; /* off centre, to split no ties */
        printf(" %.10g", v == 0 ? 0 : v);
    }
    printf("\n");
}
static void showr(const char *name, int result, BNNSDataType t, const void *p, size_t n) {
    printf("%s %d", name, result);
    if (result == 0 && n) show("", t, p, n);
    else printf("\n");
}

/* Descriptors, sizes and conversions */

static void test_descriptors(void) {
    static const uint32_t layouts[] = {VEC, 0x18000, FM1, RM, CM, LM2, FM2, 0x21001, CHW, 0x30001, 0x30002, 0x30003,
        LM3, FM3, OIHW, 0x40001, 0x40002, 0x40010, LM4, FM4, 0x58000, FM5, 0x68000, 0x68001, 0x78000, 0x78001,
        0x88000, 0x88001, 0, 0x20005, 0x98000, 0x50000, 0x8000};
    float x[8];
    for (size_t i = 0; i < COUNT(layouts); i++) {
        Desc d = desc(layouts[i], F32, x, 2, 3, 4, 5);
        for (int k = 4; k < 8; k++) d.size[k] = 2;
        printf("layout %x rank %zd size %zu", layouts[i], BNNSDataLayoutGetRank(layouts[i]), BNNSNDArrayGetDataSize(&d));
        d.stride[0] = 2;
        printf(" %zu", BNNSNDArrayGetDataSize(&d));
        d.stride[0] = 1;
        d.stride[1] = 10;
        printf(" %zu", BNNSNDArrayGetDataSize(&d));
        d.data_type = F16;
        printf(" %zu\n", BNNSNDArrayGetDataSize(&d));
    }
    static const uint32_t all[] = {F32, F16, BF16, I8, U8, I16, U16, I32, U32, I64, U64, BOOLE, 0, 0x20001, 0x20004,
        0x40003, 0x40006, 0x80001, 0x80008, 0x10000};
    for (size_t i = 0; i < COUNT(all); i++) {
        Desc d = desc(RM, all[i], x, 5, 3, 0, 0);
        BNNSTensor t = {.data_type = all[i], .rank = 2, .shape = {3, 5}, .stride = {5, 1}};
        printf("type %x: %zu %zu\n", all[i], BNNSNDArrayGetDataSize(&d), BNNSTensorGetAllocationSize(&t));
    }
    Desc empty = desc(VEC, F32, x, 0, 0, 0, 0), null = desc(VEC, F32, NULL, 5, 0, 0, 0);
    printf("empty %zu null data %zu\n", BNNSNDArrayGetDataSize(&empty), BNNSNDArrayGetDataSize(&null));
    static const struct { uint8_t rank; ssize_t shape[3], stride[3]; } tensors[] = {{0, {0}, {0}}, {1, {5}, {1}},
        {1, {5}, {3}}, {2, {3, 5}, {7, 1}}, {2, {3, 5}, {1, 3}}, {2, {-1, 5}, {5, 1}}, {2, {3, 5}, {-1, 1}},
        {2, {0, 5}, {5, 1}}, {2, {3, 5}, {0, 0}}, {2, {3, 5}, {0, 1}}, {3, {2, 3, 4}, {24, 8, 2}},
        {2, {(ssize_t)1 << 40, (ssize_t)1 << 40}, {(ssize_t)1 << 40, 1}}};
    for (size_t i = 0; i < COUNT(tensors); i++) {
        BNNSTensor t = {.data_type = F32, .rank = tensors[i].rank};
        for (int k = 0; k < 3; k++) {
            t.shape[k] = tensors[i].shape[k];
            t.stride[k] = tensors[i].stride[k];
        }
        printf("tensor %zu: %zd\n", i, BNNSTensorGetAllocationSize(&t));
    }
}

static void test_convert(void) {
    static const double v[] = {-3.5, -2.5, -1.5, -.5, 0, .5, 1.5, 2.5, 3.49, 100.7, 130, -130, 300, -40000, 70000, 3e9,
        -3e9, 0};
    enum { N = COUNT(v) };
    for (size_t i = 0; i < COUNT(types); i++)
        for (size_t o = 0; o < COUNT(types); o++)
            for (int s = 0; s < 3; s++) {
                BNNSDataType in = types[i], out = types[o];
                int64_t from[N] = {0}, to[N] = {0};
                double low = in == I8 ? -128 : in == I16 ? -32768 : in == I32 ? -2147483648. : in == I64 ? -4e9 : 0;
                double high = in == BOOLE ? 1 : in == I8 ? 127 : in == U8 ? 255 : in == I16 ? 32767 : in == U16 ? 65535
                    : in == I32 ? 2147483647. : 4294967295.;
                for (int k = 0; k < N; k++) set(in, from, k, i < 3 ? v[k] : fmin(fmax(trunc(v[k]), low), high));
                BNNSLayerParametersActivation p = {.i_desc = desc(VEC, in, from, N, 0, 0, 0),
                    .o_desc = desc(VEC, out, to, N, 0, 0, 0)};
                Desc *d = s == 1 ? &p.o_desc : &p.i_desc;
                if (s) {
                    d->data_scale = 2;
                    d->data_bias = 1;
                }
                printf("%s to %s scaled %d", tn(in), tn(out), s);
                showr("", BNNSDirectApplyActivationBatch(&p, NULL, 1, N, N), out, to, N);
            }
}

/* Activations */

static void test_activation(void) {
    static const float x[] = {-7, -3.5f, -2, -1, -.5f, -.1f, 0, .1f, .5f, 1, 2, 2.9f, 3.5f, 6.5f, 20, -30};
    enum { N = COUNT(x) };
    static const float ab[][2] = {{1, 1}, {.5f, 2}, {-.3f, .7f}};
    float y[N], dx[N], dy[N];
    for (int k = 0; k < N; k++) dy[k] = 1 + k * .5f;
    for (uint32_t f = 0; f < 37; f++) {
        if (f == BNNSActivationFunctionGumbel || f == BNNSActivationFunctionGumbelMax) continue;
        if (f == BNNSActivationFunctionIntegerLinearSaturate || f == BNNSActivationFunctionIntegerLinearSaturatePerChannel)
            continue; /* Apple's writes nothing from float to float */
        for (size_t c = 0; c < COUNT(ab); c++) {
            if (f == BNNSActivationFunctionCELU && ab[c][0] < 0) continue; /* overflows */
            BNNSLayerParametersActivation p = {.i_desc = desc(VEC, F32, NULL, N, 0, 0, 0),
                .o_desc = desc(VEC, F32, NULL, N, 0, 0, 0),
                .activation = {.function = f, .alpha = ab[c][0], .beta = ab[c][1], .iscale = 3, .ioffset = 4, .ishift = 1}};
            BNNSFilter l = BNNSFilterCreateLayerActivation(&p, NULL);
            printf("activation %u (%g, %g) %s\n", f, ab[c][0], ab[c][1], l ? "made" : "refused");
            if (!l) continue;
            showr("  y", BNNSFilterApply(l, x, y), F32, y, N);
            Desc in_delta = desc(VEC, F32, dx, N, 0, 0, 0), out_delta = desc(VEC, F32, dy, N, 0, 0, 0);
            fill(F32, dx, N, 0);
            showr("  dx both", BNNSFilterApplyBackwardBatch(l, 1, x, N, &in_delta, N, y, N, &out_delta, N, NULL, NULL),
                F32, dx, N);
            fill(F32, dx, N, 0);
            showr("  dx in", BNNSFilterApplyBackwardBatch(l, 1, x, N, &in_delta, N, NULL, N, &out_delta, N, NULL, NULL),
                F32, dx, N);
            fill(F32, dx, N, 0);
            showr("  dx out", BNNSFilterApplyBackwardBatch(l, 1, NULL, N, &in_delta, N, y, N, &out_delta, N, NULL, NULL),
                F32, dx, N);
            float dw = 7;
            Desc weights = desc(VEC, F32, &dw, 1, 0, 0, 0);
            showr("  dw", BNNSFilterApplyBackwardBatch(l, 1, x, N, &in_delta, N, y, N, &out_delta, N, &weights, NULL),
                F32, &dw, 1);
            BNNSFilterDestroy(l);
        }
    }
}

static void test_activation2(void) {
    float x[128], y[128], dx[128], dy[128];
    values(F32, x, 128);
    values(F32, dy, 128);
    /* softmax over chosen axes, batches, strides and layouts */
    static const uint32_t functions[] = {BNNSActivationFunctionSoftmax, BNNSActivationFunctionLogSoftmax,
        BNNSActivationFunctionTanh, BNNSActivationFunctionPReLUPerChannel};
    static const uint32_t layouts[] = {CHW, FM3, LM3};
    for (size_t f = 0; f < COUNT(functions); f++)
        for (size_t l = 0; l < COUNT(layouts); l++)
            for (uint32_t axes = 0; axes < 9; axes++) {
                BNNSLayerParametersActivation p = {.i_desc = desc(layouts[l], F32, NULL, 2, 3, 4, 0),
                    .o_desc = desc(layouts[l], F32, NULL, 2, 3, 4, 0), .axis_flags = axes,
                    .activation = {.function = functions[f], .alpha = .5f, .beta = 1}};
                if (axes == 3) p.i_desc.stride[1] = p.o_desc.stride[1] = 5;
                size_t step = axes == 3 ? 60 : 30;
                BNNSFilter filter = BNNSFilterCreateLayerActivation(&p, NULL);
                printf("%u layout %x axes %u %s\n", functions[f], layouts[l], axes, filter ? "made" : "refused");
                if (!filter) continue;
                fill(F32, y, 128, 9);
                showr("  y", BNNSFilterApplyBatch(filter, 2, x, step, y, step), F32, y, 2 * step);
                Desc in_delta = p.i_desc, out_delta = p.o_desc, dw = desc(VEC, F32, NULL, 4, 0, 0, 0);
                float slopes[4] = {1, 2, 3, 4};
                in_delta.data = dx;
                out_delta.data = dy;
                dw.data = slopes;
                fill(F32, dx, 128, 9);
                /* Apple's gradient over axes that aren't next to each other stops after the first group */
                if (f < 2 && (axes == 5 || axes == 3)) continue;
                Desc *w = functions[f] == BNNSActivationFunctionPReLUPerChannel ? &dw : NULL;
                showr("  dx", BNNSFilterApplyBackwardBatch(filter, 2, x, step, &in_delta, step, y, step, &out_delta,
                    step, w, NULL), F32, dx, 2 * step);
                if (w) show("  dw", F32, slopes, 4);
                BNNSFilterDestroy(filter);
            }
    /* other types */
    for (size_t i = 0; i < COUNT(types); i++)
        for (size_t o = 0; o < COUNT(types); o++) {
            char from[128], to[128] = {0};
            values(types[i], from, 12);
            BNNSLayerParametersActivation p = {.i_desc = desc(VEC, types[i], from, 12, 0, 0, 0),
                .o_desc = desc(VEC, types[o], to, 12, 0, 0, 0),
                .activation = {.function = BNNSActivationFunctionRectifiedLinear}};
            printf("relu %s to %s", tn(types[i]), tn(types[o]));
            showr("", BNNSDirectApplyActivationBatch(&p, NULL, 1, 12, 12), types[o], to, 12);
        }
    /* refusals */
    BNNSLayerParametersActivation p = {.i_desc = desc(VEC, F32, x, 5, 0, 0, 0), .o_desc = desc(VEC, F32, y, 5, 0, 0, 0)};
    BNNSLayerParametersActivation q = p;
    q.o_desc.size[0] = 4;
    printf("sizes differ %d\n", BNNSFilterCreateLayerActivation(&q, NULL) != NULL);
    q = p;
    q.activation.function = 99;
    printf("unknown function %d\n", BNNSFilterCreateLayerActivation(&q, NULL) != NULL);
    q = p;
    q.i_desc.layout = q.o_desc.layout = 0x20005;
    printf("unknown layout %d\n", BNNSFilterCreateLayerActivation(&q, NULL) != NULL);
    q = p;
    q.o_desc.layout = FM1;
    printf("layouts differ %d\n", BNNSFilterCreateLayerActivation(&q, NULL) != NULL);
    printf("no filter %d\n", BNNSFilterApply(NULL, x, y));
    BNNSFilterDestroy(NULL);
    BNNSFilter filter = BNNSFilterCreateLayerActivation(&p, NULL);
    printf("no output %d\n", BNNSFilterApply(filter, x, NULL));
    printf("two inputs %d\n", BNNSFilterApplyTwoInput(filter, x, x, y));
    BNNSFilterDestroy(filter);
    /* the parameters of a made filter */
    for (uint32_t f = 0; f < 8; f++)
        for (int target = 0; target < 3; target++) {
            q = p;
            q.activation.function = f;
            q.activation.alpha = 2;
            q.activation.beta = 3;
            filter = BNNSFilterCreateLayerActivation(&q, NULL);
            Desc d = BNNSGetPointer(filter, target);
            printf("pointer %u %d: layout %x size %zu stride %zu type %x value %g\n", f, target, d.layout, d.size[0],
                d.stride[0], d.data_type, d.data ? *(float *)d.data : -1);
            BNNSFilterDestroy(filter);
        }
    BNNSVectorDescriptor v = {.size = 8, .data_type = F32};
    BNNSActivation tanh = {.function = BNNSActivationFunctionTanh};
    filter = BNNSFilterCreateVectorActivationLayer(&v, &v, &tanh, NULL);
    showr("vector activation", BNNSFilterApply(filter, x, y), F32, y, 8);
    BNNSFilterDestroy(filter);
}

/* Copy, transpose, tile and the rest of tensor.c */

static void test_copy(void) {
    float x[64], y[64];
    char big[256], out[256];
    values(F32, x, 64);
    static const uint32_t two[] = {RM, CM, LM2, FM2}, three[] = {CHW, LM3, FM3}, four[] = {OIHW, LM4, FM4};
    static const struct { const uint32_t *layouts; int count; } sets[] = {{two, 4}, {three, 3}, {four, 3}};
    for (size_t s = 0; s < COUNT(sets); s++)
        for (int i = 0; i < sets[s].count; i++)
            for (int o = 0; o < sets[s].count; o++)
                for (int strided = 0; strided < 3; strided++) {
                    Desc from = desc(sets[s].layouts[i], F32, x, 2, 3, 2, 2), to = desc(sets[s].layouts[o], F32, y, 2, 3, 2, 2);
                    if (strided == 1) from.stride[0] = 2;
                    if (strided == 2) to.stride[1] = 4;
                    fill(F32, y, 64, 9);
                    printf("copy %x to %x strided %d", from.layout, to.layout, strided);
                    showr("", BNNSCopy(&to, &from, NULL), F32, y, 60);
                }
    for (size_t i = 0; i < COUNT(types); i++)
        for (size_t o = 0; o < COUNT(types); o++) {
            values(types[i], big, 12);
            Desc from = desc(VEC, types[i], big, 12, 0, 0, 0), to = desc(VEC, types[o], out, 12, 0, 0, 0);
            printf("copy %s to %s", tn(types[i]), tn(types[o]));
            showr("", BNNSCopy(&to, &from, NULL), types[o], out, 12);
        }
    Desc from = desc(RM, F32, x, 1, 3, 0, 0), to = desc(RM, F32, y, 4, 3, 0, 0);
    showr("copy repeating", BNNSCopy(&to, &from, NULL), F32, y, 12);
    from = desc(LM3, F32, x, 2, 1, 3, 0);
    to = desc(LM3, F32, y, 2, 2, 3, 0);
    showr("copy repeating the middle", BNNSCopy(&to, &from, NULL), F32, y, 12);
    from.layout = 0x20005;
    showr("copy unknown layout", BNNSCopy(&to, &from, NULL), F32, y, 12);
    from = desc(RM, F32, x, 2, 3, 0, 0);
    showr("copy ranks differ", BNNSCopy(&to, &from, NULL), F32, y, 12);
    for (size_t l = 0; l < 3; l++)
        for (size_t a = 0; a < 4; a++)
            for (size_t b = 0; b < 4; b++) {
                size_t n[3] = {2, 3, 4};
                from = desc(three[l], F32, x, n[0], n[1], n[2], 0);
                if (a < 3 && b < 3) {
                    size_t t = n[a];
                    n[a] = n[b];
                    n[b] = t;
                }
                to = desc(three[l], F32, y, n[0], n[1], n[2], 0);
                printf("transpose %x %zu %zu", three[l], a, b);
                showr("", BNNSTranspose(&to, &from, a, b, NULL), F32, y, 24);
            }
}

static void test_tile(void) {
    float x[64], y[96];
    values(F32, x, 64);
    static const uint32_t layouts[] = {CHW, LM3, FM3};
    static const size_t sizes[][3] = {{2, 3, 2}, {4, 3, 2}, {2, 6, 4}, {6, 3, 2}, {4, 6, 4}, {3, 3, 2}, {1, 3, 2}, {2, 3, 0}};
    for (size_t l = 0; l < COUNT(layouts); l++)
        for (size_t s = 0; s < COUNT(sizes); s++) {
            Desc in = desc(layouts[l], F32, x, 2, 3, 2, 0), out = desc(layouts[l], F32, y, sizes[s][0], sizes[s][1], sizes[s][2], 0);
            fill(F32, y, 96, 9);
            printf("tile %x %zu", layouts[l], s);
            showr("", BNNSTile(&in, &out, NULL), F32, y, 96);
            if (s == 5 || s == 6 || s == 7) continue;
            Desc down = in, up = out;
            down.data = y;
            up.data = x;
            for (int accumulate = 0; accumulate < 2; accumulate++) {
                down.flags = accumulate;
                fill(F32, y, 96, 9);
                printf("tile backward %x %zu %d", layouts[l], s, accumulate);
                if (sizes[s][0] * sizes[s][1] * sizes[s][2] > 64) { printf("\n"); continue; }
                showr("", BNNSTileBackward(&down, &up, NULL), F32, y, 12);
            }
        }
    char big[256], out[256];
    for (size_t i = 0; i < COUNT(types); i++) {
        values(types[i], big, 4);
        memset(out, 0, sizeof out);
        Desc in = desc(RM, types[i], big, 2, 2, 0, 0), to = desc(RM, types[i], out, 4, 2, 0, 0);
        printf("tile %s", tn(types[i]));
        showr("", BNNSTile(&in, &to, NULL), types[i], out, 8);
    }
}

static void test_gather(void) {
    float x[64], y[64];
    values(F32, x, 64);
    static const uint32_t layouts[] = {CHW, LM3, FM3};
    int32_t line[] = {1, 0, 1}, full[24], bad[] = {1, 5, 0}, negative[] = {1, -1, 0};
    for (int k = 0; k < 24; k++) full[k] = k % 2;
    for (size_t l = 0; l < COUNT(layouts); l++)
        for (size_t axis = 0; axis < 4; axis++) {
            size_t n[3] = {2, 3, 2}, m[3] = {2, 3, 2};
            if (axis < 3) m[axis] = 3;
            Desc in = desc(layouts[l], F32, x, n[0], n[1], n[2], 0), out = desc(layouts[l], F32, y, m[0], m[1], m[2], 0);
            Desc index = desc(VEC, I32, line, 3, 0, 0, 0);
            fill(F32, y, 64, 9);
            printf("gather %x %zu", layouts[l], axis);
            showr("", BNNSGather(axis, &in, &index, &out, NULL), F32, y, 20);
            index = desc(layouts[l], I32, full, m[0], m[1], m[2], 0);
            printf("gather full %x %zu", layouts[l], axis);
            showr("", BNNSGather(axis, &in, &index, &out, NULL), F32, y, 20);
            for (int op = 0; op < 2; op++) {
                Desc few = out, many = in;
                few.data = x;
                many.data = y;
                fill(F32, y, 64, 9);
                printf("scatter full %x %zu %d", layouts[l], axis, op);
                if (!op) { printf("\n"); continue; } /* the order is undefined */
                showr("", BNNSScatter(axis, BNNSReduceFunctionSum, &few, &index, &many, NULL), F32, y, 20);
            }
        }
    Desc in = desc(LM2, F32, x, 4, 3, 0, 0), out = desc(LM2, F32, y, 4, 3, 0, 0), index = desc(VEC, I32, bad, 3, 0, 0, 0);
    printf("gather out of range %d\n", BNNSGather(1, &in, &index, &out, NULL));
    index.data = negative;
    printf("gather negative %d\n", BNNSGather(1, &in, &index, &out, NULL));
    fill(F32, y, 12, 0);
    showr("scatter negative", BNNSScatter(1, BNNSReduceFunctionSum, &in, &index, &out, NULL), F32, y, 12);
    index = desc(VEC, I32, line, 2, 0, 0, 0);
    printf("gather wrong count %d\n", BNNSGather(1, &in, &index, &out, NULL));
    int32_t order[] = {2, 0, 1};
    index = desc(VEC, I32, order, 3, 0, 0, 0);
    showr("scatter none", BNNSScatter(1, BNNSReduceFunctionNone, &in, &index, &out, NULL), F32, y, 12);
    for (uint32_t op = 0; op < 17; op++)
        if (op != BNNSReduceFunctionSum && op != BNNSReduceFunctionNone)
            printf("scatter op %u %d\n", op, BNNSScatter(1, op, &in, &index, &out, NULL));
    char data[256], from[256], to[256];
    for (size_t t = 0; t < COUNT(types); t++) {
        for (int k = 0; k < 3; k++) set(types[t], data, k, order[k]);
        index = desc(VEC, types[t], data, 3, 0, 0, 0);
        fill(F32, y, 12, 9);
        printf("gather by %s", tn(types[t]));
        showr("", BNNSGather(1, &in, &index, &out, NULL), F32, y, 12);
        index = desc(VEC, I32, order, 3, 0, 0, 0);
        for (size_t o = 0; o < COUNT(types); o++) {
            values(types[t], from, 12);
            fill(types[o], to, 12, 1);
            Desc a = desc(LM2, types[t], from, 4, 3, 0, 0), b = desc(LM2, types[o], to, 4, 3, 0, 0);
            if (t == o) { /* Apple's reads the wrong bytes when they differ */
                printf("gather %s", tn(types[t]));
                showr("", BNNSGather(1, &a, &index, &b, NULL), types[o], to, 12);
            }
            fill(types[o], to, 12, 1);
            printf("scatter %s to %s", tn(types[t]), tn(types[o]));
            showr("", BNNSScatter(1, BNNSReduceFunctionSum, &a, &index, &b, NULL), types[o], to, 12);
        }
    }
    /* index vectors of 1 to 3 coordinates */
    static const uint32_t matrices[] = {FM2, LM2, RM};
    for (size_t l = 0; l < COUNT(layouts); l++)
        for (size_t m = 0; m < COUNT(matrices); m++)
            for (size_t known = 1; known < 4; known++) {
                int32_t vectors[12];
                for (int k = 0; k < 12; k++) vectors[k] = (k * 5 + 1) % 7 % 2;
                Desc input = desc(layouts[l], F32, x, 2, 3, 2, 0), points = desc(matrices[m], I32, vectors, 4, known, 0, 0);
                static const size_t tail[] = {3, 2};
                uint32_t shapes[] = {VEC, first_major(layouts[l]) ? FM2 : LM2, first_major(layouts[l]) ? FM3 : LM3};
                Desc output = desc(shapes[3 - known], F32, y, 4, known < 3 ? tail[known - 1] : 0, known < 2 ? 2 : 0, 0);
                fill(F32, y, 64, 9);
                printf("gatherND %x by %x %zu", layouts[l], matrices[m], known);
                showr("", BNNSGatherND(&input, &points, &output, NULL), F32, y, 26);
                input.data = y;
                output.data = x;
                fill(F32, y, 64, 9);
                printf("scatterND %x by %x %zu", layouts[l], matrices[m], known);
                showr("", BNNSScatterND(BNNSReduceFunctionSum, &output, &points, &input, NULL), F32, y, 26);
            }
}

static void test_shuffle(void) {
    float x[400], y[400];
    for (int k = 0; k < 400; k++) x[k] = k;
    for (uint32_t type = 0; type < 5; type++)
        for (int rank = 4; rank < 6; rank++) /* Apple's fails or crashes at rank 3 */
            for (int first = 0; first < 2; first++) {
                size_t deep[5] = {3, 2, 8, 2, 1}, wide[5] = {6, 4, 2, 2, 1};
                Desc a = {.data_type = F32, .data = x, .layout = (uint32_t)rank << 16 | 0x8000 | first}, b = a;
                b.data = y;
                bool up = type == 0 || type == 2;
                for (int k = 0; k < rank; k++) {
                    a.size[first ? rank - 1 - k : k] = up ? deep[k] : wide[k];
                    b.size[first ? rank - 1 - k : k] = up ? wide[k] : deep[k];
                }
                fill(F32, y, 400, 9);
                printf("shuffle %u rank %d first %d", type, rank, first);
                showr("", BNNSShuffle(type, &a, &b, NULL), F32, y, 96);
            }
    Desc a = desc(CHW, F32, x, 3, 2, 4, 0), b = desc(CHW, F32, y, 6, 4, 1, 0);
    showr("shuffle chw", BNNSShuffle(0, &a, &b, NULL), F32, y, 24);
    b.size[0] = 5;
    printf("shuffle wrong sizes %d\n", BNNSShuffle(0, &a, &b, NULL));
    a = desc(LM2, F32, x, 3, 2, 0, 0);
    b = desc(LM2, F32, y, 6, 4, 0, 0);
    printf("shuffle rank 2 %d\n", BNNSShuffle(0, &a, &b, NULL));
    static const uint32_t layouts[] = {LM2, FM2, LM3, FM3, CHW, VEC}; /* Apple's reads size[2] of matrices */
    for (size_t l = 0; l < COUNT(layouts); l++)
        for (int lower = -1; lower < 3; lower++)
            for (int upper = -1; upper < 3; upper++) {
                a = desc(layouts[l], F32, x + 1, 4, 3, 2, 0);
                b = desc(layouts[l], F32, y, 4, 3, 2, 0);
                fill(F32, y, 24, 9);
                printf("band %x %d %d", layouts[l], lower, upper);
                showr("", BNNSBandPart(lower, upper, &a, &b, NULL), F32, y, 24);
            }
    for (size_t t = 0; t < COUNT(types); t++) {
        char from[128], to[128] = {0};
        fill(types[t], from, 12, 1);
        a = desc(LM2, types[t], from, 4, 3, 0, 0);
        b = desc(LM2, types[t], to, 4, 3, 0, 0);
        printf("band %s", tn(types[t]));
        showr("", BNNSBandPart(0, 1, &a, &b, NULL), types[t], to, 12);
        float wide[24];
        a = desc(LM4, types[t], from, 1, 1, 4, 1);
        b = desc(LM4, types[t], wide, 2, 2, 1, 1);
        printf("shuffle %s", tn(types[t]));
        showr("", BNNSShuffle(0, &a, &b, NULL), types[t], wide, 4);
    }
}

static void test_compare(void) {
    char a[256], b[256];
    uint8_t out[64];
    for (size_t t = 0; t < COUNT(types); t++)
        for (uint32_t op = 0; op < 13; op++) {
            values(types[t], a, 12);
            values(types[t], b, 12);
            for (int k = 0; k < 6; k++) set(types[t], b, k, el(types[t], a, 11 - k));
            Desc x = desc(LM2, types[t], a, 4, 3, 0, 0), y = desc(LM2, types[t], b, 4, 3, 0, 0), o = desc(LM2, BOOLE, out, 4, 3, 0, 0);
            printf("compare %s %u", tn(types[t]), op);
            showr("", BNNSCompareTensor(&x, &y, op, &o), BOOLE, out, 12);
        }
    float x[24], y[24];
    values(F32, x, 24);
    values(F32, y, 24);
    x[2] = NAN;
    x[5] = 3;
    static const uint32_t layouts[] = {VEC, RM, CM, LM2, FM2, CHW, LM3, FM3, OIHW, LM4, FM4};
    for (size_t l = 0; l < COUNT(layouts); l++)
        for (int k = 0; k < 6; k++) {
            Desc p = desc(layouts[l], F32, x, 2, 3, 2, 2), q = p, o = p;
            q.data = y;
            o.data = out;
            o.data_type = BOOLE;
            if (k == 1) p.size[0] = 1;
            if (k == 2) q.size[1] = 1;
            if (k == 3) p.size[0] = q.size[0] = 1;
            if (k == 4) q.size[0] = 3;
            if (k == 5) o.stride[0] = 2;
            memset(out, 7, sizeof out);
            printf("compare %x case %d", layouts[l], k);
            showr("", BNNSCompareTensor(&p, &q, BNNSRelationalOperatorLessEqual, &o), BOOLE, out, k == 5 ? 48 : 24);
        }
    Desc p = desc(VEC, F32, x, 6, 0, 0, 0), q = desc(VEC, F16, y, 6, 0, 0, 0), o = desc(VEC, BOOLE, out, 6, 0, 0, 0);
    printf("compare types differ %d\n", BNNSCompareTensor(&p, &q, 0, &o));
    q = p;
    o.data_type = F32;
    printf("compare to f32 %d\n", BNNSCompareTensor(&p, &q, 0, &o));
    o.data_type = U8;
    printf("compare to u8 %d\n", BNNSCompareTensor(&p, &q, 0, &o));
    o.data_type = BOOLE;
    printf("compare nothing %d %d %d\n", BNNSCompareTensor(NULL, &q, 0, &o), BNNSCompareTensor(&p, NULL, 0, &o),
        BNNSCompareTensor(&p, &q, 0, NULL));
    q = desc(LM2, F32, x, 6, 1, 0, 0);
    printf("compare layouts differ %d\n", BNNSCompareTensor(&p, &q, 0, &o));
}

static void test_topk(void) {
    float x[96], y[64];
    int32_t where[64];
    uint8_t yes[64];
    values(F32, x, 96);
    static const uint32_t layouts[] = {VEC, LM2, FM2, RM, LM3, FM3, CHW};
    for (size_t l = 0; l < COUNT(layouts); l++)
        for (size_t axis = 0; axis < 4; axis++)
            for (size_t K = 0; K < 6; K++) {
                int rank = (int)(layouts[l] >> 16);
                if (K == 0 || (axis < 3 && (int)axis < rank && K > (size_t[]){4, 3, 2}[axis])) continue;
                if ((int)axis >= rank && K != 1) continue;
                Desc in = desc(layouts[l], F32, x, 4, 3, 2, 0), best = in, index;
                best.data = y;
                best.size[axis] = K;
                index = best;
                index.data = where;
                index.data_type = I32;
                fill(F32, y, 64, 9);
                fill(I32, where, 64, 9);
                printf("topk %x axis %zu K %zu", layouts[l], axis, K);
                showr("", BNNSDirectApplyTopK(K, axis, 2, &in, 24, &best, 24, &index, 24, NULL), F32, y, 48);
                show("  at", I32, where, 48);
            }
    static const uint32_t sources[] = {LM2, FM2, RM, LM3, FM3, CHW};
    for (size_t l = 0; l < COUNT(sources); l++)
        for (size_t axis = 0; axis < 3; axis++)
            for (size_t K = 1; K < 4; K++) {
                int rank = (int)(sources[l] >> 16);
                if ((int)axis >= rank) continue;
                size_t n[3] = {4, 3, 2}, rest[3] = {0};
                for (int k = 0, j = 0; k < rank; k++)
                    if (k != (int)axis) rest[j++] = n[k];
                Desc in = desc(sources[l], F32, x, 4, 3, 2, 0);
                Desc test = desc(rank == 2 ? VEC : first_major(sources[l]) ? FM2 : LM2, I32, where, rest[0], rest[1], 0, 0), out = test;
                out.data = yes;
                out.data_type = BOOLE;
                for (int k = 0; k < 64; k++) where[k] = k % (int)n[axis];
                memset(yes, 7, 64);
                printf("in topk %x axis %zu K %zu", sources[l], axis, K);
                showr("", BNNSDirectApplyInTopK(K, axis, 2, &in, 24, &test, 12, &out, 12, NULL), BOOLE, yes, 24);
            }
    Desc in = desc(VEC, F32, x, 8, 0, 0, 0), best = desc(VEC, F32, y, 3, 0, 0, 0), none = desc(VEC, I32, NULL, 3, 0, 0, 0);
    showr("topk without indices", BNNSDirectApplyTopK(3, 0, 1, &in, 0, &best, 0, &none, 0, NULL), F32, y, 3);
    best.data_type = F16;
    printf("topk types differ %d\n", BNNSDirectApplyTopK(3, 0, 1, &in, 0, &best, 0, &none, 0, NULL));
    best.data_type = F32;
    best.size[0] = 4;
    printf("topk wrong K %d\n", BNNSDirectApplyTopK(3, 0, 1, &in, 0, &best, 0, &none, 0, NULL));
    char from[128], to[128], at[128];
    for (size_t t = 0; t < COUNT(types); t++) {
        values(types[t], from, 8);
        in = desc(VEC, types[t], from, 8, 0, 0, 0);
        best = desc(VEC, types[t], to, 3, 0, 0, 0);
        printf("topk %s", tn(types[t]));
        showr("", BNNSDirectApplyTopK(3, 0, 1, &in, 0, &best, 0, &none, 0, NULL), types[t], to, 3);
        in = desc(VEC, F32, x, 8, 0, 0, 0);
        best = desc(VEC, F32, y, 3, 0, 0, 0);
        Desc index = desc(VEC, types[t], at, 3, 0, 0, 0);
        printf("topk at %s", tn(types[t]));
        showr("", BNNSDirectApplyTopK(3, 0, 1, &in, 0, &best, 0, &index, 0, NULL), types[t], at, 3);
    }
}

/* Matrix products and contractions */

static void test_matmul(void) {
    float a[96], b[96], c[96];
    values(F32, a, 96);
    for (int k = 0; k < 96; k++) b[k] = (float)value(k + 5);
    static const uint32_t layouts[][3] = {{RM, RM, RM}, {CM, CM, CM}, {LM2, LM2, LM2}, {FM2, FM2, FM2}, {RM, LM2, LM2},
        {FM3, FM3, FM3}, {LM3, LM3, LM3}, {CHW, CHW, CHW}, {FM3, FM2, FM3}, {LM2, LM3, LM3}};
    for (size_t l = 0; l < COUNT(layouts); l++)
        for (int k = 0; k < 4; k++) {
            /* A 4x3, B 3x2 as rows by columns */
            size_t n[3][2] = {{4, 3}, {3, 2}, {4, 2}};
            if (k & 1) { n[0][0] = 3; n[0][1] = 4; }
            if (k & 2) { n[1][0] = 2; n[1][1] = 3; }
            for (int order = 0; order < 2; order++) {
                Desc d[3];
                for (int m = 0; m < 3; m++) {
                    int rank = (int)(layouts[l][m] >> 16);
                    d[m] = desc(layouts[l][m], F32, m == 0 ? a : m == 1 ? b : c, 0, 0, 0, 0);
                    if (rank == 2) {
                        d[m].size[0] = n[m][order];
                        d[m].size[1] = n[m][!order];
                    } else if (order) {
                        d[m].size[0] = n[m][1];
                        d[m].size[1] = n[m][0];
                        d[m].size[2] = 2;
                    } else {
                        d[m].size[0] = 2;
                        d[m].size[1] = n[m][0];
                        d[m].size[2] = n[m][1];
                    }
                }
                fill(F32, c, 96, 9);
                printf("matmul %zu trans %d order %d", l, k, order);
                showr("", BNNSMatMul(k & 1, k & 2, .5f, d, d + 1, d + 2, NULL, NULL), F32, c, 24);
            }
        }
    char x[256], y[256], z[256];
    for (size_t t = 0; t < COUNT(types); t++)
        for (size_t o = 0; o < COUNT(types); o++) {
            values(types[t], x, 6);
            values(types[t], y, 6);
            memset(z, 0, sizeof z);
            Desc d = desc(FM2, types[t], x, 2, 3, 0, 0), e = desc(FM2, types[t], y, 3, 2, 0, 0), f = desc(FM2, types[o], z, 2, 2, 0, 0);
            printf("matmul %s to %s", tn(types[t]), tn(types[o]));
            showr("", BNNSMatMul(false, false, 1, &d, &e, &f, NULL, NULL), types[o], z, 4);
        }
}

static void backward(const char *name, BNNSFilter f, bool two, const Desc *a, const Desc *b, const Desc *o, const Desc *w,
    size_t sa, size_t sb, size_t so) {
    float up[128], da[128], db[128], dw[128];
    for (int k = 0; k < 128; k++) up[k] = (float)value(k + 9);
    for (int accumulate = 0; accumulate < 2; accumulate++) {
        fill(F32, da, 128, 1);
        fill(F32, db, 128, 1);
        fill(F32, dw, 128, 1);
        Desc in = *a, in2 = b ? *b : *a, out = *o, weights = w ? *w : *a;
        in.data = da;
        in2.data = db;
        weights.data = dw;
        out.data = up;
        in.flags = in2.flags = weights.flags = accumulate;
        int r = two ? BNNSFilterApplyBackwardTwoInputBatch(f, 2, a->data, sa, &in, sa, b->data, sb, &in2, sb, o->data, so, &out, so, NULL, NULL)
            : BNNSFilterApplyBackwardBatch(f, 2, a->data, sa, &in, sa, o->data, so, &out, so, w ? &weights : NULL, NULL);
        printf("  %s backward %d: %d\n", name, accumulate, r);
        if (r) continue;
        show("    da", F32, da, 2 * sa);
        if (two) show("    db", F32, db, 2 * sb);
        if (w) show("    dw", F32, dw, 12);
    }
}

static void test_contraction(void) {
    float a[128], b[128], c[128];
    values(F32, a, 128);
    for (int k = 0; k < 128; k++) b[k] = (float)value(k + 5);
    for (int kind = 0; kind < 4; kind++)
        for (int k = 0; k < 4; k++)
            for (int beta = 0; beta < 2; beta++) {
                BNNSLayerParametersBroadcastMatMul p = {.alpha = .5f, .beta = beta, .transA = k & 1, .transB = k & 2,
                    .quadratic = kind == 1, .a_is_weights = kind == 2, .b_is_weights = kind == 3,
                    .iA_desc = desc(FM3, F32, a, 2, 3, 3, 0), .iB_desc = desc(FM2, F32, b, 3, 3, 0, 0), .o_desc = desc(FM3, F32, c, 2, 3, 3, 0)};
                if (kind == 1) p.iB_desc = p.iA_desc;
                BNNSFilter f = BNNSFilterCreateLayerBroadcastMatMul(&p, NULL);
                printf("matmul layer %d trans %d beta %d %s\n", kind, k, beta, f ? "made" : "refused");
                if (!f) continue;
                fill(F32, c, 128, 1);
                showr("  two", BNNSFilterApplyTwoInputBatch(f, 2, a, 18, b, 9, c, 18), F32, c, 36);
                fill(F32, c, 128, 1);
                showr("  one", BNNSFilterApplyBatch(f, 2, kind == 2 ? b : a, kind == 2 ? 9 : 18, c, 18), F32, c, 36);
                if (kind == 0) backward("two", f, true, &p.iA_desc, &p.iB_desc, &p.o_desc, NULL, 18, 9, 18);
                if (kind == 1) backward("square", f, false, &p.iA_desc, NULL, &p.o_desc, NULL, 18, 0, 18);
                if (kind == 2) backward("weights a", f, false, &p.iB_desc, NULL, &p.o_desc, &p.iA_desc, 9, 0, 18);
                if (kind == 3) backward("weights b", f, false, &p.iA_desc, NULL, &p.o_desc, &p.iB_desc, 18, 0, 18);
                BNNSFilterDestroy(f);
            }
    static const struct { const char *s; int na, nb, no; size_t a[3], b[3], o[3]; } ops[] = {
        {"a_ijp, b_ijq -> o_pq", 3, 3, 2, {2, 3, 2}, {2, 3, 4}, {2, 4}},
        {"a_ij -> c_ji", 2, 0, 2, {2, 3}, {0}, {3, 2}},
        {"a_ij -> c_i", 2, 0, 1, {2, 3}, {0}, {2}},
        {"a_ij, b_jk -> c_ik", 2, 2, 2, {2, 3}, {3, 4}, {2, 4}},
        {"a_ij,b_jk->c_ik", 2, 2, 2, {2, 3}, {3, 4}, {2, 4}},
        {"a_ij, w_jk -> c_ik", 2, 2, 2, {2, 3}, {3, 4}, {2, 4}},
        {"w_ij, b_jk -> c_ik", 2, 2, 2, {2, 3}, {3, 4}, {2, 4}},
        {"x_ij, x_ik -> c_jk", 2, 2, 2, {2, 3}, {2, 3}, {3, 3}},
        {"a_ij, b_ij -> c_ij", 2, 2, 2, {2, 3}, {2, 3}, {2, 3}},
        {"a_i, b_j -> c_ij", 1, 1, 2, {2}, {3}, {2, 3}},
        {"a_i, b_i -> c_ij", 1, 1, 2, {2}, {2}, {2, 3}},
        {"a_*ij, b_*jk -> c_*ik", 3, 2, 3, {2, 2, 3}, {3, 2}, {2, 2, 2}},
        {"a_ij, b_jk -> c_ik", 2, 2, 2, {2, 3}, {2, 4}, {2, 4}},
        {"a_ij, b_jk -> c_ik", 2, 2, 2, {2, 1}, {3, 4}, {2, 4}},
        {"a_ij, b_jk", 2, 2, 2, {2, 3}, {3, 4}, {2, 4}},
        {"", 2, 2, 2, {2, 3}, {3, 4}, {2, 4}},
        {"a_ij, b_jk -> c_ikl", 2, 2, 2, {2, 3}, {3, 4}, {2, 4}},
    };
    static const uint32_t shapes[2][4] = {{VEC, VEC, FM2, FM3}, {VEC, VEC, LM2, LM3}};
    for (int last = 0; last < 2; last++)
        for (size_t k = 0; k < COUNT(ops); k++) {
            if (last && ops[k].a[1] == 1) continue; /* Apple's writes nothing */
            BNNSLayerParametersTensorContraction p = {.operation = ops[k].s, .alpha = 2, .beta = 0,
                .iA_desc = desc(shapes[last][ops[k].na], F32, a, ops[k].a[0], ops[k].a[1], ops[k].a[2], 0),
                .iB_desc = desc(shapes[last][ops[k].nb], F32, b, ops[k].b[0], ops[k].b[1], ops[k].b[2], 0),
                .o_desc = desc(shapes[last][ops[k].no], F32, c, ops[k].o[0], ops[k].o[1], ops[k].o[2], 0)};
            BNNSFilter f = BNNSFilterCreateLayerTensorContraction(&p, NULL);
            printf("contraction %d \"%s\" %s\n", last, ops[k].s, f ? "made" : "refused");
            if (!f) continue;
            fill(F32, c, 128, 1);
            showr("  two", BNNSFilterApplyTwoInputBatch(f, 2, a, 24, b, 24, c, 24), F32, c, 48);
            fill(F32, c, 128, 1);
            showr("  one", BNNSFilterApplyBatch(f, 2, a, 24, c, 24), F32, c, 48);
            if (k == 0 || k == 3 || k == 8) backward("two", f, true, &p.iA_desc, &p.iB_desc, &p.o_desc, NULL, 24, 24, 24);
            if (k == 1 || k == 2 || k == 7) backward("one", f, false, &p.iA_desc, NULL, &p.o_desc, NULL, 24, 0, 24);
            if (k == 5) backward("weights", f, false, &p.iA_desc, NULL, &p.o_desc, &p.iB_desc, 24, 0, 24);
            BNNSFilterDestroy(f);
        }
    static const uint32_t grams[][2] = {{FM3, FM2}, {LM3, LM2}, {CHW, LM2}, {CHW, RM}, {CHW, CM}};
    for (size_t k = 0; k < COUNT(grams); k++)
        for (size_t n = 2; n < 5; n++) {
            BNNSLayerParametersGram p = {.alpha = .5f, .i_desc = desc(grams[k][0], F32, a, 2, 3, 4, 0), .o_desc = desc(grams[k][1], F32, c, n, n, 0, 0)};
            BNNSFilter f = BNNSFilterCreateLayerGram(&p, NULL);
            printf("gram %zu %zu %s\n", k, n, f ? "made" : "refused");
            if (!f) continue;
            fill(F32, c, 128, 1);
            showr("  y", BNNSFilterApplyBatch(f, 2, a, 24, c, 24), F32, c, 48);
            backward("gram", f, false, &p.i_desc, NULL, &p.o_desc, NULL, 24, 0, 24);
            BNNSFilterDestroy(f);
        }
}

/* Arithmetic */

static int inputs_of(uint32_t function) {
    if (function == BNNSArithmeticMultiplyAdd || function == BNNSArithmeticSelect) return 3;
    return function < 4 || function == 21 || function == 26 || function == 27 || function == 29 || function == 30 ||
        (function >= 37 && function <= 39) ? 2 : 1;
}

static BNNSFilter arithmetic(uint32_t function, const Desc *d, const BNNSDescriptorType *t, BNNSActivation activation) {
    BNNSArithmeticUnary one = {.in = d[0], .in_type = t[0], .out = d[3], .out_type = t[3]};
    BNNSArithmeticBinary two = {.in1 = d[0], .in1_type = t[0], .in2 = d[1], .in2_type = t[1], .out = d[3], .out_type = t[3]};
    BNNSArithmeticTernary three = {.in1 = d[0], .in1_type = t[0], .in2 = d[1], .in2_type = t[1], .in3 = d[2],
        .in3_type = t[2], .out = d[3], .out_type = t[3]};
    int n = inputs_of(function);
    BNNSLayerParametersArithmetic p = {.arithmetic_function = function, .activation = activation,
        .arithmetic_function_fields = n == 1 ? (void *)&one : n == 2 ? (void *)&two : (void *)&three};
    return BNNSFilterCreateLayerArithmetic(&p, NULL);
}

static void test_arithmetic(void) {
    static const float a[] = {-3.5f, -2, -1.5f, -.5f, 0, .25f, .5f, 1, 1.5f, 2.5f, 3, 7};
    static const float b[] = {2, -.5f, 1.5f, 3, 0, 1, .25f, 1, -2, 2.5f, 0, .5f}, c[] = {1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12};
    enum { N = COUNT(a) };
    static const uint8_t yes[N] = {1, 0, 0, 1, 1, 0, 1, 0, 1, 1, 0, 0};
    static const uint32_t some[] = {F32, F16, BF16};
    char x[3][64], y[64], d[3][64], up[64];
    BNNSDescriptorType kinds[4] = {BNNSSample, BNNSSample, BNNSSample, BNNSSample};
    for (uint32_t f = 0; f < 43; f++)
        for (size_t t = 0; t < 3; t++) {
            int n = f > 40 ? 1 : inputs_of(f);
            Desc e[4];
            const void *in[3] = {x[0], x[1], x[2]};
            size_t strides[3] = {N, N, N};
            for (int k = 0; k < N; k++) {
                set(some[t], x[0], k, a[k]);
                set(some[t], x[1], k, b[k]);
                set(some[t], x[2], k, c[k]);
                set(some[t], up, k, 1 + k);
            }
            for (int k = 0; k < 4; k++) e[k] = desc(VEC, some[t], NULL, N, 0, 0, 0);
            if (f == BNNSArithmeticSelect) {
                e[0].data_type = BOOLE;
                in[0] = yes;
            }
            BNNSFilter l = arithmetic(f, e, kinds, (BNNSActivation){0});
            printf("arithmetic %u %s %s\n", f, tn(some[t]), l ? "made" : "refused");
            if (!l) continue;
            /* Apple's erf is wrong below 0, and its bfloat16 square root of 0 is NaN */
            int skip = f == BNNSArithmeticErf ? 4 : f == BNNSArithmeticSquareRoot && t == 2 ? 5 : 0;
            memset(y, 0, sizeof y);
            showr("  y", BNNSArithmeticFilterApplyBatch(l, 1, n, in, strides, y, N), some[t], y + skip * (t ? 2 : 4), N - skip);
            if (t && (f == 4 || (f >= 11 && f <= 20) || f == 35)) continue; /* rounded either way */
            Desc delta[3], out = e[3], *deltas[3];
            for (int k = 0; k < 3; k++) {
                delta[k] = e[3];
                delta[k].data = d[k];
                deltas[k] = f == BNNSArithmeticSelect && k == 0 ? NULL : &delta[k];
                memset(d[k], 0, 64);
            }
            out.data = up;
            int r = BNNSArithmeticFilterApplyBackwardBatch(l, 1, n, in, strides, deltas, strides, y, N, &out, N);
            printf("  backward %d\n", r);
            for (int k = 0; k < n && !r; k++) show("    d", some[t], d[k], N);
            BNNSFilterDestroy(l);
        }
}

static void test_arithmetic2(void) {
    float x[3][64], y[64], d[3][64], up[64];
    for (int k = 0; k < 3; k++)
        for (int i = 0; i < 64; i++) x[k][i] = (float)value((size_t)(i + 7 * k)) + (k == 1 ? 4 : 0);
    values(F32, up, 64);
    static const uint32_t layouts[] = {CHW, LM3, FM3}, functions[] = {BNNSArithmeticAdd, BNNSArithmeticDivide, BNNSArithmeticMultiplyAdd};
    const void *in[3] = {x[0], x[1], x[2]};
    /* broadcasting, samples, parameters and constants, activations */
    for (size_t l = 0; l < COUNT(layouts); l++)
        for (size_t f = 0; f < COUNT(functions); f++)
            for (int k = 0; k < 9; k++) {
                Desc e[4];
                BNNSDescriptorType kinds[4] = {BNNSSample, BNNSSample, BNNSSample, BNNSSample};
                for (int j = 0; j < 4; j++) e[j] = desc(layouts[l], F32, NULL, 2, 3, 2, 0);
                BNNSActivation activation = {.function = BNNSActivationFunctionIdentity};
                if (k == 1) e[1].size[0] = 1;
                if (k == 2) e[0].size[1] = e[1].size[2] = 1;
                if (k == 3) e[1].size[0] = e[1].size[1] = e[1].size[2] = 1;
                if (k == 4) kinds[1] = BNNSParameter;
                if (k == 5) { kinds[1] = BNNSConstant; e[1].size[1] = 1; }
                if (k == 6) activation.function = BNNSActivationFunctionTanh;
                if (k == 7) e[1].size[0] = 3;
                if (k == 8) e[3].stride[0] = 2;
                BNNSFilter filter = arithmetic(functions[f], e, kinds, activation);
                printf("arithmetic %u layout %x case %d %s\n", functions[f], layouts[l], k, filter ? "made" : "refused");
                if (!filter) continue;
                size_t strides[3] = {12, 12, 12}, n = inputs_of(functions[f]), step = k == 8 ? 24 : 12;
                fill(F32, y, 64, 9);
                showr("  y", BNNSArithmeticFilterApplyBatch(filter, 2, n, in, strides, y, step), F32, y, 2 * step);
                for (int flags = 0; flags < 2; flags++) {
                    Desc delta[3], out = e[3], *deltas[3];
                    for (int j = 0; j < 3; j++) {
                        fill(F32, d[j], 64, 1);
                        delta[j] = e[j];
                        delta[j].data = d[j];
                        delta[j].flags = flags;
                        deltas[j] = kinds[j] == BNNSConstant ? NULL : &delta[j];
                    }
                    out.data = up;
                    int r = BNNSArithmeticFilterApplyBackwardBatch(filter, 2, n, in, strides, deltas, strides, y, step, &out, step);
                    printf("  backward %d %d\n", flags, r);
                    /* (Apple's also clears what a broadcast gradient's stride skips) */
                    for (size_t j = 0; j < n && !r; j++) {
                        size_t count = e[j].size[0] * e[j].size[1] * e[j].size[2];
                        show("    d", F32, d[j], count);
                        if (kinds[j] == BNNSSample) show("    d", F32, d[j] + 12, count);
                    }
                }
                BNNSFilterDestroy(filter);
            }
    Desc e[4];
    BNNSDescriptorType kinds[4] = {BNNSSample, BNNSSample, BNNSSample, BNNSSample};
    for (int j = 0; j < 4; j++) e[j] = desc(VEC, F32, NULL, 4, 0, 0, 0);
    BNNSFilter f = arithmetic(BNNSArithmeticAdd, e, kinds, (BNNSActivation){0});
    size_t strides[3] = {4, 4, 4}, none[3] = {0};
    printf("wrong counts %d %d\n", BNNSArithmeticFilterApplyBatch(f, 1, 1, in, strides, y, 4), BNNSArithmeticFilterApplyBatch(f, 1, 3, in, strides, y, 4));
    printf("no batch %d no output %d\n", BNNSArithmeticFilterApplyBatch(f, 0, 2, in, strides, y, 4), BNNSArithmeticFilterApplyBatch(f, 1, 2, in, strides, NULL, 4));
    printf("no strides %d %d\n", BNNSArithmeticFilterApplyBatch(f, 1, 2, in, none, y, 0), BNNSArithmeticFilterApplyBatch(f, 2, 2, in, none, y, 4));
    printf("general %d %d\n", BNNSFilterApply(f, x[0], y), BNNSFilterApplyTwoInput(f, x[0], x[1], y));
    printf("no filter %d\n", BNNSArithmeticFilterApplyBatch(NULL, 1, 2, in, strides, y, 4));
    BNNSFilterDestroy(f);
    e[1].layout = FM1;
    printf("layouts differ %d\n", arithmetic(BNNSArithmeticAdd, e, kinds, (BNNSActivation){0}) != NULL);
}

/* Reductions */

static void test_reduction(void) {
    float x[64], w[64], y[64], up[64], dx[64], dw[64];
    values(F32, x, 64);
    for (int k = 0; k < 64; k++) w[k] = (float)(k % 4) * .5f, up[k] = (float)(k + 1);
    static const uint32_t layouts[] = {CHW, LM3, FM3};
    for (uint32_t f = 0; f < 17; f++) {
        if (f == BNNSReduceFunctionProduct) /* (Apple's gradient divides by the elements, so none are 0) */
            for (int k = 0; k < 64; k++) x[k] += .125f, w[k] += .5f;
        for (size_t l = 0; l < COUNT(layouts); l++)
            for (int axes = 0; axes < 8; axes++)
                for (int weighted = 0; weighted < 2; weighted++) {
                    if (l && axes != 1 && axes != 6) continue;
                    if (f == BNNSReduceFunctionMeanNonZero && !weighted) continue; /* Apple's is 0 or the sum */
                    if (f == BNNSReduceFunctionProduct && axes == 7) continue; /* large enough to round */
                    if (f == BNNSReduceFunctionNone && axes) continue; /* Apple's traps */
                    BNNSLayerParametersReduction p = {.i_desc = desc(layouts[l], F32, x, 2, 3, 4, 0), .reduce_func = f, .epsilon = 4,
                        .w_desc = desc(layouts[l], F32, weighted ? w : NULL, 2, 3, 4, 0),
                        .o_desc = desc(layouts[l], F32, y, axes & 1 ? 1 : 2, axes & 2 ? 1 : 3, axes & 4 ? 1 : 4, 0)};
                    size_t n = p.o_desc.size[0] * p.o_desc.size[1] * p.o_desc.size[2];
                    fill(F32, y, 64, 9);
                    printf("reduce %u layout %x axes %d weighted %d", f, layouts[l], axes, weighted);
                    showr("", BNNSDirectApplyReduction(&p, NULL), F32, y, n);
                    BNNSFilter filter = BNNSFilterCreateLayerReduction(&p, NULL);
                    printf("  %s\n", filter ? "made" : "refused");
                    if (!filter) continue;
                    fill(F32, y, 64, 9);
                    showr("  y", BNNSFilterApplyBatch(filter, 2, x, 24, y, n), F32, y, 2 * n);
                    Desc in = p.i_desc, out = p.o_desc, weights = p.w_desc;
                    in.data = dx;
                    out.data = up;
                    weights.data = dw;
                    for (int flags = 0; flags < 2; flags++) {
                        in.flags = weights.flags = flags;
                        fill(F32, dx, 64, 1);
                        fill(F32, dw, 64, 1);
                        int r = BNNSFilterApplyBackwardBatch(filter, 2, x, 24, &in, 24, y, n, &out, n, weighted ? &weights : NULL, NULL);
                        showr("  dx", r, F32, dx, 48);
                        if (weighted && !r) show("  dw", F32, dw, 24);
                    }
                    BNNSFilterDestroy(filter);
                }
    }
    char from[128], to[128];
    for (uint32_t f = 0; f < 17; f++)
        for (size_t i = 0; i < COUNT(types) && f != BNNSReduceFunctionNone; i++)
            for (size_t o = 0; o < COUNT(types); o++) {
                /* Apple's succeeds but writes nothing for other pairs */
                BNNSDataType a = types[i], b = types[o];
                bool index = f == BNNSReduceFunctionArgMax || f == BNNSReduceFunctionArgMin;
                bool logical = f == BNNSReduceFunctionLogicalOr || f == BNNSReduceFunctionLogicalAnd;
                bool wide = f >= BNNSReduceFunctionMean && a == F16 && b == F32;
                if (index ? !((a == F32 || a == F16) && (b == F32 || b == U16 || b == I32 || b == I64))
                        : logical ? !((a == F32 || a == F16) && (b == a || b == BOOLE))
                        : f == BNNSReduceFunctionMeanNonZero || !(wide || (a == b && (a == F32 || a == F16 || a == BF16 || a == I32))))
                    continue;
                values(types[i], from, 8);
                memset(to, 0, sizeof to);
                BNNSLayerParametersReduction p = {.i_desc = desc(LM2, types[i], from, 4, 2, 0, 0), .reduce_func = f, .epsilon = 9,
                    .o_desc = desc(LM2, types[o], to, 1, 2, 0, 0)};
                printf("reduce %u %s to %s", f, tn(types[i]), tn(types[o]));
                showr("", BNNSDirectApplyReduction(&p, NULL), types[o], to, 2);
            }
}

static float input[4096], coefficients[4096], offsets[64], result[4096], gradient_x[4096], gradient_w[4096], gradient_b[64], gradient_y[4096];
static const BNNSFilterParameters client = {.flags = BNNSFlagsUseClientPtr};

static void compute_values(void) {
    for (int k = 0; k < 4096; k++) {
        input[k] = (float)value((size_t)k);
        coefficients[k] = (float)value((size_t)k * 7 + 3) * .5f;
        gradient_y[k] = (float)value((size_t)k * 5 + 1);
        result[k] = 77;
        gradient_x[k] = gradient_w[k] = 7;
    }
    for (int k = 0; k < 64; k++) offsets[k] = (float)(k % 5) - 1.5f, gradient_b[k] = 7;
}

/* One layer forwards over two inputs, then its gradients. */
static void run_compute(BNNSFilter filter, Desc in, Desc out, Desc weights, size_t channels, uint32_t flags) {
    if (!filter) {
        printf("  refused\n");
        return;
    }
    size_t nx = in.size[0] * (in.layout == CHW ? in.size[1] * in.size[2] : 1);
    size_t ny = out.size[0] * (out.layout == CHW ? out.size[1] * out.size[2] : 1);
    size_t nw = weights.size[0] * weights.size[1] * (weights.size[2] ? weights.size[2] * weights.size[3] : 1);
    int r = BNNSFilterApplyBatch(filter, 2, input, nx, result, ny);
    printf("  apply %d", r);
    show(" y", F32, result, 2 * ny + 1);
    in.data = gradient_x, out.data = gradient_y, weights.data = gradient_w;
    Desc bias = desc(VEC, F32, gradient_b, channels, 0, 0, 0);
    in.flags = flags;
    r = BNNSFilterApplyBackwardBatch(filter, 2, input, nx, &in, nx, result, ny, &out, ny, &weights, &bias);
    printf("  backward %d", r);
    show(" dx", F32, gradient_x, 2 * nx);
    show("    dw", F32, gradient_w, nw);
    show("    db", F32, gradient_b, channels);
    BNNSFilterDestroy(filter);
}

static void test_dense(void) {
    static const uint32_t functions[] = {BNNSActivationFunctionIdentity, BNNSActivationFunctionTanh, BNNSActivationFunctionSoftmax,
        BNNSActivationFunctionRectifiedLinear, BNNSActivationFunctionLogSoftmax, BNNSActivationFunctionSigmoid, 99};
    for (size_t f = 0; f < COUNT(functions); f++)
        for (int columns = 0; columns < 2; columns++)
            for (int bias = 0; bias < 2; bias++) {
                compute_values();
                BNNSLayerParametersFullyConnected p = {.i_desc = desc(VEC, F32, 0, 5, 0, 0, 0), .o_desc = desc(VEC, F32, 0, 3, 0, 0, 0),
                    .w_desc = columns ? desc(CM, F32, coefficients, 3, 5, 0, 0) : desc(RM, F32, coefficients, 5, 3, 0, 0),
                    .activation = {.function = functions[f], .alpha = .5f}};
                if (bias) p.bias = desc(VEC, F32, offsets, 3, 0, 0, 0);
                printf("dense function %u columns %d bias %d\n", functions[f], columns, bias);
                run_compute(BNNSFilterCreateLayerFullyConnected(&p, NULL), p.i_desc, p.o_desc, p.w_desc, 3, 0);
            }
    char in[256], weights[256], out[256];
    for (size_t i = 0; i < COUNT(types); i++)
        for (size_t w = 0; w < COUNT(types); w++)
            for (size_t o = 0; o < 3; o++)
                for (int scaled = 0; scaled < 2; scaled++) {
                    values(types[i], in, 16);
                    values(types[w], weights, 16);
                    memset(out, 0, sizeof out);
                    BNNSLayerParametersFullyConnected p = {.i_desc = desc(VEC, types[i], 0, 4, 0, 0, 0),
                        .o_desc = desc(VEC, types[o], 0, 3, 0, 0, 0), .w_desc = desc(RM, types[w], weights, 4, 3, 0, 0)};
                    if (scaled) {
                        p.i_desc.data_scale = .5f, p.i_desc.data_bias = 1, p.w_desc.data_scale = .25f, p.w_desc.data_bias = -1;
                        p.bias = desc(VEC, F32, offsets, 3, 0, 0, 0);
                    }
                    BNNSFilter filter = BNNSFilterCreateLayerFullyConnected(&p, NULL);
                    if (!filter) continue;
                    int r = BNNSFilterApplyBatch(filter, 2, in, 4, out, 3);
                    printf("dense %s by %s to %s scaled %d %d", tn(types[i]), tn(types[w]), tn(types[o]), scaled, r);
                    show("", types[o], out, 6);
                    BNNSFilterDestroy(filter);
                }
    for (int k = 0; k < 12; k++) {
        compute_values();
        BNNSLayerParametersFullyConnected p = {.i_desc = desc(VEC, F32, 0, 5, 0, 0, 0), .o_desc = desc(VEC, F32, 0, 3, 0, 0, 0),
            .w_desc = desc(RM, F32, coefficients, 5, 3, 0, 0)};
        switch (k) {
        case 0: p.w_desc.data = NULL; break;
        case 1: p.i_desc.size[0] = 4; break;
        case 2: p.o_desc.size[0] = 4; break;
        case 3: p.w_desc.layout = LM2; break;
        case 4: p.i_desc = desc(CHW, F32, 0, 5, 1, 1, 0); break;
        case 5: p.i_desc = desc(CHW, F32, 0, 1, 1, 5, 0); break;
        case 6: p.o_desc = desc(FM1, F32, 0, 3, 0, 0, 0); break;
        case 7: p.o_desc = desc(LM3, F32, 0, 1, 1, 3, 0); break;
        case 8: p.w_desc.stride[0] = 1, p.w_desc.stride[1] = 7; break;
        case 9: p.w_desc.stride[1] = 4; break;
        case 10: p.i_desc.data_type = BOOLE; break;
        case 11: p.bias = desc(VEC, F16, offsets, 3, 0, 0, 0); break;
        }
        BNNSFilter filter = BNNSFilterCreateLayerFullyConnected(&p, NULL);
        printf("dense case %d: %s\n", k, filter ? "made" : "refused");
        if (filter) printf(" %d", BNNSFilterApply(filter, input, result));
        if (filter) show("", F32, result, 4);
        BNNSFilterDestroy(filter);
    }
    for (int k = 0; k < 6; k++) { /* what the gradients need */
        compute_values();
        BNNSLayerParametersFullyConnected p = {.i_desc = desc(VEC, F32, 0, 5, 0, 0, 0), .o_desc = desc(VEC, F32, 0, 3, 0, 0, 0),
            .w_desc = desc(RM, F32, coefficients, 5, 3, 0, 0), .activation = {.function = k == 2 ? BNNSActivationFunctionTanh : BNNSActivationFunctionIdentity}};
        BNNSFilter filter = BNNSFilterCreateLayerFullyConnected(&p, NULL);
        Desc dx = p.i_desc, dy = p.o_desc, dw = p.w_desc;
        dx.data = gradient_x, dy.data = gradient_y, dw.data = gradient_w;
        if (k == 3) dx.flags = dw.flags = BNNSNDArrayFlagBackpropAccumulate;
        if (k == 4) dx.data_type = BF16;
        if (k == 5) dy.data_type = F16;
        int r = BNNSFilterApplyBackwardBatch(filter, 1, k == 1 ? NULL : input, 5, &dx, 5, NULL, 0, k ? &dy : NULL, 3, k == 1 ? NULL : &dw, NULL);
        printf("dense gradients %d: %d", k, r);
        show("", dx.data_type, gradient_x, 5);
        show("  dw", F32, gradient_w, 15);
        BNNSFilterDestroy(filter);
    }
}

static BNNSLayerParametersConvolution plain_convolution(bool transposed) {
    BNNSLayerParametersConvolution p = {.i_desc = desc(CHW, F32, 0, 5, 4, 4, 0), .o_desc = desc(CHW, F32, 0, 3, 3, 6, 0)};
    if (transposed) p.i_desc = desc(CHW, F32, 0, 3, 3, 4, 0), p.o_desc = desc(CHW, F32, 0, 5, 4, 6, 0);
    p.w_desc = desc(OIHW, F32, coefficients, 3, 2, 4, 6);
    p.bias = desc(VEC, F32, offsets, 6, 0, 0, 0);
    return p;
}

static void test_convolution(void) {
    for (int transposed = 0; transposed < 2; transposed++)
        for (int k = 0; k < 43; k++) {
            compute_values();
            BNNSLayerParametersConvolution p = plain_convolution(transposed);
            Desc *large = transposed ? &p.o_desc : &p.i_desc, *small = transposed ? &p.i_desc : &p.o_desc;
            const BNNSFilterParameters *params = &client;
            uint32_t flags = 0;
            switch (k) {
            case 0: break;
            case 1: params = NULL; break;
            case 2: p.bias.data = NULL; break;
            case 3: p.x_stride = 2, p.y_stride = 3, large->size[0] = 7, large->size[1] = 8; break;
            case 4: p.x_dilation_stride = 2, p.y_dilation_stride = 3, large->size[0] = 7, large->size[1] = 6; break;
            case 5: p.x_padding = 1, p.y_padding = 1, large->size[0] = 3, large->size[1] = 2; break;
            case 6: p.pad[0] = 2, p.pad[1] = 1, p.pad[2] = 0, p.pad[3] = 1, large->size[0] = 2, large->size[1] = 3; break;
            case 7: p.x_padding = 1, p.pad[0] = 2, large->size[0] = 3; break;
            case 8: p.y_padding = 1, p.pad[0] = 2, large->size[0] = 3; break;
            case 9: p.groups = 2, p.w_desc.size[2] = 2; break;
            case 10: p.groups = 2, p.w_desc.size[2] = 2, params = NULL; break;
            case 11: p.groups = 3; break;
            case 12: p.i_desc.size[2] = p.o_desc.size[2] = p.w_desc.size[3] = p.groups = 6, p.w_desc.size[2] = 1; break;
            case 13: p.activation.function = BNNSActivationFunctionTanh; break;
            /* one row of output: Apple's input gradient takes softmax by rows */
            case 14: p.activation.function = BNNSActivationFunctionSoftmax, large->size[1] = 2, small->size[1] = 1; break;
            case 15: p.activation.function = BNNSActivationFunctionAbs; break;
            case 16: p.activation.function = BNNSActivationFunctionRectifiedLinear; break;
            case 17: p.w_desc.layout = BNNSDataLayoutConvolutionWeightsOIHrWr; break;
            case 18: p.w_desc.layout = BNNSDataLayoutConvolutionWeightsIOHrWr; break;
            case 19: p.w_desc.layout = BNNSDataLayoutConvolutionWeightsIOHrWr, p.w_desc.size[2] = 6, p.w_desc.size[3] = 4; break;
            case 20: p.w_desc.layout = BNNSDataLayoutConvolutionWeightsOIHW_Pack32; break;
            case 21: large->size[0]++; break;
            case 22: large->size[1]--; break;
            case 23: small->size[0]--; break;
            case 24: p.i_desc.size[2]--; break;
            case 25: p.o_desc.size[2]--; break;
            case 26: p.w_desc.stride[0] = 1, p.w_desc.stride[1] = 2; break;
            case 27: p.i_desc.layout = LM3; break;
            case 28: p.o_desc.layout = FM3; break;
            case 29: p.x_stride = 2, p.x_dilation_stride = 2, p.x_padding = 2, large->size[0] = 5; break;
            case 30: p.w_desc = desc(OIHW, F32, coefficients, 1, 1, 4, 6), large->size[0] = small->size[0], large->size[1] = small->size[1]; break;
            case 31: p.x_stride = 3, p.y_stride = 2, large->size[0] = 10, large->size[1] = 7; break;
            case 32: p.w_desc.data_type = BOOLE; break;
            case 33: p.w_desc.data_type = I64; break;
            case 34: p.i_desc.data_type = I64; break;
            case 35: p.o_desc.size[1] = 0; break;
            case 36: flags = BNNSNDArrayFlagBackpropAccumulate; break;
            case 37: p.activation.function = BNNSActivationFunctionLogSoftmax, large->size[1] = 2, small->size[1] = 1; break;
            case 38: p.activation.function = BNNSActivationFunctionClamp, p.activation.alpha = -2, p.activation.beta = 2; break;
            case 39: p.x_dilation_stride = 1, p.y_dilation_stride = 1, p.x_stride = 1; break;
            case 40: p.groups = 2, p.w_desc.size[2] = 2, p.x_stride = 2, large->size[0] = 7; break;
            case 42:
                p.activation.function = BNNSActivationFunctionSoftmax;
                large->size[0] = 3, large->size[1] = 2, small->size[0] = small->size[1] = 1;
                break;
            case 41: p.groups = 2, p.w_desc.size[2] = 2, p.w_desc.layout = BNNSDataLayoutConvolutionWeightsOIHrWr; break;
            }
            if (transposed && (k == 14 || k == 37 || k == 42)) continue;
            printf("convolution %d transposed %d\n", k, transposed);
            BNNSFilter filter = transposed ? BNNSFilterCreateLayerTransposedConvolution(&p, params) : BNNSFilterCreateLayerConvolution(&p, params);
            run_compute(filter, p.i_desc, p.o_desc, p.w_desc, p.o_desc.size[2], flags);
        }
}

static void test_convolution2(void) {
    static const char *const how[] = {"all", "no out_delta", "no in", "no in, dx only", "no out", "no out, tanh", "nothing", "dx f16",
        "dx stride", "dw accumulates", "db accumulates", "short out stride", "dx data", "dw OIHrWr"};
    for (int transposed = 0; transposed < 2; transposed++)
        for (size_t k = 0; k < COUNT(how); k++) {
            compute_values();
            BNNSLayerParametersConvolution p = plain_convolution(transposed);
            if (k == 5) p.activation.function = BNNSActivationFunctionTanh;
            BNNSFilter filter = transposed ? BNNSFilterCreateLayerTransposedConvolution(&p, &client) : BNNSFilterCreateLayerConvolution(&p, &client);
            Desc x = p.i_desc, y = p.o_desc, w = p.w_desc, b = p.bias, *dx = &x, *dy = &y, *dw = &w, *db = &b;
            size_t nx = x.size[0] * x.size[1] * x.size[2], ny = y.size[0] * y.size[1] * y.size[2], sy = ny;
            x.data = gradient_x, y.data = gradient_y, w.data = gradient_w, b.data = gradient_b;
            const void *in = input, *out = result;
            switch (k) {
            case 1: dy = NULL; break;
            case 2: in = NULL; break;
            case 3: in = NULL, dw = NULL, db = NULL; break;
            case 4: case 5: out = NULL; break;
            case 6: dx = dw = db = NULL; break;
            case 7: x.data_type = F16; break;
            case 8: x.stride[0] = 2; break;
            case 9: w.flags = BNNSNDArrayFlagBackpropAccumulate; break;
            case 10: b.flags = BNNSNDArrayFlagBackpropAccumulate; break;
            case 11: sy = ny - 1; break;
            case 12: x.data = NULL; break;
            case 13: w.layout = BNNSDataLayoutConvolutionWeightsOIHrWr; break;
            }
            int r = BNNSFilterApplyBackwardBatch(filter, 2, in, nx, dx, nx, out, sy, dy, sy, dw, db);
            printf("convolution gradients transposed %d, %s: %d", transposed, how[k], r);
            show("", F32, gradient_x, r ? 1 : 2 * nx);
            show("  dw", F32, gradient_w, r ? 1 : 40);
            show("  db", F32, gradient_b, 7);
            BNNSFilterDestroy(filter);
        }
    char in[512], weights[512], out[512];
    for (int transposed = 0; transposed < 2; transposed++)
        for (size_t i = 0; i < COUNT(types); i++)
            for (size_t w = 0; w < COUNT(types); w++)
                for (size_t o = 0; o < COUNT(types); o++)
                    for (int scaled = 0; scaled < 2; scaled++) {
                        bool plain = types[i] == I8 && types[w] == I8 && types[o] == I32;
                        bool bytes = (types[i] == I8 || types[i] == U8) && (types[w] == I8 || types[w] == U8);
                        /* Apple's makes the other integer outputs, but writes floats to them; its scaled byte outputs are noise */
                        if (o > 2 && (transposed || !bytes || (scaled && !plain) || types[o] == I64 || types[o] == U64 || types[o] == BOOLE)) continue;
                        values(types[i], in, 32);
                        values(types[w], weights, 32);
                        memset(out, 0, sizeof out);
                        BNNSLayerParametersConvolution p = {.i_desc = desc(CHW, types[i], 0, 3, 3, 1, 0),
                            .o_desc = desc(CHW, types[o], 0, 2, 2, 2, 0), .w_desc = desc(OIHW, types[w], weights, 2, 2, 1, 2)};
                        if (transposed) p.i_desc.size[0] = p.i_desc.size[1] = 2, p.o_desc.size[0] = p.o_desc.size[1] = 3;
                        if (scaled) {
                            p.i_desc.data_scale = .5f, p.i_desc.data_bias = 1, p.w_desc.data_scale = .25f, p.w_desc.data_bias = -1;
                            p.bias = desc(VEC, F32, offsets, 2, 0, 0, 0);
                        }
                        BNNSFilter filter = transposed ? BNNSFilterCreateLayerTransposedConvolution(&p, NULL) : BNNSFilterCreateLayerConvolution(&p, NULL);
                        if (!filter) continue;
                        int r = BNNSFilterApply(filter, in, out);
                        printf("convolution transposed %d %s by %s to %s scaled %d: %d", transposed, tn(types[i]), tn(types[w]), tn(types[o]), scaled, r);
                        show("", types[o], out, transposed ? 18 : 8);
                        BNNSFilterDestroy(filter);
                    }
    compute_values();
    BNNSImageStackDescriptor from = {.width = 5, .height = 4, .channels = 4, .row_stride = 5, .image_stride = 20, .data_type = F32};
    BNNSImageStackDescriptor to = {.width = 3, .height = 3, .channels = 6, .row_stride = 4, .image_stride = 13, .data_type = F32};
    for (int k = 0; k < 6; k++) {
        BNNSConvolutionLayerParameters p = {.x_stride = 1, .y_stride = 1, .k_width = 3, .k_height = 2, .in_channels = 4, .out_channels = 6,
            .weights = {.data = coefficients, .data_type = F32}, .bias = {.data = offsets, .data_type = F32}};
        if (k == 1) p.in_channels = 3;
        if (k == 2) p.k_width = 4;
        if (k == 3) p.x_stride = 0;
        if (k == 4) p.bias.data = NULL;
        if (k == 5) from.row_stride = 0, from.image_stride = 0;
        BNNSFilter filter = BNNSFilterCreateConvolutionLayer(&from, &to, &p, NULL);
        printf("older convolution %d: %s", k, filter ? "made" : "refused\n");
        if (!filter) continue;
        for (int j = 0; j < 80; j++) result[j] = 77;
        printf(" %d", BNNSFilterApply(filter, input, result));
        show("", F32, result, 80);
        BNNSFilterDestroy(filter);
    }
    for (int k = 0; k < 4; k++) {
        BNNSVectorDescriptor a = {.size = 5, .data_type = F32}, b = {.size = 3, .data_type = F32};
        BNNSFullyConnectedLayerParameters p = {.in_size = 5, .out_size = 3, .weights = {.data = coefficients, .data_type = F32},
            .bias = {.data = offsets, .data_type = F32}, .activation = {.function = BNNSActivationFunctionTanh}};
        if (k == 1) p.in_size = 4;
        if (k == 2) b.size = 4;
        if (k == 3) p.bias.data = NULL;
        BNNSFilter filter = BNNSFilterCreateFullyConnectedLayer(&a, &b, &p, NULL);
        printf("older dense %d: %s", k, filter ? "made" : "refused\n");
        if (!filter) continue;
        printf(" %d", BNNSFilterApply(filter, input, result));
        show("", F32, result, 3);
        BNNSFilterDestroy(filter);
    }
}

static void show_indices(const char *name, const size_t *p, size_t n) {
    printf("%s:", name);
    for (size_t i = 0; i < n; i++) printf(" %zu", p[i]);
    printf("\n");
}

static void test_pooling(void) {
    static size_t indices[256];
    for (uint32_t f = 0; f < 6; f++)
        for (int k = 0; k < 32; k++) {
            if (f == BNNSPoolingFunctionUnMax) continue; /* with the maxima below */
            compute_values();
            for (int i = 0; i < 256; i++) indices[i] = 777;
            BNNSLayerParametersPooling p = {.i_desc = desc(CHW, F32, 0, 5, 4, 2, 0), .o_desc = desc(CHW, F32, 0, 3, 2, 2, 0),
                .pooling_function = f, .k_width = 3, .k_height = 2, .x_stride = 1, .y_stride = 2};
            size_t nx = 40, ny = 12;
            const void *in = input;
            void *out = result;
            switch (k) {
            case 0: break;
            case 1: p.i_desc.stride[0] = 1, p.i_desc.stride[1] = 7, p.i_desc.stride[2] = 30, nx = 60; break;
            case 2: p.o_desc.stride[0] = 1, p.o_desc.stride[1] = 5, p.o_desc.stride[2] = 11, ny = 22; break;
            case 3: p.x_padding = 1, p.o_desc.size[0] = 5, ny = 20; break;
            case 4: p.pad[0] = 1, p.pad[2] = 1, p.o_desc.size[0] = 4, p.o_desc.size[1] = 3, ny = 24; break;
            case 5: p.x_dilation_stride = 2, p.o_desc.size[0] = 1, ny = 4; break;
            case 6: p.o_desc.size[0] = 4, ny = 16; break;
            case 7: p.o_desc.size[0] = 5, ny = 20; break;
            case 8: p.o_desc.size[0] = 6; break;
            case 9: p.pad[1] = 2, p.pad[3] = 1, p.o_desc.size[0] = 6, ny = 24; break;
            case 10: p.bias = desc(VEC, F32, offsets, 2, 0, 0, 0); break;
            case 11: p.activation.function = BNNSActivationFunctionTanh; break;
            case 12: p.activation.function = BNNSActivationFunctionSoftmax, p.o_desc.size[1] = 1, ny = 6; break;
            case 13: p.activation.function = BNNSActivationFunctionAbs; break;
            case 14: p.k_width = 0; break;
            case 15: p.x_stride = 0; break;
            case 16: p.o_desc.size[2] = 1; break;
            case 17: p.i_desc.layout = LM3; break;
            case 18: p.o_desc.data_type = F16; break;
            case 19: p.x_stride = 3, p.o_desc.size[0] = 2, ny = 8; break;
            case 20: p.k_width = 5, p.k_height = 4, p.o_desc.size[0] = p.o_desc.size[1] = 1, ny = 2; break;
            case 21: p.k_width = 6, p.o_desc.size[0] = 1, ny = 4; break;
            case 22: p.x_padding = 1, p.pad[0] = 2, p.o_desc.size[0] = 5, ny = 20; break;
            case 23: in = NULL; break;
            case 24: out = NULL; break;
            case 25: p.activation.function = 99; break;
            case 26: p.o_desc.size[0] = 0; break;
            case 27: ny = 11; break;
            case 28: nx = 39; break;
            case 29: p.k_width = 2, p.o_desc.size[0] = 4, ny = 16; break;
            case 30: p.y_dilation_stride = 3, p.o_desc.size[1] = 1, ny = 6; break;
            case 31: p.x_dilation_stride = 1; break;
            }
            /* Apple's crashes for NULL when not finding maxima */
            if ((k == 23 || k == 24) && f) continue;
            BNNSFilter filter = BNNSFilterCreateLayerPooling(&p, NULL);
            printf("pooling %u case %d%s\n", f, k, filter ? "" : ": refused");
            if (!filter) continue;
            int r = BNNSPoolingFilterApplyBatch(filter, 2, in, nx, out, ny, f ? NULL : indices, ny);
            printf("  apply %d", r);
            show("", F32, result, 2 * ny + 1);
            if (!f) show_indices("  indices", indices, 2 * ny + 1);
            /* Apple's gradients of windows outside the image, or averages that overhang it, or of softmax, disagree with its outputs */
            if (r || k == 9 || k == 12 || (f == BNNSPoolingFunctionAverageCountIncludePadding && (k == 4 || k == 6 || k == 7 || k == 19 || k == 21))) {
                BNNSFilterDestroy(filter);
                continue;
            }
            r = BNNSFilterApplyBatch(filter, 2, in, nx, out, ny);
            printf("  generic apply %d", r);
            show("", F32, result, 2 * ny + 1);
            Desc x = p.i_desc, y = p.o_desc, b = desc(VEC, F32, gradient_b, 2, 0, 0, 0);
            x.data = gradient_x, y.data = gradient_y, b.data = gradient_b;
            for (int with = 0; with < (f ? 1 : 2); with++) {
                x.flags = b.flags = with ? BNNSNDArrayFlagBackpropAccumulate : 0;
                r = BNNSPoolingFilterApplyBackwardBatch(filter, 2, input, nx, &x, nx, result, ny, &y, ny, &b, with ? indices : NULL, ny);
                printf("  backward %d", r);
                show("", F32, gradient_x, 2 * nx + 1);
                show("    db", F32, gradient_b, 3);
            }
            r = BNNSFilterApplyBackwardBatch(filter, 2, input, nx, NULL, nx, result, ny, &y, ny, NULL, &b);
            printf("  generic backward %d", r);
            show("", F32, gradient_b, 3);
            r = BNNSPoolingFilterApplyBackwardBatch(filter, 2, input, nx, &x, nx, result, ny, NULL, ny, &b, NULL, ny);
            printf("  backward without out_delta %d\n", r);
            BNNSFilterDestroy(filter);
            if (f) continue;
            BNNSLayerParametersPooling q = p;
            q.pooling_function = BNNSPoolingFunctionUnMax;
            q.i_desc = p.o_desc, q.o_desc = p.i_desc;
            filter = BNNSFilterCreateLayerPooling(&q, NULL);
            printf("  unpooling%s\n", filter ? "" : ": refused");
            if (!filter) continue;
            memset(input, 0, sizeof input); /* Apple's clears the gaps between rows too */
            r = BNNSPoolingFilterApplyBatch(filter, 2, result, ny, input, nx, indices, ny);
            printf("  apply %d", r);
            show("", F32, input, 2 * nx + 1);
            printf("  without indices %d\n", BNNSPoolingFilterApplyBatch(filter, 2, result, ny, input, nx, NULL, ny));
            x = q.i_desc, y = q.o_desc;
            x.data = gradient_x, y.data = gradient_y;
            r = BNNSPoolingFilterApplyBackwardBatch(filter, 2, result, ny, &x, ny, input, nx, &y, nx, &b, indices, ny);
            printf("  backward %d", r);
            show("", F32, gradient_x, 2 * ny + 1);
            show("    db", F32, gradient_b, 3);
            BNNSFilterDestroy(filter);
        }
    char from[256], to[256], marks[512];
    for (uint32_t f = 0; f < 5; f++)
        for (size_t t = 0; t < COUNT(types); t++)
            for (size_t o = 0; o < COUNT(types); o++) {
                BNNSLayerParametersPooling p = {.i_desc = desc(CHW, types[t], 0, 4, 4, 2, 0), .o_desc = desc(CHW, types[o], 0, 2, 2, 2, 0),
                    .pooling_function = f, .k_width = 2, .k_height = 2, .x_stride = 2, .y_stride = 2};
                BNNSFilter filter = BNNSFilterCreateLayerPooling(&p, NULL);
                if (!filter) continue;
                values(types[t], from, 32);
                memset(marks, 0, sizeof marks);
                memset(to, 0, sizeof to);
                printf("pooling %u %s to %s: %d", f, tn(types[t]), tn(types[o]),
                    BNNSPoolingFilterApplyBatchEx(filter, 1, from, 32, to, 8, U32, marks, 8));
                show("", types[o], to, 8);
                BNNSFilterDestroy(filter);
            }
    for (size_t t = 0; t < COUNT(types); t++) {
        compute_values();
        BNNSLayerParametersPooling p = {.i_desc = desc(CHW, F32, 0, 4, 4, 2, 0), .o_desc = desc(CHW, F32, 0, 2, 2, 2, 0),
            .k_width = 2, .k_height = 2, .x_stride = 2, .y_stride = 2};
        BNNSFilter filter = BNNSFilterCreateLayerPooling(&p, NULL);
        memset(marks, 0, sizeof marks);
        printf("pooling indices %s: %d", tn(types[t]), BNNSPoolingFilterApplyBatchEx(filter, 1, input, 32, result, 8, types[t], marks, 8));
        show("", types[t], marks, 9);
        BNNSFilterDestroy(filter);
    }
    for (int k = 0; k < 3; k++) {
        compute_values();
        BNNSImageStackDescriptor a = {.width = 5, .height = 4, .channels = 2, .row_stride = 5, .image_stride = 20, .data_type = F32};
        BNNSImageStackDescriptor b = {.width = 3, .height = 2, .channels = 2, .row_stride = 3, .image_stride = 6, .data_type = F32};
        BNNSPoolingLayerParameters p = {.x_stride = 1, .y_stride = 2, .k_width = 3, .k_height = 2, .in_channels = 2, .out_channels = 2,
            .pooling_function = BNNSPoolingFunctionAverageCountIncludePadding, .bias = {.data = k == 2 ? NULL : offsets, .data_type = F32}};
        if (k == 1) p.in_channels = 3;
        BNNSFilter filter = BNNSFilterCreatePoolingLayer(&a, &b, &p, NULL);
        printf("older pooling %d: %s", k, filter ? "made" : "refused\n");
        if (!filter) continue;
        printf(" %d", BNNSFilterApply(filter, input, result));
        show("", F32, result, 13);
        BNNSFilterDestroy(filter);
    }
}

static void test_normalization(void) {
    static float scale[256], offset[256], mean[16], variance[16];
    for (uint32_t type = 1; type < 7; type++)
        for (int k = 0; k < 34; k++) {
            compute_values();
            for (int i = 0; i < 256; i++) scale[i] = (float)(i % 5) * .5f - .75f, offset[i] = (float)(i % 3) - .5f;
            for (int i = 0; i < 16; i++) mean[i] = (float)i * .1f, variance[i] = 1 + (float)i * .25f;
            BNNSLayerParametersNormalization p = {.i_desc = desc(CHW, F32, 0, 3, 2, 4, 0), .o_desc = desc(CHW, F32, 0, 3, 2, 4, 0),
                .beta_desc = desc(VEC, F32, offset, 4, 0, 0, 0), .gamma_desc = desc(VEC, F32, scale, 4, 0, 0, 0),
                .moving_mean_desc = desc(VEC, F32, mean, 4, 0, 0, 0), .moving_variance_desc = desc(VEC, F32, variance, 4, 0, 0, 0),
                .momentum = .9f, .epsilon = .01f, .num_groups = 2, .normalization_axis = 0};
            if (type == BNNSLayerNorm) p.beta_desc = desc(CHW, F32, offset, 3, 2, 4, 0), p.gamma_desc = desc(CHW, F32, scale, 3, 2, 4, 0);
            Desc *beta = &p.beta_desc, *gamma = &p.gamma_desc;
            const BNNSFilterParameters *params = NULL;
            size_t n = 24, sx = 24, sy = 24, batch = 2;
            switch (k) {
            case 0: break;
            case 1: beta->data = NULL; break;
            case 2: gamma->data = NULL; break;
            case 3: beta->data = gamma->data = NULL; break;
            case 4: p.moving_mean_desc.data = NULL; break;
            case 5: p.moving_variance_desc.data = NULL; break;
            case 6: p.moving_mean_desc.data = p.moving_variance_desc.data = NULL; break;
            case 7: p.activation.function = BNNSActivationFunctionTanh; break;
            case 8: p.activation.function = BNNSActivationFunctionSoftmax; break;
            case 9: p.activation.function = BNNSActivationFunctionAbs; break;
            case 10: params = &client; break;
            case 11: p.normalization_axis = 1, beta->size[2] = gamma->size[2] = type == BNNSLayerNorm; break;
            case 12: p.normalization_axis = 2, beta->size[2] = gamma->size[2] = type == BNNSLayerNorm;
                if (type == BNNSLayerNorm) beta->size[1] = gamma->size[1] = 1; break;
            case 13: p.normalization_axis = 1, *beta = desc(LM2, F32, offset, 3, 2, 0, 0), *gamma = desc(LM2, F32, scale, 3, 2, 0, 0); break;
            case 14: p.normalization_axis = 2, *beta = desc(VEC, F32, offset, 3, 0, 0, 0), *gamma = desc(VEC, F32, scale, 3, 0, 0, 0); break;
            case 15: p.normalization_axis = 3; break;
            case 16: p.num_groups = 1; break;
            case 17: p.num_groups = 4; break;
            case 18: p.num_groups = 3; break;
            case 19: p.num_groups = 0; break;
            case 20: p.momentum = 1.5f; break;
            case 21: p.epsilon = 0; break;
            case 22: p.i_desc.stride[0] = 1, p.i_desc.stride[1] = 4, p.i_desc.stride[2] = 9, sx = 40; break;
            case 23: p.i_desc.stride[0] = 2; break;
            case 24: p.i_desc = desc(VEC, F32, 0, 4, 0, 0, 0), p.o_desc = p.i_desc, n = sx = sy = 4;
                if (type == BNNSLayerNorm) *beta = desc(VEC, F32, offset, 4, 0, 0, 0), *gamma = desc(VEC, F32, scale, 4, 0, 0, 0); break;
            case 25: p.o_desc.size[0] = 4; break;
            case 26: beta->size[0]--; break;
            case 27: p.moving_mean_desc.data_type = F16; break;
            /* (Apple's takes integer types and other layouts, and writes nonsense) */
            case 28: p.normalization_axis = 1; break;
            case 29: p.momentum = 0; break;
            case 30: batch = 1; break;
            case 31: batch = 3; break;
            case 32: sx = 0; break;
            case 33: p.i_desc.stride[0] = 1, p.i_desc.stride[1] = 4, p.i_desc.stride[2] = 9, p.o_desc.stride[0] = 1, p.o_desc.stride[1] = 5, p.o_desc.stride[2] = 10, sx = 40, sy = 41; break;
            }
            BNNSFilter filter = BNNSFilterCreateLayerNormalization((BNNSFilterType)type, &p, params);
            printf("normalization %u case %d%s\n", type, k, filter ? "" : ": refused");
            if (!filter) continue;
            Desc x = p.i_desc, y = p.o_desc, db = *beta, dg = *gamma;
            x.data = gradient_x, y.data = gradient_y, db.data = gradient_b, dg.data = gradient_w;
            int r = BNNSNormalizationFilterApplyBatch(filter, batch, input, sx, result, sy, false);
            printf("  infer %d", r);
            show("", F32, result, batch * sy + 1);
            printf("  backward before training %d\n",
                BNNSNormalizationFilterApplyBackwardBatch(filter, batch, &x, sx, result, sy, &y, sy, beta->data ? &db : NULL, gamma->data ? &dg : NULL));
            r = BNNSNormalizationFilterApplyBatch(filter, batch, input, sx, result, sy, true);
            printf("  train %d", r);
            show("", F32, result, batch * sy + 1);
            show("    mean", F32, mean, 5);
            show("    variance", F32, variance, 5);
            if (k == 24 && type == BNNSGroupNorm) { /* the gradient of two values is all rounding */
                BNNSFilterDestroy(filter);
                continue;
            }
            memset(gradient_x, 0, sizeof gradient_x);
            r = BNNSNormalizationFilterApplyBackwardBatch(filter, batch, &x, sx, result, sy, &y, sy, beta->data ? &db : NULL, gamma->data ? &dg : NULL);
            printf("  backward %d", r);
            show("", F32, gradient_x, batch * sx + 1);
            show("    beta", F32, gradient_b, 24);
            show("    gamma", F32, gradient_w, 24);
            printf("  generic %d\n", BNNSFilterApplyBatch(filter, batch, input, sx, result, sy));
            BNNSFilterDestroy(filter);
        }
    static const char *const how[] = {"again", "no in", "no beta", "no gamma", "no out_delta", "no out", "accumulate in",
        "accumulate beta", "batch 0", "batch 3", "batch 1", "f16 in", "bf16 all"};
    for (uint32_t type = 2; type < 6; type++) {
        compute_values();
        BNNSLayerParametersNormalization p = {.i_desc = desc(CHW, F32, 0, 3, 2, 4, 0), .o_desc = desc(CHW, F32, 0, 3, 2, 4, 0),
            .beta_desc = desc(VEC, F32, offset, 4, 0, 0, 0), .gamma_desc = desc(VEC, F32, scale, 4, 0, 0, 0),
            .momentum = .9f, .epsilon = .01f, .num_groups = 2, .activation = {.function = BNNSActivationFunctionTanh}};
        if (type == BNNSLayerNorm) p.beta_desc = desc(CHW, F32, offset, 3, 2, 4, 0), p.gamma_desc = desc(CHW, F32, scale, 3, 2, 4, 0);
        BNNSFilter filter = BNNSFilterCreateLayerNormalization((BNNSFilterType)type, &p, NULL);
        BNNSNormalizationFilterApplyBatch(filter, 2, input, 24, result, 24, true);
        for (size_t k = 0; k < COUNT(how); k++) {
            if (k == 4 || k == 9 || k == 10) continue; /* Apple's crashes, or takes the wrong number of inputs */
            compute_values();
            BNNSNormalizationFilterApplyBatch(filter, 2, input, 24, result, 24, true);
            Desc x = p.i_desc, y = p.o_desc, b = p.beta_desc, g = p.gamma_desc;
            x.data = gradient_x, y.data = gradient_y, b.data = gradient_b, g.data = gradient_w;
            memset(gradient_b, 0, sizeof gradient_b);
            memset(gradient_w, 0, sizeof gradient_w);
            if (k == 6) x.flags = BNNSNDArrayFlagBackpropAccumulate;
            if (k == 7) b.flags = BNNSNDArrayFlagBackpropAccumulate;
            if (k == 11) x.data_type = F16;
            if (k == 12) x.data_type = b.data_type = g.data_type = BF16;
            int r = BNNSNormalizationFilterApplyBackwardBatch(filter, k == 8 ? 0 : k == 9 ? 3 : k == 10 ? 1 : 2, k == 1 ? NULL : &x, 24,
                k == 5 ? NULL : result, 24, k == 4 ? NULL : &y, 24, k == 2 ? NULL : &b, k == 3 ? NULL : &g);
            printf("normalization %u gradients, %s: %d", type, how[k], r);
            show("", x.data_type, gradient_x, 24);
            show("  beta", b.data_type, gradient_b, 5);
            show("  gamma", g.data_type, gradient_w, 5);
        }
        BNNSFilterDestroy(filter);
        for (size_t i = 0; i < 3; i++)
            for (size_t o = 0; o < 3; o++)
                for (size_t g = 0; g < 3; g++) {
                    char from[256], to[256], b[256];
                    values(types[i], from, 24), values(types[g], b, 24);
                    memset(to, 0, sizeof to);
                    p.i_desc.data_type = types[i], p.o_desc.data_type = types[o], p.beta_desc.data_type = p.gamma_desc.data_type = types[g];
                    p.beta_desc.data = p.gamma_desc.data = b;
                    filter = BNNSFilterCreateLayerNormalization((BNNSFilterType)type, &p, NULL);
                    if (!filter) continue;
                    printf("normalization %u %s to %s by %s: %d", type, tn(types[i]), tn(types[o]), tn(types[g]),
                        BNNSNormalizationFilterApplyBatch(filter, 1, from, 24, to, 24, true));
                    show("", types[o], to, 24);
                    BNNSFilterDestroy(filter);
                }
    }
}

/* Layers that move elements */

static void show_layer(const char *name, BNNSFilter filter, Desc in, Desc out, size_t nx, size_t ny) {
    printf("%s%s\n", name, filter ? "" : ": refused");
    if (!filter) return;
    printf("  apply %d", BNNSFilterApplyBatch(filter, 2, input, nx, result, ny));
    show(" y", F32, result, 2 * ny + 1);
    in.data = gradient_x, out.data = gradient_y;
    for (uint32_t flags = 0; flags < 2; flags++) {
        in.flags = flags;
        printf("  backward %d", BNNSFilterApplyBackwardBatch(filter, 2, input, nx, &in, nx, result, ny, &out, ny, NULL, NULL));
        show(" dx", F32, gradient_x, 2 * nx + 1);
    }
    BNNSFilterDestroy(filter);
}

static const BNNSDataType all_types[] = {F32, F16, BF16, I8, U8, I16, U16, I32, U32, I64, U64, BOOLE};

static void test_padding(void) {
    static const size_t sizes[][4] = {{1, 2, 0, 0}, {2, 2, 1, 0}, {3, 0, 0, 1}, {0, 0, 0, 0}, {4, 0, 0, 0}, {2, 1, 2, 2}, {1, 1, 1, 1}, {0, 2, 1, 1}};
    for (uint32_t mode = 0; mode < 4; mode++)
        for (size_t k = 0; k < COUNT(sizes); k++) {
            const size_t *s = sizes[k];
            float value = -9;
            compute_values();
            BNNSLayerParametersPadding p = {.i_desc = desc(CHW, F32, 0, 3, 2, 2, 0), .padding_mode = mode,
                .o_desc = desc(CHW, F32, 0, 3 + s[0] + s[1] + (k == 6), 2 + s[2] + s[3], 2, 0),
                .padding_size = {{s[0], s[1]}, {s[2], s[3]}}};
            memcpy(&p.padding_value, &value, 4);
            char name[64];
            snprintf(name, sizeof name, "padding mode %u case %zu", mode, k);
            show_layer(name, BNNSFilterCreateLayerPadding(&p, NULL), p.i_desc, p.o_desc, 12, p.o_desc.size[0] * p.o_desc.size[1] * 2);
        }
    static const uint32_t layouts[] = {VEC, RM, CM, 0x18000, FM1, LM2, FM2, CHW, LM3, FM3, LM4, FM4, 0x58000};
    for (size_t i = 0; i < COUNT(layouts); i++)
        for (size_t o = 0; o < COUNT(layouts); o++) {
            BNNSLayerParametersPadding p = {.i_desc = desc(layouts[i], F32, 0, 3, 3, 2, 2), .o_desc = desc(layouts[o], F32, 0, 4, 3, 2, 2),
                .padding_size = {{1, 0}}};
            if (layouts[o] == RM && layouts[i] != RM) continue; /* macOS's leaves gaps */
            p.i_desc.size[4] = p.o_desc.size[4] = 1;
            BNNSFilter filter = BNNSFilterCreateLayerPadding(&p, NULL);
            compute_values();
            printf("%x to %x %s\n", layouts[i], layouts[o], filter ? "ok" : "refused");
            if (filter) showr(" apply", BNNSFilterApply(filter, input, result), F32, result, 49);
            BNNSFilterDestroy(filter);
        }
    for (size_t i = 0; i < 9; i++)
        for (size_t o = 0; o < COUNT(all_types); o++) {
            BNNSDataType t = all_types[i];
            char in[256], out[256] = {0};
            uint64_t bits = 0;
            set(t, &bits, 0, 3);
            values(t, in, 8);
            BNNSLayerParametersPadding p = {.i_desc = desc(VEC, t, 0, 3, 0, 0, 0), .o_desc = desc(VEC, all_types[o], 0, 5, 0, 0, 0),
                .padding_size = {{1, 1}}, .padding_value = (uint32_t)bits};
            BNNSFilter filter = BNNSFilterCreateLayerPadding(&p, NULL);
            printf("padding type %zu to %zu %s", i, o, filter ? "" : "refused\n");
            if (filter) showr("", BNNSFilterApply(filter, in, out), t, out, 6);
            BNNSFilterDestroy(filter);
        }
}

static void test_permute(void) {
    static const size_t orders[][3] = {{0, 1, 2}, {2, 1, 0}, {1, 2, 0}, {2, 0, 1}, {1, 0, 2}, {0, 1, 3}};
    static const uint32_t layouts[] = {CHW, LM3, FM3};
    for (size_t k = 0; k < COUNT(orders); k++)
        for (size_t l = 0; l < 9; l++) {
            size_t n[4] = {2, 3, 4, 1};
            compute_values();
            BNNSLayerParametersPermute p = {.i_desc = desc(layouts[l / 3], F32, 0, 2, 3, 4, 0),
                .o_desc = desc(layouts[l % 3], F32, 0, n[orders[k][0]], n[orders[k][1]], n[orders[k][2]], 0)};
            memcpy(p.permutation, orders[k], sizeof orders[k]);
            char name[64];
            snprintf(name, sizeof name, "permute %zu layouts %zu", k, l);
            show_layer(name, BNNSFilterCreateLayerPermute(&p, NULL), p.i_desc, p.o_desc, 24, 24);
            BNNSFilter filter = BNNSFilterCreateLayerPermute(&p, NULL);
            if (!filter) continue;
            Desc dx = p.i_desc, dy = p.o_desc;
            dx.data = gradient_x, dy.data = gradient_y;
            showr("  permute's own", BNNSPermuteFilterApplyBackwardBatch(filter, 2, &dx, 24, &dy, 24), F32, gradient_x, 49);
            dx.data = gradient_y;
            printf("  in place %d\n", BNNSPermuteFilterApplyBackwardBatch(filter, 2, &dx, 24, &dy, 24));
            BNNSFilterDestroy(filter);
        }
    for (size_t i = 0; i < COUNT(all_types); i++)
        for (size_t o = 0; o < COUNT(all_types); o++) {
            char in[256], out[256] = {0};
            values(all_types[i], in, 8);
            BNNSLayerParametersPermute p = {.i_desc = desc(RM, all_types[i], 0, 3, 2, 0, 0), .o_desc = desc(RM, all_types[o], 0, 2, 3, 0, 0),
                .permutation = {1, 0}};
            BNNSFilter filter = BNNSFilterCreateLayerPermute(&p, NULL);
            printf("permute type %zu to %zu %s", i, o, filter ? "" : "refused\n");
            if (filter) showr("", BNNSFilterApply(filter, in, out), all_types[o], out, 7);
            BNNSFilterDestroy(filter);
        }
}

static void test_embedding(void) {
    static float dictionary[64];
    /* (macOS's aborts for a dictionary of one axis and for types it can't convert) */
    for (int k = 0; k < 17; k++) {
        int32_t in[8] = {0, 3, 3, 1, 2, 0, 4, 3};
        compute_values();
        for (int i = 0; i < 64; i++) dictionary[i] = (float)i + 1;
        BNNSLayerParametersEmbedding p = {.i_desc = desc(VEC, I32, 0, 4, 0, 0, 0), .dictionary = desc(LM2, F32, dictionary, 3, 5, 0, 0),
            .o_desc = desc(LM2, F32, 0, 3, 4, 0, 0), .padding_idx = 99};
        switch (k) {
        case 1: p.padding_idx = 3; break;
        case 2: p.max_norm = 10; break;
        case 3: p.max_norm = 10, p.norm_type = 1; break;
        case 4: p.max_norm = 10, p.norm_type = 3; break;
        case 5: p.max_norm = 10, p.norm_type = INFINITY; break;
        case 6: p.flags = BNNSEmbeddingFlagScaleGradientByFrequency; break;
        case 7: in[1] = 7; break;
        case 8: in[1] = -1; break;
        case 9: p.dictionary.layout = FM2; break;
        case 10: p.i_desc = desc(LM2, I32, 0, 2, 2, 0, 0), p.o_desc = desc(LM3, F32, 0, 3, 2, 2, 0); break;
        case 11: p.dictionary.layout = CM; break;
        case 12: p.dictionary.layout = RM; break;
        case 13: p.dictionary = desc(LM3, F32, dictionary, 3, 1, 5, 0), p.o_desc = desc(LM3, F32, 0, 3, 1, 4, 0); break;
        case 14: p.o_desc.size[0] = 4; break;
        case 15: p.o_desc.layout = FM2; break;
        case 16: p.i_desc.data_type = F32; break;
        }
        BNNSFilter filter = BNNSFilterCreateLayerEmbedding(&p, NULL);
        printf("embedding case %d%s\n", k, filter ? "" : ": refused");
        if (!filter) continue;
        printf("  apply %d", BNNSFilterApplyBatch(filter, 2, in, 4, result, 12));
        show(" y", F32, result, 25);
        show("  dictionary", F32, dictionary, 16);
        Desc dw = p.dictionary, dy = p.o_desc;
        dw.data = gradient_w, dy.data = gradient_y;
        for (uint32_t flags = 0; flags < 2; flags++) {
            dw.flags = flags;
            printf("  backward %d", BNNSFilterApplyBackwardBatch(filter, 2, in, 4, NULL, 0, result, 12, &dy, 12, &dw, NULL));
            show(" dw", F32, gradient_w, 16);
        }
        BNNSFilterDestroy(filter);
    }
    for (size_t i = 3; i < 11; i++)
        for (size_t t = 0; t < COUNT(all_types); t++) {
            char in[64], table[256], out[256] = {0};
            for (size_t k = 0; k < 4; k++) set(all_types[i], in, k, (double)((k * 3) % 5));
            values(all_types[t], table, 16);
            BNNSLayerParametersEmbedding p = {.i_desc = desc(VEC, all_types[i], 0, 4, 0, 0, 0), .padding_idx = 99,
                .dictionary = desc(LM2, all_types[t], table, 3, 5, 0, 0), .o_desc = desc(LM2, all_types[t], 0, 3, 4, 0, 0)};
            BNNSFilter filter = BNNSFilterCreateLayerEmbedding(&p, NULL);
            printf("embedding type %zu of %zu %s", i, t, filter ? "" : "refused\n");
            if (filter) showr("", BNNSFilterApply(filter, in, out), all_types[t], out, 13);
            BNNSFilterDestroy(filter);
        }
}

/* The elements are random, so what is compared is the share kept, the scale and what goes together. */
static void test_dropout(void) {
    static float ones[24000], y[24000], dx[24000];
    for (int i = 0; i < 24000; i++) ones[i] = 1;
    for (int c = 0; c < 16; c++)
        for (int r = 0; r < 4; r++) {
            float rate = (float[]){0, .25f, .5f, 1}[r];
            BNNSLayerParametersDropout p = {.i_desc = desc(CHW, F32, 0, 20, 30, 20, 0), .o_desc = desc(CHW, F32, 0, 20, 30, 20, 0),
                .rate = rate, .seed = 5, .control = (uint8_t)c};
            BNNSFilter filter = BNNSFilterCreateLayerDropout(&p, NULL);
            int result = BNNSFilterApplyBatch(filter, 2, ones, 12000, y, 12000);
            Desc x = p.i_desc, o = p.o_desc;
            x.data = dx, o.data = ones;
            int back = BNNSFilterApplyBackwardBatch(filter, 2, ones, 12000, &x, 12000, y, 12000, &o, 12000, NULL, NULL);
            size_t kept = 0, other = 0, along[4] = {0};
            for (size_t i = 0; i < 24000; i++) {
                kept += y[i] != 0;
                other += y[i] != 0 && fabsf(y[i] * (1 - rate) - 1) > 1e-6f;
                along[0] += i % 20 && y[i] != y[i - 1];
                along[1] += i / 20 % 30 && y[i] != y[i - 20];
                along[2] += i / 600 % 20 && y[i] != y[i - 600];
                along[3] += i >= 12000 && y[i] != y[i - 12000];
            }
            bool share = c & 7 ? true : fabs((double)kept / 24000 - (1 - rate)) < .02;
            printf("dropout %d rate %g: %d, %d, share %s, others %zu, varies %d %d %d %d, same mask %d\n", c, rate, result, back,
                share ? "right" : "wrong", other, !!along[0], !!along[1], !!along[2], c & 7 ? 0 : !!along[3], !memcmp(dx, y, sizeof y));
            BNNSFilterDestroy(filter);
        }
    for (size_t i = 0; i < COUNT(all_types); i++)
        for (size_t o = 0; o < COUNT(all_types); o++) {
            BNNSLayerParametersDropout p = {.i_desc = desc(VEC, all_types[i], 0, 4, 0, 0, 0), .o_desc = desc(VEC, all_types[o], 0, 4, 0, 0, 0), .rate = .5f};
            BNNSFilter filter = BNNSFilterCreateLayerDropout(&p, NULL);
            if (filter) printf("dropout type %zu to %zu\n", i, o);
            BNNSFilterDestroy(filter);
        }
    for (int k = 0; k < 3; k++) {
        BNNSLayerParametersDropout p = {.i_desc = desc(VEC, F32, 0, 4, 0, 0, 0), .o_desc = desc(VEC, F32, 0, 4 + (k == 2), 0, 0, 0),
            .rate = (float[]){-.1f, 1.1f, .5f}[k]};
        printf("dropout bad %d %s\n", k, BNNSFilterCreateLayerDropout(&p, NULL) ? "ok" : "refused");
    }
}

static void test_resize(void) {
    static const size_t sizes[][2] = {{4, 8}, {4, 12}, {8, 4}, {12, 4}, {4, 6}, {4, 5}, {4, 7}, {5, 3}, {7, 4}, {4, 3}, {1, 4}, {4, 1}, {6, 2}, {4, 4}, {2, 6}};
    for (uint32_t method = 0; method < 3; method++)
        for (int corners = 0; corners < 2; corners++) {
            char name[64];
            for (size_t k = 0; k < COUNT(sizes); k++) {
                if (method == 1 && corners && sizes[k][1] == 1) continue; /* not a number in macOS */
                compute_values();
                BNNSLayerParametersResize p = {.method = method, .align_corners = corners,
                    .i_desc = desc(VEC, F32, 0, sizes[k][0], 0, 0, 0), .o_desc = desc(VEC, F32, 0, sizes[k][1], 0, 0, 0)};
                snprintf(name, sizeof name, "resize method %u corners %d case %zu", method, corners, k);
                show_layer(name, BNNSFilterCreateLayerResize(&p, NULL), p.i_desc, p.o_desc, sizes[k][0], sizes[k][1]);
            }
            static const uint32_t layouts[] = {LM2, FM2, CM, RM, CHW, LM3, LM4, FM4};
            for (size_t k = 0; k < COUNT(layouts); k++) {
                compute_values();
                BNNSLayerParametersResize p = {.method = method, .align_corners = corners,
                    .i_desc = desc(layouts[k], F32, 0, 3, 2, 2, 2), .o_desc = desc(layouts[k], F32, 0, 5, 4, 2, 2)};
                size_t rest = k < 4 ? 1 : k < 6 ? 2 : 4;
                snprintf(name, sizeof name, "resize method %u corners %d layout %x", method, corners, layouts[k]);
                show_layer(name, BNNSFilterCreateLayerResize(&p, NULL), p.i_desc, p.o_desc, 6 * rest, 20 * rest);
            }
        }
    for (size_t i = 0; i < COUNT(all_types); i++)
        for (size_t o = 0; o < COUNT(all_types); o++) {
            BNNSLayerParametersResize p = {.i_desc = desc(VEC, all_types[i], 0, 4, 0, 0, 0), .o_desc = desc(VEC, all_types[o], 0, 8, 0, 0, 0)};
            BNNSFilter filter = BNNSFilterCreateLayerResize(&p, NULL);
            char in[64], out[128];
            values(all_types[i], in, 4);
            if (filter) printf("resize type %zu to %zu", i, o), showr("", BNNSFilterApply(filter, in, out), all_types[o], out, 8);
            BNNSFilterDestroy(filter);
        }
}

static void test_cropresize(void) {
    static const float boxes[][8] = {{1, 2, 4, 6, 0, 0, 3, 3}, {.5f, 1, 3, 7, 1, 1, 7, 8}, {-1, -2, 9, 10, -.5f, 6.5f, 6.5f, 7.5f}, {4, 6, 1, 2, 2, 2, 2, 2}};
    for (uint32_t sampling = 0; sampling < 6; sampling++) {
        if (sampling == BNNSLinearSamplingUnalignCorners) continue; /* macOS's ignores the box */
        for (uint32_t box = 0; box < 4; box++)
            for (size_t k = 0; k < COUNT(boxes); k++)
                for (int variant = 0; variant < 5; variant++) {
                    if (!sampling && box == 3 && k == 1 && variant == 2) continue; /* rounding decides what is inside */
                    compute_values();
                    float roi[10];
                    memcpy(roi, boxes[k], sizeof boxes[k]);
                    BNNSLayerParametersCropResize p = {.normalized_coordinates = variant == 1, .spatial_scale = variant == 2 ? .5f : 1,
                        .extrapolation_value = -5, .sampling_mode = sampling, .box_coordinate_mode = box, .method = BNNSInterpolationMethodLinear};
                    if (variant == 1) for (int i = 0; i < 8; i++) roi[i] /= 8;
                    size_t width = variant == 3 ? 1 : 4, batch = 2;
                    Desc in = desc(LM4, F32, input, 8, 7, 2, 2), r = desc(LM2, F32, roi, 4, 2, 0, 0);
                    if (variant == 4) {
                        memcpy(roi + 1, boxes[k], 16), memcpy(roi + 6, boxes[k] + 4, 16);
                        roi[0] = 1, roi[5] = 0, r.size[0] = 5, batch = 1;
                    }
                    Desc out = desc(0x58000, F32, result, width, 3, 2, batch);
                    out.size[4] = 2;
                    printf("crop sampling %u box %u case %zu %d: %d", sampling, box, k, variant, BNNSCropResize(&p, &in, &r, &out, NULL));
                    show("", F32, result, width * 3 * 2 * batch * 2 + 1);
                    if (sampling == 5) continue;
                    in.data = gradient_x, out.data = gradient_y;
                    printf("  back %d", BNNSCropResizeBackward(&p, &in, &r, &out, NULL));
                    show("", F32, gradient_x, 225);
                }
    }
}

/* Losses */

static float labels[256], weights[256];

static void loss_values(void) {
    compute_values();
    for (int i = 0; i < 256; i++) {
        input[i] = (float)(i * 7 % 11) * .08f + .05f;
        labels[i] = i % 3 == 0;
        weights[i] = (float)(i % 4) * .5f;
        gradient_y[i] = (float)(i % 7) - 2;
    }
}

static void run_loss(const char *name, const void *params, Desc in, Desc out, size_t batch, size_t stride, size_t weigh, uint32_t flags) {
    BNNSFilter filter = BNNSFilterCreateLayerLoss(params, NULL);
    printf("%s%s\n", name, filter ? "" : ": refused");
    if (!filter) return;
    size_t n = batch * stride;
    in.data = gradient_x, in.flags = flags, out.data = gradient_y;
    printf("  loss %d", BNNSLossFilterApplyBatch(filter, batch, input, stride, labels, stride, weigh ? weights : NULL, weigh, result, &in, stride));
    show("", F32, result, n + 1);
    show("    dx", F32, gradient_x, n + 1);
    printf("  backward %d", BNNSLossFilterApplyBackwardBatch(filter, batch, input, stride, &in, stride, labels, stride,
        weigh ? weights : NULL, weigh, &out, out.size[0] > 1 ? out.size[0] / batch : 0));
    show("", F32, gradient_x, n + 1);
    BNNSFilterDestroy(filter);
}

static void test_loss(void) {
    static const size_t weigh[] = {0, 1, 2, 6, 3, 12};
    char name[96];
    for (uint32_t f = 0; f < 12; f++) {
        if (f == BNNSLossFunctionYolo) continue;
        for (uint32_t reduction = 0; reduction < 5; reduction++) {
            for (size_t w = 0; w < COUNT(weigh); w++)
                for (int smooth = 0; smooth < 2; smooth++) {
                    if (smooth && f != 1 && f != 2 && f != 4) continue;
                    loss_values();
                    BNNSLayerParametersLossHuber p = {.function = f, .reduction = reduction, .i_desc = desc(VEC, F32, 0, 3, 0, 0, 0),
                        .o_desc = desc(VEC, F32, 0, reduction ? 1 : f == 1 ? 2 : 6, 0, 0, 0), .huber_delta = f == 4 ? 1 - .7f * (float)smooth : .1f * (float)smooth};
                    snprintf(name, sizeof name, "loss %u reduction %u weights %zu smooth %d", f, reduction, weigh[w], smooth);
                    run_loss(name, &p, p.i_desc, p.o_desc, 2, 3, weigh[w], 0);
                }
            for (int k = 0; k < 6; k++) {
                loss_values();
                BNNSLayerParametersLossHuber p = {.function = f, .reduction = reduction, .i_desc = desc(VEC, F32, 0, 3, 0, 0, 0),
                    .o_desc = desc(VEC, F32, 0, reduction ? 1 : f == 1 ? 2 : 6, 0, 0, 0), .huber_delta = f == 4};
                snprintf(name, sizeof name, "loss %u reduction %u case %d", f, reduction, k);
                if (k == 0) weights[0] = 3, run_loss(name, &p, p.i_desc, p.o_desc, 2, 3, 1, 0);
                if (k == 1) run_loss(name, &p, p.i_desc, p.o_desc, 2, 4, 0, 1);
                if (k == 2) run_loss(name, &p, p.i_desc, p.o_desc, 2, 2, 0, 0);
                if (k == 3) p.i_desc.stride[0] = 2, run_loss(name, &p, p.i_desc, p.o_desc, 1, 6, 0, 0);
                if (k == 4) p.o_desc.size[0] = 7, run_loss(name, &p, p.i_desc, p.o_desc, 1, 3, 0, 0);
                if (k == 5) p.i_desc.data_type = p.o_desc.data_type = F16, run_loss(name, &p, p.i_desc, p.o_desc, 1, 3, 0, 0);
            }
            for (size_t w = 0; w < 4; w++) {
                size_t given = (size_t[]){0, 1, 2, 24}[w];
                loss_values();
                BNNSLayerParametersLossHuber p = {.function = f, .reduction = reduction, .i_desc = desc(CHW, F32, 0, 3, 2, 2, 0),
                    .o_desc = desc(VEC, F32, 0, reduction ? 1 : 24, 0, 0, 0), .huber_delta = f == 4};
                snprintf(name, sizeof name, "loss %u reduction %u of images, weights %zu", f, reduction, given);
                run_loss(name, &p, p.i_desc, p.o_desc, 2, 12, given, 0);
                p.i_desc = desc(LM4, F32, 0, 2, 1, 3, 2);
                snprintf(name, sizeof name, "loss %u reduction %u of four axes, weights %zu", f, reduction, given);
                run_loss(name, &p, p.i_desc, p.o_desc, 2, 12, given, 0);
            }
        }
    }
}

static void test_yolo(void) {
    for (int k = 0; k < 26; k++) {
        size_t batch = 1, anchors = 3;
        BNNSLayerParametersLossYolo p = {.function = BNNSLossFunctionYolo, .reduction = BNNSLossReductionSum, .number_of_grid_columns = 1,
            .number_of_grid_rows = 1, .number_of_anchor_boxes = 3, .anchor_box_size = 8, .scale_xy = 1, .scale_wh = 2, .scale_object = 3,
            .scale_no_object = .5f, .scale_classification = .25f, .object_minimum_iou = .5f, .no_object_maximum_iou = .4f};
        float shapes[] = {.5f, .4f, .3f, .3f, 1, .2f};
        p.anchors_data = shapes;
        compute_values();
        for (int i = 0; i < 256; i++) input[i] *= .4f, gradient_y[i] = 2, labels[i] = 0;
        for (int i = 0; i < 32; i++) {
            float *l = labels + 8 * i;
            l[0] = l[1] = .5f, l[2] = .4f, l[3] = .3f, l[4] = 1, l[5 + i % 3] = 1;
        }
        switch (k) {
        case 1: p.scale_xy = 0; break;
        case 2: p.scale_wh = 0; break;
        case 3: p.scale_object = 0; break;
        case 4: p.scale_no_object = 0; break;
        case 5: p.scale_classification = 0; break;
        case 6: p.rescore = true; break;
        case 7: p.object_minimum_iou = 0; break;
        case 8: p.no_object_maximum_iou = .9f; break;
        case 9: p.no_object_maximum_iou = 0, p.object_minimum_iou = .9f; break;
        case 10: p.huber_delta = .1f; break;
        case 11: labels[4] = 0; break;
        case 12: labels[12] = labels[20] = 0; break;
        case 13: batch = 2; break;
        case 14: batch = 2, labels[28] = 0; break;
        case 15: p.number_of_grid_columns = 2; break;
        case 16: p.number_of_grid_columns = 2, p.number_of_grid_rows = 3, labels[4] = labels[28] = labels[76] = 0; break;
        case 17: labels[2] = 0; break;
        case 18: for (int i = 0; i < 6; i++) shapes[i] = 1; break;
        case 19: p.anchor_box_size = 5; break;
        case 20: p.anchors_data = NULL; break;
        case 21: p.object_minimum_iou = -1; break;
        case 22: p.rescore = true, p.no_object_maximum_iou = .9f; break;
        case 23: labels[3] = 0; break;
        case 24: labels[2] = 0, p.scale_xy = p.scale_object = p.scale_classification = 0; break;
        case 25: labels[2] = labels[3] = 0; break;
        }
        size_t n = p.number_of_grid_columns * p.number_of_grid_rows * anchors * p.anchor_box_size;
        p.i_desc = desc(VEC, F32, 0, n, 0, 0, 0), p.o_desc = desc(VEC, F32, 0, 1, 0, 0, 0);
        char name[32];
        snprintf(name, sizeof name, "yolo %d", k);
        run_loss(name, &p, p.i_desc, p.o_desc, batch, n, 0, 0);
    }
}

/* Optimizers */

static void run_optimizer(const char *name, uint32_t function, const void *fields, int each, int k) {
    static float w[2][16], g[2][16], a[6][16];
    static Desc dw[2], dg[2], da[6];
    Desc *pw[2], *pa[6];
    const Desc *pg[2];
    BNNSDataType type = k == 1 ? BF16 : k == 2 ? F16 : F32;
    for (int i = 0; i < 6; i++) {
        size_t n = i % 2 ? 4 : 6;
        BNNSDataLayout layout = i % 2 ? VEC : LM2;
        da[i] = desc(layout, type, a[i], i % 2 ? 4 : 3, i % 2 ? 0 : 2, 0, 0), pa[i] = &da[i];
        for (size_t j = 0; j < n; j++) set(type, a[i], j, i < 2 ? (double)(j % 3) * .1 : 0);
        if (i > 1) continue;
        dw[i] = dg[i] = da[i], dw[i].data = w[i], dg[i].data = g[i], pw[i] = &dw[i], pg[i] = &dg[i];
        for (size_t j = 0; j < n; j++) set(type, w[i], j, value(j + 3 * (size_t)i)), set(type, g[i], j, value(j * 5 + (size_t)i) * .5);
    }
    if (k == 3) dg[1].data_type = I32;
    if (k == 4) dw[0].stride[0] = 1, dw[0].stride[1] = 4;
    if (k == 5) dg[0].size[0] = 2, dg[0].size[1] = 3;
    if (k == 6) dg[0].data_type = F32, dw[0].data_type = F32, da[0].layout = CM;
    int r = 0;
    for (int step = 0; step < 3; step++) r |= BNNSOptimizerStep(function, fields, 2, pw, pg, k == 7 ? NULL : pa, NULL);
    printf("%s case %d: %d\n", name, k, r);
    if (r) return;
    for (int i = 0; i < 2; i++) show("  w", type, w[i], i % 2 ? 4 : 6);
    for (int i = 0; i < 2 * each; i++) show("  a", type, a[i], i % 2 ? 4 : 6);
}

static void test_optimizer(void) {
    char name[96];
    for (int k = 0; k < 8; k++)
        for (uint32_t variant = 0; variant < 4; variant++)
            for (int nesterov = 0; nesterov < 2; nesterov++)
                for (int m = 0; m < 2; m++) {
                    BNNSOptimizerSGDMomentumFields p = {.learning_rate = .1f, .momentum = m ? .9f : 0, .gradient_scale = 2,
                        .nesterov = nesterov, .sgd_momentum_variant = variant};
                    snprintf(name, sizeof name, "sgd %u%s momentum %d", variant, nesterov ? " nesterov" : "", m);
                    run_optimizer(name, BNNSOptimizerFunctionSGDMomentum, &p, m, k);
                }
    for (uint32_t regular = 0; regular < 4; regular++)
        for (uint32_t clip = 0; clip < 5; clip++)
            for (int k = 0; k < 3; k++) {
                if (regular == 3 && clip) continue;
                snprintf(name, sizeof name, "regular %u clip %u norm %d", regular, clip, k);
                float most = k == 1 ? 100 : .75f, known = k == 2 ? 5 : 0;
                BNNSOptimizerSGDMomentumWithClippingFields s = {.learning_rate = .1f, .momentum = .5f, .gradient_scale = 2, .regularization_scale = .3f,
                    .regularization_func = regular, .clipping_func = clip, .clip_gradients_min = -.5f, .clip_gradients_max = .75f,
                    .clip_gradients_max_norm = most, .clip_gradients_use_norm = known};
                run_optimizer(name, BNNSOptimizerFunctionSGDMomentumWithClipping, &s, 1, 0);
                BNNSOptimizerRMSPropWithClippingFields r = {.learning_rate = .1f, .alpha = .7f, .epsilon = .01f, .momentum = .5f, .gradient_scale = 2,
                    .regularization_scale = .3f, .regularization_func = regular, .clipping_func = clip, .clip_gradients_min = -.5f,
                    .clip_gradients_max = .75f, .clip_gradients_max_norm = most, .clip_gradients_use_norm = known};
                run_optimizer(name, BNNSOptimizerFunctionRMSPropWithClipping, &r, 2, 0);
                BNNSOptimizerAdamWithClippingFields a = {.learning_rate = .1f, .beta1 = .8f, .beta2 = .9f, .time_step = 2, .epsilon = .01f, .gradient_scale = 2,
                    .regularization_scale = .3f, .regularization_func = regular, .clipping_func = clip, .clip_gradients_min = -.5f,
                    .clip_gradients_max = .75f, .clip_gradients_max_norm = most, .clip_gradients_use_norm = known};
                run_optimizer(name, BNNSOptimizerFunctionAdamWithClipping, &a, 2, 0);
                run_optimizer(name, BNNSOptimizerFunctionAdamWWithClipping, &a, 2, 0);
                run_optimizer(name, BNNSOptimizerFunctionAdamAMSGradWithClipping, &a, 3, 0);
                run_optimizer(name, BNNSOptimizerFunctionAdamWAMSGradWithClipping, &a, 3, 0);
            }
    for (int k = 0; k < 8; k++)
        for (int clip = 0; clip < 2; clip++) {
            snprintf(name, sizeof name, "clip %d", clip);
            BNNSOptimizerAdamFields a = {.learning_rate = .1f, .beta1 = .8f, .beta2 = .9f, .time_step = 3, .epsilon = .01f, .gradient_scale = 1.5f,
                .regularization_scale = .3f, .regularization_func = 2, .clip_gradients = clip, .clip_gradients_min = -.5f, .clip_gradients_max = .75f};
            run_optimizer("adam", BNNSOptimizerFunctionAdam, &a, 2, k);
            run_optimizer("adamw", BNNSOptimizerFunctionAdamW, &a, 2, k);
            run_optimizer("adam amsgrad", BNNSOptimizerFunctionAdamAMSGrad, &a, 3, k);
            run_optimizer("adamw amsgrad", BNNSOptimizerFunctionAdamWAMSGrad, &a, 3, k);
            for (int centered = 0; centered < 2; centered++)
                for (int m = 0; m < 2; m++) {
                    BNNSOptimizerRMSPropFields r = {.learning_rate = .1f, .alpha = .7f, .epsilon = .01f, .centered = centered, .momentum = m ? .5f : 0,
                        .gradient_scale = 1.5f, .clip_gradients = clip, .clip_gradients_min = -.5f, .clip_gradients_max = .75f};
                    run_optimizer("rmsprop", BNNSOptimizerFunctionRMSProp, &r, 1 + centered + m, k);
                }
        }
    for (int k = 0; k < 9; k++) {
        BNNSOptimizerAdamFields a = {.learning_rate = .1f, .beta1 = .8f, .beta2 = .9f, .time_step = 1, .epsilon = .01f, .gradient_scale = 1};
        BNNSOptimizerRMSPropFields r = {.learning_rate = .1f, .alpha = (float[]){0, 1, -1, 2, .5f, .5f, .5f, .5f, .5f}[k], .epsilon = .01f, .gradient_scale = 1};
        if (k == 0) a.beta1 = -.1f;
        if (k == 1) a.beta1 = 1;
        if (k == 2) a.beta2 = -.1f;
        if (k == 3) a.beta2 = 1;
        if (k == 4) a.time_step = 0;
        if (k == 5) a.time_step = .5f;
        if (k == 6) a.beta1 = 0;
        if (k == 7) a.beta2 = 0;
        run_optimizer(k < 8 ? "adam limits" : "no such function", k < 8 ? BNNSOptimizerFunctionAdam : 99, &a, 2, 0);
        run_optimizer("rmsprop limits", BNNSOptimizerFunctionRMSProp, &r, 1, 0);
    }
}

static void test_clip(void) {
    for (int k = 0; k < 6; k++) {
        float in[2][32], out[2][32];
        for (size_t i = 0; i < 32; i++) in[0][i] = (float)value(i), in[1][i] = (float)value(i * 3), out[0][i] = out[1][i] = 77;
        Desc from[2] = {desc(CHW, F32, in[0], 2, 3, 2, 0), desc(VEC, F32, in[1], 5, 0, 0, 0)}, to[2] = {from[0], from[1]};
        to[0].data = out[0], to[1].data = out[1];
        if (k == 1) from[0].layout = to[0].layout = FM3;
        if (k == 2) for (int i = 0; i < 2; i++) from[i].stride[0] = to[i].stride[0] = 2;
        if (k == 3) to[0].stride[0] = 2;
        if (k == 4) to[0].data_type = from[0].data_type = F16;
        if (k == 5) to[0].size[0] = 3, to[0].size[1] = 2;
        printf("clip case %d\n", k);
        showr("  value", BNNSClipByValue(&to[0], &from[0], -1, .75f), F32, out[0], 26);
        for (uint32_t axes = 0; axes < 9; axes++) showr("  norm", BNNSClipByNorm(&to[0], &from[0], 2.5f, axes), F32, out[0], 26);
        Desc *pto[] = {&to[0], &to[1]};
        const Desc *pfrom[] = {&from[0], &from[1]};
        for (int i = 0; i < 4; i++) {
            showr("  global", BNNSClipByGlobalNorm(pto, pfrom, 2, i == 2 ? 100 : 3, i == 1 ? 4 : i == 3 ? 2 : 0), F32, out[0], 26);
            show("  global", F32, out[1], 11);
        }
        for (uint32_t axes = 0; axes < 9; axes++)
            for (int type = 0; type < 2; type++) {
                float norm[16], dy[16], dx[32];
                size_t kept[3], n = 0;
                for (int i = 0; i < 3; i++) if (axes && !(axes >> i & 1)) kept[n++] = from[0].size[i];
                Desc y = n < 1 ? desc(VEC, F32, norm, 1, 0, 0, 0) : n < 2 ? desc(VEC, F32, norm, kept[0], 0, 0, 0)
                    : n < 3 ? desc(k == 1 ? FM2 : LM2, F32, norm, kept[0], kept[1], 0, 0) : desc(CHW, F32, norm, kept[0], kept[1], kept[2], 0);
                for (int i = 0; i < 16; i++) norm[i] = 77, dy[i] = (float)i + 1;
                for (int i = 0; i < 32; i++) if (!in[0][i]) in[0][i] = .125f; /* the slope of a norm of 0 is not a number in macOS */
                for (int i = 0; i < 32; i++) dx[i] = 1;
                printf("  axes %u type %d", axes, type);
                showr(" norm", BNNSComputeNorm(&y, &from[0], type, axes), F32, norm, 13);
                Desc x = from[0];
                x.data = dx, x.flags = k == 1, y.data = dy;
                showr("    back", BNNSComputeNormBackward(in[0], &x, norm, &y, type, axes), F32, dx, 26);
            }
    }
}

/* Random numbers: a seed's are the same everywhere */

static void show_state(BNNSRandomGenerator g) {
    uint64_t s[8] = {0};
    printf("  state %zu, %d:", BNNSRandomGeneratorStateSize(g), BNNSRandomGeneratorGetState(g, sizeof s, s));
    for (int i = 0; i < 5; i++) printf(" %llx", s[i]);
    printf("\n");
}

static void test_random(void) {
    static const uint64_t seeds[] = {0, 1, 99, 0x0123456789abcdef, UINT64_MAX};
    static float big[6000];
    float out[64];
    for (size_t s = 0; s < COUNT(seeds); s++) {
        BNNSRandomGenerator g = BNNSCreateRandomGeneratorWithSeed(BNNSRandomGeneratorMethodAES_CTR, seeds[s], NULL);
        printf("seed %llx\n", seeds[s]);
        show_state(g);
        for (size_t t = 0; t < 3; t++)
            for (int k = 0; k < 7; k++) {
                static const float ranges[][2] = {{0, 1}, {-1, 1}, {2, 6}, {-.5f, .25f}, {0, 0}, {1, 0}, {.1f, 3}};
                if (k > 3 && (t || k < 6)) continue; /* errors: below */
                Desc d = desc(VEC, all_types[t], out, 9, 0, 0, 0);
                fill(all_types[t], out, 32, 77);
                printf("%zu %d", t, k);
                showr(" uniform", BNNSRandomFillUniformFloat(g, &d, ranges[k][0], ranges[k][1]), all_types[t], out, 10);
                fill(all_types[t], out, 32, 77);
                showr("  normal", BNNSRandomFillNormalFloat(g, &d, ranges[k][0], ranges[k][1]), all_types[t], out, 9);
            }
        show_state(g);
        for (size_t t = 3; t < 11; t++)
            for (int k = 0; k < 10; k++) {
                static const int64_t ranges[][2] = {{0, 10}, {-3, 4}, {0, 256}, {0, 255}, {0, 100000}, {INT64_MIN, INT64_MAX}, {0, 1ll << 40},
                    {5, 6}, {100, 127}, {0, 1ll << 31}};
                int64_t whole[16] = {0};
                Desc d = desc(VEC, all_types[t], whole, 9, 0, 0, 0);
                printf("%zu %d", t, k);
                showr(" uniform", BNNSRandomFillUniformInt(g, &d, ranges[k][0], ranges[k][1]), all_types[t], whole, 10);
            }
        show_state(g);
        for (size_t t = 3; t < 11; t++)
            for (int k = 0; k < 5; k++) {
                static uint64_t many[100];
                Desc d = desc(VEC, all_types[t], many, 99, 0, 0, 0);
                printf("many %zu %d", t, k);
                showr("", BNNSRandomFillUniformInt(g, &d, 0, (int64_t[]){6, 65, 256, 100000, 1ll << 40}[k]), all_types[t], many, 99);
                d = desc(LM2, all_types[t], many, 19, 3, 0, 0), d.stride[0] = 1, d.stride[1] = 21;
                showr(" rows", BNNSRandomFillUniformInt(g, &d, 0, 100), all_types[t], many, 61);
            }
        show_state(g);
        /* across the generator's window, and back */
        uint64_t saved[8] = {0};
        BNNSRandomGeneratorGetState(g, sizeof saved, saved);
        for (int again = 0; again < 2; again++) {
            for (size_t n = 1; n < 6000; n = n * 3 + 1) {
                Desc d = desc(VEC, F32, big, n, 0, 0, 0);
                BNNSRandomFillUniformFloat(g, &d, 0, 1);
                show(" last", F32, big + n - 1, 1);
            }
            show_state(g);
            printf("  set %d\n", BNNSRandomGeneratorSetState(g, sizeof saved, saved));
        }
        for (int k = 0; k < 6; k++) {
            Desc d = desc((BNNSDataLayout[]){LM2, FM2, CHW}[k / 2], F32, out, 3, k > 3 ? 1 : 3, k > 3 ? 3 : 0, 0);
            if (k % 2) d.stride[0] = 1, d.stride[1] = 4, d.stride[2] = k > 3 ? 5 : 0;
            fill(F32, out, 32, 77);
            showr("strides", BNNSRandomFillUniformFloat(g, &d, 0, 1), F32, out, 16);
            if (!(k % 2)) showr("  normal", BNNSRandomFillNormalFloat(g, &d, 0, 1), F32, out, 9);
            else printf("  normal %d %g %g\n", BNNSRandomFillNormalFloat(g, &d, 0, 1), rint(out[0] * 1e3), rint(out[5] * 1e3));
        }
        for (int k = 0; k < 8; k++) {
            float p[8] = {.1f, .2f, .3f, .4f, .4f, .3f, .2f, .1f};
            if (k & 1) for (int i = 0; i < 8; i++) p[i] = logf(p[i]);
            if (k == 2) for (int i = 0; i < 8; i++) p[i] = 1;
            Desc y = desc(LM2, F32, out, 8, 2, 0, 0), probabilities = desc(LM2, F32, p, 4, 2, 0, 0);
            if (k == 3) y = desc(VEC, F32, out, 16, 0, 0, 0), probabilities = desc(VEC, F32, p, 8, 0, 0, 0);
            if (k == 4) y = desc(FM2, F32, out, 2, 8, 0, 0), probabilities = desc(FM2, F32, p, 2, 4, 0, 0);
            if (k == 6) y = desc(LM2, F32, out, 8, 1, 0, 0);
            if (k == 7) continue;
            fill(F32, out, 32, 77);
            printf("categorical %d", k);
            showr("", BNNSRandomFillCategoricalFloat(g, &y, &probabilities, k & 1), F32, out, 17);
        }
        show_state(g);
        BNNSDestroyRandomGenerator(g);
    }
    /* A new generator for each error, since macOS's stays locked after one. */
    for (int k = 0; k < 16; k++) {
        BNNSRandomGenerator g = BNNSCreateRandomGeneratorWithSeed(BNNSRandomGeneratorMethodAES_CTR, 1, NULL);
        Desc d = desc(VEC, F32, out, 8, 0, 0, 0), i = desc(VEC, I32, out, 8, 0, 0, 0), p = desc(VEC, F32, big, 4, 0, 0, 0), m = desc(LM2, F32, big, 4, 1, 0, 0);
        int r = 1;
        switch (k) {
        case 0: r = BNNSRandomFillUniformFloat(g, &d, 0, 0); break;
        case 1: r = BNNSRandomFillUniformFloat(g, &d, 1, 0); break;
        case 2: d.data_type = F16, r = BNNSRandomFillUniformFloat(g, &d, .1f, 3); break;
        case 3: d.data_type = BF16, r = BNNSRandomFillUniformFloat(g, &d, 0, .1f); break;
        case 4: r = BNNSRandomFillUniformFloat(g, &i, 0, 1); break;
        case 5: r = BNNSRandomFillNormalFloat(g, &d, 0, 0); break;
        case 6: r = BNNSRandomFillNormalFloat(g, &d, 0, -1); break;
        case 7: r = BNNSRandomFillNormalFloat(g, &i, 0, 1); break;
        case 8: r = BNNSRandomFillUniformInt(g, &i, 5, 5); break;
        case 9: r = BNNSRandomFillUniformInt(g, &i, 3, 1); break;
        case 10: i.data_type = BOOLE, r = BNNSRandomFillUniformInt(g, &i, 0, 1); break;
        case 11: r = BNNSRandomFillUniformInt(g, &d, 0, 1); break;
        case 12: r = BNNSRandomFillCategoricalFloat(g, &i, &p, false); break;
        case 14: r = BNNSRandomGeneratorGetState(g, 39, out); break;
        case 15: r = BNNSRandomGeneratorSetState(g, 8, out); break;
        case 13: r = BNNSRandomFillCategoricalFloat(g, &d, &m, false); break;
        }
        printf("random error %d: %d\n", k, r);
    }
    BNNSRandomGenerator g = BNNSCreateRandomGenerator(BNNSRandomGeneratorMethodAES_CTR, NULL), h = BNNSCreateRandomGenerator(BNNSRandomGeneratorMethodAES_CTR, NULL);
    uint64_t a[5], b[5];
    BNNSRandomGeneratorGetState(g, 40, a), BNNSRandomGeneratorGetState(h, 40, b);
    printf("own seeds differ %d; other method %s\n", a[0] != b[0], BNNSCreateRandomGeneratorWithSeed(1, 1, NULL) ? "ok" : "refused");
}

/* LSTM */

typedef struct {
    float w[4][256], w1[4][256], r[4][256], p[4][256], b[4][64], x[256], h[64], c[64], y[256], hy[64], cy[64];
    BNNSLayerParametersLSTM params;
} Lstm;

static BNNSLSTMGateDescriptor *lstm_gate(Lstm *m, int g) {
    return (BNNSLSTMGateDescriptor *[]){&m->params.input_gate, &m->params.forget_gate, &m->params.candidate_gate, &m->params.output_gate}[g];
}

static void lstm_start(Lstm *m, size_t in, size_t hidden, size_t batch, size_t layers, size_t steps, bool two, bool peephole) {
    memset(m, 0, sizeof *m);
    for (size_t i = 0; i < offsetof(Lstm, y) / 4; i++) ((float *)m)[i] = (float)((i * 7919 + i / 13 * 31) % 257) / 160 - .8f;
    for (size_t i = 0; i < 256; i++) m->y[i] = 77;
    for (size_t i = 0; i < 64; i++) m->hy[i] = m->cy[i] = 77;
    BNNSLayerParametersLSTM *p = &m->params;
    p->input_size = in, p->hidden_size = hidden, p->batch_size = batch, p->num_layers = layers, p->seq_len = steps;
    p->lstm_flags = two ? BNNSLayerFlagsLSTMBidirectional : 0;
    p->input_descriptor.data_desc = desc(0, F32, m->x, 0, 0, 0, 0), p->output_descriptor.data_desc = desc(0, F32, m->y, 0, 0, 0, 0);
    p->input_descriptor.hidden_desc = desc(0, F32, m->h, 0, 0, 0, 0), p->output_descriptor.hidden_desc = desc(0, F32, m->hy, 0, 0, 0, 0);
    p->input_descriptor.cell_state_desc = desc(0, F32, m->c, 0, 0, 0, 0), p->output_descriptor.cell_state_desc = desc(0, F32, m->cy, 0, 0, 0, 0);
    for (int g = 0; g < 4; g++) {
        BNNSLSTMGateDescriptor *d = lstm_gate(m, g);
        d->iw_desc[0] = desc(0, F32, m->w[g], 0, 0, 0, 0), d->hw_desc = desc(0, F32, m->r[g], 0, 0, 0, 0), d->b_desc = desc(0, F32, m->b[g], 0, 0, 0, 0);
        if (layers > 1) d->iw_desc[1] = desc(0, F32, m->w1[g], 0, 0, 0, 0);
        if (peephole) d->cw_desc = desc(0, F32, m->p[g], 0, 0, 0, 0);
        d->activation.function = g == 2 ? BNNSActivationFunctionTanh : BNNSActivationFunctionSigmoid;
    }
    p->hidden_activation.function = BNNSActivationFunctionTanh;
}

static void lstm_show(const char *name, Lstm *m, int result) {
    printf("%s %d\n", name, result);
    show("  y", F32, m->y, 50), show("  h", F32, m->hy, 26), show("  c", F32, m->cy, 26);
}

static bool lstm_accumulate;

/* The gradients: d has the same shape, with what comes in in its outputs. */
static void lstm_back(Lstm *m, Lstm *d, bool cache) {
    d->params = m->params;
    ptrdiff_t shift = (char *)d - (char *)m;
#define SHIFT(x) ((x).data = (x).data ? (char *)(x).data + shift : NULL)
    SHIFT(d->params.input_descriptor.data_desc), SHIFT(d->params.input_descriptor.hidden_desc), SHIFT(d->params.input_descriptor.cell_state_desc);
    SHIFT(d->params.output_descriptor.data_desc), SHIFT(d->params.output_descriptor.hidden_desc), SHIFT(d->params.output_descriptor.cell_state_desc);
    for (int g = 0; g < 4; g++) {
        BNNSLSTMGateDescriptor *q = lstm_gate(d, g);
        SHIFT(q->iw_desc[0]), SHIFT(q->iw_desc[1]), SHIFT(q->hw_desc), SHIFT(q->cw_desc), SHIFT(q->b_desc);
    }
    for (size_t i = 0; i < offsetof(Lstm, y) / 4; i++) ((float *)d)[i] = 77;
    for (size_t i = 0; i < 256; i++) d->y[i] = (float)(i % 5) - 1.5f;
    for (size_t i = 0; i < 64; i++) d->hy[i] = (float)(i % 3) - .5f, d->cy[i] = (float)(i % 4) - 1;
    if (lstm_accumulate) d->params.input_descriptor.data_desc.flags = BNNSNDArrayFlagBackpropAccumulate;
    size_t size = BNNSComputeLSTMTrainingCacheCapacity(&m->params);
    void *tape = cache ? malloc(size) : NULL;
    int first = cache ? BNNSDirectApplyLSTMBatchTrainingCaching(&m->params, NULL, tape, size) : 0;
    printf(" backward %d %d\n", first, BNNSDirectApplyLSTMBatchBackward(&m->params, &d->params, NULL, tape, size));
    free(tape);
    show("  dx", F32, d->x, 37), show("  dh", F32, d->h, 26), show("  dc", F32, d->c, 26);
    for (int g = 0; g < 4; g++) show("  dw", F32, d->w[g], 26), show("  dw1", F32, d->w1[g], 26), show("  dr", F32, d->r[g], 34), show("  db", F32, d->b[g], 13);
    /* macOS adds the output gate's of every layer to the first layer's. */
    for (int g = 0; g < 4; g++) if (g < 3 || m->params.num_layers < 2) show("  dp", F32, d->p[g], 34);
}

static void test_lstm(void) {
    Lstm *m = malloc(sizeof *m), *d = malloc(sizeof *d);
    for (int k = 0; k < 64; k++) {
        lstm_start(m, k & 32 ? 4 : 3, 2, k & 1 ? 2 : 1, k & 2 ? 2 : 1, k & 4 ? 3 : 1, k & 8, k & 16);
        printf("%d", k);
        lstm_show("", m, BNNSDirectApplyLSTMBatchTrainingCaching(&m->params, NULL, NULL, 0));
        lstm_back(m, d, k & 1);
    }
    static const char *names[] = {"no h, c", "no h out", "no c out", "no y", "no bias", "no recurrent weights", "no input weights", "NSE in", "NSE",
        "lengths 2 1 1", "lengths, two directions", "lengths, two layers", "no later input weights", "relu", "softmax", "scaled tanh", "identity",
        "x strides", "y strides", "h strides", "h out strides", "x f16", "weights bf16", "y f16", "x i8", "RM weights", "LM2 weights", "accumulate",
        "batch 0", "steps 0", "layers 0", "input 0", "hidden 0", "dropout without a cache", "h size", "weights' size", "weights' layers", "FM3 x", "NSE sizes",
        "separate directions", "one direction's size", "bias size", "x size"};
    for (int k = 0; k < (int)COUNT(names); k++) {
        static const uint32_t lengths[] = {2, 1, 1, 0};
        static uint16_t half[4][256];
        BNNSLayerParametersLSTM *p = &m->params;
        BNNSLSTMDataDescriptor *in = &p->input_descriptor, *out = &p->output_descriptor;
        lstm_start(m, 3, 2, 2, k == 11 || k == 12 ? 2 : 1, 3, k == 10 || k == 39 || k == 40, k == 13);
        if (k >= 9 && k <= 11) p->sequence_descriptor = desc(VEC, U32, lengths, 3, 0, 0, 0);
        Desc *x = &in->data_desc, *y = &out->data_desc;
        for (int g = 0; g < 4; g++) {
            BNNSLSTMGateDescriptor *q = lstm_gate(m, g);
            if (k == 4) q->b_desc.data = NULL;
            if (k == 5) q->hw_desc.data = NULL;
            if (k == 6) q->iw_desc[0].data = NULL;
            if (k == 12) q->iw_desc[1].data = NULL;
            if (k == 13) q->activation.function = BNNSActivationFunctionRectifiedLinear;
            if (k == 14) q->activation.function = BNNSActivationFunctionSoftmax;
            if (k == 16) q->activation.function = BNNSActivationFunctionIdentity;
            if (k == 22) {
                for (int i = 0; i < 256; i++) set(BF16, half[g], i, m->w[g][i]);
                q->iw_desc[0] = desc(0, BF16, half[g], 0, 0, 0, 0);
            }
            if (k == 25) q->iw_desc[0] = desc(RM, F32, m->w[g], 3, 2, 0, 0);
            if (k == 26) q->iw_desc[0] = desc(LM2, F32, m->w[g], 3, 2, 0, 0);
            if (k == 35) q->iw_desc[0].size[0] = 2;
            if (k == 36) q->iw_desc[0] = desc(LM4, F32, m->w[g], 3, 2, 1, 2);
            if (k == 41) q->b_desc = desc(VEC, F32, m->b[g], 3, 0, 0, 0);
        }
        switch (k) {
        case 0: in->hidden_desc.data = in->cell_state_desc.data = NULL; break;
        case 1: out->hidden_desc.data = NULL; break;
        case 2: out->cell_state_desc.data = NULL; break;
        case 3: y->data = NULL; break;
        case 8: y->layout = BNNSDataLayoutNSE; /* fall through */
        case 7: x->layout = BNNSDataLayoutNSE; break;
        case 13: p->hidden_activation.function = BNNSActivationFunctionRectifiedLinear; break;
        case 15: p->hidden_activation = (BNNSActivation){.function = BNNSActivationFunctionScaledTanh, .alpha = 2, .beta = .5f}; break;
        case 17: x->stride[0] = 1, x->stride[1] = 4, x->stride[2] = 9; break;
        case 18: y->stride[0] = 1, y->stride[1] = 3, y->stride[2] = 7; break;
        case 19: in->hidden_desc.stride[0] = 1, in->hidden_desc.stride[1] = 3; break;
        case 20: out->hidden_desc.stride[0] = 1, out->hidden_desc.stride[1] = 3; break;
        case 21: for (int i = 0; i < 256; i++) set(F16, half[0], i, m->x[i]); *x = desc(0, F16, half, 0, 0, 0, 0); break;
        case 23: y->data_type = F16; break;
        case 24: for (int i = 0; i < 256; i++) set(I8, half[0], i, rintf(m->x[i] * 4)); *x = desc(0, I8, half, 0, 0, 0, 0); break;
        case 28: p->batch_size = 0; break;
        case 29: p->seq_len = 0; break;
        case 30: p->num_layers = 0; break;
        case 31: p->input_size = 0; break;
        case 32: p->hidden_size = 0; break;
        case 33: p->num_layers = 2, p->dropout = .5f; break;
        case 34: in->hidden_desc.size[0] = 3; break;
        case 37: *x = desc(FM3, F32, m->x, 3, 2, 3, 0); break;
        case 38: *x = desc(BNNSDataLayoutNSE, F32, m->x, 3, 3, 2, 0), *y = desc(BNNSDataLayoutNSE, F32, m->y, 2, 3, 2, 0); break;
        case 39: *y = desc(LM4, F32, m->y, 2, 2, 2, 3); break;
        case 40: *y = desc(LM3, F32, m->y, 2, 2, 3, 0); break;
        case 42: x->size[1] = 3; break;
        }
        int r = BNNSDirectApplyLSTMBatchTrainingCaching(p, NULL, NULL, 0);
        if (k == 23) show("  y f16", F16, m->y, 14);
        printf("%d %s:", k, names[k]);
        if (k == 23) for (int i = 0; i < 12; i++) m->y[i] = 0;
        lstm_show("", m, r);
        if (r || k == 21 || k == 22 || k == 23 || k == 24) continue; /* the gradients' types are f32 */
        if (k == 0 || k == 5 || k == 31) continue; /* macOS's crashes, is wrong, or runs for ever */
        lstm_accumulate = k == 27;
        lstm_back(m, d, k & 1);
    }
}

/* Multihead attention: 2 targets of 4, 3 sources with keys of 3 and values of 2, 2 heads */

typedef struct {
    float q[32], k[32], v[32], qw[32], kw[32], vw[32], ow[64], qb[8], kb[8], vb[8], ob[8], ke[8], ve[8], y[32];
} Heads;

static BNNSLayerParametersMultiheadAttention heads_params(Heads *m, BNNSDataLayout two, BNNSDataLayout three, int biases, bool extra, bool zero) {
    BNNSLayerParametersMultiheadAttention p = {.add_zero_attn = zero};
    p.query.target_desc = desc(two, F32, m->q, 2, 4, 0, 0), p.key.target_desc = desc(two, F32, m->k, 3, 3, 0, 0);
    p.value.target_desc = desc(two, F32, m->v, 3, 2, 0, 0), p.output.target_desc = desc(two, F32, m->y, 2, 4, 0, 0);
    p.query.weights = desc(three, F32, m->qw, 4, 2, 2, 0), p.key.weights = desc(three, F32, m->kw, 3, 2, 2, 0);
    p.value.weights = desc(three, F32, m->vw, 2, 3, 2, 0), p.output.weights = desc(two, F32, m->ow, 6, 4, 0, 0);
    if (biases & 1) p.query.bias = desc(two, F32, m->qb, 2, 2, 0, 0);
    if (biases & 2) p.key.bias = desc(two, F32, m->kb, 2, 2, 0, 0);
    if (biases & 4) p.value.bias = desc(two, F32, m->vb, 3, 2, 0, 0);
    if (biases & 8) p.output.bias = desc(VEC, F32, m->ob, 4, 0, 0, 0);
    if (extra) p.key_attn_bias = desc(two, F32, m->ke, 2, 2, 0, 0), p.value_attn_bias = desc(two, F32, m->ve, 3, 2, 0, 0);
    return p;
}

static void run_heads(Heads *m, const BNNSLayerParametersMultiheadAttention *p, size_t batch, const Desc *mask, const Desc *add, uint32_t flags) {
    BNNSFilter f = BNNSFilterCreateLayerMultiheadAttention(p, NULL);
    if (!f) {
        printf(" refused\n");
        return;
    }
    for (int i = 0; i < 32; i++) m->y[i] = 77;
    size_t size = 0, work = 0;
    int asked = BNNSApplyMultiheadAttention(f, batch, m->q, 9, m->k, 10, mask, 4, m->v, 8, m->y, 12, add, &size, NULL, &work, NULL);
    void *cache = calloc(1, size + 64), *space = calloc(1, work + 64);
    printf(" sizes %d %d %d", asked, size > 0, work > 0);
    showr("", BNNSApplyMultiheadAttention(f, batch, m->q, 9, m->k, 10, mask, 4, m->v, 8, m->y, 12, add, &size, cache, &work, space), F32, m->y, 24);
    Heads *d = malloc(sizeof *d);
    for (size_t i = 0; i < sizeof *d / 4; i++) ((float *)d)[i] = 77;
    for (int i = 0; i < 32; i++) d->y[i] = (float)(i * 7 % 5) - 1.5f;
    BNNSLayerParametersMultiheadAttention t = heads_params(d, p->query.target_desc.layout, p->query.weights.layout, 15, p->key_attn_bias.data != NULL, false);
    t.query.target_desc.stride[2] = 9, t.key.target_desc.stride[2] = 10, t.value.target_desc.stride[2] = 8, t.output.target_desc.stride[2] = 12;
    t.query.target_desc.flags = t.key.weights.flags = t.value.bias.flags = flags;
    Desc *extra_key = t.key_attn_bias.data ? &t.key_attn_bias : NULL, *extra_value = extra_key ? &t.value_attn_bias : NULL;
    size_t need = 0;
    asked = BNNSApplyMultiheadAttentionBackward(f, batch, m->q, 9, &t.query, m->k, 10, mask, 4, &t.key, m->v, 8, &t.value, add,
        extra_key, extra_value, m->y, 12, &t.output, size, cache, &need, NULL);
    /* macOS asks for less work space than it then needs. */
    printf(" backward %d %d %d\n", asked, need > 0, BNNSApplyMultiheadAttentionBackward(f, batch, m->q, 9, &t.query, m->k, 10, mask, 4, &t.key, m->v, 8,
        &t.value, add, extra_key, extra_value, m->y, 12, &t.output, size, cache, NULL, NULL));
    show("  dq", F32, d->q, 18), show("  dk", F32, d->k, 20), show("  dv", F32, d->v, 16);
    show("  dqw", F32, d->qw, 17), show("  dkw", F32, d->kw, 13), show("  dvw", F32, d->vw, 13), show("  dow", F32, d->ow, 25);
    show("  dqb", F32, d->qb, 5), show("  dkb", F32, d->kb, 5), show("  dvb", F32, d->vb, 7), show("  dob", F32, d->ob, 5);
    show("  dke", F32, d->ke, 5), show("  dve", F32, d->ve, 7);
    free(cache), free(space), free(d);
    BNNSFilterDestroy(f);
}

static void test_attention(void) {
    static const BNNSDataLayout twos[] = {LM2, FM2, CM}, threes[] = {LM3, FM3, CHW};
    Heads *m = calloc(1, sizeof *m);
    for (size_t i = 0; i < offsetof(Heads, y) / 4; i++) ((float *)m)[i] = (float)((i * 7919 + i / 13 * 31) % 257) / 160 - .8f;
    for (int k = 0; k < 9; k++) {
        BNNSLayerParametersMultiheadAttention p = heads_params(m, twos[k / 3], threes[k % 3], 0, false, false);
        printf("layouts %d", k);
        run_heads(m, &p, 1, NULL, NULL, 0);
    }
    for (int k = 0; k < 64; k++) {
        BNNSLayerParametersMultiheadAttention p = heads_params(m, FM2, FM3, k & 15, k & 16, k & 32);
        printf("options %d", k);
        run_heads(m, &p, 1 + k % 2, NULL, NULL, 0);
    }
    static const uint8_t keys[8] = {0, 1, 0, 0, 1, 0, 0, 0}, not[24] = {0, 0, 1, 0, 1, 0, 1, 0, 0, 0, 0, 1, 0, 0, 1, 1, 0, 0, 0, 0, 0, 1, 1, 0};
    static const float some[24] = {.5f, -1, 0, .25f, 1, -2, .5f, -.5f, .75f, 0, 0, 1, -1, -.25f, .125f, .5f, 0, 0, 0, 1, 2, 3, 4, 5};
    for (int k = 0; k < 26; k++) {
        BNNSLayerParametersMultiheadAttention p = heads_params(m, FM2, FM3, 15, k & 1, k & 2);
        Desc mask = desc(VEC, BOOLE, keys, 3, 0, 0, 0), add = {0};
        bool bytes = k % 2 == 0;
        if (k == 12) continue; /* a target that may attend to nothing: not a number, here and there */
        switch (k / 2) {
        case 0: break;
        case 1: add = desc(FM2, bytes ? BOOLE : F32, NULL, 2, 3, 0, 0); break;
        case 2: add = desc(LM2, bytes ? BOOLE : F32, NULL, 2, 3, 0, 0); break;
        case 3: add = desc(FM3, bytes ? BOOLE : F32, NULL, 2, 2, 3, 0); break;
        case 4: add = desc(LM3, bytes ? BOOLE : F32, NULL, 2, 2, 3, 0); break;
        case 5: add = desc(FM4, bytes ? BOOLE : F32, NULL, 2, 2, 2, 3); break;
        case 6: add = desc(LM4, bytes ? BOOLE : F32, NULL, 2, 2, 2, 3); break;
        case 7: add = desc(FM2, bytes ? BOOLE : F32, NULL, 3, 2, 0, 0); break;
        case 8: add = desc(FM4, bytes ? BOOLE : F32, NULL, 1, 2, 2, 3); break;
        case 9: add = desc(VEC, bytes ? BOOLE : F32, NULL, 6, 0, 0, 0); break;
        case 10: add = desc(FM2, F16, NULL, 2, 3, 0, 0); break;
        case 11: mask.data_type = U8; break;
        case 12: mask.size[0] = 4; break;
        }
        add.data = (void *)(bytes ? (const void *)not : some);
        printf("masks %d", k);
        run_heads(m, &p, 2, k > 1 && k < 22 && k % 4 < 2 ? NULL : &mask, k < 2 || k > 21 ? NULL : &add, 0);
    }
    for (int k = 0; k < 21; k++) {
        BNNSLayerParametersMultiheadAttention p = heads_params(m, FM2, FM3, 15, true, false);
        uint32_t flags = 0;
        switch (k) {
        case 0: p.key_attn_bias.data = NULL; break;
        case 1: case 2: continue; /* without weights macOS's crashes */
        case 3: p.query.weights.size[0] = 3; break;
        case 4: p.query.weights.size[1] = 3; break;
        case 5: p.key.weights.size[2] = 1; break;
        case 6: p.value.weights.size[1] = 2; break;
        case 7: p.output.weights.size[0] = 5; break;
        case 8: p.output.target_desc.size[0] = 3; break;
        case 9: p.output.target_desc.size[1] = 3; break;
        case 10: p.value.target_desc.size[0] = 2; break;
        case 11: p.query.bias.size[0] = 3; break;
        case 12: p.output.bias.size[0] = 3; break;
        case 13: p.key_attn_bias.size[1] = 1; break;
        case 14: p.query.target_desc.data_type = I8; break;
        case 15: p.query.target_desc = desc(FM3, F32, m->q, 2, 4, 1, 0); break;
        case 16: p.output.bias = desc(FM2, F32, m->ob, 4, 1, 0, 0); break;
        case 17: p.dropout = 1.5f; break;
        case 18: p.dropout = -1; break;
        case 19: flags = BNNSNDArrayFlagBackpropAccumulate; break;
        case 20: p.query.target_desc = desc(RM, F32, m->q, 2, 4, 0, 0); break;
        }
        printf("case %d", k);
        run_heads(m, &p, 2, NULL, NULL, flags);
    }
    free(m);
}

/* Quantization */

static void test_quantization(void) {
    static const double numbers[] = {-3.5, -2.5, -1.5, -.5, .5, 1.5, 2.5, 300, -300, 1e10, -1e10, NAN, INFINITY, .49999997, 1.4999, 70000};
    static float scales[] = {.5f, .3f, 1, -1, 2, 7}, biases[] = {1, .5f, 0, -2, 3, 100};
    uint64_t in[32], out[32];
    for (int f = 0; f < 3; f++)
        for (size_t a = 0; a < COUNT(all_types); a++)
            for (size_t b = 0; b < COUNT(all_types); b++)
                for (int k = 0; k < 4; k++) {
                    for (int i = 0; i < 16; i++) {
                        double v = numbers[i];
                        if (a > 2) {
                            if (!(fabs(v) < 1e9)) v = i;
                            v = fmod(trunc(v), all_types[a] == I8 || all_types[a] == U8 ? 120 : 30000);
                            if (all_types[a] & BNNSDataTypeUIntBit || all_types[a] == BOOLE) v = fabs(v);
                        }
                        set(all_types[a], in, (size_t)i, v);
                    }
                    memset(out, 0, sizeof out);
                    BNNSLayerParametersQuantization p = {.function = f, .i_desc = desc(VEC, all_types[a], in, 16, 0, 0, 0),
                        .o_desc = desc(VEC, all_types[b], out, 16, 0, 0, 0)};
                    if (k & 1) p.scale = desc(VEC, F32, scales, 1, 0, 0, 0);
                    if (k & 2) p.bias = desc(VEC, F32, biases, 1, 0, 0, 0);
                    int r = BNNSDirectApplyQuantizer(&p, NULL, 1, 16, 16);
                    printf("quantizer %d %s %s %d: %d", f, tn(all_types[a]), tn(all_types[b]), k, r);
                    show("", all_types[b], out, 16);
                }
    float x[64];
    int8_t y[64];
    uint16_t half[8];
    for (int i = 0; i < 64; i++) x[i] = (float)(i * 7 % 23) - 11.4f;
    for (int i = 0; i < 6; i++) set(F16, half, (size_t)i, scales[i]);
    for (int k = 0; k < 30; k++) {
        BNNSLayerParametersQuantization p = {.i_desc = desc(CHW, F32, x, 3, 2, 4, 0), .o_desc = desc(CHW, I8, y, 3, 2, 4, 0),
            .scale = desc(VEC, F32, scales, 1, 0, 0, 0), .bias = desc(VEC, F32, biases, 1, 0, 0, 0)};
        size_t batch = 2;
        switch (k) {
        case 0: break;
        case 1: p.axis_mask = 1, p.scale.size[0] = p.bias.size[0] = 3; break;
        case 2: p.axis_mask = 2, p.scale.size[0] = p.bias.size[0] = 2; break;
        case 3: p.axis_mask = 4, p.scale.size[0] = p.bias.size[0] = 4; break;
        case 4: p.axis_mask = 8, p.scale.size[0] = p.bias.size[0] = 2; break;
        case 5: p.axis_mask = 16; break;
        case 6: p.axis_mask = 3; break;
        case 7: p.axis_mask = 1; break;
        case 8: p.scale.size[0] = 2; break;
        case 9: p.axis_mask = 4, p.scale.data = NULL, p.bias.size[0] = 4; break;
        case 10: p.axis_mask = 4, p.scale = desc(VEC, F16, half, 4, 0, 0, 0), p.bias.data = NULL; break;
        case 11: p.i_desc.stride[0] = 1, p.i_desc.stride[1] = 4, p.i_desc.stride[2] = 8; break;
        case 12: p.o_desc.stride[0] = 1, p.o_desc.stride[1] = 3, p.o_desc.stride[2] = 7; break;
        case 13: p.o_desc.size[0] = 2; break;
        case 14: p.o_desc.layout = LM3; break;
        case 15: p.i_desc.data = NULL; break;
        case 16: p.o_desc.data = NULL; break;
        case 17: batch = 0; break;
        case 18: p.scale.layout = LM2, p.scale.size[1] = 1; break;
        case 19: p.i_desc.layout = p.o_desc.layout = LM3; break;
        case 20: p.i_desc.layout = p.o_desc.layout = FM3, p.axis_mask = 1, p.scale.size[0] = p.bias.size[0] = 3; break;
        case 21: p.i_desc = desc(RM, F32, x, 3, 4, 0, 0), p.o_desc = desc(RM, I8, y, 3, 4, 0, 0), p.axis_mask = 1, p.scale.size[0] = p.bias.size[0] = 3; break;
        case 22: p.i_desc = desc(OIHW, F32, x, 3, 2, 2, 2), p.o_desc = desc(OIHW, I8, y, 3, 2, 2, 2), p.axis_mask = 8, p.scale.size[0] = p.bias.size[0] = 2; break;
        case 23: p.scale.stride[0] = 2, p.axis_mask = 2, p.scale.size[0] = p.bias.size[0] = 2; break;
        case 24: p.i_desc.data_scale = 3, p.o_desc.data_scale = 5; break;
        case 25: p.i_desc.data_scale = 3, p.i_desc.data_bias = 1; break;
        case 26: p.i_desc = desc(BNNSDataLayout5DLastMajor, F32, x, 3, 2, 2, 2), p.o_desc = desc(BNNSDataLayout5DLastMajor, I8, y, 3, 2, 2, 2), p.i_desc.size[4] = p.o_desc.size[4] = 1; break;
        case 27: p.i_desc = desc(FM2, F32, x, 3, 4, 0, 0), p.o_desc = desc(FM2, I8, y, 3, 4, 0, 0), p.axis_mask = 4, p.scale.size[0] = p.bias.size[0] = 2; break;
        case 28: p.scale.data_type = I32; break;
        case 29: batch = 1; break;
        }
        memset(y, 77, sizeof y);
        printf("quantizer case %d", k);
        showr("", BNNSDirectApplyQuantizer(&p, NULL, batch, 25, 26), I8, y, 60);
    }
}

/* Nearest neighbours */

static void show_neighbors(BNNSNearestNeighbors k, int sample, uint32_t type, int n) {
    int indices[128];
    uint8_t distances[512];
    for (int i = 0; i < 128; i++) indices[i] = 77;
    fill(type, distances, 128, 77);
    printf("  %d: %d", sample, BNNSNearestNeighborsGetInfo(k, sample, indices, distances));
    for (int i = 0; i < n; i++) printf(" %d(%.3g)", indices[i], el(type, distances, (size_t)i));
    printf("\n");
}

static void test_neighbors(void) {
    for (int t = 0; t < 2; t++)
        for (unsigned int kept = 1; kept < 6; kept++)
            for (unsigned int features = 1; features < 6; features += 2) {
                uint32_t type = all_types[t];
                uint8_t x[512];
                for (unsigned int i = 0; i < 100; i++) set(type, x, i, (double)(i * i * 31 % 17) - 8 + (double)(i % 3) / 4);
                BNNSNearestNeighbors k = BNNSCreateNearestNeighbors(12, features, kept, type, NULL);
                printf("neighbors %s %u of %u\n", tn(type), kept, features);
                show_neighbors(k, 0, type, 6);
                size_t step = features * (type == F32 ? 4 : 2);
                /* macOS's crashes with fewer than 3 samples */
                printf(" load %d\n", BNNSNearestNeighborsLoad(k, 4, x));
                show_neighbors(k, -1, type, 21), show_neighbors(k, 3, type, 6), show_neighbors(k, 4, type, 6);
                printf(" load %d\n", BNNSNearestNeighborsLoad(k, 1, x + 4 * step));
                printf(" load %d\n", BNNSNearestNeighborsLoad(k, 6, x + 5 * step));
                show_neighbors(k, -1, type, 56), show_neighbors(k, 9, type, 6), show_neighbors(k, 11, type, 6);
                printf(" load %d %d\n", BNNSNearestNeighborsLoad(k, 0, x), BNNSNearestNeighborsLoad(k, 1, x));
                show_neighbors(k, 0, type, 6), show_neighbors(k, 11, type, 6);
                printf(" nowhere to put it %d %d\n", BNNSNearestNeighborsGetInfo(k, 0, NULL, NULL), BNNSNearestNeighborsGetInfo(k, -1, NULL, NULL));
                BNNSDestroyNearestNeighbors(k);
            }
    printf("none: samples %d, features %d, neighbors %d\n", BNNSCreateNearestNeighbors(0, 2, 3, F32, NULL) != NULL,
        BNNSCreateNearestNeighbors(8, 0, 3, F32, NULL) != NULL, BNNSCreateNearestNeighbors(8, 2, 0, F32, NULL) != NULL);
}

/* Sparse weights of fully connected layers. The packed form is each library's own. */

/* Exported by macOS without a declaration. */
int BNNSNDArrayFullyConnectedSparsify(const BNNSNDArrayDescriptor *in, BNNSNDArrayDescriptor *out, const BNNSSparsityParameters *sparse_params,
    const size_t batch_size, void *workspace, const size_t workspace_size, const BNNSFilterParameters *filter_params);
int BNNSDirectApplyFullyConnectedBatch(const BNNSLayerParametersFullyConnected *layer_params, const BNNSFilterParameters *filter_params,
    size_t batch_size, size_t input_stride, size_t output_stride);

static void test_sparse(void) {
    enum { IN = 32, OUT = 16 };
    static float w[OUT * IN], x[2 * IN];
    static uint64_t values[OUT * IN], pairs[2 * OUT * IN], columns[OUT * IN], starts[OUT + 1], from[2 * IN], to[2 * OUT], all[OUT * IN];
    for (int i = 0; i < 2 * IN; i++) x[i] = (float)(i % 7) - 3;
    for (int k = 0; k < 24; k++) {
        uint32_t type = all_types[k % 4], index = (uint32_t[]){U32, I64, U16}[k / 8];
        bool column_major = k & 4;
        size_t n = 0;
        for (size_t o = 0; o < OUT; o++) {
            set(index, starts, o, (double)n);
            for (size_t i = 0; i < IN; i++) {
                w[o * IN + i] = (o * 7 + i * 5) % 6 ? 0 : (float)(o + 1) + (float)i / 8;
                set(type, all, column_major ? i * OUT + o : o * IN + i, w[o * IN + i]);
                if (!w[o * IN + i]) continue;
                set(index, pairs, 2 * n + column_major, (double)i), set(index, pairs, 2 * n + !column_major, (double)o);
                set(index, columns, n, (double)i), set(type, values, n++, w[o * IN + i]);
            }
        }
        set(index, starts, OUT, (double)n);
        Desc shape = desc(column_major ? CM : RM, type, NULL, column_major ? OUT : IN, column_major ? IN : OUT, 0, 0), dense = shape, packed[3] = {{0}};
        dense.data = all;
        Desc list = desc(RM, index, pairs, 2, n, 0, 0), v = desc(VEC, type, values, n, 0, 0, 0), c = desc(VEC, index, columns, n, 0, 0, 0),
            s = desc(VEC, index, starts, OUT + 1, 0, 0, 0);
        int r[] = {BNNSNDArrayFullyConnectedSparsifySparseCOO(&shape, &list, &v, &packed[0], NULL, 1, NULL, 0, NULL),
            BNNSNDArrayFullyConnectedSparsifySparseCSR(&shape, &c, &s, &v, &packed[1], NULL, 1, NULL, 0, NULL),
            BNNSNDArrayFullyConnectedSparsify(&dense, &packed[2], NULL, 1, NULL, 0, NULL)};
        for (int way = 0; way < 3; way++) {
            if (way == 1 && column_major) continue; /* macOS's takes the columns for the rows */
            printf("sparse %d way %d: %d, layout %x type %x size %zu %zu, data %d fits %d is its stride %d\n", k, way, r[way], packed[way].layout,
                packed[way].data_type, packed[way].size[0], packed[way].size[1], packed[way].data != NULL,
                packed[way].stride[0] <= OUT * IN * 4, packed[way].stride[0] == BNNSNDArrayGetDataSize(&packed[way]));
            if (r[way]) continue;
            for (size_t t = 0; t < 3; t++) {
                for (size_t i = 0; i < 2 * IN; i++) set(all_types[t], from, i, x[i]);
                memset(to, 0, sizeof to);
                BNNSLayerParametersFullyConnected p = {.i_desc = desc(VEC, all_types[t], from, IN, 0, 0, 0), .w_desc = packed[way],
                    .o_desc = desc(VEC, all_types[t], to, OUT, 0, 0, 0)};
                if (t == 0) p.bias = desc(VEC, F32, x, OUT, 0, 0, 0), p.activation.function = BNNSActivationFunctionTanh, p.activation.alpha = 1;
                BNNSFilter f = BNNSFilterCreateLayerFullyConnected(&p, NULL);
                printf("  %s %d", tn(all_types[t]), f != NULL);
                printf(" %d %d:", BNNSFilterApplyBatch(f, 2, from, IN, to, OUT), BNNSDirectApplyFullyConnectedBatch(&p, NULL, 2, IN, OUT));
                for (size_t i = 0; i < 2 * OUT; i++) printf(" %.*g", t ? 2 : 3, el(all_types[t], to, i));
                printf("\n");
                BNNSFilterDestroy(f);
            }
            free(packed[way].data);
        }
    }
    uint32_t two[] = {3, 1, 2, 0};
    float five[] = {5, 6};
    char work[1024];
    static float space[256];
    for (int k = 0; k < 7; k++) { /* macOS also takes odd layouts, lists of another length and indices in float */
        Desc shape = desc(RM, F32, NULL, 8, 16, 0, 0), list = desc(RM, U32, two, 2, 2, 0, 0), v = desc(VEC, F32, five, 2, 0, 0, 0), out = {0};
        size_t size = 0;
        switch (k) {
        case 1: size = 1024; break;
        case 2: size = 512; break;
        case 3: out.data = space; break;
        case 4: v.size[0] = 0; break;
        case 5: shape.size[0] = 0; break;
        case 6: shape.data_type = F16; break;
        }
        int r = BNNSNDArrayFullyConnectedSparsifySparseCOO(&shape, &list, &v, &out, NULL, 0, size ? work : NULL, size, NULL);
        printf("sparsify %d: %d, in place %d type %x\n", k, r, out.data == space, out.data_type);
    }
}

/* A compute or arithmetic layer fused with a normalization or quantization. */

static void show_short(const char *name, BNNSDataType t, const void *p, size_t n) {
    printf("%s:", name);
    for (size_t i = 0; i < n; i++) printf(" %.3g", fabs(el(t, p, i)) < 1. / 256 ? 0 : el(t, p, i));
    printf("\n");
}

static void fused_case(int first, int second, int variant) {
    static float in[80], w[60], bias[8], beta[256], gamma[256], mean[8], var[8], out[256], od[256], id[2][80], dw[60], db[8], dbeta[256], dgamma[256];
    for (int i = 0; i < 80; i++) in[i] = (float)(i * 7 % 11) - 5 + (float)i / 8;
    for (int i = 0; i < 60; i++) w[i] = (float)((i * 5) % 7 - 3) / 4;
    for (int i = 0; i < 8; i++) bias[i] = (float)i / 2, mean[i] = (float)i / 8, var[i] = (float)(i + 1);
    for (int i = 0; i < 256; i++) beta[i] = (float)(i % 5) - 1, gamma[i] = 1 + (float)(i % 4) / 2, od[i] = (float)(i * 3 % 5 - 2) / 2, out[i] = 0;
    memset(id, 0, sizeof id), memset(dw, 0, sizeof dw), memset(db, 0, sizeof db);
    memset(dbeta, 0, sizeof dbeta), memset(dgamma, 0, sizeof dgamma);
    BNNSLayerParametersConvolution conv = {.i_desc = desc(CHW, F32, NULL, 4, 4, 2, 0), .w_desc = desc(OIHW, F32, w, 3, 3, 2, 3),
        .o_desc = desc(CHW, F32, NULL, first == 1 ? 6 : 2, first == 1 ? 6 : 2, 3, 0), .bias = desc(VEC, F32, bias, 3, 0, 0, 0),
        .x_stride = 1, .y_stride = 1};
    BNNSLayerParametersFullyConnected dense = {.i_desc = desc(VEC, F32, NULL, 8, 0, 0, 0), .w_desc = desc(RM, F32, w, 8, 6, 0, 0),
        .o_desc = desc(VEC, F32, NULL, 6, 0, 0, 0), .bias = desc(VEC, F32, bias, 6, 0, 0, 0)};
    Desc image = desc(CHW, F32, NULL, 2, 2, 3, 0);
    BNNSArithmeticBinary fields = {.in1 = image, .in1_type = BNNSSample, .in2 = image, .in2_type = BNNSSample, .out = image, .out_type = BNNSSample};
    BNNSLayerParametersArithmetic arithmetic = {.arithmetic_function = BNNSArithmeticMultiply, .arithmetic_function_fields = &fields};
    BNNSFilterType types[] = {(BNNSFilterType[]){BNNSConvolution, BNNSTransposedConvolution, BNNSFullyConnected, BNNSArithmetic}[first],
        second > 3 ? BNNSQuantization : (BNNSFilterType[]){BNNSBatchNorm, BNNSInstanceNorm, BNNSLayerNorm, BNNSGroupNorm}[second]};
    Desc o = first == 2 ? dense.o_desc : conv.o_desc, i = first == 2 ? dense.i_desc : first == 3 ? image : conv.i_desc;
    size_t channels = first == 2 ? 6 : 3, on = first == 1 ? 108 : first == 2 ? 6 : 12, n = first == 2 ? 8 : first == 3 ? 12 : 32;
    BNNSLayerParametersNormalization norm = {.i_desc = o, .o_desc = o, .beta_desc = desc(VEC, F32, NULL, channels, 0, 0, 0),
        .moving_mean_desc = desc(VEC, F32, mean, channels, 0, 0, 0), .moving_variance_desc = desc(VEC, F32, var, channels, 0, 0, 0),
        .momentum = .875f, .epsilon = 1e-3f, .num_groups = 3, .activation = {.function = BNNSActivationFunctionTanh, .alpha = 1, .beta = 1}};
    if (second == 2) norm.beta_desc = o;
    norm.gamma_desc = norm.beta_desc;
    norm.beta_desc.data = beta, norm.gamma_desc.data = gamma;
    BNNSLayerParametersQuantization quant = {.i_desc = o, .o_desc = o};
    quant.o_desc.data_type = I8;
    if (second > 4) quant.scale = desc(VEC, F32, gamma, second == 6 ? 2 : channels, 0, 0, 0);
    if (second > 4) quant.bias = desc(VEC, F32, beta, second == 6 ? 2 : channels, 0, 0, 0);
    if (second > 4) quant.axis_mask = second == 6 ? (first == 2 ? 2 : 8) : (first == 2 ? 1 : 4);
    if (variant == 7) conv.bias.data = dense.bias.data = NULL;
    const void *layers[] = {(const void *[]){&conv, &conv, &dense, &arithmetic}[first], second > 3 ? (void *)&quant : (void *)&norm};
    BNNSFilterParameters params = {.flags = BNNSFlagsUseClientPtr};
    BNNSFilter f = BNNSFilterCreateFusedLayer(2, types, layers, &params);
    printf("fused %d %d %d: %d", first, second, variant, f != NULL);
    if (!f) {
        printf("\n");
        return;
    }
    const void *ins[] = {in, in + 30};
    size_t strides[] = {n, n};
    bool training = variant != 1;
    int r = first == 3 ? BNNSFusedFilterApplyMultiInputBatch(f, 2, 2, ins, strides, out, on, training)
                       : BNNSFusedFilterApplyBatch(f, 2, in, n, out, on, training);
    printf(" apply %d\n", r);
    show_short("out", second > 3 ? I8 : F32, out, 2 * on);
    if (second < 2) show_short("mean", F32, mean, channels), show_short("variance", F32, var, channels);
    if (training && second < 4) {
        Desc odelta = o, delta[] = {i, i}, weights = first == 2 ? dense.w_desc : conv.w_desc, b = first == 2 ? dense.bias : conv.bias,
            be = norm.beta_desc, ga = norm.gamma_desc;
        odelta.data = od, delta[0].data = id[0], delta[1].data = id[1], weights.data = dw, b.data = db, be.data = dbeta, ga.data = dgamma;
        Desc *all[] = {&weights, &b, &be, &ga}, *two[] = {&be, &ga}, *deltas[] = {&delta[0], &delta[1]};
        if (variant == 2) all[0] = NULL;
        if (variant == 3 || variant == 7) all[1] = NULL;
        if (variant == 4) all[2] = all[3] = two[0] = two[1] = NULL;
        const void *y = variant == 5 ? NULL : out;
        r = first == 3 ? BNNSFusedFilterApplyBackwardMultiInputBatch(f, 2, 2, ins, strides, deltas, strides, y, on, &odelta, on, variant == 6 ? NULL : two)
                       : BNNSFusedFilterApplyBackwardBatch(f, 2, in, n, &delta[0], n, y, on, &odelta, on, variant == 6 ? NULL : all);
        printf("backward %d\n", r);
        if (!r) {
            show_short("in", F32, id[0], 2 * n), show_short("in2", F32, id[1], first == 3 ? 24 : 0);
            show_short("weights", F32, dw, first == 3 ? 0 : 54), show_short("bias", F32, db, 6);
            show_short("beta", F32, dbeta, second == 2 ? on : channels), show_short("gamma", F32, dgamma, second == 2 ? on : channels);
        }
    }
    BNNSFilterDestroy(f);
}

static void test_fused(void) {
    for (int first = 0; first < 4; first++)
        for (int second = 0; second < 7; second++) fused_case(first, second, 0);
    for (int variant = 1; variant < 8; variant++)
        for (int first = 0; first < 4; first++) fused_case(first, first == 2, variant);
    float w[16] = {1, 2, 3}, x[8] = {1, 2, 3, 4}, y[8] = {0};
    for (int k = 0; k < 12; k++) {
        BNNSLayerParametersFullyConnected dense = {.i_desc = desc(VEC, F32, NULL, 4, 0, 0, 0), .w_desc = desc(RM, F32, w, 4, 4, 0, 0),
            .o_desc = desc(VEC, F32, NULL, 4, 0, 0, 0)};
        BNNSLayerParametersQuantization quant = {.i_desc = dense.o_desc, .o_desc = dense.o_desc};
        quant.o_desc.data_type = I8;
        BNNSFilterType types[] = {BNNSFullyConnected, BNNSQuantization, BNNSQuantization};
        const void *layers[] = {&dense, &quant, &quant};
        size_t n = 2;
        switch (k) {
        case 1: n = 1; break;
        case 2: n = 3; break;
        case 3: types[0] = BNNSQuantization; layers[0] = &quant; break;
        case 4: types[1] = BNNSFullyConnected; layers[1] = &dense; break;
        case 5: quant.i_desc.size[0] = quant.o_desc.size[0] = 3; break;
        case 6: quant.i_desc.data_type = F16; break;
        case 7: quant.i_desc.stride[0] = 2; break;
        case 8: layers[1] = NULL; break;
        case 9: quant.o_desc.data_type = BOOLE; break;
        case 10: dense.w_desc.size[1] = 3; break;
        case 11: n = 0; break;
        }
        BNNSFilter f = BNNSFilterCreateFusedLayer(n, types, layers, NULL);
        printf("fused create %d: %d\n", k, f != NULL);
        if (!k) { /* macOS crashes without data */
            printf("%d", BNNSFusedFilterApplyBatch(NULL, 1, x, 4, y, 4, false));
            printf(" %d", BNNSFusedFilterApplyBatch(f, 0, x, 4, y, 4, false));
            printf(" %d", BNNSFusedFilterApplyBatch(f, 1, x, 0, y, 0, false));
            printf(" %d\n", BNNSFusedFilterApplyBatch(f, 2, x, 0, y, 0, false));
        }
        BNNSFilterDestroy(f);
    }
}

/* BNNSGraph's compile options, and what it does without a model. The messages' text is each library's own. */

#define UNDECLARED(NAME, TYPE) \
    void BNNSGraphCompileOptionsSet##NAME(bnns_graph_compile_options_t options, TYPE value); \
    TYPE BNNSGraphCompileOptionsGet##NAME(bnns_graph_compile_options_t options);
UNDECLARED(CompilationEnableSignposts, bool)
UNDECLARED(FileWriteFSyncBarrier, bool)
UNDECLARED(PreallocateOutputFile, bool)
UNDECLARED(ShapeBounding, bool)
UNDECLARED(ValidateMILFile, bool)
UNDECLARED(BlockSize, uint32_t)
UNDECLARED(DeduplicationMode, uint32_t)
UNDECLARED(DownconvertMode, uint32_t)
UNDECLARED(UpconvertMode, uint32_t)
UNDECLARED(PredefinedOptimizations, uint32_t)
UNDECLARED(Target, uint32_t)
UNDECLARED(WeightsFD, int)

static void graph_message(BNNSGraphMessageLevel level, const char *message, const char *location, bnns_user_message_data_t *data) {
    printf("message level %u, text %d, location %d, data %s\n", level, message && *message, location != NULL, data ? (char *)data->data : "none");
}

static void test_graph(void) {
    for (int k = 0; k < 2; k++) {
        bnns_graph_compile_options_t o = {0};
        if (!k) o = BNNSGraphCompileOptionsMakeDefault();
        printf("options %d\n", o.data != NULL);
#define OPTION(NAME, VALUE) do { \
        printf(#NAME " %d", (int)BNNSGraphCompileOptionsGet##NAME(o)); \
        BNNSGraphCompileOptionsSet##NAME(o, VALUE); \
        printf(" %d\n", (int)BNNSGraphCompileOptionsGet##NAME(o)); \
    } while (0)
        OPTION(TargetSingleThread, true);
        OPTION(GenerateDebugInfo, true);
        OPTION(OptimizationPreference, BNNSGraphOptimizationPreferenceIRSize);
        OPTION(OutputFD, 5);
        OPTION(CompilationEnableSignposts, true);
        OPTION(FileWriteFSyncBarrier, false);
        OPTION(PreallocateOutputFile, false);
        OPTION(ShapeBounding, true);
        OPTION(ValidateMILFile, false);
        OPTION(BlockSize, 64);
        OPTION(DeduplicationMode, 2);
        OPTION(DownconvertMode, 2);
        OPTION(UpconvertMode, 2);
        OPTION(PredefinedOptimizations, 3);
        OPTION(Target, 4);
        OPTION(WeightsFD, 6);
        char path[] = "/out";
        for (int i = 0; i < 3; i++) {
            const char *p = BNNSGraphCompileOptionsGetOutputPath(o);
            printf("path %s fd %d\n", p ? p : "none", BNNSGraphCompileOptionsGetOutputFD(o));
            BNNSGraphCompileOptionsSetOutputPath(o, i ? NULL : path);
            path[1] = 'x'; /* the options have their own copy */
        }
        BNNSGraphCompileOptionsDestroy(o);
    }
    bnns_user_message_data_t data = {5, "user"};
    for (int k = 0; k < 6; k++) {
        bnns_graph_compile_options_t o = BNNSGraphCompileOptionsMakeDefault();
        BNNSGraphCompileOptionsSetMessageLogCallback(o, graph_message, k == 1 ? NULL : &data);
        if (k == 2) BNNSGraphCompileOptionsSetMessageLogMask(o, 0);
        if (k == 3) BNNSGraphCompileOptionsSetMessageLogMask(o, BNNSGraphMessageLevelError);
        if (k == 4) BNNSGraphCompileOptionsSetMessageLogMask(o, BNNSGraphMessageLevelWarning);
        bnns_graph_t g = BNNSGraphCompileFromFile(k == 5 ? "/usr" : "/nonexistent.mlmodelc", NULL, o);
        printf("compile %d: %d %zu\n", k, g.data != NULL, g.size);
        BNNSGraphCompileOptionsDestroy(o);
    }
    bnns_graph_t g = {0};
    bnns_graph_context_t c = BNNSGraphContextMake(g), s = BNNSGraphContextMakeStreaming(g, NULL, 0, NULL);
    printf("contexts %d %zu %d %zu\n", c.data != NULL, c.size, s.data != NULL, s.size);
    const char *names[1] = {0};
    const uint16_t *factors[1] = {0};
    size_t count = 7;
    BNNSGraphArgumentIntent intent = 9;
    BNNSTensor t = {0};
    bnns_graph_argument_t argument = {0};
    uint64_t one = 1;
    bnns_graph_shape_t shape = {1, &one};
    printf("%zd %zd %zd %zd %zd\n", BNNSGraphGetInputCount(g, NULL), BNNSGraphGetOutputCount(g, NULL), BNNSGraphGetArgumentCount(g, NULL),
        BNNSGraphGetFunctionCount(g), BNNSGraphGetArgumentPosition(g, NULL, "x"));
    printf("%d %d %d %d\n", BNNSGraphGetInputNames(g, NULL, 1, names), BNNSGraphGetOutputNames(g, NULL, 1, names),
        BNNSGraphGetArgumentNames(g, NULL, 1, names), BNNSGraphGetFunctionNames(g, 1, names));
    printf("%d %d %d %u %zu\n", BNNSGraphGetArgumentIntents(g, NULL, 1, &intent), BNNSGraphGetArgumentInterleaveFactors(g, NULL, 1, factors, &count),
        BNNSGraphTensorFillStrides(g, NULL, "x", &t), intent, count);
    BNNSGraphContextEnableNanAndInfChecks(c, true);
    printf("%d %d %d %d %d %zd %d\n", BNNSGraphContextSetDynamicShapes(c, NULL, 1, &shape), BNNSGraphContextSetBatchSize(c, NULL, 1),
        BNNSGraphContextSetArgumentType(c, BNNSGraphArgumentTypeTensor), BNNSGraphContextSetStreamingAdvanceCount(c, 1),
        BNNSGraphContextExecute(c, NULL, 1, &argument, 0, NULL), BNNSGraphContextGetWorkspaceSize(c, NULL),
        BNNSGraphContextGetTensor(c, NULL, "x", true, &t));
    printf("%d %d %d\n", BNNSGraphContextSetWorkspaceAllocationCallback(c, NULL, NULL, 0, NULL),
        BNNSGraphContextSetOutputAllocationCallback(c, NULL, NULL, 0, NULL), BNNSGraphContextSetMessageLogMask(c, 0));
    BNNSGraphContextDestroy(c);
}

static const struct { const char *name; void (*run)(void); } sections[] = {
    {"descriptors", test_descriptors}, {"convert", test_convert}, {"activation", test_activation}, {"activation2", test_activation2},
    {"copy", test_copy},
    {"tile", test_tile},
    {"gather", test_gather},
    {"shuffle", test_shuffle},
    {"compare", test_compare},
    {"topk", test_topk},
    {"matmul", test_matmul},
    {"contraction", test_contraction},
    {"arithmetic", test_arithmetic},
    {"arithmetic2", test_arithmetic2},
    {"reduction", test_reduction},
    {"dense", test_dense},
    {"convolution", test_convolution},
    {"convolution2", test_convolution2},
    {"pooling", test_pooling},
    {"normalization", test_normalization},
    {"padding", test_padding},
    {"permute", test_permute},
    {"embedding", test_embedding},
    {"dropout", test_dropout},
    {"resize", test_resize},
    {"cropresize", test_cropresize},
    {"loss", test_loss},
    {"yolo", test_yolo},
    {"optimizer", test_optimizer},
    {"clip", test_clip},
    {"random", test_random},
    {"lstm", test_lstm},
    {"attention", test_attention},
    {"quantization", test_quantization},
    {"neighbors", test_neighbors},
    {"sparse", test_sparse},
    {"fused", test_fused},
    {"graph", test_graph},
};

int main(int argc, char **argv) {
    Dl_info info = {0};
    dladdr((const void *)BNNSFilterApply, &info);
    printf("libBNNS: %s\n", info.dli_fname);
    if (getenv("UNBUFFERED")) setvbuf(stdout, NULL, _IONBF, 0);
    for (size_t i = 0; i < COUNT(sections); i++) {
        bool run = argc < 2;
        for (int k = 1; k < argc; k++) run |= !strcmp(argv[k], sections[i].name);
        if (!run) continue;
        printf("== %s\n", sections[i].name);
        sections[i].run();
    }
    return 0;
}
