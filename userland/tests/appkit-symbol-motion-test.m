/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appkit-symbol-motion-test: symbol effects moving in a window on Finch's window
 * server. Counts how often an image view is drawn: many times while an effect runs, never
 * once it is over, taken off or out of sight, again when it is back; and measures what is
 * drawn halfway. Finch-only (it starts a headless server): compare with
 * appkit-symbol-motion-test.expected.
 *
 *   finch-appkit-symbol-motion-test [path to finch-windowserver]
 */
#import <AppKit/AppKit.h>
#import <QuartzCore/QuartzCore.h>
#import <Symbols/Symbols.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include "../WindowServer/FinchWSProtocol.h"

extern char **environ;
bool FWSConnect(void);

static int draws;

@interface CountingView : NSImageView
@end
@implementation CountingView
- (void)drawRect:(NSRect)dirty
{
    draws++;
    [super drawRect:dirty];
}
@end

static void
pump(double seconds)
{
    NSDate *until = [NSDate dateWithTimeIntervalSinceNow:seconds];
    while ([until timeIntervalSinceNow] > 0) {
        NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:until inMode:NSDefaultRunLoopMode dequeue:YES];
        if (e)
            [NSApp sendEvent:e];
    }
}

/* Whether the view is drawn over and over in a stretch of time. */
static void
watch(const char *what, double seconds)
{
    draws = 0;
    pump(seconds);
    printf("%s: %s\n", what, draws >= 5 ? "moving" : draws ? "a frame or so" : "still");
}

/* Width and strength of what the view draws now. */
static void
measure(NSView *v, double *width, double *alpha)
{
    NSBitmapImageRep *r = [v bitmapImageRepForCachingDisplayInRect:v.bounds];
    [v cacheDisplayInRect:v.bounds toBitmapImageRep:r];
    NSInteger x0 = NSIntegerMax, x1 = -1;
    *alpha = 0;
    for (NSInteger y = 0; y < r.pixelsHigh; y++)
        for (NSInteger x = 0; x < r.pixelsWide; x++) {
            double a = [r colorAtX:x y:y].alphaComponent;
            *alpha = MAX(*alpha, a);
            if (a > 0.05)
                x0 = MIN(x0, x), x1 = MAX(x1, x);
        }
    *width = x1 < 0 ? 0 : x1 - x0 + 1;
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        const char *server = argc > 1 ? argv[1] : "/usr/libexec/finch-windowserver";
        char sock[64];
        snprintf(sock, sizeof sock, "/tmp/finch-asm.%d", getpid());
        setenv(FWS_SOCKET_ENV, sock, 1);
        pid_t pid;
        char *args[] = {(char *)server, "--headless", "--size", "400x300", NULL};
        if (posix_spawn(&pid, server, NULL, NULL, args, environ)) {
            printf("can't start %s\n", server);
            return 1;
        }
        for (int i = 0; i < 100 && !FWSConnect(); i++)
            usleep(20000);

        [NSApplication sharedApplication];
        NSApp.activationPolicy = NSApplicationActivationPolicyAccessory;
        [NSApp finishLaunching];
        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(20, 20, 200, 200) styleMask:NSWindowStyleMaskTitled
                                                    backing:NSBackingStoreBuffered defer:NO];
        NSImageSymbolConfiguration *big = [NSImageSymbolConfiguration configurationWithPointSize:60 weight:NSFontWeightRegular];
        NSImage *square = [[NSImage imageWithSystemSymbolName:@"square.fill" accessibilityDescription:nil] imageWithSymbolConfiguration:big];
        NSImage *heart = [[NSImage imageWithSystemSymbolName:@"heart.fill" accessibilityDescription:nil] imageWithSymbolConfiguration:big];
        CountingView *v = [[CountingView alloc] initWithFrame:NSMakeRect(20, 20, 160, 160)];
        v.image = square;
        [w.contentView addSubview:v];
        [w orderFront:nil];
        pump(0.3);
        watch("before", 0.3);

        [v addSymbolEffect:[NSSymbolBounceEffect effect]];
        watch("bounce", 0.5);
        pump(0.4);
        watch("after it", 0.3);

        [v addSymbolEffect:[NSSymbolBounceEffect effect] options:[NSSymbolEffectOptions options] animated:NO];
        pump(0.1);
        watch("not animated", 0.3);

        [v addSymbolEffect:[NSSymbolPulseEffect effect] options:[NSSymbolEffectOptions optionsWithRepeating]];
        watch("pulse for ever", 0.5);
        v.hidden = YES;
        pump(0.1);
        watch("hidden", 0.3);
        v.hidden = NO;
        watch("shown", 0.5);
        [w orderOut:nil];
        pump(0.1);
        watch("window out", 0.3);
        [w orderFront:nil];
        watch("window back", 0.5);
        [v removeSymbolEffectOfType:[NSSymbolPulseEffect effect]];
        pump(0.1);
        watch("taken off", 0.3);

        double plain, solid, width, alpha;
        measure(v, &plain, &solid);
        [v addSymbolEffect:[NSSymbolPulseEffect effect]];
        pump(1);
        measure(v, &width, &alpha);
        printf("pulse at its faintest: %s, %s\n", width == plain ? "its size" : "another size",
               alpha > 0.2 * solid && alpha < 0.45 * solid ? "faint" : "solid");
        [v removeAllSymbolEffects];
        [v setSymbolImage:heart withContentTransition:[NSSymbolReplaceContentTransition transition]];
        watch("replace", 0.4);
        pump(0.3);
        watch("after it", 0.3);

        __weak NSImageView *gone;
        @autoreleasepool {
            CountingView *turning = [[CountingView alloc] initWithFrame:v.frame];
            turning.image = heart;
            [w.contentView addSubview:turning];
            [turning addSymbolEffect:[NSSymbolRotateEffect effect] options:[NSSymbolEffectOptions optionsWithRepeating]];
            pump(0.1);
            [turning removeFromSuperview];
            gone = turning;
        }
        pump(0.2);
        printf("let go while turning: %s\n", gone ? "kept" : "gone");
        kill(pid, SIGTERM);
        waitpid(pid, NULL, 0);
        unlink(sock);
    }
    return 0;
}
