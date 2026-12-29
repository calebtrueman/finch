/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Resizing a window by its edges. The window server has the edges and the drag
 * (docs/design/WINDOWSERVER.md, "Resizing"): it asks for one frame after
 * another, and AppKit answers each when the window has it. For the app it is a
 * live resize as macOS's: the notifications, viewWillStartLiveResize and
 * viewDidEndLiveResize, the run loop in the event tracking mode in between, and
 * the delegate asked about each size.
 */
#import "AppKit_Finch.h"

@interface FinchLiveResize : NSObject {
@public
    FWSEvent latest;
    BOOL waiting; /* `latest` hasn't been dealt with */
    BOOL queued, running, over;
    FWSRect taken; /* the last frame that the window was given */
}
@end
@implementation FinchLiveResize
@end

static char resize_key, told_key, preserves_key;

static FinchLiveResize *
live(NSWindow *w)
{
    return objc_getAssociatedObject(w, &resize_key);
}

static void
each_view(NSView *v, SEL selector)
{
    for (NSView *s in [[[v subviews] copy] autorelease])
        each_view(s, selector);
    ((void (*)(id, SEL))objc_msgSend)(v, selector);
}

@implementation NSWindow (FinchWindowResizing)

- (void)_finchTellResizing
{
    uint32_t server = [self _finchServerNumber];
    if (!server) {
        objc_setAssociatedObject(self, &told_key, nil, OBJC_ASSOCIATION_RETAIN);
        return;
    }
    NSWindowStyleMask style = [self styleMask];
    FWSResizing r = {0};
    if ((style & NSWindowStyleMaskResizable) && !(style & NSWindowStyleMaskFullScreen))
        r.edges = FWS_EDGE_ALL;
    NSSize least = [self minSize], most = [self maxSize];
    NSRect frame = [self frame], content = [self contentRectForFrameRect:frame];
    NSScreen *screen = [self screen] ?: [NSScreen mainScreen];
    r.min_width = MAX(least.width, [NSWindow minFrameWidthWithTitle:@"" styleMask:style]);
    r.min_height = MAX(least.height, NSHeight(frame) - NSHeight(content));
    r.max_width = most.width, r.max_height = most.height;
    NSSize ratio = [self aspectRatio], step = [self resizeIncrements];
    if (NSEqualSizes(ratio, NSZeroSize)) {
        ratio = [self contentAspectRatio];
        r.inset_width = NSWidth(frame) - NSWidth(content);
        r.inset_height = NSHeight(frame) - NSHeight(content);
    }
    r.ratio_width = ratio.width, r.ratio_height = ratio.height;
    NSSize contentStep = [self contentResizeIncrements];
    r.step_width = MAX(step.width, contentStep.width), r.step_height = MAX(step.height, contentStep.height);
    r.top = NSMaxY([screen frame]) - NSMaxY([screen visibleFrame]);
    NSData *told = objc_getAssociatedObject(self, &told_key), *now = [NSData dataWithBytes:&r length:sizeof r];
    if ([told isEqual:now])
        return;
    objc_setAssociatedObject(self, &told_key, now, OBJC_ASSOCIATION_RETAIN);
    FWSSetWindowResizing(server, &r);
}

- (BOOL)inLiveResize { return live(self) && live(self)->running; }

- (BOOL)preservesContentDuringLiveResize { return !objc_getAssociatedObject(self, &preserves_key); }
- (void)setPreservesContentDuringLiveResize:(BOOL)flag
{
    objc_setAssociatedObject(self, &preserves_key, flag ? nil : @YES, OBJC_ASSOCIATION_RETAIN);
}

/*
 * The window server's question. It comes from the run loop, whatever is running: the latest is
 * kept, and an event in the queue begins the resize when the app next handles events.
 */
- (void)_finchResizeAsked:(const FWSEvent *)e
{
    FinchLiveResize *l = live(self);
    if (!l) {
        l = [[[FinchLiveResize alloc] init] autorelease];
        objc_setAssociatedObject(self, &resize_key, l, OBJC_ASSOCIATION_RETAIN);
    }
    l->latest = *e;
    l->waiting = YES;
    l->over = e->key_code == FWS_RESIZE_END;
    if (l->queued || l->running)
        return;
    l->queued = YES;
    [NSApp postEvent:[NSEvent otherEventWithType:NSEventTypeAppKitDefined location:NSZeroPoint
                                   modifierFlags:(NSEventModifierFlags)e->modifiers timestamp:e->timestamp
                                    windowNumber:[self windowNumber] context:nil subtype:FinchEventSubtypeLiveResize
                                           data1:0 data2:0]
             atStart:NO];
}

/* The frame asked for, as the delegate would have it: the edges that aren't held stay. */
- (void)_finchTakeFrame:(const FWSEvent *)e
{
    CGFloat top = NSMaxY([[NSScreen mainScreen] frame]);
    NSRect asked = NSMakeRect(e->x, top - e->y - e->delta_y, e->delta_x, e->delta_y), now = [self frame];
    NSSize size = asked.size;
    id d = [self delegate];
    if ([d respondsToSelector:@selector(windowWillResize:toSize:)])
        size = [d windowWillResize:self toSize:size];
    NSRect f = {now.origin, size};
    if (e->modifiers & NSEventModifierFlagOption) {
        f.origin.x = round(NSMidX(asked) - size.width / 2);
        f.origin.y = round(NSMidY(asked) - size.height / 2);
    } else {
        if (e->button & FWS_EDGE_LEFT)
            f.origin.x = NSMaxX(now) - size.width;
        if (!(e->button & FWS_EDGE_TOP))
            f.origin.y = NSMaxY(now) - size.height;
    }
    [self setFrame:f display:YES];
}

- (void)_finchRunLiveResize
{
    FinchLiveResize *l = [[live(self) retain] autorelease];
    if (!l || l->running)
        return;
    l->queued = NO;
    if (!l->waiting)
        return;
    NSWindow *modal = [NSApp modalWindow];
    if (![self isVisible] || (modal && modal != self && ![self worksWhenModal])) {
        l->waiting = NO;
        FWSWindowResized([self _finchServerNumber], l->latest.click_count, true);
        if (modal)
            NSBeep();
        return;
    }
    [[self retain] autorelease];
    if (!([self styleMask] & NSWindowStyleMaskNonactivatingPanel) && !(l->latest.modifiers & NSEventModifierFlagCommand)) {
        [NSApp activateIgnoringOtherApps:YES];
        if ([self canBecomeKeyWindow])
            [self makeKeyAndOrderFront:self];
        else
            [self orderFront:self];
    }
    NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
    NSView *top = [[self contentView] superview] ?: [self contentView];
    l->running = YES;
    [nc postNotificationName:NSWindowWillStartLiveResizeNotification object:self];
    each_view(top, @selector(viewWillStartLiveResize));
    for (;;) {
        @autoreleasepool {
            BOOL over = l->over;
            if (l->waiting) {
                FWSEvent e = l->latest;
                l->waiting = NO;
                FWSRect asked = {e.x, e.y, e.delta_x, e.delta_y};
                if (e.key_code != FWS_RESIZE_BEGIN && memcmp(&asked, &l->taken, sizeof asked))
                    [self _finchTakeFrame:&e];
                l->taken = asked;
                FWSWindowResized([self _finchServerNumber], e.click_count, false);
            }
            if (over || ![self isVisible] || ![self _finchServerNumber])
                break;
            [NSApp updateWindows];
            if (!l->waiting)
                CFRunLoopRunInMode((CFStringRef)NSEventTrackingRunLoopMode, 1e10, true);
        }
    }
    l->running = l->over = NO;
    each_view([[self contentView] superview] ?: [self contentView], @selector(viewDidEndLiveResize));
    [nc postNotificationName:NSWindowDidEndLiveResizeNotification object:self];
}

@end
