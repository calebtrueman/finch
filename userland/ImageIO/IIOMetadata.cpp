/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What a file says about its image, three ways: EXIF, XMP and IPTC. Reading,
 * all of them become one set of tags (EXIF first, then XMP, then IPTC or PNG
 * text for what is still missing), and the property dictionaries are those
 * tags again under other names, with EXIF's own values where it has them.
 */
#include "IIOMetadata.h"
#include <CommonCrypto/CommonDigest.h>
#include <algorithm>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

namespace {

enum Form : uint8_t {
    None,            /* only its name is known here */
    Ascii, Date, DateStamp, Comment,
    Short, Long, Byte, One, Shorts,
    Rational, SignedRational, Rationals,
    Coordinate, Time, Version, GPSVersion, Components,
    String, Strings, Int, Double, Ints, Doubles, List, Structure, IPTCDate, IPTCTime,
};

struct Property {
    const CFStringRef *key;
    const char *prefix, *name;
    Form form;
    uint16_t number;
};

#include "IIOMetadataTable.h"

struct Table {
    const CFStringRef *dictionary;
    const Property *first;
    size_t count;
    const Property *begin() const { return first; }
    const Property *end() const { return first + count; }
};

#define TABLE(dict, list) {&dict, list, sizeof list / sizeof *list}
const Table tiff_table = TABLE(kCGImagePropertyTIFFDictionary, tiff_properties);
const Table exif_table = TABLE(kCGImagePropertyExifDictionary, exif_properties);
const Table gps_table = TABLE(kCGImagePropertyGPSDictionary, gps_properties);
const Table aux_table = TABLE(kCGImagePropertyExifAuxDictionary, aux_properties);
const Table png_table = TABLE(kCGImagePropertyPNGDictionary, png_properties);
const Table iptc_table = TABLE(kCGImagePropertyIPTCDictionary, iptc_properties);

/* ---- small helpers ----------------------------------------------------------- */

bool
is_a(CFTypeRef v, CFTypeID type)
{
    return v && CFGetTypeID(v) == type;
}

bool is_string(CFTypeRef v) { return is_a(v, CFStringGetTypeID()); }
bool is_array(CFTypeRef v) { return is_a(v, CFArrayGetTypeID()); }
bool is_number(CFTypeRef v) { return is_a(v, CFNumberGetTypeID()) || is_a(v, CFBooleanGetTypeID()); }

CFStringRef
cfstring(const std::string &s, CFStringEncoding other = kCFStringEncodingISOLatin1)
{
    CFStringRef r = CFStringCreateWithBytes(NULL, (const UInt8 *)s.data(), (CFIndex)s.size(), kCFStringEncodingUTF8, false);
    return r ? r : CFStringCreateWithBytes(NULL, (const UInt8 *)s.data(), (CFIndex)s.size(), other, false);
}

double
number(CFTypeRef v)
{
    double d = 0;
    if (is_a(v, CFNumberGetTypeID()))
        CFNumberGetValue((CFNumberRef)v, kCFNumberFloat64Type, &d);
    else if (is_a(v, CFBooleanGetTypeID()))
        d = CFBooleanGetValue((CFBooleanRef)v);
    return isfinite(d) ? d : 0;
}

/* "28/10", "2.8" */
double
rational(const std::string &s)
{
    char *end;
    double n = strtod(s.c_str(), &end);
    if (*end == '/') {
        double d = strtod(end + 1, NULL);
        n = d ? n / d : 0;
    }
    return isfinite(n) ? n : 0;
}

int32_t
integer(const std::string &s)
{
    double d = rational(s);
    return d >= 2147483647.0 ? 2147483647 : d <= -2147483648.0 ? (int32_t)-2147483647 - 1 : (int32_t)d;
}

bool
digits(const std::string &s, size_t at, size_t n)
{
    if (at + n > s.size())
        return false;
    for (size_t i = at; i < at + n; i++)
        if (s[i] < '0' || s[i] > '9')
            return false;
    return true;
}

template <typename... Args>
std::string
format(const char *f, Args... args)
{
    char buf[256];
    int n = snprintf(buf, sizeof buf, f, args...);
    return std::string(buf, n < 0 ? 0 : std::min((size_t)n, sizeof buf - 1));
}

CFMutableArrayRef
array()
{
    return CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
}

void
append(CFMutableArrayRef a, CFTypeRef v)
{
    if (v) {
        CFArrayAppendValue(a, v);
        CFRelease(v);
    }
}

CFNumberRef
float32(double v)
{
    float f = (float)v;
    return CFNumberCreate(NULL, kCFNumberFloat32Type, &f);
}

/* ---- dates --------------------------------------------------------------------- */

/* 2020:01:02 03:04:05 to 2020-01-02T03:04:05, or "" if it is no date. */
std::string
iso_date(const std::string &s)
{
    if (s.size() < 19 || s[4] != ':' || s[7] != ':' || s[10] != ' ' || s[13] != ':' || s[16] != ':' || !digits(s, 0, 4) || !digits(s, 5, 2) || !digits(s, 8, 2) || !digits(s, 11, 2) || !digits(s, 14, 2) ||
        !digits(s, 17, 2))
        return "";
    return s.substr(0, 4) + "-" + s.substr(5, 2) + "-" + s.substr(8, 2) + "T" + s.substr(11, 8);
}

/* 2020-01-02T03:04:05.67+01:00 taken apart. */
struct ISODate {
    bool valid = false, time = false, seconds = false;
    std::string date, clock, fraction, zone;  /* 20200102, 030405, 67, +0100 */

    explicit ISODate(const std::string &s)
    {
        if (!digits(s, 0, 4) || s.size() < 10 || s[4] != '-' || !digits(s, 5, 2) || s[7] != '-' || !digits(s, 8, 2))
            return;
        valid = true;
        date = s.substr(0, 4) + s.substr(5, 2) + s.substr(8, 2);
        clock = "000000";
        if (s.size() < 16 || s[10] != 'T' || !digits(s, 11, 2) || s[13] != ':' || !digits(s, 14, 2))
            return;
        time = true;
        clock = s.substr(11, 2) + s.substr(14, 2) + "00";
        size_t at = 16;
        if (at < s.size() && s[at] == ':' && digits(s, 17, 2)) {
            seconds = true;
            clock.replace(4, 2, s, 17, 2);
            at = 19;
            if (at < s.size() && s[at] == '.')
                for (at++; digits(s, at, 1); at++)
                    fraction += s[at];
        }
        if (at < s.size() && s[at] == 'Z')
            zone = "+0000";
        else if (at < s.size() && (s[at] == '+' || s[at] == '-') && digits(s, at + 1, 2)) {
            size_t m = at + 3 < s.size() && s[at + 3] == ':' ? at + 4 : at + 3;
            zone = s.substr(at, 3) + (digits(s, m, 2) ? s.substr(m, 2) : "00");
        }
    }

    /* as EXIF has it; "" for what macOS leaves out: a time to the minute with no zone */
    std::string exif() const
    {
        if (!valid || (time && !seconds && zone.empty()))
            return "";
        return date.substr(0, 4) + ":" + date.substr(4, 2) + ":" + date.substr(6, 2) + " " + clock.substr(0, 2) + ":" +
               clock.substr(2, 2) + ":" + clock.substr(4, 2);
    }
};

/* IPTC's 20200102 and 030405+0100 as one ISO date. */
std::string
iptc_iso(const std::string &d, const std::string &t)
{
    if (d.size() < 8 || !digits(d, 0, 8))
        return "";
    std::string s = d.substr(0, 4) + "-" + d.substr(4, 2) + "-" + d.substr(6, 2);
    if (digits(t, 0, 6)) {
        s += "T" + t.substr(0, 2) + ":" + t.substr(2, 2) + ":" + t.substr(4, 2);
        if (t.size() >= 11 && (t[6] == '+' || t[6] == '-') && digits(t, 7, 4))
            s += t.substr(6, 3) + ":" + t.substr(9, 2);
    }
    return s;
}

/* ---- making tags ----------------------------------------------------------------- */

struct Tagger {
    CGMutableImageMetadataRef m;
    bool replace;

    /* a tag by known prefix; takes over the value's reference */
    void put(const char *prefix, const char *name, CFTypeRef value, CGImageMetadataType type = kCGImageMetadataTypeDefault)
    {
        if (!value)
            return;
        CFStringRef p = cfstring(prefix), n = cfstring(name);
        IIOMetadataPut(m, IIOTagCreate(IIOKnownNamespace(prefix), p, n, type, value, NULL), replace);
        CFRelease(p);
        CFRelease(n);
        CFRelease(value);
    }
    void text(const char *prefix, const char *name, const std::string &s) { put(prefix, name, cfstring(s)); }
    /* one text in the default language */
    void alternative(const char *prefix, const char *name, CFStringRef s)
    {
        if (!s)
            return;
        CFStringRef p = cfstring(prefix);
        CFMutableArrayRef a = array();
        append(a, IIOTagCreate(IIOKnownNamespace(prefix), p, CFSTR("[x-default]"), kCGImageMetadataTypeString, s, "x-default"));
        CFRelease(p);
        CFRelease(s);
        put(prefix, name, a, kCGImageMetadataTypeAlternateText);
    }
    /* text as its property has it in XMP: descriptions by language, creators in a list */
    void natural(const char *prefix, const char *name, CFStringRef s)
    {
        std::string pn = std::string(prefix) + ":" + name;
        if (pn == "dc:description" || pn == "dc:rights" || pn == "dc:title" || pn == "xmpRights:UsageTerms")
            return alternative(prefix, name, s);
        if (pn != "dc:creator")
            return put(prefix, name, s);
        CFArrayRef parts = CFStringCreateArrayBySeparatingStrings(NULL, s, CFSTR("; "));
        CFRelease(s);
        put(prefix, name, parts, kCGImageMetadataTypeArrayOrdered);
    }
};

/* ---- EXIF, read ---------------------------------------------------------------------- */

struct Reader {
    const uint8_t *p;
    size_t n;
    bool le;
    uint16_t u16(size_t o) const
    {
        return o > n || n - o < 2 ? 0 : le ? (uint16_t)(p[o] | p[o + 1] << 8) : (uint16_t)(p[o] << 8 | p[o + 1]);
    }
    uint32_t u32(size_t o) const
    {
        if (o > n || n - o < 4)
            return 0;
        return le ? (uint32_t)p[o] | (uint32_t)p[o + 1] << 8 | (uint32_t)p[o + 2] << 16 | (uint32_t)p[o + 3] << 24
                  : (uint32_t)p[o] << 24 | (uint32_t)p[o + 1] << 16 | (uint32_t)p[o + 2] << 8 | (uint32_t)p[o + 3];
    }
};

const uint8_t type_size[] = {0, 1, 1, 2, 4, 8, 1, 1, 2, 4, 8, 4, 8};

/* One IFD entry whose value lies within the file. */
struct Entry {
    const Reader *r;
    uint16_t tag, type;
    uint32_t count;
    size_t at;

    double value(uint32_t i = 0) const
    {
        size_t o = at + (size_t)i * type_size[type];
        switch (type) {
        case 1: case 7: return r->p[o];
        case 6: return (int8_t)r->p[o];
        case 3: return r->u16(o);
        case 8: return (int16_t)r->u16(o);
        case 4: return r->u32(o);
        case 9: return (int32_t)r->u32(o);
        case 5: { uint32_t d = r->u32(o + 4); return d ? (double)r->u32(o) / d : 0; }
        case 10: { int32_t d = (int32_t)r->u32(o + 4); return d ? (double)(int32_t)r->u32(o) / d : 0; }
        }
        return 0;
    }
    /* as XMP writes it: rationals unreduced */
    std::string text(uint32_t i = 0) const
    {
        size_t o = at + (size_t)i * type_size[type];
        if (type == 5)
            return format("%u/%u", r->u32(o), r->u32(o + 4));
        if (type == 10)
            return format("%d/%d", (int32_t)r->u32(o), (int32_t)r->u32(o + 4));
        return format("%.0f", value(i));
    }
    std::string bytes() const
    {
        const char *s = (const char *)r->p + at;
        return std::string(s, strnlen(s, count));
    }
    bool is(uint16_t t, uint32_t n) const { return type == t && count == n; }
    uint32_t items() const { return std::min(count, 256u); }
};

/* A comment after its eight bytes of character code. */
CFStringRef
copy_comment(const Entry &e)
{
    if (e.count < 8 || e.type != 7)
        return NULL;
    size_t len = e.count - 8;
    const uint8_t *s = e.r->p + e.at + 8;
    if (!memcmp(e.r->p + e.at, "UNICODE", 7)) {
        CFStringEncoding enc = e.r->le ? kCFStringEncodingUTF16LE : kCFStringEncodingUTF16BE;
        len &= ~(size_t)1;
        if (len >= 2 && ((s[0] == 0xfe && s[1] == 0xff) || (s[0] == 0xff && s[1] == 0xfe))) {
            enc = s[0] == 0xfe ? kCFStringEncodingUTF16BE : kCFStringEncodingUTF16LE;
            s += 2, len -= 2;
        }
        while (len && !s[len - 1] && !s[len - 2])
            len -= 2;
        return len ? CFStringCreateWithBytes(NULL, s, (CFIndex)len, enc, false) : NULL;
    }
    if (memcmp(e.r->p + e.at, "ASCII", 5))
        return NULL;
    while (len && (!s[len - 1] || s[len - 1] == ' '))
        len--;
    return len ? CFStringCreateWithBytes(NULL, s, (CFIndex)len, kCFStringEncodingISOLatin1, false) : NULL;
}

/* "0232" as (2, 3, 2) and "0220" as (2, 2). */
CFArrayRef
version_array(const std::string &v)
{
    if (!digits(v, 0, 4))
        return NULL;
    CFMutableArrayRef a = array();
    append(a, IIONumberI32((v[0] - '0') * 10 + v[1] - '0'));
    append(a, IIONumberI32(v[2] - '0'));
    if (v[3] != '0')
        append(a, IIONumberI32(v[3] - '0'));
    return a;
}

std::string
clock_text(double h, double m, double s, bool fraction)
{
    std::string t = format("%02d:%02d:%02d", (int)h, (int)m, (int)s);
    if (fraction && s != floor(s))
        t += format("%.6g", s - floor(s)).substr(1);
    return t;
}

/* What the entries of all three IFDs say together. */
struct ExifState {
    std::string subsec[3], gps_time, gps_date, coordinate[4], reference[4];
    std::string date[3];  /* modified, original, digitized; ISO */
};

/* An entry as a property and as a tag. */
void
take_entry(const Property &k, const Entry &e, IIODict &d, Tagger &tags, ExifState &state)
{
    CFStringRef key = *k.key;
    switch (k.form) {
    case Ascii:
    case DateStamp:
    case Date: {
        /* two have a length of their own: 32 digits, and an 8.3 file name */
        if (e.type != 2 || (k.number == 0xa420 && e.count != 33) || (k.number == 0xa004 && e.count != 13))
            return;
        std::string s = e.bytes();
        CFStringRef text = s.empty() ? NULL : CFStringCreateWithBytes(NULL, (const UInt8 *)s.data(), (CFIndex)s.size(), kCFStringEncodingUTF8, false);
        if (!text)
            return;
        CFRelease(text);
        if (k.form == Date) {
            std::string iso = iso_date(s);
            state.date[k.number == 0x9003 ? 1 : k.number == 0x9004 ? 2 : 0] = iso;
            if (!iso.empty())
                d.str(key, s.data(), 19);
            return;
        }
        if (k.form == DateStamp) {
            state.gps_date = s;
            return;
        }
        d.str(key, s.data(), s.size());
        if (k.number >= 0x9290 && k.number <= 0x9292)
            state.subsec[k.number - 0x9290] = s;
        if (k.key == &kCGImagePropertyGPSLatitudeRef || k.key == &kCGImagePropertyGPSLongitudeRef) {
            state.reference[k.number == 3] = s;  /* part of the coordinate's tag */
            return;
        }
        tags.natural(k.prefix, k.name, cfstring(s));
        return;
    }
    case Comment:
        if (CFStringRef s = copy_comment(e)) {
            CFRetain(s);
            d.set(key, s);
            tags.put(k.prefix, k.name, s);
        }
        return;
    case Short:
    case Long:
    case Byte:
    case One: {
        /* sizes come as either kind of integer; everything else in its own type only */
        bool size = k.number == 0xa002 || k.number == 0xa003 || k.number == 0x142 || k.number == 0x143;
        if (!e.is(k.form == Short ? 3 : k.form == Long ? 4 : k.form == Byte ? 1 : 7, 1) && !(size && e.is(3, 1)))
            return;
        d.i32(key, (int32_t)(int64_t)e.value());
        if (k.key == &kCGImagePropertyExifFlash) {
            unsigned f = (unsigned)e.value();
            const void *names[] = {CFSTR("Fired"), CFSTR("Return"), CFSTR("Mode"), CFSTR("Function"), CFSTR("RedEyeMode")};
            const void *values[] = {f & 1 ? CFSTR("True") : CFSTR("False"), cfstring(format("%u", f >> 1 & 3)),
                                    cfstring(format("%u", f >> 3 & 3)), f & 0x20 ? CFSTR("True") : CFSTR("False"),
                                    f & 0x40 ? CFSTR("True") : CFSTR("False")};
            tags.put(k.prefix, k.name, CFDictionaryCreate(NULL, names, values, 5, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks));
            CFRelease(values[1]);
            CFRelease(values[2]);
            return;
        }
        tags.text(k.key == &kCGImagePropertyExifCompositeImage ? "exifEX" : k.prefix, k.name, e.text());
        return;
    }
    case Rational:
    case SignedRational:
        if (!e.is(k.form == Rational ? 5 : 10, 1))
            return;
        d.f64(key, e.value());
        tags.text(k.prefix, k.name, e.text());
        return;
    case Shorts:
    case Components:
    case GPSVersion:
    case Rationals: {
        if (k.form == Shorts ? e.type != 3 : k.form == Rationals ? e.type != 5 : !e.is(k.form == Components ? 7 : 1, 4))
            return;
        CFMutableArrayRef values = array(), texts = array();
        std::string dotted;
        for (uint32_t i = 0; i < e.items(); i++) {
            append(values, k.form == Rationals ? float32(e.value(i)) : IIONumberI32((int32_t)(int64_t)e.value(i)));
            append(texts, cfstring(e.text(i)));
            dotted += (i ? "." : "") + e.text(i);
        }
        if (k.number == 0x8827 && e.count == 1)
            tags.text("exifEX", "PhotographicSensitivity", e.text());
        d.set(key, values);
        if (k.form == GPSVersion) {
            CFRelease(texts);
            tags.text(k.prefix, k.name, dotted);
        } else {
            tags.put(k.prefix, k.name, texts, kCGImageMetadataTypeArrayOrdered);
        }
        return;
    }
    case Version:
        if (e.is(7, 4)) {
            std::string v((const char *)e.r->p + e.at, 4);
            if (CFArrayRef a = version_array(v)) {
                d.set(key, a);
                tags.text(k.prefix, k.name, v);
            }
        }
        return;
    case Coordinate: {
        if (!e.is(5, 3))
            return;
        double part[3] = {e.value(0), e.value(1), e.value(2)};
        d.f64(key, part[0] + part[1] / 60 + part[2] / 3600);
        double degrees = floor(part[0]);
        std::string s = format("%.0f,%.6g", degrees, (part[0] - degrees) * 60 + part[1] + part[2] / 60);
        if (k.number > 4)
            tags.text(k.prefix, k.name, s);
        else
            state.coordinate[k.number == 4] = s;
        return;
    }
    case Time:
        if (e.is(5, 3) && e.value(0) < 24 && e.value(1) < 60 && e.value(2) < 61) {
            std::string t = clock_text(e.value(0), e.value(1), e.value(2), false);
            d.str(key, t.data(), t.size());
            state.gps_time = clock_text(e.value(0), e.value(1), e.value(2), true);
        }
        return;
    default:
        return;
    }
}

void
read_ifd(const Reader &r, size_t at, const Table &table, IIODict &d, Tagger &tags, ExifState &state, size_t *exif, size_t *gps)
{
    if (!at || at > r.n || r.n - at < 2)
        return;
    size_t count = r.u16(at);
    count = std::min(count, (r.n - at - 2) / 12);
    for (size_t i = 0; i < count; i++) {
        size_t o = at + 2 + 12 * i;
        Entry e = {&r, r.u16(o), r.u16(o + 2), r.u32(o + 4), o + 8};
        if (!e.type || e.type > 12 || !e.count)
            continue;
        size_t size = (size_t)type_size[e.type] * e.count;
        if (size > 4)
            e.at = r.u32(o + 8);
        if (e.at > r.n || size > r.n - e.at)
            continue;
        if (e.tag == 0x8769 && exif)
            *exif = r.u32(o + 8);
        else if (e.tag == 0x8825 && gps)
            *gps = r.u32(o + 8);
        for (const Property &k : table)
            if (k.number == e.tag) {
                take_entry(k, e, d, tags, state);
                break;
            }
    }
}

struct Dicts {
    IIODict tiff, exif, gps, aux, iptc;
};

void
read_exif(const uint8_t *p, size_t n, size_t ifd, Dicts &d, CGMutableImageMetadataRef m)
{
    if (n < 8 || !((p[0] == 'I' && p[1] == 'I') || (p[0] == 'M' && p[1] == 'M')))
        return;
    Reader r = {p, n, p[0] == 'I'};
    if (!ifd) {
        if (r.u16(2) != 42)
            return;
        ifd = r.u32(4);
    }
    Tagger tags = {m, false};
    ExifState s;
    size_t exif = 0, gps = 0;
    read_ifd(r, ifd, tiff_table, d.tiff, tags, s, &exif, &gps);
    read_ifd(r, exif, exif_table, d.exif, tags, s, NULL, NULL);
    read_ifd(r, gps, gps_table, d.gps, tags, s, NULL, NULL);

    static const char *const dates[][2] = {{"xmp", "ModifyDate"}, {"photoshop", "DateCreated"}, {"xmp", "CreateDate"}};
    for (int i = 0; i < 3; i++)
        if (!s.date[i].empty())
            tags.text(dates[i][0], dates[i][1],
                      s.date[i] + (digits(s.subsec[i], 0, s.subsec[i].size()) && !s.subsec[i].empty() ? "." + s.subsec[i] : ""));
    for (int i = 0; i < 2; i++)
        if (!s.coordinate[i].empty())
            tags.text("exif", i ? "GPSLongitude" : "GPSLatitude", s.coordinate[i] + s.reference[i]);
        else if (!s.reference[i].empty())
            tags.text("exif", i ? "GPSLongitudeRef" : "GPSLatitudeRef", s.reference[i]);
    if (!s.gps_time.empty()) {
        std::string day = "0000-00-00";
        if (digits(s.gps_date, 0, 4) && digits(s.gps_date, 5, 2) && digits(s.gps_date, 8, 2))
            day = s.gps_date.substr(0, 4) + "-" + s.gps_date.substr(5, 2) + "-" + s.gps_date.substr(8, 2);
        tags.text("exif", "GPSTimeStamp", day + "T" + s.gps_time + "+0000");
    }
}

/* ---- IPTC, read ------------------------------------------------------------------------- */

/* The data sets of record 2 as tags; when they were edited last, their dates replace EXIF's. */
void
read_iptc(const std::vector<uint8_t> &b, Tagger &tags, bool edited, CFMutableDictionaryRef exif)
{
    const uint8_t *p = b.data();
    size_t n = b.size();
    bool utf8 = false;
    std::vector<CFMutableArrayRef> values(256, NULL);
    for (size_t o = 0; n - o >= 5 && p[o] == 0x1c;) {
        uint8_t record = p[o + 1], set = p[o + 2];
        size_t len = (size_t)p[o + 3] << 8 | p[o + 4];
        o += 5;
        if (len & 0x8000 || len > n - o)
            break;
        if (record == 1 && set == 90 && len >= 3 && !memcmp(p + o, "\x1b%G", 3))
            utf8 = true;
        if (record == 2) {
            if (!values[set])
                values[set] = array();
            std::string s((const char *)p + o, len);
            append(values[set], cfstring(s, utf8 ? kCFStringEncodingISOLatin1 : kCFStringEncodingMacRoman));
        }
        o += len;
    }
    auto first = [&](int set) {
        return values[set] && CFArrayGetCount(values[set]) ? (CFStringRef)CFArrayGetValueAtIndex(values[set], 0) : NULL;
    };
    for (const Property &k : iptc_table) {
        if (!k.number)
            break;
        CFStringRef s = first(k.number);
        if (!s || !*k.prefix || k.number == 118)
            continue;
        if (k.form == IPTCTime)
            continue;
        if (k.form == IPTCDate) {
            CFStringRef t = first(k.number == 55 ? 60 : 63);
            std::string iso = iptc_iso(IIOUTF8(s), t ? IIOUTF8(t) : "");
            /* the same time as EXIF's adds its zone; another one counts when IPTC was edited last */
            CGImageMetadataTagRef old = IIOMetadataFind(tags.m, k.prefix, k.name);
            std::string was = old && IIOTagString(old) ? IIOUTF8(IIOTagString(old)) : "";
            bool same = iso.size() > 19 && was.size() >= 19 && !was.compare(0, 19, iso, 0, 19);
            Tagger over = {tags.m, true};
            if (same && ISODate(was).zone.empty()) {
                over.text(k.prefix, k.name, was + iso.substr(19));
            } else if (!iso.empty() && edited && !same) {
                over.text(k.prefix, k.name, iso);
                CFDictionaryRemoveValue(exif, k.number == 55 ? kCGImagePropertyExifDateTimeOriginal : kCGImagePropertyExifDateTimeDigitized);
            } else if (!iso.empty()) {
                tags.text(k.prefix, k.name, iso);
            }
            continue;
        }
        bool list = k.form == Strings && k.number != 4 && k.number != 85 && k.number != 122;
        if (list)
            tags.put(k.prefix, k.name, CFRetain(values[k.number]),
                     k.number < 45 ? kCGImageMetadataTypeArrayUnordered : kCGImageMetadataTypeArrayOrdered);
        else
            tags.natural(k.prefix, k.name, (CFStringRef)CFRetain(s));
        if (k.number == 105)
            tags.put("Iptc4xmpExt", "Headline", CFRetain(s));
    }
    tags.put("iio", "hasIIM", CFRetain(CFSTR("True")));
    for (CFMutableArrayRef a : values)
        if (a)
            CFRelease(a);
}

/* ---- tags to properties -------------------------------------------------------------------- */

std::string
item_text(CFTypeRef item)
{
    if (is_string(item))
        return IIOUTF8((CFStringRef)item);
    if (is_a(item, CGImageMetadataTagGetTypeID())) {
        CFStringRef s = IIOTagString((CGImageMetadataTagRef)item);
        return s ? IIOUTF8(s) : "";
    }
    if (is_number(item))
        return format("%.17g", number(item));
    return "";
}

/* Every text of an array tag, or a plain tag's one. */
std::vector<std::string>
texts(CGImageMetadataTagRef t)
{
    std::vector<std::string> out;
    if (is_array(t->value)) {
        for (CFIndex i = 0; i < CFArrayGetCount((CFArrayRef)t->value) && i < 4096; i++)
            out.push_back(item_text(CFArrayGetValueAtIndex((CFArrayRef)t->value, i)));
    } else if (CFStringRef s = IIOTagString(t)) {
        out.push_back(IIOUTF8(s));
    }
    return out;
}

/* A tag's tree as plain strings, arrays and dictionaries. */
CFTypeRef
copy_plain(CFTypeRef v, int depth = 0)
{
    if (is_a(v, CGImageMetadataTagGetTypeID()))
        v = ((CGImageMetadataTagRef)v)->value;
    if (!v || depth > 64)
        return NULL;
    if (is_array(v)) {
        CFMutableArrayRef a = array();
        for (CFIndex i = 0; i < CFArrayGetCount((CFArrayRef)v); i++)
            append(a, copy_plain(CFArrayGetValueAtIndex((CFArrayRef)v, i), depth + 1));
        return a;
    }
    if (is_a(v, CFDictionaryGetTypeID())) {
        CFIndex n = CFDictionaryGetCount((CFDictionaryRef)v);
        std::vector<const void *> keys((size_t)n), values((size_t)n);
        CFDictionaryGetKeysAndValues((CFDictionaryRef)v, keys.data(), values.data());
        CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
        for (CFIndex i = 0; i < n; i++)
            if (CFTypeRef c = copy_plain(values[(size_t)i], depth + 1)) {
                CFDictionarySetValue(d, keys[(size_t)i], c);
                CFRelease(c);
            }
        return d;
    }
    return CFRetain(v);
}

/* The value a property has for its tag, or NULL. */
CFTypeRef
copy_property(const Property &k, CGImageMetadataRef m, CGImageMetadataTagRef t)
{
    std::vector<std::string> all = texts(t);
    std::string s = IIOTagString(t) ? IIOUTF8(IIOTagString(t)) : "";
    switch (k.form) {
    case Ascii:
    case String:
    case Comment:
        if (k.key == &kCGImagePropertyTIFFArtist) {
            s.clear();
            for (const std::string &one : all)
                s += (s.empty() ? "" : "; ") + one;
        }
        return s.empty() ? NULL : cfstring(s);
    case Date: {
        s = ISODate(s).exif();
        return s.empty() ? NULL : cfstring(s);
    }
    case Short:
    case Long:
    case Byte:
    case One:
    case Int:
        if (k.key == &kCGImagePropertyExifFlash && is_a(t->value, CFDictionaryGetTypeID())) {
            auto field = [&](CFStringRef name) { return item_text(CFDictionaryGetValue((CFDictionaryRef)t->value, name)); };
            int f = !strcasecmp(field(CFSTR("Fired")).c_str(), "true");
            f |= (integer(field(CFSTR("Return"))) & 3) << 1 | (integer(field(CFSTR("Mode"))) & 3) << 3;
            f |= !strcasecmp(field(CFSTR("Function")).c_str(), "true") ? 0x20 : 0;
            f |= !strcasecmp(field(CFSTR("RedEyeMode")).c_str(), "true") ? 0x40 : 0;
            return IIONumberI32(f);
        }
        if (s.empty() || (k.form == Int && is_array(t->value)))
            return NULL;
        if (!strcmp(k.name, "LensID")) {
            int64_t id = strtoll(s.c_str(), NULL, 10);
            return CFNumberCreate(NULL, kCFNumberSInt64Type, &id);
        }
        return IIONumberI32(integer(s));
    case Rational:
    case SignedRational:
    case Double:
        if (k.form == Double && is_array(t->value))
            return NULL;
        return s.empty() ? NULL : IIONumberF64(rational(s));
    case Shorts:
        if (k.number == 0x8827)
            if (CGImageMetadataTagRef one = IIOMetadataFind(m, "exifEX", "PhotographicSensitivity"))
                all = texts(one);
        /* fall through */
    case Components:
    case Ints:
    case Rationals:
    case Doubles: {
        if (k.form == Doubles) {  /* lens information: numbers in one string */
            all.clear();
            for (size_t at = 0; at < s.size() && !is_array(t->value);) {
                size_t end = std::min(s.find(' ', at), s.size());
                all.push_back(s.substr(at, end - at));
                at = end + 1;
            }
        }
        all.erase(std::remove(all.begin(), all.end(), ""), all.end());
        if (all.empty())
            return NULL;
        CFMutableArrayRef a = array();
        for (const std::string &one : all)
            append(a, k.form == Rationals ? float32(rational(one)) : k.form == Doubles ? IIONumberF64(rational(one)) : IIONumberI32(integer(one)));
        return a;
    }
    case Version:
        return s.size() == 4 ? version_array(s) : NULL;
    case GPSVersion: {
        CFMutableArrayRef a = array();
        for (size_t at = 0; at < s.size() && CFArrayGetCount(a) < 4;) {
            append(a, IIONumberI32(atoi(s.c_str() + at)));
            size_t dot = s.find('.', at);
            at = dot == std::string::npos ? s.size() : dot + 1;
        }
        return a;
    }
    case Coordinate: {
        double part[3] = {0, 0, 0};
        const char *c = s.c_str();
        for (int i = 0; i < 3; i++) {
            char *end;
            part[i] = strtod(c, &end);
            if (end == c || !isfinite(part[i]))
                part[i] = 0;
            if (*end != ',')
                break;
            c = end + 1;
        }
        return s.empty() ? NULL : IIONumberF64(part[0] + part[1] / 60 + part[2] / 3600);
    }
    case Time: {
        ISODate d(s);
        return d.time ? cfstring(d.clock.substr(0, 2) + ":" + d.clock.substr(2, 2) + ":" + d.clock.substr(4, 2)) : NULL;
    }
    case DateStamp: {
        ISODate d(s);
        return d.valid ? cfstring(d.exif().substr(0, 10)) : NULL;
    }
    case IPTCDate: {
        ISODate d(s);
        return d.valid ? cfstring(d.date) : NULL;
    }
    case IPTCTime: {
        ISODate d(s);
        return d.time ? cfstring(d.clock + d.zone) : NULL;
    }
    case Strings: {
        all.erase(std::remove(all.begin(), all.end(), ""), all.end());
        if (all.empty())
            return NULL;
        CFMutableArrayRef a = array();
        for (const std::string &one : all)
            append(a, cfstring(one));
        return a;
    }
    case List:
        return is_array(t->value) ? copy_plain(t) : NULL;
    case Structure:
        return is_a(t->value, CFDictionaryGetTypeID()) ? copy_plain(t) : NULL;
    case None:
        break;
    }
    return NULL;
}

void
fill(IIODict &d, const Table &table, CGImageMetadataRef m, bool (*wanted)(const Property &) = NULL, bool replace = false)
{
    for (const Property &k : table) {
        if (!*k.prefix || (!replace && CFDictionaryContainsKey(d.d, *k.key)) || (wanted && !wanted(k)))
            continue;
        CGImageMetadataTagRef t = IIOMetadataFind(m, k.prefix, k.name);
        if (!t && k.key == &kCGImagePropertyExifCompositeImage)
            t = IIOMetadataFind(m, "exifEX", k.name);
        if (k.number == 105 && table.first == iptc_properties)
            if (CGImageMetadataTagRef headline = IIOMetadataFind(m, "Iptc4xmpExt", "Headline"))
                t = headline;
        if (!t)
            continue;
        d.set(*k.key, copy_property(k, m, t));
    }
}

/* The dictionaries of a set of tags; what EXIF gave itself is in them already. */
void
fill_all(Dicts &d, CGImageMetadataRef m, bool tiff = false)
{
    for (CFIndex i = 0; i < CFArrayGetCount(m->tags) && !tiff; i++)
        tiff = CFEqual(((CGImageMetadataTagRef)CFArrayGetValueAtIndex(m->tags, i))->prefix, CFSTR("tiff"));
    if (tiff) {
        fill(d.tiff, tiff_table, m);
    } else {
        /* the names TIFF shares with others don't make a TIFF dictionary, but the copyright does */
        CFDictionaryRemoveAllValues(d.tiff.d);
        fill(d.tiff, tiff_table, m, [](const Property &k) { return k.key == &kCGImagePropertyTIFFCopyright; });
    }
    fill(d.exif, exif_table, m);
    fill(d.gps, gps_table, m);
    static const struct {
        const char *name;
        const CFStringRef *ref;
        char positive, negative;
    } coordinates[] = {
        {"GPSLatitude", &kCGImagePropertyGPSLatitudeRef, 'N', 'S'}, {"GPSLongitude", &kCGImagePropertyGPSLongitudeRef, 'E', 'W'},
        {"GPSDestLatitude", &kCGImagePropertyGPSDestLatitudeRef, 'N', 'S'},
        {"GPSDestLongitude", &kCGImagePropertyGPSDestLongitudeRef, 'E', 'W'},
    };
    for (auto &c : coordinates) {
        CGImageMetadataTagRef t = IIOMetadataFind(m, "exif", c.name);
        std::string s = t && IIOTagString(t) ? IIOUTF8(IIOTagString(t)) : "";
        if (!s.empty() && (s.back() == c.positive || s.back() == c.negative) && !CFDictionaryContainsKey(d.gps.d, *c.ref))
            d.gps.str(*c.ref, &s.back(), 1);
    }
    fill(d.aux, aux_table, m);
    bool iim = IIOMetadataFind(m, "iio", "hasIIM"), xmp = IIOMetadataFind(m, "iio", "hasXMP");
    if (iim)
        fill(d.iptc, iptc_table, m, [](const Property &k) { return k.number != 3 && k.number != 118; });
    else if (xmp)
        fill(d.iptc, iptc_table, m, [](const Property &k) { return k.form != IPTCDate && k.form != IPTCTime && k.number != 3 && k.number != 118; });
    else
        fill(d.iptc, iptc_table, m, [](const Property &k) { return k.number == 5 || k.number == 120; });
}

/* A date's fraction of a second is a tag of its own in EXIF's terms. */
void
add_subseconds(CGMutableImageMetadataRef m)
{
    static const char *const dates[][3] = {{"photoshop", "DateCreated", "SubsecTimeOriginal"},
                                           {"xmp", "CreateDate", "SubsecTimeDigitized"}};
    Tagger tags = {m, false};
    for (auto &d : dates) {
        CGImageMetadataTagRef t = IIOMetadataFind(m, d[0], d[1]);
        std::string f = t && IIOTagString(t) ? ISODate(IIOUTF8(IIOTagString(t))).fraction : "";
        if (!f.empty())
            tags.text("exif", d[2], f);
    }
}

CGMutableImageMetadataRef
merge(const IIOBlocks &b, Dicts &d)
{
    CGMutableImageMetadataRef m = CGImageMetadataCreateMutable();
    Tagger tags = {m, false};
    if (b.exif)
        read_exif(b.exif, b.exif_size, b.ifd, d, m);
    if (b.has_iptc && b.iptc_changed)
        read_iptc(b.iptc, tags, true, d.exif.d);
    if (!b.xmp.empty() && IIOMetadataReadXMP(m, b.xmp.data(), b.xmp.size()))
        tags.put("iio", "hasXMP", CFRetain(CFSTR("True")));
    if (b.has_iptc && !b.iptc_changed)
        read_iptc(b.iptc, tags, false, d.exif.d);
    for (auto &t : b.text)
        for (const Property &k : png_table) {
            if (IIOUTF8(*k.key) != t.first)
                continue;
            if (!strcmp(k.name, "UserComment"))
                tags.alternative(k.prefix, k.name, (CFStringRef)CFRetain(t.second));
            else if (!strcmp(k.name, "creator"))
                tags.put(k.prefix, k.name, CFArrayCreate(NULL, (const void **)&t.second, 1, &kCFTypeArrayCallBacks),
                         kCGImageMetadataTypeArrayOrdered);
            else
                tags.natural(k.prefix, k.name, (CFStringRef)CFRetain(t.second));
        }
    add_subseconds(m);
    return m;
}

} // namespace

/* ---- the reading interface -------------------------------------------------------------------- */

void
IIOReadPhotoshop(const uint8_t *p, size_t n, IIOBlocks &out)
{
    const uint8_t *digest = NULL;
    for (size_t o = 0; n - o >= 12 && !memcmp(p + o, "8BIM", 4);) {
        unsigned id = (unsigned)p[o + 4] << 8 | p[o + 5];
        size_t at = o + 6 + (((size_t)p[o + 6] + 2) & ~(size_t)1);  /* a padded Pascal string */
        if (at > n || n - at < 4)
            break;
        size_t size = (size_t)p[at] << 24 | (size_t)p[at + 1] << 16 | (size_t)p[at + 2] << 8 | p[at + 3];
        at += 4;
        if (size > n - at)
            break;
        if (id == 0x0404 && size) {
            out.has_iptc = true;
            out.iptc.assign(p + at, p + at + size);
        } else if (id == 0x0425 && size == CC_MD5_DIGEST_LENGTH) {
            digest = p + at;
        }
        o = std::min(at + ((size + 1) & ~(size_t)1), n);
    }
    if (digest && out.has_iptc) {
        uint8_t now[CC_MD5_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"  /* the format's checksum */
        CC_MD5(out.iptc.data(), (CC_LONG)out.iptc.size(), now);
#pragma clang diagnostic pop
        out.iptc_changed = memcmp(now, digest, sizeof now) != 0;
    }
}

CGMutableImageMetadataRef
IIOCreateMetadata(const IIOBlocks &blocks)
{
    Dicts d;
    return merge(blocks, d);
}

void
IIOAddMetadataProperties(IIODict &props, const IIOBlocks &blocks, bool dpi, int *orientation, CGMutableImageMetadataRef *tags)
{
    Dicts d;
    CGMutableImageMetadataRef m = merge(blocks, d);
    fill_all(d, m, blocks.tiff);
    double turn = 0, x = 0, y = 0, unit = 2;
    IIOGetDouble(d.tiff.d, kCGImagePropertyTIFFOrientation, &turn);
    IIOGetDouble(d.tiff.d, kCGImagePropertyTIFFXResolution, &x);
    IIOGetDouble(d.tiff.d, kCGImagePropertyTIFFYResolution, &y);
    IIOGetDouble(d.tiff.d, kCGImagePropertyTIFFResolutionUnit, &unit);
    if (turn >= 1 && turn <= 8) {
        props.i32(kCGImagePropertyOrientation, (int)turn);
        if (orientation)
            *orientation = (int)turn;
    }
    if (dpi && x > 0 && y > 0 && unit == 2) {
        props.f32(kCGImagePropertyDPIWidth, (float)x);
        props.f32(kCGImagePropertyDPIHeight, (float)y);
    } else if (dpi && x > 0 && y > 0 && unit == 3) {
        /* centimetres: Apple reports these as whole doubles */
        x *= 2.54, y *= 2.54;
        props.f64(kCGImagePropertyDPIWidth, round(x));
        props.f64(kCGImagePropertyDPIHeight, round(y));
    }
    props.sub(kCGImagePropertyTIFFDictionary, d.tiff);
    props.sub(kCGImagePropertyExifDictionary, d.exif);
    props.sub(kCGImagePropertyGPSDictionary, d.gps);
    props.sub(kCGImagePropertyExifAuxDictionary, d.aux);
    props.sub(kCGImagePropertyIPTCDictionary, d.iptc);
    if (tags)
        *tags = m;
    else
        CFRelease(m);
}

void
IIOAddPNGText(IIODict &png, CGImageMetadataRef m)
{
    fill(png, png_table, m, [](const Property &k) { return k.key != &kCGImagePropertyPNGComment; }, true);
}

/* ---- properties and tags by name ------------------------------------------------------------------ */

static const Property *
find_property(CFStringRef dictionary, CFStringRef name)
{
    for (const Table *t : {&tiff_table, &exif_table, &gps_table, &aux_table, &iptc_table, &png_table}) {
        if (!CFEqual(dictionary, *t->dictionary))
            continue;
        for (const Property &k : *t)
            if (*k.prefix && CFEqual(name, *k.key))
                return &k;
        if (CFEqual(name, kCGImagePropertyExifSubsecTimeOrginal))  /* sic: the constant's older spelling */
            return find_property(dictionary, kCGImagePropertyExifSubsecTimeOriginal);
    }
    return NULL;
}

CGImageMetadataTagRef
CGImageMetadataCopyTagMatchingImageProperty(CGImageMetadataRef m, CFStringRef dictionary, CFStringRef name)
{
    const Property *k = m && dictionary && name ? find_property(dictionary, name) : NULL;
    CGImageMetadataTagRef t = k ? IIOMetadataFind(m, k->prefix, k->name) : NULL;
    return t ? (CGImageMetadataTagRef)CFRetain(t) : NULL;
}

bool
CGImageMetadataSetValueMatchingImageProperty(CGMutableImageMetadataRef m, CFStringRef dictionary, CFStringRef name, CFTypeRef value)
{
    const Property *k = m && dictionary && name && value ? find_property(dictionary, name) : NULL;
    if (!k)
        return false;
    CFStringRef path = CFStringCreateWithFormat(NULL, NULL, CFSTR("%s:%s"), k->prefix, k->name);
    bool ok = CGImageMetadataSetValueWithPath(m, NULL, path, value);
    CFRelease(path);
    return ok;
}

/* ---- writing ----------------------------------------------------------------------------------------- */

namespace {

void
be16(std::vector<uint8_t> &b, uint32_t v)
{
    b.push_back((uint8_t)(v >> 8)), b.push_back((uint8_t)v);
}

void
be32(std::vector<uint8_t> &b, uint32_t v)
{
    be16(b, v >> 16), be16(b, v & 0xffff);
}

/* The simplest fraction within `error` of the value, relatively, both parts in 32 bits. */
void
put_rational(std::vector<uint8_t> &b, double v, bool is_signed, double error = 1e-9)
{
    double limit = is_signed ? 2147483647.0 : 4294967295.0;
    bool negative = v < 0;
    v = isfinite(v) ? fabs(v) : 0;
    double n = 0, d = 1;
    if (negative && !is_signed) {
        n = 0;
    } else if (v >= limit) {
        n = limit;
    } else {
        double n0 = 0, d0 = 1, n1 = 1, d1 = 0, x = v;
        for (int i = 0; i < 64; i++) {
            double a = floor(x), n2 = a * n1 + n0, d2 = a * d1 + d0;
            if (n2 > limit || d2 > limit)
                break;
            n0 = n1, d0 = d1, n1 = n2, d1 = d2;
            if (fabs(n1 / d1 - v) <= v * error || x == a)
                break;
            x = 1 / (x - a);
        }
        n = n1, d = d1;
    }
    uint32_t top = (uint32_t)n;
    be32(b, negative && is_signed ? 0u - top : top);
    be32(b, (uint32_t)d);
}

/* A whole number from a number, a string of digits or an array's first item; false drops the property. */
bool
whole_value(CFTypeRef v, bool strings, double *out)
{
    if (is_array(v)) {
        if (!CFArrayGetCount((CFArrayRef)v))
            return false;
        v = CFArrayGetValueAtIndex((CFArrayRef)v, 0);
    }
    if (is_string(v) && strings) {
        *out = strtol(IIOUTF8((CFStringRef)v).c_str(), NULL, 10);
        return true;
    }
    if (!is_number(v))
        return false;
    *out = number(v);
    return *out == floor(*out);
}

/* A property's value as an EXIF entry; false when it isn't one. */
bool
make_entry(const Property &k, CFTypeRef v, IIOEntry &e)
{
    e.tag = k.number;
    e.count = 1;
    double n;
    switch (k.form) {
    case Ascii:
    case Date:
    case DateStamp: {
        std::string s = is_string(v) ? IIOUTF8((CFStringRef)v) : "";
        if (s.empty())
            return false;
        e.type = 2;
        e.value.assign(s.begin(), s.end());
        e.value.push_back(0);
        e.count = (uint32_t)e.value.size();
        return true;
    }
    case Short:
        if (!whole_value(v, true, &n))
            return false;
        e.type = 3;
        be16(e.value, (uint32_t)fmin(fmax(n, 0), 65535));
        return true;
    case Long:
        if (!whole_value(v, false, &n))
            return false;
        e.type = 4;
        be32(e.value, (uint32_t)fmin(fmax(n, 0), 4294967295.0));
        return true;
    case Byte:
    case One:
        if (!whole_value(v, false, &n))
            return false;
        e.type = k.form == Byte ? 1 : 7;
        e.value.push_back((uint8_t)fmin(fmax(n, 0), 255));
        return true;
    case Rational:
    case SignedRational:
        if (is_array(v) && CFArrayGetCount((CFArrayRef)v))
            v = CFArrayGetValueAtIndex((CFArrayRef)v, 0);
        if (!is_number(v))
            return false;
        e.type = k.form == Rational ? 5 : 10;
        /* a float is only good for so many digits */
        put_rational(e.value, number(v), k.form == SignedRational,
                     is_a(v, CFNumberGetTypeID()) && CFNumberGetByteSize((CFNumberRef)v) == 4 ? 1e-7 : 1e-9);
        return true;
    case Shorts:
    case Rationals:
    case GPSVersion: {
        if (!is_array(v))
            return false;
        CFIndex count = std::min(CFArrayGetCount((CFArrayRef)v), (CFIndex)4096);
        if (!count)
            return false;
        e.type = k.form == Shorts ? 3 : k.form == Rationals ? 5 : 1;
        for (CFIndex i = 0; i < count; i++) {
            double one = number(CFArrayGetValueAtIndex((CFArrayRef)v, i));
            if (k.form == Rationals)
                put_rational(e.value, one, false);
            else if (k.form == Shorts)
                be16(e.value, (uint32_t)fmin(fmax(one, 0), 65535));
            else
                e.value.push_back((uint8_t)fmin(fmax(one, 0), 255));
        }
        if (k.form == GPSVersion)
            e.value.resize(4);
        e.count = k.form == GPSVersion ? 4 : (uint32_t)count;
        return true;
    }
    case Components:
        e.type = 7, e.count = 4;
        e.value = {1, 2, 3, 0};  /* YCbCr, whatever was asked: it is what gets written */
        return true;
    case Version: {
        std::string s;
        if (is_array(v)) {
            int part[3] = {0, 0, 0};
            for (CFIndex i = 0; i < 3 && i < CFArrayGetCount((CFArrayRef)v); i++)
                part[i] = (int)fmin(fmax(number(CFArrayGetValueAtIndex((CFArrayRef)v, i)), 0), i ? 9 : 99);
            s = format("%02d%d%d", part[0], part[1], part[2]);
        } else if (is_string(v)) {
            s = IIOUTF8((CFStringRef)v);
        }
        if (s.size() != 4)
            return false;
        e.type = 7, e.count = 4;
        e.value.assign(s.begin(), s.end());
        return true;
    }
    case Comment: {
        if (!is_string(v) || !CFStringGetLength((CFStringRef)v))
            return false;
        CFStringRef s = (CFStringRef)v;
        CFRange all = CFRangeMake(0, CFStringGetLength(s));
        e.type = 7;
        CFIndex used = 0;
        bool ascii = CFStringGetBytes(s, all, kCFStringEncodingASCII, 0, false, NULL, 0, &used) == all.length;
        CFStringEncoding enc = ascii ? kCFStringEncodingASCII : kCFStringEncodingUTF16BE;
        CFStringGetBytes(s, all, enc, '?', false, NULL, 0, &used);
        e.value.resize(8 + (size_t)used);
        memcpy(e.value.data(), ascii ? "ASCII\0\0" : "UNICODE", 8);
        CFStringGetBytes(s, all, enc, '?', false, e.value.data() + 8, used, &used);
        e.count = (uint32_t)e.value.size();
        return true;
    }
    case Coordinate: {
        if (!is_number(v))
            return false;
        double d = fmin(fmax(number(v), 0), 4294967295.0);
        double degrees = floor(d), minutes = floor((d - degrees) * 60);
        double seconds = fmax(((d - degrees) * 60 - minutes) * 60, 0);
        e.type = 5, e.count = 3;
        be32(e.value, (uint32_t)degrees), be32(e.value, 1);
        be32(e.value, (uint32_t)minutes), be32(e.value, 1);
        be32(e.value, (uint32_t)round(seconds * 100)), be32(e.value, 100);
        return true;
    }
    case Time: {
        if (!is_string(v))
            return false;
        std::string s = IIOUTF8((CFStringRef)v);
        bool good = s.size() >= 8 && digits(s, 0, 2) && s[2] == ':' && digits(s, 3, 2) && s[5] == ':' && digits(s, 6, 2) &&
                    (s.size() == 8 || (s[8] == '.' && digits(s, 9, s.size() - 9) && s.size() > 10));
        e.type = 5, e.count = 3;
        for (int i = 0; i < 3; i++) {
            if (!good)
                be32(e.value, 0), be32(e.value, 0);
            else
                put_rational(e.value, i < 2 ? atoi(s.c_str() + 3 * i) : floor(strtod(s.c_str() + 6, NULL) * 100 + 1e-6) / 100, false);
        }
        return true;
    }
    default:
        return false;
    }
}

CFDictionaryRef
sub_dictionary(CFDictionaryRef d, CFStringRef key)
{
    CFTypeRef v = d ? CFDictionaryGetValue(d, key) : NULL;
    return is_a(v, CFDictionaryGetTypeID()) ? (CFDictionaryRef)v : NULL;
}

/* The caller's dictionary with the tags' values over it. */
CFMutableDictionaryRef
combined(CFDictionaryRef props, const Table &table, const IIODict &tags)
{
    CFDictionaryRef own = sub_dictionary(props, *table.dictionary);
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    for (const Property &k : table) {
        CFTypeRef v = CFDictionaryGetValue(tags.d, *k.key);
        if (!v && own)
            v = CFDictionaryGetValue(own, *k.key);
        if (v)
            CFDictionarySetValue(d, *k.key, v);
    }
    return d;
}

void
make_entries(CFDictionaryRef d, const Table &table, std::vector<IIOEntry> &out)
{
    for (const Property &k : table) {
        CFTypeRef v = CFDictionaryGetValue(d, *k.key);
        IIOEntry e;
        if (v && k.key != &kCGImagePropertyTIFFCompression && make_entry(k, v, e))
            out.push_back(e);
    }
}

void
iim_set(std::vector<uint8_t> &b, uint8_t record, uint8_t set, const std::string &s)
{
    size_t n = std::min(s.size(), (size_t)0x7fff);
    while (n < s.size() && n && ((uint8_t)s[n] & 0xc0) == 0x80)
        n--;  /* not in the middle of a character */
    b.insert(b.end(), {0x1c, record, set, (uint8_t)(n >> 8), (uint8_t)n});
    b.insert(b.end(), s.begin(), s.begin() + (ptrdiff_t)n);
}

std::vector<uint8_t>
make_iptc(CFDictionaryRef d)
{
    std::vector<uint8_t> sets, out;
    for (const Property &k : iptc_table) {
        if (!k.number)
            break;
        CFTypeRef v = CFDictionaryGetValue(d, *k.key);
        if (is_string(v)) {
            iim_set(sets, 2, (uint8_t)k.number, IIOUTF8((CFStringRef)v));
        } else if (is_array(v) && k.form == Strings) {
            for (CFIndex i = 0; i < CFArrayGetCount((CFArrayRef)v); i++)
                if (CFTypeRef one = CFArrayGetValueAtIndex((CFArrayRef)v, i); is_string(one))
                    iim_set(sets, 2, (uint8_t)k.number, IIOUTF8((CFStringRef)one));
        }
    }
    if (sets.empty())
        return out;
    iim_set(out, 1, 90, "\x1b%G");  /* UTF-8 */
    iim_set(out, 2, 0, std::string("\0\2", 2));
    out.insert(out.end(), sets.begin(), sets.end());
    return out;
}

/* A plain value as XMP text: a fraction for what isn't whole, a list in one line. */
std::string
plain_text(CFTypeRef v)
{
    if (is_string(v))
        return IIOUTF8((CFStringRef)v);
    if (is_number(v)) {
        double d = number(v);
        if (d == floor(d))
            return format("%.0f", d);
        std::vector<uint8_t> b;
        put_rational(b, d, true);
        Reader r = {b.data(), b.size(), false};
        return format("%d/%d", (int32_t)r.u32(0), (int32_t)r.u32(4));
    }
    std::string s;
    if (is_array(v))
        for (CFIndex i = 0; i < CFArrayGetCount((CFArrayRef)v); i++)
            s += (i ? "; " : "") + plain_text(CFArrayGetValueAtIndex((CFArrayRef)v, i));
    return s;
}

/* {IPTC} and {ExifAux} values as tags. */
void
tag_dictionary(CFDictionaryRef d, const Table &table, Tagger &tags)
{
    for (const Property &k : table) {
        CFTypeRef v = CFDictionaryGetValue(d, *k.key);
        /* the data sets XMP has no property for stay in IPTC */
        if (!v || !*k.prefix || k.form == IPTCTime || k.form == Doubles || !strncmp(k.name, "IIM2", 4) || k.number == 118)
            continue;
        std::string pn = std::string(k.prefix) + ":" + k.name;
        if (k.form == IPTCDate) {
            CFTypeRef t = CFDictionaryGetValue(d, k.number == 55 ? kCGImagePropertyIPTCTimeCreated : kCGImagePropertyIPTCDigitalCreationTime);
            std::string iso = iptc_iso(is_string(v) ? IIOUTF8((CFStringRef)v) : "", is_string(t) ? IIOUTF8((CFStringRef)t) : "");
            if (!iso.empty())
                tags.text(k.prefix, k.name, iso);
            continue;
        }
        if (k.form == Structure) {
            if (is_a(v, CFDictionaryGetTypeID()))
                tags.put(k.prefix, k.name, CFRetain(v), kCGImageMetadataTypeStructure);
            continue;
        }
        bool joined = k.key == &kCGImagePropertyIPTCObjectAttributeReference || k.key == &kCGImagePropertyIPTCBylineTitle ||
                      k.key == &kCGImagePropertyIPTCWriterEditor;
        if ((k.form == Strings && !joined) || k.form == List || k.form == Ints) {
            CFMutableArrayRef a = array();
            if (is_string(v)) {
                CFArrayAppendValue(a, v);
            } else if (is_array(v)) {
                for (CFIndex i = 0; i < CFArrayGetCount((CFArrayRef)v); i++) {
                    CFTypeRef one = CFArrayGetValueAtIndex((CFArrayRef)v, i);
                    append(a, is_a(one, CFDictionaryGetTypeID())
                                  ? (CFTypeRef)CGImageMetadataTagCreate(IIOKnownNamespace(k.prefix), NULL, CFSTR("[0]"),
                                                                        kCGImageMetadataTypeStructure, one)
                                  : (CFTypeRef)cfstring(plain_text(one)));
                }
            }
            bool ordered = pn == "dc:creator";
            if (CFArrayGetCount(a))
                tags.put(k.prefix, k.name, a, ordered ? kCGImageMetadataTypeArrayOrdered : kCGImageMetadataTypeArrayUnordered);
            else
                CFRelease(a);
            continue;
        }
        std::string s = (pn == "dc:title" || pn == "xmpRights:UsageTerms") && is_number(v) ? item_text(v) : plain_text(v);
        if (s.empty())
            continue;
        tags.natural(k.prefix, k.name, cfstring(s));
        if (k.number == 105)
            tags.text("Iptc4xmpExt", "Headline", s);
    }
}

/* Of a JPEG's or TIFF's tags, EXIF has some already; the packet has the rest. */
bool
in_exif(CGImageMetadataTagRef t)
{
    std::string p = IIOUTF8(t->prefix);
    return CFStringHasPrefix(t->name, CFSTR("IIM2")) || p == "tiff" || p == "exif" || p == "exifEX" || p == "iio" || (p == "xmp" && CFEqual(t->name, CFSTR("CreatorTool")));
}

/* And these alone are no reason to write one. */
bool
in_exif_or_iptc(CGImageMetadataTagRef t)
{
    static const char *const names[] = {"dc:creator", "dc:description", "dc:rights", "xmp:ModifyDate", "xmp:CreateDate", "photoshop:DateCreated"};
    std::string pn = IIOUTF8(t->prefix) + ":" + IIOUTF8(t->name);
    for (const char *n : names)
        if (pn == n)
            return true;
    return false;
}

} // namespace

void
IIOMakeBlocks(CFDictionaryRef props, CGImageMetadataRef given, IIOFormat format, IIOWriteBlocks &out)
{
    Dicts from;
    if (given) {
        CGMutableImageMetadataRef m = CGImageMetadataCreateMutableCopy(given);
        Tagger flag = {m, false};
        flag.put("iio", "hasIIM", CFRetain(CFSTR("True")));  /* every property, dates too */
        fill_all(from, m);
        CFRelease(m);
    }
    CFMutableDictionaryRef tiff = combined(props, tiff_table, from.tiff), exif = combined(props, exif_table, from.exif),
                           gps = combined(props, gps_table, from.gps), iptc = combined(props, iptc_table, from.iptc),
                           aux = combined(props, aux_table, from.aux);
    double v, x, y;
    if (props && IIOGetDouble(props, kCGImagePropertyOrientation, &v) && v >= 1 && v <= 8 && v == floor(v)) {
        CFNumberRef n = IIONumberI32((int)v);
        CFDictionarySetValue(tiff, kCGImagePropertyTIFFOrientation, n);
        CFRelease(n);
    }
    if (props && IIOGetDouble(props, kCGImagePropertyDPIWidth, &x) && IIOGetDouble(props, kCGImagePropertyDPIHeight, &y) && x > 0 && y > 0) {
        CFNumberRef nx = IIONumberF64(x), ny = IIONumberF64(y), two = IIONumberI32(2);
        CFDictionarySetValue(tiff, kCGImagePropertyTIFFXResolution, nx);
        CFDictionarySetValue(tiff, kCGImagePropertyTIFFYResolution, ny);
        CFDictionaryAddValue(tiff, kCGImagePropertyTIFFResolutionUnit, two);
        CFRelease(nx), CFRelease(ny), CFRelease(two);
    }
    if (IIOGetDouble(tiff, kCGImagePropertyTIFFOrientation, &v) && v >= 1 && v <= 8)
        out.orientation = (int)v;
    if (IIOGetDouble(tiff, kCGImagePropertyTIFFXResolution, &x) && IIOGetDouble(tiff, kCGImagePropertyTIFFYResolution, &y) && x > 0 && y > 0)
        out.dpi_x = x, out.dpi_y = y;
    make_entries(tiff, tiff_table, out.tiff);
    make_entries(exif, exif_table, out.exif);
    make_entries(gps, gps_table, out.gps);
    out.iptc = make_iptc(iptc);

    /* the tags: the caller's, then IPTC's, then what EXIF says, read back */
    CGMutableImageMetadataRef m = given ? CGImageMetadataCreateMutableCopy(given) : CGImageMetadataCreateMutable();
    Tagger tags = {m, false};
    tag_dictionary(iptc, iptc_table, tags);
    tag_dictionary(aux, aux_table, tags);
    IIOWriteBlocks own;
    own.tiff = out.tiff, own.exif = out.exif, own.gps = out.gps;
    std::vector<uint8_t> e = IIOWriteExif(own, 0, 0, false);
    if (!e.empty()) {
        Dicts unused;
        read_exif(e.data(), e.size(), 0, unused, m);
    }
    if (format == kIIOPNG) {
        CFDictionaryRef png = sub_dictionary(props, kCGImagePropertyPNGDictionary);
        for (const Property &k : png_table) {
            CFTypeRef s = png ? CFDictionaryGetValue(png, *k.key) : NULL;
            if (is_string(s) && CFStringGetLength((CFStringRef)s))
                tags.natural(k.prefix, k.name, (CFStringRef)CFRetain(s));
        }
        IIODict text;
        IIOAddPNGText(text, m);
        CFTypeRef comment = png ? CFDictionaryGetValue(png, kCGImagePropertyPNGComment) : NULL;
        if (is_string(comment))
            CFDictionarySetValue(text.d, kCGImagePropertyPNGComment, comment);
        for (const Property &k : png_table)
            if (CFTypeRef s = CFDictionaryGetValue(text.d, *k.key); is_string(s))
                out.text.push_back({IIOUTF8(*k.key), IIOUTF8((CFStringRef)s)});
    }
    CGMutableImageMetadataRef packet = CGImageMetadataCreateMutable();
    bool beside_exif = format == kIIOJPEG || format == kIIOTIFF, worthwhile = false;
    for (CFIndex i = 0; i < CFArrayGetCount(m->tags); i++) {
        CGImageMetadataTagRef t = (CGImageMetadataTagRef)CFArrayGetValueAtIndex(m->tags, i);
        if (beside_exif ? in_exif(t) : CFEqual(t->prefix, CFSTR("iio")) || CFStringHasPrefix(t->name, CFSTR("IIM2")))
            continue;
        /* a GIF's pixels are upright already, and have no resolution */
        bool layout = CFEqual(t->prefix, CFSTR("tiff")) &&
                      (CFEqual(t->name, CFSTR("Orientation")) || CFStringHasSuffix(t->name, CFSTR("Resolution")) || CFEqual(t->name, CFSTR("ResolutionUnit")));
        if (format == kIIOGIF && layout)
            continue;
        worthwhile |= beside_exif ? !in_exif_or_iptc(t) : !layout;
        IIOMetadataPut(packet, (CGImageMetadataTagRef)CFRetain(t), false);
    }
    if (worthwhile)
        out.xmp = IIOMetadataWriteXMP(packet, true);
    CFRelease(packet);
    CFRelease(m);
    CFRelease(tiff), CFRelease(exif), CFRelease(gps), CFRelease(iptc), CFRelease(aux);
}

static void
remove_tag(CGMutableImageMetadataRef m, const char *prefix, const char *name)
{
    if (!IIOMetadataFind(m, prefix, name))
        return;
    CFStringRef path = cfstring(std::string(prefix) + ":" + name);
    CGImageMetadataRemoveTagWithPath(m, NULL, path);
    CFRelease(path);
}

void
IIOOverrideMetadata(CGMutableImageMetadataRef m, CFDictionaryRef props)
{
    for (const Table *table : {&tiff_table, &exif_table, &gps_table, &aux_table, &iptc_table}) {
        CFTypeRef d = CFDictionaryGetValue(props, *table->dictionary);
        bool none = is_a(d, CFNullGetTypeID());
        if (!none && !is_a(d, CFDictionaryGetTypeID()))
            continue;
        for (const Property &k : *table) {
            CFTypeRef v = none ? kCFNull : CFDictionaryGetValue((CFDictionaryRef)d, *k.key);
            if (!v || !*k.prefix)
                continue;
            /* another dictionary has these too, and still says so */
            std::string pn = std::string(k.prefix) + ":" + k.name;
            if (is_a(v, CFNullGetTypeID()) && (pn == "dc:creator" || pn == "dc:description" || pn == "dc:rights" || pn == "photoshop:DateCreated"))
                continue;
            remove_tag(m, k.prefix, k.name);
            if (k.key == &kCGImagePropertyExifISOSpeedRatings)
                remove_tag(m, "exifEX", "PhotographicSensitivity");
        }
    }
}

void
IIORemoveLocation(CGMutableImageMetadataRef m)
{
    for (const Property &k : gps_table)
        remove_tag(m, k.prefix, k.name);
}

bool
IIOSetDateTime(CGMutableImageMetadataRef m, CFTypeRef date)
{
    std::string iso;
    if (is_string(date)) {
        std::string s = IIOUTF8((CFStringRef)date);
        iso = iso_date(s);
        if (iso.empty() && ISODate(s).valid)
            iso = s.back() == 'Z' ? s.substr(0, s.size() - 1) + "+00:00" : s;
    } else if (is_a(date, CFDateGetTypeID())) {
        CFTimeZoneRef zone = CFTimeZoneCopySystem();
        CFAbsoluteTime at = CFDateGetAbsoluteTime((CFDateRef)date);
        if (!(fabs(at) < 1e11))
            at = 0;
        int minutes = (int)(CFTimeZoneGetSecondsFromGMT(zone, at) / 60);
        CFRelease(zone);
        double local = at + minutes * 60, whole = floor(local);
        time_t t = (time_t)whole + (time_t)kCFAbsoluteTimeIntervalSince1970;
        struct tm tm;
        if (!gmtime_r(&t, &tm))
            return false;
        iso = format("%04d-%02d-%02dT%02d:%02d:%02d.%03d", tm.tm_year + 1900, tm.tm_mon + 1, tm.tm_mday, tm.tm_hour, tm.tm_min,
                     tm.tm_sec, (int)((local - whole) * 1000)) +
              format("%c%02d:%02d", minutes < 0 ? '-' : '+', abs(minutes) / 60, abs(minutes) % 60);
    }
    if (iso.empty())
        return false;
    /* the parts of the old times that EXIF keeps elsewhere */
    for (const char *name : {"SubsecTime", "SubsecTimeOriginal", "SubsecTimeDigitized", "OffsetTime", "OffsetTimeOriginal", "OffsetTimeDigitized"})
        remove_tag(m, "exif", name);
    Tagger tags = {m, true};
    tags.text("xmp", "ModifyDate", iso);
    tags.text("xmp", "CreateDate", iso);
    tags.text("photoshop", "DateCreated", iso);
    ISODate parts(iso);
    if (!parts.fraction.empty() && strtol(parts.fraction.c_str(), NULL, 10))
        for (const char *name : {"SubsecTime", "SubsecTimeOriginal", "SubsecTimeDigitized"})
            tags.text("exif", name, parts.fraction);
    return true;
}

void
IIOWriteIFD(std::vector<uint8_t> &b, std::vector<IIOEntry> entries)
{
    std::stable_sort(entries.begin(), entries.end(), [](const IIOEntry &a, const IIOEntry &c) { return a.tag < c.tag; });
    be16(b, (uint32_t)entries.size());
    std::vector<uint8_t> data;
    size_t base = b.size() + 12 * entries.size() + 4;
    for (const IIOEntry &e : entries) {
        be16(b, e.tag), be16(b, e.type), be32(b, e.count);
        if (e.value.size() <= 4) {
            size_t at = b.size();
            b.insert(b.end(), e.value.begin(), e.value.end());
            b.resize(at + 4);
        } else {
            be32(b, (uint32_t)(base + data.size()));
            data.insert(data.end(), e.value.begin(), e.value.end());
            data.resize((data.size() + 1) & ~(size_t)1);
        }
    }
    be32(b, 0);
    b.insert(b.end(), data.begin(), data.end());
}

static IIOEntry
long_entry(uint16_t tag, size_t v)
{
    IIOEntry e = {tag, 4, 1, {}};
    be32(e.value, (uint32_t)v);
    return e;
}

/* How many bytes IIOWriteIFD() makes of these. */
static size_t
ifd_size(const std::vector<IIOEntry> &entries)
{
    size_t n = 6 + 12 * entries.size();
    for (const IIOEntry &e : entries)
        if (e.value.size() > 4)
            n += (e.value.size() + 1) & ~(size_t)1;
    return n;
}

std::vector<uint8_t>
IIOWriteExif(const IIOWriteBlocks &b, size_t w, size_t h, bool rgb)
{
    std::vector<IIOEntry> tiff = b.tiff, exif;
    for (const IIOEntry &e : b.exif)
        if (!w || (e.tag != 0xa001 && e.tag != 0xa002 && e.tag != 0xa003))
            exif.push_back(e);
    if (w) {
        if (rgb)
            exif.push_back({0xa001, 3, 1, {0, 1}});
        exif.push_back(long_entry(0xa002, w));
        exif.push_back(long_entry(0xa003, h));
    }
    if (tiff.empty() && exif.empty() && b.gps.empty())
        return {};
    size_t pointers = (exif.empty() ? 0 : 1) + (b.gps.empty() ? 0 : 1);
    size_t exif_at = 8 + ifd_size(tiff) + 12 * pointers;
    if (!exif.empty())
        tiff.push_back(long_entry(0x8769, exif_at));
    if (!b.gps.empty())
        tiff.push_back(long_entry(0x8825, exif_at + (exif.empty() ? 0 : ifd_size(exif))));
    std::vector<uint8_t> out = {'M', 'M', 0, 42, 0, 0, 0, 8};
    IIOWriteIFD(out, tiff);
    if (!exif.empty())
        IIOWriteIFD(out, exif);
    if (!b.gps.empty())
        IIOWriteIFD(out, b.gps);
    return out;
}

std::vector<uint8_t>
IIOWritePhotoshop(const std::vector<uint8_t> &iptc)
{
    std::vector<uint8_t> out = {'8', 'B', 'I', 'M', 0x04, 0x04, 0, 0};
    be32(out, (uint32_t)iptc.size());
    out.insert(out.end(), iptc.begin(), iptc.end());
    out.resize((out.size() + 1) & ~(size_t)1);
    out.insert(out.end(), {'8', 'B', 'I', 'M', 0x04, 0x25, 0, 0});
    be32(out, CC_MD5_DIGEST_LENGTH);
    uint8_t digest[CC_MD5_DIGEST_LENGTH];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"  /* the format's checksum */
    CC_MD5(iptc.data(), (CC_LONG)iptc.size(), digest);
#pragma clang diagnostic pop
    out.insert(out.end(), digest, digest + sizeof digest);
    return out;
}
