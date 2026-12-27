// SPDX-License-Identifier: MIT OR Apache-2.0
/*
 * A page's text: what its content streams show, where, and in what order it is read.
 *
 * The text operators are followed with their matrices, spacing and fonts (ISO 32000-1, 9), so every
 * character knows its place on the page. Glyphs are then put into lines as macOS does: one after the
 * other on a baseline make a line, whatever lies between them; a gap of half the font's space or more
 * is a space, and spaces are never doubled. A line goes before an earlier drawn one that it
 * stands above, and columns side by side stay in the order they were drawn in.
 */
#import "PDFKitInternal.h"
#import <CoreText/CoreText.h>

typedef struct {
    CGRect box, ink;       /* its line's height over its advance, and the glyph itself */
    CGFloat from, to;      /* along its line */
    int line;
    int style;
    BOOL leftwards;
} PDFChar;

typedef struct {
    NSRange range;         /* without its line break */
    CGRect bounds;
    CGPoint along;         /* a unit vector */
    BOOL leftwards;
} PDFLine;

#pragma mark - Names and encodings

static unichar PDFUnicodeForName(NSString *name)
{
    static NSDictionary *names;
    static NSArray *accents;
    if (!names) {
        accents = [@[@"grave", @0x300, @"acute", @0x301, @"circumflex", @0x302, @"tilde", @0x303, @"macron", @0x304, @"breve", @0x306,
                     @"dotaccent", @0x307, @"dieresis", @0x308, @"ring", @0x30a, @"hungarumlaut", @0x30b, @"caron", @0x30c,
                     @"cedilla", @0x327, @"ogonek", @0x328, @"commaaccent", @0x327] retain];
        static const char list[] =
            "space 20 exclam 21 quotedbl 22 numbersign 23 dollar 24 percent 25 ampersand 26 quotesingle 27 parenleft 28 parenright 29 "
            "asterisk 2a plus 2b comma 2c hyphen 2d period 2e slash 2f zero 30 one 31 two 32 three 33 four 34 five 35 six 36 seven 37 "
            "eight 38 nine 39 colon 3a semicolon 3b less 3c equal 3d greater 3e question 3f at 40 bracketleft 5b backslash 5c "
            "bracketright 5d asciicircum 5e underscore 5f grave 60 braceleft 7b bar 7c braceright 7d asciitilde 7e nbspace a0 "
            "nonbreakingspace a0 exclamdown a1 cent a2 sterling a3 currency a4 yen a5 brokenbar a6 section a7 dieresis a8 copyright a9 "
            "ordfeminine aa guillemotleft ab logicalnot ac sfthyphen ad registered ae macron af degree b0 plusminus b1 twosuperior b2 "
            "threesuperior b3 acute b4 mu b5 paragraph b6 periodcentered b7 middot b7 cedilla b8 onesuperior b9 ordmasculine ba "
            "guillemotright bb onequarter bc onehalf bd threequarters be questiondown bf AE c6 Eth d0 multiply d7 Oslash d8 Thorn de "
            "germandbls df ae e6 eth f0 divide f7 oslash f8 thorn fe dotlessi 131 Lslash 141 lslash 142 OE 152 oe 153 florin 192 "
            "Dcroat 110 dcroat 111 Hbar 126 hbar 127 kgreenlandic 138 Eng 14a eng 14b dotlessj 237 circumflex 2c6 caron 2c7 breve 2d8 "
            "dotaccent 2d9 ring 2da ogonek 2db tilde 2dc hungarumlaut 2dd endash 2013 emdash 2014 quoteleft 2018 quoteright 2019 "
            "quotesinglbase 201a quotedblleft 201c quotedblright 201d quotedblbase 201e dagger 2020 daggerdbl 2021 bullet 2022 "
            "ellipsis 2026 perthousand 2030 guilsinglleft 2039 guilsinglright 203a fraction 2044 Euro 20ac trademark 2122 partialdiff 2202 "
            "Delta 2206 product 220f summation 2211 minus 2212 radical 221a infinity 221e integral 222b approxequal 2248 notequal 2260 "
            "lessequal 2264 greaterequal 2265 lozenge 25ca fi fb01 fl fb02 ff fb00 ffi fb03 ffl fb04 Omega 2126 pi 3c0 apple f8ff "
            "Alpha 391 Beta 392 Gamma 393 Epsilon 395 Zeta 396 Eta 397 Theta 398 Iota 399 Kappa 39a Lambda 39b Mu 39c Nu 39d Xi 39e "
            "Omicron 39f Pi 3a0 Rho 3a1 Sigma 3a3 Tau 3a4 Upsilon 3a5 Phi 3a6 Chi 3a7 Psi 3a8 alpha 3b1 beta 3b2 gamma 3b3 delta 3b4 "
            "epsilon 3b5 zeta 3b6 eta 3b7 theta 3b8 iota 3b9 kappa 3ba lambda 3bb nu 3bd xi 3be omicron 3bf rho 3c1 sigma1 3c2 sigma 3c3 "
            "tau 3c4 upsilon 3c5 phi 3c6 chi 3c7 psi 3c8 omega 3c9 arrowleft 2190 arrowup 2191 arrowright 2192 arrowdown 2193 "
            "arrowboth 2194 element 2208 intersection 2229 union 222a similar 223c equivalence 2261 therefore 2234 "
            "universal 2200 existential 2203 gradient 2207 emptyset 2205 angleleft 2329 angleright 232a ";
        NSMutableDictionary *made = [NSMutableDictionary new];
        NSArray *words = [[NSString stringWithUTF8String:list] componentsSeparatedByString:@" "];
        for (NSUInteger i = 0; i + 1 < words.count; i += 2) made[words[i]] = @(strtoul([words[i + 1] UTF8String], NULL, 16));
        names = made;
    }
    NSNumber *known = names[name];
    if (known) return known.unsignedShortValue;
    if (name.length == 1) return [name characterAtIndex:0];
    if ([name hasPrefix:@"uni"] && name.length >= 7) return (unichar)strtoul([name substringWithRange:NSMakeRange(3, 4)].UTF8String, NULL, 16);
    if ([name hasPrefix:@"u"] && name.length >= 5 && name.length <= 7) {
        char *end = NULL; unsigned long value = strtoul(name.UTF8String + 1, &end, 16);
        if (end && !*end && value < 0x10000) return (unichar)value;
    }
    NSRange dot = [name rangeOfString:@"."];
    if (dot.location != NSNotFound && dot.location) return PDFUnicodeForName([name substringToIndex:dot.location]);
    for (NSUInteger i = 0; i < accents.count; i += 2) {
        if (name.length < 2 || ![[name substringFromIndex:1] isEqualToString:accents[i]]) continue;
        unichar parts[2] = { [name characterAtIndex:0], [accents[i + 1] unsignedShortValue] };
        NSString *whole = [NSString stringWithCharacters:parts length:2].precomposedStringWithCanonicalMapping;
        if (whole.length == 1) return [whole characterAtIndex:0];
    }
    return 0;
}

/* The characters that radicals Unicode has no decomposition for stand for. */
static unichar PDFCharacterForRadical(unichar c)
{
    static const unichar known[][2] = { { 0x2e9f, 0x6bcd }, { 0x2ea0, 0x6c11 }, { 0x2ec4, 0x897f }, { 0x2ec5, 0x89c1 }, { 0x2ec6, 0x89d2 }, { 0x2ec8, 0x8ba0 }, { 0x2ec9, 0x8d1d },
        { 0x2ecb, 0x8f66 }, { 0x2ed1, 0x9577 }, { 0x2ed3, 0x957f }, { 0x2ed4, 0x95e8 }, { 0x2ed8, 0x9752 }, { 0x2eda, 0x9875 }, { 0x2edb, 0x98ce }, { 0x2edc, 0x98de }, { 0x2edd, 0x98df },
        { 0x2ee0, 0x9963 }, { 0x2ee2, 0x9a6c }, { 0x2ee3, 0x9aa8 }, { 0x2ee4, 0x9b3c }, { 0x2ee5, 0x9c7c }, { 0x2ee6, 0x9e1f }, { 0x2ee8, 0x9ea6 }, { 0x2ee9, 0x9ec4 }, { 0x2eec, 0x9f50 },
        { 0x2eed, 0x6b6f }, { 0x2eee, 0x9f7f }, { 0x2eef, 0x7adc }, { 0x2ef0, 0x9f99 }, { 0x2ef2, 0x4e80 }, { 0x2ef3, 0x9f9f } };
    for (size_t i = 0; i < sizeof known / sizeof *known; i++) if (known[i][0] == c) return known[i][1];
    return c;
}

/* StandardEncoding above ASCII, from 0xa1. */
static const unichar PDFStandardHigh[] = {
    0xa1, 0xa2, 0xa3, 0x2044, 0xa5, 0x192, 0xa7, 0xa4, 0x27, 0x201c, 0xab, 0x2039, 0x203a, 0xfb01, 0xfb02, 0, 0x2013, 0x2020, 0x2021, 0xb7, 0,
    0xb6, 0x2022, 0x201a, 0x201e, 0x201d, 0xbb, 0x2026, 0x2030, 0, 0xbf, 0, 0x60, 0xb4, 0x2c6, 0x2dc, 0xaf, 0x2d8, 0x2d9, 0xa8, 0, 0x2da, 0xb8, 0,
    0x2dd, 0x2db, 0x2c7, 0x2014, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0xc6, 0, 0xaa, 0, 0, 0, 0, 0x141, 0xd8, 0x152, 0xba, 0, 0, 0, 0, 0,
    0xe6, 0, 0, 0, 0x131, 0, 0, 0x142, 0xf8, 0x153, 0xdf };

static NSString *PDFStringForByte(uint8_t byte, CFStringEncoding encoding)
{
    CFStringRef s = CFStringCreateWithBytes(NULL, &byte, 1, encoding, false);
    return [(NSString *)s autorelease];
}

#pragma mark - Character maps

/* A PDF CMap or ToUnicode map: how long codes are, and what they stand for. */
@interface PDFCodeMap : NSObject {
@public
    struct { uint32_t low, high; int bytes; } *_spaces;
    size_t _spaceCount;
    NSMutableDictionary *_strings;   /* code to text */
    NSMutableDictionary *_numbers;   /* code to CID */
    struct PDFCIDRange { uint32_t low, high, cid; } *_ranges;
    size_t _rangeCount;
}
@end

@implementation PDFCodeMap

typedef struct { const uint8_t *p, *end; } PDFCursor;
typedef enum { PDFTokenEnd, PDFTokenHex, PDFTokenNumber, PDFTokenOpen, PDFTokenClose, PDFTokenWord } PDFTokenKind;
typedef struct { PDFTokenKind kind; uint8_t bytes[512]; size_t length; long number; char word[64]; } PDFToken;

static BOOL PDFIsDelimiter(uint8_t c) { return isspace(c) || strchr("<>[]()/%{}", c) || !c; }

static void PDFNextToken(PDFCursor *c, PDFToken *t)
{
    t->length = 0; t->kind = PDFTokenEnd;
    for (;;) {
        while (c->p < c->end && (isspace(*c->p) || !*c->p)) c->p++;
        if (c->p < c->end && *c->p == '%') { while (c->p < c->end && *c->p != '\n' && *c->p != '\r') c->p++; continue; }
        break;
    }
    if (c->p >= c->end) return;
    if (*c->p == '<' && c->p + 1 < c->end && c->p[1] != '<') {
        int half = -1;
        for (c->p++; c->p < c->end && *c->p != '>'; c->p++) {
            if (!isxdigit(*c->p)) continue;
            int digit = isdigit(*c->p) ? *c->p - '0' : (tolower(*c->p) - 'a' + 10);
            if (half < 0) { half = digit; continue; }
            if (t->length < sizeof t->bytes) t->bytes[t->length++] = (uint8_t)(half << 4 | digit);
            half = -1;
        }
        if (half >= 0 && t->length < sizeof t->bytes) t->bytes[t->length++] = (uint8_t)(half << 4);
        c->p++; t->kind = PDFTokenHex; return;
    }
    if (*c->p == '[') { c->p++; t->kind = PDFTokenOpen; return; }
    if (*c->p == ']') { c->p++; t->kind = PDFTokenClose; return; }
    size_t n = 0; const uint8_t *start = c->p;
    while (c->p < c->end && !PDFIsDelimiter(*c->p)) { if (n < sizeof t->word - 1) t->word[n++] = (char)*c->p; c->p++; }
    if (c->p == start) { t->word[n++] = (char)*c->p++; }
    t->word[n] = 0;
    char *after = NULL; t->number = strtol(t->word, &after, 10);
    t->kind = after && !*after ? PDFTokenNumber : PDFTokenWord;
}

static uint32_t PDFCode(const PDFToken *t)
{
    uint32_t code = 0;
    for (size_t i = 0; i < t->length && i < 4; i++) code = code << 8 | t->bytes[i];
    return code;
}

static NSString *PDFUTF16(const uint8_t *bytes, size_t length, uint32_t add)
{
    if (length < 2) { unichar c = (unichar)((length ? bytes[0] : 0) + add); return length ? [NSString stringWithCharacters:&c length:1] : nil; }
    uint8_t copy[512]; memcpy(copy, bytes, length);
    uint32_t last = (uint32_t)(copy[length - 2] << 8 | copy[length - 1]) + add;
    copy[length - 2] = (uint8_t)(last >> 8); copy[length - 1] = (uint8_t)last;
    return [[[NSString alloc] initWithBytes:copy length:length & ~(size_t)1 encoding:NSUTF16BigEndianStringEncoding] autorelease];
}

- (void)_spaceFrom:(uint32_t)low to:(uint32_t)high bytes:(size_t)bytes
{
    if (bytes < 1 || bytes > 4) return;
    _spaces = realloc(_spaces, (_spaceCount + 1) * sizeof *_spaces);
    _spaces[_spaceCount].low = low; _spaces[_spaceCount].high = high; _spaces[_spaceCount++].bytes = (int)bytes;
}

- (instancetype)initWithStream:(CGPDFStreamRef)stream
{
    if (!(self = [super init])) return nil;
    _strings = [NSMutableDictionary new]; _numbers = [NSMutableDictionary new];
    CGPDFDataFormat format = CGPDFDataFormatRaw;
    CFDataRef data = stream ? CGPDFStreamCopyData(stream, &format) : NULL;
    if (!data) return self;
    PDFCursor c = { CFDataGetBytePtr(data), CFDataGetBytePtr(data) + CFDataGetLength(data) };
    PDFToken *t = malloc(sizeof *t), *u = malloc(sizeof *u), *v = malloc(sizeof *v);
    enum { None, Space, Char, Range, CIDChar, CIDRange } block = None;
    for (PDFNextToken(&c, t); t->kind != PDFTokenEnd; PDFNextToken(&c, t)) {
        if (t->kind == PDFTokenWord) {
            static const struct { const char *word; int block; } blocks[] = { { "begincodespacerange", Space }, { "beginbfchar", Char },
                { "beginbfrange", Range }, { "begincidchar", CIDChar }, { "begincidrange", CIDRange } };
            block = None;
            for (size_t i = 0; i < 5; i++) if (!strcmp(t->word, blocks[i].word)) block = blocks[i].block;
            continue;
        }
        if (block == None || t->kind != PDFTokenHex) continue;
        PDFNextToken(&c, u);
        uint32_t low = PDFCode(t);
        if (block == Space) { if (u->kind == PDFTokenHex) [self _spaceFrom:low to:PDFCode(u) bytes:t->length]; continue; }
        if (block == Char) { NSString *s = u->kind == PDFTokenHex ? PDFUTF16(u->bytes, u->length, 0) : nil; if (s) _strings[@(low)] = s; continue; }
        if (block == CIDChar) { if (u->kind == PDFTokenNumber) _numbers[@(low)] = @(u->number); continue; }
        if (u->kind != PDFTokenHex) continue;
        uint32_t high = PDFCode(u);
        PDFNextToken(&c, v);
        if (high < low || high - low > 0xffff) continue;
        if (block == CIDRange) {
            if (v->kind != PDFTokenNumber) continue;
            _ranges = realloc(_ranges, (_rangeCount + 1) * sizeof *_ranges);
            _ranges[_rangeCount++] = (struct PDFCIDRange){ low, high, (uint32_t)v->number };
        } else if (v->kind == PDFTokenHex) {
            for (uint32_t code = low; code <= high; code++) { NSString *s = PDFUTF16(v->bytes, v->length, code - low); if (s) _strings[@(code)] = s; }
        } else if (v->kind == PDFTokenOpen) {
            uint32_t code = low;
            for (PDFNextToken(&c, v); v->kind == PDFTokenHex; PDFNextToken(&c, v), code++) { NSString *s = PDFUTF16(v->bytes, v->length, 0); if (s && code <= high) _strings[@(code)] = s; }
        }
    }
    free(t); free(u); free(v);
    CFRelease(data);
    return self;
}

- (NSString *)textForCode:(uint32_t)code { return _strings[@(code)]; }
- (uint32_t)numberForCode:(uint32_t)code
{
    NSNumber *one = _numbers[@(code)];
    if (one) return one.unsignedIntValue;
    for (size_t i = 0; i < _rangeCount; i++) if (code >= _ranges[i].low && code <= _ranges[i].high) return _ranges[i].cid + code - _ranges[i].low;
    return 0;
}

/* How many bytes the next code takes. */
- (int)lengthAt:(const uint8_t *)p left:(size_t)left
{
    uint32_t code = 0;
    for (int n = 1; n <= 4 && (size_t)n <= left; n++) {
        code = code << 8 | p[n - 1];
        for (size_t i = 0; i < _spaceCount; i++) {
            if (_spaces[i].bytes != n) continue;
            BOOL inside = YES;
            for (int k = 0; k < n; k++) { uint32_t b = code >> (8 * k) & 0xff; if (b < (_spaces[i].low >> (8 * k) & 0xff) || b > (_spaces[i].high >> (8 * k) & 0xff)) inside = NO; }
            if (inside) return n;
        }
    }
    return 0;
}

- (void)dealloc { free(_spaces); free(_ranges); [_strings release]; [_numbers release]; [super dealloc]; }
@end

#pragma mark - Fonts

@interface PDFTextFont : NSObject {
@public
    CTFontRef _font;                 /* 1000 points large: the font by its name, or one like it */
    CGFontRef _own;                  /* a CID font's file, whose glyphs go by number */
    NSString *_name;                 /* the one it is on this Mac */
    PDFCodeMap *_toUnicode, *_encoding;
    NSString *_simple[256];
    CGFloat _widths[256];            /* in the font's size; negative if not given */
    NSMutableDictionary *_cidWidths;
    CGFloat _defaultWidth, _ascent, _descent, _gap;   /* _gap: how far apart words are at least */
    BOOL _composite, _vertical, _unicodeCodes;
    CFStringEncoding _legacy;        /* codes in an old multi-byte encoding */
}
@end

@implementation PDFTextFont

- (void)_findFont:(NSString *)base descriptor:(CGPDFDictionaryRef)descriptor
{
    if (base.length > 7 && [base characterAtIndex:6] == '+') base = [base substringFromIndex:7];
    NSFont *found = base ? [NSFont fontWithName:base size:1000] : nil;
    CGPDFInteger flags = 0;
    if (descriptor) CGPDFDictionaryGetInteger(descriptor, "Flags", &flags);
    if (!found) {
        NSString *low = base.lowercaseString ?: @"";
        BOOL bold = [low containsString:@"bold"] || [low containsString:@"black"] || (flags & 1 << 18), italic = [low containsString:@"italic"] || [low containsString:@"oblique"] || (flags & 1 << 6);
        int family = flags & 1 || [low containsString:@"courier"] || [low containsString:@"mono"] ? 2 : flags & 2 || [low containsString:@"times"] ? 1 : 0;
        NSString *names[3][4] = { { @"Helvetica", @"Helvetica-Bold", @"Helvetica-Oblique", @"Helvetica-BoldOblique" }, { @"Times-Roman", @"Times-Bold", @"Times-Italic", @"Times-BoldItalic" },
                                  { @"Courier", @"Courier-Bold", @"Courier-Oblique", @"Courier-BoldOblique" } };
        found = [NSFont fontWithName:names[family][bold + 2 * italic] size:1000];
    }
    _name = [found.fontName copy];
    /* a CID font's glyphs are in its own file, by number */
    CGPDFStreamRef file = NULL;
    if (_composite && descriptor && (CGPDFDictionaryGetStream(descriptor, "FontFile2", &file) || CGPDFDictionaryGetStream(descriptor, "FontFile3", &file))) {
        CGPDFDataFormat format; CFDataRef data = CGPDFStreamCopyData(file, &format);
        CGDataProviderRef provider = data ? CGDataProviderCreateWithCFData(data) : NULL;
        _own = provider ? CGFontCreateWithDataProvider(provider) : NULL;
        CGDataProviderRelease(provider);
        if (data) CFRelease(data);
    }
    if (found) _font = (CTFontRef)CFRetain(found);
    CGPDFReal up = 0, down = 0;
    if (descriptor) { CGPDFDictionaryGetNumber(descriptor, "Ascent", &up); CGPDFDictionaryGetNumber(descriptor, "Descent", &down); }
    down = fabs(down);
    if (up + down < 400 || up + down > 3000) {
        up = found ? found.ascender : 770; down = found ? -found.descender : 230;
        /* the fonts every reader has, whatever stands in for them */
        static const struct { NSString *name, *standIn; CGFloat down; } known[] = { { @"Helvetica", @"LiberationSans", 230 }, { @"Times-", @"LiberationSerif", 250 }, { @"Courier", @"LiberationMono", 246 } };
        for (int i = 0; i < 3; i++) if ([base hasPrefix:known[i].name] && [_name hasPrefix:known[i].standIn]) { up = 1000 - known[i].down; down = known[i].down; }
    }
    _ascent = up / 1000; _descent = down / 1000;
}

- (void)_readSimple:(CGPDFDictionaryRef)dictionary descriptor:(CGPDFDictionaryRef)descriptor type:(NSString *)type
{
    CGPDFObjectRef object = NULL; CGPDFDictionaryRef own = NULL; const char *text = NULL; CGPDFArrayRef array = NULL;
    NSString *base = nil;
    if (CGPDFDictionaryGetObject(dictionary, "Encoding", &object)) {
        if (CGPDFObjectGetValue(object, kCGPDFObjectTypeName, &text)) base = [NSString stringWithUTF8String:text];
        else if (CGPDFObjectGetValue(object, kCGPDFObjectTypeDictionary, &own)) base = PDFNameValue(own, "BaseEncoding");
    }
    CGPDFInteger flags = 0;
    if (descriptor) CGPDFDictionaryGetInteger(descriptor, "Flags", &flags);
    CFStringEncoding encoding = kCFStringEncodingInvalidId;
    if ([base isEqualToString:@"WinAnsiEncoding"]) encoding = kCFStringEncodingWindowsLatin1;
    else if ([base isEqualToString:@"MacRomanEncoding"]) encoding = kCFStringEncodingMacRoman;
    else if (!base && [_name isEqualToString:@"Symbol"]) encoding = kCFStringEncodingMacSymbol;
    else if (!base && [_name hasPrefix:@"ZapfDingbats"]) encoding = kCFStringEncodingMacDingbats;
    else if (!base && [type isEqualToString:@"TrueType"]) encoding = flags & 4 ? kCFStringEncodingMacRoman : kCFStringEncodingWindowsLatin1;
    for (int i = 0x20; i < 256; i++) {
        NSString *s = nil;
        if (encoding != kCFStringEncodingInvalidId) s = PDFStringForByte((uint8_t)i, encoding);
        else {
            unichar c = i == 0x27 ? 0x2019 : i == 0x60 ? 0x2018 : i < 0x7f ? (unichar)i : i >= 0xa1 && (size_t)(i - 0xa1) < sizeof PDFStandardHigh / 2 ? PDFStandardHigh[i - 0xa1] : 0;
            if (c) s = [NSString stringWithCharacters:&c length:1];
        }
        _simple[i] = [s copy];
    }
    if (own && CGPDFDictionaryGetArray(own, "Differences", &array)) {
        CGPDFInteger code = 0;
        for (size_t i = 0; i < CGPDFArrayGetCount(array); i++) {
            if (CGPDFArrayGetInteger(array, i, &code)) continue;
            if (!CGPDFArrayGetName(array, i, &text)) continue;
            NSString *name = [NSString stringWithUTF8String:text];
            if (code >= 0 && code < 256 && name) {
                unichar c = PDFUnicodeForName(name);
                [_simple[code] release]; _simple[code] = c ? [[NSString alloc] initWithCharacters:&c length:1] : nil;
            }
            code++;
        }
    }
    CGFloat scale = 0.001; CGPDFReal number = 0, missing = -1;
    if ([type isEqualToString:@"Type3"] && CGPDFDictionaryGetArray(dictionary, "FontMatrix", &array) && CGPDFArrayGetNumber(array, 0, &number)) {
        scale = number;
        CGRect box = CGRectZero;
        if (CGPDFDictionaryGetArray(dictionary, "FontBBox", &array) && PDFReadRect(array, &box) && box.size.height) {
            /* the matrix may turn it over */
            CGPDFArrayRef matrix = NULL; CGPDFReal up = number;
            if (CGPDFDictionaryGetArray(dictionary, "FontMatrix", &matrix)) CGPDFArrayGetNumber(matrix, 3, &up);
            _ascent = MAX(CGRectGetMaxY(box) * up, CGRectGetMinY(box) * up); _descent = -MIN(CGRectGetMaxY(box) * up, CGRectGetMinY(box) * up);
        }
    }
    if (descriptor && CGPDFDictionaryGetNumber(descriptor, "MissingWidth", &number)) missing = number;
    for (int i = 0; i < 256; i++) _widths[i] = missing > 0 ? missing * scale : -1;
    CGPDFInteger first = 0;
    CGPDFDictionaryGetInteger(dictionary, "FirstChar", &first);
    if (CGPDFDictionaryGetArray(dictionary, "Widths", &array))
        for (size_t i = 0; i < CGPDFArrayGetCount(array) && first + (CGPDFInteger)i < 256; i++) if (first + (CGPDFInteger)i >= 0 && CGPDFArrayGetNumber(array, i, &number)) _widths[first + (CGPDFInteger)i] = number * scale;
}

- (void)_readComposite:(CGPDFDictionaryRef)dictionary descendant:(CGPDFDictionaryRef)descendant
{
    CGPDFStreamRef stream = NULL; const char *text = NULL; CGPDFArrayRef array = NULL, inner = NULL; CGPDFReal number = 0;
    _legacy = kCFStringEncodingInvalidId;
    if (CGPDFDictionaryGetStream(dictionary, "Encoding", &stream)) {
        _encoding = [[PDFCodeMap alloc] initWithStream:stream];
        CGPDFInteger mode = 0;
        if (CGPDFDictionaryGetInteger(CGPDFStreamGetDictionary(stream), "WMode", &mode)) _vertical = mode == 1;
    } else if (CGPDFDictionaryGetName(dictionary, "Encoding", &text)) {
        size_t length = strlen(text);
        _vertical = (length > 1 && !strcmp(text + length - 2, "-V")) || !strcmp(text, "V");
        _unicodeCodes = strstr(text, "UCS2") || strstr(text, "UTF16");
        static const struct { const char *part; CFStringEncoding encoding; } olds[] = { { "RKSJ", kCFStringEncodingDOSJapanese }, { "GBK", kCFStringEncodingDOSChineseSimplif },
            { "GB-EUC", kCFStringEncodingDOSChineseSimplif }, { "B5", kCFStringEncodingDOSChineseTrad }, { "KSC", kCFStringEncodingDOSKorean } };
        for (size_t i = 0; i < 5 && !_unicodeCodes; i++) if (strstr(text, olds[i].part)) { _legacy = olds[i].encoding; break; }
    }
    _defaultWidth = CGPDFDictionaryGetNumber(descendant, "DW", &number) ? number / 1000 : 1;
    _cidWidths = [NSMutableDictionary new];
    if (!CGPDFDictionaryGetArray(descendant, "W", &array)) return;
    for (size_t i = 0; i + 1 < CGPDFArrayGetCount(array);) {
        CGPDFInteger first = 0, last = 0;
        if (!CGPDFArrayGetInteger(array, i, &first)) break;
        if (CGPDFArrayGetArray(array, i + 1, &inner)) {
            for (size_t k = 0; k < CGPDFArrayGetCount(inner); k++) if (CGPDFArrayGetNumber(inner, k, &number)) _cidWidths[@(first + (CGPDFInteger)k)] = @(number / 1000);
            i += 2;
        } else {
            if (!CGPDFArrayGetInteger(array, i + 1, &last) || !CGPDFArrayGetNumber(array, i + 2, &number) || last - first > 0xffff) break;
            for (CGPDFInteger k = first; k <= last; k++) _cidWidths[@(k)] = @(number / 1000);
            i += 3;
        }
    }
}

- (instancetype)initWithDictionary:(CGPDFDictionaryRef)dictionary
{
    if (!(self = [super init])) return nil;
    CGPDFDictionaryRef descriptor = NULL, descendant = NULL; CGPDFArrayRef array = NULL; CGPDFStreamRef stream = NULL;
    NSString *type = PDFNameValue(dictionary, "Subtype");
    _composite = [type isEqualToString:@"Type0"] && CGPDFDictionaryGetArray(dictionary, "DescendantFonts", &array) && CGPDFArrayGetDictionary(array, 0, &descendant);
    CGPDFDictionaryGetDictionary(_composite ? descendant : dictionary, "FontDescriptor", &descriptor);
    [self _findFont:PDFNameValue(dictionary, "BaseFont") descriptor:descriptor];
    if (CGPDFDictionaryGetStream(dictionary, "ToUnicode", &stream)) _toUnicode = [[PDFCodeMap alloc] initWithStream:stream];
    if (_composite) [self _readComposite:dictionary descendant:descendant];
    else {
        [self _readSimple:dictionary descriptor:descriptor type:type];
        NSString *text; CGFloat width = 0; CGGlyph glyph;
        if (_widths[' '] > 0 || !CGPDFDictionaryGetArray(dictionary, "Widths", &array)) [self decode:(const uint8_t *)" " left:1 text:&text width:&width glyph:&glyph];
        _gap = width / 2;
    }
    if (_gap <= 0) _gap = 0.085;     /* the subset has no space */
    return self;
}

/* The next code's length; the text it stands for, its width and, if known, its glyph. */
- (size_t)decode:(const uint8_t *)p left:(size_t)left text:(NSString **)text width:(CGFloat *)width glyph:(CGGlyph *)glyph
{
    *glyph = 0; *text = nil;
    if (!_composite) {
        *text = [_toUnicode textForCode:p[0]] ?: _simple[p[0]];
        *width = _widths[p[0]];
        if (*width < 0) {
            CGGlyph g[2] = { 0 }; unichar c[2] = { 0 }; NSUInteger n = MIN(2, (*text).length); CGSize size = CGSizeZero;
            [*text getCharacters:c range:NSMakeRange(0, n)];
            if (n && _font && CTFontGetGlyphsForCharacters(_font, c, g, (CFIndex)n)) CTFontGetAdvancesForGlyphs(_font, kCTFontOrientationHorizontal, g, &size, 1);
            *width = size.width / 1000;
        }
        return 1;
    }
    size_t used = 2; uint32_t code = 0;
    if (_legacy != kCFStringEncodingInvalidId) used = p[0] < 0x81 || (_legacy == kCFStringEncodingDOSJapanese && p[0] >= 0xa0 && p[0] < 0xe0) ? 1 : 2;
    else if (_encoding) used = (size_t)([_encoding lengthAt:p left:left] ?: 2);
    if (used > left) used = left;
    for (size_t i = 0; i < used; i++) code = code << 8 | p[i];
    *text = [_toUnicode textForCode:code];
    if (!*text && _unicodeCodes) *text = PDFUTF16(p, used, 0);
    if (!*text && _legacy != kCFStringEncodingInvalidId) *text = [(NSString *)CFStringCreateWithBytes(NULL, p, (CFIndex)used, _legacy, false) autorelease];
    uint32_t cid = _encoding ? [_encoding numberForCode:code] : code;
    NSNumber *given = _unicodeCodes || _legacy != kCFStringEncodingInvalidId ? nil : _cidWidths[@(cid)];
    *width = given ? given.doubleValue : _defaultWidth;
    if (_own && cid < CGFontGetNumberOfGlyphs(_own)) *glyph = (CGGlyph)cid;
    return used;
}

- (void)dealloc
{
    if (_font) CFRelease(_font);
    CGFontRelease(_own);
    for (int i = 0; i < 256; i++) [_simple[i] release];
    [_name release]; [_toUnicode release]; [_encoding release]; [_cidWidths release];
    [super dealloc];
}
@end

#pragma mark - What the page shows

typedef struct {
    CGAffineTransform ctm;
    PDFTextFont *font;               /* kept by the scan's table */
    CGFloat size, characterSpacing, wordSpacing, scale, leading, rise;
    CGFloat color[4]; int colorParts;
} PDFTextState;

typedef struct {
    NSString *text;                  /* retained */
    CGPoint origin, end;
    CGPoint along;                   /* unit */
    CGFloat from, to, baseline, up, down, size, gap;
    CGRect ink;
    int style;
} PDFGlyph;

typedef struct {
    PDFTextState state, *stack; size_t depth, room;
    CGAffineTransform matrix, line;
    NSMapTable *fonts;
    NSMutableArray *styles;          /* attribute dictionaries */
    NSMutableDictionary *styleIndex;
    PDFGlyph *glyphs; size_t count, capacity;
    CGPDFOperatorTableRef table;
    int forms;
} PDFScan;

static CGFloat PDFPop(CGPDFScannerRef s) { CGPDFReal v = 0; CGPDFScannerPopNumber(s, &v); return v; }
static CGAffineTransform PDFPopMatrix(CGPDFScannerRef s)
{
    CGFloat f = PDFPop(s), e = PDFPop(s), d = PDFPop(s), c = PDFPop(s), b = PDFPop(s), a = PDFPop(s);
    return CGAffineTransformMake(a, b, c, d, e, f);
}

static int PDFStyleFor(PDFScan *scan, CGFloat size)
{
    PDFTextState *s = &scan->state;
    NSString *name = s->font ? s->font->_name : nil;
    size = round(size * 100) / 100;
    NSString *key = [NSString stringWithFormat:@"%@ %.2f %d %.3f %.3f %.3f %.3f %.2f", name, size, s->colorParts, s->color[0], s->color[1], s->color[2], s->color[3], s->rise];
    NSNumber *known = scan->styleIndex[key];
    if (known) return known.intValue;
    NSColor *color = s->colorParts == 3 ? [NSColor colorWithSRGBRed:s->color[0] green:s->color[1] blue:s->color[2] alpha:1]
                     : s->colorParts == 4 ? [NSColor colorWithDeviceCyan:s->color[0] magenta:s->color[1] yellow:s->color[2] black:s->color[3] alpha:1]
                                          : [NSColor colorWithGenericGamma22White:s->color[0] alpha:1];
    NSFont *font = (name ? [NSFont fontWithName:name size:size] : nil) ?: [NSFont fontWithName:@"Helvetica" size:size];
    [scan->styles addObject:font ? @{ NSFontAttributeName: font, NSForegroundColorAttributeName: color } : @{ NSForegroundColorAttributeName: color }];
    int index = (int)scan->styles.count - 1;
    scan->styleIndex[key] = @(index);
    return index;
}

static void PDFShow(PDFScan *scan, CGPDFStringRef string)
{
    PDFTextState *s = &scan->state;
    if (!s->font || !string) return;
    const uint8_t *p = CGPDFStringGetBytePtr(string); size_t left = CGPDFStringGetLength(string);
    while (left) {
        NSString *text = nil; CGFloat width = 0; CGGlyph glyph = 0;
        size_t used = [s->font decode:p left:left text:&text width:&width glyph:&glyph];
        BOOL space = used == 1 && p[0] == ' ';
        CGAffineTransform whole = CGAffineTransformConcat(CGAffineTransformMake(s->size * s->scale, 0, 0, s->size, 0, s->rise), CGAffineTransformConcat(scan->matrix, s->ctm));
        BOOL vertical = s->font->_vertical;
        if (text.length) {
            if (scan->count == scan->capacity) scan->glyphs = realloc(scan->glyphs, (scan->capacity = scan->capacity * 2 + 256) * sizeof *scan->glyphs);
            PDFGlyph *g = &scan->glyphs[scan->count];
            CGPoint origin = CGPointApplyAffineTransform(CGPointZero, whole);
            CGPoint end = CGPointApplyAffineTransform(vertical ? CGPointMake(0, -1) : CGPointMake(width, 0), whole);
            CGPoint unit = CGPointApplyAffineTransform(vertical ? CGPointMake(0, -1) : CGPointMake(1, 0), whole), over = CGPointApplyAffineTransform(vertical ? CGPointMake(1, 0) : CGPointMake(0, 1), whole);
            CGFloat length = hypot(unit.x - origin.x, unit.y - origin.y), size = hypot(over.x - origin.x, over.y - origin.y);
            if (length > 0 && size > 0 && isfinite(origin.x + origin.y + end.x + end.y)) {
                g->along = CGPointMake((unit.x - origin.x) / length, (unit.y - origin.y) / length);
                /* the side its top is on; mirrored text would have it below */
                CGFloat top = -g->along.y * (over.x - origin.x) + g->along.x * (over.y - origin.y);
                g->origin = origin; g->end = end; g->size = size; g->gap = s->font->_gap * length;
                g->from = origin.x * g->along.x + origin.y * g->along.y; g->to = end.x * g->along.x + end.y * g->along.y;
                g->baseline = -origin.x * g->along.y + origin.y * g->along.x;
                CGFloat up = vertical ? 0.5 : s->font->_ascent, down = vertical ? 0.5 : s->font->_descent;
                g->up = (top < 0 ? down : up) * size; g->down = (top < 0 ? up : down) * size;
                CGRect ink = CGRectMake(0, 0, width, 0);
                CGRect r = CGRectZero;
                if (glyph && !vertical && CGFontGetGlyphBBoxes(s->font->_own, &glyph, 1, &r)) {
                    CGFloat em = CGFontGetUnitsPerEm(s->font->_own);
                    if (r.size.width > 0) ink = CGRectMake(r.origin.x / em, r.origin.y / em, r.size.width / em, r.size.height / em);
                } else if (s->font->_font && !vertical) {
                    CGGlyph found[2] = { 0 }; unichar c[2] = { 0 }; NSUInteger n = MIN(2, text.length); CGSize advance = CGSizeZero;
                    [text getCharacters:c range:NSMakeRange(0, n)];
                    if (CTFontGetGlyphsForCharacters(s->font->_font, c, found, (CFIndex)n)) {
                        r = CTFontGetBoundingRectsForGlyphs(s->font->_font, kCTFontOrientationHorizontal, found, NULL, 1);
                        CTFontGetAdvancesForGlyphs(s->font->_font, kCTFontOrientationHorizontal, found, &advance, 1);
                        CGFloat fit = advance.width > 0 && width > 0 ? width / advance.width : 0.001;
                        if (r.size.width > 0) ink = CGRectMake(r.origin.x * fit, r.origin.y / 1000, r.size.width * fit, r.size.height / 1000);
                    }
                }
                g->ink = CGRectApplyAffineTransform(ink, whole);
                g->text = [text retain]; g->style = PDFStyleFor(scan, size);
                scan->count++;
            }
        }
        CGFloat spacing = s->characterSpacing + (space ? s->wordSpacing : 0);
        CGAffineTransform move = vertical ? CGAffineTransformMakeTranslation(0, -s->size + spacing) : CGAffineTransformMakeTranslation((width * s->size + spacing) * s->scale, 0);
        scan->matrix = CGAffineTransformConcat(move, scan->matrix);
        p += used; left -= used;
    }
}

#define OPERATOR(name) static void name(CGPDFScannerRef s, void *info)
#define SCAN PDFScan *scan = info; (void)s
static void PDFMoveLine(PDFScan *scan, CGFloat x, CGFloat y) { scan->matrix = scan->line = CGAffineTransformConcat(CGAffineTransformMakeTranslation(x, y), scan->line); }
OPERATOR(PDFOpSave) { SCAN; if (scan->depth == scan->room) scan->stack = realloc(scan->stack, (scan->room = scan->room * 2 + 16) * sizeof *scan->stack); scan->stack[scan->depth++] = scan->state; }
OPERATOR(PDFOpRestore) { SCAN; if (scan->depth) scan->state = scan->stack[--scan->depth]; }
OPERATOR(PDFOpConcat) { SCAN; scan->state.ctm = CGAffineTransformConcat(PDFPopMatrix(s), scan->state.ctm); }
OPERATOR(PDFOpBegin) { SCAN; scan->matrix = scan->line = CGAffineTransformIdentity; }
OPERATOR(PDFOpMatrix) { SCAN; scan->matrix = scan->line = PDFPopMatrix(s); }
OPERATOR(PDFOpMove) { SCAN; CGFloat y = PDFPop(s), x = PDFPop(s); PDFMoveLine(scan, x, y); }
OPERATOR(PDFOpMoveLeading) { SCAN; CGFloat y = PDFPop(s), x = PDFPop(s); scan->state.leading = -y; PDFMoveLine(scan, x, y); }
OPERATOR(PDFOpNext) { SCAN; PDFMoveLine(scan, 0, -scan->state.leading); }
OPERATOR(PDFOpCharacterSpacing) { SCAN; scan->state.characterSpacing = PDFPop(s); }
OPERATOR(PDFOpWordSpacing) { SCAN; scan->state.wordSpacing = PDFPop(s); }
OPERATOR(PDFOpScale) { SCAN; scan->state.scale = PDFPop(s) / 100; }
OPERATOR(PDFOpLeading) { SCAN; scan->state.leading = PDFPop(s); }
OPERATOR(PDFOpRise) { SCAN; scan->state.rise = PDFPop(s); }
OPERATOR(PDFOpShow) { SCAN; CGPDFStringRef string = NULL; if (CGPDFScannerPopString(s, &string)) PDFShow(scan, string); }
OPERATOR(PDFOpNextShow) { PDFOpNext(s, info); PDFOpShow(s, info); }
OPERATOR(PDFOpSpacedShow)
{
    SCAN; CGPDFStringRef string = NULL;
    if (!CGPDFScannerPopString(s, &string)) return;
    scan->state.characterSpacing = PDFPop(s); scan->state.wordSpacing = PDFPop(s);
    PDFOpNext(s, info); PDFShow(scan, string);
}
OPERATOR(PDFOpShowArray)
{
    SCAN; CGPDFArrayRef array = NULL;
    if (!CGPDFScannerPopArray(s, &array)) return;
    for (size_t i = 0; i < CGPDFArrayGetCount(array); i++) {
        CGPDFStringRef string = NULL; CGPDFReal back = 0;
        if (CGPDFArrayGetString(array, i, &string)) PDFShow(scan, string);
        else if (CGPDFArrayGetNumber(array, i, &back)) {
            CGFloat by = -back / 1000 * scan->state.size;
            BOOL vertical = scan->state.font && scan->state.font->_vertical;
            scan->matrix = CGAffineTransformConcat(CGAffineTransformMakeTranslation(vertical ? 0 : by * scan->state.scale, vertical ? by : 0), scan->matrix);
        }
    }
}
static void PDFUseFont(PDFScan *scan, CGPDFDictionaryRef dictionary, CGFloat size)
{
    PDFTextFont *font = (id)NSMapGet(scan->fonts, dictionary);
    if (!font) { font = [[PDFTextFont alloc] initWithDictionary:dictionary]; NSMapInsert(scan->fonts, dictionary, font); [font release]; }
    scan->state.font = font; scan->state.size = size;
}
OPERATOR(PDFOpFont)
{
    SCAN; CGFloat size = PDFPop(s); const char *name = NULL; CGPDFDictionaryRef dictionary = NULL;
    if (!CGPDFScannerPopName(s, &name)) return;
    CGPDFObjectRef object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(s), "Font", name);
    if (object && CGPDFObjectGetValue(object, kCGPDFObjectTypeDictionary, &dictionary)) PDFUseFont(scan, dictionary, size);
    else scan->state.size = size;
}
OPERATOR(PDFOpGraphicsState)
{
    SCAN; const char *name = NULL; CGPDFDictionaryRef dictionary = NULL, font = NULL; CGPDFArrayRef array = NULL; CGPDFReal size = 0;
    if (!CGPDFScannerPopName(s, &name)) return;
    CGPDFObjectRef object = CGPDFContentStreamGetResource(CGPDFScannerGetContentStream(s), "ExtGState", name);
    if (object && CGPDFObjectGetValue(object, kCGPDFObjectTypeDictionary, &dictionary) && CGPDFDictionaryGetArray(dictionary, "Font", &array) &&
        CGPDFArrayGetDictionary(array, 0, &font) && CGPDFArrayGetNumber(array, 1, &size)) PDFUseFont(scan, font, size);
}
static void PDFTakeColor(CGPDFScannerRef s, PDFScan *scan, int parts) { for (int i = parts; i-- > 0;) scan->state.color[i] = PDFPop(s); scan->state.colorParts = parts; }
OPERATOR(PDFOpGray) { SCAN; PDFTakeColor(s, scan, 1); }
OPERATOR(PDFOpRGB) { SCAN; PDFTakeColor(s, scan, 3); }
OPERATOR(PDFOpCMYK) { SCAN; PDFTakeColor(s, scan, 4); }
OPERATOR(PDFOpColor)
{
    SCAN; CGPDFReal v[5]; int n = 0;
    while (n < 5 && CGPDFScannerPopNumber(s, &v[n])) n++;
    if (n != 1 && n != 3 && n != 4) return;
    for (int i = 0; i < n; i++) scan->state.color[i] = v[n - 1 - i];
    scan->state.colorParts = n;
}
OPERATOR(PDFOpObject)
{
    SCAN; const char *name = NULL; CGPDFStreamRef form = NULL; CGPDFDictionaryRef resources = NULL; CGPDFArrayRef array = NULL;
    if (!CGPDFScannerPopName(s, &name) || scan->forms > 12) return;
    CGPDFContentStreamRef parent = CGPDFScannerGetContentStream(s);
    CGPDFObjectRef object = CGPDFContentStreamGetResource(parent, "XObject", name);
    if (!object || !CGPDFObjectGetValue(object, kCGPDFObjectTypeStream, &form)) return;
    CGPDFDictionaryRef dictionary = CGPDFStreamGetDictionary(form);
    if (![PDFNameValue(dictionary, "Subtype") isEqualToString:@"Form"]) return;
    CGPDFDictionaryGetDictionary(dictionary, "Resources", &resources);
    size_t depth = scan->depth; CGAffineTransform matrix = scan->matrix, line = scan->line;
    PDFOpSave(s, info);
    CGPDFReal v[6];
    if (CGPDFDictionaryGetArray(dictionary, "Matrix", &array) && CGPDFArrayGetCount(array) == 6) {
        BOOL whole = YES;
        for (size_t i = 0; i < 6; i++) whole = CGPDFArrayGetNumber(array, i, &v[i]) && whole;
        if (whole) scan->state.ctm = CGAffineTransformConcat(CGAffineTransformMake(v[0], v[1], v[2], v[3], v[4], v[5]), scan->state.ctm);
    }
    CGPDFContentStreamRef stream = CGPDFContentStreamCreateWithStream(form, resources, parent);
    CGPDFScannerRef inner = stream ? CGPDFScannerCreate(stream, scan->table, scan) : NULL;
    scan->forms++;
    if (inner) { CGPDFScannerScan(inner); CGPDFScannerRelease(inner); }
    scan->forms--;
    if (stream) CGPDFContentStreamRelease(stream);
    if (scan->depth > depth) { scan->depth = depth + 1; PDFOpRestore(s, info); }
    scan->matrix = matrix; scan->line = line;
}

#pragma mark - Lines

typedef struct { size_t *glyphs; size_t count, room; CGPoint along; CGFloat baseline, up, down, from, to; } PDFRow;

static BOOL PDFIsBlank(NSString *text)
{
    unichar c = [text characterAtIndex:0];
    return text.length == 1 && [[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:c];
}

static BOOL PDFSameLine(const PDFRow *row, const PDFGlyph *g)
{
    if (row->along.x * g->along.x + row->along.y * g->along.y < 0.999) return NO;
    CGFloat over = MIN(row->baseline + row->up, g->baseline + g->up) - MAX(row->baseline - row->down, g->baseline - g->down);
    return over > 0.5 * MIN(row->up + row->down, g->up + g->down) && g->from > row->to - 1.5 * g->size;
}

static BOOL PDFReadsFromRight(NSString *text)
{
    unichar c = [text characterAtIndex:0];
    return (c >= 0x590 && c < 0x660) || (c >= 0x66a && c < 0x6f0) || (c >= 0x6fa && c < 0x900) || (c >= 0xfb1d && c < 0xfe00) || (c >= 0xfe70 && c < 0xff00);
}
static BOOL PDFReadsFromLeft(NSString *text) { return !PDFReadsFromRight(text) && [[NSCharacterSet alphanumericCharacterSet] characterIsMember:[text characterAtIndex:0]]; }

static void PDFReverse(size_t *a, size_t count) { for (size_t l = 0, r = count; l + 1 < r; l++) { size_t t = a[l]; a[l] = a[--r]; a[r] = t; } }

/* From the order glyphs stand in to the one they are read in. Gives whether the line as a whole goes from the right. */
static BOOL PDFPutInOrder(PDFScan *scan, size_t *glyphs, size_t count)
{
    size_t right = 0, left = 0;
#define TEXT(k) scan->glyphs[glyphs[k]].text
    for (size_t k = 0; k < count; k++) { right += PDFReadsFromRight(TEXT(k)); left += PDFReadsFromLeft(TEXT(k)); }
    if (!right) return NO;
    BOOL leftwards = right >= left;
    if (leftwards) PDFReverse(glyphs, count);
    /* turn round what goes against the line, with what lies inside it */
    for (size_t a = 0; a < count; a++) {
        BOOL (*against)(NSString *) = leftwards ? PDFReadsFromLeft : PDFReadsFromRight, (*with)(NSString *) = leftwards ? PDFReadsFromRight : PDFReadsFromLeft;
        if (!against(TEXT(a))) continue;
        size_t b = a;
        for (size_t k = a; k < count && !with(TEXT(k)); k++) if (against(TEXT(k))) b = k;
        PDFReverse(glyphs + a, b - a + 1);
        a = b;
    }
#undef TEXT
    return leftwards;
}

@implementation PDFPageText {
    NSString *_string;
    PDFChar *_chars;
    PDFLine *_lines; size_t _lineCount;
    NSArray *_styles;
}

- (void)_buildFrom:(PDFScan *)scan
{
    PDFRow *rows = NULL; size_t count = 0;
    for (size_t i = 0; i < scan->count; i++) {
        PDFGlyph *g = &scan->glyphs[i];
        PDFRow *row = count ? &rows[count - 1] : NULL;
        if (row && PDFSameLine(row, g)) {
            /* the same glyph again beside itself is a bolder one */
            PDFGlyph *last = &scan->glyphs[row->glyphs[row->count - 1]];
            if (fabs(last->from - g->from) < 0.1 * g->size && fabs(last->baseline - g->baseline) < 0.1 * g->size && [last->text isEqualToString:g->text] && !PDFIsBlank(g->text)) continue;
        } else {
            rows = realloc(rows, (count + 1) * sizeof *rows);
            row = &rows[count++];
            *row = (PDFRow){ .along = g->along, .baseline = g->baseline, .up = g->up, .down = g->down, .from = g->from, .to = g->to };
        }
        if (row->count == row->room) row->glyphs = realloc(row->glyphs, (row->room = row->room * 2 + 16) * sizeof *row->glyphs);
        row->glyphs[row->count++] = i;
        if (g->up + g->down > row->up + row->down) { row->baseline = g->baseline; row->up = g->up; row->down = g->down; }
        row->from = MIN(row->from, g->from); row->to = MAX(row->to, g->to);
    }
    /* reading order */
    size_t *order = malloc((count + 1) * sizeof *order);
    CGRect *boxes = malloc((count + 1) * sizeof *boxes);
    for (size_t i = 0; i < count; i++) {
        CGPoint u = rows[i].along;
        boxes[i] = CGRectApplyAffineTransform(CGRectMake(rows[i].from, rows[i].baseline - rows[i].down, rows[i].to - rows[i].from, rows[i].up + rows[i].down), CGAffineTransformMake(u.x, u.y, -u.y, u.x, 0, 0));
        size_t at = i;
        for (size_t k = 0; k < i; k++) {
            CGRect other = boxes[order[k]];
            if (MIN(CGRectGetMaxX(boxes[i]), CGRectGetMaxX(other)) > MAX(CGRectGetMinX(boxes[i]), CGRectGetMinX(other)) && CGRectGetMidY(boxes[i]) > CGRectGetMaxY(other)) { at = k; break; }
        }
        memmove(order + at + 1, order + at, (i - at) * sizeof *order);
        order[at] = i;
    }
    free(boxes);
    NSMutableString *string = [NSMutableString string];
    size_t room = 0; _lines = calloc(count + 1, sizeof *_lines);
#define ADD(piece, made) do { NSUInteger need = string.length + (piece).length; if (need > room) _chars = realloc(_chars, (room = need * 2 + 64) * sizeof *_chars); \
        for (NSUInteger q = string.length; q < need; q++) _chars[q] = (made); [string appendString:(piece)]; } while (0)
    for (size_t n = 0; n < count; n++) {
        PDFRow *row = &rows[order[n]];
        size_t first = 0, last = row->count;
        while (first < last && PDFIsBlank(scan->glyphs[row->glyphs[first]].text)) first++;
        while (last > first && PDFIsBlank(scan->glyphs[row->glyphs[last - 1]].text)) last--;
        if (first == last) continue;
        /* what stands apart has a space between it */
        size_t *read = malloc((last - first) * 2 * sizeof *read), length = 0;
        for (size_t k = first; k < last; k++) {
            PDFGlyph g = scan->glyphs[row->glyphs[k]];
            if (length && !PDFIsBlank(g.text)) {
                PDFGlyph before = scan->glyphs[read[length - 1]];
                if (!PDFIsBlank(before.text) && g.from - before.to > MAX(g.gap, before.gap)) {
                    before.from = before.to; before.to = g.from; before.text = @" ";
                    before.ink = CGRectMake(before.from, before.origin.y, before.to - before.from, 0);
                    if (scan->count == scan->capacity) scan->glyphs = realloc(scan->glyphs, (scan->capacity = scan->capacity * 2 + 256) * sizeof *scan->glyphs);
                    scan->glyphs[scan->count] = before; read[length++] = scan->count++;
                }
            }
            read[length++] = row->glyphs[k];
        }
        BOOL leftwards = PDFPutInOrder(scan, read, length);
        /* a line break goes with the character before it */
        if (string.length) { PDFChar end = _chars[string.length - 1]; end.from = end.to; end.ink = CGRectZero; ADD(@"\n", end); }
        PDFLine *line = &_lines[_lineCount];
        line->range.location = string.length; line->along = row->along; line->leftwards = leftwards;
        CGRect bounds = CGRectNull;
        for (size_t k = 0; k < length; k++) {
            PDFGlyph *g = &scan->glyphs[read[k]];
            CGPoint u = g->along;
#define BOX(a, b) CGRectStandardize(CGRectApplyAffineTransform(CGRectMake(a, g->baseline - g->down, (b) - (a), g->up + g->down), CGAffineTransformMake(u.x, u.y, -u.y, u.x, 0, 0)))
            BOOL blank = PDFIsBlank(g->text), against = PDFReadsFromRight(g->text);
            if (blank && [string hasSuffix:@" "]) continue;
            NSString *text = blank ? @" " : g->text;
            unichar c = [text characterAtIndex:0];
            /* ligatures of Latin letters, and characters that stand for a radical */
            if ((c >= 0xfb00 && c < 0xfb07) || (c >= 0x2f00 && c < 0x2fe0)) text = text.decomposedStringWithCompatibilityMapping;
            else if (c >= 0x2e80 && c < 0x2f00 && text.length == 1 && (c = PDFCharacterForRadical(c))) text = [NSString stringWithCharacters:&c length:1];
            NSUInteger parts = text.length;
            for (NSUInteger q = 0; q < parts; q++) {
                CGFloat a = g->from + (g->to - g->from) * q / parts, b = g->from + (g->to - g->from) * (q + 1) / parts;
                PDFChar made = { .box = BOX(a, b), .ink = g->ink, .from = a, .to = b, .line = (int)_lineCount, .style = g->style, .leftwards = against || (leftwards && !PDFReadsFromLeft(g->text)) };
                if (parts > 1) made.ink = CGRectIntersection(g->ink, made.box);
                bounds = CGRectUnion(bounds, made.box);
                ADD([text substringWithRange:NSMakeRange(q, 1)], made);
            }
        }
        line->range.length = string.length - line->range.location; line->bounds = bounds;
        free(read);
        _lineCount++;
    }
    for (size_t i = 0; i < count; i++) free(rows[i].glyphs);
    free(rows); free(order);
    _string = [string copy];
}

- (instancetype)initWithPage:(CGPDFPageRef)page
{
    if (!(self = [super init])) return nil;
    PDFScan scan = { .state = { .ctm = CGAffineTransformIdentity, .size = 1, .scale = 1, .colorParts = 1 }, .matrix = CGAffineTransformIdentity, .line = CGAffineTransformIdentity };
    scan.fonts = [NSMapTable mapTableWithKeyOptions:NSPointerFunctionsOpaqueMemory | NSPointerFunctionsOpaquePersonality valueOptions:NSPointerFunctionsStrongMemory];
    scan.styles = [NSMutableArray array]; scan.styleIndex = [NSMutableDictionary dictionary];
    static const struct { const char *name; CGPDFOperatorCallback call; } operators[] = {
        { "q", PDFOpSave }, { "Q", PDFOpRestore }, { "cm", PDFOpConcat }, { "BT", PDFOpBegin }, { "Tm", PDFOpMatrix }, { "Td", PDFOpMove }, { "TD", PDFOpMoveLeading }, { "T*", PDFOpNext },
        { "Tc", PDFOpCharacterSpacing }, { "Tw", PDFOpWordSpacing }, { "Tz", PDFOpScale }, { "TL", PDFOpLeading }, { "Ts", PDFOpRise }, { "Tf", PDFOpFont }, { "gs", PDFOpGraphicsState },
        { "Tj", PDFOpShow }, { "TJ", PDFOpShowArray }, { "'", PDFOpNextShow }, { "\"", PDFOpSpacedShow }, { "Do", PDFOpObject },
        { "g", PDFOpGray }, { "rg", PDFOpRGB }, { "k", PDFOpCMYK }, { "sc", PDFOpColor }, { "scn", PDFOpColor } };
    scan.table = CGPDFOperatorTableCreate();
    for (size_t i = 0; i < sizeof operators / sizeof *operators; i++) CGPDFOperatorTableSetCallback(scan.table, operators[i].name, operators[i].call);
    @autoreleasepool {
        CGPDFContentStreamRef stream = page ? CGPDFContentStreamCreateWithPage(page) : NULL;
        CGPDFScannerRef scanner = stream ? CGPDFScannerCreate(stream, scan.table, &scan) : NULL;
        if (scanner) { CGPDFScannerScan(scanner); CGPDFScannerRelease(scanner); }
        if (stream) CGPDFContentStreamRelease(stream);
        [self _buildFrom:&scan];
    }
    _styles = [scan.styles copy];
    for (size_t i = 0; i < scan.count; i++) [scan.glyphs[i].text release];
    free(scan.glyphs); free(scan.stack);
    CGPDFOperatorTableRelease(scan.table);
    return self;
}

- (NSString *)string { return _string; }

- (NSAttributedString *)attributedStringForRange:(NSRange)range
{
    range = NSIntersectionRange(range, NSMakeRange(0, _string.length));
    NSMutableAttributedString *made = [[[NSMutableAttributedString alloc] initWithString:[_string substringWithRange:range]] autorelease];
    for (NSUInteger i = 0; i < range.length;) {
        NSUInteger end = i + 1; int style = _chars[range.location + i].style;
        while (end < range.length && _chars[range.location + end].style == style) end++;
        [made setAttributes:_styles[(NSUInteger)style] range:NSMakeRange(i, end - i)];
        i = end;
    }
    return made;
}

- (CGRect)inkAtIndex:(NSUInteger)index { return index < _string.length ? _chars[index].ink : CGRectZero; }

- (NSUInteger)indexAtPoint:(CGPoint)point
{
    for (NSUInteger i = 0; i < _string.length; i++) if (CGRectContainsPoint(_chars[i].box, point) && [_string characterAtIndex:i] != '\n') return i;
    return NSNotFound;
}

- (const PDFLine *)_lineNear:(CGPoint)p
{
    const PDFLine *best = NULL; CGFloat least = CGFLOAT_MAX;
    for (size_t i = 0; i < _lineCount; i++) {
        CGRect r = _lines[i].bounds;
        CGFloat away = hypot(MAX(MAX(CGRectGetMinX(r) - p.x, p.x - CGRectGetMaxX(r)), 0), MAX(MAX(CGRectGetMinY(r) - p.y, p.y - CGRectGetMaxY(r)), 0));
        if (away < least) { least = away; best = &_lines[i]; }
    }
    return best;
}

/* The character of a line that is nearest. */
- (NSUInteger)_indexOn:(const PDFLine *)line at:(CGPoint)point
{
    CGFloat at = point.x * line->along.x + point.y * line->along.y, least = CGFLOAT_MAX;
    NSUInteger best = line->range.location;
    for (NSUInteger i = line->range.location; i < NSMaxRange(line->range) && least > 0; i++) {
        CGFloat away = MAX(MAX(_chars[i].from - at, at - _chars[i].to), 0);
        if (away < least) { least = away; best = i; }
    }
    return best;
}

/* Between which characters a click there puts an insertion point; past a line's end, it is after its line break. */
- (NSUInteger)caretAtPoint:(CGPoint)point
{
    const PDFLine *line = [self _lineNear:point];
    if (!line) return 0;
    NSUInteger i = [self _indexOn:line at:point];
    CGFloat at = point.x * line->along.x + point.y * line->along.y;
    if (_chars[i].leftwards ? at > (_chars[i].from + _chars[i].to) / 2 : at < (_chars[i].from + _chars[i].to) / 2) return i;
    return i + 1 == NSMaxRange(line->range) ? MIN(i + 2, _string.length) : i + 1;
}

/* The character nearest a point in the lines' columns, or NSNotFound beside them. */
- (NSUInteger)_indexNear:(CGPoint)point
{
    const PDFLine *line = [self _lineNear:point];
    if (!line) return NSNotFound;
    CGFloat at = point.x * line->along.x + point.y * line->along.y;
    for (NSUInteger i = line->range.location; i < NSMaxRange(line->range); i++) if (at >= _chars[i].from && at < _chars[i].to) return i;
    return NSNotFound;
}

/* The character a point belongs to, however far off. */
- (NSUInteger)indexNearestPoint:(CGPoint)point { const PDFLine *line = [self _lineNear:point]; return line ? [self _indexOn:line at:point] : 0; }

- (NSRange)wordAtIndex:(NSUInteger)index
{
    if (index >= _string.length) return NSMakeRange(_string.length, 0);
    CFStringTokenizerRef words = CFStringTokenizerCreate(NULL, (CFStringRef)_string, CFRangeMake(0, (CFIndex)_string.length), kCFStringTokenizerUnitWordBoundary, NULL);
    CFStringTokenizerGoToTokenAtIndex(words, (CFIndex)index);
    CFRange range = CFStringTokenizerGetCurrentTokenRange(words);
    CFRelease(words);
    return range.location == kCFNotFound ? NSMakeRange(index, 1) : NSMakeRange((NSUInteger)range.location, (NSUInteger)range.length);
}
- (NSRange)wordAtPoint:(CGPoint)point { NSUInteger i = [self _indexNear:point]; return i == NSNotFound ? NSMakeRange(0, 0) : [self wordAtIndex:i]; }

/* With its line break, if one follows. */
- (NSRange)lineAtIndex:(NSUInteger)index
{
    if (!_lineCount) return NSMakeRange(0, 0);
    NSRange range = _lines[_chars[MIN(index, _string.length - 1)].line].range;
    if (NSMaxRange(range) < _string.length) range.length++;
    return range;
}
- (NSRange)lineAtPoint:(CGPoint)point { NSUInteger i = [self _indexNear:point]; return i == NSNotFound ? NSMakeRange(0, 0) : [self lineAtIndex:i]; }

/* The stretches of characters whose middles are in a rectangle. */
- (NSArray *)rangesInRect:(CGRect)rect
{
    NSMutableArray *ranges = [NSMutableArray array]; NSRange run = NSMakeRange(0, 0);
    for (NSUInteger i = 0; i <= _string.length; i++) {
        BOOL inside = i < _string.length && CGRectContainsPoint(rect, CGPointMake(CGRectGetMidX(_chars[i].box), CGRectGetMidY(_chars[i].box)));
        if (inside) { if (!run.length) run.location = i; run.length++; }
        else if (run.length) { [ranges addObject:[NSValue valueWithRange:run]]; run.length = 0; }
    }
    return ranges;
}

/* One rectangle for each line a range has part in. */
- (NSArray *)rectsForRange:(NSRange)range
{
    NSMutableArray *rects = [NSMutableArray array];
    range = NSIntersectionRange(range, NSMakeRange(0, _string.length));
    for (NSUInteger i = range.location; i < NSMaxRange(range);) {
        CGRect whole = CGRectNull; int line = _chars[i].line;
        for (; i < NSMaxRange(range) && _chars[i].line == line; i++) if ([_string characterAtIndex:i] != '\n') whole = CGRectUnion(whole, _chars[i].box);
        if (!CGRectIsNull(whole)) [rects addObject:[NSValue valueWithRect:whole]];
    }
    return rects;
}

- (void)dealloc { [_string release]; [_styles release]; free(_chars); free(_lines); [super dealloc]; }
@end
