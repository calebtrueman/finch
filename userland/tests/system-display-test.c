/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Whether a boot has a graphical session and who may use its window server
 * (userland/WindowServer/system-display.h). Pure policy: runs anywhere. */
#include "../WindowServer/system-display.h"

static void
show(const char *args)
{
    struct finch_display d;
    if (finch_display_parse(args, &d))
        printf("[%s] %s %gx%g @%g\n", args, d.tty[0] ? d.tty : "headless", d.width, d.height, d.scale);
    else
        printf("[%s] no display\n", args);
}

int
main(void)
{
    static const char *const args[] = {
        "", "-v serial=3", "finch_display", "finch_display=", "finch_display=yes",
        "finch_display=headless", "-v finch_display=headless,1440x900 debug=0x8", "finch_display=headless@2",
        "finch_display=headless,1280x800@2", "finch_display=headless@3", "finch_display=headless,@2",
        "finch_display=headless,1280x", "finch_display=headless,100x100", "finch_display=headless,1280x800x2",
        "finch_display=headless,99999x800", "finch_display=tty:/dev/cu.qemuport0",
        "finch_display=tty:/dev/cu.qemuport0,1024x768", "finch_display=tty:/dev/cu.", "finch_display=tty:/etc/passwd",
        "finch_display=tty:/dev/cu.x/../../etc/passwd", "xfinch_display=headless",
        "finch_display=headless finch_display=headless", "finch_display=headless\tx",
    };
    for (size_t i = 0; i < sizeof args / sizeof *args; i++)
        show(args[i]);
    struct finch_server_access by_hand = {0}, login = {.system = true}, session = {true, true, 501};
    uid_t users[] = {0, 501, 502, (uid_t)-1};
    for (size_t i = 0; i < 4; i++)
        printf("user %d: started by hand %d, login window %d, 501's session %d\n", (int)users[i],
               finch_server_admits(&by_hand, users[i]), finch_server_admits(&login, users[i]), finch_server_admits(&session, users[i]));
    return 0;
}
