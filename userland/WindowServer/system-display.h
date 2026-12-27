/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The system's own window server (finch-windowserver --system, a launchd daemon): whether
 * there's a display for it, and who may use it. Kept apart from the server for the host test
 * (system-display-test) and for loginwindow, which needs the first answer too.
 *
 * The display is named by the boot-arg finch_display:
 *
 *   finch_display=headless[,WxH][@SCALE]          composited, shown nowhere (tests)
 *   finch_display=tty:/dev/cu.NAME[,WxH][@SCALE]  finch-viewer at the other end of a serial line
 *
 * Without it (or with one that's malformed, or given twice) there is no graphical session:
 * the window server and loginwindow exit at once and the console is all there is. So a VM
 * test that doesn't ask for a display boots as it did before there was one. A framebuffer
 * driver's display will be a third kind, found and not named.
 */
#ifndef FINCH_SYSTEM_DISPLAY_H
#define FINCH_SYSTEM_DISPLAY_H

#include <ctype.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/sysctl.h>
#include <sys/types.h>

struct finch_display {
    char tty[128];         /* the viewer's line, or "" when headless */
    double width, height;  /* points */
    double scale;
};

static inline bool
finch_display_parse(const char *args, struct finch_display *out)
{
    static const char key[] = "finch_display=", tty[] = "tty:/dev/cu.";
    const char *value = NULL;
    size_t length = 0;
    while (args && *args) {
        while (isspace((unsigned char)*args))
            args++;
        const char *end = args;
        while (*end && !isspace((unsigned char)*end))
            end++;
        if ((size_t)(end - args) >= sizeof key - 1 && !memcmp(args, key, sizeof key - 1)) {
            if (value)
                return false;
            value = args + sizeof key - 1;
            length = (size_t)(end - value);
        }
        args = end;
    }
    char text[256];
    if (!value || length >= sizeof text)
        return false;
    memcpy(text, value, length);
    text[length] = '\0';
    struct finch_display d = {"", 1280, 800, 1};
    char *at = strchr(text, '@'), *rest;
    if (at) {
        *at++ = '\0';
        d.scale = strtod(at, &rest);
        if (rest == at || *rest || !(d.scale == 1 || d.scale == 2))
            return false;
    }
    char *comma = strchr(text, ',');
    if (comma) {
        *comma++ = '\0';
        int used = 0;
        unsigned w = 0, h = 0;
        if (sscanf(comma, "%5ux%5u%n", &w, &h, &used) != 2 || comma[used] || w < 640 || h < 480 || w > 8192 || h > 8192)
            return false;
        d.width = w, d.height = h;
    }
    if (!strncmp(text, tty, sizeof tty - 1) && text[sizeof tty - 1] && !strchr(text + sizeof tty - 1, '/')) {
        if (strlen(text + 4) >= sizeof d.tty)
            return false;
        strcpy(d.tty, text + 4);
    } else if (strcmp(text, "headless")) {
        return false;
    }
    *out = d;
    return true;
}

static inline bool
finch_system_display(struct finch_display *out)
{
    char args[1024];
    size_t size = sizeof args - 1;
    if (sysctlbyname("kern.bootargs", args, &size, NULL, 0) != 0)
        return false;
    args[size < sizeof args ? size : sizeof args - 1] = '\0';
    return finch_display_parse(args, out);
}

/*
 * Who may connect. The system's server belongs to the login window until someone has logged
 * in, and then to root and that user only; another user's processes (at a text login, say)
 * can't draw on that person's screen or read their keys. A server started by hand, for
 * development and tests, admits whoever can reach its socket, as before.
 */
struct finch_server_access {
    bool system;    /* --system */
    bool session;   /* someone is logged in... */
    uid_t user;     /* ...this user */
};

static inline bool
finch_server_admits(const struct finch_server_access *a, uid_t uid)
{
    return !a->system || uid == 0 || (a->session && uid == a->user);
}

#endif
