/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-tooltip-window-test: tool tips on a headless window server: when they come
 * and go (with a short NSInitialToolTipDelay), where, what they say, whose tip it is where
 * views lie in one another, and those of controls' parts, of text, links and menu items.
 * Finch-only: compare with the .expected file.
 *
 *   finch-appkit-tooltip-window-test SERVER [folder for the pictures]
 */
#import "window-steps.h"

/* The tip on the screen, or nil. */
static NSWindow *
shown(void)
{
    for (NSWindow *w in NSApp.windows)
        if (w.isVisible && [w.contentView.accessibilityRole isEqual:NSAccessibilityHelpTagRole])
            return w;
    return nil;
}

static void
say(const char *what)
{
    NSWindow *t = shown();
    NSPoint mouse = NSEvent.mouseLocation;
    if (t)
        printf("%s: \"%s\", %g right of the pointer, %g below\n", what, [t.contentView.accessibilityValue description].UTF8String,
               NSMinX(t.frame) - mouse.x, mouse.y - NSMaxY(t.frame));
    else
        printf("%s: none\n", what);
}

static void
move(NSView *v, double x, double y)
{
    step(^{
      NSPoint p = [v.window convertPointToScreen:[v convertPoint:NSMakePoint(x, y) toView:nil]];
      post(FWS_EVENT_MOUSE_MOVED, p.x, p.y, 0);
    });
}

static void
rest(void)
{
    for (int i = 0; i < 5; i++)
        step(^{});
}

static void
at(const char *what, NSView *v, double x, double y)
{
    move(v, x, y);
    rest();
    step(^{ say(what); });
}

@interface Asked : NSObject
@end
@implementation Asked
- (NSString *)view:(NSView *)v stringForToolTip:(NSToolTipTag)t point:(NSPoint)p userData:(void *)d
{
    return [NSString stringWithFormat:@"asked at %g, %g for %ld", p.x, p.y, (long)d];
}
@end

int
main(int argc, char **argv)
{
    @autoreleasepool {
        /* (longer than two steps, however long those are) */
        double tick = getenv("FINCH_TEST_TICK") ? atof(getenv("FINCH_TEST_TICK")) : 0;
        [NSUserDefaults.standardUserDefaults setVolatileDomain:@{@"NSInitialToolTipDelay" : @(MAX(250, tick * 2500))} forName:NSArgumentDomain];
        if (!start_window_server(argc, argv))
            return 1;
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, 600, 400)
                                                  styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        w.releasedWhenClosed = NO;
        [w makeKeyAndOrderFront:nil];
        NSView *c = w.contentView;

        printf("-- a view's\n");
        NSButton *button = [NSButton buttonWithTitle:@"Button" target:nil action:NULL];
        button.frame = NSMakeRect(20, 350, 100, 32);
        button.toolTip = @"Does what a button does";
        NSView *outer = [[NSView alloc] initWithFrame:NSMakeRect(200, 200, 200, 180)], *inner = [[NSView alloc] initWithFrame:NSMakeRect(50, 50, 60, 60)];
        outer.toolTip = @"Outer", inner.toolTip = @"Inner";
        [c addSubview:button], [c addSubview:outer], [outer addSubview:inner];
        move(button, 30, 16);
        step(^{ say("at once"); });
        rest();
        step(^{ say("a little later"), picture(@"2026-12-28-tooltip.png"); });
        move(button, 60, 16);
        step(^{ say("moved within it"); });
        move(outer, 10, 10);
        step(^{});
        step(^{ say("the next one, at once"); });
        at("the one in it", inner, 30, 30);
        at("out of the inner one", outer, 10, 10);
        at("nowhere", c, 10, 10);
        at("the button again", button, 30, 16);
        step(^{ NSPoint p = NSEvent.mouseLocation; post(FWS_EVENT_LEFT_DOWN, p.x, p.y, 0); post(FWS_EVENT_LEFT_UP, p.x, p.y, 0); });
        rest();
        step(^{ say("clicked"); });
        at("nowhere", c, 10, 10);
        at("the button again", button, 30, 16);
        step(^{ post_key(0, 'a', 0); });
        step(^{});
        step(^{ say("a key"); });
        at("nowhere", c, 10, 10);
        at("the button again", button, 30, 16);
        step(^{ [button removeFromSuperview]; say("the button is gone"); });
        run_steps();

        printf("-- rects\n");
        NSView *v = [[NSView alloc] initWithFrame:NSMakeRect(20, 20, 100, 100)];
        Asked *asked = [Asked new];
        [v addToolTipRect:NSMakeRect(0, 0, 50, 100) owner:asked userData:(void *)7];
        [v addToolTipRect:NSMakeRect(50, 0, 50, 100) owner:@"A string's own" userData:NULL];
        [c addSubview:v];
        at("left", v, 20, 20);
        at("right", v, 70, 20);
        run_steps();

        printf("-- parts of controls\n");
        NSSegmentedControl *s = [NSSegmentedControl segmentedControlWithLabels:@[ @"One", @"Two", @"Three" ]
                                                                  trackingMode:NSSegmentSwitchTrackingSelectOne target:nil action:NULL];
        s.frame = NSMakeRect(20, 350, 170, 24);
        [s setToolTip:@"The first" forSegment:0], [s setToolTip:@"The last" forSegment:2];
        [c addSubview:s];
        at("first segment", s, 12, 12);
        at("second", s, 85, 12);
        at("third", s, 155, 12);
        step(^{ [s setToolTip:@"The very last" forSegment:2]; });
        at("nowhere", c, 10, 10);
        at("third", s, 155, 12);
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(420, 230, 160, 100)];
        NSTableView *table = [[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, 160, 100)];
        for (NSString *n in @[ @"one", @"two" ]) {
            NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:n];
            column.width = 60;
            column.headerToolTip = [@"Column " stringByAppendingString:n];
            [table addTableColumn:column];
        }
        scroll.documentView = table;
        [c addSubview:scroll];
        at("a column's header", table.headerView, 100, 10);
        run_steps();

        printf("-- text\n");
        NSTextView *text = [[NSTextView alloc] initWithFrame:NSMakeRect(20, 130, 170, 60)];
        [text.textStorage setAttributedString:[[NSAttributedString alloc] initWithString:@"A link, a tip" attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:20]}]];
        [text.textStorage addAttribute:NSLinkAttributeName value:[NSURL URLWithString:@"https://example.com/a"] range:NSMakeRange(2, 4)];
        [text.textStorage addAttribute:NSToolTipAttributeName value:@"Of the text" range:NSMakeRange(10, 3)];
        [c addSubview:text];
        NSRect (^of)(NSRange) = ^(NSRange r) {
          return [c convertRect:[w convertRectFromScreen:[text firstRectForCharacterRange:r actualRange:NULL]] fromView:nil];
        };
        NSRect link = of(NSMakeRange(2, 4)), tip = of(NSMakeRange(10, 3));
        at("a link", c, NSMidX(link), NSMidY(link));
        at("a tip", c, NSMidX(tip), NSMidY(tip));
        at("below", text, 60, 50);
        step(^{ text.displaysLinkToolTips = NO; });
        at("links without", c, NSMidX(link), NSMidY(link));
        run_steps();

        printf("-- at the edges of the screen\n");
        step(^{ outer.toolTip = @"A tip that is long enough to be on two lines, because no line of a tip is wider than three hundred points";
                [w setFrameOrigin:NSMakePoint(480, -190)]; });
        at("right and low", outer, 60, 10);
        step(^{
          NSRect f = shown().frame;
          printf("inside %d, more than a line %d\n", NSContainsRect(NSMakeRect(0, 0, SCREEN_W, SCREEN_H), f), NSHeight(f) > 25);
          picture(@"2026-12-28-tooltip-edge.png");
        });
        run_steps();
        stop_window_server();
    }
    return 0;
}
