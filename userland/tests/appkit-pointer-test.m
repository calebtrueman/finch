/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-pointer-test: when views are asked for their tracking areas and
 * cursor rects, and which areas AppKit makes itself. The window is beyond every
 * screen, clear, and never key. Run on Apple's frameworks and on Finch's, and
 * compared.
 */
#import <AppKit/AppKit.h>
#include <dlfcn.h>
#include <objc/runtime.h>

static NSMutableString *heard;

@interface Rects : NSView
@property (copy) NSString *name;
@end
@implementation Rects
- (void)updateTrackingAreas
{
    [heard appendFormat:@" %@.areas", self.name];
    [super updateTrackingAreas];
}
- (void)resetCursorRects
{
    [heard appendFormat:@" %@.reset", self.name];
    [self addCursorRect:self.bounds cursor:NSCursor.crosshairCursor];
}
- (void)discardCursorRects
{
    [heard appendFormat:@" %@.discard", self.name];
    [super discardCursorRects];
}
@end

static Rects *
view(NSString *name, NSRect r)
{
    Rects *v = [[Rects alloc] initWithFrame:r];
    v.name = name;
    return v;
}

/* What was heard at once, and what with the run loop's next turns. */
static void
say(const char *what)
{
    [heard appendString:@" |"];
    for (int i = 0; i < 4; i++) {
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.03]];
        [NSApp updateWindows];
    }
    printf("%s:%s\n", what, heard.UTF8String);
    heard = [NSMutableString new];
}

static void
areas(const char *what, NSView *v)
{
    printf("%s: %lu areas\n", what, (unsigned long)v.trackingAreas.count);
    for (NSTrackingArea *a in v.trackingAreas)
        printf("  %s options %#lx owner %s\n", a.options & NSTrackingInVisibleRect ? "visible" : NSStringFromRect(a.rect).UTF8String,
               (unsigned long)a.options, a.owner == v ? "itself" : "another");
}

/* A view's tips, by their tracking areas. */
static void
tips(const char *what, NSView *v)
{
    NSMutableArray *all = [NSMutableArray array];
    for (NSTrackingArea *a in v.trackingAreas)
        if (a.owner != v)
            [all addObject:[NSString stringWithFormat:@"%@ %#lx %s", NSStringFromRect(a.rect), (unsigned long)a.options, object_getClassName(a.owner)]];
    [all sortUsingSelector:@selector(compare:)];
    printf("%s: %s\n", what, [all componentsJoinedByString:@", "].UTF8String);
}

static void
tool_tips(NSWindow *w)
{
    NSView *v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 50, 50)];
    v.toolTip = @"", tips("an empty tip", v);
    NSTrackingArea *was = v.trackingAreas.firstObject;
    v.toolTip = @"b", tips("another", v);
    printf("the same area %d\n", was == v.trackingAreas.firstObject);
    NSToolTipTag tag = [v addToolTipRect:NSMakeRect(1, 1, 5, 5) owner:v userData:NULL];
    printf("tag %d\n", tag != 0);
    [v addToolTipRect:NSMakeRect(40, 40, 50, 50) owner:@"text" userData:NULL], tips("two rects", v);
    [v removeToolTip:tag], tips("one removed", v);
    [v removeAllToolTips], tips("all removed", v);
    printf("its own is %s\n", v.toolTip.UTF8String);
    v.toolTip = @"c", v.toolTip = nil, tips("set to nil", v);
    v.toolTip = @"d";
    [w.contentView addSubview:v];
    [w orderBack:nil], say("shown");
    [v setFrameSize:NSMakeSize(70, 60)], say("resized"), tips("resized", v);
    NSSegmentedControl *s = [NSSegmentedControl segmentedControlWithLabels:@[ @"a", @"b", @"c" ] trackingMode:NSSegmentSwitchTrackingSelectOne
                                                                    target:nil action:NULL];
    [s setToolTip:@"one" forSegment:0], [s setToolTip:@"three" forSegment:2];
    printf("segments' %s %s\n", [s toolTipForSegment:0].UTF8String, [s toolTipForSegment:1].UTF8String);
    NSTextView *text = [NSTextView new];
    printf("links' tips %d", text.displaysLinkToolTips);
    text.displaysLinkToolTips = NO;
    printf(" %d\n", text.displaysLinkToolTips);
    printf("inactive %d", w.allowsToolTipsWhenApplicationIsInactive);
    w.allowsToolTipsWhenApplicationIsInactive = YES;
    printf(" %d\n", w.allowsToolTipsWhenApplicationIsInactive);
    [w orderOut:nil];
}

int
main(void)
{
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge const void *)[NSView class], &info);
        printf("%s\n", info.dli_fname);
        heard = [NSMutableString new];
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];
        Rects *a = view(@"a", NSMakeRect(0, 0, 200, 200)), *b = view(@"b", NSMakeRect(20, 20, 100, 100));
        [a addSubview:b];
        [a addTrackingArea:[[NSTrackingArea alloc] initWithRect:a.bounds
                                                        options:NSTrackingMouseEnteredAndExited | NSTrackingActiveAlways
                                                          owner:a userInfo:nil]];
        say("made");
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, 300, 300)
                                                  styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        w.releasedWhenClosed = NO;
        w.ignoresMouseEvents = YES;
        w.alphaValue = 0;
        [w.contentView addSubview:a];
        [w orderBack:nil];
        say("added and ordered");
        printf("key %d, visible %d\n", w.isKeyWindow, w.isVisible);
        [b setFrameOrigin:NSMakePoint(30, 30)], say("moved");
        [b setFrameSize:NSMakeSize(120, 100)], say("another size");
        [a setFrameOrigin:NSMakePoint(10, 10)], say("the outer view moved");
        [a setBoundsOrigin:NSMakePoint(5, 5)], say("scrolled");
        b.hidden = YES, say("hidden");
        b.hidden = NO, say("shown");
        [w invalidateCursorRectsForView:b], say("invalidated");
        [w resetCursorRects], say("the window's are reset");
        [w disableCursorRects];
        printf("enabled %d\n", w.areCursorRectsEnabled);
        [w enableCursorRects], say("enabled again");
        [a removeFromSuperview], say("removed");

        NSTextView *text = [[NSTextView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];
        [w.contentView addSubview:text], say("text view");
        areas("text view", text);
        NSTextField *field = [NSTextField textFieldWithString:@"x"];
        field.frame = NSMakeRect(0, 0, 80, 22);
        [w.contentView addSubview:field], say("text field");
        areas("text field", field);
        Rects *d = view(@"d", NSMakeRect(0, 0, 50, 50));
        NSTrackingRectTag tag = [d addTrackingRect:NSMakeRect(1, 1, 2, 2) owner:d userData:NULL assumeInside:NO];
        areas("tracking rect", d);
        [d removeTrackingRect:tag];
        areas("without it", d);

        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(0, 0, 100, 100)];
        Rects *e = view(@"e", NSMakeRect(0, 0, 300, 300));
        scroll.documentView = e;
        [text removeFromSuperview], [field removeFromSuperview];
        [w.contentView addSubview:scroll], say("in a scroll view");
        [e scrollPoint:NSMakePoint(50, 50)], say("scrolled");
        printf("document cursor: none %d", scroll.documentCursor == nil);
        scroll.documentCursor = NSCursor.openHandCursor;
        printf(", set %d %d\n", scroll.documentCursor == NSCursor.openHandCursor, scroll.contentView.documentCursor == NSCursor.openHandCursor);
        [w orderOut:nil];

        NSCursor *c = [[NSCursor alloc] initWithImage:[NSImage imageWithSize:NSMakeSize(8, 8) flipped:NO
                                                              drawingHandler:^BOOL(NSRect r) { return YES; }]
                                              hotSpot:NSMakePoint(3, 4)];
        printf("a cursor's hot spot %s\n", NSStringFromPoint(c.hotSpot).UTF8String);
        tool_tips(w);
    }
    return 0;
}
