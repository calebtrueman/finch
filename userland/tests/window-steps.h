/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * For tests of windows on a headless Finch window server of their own: starting it, posting
 * pointer and key events in steps, each once the one before has been dealt with, and looking
 * at the screen. (y is up, as AppKit has it.)
 */
#import <AppKit/AppKit.h>
#import <ImageIO/ImageIO.h>
#include <signal.h>
#include <spawn.h>
#include <sys/wait.h>
#include "../WindowServer/FinchWSProtocol.h"

extern char **environ;
extern bool FWSConnect(void);
extern void FWSPostEvent(const FWSEvent *e);
extern CGImageRef FWSCopyScreenImage(void);
extern FWSWindowInfo *FWSCopyWindowList(uint32_t *count);
extern bool FWSGetInputState(FWSInputState *st);

static NSString *step_folder; /* for pictures, or nil */
static NSMutableArray<dispatch_block_t> *steps;
static NSUInteger next_step;
static double event_time;
static pid_t server_pid;
static char server_socket[64];
static const double SCREEN_W = 800, SCREEN_H = 600;

/* An application on a window server that has just started (argv: the server, and a folder for pictures). */
__attribute__((unused)) static BOOL
start_window_server(int argc, char **argv)
{
    if (argc < 2)
        return NO;
    event_time = NSProcessInfo.processInfo.systemUptime - 3600;
    setvbuf(stdout, NULL, _IOLBF, 0);
    snprintf(server_socket, sizeof server_socket, "/tmp/finch-steps.%d", getpid());
    setenv(FWS_SOCKET_ENV, server_socket, 1);
    char *args[] = {argv[1], "--headless", "--size", "800x600", "--scale", "2", NULL};
    if (posix_spawn(&server_pid, argv[1], NULL, NULL, args, environ))
        return NO;
    for (int i = 0; i < 6000 && !FWSConnect(); i++)
        usleep(20000);
    step_folder = argc > 2 ? @(argv[2]) : nil;
    steps = [NSMutableArray array];
    [NSApplication sharedApplication];
    [NSApp setActivationPolicy:NSApplicationActivationPolicyRegular];
    [NSApp finishLaunching];
    return YES;
}

__attribute__((unused)) static void
stop_window_server(void)
{
    kill(server_pid, SIGTERM);
    waitpid(server_pid, NULL, 0);
    unlink(server_socket);
}

/* Once the server has answered, what it made of the event is here. */
__attribute__((unused)) static void
arrived(void)
{
    FWSInputState st;
    FWSGetInputState(&st);
}

__attribute__((unused)) static void
post(uint32_t type, double x, double y, uint64_t modifiers)
{
    FWSEvent e = {.type = type, .screen_x = x, .screen_y = SCREEN_H - y, .modifiers = modifiers, .timestamp = event_time};
    FWSPostEvent(&e);
    arrived();
}

__attribute__((unused)) static void
post_key(uint16_t code, unichar c, uint64_t modifiers)
{
    for (int up = 0; up < 2; up++) {
        FWSEvent e = {.type = up ? FWS_EVENT_KEY_UP : FWS_EVENT_KEY_DOWN, .key_code = code, .modifiers = modifiers, .timestamp = event_time,
                      .length = 1, .characters = {c}, .unmodified = {c}};
        FWSPostEvent(&e);
    }
    arrived();
}

__attribute__((unused)) static void
picture(NSString *name)
{
    if (!step_folder)
        return;
    CGImageRef im = FWSCopyScreenImage();
    NSURL *url = [NSURL fileURLWithPath:[step_folder stringByAppendingPathComponent:name]];
    CGImageDestinationRef d = CGImageDestinationCreateWithURL((__bridge CFURLRef)url, CFSTR("public.png"), 1, NULL);
    CGImageDestinationAddImage(d, im, NULL);
    CGImageDestinationFinalize(d);
    CFRelease(d);
    CGImageRelease(im);
}

/* The colour of the screen at a point, as RRGGBB. */
__attribute__((unused)) static uint32_t
colour(double x, double y)
{
    CGImageRef im = FWSCopyScreenImage();
    CFDataRef data = CGDataProviderCopyData(CGImageGetDataProvider(im));
    const uint8_t *p = CFDataGetBytePtr(data) + (size_t)((SCREEN_H - y) * 2) * CGImageGetBytesPerRow(im) + (size_t)(x * 2) * 4;
    uint32_t c = (uint32_t)p[2] << 16 | (uint32_t)p[1] << 8 | p[0];
    CFRelease(data);
    CGImageRelease(im);
    return c;
}

__attribute__((unused)) static void
step(dispatch_block_t b)
{
    [steps addObject:[b copy]];
}

/* The steps, each in a turn of its own, inside tracking loops too. */
__attribute__((unused)) static void
run_steps(void)
{
    next_step = 0;
    double pause = getenv("FINCH_TEST_TICK") ? atof(getenv("FINCH_TEST_TICK")) : 0.08;
    NSTimer *t = [NSTimer timerWithTimeInterval:pause repeats:YES block:^(NSTimer *x) {
      event_time += 0.6; /* (no double clicks, unless a step posts them) */
      if (next_step < steps.count)
          steps[next_step++]();
    }];
    [NSRunLoop.currentRunLoop addTimer:t forMode:NSRunLoopCommonModes];
    [NSRunLoop.currentRunLoop addTimer:t forMode:NSEventTrackingRunLoopMode];
    while (next_step < steps.count) {
        NSEvent *e = [NSApp nextEventMatchingMask:NSEventMaskAny untilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]
                                           inMode:NSDefaultRunLoopMode dequeue:YES];
        if (e)
            [NSApp sendEvent:e];
        [NSApp updateWindows];
    }
    [t invalidate];
    [steps removeAllObjects];
}
