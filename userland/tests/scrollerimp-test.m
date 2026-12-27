/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What WebKit asks of AppKit under its scroll bars and editing: scroller parts' places, scrolling's elastic and
 * momentum curves, the kill ring, and what views, windows, menus and scroll views are told.
 */
#import <AppKit/AppKit.h>
#include <dlfcn.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

@interface NSScrollerImp : NSObject
+ (CGFloat)scrollerWidthForControlSize:(NSControlSize)c scrollerStyle:(NSScrollerStyle)s;
+ (id)scrollerImpWithStyle:(NSScrollerStyle)s controlSize:(NSControlSize)c horizontal:(BOOL)h replacingScrollerImp:(id)p;
@property NSSize boundsSize;
@property CGFloat knobProportion, trackAlpha, knobAlpha, uiStateTransitionProgress, expansionTransitionProgress;
@property double doubleValue;
@property(getter=isEnabled) BOOL enabled;
@property(getter=isExpanded) BOOL expanded;
@property NSInteger knobStyle;
@property(getter=isHorizontal) BOOL horizontal;
@property(readonly) CGFloat trackBoxWidth, trackWidth, trackSideInset, trackEndInset, knobEndInset, knobMinLength, knobOverlapEndInset,
    trackOverlapEndInset;
@property(readonly) NSControlSize controlSize;
- (NSRect)rectForPart:(NSScrollerPart)p;
@end

@interface NSObject (Private)
- (id)initWithInitialOrigin:(NSPoint)o velocity:(NSPoint)v documentFrame:(NSRect)d constrainedClippingOrigin:(NSPoint)c
               clippingSize:(NSSize)s tolerance:(NSSize)t;
- (NSPoint)positionAfterDuration:(double)d;
- (void)calculateToReachDestination;
- (NSPoint)destinationOrigin;
- (void)setDestinationOrigin:(NSPoint)p;
- (double)durationUntilStop;
- (void)filterInputDelta:(NSPoint)d timestamp:(double)t outputDelta:(NSPoint *)p velocity:(NSPoint *)v;
@end

@interface NSWindow (Private)
- (id)_oldFirstResponderBeforeBecoming;
- (id)_newFirstResponderAfterResigning __attribute__((objc_method_family(none)));
@end
@interface NSMenu (Private)
+ (NSInteger)menuTypeForEvent:(NSEvent *)e;
@end
@interface NSClipView (Private)
- (BOOL)_scrollTo:(const NSPoint *)p animate:(BOOL)f;
@end
@interface NSView (Private)
- (NSView *)_hitTest:(NSPoint *)p dragTypes:(NSSet *)t;
@end

extern double _NSElasticDeltaForReboundDelta(double), _NSReboundDeltaForElasticDelta(double), _NSElasticDeltaForTimeDelta(double, double, double);
extern void _NSInitializeKillRing(void), _NSAppendToKillRing(NSString *), _NSPrependToKillRing(NSString *), _NSNewKillRingSequence(void),
    _NSSetKillRingToYankedState(void), _NSResetKillRingOperationFlag(void);
extern NSString *_NSYankFromKillRing(void);
extern NSString *_NSPathForSystemFramework(NSString *);

/* Where a view inside another draws when it's asked to draw in a context of one's own (WebKit's frames within a page). */
@interface Painted : NSView
@property BOOL upsideDown;
@end
@implementation Painted
- (BOOL)isFlipped { return self.upsideDown; }
- (void)drawRect:(NSRect)rect
{
    [[NSColor colorWithDeviceRed:0 green:0 blue:1 alpha:1] set];
    NSRectFill(rect);
    [[NSColor colorWithDeviceRed:1 green:0 blue:0 alpha:1] set];
    NSRectFill(NSMakeRect(self.bounds.origin.x, self.bounds.origin.y, 5, 5));
}
@end

static void
elsewhere(void)
{
    const NSRect rects[] = {{{0, 0}, {30, 20}}, {{4, 3}, {10, 6}}, {{8, 11}, {10, 6}}};
    for (int k = 0; k < 12; k++) {
        Painted *outer = [[Painted alloc] initWithFrame:NSMakeRect(3, 4, 60, 60)], *inner = [[Painted alloc] initWithFrame:NSMakeRect(20, 25, 30, 20)];
        inner.upsideDown = k & 1, outer.upsideDown = (k & 2) != 0;
        [outer addSubview:inner];
        if (k >= 8)
            [inner setBoundsOrigin:NSMakePoint(7, 9)];
        NSBitmapImageRep *rep = [[NSBitmapImageRep alloc] initWithBitmapDataPlanes:NULL pixelsWide:70 pixelsHigh:70 bitsPerSample:8 samplesPerPixel:4
                                                                          hasAlpha:YES isPlanar:NO colorSpaceName:NSDeviceRGBColorSpace bytesPerRow:0 bitsPerPixel:32];
        memset(rep.bitmapData, 0, (size_t)rep.bytesPerRow * 70);
        [inner displayRectIgnoringOpacity:rects[k / 4] inContext:[NSGraphicsContext graphicsContextWithBitmapImageRep:rep]];
        printf("in a context, flipped %d in %d, %s:", k & 1, (k >> 1) & 1, NSStringFromRect(rects[k / 4]).UTF8String);
        for (int c = 0; c < 3; c += 2) {
            int left = 70, top = 70, right = -1, bottom = -1;
            for (int y = 0; y < 70; y++)
                for (int x = 0; x < 70; x++) {
                    const unsigned char *p = rep.bitmapData + y * rep.bytesPerRow + x * 4;
                    if (p[3] > 200 && p[c] > 200)
                        left = MIN(left, x), top = MIN(top, y), right = MAX(right, x), bottom = MAX(bottom, y);
                }
            printf(" %s %d,%d to %d,%d", c ? "blue" : "red", left, top, right, bottom);
        }
        printf("\n");
    }
}

static void
scrollers(void)
{
    Class imp = NSClassFromString(@"NSScrollerImp");
    for (int style = 0; style < 2; style++)
        for (int size = 0; size < 5; size++)
            printf("width, style %d size %d: %g\n", style, size, [imp scrollerWidthForControlSize:size scrollerStyle:style]);
    for (int style = 0; style < 2; style++)
        for (int size = 0; size < 2; size++) {
            NSScrollerImp *i = [imp scrollerImpWithStyle:style controlSize:size horizontal:NO replacingScrollerImp:nil];
            printf("style %d size %d (%lu): box %g width %g side %g end %g knob end %g min %g over %g %g, alpha %g %g, progress %g %g, expanded %d enabled %d knob style %ld\n",
                   style, size, (unsigned long)i.controlSize, i.trackBoxWidth, i.trackWidth, i.trackSideInset, i.trackEndInset, i.knobEndInset,
                   i.knobMinLength, i.knobOverlapEndInset, i.trackOverlapEndInset, i.trackAlpha, i.knobAlpha, i.uiStateTransitionProgress,
                   i.expansionTransitionProgress, i.expanded, i.enabled, (long)i.knobStyle);
            i.enabled = YES;
            for (int expanded = 0; expanded <= style; expanded++) {
                i.expanded = expanded;
                for (int h = 0; h < 2; h++) {
                    i.horizontal = h;
                    i.boundsSize = h ? NSMakeSize(200, 16) : NSMakeSize(16, 200);
                    i.knobProportion = .3;
                    i.doubleValue = .5;
                    printf("  expanded %d, %s:", expanded, h ? "across" : "down");
                    for (int p = 0; p < 7; p++)
                        printf(" %s", NSStringFromRect([i rectForPart:p]).UTF8String);
                    printf("\n");
                }
            }
            printf("  knob");
            for (double v = 0; v <= 1; v += .5) {
                i.doubleValue = v;
                printf(" at %g %s", v, NSStringFromRect([i rectForPart:NSScrollerKnob]).UTF8String);
            }
            i.knobProportion = .01;
            printf(" tiny %s", NSStringFromRect([i rectForPart:NSScrollerKnob]).UTF8String);
            i.knobProportion = 1;
            printf(" full %s\n", NSStringFromRect([i rectForPart:NSScrollerKnob]).UTF8String);
        }
}

static void
momentum(NSPoint from, NSPoint velocity, NSPoint to, BOOL set)
{
    id m = [[NSClassFromString(@"_NSScrollingMomentumCalculator") alloc] initWithInitialOrigin:from velocity:velocity
                                                                                 documentFrame:NSMakeRect(0, 0, 1000, 10000)
                                                                     constrainedClippingOrigin:from clippingSize:NSMakeSize(500, 500)
                                                                                     tolerance:NSMakeSize(1, 1)];
    if (set) {
        [m setDestinationOrigin:to];
        [m calculateToReachDestination];
    }
    NSPoint d = [m destinationOrigin];
    printf("momentum %g %g: to %.2f %.2f in %.2f:", velocity.x, velocity.y, d.x, d.y, [m durationUntilStop]);
    for (double t = 0; t <= 3; t += t < .5 ? .1 : .5) {
        NSPoint p = [m positionAfterDuration:t];
        printf(" %.2f %.2f,", p.x, p.y);
    }
    printf("\n");
}

static void
yank(const char *what)
{
    printf("%s: '%s'\n", what, _NSYankFromKillRing().UTF8String);
}

@interface Responder : NSView
@end

@implementation Responder
- (BOOL)acceptsFirstResponder { return YES; }
- (BOOL)becomeFirstResponder
{
    printf("  %s becomes, after %s\n", self.identifier.UTF8String, ((NSView *)[self.window _oldFirstResponderBeforeBecoming]).identifier.UTF8String);
    return YES;
}
- (BOOL)resignFirstResponder
{
    printf("  %s resigns, for %s\n", self.identifier.UTF8String, ((NSView *)[self.window _newFirstResponderAfterResigning]).identifier.UTF8String);
    return YES;
}
- (void)keyDown:(NSEvent *)e
{
    printf("  %s hears key %x\n", self.identifier.UTF8String, [e.characters characterAtIndex:0]);
    [super keyDown:e];
}
@end

@interface Tiling : NSScrollView
@end

@implementation Tiling
- (void)tile { printf("  tile\n"); [super tile]; }
- (void)setContentView:(NSClipView *)c { printf("  set the clip view\n"); [super setContentView:c]; }
@end

int
main(void)
{
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge void *)[NSView class], &info);
        printf("%s\n", info.dli_fname);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        scrollers();
        elsewhere();

        for (double d = -100; d <= 1000; d += d < 20 ? 20 : 240)
            printf("elastic %g: %.4f back %.4f\n", d, _NSElasticDeltaForReboundDelta(d), _NSReboundDeltaForElasticDelta(d));
        static const double q[][3] = {{100, 0, 0}, {100, 0, .1}, {100, 0, .5}, {0, 1000, .05}, {0, 1000, .1}, {50, -500, .1}, {100, 200, .2}};
        for (int i = 0; i < 7; i++)
            printf("elastic after %g %g %g: %.4f\n", q[i][0], q[i][1], q[i][2], _NSElasticDeltaForTimeDelta(q[i][0], q[i][1], q[i][2]));
        momentum(NSMakePoint(0, 1000), NSMakePoint(0, 1000), NSZeroPoint, NO);
        momentum(NSMakePoint(0, 1000), NSMakePoint(0, -1000), NSZeroPoint, NO);
        momentum(NSMakePoint(0, 1000), NSMakePoint(0, -9000), NSZeroPoint, NO);
        momentum(NSMakePoint(100, 1000), NSMakePoint(300, 1000), NSZeroPoint, NO);
        momentum(NSMakePoint(0, 1000), NSMakePoint(0, 1000), NSMakePoint(0, 1500), YES);
        id filter = [NSClassFromString(@"_NSScrollingPredominantAxisFilter") new];
        static const double in[][3] = {{0, 10, 0}, {1, 10, .016}, {2, 10, .032}, {8, 10, .048}, {12, 10, .064}, {20, 2, .08}, {20, 1, .096},
                                       {20, 0, .112}, {20, 0, .128}, {20, 1, .144}, {5, 20, 1.2}, {0, 20, 1.21}, {10, 10, 3}, {10, 10, 3.016}};
        for (int i = 0; i < 14; i++) {
            NSPoint d, v;
            [filter filterInputDelta:NSMakePoint(in[i][0], in[i][1]) timestamp:100 + in[i][2] outputDelta:&d velocity:&v];
            printf("one axis of %g %g: %.3f %.3f, speed %.1f %.1f\n", in[i][0], in[i][1], d.x, d.y, v.x, v.y);
        }

        _NSInitializeKillRing();
        yank("empty");
        _NSAppendToKillRing(@"a");
        _NSAppendToKillRing(@"b");
        yank("a, b");
        _NSPrependToKillRing(@"c");
        yank("c before");
        _NSNewKillRingSequence();
        _NSAppendToKillRing(@"d");
        _NSAppendToKillRing(@"e");
        yank("anew, d, e");
        _NSSetKillRingToYankedState();
        yank("yanked");
        _NSAppendToKillRing(@"f");
        yank("f");

        for (NSString *n in @[ @"NSPopUpMenuPopupButtonBounds", @"NSPopUpMenuPopupButtonLabelOffset", @"NSPopUpMenuPopupButtonSize", @"NSPopUpMenuPopupButtonWidget" ]) {
            void **v = dlsym(RTLD_DEFAULT, n.UTF8String);
            printf("%s = %s\n", n.UTF8String, v ? [(__bridge id)*v description].UTF8String : "missing");
        }
        printf("%s, %s\n", _NSPathForSystemFramework(@"Quartz.framework").UTF8String, _NSPathForSystemFramework(@"Nope.framework").UTF8String);

        printf("a scroll view: made\n");
        Tiling *s = [[Tiling alloc] initWithFrame:NSMakeRect(0, 0, 100, 80)];
        printf("  clip view %s\n", NSStringFromRect(s.contentView.frame).UTF8String);
        s.contentView = [[NSClipView alloc] initWithFrame:NSZeroRect];
        printf("  clip view %s\n", NSStringFromRect(s.contentView.frame).UTF8String);
        NSScrollView *plain = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 100, 80)];
        plain.documentView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 100, 500)];
        for (NSNumber *y in @[ @50, @50, @5000, @-20 ]) {
            NSPoint to = NSMakePoint(0, y.doubleValue);
            BOOL moved = [plain.contentView _scrollTo:&to animate:NO];
            printf("  scrolled to %g: %d, %g\n", y.doubleValue, moved, plain.contentView.bounds.origin.y);
        }

        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 200, 100) styleMask:NSWindowStyleMaskTitled
                                                    backing:NSBackingStoreBuffered defer:NO];
        w.releasedWhenClosed = NO;
        Responder *a = [[Responder alloc] initWithFrame:NSMakeRect(0, 0, 50, 50)], *b = [[Responder alloc] initWithFrame:NSMakeRect(50, 0, 50, 50)];
        a.identifier = @"a", b.identifier = @"b";
        [w.contentView addSubview:a];
        [w.contentView addSubview:b];
        a.nextKeyView = b, b.nextKeyView = a;
        printf("first responders\n");
        [w makeFirstResponder:a];
        [w makeFirstResponder:b];
        for (int i = 0; i < 2; i++)
            @try {
                i ? [w _newFirstResponderAfterResigning] : [w _oldFirstResponderBeforeBecoming];
                printf("  known afterwards\n");
            } @catch (NSException *e) {
                printf("  afterwards %s\n", e.name.UTF8String);
            }
        [w sendEvent:[NSEvent keyEventWithType:NSEventTypeKeyDown location:NSZeroPoint modifierFlags:0 timestamp:1 windowNumber:w.windowNumber
                                       context:nil characters:@"\t" charactersIgnoringModifiers:@"\t" isARepeat:NO keyCode:48]];
        NSView *inner = [[NSView alloc] initWithFrame:NSMakeRect(10, 10, 20, 20)];
        [a addSubview:inner];
        [a registerForDraggedTypes:@[ @"finch.test" ]];
        NSPoint p = NSMakePoint(15, 15);
        printf("under a drag: %d, of another kind %d\n", [w.contentView _hitTest:&p dragTypes:[NSSet setWithObject:@"finch.test"]] == a,
               [w.contentView _hitTest:&p dragTypes:[NSSet setWithObject:@"finch.other"]] != nil);

        printf("menu types:");
        for (int i = 0; i < 4; i++) {
            NSEvent *e = [NSEvent mouseEventWithType:i == 2 ? NSEventTypeRightMouseDown : i == 3 ? NSEventTypeOtherMouseDown : NSEventTypeLeftMouseDown
                                            location:NSZeroPoint modifierFlags:i == 1 ? NSEventModifierFlagControl : 0 timestamp:1 windowNumber:0
                                             context:nil eventNumber:0 clickCount:1 pressure:1];
            printf(" %ld", (long)[NSMenu menuTypeForEvent:e]);
        }
        printf("\n");
        [w close];
    }
    return 0;
}
