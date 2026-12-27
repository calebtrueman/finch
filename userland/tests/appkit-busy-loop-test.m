// SPDX-License-Identifier: MIT OR Apache-2.0
/*
 * Drawing while the run loop never waits: a program whose own source is always signalled (as
 * Chromium's is) redraws from -[NSApplication run], which gets no event to return for. What
 * drawing autoreleases must go all the same, or each frame's objects stay.
 *     finch-appkit-busy-loop-test finch-windowserver   (without one: this system's, to compare)
 */
#import <AppKit/AppKit.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>

extern char **environ;
static pid_t server;
static char sock[64];

static int made, gone, most;

@interface FrameObject : NSObject
@end
@implementation FrameObject
- (void)dealloc
{
    gone++;
    [super dealloc];
}
@end

@interface Drawn : NSView
@end
@implementation Drawn
- (void)drawRect:(NSRect)r
{
    made++;
    [[[FrameObject alloc] init] autorelease];
    most = MAX(most, made - gone);
    [[NSColor colorWithRed:(made % 10) / 10.0 green:0.5 blue:0.5 alpha:1] set];
    NSRectFill(r);
}
@end

static NSView *view;
static CFRunLoopSourceRef source;
static CFAbsoluteTime began;

static void
work(void *info)
{
    [view setNeedsDisplay:YES];
    if (made >= 60 || CFAbsoluteTimeGetCurrent() - began > 90) {
        printf("frames %s\n", made >= 60 ? "60" : "too few");
        printf("objects alive at once: %s\n", most <= 5 ? "few" : [NSString stringWithFormat:@"%d", most].UTF8String);
        if (server) {
            kill(server, SIGTERM);
            waitpid(server, NULL, 0);
            unlink(sock);
        }
        exit(0);
    }
    CFRunLoopSourceSignal(source);
    CFRunLoopWakeUp(CFRunLoopGetMain());
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc > 1) {
            snprintf(sock, sizeof sock, "/tmp/finch-abl.%d", getpid());
            setenv("FINCH_WINDOWSERVER_SOCKET", sock, 1);
            char *args[] = { argv[1], "--headless", "--size", "800x600", "--scale", "2", NULL };
            if (posix_spawn(&server, argv[1], NULL, NULL, args, environ)) {
                printf("can't start %s\n", argv[1]);
                return 1;
            }
            for (int i = 0; i < 250 && access(sock, F_OK) != 0; i++)
                usleep(20000);
        }
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(60, 60, 200, 100)
                                                  styleMask:NSWindowStyleMaskTitled backing:NSBackingStoreBuffered defer:NO];
        view = [[Drawn alloc] initWithFrame:NSMakeRect(0, 0, 200, 100)];
        [w setContentView:view];
        [w orderFrontRegardless];
        CFRunLoopSourceContext context = {.perform = work};
        source = CFRunLoopSourceCreate(NULL, 0, &context);
        CFRunLoopAddSource(CFRunLoopGetMain(), source, kCFRunLoopCommonModes);
        CFRunLoopSourceSignal(source);
        began = CFAbsoluteTimeGetCurrent();
        [NSApp run];
    }
    return 0;
}
