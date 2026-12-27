/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-ws-input-test: no click is lost or out of order between the window
 * server and an app's run loop, however busy the app is with the server. A
 * second process posts numbered clicks; this one takes them as AppKit does
 * (FWSSetEventHandler), while its handler makes requests that wait for a reply
 * (events read meanwhile must still be delivered), another thread asks for the
 * window list all the time, and the main thread stalls now and then.
 * Finch-only: compare with ws-input-test.expected.
 *
 *   finch-ws-input-test SERVER
 */
#include <CoreFoundation/CoreFoundation.h>
#include <CoreGraphics/CoreGraphics.h>
#include <mach-o/dyld.h>
#include <pthread.h>
#include <signal.h>
#include <spawn.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#include "../WindowServer/FinchWSProtocol.h"

extern char **environ;
bool FWSConnect(void);
uint32_t FWSCreateWindow(FWSRect frame, int32_t level, uint32_t flags);
void FWSSetWindowFrame(uint32_t window, FWSRect frame);
void FWSOrderWindow(uint32_t w, int32_t mode, uint32_t relative);
void FWSPostEvent(const FWSEvent *e);
bool FWSSetEventHandler(void (*callback)(const FWSEvent *, void *), void *info);
FWSWindowInfo *FWSCopyWindowList(uint32_t *count);

enum { kClicks = 3000 };

static uint32_t window;
static int received, wrong;
static CFAbsoluteTime last;
static volatile bool finished;

/* Event n is a press if even, a release if odd; its number travels in delta_x. */
static void
event(const FWSEvent *e, void *info)
{
    (void)info;
    if (e->type != FWS_EVENT_LEFT_DOWN && e->type != FWS_EVENT_LEFT_UP)
        return;
    if ((int)e->delta_x != received || (e->type == FWS_EVENT_LEFT_UP) != (received & 1) || e->window != window)
        wrong++;
    received++;
    last = CFAbsoluteTimeGetCurrent();
    if (received % 5 == 0)
        FWSSetWindowFrame(window, (FWSRect){10 + received % 3, 10, 300 + received % 7, 200});
    if (received % 500 == 0)
        usleep(100000);
    if (received == 2 * kClicks)
        CFRunLoopStop(CFRunLoopGetMain());
}

static void *
ask(void *arg)
{
    while (!finished) {
        uint32_t n;
        free(FWSCopyWindowList(&n));
    }
    return arg;
}

static void
idle(CFRunLoopTimerRef t, void *info)
{
    (void)t, (void)info;
    if (CFAbsoluteTimeGetCurrent() - last > 15)
        CFRunLoopStop(CFRunLoopGetMain());
}

int
main(int argc, char **argv)
{
    if (argc < 2)
        return 2;
    if (!strcmp(argv[1], "post")) {
        if (!FWSConnect())
            return 1;
        for (int i = 0; i < 2 * kClicks; i++) {
            FWSEvent e = {.type = i & 1 ? FWS_EVENT_LEFT_UP : FWS_EVENT_LEFT_DOWN, .screen_x = 100, .screen_y = 100, .delta_x = i};
            FWSPostEvent(&e);
            if (i % 97 == 0)
                usleep(1000);
        }
        uint32_t n;
        free(FWSCopyWindowList(&n)); /* (answered once the server has read them all) */
        return 0;
    }
    char sock[64];
    snprintf(sock, sizeof sock, "/tmp/finch-ws-input.%d", getpid());
    setenv(FWS_SOCKET_ENV, sock, 1);
    pid_t server, poster;
    char *sargs[] = {argv[1], "--headless", "--size", "640x480", "--scale", "1", NULL};
    if (posix_spawn(&server, argv[1], NULL, NULL, sargs, environ))
        return 1;
    for (int i = 0; i < 500 && !FWSConnect(); i++)
        usleep(20000);
    window = FWSCreateWindow((FWSRect){10, 10, 300, 200}, 0, 0);
    FWSOrderWindow(window, FWS_ORDER_ABOVE, 0);
    FWSSetEventHandler(event, NULL);
    last = CFAbsoluteTimeGetCurrent();
    pthread_t asker;
    pthread_create(&asker, NULL, ask, NULL);
    char self[4096];
    uint32_t size = sizeof self;
    _NSGetExecutablePath(self, &size);
    char *pargs[] = {self, "post", NULL};
    if (posix_spawn(&poster, self, NULL, NULL, pargs, environ))
        return 1;
    CFRunLoopTimerRef t = CFRunLoopTimerCreate(NULL, CFAbsoluteTimeGetCurrent() + 1, 1, 0, 0, idle, NULL);
    CFRunLoopAddTimer(CFRunLoopGetMain(), t, kCFRunLoopCommonModes);
    CFRunLoopRun();
    finished = true;
    pthread_join(asker, NULL);
    printf("%d clicks: %d events arrived, %d out of place\n", kClicks, received, wrong);
    kill(poster, SIGTERM);
    waitpid(poster, NULL, 0);
    kill(server, SIGTERM);
    waitpid(server, NULL, 0);
    unlink(sock);
    return 0;
}
