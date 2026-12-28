/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Metadata items as a file has them: iTunes' list, QuickTime's metadata, QuickTime's user data and ISO's and 3GPP's.
 * A file type has some of these; items of another kind are written under the key that says the same, if there is one
 * (as macOS has it, seen from the files that it writes), and left out otherwise:
 *
 *   QuickTime       iTunes' items (a track's as QuickTime's metadata), QuickTime's metadata and user data
 *   MPEG-4, 3GPP    ISO's user data
 *   iTunes' (M4A)   the movie's in iTunes' list, or ISO's user data if they are in another language than English,
 *                   which the list can't say; ISO's user data in both. Tracks have ISO's.
 */
#import <AVFoundation/AVFoundation.h>
#import "AVFBoxes.h"
#import "AVFInternal.h"

extern const char *uloc_getISO3Language(const char *locale); /* (ICU's) */

#define QT "com.apple.quicktime."

/* What says the same in each. The first row with a key counts. */
static const struct {
    uint32_t itunes;
    const char *quickTime;
    uint32_t user, iso;
} same[] = {
    {'\251alb', QT "album", '\251alb', 0},
    {'\251arg', QT "arranger", '\251arg', 0},
    {'\251ART', QT "artist", '\251ART', 'perf'},
    {'\251aut', QT "author", '\251aut', 'auth'},
    {'\251wrt', QT "composer", '\251wrt', 0},
    {'cprt', QT "copyright", '\251cpy', 'cprt'},
    {'\251src', QT "credits", '\251src', 0},
    {'\251des', QT "description", '\251des', 'dscp'},
    {'\251dir', QT "director", '\251dir', 'perf'},
    {'\251enc', QT "encodedby", '\251enc', 0},
    {'\251ope', QT "originalartist", '\251ope', 'perf'},
    {'\251prf', QT "performer", '\251prf', 'perf'},
    {'\251phg', QT "phonogramrights", '\251phg', 0},
    {'\251prd', QT "producer", '\251prd', 'perf'},
    {'\251pub', QT "publisher", '\251pub', 'perf'},
    {'\251mak', QT "make", '\251mak', 0},
    {'\251day', QT "creationdate", '\251day', 'date'},
    {'\251nam', QT "displayname", '\251nam', 'titl'},
    {'\251cmt', QT "comment", '\251cmt', 0},
    {'\251gen', QT "genre", '\251gen', 'gnre'},
    {'\251nam', QT "title", 'tnam', 'titl'},
    {'\251des', QT "information", '\251inf', 'dscp'},
    {0, QT "location.ISO6709", '\251xyz', 'loci'},
    {0, QT "year", 0, 'yrrc'},
    {0, QT "rating.user", 0, 'urat'},
    {0, QT "collection.user", 0, 'coll'},
    {0, NULL, 'tagc', 'tagc'},
};

/* ISO's user data elsewhere */
static const struct {
    uint32_t iso, itunes;
    const char *quickTime;
    uint32_t user;
} isos[] = {
    {'auth', '\251aut', QT "author", 0},     {'cprt', 'cprt', QT "copyright", 0},      {'dscp', '\251des', QT "description", 0},
    {'gnre', 0, QT "genre", 0},             {'coll', 0, QT "collection.user", 0},     {'loci', 0, QT "location.ISO6709", 0},
    {'perf', '\251prf', QT "performer", 0},  {'titl', '\251nam', QT "displayname", 0},  {'date', 0, QT "creationdate", 0},
    {'yrrc', '\251day', QT "year", 0},       {'urat', 0, QT "rating.user", 0},         {'tagc', 0, NULL, 'tagc'},
};

static const struct {
    const char *common;
    uint32_t itunes;
    const char *quickTime;
    uint32_t user, iso;
} commons[] = {
    {"title", '\251nam', QT "displayname", 0, 'titl'},
    {"subject", 0, QT "keywords", 0, 0},
    {"description", '\251des', QT "description", 0, 'dscp'},
    {"publisher", '\251pub', QT "publisher", 0, 0},
    {"contributor", '\251ope', QT "performer", 0, 'perf'},
    {"creationDate", 0, QT "creationdate", 0, 'date'},
    {"type", 'gnre', NULL, '\251gen', 0},
    {"format", 0, NULL, '\251fmt', 0},
    {"identifier", 0, QT "content.identifier", 0, 0},
    {"source", '\251src', NULL, '\251src', 0},
    {"location", 0, QT "location.ISO6709", 0, 'loci'},
    {"copyrights", 'cprt', QT "copyright", 0, 'cprt'},
    {"albumName", '\251alb', QT "album", 0, 0},
    {"author", '\251aut', QT "author", 0, 'auth'},
    {"artist", '\251ART', QT "artist", 0, 0},
    {"artwork", 'covr', QT "artwork", 0, 0},
    {"make", 0, QT "make", 0, 0},
    {"model", 0, QT "model", 0, 0},
    {"software", '\251too', QT "software", 0, 'swre'},
    {"accessibilityDescription", 0, QT "accessibility.description", 0, 'ades'},
};

#pragma mark Values

static uint16_t
language_code(NSString *tag)
{
    return writer_language_code(tag ? @(uloc_getISO3Language([tag stringByReplacingOccurrencesOfString:@"-" withString:@"_"].UTF8String)) : nil);
}

/* A tag's two letters for the country, or 0. */
static uint16_t
country_code(NSString *tag)
{
    NSArray<NSString *> *parts = [tag componentsSeparatedByString:@"-"];
    for (NSUInteger i = 1; i < parts.count; i++)
        if (parts[i].length == 2) {
            NSString *p = parts[i].uppercaseString;
            return (uint16_t)([p characterAtIndex:0] << 8 | ([p characterAtIndex:1] & 0xFF));
        }
    return 0;
}

static BOOL
typed(AVMetadataItem *m, CFStringRef type)
{
    return [m.dataType isEqualToString:(__bridge NSString *)type];
}

static NSString *
text_of(id value)
{
    if ([value isKindOfClass:[NSDate class]])
        return [[NSISO8601DateFormatter new] stringFromDate:value];
    return [value isKindOfClass:[NSString class]] ? value : nil;
}

/* 'data', for QuickTime's metadata and iTunes' list, which has no languages, floats or numbers without a sign. */
static NSData *
data_box(AVMetadataItem *m, BOOL iTunes)
{
    id v = m.value;
    uint32_t kind = 0;
    NSData *bytes = nil;
    if ([v isKindOfClass:[NSData class]]) {
        kind = typed(m, kCMMetadataBaseDataType_JPEG) ? 13 : typed(m, kCMMetadataBaseDataType_PNG) ? 14
             : typed(m, kCMMetadataBaseDataType_BMP) ? 27 : typed(m, kCMMetadataBaseDataType_GIF) && iTunes ? 12 : 0;
        bytes = v;
    } else if ([v isKindOfClass:[NSNumber class]]) {
        static const struct {
            const CFStringRef *type;
            int size, sign;
        } integers[] = {
            {&kCMMetadataBaseDataType_SInt8, 1, 1}, {&kCMMetadataBaseDataType_SInt16, 2, 1}, {&kCMMetadataBaseDataType_SInt32, 4, 1},
            {&kCMMetadataBaseDataType_SInt64, 8, 1}, {&kCMMetadataBaseDataType_UInt8, 1, 0}, {&kCMMetadataBaseDataType_UInt16, 2, 0},
            {&kCMMetadataBaseDataType_UInt32, 4, 0}, {&kCMMetadataBaseDataType_UInt64, 8, 0},
        };
        BOOL real = CFNumberIsFloatType((__bridge CFNumberRef)v);
        int size = (int)CFNumberGetByteSize((__bridge CFNumberRef)v), sign = 1;
        if (typed(m, kCMMetadataBaseDataType_Float32) || typed(m, kCMMetadataBaseDataType_Float64))
            real = YES, size = iTunes ? size : typed(m, kCMMetadataBaseDataType_Float32) ? 4 : 8;
        for (size_t i = 0; i < sizeof integers / sizeof *integers; i++)
            if (typed(m, *integers[i].type)) {
                real = NO, size = integers[i].size, sign = integers[i].sign;
                if (!sign && (iTunes || size == 8)) /* (in four bytes, if they are enough) */
                    size = [v unsignedLongLongValue] > (iTunes ? INT32_MAX : UINT32_MAX) ? 8 : 4;
            }
        uint64_t bits = (uint64_t)[v longLongValue];
        if (real && !iTunes) {
            kind = size == 4 ? 23 : 24;
            float f = [v floatValue];
            double d = [v doubleValue];
            uint32_t half;
            memcpy(&half, &f, 4);
            memcpy(&bits, &d, 8);
            if (size == 4)
                bits = half;
        } else {
            kind = sign || iTunes ? 21 : 22;
        }
        NSMutableData *n = [NSMutableData data];
        for (int i = size - 1; i >= 0; i--)
            w8(n, (uint32_t)(bits >> i * 8) & 0xFF);
        bytes = n;
    } else if ([v isKindOfClass:[NSString class]] || ([v isKindOfClass:[NSDate class]] && !iTunes)) {
        kind = typed(m, kCMMetadataBaseDataType_UTF16) ? 2 : 1;
        if (kind == 1 && m.dataType && !typed(m, kCMMetadataBaseDataType_UTF8))
            return nil;
        bytes = [text_of(v) dataUsingEncoding:kind == 2 ? NSUTF16BigEndianStringEncoding : NSUTF8StringEncoding];
    }
    if (!bytes)
        return nil;
    NSMutableData *data = [NSMutableData data];
    BOOL said = !iTunes && m.extendedLanguageTag;
    w32(data, kind), w16(data, said ? country_code(m.extendedLanguageTag) : 0), w16(data, said ? language_code(m.extendedLanguageTag) : 0);
    [data appendData:bytes];
    return box('data', data);
}

/* A language and a text, in UTF-16 if the item says so, and its zero. */
static NSData *
language_text(AVMetadataItem *m, NSString *text, uint16_t language, BOOL iso)
{
    NSMutableData *d = [NSMutableData data];
    w32(d, 0), w16(d, language);
    if (typed(m, kCMMetadataBaseDataType_UTF16) && (!iso || [m.keySpace isEqualToString:AVMetadataKeySpaceISOUserData])) { /* (what comes from elsewhere is in UTF-8) */
        w16(d, 0xFEFF);
        [d appendData:[text dataUsingEncoding:NSUTF16BigEndianStringEncoding]];
        w16(d, 0);
    } else {
        [d appendData:[text dataUsingEncoding:NSUTF8StringEncoding]];
        w8(d, 0);
    }
    return d;
}

#pragma mark Lists

/* The boxes that one file's or track's items become. */
@interface AVFMetadataLists : NSObject {
@public
    NSMutableArray<AVMetadataItem *> *quickTime;
    NSMutableArray<NSString *> *quickTimeKeys;
    NSMutableArray<NSData *> *iTunes;
    NSMutableArray<NSNumber *> *userKeys, *isoKeys;                 /* (isoKeys: with the language of texts) */
    NSMutableDictionary<NSNumber *, NSData *> *user, *iso;
    NSMutableArray<NSData *> *others;                              /* user data that may be there more than once */
}
@end

@implementation AVFMetadataLists
- (instancetype)init
{
    if ((self = [super init])) {
        quickTime = [NSMutableArray array], quickTimeKeys = [NSMutableArray array], iTunes = [NSMutableArray array];
        userKeys = [NSMutableArray array], isoKeys = [NSMutableArray array], others = [NSMutableArray array];
        user = [NSMutableDictionary dictionary], iso = [NSMutableDictionary dictionary];
    }
    return self;
}

- (void)addQuickTime:(AVMetadataItem *)m key:(NSString *)key
{
    [quickTime addObject:m], [quickTimeKeys addObject:key];
}

- (void)addiTunes:(AVMetadataItem *)m key:(uint32_t)key
{
    NSData *data = data_box(m, YES);
    if (data)
        [iTunes addObject:boxes(key, @[ data ])];
}

- (void)addUser:(AVMetadataItem *)m key:(uint32_t)key
{
    id v = m.value;
    NSString *text = [v isKindOfClass:[NSDate class]] && key != (uint32_t)'\251day' ? nil : text_of(v);
    if (key >> 24 == 0xA9) {
        if (!text)
            return;
        /* In no language: Macintosh text. What that hasn't is written in UTF-8 (on macOS, as question marks). */
        NSData *bytes = m.extendedLanguageTag ? nil : [text dataUsingEncoding:NSMacOSRomanStringEncoding];
        uint16_t language = bytes ? 0x7FFF : language_code(m.extendedLanguageTag);
        bytes = bytes ?: [text dataUsingEncoding:NSUTF8StringEncoding];
        if (bytes.length > UINT16_MAX)
            return;
        NSMutableData *d = [NSMutableData dataWithData:user[@(key)] ?: NSData.data]; /* (in each language, in one box) */
        w16(d, (uint32_t)bytes.length), w16(d, language);
        [d appendData:bytes];
        if (!user[@(key)])
            [userKeys addObject:@(key)];
        user[@(key)] = d;
    } else if (key == 'tnam') {
        if (text)
            [others addObject:box(key, language_text(m, text, language_code(m.extendedLanguageTag), NO))];
    } else if (key == 'tagc' || (key == 'name' && text)) {
        if (text)
            [others addObject:box(key, [text dataUsingEncoding:NSUTF8StringEncoding])];
    } else if ([v isKindOfClass:[NSData class]]) {
        [others addObject:box(key, v)];
    }
}

/* english: what has no language is in English. */
- (void)addISO:(AVMetadataItem *)m key:(uint32_t)key english:(BOOL)english
{
    id v = m.value;
    NSString *text = text_of(v), *tag = m.extendedLanguageTag ?: (english || key == 'cprt' ? @"en" : nil);
    uint16_t language = 0;
    NSMutableData *d = [NSMutableData data];
    switch (key) {
    case 'titl': case 'auth': case 'cprt': case 'dscp': case 'gnre': case 'perf': case 'coll': case 'ades': case 'swre':
        if (![v isKindOfClass:[NSString class]])
            return;
        language = language_code(tag);
        [d appendData:language_text(m, text, language, YES)];
        break;
    case 'loci': {
        const char *p = [v isKindOfClass:[NSString class]] ? text.UTF8String : "";
        double where[3] = {0};
        int count = 0;
        for (char *end; count < 3; count++, p = end) {
            where[count] = strtod(p, &end);
            if (end == p)
                break;
        }
        if (!count)
            return;
        language = language_code(tag);
        w32(d, 0), w16(d, language), w8(d, 0), w8(d, 0); /* no name, no role */
        w32(d, (uint32_t)(int32_t)lround(where[1] * 65536)), w32(d, (uint32_t)(int32_t)lround(where[0] * 65536));
        w32(d, (uint32_t)(int32_t)lround(where[2] * 65536)), w16(d, 0); /* on no body, with no notes */
        break;
    }
    case 'yrrc': case 'urat': {
        BOOL number = [v isKindOfClass:[NSNumber class]], year = key == 'yrrc' && [v isKindOfClass:[NSString class]] && [m.keySpace isEqualToString:AVMetadataKeySpaceQuickTimeMetadata];
        if (!number && !year)
            return;
        w32(d, 0);
        if (key == 'urat')
            w32(d, (uint32_t)[v intValue] & 0xFF);
        else
            w16(d, (uint32_t)[v intValue] & 0xFFFF);
        break;
    }
    case 'date': case 'tagc':
        if (!text || (key == 'tagc' && ![v isKindOfClass:[NSString class]]))
            return;
        [d appendData:[text dataUsingEncoding:NSUTF8StringEncoding]];
        break;
    default:
        if ([v isKindOfClass:[NSData class]])
            [others addObject:box(key, v)];
        return;
    }
    if (key == 'tagc') {
        [others addObject:box(key, d)];
        return;
    }
    /* one for each language: the last */
    NSNumber *name = @((uint64_t)key << 16 | language);
    if (!iso[name])
        [isoKeys addObject:name];
    iso[name] = d;
}

- (NSArray<NSData *> *)boxes
{
    NSMutableArray *out = [NSMutableArray array], *inUser = [NSMutableArray array];
    if (iTunes.count)
        [inUser addObject:full_box('meta', 0, ^(NSMutableData *d) {
            [d appendData:full_box('hdlr', 0, ^(NSMutableData *h) {
                w32(h, 0), w32(h, 'mdir'), w32(h, 'appl'), w32(h, 0), w32(h, 0), w8(h, 0);
            })];
            [d appendData:boxes('ilst', self->iTunes)];
        })];
    for (NSNumber *key in userKeys)
        [inUser addObject:box(key.unsignedIntValue, user[key])];
    for (NSNumber *key in isoKeys)
        [inUser addObject:box((uint32_t)(key.unsignedLongLongValue >> 16), iso[key])];
    [inUser addObjectsFromArray:others];
    NSMutableArray<NSString *> *keys = [NSMutableArray array];
    NSMutableArray<NSData *> *items = [NSMutableArray array];
    [quickTime enumerateObjectsUsingBlock:^(AVMetadataItem *m, NSUInteger i, BOOL *stop) {
        NSData *data = data_box(m, NO);
        if (!data)
            return;
        [keys addObject:self->quickTimeKeys[i]];
        [items addObject:boxes((uint32_t)keys.count, @[ data ])];
    }];
    if (keys.count)
        [out addObject:boxes('meta', @[
            full_box('hdlr', 0, ^(NSMutableData *d) { w32(d, 0), w32(d, 'mdta'), w32(d, 0), w32(d, 0), w32(d, 0), w16(d, 0); }),
            full_box('keys', 0, ^(NSMutableData *d) {
                w32(d, (uint32_t)keys.count);
                for (NSString *key in keys) {
                    NSData *k = [key dataUsingEncoding:NSUTF8StringEncoding];
                    w32(d, (uint32_t)(8 + k.length)), w32(d, 'mdta');
                    [d appendData:k];
                }
            }),
            boxes('ilst', items)
        ])];
    if (inUser.count)
        [out addObject:boxes('udta', inUser)];
    return out;
}
@end

#pragma mark Items

/* An item's text under another key, where only texts are taken over; dates and languages as asked. */
static AVMetadataItem *
as_text(AVMetadataItem *m, NSString *value, NSString *language)
{
    AVMutableMetadataItem *t = [AVMutableMetadataItem metadataItem];
    t.value = value;
    t.extendedLanguageTag = language;
    return t;
}

static uint32_t
code_of(id key)
{
    if ([key isKindOfClass:[NSNumber class]])
        return [key unsignedIntValue];
    NSData *four = [key isKindOfClass:[NSString class]] ? [key dataUsingEncoding:NSMacOSRomanStringEncoding] : nil;
    if (four.length != 4)
        return 0;
    const uint8_t *b = four.bytes;
    return (uint32_t)b[0] << 24 | (uint32_t)b[1] << 16 | (uint32_t)b[2] << 8 | b[3];
}

/* One of iTunes' own-named items: "com.apple.iTunes.NAME". */
static NSData *
named_item(AVMetadataItem *m)
{
    NSString *key = [m.key isKindOfClass:[NSString class]] ? (NSString *)m.key : nil, *mean = @"com.apple.iTunes";
    if (![key hasPrefix:[mean stringByAppendingString:@"."]]) {
        NSRange dot = [key rangeOfString:@"." options:NSBackwardsSearch];
        if (!key || dot.location == NSNotFound)
            return nil;
        mean = [key substringToIndex:dot.location];
    }
    NSData *data = data_box(m, YES);
    if (!data)
        return nil;
    NSString *name = [key substringFromIndex:mean.length + 1];
    return boxes('----', @[
        full_box('mean', 0, ^(NSMutableData *d) { [d appendData:[mean dataUsingEncoding:NSUTF8StringEncoding]]; }),
        full_box('name', 0, ^(NSMutableData *d) { [d appendData:[name dataUsingEncoding:NSUTF8StringEncoding]]; }), data
    ]);
}

static int
order(AVMetadataItem *m)
{
    NSArray *spaces = @[ AVMetadataKeySpaceQuickTimeMetadata, AVMetadataKeySpaceQuickTimeUserData, AVMetadataKeySpaceiTunes, AVMetadataKeySpaceCommon ];
    NSUInteger i = m.keySpace ? [spaces indexOfObject:m.keySpace] : NSNotFound;
    return i == NSNotFound ? 4 : code_of(m.key) == 'tnam' ? 0 : (int)i;
}

NSArray<NSData *> *
AVFMetadataBoxes(NSArray<AVMetadataItem *> *metadata, AVFileType fileType, BOOL track)
{
    BOOL quickTime = [fileType isEqualToString:AVFileTypeQuickTimeMovie];
    BOOL list = !track && ([fileType isEqualToString:AVFileTypeAppleM4A] || [fileType isEqualToString:AVFileTypeAppleM4V]);
    AVFMetadataLists *lists = [AVFMetadataLists new];
    if (!quickTime) /* (of two that become one, the later stays) */
        metadata = [metadata sortedArrayWithOptions:NSSortStable usingComparator:^NSComparisonResult(AVMetadataItem *a, AVMetadataItem *b) {
            return order(a) < order(b) ? NSOrderedAscending : order(a) > order(b) ? NSOrderedDescending : NSOrderedSame;
        }];
    for (AVMetadataItem *m in metadata) {
        NSString *space = m.keySpace, *key = [m.key isKindOfClass:[NSString class]] ? (NSString *)m.key : nil;
        uint32_t code = code_of(m.key);
        NSString *text = [m.value isKindOfClass:[NSString class]] ? (NSString *)m.value : nil;
        BOOL listed = list && (!m.extendedLanguageTag || language_code(m.extendedLanguageTag) == writer_language_code(@"eng"));
        if ([space isEqualToString:@"itlk"]) {
            NSData *item = list || (quickTime && !track) ? named_item(m) : nil;
            if (item)
                [lists->iTunes addObject:item];
        } else if ([space isEqualToString:AVMetadataKeySpaceiTunes]) {
            if (list || (quickTime && !track)) {
                [lists addiTunes:m key:code];
                continue;
            }
            for (size_t i = 0; text && i < sizeof same / sizeof *same; i++)
                if (same[i].itunes == code) {
                    if (quickTime)
                        [lists addQuickTime:as_text(m, text, @"en") key:@(same[i].quickTime)];
                    else if (same[i].iso && same[i].iso != 'date' && same[i].iso != 'gnre')
                        [lists addISO:m key:same[i].iso english:YES];
                    break;
                }
        } else if ([space isEqualToString:AVMetadataKeySpaceQuickTimeMetadata] || [space isEqualToString:AVMetadataKeySpaceQuickTimeUserData]) {
            BOOL user = [space isEqualToString:AVMetadataKeySpaceQuickTimeUserData];
            if (quickTime) {
                if (user && code)
                    [lists addUser:m key:code];
                else if (!user && key)
                    [lists addQuickTime:m key:key];
                continue;
            }
            for (size_t i = 0; i < sizeof same / sizeof *same; i++)
                if (user ? same[i].user && same[i].user == code : same[i].quickTime && [key isEqualToString:@(same[i].quickTime)]) {
                    if (listed && same[i].itunes) {
                        if (text)
                            [lists addiTunes:as_text(m, text, nil) key:same[i].itunes];
                    } else if (same[i].iso) {
                        [lists addISO:m key:same[i].iso english:NO];
                    }
                    break;
                }
        } else if ([space isEqualToString:AVMetadataKeySpaceISOUserData]) {
            if (!quickTime)
                [lists addISO:m key:code english:NO];
            for (size_t i = 0; i < sizeof isos / sizeof *isos; i++) {
                if (isos[i].iso != code)
                    continue;
                if (quickTime && isos[i].quickTime) {
                    BOOL year = code == 'yrrc';
                    id v = m.value;
                    if ((text && code != 'urat') || (year && [v isKindOfClass:[NSNumber class]]))
                        [lists addQuickTime:as_text(m, text ?: @((int16_t)[v intValue]).stringValue, year ? @"en" : m.extendedLanguageTag) key:@(isos[i].quickTime)];
                    if (code == 'urat' && [v isKindOfClass:[NSNumber class]]) {
                        AVMutableMetadataItem *rating = [AVMutableMetadataItem metadataItem];
                        rating.value = v;
                        [lists addQuickTime:rating key:@(isos[i].quickTime)];
                    }
                } else if (quickTime) {
                    [lists addUser:m key:isos[i].user];
                } else if (listed && isos[i].itunes && text) {
                    [lists addiTunes:as_text(m, text, nil) key:isos[i].itunes];
                }
                break;
            }
        } else if ([space isEqualToString:AVMetadataKeySpaceCommon]) {
            for (size_t i = 0; i < sizeof commons / sizeof *commons; i++) {
                if (![key isEqualToString:@(commons[i].common)])
                    continue;
                if (quickTime && commons[i].quickTime)
                    [lists addQuickTime:m key:@(commons[i].quickTime)];
                else if (quickTime && commons[i].user)
                    [lists addUser:m key:commons[i].user];
                else if (list && commons[i].itunes)
                    [lists addiTunes:m key:commons[i].itunes];
                else if (!quickTime && commons[i].iso)
                    [lists addISO:m key:commons[i].iso english:NO];
                break;
            }
        }
    }
    return [lists boxes];
}
