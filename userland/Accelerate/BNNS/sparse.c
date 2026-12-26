/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Sparse weights of fully connected layers. The packed form is this library's own: a header, a
 * bit per weight in rows of outputs, and the weights that aren't 0. A layer unpacks them. */
#include "internal.h"

enum { MAGIC = 0x46535057 };
typedef struct {
    uint32_t magic, inputs, outputs, count;
} Header;

typedef struct {
    size_t inputs, outputs;
    bool columns; /* column major */
    uint32_t type;
} Shape;

static bool shape(const Desc *d, uint32_t type, Shape *s) {
    if (!d) return false;
    s->columns = d->layout == BNNSDataLayoutColumnMajorMatrix;
    if (!s->columns && d->layout != BNNSDataLayoutRowMajorMatrix) return false;
    s->inputs = d->size[s->columns], s->outputs = d->size[!s->columns];
    s->type = type;
    return s->inputs && s->outputs && s->inputs <= UINT32_MAX && s->outputs <= UINT32_MAX;
}

static size_t bits_size(size_t inputs, size_t outputs) { return (inputs * outputs + 31) / 32 * 4; }

/* Packs outputs rows of inputs floats. As in macOS it is an error if that saves nothing. */
static int pack(const Shape *s, const float *dense, Desc *out, void *workspace, size_t workspace_size, const BNNSFilterParameters *params) {
    size_t n = s->inputs * s->outputs, count = 0, bytes = bn_type_size(s->type);
    if (workspace && workspace_size < 2 * n * bytes) return BN_FAIL;
    for (size_t i = 0; i < n; i++) count += dense[i] != 0;
    size_t size = sizeof(Header) + bits_size(s->inputs, s->outputs) + count * bytes;
    if (!count || size > n * bytes || count > UINT32_MAX) return BN_FAIL;
    void *data = out->data;
    if (!data && ((params && params->alloc_memory ? params->alloc_memory : posix_memalign)(&data, 64, size) || !data)) return BN_FAIL;
    *(Header *)data = (Header){MAGIC, (uint32_t)s->inputs, (uint32_t)s->outputs, (uint32_t)count};
    uint8_t *bits = (uint8_t *)data + sizeof(Header), *values = bits + bits_size(s->inputs, s->outputs);
    memset(bits, 0, (size_t)(values - bits));
    for (size_t i = 0, k = 0; i < n; i++)
        if (dense[i] != 0) {
            bits[i / 8] |= (uint8_t)(1 << i % 8);
            bn_put(s->type, values, k++, dense[i], 1, 0);
        }
    memset(out, 0, sizeof *out);
    out->layout = BNNSDataLayoutFullyConnectedSparse;
    out->stride[0] = size;
    out->data = data;
    out->data_type = s->type;
    return 0;
}

size_t bn_packed_size(const Desc *w) {
    const Header *h = w->data;
    if (!h || h->magic != MAGIC) return 0;
    return sizeof(Header) + bits_size(h->inputs, h->outputs) + h->count * bn_type_size(w->data_type);
}

/* The weights as a dense row-major matrix, to be freed. */
bool bn_unpack(const Desc *w, size_t inputs, size_t outputs, Desc *dense) {
    const Header *h = w->data;
    size_t bytes = bn_type_size(w->data_type);
    if (!h || h->magic != MAGIC || h->inputs != inputs || h->outputs != outputs || !bytes) return false;
    uint8_t *p = calloc(inputs * outputs, bytes);
    if (!p) return false;
    const uint8_t *bits = (const uint8_t *)(h + 1), *values = bits + bits_size(inputs, outputs);
    for (size_t i = 0, k = 0; i < inputs * outputs && k < h->count; i++)
        if (bits[i / 8] >> i % 8 & 1) memcpy(p + i * bytes, values + k++ * bytes, bytes);
    *dense = (Desc){.layout = BNNSDataLayoutRowMajorMatrix, .size = {inputs, outputs}, .data = p, .data_type = w->data_type};
    return true;
}

static bool index_list(const Desc *d, View *v) {
    return d && d->data && bn_view(d, v) && bn_is_int(v->type) && v->type != BNNSDataTypeBoolean;
}

int BNNSNDArrayFullyConnectedSparsifySparseCOO(const BNNSNDArrayDescriptor *in_dense_shape, const BNNSNDArrayDescriptor *in_indices,
    const BNNSNDArrayDescriptor *in_values, BNNSNDArrayDescriptor *out, const BNNSSparsityParameters *sparse_params, const size_t batch_size,
    void *workspace, const size_t workspace_size, const BNNSFilterParameters *filter_params) {
    Shape s;
    View at, v;
    if (!in_values || !in_values->data || !out || !bn_is_float(in_values->data_type) || !shape(in_dense_shape, in_values->data_type, &s) || !index_list(in_indices, &at)
        || !bn_view(in_values, &v) || at.rank != 2) return BN_FAIL;
    size_t count = bn_count(&v), step = 0;
    /* Pairs lie together, whichever axis of the list counts them. */
    for (int k = 0; k < 2; k++) if (at.n[k] == 2 && at.n[!k] == count && at.s[k] == 1) step = at.s[!k];
    float *dense = step && v.rank == 1 ? calloc(s.inputs * s.outputs, sizeof(float)) : NULL;
    if (!dense) return BN_FAIL;
    int r = 0;
    for (size_t i = 0; !r && i < count; i++) {
        int64_t a = bn_get_int(at.type, at.p, i * step), b = bn_get_int(at.type, at.p, i * step + 1);
        int64_t input = s.columns ? b : a, output = s.columns ? a : b;
        if (input < 0 || (size_t)input >= s.inputs || output < 0 || (size_t)output >= s.outputs) r = BN_FAIL;
        else dense[(size_t)output * s.inputs + (size_t)input] = bn_vget(&v, i * v.s[0]);
    }
    if (!r) r = pack(&s, dense, out, workspace, workspace_size, filter_params);
    free(dense);
    return r;
}

int BNNSNDArrayFullyConnectedSparsifySparseCSR(const BNNSNDArrayDescriptor *in_dense_shape, const BNNSNDArrayDescriptor *in_column_indices,
    const BNNSNDArrayDescriptor *in_row_starts, const BNNSNDArrayDescriptor *in_values, BNNSNDArrayDescriptor *out,
    const BNNSSparsityParameters *sparse_params, const size_t batch_size, void *workspace, const size_t workspace_size,
    const BNNSFilterParameters *filter_params) {
    Shape s;
    View column, start, v;
    if (!in_values || !in_values->data || !out || !bn_is_float(in_values->data_type) || !shape(in_dense_shape, in_values->data_type, &s) || !index_list(in_column_indices, &column)
        || !index_list(in_row_starts, &start) || !bn_view(in_values, &v) || v.rank != 1) return BN_FAIL;
    size_t count = bn_count(&v);
    if (bn_count(&column) != count || bn_count(&start) != s.outputs + 1) return BN_FAIL;
    float *dense = calloc(s.inputs * s.outputs, sizeof(float));
    if (!dense) return BN_FAIL;
    int r = 0;
    for (size_t o = 0; !r && o < s.outputs; o++) {
        int64_t from = bn_get_int(start.type, start.p, o * start.s[0]), to = bn_get_int(start.type, start.p, (o + 1) * start.s[0]);
        if (from < 0 || to < from || (size_t)to > count) r = BN_FAIL;
        for (int64_t i = from; !r && i < to; i++) {
            int64_t input = bn_get_int(column.type, column.p, (size_t)i * column.s[0]);
            if (input < 0 || (size_t)input >= s.inputs) r = BN_FAIL;
            else dense[o * s.inputs + (size_t)input] = bn_vget(&v, (size_t)i * v.s[0]);
        }
    }
    if (!r) r = pack(&s, dense, out, workspace, workspace_size, filter_params);
    free(dense);
    return r;
}

/* The two below are exported by macOS without a declaration; their siblings show how they are called. */

int BNNSNDArrayFullyConnectedSparsify(const BNNSNDArrayDescriptor *in, BNNSNDArrayDescriptor *out, const BNNSSparsityParameters *sparse_params,
    const size_t batch_size, void *workspace, const size_t workspace_size, const BNNSFilterParameters *filter_params) {
    Shape s;
    View v;
    if (!in || !in->data || !out || !(bn_is_float(in->data_type) || in->data_type == BNNSDataTypeInt8) || !shape(in, in->data_type, &s) || !bn_view(in, &v)) return BN_FAIL;
    float *dense = malloc(s.inputs * s.outputs * sizeof(float));
    if (!dense) return BN_FAIL;
    for (size_t o = 0; o < s.outputs; o++)
        for (size_t i = 0; i < s.inputs; i++) dense[o * s.inputs + i] = bn_vget(&v, i * v.s[s.columns] + o * v.s[!s.columns]);
    int r = pack(&s, dense, out, workspace, workspace_size, filter_params);
    free(dense);
    return r;
}

int BNNSDirectApplyFullyConnectedBatch(const BNNSLayerParametersFullyConnected *layer_params, const BNNSFilterParameters *filter_params,
    size_t batch_size, size_t input_stride, size_t output_stride) {
    if (!layer_params || !layer_params->i_desc.data) return BN_FAIL;
    BNNSFilter f = BNNSFilterCreateLayerFullyConnected(layer_params, filter_params);
    if (!f) return BN_FAIL;
    int r = BNNSFilterApplyBatch(f, batch_size, layer_params->i_desc.data, input_stride, layer_params->o_desc.data, output_stride);
    BNNSFilterDestroy(f);
    return r;
}
