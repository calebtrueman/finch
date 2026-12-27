/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Spectral band replication and parametric stereo (HE-AAC, versions 1 and 2), written for Finch
 * from the published format: ISO/IEC 14496-3, subclauses 4.6.18 (the high frequencies are patched
 * from the low ones in a 64-band complex filterbank, flattened by linear prediction, and given the
 * envelope, noise and tones the stream describes) and 8.6.4 and 8.A (the stereo picture is made
 * from one channel, its decorrelated copy, and level and correlation parameters in 20 bands: the
 * baseline version, which HE-AAC version 2 asks for; phase parameters are passed over). The
 * format's Huffman codes, noise table and filter prototype come from libxaac's tables (Apache-2.0,
 * built by codecs.sh); no other part of it is used.
 */
#include "AACReplication.h"
#include <dispatch/dispatch.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

/* libxaac's tables: the members used here, laid out as ixheaace_sbr_rom.h and ixheaacd_sbr_rom.h do. */
extern const struct {
    int32_t level15T[121]; uint8_t level15TLength[121];
    int32_t level15F[121]; uint8_t level15FLength[121];
    int32_t balance15T[49]; uint8_t balance15TLength[49];
    int32_t balance15F[49]; uint8_t balance15FLength[49];
    int32_t level30T[63]; uint8_t level30TLength[63];
    int32_t level30F[63]; uint8_t level30FLength[63];
    int32_t balance30T[25]; uint8_t balance30TLength[25];
    int32_t balance30F[25]; uint8_t balance30FLength[25];
    int32_t noiseT[63]; uint8_t noiseTLength[63];
    int32_t noiseBalanceT[25]; uint8_t noiseBalanceTLength[25];
} ixheaace_sbr_huff_tab;
extern const struct { float prototype[130][5]; } ixheaace_qmf_tab;
extern const float ixheaac_random_phase[512][2];
extern const struct {
    int16_t before[72 + 3 + 3 + 3 + 23 + 6 + 22 + 10 + 32 + 48 + 32 + 3 * 64 + 3 * 32 + 15 + 31 + 8 + 6 + 13];
    int16_t levelT[28], levelF[28], correlationT[14], correlationF[14], fineLevelT[60], fineLevelF[60];
} ixheaacd_aac_dec_ps_tables;

enum { SLOTS = 32, LATE = 6, AHEAD = 2, EARLY = 8, BANDS = 64, MAX_ENVELOPES = 5 };

typedef struct { float re, im; } Complex;

#pragma mark - Bits

typedef struct {
    const uint8_t *p;
    size_t at, end;
    bool over;
} Bits;

static unsigned
get(Bits *b, unsigned n)
{
    unsigned v = 0;
    if (b->at + n > b->end) {
        b->over = true;
        b->at = b->end;
        return 0;
    }
    for (; n; n--, b->at++)
        v = v << 1 | (b->p[b->at >> 3] >> (7 - (b->at & 7)) & 1);
    return v;
}

#pragma mark - Tables

/* A codebook as a binary tree: node[n][bit] is a further node, or ~index of a codeword. */
typedef struct {
    int16_t (*node)[2];
    int zero; /* the index of the value nought */
} Tree;

enum { LEVEL_15_T, LEVEL_15_F, BALANCE_15_T, BALANCE_15_F, LEVEL_30_T, LEVEL_30_F, BALANCE_30_T, BALANCE_30_F, NOISE_T, NOISE_BALANCE_T, BOOKS };
static Tree books[BOOKS];
static float window[640];             /* the 640-tap prototype, with the signs its folding needs */
static Complex into[32][64];          /* the analysis bank's modulation */
static float outOfRe[128][64], outOfIm[128][64]; /* the synthesis bank's */

/* Parametric stereo's: 10 bands split from the three lowest, then the bank's 3 to 63. */
enum { SPLIT = 10, STEREO_BANDS = SPLIT + BANDS - 3, ALLPASS_BANDS = 30, SHORT_DELAY = 42, PARAMETERS = 20 };
static Complex split8[8][13];
static float split2[2][13];
static Complex phase[ALLPASS_BANDS], linkPhase[ALLPASS_BANDS][3];
static float mixing[2][46][8][4]; /* [mixing kind][level][correlation] h11 h12 h21 h22 */
static uint8_t parameterOf[STEREO_BANDS];

static void
grow(int book, const int32_t *codes, const uint8_t *lengths, int count)
{
    Tree *t = &books[book];
    int used = 1;
    t->zero = count / 2;
    t->node = calloc((size_t)count + 1, sizeof *t->node);
    for (int i = 0; t->node && i < count; i++)
        for (int at = 0, k = lengths[i] - 1; k >= 0; k--) {
            int bit = codes[i] >> k & 1;
            if (!k) {
                t->node[at][bit] = (int16_t)~i;
                break;
            }
            if (!t->node[at][bit]) {
                if (used > count)
                    return;
                t->node[at][bit] = (int16_t)used++;
            }
            at = t->node[at][bit];
            if (at < 0)
                return;
        }
}

static void
make_mixing(void)
{
    static const double coarse[7] = {2, 4, 7, 10, 14, 18, 25};
    static const double fine[15] = {2, 4, 6, 8, 10, 13, 16, 19, 22, 25, 30, 35, 40, 45, 50};
    static const double correlations[8] = {1, 0.937, 0.84118, 0.60092, 0.36764, 0, -0.589, -1};
    for (int level = 0; level < 46; level++) {
        /* 0 to 14: the coarse steps from -7; 15 to 45: the fine ones from -15 */
        int step = level < 15 ? level - 7 : level - 30;
        const double *steps = level < 15 ? coarse : fine;
        double c = pow(10, (step ? copysign(steps[abs(step) - 1], step) : 0) / 20);
        for (int i = 0; i < 8; i++) {
            double c1 = sqrt(2 / (1 + c * c)), c2 = c * c1, rho = correlations[i];
            double alpha = acos(rho) / 2, beta = alpha * (c1 - c2) / M_SQRT2;
            float *h = mixing[0][level][i];
            h[0] = (float)(c2 * cos(beta + alpha)), h[1] = (float)(c1 * cos(beta - alpha));
            h[2] = (float)(c2 * sin(beta + alpha)), h[3] = (float)(c1 * sin(beta - alpha));
            rho = fmax(rho, 0.05);
            alpha = 0.5 * atan2(2 * c * rho, c * c - 1);
            double mu = sqrt(1 + (4 * rho * rho - 4) / ((c + 1 / c) * (c + 1 / c))), gamma = atan(sqrt((1 - mu) / (1 + mu)));
            if (alpha < 0)
                alpha += M_PI_2;
            h = mixing[1][level][i];
            h[0] = (float)(M_SQRT2 * cos(alpha) * cos(gamma)), h[1] = (float)(M_SQRT2 * sin(alpha) * cos(gamma));
            h[2] = (float)(-M_SQRT2 * sin(alpha) * sin(gamma)), h[3] = (float)(M_SQRT2 * cos(alpha) * sin(gamma));
        }
    }
}

static void
make_tables(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        const __typeof__(ixheaace_sbr_huff_tab) *h = &ixheaace_sbr_huff_tab;
        grow(LEVEL_15_T, h->level15T, h->level15TLength, 121), grow(LEVEL_15_F, h->level15F, h->level15FLength, 121);
        grow(BALANCE_15_T, h->balance15T, h->balance15TLength, 49), grow(BALANCE_15_F, h->balance15F, h->balance15FLength, 49);
        grow(LEVEL_30_T, h->level30T, h->level30TLength, 63), grow(LEVEL_30_F, h->level30F, h->level30FLength, 63);
        grow(BALANCE_30_T, h->balance30T, h->balance30TLength, 25), grow(BALANCE_30_F, h->balance30F, h->balance30FLength, 25);
        grow(NOISE_T, h->noiseT, h->noiseTLength, 63), grow(NOISE_BALANCE_T, h->noiseBalanceT, h->noiseBalanceTLength, 25);
        /* The table has the first half of each 128 taps (every row twice); the rest mirrors it. */
        for (int j = 0; j < 5; j++)
            for (int i = 0; i <= 64; i++)
                window[i + 128 * j] = ixheaace_qmf_tab.prototype[2 * i][j];
        for (int j = 0; j < 5; j++)
            for (int i = 65; i < 128; i++)
                window[i + 128 * j] = window[640 - (i + 128 * j)];
        for (int k = 0; k < 32; k++)
            for (int n = 0; n < 64; n++) {
                double a = M_PI / 64 * (k + 0.5) * (2 * n - 0.5);
                into[k][n] = (Complex){(float)(2 * cos(a)), (float)(2 * sin(a))};
            }
        for (int n = 0; n < 128; n++)
            for (int k = 0; k < 64; k++) {
                double a = M_PI / 128 * (k + 0.5) * (2 * n - 255);
                outOfRe[n][k] = (float)(cos(a) / 64), outOfIm[n][k] = (float)(sin(a) / 64);
            }

        static const double low8[7] = {0.00746082949812, 0.02270420949825, 0.04546865930473, 0.07266113929591, 0.09885108575264, 0.11793710567217, 0.125};
        static const double low2[7] = {0, 0.01899487526049, 0, -0.07293139167538, 0, 0.30596630545168, 0.5};
        for (int n = 0; n < 13; n++) {
            int m = n <= 6 ? n : 12 - n;
            for (int q = 0; q < 8; q++) {
                double a = 2 * M_PI / 8 * (q + 0.5) * (n - 6);
                split8[q][n] = (Complex){(float)(low8[m] * cos(a)), (float)(low8[m] * sin(a))};
            }
            for (int q = 0; q < 2; q++)
                split2[q][n] = (float)(low2[m] * cos(M_PI * q * (n - 6)));
        }
        static const double centres[SPLIT] = {-3. / 8, -1. / 8, 1. / 8, 3. / 8, 5. / 8, 7. / 8, 5. / 4, 7. / 4, 9. / 4, 11. / 4};
        static const double turns[3] = {0.43, 0.75, 0.347};
        for (int k = 0; k < ALLPASS_BANDS; k++) {
            double centre = k < SPLIT ? centres[k] : k - SPLIT + 3.5;
            phase[k] = (Complex){(float)cos(M_PI * 0.39 * centre), (float)-sin(M_PI * 0.39 * centre)};
            for (int m = 0; m < 3; m++)
                linkPhase[k][m] = (Complex){(float)cos(M_PI * turns[m] * centre), (float)-sin(M_PI * turns[m] * centre)};
        }
        static const uint8_t splits[SPLIT] = {1, 0, 0, 1, 2, 3, 4, 5, 6, 7};
        static const uint8_t from[] = {3, 4, 5, 6, 7, 8, 9, 11, 14, 18, 23, 35, 64};
        memcpy(parameterOf, splits, SPLIT);
        for (int i = 0; i < 12; i++)
            for (int k = from[i]; k < from[i + 1]; k++)
                parameterOf[SPLIT + k - 3] = (uint8_t)(8 + i);
        make_mixing();
    });
}

static int
decode_symbol(Bits *b, int book)
{
    const Tree *t = &books[book];
    int at = 0;
    for (int i = 0; t->node && i < 24; i++) {
        at = t->node[at][get(b, 1)];
        if (at < 0)
            return ~at - t->zero;
        if (!at || b->over)
            break;
    }
    b->over = true;
    return 0;
}

/* libxaac's decoder keeps parametric stereo's codes as trees: two bytes a node, a value from 0x80 up. */
static int
decode_packed(Bits *b, const int16_t *tree, int nodes)
{
    int at = 0;
    for (int i = 0; i < 24 && at < nodes; i++) {
        unsigned pair = (uint16_t)tree[at];
        at = get(b, 1) ? pair & 0xff : pair >> 8;
        if (at >= 0x80)
            return at - 0xc0;
        if (b->over)
            break;
    }
    b->over = true;
    return 0;
}

#pragma mark - State

typedef struct {
    unsigned start, stop, crossover, scale, alter, noiseBands; /* a change of any starts afresh */
    unsigned resolution, limiterBands, limiterGains;
    bool interpolate, smooth;
} Header;

typedef struct {
    /* this frame's grid */
    int envelopes, noises, transient; /* (transient: the envelope that starts with one, or -1) */
    int border[MAX_ENVELOPES + 1], noiseBorder[3];
    uint8_t fine[MAX_ENVELOPES];      /* each envelope's frequency resolution */
    uint8_t timeDelta[MAX_ENVELOPES], noiseTimeDelta[2];
    unsigned resolution;              /* 0: steps of 1.5 dB; 1: of 3 dB */
    uint8_t flatten[5], flattenBefore[5];
    int level[MAX_ENVELOPES][48], noise[2][5];
    bool tone[48];
    float energy[MAX_ENVELOPES][48], floor[2][5];
    /* what the next frame needs */
    bool fineBefore;
    int levelBefore[48], noiseBefore[5];
    int envelopesBefore, transientBefore, endBefore;
    bool toneBefore[64];
    float chirp[5];
    float gains[4][48], noises4[4][48]; /* the last four slots', for smoothing */
    bool fresh;                         /* there are none */
    unsigned noiseIndex, toneIndex;
    /* the filterbanks: subband samples by slot, from EARLY slots before this frame */
    float analysis[320 + 32 * SLOTS];
    float synthesis[1280];
    Complex low[EARLY + SLOTS][32];
    Complex high[AHEAD + SLOTS + LATE + 2][64]; /* replicated, before and after its envelope */
    Complex over[LATE][64];                     /* what went past the last frame's end */
} Side;

typedef struct {
    bool any;                          /* whether parameters have come */
    unsigned levelMode, correlationMode;
    bool levels, correlations;
    int border[5], envelopes;
    int level[5][34], correlation[5][34];
    int levelBefore[34], correlationBefore[34];
    float matrix[PARAMETERS][4];       /* where the last frame ended */
    float peak[PARAMETERS], power[PARAMETERS], difference[PARAMETERS];
    Complex delay[14 + SLOTS][STEREO_BANDS];
    Complex link[3][5 + SLOTS][ALLPASS_BANDS];
    Complex history[LATE][3];          /* the three lowest bands before this frame */
} Stereo;

struct Replication {
    double rate; /* the higher one */
    unsigned channels;
    bool stereo;
    Header header;
    bool haveHeader, ready;            /* ready: this frame has data */
    /* the frequency tables */
    int k0, master[65], masters;
    int high[49], highs, lowTable[26], lows, noiseTable[6], noiseBands;
    int kx, m, kxBefore;
    int patches, patchSize[6], patchStart[6];
    int limits[32], limitBands;
    bool coupled;
    Side side[2];
    Stereo *ps;
    Complex merged[2][SLOTS + LATE][64];
};

static void
reset_side(Side *s)
{
    memset(s, 0, sizeof *s);
    s->transientBefore = s->transient = -1;
    s->fresh = true;
}

Replication *
ReplicationCreate(double coreRate, unsigned channels, bool stereo)
{
    make_tables();
    Replication *r = calloc(1, sizeof *r);
    if (!r)
        return NULL;
    r->rate = coreRate * 2;
    r->channels = channels;
    r->stereo = stereo && channels == 1;
    if (r->stereo && !(r->ps = calloc(1, sizeof *r->ps))) {
        free(r);
        return NULL;
    }
    ReplicationReset(r);
    return r;
}

void
ReplicationReset(Replication *r)
{
    r->ready = false; /* (a header holds for the stream, wherever it's read from) */
    r->kxBefore = 32;
    reset_side(&r->side[0]), reset_side(&r->side[1]);
    if (r->ps) {
        Stereo old = *r->ps;
        memset(r->ps, 0, sizeof *r->ps);
        r->ps->any = old.any, r->ps->levels = old.levels, r->ps->correlations = old.correlations;
        r->ps->levelMode = old.levelMode, r->ps->correlationMode = old.correlationMode;
        for (int b = 0; b < PARAMETERS; b++)
            memcpy(r->ps->matrix[b], mixing[0][7][0], sizeof r->ps->matrix[b]);
    }
}

void
ReplicationFree(Replication *r)
{
    if (r)
        free(r->ps);
    free(r);
}

#pragma mark - Frequency tables

static int
compare_ints(const void *a, const void *b)
{
    return *(const int *)a - *(const int *)b;
}

static int
nearest(double v)
{
    return (int)floor(v + 0.5);
}

/* Steps that divide from..to evenly on a logarithmic scale, smallest first. */
static void
divide(int *steps, int count, double from, double to)
{
    int before = nearest(from);
    for (int i = 0; i < count; i++) {
        int next = nearest(from * pow(to / from, (double)(i + 1) / count));
        steps[i] = next - before;
        before = next;
    }
    qsort(steps, (size_t)count, sizeof *steps, compare_ints);
}

static bool
make_master(Replication *r)
{
    static const int8_t offsets[6][16] = {
        {-8, -7, -6, -5, -4, -3, -2, -1, 0, 1, 2, 3, 4, 5, 6, 7},    /* 16 kHz */
        {-5, -4, -3, -2, -1, 0, 1, 2, 3, 4, 5, 6, 7, 9, 11, 13},     /* 22.05 */
        {-5, -3, -2, -1, 0, 1, 2, 3, 4, 5, 6, 7, 9, 11, 13, 16},     /* 24 */
        {-6, -4, -2, -1, 0, 1, 2, 3, 4, 5, 6, 7, 9, 11, 13, 16},     /* 32 */
        {-4, -2, -1, 0, 1, 2, 3, 4, 5, 6, 7, 9, 11, 13, 16, 20},     /* 44.1 to 64 */
        {-2, -1, 0, 1, 2, 3, 4, 5, 6, 7, 9, 11, 13, 16, 20, 24}};    /* above */
    double rate = r->rate;
    const Header *h = &r->header;
    int row = rate == 16000 ? 0 : rate == 22050 ? 1 : rate == 24000 ? 2 : rate == 32000 ? 3 : rate >= 44100 && rate <= 64000 ? 4 : rate > 64000 ? 5 : -1;
    if (row < 0)
        return false;
    int base = rate < 32000 ? 3000 : rate < 64000 ? 4000 : 5000;
    int k0 = nearest(base * 128 / rate) + offsets[row][h->start], k2;
    if (h->stop < 14) {
        int least = nearest(base * 2 * 128 / rate), steps[13];
        divide(steps, 13, least, 64);
        k2 = least;
        for (unsigned i = 0; i < h->stop; i++)
            k2 += steps[i];
    } else {
        k2 = k0 * (h->stop == 14 ? 2 : 3);
    }
    if (k2 > 64)
        k2 = 64;
    if (k0 < 1 || k2 <= k0 || k2 - k0 > (rate <= 32000 ? 48 : rate == 44100 ? 35 : 32))
        return false;

    int steps[64], count = 0;
    if (!h->scale) {
        int width = h->alter ? 2 : 1;
        count = h->alter ? 2 * nearest((k2 - k0) / 4.0) : 2 * ((k2 - k0) / 2);
        if (count < 1)
            return false;
        int left = k2 - k0 - count * width;
        for (int i = 0; i < count; i++)
            steps[i] = width;
        for (int i = left < 0 ? 0 : count - 1, by = left < 0 ? 1 : -1; left && i >= 0 && i < count; i += by, left += by)
            steps[i] -= by;
    } else {
        static const int octave[4] = {0, 12, 10, 8};
        bool two = (double)k2 / k0 > 2.2449;
        int k1 = two ? 2 * k0 : k2;
        count = 2 * nearest(octave[h->scale] * log2((double)k1 / k0) / 2);
        if (count < 1 || count > 48)
            return false;
        divide(steps, count, k0, k1);
        if (two) {
            int *upper = steps + count, more = 2 * nearest(octave[h->scale] * log2((double)k2 / k1) / (2 * (h->alter ? 1.3 : 1)));
            if (more < 1 || count + more > 63)
                return false;
            divide(upper, more, k1, k2);
            if (upper[0] < upper[-1]) {
                int change = upper[-1] - upper[0], most = (upper[more - 1] - upper[0]) / 2;
                if (change > most)
                    change = most;
                upper[0] += change, upper[more - 1] -= change;
                qsort(upper, (size_t)more, sizeof *upper, compare_ints);
            }
            count += more;
        }
    }
    r->k0 = r->master[0] = k0;
    r->masters = count;
    for (int i = 0; i < count; i++) {
        if (steps[i] < 1)
            return false;
        r->master[i + 1] = r->master[i] + steps[i];
    }
    return r->master[count] <= 64;
}

static bool
make_patches(Replication *r)
{
    int msb = r->k0, usb = r->kx, goal = nearest(2.048e6 / r->rate), k = r->masters, top = r->kx + r->m, sb;
    if (goal < top)
        for (k = 0; r->master[k] < goal; k++) {}
    r->patches = 0;
    int turns = 0;
    do {
        int j = k + 1, odd;
        do {
            if (--j < 0)
                return false;
            sb = r->master[j];
            odd = (sb - 2 + r->k0) % 2;
        } while (sb > r->k0 - 1 + msb - odd);
        int size = sb - usb;
        if (size > 0) {
            if (r->patches == 6)
                return false;
            r->patchSize[r->patches] = size;
            r->patchStart[r->patches++] = r->k0 - odd - size;
            if (r->k0 - odd - size < 0)
                return false;
            usb = msb = sb;
        } else {
            msb = r->kx;
        }
        if (r->master[k] - sb < 3)
            k = r->masters;
        if (++turns > 64)
            return false;
    } while (sb != top);
    if (r->patches > 1 && r->patchSize[r->patches - 1] < 3)
        r->patches--;
    return r->patches > 0 && r->patches < 6;
}

static bool
is_patch_border(const Replication *r, int band)
{
    int at = r->kx;
    for (int i = 0; i <= r->patches; at += i < r->patches ? r->patchSize[i] : 0, i++)
        if (at == band)
            return true;
    return false;
}

static void
make_limits(Replication *r)
{
    static const double octaves[4] = {0, 1.2, 2, 3};
    unsigned kind = r->header.limiterBands;
    if (!kind) {
        r->limits[0] = r->kx, r->limits[1] = r->kx + r->m;
        r->limitBands = 1;
        return;
    }
    int count = r->lows + 1, border = r->kx;
    memcpy(r->limits, r->lowTable, (size_t)count * sizeof(int));
    for (int i = 0; i + 1 < r->patches; i++)
        r->limits[count++] = border += r->patchSize[i];
    qsort(r->limits, (size_t)count, sizeof(int), compare_ints);
    for (int k = 1; k < count;) {
        int gone;
        if (log2((double)r->limits[k] / r->limits[k - 1]) * octaves[kind] >= 0.49) {
            k++;
            continue;
        } else if (r->limits[k] == r->limits[k - 1] || !is_patch_border(r, r->limits[k])) {
            gone = k;
        } else if (!is_patch_border(r, r->limits[k - 1])) {
            gone = k - 1;
        } else {
            k++;
            continue;
        }
        memmove(r->limits + gone, r->limits + gone + 1, (size_t)(--count - gone) * sizeof(int));
        if (k > 1 && gone < k)
            k--;
    }
    r->limitBands = count - 1;
}

static bool
make_bands(Replication *r)
{
    if (!make_master(r) || r->masters <= (int)r->header.crossover)
        return false;
    r->highs = r->masters - (int)r->header.crossover;
    if (r->highs > 48)
        return false;
    memcpy(r->high, r->master + r->header.crossover, (size_t)(r->highs + 1) * sizeof(int));
    r->lows = (r->highs + 1) / 2;
    r->lowTable[0] = r->high[0];
    for (int i = 1; i <= r->lows; i++)
        r->lowTable[i] = r->high[r->highs & 1 ? 2 * i - 1 : 2 * i];
    r->kx = r->high[0];
    r->m = r->high[r->highs] - r->kx;
    if (r->kx > 32)
        return false;
    r->noiseBands = r->header.noiseBands ? nearest(r->header.noiseBands * log2((double)(r->kx + r->m) / r->kx)) : 1;
    if (r->noiseBands < 1)
        r->noiseBands = 1;
    if (r->noiseBands > 5)
        return false;
    r->noiseTable[0] = r->kx;
    for (int i = 0, k = 1; k <= r->noiseBands; k++) {
        i += (r->lows - i) / (r->noiseBands + 1 - k);
        r->noiseTable[k] = r->lowTable[i];
    }
    if (!make_patches(r))
        return false;
    make_limits(r);
    return true;
}

#pragma mark - Reading

static bool
read_header(Replication *r, Bits *b)
{
    Header h = {0}, *old = &r->header;
    h.resolution = get(b, 1);
    h.start = get(b, 4), h.stop = get(b, 4), h.crossover = get(b, 3);
    get(b, 2);
    bool frequencies = get(b, 1), limits = get(b, 1);
    h.scale = 2, h.alter = 1, h.noiseBands = 2;
    if (frequencies)
        h.scale = get(b, 2), h.alter = get(b, 1), h.noiseBands = get(b, 2);
    h.limiterBands = 2, h.limiterGains = 2, h.interpolate = true, h.smooth = false;
    if (limits)
        h.limiterBands = get(b, 2), h.limiterGains = get(b, 2), h.interpolate = get(b, 1), h.smooth = !get(b, 1);
    if (b->over)
        return false;
    bool fresh = !r->haveHeader || h.start != old->start || h.stop != old->stop || h.crossover != old->crossover || h.scale != old->scale ||
                 h.alter != old->alter || h.noiseBands != old->noiseBands;
    bool relimit = h.limiterBands != old->limiterBands;
    r->header = h;
    if (fresh) {
        r->haveHeader = false;
        if (!make_bands(r))
            return false;
        r->haveHeader = true;
        for (int c = 0; c < 2; c++) {
            Side *s = &r->side[c];
            memset(s->toneBefore, 0, sizeof s->toneBefore);
            memset(s->levelBefore, 0, sizeof s->levelBefore);
            memset(s->noiseBefore, 0, sizeof s->noiseBefore);
            s->fresh = true;
            s->noiseIndex = 0;
        }
    } else if (relimit) {
        make_limits(r);
    }
    return true;
}

static bool
read_grid(const Replication *r, Bits *b, Side *s)
{
    int kind = (int)get(b, 2), before[4] = {0}, after[4] = {0}, first = 0, last = 16, leading = 0, trailing = 0, pointer = 0;
    s->resolution = r->header.resolution;
    if (kind == 0) { /* even */
        s->envelopes = 1 << get(b, 2);
        if (s->envelopes > 4)
            return false;
        if (s->envelopes == 1)
            s->resolution = 0;
        memset(s->fine, (int)get(b, 1), sizeof s->fine);
        for (int i = 0; i <= s->envelopes; i++)
            s->border[i] = i * 16 / s->envelopes;
    } else {
        if (kind & 2)
            first = (int)get(b, 2);
        if (kind & 1)
            last += (int)get(b, 2);
        if (kind & 2)
            leading = (int)get(b, 2);
        if (kind & 1)
            trailing = (int)get(b, 2);
        for (int i = 0; i < leading; i++)
            before[i] = 2 * (int)get(b, 2) + 2;
        for (int i = 0; i < trailing; i++)
            after[i] = 2 * (int)get(b, 2) + 2;
        s->envelopes = leading + trailing + 1;
        if (s->envelopes > MAX_ENVELOPES)
            return false;
        pointer = (int)get(b, s->envelopes > 3 ? 3 : s->envelopes > 1 ? 2 : 1);
        if (pointer > s->envelopes)
            return false;
        for (int i = 0; i < s->envelopes; i++)
            s->fine[kind == 1 ? s->envelopes - 1 - i : i] = (uint8_t)get(b, 1);
        s->border[0] = first;
        for (int i = 0; i < leading; i++)
            s->border[i + 1] = s->border[i] + before[i];
        s->border[s->envelopes] = last;
        for (int i = 0; i < trailing; i++)
            s->border[s->envelopes - 1 - i] = s->border[s->envelopes - i] - after[i];
    }
    for (int i = 0; i < s->envelopes; i++)
        if (s->border[i] >= s->border[i + 1] || s->border[i] < 0)
            return false;
    int middle = kind == 0 ? s->envelopes / 2 : kind == 2 ? (pointer == 0 ? 1 : pointer == 1 ? s->envelopes - 1 : pointer - 1)
                                                          : (pointer <= 1 ? s->envelopes - 1 : s->envelopes + 1 - pointer);
    s->transient = kind == 0 ? -1 : kind == 2 ? (pointer > 1 ? pointer - 1 : -1) : pointer ? s->envelopes + 1 - pointer : -1;
    s->noises = s->envelopes > 1 ? 2 : 1;
    s->noiseBorder[0] = s->border[0];
    s->noiseBorder[1] = s->envelopes > 1 ? s->border[middle] : s->border[1];
    s->noiseBorder[2] = s->border[s->envelopes];
    return !b->over;
}

static void
copy_grid(Side *to, const Side *from)
{
    to->envelopes = from->envelopes, to->noises = from->noises, to->transient = from->transient, to->resolution = from->resolution;
    memcpy(to->border, from->border, sizeof to->border);
    memcpy(to->noiseBorder, from->noiseBorder, sizeof to->noiseBorder);
    memcpy(to->fine, from->fine, sizeof to->fine);
}

static void
read_deltas(Bits *b, Side *s)
{
    for (int i = 0; i < s->envelopes; i++)
        s->timeDelta[i] = (uint8_t)get(b, 1);
    for (int i = 0; i < s->noises; i++)
        s->noiseTimeDelta[i] = (uint8_t)get(b, 1);
}

static void
read_flattening(const Replication *r, Bits *b, Side *s)
{
    for (int i = 0; i < r->noiseBands; i++)
        s->flatten[i] = (uint8_t)get(b, 2);
}

static bool
read_levels(const Replication *r, Bits *b, Side *s, bool balance)
{
    int by = balance ? 2 : 1, book = (s->resolution ? LEVEL_30_T : LEVEL_15_T) + (balance ? 2 : 0);
    const int *before = s->levelBefore;
    bool beforeFine = s->fineBefore;
    for (int e = 0; e < s->envelopes; before = s->level[e], beforeFine = s->fine[e], e++) {
        bool fine = s->fine[e];
        int count = fine ? r->highs : r->lows, *level = s->level[e];
        const int *bands = fine ? r->high : r->lowTable, *others = beforeFine ? r->high : r->lowTable;
        if (!s->timeDelta[e]) {
            level[0] = by * (int)get(b, (balance ? 5 : 6) + !s->resolution);
            for (int k = 1; k < count; k++)
                level[k] = level[k - 1] + by * decode_symbol(b, book + 1);
        } else {
            for (int k = 0, i = 0; k < count; k++) {
                if (fine == beforeFine)
                    i = k;
                else if (fine) /* the wider band this one is in */
                    while (i + 1 < r->lows && others[i + 1] <= bands[k])
                        i++;
                else           /* the narrower band that starts where this one does */
                    while (i + 1 < r->highs && others[i] < bands[k])
                        i++;
                level[k] = before[i] + by * decode_symbol(b, book);
            }
        }
        for (int k = 0; k < count; k++)
            if (level[k] < 0 || level[k] > 127)
                return false;
    }
    return !b->over;
}

static bool
read_noises(const Replication *r, Bits *b, Side *s, bool balance)
{
    int by = balance ? 2 : 1;
    const int *before = s->noiseBefore;
    for (int e = 0; e < s->noises; before = s->noise[e++]) {
        int *noise = s->noise[e];
        if (!s->noiseTimeDelta[e])
            noise[0] = by * (int)get(b, 5);
        for (int k = !s->noiseTimeDelta[e]; k < r->noiseBands; k++)
            noise[k] = s->noiseTimeDelta[e] ? before[k] + by * decode_symbol(b, balance ? NOISE_BALANCE_T : NOISE_T)
                                            : noise[k - 1] + by * decode_symbol(b, balance ? BALANCE_30_F : LEVEL_30_F);
        for (int k = 0; k < r->noiseBands; k++)
            if (noise[k] < 0 || noise[k] > 30)
                return false;
    }
    return !b->over;
}

static void
read_tones(const Replication *r, Bits *b, Side *s)
{
    memset(s->tone, 0, sizeof s->tone);
    if (get(b, 1))
        for (int i = 0; i < r->highs; i++)
            s->tone[i] = get(b, 1);
}

static bool
read_parameters(Bits *b, int out[5][34], int *before, int envelopes, unsigned mode, const int16_t *time, const int16_t *frequency, int nodes,
                int least, int most)
{
    static const int counts[3] = {10, 20, 34};
    int count = counts[mode % 3];
    for (int e = 0; e < envelopes; e++) {
        bool timed = get(b, 1);
        for (int k = 0, v = 0; k < count; k++) {
            int delta = decode_packed(b, timed ? time : frequency, nodes);
            v = timed ? (e ? out[e - 1] : before)[k] + delta : v + delta;
            if (b->over || v < least || v > most)
                return false;
            out[e][k] = v;
        }
    }
    return true;
}

/* 10 bands' parameters doubled, or 34 bands' joined as the format's baseline decoder does, to 20. */
static void
to_twenty(int *v, unsigned mode)
{
    int o[34];
    memcpy(o, v, sizeof o);
    if (mode % 3 == 0) {
        for (int i = 0; i < 20; i++)
            v[i] = o[i / 2];
    } else if (mode % 3 == 2) {
        v[0] = (2 * o[0] + o[1]) / 3, v[1] = (o[1] + 2 * o[2]) / 3;
        v[2] = (2 * o[3] + o[4]) / 3, v[3] = (o[4] + 2 * o[5]) / 3;
        v[4] = (o[6] + o[7]) / 2, v[5] = (o[8] + o[9]) / 2, v[6] = o[10], v[7] = o[11];
        v[8] = (o[12] + o[13]) / 2, v[9] = (o[14] + o[15]) / 2, v[10] = o[16], v[11] = o[17], v[12] = o[18], v[13] = o[19];
        v[14] = (o[20] + o[21]) / 2, v[15] = (o[22] + o[23]) / 2, v[16] = (o[24] + o[25]) / 2, v[17] = (o[26] + o[27]) / 2;
        v[18] = (o[28] + o[29] + o[30] + o[31]) / 4, v[19] = (o[32] + o[33]) / 2;
    }
}

static bool
read_stereo(Stereo *p, Bits *b)
{
    static const uint8_t envelopes[2][4] = {{0, 1, 2, 4}, {1, 2, 3, 4}};
    const __typeof__(ixheaacd_aac_dec_ps_tables) *t = &ixheaacd_aac_dec_ps_tables;
    if (get(b, 1)) {
        if ((p->levels = get(b, 1)) && (p->levelMode = get(b, 3)) > 5)
            return false;
        if ((p->correlations = get(b, 1)) && (p->correlationMode = get(b, 3)) > 5)
            return false;
        get(b, 1); /* phases may follow, last: passed over */
        p->any = true;
    }
    if (!p->any)
        return false;
    bool placed = get(b, 1);
    p->envelopes = envelopes[placed][get(b, 2)];
    for (int e = 0; e < p->envelopes; e++) {
        p->border[e] = placed ? (int)get(b, 5) : SLOTS * (e + 1) / p->envelopes - 1;
        if (e && p->border[e] <= p->border[e - 1])
            return false;
    }
    bool fine = p->levelMode > 2;
    int most = fine ? 15 : 7;
    if (p->levels && !read_parameters(b, p->level, p->levelBefore, p->envelopes, p->levelMode, fine ? t->fineLevelT : t->levelT,
                                      fine ? t->fineLevelF : t->levelF, fine ? 60 : 28, -most, most))
        return false;
    if (p->correlations && !read_parameters(b, p->correlation, p->correlationBefore, p->envelopes, p->correlationMode, t->correlationT,
                                            t->correlationF, 14, 0, 7))
        return false;
    if (!p->levels)
        memset(p->level, 0, sizeof p->level);
    if (!p->correlations)
        memset(p->correlation, 0, sizeof p->correlation);
    if (!p->envelopes) { /* as it was */
        memcpy(p->level[0], p->levelBefore, sizeof p->level[0]);
        memcpy(p->correlation[0], p->correlationBefore, sizeof p->correlation[0]);
        p->border[0] = SLOTS - 1;
        p->envelopes = 1;
        return !b->over;
    }
    memcpy(p->levelBefore, p->level[p->envelopes - 1], sizeof p->levelBefore);
    memcpy(p->correlationBefore, p->correlation[p->envelopes - 1], sizeof p->correlationBefore);
    if (p->border[p->envelopes - 1] < SLOTS - 1) {
        memcpy(p->level[p->envelopes], p->level[p->envelopes - 1], sizeof p->level[0]);
        memcpy(p->correlation[p->envelopes], p->correlation[p->envelopes - 1], sizeof p->correlation[0]);
        p->border[p->envelopes++] = SLOTS - 1;
    }
    return !b->over;
}

/* Levels and noise floors as energies. */
static void
dequantize(Replication *r)
{
    Side *o = &r->side[1];
    for (unsigned c = 0; c < (r->coupled ? 1 : r->channels); c++) {
        Side *s = &r->side[c];
        float step = s->resolution ? 1 : 0.5f;
        for (int e = 0; e < s->envelopes; e++)
            for (int k = 0; k < (s->fine[e] ? r->highs : r->lows); k++) {
                float energy = exp2f((float)s->level[e][k] * step + 6);
                if (r->coupled) {
                    float ratio = exp2f((float)((s->resolution ? 12 : 24) - o->level[e][k]) * step);
                    o->energy[e][k] = 2 * energy / (1 + 1 / ratio);
                    energy = 2 * energy / (1 + ratio);
                }
                s->energy[e][k] = energy;
            }
        for (int e = 0; e < s->noises; e++)
            for (int k = 0; k < r->noiseBands; k++) {
                float floor = exp2f((float)(6 - s->noise[e][k]));
                if (r->coupled) {
                    float ratio = exp2f((float)(12 - o->noise[e][k]));
                    o->floor[e][k] = 2 * floor / (1 + 1 / ratio);
                    floor = 2 * floor / (1 + ratio);
                }
                s->floor[e][k] = floor;
            }
    }
}

bool
ReplicationRead(Replication *r, const uint8_t *bytes, size_t firstBit, size_t bits, bool checked)
{
    Bits b = {bytes, firstBit, firstBit + bits, false};
    Side *l = &r->side[0], *o = &r->side[1];
    r->ready = false;
    if (checked)
        get(&b, 10);
    if (get(&b, 1) && !read_header(r, &b))
        return false;
    if (!r->haveHeader)
        return false;
    if (get(&b, 1))
        get(&b, r->channels * 4);
    r->coupled = r->channels == 2 && get(&b, 1);
    if (r->channels == 1) {
        if (!read_grid(r, &b, l))
            return false;
        read_deltas(&b, l);
        read_flattening(r, &b, l);
        if (!read_levels(r, &b, l, false) || !read_noises(r, &b, l, false))
            return false;
        read_tones(r, &b, l);
    } else if (r->coupled) {
        if (!read_grid(r, &b, l))
            return false;
        copy_grid(o, l);
        read_deltas(&b, l), read_deltas(&b, o);
        read_flattening(r, &b, l);
        memcpy(o->flatten, l->flatten, sizeof o->flatten);
        if (!read_levels(r, &b, l, false) || !read_noises(r, &b, l, false) || !read_levels(r, &b, o, true) || !read_noises(r, &b, o, true))
            return false;
        read_tones(r, &b, l), read_tones(r, &b, o);
    } else {
        if (!read_grid(r, &b, l) || !read_grid(r, &b, o))
            return false;
        read_deltas(&b, l), read_deltas(&b, o);
        read_flattening(r, &b, l), read_flattening(r, &b, o);
        if (!read_levels(r, &b, l, false) || !read_levels(r, &b, o, false) || !read_noises(r, &b, l, false) || !read_noises(r, &b, o, false))
            return false;
        read_tones(r, &b, l), read_tones(r, &b, o);
    }
    if (b.over)
        return false;
    if (get(&b, 1)) {
        size_t size = get(&b, 4);
        if (size == 15)
            size += get(&b, 8);
        size_t end = b.at + size * 8;
        if (end > b.end)
            return false;
        if (size && get(&b, 2) == 2 && r->ps) {
            Bits inside = {bytes, b.at, end, false};
            if (!read_stereo(r->ps, &inside))
                r->ps->envelopes = 0;
        }
    }
    dequantize(r);
    return r->ready = true;
}

#pragma mark - The filterbanks

/* 1024 samples to 32 slots of 32 bands. */
static void
analyse(Side *s, const float *in)
{
    memmove(s->analysis, s->analysis + 32 * SLOTS, 320 * sizeof(float));
    for (int i = 0; i < 32 * SLOTS; i++)
        s->analysis[320 + i] = in[i] * 32768; /* (the stream's levels are for 16-bit samples) */
    memmove(s->low, s->low + SLOTS, EARLY * sizeof *s->low);
    for (int slot = 0; slot < SLOTS; slot++) {
        const float *newest = s->analysis + 32 * slot + 351;
        float fold[64];
        for (int n = 0; n < 64; n++) {
            fold[n] = 0;
            for (int j = 0; j < 5; j++)
                fold[n] += newest[-(n + 64 * j)] * window[2 * (n + 64 * j)];
        }
        for (int k = 0; k < 32; k++) {
            float re = 0, im = 0;
            for (int n = 0; n < 64; n++)
                re += fold[n] * into[k][n].re, im += fold[n] * into[k][n].im;
            s->low[EARLY + slot][k] = (Complex){re, im};
        }
    }
}

/* 32 slots of 64 bands to 2048 samples. */
static void
synthesize(Side *s, const Complex x[SLOTS][64], float *out, unsigned stride)
{
    for (int slot = 0; slot < SLOTS; slot++) {
        float *v = s->synthesis;
        memmove(v + 128, v, (1280 - 128) * sizeof *v);
        for (int n = 0; n < 128; n++) {
            float sum = 0;
            for (int k = 0; k < 64; k++)
                sum += x[slot][k].re * outOfRe[n][k] - x[slot][k].im * outOfIm[n][k];
            v[n] = sum;
        }
        for (int k = 0; k < 64; k++) {
            float sum = 0;
            for (int n = 0; n < 5; n++)
                sum += v[256 * n + k] * window[128 * n + k] + v[256 * n + 192 + k] * window[128 * n + 64 + k];
            out[(unsigned)(slot * 64 + k) * stride] = sum / 32768;
        }
    }
}

#pragma mark - The high bands

/* The two prediction coefficients of each low band. */
static void
predict(const Replication *r, const Side *s, Complex a0[32], Complex a1[32])
{
    for (int k = 0; k < r->k0 && k < 32; k++) {
        double r01 = 0, i01 = 0, r02 = 0, i02 = 0, r12 = 0, i12 = 0, r11 = 0, r22 = 0;
        for (int n = 2; n < EARLY + SLOTS; n++) {
            Complex x0 = s->low[n][k], x1 = s->low[n - 1][k], x2 = s->low[n - 2][k];
            r01 += x0.re * x1.re + x0.im * x1.im, i01 += x0.im * x1.re - x0.re * x1.im;
            r02 += x0.re * x2.re + x0.im * x2.im, i02 += x0.im * x2.re - x0.re * x2.im;
            r12 += x1.re * x2.re + x1.im * x2.im, i12 += x1.im * x2.re - x1.re * x2.im;
            r11 += x1.re * x1.re + x1.im * x1.im;
            r22 += x2.re * x2.re + x2.im * x2.im;
        }
        double d = r22 * r11 - (r12 * r12 + i12 * i12) / (1 + 1e-6), re1 = 0, im1 = 0, re0 = 0, im0 = 0;
        if (d != 0) {
            re1 = (r01 * r12 - i01 * i12 - r02 * r11) / d;
            im1 = (r01 * i12 + i01 * r12 - i02 * r11) / d;
        }
        if (r11 != 0) {
            re0 = -(r01 + re1 * r12 + im1 * i12) / r11;
            im0 = -(i01 + im1 * r12 - re1 * i12) / r11;
        }
        if (re0 * re0 + im0 * im0 >= 16 || re1 * re1 + im1 * im1 >= 16)
            re0 = im0 = re1 = im1 = 0;
        a0[k] = (Complex){(float)re0, (float)im0};
        a1[k] = (Complex){(float)re1, (float)im1};
    }
}

/* The low bands copied up, less tonal by each noise band's setting. */
static void
patch(Replication *r, Side *s)
{
    static const float chirps[4][4] = {{0, 0.6f, 0.9f, 0.98f}, {0.6f, 0.75f, 0.9f, 0.98f}, {0, 0.75f, 0.9f, 0.98f}, {0, 0.75f, 0.9f, 0.98f}};
    Complex a0[32], a1[32];
    predict(r, s, a0, a1);
    for (int i = 0; i < r->noiseBands; i++) {
        float next = chirps[s->flattenBefore[i]][s->flatten[i]], now = s->chirp[i];
        now = next < now ? 0.75f * next + 0.25f * now : 0.90625f * next + 0.09375f * now;
        s->chirp[i] = now < 0.015625f ? 0 : now >= 0.99609375f ? 0.99609375f : now;
    }
    memcpy(s->flattenBefore, s->flatten, sizeof s->flattenBefore);
    memset(s->high, 0, sizeof s->high);
    int k = r->kx, noise = 0, first = 2 * s->border[0], last = 2 * s->border[s->envelopes];
    for (int i = 0; i < r->patches; i++)
        for (int x = 0; x < r->patchSize[i] && k < 64; x++, k++) {
            int p = r->patchStart[i] + x;
            while (noise + 1 < r->noiseBands && k >= r->noiseTable[noise + 1])
                noise++;
            float bw = s->chirp[noise], re0 = bw * a0[p].re, im0 = bw * a0[p].im, re1 = bw * bw * a1[p].re, im1 = bw * bw * a1[p].im;
            for (int n = first; n < last; n++) {
                Complex v = s->low[n + 2][p], v1 = s->low[n + 1][p], v2 = s->low[n][p];
                s->high[n][k].re = v.re + re0 * v1.re - im0 * v1.im + re1 * v2.re - im1 * v2.im;
                s->high[n][k].im = v.im + re0 * v1.im + im0 * v1.re + re1 * v2.im + im1 * v2.re;
            }
        }
}

/* The envelope, noise and tones the stream describes, put on them. */
static void
adjust(Replication *r, Side *s)
{
    static const float limits[4] = {0.70795f, 1.0f, 1.41254f, 1e10f};
    static const float smoothing[5] = {1 / 3.0f, 0.30150283239582f, 0.21816949906249f, 0.11516383427084f, 0.03183050093751f};
    int m = r->m, kx = r->kx, afterTransient = s->transientBefore >= 0 && s->transientBefore == s->envelopesBefore ? 0 : -1;
    bool toned[64] = {false};
    float gainAt[4 + SLOTS + LATE][48], noiseAt[4 + SLOTS + LATE][48];
    int start = 2 * s->border[0];
    for (int e = 0; e < s->envelopes; e++) {
        float target[48] = {0}, floor[48] = {0}, now[48], gain[48] = {0}, noise[48] = {0}, sine[48];
        bool near[48];
        const int *bands = s->fine[e] ? r->high : r->lowTable;
        int count = s->fine[e] ? r->highs : r->lows, from = 2 * s->border[e], to = 2 * s->border[e + 1];
        bool jump = e == s->transient || e == afterTransient;
        int q = s->noises > 1 && s->border[e] >= s->noiseBorder[1];
        for (int i = 0; i < count; i++)
            for (int k = bands[i] - kx; k < bands[i + 1] - kx; k++)
                target[k] = s->energy[e][i];
        for (int i = 0; i < r->noiseBands; i++)
            for (int k = r->noiseTable[i] - kx; k < r->noiseTable[i + 1] - kx; k++)
                floor[k] = s->floor[q][i];
        /* A tone goes in the middle of its band, from the transient on unless it was there before. */
        bool tones[48] = {false};
        for (int i = 0; i < r->highs; i++) {
            int middle = (r->high[i] + r->high[i + 1]) / 2;
            tones[middle - kx] = s->tone[i] && (e >= s->transient || s->toneBefore[middle]);
            toned[middle] = s->tone[i]; /* (even if its transient is where the next frame starts) */
        }
        for (int i = 0; i < count; i++) {
            bool any = false;
            for (int k = bands[i] - kx; k < bands[i + 1] - kx; k++)
                any |= tones[k];
            for (int k = bands[i] - kx; k < bands[i + 1] - kx; k++)
                near[k] = any;
        }
        for (int k = 0; k < m; k++) {
            float sum = 0;
            for (int n = from; n < to; n++)
                sum += s->high[n][k + kx].re * s->high[n][k + kx].re + s->high[n][k + kx].im * s->high[n][k + kx].im;
            now[k] = sum / (float)(to - from);
        }
        if (!r->header.interpolate)
            for (int i = 0; i < count; i++) {
                float sum = 0;
                for (int k = bands[i] - kx; k < bands[i + 1] - kx; k++)
                    sum += now[k];
                for (int k = bands[i] - kx; k < bands[i + 1] - kx; k++)
                    now[k] = sum / (float)(bands[i + 1] - bands[i]);
            }
        for (int k = 0; k < m; k++) {
            float share = target[k] / (1 + floor[k]);
            noise[k] = sqrtf(share * floor[k]);
            sine[k] = tones[k] ? sqrtf(share) : 0;
            gain[k] = near[k] ? sqrtf(share * floor[k] / (1 + now[k])) : sqrtf((jump ? target[k] : share) / (1 + now[k]));
        }
        for (int i = 0; i < r->limitBands; i++) {
            float wanted = 1e-12f, had = 1e-12f, made = 1e-12f;
            int low = r->limits[i] - kx, high = r->limits[i + 1] - kx;
            for (int k = low; k < high; k++)
                wanted += target[k], had += now[k];
            float most = fminf(limits[r->header.limiterGains] * sqrtf(wanted / had), 1e5f);
            for (int k = low; k < high; k++) {
                if (gain[k] > most) {
                    noise[k] *= most / gain[k];
                    gain[k] = most;
                }
                made += now[k] * gain[k] * gain[k] + sine[k] * sine[k] + (sine[k] || jump ? 0 : noise[k] * noise[k]);
            }
            float boost = fminf(sqrtf(wanted / made), 1.584893192f);
            for (int k = low; k < high; k++)
                gain[k] *= boost, noise[k] *= boost, sine[k] *= boost;
        }
        for (int i = 0; !e && i < 4; i++) { /* (nothing came before to be smoothed with: itself) */
            memcpy(gainAt[start + i], s->fresh ? gain : s->gains[i], sizeof gain);
            memcpy(noiseAt[start + i], s->fresh ? noise : s->noises4[i], sizeof noise);
        }
        s->fresh = false;
        for (int n = from; n < to; n++) {
            memcpy(gainAt[n + 4], gain, (size_t)m * sizeof(float));
            memcpy(noiseAt[n + 4], noise, (size_t)m * sizeof(float));
        }
        for (int n = from; n < to; n++) {
            bool smooth = r->header.smooth && !jump;
            static const Complex turns[4] = {{1, 0}, {0, 1}, {-1, 0}, {0, -1}};
            Complex turn = turns[s->toneIndex & 3];
            for (int k = 0; k < m; k++) {
                float g = gain[k], q1 = noise[k];
                if (smooth) {
                    g = q1 = 0;
                    for (int i = 0; i < 5; i++)
                        g += gainAt[n + 4 - i][k] * smoothing[i], q1 += noiseAt[n + 4 - i][k] * smoothing[i];
                }
                Complex *y = &s->high[n][k + kx];
                y->re *= g, y->im *= g;
                s->noiseIndex = (s->noiseIndex + 1) & 511;
                if (sine[k]) {
                    y->re += sine[k] * turn.re;
                    y->im += sine[k] * ((k + kx) & 1 ? -turn.im : turn.im);
                } else if (!jump) {
                    y->re += q1 * ixheaac_random_phase[s->noiseIndex][0];
                    y->im += q1 * ixheaac_random_phase[s->noiseIndex][1];
                }
            }
            s->toneIndex++;
        }
    }
    int end = 2 * s->border[s->envelopes];
    memcpy(s->gains, gainAt + end, sizeof s->gains), memcpy(s->noises4, noiseAt + end, sizeof s->noises4);
    memcpy(s->toneBefore, toned, sizeof toned);
}

/* The frame's subband samples, low and high, and LATE slots more of the low ones. */
static void
replicate(Replication *r, Side *s, Complex x[SLOTS + LATE][64])
{
    int kx = r->kx, start = 0;
    if (r->ready) {
        patch(r, s);
        adjust(r, s);
        start = 2 * s->border[0];
    } else {
        kx = 32;
    }
    /* Until its first envelope a frame goes on as the last one did. */
    int early = r->ready ? start : 0;
    if (!r->ready && s->endBefore > SLOTS)
        early = s->endBefore - SLOTS;
    memset(x, 0, (SLOTS + LATE) * sizeof *x);
    for (int n = 0; n < SLOTS + LATE; n++) {
        bool old = n < early;
        int split = old ? r->kxBefore : kx;
        memcpy(x[n], s->low[n + AHEAD], (size_t)split * sizeof(Complex));
        if (n >= SLOTS)
            continue;
        if (old && n < LATE)
            memcpy(x[n] + split, s->over[n] + split, (size_t)(64 - split) * sizeof(Complex));
        else if (!old && r->ready)
            memcpy(x[n] + split, s->high[n] + split, (size_t)(64 - split) * sizeof(Complex));
    }
    memset(s->over, 0, sizeof s->over);
    s->endBefore = 0;
    if (!r->ready) {
        s->fresh = true;
        return;
    }
    memcpy(s->over, s->high + SLOTS, sizeof s->over);
    int last = s->envelopes - 1;
    s->endBefore = 2 * s->border[s->envelopes];
    s->envelopesBefore = s->envelopes, s->transientBefore = s->transient, s->fineBefore = s->fine[last];
    memcpy(s->levelBefore, s->level[last], sizeof s->levelBefore);
    memcpy(s->noiseBefore, s->noise[s->noises - 1], sizeof s->noiseBefore);
}

#pragma mark - Parametric stereo

/* The three lowest bands as ten; `x` starts LATE slots early and ends LATE slots late. */
static void
split(const Complex x[LATE + SLOTS + LATE][3], Complex out[SLOTS][STEREO_BANDS])
{
    for (int n = 0; n < SLOTS; n++) {
        Complex eight[8], *o = out[n];
        for (int q = 0; q < 8; q++) {
            float re = 0, im = 0;
            for (int i = 0; i < 13; i++) {
                Complex v = x[n + 12 - i][0], h = split8[q][i];
                re += v.re * h.re - v.im * h.im, im += v.re * h.im + v.im * h.re;
            }
            eight[q] = (Complex){re, im};
        }
        o[0] = eight[6], o[1] = eight[7], o[2] = eight[0], o[3] = eight[1];
        o[4] = (Complex){eight[2].re + eight[5].re, eight[2].im + eight[5].im};
        o[5] = (Complex){eight[3].re + eight[4].re, eight[3].im + eight[4].im};
        for (int band = 1; band < 3; band++)
            for (int q = 0; q < 2; q++) {
                float re = 0, im = 0;
                for (int i = 0; i < 13; i++)
                    re += x[n + 12 - i][band].re * split2[q][i], im += x[n + 12 - i][band].im * split2[q][i];
                o[band == 1 ? 7 - q : 8 + q] = (Complex){re, im};
            }
    }
}

/* A copy of the sound that shares its spectrum but not its phase, quieter after sharp attacks. */
static void
decorrelate(Stereo *p, const Complex in[SLOTS][STEREO_BANDS], Complex out[SLOTS][STEREO_BANDS])
{
    static const float decay[3] = {0.65143905753106f, 0.56471812200776f, 0.48954165955695f};
    float quieter[SLOTS][PARAMETERS];
    for (int n = 0; n < SLOTS; n++) {
        float power[PARAMETERS] = {0};
        for (int k = 0; k < STEREO_BANDS; k++)
            power[parameterOf[k]] += in[n][k].re * in[n][k].re + in[n][k].im * in[n][k].im;
        for (int b = 0; b < PARAMETERS; b++) {
            p->peak[b] = fmaxf(0.76592833836465f * p->peak[b], power[b]);
            p->power[b] += 0.25f * (power[b] - p->power[b]);
            p->difference[b] += 0.25f * (p->peak[b] - power[b] - p->difference[b]);
            float over = 1.5f * p->difference[b];
            quieter[n][b] = over > p->power[b] ? p->power[b] / over : 1;
        }
    }
    memmove(p->delay, p->delay + SLOTS, 14 * sizeof *p->delay);
    memcpy(p->delay + 14, in, SLOTS * sizeof *p->delay);
    for (int m = 0; m < 3; m++)
        memmove(p->link[m], p->link[m] + SLOTS, 5 * sizeof *p->link[m]);
    for (int n = 0; n < SLOTS; n++)
        for (int k = 0; k < STEREO_BANDS; k++) {
            Complex v = p->delay[14 + n - (k < ALLPASS_BANDS ? 2 : k < SHORT_DELAY ? 14 : 1)][k];
            if (k < ALLPASS_BANDS) {
                float slope = k <= 10 ? 1 : fmaxf(0, 1 - 0.05f * (float)(k - 10));
                v = (Complex){v.re * phase[k].re - v.im * phase[k].im, v.re * phase[k].im + v.im * phase[k].re};
                for (int m = 0; m < 3; m++) {
                    /* the link's own output feeds back: what is kept is input + a * output */
                    float a = decay[m] * slope;
                    Complex old = p->link[m][5 + n - (3 + m)][k], t = linkPhase[k][m];
                    Complex o = {old.re * t.re - old.im * t.im - a * v.re, old.re * t.im + old.im * t.re - a * v.im};
                    p->link[m][5 + n][k] = (Complex){v.re + a * o.re, v.im + a * o.im};
                    v = o;
                }
            }
            float g = quieter[n][parameterOf[k]];
            out[n][k] = (Complex){v.re * g, v.im * g};
        }
}

static void
make_stereo(Replication *r)
{
    Stereo *p = r->ps;
    Complex low[LATE + SLOTS + LATE][3], (*x)[64] = r->merged[0], (*y)[64] = r->merged[1];
    Complex direct[SLOTS][STEREO_BANDS], other[SLOTS][STEREO_BANDS];
    memcpy(low, p->history, sizeof p->history);
    for (int n = 0; n < SLOTS + LATE; n++)
        memcpy(low[LATE + n], x[n], sizeof low[0]);
    memcpy(p->history, low + SLOTS, sizeof p->history);
    split(low, direct);
    for (int n = 0; n < SLOTS; n++)
        memcpy(direct[n] + SPLIT, x[n] + 3, (BANDS - 3) * sizeof(Complex));
    decorrelate(p, direct, other);
    int envelopes = r->ready ? p->envelopes : 0, n = 0;
    float target[PARAMETERS][4], slope[PARAMETERS][4];
    for (int e = 0; e < (envelopes ? envelopes : 1); e++) {
        int end = envelopes ? p->border[e] : SLOTS - 1;
        memcpy(target, p->matrix, sizeof target);
        if (envelopes) {
            int level[34], correlation[34];
            memcpy(level, p->level[e], sizeof level), memcpy(correlation, p->correlation[e], sizeof correlation);
            to_twenty(level, p->levelMode), to_twenty(correlation, p->correlationMode);
            for (int b = 0; b < PARAMETERS; b++)
                memcpy(target[b], mixing[p->correlationMode > 2][level[b] + (p->levelMode > 2 ? 30 : 7)][correlation[b]], sizeof target[b]);
        }
        for (int b = 0; b < PARAMETERS; b++)
            for (int i = 0; i < 4; i++)
                slope[b][i] = (target[b][i] - p->matrix[b][i]) / (float)(end - n + 1);
        for (; n <= end; n++) {
            for (int b = 0; b < PARAMETERS; b++)
                for (int i = 0; i < 4; i++)
                    p->matrix[b][i] += slope[b][i];
            memset(x[n], 0, 3 * sizeof(Complex)), memset(y[n], 0, 3 * sizeof(Complex));
            for (int k = 0; k < STEREO_BANDS; k++) {
                const float *h = p->matrix[parameterOf[k]];
                Complex s = direct[n][k], d = other[n][k];
                int to = k >= SPLIT ? k - SPLIT + 3 : k < 6 ? 0 : k < 8 ? 1 : 2;
                Complex left = {h[0] * s.re + h[2] * d.re, h[0] * s.im + h[2] * d.im};
                Complex right = {h[1] * s.re + h[3] * d.re, h[1] * s.im + h[3] * d.im};
                if (to < 3) {
                    x[n][to].re += left.re, x[n][to].im += left.im;
                    y[n][to].re += right.re, y[n][to].im += right.im;
                } else {
                    x[n][to] = left, y[n][to] = right;
                }
            }
        }
        memcpy(p->matrix, target, sizeof target);
    }
}

void
ReplicationRun(Replication *r, float *const in[2], float *const out[2], unsigned stride)
{
    for (unsigned c = 0; c < r->channels; c++) {
        analyse(&r->side[c], in[c]);
        replicate(r, &r->side[c], r->merged[c]);
    }
    if (r->ps)
        make_stereo(r);
    for (unsigned c = 0; c < (r->ps ? 2 : r->channels); c++)
        synthesize(&r->side[c], (const Complex(*)[64])r->merged[c], out[c], stride);
    r->kxBefore = r->ready ? r->kx : 32;
    r->ready = false;
    if (r->ps)
        r->ps->envelopes = 0;
}

void
ReplicationFound(const Replication *r, bool *replicates, bool *parametric)
{
    *replicates = r->haveHeader;
    *parametric = r->ps && r->ps->any;
}
