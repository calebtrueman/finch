/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * How tall lines of text are, in both of TextKit's layout managers and in string drawing: the room Helvetica,
 * Times and Courier get, leading, line and paragraph spacing, least and greatest heights, the empty last line,
 * the heights of the system's fonts, and the bounds of a line's ink. Runs on Apple's frameworks and on Finch's; the output is compared.
 */
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#include <dlfcn.h>
#include <stdio.h>

#define P(...) printf("%s\n", [[NSString stringWithFormat:__VA_ARGS__] UTF8String])

/* A font with leading that Finch ships: installed on Finch, next to the test's build on a Mac. */
static NSFont *Shipped(CGFloat size)
{
    NSString *here = NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
    for (NSString *path in @[@"/System/Library/Fonts/XCharter-Roman.otf", [here stringByAppendingPathComponent:@"root/System/Library/Fonts/XCharter-Roman.otf"]]) {
        if (![NSFileManager.defaultManager fileExistsAtPath:path]) continue;
        NSArray *found = CFBridgingRelease(CTFontManagerCreateFontDescriptorsFromURL((__bridge CFURLRef)[NSURL fileURLWithPath:path]));
        if (found.count) return [NSFont fontWithDescriptor:found[0] size:size];
    }
    return nil;
}

/* The system's fonts: each design, light to black, by the ways programs ask for them. */
static NSFont *SystemFont(int kind, CGFloat size)
{
    NSFontDescriptor *plain = [NSFont systemFontOfSize:size].fontDescriptor;
    switch (kind) {
    case 0: return [NSFont systemFontOfSize:size];
    case 1: return [NSFont boldSystemFontOfSize:size];
    case 2: return [NSFont systemFontOfSize:size weight:NSFontWeightBlack];
    case 3: return [NSFont systemFontOfSize:size weight:NSFontWeightUltraLight];
    case 4: return [NSFont monospacedDigitSystemFontOfSize:size weight:NSFontWeightMedium];
    case 5: return [NSFont monospacedSystemFontOfSize:size weight:NSFontWeightRegular];
    case 6: return [NSFont monospacedSystemFontOfSize:size weight:NSFontWeightBold];
    case 7: return [NSFont fontWithDescriptor:[plain fontDescriptorWithDesign:NSFontDescriptorSystemDesignRounded] size:size];
    case 8: return [NSFont fontWithDescriptor:[plain fontDescriptorWithDesign:NSFontDescriptorSystemDesignSerif] size:size];
    case 9: return [NSFont fontWithDescriptor:[plain fontDescriptorWithDesign:NSFontDescriptorSystemDesignMonospaced] size:size];
    case 10: return [NSFont fontWithDescriptor:[plain fontDescriptorWithSymbolicTraits:NSFontDescriptorTraitItalic] size:size];
    case 11: return CFBridgingRelease(CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, size, NULL));
    case 12: return CFBridgingRelease(CTFontCreateUIFontForLanguage(kCTFontUIFontEmphasizedSystem, size, NULL));
    case 13: return [NSFontManager.sharedFontManager convertFont:[NSFont monospacedSystemFontOfSize:size weight:NSFontWeightRegular] toHaveTrait:NSBoldFontMask];
    case 14: return [NSFont preferredFontForTextStyle:NSFontTextStyleHeadline options:@{}];
    default: return nil;
    }
}

static void frame(NSString *what, NSAttributedString *text);

static void Layout(NSString *what, NSDictionary *attributes, BOOL leading)
{
    NSTextStorage *storage = [[NSTextStorage alloc] initWithString:@"Hg\nHg\nHg\n" attributes:attributes];
    NSLayoutManager *manager = [NSLayoutManager new];
    manager.usesFontLeading = leading;
    NSTextContainer *container = [[NSTextContainer alloc] initWithSize:NSMakeSize(1000, 10000)];
    [storage addLayoutManager:manager]; [manager addTextContainer:container];
    (void)[manager glyphRangeForTextContainer:container];
    NSRect line = [manager lineFragmentRectForGlyphAtIndex:4 effectiveRange:NULL], used = [manager lineFragmentUsedRectForGlyphAtIndex:4 effectiveRange:NULL], extra = manager.extraLineFragmentRect;
    P(@"%@: %.3f to %.3f, used %.3f, baseline %.3f, last %.3f %.3f", what, line.origin.y, NSMaxY(line), used.size.height, [manager locationForGlyphAtIndex:4].y, extra.origin.y, extra.size.height);
    P(@"  drawn %.3f", [storage boundingRectWithSize:NSMakeSize(1000, 1000) options:NSStringDrawingUsesLineFragmentOrigin | (leading ? NSStringDrawingUsesFontLeading : 0)].size.height);
    NSTextContentStorage *content = [NSTextContentStorage new];
    content.textStorage = storage;
    NSTextLayoutManager *newer = [NSTextLayoutManager new];
    newer.usesFontLeading = leading;
    [content addTextLayoutManager:newer];
    newer.textContainer = [[NSTextContainer alloc] initWithSize:NSMakeSize(1000, 10000)];
    [newer ensureLayoutForRange:newer.documentRange];
    [newer enumerateTextLayoutFragmentsFromLocation:nil options:0 usingBlock:^BOOL(NSTextLayoutFragment *fragment) {
        NSTextLineFragment *first = fragment.textLineFragments[0];
        P(@"  fragment %.3f %.3f line %.3f %.3f baseline %.3f", fragment.layoutFragmentFrame.origin.y, fragment.layoutFragmentFrame.size.height, first.typographicBounds.origin.y, first.typographicBounds.size.height, first.glyphOrigin.y);
        return YES;
    }];
}

/* What CTFramesetter makes of it: each line's place, how many fit, and the size it asks for. */
static void
frame(NSString *what, NSAttributedString *text)
{
    CTFramesetterRef setter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)text);
    CGPathRef path = CGPathCreateWithRect(CGRectMake(0, 0, 200, 60), NULL);
    CTFrameRef made = CTFramesetterCreateFrame(setter, CFRangeMake(0, 0), path, NULL);
    CGPoint at[9] = {{0}};
    CFIndex n = MIN(9, CFArrayGetCount(CTFrameGetLines(made)));
    CTFrameGetLineOrigins(made, CFRangeMake(0, n), at);
    CGSize size = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRangeMake(0, 0), NULL, CGSizeMake(200, 1e6), NULL);
    NSMutableString *lines = [NSMutableString string];
    for (CFIndex i = 0; i < n; i++)
        [lines appendFormat:@" %.0f,%.2f", at[i].x, at[i].y];
    printf("frame %s:%s, %.0f by %.2f\n", what.UTF8String, lines.UTF8String, size.width, size.height);
    CFRelease(made);
    CFRelease(path);
    CFRelease(setter);
}

/* CoreText's frames, and AppKit's paragraph styles in them. */
static void
frames(void)
{
    for (NSString *name in @[@"Helvetica", @"Times-Roman", @"Courier", @"Helvetica-Bold"])
        for (int size = 9; size < 25; size++)
            frame([NSString stringWithFormat:@"%@ %d", name, size],
                  [[NSAttributedString alloc] initWithString:@"HHH\nHHH\nHHH"
                                                  attributes:@{NSFontAttributeName : [NSFont fontWithName:name size:size]}]);
    for (int k = 0; k < 12; k++) {
        NSMutableAttributedString *text = [[NSMutableAttributedString alloc]
            initWithString:k == 9 ? @"HHHHHH\nHHH" : @"HHHHHH\nH\tH"
                attributes:@{NSFontAttributeName : [NSFont fontWithName:@"Helvetica" size:12]}];
        [text addAttribute:NSFontAttributeName value:[NSFont fontWithName:k & 1 ? @"Times-Roman" : @"Courier" size:9 + k] range:NSMakeRange(2, 2)];
        NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
        if (k == 3) style.lineSpacing = 4;
        if (k == 4) style.minimumLineHeight = 30;
        if (k == 5) style.lineHeightMultiple = 1.5;
        if (k == 6) style.alignment = NSTextAlignmentCenter;
        if (k == 7) style.alignment = NSTextAlignmentRight;
        if (k == 8) { style.firstLineHeadIndent = 20; style.paragraphSpacing = 5; }
        if (k == 9) { style.baseWritingDirection = NSWritingDirectionRightToLeft; style.paragraphSpacingBefore = 3; }
        if (k == 10) style.tabStops = @[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:77 options:@{}]];
        if (k == 11) style.maximumLineHeight = 10;
        [text addAttribute:NSParagraphStyleAttributeName value:style range:NSMakeRange(0, text.length)];
        frame([NSString stringWithFormat:@"style %d", k], text);
    }
    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
    CTParagraphStyleRef seen = (__bridge CTParagraphStyleRef)style;
    for (int i = 0; i < 5; i++) {
        style.alignment = (NSTextAlignment)i;
        CTTextAlignment a = 99;
        bool ok = CTParagraphStyleGetValueForSpecifier(seen, kCTParagraphStyleSpecifierAlignment, sizeof a, &a);
        printf("alignment %d: %d %d\n", i, ok, a);
    }
    style.lineSpacing = 3; style.minimumLineHeight = 20; style.maximumLineHeight = 40; style.lineHeightMultiple = 1.25;
    style.paragraphSpacing = 5; style.paragraphSpacingBefore = 6; style.firstLineHeadIndent = 7; style.headIndent = 8;
    style.tailIndent = -9; style.defaultTabInterval = 36;
    for (int spec = 1; spec <= 17; spec++) {
        if (spec == kCTParagraphStyleSpecifierTabStops || spec == kCTParagraphStyleSpecifierLineBreakMode || spec == kCTParagraphStyleSpecifierBaseWritingDirection)
            continue;
        CGFloat v = -1;
        bool ok = CTParagraphStyleGetValueForSpecifier(seen, (CTParagraphStyleSpecifier)spec, sizeof v, &v);
        printf("setting %d: %d %g\n", spec, ok, v);
    }
}

/* Tabs in lines after the first, past the last stop, and at the edge. */
static void
tabs(void)
{
    for (int k = 0; k < 4; k++)
        for (int w = 30; w < 200; w += 17) {
            NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
            if (k == 1)
                style.tabStops = @[[[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:50 options:@{}],
                                   [[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentLeft location:90 options:@{}]];
            if (k == 2) { style.headIndent = 13; style.firstLineHeadIndent = 5; }
            if (k == 3) { style.tabStops = @[]; style.defaultTabInterval = 20; }
            NSAttributedString *text = [[NSAttributedString alloc]
                initWithString:@"a\tb cc\tdd e\tf\nggg\th\tii jj\tk\t\tl mm"
                    attributes:@{NSFontAttributeName : [NSFont fontWithName:@"Helvetica" size:12], NSParagraphStyleAttributeName : style}];
            CTFramesetterRef setter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)text);
            CGPathRef path = CGPathCreateWithRect(CGRectMake(0, 0, w, 900), NULL);
            CTFrameRef made = CTFramesetterCreateFrame(setter, CFRangeMake(0, 0), path, NULL);
            printf("tabs %d in %d:", k, w);
            for (id each in (__bridge NSArray *)CTFrameGetLines(made)) {
                CTLineRef line = (__bridge CTLineRef)each;
                CFRange range = CTLineGetStringRange(line);
                printf(" %ld+%ld:%.1f", range.location, range.length, CTLineGetTypographicBounds(line, NULL, NULL, NULL));
                for (CFIndex i = 0; i <= range.length; i++)
                    printf(",%.0f", CTLineGetOffsetForStringIndex(line, range.location + i, NULL));
            }
            printf("\n");
            CFRelease(made);
            CFRelease(path);
            CFRelease(setter);
        }
}

/* The text styles' fonts, their lines' heights in every design and with other traits, and the descriptors that ask for them. */
static void
text_styles(void)
{
    NSArray *styles = @[NSFontTextStyleLargeTitle, NSFontTextStyleTitle1, NSFontTextStyleTitle2, NSFontTextStyleTitle3, NSFontTextStyleHeadline, NSFontTextStyleSubheadline,
                        NSFontTextStyleBody, NSFontTextStyleCallout, NSFontTextStyleFootnote, NSFontTextStyleCaption1, NSFontTextStyleCaption2];
    NSArray *designs = @[NSFontDescriptorSystemDesignDefault, NSFontDescriptorSystemDesignRounded, NSFontDescriptorSystemDesignSerif, NSFontDescriptorSystemDesignMonospaced];
    static const NSFontDescriptorSymbolicTraits traits[] = {0, NSFontDescriptorTraitBold, NSFontDescriptorTraitItalic, NSFontDescriptorTraitBold | NSFontDescriptorTraitItalic,
        NSFontDescriptorTraitTightLeading, NSFontDescriptorTraitLooseLeading, NSFontDescriptorTraitTightLeading | NSFontDescriptorTraitBold, NSFontDescriptorTraitLooseLeading | NSFontDescriptorTraitItalic};
    for (NSString *style in styles) {
        NSFontDescriptor *plain = [NSFont preferredFontForTextStyle:style options:@{}].fontDescriptor;
        for (size_t i = 0; i < sizeof traits / sizeof *traits; i++) {
            NSFontDescriptor *with = [plain fontDescriptorWithSymbolicTraits:traits[i]];
            NSFont *font = [NSFont fontWithDescriptor:with size:0], *larger = [NSFont fontWithDescriptor:with size:20], *resized = [font fontWithSize:30];
            CTFontRef copy = CTFontCreateCopyWithAttributes((__bridge CTFontRef)font, 40, NULL, NULL);
            P(@"%@ %x: %@ %@ %@, %.4f %.4f %.4f %.4f", style, traits[i], with.fontAttributes[NSFontNameAttribute], with.fontAttributes[@"NSCTFontUIUsageAttribute"], with.pointSize == font.pointSize ? @"same size" : @"other size",
              font.leading, larger.leading, resized.leading, CTFontGetLeading(copy));
            CFRelease(copy);
        }
        for (NSString *design in designs) {
            NSFontDescriptor *in = [plain fontDescriptorWithDesign:design];
            NSFont *font = [NSFont fontWithDescriptor:in size:0], *bold = [NSFont fontWithDescriptor:[in fontDescriptorWithSymbolicTraits:NSFontDescriptorTraitBold] size:0];
            P(@"%@ %@: %.4f %.4f %.4f, bold %.4f %d", style, design, font.ascender, font.descender, font.leading, bold.leading, (bold.fontDescriptor.symbolicTraits & NSFontDescriptorTraitBold) != 0);
        }
    }
}

/* The rows with ink in what's drawn within a rectangle of a view that holds `label`, twenty points in. */
static int
ink_rows(NSView *holder)
{
    NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:(NSInteger)holder.bounds.size.width * 2
        pixelsHigh:(NSInteger)holder.bounds.size.height * 2 bitsPerSample:8 samplesPerPixel:4 hasAlpha:YES isPlanar:NO
        colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:0];
    rep.size = holder.bounds.size;
    [holder cacheDisplayInRect:holder.bounds toBitmapImageRep:rep];
    int first = -1, last = -2;
    for (int y = 0; y < rep.pixelsHigh; y++)
        for (int x = 0; x < rep.pixelsWide; x++)
            if (rep.bitmapData[y * rep.bytesPerRow + x * 4 + 3]) {
                if (first < 0) first = y;
                last = y;
                break;
            }
    return last - first + 1;
}

/* Labels and fields in the system's fonts: as tall as on macOS, and no glyph cut off at their edges. */
static void
labels(void)
{
    for (int kind = 0; SystemFont(kind, 12); kind++)
        for (CGFloat size = 8; size < 40; size += 0.5) {
            NSFont *font = SystemFont(kind, size);
            NSTextField *label = [NSTextField labelWithString:@"gyQ"], *field = [NSTextField textFieldWithString:@"a"];
            label.font = field.font = font;
            NSTextFieldCell *lines = [[NSTextFieldCell alloc] initTextCell:@"a\nb\nc"];
            lines.font = font;
            NSTextFieldCell *bordered = [[NSTextFieldCell alloc] initTextCell:@"a"];
            bordered.font = font;
            bordered.bordered = YES;
            P(@"label %d, %g: %g, field %g, three lines %g, bordered %g", kind, size, label.intrinsicContentSize.height,
              field.cell.cellSize.height, [lines cellSizeForBounds:NSMakeRect(0, 0, 300, 1000)].height, bordered.cellSize.height);
        }
    for (int kind = 0; kind < 8; kind++)
        for (NSString *text in @[@"gyQjp", @"|_(\u00e7", @"\u00c5\u00c9\u00d4", @"\u1ebe\u1ec4\u01fa"])
            for (int size = 9; size < 40; size += 3) {
                NSTextField *label = [NSTextField labelWithString:text];
                label.font = SystemFont(kind, size);
                label.textColor = NSColor.blackColor;
                [label sizeToFit];
                int rows[2];
                for (int taller = 0; taller < 2; taller++) {
                    NSRect frame = NSMakeRect(20, 20, label.frame.size.width + 10, label.frame.size.height + (taller ? 40 : 0));
                    NSView *holder = [[NSView alloc] initWithFrame:NSInsetRect((NSRect){NSZeroPoint, frame.size}, -20, -20)];
                    [holder setFrameOrigin:NSZeroPoint];
                    label.frame = frame;
                    [holder addSubview:label];
                    rows[taller] = ink_rows(holder);
                    [label removeFromSuperview];
                    [label sizeToFit];
                }
                if (rows[0] < rows[1] || rows[0] < size / 2)
                    P(@"%@ cut off at %d in font %d: %d rows of %d", text, size, kind, rows[0], rows[1]);
            }
    for (Class class in @[NSView.class, NSControl.class, NSTextField.class, NSTextView.class, NSScrollView.class, NSClipView.class, NSTableView.class, NSTableRowView.class, NSBox.class, NSStackView.class])
        P(@"%@ clips: %d", class, ((NSView *)[[class alloc] initWithFrame:NSMakeRect(0, 0, 9, 9)]).clipsToBounds);
}

/* A label's or field's own size, the one Auto Layout gives it and the one it fits itself to. (Menlo's widths are the same everywhere.) */
static void
fields(void)
{
    static const char *const kinds[] = {"label", "bezelled", "bordered", "with a background", "editable", "wrapping", "wrapping at 100", "empty", "selectable"};
    for (int size = 9; size < 30; size += 7)
        for (int kind = 0; kind < 9; kind++) {
            NSTextField *f = kind == 5 ? [NSTextField wrappingLabelWithString:@"Hello World this is long"] : [NSTextField labelWithString:kind == 7 ? @"" : @"Hello World"];
            f.font = [NSFont fontWithName:@"Menlo" size:size];
            f.bezeled = kind == 1;
            if (kind == 2) f.bordered = YES;
            f.drawsBackground = kind == 3;
            f.editable = kind == 4;
            f.selectable = kind == 8;
            if (kind == 6) {
                f.cell.wraps = YES;
                f.stringValue = @"Hello World this is long enough";
                f.preferredMaxLayoutWidth = 100;
            }
            NSSize cell = f.cell.cellSize, held = [f.cell cellSizeForBounds:NSMakeRect(0, 0, 100, 1000)], own = f.intrinsicContentSize, fits = f.fittingSize;
            [f sizeToFit];
            P(@"%s %d: %.3f %.3f, within 100 %.3f %.3f, layout %.3f %.3f, fitting %.3f %.3f, sized %.3f %.3f, inset %g", kinds[kind], size, cell.width, cell.height,
              held.width, held.height, own.width, own.height, fits.width, fits.height, f.frame.size.width, f.frame.size.height, f.alignmentRectInsets.left);
        }
}

/* Fonts by name: the ones Finch has others for are as tall as Apple's, however they were asked for, and Liberation
 * Sans, which stands for some of them, is itself under its own name. */
static BOOL copied; /* a CTFont's copy: Apple's layout managers give those the fifth or not, by what else was asked for before */

static void
heights(NSString *what, NSFont *font)
{
    if (!font) {
        P(@"%@: none", what);
        return;
    }
    CTFontRef ct = (__bridge CTFontRef)font;
    NSAttributedString *text = [[NSAttributedString alloc] initWithString:@"Hg\nHg\nHg" attributes:@{NSFontAttributeName : font}];
    if (copied) {
        CTFramesetterRef setter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)text);
        P(@"%@: %.2f %.2f %.2f, framed %.2f", what, CTFontGetAscent(ct), CTFontGetDescent(ct), CTFontGetLeading(ct),
          CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRangeMake(0, 0), NULL, CGSizeMake(1000, 1e6), NULL).height);
        CFRelease(setter);
        return;
    }
    NSTextStorage *storage = [[NSTextStorage alloc] initWithAttributedString:text];
    NSLayoutManager *manager = [NSLayoutManager new];
    NSTextContainer *container = [[NSTextContainer alloc] initWithSize:NSMakeSize(1000, 10000)];
    [storage addLayoutManager:manager];
    [manager addTextContainer:container];
    (void)[manager glyphRangeForTextContainer:container];
    CTFramesetterRef setter = CTFramesetterCreateWithAttributedString((__bridge CFAttributedStringRef)text);
    CGSize framed = CTFramesetterSuggestFrameSizeWithConstraints(setter, CFRangeMake(0, 0), NULL, CGSizeMake(1000, 1e6), NULL);
    CFRelease(setter);
    NSStringDrawingOptions lines = NSStringDrawingUsesLineFragmentOrigin;
    P(@"%@: %.2f %.2f %.2f, font %.2f %.2f %.2f, line %.2f, laid out %.2f baseline %.2f, drawn %.2f %.2f, framed %.2f", what, CTFontGetAscent(ct),
      CTFontGetDescent(ct), CTFontGetLeading(ct), font.ascender, font.descender, font.leading, [manager defaultLineHeightForFont:font],
      [manager usedRectForTextContainer:container].size.height, [manager locationForGlyphAtIndex:0].y,
      [text boundingRectWithSize:NSMakeSize(1000, 1000) options:lines].size.height,
      [text boundingRectWithSize:NSMakeSize(1000, 1000) options:lines | NSStringDrawingUsesFontLeading].size.height, framed.height);
}

static void
named_fonts(void)
{
    if (![NSFont fontWithName:@"LiberationSans" size:12]) {
        NSString *here = NSBundle.mainBundle.executablePath.stringByDeletingLastPathComponent.stringByDeletingLastPathComponent;
        for (NSString *face in @[ @"Regular", @"Bold", @"Italic", @"BoldItalic" ])
            CTFontManagerRegisterFontsForURL((__bridge CFURLRef)[NSURL fileURLWithPath:[here stringByAppendingFormat:@"/root/System/Library/Fonts/LiberationSans-%@.ttf", face]],
                                             kCTFontManagerScopeProcess, NULL);
    }
    NSFontManager *fonts = NSFontManager.sharedFontManager;
    for (NSString *name in @[ @"Arial", @"Helvetica", @"Helvetica Neue", @"Times", @"Times New Roman", @"Courier", @"Courier New", @"Liberation Sans",
                              @"Verdana", @"Geneva", @"Monaco", @"Menlo", @"Charter", @"Palatino" ]) {
        for (NSNumber *size in @[ @9, @11, @12, @13, @16, @20, @24, @37 ])
            heights([NSString stringWithFormat:@"%@ %@", name, size], [NSFont fontWithName:name size:size.doubleValue]);
        NSFont *font = [NSFont fontWithName:name size:12];
        CTFontRef ct = (__bridge CTFontRef)font;
        heights([name stringByAppendingString:@" converted to 20"], [fonts convertFont:font toSize:20]);
        heights([name stringByAppendingString:@" from its descriptor"], [NSFont fontWithDescriptor:font.fontDescriptor size:20]);
        heights([name stringByAppendingString:@" from its descriptor's attributes"],
                [NSFont fontWithDescriptor:[NSFontDescriptor fontDescriptorWithFontAttributes:font.fontDescriptor.fontAttributes] size:20]);
        heights([name stringByAppendingString:@" from the font's name"], [NSFont fontWithName:font.fontName size:20]);
        heights([name stringByAppendingString:@" from the family"],
                [NSFont fontWithDescriptor:[NSFontDescriptor fontDescriptorWithFontAttributes:@{NSFontFamilyAttribute : name}] size:20]);
        copied = YES;
        heights([name stringByAppendingString:@" copied at 20"], CFBridgingRelease(CTFontCreateCopyWithAttributes(ct, 20, NULL, NULL)));
        CGAffineTransform slanted = CGAffineTransformMake(1, 0, .2, 1, 0, 0);
        heights([name stringByAppendingString:@" with a matrix"], CFBridgingRelease(CTFontCreateCopyWithAttributes(ct, 20, &slanted, NULL)));
        copied = NO;
        if ([name isEqual:@"Geneva"] || [name isEqual:@"Monaco"])
            continue; /* (they have one face) */
        heights([name stringByAppendingString:@" bold"], [fonts convertFont:[fonts convertFont:font toSize:20] toHaveTrait:NSBoldFontMask]);
        heights([name stringByAppendingString:@" italic"], [fonts convertFont:[fonts convertFont:font toSize:20] toHaveTrait:NSItalicFontMask]);
        copied = YES;
        heights([name stringByAppendingString:@" bold by its traits"],
                CFBridgingRelease(CTFontCreateCopyWithSymbolicTraits(ct, 20, NULL, kCTFontTraitBold, kCTFontTraitBold)));
        heights([name stringByAppendingString:@" bold by its descriptor"],
                [NSFont fontWithDescriptor:[font.fontDescriptor fontDescriptorWithSymbolicTraits:NSFontDescriptorTraitBold] size:20]);
        heights([name stringByAppendingString:@" bold in the family"],
                [fonts fontWithFamily:name traits:NSBoldFontMask weight:9 size:20]);
        copied = NO;
    }
}

/*
 * How wide the system's font is, by size and weight. Finch's face isn't Apple's, so what is compared is whether text
 * is as wide as macOS 26 has it (the numbers here), give or take 1.5%: enough that what fits there fits here.
 */
static void widths(void)
{
    static const double sizes[] = {9, 11, 13, 17, 20, 24, 28, 34, 48, 96}, weights[] = {-0.6, 0, 0.23, 0.3, 0.4, 0.62};
    static const double apple[3 * 6][10] = {
    {190.6, 226.9, 261.6, 327.9, 374.3, 434.2, 504.6, 609.1, 851.9, 1673.5},
    {196.5, 234.1, 270.1, 339.0, 388.7, 455.3, 530.5, 640.6, 896.2, 1762.3},
    {200.6, 239.1, 276.1, 346.7, 398.4, 468.6, 546.6, 660.2, 924.0, 1817.7},
    {203.6, 242.8, 280.4, 352.4, 405.4, 478.3, 558.4, 674.5, 944.1, 1858.0},
    {207.7, 247.8, 286.3, 360.1, 415.1, 491.6, 574.5, 694.1, 971.8, 1913.4},
    {218.9, 261.5, 302.5, 381.3, 441.6, 528.0, 618.6, 747.6, 1047.4, 2064.5},
    {120.9, 144.0, 166.1, 208.3, 238.0, 276.8, 321.9, 388.6, 543.6, 1068.2},
    {125.2, 149.3, 172.3, 216.4, 248.8, 293.2, 342.2, 413.3, 578.5, 1138.0},
    {128.4, 153.2, 176.9, 222.3, 256.0, 302.6, 353.5, 427.0, 597.8, 1176.5},
    {130.7, 156.0, 180.2, 226.7, 261.3, 309.5, 361.7, 436.9, 611.8, 1204.6},
    {133.9, 159.8, 184.8, 232.7, 268.6, 318.9, 372.9, 450.6, 631.1, 1243.1},
    {142.5, 170.4, 197.3, 249.0, 288.4, 344.6, 403.6, 487.8, 683.6, 1348.3},
    {57.1, 68.4, 79.3, 100.4, 117.5, 143.6, 169.3, 204.8, 287.2, 567.4},
    {58.4, 69.9, 81.1, 102.8, 120.3, 146.9, 173.1, 209.3, 293.7, 580.3},
    {59.7, 71.6, 83.1, 105.4, 123.3, 150.6, 177.4, 214.6, 301.1, 595.3},
    {60.7, 72.8, 84.5, 107.2, 125.6, 153.3, 180.6, 218.5, 306.6, 606.1},
    {62.1, 74.5, 86.5, 109.8, 128.6, 157.0, 185.0, 223.8, 314.1, 621.1},
    {65.8, 79.1, 91.9, 116.9, 137.0, 167.2, 196.9, 238.2, 334.5, 661.9},
    };
    NSArray *texts = @[ @"The quick brown fox jumps over the lazy dog", @"System Settings and Privacy", @"0123456789" ];
    for (int t = 0; t < 3; t++)
        for (int w = 0; w < 6; w++)
            for (int s = 0; s < 10; s++) {
                NSFont *font = t == 2 ? [NSFont monospacedDigitSystemFontOfSize:sizes[s] weight:weights[w]]
                                      : [NSFont systemFontOfSize:sizes[s] weight:weights[w]];
                double wide = [texts[t] sizeWithAttributes:@{ NSFontAttributeName: font }].width, known = apple[t * 6 + w][s];
                BOOL near = fabs(wide / known - 1) < 0.015;
                P(@"width of text %d at %g, weight %g: %@", t, sizes[s], weights[w], near ? @"as measured" : [NSString stringWithFormat:@"%g, not %g", wide, known]);
                if (t < 2) continue;
                double ones = [@"1111111111" sizeWithAttributes:@{ NSFontAttributeName: font }].width;
                P(@"  digits of one width: %d", fabs(ones - wide) < 0.01);
            }
    /* the tracking is in the font's own advances */
    for (int s = 0; s < 10; s++) {
        CTFontRef font = (__bridge CTFontRef)[NSFont systemFontOfSize:sizes[s]];
        UniChar c = 'n';
        CGGlyph g;
        CGSize a;
        CTFontGetGlyphsForCharacters(font, &c, &g, 1);
        CTFontGetAdvancesForGlyphs(font, kCTFontOrientationHorizontal, &g, &a, 1);
        CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:@"nnnn" attributes:@{ NSFontAttributeName: (__bridge NSFont *)font }]);
        P(@"advances at %g are the line's: %d", sizes[s], fabs(CTLineGetTypographicBounds(line, NULL, NULL, NULL) - 4 * a.width) < 0.01);
        CFRelease(line);
    }
}

int main(void)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge void *)NSLayoutManager.class, &info);
        fprintf(stderr, "NSLayoutManager from %s\n", info.dli_fname);

        named_fonts();
        NSLayoutManager *manager = [NSLayoutManager new];
        for (NSString *name in @[@"Helvetica", @"Times-Roman", @"Courier", @"Helvetica-Bold", @"Times-Italic", @"Courier-Bold"])
            for (CGFloat size = 9; size < 40; size += 1.5) {
                NSFont *font = [NSFont fontWithName:name size:size];
                P(@"%@ %g: %g %g", name, size, [manager defaultLineHeightForFont:font], [manager defaultBaselineOffsetForFont:font]);
            }
        NSArray *fonts = @[[NSFont fontWithName:@"Helvetica" size:15], [NSFont fontWithName:@"Times-Roman" size:18], Shipped(15) ?: [NSNull null], Shipped(24) ?: [NSNull null]];
        for (NSFont *font in fonts) {
            if ((id)font == [NSNull null]) { puts("no font with leading"); continue; }
            for (int leading = 0; leading < 2; leading++) {
                manager.usesFontLeading = leading;
                if (font != fonts[0] && font != fonts[1]) P(@"%@ %g, leading %d: %g %g", font.fontName, font.pointSize, leading, [manager defaultLineHeightForFont:font], [manager defaultBaselineOffsetForFont:font]);
                for (int i = 0; i < 9; i++) {
                    NSMutableParagraphStyle *style = [NSMutableParagraphStyle new];
                    if (i == 1) style.lineHeightMultiple = 1.5;
                    if (i == 2) style.minimumLineHeight = 30.5;
                    if (i == 3) style.maximumLineHeight = 10;
                    if (i == 4) style.lineSpacing = 3;
                    if (i == 5) style.lineHeightMultiple = 0.5;
                    if (i == 6) style.paragraphSpacing = 5;
                    if (i == 7) { style.lineSpacing = 0.5; style.lineHeightMultiple = 2; }
                    if (i == 8) { style.minimumLineHeight = 25; style.maximumLineHeight = 25; }
                    Layout([NSString stringWithFormat:@"%g pt, leading %d, style %d", font.pointSize, leading, i], @{ NSFontAttributeName: font, NSParagraphStyleAttributeName: style }, leading);
                }
            }
        }

        manager.usesFontLeading = YES;
        for (int kind = 0; SystemFont(kind, 12); kind++) {
            for (CGFloat size = 6; size < 100; size += size < 40 ? 0.5 : 9) {
                NSFont *font = SystemFont(kind, size);
                P(@"system %d, %g: %.4f %.4f %.4f, %g %g, %.4f", kind, size, font.ascender, font.descender, font.leading,
                  [manager defaultLineHeightForFont:font], [manager defaultBaselineOffsetForFont:font], CTFontGetAscent((__bridge CTFontRef)font));
            }
            for (int size = 9; size < 36; size += 1 + size / 14) {
                NSDictionary *attributes = @{ NSFontAttributeName: SystemFont(kind, size) };
                Layout([NSString stringWithFormat:@"system %d, %d", kind, size], attributes, YES);
                frame([NSString stringWithFormat:@"system %d, %d", kind, size], [[NSAttributedString alloc] initWithString:@"\n\n\n" attributes:attributes]);
                CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:@"Hg" attributes:attributes]);
                CGFloat a, d, l;
                CTLineGetTypographicBounds(line, &a, &d, &l);
                P(@"  line %.4f %.4f %.4f", a, d, l);
                CFRelease(line);
            }
        }

        NSFont *shipped = Shipped(15);
        for (NSString *text in @[@"Hg", @"  jj ", @"Hg\npq x", @"a\n", @"", @"   ", @"some words to wrap around"])
            for (int i = 0; shipped && i < 4; i++) {
                NSStringDrawingOptions options = NSStringDrawingUsesDeviceMetrics | (i & 1 ? NSStringDrawingUsesLineFragmentOrigin : 0);
                NSRect ink = [text boundingRectWithSize:NSMakeSize(i & 2 ? 60 : 1000, 1000) options:options attributes:@{ NSFontAttributeName: shipped }];
                P(@"ink of '%@' %d: %.2f %.2f %.2f %.2f", text, i, ink.origin.x, ink.origin.y, ink.size.width, ink.size.height);
            }
        for (NSString *text in @[@"", @"   "]) {
            CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:text attributes:shipped ? @{ NSFontAttributeName: shipped } : @{}]);
            CGRect ink = CTLineGetBoundsWithOptions(line, kCTLineBoundsUseGlyphPathBounds);
            P(@"a line of %lu spaces: %.2f %.2f %.2f %.2f", text.length, ink.origin.x, ink.origin.y, ink.size.width, ink.size.height);
            CFRelease(line);
        }
    }
    frames();
    tabs();
    [NSApplication sharedApplication];
    text_styles();
    labels();
    fields();
    widths();
    /* A glyph's outline: the points that TrueType leaves out lie halfway between two others, on half units too. */
    CTFontRef outlined = CTFontCreateWithName(CFSTR("LiberationSans"), 10, NULL);
    for (const char *each = "adg&"; *each; each++) {
        UniChar c = (UniChar)*each;
        CGGlyph glyph = 0;
        CTFontGetGlyphsForCharacters(outlined, &c, &glyph, 1);
        CGPathRef path = CTFontCreatePathForGlyph(outlined, glyph, NULL);
        printf("outline of %c:", c);
        CGPathApplyWithBlock(path, ^(const CGPathElement *e) {
            static const int counts[] = { 1, 1, 2, 3, 0 };
            printf(" %d", e->type);
            for (int i = 0; i < counts[e->type]; i++) printf(" %.4f,%.4f", e->points[i].x, e->points[i].y);
        });
        puts("");
        CGPathRelease(path);
    }
    CFRelease(outlined);
    return 0;
}
