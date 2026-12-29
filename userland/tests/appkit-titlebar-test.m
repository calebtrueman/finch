/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-titlebar-test: a window's standard buttons and what performClose: and the
 * like do with them, the subtitle and the separator's style, accessory views and what room
 * they leave the content, and contentLayoutGuide. No window is shown. Run on Apple's
 * frameworks and on Finch's, and compared. (Where the buttons are is each one's own.)
 */
#import <AppKit/AppKit.h>
#include <dlfcn.h>

static const NSWindowStyleMask ALL = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable | NSWindowStyleMaskMiniaturizable |
                                     NSWindowStyleMaskResizable;

@interface Asked : NSObject <NSWindowDelegate>
@end
@implementation Asked
- (void)mine:(id)sender { printf("  the app's own action, from a button %d\n", [sender isKindOfClass:NSButton.class]); }
- (BOOL)windowShouldClose:(id)sender
{
    printf("  should it close, asks a window %d\n", [sender isKindOfClass:NSWindow.class]);
    return NO;
}
@end

static NSWindow *
window(NSWindowStyleMask style)
{
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(-20000, -20000, 400, 300) styleMask:style
                                                backing:NSBackingStoreBuffered defer:YES];
    w.releasedWhenClosed = NO;
    w.title = @"Title";
    return w;
}

static void
buttons(const char *what, NSWindow *w)
{
    printf("%s:", what);
    for (NSWindowButton b = 0; b <= 7; b++) {
        if (b == 3)
            continue;
        NSButton *x = [w standardWindowButton:b];
        if (x)
            printf(" %lu(%s%s%s, same %d)", (unsigned long)b, x.enabled ? "enabled" : "disabled", x.hidden ? ", hidden" : "",
                   x.window == w ? "" : ", elsewhere", x == [w standardWindowButton:b]);
    }
    printf("\n");
}

static const char *
in(NSView *v)
{
    return NSStringFromRect([v convertRect:v.bounds toView:nil]).UTF8String;
}

static NSTitlebarAccessoryViewController *
accessory(NSLayoutAttribute where, CGFloat width, CGFloat height)
{
    NSTitlebarAccessoryViewController *a = [NSTitlebarAccessoryViewController new];
    a.view = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, width, height)];
    a.layoutAttribute = where;
    return a;
}

static void
room(const char *what, NSWindow *w)
{
    [w layoutIfNeeded];
    printf("%s: frame %s, content %s, layout %s", what, NSStringFromSize(w.frame.size).UTF8String,
           NSStringFromRect(w.contentView.frame).UTF8String, NSStringFromRect(w.contentLayoutRect).UTF8String);
    for (NSTitlebarAccessoryViewController *a in w.titlebarAccessoryViewControllers)
        if (!a.hidden)
            printf(", accessory %s", in(a.view));
    printf("\n");
}

int
main(void)
{
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge const void *)[NSWindow class], &info);
        printf("%s\n", info.dli_fname);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyProhibited];

        buttons("all", window(ALL));
        buttons("titled", window(NSWindowStyleMaskTitled));
        buttons("closable", window(NSWindowStyleMaskTitled | NSWindowStyleMaskClosable));
        buttons("resizable", window(NSWindowStyleMaskTitled | NSWindowStyleMaskResizable));
        buttons("borderless", window(NSWindowStyleMaskBorderless));
        buttons("full size", window(ALL | NSWindowStyleMaskFullSizeContentView));
        NSWindow *w = window(ALL);
        for (NSWindowButton b = 0; b < 3; b++) {
            NSButton *x = [w standardWindowButton:b];
            printf("%lu: target the window %d, action %s, tag %ld, two views up in the frame view %d, side by side %d\n", (unsigned long)b,
                   x.target == w, sel_getName(x.action), (long)x.tag, x.superview.superview.superview == w.contentView.superview,
                   b == 0 || NSMinX(x.frame) >= NSMaxX([w standardWindowButton:b - 1].frame));
        }
        for (NSWindowButton b = 0; b <= 4; b++) {
            if (b == 3)
                continue;
            NSButton *x = [NSWindow standardWindowButton:b forStyleMask:ALL];
            printf("made %lu: %d, target %d, action %s, in a view %d\n", (unsigned long)b, x != nil, x.target != nil,
                   x.action ? sel_getName(x.action) : "none", x.superview != nil);
        }
        w.representedURL = [NSURL fileURLWithPath:@"/tmp"], buttons("of a file", w);
        printf("its icon %s\n", NSStringFromSize([w standardWindowButton:NSWindowDocumentIconButton].frame.size).UTF8String);
        w.representedURL = nil, buttons("of none", w);

        Asked *asked = [Asked new];
        w.delegate = asked;
        NSButton *close = [w standardWindowButton:NSWindowCloseButton];
        printf("performClose:\n"), [w performClose:nil];
        printf("a click\n"), [close performClick:nil];
        close.target = asked, close.action = @selector(mine:);
        printf("with an action of the app's, performClose:\n"), [w performClose:nil];
        close.target = w, close.action = NSSelectorFromString(@"_close:");
        close.hidden = YES;
        printf("hidden, performClose:\n"), [w performClose:nil];
        w.styleMask = NSWindowStyleMaskTitled | NSWindowStyleMaskClosable, buttons("another style", w);
        printf("the same %d\n", close == [w standardWindowButton:NSWindowCloseButton]);
        w.styleMask = NSWindowStyleMaskBorderless, buttons("none", w);
        w.styleMask = ALL, buttons("all again", w);
        w = window(ALL), close = [w standardWindowButton:NSWindowCloseButton];
        NSPoint was = close.frame.origin;
        [close setFrameOrigin:NSMakePoint(was.x + 20, was.y)], [w layoutIfNeeded];
        printf("moved by %g", close.frame.origin.x - was.x);
        [w setContentSize:NSMakeSize(500, 300)], [w layoutIfNeeded];
        printf(", with another size of the window by %g\n", close.frame.origin.x - was.x);

        w = window(ALL);
        printf("subtitle '%s'", w.subtitle.UTF8String);
        w.subtitle = @"Sub";
        printf(" '%s', separator %ld", w.subtitle.UTF8String, (long)w.titlebarSeparatorStyle);
        w.titlebarSeparatorStyle = NSTitlebarSeparatorStyleLine;
        printf(" %ld\n", (long)w.titlebarSeparatorStyle);

        NSTitlebarAccessoryViewController *a = accessory(NSLayoutAttributeBottom, 80, 20);
        [w addTitlebarAccessoryViewController:a], room("at the bottom", w);
        [a.view setFrameSize:NSMakeSize(400, 50)], room("taller", w);
        [w addTitlebarAccessoryViewController:accessory(NSLayoutAttributeBottom, 80, 60)], room("two", w);
        a.hidden = YES, room("the first hidden", w);
        a.hidden = NO, room("shown", w);
        [w setContentSize:NSMakeSize(300, 200)], room("another content size", w);
        [w removeTitlebarAccessoryViewControllerAtIndex:0], room("one removed", w);
        w = window(ALL);
        [w addTitlebarAccessoryViewController:accessory(NSLayoutAttributeRight, 30, 20)];
        [w addTitlebarAccessoryViewController:accessory(NSLayoutAttributeTrailing, 40, 20)], room("at the right", w);
        [w setContentSize:NSMakeSize(500, 200)], room("wider", w);
        w = window(ALL);
        NSTitlebarAccessoryViewController *l1 = accessory(NSLayoutAttributeLeft, 50, 20), *l2 = accessory(NSLayoutAttributeLeading, 60, 20);
        [w addTitlebarAccessoryViewController:l1], [w addTitlebarAccessoryViewController:l2], [w layoutIfNeeded];
        NSRect r1 = [l1.view convertRect:l1.view.bounds toView:nil], r2 = [l2.view convertRect:l2.view.bounds toView:nil];
        printf("at the left: after the buttons %d, the second %g on, sizes %s %s\n",
               NSMinX(r1) > NSMaxX([[w standardWindowButton:NSWindowZoomButton] convertRect:NSMakeRect(0, 0, 14, 14) toView:nil]),
               NSMinX(r2) - NSMinX(r1), NSStringFromSize(r1.size).UTF8String, NSStringFromSize(r2.size).UTF8String);
        w = window(ALL | NSWindowStyleMaskFullSizeContentView);
        [w addTitlebarAccessoryViewController:accessory(NSLayoutAttributeBottom, 80, 20)], room("over the content", w);

        for (int full = 0; full < 2; full++) {
            w = window(ALL | (full ? NSWindowStyleMaskFullSizeContentView : 0));
            NSLayoutGuide *g = w.contentLayoutGuide;
            NSView *v = [NSView new];
            v.translatesAutoresizingMaskIntoConstraints = NO;
            [w.contentView addSubview:v];
            [NSLayoutConstraint activateConstraints:@[
                [v.topAnchor constraintEqualToAnchor:g.topAnchor constant:10], [v.leadingAnchor constraintEqualToAnchor:g.leadingAnchor constant:20],
                [v.widthAnchor constraintEqualToConstant:50], [v.heightAnchor constraintEqualToConstant:40]
            ]];
            [w layoutIfNeeded];
            printf("guide: the frame view's %d, the same %d, %s, a view by it %s\n", g.owningView == w.contentView.superview,
                   g == w.contentLayoutGuide, NSStringFromRect(g.frame).UTF8String, in(v));
            [w addTitlebarAccessoryViewController:accessory(NSLayoutAttributeBottom, 80, 20)];
            [w layoutIfNeeded];
            printf("  with an accessory %s, %s\n", NSStringFromRect(g.frame).UTF8String, in(v));
        }
    }
    return 0;
}
