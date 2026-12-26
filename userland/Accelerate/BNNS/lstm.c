/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Long short-term memory: gates with optional peepholes, stacked layers, two directions, and
 * backpropagation through time. The training cache holds all that the forward pass computed. */
#include "internal.h"

enum { INPUT, FORGET, CANDIDATE, OUTPUT, GATES };

/* What a cell keeps of each step, H floats each. */
enum { H_BEFORE, C_BEFORE, SUMS, VALUES = SUMS + GATES, CELL = VALUES + GATES, SQUASHED, H_AFTER, FIELDS };

typedef struct {
    size_t in, hidden, batch, layers, steps, dirs;
    View x, h, c, y, h_out, c_out;
    struct {
        View w[2], recurrent, peephole, bias; /* w: the first layer's and the others' */
        BNNSActivation activation;
    } gate[GATES];
    BNNSActivation activation;
    const uint32_t *lengths; /* the batch size at each step, or NULL */
    size_t lengths_step;
    float dropout;
} Lstm;

static size_t or1(size_t n) { return n ? n : 1; }

/* Sizes that aren't given are the parameters'; the others must be the same. The order of size[] is
 * the last-major one in every layout. Without data the view's p is NULL. */
static bool sized(const Desc *d, int rank, const size_t *n, View *v) {
    *v = (View){.rank = rank, .p = d->data, .type = d->data_type, .scale = d->data_scale, .bias = d->data_bias};
    if (!d->data) return true;
    if (!bn_type_size(d->data_type)) return false;
    bool first = d->layout && bn_first_major(d->layout);
    size_t step = 1;
    for (int i = 0; i < rank; i++) {
        int k = first ? rank - 1 - i : i;
        if (d->size[k] && d->size[k] != n[k]) return false;
        v->n[k] = n[k];
        v->s[k] = d->stride[k] ? d->stride[k] : step;
        step = v->s[k] * n[k];
    }
    if (v->scale == 0) v->scale = 1;
    return true;
}

/* x or y as [element, batch, step], whichever of the last two the layout has first. An output
 * with neither has its directions apart. */
static bool sequence(const Desc *d, size_t elements, bool output, const Lstm *l, View *v) {
    bool batch_major = d->layout == BNNSDataLayoutNSE;
    size_t n[] = {elements, batch_major ? l->steps : l->batch, batch_major ? l->batch : l->steps};
    if (output && !batch_major && d->layout != BNNSDataLayoutSNE) {
        View w;
        if (!sized(d, 4, (size_t[]){l->hidden, l->dirs, l->batch, l->steps}, &w)) return false;
        *v = w;
        return true;
    }
    Desc whole = *d;
    whole.layout = BNNSDataLayout3DLastMajor; /* as in macOS, whatever other layout it is */
    if (!sized(&whole, 3, n, v)) return false;
    if (batch_major) {
        size_t s = v->s[1];
        v->s[1] = v->s[2], v->s[2] = s;
        v->n[1] = n[2], v->n[2] = n[1];
    }
    return true;
}

static bool prepare(const BNNSLayerParametersLSTM *p, Lstm *l) {
    if (!p || !p->hidden_size) return false;
    memset(l, 0, sizeof *l);
    l->in = p->input_size, l->hidden = p->hidden_size, l->batch = or1(p->batch_size);
    l->layers = or1(p->num_layers), l->steps = or1(p->seq_len);
    l->dirs = p->lstm_flags & BNNSLayerFlagsLSTMBidirectional ? 2 : 1;
    l->dropout = l->layers > 1 ? p->dropout : 0;
    l->activation = p->hidden_activation;
    l->lengths = p->sequence_descriptor.data;
    l->lengths_step = or1(p->sequence_descriptor.stride[0]);
    size_t state[] = {l->hidden, l->batch, l->dirs, l->layers};
    if (!sequence(&p->input_descriptor.data_desc, l->in, false, l, &l->x) || !sequence(&p->output_descriptor.data_desc, l->hidden * l->dirs, true, l, &l->y)
        || !sized(&p->input_descriptor.hidden_desc, 4, state, &l->h) || !sized(&p->input_descriptor.cell_state_desc, 4, state, &l->c)
        || !sized(&p->output_descriptor.hidden_desc, 4, state, &l->h_out) || !sized(&p->output_descriptor.cell_state_desc, 4, state, &l->c_out))
        return false;
    const BNNSLSTMGateDescriptor *gates[] = {&p->input_gate, &p->forget_gate, &p->candidate_gate, &p->output_gate};
    for (int g = 0; g < GATES; g++) {
        const BNNSLSTMGateDescriptor *d = gates[g];
        size_t H = l->hidden, D = l->dirs, L = l->layers;
        View *w = l->gate[g].w;
        if (!sized(&d->iw_desc[0], 4, (size_t[]){l->in, H, D, 1}, &w[0])) return false;
        Desc later = d->iw_desc[1];
        if (!later.data && w[0].p) { /* the later layers' weights follow the first layer's */
            later = (Desc){.data = w[0].p + bn_extent(&w[0]) * bn_type_size(w[0].type), .data_type = w[0].type};
            later.data_scale = w[0].scale, later.data_bias = w[0].bias;
        }
        if ((L > 1 && !sized(&later, 4, (size_t[]){H, H, D, L - 1}, &w[1]))
            || !sized(&d->hw_desc, 4, (size_t[]){H, H, D, L}, &l->gate[g].recurrent)
            || !sized(&d->cw_desc, 4, (size_t[]){H, H, D, L}, &l->gate[g].peephole)
            || !sized(&d->b_desc, 3, (size_t[]){H, D, L}, &l->gate[g].bias)) return false;
        l->gate[g].activation = d->activation;
    }
    return true;
}

/* The cache: each layer's input, then the cells' fields, then the masks of dropout. */
typedef struct {
    float *in, *cells, *masks;
} Tape;

/* The later layers' inputs have as many elements per direction as the hidden state. */
static size_t tape_in(const Lstm *l, size_t layer) { /* offset of the layer's input */
    return l->steps * l->batch * (layer ? l->in + (layer - 1) * l->hidden * l->dirs : 0);
}
static size_t tape_cells(const Lstm *l) { return l->layers * l->dirs * l->steps * l->batch * l->hidden * FIELDS; }
static size_t tape_masks(const Lstm *l) { return l->dropout ? (l->layers - 1) * l->dirs * l->steps * l->batch * l->hidden : 0; }
static size_t tape_size(const Lstm *l) { return tape_in(l, l->layers) + tape_cells(l) + tape_masks(l); }
static Tape tape_at(const Lstm *l, float *p) {
    return (Tape){p, p + tape_in(l, l->layers), p + tape_in(l, l->layers) + tape_cells(l)};
}
static float *cell_at(const Lstm *l, const Tape *t, size_t layer, size_t dir, size_t step, size_t b) {
    return t->cells + (((layer * l->dirs + dir) * l->steps + step) * l->batch + b) * l->hidden * FIELDS;
}
/* What a layer's direction reads: all of x, or the same direction of the layer below. */
static float *input_at(const Lstm *l, const Tape *t, size_t layer, size_t dir, size_t step, size_t b) {
    float *p = t->in + tape_in(l, layer);
    return layer ? p + ((step * l->batch + b) * l->dirs + dir) * l->hidden : p + (step * l->batch + b) * l->in;
}
static size_t y_off(const Lstm *l, const View *y, size_t e, size_t dir, size_t b, size_t step) {
    return y->rank == 4 ? bn_off(y, (size_t[]){e, dir, b, step}) : bn_off(y, (size_t[]){dir * l->hidden + e, b, step});
}
/* A sample's steps: those whose batch is large enough. */
static size_t steps_of(const Lstm *l, size_t b) {
    size_t n = 0;
    while (n < l->steps && (!l->lengths || b < l->lengths[n * l->lengths_step])) n++;
    return n;
}

static float weight(const View *w, size_t to, size_t from, size_t dir, size_t layer) {
    return bn_vget(w, from * w->s[0] + to * w->s[1] + dir * w->s[2] + layer * w->s[3]);
}

static void forward(const Lstm *l, const Tape *t, uint64_t seed) {
    size_t H = l->hidden;
    for (size_t s = 0; s < l->steps; s++)
        for (size_t b = 0; b < l->batch; b++)
            for (size_t e = 0; e < l->in; e++) {
                float *x = input_at(l, t, 0, 0, s, b);
                x[e] = l->x.p && s < steps_of(l, b) ? bn_vget(&l->x, bn_off(&l->x, (size_t[]){e, b, s})) : 0;
            }
    for (size_t layer = 0; layer < l->layers; layer++) {
        size_t width = layer ? H : l->in, wl = layer ? layer - 1 : 0;
        for (size_t dir = 0; dir < l->dirs; dir++)
            for (size_t b = 0; b < l->batch; b++) {
                size_t steps = steps_of(l, b), i[] = {0, b, dir, layer};
                float *before = NULL;
                for (size_t k = 0; k < steps; k++) {
                    size_t s = dir ? steps - 1 - k : k;
                    float *q = cell_at(l, t, layer, dir, s, b), *x = input_at(l, t, layer, dir, s, b);
                    for (size_t e = 0; e < H; e++) {
                        i[0] = e;
                        q[H_BEFORE * H + e] = before ? before[H_AFTER * H + e] : l->h.p ? bn_vget(&l->h, bn_off(&l->h, i)) : 0;
                        q[C_BEFORE * H + e] = before ? before[CELL * H + e] : l->c.p ? bn_vget(&l->c, bn_off(&l->c, i)) : 0;
                    }
                    float *h = q + H_BEFORE * H, *c = q + C_BEFORE * H, *now = q + CELL * H;
                    for (int g = 0; g < GATES; g++) {
                        const View *w = &l->gate[g].w[layer > 0], *r = &l->gate[g].recurrent, *p = &l->gate[g].peephole, *o = &l->gate[g].bias;
                        float *sum = q + (SUMS + g) * H, *value = q + (VALUES + g) * H;
                        if (g == OUTPUT)
                            for (size_t e = 0; e < H; e++)
                                now[e] = q[(VALUES + FORGET) * H + e] * c[e] + q[(VALUES + INPUT) * H + e] * q[(VALUES + CANDIDATE) * H + e];
                        const float *seen = g == OUTPUT ? now : c;
                        for (size_t e = 0; e < H; e++) {
                            float z = o->p ? bn_vget(o, bn_off(o, (size_t[]){e, dir, layer})) : 0;
                            for (size_t f = 0; w->p && f < width; f++) z += weight(w, e, f, dir, wl) * x[f];
                            for (size_t f = 0; r->p && f < H; f++) z += weight(r, e, f, dir, layer) * h[f];
                            for (size_t f = 0; p->p && f < H; f++) z += weight(p, e, f, dir, layer) * seen[f];
                            sum[e] = value[e] = z;
                        }
                        bn_activate_n(&l->gate[g].activation, value, H);
                    }
                    memcpy(q + SQUASHED * H, now, H * sizeof(float));
                    bn_activate_n(&l->activation, q + SQUASHED * H, H);
                    for (size_t e = 0; e < H; e++) q[H_AFTER * H + e] = q[(VALUES + OUTPUT) * H + e] * q[SQUASHED * H + e];
                    before = q;
                    if (layer + 1 == l->layers) continue;
                    float *next = input_at(l, t, layer + 1, dir, s, b);
                    for (size_t e = 0; e < H; e++) {
                        float keep = 1;
                        if (l->dropout) {
                            keep = (float)(bn_random(&seed) >> 40) * 0x1p-24f < l->dropout ? 0 : 1 / (1 - l->dropout);
                            t->masks[next - (t->in + tape_in(l, 1)) + (ptrdiff_t)e] = keep;
                        }
                        next[e] = q[H_AFTER * H + e] * keep;
                    }
                }
            }
    }
}

/* The results. A sample's steps past its end are left alone. */
static void results(const Lstm *l, const Tape *t) {
    size_t H = l->hidden;
    for (size_t b = 0; b < l->batch; b++) {
        size_t steps = steps_of(l, b);
        for (size_t dir = 0; dir < l->dirs; dir++) {
            for (size_t s = 0; l->y.p && s < steps; s++) {
                const float *q = cell_at(l, t, l->layers - 1, dir, s, b);
                for (size_t e = 0; e < H; e++) bn_vput(&l->y, y_off(l, &l->y, e, dir, b, s), q[H_AFTER * H + e]);
            }
            for (size_t layer = 0; layer < l->layers; layer++)
                for (size_t e = 0; e < H; e++) {
                    size_t i[] = {e, b, dir, layer};
                    const float *q = steps ? cell_at(l, t, layer, dir, dir ? 0 : steps - 1, b) : NULL;
                    float h = q ? q[H_AFTER * H + e] : l->h.p ? bn_vget(&l->h, bn_off(&l->h, i)) : 0;
                    float c = q ? q[CELL * H + e] : l->c.p ? bn_vget(&l->c, bn_off(&l->c, i)) : 0;
                    if (l->h_out.p) bn_vput(&l->h_out, bn_off(&l->h_out, i), h);
                    if (l->c_out.p) bn_vput(&l->c_out, bn_off(&l->c_out, i), c);
                }
        }
    }
}

size_t BNNSComputeLSTMTrainingCacheCapacity(const BNNSLayerParametersLSTM *layer_params) {
    Lstm l;
    return prepare(layer_params, &l) ? tape_size(&l) * sizeof(float) : 0;
}

int BNNSDirectApplyLSTMBatchTrainingCaching(const BNNSLayerParametersLSTM *layer_params, const BNNSFilterParameters *filter_params,
    void *training_cache_ptr, const size_t training_cache_capacity) {
    Lstm l;
    if (!prepare(layer_params, &l) || !l.x.p) return BN_FAIL;
    size_t size = tape_size(&l) * sizeof(float);
    if (training_cache_ptr && training_cache_capacity < size) return BN_FAIL;
    if (l.dropout && !training_cache_ptr) return 1;
    float *own = training_cache_ptr ? NULL : malloc(size);
    if (!training_cache_ptr && !own) return BN_FAIL;
    Tape t = tape_at(&l, training_cache_ptr ? training_cache_ptr : own);
    uint64_t seed = 0;
    if (l.dropout) arc4random_buf(&seed, sizeof seed);
    forward(&l, &t, seed);
    results(&l, &t);
    free(own);
    return 0;
}

/* Backward */

static void gather(const View *v, size_t at, float x) { bn_vput(v, at, bn_vget(v, at) + x); }
static void clear(const View *v) {
    size_t i[BN_RANK] = {0};
    if (v->p) do bn_vput(v, bn_off(v, i), 0);
    while (bn_next(i, v->n, v->rank));
}

int BNNSDirectApplyLSTMBatchBackward(const BNNSLayerParametersLSTM *layer_params, const BNNSLayerParametersLSTM *layer_delta_params,
    const BNNSFilterParameters *filter_params, const void *training_cache_ptr, const size_t training_cache_capacity) {
    Lstm l, d;
    if (!prepare(layer_params, &l) || !prepare(layer_delta_params, &d)) return BN_FAIL;
    if (l.in != d.in || l.hidden != d.hidden || l.batch != d.batch || l.layers != d.layers || l.steps != d.steps || l.dirs != d.dirs) return BN_FAIL;
    size_t size = tape_size(&l) * sizeof(float), H = l.hidden;
    if (training_cache_ptr ? training_cache_capacity < size : l.dropout != 0 || !l.x.p) return BN_FAIL;
    float *own = training_cache_ptr ? NULL : malloc(size);
    /* of each layer's input: what the layer above adds to the one below */
    float *in_delta = calloc(tape_in(&l, l.layers) + 1, sizeof(float)), *work = malloc((4 + GATES) * H * sizeof(float));
    if ((!training_cache_ptr && !own) || !in_delta || !work) {
        free(own), free(in_delta), free(work);
        return BN_FAIL;
    }
    Tape t = tape_at(&l, training_cache_ptr ? (float *)training_cache_ptr : own), dt = {.in = in_delta};
    if (own) forward(&l, &t, 0);
    clear(&d.h), clear(&d.c);
    for (int g = 0; g < GATES; g++) {
        clear(&d.gate[g].w[0]), clear(&d.gate[g].w[1]);
        clear(&d.gate[g].recurrent), clear(&d.gate[g].peephole), clear(&d.gate[g].bias);
    }
    float *dh = work, *dc = work + H, *up = work + 2 * H, *left = work + 3 * H, *dz = work + 4 * H;
    for (size_t layer = l.layers; layer-- > 0;) {
        size_t width = layer ? H : l.in, wl = layer ? layer - 1 : 0;
        for (size_t dir = 0; dir < l.dirs; dir++)
            for (size_t b = 0; b < l.batch; b++) {
                size_t steps = steps_of(&l, b);
                for (size_t e = 0; e < H; e++) {
                    size_t i[] = {e, b, dir, layer};
                    dh[e] = d.h_out.p ? bn_vget(&d.h_out, bn_off(&d.h_out, i)) : 0;
                    dc[e] = d.c_out.p ? bn_vget(&d.c_out, bn_off(&d.c_out, i)) : 0;
                }
                for (size_t k = steps; k-- > 0;) {
                    size_t s = dir ? steps - 1 - k : k;
                    const float *q = cell_at(&l, &t, layer, dir, s, b), *x = input_at(&l, &t, layer, dir, s, b);
                    const float *now = q + CELL * H, *value[GATES];
                    for (int g = 0; g < GATES; g++) value[g] = q + (VALUES + g) * H;
                    if (layer + 1 == l.layers) {
                        for (size_t e = 0; d.y.p && e < H; e++) dh[e] += bn_vget(&d.y, y_off(&d, &d.y, e, dir, b, s));
                    } else {
                        const float *above = input_at(&l, &dt, layer + 1, dir, s, b);
                        for (size_t e = 0; e < H; e++)
                            dh[e] += above[e] * (l.dropout ? t.masks[above - (dt.in + tape_in(&l, 1)) + (ptrdiff_t)e] : 1);
                    }
                    /* h = output * squashed(c) */
                    for (size_t e = 0; e < H; e++) up[e] = dh[e] * q[SQUASHED * H + e];
                    bn_activate_backward(&l.gate[OUTPUT].activation, q + (SUMS + OUTPUT) * H, value[OUTPUT], up, dz + OUTPUT * H, H);
                    for (size_t e = 0; e < H; e++) up[e] = dh[e] * value[OUTPUT][e];
                    bn_activate_backward(&l.activation, now, q + SQUASHED * H, up, left, H);
                    for (size_t e = 0; e < H; e++) dc[e] += left[e];
                    const View *p = &l.gate[OUTPUT].peephole;
                    for (size_t e = 0; p->p && e < H; e++)
                        for (size_t f = 0; f < H; f++) dc[f] += weight(p, e, f, dir, layer) * dz[OUTPUT * H + e];
                    /* c = forget * c before + input * candidate */
                    static const int other[] = {[INPUT] = CANDIDATE, [CANDIDATE] = INPUT};
                    for (int g = 0; g < OUTPUT; g++) {
                        const float *by = g == FORGET ? q + C_BEFORE * H : value[other[g]];
                        for (size_t e = 0; e < H; e++) up[e] = dc[e] * by[e];
                        bn_activate_backward(&l.gate[g].activation, q + (SUMS + g) * H, value[g], up, dz + (size_t)g * H, H);
                    }
                    for (size_t e = 0; e < H; e++) dc[e] *= value[FORGET][e], dh[e] = 0;
                    float *below = input_at(&l, &dt, layer, dir, s, b);
                    for (int g = 0; g < GATES; g++) {
                        const View *w = &l.gate[g].w[layer > 0], *r = &l.gate[g].recurrent, *c = &l.gate[g].peephole;
                        const View *wd = &d.gate[g].w[layer > 0], *rd = &d.gate[g].recurrent, *cd = &d.gate[g].peephole, *bd = &d.gate[g].bias;
                        const float *seen = g == OUTPUT ? now : q + C_BEFORE * H;
                        for (size_t e = 0; e < H; e++) {
                            float z = dz[(size_t)g * H + e];
                            for (size_t f = 0; w->p && f < width; f++) below[f] += weight(w, e, f, dir, wl) * z;
                            for (size_t f = 0; r->p && f < H; f++) dh[f] += weight(r, e, f, dir, layer) * z;
                            for (size_t f = 0; c->p && g != OUTPUT && f < H; f++) dc[f] += weight(c, e, f, dir, layer) * z;
                            if (bd->p) gather(bd, bn_off(bd, (size_t[]){e, dir, layer}), z);
                            for (size_t f = 0; wd->p && f < width; f++) gather(wd, bn_off(wd, (size_t[]){f, e, dir, wl}), z * x[f]);
                            for (size_t f = 0; rd->p && f < H; f++) gather(rd, bn_off(rd, (size_t[]){f, e, dir, layer}), z * q[H_BEFORE * H + f]);
                            for (size_t f = 0; cd->p && f < H; f++) gather(cd, bn_off(cd, (size_t[]){f, e, dir, layer}), z * seen[f]);
                        }
                    }
                }
                for (size_t e = 0; e < H; e++) {
                    size_t i[] = {e, b, dir, layer};
                    if (d.h.p) bn_vput(&d.h, bn_off(&d.h, i), dh[e]);
                    if (d.c.p) bn_vput(&d.c, bn_off(&d.c, i), dc[e]);
                }
            }
    }
    bool add = layer_delta_params->input_descriptor.data_desc.flags & BNNSNDArrayFlagBackpropAccumulate;
    for (size_t s = 0; d.x.p && s < l.steps; s++)
        for (size_t b = 0; b < l.batch; b++)
            for (size_t e = 0; s < steps_of(&l, b) && e < l.in; e++) {
                size_t at = bn_off(&d.x, (size_t[]){e, b, s});
                bn_vput(&d.x, at, input_at(&l, &dt, 0, 0, s, b)[e] + (add ? bn_vget(&d.x, at) : 0));
            }
    free(own), free(in_delta), free(work);
    return 0;
}
