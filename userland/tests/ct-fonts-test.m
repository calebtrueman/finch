/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CoreText's font fallback, colour glyphs and Objective-C classes against
 * Apple's: cascade lists (how fonts get, keep and report them, and which font
 * CTFontCreateForString and a line choose from them), glyphs with colour
 * layers (COLR) and pictures (sbix), and the classes the SDK lists without a
 * header. Run it on Apple's CoreText and on Finch's with the same open fonts
 * and diff the output.
 *
 * Text that neither the font nor its list has goes to the system's own fonts,
 * which differ: those are only printed as "another font". Apple's CoreText
 * refuses Noto's colour emoji font, so emoji aren't named either.
 */
#import <CoreText/CoreText.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <math.h>
#include <stdlib.h>

#define FONT(f) ((__bridge id)(f))

static NSString *
fontPath(NSString *file, const char *const *dirs, int count)
{
    for (int i = 0; i < count; i++) {
        NSString *path = dirs[i] ? [@(dirs[i]) stringByAppendingPathComponent:file] : nil;
        if (path && [NSFileManager.defaultManager fileExistsAtPath:path])
            return path;
    }
    fprintf(stderr, "no test font %s\n", file.UTF8String);
    exit(1);
}

static NSString *
systemFont(NSString *file)
{
    const char *dirs[] = {getenv("FINCH_TEST_FONTS"), "build/root/System/Library/Fonts",
                          "../../build/root/System/Library/Fonts", "/System/Library/Fonts"};
    return fontPath(file, dirs, 4);
}

static CGFontRef
sampleFont(NSString *file) CF_RETURNS_RETAINED
{
    const char *dirs[] = {getenv("FINCH_TEST_FONTS"), "/usr/local/share/finch/test-fonts", "build/src/skia/resources/fonts",
                          "../../build/src/skia/resources/fonts"};
    CGDataProviderRef p = CGDataProviderCreateWithFilename(fontPath(file, dirs, 4).fileSystemRepresentation);
    CGFontRef f = CGFontCreateWithDataProvider(p);
    CGDataProviderRelease(p);
    return f;
}

static NSArray *known;

static NSString *
name(CTFontRef f)
{
    NSString *n = CFBridgingRelease(CTFontCopyPostScriptName(f));
    return [known containsObject:n] ? n : @"another font";
}

static id
descriptor(NSString *psName)
{
    return CFBridgingRelease(CTFontDescriptorCreateWithNameAndSize((__bridge CFStringRef)psName, 0));
}

static CTFontRef
withAttributes(CTFontRef f, CGFloat size, NSDictionary *attributes) CF_RETURNS_RETAINED
{
    CTFontDescriptorRef d = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)attributes);
    CTFontRef made = CTFontCreateCopyWithAttributes(f, size, NULL, d);
    CFRelease(d);
    return made;
}

static CTFontRef
withList(CTFontRef f, NSArray<NSString *> *names) CF_RETURNS_RETAINED
{
    NSMutableArray *list = [NSMutableArray array];
    for (NSString *n in names)
        [list addObject:descriptor(n)];
    return withAttributes(f, 0, @{(id)kCTFontCascadeListAttribute : list});
}

static void
ask(const char *label, CTFontRef f, NSString *s, NSRange r)
{
    CTFontRef found = CTFontCreateForString(f, (__bridge CFStringRef)s, CFRangeMake((CFIndex)r.location, (CFIndex)r.length));
    NSArray *list = CFBridgingRelease(CTFontCopyAttribute(found, kCTFontCascadeListAttribute));
    printf("%s '%s' %lu+%lu: %s %g, list %ld\n", label, s.UTF8String, (unsigned long)r.location, (unsigned long)r.length,
           name(found).UTF8String, CTFontGetSize(found), list ? (long)list.count : -1);
    CFRelease(found);
}

static void
askAll(const char *label, CTFontRef f, NSArray<NSString *> *strings)
{
    for (NSString *s in strings)
        ask(label, f, s, NSMakeRange(0, s.length));
}

static void
runs(CTFontRef f, NSString *s)
{
    NSAttributedString *text = [[NSAttributedString alloc] initWithString:s attributes:@{(id)kCTFontAttributeName : FONT(f)}];
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)text);
    printf("line '%s':", s.UTF8String);
    /* (runs in one font are joined: Apple's also ends them where the script changes) */
    NSString *last = nil;
    for (id run in (__bridge NSArray *)CTLineGetGlyphRuns(line)) {
        CFRange r = CTRunGetStringRange((__bridge CTRunRef)run);
        NSString *n = name((__bridge CTFontRef)((__bridge NSDictionary *)CTRunGetAttributes((__bridge CTRunRef)run))[(id)kCTFontAttributeName]);
        if (![n isEqual:last])
            printf(" %ld %s", r.location, n.UTF8String);
        last = n;
    }
    printf("\n");
    CFRelease(line);
}

static void
fallback(void)
{
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *file in @[@"LiberationSerif-Regular.ttf", @"LiberationSerif-Bold.ttf", @"FragmentMono-Regular.otf",
                             @"NotoSans-Regular.ttf", @"NotoSansHebrew-Regular.ttf", @"NotoSansArabic-Regular.ttf",
                             @"NotoSansCJKsc-Regular.otf", @"DejaVuSansMono.ttf"]) {
        NSURL *url = [NSURL fileURLWithPath:systemFont(file)];
        CTFontManagerRegisterFontsForURL((__bridge CFURLRef)url, kCTFontManagerScopeProcess, NULL);
        CGDataProviderRef p = CGDataProviderCreateWithURL((__bridge CFURLRef)url);
        CGFontRef cg = CGFontCreateWithDataProvider(p);
        [names addObject:CFBridgingRelease(CGFontCopyPostScriptName(cg))];
        CGFontRelease(cg);
        CGDataProviderRelease(p);
    }
    known = names;
    printf("fonts %s\n", [names componentsJoinedByString:@" "].UTF8String);
    CTFontRef mono = CTFontCreateWithName(CFSTR("FragmentMono-Regular"), 14, NULL);
    CTFontRef serif = CTFontCreateWithName(CFSTR("LiberationSerif"), 14, NULL);
    CTFontRef f = withList(mono, @[@"NotoSansHebrew-Regular", @"NotoSansArabic-Regular", @"NotoSansCJKsc-Regular"]);
    askAll("list", f, @[@"abc", @"שלום", @"سلام", @"你好", @"שלום ab", @"a你", @"你a", @"١٢٣", @"—", @"\u05e9ab", @"ひらがな",
                        @"한글", @"€", @"ż", @"\u2028", @"\t", @"e\u0301", @"ש\u05b8", @"#", @"1", @"😀", @"👍🏽", @"🇫🇷", @"❤\ufe0f",
                        @"1\ufe0f\u20e3"]);
    ask("part", f, @"ab שלום", NSMakeRange(3, 2));
    ask("part", f, @"ab שלום", NSMakeRange(0, 2));
    ask("nothing", f, @"abc", NSMakeRange(1, 0));
    askAll("mono first", withList(mono, @[@"DejaVuSansMono", @"NotoSans-Regular"]), @[@"\u0531", @"Ж", @"Ω", @"ᴀ", @"a"]);
    askAll("sans first", withList(mono, @[@"NotoSans-Regular", @"DejaVuSansMono"]), @[@"\u0531", @"Ж", @"Ω", @"ᴀ", @"a"]);
    askAll("missing first", withList(mono, @[@"NoSuchFontHere", @"NotoSansHebrew-Regular"]), @[@"ש"]);
    id sized = CFBridgingRelease(CTFontDescriptorCreateWithNameAndSize(CFSTR("NotoSansHebrew-Regular"), 30));
    askAll("sized", withAttributes(mono, 0, @{(id)kCTFontCascadeListAttribute : @[sized]}), @[@"ש"]);
    askAll("larger copy", CTFontCreateCopyWithAttributes(f, 20, NULL, NULL), @[@"ש", @"你"]);
    askAll("no list", serif, @[@"abc", @"Ω", @"\u2029"]);
    runs(f, @"ab שלום 你好 cd");
    runs(withList(mono, @[@"NotoSansHebrew-Regular", @"NotoSans-Regular"]), @"x\u0323y aż");
    runs(f, @"سلام، ab، 你好。");
    runs(f, @"a😀b");
    runs(f, @"1\ufe0f\u20e3 2");
}

static void
report(const char *label, CTFontRef f)
{
    NSArray *list = CFBridgingRelease(CTFontCopyAttribute(f, kCTFontCascadeListAttribute));
    CTFontDescriptorRef d = CTFontCopyFontDescriptor(f);
    NSDictionary *a = CFBridgingRelease(CTFontDescriptorCopyAttributes(d));
    printf("%s: %s %g, list %ld, descriptor %s size %s list %ld matrix %d\n", label, name(f).UTF8String, CTFontGetSize(f),
           list ? (long)list.count : -1, [a[(id)kCTFontNameAttribute] description].UTF8String,
           [a[(id)kCTFontSizeAttribute] description].UTF8String,
           a[(id)kCTFontCascadeListAttribute] ? (long)[a[(id)kCTFontCascadeListAttribute] count] : -1,
           a[(id)kCTFontMatrixAttribute] != nil);
    CFRelease(d);
}

static void
attributes(void)
{
    CTFontRef f = CTFontCreateWithName(CFSTR("LiberationSerif"), 14, NULL);
    NSArray *list = @[descriptor(@"NotoSansHebrew-Regular")];
    NSString *size = (id)kCTFontSizeAttribute, *cascade = (id)kCTFontCascadeListAttribute, *named = (id)kCTFontNameAttribute;
    report("font", f);
    report("size attribute", withAttributes(f, 0, @{size : @30}));
    report("size attribute and argument", withAttributes(f, 20, @{size : @30}));
    CTFontRef c = withAttributes(f, 0, @{cascade : list});
    report("list", c);
    report("list, copied", CTFontCreateCopyWithAttributes(c, 20, NULL, NULL));
    report("list, size attribute", withAttributes(c, 0, @{size : @30}));
    report("list, name attribute", withAttributes(c, 0, @{named : @"NotoSansHebrew-Regular"}));
    report("list, bold", CTFontCreateCopyWithSymbolicTraits(c, 0, NULL, kCTFontBoldTrait, kCTFontBoldTrait));
    report("list, family", CTFontCreateCopyWithFamily(c, 0, NULL, CFSTR("Noto Sans Hebrew")));
    report("empty list", withAttributes(c, 0, @{cascade : @[]}));
    CGAffineTransform twice = CGAffineTransformMakeScale(2, 2);
    report("matrix", CTFontCreateCopyWithAttributes(c, 0, &twice, NULL));
    CTFontDescriptorRef d = CTFontDescriptorCreateWithAttributes((__bridge CFDictionaryRef)@{named : @"LiberationSerif", cascade : list});
    report("from a descriptor", CTFontCreateWithFontDescriptor(d, 16, NULL));
    report("from a descriptor, no size", CTFontCreateWithFontDescriptor(d, 0, NULL));
    printf("equal %d, with a list %d, two lists %d\n", CFEqual(f, CTFontCreateCopyWithAttributes(f, 14, NULL, NULL)), CFEqual(f, c),
           CFEqual(c, withAttributes(f, 0, @{cascade : list})));
}

/* The average colours macOS gives thirds of the pictures (80 by 100 pixels), by font and way of drawing. */
static const uint8_t expected[5][4][3][3] = {
    {{{254, 248, 250}, {245, 230, 226}, {245, 241, 231}},
     {{254, 251, 252}, {246, 238, 235}, {244, 242, 236}},
     {{255, 255, 255}, {254, 251, 252}, {251, 238, 242}},
     {{253, 253, 255}, {243, 243, 255}, {244, 244, 255}}},
    {{{252, 250, 249}, {247, 241, 235}, {235, 219, 203}},
     {{252, 251, 250}, {248, 243, 237}, {236, 222, 207}},
     {{255, 255, 255}, {255, 255, 255}, {251, 250, 248}},
     {{241, 241, 255}, {225, 225, 255}, {192, 192, 255}}},
    {{{254, 249, 249}, {246, 229, 219}, {246, 241, 225}},
     {{254, 252, 252}, {251, 242, 237}, {250, 248, 240}},
     {{255, 255, 255}, {255, 252, 252}, {252, 238, 238}},
     {{255, 255, 255}, {255, 255, 255}, {255, 255, 255}}},
    {{{252, 250, 249}, {247, 241, 235}, {235, 220, 204}},
     {{253, 253, 252}, {251, 248, 245}, {245, 237, 229}},
     {{255, 255, 255}, {255, 255, 254}, {251, 250, 248}},
     {{255, 255, 255}, {255, 255, 255}, {255, 255, 255}}},
    {{{236, 236, 255}, {243, 243, 255}, {245, 245, 255}},
     {{246, 246, 255}, {249, 249, 255}, {250, 250, 255}},
     {{255, 255, 255}, {236, 236, 255}, {255, 255, 255}},
     {{236, 236, 255}, {243, 243, 255}, {245, 245, 255}}}
};

/* A picture's thirds: "as macOS" when within 3 levels of those, else the colours. */
static void
picture(CGContextRef c, const uint8_t (*wanted)[3])
{
    const uint8_t *p = CGBitmapContextGetData(c);
    size_t row = CGBitmapContextGetBytesPerRow(c);
    printf("   ");
    for (size_t x = 0; x < 3; x++) {
        double sum[3] = {0};
        for (size_t j = 0; j < 100; j++)
            for (size_t i = 0; i < 80; i++)
                for (int k = 0; k < 3; k++)
                    sum[k] += p[j * row + (x * 80 + i) * 4 + (size_t)k] / 8000.0;
        if (fabs(sum[0] - wanted[x][0]) <= 3 && fabs(sum[1] - wanted[x][1]) <= 3 && fabs(sum[2] - wanted[x][2]) <= 3)
            printf(" as macOS");
        else
            printf(" {%.0f, %.0f, %.0f},", sum[0], sum[1], sum[2]);
    }
    printf("\n");
}

static CGContextRef
context(CGFloat alpha) CF_RETURNS_RETAINED
{
    CGColorSpaceRef s = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef c = CGBitmapContextCreate(NULL, 240, 100, 8, 0, s, (CGBitmapInfo)kCGImageAlphaPremultipliedLast);
    CGColorSpaceRelease(s);
    CGContextSetRGBFillColor(c, 1, 1, 1, 1);
    CGContextFillRect(c, CGRectMake(0, 0, 240, 100));
    CGContextSetRGBFillColor(c, 0, 0, 1, 1);
    CGContextSetAlpha(c, alpha);
    return c;
}

static void
colour(void)
{
    int number = -1;
    for (NSString *file in @[@"colr.ttf", @"planetcolr.ttf", @"sbix.ttf", @"planetsbix.ttf", @"Roboto-Regular.ttf"]) {
        number++;
        CGFontRef cg = sampleFont(file);
        CTFontRef f = CTFontCreateWithGraphicsFont(cg, 60, NULL, NULL);
        printf("%s: traits %x, %ld glyphs, %.2f %.2f %.2f\n", file.UTF8String, CTFontGetSymbolicTraits(f), CTFontGetGlyphCount(f),
               CTFontGetAscent(f), CTFontGetDescent(f), CTFontGetLeading(f));
        CGGlyph glyphs[3] = {1, 2, 3};
        if ([file hasPrefix:@"Roboto"])
            CTFontGetGlyphsForCharacters(f, (const UniChar[]){'A', ' ', 'g'}, glyphs, 3);
        CGRect bounds[3], optical[3];
        CGSize advances[3];
        CTFontGetBoundingRectsForGlyphs(f, kCTFontOrientationHorizontal, glyphs, bounds, 3);
        CGRect all = CTFontGetOpticalBoundsForGlyphs(f, glyphs, optical, 3, 0);
        CTFontGetAdvancesForGlyphs(f, kCTFontOrientationHorizontal, glyphs, advances, 3);
        for (int i = 0; i < 3; i++) {
            CGPathRef path = CTFontCreatePathForGlyph(f, glyphs[i], NULL);
            printf("  glyph %d: advance %.2f bounds %.1f %.1f %.1f %.1f optical %.2f %.2f %.2f %.2f path %d\n", i, advances[i].width,
                   bounds[i].origin.x, bounds[i].origin.y, bounds[i].size.width, bounds[i].size.height, optical[i].origin.x,
                   optical[i].origin.y, optical[i].size.width, optical[i].size.height, path != NULL);
            CGPathRelease(path);
        }
        printf("  together %.2f %.2f %.2f %.2f\n", all.origin.x, all.origin.y, all.size.width, all.size.height);
        const CGPoint at[] = {{0, 30}, {60, 30}, {140, 30}};
        for (int kind = 0; kind < 4; kind++) {
            static const char *const kinds[] = {"CoreText", "at half alpha", "turned", "CoreGraphics (outlines)"};
            printf("  %s\n", kinds[kind]);
            CGContextRef c = context(kind == 1 ? 0.5 : 1);
            if (kind == 2) {
                CGContextTranslateCTM(c, 120, 0);
                CGContextRotateCTM(c, 0.5);
            }
            if (kind == 3) {
                CGContextSetFont(c, cg);
                CGContextSetFontSize(c, 60);
                CGContextShowGlyphsAtPositions(c, glyphs, at, 3);
            } else {
                CTFontDrawGlyphs(f, glyphs, at, kind == 2 ? 2 : 3, c);
            }
            picture(c, expected[number][kind]);
            CGContextRelease(c);
        }
        CFRelease(f);
        CGFontRelease(cg);
    }
}

@interface NSObject (CoreTextClasses)
- (instancetype)initWithShape:(NSUInteger)shape;
- (instancetype)initWithImage:(CGImageRef)image alignmentInset:(CGSize)inset;
- (instancetype)initWithImage:(CGImageRef)image alignmentInset:(CGSize)inset provenanceInfo:(NSDictionary *)info;
- (instancetype)initWithImage:(CGImageRef)image imageProperties:(NSDictionary *)properties;
- (CGSize)alignmentInset;
- (CGImageRef)cgImage;
- (NSDictionary *)provenance;
- (instancetype)initWithContentIdentifier:(NSString *)identifier shortDescription:(NSString *)description strikeImages:(NSArray *)strikes;
- (NSDictionary *)_attachmentProperties;
- (NSDictionary *)_imagePropertiesForImage:(CGImageRef)i withAlignmentInset:(CGSize)s provenanceInfo:(NSDictionary *)p;
- (NSString *)preferredFilenameForData;
- (NSArray *)strikes;
@end

static void
classes(void)
{
    for (NSString *n in @[@"CTEmojiImageAsset", @"CTEmojiImageStrike", @"CTGlyphStorageInterface", @"CTRunMetricsDelegate",
                          @"NSTextEncapsulation"]) {
        Class c = NSClassFromString(n);
        printf("%s: %s, copies %d, codes %d\n", n.UTF8String, NSStringFromClass([c superclass]).UTF8String,
               [c conformsToProtocol:@protocol(NSCopying)], [c conformsToProtocol:@protocol(NSSecureCoding)]);
    }

    id e = [[NSClassFromString(@"NSTextEncapsulation") alloc] initWithShape:3];
    NSArray *keys = @[@"scale", @"platterSize", @"shape", @"style", @"lineWeight", @"minimumWidth"];
    printf("encapsulation %s\n", [[e dictionaryWithValuesForKeys:keys] description].UTF8String);
    [e setValuesForKeysWithDictionary:@{@"scale" : @1, @"platterSize" : @2, @"style" : @4, @"lineWeight" : @1.5, @"minimumWidth" : @9}];
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:e requiringSecureCoding:YES error:NULL];
    id back = [NSKeyedUnarchiver unarchivedObjectOfClass:[e class] fromData:data error:NULL];
    printf("read back %s\n", [[back dictionaryWithValuesForKeys:keys] description].UTF8String);
    printf("copy %s, equal %d\n", [[[back copy] dictionaryWithValuesForKeys:keys] description].UTF8String, [[back copy] isEqual:back]);
    NSDictionary *archive = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
    for (id o in archive[@"$objects"])
        if ([o isKindOfClass:NSDictionary.class] && o[@"Shape"])
            printf("archive keys %s\n", [[[o allKeys] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
    printf("attribute %s\n", (*(NSString *__unsafe_unretained *)dlsym(RTLD_DEFAULT, "NSTextEncapsulationAttributeName")).UTF8String);

    CGContextRef c = context(1);
    CGImageRef image = CGBitmapContextCreateImage(c);
    NSDictionary *source = @{@"Credit" : @"someone", @"DigitalSourceType" : @"a type", @"Other" : @1};
    Class strike = NSClassFromString(@"CTEmojiImageStrike");
    NSArray *strikes = @[[[strike alloc] initWithImage:image alignmentInset:CGSizeMake(1.5, 2)],
                         [[strike alloc] initWithImage:image alignmentInset:CGSizeMake(1, 2) provenanceInfo:source],
                         [[strike alloc] initWithImage:image imageProperties:@{@"{IPTC}" : source, @"{TIFF}" : @{@"XPosition" : @3}}]];
    for (id s in strikes)
        printf("strike %g %g, image %d, %s\n", [s alignmentInset].width, [s alignmentInset].height, [s cgImage] == image,
               [[s provenance] description].UTF8String);
    id asset = [[NSClassFromString(@"CTEmojiImageAsset") alloc] initWithContentIdentifier:@"an-id" shortDescription:@"a face" strikeImages:strikes];
    printf("asset %s\n%s\n%s\n%s\n", [asset preferredFilenameForData].UTF8String, [asset _attachmentProperties].description.UTF8String,
           [asset _imagePropertiesForImage:image withAlignmentInset:CGSizeMake(1.5, 2) provenanceInfo:source].description.UTF8String,
           [asset _imagePropertiesForImage:image withAlignmentInset:CGSizeZero provenanceInfo:@{@"Credit" : @"x"}].description.UTF8String);
    printf("copy has the strikes %d\n", [[[asset copy] strikes] isEqual:strikes]);
    CGImageRelease(image);
    CGContextRelease(c);

    id delegate = [[NSClassFromString(@"CTRunMetricsDelegate") alloc] init];
    [delegate setValue:^{} forKey:@"clusterModificationHandler"];
    printf("handlers %d %d %d\n", [delegate valueForKey:@"beginClusterModificationHandler"] != nil,
           [delegate valueForKey:@"clusterModificationHandler"] != nil, [delegate valueForKey:@"endClusterModificationHandler"] != nil);
}

int
main(void)
{
    @autoreleasepool {
        Dl_info info;
        dladdr((void *)CTFontCreateForString, &info);
        printf("%s\n", info.dli_fname);
        fallback();
        attributes();
        colour();
        classes();
    }
    return 0;
}
