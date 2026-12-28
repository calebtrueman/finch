// SPDX-License-Identifier: MIT OR Apache-2.0
/*
 * HITheme's drawing. Controls are drawn by AppKit's cells, so that they look as the theme has them in every program;
 * AppKit is found when something is first drawn (it is not a part of Carbon, and most who load Carbon draw nothing).
 * What AppKit has no cell for, and the parts of windows and menus, is drawn here in AppKit's colours.
 */
#import "HIThemeInternal.h"
#import <AppKit/AppKit.h>
#import <dlfcn.h>
#import <objc/runtime.h>

enum { kNotSupported = -192 };

/* (NSApp's framework is not linked: a class by its name) */
#define CLASS(name) ((Class)objc_lookUpClass(#name))

/* cells draw without a view, whatever the header says */
#define kNoView ((NSView *_Nonnull)nil)

static bool
have_appkit(void)
{
    static bool have;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      have = CLASS(NSButtonCell) || dlopen("/System/Library/Frameworks/AppKit.framework/Versions/C/AppKit", RTLD_LAZY | RTLD_LOCAL);
      have = have && CLASS(NSButtonCell);
    });
    return have;
}

/* Runs drawing with `r` where it is and upright, y growing downwards, whichever way the context runs. */
static void
draw(CGContextRef cg, CGRect r, HIThemeOrientation orientation, void (^drawing)(void))
{
    if (!have_appkit())
        return;
    @autoreleasepool {
        CGContextSaveGState(cg);
        if (orientation == kHIThemeOrientationInverted) {
            CGContextTranslateCTM(cg, 0, 2 * r.origin.y + r.size.height);
            CGContextScaleCTM(cg, 1, -1);
        }
        Class graphics = CLASS(NSGraphicsContext);
        NSGraphicsContext *was = [graphics currentContext];
        [graphics setCurrentContext:[graphics graphicsContextWithCGContext:cg flipped:YES]];
        drawing();
        [graphics setCurrentContext:was];
        CGContextRestoreGState(cg);
    }
}

static CGRect
turned(CGRect part, CGRect in, HIThemeOrientation orientation)
{
    if (orientation == kHIThemeOrientationInverted)
        part.origin.y = 2 * in.origin.y + in.size.height - CGRectGetMaxY(part);
    return part;
}

#define COLOR(name) ((NSColor *)[(id)CLASS(NSColor) name])

/* The theme is always the light one, so its greys are given as they are. */
static NSColor *
gray(int level)
{
    return [CLASS(NSColor) colorWithSRGBRed:level / 255.0 green:level / 255.0 blue:level / 255.0 alpha:1];
}

static void
fill(CGRect r, NSColor *color)
{
    CGContextRef cg = [[CLASS(NSGraphicsContext) currentContext] CGContext];
    CGContextSetFillColorWithColor(cg, color.CGColor);
    CGContextFillRect(cg, r);
}

static void
fill_round(CGRect r, CGFloat radius, NSColor *color)
{
    CGContextRef cg = [[CLASS(NSGraphicsContext) currentContext] CGContext];
    CGPathRef path = CGPathCreateWithRoundedRect(r, radius, radius, NULL);
    CGContextSetFillColorWithColor(cg, color.CGColor);
    CGContextAddPath(cg, path);
    CGContextFillPath(cg);
    CGPathRelease(path);
}

static void
fill_shape(HIShapeRef shape, NSColor *color)
{
    CGContextRef cg = [[CLASS(NSGraphicsContext) currentContext] CGContext];
    CGContextSetFillColorWithColor(cg, color.CGColor);
    HIShapeReplacePathInCGContext(shape, cg);
    CGContextFillPath(cg);
}

/* A border of one point just inside. */
static void
edge(CGRect r, NSColor *color)
{
    CGContextRef cg = [[CLASS(NSGraphicsContext) currentContext] CGContext];
    CGContextSetStrokeColorWithColor(cg, color.CGColor);
    CGContextStrokeRectWithWidth(cg, CGRectInset(r, 0.5, 0.5), 1);
}

static bool
is_dimmed(ThemeDrawState state)
{
    return state == kThemeStateUnavailable || state == kThemeStateUnavailableInactive;
}

#pragma mark Focus

/* Core Graphics' own focus ring, as AppKit's drawing has it. */
typedef struct {
    unsigned int version;
    int tint, ordering;
    CGFloat alpha, radius, threshold;
    CGRect bounds;
    int accumulate;
} FocusRing;
typedef struct CGStyle *CGStyleRef;
extern CGStyleRef CGStyleCreateFocusRingWithColor(const FocusRing *ring, CGColorRef color);
extern void CGContextSetStyle(CGContextRef cg, CGStyleRef style);
extern void CGStyleRelease(CGStyleRef style);

/* What is drawn until the end is given one ring around all of it (above it, below it, or instead of it). */
OSStatus
HIThemeBeginFocus(CGContextRef cg, HIThemeFocusRing which, void *reserved)
{
    if (!cg || which > kHIThemeFocusRingBelow)
        return paramErr;
    static const int ordering[] = {0 /* only */, 2 /* above */, 1 /* below */};
    static const CGFloat ink[] = {0x3b / 255.0, 0x99 / 255.0, 0xfc / 255.0, 1};
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGColorRef color = CGColorCreate(space, ink);
    CGColorSpaceRelease(space);
    CGStyleRef style = CGStyleCreateFocusRingWithColor(&(FocusRing){0, 0, ordering[which], 0.5, 2, 0.1, CGRectZero, -1}, color);
    CGColorRelease(color);
    CGContextSaveGState(cg);
    CGContextSetStyle(cg, style);
    CGStyleRelease(style);
    CGContextBeginTransparencyLayer(cg, NULL);
    return noErr;
}

OSStatus
HIThemeEndFocus(CGContextRef cg)
{
    if (!cg)
        return paramErr;
    CGContextEndTransparencyLayer(cg);
    CGContextRestoreGState(cg);
    return noErr;
}

/* Draws, with a ring around it if it has the focus. */
static void
ringed(CGContextRef cg, bool focus, void (^drawing)(void))
{
    focus = focus && HIThemeBeginFocus(cg, kHIThemeFocusRingAbove, NULL) == noErr;
    drawing();
    if (focus)
        HIThemeEndFocus(cg);
}

OSStatus
HIThemeDrawFocusRect(const HIRect *r, Boolean focus, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!r || !cg)
        return paramErr;
    if (!focus)
        return noErr;
    HIThemeBeginFocus(cg, kHIThemeFocusRingOnly, NULL);
    CGContextSetGrayFillColor(cg, 0, 1);
    CGContextFillRect(cg, CGRectInset(*r, -1, -1));
    return HIThemeEndFocus(cg);
}

#pragma mark Buttons

/* An arrow head as pop-up buttons have it. */
static void
draw_arrow(CGRect r, ThemeArrowOrientation points, NSColor *color)
{
    CGContextRef cg = [[CLASS(NSGraphicsContext) currentContext] CGContext];
    CGFloat x0 = r.origin.x, y0 = r.origin.y, x1 = CGRectGetMaxX(r), y1 = CGRectGetMaxY(r), x = CGRectGetMidX(r), y = CGRectGetMidY(r);
    CGPoint corners[4][3] = {
        {{x1, y0}, {x1, y1}, {x0, y}}, {{x0, y0}, {x1, y0}, {x, y1}}, {{x0, y0}, {x0, y1}, {x1, y}}, {{x0, y1}, {x1, y1}, {x, y0}}};
    CGContextSetFillColorWithColor(cg, color.CGColor);
    CGContextAddLines(cg, corners[points & 3], 3);
    CGContextFillPath(cg);
}

/* The arrows a button may have on it by its adornment. */
static void
draw_button_arrows(CGRect r, ThemeButtonAdornment adornment, NSColor *color)
{
    CGFloat x = floor(CGRectGetMidX(r)), y = floor(CGRectGetMidY(r));
    if (adornment & kThemeAdornmentArrowDoubleArrow) {
        draw_arrow(CGRectMake(x - 3, y - 4, 5, 3), kThemeArrowUp, color);
        draw_arrow(CGRectMake(x - 3, y + 1, 5, 3), kThemeArrowDown, color);
    } else if (adornment & kThemeAdornmentArrowLeftArrow)
        draw_arrow(CGRectMake(x - 2, y - 3, 4, 7), kThemeArrowLeft, color);
    else if (adornment & kThemeAdornmentArrowRightArrow)
        draw_arrow(CGRectMake(x - 2, y - 3, 4, 7), kThemeArrowRight, color);
    else if (adornment & kThemeAdornmentArrowUpArrow)
        draw_arrow(CGRectMake(x - 4, y - 2, 7, 4), kThemeArrowUp, color);
    else if (adornment & kThemeAdornmentArrowDownArrow)
        draw_arrow(CGRectMake(x - 4, y - 2, 7, 4), kThemeArrowDown, color);
}

static NSButtonCell *
button_cell(NSButtonType type, NSBezelStyle bezel, NSControlSize size)
{
    NSButtonCell *cell = [[[CLASS(NSButtonCell) alloc] initTextCell:@""] autorelease];
    [cell setButtonType:type];
    if (bezel) {
        [cell setBezelStyle:bezel];
        [cell setBordered:YES];
    }
    [cell setControlSize:size];
    return cell;
}

static CGRect
centred(CGRect r, CGFloat width, CGFloat height)
{
    return CGRectMake(r.origin.x + floor((r.size.width - width) / 2), r.origin.y + floor((r.size.height - height) / 2), width, height);
}

static void
draw_button(CGContextRef cg, CGRect r, const HIThemeButtonDrawInfo *info)
{
    static const NSBezelStyle kTall = NSBezelStyleFlexiblePush;
    CGFloat height = r.size.height;
    NSCell *cell = nil;
    CGRect at = r;
    ThemeButtonKind kind = info->kind;
    if (kind == kThemePushButton || kind == kThemePushButtonTexturedSmall)
        kind = height < 20 ? kThemePushButtonSmall : height < 21 ? kThemePushButtonNormal : kind;
    switch (kind) {
    case kThemePushButton:
        cell = button_cell(NSButtonTypeMomentaryPushIn, kTall, NSControlSizeRegular);
        break;
    case kThemePushButtonNormal:
    case kThemePushButtonSmall:
    case kThemePushButtonMini: {
        NSControlSize size = kind == kThemePushButtonNormal  ? NSControlSizeRegular
                             : kind == kThemePushButtonSmall ? NSControlSizeSmall
                                                             : NSControlSizeMini;
        cell = button_cell(NSButtonTypeMomentaryPushIn, NSBezelStylePush, size);
        at.size.height = size == NSControlSizeRegular ? 20 : size == NSControlSizeSmall ? 17 : 14;
        at = CGRectInset(at, -1, -1);
        break;
    }
    case kThemeCheckBox:
    case kThemeCheckBoxSmall:
    case kThemeCheckBoxMini:
    case kThemeRadioButton:
    case kThemeRadioButtonSmall:
    case kThemeRadioButtonMini: {
        bool box = kind == kThemeCheckBox || kind == kThemeCheckBoxSmall || kind == kThemeCheckBoxMini;
        NSControlSize size = kind == kThemeCheckBox || kind == kThemeRadioButton             ? NSControlSizeRegular
                             : kind == kThemeCheckBoxSmall || kind == kThemeRadioButtonSmall ? NSControlSizeSmall
                                                                                             : NSControlSizeMini;
        cell = button_cell(box ? NSButtonTypeSwitch : NSButtonTypeRadio, 0, size);
        [(NSButtonCell *)cell setAllowsMixedState:YES];
        if (info->adornment & kThemeAdornmentRightToLeft)
            at.origin.x = CGRectGetMaxX(r) - 18;
        at.size.width = 18;
        break;
    }
    case kThemeBevelButton:
    case kThemeBevelButtonSmall:
    case kThemeBevelButtonLarge:
    case kThemeBevelButtonInset:
        cell = button_cell(NSButtonTypePushOnPushOff, NSBezelStyleSmallSquare, NSControlSizeRegular);
        break;
    case kThemeArrowButton:
    case kThemeArrowButtonSmall:
    case kThemeArrowButtonMini:
        cell = button_cell(NSButtonTypeMomentaryPushIn, NSBezelStyleSmallSquare, NSControlSizeRegular);
        at = kind == kThemeArrowButton        ? CGRectMake(r.origin.x, r.origin.y + 1, 20, 21)
             : kind == kThemeArrowButtonSmall ? CGRectMake(r.origin.x, r.origin.y + 1, 19, 18)
                                              : CGRectMake(r.origin.x, r.origin.y + 1, 17, 14);
        break;
    case kThemePopupButton:
    case kThemePopupButtonNormal:
    case kThemePopupButtonSmall:
    case kThemePopupButtonMini: {
        bool small = kind == kThemePopupButtonSmall, mini = kind == kThemePopupButtonMini;
        NSPopUpButtonCell *popup = [[[CLASS(NSPopUpButtonCell) alloc] initTextCell:@"" pullsDown:NO] autorelease];
        [popup setControlSize:small ? NSControlSizeSmall : mini ? NSControlSizeMini : NSControlSizeRegular];
        cell = popup;
        if (kind == kThemePopupButton || kind == kThemePopupButtonNormal)
            at = centred(r, r.size.width, MIN(height, 25));
        else
            at.size.height = MIN(height, small ? 22 : 15);
        break;
    }
    case kThemeDisclosureTriangle: { /* (AppKit's draws a box as yet) */
        CGPoint mid = CGPointMake(r.origin.x + 7, r.origin.y + floor(height / 2));
        NSColor *ink = is_dimmed(info->state) ? COLOR(tertiaryLabelColor) : COLOR(secondaryLabelColor);
        CGFloat turn = info->value == kThemeDisclosureDown ? M_PI_2 : info->value == kThemeDisclosureLeft ? M_PI : 0;
        if (info->value > kThemeDisclosureLeft) /* (on its way) */
            turn = info->adornment & kThemeAdornmentRightToLeft ? 3 * M_PI_4 : M_PI_4;
        CGContextTranslateCTM(cg, mid.x, mid.y);
        CGContextRotateCTM(cg, turn);
        ringed(cg, info->adornment & kThemeAdornmentFocus, ^{
          CGContextSetStrokeColorWithColor(cg, ink.CGColor);
          CGContextSetLineWidth(cg, 1.75);
          CGContextSetLineCap(cg, kCGLineCapRound);
          CGContextSetLineJoin(cg, kCGLineJoinRound);
          CGContextAddLines(cg, (CGPoint[]){{-1.5, -3.5}, {2, 0}, {-1.5, 3.5}}, 3);
          CGContextStrokePath(cg);
        });
        return;
    }
    case kThemeIncDecButton:
    case kThemeIncDecButtonSmall:
    case kThemeIncDecButtonMini: {
        NSStepperCell *stepper = [[[CLASS(NSStepperCell) alloc] init] autorelease];
        [stepper setControlSize:kind == kThemeIncDecButton        ? NSControlSizeRegular
                                : kind == kThemeIncDecButtonSmall ? NSControlSizeSmall
                                                                  : NSControlSizeMini];
        cell = stepper;
        CGSize size = kind == kThemeIncDecButton        ? CGSizeMake(13, 23)
                      : kind == kThemeIncDecButtonSmall ? CGSizeMake(13, 20)
                                                        : CGSizeMake(11, 14);
        at = CGRectMake(r.origin.x, r.origin.y + floor(height / 2) - floor(size.height / 2), size.width, size.height);
        break;
    }
    case kThemeListHeaderButton: {
        NSTableHeaderCell *header = [[[CLASS(NSTableHeaderCell) alloc] initTextCell:@""] autorelease];
        at.size.height = MIN(height, 17);
        [header setHighlighted:info->state == kThemeStatePressed];
        [header drawWithFrame:at inView:kNoView];
        if (info->value == kThemeButtonOn && !(info->adornment & kThemeAdornmentHeaderButtonNoSortArrow))
            [header drawSortIndicatorWithFrame:at
                                        inView:kNoView
                                     ascending:!(info->adornment & kThemeAdornmentHeaderButtonSortUp)
                                      priority:0];
        return;
    }
    case kThemeRoundButton:
    case kThemeRoundButtonLarge:
        cell = button_cell(NSButtonTypeMomentaryPushIn, NSBezelStyleCircular, NSControlSizeRegular);
        at = kind == kThemeRoundButton ? centred(r, 25, 25) : centred(r, 32, 32);
        break;
    case kThemeRoundButtonHelp:
        cell = button_cell(NSButtonTypeMomentaryPushIn, NSBezelStyleHelpButton, NSControlSizeRegular);
        at = centred(r, 21, 21);
        break;
    case kThemeRoundedBevelButton:
    case kThemePushButtonTextured:
    case kThemePushButtonTexturedSmall:
        cell = button_cell(NSButtonTypeMomentaryPushIn, NSBezelStyleToolbar, NSControlSizeRegular);
        break;
    case kThemeComboBox:
    case kThemeComboBoxSmall:
    case kThemeComboBoxMini: {
        NSComboBoxCell *combo = [[[CLASS(NSComboBoxCell) alloc] initTextCell:@""] autorelease];
        [combo setControlSize:kind == kThemeComboBox        ? NSControlSizeRegular
                              : kind == kThemeComboBoxSmall ? NSControlSizeSmall
                                                            : NSControlSizeMini];
        [combo setBezeled:YES];
        [combo setDrawsBackground:YES];
        cell = combo;
        at.size.height = kind == kThemeComboBox ? 21 : kind == kThemeComboBoxSmall ? 18 : 14;
        break;
    }
    default:
        return;
    }
    bool arrows = kind == kThemeArrowButton || kind == kThemeArrowButtonSmall || kind == kThemeArrowButtonMini ||
                  kind == kThemeBevelButton || kind == kThemeBevelButtonSmall || kind == kThemeBevelButtonLarge ||
                  kind == kThemeRoundedBevelButton;
    [cell setEnabled:!is_dimmed(info->state)];
    [cell setHighlighted:info->state == kThemeStatePressed ||
                         (info->state == kThemeStatePressedDown && [cell isKindOfClass:CLASS(NSStepperCell)])];
    if ([cell isKindOfClass:CLASS(NSButtonCell)] && ![cell isKindOfClass:CLASS(NSPopUpButtonCell)]) {
        [cell setState:info->value == kThemeButtonMixed ? NSControlStateValueMixed
                       : info->value                    ? NSControlStateValueOn
                                                        : NSControlStateValueOff];
        if (info->adornment & kThemeAdornmentDefault)
            [(NSButtonCell *)cell setKeyEquivalent:@"\r"];
    }
    ThemeButtonAdornment points = info->adornment;
    if (kind == kThemeArrowButton || kind == kThemeArrowButtonSmall || kind == kThemeArrowButtonMini) /* (down, if nothing is said) */
        points |= points & (kThemeAdornmentArrowLeftArrow | kThemeAdornmentArrowUpArrow | kThemeAdornmentArrowDoubleArrow)
                      ? 0
                      : kThemeAdornmentArrowDownArrow;
    ringed(cg, info->adornment & kThemeAdornmentFocus, ^{
      [cell drawWithFrame:at inView:kNoView];
      if (arrows)
          draw_button_arrows(at, points, is_dimmed(info->state) ? COLOR(disabledControlTextColor) : COLOR(controlTextColor));
    });
}

OSStatus
HIThemeDrawButton(const HIRect *bounds, const HIThemeButtonDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation, HIRect *label)
{
    if (!bounds || !info || !cg)
        return paramErr;
    if (!ThemeButtonKindIsKnown(info->kind))
        return paramErr;
    CGRect r = *bounds;
    HIThemeButtonDrawInfo how = *info;
    /* buttons that are only pushed have no third state to show */
    bool plain = info->kind == kThemePushButton || info->kind == kThemeBevelButton || info->kind == kThemeBevelButtonSmall ||
                 info->kind == kThemeBevelButtonLarge || info->kind == kThemeListHeaderButton || info->kind == kThemeRoundButton ||
                 info->kind == kThemeRoundButtonLarge || info->kind == kThemePushButtonTextured ||
                 info->kind == kThemePushButtonTexturedSmall || info->kind == kThemeRoundButtonHelp;
    if ((!plain || info->value != kThemeButtonMixed) && (info->kind != kThemeRoundButtonHelp || !info->value))
        draw(cg, r, orientation, ^{
          draw_button(cg, r, &how);
        });
    if (label) {
        CGRect area;
        ThemeButtonArea(r, info->kind, 0, kLabelArea, &area);
        *label = CGRectIsEmpty(area) && CGPointEqualToPoint(area.origin, CGPointZero) ? CGRectZero : turned(area, r, orientation);
    }
    return noErr;
}

OSStatus
HIThemeDrawPopupArrow(const HIRect *bounds, const HIThemePopupArrowDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg || info->orientation > kThemeArrowUp)
        return paramErr;
    static const signed char sizes[][2] = {{3, 3}, {4, 5}, {5, 7}};
    if (info->size > 2)
        return noErr;
    bool sideways = info->orientation == kThemeArrowLeft || info->orientation == kThemeArrowRight;
    CGFloat depth = sizes[info->size][0], length = sizes[info->size][1];
    CGRect r = {bounds->origin, sideways ? CGSizeMake(depth, length) : CGSizeMake(length, depth)}, all = *bounds;
    ThemeArrowOrientation points = info->orientation;
    bool dimmed = is_dimmed(info->state);
    draw(cg, all, orientation, ^{
      draw_arrow(r, points, dimmed ? COLOR(disabledControlTextColor) : COLOR(controlTextColor));
    });
    return noErr;
}

OSStatus
HIThemeDrawChasingArrows(const HIRect *bounds, const HIThemeChasingArrowsDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg)
        return paramErr;
    CGRect r = *bounds;
    UInt32 index = info->index;
    CGFloat strength = is_dimmed(info->state) ? 0.4 : 1;
    draw(cg, r, orientation, ^{
      /* twelve spokes, the one of this step the darkest */
      CGFloat size = MIN(r.size.width, r.size.height), radius = size / 2;
      CGContextTranslateCTM(cg, CGRectGetMidX(r), CGRectGetMidY(r));
      CGContextSetLineCap(cg, kCGLineCapRound);
      CGContextSetLineWidth(cg, MAX(1, size / 11));
      for (int i = 0; i < 12; i++) {
          CGFloat behind = (index + 12 - i) % 12, angle = i * M_PI / 6 - M_PI / 2;
          CGContextSetGrayStrokeColor(cg, 0, strength * (0.75 - behind * 0.05));
          CGContextMoveToPoint(cg, cos(angle) * radius * 0.5, sin(angle) * radius * 0.5);
          CGContextAddLineToPoint(cg, cos(angle) * radius * 0.92, sin(angle) * radius * 0.92);
          CGContextStrokePath(cg);
      }
    });
    return noErr;
}

#pragma mark Segments and tabs

/* One segment of a row of them, as wide as the bounds; at an end that joins its neighbour it goes on beneath the clip. */
static void
draw_segment(CGContextRef cg, CGRect clip, CGRect r, bool first, bool last, bool on, bool accent, bool pressed, bool enabled,
             NSControlSize size)
{
    NSSegmentedCell *cell = [[[CLASS(NSSegmentedCell) alloc] init] autorelease];
    [cell setSegmentCount:1];
    [cell setControlSize:size];
    [cell setTrackingMode:accent ? NSSegmentSwitchTrackingSelectOne : NSSegmentSwitchTrackingSelectAny];
    CGFloat left = first ? 0 : 16, right = last ? 0 : 16;
    CGRect whole = CGRectMake(r.origin.x - left, r.origin.y, r.size.width + left + right, r.size.height);
    [cell setSelected:on forSegment:0];
    [cell setEnabled:enabled forSegment:0];
    [cell setHighlighted:pressed];
    CGContextClipToRect(cg, clip);
    [cell drawWithFrame:whole inView:kNoView];
}

OSStatus
HIThemeDrawSegment(const HIRect *bounds, const HIThemeSegmentDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg)
        return paramErr;
    HIThemeSegmentDrawInfo how = *info;
    CGRect r = *bounds;
    draw(cg, r, orientation, ^{
      bool first = how.position == kHIThemeSegmentPositionFirst || how.position == kHIThemeSegmentPositionOnly;
      bool last = how.position == kHIThemeSegmentPositionLast || how.position == kHIThemeSegmentPositionOnly;
      bool mini = how.size == kHIThemeSegmentSizeMini, small = how.size == kHIThemeSegmentSizeSmall;
      CGFloat in = mini ? 2 : 3, height = mini ? 14 : small ? 17 : 21;
      CGRect ink =
          CGRectMake(r.origin.x + (first ? in : 0), r.origin.y + (mini ? 1 : 2), r.size.width - (first ? in : 0) - (last ? in : 0), height);
      CGContextSaveGState(cg);
      draw_segment(cg, ink, CGRectInset(ink, -1, -1), first, last, how.value, true, how.state == kThemeStatePressed, !is_dimmed(how.state),
                   mini    ? NSControlSizeMini
                   : small ? NSControlSizeSmall
                           : NSControlSizeRegular);
      CGContextRestoreGState(cg);
      if (how.adornment & kHIThemeSegmentAdornmentLeadingSeparator)
          fill(CGRectMake(ink.origin.x, ink.origin.y, 1, ink.size.height), COLOR(separatorColor));
      if (how.adornment & kHIThemeSegmentAdornmentTrailingSeparator)
          fill(CGRectMake(CGRectGetMaxX(ink) - 1, ink.origin.y, 1, ink.size.height), COLOR(separatorColor));
    });
    return noErr;
}

/* Tabs are a row of segments, the one in front the chosen one. */
OSStatus
HIThemeDrawTab(const HIRect *bounds, const HIThemeTabDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation, HIRect *label)
{
    if (!bounds || !info || !cg)
        return paramErr;
    CGRect r = *bounds;
    HIThemeTabPosition position = info->version ? info->position : kHIThemeTabPositionOnly;
    bool first = position == kHIThemeTabPositionFirst || position == kHIThemeTabPositionOnly;
    bool last = position == kHIThemeTabPositionLast || position == kHIThemeTabPositionOnly;
    bool up = info->direction == kThemeTabEast || info->direction == kThemeTabWest;
    bool small = info->size == kHIThemeTabSizeSmall, mini = info->size == kHIThemeTabSizeMini;
    CGFloat end = small || mini ? 2 : 3, inset = small || mini ? 0 : 1, less = mini ? 8 : small ? 6 : 3;
    CGFloat before = first ? end : 0, after = last ? end : 0;
    CGRect title = up ? CGRectMake(r.origin.x + inset, r.origin.y + before, r.size.width - less, r.size.height - before - after)
                      : CGRectMake(r.origin.x + before, r.origin.y + inset, r.size.width - before - after, r.size.height - less);
    bool front = info->style == kThemeTabFront || info->style == kThemeTabFrontInactive || info->style == kThemeTabFrontUnavailable;
    bool enabled = info->style != kThemeTabFrontUnavailable && info->style != kThemeTabNonFrontUnavailable;
    if (r.size.width > 0 && r.size.height > 0)
        draw(cg, r, orientation, ^{
          CGRect across = title;
          if (up) { /* read upwards or downwards */
              CGContextTranslateCTM(cg, CGRectGetMidX(title), CGRectGetMidY(title));
              CGContextRotateCTM(cg, info->direction == kThemeTabWest ? -M_PI_2 : M_PI_2);
              across = CGRectMake(-title.size.height / 2, -title.size.width / 2, title.size.height, title.size.width);
          }
          draw_segment(cg, CGRectInset(across, first || last ? -1 : 0, -1), CGRectInset(across, -1, -1), first, last, front, false, false,
                       enabled,
                       mini    ? NSControlSizeMini
                       : small ? NSControlSizeSmall
                               : NSControlSizeRegular);
        });
    if (label)
        *label = turned(title, r, orientation);
    return noErr;
}

OSStatus
HIThemeDrawTabPane(const HIRect *bounds, const HIThemeTabPaneDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg)
        return paramErr;
    CGRect r = *bounds;
    draw(cg, r, orientation, ^{
      fill_round(r, 5, [COLOR(blackColor) colorWithAlphaComponent:0.05]);
    });
    return noErr;
}

#pragma mark Tracks

/* A view's own drawing, in a frame. */
static void
draw_view(CGContextRef cg, NSView *view, CGRect frame)
{
    CGContextSaveGState(cg);
    CGContextTranslateCTM(cg, frame.origin.x, frame.origin.y);
    if (![view isFlipped]) {
        CGContextTranslateCTM(cg, 0, frame.size.height);
        CGContextScaleCTM(cg, 1, -1);
    }
    [view drawRect:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
    CGContextRestoreGState(cg);
}

static void
draw_slider(CGContextRef cg, const HIThemeTrackDrawInfo *info, const Track *t, bool enabled)
{
    NSSliderCell *cell = [[[CLASS(NSSliderCell) alloc] init] autorelease];
    [cell setControlSize:t->size == 0 ? NSControlSizeRegular : t->size == 1 ? NSControlSizeSmall : NSControlSizeMini];
    [cell setMinValue:info->min];
    [cell setMaxValue:MAX(info->max, info->min + 1)];
    [cell setVertical:!t->across];
    bool backwards = info->attributes & kThemeTrackRightToLeft;
    double value = MAX(info->min, MIN(info->max, info->value));
    [cell setDoubleValue:backwards ? info->min + info->max - value : value];
    [cell setEnabled:enabled];
    [cell setHighlighted:info->trackInfo.slider.pressState == kThemeThumbPressed];
    CGRect at = t->whole;
    CGContextSaveGState(cg);
    if (info->attributes & kThemeTrackHideTrack)
        CGContextClipToRect(cg, CGRectInset(t->on, -1, -1));
    if (info->attributes & kThemeTrackShowThumb)
        [cell drawWithFrame:at inView:kNoView];
    else
        [cell drawBarInside:at flipped:YES];
    CGContextRestoreGState(cg);
}

OSStatus
HIThemeDrawTrack(const HIThemeTrackDrawInfo *info, const HIRect *ghost, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!info || !cg)
        return paramErr;
    Track t = ThemeTrack(info);
    if (!t.known)
        return paramErr;
    const HIThemeTrackDrawInfo how = *info;
    CGRect r = info->bounds, ghost_rect = ghost ? *ghost : CGRectZero;
    draw(cg, r, orientation, ^{
      bool enabled = how.enableState == kThemeTrackActive || how.enableState == kThemeTrackInactive;
      double range = MAX(1, (double)how.max - how.min), part = (MAX(how.min, MIN(how.max, how.value)) - (double)how.min) / range;
      if (how.attributes & kThemeTrackRightToLeft) /* what is left of it, though still from the start */
          part = 1 - part;
      if (t.family == kSlider)
          ringed(cg, how.attributes & kThemeTrackHasFocus, ^{
            draw_slider(cg, &how, &t, enabled);
          });
      else if (t.family == kBar) {
          CGFloat thick = t.size ? 11 : 15;
          CGRect slot =
              t.across ? centred(r, r.size.width, MIN(thick, r.size.height)) : centred(r, MIN(thick, r.size.width), r.size.height);
          NSScroller *bar = [[[CLASS(NSScroller) alloc] initWithFrame:NSMakeRect(0, 0, slot.size.width, slot.size.height)] autorelease];
          double view = how.trackInfo.scrollbar.viewsize;
          [bar setScrollerStyle:NSScrollerStyleLegacy];
          [bar setControlSize:t.size ? NSControlSizeSmall : NSControlSizeRegular];
          fill(r, gray(0xfa));
          [bar setEnabled:how.enableState != kThemeTrackNothingToScroll && how.attributes & kThemeTrackShowThumb && how.max > how.min];
          [bar setKnobProportion:view > 0 ? view / (range + view) : 0.05];
          [bar setDoubleValue:part];
          draw_view(cg, bar, slot);
      } else if (t.family == kRelevance) {
          /* bars of one point with gaps between them, dark as far as it goes */
          for (CGFloat x = 0; x < r.size.width; x += 2) {
              fill(CGRectMake(r.origin.x + x, r.origin.y, 1, r.size.height),
                   x < r.size.width * part ? COLOR(secondaryLabelColor) : COLOR(separatorColor));
          }
      } else {
          NSProgressIndicator *bar = [[[CLASS(NSProgressIndicator) alloc]
              initWithFrame:NSMakeRect(0, 0, t.across ? r.size.width : r.size.height, t.across ? t.whole.size.height : t.whole.size.width)]
              autorelease];
          bool moving = how.kind == kThemeIndeterminateBarMedium || how.kind == kThemeIndeterminateBarLarge;
          [bar setIndeterminate:moving];
          [bar setMinValue:0];
          [bar setMaxValue:1];
          [bar setDoubleValue:part];
          CGRect at = t.whole;
          CGContextSaveGState(cg);
          if (!t.across) { /* it fills from below */
              CGContextTranslateCTM(cg, at.origin.x, CGRectGetMaxY(r));
              CGContextRotateCTM(cg, -M_PI_2);
              at = CGRectMake(0, 0, r.size.height, t.whole.size.width);
          }
          draw_view(cg, bar, at);
          CGContextRestoreGState(cg);
      }
      if (ghost)
          edge(ghost_rect, COLOR(separatorColor));
    });
    return noErr;
}

/* The marks beside a slider: between the middles of the thumb at both ends, on the side it points to. */
OSStatus
HIThemeDrawTrackTickMarks(const HIThemeTrackDrawInfo *info, ItemCount count, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!info || !cg)
        return paramErr;
    bool across = info->attributes & kThemeTrackHorizontal;
    /* by the slider's size, whether it runs across and where its thumb points: how far to the side they are, how far in
     * the first is, and how far from the end the last (other tracks have them as a medium one) */
    static const signed char places[3][2][3][3] = {
        {{{21, 10, 10}, {0, 10, 9}, {18, 10, 9}}, {{21, 10, 10}, {-1, 9, 9}, {18, 9, 9}}},
        {{{18, 6, 8}, {2, 6, 7}, {16, 6, 7}}, {{19, 7, 7}, {1, 6, 6}, {17, 6, 6}}},
        {{{17, 5, 6}, {3, 5, 6}, {15, 5, 6}}, {{17, 6, 6}, {3, 5, 5}, {16, 5, 5}}},
    };
    int size = info->kind == kThemeSliderSmall ? 1 : info->kind == kThemeSliderMini ? 2 : 0;
    int points = info->kind == kThemeSliderMedium || size ? info->trackInfo.slider.thumbDir % 3 : 0;
    const signed char *place = places[size][across][points];
    CGRect r = info->bounds;
    CGFloat side = (across ? r.origin.y : r.origin.x) + place[0], start = (across ? r.origin.x : r.origin.y) + place[1],
            length = size ? 3 : 4;
    CGFloat way = (across ? r.size.width : r.size.height) - place[1] - place[2] - 1;
    bool dimmed = info->enableState == kThemeTrackDisabled;
    draw(cg, r, orientation, ^{
      for (ItemCount i = 0; i < count; i++) {
          CGFloat at = start + (count > 1 ? round(way * i / (count - 1)) : 0);
          fill(across ? CGRectMake(at, side, 1, length) : CGRectMake(side, at, length, 1),
               dimmed ? COLOR(quaternaryLabelColor) : COLOR(tertiaryLabelColor));
      }
    });
    return noErr;
}

OSStatus
HIThemeDrawTickMark(const HIRect *bounds, const HIThemeTickMarkDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg)
        return paramErr;
    CGRect r = *bounds;
    bool across = r.size.width > r.size.height;
    CGRect mark = across ? centred(r, 4, 1) : centred(r, 1, 4);
    if (across)
        mark.origin.y = r.origin.y + floor(r.size.height / 2);
    bool dimmed = is_dimmed(info->state);
    draw(cg, r, orientation, ^{
      fill(mark, dimmed ? COLOR(quaternaryLabelColor) : COLOR(tertiaryLabelColor));
    });
    return noErr;
}

/* The gutters around a window's scroll bars, with the corner between them. */
OSStatus
HIThemeDrawScrollBarDelimiters(const HIRect *bounds, const HIThemeScrollBarDelimitersDrawInfo *info, CGContextRef cg,
                               HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg)
        return paramErr;
    CGRect r = *bounds;
    draw(cg, r, orientation, ^{
      fill(CGRectMake(CGRectGetMaxX(r) - 16, r.origin.y, 1, r.size.height - 15), COLOR(textBackgroundColor));
      fill(CGRectMake(r.origin.x, CGRectGetMaxY(r) - 16, r.size.width, 1), COLOR(textBackgroundColor));
    });
    return noErr;
}

#pragma mark Frames and backgrounds

OSStatus
HIThemeDrawFrame(const HIRect *bounds, const HIThemeFrameDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg)
        return paramErr;
    CGRect r = *bounds;
    int kind = info->kind;
    bool focus = info->isFocused, enabled = !is_dimmed(info->state);
    draw(cg, r, orientation, ^{
      ringed(cg, focus, ^{
        if (kind == kHIThemeFrameListBox) {
            edge(CGRectInset(r, -1, -1), gray(0x8e));
            return;
        }
        bool round = kind >= kHIThemeFrameTextFieldRound;
        NSTextFieldCell *cell =
            [[(round ? [CLASS(NSSearchFieldCell) alloc] : [CLASS(NSTextFieldCell) alloc]) initTextCell:@""] autorelease];
        CGRect at = r;
        if (round) {
            [(NSSearchFieldCell *)cell setSearchButtonCell:nil];
            [(NSSearchFieldCell *)cell setCancelButtonCell:nil];
            CGFloat height = kind == kHIThemeFrameTextFieldRound ? 21 : kind == kHIThemeFrameTextFieldRoundSmall ? 17 : 14;
            at = CGRectMake(r.origin.x + 1, r.origin.y + 1 + floor((r.size.height - height) / 2), r.size.width - 2, height);
        }
        [cell setPlaceholderString:@""];
        [cell setBezeled:YES];
        [cell setEnabled:enabled];
        /* only the edge: what is inside is the program's own */
        CGContextSaveGState(cg);
        [cell setDrawsBackground:round];
        [cell drawWithFrame:at inView:kNoView];
        CGContextRestoreGState(cg);
      });
    });
    return noErr;
}

OSStatus
HIThemeDrawGroupBox(const HIRect *bounds, const HIThemeGroupBoxDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg || info->kind == 2 || info->kind > kHIThemeGroupBoxKindSecondaryOpaque)
        return paramErr;
    CGRect r = *bounds, box = r;
    box.size.height -= 1;
    bool opaque = info->kind == kHIThemeGroupBoxKindSecondaryOpaque || info->kind == kHIThemeGroupBoxKindPrimaryOpaque;
    draw(cg, r, orientation, ^{
      if (opaque) {
          fill(box, gray(0xee));
          edge(box, gray(0xe4));
      } else /* a shade of what is there */
          fill_round(box, 5, [COLOR(blackColor) colorWithAlphaComponent:0.05]);
    });
    return noErr;
}

OSStatus
HIThemeDrawGenericWell(const HIRect *bounds, const HIThemeButtonDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg)
        return paramErr;
    CGRect r = *bounds;
    draw(cg, r, orientation, ^{
      edge(CGRectInset(r, -2, -2), COLOR(separatorColor));
      fill(CGRectInset(r, -1, -1), gray(0xee));
    });
    return noErr;
}

OSStatus
HIThemeDrawPaneSplitter(const HIRect *bounds, const HIThemeSplitterDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg)
        return paramErr;
    CGRect r = *bounds;
    bool across = r.size.width >= r.size.height;
    CGRect bar = r;
    if (across) {
        bar.origin.y += floor((r.size.height - 10) / 2);
        bar.size.height = 10;
    } else if (r.size.width > 10) {
        bar.origin.x += floor((r.size.width - 10) / 2);
        bar.size.width = 10;
    }
    if (!across && r.size.width <= 10) /* (a narrow one shows its dimple's length only) */
        bar = CGRectMake(r.origin.x, r.origin.y + floor((r.size.height - 10) / 2), r.size.width, 10);
    draw(cg, r, orientation, ^{
      fill(bar, gray(0xfe));
      fill(CGRectMake(bar.origin.x, bar.origin.y, bar.size.width, 1), COLOR(separatorColor));
      fill(CGRectMake(bar.origin.x, CGRectGetMaxY(bar) - 1, bar.size.width, 1), COLOR(separatorColor));
      CGContextSetFillColorWithColor(cg, COLOR(tertiaryLabelColor).CGColor);
      CGContextFillEllipseInRect(cg, centred(bar, 6, 6));
    });
    return noErr;
}

OSStatus
HIThemeDrawGrabber(const HIRect *bounds, const HIThemeGrabberDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg)
        return paramErr;
    CGRect r = *bounds;
    draw(cg, r, orientation, ^{
      CGRect bar = CGRectMake(r.origin.x, r.origin.y, r.size.width, 5);
      fill(bar, gray(0xd9));
      fill(CGRectInset(bar, 0, 1), gray(0xaa));
    });
    return noErr;
}

OSStatus
HIThemeDrawPlacard(const HIRect *bounds, const HIThemePlacardDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg)
        return paramErr;
    CGRect r = *bounds;
    draw(cg, r, orientation, ^{
      fill(r, gray(0xed));
      edge(r, gray(0xd6));
    });
    return noErr;
}

OSStatus
HIThemeDrawHeader(const HIRect *bounds, const HIThemeHeaderDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg)
        return paramErr;
    CGRect r = *bounds;
    draw(cg, r, orientation, ^{
      fill(r, gray(0xed));
    });
    return noErr;
}

OSStatus
HIThemeDrawSeparator(const HIRect *bounds, const HIThemeSeparatorDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg)
        return paramErr;
    CGRect r = *bounds;
    CGRect line = r.size.width >= r.size.height ? CGRectMake(r.origin.x, r.origin.y + floor(r.size.height / 2), r.size.width, 1)
                                                : CGRectMake(r.origin.x + floor(r.size.width / 2), r.origin.y, 1, r.size.height);
    draw(cg, r, orientation, ^{
      fill(line, COLOR(separatorColor));
    });
    return noErr;
}

/* Sets what the next fill is made of. */
OSStatus
HIThemeApplyBackground(const HIRect *bounds, const HIThemeBackgroundDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg || info->kind < kThemeBackgroundTabPane || info->kind > kThemeBackgroundSecondaryGroupBox)
        return paramErr;
    static const unsigned char gray[] = {0xea, 0xf3, 0xf3, 0xf3, 0xe4};
    CGFloat g = gray[info->kind - kThemeBackgroundTabPane] / 255.0;
    CGContextSetFillColorWithColor(cg, (CGColorRef)CFAutorelease(CGColorCreateSRGB(g, g, g, 1)));
    return noErr;
}

/* (only metal, and what came after it, was ever drawn over a whole area) */
OSStatus
HIThemeDrawBackground(const HIRect *bounds, const HIThemeBackgroundDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg)
        return paramErr;
    CGRect r = *bounds;
    if (info->kind >= kThemeBackgroundMetal) {
        int level = info->kind == kThemeBackgroundMetal ? 0xec : 0xe7;
        draw(cg, r, orientation, ^{
          fill(r, gray(level));
        });
    }
    return noErr;
}

#pragma mark Menus

static NSColor *
menu_color(void)
{
    return gray(0xf6);
}

static bool
menu_state(ThemeMenuState state)
{
    return state == kThemeMenuActive || state == kThemeMenuSelected || state == kThemeMenuDisabled;
}

OSStatus
HIThemeDrawMenuBackground(const HIRect *menu, const HIThemeMenuDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    HIShapeRef shape = NULL;
    if (!cg || HIThemeGetMenuBackgroundShape(menu, info, &shape) != noErr)
        return paramErr;
    draw(cg, *menu, orientation, ^{
      fill_shape(shape, menu_color());
    });
    CFRelease(shape);
    return noErr;
}

OSStatus
HIThemeDrawMenuItem(const HIRect *menu, const HIRect *item, const HIThemeMenuItemDrawInfo *info, CGContextRef cg,
                    HIThemeOrientation orientation, HIRect *content)
{
    if (!menu || !item || !info || !cg || !menu_state(info->state))
        return paramErr;
    CGRect r = *item;
    int kind = info->itemType & 0xff;
    bool selected = info->state == kThemeMenuSelected, bare = info->itemType & kThemeMenuItemNoBackground;
    draw(cg, r, orientation, ^{
      if (!bare)
          fill(r, menu_color());
      if (selected)
          fill_round(CGRectInset(r, 5, 0), 4, COLOR(selectedContentBackgroundColor));
    });
    if (content) {
        bool scrolls = kind == kThemeMenuItemScrollUpArrow || kind == kThemeMenuItemScrollDownArrow,
             more = kind == kThemeMenuItemHierarchical || kind == 4;
        CGRect c =
            CGRectMake(r.origin.x + 5, r.origin.y + (scrolls ? 0 : 3), r.size.width - (more ? 28 : 10), r.size.height - (scrolls ? 2 : 6));
        if (more && info->itemType & kThemeMenuItemAlignRight) /* the arrow is at the other side */
            c.origin.x += 18;
        *content = turned(c, r, orientation);
    }
    return noErr;
}

OSStatus
HIThemeDrawMenuSeparator(const HIRect *menu, const HIRect *item, const HIThemeMenuItemDrawInfo *info, CGContextRef cg,
                         HIThemeOrientation orientation)
{
    if (!menu || !item || !info || !cg)
        return paramErr;
    CGRect r = *item;
    bool bare = info->itemType & kThemeMenuItemNoBackground;
    draw(cg, r, orientation, ^{
      if (!bare)
          fill(r, menu_color());
      fill(CGRectMake(r.origin.x + 15, r.origin.y + floor(r.size.height / 2), r.size.width - 30, 1), COLOR(separatorColor));
    });
    return noErr;
}

OSStatus
HIThemeDrawMenuBarBackground(const HIRect *bounds, const HIThemeMenuBarDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!bounds || !info || !cg)
        return paramErr;
    CGRect r = *bounds;
    draw(cg, r, orientation, ^{
      fill(r, gray(0xfa));
    });
    return noErr;
}

OSStatus
HIThemeDrawMenuTitle(const HIRect *bar, const HIRect *title, const HIThemeMenuTitleDrawInfo *info, CGContextRef cg,
                     HIThemeOrientation orientation, HIRect *label)
{
    if (!bar || !title || !info || !cg || !menu_state(info->state))
        return paramErr;
    CGRect r = *title;
    bool selected = info->state == kThemeMenuSelected;
    draw(cg, r, orientation, ^{
      if (selected)
          fill_round(r, 4, COLOR(selectedContentBackgroundColor));
      else
          fill(r, gray(0xfa));
    });
    if (label)
        *label = turned(CGRectInset(r, 14, 0), r, orientation);
    return noErr;
}

#pragma mark Windows

static void
draw_grow(CGContextRef cg, CGRect r, NSColor *lines)
{
    CGContextSaveGState(cg);
    CGContextClipToRect(cg, r);
    CGContextSetStrokeColorWithColor(cg, lines.CGColor);
    CGContextSetLineWidth(cg, 1);
    for (int i = 3; i < r.size.width + 2; i += 4) {
        CGContextMoveToPoint(cg, CGRectGetMaxX(r) - i, CGRectGetMaxY(r));
        CGContextAddLineToPoint(cg, CGRectGetMaxX(r), CGRectGetMaxY(r) - i);
    }
    CGContextStrokePath(cg);
    CGContextRestoreGState(cg);
}

OSStatus
HIThemeDrawGrowBox(const HIPoint *origin, const HIThemeGrowBoxDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    CGRect r;
    if (!origin || !info || !cg)
        return paramErr;
    OSStatus status = HIThemeGetGrowBoxBounds(origin, info, &r);
    if (status != noErr)
        return status;
    bool left = info->direction & kThemeGrowLeft;
    draw(cg, r, orientation, ^{
      fill(r, COLOR(textBackgroundColor));
      edge(r, COLOR(separatorColor));
      if (left) {
          CGContextTranslateCTM(cg, 2 * r.origin.x + r.size.width, 0);
          CGContextScaleCTM(cg, -1, 1);
      }
      draw_grow(cg, CGRectInset(r, 2, 2), COLOR(tertiaryLabelColor));
    });
    return noErr;
}

OSStatus
HIThemeDrawWindowFrame(const HIRect *content, const HIThemeWindowDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation,
                       HIRect *title)
{
    if (!content || !info || !cg)
        return paramErr;
    Frame f = ThemeFrame(*content, info->windowType, info->attributes, info->titleHeight, info->titleWidth);
    if (!f.known)
        return paramErr;
    HIShapeRef bar = NULL, grow = NULL;
    HIThemeGetWindowShape(content, info, info->windowType == kThemeDrawerWindow ? kWindowStructureRgn : kWindowDragRgn, &bar);
    HIThemeGetWindowShape(content, info, kWindowGrowRgn, &grow);
    bool active = info->state != kThemeStateInactive, drawer = info->windowType == kThemeDrawerWindow;
    CGRect inside = *content;
    draw(cg, inside, orientation, ^{
      CGContextSaveGState(cg);
      if (drawer) { /* a border all round */
          CGContextAddRect(cg, f.frame);
          CGContextAddRect(cg, inside);
          CGContextEOClip(cg);
      }
      fill_shape(bar, gray(active ? 0xdf : 0xf6));
      CGContextRestoreGState(cg);
      if (!CGRectIsEmpty(f.bar)) /* the line between the bar and what is below or beside it */
          fill(info->windowType == kThemeUtilitySideWindow ? CGRectMake(CGRectGetMaxX(f.bar) - 1, f.bar.origin.y, 1, f.bar.size.height)
                                                           : CGRectMake(f.bar.origin.x, CGRectGetMaxY(f.bar) - 1, f.bar.size.width, 1),
               COLOR(separatorColor));
      if (f.grow.size.width >= 15) {
          fill(f.grow, COLOR(textBackgroundColor));
          edge(f.grow, COLOR(separatorColor));
          draw_grow(cg, CGRectInset(f.grow, 2, 2), COLOR(tertiaryLabelColor));
      } else if (!CGRectIsEmpty(f.grow))
          draw_grow(cg, f.grow, COLOR(tertiaryLabelColor));
    });
    CFRelease(bar);
    CFRelease(grow);
    static const ThemeWindowAttributes needs[] = {kThemeWindowHasCloseBox, kThemeWindowHasFullZoom, kThemeWindowHasCollapseBox};
    for (int i = 0; i < 3; i++)
        if (info->attributes & needs[i]) { /* (windows of the other kinds have none) */
            HIThemeWindowWidgetDrawInfo button = {0,
                                                  info->state,
                                                  (ThemeTitleBarWidget)i,
                                                  info->state,
                                                  info->windowType,
                                                  info->attributes,
                                                  info->titleHeight,
                                                  info->titleWidth};
            HIThemeDrawTitleBarWidget(content, &button, cg, orientation);
        }
    /* (dialogs and sheets without a title have no room to tell of) */
    bool untold =
        info->windowType == kThemeDialogWindow || ((info->windowType == kThemeAlertWindow || info->windowType == kThemeSheetWindow) &&
                                                   !(info->attributes & kThemeWindowHasTitleText));
    if (title && !untold)
        *title = turned(f.label, *content, orientation);
    return noErr;
}

/* A window's three buttons. (The one for the toolbar went, though there is still a place for it.) */
OSStatus
HIThemeDrawTitleBarWidget(const HIRect *content, const HIThemeWindowWidgetDrawInfo *info, CGContextRef cg, HIThemeOrientation orientation)
{
    if (!content || !info || !cg)
        return paramErr;
    int which = info->widgetType == kThemeWidgetDirtyCloseBox ? kThemeWidgetCloseBox : info->widgetType;
    bool small = info->windowType == kThemeUtilityWindow, side = info->windowType == kThemeUtilitySideWindow;
    if (!(small || side || info->windowType == kThemeDocumentWindow) || which > kThemeWidgetToolbarButton ||
        (which > kThemeWidgetCollapseBox && which != kThemeWidgetToolbarButton && !(which == 3 && !small && !side)) ||
        (side && which == kThemeWidgetToolbarButton))
        return paramErr;
    if (which > kThemeWidgetCollapseBox)
        return noErr;
    static const unsigned char order[] = {0, 2, 1}, colors[][3] = {{0xff, 0x5f, 0x57}, {0x28, 0xc8, 0x40}, {0xfe, 0xbc, 0x2e}};
    CGRect r = *content, box;
    bool titled = info->attributes & kThemeWindowHasTitleText;
    CGFloat step = order[which];
    if (small)
        box = CGRectMake(r.origin.x + (titled ? 6 + 18 * step : 7 + 13 * step), r.origin.y - (titled ? 13 : 10), 9, 9);
    else if (side)
        box = CGRectMake(r.origin.x - (titled ? 14 : 8), r.origin.y + (titled ? 7 + 18 * step : 7 + 14 * step), 9, 9);
    else
        box = CGRectMake(r.origin.x + 8 + 20 * step, r.origin.y - 17, 12, 12);
    bool active = info->windowState != kThemeStateInactive || info->widgetState != kThemeStateInactive;
    bool dirty =
        info->widgetType == kThemeWidgetDirtyCloseBox || (which == kThemeWidgetCloseBox && info->attributes & kThemeWindowHasDirty);
    draw(cg, r, orientation, ^{
      const unsigned char *c = colors[which];
      CGContextSetRGBFillColor(cg, active ? c[0] / 255.0 : 0.82, active ? c[1] / 255.0 : 0.82, active ? c[2] / 255.0 : 0.82, 1);
      CGContextFillEllipseInRect(cg, box);
      if (dirty) {
          CGContextSetGrayFillColor(cg, 0, 0.5);
          CGContextFillEllipseInRect(cg, centred(box, 4, 4));
      }
    });
    return noErr;
}
