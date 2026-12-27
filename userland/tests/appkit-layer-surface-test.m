/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Whether a surface is in use while a layer shows it. A program that draws into several
 * surfaces by turns, as Chromium does, asks that to know which it may draw into; told
 * wrongly, it draws into the one being shown, and the picture tears.
 *
 *   appkit-layer-surface-test [SERVER]
 * Without one it runs in this session. macOS says the same about what is in use, but when
 * this was written it let no replaced surface go within the test's few seconds (the reason
 * wasn't found), so it is only run with Finch's window server.
 */
#import <AppKit/AppKit.h>
#import <IOSurface/IOSurface.h>
#import <QuartzCore/QuartzCore.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static IOSurfaceRef
surface(void)
{
    return IOSurfaceCreate((CFDictionaryRef)@{(id)kIOSurfaceWidth : @16, (id)kIOSurfaceHeight : @16,
                                              (id)kIOSurfaceBytesPerElement : @4, (id)kIOSurfacePixelFormat : @((uint32_t)'BGRA')});
}

/* Lets the program run until the surface is (or isn't) in use. */
static BOOL
becomes(IOSurfaceRef s, BOOL used)
{
    for (int i = 0; i < 200 && IOSurfaceIsInUse(s) != used; i++) {
        [CATransaction flush];
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.02]];
    }
    return IOSurfaceIsInUse(s) == used;
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        pid_t server = 0;
        char sock[64] = "";
        if (argc > 1) {
            snprintf(sock, sizeof sock, "/tmp/finch-als.%d", getpid());
            setenv("FINCH_WINDOWSERVER_SOCKET", sock, 1);
            char *args[] = {argv[1], "--headless", "--size", "800x600", "--scale", "2", NULL};
            if (posix_spawn(&server, argv[1], NULL, NULL, args, environ)) {
                printf("can't start %s\n", argv[1]);
                return 1;
            }
            for (int i = 0; i < 250 && access(sock, F_OK) != 0; i++)
                usleep(20000);
        }
        [NSApplication sharedApplication];
        [NSApp setActivationPolicy:NSApplicationActivationPolicyAccessory];
        IOSurfaceRef a = surface(), b = surface();
        CALayer *layer = [CALayer layer];
        layer.frame = CGRectMake(0, 0, 16, 16);
        layer.contents = (id)a;
        [CATransaction flush];
        printf("a layer nobody sees: in use %d\n", IOSurfaceIsInUse(a));

        NSWindow *w = [[NSWindow alloc] initWithContentRect:NSMakeRect(60, 60, 100, 100)
                                                  styleMask:NSWindowStyleMaskBorderless backing:NSBackingStoreBuffered defer:NO];
        w.contentView.wantsLayer = YES;
        [w orderFrontRegardless];
        [w.contentView.layer addSublayer:layer];
        printf("in a window: used %d\n", becomes(a, YES));
        layer.contents = (id)b;
        printf("another in its place: used %d", becomes(b, YES));
        /* (macOS keeps the last few frames a little longer: each new one lets one go) */
        for (int i = 0; i < 4; i++) {
            layer.opacity = i & 1 ? 1 : .9;
            [CATransaction flush];
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.05]];
        }
        printf(", and the first free %d\n", becomes(a, NO));

        /* three by turns: the one that shows is never offered */
        IOSurfaceRef turns[3] = {surface(), surface(), surface()};
        int shown = -1, wrong = 0, none = 0;
        for (int i = 0; i < 30; i++) {
            int free = -1;
            for (int k = 0; k < 3; k++)
                if (!IOSurfaceIsInUse(turns[k]))
                    free = k;
            none += free < 0;
            wrong += free >= 0 && free == shown;
            if (free >= 0) {
                layer.contents = (id)turns[free];
                shown = free;
            }
            [CATransaction flush];
            [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:.03]];
        }
        printf("by turns: the shown one offered %d times, mostly one free %d\n", wrong, none < 15);
        layer.contents = nil;
        [w orderOut:nil];
        printf("taken away: free %d\n", becomes(turns[shown], NO));
        if (server) {
            kill(server, SIGTERM);
            waitpid(server, NULL, 0);
            unlink(sock);
        }
    }
    return 0;
}
