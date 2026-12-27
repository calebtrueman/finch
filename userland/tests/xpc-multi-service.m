/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * The XPC service of finch-xpc-multi-test: every .xpc bundle in FinchXPCMulti.app
 * and its frameworks runs this. It answers with what it knows of itself, and does
 * what the message's "op" says first.
 */
#import <Foundation/Foundation.h>
#include <pthread.h>
#include <signal.h>
#include <unistd.h>

#include "xpc-multi.h"

static void *held;          /* a transaction */
static int notify_fd = -1;  /* told of TERMINATION_IMMINENT */

static xpc_object_t
describe(xpc_object_t request)
{
	xpc_object_t r = xpc_dictionary_create_reply(request), boot = xpc_copy_bootstrap();
	uuid_t uuid = { 0 };
	char cwd[1024];

	xpc_dictionary_set_int64(r, "pid", getpid());
	xpc_dictionary_set_int64(r, "uid", getuid());
	struct sigaction term = { 0 };
	sigaction(SIGTERM, NULL, &term);
	xpc_dictionary_set_bool(r, "term-ignored", term.sa_handler == SIG_IGN);
	if (xpc_get_instance(uuid)) {
		xpc_dictionary_set_uuid(r, "instance", uuid);
	}
	CFStringRef mode = NULL;
	/* (the first messages can come before the main thread gets there) */
	for (int i = 0; i < (strcmp(xpc_dictionary_get_string(request, "op") ?: "", "runloop") == 0 ? 500 : 1); i++) {
		if ((mode = CFRunLoopCopyCurrentMode(CFRunLoopGetMain())) != NULL) break;
		usleep(10000);
	}
	xpc_dictionary_set_bool(r, "runloop", mode != NULL);
	if (mode != NULL) CFRelease(mode);
	xpc_dictionary_set_bool(r, "main", pthread_main_np() != 0);
	xpc_dictionary_set_string(r, "cwd", getcwd(cwd, sizeof(cwd)) ? cwd : "?");
	xpc_dictionary_set_string(r, "label", getenv("XPC_SERVICE_NAME") ?: "(none)");
	for (NSString *name in @[ @"FINCH_MULTI_TEST", @"FINCH_MULTI_PLAIN", @"DYLD_FINCH_MULTI" ]) {
		const char *value = getenv(name.UTF8String);
		if (value != NULL) xpc_dictionary_set_string(r, name.UTF8String, value);
	}
	if (boot == NULL) {
		return r;
	}
	xpc_dictionary_set_int64(r, "boot-count", (int64_t)xpc_dictionary_get_count(boot));
	const char *s = xpc_dictionary_get_string(boot, "string");
	if (s != NULL) xpc_dictionary_set_string(r, "boot-string", s);
	int fd = xpc_dictionary_dup_fd(boot, "fd");
	if (xpc_dictionary_get_value(boot, "fd") != NULL && fd >= 0) {
		xpc_dictionary_set_bool(r, "boot-fd", write(fd, "x", 1) == 1);
		close(fd);
	}
	mach_port_t port = xpc_dictionary_copy_mach_send(boot, "port");
	if (MACH_PORT_VALID(port)) {
		mach_msg_header_t m = { .msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0), .msgh_size = sizeof(m),
			.msgh_remote_port = port, .msgh_id = 77 };
		xpc_dictionary_set_bool(r, "boot-port", mach_msg(&m, MACH_SEND_MSG | MACH_SEND_TIMEOUT, sizeof(m), 0,
		    MACH_PORT_NULL, 1000, MACH_PORT_NULL) == MACH_MSG_SUCCESS);
		mach_port_deallocate(mach_task_self(), port);
	}
	xpc_release(boot);
	return r;
}

static void
handle(xpc_connection_t peer, xpc_object_t m)
{
	const char *op = xpc_dictionary_get_string(m, "op") ?: "";

	if (strcmp(op, "die") == 0) {
		kill(getpid(), SIGKILL);
		for (;;) pause();   /* another thread may be the one to take it */
	}
	if (strcmp(op, "exit") == 0) _exit(3);
	if (strcmp(op, "drop") == 0) return;
	if (strcmp(op, "hold") == 0 && held == NULL) held = os_transaction_create("org.finch.test.multi");
	if (strcmp(op, "release") == 0 && held != NULL) {
		(os_release)(held);
		held = NULL;
	}
	if (strcmp(op, "notify") == 0) notify_fd = xpc_dictionary_dup_fd(m, "fd");
	if (strcmp(op, "clean") == 0) xpc_transaction_exit_clean();
	xpc_object_t r = describe(m);
	xpc_connection_send_message(peer, r);
	xpc_release(r);
}

static void
accept_peer(xpc_connection_t peer)
{
	xpc_connection_set_event_handler(peer, ^(xpc_object_t e) {
		if (xpc_get_type(e) == XPC_TYPE_DICTIONARY) {
			handle(peer, e);
		} else if (e == XPC_ERROR_TERMINATION_IMMINENT && notify_fd >= 0) {
			write(notify_fd, "imminent", 8);
		}
	});
	xpc_connection_resume(peer);
}

int
main(void)
{
	signal(SIGPIPE, SIG_IGN);
	xpc_main(accept_peer);
}
