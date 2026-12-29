/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Tool tips. A tip is a tracking area owned by the manager; 1.5 seconds after the
 * pointer comes into it (NSInitialToolTipDelay, milliseconds) its text shows below the
 * pointer, for ten seconds or until the pointer leaves, a button or key goes down or
 * the app is left. Soon after one tip has gone the next shows at once. The times are
 * macOS 26's; the look is the theme's.
 */
#import "AppKit_Finch.h"
#import "NSView_Finch.h"
#import "FinchToolTips.h"
#import "FinchTheme.h"

static const NSTimeInterval SHOWN_FOR = 10, QUICK = 0.4;
static const CGFloat BELOW = 18, MARGIN_X = 6, MARGIN_Y = 2, WIDEST = 300;
static const NSInteger LEVEL = 103;

@implementation NSToolTip
- (void)dealloc
{
    if (_string)
        [_owner release];
    [_area release];
    [super dealloc];
}
@end

@interface FinchToolTipView : NSView {
@public
    NSAttributedString *_text;
}
@end
@implementation FinchToolTipView
- (BOOL)isFlipped { return YES; }
- (void)dealloc
{
    [_text release];
    [super dealloc];
}
- (void)drawRect:(NSRect)dirty
{
    BOOL fieldwork = !FinchThemeIsClassic();
    NSColor *back = (fieldwork ? FinchThemePaletteColor(@"slate") : nil) ?: [NSColor controlBackgroundColor];
    NSColor *line = (fieldwork ? FinchThemePaletteColor(@"outline") : nil) ?: [NSColor separatorColor];
    NSBezierPath *p = [NSBezierPath bezierPathWithRoundedRect:NSInsetRect([self bounds], 0.5, 0.5) xRadius:3 yRadius:3];
    [back setFill];
    [p fill];
    [line setStroke];
    [p stroke];
    [_text drawWithRect:NSInsetRect([self bounds], MARGIN_X, MARGIN_Y) options:NSStringDrawingUsesLineFragmentOrigin context:nil];
}
- (BOOL)isAccessibilityElement { return YES; }
- (NSAccessibilityRole)accessibilityRole { return NSAccessibilityHelpTagRole; }
- (id)accessibilityValue { return [_text string]; }
@end

@implementation NSToolTipManager {
    NSToolTip *_current;     /* the one the pointer is in, shown or to come; not retained */
    NSString *_string;       /* text's (_finchPointerOver:), with its key and view */
    id _key;
    NSView *_stringView;     /* not retained */
    NSTimer *_timer;
    NSPanel *_panel;
    NSDate *_removed;        /* when a tip last went */
    NSWindow *_lastWindow;   /* the window it was of; only compared */
    BOOL _shown;
}

+ (NSToolTipManager *)sharedToolTipManager
{
    static NSToolTipManager *m;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      m = [[self alloc] init];
      NSNotificationCenter *nc = [NSNotificationCenter defaultCenter];
      [nc addObserver:m selector:@selector(orderOutToolTips) name:NSApplicationDidResignActiveNotification object:nil];
      [nc addObserver:m selector:@selector(orderOutToolTips) name:NSMenuDidBeginTrackingNotification object:nil];
      [nc addObserver:m selector:@selector(_finchWindowGone:) name:NSWindowWillCloseNotification object:nil];
    });
    return m;
}

- (NSTimeInterval)toolTipDelay
{
    NSNumber *ms = [[NSUserDefaults standardUserDefaults] objectForKey:@"NSInitialToolTipDelay"];
    return [ms respondsToSelector:@selector(doubleValue)] && [ms doubleValue] >= 0 ? [ms doubleValue] / 1000 : 1.5;
}

#pragma mark Tips of views

- (void)_finchPlace:(NSToolTip *)tip
{
    NSView *v = tip->_view;
    NSRect r = tip->_whole ? [v bounds] : NSIntersectionRect(tip->_rect, [v bounds]);
    if (tip->_area && NSEqualRects([tip->_area rect], r))
        return;
    if (tip->_area)
        [v removeTrackingArea:tip->_area];
    [tip->_area release];
    /* (0x1000: private, an area made for a rect and not by the app) */
    tip->_area = [[NSTrackingArea alloc] initWithRect:r
                                              options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways | 0x1000
                                                owner:self userInfo:nil];
    [v addTrackingArea:tip->_area];
}

- (NSToolTipTag)_finchAddRect:(NSRect)rect owner:(id)owner data:(void *)data whole:(BOOL)whole part:(BOOL)part view:(NSView *)view
{
    NSToolTip *tip = [[[NSToolTip alloc] init] autorelease];
    tip->_view = view;
    tip->_rect = rect;
    tip->_string = [owner isKindOfClass:[NSString class]];
    tip->_owner = tip->_string ? [owner copy] : owner;
    tip->_data = data;
    tip->_whole = whole;
    tip->_part = part;
    [[view _finchToolTips:YES] addObject:tip];
    [self _finchPlace:tip];
    return (NSToolTipTag)tip;
}

- (void)_finchRemove:(NSToolTip *)tip
{
    if (tip == _current)
        [self orderOutToolTips];
    if (tip->_area)
        [tip->_view removeTrackingArea:tip->_area];
    [[tip->_view _finchToolTips:NO] removeObjectIdenticalTo:tip];
}

- (void)_finchRecompute:(NSView *)view
{
    NSArray *parts = [view _finchToolTipParts];
    NSArray *tips = [[[view _finchToolTips:NO] copy] autorelease];
    NSUInteger n = 0;
    for (NSToolTip *t in tips) {
        if (t->_part) {
            NSArray *p = n < [parts count] ? parts[n] : nil;
            if (p && NSEqualRects([p[0] rectValue], t->_rect) && [p[1] isEqual:t->_owner])
                n++;
            else
                [self _finchRemove:t]; /* (it and the parts after it are made anew) */
        } else {
            [self _finchPlace:t];
        }
    }
    for (; n < [parts count]; n++)
        [self _finchAddRect:[parts[n][0] rectValue] owner:parts[n][1] data:NULL whole:NO part:YES view:view];
}

- (NSToolTip *)_finchTipOf:(NSEvent *)event
{
    NSTrackingArea *a = [event trackingArea];
    for (NSToolTip *t in [[a _finchView] _finchToolTips:NO])
        if (t->_area == a)
            return t;
    return nil;
}

- (void)mouseEntered:(NSEvent *)event
{
    NSToolTip *t = [self _finchTipOf:event];
    /* (the innermost view's has it) */
    if (!t || (_current && _current != t && _current->_view != t->_view && [_current->_view isDescendantOf:t->_view]))
        return;
    [self orderOutToolTips];
    _current = t;
    [self _finchStartFor:t->_view];
}

- (void)mouseExited:(NSEvent *)event
{
    NSToolTip *t = [self _finchTipOf:event];
    if (!t || t != _current)
        return;
    [self orderOutToolTips];
    /* the one around it, if the pointer is still in that */
    NSPoint p = [event locationInWindow];
    for (NSView *v = [t->_view superview]; v; v = [v superview])
        for (NSToolTip *o in [[v _finchToolTips:NO] reverseObjectEnumerator])
            if ([o->_area _finchInside] && NSPointInRect([v convertPoint:p fromView:nil], [o->_area rect])) {
                _current = o;
                [self _finchStartFor:v];
                return;
            }
}

#pragma mark Tips of text

- (void)_finchPointerOver:(NSString *)string key:(id)key inView:(NSView *)view
{
    if (!string) {
        if (_string && view == _stringView)
            [self orderOutToolTips];
        return;
    }
    if (_string && view == _stringView && [key isEqual:_key])
        return;
    [self orderOutToolTips];
    _string = [string copy];
    _key = [key retain];
    _stringView = view;
    [self _finchStartFor:view];
}

#pragma mark Showing

- (void)_finchStartFor:(NSView *)view
{
    NSWindow *w = [view window];
    if (![NSApp isActive] && ![w allowsToolTipsWhenApplicationIsInactive])
        return;
    BOOL quick = _removed && w == _lastWindow && -[_removed timeIntervalSinceNow] < QUICK;
    _timer = [[NSTimer timerWithTimeInterval:quick ? 0.01 : [self toolTipDelay] target:self selector:@selector(_finchShow:)
                                    userInfo:nil repeats:NO] retain];
    [[NSRunLoop currentRunLoop] addTimer:_timer forMode:NSRunLoopCommonModes];
}

- (void)_finchStopTimer
{
    [_timer invalidate];
    [_timer release];
    _timer = nil;
}

- (void)_finchShow:(NSTimer *)timer
{
    [self _finchStopTimer];
    NSView *view = _string ? _stringView : _current ? _current->_view : nil;
    NSWindow *window = [view window];
    if (!window || ![window isVisible])
        return;
    NSPoint mouse = [NSEvent mouseLocation];
    NSString *s = _string;
    if (!s) {
        id owner = _current->_owner;
        NSPoint p = [view convertPoint:[window mouseLocationOutsideOfEventStream] fromView:nil];
        s = [owner respondsToSelector:@selector(view:stringForToolTip:point:userData:)]
                ? [owner view:view stringForToolTip:(NSToolTipTag)_current point:p userData:_current->_data] : [owner description];
    }
    if (![s length])
        return;
    [self _finchShowText:s at:mouse of:window];
}

- (void)_finchShowText:(NSString *)s at:(NSPoint)mouse of:(NSWindow *)window
{
    if (!_panel) {
        _panel = [[NSPanel alloc] initWithContentRect:NSMakeRect(0, 0, 10, 10)
                                            styleMask:NSWindowStyleMaskBorderless | NSWindowStyleMaskNonactivatingPanel
                                              backing:NSBackingStoreBuffered defer:NO];
        [_panel setReleasedWhenClosed:NO];
        [_panel setLevel:LEVEL];
        [_panel setOpaque:NO];
        [_panel setBackgroundColor:[NSColor clearColor]];
        [_panel setHasShadow:YES];
        [_panel setIgnoresMouseEvents:YES];
        [_panel setHidesOnDeactivate:NO];
        [_panel setExcludedFromWindowsMenu:YES];
        [_panel setAnimationBehavior:NSWindowAnimationBehaviorNone];
        [_panel setContentView:[[[FinchToolTipView alloc] initWithFrame:NSMakeRect(0, 0, 10, 10)] autorelease]];
    }
    FinchToolTipView *v = [_panel contentView];
    [v->_text release];
    v->_text = [[NSAttributedString alloc] initWithString:s attributes:@{
        NSFontAttributeName : [NSFont toolTipsFontOfSize:0], NSForegroundColorAttributeName : [NSColor labelColor]
    }];
    NSSize text = [v->_text boundingRectWithSize:NSMakeSize(WIDEST, 0) options:NSStringDrawingUsesLineFragmentOrigin context:nil].size;
    NSRect r = {{mouse.x, 0}, {ceil(text.width) + 2 * MARGIN_X, ceil(text.height) + 2 * MARGIN_Y}};
    r.origin.y = mouse.y - BELOW - NSHeight(r);
    NSScreen *screen = [window screen] ?: [NSScreen mainScreen];
    for (NSScreen *o in [NSScreen screens])
        if (NSMouseInRect(mouse, [o frame], NO))
            screen = o;
    NSRect on = [screen frame];
    r.origin.x = MAX(NSMinX(on), MIN(NSMinX(r), NSMaxX(on) - 1 - NSWidth(r)));
    if (NSMinY(r) < NSMinY(on))
        r.origin.y = mouse.y + 6; /* no room below: above the pointer */
    [_panel setAppearance:[window effectiveAppearance]];
    [_panel setLevel:MAX(LEVEL, [window level] + 1)];
    [_panel setFrame:r display:NO];
    [v setNeedsDisplay:YES];
    [_panel orderFront:nil];
    _shown = YES;
    _lastWindow = window;
    [self performSelector:@selector(_finchTimeUp) withObject:nil afterDelay:SHOWN_FOR inModes:@[ NSRunLoopCommonModes ]];
}

/* (what the pointer is in stays: the tip doesn't come again until the pointer does) */
- (void)_finchTimeUp
{
    [NSObject cancelPreviousPerformRequestsWithTarget:self selector:@selector(_finchTimeUp) object:nil];
    if (!_shown)
        return;
    _shown = NO;
    [_panel orderOut:nil];
    [_removed release];
    _removed = [[NSDate alloc] init];
}

- (void)orderOutToolTips
{
    [self _finchStopTimer];
    [self _finchTimeUp];
    _current = nil;
    _stringView = nil;
    [_string release];
    [_key release];
    _string = nil;
    _key = nil;
}

- (void)_finchViewGone:(NSView *)view
{
    if (view == (_string ? _stringView : _current ? _current->_view : nil))
        [self orderOutToolTips];
}

- (void)_finchWindowGone:(NSNotification *)n
{
    NSView *v = _string ? _stringView : _current ? _current->_view : nil;
    if (v && [v window] == [n object])
        [self orderOutToolTips];
}

@end

static char inactive_key;

@implementation NSWindow (FinchToolTips)
- (BOOL)allowsToolTipsWhenApplicationIsInactive { return [objc_getAssociatedObject(self, &inactive_key) boolValue]; }
- (void)setAllowsToolTipsWhenApplicationIsInactive:(BOOL)flag
{
    objc_setAssociatedObject(self, &inactive_key, flag ? @YES : nil, OBJC_ASSOCIATION_RETAIN);
}
@end
