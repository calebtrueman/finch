/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What WebKit asks of CoreText, against Apple's: matching by family and
 * PostScript name whatever the case, CSS weights and widths, fonts made from
 * data with features and variations, glyph coverage, shaping a run of glyphs
 * in place (CTFontShapeGlyphs), and lines from a provider of characters.
 * Run it on Apple's CoreText and on Finch's with the same open fonts and diff
 * the output. Fonts the systems choose by themselves differ, and only whether
 * there is one is printed.
 */
#import <CoreText/CoreText.h>
#import <CoreText/SFNTLayoutTypes.h>
#import <Foundation/Foundation.h>
#include <math.h>
#include <stdlib.h>

typedef CF_OPTIONS(CFOptionFlags, ShapeOptions) { kKerning = 1, kClusters = 2, kRightToLeft = 4 };
typedef const UniChar *(*UniCharProvider)(CFIndex, CFIndex *, CFDictionaryRef *, void *);
typedef void (*UniCharDispose)(const UniChar *, void *);

extern CTFontDescriptorRef CTFontDescriptorCreateForCSSFamily(CFStringRef family, CFStringRef language);
extern CTFontDescriptorRef CTFontDescriptorCreateLastResort(void);
extern CTFontDescriptorRef CTFontDescriptorCreateWithTextStyle(CFStringRef style, CFStringRef size, CFStringRef language);
extern CTFontDescriptorRef CTFontManagerCreateMemorySafeFontDescriptorFromData(CFDataRef data);
extern uint32_t CTFontDescriptorGetOptions(CTFontDescriptorRef d);
extern CTFontSymbolicTraits CTFontGetPhysicalSymbolicTraits(CTFontRef f);
extern bool CTFontIsAppleColorEmoji(CTFontRef f);
extern CGFloat CTFontGetSbixImageSizeForGlyphAndContentsScale(CTFontRef f, CGGlyph glyph, CGFloat scale);
extern CFBitVectorRef CTFontCopyColorGlyphCoverage(CTFontRef f);
extern CFBitVectorRef CTFontCopyGlyphCoverageForFeature(CTFontRef f, CFDictionaryRef feature);
extern CTFontRef CTFontCreateForCharactersWithLanguageAndOption(CTFontRef f, const UniChar *s, CFIndex n, CFStringRef language,
                                                                CFOptionFlags option, CFIndex *covered);
extern bool CTFontGetGlyphsForCharacterRange(CTFontRef f, CGGlyph glyphs[], CFRange range);
extern bool CTFontGetVerticalGlyphsForCharacters(CTFontRef f, const UniChar characters[], CGGlyph glyphs[], CFIndex count);
extern CGSize CTFontShapeGlyphs(CTFontRef f, CGGlyph glyphs[], CGSize advances[], CGPoint origins[], CFIndex indexes[],
                                const UniChar chars[], CFIndex count, ShapeOptions options, CFStringRef language,
                                void (^handler)(CFRange, CGGlyph **, CGSize **, CGPoint **, CFIndex **));
extern CTLineRef CTLineCreateWithUniCharProvider(UniCharProvider provide, UniCharDispose dispose, void *refCon);
extern CTTypesetterRef CTTypesetterCreateWithUniCharProviderAndOptions(UniCharProvider provide, UniCharDispose dispose,
                                                                       void *refCon, CFDictionaryRef options);
extern CGSize CTRunGetInitialAdvance(CTRunRef run);
extern const CFStringRef kCTFontPostScriptNameAttribute, kCTFontCSSWeightAttribute, kCTFontCSSWidthAttribute,
    kCTFontUserInstalledAttribute, kCTFontReferenceURLAttribute;
extern const CFStringRef kCTUIFontTextStyleTitle4;
extern const CFStringRef kCTFontCSSFamilySerif, kCTFontCSSFamilySansSerif, kCTFontCSSFamilyCursive, kCTFontCSSFamilyFantasy,
    kCTFontCSSFamilyMonospace;

#define FONT(f) ((__bridge id)(f))

static NSString *
fontPath(NSString *file)
{
    const char *dirs[] = {getenv("FINCH_TEST_FONTS"), "/usr/local/share/finch/test-fonts", "build/src/skia/resources/fonts",
                          "build/root/System/Library/Fonts", "/System/Library/Fonts"};
    for (int i = 0; i < 5; i++) {
        NSString *path = dirs[i] ? [@(dirs[i]) stringByAppendingPathComponent:file] : nil;
        if (path && [NSFileManager.defaultManager fileExistsAtPath:path])
            return path;
    }
    fprintf(stderr, "no test font %s\n", file.UTF8String);
    exit(1);
}

static id
descriptorFromFile(NSString *file)
{
    NSData *data = [NSData dataWithContentsOfFile:fontPath(file)];
    return CFBridgingRelease(CTFontManagerCreateFontDescriptorFromData((__bridge CFDataRef)data));
}

static CTFontRef
fontWith(id d, CGFloat size, NSDictionary *attributes) CF_RETURNS_RETAINED
{
    id with = CFBridgingRelease(
        CTFontDescriptorCreateCopyWithAttributes((__bridge CTFontDescriptorRef)d, (__bridge CFDictionaryRef)attributes));
    return CTFontCreateWithFontDescriptor((__bridge CTFontDescriptorRef)with, size, NULL);
}

static NSString *
attribute(id d, CFStringRef key)
{
    id v = CFBridgingRelease(CTFontDescriptorCopyAttribute((__bridge CTFontDescriptorRef)d, key));
    return [[v description] stringByReplacingOccurrencesOfString:@"\n" withString:@""];
}

#pragma mark - Matching

static void
matching(void)
{
    for (NSString *file in @[@"LiberationSans-Regular.ttf", @"LiberationSans-Bold.ttf", @"LiberationSans-Italic.ttf",
                             @"LiberationSans-BoldItalic.ttf", @"Inter-Thin.ttf", @"Inter-ExtraLight.ttf", @"Inter-Light.ttf",
                             @"Inter-Regular.ttf", @"Inter-Medium.ttf", @"Inter-SemiBold.ttf", @"Inter-Bold.ttf",
                             @"Inter-ExtraBold.ttf", @"Inter-Black.ttf"])
        CTFontManagerRegisterFontsForURL((__bridge CFURLRef)[NSURL fileURLWithPath:fontPath(file)], kCTFontManagerScopeProcess,
                                         NULL);
    struct { CFStringRef key; NSString *value; } asked[] = {
        {kCTFontFamilyNameAttribute, @"Liberation Sans"},
        {kCTFontFamilyNameAttribute, @"liberation sans"},
        {kCTFontFamilyNameAttribute, @"no such family"},
        {kCTFontPostScriptNameAttribute, @"liberationsans-bold"},
        {kCTFontPostScriptNameAttribute, @"no such name"},
    };
    for (unsigned i = 0; i < sizeof asked / sizeof asked[0]; i++) {
        NSDictionary *a = @{(__bridge id)asked[i].key : asked[i].value};
        id d = CFBridgingRelease(CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)a));
        for (int with = 0; with < 2; with++) {
            CFSetRef mandatory = with ? (__bridge CFSetRef)[NSSet setWithObject:(__bridge id)asked[i].key] : NULL;
            NSArray *all = CFBridgingRelease(CTFontDescriptorCreateMatchingFontDescriptors((__bridge CTFontDescriptorRef)d, mandatory));
            NSMutableArray *names = [NSMutableArray array];
            for (id m in all)
                [names addObject:attribute(m, kCTFontNameAttribute)];
            [names sortUsingSelector:@selector(compare:)];
            printf("match '%s'%s: %s\n", asked[i].value.UTF8String, with ? " mandatory" : "",
                   all ? [names componentsJoinedByString:@" "].UTF8String : "none");
        }
    }
    for (NSString *n in @[@"LiberationSans", @"LiberationSans-Bold", @"LiberationSans-BoldItalic", @"Inter-Thin", @"Inter-ExtraLight",
                          @"Inter-Light", @"Inter-Regular", @"Inter-Medium", @"Inter-SemiBold", @"Inter-Bold", @"Inter-ExtraBold",
                          @"Inter-Black"]) {
        id d = CFBridgingRelease(CTFontDescriptorCreateWithNameAndSize((__bridge CFStringRef)n, 0));
        printf("%s: css %s %s, name %s\n", n.UTF8String, attribute(d, kCTFontCSSWeightAttribute).UTF8String,
               attribute(d, kCTFontCSSWidthAttribute).UTF8String, attribute(d, kCTFontPostScriptNameAttribute).UTF8String);
    }
    const CFStringRef css[] = {kCTFontCSSFamilySerif, kCTFontCSSFamilySansSerif, kCTFontCSSFamilyCursive, kCTFontCSSFamilyFantasy,
                               kCTFontCSSFamilyMonospace, CFSTR("bogus")};
    for (unsigned i = 0; i < 6; i++) {
        id d = CFBridgingRelease(CTFontDescriptorCreateForCSSFamily(css[i], CFSTR("en")));
        CTFontRef f = d ? CTFontCreateWithFontDescriptor((__bridge CTFontDescriptorRef)d, 16, NULL) : NULL;
        printf("css %s: %s", ((__bridge NSString *)css[i]).UTF8String, d ? "a family" : "none");
        if (f && i == 4)
            printf(", monospaced %d", (CTFontGetSymbolicTraits(f) & kCTFontMonoSpaceTrait) != 0);
        printf("\n");
        if (f)
            CFRelease(f);
    }
    id last = CFBridgingRelease(CTFontDescriptorCreateLastResort());
    printf("last resort: %s\n", attribute(last, kCTFontNameAttribute).UTF8String);
    id style = CFBridgingRelease(CTFontDescriptorCreateWithTextStyle(CFSTR("UICTFontTextStyleBody"), CFSTR("UICTContentSizeCategoryL"), NULL));
    printf("text style body: size %s\n", attribute(style, kCTFontSizeAttribute).UTF8String);
}

#pragma mark - Fonts from data

static void
fromData(void)
{
    NSData *data = [NSData dataWithContentsOfFile:fontPath(@"LiberationSerif-Regular.ttf")];
    id d = CFBridgingRelease(CTFontManagerCreateMemorySafeFontDescriptorFromData((__bridge CFDataRef)data));
    printf("memory safe: %s\n", d ? attribute(d, kCTFontNameAttribute).UTF8String : "none");
    d = CFBridgingRelease(CTFontManagerCreateMemorySafeFontDescriptorFromData(
        (__bridge CFDataRef)[@"not a font" dataUsingEncoding:NSUTF8StringEncoding]));
    printf("memory safe, not a font: %s\n", d ? "a descriptor" : "none");
    d = CFBridgingRelease(CTFontManagerCreateFontDescriptorFromData((__bridge CFDataRef)[NSData data]));
    printf("empty data: %s\n", d ? "a descriptor" : "none");

    /* the descriptor carries its font, whatever attributes are added */
    d = descriptorFromFile(@"LiberationSerif-Regular.ttf");
    CTFontRef f = fontWith(d, 20, @{(id)kCTFontCascadeListAttribute : @[]});
    id back = CFBridgingRelease(CTFontCopyFontDescriptor(f));
    CTFontRef again = CTFontCreateWithFontDescriptor((__bridge CTFontDescriptorRef)back, 0, NULL);
    printf("from data: %s %g, again %s %g equal %d\n", [CFBridgingRelease(CTFontCopyPostScriptName(f)) UTF8String], CTFontGetSize(f),
           [CFBridgingRelease(CTFontCopyPostScriptName(again)) UTF8String], CTFontGetSize(again), CFEqual(f, again));
    printf("emoji %d, sbix %g, colour %d, physical traits %x\n", CTFontIsAppleColorEmoji(f),
           CTFontGetSbixImageSizeForGlyphAndContentsScale(f, 40, 0), CTFontCopyColorGlyphCoverage(f) != NULL,
           CTFontGetPhysicalSymbolicTraits(f));
    CFRelease(again);
    CFRelease(f);

    /* variations */
    d = descriptorFromFile(@"Distortable.ttf");
    f = CTFontCreateWithFontDescriptor((__bridge CTFontDescriptorRef)d, 32, NULL);
    NSArray *axes = CFBridgingRelease(CTFontCopyVariationAxes(f));
    for (NSDictionary *a in axes)
        printf("axis %s %s..%s, %s\n", [[a[(id)kCTFontVariationAxisIdentifierKey] description] UTF8String],
               [[a[(id)kCTFontVariationAxisMinimumValueKey] description] UTF8String],
               [[a[(id)kCTFontVariationAxisMaximumValueKey] description] UTF8String],
               [[a[(id)kCTFontVariationAxisDefaultValueKey] description] UTF8String]);
    NSNumber *wght = @(0x77676874);
    for (NSNumber *w in @[@0.5, @1, @1.5, @2, @9]) {
        CTFontRef v = fontWith(d, 32, @{(id)kCTFontVariationAttribute : @{wght : w, @(0x77647468) : @100}});
        UniChar c[] = {'a', 'b'};
        CGGlyph g[2];
        CGSize adv[2];
        CTFontGetGlyphsForCharacters(v, c, g, 2);
        CTFontGetAdvancesForGlyphs(v, kCTFontOrientationHorizontal, g, adv, 2);
        CGRect box = CTFontGetBoundingRectsForGlyphs(v, kCTFontOrientationHorizontal, g, NULL, 1);
        NSDictionary *var = CFBridgingRelease(CTFontCopyVariation(v));
        printf("wght %g: advances %.3f %.3f, box %.2f wide, reported %.2f\n", w.doubleValue, adv[0].width, adv[1].width, box.size.width,
               [var[wght] doubleValue]);
        CFRelease(v);
    }
    CFRelease(f);
}

#pragma mark - Coverage

static void
coverage(void)
{
    CTFontRef f = CTFontCreateWithFontDescriptor((__bridge CTFontDescriptorRef)descriptorFromFile(@"Inter-Regular.ttf"), 16, NULL);
    CGGlyph glyphs[95];
    bool all = CTFontGetGlyphsForCharacterRange(f, glyphs, CFRangeMake(' ', 95));
    printf("range: %d", all);
    for (int i = 0; i < 95; i += 13)
        printf(" %d", glyphs[i]);
    printf("\n");
    for (NSString *tag in @[@"smcp", @"case", @"tnum", @"frac", @"zzzz"]) {
        CFBitVectorRef v = CTFontCopyGlyphCoverageForFeature(
            f, (__bridge CFDictionaryRef) @{(id)kCTFontOpenTypeFeatureTag : tag, (id)kCTFontOpenTypeFeatureValue : @1});
        CFIndex n = v ? CFBitVectorGetCount(v) : -1;
        printf("feature %s: %s, %ld glyphs\n", tag.UTF8String, v ? "covered" : "none", v ? CFBitVectorGetCountOfBit(v, CFRangeMake(0, n), 1) : 0L);
        if (v)
            CFRelease(v);
    }
    UniChar c[] = {'a', 0x3001};
    CGGlyph vertical[2] = {0, 0};
    bool ok = CTFontGetVerticalGlyphsForCharacters(f, c, vertical, 2);
    printf("vertical, no vert feature: %d %d %d\n", ok, vertical[0], vertical[1]);
    CFRelease(f);

    f = CTFontCreateWithFontDescriptor((__bridge CTFontDescriptorRef)descriptorFromFile(@"NotoSansCJKsc-Regular.otf"), 16, NULL);
    UniChar cjk[] = {0x3001, 0x300c, 0x4e00, 0x30fc};
    CGGlyph across[4], down[4];
    CTFontGetGlyphsForCharacters(f, cjk, across, 4);
    ok = CTFontGetVerticalGlyphsForCharacters(f, cjk, down, 4);
    printf("vertical: %d", ok);
    for (int i = 0; i < 4; i++)
        printf(" %d>%d", across[i], down[i]);
    printf("\n");
    CFRelease(f);

    CFIndex covered;
    CTFontRef serif = CTFontCreateWithFontDescriptor((__bridge CTFontDescriptorRef)descriptorFromFile(@"FragmentMono-Regular.otf"), 14, NULL);
    struct { NSString *s; CFOptionFlags option; } asked[] = {
        {@"a", 3}, {@" ", 3}, {@"\u05d0", 3}, {@"\u05d0", 0}, {@"\U0001f600", 3}, {@"\uffff", 3}, {@"ab", 1},
    };
    for (unsigned i = 0; i < sizeof asked / sizeof asked[0]; i++) {
        UniChar s[8];
        NSUInteger n = asked[i].s.length;
        [asked[i].s getCharacters:s range:NSMakeRange(0, n)];
        covered = -1;
        CTFontRef got = CTFontCreateForCharactersWithLanguageAndOption(serif, s, (CFIndex)n, NULL, asked[i].option, &covered);
        printf("fallback U+%04X option %lu: %s, covered %ld of %lu, size %g\n", s[0], asked[i].option,
               !got ? "none" : CFEqual(got, serif) ? "itself" : "another font", covered, (unsigned long)n, got ? CTFontGetSize(got) : 0);
        if (got)
            CFRelease(got);
    }
    CFRelease(serif);
}

#pragma mark - Shaping in place

typedef struct {
    CGGlyph glyphs[256];
    CGSize advances[256];
    CGPoint origins[256];
    CFIndex indexes[256];
    CFIndex count;
} Buffer;

static void
shape(const char *label, CTFontRef f, NSString *s, ShapeOptions options, NSString *language)
{
    __block Buffer b = {0};
    UniChar chars[256];
    CFIndex n = (CFIndex)s.length;
    [s getCharacters:chars range:NSMakeRange(0, s.length)];
    for (CFIndex i = 0; i < n; i++) {
        bool pair = CFStringIsSurrogateHighCharacter(chars[i]) && i + 1 < n;
        CGGlyph g[2] = {0, 0};
        CTFontGetGlyphsForCharacters(f, chars + i, g, pair ? 2 : 1);
        b.glyphs[b.count] = g[0];
        CTFontGetAdvancesForGlyphs(f, kCTFontOrientationHorizontal, g, &b.advances[b.count], 1);
        b.indexes[b.count++] = i;
        i += pair;
    }
    CGSize initial = CTFontShapeGlyphs(f, b.glyphs, b.advances, b.origins, b.indexes, chars, b.count, options,
                                       (__bridge CFStringRef)language,
                                       ^(CFRange r, CGGlyph **g, CGSize **a, CGPoint **o, CFIndex **x) {
        if (r.location > b.count)
            r.location = b.count;
        if (r.length < 0) {
            CFIndex k = MIN(-r.length, r.location), from = r.location, to = r.location - k;
            memmove(b.glyphs + to, b.glyphs + from, sizeof(CGGlyph) * (size_t)(b.count - from));
            memmove(b.advances + to, b.advances + from, sizeof(CGSize) * (size_t)(b.count - from));
            memmove(b.origins + to, b.origins + from, sizeof(CGPoint) * (size_t)(b.count - from));
            memmove(b.indexes + to, b.indexes + from, sizeof(CFIndex) * (size_t)(b.count - from));
            b.count -= k;
        } else {
            CFIndex k = r.length, from = r.location;
            memmove(b.glyphs + from + k, b.glyphs + from, sizeof(CGGlyph) * (size_t)(b.count - from));
            memmove(b.advances + from + k, b.advances + from, sizeof(CGSize) * (size_t)(b.count - from));
            memmove(b.origins + from + k, b.origins + from, sizeof(CGPoint) * (size_t)(b.count - from));
            memmove(b.indexes + from + k, b.indexes + from, sizeof(CFIndex) * (size_t)(b.count - from));
            for (CFIndex i = from; i < from + k; i++) {
                b.glyphs[i] = 0;
                b.advances[i] = CGSizeZero;
                b.origins[i] = CGPointZero;
                b.indexes[i] = 0;
            }
            b.count += k;
        }
        *g = b.glyphs, *a = b.advances, *o = b.origins, *x = b.indexes;
    });
    printf("shape %s '%s' %lu%s%s: initial %.3f %.3f", label, s.UTF8String, (unsigned long)options, language ? " " : "",
           language ? language.UTF8String : "", initial.width, initial.height);
    for (CFIndex i = 0; i < b.count; i++) {
        printf(" [%ld] %d %.3f", b.indexes[i], b.glyphs[i], b.advances[i].width);
        if (fabs(b.origins[i].x) > 0.0005 || fabs(b.origins[i].y) > 0.0005 || b.advances[i].height)
            printf(" (%.3f %.3f)", b.origins[i].x, b.origins[i].y);
    }
    printf("\n");
}

static NSDictionary *
feature(NSString *tag, int value)
{
    return @{(id)kCTFontOpenTypeFeatureTag : tag, (id)kCTFontOpenTypeFeatureValue : @(value)};
}

static void
shaping(void)
{
    id sans = descriptorFromFile(@"LiberationSans-Regular.ttf"), noto = descriptorFromFile(@"NotoSans-Regular.ttf"),
       inter = descriptorFromFile(@"Inter-Regular.ttf"), hebrew = descriptorFromFile(@"NotoSansHebrew-Regular.ttf"),
       arabic = descriptorFromFile(@"NotoSansArabic-Regular.ttf"), roboto = descriptorFromFile(@"Roboto-Regular.ttf");
    CTFontRef f = fontWith(sans, 20, @{});
    shape("sans", f, @"AVATAR To We.", kKerning | kClusters, nil);
    shape("sans", f, @"AVATAR To We.", kClusters, nil);
    shape("sans", f, @"A", kKerning | kClusters, @"en");
    shape("sans", f, @"office flight", kKerning | kClusters, @"en");
    CFRelease(f);
    f = fontWith(noto, 20, @{});
    shape("noto", f, @"office AVA", kKerning | kClusters, nil);
    shape("noto", f, @"e\u0301a\u0323\u0302", kKerning | kClusters, nil);
    CFRelease(f);
    f = fontWith(roboto, 18, @{});
    shape("roboto", f, @"fi ffi AV", kKerning | kClusters, nil);
    CFRelease(f);
    f = fontWith(inter, 16, @{(id)kCTFontFeatureSettingsAttribute : @[feature(@"tnum", 1)]});
    shape("inter tnum", f, @"0123", kKerning | kClusters, nil);
    CFRelease(f);
    f = fontWith(inter, 16, @{(id)kCTFontFeatureSettingsAttribute : @[feature(@"calt", 0), feature(@"ss01", 1)]});
    shape("inter ss01", f, @"1->4 3x3", kKerning | kClusters, nil);
    CFRelease(f);
    f = fontWith(inter, 16, @{});
    shape("inter", f, @"1->4 3x3", kKerning | kClusters, nil);
    CFRelease(f);
    f = fontWith(noto, 20, @{(id)kCTFontFeatureSettingsAttribute : @[feature(@"liga", 0)]});
    shape("noto no liga", f, @"office", kKerning | kClusters, nil);
    CFRelease(f);
    f = fontWith(sans, 16, @{});
    shape("hebrew sans", f, @"דה ים", kKerning | kClusters | kRightToLeft, nil);
    shape("hebrew sans", f, @"דה", kKerning | kClusters | kRightToLeft, @"he");
    shape("hebrew sans", f, @"דה", kKerning | kClusters, nil);
    shape("hebrew sans", f, @"דה ים", kKerning | kClusters, nil);
    shape("latin, right to left", f, @"AV To", kKerning | kClusters | kRightToLeft, nil);
    CFRelease(f);
    f = fontWith(hebrew, 20, @{});
    shape("hebrew", f, @"שלום עולם", kKerning | kClusters | kRightToLeft, @"he");
    shape("hebrew", f, @"שָׁלוֹם", kKerning | kClusters | kRightToLeft, @"he");
    CFRelease(f);
    f = fontWith(arabic, 20, @{});
    shape("arabic", f, @"سلام", kKerning | kClusters | kRightToLeft, @"ar");
    CFRelease(f);
}

#pragma mark - Lines from a provider

typedef struct {
    const UniChar *chars;
    CFIndex count;
    CFDictionaryRef attributes;
    int provided, disposed;
} Source;

static const UniChar *
provide(CFIndex index, CFIndex *count, CFDictionaryRef *attributes, void *info)
{
    Source *s = info;
    if (index < 0 || index >= s->count)
        return NULL;
    s->provided++;
    *count = s->count - index;
    *attributes = s->attributes;
    return s->chars + index;
}

/* (Apple's CoreText may split a run before marks, and gives a mark its own string index; Finch's, its
   cluster's. For text with marks only the glyphs and their places are printed.) */
static void
line(const char *label, id d, CGFloat size, NSString *s, int level, bool marks)
{
    CTFontRef f = CTFontCreateWithFontDescriptor((__bridge CTFontDescriptorRef)d, size, NULL);
    UniChar chars[256];
    [s getCharacters:chars range:NSMakeRange(0, s.length)];
    NSDictionary *a = @{(id)kCTFontAttributeName : FONT(f)};
    Source source = {chars, (CFIndex)s.length, (__bridge CFDictionaryRef)a, 0, 0};
    CTLineRef l;
    if (level < 0) {
        l = CTLineCreateWithUniCharProvider(provide, NULL, &source);
    } else {
        NSDictionary *options = @{(id)kCTTypesetterOptionForcedEmbeddingLevel : @(level)};
        CTTypesetterRef t = CTTypesetterCreateWithUniCharProviderAndOptions(provide, NULL, &source, (__bridge CFDictionaryRef)options);
        l = CTTypesetterCreateLine(t, CFRangeMake(0, 0));
        CFRelease(t);
    }
    printf("line %s '%s' level %d: width %.3f\n", label, s.UTF8String, level, CTLineGetTypographicBounds(l, NULL, NULL, NULL));
    for (id r in (__bridge NSArray *)CTLineGetGlyphRuns(l)) {
        CTRunRef run = (__bridge CTRunRef)r;
        CFIndex n = CTRunGetGlyphCount(run);
        CFRange range = CTRunGetStringRange(run);
        CGGlyph glyphs[256];
        CGSize base[256], advances[256];
        CGPoint origins[256];
        CFIndex indices[256];
        CTRunGetGlyphs(run, CFRangeMake(0, 0), glyphs);
        CTRunGetStringIndices(run, CFRangeMake(0, 0), indices);
        CTRunGetAdvances(run, CFRangeMake(0, 0), advances);
        CTRunGetBaseAdvancesAndOrigins(run, CFRangeMake(0, 0), base, origins);
        CGSize initial = CTRunGetInitialAdvance(run);
        if (!marks)
            printf("  run %ld+%ld status %x initial %.3f %.3f\n   ", range.location, range.length,
                   CTRunGetStatus(run) & (kCTRunStatusRightToLeft | 16), initial.width, initial.height);
        for (CFIndex i = 0; i < n; i++) {
            if (marks)
                printf(" %d", glyphs[i]);
            else
                printf(" [%ld] %d %.3f", indices[i], glyphs[i], advances[i].width);
            if (marks || CTRunGetStatus(run) & 16)
                printf(" (%.3f; %.3f %.3f)", fabs(base[i].width) < 0.0005 ? 0 : base[i].width, origins[i].x, origins[i].y);
        }
        if (!marks)
            printf("\n");
    }
    if (marks)
        printf("\n");
    CFRelease(l);
    CFRelease(f);
}

static void
lines(void)
{
    id noto = descriptorFromFile(@"NotoSans-Regular.ttf"), hebrew = descriptorFromFile(@"NotoSansHebrew-Regular.ttf"),
       arabic = descriptorFromFile(@"NotoSansArabic-Regular.ttf");
    line("noto", noto, 20, @"office", -1, false);
    line("noto", noto, 20, @"office", 0, false);
    line("noto", noto, 20, @"abc", 1, false);
    line("noto", noto, 20, @"q\u0323\u0302x", -1, true);
    line("hebrew", hebrew, 20, @"שלום", -1, false);
    line("hebrew", hebrew, 20, @"שלום", 0, false);
    line("hebrew", hebrew, 20, @"שלום", 1, false);
    line("hebrew", hebrew, 20, @"שָׁלוֹם", -1, true);
    line("hebrew", hebrew, 20, @"שָׁלוֹם", 1, true);
    line("arabic", arabic, 20, @"سَلام", 1, true);
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        printf("finch-ct-css-test\n");
        matching();
        fromData();
        coverage();
        shaping();
        lines();
    }
    return 0;
}
