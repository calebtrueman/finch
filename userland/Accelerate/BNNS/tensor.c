/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Moving a tensor's elements about: copy, transpose, tile, gather, scatter, shuffle and band part;
 * and comparing, and finding the largest. */
#include "internal.h"

/* The conversions BNNSCopy makes: between floats, float to int32, any type to float32 and
 * integers to wider ones of the same signedness. */
bool bn_convertible(uint32_t from, uint32_t to) {
    if (!bn_type_size(from) || !bn_type_size(to)) return false;
    if (from == to || to == BN_F32) return true;
    if (from == BNNSDataTypeBoolean) return false;
    if (from == BNNSDataTypeInt32 && bn_is_float(to)) return true;
    if (bn_is_float(from)) return bn_is_float(to) || to == BNNSDataTypeInt32 || (from == BN_F32 && to == BNNSDataTypeBoolean);
    uint32_t sign = BNNSDataTypeIntBit | BNNSDataTypeUIntBit;
    return (from & sign) == (to & sign) && bn_type_size(to) > bn_type_size(from);
}

static void put_int(uint32_t type, void *p, size_t i, int64_t x) {
    switch (bn_type_size(type)) {
    case 1: ((int8_t *)p)[i] = (int8_t)x; break;
    case 2: ((int16_t *)p)[i] = (int16_t)x; break;
    case 4: ((int32_t *)p)[i] = (int32_t)x; break;
    default: ((int64_t *)p)[i] = x; break;
    }
}

static void move(const View *to, size_t o, const View *from, size_t i) {
    if (from->type == to->type) {
        size_t bytes = bn_type_size(to->type);
        memcpy(to->p + o * bytes, from->p + i * bytes, bytes);
    } else if (bn_is_float(from->type) || bn_is_float(to->type)) {
        /* to an integer, macOS truncates here and rounds in the conversion layer */
        float x = bn_vget(from, i);
        bn_vput(to, o, bn_is_int(to->type) ? truncf(x) : x);
    } else {
        put_int(to->type, to->p, o, bn_get_int(from->type, from->p, i));
    }
}

/* to[i] = from[i] over to's sizes; like macOS, `from`'s own sizes don't matter. */
int bn_copy(const View *to, const View *from) {
    if (!to->p || !from->p) return BN_FAIL;
    if (!bn_convertible(from->type, to->type)) return BN_UNSUPPORTED;
    if (!bn_count(to)) return 0;
    size_t idx[BN_RANK] = {0};
    do move(to, bn_off(to, idx), from, bn_off(from, idx));
    while (bn_next(idx, to->n, to->rank));
    return 0;
}

static bool matrix_layout(uint32_t layout) { return layout == BNNSDataLayoutRowMajorMatrix; }

int BNNSCopy(BNNSNDArrayDescriptor *dest, const BNNSNDArrayDescriptor *src, const BNNSFilterParameters *params) {
    View to, from;
    if (!bn_view(dest, &to) || !bn_view(src, &from) || to.rank != from.rank) return BN_FAIL;
    if (matrix_layout(dest->layout) != matrix_layout(src->layout)) {
        uint32_t other = matrix_layout(dest->layout) ? src->layout : dest->layout;
        if (other == BNNSDataLayoutColumnMajorMatrix || bn_first_major(other)) return BN_UNSUPPORTED;
    }
    return bn_copy(&to, &from);
}

int BNNSTranspose(BNNSNDArrayDescriptor *dest, const BNNSNDArrayDescriptor *src, size_t axis0, size_t axis1,
    const BNNSFilterParameters *params) {
    View to, from;
    if (!bn_view(dest, &to) || !bn_view(src, &from) || to.rank != from.rank) return BN_FAIL;
    if (axis0 >= (size_t)from.rank || axis1 >= (size_t)from.rank) return BN_FAIL;
    size_t n = from.n[axis0], s = from.s[axis0];
    from.n[axis0] = from.n[axis1];
    from.s[axis0] = from.s[axis1];
    from.n[axis1] = n;
    from.s[axis1] = s;
    if (!bn_same_sizes(&to, &from)) return BN_UNSUPPORTED;
    return bn_copy(&to, &from);
}

/* Tiling */

/* macOS tiles contiguous first-major tensors as if they were last-major (though not their
 * gradients, nor strided ones). */
static void as_last_major(View *v) {
    size_t stride = 1;
    for (int k = 0; k < v->rank; k++) {
        v->s[k] = stride;
        stride *= v->n[k];
    }
}

int BNNSTile(const BNNSNDArrayDescriptor *input, BNNSNDArrayDescriptor *output, const BNNSFilterParameters *params) {
    View from, to;
    if (!bn_view_rows(input, &from) || !bn_view_rows(output, &to) || from.rank != to.rank) return BN_FAIL;
    if (!from.p || !to.p || from.type != to.type || !bn_type_size(to.type) || !bn_count(&to)) return BN_FAIL;
    if (bn_contiguous(&from) && bn_contiguous(&to) && input->layout == output->layout) {
        as_last_major(&from);
        as_last_major(&to);
    }
    for (int k = 0; k < to.rank; k++)
        if (!from.n[k] || to.n[k] % from.n[k]) return BN_FAIL;
    size_t idx[BN_RANK] = {0};
    do {
        size_t i = 0;
        for (int k = 0; k < to.rank; k++) i += idx[k] % from.n[k] * from.s[k];
        move(&to, bn_off(&to, idx), &from, i);
    } while (bn_next(idx, to.n, to.rank));
    return 0;
}

int BNNSTileBackward(BNNSNDArrayDescriptor *in_delta, const BNNSNDArrayDescriptor *out_delta, const BNNSFilterParameters *params) {
    View dx, dy;
    if (!bn_view(in_delta, &dx) || !bn_view(out_delta, &dy) || dx.rank != dy.rank || !dx.p || !dy.p) return BN_FAIL;
    if (!bn_is_float(dx.type) || !bn_is_float(dy.type)) return BN_FAIL;
    for (int k = 0; k < dy.rank; k++)
        if (!dx.n[k] || dy.n[k] % dx.n[k]) return BN_FAIL;
    if (!bn_count(&dy)) return 0;
    float *sum = calloc(bn_count(&dx), sizeof(float));
    if (!sum) return BN_FAIL;
    size_t idx[BN_RANK] = {0};
    do {
        size_t i = 0;
        for (int k = dy.rank - 1; k >= 0; k--) i = i * dx.n[k] + idx[k] % dx.n[k];
        sum[i] += bn_vget(&dy, bn_off(&dy, idx));
    } while (bn_next(idx, dy.n, dy.rank));
    bn_store_delta(in_delta, &dx, sum);
    free(sum);
    return 0;
}

/* Gather and scatter */

enum { BAD_FUNCTION = -1001, BAD_LAYOUT = -1002, BAD_SHAPE = -1003, BAD_TYPE = -1004, BAD_INDEX = -1005 };

/* As a C cast of a float: truncated, saturated to 32 or 64 bits and cut to fewer. */
static void cast(const View *to, size_t o, float x) {
    switch (to->type) {
    case BNNSDataTypeInt8: case BNNSDataTypeUInt8: case BNNSDataTypeInt16: case BNNSDataTypeUInt16: case BNNSDataTypeBoolean: {
        int32_t whole;
        bn_put(BNNSDataTypeInt32, &whole, 0, truncf(x), 1, 0);
        put_int(to->type, to->p, o, whole);
        break;
    }
    default: bn_put(to->type, to->p, o, bn_is_float(to->type) ? x : truncf(x), 1, 0); break;
    }
}

static void accumulate(const View *to, size_t o, const View *from, size_t i, bool sum) {
    if (from->type == to->type && !sum) move(to, o, from, i);
    else if (from->type == to->type && !bn_is_float(to->type))
        put_int(to->type, to->p, o, bn_get_int(to->type, to->p, o) + bn_get_int(from->type, from->p, i));
    else cast(to, o, bn_get(from->type, from->p, i, 1, 0) + (sum ? bn_get(to->type, to->p, o, 1, 0) : 0));
}

/* An index into n elements, where negative ones count from the end. */
static bool index_at(const View *index, size_t i, size_t n, size_t *at) {
    int64_t x = bn_get_int(index->type, index->p, i);
    if (x < 0) x += (int64_t)n;
    *at = (size_t)x;
    return x >= 0 && (uint64_t)x < n;
}

static int three_views(const Desc *many, const Desc *few, const Desc *index, View *m, View *f, View *i) {
    if (!bn_view_rows(many, m) || !bn_view_rows(few, f) || !bn_view_rows(index, i)) return BAD_LAYOUT;
    if (!bn_is_int(i->type) || !bn_type_size(m->type) || !bn_type_size(f->type)) return BAD_TYPE;
    return m->p && f->p && i->p ? 0 : BN_FAIL;
}

/* `many` is the tensor the indices point into, `few` the one shaped like them. */
static int along_axis(size_t axis, const Desc *many_desc, const Desc *few_desc, const Desc *index_desc, bool gather, bool sum) {
    View many, few, index;
    int error = three_views(many_desc, few_desc, index_desc, &many, &few, &index);
    if (error) return error;
    bool line = index.rank == 1;
    if (many.rank != few.rank) return BAD_SHAPE;
    if (axis >= (size_t)many.rank) return line ? BAD_SHAPE : BAD_INDEX;
    if (line ? index.n[0] != few.n[axis] : !bn_same_sizes(&index, &few)) return BAD_SHAPE;
    for (int k = 0; k < many.rank; k++)
        if ((size_t)k != axis && many.n[k] != few.n[k]) return BAD_SHAPE;
    if (!bn_count(&few)) return 0;
    size_t idx[BN_RANK] = {0};
    do {
        size_t at, f = bn_off(&few, idx), m = 0;
        if (!index_at(&index, line ? idx[axis] * index.s[0] : bn_off(&index, idx), many.n[axis], &at)) return BAD_INDEX;
        for (int k = 0; k < many.rank; k++) m += ((size_t)k == axis ? at : idx[k]) * many.s[k];
        if (gather) accumulate(&few, f, &many, m, false);
        else accumulate(&many, m, &few, f, sum);
    } while (bn_next(idx, few.n, few.rank));
    return 0;
}

int BNNSGather(size_t axis, const BNNSNDArrayDescriptor *input, const BNNSNDArrayDescriptor *indices,
    BNNSNDArrayDescriptor *output, const BNNSFilterParameters *params) {
    return along_axis(axis, input, output, indices, true, false);
}

int BNNSScatter(size_t axis, BNNSReduceFunction op, const BNNSNDArrayDescriptor *input,
    const BNNSNDArrayDescriptor *indices, BNNSNDArrayDescriptor *output, const BNNSFilterParameters *params) {
    if (op != BNNSReduceFunctionNone && op != BNNSReduceFunctionSum) return BAD_FUNCTION;
    return along_axis(axis, output, input, indices, false, op == BNNSReduceFunctionSum);
}

/* The last axis of `index` holds the leading coordinates of an element or slice of `many`. */
static int by_vectors(const Desc *many_desc, const Desc *few_desc, const Desc *index_desc, bool gather, bool sum) {
    View many, few, index;
    int error = three_views(many_desc, few_desc, index_desc, &many, &few, &index);
    if (error) return error;
    int outer = index.rank - 1, known = (int)index.n[outer], slice = many.rank - known;
    if (index.n[outer] > (size_t)many.rank || few.rank != outer + slice) return BAD_SHAPE;
    for (int k = 0; k < few.rank; k++)
        if (few.n[k] != (k < outer ? index.n[k] : many.n[known + k - outer])) return BAD_SHAPE;
    if (!bn_count(&few)) return 0;
    size_t idx[BN_RANK] = {0};
    do {
        size_t v = 0, m = 0, f = bn_off(&few, idx), at;
        for (int k = 0; k < outer; k++) v += idx[k] * index.s[k];
        for (int k = 0; k < known; k++) {
            if (!index_at(&index, v + (size_t)k * index.s[outer], many.n[k], &at)) return BAD_INDEX;
            m += at * many.s[k];
        }
        for (int k = 0; k < slice; k++) m += idx[outer + k] * many.s[known + k];
        if (gather) accumulate(&few, f, &many, m, false);
        else accumulate(&many, m, &few, f, sum);
    } while (bn_next(idx, few.n, few.rank));
    return 0;
}

int BNNSGatherND(const BNNSNDArrayDescriptor *input, const BNNSNDArrayDescriptor *indices, BNNSNDArrayDescriptor *output,
    const BNNSFilterParameters *params) {
    return by_vectors(input, output, indices, true, false);
}

int BNNSScatterND(BNNSReduceFunction op, const BNNSNDArrayDescriptor *input, const BNNSNDArrayDescriptor *indices,
    BNNSNDArrayDescriptor *output, const BNNSFilterParameters *params) {
    if (op != BNNSReduceFunctionNone && op != BNNSReduceFunctionSum) return BAD_FUNCTION;
    return by_vectors(output, input, indices, false, op == BNNSReduceFunctionSum);
}

/* Shuffles */

int BNNSShuffle(const BNNSShuffleType type, const BNNSNDArrayDescriptor *input, BNNSNDArrayDescriptor *output,
    const BNNSFilterParameters *params) {
    View in, out;
    if (!bn_view(input, &in) || !bn_view(output, &out) || !in.p || !out.p || type > BNNSShuffleTypeSpaceToDepthNCHW) return BN_FAIL;
    if (in.type != out.type || in.rank != out.rank || in.rank < 3 || in.rank > 5) return BN_FAIL;
    if (input->layout != output->layout || !(input->layout & 0x8000)) return BN_FAIL;
    bool up = type == BNNSShuffleTypePixelShuffleNCHW || type == BNNSShuffleTypeDepthToSpaceNCHW;
    bool pixel = type == BNNSShuffleTypePixelShuffleNCHW || type == BNNSShuffleTypePixelUnshuffleNCHW;
    /* `deep` has r * r times the channels, `wide` r times the width and height */
    const View *deep = up ? &in : &out, *wide = up ? &out : &in;
    bool first = bn_first_major(input->layout);
    int w = first ? in.rank - 1 : 0, h = first ? w - 1 : 1, c = first ? w - 2 : 2;
    size_t r = deep->n[w] ? wide->n[w] / deep->n[w] : 0;
    if (!r || wide->n[w] != r * deep->n[w] || wide->n[h] != r * deep->n[h] || deep->n[c] != r * r * wide->n[c]) return BN_FAIL;
    for (int k = 0; k < in.rank; k++)
        if (k != w && k != h && k != c && in.n[k] != out.n[k]) return BN_FAIL;
    if (!bn_count(wide)) return 0;
    size_t idx[BN_RANK] = {0}, from[BN_RANK], channels = wide->n[c];
    do {
        memcpy(from, idx, sizeof from);
        size_t part = idx[h] % r * r + idx[w] % r;
        from[h] = idx[h] / r;
        from[w] = idx[w] / r;
        from[c] = pixel ? idx[c] * r * r + part : part * channels + idx[c];
        size_t d = bn_off(deep, from), x = bn_off(wide, idx);
        if (up) move(&out, x, &in, d);
        else move(&out, d, &in, x);
    } while (bn_next(idx, wide->n, wide->rank));
    return 0;
}

int BNNSBandPart(const int num_lower, const int num_upper, const BNNSNDArrayDescriptor *input,
    BNNSNDArrayDescriptor *output, const BNNSFilterParameters *params) {
    View in, out;
    if (!bn_view(input, &in) || !bn_view(output, &out) || !in.p || !out.p) return BN_FAIL;
    if (in.type != out.type || in.rank < 2 || !bn_same_sizes(&in, &out) || input->layout != output->layout) return BN_FAIL;
    if (!bn_contiguous(&in) || !bn_contiguous(&out)) return BN_FAIL;
    if (!bn_count(&in)) return 0;
    bool first = bn_first_major(input->layout);
    int column = first ? in.rank - 1 : 0, row = first ? column - 1 : 1;
    size_t idx[BN_RANK] = {0}, bytes = bn_type_size(in.type);
    do {
        ssize_t below = (ssize_t)idx[row] - (ssize_t)idx[column];
        size_t o = bn_off(&out, idx);
        if ((num_lower < 0 || below <= num_lower) && (num_upper < 0 || -below <= num_upper)) move(&out, o, &in, bn_off(&in, idx));
        else memset(out.p + o * bytes, 0, bytes);
    } while (bn_next(idx, in.n, in.rank));
    return 0;
}

/* Comparison */

/* -1, 0 or 1, or 2 when either is NaN */
static int order(const View *a, size_t i, const View *b, size_t j) {
    if (bn_is_float(a->type)) {
        float x = bn_get(a->type, a->p, i, 1, 0), y = bn_get(b->type, b->p, j, 1, 0);
        return x != x || y != y ? 2 : (x > y) - (x < y);
    }
    int64_t x = bn_get_int(a->type, a->p, i), y = bn_get_int(b->type, b->p, j);
    return (x > y) - (x < y);
}

int BNNSCompareTensor(const BNNSNDArrayDescriptor *in0, const BNNSNDArrayDescriptor *in1, BNNSRelationalOperator op,
    BNNSNDArrayDescriptor *out) {
    View a, b, o;
    if (!in0 || !in1 || !out) return BN_FAIL;
    if (!bn_view(in0, &a) || !bn_view(in1, &b) || !bn_view(out, &o)) return BN_FAIL;
    if (a.type != b.type || o.type != BNNSDataTypeBoolean) return BN_FAIL;
    if (a.rank != o.rank || b.rank != o.rank || !a.p || !b.p || !o.p) return BN_FAIL;
    bool logical = a.type == BNNSDataTypeBoolean;
    if (logical ? op != BNNSRelationalOperatorEqual && op < BNNSRelationalOperatorNotEqual
            : op > BNNSRelationalOperatorNotEqual || !(bn_is_float(a.type) || a.type == BNNSDataTypeInt32))
        return BN_FAIL;
    for (int k = 0; k < o.rank; k++) {
        if ((a.n[k] != o.n[k] && a.n[k] != 1) || (b.n[k] != o.n[k] && b.n[k] != 1)) return BN_FAIL;
        if (a.n[k] == 1) a.s[k] = 0;
        if (b.n[k] == 1) b.s[k] = 0;
    }
    if (!bn_count(&o)) return 0;
    size_t idx[BN_RANK] = {0};
    do {
        size_t i = bn_off(&a, idx), j = bn_off(&b, idx);
        bool r;
        if (logical) {
            bool x = a.p[i] != 0, y = b.p[j] != 0;
            switch (op) {
            case BNNSRelationalOperatorEqual: r = x == y; break;
            case BNNSRelationalOperatorLogicalAND: r = x && y; break;
            case BNNSRelationalOperatorLogicalOR: r = x || y; break;
            case BNNSRelationalOperatorLogicalNOT: r = !x; break;
            case BNNSRelationalOperatorLogicalNAND: r = !(x && y); break;
            case BNNSRelationalOperatorLogicalNOR: r = !(x || y); break;
            default: r = x != y; break;
            }
        } else {
            int c = order(&a, i, &b, j);
            switch (op) {
            case BNNSRelationalOperatorEqual: r = c == 0; break;
            case BNNSRelationalOperatorLess: r = c == -1; break;
            case BNNSRelationalOperatorLessEqual: r = c <= 0; break;
            case BNNSRelationalOperatorGreater: r = c == 1; break;
            case BNNSRelationalOperatorGreaterEqual: r = c == 0 || c == 1; break;
            default: r = c != 0; break;
            }
        }
        o.p[bn_off(&o, idx)] = r;
    } while (bn_next(idx, o.n, o.rank));
    return 0;
}

/* Top K */

typedef struct { double value; size_t at; } Entry;

static int descending(const void *a, const void *b) {
    const Entry *x = a, *y = b;
    bool nx = x->value != x->value, ny = y->value != y->value;
    if (nx != ny) return nx ? -1 : 1;
    if (x->value != y->value && !nx) return x->value > y->value ? -1 : 1;
    return x->at < y->at ? -1 : x->at > y->at;
}

enum { BAD_INDICES = -2, BAD_VALUES = -3 };

/* 1 if `v` is shaped as `in` but with n along the axis, 0 if not */
static bool cut(const View *in, size_t axis, size_t n, const View *v) {
    if (v->rank != in->rank) return false;
    for (int k = 0; k < in->rank; k++)
        if (v->n[k] != ((size_t)k == axis ? n : in->n[k])) return false;
    return true;
}

int BNNSDirectApplyTopK(size_t K, size_t axis, size_t batch_size, const BNNSNDArrayDescriptor *input,
    size_t input_batch_stride, BNNSNDArrayDescriptor *best_values, size_t best_values_batch_stride,
    BNNSNDArrayDescriptor *best_indices, size_t best_indices_batch_stride, const BNNSFilterParameters *params) {
    View in, best, where = {0};
    if (!bn_view_rows(input, &in) || !bn_view_rows(best_values, &best) || !in.p || !best.p) return BN_FAIL;
    if (!bn_is_float(in.type) && (!bn_is_int(in.type) || bn_type_size(in.type) > 4 || in.type == BNNSDataTypeUInt32)) return BN_FAIL;
    if (best.type != in.type || axis >= (size_t)in.rank) return BN_FAIL;
    if (!cut(&in, axis, K, &best)) return BAD_VALUES;
    if (!K) return BN_FAIL;
    if (best_indices) {
        uint32_t type = best_indices->data_type;
        if (type != BNNSDataTypeInt32 && type != BNNSDataTypeUInt16) return BN_FAIL;
        if (!bn_view_rows(best_indices, &where) || !cut(&in, axis, K, &where)) return BAD_INDICES;
    }
    if (!bn_count(&in)) return 0;
    size_t rest[BN_RANK], n = in.n[axis], found = K < n ? K : n;
    memcpy(rest, in.n, sizeof rest);
    rest[axis] = 1;
    Entry *entries = malloc(n * sizeof *entries);
    if (!entries) return BN_FAIL;
    for (size_t batch = 0; batch < batch_size; batch++) {
        size_t idx[BN_RANK] = {0};
        do {
            size_t i = bn_off(&in, idx) + batch * input_batch_stride, o = bn_off(&best, idx) + batch * best_values_batch_stride;
            for (size_t k = 0; k < n; k++) {
                size_t e = i + k * in.s[axis];
                entries[k] = (Entry){bn_is_float(in.type) ? (double)bn_vget(&in, e) : (double)bn_get_int(in.type, in.p, e), k};
            }
            qsort(entries, n, sizeof *entries, descending);
            for (size_t k = 0; k < found; k++) move(&best, o + k * best.s[axis], &in, i + entries[k].at * in.s[axis]);
            if (!where.p) continue;
            o = bn_off(&where, idx) + batch * best_indices_batch_stride;
            for (size_t k = 0; k < found; k++) put_int(where.type, where.p, o + k * where.s[axis], (int64_t)entries[k].at);
        } while (bn_next(idx, rest, in.rank));
    }
    free(entries);
    return 0;
}

int BNNSDirectApplyInTopK(size_t K, size_t axis, size_t batch_size, const BNNSNDArrayDescriptor *input,
    size_t input_batch_stride, const BNNSNDArrayDescriptor *test_indices, size_t test_indices_batch_stride,
    BNNSNDArrayDescriptor *output, size_t output_batch_stride, const BNNSFilterParameters *params) {
    View in, test, out;
    if (!bn_view_rows(input, &in) || !bn_view_rows(test_indices, &test) || !bn_view_rows(output, &out)) return BN_FAIL;
    if (!in.p || !test.p || !out.p || axis >= (size_t)in.rank) return BN_FAIL;
    if ((in.type != BN_F32 && in.type != BN_F16) || test.type != BNNSDataTypeInt32 || out.type != BNNSDataTypeBoolean) return BN_FAIL;
    /* the shape of the others is in's without the axis; a vector's is one element */
    size_t rest[BN_RANK], at[BN_RANK], shape[BN_RANK] = {1};
    int others = 0;
    for (int k = 0; k < in.rank; k++) {
        rest[k] = (size_t)k == axis ? 1 : in.n[k];
        if ((size_t)k != axis) shape[others++] = in.n[k];
    }
    if (!others) others = 1;
    if (test.rank != others || memcmp(test.n, shape, sizeof(size_t) * (size_t)others)) return BAD_INDICES;
    if (out.rank != others) return BAD_VALUES;
    if (!bn_same_sizes(&test, &out)) return BAD_INDICES;
    if (!bn_count(&in)) return 0;
    for (size_t batch = 0; batch < batch_size; batch++) {
        size_t idx[BN_RANK] = {0};
        do {
            memset(at, 0, sizeof at);
            for (int k = 0, j = 0; k < in.rank; k++)
                if ((size_t)k != axis) at[j++] = idx[k];
            size_t i = bn_off(&in, idx) + batch * input_batch_stride, larger = 0;
            int64_t wanted = bn_get_int(test.type, test.p, bn_off(&test, at) + batch * test_indices_batch_stride);
            bool found = wanted >= 0 && (size_t)wanted < in.n[axis];
            if (found) {
                float value = bn_vget(&in, i + (size_t)wanted * in.s[axis]);
                for (size_t k = 0; k < in.n[axis]; k++) larger += bn_vget(&in, i + k * in.s[axis]) > value;
            }
            out.p[bn_off(&out, at) + batch * output_batch_stride] = found && larger < K;
        } while (bn_next(idx, rest, in.rank));
    }
    return 0;
}
