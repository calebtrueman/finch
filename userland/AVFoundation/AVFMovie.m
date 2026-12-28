/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Finch's QuickTime and ISO base media file reader. Boxes (atoms) are read from the
 * file's bytes as ISO/IEC 14496-12 and Apple's QuickTime File Format describe them:
 * 'ftyp', 'moov' with 'mvhd', each 'trak' ('tkhd', 'edts'/'elst', 'mdia' with 'mdhd',
 * 'hdlr' and the sample table: 'stsd', 'stts', 'ctts', 'stss', 'stsc', 'stsz'/'stz2',
 * 'stco'/'co64'), 'udta' and 'meta' ('keys' and 'ilst', in QuickTime's and iTunes'
 * forms), and the fragments after it ('mvex', and each 'moof' with its 'traf's and
 * 'trun's). Sample descriptions become CoreMedia format descriptions; QuickTime's legacy
 * constant-bit-rate audio tables (a "sample" per frame) are read as frames of the
 * description's size. Sizes of 1 (64-bit) and 0 (to the end) are honoured; anything
 * malformed ends the box it's in.
 */
#import "AVFMovie.h"
#include <AudioToolbox/AudioToolbox.h>

@implementation AVFMetadataEntry
@end

@implementation AVFMediaFile {
    NSMutableArray<NSData *> *_mapped; /* (the last is the longest; the others may still be read from) */
}
+ (instancetype)fileWithURL:(NSURL *)url
{
    AVFMediaFile *f = [AVFMediaFile new];
    f->url = url;
    return f;
}
- (NSData *)dataReaching:(uint64_t)end
{
    @synchronized(self) {
        NSData *last = _mapped.lastObject;
        if (last.length >= end)
            return last;
        NSData *now = url.isFileURL ? [NSData dataWithContentsOfURL:url options:NSDataReadingMappedIfSafe error:NULL] : nil;
        if (now.length < end)
            return nil;
        if (!_mapped)
            _mapped = [NSMutableArray array];
        [_mapped addObject:now];
        return now;
    }
}
@end

NSData *
AVFDataOfSample(const AVFTrack *track, const AVFSample *sample, uint64_t bytes, NSData *own)
{
    uint64_t end = sample->offset + bytes;
    if (end < bytes)
        return nil;
    if (!sample->file)
        return end <= own.length ? own : nil;
    return sample->file <= track->files.count ? [track->files[sample->file - 1u] dataReaching:end] : nil;
}

@implementation AVFTrack
- (void)dealloc
{
    free(samples);
    free(edits);
}
@end

#pragma mark - Reading boxes

typedef struct {
    const uint8_t *p;
    size_t n;
} Span;

static uint32_t
be16(const uint8_t *p)
{
    return (uint32_t)p[0] << 8 | p[1];
}

static uint32_t
be32(const uint8_t *p)
{
    return (uint32_t)p[0] << 24 | (uint32_t)p[1] << 16 | (uint32_t)p[2] << 8 | p[3];
}

static uint64_t
be64(const uint8_t *p)
{
    return (uint64_t)be32(p) << 32 | be32(p + 4);
}

static double
fixed1616(uint32_t v)
{
    return (int32_t)v / 65536.0;
}

static double
fixed0230(uint32_t v)
{
    return (int32_t)v / 1073741824.0;
}

/* The next box in span: its type and body; false at the end or on a malformed box. */
static bool
next_box(Span *s, uint32_t *type, Span *body)
{
    if (s->n < 8)
        return false;
    uint64_t size = be32(s->p);
    *type = be32(s->p + 4);
    size_t header = 8;
    if (size == 1) {
        if (s->n < 16)
            return false;
        size = be64(s->p + 8);
        header = 16;
    } else if (size == 0) {
        size = s->n;
    }
    if (size < header || size > s->n)
        return false;
    body->p = s->p + header;
    body->n = (size_t)size - header;
    s->p += size;
    s->n -= (size_t)size;
    return true;
}

static bool
find_box(Span s, uint32_t want, Span *out)
{
    uint32_t type;
    Span body;
    while (next_box(&s, &type, &body))
        if (type == want) {
            *out = body;
            return true;
        }
    return false;
}

static CGAffineTransform
read_matrix(const uint8_t *m)
{
    return CGAffineTransformMake(fixed1616(be32(m)), fixed1616(be32(m + 4)), fixed1616(be32(m + 12)), fixed1616(be32(m + 16)),
                                 fixed1616(be32(m + 24)), fixed1616(be32(m + 28)));
}

/* Macintosh language codes, as QuickTime's user data and old 'mdhd's give them. */
static NSString *packed_language(uint32_t v);

/* The text of a part ('mean' or 'name') of an iTunes item with a name of its own. */
static NSString *
freeform_part(Span item, uint32_t type)
{
    Span part;
    return find_box(item, type, &part) && part.n > 4 ? [[NSString alloc] initWithBytes:part.p + 4 length:part.n - 4 encoding:NSUTF8StringEncoding] : nil;
}

static NSString *
mac_language(uint32_t code)
{
    static NSString *const names[] = {@"en", @"fr", @"de", @"it", @"nl", @"sv", @"es", @"da", @"pt", @"no", @"he",
                                      @"ja", @"ar", @"fi", @"el", @"is", @"mt", @"tr", @"hr", @"zh-Hant", @"ur", @"hi",
                                      @"th", @"ko", @"lt", @"pl", @"hu", @"et", @"lv", @"se", @"fo", @"fa", @"ru",
                                      @"zh-Hans", @"nl-BE", @"ga", @"sq", @"ro", @"cs", @"sk", @"sl"};
    return code < sizeof names / sizeof names[0] ? names[code] : nil;
}

/* A user-data text's language: a Macintosh code, or packed letters. */
static NSString *
text_language(uint32_t code)
{
    if (code < 0x400 || code == 0x7FFF)
        return code == 0x7FFF ? @"und" : mac_language(code);
    NSString *iso = packed_language(code);
    return [iso isEqualToString:@"und"] ? iso : [NSLocale canonicalLanguageIdentifierFromString:iso];
}

/* An 'mdhd' language: packed ISO 639-2/T letters, or a Macintosh code below 0x400. */
static NSString *
packed_language(uint32_t v)
{
    if (v < 0x400) {
        static NSString *const iso[] = {@"eng", @"fra", @"deu", @"ita", @"nld", @"swe", @"spa", @"dan", @"por", @"nor", @"heb", @"jpn"};
        return v < sizeof iso / sizeof iso[0] ? iso[v] : @"und";
    }
    char s[4] = {(char)(((v >> 10) & 0x1F) + 0x60), (char)(((v >> 5) & 0x1F) + 0x60), (char)((v & 0x1F) + 0x60), 0};
    return @(s);
}

NSString *
AVFKeyString(FourCharCode key)
{
    NSMutableString *s = [NSMutableString string];
    for (int i = 3; i >= 0; i--) {
        uint8_t c = (uint8_t)(key >> (i * 8));
        if (c >= 0x21 && c < 0x7F && c != '%' && c != '/')
            [s appendFormat:@"%c", c];
        else
            [s appendFormat:@"%%%02X", c];
    }
    return s;
}

#pragma mark - User data and metadata

/* A text whose bytes are UTF-8, or UTF-16 with its byte order mark; *kind is user data's number for which. */
static NSString *
unicode_text(const uint8_t *p, size_t n, uint32_t *kind)
{
    if (n >= 2 && ((p[0] == 0xFE && p[1] == 0xFF) || (p[0] == 0xFF && p[1] == 0xFE))) {
        *kind = 3;
        return [[NSString alloc] initWithBytes:p length:n & ~(size_t)1 encoding:NSUTF16StringEncoding];
    }
    *kind = 2;
    return [[NSString alloc] initWithBytes:p length:n encoding:NSUTF8StringEncoding];
}

/* The size of a text up to its zero, which must be there: *after is what follows it. */
static BOOL
ended_text(const uint8_t *p, size_t n, size_t *size, size_t *after)
{
    BOOL wide = n >= 2 && ((p[0] == 0xFE && p[1] == 0xFF) || (p[0] == 0xFF && p[1] == 0xFE));
    for (size_t i = 0; i + (wide ? 1 : 0) < n; i += wide ? 2 : 1)
        if (!p[i] && (!wide || !p[i + 1])) {
            *size = i;
            *after = i + (wide ? 2 : 1);
            return YES;
        }
    return NO;
}

/* The Macintosh encoding of a language's texts. */
static CFStringEncoding
mac_encoding(uint32_t language)
{
    switch (language) {
    case 11: return kCFStringEncodingMacJapanese;
    case 19: return kCFStringEncodingMacChineseTrad;
    case 23: return kCFStringEncodingMacKorean;
    case 33: return kCFStringEncodingMacChineseSimp;
    case 12: return kCFStringEncodingMacArabic;
    case 10: return kCFStringEncodingMacHebrew;
    case 32: return kCFStringEncodingMacCyrillic;
    default: return kCFStringEncodingMacRoman;
    }
}

static AVFMetadataEntry *
user_entry(BOOL quickTime, uint32_t type, id value, uint32_t kind)
{
    AVFMetadataEntry *e = [AVFMetadataEntry new];
    e->keySpace = quickTime ? @"udta" : @"uiso";
    e->key = @((int32_t)type);
    e->value = value;
    e->dataType = kind == 0 ? (__bridge NSString *)kCMMetadataBaseDataType_RawData
                : kind == 2 ? (__bridge NSString *)kCMMetadataBaseDataType_UTF8
                : kind == 3 ? (__bridge NSString *)kCMMetadataBaseDataType_UTF16
                            : nil;
    e->extra = @{@"dataType" : @(kind), @"dataTypeNamespace" : @"com.apple.quicktime.udta"};
    return e;
}

/* ISO's and 3GPP's texts: a version and flags, the language, the text and its zero. */
static AVFMetadataEntry *
language_text(BOOL quickTime, uint32_t type, Span body)
{
    size_t size, after;
    uint32_t kind;
    if (body.n < 7 || body.p[body.n - 1] || !ended_text(body.p + 6, body.n - 6, &size, &after))
        return nil;
    if (body.p[6] < 0xFE) /* (zeros within it are its own) */
        size = body.n - 7;
    uint32_t language = be16(body.p + 4);
    NSString *text = unicode_text(body.p + 6, size, &kind);
    if (!text || language < 0x400)
        return nil;
    AVFMetadataEntry *e = user_entry(quickTime, type, text, kind);
    e->language = text_language(language);
    return e;
}

/* 3GPP's place: a name, its role, longitude, latitude and altitude, told as ISO 6709 has them. */
static AVFMetadataEntry *
place(Span body)
{
    size_t size, after;
    if (body.n < 7 || !ended_text(body.p + 6, body.n - 6, &size, &after) || body.n - 6 - after < 13)
        return nil;
    const uint8_t *at = body.p + 6 + after + 1;
    double where[3];
    for (int i = 0; i < 3; i++)
        where[i] = (int32_t)be32(at + i * 4) / 65536.0;
    AVFMetadataEntry *e = user_entry(NO, 'loci', [NSString stringWithFormat:@"%+08.4f%+09.4f%+08.3f/", where[1], where[0], where[2]], 2);
    e->language = text_language(be16(body.p + 4));
    return e;
}

static void
read_udta(Span s, BOOL quickTime, NSMutableArray<AVFMetadataEntry *> *out)
{
    uint32_t type;
    Span body;
    while (next_box(&s, &type, &body)) {
        if (type == 'meta' || type == 'free' || type == 'skip' || !body.n)
            continue;
        if (quickTime && (type >> 24) == 0xA9) {
            /* international text: length, language, then the text, perhaps more than once */
            Span t = body;
            while (t.n >= 4) {
                uint32_t len = be16(t.p), lang = be16(t.p + 2), kind = 1;
                if (4 + len > t.n)
                    break;
                NSString *text = lang < 0x400 || lang == 0x7FFF
                    ? CFBridgingRelease(CFStringCreateWithBytes(NULL, t.p + 4, (CFIndex)len, mac_encoding(lang), false))
                    : unicode_text(t.p + 4, len, &kind);
                if (text) {
                    AVFMetadataEntry *e = user_entry(YES, type, text, kind);
                    e->language = text_language(lang);
                    [out addObject:e];
                }
                t.p += 4 + len;
                t.n -= 4 + len;
            }
            continue;
        }
        AVFMetadataEntry *e = nil;
        NSData *raw = [NSData dataWithBytes:body.p length:body.n];
        if (type == 'tnam') {
            e = language_text(quickTime, type, body);
        } else if (type == 'tagc' || (type == 'name' && quickTime) || (type == 'date' && !quickTime)) {
            NSString *text = [[NSString alloc] initWithBytes:body.p length:body.n encoding:NSUTF8StringEncoding];
            e = user_entry(quickTime, type, text ?: raw, 0);
        } else if (quickTime) {
            e = user_entry(YES, type, raw, 0);
        } else {
            switch (type) {
            case 'titl': case 'auth': case 'cprt': case 'dscp': case 'gnre': case 'perf': case 'coll': case 'ades': case 'swre':
                e = language_text(NO, type, body);
                break;
            case 'loci':
                e = place(body);
                break;
            case 'yrrc':
                e = body.n == 6 ? user_entry(NO, type, @((int16_t)be16(body.p + 4)), 0) : nil;
                break;
            case 'urat':
                e = body.n >= 8 ? user_entry(NO, type, @(body.p[7]), 0) : nil;
                break;
            case 'thmb': /* (macOS doesn't tell of it) */
                break;
            default:
                e = user_entry(NO, type, raw, 0);
            }
        }
        if (e)
            [out addObject:e];
    }
}

/* A 'data' box's value, by its well-known type. */
static id
data_value(Span d, NSString **dataType, NSString **language)
{
    if (d.n < 8)
        return nil;
    uint32_t wellKnown = be32(d.p) & 0xFFFFFF;
    uint32_t locale = be32(d.p + 4);
    const uint8_t *v = d.p + 8;
    size_t n = d.n - 8;
    if (locale && language) { /* a country's two letters and a language */
        *language = text_language(locale & 0xFFFF);
        uint32_t country = locale >> 16;
        if (country > 0x4040 && *language)
            *language = [NSString stringWithFormat:@"%@-%c%c", *language, (int)(country >> 8), (int)(country & 0xFF)];
    }
    switch (wellKnown) {
    case 1:
        *dataType = (__bridge NSString *)kCMMetadataBaseDataType_UTF8;
        return [[NSString alloc] initWithBytes:v length:n encoding:NSUTF8StringEncoding];
    case 2:
        *dataType = (__bridge NSString *)kCMMetadataBaseDataType_UTF16;
        return [[NSString alloc] initWithBytes:v length:n encoding:NSUTF16BigEndianStringEncoding];
    case 13:
        *dataType = (__bridge NSString *)kCMMetadataBaseDataType_JPEG;
        return [NSData dataWithBytes:v length:n];
    case 14:
        *dataType = (__bridge NSString *)kCMMetadataBaseDataType_PNG;
        return [NSData dataWithBytes:v length:n];
    case 12:
        *dataType = (__bridge NSString *)kCMMetadataBaseDataType_GIF;
        return [NSData dataWithBytes:v length:n];
    case 27:
        *dataType = (__bridge NSString *)kCMMetadataBaseDataType_BMP;
        return [NSData dataWithBytes:v length:n];
    case 21:
    case 22: {
        *dataType = (__bridge NSString *)(wellKnown == 21 ? kCMMetadataBaseDataType_SInt8 : kCMMetadataBaseDataType_UInt8);
        int64_t x = 0;
        for (size_t i = 0; i < n && i < 8; i++)
            x = x << 8 | v[i];
        if (wellKnown == 21 && n && n < 8 && (v[0] & 0x80))
            x -= (int64_t)1 << (n * 8);
        if (wellKnown == 21) {
            CFStringRef types[] = {kCMMetadataBaseDataType_SInt8, kCMMetadataBaseDataType_SInt16,
                                   kCMMetadataBaseDataType_SInt32, kCMMetadataBaseDataType_SInt64};
            *dataType = (__bridge NSString *)types[n <= 1 ? 0 : n <= 2 ? 1 : n <= 4 ? 2 : 3];
        } else {
            CFStringRef types[] = {kCMMetadataBaseDataType_UInt8, kCMMetadataBaseDataType_UInt16,
                                   kCMMetadataBaseDataType_UInt32, kCMMetadataBaseDataType_UInt64};
            *dataType = (__bridge NSString *)types[n <= 1 ? 0 : n <= 2 ? 1 : n <= 4 ? 2 : 3];
        }
        return @(x);
    }
    case 23:
        if (n >= 4) {
            uint32_t b = be32(v);
            float f;
            memcpy(&f, &b, 4);
            *dataType = (__bridge NSString *)kCMMetadataBaseDataType_Float32;
            return @(f);
        }
        return nil;
    case 24:
        if (n >= 8) {
            uint64_t b = be64(v);
            double f;
            memcpy(&f, &b, 8);
            *dataType = (__bridge NSString *)kCMMetadataBaseDataType_Float64;
            return @(f);
        }
        return nil;
    default:
        *dataType = (__bridge NSString *)kCMMetadataBaseDataType_RawData;
        return [NSData dataWithBytes:v length:n];
    }
}

/* 'meta': QuickTime's ('keys' and 'ilst' by key index, key space "mdta") or iTunes'
   ('ilst' by four-character code, key space "itsk"). ISO's has a version and flags. */
static void
read_meta(Span m, NSMutableArray<AVFMetadataEntry *> *out)
{
    Span probe;
    if (m.n >= 12 && !find_box(m, 'hdlr', &probe) && be32(m.p) == 0) {
        m.p += 4;
        m.n -= 4;
    }
    Span hdlr, keysBox, ilst;
    uint32_t handler = find_box(m, 'hdlr', &hdlr) && hdlr.n >= 12 ? be32(hdlr.p + 8) : 0;
    NSMutableArray *keys = [NSMutableArray array];
    if (find_box(m, 'keys', &keysBox) && keysBox.n >= 8) {
        uint32_t count = be32(keysBox.p + 4);
        Span s = {keysBox.p + 8, keysBox.n - 8};
        for (uint32_t i = 0; i < count; i++) {
            uint32_t ns;
            Span k;
            if (!next_box(&s, &ns, &k))
                break;
            [keys addObject:[[NSString alloc] initWithBytes:k.p length:k.n encoding:NSUTF8StringEncoding] ?: @""];
        }
    }
    if (!find_box(m, 'ilst', &ilst))
        return;
    uint32_t type;
    Span item;
    while (next_box(&ilst, &type, &item)) {
        Span d = item, data;
        uint32_t dt;
        while (next_box(&d, &dt, &data)) {
            if (dt != 'data')
                continue;
            AVFMetadataEntry *e = [AVFMetadataEntry new];
            NSString *dataType = nil, *language = nil;
            e->value = data_value(data, &dataType, &language);
            e->dataType = dataType;
            e->language = language;
            if (data.n >= 8) {
                uint32_t kind = be32(data.p) & 0xFFFFFF;
                NSMutableDictionary *extra = [@{@"dataType" : @(kind), @"dataTypeNamespace" : handler == 'mdta' ? @"com.apple.quicktime.mdta" : @"com.apple.itunes"} mutableCopy];
                if (kind == 21 || kind == 22)
                    extra[@"dataLength"] = @(data.n - 8);
                e->extra = extra;
            }
            if (handler == 'mdta' && type >= 1 && type <= keys.count) {
                e->keySpace = @"mdta";
                e->key = keys[type - 1];
            } else {
                e->keySpace = @"itsk";
                e->key = @((int32_t)type);
                NSString *mean = freeform_part(item, 'mean'), *name = freeform_part(item, 'name');
                if (type == '----' && mean && name) { /* (one with a name of its own) */
                    e->keySpace = @"itlk";
                    e->key = [NSString stringWithFormat:@"%@.%@", mean, name];
                }
                if (data.n <= 8) /* (nothing) */
                    continue;
            }
            if (e->value)
                [out addObject:e];
        }
    }
}

#pragma mark - Tracks

static NSError *
not_a_movie(void)
{
    return [NSError errorWithDomain:NSOSStatusErrorDomain code:-12848 userInfo:nil];
}

/* The samples, from the sample table's boxes. */
static void
read_sample_table(AVFTrack *t, Span stbl, bool quickTime, const uint16_t *files, uint32_t fileCount)
{
    NSMutableArray<NSNumber *> *fileOf = [NSMutableArray array]; /* by sample description */
    Span stsd, stts, ctts, stss, stsc, stsz, stco;
    bool haveCo64 = false;
    if (find_box(stbl, 'stsd', &stsd) && stsd.n >= 8) {
        uint32_t count = be32(stsd.p + 4);
        Span s = {stsd.p + 8, stsd.n - 8};
        for (uint32_t i = 0; i < count && s.n >= 8; i++) {
            size_t size = be32(s.p);
            if (size < 8 || size > s.n)
                break;
            FourCharCode codec = be32(s.p + 4);
            /* (QuickTime's own version of a sound description isn't read in an MPEG-4 file, but for what those may have) */
            if (t->handler == 'soun' && !quickTime && size >= 18 && be16(s.p + 16) == 2 && codec != 'mp4a' && codec != 'alac') {
                t->unknownSound = YES;
                return;
            }
            CMFormatDescriptionRef fd = NULL;
            if (t->handler == 'vide') {
                CMVideoFormatDescriptionCreateFromBigEndianImageDescriptionData(
                    NULL, s.p, size, kCFStringEncodingUTF8, quickTime ? NULL : kCMImageDescriptionFlavor_ISOFamily, &fd);
            } else if (t->handler == 'soun') {
                CMAudioFormatDescriptionCreateFromBigEndianSoundDescriptionData(
                    NULL, s.p, size, quickTime ? NULL : kCMSoundDescriptionFlavor_ISOFamily, &fd);
            } else if (t->handler == 'meta') {
                CMMetadataFormatDescriptionCreateFromBigEndianMetadataDescriptionData(NULL, s.p, size, NULL, &fd);
            } else if (t->handler == 'tmcd' || t->handler == 'tc64') {
                CMTimeCodeFormatDescriptionCreateFromBigEndianTimeCodeDescriptionData(NULL, s.p, size, NULL, &fd);
            } else if (t->handler == 'text' || t->handler == 'sbtl') {
                CMTextFormatDescriptionCreateFromBigEndianTextDescriptionData(NULL, s.p, size, NULL, t->handler == 'text' ? kCMMediaType_Text : kCMMediaType_Subtitle, &fd);
            } else if (t->handler == 'clcp') {
                CMClosedCaptionFormatDescriptionCreateFromBigEndianClosedCaptionDescriptionData(NULL, s.p, size, NULL, &fd);
            }
            if (!fd) {
                CMMediaType mt = t->handler == 'vide' ? kCMMediaType_Video
                                 : t->handler == 'soun' ? kCMMediaType_Audio
                                 : t->handler == 'tmcd' || t->handler == 'tc64' ? kCMMediaType_TimeCode
                                 : t->handler == 'sbtl' ? kCMMediaType_Subtitle
                                 : t->handler == 'clcp' ? kCMMediaType_ClosedCaption
                                 : t->handler == 'meta' ? kCMMediaType_Metadata
                                 : t->handler == 'text' ? kCMMediaType_Text
                                                        : t->handler;
                CMFormatDescriptionCreate(NULL, mt, codec, NULL, &fd);
            }
            if (fd) {
                [t->formatDescriptions addObject:(__bridge id)fd];
                [t->storedDescriptions addObject:[NSData dataWithBytes:s.p length:size]];
                uint32_t reference = size >= 16 ? be16(s.p + 14) : 1;
                [fileOf addObject:@(reference >= 1 && reference <= fileCount ? files[reference - 1] : 0)];
                CFRelease(fd);
            }
            s.p += size;
            s.n -= size;
        }
    }
    if (!find_box(stbl, 'stsz', &stsz) && !find_box(stbl, 'stz2', &stsz))
        return;
    if (!find_box(stbl, 'stco', &stco)) {
        if (!find_box(stbl, 'co64', &stco))
            return;
        haveCo64 = true;
    }
    if (!find_box(stbl, 'stsc', &stsc) || !find_box(stbl, 'stts', &stts))
        return;
    bool compact = false;
    Span tmp;
    if (!find_box(stbl, 'stsz', &tmp))
        compact = true;
    if (stsz.n < 12)
        return;
    uint32_t uniform = compact ? 0 : be32(stsz.p + 4);
    uint32_t fieldSize = compact ? stsz.p[7] : 32;
    size_t count = be32(stsz.p + 8);
    if (!uniform && count * (fieldSize / 8.0) > stsz.n - 12)
        return;
    /* QuickTime's legacy audio tables count frames, each "sample" a frame */
    uint32_t legacyBytes = 0;
    if (t->handler == 'soun' && quickTime && [t->formatDescriptions count] && uniform == 1) {
        CMAudioFormatDescriptionRef fd = (__bridge CMAudioFormatDescriptionRef)t->formatDescriptions[0];
        const AudioStreamBasicDescription *a = CMAudioFormatDescriptionGetStreamBasicDescription(fd);
        if (a && a->mBytesPerFrame)
            legacyBytes = a->mBytesPerFrame;
    }
    t->samples = calloc(count ? count : 1, sizeof(AVFSample));
    t->sampleCount = count;
    for (size_t i = 0; i < count; i++) {
        uint32_t size = uniform;
        if (!uniform) {
            if (fieldSize == 32)
                size = be32(stsz.p + 12 + i * 4);
            else if (fieldSize == 16)
                size = be16(stsz.p + 12 + i * 2);
            else if (fieldSize == 8)
                size = stsz.p[12 + i];
            else
                size = (stsz.p[12 + i / 2] >> (i % 2 ? 0 : 4)) & 0xF;
        }
        if (legacyBytes)
            size = legacyBytes;
        t->samples[i].size = size;
        t->samples[i].sync = true;
        t->totalBytes += size;
    }
    /* chunks: where each sample is */
    uint32_t chunks = stco.n >= 8 ? be32(stco.p + 4) : 0;
    uint32_t entries = stsc.n >= 8 ? be32(stsc.p + 4) : 0;
    size_t sample = 0;
    for (uint32_t e = 0; e < entries && sample < count; e++) {
        const uint8_t *row = stsc.p + 8 + e * 12;
        if ((size_t)(row - stsc.p) + 12 > stsc.n)
            break;
        uint32_t first = be32(row), perChunk = be32(row + 4), desc = be32(row + 8);
        uint32_t last = e + 1 < entries && (size_t)(row + 12 - stsc.p) + 12 <= stsc.n ? be32(row + 12) - 1 : chunks;
        for (uint32_t c = first; c <= last && c >= 1 && c <= chunks && sample < count; c++) {
            uint64_t offset = haveCo64 ? be64(stco.p + 8 + (c - 1) * 8) : be32(stco.p + 8 + (c - 1) * 4);
            uint64_t chunkOffset = offset;
            size_t chunkFirstSample = sample;
            uint32_t inChunk = 0;
            for (uint32_t k = 0; k < perChunk && sample < count; k++, sample++, inChunk++) {
                t->samples[sample].offset = offset;
                t->samples[sample].description = desc ? desc - 1 : 0;
                t->samples[sample].file = desc >= 1 && desc <= fileOf.count ? fileOf[desc - 1].unsignedShortValue : 0;
                t->samples[sample].chunkIndex = c;
                t->samples[sample].chunkSampleIndex = k;
                t->samples[sample].chunkHasUniformSampleSizes = uniform != 0;
                offset += t->samples[sample].size;
            }
            for (size_t i = chunkFirstSample; i < sample; i++) {
                t->samples[i].chunkOffset = chunkOffset;
                t->samples[i].chunkLength = offset - chunkOffset;
                t->samples[i].chunkSampleCount = inChunk;
            }
        }
    }
    /* times */
    uint32_t sttsCount = stts.n >= 8 ? be32(stts.p + 4) : 0;
    int64_t dts = 0;
    sample = 0;
    for (uint32_t e = 0; e < sttsCount && sample < count && 8 + (e + 1) * 8 <= stts.n; e++) {
        uint32_t n = be32(stts.p + 8 + e * 8), delta = be32(stts.p + 12 + e * 8);
        for (uint32_t k = 0; k < n && sample < count; k++, sample++) {
            t->samples[sample].decodeTime = dts;
            t->samples[sample].duration = delta;
            dts += delta;
        }
    }
    if (find_box(stbl, 'ctts', &ctts) && ctts.n >= 8) {
        uint32_t n = be32(ctts.p + 4);
        sample = 0;
        for (uint32_t e = 0; e < n && sample < count && 8 + (e + 1) * 8 <= ctts.n; e++) {
            uint32_t c = be32(ctts.p + 8 + e * 8);
            int32_t off = (int32_t)be32(ctts.p + 12 + e * 8);
            for (uint32_t k = 0; k < c && sample < count; k++, sample++)
                t->samples[sample].compositionOffset = off;
        }
    }
    if (find_box(stbl, 'stss', &stss) && stss.n >= 8) {
        for (size_t i = 0; i < count; i++)
            t->samples[i].sync = false;
        uint32_t n = be32(stss.p + 4);
        for (uint32_t e = 0; e < n && 8 + (e + 1) * 4 <= stss.n; e++) {
            uint32_t s = be32(stss.p + 8 + e * 4);
            if (s >= 1 && s <= count)
                t->samples[s - 1].sync = true;
        }
    }
    Span sdtp;
    if (find_box(stbl, 'sdtp', &sdtp) && sdtp.n >= 4 + count) {
        t->hasDependencies = YES;
        for (size_t i = 0; i < count; i++)
            t->samples[i].dependency = sdtp.p[4 + i];
    }
}

/* How many packets before one its decoder starts with ('sgpd' of 'roll'). */
static void
read_roll(AVFTrack *t, Span group)
{
    size_t entries = group.n >= 1 && group.p[0] ? 16 : 12;
    if (group.n < entries + 2 || be32(group.p + 4) != 'roll' || !be32(group.p + entries - 4) || t->rolls)
        return;
    int distance = (int16_t)be16(group.p + entries);
    t->rolls = distance < 0 ? -distance : 1;
}

static AVFTrack *
read_track(Span trak, bool quickTime, NSURL *url)
{
    AVFTrack *t = [AVFTrack new];
    t->formatDescriptions = [NSMutableArray array];
    t->storedDescriptions = [NSMutableArray array];
    t->files = [NSMutableArray array];
    t->url = url;
    t->userData = [NSMutableArray array];
    t->metadata = [NSMutableArray array];
    t->matrix = CGAffineTransformIdentity;
    t->language = @"und";
    t->selfContained = YES;
    Span tkhd, mdia, edts, udta, tref;
    t->trackAssociationTypes = [NSMutableArray array];
    t->trackReferences = [NSMutableDictionary dictionary];
    if (find_box(trak, 'tref', &tref)) {
        Span references = tref, reference;
        uint32_t type;
        while (next_box(&references, &type, &reference)) {
            char name[5] = {(char)(type >> 24), (char)(type >> 16), (char)(type >> 8), (char)type, 0};
            NSString *association = [NSString stringWithCString:name encoding:NSASCIIStringEncoding];
            if (!association || reference.n % sizeof(uint32_t))
                continue;
            NSMutableArray<NSNumber *> *ids = [NSMutableArray arrayWithCapacity:reference.n / sizeof(uint32_t)];
            for (size_t offset = 0; offset + sizeof(uint32_t) <= reference.n; offset += sizeof(uint32_t))
                [ids addObject:@(be32(reference.p + offset))];
            if (ids.count) {
                t->trackReferences[association] = ids;
                [t->trackAssociationTypes addObject:association];
            }
        }
    }
    if (find_box(trak, 'tkhd', &tkhd) && tkhd.n >= 84) {
        uint32_t version = tkhd.p[0];
        t->flags = be32(tkhd.p) & 0xFFFFFF;
        const uint8_t *p = tkhd.p + 4;
        if (version == 1) {
            if (tkhd.n < 96)
                return nil;
            t->trackID = be32(p + 16);
            t->duration = be64(p + 24);
            p += 32;
        } else {
            t->trackID = be32(p + 8);
            t->duration = be32(p + 16);
            p += 20;
        }
        p += 8;
        t->layer = (int16_t)be16(p);
        t->alternateGroup = (int16_t)be16(p + 2);
        t->volume = (float)(int16_t)be16(p + 4) / 256;
        t->matrix = read_matrix(p + 8);
        t->dimensions = CGSizeMake(fixed1616(be32(p + 44)), fixed1616(be32(p + 48)));
    }
    if (find_box(trak, 'edts', &edts)) {
        Span elst;
        if (find_box(edts, 'elst', &elst) && elst.n >= 8) {
            uint32_t version = elst.p[0], n = be32(elst.p + 4);
            size_t entry = version == 1 ? 20 : 12;
            if (8 + n * entry <= elst.n) {
                t->edits = calloc(n ? n : 1, sizeof(AVFEdit));
                t->editCount = n;
                for (uint32_t i = 0; i < n; i++) {
                    const uint8_t *e = elst.p + 8 + i * entry;
                    if (version == 1) {
                        t->edits[i].duration = (int64_t)be64(e);
                        t->edits[i].mediaTime = (int64_t)be64(e + 8);
                        t->edits[i].rate = fixed1616(be32(e + 16));
                    } else {
                        t->edits[i].duration = be32(e);
                        t->edits[i].mediaTime = (int32_t)be32(e + 4);
                        t->edits[i].rate = fixed1616(be32(e + 8));
                    }
                    if (t->edits[i].mediaTime < 0)
                        t->edits[i].rate = 1; /* (0 is what AVMutableMovie marks gaps with) */
                }
            }
        }
    }
    if (find_box(trak, 'mdia', &mdia)) {
        Span mdhd, hdlr, minf;
        if (find_box(mdia, 'mdhd', &mdhd) && mdhd.n >= 24) {
            if (mdhd.p[0] == 1 && mdhd.n >= 36) {
                t->timescale = be32(mdhd.p + 20);
                t->mediaDuration = be64(mdhd.p + 24);
                t->language = packed_language(be16(mdhd.p + 32));
            } else {
                t->timescale = be32(mdhd.p + 12);
                t->mediaDuration = be32(mdhd.p + 16);
                t->language = packed_language(be16(mdhd.p + 20));
            }
            if (!quickTime && !be16(mdhd.p + (mdhd.p[0] == 1 && mdhd.n >= 36 ? 32 : 20)))
                t->language = @"und"; /* (0 is English only where Macintosh codes are) */
        }
        if (find_box(mdia, 'hdlr', &hdlr) && hdlr.n >= 12)
            t->handler = be32(hdlr.p + 8);
        Span elng;
        if (find_box(mdia, 'elng', &elng) && elng.n > 4)
            t->extendedLanguage = [[NSString alloc] initWithBytes:elng.p + 4 length:strnlen((const char *)elng.p + 4, elng.n - 4)
                                                         encoding:NSUTF8StringEncoding];
        if (find_box(mdia, 'minf', &minf)) {
            Span dinf, stbl;
            NSMutableData *files = [NSMutableData data];
            uint32_t fileCount = 0;
            if (find_box(minf, 'dinf', &dinf)) {
                Span dref;
                if (find_box(dinf, 'dref', &dref) && dref.n >= 8) {
                    Span list = {dref.p + 8, dref.n - 8}, entry;
                    uint32_t kind, count = be32(dref.p + 4);
                    while (fileCount < count && fileCount < UINT16_MAX && next_box(&list, &kind, &entry) && entry.n >= 4) {
                        uint16_t file = 0;
                        if (!(be32(entry.p) & 1)) {
                            AVFMediaFile *f = [AVFMediaFile new];
                            if (kind == 'url ') {
                                const char *text = (const char *)entry.p + 4;
                                NSString *location = [[NSString alloc] initWithBytes:text length:strnlen(text, entry.n - 4) encoding:NSUTF8StringEncoding];
                                f->url = location.length ? [NSURL URLWithString:location relativeToURL:url].absoluteURL : nil;
                            }
                            [t->files addObject:f];
                            file = (uint16_t)t->files.count;
                            t->selfContained = NO;
                        }
                        [files appendBytes:&file length:sizeof file];
                        fileCount++;
                    }
                }
            }
            if (t->handler != 'vide' && t->handler != 'soun') {
                Span rest = minf, body;
                uint32_t kind;
                while (!t->mediaHeader && next_box(&rest, &kind, &body))
                    if (kind == 'gmhd' || kind == 'nmhd' || kind == 'sthd' || kind == 'hmhd')
                        t->mediaHeader = [NSData dataWithBytes:body.p - 8 length:body.n + 8];
            }
            if (find_box(minf, 'stbl', &stbl)) {
                Span groups = stbl, group;
                uint32_t kind;
                while (next_box(&groups, &kind, &group))
                    if (kind == 'sgpd')
                        read_roll(t, group);
                read_sample_table(t, stbl, quickTime, files.bytes, fileCount);
            }
        }
    }
    Span tapt, aperture, tmeta;
    if (find_box(trak, 'tapt', &tapt)) {
        CGSize *sizes[] = {&t->cleanAperture, &t->productionAperture, &t->encodedPixels};
        const uint32_t kinds[] = {'clef', 'prof', 'enof'};
        for (int i = 0; i < 3; i++)
            if (find_box(tapt, kinds[i], &aperture) && aperture.n >= 12)
                *sizes[i] = CGSizeMake(fixed1616(be32(aperture.p + 4)), fixed1616(be32(aperture.p + 8)));
    }
    if (find_box(trak, 'meta', &tmeta))
        read_meta(tmeta, t->metadata);
    if (find_box(trak, 'udta', &udta)) {
        t->hasUserData = YES;
        read_udta(udta, quickTime, t->userData);
    }
    return t;
}

#pragma mark - Fragments

typedef struct {
    uint32_t trackID, description, duration, size, flags;
} FragmentDefaults;

/* Samples a fragment adds to a track, from *at on (which moves on past them); false: it's malformed. */
static bool
read_run(AVFTrack *t, Span trun, const FragmentDefaults *defaults, uint64_t base, uint64_t *at)
{
    if (trun.n < 8)
        return false;
    uint32_t flags = be32(trun.p) & 0xFFFFFF, count = be32(trun.p + 4), first = defaults->flags;
    const uint8_t *p = trun.p + 8, *end = trun.p + trun.n;
    size_t row = 4 * (!!(flags & 0x100) + !!(flags & 0x200) + !!(flags & 0x400) + !!(flags & 0x800));
    if ((size_t)(end - p) < 4u * (!!(flags & 1) + !!(flags & 4)))
        return false;
    if (flags & 1)
        *at = base + (uint64_t)(int64_t)(int32_t)be32(p), p += 4;
    if (flags & 4)
        first = be32(p), p += 4;
    if ((row && count > (size_t)(end - p) / row) || t->sampleCount + count > UINT32_MAX)
        return false;
    if (!count)
        return true;
    /* (a run that says nothing of its samples could claim any number of them) */
    if (!row && count > 1u << 24)
        return false;
    if (t->sampleCount + count > t->sampleRoom) {
        size_t room = MAX(t->sampleCount + count, t->sampleRoom * 2);
        AVFSample *more = realloc(t->samples, room * sizeof *more);
        if (!more)
            return false;
        t->samples = more, t->sampleRoom = room;
    }
    AVFSample *s = t->samples + t->sampleCount;
    uint32_t chunk = t->sampleCount ? s[-1].chunkIndex + 1 : 1;
    int64_t time = (int64_t)t->mediaDuration;
    uint64_t from = *at;
    for (uint32_t i = 0; i < count; i++) {
        s[i] = (AVFSample){.offset = *at, .size = defaults->size, .duration = defaults->duration, .decodeTime = time,
                           .description = defaults->description - 1, .chunkOffset = from, .chunkIndex = chunk, .chunkSampleIndex = i,
                           .chunkSampleCount = count, .chunkHasUniformSampleSizes = !(flags & 0x200)};
        uint32_t sampleFlags = i ? defaults->flags : first;
        if (flags & 0x100)
            s[i].duration = be32(p), p += 4;
        if (flags & 0x200)
            s[i].size = be32(p), p += 4;
        if (flags & 0x400)
            sampleFlags = be32(p), p += 4;
        if (flags & 0x800)
            s[i].compositionOffset = (int32_t)be32(p), p += 4;
        s[i].sync = !(sampleFlags & 0x10000);
        s[i].dependency = (uint8_t)(sampleFlags >> 20);
        t->hasDependencies |= s[i].dependency != 0;
        time += s[i].duration;
        *at += s[i].size;
        t->totalBytes += s[i].size;
    }
    for (uint32_t i = 0; i < count; i++)
        s[i].chunkLength = *at - from;
    t->sampleCount += count;
    t->mediaDuration = (uint64_t)time;
    return true;
}

/* A movie fragment, whose box is at an offset in the file. */
static bool
read_fragment(AVFMovie *m, Span moof, uint64_t offset, const FragmentDefaults *defaults, size_t count, uint32_t *sequence)
{
    Span mfhd, traf;
    if (!find_box(moof, 'mfhd', &mfhd) || mfhd.n < 8)
        return false;
    /* one that doesn't follow the last belongs to something else */
    uint32_t number = be32(mfhd.p + 4);
    if (m->fragments && number != *sequence + 1)
        return false;
    /* nothing of it counts if a track isn't in the movie */
    uint32_t type;
    for (Span s = moof; next_box(&s, &type, &traf);) {
        Span tfhd;
        size_t k = 0;
        if (type != 'traf')
            continue;
        if (!find_box(traf, 'tfhd', &tfhd) || tfhd.n < 8)
            return false;
        while (k < count && defaults[k].trackID != be32(tfhd.p + 4))
            k++;
        if (k == count)
            return false;
    }
    uint64_t end = offset; /* of the data of the 'traf' before */
    for (Span s = moof; next_box(&s, &type, &traf);) {
        Span tfhd, run;
        if (type != 'traf')
            continue;
        find_box(traf, 'tfhd', &tfhd);
        uint32_t flags = be32(tfhd.p) & 0xFFFFFF, trackID = be32(tfhd.p + 4);
        FragmentDefaults d = {0};
        for (size_t k = 0; k < count; k++)
            if (defaults[k].trackID == trackID)
                d = defaults[k];
        AVFTrack *t = nil;
        for (AVFTrack *each in m->tracks)
            if (each->trackID == trackID)
                t = each;
        const uint8_t *p = tfhd.p + 8;
        if (tfhd.n < 8 + 8u * !!(flags & 1) + 4u * (!!(flags & 2) + !!(flags & 8) + !!(flags & 0x10) + !!(flags & 0x20)))
            return false;
        uint64_t base = flags & 0x20000 ? offset : end;
        if (flags & 1)
            base = be64(p), p += 8;
        if (flags & 2)
            d.description = be32(p), p += 4;
        if (flags & 8)
            d.duration = be32(p), p += 4;
        if (flags & 0x10)
            d.size = be32(p), p += 4;
        if (flags & 0x20)
            d.flags = be32(p), p += 4;
        if (!t || !d.description || d.description > t->formatDescriptions.count)
            return false;
        Span group;
        if (find_box(traf, 'sgpd', &group))
            read_roll(t, group);
        uint64_t at = base;
        for (Span rest = traf; next_box(&rest, &type, &run);)
            if (type == 'trun' && !read_run(t, run, &d, base, &at))
                return false;
        end = at;
    }
    *sequence = number;
    m->fragments++;
    return true;
}

/* false: it doesn't say what the fragments of a track take for granted. */
static bool
read_fragments(AVFMovie *m, Span moov, NSData *data)
{
    Span mvex, body;
    uint32_t type, sequence = 0;
    if (!find_box(moov, 'mvex', &mvex))
        return true;
    m->takesFragments = YES;
    Span mehd;
    if (find_box(mvex, 'mehd', &mehd) && mehd.n >= 8 && m->timescale)
        m->durationHint = CMTimeMake(mehd.p[0] == 1 && mehd.n >= 12 ? (int64_t)be64(mehd.p + 4) : be32(mehd.p + 4), (int32_t)m->timescale);
    size_t count = 0;
    FragmentDefaults *defaults = calloc(m->tracks.count + 1, sizeof *defaults);
    for (Span s = mvex; next_box(&s, &type, &body);)
        if (type == 'trex' && body.n >= 24 && count < m->tracks.count)
            defaults[count++] = (FragmentDefaults){be32(body.p + 4), be32(body.p + 8), be32(body.p + 12), be32(body.p + 16), be32(body.p + 20)};
    if (count < m->tracks.count) {
        free(defaults);
        return false;
    }
    Span file = {data.bytes, data.length};
    const uint8_t *start = file.p;
    bool found = false;
    /* (samples that a broken movie or one that is being written doesn't have yet stay out of reach) */
    while (next_box(&file, &type, &body)) {
        const uint8_t *box = body.p - 8;
        if (type == 'moov' && found)
            break;
        found |= type == 'moov';
        if (type == 'moof' && found && !read_fragment(m, body, (uint64_t)(box - start), defaults, count, &sequence))
            break;
    }
    free(defaults);
    if (!m->fragments)
        return true;
    CMTime longest = kCMTimeZero;
    for (AVFTrack *t in m->tracks) {
        /* (pictures out of order may be shown after the last that is decoded would be) */
        int64_t ends = (int64_t)t->mediaDuration;
        for (size_t i = t->sampleCount; t->samples && i-- > 0 && i + 64 > t->sampleCount;)
            ends = MAX(ends, t->samples[i].decodeTime + t->samples[i].compositionOffset + (int64_t)t->samples[i].duration);
        CMTime lasts = kCMTimeZero;
        int32_t scale = (int32_t)(t->timescale ?: 600);
        if (!t->editCount) {
            t->grown = lasts = CMTimeMake(ends, scale);
        } else {
            AVFEdit *last = &t->edits[t->editCount - 1];
            for (size_t i = 0; i + 1 < t->editCount; i++)
                lasts = CMTimeAdd(lasts, CMTimeMake(t->edits[i].duration, (int32_t)m->timescale));
            CMTime whole = CMTimeMake(ends - last->mediaTime, scale), before = CMTimeMake(last->duration, (int32_t)m->timescale);
            if (last->mediaTime >= 0 && last->rate == 1 && CMTimeCompare(whole, before) > 0) {
                /* what comes after the part in the movie is added to it, in a scale that fits both */
                t->grown = last->duration ? CMTimeAdd(before, CMTimeSubtract(whole, before)) : whole;
                t->grownMedia = whole;
                last->duration = CMTimeConvertScale(whole, (int32_t)m->timescale, kCMTimeRoundingMethod_RoundHalfAwayFromZero).value;
                lasts = CMTimeAdd(lasts, t->grown);
            } else {
                lasts = CMTimeAdd(lasts, before);
            }
        }
        t->duration = (uint64_t)CMTimeConvertScale(lasts, (int32_t)m->timescale, kCMTimeRoundingMethod_RoundHalfAwayFromZero).value;
        m->duration = MAX(m->duration, t->duration);
        if (t->editCount) /* (edits are in the movie's scale) */
            lasts = CMTimeMake((int64_t)t->duration, (int32_t)m->timescale);
        if (CMTimeCompare(lasts, longest) > 0)
            longest = lasts;
    }
    m->grown = longest;
    return true;
}

uint32_t
AVFAACPriming(FourCharCode format)
{
    switch (format) {
    case kAudioFormatMPEG4AAC: case kAudioFormatMPEG4AAC_HE: case kAudioFormatMPEG4AAC_HE_V2:
        return 2112;
    case kAudioFormatMPEG4AAC_LD:
        return 512;
    case kAudioFormatMPEG4AAC_ELD:
        return 256;
    }
    return 0;
}

/* AAC starts with what its encoder needed, also where no edit says so. */
static uint32_t
implied_priming(AVFTrack *t)
{
    if (t->handler != 'soun' || t->editCount || !t->formatDescriptions.count)
        return 0;
    return AVFAACPriming(CMFormatDescriptionGetMediaSubType((__bridge CMFormatDescriptionRef)t->formatDescriptions[0]));
}

/* Nor does an edit that comes without a roll group: it counts from after that. Yet what Apple's say of it is that it starts
   there at the earliest, and that it's as much shorter as it said it started before. */
static bool
skip_before_edit(AVFMovie *m, AVFTrack *t)
{
    if (t->handler != 'soun' || !t->editCount || t->rolls || t->gapless || !t->formatDescriptions.count || !m->timescale || !t->timescale)
        return false;
    AVFEdit *last = &t->edits[t->editCount - 1];
    int64_t priming = AVFAACPriming(CMFormatDescriptionGetMediaSubType((__bridge CMFormatDescriptionRef)t->formatDescriptions[0]));
    if (!priming || last->mediaTime < 0 || last->rate != 1)
        return false;
    int64_t shown = MAX(last->mediaTime, priming);
    t->hidden = shown - last->mediaTime;
    t->skipped = last->mediaTime + priming - shown;
    last->mediaTime = shown;
    if (!t->hidden)
        return false;
    CMTime less = CMTimeMake(t->hidden, (int32_t)t->timescale);
    CMTime lasts = CMTimeSubtract(CMTIME_IS_VALID(t->grown) ? t->grown : CMTimeMake(last->duration, (int32_t)m->timescale), less);
    if (CMTimeCompare(lasts, kCMTimeZero) < 0)
        lasts = kCMTimeZero;
    t->grown = lasts;
    t->grownMedia = CMTIME_IS_VALID(t->grownMedia) ? CMTimeSubtract(t->grownMedia, less) : lasts;
    int64_t before = (int64_t)t->duration - last->duration;
    last->duration = CMTimeConvertScale(lasts, (int32_t)m->timescale, kCMTimeRoundingMethod_RoundHalfAwayFromZero).value;
    t->duration = (uint64_t)(before + last->duration);
    return true;
}

static void
skip_priming(AVFMovie *m)
{
    bool any = false;
    for (AVFTrack *t in m->tracks) {
        any |= skip_before_edit(m, t);
        uint32_t priming = implied_priming(t);
        if (!priming || !m->timescale || !t->timescale || t->mediaDuration <= priming)
            continue;
        uint64_t before = priming * (uint64_t)m->timescale / t->timescale;
        uint64_t lasts = t->duration > before ? t->duration - before : 0;
        t->edits = calloc(1, sizeof *t->edits);
        t->edits[0] = (AVFEdit){(int64_t)lasts, priming, 1};
        t->editCount = 1;
        t->gapless = YES;
        t->implied = priming;
        t->duration = lasts;
        if (CMTIME_IS_VALID(t->grown))
            t->grown = CMTimeSubtract(t->grown, CMTimeMake(priming, (int32_t)t->timescale));
        any = true;
    }
    if (!any)
        return;
    m->duration = 0;
    CMTime longest = kCMTimeZero;
    for (AVFTrack *t in m->tracks) {
        m->duration = MAX(m->duration, t->duration);
        CMTime lasts = CMTimeMake((int64_t)t->duration, (int32_t)m->timescale);
        if (CMTIME_IS_VALID(t->grown)) {
            lasts = t->grown;
            for (size_t i = 0; i + 1 < t->editCount; i++)
                lasts = CMTimeAdd(lasts, CMTimeMake(t->edits[i].duration, (int32_t)m->timescale));
        }
        if (CMTimeCompare(lasts, longest) > 0)
            longest = lasts;
    }
    m->grown = longest;
}

/* iTunes' note of the frames an encoder put before and after the sound, for files without an edit that says so. */
static void
read_gapless(AVFMovie *m, AVFTrack *t)
{
    if (t->handler != 'soun' || t->editCount || !t->timescale || !m->timescale)
        return;
    for (AVFMetadataEntry *e in m->metadata) {
        unsigned zero, priming, remainder;
        unsigned long long valid;
        if (![e->key isEqual:@"com.apple.iTunes.iTunSMPB"] || ![e->value isKindOfClass:NSString.class])
            continue;
        if (sscanf([e->value UTF8String], " %x %x %x %llx", &zero, &priming, &remainder, &valid) != 4 || !valid ||
            priming > t->mediaDuration || valid > t->mediaDuration - priming)
            return;
        uint64_t lasts = (uint64_t)llround((double)valid * m->timescale / t->timescale);
        free(t->edits);
        t->edits = calloc(1, sizeof *t->edits);
        t->edits[0] = (AVFEdit){(int64_t)lasts, priming, 1};
        t->editCount = 1;
        t->gapless = YES;
        t->duration = m->duration = lasts;
        return;
    }
}

@implementation AVFMovie

- (CMTime)lasts { return CMTIME_IS_VALID(grown) ? grown : CMTimeMake((int64_t)duration, (int32_t)(timescale ? timescale : 600)); }

+ (instancetype)movieWithData:(NSData *)data error:(NSError **)error { return [self movieWithData:data URL:nil error:error]; }

+ (instancetype)movieWithData:(NSData *)data URL:(NSURL *)url error:(NSError **)error
{
    Span file = {data.bytes, data.length};
    AVFMovie *m = [AVFMovie new];
    m->data = data;
    m->quickTime = YES;
    m->rate = 1;
    m->volume = 1;
    m->matrix = CGAffineTransformIdentity;
    m->tracks = [NSMutableArray array];
    m->userData = [NSMutableArray array];
    m->metadata = [NSMutableArray array];
    Span ftyp, moov;
    if (find_box(file, 'ftyp', &ftyp) && ftyp.n >= 4) {
        m->majorBrand = be32(ftyp.p);
        m->quickTime = m->majorBrand == 'qt  ';
    }
    if (!find_box(file, 'moov', &moov)) {
        if (error)
            *error = not_a_movie();
        return nil;
    }
    Span mvhd, udta, meta;
    if (find_box(moov, 'mvhd', &mvhd) && mvhd.n >= 100) {
        const uint8_t *p = mvhd.p + 4;
        if (mvhd.p[0] == 1 && mvhd.n >= 112) {
            m->creationTime = be64(p);
            m->timescale = be32(p + 16);
            m->duration = be64(p + 20);
            m->nextTrackID = be32(mvhd.p + 108);
            p += 28;
        } else if (mvhd.p[0] == 0) {
            m->creationTime = be32(p);
            m->timescale = be32(p + 8);
            m->duration = be32(p + 12);
            m->nextTrackID = be32(mvhd.p + 96);
            p += 16;
        } else {
            if (error)
                *error = not_a_movie();
            return nil;
        }
        m->rate = fixed1616(be32(p));
        m->volume = (float)(int16_t)be16(p + 4) / 256;
        m->matrix = read_matrix(p + 16);
    } else {
        if (error)
            *error = not_a_movie();
        return nil;
    }
    uint32_t type;
    Span body;
    Span s = moov;
    while (next_box(&s, &type, &body))
        if (type == 'trak') {
            AVFTrack *t = read_track(body, m->quickTime, url);
            if (t && !t->unknownSound)
                [m->tracks addObject:t];
        }
    if (find_box(moov, 'udta', &udta)) {
        m->hasUserData = YES;
        read_udta(udta, m->quickTime, m->userData);
        Span umeta;
        if (find_box(udta, 'meta', &umeta))
            read_meta(umeta, m->metadata);
    }
    if (find_box(moov, 'meta', &meta))
        read_meta(meta, m->metadata);
    if (m->tracks.count == 1)
        read_gapless(m, m->tracks[0]);
    if (!read_fragments(m, moov, data)) {
        if (error)
            *error = not_a_movie();
        return nil;
    }
    skip_priming(m);
    (void)fixed0230;
    return m;
}

@end
