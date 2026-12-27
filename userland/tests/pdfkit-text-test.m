/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * PDFKit's text: what is read from pages written by hand with every text operator, encodings, CID fonts and
 * forms; in what order and lines; where it is; and selections by points, rectangles, ranges, words and lines,
 * over pages, extended and added, and finding. Runs on Apple's PDFKit and on Finch's; the output is compared.
 *
 * Left out, as Apple's is not worth following: character indices after the first line (Apple's don't count
 * line breaks, so they don't fit its own string), and searching backwards (Apple's never ends).
 */
#import <AppKit/AppKit.h>
#import <PDFKit/PDFKit.h>
#include <dlfcn.h>
#include <stdio.h>

#define P(...) printf("%s\n", [[NSString stringWithFormat:__VA_ARGS__] UTF8String])

static NSString *Stream(NSString *extra, NSString *body) { return [NSString stringWithFormat:@"<<%@/Length %lu>>stream\n%@\nendstream", extra, body.length, body]; }

static PDFDocument *Document(NSArray<NSString *> *pages)
{
    NSMutableArray *objects = [@[
        @"<</Type/Catalog/Pages 2 0 R>>", @"",
        @"<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/WinAnsiEncoding>>",
        @"<</Type/Font/Subtype/Type1/BaseFont/Times-Italic/Encoding/WinAnsiEncoding>>",
        @"<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding<</BaseEncoding/WinAnsiEncoding/Differences[1/eacute/fi 5/Euro/quotedblleft]>>>>",
        @"<</Type/Font/Subtype/Type1/BaseFont/Helvetica/Encoding/MacRomanEncoding>>",
        @"<</Type/Font/Subtype/Type1/BaseFont/Helvetica>>",
        @"<</Type/Font/Subtype/Type0/BaseFont/Helvetica/Encoding/Identity-H/DescendantFonts[9 0 R]/ToUnicode 10 0 R>>",
        (@"<</Type/Font/Subtype/CIDFontType2/BaseFont/Helvetica/CIDSystemInfo<</Registry(Adobe)/Ordering(Identity)/Supplement 0>>/DW 600/W[1[700 800]3 4 500]"
         "/FontDescriptor<</Type/FontDescriptor/FontName/Helvetica/Flags 32/Ascent 800/Descent -200/FontBBox[0 -200 1000 800]>>>>"),
        Stream(@"", @"/CIDInit/ProcSet findresource begin begincmap 1 begincodespacerange <0000><ffff> endcodespacerange 1 beginbfchar <0001><0058> endbfchar "
                     "1 beginbfrange <0002><0003><0061> endbfrange 1 beginbfrange <0010><002a><05d0> endbfrange 1 beginbfrange <0004><0004>[<00660066>] endbfrange endcmap"),
        @"<</Type/Font/Subtype/Type1/BaseFont/Courier-Bold/Encoding/WinAnsiEncoding>>",
        Stream(@"/Type/XObject/Subtype/Form/BBox[0 0 200 200]/Matrix[1 0 0 1 7 8]/Resources<</Font<</G 3 0 R>>>>", @"BT /G 10 Tf 5 5 Td (in a form) Tj ET"),
        (@"<</Type/Font/Subtype/TrueType/BaseFont/Helvetica/FirstChar 65/LastChar 67/Widths[1000 500 250]/Encoding/WinAnsiEncoding"
         "/FontDescriptor<</Type/FontDescriptor/FontName/Helvetica/Flags 32/MissingWidth 400/Ascent 900/Descent -300/FontBBox[0 -200 1000 800]>>>>"),
    ] mutableCopy];
    NSMutableString *kids = [NSMutableString string];
    for (NSString *page in pages) {
        [kids appendFormat:@"%lu 0 R ", objects.count + 1];
        [objects addObject:[NSString stringWithFormat:@"<</Type/Page/Parent 2 0 R/MediaBox[0 0 300 300]/Contents %lu 0 R/Resources<</Font<</F 3 0 R/T 4 0 R/E 5 0 R/M 6 0 R"
                                                       "/S 7 0 R/U 8 0 R/C 11 0 R/W 13 0 R>>/ExtGState<</G<</Font[4 0 R 10]>>>>/XObject<</X 12 0 R>>>>>>", objects.count + 2]];
        [objects addObject:Stream(@"", page)];
    }
    objects[1] = [NSString stringWithFormat:@"<</Type/Pages/Count %lu/Kids[%@]>>", pages.count, kids];
    NSMutableString *file = [@"%PDF-1.7\n" mutableCopy], *table = [NSMutableString string];
    for (NSUInteger i = 0; i < objects.count; i++) {
        [table appendFormat:@"%010lu 00000 n \n", file.length];
        [file appendFormat:@"%lu 0 obj\n%@\nendobj\n", i + 1, objects[i]];
    }
    NSUInteger start = file.length;
    [file appendFormat:@"xref\n0 %lu\n0000000000 65535 f \n%@trailer<</Size %lu/Root 1 0 R>>\nstartxref\n%lu\n%%%%EOF\n", objects.count + 1, table, objects.count + 1, start];
    return [[PDFDocument alloc] initWithData:[file dataUsingEncoding:NSISOLatin1StringEncoding]];
}

static NSString *Flat(NSString *s) { return s ? [NSString stringWithFormat:@"'%@'", [s stringByReplacingOccurrencesOfString:@"\n" withString:@"|"]] : @"nil"; }

/* An empty selection may or may not name the page it is empty on. */
static NSString *Show(PDFSelection *s)
{
    if (!s.string.length) return s ? @"empty" : @"none";
    NSMutableString *m = [NSMutableString string];
    NSString *text = s.string;
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet];
    [m appendString:Flat(text)];
    for (PDFPage *page in s.pages) {
        CGRect r = [s boundsForPage:page];
        if (CGRectIsNull(r)) continue;
        [m appendFormat:@" p%lu", [page.document indexForPage:page]];
        for (NSUInteger i = 0; i < [s numberOfTextRangesOnPage:page]; i++) [m appendString:NSStringFromRange([s rangeAtIndex:i onPage:page])];
        [m appendFormat:@" %.0f,%.0f %.0fx%.0f", r.origin.x + .03, r.origin.y, r.size.width, r.size.height];
    }
    return m;
}

static void Read(void)
{
    NSArray *pages = @[
        @"BT /F 20 Tf 20 220 Td (One two, three-four) Tj 0 -30 Td (it's a test. Five) Tj 0 -30 Td (last line) Tj ET",
        (@"q 1 0 0 1 10 10 cm BT /F 12 Tf 14 TL 1 0 0 1 20 250 Tm (leading) Tj T* (next star) Tj (quote) ' 2 1 (double) \" 0 Tc 0 Tw T* [(ker) -30 (ned) -300 (wide) 20 (tight)] TJ "
         "150 Tz T* (stretched) Tj 100 Tz 5 Ts (up) Tj 0 Ts ET Q BT /T 14 Tf 20 60 TD (Times italic) Tj 0 -16 TD (then) Tj T* (more) Tj ET"),
        @"BT /E 12 Tf 20 250 Td (A\\001\\002 \\005\\006q\\224) Tj /M 12 Tf 0 -20 Td (caf\\216 \\322x\\323) Tj /S 12 Tf 0 -20 Td (it's `\\256\\257) Tj ET q 1 0 0 1 100 100 cm /X Do Q q 1 0 0 1 90 40 cm /X Do Q",
        (@"BT /U 12 Tf 20 250 Td <0001000200030004> Tj /C 10 Tf 0 -30 Td (Courier) Tj /W 10 Tf 0 -30 Td (ABCA) Tj ET q 0 1 -1 0 200 100 cm BT /F 12 Tf (turned up) Tj ET Q "
         "BT /F 12 Tf 20 50 Td (a  b   c ) Tj 0 -15 Td ( d) Tj 100 0 Td (far) Tj ET"),
        @"BT /F 12 Tf 20 100 Td (second) Tj 0 40 Td (first) Tj ET",
        @"BT /F 12 Tf 20 200 Td (left) Tj 0 -15 Td (left2) Tj ET BT /F 12 Tf 200 200 Td (right) Tj 0 -15 Td (right2) Tj ET",
        @"BT /F 12 Tf 20 200 Td (left) Tj 180 0 Td (right) Tj -180 -15 Td (left2) Tj 180 0 Td (right2) Tj ET",
        @"BT /F 20 Tf 20 200 Td (base) Tj /F 10 Tf 8 Ts (sup) Tj 0 Ts /F 20 Tf ( next) Tj ET BT /F 30 Tf 20 100 Td (big) Tj /F 10 Tf ( small) Tj ET",
        @"q 2 0 0 2 0 0 cm BT /F 10 Tf 10 100 Td (doubled) Tj ET Q q .5 0 0 .5 10 10 cm BT 20 0 0 20 0 0 Tm /F 1 Tf (by the matrix) Tj ET Q",
        @"q BT /F 10 Tf 20 200 Td (F) Tj ET q BT /T 10 Tf 40 0 Td ET Q BT 20 100 Td (kept) Tj ET Q BT /G gs 20 50 Td (state) Tj ET",
        (@"BT /U 12 Tf 20 200 Td <0012001100100015001400130012> Tj 0 -30.2 Td <00120011> Tj /F 12 Tf ( ) Tj /U 12 Tf <00130016> Tj "
         "0 -30 Td <00120011> Tj /F 12 Tf ( and ab ) Tj /U 12 Tf <0014001300160017001800190020> Tj ET"),
        @"0 0 100 50 re f",
    ];
    PDFDocument *d = Document(pages);
    for (NSUInteger i = 0; i < d.pageCount; i++) {
        PDFPage *page = [d pageAtIndex:i];
        P(@"page %lu %@", i, Flat(page.string));
        for (PDFSelection *line in [page selectionForRange:NSMakeRange(0, page.string.length)].selectionsByLine) {
            CGRect r = [line boundsForPage:page];
            P(@"  %.0f,%.0f %.0fx%.0f %@", r.origin.x + .03, r.origin.y, r.size.width, r.size.height, Flat([line.string stringByTrimmingCharactersInSet:NSCharacterSet.newlineCharacterSet]));
        }
    }
    P(@"new page %@ %@ %lu", [PDFPage new].string, [PDFPage new].attributedString, [PDFPage new].numberOfCharacters);
    for (int gap = 0; gap < 36; gap++) {
        d = Document(@[ [NSString stringWithFormat:@"BT /%c 20 Tf 20 200 Td [(ab) %d (cd)] TJ ET", "FTC"[gap / 12], -(gap % 12) * 30] ]);
        printf("gap %c %d %s\n", "FTC"[gap / 12], gap % 12 * 30, [d pageAtIndex:0].string.UTF8String);
    }
}

static void Attributes(void)
{
    PDFPage *page = [Document(@[ @"BT 1 0 0 rg /F 12 Tf 20 200 Td (red) Tj 0 g /T 18 Tf ( slanted) Tj 0 -30 Td 0 0 1 rg /C 9 Tf (bold) Tj ET" ]) pageAtIndex:0];
    [page.attributedString enumerateAttributesInRange:NSMakeRange(0, page.attributedString.length) options:0 usingBlock:^(NSDictionary *a, NSRange range, BOOL *stop) {
        NSFont *font = a[NSFontAttributeName];
        NSColor *color = [a[NSForegroundColorAttributeName] ?: a[@"NSColor"] colorUsingColorSpace:NSColorSpace.sRGBColorSpace];
        P(@"%@ size %.1f%s%s red %d blue %d", Flat([page.string substringWithRange:range]), font.pointSize, font.fontDescriptor.symbolicTraits & NSFontDescriptorTraitItalic ? " italic" : "",
          font.fontDescriptor.symbolicTraits & NSFontDescriptorTraitBold ? " bold" : "", color.redComponent > 0.5, color.blueComponent > 0.5);
        (void)stop;
    }];
}

static void Select(void)
{
    NSString *text = @"BT /F 20 Tf 20 220 Td (One two, three-four) Tj 0 -30 Td (it's a test. Five) Tj 0 -30 Td (last line) Tj ET";
    PDFDocument *d = Document(@[ text, text, text ]);
    PDFPage *p = [d pageAtIndex:0], *q = [d pageAtIndex:1];
    static const int at[][2] = { { 25, 225 }, { 5, 225 }, { 33, 225 }, { 62, 225 }, { 95, 225 }, { 142, 225 }, { 250, 225 }, { 100, 210 }, { 100, 195 }, { 40, 195 },
                                 { 25, 195 }, { 25, 160 }, { 25, 20 }, { 25, 290 }, { 85, 165 }, { 57, 225 } };
    for (int i = 0; i < 16; i++) {
        NSPoint a = NSMakePoint(at[i][0], at[i][1]);
        P(@"at %d,%d word %@ line %@", at[i][0], at[i][1], Show([p selectionForWordAtPoint:a]), Show([p selectionForLineAtPoint:a]));
        if (a.y == 225) P(@"  index %ld", (long)[p characterIndexAtPoint:a]);
        for (int j = i + 1; j < 16; j += 3) {
            NSPoint b = NSMakePoint(at[j][0], at[j][1]);
            P(@"  to %d,%d %@", at[j][0], at[j][1], Show([p selectionFromPoint:a toPoint:b]));
            P(@"  pages %@", Show([d selectionFromPage:p atPoint:a toPage:q atPoint:b]));
            P(@"  rect %@", Show([p selectionForRect:NSMakeRect(MIN(a.x, b.x) + .3, MIN(a.y, b.y), fabs(a.x - b.x), fabs(a.y - b.y))]));
        }
    }
    P(@"off %ld", (long)[p characterIndexAtPoint:NSMakePoint(5, 225)]);
    for (int x = 10; x < 260; x += 40) {
        NSMutableString *m = [NSMutableString string];
        for (int y = 290; y > 0; y -= 15) {
            PDFSelection *s = [d selectionFromPage:p atPoint:NSMakePoint(0, 290) toPage:q atPoint:NSMakePoint(x, y)];
            [m appendFormat:@" %lu", [s numberOfTextRangesOnPage:q] ? NSMaxRange([s rangeAtIndex:0 onPage:q]) : 0];
        }
        P(@"carets %d%@", x, m);
    }
    for (int g = 0; g < 3; g++) {
        P(@"by %d %@", g, Show([d selectionFromPage:p atPoint:NSMakePoint(65, 225) toPage:p atPoint:NSMakePoint(80, 195) withGranularity:g]));
        P(@"  backwards %@", Show([d selectionFromPage:q atPoint:NSMakePoint(65, 225) toPage:p atPoint:NSMakePoint(80, 195) withGranularity:g]));
    }
    P(@"characters %@", Show([d selectionFromPage:p atCharacterIndex:4 toPage:p atCharacterIndex:6]));
    P(@"all %@", Show(d.selectionForEntireDocument));
    P(@"ranges %@ %@ %@", Show([p selectionForRange:NSMakeRange(3, 0)]), Show([p selectionForRange:NSMakeRange(40, 50)]), Show([p selectionForRange:NSMakeRange(4, 20)]));
    for (PDFSelection *line in [p selectionForRange:NSMakeRange(4, 38)].selectionsByLine) P(@"line %@", Show(line));
    PDFSelection *s = [p selectionForRange:NSMakeRange(4, 3)];
    P(@"range %@ %@", NSStringFromRange([s rangeAtIndex:0 onPage:p]), [s rangeAtIndex:1 onPage:p].location == NSNotFound ? @"none" : @"some");
#define RANGE(what) do { (void)s.string; NSMutableString *m = [NSMutableString string]; for (PDFPage *page in s.pages) for (NSUInteger i = 0; i < [s numberOfTextRangesOnPage:page]; i++) \
        [m appendFormat:@" p%lu%@", [d indexForPage:page], NSStringFromRange([s rangeAtIndex:i onPage:page])]; P(@"%s%@", what, m); } while (0)
    s = [p selectionForRange:NSMakeRange(4, 3)];       /* Apple's keeps the ranges it was first asked for */
    [s extendSelectionAtEnd:3];
    [s addSelection:[p selectionForRange:NSMakeRange(9, 5)]];
    [s addSelection:[p selectionForRange:NSMakeRange(9, 5)]];
    [s addSelection:[q selectionForRange:NSMakeRange(1, 2)]];
    PDFSelection *copy = [s copy];
    [s addSelections:@[ [q selectionForRange:NSMakeRange(2, 9)] ]]; RANGE("add more");
    s = copy; RANGE("copy");
    for (NSString *query in @[ @"four\nit", @"four it", @"FIVE", @"zzz", @"t" ]) for (int options = 0; options < 2; options++) {
        NSMutableString *m = [NSMutableString string];
        for (PDFSelection *r in [d findString:query withOptions:options]) [m appendFormat:@" p%lu:%@@%lu", [d indexForPage:r.pages[0]], Flat(r.string), [r rangeAtIndex:0 onPage:r.pages[0]].location];
        P(@"find %@ %d%@", Flat(query), options, m);
    }
    s = nil;
    for (int i = 0; i < 4; i++) { s = [d findString:@"last" fromSelection:s withOptions:0]; P(@"next %@", Show(s)); }
}

int main(void)
{
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge const void *)[PDFDocument class], &info);
        fprintf(stderr, "PDFKit from %s\n", info.dli_fname);
        Read(); Attributes(); Select();
    }
    return 0;
}
