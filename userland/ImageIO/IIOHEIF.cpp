/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * HEIF: the ISO base media file format (ISO/IEC 14496-12) as it holds still
 * images (ISO/IEC 23008-12) and image sequences, with AV1 (AVIF) or HEVC
 * (HEIC) inside. The container is read here: items and their properties,
 * grids, auxiliary images, thumbnails, EXIF and XMP, and a sequence's track.
 * AV1 is decoded by dav1d. HEVC is decoded by a module a system may not have
 * (userland/HEVC); without it such an image has its properties and size but no
 * pixels, which is what macOS makes of a HEIF file it can't decode.
 *
 * Every length and offset comes from the file; Bytes checks them all.
 */
#include "IIOMetadata.h"
#include "FinchHEVCClient.h"
#include <dav1d/dav1d.h>
#include <errno.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>
#include <unistd.h>

namespace {

constexpr size_t kMaxPixels = 1u << 28;

constexpr uint32_t
fourcc(const char (&s)[5])
{
    return (uint32_t)(uint8_t)s[0] << 24 | (uint32_t)(uint8_t)s[1] << 16 | (uint32_t)(uint8_t)s[2] << 8 | (uint8_t)s[3];
}

/* ---- reading ----------------------------------------------------------------- */

/* A run of bytes read in order; a read past its end fails, and gives 0 from then on. */
struct Bytes {
    const uint8_t *p = NULL;
    size_t n = 0, o = 0;
    bool ok = true;

    size_t left() const { return ok ? n - o : 0; }
    uint64_t be(size_t size)
    {
        if (size > 8 || size > left()) {
            ok = false;
            return 0;
        }
        uint64_t v = 0;
        for (size_t i = 0; i < size; i++)
            v = v << 8 | p[o++];
        return v;
    }
    uint8_t u8() { return (uint8_t)be(1); }
    uint16_t u16() { return (uint16_t)be(2); }
    uint32_t u32() { return (uint32_t)be(4); }
    void skip(size_t size)
    {
        if (size > left())
            ok = false;
        else
            o += size;
    }
    /* The next `size` bytes, passed over here. */
    Bytes take(size_t size)
    {
        Bytes b;
        if (size > left()) {
            ok = b.ok = false;
            return b;
        }
        b.p = p + o, b.n = size;
        o += size;
        return b;
    }
    Bytes rest() { return take(left()); }
    std::string text()
    {
        std::string s;
        while (left() && p[o])
            s.push_back((char)p[o++]);
        if (left())
            o++;
        return s;
    }
};

struct Box {
    uint32_t type = 0;
    Bytes body;
    /* A full box's version and flags. */
    uint8_t version = 0;
    uint32_t flags = 0;
    void full()
    {
        uint32_t v = body.u32();
        version = (uint8_t)(v >> 24), flags = v & 0xffffff;
    }
};

/* The next box; false at the end, or at one that does not fit. */
bool
next_box(Bytes &in, Box &out)
{
    if (in.left() < 8)
        return false;
    uint64_t size = in.u32(), header = 8;
    out = Box();
    out.type = in.u32();
    if (size == 1)
        size = in.be(8), header = 16;
    else if (size == 0)
        size = header + in.left();
    if (!in.ok || size < header || size - header > in.left()) {
        in.ok = false;
        return false;
    }
    out.body = in.take((size_t)(size - header));
    return true;
}

/* The first box of this type; false when there is none. */
bool
find_box(Bytes in, uint32_t type, Box &out)
{
    while (next_box(in, out))
        if (out.type == type)
            return true;
    return false;
}

/* ---- images as the file describes them -------------------------------------------- */

struct Colour {
    bool nclx = false, full = true;
    int primaries = 2, transfer = 2, matrix = 2;
    const uint8_t *icc = NULL;
    size_t icc_size = 0;
};

/* A colr box's contents: an ICC profile and nclx values may both be given. */
void
read_colr(Bytes b, Colour &c)
{
    uint32_t kind = b.u32();
    if (kind == fourcc("nclx")) {
        int p = b.u16(), t = b.u16(), m = b.u16(), range = b.u8();
        if (b.ok)
            c.nclx = true, c.primaries = p, c.transfer = t, c.matrix = m, c.full = range & 0x80;
    } else if ((kind == fourcc("prof") || kind == fourcc("rICC")) && b.ok) {
        c.icc = b.p + b.o, c.icc_size = b.left();
    }
}

enum Coding { kNone, kAV1, kHEVC };

struct Codec {
    Coding coding = kNone;
    int depth = 8;
    int sx = 1, sy = 1;  /* chroma subsampling, as shifts */
    bool mono = false;
    Bytes config;        /* HEVC: the whole record; AV1: the sequence header, when the box holds it */
    bool present = false;
    bool broken = false;  /* there is a box, but it does not say enough */
};

void
read_av1C(Bytes b, Codec &c)
{
    c.broken = true;
    b.skip(2);
    uint8_t v = b.u8();
    b.skip(1);
    if (!b.ok)
        return;
    c.present = true, c.broken = false;
    c.depth = v & 0x40 ? (v & 0x20 ? 12 : 10) : 8;
    c.mono = v & 0x10;
    c.sx = v >> 3 & 1, c.sy = v >> 2 & 1;
    c.config = b.rest();
}

/* Of use only with all three kinds of parameter set. */
void
read_hvcC(Bytes b, Codec &c)
{
    c.broken = true;
    c.config = b;
    b.skip(16);
    int chroma = b.u8() & 3, luma = b.u8() & 7, sets = 0;
    b.skip(4);
    for (int arrays = b.u8(); b.ok && arrays > 0; arrays--) {
        int type = b.u8() & 63;
        for (int n = b.u16(); b.ok && n > 0; n--) {
            b.skip(b.u16());
            if (b.ok && type >= 32 && type <= 34)
                sets |= 1 << (type - 32);
        }
    }
    if (!b.ok || sets != 7)
        return;
    c.present = true, c.broken = false;
    c.depth = 8 + luma;
    c.mono = chroma == 0;
    c.sx = chroma == 1 || chroma == 2, c.sy = chroma == 1;
}

/* EXIF orientations as 2x2 matrices from the upright image to the stored one: compose transforms. */
struct Turn {
    int a = 1, b = 0, c = 0, d = 1;
    void then(int na, int nb, int nc, int nd)
    {
        *this = {na * a + nb * c, na * b + nb * d, nc * a + nd * c, nc * b + nd * d};
    }
    int orientation() const
    {
        static const int8_t table[8][4] = {{1, 0, 0, 1}, {-1, 0, 0, 1}, {-1, 0, 0, -1}, {1, 0, 0, -1},
                                           {0, 1, 1, 0}, {0, -1, 1, 0}, {0, -1, -1, 0}, {0, 1, -1, 0}};
        for (int i = 0; i < 8; i++)
            if (table[i][0] == a && table[i][1] == b && table[i][2] == c && table[i][3] == d)
                return i + 1;
        return 1;
    }
    void rotate(int quarters)  /* anticlockwise, y down */
    {
        for (int i = 0; i < (quarters & 3); i++)
            then(0, 1, -1, 0);
    }
};

struct Extent { uint64_t offset, length; };

struct Item {
    uint32_t id = 0, type = 0;
    bool hidden = false;
    std::string mime;
    int construction = 0;
    uint64_t base = 0;
    bool elsewhere = false;                 /* its data is in another file */
    std::vector<Extent> extents;
    std::vector<uint16_t> properties;       /* in order, from 1 */

    /* from the properties */
    bool has_size = false, has_depth = false;
    size_t w = 0, h = 0;                    /* as coded */
    size_t cx = 0, cy = 0, cw = 0, ch = 0;  /* the part to show */
    Colour colour;
    Codec codec;
    std::string aux;
    int orientation = 1;
};

struct Reference {
    uint32_t type, from;
    std::vector<uint32_t> to;
};

struct Image {
    size_t item;                    /* the item it is */
    size_t source;                  /* the coded item or grid its pixels come from */
    int orientation;
    size_t w, h, tile_w, tile_h;    /* tile: 0 when the item has no pixels of its own */
    Codec codec;
    std::vector<size_t> aux, thumbs;
    long alpha = -1;
    long exif = -1, xmp = -1;
};

struct Sample { uint64_t offset; uint32_t size, delay; bool sync; };

struct Track {
    uint32_t id = 0, handler = 0, aux_of = 0;
    size_t w = 0, h = 0;
    double timescale = 0;
    int loops = 0;
    Colour colour;
    Codec codec;
    Turn turn;
    std::vector<Sample> samples;
};

struct File {
    const uint8_t *p;
    size_t n;
    std::vector<Item> items;
    std::vector<Reference> refs;
    std::vector<Box> properties;
    Bytes idat;
    uint32_t primary = 0;

    long index_of(uint32_t id) const
    {
        /* files number their items in order; look there first */
        if (id && id <= items.size() && items[id - 1].id == id)
            return id - 1;
        for (size_t i = 0; i < items.size(); i++)
            if (items[i].id == id)
                return (long)i;
        return -1;
    }
    const Reference *ref(uint32_t type, uint32_t from) const
    {
        for (const Reference &r : refs)
            if (r.type == type && r.from == from)
                return &r;
        return NULL;
    }
    bool parse_meta(Bytes meta);
    bool payload(size_t i, std::vector<uint8_t> &out) const;
    bool grid(size_t i, int &rows, int &cols, size_t &w, size_t &h, std::vector<size_t> &tiles) const;

private:
    void read_iloc(Box b);
    void read_ipma(Box b);
    void apply(Item &it);
};

void
File::read_iloc(Box b)
{
    b.full();
    Bytes &r = b.body;
    uint8_t s = r.u8(), t = r.u8();
    size_t offset_size = s >> 4, length_size = s & 15, base_size = t >> 4, index_size = b.version ? t & 15 : 0;
    size_t count = b.version < 2 ? r.u16() : r.u32();
    for (size_t i = 0; i < count && r.ok; i++) {
        uint32_t id = b.version < 2 ? r.u16() : r.u32();
        int construction = b.version ? r.u16() & 15 : 0;
        bool elsewhere = r.u16() != 0;
        uint64_t base = r.be(base_size);
        size_t extents = r.u16();
        long k = index_of(id);
        std::vector<Extent> list;
        for (size_t e = 0; e < extents && r.ok; e++) {
            if (!(offset_size + length_size + index_size) && e)
                break;  /* they take no room, so any number would do */
            r.be(index_size);
            Extent x;
            x.offset = r.be(offset_size);
            x.length = r.be(length_size);
            if (r.ok)
                list.push_back(x);
        }
        if (k < 0 || !r.ok)
            continue;
        items[k].construction = construction;
        items[k].elsewhere = elsewhere;
        items[k].base = base;
        items[k].extents = std::move(list);
    }
}

void
File::read_ipma(Box b)
{
    b.full();
    Bytes &r = b.body;
    size_t count = r.u32();
    for (size_t i = 0; i < count && r.ok; i++) {
        long k = index_of(b.version < 1 ? r.u16() : r.u32());
        int n = r.u8();
        for (int j = 0; j < n && r.ok; j++) {
            uint16_t v = b.flags & 1 ? r.u16() & 0x7fff : r.u8() & 0x7f;
            if (k >= 0 && r.ok && items[k].properties.size() < 256)
                items[k].properties.push_back(v);
        }
    }
}

/* Read what the item's properties say of it. */
void
File::apply(Item &it)
{
    if (it.type == fourcc("av01"))
        it.codec.coding = kAV1;
    else if (it.type == fourcc("hvc1"))
        it.codec.coding = kHEVC;
    Turn turn;
    Bytes clap;
    int channels = 0, bits = 0;
    for (uint16_t index : it.properties) {
        if (!index || index > properties.size())
            continue;
        Box b = properties[index - 1];
        Bytes &r = b.body;
        if (b.type == fourcc("ispe")) {
            b.full();
            size_t w = r.u32(), h = r.u32();
            if (r.ok && w && h)
                it.has_size = true, it.w = w, it.h = h;
        } else if (b.type == fourcc("colr")) {
            read_colr(r, it.colour);
        } else if (b.type == fourcc("av1C") && it.codec.coding == kAV1) {
            read_av1C(r, it.codec);
        } else if (b.type == fourcc("hvcC") && it.codec.coding == kHEVC) {
            read_hvcC(r, it.codec);
        } else if (b.type == fourcc("pixi")) {
            b.full();
            channels = r.u8(), bits = r.u8();
            if (!r.ok || bits > 16)
                channels = 0;
        } else if (b.type == fourcc("auxC")) {
            b.full();
            it.aux = r.text();
        } else if (b.type == fourcc("irot")) {
            turn.rotate(r.u8() & 3);
        } else if (b.type == fourcc("imir")) {
            if (r.u8() & 1)
                turn.then(-1, 0, 0, 1);
            else
                turn.then(1, 0, 0, -1);
        } else if (b.type == fourcc("clap")) {
            clap = r;
        }
    }
    it.has_depth = it.codec.present || (channels && bits);
    if (!it.codec.present && it.has_depth) {
        it.codec.depth = bits, it.codec.mono = channels == 1;
        it.colour.nclx = false;  /* as macOS: sRGB, whatever the codes say */
    }
    it.orientation = turn.orientation();
    it.cw = it.w, it.ch = it.h;
    if (clap.n && it.has_size) {
        uint32_t v[8];
        for (uint32_t &x : v)
            x = clap.u32();
        if (clap.ok && v[1] && v[3] && v[5] && v[7]) {
            double w = floor((double)v[0] / v[1]), h = floor((double)v[2] / v[3]);
            double x = (double)(int32_t)v[4] / v[5] + ((double)it.w - w) / 2;
            double y = (double)(int32_t)v[6] / v[7] + ((double)it.h - h) / 2;
            x = floor(x), y = floor(y);
            if (w >= 1 && h >= 1 && x >= 0 && y >= 0 && x + w <= (double)it.w && y + h <= (double)it.h)
                it.cx = (size_t)x, it.cy = (size_t)y, it.cw = (size_t)w, it.ch = (size_t)h;
        }
    }
}

bool
File::parse_meta(Bytes meta)
{
    meta.skip(4);  /* version and flags */
    Box b;
    if (!find_box(meta, fourcc("iinf"), b))
        return false;
    b.full();
    size_t count = b.version ? b.body.u32() : b.body.u16();
    Box e;
    while (items.size() < count && next_box(b.body, e)) {
        if (e.type != fourcc("infe"))
            continue;
        e.full();
        if (e.version < 2)
            continue;
        Item it;
        it.id = e.version == 2 ? e.body.u16() : e.body.u32();
        e.body.skip(2);
        it.type = e.body.u32();
        it.hidden = e.flags & 1;
        if (!e.body.ok)
            return false;
        e.body.text();
        if (it.type == fourcc("mime"))
            it.mime = e.body.text();
        items.push_back(std::move(it));
    }
    if (find_box(meta, fourcc("pitm"), b)) {
        b.full();
        primary = b.version ? b.body.u32() : b.body.u16();
    }
    if (find_box(meta, fourcc("idat"), b))
        idat = b.body;
    if (find_box(meta, fourcc("iloc"), b))
        read_iloc(b);
    if (find_box(meta, fourcc("iref"), b)) {
        b.full();
        size_t size = b.version ? 4 : 2;
        while (next_box(b.body, e)) {
            Reference r;
            r.type = e.type;
            r.from = (uint32_t)e.body.be(size);
            size_t n = e.body.u16();
            for (size_t i = 0; i < n && e.body.left() >= size; i++)
                r.to.push_back((uint32_t)e.body.be(size));
            refs.push_back(std::move(r));
        }
    }
    if (find_box(meta, fourcc("iprp"), b)) {
        Bytes iprp = b.body;
        if (find_box(iprp, fourcc("ipco"), b))
            while (next_box(b.body, e))
                properties.push_back(e);
        while (next_box(iprp, b))
            if (b.type == fourcc("ipma"))
                read_ipma(b);
    }
    for (Item &it : items)
        apply(it);
    return !items.empty();
}

/* The item's bytes; false when any of them are missing. */
bool
File::payload(size_t i, std::vector<uint8_t> &out) const
{
    const Item &it = items[i];
    out.clear();
    if (it.elsewhere || it.construction > 1 || (it.construction == 1 && !idat.p))
        return false;
    const uint8_t *from = it.construction ? idat.p : p;
    size_t size = it.construction ? idat.n : n;
    for (const Extent &e : it.extents) {
        if (it.base > size || e.offset > size - it.base)
            return false;
        size_t at = (size_t)(it.base + e.offset);
        size_t length = e.length ? (size_t)e.length : size - at;  /* 0: all there is */
        if (length > size - at || length > n - out.size())
            return false;
        out.insert(out.end(), from + at, from + at + length);
    }
    return !out.empty();
}

/* A grid's layout and tiles; false when it is not one that can be put together. */
bool
File::grid(size_t i, int &rows, int &cols, size_t &w, size_t &h, std::vector<size_t> &tiles) const
{
    std::vector<uint8_t> d;
    if (!payload(i, d))
        return false;
    Bytes b;
    b.p = d.data(), b.n = d.size();
    uint8_t version = b.u8(), flags = b.u8();
    rows = b.u8() + 1, cols = b.u8() + 1;
    w = flags & 1 ? b.u32() : b.u16(), h = flags & 1 ? b.u32() : b.u16();
    const Reference *r = ref(fourcc("dimg"), items[i].id);
    if (!b.ok || version || !w || !h || !r || r->to.size() != (size_t)rows * cols)
        return false;
    tiles.clear();
    for (uint32_t id : r->to) {
        long k = index_of(id);
        if (k < 0 || !items[k].has_size || items[k].codec.coding == kNone)
            return false;
        tiles.push_back((size_t)k);
    }
    return true;
}

/* ---- pixels -------------------------------------------------------------------- */

/* Decoded planes: luma, and chroma unless `mono`. */
struct Planes {
    size_t w = 0, h = 0;
    int depth = 8, sx = 0, sy = 0;
    bool mono = false, full = true;
    int matrix = 2;
    bool own_range = false;  /* HEVC's own word on the range counts, whatever the file says */
    size_t tile_w = 0, tile_h = 0;  /* of a grid */
    std::vector<uint16_t> y, u, v;

    size_t cw() const { return (w + sx) >> sx; }
    size_t ch() const { return (h + sy) >> sy; }
    void alloc()
    {
        y.assign(w * h, 0);
        if (!mono) {
            u.assign(cw() * ch(), 0);
            v.assign(cw() * ch(), 0);
        }
    }
};

void
copy_plane(const Dav1dPicture &pic, int plane, size_t w, size_t h, std::vector<uint16_t> &to, size_t stride, size_t x,
           size_t y, size_t to_h)
{
    ptrdiff_t from_stride = pic.stride[plane ? 1 : 0];
    for (size_t j = 0; j < h && y + j < to_h; j++) {
        const uint8_t *row = (const uint8_t *)pic.data[plane] + (ptrdiff_t)j * from_stride;
        uint16_t *d = &to[(y + j) * stride + x];
        size_t n = x < stride ? (w < stride - x ? w : stride - x) : 0;
        if (pic.p.bpc == 8)
            for (size_t i = 0; i < n; i++)
                d[i] = row[i];
        else
            memcpy(d, row, 2 * n);
    }
}

void
describe(const Dav1dPicture &pic, Planes &out)
{
    out.depth = pic.p.bpc;
    out.mono = pic.p.layout == DAV1D_PIXEL_LAYOUT_I400;
    out.sx = pic.p.layout == DAV1D_PIXEL_LAYOUT_I420 || pic.p.layout == DAV1D_PIXEL_LAYOUT_I422;
    out.sy = pic.p.layout == DAV1D_PIXEL_LAYOUT_I420;
    out.full = pic.seq_hdr->color_range;
    out.matrix = pic.seq_hdr->mtrx;
}

void
copy_plane(const FinchHEVCPicture &pic, int plane, size_t w, size_t h, std::vector<uint16_t> &to, size_t stride, size_t x,
           size_t y, size_t to_h)
{
    for (size_t j = 0; j < h && y + j < to_h; j++) {
        const uint8_t *row = (const uint8_t *)pic.plane[plane] + j * pic.stride[plane];
        uint16_t *d = &to[(y + j) * stride + x];
        size_t n = x < stride ? (w < stride - x ? w : stride - x) : 0;
        if (pic.depth == 8)
            for (size_t i = 0; i < n; i++)
                d[i] = row[i];
        else
            memcpy(d, row, 2 * n);
    }
}

void
describe(const FinchHEVCPicture &pic, Planes &out)
{
    out.depth = pic.depth;
    out.mono = pic.chroma == 0;
    out.sx = pic.chroma == 1 || pic.chroma == 2;
    out.sy = pic.chroma == 1;
    out.full = pic.full_range;
    out.matrix = pic.matrix == 2 && !pic.full_range ? 1 : pic.matrix;  /* as macOS guesses */
    out.own_range = true;
}

/* Lay a decoded picture into planes that fit it, with its corner at (x, y): even where chroma is halved. */
template <class P> bool
place(const P &pic, size_t w, size_t h, Planes &out, size_t x, size_t y)
{
    Planes d;
    describe(pic, d);
    if (d.depth != out.depth || d.mono != out.mono || d.sx != out.sx || d.sy != out.sy || (x & (size_t)d.sx) ||
        (y & (size_t)d.sy) || x >= out.w || y >= out.h)
        return false;
    copy_plane(pic, 0, w, h, out.y, out.w, x, y, out.h);
    if (!out.mono) {
        size_t cw = (w + d.sx) >> d.sx, ch = (h + d.sy) >> d.sy;
        copy_plane(pic, 1, cw, ch, out.u, out.cw(), x >> d.sx, y >> d.sy, out.ch());
        copy_plane(pic, 2, cw, ch, out.v, out.cw(), x >> d.sx, y >> d.sy, out.ch());
    }
    return true;
}

struct AV1 {
    Dav1dContext *c = NULL;
    AV1() = default;
    AV1(const AV1 &) = delete;
    AV1 &operator=(const AV1 &) = delete;
    ~AV1() { close(); }

    void close()
    {
        if (c)
            dav1d_close(&c);
        c = NULL;
    }
    bool open(size_t pixels)
    {
        close();
        Dav1dSettings s;
        dav1d_default_settings(&s);
        long cpus = sysconf(_SC_NPROCESSORS_ONLN);
        s.n_threads = pixels < 1u << 19 ? 1 : cpus > 4 ? 4 : cpus > 1 ? (int)cpus : 1;
        s.max_frame_delay = 1;
        s.all_layers = 0;
        s.frame_size_limit = kMaxPixels;
        return dav1d_open(&c, &s) == 0;
    }
    /* Give it these bytes, keeping the last picture they bring (or none). */
    bool send(const uint8_t *p, size_t n, Dav1dPicture *pic)
    {
        Dav1dData d = {};
        uint8_t *to = n ? dav1d_data_create(&d, n) : NULL;
        if (!to)
            return false;
        memcpy(to, p, n);
        bool ok = true;
        while (ok && d.sz) {
            int r = dav1d_send_data(c, &d);
            if (r < 0 && r != DAV1D_ERR(EAGAIN))
                ok = false;
            else if (!take(pic) && r < 0)
                ok = false;  /* neither will move */
        }
        if (d.sz)
            dav1d_data_unref(&d);
        while (ok && take(pic))
            ;
        return ok;
    }
    bool take(Dav1dPicture *pic)
    {
        Dav1dPicture got = {};
        if (dav1d_get_picture(c, &got) != 0)
            return false;
        if (pic->data[0])
            dav1d_picture_unref(pic);
        *pic = got;
        return true;
    }
};

struct Picture {
    Dav1dPicture pic = {};
    Picture() = default;
    Picture(const Picture &) = delete;
    Picture &operator=(const Picture &) = delete;
    ~Picture() { if (pic.data[0]) dav1d_picture_unref(&pic); }
    bool ok() const { return pic.data[0]; }
};

struct HEVC {
    FinchHEVCDecoder *d = NULL;
    Bytes config;
    HEVC() = default;
    HEVC(const HEVC &) = delete;
    HEVC &operator=(const HEVC &) = delete;
    ~HEVC() { close(); }

    void close()
    {
        if (d)
            finch_hevc()->destroy(d);
        d = NULL;
    }
    bool open(const Bytes &c, size_t w, size_t h, bool stills)
    {
        close();
        config = c;
        const FinchHEVCInterface *i = finch_hevc();
        return i && w <= UINT32_MAX && h <= UINT32_MAX && i->create(c.p, c.n, (uint32_t)w, (uint32_t)h, stills, &d) == kFinchHEVCOK;
    }
    bool is_for(const Bytes &c) const { return d && c.n == config.n && !memcmp(c.p, config.p, c.n); }
    bool send(const uint8_t *p, size_t n, FinchHEVCPicture *pic) { return finch_hevc()->decode(d, p, n, pic) == kFinchHEVCOK; }
};

/* One coded item's picture, of the size the file gives it, into planes at (x, y); the first one lays them out. */
bool
decode_item(const File &f, size_t i, HEVC &hevc, Planes &out, size_t x, size_t y)
{
    const Item &it = f.items[i];
    std::vector<uint8_t> d;
    if (!it.codec.present || it.w > kMaxPixels || it.h > kMaxPixels / it.w || !f.payload(i, d))
        return false;
    auto put = [&](const auto &pic, size_t w, size_t h) {
        if (w != it.w || h != it.h)
            return false;
        if (out.y.empty()) {
            describe(pic, out);
            out.alloc();
        }
        return place(pic, w, h, out, x, y);
    };
    if (it.codec.coding == kAV1) {
        Picture p;
        AV1 av1;
        return av1.open(it.w * it.h) && av1.send(d.data(), d.size(), &p.pic) && p.ok() &&
               put(p.pic, (size_t)p.pic.p.w, (size_t)p.pic.p.h);
    }
    /* a grid's tiles share a decoder */
    FinchHEVCPicture p;
    return it.codec.coding == kHEVC && (hevc.is_for(it.codec.config) || hevc.open(it.codec.config, it.w, it.h, true)) &&
           hevc.send(d.data(), d.size(), &p) && put(p, p.width, p.height);
}

/* The planes of a coded item or a grid of them. */
bool
decode_planes(const File &f, size_t i, Planes &out)
{
    const Item &it = f.items[i];
    HEVC hevc;
    if (it.type != fourcc("grid")) {
        out.w = it.w, out.h = it.h;
        return decode_item(f, i, hevc, out, 0, 0);
    }
    int rows, cols;
    std::vector<size_t> tiles;
    if (!f.grid(i, rows, cols, out.w, out.h, tiles) || out.w > kMaxPixels || out.h > kMaxPixels / out.w)
        return false;
    /* tiles are all one size, cover the image, and reach past it by less than one of them */
    size_t tw = f.items[tiles[0]].w, th = f.items[tiles[0]].h;
    if (tw * cols < out.w || th * rows < out.h || tw * (cols - 1) >= out.w || th * (rows - 1) >= out.h)
        return false;
    out.tile_w = tw, out.tile_h = th;
    for (size_t k = 0; k < tiles.size(); k++)
        if (f.items[tiles[k]].w != tw || f.items[tiles[k]].h != th ||
            !decode_item(f, tiles[k], hevc, out, (k % cols) * tw, (k / cols) * th))
            return false;
    return true;
}

/* ---- colour ---------------------------------------------------------------------- */

void
put32(std::vector<uint8_t> &b, uint32_t v)
{
    for (int s = 24; s >= 0; s -= 8)
        b.push_back((uint8_t)(v >> s));
}

void
put_xyz(std::vector<uint8_t> &b, const double v[3])
{
    put32(b, fourcc("XYZ "));
    put32(b, 0);
    for (int i = 0; i < 3; i++)
        put32(b, (uint32_t)(int32_t)lround(v[i] * 65536));
}

struct Primaries { double x[4], y[4]; };  /* red, green, blue, white */

/* An ICC matrix profile: these primaries, a power curve (sRGB's when `gamma` is 0), this name. */
CGColorSpaceRef
make_space(const Primaries &c, double gamma, const char *name)
{
    /* the primaries' XYZ, scaled to add up to the white point */
    double m[3][3], w[3];
    for (int i = 0; i < 3; i++)
        m[0][i] = c.x[i] / c.y[i], m[1][i] = 1, m[2][i] = (1 - c.x[i] - c.y[i]) / c.y[i];
    w[0] = c.x[3] / c.y[3], w[1] = 1, w[2] = (1 - c.x[3] - c.y[3]) / c.y[3];
    auto det = [](const double a[3][3]) {
        return a[0][0] * (a[1][1] * a[2][2] - a[1][2] * a[2][1]) - a[0][1] * (a[1][0] * a[2][2] - a[1][2] * a[2][0]) +
               a[0][2] * (a[1][0] * a[2][1] - a[1][1] * a[2][0]);
    };
    double whole = det(m), scaled[3][3];
    for (int i = 0; i < 3; i++) {
        double a[3][3];
        memcpy(a, m, sizeof a);
        for (int k = 0; k < 3; k++)
            a[k][i] = w[k];
        double s = det(a) / whole;
        for (int k = 0; k < 3; k++)
            scaled[k][i] = m[k][i] * s;
    }
    /* Bradford, to the D50 of ICC's connection space */
    static const double B[3][3] = {{0.8951, 0.2664, -0.1614}, {-0.7502, 1.7135, 0.0367}, {0.0389, -0.0685, 1.0296}};
    static const double Bi[3][3] = {{0.9869929, -0.1470543, 0.1599627}, {0.4323053, 0.5183603, 0.0492912}, {-0.0085287, 0.0400428, 0.9684867}};
    static const double d50[3] = {0.9642, 1, 0.8249};
    double gain[3];
    for (int k = 0; k < 3; k++) {
        double from = 0, to = 0;
        for (int j = 0; j < 3; j++)
            from += B[k][j] * w[j], to += B[k][j] * d50[j];
        gain[k] = to / from;
    }
    double col[3][3];
    for (int i = 0; i < 3; i++) {
        double lms[3];
        for (int k = 0; k < 3; k++) {
            lms[k] = 0;
            for (int j = 0; j < 3; j++)
                lms[k] += B[k][j] * scaled[j][i];
            lms[k] *= gain[k];
        }
        for (int k = 0; k < 3; k++)
            col[i][k] = Bi[k][0] * lms[0] + Bi[k][1] * lms[1] + Bi[k][2] * lms[2];
    }

    std::vector<uint8_t> desc, curve, white, xyz[3];
    put32(desc, fourcc("desc"));
    put32(desc, 0);
    put32(desc, (uint32_t)strlen(name) + 1);
    desc.insert(desc.end(), name, name + strlen(name) + 1);
    desc.resize(desc.size() + 4 + 4 + 2 + 1 + 67);  /* no Unicode or Macintosh name */
    if (gamma > 0) {
        put32(curve, fourcc("curv"));
        put32(curve, 0);
        put32(curve, 1);
        uint16_t g = (uint16_t)lround(gamma * 256);
        curve.push_back((uint8_t)(g >> 8)), curve.push_back((uint8_t)g);
    } else {
        put32(curve, fourcc("para"));
        put32(curve, 0);
        put32(curve, 3u << 16);
        for (double v : {2.4, 1 / 1.055, 0.055 / 1.055, 1 / 12.92, 0.04045})
            put32(curve, (uint32_t)lround(v * 65536));
    }
    put_xyz(white, d50);
    for (int i = 0; i < 3; i++)
        put_xyz(xyz[i], col[i]);

    struct { uint32_t sig; const std::vector<uint8_t> *data; uint32_t at; } tags[] = {
        {fourcc("desc"), &desc, 0},   {fourcc("wtpt"), &white, 0},  {fourcc("rXYZ"), &xyz[0], 0},
        {fourcc("gXYZ"), &xyz[1], 0}, {fourcc("bXYZ"), &xyz[2], 0}, {fourcc("rTRC"), &curve, 0},
        {fourcc("gTRC"), &curve, 0},  {fourcc("bTRC"), &curve, 0},
    };
    constexpr uint32_t kTags = sizeof tags / sizeof tags[0];
    uint32_t at = 128 + 4 + 12 * kTags;
    std::vector<uint8_t> body;
    for (auto &t : tags) {
        if (t.sig == fourcc("gTRC") || t.sig == fourcc("bTRC")) {
            t.at = tags[5].at;
            continue;
        }
        t.at = at + (uint32_t)body.size();
        body.insert(body.end(), t.data->begin(), t.data->end());
        body.resize((body.size() + 3) & ~(size_t)3);
    }
    std::vector<uint8_t> icc;
    put32(icc, at + (uint32_t)body.size());
    put32(icc, 0);
    put32(icc, gamma > 0 ? 0x02200000 : 0x04000000);
    put32(icc, fourcc("mntr"));
    put32(icc, fourcc("RGB "));
    put32(icc, fourcc("XYZ "));
    icc.resize(36);
    put32(icc, fourcc("acsp"));
    icc.resize(68);
    for (double v : d50)
        put32(icc, (uint32_t)lround(v * 65536));
    icc.resize(128);
    put32(icc, kTags);
    for (auto &t : tags)
        put32(icc, t.sig), put32(icc, t.at), put32(icc, (uint32_t)t.data->size());
    icc.insert(icc.end(), body.begin(), body.end());
    return IIOSpaceFromICC(icc.data(), icc.size(), kCGColorSpaceModelRGB);
}

/*
 * The colour space macOS gives these code points (ITU-T H.273): one of
 * CoreGraphics' own where there is one, else a profile named after them.
 */
CGColorSpaceRef
space_from_codes(int primaries, int transfer, int matrix)
{
    int p = primaries, t = transfer;
    bool video = t == 1 || t == 6 || t == 14 || t == 15;  /* one curve, by four names */
    CFStringRef name = NULL;
    if (t == 8)
        name = p == 9 ? kCGColorSpaceLinearITUR_2020 : p == 12 ? kCGColorSpaceLinearDisplayP3 : kCGColorSpaceLinearSRGB;
    else if (p == 0 || p == 2 || t == 0 || t == 2)
        name = kCGColorSpaceSRGB;
    else if (p == 1)
        name = video || t == 13 ? kCGColorSpaceSRGB : t == 16 ? kCGColorSpaceITUR_709_PQ : t == 18 ? kCGColorSpaceITUR_709_HLG : NULL;
    else if (p == 9)
        name = t == 13 ? kCGColorSpaceITUR_2020_sRGBGamma : t == 16 ? kCGColorSpaceITUR_2100_PQ : t == 18 ? kCGColorSpaceITUR_2100_HLG : NULL;
    else if (p == 12)
        name = video || t == 13 ? kCGColorSpaceDisplayP3 : t == 16 ? kCGColorSpaceDisplayP3_PQ : t == 18 ? kCGColorSpaceDisplayP3_HLG : NULL;
    if (name)
        return CGColorSpaceCreateWithName(name);

    static const struct { int code; Primaries c; } known[] = {
        {1, {{0.64, 0.30, 0.15, 0.3127}, {0.33, 0.60, 0.06, 0.3290}}},
        {5, {{0.64, 0.29, 0.15, 0.3127}, {0.33, 0.60, 0.06, 0.3290}}},
        {6, {{0.630, 0.310, 0.155, 0.3127}, {0.340, 0.595, 0.070, 0.3290}}},
        {9, {{0.708, 0.170, 0.131, 0.3127}, {0.292, 0.797, 0.046, 0.3290}}},
        {11, {{0.680, 0.265, 0.150, 0.314}, {0.320, 0.690, 0.060, 0.351}}},
        {12, {{0.680, 0.265, 0.150, 0.3127}, {0.320, 0.690, 0.060, 0.3290}}},
        {22, {{0.630, 0.295, 0.155, 0.3127}, {0.340, 0.605, 0.077, 0.3290}}},
    };
    const Primaries *c = &known[6].c;
    int code = 2;
    for (auto &k : known)
        if (k.code == p)
            c = &k.c, code = p;
    double gamma = video || t == 7 ? 1.961 : t == 13 ? 0 : t == 17 ? 2.6 : 1.8;
    int curve = video ? 1 : t == 7 || t == 13 || t == 17 ? t : 2;
    int m = matrix == 1 || matrix == 6 || matrix == 7 || matrix == 9 ? matrix : 2;
    char text[64];
    if (t == 16 || t == 18)
        snprintf(text, sizeof text, "HDR (%s)", t == 16 ? "PQ" : "HLG");
    else if (video && (p == 5 || p == 6) && matrix == 6)
        snprintf(text, sizeof text, "Composite %s", p == 5 ? "PAL" : "NTSC");
    else if (p == 11 && t == 17)
        snprintf(text, sizeof text, "Digital Cinema P3");
    else
        snprintf(text, sizeof text, "QuickTime 'nclc' Video (%d,%d,%d)", code, curve, m);
    return make_space(*c, gamma, text);
}

CGColorSpaceRef
space_for(const Colour &c, bool mono)
{
    if (c.icc) {
        for (CGColorSpaceModel m : {kCGColorSpaceModelRGB, kCGColorSpaceModelMonochrome})
            if (CGColorSpaceRef cs = IIOSpaceFromICC(c.icc, c.icc_size, m))
                return cs;
    }
    CGColorSpaceRef cs = c.nclx ? space_from_codes(c.primaries, c.transfer, c.matrix == 2 && !mono ? 6 : c.matrix) : NULL;
    return cs ? cs : CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
}

/* ---- planes to an image ------------------------------------------------------------ */

/* The layout of an image of this depth: 10 bits share 32 when there is no alpha. */
void
set_layout(IIOPixels &out, size_t w, size_t h, int depth, bool alpha, bool gray)
{
    size_t n = (gray ? 1 : 4) + (gray && alpha ? 1 : 0);
    uint32_t last = alpha ? kCGImageAlphaLast : gray ? kCGImageAlphaNone : kCGImageAlphaNoneSkipLast;
    if (depth == 10 && !alpha && !gray) {
        out.w = w, out.h = h, out.bpc = 10, out.bpp = 32;
        out.info = (uint32_t)kCGImagePixelFormatRGB101010 | (uint32_t)kCGBitmapByteOrder32Little | (uint32_t)kCGImageAlphaNoneSkipFirst;
    } else if (depth > 8) {
        out.w = w, out.h = h, out.bpc = 16, out.bpp = 16 * n;
        out.info = (uint32_t)kCGBitmapByteOrder16Little | last;
    } else {
        out.w = w, out.h = h, out.bpc = 8, out.bpp = 8 * n;
        out.info = last;
    }
    out.bpr = w * out.bpp / 8;
}

struct Matrix { double rv, gu, gv, bu; };

Matrix
matrix_for(int code)
{
    double kr = 0.299, kb = 0.114;
    if (code == 1 || code == 7)
        kr = 0.2126, kb = 0.0722;
    else if (code == 9)
        kr = 0.2627, kb = 0.0593;
    double kg = 1 - kr - kb;
    return {2 * (1 - kr), -2 * kb * (1 - kb) / kg, -2 * kr * (1 - kr) / kg, 2 * (1 - kb)};
}

/*
 * Chroma for the part of the planes an image shows, at pixel (x, y) of it.
 * Where it is halved its samples sit on the even pixels, and in 8 bits the
 * pixels between get the mean of their neighbours, rounded down, as far as
 * the tile goes. In more bits, or when a side is odd, each sample just covers
 * two pixels, except that a large image of more bits and even sides is
 * interpolated with the samples between the pixels. (All as macOS has it.)
 */
constexpr size_t kSmall = 40000;  /* the most pixels macOS converts in its simple way */

struct Chroma {
    const Planes &im;
    size_t cx, cy, w, h;  /* the part shown, in chroma samples */
    bool smooth, centred;
    size_t tile_w, tile_h;

    Chroma(const Planes &p, int depth, size_t x, size_t y, size_t width, size_t height)
        : im(p), cx(x >> p.sx), cy(y >> p.sy), w((width + p.sx) >> p.sx), h((height + p.sy) >> p.sy),
          smooth(depth == 8 && !(p.sx && width & 1) && !(p.sy && height & 1)),
          centred(depth > 8 && !(p.sx && width & 1) && !(p.sy && height & 1) && width * height > kSmall),
          tile_w(p.tile_w >> p.sx), tile_h(p.tile_h >> p.sy)
    {
    }
    /* Which way the nearest other sample is, if there is one. */
    static ptrdiff_t beside(size_t i, bool after, size_t n, size_t tile)
    {
        if (after)
            return i + 1 < n && (!tile || (i + 1) % tile) ? 1 : 0;
        return i && (!tile || i % tile) ? -1 : 0;
    }
    uint32_t at(const std::vector<uint16_t> &c, size_t x, size_t y) const
    {
        size_t i = x >> im.sx, j = y >> im.sy, stride = im.cw();
        const uint16_t *p = &c[(cy + j) * stride + cx + i];
        if (centred) {
            /* (at an edge, a tile's too, the sample stands in for the neighbour it lacks) */
            ptrdiff_t across = im.sx ? beside(i, x & 1, w, tile_w) : 0;
            ptrdiff_t down = im.sy ? beside(j, y & 1, h, tile_h) * (ptrdiff_t)stride : 0;
            return (9u * p[0] + 3u * p[across] + 3u * p[down] + p[down + across] + 8) >> 4;
        }
        if (!smooth)
            return *p;
        size_t right = im.sx && (x & 1) && i + 1 < w && (!tile_w || (i + 1) % tile_w) ? 1 : 0;
        size_t down = im.sy && (y & 1) && j + 1 < h && (!tile_h || (j + 1) % tile_h) ? stride : 0;
        return ((uint32_t)p[0] + p[right] + p[down] + p[down + right]) >> 2;
    }
};

/* Fill `out` (its layout set) from the part of the planes at (cx, cy), with alpha's luma stretched over it. */
bool
convert(const Planes &im, const Planes *alpha, int matrix, bool full, size_t cx, size_t cy, bool gray, IIOPixels &out)
{
    size_t w = out.w, h = out.h;
    if (!im.mono)  /* the corner goes to a whole chroma sample */
        cx &= ~(size_t)im.sx, cy &= ~(size_t)im.sy;
    if (cx > im.w || w > im.w - cx || cy > im.h || h > im.h - cy)
        return false;
    /* the identity matrix (GBR) needs whole chroma */
    if (!gray && !im.mono && matrix == 0 && (im.sx || im.sy))
        return false;
    out.data.assign(out.bpr * h, 0);
    /* (Apple takes 4096, not 4095, for the top of 12 bits) */
    const double top = im.depth == 12 ? 4096 : (1 << im.depth) - 1, unit = 1 << (im.depth - 8), mid = 128 * unit;
    const double y0 = full ? 0 : 16 * unit, ys = full ? 1 / top : 1 / (219 * unit), cs = full ? 1 / top : 1 / (224 * unit);
    const Matrix m = matrix_for(matrix);
    const Chroma chroma(im, (int)out.bpc, cx, cy, w, h);
    const double limit = out.bpc == 8 ? 255 : out.bpc == 10 ? 1023 : 65535;
    auto quantise = [limit](double v) { return (uint32_t)(v <= 0 ? 0 : v >= 1 ? limit : v * limit + 0.5); };
    double a_top = 1, a_low = 0;
    if (alpha) {
        double u = 1 << (alpha->depth - 8);
        a_low = alpha->full ? 0 : 16 * u, a_top = alpha->full ? (1 << alpha->depth) - 1 : 235 * u;
    }
    for (size_t y = 0; y < h; y++) {
        const uint16_t *ly = &im.y[(cy + y) * im.w + cx];
        uint8_t *row = &out.data[y * out.bpr];
        for (size_t x = 0; x < w; x++) {
            uint32_t v[4];
            int n = 0;
            double l = (ly[x] - y0) * ys;
            if (gray) {
                v[n++] = quantise(l);
            } else if (im.mono) {
                v[0] = v[1] = v[2] = quantise(l);
                n = 3;
            } else {
                uint32_t cb = chroma.at(im.u, x, y), cr = chroma.at(im.v, x, y);
                if (matrix == 0) {
                    v[0] = quantise((cr - y0) * ys), v[1] = quantise(l), v[2] = quantise((cb - y0) * ys);
                } else {
                    double b = (cb - mid) * cs, r = (cr - mid) * cs;
                    v[0] = quantise(l + m.rv * r);
                    v[1] = quantise(l + m.gu * b + m.gv * r);
                    v[2] = quantise(l + m.bu * b);
                }
                n = 3;
            }
            if (alpha) {
                /* the alpha image may be of another size */
                size_t ax = alpha->w == im.w ? cx + x : (cx + x) * alpha->w / im.w;
                size_t ay = alpha->h == im.h ? cy + y : (cy + y) * alpha->h / im.h;
                uint32_t a = alpha->y[ay * alpha->w + ax];
                if (alpha->depth == 10 && alpha->full && out.bpc == 16)  /* only shifted up in a large image */
                    v[n++] = w * h > kSmall ? a << 6 : a * 65535 / 1023;
                else
                    v[n++] = quantise((a - a_low) / (a_top - a_low));
            } else if (!gray) {
                v[n++] = (uint32_t)limit;
            }
            if (out.bpc == 8) {
                for (int k = 0; k < n; k++)
                    row[x * n + k] = (uint8_t)v[k];
            } else if (out.bpc == 10) {
                uint32_t q = 3u << 30 | v[0] << 20 | v[1] << 10 | v[2];
                memcpy(row + 4 * x, &q, 4);
            } else {
                for (int k = 0; k < n; k++) {
                    uint16_t q = (uint16_t)v[k];
                    memcpy(row + 2 * (x * n + k), &q, 2);
                }
            }
        }
    }
    return true;
}

/* ---- sequences ------------------------------------------------------------------------ */

void
read_sample_entry(Bytes stsd, Track &t)
{
    stsd.skip(8);  /* version and flags, count */
    Box e, b;
    if (!next_box(stsd, e))
        return;
    t.codec.coding = e.type == fourcc("av01") ? kAV1 : e.type == fourcc("hvc1") || e.type == fourcc("hev1") ? kHEVC : kNone;
    e.body.skip(24);
    size_t w = e.body.u16(), h = e.body.u16();
    e.body.skip(50);
    if (!e.body.ok)
        return;
    t.w = w, t.h = h;
    while (next_box(e.body, b)) {
        if (b.type == fourcc("av1C") && t.codec.coding == kAV1)
            read_av1C(b.body, t.codec);
        else if (b.type == fourcc("hvcC") && t.codec.coding == kHEVC)
            read_hvcC(b.body, t.codec);
        else if (b.type == fourcc("colr"))
            read_colr(b.body, t.colour);
    }
}

/* Every sample's place, size and duration, from the sample table. */
bool
read_samples(Bytes stbl, size_t file_size, Track &t)
{
    Box size, chunks, offsets, times, sync;
    if (!find_box(stbl, fourcc("stsz"), size) || !find_box(stbl, fourcc("stsc"), chunks) || !find_box(stbl, fourcc("stts"), times))
        return false;
    bool wide = false;
    if (!find_box(stbl, fourcc("stco"), offsets)) {
        if (!find_box(stbl, fourcc("co64"), offsets))
            return false;
        wide = true;
    }
    size.full();
    uint32_t each = size.body.u32(), count = size.body.u32();
    /* a sample takes at least a byte, and an entry in this table unless they're all one size */
    if (!size.body.ok || !count || count > file_size || (!each && count > size.body.left() / 4))
        return false;
    t.samples.resize(count);
    for (Sample &s : t.samples)
        s = {0, each ? each : size.body.u32(), 0, true};

    chunks.full(), offsets.full(), times.full();
    uint32_t runs = chunks.body.u32(), n_chunks = offsets.body.u32();
    size_t next = 0;
    uint32_t first = runs ? chunks.body.u32() : 0, per = chunks.body.u32();
    chunks.body.u32();
    uint32_t then = runs > 1 ? chunks.body.u32() : 0;
    if (!chunks.body.ok || first != 1 || !per)
        return false;
    for (uint32_t c = 1; c <= n_chunks && next < count; c++) {
        if (runs > 1 && c == then) {
            runs--;
            per = chunks.body.u32();
            chunks.body.u32();
            then = runs > 1 ? chunks.body.u32() : 0;
            if (!chunks.body.ok || !per)
                return false;
        }
        uint64_t at = offsets.body.be(wide ? 8 : 4);
        if (!offsets.body.ok || at > file_size)
            return false;
        for (uint32_t k = 0; k < per && next < count; k++) {
            t.samples[next].offset = at;
            at += t.samples[next++].size;
        }
    }
    if (next < count)
        return false;

    uint32_t entries = times.body.u32();
    next = 0;
    for (uint32_t i = 0; i < entries && times.body.ok && next < count; i++) {
        uint32_t n = times.body.u32(), delay = times.body.u32();
        for (uint32_t k = 0; k < n && next < count; k++)
            t.samples[next++].delay = delay;
    }
    if (find_box(stbl, fourcc("stss"), sync)) {
        sync.full();
        for (Sample &s : t.samples)
            s.sync = false;
        t.samples[0].sync = true;
        uint32_t n = sync.body.u32();
        for (uint32_t i = 0; i < n; i++) {
            uint32_t k = sync.body.u32();
            if (!sync.body.ok)
                break;
            if (k && k <= count)
                t.samples[k - 1].sync = true;
        }
    }
    return true;
}

bool
read_track(Bytes trak, size_t file_size, Track &t)
{
    Box tkhd, mdia, b, minf, stbl;
    if (!find_box(trak, fourcc("tkhd"), tkhd) || !find_box(trak, fourcc("mdia"), mdia))
        return false;
    tkhd.full();
    size_t wide = tkhd.version ? 8 : 4;
    tkhd.body.skip(2 * wide);
    t.id = tkhd.body.u32();
    tkhd.body.skip(4);
    uint64_t duration = tkhd.body.be(wide);
    tkhd.body.skip(16);
    int32_t m[9];
    for (int32_t &v : m)
        v = (int32_t)tkhd.body.u32();
    if (tkhd.body.ok) {
        auto sign = [](int32_t v) { return v > 0 ? 1 : v < 0 ? -1 : 0; };
        /* rows of the matrix are the images of x and y */
        t.turn = {sign(m[0]), sign(m[3]), sign(m[1]), sign(m[4])};
    }
    Box edits;
    if (find_box(trak, fourcc("edts"), b) && find_box(b.body, fourcc("elst"), edits)) {
        edits.full();
        uint32_t n = edits.body.u32();
        uint64_t length = edits.body.be(edits.version ? 8 : 4);
        t.loops = 1;
        if (n && edits.body.ok && edits.flags & 1) {
            bool for_ever = !length || duration == (wide == 8 ? UINT64_MAX : UINT32_MAX);
            uint64_t times = for_ever ? 0 : duration / length;
            t.loops = times > INT32_MAX ? 0 : (int)times;
        }
    }
    if (find_box(trak, fourcc("tref"), b)) {
        Box r;
        if (find_box(b.body, fourcc("auxl"), r))
            t.aux_of = r.body.u32();
    }
    if (find_box(mdia.body, fourcc("mdhd"), b)) {
        b.full();
        b.body.skip(b.version ? 16 : 8);
        t.timescale = b.body.u32();
    }
    if (find_box(mdia.body, fourcc("hdlr"), b)) {
        b.full();
        b.body.skip(4);
        t.handler = b.body.u32();
    }
    if (!find_box(mdia.body, fourcc("minf"), minf) || !find_box(minf.body, fourcc("stbl"), stbl) ||
        !find_box(stbl.body, fourcc("stsd"), b))
        return false;
    read_sample_entry(b.body, t);
    return t.timescale > 0 && t.codec.present && t.w && t.h && read_samples(stbl.body, file_size, t);
}

/* A track's decoder, which stays at the frame after the last one asked for. */
struct TrackDecoder {
    AV1 av1;
    HEVC hevc;
    size_t next = SIZE_MAX;

    void close() { av1.close(), hevc.close(), next = SIZE_MAX; }

    bool decode(const Track &t, size_t i, const uint8_t *p, size_t n, Planes &out)
    {
        bool hevc_track = t.codec.coding == kHEVC;
        if (i >= t.samples.size())
            return false;
        size_t k = i;
        while (k && !t.samples[k].sync)
            k--;
        if ((av1.c || hevc.d) && next <= i && next >= k) {
            k = next;
        } else if (!(hevc_track ? hevc.open(t.codec.config, t.w, t.h, false) : av1.open(t.w * t.h))) {
            return false;
        }
        next = SIZE_MAX;
        Picture pic;
        FinchHEVCPicture hevc_pic = {};
        for (; k <= i; k++) {
            const Sample &s = t.samples[k];
            if (s.offset > n || s.size > n - s.offset)
                return false;
            if (pic.ok())
                dav1d_picture_unref(&pic.pic);
            if (!(hevc_track ? hevc.send(p + s.offset, s.size, &hevc_pic) : av1.send(p + s.offset, s.size, &pic.pic)))
                return false;
        }
        size_t w = hevc_track ? hevc_pic.width : pic.ok() ? (size_t)pic.pic.p.w : 0;
        size_t h = hevc_track ? hevc_pic.height : pic.ok() ? (size_t)pic.pic.p.h : 0;
        if (w != t.w || h != t.h)
            return false;
        next = i + 1;
        out.w = w, out.h = h;
        if (hevc_track) {
            describe(hevc_pic, out);
            out.alloc();
            return place(hevc_pic, w, h, out, 0, 0);
        }
        describe(pic.pic, out);
        out.alloc();
        return place(pic.pic, w, h, out, 0, 0);
    }
};

/* ---- the codec ----------------------------------------------------------------------- */

/* keys ImageIO uses without publishing */
const CFStringRef kHeadroom = CFSTR("Headroom");
const CFStringRef kCanAnimate = CFSTR("CanAnimate");

struct HEIFCodec : IIOCodec {
    IIOHEIFType type;
    File file;
    std::vector<Image> images;
    std::vector<Track> tracks;  /* a sequence's: the images', then their alpha when it has any */
    TrackDecoder decoders[2];

    explicit HEIFCodec(IIOHEIFType t) : type(t) { quiet_until_final = true; }

    void parse(const uint8_t *p, size_t n, bool final) override
    {
        reset();
        primary = 0;
        images.clear();
        tracks.clear();
        for (TrackDecoder &d : decoders)
            d.close();
        file = File();
        file.p = p, file.n = n;
        Bytes all;
        all.p = p, all.n = n;
        Box ftyp, meta, moov;
        if (!next_box(all, ftyp) || ftyp.body.n <= 8)
            return;
        if (find_box(all, fourcc("meta"), meta))
            file.parse_meta(meta.body);
        if ((type == kIIOAVIS || type == kIIOHEICS) && find_box(all, fourcc("moov"), moov)) {
            read_sequence(moov.body, n, final);
            return;
        }
        if (!file.items.empty())
            read_images(final);
    }

    bool decode(size_t i, const uint8_t *p, size_t n, IIOPixels &out) override
    {
        if (!tracks.empty())
            return decode_frame(i, p, n, out);
        const Image &im = images[i];
        const Item &it = file.items[im.source];
        return decode_image(im.source, im.alpha, file.items[im.item].colour, im.codec, it.cx, it.cy, im.w, im.h, out);
    }

    bool thumbnail_size(size_t i, size_t *w, size_t *h) override
    {
        if (!tracks.empty() || images[i].thumbs.empty())
            return false;
        const Item &t = file.items[images[i].thumbs[0]];
        *w = t.cw, *h = t.ch;
        return true;
    }

    bool decode_thumbnail(size_t i, IIOPixels &out) override
    {
        size_t k = images[i].thumbs[0];
        const Item &t = file.items[k];
        const Colour &c = t.colour.nclx || t.colour.icc ? t.colour : file.items[images[i].item].colour;
        return decode_image(k, -1, c, t.codec, t.cx, t.cy, t.cw, t.ch, out);
    }

    bool shows_whole_image_as_thumbnail() override { return type != kIIOHEIC && (type != kIIOHEICS || tracks.empty()); }
    IIOThumbnailStyle thumbnail_style() override { return type == kIIOHEICS ? kIIOARGBThumbnail : kIIORGBAThumbnail; }

private:
    void set_space(IIOPixels &out, const Colour &c, bool mono, bool &gray)
    {
        out.set_space(space_for(c, mono));
        gray = out.space && CGColorSpaceGetModel(out.space) == kCGColorSpaceModelMonochrome;
    }

    /* Whatever happens there is an image; one that can't be decoded has no data. */
    bool decode_image(size_t source, long alpha, const Colour &c, const Codec &codec, size_t cx, size_t cy, size_t w, size_t h,
                      IIOPixels &out)
    {
        bool gray;
        set_space(out, c, codec.mono, gray);
        Planes planes, mask;
        out.missing = !decode_planes(file, source, planes);
        if (alpha >= 0 && !out.missing)
            out.missing = !decode_planes(file, (size_t)alpha, mask);
        finish(planes, alpha >= 0 ? &mask : NULL, alpha >= 0, c, out.missing ? codec.depth : planes.depth, cx, cy, w, h, gray, out);
        return true;
    }

    void finish(const Planes &planes, const Planes *mask, bool alpha, const Colour &c, int depth, size_t cx, size_t cy,
                size_t w, size_t h, bool gray, IIOPixels &out)
    {
        set_layout(out, w, h, depth, alpha, gray);
        if (!out.missing)
            out.missing = !convert(planes, mask, c.nclx ? c.matrix : planes.matrix, c.nclx && !planes.own_range ? c.full : planes.full, cx, cy, gray, out);
    }

    bool decode_frame(size_t i, const uint8_t *p, size_t n, IIOPixels &out)
    {
        const Track &t = tracks[0];
        bool gray, alpha = tracks.size() > 1;
        set_space(out, t.colour, t.codec.mono, gray);
        Planes planes, mask;
        out.missing = !decoders[0].decode(t, i, p, n, planes) || (alpha && !decoders[1].decode(tracks[1], i, p, n, mask));
        finish(planes, alpha ? &mask : NULL, alpha, t.colour, type == kIIOHEICS ? 8 : out.missing ? t.codec.depth : planes.depth, 0, 0, t.w, t.h,
               gray, out);
        return true;
    }

    /* The properties any image has. */
    void describe_image(IIODict &d, const Colour &c, const Codec &codec, bool alpha, int turn, size_t w, size_t h, IIODict &file_info)
    {
        CGColorSpaceRef cs = space_for(c, codec.mono);
        bool gray = CGColorSpaceGetModel(cs) == kCGColorSpaceModelMonochrome;
        d.str(kCGImagePropertyColorModel, gray ? "Gray" : "RGB", gray ? 4 : 3);
        if (codec.depth > 10)
            d.i32(kCGImagePropertyDepth, codec.depth);
        else
            d.i64(kCGImagePropertyDepth, codec.depth);
        if (alpha)
            d.b(kCGImagePropertyHasAlpha, true);
        d.f32(kHeadroom, CGColorSpaceIsHDR(cs) ? kCGDefaultHDRImageContentHeadroom : 1);
        d.i32(kCGImagePropertyOrientation, turn);
        d.i64(kCGImagePropertyPixelWidth, (int64_t)w);
        d.i64(kCGImagePropertyPixelHeight, (int64_t)h);
        d.set(kCGImagePropertyProfileName, IIOCopyProfileName(cs));
        CFStringRef name = CGColorSpaceCopyName(cs);
        file_info.set(kCGImagePropertyNamedColorSpace, name);
        CGColorSpaceRelease(cs);
    }

    /* EXIF, XMP and IPTC, with what the container says of orientation and tiles over theirs. */
    void add_metadata(IIODict &d, const IIOBlocks &blocks, int turn, size_t tile_w, size_t tile_h)
    {
        CGMutableImageMetadataRef tags;
        IIOAddMetadataProperties(d, blocks, true, NULL, &tags);
        d.i32(kCGImagePropertyOrientation, turn);
        CFDictionaryRef old = (CFDictionaryRef)CFDictionaryGetValue(d.d, kCGImagePropertyTIFFDictionary);
        CFMutableDictionaryRef tiff = old ? CFDictionaryCreateMutableCopy(NULL, 0, old)
                                          : CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        const struct { CFStringRef key; const char *tag; size_t value; } entries[] = {
            {kCGImagePropertyTIFFOrientation, "Orientation", (size_t)turn},
            {kCGImagePropertyTIFFTileWidth, "TileWidth", tile_w},
            {kCGImagePropertyTIFFTileLength, "TileLength", tile_h},
        };
        for (auto &e : entries) {
            if (!e.value)
                continue;
            CFNumberRef v = IIONumberI32((int32_t)e.value);
            CFDictionarySetValue(tiff, e.key, v);
            CFRelease(v);
            CFStringRef text = CFStringCreateWithFormat(NULL, NULL, CFSTR("%zu"), e.value);
            CFStringRef name = CFStringCreateWithCString(NULL, e.tag, kCFStringEncodingASCII);
            IIOMetadataPut(tags, IIOTagCreate(kCGImageMetadataNamespaceTIFF, kCGImageMetadataPrefixTIFF, name,
                                              kCGImageMetadataTypeString, text, NULL), true);
            CFRelease(name);
            CFRelease(text);
        }
        CFDictionarySetValue(d.d, kCGImagePropertyTIFFDictionary, tiff);
        CFRelease(tiff);
        metadata.push_back(tags);
    }

    void add_frame(const IIODict &d, int turn, bool final)
    {
        props.push_back(d.copy());
        ready.push_back(final);
        orientation.push_back(turn);
        count++;
    }

    /* Which items are images, and what goes with each; false when the file is not put together right. */
    bool find_images()
    {
        for (size_t i = 0; i < file.items.size(); i++) {
            const Item &it = file.items[i];
            bool grid = it.type == fourcc("grid"), same = it.type == fourcc("iden");
            if (it.hidden || (it.codec.coding == kNone && !grid && !same) || file.ref(fourcc("auxl"), it.id) ||
                file.ref(fourcc("thmb"), it.id) || file.ref(fourcc("prem"), it.id))
                continue;
            Image im = {};
            im.item = im.source = i;
            im.alpha = im.exif = im.xmp = -1;
            std::vector<uint8_t> layout;
            if (grid && !file.payload(i, layout))
                continue;
            if (!it.has_size || (it.codec.coding != kNone && !it.has_depth))
                return false;
            im.codec = it.codec;
            im.w = it.cw, im.h = it.ch;
            im.orientation = it.orientation;
            im.tile_w = it.codec.broken ? 0 : it.cw, im.tile_h = it.codec.broken ? 0 : it.ch;
            if (grid) {
                int rows, cols;
                size_t w, h;
                std::vector<size_t> tiles;
                if (!file.grid(i, rows, cols, w, h, tiles) || w != it.w || h != it.h)
                    return false;
                const Item &t = file.items[tiles[0]];
                im.codec = t.codec;
                im.tile_w = t.w, im.tile_h = t.h;
            } else if (same) {
                /* another item's pixels, under this one's properties */
                const Reference *r = file.ref(fourcc("dimg"), it.id);
                long k = r && r->to.size() == 1 ? file.index_of(r->to[0]) : -1;
                if (k < 0 || file.items[k].type == fourcc("iden") || !file.items[k].has_size)
                    return false;
                im.source = (size_t)k;
                im.codec = file.items[k].codec;
                if (file.items[k].cw < im.w || file.items[k].ch < im.h)
                    im.w = file.items[k].cw, im.h = file.items[k].ch;
                im.tile_w = im.tile_h = 0;
            }
            if (im.w > kMaxPixels || im.h > kMaxPixels / im.w)
                return false;
            images.push_back(std::move(im));
        }
        for (const Reference &r : file.refs) {
            long from = file.index_of(r.from);
            if (from < 0 || r.to.empty())
                continue;
            const Item &it = file.items[from];
            for (Image &im : images) {
                bool ours = false;
                for (uint32_t id : r.to)
                    ours |= id == file.items[im.item].id;
                if (!ours)
                    continue;
                if (r.type == fourcc("auxl") && it.has_size) {
                    im.aux.push_back((size_t)from);
                    if (im.alpha < 0 && (it.aux == "urn:mpeg:mpegB:cicp:systems:auxiliary:alpha" || it.aux == "urn:mpeg:hevc:2015:auxid:1"))
                        im.alpha = from;
                } else if (r.type == fourcc("thmb") && it.has_size && !it.hidden && it.codec.coding != kNone) {
                    im.thumbs.push_back((size_t)from);
                } else if (r.type == fourcc("cdsc") && it.type == fourcc("Exif")) {
                    im.exif = from;
                    if (im.tile_w && file.items[im.source].type != fourcc("grid"))
                        im.tile_w = file.items[im.source].w, im.tile_h = file.items[im.source].h;
                } else if (r.type == fourcc("cdsc") && it.mime == "application/rdf+xml") {
                    im.xmp = from;
                }
            }
        }
        return true;
    }

    void read_images(bool final)
    {
        if (!find_images()) {
            images.clear();
            return;
        }
        CFMutableArrayRef list = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
        for (size_t i = 0; i < images.size(); i++)
            if (file.items[images[i].item].id == file.primary)
                primary = i;
        for (size_t i = 0; i < images.size(); i++) {
            const Image &im = images[i];
            const Item &it = file.items[im.item];
            IIODict d, info;
            describe_image(d, it.colour, im.codec, im.alpha >= 0, im.orientation, im.w, im.h, info);
            if (i == primary)
                d.b(kCGImagePropertyPrimaryImage, true);
            std::vector<uint8_t> exif, xmp;
            IIOBlocks blocks;
            blocks.tiff = true;
            if (im.exif >= 0 && file.payload((size_t)im.exif, exif))
                find_exif(exif, blocks);
            if (im.xmp >= 0 && file.payload((size_t)im.xmp, xmp))
                blocks.xmp.assign((const char *)xmp.data(), xmp.size());
            add_metadata(d, blocks, im.orientation, im.tile_w, im.tile_h);
            add_frame(d, im.orientation, final);

            if (!im.codec.mono && im.codec.present && it.type != fourcc("iden"))
                info.set(CFSTR("ChromaSubsampling"), CFStringCreateCopy(NULL, im.codec.sy ? CFSTR("4:2:0") : im.codec.sx ? CFSTR("4:2:2") : CFSTR("4:4:4")));
            info.i32(kCGImagePropertyHeight, (int32_t)im.h);
            info.i32(kCGImagePropertyWidth, (int32_t)im.w);
            info.i32(kCGImagePropertyImageIndex, (int32_t)i);
            info.i32(kCGImagePropertyOrientation, im.orientation);
            if (!im.aux.empty())
                info.set(kCGImagePropertyAuxiliaryData, copy_sizes(im.aux, false));
            info.set(kCGImagePropertyThumbnailImages, copy_sizes(im.thumbs, true));
            CFArrayAppendValue(list, info.d);
        }
        IIODict c, contents;
        contents.i32(kCGImagePropertyImageCount, (int32_t)images.size());
        contents.set(kCGImagePropertyImages, list);
        c.sub(kCGImagePropertyFileContentsDictionary, contents);
        c.b(kCanAnimate, false);
        if (images.size() > 1)
            c.i32(kCGImagePropertyPrimaryImage, (int32_t)primary);
        container = c.copy();
    }

    CFArrayRef copy_sizes(const std::vector<size_t> &list, bool thumbs)
    {
        CFMutableArrayRef a = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
        for (size_t k : list) {
            const Item &it = file.items[k];
            IIODict d;
            d.i32(kCGImagePropertyWidth, (int32_t)it.cw);
            d.i32(kCGImagePropertyHeight, (int32_t)it.ch);
            d.i32(kCGImagePropertyOrientation, it.orientation);
            if (thumbs) {
                uint64_t at = it.extents.empty() ? 0 : it.base + it.extents[0].offset, size = 0;
                for (const Extent &e : it.extents)
                    size += e.length;
                d.i32(CFSTR("ThumbnailOffset"), (int32_t)at);
                d.i32(CFSTR("ThumbnailSize"), (int32_t)size);
            } else {
                d.i32(kCGImagePropertyPixelFormat, it.codec.depth == 10 ? 'L010' : 'L008');
                if (it.aux == "urn:mpeg:mpegB:cicp:systems:auxiliary:depth" || it.aux == "urn:mpeg:hevc:2015:auxid:2")
                    d.set(kCGImagePropertyAuxiliaryDataType, CFRetain(kCGImageAuxiliaryDataTypeDepth));
                else if (it.aux == "urn:com:apple:photo:2020:aux:hdrgainmap")
                    d.set(kCGImagePropertyAuxiliaryDataType, CFRetain(kCGImageAuxiliaryDataTypeHDRGainMap));
            }
            CFArrayAppendValue(a, d.d);
        }
        return a;
    }

    /* An Exif item: how far on the TIFF structure is, then (often) "Exif\0\0", then it. */
    static void find_exif(const std::vector<uint8_t> &d, IIOBlocks &out)
    {
        Bytes b;
        b.p = d.data(), b.n = d.size();
        b.skip(b.u32());
        if (b.left() >= 6 && !memcmp(b.p + b.o, "Exif\0\0", 6))
            b.skip(6);
        if (b.left() >= 8)
            out.exif = b.p + b.o, out.exif_size = b.left();
    }

    void read_sequence(Bytes moov, size_t n, bool final)
    {
        Box b;
        Track main, alpha;
        bool found = false, has_alpha = false;
        Bytes in = moov;
        while (!found && next_box(in, b))
            if (b.type == fourcc("trak")) {
                Track t;
                if (read_track(b.body, n, t) && t.handler == fourcc("pict") && !t.aux_of)
                    main = std::move(t), found = true;
            }
        if (!found || main.w > kMaxPixels / main.h)
            return;
        in = moov;
        while (!has_alpha && next_box(in, b))
            if (b.type == fourcc("trak")) {
                Track t;
                if (read_track(b.body, n, t) && t.aux_of == main.id && t.samples.size() == main.samples.size() &&
                    t.w <= kMaxPixels / t.h)
                    alpha = std::move(t), has_alpha = true;
            }
        bool avis = type == kIIOAVIS;
        long still = file.index_of(file.primary);
        if (!main.colour.nclx && !main.colour.icc && still >= 0)
            main.colour = file.items[still].colour;
        if (!avis) {
            /* macOS makes 8-bit sRGB of any, whatever its colours were */
            main.colour.icc = NULL, main.colour.icc_size = 0;
            main.colour.primaries = 1, main.colour.transfer = 13;
            main.codec.depth = 8;
        }
        CFStringRef key = avis ? kCGImagePropertyAVISDictionary : kCGImagePropertyHEICSDictionary;
        int turn = main.turn.orientation();
        bool sized = still >= 0 && file.items[still].has_size;
        size_t tile_w = sized ? file.items[still].cw : main.w, tile_h = sized ? file.items[still].ch : main.h;
        IIODict c, seq, name;
        CFMutableArrayRef list = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
        for (size_t i = 0; i < main.samples.size(); i++) {
            double delay = main.samples[i].delay / main.timescale;
            IIODict d, times, info;
            describe_image(d, main.colour, main.codec, has_alpha, turn, main.w, main.h, i ? info : name);
            if (!i)
                d.b(kCGImagePropertyPrimaryImage, true);
            info.f64(kCGImagePropertyHEICSDelayTime, delay);
            CFDictionaryRemoveValue(info.d, kCGImagePropertyNamedColorSpace);
            CFArrayAppendValue(list, info.d);
            times.f64(kCGImagePropertyHEICSDelayTime, delay < 0.1 ? 0.1 : delay);
            times.f64(kCGImagePropertyHEICSUnclampedDelayTime, delay);
            d.sub(key, times);
            IIOBlocks none;
            none.tiff = true;
            add_metadata(d, none, turn, i ? 0 : tile_w, i ? 0 : tile_h);
            add_frame(d, turn, final);
        }
        seq.b(kCanAnimate, true);
        seq.i32(kCGImagePropertyHEICSCanvasPixelWidth, (int32_t)main.w);
        seq.i32(kCGImagePropertyHEICSCanvasPixelHeight, (int32_t)main.h);
        seq.set(kCGImagePropertyHEICSFrameInfoArray, list);
        seq.i32(kCGImagePropertyHEICSLoopCount, main.loops);
        CFTypeRef cs = CFDictionaryGetValue(name.d, kCGImagePropertyNamedColorSpace);
        if (cs)
            seq.set(kCGImagePropertyNamedColorSpace, CFRetain(cs));
        c.sub(key, seq);
        container = c.copy();
        tracks.push_back(std::move(main));
        if (has_alpha)
            tracks.push_back(std::move(alpha));
    }
};

} // namespace

/* Apple goes by the main brand, and for any other by the ones the file says it is compatible with. */
IIOHEIFType
IIOHEIFSniff(const uint8_t *p, size_t n)
{
    if (n < 64 || memcmp(p + 4, "ftyp", 4))
        return kIIONotHEIF;
    Bytes b;
    b.p = p, b.n = n;
    size_t size = b.u32();
    b.skip(4);
    uint32_t brand = b.u32();
    b.skip(4);
    switch (brand) {
    case fourcc("avif"): return kIIOAVIF;
    case fourcc("avis"): return kIIOAVIS;
    case fourcc("heic"):
    case fourcc("heix"): return kIIOHEIC;
    case fourcc("msf1"): return kIIOHEICS;
    case fourcc("avci"): return kIIOAVCI;
    }
    IIOHEIFType type = brand == fourcc("mif1") ? kIIOHEIF : kIIONotHEIF;
    while (b.o + 4 <= size && b.left() >= 4) {
        uint32_t also = b.u32();
        if (also == fourcc("heic"))
            return kIIOHEIC;
        if (also == fourcc("mif1"))
            type = kIIOHEIF;
    }
    return type;
}

IIOCodec *
IIOCodecCreateHEIF(IIOHEIFType type)
{
    return new HEIFCodec(type);
}
