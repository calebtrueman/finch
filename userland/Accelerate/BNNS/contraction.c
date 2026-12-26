/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Tensor contraction, and the matrix products and Gram matrices that are cases of it.
 * Each is one list of indices, those of the output first and then the summed ones, with
 * every index's stride in A, B and the output (0 where an operand lacks it or repeats).
 */
#include "internal.h"
#include <ctype.h>

#define INDICES (2 * BN_RANK)

typedef struct {
    int count, kept; /* indices, and how many are the output's */
    size_t n[INDICES], a[INDICES], b[INDICES], o[INDICES];
    bool one; /* no B */
} Plan;

static bool any_empty(const size_t *n, int count) {
    for (int k = 0; k < count; k++)
        if (!n[k]) return true;
    return false;
}

static size_t advance(size_t *idx, const size_t *n, int from, int to) {
    for (int k = from; k < to; k++) {
        if (++idx[k] < n[k]) return 1;
        idx[k] = 0;
    }
    return 0;
}

static size_t offset(const size_t *idx, const size_t *s, int from, int to) {
    size_t o = 0;
    for (int k = from; k < to; k++) o += idx[k] * s[k];
    return o;
}

/* out = beta * out + alpha * sum a * b */
static void contract(const Plan *p, float alpha, float beta, const View *a, const View *b, const View *out) {
    size_t idx[INDICES] = {0};
    if (any_empty(p->n, p->kept)) return;
    bool empty = any_empty(p->n + p->kept, p->count - p->kept);
    bool inner = p->count > p->kept, plain = a->type == BN_F32 && (p->one || b->type == BN_F32);
    size_t n = inner ? p->n[p->kept] : 1, sa = inner ? p->a[p->kept] : 0, sb = inner ? p->b[p->kept] : 0;
    const float *fa = (const float *)a->p, *fb = p->one ? NULL : (const float *)b->p;
    do {
        size_t ao = offset(idx, p->a, 0, p->kept), bo = offset(idx, p->b, 0, p->kept), o = offset(idx, p->o, 0, p->kept);
        float sum = 0;
        if (!empty) do {
            size_t i = ao + offset(idx, p->a, p->kept + 1, p->count), j = bo + offset(idx, p->b, p->kept + 1, p->count);
            if (p->one)
                for (size_t k = 0; k < n; k++) sum += bn_vget(a, i + k * sa);
            else if (plain)
                for (size_t k = 0; k < n; k++) sum += fa[i + k * sa] * fb[j + k * sb];
            else
                for (size_t k = 0; k < n; k++) sum += bn_vget(a, i + k * sa) * bn_vget(b, j + k * sb);
        } while (advance(idx, p->n, p->kept + 1, p->count));
        sum *= alpha;
        if (beta != 0) sum += beta * bn_vget(out, o);
        bn_vput(out, o, sum);
    } while (advance(idx, p->n, 0, p->kept));
}

/* Adds alpha * dout * other to dx, which is strided as `s` (a or b). */
static void spread(const Plan *p, float alpha, const View *dout, const View *other, const size_t *so, const View *dx, const size_t *s) {
    size_t idx[INDICES] = {0};
    if (any_empty(p->n, p->count)) return;
    do {
        float up = alpha * bn_vget(dout, offset(idx, p->o, 0, p->count));
        if (other) up *= bn_vget(other, offset(idx, so, 0, p->count));
        size_t o = offset(idx, s, 0, p->count);
        bn_vput(dx, o, bn_vget(dx, o) + up);
    } while (advance(idx, p->n, 0, p->count));
}

typedef struct {
    bn_filter f;
    Plan plan;
    float alpha, beta;
    View a, b, out;
    bool a_weights, b_weights, square; /* square: B is A */
    void *a_copy, *b_copy;
} Contraction;

static void step(View *v, const void *p, size_t stride, size_t batch) { bn_at(v, bn_step(p, v->type, stride * batch)); }

static int run(Contraction *l, size_t batch, const void *a, size_t sa, const void *b, size_t sb, void *out, size_t so) {
    View va = l->a, vb = l->b, vo = l->out;
    for (size_t k = 0; k < batch; k++) {
        if (!l->a_weights) step(&va, a, sa, k);
        if (l->square) vb = va;
        else if (!l->b_weights) step(&vb, b, sb, k);
        step(&vo, out, so, k);
        contract(&l->plan, l->alpha, l->beta, &va, &vb, &vo);
    }
    return 0;
}

static bool one_input(const Contraction *l) { return l->square || l->plan.one || l->a_weights || l->b_weights; }

static int apply(bn_filter *f, size_t batch, const void *in, size_t in_stride, void *out, size_t out_stride) {
    Contraction *l = (Contraction *)f;
    if (!in || !one_input(l)) return BN_FAIL;
    return run(l, batch, in, in_stride, in, in_stride, out, out_stride);
}

static int apply2(bn_filter *f, size_t batch, const void *a, size_t sa, const void *b, size_t sb, void *out, size_t so) {
    Contraction *l = (Contraction *)f;
    if (!a || !b || one_input(l)) return BN_FAIL;
    return run(l, batch, a, sa, b, sb, out, so);
}

static void clear(const View *v) {
    size_t idx[BN_RANK] = {0};
    if (!bn_count(v)) return;
    do bn_vput(v, bn_off(v, idx), 0);
    while (bn_next(idx, v->n, v->rank));
}

static bool delta(const Desc *d, const View *like, View *v) {
    return bn_view(d, v) && d->data && bn_is_float(v->type) && bn_same_sizes(v, like);
}

/* The plan's strides are its operands'; a gradient laid out otherwise gets its own. */
static void restride(const size_t *s, const View *from, const View *to, int count, size_t *out) {
    for (int k = 0; k < count; k++) {
        out[k] = 0;
        for (int j = 0; s[k] && j < from->rank; j++)
            if (from->s[j] == s[k] && from->n[j] > 1) out[k] = to->s[j];
    }
}

static int backward(bn_filter *f, const bn_backward *b) {
    Contraction *l = (Contraction *)f;
    if (b->bias_delta || !b->out_delta) return BN_FAIL;
    bool two = !one_input(l);
    if (!b->in || (two && !b->in2)) return BN_FAIL;
    View dy, da = {0}, db = {0};
    if (!delta(b->out_delta, &l->out, &dy)) return BN_FAIL;
    Desc *want_a = l->a_weights ? b->weights_delta : b->in_delta;
    Desc *want_b = l->square ? NULL : l->b_weights ? b->weights_delta : two ? b->in2_delta : b->in_delta;
    if (l->plan.one) want_b = NULL;
    if ((want_a && !delta(want_a, &l->a, &da)) || (want_b && !delta(want_b, &l->b, &db))) return BN_FAIL;
    Plan p = l->plan;
    size_t sa[INDICES], sb[INDICES];
    restride(l->plan.o, &l->out, &dy, p.count, p.o);
    if (want_a) restride(p.a, &l->a, &da, p.count, sa);
    if (want_b) restride(p.b, &l->b, &db, p.count, sb);
    size_t step_a = l->a_weights ? 0 : b->in_delta_stride, step_b = l->b_weights ? 0 : two ? b->in2_delta_stride : b->in_delta_stride;
    View va = l->a, vb = l->b, da2;
    for (size_t k = 0; k < b->batch; k++) {
        if (!l->a_weights) step(&va, b->in, b->in_stride, k);
        if (l->square) vb = va;
        else if (!l->b_weights) step(&vb, two ? b->in2 : b->in, two ? b->in2_stride : b->in_stride, k);
        step(&dy, b->out_delta->data, b->out_delta_stride, k);
        if (want_a) {
            step(&da, want_a->data, step_a, k);
            if ((k == 0 || step_a) && !(want_a->flags & BNNSNDArrayFlagBackpropAccumulate)) clear(&da);
            spread(&p, l->alpha, &dy, p.one ? NULL : &vb, p.b, &da, sa);
            if (l->square) {
                da2 = da;
                size_t twin[INDICES];
                restride(p.b, &l->a, &da, p.count, twin);
                spread(&p, l->alpha, &dy, &va, p.a, &da2, twin);
            }
        }
        if (want_b) {
            step(&db, want_b->data, step_b, k);
            if ((k == 0 || step_b) && !(want_b->flags & BNNSNDArrayFlagBackpropAccumulate)) clear(&db);
            spread(&p, l->alpha, &dy, &va, p.a, &db, sb);
        }
    }
    return 0;
}

static void destroy(bn_filter *f) {
    Contraction *l = (Contraction *)f;
    bn_filter_release(f, l->a_copy);
    bn_filter_release(f, l->b_copy);
}

static BNNSFilter make(Contraction *from, const Desc *a, const Desc *b, enum bn_kind kind, const BNNSFilterParameters *params) {
    if (from->beta != 0 && from->beta != 1) return NULL;
    if ((from->a_weights && !a->data) || (from->b_weights && !b->data) || (from->a_weights && from->b_weights)) return NULL;
    Contraction *l = bn_filter_new(sizeof *l, kind, params);
    if (!l) return NULL;
    bn_filter head = l->f;
    *l = *from;
    l->f = head;
    l->f.apply = apply;
    l->f.apply2 = apply2;
    l->f.backward = backward;
    l->f.destroy = destroy;
    Desc weights = l->a_weights ? *a : l->b_weights ? *b : (Desc){0};
    if (!bn_filter_keep(&l->f, &weights, l->a_weights ? &l->a_copy : &l->b_copy)) {
        BNNSFilterDestroy(l);
        return NULL;
    }
    if (l->a_weights) bn_at(&l->a, weights.data);
    if (l->b_weights) bn_at(&l->b, weights.data);
    return l;
}

/* Matrix products */

/* Adds the index that is axis `ka` of A, `kb` of B and `ko` of the output (-1: none). */
static bool add_index(Plan *p, const View *a, int ka, const View *b, int kb, const View *o, int ko) {
    size_t n = 1;
    int k = p->count++;
#define SIZE(v, axis) if (axis >= 0 && v->n[axis] != 1) { \
        if (n != 1 && n != v->n[axis]) return false; \
        n = v->n[axis]; \
    }
    SIZE(a, ka)
    SIZE(b, kb)
#undef SIZE
    if (ko >= 0 && o->n[ko] != n && o->n[ko] != 1 && n != 1) return false;
    if (ko >= 0 && n == 1) n = o->n[ko];
    if (ko >= 0 && o->n[ko] != n) return false;
    p->n[k] = n;
    p->a[k] = ka >= 0 && a->n[ka] != 1 ? a->s[ka] : 0;
    p->b[k] = kb >= 0 && b->n[kb] != 1 ? b->s[kb] : 0;
    p->o[k] = ko >= 0 ? o->s[ko] : 0;
    return true;
}

/* A matrix's rows and columns are a tensor's last two axes whatever its layout, and the
 * others match from the last. */
static int back(const View *v, int k) { return v->rank - 1 - k; }

static bool plan_matmul(Plan *p, bool ta, bool tb, const View *a, const View *b, const View *o) {
    memset(p, 0, sizeof *p);
    if (a->rank < 2 || b->rank < 2 || o->rank != (a->rank > b->rank ? a->rank : b->rank)) return false;
    if (!add_index(p, a, -1, b, back(b, tb), o, back(o, 0)) || !add_index(p, a, back(a, !ta), b, -1, o, back(o, 1))) return false;
    for (int k = 2; k < o->rank; k++)
        if (!add_index(p, a, back(a, k), b, back(b, k), o, back(o, k))) return false;
    p->kept = p->count;
    int ka = back(a, ta), kb = back(b, !tb);
    return a->n[ka] == b->n[kb] && add_index(p, a, ka, b, kb, o, -1);
}

/* Floats of one type in, and the same or float32 out; float32 may also be narrowed. */
static bool types_fit(const View *a, const View *b, const View *o) {
    return bn_is_float(a->type) && bn_is_float(o->type) && (!b->rank || b->type == a->type) &&
        (a->type == o->type || a->type == BN_F32 || o->type == BN_F32);
}

static bool matmul(Contraction *c, const Desc *a, const Desc *b, const Desc *o, bool ta, bool tb) {
    return bn_view_rows(a, &c->a) && bn_view_rows(b, &c->b) && bn_view_rows(o, &c->out) &&
        types_fit(&c->a, &c->b, &c->out) && plan_matmul(&c->plan, ta, tb, &c->a, &c->b, &c->out);
}

BNNSFilter BNNSFilterCreateLayerBroadcastMatMul(const BNNSLayerParametersBroadcastMatMul *p, const BNNSFilterParameters *params) {
    if (!p) return NULL;
    Contraction c = {.alpha = p->alpha, .beta = p->beta, .a_weights = p->a_is_weights, .b_weights = p->b_is_weights,
        .square = p->quadratic};
    if (!matmul(&c, &p->iA_desc, p->quadratic ? &p->iA_desc : &p->iB_desc, &p->o_desc, p->transA, p->transB)) return NULL;
    return make(&c, &p->iA_desc, &p->iB_desc, BN_MATMUL, params);
}

int BNNSMatMul(const bool transA, const bool transB, const float alpha, const BNNSNDArrayDescriptor *inputA,
    const BNNSNDArrayDescriptor *inputB, const BNNSNDArrayDescriptor *output, void *workspace, const BNNSFilterParameters *params) {
    Contraction c;
    if (!matmul(&c, inputA, inputB, output, transA, transB) || !c.a.p || !c.b.p || !c.out.p) return BN_FAIL;
    contract(&c.plan, alpha, 0, &c.a, &c.b, &c.out);
    return 0;
}

/* Finch's needs none. */
ssize_t BNNSMatMulWorkspaceSize(const bool transA, const bool transB, const float alpha, const BNNSNDArrayDescriptor *inputA,
    const BNNSNDArrayDescriptor *inputB, const BNNSNDArrayDescriptor *output, const BNNSFilterParameters *params) {
    Contraction c;
    return matmul(&c, inputA, inputB, output, transA, transB) ? 0 : BN_FAIL;
}

void BNNSDirectApplyBroadcastMatMul(const bool transA, const bool transB, const float alpha, const BNNSNDArrayDescriptor *inputA,
    const BNNSNDArrayDescriptor *inputB, const BNNSNDArrayDescriptor *output, const BNNSFilterParameters *params) {
    BNNSMatMul(transA, transB, alpha, inputA, inputB, output, NULL, params);
}

/* Operation strings: "a_ijp, b_ijq -> o_pq" */

typedef struct {
    char name;
    char letters[BN_RANK + 1];
    int count, star; /* where the * stands, or -1 */
} Operand;

static const char *skip(const char *s) {
    while (isspace((unsigned char)*s)) s++;
    return s;
}

static const char *parse_operand(const char *s, Operand *o) {
    memset(o, 0, sizeof *o);
    o->star = -1;
    s = skip(s);
    if (!isalpha((unsigned char)*s)) return NULL;
    o->name = *s++;
    while (isalnum((unsigned char)*s)) s++;
    if (*s++ != '_') return NULL;
    for (; isalpha((unsigned char)*s) || *s == '*'; s++) {
        if (*s == '*') {
            if (o->star >= 0) return NULL;
            o->star = o->count;
        } else {
            if (o->count == BN_RANK) return NULL;
            o->letters[o->count++] = *s;
        }
    }
    return o->star > 0 && o->star != o->count ? NULL : skip(s);
}

/* The axis of `v` that `letter` names, or -1. */
static int axis_of(const Operand *o, const View *v, char letter) {
    const char *at = letter ? strchr(o->letters, letter) : NULL;
    if (!at) return -1;
    int k = (int)(at - o->letters);
    return o->star == 0 ? v->rank - o->count + k : k;
}

/* The axis that is the k-th of those a * stands for, counted from the last. */
static int starred(const Operand *o, const View *v, int k) {
    int extra = o->star < 0 ? 0 : v->rank - o->count;
    return k >= extra ? -1 : (o->star == 0 ? 0 : o->count) + extra - 1 - k;
}

static bool fits(const Operand *o, const View *v) { return o->star < 0 ? v->rank == o->count : v->rank >= o->count; }

static bool plan_operation(Contraction *c, const char *s) {
    Operand a, b = {.star = -1}, o;
    if (!s || !(s = parse_operand(s, &a))) return false;
    c->plan.one = *s != ',';
    if (!c->plan.one && !(s = parse_operand(s + 1, &b))) return false;
    if (s[0] != '-' || s[1] != '>' || !(s = parse_operand(s + 2, &o)) || *s) return false;
    c->a_weights = a.name == 'w';
    c->b_weights = !c->plan.one && b.name == 'w';
    c->square = !c->plan.one && a.name == b.name;
    if (c->square) {
        c->b = c->a;
        c->a_weights = c->b_weights = false;
    }
    if (c->plan.one) c->b = (View){0};
    if (!fits(&a, &c->a) || (!c->plan.one && !fits(&b, &c->b)) || !fits(&o, &c->out)) return false;
    for (int k = 0; k < o.count; k++) {
        int ka = axis_of(&a, &c->a, o.letters[k]), kb = axis_of(&b, &c->b, o.letters[k]);
        if ((ka < 0 && kb < 0) || !add_index(&c->plan, &c->a, ka, &c->b, kb, &c->out, axis_of(&o, &c->out, o.letters[k]))) return false;
    }
    int extra = o.star < 0 ? 0 : c->out.rank - o.count;
    if ((a.star >= 0 && c->a.rank - a.count > extra) || (b.star >= 0 && c->b.rank - b.count > extra)) return false;
    for (int k = 0; k < extra; k++)
        if (!add_index(&c->plan, &c->a, starred(&a, &c->a, k), &c->b, starred(&b, &c->b, k), &c->out, starred(&o, &c->out, k)))
            return false;
    c->plan.kept = c->plan.count;
    char seen[2 * BN_RANK + 1] = {0};
    for (int k = 0, used = 0; k < a.count + b.count; k++) {
        char letter = k < a.count ? a.letters[k] : b.letters[k - a.count];
        if (strchr(o.letters, letter) || strchr(seen, letter)) continue;
        seen[used++] = letter;
        if (!add_index(&c->plan, &c->a, axis_of(&a, &c->a, letter), &c->b, axis_of(&b, &c->b, letter), &c->out, -1)) return false;
    }
    return true;
}

BNNSFilter BNNSFilterCreateLayerTensorContraction(const BNNSLayerParametersTensorContraction *p, const BNNSFilterParameters *params) {
    if (!p) return NULL;
    Contraction c = {.alpha = p->alpha, .beta = p->beta};
    if (!bn_view(&p->iA_desc, &c.a) || !bn_view(&p->o_desc, &c.out)) return NULL;
    if (!bn_view(&p->iB_desc, &c.b)) c.b = (View){0};
    if (!plan_operation(&c, p->operation) || !types_fit(&c.a, &c.b, &c.out)) return NULL;
    return make(&c, &p->iA_desc, &p->iB_desc, BN_CONTRACTION, params);
}

BNNSFilter BNNSFilterCreateLayerGram(const BNNSLayerParametersGram *p, const BNNSFilterParameters *params) {
    if (!p) return NULL;
    BNNSLayerParametersTensorContraction c = {.operation = "x_*ijf, x_*ijc -> G_*fc", .alpha = p->alpha,
        .iA_desc = p->i_desc, .iB_desc = p->i_desc, .o_desc = p->o_desc};
    return BNNSFilterCreateLayerTensorContraction(&c, params);
}
