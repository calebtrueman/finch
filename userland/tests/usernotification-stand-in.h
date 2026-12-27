/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#include <CoreFoundation/CoreFoundation.h>
#include <mach/mach.h>
#include <stdbool.h>

extern mach_port_t stand_in_service;
extern int stand_in_lookups, stand_in_refuses;
extern char stand_in_name[128];

/* Make the service's port, and check that CoreFoundation's lookups get it. */
static bool
stand_in(void)
{
    if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &stand_in_service) ||
        mach_port_insert_right(mach_task_self(), stand_in_service, stand_in_service, MACH_MSG_TYPE_MAKE_SEND))
        return false;
    CFMessagePortRef port = CFMessagePortCreateRemote(NULL, CFSTR("org.finch.test.UserNotification"));
    if (port) CFRelease(port);
    return stand_in_lookups > 0;
}
