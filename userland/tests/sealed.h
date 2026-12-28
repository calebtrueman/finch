// SPDX-License-Identifier: MIT OR Apache-2.0
// For tests that could reach a store, an account or a purchase service on the Mac that builds
// Finch: gives up the network and nearly every service for this process, then proves it. Whoever
// gets false must not call Apple's framework at all.
#ifndef FINCH_TESTS_SEALED_H
#define FINCH_TESTS_SEALED_H
#include <errno.h>
#include <mach/mach.h>
#include <netinet/in.h>
#include <sandbox.h>
#include <servers/bootstrap.h>
#include <stdbool.h>
#include <stdio.h>
#include <sys/socket.h>
#include <unistd.h>

static bool finch_refuses_service(const char *name) {
	mach_port_t port = MACH_PORT_NULL;
	kern_return_t r = bootstrap_look_up(bootstrap_port, name, &port);
	if (r == KERN_SUCCESS)
		mach_port_deallocate(mach_task_self(), port);
	return r == BOOTSTRAP_NOT_PRIVILEGED;
}

static bool finch_seal_and_prove(void) {
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
	char *why = NULL;
	if (sandbox_init("(version 1)(allow default)(deny network*)(deny mach-lookup)"
	    "(allow mach-lookup (global-name \"com.apple.logd\") (global-name \"com.apple.system.logger\")"
	    " (global-name \"com.apple.cfprefsd.agent\") (global-name \"com.apple.cfprefsd.daemon\"))"
	    "(deny file-write* (subpath \"/Users\"))", 0, &why) != 0) {
		fprintf(stderr, "not sealed: %s\n", why ? why : "?");
		return false;
	}
#pragma clang diagnostic pop
	/* (nothing listens on the discard port; a sealed process isn't even let try) */
	struct sockaddr_in to = {.sin_len = sizeof(to), .sin_family = AF_INET, .sin_port = htons(9), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
	int fd = socket(AF_INET, SOCK_STREAM, 0);
	bool network = fd < 0 ? errno == EPERM : connect(fd, (struct sockaddr *)&to, sizeof(to)) != 0 && errno == EPERM;
	if (fd >= 0)
		close(fd);
	/* the store, Game Center, accounts, sign-in, Apple's media services, URL loading, web panels */
	static const char *const services[] = {"com.apple.storekitagent", "com.apple.storeaccountd", "com.apple.appstoreagent", "com.apple.gamed",
	    "com.apple.accountsd.accountmanager", "com.apple.ak.anisette.xpc", "com.apple.akd", "com.apple.nsurlsessiond", "com.apple.lsd.open"};
	bool all = network;
	for (size_t i = 0; i < sizeof(services) / sizeof(*services); i++) {
		if (!finch_refuses_service(services[i])) {
			fprintf(stderr, "not sealed: %s isn't refused\n", services[i]);
			all = false;
		}
	}
	if (!network)
		fprintf(stderr, "not sealed: the network isn't refused\n");
	return all;
}
#endif
