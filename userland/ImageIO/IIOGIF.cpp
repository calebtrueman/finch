/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The GIF encoder (CGImageDestination). Its palettes are Apple's: colours are
 * averaged in cells of the 5-bit-per-channel cube, at most 254 of them beside
 * the black and the white every palette has, split further by median cut only
 * when an image has more; alpha below a quarter is transparent; nothing is
 * dithered. Frames share one palette unless the properties ask for their own,
 * are scaled to the largest frame, and store only the rectangle that changed
 * when none of them has alpha. A gray or indexed image alone keeps its own
 * colours exactly.
 */
#include "ImageIOInternal.h"
#include <math.h>
#include <algorithm>
#include <memory>

namespace {

enum { kCells = 1 << 15, kMaxColors = 254, kTransparentAlpha = 64 };

int
cell_of(const uint8_t *p)
{
    return (p[0] >> 3) << 10 | (p[1] >> 3) << 5 | p[2] >> 3;
}

bool
has_alpha(CGImageRef im)
{
    CGImageAlphaInfo a = CGImageGetAlphaInfo(im);
    return a != kCGImageAlphaNone && a != kCGImageAlphaNoneSkipFirst && a != kCGImageAlphaNoneSkipLast;
}

/*
 * An image drawn into a w x h sRGB canvas, as unpremultiplied RGBA with alpha
 * 0 or 255. Gray with alpha is Apple's oddity: transparent below a half, and
 * its levels stay premultiplied.
 */
bool
render(CGImageRef im, size_t w, size_t h, std::vector<uint8_t> &out)
{
    CGColorSpaceRef srgb = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGColorSpaceRef space = CGImageGetColorSpace(im);
    CGImageRef use = CGImageRetain(im);
    /* gray levels stay as they are, whatever sRGB would make of gamma 2.2 */
    CFStringRef name = space ? CGColorSpaceGetName(space) : NULL;
    bool premultiplied = space && CGColorSpaceGetModel(space) == kCGColorSpaceModelMonochrome && has_alpha(im);
    if (name && (CFEqual(name, kCGColorSpaceGenericGrayGamma2_2) || CFEqual(name, kCGColorSpaceExtendedGray))) {
        IIOFloatImage f;
        if (IIOReadImage(im, f) && f.n == 1) {
            IIOPixels px;
            px.alloc(f.w, f.h, 8, 32);
            for (size_t i = 0; i < f.w * f.h; i++) {
                double v = f.px[2 * i];
                uint8_t g = (uint8_t)lround((v < 0 ? 0 : v > 1 ? 1 : v) * 255);
                uint8_t *q = &px.data[4 * i];
                q[0] = q[1] = q[2] = g;
                q[3] = (uint8_t)lround(f.px[2 * i + 1] * 255);
            }
            px.info = kCGImageAlphaLast;
            px.set_space(CGColorSpaceRetain(srgb));
            CGImageRef rgb = px.image();
            if (rgb) {
                CGImageRelease(use);
                use = rgb;
            }
        }
    }
    out.assign(w * h * 4, 0);
    CGContextRef c = CGBitmapContextCreate(out.data(), w, h, 8, w * 4, srgb, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(srgb);
    if (!c) {
        CGImageRelease(use);
        return false;
    }
    CGContextSetBlendMode(c, kCGBlendModeCopy);
    bool same = CGImageGetWidth(use) == w && CGImageGetHeight(use) == h;
    CGContextSetInterpolationQuality(c, same ? kCGInterpolationNone : kCGInterpolationHigh);
    CGContextDrawImage(c, CGRectMake(0, 0, (CGFloat)w, (CGFloat)h), use);
    CGContextRelease(c);
    CGImageRelease(use);
    for (size_t i = 0; i < w * h; i++) {
        uint8_t *p = &out[4 * i];
        unsigned a = p[3];
        if (a < (premultiplied ? 128 : kTransparentAlpha)) {
            memset(p, 0, 4);
            continue;
        }
        if (a < 255 && !premultiplied)
            for (int k = 0; k < 3; k++) {
                unsigned v = (p[k] * 255 + a / 2) / a;
                p[k] = (uint8_t)(v > 255 ? 255 : v);
            }
        p[3] = 255;
    }
    return true;
}

struct Palette {
    std::vector<uint8_t> rgb;     /* 3 bytes a colour, a power of two of them */
    std::vector<int16_t> index;   /* by cell, -1 for a cell no pixel fell in */
    int transparent = -1;
    int bits = 1;                 /* the table has 2^bits colours */
    bool exact = false;           /* a caller's table: the nearest colour, not the cell's */

    mutable uint32_t last = UINT32_MAX;
    mutable int last_index = 0;

    void finish(bool alpha)
    {
        size_t n = rgb.size() / 3;
        if (alpha)
            transparent = (int)n++;
        bits = 1;
        while ((1u << bits) < n)
            bits++;
        rgb.resize((size_t)3 << bits, 0);
    }
    int nearest(const uint8_t *p) const
    {
        int best = 0, distance = INT32_MAX;
        for (size_t i = 0; i < rgb.size() / 3; i++) {
            int d = 0;
            for (int k = 0; k < 3; k++)
                d += (rgb[3 * i + k] - p[k]) * (rgb[3 * i + k] - p[k]);
            if ((int)i != transparent && d < distance)
                best = (int)i, distance = d;
        }
        return best;
    }
    int of(const uint8_t *p) const
    {
        if (!p[3])
            return transparent;
        if (!exact)
            return index[cell_of(p)];
        uint32_t c = (uint32_t)p[0] << 16 | (uint32_t)p[1] << 8 | p[2];
        if (c != last)
            last = c, last_index = nearest(p);
        return last_index;
    }
};

struct Cell {
    int id;
    uint64_t count, sum[3];
    int level(int axis) const { return id >> (10 - 5 * axis) & 31; }
};

struct Box {
    size_t from, to;
    uint64_t count;
    int axis, extent;
};

void
measure(const std::vector<Cell> &cells, Box &b)
{
    int lo[3] = {31, 31, 31}, hi[3] = {0, 0, 0};
    b.count = 0;
    for (size_t i = b.from; i < b.to; i++) {
        b.count += cells[i].count;
        for (int k = 0; k < 3; k++)
            lo[k] = std::min(lo[k], cells[i].level(k)), hi[k] = std::max(hi[k], cells[i].level(k));
    }
    b.axis = 0, b.extent = -1;
    for (int k : {1, 0, 2})  /* green first among equals: the eye sees it best */
        if (hi[k] - lo[k] > b.extent)
            b.axis = k, b.extent = hi[k] - lo[k];
}

void
make_palette(const std::vector<const std::vector<uint8_t> *> &frames, bool alpha, Palette &out)
{
    std::vector<uint64_t> count(kCells), sum(3 * kCells);
    for (const std::vector<uint8_t> *f : frames)
        for (size_t i = 0; i < f->size(); i += 4) {
            const uint8_t *p = f->data() + i;
            if (!p[3])
                continue;
            int c = cell_of(p);
            count[c]++;
            for (int k = 0; k < 3; k++)
                sum[3 * c + k] += p[k];
        }
    out.index.assign(kCells, -1);
    out.rgb = {0, 0, 0};
    out.index[0] = 0;
    std::vector<Cell> cells;
    for (int c = 1; c < kCells - 1; c++)
        if (count[c])
            cells.push_back({c, count[c], {sum[3 * c], sum[3 * c + 1], sum[3 * c + 2]}});
    std::vector<Box> boxes;
    size_t limit = kMaxColors - (alpha ? 1 : 0);
    if (cells.size() <= limit) {
        for (size_t i = 0; i < cells.size(); i++)
            boxes.push_back({i, i + 1, 0, 0, 0});
    } else {
        boxes.push_back({0, cells.size(), 0, 0, 0});
        measure(cells, boxes[0]);
        while (boxes.size() < limit) {
            size_t pick = 0;
            uint64_t weight = 0;
            for (size_t i = 0; i < boxes.size(); i++) {
                uint64_t w = boxes[i].count * (uint64_t)boxes[i].extent;
                if (w > weight)
                    pick = i, weight = w;
            }
            if (!weight)
                break;
            Box b = boxes[pick];
            std::stable_sort(cells.begin() + (long)b.from, cells.begin() + (long)b.to,
                             [&](const Cell &x, const Cell &y) { return x.level(b.axis) < y.level(b.axis); });
            uint64_t half = 0;
            size_t cut = b.from;
            while (cut < b.to && half * 2 < b.count)
                half += cells[cut++].count;
            /* cells of one level stay together, and neither side is empty */
            while (cut < b.to && cut > b.from && cells[cut].level(b.axis) == cells[cut - 1].level(b.axis))
                cut++;
            if (cut >= b.to) {
                cut = b.to - 1;
                while (cut > b.from && cells[cut].level(b.axis) == cells[cut - 1].level(b.axis))
                    cut--;
            }
            Box left = {b.from, cut, 0, 0, 0}, right = {cut, b.to, 0, 0, 0};
            measure(cells, left);
            measure(cells, right);
            boxes[pick] = left;
            boxes.push_back(right);
        }
    }
    for (const Box &b : boxes) {
        uint64_t n = 0, s[3] = {0, 0, 0};
        for (size_t i = b.from; i < b.to; i++) {
            n += cells[i].count;
            for (int k = 0; k < 3; k++)
                s[k] += cells[i].sum[k];
            out.index[cells[i].id] = (int16_t)(out.rgb.size() / 3);
        }
        for (int k = 0; k < 3; k++)
            out.rgb.push_back((uint8_t)((2 * s[k] + n) / (2 * n)));
    }
    out.index[kCells - 1] = (int16_t)(out.rgb.size() / 3);
    out.rgb.insert(out.rgb.end(), {255, 255, 255});
    out.finish(alpha);
}

/* The colours of one image as they are, when a table holds them all. */
bool
exact_palette(const std::vector<uint8_t> &px, bool alpha, Palette &out)
{
    std::vector<uint32_t> seen;
    size_t limit = alpha ? 255 : 256;
    for (size_t i = 0; i < px.size(); i += 4) {
        uint32_t c = (uint32_t)px[i] << 16 | (uint32_t)px[i + 1] << 8 | px[i + 2];
        if (!px[i + 3] || (!seen.empty() && seen.back() == c))
            continue;
        auto at = std::lower_bound(seen.begin(), seen.end(), c);
        if (at != seen.end() && *at == c)
            continue;
        if (seen.size() == limit)
            return false;
        seen.insert(at, c);
    }
    for (uint32_t c : seen)
        out.rgb.insert(out.rgb.end(), {(uint8_t)(c >> 16), (uint8_t)(c >> 8), (uint8_t)c});
    out.exact = true;
    out.finish(alpha);
    return true;
}

void
put16(std::vector<uint8_t> &out, size_t v)
{
    out.push_back((uint8_t)v);
    out.push_back((uint8_t)(v >> 8));
}

void
sub_blocks(std::vector<uint8_t> &out, const uint8_t *p, size_t n)
{
    while (n) {
        size_t k = std::min<size_t>(n, 255);
        out.push_back((uint8_t)k);
        out.insert(out.end(), p, p + k);
        p += k, n -= k;
    }
    out.push_back(0);
}

/* GIF's LZW: codes grow from min + 1 to 12 bits, then the table is cleared. */
void
lzw(std::vector<uint8_t> &out, const std::vector<uint8_t> &px, int min)
{
    std::vector<uint8_t> data;
    uint32_t acc = 0;
    int held = 0, size = min + 1;
    auto put = [&](unsigned code) {
        acc |= code << held;
        for (held += size; held >= 8; held -= 8, acc >>= 8)
            data.push_back((uint8_t)acc);
    };
    const unsigned clear = 1u << min, end = clear + 1;
    std::vector<int16_t> child(4096 * 256);  /* [code << 8 | next pixel] */
    std::fill(child.begin(), child.end(), (int16_t)-1);
    unsigned next = end + 1;
    put(clear);
    unsigned code = px[0];
    for (size_t i = 1; i < px.size(); i++) {
        int16_t &c = child[code << 8 | px[i]];
        if (c >= 0) {
            code = (unsigned)c;
            continue;
        }
        put(code);
        if (next < 4096) {
            if (next == (1u << size))
                size++;
            c = (int16_t)next++;
        } else {
            put(clear);
            std::fill(child.begin(), child.end(), (int16_t)-1);
            size = min + 1, next = end + 1;
        }
        code = px[i];
    }
    put(code);
    if (next == (1u << size) && size < 12)
        size++;
    put(end);
    if (held)
        data.push_back((uint8_t)acc);
    out.push_back((uint8_t)min);
    sub_blocks(out, data.data(), data.size());
}

} // namespace

bool
IIOEncodeGIF(const std::vector<CGImageRef> &images, const std::vector<IIOGIFFrame> &frames, int loops, bool shared,
             std::vector<uint8_t> &out)
{
    size_t w = 0, h = 0, n = images.size();
    for (CGImageRef im : images)
        w = std::max(w, CGImageGetWidth(im)), h = std::max(h, CGImageGetHeight(im));
    if (!n || !w || !h || w > 0xffff || h > 0xffff || (uint64_t)w * h > (1u << 28))
        return false;
    std::vector<std::vector<uint8_t>> canvas(n);
    CGColorSpaceRef space = CGImageGetColorSpace(images[0]);
    CGColorSpaceModel model = space ? CGColorSpaceGetModel(space) : kCGColorSpaceModelUnknown;
    bool own = n == 1 && (model == kCGColorSpaceModelMonochrome || model == kCGColorSpaceModelIndexed);
    bool alpha = n == 1 && model == kCGColorSpaceModelIndexed;
    for (size_t i = 0; i < n; i++) {
        if (!render(images[i], w, h, canvas[i]))
            return false;
        alpha |= has_alpha(images[i]);
    }

    std::vector<Palette> palettes(n);
    size_t made = shared ? 1 : n;
    for (size_t i = 0; i < made; i++) {
        CFDataRef map = frames[i].colors;
        CFIndex len = map ? CFDataGetLength(map) : 0;
        if (len >= 3 && len % 3 == 0 && len <= (alpha || (n > 1 && shared) ? 765 : 768)) {
            palettes[i].rgb.assign(CFDataGetBytePtr(map), CFDataGetBytePtr(map) + len);
            palettes[i].exact = true;
            palettes[i].finish(alpha || (n > 1 && shared));
            continue;
        }
        if (own && exact_palette(canvas[0], alpha, palettes[0]))
            continue;
        if (own && !has_alpha(images[0]) && exact_palette(canvas[0], false, palettes[0])) {
            alpha = false;  /* 256 indexed colours leave no room for the transparent one */
            continue;
        }
        std::vector<const std::vector<uint8_t> *> from;
        for (size_t k = i; k < (shared ? n : i + 1); k++)
            from.push_back(&canvas[k]);
        make_palette(from, alpha || (n > 1 && shared), palettes[i]);
    }

    out = {'G', 'I', 'F', '8', '9', 'a'};
    put16(out, w);
    put16(out, h);
    const Palette &global = palettes[0];
    out.push_back((uint8_t)(0x80 | (global.bits - 1) << 4 | (global.bits - 1)));
    out.push_back(0);
    out.push_back(0);
    out.insert(out.end(), global.rgb.begin(), global.rgb.end());
    if (loops >= 0 && loops != 1) {
        size_t repeats = loops ? std::min(loops - 1, 0xffff) : 0;
        out.insert(out.end(), {0x21, 0xff, 11, 'N', 'E', 'T', 'S', 'C', 'A', 'P', 'E', '2', '.', '0', 3, 1});
        put16(out, repeats);
        out.push_back(0);
    }
    std::vector<uint8_t> px;
    for (size_t i = 0; i < n; i++) {
        const Palette &pal = shared ? global : palettes[i];
        size_t x0 = 0, y0 = 0, x1 = w, y1 = h;
        if (i && !alpha) {
            /* what differs from the frame before; a pixel when nothing does */
            x0 = w, y0 = h, x1 = y1 = 0;
            const Palette &before = shared ? global : palettes[i - 1];
            for (size_t y = 0; y < h; y++)
                for (size_t x = 0; x < w; x++) {
                    size_t at = 4 * (y * w + x);
                    if (!memcmp(&pal.rgb[3 * (size_t)pal.of(&canvas[i][at])], &before.rgb[3 * (size_t)before.of(&canvas[i - 1][at])], 3))
                        continue;
                    x0 = std::min(x0, x), x1 = std::max(x1, x + 1);
                    y0 = std::min(y0, y), y1 = std::max(y1, y + 1);
                }
            if (x0 >= x1)
                x0 = y0 = 0, x1 = y1 = 1;
        }
        bool clear = pal.transparent >= 0;
        int disposal = alpha ? 2 : 1;
        out.insert(out.end(), {0x21, 0xf9, 4, (uint8_t)(disposal << 2 | (clear ? 1 : 0))});
        double hundredths = frames[i].delay > 0 ? round(frames[i].delay * 100) : 0;
        put16(out, (size_t)std::min(hundredths, 65535.0));
        out.push_back(clear ? (uint8_t)pal.transparent : 0);
        out.push_back(0);
        const std::string &xmp = frames[i].xmp;
        if (!xmp.empty()) {
            /* in ordinary sub-blocks, as Apple writes it, not as the bare
             * packet and "magic trailer" Adobe's specification describes */
            out.insert(out.end(), {0x21, 0xff, 11, 'X', 'M', 'P', ' ', 'D', 'a', 't', 'a', 'X', 'M', 'P'});
            sub_blocks(out, (const uint8_t *)xmp.data(), xmp.size());
        }
        out.push_back(0x2c);
        put16(out, x0);
        put16(out, y0);
        put16(out, x1 - x0);
        put16(out, y1 - y0);
        bool local = i && !shared;
        out.push_back(local ? (uint8_t)(0x80 | (pal.bits - 1)) : 0);
        if (local)
            out.insert(out.end(), pal.rgb.begin(), pal.rgb.end());
        px.clear();
        for (size_t y = y0; y < y1; y++)
            for (size_t x = x0; x < x1; x++)
                px.push_back((uint8_t)pal.of(&canvas[i][4 * (y * w + x)]));
        lzw(out, px, std::max(pal.bits, 2));
    }
    out.push_back(0x3b);
    return true;
}
