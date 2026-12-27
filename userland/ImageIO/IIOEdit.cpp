/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * New metadata in a file whose image stays as it is, byte for byte: what
 * CGImageDestinationCopyImageSource does for JPEG, PNG and TIFF. The old
 * EXIF, XMP, IPTC and text go; everything else in the file is copied.
 */
#include "IIOMetadata.h"
#include <algorithm>
#include <string.h>
#include <zlib.h>

namespace {

struct Order {
    bool little;
    uint32_t u16(const uint8_t *p) const { return little ? p[0] | p[1] << 8 : p[0] << 8 | p[1]; }
    uint32_t u32(const uint8_t *p) const
    {
        return little ? u16(p) | u16(p + 2) << 16 : u16(p) << 16 | u16(p + 2);
    }
    void put(std::vector<uint8_t> &b, uint32_t v, int bytes) const
    {
        for (int i = 0; i < bytes; i++)
            b.push_back((uint8_t)(v >> 8 * (little ? i : bytes - 1 - i)));
    }
};

size_t
value_size(uint32_t type)
{
    static const uint8_t sizes[] = {0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8, 4};
    return type < sizeof sizes ? sizes[type] : 0;
}

void
be32(std::vector<uint8_t> &b, size_t v)
{
    Order{false}.put(b, (uint32_t)v, 4);
}

/* ---- JPEG ------------------------------------------------------------------ */

void
segment(std::vector<uint8_t> &out, uint8_t marker, const char *name, size_t name_length, const uint8_t *p, size_t n)
{
    if (!n || n + name_length > 65533)  /* no room in one segment */
        return;
    out.push_back(0xff), out.push_back(marker);
    Order{false}.put(out, (uint32_t)(n + name_length + 2), 2);
    out.insert(out.end(), name, name + name_length);
    out.insert(out.end(), p, p + n);
}

bool
edit_jpeg(const uint8_t *p, size_t n, const IIOWriteBlocks &b, std::vector<uint8_t> &out)
{
    std::vector<uint8_t> made, kept;
    std::vector<uint8_t> exif = IIOWriteExif(b, 0, 0, false);
    segment(made, 0xe1, "Exif\0", 6, exif.data(), exif.size());
    segment(made, 0xe1, "http://ns.adobe.com/xap/1.0/", 29, (const uint8_t *)b.xmp.data(), b.xmp.size());
    if (!b.iptc.empty()) {
        std::vector<uint8_t> photoshop = IIOWritePhotoshop(b.iptc);
        segment(made, 0xed, "Photoshop 3.0", 14, photoshop.data(), photoshop.size());
    }
    if (n < 4 || p[0] != 0xff || p[1] != 0xd8)
        return false;
    out.assign(p, p + 2);
    size_t at = 2;
    bool first = true;
    while (at + 4 <= n) {
        if (p[at] != 0xff)
            return false;
        uint8_t marker = p[at + 1];
        if (marker == 0xff) {  /* fill */
            at++;
            continue;
        }
        if (marker == 0xda || marker == 0xd9)
            break;
        size_t length = (size_t)p[at + 2] << 8 | p[at + 3];
        if (length < 2 || length + 2 > n - at)
            return false;
        const uint8_t *d = p + at + 4;
        size_t dn = length - 2;
        auto named = [&](const char *name, size_t k) { return dn >= k && !memcmp(d, name, k); };
        bool ours = (marker == 0xe1 && (named("Exif\0", 6) || named("http://ns.adobe.com/xap/1.0/", 29) ||
                                        named("http://ns.adobe.com/xmp/extension/", 35))) ||
                    (marker == 0xed && named("Photoshop 3.0", 14));
        if (first && marker != 0xe0)  /* JFIF's comes before them */
            out.insert(out.end(), made.begin(), made.end()), first = false;
        if (!ours)
            out.insert(out.end(), p + at, p + at + 2 + length);
        at += 2 + length;
    }
    if (first)
        out.insert(out.end(), made.begin(), made.end());
    out.insert(out.end(), p + at, p + n);
    return at < n;
}

/* ---- PNG ------------------------------------------------------------------- */

void
chunk(std::vector<uint8_t> &out, const char *type, const std::vector<uint8_t> &d)
{
    be32(out, d.size());
    size_t at = out.size();
    out.insert(out.end(), type, type + 4);
    out.insert(out.end(), d.begin(), d.end());
    be32(out, crc32(0, &out[at], (uInt)(out.size() - at)));
}

void
text_chunk(std::vector<uint8_t> &out, const std::string &keyword, const std::string &s)
{
    std::vector<uint8_t> d(keyword.begin(), keyword.end());
    d.insert(d.end(), 5, 0);  /* not compressed; no language or translated keyword */
    d.insert(d.end(), s.begin(), s.end());
    chunk(out, "iTXt", d);
}

bool
edit_png(const uint8_t *p, size_t n, const IIOWriteBlocks &b, std::vector<uint8_t> &out)
{
    if (n < 8 + 25)
        return false;
    out.assign(p, p + 8);
    size_t at = 8;
    bool made = false;
    while (n - at >= 12) {
        size_t length = Order{false}.u32(p + at);
        if (length > n - at - 12)
            break;
        const char *type = (const char *)p + at + 4;
        const uint8_t *d = p + at + 8;
        auto is = [&](const char *t) { return !memcmp(type, t, 4); };
        bool ours = is("eXIf");
        if (is("tEXt") || is("zTXt") || is("iTXt")) {
            std::string keyword((const char *)d, strnlen((const char *)d, length));
            ours = keyword == "XML:com.adobe.xmp";
            for (const char *k : {"Author", "Comment", "Copyright", "CreationTime", "Description", "Disclaimer", "ModificationTime",
                                  "Software", "Source", "Title", "Warning"})
                ours |= keyword == k;
        }
        if (is("IDAT") && !made) {
            std::vector<uint8_t> exif = IIOWriteExif(b, 0, 0, false);
            if (!exif.empty())
                chunk(out, "eXIf", exif);
            if (!b.xmp.empty())
                text_chunk(out, "XML:com.adobe.xmp", b.xmp);
            for (const auto &t : b.text)
                text_chunk(out, t.first, t.second);
            made = true;
        }
        if (!ours)
            out.insert(out.end(), p + at, p + at + 12 + length);
        at += 12 + length;
    }
    out.insert(out.end(), p + at, p + n);
    return made;
}

/* ---- TIFF ------------------------------------------------------------------ */

/* An IFD whose values are in the file's byte order; `next` is what follows it. */
void
write_ifd(std::vector<uint8_t> &out, std::vector<IIOEntry> entries, uint32_t next, Order o)
{
    std::stable_sort(entries.begin(), entries.end(), [](const IIOEntry &a, const IIOEntry &b) { return a.tag < b.tag; });
    size_t data = out.size() + 2 + 12 * entries.size() + 4;
    std::vector<uint8_t> values;
    o.put(out, (uint32_t)entries.size(), 2);
    for (const IIOEntry &e : entries) {
        o.put(out, e.tag, 2), o.put(out, e.type, 2), o.put(out, e.count, 4);
        if (e.value.size() <= 4) {
            out.insert(out.end(), e.value.begin(), e.value.end());
            out.insert(out.end(), 4 - e.value.size(), 0);
        } else {
            o.put(out, (uint32_t)(data + values.size()), 4);
            values.insert(values.end(), e.value.begin(), e.value.end());
            values.resize((values.size() + 1) & ~(size_t)1);
        }
    }
    o.put(out, next, 4);
    out.insert(out.end(), values.begin(), values.end());
}

/* Big-endian entries in the file's order. */
std::vector<IIOEntry>
ordered(std::vector<IIOEntry> entries, Order o)
{
    if (o.little)
        for (IIOEntry &e : entries) {
            size_t unit = value_size(e.type);
            if (unit == 8 && (e.type == 5 || e.type == 10))  /* two longs */
                unit = 4;
            for (size_t i = 0; unit > 1 && i + unit <= e.value.size(); i += unit)
                std::reverse(e.value.begin() + (ptrdiff_t)i, e.value.begin() + (ptrdiff_t)(i + unit));
        }
    return entries;
}

bool
edit_tiff(const uint8_t *p, size_t n, const IIOWriteBlocks &b, std::vector<uint8_t> &out)
{
    if (n < 8 || n > 0xf0000000 || (memcmp(p, "II*\0", 4) && memcmp(p, "MM\0*", 4)))  /* no BigTIFF */
        return false;
    Order o = {p[0] == 'I'};
    size_t at = o.u32(p + 4);
    if (at < 8 || at > n - 2)
        return false;
    size_t count = o.u16(p + at);
    if (count * 12 + 6 > n - at)
        return false;
    std::vector<IIOEntry> entries;
    for (size_t i = 0; i < count; i++) {
        const uint8_t *e = p + at + 2 + 12 * i;
        IIOEntry one = {(uint16_t)o.u16(e), (uint16_t)o.u16(e + 2), o.u32(e + 4), {}};
        size_t unit = value_size(one.type);
        bool ours = false;  /* what the new metadata stands for */
        for (uint32_t t : {0x10d, 0x10e, 0x10f, 0x110, 0x112, 0x131, 0x132, 0x13b, 0x13c, 700, 0x8298, 33723, 34377, 0x8769, 0x8825})
            ours |= one.tag == t;
        if (ours)
            continue;
        if (!unit || one.count > n / unit)
            return false;
        size_t size = unit * one.count, from = size <= 4 ? (size_t)(e + 8 - p) : o.u32(e + 8);
        if (from > n || size > n - from)
            return false;
        one.value.assign(p + from, p + from + size);
        entries.push_back(one);
    }
    uint32_t next = o.u32(p + at + 2 + 12 * count);
    std::vector<IIOEntry> made;
    for (const IIOEntry &e : b.tiff)
        if (e.tag != 0x103 && e.tag != 0x106 && e.tag != 0x142 && e.tag != 0x143)  /* how the pixels are stored */
            made.push_back(e);
    if (!b.xmp.empty())
        made.push_back({700, 1, (uint32_t)b.xmp.size(), {b.xmp.begin(), b.xmp.end()}});
    if (!b.iptc.empty())
        made.push_back({33723, 7, (uint32_t)b.iptc.size(), b.iptc});
    out.assign(p, p + n);
    out.resize((out.size() + 1) & ~(size_t)1);
    for (int k = 0; k < 2; k++) {
        const std::vector<IIOEntry> &sub = k ? b.gps : b.exif;
        if (sub.empty())
            continue;
        std::vector<uint8_t> where;
        be32(where, out.size());
        made.push_back({(uint16_t)(k ? 0x8825 : 0x8769), 4, 1, where});
        write_ifd(out, ordered(sub, o), 0, o);
    }
    made = ordered(made, o);
    for (const IIOEntry &e : entries)
        if (std::none_of(made.begin(), made.end(), [&](const IIOEntry &m) { return m.tag == e.tag; }))
            made.push_back(e);
    std::vector<uint8_t> header;
    o.put(header, (uint32_t)out.size(), 4);
    std::copy(header.begin(), header.end(), out.begin() + 4);
    write_ifd(out, made, next, o);
    return true;
}

} // namespace

bool
IIOReplaceMetadata(const uint8_t *p, size_t n, IIOFormat format, const IIOWriteBlocks &blocks, std::vector<uint8_t> &out)
{
    switch (format) {
    case kIIOJPEG: return edit_jpeg(p, n, blocks, out);
    case kIIOPNG: return edit_png(p, n, blocks, out);
    case kIIOTIFF: return edit_tiff(p, n, blocks, out);
    case kIIOGIF: break;
    }
    return false;
}
