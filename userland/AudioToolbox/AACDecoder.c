/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * MPEG-4 AAC Low Complexity decoding, written for Finch from the published format
 * (ISO/IEC 14496-3, subpart 4): one packet in, 1024 frames out, in floating point. The
 * format's Huffman codebooks and band tables come from the linked encoder's (vo-aacenc,
 * Apache-2.0), turned into decoding tables here once. Everything in the Low Complexity
 * profile is here: long, short, start and stop windows of both shapes, mid/side and
 * intensity stereo, noise substitution, pulses, temporal noise shaping, any number of
 * channels up to eight. High-Efficiency streams have more in their fill elements, which
 * AACReplication.c makes the rest of the sound from; without it such a stream plays its
 * core. The Main and SSR profiles and coupling channels are not here.
 */
#include "AACReplication.h"
#include <dispatch/dispatch.h>
#include <math.h>
#include <stdlib.h>
#include <string.h>

/* The encoder's tables (aac_rom.h). */
extern const uint16_t huff_ltab1_2[3][3][3][3], huff_ltab3_4[3][3][3][3], huff_ltab5_6[9][9], huff_ltab7_8[8][8],
    huff_ltab9_10[13][13], huff_ltab11[17][17], huff_ltabscf[121];
extern const uint16_t huff_ctab1[3][3][3][3], huff_ctab2[3][3][3][3], huff_ctab3[3][3][3][3], huff_ctab4[3][3][3][3],
    huff_ctab5[9][9], huff_ctab6[9][9], huff_ctab7[8][8], huff_ctab8[8][8], huff_ctab9[13][13], huff_ctab10[13][13],
    huff_ctab11[17][17];
extern const uint32_t huff_ctabscf[121];
extern const uint8_t sfBandTotalShort[12], sfBandTotalLong[12];
extern const int sfBandTabShortOffset[12], sfBandTabLongOffset[12];
extern const short sfBandTabShort[76], sfBandTabLong[325];

enum { ONLY_LONG, LONG_START, EIGHT_SHORT, LONG_STOP };
enum { NOISE = 13, INTENSITY_OUT = 14, INTENSITY_IN = 15 };

static const double rates[13] = {96000, 88200, 64000, 48000, 44100, 32000, 24000, 22050, 16000, 12000, 11025, 8000, 7350};

#pragma mark - Bits

typedef struct {
    const uint8_t *p;
    size_t bits, at;
    bool over;
} Bits;

static uint32_t
get(Bits *b, unsigned n)
{
    uint32_t v = 0;
    if (b->at + n > b->bits) {
        b->over = true;
        b->at = b->bits;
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
} Tree;

static Tree books[12], scaleBook;
static float sineLong[1024], sineShort[128], kbdLong[1024], kbdShort[128];
static float power43[8192];

static bool
plant(Tree *t, int *used, uint32_t code, unsigned length, int index)
{
    int at = 0;
    for (unsigned i = length; i-- > 0;) {
        int bit = code >> i & 1;
        if (!i) {
            t->node[at][bit] = (int16_t)~index;
            return true;
        }
        if (!t->node[at][bit])
            t->node[at][bit] = (int16_t)(*used)++;
        at = t->node[at][bit];
        if (at < 0)
            return false;
    }
    return false;
}

static void
grow(Tree *t, const uint16_t *codes, const uint32_t *wide, const uint16_t *lengths, int shift, int count)
{
    int used = 1;
    t->node = calloc((size_t)count * 2, sizeof *t->node);
    for (int i = 0; i < count; i++)
        plant(t, &used, wide ? wide[i] : codes[i], lengths[i] >> shift & 0xff, i);
}

static double
bessel(double x)
{
    double sum = 1, term = 1;
    for (int k = 1; k < 60; k++) {
        term *= x / (2 * k) * (x / (2 * k));
        sum += term;
    }
    return sum;
}

static void
kaiser(float *w, int n, double alpha)
{
    double total = 0, run = 0;
    for (int i = 0; i <= n; i++)
        total += bessel(M_PI * alpha * sqrt(1 - pow(2.0 * i / n - 1, 2)));
    for (int i = 0; i < n; i++) {
        run += bessel(M_PI * alpha * sqrt(1 - pow(2.0 * i / n - 1, 2)));
        w[i] = (float)sqrt(run / total);
    }
}

static void
make_tables(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        grow(&books[1], &huff_ctab1[0][0][0][0], NULL, &huff_ltab1_2[0][0][0][0], 8, 81);
        grow(&books[2], &huff_ctab2[0][0][0][0], NULL, &huff_ltab1_2[0][0][0][0], 0, 81);
        grow(&books[3], &huff_ctab3[0][0][0][0], NULL, &huff_ltab3_4[0][0][0][0], 8, 81);
        grow(&books[4], &huff_ctab4[0][0][0][0], NULL, &huff_ltab3_4[0][0][0][0], 0, 81);
        grow(&books[5], &huff_ctab5[0][0], NULL, &huff_ltab5_6[0][0], 8, 81);
        grow(&books[6], &huff_ctab6[0][0], NULL, &huff_ltab5_6[0][0], 0, 81);
        grow(&books[7], &huff_ctab7[0][0], NULL, &huff_ltab7_8[0][0], 8, 64);
        grow(&books[8], &huff_ctab8[0][0], NULL, &huff_ltab7_8[0][0], 0, 64);
        grow(&books[9], &huff_ctab9[0][0], NULL, &huff_ltab9_10[0][0], 8, 169);
        grow(&books[10], &huff_ctab10[0][0], NULL, &huff_ltab9_10[0][0], 0, 169);
        grow(&books[11], &huff_ctab11[0][0], NULL, &huff_ltab11[0][0], 0, 289);
        grow(&scaleBook, NULL, huff_ctabscf, huff_ltabscf, 0, 121);
        for (int i = 0; i < 1024; i++)
            sineLong[i] = (float)sin(M_PI / 2048 * (i + 0.5));
        for (int i = 0; i < 128; i++)
            sineShort[i] = (float)sin(M_PI / 256 * (i + 0.5));
        kaiser(kbdLong, 1024, 4);
        kaiser(kbdShort, 128, 6);
        for (int i = 0; i < 8192; i++)
            power43[i] = (float)pow(i, 4.0 / 3);
    });
}

static int
decode_symbol(Bits *b, const Tree *t)
{
    int at = 0;
    for (int i = 0; i < 24; i++) {
        at = t->node[at][get(b, 1)];
        if (at < 0)
            return ~at;
        if (!at || b->over)
            break;
    }
    b->over = true;
    return 0;
}

#pragma mark - The transform

typedef struct {
    int m;             /* coefficients: 1024 or 128 */
    float *twiddle;    /* m/2 complex: exp(-i pi (8n+1) / 8m) */
    float *root;       /* m/4 complex roots of the m/2-point transform */
    uint16_t *reverse;
} Transform;

static bool
transform_init(Transform *t, int m)
{
    int n = m / 2, log = 0;
    while (1 << log < n)
        log++;
    t->m = m;
    t->twiddle = malloc((size_t)n * 2 * sizeof(float));
    t->root = malloc((size_t)n * sizeof(float));
    t->reverse = malloc((size_t)n * sizeof(uint16_t));
    if (!t->twiddle || !t->root || !t->reverse)
        return false;
    for (int i = 0; i < n; i++) {
        double a = -M_PI * (8 * i + 1) / (8.0 * m);
        t->twiddle[2 * i] = (float)cos(a), t->twiddle[2 * i + 1] = (float)sin(a);
        int r = 0;
        for (int k = 0; k < log; k++)
            r |= (i >> k & 1) << (log - 1 - k);
        t->reverse[i] = (uint16_t)r;
    }
    for (int i = 0; i < n / 2; i++) {
        double a = -2 * M_PI * i / n;
        t->root[2 * i] = (float)cos(a), t->root[2 * i + 1] = (float)sin(a);
    }
    return true;
}

static void
transform_free(Transform *t)
{
    free(t->twiddle), free(t->root), free(t->reverse);
}

/* The type-IV cosine transform the inverse MDCT folds out of, through a half-size complex FFT. */
static void
cosine4(const Transform *t, const float *x, float *y)
{
    int m = t->m, n = m / 2;
    float z[1024];
    for (int i = 0; i < n; i++) {
        float re = x[2 * i], im = x[m - 1 - 2 * i], c = t->twiddle[2 * i], s = t->twiddle[2 * i + 1];
        int r = t->reverse[i];
        z[2 * r] = re * c - im * s;
        z[2 * r + 1] = re * s + im * c;
    }
    for (int half = 1; half < n; half *= 2)
        for (int k = 0; k < half; k++) {
            float c = t->root[2 * (k * (n / 2 / half))], s = t->root[2 * (k * (n / 2 / half)) + 1];
            for (int a = k; a < n; a += 2 * half) {
                int b = a + half;
                float re = z[2 * b] * c - z[2 * b + 1] * s, im = z[2 * b] * s + z[2 * b + 1] * c;
                z[2 * b] = z[2 * a] - re, z[2 * b + 1] = z[2 * a + 1] - im;
                z[2 * a] += re, z[2 * a + 1] += im;
            }
        }
    for (int i = 0; i < n; i++) {
        float re = z[2 * i], im = z[2 * i + 1], c = t->twiddle[2 * i], s = t->twiddle[2 * i + 1];
        y[2 * i] = re * c - im * s;
        y[m - 1 - 2 * i] = -(re * s + im * c);
    }
}

/* 2m windowless samples from m coefficients, scaled as the format defines and to full scale 1. */
static void
inverse_mdct(const Transform *t, const float *x, float *out)
{
    int m = t->m;
    float y[1024], scale = 1.0f / ((float)m * 32768.0f);
    cosine4(t, x, y);
    for (int i = 0; i < m / 2; i++)
        out[i] = y[i + m / 2] * scale;
    for (int i = m / 2; i < 3 * m / 2; i++)
        out[i] = -y[3 * m / 2 - 1 - i] * scale;
    for (int i = 3 * m / 2; i < 2 * m; i++)
        out[i] = -y[i - 3 * m / 2] * scale;
}

#pragma mark - The decoder

typedef struct {
    int sequence, shape, maxBand, groups, windows;
    int groupLength[8];
    int bands;
    const short *offset;
} Info;

typedef struct {
    int filters;
    struct { int length, order, direction; float a[33]; } filter[4];
} Shaping;

typedef struct {
    Info info;
    uint8_t book[8][64];
    int factor[8][64];
    bool shaped;
    Shaping shaping[8];
    float spectrum[1024];
} Channel;

struct AACDecoder {
    AACConfig config;
    int table;        /* rate index into the band tables */
    Transform lng, shrt;
    float overlap[AAC_MAX_CHANNELS][1024];
    int shape[AAC_MAX_CHANNELS];
    uint32_t random;
    Channel channel[2];
    /* High Efficiency: the packet's elements, each with a replicator of its own */
    Replication *replication[AAC_MAX_CHANNELS];
    unsigned width[AAC_MAX_CHANNELS]; /* the channels each was made for */
    float (*core)[AAC_FRAME]; /* the channels at the lower rate */
};

int
AACRateIndex(double rate)
{
    for (int i = 0; i < 13; i++)
        if (rates[i] == rate)
            return i;
    return -1;
}

bool
AACMakeConfig(double rate, unsigned channels, uint8_t out[2])
{
    int index = AACRateIndex(rate);
    if (index < 0 || !channels || channels > 8 || channels == 7)
        return false;
    unsigned config = channels == 8 ? 7 : channels;
    out[0] = (uint8_t)(2 << 3 | index >> 1);
    out[1] = (uint8_t)((index & 1) << 7 | config << 3);
    return true;
}

/* A program config element; its channel count. */
static unsigned
program_config(Bits *b)
{
    get(b, 4 + 2 + 4);
    unsigned front = get(b, 4), side = get(b, 4), back = get(b, 4), lfe = get(b, 2), data = get(b, 3), coupling = get(b, 4);
    if (get(b, 1))
        get(b, 4);
    if (get(b, 1))
        get(b, 4);
    if (get(b, 1))
        get(b, 3);
    unsigned channels = lfe;
    for (unsigned i = 0; i < front + side + back; i++) {
        channels += get(b, 1) ? 2 : 1;
        get(b, 4);
    }
    get(b, lfe * 4 > 32 ? 32 : lfe * 4);
    for (unsigned i = 0; i < data; i++)
        get(b, 4);
    for (unsigned i = 0; i < coupling; i++)
        get(b, 5);
    b->at = (b->at + 7) & ~(size_t)7;
    if (b->at > b->bits)
        b->over = true;
    unsigned comment = get(b, 8);
    for (unsigned i = 0; i < comment; i++)
        get(b, 8);
    return channels;
}

static double
read_rate(Bits *b)
{
    unsigned index = get(b, 4);
    return index == 15 ? get(b, 24) : index < 13 ? rates[index] : 0;
}

bool
AACParseConfig(const uint8_t *bytes, size_t size, AACConfig *config)
{
    Bits b = {bytes, size * 8, 0, false};
    memset(config, 0, sizeof *config);
    config->objectType = get(&b, 5);
    if (config->objectType == 31)
        config->objectType = 32 + get(&b, 6);
    config->rateIndex = get(&b, 4);
    if (config->rateIndex == 15) {
        config->sampleRate = get(&b, 24);
        int index = AACRateIndex(config->sampleRate);
        config->rateIndex = index < 0 ? 15 : (unsigned)index;
    } else if (config->rateIndex < 13) {
        config->sampleRate = rates[config->rateIndex];
    }
    config->channelConfig = get(&b, 4);
    if (config->objectType == 5 || config->objectType == 29) { /* High Efficiency, said first */
        config->replicates = true;
        config->parametric = config->objectType == 29;
        config->fullRate = read_rate(&b);
        config->objectType = get(&b, 5);
    }
    config->channels = config->channelConfig == 7 ? 8 : config->channelConfig;
    bool shortFrames = get(&b, 1);
    if (get(&b, 1))
        get(&b, 14);
    get(&b, 1);
    if (config->objectType == 2 && !config->channelConfig)
        config->channels = program_config(&b);
    if (shortFrames)
        config->objectType = 0;
    if (b.over || !(config->sampleRate > 0))
        return false;
    /* High Efficiency said after the core's description, for decoders that don't know it */
    if (!config->replicates && b.bits - b.at >= 16 && get(&b, 11) == 0x2b7 && get(&b, 5) == 5 && get(&b, 1)) {
        config->replicates = true;
        config->fullRate = read_rate(&b);
        if (b.bits - b.at >= 12 && get(&b, 11) == 0x548)
            config->parametric = get(&b, 1);
    }
    return true;
}

AACDecoder *
AACDecoderCreate(const AACConfig *config)
{
    if (config->objectType != 2 || config->rateIndex > 12 || !config->channels || config->channels > AAC_MAX_CHANNELS)
        return NULL;
    make_tables();
    AACDecoder *d = calloc(1, sizeof *d);
    if (!d)
        return NULL;
    d->config = *config;
    d->table = config->rateIndex > 11 ? 11 : (int)config->rateIndex;
    d->random = 1;
    if (config->parametric && config->channels != 1)
        d->config.parametric = false;
    if (!transform_init(&d->lng, 1024) || !transform_init(&d->shrt, 128) ||
        (config->replicates && !(d->core = calloc(config->channels, sizeof *d->core)))) {
        AACDecoderFree(d);
        return NULL;
    }
    return d;
}

void
AACDecoderReset(AACDecoder *d)
{
    memset(d->overlap, 0, sizeof d->overlap);
    memset(d->shape, 0, sizeof d->shape);
    d->random = 1;
    for (int i = 0; i < AAC_MAX_CHANNELS; i++)
        if (d->replication[i])
            ReplicationReset(d->replication[i]);
}

unsigned
AACDecoderFrames(const AACDecoder *d)
{
    return d->config.replicates ? 2 * AAC_FRAME : AAC_FRAME;
}

unsigned
AACDecoderChannels(const AACDecoder *d)
{
    return d->config.replicates && d->config.parametric ? 2 : d->config.channels;
}

void
AACDecoderFree(AACDecoder *d)
{
    if (!d)
        return;
    transform_free(&d->lng);
    transform_free(&d->shrt);
    for (int i = 0; i < AAC_MAX_CHANNELS; i++)
        ReplicationFree(d->replication[i]);
    free(d->core);
    free(d);
}

static bool
read_info(AACDecoder *d, Bits *b, Info *o)
{
    memset(o, 0, sizeof *o);
    get(b, 1);
    o->sequence = (int)get(b, 2);
    o->shape = (int)get(b, 1);
    o->groups = 1;
    o->groupLength[0] = 1;
    if (o->sequence == EIGHT_SHORT) {
        o->windows = 8;
        o->maxBand = (int)get(b, 4);
        uint32_t grouping = get(b, 7);
        for (int i = 6; i >= 0; i--) {
            if (!(grouping >> i & 1))
                o->groupLength[o->groups++] = 0;
            o->groupLength[o->groups - 1]++;
        }
        o->bands = sfBandTotalShort[d->table];
        o->offset = sfBandTabShort + sfBandTabShortOffset[d->table];
    } else {
        o->windows = 1;
        o->maxBand = (int)get(b, 6);
        if (get(b, 1)) /* prediction: not in this profile */
            return false;
        o->bands = sfBandTotalLong[d->table];
        o->offset = sfBandTabLong + sfBandTabLongOffset[d->table];
    }
    return !b->over && o->maxBand <= o->bands;
}

static bool
read_sections(Bits *b, Channel *c)
{
    unsigned bits = c->info.sequence == EIGHT_SHORT ? 3 : 5, escape = (1u << bits) - 1;
    for (int g = 0; g < c->info.groups; g++)
        for (int k = 0; k < c->info.maxBand;) {
            unsigned book = get(b, 4), length = 0, more;
            do {
                more = get(b, bits);
                length += more;
            } while (more == escape && !b->over);
            if (b->over || book == 12 || !length || k + (int)length > c->info.maxBand)
                return false;
            while (length--)
                c->book[g][k++] = (uint8_t)book;
        }
    return true;
}

static bool
read_factors(Bits *b, Channel *c, int gain)
{
    int factor = gain, position = 0, noise = gain - 90;
    bool firstNoise = true;
    for (int g = 0; g < c->info.groups; g++)
        for (int k = 0; k < c->info.maxBand; k++) {
            int book = c->book[g][k];
            if (!book) {
                c->factor[g][k] = 0;
            } else if (book >= INTENSITY_OUT) {
                position += decode_symbol(b, &scaleBook) - 60;
                c->factor[g][k] = position;
            } else if (book == NOISE) {
                if (firstNoise)
                    noise += (int)get(b, 9) - 256;
                else
                    noise += decode_symbol(b, &scaleBook) - 60;
                firstNoise = false;
                c->factor[g][k] = noise;
            } else {
                factor += decode_symbol(b, &scaleBook) - 60;
                if (factor < 0 || factor > 255)
                    return false;
                c->factor[g][k] = factor;
            }
            if (b->over || abs(c->factor[g][k]) > 1024)
                return false;
        }
    return true;
}

static bool
read_shaping(Bits *b, Channel *c)
{
    bool brief = c->info.sequence == EIGHT_SHORT;
    for (int w = 0; w < c->info.windows; w++) {
        Shaping *s = &c->shaping[w];
        s->filters = (int)get(b, brief ? 1 : 2);
        if (!s->filters)
            continue;
        int resolution = (int)get(b, 1) + 3;
        for (int f = 0; f < s->filters; f++) {
            s->filter[f].length = (int)get(b, brief ? 4 : 6);
            int order = s->filter[f].order = (int)get(b, brief ? 3 : 5);
            if (order > 20)
                return false;
            if (!order)
                continue;
            s->filter[f].direction = (int)get(b, 1);
            int bits = resolution - (int)get(b, 1);
            double positive = ((1 << (resolution - 1)) - 0.5) / M_PI_2, negative = ((1 << (resolution - 1)) + 0.5) / M_PI_2;
            float *a = s->filter[f].a, next[33];
            a[0] = 1;
            for (int m = 1; m <= order; m++) {
                int q = (int)get(b, (unsigned)bits);
                if (q >> (bits - 1))
                    q -= 1 << bits;
                float k = (float)sin(q / (q >= 0 ? positive : negative));
                for (int i = 1; i < m; i++)
                    next[i] = a[i] + k * a[m - i];
                memcpy(a + 1, next + 1, (size_t)(m - 1) * sizeof *a);
                a[m] = k;
            }
        }
    }
    return !b->over;
}

/* A section's quantized values: four or two at a time, by its codebook. */
static bool
read_values(Bits *b, int book, int *q)
{
    int symbol = decode_symbol(b, &books[book]);
    if (book <= 4) {
        int v[4] = {symbol / 27, symbol / 9 % 3, symbol / 3 % 3, symbol % 3};
        for (int i = 0; i < 4; i++)
            q[i] = book <= 2 ? v[i] - 1 : v[i] && get(b, 1) ? -v[i] : v[i];
        return !b->over;
    }
    static const int side[12] = {0, 0, 0, 0, 0, 9, 9, 8, 8, 13, 13, 17};
    q[0] = symbol / side[book], q[1] = symbol % side[book];
    if (book <= 6) {
        q[0] -= 4, q[1] -= 4;
        return !b->over;
    }
    bool minus[2];
    for (int i = 0; i < 2; i++)
        minus[i] = q[i] && get(b, 1);
    if (book == 11)
        for (int i = 0; i < 2; i++)
            if (q[i] == 16) {
                unsigned n = 4;
                while (get(b, 1) && !b->over)
                    if (++n > 12)
                        return false;
                q[i] = (1 << n) + (int)get(b, n);
            }
    for (int i = 0; i < 2; i++)
        if (minus[i])
            q[i] = -q[i];
    return !b->over;
}

static bool
read_channel(AACDecoder *d, Bits *b, Channel *c, bool common)
{
    int gain = (int)get(b, 8);
    if (!common && !read_info(d, b, &c->info))
        return false;
    memset(c->book, 0, sizeof c->book);
    memset(c->spectrum, 0, sizeof c->spectrum);
    memset(c->shaping, 0, sizeof c->shaping);
    if (!read_sections(b, c) || !read_factors(b, c, gain))
        return false;
    int pulses = 0, pulseAt[4] = {0}, pulseBy[4] = {0};
    if (get(b, 1)) {
        if (c->info.sequence == EIGHT_SHORT)
            return false;
        pulses = (int)get(b, 2) + 1;
        int band = (int)get(b, 6);
        if (band >= c->info.bands)
            return false;
        int at = c->info.offset[band];
        for (int i = 0; i < pulses; i++) {
            at += (int)get(b, 5);
            pulseAt[i] = at, pulseBy[i] = (int)get(b, 4);
            if (at >= 1024)
                return false;
        }
    }
    c->shaped = get(b, 1);
    if (c->shaped && !read_shaping(b, c))
        return false;
    if (get(b, 1)) /* gain control: the SSR profile's */
        return false;
    int quantized[1024] = {0};
    for (int g = 0, first = 0; g < c->info.groups; first += c->info.groupLength[g++])
        for (int k = 0; k < c->info.maxBand; k++) {
            int book = c->book[g][k];
            if (!book || book >= NOISE)
                continue;
            for (int w = first; w < first + c->info.groupLength[g]; w++)
                for (int i = c->info.offset[k]; i < c->info.offset[k + 1]; i += book <= 4 ? 4 : 2)
                    if (!read_values(b, book, quantized + w * 128 + i))
                        return false;
        }
    for (int i = 0; i < pulses; i++)
        quantized[pulseAt[i]] += quantized[pulseAt[i]] > 0 ? pulseBy[i] : -pulseBy[i];
    for (int g = 0, first = 0; g < c->info.groups; first += c->info.groupLength[g++])
        for (int k = 0; k < c->info.maxBand; k++) {
            if (!c->book[g][k] || c->book[g][k] >= NOISE)
                continue;
            float scale = exp2f(0.25f * (float)(c->factor[g][k] - 100));
            for (int w = first; w < first + c->info.groupLength[g]; w++)
                for (int i = c->info.offset[k]; i < c->info.offset[k + 1]; i++) {
                    int q = quantized[w * 128 + i], m = abs(q);
                    float v = m < 8192 ? power43[m] : powf((float)m, 4.0f / 3);
                    c->spectrum[w * 128 + i] = (q < 0 ? -v : v) * scale;
                }
        }
    return !b->over;
}

static void
make_noise(AACDecoder *d, float *x, int count, int factor)
{
    float energy = 0;
    for (int i = 0; i < count; i++) {
        d->random = d->random * 1664525u + 1013904223u;
        x[i] = (float)(int32_t)d->random;
        energy += x[i] * x[i];
    }
    float scale = energy > 0 ? exp2f(0.25f * (float)factor) / sqrtf(energy) : 0;
    for (int i = 0; i < count; i++)
        x[i] *= scale;
}

/* Noise bands; in a pair, a band noisy in both channels and marked mid/side is the same noise. */
static void
fill_noise(AACDecoder *d, Channel *c, const Channel *left, bool used[8][64])
{
    for (int g = 0, first = 0; g < c->info.groups; first += c->info.groupLength[g++])
        for (int k = 0; k < c->info.maxBand; k++) {
            if (c->book[g][k] != NOISE)
                continue;
            int at = c->info.offset[k], count = c->info.offset[k + 1] - at;
            bool same = left && used[g][k] && left->book[g][k] == NOISE;
            float ratio = same ? exp2f(0.25f * (float)(c->factor[g][k] - left->factor[g][k])) : 0;
            for (int w = first; w < first + c->info.groupLength[g]; w++) {
                float *x = c->spectrum + w * 128 + at;
                if (!same)
                    make_noise(d, x, count, c->factor[g][k]);
                else
                    for (int i = 0; i < count; i++)
                        x[i] = left->spectrum[w * 128 + at + i] * ratio;
            }
        }
}

static void
join_stereo(Channel *l, Channel *r, bool used[8][64], int mask)
{
    for (int g = 0, first = 0; g < l->info.groups; first += l->info.groupLength[g++])
        for (int k = 0; k < l->info.maxBand; k++) {
            int book = r->book[g][k], from = l->info.offset[k], to = l->info.offset[k + 1];
            if (book >= INTENSITY_OUT) {
                float scale = exp2f(-0.25f * (float)r->factor[g][k]);
                if ((book == INTENSITY_OUT) != (mask == 1 && used[g][k]))
                    scale = -scale;
                for (int w = first; w < first + l->info.groupLength[g]; w++)
                    for (int i = from; i < to; i++)
                        r->spectrum[w * 128 + i] = l->spectrum[w * 128 + i] * scale;
            } else if (used[g][k] && book != NOISE && l->book[g][k] != NOISE) {
                for (int w = first; w < first + l->info.groupLength[g]; w++)
                    for (int i = from; i < to; i++) {
                        float m = l->spectrum[w * 128 + i], s = r->spectrum[w * 128 + i];
                        l->spectrum[w * 128 + i] = m + s, r->spectrum[w * 128 + i] = m - s;
                    }
            }
        }
}

static void
shape_noise(AACDecoder *d, Channel *c)
{
    static const uint8_t mostLong[12] = {31, 31, 34, 40, 42, 51, 46, 46, 42, 42, 42, 39};
    static const uint8_t mostShort[12] = {9, 9, 10, 14, 14, 14, 14, 14, 14, 14, 14, 14};
    if (!c->shaped)
        return;
    int most = c->info.sequence == EIGHT_SHORT ? mostShort[d->table] : mostLong[d->table];
    if (most > c->info.maxBand)
        most = c->info.maxBand;
    for (int w = 0; w < c->info.windows; w++) {
        int top = c->info.bands;
        for (int f = 0; f < c->shaping[w].filters; f++) {
            int bottom = top - c->shaping[w].filter[f].length, order = c->shaping[w].filter[f].order;
            if (bottom < 0)
                bottom = 0;
            int start = c->info.offset[bottom < most ? bottom : most], end = c->info.offset[top < most ? top : most];
            top = bottom;
            if (!order || end <= start)
                continue;
            const float *a = c->shaping[w].filter[f].a;
            int step = c->shaping[w].filter[f].direction ? -1 : 1, n = end - start;
            float *x = c->spectrum + w * 128 + (step < 0 ? end - 1 : start);
            for (int i = 0; i < n; i++) {
                float v = x[i * step];
                for (int k = 1; k <= order && k <= i; k++)
                    v -= a[k] * x[(i - k) * step];
                x[i * step] = v;
            }
        }
    }
}

static void
synthesize(AACDecoder *d, Channel *c, unsigned channel, float *out)
{
    float block[2048] = {0}, *overlap = d->overlap[channel];
    int sequence = c->info.sequence;
    const float *longBefore = d->shape[channel] ? kbdLong : sineLong, *longNow = c->info.shape ? kbdLong : sineLong;
    const float *shortBefore = d->shape[channel] ? kbdShort : sineShort, *shortNow = c->info.shape ? kbdShort : sineShort;
    if (sequence == EIGHT_SHORT) {
        for (int w = 0; w < 8; w++) {
            float part[256];
            const float *rise = w ? shortNow : shortBefore;
            inverse_mdct(&d->shrt, c->spectrum + w * 128, part);
            for (int i = 0; i < 128; i++) {
                block[448 + w * 128 + i] += part[i] * rise[i];
                block[448 + w * 128 + 128 + i] += part[128 + i] * shortNow[127 - i];
            }
        }
    } else {
        inverse_mdct(&d->lng, c->spectrum, block);
        if (sequence == LONG_STOP) {
            memset(block, 0, 448 * sizeof *block);
            for (int i = 0; i < 128; i++)
                block[448 + i] *= shortBefore[i];
        } else {
            for (int i = 0; i < 1024; i++)
                block[i] *= longBefore[i];
        }
        if (sequence == LONG_START) {
            for (int i = 0; i < 128; i++)
                block[1024 + 448 + i] *= shortNow[127 - i];
            memset(block + 1024 + 576, 0, 448 * sizeof *block);
        } else {
            for (int i = 0; i < 1024; i++)
                block[1024 + i] *= longNow[1023 - i];
        }
    }
    unsigned stride = d->core ? 1 : d->config.channels;
    out = d->core ? d->core[channel] : out + channel;
    for (int i = 0; i < 1024; i++)
        out[(unsigned)i * stride] = block[i] + overlap[i];
    memcpy(overlap, block + 1024, 1024 * sizeof *overlap);
    d->shape[channel] = c->info.shape;
}

/* The replicator for the element whose first channel is `at`, made when it's first needed. */
static Replication *
replication_at(AACDecoder *d, unsigned at, unsigned channels)
{
    if (d->width[at] != channels) {
        ReplicationFree(d->replication[at]);
        d->replication[at] = ReplicationCreate(d->config.sampleRate, channels, d->config.parametric);
        d->width[at] = channels;
    }
    return d->replication[at];
}

/* The core's channels brought to the full rate, into their places. */
static void
replicate(AACDecoder *d, const uint8_t widths[AAC_MAX_CHANNELS], unsigned channels, float *out)
{
    unsigned stride = AACDecoderChannels(d);
    for (unsigned at = 0; at < channels; at += widths[at]) {
        Replication *r = replication_at(d, at, widths[at]);
        float *to[2] = {out + at, out + at + 1};
        if (r)
            ReplicationRun(r, (float *const[2]){d->core[at], widths[at] == 2 ? d->core[at + 1] : NULL}, to, stride);
    }
}

bool
AACDecoderDecode(AACDecoder *d, const uint8_t *packet, size_t size, float *out)
{
    Bits b = {packet, size * 8, 0, false};
    unsigned at = 0, channels = d->config.channels, last = 0;
    size_t all = (size_t)AACDecoderFrames(d) * AACDecoderChannels(d);
    uint8_t widths[AAC_MAX_CHANNELS] = {0};
    memset(out, 0, all * sizeof *out);
    while (!b.over) {
        unsigned element = get(&b, 3);
        if (b.over || element == 7)
            break;
        switch (element) {
        case 0: /* one channel */
        case 3: /* low frequencies */
            get(&b, 4);
            if (at >= channels || !read_channel(d, &b, &d->channel[0], false))
                goto damaged;
            fill_noise(d, &d->channel[0], NULL, NULL);
            shape_noise(d, &d->channel[0]);
            last = at, widths[at] = 1;
            synthesize(d, &d->channel[0], at++, out);
            break;
        case 1: { /* a pair */
            Channel *l = &d->channel[0], *r = &d->channel[1];
            bool used[8][64] = {{false}};
            int mask = 0;
            get(&b, 4);
            bool common = get(&b, 1);
            if (common) {
                if (!read_info(d, &b, &l->info))
                    goto damaged;
                r->info = l->info;
                mask = (int)get(&b, 2);
                for (int g = 0; mask && g < l->info.groups; g++)
                    for (int k = 0; k < l->info.maxBand; k++)
                        used[g][k] = mask == 2 || get(&b, 1);
            }
            if (at + 2 > channels || !read_channel(d, &b, l, common) || !read_channel(d, &b, r, common))
                goto damaged;
            fill_noise(d, l, NULL, NULL);
            fill_noise(d, r, common ? l : NULL, used);
            if (common)
                join_stereo(l, r, used, mask);
            shape_noise(d, l), shape_noise(d, r);
            last = at, widths[at] = 2;
            synthesize(d, l, at++, out), synthesize(d, r, at++, out);
            break;
        }
        case 4: { /* data */
            get(&b, 4);
            bool align = get(&b, 1);
            unsigned count = get(&b, 8);
            if (count == 255)
                count += get(&b, 8);
            if (align)
                b.at = (b.at + 7) & ~(size_t)7;
            b.at += count * 8;
            break;
        }
        case 5:
            program_config(&b);
            break;
        case 6: { /* fill, where band replication travels */
            unsigned count = get(&b, 4);
            if (count == 15)
                count += get(&b, 8) - 1;
            size_t after = b.at + count * 8;
            if (count && at && d->core && after <= b.bits) {
                unsigned kind = get(&b, 4);
                Replication *r = kind == 13 || kind == 14 ? replication_at(d, last, widths[last]) : NULL;
                if (r)
                    ReplicationRead(r, packet, b.at, count * 8 - 4, kind == 14);
            }
            b.at = after;
            break;
        }
        default: /* coupling */
            goto damaged;
        }
        if (b.at > b.bits)
            goto damaged;
    }
    if (at) {
        if (d->core)
            replicate(d, widths, at, out);
        return true;
    }
damaged:
    memset(out, 0, all * sizeof *out);
    return false;
}

void
AACFindReplication(const AACConfig *config, const uint8_t *packet, size_t size, bool *replicates, bool *parametric)
{
    AACConfig full = *config;
    *replicates = *parametric = false;
    full.replicates = true;
    full.parametric = config->channels == 1;
    AACDecoder *d = AACDecoderCreate(&full);
    float *out = d ? calloc((size_t)AACDecoderFrames(d) * AACDecoderChannels(d), sizeof *out) : NULL;
    if (out && AACDecoderDecode(d, packet, size, out) && d->replication[0])
        ReplicationFound(d->replication[0], replicates, parametric);
    free(out);
    AACDecoderFree(d);
}
