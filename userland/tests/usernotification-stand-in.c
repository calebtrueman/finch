/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * libfinch-usernotification-stand-in: gives the process that links it its own port as
 * CFUserNotification's service (the lookups are interposed), so the tests never show an
 * alert to whoever is at the machine. A test must see stand_in_lookups go up for a lookup of
 * CoreFoundation's own before it makes any notification.
 */
#include <mach/mach.h>
#include <servers/bootstrap.h>
#include <stdint.h>
#include <string.h>

extern kern_return_t bootstrap_look_up2(mach_port_t, const char *, mach_port_t *, pid_t, uint64_t);

mach_port_t stand_in_service;
int stand_in_lookups, stand_in_refuses;
char stand_in_name[128];

static int
wanted(const char *name)
{
    return strstr(name, "UserNotification") != NULL;
}

static kern_return_t
answer(const char *name, mach_port_t *port)
{
    stand_in_lookups++;
    strlcpy(stand_in_name, name, sizeof stand_in_name);
    if (stand_in_refuses || !stand_in_service) return BOOTSTRAP_UNKNOWN_SERVICE;
    *port = stand_in_service;
    return mach_port_mod_refs(mach_task_self(), stand_in_service, MACH_PORT_RIGHT_SEND, 1);
}

static kern_return_t
look_up(mach_port_t bootstrap, const char *name, mach_port_t *port)
{
    return wanted(name) ? answer(name, port) : bootstrap_look_up(bootstrap, name, port);
}

static kern_return_t
look_up2(mach_port_t bootstrap, const char *name, mach_port_t *port, pid_t pid, uint64_t flags)
{
    return wanted(name) ? answer(name, port) : bootstrap_look_up2(bootstrap, name, port, pid, flags);
}

__attribute__((used, section("__DATA,__interpose"))) static const struct {
    const void *replacement, *original;
} interposed[] = { { look_up, bootstrap_look_up }, { look_up2, bootstrap_look_up2 } };
