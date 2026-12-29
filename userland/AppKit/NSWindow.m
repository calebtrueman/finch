/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSWindow: a window-server window (docs/design/WINDOWSERVER.md) holding a
 * tree of views. The root of the tree is the frame view (NSThemeFrame, as
 * on macOS), which draws the background and, for titled windows, Finch's
 * title bar; the content view is its subview.
 *
 * Frames are in AppKit's screen coordinates (origin at the main screen's
 * bottom left, y up); the window server's are y down from the top, so they
 * are converted at the edge. Drawing goes into the window's shared buffer
 * through a CG bitmap context whose user space is the window's base
 * coordinates; the area drawn is flushed to the server.
 */
#import "FinchTheme.h"
#import "FinchLook.h"
#import "NSView_Finch.h"
#import "FinchPointer.h"
#import "FinchToolTips.h"

NSNotificationName NSWindowDidBecomeKeyNotification = @"NSWindowDidBecomeKeyNotification";
NSNotificationName NSWindowDidBecomeMainNotification = @"NSWindowDidBecomeMainNotification";
NSNotificationName NSWindowDidChangeScreenNotification = @"NSWindowDidChangeScreenNotification";
NSNotificationName NSWindowDidDeminiaturizeNotification = @"NSWindowDidDeminiaturizeNotification";
NSNotificationName NSWindowDidExposeNotification = @"NSWindowDidExposeNotification";
NSNotificationName NSWindowDidMiniaturizeNotification = @"NSWindowDidMiniaturizeNotification";
NSNotificationName NSWindowDidMoveNotification = @"NSWindowDidMoveNotification";
NSNotificationName NSWindowDidResignKeyNotification = @"NSWindowDidResignKeyNotification";
NSNotificationName NSWindowDidResignMainNotification = @"NSWindowDidResignMainNotification";
NSNotificationName NSWindowDidResizeNotification = @"NSWindowDidResizeNotification";
NSNotificationName NSWindowDidUpdateNotification = @"NSWindowDidUpdateNotification";
NSNotificationName NSWindowWillCloseNotification = @"NSWindowWillCloseNotification";
/* private, as Apple's: a window coming onscreen and going off */
NSNotificationName NSWindowDidOrderOnScreenNotification = @"_NSWindowDidBecomeVisible";
NSNotificationName NSWindowDidOrderOffScreenNotification = @"NSWindowDidOrderOffScreenNotification";
NSNotificationName NSWindowWillMiniaturizeNotification = @"NSWindowWillMiniaturizeNotification";
NSNotificationName NSWindowWillMoveNotification = @"NSWindowWillMoveNotification";
NSNotificationName NSWindowWillBeginSheetNotification = @"NSWindowWillBeginSheetNotification";
NSNotificationName NSWindowDidEndSheetNotification = @"NSWindowDidEndSheetNotification";
NSNotificationName const NSWindowDidChangeBackingPropertiesNotification = @"NSWindowDidChangeBackingPropertiesNotification";
NSNotificationName NSWindowDidChangeScreenProfileNotification = @"NSWindowDidChangeScreenProfileNotification";
NSNotificationName const NSWindowWillStartLiveResizeNotification = @"NSWindowWillStartLiveResizeNotification";
NSNotificationName const NSWindowDidEndLiveResizeNotification = @"NSWindowDidEndLiveResizeNotification";
NSNotificationName const NSWindowWillEnterFullScreenNotification = @"NSWindowWillEnterFullScreenNotification";
NSNotificationName const NSWindowDidEnterFullScreenNotification = @"NSWindowDidEnterFullScreenNotification";
NSNotificationName const NSWindowWillExitFullScreenNotification = @"NSWindowWillExitFullScreenNotification";
NSNotificationName const NSWindowDidExitFullScreenNotification = @"NSWindowDidExitFullScreenNotification";
NSNotificationName const NSWindowDidChangeOcclusionStateNotification = @"NSWindowDidChangeOcclusionStateNotification";
NSString *const NSBackingPropertyOldScaleFactorKey = @"NSBackingPropertyOldScaleFactorKey";
NSString *const NSBackingPropertyOldColorSpaceKey = @"NSBackingPropertyOldColorSpaceKey";

/* Finch's title bar: 32 points, as macOS 26's; 24 for utility windows; none on a sheet. */
static CGFloat
bar_height(NSWindowStyleMask style)
{
    if (!(style & NSWindowStyleMaskTitled) || (style & NSWindowStyleMaskDocModalWindow))
        return 0;
    return (style & NSWindowStyleMaskUtilityWindow) ? 24 : 32;
}

/* The title bar's share of the frame outside the content: none when the content is full size. */
static CGFloat
titlebar_height(NSWindowStyleMask style)
{
    return (style & NSWindowStyleMaskFullSizeContentView) ? 0 : bar_height(style);
}

/* The title bar and, when shown, the toolbar's row under it (NSToolbar.m). A unified
   toolbar shares one band with the title bar instead, right of the window controls. */
extern const CGFloat FinchToolbarHeight;
enum { UNIFIED_BAND = 52 };  /* as macOS 26's unified title bar and toolbar */

static BOOL
unified_toolbar(NSWindow *w)
{
    NSWindowToolbarStyle style = [w toolbarStyle];
    return [[w toolbar] isVisible] &&
           (style == NSWindowToolbarStyleUnified || style == NSWindowToolbarStyleUnifiedCompact);
}

static CGFloat
with_toolbar(NSWindow *w, CGFloat t)
{
    if (!t || ![[w toolbar] isVisible])
        return t;
    return unified_toolbar(w) ? MAX(t, UNIFIED_BAND) : t + FinchToolbarHeight;
}

/* The title bar and toolbar as drawn: over the content's top when the content is full size. */
static CGFloat
bars_height(NSWindow *w)
{
    return with_toolbar(w, bar_height([w styleMask]));
}

/* The accessories under them (NSLayoutAttributeBottom), each as tall as its view. */
static CGFloat
accessories_height(NSWindow *w)
{
    CGFloat h = 0;
    if (bar_height([w styleMask]))
        for (NSTitlebarAccessoryViewController *a in [w titlebarAccessoryViewControllers])
            if ([a layoutAttribute] == NSLayoutAttributeBottom && ![a isHidden])
                h += NSHeight([[a view] frame]);
    return h;
}

/* The row of the window's tabs, under all of them (NSWindowTabbing.m). */
static CGFloat
tabs_height(NSWindow *w)
{
    return bar_height([w styleMask]) && FinchWindowTabBar(w) ? FinchTabBarHeight : 0;
}

static CGFloat
visible_chrome_height(NSWindow *w)
{
    return bars_height(w) + accessories_height(w) + tabs_height(w);
}

static CGFloat
chrome_height(NSWindow *w)
{
    CGFloat t = titlebar_height([w styleMask]);
    return t ? with_toolbar(w, t) + accessories_height(w) + tabs_height(w) : 0;
}

/* The height the window controls are in the middle of: the title bar's, or the whole band a
   unified toolbar shares with them. */
static CGFloat
controls_height(NSWindow *w)
{
    CGFloat t = bar_height([w styleMask]);
    return t && unified_toolbar(w) ? bars_height(w) : t;
}

static CFMutableArrayRef all_windows;  /* not retaining; in creation order */

#pragma mark - The frame view

@interface NSWindow (FinchTabItems)
- (int)_finchValidatesTabItem:(id<NSValidatedUserInterfaceItem>)item; /* NSWindowsMenu.m */
@end

@interface NSView (FinchKeyViews)
- (void)_finchAddKeyViewsTo:(NSMutableArray<NSView *> *)views; /* NSView.m */
@end

@interface NSThemeFrame : NSView
@end

enum { BUTTON_CLOSE, BUTTON_MINIATURIZE, BUTTON_ZOOM };

@implementation NSThemeFrame

- (BOOL)isOpaque
{
    return [[self window] isOpaque];
}

/* Fieldwork's window controls: one cluster of three segments on the left (docs/design/FIELDWORK.md). */
enum { FW_SEGMENT = 22, FW_CLUSTER_HEIGHT = 18, FW_LEFT = 10 };

static NSRect
button_rect(int which, NSRect bounds, CGFloat titlebar)
{
    if (!FinchThemeIsClassic())
        return NSMakeRect(FW_LEFT + which * FW_SEGMENT, NSMaxY(bounds) - titlebar / 2 - FW_CLUSTER_HEIGHT / 2.0, FW_SEGMENT,
                          FW_CLUSTER_HEIGHT);
    CGFloat d = 12, gap = 8, left = 12;
    return NSMakeRect(left + which * (d + gap), NSMaxY(bounds) - titlebar / 2 - d / 2, d, d);
}

static void
set_fill(CGContextRef cg, NSColor *c)
{
    CGColorRef cc = [c CGColor];
    if (cc)
        CGContextSetFillColorWithColor(cg, cc);
}

static void
set_stroke(CGContextRef cg, NSColor *c)
{
    CGColorRef cc = [c CGColor];
    if (cc)
        CGContextSetStrokeColorWithColor(cg, cc);
}

/* Segments side by side: a machined strip of close (x), minimise (-) and zoom (a square), in ink. */
static void
draw_fieldwork_controls(CGContextRef cg, const NSRect seg[3], const int kind[3], int n, BOOL key, const BOOL enabled[3], int pressed,
                        BOOL edited)
{
    CGRect r = NSRectToCGRect(NSInsetRect(NSUnionRect(seg[0], seg[n - 1]), 0.5, 0.5));
    CGFloat radius = FinchThemeMetric(@"controlCornerRadius", 3);
    CGPathRef path = CGPathCreateWithRoundedRect(r, radius, radius, NULL);
    set_fill(cg, [NSColor controlColor]);
    CGContextAddPath(cg, path);
    CGContextFillPath(cg);
    if (pressed >= 0 && enabled[pressed]) {
        CGContextSaveGState(cg);
        CGContextAddPath(cg, path);
        CGContextClip(cg);
        set_fill(cg, [NSColor selectedTextBackgroundColor]);
        CGContextFillRect(cg, NSRectToCGRect(seg[pressed]));
        CGContextRestoreGState(cg);
    }
    set_stroke(cg, FinchThemePaletteColor(@"outline") ?: [NSColor separatorColor]);
    CGContextSetLineWidth(cg, 1);
    CGContextAddPath(cg, path);
    CGContextStrokePath(cg);
    CGPathRelease(path);
    /* the dividers */
    set_fill(cg, [NSColor separatorColor]);
    for (int i = 1; i < n; i++)
        CGContextFillRect(cg, CGRectMake(NSMinX(seg[i]), NSMinY(seg[i]) + 4, 1, NSHeight(seg[i]) - 8));
    NSColor *ink = key ? [NSColor labelColor] : [NSColor secondaryLabelColor];
    for (int i = 0; i < n; i++) {
        CGFloat cx = floor(NSMidX(seg[i])) + 0.5, cy = floor(NSMidY(seg[i])) + 0.5;
        CGContextSaveGState(cg);
        set_stroke(cg, ink);
        CGContextSetAlpha(cg, enabled[i] ? 1 : 0.3);
        CGContextSetLineWidth(cg, 1.25);
        CGContextSetLineCap(cg, kCGLineCapRound);
        if (kind[i] == BUTTON_CLOSE && edited && pressed != i) {
            /* unsaved changes: a dot in the close button, as Apple's */
            set_fill(cg, ink);
            CGContextFillEllipseInRect(cg, CGRectMake(cx - 3, cy - 3, 6, 6));
        } else if (kind[i] == BUTTON_CLOSE) {
            CGContextMoveToPoint(cg, cx - 3.5, cy - 3.5);
            CGContextAddLineToPoint(cg, cx + 3.5, cy + 3.5);
            CGContextMoveToPoint(cg, cx - 3.5, cy + 3.5);
            CGContextAddLineToPoint(cg, cx + 3.5, cy - 3.5);
        } else if (kind[i] == BUTTON_MINIATURIZE) {
            CGContextMoveToPoint(cg, cx - 4, cy);
            CGContextAddLineToPoint(cg, cx + 4, cy);
        } else {
            CGContextAddRect(cg, CGRectMake(cx - 3.5, cy - 3.5, 7, 7));
        }
        CGContextStrokePath(cg);
        CGContextRestoreGState(cg);
    }
}

static void
fill_circle(CGContextRef cg, NSRect r, CGFloat red, CGFloat green, CGFloat blue, CGFloat dark)
{
    CGContextSetRGBFillColor(cg, red * dark, green * dark, blue * dark, 1);
    CGContextFillEllipseInRect(cg, NSRectToCGRect(r));
    CGContextSetRGBStrokeColor(cg, 0, 0, 0, 0.12);
    CGContextSetLineWidth(cg, 0.5);
    CGContextStrokeEllipseInRect(cg, NSRectToCGRect(NSInsetRect(r, 0.25, 0.25)));
}

- (void)drawRect:(NSRect)dirty
{
    NSWindow *w = [self window];
    CGContextRef cg = [[NSGraphicsContext currentContext] CGContext];
    if (!cg)
        return;
    CGColorRef bg = [[w backgroundColor] CGColor];
    if (bg)
        CGContextSetFillColorWithColor(cg, bg);
    else
        CGContextSetRGBFillColor(cg, 0.925, 0.925, 0.925, 1);
    CGContextFillRect(cg, NSRectToCGRect(dirty));
}

/*
 * The title bar (and the toolbar's row): a band a little lighter than the
 * background with a hairline under it, and the title, in the frame view's
 * coordinates. NSTitlebarView draws it, over the content where that is full
 * size; the buttons are views in it.
 */
/* As Apple's: a document that autosaves says "Edited" after its title, where others put
   a dot in the close button. */
static BOOL
edited_in_title(NSWindow *w)
{
    id doc = [[w windowController] document];
    return [w isDocumentEdited] && doc && [[doc class] respondsToSelector:@selector(autosavesInPlace)] &&
           [[doc class] autosavesInPlace];
}

- (void)_finchDrawTitlebar:(CGContextRef)cg
{
    NSWindow *w = [self window];
    NSRect b = [self bounds];
    CGFloat t = bar_height([w styleMask]);
    if (t == 0)
        return;
    CGFloat chrome = visible_chrome_height(w);
    NSRect bar = NSMakeRect(0, NSMaxY(b) - chrome, b.size.width, chrome);
    BOOL key = [w isKeyWindow];
    BOOL fieldwork = !FinchThemeIsClassic();
    BOOL line = [w titlebarSeparatorStyle] != NSTitlebarSeparatorStyleNone;
    if (fieldwork) {
        /* slate, a hairline under it, a faint highlight along the top edge, and the key window's green mark */
        if (![w titlebarAppearsTransparent]) {
            set_fill(cg, FinchThemePaletteColor(@"slate") ?: [NSColor controlBackgroundColor]);
            CGContextFillRect(cg, NSRectToCGRect(bar));
            set_fill(cg, [NSColor separatorColor]);
            if (line)
                CGContextFillRect(cg, CGRectMake(0, NSMinY(bar), b.size.width, 1));
        }
        set_fill(cg, FinchThemePaletteColor(@"edgeHighlight") ?: [NSColor highlightColor]);
        CGContextFillRect(cg, CGRectMake(0, NSMaxY(b) - 1, b.size.width, 1));
        if (key) {
            set_fill(cg, [NSColor controlAccentColor]);
            CGFloat mark = FinchThemeMetric(@"keyWindowMarkWidth", 2);
            CGContextFillRect(cg, CGRectMake(0, NSMaxY(b) - mark, b.size.width, mark));
        }
    } else {
        if (![w titlebarAppearsTransparent]) {
            CGContextSetRGBFillColor(cg, key ? 0.965 : 0.945, key ? 0.965 : 0.945, key ? 0.965 : 0.945, 1);
            CGContextFillRect(cg, NSRectToCGRect(bar));
            CGContextSetRGBFillColor(cg, 0, 0, 0, 0.1);
            if (line)
                CGContextFillRect(cg, CGRectMake(0, NSMinY(bar), b.size.width, 0.5));
        }
    }
    /* (a unified toolbar has the title among its items: NSToolbar.m) */
    NSString *title = [w titleVisibility] == NSWindowTitleHidden || unified_toolbar(w) ? nil : [w title];
    if ([title length]) {
        id font = [(id)FINCH_CLASS(NSFont) respondsToSelector:@selector(titleBarFontOfSize:)]
                      ? [(id)FINCH_CLASS(NSFont) titleBarFontOfSize:0]
                      : nil;
        CGColorRef ink = CGColorCreateSRGB(0, 0, 0, key ? 0.85 : 0.45);
        id color = [(id)FINCH_CLASS(NSColor) respondsToSelector:@selector(colorWithCGColor:)]
                       ? [(id)FINCH_CLASS(NSColor) colorWithCGColor:ink]
                       : nil;
        CGColorRelease(ink);
        if (fieldwork)
            color = key ? [NSColor labelColor] : [NSColor secondaryLabelColor];
        NSMutableDictionary *attrs = [NSMutableDictionary dictionary];
        if (font)
            attrs[@"NSFont"] = font;
        if (color)
            attrs[@"NSColor"] = color;
        if ([title respondsToSelector:@selector(sizeWithAttributes:)]) {
            /* (the subtitle, where a toolbar doesn't have it under the title, and "Edited" follow it) */
            NSString *suffix = [[w subtitle] length] ? [@" \u2013 " stringByAppendingString:[w subtitle]] : nil;
            if (edited_in_title(w))
                suffix = [suffix ?: @"" stringByAppendingString:@" \u2014 Edited"];
            NSMutableDictionary *suffixAttrs = [[attrs mutableCopy] autorelease];
            suffixAttrs[@"NSColor"] = [NSColor secondaryLabelColor];
            NSSize size = [title sizeWithAttributes:attrs];
            CGFloat suffixWidth = suffix ? [suffix sizeWithAttributes:suffixAttrs].width : 0;
            CGFloat left = [w _finchTitlebarLeft] + 4, right = [w _finchTitlebarRight] - 4;
            NSButton *doc = [w standardWindowButton:NSWindowDocumentIconButton];
            CGFloat x = floor((b.size.width - size.width - suffixWidth) / 2);
            x = MAX(left + (doc ? 20 : 0), MIN(x, right - size.width - suffixWidth));
            [doc setFrameOrigin:[self convertPoint:NSMakePoint(x - 20, NSMaxY(b) - t + floor((t - 16) / 2)) toView:[doc superview]]];
            CGFloat y = NSMaxY(b) - t + floor((t - size.height) / 2);
            [title drawAtPoint:NSMakePoint(x, y) withAttributes:attrs];
            if (suffix)
                [suffix drawAtPoint:NSMakePoint(x + size.width, y) withAttributes:suffixAttrs];
        }
    }
}

- (BOOL)_inTitlebar:(NSPoint)p
{
    CGFloat t = visible_chrome_height([self window]);
    return t > 0 && p.y >= NSMaxY([self bounds]) - t;
}

/* Moving the window by its title bar or background. */
- (void)mouseDown:(NSEvent *)event
{
    NSWindow *w = [self window];
    NSPoint p = [self convertPoint:[event locationInWindow] fromView:nil];
    if ([self _inTitlebar:p] && [event clickCount] == 2)
        [w _finchTitlebarDoubleClicked];
    else if ([self _inTitlebar:p] || [w isMovableByWindowBackground])
        [w performWindowDragWithEvent:event];
}

@end

#pragma mark - The title bar's views

/*
 * As Apple's, a container over the content with the title bar in it, and the window's
 * buttons in that: apps go up from a button to either and hide or move them.
 */
@interface NSTitlebarContainerView : NSView
@end
@implementation NSTitlebarContainerView
- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)mouseDownCanMoveWindow { return YES; }
@end

@interface NSTitlebarView : NSView
@end

@implementation NSTitlebarView

- (void)drawRect:(NSRect)dirty
{
    CGContextRef cg = [[NSGraphicsContext currentContext] CGContext];
    NSThemeFrame *frame = (NSThemeFrame *)[[self window] _finchFrameView];
    if (!cg || !frame)
        return;
    NSPoint o = [self convertPoint:NSZeroPoint toView:frame];
    CGContextSaveGState(cg);
    CGContextTranslateCTM(cg, -o.x, -o.y);
    [frame _finchDrawTitlebar:cg];
    CGContextRestoreGState(cg);
}

- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)mouseDownCanMoveWindow { return YES; }

@end

/* The close, minimise and zoom buttons. Those side by side look like one piece. */
@interface FinchWindowButton : NSButton {
@public
    int _kind;
    BOOL _pressed;
}
@end

@implementation FinchWindowButton

- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)mouseDownCanMoveWindow { return NO; }
- (BOOL)isFlipped { return NO; }

- (void)setNeedsDisplay:(BOOL)flag
{
    [super setNeedsDisplay:flag];
    if (flag && [self superview]) /* (the others' corners) */
        [[self superview] setNeedsDisplayInRect:NSInsetRect([self frame], -FW_SEGMENT, 0)];
}

- (void)setHidden:(BOOL)hidden
{
    [super setHidden:hidden];
    [self setNeedsDisplay:YES];
}

/* The button of the row that is right beside this one, or nil. */
- (FinchWindowButton *)_finchBeside:(BOOL)right
{
    NSRect f = [self frame];
    for (FinchWindowButton *o in [[self superview] subviews])
        if (o != self && [o isKindOfClass:[FinchWindowButton class]] && ![o isHidden] && NSMinY([o frame]) == NSMinY(f) &&
            fabs(right ? NSMinX([o frame]) - NSMaxX(f) : NSMinX(f) - NSMaxX([o frame])) < 0.5)
            return o;
    return nil;
}

- (void)drawRect:(NSRect)dirty
{
    CGContextRef cg = [[NSGraphicsContext currentContext] CGContext];
    if (!cg)
        return;
    NSWindow *w = [self window];
    BOOL key = [w isKeyWindow], edited = [w isDocumentEdited] && !edited_in_title(w);
    if (FinchThemeIsClassic()) {
        static const CGFloat colours[3][3] = {{0.93, 0.33, 0.30}, {0.96, 0.73, 0.22}, {0.30, 0.76, 0.33}};
        const CGFloat *c = colours[_kind];
        if ([self isEnabled] && key)
            fill_circle(cg, [self bounds], c[0], c[1], c[2], _pressed ? 0.8 : 1);
        else
            fill_circle(cg, [self bounds], 0.82, 0.82, 0.82, 1);
        return;
    }
    FinchWindowButton *first = self, *b;
    for (int i = 0; i < 2 && (b = [first _finchBeside:NO]); i++)
        first = b;
    NSRect seg[3];
    int kind[3], n = 0, pressed = -1;
    BOOL enabled[3];
    for (b = first; b && n < 3; b = [b _finchBeside:YES]) {
        seg[n] = NSOffsetRect([b frame], -NSMinX([self frame]), -NSMinY([self frame]));
        kind[n] = b->_kind;
        enabled[n] = [b isEnabled];
        if (b->_pressed)
            pressed = n;
        n++;
    }
    CGContextSaveGState(cg);
    CGContextClipToRect(cg, NSRectToCGRect([self bounds]));
    draw_fieldwork_controls(cg, seg, kind, n, key, enabled, pressed, edited);
    CGContextRestoreGState(cg);
}

- (void)_finchPress:(BOOL)pressed
{
    if (_pressed == pressed)
        return;
    _pressed = pressed;
    [self setNeedsDisplay:YES];
    [[self window] displayIfNeeded];
}

- (void)mouseDown:(NSEvent *)event
{
    if (![self isEnabled])
        return;
    NSWindow *w = [self window];
    NSEvent *e;
    BOOL inside = YES;
    [self _finchPress:YES];
    while ((e = [w nextEventMatchingMask:NSEventMaskLeftMouseUp | NSEventMaskLeftMouseDragged])) {
        inside = NSPointInRect([self convertPoint:[e locationInWindow] fromView:nil], NSInsetRect([self bounds], -2, -2));
        if ([e type] == NSEventTypeLeftMouseUp)
            break;
        [self _finchPress:inside];
    }
    [[self retain] autorelease];
    [self _finchPress:NO];
    if (inside)
        [self sendAction:[self action] to:[self target]];
}

- (void)performClick:(id)sender
{
    if (![self isEnabled])
        return;
    [[self retain] autorelease];
    [self _finchPress:YES];
    [self _finchPress:NO];
    [self sendAction:[self action] to:[self target]];
}

- (NSAccessibilitySubrole)accessibilitySubrole
{
    return _kind == BUTTON_CLOSE ? NSAccessibilityCloseButtonSubrole
           : _kind == BUTTON_MINIATURIZE ? NSAccessibilityMinimizeButtonSubrole : NSAccessibilityZoomButtonSubrole;
}

@end

/* The represented file's icon before the title; dragging it drags the file. */
@interface NSThemeDocumentButton : NSButton <NSDraggingSource>
@end

@implementation NSThemeDocumentButton

- (BOOL)acceptsFirstMouse:(NSEvent *)event { return YES; }
- (BOOL)acceptsFirstResponder { return NO; }
- (BOOL)mouseDownCanMoveWindow { return NO; }

- (void)mouseDown:(NSEvent *)event
{
    NSWindow *w = [self window];
    NSPoint from = [event locationInWindow];
    NSEvent *e;
    while ((e = [w nextEventMatchingMask:NSEventMaskLeftMouseUp | NSEventMaskLeftMouseDragged]) && [e type] != NSEventTypeLeftMouseUp) {
        NSPoint p = [e locationInWindow];
        if (hypot(p.x - from.x, p.y - from.y) < 4)
            continue;
        NSURL *url = [w representedURL];
        if (!url)
            return;
        NSDraggingItem *item = [[[NSDraggingItem alloc] initWithPasteboardWriter:url] autorelease];
        [item setDraggingFrame:[self bounds] contents:[self image]];
        [self beginDraggingSessionWithItems:@[ item ] event:event source:self];
        return;
    }
}

- (NSDragOperation)draggingSession:(NSDraggingSession *)session sourceOperationMaskForDraggingContext:(NSDraggingContext)context
{
    return NSDragOperationCopy | NSDragOperationLink | NSDragOperationGeneric;
}

@end

static NSButton *
make_window_button(NSWindowButton b, NSWindowStyleMask style)
{
    if (b == NSWindowDocumentIconButton) {
        NSButton *d = [[[NSThemeDocumentButton alloc] initWithFrame:NSMakeRect(0, 0, 16, 16)] autorelease];
        [d setBordered:NO];
        [d setImagePosition:NSImageOnly];
        [d setImageScaling:NSImageScaleProportionallyDown];
        [d setTag:b];
        return d;
    }
    if (b > NSWindowZoomButton)
        return nil;
    NSRect f = button_rect((int)b, NSMakeRect(0, 0, 100, 32), 32);
    f.origin = NSZeroPoint;
    FinchWindowButton *w = [[[FinchWindowButton alloc] initWithFrame:f] autorelease];
    w->_kind = (int)b;
    [w setTag:b];
    [w setAction:b == NSWindowCloseButton ? @selector(_close:) : b == NSWindowMiniaturizeButton ? @selector(miniaturize:)
                                                                                                : @selector(_setNeedsZoom:)];
    return w;
}

#pragma mark - NSWindow

@interface NSObject (FinchLayoutItem)
- (id)_finchLayoutSuperitem; /* NSViewLayout.m */
@end

@interface FinchContentLayoutGuide : NSLayoutGuide
@end
@implementation FinchContentLayoutGuide
- (NSView *)owningView { return [(NSView *)[self _finchLayoutSuperitem] superview]; }
- (NSRect)frame { return [[[self owningView] window] contentLayoutRect]; }
@end


/* Scroll views under the title bar and toolbar adjust their insets to them (NSScrollView.m). */
static void
chrome_changed_in(NSView *v)
{
    if ([v respondsToSelector:@selector(_finchWindowChromeDidChange)])
        [(id)v performSelector:@selector(_finchWindowChromeDidChange)];
    for (NSView *sub in [v subviews])
        chrome_changed_in(sub);
}

static void
chrome_changed(NSWindow *w)
{
    NSView *c = [w contentView];
    if (c)
        chrome_changed_in(c);
}

@implementation NSWindow {
    NSRect _finchLastLayoutRect; /* the contentLayoutRect the scroll views last adjusted to */
    NSRect _frame;
    NSWindowStyleMask _style;
    NSBackingStoreType _backing;
    NSThemeFrame *_frameView;
    NSTitlebarContainerView *_titlebarView;  /* over the content's top; titled windows' */
    FinchWindowButton *_buttons[3];          /* the title bar has them */
    NSThemeDocumentButton *_documentButton;
    NSLayoutGuide *_layoutGuide;             /* contentLayoutGuide, once asked for */
    NSLayoutConstraint *_layoutGuideTop;
    NSString *_subtitle;
    NSTitlebarSeparatorStyle _separatorStyle;
    NSMutableArray<NSTitlebarAccessoryViewController *> *_accessories;
    NSView *_contentView;  /* retained by the frame view */
    NSString *_title, *_representedFilename;
    NSURL *_representedURL;
    id<NSWindowDelegate> _delegate;  /* not retained */
    NSWindowController *_windowController;  /* not retained */
    uint32_t _server;  /* the window-server window, or 0 before it's made */
    CGContextRef _context;
    NSWindowLevel _level;
    NSResponder *_firstResponder;  /* not retained */
    NSResponder *_comingResponder, *_goingResponder; /* while the first responder changes */
    int _changing; /* 1 while the old one resigns, 2 while the new one becomes */
    NSView *_initialFirstResponder;  /* not retained */
    __weak NSView *_mouseDownView; /* where a mouse-down went: drags and the up follow it, unless the click removed it */
    NSColor *_backgroundColor;
    CGFloat _alpha;
    NSSize _minSize, _maxSize, _contentMinSize, _contentMaxSize;
    NSSize _resizing; /* the aspect ratio or the increments, whichever was set last, */
    struct {
        unsigned aspect : 1, contentAspect : 1, contentIncrements : 1; /* and which of the four it is */
    } _resizingKind;
    NSRect _dirty;  /* window coordinates */
    NSWindowCollectionBehavior _collectionBehavior;
    NSInteger _number;
    double _orderStamp;  /* where it was last ordered, front highest (FinchOrderedWindows) */
    NSWindowTabbingMode _tabbingMode;
    NSAppearance *_appearance;
    NSWindowSharingType _sharingType;
    NSPoint _cascadePoint;
    NSString *_frameAutosaveName;
    NSView *_lastMouseView;  /* for entered and exited */
    NSWindow *_parent;
    NSMutableArray *_children;
    NSToolbar *_toolbar;
    NSWindowToolbarStyle _toolbarStyle;
    struct {
        unsigned visible : 1, keyViewsFound : 1;
        unsigned occlusionVisible : 1; /* the occlusion state last posted */
        unsigned key : 1;
        unsigned main : 1;
        unsigned released : 1;
        unsigned opaque : 1;
        unsigned shadow : 1;
        unsigned mouseMoved : 1;
        unsigned autodisplay : 1;
        unsigned oneShot : 1;
        unsigned excluded : 1;
        unsigned hidesOnDeactivate : 1;
        unsigned movable : 1;
        unsigned movableByBackground : 1;
        unsigned documentEdited : 1;
        unsigned ignoresMouse : 1;
        unsigned miniaturized : 1;
        unsigned displaying : 1;
        unsigned flushDisabled : 1;
        unsigned closing : 1;
        unsigned preventsApplicationTermination : 1;
        unsigned titleHidden : 1;
        unsigned titlebarTransparent : 1;
        unsigned restorable : 1;
        unsigned canHide : 1;
        unsigned placingAccessories : 1;
    } _w;
}


+ (NSRect)frameRectForContentRect:(NSRect)rect styleMask:(NSWindowStyleMask)style
{
    rect.size.height += titlebar_height(style);
    return rect;
}

+ (NSRect)contentRectForFrameRect:(NSRect)rect styleMask:(NSWindowStyleMask)style
{
    rect.size.height -= titlebar_height(style);
    return rect;
}

+ (CGFloat)minFrameWidthWithTitle:(NSString *)title styleMask:(NSWindowStyleMask)style
{
    return (style & NSWindowStyleMaskTitled) ? 76 : 0;
}

+ (NSWindowDepth)defaultDepthLimit
{
    return NSWindowDepthTwentyfourBitRGB;
}

/* The instance methods count the toolbar's row, as Apple's do. */
- (NSRect)frameRectForContentRect:(NSRect)rect
{
    rect.size.height += chrome_height(self);
    return rect;
}

- (NSRect)contentRectForFrameRect:(NSRect)rect
{
    rect.size.height -= chrome_height(self);
    return rect;
}

- (instancetype)init
{
    return [self initWithContentRect:NSZeroRect styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered
                               defer:YES];
}

- (instancetype)initWithContentRect:(NSRect)contentRect styleMask:(NSWindowStyleMask)style
                            backing:(NSBackingStoreType)backing defer:(BOOL)flag
{
    self = [super init];
    if (!self)
        return nil;
    _style = style;
    _backing = backing;
    _frame = [[self class] frameRectForContentRect:contentRect styleMask:style];
    _title = @"";
    _alpha = 1;
    _level = NSNormalWindowLevel;
    _minSize = NSMakeSize(0, titlebar_height(style));
    _maxSize = NSMakeSize(FLT_MAX, FLT_MAX);
    _contentMaxSize = NSMakeSize(FLT_MAX, FLT_MAX);
    _resizing = NSMakeSize(1, 1);
    _sharingType = NSWindowSharingReadOnly;
    _number = -1;
    _w.released = YES;
    _w.opaque = YES;
    _w.shadow = YES;
    _w.autodisplay = YES;
    _w.movable = YES;
    _w.restorable = YES;
    _w.canHide = YES;
    _firstResponder = self;
    _frameView = [[NSThemeFrame alloc]
        initWithFrame:NSMakeRect(0, 0, _frame.size.width, _frame.size.height)];
    [_frameView setAutoresizesSubviews:YES];
    [_frameView _finchSetWindow:self];
    NSView *content = [[NSView alloc] initWithFrame:[self _contentFrameInFrameView]];
    [self setContentView:content];
    [content release];
    [self _finchUpdateTitlebarView];
    if (!all_windows)
        all_windows = CFArrayCreateMutable(NULL, 0, NULL);
    CFArrayAppendValue(all_windows, self);
    if (!flag)
        [self _finchServerWindow];
    return self;
}

- (instancetype)initWithContentRect:(NSRect)contentRect styleMask:(NSWindowStyleMask)style
                            backing:(NSBackingStoreType)backing defer:(BOOL)flag screen:(NSScreen *)screen
{
    return [self initWithContentRect:contentRect styleMask:style backing:backing defer:flag];
}

+ (instancetype)windowWithContentViewController:(NSViewController *)controller
{
    NSView *view = [controller view];
    /* The view's size, or else the controller's preferred size, or else what the view's
       content needs (an NSHostingView's, for one, sizes itself only by layout). */
    NSRect rect = [view frame];
    if (NSIsEmptyRect(rect))
        rect.size = [controller preferredContentSize];
    if (rect.size.width <= 0 || rect.size.height <= 0)
        rect.size = [view fittingSize];
    rect.origin = NSZeroPoint;
    NSWindow *w = [[self alloc] initWithContentRect:rect
                                          styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable |
                                                    NSWindowStyleMaskMiniaturizable | NSWindowStyleMaskResizable
                                            backing:NSBackingStoreBuffered defer:YES];
    [w setContentViewController:controller];
    [w setReleasedWhenClosed:NO];
    return [w autorelease];
}

- (void)dealloc
{
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    for (NSTitlebarAccessoryViewController *c in _accessories)
        [c _finchSetAccessoryWindow:nil];
    [_accessories release];
    _accessories = nil;
    CFIndex i = CFArrayGetFirstIndexOfValue(all_windows, CFRangeMake(0, CFArrayGetCount(all_windows)), self);
    if (i != kCFNotFound)
        CFArrayRemoveValueAtIndex(all_windows, i);
    [self _finchDestroyServerWindow];
    [_frameView _finchSetWindow:nil];
    [_frameView release];
    [_layoutGuide release];
    [_layoutGuideTop release];
    [_subtitle release];
    [_titlebarView release];
    [_title release];
    [_representedFilename release];
    [_representedURL release];
    [_backgroundColor release];
    [_appearance release];
    [_frameAutosaveName release];
    [_children release];
    [_toolbar release];
    [super dealloc];
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %p>", [self class], self];
}

/* All windows, front to back as far as Finch knows (creation order otherwise). */
FINCH_PRIVATE NSArray *
FinchAllWindows(void)
{
    return all_windows ? [NSArray arrayWithArray:(NSArray *)all_windows] : @[];
}

/* The app's visible windows front to back: by level, then as last ordered. */
NSArray *
FinchOrderedWindows(void)
{
    NSMutableArray *a = [NSMutableArray array];
    for (NSWindow *w in (NSArray *)all_windows)
        if ([w isVisible])
            [a addObject:w];
    [a sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSWindow *x, NSWindow *y) {
        if ([x level] != [y level])
            return [x level] > [y level] ? NSOrderedAscending : NSOrderedDescending;
        if (x->_orderStamp != y->_orderStamp)
            return x->_orderStamp > y->_orderStamp ? NSOrderedAscending : NSOrderedDescending;
        return NSOrderedSame;
    }];
    return a;
}

NSWindow *
FinchWindowForNumber(NSInteger number)
{
    if (number <= 0)
        return nil;
    for (NSWindow *w in (NSArray *)all_windows)
        if (w->_number == number)
            return w;
    return nil;
}

#pragma mark - The window server

static FWSRect
server_rect(NSRect frame)
{
    NSRect screen = [[NSScreen mainScreen] frame];
    return (FWSRect){frame.origin.x, NSMaxY(screen) - NSMaxY(frame), frame.size.width, frame.size.height};
}

static uint32_t
server_flags(NSWindow *w)
{
    return (w->_w.opaque && w->_alpha >= 1 ? FWS_WINDOW_OPAQUE : 0) | (w->_w.shadow ? FWS_WINDOW_SHADOW : 0) |
           (w->_w.ignoresMouse ? FWS_WINDOW_IGNORES_MOUSE : 0) |
           (w->_sharingType == NSWindowSharingNone ? FWS_WINDOW_PRIVATE : 0) |
           (w->_sharingType == NSWindowSharingReadWrite ? FWS_WINDOW_WRITABLE : 0) |
           ((w->_style & NSWindowStyleMaskTitled) ? FWS_WINDOW_TITLED : 0) |
           ((w->_style & NSWindowStyleMaskNonactivatingPanel) ? FWS_WINDOW_NONACTIVATING : 0);
}

- (uint32_t)_finchServerWindow
{
    if (_server)
        return _server;
    if (!FWSConnect())
        return 0;
    _server = FWSCreateWindow(server_rect(_frame), (int32_t)_level, server_flags(self));
    if (!_server)
        return 0;
    _number = _server;
    FWSSetWindowTitle(_server, [_title UTF8String]);
    if (_alpha < 1)
        FWSSetWindowAlpha(_server, _alpha);
    [self _finchTellResizing];
    [self _finchMakeContext];
    _dirty = NSMakeRect(0, 0, _frame.size.width, _frame.size.height);
    return _server;
}

- (void)_finchMakeContext
{
    if (_context)
        CGContextRelease(_context);
    _context = _server ? FWSCreateWindowContext(_server) : NULL;
}

- (void)_finchDestroyServerWindow
{
    if (_context)
        CGContextRelease(_context);
    _context = NULL;
    if (_server)
        FWSDestroyWindow(_server);
    _server = 0;
    [self _finchTellResizing];
}

/* The window server's window, or 0 before there is one (it isn't made). */
- (uint32_t)_finchServerNumber { return _server; }

- (CGContextRef)_finchCGContext
{
    [self _finchServerWindow];
    return _context;
}

- (void)_finchFlushDrawing
{
    if (_server && !_w.flushDisabled)
        FWSFlushWindow(_server, (FWSRect){0, 0, 0, 0});
}

/* FINCH_TRACE_DISPLAY=1: each invalidation (and its thread) and each display pass */
static int
trace_display(void)
{
    static int on = -1;
    if (on < 0)
        on = getenv("FINCH_TRACE_DISPLAY") != NULL;
    return on;
}

- (void)_finchInvalidateRect:(NSRect)rect
{
    rect = NSIntersectionRect(rect, NSMakeRect(0, 0, _frame.size.width, _frame.size.height));
    if (trace_display())
        fprintf(stderr, "display: invalidate %s %s%s\n", NSStringFromRect(rect).UTF8String,
                [NSThread isMainThread] ? "main" : "OFF MAIN", _w.displaying ? " (while displaying)" : "");
    if (NSIsEmptyRect(rect))
        return;
    _dirty = NSIsEmptyRect(_dirty) ? rect : NSUnionRect(_dirty, rect);
    FinchApplicationNeedsDisplay();
}

#pragma mark - Drawing

- (BOOL)viewsNeedDisplay { return !NSIsEmptyRect(_dirty); }
- (void)setViewsNeedDisplay:(BOOL)flag
{
    if (flag)
        [self _finchInvalidateRect:NSMakeRect(0, 0, _frame.size.width, _frame.size.height)];
    else
        _dirty = NSZeroRect;
}
- (BOOL)isAutodisplay { return _w.autodisplay; }
- (void)setAutodisplay:(BOOL)flag { _w.autodisplay = flag; }
- (BOOL)isFlushWindowDisabled { return _w.flushDisabled; }
- (void)disableFlushWindow { _w.flushDisabled = YES; }
- (void)enableFlushWindow { _w.flushDisabled = NO; }
- (void)flushWindow { [self _finchFlushDrawing]; }
- (void)flushWindowIfNeeded { [self _finchFlushDrawing]; }
- (BOOL)canStoreColor { return YES; }
- (void)useOptimizedDrawing:(BOOL)flag {}
- (void)disableScreenUpdatesUntilFlush {}
- (NSGraphicsContext *)graphicsContext
{
    CGContextRef cg = [self _finchCGContext];
    return cg ? [NSGraphicsContext graphicsContextWithCGContext:cg flipped:NO] : nil;
}

- (void)display
{
    [self setViewsNeedDisplay:YES];
    [self displayIfNeeded];
}

/* Whenever the title bar and toolbar come to cover a different part of the content (a
   toolbar filled in later, say), the scroll views under them adjust their insets. */
static void
check_chrome(NSWindow *w, NSRect *last)
{
    NSRect r = [w contentLayoutRect];
    if (!NSEqualRects(r, *last)) {
        *last = r;
        chrome_changed(w);
    }
}

- (void)displayIfNeeded
{
    if (!_w.visible || _w.displaying)
        return;
    check_chrome(self, &_finchLastLayoutRect);
    /* layout first, even with nothing to draw: it can resize the window (and so dirty it) */
    if (NSIsEmptyRect(_dirty)) {
        _w.displaying = YES;
        [_frameView layoutSubtreeIfNeeded];
        _w.displaying = NO;
        [self _finchUpdateTracking];
        if (NSIsEmptyRect(_dirty))
            return;
    }
    if (![self _finchCGContext]) {
        [self _finchUpdateTracking];
        return;
    }
    _w.displaying = YES;
    /* layout can resize the window, which replaces its context: take the context after it */
    [_frameView layoutSubtreeIfNeeded];
    CGContextRef cg = [self _finchCGContext];
    if (!cg) {
        _w.displaying = NO;
        return;
    }
    NSRect dirty = NSIntegralRect(_dirty);
    _dirty = NSZeroRect;
    if (trace_display())
        fprintf(stderr, "display: draw %s of %s\n", NSStringFromRect(dirty).UTF8String, [[self title] UTF8String]);
    CGContextSaveGState(cg);
    CGContextClipToRect(cg, NSRectToCGRect(dirty));
    CGContextClearRect(cg, NSRectToCGRect(dirty));
    @try {
        FinchViewDrawTree(_frameView, cg, dirty, NO);
    } @finally {
        CGContextRestoreGState(cg);
        _w.displaying = NO;
    }
    [self _finchUpdateTracking];
    CGContextFlush(cg);
    if (!_w.flushDisabled)
        FWSFlushWindow(_server, (FWSRect){dirty.origin.x, _frame.size.height - NSMaxY(dirty), dirty.size.width,
                                          dirty.size.height});
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidUpdateNotification object:self];
}

- (void)update
{
    if ([_toolbar isVisible])
        [_toolbar validateVisibleItems];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidUpdateNotification object:self];
}

- (NSBackingStoreType)backingType { return _backing; }
- (void)setBackingType:(NSBackingStoreType)type { _backing = type; }

- (CGFloat)backingScaleFactor
{
    NSScreen *s = [self screen];
    return s ? [s backingScaleFactor] : FinchDefaultBackingScale();
}

- (NSRect)convertRectToBacking:(NSRect)r
{
    CGFloat s = [self backingScaleFactor];
    return NSMakeRect(r.origin.x * s, r.origin.y * s, r.size.width * s, r.size.height * s);
}

- (NSRect)convertRectFromBacking:(NSRect)r
{
    CGFloat s = [self backingScaleFactor];
    return NSMakeRect(r.origin.x / s, r.origin.y / s, r.size.width / s, r.size.height / s);
}

- (NSPoint)convertPointToBacking:(NSPoint)p { CGFloat s = [self backingScaleFactor]; return NSMakePoint(p.x * s, p.y * s); }
- (NSPoint)convertPointFromBacking:(NSPoint)p { CGFloat s = [self backingScaleFactor]; return NSMakePoint(p.x / s, p.y / s); }
- (NSRect)backingAlignedRect:(NSRect)rect options:(NSAlignmentOptions)options
{
    return [self convertRectFromBacking:NSIntegralRectWithOptions([self convertRectToBacking:rect], options)];
}

- (NSRect)convertRectToScreen:(NSRect)r
{
    return NSOffsetRect(r, _frame.origin.x, _frame.origin.y);
}

- (NSRect)convertRectFromScreen:(NSRect)r
{
    return NSOffsetRect(r, -_frame.origin.x, -_frame.origin.y);
}

- (NSPoint)convertPointToScreen:(NSPoint)p
{
    return NSMakePoint(p.x + _frame.origin.x, p.y + _frame.origin.y);
}

- (NSPoint)convertPointFromScreen:(NSPoint)p
{
    return NSMakePoint(p.x - _frame.origin.x, p.y - _frame.origin.y);
}

- (NSPoint)convertBaseToScreen:(NSPoint)p { return [self convertPointToScreen:p]; }
- (NSPoint)convertScreenToBase:(NSPoint)p { return [self convertPointFromScreen:p]; }

- (NSPoint)mouseLocationOutsideOfEventStream
{
    return [self convertPointFromScreen:[NSEvent mouseLocation]];
}

#pragma mark - Views

- (NSRect)_contentFrameInFrameView
{
    NSRect r = NSMakeRect(0, 0, _frame.size.width, _frame.size.height);
    r.size.height -= chrome_height(self);
    return r;
}

- (__kindof NSView *)contentView { return _contentView; }

- (void)setContentView:(NSView *)view
{
    if (view == _contentView)
        return;
    NSView *old = _contentView;
    if (old) {
        [[old retain] autorelease];
        [old removeFromSuperview];
    }
    _contentView = view;
    if (view) {
        [view setFrame:[self _contentFrameInFrameView]];
        [_frameView addSubview:view positioned:NSWindowBelow relativeTo:nil];  /* under the title bar and toolbar */
        [view setNextResponder:self];
        [self _finchPlaceLayoutGuide];
        if (_firstResponder == old && old)
            [self _finchResetFirstResponder];
    }
    [_frameView setNeedsDisplay:YES];
}

- (NSViewController *)contentViewController
{
    return objc_getAssociatedObject(self, @selector(contentViewController));
}

- (void)setContentViewController:(NSViewController *)controller
{
    objc_setAssociatedObject(self, @selector(contentViewController), controller, OBJC_ASSOCIATION_RETAIN);
    NSView *v = [controller view];
    if (v) {
        NSRect frame = [v frame];
        [self setContentSize:frame.size];
        [self setContentView:v];
    }
    NSString *title = [controller title];
    if (title)
        [self setTitle:title];
}

/* The part of the frame the title bar and toolbar leave clear, also when the content runs under them. */
- (NSRect)contentLayoutRect
{
    NSRect r = NSMakeRect(0, 0, _frame.size.width, _frame.size.height);
    r.size.height -= visible_chrome_height(self);
    return r;
}

/* contentLayoutRect for constraints. It says it's the frame view's, as Apple's does; it is laid out with the
   content view, whose constraints are solved apart from those of the views around it (NSViewLayout.m). */
- (id)contentLayoutGuide
{
    if (!_layoutGuide) {
        _layoutGuide = [[FinchContentLayoutGuide alloc] init];
        [_layoutGuide setIdentifier:@"NSWindow-contentLayoutGuide"];
        [self _finchPlaceLayoutGuide];
    }
    return _layoutGuide;
}

- (void)_finchPlaceLayoutGuide
{
    CGFloat over = visible_chrome_height(self) - chrome_height(self);
    if (!_layoutGuide || !_contentView)
        return;
    if ([(id)_layoutGuide _finchLayoutSuperitem] == _contentView) {
        [_layoutGuideTop setConstant:over];
        return;
    }
    [_contentView addLayoutGuide:_layoutGuide];
    [_layoutGuideTop release];
    _layoutGuideTop = [[[_layoutGuide topAnchor] constraintEqualToAnchor:[_contentView topAnchor] constant:over] retain];
    [NSLayoutConstraint activateConstraints:@[
        _layoutGuideTop, [[_layoutGuide leftAnchor] constraintEqualToAnchor:[_contentView leftAnchor]],
        [[_layoutGuide rightAnchor] constraintEqualToAnchor:[_contentView rightAnchor]],
        [[_layoutGuide bottomAnchor] constraintEqualToAnchor:[_contentView bottomAnchor]]
    ]];
}

- (NSView *)_finchFrameView { return _frameView; }

- (NSResponder *)firstResponder { return _firstResponder; }
- (NSView *)initialFirstResponder { return _initialFirstResponder ?: (_w.keyViewsFound ? _contentView : nil); }
- (void)setInitialFirstResponder:(NSView *)view { _initialFirstResponder = view; }

/*
 * As Apple's: the old first responder must agree to resign; the new one is
 * asked only to become (not whether it accepts). If it refuses, or isn't in
 * this window, the window itself becomes first responder.
 */
- (BOOL)makeFirstResponder:(NSResponder *)responder
{
    if (responder == _firstResponder)
        return YES;
    /* who is coming and going, for WebKit's views to ask while they resign and become */
    NSResponder *coming = _comingResponder, *going = _goingResponder;
    NSControl *was = [_firstResponder isKindOfClass:[NSControl class]] ? [[(NSControl *)_firstResponder retain] autorelease] : nil;
    int changing = _changing;
    _comingResponder = responder;
    _goingResponder = _firstResponder;
    BOOL made = [self _finchChangeFirstResponder:responder];
    _comingResponder = coming;
    _goingResponder = going;
    _changing = changing;
    /* the focus ring goes with it (FinchLook.m) */
    if ([was window] == self)
        [was setNeedsDisplay:YES];
    if ([_firstResponder isKindOfClass:[NSControl class]])
        [(NSControl *)_firstResponder setNeedsDisplay:YES];
    return made;
}

/* (as Apple's, answered only to a responder that is resigning, or becoming) */
- (id)_newFirstResponderAfterResigning
{
    if (_changing != 1)
        [NSException raise:NSInternalInconsistencyException format:@"%s outside of resignFirstResponder", sel_getName(_cmd)];
    return _comingResponder;
}
- (id)_oldFirstResponderBeforeBecoming
{
    if (_changing != 2)
        [NSException raise:NSInternalInconsistencyException format:@"%s outside of becomeFirstResponder", sel_getName(_cmd)];
    return _goingResponder;
}

- (BOOL)_finchChangeFirstResponder:(NSResponder *)responder
{
    NSResponder *old = _firstResponder;
    _changing = 1;
    if (old && old != self && ![old resignFirstResponder])
        return NO;
    _changing = 2;
    [self willChangeValueForKey:@"firstResponder"];
    @try {
        _firstResponder = self;
        if (!responder || responder == self)
            return YES;
        if ([responder isKindOfClass:[NSView class]] && [(NSView *)responder window] != self)
            return YES;
        if (![responder becomeFirstResponder])
            return NO;
        /* Unless becoming first responder handed it on (a text field to its field editor). */
        if (_firstResponder == self)
            _firstResponder = responder;
        return YES;
    } @finally {
        [self didChangeValueForKey:@"firstResponder"];
    }
}

- (void)_finchResetFirstResponder
{
    if (_firstResponder == self)
        return;
    [self willChangeValueForKey:@"firstResponder"];
    _firstResponder = self;
    [self didChangeValueForKey:@"firstResponder"];
}

- (void)selectNextKeyView:(id)sender
{
    NSView *start = [_firstResponder isKindOfClass:[NSView class]] ? (NSView *)_firstResponder : _initialFirstResponder;
    NSView *next = start ? [start nextValidKeyView] : nil;
    if (!next && [_initialFirstResponder canBecomeKeyView])
        next = _initialFirstResponder;
    if (next)
        [self makeFirstResponder:next];
}

- (void)selectPreviousKeyView:(id)sender
{
    NSView *start = [_firstResponder isKindOfClass:[NSView class]] ? (NSView *)_firstResponder : _initialFirstResponder;
    NSView *prev = start ? [start previousValidKeyView] : nil;
    if (prev)
        [self makeFirstResponder:prev];
}

- (void)selectKeyViewFollowingView:(NSView *)view
{
    NSView *next = [view nextValidKeyView];
    if (next)
        [self makeFirstResponder:next];
}

- (void)selectKeyViewPrecedingView:(NSView *)view
{
    NSView *prev = [view previousValidKeyView];
    if (prev)
        [self makeFirstResponder:prev];
}

- (NSSelectionDirection)keyViewSelectionDirection { return NSDirectSelection; }
- (BOOL)autorecalculatesKeyViewLoop { return NO; }
- (void)setAutorecalculatesKeyViewLoop:(BOOL)flag {}
- (void)recalculateKeyViewLoop
{
    NSMutableArray<NSView *> *views = [NSMutableArray array];
    [_contentView _finchAddKeyViewsTo:views];
    NSView *last = [views lastObject];
    for (NSView *v in views) {
        [last setNextKeyView:v];
        last = v;
    }
}

/* A window that shows for the first time finds its own key view loop, unless it was given where to begin. */
- (void)_finchFindKeyViews
{
    if (_w.keyViewsFound || ![self canBecomeKeyWindow])
        return;
    _w.keyViewsFound = YES;
    if (!_initialFirstResponder)
        [self recalculateKeyViewLoop];
    [self _finchFocusInitially];
}

- (void)_finchFocusInitially
{
    NSView *first = [self initialFirstResponder];
    if (_firstResponder != self || !first)
        return;
    if (![first canBecomeKeyView])
        first = [first nextValidKeyView];
    if (first)
        [self makeFirstResponder:first];
}

#pragma mark - Properties

- (NSString *)title { return _title; }

- (void)setTitle:(NSString *)title
{
    if (!title)
        title = @"";
    [_title autorelease];
    _title = [title copy];
    if (_server)
        FWSSetWindowTitle(_server, [_title UTF8String]);
    [_titlebarView setNeedsDisplay:YES];
    if (unified_toolbar(self))
        [[_toolbar _finchView] setNeedsLayout:YES];
    [_toolbar _finchChanged];
    FinchWindowTabTitleChanged(self);
    FinchWindowsMenuForget(self);
}

/* What a unified toolbar shows of the title, after the items that navigate; nil: nothing. */
- (NSString *)_finchToolbarTitle
{
    if (!unified_toolbar(self) || [self titleVisibility] == NSWindowTitleHidden || !bar_height(_style))
        return nil;
    return edited_in_title(self) ? [[self title] stringByAppendingString:@" \u2014 Edited"] : [self title];
}

/* What a unified toolbar shows under the title. */
- (NSString *)_finchToolbarSubtitle { return [self _finchToolbarTitle] ? _subtitle : nil; }

- (NSString *)subtitle { return _subtitle ?: @""; }
- (void)setSubtitle:(NSString *)subtitle
{
    [_subtitle autorelease];
    _subtitle = [subtitle copy];
    [_titlebarView setNeedsDisplay:YES];
    if (unified_toolbar(self))
        [[_toolbar _finchView] setNeedsLayout:YES];
    [_toolbar _finchChanged];
}
- (NSString *)representedFilename { return _representedFilename ?: @""; }
- (void)setRepresentedFilename:(NSString *)name { [_representedFilename autorelease]; _representedFilename = [name copy]; }
- (NSURL *)representedURL { return _representedURL; }
- (void)setRepresentedURL:(NSURL *)url
{
    [_representedURL autorelease];
    _representedURL = [url copy];
    [self _finchPlaceButtons];
}
- (void)setTitleWithRepresentedFilename:(NSString *)filename
{
    [self setRepresentedFilename:filename];
    [self setTitle:[filename lastPathComponent]];
}
- (NSWindowTitleVisibility)titleVisibility { return _w.titleHidden ? NSWindowTitleHidden : NSWindowTitleVisible; }
- (void)setTitleVisibility:(NSWindowTitleVisibility)v
{
    _w.titleHidden = v == NSWindowTitleHidden;
    [_frameView setNeedsDisplay:YES];
    [_titlebarView setNeedsDisplay:YES];
    chrome_changed(self);
}
- (BOOL)titlebarAppearsTransparent { return _w.titlebarTransparent; }
- (void)setTitlebarAppearsTransparent:(BOOL)flag
{
    _w.titlebarTransparent = flag;
    [_frameView setNeedsDisplay:YES];
    [_titlebarView setNeedsDisplay:YES];
    chrome_changed(self);
}
- (NSWindowStyleMask)styleMask { return _style; }

- (void)setStyleMask:(NSWindowStyleMask)style
{
    NSRect content = [self contentRectForFrameRect:_frame];
    _style = style;
    NSRect frame = [self frameRectForContentRect:content];
    [self setFrame:frame display:YES];
    [self _finchToolbarChangedFrom:chrome_height(self)];  /* the toolbar's row and the title bar */
    [_buttons[BUTTON_CLOSE] setEnabled:(style & NSWindowStyleMaskClosable) != 0];
    [_buttons[BUTTON_MINIATURIZE] setEnabled:(style & NSWindowStyleMaskMiniaturizable) != 0];
    [_buttons[BUTTON_ZOOM] setEnabled:(style & NSWindowStyleMaskResizable) != 0];
    chrome_changed(self);
    [self _finchTellResizing];
}

- (id<NSWindowDelegate>)delegate { return _delegate; }

- (void)setDelegate:(id<NSWindowDelegate>)delegate
{
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    if (_delegate)
        [nc removeObserver:_delegate name:nil object:self];
    _delegate = delegate;
    if (!delegate)
        return;
    static const struct {
        const char *selector;
        NSNotificationName const *name;
    } hooks[] = {
        {"windowDidBecomeKey:", &NSWindowDidBecomeKeyNotification},
        {"windowDidBecomeMain:", &NSWindowDidBecomeMainNotification},
        {"windowDidResignKey:", &NSWindowDidResignKeyNotification},
        {"windowDidResignMain:", &NSWindowDidResignMainNotification},
        {"windowDidMove:", &NSWindowDidMoveNotification},
        {"windowWillEnterFullScreen:", &NSWindowWillEnterFullScreenNotification},
        {"windowDidEnterFullScreen:", &NSWindowDidEnterFullScreenNotification},
        {"windowWillExitFullScreen:", &NSWindowWillExitFullScreenNotification},
        {"windowDidExitFullScreen:", &NSWindowDidExitFullScreenNotification},
        {"windowWillMove:", &NSWindowWillMoveNotification},
        {"windowDidResize:", &NSWindowDidResizeNotification},
        {"windowWillClose:", &NSWindowWillCloseNotification},
        {"windowDidUpdate:", &NSWindowDidUpdateNotification},
        {"windowDidExpose:", &NSWindowDidExposeNotification},
        {"windowDidMiniaturize:", &NSWindowDidMiniaturizeNotification},
        {"windowDidDeminiaturize:", &NSWindowDidDeminiaturizeNotification},
        {"windowWillMiniaturize:", &NSWindowWillMiniaturizeNotification},
        {"windowDidChangeScreen:", &NSWindowDidChangeScreenNotification},
        {"windowDidChangeBackingProperties:", &NSWindowDidChangeBackingPropertiesNotification},
        {"windowWillStartLiveResize:", &NSWindowWillStartLiveResizeNotification},
        {"windowDidEndLiveResize:", &NSWindowDidEndLiveResizeNotification},
        {"windowDidChangeOcclusionState:", &NSWindowDidChangeOcclusionStateNotification},
    };
    for (size_t i = 0; i < sizeof hooks / sizeof *hooks; i++) {
        SEL sel = sel_registerName(hooks[i].selector);
        if (*hooks[i].name && [(id)delegate respondsToSelector:sel])
            [nc addObserver:delegate selector:sel name:*hooks[i].name object:self];
    }
}

- (NSWindowController *)windowController { return _windowController; }
- (void)setWindowController:(NSWindowController *)controller
{
    _windowController = controller;
    [self setNextResponder:controller];
}

- (NSInteger)windowNumber { return _number; }
- (NSWindowLevel)level { return _level; }

- (void)setLevel:(NSWindowLevel)level
{
    _level = level;
    if (_server)
        FWSSetWindowLevel(_server, (int32_t)level);
}

- (CGFloat)alphaValue { return _alpha; }

- (void)setAlphaValue:(CGFloat)alpha
{
    _alpha = alpha;
    if (_server) {
        FWSSetWindowAlpha(_server, alpha);
        FWSSetWindowFlags(_server, server_flags(self));
    }
}

- (BOOL)isOpaque { return _w.opaque; }
- (void)setOpaque:(BOOL)flag
{
    _w.opaque = flag;
    if (_server)
        FWSSetWindowFlags(_server, server_flags(self));
}
- (BOOL)hasShadow { return _w.shadow; }
- (void)setHasShadow:(BOOL)flag
{
    _w.shadow = flag;
    if (_server)
        FWSSetWindowFlags(_server, server_flags(self));
}
- (void)invalidateShadow {}
- (BOOL)ignoresMouseEvents { return _w.ignoresMouse; }
- (void)setIgnoresMouseEvents:(BOOL)flag
{
    _w.ignoresMouse = flag;
    if (_server)
        FWSSetWindowFlags(_server, server_flags(self));
}

- (NSColor *)backgroundColor
{
    if (_backgroundColor)
        return _backgroundColor;
    id cls = FINCH_CLASS(NSColor);
    return [cls respondsToSelector:@selector(windowBackgroundColor)] ? [cls windowBackgroundColor] : nil;
}

- (void)setBackgroundColor:(NSColor *)color
{
    [_backgroundColor autorelease];
    _backgroundColor = [color retain];
    [_frameView setNeedsDisplay:YES];
}

- (BOOL)isReleasedWhenClosed { return _w.released; }
- (void)setReleasedWhenClosed:(BOOL)flag { _w.released = flag; }
- (BOOL)acceptsMouseMovedEvents { return _w.mouseMoved; }
- (void)setAcceptsMouseMovedEvents:(BOOL)flag { _w.mouseMoved = flag; }
- (BOOL)isOneShot { return _w.oneShot; }
- (void)setOneShot:(BOOL)flag { _w.oneShot = flag; }
- (BOOL)isExcludedFromWindowsMenu { return _w.excluded; }
- (void)setExcludedFromWindowsMenu:(BOOL)flag
{
    _w.excluded = flag;
    FinchWindowsMenuChanged();
}
- (BOOL)hidesOnDeactivate { return _w.hidesOnDeactivate; }
- (void)setHidesOnDeactivate:(BOOL)flag { _w.hidesOnDeactivate = flag; }
- (BOOL)canHide { return _w.canHide; }
- (void)setCanHide:(BOOL)flag { _w.canHide = flag; }
- (BOOL)isMovable { return _w.movable; }
- (void)setMovable:(BOOL)flag { _w.movable = flag; }
- (BOOL)isMovableByWindowBackground { return _w.movableByBackground; }
- (void)setMovableByWindowBackground:(BOOL)flag { _w.movableByBackground = flag; }
- (BOOL)isDocumentEdited { return _w.documentEdited; }
- (void)setDocumentEdited:(BOOL)flag
{
    if (_w.documentEdited == (unsigned)flag)
        return;
    _w.documentEdited = flag;
    [_titlebarView setNeedsDisplay:YES];  /* the close button's dot, or "Edited" after the title */
}
- (BOOL)isRestorable { return _w.restorable; }
- (void)setRestorable:(BOOL)flag { _w.restorable = flag; }
- (BOOL)worksWhenModal { return NO; }
- (BOOL)isFloatingPanel { return NO; }
- (BOOL)isModalPanel { return NO; }
- (BOOL)isSheet { return NO; }
- (BOOL)isMiniaturizable { return (_style & NSWindowStyleMaskMiniaturizable) != 0; }
- (BOOL)isResizable { return (_style & NSWindowStyleMaskResizable) != 0; }
- (BOOL)isZoomable { return (_style & NSWindowStyleMaskResizable) != 0; }
- (BOOL)isMiniaturized { return _w.miniaturized; }
- (BOOL)showsResizeIndicator { return NO; }
- (void)setShowsResizeIndicator:(BOOL)flag {}
- (BOOL)showsToolbarButton { return NO; }
- (void)setShowsToolbarButton:(BOOL)flag {}
- (NSWindowCollectionBehavior)collectionBehavior { return _collectionBehavior; }
- (void)setCollectionBehavior:(NSWindowCollectionBehavior)b { _collectionBehavior = b; }
- (NSWindowAnimationBehavior)animationBehavior { return NSWindowAnimationBehaviorDefault; }
- (void)setAnimationBehavior:(NSWindowAnimationBehavior)b {}
- (NSWindowTabbingMode)tabbingMode { return _tabbingMode; }
- (void)setTabbingMode:(NSWindowTabbingMode)mode { _tabbingMode = mode; }
static BOOL no_automatic_tabs;
+ (BOOL)allowsAutomaticWindowTabbing { return !no_automatic_tabs; }
+ (void)setAllowsAutomaticWindowTabbing:(BOOL)flag { no_automatic_tabs = !flag; }
+ (NSWindowUserTabbingPreference)userTabbingPreference
{
    NSString *mode = [[NSUserDefaults standardUserDefaults] stringForKey:@"AppleWindowTabbingMode"];
    return [mode isEqualToString:@"always"]   ? NSWindowUserTabbingPreferenceAlways
           : [mode isEqualToString:@"manual"] ? NSWindowUserTabbingPreferenceManual
                                              : NSWindowUserTabbingPreferenceInFullScreen;
}
- (NSWindowSharingType)sharingType { return _sharingType; }
- (void)setSharingType:(NSWindowSharingType)type
{
    _sharingType = type;
    if (_server)
        FWSSetWindowFlags(_server, server_flags(self));
}
- (NSWindowOcclusionState)occlusionState { return _w.occlusionVisible ? NSWindowOcclusionStateVisible : 0; }

/* As Apple's window server does, the occlusion state follows ordering a moment later,
   with a notification when it changes. */
- (void)_finchOcclusionMayHaveChanged
{
    dispatch_async(dispatch_get_main_queue(), ^{
        if (_w.occlusionVisible == _w.visible)
            return;
        _w.occlusionVisible = _w.visible;
        [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidChangeOcclusionStateNotification object:self];
    });
}
- (NSAppearance *)appearance { return _appearance; }
- (void)setAppearance:(NSAppearance *)appearance
{
    NSAppearanceName before = [[self effectiveAppearance] name];
    [_appearance autorelease];
    _appearance = [appearance retain];
    if (![[[self effectiveAppearance] name] isEqualToString:before] && _frameView)
        FinchViewAppearanceDidChange(_frameView, YES);
}
- (NSAppearance *)effectiveAppearance { return _appearance ?: [NSApp effectiveAppearance]; }
void
FinchWindowAppearanceDidChange(NSWindow *window) /* the app's, which it has */
{
    [window willChangeValueForKey:@"effectiveAppearance"];
    [window didChangeValueForKey:@"effectiveAppearance"];
    if (window->_frameView)
        FinchViewAppearanceDidChange(window->_frameView, YES);
}
- (NSToolbar *)toolbar { return _toolbar; }
- (void)setToolbar:(NSToolbar *)toolbar
{
    if (toolbar == _toolbar)
        return;
    [_toolbar _finchSetWindow:nil];
    [[_toolbar _finchView] removeFromSuperview];
    CGFloat before = chrome_height(self);
    [_toolbar autorelease];
    _toolbar = [toolbar retain];
    [toolbar _finchSetWindow:self];
    [self _finchToolbarChangedFrom:before];
    chrome_changed(self);
}

/* Showing or hiding the toolbar grows or shrinks the frame, keeping the content's size and the top edge. */
- (void)_finchToolbarChanged
{
    [self _finchToolbarChangedFrom:-1];
}

- (void)_finchToolbarChangedFrom:(CGFloat)before
{
    NSView *row = [_toolbar _finchView];
    CGFloat t = bar_height(_style);
    BOOL shown = t && [_toolbar isVisible];
    if (before < 0)
        before = !titlebar_height(_style) ? 0
                 : accessories_height(self) + tabs_height(self) +
                       (shown ? t
                        : (_toolbarStyle == NSWindowToolbarStyleUnified || _toolbarStyle == NSWindowToolbarStyleUnifiedCompact)
                            ? MAX(t, UNIFIED_BAND) : t + FinchToolbarHeight);
    CGFloat after = chrome_height(self);
    if (after != before) {
        NSRect f = _frame;
        f.size.height += after - before;
        f.origin.y -= after - before;
        [self setFrame:f display:NO];
    }
    if (shown && unified_toolbar(self)) {
        CGFloat band = bars_height(self), left = [self _finchTitlebarLeft] + 4;
        [row setFrame:NSMakeRect(left, _frame.size.height - band, [self _finchTitlebarRight] - left, band)];
        [row setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
        if ([row superview] != _frameView)
            [_frameView addSubview:row];
    } else if (shown) {
        [row setFrame:NSMakeRect(0, _frame.size.height - t - FinchToolbarHeight, _frame.size.width, FinchToolbarHeight)];
        [row setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
        if ([row superview] != _frameView)
            [_frameView addSubview:row];
    } else {
        [row removeFromSuperview];
    }
    [self _finchUpdateTitlebarView];
    [self _finchPlaceTabBar];
    [_contentView setFrame:[self _contentFrameInFrameView]];
    [_frameView setNeedsDisplay:YES];
}

/* The tabs' row is there or gone: the window stays as large as it is and its content gives way. */
- (void)_finchTabBarChanged
{
    [self _finchUpdateTitlebarView];
    [self _finchPlaceTabBar];
    [_contentView setFrame:[self _contentFrameInFrameView]];
    [_frameView setNeedsDisplay:YES];
    chrome_changed(self);
}

- (void)_finchPlaceTabBar
{
    NSView *bar = FinchWindowTabBar(self);
    if (!bar || !bar_height(_style))
        return;
    [bar setFrame:NSMakeRect(0, _frame.size.height - visible_chrome_height(self), _frame.size.width, FinchTabBarHeight)];
    [bar setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [_frameView addSubview:bar positioned:NSWindowAbove relativeTo:nil];
}

/* The title bar's view, as tall as the title bar, toolbar, accessories and tabs, under the toolbar's row. */
- (void)_finchUpdateTitlebarView
{
    if (!bar_height(_style)) {
        [_titlebarView removeFromSuperview];
        [_titlebarView release];
        _titlebarView = nil;
        _buttons[0] = _buttons[1] = _buttons[2] = nil;
        _documentButton = nil;
        return;
    }
    if (!_titlebarView) {
        _titlebarView = [[NSTitlebarContainerView alloc] initWithFrame:NSZeroRect];
        NSTitlebarView *bar = [[NSTitlebarView alloc] initWithFrame:NSZeroRect];
        [bar setAutoresizingMask:NSViewWidthSizable | NSViewHeightSizable];
        [_titlebarView addSubview:bar];
        [bar release];
    }
    CGFloat h = visible_chrome_height(self);
    [_titlebarView setAutoresizingMask:NSViewWidthSizable | NSViewMinYMargin];
    [_titlebarView setFrame:NSMakeRect(0, _frame.size.height - h, _frame.size.width, h)];
    [self _finchPlaceLayoutGuide];
    NSView *row = [_toolbar isVisible] ? [_toolbar _finchView] : nil;
    if ([row superview] == _frameView)
        [_frameView addSubview:_titlebarView positioned:NSWindowBelow relativeTo:row];
    else
        [_frameView addSubview:_titlebarView positioned:NSWindowAbove relativeTo:nil];
    [self _finchPlaceButtons];
    [self _finchPlaceAccessories];
    [_titlebarView setNeedsDisplay:YES];
}

/* The buttons where the title bar has them, with what the style allows; one that only has a title has none. */
- (void)_finchPlaceButtons
{
    NSView *bar = [[_titlebarView subviews] firstObject];
    if (!bar)
        return;
    BOOL enabled[3] = {(_style & NSWindowStyleMaskClosable) != 0, (_style & NSWindowStyleMaskMiniaturizable) != 0,
                       (_style & NSWindowStyleMaskResizable) != 0};
    BOOL any = enabled[0] || enabled[1] || enabled[2];
    for (int i = 0; i < 3; i++) {
        if (!any) {
            [_buttons[i] removeFromSuperview];
            _buttons[i] = nil;
            continue;
        }
        if (!_buttons[i]) {
            _buttons[i] = (FinchWindowButton *)make_window_button((NSWindowButton)i, _style);
            [_buttons[i] setTarget:self];
            [_buttons[i] setAutoresizingMask:NSViewMinYMargin];
            [_buttons[i] setEnabled:enabled[i]];
            [bar addSubview:_buttons[i]];
        }
        [_buttons[i] setFrame:button_rect(i, [bar bounds], controls_height(self))];
    }
    if (_representedURL && !_documentButton) {
        _documentButton = (NSThemeDocumentButton *)make_window_button(NSWindowDocumentIconButton, _style);
        [_documentButton setAutoresizingMask:NSViewMinYMargin];
        [bar addSubview:_documentButton];
    } else if (!_representedURL) {
        [_documentButton removeFromSuperview];
        _documentButton = nil;
    }
    if (_documentButton) {
        NSImage *icon = [[NSWorkspace sharedWorkspace] iconForFile:[_representedURL path] ?: @"/"];
        icon = [[icon copy] autorelease];
        [icon setSize:NSMakeSize(16, 16)];
        [_documentButton setImage:icon];
        /* (its place is before the title's: _finchDrawTitlebar:; a unified toolbar shows none) */
        [_documentButton setHidden:unified_toolbar(self) || [self titleVisibility] == NSWindowTitleHidden];
    }
}

/* Where the title, or a unified toolbar, may begin and end: past the buttons and the accessories at the sides. */
- (CGFloat)_finchTitlebarLeft
{
    CGFloat x = _buttons[0] ? NSMaxX(button_rect(2, NSMakeRect(0, 0, 100, 32), 32)) + 8 : 8;
    for (NSTitlebarAccessoryViewController *a in _accessories)
        if (([a layoutAttribute] == NSLayoutAttributeLeft || [a layoutAttribute] == NSLayoutAttributeLeading) && ![a isHidden])
            x += NSWidth([[a view] frame]);
    return x;
}

- (CGFloat)_finchTitlebarRight
{
    CGFloat x = _frame.size.width;
    for (NSTitlebarAccessoryViewController *a in _accessories)
        if (([a layoutAttribute] == NSLayoutAttributeRight || [a layoutAttribute] == NSLayoutAttributeTrailing) && ![a isHidden])
            x -= NSWidth([[a view] frame]);
    return x;
}

/* At the sides as tall as the title bar, in order from the buttons or from the right edge; at the bottom as
   wide as the window, one under another. */
- (void)_finchPlaceAccessories
{
    NSRect b = [_titlebarView bounds];
    CGFloat t = controls_height(self), y = NSMaxY(b) - bars_height(self);
    CGFloat left = _buttons[0] ? NSMaxX(button_rect(2, NSMakeRect(0, 0, 100, 32), 32)) + 8 : 8, right = NSMaxX(b);
    _w.placingAccessories = YES;
    for (NSTitlebarAccessoryViewController *a in _accessories) {
        NSView *v = [a view];
        if (!_titlebarView)
            break;
        if ([v superview] != _titlebarView)
            [_titlebarView addSubview:v];
        [v setHidden:[a isHidden]];
        if ([a isHidden])
            continue;
        NSRect f = [v frame];
        switch ([a layoutAttribute]) {
        case NSLayoutAttributeLeft:
        case NSLayoutAttributeLeading:
            f = NSMakeRect(left, NSMaxY(b) - t, NSWidth(f), t);
            left = NSMaxX(f);
            [v setAutoresizingMask:NSViewMinYMargin];
            break;
        case NSLayoutAttributeRight:
        case NSLayoutAttributeTrailing:
            right -= NSWidth(f);
            f = NSMakeRect(right, NSMaxY(b) - t, NSWidth(f), t);
            [v setAutoresizingMask:NSViewMinYMargin | NSViewMinXMargin];
            break;
        default:
            y -= NSHeight(f);
            f = NSMakeRect(0, y, NSWidth(b), NSHeight(f));
            [v setAutoresizingMask:NSViewMinYMargin | NSViewWidthSizable];
        }
        [v setFrame:f];
    }
    _w.placingAccessories = NO;
}

/* An accessory came, went, was hidden or shown, or has another size: the frame stays, the content gives way. */
- (void)_finchAccessoriesChanged
{
    if (_w.placingAccessories || !_titlebarView)
        return;
    [self _finchToolbarChangedFrom:chrome_height(self)];
    chrome_changed(self);
}

- (void)_finchAccessoryResized:(NSNotification *)n { [self _finchAccessoriesChanged]; }

- (IBAction)toggleToolbarShown:(id)sender
{
    [_toolbar setVisible:![_toolbar isVisible]];
}

- (IBAction)runToolbarCustomizationPalette:(id)sender
{
    [_toolbar runCustomizationPalette:sender];
}
- (NSWindowToolbarStyle)toolbarStyle { return _toolbarStyle; }
- (void)setToolbarStyle:(NSWindowToolbarStyle)style
{
    if (style == _toolbarStyle)
        return;
    CGFloat before = chrome_height(self);
    _toolbarStyle = style;
    if (_toolbar)
        [self _finchToolbarChangedFrom:before];
}
- (NSTitlebarSeparatorStyle)titlebarSeparatorStyle { return _separatorStyle; }
- (void)setTitlebarSeparatorStyle:(NSTitlebarSeparatorStyle)style
{
    _separatorStyle = style;
    [_titlebarView setNeedsDisplay:YES];
}
/* Titlebar accessories: kept in order, each knowing its window (NSAccessoryClasses.m). */
- (NSArray<NSTitlebarAccessoryViewController *> *)titlebarAccessoryViewControllers
{
    return _accessories ? [[_accessories copy] autorelease] : @[];
}

- (void)setTitlebarAccessoryViewControllers:(NSArray<NSTitlebarAccessoryViewController *> *)controllers
{
    while (_accessories.count)
        [self removeTitlebarAccessoryViewControllerAtIndex:(NSInteger)_accessories.count - 1];
    for (NSTitlebarAccessoryViewController *c in controllers)
        [self addTitlebarAccessoryViewController:c];
}

- (void)insertTitlebarAccessoryViewController:(NSTitlebarAccessoryViewController *)c atIndex:(NSInteger)index
{
    if (!c)
        return;
    if (!_accessories)
        _accessories = [NSMutableArray new];
    [c removeFromParentViewController];
    if (index < 0 || (NSUInteger)index > _accessories.count)
        index = (NSInteger)_accessories.count;
    [_accessories insertObject:c atIndex:(NSUInteger)index];
    [c _finchSetAccessoryWindow:self];
    /* as on macOS, one at the bottom begins a little taller than the title bar, whatever its view's height
       was; the app may then give it another */
    NSView *v = [c view];
    if ([c layoutAttribute] == NSLayoutAttributeBottom)
        [v setFrameSize:NSMakeSize(_frame.size.width, bar_height(_style) + 4)];
    [v setPostsFrameChangedNotifications:YES];
    [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(_finchAccessoryResized:)
                                                 name:NSViewFrameDidChangeNotification object:v];
    [self _finchAccessoriesChanged];
}

- (void)addTitlebarAccessoryViewController:(NSTitlebarAccessoryViewController *)c
{
    [self insertTitlebarAccessoryViewController:c atIndex:(NSInteger)_accessories.count];
}

- (void)removeTitlebarAccessoryViewControllerAtIndex:(NSInteger)index
{
    if (index < 0 || (NSUInteger)index >= _accessories.count)
        return;
    NSTitlebarAccessoryViewController *c = [[_accessories[(NSUInteger)index] retain] autorelease];
    [_accessories removeObjectAtIndex:(NSUInteger)index];
    [c _finchSetAccessoryWindow:nil];
    [[NSNotificationCenter defaultCenter] removeObserver:self name:NSViewFrameDidChangeNotification object:[c view]];
    if (_titlebarView && [[c view] superview] == _titlebarView)
        [[c view] removeFromSuperview];
    [self _finchAccessoriesChanged];
}
- (NSButton *)standardWindowButton:(NSWindowButton)b
{
    return b <= NSWindowZoomButton ? _buttons[b] : b == NSWindowDocumentIconButton ? _documentButton : nil;
}

/* One for the app to put where it likes. */
+ (NSButton *)standardWindowButton:(NSWindowButton)b forStyleMask:(NSWindowStyleMask)styleMask
{
    return make_window_button(b, styleMask);
}
- (NSWindow *)parentWindow { return _parent; }
- (void)setParentWindow:(NSWindow *)parent { _parent = parent; }
- (NSArray<NSWindow *> *)childWindows { return _children ? [[_children copy] autorelease] : nil; }

- (void)addChildWindow:(NSWindow *)child ordered:(NSWindowOrderingMode)place
{
    if (!_children)
        _children = [[NSMutableArray alloc] init];
    [_children addObject:child];
    child->_parent = self;
    if (_w.visible)
        [child orderWindow:place relativeTo:_number];
}

- (void)removeChildWindow:(NSWindow *)child
{
    child->_parent = nil;
    [_children removeObjectIdenticalTo:child];
}

- (NSSize)minSize { return _minSize; }
- (void)setMinSize:(NSSize)size
{
    _minSize = size;
    _contentMinSize = NSMakeSize(size.width, MAX(0, size.height - chrome_height(self)));
    [self _finchTellResizing];
}
- (NSSize)maxSize { return _maxSize; }
- (void)setMaxSize:(NSSize)size
{
    _maxSize = size;
    _contentMaxSize = NSMakeSize(size.width, MAX(0, size.height - chrome_height(self)));
    [self _finchTellResizing];
}
- (NSSize)contentMinSize { return _contentMinSize; }
- (void)setContentMinSize:(NSSize)size
{
    _contentMinSize = size;
    _minSize = [self frameRectForContentRect:NSMakeRect(0, 0, size.width, size.height)].size;
    [self _finchTellResizing];
}
- (NSSize)contentMaxSize { return _contentMaxSize; }
- (void)setContentMaxSize:(NSSize)size
{
    _contentMaxSize = size;
    _maxSize = [self frameRectForContentRect:NSMakeRect(0, 0, size.width, size.height)].size;
    [self _finchTellResizing];
}

/* One value, as on macOS: setting one of the four takes the others away (what each then says was measured). */
- (void)_finchSetResizing:(NSSize)size aspect:(BOOL)aspect content:(BOOL)content
{
    _resizing = size;
    if (aspect) {
        _resizingKind.aspect = !content && !NSEqualSizes(size, NSZeroSize);
        _resizingKind.contentAspect = content && !NSEqualSizes(size, NSZeroSize);
    } else {
        _resizingKind.aspect = _resizingKind.contentAspect = NO;
        _resizingKind.contentIncrements = content;
    }
    [self _finchTellResizing];
}
- (NSSize)resizeIncrements
{
    return _resizingKind.contentIncrements                        ? NSMakeSize(1, 1)
           : _resizingKind.aspect || _resizingKind.contentAspect ? NSZeroSize
                                                                  : _resizing;
}
- (void)setResizeIncrements:(NSSize)size { [self _finchSetResizing:size aspect:NO content:NO]; }
- (NSSize)contentResizeIncrements
{
    return !_resizingKind.contentIncrements                       ? NSMakeSize(1, 1)
           : _resizingKind.aspect || _resizingKind.contentAspect ? NSZeroSize
                                                                  : _resizing;
}
- (void)setContentResizeIncrements:(NSSize)size { [self _finchSetResizing:size aspect:NO content:YES]; }
- (NSSize)aspectRatio { return _resizingKind.aspect ? _resizing : NSZeroSize; }
- (void)setAspectRatio:(NSSize)ratio { [self _finchSetResizing:ratio aspect:YES content:NO]; }
- (NSSize)contentAspectRatio { return _resizingKind.contentAspect ? _resizing : NSZeroSize; }
- (void)setContentAspectRatio:(NSSize)ratio { [self _finchSetResizing:ratio aspect:YES content:YES]; }

#pragma mark - Frame

- (NSRect)frame { return _frame; }

- (NSScreen *)screen
{
    return [NSScreen mainScreen];
}

- (NSScreen *)deepestScreen
{
    return [NSScreen mainScreen];
}

- (void)setFrame:(NSRect)frame display:(BOOL)flag
{
    frame.size.width = MAX(frame.size.width, 0);
    frame.size.height = MAX(frame.size.height, 0);
    if (NSEqualRects(frame, _frame))
        return;
    BOOL moved = !NSEqualPoints(frame.origin, _frame.origin);
    BOOL resized = !NSEqualSizes(frame.size, _frame.size);
    _frame = frame;
    if (_server) {
        FWSSetWindowFrame(_server, server_rect(frame));
        if (resized)
            [self _finchMakeContext];
    }
    if (resized) {
        /* the frame view sizes the content view itself; its autoresizing mask is the app's */
        [_frameView setFrameSize:frame.size];
        [_contentView setFrame:[self _contentFrameInFrameView]];
        /* (what an app has moved in the title bar goes back, as on macOS) */
        [self _finchPlaceButtons];
        [self _finchPlaceAccessories];
        [self _finchInvalidateRect:NSMakeRect(0, 0, frame.size.width, frame.size.height)];
    }
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    if (moved)
        [nc postNotificationName:NSWindowDidMoveNotification object:self];
    if (resized)
        [nc postNotificationName:NSWindowDidResizeNotification object:self];
    if (flag && resized)
        [self displayIfNeeded];
}

- (void)setFrame:(NSRect)frame display:(BOOL)flag animate:(BOOL)animate
{
    [self setFrame:frame display:flag];
}

- (NSTimeInterval)animationResizeTime:(NSRect)frame { return 0.2; }

- (void)setFrameOrigin:(NSPoint)origin
{
    [self setFrame:NSMakeRect(origin.x, origin.y, _frame.size.width, _frame.size.height) display:YES];
}

- (void)setFrameTopLeftPoint:(NSPoint)point
{
    [self setFrameOrigin:NSMakePoint(point.x, point.y - _frame.size.height)];
}

- (NSPoint)cascadeTopLeftFromPoint:(NSPoint)point
{
    NSRect visible = [[self screen] visibleFrame];
    if (NSEqualPoints(point, NSZeroPoint))
        point = NSMakePoint(NSMinX(_frame), NSMaxY(_frame));
    else
        point = NSMakePoint(point.x + 20, point.y - 20);
    if (point.y - _frame.size.height < NSMinY(visible) || point.x + _frame.size.width > NSMaxX(visible))
        point = NSMakePoint(NSMinX(visible) + 20, NSMaxY(visible) - 20);
    [self setFrameTopLeftPoint:point];
    return point;
}

- (void)setContentSize:(NSSize)size
{
    NSRect frame = [self frameRectForContentRect:NSMakeRect(0, 0, size.width, size.height)];
    /* the top edge stays */
    frame.origin = NSMakePoint(_frame.origin.x, NSMaxY(_frame) - frame.size.height);
    [self setFrame:frame display:YES];
}

- (void)center
{
    NSRect visible = [[self screen] visibleFrame];
    if (NSIsEmptyRect(visible))
        return;
    NSPoint origin = NSMakePoint(floor(NSMidX(visible) - _frame.size.width / 2),
                                 floor(NSMinY(visible) + (visible.size.height - _frame.size.height) * 2 / 3));
    [self setFrameOrigin:origin];
}

/* As Apple's (measured on macOS 26): only up and down. A window taller than the visible
   frame keeps its top at the top, and a resizable one is cut to the visible frame's height;
   otherwise one past the top or the bottom is moved back within it. */
- (NSRect)constrainFrameRect:(NSRect)frame toScreen:(NSScreen *)screen
{
    if (!screen)
        return frame;
    NSRect visible = [screen visibleFrame];
    if (frame.size.height > visible.size.height) {
        if ([self styleMask] & NSWindowStyleMaskResizable) {
            frame.size.height = visible.size.height;
            frame.origin.y = visible.origin.y;
        } else {
            frame.origin.y = NSMaxY(visible) - frame.size.height;
        }
        return frame;
    }
    if (NSMaxY(frame) > NSMaxY(visible))
        frame.origin.y = NSMaxY(visible) - frame.size.height;
    if (frame.origin.y < visible.origin.y)
        frame.origin.y = visible.origin.y;
    return frame;
}

- (BOOL)setFrameUsingName:(NSWindowFrameAutosaveName)name { return [self setFrameUsingName:name force:NO]; }

- (BOOL)setFrameUsingName:(NSWindowFrameAutosaveName)name force:(BOOL)force
{
    NSString *saved = [[NSUserDefaults standardUserDefaults]
        stringForKey:[@"NSWindow Frame " stringByAppendingString:name]];
    if (!saved)
        return NO;
    [self setFrameFromString:saved];
    return YES;
}

- (BOOL)setFrameAutosaveName:(NSWindowFrameAutosaveName)name
{
    [_frameAutosaveName autorelease];
    _frameAutosaveName = [name copy];
    return YES;
}

- (NSWindowFrameAutosaveName)frameAutosaveName { return _frameAutosaveName ?: @""; }

- (void)saveFrameUsingName:(NSWindowFrameAutosaveName)name
{
    [[NSUserDefaults standardUserDefaults] setObject:[self stringWithSavedFrame]
                                              forKey:[@"NSWindow Frame " stringByAppendingString:name]];
}

- (NSWindowPersistableFrameDescriptor)stringWithSavedFrame
{
    NSRect s = [[self screen] frame];
    return [NSString stringWithFormat:@"%g %g %g %g %g %g %g %g ", _frame.origin.x, _frame.origin.y,
                                      _frame.size.width, _frame.size.height, s.origin.x, s.origin.y, s.size.width,
                                      s.size.height];
}

- (void)setFrameFromString:(NSWindowPersistableFrameDescriptor)string
{
    NSArray *parts = [string componentsSeparatedByCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
    if ([parts count] < 4)
        return;
    [self setFrame:NSMakeRect([parts[0] doubleValue], [parts[1] doubleValue], [parts[2] doubleValue],
                              [parts[3] doubleValue])
           display:YES];
}

#pragma mark - Ordering

- (BOOL)isVisible { return _w.visible; }
- (BOOL)isOnActiveSpace { return YES; }

- (void)orderWindow:(NSWindowOrderingMode)place relativeTo:(NSInteger)other
{
    if (place == NSWindowOut) {
        if (!_w.visible)
            return;
        _w.visible = NO;
        if (_server)
            FWSOrderWindow(_server, FWS_ORDER_OUT, 0);
        BOOL wasKey = _w.key;
        if (_w.key)
            [self resignKeyWindow];
        if (_w.main)
            [self resignMainWindow];
        if (wasKey)
            pass_key_on(self);
        FinchApplicationWindowOrderedOut(self);
        FinchWindowsMenuChanged();
        [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidOrderOffScreenNotification object:self];
        [self _finchOcclusionMayHaveChanged];
        return;
    }
    FinchWindowTabWillOrderIn(self);
    FinchWindowsMenuChanged();
    if (![self _finchServerWindow]) {
        _w.visible = YES;  /* no window server: keep the state, for tests */
        [self _finchFindKeyViews];
        [self _finchOcclusionMayHaveChanged];
        return;
    }
    BOOL appearing = !_w.visible;
    if (appearing && ([self styleMask] & NSWindowStyleMaskTitled)) {
        /* as Apple's: a titled window placed onscreen keeps its title bar below the menu bar */
        NSScreen *screen = [self screen] ? [self screen] : [NSScreen mainScreen];
        NSRect constrained = [self constrainFrameRect:_frame toScreen:screen];
        if (!NSEqualRects(constrained, _frame))
            [self setFrame:constrained display:NO];
    }
    _w.visible = YES;
    /* a window is laid out as it appears, which can resize it to fit its content */
    if (appearing)
        [_frameView layoutSubtreeIfNeeded];
    [self _finchFindKeyViews];
    if (appearing)
        [self _finchInvalidateRect:NSMakeRect(0, 0, _frame.size.width, _frame.size.height)];
    [self displayIfNeeded];
    FWSOrderWindow(_server, place == NSWindowBelow ? FWS_ORDER_BELOW : FWS_ORDER_ABOVE, (uint32_t)MAX(other, 0));
    static double front, back;
    NSWindow *relative = FinchWindowForNumber(other);
    if (relative)
        _orderStamp = relative->_orderStamp + (place == NSWindowBelow ? -1e-6 : 1e-6);
    else
        _orderStamp = place == NSWindowBelow ? --back : ++front;
    for (NSWindow *child in _children)
        [child orderWindow:NSWindowAbove relativeTo:_number];
    if (appearing) {
        [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidOrderOnScreenNotification object:self];
        [self _finchOcclusionMayHaveChanged];
    }
}

- (void)orderFront:(id)sender { [self orderWindow:NSWindowAbove relativeTo:0]; }
- (void)orderBack:(id)sender { [self orderWindow:NSWindowBelow relativeTo:0]; }
- (void)orderOut:(id)sender { [self orderWindow:NSWindowOut relativeTo:0]; }
- (void)orderFrontRegardless { [self orderFront:nil]; }

- (void)makeKeyAndOrderFront:(id)sender
{
    [self orderFront:sender];
    [self makeKeyWindow];
    if ([self canBecomeMainWindow])
        [self makeMainWindow];
}

- (BOOL)canBecomeKeyWindow
{
    return (_style & NSWindowStyleMaskTitled) != 0;
}

- (BOOL)canBecomeMainWindow
{
    return _w.visible && (_style & NSWindowStyleMaskTitled) && ![self isKindOfClass:[NSPanel class]];
}

- (BOOL)isKeyWindow { return _w.key; }
- (BOOL)isMainWindow { return _w.main; }

/* The windows that have been key, most recent last (not retained), for the window that
   becomes key when the key window goes away. */
static NSPointerArray *
key_history(void)
{
    static NSPointerArray *history;
    if (!history)
        history = [[NSPointerArray weakObjectsPointerArray] retain];
    return history;
}

static void
note_key(NSWindow *w)
{
    NSPointerArray *h = key_history();
    [h compact];
    for (NSUInteger i = [h count]; i > 0; i--)
        if ([h pointerAtIndex:i - 1] == (void *)w)
            [h removePointerAtIndex:i - 1];
    [h addPointer:(void *)w];
}

/* As Apple's: when the key window goes, the window that was key before it (and is still
   shown, and can be) becomes key, as a document's window does when its save panel closes. */
static void
pass_key_on(NSWindow *leaving)
{
    if ([NSApp keyWindow])
        return;
    NSPointerArray *h = key_history();
    [h compact];
    for (NSUInteger i = [h count]; i > 0; i--) {
        NSWindow *w = (NSWindow *)[h pointerAtIndex:i - 1];
        if (w && w != leaving && [w isVisible] && [w canBecomeKeyWindow] && ![w isMiniaturized]) {
            [w makeKeyWindow];
            if ([w canBecomeMainWindow])
                [w makeMainWindow];
            return;
        }
    }
}

- (void)makeKeyWindow
{
    if (_w.key || ![self canBecomeKeyWindow])
        return;
    NSWindow *old = [NSApp keyWindow];
    if (old && old != self)
        [old resignKeyWindow];
    note_key(self);
    _w.key = YES;
    FinchApplicationSetKeyWindow(self);
    if (_server)
        (FinchRestoringKeyWindow ? FWSMakeKeyWindowAgain : FWSMakeKeyWindow)(_server);
    [self becomeKeyWindow];
}

- (void)becomeKeyWindow
{
    [self _finchFocusInitially];
    [_frameView setNeedsDisplay:YES];
    [_frameView _windowChangedKeyState];
    [self _finchPointerKeyChanged];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidBecomeKeyNotification object:self];
}

- (void)resignKeyWindow
{
    if (!_w.key)
        return;
    _w.key = NO;
    FinchHoverLeft(self);
    FinchApplicationSetKeyWindow(nil);
    [_frameView setNeedsDisplay:YES];
    [_frameView _windowChangedKeyState];
    [self _finchPointerKeyChanged];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidResignKeyNotification object:self];
}

- (void)makeMainWindow
{
    if (_w.main || ![self canBecomeMainWindow])
        return;
    NSWindow *old = [NSApp mainWindow];
    if (old && old != self)
        [old resignMainWindow];
    _w.main = YES;
    FinchApplicationSetMainWindow(self);
    [self becomeMainWindow];
}

- (void)becomeMainWindow
{
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidBecomeMainNotification object:self];
}

- (void)resignMainWindow
{
    if (!_w.main)
        return;
    _w.main = NO;
    FinchApplicationSetMainWindow(nil);
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidResignMainNotification object:self];
}

#pragma mark - Closing, miniaturizing, zooming

/* As on macOS, performClose: and the like click the button, with whatever the app has given it to do. */
static BOOL
click_button(NSButton *b)
{
    if ([b isEnabled])
        [b performClick:nil];
    else
        NSBeep();
    return [b isEnabled];
}

- (void)performClose:(id)sender
{
    click_button(_buttons[BUTTON_CLOSE]);
}

- (void)_close:(id)sender
{
    BOOL should = YES;
    if ([(id)_delegate respondsToSelector:@selector(windowShouldClose:)])
        should = [_delegate windowShouldClose:self];
    else if ([self respondsToSelector:@selector(windowShouldClose:)])
        should = [(id<NSWindowDelegate>)self windowShouldClose:self];
    if (!should)
        return;
    /* as Apple's: a document's window asks its document, which may ask the user to save */
    NSWindowController *wc = [self windowController];
    NSDocument *doc = [wc document];
    if (doc) {
        [doc shouldCloseWindowController:wc delegate:self
                     shouldCloseSelector:@selector(_finchDocument:shouldClose:contextInfo:) contextInfo:NULL];
        return;
    }
    [self close];
}

- (void)_finchDocument:(NSDocument *)doc shouldClose:(BOOL)shouldClose contextInfo:(void *)contextInfo
{
    if (!shouldClose)
        return;
    NSWindowController *wc = [self windowController];
    /* the document goes with its last window, or with a controller that closes it */
    if ([[doc windowControllers] count] <= 1 || [wc shouldCloseDocument])
        [doc close];
    else
        [self close];
}

- (void)close
{
    if (_w.closing)
        return;
    _w.closing = YES;
    [self retain];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowWillCloseNotification object:self];
    FinchWindowTabWillClose(self);  /* a closing tab hands over to the one beside it */
    [self orderOut:nil];
    [self _finchDestroyServerWindow];
    _w.closing = NO;
    if (_w.released)
        [self autorelease];  /* balances the reference the creator gave away */
    [self autorelease];
}

- (void)performMiniaturize:(id)sender
{
    click_button(_buttons[BUTTON_MINIATURIZE]);
}

- (void)miniaturize:(id)sender
{
    if (_w.miniaturized)
        return;
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowWillMiniaturizeNotification object:self];
    _w.miniaturized = YES;
    if (_server)
        FWSOrderWindow(_server, FWS_ORDER_OUT, 0);
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidMiniaturizeNotification object:self];
}

- (void)deminiaturize:(id)sender
{
    if (!_w.miniaturized)
        return;
    _w.miniaturized = NO;
    [self makeKeyAndOrderFront:sender];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidDeminiaturizeNotification object:self];
}

- (void)performZoom:(id)sender
{
    click_button(_buttons[BUTTON_ZOOM]);
}

- (void)_setNeedsZoom:(id)sender
{
    [self zoom:sender];
}

/* (zoom:, toggleFullScreen: and performWindowDragWithEvent: are in FinchWindowPlacement.m) */

#pragma mark - Events

- (NSEvent *)nextEventMatchingMask:(NSEventMask)mask
{
    return [self nextEventMatchingMask:mask untilDate:[NSDate distantFuture] inMode:NSEventTrackingRunLoopMode
                               dequeue:YES];
}

- (NSEvent *)nextEventMatchingMask:(NSEventMask)mask untilDate:(NSDate *)expiration inMode:(NSRunLoopMode)mode
                           dequeue:(BOOL)deqFlag
{
    return [NSApp nextEventMatchingMask:mask untilDate:expiration inMode:mode dequeue:deqFlag];
}

- (void)discardEventsMatchingMask:(NSEventMask)mask beforeEvent:(NSEvent *)lastEvent
{
    [NSApp discardEventsMatchingMask:mask beforeEvent:lastEvent];
}

- (void)postEvent:(NSEvent *)event atStart:(BOOL)flag
{
    [NSApp postEvent:event atStart:flag];
}

- (NSEvent *)currentEvent
{
    return [NSApp currentEvent];
}

- (void)trackEventsMatchingMask:(NSEventMask)mask timeout:(NSTimeInterval)timeout mode:(NSRunLoopMode)mode
                        handler:(void (NS_NOESCAPE ^)(NSEvent *, BOOL *))handler
{
    BOOL stop = NO;
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:timeout];
    while (!stop) {
        NSEvent *e = [self nextEventMatchingMask:mask untilDate:until inMode:mode dequeue:YES];
        handler(e, &stop);
        if (!e)
            break;
    }
}

- (NSView *)_borderView { return _frameView; }

/* The view a mouse event at a point in window coordinates goes to. */
- (NSView *)_finchViewAt:(NSPoint)p
{
    return [_frameView hitTest:p];
}

/* Tracking areas, as AppKit's: by geometry, not by what is hit. On each move, every area in the
 * window whose rect (in its view) the pointer has come into or gone out of tells its owner it
 * entered or exited, and one that asks for moves hears them while the pointer is in it. */
static void
track(NSView *view, NSPoint inWindow, NSEvent *event, NSWindow *window, BOOL inWindowAtAll, BOOL dragging)
{
    if ([view isHidden])
        inWindowAtAll = NO;
    NSArray *areas = [view trackingAreas];
    if ([areas count]) {
        NSPoint p = [view convertPoint:inWindow fromView:nil];
        for (NSTrackingArea *a in areas) {
            NSTrackingAreaOptions o = [a options];
            if (dragging && !(o & NSTrackingEnabledDuringMouseDrag))
                continue;
            BOOL inside = inWindowAtAll && FinchTrackingAreaIsActive(a, window) && NSPointInRect(p, [a rect]);
            id owner = [a owner];
            if (inside != [a _finchInside]) {
                [a _finchSetInside:inside];
                SEL selector = inside ? @selector(mouseEntered:) : @selector(mouseExited:);
                if ((o & NSTrackingMouseEnteredAndExited) && [owner respondsToSelector:selector]) {
                    NSEvent *e = [NSEvent _finchEventWithType:inside ? NSEventTypeMouseEntered : NSEventTypeMouseExited area:a
                                                     location:inWindow of:event window:window];
                    [owner performSelector:selector withObject:e];
                }
            } else if (inside && !dragging && (o & NSTrackingMouseMoved) && [owner respondsToSelector:@selector(mouseMoved:)]) {
                [owner mouseMoved:event];
            }
        }
    }
    for (NSView *sub in [view subviews])
        track(sub, inWindow, event, window, inWindowAtAll, dragging);
}

- (void)_finchMouseEntered:(NSView *)view event:(NSEvent *)event
{
    _lastMouseView = view;
    NSPoint p = [event locationInWindow];
    BOOL inside = NSPointInRect(p, NSMakeRect(0, 0, _frame.size.width, _frame.size.height));
    FinchHoverMoved(self, inside ? view : nil, p);
    [self _finchPointerAt:p inside:inside event:event];
    track(_frameView, p, event, self, inside, NO);
}

/* Over another app's window now, or nothing: what was entered is exited. */
- (void)_finchPointerLeft
{
    NSEvent *e = [NSEvent mouseEventWithType:NSEventTypeMouseMoved location:[self mouseLocationOutsideOfEventStream]
                               modifierFlags:[NSEvent modifierFlags] timestamp:[NSProcessInfo processInfo].systemUptime
                                windowNumber:_number context:nil eventNumber:0 clickCount:0 pressure:0];
    FinchHoverLeft(self);
    [self _finchPointerAt:[e locationInWindow] inside:NO event:e];
    track(_frameView, [e locationInWindow], e, self, NO, NO);
}

- (void)sendEvent:(NSEvent *)event
{
    NSEventType type = [event type];
    if (type == NSEventTypeLeftMouseDown || type == NSEventTypeRightMouseDown || type == NSEventTypeOtherMouseDown ||
        type == NSEventTypeKeyDown || type == NSEventTypeScrollWheel)
        [[NSToolTipManager sharedToolTipManager] orderOutToolTips];
    switch (type) {
    case NSEventTypeLeftMouseDown:
    case NSEventTypeRightMouseDown:
    case NSEventTypeOtherMouseDown: {
        NSView *view = [self _finchViewAt:[event locationInWindow]];
        if (getenv("FINCH_TRACE_HIT")) {
            /* FINCH_TRACE_HIT: the view a click goes to, and its superviews */
            fprintf(stderr, "hit %s%s:", NSStringFromPoint([event locationInWindow]).UTF8String,
                    _w.key ? "" : " (window not key)");
            for (NSView *v = view; v; v = [v superview]) {
                fprintf(stderr, " %.40s", object_getClassName(v));
                for (NSGestureRecognizer *g in [v gestureRecognizers])
                    fprintf(stderr, "[%s%s%s]", object_getClassName(g), [g isEnabled] ? "" : " disabled",
                            [g delegate] ? " delegate" : "");
            }
            fprintf(stderr, "\n");
        }
        [self _finchPointerButton:YES event:event];
        BOOL wasKey = _w.key;
        if (!wasKey && type == NSEventTypeLeftMouseDown) {
            [NSApp activateIgnoringOtherApps:YES];
            [self makeKeyAndOrderFront:self];
        }
        if (!view)
            break;
        if (!wasKey && view != _frameView && ![view acceptsFirstMouse:event]) {
            _mouseDownView = nil;
            break;
        }
        /* Controls that don't edit text (buttons, sliders) don't take the focus on a click (NSControl.m). */
        if (type == NSEventTypeLeftMouseDown && view != _firstResponder && [view acceptsFirstResponder] &&
            (![view respondsToSelector:@selector(_finchBecomesFirstResponderOnClick)] ||
             ((BOOL (*)(id, SEL))objc_msgSend)(view, @selector(_finchBecomesFirstResponderOnClick))))
            [self makeFirstResponder:view];
        _mouseDownView = [[view retain] autorelease];
        if (type == NSEventTypeLeftMouseDown)
            {
            [view _finchDeliverGestureEvent:event selector:@selector(mouseDown:)];
            [view mouseDown:event];
        }
        else if (type == NSEventTypeRightMouseDown)
            {
            [view _finchDeliverGestureEvent:event selector:@selector(rightMouseDown:)];
            [view rightMouseDown:event];
        }
        else
            {
            [view _finchDeliverGestureEvent:event selector:@selector(otherMouseDown:)];
            [view otherMouseDown:event];
        }
        break;
    }
    case NSEventTypeLeftMouseUp:
    case NSEventTypeRightMouseUp:
    case NSEventTypeOtherMouseUp: {
        NSView *view = _mouseDownView ?: [self _finchViewAt:[event locationInWindow]];
        _mouseDownView = nil;
        if (type == NSEventTypeLeftMouseUp)
            {
            [view _finchDeliverGestureEvent:event selector:@selector(mouseUp:)];
            [view mouseUp:event];
        }
        else if (type == NSEventTypeRightMouseUp)
            {
            [view _finchDeliverGestureEvent:event selector:@selector(rightMouseUp:)];
            [view rightMouseUp:event];
        }
        else
            {
            [view _finchDeliverGestureEvent:event selector:@selector(otherMouseUp:)];
            [view otherMouseUp:event];
        }
        [self _finchPointerButton:NO event:event];
        break;
    }
    case NSEventTypeLeftMouseDragged:
    case NSEventTypeRightMouseDragged:
    case NSEventTypeOtherMouseDragged: {
        NSView *view = _mouseDownView;
        if (type == NSEventTypeLeftMouseDragged)
            {
            [view _finchDeliverGestureEvent:event selector:@selector(mouseDragged:)];
            [view mouseDragged:event];
        }
        else if (type == NSEventTypeRightMouseDragged)
            {
            [view _finchDeliverGestureEvent:event selector:@selector(rightMouseDragged:)];
            [view rightMouseDragged:event];
        }
        else
            {
            [view _finchDeliverGestureEvent:event selector:@selector(otherMouseDragged:)];
            [view otherMouseDragged:event];
        }
        track(_frameView, [event locationInWindow], event, self,
              NSPointInRect([event locationInWindow], NSMakeRect(0, 0, _frame.size.width, _frame.size.height)), YES);
        break;
    }
    case NSEventTypeMagnify:
    case NSEventTypeRotate: {
        NSView *view = [self _finchViewAt:event.locationInWindow];
        SEL selector = type == NSEventTypeMagnify ? @selector(magnifyWithEvent:) : @selector(rotateWithEvent:);
        [view _finchDeliverGestureEvent:event selector:selector];
        if (type == NSEventTypeMagnify) [view magnifyWithEvent:event];
        else [view rotateWithEvent:event];
        break;
    }
    case NSEventTypeMouseMoved: {
        NSView *view = [self _finchViewAt:[event locationInWindow]];
        [self _finchMouseEntered:view event:event];
        if (_w.mouseMoved)
            [_firstResponder mouseMoved:event];
        break;
    }
    case NSEventTypeScrollWheel:
        [[self _finchViewAt:[event locationInWindow]] scrollWheel:event];
        break;
    case NSEventTypeKeyDown:
        /* FINCH_TRACE_KEYS: where key-downs go */
        if (getenv("FINCH_TRACE_KEYS"))
            fprintf(stderr, "keys: '%s' flags %#lx to %s\n", [[event characters] UTF8String],
                    (unsigned long)[event modifierFlags], class_getName([_firstResponder class]));
        if ([event modifierFlags] & NSEventModifierFlagCommand) {
            if ([self performKeyEquivalent:event])
                break;
        }
        [_firstResponder keyDown:event];
        break;
    case NSEventTypeKeyUp:
        [_firstResponder keyUp:event];
        break;
    case NSEventTypeFlagsChanged:
        [_firstResponder flagsChanged:event];
        break;
    case NSEventTypeMouseEntered:
    case NSEventTypeMouseExited:
        break;
    default:
        break;
    }
}

/* Tab and Shift-Tab move through the key view loop when nothing up to the window took them. */
- (BOOL)_finchKeyViewNavigation:(NSEvent *)event
{
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars length] != 1)
        return NO;
    unichar c = [chars characterAtIndex:0];
    if (c != '\t' && c != 0x19)
        return NO;
    /* NSResponder supplies insertText:, so that selector cannot distinguish
     * an editor from an ordinary focusable view. */
    if ([_firstResponder isKindOfClass:FINCH_CLASS(NSTextView)] ||
        [_firstResponder conformsToProtocol:@protocol(NSTextInputClient)])
        return NO;  /* a text view takes its tabs */
    if (c == 0x19 || ([event modifierFlags] & NSEventModifierFlagShift))
        [self selectPreviousKeyView:self];
    else
        [self selectNextKeyView:self];
    return YES;
}

- (BOOL)performKeyEquivalent:(NSEvent *)event
{
    return [_frameView performKeyEquivalent:event];
}

- (void)keyDown:(NSEvent *)event
{
    if ([self _finchKeyViewNavigation:event])
        return;
    /* Keys nothing took: key equivalents without Command (Return for the default button, Escape for Cancel). */
    BOOL taken = [self performKeyEquivalent:event];
    if (getenv("FINCH_TRACE_KEYS"))
        fprintf(stderr, "keys: '%s' reached the window; key equivalent %s\n", [[event characters] UTF8String],
                taken ? "taken" : "none");
    if (taken)
        return;
    NSString *chars = [event charactersIgnoringModifiers];
    if ([chars length] == 1 && [chars characterAtIndex:0] == 0x1b) {
        [self tryToPerform:@selector(cancelOperation:) with:self];
        return;
    }
    [super keyDown:event];
}

/* Escape (or Command-period) in a text field comes here: the button whose key it is, or whatever is after the window. */
- (void)cancelOperation:(id)sender
{
    NSEvent *e = [NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0
                                 timestamp:[[NSProcessInfo processInfo] systemUptime] windowNumber:[self windowNumber] context:nil
                                characters:@"\x1b" charactersIgnoringModifiers:@"\x1b" isARepeat:NO keyCode:53];
    if ([self performKeyEquivalent:e] || [[self nextResponder] tryToPerform:_cmd with:sender])
        return;
    if (_delegate && [(id)_delegate respondsToSelector:_cmd])
        ((void (*)(id, SEL, id))objc_msgSend)(_delegate, _cmd, sender);
}

- (BOOL)tryToPerform:(SEL)action with:(id)object
{
    if ([super tryToPerform:action with:object])
        return YES;
    if (_delegate && [(id)_delegate respondsToSelector:action]) {
        ((void (*)(id, SEL, id))objc_msgSend)(_delegate, action, object);
        return YES;
    }
    return NO;
}

- (BOOL)acceptsFirstResponder { return YES; }

/* For SwiftUI, whose content reads its window's undo manager before the window is made. */
- (void)_finchSetUndoManager:(NSUndoManager *)manager
{
    objc_setAssociatedObject(self, @selector(undoManager), manager, OBJC_ASSOCIATION_RETAIN);
}

- (NSUndoManager *)undoManager
{
    if ([(id)_delegate respondsToSelector:@selector(windowWillReturnUndoManager:)])
        return [_delegate windowWillReturnUndoManager:self];
    /* as Apple's: a document's window undoes into its document (whose change count follows) */
    NSDocument *doc = [[self windowController] document];
    if ([doc undoManager])
        return [doc undoManager];
    NSUndoManager *u = objc_getAssociatedObject(self, @selector(undoManager));
    if (!u) {
        u = [[[NSUndoManager alloc] init] autorelease];
        objc_setAssociatedObject(self, @selector(undoManager), u, OBJC_ASSOCIATION_RETAIN);
    }
    return u;
}

- (id)validRequestorForSendType:(NSPasteboardType)sendType returnType:(NSPasteboardType)returnType
{
    return nil;
}

- (NSRect)_finchDirtyRect { return _dirty; }

/* Window-server events for this window. */
void
FinchWindowServerEvent(const FWSEvent *e)
{
    NSWindow *w = FinchWindowForNumber(e->window);
    if (e->type == FWS_EVENT_RESIZE) {
        if (w)
            [w _finchResizeAsked:e];
        else
            FWSWindowResized(e->window, e->click_count, true);
        return;
    }
    if (e->type == FWS_EVENT_WINDOW_MOVED && w) {
        NSRect screen = [[NSScreen mainScreen] frame];
        NSRect f = NSMakeRect(e->x, NSMaxY(screen) - e->y - e->delta_y, e->delta_x, e->delta_y);
        w->_frame = f;
        [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowDidMoveNotification object:w];
    }
}

@end

@implementation NSPanel

- (instancetype)initWithContentRect:(NSRect)contentRect styleMask:(NSWindowStyleMask)style
                            backing:(NSBackingStoreType)backing defer:(BOOL)flag
{
    self = [super initWithContentRect:contentRect styleMask:style backing:backing defer:flag];
    if (self) {
        [self setReleasedWhenClosed:NO];
        [self setHidesOnDeactivate:YES];
    }
    return self;
}

- (BOOL)isFloatingPanel { return [self level] == NSFloatingWindowLevel; }
- (void)setFloatingPanel:(BOOL)flag { [self setLevel:flag ? NSFloatingWindowLevel : NSNormalWindowLevel]; }
- (BOOL)becomesKeyOnlyIfNeeded { return NO; }
- (void)setBecomesKeyOnlyIfNeeded:(BOOL)flag {}
- (BOOL)worksWhenModal { return NO; }
- (void)setWorksWhenModal:(BOOL)flag {}
- (BOOL)canBecomeMainWindow { return NO; }

@end

/* The window's identifier (NSUserInterfaceItemIdentification), document and restoration class. */
@implementation NSWindow (FinchIdentification)
static const void *kIdentifier = &kIdentifier, *kRestoration = &kRestoration;
- (NSUserInterfaceItemIdentifier)identifier { return objc_getAssociatedObject(self, kIdentifier); }
- (void)setIdentifier:(NSUserInterfaceItemIdentifier)i
{
    objc_setAssociatedObject(self, kIdentifier, i, OBJC_ASSOCIATION_COPY);
}
- (Class)restorationClass { return objc_getAssociatedObject(self, kRestoration); }
- (void)setRestorationClass:(Class)c { objc_setAssociatedObject(self, kRestoration, c, OBJC_ASSOCIATION_ASSIGN); }
- (id)document { return [[self windowController] document]; }
- (BOOL)validateMenuItem:(NSMenuItem *)item
{
    SEL a = [item action];
    int tab = [self _finchValidatesTabItem:item];
    if (tab >= 0)
        return tab;
    if (a == @selector(performClose:))
        return [self styleMask] & NSWindowStyleMaskClosable ? YES : [self _finchHasCloseTarget];
    if (a == @selector(performMiniaturize:))
        return ([self styleMask] & NSWindowStyleMaskMiniaturizable) != 0;
    if (a == @selector(performZoom:))
        return ([self styleMask] & NSWindowStyleMaskResizable) != 0;
    return [self respondsToSelector:a];
}
- (BOOL)_finchHasCloseTarget { return NO; }
/* Private, as Apple's: a left mouse-down's drags and up go to this view from now on. A view
 * inside it that took the mouse-down itself (an AppKit control in a SwiftUI view) keeps them,
 * as an inner control wins over its container's gestures; the container's recognizers still
 * see them on their way. */
- (void)_latchView:(NSView *)view forEvent:(NSEvent *)event
{
    if ([event type] != NSEventTypeLeftMouseDown || !_mouseDownView)
        return;
    if (_mouseDownView != view && [_mouseDownView isDescendantOf:view])
        return;
    _mouseDownView = view;
}

@end

#pragma mark - More of what apps call

static char bottom_corner_key;

@implementation NSWindow (FinchMoreCalls)

/* Whether the window's bottom corners are rounded (private; on by default, as Apple's). */
- (BOOL)bottomCornerRounded
{
    NSNumber *v = objc_getAssociatedObject(self, &bottom_corner_key);
    return v ? [v boolValue] : YES;
}

- (void)setBottomCornerRounded:(BOOL)flag
{
    objc_setAssociatedObject(self, &bottom_corner_key, @(flag), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}

+ (void)removeFrameUsingName:(NSWindowFrameAutosaveName)name
{
    if ([name length])
        [[NSUserDefaults standardUserDefaults] removeObjectForKey:[@"NSWindow Frame " stringByAppendingString:name]];
}

/* The windows on screen, front to back: this app's, or with
   NSWindowNumberListAllApplications every app's (from the window server). */
+ (NSArray<NSNumber *> *)windowNumbersWithOptions:(NSWindowNumberListOptions)options
{
    NSMutableArray *out = [NSMutableArray array];
    if (options & NSWindowNumberListAllApplications) {
        uint32_t count = 0;
        FWSWindowInfo *list = FWSCopyWindowList(&count);
        for (uint32_t i = 0; i < count; i++)
            if (list[i].on_screen)
                [out addObject:@(list[i].window)];
        free(list);
        return out;
    }
    for (NSWindow *w in [NSApp orderedWindows])
        if ([w isVisible] && [w windowNumber] > 0)
            [out addObject:@([w windowNumber])];
    return out;
}

/* The frontmost window at a point (screen coordinates) below the given one, of any app. */
+ (NSInteger)windowNumberAtPoint:(NSPoint)point belowWindowWithWindowNumber:(NSInteger)windowNumber
{
    uint32_t count = 0;
    FWSWindowInfo *list = FWSCopyWindowList(&count);
    CGFloat top = NSMaxY([[[NSScreen screens] firstObject] frame]);
    BOOL below = windowNumber <= 0;
    NSInteger found = 0;
    for (uint32_t i = 0; i < count && !found; i++) {
        if ((NSInteger)list[i].window == windowNumber) {
            below = YES;
            continue;
        }
        if (!below || !list[i].on_screen)
            continue;
        NSRect r = NSMakeRect(list[i].frame.x, top - list[i].frame.y - list[i].frame.height, list[i].frame.width,
                              list[i].frame.height);
        if (NSPointInRect(point, r))
            found = (NSInteger)list[i].window;
    }
    free(list);
    return found;
}

- (void)invalidateCursorRectsForView:(NSView *)view
{
    /* (as on macOS, only in the key window: another asks for them all when it is) */
    if (view && _w.key && [self areCursorRectsEnabled]) {
        [view discardCursorRects];
        [view resetCursorRects];
        [self _finchPointerKeyChanged];
    }
}

/* (dragging: NSDraggingSession.m) */

@end

static char window_layout_direction_key;

@implementation NSWindow (FinchLayoutDirection)
- (NSUserInterfaceLayoutDirection)userInterfaceLayoutDirection
{
    NSNumber *v = objc_getAssociatedObject(self, &window_layout_direction_key);
    return v ? (NSUserInterfaceLayoutDirection)[v integerValue] : [NSApp userInterfaceLayoutDirection];
}
- (void)setUserInterfaceLayoutDirection:(NSUserInterfaceLayoutDirection)direction
{
    objc_setAssociatedObject(self, &window_layout_direction_key, @(direction), OBJC_ASSOCIATION_RETAIN_NONATOMIC);
}
@end
