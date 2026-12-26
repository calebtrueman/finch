/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Random numbers from AES-128 in counter mode (FIPS 197, NIST SP 800-38A). The key is the seed
 * twice and the counter starts at 0, so a seed gives the same numbers as on macOS. */
#include "internal.h"
#include <arm_neon.h>
#include <os/lock.h>

enum { WINDOW = 8192 }; /* bytes of the stream held at once */

/* What a saved state holds. */
typedef struct {
    uint64_t key[2];
    uint64_t counter[2]; /* the window's first block */
    uint64_t offset;     /* bytes of it used */
} State;

typedef struct {
    BNNSFree free;
    os_unfair_lock lock;
    State state;
    bool filled;
    uint8x16_t round[11];
    uint8_t window[WINDOW];
} Generator;

static uint32_t sub_word(uint32_t w) { /* S-box: AESE's shift of rows doesn't move equal columns */
    uint8x16_t v = vaeseq_u8(vreinterpretq_u8_u32(vdupq_n_u32(w)), vdupq_n_u8(0));
    return vgetq_lane_u32(vreinterpretq_u32_u8(v), 0);
}

static void expand_key(Generator *g) {
    uint32_t w[44], constant = 1;
    memcpy(w, g->state.key, 16);
    for (int i = 4; i < 44; i++) {
        uint32_t t = w[i - 1];
        if (i % 4 == 0) {
            t = sub_word(t >> 8 | t << 24) ^ constant;
            constant = constant & 0x80 ? 0x1b : constant << 1;
        }
        w[i] = w[i - 4] ^ t;
    }
    memcpy(g->round, w, sizeof w);
}

static void fill_window(Generator *g) {
    for (size_t i = 0; i < WINDOW / 16; i++) {
        uint64_t block = g->state.counter[0] + i, big[2] = {__builtin_bswap64(g->state.counter[1] + (block < i)), __builtin_bswap64(block)};
        uint8x16_t v = vld1q_u8((const uint8_t *)big);
        for (int r = 0; r < 9; r++) v = vaesmcq_u8(vaeseq_u8(v, g->round[r]));
        vst1q_u8(g->window + 16 * i, veorq_u8(vaeseq_u8(v, g->round[9]), g->round[10]));
    }
    g->filled = true;
}

static void take(Generator *g, void *out, size_t bytes) {
    for (uint8_t *p = out; bytes;) {
        if (g->state.offset >= WINDOW) {
            g->state.counter[1] += __builtin_add_overflow(g->state.counter[0], WINDOW / 16, &g->state.counter[0]);
            g->state.offset -= WINDOW;
            g->filled = false;
        }
        if (!g->filled) fill_window(g);
        size_t n = WINDOW - g->state.offset < bytes ? WINDOW - g->state.offset : bytes;
        memcpy(p, g->window + g->state.offset, n);
        g->state.offset += n;
        p += n;
        bytes -= n;
    }
}

static uint32_t word(Generator *g) {
    uint32_t w;
    take(g, &w, sizeof w);
    return w;
}
static float unit(Generator *g) { return (float)word(g) * 0x1p-32f; }

BNNSRandomGenerator BNNSCreateRandomGeneratorWithSeed(BNNSRandomGeneratorMethod method, uint64_t seed, const BNNSFilterParameters *params) {
    if (method != BNNSRandomGeneratorMethodAES_CTR) return NULL;
    void *p = NULL;
    BNNSAlloc alloc = params && params->alloc_memory ? params->alloc_memory : posix_memalign;
    if (alloc(&p, 64, sizeof(Generator)) || !p) return NULL;
    Generator *g = p;
    memset(g, 0, sizeof *g);
    g->free = params ? params->free_memory : NULL;
    g->lock = OS_UNFAIR_LOCK_INIT;
    g->state.key[0] = g->state.key[1] = seed;
    expand_key(g);
    return g;
}

BNNSRandomGenerator BNNSCreateRandomGenerator(BNNSRandomGeneratorMethod method, const BNNSFilterParameters *params) {
    uint64_t seed;
    arc4random_buf(&seed, sizeof seed);
    return BNNSCreateRandomGeneratorWithSeed(method, seed, params);
}

void BNNSDestroyRandomGenerator(BNNSRandomGenerator generator) {
    Generator *g = generator;
    if (g) (g->free ? g->free : free)(g);
}

size_t BNNSRandomGeneratorStateSize(BNNSRandomGenerator generator) { return generator ? sizeof(State) : 0; }

int BNNSRandomGeneratorGetState(BNNSRandomGenerator generator, size_t state_size, void *state) {
    Generator *g = generator;
    if (!g || !state || state_size < sizeof(State)) return BN_FAIL;
    os_unfair_lock_lock(&g->lock);
    memcpy(state, &g->state, sizeof(State));
    os_unfair_lock_unlock(&g->lock);
    return 0;
}

int BNNSRandomGeneratorSetState(BNNSRandomGenerator generator, size_t state_size, void *state) {
    Generator *g = generator;
    State s;
    if (!g || !state || state_size < sizeof(State)) return BN_FAIL;
    memcpy(&s, state, sizeof s);
    if (s.offset > WINDOW) return BN_FAIL;
    os_unfair_lock_lock(&g->lock);
    g->state = s;
    g->filled = false;
    expand_key(g);
    os_unfair_lock_unlock(&g->lock);
    return 0;
}

/* Filling, in the order the elements lie in memory */

/* v's axes with the closest elements first. */
static bool fill_view(const Desc *d, View *v) {
    if (!d || !bn_view(d, v) || !v->p) return false;
    for (int i = 1; i < v->rank; i++)
        for (int k = i; k > 0 && v->s[k] < v->s[k - 1]; k--) {
            size_t n = v->n[k], s = v->s[k];
            v->n[k] = v->n[k - 1], v->s[k] = v->s[k - 1];
            v->n[k - 1] = n, v->s[k - 1] = s;
        }
    if (bn_contiguous(v)) v->n[0] = bn_count(v), v->s[0] = 1, v->rank = 1;
    return true;
}

/* The type must hold the value exactly. */
static bool holds(uint32_t type, float x) {
    uint32_t bits;
    bn_put(type, &bits, 0, x, 1, 0);
    return bn_get(type, &bits, 0, 1, 0) == x || x != x || isinf(x);
}

static float within(uint32_t type, float x) {
    float most = type == BN_F16 ? 65504 : type == BN_BF16 ? 0x1.fep127f : __FLT_MAX__;
    return fminf(fmaxf(x, -most), most);
}

int BNNSRandomFillUniformFloat(BNNSRandomGenerator generator, BNNSNDArrayDescriptor *desc, float a, float b) {
    Generator *g = generator;
    View v;
    if (!g || !fill_view(desc, &v) || !bn_is_float(v.type)) return BN_FAIL;
    a = within(v.type, a), b = within(v.type, b);
    if (b <= a || !holds(v.type, a) || !holds(v.type, b)) return BN_FAIL;
    size_t i[BN_RANK] = {0};
    if (!bn_count(&v)) return 0;
    os_unfair_lock_lock(&g->lock);
    do bn_put(v.type, v.p, bn_off(&v, i), fmaf(unit(g), b - a, a), 1, 0);
    while (bn_next(i, v.n, v.rank));
    os_unfair_lock_unlock(&g->lock);
    return 0;
}

/* Box and Muller's method makes pairs; a row's odd last one is dropped. */
int BNNSRandomFillNormalFloat(BNNSRandomGenerator generator, BNNSNDArrayDescriptor *desc, float mean, float stddev) {
    Generator *g = generator;
    View v;
    if (!g || !fill_view(desc, &v) || !bn_is_float(v.type)) return BN_FAIL;
    if (stddev <= 0 || !holds(v.type, mean) || !holds(v.type, stddev)) return BN_FAIL;
    size_t i[BN_RANK] = {0};
    if (!bn_count(&v)) return 0;
    os_unfair_lock_lock(&g->lock);
    float second = 0;
    do {
        float x = second;
        if (i[0] % 2 == 0) {
            float radius = sqrtf(-2 * logf(unit(g))), angle = 2 * (float)M_PI * unit(g);
            x = radius * cosf(angle);
            second = radius * sinf(angle);
        }
        bn_put(v.type, v.p, bn_off(&v, i), mean + stddev * x, 1, 0);
    } while (bn_next(i, v.n, v.rank));
    os_unfair_lock_unlock(&g->lock);
    return 0;
}

/* Integers below range: as many bits of a word as the range has, the next ones while they are out
 * of it, and another word once each of its bits was used. Alone, a small type has a word of 32
 * bits. A block of 64 bytes has words of the type's size and goes in step: until every element has
 * a number, all of them take their next one that is in range. */
enum { BLOCK = 64 };

static void below(Generator *g, uint64_t range, int width, uint64_t *out, size_t n) {
    int bits = 64 - __builtin_clzll(range);
    uint64_t mask = bits == 64 ? UINT64_MAX : (1ull << bits) - 1, w[BLOCK];
    size_t missing = n;
    for (size_t k = 0; k < n; k++) out[k] = range;
    while (missing) {
        for (size_t k = 0; k < n; k++) {
            w[k] = 0;
            take(g, &w[k], (size_t)width / 8);
            if (width == 64 && n == 1) w[k] = w[k] >> 32 | w[k] << 32; /* alone, the upper half first */
        }
        for (int left = width; missing && left >= bits; left -= bits)
            for (size_t k = 0; k < n; k++) {
                uint64_t r = w[k] & mask;
                if (r < range) missing -= out[k] == range, out[k] = r;
                if (bits < 64) w[k] = w[k] >> bits | w[k] << (64 - bits);
            }
    }
}

int BNNSRandomFillUniformInt(BNNSRandomGenerator generator, BNNSNDArrayDescriptor *desc, int64_t a, int64_t b) {
    Generator *g = generator;
    View v;
    if (!g || !fill_view(desc, &v) || !bn_is_int(v.type) || v.type == BNNSDataTypeBoolean) return BN_FAIL;
    size_t bytes = bn_type_size(v.type);
    bool is_signed = !(v.type & BNNSDataTypeUIntBit);
    if (bytes < 8 || !is_signed) {
        int64_t low = is_signed ? -(1ll << (8 * bytes - 1)) : 0;
        int64_t high = bytes == 8 ? INT64_MAX : is_signed ? -low - 1 : (1ll << (8 * bytes)) - 1;
        a = a < low ? low : a > high ? high : a;
        b = b < low ? low : b > high ? high : b;
    }
    if (b <= a) return BN_FAIL;
    uint64_t range = (uint64_t)b - (uint64_t)a;
    size_t i[BN_RANK] = {0}, block = v.s[0] == 1 ? BLOCK / bytes : 1, row = v.n[0];
    if (!bn_count(&v)) return 0;
    v.n[0] = 1; /* i now runs over the rows */
    os_unfair_lock_lock(&g->lock);
    do {
        for (size_t k = 0, n; k < row; k += n) {
            uint64_t r[BLOCK];
            n = row - k < block ? 1 : block;
            below(g, range, n > 1 ? 8 * (int)bytes : bytes == 8 ? 64 : 32, r, n);
            for (size_t e = 0; e < n; e++) {
                int64_t x = (int64_t)((uint64_t)a + r[e]);
                memcpy(v.p + (bn_off(&v, i) + (k + e) * v.s[0]) * bytes, &x, bytes);
            }
        }
    } while (bn_next(i, v.n, v.rank));
    os_unfair_lock_unlock(&g->lock);
    return 0;
}

/* The axis closest in memory holds a distribution's probabilities, and the draws from it. */
int BNNSRandomFillCategoricalFloat(BNNSRandomGenerator generator, const BNNSNDArrayDescriptor *desc,
    const BNNSNDArrayDescriptor *probabilities, bool log_probabilities) {
    Generator *g = generator;
    View v, p;
    if (!g || !desc || !probabilities || !bn_view(desc, &v) || !bn_view(probabilities, &p) || !v.p || !p.p) return BN_FAIL;
    if (!bn_is_float(v.type) || !bn_is_float(p.type) || v.rank != p.rank) return BN_FAIL;
    int inner = bn_first_major(desc->layout) ? v.rank - 1 : 0;
    if (bn_first_major(probabilities->layout) != bn_first_major(desc->layout)) return BN_FAIL;
    for (int k = 0; k < v.rank; k++) if (k != inner && v.n[k] > p.n[k]) return BN_FAIL;
    size_t classes = p.n[inner], draws = v.n[inner], i[BN_RANK] = {0};
    if (!classes || !bn_count(&v)) return classes ? 0 : BN_FAIL;
    float *upto = malloc(classes * sizeof *upto);
    if (!upto) return BN_FAIL;
    v.n[inner] = 1; /* i now runs over the distributions */
    os_unfair_lock_lock(&g->lock);
    do {
        size_t from = bn_off(&p, i), to = bn_off(&v, i);
        float top = -INFINITY, sum = 0;
        for (size_t c = 0; log_probabilities && c < classes; c++) top = fmaxf(top, bn_vget(&p, from + c * p.s[inner]));
        for (size_t c = 0; c < classes; c++) {
            float x = bn_vget(&p, from + c * p.s[inner]);
            upto[c] = sum += log_probabilities ? expf(x - top) : x;
        }
        for (size_t k = 0; k < draws; k++) {
            float u = unit(g) * sum;
            size_t c = 0;
            while (c + 1 < classes && upto[c] <= u) c++;
            bn_vput(&v, to + k * v.s[inner], (float)c);
        }
    } while (bn_next(i, v.n, v.rank));
    os_unfair_lock_unlock(&g->lock);
    free(upto);
    return 0;
}
