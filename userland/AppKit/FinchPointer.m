/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What a window does with the pointer besides handing on its events: tracking
 * areas are brought up to date when a view's geometry has changed, cursor
 * rects are asked for anew, and the cursor is that of the frontmost cursor
 * rect or cursor-updating tracking area under the pointer. When each call
 * comes was measured on macOS 26 (appkit-pointer-test).
 */
#import "NSView_Finch.h"
#import "FinchPointer.h"

@implementation FinchCursorRect
- (void)dealloc
{
    [_cursor release];
    [super dealloc];
}
@end

@interface FinchPointer : NSObject {
@public
    id region;        /* the FinchCursorRect or NSTrackingArea that has the cursor */
    NSPoint point;    /* the pointer, when it was last in the window */
    BOOL inside, down; /* it is in the window; a button is down */
    BOOL views, all;  /* some views' geometry has changed; every view's cursor rects are to be asked for */
}
@end
@implementation FinchPointer
- (void)dealloc
{
    [region release];
    [super dealloc];
}
@end

static char pointer_key;

static FinchPointer *
pointer(NSWindow *w)
{
    FinchPointer *p = objc_getAssociatedObject(w, &pointer_key);
    if (!p) {
        p = [[[FinchPointer alloc] init] autorelease];
        objc_setAssociatedObject(w, &pointer_key, p, OBJC_ASSOCIATION_RETAIN);
    }
    return p;
}

/* Whether a tracking area works now, as its options say. */
BOOL
FinchTrackingAreaIsActive(NSTrackingArea *a, NSWindow *w)
{
    NSTrackingAreaOptions o = [a options];
    if (o & NSTrackingActiveAlways)
        return YES;
    if (o & NSTrackingActiveInActiveApp)
        return [NSApp isActive];
    if (o & NSTrackingActiveInKeyWindow)
        return [w isKeyWindow];
    return (o & NSTrackingActiveWhenFirstResponder) && [w isKeyWindow] && [w firstResponder] == [a _finchView];
}

/* The frontmost cursor rect or cursor-updating area at a point of the window. */
static id
region_at(NSView *v, NSPoint p, NSWindow *w, BOOL rects)
{
    if ([v isHidden])
        return nil;
    for (NSView *s in [[v subviews] reverseObjectEnumerator]) {
        id r = region_at(s, p, w, rects);
        if (r)
            return r;
    }
    NSArray *areas = [v trackingAreas], *mine = rects ? [v _finchCursorRects] : nil;
    if (![areas count] && ![mine count])
        return nil;
    NSPoint q = [v convertPoint:p fromView:nil];
    if (!NSPointInRect(q, [v visibleRect]))
        return nil;
    for (FinchCursorRect *r in [mine reverseObjectEnumerator])
        if (NSMouseInRect(q, r->_rect, [v isFlipped]))
            return r;
    for (NSTrackingArea *a in [areas reverseObjectEnumerator])
        if (([a options] & NSTrackingCursorUpdate) && NSPointInRect(q, [a rect]) && FinchTrackingAreaIsActive(a, w))
            return a;
    return nil;
}

static NSView *
top_view(NSWindow *w)
{
    return [[w contentView] superview] ?: [w contentView];
}

static void
set_region(NSWindow *w, FinchPointer *p, id region, NSEvent *event)
{
    if (region == p->region)
        return;
    id old = p->region;
    p->region = [region retain];
    [old autorelease];
    if (!region) {
        [[NSCursor arrowCursor] set];
    } else if ([region isKindOfClass:[FinchCursorRect class]]) {
        [((FinchCursorRect *)region)->_cursor set];
    } else {
        id owner = [region owner];
        NSEvent *e = [NSEvent enterExitEventWithType:NSEventTypeCursorUpdate location:p->point
                                       modifierFlags:event ? [event modifierFlags] : [NSEvent modifierFlags]
                                           timestamp:event ? [event timestamp] : [NSProcessInfo processInfo].systemUptime
                                        windowNumber:[w windowNumber] context:nil eventNumber:0 trackingNumber:(NSInteger)region
                                            userData:(void *)[region userInfo]];
        if ([owner respondsToSelector:@selector(cursorUpdate:)])
            [owner cursorUpdate:e];
    }
}

static void
update_region(NSWindow *w, FinchPointer *p, NSEvent *event)
{
    if (p->down)
        return;
    BOOL rects = [w isKeyWindow] && [w areCursorRectsEnabled];
    set_region(w, p, p->inside ? region_at(top_view(w), p->point, w, rects) : nil, event);
}

@implementation NSWindow (FinchPointer)

- (void)_finchPointerAt:(NSPoint)point inside:(BOOL)inside event:(NSEvent *)event
{
    FinchPointer *p = pointer(self);
    p->point = point;
    p->inside = inside;
    if ([event type] == NSEventTypeMouseMoved)
        p->down = NO; /* (a control that tracked the mouse has had the up) */
    update_region(self, p, event);
}

/* The cursor stays as it was while a button is down. */
- (void)_finchPointerButton:(BOOL)down event:(NSEvent *)event
{
    FinchPointer *p = pointer(self);
    p->down = down;
    if (!down)
        [self _finchPointerAt:[event locationInWindow] inside:p->inside event:event];
}

/* A key window has its cursor rects; one that isn't lets go of the cursor. */
- (void)_finchPointerKeyChanged
{
    FinchPointer *p = pointer(self);
    if ([self isKeyWindow] && p->inside)
        p->point = [self mouseLocationOutsideOfEventStream];
    update_region(self, p, nil);
}

- (void)_finchTrackingChanged:(BOOL)all
{
    FinchPointer *p = pointer(self);
    p->views = YES;
    p->all |= all;
    if ([self isVisible])
        FinchApplicationNeedsDisplay();
}

/* With the display of a window: its views' tracking areas and cursor rects are made to fit. */
- (void)_finchUpdateTracking
{
    FinchPointer *p = objc_getAssociatedObject(self, &pointer_key);
    if (!p || !p->views)
        return;
    BOOL all = p->all;
    p->views = p->all = NO;
    [top_view(self) _finchUpdateTracking:NO cursorRects:all enabled:[self areCursorRectsEnabled]];
    /* (what was under the pointer may have been made anew, or gone) */
    if (p->region || p->inside)
        update_region(self, p, nil);
}

- (void)cursorUpdate:(NSEvent *)event
{
    [[NSCursor arrowCursor] set];
}

@end
