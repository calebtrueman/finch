/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* How annotations look: a file's own appearance streams, or for the rest the shapes macOS gives each
   type. The same drawing makes the appearance streams that are saved. */
#import "PDFKitInternal.h"
#import <CoreText/CoreText.h>
#include <math.h>
#import <objc/runtime.h>

static void PDFSetFill(CGContextRef c, NSColor *color) { CGContextSetFillColorWithColor(c, color.CGColor); }
static void PDFSetStroke(CGContextRef c, NSColor *color) { CGContextSetStrokeColorWithColor(c, color.CGColor); }
static void PDFGray(CGContextRef c, CGFloat gray) { CGContextSetGrayFillColor(c, gray, 1); CGContextSetGrayStrokeColor(c, gray, 1); }

/* The border's width and dashes; the width. */
static CGFloat PDFUseBorder(CGContextRef c, PDFBorder *border)
{
    CGFloat width = border.lineWidth, dash[16];
    CGContextSetLineWidth(c, width);
    if (border.style == kPDFBorderStyleDashed) {
        NSArray *pattern = border.dashPattern.count ? border.dashPattern : @[@3];
        size_t count = MIN(pattern.count, 16);
        CGFloat total = 0;
        for (size_t i = 0; i < count; i++) total += dash[i] = [pattern[i] doubleValue];
        if (total > 0) CGContextSetLineDash(c, 0, dash, count);
    }
    return width;
}

static NSLayoutManager *PDFMetrics(void)
{
    static NSLayoutManager *manager;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ manager = [NSLayoutManager new]; });
    return manager;
}

/* One line of text with its baseline at `y`, placed between x0 and x1 by `alignment` (with the space it was broken at, as macOS does). */
static void PDFDrawLine(CGContextRef c, CTLineRef line, CGFloat x0, CGFloat x1, CGFloat y, NSTextAlignment alignment)
{
    CGFloat width = CTLineGetTypographicBounds(line, NULL, NULL, NULL), x = x0;
    if (alignment == NSTextAlignmentCenter) x = x0 + (x1 - x0 - width) / 2;
    else if (alignment == NSTextAlignmentRight) x = x1 - width;
    CGContextSetTextPosition(c, x, y);
    CTLineDraw(line, c);
}

static NSAttributedString *PDFStyled(NSString *text, NSFont *font, NSColor *color)
{
    return [[[NSAttributedString alloc] initWithString:text attributes:@{ NSFontAttributeName: font, (id)kCTForegroundColorAttributeName: (id)color.CGColor }] autorelease];
}

static void PDFDrawOneLine(CGContextRef c, NSString *text, NSFont *font, NSColor *color, CGFloat x0, CGFloat x1, CGFloat y, NSTextAlignment alignment)
{
    if (!text.length) return;
    CTLineRef line = CTLineCreateWithAttributedString((CFAttributedStringRef)PDFStyled(text, font, color));
    PDFDrawLine(c, line, x0, x1, y, alignment);
    CFRelease(line);
}

/* How far a font goes below the baseline: Helvetica's, Times's and Courier's own figure for Liberation's stand-ins, whose two
   heights are as much as the size together. */
static CGFloat PDFDescent(NSFont *font)
{
    NSString *name = font.fontName;
    CGFloat own = [name hasPrefix:@"LiberationSans"] ? 0.22998 : [name hasPrefix:@"LiberationSerif"] ? 0.25 : [name hasPrefix:@"LiberationMono"] ? 0.246094 : 0;
    return own ? own * font.pointSize : -font.descender;
}
/* Paragraphs broken to the rectangle's width, from its top down; whether all of it fit. Free text has its fonts' own heights,
   rounded up; the rest is as tall as in a text view. */
static BOOL PDFDrawText(CGContextRef c, NSString *text, NSFont *font, NSColor *color, CGRect rect, NSTextAlignment alignment, BOOL free)
{
    if (!text.length || rect.size.width <= 0) return YES;
    NSAttributedString *styled = PDFStyled(text, font, color);
    CTTypesetterRef setter = CTTypesetterCreateWithAttributedString((CFAttributedStringRef)styled);
    CGFloat descent = PDFDescent(font), ascent = descent == -font.descender ? font.ascender : font.pointSize - descent;
    CGFloat base = free ? ceil(ascent) : [PDFMetrics() defaultBaselineOffsetForFont:font];
    CGFloat height = free ? base + ceil(descent) : [PDFMetrics() defaultLineHeightForFont:font], y = CGRectGetMaxY(rect) - base;
    CFIndex start = 0, length = (CFIndex)text.length;
    while (start < length && y + height > CGRectGetMinY(rect)) {
        CFIndex count = CTTypesetterSuggestLineBreak(setter, start, rect.size.width);
        if (count <= 0) break;
        CTLineRef line = CTTypesetterCreateLine(setter, CFRangeMake(start, count));
        PDFDrawLine(c, line, CGRectGetMinX(rect), CGRectGetMaxX(rect), y, alignment);
        CFRelease(line);
        start += count; y -= height;
    }
    CFRelease(setter);
    return start >= length && y + base >= CGRectGetMinY(rect);
}

#pragma mark - Notes

/* The icons on a 24 by 24 square: the drawing keeps half a point clear all round and stretches between. */
typedef struct { CGContextRef c; CGFloat sx, sy; } PDFIcon;
static CGPoint PDFAt(PDFIcon *i, CGFloat x, CGFloat y) { return CGPointMake(0.5 + (x - 0.5) * i->sx, 0.5 + (y - 0.5) * i->sy); }
static void PDFIconMove(PDFIcon *i, CGFloat x, CGFloat y) { CGPoint p = PDFAt(i, x, y); CGContextMoveToPoint(i->c, p.x, p.y); }
static void PDFIconLines(PDFIcon *i, const CGFloat *v, size_t points)
{
    for (size_t n = 0; n < points; n++) { CGPoint p = PDFAt(i, v[n * 2], v[n * 2 + 1]); CGContextAddLineToPoint(i->c, p.x, p.y); }
}
static void PDFIconCurve(PDFIcon *i, CGFloat ax, CGFloat ay, CGFloat bx, CGFloat by, CGFloat x, CGFloat y)
{
    CGPoint a = PDFAt(i, ax, ay), b = PDFAt(i, bx, by), p = PDFAt(i, x, y);
    CGContextAddCurveToPoint(i->c, a.x, a.y, b.x, b.y, p.x, p.y);
}
static void PDFIconRect(PDFIcon *i, CGFloat x, CGFloat y, CGFloat w, CGFloat h, BOOL ellipse)
{
    CGPoint p = PDFAt(i, x, y);
    CGRect rect = CGRectMake(p.x, p.y, w * i->sx, h * i->sy);
    if (ellipse) CGContextAddEllipseInRect(i->c, rect); else CGContextAddRect(i->c, rect);
}
#define LINES(...) do { const CGFloat v[] = { __VA_ARGS__ }; PDFIconLines(&i, v, sizeof v / sizeof *v / 2); } while (0)

static void PDFDrawIcon(CGContextRef c, PDFTextAnnotationIconType type, CGSize size, NSColor *fill)
{
    PDFIcon i = { c, (size.width - 1) / 23, (size.height - 1) / 23 };
    CGContextSetLineCap(c, kCGLineCapRound); CGContextSetLineJoin(c, kCGLineJoinRound);
    PDFGray(c, 0);
    if (fill) PDFSetFill(c, fill);
    CGContextBeginPath(c);
    switch (type) {
    case kPDFTextAnnotationIconComment:
        PDFIconMove(&i, 6.25, 0.5); LINES(8.09, 6.25, 2.8, 6.25); PDFIconCurve(&i, 1.19, 6.25, 0.5, 6.94, 0.5, 8.55);
        LINES(0.5, 21.2); PDFIconCurve(&i, 0.5, 22.81, 1.19, 23.5, 2.8, 23.5);
        LINES(21.2, 23.5); PDFIconCurve(&i, 22.81, 23.5, 23.5, 22.81, 23.5, 21.2);
        LINES(23.5, 8.55); PDFIconCurve(&i, 23.5, 6.94, 22.81, 6.25, 21.2, 6.25); LINES(12, 6.25, 6.25, 0.5);
        CGContextDrawPath(c, kCGPathFillStroke);
        break;
    case kPDFTextAnnotationIconKey:
        PDFIconMove(&i, 0.5, 14.53); LINES(0.5, 17.75); PDFIconCurve(&i, 0.5, 21.2, 2.8, 23.5, 6.25, 23.5);
        LINES(9.24, 23.5); PDFIconCurve(&i, 11.54, 23.5, 13.15, 22.35, 13.15, 20.05);
        LINES(13.15, 14.53, 23.5, 3.95, 23.5, 0.5, 16.6, 0.5, 16.6, 3.95, 13.15, 3.95, 13.15, 7.4, 9.7, 7.4, 9.7, 10.85, 3.95, 10.85);
        PDFIconCurve(&i, 1.65, 10.85, 0.5, 12.23, 0.5, 14.53);
        PDFIconRect(&i, 3.26, 17.06, 3.68, 3.68, YES);
        CGContextDrawPath(c, kCGPathEOFillStroke);
        break;
    case kPDFTextAnnotationIconHelp:
        PDFIconMove(&i, 7.4, 15.45); PDFIconCurve(&i, 7.4, 18.44, 9.01, 20.05, 12, 20.05); PDFIconCurve(&i, 14.99, 20.05, 16.6, 18.44, 16.6, 15.45);
        PDFIconCurve(&i, 16.14, 10.85, 13.15, 12, 13.15, 8.55); LINES(10.85, 8.55); PDFIconCurve(&i, 10.62, 13.15, 14.3, 12.46, 14.3, 15.45);
        PDFIconCurve(&i, 14.3, 16.83, 13.38, 17.75, 12, 17.75); PDFIconCurve(&i, 10.62, 17.75, 9.7, 16.83, 9.7, 15.45); LINES(7.4, 15.45);
        PDFIconRect(&i, 10.16, 3.03, 3.68, 3.68, YES); PDFIconRect(&i, 0.5, 0.5, 23, 23, YES);
        CGContextDrawPath(c, kCGPathEOFillStroke);
        break;
    case kPDFTextAnnotationIconNewParagraph:
        PDFIconMove(&i, 2.8, 12); LINES(12, 23.5, 21.2, 12, 2.8, 12);
        CGContextDrawPath(c, kCGPathFillStroke);
        PDFIconMove(&i, 2.8, 0.5); LINES(2.8, 9.7, 10.16, 0.5, 10.16, 9.7);
        PDFIconMove(&i, 13.84, 0.5); LINES(13.84, 9.7, 19.36, 9.7); PDFIconCurve(&i, 23.04, 9.7, 23.04, 5.1, 19.36, 5.1); LINES(13.84, 5.1);
        CGContextStrokePath(c);
        break;
    case kPDFTextAnnotationIconParagraph:
        PDFIconMove(&i, 12, 0.5); LINES(12, 12); PDFIconCurve(&i, 5.56, 12, 2.8, 13.15, 2.8, 16.6); PDFIconCurve(&i, 2.8, 22.35, 5.56, 23.5, 12, 23.5);
        LINES(21.2, 23.5, 21.2, 0.5, 17.52, 0.5, 17.52, 18.9, 14.76, 18.9, 14.76, 0.5, 12, 0.5);
        CGContextDrawPath(c, kCGPathFillStroke);
        break;
    case kPDFTextAnnotationIconInsert:
        PDFIconMove(&i, 0.5, 0.5); LINES(12, 23.5, 23.5, 0.5, 0.5, 0.5);
        CGContextDrawPath(c, kCGPathFillStroke);
        break;
    default:
        PDFIconMove(&i, 2.34, 0.5); LINES(2.34, 23.5, 21.66, 23.5, 21.66, 6.25, 16.83, 0.5, 2.34, 0.5);
        CGContextDrawPath(c, kCGPathFillStroke);
        PDFIconMove(&i, 21.66, 6.25); LINES(16.83, 6.25, 16.83, 0.5);
        CGContextStrokePath(c);
        break;
    }
}

#pragma mark - Lines

/* The end at `p` of a line that came from `from`. */
static void PDFAddLineEnd(CGContextRef c, PDFLineStyle style, CGPoint p, CGPoint from, CGFloat w)
{
    CGFloat length = hypot(p.x - from.x, p.y - from.y);
    CGFloat dx = length > 0 ? (p.x - from.x) / length : 1, dy = length > 0 ? (p.y - from.y) / length : 0, r = 1.5 * w;
    CGPoint left = CGPointMake(p.x - 2 * r * dx - r * dy, p.y - 2 * r * dy + r * dx), right = CGPointMake(p.x - 2 * r * dx + r * dy, p.y - 2 * r * dy - r * dx);
    CGRect square = CGRectMake(p.x - r, p.y - r, 2 * r, 2 * r);
    switch (style) {
    case kPDFLineStyleSquare: CGContextAddRect(c, square); break;
    case kPDFLineStyleCircle: CGContextAddEllipseInRect(c, square); break;
    case kPDFLineStyleDiamond:
        CGContextMoveToPoint(c, p.x, p.y + r); CGContextAddLineToPoint(c, p.x + r, p.y); CGContextAddLineToPoint(c, p.x, p.y - r); CGContextAddLineToPoint(c, p.x - r, p.y);
        CGContextClosePath(c);
        break;
    case kPDFLineStyleOpenArrow:
    case kPDFLineStyleClosedArrow:
        CGContextMoveToPoint(c, left.x, left.y); CGContextAddLineToPoint(c, p.x, p.y); CGContextAddLineToPoint(c, right.x, right.y);
        if (style == kPDFLineStyleClosedArrow) CGContextClosePath(c);
        break;
    default: break;
    }
}

@implementation PDFAnnotation (Drawing)

- (CGRect)_drawnBounds
{
    CGRect bounds = self.bounds;
    if (![[self _subtype] isEqualToString:@"Line"] || !_fvalues[@"/L"]) return bounds;
    CGFloat w = self.border ? self.border.lineWidth : 1;
    CGPoint ends[2] = { self.startPoint, self.endPoint };
    PDFLineStyle styles[2] = { self.startLineStyle, self.endLineStyle };
    for (int i = 0; i < 2; i++) {
        CGFloat reach = styles[i] == kPDFLineStyleNone ? w / 2 : 3 * w;
        bounds = CGRectUnion(bounds, CGRectMake(ends[i].x + self.bounds.origin.x - reach, ends[i].y + self.bounds.origin.y - reach, 2 * reach, 2 * reach));
    }
    return bounds;
}

- (void)_drawLineInContext:(CGContextRef)c
{
    CGFloat w = PDFUseBorder(c, self.border);
    CGPoint from = self.startPoint, to = self.endPoint;
    if (!_fvalues[@"/L"] || w <= 0) return;
    CGContextMoveToPoint(c, from.x, from.y); CGContextAddLineToPoint(c, to.x, to.y);
    CGContextStrokePath(c);
    CGContextSetLineDash(c, 0, NULL, 0);
    NSColor *fill = self.interiorColor;
    if (fill) PDFSetFill(c, fill);
    PDFLineStyle styles[2] = { self.startLineStyle, self.endLineStyle };
    for (int i = 0; i < 2; i++) {
        if (styles[i] == kPDFLineStyleNone) continue;
        PDFAddLineEnd(c, styles[i], i ? to : from, i ? from : to, w);
        CGContextDrawPath(c, fill && styles[i] != kPDFLineStyleOpenArrow ? kCGPathFillStroke : kCGPathStroke);
    }
}

- (void)_drawMarkupInContext:(CGContextRef)c
{
    NSString *type = [self _subtype];
    NSArray *points = self.quadrilateralPoints;
    BOOL highlight = [type isEqualToString:@"Highlight"], strike = [type isEqualToString:@"StrikeOut"];
    if (highlight) CGContextSetBlendMode(c, kCGBlendModeMultiply);
    CGContextBeginPath(c);
    for (NSUInteger i = 0; i + 3 < points.count; i += 4) {
        CGFloat l = CGFLOAT_MAX, r = -CGFLOAT_MAX, b = CGFLOAT_MAX, t = -CGFLOAT_MAX;
        for (NSUInteger n = i; n < i + 4; n++) {
            NSPoint p = [points[n] pointValue];
            l = MIN(l, p.x); r = MAX(r, p.x); b = MIN(b, p.y); t = MAX(t, p.y);
        }
        CGFloat h = t - b, mid = b + h / 2;
        if (highlight) {
            CGFloat corner = h * 0.2;
            CGContextMoveToPoint(c, l, mid);
            CGContextAddCurveToPoint(c, l, b + 0.7 * h, l + corner / 2, b + 0.9 * h, l + corner, b + 0.9 * h);
            CGContextAddLineToPoint(c, r - corner, b + 0.9 * h);
            CGContextAddCurveToPoint(c, r - corner / 2, b + 0.9 * h, r, b + 0.7 * h, r, mid);
            CGContextAddCurveToPoint(c, r, b + 0.3 * h, r - corner / 2, b + 0.1 * h, r - corner, b + 0.1 * h);
            CGContextAddLineToPoint(c, l + corner, b + 0.1 * h);
            CGContextAddCurveToPoint(c, l + corner / 2, b + 0.1 * h, l, b + 0.3 * h, l, mid);
            CGContextClosePath(c);
        } else {
            CGFloat w = MAX(1, 0.08 * h), y = strike ? mid : b + w;
            CGContextSetLineWidth(c, w);
            CGContextMoveToPoint(c, l, y); CGContextAddLineToPoint(c, r, y);
            CGContextStrokePath(c);
        }
    }
    if (highlight) CGContextFillPath(c);
}

#pragma mark Form fields

- (void)_drawTextFieldInContext:(CGContextRef)c size:(CGSize)size
{
    PDFAppearanceCharacteristics *looks = _fvalues[@"/MK"];
    if (looks.backgroundColor) { PDFSetFill(c, looks.backgroundColor); CGContextFillRect(c, CGRectMake(1, 1, size.width - 2, size.height - 2)); }
    if (looks.borderColor) { PDFSetStroke(c, looks.borderColor); CGContextStrokeRectWithWidth(c, CGRectMake(0.5, 0.5, size.width - 1, size.height - 1), 1); }
    NSString *text = self.widgetStringValue;
    if (!text.length) return;
    NSFont *font = self.font; NSColor *color = self.fontColor;
    if (self.isPasswordField) text = [@"" stringByPaddingToLength:text.length withString:@"\u2022" startingAtIndex:0];
    if (self.isMultiline) {
        CGRect rect = CGRectMake(3, 3, size.width - 6, size.height - 6);
        CGContextClipToRect(c, rect);
        PDFDrawText(c, text, font, color, rect, self.alignment, NO);
        return;
    }
    CGFloat height = [PDFMetrics() defaultLineHeightForFont:font];
    CGFloat y = size.height - floor((size.height - height) / 2) - [PDFMetrics() defaultBaselineOffsetForFont:font];
    text = [text stringByReplacingOccurrencesOfString:@"\n" withString:@" "];
    NSInteger cells = self.maximumLength;
    if (self.hasComb && cells > 0) {
        /* each character in its own cell */
        for (NSUInteger i = 0; i < text.length && (NSInteger)i < cells; i++)
            PDFDrawOneLine(c, [text substringWithRange:NSMakeRange(i, 1)], font, color, i * size.width / cells, (i + 1) * size.width / cells, y, NSTextAlignmentCenter);
        return;
    }
    PDFDrawOneLine(c, text, font, color, 3, size.width - 3, y, self.alignment);
}

- (void)_drawChoiceInContext:(CGContextRef)c size:(CGSize)size
{
    PDFAppearanceCharacteristics *looks = _fvalues[@"/MK"];
    if (looks.backgroundColor) { PDFSetFill(c, looks.backgroundColor); CGContextFillRect(c, CGRectMake(0, 0, size.width, size.height)); }
    if (looks.borderColor) { PDFSetStroke(c, looks.borderColor); CGContextStrokeRectWithWidth(c, CGRectMake(0.5, 0.5, size.width - 1, size.height - 1), 1); }
    NSFont *font = self.font; NSColor *color = self.fontColor;
    CGFloat height = [PDFMetrics() defaultLineHeightForFont:font], base = [PDFMetrics() defaultBaselineOffsetForFont:font];
    NSArray *choices = self.choices, *values = self.values;
    NSString *chosen = self.widgetStringValue;
    NSUInteger index = chosen ? [values indexOfObject:chosen] : NSNotFound;
    if (index == NSNotFound && chosen) index = [choices indexOfObject:chosen];
    if (!self.isListChoice) {
        CGContextSaveGState(c);
        CGContextClipToRect(c, CGRectMake(2, 0, MAX(0, size.width - 4), size.height));
        PDFDrawOneLine(c, index < choices.count ? choices[index] : chosen, font, color, 2, size.width - 2, floor(size.height / 2) - ceil(font.capHeight / 2), NSTextAlignmentLeft);
        CGContextRestoreGState(c);
        CGFloat x = size.width - 8, y = size.height / 2;
        CGContextSetGrayFillColor(c, 0.5, 1); CGContextFillEllipseInRect(c, CGRectMake(x - 4.5, y - 4.5, 9, 9));
        CGContextSetGrayFillColor(c, 1, 1);
        CGContextMoveToPoint(c, x, y - 2.5); CGContextAddLineToPoint(c, x - 3, y + 1.5); CGContextAddLineToPoint(c, x + 3, y + 1.5);
        CGContextFillPath(c);
        return;
    }
    CGFloat top = size.height;
    for (NSUInteger i = 0; i < choices.count && top > 0; i++, top -= height) {
        if (i == index) { CGContextSetRGBFillColor(c, 0.8627, 0.8627, 0.8627, 1); CGContextFillRect(c, CGRectMake(1, top - height, size.width - 1, height - 0.1)); }
        PDFDrawOneLine(c, choices[i], font, color, 1, size.width - 1, top - base, NSTextAlignmentLeft);
        CGContextSetGrayStrokeColor(c, 0.5, 1); CGContextSetLineWidth(c, 0.2);
        CGContextMoveToPoint(c, 1, top - height); CGContextAddLineToPoint(c, size.width, top - height); CGContextStrokePath(c);
    }
}

- (void)_drawButtonInContext:(CGContextRef)c size:(CGSize)size state:(BOOL)on
{
    PDFWidgetControlType type = self.widgetControlType;
    NSColor *fill = self.backgroundColor, *stroke = self.color;
    CGFloat side = MIN(size.width, size.height);
    CGRect all = CGRectMake(0, 0, size.width, size.height), square = CGRectMake((size.width - side) / 2, (size.height - side) / 2, side, side);
    if (fill) PDFSetFill(c, fill);
    CGContextSetLineWidth(c, 1);
    if (type == kPDFWidgetRadioButtonControl) {
        if (fill) CGContextFillEllipseInRect(c, square);
        if (stroke) { PDFSetStroke(c, stroke); CGContextStrokeEllipseInRect(c, CGRectInset(square, 0.5, 0.5)); }
        if (on) { CGContextSetGrayFillColor(c, 0, 1); CGContextFillEllipseInRect(c, CGRectInset(square, side / 4, side / 4)); }
        return;
    }
    if (fill) CGContextFillRect(c, all);
    if (type == kPDFWidgetPushButtonControl) {
        NSFont *font = self.font;
        CGFloat y = (size.height + font.pointSize) / 2 - [PDFMetrics() defaultBaselineOffsetForFont:font];
        PDFDrawOneLine(c, self.caption, font, self.fontColor, 0, size.width, y, NSTextAlignmentCenter);
    } else if (on) {
        CGContextSetGrayStrokeColor(c, 0, 1); CGContextSetLineWidth(c, 1.5);
        CGContextMoveToPoint(c, square.origin.x + side * 0.15, square.origin.y + side * 0.45);
        CGContextAddLineToPoint(c, square.origin.x + side * 0.35, square.origin.y + side * 0.25);
        CGContextAddLineToPoint(c, square.origin.x + side * 0.85, square.origin.y + side * 0.75);
        CGContextStrokePath(c);
        CGContextSetLineWidth(c, 1);
    }
    if (stroke) { PDFSetStroke(c, stroke); CGContextStrokeRect(c, all); }
}

/* An open note's window: its colour, lighter towards the top, a close button and the text. */
- (void)_drawPopupInContext:(CGContextRef)c size:(CGSize)size
{
    if (!self.isOpen) return;
    CGFloat top = size.height;
    NSColor *color = [self.color colorUsingColorSpaceName:NSCalibratedRGBColorSpace], *light = nil;
    if (color) {
        color = [NSColor colorWithCalibratedRed:0.25 + 0.75 * color.redComponent green:0.25 + 0.75 * color.greenComponent blue:0.25 + 0.75 * color.blueComponent alpha:color.alphaComponent];
        CGFloat h, s, b, a;
        [color getHue:&h saturation:&s brightness:&b alpha:&a];
        light = [NSColor colorWithCalibratedHue:h saturation:MAX(0, s - 0.25) brightness:b alpha:a];
        NSColor *dark = [NSColor colorWithCalibratedHue:h saturation:s brightness:MAX(0, b - 0.2) alpha:a];
        CGContextSaveGState(c);
        CGContextClipToRect(c, CGRectMake(2, 2, MAX(0, size.width - 4), MAX(0, size.height - 2)));
        CGGradientRef gradient = CGGradientCreateWithColors(NULL, (CFArrayRef)@[(id)light.CGColor, (id)color.CGColor], NULL);
        CGContextDrawLinearGradient(c, gradient, CGPointMake(0, top), CGPointMake(0, 2), 0);
        CGGradientRelease(gradient);
        CGPoint middle = CGPointMake(size.width - 10, top - 8);
        PDFSetFill(c, dark);
        CGContextFillEllipseInRect(c, CGRectMake(middle.x - 6, middle.y - 6, 12, 12));
        PDFSetStroke(c, light); CGContextSetLineWidth(c, 2); CGContextSetLineCap(c, kCGLineCapRound);
        CGContextMoveToPoint(c, middle.x - 3, middle.y - 3); CGContextAddLineToPoint(c, middle.x + 3, middle.y + 3);
        CGContextMoveToPoint(c, middle.x - 3, middle.y + 3); CGContextAddLineToPoint(c, middle.x + 3, middle.y - 3);
        CGContextStrokePath(c);
        CGContextRestoreGState(c);
    }
    BOOL all = PDFDrawText(c, self.contents, [NSFont systemFontOfSize:11], [NSColor blackColor], CGRectMake(4, 2, size.width - 8, size.height - 18), NSTextAlignmentLeft, NO);
    if (all) return;
    /* there is more: a plus in a box, at the bottom */
    CGFloat x = floor((size.width - 13) / 2);
    CGContextSetGrayFillColor(c, 1, 1); CGContextFillRect(c, CGRectMake(x, 0, 13, 13));
    CGContextSetGrayStrokeColor(c, 0, 1); CGContextStrokeRectWithWidth(c, CGRectMake(x + 1, 1, 11, 11), 2);
    if (light) PDFSetStroke(c, light);
    CGContextSetLineWidth(c, 1);
    CGContextMoveToPoint(c, x + 6.5, 2.5); CGContextAddLineToPoint(c, x + 6.5, 10.5);
    CGContextMoveToPoint(c, x + 2.5, 6.5); CGContextAddLineToPoint(c, x + 10.5, 6.5);
    CGContextStrokePath(c);
}

#pragma mark All of them

- (void)_drawInContext:(CGContextRef)c state:(BOOL)on
{
    NSString *type = [self _subtype];
    CGSize size = self.bounds.size;
    CGRect all = CGRectMake(0, 0, size.width, size.height);
    NSColor *color = self.color;
    CGContextSaveGState(c);
    CGContextSetTextMatrix(c, CGAffineTransformIdentity);
    PDFGray(c, 0);
    BOOL square = [type isEqualToString:@"Square"], circle = [type isEqualToString:@"Circle"];
    BOOL markup = [type isEqualToString:@"Highlight"] || [type isEqualToString:@"Underline"] || [type isEqualToString:@"StrikeOut"];
    if (!markup && ![type isEqualToString:@"Line"] && ![type isEqualToString:@"Stamp"]) CGContextClipToRect(c, all);
    if (color && ![type isEqualToString:@"Stamp"]) { PDFSetFill(c, color); PDFSetStroke(c, color); }
    if (square || circle) {
        PDFBorder *border = self.border;
        CGFloat w = border ? border.lineWidth : 0;
        CGRect rect = CGRectInset(all, w / 2, w / 2);
        if (self.interiorColor && !CGRectIsNull(rect)) {
            PDFSetFill(c, self.interiorColor);
            if (circle) CGContextFillEllipseInRect(c, rect); else CGContextFillRect(c, rect);
        }
        if (w > 0 && !CGRectIsNull(rect)) {
            PDFUseBorder(c, border);
            if (circle) CGContextStrokeEllipseInRect(c, rect); else CGContextStrokeRect(c, rect);
        }
    } else if ([type isEqualToString:@"Line"]) {
        [self _drawLineInContext:c];
    } else if (markup) {
        [self _drawMarkupInContext:c];
    } else if ([type isEqualToString:@"Ink"]) {
        PDFUseBorder(c, self.border);
        CGContextSetLineCap(c, kCGLineCapRound); CGContextSetLineJoin(c, kCGLineJoinRound);
        for (NSBezierPath *path in self.paths) { CGContextAddPath(c, path.CGPath); CGContextStrokePath(c); }
    } else if ([type isEqualToString:@"Stamp"]) {
        CGContextStrokeRect(c, all);
        CGContextMoveToPoint(c, 0, 0); CGContextAddLineToPoint(c, size.width, size.height);
        CGContextMoveToPoint(c, 0, size.height); CGContextAddLineToPoint(c, size.width, 0);
        CGContextStrokePath(c);
    } else if ([type isEqualToString:@"Popup"]) {
        [self _drawPopupInContext:c size:size];
    } else if ([type isEqualToString:@"Text"]) {
        PDFDrawIcon(c, self.iconType, size, color ?: [NSColor colorWithDeviceRed:1 green:0.92 blue:0.42 alpha:1]);
    } else if ([type isEqualToString:@"FreeText"]) {
        if (color) CGContextFillRect(c, all);
        CGContextSaveGState(c);
        CGRect inner = CGRectInset(all, 2, 2);   /* the text starts a point lower */
        if (!CGRectIsNull(inner)) {
            CGContextClipToRect(c, inner);
            PDFDrawText(c, self.contents, self.font, self.fontColor, CGRectMake(2, 2, inner.size.width, inner.size.height - 1), self.alignment, YES);
        }
        CGContextRestoreGState(c);
        PDFBorder *border = self.border;
        if (border.lineWidth > 0) {
            CGContextSetGrayStrokeColor(c, 0, 1);
            CGContextStrokeRectWithWidth(c, CGRectInset(all, border.lineWidth / 2, border.lineWidth / 2), border.lineWidth);
        }
    } else if ([type isEqualToString:@"Link"]) {
        PDFBorder *border = self.border;
        if (border.lineWidth > 0) { CGFloat w = PDFUseBorder(c, border); CGContextStrokeRect(c, CGRectInset(all, w / 2, w / 2)); }
    } else if ([self _isWidget:@"/Tx"]) {
        [self _drawTextFieldInContext:c size:size];
    } else if ([self _isWidget:@"/Ch"]) {
        [self _drawChoiceInContext:c size:size];
    } else if ([self _isWidget:@"/Btn"]) {
        [self _drawButtonInContext:c size:size state:on];
    }
    CGContextRestoreGState(c);
}

/* Draws the appearance stream the annotation came with, fitted to its bounds. */
- (BOOL)_drawAppearanceInContext:(CGContextRef)c
{
    CGPDFDictionaryRef appearance = NULL, states = NULL;
    CGPDFStreamRef form = NULL;
    if (!self.hasAppearanceStream || !CGPDFDictionaryGetDictionary(_fsource, "AP", &appearance)) return NO;
    NSString *state = @"";
    if (!CGPDFDictionaryGetStream(appearance, "N", &form)) {
        if (!CGPDFDictionaryGetDictionary(appearance, "N", &states)) return NO;
        if ([self _isWidget:@"/Btn"]) state = self.buttonWidgetState == kPDFWidgetOnState ? _fstateString : @"Off";
        else state = PDFNameValue(_fsource, "AS") ?: @"Off";
        if (!CGPDFDictionaryGetStream(states, state.UTF8String, &form)) return YES;  /* a state with no look draws nothing */
    }
    CGSize size = self.bounds.size;
    if ([self _isWidget:@"/Btn"] && self.widgetControlType != kPDFWidgetPushButtonControl) {
        /* a box or radio button stays square */
        CGFloat side = MIN(size.width, size.height);
        CGContextTranslateCTM(c, (size.width - side) / 2, (size.height - side) / 2);
        size = CGSizeMake(side, side);
    }
    if (!_fappearance || ![state isEqualToString:_fappearanceState] || !CGSizeEqualToSize(size, _fappearanceSize)) {
        CGPDFDocumentRelease(_fappearance); [_fappearanceState release];
        _fappearance = PDFCreateAppearanceDocument(form, size); _fappearanceState = [state copy]; _fappearanceSize = size;
    }
    CGPDFPageRef page = _fappearance ? CGPDFDocumentGetPage(_fappearance, 1) : NULL;
    if (page) CGContextDrawPDFPage(c, page);
    return YES;
}

- (BOOL)_hasCustomDrawing
{
    SEL now = @selector(drawWithBox:inContext:), older = @selector(drawWithBox:);
    return class_getMethodImplementation([self class], now) != class_getMethodImplementation([PDFAnnotation class], now) ||
           class_getMethodImplementation([self class], older) != class_getMethodImplementation([PDFAnnotation class], older);
}

- (void)_drawOnBox:(PDFDisplayBox)box inContext:(CGContextRef)context
{
    /* hidden ones are left out by the page, not here */
    if (!context) return;
    CGRect bounds = self.bounds;
    CGContextSaveGState(context);
    if (_fpage) [_fpage transformContext:context forBox:box];
    CGContextTranslateCTM(context, bounds.origin.x, bounds.origin.y);
    CGContextSaveGState(context);
    BOOL done = [self _drawAppearanceInContext:context];
    CGContextRestoreGState(context);
    if (!done) [self _drawInContext:context state:self.buttonWidgetState == kPDFWidgetOnState];
    if (_fhighlighted && [self _isWidget:@"/Btn"] && self.widgetControlType == kPDFWidgetPushButtonControl) {
        CGContextSetGrayFillColor(context, 0, 0.25);
        CGContextFillRect(context, CGRectMake(0, 0, bounds.size.width, bounds.size.height));
    }
    CGContextRestoreGState(context);
}

@end
