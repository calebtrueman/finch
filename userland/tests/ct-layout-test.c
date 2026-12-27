/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CoreText's layout against Apple's: justified lines, truncated lines, and
 * frames with justification, alignment, indents, line heights, spacing and
 * line break modes, in left-to-right and right-to-left text. Run it on Apple's
 * CoreText and on Finch's with the same open fonts and diff the output.
 *
 * Not printed, as they are known to differ: where runs are split between
 * scripts of one font, status bit 16, the carets of glyphs squeezed until they
 * overlap, and the carets and string ranges inside a truncated line's hole.
 */
#include <CoreText/CoreText.h>
#include <dlfcn.h>
#include <math.h>
#include <stdio.h>
#include <stdlib.h>

static CTFontRef
font(const char *file, double size)
{
    const char *dirs[] = {getenv("FINCH_TEST_FONTS"), "build/root/System/Library/Fonts",
                          "../../build/root/System/Library/Fonts", "/System/Library/Fonts"};
    for (unsigned i = 0; i < sizeof dirs / sizeof dirs[0]; i++) {
        if (!dirs[i])
            continue;
        char path[1024];
        snprintf(path, sizeof path, "%s/%s", dirs[i], file);
        CGDataProviderRef p = CGDataProviderCreateWithFilename(path);
        if (p) {
            CGFontRef cg = CGFontCreateWithDataProvider(p);
            CTFontRef f = CTFontCreateWithGraphicsFont(cg, size, NULL, NULL);
            CGFontRelease(cg);
            CGDataProviderRelease(p);
            return f;
        }
    }
    fprintf(stderr, "no test font %s\n", file);
    exit(1);
}

/* (no negative zero) */
static double
z(double v)
{
    return fabs(v) < 0.005 ? 0 : v;
}

static CFAttributedStringRef
text(const char *t, CTFontRef f, CFStringRef key, CFTypeRef value)
{
    CFStringRef s = CFStringCreateWithCString(NULL, t, kCFStringEncodingUTF8);
    CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(d, kCTFontAttributeName, f);
    if (key)
        CFDictionarySetValue(d, key, value);
    CFAttributedStringRef a = CFAttributedStringCreate(NULL, s, d);
    CFRelease(s);
    CFRelease(d);
    return a;
}

static void
line(const char *label, CTLineRef n, bool carets)
{
    if (!n) {
        printf("%s: NULL\n", label);
        return;
    }
    CGFloat ascent, descent, leading;
    double w = CTLineGetTypographicBounds(n, &ascent, &descent, &leading);
    printf("%s: w %.2f trailing %.2f glyphs %ld lines %.2f %.2f %.2f\n  ", label, z(w), z(CTLineGetTrailingWhitespaceWidth(n)),
           CTLineGetGlyphCount(n), ascent, descent, leading);
    CFArrayRef runs = CTLineGetGlyphRuns(n);
    bool overlap = false;
    for (CFIndex i = 0; i < CFArrayGetCount(runs); i++) {
        CTRunRef r = (CTRunRef)CFArrayGetValueAtIndex(runs, i);
        CFIndex count = CTRunGetGlyphCount(r);
        if (count > 256)
            count = 256;
        CGPoint p[256];
        CGSize a[256];
        CFIndex index[256];
        CTRunGetPositions(r, CFRangeMake(0, count), p);
        CTRunGetAdvances(r, CFRangeMake(0, count), a);
        CTRunGetStringIndices(r, CFRangeMake(0, count), index);
        for (CFIndex k = 0; k < count; k++) {
            printf(" %ld@%.2f/%.2f", index[k], z(p[k].x), z(a[k].width));
            overlap = overlap || a[k].width < -0.005;
        }
    }
    printf("\n");
    if (carets && !overlap) {
        CFRange range = CTLineGetStringRange(n);
        printf("  range %ld+%ld carets", range.location, range.length);
        for (CFIndex i = range.location; i <= range.location + range.length; i++)
            printf(" %.2f", z(CTLineGetOffsetForStringIndex(n, i, NULL)));
        printf("\n");
    }
}

static void
justified(const char *name, CFAttributedStringRef s, bool carets)
{
    static const double add[] = {0, 1, 10, 40, 100, -1, -6};
    CTLineRef n = CTLineCreateWithAttributedString(s);
    double w = CTLineGetTypographicBounds(n, NULL, NULL, NULL) - CTLineGetTrailingWhitespaceWidth(n);
    for (unsigned i = 0; i < sizeof add / sizeof add[0]; i++) {
        char label[200];
        snprintf(label, sizeof label, "%s %+g", name, add[i]);
        CTLineRef j = CTLineCreateJustifiedLine(n, 1, w + add[i]);
        line(label, j, carets);
        if (j)
            CFRelease(j);
    }
    CFRelease(n);
    CFRelease(s);
}

static void
justified_lines(void)
{
    CTFontRef serif = font("LiberationSerif-Regular.ttf", 12), big = font("LiberationSerif-Regular.ttf", 24);
    static const char *const latin[] = {
        "one two three", "AVAST To We", "word", "  lead two", "trail two  ", "tab\tx y", "a-b c\u2014d e", "x\u00a0y z",
        "one  two", "one two\n", "a, b; c-d (e) 12", "12 34",
    };
    for (unsigned i = 0; i < sizeof latin / sizeof latin[0]; i++)
        justified(latin[i], text(latin[i], serif, NULL, NULL), true);

    CFMutableAttributedStringRef mixed = CFAttributedStringCreateMutable(NULL, 0);
    CFAttributedStringReplaceAttributedString(mixed, CFRangeMake(0, 0), text("ab cd ", serif, NULL, NULL));
    CFAttributedStringReplaceAttributedString(mixed, CFRangeMake(6, 0), text("ef gh", big, NULL, NULL));
    justified("two sizes", mixed, true);
    double kern = 3;
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberDoubleType, &kern);
    justified("kerned", text("ab cd", serif, kCTKernAttributeName, number), true);
    justified("arabic", text("سلام عليكم", font("NotoSansArabic-Regular.ttf", 20), NULL, NULL), false);
    justified("arabic word", text("سلام", font("NotoSansArabic-Regular.ttf", 20), NULL, NULL), false);
    justified("hebrew", text("שלום עולם", font("NotoSansHebrew-Regular.ttf", 20), NULL, NULL), false);
    CTFontRef han = font("NotoSansCJKsc-Regular.otf", 20);
    justified("han", text("你好，世界。日本", han, NULL, NULL), false);
    justified("han with a space", text("你好 世界", han, NULL, NULL), false);
    justified("han and latin", text("a你b好c", han, NULL, NULL), false);
    justified("spaces of other widths", text("a\u2002b c\u2009d", font("NotoSans-Regular.ttf", 12), NULL, NULL), false);

    CTLineRef n = CTLineCreateWithAttributedString(text("one two three", serif, NULL, NULL));
    static const double factors[] = {1, 0.5, 0, 2, -1}, widths[] = {0, -1, 100000};
    double w = CTLineGetTypographicBounds(n, NULL, NULL, NULL);
    for (unsigned i = 0; i < 5; i++) {
        char label[40];
        snprintf(label, sizeof label, "factor %g", factors[i]);
        line(label, CTLineCreateJustifiedLine(n, factors[i], w + 30), true);
    }
    for (unsigned i = 0; i < 3; i++) {
        char label[40];
        snprintf(label, sizeof label, "width %g", widths[i]);
        line(label, CTLineCreateJustifiedLine(n, 1, widths[i]), true);
    }
}

static void
truncated_lines(void)
{
    CTFontRef serif = font("LiberationSerif-Regular.ttf", 12), hebrew = font("NotoSansHebrew-Regular.ttf", 12);
    static const char *const strings[] = {"The quick brown fox jumps", "The quick", "short  words here now", "tail space   ", "שלום עולם זה טקסט"};
    static const double widths[] = {600, 75, 70, 60, 30, 12, 5, 0};
    static const char *const kinds[] = {"start", "end", "middle"};
    CTLineRef dots = CTLineCreateWithAttributedString(text("\u2026", serif, NULL, NULL));
    CTLineRef brackets = CTLineCreateWithAttributedString(text("[..]", serif, NULL, NULL));
    for (int t = 0; t < 5; t++) {
        CTLineRef n = CTLineCreateWithAttributedString(text(strings[t], t == 4 ? hebrew : serif, NULL, NULL));
        for (int w = 0; w < 8; w++)
            for (int kind = 0; kind < (t == 4 ? 2 : 3); kind++) {
                char label[80];
                snprintf(label, sizeof label, "text %d in %g, %s", t, widths[w], kinds[kind]);
                line(label, CTLineCreateTruncatedLine(n, widths[w], (CTLineTruncationType)kind, dots), false);
                if (t == 0 && w == 2)
                    line("  with brackets", CTLineCreateTruncatedLine(n, widths[w], (CTLineTruncationType)kind, brackets), false);
                if (t == 0 && w == 3)
                    line("  with nothing", CTLineCreateTruncatedLine(n, widths[w], (CTLineTruncationType)kind, NULL), false);
            }
    }
}

struct style {
    CTTextAlignment alignment;
    CGFloat first, head, tail;
    CTLineBreakMode mode;
    CGFloat multiple, minimum, maximum, adjustment, after, before;
    CTWritingDirection direction;
};

static CTParagraphStyleRef
paragraph(struct style s)
{
    CTParagraphStyleSetting settings[] = {
        {kCTParagraphStyleSpecifierAlignment, sizeof s.alignment, &s.alignment},
        {kCTParagraphStyleSpecifierFirstLineHeadIndent, sizeof(CGFloat), &s.first},
        {kCTParagraphStyleSpecifierHeadIndent, sizeof(CGFloat), &s.head},
        {kCTParagraphStyleSpecifierTailIndent, sizeof(CGFloat), &s.tail},
        {kCTParagraphStyleSpecifierLineBreakMode, sizeof s.mode, &s.mode},
        {kCTParagraphStyleSpecifierLineHeightMultiple, sizeof(CGFloat), &s.multiple},
        {kCTParagraphStyleSpecifierMinimumLineHeight, sizeof(CGFloat), &s.minimum},
        {kCTParagraphStyleSpecifierMaximumLineHeight, sizeof(CGFloat), &s.maximum},
        {kCTParagraphStyleSpecifierLineSpacingAdjustment, sizeof(CGFloat), &s.adjustment},
        {kCTParagraphStyleSpecifierParagraphSpacing, sizeof(CGFloat), &s.after},
        {kCTParagraphStyleSpecifierParagraphSpacingBefore, sizeof(CGFloat), &s.before},
        {kCTParagraphStyleSpecifierBaseWritingDirection, sizeof s.direction, &s.direction},
    };
    return CTParagraphStyleCreate(settings, sizeof settings / sizeof settings[0]);
}

static void
frame(const char *label, const char *t, CTFontRef f, CTParagraphStyleRef style, double width)
{
    CTFramesetterRef setter = CTFramesetterCreateWithAttributedString(text(t, f, kCTParagraphStyleAttributeName, style));
    CGPathRef path = CGPathCreateWithRect(CGRectMake(0, 0, width, 400), NULL);
    CTFrameRef frame = CTFramesetterCreateFrame(setter, CFRangeMake(0, 0), path, NULL);
    CFArrayRef lines = CTFrameGetLines(frame);
    CFIndex count = CFArrayGetCount(lines);
    CGPoint origins[64];
    if (count > 64)
        count = 64;
    CTFrameGetLineOrigins(frame, CFRangeMake(0, count), origins);
    CFRange fit;
    CGSize size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRangeMake(0, 0), NULL, CGSizeMake(width, CGFLOAT_MAX), &fit);
    printf("%s: %ld lines, %.1f by %.1f, fits %ld\n", label, count, z(size.width), size.height, fit.length);
    for (CFIndex i = 0; i < count; i++) {
        CTLineRef n = (CTLineRef)CFArrayGetValueAtIndex(lines, i);
        CFRange r = CTLineGetStringRange(n);
        printf("  %.1f,%.1f %ld+%ld w %.1f trailing %.1f:", z(origins[i].x), origins[i].y, r.location, r.length,
               CTLineGetTypographicBounds(n, NULL, NULL, NULL), z(CTLineGetTrailingWhitespaceWidth(n)));
        CFArrayRef runs = CTLineGetGlyphRuns(n);
        for (CFIndex k = 0, shown = 0; k < CFArrayGetCount(runs); k++) {
            CTRunRef run = (CTRunRef)CFArrayGetValueAtIndex(runs, k);
            for (CFIndex g = 0; g < CTRunGetGlyphCount(run) && shown < 12; g++, shown++) {
                CGPoint p;
                CTRunGetPositions(run, CFRangeMake(g, 1), &p);
                printf(" %.1f", z(p.x));
            }
        }
        printf("\n");
    }
    CFRelease(frame);
    CFRelease(path);
    CFRelease(setter);
}

static void
frames(void)
{
    CTFontRef serif = font("LiberationSerif-Regular.ttf", 12), hebrew = font("NotoSansHebrew-Regular.ttf", 12),
              arabic = font("NotoSansArabic-Regular.ttf", 12);
    const char *english = "The quick brown fox jumps over the lazy dog, and then a second time.\nSecond paragraph with a "
                          "line\u2028separator, and averyveryverylongwordthatcannotfit here at all.";
    const char *shorter = "The quick brown fox\u2028jumps.\nSecond paragraph";
    const char *hebrew_text = "שלום עולם זה טקסט ארוך מאוד בעברית כדי לבדוק";
    const CTTextAlignment J = kCTTextAlignmentJustified, N = kCTTextAlignmentNatural;
    const CTWritingDirection any = kCTWritingDirectionNatural, rtl = kCTWritingDirectionRightToLeft;
    static const struct {
        const char *label;
        struct style s;
    } styles[] = {
        {"justified", {kCTTextAlignmentJustified, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, -1}},
        {"justified, indents", {kCTTextAlignmentJustified, 10, 5, -5, 0, 0, 0, 0, 0, 0, 0, -1}},
        {"justified, by character", {kCTTextAlignmentJustified, 0, 0, 0, kCTLineBreakByCharWrapping, 0, 0, 0, 0, 0, 0, -1}},
        {"justified, clipped", {kCTTextAlignmentJustified, 0, 0, 0, kCTLineBreakByClipping, 0, 0, 0, 0, 0, 0, -1}},
        {"justified, tail cut", {kCTTextAlignmentJustified, 0, 0, 0, kCTLineBreakByTruncatingTail, 0, 0, 0, 0, 0, 0, -1}},
        {"tail cut", {kCTTextAlignmentNatural, 0, 0, 0, kCTLineBreakByTruncatingTail, 0, 0, 0, 0, 0, 0, -1}},
        {"head cut", {kCTTextAlignmentNatural, 0, 0, 0, kCTLineBreakByTruncatingHead, 0, 0, 0, 0, 0, 0, -1}},
        {"height 1.5", {kCTTextAlignmentJustified, 0, 0, 0, 0, 1.5, 0, 0, 0, 0, 0, -1}},
        {"at least 20", {kCTTextAlignmentJustified, 0, 0, 0, 0, 0, 20, 0, 0, 0, 0, -1}},
        {"at least 17.5", {kCTTextAlignmentNatural, 0, 0, 0, 0, 0, 17.5, 0, 0, 0, 0, -1}},
        {"at most 10", {kCTTextAlignmentJustified, 0, 0, 0, 0, 0, 0, 10, 0, 0, 0, -1}},
        {"1.5, at least 30", {kCTTextAlignmentNatural, 0, 0, 0, 0, 1.5, 30, 0, 0, 0, 0, -1}},
        {"2, at most 20", {kCTTextAlignmentNatural, 0, 0, 0, 0, 2, 0, 20, 0, 0, 0, -1}},
        {"spacing", {kCTTextAlignmentJustified, 0, 0, 0, 0, 0, 0, 0, 3, 7, 4, -1}},
        {"negative spacing", {kCTTextAlignmentNatural, 0, 0, 0, 0, 0, 0, 0, -3, -2.3, -1.4, -1}},
        {"fractions of spacing", {kCTTextAlignmentNatural, 0, 0, 0, 0, 0, 0, 0, 2.4, 2.3, 1.4, -1}},
    };
    for (unsigned i = 0; i < sizeof styles / sizeof styles[0]; i++) {
        frame(styles[i].label, english, serif, paragraph(styles[i].s), 120);
        frame("  shorter", shorter, serif, paragraph(styles[i].s), 120);
    }
    frame("hebrew", hebrew_text, hebrew, paragraph((struct style){N, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, any}), 120);
    frame("hebrew justified", hebrew_text, hebrew, paragraph((struct style){J, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, any}), 120);
    frame("hebrew left to right", hebrew_text, hebrew,
          paragraph((struct style){N, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, kCTWritingDirectionLeftToRight}), 120);
    frame("arabic justified", "سلام عليكم بسم الله الرحمن الرحيم قال رسول الله محمد", arabic,
          paragraph((struct style){J, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, any}), 121);
    frame("one word a line", "incomprehensibilities unbelievable words", serif,
          paragraph((struct style){J, 0, 0, 0, 0, 0, 0, 0, 0, 0, 0, any}), 60);
    static const CGFloat tails[] = {0, -7, 90};
    for (int a = kCTTextAlignmentLeft; a <= kCTTextAlignmentNatural; a++)
        for (int k = 0; k < 3; k++) {
            char label[60];
            snprintf(label, sizeof label, "alignment %d, tail %g", a, tails[k]);
            struct style s = {(CTTextAlignment)a, 10, 5, tails[k], 0, 0, 0, 0, 0, 0, 0, any};
            frame(label, "Hello there my world of text", serif, paragraph(s), 120);
            frame("  hebrew", "שלום עולם זה טקסט ארוך", hebrew, paragraph(s), 120);
            s.direction = rtl;
            frame("  right to left", "Hello there my world of text", serif, paragraph(s), 120);
        }

    /* the four settings for the space between lines, alone and together (-1: not set) */
    static const CTParagraphStyleSpecifier specifiers[] = {
        kCTParagraphStyleSpecifierMinimumLineSpacing, kCTParagraphStyleSpecifierLineSpacing,
        kCTParagraphStyleSpecifierMaximumLineSpacing, kCTParagraphStyleSpecifierLineSpacingAdjustment};
    static const CGFloat spacings[][4] = {{5, 0, -1, 0}, {0, 3, -1, 0}, {5, 3, -1, 0}, {5, 0, -1, 3}, {5, 0, -1, 7}, {0, 3, -1, 4},
                                          {0, 0, 3, 4}, {5, 0, 7, 0}, {5, 0, 3, 0}, {0, 3, 2, 0}, {5, 4, 3, 2}, {-1, -1, 2, 0}};
    for (unsigned i = 0; i < sizeof spacings / sizeof spacings[0]; i++) {
        CTParagraphStyleSetting settings[4];
        size_t n = 0;
        for (int k = 0; k < 4; k++)
            if (spacings[i][k] >= 0)
                settings[n++] = (CTParagraphStyleSetting){specifiers[k], sizeof(CGFloat), &spacings[i][k]};
        char label[90];
        snprintf(label, sizeof label, "line spacing at least %g, %g, at most %g, plus %g", spacings[i][0], spacings[i][1],
                 spacings[i][2], spacings[i][3]);
        frame(label, shorter, serif, CTParagraphStyleCreate(settings, n), 120);
    }
}

int
main(void)
{
    Dl_info info;
    dladdr((void *)CTLineCreateJustifiedLine, &info);
    printf("%s\n", info.dli_fname);
    justified_lines();
    truncated_lines();
    frames();
    return 0;
}
