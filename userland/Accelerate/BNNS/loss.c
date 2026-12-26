/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Loss layers. Each gives one loss per element, except the cross entropies over classes and
 * the cosine distance, then reduces them; the gradient of the reduced loss comes with it. */
#include "internal.h"

typedef struct {
    bn_filter base;
    BNNSLossFunction function;
    BNNSLossReductionFunction reduction;
    View in;
    uint32_t out_type;
    float smooth; /* or Huber's delta */
    BNNSLayerParametersLossYolo yolo;
} Loss;

#define LOG_EPSILON 1e-7f

static float softplus(float x) { return fmaxf(x, 0) + log1pf(expf(-fabsf(x))); }
static float sigmoid(float x) { return 1 / (1 + expf(-x)); }

/* From logits: the loss, and its slope. */
static float binary_entropy(float x, float label, float *slope) {
    *slope = sigmoid(x) - label;
    return softplus(x) - x * label;
}

static float huber(float error, float delta, float *slope) {
    float size = fabsf(error);
    *slope = size <= delta ? error : copysignf(delta, error);
    return size <= delta ? .5f * error * error : delta * (size - .5f * delta);
}

/* One element's loss and slope. */
static float element(const Loss *l, float x, float t, float *slope) {
    switch (l->function) {
    case BNNSLossFunctionSigmoidCrossEntropy: return binary_entropy(x, t * (1 - l->smooth) + l->smooth / 2, slope);
    case BNNSLossFunctionMeanSquareError: *slope = 2 * (x - t); return (x - t) * (x - t);
    case BNNSLossFunctionHuber: return huber(x - t, l->smooth, slope);
    case BNNSLossFunctionLog: {
        float p = x + LOG_EPSILON, q = 1 - x + LOG_EPSILON;
        *slope = (p - t) / (p * q);
        return -t * logf(p) - (1 - t) * logf(q);
    }
    case BNNSLossFunctionCosineDistance: *slope = -t; return t * x;
    case BNNSLossFunctionHinge: {
        float sign = 2 * t - 1;
        *slope = t == 1 ? (x <= 1 ? -1 : 0) : x >= -1 ? 1 : 0;
        return fmaxf(0, 1 - sign * x);
    }
    case BNNSLossFunctionMeanAbsoluteError: *slope = x >= t ? 1 : -1; return fabsf(x - t);
    default: *slope = t ? -t / x : 0; return -t * logf(x); /* categorical, of probabilities */
    }
}

/* Cross entropy of one set of classes, `step` apart. */
static float softmax_entropy(const float *x, const float *t, const float *w, float *slope, size_t classes, size_t step, float smooth) {
    float top = -INFINITY, sum = 0, loss = 0;
    for (size_t c = 0; c < classes; c++) top = fmaxf(top, x[c * step]);
    for (size_t c = 0; c < classes; c++) sum += expf(x[c * step] - top);
    for (size_t c = 0; c < classes; c++) {
        float log_p = x[c * step] - top - logf(sum), label = t[c * step] * (1 - smooth) + smooth / (float)classes;
        loss -= label * log_p * w[c * step];
        slope[c * step] = (expf(log_p) - label) * w[c * step];
    }
    return loss;
}

/* YOLO */

static float shape_iou(float w1, float h1, float w2, float h2) {
    float both = fminf(w1, w2) * fminf(h1, h2);
    return both / (w1 * h1 + w2 * h2 - both);
}

/* The overlap of two ranges given by centre and length. */
static float overlap(float a, float an, float b, float bn) {
    return fmaxf(0, fminf(a + an / 2, b + bn / 2) - fmaxf(a - an / 2, b - bn / 2));
}

/* One input's loss, adding to its gradient, or (dx NULL) only the count of its objects. The
 * anchors whose shape fits a cell's object better than object_minimum_iou have it, or else
 * the ones that fit it best. */
static float yolo(const BNNSLayerParametersLossYolo *p, const float *x, const float *t, float *dx, size_t *objects) {
    size_t anchors = p->number_of_anchor_boxes, size = p->anchor_box_size, cells = p->number_of_grid_columns * p->number_of_grid_rows;
    float loss = 0, delta = p->huber_delta ? p->huber_delta : 1, each = dx ? 1 / (float)*objects : 0;
    for (size_t cell = 0; cell < cells; cell++, x += anchors * size, t += anchors * size, dx = dx ? dx + anchors * size : NULL) {
        float best = 0;
        bool full = t[4] == 1; /* the first anchor's truth stands for the cell's */
        for (size_t a = 0; full && a < anchors; a++)
            best = fmaxf(best, shape_iou(t[2], t[3], p->anchors_data[2 * a], p->anchors_data[2 * a + 1]));
        for (size_t a = 0; a < anchors; a++) {
            const float *box = x + a * size, *truth = t + a * size, *shape = p->anchors_data + 2 * a;
            float iou = full ? shape_iou(t[2], t[3], shape[0], shape[1]) : 0, slope;
            bool object = full && (iou > p->object_minimum_iou || (iou == best && !(best > p->object_minimum_iou)));
            if (!dx) {
                *objects += object;
                continue;
            }
            float *d = dx + a * size;
            if (!object) {
                if (full && !(iou < p->no_object_maximum_iou)) continue;
                loss += p->scale_no_object * binary_entropy(box[4], 0, &slope) / (float)cells;
                d[4] = p->scale_no_object * slope / (float)cells;
                continue;
            }
            float predicted[4];
            for (int k = 0; k < 2; k++) {
                float s = predicted[k] = sigmoid(box[k]);
                loss += p->scale_xy * each * (s - t[k]) * (s - t[k]);
                d[k] = p->scale_xy * each * 2 * (s - t[k]) * s * (1 - s);
            }
            for (int k = 2; k < 4; k++) {
                predicted[k] = expf(box[k]) * shape[k - 2];
                loss += p->scale_wh * each * .5f * huber(box[k] - logf(t[k] / shape[k - 2] + 1e-5f), delta, &slope);
                d[k] = p->scale_wh * each * .5f * slope;
            }
            float confidence = truth[4];
            if (p->rescore) {
                float both = overlap(predicted[0], predicted[2], t[0], t[2]) * overlap(predicted[1], predicted[3], t[1], t[3]);
                confidence = both / (predicted[2] * predicted[3] + t[2] * t[3] - both);
            }
            if (iou > p->object_minimum_iou && iou < p->no_object_maximum_iou) confidence = 0; /* in both ranges */
            loss += p->scale_object * binary_entropy(box[4], confidence, &slope) / (float)cells;
            d[4] = p->scale_object * slope / (float)cells;
            size_t classes = size - 5;
            float top = -INFINITY, sum = 0;
            for (size_t c = 0; c < classes; c++) top = fmaxf(top, box[5 + c]);
            for (size_t c = 0; c < classes; c++) sum += expf(box[5 + c] - top);
            for (size_t c = 0; c < classes; c++) {
                float log_p = box[5 + c] - top - logf(sum);
                loss -= p->scale_classification * each * truth[5 + c] * log_p;
                d[5 + c] = p->scale_classification * each * (expf(log_p) - truth[5 + c]);
            }
        }
    }
    return loss;
}

/* All of a batch, contiguous: the losses, laid out as the unreduced output, or the reduced one;
 * and the gradient, times dy's elements if there are any. */
typedef struct {
    float *x, *t, *w, *dx, *out;
    size_t count, losses; /* per input: elements, and unreduced losses */
} Work;

static bool loss_run(const Loss *l, Work *k, size_t batch, size_t given, const Desc *dy, size_t dy_stride) {
    size_t n = k->count;
    if (l->function == BNNSLossFunctionYolo) {
        size_t objects = 0;
        for (size_t b = 0; b < batch; b++) yolo(&l->yolo, k->x + b * n, k->t + b * n, NULL, &objects);
        for (size_t b = 0; b < batch; b++) k->out[0] += yolo(&l->yolo, k->x + b * n, k->t + b * n, k->dx + b * n, &objects);
        return true; /* macOS doesn't use dy here either */
    }
    bool classes = l->function == BNNSLossFunctionSoftmaxCrossEntropy, cosine = l->function == BNNSLossFunctionCosineDistance;
    bool none = l->reduction == BNNSLossReductionNone;
    double sum = 0, weights = 0, used = 0;
    for (size_t b = 0; b < batch; b++) {
        const float *x = k->x + b * n, *t = k->t + b * n, *w = k->w + b * n;
        float *dx = k->dx + b * n, *out = k->out + b * k->losses;
        double total = 0;
        if (classes) {
            for (size_t i = 0; i < k->losses; i++)
                total += out[i] = softmax_entropy(x + i, t + i, w + i, dx + i, n / k->losses, k->losses, l->smooth);
        } else {
            memset(out, 0, k->losses * sizeof *out);
            for (size_t i = 0; i < n; i++) {
                float one = w[i] * element(l, x[i], t[i], &dx[i]);
                dx[i] *= w[i];
                out[i % k->losses] += one;
                total += one;
            }
        }
        sum += cosine ? 1 - total : total;
    }
    for (size_t i = 0; i < batch * n; i++) weights += k->w[i], used += k->w[i] != 0;
    /* What macOS divides by: classes and cosine distances count once per input in the loss,
     * but the gradient of either mean is divided by the unreduced losses; and a weight for
     * every element is counted once per element more in the others' weighted mean. */
    bool whole = given == batch * n && given > 1, single = classes || cosine;
    double divide = 1, slopes = 1;
    if (l->reduction == BNNSLossReductionMean || l->reduction == BNNSLossReductionWeightedMean)
        slopes = (double)(batch * (cosine ? 1 : l->function == BNNSLossFunctionCategoricalCrossEntropy ? n : k->losses));
    if (l->reduction == BNNSLossReductionMean) divide = (double)(single ? batch : batch * n);
    if (l->reduction == BNNSLossReductionWeightedMean) divide = single == whole ? weights : single ? weights / (double)n : weights * (double)n;
    if (l->reduction == BNNSLossReductionNonZeroWeightMean) divide = whole ? used : used ? (given > 1 ? used / (double)n : (double)batch) : 0;
    if (!none) k->out[0] = divide ? (float)(sum / divide) : 0;
    View vdy = {0};
    if (dy) bn_view(dy, &vdy);
    size_t own = l->function == BNNSLossFunctionCategoricalCrossEntropy && l->in.rank == 1 ? 1 : k->losses; /* dys for an input */
    for (size_t b = 0; b < batch; b++)
        for (size_t i = 0; i < n; i++) {
            float *dx = &k->dx[b * n + i];
            *dx /= (float)slopes;
            if (dy) *dx *= bn_get(vdy.type, vdy.p, none ? b * dy_stride + i % own : 0, 1, 0);
        }
    return true;
}

static int loss_apply(Loss *l, size_t batch, const void *in, size_t in_stride, const void *labels, size_t labels_stride,
    const void *weights, size_t given, void *out, Desc *in_delta, size_t in_delta_stride, const Desc *out_delta, size_t out_delta_stride) {
    if (!l || l->base.kind != BN_LOSS) return BN_FAIL;
    View vx = l->in, vdx;
    size_t n = bn_count(&vx);
    if (!batch || !in || !labels || in_stride < n || labels_stride < n) return BN_FAIL;
    if (in_delta && (!in_delta->data || !bn_is_float(in_delta->data_type) || !bn_view(in_delta, &vdx)
        || bn_count(&vdx) != n || !bn_contiguous(&vdx))) return BN_FAIL;
    if ((given && !weights) || (given > 1 && given != batch && given != batch * n)) return BN_FAIL;
    if (given && l->function == BNNSLossFunctionYolo) return BN_FAIL;
    if (l->out_type != vx.type) return BN_FAIL;
    Work k = {.count = n, .losses = n};
    /* The classes are the third axis if there are that many. (With two, macOS finds one class.)
     * As in macOS, a class's elements are taken to lie together, even if a fourth axis is longer than 1. */
    size_t classes = vx.rank > 2 ? vx.n[2] : vx.n[vx.rank - 1];
    if (l->function == BNNSLossFunctionSoftmaxCrossEntropy || (l->function == BNNSLossFunctionCategoricalCrossEntropy && vx.rank > 2))
        k.losses = n / classes;
    k.x = calloc(5 * batch * n + 1, sizeof(float));
    if (!k.x) return BN_FAIL;
    k.t = k.x + batch * n, k.w = k.t + batch * n, k.dx = k.w + batch * n, k.out = k.dx + batch * n;
    for (size_t b = 0; b < batch; b++) {
        bn_at(&vx, bn_step(in, vx.type, b * in_stride));
        bn_load(&vx, k.x + b * n);
        bn_at(&vx, bn_step(labels, vx.type, b * labels_stride));
        bn_load(&vx, k.t + b * n);
        for (size_t i = 0; i < n; i++)
            k.w[b * n + i] = !given ? 1 : bn_get(vx.type, weights, given == 1 ? 0 : given == batch ? b : b * n + i, 1, 0);
    }
    bool ok = loss_run(l, &k, batch, given, out_delta, out_delta_stride);
    if (ok && out) {
        if (l->reduction != BNNSLossReductionNone || l->function == BNNSLossFunctionYolo) bn_put(l->out_type, out, 0, k.out[0], 1, 0);
        else
            for (size_t b = 0; b < batch; b++) /* losses for each element are as far apart as the inputs */
                for (size_t i = 0; i < k.losses; i++)
                    bn_put(l->out_type, out, b * (k.losses == n && l->function != BNNSLossFunctionCategoricalCrossEntropy ? in_stride : k.losses) + i, k.out[b * k.losses + i], 1, 0);
    }
    for (size_t b = 0; ok && in_delta && b < batch; b++) {
        bn_at(&vdx, bn_step(in_delta->data, vdx.type, b * in_delta_stride));
        bn_store_delta(in_delta, &vdx, k.dx + b * n);
    }
    free(k.x);
    return ok ? 0 : BN_FAIL;
}

int BNNSLossFilterApplyBatch(BNNSFilter filter, size_t batch_size, const void *in, size_t in_stride, const void *labels,
    size_t labels_stride, const void *weights, size_t weights_size, void *out, BNNSNDArrayDescriptor *in_delta, size_t in_delta_stride) {
    if (!filter || !out) return BN_FAIL;
    return loss_apply(filter, batch_size, in, in_stride, labels, labels_stride, weights, weights_size, out, in_delta,
        in_delta_stride, NULL, 0);
}

int BNNSLossFilterApplyBackwardBatch(BNNSFilter filter, size_t batch_size, const void *in, size_t in_stride,
    BNNSNDArrayDescriptor *in_delta, size_t in_delta_stride, const void *labels, size_t labels_stride, const void *weights,
    size_t weights_size, const BNNSNDArrayDescriptor *out_delta, size_t out_delta_stride) {
    View v;
    if (!filter || !in_delta || !out_delta || !out_delta->data || !bn_is_float(out_delta->data_type) || !bn_view(out_delta, &v)
        || !bn_contiguous(&v)) return BN_FAIL;
    return loss_apply(filter, batch_size, in, in_stride, labels, labels_stride, weights, weights_size, NULL, in_delta,
        in_delta_stride, out_delta, out_delta_stride);
}

BNNSFilter BNNSFilterCreateLayerLoss(const void *layer_params, const BNNSFilterParameters *params) {
    const BNNSLayerParametersLossBase *p = layer_params;
    const BNNSLayerParametersLossYolo *y = layer_params;
    View in, out;
    if (!p || p->function < BNNSLossFunctionSoftmaxCrossEntropy || p->function > BNNSLossFunctionCategoricalCrossEntropy) return NULL;
    if (!bn_view(&p->i_desc, &in) || !bn_view(&p->o_desc, &out) || !bn_count(&in) || !bn_contiguous(&in)) return NULL;
    if ((in.type != BN_F32 && in.type != BN_BF16) || (out.type != BN_F32 && out.type != BN_BF16)) return NULL;
    if (p->reduction > BNNSLossReductionNonZeroWeightMean) return NULL;
    if (p->reduction != BNNSLossReductionNone && bn_count(&out) > 1) return NULL;
    if (p->function == BNNSLossFunctionYolo) {
        if (!y->anchors_data || !y->number_of_grid_rows || !y->number_of_grid_columns || !y->number_of_anchor_boxes) return NULL;
        if (y->anchor_box_size <= 5 || y->object_minimum_iou < 0 || y->no_object_maximum_iou < 0) return NULL;
        if (in.type != BN_F32 || out.type != BN_F32 || bn_count(&out) != 1) return NULL;
        if (bn_count(&in) != y->number_of_grid_rows * y->number_of_grid_columns * y->number_of_anchor_boxes * y->anchor_box_size) return NULL;
    }
    Loss *l = bn_filter_new(sizeof *l, BN_LOSS, params);
    if (!l) return NULL;
    l->function = p->function;
    l->reduction = p->reduction;
    l->in = in;
    l->out_type = out.type;
    if (p->function == BNNSLossFunctionSoftmaxCrossEntropy || p->function == BNNSLossFunctionSigmoidCrossEntropy)
        l->smooth = ((const BNNSLayerParametersLossSoftmaxCrossEntropy *)p)->label_smooth;
    if (p->function == BNNSLossFunctionHuber) l->smooth = ((const BNNSLayerParametersLossHuber *)p)->huber_delta;
    if (p->function == BNNSLossFunctionYolo) l->yolo = *y;
    return l;
}
