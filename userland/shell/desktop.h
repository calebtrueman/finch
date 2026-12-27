/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What the desktop's own processes (the Rail, the Instrument Bar) share: finding the
 * window server, being the only one of their kind on it, and ending with it.
 *
 * launchd starts them in a user's session (their .plist files), and again when the
 * window server's socket appears (WatchPaths). A session without a window server, a text
 * login say, has no desktop to draw: they exit then, and that isn't a failure.
 */
#ifndef FINCH_DESKTOP_H
#define FINCH_DESKTOP_H

#include <notify.h>
#include <stdbool.h>
#include <stdlib.h>
#include <unistd.h>
#include "../WindowServer/FinchWSProtocol.h"

/* Finch's window server client (userland/CoreGraphics) */
bool FWSConnect(void);
bool FWSClaimRole(int32_t role);
void FWSSetServerGoneHandler(void (*callback)(void));
void FWSWatchWindows(bool on);
void FWSSetInstruments(double left, double right);

/* The Dock's request for Launchpad (CoreDockSendNotification posts it): the launcher shows, or goes. */
#define FINCH_LAUNCHER_NOTIFICATION "org.finch.dock.com.apple.launchpad.toggle"

static void
desktop_gone(void)
{
    _exit(0);
}

/* False when there's no window server, or another process has this part of its desktop. */
static bool
desktop_join(int32_t role)
{
    const char *path = getenv(FWS_SOCKET_ENV) ? getenv(FWS_SOCKET_ENV) : FWS_SOCKET_DEFAULT;
    /* (its socket is there a moment before it listens) */
    for (int i = 0; !FWSConnect(); i++) {
        if (i == 50 || access(path, F_OK) != 0)
            return false;
        usleep(100000);
    }
    FWSSetServerGoneHandler(desktop_gone);
    return FWSClaimRole(role);
}

#endif
