// SPDX-License-Identifier: MIT OR Apache-2.0
/*
 * HITheme.h and Appearance.h, all but the drawing (that is HIThemeDraw.m): the theme's metrics, brushes and text
 * colours, text, and where the parts of buttons, tabs, scroll bars, sliders and window frames are. macOS still answers
 * all of this for 64-bit programs, in the sizes of Aqua; so does this. finch-carbon-theme-test compares the two.
 */
#import "HIThemeInternal.h"
#import "HIThemeMetrics.h"
#import <CoreText/CoreText.h>

/* what the functions answer for things they don't know */
enum { kNotSupported = -192 /* resNotFound */ };

/* a control's parts, by the numbers the Control Manager gave them (its header has them no more) */
enum { kUpButton = 20, kDownButton, kPageUp, kPageDown, kThumb = 129 };
enum { kTruncateMiddle = 0x4000 /* smTruncMiddle */ };

#pragma mark Metrics

static const signed char kMetrics[] = {
    15, 11, 18, 18, 2,  1,  1,  4,  3,  0,  23, 12, 3,  -1, 1,  19, 10, 20, 20, 20, 17, 16, 21, 18, 19, 13, 13, 21, 13,
    9,  20, 17, 16, 20, 17, 17, 15, 10, 15, 11, 25, 22, 5,  15, 4,  22, 5,  15, 4,  13, 18, 14, 18, 14, 13, 14, 6,  6,
    12, 4,  2,  1,  1,  18, 9,  3,  0,  22, 12, 6,  2,  2,  1,  2,  17, 14, 13, 13, 2,  3,  17, 0,  15, 0,  15, 11, 18,
    12, 11, 10, 15, 19, 12, 11, 4,  5,  15, 15, 16, 11, 10, 8,  2,  15, 0,  11, 5,  4,  12, 25, 23, 10, 2,  11, 11, 3,
    21, 16, 14, 2,  12, 12, 3,  24, 20, 2,  0,  7,  9,  9,  19, 20, 26, 26, 20, 20, 18, 17, 1,  21, 18, 25,
};

OSStatus
GetThemeMetric(ThemeMetric metric, SInt32 *out)
{
    if (!out)
        return paramErr;
    bool known = metric < sizeof kMetrics;
    *out = known ? kMetrics[metric] : 0;
    return known ? noErr : paramErr;
}

OSStatus
GetThemeMenuBarHeight(SInt16 *out)
{
    if (!out)
        return paramErr;
    *out = 24;
    return noErr;
}

OSStatus
GetThemeMenuSeparatorHeight(SInt16 *out)
{
    if (!out)
        return paramErr;
    *out = 11;
    return noErr;
}

OSStatus
GetThemeMenuItemExtra(ThemeMenuItemType type, SInt16 *height, SInt16 *width)
{
    static const SInt16 extra[][2] = {{6, 10}, {6, 28}, {2, 10}, {2, 10}, {6, 28}};
    if (type >= sizeof extra / sizeof *extra || !height || !width)
        return paramErr;
    *height = extra[type][0];
    *width = extra[type][1];
    return noErr;
}

OSStatus
GetThemeMenuTitleExtra(SInt16 *width, Boolean squished)
{
    if (!width)
        return paramErr;
    *width = squished ? 15 : 20;
    return noErr;
}

OSStatus
CopyThemeIdentifier(CFStringRef *out)
{
    if (!out)
        return paramErr;
    *out = CFSTR("com.apple.theme.appearance.aqua.blue");
    return noErr;
}

#pragma mark Colours

enum { kGeneric, kSRGB, kDevice, kGray, kStripes };

typedef struct {
    signed char brush, space;
    CGFloat parts[4];
    UInt16 rgb[3]; /* as an RGBColor (white for those made after QuickDraw) */
} Brush;

static const Brush kBrushes[] = {
    {-5, kDevice, {0.035, 0.315, 0.815, 1}, {0x08e3, 0x50b2, 0xd09d}},
    {-4, kGeneric, {208 / 255.0, 208 / 255.0, 208 / 255.0, 1}, {0xd0d0, 0xd0d0, 0xd0d0}},
    {-3, kDevice, {0.698, 0.843, 1, 1}, {0xb2b2, 0xd7ce, 0xffff}},
    {-2, kGeneric, {1, 1, 1, 1}, {0xffff, 0xffff, 0xffff}},
    {-1, kGeneric, {0, 0, 0, 1}, {0x0000, 0x0000, 0x0000}},
    {1, kSRGB, {0.925, 0.925, 0.925, 1}, {0xffff, 0xffff, 0xffff}},
    {2, kSRGB, {0.925, 0.925, 0.925, 1}, {0xffff, 0xffff, 0xffff}},
    {3, kSRGB, {0.925, 0.925, 0.925, 1}, {0xffff, 0xffff, 0xffff}},
    {4, kSRGB, {0.925, 0.925, 0.925, 1}, {0xffff, 0xffff, 0xffff}},
    {5, kSRGB, {0.925, 0.925, 0.925, 1}, {0xffff, 0xffff, 0xffff}},
    {6, kSRGB, {0.925, 0.925, 0.925, 1}, {0xffff, 0xffff, 0xffff}},
    {7, kSRGB, {0.925, 0.925, 0.925, 1}, {0xffff, 0xffff, 0xffff}},
    {8, kSRGB, {0.925, 0.925, 0.925, 1}, {0xffff, 0xffff, 0xffff}},
    {9, kGeneric, {1, 1, 1, 1}, {0xffff, 0xffff, 0xffff}},
    {10, kGeneric, {1, 1, 1, 1}, {0xffff, 0xffff, 0xffff}},
    {11, kGeneric, {0.98, 0.99, 0.99, 1}, {0xfae1, 0xfd70, 0xfd70}},
    {12, kGeneric, {1, 1, 1, 1}, {0xffff, 0xffff, 0xffff}},
    {13, kGeneric, {0, 0, 0, 1}, {0x0000, 0x0000, 0x0000}},
    {14, kDevice, {0.698, 0.843, 1, 1}, {0xb2b2, 0xd7ce, 0xffff}},
    {15, kGeneric, {1, 1, 1, 1}, {0xffff, 0xffff, 0xffff}},
    {16, kGeneric, {1, 1, 1, 1}, {0xffff, 0xffff, 0xffff}},
    {17, kGeneric, {1, 1, 1, 1}, {0xffff, 0xffff, 0xffff}},
    {18, kGeneric, {1, 1, 1, 1}, {0xffff, 0xffff, 0xffff}},
    {19, kGeneric, {0.4921875, 0.67578125, 0.84765625, 1}, {0x7e00, 0xad00, 0xd900}},
    {20, kGeneric, {0, 0, 0, 1}, {0x0000, 0x0000, 0x0000}},
    {21, kGeneric, {0, 0, 0, 1}, {0x0000, 0x0000, 0x0000}},
    {22, kGeneric, {0.5, 0.5, 0.5, 1}, {0x8000, 0x8000, 0x8000}},
    {23, kGeneric, {1, 1, 1, 1}, {0xffff, 0xffff, 0xffff}},
    {24, kGeneric, {0.6, 0.6, 0.6, 1}, {0x9999, 0x9999, 0x9999}},
    {25, kGeneric, {1, 1, 1, 1}, {0xffff, 0xffff, 0xffff}},
    {26, kGeneric, {1, 1, 1, 1}, {0xffff, 0xffff, 0xffff}},
    {27, kGeneric, {0.51, 0.51, 0.51, 1}, {0x828f, 0x828f, 0x828f}},
    {28, kGeneric, {0.76, 0.76, 0.76, 1}, {0xc28f, 0xc28f, 0xc28f}},
    {29, kGeneric, {0.94, 0.94, 0.94, 1}, {0xf0a3, 0xf0a3, 0xf0a3}},
    {30, kGeneric, {0.98, 0.98, 0.98, 1}, {0xfae1, 0xfae1, 0xfae1}},
    {31, kGeneric, {0.67, 0.67, 0.67, 1}, {0xab85, 0xab85, 0xab85}},
    {32, kGeneric, {0.86, 0.86, 0.86, 1}, {0xdc29, 0xdc29, 0xdc29}},
    {33, kGeneric, {0.88, 0.88, 0.88, 1}, {0xe147, 0xe147, 0xe147}},
    {34, kGeneric, {0.88, 0.88, 0.88, 1}, {0xe147, 0xe147, 0xe147}},
    {35, kGeneric, {0.99, 0.99, 0.99, 1}, {0xfd70, 0xfd70, 0xfd70}},
    {36, kGeneric, {0.9, 0.9, 0.9, 1}, {0xe666, 0xe666, 0xe666}},
    {37, kGeneric, {0.93, 0.93, 0.93, 1}, {0xee14, 0xee14, 0xee14}},
    {38, kGeneric, {0.93, 0.93, 0.93, 1}, {0xee14, 0xee14, 0xee14}},
    {39, kGeneric, {0.99, 0.99, 0.99, 1}, {0xfd70, 0xfd70, 0xfd70}},
    {40, kGeneric, {0.54, 0.54, 0.54, 1}, {0x8a3d, 0x8a3d, 0x8a3d}},
    {41, kGeneric, {0.59, 0.59, 0.59, 1}, {0x970a, 0x970a, 0x970a}},
    {42, kGeneric, {0.59, 0.59, 0.59, 1}, {0x970a, 0x970a, 0x970a}},
    {43, kGeneric, {0.73, 0.73, 0.73, 1}, {0xbae1, 0xbae1, 0xbae1}},
    {44, kGeneric, {0.64, 0.64, 0.64, 1}, {0xa3d7, 0xa3d7, 0xa3d7}},
    {45, kGeneric, {0.64, 0.64, 0.64, 1}, {0xa3d7, 0xa3d7, 0xa3d7}},
    {46, kGeneric, {0.82, 0.82, 0.82, 1}, {0xd1eb, 0xd1eb, 0xd1eb}},
    {47, kGeneric, {0.82, 0.82, 0.82, 1}, {0xd1eb, 0xd1eb, 0xd1eb}},
    {48, kSRGB, {0.925, 0.925, 0.925, 1}, {0xffff, 0xffff, 0xffff}},
    {49, kSRGB, {0.925, 0.925, 0.925, 1}, {0xffff, 0xffff, 0xffff}},
    {50, kSRGB, {0.925, 0.925, 0.925, 1}, {0xffff, 0xffff, 0xffff}},
    {51, kGray, {0.91, 0.91, 0.91, 1}, {0xffff, 0xffff, 0xffff}},
    {52, kSRGB, {0.925, 0.925, 0.925, 1}, {0xffff, 0xffff, 0xffff}},
    {53, kGray, {0.91, 0.91, 0.91, 0.95}, {0xffff, 0xffff, 0xffff}},
    {54, kGray, {1, 1, 1, 0.95}, {0xffff, 0xffff, 0xffff}},
    {55, kGeneric, {0.208, 0.443, 0.804, 0.95}, {0xffff, 0xffff, 0xffff}},
    {56, kGeneric, {1, 1, 1, 1}, {0xffff, 0xffff, 0xffff}},
    {57, kGeneric, {245 / 255.0, 245 / 255.0, 245 / 255.0, 1}, {0xf5f5, 0xf5f5, 0xf5f5}},
    {58, kGeneric, {0, 0, 0, 0.302}, {0xb2af, 0xb2af, 0xb2af}},
    {59, kStripes, {0}, {0x0000, 0x0000, 0x0000}},
};

static const Brush *
find_brush(ThemeBrush brush)
{
    for (size_t i = 0; i < sizeof kBrushes / sizeof *kBrushes; i++)
        if (kBrushes[i].brush == brush)
            return &kBrushes[i];
    return NULL;
}

/* Brush 59: stripes of two greys, two points each. */
static void
draw_stripes(void *info, CGContextRef cg)
{
    CGContextSetGrayFillColor(cg, 0.941, 1);
    CGContextFillRect(cg, CGRectMake(0, 0, 8, 2));
    CGContextSetGrayFillColor(cg, 0.953, 1);
    CGContextFillRect(cg, CGRectMake(0, 2, 8, 2));
}

static CGColorRef
create_color(const Brush *b)
{
    if (b->space == kStripes) {
        static const CGPatternCallbacks calls = {0, draw_stripes, NULL};
        CGPatternRef pattern =
            CGPatternCreate(NULL, CGRectMake(0, 0, 8, 4), CGAffineTransformIdentity, 8, 4, kCGPatternTilingNoDistortion, true, &calls);
        CGColorSpaceRef space = CGColorSpaceCreatePattern(NULL);
        CGColorRef color = CGColorCreateWithPattern(space, pattern, &(CGFloat){1});
        CGColorSpaceRelease(space);
        CGPatternRelease(pattern);
        return color;
    }
    CGColorSpaceRef space = b->space == kDevice ? CGColorSpaceCreateDeviceRGB()
                                                : CGColorSpaceCreateWithName(b->space == kSRGB   ? kCGColorSpaceSRGB
                                                                             : b->space == kGray ? kCGColorSpaceGenericGray
                                                                                                 : kCGColorSpaceGenericRGB);
    CGFloat gray[2] = {b->parts[0], b->parts[3]};
    CGColorRef color = CGColorCreate(space, b->space == kGray ? gray : b->parts);
    CGColorSpaceRelease(space);
    return color;
}

OSStatus
HIThemeBrushCreateCGColor(ThemeBrush brush, CGColorRef *out)
{
    if (!out)
        return paramErr;
    *out = NULL;
    if (brush == 0)
        return paramErr;
    if (brush < -5) { /* (asked of the theme by number, which has a grey for it) */
        *out = create_color(find_brush(kThemeBrushDialogBackgroundActive));
        return noErr;
    }
    const Brush *b = find_brush(brush);
    if (!b)
        return kNotSupported;
    *out = create_color(b);
    return noErr;
}

bool
ThemeFill(CGContextRef cg, ThemeBrush brush, bool stroke)
{
    const Brush *b = find_brush(brush);
    if (!b || !cg)
        return false;
    /* the highlights are drawn a little differently from what the colour says */
    static const CGFloat drawn[2][4] = {{0, 0x69 / 255.0, 0xd9 / 255.0, 1}, {0xbf / 255.0, 0xdf / 255.0, 1, 1}};
    CGColorRef color;
    if (b->space == kDevice) {
        Brush as = *b;
        as.space = kSRGB;
        memcpy(as.parts, drawn[brush == -5 ? 0 : 1], sizeof as.parts);
        color = create_color(&as);
    } else
        color = create_color(b);
    (stroke ? CGContextSetStrokeColorWithColor : CGContextSetFillColorWithColor)(cg, color);
    CGColorRelease(color);
    return true;
}

OSStatus
HIThemeSetFill(ThemeBrush brush, void *info, CGContextRef cg, HIThemeOrientation orientation)
{
    return ThemeFill(cg, brush, false) ? noErr : themeInvalidBrushErr;
}

OSStatus
HIThemeSetStroke(ThemeBrush brush, void *info, CGContextRef cg, HIThemeOrientation orientation)
{
    return ThemeFill(cg, brush, true) ? noErr : themeInvalidBrushErr;
}

OSStatus GetThemeBrushAsColor(ThemeBrush brush, SInt16 depth, Boolean color, RGBColor *out);
OSStatus GetThemeTextColor(ThemeTextColor text, SInt16 depth, Boolean color, RGBColor *out);

/* (in the library, though the headers have it for 32-bit programs only; so are the others declared here) */
OSStatus
GetThemeBrushAsColor(ThemeBrush brush, SInt16 depth, Boolean color, RGBColor *out)
{
    const Brush *b = find_brush(brush);
    if (!b)
        return themeInvalidBrushErr;
    if (out)
        *out = (RGBColor){b->rgb[0], b->rgb[1], b->rgb[2]};
    return noErr;
}

OSStatus
HIThemeGetTextColorForThemeBrush(ThemeBrush brush, Boolean active, ThemeTextColor *out)
{
    if (!out)
        return paramErr;
    if (brush >= 1 && brush <= 6) { /* dialogs, alerts and windows without modes: a pair each */
        *out = (brush - 1) / 2 * 2 + (active ? 1 : 2);
        return noErr;
    }
    if (brush == 48) { /* the panel's behind it, by an older number */
        *out = 47;
        return noErr;
    }
    if (find_brush(brush))
        *out = 0;
    return themeNoAppropriateBrushErr;
}

typedef struct {
    CGFloat parts[4];
    char space;
    UInt16 rgb[3];
} TextColor;

/* what a text colour is: black and white, dimmed, grey, and the few of their own */
static const TextColor *
find_text_color(ThemeTextColor text)
{
    static const TextColor black = {{0, 0, 0, 1}, kSRGB, {0, 0, 0}}, white = {{1, 1, 1, 1}, kSRGB, {0xffff, 0xffff, 0xffff}},
                           dimmed = {{0, 0, 0, 0.7}, kSRGB, {0x4713, 0x4713, 0x4713}},
                           gray = {{0.5, 0.5, 0.5, 1}, kGeneric, {0x7fff, 0x7fff, 0x7fff}};
    static const TextColor own[] = {
        {{0.585, 0.585, 0.585, 0.5}, kGeneric, {0xcaff, 0xcaff, 0xcaff}},                /* 33 */
        {{0, 0, 0, 0.5}, kSRGB, {0x7fff, 0x7fff, 0x7fff}},                               /* 36 */
        {{66 / 255.0, 124 / 255.0, 205 / 255.0, 1}, kGeneric, {0x4200, 0x7c00, 0xcd00}}, /* 48 */
        {{0, 0, 0, 0.847}, kSRGB, {0x2727, 0x2727, 0x2727}},                             /* 49 on: a label's four */
        {{0, 0, 0, 0.498}, kSRGB, {0x8080, 0x8080, 0x8080}},
        {{0, 0, 0, 0.259}, kSRGB, {0xc0c0, 0xc0c0, 0xc0c0}},
        {{0, 0, 0, 0.098}, kSRGB, {0xe6e6, 0xe6e6, 0xe6e6}},
        {{0, 0x69 / 255.0, 0xd9 / 255.0, 1}, kSRGB, {0x0000, 0x6969, 0xd9d9}},
    };
    switch (text) {
    case -2:
    case 32:
    case 35:
        return &white;
    case 2:
    case 4:
    case 6:
    case 8:
    case 10:
    case 24:
    case 26:
    case 28:
    case 30:
        return &dimmed;
    case 13:
    case 16:
    case 19:
    case 38:
    case 42:
    case 43:
    case 46:
        return &gray;
    case 33:
        return &own[0];
    case 36:
        return &own[1];
    case 48:
    case 49:
    case 50:
    case 51:
    case 52:
    case 53:
        return &own[text - 46];
    default:
        return text == -1 || (text >= 1 && text <= 47) ? &black : NULL;
    }
}

OSStatus
GetThemeTextColor(ThemeTextColor text, SInt16 depth, Boolean color, RGBColor *out)
{
    const TextColor *t = find_text_color(text);
    if (!t)
        return themeBadTextColorErr;
    if (out)
        *out = (RGBColor){t->rgb[0], t->rgb[1], t->rgb[2]};
    return noErr;
}

OSStatus
HIThemeSetTextFill(ThemeTextColor text, void *info, CGContextRef cg, HIThemeOrientation orientation)
{
    const TextColor *t = find_text_color(text);
    if (!t || !cg)
        return themeBadTextColorErr;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(t->space == kSRGB ? kCGColorSpaceSRGB : kCGColorSpaceGenericRGB);
    CGColorRef color = CGColorCreate(space, t->parts);
    CGContextSetFillColorWithColor(cg, color);
    CGColorRelease(color);
    CGColorSpaceRelease(space);
    return noErr;
}

#pragma mark Text

CTFontUIFontType
HIThemeGetUIFontType(ThemeFontID id)
{
    static const signed char first[] = {kCTFontUIFontSystem, kCTFontUIFontSmallSystem,      kCTFontUIFontSmallEmphasizedSystem,
                                        kCTFontUIFontViews,  kCTFontUIFontEmphasizedSystem, kCTFontUIFontApplication,
                                        kCTFontUIFontLabel,  kCTFontUIFontSystemDetail,     kCTFontUIFontEmphasizedSystemDetail},
                             later[] = {kCTFontUIFontMenuTitle,          kCTFontUIFontMenuItem,    kCTFontUIFontMenuItemMark,
                                        kCTFontUIFontMenuItemCmdKey,     kCTFontUIFontWindowTitle, kCTFontUIFontPushButton,
                                        kCTFontUIFontUtilityWindowTitle, kCTFontUIFontAlertHeader, kCTFontUIFontToolbar,
                                        kCTFontUIFontMiniSystem};
    return id < sizeof first                           ? (CTFontUIFontType)first[id]
           : id >= 100 && id - 100 < (int)sizeof later ? (CTFontUIFontType)later[id - 100]
                                                       : kCTFontUIFontNone;
}

CTFontRef
ThemeCopyFont(ThemeFontID id, CTFontRef own)
{
    if (id == kThemeSpecifiedFont)
        return own ? CFRetain(own) : NULL;
    CTFontUIFontType type = HIThemeGetUIFontType(id);
    return type == kCTFontUIFontNone ? NULL : CTFontCreateUIFontForLanguage(type, 0, NULL);
}

static CFAttributedStringRef
create_text(CFTypeRef string, CTFontRef font)
{
    if (CFGetTypeID(string) == CFAttributedStringGetTypeID())
        return CFRetain(string);
    CFTypeRef keys[] = {kCTFontAttributeName, kCTForegroundColorFromContextAttributeName}, values[] = {font, kCFBooleanTrue};
    CFDictionaryRef attributes =
        CFDictionaryCreate(NULL, keys, values, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFAttributedStringRef text = CFAttributedStringCreate(NULL, string, attributes);
    CFRelease(attributes);
    return text;
}

static CTLineRef
create_truncated(CTLineRef line, CFAttributedStringRef text, double width, HIThemeTextTruncation where)
{
    CFDictionaryRef attributes = CFAttributedStringGetAttributes(text, 0, NULL);
    CFAttributedStringRef dots = CFAttributedStringCreate(NULL, CFSTR("\u2026"), attributes);
    CTLineRef token = CTLineCreateWithAttributedString(dots);
    CTLineRef cut = CTLineCreateTruncatedLine(
        line, width, where == kHIThemeTextTruncationMiddle ? kCTLineTruncationMiddle : kCTLineTruncationEnd, token);
    CFRelease(dots);
    if (!cut)
        return token; /* no room for anything else */
    CFRelease(token);
    return cut;
}

typedef struct {
    CFMutableArrayRef lines;
    double width, ascent, height; /* of a line, its ascent and height */
} Layout;

/* A line is as high as the fonts it is set in, rounded up (their leading isn't counted). */
static void
line_height(CFAttributedStringRef text, CTFontRef font, double *ascent, double *height)
{
    CGFloat up = CTFontGetAscent(font), down = CTFontGetDescent(font);
    if (CFAttributedStringGetLength(text)) {
        CTLineRef line = CTLineCreateWithAttributedString(text);
        CTLineGetTypographicBounds(line, &up, &down, NULL);
        CFRelease(line);
    }
    *ascent = ceil(up);
    *height = ceil(up + down);
}

static Layout
create_layout(CFTypeRef string, double width, HIThemeTextInfo *info, CTFontRef font)
{
    Layout l = {.lines = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks)};
    CFAttributedStringRef text = create_text(string, font);
    line_height(text, font, &l.ascent, &l.height);
    CFIndex length = CFAttributedStringGetLength(text), at = 0;
    CTTypesetterRef setter = CTTypesetterCreateWithAttributedString(text);
    bool cuts = info->truncationPosition != kHIThemeTextTruncationNone, cut = false;
    while (at < length) {
        CFIndex count = CTTypesetterSuggestLineBreak(setter, at, width > 0 ? width : FLT_MAX);
        if (count <= 0)
            break;
        bool last = cuts && info->truncationMaxLines && CFArrayGetCount(l.lines) + 1 == (CFIndex)info->truncationMaxLines;
        CTLineRef line = CTTypesetterCreateLine(setter, CFRangeMake(at, last ? length - at : count));
        if (last && width > 0 && CTLineGetTypographicBounds(line, NULL, NULL, NULL) - CTLineGetTrailingWhitespaceWidth(line) > width) {
            CTLineRef shorter = create_truncated(line, text, width, info->truncationPosition);
            CFRelease(line);
            line = shorter;
            cut = true;
        }
        CFArrayAppendValue(l.lines, line);
        l.width = MAX(l.width, CTLineGetTypographicBounds(line, NULL, NULL, NULL)); /* (with the space it was broken at) */
        CFRelease(line);
        at += count;
        if (last)
            break;
    }
    if (cuts)
        info->truncationHappened = cut;
    CFRelease(setter);
    CFRelease(text);
    return l;
}

static CTFontRef
info_font(const HIThemeTextInfo *info, OSStatus *status)
{
    *status = noErr;
    if (info->version > 1 || (info->fontID == kThemeSpecifiedFont && (info->version < 1 || !info->font)) ||
        (info->fontID != kThemeSpecifiedFont && info->fontID != kThemeCurrentPortFont &&
         HIThemeGetUIFontType(info->fontID) == kCTFontUIFontNone)) {
        *status = paramErr;
        return NULL;
    }
    CTFontRef font = ThemeCopyFont(info->fontID, info->version ? info->font : NULL);
    if (!font)
        *status = memFullErr; /* (the port's font: there are no ports) */
    return font;
}

OSStatus
HIThemeGetTextDimensions(CFTypeRef string, CGFloat width, HIThemeTextInfo *info, CGFloat *out_width, CGFloat *out_height,
                         CGFloat *out_baseline)
{
    if (!string || !info)
        return paramErr;
    OSStatus status;
    CTFontRef font = info_font(info, &status);
    if (status == paramErr)
        return status;
    Layout l = {0};
    if (font) {
        l = create_layout(string, width, info, font);
        CFRelease(font);
    }
    if (out_width)
        *out_width = ceil(l.width);
    if (out_height)
        *out_height = l.lines ? CFArrayGetCount(l.lines) * l.height : 0;
    if (out_baseline)
        *out_baseline = l.ascent;
    if (l.lines)
        CFRelease(l.lines);
    return status;
}

OSStatus
HIThemeDrawTextBox(CFTypeRef string, const HIRect *bounds, HIThemeTextInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!string || !bounds || !info || !cg)
        return paramErr;
    OSStatus status;
    CTFontRef font = info_font(info, &status);
    if (!font)
        return status;
    Layout l = create_layout(string, bounds->size.width, info, font);
    CFRelease(font);
    CFIndex count = CFArrayGetCount(l.lines);
    double height = count * l.height, room = bounds->size.height - height, y = 0;
    if (info->verticalFlushness == kHIThemeTextVerticalFlushCenter)
        y = floor(room / 2);
    else if (info->verticalFlushness == kHIThemeTextVerticalFlushBottom)
        y = room;
    CGContextSaveGState(cg);
    if (!(info->options & kHIThemeTextBoxOptionDontClip))
        CGContextClipToRect(cg, *bounds);
    if (info->options & kHIThemeTextBoxOptionEngraved)
        CGContextSetShadowWithColor(cg, CGSizeMake(0, -1), 0, CGColorGetConstantColor(kCGColorWhite));
    /* text stands upright whichever way the context runs */
    bool down = orientation != kHIThemeOrientationInverted;
    CGContextSetTextMatrix(cg, down ? CGAffineTransformMakeScale(1, -1) : CGAffineTransformIdentity);
    for (CFIndex i = 0; i < count; i++) {
        CTLineRef line = CFArrayGetValueAtIndex(l.lines, i);
        double width = CTLineGetTypographicBounds(line, NULL, NULL, NULL) - CTLineGetTrailingWhitespaceWidth(line), x = 0;
        if (info->horizontalFlushness == kHIThemeTextHorizontalFlushCenter)
            x = (bounds->size.width - width) / 2;
        else if (info->horizontalFlushness == kHIThemeTextHorizontalFlushRight)
            x = bounds->size.width - width;
        double base = y + i * l.height + l.ascent;
        CGContextSetTextPosition(cg, bounds->origin.x + x, down ? bounds->origin.y + base : CGRectGetMaxY(*bounds) - base);
        CTLineDraw(line, cg);
    }
    CGContextRestoreGState(cg);
    CFRelease(l.lines);
    return noErr;
}

OSStatus TruncateThemeText(CFMutableStringRef string, ThemeFontID id, ThemeDrawState state, SInt16 width, TruncCode where,
                           Boolean *truncated);
OSStatus GetThemeTextShadowOutset(ThemeFontID id, ThemeDrawState state, Rect *out);

/* Shortens the string itself. */
OSStatus
TruncateThemeText(CFMutableStringRef string, ThemeFontID id, ThemeDrawState state, SInt16 width, TruncCode where, Boolean *truncated)
{
    CTFontRef font = string ? ThemeCopyFont(id, NULL) : NULL;
    if (!font)
        return paramErr;
    CFAttributedStringRef text = create_text(string, font);
    CTLineRef line = CTLineCreateWithAttributedString(text);
    bool cut = CTLineGetTypographicBounds(line, NULL, NULL, NULL) > width;
    CFRelease(line);
    CFRelease(text);
    CFIndex length = CFStringGetLength(string), keep = 0;
    for (CFIndex low = 0, high = length - 1; cut && low <= high;) { /* how many characters still fit beside the dots */
        CFIndex count = (low + high) / 2, head = where == kTruncateMiddle ? count / 2 : count;
        CFMutableStringRef s = CFStringCreateMutableCopy(NULL, 0, string);
        CFStringReplace(s, CFRangeMake(head, length - count), CFSTR("\u2026"));
        CFAttributedStringRef t = create_text(s, font);
        CTLineRef l = CTLineCreateWithAttributedString(t);
        bool fits = CTLineGetTypographicBounds(l, NULL, NULL, NULL) <= width;
        CFRelease(l);
        CFRelease(t);
        CFRelease(s);
        if (fits) {
            keep = count;
            low = count + 1;
        } else
            high = count - 1;
    }
    if (cut) {
        CFIndex head = where == kTruncateMiddle ? keep / 2 : keep, tail = keep - head;
        while (where != kTruncateMiddle && head && CFStringGetCharacterAtIndex(string, head - 1) == ' ')
            head--;
        CFStringReplace(string, CFRangeMake(head, length - tail - head), CFSTR("\u2026"));
    }
    CFRelease(font);
    if (truncated)
        *truncated = cut;
    return noErr;
}

/* The theme's text has no shadows (any more). */
OSStatus
GetThemeTextShadowOutset(ThemeFontID id, ThemeDrawState state, Rect *out)
{
    if (!out || HIThemeGetUIFontType(id) == kCTFontUIFontNone)
        return paramErr;
    *out = (Rect){0};
    return noErr;
}

#pragma mark Shapes

static void
add_rect(HIMutableShapeRef shape, double x, double y, double width, double height)
{
    CGRect r = CGRectMake(x, y, width, height);
    HIShapeUnionWithRect(shape, &r);
}

/* A rectangle with round corners, above, below or both. */
HIMutableShapeRef
ThemeRoundedShape(CGRect r, CGFloat radius, int corners)
{
    HIMutableShapeRef shape = HIShapeCreateMutable();
    double most = MIN(MIN(radius, r.size.width / 2), r.size.height / 2);
    int rows = (int)ceil(most);
    CGRect middle = r;
    for (int i = 0; i < rows; i++) {
        double up = most - i - 0.5, in = round(most - sqrt(MAX(0, most * most - up * up)));
        if (corners & 1)
            add_rect(shape, r.origin.x + in, r.origin.y + i, r.size.width - 2 * in, 1);
        if (corners & 2)
            add_rect(shape, r.origin.x + in, CGRectGetMaxY(r) - i - 1, r.size.width - 2 * in, 1);
    }
    if (corners & 1) {
        middle.origin.y += rows;
        middle.size.height -= rows;
    }
    if (corners & 2)
        middle.size.height -= rows;
    if (middle.size.height > 0)
        HIShapeUnionWithRect(shape, &middle);
    return shape;
}

static HIShapeRef
rect_shape(CGRect r)
{
    return HIShapeCreateWithRect(&r);
}

#pragma mark Buttons

bool
ThemeButtonKindIsKnown(ThemeButtonKind kind)
{
    return kind <= kThemeRoundButtonHelp;
}

/* Where an area starts and ends along one axis of a control `size` large. */
static bool
button_span(ThemeButtonKind kind, int adornment, int area, int axis, double size, double *start, double *end)
{
    for (int pass = adornment ? 0 : 1; pass < 2; pass++) /* the plain rows hold where the adornment has none */
        for (size_t i = 0; i < sizeof kButtonAreas / sizeof *kButtonAreas; i++) {
            if (kButtonAreas[i].kind != kind || kButtonAreas[i].area != area || kButtonAreas[i].adornment != (pass ? 0 : adornment))
                continue;
            if (kButtonAreas[i].axis == 2)
                return false;
            if (kButtonAreas[i].axis != axis)
                continue;
            const Band *b = kButtonAreas[i].bands;
            while (b->to && size > b->to)
                b++;
            const double from[] = {0, size, floor(size / 2), floor((size + 1) / 2)};
            *start = from[b->from_start] + b->start;
            *end = from[b->from_end] + b->end;
            return true;
        }
    return false;
}

bool
ThemeButtonArea(CGRect bounds, ThemeButtonKind kind, ThemeButtonAdornment adornment, int area, CGRect *out)
{
    int with = adornment & kThemeAdornmentDrawIndicatorOnly ? kThemeAdornmentDrawIndicatorOnly : adornment & kThemeAdornmentFocus;
    ThemeButtonKind across = kind;
    /* a push button's look goes by its height */
    if (kind == kThemePushButton || (kind == kThemePushButtonTexturedSmall && area != kLabelArea))
        across = bounds.size.height < 20 ? kThemePushButtonSmall : bounds.size.height < 21 ? kThemePushButtonNormal : kind;
    if (kind == kThemePopupButton && bounds.size.height < 18)
        across = kThemePopupButtonSmall;
    double x0, x1, y0, y1;
    if (!button_span(across, with, area, 0, bounds.size.width, &x0, &x1) ||
        !button_span(kind, with, area, 1, bounds.size.height, &y0, &y1)) {
        *out = CGRectZero;
        return false;
    }
    *out = CGRectMake(bounds.origin.x + x0, bounds.origin.y + y0, x1 - x0, y1 - y0);
    return true;
}

/* (for buttons read from right to left, only the drawing knows) */
static OSStatus
button_status(const HIThemeButtonDrawInfo *info)
{
    if (!ThemeButtonKindIsKnown(info->kind))
        return paramErr;
    bool sided = info->kind == kThemeCheckBox || info->kind == kThemeRadioButton || info->kind == kThemePopupButton ||
                 info->kind == kThemeCheckBoxSmall || info->kind == kThemePopupButtonNormal || info->kind == kThemePopupButtonSmall;
    return sided && info->adornment & kThemeAdornmentRightToLeft ? kNotSupported : noErr;
}

static OSStatus
button_bounds(const HIRect *bounds, const HIThemeButtonDrawInfo *info, int area, HIRect *out)
{
    if (!bounds || !info || !out)
        return paramErr;
    OSStatus status = button_status(info);
    if (status == noErr && info->kind == kThemeRadioButtonSmall && info->adornment & kThemeAdornmentRightToLeft)
        *out = CGRectZero; /* (that one says so differently) */
    else if (status == noErr)
        ThemeButtonArea(*bounds, info->kind, info->adornment, area, out);
    return status;
}

OSStatus
HIThemeGetButtonContentBounds(const HIRect *bounds, const HIThemeButtonDrawInfo *info, HIRect *out)
{
    return button_bounds(bounds, info, kContentArea, out);
}

OSStatus
HIThemeGetButtonBackgroundBounds(const HIRect *bounds, const HIThemeButtonDrawInfo *info, HIRect *out)
{
    return button_bounds(bounds, info, kBackgroundArea, out);
}

/* What can be clicked: the button, or a box, circle or triangle and the room for its title. */
OSStatus
HIThemeGetButtonShape(const HIRect *bounds, const HIThemeButtonDrawInfo *info, HIShapeRef *out)
{
    static const struct {
        signed char kind, radius; /* 0: square */
        bool title;
    } round[] = {{1, 4, 1},  {2, 9, 1},  {6, 0, 1},  {7, 4, 0},  {11, 9, 0}, {12, 9, 0}, {13, 3, 1}, {14, 7, 1}, {15, 2, 0}, {16, 2, 0},
                 {17, 2, 0}, {18, 2, 0}, {19, 0, 1}, {20, 5, 1}, {21, 2, 0}, {25, 7, 0}, {26, 7, 0}, {27, 4, 0}, {30, 2, 0}, {32, 3, 0}};
    CGRect area = CGRectZero;
    OSStatus status = button_bounds(bounds, info, kShapeArea, &area);
    if (!out)
        return paramErr;
    if (status == noErr && info->kind == kThemeBevelButtonInset)
        status = kNotSupported;
    if (status != noErr) {
        *out = HIShapeCreateEmpty();
        return status;
    }
    for (size_t i = 0; i < sizeof round / sizeof *round && !CGRectIsEmpty(area); i++) {
        if (round[i].kind != info->kind)
            continue;
        /* (the small round ones are square once there is room, or without their titles) */
        bool large = (info->kind == kThemePopupButtonMini && area.size.width < 20) ||
                     ((info->kind == kThemeRoundButton || info->kind == kThemeRoundButtonLarge) && area.size.height > 40);
        if (large || (!round[i].title && info->adornment & kThemeAdornmentDrawIndicatorOnly && info->kind != kThemeRoundButton &&
                      info->kind != kThemeRoundButtonLarge && info->kind < kThemePushButtonNormal))
            break;
        if (!round[i].title) {
            *out = ThemeRoundedShape(area, round[i].radius, 3);
            return noErr;
        }
        CGRect mark, title;
        ThemeButtonArea(*bounds, info->kind, kThemeAdornmentDrawIndicatorOnly, kShapeArea, &mark);
        if (info->adornment & kThemeAdornmentFocus)
            mark = CGRectInset(mark, -3, -3);
        HIMutableShapeRef shape =
            info->kind == kThemeDisclosureTriangle ? HIShapeCreateMutable() : ThemeRoundedShape(mark, round[i].radius, 3);
        for (int row = 0; info->kind == kThemeDisclosureTriangle && row < (int)mark.size.height; row++) {
            int from_end = MIN(row, (int)mark.size.height - 1 - row);
            add_rect(shape, mark.origin.x, mark.origin.y + row, MIN(2 * from_end + 1, mark.size.width), 1);
        }
        if (info->kind == kThemeDisclosureTriangle && info->value == kThemeDisclosureDown) /* (turned, it reaches a point further) */
            add_rect(shape, mark.origin.x - 1, mark.origin.y + floor(mark.size.height / 2), 1, 1);
        if (!(info->adornment & kThemeAdornmentDrawIndicatorOnly) && ThemeButtonArea(*bounds, info->kind, 0, kLabelArea, &title) &&
            title.size.width > 0) {
            /* the title's share runs to where the whole does */
            title.size.width = CGRectGetMaxX(area) - title.origin.x;
            if (info->adornment & kThemeAdornmentFocus)
                title = CGRectMake(title.origin.x - 3, title.origin.y - 3, title.size.width + 3, title.size.height + 6);
            HIShapeUnionWithRect(shape, &title);
        }
        *out = shape;
        return noErr;
    }
    bool shorter = (info->kind == kThemePushButton || info->kind == kThemePushButtonTexturedSmall) && bounds->size.height < 20;
    bool only = info->kind == kThemeArrowButton && info->adornment & kThemeAdornmentDrawIndicatorOnly;
    bool help = info->kind == kThemeRoundButtonHelp && area.size.width < 30;
    *out = shorter || only || help ? ThemeRoundedShape(area, help ? 10 : shorter ? 7 : 2, 3) : rect_shape(area);
    return noErr;
}

#pragma mark Tabs

static bool
tab_leads(HIThemeTabPosition p)
{
    return p == kHIThemeTabPositionFirst || p == kHIThemeTabPositionOnly;
}

/* A tab laps one point over the one before it. */
static CGRect
tab_rect(const HIRect *r, const HIThemeTabDrawInfo *info)
{
    CGRect tab = *r;
    HIThemeTabPosition position = info->version ? info->position : kHIThemeTabPositionOnly;
    if (tab_leads(position))
        return tab;
    if (info->direction == kThemeTabNorth || info->direction == kThemeTabSouth) {
        tab.origin.x -= 1;
        tab.size.width += 1;
    } else {
        tab.origin.y -= 1;
        tab.size.height += 1;
    }
    return tab;
}

OSStatus
HIThemeGetTabShape(const HIRect *r, const HIThemeTabDrawInfo *info, HIShapeRef *out)
{
    if (!r || !info || !out)
        return paramErr;
    *out = rect_shape(tab_rect(r, info));
    return noErr;
}

OSStatus
HIThemeGetTabDrawShape(const HIRect *r, const HIThemeTabDrawInfo *info, HIShapeRef *out)
{
    if (!r || !info || !out)
        return paramErr;
    *out = rect_shape(CGRectInset(tab_rect(r, info), -3, -3));
    return noErr;
}

OSStatus
HIThemeGetTabPaneDrawShape(const HIRect *r, ThemeTabDirection direction, HIThemeTabSize size, HIShapeRef *out)
{
    if (!r || !out)
        return paramErr;
    *out = rect_shape(CGRectMake(r->origin.x - 8, r->origin.y - 6, r->size.width + 17, r->size.height + 14));
    return noErr;
}

/* The pane without what the tabs cover of it. */
OSStatus
HIThemeGetTabPaneContentShape(const HIRect *r, ThemeTabDirection direction, HIThemeTabSize size, HIShapeRef *out)
{
    if (!r || !out)
        return paramErr;
    CGRect inside, tabs;
    static const CGRectEdge edges[] = {CGRectMinYEdge, CGRectMaxYEdge, CGRectMaxXEdge, CGRectMinXEdge};
    CGRectDivide(*r, &tabs, &inside, 10, edges[direction & 3]);
    *out = rect_shape(inside);
    return noErr;
}

#pragma mark Tracks

static CGRect
place(bool across, double along, double cross, double length, double thickness)
{
    return across ? CGRectMake(along, cross, length, thickness) : CGRectMake(cross, along, thickness, length);
}

/* The numbers of a track along its direction, which the questions about moving the thumb need. */
typedef struct {
    double start, length, cross, thickness;
    double range, fraction;
    double thumb; /* exactly how long */
    double travel, thumb_start;
    double whole_start, whole; /* of a slider, and what is around it */
    bool shows, backwards;
} Run;

static const struct {
    signed char family, size;
} kTracks[] = {{kBar, 0},    {kBar, 1},      {kSlider, 0},   {kProgress, 0}, {kProgress, 0}, {kRelevance, 0},
               {kSlider, 1}, {kProgress, 1}, {kProgress, 1}, {-1, 0},        {kSlider, 2}};

static Run
track_run(const HIThemeTrackDrawInfo *t)
{
    bool across = t->attributes & kThemeTrackHorizontal;
    Run r = {.start = across ? t->bounds.origin.x : t->bounds.origin.y,
             .length = across ? t->bounds.size.width : t->bounds.size.height,
             .cross = across ? t->bounds.origin.y : t->bounds.origin.x,
             .thickness = across ? t->bounds.size.height : t->bounds.size.width,
             .range = (double)t->max - t->min,
             .shows = t->attributes & kThemeTrackShowThumb,
             .backwards = t->attributes & kThemeTrackRightToLeft};
    double value = MAX(t->min, MIN(t->max, t->value));
    r.fraction = r.range > 0 ? (value - t->min) / r.range : 0;
    return r;
}

/* So far along a way (the other way round, what is left of it: halves then go down). */
static double
gone(const Run *r, double way)
{
    double at = round(r->fraction * way);
    return r->backwards ? way - at : at;
}

static bool
is_indeterminate(ThemeTrackKind kind)
{
    return kind == kThemeIndeterminateBarMedium || kind == kThemeIndeterminateBarLarge;
}

static const typeof(kSliderThumbs[0]) *
slider_thumb(const HIThemeTrackDrawInfo *t)
{
    int points = t->trackInfo.slider.thumbDir & 3, size = kTracks[t->kind].size;
    if (points == 3)
        points = 0;
    for (size_t i = 0; i < sizeof kSliderThumbs / sizeof *kSliderThumbs; i++)
        if (kSliderThumbs[i].size == size && kSliderThumbs[i].across == !!(t->attributes & kThemeTrackHorizontal) &&
            kSliderThumbs[i].points == points)
            return &kSliderThumbs[i];
    return NULL;
}

static Track
bar_track(const HIThemeTrackDrawInfo *t, Run *r)
{
    Track k = {.known = true, .across = t->attributes & kThemeTrackHorizontal, .family = kBar, .size = kTracks[t->kind].size};
    bool small = k.size;
    double thick = small ? 11 : 15, least = small ? 14 : 18, view = MAX(0, t->trackInfo.scrollbar.viewsize);
    /* the thumb is as large of the bar as what shows is of the whole */
    r->thumb = r->range + view > 0 ? r->length * view / (r->range + view) : r->length;
    double size = MAX(ceil(r->thumb), least);
    r->travel = r->length - size;
    r->thumb_start = round(r->fraction * r->travel);
    double seen = round(r->fraction * (r->travel - 1));
    if (r->backwards) { /* counted from the end, though of the thumb's start (which so stops short of the first values) */
        r->thumb_start = r->length - r->thumb_start;
        seen = MIN(r->length - 1 - seen, r->travel);
    }
    k.thumb = place(k.across, r->start + seen, r->cross, size, r->thickness);
    /* Aqua's arrows are gone, but the parts are still laid out around them: both at the end */
    double both = small ? 34 : 44,
           last = small      ? 13
                  : k.across ? 17
                             : 16,
           start = r->start + MIN(0, r->length - both), length = MAX(r->length, both);
    double end = start + length;
    k.whole = place(k.across, start, r->cross, length, k.across && !small ? MAX(r->thickness, thick) : thick);
    bool idle = t->enableState == kThemeTrackNothingToScroll;
    k.bounds = CGRectInset(place(k.across, start, r->cross, length, idle && k.across && !small ? r->thickness : thick), -1, 0);
    k.drag = t->bounds;
    if (t->attributes & kThemeTrackNoScrollBarArrows) {
        k.whole = k.bounds = CGRectZero;
        k.bounds = CGRectInset(CGRectZero, -1, 0);
        return k;
    }
    if (idle)
        return k;
    k.down = place(k.across, end - last, r->cross, last, thick);
    k.up = place(k.across, end - both, r->cross, both - last, thick);
    double from = r->start + 4, to = r->start + r->length - (small ? (k.across ? 24 : 23) : 30), room = to - from,
           smallest = small ? 20 : 26;
    if (room < smallest || !r->shows)
        return k;
    double on = MIN(room, MAX(smallest, r->range + view > 0 ? ceil(room * view / (r->range + view)) : room)), at = gone(r, room - on);
    k.before = place(k.across, from, r->cross, at, thick);
    k.on = place(k.across, from + at, r->cross, on, thick);
    k.after = place(k.across, from + at + on, r->cross, room - at - on, thick);
    return k;
}

static Track
slider_track(const HIThemeTrackDrawInfo *t, Run *r)
{
    /* how much shorter than the bounds the way of a round and of a pointed thumb is, and the ends of the whole */
    static const signed char shorter[3][2][2] = {{{16, 17}, {15, 15}}, {{12, 13}, {11, 11}}, {{12, 12}, {11, 11}}}, before[] = {2, 1, 0},
                             longer[3][2] = {{5, 4}, {3, 2}, {0, 0}};
    Track k = {.known = true, .across = t->attributes & kThemeTrackHorizontal, .family = kSlider, .size = kTracks[t->kind].size};
    const typeof(kSliderThumbs[0]) *thumb = slider_thumb(t);
    int points = thumb->points;
    const signed char *p = kSliderPlaces[k.size][k.across][points];
    r->travel = r->length - shorter[k.size][points != 0][k.across];
    r->thumb_start = gone(r, r->travel);
    /* the larger ones are centred; a mini one stays at the side it points from */
    double cross = r->cross + (k.size < 2 ? floor((r->thickness - 22) / 2) : points == 1 ? r->thickness - 22 : 0);
    double start = r->start - before[k.size], at = start + r->thumb_start, length = k.across ? thumb->width : thumb->height;
    double wide = k.across ? thumb->height : thumb->width, end = r->start + r->length;
    double from = start - (k.size == 2 && k.across && points == 2), whole = r->length + longer[k.size][k.across] + 2 * (start - from);
    k.on = r->shows ? place(k.across, at, cross + p[0], length, wide) : CGRectZero;
    k.thumb = CGRectInset(k.on, -1, 0);
    /* (at the ends, where the thumb reaches over the bounds, the lengths are taken as they come) */
    bool under = k.size == 2; /* (and beneath a mini thumb they go on for a point) */
    double over = start - from;
    k.before = place(k.across, r->start - over, cross + p[1], fabs(at - r->start) + under + over, p[2]);
    double past = at + length - (under && points);
    k.after = place(k.across, past, cross + p[1], fabs(end - past) + over, p[2]);
    r->travel += 2 * over;
    k.whole = place(k.across, from, cross + p[3], whole, p[4]);
    r->whole = whole;
    r->whole_start = from;
    if (r->shows && k.size < 2 && !points) /* and what the round ones cast is part of it */
        k.whole = CGRectUnion(k.whole, place(k.across, at, cross + p[3], length + (k.across ? 2 : 3) - k.size, p[4]));
    k.bounds = place(k.across, from - k.across, cross + p[5], whole + 2 * k.across, p[6]);
    k.drag = CGRectInset(place(k.across, from, cross + p[1], whole, p[2]), -1, 0);
    return k;
}

static Track
progress_track(const HIThemeTrackDrawInfo *t, Run *r)
{
    Track k = {
        .known = true, .across = t->attributes & kThemeTrackHorizontal, .family = kTracks[t->kind].family, .size = kTracks[t->kind].size};
    CGRect b = t->bounds;
    CGFloat x = b.origin.x, y = b.origin.y;
    if (k.family == kRelevance) {
        k.whole = b;
        k.bounds = k.drag = CGRectInset(b, -1, 0);
        r->travel = b.size.width; /* (across, whichever way it stands) */
        return k;
    }
    bool large = k.size;
    double thick = large ? 20 : 12, more = large ? 2 : 0;
    k.whole = place(k.across, r->start, r->cross, r->length + more, thick);
    k.whole.origin = CGPointMake(x - large, y + 1);
    k.bounds = CGRectOffset(CGRectInset(k.whole, -1, 0), 0, -1);
    k.drag = is_indeterminate(t->kind) ? CGRectInset(CGRectZero, -1, 0)
             : k.across                ? CGRectMake(x, y + 1, r->length, large ? 16 : 10)
                                       : CGRectMake(x, y + 1, large ? 18 : 12, r->length - 2);
    r->travel = is_indeterminate(t->kind) ? 0 : r->length - 2;
    return k;
}

static Track
track_and_run(const HIThemeTrackDrawInfo *t, Run *r)
{
    *r = (Run){0};
    if (t->kind >= sizeof kTracks / sizeof *kTracks || kTracks[t->kind].family < 0)
        return (Track){0};
    *r = track_run(t);
    switch (kTracks[t->kind].family) {
    case kBar:
        return bar_track(t, r);
    case kSlider:
        return slider_track(t, r);
    default:
        return progress_track(t, r);
    }
}

Track
ThemeTrack(const HIThemeTrackDrawInfo *info)
{
    Run r;
    return track_and_run(info, &r);
}

OSStatus
HIThemeGetTrackBounds(const HIThemeTrackDrawInfo *info, HIRect *out)
{
    if (!info || !out)
        return paramErr;
    Track t = ThemeTrack(info);
    if (!t.known)
        return paramErr;
    *out = t.bounds;
    return noErr;
}

OSStatus
HIThemeGetTrackDragRect(const HIThemeTrackDrawInfo *info, HIRect *out)
{
    if (!info || !out)
        return paramErr;
    Track t = ThemeTrack(info);
    *out = t.known ? t.drag : CGRectInset(info->bounds, -1, 0);
    if (!t.known)
        return paramErr;
    return noErr;
}

OSStatus
HIThemeGetTrackThumbShape(const HIThemeTrackDrawInfo *info, HIShapeRef *out)
{
    if (!info || !out)
        return paramErr;
    Track t = ThemeTrack(info);
    if (!t.known) {
        *out = HIShapeCreateEmpty();
        return paramErr;
    }
    if (t.family != kSlider) {
        *out = rect_shape(CGRectIsEmpty(t.thumb) ? CGRectInset(CGRectZero, -1, 0) : t.thumb);
        return noErr;
    }
    const typeof(kSliderThumbs[0]) *thumb = slider_thumb(info);
    HIMutableShapeRef shape = HIShapeCreateMutable();
    for (size_t i = 0; i < sizeof thumb->shape / sizeof *thumb->shape && thumb->shape[i][2]; i++) {
        const signed char *r = thumb->shape[i];
        add_rect(shape, t.on.origin.x + r[0], t.on.origin.y + r[1], r[2], r[3]);
    }
    *out = shape;
    return noErr;
}

OSStatus
HIThemeGetTrackPartBounds(const HIThemeTrackDrawInfo *info, ControlPartCode part, HIRect *out)
{
    if (!info || !out)
        return paramErr;
    Track t = ThemeTrack(info);
    if (!t.known)
        return paramErr;
    switch (part) {
    case kUpButton:
        *out = t.up;
        break;
    case kDownButton:
        *out = t.down;
        break;
    case kPageUp:
        *out = t.before;
        break;
    case kPageDown:
        *out = t.after;
        break;
    case kThumb:
        *out = t.on;
        break;
    case 28:
    case 29:
        *out = CGRectZero;
        break;
    default:
        *out = t.whole;
        break;
    }
    return noErr;
}

/* (only scroll bars have parts to count) */
OSStatus
HIThemeGetTrackParts(const HIThemeTrackDrawInfo *info, UInt32 *count, UInt32 most, ControlPartCode *parts)
{
    static const ControlPartCode bar[] = {kPageUp, kThumb, kPageDown, kUpButton, kDownButton};
    if (!info)
        return paramErr;
    Track t = ThemeTrack(info);
    if (!t.known)
        return paramErr;
    UInt32 n = t.family == kBar ? sizeof bar / sizeof *bar : 0;
    if (count)
        *count = n;
    for (UInt32 i = 0; parts && i < MIN(n, most); i++)
        parts[i] = bar[i];
    return t.family == kBar ? noErr : paramErr;
}

Boolean
HIThemeHitTestTrack(const HIThemeTrackDrawInfo *info, const HIPoint *point, ControlPartCode *out)
{
    if (!info || !point)
        return false;
    Run r;
    Track t = track_and_run(info, &r);
    ControlPartCode part = 0;
    /* (a scroll bar can be clicked although it is disabled) */
    bool live =
        t.known && r.shows && (info->enableState == kThemeTrackActive || (t.family == kBar && info->enableState == kThemeTrackDisabled));
    if (t.family == kSlider && live) {
        const typeof(kSliderThumbs[0]) *thumb = slider_thumb(info);
        bool lower = t.size == 2 && !t.across && !thumb->points; /* (that one is hit a point lower than it is) */
        int row = (int)floor(point->y - t.on.origin.y) - lower, column = (int)floor(point->x - t.on.origin.x);
        for (size_t i = 0; i < sizeof thumb->hits / sizeof *thumb->hits; i++)
            if (thumb->hits[i][2] && thumb->hits[i][0] == row && column >= thumb->hits[i][1] && column <= thumb->hits[i][2])
                part = kThumb;
        if (!part)
            part = CGRectContainsPoint(r.backwards ? t.after : t.before, *point)   ? kPageUp
                   : CGRectContainsPoint(r.backwards ? t.before : t.after, *point) ? kPageDown
                                                                                   : 0;
    } else if (t.family == kBar && live && CGRectContainsPoint(info->bounds, *point)) {
        /* where the thumb is seen, not where the arrows would leave it */
        double length = MAX(r.thumb, t.size ? 16 : 20),
               start = round((r.backwards ? 1 - r.fraction : r.fraction) * (r.length - round(length)));
        double at = (t.across ? point->x : point->y) - r.start;
        part = at < start ? kPageUp : at < start + round(length) ? kThumb : kPageDown;
    }
    if (part && out)
        *out = part;
    return part != 0;
}

/* How far along its way the thumb would be if moved by an offset. */
OSStatus
HIThemeGetTrackThumbPositionFromOffset(const HIThemeTrackDrawInfo *info, const HIPoint *offset, CGFloat *out)
{
    if (!info || !offset || !out)
        return paramErr;
    Run r;
    Track t = track_and_run(info, &r);
    if (!t.known || is_indeterminate(info->kind)) {
        *out = 0;
        return t.known ? noErr : paramErr;
    }
    bool across = t.across || t.family == kRelevance;
    double at = t.family == kBar || t.family == kSlider ? r.thumb_start : gone(&r, r.travel);
    double most = t.family == kBar ? r.length : r.travel;
    *out = MAX(0, MIN(most, at + (across ? offset->x : offset->y)));
    return noErr;
}

OSStatus
HIThemeGetTrackThumbPositionFromBounds(const HIThemeTrackDrawInfo *info, const HIRect *thumb, CGFloat *out)
{
    if (!info || !thumb || !out)
        return paramErr;
    Run r;
    Track t = track_and_run(info, &r);
    *out = 0;
    if (!t.known)
        return paramErr;
    double start = t.family == kSlider ? r.whole_start : r.start, way = t.family == kSlider ? r.whole : r.length;
    bool across = t.across || t.family == kRelevance;
    if (t.family == kProgress || t.family == kRelevance) { /* (along what it can be dragged in, which starts a point earlier across) */
        start = across ? t.drag.origin.x + 1 : t.drag.origin.y;
        way = r.travel;
    }
    double at = (across ? thumb->origin.x : thumb->origin.y) - start;
    *out = at < 0 ? 0 : MIN(way - (across ? thumb->size.width : thumb->size.height), at);
    return noErr;
}

/* The value the thumb would mean there. */
OSStatus
HIThemeGetTrackLiveValue(const HIThemeTrackDrawInfo *info, CGFloat position, SInt32 *out)
{
    if (!info || !out)
        return paramErr;
    Run r;
    Track t = track_and_run(info, &r);
    *out = info->value;
    if (!t.known)
        return paramErr;
    double way = r.travel - 2;
    if (way <= 0)
        return noErr;
    if (t.family == kBar && position > r.length - MAX(r.thumb, t.size ? 14 : 18))
        return paramErr;
    double value = info->min + round(position / way * r.range);
    if (r.backwards)
        value = info->max - round(position / way * r.range);
    *out = (SInt32)MAX(info->min, MIN(info->max, value));
    return noErr;
}

OSStatus
HIThemeGetScrollBarTrackRect(const HIRect *bounds, const HIScrollBarTrackInfo *info, Boolean across, HIRect *out)
{
    if (!bounds || !info || !out)
        return paramErr;
    *out = *bounds; /* (there are no arrows to leave room for) */
    return noErr;
}

/* There are no arrows to hit. */
Boolean
HIThemeHitTestScrollBarArrows(const HIRect *bounds, const HIScrollBarTrackInfo *info, Boolean across, const HIPoint *point, HIRect *out,
                              ControlPartCode *part)
{
    if (bounds && info && out)
        HIThemeGetScrollBarTrackRect(bounds, info, across, out);
    return false;
}

#pragma mark Windows

/* A rectangle less so many points at each side of its rows, from the top down and the same (or other rows) from the
 * bottom up. */
static HIMutableShapeRef
carved(CGRect r, const signed char *top, int tops, const signed char *bottom, int bottoms)
{
    HIMutableShapeRef shape = HIShapeCreateMutable();
    for (int i = 0; i < tops; i++)
        add_rect(shape, r.origin.x + top[i], r.origin.y + i, r.size.width - 2 * top[i], 1);
    for (int i = 0; i < bottoms; i++)
        add_rect(shape, r.origin.x + bottom[i], CGRectGetMaxY(r) - 1 - i, r.size.width - 2 * bottom[i], 1);
    add_rect(shape, r.origin.x, r.origin.y + tops, r.size.width, r.size.height - tops - bottoms);
    return shape;
}

/* A title in the middle, but not over what is at the ends. */
static void
place_title(double *start, double *length, double from, double to, double at, double whole)
{
    *length = MIN(*length, whole);
    *start = MAX(at + floor((whole - *length) / 2), from);
    *length = MAX(0, MIN(*length, to - *start));
}

Frame
ThemeFrame(CGRect c, ThemeWindowType type, ThemeWindowAttributes has, CGFloat title_height, CGFloat title_width)
{
    Frame f = {.known = true, .frame = c};
    double left = c.origin.x, top = c.origin.y, right = CGRectGetMaxX(c), bottom = CGRectGetMaxY(c), start, length = title_width;
    bool close = has & kThemeWindowHasCloseBox, zoom = has & kThemeWindowHasFullZoom, collapse = has & kThemeWindowHasCollapseBox;
    bool titled = has & kThemeWindowHasTitleText, grows = has & kThemeWindowHasGrow, dirty = has & kThemeWindowHasDirty;
    switch (type) {
    case kThemeDocumentWindow:
        f.corner = 1;
        f.bar = CGRectMake(left, top - 22, c.size.width, 22);
        f.frame = CGRectUnion(c, f.bar);
        /* (the places are there without the buttons) */
        f.close = CGRectMake(left + 6, top - 20, 19, close && !dirty ? 18 : 19);
        f.zoom = CGRectMake(left + 50, top - 20, 19, zoom ? 18 : 19);
        f.collapse = CGRectMake(left + 28, top - 20, 19, collapse ? 18 : 19);
        if (has & kThemeWindowHasToolbarButton)
            f.toolbar = CGRectMake(right - 31, top - 19, 26, 15);
        if (titled) {
            place_title(&start, &length, left + 75, right - 31, left, c.size.width);
            f.title = CGRectMake(start, top - 22, length, 22);
        }
        length = title_width;
        place_title(&start, &length, left + 66, right - 32, left, c.size.width);
        f.label = CGRectMake(start, top - 21, length, 21);
        if (grows)
            f.grow = CGRectMake(right - 15, bottom - 15, 15, 15);
        break;
    case kThemeMovableDialogWindow:
    case kThemeMovableAlertWindow:
        f.corner = 1;
        f.bar = CGRectMake(left - 4, top - 22, c.size.width + 8, 22);
        f.frame = CGRectMake(left - 4, top - 22, c.size.width + 8, c.size.height + 22);
        if (titled) {
            place_title(&start, &length, left, right, left, c.size.width);
            f.title = f.label = CGRectMake(start, top - 21, length, 21);
        }
        if (grows && type == kThemeMovableDialogWindow)
            f.grow = CGRectMake(right + 4 - 15, bottom - 15, 15, 15);
        break;
    case kThemeDialogWindow:
        break;
    case kThemeAlertWindow:
    case kThemeSheetWindow:
        if (titled)
            f.title = f.label = CGRectMake(left, top, c.size.width, 27);
        if (grows)
            f.grow = CGRectMake(right - 12, bottom - 12, 11, 11);
        break;
    case kThemeUtilityWindow:
    case kThemeUtilitySideWindow: {
        double thick = titled ? 16 : 12;
        f.small = true;
        if (grows)
            f.grow = CGRectMake(right - 10, bottom - 10, 9, 9);
        if (type == kThemeUtilityWindow) {
            f.bar = CGRectMake(left, top - thick, c.size.width, thick);
            double y = f.bar.origin.y;
            if (close)
                f.close = dirty ? CGRectMake(left + 5, y + 1, 13, 14) : CGRectMake(left + 6, y + 2, 11, 12);
            if (zoom)
                f.zoom = CGRectMake(left + 42, y + 2, 11, 12);
            if (collapse)
                f.collapse = CGRectMake(left + 24, y + 2, 11, 12);
            if (has & kThemeWindowHasToolbarButton)
                f.toolbar = CGRectMake(right - 24, y + 3, 19, 10);
            if (titled) {
                place_title(&start, &length, left + 59, right - 5, left, c.size.width);
                f.title = f.label = CGRectMake(start, y, length, thick);
            }
        } else {
            f.bar = CGRectMake(left - thick, top, thick, c.size.height);
            double x = f.bar.origin.x;
            if (close)
                f.close = dirty ? CGRectMake(x + 1, top + 4, 13, 14) : CGRectMake(x + 2, top + 5, 11, 12);
            if (zoom)
                f.zoom = CGRectMake(x + 2, top + 41, 11, 12);
            if (collapse)
                f.collapse = CGRectMake(x + 2, top + 23, 11, 12);
            if (titled) {
                place_title(&start, &length, close || zoom || collapse ? top + 59 : top, bottom - 4, top, c.size.height);
                f.title = f.label = length > 0 ? CGRectMake(x, start, thick, length) : CGRectZero;
            }
        }
        f.frame = CGRectUnion(c, f.bar);
        break;
    }
    case kThemeDrawerWindow:
        f.frame = CGRectMake(left - 8, top - 14, c.size.width + 16, c.size.height + 22);
        break;
    default:
        f.known = false;
    }
    if (f.title.size.width <= 0)
        f.title = CGRectZero;
    return f;
}

static const signed char kFrameCorner[] = {4, 2, 1, 1}, kDrawerCorner[] = {3, 2, 1};

/* A window's button: a circle, or in utility windows a small round square. */
static HIShapeRef
window_button(CGRect r, const Frame *f)
{
    static const signed char circle[] = {6, 4, 3, 2, 1, 1}, small[] = {2, 1}, pill[] = {5, 3, 2, 1, 1}, one[] = {1};
    if (CGRectIsEmpty(r))
        return HIShapeCreateEmpty();
    if (CGRectEqualToRect(r, f->toolbar))
        return f->small ? carved(r, one, 1, NULL, 0) : carved(r, pill, 5, pill, 5);
    if (!f->small)
        return carved(r, circle, 6, circle + (r.size.height < 19), r.size.height < 19 ? 5 : 6);
    return r.size.width == 13 ? rect_shape(r) : (HIShapeRef)carved(r, small, 2, small, 2);
}

/* The corner a window is resized by: a square, or in windows without a frame there, a corner cut slantwise (in sheets,
 * three lines of it). */
static HIShapeRef
grow_shape(CGRect r)
{
    if (r.size.width >= 15 || CGRectIsEmpty(r))
        return rect_shape(r);
    int size = (int)r.size.width;
    HIMutableShapeRef shape = HIShapeCreateMutable();
    for (int row = 0; row < size; row++)
        for (int x = size - 1 - row, step = size == 11 ? 4 : size + 1; x < size; x += step)
            add_rect(shape, r.origin.x + x, r.origin.y + row, MIN(size - x, step - 1), 1);
    return shape;
}

static HIMutableShapeRef
frame_shape(const Frame *f, ThemeWindowType type)
{
    if (type == kThemeDrawerWindow)
        return carved(f->frame, kDrawerCorner, 3, kDrawerCorner, 3);
    return f->corner ? carved(f->frame, kFrameCorner, 4, NULL, 0) : HIShapeCreateMutableWithRect(&f->frame);
}

OSStatus
HIThemeGetWindowShape(const HIRect *content, const HIThemeWindowDrawInfo *info, WindowRegionCode region, HIShapeRef *out)
{
    if (!content || !info || !out)
        return paramErr;
    Frame f = ThemeFrame(*content, info->windowType, info->attributes, info->titleHeight, info->titleWidth);
    if (!f.known) {
        *out = HIShapeCreateEmpty();
        return paramErr;
    }
    CGRect inside = *content;
    if (info->windowType == kThemeMovableDialogWindow) /* its sides are part of what it shows */
        inside = CGRectInset(inside, -4, 0);
    switch (region) {
    case kWindowTitleBarRgn:
    case kWindowDragRgn: {
        HIMutableShapeRef bar = f.corner ? carved(f.bar, kFrameCorner, 4, NULL, 0) : HIShapeCreateMutableWithRect(&f.bar);
        if (region == kWindowDragRgn && info->windowType == kThemeMovableAlertWindow) { /* and by its sides */
            add_rect(bar, f.frame.origin.x, inside.origin.y, 4, inside.size.height);
            add_rect(bar, CGRectGetMaxX(inside), inside.origin.y, 4, inside.size.height);
        }
        *out = bar;
        return noErr;
    }
    case kWindowTitleTextRgn:
        *out = rect_shape(f.title);
        return noErr;
    case kWindowCloseBoxRgn:
    case kWindowUpdateRgn:
        *out = window_button(f.close, &f);
        return noErr;
    case kWindowZoomBoxRgn:
        *out = window_button(f.zoom, &f);
        return noErr;
    case kWindowCollapseBoxRgn:
        *out = window_button(f.collapse, &f);
        return noErr;
    case kWindowToolbarButtonRgn:
        *out = window_button(f.toolbar, &f);
        return noErr;
    case kWindowGrowRgn:
        *out = grow_shape(f.grow);
        return noErr;
    case kWindowTitleProxyIconRgn:
    case kWindowStructureRgn:
    case 40:
        *out = frame_shape(&f, info->windowType);
        return noErr;
    case kWindowContentRgn: {
        HIMutableShapeRef shape = HIShapeCreateMutableWithRect(&inside);
        if (!CGRectIsEmpty(f.grow)) {
            HIShapeRef grow = grow_shape(f.grow);
            HIShapeDifference(shape, grow, shape);
            CFRelease(grow);
        }
        if (info->windowType == kThemeAlertWindow || info->windowType == kThemeSheetWindow) {
            HIShapeRef title = rect_shape(f.title);
            if (!CGRectIsEmpty(f.title))
                HIShapeDifference(shape, title, shape);
            CFRelease(title);
        }
        *out = shape;
        return noErr;
    }
    default:
        *out = HIShapeCreateEmpty();
        return region == kWindowOpaqueRgn || region == 39 ? errWindowRegionCodeInvalid : noErr;
    }
}

Boolean
HIThemeGetWindowRegionHit(const HIRect *content, const HIThemeWindowDrawInfo *info, const HIPoint *point, WindowRegionCode *out)
{
    if (!content || !info || !point)
        return false;
    static const struct {
        short region;
        ThemeWindowAttributes needs;
    } order[] = {{kWindowCloseBoxRgn, kThemeWindowHasCloseBox},
                 {kWindowZoomBoxRgn, kThemeWindowHasFullZoom},
                 {kWindowCollapseBoxRgn, kThemeWindowHasCollapseBox},
                 {kWindowToolbarButtonRgn, kThemeWindowHasToolbarButton},
                 {kWindowTitleTextRgn, 0},
                 {kWindowGrowRgn, 0},
                 {kWindowContentRgn, 0},
                 {kWindowDragRgn, 0},
                 {kWindowStructureRgn, 0}};
    Frame f = ThemeFrame(*content, info->windowType, info->attributes, info->titleHeight, info->titleWidth);
    for (size_t i = 0; f.known && i < sizeof order / sizeof *order; i++) {
        HIShapeRef shape = NULL;
        OSStatus status = HIThemeGetWindowShape(content, info, order[i].region, &shape);
        /* (the bar's round corners are clicked like the rest of it, and its buttons in all its height) */
        CGRect box = CGRectZero;
        if (status == noErr)
            HIShapeGetBounds(shape, &box);
        if (i < 3 && !CGRectIsEmpty(box) && info->windowType == kThemeUtilitySideWindow)
            box = CGRectMake(f.bar.origin.x, box.origin.y - 1, f.bar.size.width, box.size.height + 1);
        else if (i < 3 && !CGRectIsEmpty(box))
            box = CGRectMake(box.origin.x, f.bar.origin.y, box.size.width, f.bar.size.height);
        if (i == 3 && f.small)
            box = CGRectInset(box, 2, 0);
        bool exact = order[i].region == kWindowStructureRgn;
        bool hit = CGRectContainsPoint(box, *point) && (!exact || HIShapeContainsPoint(shape, point));
        if (hit && order[i].region == kWindowGrowRgn && !HIShapeIsRectangular(shape)) /* all that the cut corner's lines are drawn across */
            hit = floor(point->x - box.origin.x) + floor(point->y - box.origin.y) >= box.size.width - 1;
        if (shape)
            CFRelease(shape);
        if (!hit)
            continue;
        if (out) /* (where a button would be, there is only the window) */
            *out = !order[i].needs || info->attributes & order[i].needs ? order[i].region : kWindowStructureRgn;
        return true;
    }
    return false;
}

OSStatus
HIThemeGetGrowBoxBounds(const HIPoint *origin, const HIThemeGrowBoxDrawInfo *info, HIRect *out)
{
    if (!origin || !info || !out)
        return paramErr;
    bool left = info->direction & kThemeGrowLeft, small = info->size == kHIThemeGrowBoxSizeSmall;
    double size = info->kind == kHIThemeGrowBoxKindNormal ? (small ? (left ? 14 : 11) : 15) : small || left ? 0 : 16;
    *out = CGRectMake(origin->x, origin->y, size, size);
    return size ? noErr : kNotSupported;
}

#pragma mark Menus

/* A menu's background goes five points beyond its items above and below, with round corners. */
OSStatus
HIThemeGetMenuBackgroundShape(const HIRect *menu, const HIThemeMenuDrawInfo *info, HIShapeRef *out)
{
    static const signed char corner[] = {7, 5, 4, 3, 2, 1, 1};
    if (!menu || !info || !out)
        return paramErr;
    *out = carved(CGRectInset(*menu, 0, -5), corner, 7, corner, 7);
    return noErr;
}
