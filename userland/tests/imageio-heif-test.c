/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * ImageIO reading HEIF: AVIF and HEIC files put together here box by box
 * around three small AV1 pictures (of this test's own drawing), with every
 * property, transform, colour description and layout ImageIO acts on, files
 * with mistakes in them, and files cut short. Types, counts, statuses,
 * properties, metadata and image layouts are printed; decoded pixels are
 * compared with macOS's here, and must be within one level.
 *
 * The HEVC pictures are ones nobody can decode (imageio-heic-test has real ones).
 *
 *   finch-imageio-heif-test
 */
#include "imageio-dump.h"

/* 48 by 32: red across, green down, blue in a check. 4:2:0, full range, BT.601. */
static const uint8_t colour[] = {
    0x12, 0x00, 0x0a, 0x0d, 0x00, 0x00, 0x00, 0x02, 0xa5, 0xff, 0x3f, 0xfe, 0x04, 0x08, 0x08, 0x1a, 0x10, 0x32, 0xc7,
    0x01, 0x10, 0x01, 0xb2, 0x00, 0x30, 0xc3, 0x0c, 0x20, 0xf1, 0x5d, 0x49, 0xdf, 0x06, 0x21, 0x69, 0x06, 0x78, 0xeb,
    0x3e, 0x00, 0xb0, 0xd4, 0xe0, 0x01, 0x36, 0xe5, 0x3e, 0xf3, 0x66, 0x2d, 0x2a, 0xc6, 0xd7, 0x26, 0x77, 0xed, 0xac,
    0x25, 0x13, 0xa2, 0x14, 0x20, 0x00, 0xf9, 0x2d, 0xb4, 0x91, 0x04, 0x33, 0xc9, 0x5f, 0x6f, 0x6a, 0x95, 0x85, 0x0d,
    0xfd, 0x0e, 0x5a, 0x28, 0x40, 0x6e, 0xbb, 0xbb, 0x9e, 0x84, 0xf6, 0x80, 0xd8, 0xf4, 0x61, 0x00, 0xb1, 0xad, 0xcf,
    0x76, 0x73, 0x0b, 0x21, 0xe7, 0xee, 0x6f, 0xd2, 0x6d, 0xe6, 0x4d, 0xd6, 0x3f, 0xd4, 0x62, 0xad, 0xbb, 0xb9, 0x1e,
    0xfe, 0x74, 0xf7, 0xfa, 0x7b, 0x82, 0x26, 0x43, 0x26, 0xbe, 0xab, 0x57, 0x3e, 0x39, 0x32, 0xd2, 0x00, 0x2e, 0x10,
    0x59, 0xe3, 0x84, 0xc2, 0x4f, 0xd7, 0x4e, 0xdf, 0xae, 0xc4, 0x8a, 0xda, 0x6b, 0x4e, 0x58, 0xf7, 0x61, 0xa9, 0x96,
    0xfb, 0x60, 0x75, 0x4c, 0xbd, 0x2e, 0xda, 0x87, 0xa1, 0x1c, 0x60, 0xc0, 0x9e, 0x6c, 0x3a, 0x66, 0x38, 0x51, 0x51,
    0x45, 0xfc, 0x06, 0xde, 0xf0, 0x5d, 0x80, 0xd3, 0xda, 0x07, 0x15, 0xad, 0xd0, 0x24, 0x0f, 0x6c, 0xce, 0x48, 0xe7,
    0x5f, 0xf8, 0xa5, 0xd4, 0x5f, 0xa5, 0x10, 0x1c, 0xa2, 0x13, 0xcf, 0x21, 0x18, 0xee, 0x9b, 0x2a, 0x3a, 0x63, 0x6f,
    0xd8, 0x7c, 0xd9, 0x84, 0x47, 0xfb, 0x75, 0xa9, 0x00, 0x90,
};
static const uint8_t alpha[] = {
    0x12, 0x00, 0x0a, 0x0a, 0x00, 0x00, 0x00, 0x02, 0xa5, 0xff, 0x3f, 0xfe, 0x0a, 0x80, 0x32, 0x35, 0x10, 0x01, 0x8e,
    0x00, 0x20, 0x88, 0xf1, 0x33, 0x5e, 0xb8, 0xe6, 0x5f, 0x99, 0xd8, 0x81, 0x7f, 0xc5, 0x0e, 0x3c, 0xad, 0xae, 0xb8,
    0x97, 0x05, 0x3d, 0x27, 0x11, 0x1d, 0x07, 0x89, 0x6c, 0x66, 0xb4, 0x17, 0xd6, 0x4f, 0xd9, 0x28, 0x30, 0x67, 0x18,
    0x2b, 0x64, 0x04, 0x72, 0x66, 0xb7, 0x73, 0x3e, 0x59, 0x8f, 0x11, 0xc0,
};
static const uint8_t ten_bits[] = {
    0x12, 0x00, 0x0a, 0x0d, 0x00, 0x00, 0x00, 0x02, 0xa5, 0xff, 0x3f, 0xfe, 0x14, 0x08, 0x08, 0x1a, 0x10, 0x32, 0xc9,
    0x01, 0x10, 0x01, 0xb2, 0x00, 0x49, 0x24, 0x92, 0x20, 0xf1, 0x5d, 0x4c, 0x28, 0x9a, 0xc1, 0x56, 0x91, 0x77, 0xee,
    0x7f, 0xbe, 0x9b, 0x8d, 0xd6, 0x77, 0x26, 0xd3, 0x74, 0xb5, 0x57, 0x92, 0x18, 0x7e, 0x00, 0x5f, 0x1b, 0xd2, 0x2b,
    0x6b, 0x4e, 0x0c, 0x96, 0xa1, 0x1f, 0x2f, 0x36, 0xe6, 0x89, 0x38, 0xca, 0x1c, 0xd4, 0xc9, 0x00, 0x71, 0x21, 0x82,
    0xdf, 0xb6, 0xc9, 0x2b, 0x63, 0xeb, 0x8f, 0x8b, 0xdb, 0x69, 0xc8, 0x4f, 0xe0, 0x4f, 0xfb, 0x31, 0xf2, 0xc3, 0xf6,
    0x4a, 0xd2, 0x8d, 0xef, 0xad, 0x8c, 0x8b, 0x0f, 0xbf, 0x0c, 0x13, 0xb4, 0xc3, 0x2c, 0x1c, 0x3a, 0x1f, 0xd1, 0x0c,
    0x87, 0x11, 0x85, 0x15, 0x61, 0x6e, 0x8b, 0x9a, 0x40, 0x8d, 0x85, 0x96, 0xcf, 0x24, 0xaa, 0xa0, 0x9b, 0x0e, 0xf2,
    0xd1, 0xc3, 0x4a, 0xe8, 0x6e, 0x6a, 0xb7, 0x8b, 0x3b, 0xfd, 0x78, 0x63, 0x83, 0x12, 0xb9, 0x08, 0x47, 0x2d, 0x58,
    0x8e, 0x6b, 0xdf, 0x8a, 0x1e, 0x3d, 0xc1, 0xe3, 0x94, 0x16, 0x3a, 0x71, 0xd6, 0x5a, 0xf2, 0xe8, 0x33, 0x44, 0xcc,
    0x69, 0x36, 0xee, 0x8d, 0xf6, 0x7b, 0xff, 0xce, 0xf1, 0x49, 0x04, 0x87, 0xa9, 0xa7, 0xa8, 0xb1, 0x84, 0x64, 0xb4,
    0x38, 0x96, 0xa4, 0x87, 0x05, 0xc3, 0x31, 0x13, 0x27, 0x8f, 0xdb, 0x3e, 0x9c, 0x3a, 0x09, 0x32, 0xa3, 0x7d, 0x49,
    0x1b, 0xd7, 0xf6, 0xcc, 0xef, 0x5d, 0x22, 0xec, 0xbf, 0x26, 0x9e, 0xc0,
};

/* ---- boxes ------------------------------------------------------------------- */

typedef struct { uint8_t b[16384]; size_t n; } Buffer;

static void
put(Buffer *o, const void *p, size_t n)
{
    if (o->n + n > sizeof o->b)
        abort();
    memcpy(o->b + o->n, p, n);
    o->n += n;
}

static void
num(Buffer *o, uint64_t v, int size)
{
    for (int i = size - 1; i >= 0; i--) {
        uint8_t c = (uint8_t)(v >> (8 * i));
        put(o, &c, 1);
    }
}

static size_t
open_box(Buffer *o, const char *type)
{
    size_t at = o->n;
    num(o, 0, 4);
    put(o, type, 4);
    return at;
}

static size_t
open_full(Buffer *o, const char *type, int version, int flags)
{
    size_t at = open_box(o, type);
    num(o, (uint64_t)version << 24 | (uint64_t)flags, 4);
    return at;
}

static void
close_box(Buffer *o, size_t at)
{
    uint32_t n = (uint32_t)(o->n - at);
    for (int i = 0; i < 4; i++)
        o->b[at + (size_t)i] = (uint8_t)(n >> (24 - 8 * i));
}

/* ---- properties, each a whole box -------------------------------------------------- */

typedef struct { uint8_t b[128]; size_t n; } Property;

static Property
finish(Buffer *o, size_t at)
{
    Property p = {.n = o->n};
    close_box(o, at);
    memcpy(p.b, o->b, o->n);
    return p;
}

static Property
size_of(int w, int h)
{
    Buffer o = {.n = 0};
    size_t at = open_full(&o, "ispe", 0, 0);
    num(&o, (uint64_t)w, 4), num(&o, (uint64_t)h, 4);
    return finish(&o, at);
}

static Property
nclx(int primaries, int transfer, int matrix, int full)
{
    Buffer o = {.n = 0};
    size_t at = open_box(&o, "colr");
    put(&o, "nclx", 4);
    num(&o, (uint64_t)primaries, 2), num(&o, (uint64_t)transfer, 2), num(&o, (uint64_t)matrix, 2), num(&o, full ? 128 : 0, 1);
    return finish(&o, at);
}

static Property
byte_box(const char *type, int v)
{
    Buffer o = {.n = 0};
    size_t at = open_box(&o, type);
    num(&o, (uint64_t)v, 1);
    return finish(&o, at);
}

/* av1C: flags are its third byte (0x40 ten bits, 0x10 monochrome, 0x0c 4:2:0) */
static Property
av1(int flags)
{
    Buffer o = {.n = 0};
    size_t at = open_box(&o, "av1C");
    num(&o, 0x81000000u | (unsigned)flags << 8, 4);
    return finish(&o, at);
}

static Property
hevc(void)
{
    static const uint8_t config[] = {1, 3, 0x70, 0, 0, 0, 0xb0, 0, 0, 0, 0, 0, 0x1e, 0xf0, 0, 0xfc, 0xfd, 0xf8, 0xf8, 0, 0, 0x0b, 0};
    Buffer o = {.n = 0};
    size_t at = open_box(&o, "hvcC");
    put(&o, config, sizeof config);
    return finish(&o, at);
}

static Property
crop(int w, int h, int x, int xd, int y, int yd)
{
    Buffer o = {.n = 0};
    size_t at = open_box(&o, "clap");
    int v[8] = {w, 1, h, 1, x, xd, y, yd};
    for (int i = 0; i < 8; i++)
        num(&o, (uint32_t)v[i], 4);
    return finish(&o, at);
}

static Property
auxiliary(const char *urn)
{
    Buffer o = {.n = 0};
    size_t at = open_full(&o, "auxC", 0, 0);
    put(&o, urn, strlen(urn) + 1);
    return finish(&o, at);
}

/* bits of each of n channels */
static Property
depth(int n, int bits)
{
    Buffer o = {.n = 0};
    size_t at = open_full(&o, "pixi", 0, 0);
    num(&o, (uint64_t)n, 1);
    for (int i = 0; i < n; i++)
        num(&o, (uint64_t)bits, 1);
    return finish(&o, at);
}

#define ALPHA auxiliary("urn:mpeg:mpegB:cicp:systems:auxiliary:alpha")
#define SRGB nclx(1, 13, 6, 1)

/* ---- files --------------------------------------------------------------------------- */

typedef struct {
    int id, hidden;
    char type[5];
    const void *data;
    size_t n;
    Property props[8];
    int count;
} Item;

typedef struct { char type[5]; int from, count, to[4]; } Reference;

typedef struct {
    const char *brand, *compatible;  /* the second in fours */
    int primary;
    Item items[8];
    int n_items;
    Reference refs[4];
    int n_refs;
} File;

static Item *
add(File *f, const char *type, const void *data, size_t n, int hidden)
{
    Item *it = &f->items[f->n_items++];
    memset(it, 0, sizeof *it);
    it->id = f->n_items;
    it->hidden = hidden;
    memcpy(it->type, type, 4);
    it->data = data, it->n = n;
    return it;
}

static void
with(Item *it, Property p)
{
    it->props[it->count++] = p;
}

static Item *
add_colour(File *f, Property colr, int hidden)
{
    Item *it = add(f, "av01", colour, sizeof colour, hidden);
    with(it, colr);
    with(it, size_of(48, 32));
    with(it, av1(0x0c));
    return it;
}

static Item *
add_alpha(File *f, Property what)
{
    Item *it = add(f, "av01", alpha, sizeof alpha, 1);
    with(it, size_of(48, 32));
    with(it, av1(0x1c));
    with(it, what);
    return it;
}

static void
refer(File *f, const char *type, int from, int count, int a, int b, int c, int d)
{
    Reference *r = &f->refs[f->n_refs++];
    memcpy(r->type, type, 5);
    r->from = from, r->count = count;
    r->to[0] = a, r->to[1] = b, r->to[2] = c, r->to[3] = d;
}

static void
write_meta(const File *f, Buffer *o, size_t data_at)
{
    size_t meta = open_full(o, "meta", 0, 0);
    size_t at = open_full(o, "hdlr", 0, 0);
    num(o, 0, 4), put(o, "pict", 4), num(o, 0, 8), num(o, 0, 5);
    close_box(o, at);
    at = open_full(o, "pitm", 0, 0);
    num(o, (uint64_t)f->primary, 2);
    close_box(o, at);
    at = open_full(o, "iloc", 1, 0);
    num(o, 0x4400, 2), num(o, (uint64_t)f->n_items, 2);
    for (int i = 0; i < f->n_items; i++) {
        num(o, (uint64_t)f->items[i].id, 2), num(o, 0, 4), num(o, 1, 2);
        num(o, data_at, 4), num(o, f->items[i].n, 4);
        data_at += f->items[i].n;
    }
    close_box(o, at);
    at = open_full(o, "iinf", 0, 0);
    num(o, (uint64_t)f->n_items, 2);
    for (int i = 0; i < f->n_items; i++) {
        size_t e = open_full(o, "infe", 2, f->items[i].hidden);
        num(o, (uint64_t)f->items[i].id, 2), num(o, 0, 2), put(o, f->items[i].type, 4), num(o, 0, 1);
        if (!strcmp(f->items[i].type, "mime"))
            put(o, "application/rdf+xml", 20);
        close_box(o, e);
    }
    close_box(o, at);
    if (f->n_refs) {
        at = open_full(o, "iref", 0, 0);
        for (int i = 0; i < f->n_refs; i++) {
            size_t r = open_box(o, f->refs[i].type);
            num(o, (uint64_t)f->refs[i].from, 2), num(o, (uint64_t)f->refs[i].count, 2);
            for (int k = 0; k < f->refs[i].count; k++)
                num(o, (uint64_t)f->refs[i].to[k], 2);
            close_box(o, r);
        }
        close_box(o, at);
    }
    at = open_box(o, "iprp");
    size_t ipco = open_box(o, "ipco");
    for (int i = 0; i < f->n_items; i++)
        for (int k = 0; k < f->items[i].count; k++)
            put(o, f->items[i].props[k].b, f->items[i].props[k].n);
    close_box(o, ipco);
    size_t ipma = open_full(o, "ipma", 0, 0);
    num(o, (uint64_t)f->n_items, 4);
    for (int i = 0, next = 1; i < f->n_items; i++) {
        num(o, (uint64_t)f->items[i].id, 2), num(o, (uint64_t)f->items[i].count, 1);
        for (int k = 0; k < f->items[i].count; k++)
            num(o, (uint64_t)next++, 1);
    }
    close_box(o, ipma);
    close_box(o, at);
    close_box(o, meta);
}

static void
write_brands(Buffer *o, const char *brand, const char *compatible)
{
    size_t at = open_box(o, "ftyp");
    put(o, brand, 4), num(o, 0, 4), put(o, compatible, strlen(compatible));
    close_box(o, at);
}

static CFDataRef
write_file_data(const File *f)
{
    static Buffer o;
    size_t at = 0;
    for (int pass = 0; pass < 2; pass++) {  /* the second knows where the data goes */
        o.n = 0;
        write_brands(&o, f->brand, f->compatible);
        write_meta(f, &o, at);
        at = o.n + 8;
    }
    size_t data = open_box(&o, "mdat");
    for (int i = 0; i < f->n_items; i++)
        put(&o, f->items[i].data, f->items[i].n);
    close_box(&o, data);
    return CFDataCreate(NULL, o.b, (CFIndex)o.n);
}

/* A sequence of `frames` pictures, all of them key frames, lasting 60 ms, 150 ms, 150 ms... */
static CFDataRef
write_sequence(const char *brand, const char *codec, Property config, int frames, int edits)
{
    static Buffer o;
    size_t data_at = 0;
    for (int pass = 0; pass < 2; pass++) {
        o.n = 0;
        write_brands(&o, brand, !strcmp(brand, "avis") ? "avisavifmsf1mif1miaf" : "msf1hevcmif1heicmiaf");
        File f = {.primary = 1};
        Item *it = add(&f, codec, colour, sizeof colour, 0);
        with(it, SRGB), with(it, size_of(48, 32)), with(it, config);
        write_meta(&f, &o, data_at);
        size_t moov = open_box(&o, "moov"), at = open_full(&o, "mvhd", 0, 0);
        num(&o, 0, 8), num(&o, 1000, 4), num(&o, 60 + 150 * (uint64_t)(frames - 1), 4);
        num(&o, 0x10000, 4), num(&o, 0x100, 2), num(&o, 0, 10);
        static const uint32_t unit[9] = {0x10000, 0, 0, 0, 0x10000, 0, 0, 0, 0x40000000};
        for (int i = 0; i < 9; i++)
            num(&o, unit[i], 4);
        num(&o, 0, 8), num(&o, 0, 8), num(&o, 0, 8), num(&o, 2, 4);
        close_box(&o, at);
        size_t trak = open_box(&o, "trak");
        at = open_full(&o, "tkhd", 0, 7);
        num(&o, 0, 8), num(&o, 1, 4), num(&o, 0, 4), num(&o, 60 + 150 * (uint64_t)(frames - 1), 4);
        num(&o, 0, 8), num(&o, 0, 8);
        for (int i = 0; i < 9; i++)
            num(&o, unit[i], 4);
        num(&o, 48 << 16, 4), num(&o, 32 << 16, 4);
        close_box(&o, at);
        if (edits) {
            size_t edts = open_box(&o, "edts");
            at = open_full(&o, "elst", 0, 0);
            num(&o, 1, 4), num(&o, 60 + 150 * (uint64_t)(frames - 1), 4), num(&o, 0, 4), num(&o, 0x10000, 4);
            close_box(&o, at);
            close_box(&o, edts);
        }
        size_t mdia = open_box(&o, "mdia");
        at = open_full(&o, "mdhd", 0, 0);
        num(&o, 0, 8), num(&o, 1000, 4), num(&o, 60 + 150 * (uint64_t)(frames - 1), 4), num(&o, 0x55c40000, 4);
        close_box(&o, at);
        at = open_full(&o, "hdlr", 0, 0);
        num(&o, 0, 4), put(&o, "pict", 4), num(&o, 0, 8), num(&o, 0, 5);
        close_box(&o, at);
        size_t minf = open_box(&o, "minf");
        at = open_full(&o, "vmhd", 0, 1);
        num(&o, 0, 8);
        close_box(&o, at);
        size_t dinf = open_box(&o, "dinf"), dref = open_full(&o, "dref", 0, 0);
        num(&o, 1, 4);
        at = open_full(&o, "url ", 0, 1);
        close_box(&o, at);
        close_box(&o, dref);
        close_box(&o, dinf);
        size_t stbl = open_box(&o, "stbl"), stsd = open_full(&o, "stsd", 0, 0);
        num(&o, 1, 4);
        size_t entry = open_box(&o, codec);
        num(&o, 0, 6), num(&o, 1, 2), num(&o, 0, 8), num(&o, 0, 8), num(&o, 48, 2), num(&o, 32, 2);
        num(&o, 0x480000, 4), num(&o, 0x480000, 4), num(&o, 0, 4), num(&o, 1, 2);
        for (int i = 0; i < 4; i++)
            num(&o, 0, 8);
        num(&o, 0x18, 2), num(&o, 0xffff, 2);
        put(&o, config.b, config.n);
        Property c = SRGB;
        put(&o, c.b, c.n);
        close_box(&o, entry);
        close_box(&o, stsd);
        at = open_full(&o, "stts", 0, 0);
        num(&o, 2, 4), num(&o, 1, 4), num(&o, 60, 4), num(&o, (uint64_t)(frames - 1), 4), num(&o, 150, 4);
        close_box(&o, at);
        at = open_full(&o, "stsc", 0, 0);
        num(&o, 1, 4), num(&o, 1, 4), num(&o, (uint64_t)frames, 4), num(&o, 1, 4);
        close_box(&o, at);
        at = open_full(&o, "stsz", 0, 0);
        num(&o, sizeof colour, 4), num(&o, (uint64_t)frames, 4);
        close_box(&o, at);
        at = open_full(&o, "stco", 0, 0);
        num(&o, 1, 4), num(&o, data_at, 4);
        close_box(&o, at);
        close_box(&o, stbl);
        close_box(&o, minf);
        close_box(&o, mdia);
        close_box(&o, trak);
        close_box(&o, moov);
        data_at = o.n + 8;
    }
    size_t at = open_box(&o, "mdat");
    for (int i = 0; i < frames; i++)
        put(&o, colour, sizeof colour);
    close_box(&o, at);
    return CFDataCreate(NULL, o.b, (CFIndex)o.n);
}

/* ---- the cases -------------------------------------------------------------------------- */

static const char *const cases[] = {
    "plain", "no-colour", "p3", "bt709", "bt709-limited", "bt601-limited", "bt2020", "pq", "hlg", "linear", "ntsc",
    "pal", "cinema", "gamma", "identity", "ten-bits", "ten-bits-pq", "ten-bits-alpha", "monochrome",
    "rotated-90", "rotated-180", "rotated-270", "mirrored-0", "mirrored-1", "rotated-mirrored", "mirrored-rotated",
    "cropped", "cropped-odd", "cropped-rotated", "alpha", "alpha-hevc", "alpha-rotated", "depth", "gain-map",
    "premultiplied", "grid", "grid-rotated", "grid-one-short", "grid-too-big", "grid-other-size", "derived",
    "two-images", "thumbnail", "hidden-thumbnail", "exif", "exif-header", "exif-unreferenced", "xmp",
    "brand-mif1", "brand-heic", "brand-mif1-heic", "brand-heix", "brand-msf1", "brand-isom", "brand-none",
    "no-size", "wrong-size", "no-config", "no-config-but-depth", "no-config-p3", "no-primary", "hidden", "unknown-codec", "garbage", "nothing",
    "heic", "heic-no-config", "heic-two", "sequence", "sequence-edited", "heic-sequence",
};
enum { kCases = sizeof cases / sizeof cases[0] };

static CFDataRef
make(const char *name)
{
#define IS(s) (!strcmp(name, s))
    static const uint8_t garbage[] = {0x12, 0, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55, 0x55};
    static const uint8_t exif[] = {0, 0, 0, 0, 'M', 'M', 0, 42, 0, 0, 0, 8, 0, 2, 1, 15, 0, 2, 0, 0, 0, 3, 'm', 'e', 0, 0,
                                   1, 18, 0, 3, 0, 0, 0, 1, 0, 8, 0, 0, 0, 0, 0, 0};
    static uint8_t exif6[sizeof exif + 6] = {0, 0, 0, 6, 'E', 'x', 'i', 'f', 0, 0};
    memcpy(exif6 + 10, exif + 4, sizeof exif - 4);
    static const char xmp[] =
        "<x:xmpmeta xmlns:x=\"adobe:ns:meta/\"><rdf:RDF xmlns:rdf=\"http://www.w3.org/1999/02/22-rdf-syntax-ns#\">"
        "<rdf:Description xmlns:xmp=\"http://ns.adobe.com/xap/1.0/\" xmp:CreatorTool=\"tool\"/></rdf:RDF></x:xmpmeta>";
    static uint8_t grid[8] = {0, 0, 1, 1, 0, 80, 0, 60};

    if (IS("sequence") || IS("sequence-edited"))
        return write_sequence("avis", "av01", av1(0x0c), 3, IS("sequence-edited"));
    if (IS("heic-sequence"))
        return write_sequence("msf1", "hvc1", hevc(), 3, 1);

    static File f;
    memset(&f, 0, sizeof f);
    f.brand = "avif", f.compatible = "avifmif1miaf", f.primary = 1;
    Item *it;
    if (!strncmp(name, "ten-bits", 8)) {
        it = add(&f, "av01", ten_bits, sizeof ten_bits, 0);
        with(it, IS("ten-bits-pq") ? nclx(9, 16, 9, 1) : SRGB), with(it, size_of(48, 32)), with(it, av1(0x4c));
        if (IS("ten-bits-alpha"))
            add_alpha(&f, ALPHA), refer(&f, "auxl", 2, 1, 1, 0, 0, 0);
    } else if (IS("monochrome")) {
        it = add(&f, "av01", alpha, sizeof alpha, 0);
        with(it, SRGB), with(it, size_of(48, 32)), with(it, av1(0x1c));
    } else if (!strncmp(name, "grid", 4)) {
        for (int i = 0; i < 4; i++)
            add_colour(&f, SRGB, 1);
        grid[5] = IS("grid-too-big") ? 120 : 80;
        it = add(&f, "grid", grid, sizeof grid, 0);
        with(it, SRGB), with(it, size_of(IS("grid-other-size") ? 70 : grid[5], 60));
        if (IS("grid-rotated"))
            with(it, byte_box("irot", 3));
        refer(&f, "dimg", 5, IS("grid-one-short") ? 3 : 4, 1, 2, 3, 4);
        f.primary = 5;
    } else if (IS("derived")) {
        add_colour(&f, SRGB, 1);
        static const uint8_t none[1] = {0};
        it = add(&f, "iden", none, 0, 0);
        with(it, SRGB), with(it, size_of(48, 32)), with(it, byte_box("irot", 1));
        refer(&f, "dimg", 2, 1, 1, 0, 0, 0);
        f.primary = 2;
    } else if (IS("no-size") || IS("wrong-size") || !strncmp(name, "no-config", 9)) {
        it = add(&f, "av01", colour, sizeof colour, 0);
        with(it, IS("no-config-p3") ? nclx(12, 13, 6, 1) : SRGB);
        if (!IS("no-size"))
            with(it, IS("wrong-size") ? size_of(40, 30) : size_of(48, 32));
        if (strncmp(name, "no-config", 9))
            with(it, av1(0x0c));
        if (IS("no-config-but-depth") || IS("no-config-p3"))
            with(it, depth(3, 8));
    } else if (IS("unknown-codec") || IS("garbage") || IS("nothing") || !strncmp(name, "heic", 4)) {
        bool heic = !strncmp(name, "heic", 4);
        if (heic)
            f.brand = "heic", f.compatible = "heicmif1miaf";
        for (int i = 0; i < (IS("heic-two") ? 2 : 1); i++) {
            it = add(&f, heic ? "hvc1" : IS("unknown-codec") ? "xx01" : "av01", garbage, IS("nothing") ? 0 : sizeof garbage, 0);
            with(it, i ? nclx(12, 13, 6, 1) : SRGB), with(it, size_of(48, 32));
            if (heic && !IS("heic-no-config"))
                with(it, hevc());
            else if (!heic)
                with(it, av1(0x0c));
            if (heic)
                with(it, depth(3, 8));
            if (i)
                with(it, byte_box("irot", 3));
        }
        if (IS("heic-two"))
            f.primary = 2;
    } else {
        Property c = IS("p3") ? nclx(12, 13, 6, 1) : IS("bt709") ? nclx(1, 13, 1, 1) : IS("bt709-limited") ? nclx(1, 1, 1, 0)
                     : IS("bt601-limited") ? nclx(1, 13, 6, 0) : IS("bt2020") ? nclx(9, 13, 9, 1) : IS("pq") ? nclx(9, 16, 9, 1)
                     : IS("hlg") ? nclx(9, 18, 9, 1) : IS("linear") ? nclx(1, 8, 6, 1) : IS("ntsc") ? nclx(6, 6, 6, 1)
                     : IS("pal") ? nclx(5, 1, 5, 1) : IS("cinema") ? nclx(11, 17, 6, 1) : IS("gamma") ? nclx(22, 4, 1, 1)
                     : IS("identity") ? nclx(1, 13, 0, 1) : IS("no-colour") ? size_of(48, 32) : SRGB;
        it = add_colour(&f, c, IS("hidden"));
        if (!strncmp(name, "cropped", 7))
            with(it, IS("cropped") ? crop(30, 20, 0, 1, 0, 1) : IS("cropped-odd") ? crop(47, 31, -1, 2, -1, 2) : crop(24, 16, -10, 1, 5, 1));
        if (!strncmp(name, "rotated-", 8))
            with(it, byte_box("irot", IS("rotated-180") ? 2 : IS("rotated-270") ? 3 : 1));
        if (IS("cropped-rotated") || IS("alpha-rotated"))
            with(it, byte_box("irot", 1));
        if (!strncmp(name, "mirrored-", 9) || IS("rotated-mirrored"))
            with(it, byte_box("imir", IS("mirrored-1")));
        if (IS("mirrored-rotated"))
            with(it, byte_box("irot", 1));
        if (!strncmp(name, "alpha", 5) || IS("premultiplied") || IS("depth") || IS("gain-map")) {
            Item *a = add_alpha(&f, IS("alpha-hevc") ? auxiliary("urn:mpeg:hevc:2015:auxid:1")
                                    : IS("depth") ? auxiliary("urn:mpeg:mpegB:cicp:systems:auxiliary:depth")
                                    : IS("gain-map") ? auxiliary("urn:com:apple:photo:2020:aux:hdrgainmap") : ALPHA);
            if (IS("alpha-rotated"))
                with(a, byte_box("irot", 1));
            refer(&f, "auxl", 2, 1, 1, 0, 0, 0);
            if (IS("premultiplied"))
                refer(&f, "prem", 1, 1, 2, 0, 0, 0);
        }
        if (IS("two-images")) {
            it = add_colour(&f, nclx(12, 13, 6, 1), 0);
            with(it, byte_box("irot", 2));
            f.primary = 2;
        }
        if (IS("thumbnail") || IS("hidden-thumbnail")) {
            it = add_colour(&f, SRGB, IS("hidden-thumbnail"));
            with(it, crop(24, 16, 0, 1, 0, 1));
            refer(&f, "thmb", 2, 1, 1, 0, 0, 0);
        }
        if (!strncmp(name, "exif", 4)) {
            if (IS("exif-header"))
                add(&f, "Exif", exif6, sizeof exif6, 1);
            else
                add(&f, "Exif", exif, sizeof exif, 1);
            if (!IS("exif-unreferenced"))
                refer(&f, "cdsc", 2, 1, 1, 0, 0, 0);
        }
        if (IS("xmp"))
            add(&f, "mime", xmp, sizeof xmp - 1, 1), refer(&f, "cdsc", 2, 1, 1, 0, 0, 0);
        if (IS("no-primary"))
            f.primary = 9;
        if (IS("brand-mif1"))
            f.brand = "mif1";
        else if (IS("brand-heic"))
            f.brand = "heic", f.compatible = "mif1heic";
        else if (IS("brand-mif1-heic"))
            f.brand = "mif1", f.compatible = "mif1heic";
        else if (IS("brand-heix"))
            f.brand = "heix", f.compatible = "heixmif1";
        else if (IS("brand-msf1"))
            f.brand = "msf1", f.compatible = "mif1msf1";
        else if (IS("brand-isom"))
            f.brand = "isom", f.compatible = "avifmif1";
        else if (IS("brand-none"))
            f.compatible = "";
    }
    return write_file_data(&f);
}

/* ---- reading ------------------------------------------------------------------------------ */

/* The image's data as the CGImage has it, or NULL. */
static CFDataRef
pixels(CGImageSourceRef s, size_t i)
{
    CGImageRef im = CGImageSourceCreateImageAtIndex(s, i, NULL);
    CFDataRef d = im ? CGDataProviderCopyData(CGImageGetDataProvider(im)) : NULL;
    CGImageRelease(im);
    return d;
}

static void
print_image(const char *what, CGImageRef im)
{
    printf("  %s: ", what);
    if (!im) {
        printf("none\n");
        return;
    }
    CFStringRef name = CGColorSpaceCopyName(CGImageGetColorSpace(im));
    CFDataRef d = CGDataProviderCopyData(CGImageGetDataProvider(im));
    printf("%zux%zu %zu/%zu row %zu info %x intent %d %s ", CGImageGetWidth(im), CGImageGetHeight(im), CGImageGetBitsPerComponent(im),
           CGImageGetBitsPerPixel(im), CGImageGetBytesPerRow(im), CGImageGetBitmapInfo(im), CGImageGetRenderingIntent(im),
           d ? "with data" : "without data");
    print_value(name);
    printf("\n");
    if (name)
        CFRelease(name);
    if (d)
        CFRelease(d);
}

static void
thumbnail(CGImageSourceRef s, size_t i, const char *what, CFDictionaryRef options)
{
    CGImageRef im = CGImageSourceCreateThumbnailAtIndex(s, i, options);
    print_image(what, im);
    CGImageRelease(im);
}

static int
in_order(const void *a, const void *b)
{
    return strcmp(*(char *const *)a, *(char *const *)b);
}

/* Prefixed names and values of the tags, sorted: their order is not the same from file to file. */
static void
print_tags(CGImageMetadataRef m)
{
    char *lines[64], **line = lines;
    __block size_t n = 0;
    if (m)
        CGImageMetadataEnumerateTagsUsingBlock(m, NULL, NULL, ^bool(CFStringRef path, CGImageMetadataTagRef tag) {
            CFTypeRef v = CGImageMetadataTagCopyValue(tag);
            CFStringRef text = CFStringCreateWithFormat(NULL, NULL, CFSTR("%@=%@"), path, v);
            char b[256];
            CFStringGetCString(text, b, sizeof b, kCFStringEncodingUTF8);
            CFRelease(text);
            CFRelease(v);
            if (n < 64)
                line[n++] = strdup(b);
            return true;
        });
    qsort(lines, n, sizeof *lines, in_order);
    printf("  tags:");
    for (size_t i = 0; i < n; i++)
        printf(" %s", lines[i]);
    printf("\n");
}

/* As macOS reads the same file: are the pixels at `path` within one level of these? */
static void
compare(const char *name, const char *path)
{
    CGImageSourceRef s = CGImageSourceCreateWithData(make(name), NULL);
    CFDataRef theirs = read_file(path);
    const uint8_t *p = CFDataGetBytePtr(theirs);
    size_t left = (size_t)CFDataGetLength(theirs);
    for (size_t i = 0; i < CGImageSourceGetCount(s); i++) {
        CFDataRef d = pixels(s, i);
        if (!d)
            continue;
        CGImageRef im = CGImageSourceCreateImageAtIndex(s, i, NULL);
        size_t n = (size_t)CFDataGetLength(d), bpc = CGImageGetBitsPerComponent(im);
        const uint8_t *q = CFDataGetBytePtr(d);
        long worst = n > left ? -1 : 0;
        for (size_t k = 0; worst >= 0 && k + 4 <= n; k += bpc == 16 ? 2 : bpc == 10 ? 4 : 1) {
            uint32_t a = 0, b = 0;
            memcpy(&a, p + k, bpc == 16 ? 2 : bpc == 10 ? 4 : 1);
            memcpy(&b, q + k, bpc == 16 ? 2 : bpc == 10 ? 4 : 1);
            for (int c = 0; c < (bpc == 10 ? 4 : 1); c++) {
                long x = bpc == 10 ? (long)(a >> (10 * c) & 1023) : (long)a, y = bpc == 10 ? (long)(b >> (10 * c) & 1023) : (long)b;
                long off = labs(x - y) / (bpc == 16 ? 256 : 1);
                worst = off > worst ? off : worst;
            }
        }
        if (worst < 0 || worst > 1)
            printf("  image %zu: pixels off macOS's by %ld\n", i, worst);
        else
            printf("  image %zu: pixels as macOS's\n", i);
        p += n < left ? n : left;
        left -= n < left ? n : left;
        CGImageRelease(im);
        CFRelease(d);
    }
}

static void
read_case(const char *name)
{
    printf("%s\n", name);
    CGImageSourceRef s = CGImageSourceCreateWithData(make(name), NULL);
    size_t n = CGImageSourceGetCount(s);
    printf("  type ");
    print_value(CGImageSourceGetType(s));
    printf(" count %zu primary %zu status %d\n  file: ", n, CGImageSourceGetPrimaryImageIndex(s), CGImageSourceGetStatus(s));
    CFDictionaryRef d = CGImageSourceCopyProperties(s, NULL);
    print_value(d);
    printf("\n");
    CFMutableDataRef all = CFDataCreateMutable(NULL, 0);
    bool heic = CFStringHasPrefix(CGImageSourceGetType(s), CFSTR("public.hei"));
    for (size_t i = 0; i < n; i++) {
        printf("  image %zu: status %d ", i, CGImageSourceGetStatusAtIndex(s, i));
        print_value(CGImageSourceCopyPropertiesAtIndex(s, i, NULL));
        printf("\n");
        print_tags(CGImageSourceCopyMetadataAtIndex(s, i, NULL));
        print_image("image", CGImageSourceCreateImageAtIndex(s, i, NULL));
        CFDataRef px = pixels(s, i);
        if (px)
            CFDataAppendBytes(all, CFDataGetBytePtr(px), CFDataGetLength(px));
        thumbnail(s, i, "thumbnail", NULL);
        thumbnail(s, i, "at most 20", dict(kCGImageSourceThumbnailMaxPixelSize, whole(20), NULL));
        thumbnail(s, i, "at most 25", dict(kCGImageSourceThumbnailMaxPixelSize, whole(25), NULL));
        /* (what macOS makes of a sequence it can't read, turned, is not worth copying) */
        if (px || !heic)
            thumbnail(s, i, "from the image, upright",
                      dict(kCGImageSourceCreateThumbnailFromImageAlways, kCFBooleanTrue, kCGImageSourceCreateThumbnailWithTransform,
                           kCFBooleanTrue, kCGImageSourceThumbnailMaxPixelSize, whole(20), NULL));
    }
    if (CFDataGetLength(all)) {
        char path[] = "/tmp/finch-heif-XXXXXX";
        int fd = mkstemp(path);
        close(fd);
        write_file(path, all);
        run_macos("compare", name, path);
        unlink(path);
    }
}

/* Every length of a file, whole and arriving bit by bit: a line where anything changes. */
static void
cut(const char *name)
{
    CFDataRef file = make(name);
    for (int arriving = 0; arriving < 2; arriving++) {
        char last[256] = "";
        for (CFIndex k = 0; k <= CFDataGetLength(file); k++) {
            CFDataRef d = CFDataCreate(NULL, CFDataGetBytePtr(file), k);
            CGImageSourceRef s = arriving ? CGImageSourceCreateIncremental(NULL) : CGImageSourceCreateWithData(d, NULL);
            if (arriving)
                CGImageSourceUpdateData(s, d, k == CFDataGetLength(file));
            CFDictionaryRef all = CGImageSourceCopyProperties(s, NULL), one = CGImageSourceCopyPropertiesAtIndex(s, 0, NULL);
            CGImageRef im = CGImageSourceCreateImageAtIndex(s, 0, NULL);
            CFDataRef px = pixels(s, 0);
            char now[256];
            snprintf(now, sizeof now, "%s count %zu status %d, %d properties %ld, %ld image %d data %d",
                     CGImageSourceGetType(s) ? "known" : "unknown", CGImageSourceGetCount(s), CGImageSourceGetStatus(s),
                     CGImageSourceGetStatusAtIndex(s, 0), all ? (long)CFDictionaryGetCount(all) : -1,
                     one ? (long)CFDictionaryGetCount(one) : -1, im != NULL, px != NULL);
            if (strcmp(now, last))
                printf("%s %s, %ld bytes: %s\n", name, arriving ? "arriving" : "cut", (long)k, now);
            strcpy(last, now);
            CGImageRelease(im);
            CFTypeRef gone[] = {d, s, all, one, px};
            for (int i = 0; i < 5; i++)
                if (gone[i])
                    CFRelease(gone[i]);
        }
    }
}

/* An image nobody can decode draws nothing, and can't be written. */
static void
use_missing(void)
{
    CGImageSourceRef s = CGImageSourceCreateWithData(make("heic"), NULL);
    CGImageRef im = CGImageSourceCreateImageAtIndex(s, 0, NULL);
    unsigned char px[4] = {0};
    CGContextRef c = CGBitmapContextCreate(px, 1, 1, 8, 4, CGColorSpaceCreateWithName(kCGColorSpaceSRGB), kCGImageAlphaPremultipliedLast);
    CGContextSetRGBFillColor(c, 1, 0, 0, 1);
    CGContextFillRect(c, CGRectMake(0, 0, 1, 1));
    CGContextDrawImage(c, CGRectMake(0, 0, 1, 1), im);
    printf("drawn over red: %d %d %d %d\n", px[0], px[1], px[2], px[3]);
    CFMutableDataRef d = CFDataCreateMutable(NULL, 0);
    CGImageDestinationRef x = CGImageDestinationCreateWithData(d, CFSTR("public.png"), 1, NULL);
    CGImageDestinationAddImage(x, im, NULL);
    printf("written: %d\n", CGImageDestinationFinalize(x));
}

int
main(int argc, char **argv)
{
    if (argc == 4 && !strcmp(argv[1], "compare")) {
        compare(argv[2], argv[3]);
        return 0;
    }
    if (argc == 3 && !strcmp(argv[1], "write")) {  /* the files, to look at: write directory */
        for (int i = 0; i < kCases; i++) {
            char path[1024];
            snprintf(path, sizeof path, "%s/%s.heif", argv[2], cases[i]);
            write_file(path, make(cases[i]));
        }
        return 0;
    }
    print_loaded();
    for (int i = 0; i < kCases; i++)
        read_case(cases[i]);
    cut("plain");
    cut("heic");
    cut("grid");
    use_missing();
    return 0;
}
