/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-animation-window-test: Core Animation on the screen. Layers in a window on a
 * headless Finch window server move, fade and draw themselves while the run loop runs, by
 * what the server's own picture of the screen shows. Finch-only: compare with
 * appkit-animation-window-test.expected.
 *
 *   finch-appkit-animation-window-test [path to finch-windowserver]
 */
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#include "../WindowServer/FinchWSProtocol.h"
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>

extern char **environ;
bool FWSConnect(void);
CGImageRef FWSCopyScreenImage(void);

static NSWindow *window;
static double slow = 1;   /* animations take so many times longer (FINCH_TEST_TICK: the VM draws few frames) */

/* The red pixels of the window's content on the screen: how many (in points), and their middle. */
typedef struct {
    double count, x, y, level;
} Red;

static Red
red(void)
{
    CGImageRef screen = FWSCopyScreenImage();
    size_t w = CGImageGetWidth(screen), h = CGImageGetHeight(screen);
    double scale = w / 800.0;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGContextRef cg = CGBitmapContextCreate(NULL, w, h, 8, w * 4, space, kCGImageAlphaPremultipliedFirst | kCGBitmapByteOrder32Little);
    CGContextDrawImage(cg, CGRectMake(0, 0, w, h), screen);
    const uint8_t *p = CGBitmapContextGetData(cg);
    NSRect f = window.frame;
    Red r = {0};
    for (size_t y = 0; y < h; y++)
        for (size_t x = 0; x < w; x++) {
            double px = x / scale - f.origin.x, py = (h - 1 - y) / scale - f.origin.y;
            const uint8_t *c = p + (y * w + x) * 4;
            if (px < 0 || py < 0 || px >= f.size.width || py >= f.size.height || c[2] < c[1] + 12) continue;
            r.count++, r.x += px, r.y += py, r.level += (c[2] - c[1]) / 255.0;
        }
    if (r.count) r.x /= r.count, r.y /= r.count, r.level /= r.count;
    r.count /= scale * scale;
    CGContextRelease(cg);
    CGColorSpaceRelease(space);
    CGImageRelease(screen);
    return r;
}

static void
pump(double seconds)
{
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    for (NSEvent *e; (e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:until inMode:NSDefaultRunLoopMode dequeue:YES]);) [NSApp sendEvent:e];
}

/* Turns the run loop until something is so (a busy machine may take long). */
static void
until(BOOL (^so)(void))
{
    for (int i = 0; i < 400 * slow && !so(); i++) pump(0.02);
    pump(0.05);
}

/* What shows over a time: the picture every turn. */
static NSArray<NSArray<NSNumber *> *> *
watch(double seconds)
{
    NSMutableArray *all = [NSMutableArray array];
    double end = CACurrentMediaTime() + seconds;
    while (CACurrentMediaTime() < end) {
        pump(0.02);
        Red r = red();
        [all addObject:@[ @(r.count), @(r.x), @(r.y), @(r.level) ]];
    }
    return all;
}

/* Whether column i of the pictures only grows (or stays), and how many different values it has. */
static void
report(const char *name, NSArray<NSArray<NSNumber *> *> *all, int i, BOOL up)
{
    int back = 0;
    NSMutableSet *seen = [NSMutableSet set];
    double last = all.firstObject[i].doubleValue;
    for (NSArray<NSNumber *> *each in all) {
        double v = each[i].doubleValue;
        if (up ? v < last - 0.6 : v > last + 0.6) back++;
        last = v;
        [seen addObject:@(round(v * 20))];
    }
    printf("%s: goes one way %d, passes through values between %d\n", name, back == 0, seen.count > 4);
}

static CALayer *
square(CGRect frame)
{
    CALayer *l = [CALayer layer];
    [CATransaction begin];
    [CATransaction setDisableActions:YES];
    CGColorRef c = CGColorCreateSRGB(1, 0, 0, 1);
    l.backgroundColor = c;
    CGColorRelease(c);
    l.frame = frame;
    [window.contentView.layer addSublayer:l];
    [CATransaction commit];
    pump(0.1);
    return l;
}

@interface Drawn : CALayer
@property CGFloat level;
@end
static int drawings;
@implementation Drawn
@dynamic level;
+ (BOOL)needsDisplayForKey:(NSString *)key { return [key isEqualToString:@"level"] || [super needsDisplayForKey:key]; }
- (void)drawInContext:(CGContextRef)cg
{
    drawings++;
    CGContextSetRGBFillColor(cg, 1, 0, 0, 1);
    CGContextFillRect(cg, CGRectMake(0, 0, self.level, self.bounds.size.height));
}
@end

@interface RedView : NSView
@end
@implementation RedView
- (void)drawRect:(NSRect)rect
{
    [[NSColor colorWithSRGBRed:1 green:0 blue:0 alpha:1] set];
    NSRectFill(self.bounds);
}
@end

@interface BlueView : NSView
@end
@implementation BlueView
- (void)drawRect:(NSRect)rect
{
    [[NSColor colorWithSRGBRed:0 green:0 blue:1 alpha:1] set];
    NSRectFill(self.bounds);
}
@end

@interface Flipped : NSView
@end
@implementation Flipped
- (BOOL)isFlipped { return YES; }
@end

/*
 * Transitions of a view's own layer: they take what the view and its subviews draw with them. Each is held a quarter
 * of the way: a push has moved 10 of 40 points then, with the new view half faded in.
 */
static void
view_transitions(void)
{
    for (int flipped = 0; flipped < 2; flipped++)
        for (NSString *type in @[ kCATransitionPush, kCATransitionMoveIn, kCATransitionReveal, kCATransitionFade ])
            for (NSString *from in @[ kCATransitionFromLeft, kCATransitionFromTop ]) {
                NSView *above = [[(flipped ? [Flipped class] : [NSView class]) alloc] initWithFrame:NSMakeRect(0, 0, 300, 200)];
                NSView *holder = [[NSView alloc] initWithFrame:NSMakeRect(100, 80, 40, 40)];
                NSView *old = [[RedView alloc] initWithFrame:NSMakeRect(0, 0, 40, 40)], *new = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 40, 40)];
                holder.wantsLayer = YES;
                [holder addSubview:old];
                [above addSubview:holder];
                [window.contentView addSubview:above];
                pump(0.1);
                CATransition *t = [CATransition animation];
                t.type = type, t.subtype = from, t.duration = 1, t.speed = 0, t.timeOffset = 0.25;
                t.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
                holder.animations = @{@"subviews" : t};
                [holder.animator replaceSubview:old with:new];
                pump(0.1);
                Red r = red();
                printf("%s %s%s: old %.0f points at %.0f %.0f, %.2f", type.UTF8String, from.UTF8String, flipped ? " flipped" : "", r.count, r.x, r.y, r.level);
                [holder.layer removeAllAnimations];
                pump(0.1);
                printf("; then %.0f", red().count);
                /* and by the app's own, added after the change */
                [holder replaceSubview:new with:old];
                [holder.layer addAnimation:t forKey:nil];
                pump(0.1);
                r = red();
                printf("; new %.0f at %.0f %.0f, %.2f", r.count, r.x, r.y, r.level);
                [holder.layer removeAllAnimations];
                pump(0.1);
                r = red();
                printf("; then %.0f at %.0f %.0f\n", r.count, r.x, r.y);
                [above removeFromSuperview];
            }
    /* what is behind the view stays: 20 of 40 points red there, and the old view's 10 x 10 blue ones move over the edge */
    for (int after = 0; after < 2; after++) {
        NSView *behind = [[RedView alloc] initWithFrame:NSMakeRect(100, 80, 20, 40)], *holder = [[NSView alloc] initWithFrame:NSMakeRect(100, 80, 40, 40)];
        NSView *old = [[BlueView alloc] initWithFrame:NSMakeRect(5, 5, 10, 10)], *new = [[NSView alloc] initWithFrame:NSMakeRect(0, 0, 40, 40)];
        holder.wantsLayer = YES;
        [holder addSubview:old];
        [window.contentView addSubview:behind];
        [window.contentView addSubview:holder];
        pump(0.1);
        printf("over red%s: %.0f", after ? ", added after" : "", red().count);
        CATransition *t = [CATransition animation];
        t.type = kCATransitionPush, t.subtype = kCATransitionFromLeft, t.duration = 1, t.speed = 0, t.timeOffset = 0.25;
        t.timingFunction = [CAMediaTimingFunction functionWithName:kCAMediaTimingFunctionLinear];
        if (after)
            [holder replaceSubview:old with:new];
        [holder.layer addAnimation:t forKey:nil];
        if (!after)
            [holder replaceSubview:old with:new];
        pump(0.1);
        printf(", on the way %.0f", red().count);
        [holder.layer removeAllAnimations];
        pump(0.1);
        printf(", then %.0f\n", red().count);
        [behind removeFromSuperview];
        [holder removeFromSuperview];
        pump(0.1);
    }
    /* one that plays */
    NSView *holder = [[NSView alloc] initWithFrame:NSMakeRect(100, 80, 40, 40)], *red_one = [[RedView alloc] initWithFrame:NSMakeRect(0, 0, 40, 40)];
    holder.wantsLayer = YES;
    [holder addSubview:red_one];
    [window.contentView addSubview:holder];
    pump(0.1);
    CATransition *t = [CATransition animation];
    t.type = kCATransitionPush, t.subtype = kCATransitionFromRight, t.duration = 1 * slow;
    holder.animations = @{@"subviews" : t};
    [red_one.animator removeFromSuperview];
    printf("removed at once %d\n", !red_one.superview);
    NSMutableArray *shown = [NSMutableArray array];
    for (NSArray<NSNumber *> *each in watch(1.2 * slow))
        if (each[0].doubleValue > 0) [shown addObject:each];
    report("pushed out", shown, 1, NO);
    until(^{ return (BOOL)(holder.layer.animationKeys.count == 0); });
    printf("then: %.0f points, keys %lu\n", red().count, holder.layer.animationKeys.count);
    [holder removeFromSuperview];

    /* a window's content, with an animation: there once that is over, as on macOS */
    NSView *was = window.contentView, *next = [[RedView alloc] initWithFrame:was.frame];
    [window.animator setContentView:next];
    printf("content: at once %d", window.contentView == next);
    [window setContentView:was];
    t.duration = 0.5;
    window.animations = @{@"contentView" : t};
    [window.animator setContentView:next];
    printf(", with an animation %d", window.contentView == next);
    until(^{ return (BOOL)(window.contentView == next); });
    printf(", later %d\n", window.contentView == next);
}

static void
tests(void)
{
    window = [[NSWindow alloc] initWithContentRect:NSMakeRect(100, 100, 300, 200) styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
    window.backgroundColor = NSColor.whiteColor;
    window.contentView.wantsLayer = YES;
    [window orderFrontRegardless];
    until(^{ return window.isVisible; });
    pump(0.3);

    CALayer *l = square(CGRectMake(0, 90, 20, 20));
    Red r = red();
    printf("at first: %.0f points at %.0f %.0f\n", r.count, r.x, r.y);
    [CATransaction begin];
    [CATransaction setAnimationDuration:1 * slow];
    __block BOOL done = NO;
    [CATransaction setCompletionBlock:^{ done = YES; }];
    l.position = CGPointMake(290, 100);
    [CATransaction commit];
    printf("ends at once: %d\n", done);
    report("moved", watch(1.2 * slow), 1, YES);
    until(^{ return done; });
    r = red();
    printf("then: %.0f points at %.0f %.0f, completed %d, keys %lu\n", r.count, r.x, r.y, done, l.animationKeys.count);

    CABasicAnimation *a = [CABasicAnimation animationWithKeyPath:@"opacity"];
    a.toValue = @0;
    a.duration = 1 * slow;
    a.fillMode = kCAFillModeForwards;
    a.removedOnCompletion = NO;
    [l addAnimation:a forKey:@"fade"];
    report("fades", watch(1.2 * slow), 3, NO);
    until(^{ return (BOOL)(red().count == 0); });
    r = red();
    printf("stays faded: %.0f points, the model's opacity %.0f\n", r.count, l.opacity);
    [l removeAnimationForKey:@"fade"];
    pump(0.1);
    printf("back: %.0f points\n", red().count);

    /* a paused layer holds its place */
    a = [CABasicAnimation animationWithKeyPath:@"position.x"];
    a.fromValue = @10, a.toValue = @290, a.duration = 4 * slow;
    [l addAnimation:a forKey:@"go"];
    pump(0.6 * slow);
    l.timeOffset = [l convertTime:CACurrentMediaTime() fromLayer:nil];
    l.speed = 0;
    pump(0.1);
    double x = red().x;
    pump(0.3);
    printf("paused partway: %d, holds %d\n", x > 20 && x < 280, fabs(red().x - x) < 1);
    [l removeFromSuperlayer];
    pump(0.1);
    printf("gone: %.0f\n", red().count);

    CAShapeLayer *s = [CAShapeLayer layer];
    CGMutablePathRef path = CGPathCreateMutable();
    CGPathMoveToPoint(path, NULL, 0, 50);
    CGPathAddLineToPoint(path, NULL, 300, 50);
    CGColorRef c = CGColorCreateSRGB(1, 0, 0, 1);
    s.path = path, s.strokeColor = c, s.lineWidth = 10, s.fillColor = NULL, s.strokeEnd = 0.25;
    [window.contentView.layer addSublayer:s];
    pump(0.1);
    printf("a quarter stroked: %.0f points\n", red().count);
    [CATransaction setAnimationDuration:1 * slow];
    s.strokeEnd = 1;
    report("strokes", watch(1.2 * slow), 0, YES);
    until(^{ return (BOOL)(red().count > 2990); });
    printf("stroked: %.0f points\n", red().count);
    [s removeFromSuperlayer];
    CGPathRelease(path);

    Drawn *d = [Drawn layer];
    d.frame = CGRectMake(0, 0, 300, 10);
    d.level = 100;
    [d setNeedsDisplay];
    [window.contentView.layer addSublayer:d];
    pump(0.1);
    drawings = 0;
    a = [CABasicAnimation animationWithKeyPath:@"level"];
    a.fromValue = @100, a.toValue = @300, a.duration = 1 * slow, a.fillMode = kCAFillModeForwards, a.removedOnCompletion = NO;
    [d addAnimation:a forKey:@"level"];
    report("draws itself", watch(1.2 * slow), 0, YES);
    until(^{ return (BOOL)(red().count > 2990); });
    [d removeAllAnimations];
    until(^{ return (BOOL)(red().count < 1010); });
    printf("drawn again and again %d, then as it is: %.0f points\n", drawings > 4, red().count);
    [d removeFromSuperlayer];

    CGColorRef clear = CGColorCreateSRGB(1, 1, 1, 1);
    CALayer *own = window.contentView.layer;
    own.backgroundColor = c;
    pump(0.05);
    printf("a view's own layer changes at once: %.2f, keys %lu\n", red().level, own.animationKeys.count);
    done = NO;
    [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
        context.duration = 3 * slow;
        context.allowsImplicitAnimation = YES;
        own.backgroundColor = clear;
    } completionHandler:^{ done = YES; }];
    until(^{ return (BOOL)(red().level < 0.95); });
    double level = red().level;
    printf("in a group that allows it, slowly: %d, handler waits %d", level > 0.1 && level < 0.99, !done);
    until(^{ return done; });
    printf(", then runs %d, all white %d\n", done, red().count == 0);
    CGColorRelease(clear), CGColorRelease(c);

    /* a view's animator: the view is there at once, and shows the way */
    RedView *v = [[RedView alloc] initWithFrame:NSMakeRect(0, 90, 20, 20)];
    [window.contentView addSubview:v];
    pump(0.2);
    void (^group)(void (^)(void)) = ^(void (^changes)(void)) {
        done = NO;
        [NSAnimationContext runAnimationGroup:^(NSAnimationContext *context) {
            context.duration = 1 * slow;
            changes();
        } completionHandler:^{ done = YES; }];
    };
    group(^{ v.animator.frameOrigin = NSMakePoint(280, 90); });
    printf("a view: x %.0f at once, done %d\n", v.frame.origin.x, done);
    report("moves", watch(1.2 * slow), 1, YES);
    until(^{ return done; });
    printf("handler ran %d\n", done);
    r = red();
    printf("then: %.0f points at %.0f %.0f\n", r.count, r.x, r.y);
    group(^{ v.animator.frame = NSMakeRect(0, 0, 300, 200); });
    report("grows", watch(1.2 * slow), 0, YES);
    until(^{ return done; });
    printf("handler ran %d\n", done);
    printf("then: %.0f points\n", red().count);
    group(^{ v.animator.frame = NSMakeRect(100, 50, 20, 20); });
    report("shrinks", watch(1.2 * slow), 0, NO);
    until(^{ return done; });
    printf("handler ran %d\n", done);
    r = red();
    printf("then: %.0f points at %.0f %.0f\n", r.count, r.x, r.y);
    group(^{ v.animator.alphaValue = 0.2; });
    printf("alpha %.1f at once\n", v.alphaValue);
    report("fades", watch(1.2 * slow), 3, NO);
    until(^{ return done; });
    printf("handler ran %d\n", done);
    v.alphaValue = 1;
    group(^{ v.animator.hidden = YES; });
    printf("hidden %d at once\n", v.hidden);
    report("fades out", watch(1.2 * slow), 3, NO);
    until(^{ return done; });
    printf("handler ran %d\n", done);
    printf("then: %.0f points\n", red().count);
    [v removeFromSuperview];
    view_transitions();
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        if (getenv("FINCH_TEST_TICK")) slow = 4;
        const char *server = argc > 1 ? argv[1] : "/usr/libexec/finch-windowserver";
        char sock[64];
        snprintf(sock, sizeof sock, "/tmp/finch-anim.%d", getpid());
        setenv(FWS_SOCKET_ENV, sock, 1);
        pid_t pid;
        char *args[] = {(char *)server, "--headless", "--size", "800x600", "--scale", "1", NULL};
        if (posix_spawn(&pid, server, NULL, NULL, args, environ)) {
            printf("can't start %s\n", server);
            return 1;
        }
        for (int i = 0; i < 100 && !FWSConnect(); i++) usleep(20000);
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        [NSApp finishLaunching];
        tests();
        kill(pid, SIGTERM);
        waitpid(pid, NULL, 0);
        unlink(sock);
    }
    return 0;
}
