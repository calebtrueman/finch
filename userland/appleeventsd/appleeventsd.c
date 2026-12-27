/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-appleeventsd: where processes find each other's Apple event ports (macOS's
 * appleeventsd, whose protocol is private; Finch's CoreServices/AE is the only client).
 * The events don't come through here: a sender gets a send right to the receiver's port.
 *
 * A process that handles events checks in and gets its port's receive right. Launch Services
 * asks for a port for an app it has made but not started, and sends it what to open; the
 * events wait there until the app checks in.
 *
 * Who may have a right: a process of the same user, or root; and a sandboxed process only for
 * apps its entitlements name (com.apple.security.scripting-targets, or
 * com.apple.security.temporary-exception.apple-events), which are known by the identifier
 * in their code signature. The caller is who the kernel says it is, in the message's audit
 * token. This runs as root: only root may ask the kernel whether another process is sandboxed.
 *
 *   finch-appleeventsd [--service NAME]    (NAME: the host tests', not launchd's)
 */
#include <bsm/libbsm.h>
#include <dispatch/dispatch.h>
#include <errno.h>
#include <libproc.h>
#include <mach/mach.h>
#include <pthread.h>
#include <sandbox.h>
#include <servers/bootstrap.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <strings.h>
#include <sys/types.h>
#include <unistd.h>
#include <xpc/xpc.h>

#include "appleeventsd.h"

/* OSStatus (MacErrors.h, AppleEvents.h) */
enum { noErr = 0, paramErr = -50, memFullErr = -108, procNotFound = -600, errAEEventNotPermitted = -1743, errAEPrivilegeError = -10004 };

/* libxpc's and libsystem_sandbox's private calls */
int xpc_pipe_receive(mach_port_t port, xpc_object_t *message);
int xpc_pipe_routine_reply(xpc_object_t reply);
void xpc_dictionary_get_audit_token(xpc_object_t dictionary, audit_token_t *token);
void xpc_dictionary_set_mach_send(xpc_object_t dictionary, const char *key, mach_port_t port);
void xpc_dictionary_set_mach_recv(xpc_object_t dictionary, const char *key, mach_port_t port);
xpc_object_t xpc_copy_entitlement_for_token(const char *key, audit_token_t *token);
int sandbox_check_by_audit_token(audit_token_t token, const char *operation, int type, ...);
#define CS_OPS_IDENTITY 11 /* (xnu's sys/codesign.h) */
int csops(pid_t pid, unsigned int ops, void *address, size_t size);

struct process {
    struct process *next;
    pid_t pid;
    uid_t euid;
    char *bundle;       /* what it says its bundle identifier is, or NULL */
    mach_port_t port;   /* a send right; and until it checks in the receive right */
    bool held;          /* it hasn't checked in */
    dispatch_source_t exit;
};

static struct process *processes;
static pthread_mutex_t lock = PTHREAD_MUTEX_INITIALIZER;

static struct process *
find(pid_t pid)
{
    struct process *p = processes;
    while (p && p->pid != pid)
        p = p->next;
    return p;
}

/* Forgets a process: events that waited for it go, and their senders hear of it. */
static void
drop(struct process *p)
{
    for (struct process **q = &processes; *q; q = &(*q)->next)
        if (*q == p) {
            *q = p->next;
            break;
        }
    if (p->held)
        mach_port_mod_refs(mach_task_self(), p->port, MACH_PORT_RIGHT_RECEIVE, -1);
    mach_port_deallocate(mach_task_self(), p->port);
    dispatch_source_cancel(p->exit);
    dispatch_release(p->exit);
    free(p->bundle);
    free(p);
}

/* A new port for a process, both of whose rights are here. */
static struct process *
add(pid_t pid, uid_t euid)
{
    struct process *p = calloc(1, sizeof *p);
    mach_port_limits_t limits = {MACH_PORT_QLIMIT_LARGE};
    if (!p || mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &p->port)) {
        free(p);
        return NULL;
    }
    mach_port_insert_right(mach_task_self(), p->port, p->port, MACH_MSG_TYPE_MAKE_SEND);
    mach_port_set_attributes(mach_task_self(), p->port, MACH_PORT_LIMITS_INFO, (mach_port_info_t)&limits, MACH_PORT_LIMITS_INFO_COUNT);
    p->pid = pid;
    p->euid = euid;
    p->held = true;
    p->next = processes;
    processes = p;
    dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)pid, DISPATCH_PROC_EXIT,
                                                 dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0));
    p->exit = s;
    dispatch_retain(s);
    dispatch_source_set_event_handler(s, ^{
        pthread_mutex_lock(&lock);
        struct process *gone = find(pid);
        if (gone && gone->exit == s)
            drop(gone);
        pthread_mutex_unlock(&lock);
    });
    dispatch_source_set_cancel_handler(s, ^{ dispatch_release(s); });
    dispatch_resume(s);
    return p;
}

static bool
euid_of(pid_t pid, uid_t *euid)
{
    struct proc_bsdinfo info;
    if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &info, sizeof info) != sizeof info)
        return false;
    *euid = info.pbi_uid;
    return true;
}

static bool
names(xpc_object_t list, const char *identifier)
{
    if (!list)
        return false;
    if (xpc_get_type(list) == XPC_TYPE_STRING)
        return !strcasecmp(xpc_string_get_string_ptr(list), identifier);
    if (xpc_get_type(list) == XPC_TYPE_DICTIONARY)
        return xpc_dictionary_get_value(list, identifier) != NULL;
    if (xpc_get_type(list) != XPC_TYPE_ARRAY)
        return false;
    for (size_t i = 0; i < xpc_array_get_count(list); i++) {
        const char *s = xpc_array_get_string(list, i);
        if (s && !strcasecmp(s, identifier))
            return true;
    }
    return false;
}

/* The identifier in a process's code signature. */
static bool
signing_identifier(pid_t pid, char *out, size_t size)
{
    struct {
        uint32_t type, length; /* a blob's header, big-endian */
        char text[1024];
    } blob = {0};
    if (csops(pid, CS_OPS_IDENTITY, &blob, sizeof blob - 1))
        return false;
    return strlcpy(out, blob.text, size) < size && *out;
}

static int
may_send(audit_token_t *sender, const struct process *to)
{
    uid_t euid = audit_token_to_euid(*sender);
    if (audit_token_to_pid(*sender) == to->pid)
        return noErr;
    if (euid != 0 && euid != to->euid)
        return errAEPrivilegeError;
    /* (an error isn't a no: it's taken for a sandbox) */
    if (!sandbox_check_by_audit_token(*sender, NULL, 0))
        return noErr;
    static const char *const entitlements[] = {
        "com.apple.security.scripting-targets", "com.apple.security.temporary-exception.apple-events",
    };
    char identifier[1024];
    if (!signing_identifier(to->pid, identifier, sizeof identifier))
        return errAEEventNotPermitted;
    for (size_t i = 0; i < sizeof entitlements / sizeof *entitlements; i++) {
        xpc_object_t list = xpc_copy_entitlement_for_token(entitlements[i], sender);
        bool named = names(list, identifier);
        if (list)
            xpc_release(list);
        if (named)
            return noErr;
    }
    return errAEEventNotPermitted;
}

/* --- requests --- */

static int
check_in(audit_token_t *token, xpc_object_t request, struct process **out, bool *launched)
{
    pid_t pid = audit_token_to_pid(*token);
    const char *bundle = xpc_dictionary_get_string(request, AED_BUNDLE);
    struct process *p = find(pid);
    *launched = p && p->held;
    /* a sandboxed process can't pass for another app, and be sent its events */
    char identifier[1024];
    if (bundle && sandbox_check_by_audit_token(*token, NULL, 0) &&
        (!signing_identifier(pid, identifier, sizeof identifier) || strcasecmp(identifier, bundle)))
        bundle = NULL;
    if (p && !p->held) {
        drop(p); /* it's another program now (exec), and its port is gone */
        p = NULL;
    }
    if (!p && !(p = add(pid, audit_token_to_euid(*token))))
        return memFullErr;
    p->euid = audit_token_to_euid(*token);
    free(p->bundle);
    p->bundle = bundle ? strdup(bundle) : NULL;
    *out = p;
    return noErr;
}

static int
launch(audit_token_t *token, pid_t pid)
{
    uid_t euid = audit_token_to_euid(*token), its;
    if (pid <= 0 || !euid_of(pid, &its))
        return procNotFound;
    if (euid != 0 && euid != its)
        return errAEPrivilegeError;
    if (sandbox_check_by_audit_token(*token, NULL, 0) && audit_token_to_pid(*token) != pid)
        return errAEEventNotPermitted;
    if (find(pid))
        return paramErr;
    return add(pid, its) ? noErr : memFullErr;
}

static int
look_up(audit_token_t *token, xpc_object_t request, xpc_object_t reply)
{
    pid_t pid = (pid_t)xpc_dictionary_get_int64(request, AED_PID);
    const char *bundle = xpc_dictionary_get_string(request, AED_BUNDLE);
    struct process *p = pid ? find(pid) : NULL;
    if (!pid && bundle)
        for (p = processes; p; p = p->next)
            if (p->bundle && !strcasecmp(p->bundle, bundle) &&
                (p->euid == audit_token_to_euid(*token) || !audit_token_to_euid(*token)))
                break;
    if (!p)
        return procNotFound;
    int e = may_send(token, p);
    if (!e)
        xpc_dictionary_set_mach_send(reply, AED_PORT, p->port);
    return e;
}

static void
answer(xpc_object_t request)
{
    xpc_object_t reply = xpc_dictionary_create_reply(request);
    const char *op = xpc_dictionary_get_string(request, AED_OP);
    audit_token_t token;
    struct process *in = NULL;
    bool launched = false;
    int e = paramErr;
    if (!reply)
        return;
    xpc_dictionary_get_audit_token(request, &token);
    pthread_mutex_lock(&lock);
    if (!op)
        ;
    else if (!strcmp(op, AED_CHECK_IN))
        e = check_in(&token, request, &in, &launched);
    else if (!strcmp(op, AED_LAUNCH))
        e = launch(&token, (pid_t)xpc_dictionary_get_int64(request, AED_PID));
    else if (!strcmp(op, AED_LOOK_UP))
        e = look_up(&token, request, reply);
    else if (!strcmp(op, AED_PING))
        e = noErr;
    if (in) {
        xpc_dictionary_set_bool(reply, AED_LAUNCHED, launched);
        xpc_dictionary_set_mach_recv(reply, AED_PORT, in->port); /* takes the right over */
        in->held = false;
    }
    xpc_dictionary_set_int64(reply, AED_ERROR, e);
    /* (if the caller died, the receive right goes with the reply, and the entry when its exit is heard of) */
    xpc_pipe_routine_reply(reply);
    pthread_mutex_unlock(&lock);
    xpc_release(reply);
}

int
main(int argc, char **argv)
{
    const char *test = argc == 3 && !strcmp(argv[1], "--service") ? argv[2] : NULL;
    mach_port_t port = MACH_PORT_NULL;
    kern_return_t kr;
    if (test) {
        mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port);
        mach_port_insert_right(mach_task_self(), port, port, MACH_MSG_TYPE_MAKE_SEND);
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
        kr = bootstrap_register(bootstrap_port, (char *)test, port);
#pragma clang diagnostic pop
    } else {
        kr = bootstrap_check_in(bootstrap_port, APPLEEVENTSD_SERVICE, &port);
    }
    if (kr) {
        fprintf(stderr, "finch-appleeventsd: can't get the service's port: %s\n", bootstrap_strerror(kr));
        return 1;
    }
    for (;;) {
        xpc_object_t request = NULL;
        int e = xpc_pipe_receive(port, &request);
        if (e || !request) {
            if (e == EPIPE)
                return 1;
            continue;
        }
        if (xpc_get_type(request) == XPC_TYPE_DICTIONARY)
            answer(request);
        xpc_release(request);
    }
}
