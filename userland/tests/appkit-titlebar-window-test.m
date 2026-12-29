/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-titlebar-window-test: a title bar on a headless window server: its buttons
 * pressed, let go of beside them, disabled, hidden and moved by the app, with an action of
 * the app's, in a window that isn't key; and pictures of the subtitle, the document's icon,
 * accessories and the separator. Finch-only: compare with the .expected file.
 *
 *   finch-appkit-titlebar-window-test SERVER [folder for the pictures]
 */
#import "window-steps.h"

@interface Hears : NSObject <NSWindowDelegate, NSToolbarDelegate>
@end
@implementation Hears
- (BOOL)windowShouldClose:(id)w { printf("  %s should close\n", [w title].UTF8String); return NO; }
- (BOOL)windowShouldZoom:(NSWindow *)w toFrame:(NSRect)r { printf("  %s should zoom\n", w.title.UTF8String); return NO; }
- (void)windowDidMiniaturize:(NSNotification *)n { printf("  %s miniaturized\n", [n.object title].UTF8String); }
- (void)mine:(id)sender { printf("  the app's own\n"); }
- (NSArray *)toolbarAllowedItemIdentifiers:(NSToolbar *)t { return @[ NSToolbarFlexibleSpaceItemIdentifier, NSToolbarShowFontsItemIdentifier ]; }
- (NSArray *)toolbarDefaultItemIdentifiers:(NSToolbar *)t { return [self toolbarAllowedItemIdentifiers:t]; }
@end

static Hears *hears;

static NSWindow *
window(NSString *title, NSRect r, NSWindowStyleMask more)
{
    NSWindow *w = [[NSWindow alloc] initWithContentRect:r
                                              styleMask:NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                                                        NSWindowStyleMaskResizable | more
                                                backing:NSBackingStoreBuffered defer:NO];
    w.releasedWhenClosed = NO;
    w.title = title;
    w.delegate = hears;
    [w makeKeyAndOrderFront:nil];
    return w;
}

static NSPoint
on(NSWindow *w, NSWindowButton b)
{
    NSButton *x = [w standardWindowButton:b];
    return [w convertPointToScreen:[x convertPoint:NSMakePoint(NSMidX(x.bounds), NSMidY(x.bounds)) toView:nil]];
}

static void
click(const char *what, NSWindow *w, NSWindowButton b, double away)
{
    step(^{ printf("%s\n", what); NSPoint p = on(w, b); post(FWS_EVENT_LEFT_DOWN, p.x, p.y, 0); });
    step(^{ NSPoint p = on(w, b); if (away) post(FWS_EVENT_LEFT_DRAGGED, p.x, p.y - away, 0); });
    step(^{ NSPoint p = on(w, b); post(FWS_EVENT_LEFT_UP, p.x, p.y - away, 0); });
    step(^{});
}

static NSTitlebarAccessoryViewController *
accessory(NSLayoutAttribute where, NSColor *colour, CGFloat width)
{
    NSTitlebarAccessoryViewController *a = [NSTitlebarAccessoryViewController new];
    NSBox *b = [[NSBox alloc] initWithFrame:NSMakeRect(0, 0, width, 20)];
    b.boxType = NSBoxCustom, b.fillColor = colour, b.borderWidth = 0;
    a.view = b;
    a.layoutAttribute = where;
    return a;
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        if (!start_window_server(argc, argv))
            return 1;
        hears = [Hears new];
        NSWindow *w = window(@"One", NSMakeRect(50, 300, 320, 200), 0);
        click("close", w, NSWindowCloseButton, 0);
        click("zoom", w, NSWindowZoomButton, 0);
        click("let go below it", w, NSWindowCloseButton, 40);
        step(^{ [w standardWindowButton:NSWindowZoomButton].enabled = NO; });
        click("disabled", w, NSWindowZoomButton, 0);
        step(^{ NSButton *b = [w standardWindowButton:NSWindowCloseButton]; b.target = hears, b.action = @selector(mine:); });
        click("an action of the app's", w, NSWindowCloseButton, 0);
        step(^{ NSButton *b = [w standardWindowButton:NSWindowCloseButton]; [b setFrameOrigin:NSMakePoint(NSMinX(b.frame) + 200, NSMinY(b.frame))]; });
        click("moved", w, NSWindowCloseButton, 0);
        __block NSWindow *two;
        step(^{ two = window(@"Two", NSMakeRect(420, 300, 320, 200), 0); });
        step(^{ printf("key: %s\n", NSApp.keyWindow.title.UTF8String); });
        step(^{ NSPoint p = on(w, NSWindowMiniaturizeButton); printf("in the other window\n"); post(FWS_EVENT_LEFT_DOWN, p.x, p.y, 0), post(FWS_EVENT_LEFT_UP, p.x, p.y, 0); });
        step(^{});
        run_steps();

        [w close];
        w = window(@"Report", NSMakeRect(20, 380, 370, 150), 0);
        w.subtitle = @"Draft";
        w.representedURL = [NSURL fileURLWithPath:@"/etc/hosts"];
        [w addTitlebarAccessoryViewController:accessory(NSLayoutAttributeLeft, NSColor.systemOrangeColor, 30)];
        [w addTitlebarAccessoryViewController:accessory(NSLayoutAttributeRight, NSColor.systemPurpleColor, 40)];
        [w addTitlebarAccessoryViewController:accessory(NSLayoutAttributeBottom, NSColor.systemTealColor, 40)];
        two.title = @"No line", two.titlebarSeparatorStyle = NSTitlebarSeparatorStyleNone;
        [two setFrameOrigin:NSMakePoint(410, 380)];
        [two standardWindowButton:NSWindowMiniaturizeButton].hidden = YES;
        NSWindow *three = window(@"Unified", NSMakeRect(20, 60, 370, 150), 0);
        NSToolbar *bar = [[NSToolbar alloc] initWithIdentifier:@"t"];
        bar.delegate = hears;
        three.toolbar = bar, three.toolbarStyle = NSWindowToolbarStyleUnified, three.subtitle = @"Under the title";
        NSWindow *four = window(@"Over the content", NSMakeRect(410, 60, 320, 200), NSWindowStyleMaskFullSizeContentView);
        four.documentEdited = YES;
        step(^{}), step(^{ picture(@"2026-12-28-titlebars.png"); });
        /* the accessories' colours are where they are to be */
        step(^{
          for (NSTitlebarAccessoryViewController *a in w.titlebarAccessoryViewControllers) {
              NSRect r = [w convertRectToScreen:[a.view convertRect:a.view.bounds toView:nil]];
              printf("accessory %06x of %s\n", colour(NSMidX(r), NSMidY(r)), NSStringFromSize(r.size).UTF8String);
          }
        });
        run_steps();
        stop_window_server();
    }
    return 0;
}
