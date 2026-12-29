/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-cursor-window-test: the cursor over a window's parts on a headless
 * window server: text fields, text views and their links, dividers, column edges,
 * cursor rects over one another, a scroll view's document cursor, while a button is
 * down, in a window that isn't key; a cursor of the app's own on the screen, one hidden
 * until the pointer moves, and another app's; and which tracking areas hear the
 * pointer. Finch-only: compare with the .expected file.
 *
 *   finch-appkit-cursor-window-test SERVER [folder for the pictures]
 */
#import "window-steps.h"

static const char *
name(NSCursor *c)
{
    NSDictionary *names = @{@"arrow" : NSCursor.arrowCursor, @"I-beam" : NSCursor.IBeamCursor, @"pointing hand" : NSCursor.pointingHandCursor,
                            @"open hand" : NSCursor.openHandCursor, @"crosshair" : NSCursor.crosshairCursor,
                            @"left-right" : NSCursor.resizeLeftRightCursor, @"up-down" : NSCursor.resizeUpDownCursor,
                            @"closed hand" : NSCursor.closedHandCursor};
    for (NSString *n in names)
        if (names[n] == c)
            return n.UTF8String;
    return "its own";
}

static void
at(const char *what, NSView *v, double x, double y)
{
    step(^{
      NSPoint p = [v.window convertPointToScreen:[v convertPoint:NSMakePoint(x, y) toView:nil]];
      post(FWS_EVENT_MOUSE_MOVED, p.x, p.y, 0);
    });
    step(^{});
    step(^{ printf("%s: %s\n", what, name(NSCursor.currentCursor)); });
}

@interface Grip : NSView
@property (strong) NSCursor *cursor;
@end
@implementation Grip
- (void)resetCursorRects { [self addCursorRect:self.bounds cursor:self.cursor]; }
- (void)mouseDown:(NSEvent *)e {}
@end

@interface Hears : NSObject
@property (copy) NSString *name;
@end
@implementation Hears
- (void)mouseEntered:(NSEvent *)e { printf("  %s entered%s\n", self.name.UTF8String, e.trackingArea.owner == self ? "" : ", of no area"); }
- (void)mouseExited:(NSEvent *)e { printf("  %s exited\n", self.name.UTF8String); }
- (void)cursorUpdate:(NSEvent *)e
{
    printf("  %s cursor update, type %lu\n", self.name.UTF8String, (unsigned long)e.type);
    [NSCursor.crosshairCursor set];
}
@end

static NSWindow *
window(NSString *title, NSRect r)
{
    NSWindow *w = [[NSWindow alloc] initWithContentRect:r styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    w.title = title;
    [w makeKeyAndOrderFront:nil];
    return w;
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc > 1 && !strcmp(argv[1], "other")) {
            /* another app, in the background, that says what the cursor is */
            FWSConnect();
            [NSApplication sharedApplication];
            [NSCursor.IBeamCursor set];
            [NSCursor hide];
            arrived();
            return 0;
        }
        if (!start_window_server(argc, argv))
            return 1;
        NSWindow *w = window(@"Cursors", NSMakeRect(100, 100, 600, 400));
        NSView *c = w.contentView;

        printf("-- controls\n");
        NSTextField *field = [NSTextField textFieldWithString:@"Some text"], *label = [NSTextField labelWithString:@"A label"];
        field.frame = NSMakeRect(20, 360, 120, 22), label.frame = NSMakeRect(160, 360, 80, 17);
        NSButton *button = [NSButton buttonWithTitle:@"Button" target:nil action:NULL];
        button.frame = NSMakeRect(260, 355, 100, 32);
        [c addSubview:field], [c addSubview:label], [c addSubview:button];
        at("text field", field, 30, 10);
        at("label", label, 10, 8);
        at("text field again", field, 60, 10);
        at("button", button, 50, 16);
        step(^{ label.selectable = YES; [w invalidateCursorRectsForView:label]; });
        at("label that can be selected", label, 10, 8);
        at("the window", c, 450, 370);
        run_steps();

        printf("-- a text view\n");
        NSTextView *text = [[NSTextView alloc] initWithFrame:NSMakeRect(20, 230, 200, 100)];
        NSMutableAttributedString *s = [[NSMutableAttributedString alloc] initWithString:@"Plain words and a link."
                                                                              attributes:@{NSFontAttributeName : [NSFont systemFontOfSize:13]}];
        [s addAttribute:NSLinkAttributeName value:@"https://example.com" range:[s.string rangeOfString:@"link"]];
        [text.textStorage setAttributedString:s];
        [c addSubview:text];
        NSRect link = [c convertRect:[w convertRectFromScreen:[text firstRectForCharacterRange:[s.string rangeOfString:@"link"] actualRange:NULL]]
                            fromView:nil];
        at("words", text, 20, 8);
        at("link", c, NSMidX(link), NSMidY(link));
        at("below the text", text, 20, 80);
        step(^{ text.selectedRange = NSMakeRange(0, 11); });
        at("the selection", text, 20, 8);
        run_steps();

        printf("-- a split view and a table\n");
        NSSplitView *split = [[NSSplitView alloc] initWithFrame:NSMakeRect(240, 230, 160, 100)];
        split.vertical = YES;
        [split addSubview:[[NSView alloc] initWithFrame:NSMakeRect(0, 0, 80, 100)]];
        [split addSubview:[[NSView alloc] initWithFrame:NSMakeRect(80, 0, 80, 100)]];
        [c addSubview:split];
        [split adjustSubviews];
        [split setPosition:60 ofDividerAtIndex:0];
        at("divider", split, 61, 50);
        at("beside it", split, 90, 50);
        step(^{ [split setPosition:100 ofDividerAtIndex:0]; });
        at("where it was", split, 61, 50);
        at("where it is", split, 101, 50);
        NSScrollView *tables = [[NSScrollView alloc] initWithFrame:NSMakeRect(420, 230, 160, 100)];
        NSTableView *table = [[NSTableView alloc] initWithFrame:NSMakeRect(0, 0, 160, 100)];
        for (NSString *n in @[ @"one", @"two" ]) {
            NSTableColumn *column = [[NSTableColumn alloc] initWithIdentifier:n];
            column.width = 60;
            [table addTableColumn:column];
        }
        tables.documentView = table;
        [c addSubview:tables];
        step(^{});
        run_steps();
        NSRect header = [table.headerView headerRectOfColumn:0];
        at("a column's edge", table.headerView, NSMaxX(header), 10);
        at("its middle", table.headerView, NSMidX(header), 10);
        run_steps();

        printf("-- cursor rects\n");
        Grip *under = [[Grip alloc] initWithFrame:NSMakeRect(20, 20, 160, 160)], *over = [[Grip alloc] initWithFrame:NSMakeRect(80, 80, 60, 60)];
        under.cursor = NSCursor.openHandCursor, over.cursor = NSCursor.crosshairCursor;
        [c addSubview:under], [c addSubview:over];
        at("the one behind", under, 20, 20);
        at("the one in front", over, 30, 30);
        step(^{ over.hidden = YES; });
        at("it is hidden", under, 91, 90);
        step(^{ over.hidden = NO; });
        at("shown again", under, 90, 90);
        step(^{ [w disableCursorRects]; });
        at("disabled", under, 20, 20);
        step(^{ [w enableCursorRects]; });
        at("enabled", under, 21, 20);
        step(^{ [under setFrameOrigin:NSMakePoint(300, 20)]; });
        step(^{});
        step(^{ printf("it moved from under the pointer: %s\n", name(NSCursor.currentCursor)); });
        step(^{ [under setFrameOrigin:NSMakePoint(20, 20)]; });
        step(^{});
        step(^{ printf("and back: %s\n", name(NSCursor.currentCursor)); });
        step(^{ NSPoint p = [w convertPointToScreen:NSMakePoint(40, 40)]; post(FWS_EVENT_LEFT_DOWN, p.x, p.y, 0); });
        step(^{ NSPoint p = [w convertPointToScreen:NSMakePoint(110, 110)]; post(FWS_EVENT_LEFT_DRAGGED, p.x, p.y, 0); });
        step(^{ printf("dragged over the other: %s\n", name(NSCursor.currentCursor)); });
        step(^{ NSPoint p = [w convertPointToScreen:NSMakePoint(110, 110)]; post(FWS_EVENT_LEFT_UP, p.x, p.y, 0); });
        step(^{ printf("let go there: %s\n", name(NSCursor.currentCursor)); });
        NSScrollView *scroll = [[NSScrollView alloc] initWithFrame:NSMakeRect(200, 20, 100, 100)];
        scroll.documentView = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 300, 300)];
        scroll.documentCursor = NSCursor.closedHandCursor;
        [c addSubview:scroll];
        at("a document's cursor", scroll, 50, 50);
        run_steps();

        printf("-- on the screen\n");
        NSCursor *mine = [[NSCursor alloc] initWithImage:[NSImage imageWithSize:NSMakeSize(40, 30) flipped:NO
                                                                 drawingHandler:^BOOL(NSRect r) {
                                                                   [[NSColor colorWithSRGBRed:1 green:0 blue:0.5 alpha:1] set];
                                                                   NSRectFill(r);
                                                                   [[NSColor colorWithSRGBRed:0 green:0.5 blue:0 alpha:1] set];
                                                                   NSRectFill(NSMakeRect(0, 25, 5, 5)); /* the top left */
                                                                   return YES;
                                                                 }]
                                                 hotSpot:NSMakePoint(10, 20)];
        step(^{ over.cursor = mine; [w invalidateCursorRectsForView:over]; });
        at("over", over, 30, 30);
        step(^{
          NSPoint p = [w convertPointToScreen:NSMakePoint(110, 110)];
          printf("the image %06x, its top left %06x, past its left %s\n", colour(p.x + 20, p.y), colour(p.x - 8, p.y + 18),
                 colour(p.x - 11, p.y) == 0xff0080 ? "it still" : "no more");
          picture(@"2026-12-28-own-cursor.png");
          [NSCursor setHiddenUntilMouseMoves:YES];
        });
        step(^{ NSPoint p = [w convertPointToScreen:NSMakePoint(110, 110)]; printf("hidden until it moves: %s\n", colour(p.x + 20, p.y) == 0xff0080 ? "shown" : "hidden"); });
        step(^{ NSPoint p = [w convertPointToScreen:NSMakePoint(112, 110)]; post(FWS_EVENT_MOUSE_MOVED, p.x, p.y, 0); });
        step(^{ NSPoint p = [w convertPointToScreen:NSMakePoint(112, 110)]; printf("it moved: %06x\n", colour(p.x + 20, p.y)); });
        step(^{
          pid_t other;
          char *args[] = {argv[0], "other", NULL};
          posix_spawn(&other, argv[0], NULL, NULL, args, environ);
          waitpid(other, NULL, 0);
          NSPoint p = [w convertPointToScreen:NSMakePoint(112, 110)];
          printf("another app set and hid its own: %06x\n", colour(p.x + 20, p.y));
        });
        run_steps();

        printf("-- a window that isn't key\n");
        NSWindow *front = window(@"Front", NSMakeRect(20, 20, 60, 40));
        at("text field", field, 30, 10);
        step(^{ [w makeKeyWindow]; });
        step(^{});
        step(^{ printf("it becomes key: %s\n", name(NSCursor.currentCursor)); });
        run_steps();

        printf("-- tracking areas\n");
        NSView *areas = [[NSView alloc] initWithFrame:NSMakeRect(420, 20, 160, 160)];
        [c addSubview:areas];
        NSMutableArray *hearers = [NSMutableArray array];
        void (^add)(NSString *, NSTrackingAreaOptions) = ^(NSString *n, NSTrackingAreaOptions o) {
          Hears *h = [Hears new];
          h.name = n;
          [hearers addObject:h];
          [areas addTrackingArea:[[NSTrackingArea alloc] initWithRect:areas.bounds options:o | NSTrackingMouseEnteredAndExited
                                                                owner:h userInfo:nil]];
        };
        add(@"always", NSTrackingActiveAlways);
        add(@"in the active app", NSTrackingActiveInActiveApp);
        add(@"in the key window", NSTrackingActiveInKeyWindow | NSTrackingCursorUpdate);
        add(@"while dragging", NSTrackingActiveAlways | NSTrackingEnabledDuringMouseDrag);
        at("in", areas, 50, 50);
        at("out", c, 450, 370);
        step(^{ printf("the other window is key\n"); [front makeKeyWindow]; });
        at("in", areas, 50, 50);
        at("out", c, 450, 370);
        step(^{ [w makeKeyWindow]; printf("dragged in and out\n"); });
        step(^{ NSPoint p = [w convertPointToScreen:NSMakePoint(200, 200)]; post(FWS_EVENT_LEFT_DOWN, p.x, p.y, 0); });
        step(^{ NSPoint p = [w convertPointToScreen:NSMakePoint(470, 70)]; post(FWS_EVENT_LEFT_DRAGGED, p.x, p.y, 0); });
        step(^{ NSPoint p = [w convertPointToScreen:NSMakePoint(410, 70)]; post(FWS_EVENT_LEFT_DRAGGED, p.x, p.y, 0); });
        step(^{ NSPoint p = [w convertPointToScreen:NSMakePoint(410, 70)]; post(FWS_EVENT_LEFT_UP, p.x, p.y, 0); });
        step(^{});
        run_steps();
        stop_window_server();
    }
    return 0;
}
