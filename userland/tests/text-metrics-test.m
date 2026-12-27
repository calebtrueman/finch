/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * How tall lines of text are, in both of TextKit's layout managers and in string drawing: the room Helvetica,
 * Times and Courier get, leading, line and paragraph spacing, least and greatest heights, the empty last line,
 * and the bounds of a line's ink. Runs on Apple's frameworks and on Finch's; the output is compared.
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

int main(void)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge void *)NSLayoutManager.class, &info);
        fprintf(stderr, "NSLayoutManager from %s\n", info.dli_fname);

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
    return 0;
}
