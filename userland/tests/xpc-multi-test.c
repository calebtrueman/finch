/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * finch-xpc-multi-test: XPC services as WebKit uses them, from FinchXPCMulti.app
 * (apps/FinchXPCMulti/build.sh): services in the app and in frameworks, inside it and
 * outside; several instances of one service, shared and one-shot; the bootstrap
 * dictionary; crashes, kills, transactions, and what's left once a client is gone.
 *
 * On macOS launchd runs the services, on Finch finch-init. Prints the same on both
 * (but the first line).
 */
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <libgen.h>
#include <mach-o/dyld.h>
#include <mach/mach.h>
#include <poll.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#include "xpc-multi.h"

#define APP    "org.finch.test.multi.app"      /* _MultipleInstances, NSRunLoop */
#define PLAIN  "org.finch.test.multi.plain"    /* one instance, dispatch_main */
#define INNER  "org.finch.test.multi.inner"    /* in the app's framework */
#define EXTRA  "org.finch.test.multi.extra"    /* in one that's never loaded */
#define OUTER  "org.finch.test.multi.outer"    /* in a framework next to the app */

extern char **environ;
static char dir[PATH_MAX];   /* the folder the app is in */

enum instance { SHARED, INSTANCE, ONESHOT };

struct client {
	xpc_connection_t c;
	_Atomic int interrupted, invalid;
};

static void
say(const char *what, const char *value)
{
	printf("%s: %s\n", what, value);
}

static void
say_bool(const char *what, bool value)
{
	say(what, value ? "yes" : "no");
}

static const char *
kind(xpc_object_t o)
{
	return o == XPC_ERROR_CONNECTION_INVALID ? "invalid" : o == XPC_ERROR_CONNECTION_INTERRUPTED ? "interrupted" :
	    xpc_get_type(o) == XPC_TYPE_DICTIONARY ? "reply" : "other";
}

static struct client *
open_service(const char *name, enum instance how, uuid_t uuid, xpc_object_t boot)
{
	struct client *k = calloc(1, sizeof(*k));

	k->c = xpc_connection_create(name, NULL);
	if (how == INSTANCE) xpc_connection_set_instance(k->c, uuid);
	if (how == ONESHOT) xpc_connection_set_oneshot_instance(k->c, uuid);
	if (boot != NULL) xpc_connection_set_bootstrap(k->c, boot);
	xpc_connection_set_event_handler(k->c, ^(xpc_object_t e) {
		if (e == XPC_ERROR_CONNECTION_INTERRUPTED) k->interrupted++;
		if (e == XPC_ERROR_CONNECTION_INVALID) k->invalid++;
	});
	xpc_connection_resume(k->c);
	return k;
}

/* The answer to `op`: a dictionary, or a connection error. */
static xpc_object_t
ask(struct client *k, const char *op)
{
	xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0), r;

	xpc_dictionary_set_string(m, "op", op);
	r = xpc_connection_send_message_with_reply_sync(k->c, m);
	xpc_release(m);
	return r;
}

static pid_t
pid_of(struct client *k, const char *op)
{
	xpc_object_t r = ask(k, op);
	pid_t pid = xpc_get_type(r) == XPC_TYPE_DICTIONARY ? (pid_t)xpc_dictionary_get_int64(r, "pid") : 0;

	xpc_release(r);
	return pid;
}

static bool
gone_within(pid_t pid, double seconds)
{
	for (int i = 0; i < seconds * 50; i++) {
		if (kill(pid, 0) != 0 && errno == ESRCH) return true;
		usleep(20000);
	}
	return false;
}

/* Wait for a count to get there, then a little more for one too many. */
static int
settled(_Atomic int *count, int expected)
{
	for (int i = 0; i < 100 && *count < expected; i++) usleep(20000);
	usleep(100000);
	return *count;
}

static void
say_reason(const char *what, struct client *k)
{
	settled(&k->invalid, 1);
	char *reason = xpc_connection_copy_invalidation_reason(k->c);
	printf("%s: %d invalid event, %s\n", what, k->invalid, reason ? reason : "(no reason)");
	free(reason);
}

static void
finding(void)
{
	uuid_t none = { 0 };
	char path[PATH_MAX];
	struct client *k;

	k = open_service(PLAIN, SHARED, none, NULL);
	say_bool("app's service", pid_of(k, "info") > 0);
	xpc_object_t r = ask(k, "info");
	say_bool("RunLoopType dispatch_main: main run loop runs", xpc_dictionary_get_bool(r, "runloop"));
	xpc_release(r);
	k = open_service("org.finch.test.multi.nothing", SHARED, none, NULL);
	say_reason("unknown service", k);
	say("message to it", kind(ask(k, "info")));
	say_reason("Mach service's name", open_service("com.apple.system.notification_center", SHARED, none, NULL));
	say_reason("path as a name", open_service("../org.finch.test.multi.plain", SHARED, none, NULL));

	say_reason("framework not loaded", open_service(INNER, SHARED, none, NULL));
	snprintf(path, sizeof(path), "%s/FinchXPCMulti.app/Contents/Frameworks/Inner.framework/Versions/A/Inner", dir);
	say_bool("load the app's framework", dlopen(path, RTLD_NOW) != NULL);
	say_bool("its service", pid_of(open_service(INNER, SHARED, none, NULL), "info") > 0);
	say_reason("another framework not loaded", open_service(EXTRA, SHARED, none, NULL));
	snprintf(path, sizeof(path), "%s/FinchXPCMulti.app/Contents/Frameworks/Extra.framework", dir);
	xpc_add_bundle(path, 0);
	say_bool("its service, with xpc_add_bundle", pid_of(open_service(EXTRA, SHARED, none, NULL), "info") > 0);

	say_reason("framework outside not loaded", open_service(OUTER, SHARED, none, NULL));
	snprintf(path, sizeof(path), "%s/FinchXPCOuter.framework/Versions/A/FinchXPCOuter", dir);
	say_bool("load the framework outside", dlopen(path, RTLD_NOW) != NULL);
	say_bool("its service", pid_of(open_service(OUTER, SHARED, none, NULL), "info") > 0);
}

static void
instances(void)
{
	uuid_t none = { 0 }, a, b, s, got;
	struct client *shared = open_service(APP, SHARED, none, NULL), *shared2 = open_service(APP, SHARED, none, NULL);
	struct client *a1, *a2, *b1, *s1, *s2, *k;
	pid_t p, pa, pb, ps;
	xpc_object_t r;

	uuid_generate(a); uuid_generate(b); uuid_generate(s);
	a1 = open_service(APP, INSTANCE, a, NULL);
	a2 = open_service(APP, INSTANCE, a, NULL);
	b1 = open_service(APP, INSTANCE, b, NULL);
	s1 = open_service(APP, ONESHOT, s, NULL);
	s2 = open_service(APP, INSTANCE, s, NULL);
	p = pid_of(shared, "info");
	say_bool("no uuid: one process", p > 0 && pid_of(shared2, "info") == p);
	r = ask(shared, "info");
	say_bool("no uuid: service has an instance", xpc_dictionary_get_uuid(r, "instance") != NULL);
	say_bool("runs as this user", xpc_dictionary_get_int64(r, "uid") == getuid());
	say("label", xpc_dictionary_get_string(r, "label"));
	say("working directory", xpc_dictionary_get_string(r, "cwd"));
	xpc_object_t loop = ask(shared, "runloop");
	say_bool("RunLoopType NSRunLoop: main run loop runs", xpc_dictionary_get_bool(loop, "runloop"));
	xpc_release(loop);
	say_bool("messages handled on the main thread", xpc_dictionary_get_bool(r, "main"));
	say("__XPC_ variable", xpc_dictionary_get_string(r, "FINCH_MULTI_TEST") ?: "(not set)");
	say("other variable", xpc_dictionary_get_string(r, "FINCH_MULTI_PLAIN") ?: "(not set)");
	xpc_release(r);
	pa = pid_of(a1, "info");
	say_bool("uuid: own process", pa > 0 && pa != p);
	say_bool("same uuid: same process", pid_of(a2, "info") == pa);
	pb = pid_of(b1, "info");
	say_bool("other uuid: other process", pb > 0 && pb != pa && pb != p);
	ps = pid_of(s1, "info");
	say_bool("one-shot: own process", ps > 0 && ps != pa && ps != pb && ps != p);
	say_bool("joined by its uuid", pid_of(s2, "info") == ps);
	r = ask(b1, "info");
	const uint8_t *uuid = xpc_dictionary_get_uuid(r, "instance");
	say_bool("service knows its uuid", uuid != NULL && uuid_compare(uuid, b) == 0);
	xpc_release(r);
	xpc_connection_get_instance(b1->c, got);
	say_bool("connection knows it", uuid_compare(got, b) == 0);
	k = open_service(PLAIN, INSTANCE, a, NULL);
	say_reason("uuid without _MultipleInstances", k);

	xpc_session_t session = xpc_session_create_xpc_service(PLAIN, NULL, XPC_SESSION_CREATE_NONE, NULL);
	xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0);
	r = session ? xpc_session_send_message_with_reply_sync(session, m, NULL) : NULL;
	say_bool("session with a service", r != NULL && xpc_dictionary_get_int64(r, "pid") > 0);
	if (session) xpc_session_cancel(session);
}

static void
say_boot(const char *what, struct client *k, const char *op)
{
	xpc_object_t r = ask(k, op);
	const char *s;

	if (xpc_get_type(r) != XPC_TYPE_DICTIONARY) {
		say(what, kind(r));
		return;
	}
	s = xpc_dictionary_get_string(r, "boot-string");
	printf("%s: %lld entries, string %s\n", what, xpc_dictionary_get_value(r, "boot-count") ?
	    xpc_dictionary_get_int64(r, "boot-count") : -1, s ? s : "(none)");
	xpc_release(r);
}

static void
bootstraps(void)
{
	uuid_t a, b, none = { 0 };
	xpc_object_t boot = xpc_dictionary_create(NULL, NULL, 0), boot2 = xpc_dictionary_create(NULL, NULL, 0), r;
	mach_port_t port;
	int fds[2];
	char c = 0;
	struct { mach_msg_header_t h; mach_msg_trailer_t t; } m;

	uuid_generate(a); uuid_generate(b);
	pipe(fds);
	mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port);
	mach_port_insert_right(mach_task_self(), port, port, MACH_MSG_TYPE_MAKE_SEND);
	xpc_dictionary_set_string(boot, "string", "one");
	xpc_dictionary_set_fd(boot, "fd", fds[1]);
	xpc_dictionary_set_mach_send(boot, "port", port);
	xpc_dictionary_set_string(boot2, "string", "two");

	say_boot("no bootstrap", open_service(PLAIN, SHARED, none, NULL), "info");
	struct client *k = open_service(APP, ONESHOT, a, boot), *k2;
	say_boot("bootstrap", k, "info");
	r = ask(k, "info");
	say_bool("its descriptor", xpc_dictionary_get_bool(r, "boot-fd") && read(fds[0], &c, 1) == 1 && c == 'x');
	say_bool("its port", xpc_dictionary_get_bool(r, "boot-port") && mach_msg(&m.h, MACH_RCV_MSG | MACH_RCV_TIMEOUT, 0,
	    sizeof(m), port, 1000, MACH_PORT_NULL) == MACH_MSG_SUCCESS && m.h.msgh_id == 77);
	xpc_release(r);
	say_boot("another instance", open_service(APP, ONESHOT, b, boot2), "info");
	k2 = open_service(APP, INSTANCE, a, boot2);
	say_boot("replaced by a second connection", k2, "info");
	say_boot("as the first one sees it", k, "info");
}

/* What became of one request the service died of or dropped. */
static void
say_death(const char *what, struct client *k, const char *op, int events)
{
	xpc_object_t r = ask(k, op);

	printf("%s: %s, %d interrupted, %d invalid events\n", what, kind(r), settled(&k->interrupted, events), k->invalid);
	xpc_release(r);
}

static void
deaths(void)
{
	uuid_t a, s, none = { 0 };
	struct client *plain, *plain2, *inst, *once, *k;
	pid_t p, pa, ps, now;

	uuid_generate(a); uuid_generate(s);
	plain = open_service(APP, SHARED, none, NULL);
	plain2 = open_service(APP, SHARED, none, NULL);
	inst = open_service(APP, INSTANCE, a, NULL);
	once = open_service(APP, ONESHOT, s, NULL);
	p = pid_of(plain, "info"); pid_of(plain2, "info");
	pa = pid_of(inst, "info"); ps = pid_of(once, "info");
	say_death("request dropped", plain, "drop", 0);
	say_bool("service still there", pid_of(plain, "info") == p);
	say_death("service killed", plain, "die", 1);
	say_death("instance exits", inst, "exit", 1);
	say_death("one-shot killed", once, "die", 1);
	printf("other connection: %d interrupted event\n", settled(&plain2->interrupted, 1));
	say_bool("instance not disturbed by the others", kill(p, 0) != 0 && kill(pa, 0) != 0 && kill(ps, 0) != 0);
	say_death("one-shot again", once, "info", 1);
	say_bool("invalid now", settled(&once->invalid, 1) == 1);
	k = open_service(APP, ONESHOT, s, NULL);
	now = pid_of(k, "info");
	say_bool("its uuid again: new process", now > 0 && now != ps);
	now = pid_of(plain, "info");
	say_bool("service started again", now > 0 && now != p);
	say_bool("for the other connection too", pid_of(plain2, "info") == now);
	now = pid_of(inst, "info");
	say_bool("instance started again", now > 0 && now != pa);
}

static void
kills(void)
{
	uuid_t a, b, c;
	struct client *k;
	xpc_object_t m, r;
	char text[16] = "";
	pid_t p;
	int fds[2];

	uuid_generate(a); uuid_generate(b); uuid_generate(c);
	k = open_service(APP, ONESHOT, a, NULL);
	xpc_connection_kill(k->c, SIGKILL);   /* nothing to kill yet */
	p = pid_of(k, "hold");
	say_bool("kill before it runs does nothing", p > 0 && k->interrupted + k->invalid == 0);
	xpc_connection_cancel(k->c);
	say_reason("canceled", k);
	xpc_connection_kill(k->c, SIGKILL);
	say_bool("kill after cancel", gone_within(p, 3));

	/* SIGTERM: the connection hears of it, and a transaction keeps the service. */
	k = open_service(APP, ONESHOT, b, NULL);
	pid_of(k, "hold");
	pipe(fds);
	m = xpc_dictionary_create(NULL, NULL, 0);
	xpc_dictionary_set_string(m, "op", "notify");
	xpc_dictionary_set_fd(m, "fd", fds[1]);
	r = xpc_connection_send_message_with_reply_sync(k->c, m);
	p = (pid_t)xpc_dictionary_get_int64(r, "pid");
	say_bool("a service ignores SIGTERM, and is told in another way", xpc_dictionary_get_bool(r, "term-ignored"));
	xpc_connection_kill(k->c, SIGTERM);
	struct pollfd pf = { .fd = fds[0], .events = POLLIN };
	if (poll(&pf, 1, 5000) == 1) read(fds[0], text, sizeof(text) - 1);
	say("SIGTERM", text);
	say_bool("transaction keeps it", !gone_within(p, 1) && pid_of(k, "info") == p);
	xpc_connection_kill(k->c, SIGKILL);

	/* A clean exit waits for the transaction. */
	k = open_service(APP, INSTANCE, c, NULL);
	p = pid_of(k, "hold");
	say_bool("asked to exit when clean", pid_of(k, "clean") == p);
	say_bool("waits for its transaction", !gone_within(p, 1));
	say_bool("which ends", pid_of(k, "release") == p || k->interrupted > 0);
	say_bool("then it's gone", gone_within(p, 3));
}

/* A client of its own that prints its services' pids and exits. */
static int
leave(void)
{
	uuid_t none = { 0 }, a, b;

	uuid_generate(a); uuid_generate(b);
	printf("%d %d %d\n", pid_of(open_service(APP, SHARED, none, NULL), "info"),
	    pid_of(open_service(APP, INSTANCE, a, NULL), "info"), pid_of(open_service(APP, ONESHOT, b, NULL), "hold"));
	fflush(stdout);
	return 0;
}

static void
leftovers(char *self)
{
	uuid_t none = { 0 };
	posix_spawn_file_actions_t fa;
	char *args[] = { self, "leave", NULL }, text[64] = "";
	pid_t child, p[3] = { 0 }, mine = pid_of(open_service(APP, SHARED, none, NULL), "info");
	int fds[2], status;

	pipe(fds);
	posix_spawn_file_actions_init(&fa);
	posix_spawn_file_actions_adddup2(&fa, fds[1], STDOUT_FILENO);
	posix_spawn(&child, self, &fa, NULL, args, environ);
	close(fds[1]);
	for (size_t n = 0; n < sizeof(text) - 1;) {
		ssize_t got = read(fds[0], text + n, sizeof(text) - 1 - n);
		if (got <= 0) break;
		n += (size_t)got;
	}
	waitpid(child, &status, 0);
	sscanf(text, "%d %d %d", &p[0], &p[1], &p[2]);
	say_bool("another client has its own services", p[0] > 0 && p[1] > 0 && p[2] > 0 && p[0] != mine);
	say_bool("they go with it", p[0] > 0 && gone_within(p[0], 10) && gone_within(p[1], 10));
	say_bool("one with a transaction too", p[2] > 0 && gone_within(p[2], 15));
	say_bool("this client's stays", kill(mine, 0) == 0);
}

/* A connection from an endpoint: it hears it was interrupted when the other end goes,
 * and works again for as long as the listener is there. */
static void
endpoints(void)
{
	static _Atomic int peers, closed;
	static _Atomic bool refuse;
	xpc_connection_t l = xpc_connection_create(NULL, NULL);
	struct client *k = calloc(1, sizeof(*k)), *late = calloc(1, sizeof(*late));

	xpc_connection_set_event_handler(l, ^(xpc_object_t p) {
		if (xpc_get_type(p) != XPC_TYPE_CONNECTION) return;
		xpc_connection_t peer = (xpc_connection_t)xpc_retain(p);
		peers++;
		xpc_connection_set_event_handler(peer, ^(xpc_object_t e) {
			if (e == XPC_ERROR_CONNECTION_INVALID) closed++;
			if (xpc_get_type(e) != XPC_TYPE_DICTIONARY) return;
			if (strcmp(xpc_dictionary_get_string(e, "op"), "cancel") == 0) {
				xpc_connection_cancel(peer);
				return;
			}
			xpc_object_t r = xpc_dictionary_create_reply(e);
			xpc_connection_send_message(peer, r);
			xpc_release(r);
		});
		xpc_connection_resume(peer);
		if (refuse) xpc_connection_cancel(peer);
	});
	xpc_connection_resume(l);
	xpc_endpoint_t endpoint = xpc_endpoint_create(l);
	k->c = xpc_connection_create_from_endpoint(endpoint);
	late->c = xpc_connection_create_from_endpoint(endpoint);
	for (struct client *each = k; each != NULL; each = each == k ? late : NULL) {
		xpc_connection_set_event_handler(each->c, ^(xpc_object_t e) {
			if (e == XPC_ERROR_CONNECTION_INTERRUPTED) each->interrupted++;
			if (e == XPC_ERROR_CONNECTION_INVALID) each->invalid++;
		});
	}
	xpc_connection_resume(k->c);
	usleep(200000);
	printf("endpoint: %d peers before the first message\n", peers);
	say("a message", kind(ask(k, "hello")));
	say_death("peer cancels", k, "cancel", 1);
	say_death("then", k, "hello", 1);
	refuse = true;
	say_death("cancels again", k, "cancel", 2);
	say_death("listener refuses", k, "hello", 3);
	refuse = false;
	say_death("and accepts", k, "hello", 3);
	printf("%d peers, %d closed\n", peers, settled(&closed, 3));
	xpc_connection_cancel(l);
	printf("listener canceled: %d closed, ", settled(&closed, 4));
	printf("%d interrupted, %d invalid events\n", settled(&k->interrupted, 4), k->invalid);
	say("a message", kind(ask(k, "hello")));
	printf("%d interrupted, %d invalid events\n", k->interrupted, settled(&k->invalid, 1));
	xpc_connection_resume(late->c);
	printf("resumed too late: %d interrupted, %d invalid events\n", late->interrupted, settled(&late->invalid, 1));
}

int
main(int argc, char *argv[])
{
	char self[PATH_MAX], real[PATH_MAX];
	uint32_t size = sizeof(self);

	if (getenv("__XPC_FINCH_MULTI_TEST") == NULL) {
		/* launchd takes them from the environment the client started with. */
		setenv("__XPC_FINCH_MULTI_TEST", "passed on", 1);
		setenv("FINCH_MULTI_PLAIN", "not passed on", 1);
		execv(argv[0], argv);
	}
	setvbuf(stdout, NULL, _IOLBF, 0);
	if (argc > 1 && strcmp(argv[1], "leave") == 0) {
		return leave();
	}
	printf("libxpc: %s\n", ({ Dl_info i; dladdr((void *)xpc_connection_create, &i) ? i.dli_fname : "?"; }));
	_NSGetExecutablePath(self, &size);
	realpath(self, real);
	strlcpy(dir, real, sizeof(dir));
	*strstr(dir, "/FinchXPCMulti.app/") = '\0';
	finding();
	instances();
	bootstraps();
	deaths();
	kills();
	leftovers(real);
	endpoints();
	return 0;
}
