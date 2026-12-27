/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * XPC services: the jobs of .xpc bundles, each private to the process that asked
 * for it (services.c).
 */

#ifndef FINCH_SERVICES_H
#define FINCH_SERVICES_H

#include <mach/mach.h>
#include <stdbool.h>
#include <xpc/xpc.h>

#include "triggers.h"

#define XPC_SERVICES_PER_CLIENT  256
#define XPC_SERVICES_PER_USER    512
#define XPC_SERVICE_EXIT_SEC       5   /* from SIGTERM to SIGKILL once its client is gone */
#define XPC_SERVICE_LINGER_SEC    15   /* a service without a process is forgotten after this */

/* An op on XPC services ("xpc-service", "xpc-kill", "xpc-self", "xpc-list"): fills
 * `reply`, returns an errno value (or XPC_EBADACTION). ENOTSUP if it isn't one. */
#define XPC_EBADACTION 137
int services_control(struct job_domain *d, const char *op, xpc_object_t request, xpc_object_t reply,
    const audit_token_t *token);

/* The job's process exited; the job may be gone when this returns. */
void services_exited(struct job *j);
/* The job is being removed (job_remove): forget it here. */
void services_forget(struct job *j);

/* Policy, separate for the host tests. All paths are already resolved. */

/* Split <container>/XPCServices/<name>.xpc: false if `path` isn't laid out so.
 * `code` gets the folder the container keeps its executable in, with a slash. */
bool xpc_service_layout(const char *path, char *container, char *code, size_t size);
/* The folder of the app (else bundle) an executable belongs to, with a slash. */
bool xpc_service_own_bundle(const char *executable, char *bundle, size_t size);
/* May a client running `executable` start the service at `path`? `loaded` tells
 * whether it has code mapped from the folder it's given. */
bool xpc_service_allowed(const char *executable, const char *path, bool sandboxed, bool setuid,
    bool (^loaded)(const char *code));
/* Is `boot` small, plain data and few enough rights? Counts its descriptors. */
bool xpc_service_bootstrap_ok(xpc_object_t boot, int *nfds);
/* May a client set `key` in its service's environment? */
bool xpc_service_env_ok(const char *key, bool sandboxed);

#endif
