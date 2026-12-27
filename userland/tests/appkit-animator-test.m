/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The animators of views, windows and constraints, by what their targets answer at once, on the
 * way and at the end, and when completion handlers run. The window never shows. The same on
 * macOS and Finch. */
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>

static void
spin(double seconds)
{
    [[NSRunLoop currentRunLoop] runUntilDate:[NSDate dateWithTimeIntervalSinceNow:seconds]];
}

static void
until(BOOL (^so)(void))
{
    for (int i = 0; i < 500 && !so(); i++) spin(0.01);
}

static const char *text(NSRect r) { return NSStringFromRect(r).UTF8String; }

static void
run(BOOL layers)
{
    NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(0, 0, 200, 200) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:YES];
    NSView *v = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 10, 10)];
    w.contentView.wantsLayer = layers;
    [w.contentView addSubview:v];
    printf("layers %d\n", layers);
    __block BOOL done = NO;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) {
        c.duration = 0.6;
        v.animator.frame = NSMakeRect(100, 0, 10, 20);
        printf("in the group: %s, the animator says %s\n", text(v.frame), text(v.animator.frame));
    } completionHandler:^{ done = YES; }];
    printf("after it: %s, done %d\n", text(v.frame), done);
    until(^{ return (BOOL)(v.frame.origin.x > 0); });
    printf("on the way: %d, done %d\n", v.frame.origin.x < 100 && v.frame.size.height < 20, done);
    until(^{ return done; });
    printf("done: %s\n", text(v.frame));

    done = NO;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *c) { v.animator.alphaValue = 0.5; } completionHandler:^{ done = YES; }];
    printf("alpha: %.2f\n", v.alphaValue);
    until(^{ return done; });
    printf("then %.2f\n", v.alphaValue);

    [NSAnimationContext beginGrouping];
    NSAnimationContext.currentContext.duration = 0;
    v.animator.frame = NSMakeRect(1, 1, 1, 1);
    printf("no duration: %s\n", text(v.frame));
    [NSAnimationContext endGrouping];
    v.animator.frameOrigin = NSMakePoint(50, 50);
    until(^{ return (BOOL)(v.frame.origin.x > 1); });
    v.frame = NSMakeRect(7, 7, 7, 7);
    spin(0.4);
    printf("set directly: %s\n", text(v.frame));
    v.hidden = YES;
    v.animator.frame = NSMakeRect(3, 3, 3, 3);
    printf("hidden: %s\n", text(v.frame));
    v.hidden = NO;

    /* a view that has been in its window for a while changes at once, but for its bounds */
    v.animations = @{};
    v.animator.frame = NSMakeRect(60, 60, 30, 30);
    printf("set up: %s", text(v.frame));
    v.animator.frameOrigin = NSMakePoint(5, 5);
    printf(" %s", text(v.frame));
    v.animator.hidden = YES;
    printf(" hidden %d\n", v.hidden);
    v.hidden = NO;
    v.animator.boundsOrigin = NSMakePoint(40, 40);
    printf("its bounds: %s", text(v.bounds));
    until(^{ return (BOOL)(v.bounds.origin.x > 0); });
    printf(", on the way %d", v.bounds.origin.x < 40);
    until(^{ return (BOOL)(v.bounds.origin.x == 40); });
    printf(", then %s\n", text(v.bounds));

    NSLayoutConstraint *c = [v.widthAnchor constraintEqualToConstant:10];
    c.active = YES;
    c.animator.constant = 50;
    printf("constraint: %.1f, going to %.1f\n", c.constant, c.animator.constant);
    until(^{ return (BOOL)(c.constant > 10); });
    printf("on the way: %d\n", c.constant < 50);
    until(^{ return (BOOL)(c.constant == 50); });
    printf("then %.1f\n", c.constant);
    CAKeyframeAnimation *k = [CAKeyframeAnimation animation];
    k.values = @[ @500, @600 ];
    k.duration = 1;
    c.animations = @{@"constant" : k};
    c.animator.constant = 20;
    double began = CACurrentMediaTime();
    until(^{ return (BOOL)(CACurrentMediaTime() > began + 0.3); });
    double due = 500 + 100 * (CACurrentMediaTime() - began);
    printf("by its own animation, evenly: %d", fabs(c.constant - due) < 8);
    until(^{ return (BOOL)(c.constant == 20); });
    printf(", then %.1f\n", c.constant);

    done = NO;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        w.animator.alphaValue = 0;
        [w.animator setFrame:NSMakeRect(50, 50, 90, 90) display:NO];
    } completionHandler:^{ done = YES; }];
    printf("window: %.2f %s\n", w.alphaValue, text(w.frame));
    until(^{ return (BOOL)(w.alphaValue < 1); });
    printf("on the way: %d\n", w.alphaValue > 0 && w.frame.size.width > 90);
    until(^{ return done; });
    printf("then %.2f %s\n", w.alphaValue, text(w.frame));
    printf("an empty group: ");
    done = NO;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) { context.duration = 5; } completionHandler:^{ done = YES; }];
    printf("%d ", done);
    spin(0.1);
    printf("%d\n", done);
}

int
main(void)
{
    @autoreleasepool {
        [NSApplication sharedApplication];
        run(NO);
        run(YES);
    }
    return 0;
}
