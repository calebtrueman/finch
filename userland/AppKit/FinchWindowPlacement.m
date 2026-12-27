/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Where windows go (docs/design/FIELDWORK.md, "Placing windows"): zoom and full
 * screen, and dragging a window. In Fieldwork, a window dragged near another's
 * edge or centre, or the workbench's, is held there, and a hairline shows what it
 * lines up with; with Option down, the workbench's zones show and the window
 * takes the one under the pointer. Escape puts it back. A window put in a zone or
 * filling the workbench gets its own size back when it is dragged away, or
 * zoomed again. The window server draws the guides (FWS_SET_GUIDES).
 */
#import "AppKit_Finch.h"
#import "FinchTheme.h"

enum { HOLD = 8, GUTTER = 8 }; /* how near an edge holds a window; the space around zones */

static char own_frame_key, placed_frame_key, windowed_frame_key;

static NSRect
frame_for(NSWindow *w, const void *key)
{
    NSValue *v = objc_getAssociatedObject(w, key);
    return v ? [v rectValue] : NSZeroRect;
}

static void
set_frame_for(NSWindow *w, const void *key, NSRect r)
{
    objc_setAssociatedObject(w, key, NSIsEmptyRect(r) ? nil : [NSValue valueWithRect:r], OBJC_ASSOCIATION_RETAIN);
}

/* Whether the window is where a zone or a zoom put it. */
static BOOL
is_placed(NSWindow *w)
{
    NSRect p = frame_for(w, &placed_frame_key);
    return !NSIsEmptyRect(p) && NSEqualRects(p, [w frame]);
}

/* Put a window somewhere, remembering the frame the user gave it. */
static void
place(NSWindow *w, NSRect r, NSRect own)
{
    NSSize least = [w minSize], most = [w maxSize];
    CGFloat top = NSMaxY(r);
    r.size.width = MAX(least.width, MIN(most.width, r.size.width));
    r.size.height = MAX(least.height, MIN(most.height, r.size.height));
    r.origin.y = top - r.size.height;
    if (!is_placed(w))
        set_frame_for(w, &own_frame_key, own);
    [w setFrame:r display:YES];
    set_frame_for(w, &placed_frame_key, [w frame]);
}

#pragma mark - Guides

/* What a dragged window lines up with: the other windows on the screen, and the workbench (first). */
static NSUInteger
gather(NSWindow *w, NSRect *out, NSUInteger room)
{
    NSUInteger n = 0;
    NSRect screen = [[w screen] ?: [NSScreen mainScreen] frame];
    out[n++] = [[w screen] ?: [NSScreen mainScreen] visibleFrame];
    uint32_t count = 0;
    FWSWindowInfo *list = FWSCopyWindowList(&count);
    for (uint32_t i = 0; i < count && n < room; i++) {
        const FWSWindowInfo *o = &list[i];
        if (!o->on_screen || o->level != 0 || o->alpha == 0 || (NSInteger)o->window == [w windowNumber] ||
            o->frame.width < 40 || o->frame.height < 40)
            continue;
        BOOL child = NO;
        for (NSWindow *c in [w childWindows])
            child |= [c windowNumber] == (NSInteger)o->window;
        if (!child)
            out[n++] = NSMakeRect(o->frame.x, NSMaxY(screen) - o->frame.y - o->frame.height, o->frame.width, o->frame.height);
    }
    free(list);
    return n;
}

/*
 * One axis: the least move, within HOLD, that puts an edge of [lo, hi] on an edge
 * of another window (or the two centres together); *at is the line they share, and
 * *which the window. The workbench's edges hold a window only from inside.
 */
static BOOL
hold(CGFloat lo, CGFloat hi, const NSRect *others, NSUInteger n, BOOL vertical, CGFloat crossLo, CGFloat crossHi, CGFloat *move,
     CGFloat *at, NSUInteger *which)
{
    CGFloat best = HOLD + 0.5;
    CGFloat mine[3] = {lo, hi, (lo + hi) / 2};
    for (NSUInteger i = 0; i < n; i++) {
        CGFloat a = vertical ? NSMinY(others[i]) : NSMinX(others[i]), b = vertical ? NSMaxY(others[i]) : NSMaxX(others[i]);
        CGFloat ca = vertical ? NSMinX(others[i]) : NSMinY(others[i]), cb = vertical ? NSMaxX(others[i]) : NSMaxY(others[i]);
        /* near each other: a window across the screen says nothing */
        if (i > 0 && (ca > crossHi + 160 || cb < crossLo - 160))
            continue;
        CGFloat theirs[3] = {a, b, (a + b) / 2};
        for (int m = 0; m < 3; m++)
            for (int t = 0; t < 3; t++) {
                if ((m == 2) != (t == 2) || (i == 0 && m != t))
                    continue;
                CGFloat d = theirs[t] - mine[m];
                if (fabs(d) < fabs(best)) {
                    best = d;
                    *at = theirs[t];
                    *which = i;
                }
            }
    }
    if (fabs(best) > HOLD)
        return NO;
    *move = best;
    return YES;
}

/* A frame held by what is near it, and the guides that say so. */
static NSRect
held(NSRect f, const NSRect *others, NSUInteger n, NSRect *lines, NSUInteger *count)
{
    CGFloat move, at = 0;
    NSUInteger which = 0;
    BOOL across = NO, up = NO;
    CGFloat x = 0, y = 0;
    NSUInteger xi = 0, yi = 0;
    if (hold(NSMinX(f), NSMaxX(f), others, n, NO, NSMinY(f), NSMaxY(f), &move, &at, &which)) {
        f.origin.x += move;
        x = at, xi = which, across = YES;
    }
    if (hold(NSMinY(f), NSMaxY(f), others, n, YES, NSMinX(f), NSMaxX(f), &move, &at, &which)) {
        f.origin.y += move;
        y = at, yi = which, up = YES;
    }
    *count = 0;
    /* (a line runs along both windows, and a little past them) */
    if (across) {
        CGFloat a = MIN(NSMinY(f), NSMinY(others[xi])) - (xi ? 12 : 0), b = MAX(NSMaxY(f), NSMaxY(others[xi])) + (xi ? 12 : 0);
        lines[(*count)++] = NSMakeRect(MIN(x, NSMaxX(others[0]) - 1), a, 1, b - a);
    }
    if (up) {
        CGFloat a = MIN(NSMinX(f), NSMinX(others[yi])) - (yi ? 12 : 0), b = MAX(NSMaxX(f), NSMaxX(others[yi])) + (yi ? 12 : 0);
        lines[(*count)++] = NSMakeRect(a, MIN(y, NSMaxY(others[0]) - 1), b - a, 1);
    }
    return f;
}

#pragma mark - Zones

/*
 * The zone for a pointer: the workbench's left and right thirds hold its halves, their
 * ends its quarters; between them, the whole workbench.
 */
static NSRect
zone_at(NSPoint p, NSRect bench)
{
    CGFloat w = (NSWidth(bench) - 3 * GUTTER) / 2, h = (NSHeight(bench) - 3 * GUTTER) / 2;
    CGFloat fx = (p.x - NSMinX(bench)) / NSWidth(bench), fy = (p.y - NSMinY(bench)) / NSHeight(bench);
    if (fx > 1 / 3. && fx < 2 / 3.)
        return bench;
    NSRect z = NSMakeRect(fx < 0.5 ? NSMinX(bench) + GUTTER : NSMaxX(bench) - GUTTER - w, NSMinY(bench) + GUTTER, w,
                          NSHeight(bench) - 2 * GUTTER);
    if (fy > 0.75 || fy < 0.25) {
        z.size.height = h;
        if (fy > 0.75)
            z.origin.y = NSMaxY(bench) - GUTTER - h;
    }
    return NSIntegralRect(z);
}

static FWSGuide
guide(NSRect r, uint32_t kind)
{
    CGFloat top = NSMaxY([[NSScreen mainScreen] frame]);
    return (FWSGuide){{NSMinX(r), top - NSMaxY(r), NSWidth(r), NSHeight(r)}, kind, 0};
}

static void
show_zones(NSRect lit, NSRect bench)
{
    FWSGuide g[5];
    uint32_t n = 0;
    for (int i = 0; i < 4; i++) {
        NSPoint p = NSMakePoint(i & 1 ? NSMaxX(bench) - 1 : NSMinX(bench), i & 2 ? NSMaxY(bench) - 1 : NSMinY(bench));
        NSRect z = zone_at(p, bench);
        if (!NSContainsRect(lit, z))
            g[n++] = guide(z, FWS_GUIDE_ZONE);
    }
    g[n++] = guide(lit, FWS_GUIDE_ZONE_LIT);
    FWSSetGuides(g, n);
}

@implementation NSWindow (FinchWindowPlacement)

#pragma mark - Zoom and full screen

- (BOOL)isZoomed
{
    return NSEqualRects([self frame], [self _finchStandardFrame]);
}

/* The frame zooming gives: the delegate's, within the workbench; or all of it. */
- (NSRect)_finchStandardFrame
{
    NSRect bench = [[self screen] ?: [NSScreen mainScreen] visibleFrame];
    id d = [self delegate];
    if ([d respondsToSelector:@selector(windowWillUseStandardFrame:defaultFrame:)])
        return [d windowWillUseStandardFrame:self defaultFrame:bench];
    return bench;
}

/* To a frame, or back from it to the window's own. */
- (void)_finchFill:(NSRect)r
{
    if (NSIsEmptyRect(r))
        return;
    NSRect own = frame_for(self, &own_frame_key);
    BOOL back = (is_placed(self) || NSEqualRects([self frame], r)) && !NSIsEmptyRect(own);
    id d = [self delegate];
    if ([d respondsToSelector:@selector(windowShouldZoom:toFrame:)] && ![d windowShouldZoom:self toFrame:back ? own : r])
        return;
    if (back) {
        set_frame_for(self, &placed_frame_key, NSZeroRect);
        [self setFrame:own display:YES];
    } else
        place(self, r, [self frame]);
}

- (void)zoom:(id)sender
{
    if ([self styleMask] & NSWindowStyleMaskFullScreen)
        return;
    [self _finchFill:[self _finchStandardFrame]];
}

/* A double-click in the title bar: the whole workbench and back, or what the user's settings say. */
- (void)_finchTitlebarDoubleClicked
{
    NSString *action = [[NSUserDefaults standardUserDefaults] stringForKey:@"AppleActionOnDoubleClick"];
    NSWindowStyleMask style = [self styleMask];
    if ([action isEqualToString:@"None"] || (style & NSWindowStyleMaskFullScreen))
        return;
    if ([action isEqualToString:@"Minimize"])
        [self performMiniaturize:self];
    else if (style & NSWindowStyleMaskResizable)
        [self _finchFill:[[self screen] ?: [NSScreen mainScreen] visibleFrame]];
}

/* Full screen: everything under the Instrument Bar, which stays, as it holds the app's menus; the Rail retracts. */
- (void)toggleFullScreen:(id)sender
{
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    NSScreen *screen = [self screen] ?: [NSScreen mainScreen];
    if (!([self styleMask] & NSWindowStyleMaskFullScreen)) {
        if (!([self styleMask] & NSWindowStyleMaskResizable))
            return;
        [nc postNotificationName:NSWindowWillEnterFullScreenNotification object:self];
        set_frame_for(self, &windowed_frame_key, [self frame]);
        [self setStyleMask:[self styleMask] | NSWindowStyleMaskFullScreen];
        NSRect all = [screen frame];
        all.size.height = NSMaxY([screen visibleFrame]) - NSMinY(all);
        [self setFrame:all display:YES];
        [nc postNotificationName:NSWindowDidEnterFullScreenNotification object:self];
    } else {
        [nc postNotificationName:NSWindowWillExitFullScreenNotification object:self];
        [self setStyleMask:[self styleMask] & ~NSWindowStyleMaskFullScreen];
        NSRect r = frame_for(self, &windowed_frame_key);
        if (!NSIsEmptyRect(r))
            [self setFrame:r display:YES];
        set_frame_for(self, &windowed_frame_key, NSZeroRect);
        [nc postNotificationName:NSWindowDidExitFullScreenNotification object:self];
    }
}

#pragma mark - Dragging

- (void)performWindowDragWithEvent:(NSEvent *)event
{
    if (![self isMovable] || ([self styleMask] & NSWindowStyleMaskFullScreen))
        return;
    /* on the screen: window coordinates shift under the pointer as the window moves */
    NSPoint start = FinchEventScreenLocation(event), last = start;
    NSRect before = [self frame], free = before;
    BOOL fieldwork = !FinchThemeIsClassic() && [self level] == NSNormalWindowLevel;
    BOOL moved = NO, lined = NO, dropped = NO;
    NSRect others[64], zone = NSZeroRect;
    NSUInteger n = 0;
    NSRect bench = [[self screen] ?: [NSScreen mainScreen] visibleFrame];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSWindowWillMoveNotification object:self];
    NSEventMask mask = NSEventMaskLeftMouseUp | NSEventMaskLeftMouseDragged;
    if (fieldwork)
        mask |= NSEventMaskFlagsChanged | NSEventMaskKeyDown;
    NSEvent *e;
    while ((e = [self nextEventMatchingMask:mask])) {
        NSEventType type = [e type];
        if (type == NSEventTypeKeyDown) {
            if (![[e charactersIgnoringModifiers] isEqualToString:@"\x1b"])
                continue;
            /* Escape: back where it was */
            [self setFrame:before display:YES];
            zone = NSZeroRect;
            break;
        }
        if (type != NSEventTypeFlagsChanged)
            last = FinchEventScreenLocation(e);
        if (!fieldwork) {
            [self setFrameOrigin:NSMakePoint(before.origin.x + last.x - start.x, before.origin.y + last.y - start.y)];
            if (type == NSEventTypeLeftMouseUp)
                break;
            continue;
        }
        if (!moved && hypot(last.x - start.x, last.y - start.y) >= 3) {
            moved = YES;
            n = gather(self, others, 64);
            NSRect own = frame_for(self, &own_frame_key);
            if (is_placed(self) && !NSIsEmptyRect(own)) {
                /* taken out of its zone: its own size again, held at the same place along its title bar */
                CGFloat along = (start.x - NSMinX(before)) / MAX(1, NSWidth(before));
                free = NSMakeRect(round(start.x - along * NSWidth(own)), NSMaxY(before) - NSHeight(own), NSWidth(own), NSHeight(own));
                [self setFrame:free display:YES];
            }
        }
        if (moved) {
            NSRect f = NSOffsetRect(free, last.x - start.x, last.y - start.y);
            zone = ([e modifierFlags] & NSEventModifierFlagOption) && ([self styleMask] & NSWindowStyleMaskResizable)
                       ? zone_at(last, bench) : NSZeroRect;
            NSRect lines[2];
            NSUInteger count = 0;
            if (NSIsEmptyRect(zone))
                f = held(f, others, n, lines, &count);
            [self setFrameOrigin:f.origin];
            if (!NSIsEmptyRect(zone))
                show_zones(zone, bench);
            else if (count || lined) {
                FWSGuide g[2];
                for (NSUInteger i = 0; i < count; i++)
                    g[i] = guide(lines[i], FWS_GUIDE_LINE);
                FWSSetGuides(g, (uint32_t)count);
            }
            lined = count || !NSIsEmptyRect(zone);
        }
        if (type == NSEventTypeLeftMouseUp) {
            dropped = YES;
            break;
        }
    }
    if (lined)
        FWSSetGuides(NULL, 0);
    if (dropped && !NSIsEmptyRect(zone)) {
        set_frame_for(self, &placed_frame_key, NSZeroRect);
        place(self, zone, free);
    }
}

@end
