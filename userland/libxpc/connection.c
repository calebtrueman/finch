/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * XPC connections (step X3b): clients, listeners and peers over Mach, using
 * the protocol Apple's libxpc speaks (docs/design/XPC-protocol.md):
 *
 *   client --'w00t' [S: MOVE_RECEIVE, C: MAKE_SEND]--> service/listener port
 *   client --msg 0x10000000 (+ send-once reply right)--> S   (server's end)
 *   server --msg 0x10000000--> C                             (client's end)
 *   server --reply 0x20000000--> send-once reply right
 *
 * Each connection has a serial queue (targeting the caller's queue) on which
 * every event handler call happens, and a dispatch source on its receive
 * port. Death detection uses Mach notifications: a client watches S with a
 * dead-name notification; a peer watches S with a no-senders notification.
 *
 * A client of an XPC service (a .xpc bundle, by name) gets its port from
 * service.c when it's resumed, and sends the handshake with its first message:
 * that's what starts the service.
 */

#include <Block.h>
#include <servers/bootstrap.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <unistd.h>
#include <bsm/audit.h>
#include <dispatch/dispatch.h>
#include <os/lock.h>
#include <errno.h>
#include <stdlib.h>
#include <string.h>

#include "internal.h"

enum xpc_conn_kind { XPC_CONN_CLIENT, XPC_CONN_LISTENER, XPC_CONN_PEER };

struct xpc_connection_s {
	XPC_OBJECT_HEADER;
	os_unfair_lock lock;
	enum xpc_conn_kind kind;
	char *name;                     /* service name, or NULL */
	bool from_endpoint;             /* client of an endpoint: only service_port leads to it */
	bool stillborn;                 /* made from an endpoint whose listener was gone */
	bool service;                   /* client of an XPC service (service.c) */
	bool has_instance;              /* ... of the instance `instance` */
	bool oneshot;                   /* ... which ends with its first process */
	bool spent;                     /* ... and has been connected to */
	bool counted;                   /* peer: one of the XPC service's clients */
	bool connected;                 /* client: handshake sent */
	bool canceled;
	bool activated;                 /* resumed at least once */
	int suspend_count;              /* starts at 1 (created suspended) */
	uuid_t instance;
	xpc_object_t bootstrap;         /* service: xpc_connection_set_bootstrap() */
	char *reason;                   /* why it was invalidated */
	struct xpc_connection_s *next_peer;   /* live_peers, while `source` exists */

	mach_port_t service_port;       /* client: send right to the listener */
	mach_port_t send_port;          /* client: S (send); peer: C (send) */
	mach_port_t recv_port;          /* client: C; peer: S; listener: listen port */

	dispatch_queue_t queue;         /* serial; events run here */
	dispatch_queue_t target;        /* user target queue (retained) */
	dispatch_source_t source;       /* MACH_RECV on recv_port */
	xpc_handler_t handler;          /* copied block */

	void *context;
	xpc_finalizer_t finalizer;
	audit_token_t audit;            /* sender of the last message received */
	uint64_t listener_id;           /* listener: its number; peer: its listener's */
};

extern const struct _xpc_type_s _xpc_type_connection;

static void _xpc_connection_deliver(struct xpc_connection_s *c, xpc_object_t event);
static void _xpc_connection_start_source(struct xpc_connection_s *c);
static void _xpc_connection_teardown(struct xpc_connection_s *c);
static void _xpc_connection_activate(struct xpc_connection_s *c);
static void _xpc_listener_cancel_peers(struct xpc_connection_s *listener);
static void _xpc_connection_invalidate(struct xpc_connection_s *c, const char *fmt, ...) __printflike(2, 3);

/* Every peer with a source, which holds a reference to it as long as it's here. */
static os_unfair_lock peers_lock = OS_UNFAIR_LOCK_INIT;
static struct xpc_connection_s *live_peers;
static _Atomic uint64_t last_listener_id;

#pragma mark - Lifecycle

static struct xpc_connection_s *
_xpc_connection_alloc(enum xpc_conn_kind kind, const char *name, dispatch_queue_t target)
{
	struct xpc_connection_s *c = _xpc_object_alloc(XPC_TYPE_CONNECTION, sizeof(*c));

	memset((char *)c + sizeof(struct xpc_object_s), 0, sizeof(*c) - sizeof(struct xpc_object_s));
	c->lock = OS_UNFAIR_LOCK_INIT;
	c->kind = kind;
	c->name = name ? strdup(name) : NULL;
	c->suspend_count = 1;
	if (kind == XPC_CONN_LISTENER) {
		c->listener_id = ++last_listener_id;
	}
	c->target = target ? target : dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0);
	dispatch_retain(c->target);
	/* Not dispatch_queue_create_with_target: that fixes the target, and
	 * xpc_connection_set_target_queue must be able to change it. */
	c->queue = dispatch_queue_create(name ? name : "org.finch.xpc.connection", DISPATCH_QUEUE_SERIAL);
	dispatch_set_target_queue(c->queue, c->target);
	/* Connections are created suspended: no events until xpc_connection_resume. */
	dispatch_suspend(c->queue);
	c->send_port = c->recv_port = c->service_port = MACH_PORT_NULL;
	return c;
}

XPC_INTERNAL void
_xpc_connection_dispose(xpc_object_t obj)
{
	struct xpc_connection_s *c = obj;

	if (c->finalizer) {
		c->finalizer(c->context);
	}
	_xpc_connection_teardown(c);
	if (c->counted) {   /* released without having been canceled */
		_xpc_service_peer_went();
	}
	if (c->bootstrap) {
		xpc_release(c->bootstrap);
	}
	free(c->reason);
	if (c->handler) {
		Block_release(c->handler);
	}
	/* dispatch objects must not be released while suspended. */
	while (c->suspend_count-- > 0) {
		dispatch_resume(c->queue);
	}
	dispatch_release(c->queue);
	dispatch_release(c->target);
	free(c->name);
}

/* Release ports (receive side via the source's cancel handler). */
static void
_xpc_connection_teardown(struct xpc_connection_s *c)
{
	if (c->source) {
		dispatch_source_cancel(c->source);
		dispatch_release(c->source);
		c->source = NULL;
	} else if (MACH_PORT_VALID(c->recv_port)) {
		mach_port_mod_refs(mach_task_self(), c->recv_port, MACH_PORT_RIGHT_RECEIVE, -1);
	}
	c->recv_port = MACH_PORT_NULL;
	if (MACH_PORT_VALID(c->send_port)) {
		mach_port_deallocate(mach_task_self(), c->send_port);
	}
	c->send_port = MACH_PORT_NULL;
	if (MACH_PORT_VALID(c->service_port)) {
		mach_port_deallocate(mach_task_self(), c->service_port);
	}
	c->service_port = MACH_PORT_NULL;
	c->connected = false;
}

#pragma mark - Creation

xpc_connection_t
xpc_connection_create(const char *name, dispatch_queue_t targetq)
{
	struct xpc_connection_s *c;
	mach_port_t port;

	if (name != NULL) {
		/* An XPC service, looked up on resume. Never a Mach service. */
		c = _xpc_connection_alloc(XPC_CONN_CLIENT, name, targetq);
		c->service = true;
		return (xpc_connection_t)c;
	}
	/* Anonymous listener: a fresh receive right; reach it via an endpoint. */
	if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port) != KERN_SUCCESS) {
		return NULL;
	}
	c = _xpc_connection_alloc(XPC_CONN_LISTENER, NULL, targetq);
	c->recv_port = port;
	return (xpc_connection_t)c;
}

#include <servers/bootstrap.h>   /* bootstrap.c */

xpc_connection_t
xpc_connection_create_mach_service(const char *name, dispatch_queue_t targetq, uint64_t flags)
{
	struct xpc_connection_s *c;

	if (flags & XPC_CONNECTION_MACH_SERVICE_LISTENER) {
		mach_port_t port = MACH_PORT_NULL;
		if (bootstrap_check_in(bootstrap_port, name, &port) != KERN_SUCCESS) {
			return NULL;
		}
		c = _xpc_connection_alloc(XPC_CONN_LISTENER, name, targetq);
		c->recv_port = port;
		return (xpc_connection_t)c;
	}
	/* Client: looked up at connect time (and again after interruptions). */
	return (xpc_connection_t)_xpc_connection_alloc(XPC_CONN_CLIENT, name, targetq);
}

xpc_connection_t
xpc_connection_create_from_endpoint(xpc_endpoint_t endpoint)
{
	struct xpc_connection_s *c;
	mach_port_t port = xpc_endpoint_copy_listener_port_4sim((xpc_object_t)endpoint);
	mach_port_type_t type = 0;

	if (!MACH_PORT_VALID(port)) {
		return NULL;
	}
	c = _xpc_connection_alloc(XPC_CONN_CLIENT, NULL, NULL);
	c->service_port = port;
	c->from_endpoint = true;
	/* A listener that's gone already is told of on resume, one that goes later by the
	 * first message. */
	c->stillborn = mach_port_type(mach_task_self(), port, &type) != KERN_SUCCESS || !(type & MACH_PORT_TYPE_SEND);
	return (xpc_connection_t)c;
}

xpc_endpoint_t
xpc_endpoint_create(xpc_connection_t connection)
{
	struct xpc_connection_s *c = (struct xpc_connection_s *)connection;

	if (c->kind != XPC_CONN_LISTENER || !MACH_PORT_VALID(c->recv_port)) {
		return NULL;
	}
	/* A new send right to the listener port. */
	if (mach_port_insert_right(mach_task_self(), c->recv_port, c->recv_port,
	        MACH_MSG_TYPE_MAKE_SEND) != KERN_SUCCESS) {
		return NULL;
	}
	return (xpc_endpoint_t)_xpc_endpoint_adopt(c->recv_port);
}

#pragma mark - XPC service instances

static void __attribute__((noreturn))
_xpc_connection_misuse(const char *what)
{
	fprintf(stderr, "XPC API misuse: %s\n", what);
	abort();
}

void xpc_connection_set_instance(xpc_connection_t connection, uuid_t instance);
void xpc_connection_set_oneshot_instance(xpc_connection_t connection, uuid_t instance);
void xpc_connection_get_instance(xpc_connection_t connection, uuid_t instance);
void xpc_connection_set_bootstrap(xpc_connection_t connection, xpc_object_t bootstrap);
void xpc_connection_kill(xpc_connection_t connection, int sig);
char *xpc_connection_copy_invalidation_reason(xpc_connection_t connection);

static void
_xpc_connection_set_instance(struct xpc_connection_s *c, const uuid_t instance, bool oneshot)
{
	if (c->kind == XPC_CONN_LISTENER) {
		_xpc_connection_misuse("setting the instance of a listener");
	}
	if (c->kind == XPC_CONN_PEER || c->activated) {
		_xpc_connection_misuse("setting the instance of a live connection");
	}
	uuid_copy(c->instance, instance);
	c->has_instance = true;
	c->oneshot = oneshot;
}

/* Connect to the service's process with this uuid, started for it if there's none.
 * The service's bundle must say _MultipleInstances. */
void
xpc_connection_set_instance(xpc_connection_t connection, uuid_t instance)
{
	_xpc_connection_set_instance((struct xpc_connection_s *)connection, instance, false);
}

/* The same, but the instance isn't started again after its process ends: the
 * connection is then invalid. */
void
xpc_connection_set_oneshot_instance(xpc_connection_t connection, uuid_t instance)
{
	_xpc_connection_set_instance((struct xpc_connection_s *)connection, instance, true);
}

/* The uuid set above; zeros if there's none. */
void
xpc_connection_get_instance(xpc_connection_t connection, uuid_t instance)
{
	uuid_copy(instance, ((struct xpc_connection_s *)connection)->instance);
}

/* A dictionary the service's process gets from xpc_copy_bootstrap(). It's passed on
 * when the service is looked up, so set it before resuming. */
void
xpc_connection_set_bootstrap(xpc_connection_t connection, xpc_object_t bootstrap)
{
	struct xpc_connection_s *c = (struct xpc_connection_s *)connection;
	xpc_object_t old;

	if (bootstrap != NULL && xpc_get_type(bootstrap) != XPC_TYPE_DICTIONARY) {
		_xpc_connection_misuse("the bootstrap object must be a dictionary");
	}
	os_unfair_lock_lock(&c->lock);
	old = c->bootstrap;
	c->bootstrap = bootstrap ? xpc_retain(bootstrap) : NULL;
	os_unfair_lock_unlock(&c->lock);
	if (old != NULL) {
		xpc_release(old);
	}
}

/* Signal the process at the other end. For an XPC service that's whichever process
 * serves it now, so this works before a reply came and after canceling. */
void
xpc_connection_kill(xpc_connection_t connection, int sig)
{
	struct xpc_connection_s *c = (struct xpc_connection_s *)connection;
	pid_t pid = xpc_connection_get_pid(connection);

	if (c->service) {
		_xpc_service_kill(c->name, c->has_instance ? c->instance : NULL, sig);
	} else if (pid > 0) {
		kill(pid, sig);
	}
}

/* Why the connection is invalid (to free), or NULL if it isn't. */
char *
xpc_connection_copy_invalidation_reason(xpc_connection_t connection)
{
	struct xpc_connection_s *c = (struct xpc_connection_s *)connection;
	char *reason;

	os_unfair_lock_lock(&c->lock);
	reason = c->reason ? strdup(c->reason) : NULL;
	os_unfair_lock_unlock(&c->lock);
	return reason;
}

#pragma mark - Client connect (handshake)

/* Get the listener's port if there's none yet. Called with c->lock held; returns 0
 * or an error for xpc_strerror(). */
static int
_xpc_connection_look_up_locked(struct xpc_connection_s *c)
{
	if (MACH_PORT_VALID(c->service_port)) {
		return 0;
	}
	if (c->service) {
		return _xpc_service_look_up(c->name, c->has_instance ? c->instance : NULL, c->oneshot,
		    c->bootstrap, &c->service_port);
	}
	if (c->from_endpoint || c->name == NULL ||
	    bootstrap_look_up(bootstrap_port, c->name, &c->service_port) != KERN_SUCCESS) {
		return ESRCH;
	}
	return 0;
}

/* Called with c->lock held. */
static bool
_xpc_connection_connect_locked(struct xpc_connection_s *c, int *error)
{
	mach_port_t S = MACH_PORT_NULL, C = MACH_PORT_NULL, prev;
	kern_return_t kr;
	struct {
		mach_msg_header_t h;
		mach_msg_body_t body;
		mach_msg_port_descriptor_t d[2];
	} hs;

	if (c->connected || c->canceled) {
		return c->connected;
	}
	if ((*error = _xpc_connection_look_up_locked(c)) != 0) {
		return false;
	}
	if (mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &S) != KERN_SUCCESS ||
	    mach_port_insert_right(mach_task_self(), S, S, MACH_MSG_TYPE_MAKE_SEND) != KERN_SUCCESS ||
	    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &C) != KERN_SUCCESS) {
		return false;
	}
	memset(&hs, 0, sizeof(hs));
	hs.h.msgh_bits = MACH_MSGH_BITS(MACH_MSG_TYPE_COPY_SEND, 0) | MACH_MSGH_BITS_COMPLEX;
	hs.h.msgh_size = sizeof(hs);
	hs.h.msgh_remote_port = c->service_port;
	hs.h.msgh_id = (mach_msg_id_t)XPC_MSGID_HANDSHAKE;
	hs.body.msgh_descriptor_count = 2;
	hs.d[0] = (mach_msg_port_descriptor_t){ .name = S, .disposition = MACH_MSG_TYPE_MOVE_RECEIVE,
	    .type = MACH_MSG_PORT_DESCRIPTOR };
	hs.d[1] = (mach_msg_port_descriptor_t){ .name = C, .disposition = MACH_MSG_TYPE_MAKE_SEND,
	    .type = MACH_MSG_PORT_DESCRIPTOR };
	kr = mach_msg(&hs.h, MACH_SEND_MSG, sizeof(hs), 0, MACH_PORT_NULL, 0, MACH_PORT_NULL);
	if (kr != MACH_MSG_SUCCESS) {
		mach_port_mod_refs(mach_task_self(), S, MACH_PORT_RIGHT_RECEIVE, -1);
		mach_port_deallocate(mach_task_self(), S);
		mach_port_mod_refs(mach_task_self(), C, MACH_PORT_RIGHT_RECEIVE, -1);
		if (!c->from_endpoint) {
			/* Stale lookup: forget the service port and retry next time. */
			mach_port_deallocate(mach_task_self(), c->service_port);
			c->service_port = MACH_PORT_NULL;
		}
		return false;
	}
	/* We now hold only a send right named S. Learn of the server's death. */
	mach_port_request_notification(mach_task_self(), S, MACH_NOTIFY_DEAD_NAME, 0, C,
	    MACH_MSG_TYPE_MAKE_SEND_ONCE, &prev);
	if (MACH_PORT_VALID(prev)) {
		mach_port_deallocate(mach_task_self(), prev);
	}
	c->send_port = S;
	c->recv_port = C;
	c->connected = c->spent = true;
	return true;
}

static bool
_xpc_connection_ensure_connected(struct xpc_connection_s *c)
{
	bool ok, start = false, over = false, gone = false;
	int error = 0;

	os_unfair_lock_lock(&c->lock);
	if (c->kind != XPC_CONN_CLIENT) {
		ok = !c->canceled;
	} else if (c->oneshot && c->spent && !c->connected) {
		ok = false;
		over = true;
	} else {
		bool was = c->connected;
		ok = _xpc_connection_connect_locked(c, &error);
		if (!ok && error == 0 && c->service && !c->canceled) {
			/* The service was removed since it was looked up: once more. */
			ok = _xpc_connection_connect_locked(c, &error);
		}
		gone = !ok && c->from_endpoint && !c->canceled;
		start = ok && !was;
	}
	os_unfair_lock_unlock(&c->lock);
	if (over) {
		_xpc_connection_invalidate(c, "The one-shot instance has exited");
	} else if (gone) {
		_xpc_connection_invalidate(c, "The listener's process has exited or canceled the listener");
	} else if (error != 0 && c->service) {
		_xpc_connection_invalidate(c, "Connection init failed at lookup with error %d - %s", error, xpc_strerror(error));
	}
	if (start) {
		_xpc_connection_start_source(c);
	}
	return ok;
}

#pragma mark - Receiving

static void
_xpc_connection_set_remote(xpc_object_t dict, struct xpc_connection_s *c, mach_msg_header_t *h)
{
	struct _xpc_dictionary_s *d = dict;

	/* Handlers run after the receive loop drains its queue. Keep this
	 * message's kernel-supplied identity even if another message arrives. */
	d->audit = c->audit;
	d->has_audit = true;
	if (c->kind == XPC_CONN_PEER) {
		d->transaction = true;   /* a client's message: don't exit before it's dealt with */
		_xpc_transaction_hold();
	}

	if (MACH_PORT_VALID(h->msgh_remote_port) &&
	    MACH_MSGH_BITS_REMOTE(h->msgh_bits) == MACH_MSG_TYPE_PORT_SEND_ONCE) {
		d->reply_port = h->msgh_remote_port;   /* answered via create_reply */
	} else if (MACH_PORT_VALID(h->msgh_remote_port)) {
		mach_port_deallocate(mach_task_self(), h->msgh_remote_port);
	}
	d->connection = xpc_retain((xpc_object_t)c);
	(void)d;
}

/* A new peer from a listener's 'w00t'. */
static void
_xpc_listener_accept(struct xpc_connection_s *listener, mach_msg_header_t *h)
{
	const mach_msg_body_t *body = (const mach_msg_body_t *)(h + 1);
	const mach_msg_port_descriptor_t *d = (const mach_msg_port_descriptor_t *)(body + 1);
	struct xpc_connection_s *peer;
	mach_port_t prev;

	if (!(h->msgh_bits & MACH_MSGH_BITS_COMPLEX) || body->msgh_descriptor_count != 2 ||
	    d[0].type != MACH_MSG_PORT_DESCRIPTOR || d[1].type != MACH_MSG_PORT_DESCRIPTOR ||
	    d[0].disposition != MACH_MSG_TYPE_PORT_RECEIVE ||
	    d[1].disposition != MACH_MSG_TYPE_PORT_SEND) {
		mach_msg_destroy(h);
		return;
	}
	peer = _xpc_connection_alloc(XPC_CONN_PEER, listener->name, listener->target);
	peer->recv_port = d[0].name;
	peer->send_port = d[1].name;
	peer->connected = true;
	peer->listener_id = listener->listener_id;
	peer->audit = listener->audit;   /* the client, which sent the handshake */
	/* Learn when the client is gone (its send rights to S all die). */
	mach_port_request_notification(mach_task_self(), peer->recv_port, MACH_NOTIFY_NO_SENDERS,
	    0, peer->recv_port, MACH_MSG_TYPE_MAKE_SEND_ONCE, &prev);
	if (MACH_PORT_VALID(prev)) {
		mach_port_deallocate(mach_task_self(), prev);
	}
	if (_xpc_service_is_listener((xpc_connection_t)listener)) {
		peer->counted = true;
		_xpc_service_peer_came();
	}
	/* Its events wait for the listener's handler to return. If that cancels it, there
	 * are none, not even the cancellation. */
	dispatch_suspend(peer->queue);
	_xpc_connection_deliver(listener, (xpc_object_t)peer);   /* consumes */
}

/* Drain the receive port (runs on c->queue). */
static void
_xpc_connection_receive(struct xpc_connection_s *c)
{
	for (;;) {
		mach_msg_header_t *h = NULL;
		kern_return_t kr = _xpc_message_receive(c->recv_port, MACH_RCV_TIMEOUT, 0, &h);

		if (kr != MACH_MSG_SUCCESS) {
			return;
		}
		mach_msg_audit_trailer_t *t = (mach_msg_audit_trailer_t *)
		    ((uint8_t *)h + round_msg(h->msgh_size));
		c->audit = t->msgh_audit;

		switch (h->msgh_id) {
		case XPC_MSGID_HANDSHAKE:
			if (c->kind == XPC_CONN_LISTENER) {
				_xpc_listener_accept(c, h);
			} else {
				mach_msg_destroy(h);
			}
			break;
		case XPC_MSGID_MESSAGE:
		case XPC_MSGID_PIPE_ROUTINE: {
			xpc_object_t dict = _xpc_message_decode(h);
			if (dict != NULL) {
				_xpc_connection_set_remote(dict, c, h);
				_xpc_connection_deliver(c, dict);
			} else if (MACH_PORT_VALID(h->msgh_remote_port)) {
				mach_port_deallocate(mach_task_self(), h->msgh_remote_port);
			}
			break;
		}
		case MACH_NOTIFY_DEAD_NAME: {
			/* Client: the server's end died. */
			mach_dead_name_notification_t *n = (mach_dead_name_notification_t *)h;
			/* The notification's reference to the dead name. It may already be
			 * gone: a client in the same task as its listener can see the
			 * notification after canceling (the name is then reused or
			 * invalid, and deallocating it trips a Mach port guard). */
			mach_port_type_t type = 0;
			if (mach_port_type(mach_task_self(), n->not_port, &type) == KERN_SUCCESS &&
			    (type & MACH_PORT_TYPE_DEAD_NAME)) {
				mach_port_deallocate(mach_task_self(), n->not_port);
			}
			os_unfair_lock_lock(&c->lock);
			bool gone = c->canceled;
			os_unfair_lock_unlock(&c->lock);
			if (gone) {
				free(h);
				return;
			}
			/* Drop this session; the next send performs a new handshake, with
			 * the service as looked up again, or with the endpoint's listener
			 * (if that's gone too, the connection is then invalid). */
			_xpc_connection_deliver(c, (xpc_object_t)XPC_ERROR_CONNECTION_INTERRUPTED);
			os_unfair_lock_lock(&c->lock);
			dispatch_source_t s = c->source;
			mach_port_t send = c->send_port, service = MACH_PORT_NULL;
			if (!c->from_endpoint) {
				service = c->service_port;
				c->service_port = MACH_PORT_NULL;
			}
			c->source = NULL;
			/* (C goes with the source: its name mustn't be released again) */
			c->send_port = c->recv_port = MACH_PORT_NULL;
			c->connected = false;
			os_unfair_lock_unlock(&c->lock);
			if (MACH_PORT_VALID(send)) {
				mach_port_deallocate(mach_task_self(), send);
			}
			if (MACH_PORT_VALID(service)) {
				mach_port_deallocate(mach_task_self(), service);
			}
			if (s) {
				dispatch_source_cancel(s);   /* releases C */
				dispatch_release(s);
			}
			free(h);
			return;
		}
		case MACH_NOTIFY_NO_SENDERS:
			/* Peer: the client is gone. */
			_xpc_connection_invalidate(c, "The client has exited or canceled the connection");
			free(h);
			return;
		default:
			mach_msg_destroy(h);
			break;
		}
		free(h);
	}
}

static void
_xpc_connection_start_source(struct xpc_connection_s *c)
{
	dispatch_source_t s;
	mach_port_t port;

	os_unfair_lock_lock(&c->lock);
	if (c->source != NULL || !MACH_PORT_VALID(c->recv_port) || c->canceled) {
		os_unfair_lock_unlock(&c->lock);
		return;
	}
	port = c->recv_port;
	s = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, port, 0, c->queue);
	c->source = s;
	xpc_retain((xpc_object_t)c);   /* held by the source until it's canceled */
	if (c->kind == XPC_CONN_PEER) {
		os_unfair_lock_lock(&peers_lock);
		c->next_peer = live_peers;
		live_peers = c;
		os_unfair_lock_unlock(&peers_lock);
	}
	os_unfair_lock_unlock(&c->lock);

	dispatch_source_set_event_handler(s, ^{
		_xpc_connection_receive(c);
	});
	dispatch_source_set_cancel_handler(s, ^{
		mach_port_mod_refs(mach_task_self(), port, MACH_PORT_RIGHT_RECEIVE, -1);
		if (c->kind == XPC_CONN_PEER) {
			os_unfair_lock_lock(&peers_lock);
			for (struct xpc_connection_s **p = &live_peers; *p != NULL; p = &(*p)->next_peer) {
				if (*p == c) {
					*p = c->next_peer;
					break;
				}
			}
			os_unfair_lock_unlock(&peers_lock);
		}
		xpc_release((xpc_object_t)c);
	});
	dispatch_resume(s);
}

/* Tell every client's connection that this process is about to exit. Each holds a
 * transaction until its handler has run, so it can begin one of its own. */
XPC_INTERNAL void
_xpc_connection_terminate_peers(void)
{
	os_unfair_lock_lock(&peers_lock);
	for (struct xpc_connection_s *c = live_peers; c != NULL; c = c->next_peer) {
		_xpc_transaction_hold();
		_xpc_connection_deliver(c, (xpc_object_t)XPC_ERROR_TERMINATION_IMMINENT);
		dispatch_async(c->queue, ^{ _xpc_transaction_drop(); });
	}
	os_unfair_lock_unlock(&peers_lock);
}

/* A canceled listener takes its peers with it. */
static void
_xpc_listener_cancel_peers(struct xpc_connection_s *listener)
{
	for (;;) {
		struct xpc_connection_s *c;

		os_unfair_lock_lock(&peers_lock);
		for (c = live_peers; c != NULL; c = c->next_peer) {
			if (c->listener_id == listener->listener_id) {
				c->listener_id = 0;   /* once each */
				xpc_retain((xpc_object_t)c);
				break;
			}
		}
		os_unfair_lock_unlock(&peers_lock);
		if (c == NULL) {
			return;
		}
		_xpc_connection_invalidate(c, "The listener was canceled");
		xpc_release((xpc_object_t)c);
	}
}

/* The listener's handler has seen this peer. */
static void
_xpc_listener_accepted(struct xpc_connection_s *peer)
{
	xpc_handler_t handler = NULL;

	os_unfair_lock_lock(&peer->lock);
	if (peer->canceled) {
		handler = peer->handler;
		peer->handler = NULL;
	}
	os_unfair_lock_unlock(&peer->lock);
	if (handler) {
		Block_release(handler);
	}
	dispatch_resume(peer->queue);
}

/* Call the event handler on the connection queue; consumes `event`. */
static void
_xpc_connection_deliver(struct xpc_connection_s *c, xpc_object_t event)
{
	xpc_retain((xpc_object_t)c);
	dispatch_async(c->queue, ^{
		xpc_handler_t handler = NULL;
		os_unfair_lock_lock(&c->lock);
		if (c->handler) {
			handler = Block_copy(c->handler);
		}
		os_unfair_lock_unlock(&c->lock);
		if (handler) {
			handler(event);
			Block_release(handler);
		}
		if (c->kind == XPC_CONN_LISTENER && xpc_get_type(event) == XPC_TYPE_CONNECTION) {
			_xpc_listener_accepted((struct xpc_connection_s *)event);
		}
		xpc_release(event);
		xpc_release((xpc_object_t)c);
	});
}

#pragma mark - Public API

void
xpc_connection_set_event_handler(xpc_connection_t connection, xpc_handler_t handler)
{
	struct xpc_connection_s *c = (struct xpc_connection_s *)connection;
	xpc_handler_t old;

	os_unfair_lock_lock(&c->lock);
	old = c->handler;
	c->handler = Block_copy(handler);
	os_unfair_lock_unlock(&c->lock);
	if (old) {
		Block_release(old);
	}
}

void
xpc_connection_set_target_queue(xpc_connection_t connection, dispatch_queue_t targetq)
{
	struct xpc_connection_s *c = (struct xpc_connection_s *)connection;

	if (targetq == NULL) {
		targetq = dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0);
	}
	dispatch_set_target_queue(c->queue, targetq);
}

void
xpc_connection_resume(xpc_connection_t connection)
{
	struct xpc_connection_s *c = (struct xpc_connection_s *)connection;
	bool resume_queue = false, first = false;

	os_unfair_lock_lock(&c->lock);
	if (c->suspend_count > 0) {
		c->suspend_count--;
		resume_queue = true;
		if (c->suspend_count == 0 && !c->activated) {
			c->activated = first = true;
		}
	}
	os_unfair_lock_unlock(&c->lock);
	if (resume_queue) {
		dispatch_resume(c->queue);
	}
	if (first) {
		_xpc_connection_activate(c);
	}
}

void
xpc_connection_suspend(xpc_connection_t connection)
{
	struct xpc_connection_s *c = (struct xpc_connection_s *)connection;

	os_unfair_lock_lock(&c->lock);
	c->suspend_count++;
	os_unfair_lock_unlock(&c->lock);
	dispatch_suspend(c->queue);
}

void
xpc_connection_cancel(xpc_connection_t connection)
{
	_xpc_connection_invalidate((struct xpc_connection_s *)connection, "xpc_connection_cancel()");
}

static void
_xpc_connection_invalidate(struct xpc_connection_s *c, const char *fmt, ...)
{
	dispatch_source_t s;
	mach_port_t send, service, recv;
	char *reason = NULL;
	bool counted;
	va_list ap;

	va_start(ap, fmt);
	vasprintf(&reason, fmt, ap);
	va_end(ap);
	os_unfair_lock_lock(&c->lock);
	if (c->canceled) {
		os_unfair_lock_unlock(&c->lock);
		free(reason);
		return;
	}
	c->canceled = true;
	c->reason = reason;
	counted = c->counted;
	c->counted = false;
	s = c->source;
	c->source = NULL;
	send = c->send_port;
	service = c->service_port;
	recv = s ? MACH_PORT_NULL : c->recv_port;   /* without a source, release here */
	c->send_port = c->service_port = c->recv_port = MACH_PORT_NULL;
	c->connected = false;
	os_unfair_lock_unlock(&c->lock);

	if (s) {
		dispatch_source_cancel(s);
		dispatch_release(s);
	}
	if (MACH_PORT_VALID(recv)) {
		mach_port_mod_refs(mach_task_self(), recv, MACH_PORT_RIGHT_RECEIVE, -1);
	}
	if (MACH_PORT_VALID(send)) {
		if (c->kind == XPC_CONN_CLIENT) {
			/* No dead-name notification for a name we're giving up. */
			mach_port_t prev = MACH_PORT_NULL;
			if (mach_port_request_notification(mach_task_self(), send, MACH_NOTIFY_DEAD_NAME, 0,
			        MACH_PORT_NULL, MACH_MSG_TYPE_MAKE_SEND_ONCE, &prev) == KERN_SUCCESS && MACH_PORT_VALID(prev)) {
				mach_port_deallocate(mach_task_self(), prev);
			}
		}
		mach_port_deallocate(mach_task_self(), send);
	}
	if (MACH_PORT_VALID(service)) {
		mach_port_deallocate(mach_task_self(), service);
	}
	/* The last event a connection's handler sees. */
	_xpc_connection_deliver(c, (xpc_object_t)XPC_ERROR_CONNECTION_INVALID);
	if (counted) {
		_xpc_service_peer_went();
	}
	if (c->kind == XPC_CONN_LISTENER) {
		_xpc_listener_cancel_peers(c);
	}
}

/* Replies created with xpc_dictionary_create_reply go to their reply right. */
static bool
_xpc_send_reply_if_reply(xpc_object_t message)
{
	struct _xpc_dictionary_s *d = message;
	mach_port_t rp;

	if (d->reply_msgid != XPC_MSGID_REPLY || !MACH_PORT_VALID(d->reply_port)) {
		return false;
	}
	rp = d->reply_port;
	d->reply_port = MACH_PORT_NULL;
	if (_xpc_message_send(rp, MACH_MSG_TYPE_MOVE_SEND_ONCE, message, XPC_MSGID_REPLY,
	        MACH_PORT_NULL, 0, 0, MACH_MSG_TIMEOUT_NONE) != MACH_MSG_SUCCESS) {
		mach_port_deallocate(mach_task_self(), rp);
	}
	if (d->transaction) {
		d->transaction = false;
		_xpc_transaction_drop();
	}
	return true;
}

void
xpc_connection_send_message(xpc_connection_t connection, xpc_object_t message)
{
	struct xpc_connection_s *c = (struct xpc_connection_s *)connection;
	mach_port_t dest;

	if (xpc_get_type(message) != XPC_TYPE_DICTIONARY || _xpc_send_reply_if_reply(message)) {
		return;
	}
	if (!_xpc_connection_ensure_connected(c)) {
		return;
	}
	os_unfair_lock_lock(&c->lock);
	dest = c->send_port;
	if (MACH_PORT_VALID(dest) &&
	    mach_port_mod_refs(mach_task_self(), dest, MACH_PORT_RIGHT_SEND, 1) != KERN_SUCCESS) {
		dest = MACH_PORT_NULL;
	}
	os_unfair_lock_unlock(&c->lock);
	if (MACH_PORT_VALID(dest)) {
		_xpc_message_send(dest, MACH_MSG_TYPE_MOVE_SEND, message, XPC_MSGID_MESSAGE,
		    MACH_PORT_NULL, 0, 0, MACH_MSG_TIMEOUT_NONE);
	}
}

/* Send `message` with a fresh reply port; returns the port (receive right), or NULL
 * and why: the service went before the message reached it, or there's none. */
static mach_port_t
_xpc_connection_send_request(struct xpc_connection_s *c, xpc_object_t message, xpc_object_t *error)
{
	mach_port_t rp = MACH_PORT_NULL, dest;
	kern_return_t kr;

	*error = (xpc_object_t)XPC_ERROR_CONNECTION_INVALID;
	if (!_xpc_connection_ensure_connected(c) ||
	    mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &rp) != KERN_SUCCESS) {
		return MACH_PORT_NULL;
	}
	os_unfair_lock_lock(&c->lock);
	dest = c->send_port;
	if (MACH_PORT_VALID(dest) &&
	    mach_port_mod_refs(mach_task_self(), dest, MACH_PORT_RIGHT_SEND, 1) != KERN_SUCCESS) {
		dest = MACH_PORT_NULL;   /* a dead name: the notification is on its way */
	}
	if (!c->canceled) {
		*error = (xpc_object_t)XPC_ERROR_CONNECTION_INTERRUPTED;
	}
	os_unfair_lock_unlock(&c->lock);
	if (!MACH_PORT_VALID(dest)) {
		mach_port_mod_refs(mach_task_self(), rp, MACH_PORT_RIGHT_RECEIVE, -1);
		return MACH_PORT_NULL;
	}
	kr = _xpc_message_send(dest, MACH_MSG_TYPE_MOVE_SEND, message, XPC_MSGID_MESSAGE,
	    rp, MACH_MSG_TYPE_MAKE_SEND_ONCE, 0, MACH_MSG_TIMEOUT_NONE);
	if (kr != MACH_MSG_SUCCESS) {
		mach_port_mod_refs(mach_task_self(), rp, MACH_PORT_RIGHT_RECEIVE, -1);
		return MACH_PORT_NULL;
	}
	return rp;
}

/* A reply, or (send-once notification / failure) the interrupted error. A
 * reply also tells the client who the server is (its audit token). */
static xpc_object_t
_xpc_connection_take_reply(struct xpc_connection_s *c, mach_port_t rp, mach_msg_option_t opts)
{
	mach_msg_header_t *h = NULL;
	xpc_object_t reply = NULL;

	if (_xpc_message_receive(rp, opts, 0, &h) == MACH_MSG_SUCCESS) {
		if (h->msgh_id == (mach_msg_id_t)XPC_MSGID_REPLY) {
			reply = _xpc_message_decode(h);
			if (reply != NULL) {
				mach_msg_audit_trailer_t *t = (mach_msg_audit_trailer_t *)
				    ((uint8_t *)h + round_msg(h->msgh_size));
				struct _xpc_dictionary_s *d = reply;
				d->audit = t->msgh_audit;
				d->has_audit = true;
				os_unfair_lock_lock(&c->lock);
				c->audit = t->msgh_audit;
				os_unfair_lock_unlock(&c->lock);
			}
		} else {
			mach_msg_destroy(h);   /* e.g. MACH_NOTIFY_SEND_ONCE: request dropped */
		}
		free(h);
	}
	return reply ? reply : xpc_retain((xpc_object_t)XPC_ERROR_CONNECTION_INTERRUPTED);
}

void
xpc_connection_send_message_with_reply(xpc_connection_t connection, xpc_object_t message,
    dispatch_queue_t replyq, xpc_handler_t handler)
{
	struct xpc_connection_s *c = (struct xpc_connection_s *)connection;
	xpc_object_t error;
	mach_port_t rp = _xpc_connection_send_request(c, message, &error);
	dispatch_queue_t q = replyq ? replyq : c->queue;
	xpc_handler_t h = Block_copy(handler);

	if (!MACH_PORT_VALID(rp)) {
		dispatch_async(q, ^{
			h(error);
			Block_release(h);
		});
		return;
	}
	dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_MACH_RECV, rp, 0, q);
	xpc_retain((xpc_object_t)c);   /* until the reply (or its failure) is in */
	dispatch_source_set_event_handler(s, ^{
		xpc_object_t reply = _xpc_connection_take_reply(c, rp, MACH_RCV_TIMEOUT);
		dispatch_source_cancel(s);
		h(reply);
		xpc_release(reply);
	});
	dispatch_source_set_cancel_handler(s, ^{
		mach_port_mod_refs(mach_task_self(), rp, MACH_PORT_RIGHT_RECEIVE, -1);
		Block_release(h);
		dispatch_release(s);
		xpc_release((xpc_object_t)c);
	});
	dispatch_resume(s);
}

xpc_object_t
xpc_connection_send_message_with_reply_sync(xpc_connection_t connection, xpc_object_t message)
{
	struct xpc_connection_s *c = (struct xpc_connection_s *)connection;
	xpc_object_t reply;
	mach_port_t rp = _xpc_connection_send_request(c, message, &reply);

	if (!MACH_PORT_VALID(rp)) {
		return xpc_retain(reply);
	}
	reply = _xpc_connection_take_reply(c, rp, 0);
	mach_port_mod_refs(mach_task_self(), rp, MACH_PORT_RIGHT_RECEIVE, -1);
	return reply;
}

void
xpc_connection_send_barrier(xpc_connection_t connection, dispatch_block_t barrier)
{
	struct xpc_connection_s *c = (struct xpc_connection_s *)connection;
	dispatch_block_t b = Block_copy(barrier);

	/* Sends are synchronous, so everything sent before this call is out. */
	dispatch_async(c->queue, ^{
		b();
		Block_release(b);
	});
}

XPC_INTERNAL mach_port_t
_xpc_connection_receive_port(xpc_connection_t connection)
{
	struct xpc_connection_s *c = (struct xpc_connection_s *)connection;
	mach_port_t port;

	os_unfair_lock_lock(&c->lock);
	port = c->recv_port;
	os_unfair_lock_unlock(&c->lock);
	return port;
}

XPC_INTERNAL dispatch_queue_t
_xpc_connection_queue(xpc_connection_t connection)
{
	return ((struct xpc_connection_s *)connection)->queue;
}

/* Resuming a client connects it (Apple sends the handshake on resume). An XPC
 * service is only looked up: its first message starts it. An endpoint's listener
 * hears of a client with its first message too. */
static void
_xpc_connection_activate(struct xpc_connection_s *c)
{
	if (c->service) {
		int error;

		os_unfair_lock_lock(&c->lock);
		error = c->canceled ? 0 : _xpc_connection_look_up_locked(c);
		os_unfair_lock_unlock(&c->lock);
		if (error != 0) {
			_xpc_connection_invalidate(c, "Connection init failed at lookup with error %d - %s",
			    error, xpc_strerror(error));
		}
	} else if (c->from_endpoint) {
		if (c->stillborn) {
			_xpc_connection_invalidate(c, "The listener's process has exited or canceled the listener");
		}
	} else if (c->kind == XPC_CONN_CLIENT) {
		_xpc_connection_ensure_connected(c);
	} else {
		_xpc_connection_start_source(c);
	}
}

const char *
xpc_connection_get_name(xpc_connection_t connection)
{
	return ((struct xpc_connection_s *)connection)->name;
}

/* audit_token_t layout (bsm): val[1] euid, val[2] egid, val[5] pid, val[6] asid. */
uid_t
xpc_connection_get_euid(xpc_connection_t connection)
{
	return (uid_t)((struct xpc_connection_s *)connection)->audit.val[1];
}

gid_t
xpc_connection_get_egid(xpc_connection_t connection)
{
	return (gid_t)((struct xpc_connection_s *)connection)->audit.val[2];
}

pid_t
xpc_connection_get_pid(xpc_connection_t connection)
{
	return (pid_t)((struct xpc_connection_s *)connection)->audit.val[5];
}

au_asid_t
xpc_connection_get_asid(xpc_connection_t connection)
{
	return (au_asid_t)((struct xpc_connection_s *)connection)->audit.val[6];
}

/* Private: the full audit token of the peer's last message. */
void
xpc_connection_get_audit_token(xpc_connection_t connection, audit_token_t *token)
{
	*token = ((struct xpc_connection_s *)connection)->audit;
}

void
xpc_connection_set_context(xpc_connection_t connection, void *context)
{
	((struct xpc_connection_s *)connection)->context = context;
}

void *
xpc_connection_get_context(xpc_connection_t connection)
{
	return ((struct xpc_connection_s *)connection)->context;
}

void
xpc_connection_set_finalizer_f(xpc_connection_t connection, xpc_finalizer_t finalizer)
{
	((struct xpc_connection_s *)connection)->finalizer = finalizer;
}

xpc_connection_t
xpc_dictionary_get_remote_connection(xpc_object_t xdict)
{
	if (xpc_get_type(xdict) != XPC_TYPE_DICTIONARY) {
		return NULL;
	}
	return (xpc_connection_t)((struct _xpc_dictionary_s *)xdict)->connection;
}
