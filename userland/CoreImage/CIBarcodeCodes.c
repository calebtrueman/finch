/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Barcodes from messages and codewords (CIBarcodeCodes.h). The choices the standards leave
 * open, such as when to change the character set or which shape to take, are the ones macOS
 * makes, found by reading its codes back.
 */
#include "CIBarcodeCodes.h"
#include <math.h>
#include <stdlib.h>
#include <string.h>

static Modules
modules(int w, int h)
{
    return (Modules){w, h, calloc((size_t)w * (size_t)h, 1)};
}

/* Bits, appended the highest first. */
typedef struct {
    uint8_t *b; /* one per byte */
    size_t n, room;
} Bits;

static void
put(Bits *s, uint32_t v, int bits)
{
    if (s->n + (size_t)bits > s->room)
        s->b = realloc(s->b, s->room = (s->n + (size_t)bits) * 2);
    for (int i = bits - 1; i >= 0; i--)
        s->b[s->n++] = v >> i & 1;
}

static uint32_t
take(const Bits *s, size_t at, int bits)
{
    uint32_t v = 0;
    for (int i = 0; i < bits; i++)
        v = v << 1 | (at + (size_t)i < s->n ? s->b[at + (size_t)i] : 0);
    return v;
}

/* --- Reed-Solomon over GF(2^bits) --- */

/* The n check words after data, for a generator with the roots a^first... */
static void
check_words(const uint16_t *data, int count, uint16_t *check, int n, int bits, int polynomial, int first)
{
    int size = 1 << bits;
    int *exp = malloc((size_t)size * 2 * sizeof *exp), *log = malloc((size_t)size * sizeof *log);
    for (int i = 0, x = 1; i < size - 1; i++) {
        exp[i] = exp[i + size - 1] = x;
        log[x] = i;
        if ((x <<= 1) >= size)
            x ^= polynomial;
    }
    int *g = calloc((size_t)n + 1, sizeof *g); /* the highest power first, g[0] = 1 */
    g[0] = 1;
    for (int i = 0; i < n; i++)
        for (int j = i + 1; j > 0; j--)
            if (g[j - 1])
                g[j] ^= exp[log[g[j - 1]] + (first + i) % (size - 1)];
    memset(check, 0, (size_t)n * sizeof *check);
    for (int i = 0; i < count; i++) {
        int lead = data[i] ^ check[0];
        memmove(check, check + 1, (size_t)(n - 1) * sizeof *check);
        check[n - 1] = 0;
        if (lead)
            for (int j = 0; j < n; j++)
                if (g[j + 1])
                    check[j] ^= (uint16_t)exp[log[lead] + log[g[j + 1]]];
    }
    free(g);
    free(log);
    free(exp);
}

/* --- QR --- */

static const uint8_t qr_check[4][40] = {
    {7,  10, 15, 20, 26, 18, 20, 24, 30, 18, 20, 24, 26, 30, 22, 24, 28, 30, 28, 28,
     28, 28, 30, 30, 26, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30},
    {10, 16, 26, 18, 24, 16, 18, 22, 22, 26, 30, 22, 22, 24, 24, 28, 28, 26, 26, 26,
     26, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28, 28},
    {13, 22, 18, 26, 18, 24, 18, 22, 20, 24, 28, 26, 24, 20, 30, 24, 28, 28, 26, 30,
     28, 30, 30, 30, 30, 28, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30},
    {17, 28, 22, 16, 22, 28, 26, 26, 24, 28, 24, 28, 22, 24, 24, 30, 28, 28, 26, 28,
     30, 24, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30, 30},
};
static const uint8_t qr_blocks[4][40] = {
    {1, 1, 1, 1,  1,  2,  2,  2,  2,  4,  4,  4,  4,  4,  6,  6,  6,  6,  7,  8,
     8, 9, 9, 10, 12, 12, 12, 13, 14, 15, 16, 17, 18, 19, 19, 20, 21, 22, 24, 25},
    {1,  1,  1,  2,  2,  4,  4,  4,  5,  5,  5,  8,  9,  9,  10, 10, 11, 13, 14, 16,
     17, 17, 18, 20, 21, 23, 25, 26, 28, 29, 31, 33, 35, 37, 38, 40, 43, 45, 47, 49},
    {1,  1,  2,  2,  4,  4,  6,  6,  8,  8,  8,  10, 12, 16, 12, 17, 16, 18, 21, 20,
     23, 23, 25, 27, 29, 34, 34, 35, 38, 40, 43, 45, 48, 51, 53, 56, 59, 62, 65, 68},
    {1,  1,  2,  4,  4,  4,  5,  6,  8,  8,  11, 11, 16, 16, 18, 16, 19, 21, 25, 25,
     25, 34, 30, 32, 35, 37, 40, 42, 45, 48, 51, 54, 57, 60, 63, 66, 70, 74, 77, 81},
};

/* All the codewords there's room for. */
static int
qr_capacity(int version)
{
    int bits = (16 * version + 128) * version + 64;
    if (version >= 2) {
        int marks = version / 7 + 2;
        bits -= (25 * marks - 10) * marks - 55;
        if (version >= 7)
            bits -= 36;
    }
    return bits / 8;
}

int
qr_data_codewords(int version, int level)
{
    if (version < 1 || version > 40 || level < 0 || level > 3)
        return 0;
    return qr_capacity(version) - qr_check[level][version - 1] * qr_blocks[level][version - 1];
}

static const char qr_alphanumerics[] = "0123456789ABCDEFGHIJKLMNOPQRSTUVWXYZ $%*+-./:";

enum { NUMERIC, ALPHANUMERIC, BYTES, MODES };

static bool
qr_fits(int mode, uint8_t c)
{
    return mode == BYTES || (mode == NUMERIC ? c >= '0' && c <= '9' : c && strchr(qr_alphanumerics, c));
}

static int
qr_count_bits(int mode, int version)
{
    static const int bits[MODES][3] = {{10, 12, 14}, {9, 11, 13}, {8, 16, 16}};
    return bits[mode][version < 10 ? 0 : version < 27 ? 1 : 2];
}

/* The message's bits, its modes chosen for the fewest. False when a part is too long to count. */
static bool
qr_encode(const uint8_t *s, size_t n, int version, Bits *out)
{
    /* the cost, in sixths of bits, of getting past each character in each mode */
    static const int each[MODES] = {20, 33, 48};
    int cost[MODES];
    uint8_t(*from)[MODES] = malloc((n + 1) * sizeof *from), *mode = malloc(n + 1);
    for (int m = 0; m < MODES; m++)
        cost[m] = (4 + qr_count_bits(m, version)) * 6;
    for (size_t i = 0; i < n; i++) {
        int now[MODES];
        for (int m = 0; m < MODES; m++) {
            now[m] = qr_fits(m, s[i]) && cost[m] < INT32_MAX / 2 ? cost[m] + each[m] : INT32_MAX / 2;
            from[i][m] = (uint8_t)m;
        }
        for (int to = 0; to < MODES; to++) /* change after it */
            for (int m = 0; m < MODES; m++) {
                int changed = (now[m] + 5) / 6 * 6 + (4 + qr_count_bits(to, version)) * 6;
                if (qr_fits(m, s[i]) && changed < now[to])
                    now[to] = changed, from[i][to] = (uint8_t)m;
            }
        memcpy(cost, now, sizeof cost);
    }
    int best = 0;
    for (int m = 1; m < MODES; m++)
        if (cost[m] < cost[best])
            best = m;
    for (size_t i = n; i-- > 0;)
        mode[i] = (uint8_t)(best = from[i][best]);
    bool ok = true;
    for (size_t i = 0, j; i < n; i = j) {
        int m = mode[i];
        for (j = i; j < n && mode[j] == m; j++)
            ;
        int width = qr_count_bits(m, version);
        if (j - i >= (size_t)1 << width)
            ok = false;
        put(out, 1u << m, 4);
        put(out, (uint32_t)(j - i), width);
        for (size_t k = i; k < j;) {
            uint32_t v = 0;
            size_t left = j - k;
            if (m == NUMERIC) {
                size_t digits = left < 3 ? left : 3;
                for (size_t d = 0; d < digits; d++)
                    v = v * 10 + s[k + d] - '0';
                put(out, v, (int)digits * 3 + 1);
                k += digits;
            } else if (m == ALPHANUMERIC) {
                v = (uint32_t)(strchr(qr_alphanumerics, s[k]) - qr_alphanumerics);
                if (left >= 2)
                    v = v * 45 + (uint32_t)(strchr(qr_alphanumerics, s[k + 1]) - qr_alphanumerics);
                put(out, v, left >= 2 ? 11 : 6);
                k += left >= 2 ? 2 : 1;
            } else {
                put(out, s[k++], 8);
            }
        }
    }
    free(from);
    free(mode);
    return ok;
}

uint8_t *
qr_codewords(const uint8_t *message, size_t n, int level, int *version)
{
    for (int v = 1; v <= 40; v++) {
        Bits s = {0};
        size_t room = (size_t)qr_data_codewords(v, level) * 8;
        if (!qr_encode(message, n, v, &s) || s.n > room) {
            free(s.b);
            continue;
        }
        if (!n) /* bytes, but none */
            put(&s, 1u << BYTES, 4), put(&s, 0, 8);
        put(&s, 0, room - s.n < 4 ? (int)(room - s.n) : 4);
        put(&s, 0, (int)(-s.n & 7));
        for (uint32_t pad = 0xec; s.n < room; pad ^= 0xec ^ 0x11)
            put(&s, pad, 8);
        uint8_t *words = malloc(room / 8);
        for (size_t i = 0; i < room / 8; i++)
            words[i] = (uint8_t)take(&s, i * 8, 8);
        free(s.b);
        *version = v;
        return words;
    }
    return NULL;
}

typedef struct {
    int size;
    uint8_t *m, *fixed; /* fixed: not data */
} QR;

static void
qr_set(QR *q, int x, int y, bool dark)
{
    if (x < 0 || y < 0 || x >= q->size || y >= q->size)
        return;
    q->m[y * q->size + x] = dark;
    q->fixed[y * q->size + x] = 1;
}

static void
qr_format(QR *q, int level, int mask)
{
    static const int code[4] = {1, 0, 3, 2};
    int data = code[level] << 3 | mask, rest = data;
    for (int i = 0; i < 10; i++)
        rest = rest << 1 ^ (rest >> 9) * 0x537;
    int bits = (data << 10 | rest) ^ 0x5412, s = q->size;
    for (int i = 0; i < 15; i++) {
        bool on = bits >> i & 1;
        if (i < 6)
            qr_set(q, 8, i, on);
        else if (i < 8)
            qr_set(q, 8, i + 1, on);
        else if (i == 8)
            qr_set(q, 7, 8, on);
        else
            qr_set(q, 14 - i, 8, on);
        if (i < 8)
            qr_set(q, s - 1 - i, 8, on);
        else
            qr_set(q, 8, s - 15 + i, on);
    }
    qr_set(q, 8, s - 8, true);
}

static void
qr_patterns(QR *q, int version)
{
    int s = q->size;
    for (int i = 0; i < s; i++) {
        qr_set(q, 6, i, i % 2 == 0);
        qr_set(q, i, 6, i % 2 == 0);
    }
    const int corners[3][2] = {{3, 3}, {s - 4, 3}, {3, s - 4}};
    for (int k = 0; k < 3; k++)
        for (int dy = -4; dy <= 4; dy++)
            for (int dx = -4; dx <= 4; dx++) {
                int far = abs(dx) > abs(dy) ? abs(dx) : abs(dy);
                qr_set(q, corners[k][0] + dx, corners[k][1] + dy, far != 2 && far != 4);
            }
    if (version >= 2) {
        int marks = version / 7 + 2, step = (version * 8 + marks * 3 + 5) / (marks * 4 - 4) * 2, at[7] = {6};
        for (int i = marks - 1, p = s - 7; i >= 1; i--, p -= step)
            at[i] = p;
        for (int i = 0; i < marks; i++)
            for (int j = 0; j < marks; j++) {
                if ((i == 0 && j == 0) || (i == 0 && j == marks - 1) || (i == marks - 1 && j == 0))
                    continue;
                for (int dy = -2; dy <= 2; dy++)
                    for (int dx = -2; dx <= 2; dx++)
                        qr_set(q, at[i] + dx, at[j] + dy, (abs(dx) > abs(dy) ? abs(dx) : abs(dy)) != 1);
            }
    }
    qr_format(q, 0, 0); /* its place, for now */
    if (version >= 7) {
        int rest = version;
        for (int i = 0; i < 12; i++)
            rest = rest << 1 ^ (rest >> 11) * 0x1f25;
        long bits = (long)version << 12 | rest;
        for (int i = 0; i < 18; i++) {
            bool on = bits >> i & 1;
            qr_set(q, s - 11 + i % 3, i / 3, on);
            qr_set(q, i / 3, s - 11 + i % 3, on);
        }
    }
}

static bool
qr_masked(int mask, int x, int y)
{
    switch (mask) {
    case 0: return (x + y) % 2 == 0;
    case 1: return y % 2 == 0;
    case 2: return x % 3 == 0;
    case 3: return (x + y) % 3 == 0;
    case 4: return (x / 3 + y / 2) % 2 == 0;
    case 5: return x * y % 2 + x * y % 3 == 0;
    case 6: return (x * y % 2 + x * y % 3) % 2 == 0;
    default: return ((x + y) % 2 + x * y % 3) % 2 == 0;
    }
}

static void
qr_mask(QR *q, int mask)
{
    for (int y = 0; y < q->size; y++)
        for (int x = 0; x < q->size; x++)
            if (!q->fixed[y * q->size + x])
                q->m[y * q->size + x] ^= qr_masked(mask, x, y);
}

/* How hard to read it is, by the standard's four rules. As macOS counts them, a finder's bars need all
   four light modules inside the symbol, and those with light on both sides count once; and how far the
   dark ones are from half isn't rounded. */
static double
qr_penalty(const QR *q)
{
    static const uint8_t finder[7] = {1, 0, 1, 1, 1, 0, 1};
    int s = q->size, points = 0, dark = 0;
    for (int way = 0; way < 2; way++)
        for (int a = 0; a < s; a++) {
            const uint8_t *line = way ? q->m + a : q->m + a * s;
            int step = way ? s : 1, run = 0;
#define AT(i) line[(i) * step]
            for (int b = 0; b < s; b++) {
                run = b && AT(b) == AT(b - 1) ? run + 1 : 1;
                points += run == 5 ? 3 : run > 5 ? 1 : 0;
                if (b + 7 > s)
                    continue;
                bool is = true, before = b >= 4, after = b + 11 <= s;
                for (int i = 0; i < 7 && is; i++)
                    is = AT(b + i) == finder[i];
                for (int i = 0; i < 4 && is; i++) {
                    before = before && !AT(b - 1 - i);
                    after = after && !AT(b + 7 + i);
                }
                if (is && (before || after))
                    points += 40;
            }
#undef AT
        }
    for (int y = 0; y < s; y++)
        for (int x = 0; x < s; x++) {
            const uint8_t *p = q->m + y * s + x;
            dark += *p;
            if (x + 1 < s && y + 1 < s && p[0] == p[1] && p[0] == p[s] && p[0] == p[s + 1])
                points += 3;
        }
    return points + fabs(dark * 200.0 / (s * s) - 100);
}

Modules
qr_modules(const uint8_t *codewords, int version, int level, int mask)
{
    int data = qr_data_codewords(version, level), all = qr_capacity(version);
    int blocks = qr_blocks[level][version - 1], checks = qr_check[level][version - 1];
    int brief = data / blocks, longer = data % blocks; /* the last ones have a codeword more */
    uint16_t *block = malloc((size_t)(brief + 1) * sizeof *block), *check = malloc((size_t)checks * sizeof *check);
    uint8_t *stream = malloc((size_t)all);
    for (int b = 0, at = 0; b < blocks; b++) {
        int extra = b >= blocks - longer, n = brief + extra;
        for (int i = 0; i < n; i++) {
            block[i] = codewords[at++];
            stream[i < brief ? i * blocks + b : brief * blocks + b - (blocks - longer)] = (uint8_t)block[i];
        }
        check_words(block, n, check, checks, 8, 0x11d, 0);
        for (int i = 0; i < checks; i++)
            stream[data + i * blocks + b] = (uint8_t)check[i];
    }
    free(block);
    free(check);
    int s = version * 4 + 17;
    Modules made = modules(s, s);
    QR q = {s, made.m, calloc((size_t)(s * s), 1)};
    qr_patterns(&q, version);
    size_t bit = 0;
    for (int right = s - 1; right >= 1; right -= 2) {
        if (right == 6)
            right = 5;
        for (int v = 0; v < s; v++)
            for (int j = 0; j < 2; j++) {
                int x = right - j, y = (right + 1) & 2 ? v : s - 1 - v;
                if (!q.fixed[y * s + x] && bit < (size_t)all * 8) {
                    q.m[y * s + x] = stream[bit / 8] >> (7 - bit % 8) & 1;
                    bit++;
                }
            }
    }
    free(stream);
    if (mask < 0) {
        double least = INFINITY;
        for (int i = 0; i < 8; i++) {
            qr_mask(&q, i);
            qr_format(&q, level, i);
            double points = qr_penalty(&q);
            if (points < least)
                least = points, mask = i;
            qr_mask(&q, i);
        }
    }
    qr_mask(&q, mask);
    qr_format(&q, level, mask);
    free(q.fixed);
    return made;
}

/* --- Aztec --- */

int
aztec_word_bits(int layers)
{
    return layers <= 2 ? 6 : layers <= 8 ? 8 : layers <= 22 ? 10 : 12;
}

static int
aztec_bits(bool compact, int layers)
{
    return ((compact ? 88 : 112) + 16 * layers) * layers;
}

int
aztec_capacity(bool compact, int layers)
{
    return aztec_bits(compact, layers) / aztec_word_bits(layers);
}

/* The character sets, and their characters' codes. */
enum { UPPER, LOWER, MIXED, DIGIT, PUNCT, SETS };

static int
aztec_code(int set, const uint8_t *s, size_t left, int *used)
{
    uint8_t c = s[0];
    *used = 1;
    switch (set) {
    case UPPER: return c == ' ' ? 1 : c >= 'A' && c <= 'Z' ? c - 'A' + 2 : -1;
    case LOWER: return c == ' ' ? 1 : c >= 'a' && c <= 'z' ? c - 'a' + 2 : -1;
    case DIGIT: return c == ' ' ? 1 : c >= '0' && c <= '9' ? c - '0' + 2 : c == ',' ? 12 : c == '.' ? 13 : -1;
    case MIXED: {
        static const uint8_t mixed[] = {0, ' ', 1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 27, 28, 29, 30, 31, '@', '\\', '^', '_', '`', '|', '~', 127};
        for (size_t i = 1; i < sizeof mixed; i++)
            if (mixed[i] == c)
                return (int)i;
        return -1;
    }
    default: {
        if (left > 1 && ((c == '\r' && s[1] == '\n') || ((c == '.' || c == ',' || c == ':') && s[1] == ' '))) {
            *used = 2;
            return c == '\r' ? 2 : c == '.' ? 3 : c == ',' ? 4 : 5;
        }
        static const char punct[] = "\r!\"#$%&'()*+,-./:;<=>?[]{}";
        const char *p = c ? strchr(punct, c) : NULL;
        return p ? (p == punct ? 1 : (int)(p - punct) + 5) : -1;
    }
    }
}

/* From one set to another for good: how many bits, and the bits, by way of others. */
static const struct {
    uint8_t n;
    uint16_t bits;
} aztec_latch[SETS][SETS] = {
    /* to upper        lower                mixed                digit                punctuation */
    {{0, 0},           {5, 28},             {5, 29},             {5, 30},             {10, 29 << 5 | 30}},
    {{9, 30 << 4 | 14}, {0, 0},             {5, 29},             {5, 30},             {10, 29 << 5 | 30}},
    {{5, 29},          {5, 28},             {0, 0},              {10, 29 << 5 | 30},  {5, 30}},
    {{4, 14},          {9, 14 << 5 | 28},   {9, 14 << 5 | 29},   {0, 0},              {14, 14 << 10 | 29 << 5 | 30}},
    {{5, 31},          {10, 31 << 5 | 28},  {10, 31 << 5 | 29},  {10, 31 << 5 | 30},  {0, 0}},
};

/* The cheapest way found to have written the message up to some place and be in a set, or in a run of
   bytes, which keeps only the best of its own ways and with it the set that comes after the run. */
enum { RUN = SETS, WAYS };
enum { PLAIN, SHIFT_PUNCT, SHIFT_UPPER, BYTE_RUN };
typedef struct {
    int cost, from; /* place * WAYS + set */
    int after, run;
    uint8_t how;
} Way;

static Bits
aztec_encode(const uint8_t *s, size_t n)
{
    Way *ways = malloc((n + 2) * WAYS * sizeof *ways);
    for (size_t i = 0; i < (n + 2) * WAYS; i++)
        ways[i] = (Way){INT32_MAX / 2, -1, 0, 0, PLAIN};
    ways[UPPER].cost = 0;
#define TRY(at, new_cost, after, run, how)                                                                      \
    do {                                                                                                        \
        Way *w = &ways[(at) * WAYS + (size_t)to];                                                               \
        if ((new_cost) < w->cost)                                                                               \
            *w = (Way){new_cost, (int)(i * WAYS) + from, after, run, how};                                      \
    } while (0)
    /* which one macOS takes when two are as short: the set it's in already, then in this order */
    static const int order[WAYS] = {UPPER, LOWER, MIXED, PUNCT, DIGIT, RUN};
    for (size_t i = 0; i < n; i++)
        for (int to = 0; to < WAYS; to++)
            for (int k = -1; k < WAYS; k++) {
                int from = k < 0 ? to : order[k];
                const Way here = ways[i * WAYS + (size_t)from];
                if ((k >= 0 && from == to) || here.cost >= INT32_MAX / 2)
                    continue;
                if (to == RUN) {
                    if (from == RUN) {
                        TRY(i + 1, here.cost + 8 + (here.run == 31 ? 11 : 0), here.after, here.run + 1, BYTE_RUN);
                    } else { /* begun from upper, lower or mixed */
                        int by = from <= MIXED ? from : UPPER;
                        TRY(i + 1, here.cost + aztec_latch[from][by].n + 5 + 5 + 8, by, 1, BYTE_RUN);
                    }
                    continue;
                }
                int in = from == RUN ? here.after : from, used;
                int cost = here.cost + aztec_latch[in][to].n + (to == DIGIT ? 4 : 5);
                if (aztec_code(to, s + i, 1, &used) >= 0)
                    TRY(i + 1, cost, 0, 0, PLAIN);
                /* two at once; not those that digits have too, when coming from there */
                if (to == PUNCT && aztec_code(to, s + i, n - i, &used) >= 0 && used == 2 && !(in == DIGIT && s[i] != ':' && s[i] != '\r'))
                    TRY(i + 2, cost, 0, 0, PLAIN);
                /* for one character only */
                if (to != PUNCT && aztec_code(PUNCT, s + i, 1, &used) >= 0)
                    TRY(i + 1, cost + 5, 0, 0, SHIFT_PUNCT);
                if ((to == LOWER || to == DIGIT) && aztec_code(UPPER, s + i, 1, &used) >= 0)
                    TRY(i + 1, cost + 5, 0, 0, SHIFT_UPPER);
            }
#undef TRY
    int at = (int)(n * WAYS);
    for (int k = 1; k < WAYS; k++)
        if (ways[n * WAYS + (size_t)order[k]].cost < ways[at].cost)
            at = (int)(n * WAYS) + order[k];
    int count = 0, *path = malloc((n + 1) * sizeof *path);
    for (int i = at; ways[i].from >= 0; i = ways[i].from)
        path[count++] = i;
    Bits out = {0};
    int set = UPPER;
    while (count--) {
        const Way *w = &ways[path[count]];
        size_t i = (size_t)w->from / WAYS, end = (size_t)path[count] / WAYS;
        int to = path[count] % WAYS, used;
        if (to == RUN) {
            for (; count && path[count - 1] % WAYS == RUN && ways[path[count - 1]].run > 1; count--)
                end = (size_t)path[count - 1] / WAYS;
            size_t run = end - i;
            put(&out, aztec_latch[set][w->after].bits, aztec_latch[set][w->after].n);
            set = w->after;
            put(&out, 31, 5);
            put(&out, run > 31 ? 0 : (uint32_t)run, 5);
            if (run > 31)
                put(&out, (uint32_t)run - 31, 11);
            for (; i < end; i++)
                put(&out, s[i], 8);
            continue;
        }
        put(&out, aztec_latch[set][to].bits, aztec_latch[set][to].n);
        set = to;
        int width = to == DIGIT ? 4 : 5;
        if (w->how == PLAIN) {
            put(&out, (uint32_t)aztec_code(to, s + i, end - i, &used), width);
        } else {
            put(&out, w->how == SHIFT_PUNCT ? 0 : to == DIGIT ? 15 : 28, width);
            put(&out, (uint32_t)aztec_code(w->how == SHIFT_PUNCT ? PUNCT : UPPER, s + i, 1, &used), 5);
        }
    }
    free(path);
    free(ways);
    return out;
}

/* The bits as words that are neither all 0 nor all 1. */
static Bits
aztec_stuffed(const Bits *in, int word)
{
    Bits out = {0};
    uint32_t high = (1u << word) - 2;
    for (size_t i = 0; i < in->n; i += (size_t)word) {
        uint32_t v = 0;
        for (int j = 0; j < word; j++)
            v = v << 1 | (i + (size_t)j >= in->n ? 1 : in->b[i + (size_t)j]);
        if ((v & high) == high)
            put(&out, v & high, word), i--;
        else if ((v & high) == 0)
            put(&out, v | 1, word), i--;
        else
            put(&out, v, word);
    }
    return out;
}

Aztec
aztec_codewords(const uint8_t *message, size_t n, int percent, int layers, int compact)
{
    Bits plain = aztec_encode(message, n);
    Aztec made = {0};
    /* the compact ones first, of up to three layers unless they're asked for, then the full ones */
    for (int i = 0; i < 36 && !made.payload; i++) {
        bool small = i < 4;
        int l = small ? i + 1 : i - 3;
        if ((layers && l != layers) || (small ? compact == 0 : compact > 0))
            continue;
        if (compact < 0 && (small ? l == 4 : !layers && l < 4))
            continue;
        int word = aztec_word_bits(l), room = aztec_capacity(small, l) * word;
        if ((long)(plain.n + 3) * 100 > (long)room * (100 - percent))
            continue;
        Bits s = aztec_stuffed(&plain, word);
        if (s.n < (size_t)room && s.n <= (size_t)word * (small ? 64 : 2048)) {
            made = (Aztec){small, l, (int)s.n / word, calloc(s.n / 8 + 1, 1), (s.n + 7) / 8};
            for (size_t b = 0; b < s.n; b++)
                made.payload[b / 8] |= (uint8_t)(s.b[b] << (7 - b % 8));
        }
        free(s.b);
    }
    free(plain.b);
    return made;
}

Modules
aztec_modules(const uint8_t *payload, size_t size, bool compact, int layers, int words)
{
    int word = aztec_word_bits(layers), room = aztec_bits(compact, layers), all = room / word, checks = all - words;
    static const int polynomials[13] = {[6] = 0x43, [8] = 0x12d, [10] = 0x409, [12] = 0x1069};
    uint16_t *data = calloc((size_t)all + 1, sizeof *data);
    for (int i = 0; i < words; i++)
        for (int b = 0; b < word; b++) {
            size_t bit = (size_t)(i * word + b);
            data[i] = (uint16_t)(data[i] << 1 | (bit / 8 < size ? payload[bit / 8] >> (7 - bit % 8) & 1 : 0));
        }
    check_words(data, words, data + words, checks, word, polynomials[word], 1);
    Bits s = {0};
    put(&s, 0, room % word);
    for (int i = 0; i < all; i++)
        put(&s, data[i], word);
    free(data);

    int base = (compact ? 11 : 14) + layers * 4, side = compact ? base : base + 1 + 2 * ((base / 2 - 1) / 15);
    Modules made = modules(side, side);
    uint8_t *m = made.m;
#define DARK(x, y) (m[(y) * side + (x)] = 1)
    int *line = malloc((size_t)base * sizeof *line); /* where the data's rows are among the grid's */
    if (compact)
        for (int i = 0; i < base; i++)
            line[i] = i;
    else
        for (int i = 0; i < base / 2; i++) {
            int far = i + i / 15;
            line[base / 2 - i - 1] = side / 2 - far - 1;
            line[base / 2 + i] = side / 2 + far + 1;
        }
    size_t row = 0;
    for (int i = 0; i < layers; i++) {
        int length = (layers - i) * 4 + (compact ? 9 : 12);
        for (int j = 0; j < length; j++)
            for (int k = 0; k < 2; k++) {
                size_t at = row + (size_t)(j * 2 + k), quarter = (size_t)length * 2;
                int near = line[i * 2 + k], along = line[i * 2 + j], far = line[base - 1 - i * 2 - k], away = line[base - 1 - i * 2 - j];
                if (s.b[at])
                    DARK(near, along);
                if (s.b[at + quarter])
                    DARK(along, far);
                if (s.b[at + quarter * 2])
                    DARK(far, away);
                if (s.b[at + quarter * 3])
                    DARK(away, near);
            }
        row += (size_t)length * 8;
    }
    free(line);
    free(s.b);

    /* the mode message, around the bull's eye */
    Bits mode = {0};
    put(&mode, (uint32_t)layers - 1, compact ? 2 : 5);
    put(&mode, (uint32_t)words - 1, compact ? 6 : 11);
    int count = compact ? 2 : 4, parity = compact ? 5 : 6;
    uint16_t nibbles[4], check[6];
    for (int i = 0; i < count; i++)
        nibbles[i] = (uint16_t)take(&mode, (size_t)i * 4, 4);
    check_words(nibbles, count, check, parity, 4, 0x13, 1);
    for (int i = 0; i < parity; i++)
        put(&mode, check[i], 4);
    int c = side / 2, reach = compact ? 5 : 7, bits = compact ? 7 : 10;
    for (int i = 0; i < bits; i++) {
        int p = c - (compact ? 3 : 5) + i + (compact ? 0 : i / 5);
        if (mode.b[i])
            DARK(p, c - reach);
        if (mode.b[i + bits])
            DARK(c + reach, p);
        if (mode.b[3 * bits - 1 - i])
            DARK(p, c + reach);
        if (mode.b[4 * bits - 1 - i])
            DARK(c - reach, p);
    }
    free(mode.b);
    for (int r = 0; r < reach; r += 2)
        for (int i = c - r; i <= c + r; i++)
            DARK(i, c - r), DARK(i, c + r), DARK(c - r, i), DARK(c + r, i);
    DARK(c - reach, c - reach), DARK(c - reach + 1, c - reach), DARK(c - reach, c - reach + 1);
    DARK(c + reach, c - reach), DARK(c + reach, c - reach + 1), DARK(c + reach, c + reach - 1);
    if (!compact)
        for (int i = 0, j = 0; i <= base / 2 - 1; i += 15, j += 16) /* the reference grid */
            for (int k = c & 1; k < side; k += 2)
                DARK(c - j, k), DARK(c + j, k), DARK(k, c - j), DARK(k, c + j);
#undef DARK
    return made;
}

/* --- PDF417 --- */

static const uint32_t pdf417_patterns[3][929] = {
#include "CIPDF417Patterns.inc"
};

typedef struct {
    uint16_t *w;
    size_t n, room;
} Words;

static void
add(Words *o, unsigned v)
{
    if (o->n == o->room)
        o->w = realloc(o->w, (o->room = o->room * 2 + 64) * sizeof *o->w);
    o->w[o->n++] = (uint16_t)v;
}

enum { ALPHA, SMALL, MIX, PUNCTUATION };
enum { TEXT = 900, BYTE = 901, NUMBER = 902, ONE_BYTE = 913, BYTE_SIXES = 924 };

static const char pdf417_mix[] = "0123456789&\r\t,:#-.$/+%*=^", pdf417_punctuation[] = ";<>@[\\]_`~!\r\t,:\n-.$/\"|*()?{}'";

static int
place(const char *in, uint8_t c)
{
    const char *p = c ? strchr(in, c) : NULL;
    return p ? (int)(p - in) : -1;
}

static bool is_digit(uint8_t c) { return c >= '0' && c <= '9'; }
static bool is_text(uint8_t c) { return c == '\t' || c == '\n' || c == '\r' || (c >= 32 && c <= 126); }

static size_t
digits_at(const uint8_t *s, size_t n, size_t i)
{
    size_t from = i;
    while (i < n && is_digit(s[i]))
        i++;
    return i - from;
}

/* Text up to where 13 digits or something else begins. */
static size_t
text_at(const uint8_t *s, size_t n, size_t i)
{
    size_t from = i;
    while (i < n && is_text(s[i])) {
        size_t digits = digits_at(s, n, i);
        if (digits >= 13)
            break;
        i += digits ? digits : 1;
    }
    return i - from;
}

/* Bytes up to where text or numbers would be better: macOS takes any text for it with five or more to go. */
static size_t
bytes_at(const uint8_t *s, size_t n, size_t i)
{
    size_t from = i;
    while (i < n && !(is_text(s[i]) && n - i >= 5))
        i++;
    return i == from ? 1 : i - from;
}

static void
pdf417_text(const uint8_t *s, size_t n, int *set, Words *out)
{
    uint8_t *v = malloc(n * 3 + 1);
    size_t k = 0;
    for (size_t i = 0; i < n;) {
        uint8_t c = s[i];
        bool capital = c == ' ' || (c >= 'A' && c <= 'Z'), small = c == ' ' || (c >= 'a' && c <= 'z');
        int mixed = c == ' ' ? 26 : place(pdf417_mix, c), punct = place(pdf417_punctuation, c);
        switch (*set) {
        case ALPHA:
            if (capital)
                v[k++] = c == ' ' ? 26 : c - 'A';
            else if (small || mixed >= 0) {
                *set = small ? SMALL : MIX;
                v[k++] = small ? 27 : 28;
                continue;
            } else
                v[k++] = 29, v[k++] = (uint8_t)punct;
            break;
        case SMALL:
            if (small)
                v[k++] = c == ' ' ? 26 : c - 'a';
            else if (capital)
                v[k++] = 27, v[k++] = c - 'A';
            else if (mixed >= 0) {
                *set = MIX;
                v[k++] = 28;
                continue;
            } else
                v[k++] = 29, v[k++] = (uint8_t)punct;
            break;
        case MIX:
            if (mixed >= 0)
                v[k++] = (uint8_t)mixed;
            else if (capital || small) {
                *set = capital ? ALPHA : SMALL;
                v[k++] = capital ? 28 : 27;
                continue;
            } else if (i + 1 < n && place(pdf417_punctuation, s[i + 1]) >= 0) {
                *set = PUNCTUATION;
                v[k++] = 25;
                continue;
            } else
                v[k++] = 29, v[k++] = (uint8_t)punct;
            break;
        default:
            if (punct < 0) {
                *set = ALPHA;
                v[k++] = 29;
                continue;
            }
            v[k++] = (uint8_t)punct;
        }
        i++;
    }
    if (k & 1)
        v[k++] = 29;
    for (size_t i = 0; i < k; i += 2)
        add(out, v[i] * 30u + v[i + 1]);
    free(v);
}

static void
pdf417_bytes(const uint8_t *s, size_t n, Words *out)
{
    size_t i = 0;
    for (; n - i >= 6; i += 6) {
        uint64_t v = 0;
        unsigned w[5];
        for (int j = 0; j < 6; j++)
            v = v << 8 | s[i + (size_t)j];
        for (int j = 4; j >= 0; j--)
            w[j] = v % 900, v /= 900;
        for (int j = 0; j < 5; j++)
            add(out, w[j]);
    }
    while (i < n)
        add(out, s[i++]);
}

static void
pdf417_number(const uint8_t *s, size_t n, Words *out)
{
    for (size_t i = 0; i < n; i += 44) {
        size_t count = n - i < 44 ? n - i : 44;
        uint16_t w[16] = {1}; /* base 900, the lowest first, of the digits with a 1 before them */
        int used = 1;
        for (size_t j = 0; j < count; j++) {
            unsigned carry = s[i + j] - '0';
            for (int k = 0; k < used; k++) {
                carry += w[k] * 10u;
                w[k] = carry % 900;
                carry /= 900;
            }
            if (carry)
                w[used++] = (uint16_t)carry;
        }
        while (used--)
            add(out, w[used]);
    }
}

static bool
all_are(const uint8_t *s, size_t n, bool (*is)(uint8_t))
{
    for (size_t i = 0; i < n; i++)
        if (!is(s[i]))
            return false;
    return true;
}

uint16_t *
pdf417_codewords(const uint8_t *s, size_t n, const PDF417Options *o, int *columns, int *rows)
{
    Words out = {0};
    add(&out, 0);
    int set = ALPHA, mode = TEXT;
    if (o->compaction == 1) {
        if (!all_are(s, n, is_digit))
            goto none;
        add(&out, NUMBER);
        pdf417_number(s, n, &out);
    } else if (o->compaction == 2) {
        if (!all_are(s, n, is_text))
            goto none;
        if (o->say_compaction)
            add(&out, TEXT);
        pdf417_text(s, n, &set, &out);
    } else if (o->compaction == 3) {
        add(&out, BYTE);
        pdf417_bytes(s, n, &out);
    } else {
        for (size_t i = 0, k; i < n; i += k) {
            size_t digits = digits_at(s, n, i), text = text_at(s, n, i);
            if (digits >= 13) {
                k = digits;
                add(&out, NUMBER);
                mode = NUMBER, set = ALPHA;
                pdf417_number(s + i, k, &out);
            } else if (text >= 5 || digits == n) {
                k = text;
                if (mode != TEXT || (o->say_compaction && !i))
                    add(&out, TEXT);
                if (mode != TEXT)
                    set = ALPHA;
                mode = TEXT;
                pdf417_text(s + i, k, &set, &out);
            } else {
                k = bytes_at(s, n, i);
                if (k == 1 && mode == TEXT) {
                    add(&out, ONE_BYTE);
                } else {
                    add(&out, k % 6 ? BYTE : BYTE_SIXES);
                    mode = BYTE, set = ALPHA;
                }
                pdf417_bytes(s + i, k, &out);
            }
        }
    }
    int level = o->level, count = (int)out.n;
    if (level < 0)
        level = count - 1 <= 40 ? 2 : count - 1 <= 160 ? 3 : count - 1 <= 320 ? 4 : 5;
    int checks = 2 << level, needed = count + checks;
    if (needed > 928)
        goto none;
    /* the shape nearest to the wanted one */
    double nearest = INFINITY;
    int c = 0, r = 0;
    for (int i = o->min_columns; i <= o->max_columns; i++) {
        int j = (needed + i - 1) / i;
        if (j < o->min_rows)
            j = o->min_rows;
        if (j > o->max_rows || i * j > 928)
            continue;
        double off = fabs((double)(17 * i + o->beside) / (PDF417_ROW * j + 2 * PDF417_MARGIN) - o->aspect);
        if (off <= nearest)
            nearest = off, c = i, r = j;
    }
    if (!c)
        goto none;
    while (out.n < (size_t)(c * r - checks))
        add(&out, TEXT);
    out.w[0] = (uint16_t)out.n;
    *columns = c, *rows = r;
    return out.w;
none:
    free(out.w);
    return NULL;
}

Modules
pdf417_modules(const uint16_t *codewords, int columns, int rows, bool compact)
{
    int count = codewords[0], checks = columns * rows - count, level = 0;
    while (level < 8 && 2 << level != checks)
        level++;
    if (count < 1 || checks != 2 << level)
        return (Modules){0};
    int *g = calloc((size_t)checks + 1, sizeof *g), *e = calloc((size_t)checks, sizeof *e);
    g[0] = 1; /* the product of x - 3^i, the highest power first */
    for (int i = 0, root = 3; i < checks; i++, root = root * 3 % 929)
        for (int j = i + 1; j > 0; j--)
            g[j] = (g[j] + (929 - root) * g[j - 1]) % 929;
    for (int i = 0; i < count; i++) {
        int lead = (codewords[i] + e[0]) % 929;
        memmove(e, e + 1, (size_t)(checks - 1) * sizeof *e);
        e[checks - 1] = 0;
        for (int j = 0; j < checks; j++)
            e[j] = (e[j] + (929 - lead) * g[j + 1]) % 929;
    }
    int w = 17 * columns + (compact ? 35 : 69);
    Modules made = modules(w, rows);
    for (int r = 0; r < rows; r++) {
        uint8_t *to = made.m + r * w;
        int k = r % 3, up = r / 3 * 30;
        int about[3] = {(rows - 1) / 3, level * 3 + (rows - 1) % 3, columns - 1};
#define PATTERN(v, n)                                                                                           \
    for (int bit = (n)-1; bit >= 0; bit--)                                                                      \
    *to++ = (v) >> bit & 1
        PATTERN(0x1fea8, 17);
        PATTERN(pdf417_patterns[k][up + about[k]], 17);
        for (int c = 0; c < columns; c++) {
            int i = r * columns + c, v = i < count ? codewords[i] : (929 - e[i - count]) % 929;
            PATTERN(pdf417_patterns[k][v % 929], 17);
        }
        if (compact) {
            *to++ = 1;
        } else {
            PATTERN(pdf417_patterns[k][up + about[(k + 2) % 3]], 17);
            PATTERN(0x3fa29, 18);
        }
#undef PATTERN
    }
    free(g);
    free(e);
    return made;
}

/* --- Code 128 --- */

Modules
code128_modules(const uint8_t *s, size_t n)
{
    /* the widths of three bars and the spaces after them */
    static const char widths[107][8] = {
        "212222", "222122", "222221", "121223", "121322", "131222", "122213", "122312", "132212", "221213", "221312", "231212", "112232", "122132",
        "122231", "113222", "123122", "123221", "223211", "221132", "221231", "213212", "223112", "312131", "311222", "321122", "321221", "312212",
        "322112", "322211", "212123", "212321", "232121", "111323", "131123", "131321", "112313", "132113", "132311", "211313", "231113", "231311",
        "112133", "112331", "132131", "113123", "113321", "133121", "313121", "211331", "231131", "213113", "213311", "213131", "311123", "311321",
        "331121", "312113", "312311", "332111", "314111", "221411", "431111", "111224", "111422", "121124", "121421", "141122", "141221", "112214",
        "112412", "122114", "122411", "142112", "142211", "241211", "221114", "413111", "241112", "134111", "111242", "121142", "121241", "114212",
        "124112", "124211", "411212", "421112", "421211", "212141", "214121", "412121", "111143", "111341", "131141", "114113", "114311", "411113",
        "411311", "113141", "114131", "311141", "411131", "211412", "211214", "211232", "2331112",
    };
    if (!n)
        return (Modules){0};
    for (size_t i = 0; i < n; i++)
        if (s[i] > 127)
            return (Modules){0};
    enum { SET_C = 99, SET_B = 100, SET_A = 101, START = 105 }; /* a set's start is 204 less its change */
    uint8_t *v = malloc(n * 3 + 4);
    size_t k = 0;
    int set = 0;
    for (size_t i = 0; i < n;) {
        size_t digits = digits_at(s, n, i);
        bool pairs = set == SET_C ? digits >= 2 : set ? digits >= 6 && digits % 2 == 0 : digits >= 2;
        int next = set;
        if (pairs) {
            next = SET_C;
        } else if (set == SET_C || !set || (set == SET_B && s[i] < 32) || (set == SET_A && s[i] >= 96)) {
            /* A if there's a control character before the next small letter */
            next = SET_B;
            for (size_t j = i; j < n && s[j] < 96; j++)
                if (s[j] < 32) {
                    next = SET_A;
                    break;
                }
        }
        if (next != set) {
            v[k++] = (uint8_t)(set ? next : 204 - next);
            set = next;
        }
        if (set == SET_C) {
            v[k++] = (uint8_t)((s[i] - '0') * 10 + s[i + 1] - '0');
            i += 2;
        } else {
            v[k++] = s[i] < 32 ? s[i] + 64 : s[i] - 32;
            i++;
        }
    }
    unsigned sum = v[0];
    for (size_t i = 1; i < k; i++)
        sum += (unsigned)i * v[i];
    v[k++] = sum % 103;
    v[k++] = 106;
    Modules made = modules((int)k * 11 + 2, 1);
    uint8_t *to = made.m;
    for (size_t i = 0; i < k; i++) {
        const char *w = widths[v[i]];
        for (int j = 0; j < 7 && w[j]; j++)
            for (int c = '0'; c < w[j]; c++)
                *to++ = !(j & 1);
    }
    free(v);
    return made;
}
