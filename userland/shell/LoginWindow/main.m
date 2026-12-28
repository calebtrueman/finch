/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * loginwindow (docs/design/FIELDWORK.md, "Logging in"): launchd starts it with the system, as
 * root. Without a display (userland/WindowServer/system-display.h) there's nothing for it to do and the text
 * console is where people log in; with one it shows the login window, and is each graphical login's
 * keeper until it ends (system.m).
 */
#import <Foundation/Foundation.h>
#include <sys/resource.h>
#include "../../WindowServer/system-display.h"
#include "../../WindowServer/FinchWSProtocol.h"
#import "LoginWindow.h"

bool FWSConnect(void);
bool FWSClaimRole(int32_t role);
void FWSSetServerGoneHandler(void (*callback)(void));

static void
server_gone(void)
{
    _exit(1); /* launchd starts it again, and it waits for the next one */
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        struct finch_display display;
        if (getuid() != 0) {
            fprintf(stderr, "loginwindow: launchd starts it, as root\n");
            return 1;
        }
        if (argc == 3 && !strcmp(argv[1], "--look"))
            return login_look((uid_t)strtoul(argv[2], NULL, 10));
        if (!finch_system_display(&display))
            return 0;
        /* what's typed here goes to no core file, nor to another server than the system's */
        setrlimit(RLIMIT_CORE, &(struct rlimit){0, 0});
        unsetenv(FWS_SOCKET_ENV);
        if (argc == 3 && !strcmp(argv[1], "--session"))
            return login_session((uid_t)strtoul(argv[2], NULL, 10));
        if (argc == 3 && !strcmp(argv[1], "--lock"))
            return login_lock((uid_t)strtoul(argv[2], NULL, 10));

        login_clean_up();
        for (int i = 0; !FWSConnect(); i++) {
            if (i == 300) {
                fprintf(stderr, "loginwindow: the window server isn't there\n");
                return 1;
            }
            usleep(100000);
        }
        if (!FWSClaimRole(FWS_ROLE_LOGIN_WINDOW)) {
            fprintf(stderr, "loginwindow: there's another\n");
            return 1;
        }
        FWSSetServerGoneHandler(server_gone);
        login_use_layout();
        char name[64];
        if (login_automatic_user(name, sizeof name))
            login_begin_automatic(name);
        login_window_run(&login_real_system, login_failed_before() ? "The login couldn’t be started. The system log has the reason." : NULL);
    }
    return 1;
}
