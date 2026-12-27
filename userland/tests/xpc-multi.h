/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * libxpc calls outside the SDK's headers that finch-xpc-multi-test uses, as WebKit
 * declares them (its XPCSPI.h) or as Apple's libxpc exports them.
 */
#ifndef FINCH_XPC_MULTI_H
#define FINCH_XPC_MULTI_H

#include <stdbool.h>
#include <uuid/uuid.h>
#include <xpc/xpc.h>

void xpc_connection_set_instance(xpc_connection_t connection, uuid_t instance);
void xpc_connection_set_oneshot_instance(xpc_connection_t connection, uuid_t instance);
void xpc_connection_get_instance(xpc_connection_t connection, uuid_t instance);
void xpc_connection_set_bootstrap(xpc_connection_t connection, xpc_object_t bootstrap);
void xpc_connection_kill(xpc_connection_t connection, int signal);
char *xpc_connection_copy_invalidation_reason(xpc_connection_t connection);
xpc_object_t xpc_copy_bootstrap(void);
bool xpc_get_instance(uuid_t instance);
void xpc_transaction_exit_clean(void);
void xpc_add_bundle(const char *path, unsigned int flags);
void xpc_dictionary_set_mach_send(xpc_object_t dictionary, const char *name, mach_port_t port);
mach_port_t xpc_dictionary_copy_mach_send(xpc_object_t dictionary, const char *name);
void *os_transaction_create(const char *description);
void (os_release)(void *object);

#endif
