/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * Transactions: what a process still has to finish before it may exit. An
 * os_transaction_t, xpc_transaction_begin() and every message a peer sent
 * (until it's released, and its reply until it's sent) hold one. A process that
 * asked for a clean exit (xpc_transaction_exit_clean, or SIGTERM in an XPC
 * service) goes when the last one ends, and an XPC service without any may idle
 * out (service.c).
 */

#include <os/lock.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#include "internal.h"

static os_unfair_lock tx_lock = OS_UNFAIR_LOCK_INIT;
static unsigned tx_count;
static bool tx_exit_when_clean;

XPC_INTERNAL void
_xpc_transaction_hold(void)
{
	os_unfair_lock_lock(&tx_lock);
	tx_count++;
	os_unfair_lock_unlock(&tx_lock);
}

XPC_INTERNAL void
_xpc_transaction_drop(void)
{
	bool clean, leave;

	os_unfair_lock_lock(&tx_lock);
	if (tx_count > 0) {
		tx_count--;
	}
	clean = tx_count == 0;
	leave = clean && tx_exit_when_clean;
	os_unfair_lock_unlock(&tx_lock);
	if (leave) {
		_exit(0);
	}
	if (clean) {
		_xpc_service_maybe_idle();
	}
}

XPC_INTERNAL bool
_xpc_transaction_any(void)
{
	bool any;

	os_unfair_lock_lock(&tx_lock);
	any = tx_count > 0;
	os_unfair_lock_unlock(&tx_lock);
	return any;
}

void
xpc_transaction_begin(void)
{
	_xpc_transaction_hold();
}

void
xpc_transaction_end(void)
{
	_xpc_transaction_drop();
}

void xpc_transaction_try_exit_clean(void);
void xpc_transactions_enable(void);

/* Exit as soon as there's no transaction: now, or when the last one ends. */
void
xpc_transaction_exit_clean(void)
{
	bool leave;

	os_unfair_lock_lock(&tx_lock);
	tx_exit_when_clean = true;
	leave = tx_count == 0;
	os_unfair_lock_unlock(&tx_lock);
	if (leave) {
		_exit(0);
	}
}

/* Exit if there's no transaction now; else carry on. */
void
xpc_transaction_try_exit_clean(void)
{
	if (!_xpc_transaction_any()) {
		_exit(0);
	}
}

/* Transactions are always counted. */
void
xpc_transactions_enable(void)
{
}

/* <vproc.h>, the older interface to the same count. */
typedef void *vproc_t;
typedef void *vproc_transaction_t;
vproc_transaction_t vproc_transaction_begin(vproc_t vp);
void vproc_transaction_end(vproc_t vp, vproc_transaction_t vpt);
void _vproc_transaction_try_exit(int status);

vproc_transaction_t
vproc_transaction_begin(vproc_t vp)
{
	(void)vp;
	_xpc_transaction_hold();
	return (vproc_transaction_t)vproc_transaction_begin;   /* non-NULL token */
}

void
vproc_transaction_end(vproc_t vp, vproc_transaction_t vpt)
{
	(void)vp; (void)vpt;
	_xpc_transaction_drop();
}

void
_vproc_transaction_try_exit(int status)
{
	if (!_xpc_transaction_any()) {
		_exit(status);
	}
}
