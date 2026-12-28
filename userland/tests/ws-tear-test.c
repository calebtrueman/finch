/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * No picture of the screen has parts of two frames of a window. One process draws whole
 * frames of one colour as fast as it can, as an animation does, while this one looks at the
 * screen, where the window must have one colour. Finch-only.
 *
 *   finch-ws-tear-test [path to finch-windowserver]
 */
#include <CoreGraphics/CoreGraphics.h>
#include <fcntl.h>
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

/* Finch CoreGraphics' client API */
bool FWSConnect(void);
uint32_t FWSCreateWindow(FWSRect frame, int32_t level, uint32_t flags);
void FWSOrderWindow(uint32_t w, int32_t mode, uint32_t relative);
void FWSFlushWindow(uint32_t w, FWSRect r);
CGImageRef FWSCopyScreenImage(void);
void *FWSWindowBuffer(uint32_t window, uint32_t *pw, uint32_t *ph, uint32_t *bpr);

/* Frames of one colour after another, some flushed whole and some as what changed. */
static int
draw(void)
{
    if (!FWSConnect())
        return 1;
    uint32_t w = FWSCreateWindow((FWSRect){0, 0, 800, 600}, 0, FWS_WINDOW_OPAQUE), pw, ph, bpr;
    FWSOrderWindow(w, FWS_ORDER_ABOVE, 0);
    pid_t parent = getppid();
    for (uint32_t n = 0; getppid() == parent; n++) {
        uint8_t *p = FWSWindowBuffer(w, &pw, &ph, &bpr);
        if (!p)
            return 1;
        uint32_t v = 1 + n % 250, pattern = 0xff000000 | v << 16 | v << 8 | v;
        for (uint32_t y = 0; y < ph; y++)
            memset_pattern4(p + (size_t)y * bpr, &pattern, (size_t)pw * 4);
        FWSFlushWindow(w, n & 1 ? (FWSRect){0, 0, 800, 600} : (FWSRect){0, 0, 0, 0});
        usleep(1000);
    }
    return 0;
}

int
main(int argc, char **argv)
{
    if (argc > 1 && !strcmp(argv[1], "--draw"))
        return draw();
    const char *server_path = argc > 1 ? argv[1] : "/usr/libexec/finch-windowserver";
    char sock[64];
    snprintf(sock, sizeof sock, "/tmp/finch-wst.%d", getpid());
    setenv("FINCH_WINDOWSERVER_SOCKET", sock, 1);
    char *args[] = {(char *)server_path, "--headless", "--size", "800x600", "--scale", "2", NULL};
    pid_t server, child;
    posix_spawn_file_actions_t quiet;
    posix_spawn_file_actions_init(&quiet);
    posix_spawn_file_actions_addopen(&quiet, STDOUT_FILENO, "/dev/null", O_WRONLY, 0);
    if (posix_spawn(&server, server_path, &quiet, NULL, args, environ)) {
        printf("can't start %s\n", server_path);
        return 1;
    }
    for (int i = 0; i < 250 && access(sock, F_OK) != 0; i++)
        usleep(20000);
    char *again[] = {argv[0], "--draw", NULL};
    if (posix_spawn(&child, argv[0], NULL, NULL, again, environ) || !FWSConnect()) {
        printf("can't start drawing\n");
        kill(server, SIGTERM);
        return 1;
    }
    int looked = 0, mixed = 0, frames = 0, last = -1;
    for (int i = 0; i < 2000 && looked < 300; i++) {
        CGImageRef screen = FWSCopyScreenImage();
        CFDataRef d = screen ? CGDataProviderCopyData(CGImageGetDataProvider(screen)) : NULL;
        if (d) {
            const uint8_t *p = CFDataGetBytePtr(d);
            size_t bpr = CGImageGetBytesPerRow(screen), h = CGImageGetHeight(screen);
            int first = p[10 * bpr + 1200 * 4], differ = 0;
            /* (before the window shows, the desktop's colour isn't a grey) */
            if (p[10 * bpr + 1200 * 4 + 2] == first) {
                for (size_t y = 10; y < h - 10; y++)
                    differ |= p[y * bpr + 1200 * 4] != first;
                looked++;
                mixed += differ;
                frames += first != last;
                last = first;
            }
            CFRelease(d);
        }
        CGImageRelease(screen);
        usleep(3000);
    }
    printf("looked %d times, at many frames %d\n", looked, frames > 50);
    printf("parts of two frames: %d\n", mixed);
    kill(child, SIGTERM);
    waitpid(child, NULL, 0);
    kill(server, SIGTERM);
    waitpid(server, NULL, 0);
    unlink(sock);
    return 0;
}
