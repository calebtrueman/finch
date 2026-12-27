/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* bootstrap_register: launchd's answers on the host, finch-init's in the VM (tools/vm/vm-tests.py
   compares them). */
#include <mach/mach.h>
#include <servers/bootstrap.h>
#include <spawn.h>
#include <stdio.h>
#include <sys/wait.h>
#include <unistd.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

extern char **environ;

static void look(const char *what, char *name)
{
    mach_port_t p = MACH_PORT_NULL;
    kern_return_t kr = bootstrap_look_up(bootstrap_port, name, &p);
    printf("%s: %d, %s\n", what, kr, MACH_PORT_VALID(p) ? "a port" : "none");
}

static mach_port_t new_port(void)
{
    mach_port_t p = MACH_PORT_NULL;
    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &p);
    mach_port_insert_right(mach_task_self(), p, p, MACH_MSG_TYPE_MAKE_SEND);
    return p;
}

int main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IONBF, 0);
    if (argc > 2) {
        look("child looks up its parent's", argv[1]);
        printf("child registers its parent's: %d\n", bootstrap_register(bootstrap_port, argv[1], new_port()));
        printf("child registers its own: %d\n", bootstrap_register(bootstrap_port, argv[2], new_port()));
        look("child's own", argv[2]);
        return 0;
    }
    printf("bootstrap-register-test\n");
    char name[64], other[64], fresh[64];
    snprintf(name, sizeof name, "org.finch.register.%d", getpid());
    snprintf(other, sizeof other, "%s.child", name);
    snprintf(fresh, sizeof fresh, "%s.fresh", name);
    mach_port_t first = new_port(), second = new_port(), got = MACH_PORT_NULL, in = MACH_PORT_NULL;
    look("before", name);
    printf("register: %d\n", bootstrap_register(bootstrap_port, name, first));
    look("after", name);
    printf("again: %d\n", bootstrap_register(bootstrap_port, name, first));
    printf("another port: %d\n", bootstrap_register(bootstrap_port, name, second));
    bootstrap_look_up(bootstrap_port, name, &got);
    printf("found the %s\n", got == first ? "first" : got == second ? "second" : "wrong one");
    /* (a message sent to the name reaches the port) */
    mach_msg_header_t out = {.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), .msgh_size = sizeof out, .msgh_remote_port = got,
                             .msgh_id = 42};
    struct { mach_msg_header_t header; mach_msg_trailer_t trailer; } message = {0};
    printf("send: %d\n", mach_msg_send(&out));
    kern_return_t kr = mach_msg(&message.header, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0, sizeof message, first, 1000, MACH_PORT_NULL);
    printf("receive: %d, id %d\n", kr, message.header.msgh_id);
    char *args[] = {argv[0], name, other, NULL};
    pid_t child;
    int status;
    if (posix_spawn(&child, argv[0], NULL, NULL, args, environ) == 0) waitpid(child, &status, 0);
    usleep(200000);
    look("the child gone, its own", other);
    printf("no port, name taken: %d\n", bootstrap_register(bootstrap_port, name, MACH_PORT_NULL));
    printf("check in: %d\n", bootstrap_check_in(bootstrap_port, name, &in));
    mach_port_mod_refs(mach_task_self(), first, MACH_PORT_RIGHT_RECEIVE, -1);
    usleep(200000);
    look("the port gone", name);
    printf("register then: %d\n", bootstrap_register(bootstrap_port, name, second));
    look("then", name);
    printf("check in another name: %d\n", bootstrap_check_in(bootstrap_port, fresh, &in));
    printf("register that: %d\n", bootstrap_register(bootstrap_port, fresh, second));
    return 0;
}
