/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * finch-init's XPC services (userland/finch-init/services.c) on the host: this
 * process is the bootstrap server and job manager, and starts clients linked with
 * Finch's libxpc in its own bootstrap namespace, so nothing reaches launchd.
 *
 *   service-test DIR [PROGRAM...]   DIR has FinchXPCMulti.app (userland/tests/apps)
 *   service-test hostile DIR        the client that sends finch-init bad requests
 *
 * First the policy functions, then finch-xpc-multi-test (its output goes to
 * DIR/multi.out, for the caller to compare with Apple's), the hostile client, and
 * idle exits. At the end no job, process, port or descriptor may be left.
 */
#include <dirent.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <mach/mach.h>
#include <pthread.h>
#include <servers/bootstrap.h>
#include <signal.h>
#include <spawn.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>
#include <uuid/uuid.h>
#include <xpc/xpc.h>

#include "../../finch-init/jobs.h"
#include "../../finch-init/services.h"
#include "../../tests/xpc-multi.h"

typedef struct xpc_pipe_s *xpc_pipe_t;
xpc_pipe_t xpc_pipe_create_from_port(mach_port_t port, uint64_t flags);
int xpc_pipe_routine(xpc_pipe_t pipe, xpc_object_t message, xpc_object_t *reply);
xpc_object_t xpc_mach_recv_create(mach_port_t port);

extern char **environ;
static int checks, failures;
#define CHECK(cond) do { checks++; if (!(cond)) { failures++; \
	printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); fflush(stdout); } } while (0)

#pragma mark - Policy

static void
policy(void)
{
	char container[PATH_MAX], code[PATH_MAX], own[PATH_MAX];
	bool (^no)(const char *) = ^bool(const char *c) { (void)c; return false; };
	bool (^outer)(const char *) = ^bool(const char *c) { return strcmp(c, "/L/F.framework/Versions/A/") == 0; };
	const char *app = "/Applications/A.app/Contents/MacOS/A";

	CHECK(xpc_service_layout("/L/F.framework/Versions/A/XPCServices/S.xpc", container, code, PATH_MAX));
	CHECK(strcmp(container, "/L/F.framework/Versions/A") == 0 && strcmp(code, "/L/F.framework/Versions/A/") == 0);
	CHECK(xpc_service_layout("/A.app/Contents/XPCServices/S.xpc", container, code, PATH_MAX));
	CHECK(strcmp(code, "/A.app/Contents/MacOS/") == 0);
	const char *bad[] = { "", "/", "/S.xpc", "/XPCServices/S.xpc", "XPCServices/S.xpc", "/A/XPCServices/.xpc", "/A/XPCServices/S",
	    "/A/XPCServices/D/S.xpc", "/A/NotXPCServices/S.xpc", "/A/XPCServices/S.xpc/" };
	for (size_t i = 0; i < sizeof(bad) / sizeof(bad[0]); i++) {
		CHECK(!xpc_service_layout(bad[i], container, code, PATH_MAX));
	}
	CHECK(!xpc_service_layout("/A.app/Contents/XPCServices/S.xpc", container, code, 16));

	CHECK(xpc_service_own_bundle(app, own, PATH_MAX) && strcmp(own, "/Applications/A.app/") == 0);
	CHECK(xpc_service_own_bundle("/A.app/Contents/XPCServices/S.xpc/Contents/MacOS/S", own, PATH_MAX) && strcmp(own, "/A.app/") == 0);
	CHECK(xpc_service_own_bundle("/P.plugin/Contents/MacOS/P", own, PATH_MAX) && strcmp(own, "/P.plugin/") == 0);
	CHECK(!xpc_service_own_bundle("/usr/bin/tool", own, PATH_MAX));

	/* its own app, frameworks in it included */
	CHECK(xpc_service_allowed(app, "/Applications/A.app/Contents/XPCServices/S.xpc", false, false, no));
	CHECK(xpc_service_allowed(app, "/Applications/A.app/Contents/XPCServices/S.xpc", true, false, no));
	CHECK(xpc_service_allowed(app, "/Applications/A.app/Contents/Frameworks/F.framework/Versions/A/XPCServices/S.xpc", true, false, no));
	/* another app's, even one whose name starts the same */
	CHECK(!xpc_service_allowed(app, "/Applications/A.app2/Contents/XPCServices/S.xpc", false, false, no));
	CHECK(!xpc_service_allowed(app, "/Applications/B.app/Contents/XPCServices/S.xpc", false, false, no));
	CHECK(!xpc_service_allowed(app, "/Applications/B.app/Contents/Frameworks/F.framework/Versions/A/XPCServices/S.xpc",
	    false, false, ^bool(const char *c) { (void)c; return true; }));
	/* the system's */
	CHECK(xpc_service_allowed("/usr/bin/tool", "/System/Library/Frameworks/W.framework/Versions/A/XPCServices/S.xpc", true, true, no));
	CHECK(!xpc_service_allowed("/usr/bin/tool", "/System/Volumes/Data/W.framework/Versions/A/XPCServices/S.xpc", false, false, no));
	/* a framework from elsewhere: only with its code loaded, and not sandboxed or set-user-ID */
	CHECK(xpc_service_allowed("/usr/bin/tool", "/L/F.framework/Versions/A/XPCServices/S.xpc", false, false, outer));
	CHECK(!xpc_service_allowed("/usr/bin/tool", "/L/F.framework/Versions/A/XPCServices/S.xpc", false, false, no));
	CHECK(!xpc_service_allowed("/usr/bin/tool", "/L/F.framework/Versions/A/XPCServices/S.xpc", true, false, outer));
	CHECK(!xpc_service_allowed("/usr/bin/tool", "/L/F.framework/Versions/A/XPCServices/S.xpc", false, true, outer));
	CHECK(!xpc_service_allowed("/usr/bin/tool", "/L/G.framework/Versions/A/XPCServices/S.xpc", false, false, outer));
	CHECK(!xpc_service_allowed(app, "/Applications/A.app/Contents/XPCServices/S.xpc", false, true, no));

	CHECK(xpc_service_env_ok("LANG", true) && !xpc_service_env_ok("PATH", true) && xpc_service_env_ok("PATH", false));
	CHECK(!xpc_service_env_ok("HOME", false) && !xpc_service_env_ok("DYLD_INSERT_LIBRARIES", false));
	CHECK(xpc_service_env_ok("__XPC_X", false) && !xpc_service_env_ok("__XPC_X", true) && !xpc_service_env_ok("__XPC_", false));
	CHECK(!xpc_service_env_ok("__XPC_DYLD_INSERT_LIBRARIES", false) && !xpc_service_env_ok("__XPC_XPC_SERVICE_NAME", false));

	int fds = 0;
	xpc_object_t boot = xpc_dictionary_create(NULL, NULL, 0), deep = xpc_dictionary_create(NULL, NULL, 0);
	CHECK(xpc_service_bootstrap_ok(boot, &fds) && fds == 0);
	xpc_dictionary_set_fd(boot, "fd", 0);
	xpc_dictionary_set_string(boot, "s", "x");
	CHECK(xpc_service_bootstrap_ok(boot, &fds) && fds == 1);
	for (int i = 0; i < 40; i++) {
		xpc_object_t outer_dict = xpc_dictionary_create(NULL, NULL, 0);
		xpc_dictionary_set_value(outer_dict, "d", deep);
		xpc_release(deep);
		deep = outer_dict;
	}
	CHECK(!xpc_service_bootstrap_ok(deep, &fds));
	xpc_object_t big = xpc_data_create(calloc(1, 70000), 70000), array = xpc_array_create(NULL, 0);
	xpc_dictionary_set_value(boot, "big", big);
	CHECK(!xpc_service_bootstrap_ok(boot, &fds));
	for (int i = 0; i < 600; i++) xpc_array_set_bool(array, XPC_ARRAY_APPEND, true);
	xpc_dictionary_set_value(boot, "big", array);
	CHECK(!xpc_service_bootstrap_ok(boot, &fds));
	CHECK(!xpc_service_bootstrap_ok(array, &fds));
}

#pragma mark - The hostile client

static int
control(xpc_object_t request, xpc_object_t *reply)
{
	mach_port_t bp;
	xpc_object_t r = NULL;
	int err;

	task_get_special_port(mach_task_self(), TASK_BOOTSTRAP_PORT, &bp);
	xpc_pipe_t pipe = xpc_pipe_create_from_port(bp, 0);
	if ((err = xpc_pipe_routine(pipe, request, &r)) != 0) {
		return -err;
	}
	err = (int)xpc_dictionary_get_int64(r, "error");
	if (reply != NULL) *reply = r; else xpc_release(r);
	xpc_release((xpc_object_t)pipe);
	mach_port_deallocate(mach_task_self(), bp);
	return err;
}

static xpc_object_t
service_request(const char *name, const char *path)
{
	xpc_object_t r = xpc_dictionary_create(NULL, NULL, 0);

	xpc_dictionary_set_string(r, "op", "xpc-service");
	if (name) xpc_dictionary_set_string(r, "name", name);
	if (path) xpc_dictionary_set_string(r, "path", path);
	return r;
}

static int
ask_for(const char *name, const char *path)
{
	xpc_object_t r = service_request(name, path);
	int err = control(r, NULL);
	xpc_release(r);
	return err;
}

static void
write_file(const char *path, const char *text)
{
	int fd = open(path, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	write(fd, text, strlen(text));
	close(fd);
}

/* This runs from <dir>/Hostile.app, whose own services it makes badly. */
static int
hostile(const char *dir)
{
	char path[PATH_MAX], info[PATH_MAX], text[2048], huge[PATH_MAX * 2];
	const char *id = "org.finch.test.multi.plain";
	mach_port_t port = MACH_PORT_NULL;
	xpc_object_t r, reply, boot;
	uuid_t uuid;
	int n;

	setvbuf(stdout, NULL, _IOLBF, 0);
	/* another app's service, and other ways to the same path */
	snprintf(path, sizeof(path), "%s/FinchXPCMulti.app/Contents/XPCServices/%s.xpc", dir, id);
	CHECK(access(path, R_OK) == 0 && ask_for(id, path) == ESRCH);
	snprintf(path, sizeof(path), "%s/Hostile.app/Contents/XPCServices/../../../FinchXPCMulti.app/Contents/XPCServices/%s.xpc", dir, id);
	CHECK(access(path, R_OK) == 0 && ask_for(id, path) == ESRCH);
	snprintf(path, sizeof(path), "%s/Hostile.app/Contents/XPCServices/link.xpc", dir);
	snprintf(info, sizeof(info), "%s/FinchXPCMulti.app/Contents/XPCServices/%s.xpc", dir, id);
	symlink(info, path);
	CHECK(access(path, R_OK) == 0 && ask_for(id, path) == ESRCH);
	/* a framework that isn't loaded */
	snprintf(path, sizeof(path), "%s/FinchXPCOuter.framework/Versions/A/XPCServices/org.finch.test.multi.outer.xpc", dir);
	CHECK(ask_for("org.finch.test.multi.outer", path) == ESRCH);
	/* no path, not a bundle, too long, other types */
	CHECK(ask_for(id, NULL) == EINVAL && ask_for(NULL, "/") == EINVAL && ask_for("", "/") == EINVAL);
	CHECK(ask_for(id, "/bin/sh") == ESRCH && ask_for(id, "") == ESRCH && ask_for(id, "/dev/null") == ESRCH);
	memset(huge, 'a', sizeof(huge));
	huge[sizeof(huge) - 1] = '\0';
	CHECK(ask_for(id, huge) == EINVAL && ask_for(huge, "/bin") == EINVAL);
	r = xpc_dictionary_create(NULL, NULL, 0);
	xpc_dictionary_set_string(r, "op", "xpc-service");
	xpc_dictionary_set_int64(r, "name", 1);
	xpc_dictionary_set_bool(r, "path", true);
	CHECK(control(r, NULL) == EINVAL);

	/* its own services, with a bad Info.plist */
#define OWN(suffix) snprintf(path, sizeof(path), "%s/Hostile.app/Contents/XPCServices/own.xpc%s", dir, suffix)
#define PLIST(body) do { snprintf(text, sizeof(text), "<plist version=\"1.0\"><dict>%s</dict></plist>", body); \
	write_file(info, text); } while (0)
	OWN("/Contents/Info.plist");
	strlcpy(info, path, sizeof(info));
	OWN("");
	CHECK(mkfifo(info, 0644) == 0 && ask_for("own", path) == ESRCH);   /* must not hang */
	unlink(info);
	CHECK(mkdir(info, 0755) == 0 && ask_for("own", path) == ESRCH);
	rmdir(info);
	symlink("/dev/zero", info);
	CHECK(ask_for("own", path) == ESRCH);
	unlink(info);
	write_file(info, "not a property list");
	CHECK(ask_for("own", path) == ESRCH);
	PLIST("<key>CFBundleIdentifier</key><string>own</string>");
	CHECK(ask_for("own", path) == ESRCH);
	PLIST("<key>CFBundleIdentifier</key><string>other</string><key>CFBundleExecutable</key><string>own</string>");
	CHECK(ask_for("own", path) == ESRCH);
	PLIST("<key>CFBundleIdentifier</key><string>own</string><key>CFBundleExecutable</key><string>../../../../../../../bin/sh</string>");
	CHECK(ask_for("own", path) == ESRCH);
	PLIST("<key>CFBundleIdentifier</key><integer>1</integer><key>CFBundleExecutable</key><array/>");
	CHECK(ask_for("own", path) == ESRCH);
	PLIST("<key>CFBundleIdentifier</key><string>own</string><key>CFBundleExecutable</key><string>own</string>"
	    "<key>XPCService</key><dict><key>ServiceType</key><string>System</string></dict>");
	CHECK(ask_for("own", path) == ESRCH);
	PLIST("<key>CFBundleIdentifier</key><string>own</string><key>CFBundleExecutable</key><string>own</string>"
	    "<key>XPCService</key><string>x</string>");
	CHECK(ask_for("own", path) == 0);

	/* a service whose program isn't there: the client hears of it */
	xpc_connection_t c = xpc_connection_create("own", NULL);
	xpc_connection_set_event_handler(c, ^(xpc_object_t e) { (void)e; });
	xpc_connection_resume(c);
	r = xpc_dictionary_create(NULL, NULL, 0);
	CHECK(xpc_connection_send_message_with_reply_sync(c, r) == XPC_ERROR_CONNECTION_INTERRUPTED);

	/* nobody finds it by name, and this process may not check it in */
	CHECK(bootstrap_look_up(bootstrap_port, "own", &port) != KERN_SUCCESS);
	CHECK(bootstrap_look_up(bootstrap_port, id, &port) != KERN_SUCCESS);
	/* this isn't a service */
	r = xpc_dictionary_create(NULL, NULL, 0);
	xpc_dictionary_set_string(r, "op", "xpc-self");
	CHECK(control(r, NULL) == ESRCH);
	/* signals: only its own services', only signals */
	xpc_dictionary_set_string(r, "op", "xpc-kill");
	xpc_dictionary_set_int64(r, "signal", SIGKILL);
	CHECK(control(r, NULL) == EINVAL);
	xpc_dictionary_set_string(r, "name", id);
	CHECK(control(r, NULL) == ESRCH);
	xpc_dictionary_set_int64(r, "signal", 0);
	CHECK(control(r, NULL) == EINVAL);
	xpc_dictionary_set_int64(r, "signal", INT64_MAX);
	CHECK(control(r, NULL) == EINVAL);
	xpc_dictionary_set_string(r, "op", "xpc-nonsense");
	CHECK(control(r, NULL) == ENOTSUP);

	/* bootstrap dictionaries: a receive right, too many descriptors, not a dictionary */
	mach_port_allocate(mach_task_self(), MACH_PORT_RIGHT_RECEIVE, &port);
	boot = xpc_dictionary_create(NULL, NULL, 0);
	xpc_object_t recv = xpc_mach_recv_create(port);
	xpc_dictionary_set_value(boot, "recv", recv);
	r = service_request("own", path);
	xpc_dictionary_set_value(r, "bootstrap", boot);
	CHECK(control(r, NULL) == EINVAL);
	boot = xpc_dictionary_create(NULL, NULL, 0);
	for (int i = 0; i < 5; i++) {
		char key[8];
		snprintf(key, sizeof(key), "%d", i);
		xpc_dictionary_set_fd(boot, key, 1);
	}
	xpc_dictionary_set_value(r, "bootstrap", boot);
	CHECK(control(r, NULL) == EINVAL);
	xpc_dictionary_set_string(r, "bootstrap", "text");
	CHECK(control(r, NULL) == EINVAL);
	/* a uuid the service doesn't take */
	uuid_generate(uuid);
	r = service_request("own", path);
	xpc_dictionary_set_uuid(r, "instance", uuid);
	CHECK(control(r, NULL) == XPC_EBADACTION);

	/* instances without end: unused ones make room, and descriptors have a limit */
	PLIST("<key>CFBundleIdentifier</key><string>own</string><key>CFBundleExecutable</key><string>own</string>"
	    "<key>XPCService</key><dict><key>_MultipleInstances</key><true/></dict>");
	for (n = 0; n < 1000; n++) {
		uuid_generate(uuid);
		r = service_request("own", path);
		xpc_dictionary_set_uuid(r, "instance", uuid);
		int err = control(r, NULL);
		xpc_release(r);
		if (err != 0) break;
	}
	CHECK(n == 1000);
	boot = xpc_dictionary_create(NULL, NULL, 0);
	for (int i = 0; i < 4; i++) xpc_dictionary_set_fd(boot, (const char *[]){ "a", "b", "c", "d" }[i], 1);
	for (n = 0; n < 100; n++) {
		uuid_generate(uuid);
		r = service_request("own", path);
		xpc_dictionary_set_uuid(r, "instance", uuid);
		xpc_dictionary_set_value(r, "bootstrap", boot);
		int err = control(r, NULL);
		xpc_release(r);
		if (err != 0) break;
	}
	CHECK(n >= 32 && n < 32 + XPC_SERVICES_PER_CLIENT / 4);   /* (making room once frees some) */
	r = xpc_dictionary_create(NULL, NULL, 0);
	xpc_dictionary_set_string(r, "op", "xpc-list");
	xpc_dictionary_set_int64(r, "pid", getpid());
	CHECK(control(r, &reply) == 0 && xpc_array_get_count(xpc_dictionary_get_value(reply, "services")) <= XPC_SERVICES_PER_CLIENT);
	printf("hostile client: %d checks, %d failed\n", checks, failures);
	return failures != 0;
}

#pragma mark - A sandboxed client

int sandbox_init_with_parameters(const char *profile, uint64_t flags, const char *const parameters[], char **error);

/* Also in Hostile.app; it may write to own.xpc, but not to the service next to it. */
static int
sandboxed(const char *dir)
{
	char profile[PATH_MAX * 2], path[PATH_MAX], own[PATH_MAX], *error = NULL;
	const char *user = "org.finch.test.multi.user";

	snprintf(path, sizeof(path), "%s/Hostile.app/Contents/XPCServices/%s.xpc", dir, user);
	snprintf(own, sizeof(own), "%s/Hostile.app/Contents/XPCServices/own.xpc", dir);
	CHECK(ask_for("own", own) == 0);
	snprintf(profile, sizeof(profile), "%s/FinchXPCOuter.framework/Versions/A/FinchXPCOuter", dir);
	CHECK(dlopen(profile, RTLD_NOW) != NULL);
	snprintf(profile, sizeof(profile), "%s/FinchXPCOuter.framework/Versions/A/XPCServices/org.finch.test.multi.outer.xpc", dir);
	CHECK(ask_for("org.finch.test.multi.outer", profile) == 0);
	char outer[PATH_MAX];
	strlcpy(outer, profile, sizeof(outer));
	snprintf(profile, sizeof(profile), "(version 1)(allow default)(deny file-write*)(allow file-write* (subpath \"%s\"))"
	    "(deny mach-lookup (xpc-service-name \"denied\"))", own);
	CHECK(sandbox_init_with_parameters(profile, 0, NULL, &error) == 0);
	CHECK(ask_for("denied", path) == EPERM);
	CHECK(ask_for(user, path) == 0);
	xpc_object_t r = xpc_dictionary_create(NULL, NULL, 0);
	xpc_dictionary_set_string(r, "op", "xpc-kill");
	xpc_dictionary_set_string(r, "name", user);
	xpc_dictionary_set_int64(r, "signal", SIGKILL);
	CHECK(control(r, NULL) == EPERM);                                /* other processes use it too */
	CHECK(ask_for("own", own) == ESRCH);                             /* it could have written it */
	CHECK(ask_for("org.finch.test.multi.outer", outer) == ESRCH);    /* loaded, but not its app's */
	printf("sandboxed client: %d checks, %d failed\n", checks, failures);
	return failures != 0;
}

#pragma mark - A service shared by the user's processes

/* Exits with 0 if its pid is `expected` (0: any), which it writes to `file`. */
static int
shared(const char *file)
{
	xpc_connection_t c = xpc_connection_create("org.finch.test.multi.user", NULL);
	pid_t pid, before = 0;
	FILE *f = fopen(file, "r");

	if (f != NULL) {
		fscanf(f, "%d", &before);
		fclose(f);
	}
	xpc_connection_set_event_handler(c, ^(xpc_object_t e) { (void)e; });
	xpc_connection_resume(c);
	xpc_object_t r = xpc_connection_send_message_with_reply_sync(c, xpc_dictionary_create(NULL, NULL, 0));
	pid = xpc_get_type(r) == XPC_TYPE_DICTIONARY ? (pid_t)xpc_dictionary_get_int64(r, "pid") : 0;
	CHECK(pid > 0 && (before == 0 || pid == before));
	if ((f = fopen(file, "w")) != NULL) {
		fprintf(f, "%d\n", pid);
		fclose(f);
	}
	return failures != 0;
}

#pragma mark - An idle client

/* Prints the pids of a one-shot instance and a plain service it lets go of, and
 * whether the one-shot is gone soon after. */
static int
idle(void)
{
	uuid_t uuid;
	xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0), r;
	xpc_connection_t c = xpc_connection_create("org.finch.test.multi.app", NULL);
	pid_t pid;

	uuid_generate(uuid);
	xpc_connection_set_oneshot_instance(c, uuid);
	xpc_connection_set_event_handler(c, ^(xpc_object_t e) { (void)e; });
	xpc_connection_resume(c);
	r = xpc_connection_send_message_with_reply_sync(c, m);
	pid = xpc_get_type(r) == XPC_TYPE_DICTIONARY ? (pid_t)xpc_dictionary_get_int64(r, "pid") : 0;
	CHECK(pid > 0);
	xpc_connection_cancel(c);
	for (int i = 0; i < 80 && kill(pid, 0) == 0; i++) usleep(100000);
	CHECK(kill(pid, 0) != 0 && errno == ESRCH);
	/* and its job with it */
	r = xpc_dictionary_create(NULL, NULL, 0);
	xpc_dictionary_set_string(r, "op", "xpc-list");
	xpc_dictionary_set_int64(r, "pid", getpid());
	usleep(500000);
	xpc_object_t reply = NULL;
	CHECK(control(r, &reply) == 0 && xpc_array_get_count(xpc_dictionary_get_value(reply, "services")) == 0);
	return failures != 0;
}

#pragma mark - The server

static dispatch_queue_t server_queue;
static struct { pid_t pid; int status; bool done; } waited;
static dispatch_semaphore_t child_done;

static void
server_log(const char *fmt, ...)
{
	va_list ap;
	va_start(ap, fmt);
	fprintf(stderr, "init: ");
	vfprintf(stderr, fmt, ap);
	fprintf(stderr, "\n");
	va_end(ap);
}

static void
reap(void)
{
	pid_t pid;
	int status;

	while ((pid = waitpid(-1, &status, WNOHANG)) > 0) {
		if (pid == waited.pid) {
			waited.status = status;
			waited.pid = 0;
			dispatch_semaphore_signal(child_done);
		} else {
			jobs_child_exited(pid, status);
		}
	}
}

/* Run a client in the server's namespace; its exit status, or -1 after `sec`. */
static int
run(mach_port_t bp, const char *output, int sec, char *const argv[])
{
	posix_spawnattr_t attr;
	posix_spawn_file_actions_t fa;
	__block int rc;

	posix_spawnattr_init(&attr);
	posix_spawnattr_setspecialport_np(&attr, bp, TASK_BOOTSTRAP_PORT);
	posix_spawn_file_actions_init(&fa);
	if (output) posix_spawn_file_actions_addopen(&fa, 1, output, O_WRONLY | O_CREAT | O_TRUNC, 0644);
	dispatch_sync(server_queue, ^{ rc = posix_spawn(&waited.pid, argv[0], &fa, &attr, argv, environ); });
	posix_spawnattr_destroy(&attr);
	posix_spawn_file_actions_destroy(&fa);
	if (rc != 0) {
		printf("can't run %s: %s\n", argv[0], strerror(rc));
		return -1;
	}
	if (dispatch_semaphore_wait(child_done, dispatch_time(DISPATCH_TIME_NOW, sec * (int64_t)NSEC_PER_SEC)) != 0) {
		printf("%s: timed out\n", argv[0]);
		dispatch_sync(server_queue, ^{ if (waited.pid > 0) kill(waited.pid, SIGKILL); });
		dispatch_semaphore_wait(child_done, DISPATCH_TIME_FOREVER);
		return -1;
	}
	return waited.status;
}

static int
count_jobs(void)
{
	__block int n = 0;
	dispatch_sync(server_queue, ^{ for (struct job *j = jobs; j != NULL; j = j->next) n++; });
	return n;
}

static bool
have_running_job(void)
{
	__block bool running;
	dispatch_sync(server_queue, ^{ running = jobs != NULL && jobs->pid > 0; });
	return running;
}

static unsigned
count_ports(void)
{
	mach_port_name_array_t names;
	mach_port_type_array_t types;
	mach_msg_type_number_t n = 0, nt = 0;

	mach_port_names(mach_task_self(), &names, &n, &types, &nt);
	vm_deallocate(mach_task_self(), (vm_address_t)names, n * sizeof(*names));
	vm_deallocate(mach_task_self(), (vm_address_t)types, nt * sizeof(*types));
	return n;
}

static int
count_fds(void)
{
	int n = 0;
	for (int fd = 0; fd < 1024; fd++) n += fcntl(fd, F_GETFD) != -1;
	return n;
}

/* Is any child left, a zombie included? (Without reaping it.) */
static bool
have_children(void)
{
	siginfo_t info;
	return waitid(P_ALL, 0, &info, WEXITED | WNOHANG | WNOWAIT) == 0;
}

/* A worker thread or two may come and go; a leak per service would be many more. */
#define SLACK 3

/* Wait for every job to go, then compare ports and descriptors with before. */
static void
settle(const char *what, unsigned ports, int fds)
{
	for (int i = 0; i < 300 && (count_jobs() > 0 || have_children() || count_ports() > ports); i++) usleep(100000);
	CHECK(count_jobs() == 0);
	CHECK(count_ports() <= ports + SLACK);
	CHECK(count_fds() <= fds);
	printf("after %s: %d jobs, %d more ports, %d more descriptors\n", what, count_jobs(),
	    (int)count_ports() - (int)ports, count_fds() - fds);
	CHECK(!have_children());
}

int
main(int argc, char *argv[])
{
	char client[PATH_MAX], output[PATH_MAX], bad[PATH_MAX];
	mach_port_t bp;
	int status;

	if (argc == 3 && strcmp(argv[1], "hostile") == 0) return hostile(argv[2]);
	if (argc == 3 && strcmp(argv[1], "sandboxed") == 0) return sandboxed(argv[2]);
	if (argc == 3 && strcmp(argv[1], "shared") == 0) return shared(argv[2]);
	if (argc == 2 && strcmp(argv[1], "idle") == 0) return idle();
	if (argc != 2) return 2;
	setvbuf(stdout, NULL, _IOLBF, 0);
	policy();

	server_queue = dispatch_queue_create("service-test", DISPATCH_QUEUE_SERIAL);
	child_done = dispatch_semaphore_create(0);
	dispatch_source_t child = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGCHLD, 0, server_queue);
	dispatch_source_set_event_handler(child, ^{ reap(); });
	dispatch_resume(child);
	bp = jobs_init(server_queue, server_log);
	CHECK(MACH_PORT_VALID(bp));
	snprintf(client, sizeof(client), "%s/FinchXPCMulti.app/Contents/MacOS/FinchXPCMulti", argv[1]);
	snprintf(output, sizeof(output), "%s/multi.out", argv[1]);
	snprintf(bad, sizeof(bad), "%s/Hostile.app/Contents/MacOS/hostile", argv[1]);

	/* (the first client brings what stays: the account database, dispatch's threads) */
	run(bp, "/dev/null", 60, (char *[]){ client, "leave", NULL });
	sleep(7);
	unsigned ports = count_ports();
	int fds = count_fds();
	run(bp, "/dev/null", 60, (char *[]){ client, "leave", NULL });
	settle("a short client", ports, fds);
	status = run(bp, output, 180, (char *[]){ client, NULL });
	CHECK(status == 0);
	settle("finch-xpc-multi-test", ports, fds);
	status = run(bp, NULL, 120, (char *[]){ bad, "hostile", argv[1], NULL });
	CHECK(status == 0);
	settle("the hostile client", ports, fds);
	status = run(bp, NULL, 60, (char *[]){ bad, "sandboxed", argv[1], NULL });
	CHECK(status == 0);
	settle("the sandboxed client", ports, fds);
	/* Two processes in turn get the same one. Without clients it exits after half a
	 * minute, and its job goes too. */
	snprintf(output, sizeof(output), "%s/shared.pid", argv[1]);
	CHECK(run(bp, NULL, 60, (char *[]){ bad, "shared", output, NULL }) == 0);
	CHECK(run(bp, NULL, 60, (char *[]){ bad, "shared", output, NULL }) == 0);
	CHECK(count_jobs() == 1);
	sleep(25);
	CHECK(count_jobs() == 1 && have_running_job());
	sleep(20);
	settle("the user's service", ports, fds);
	snprintf(bad, sizeof(bad), "%s/FinchXPCMulti.app/Contents/MacOS/idle", argv[1]);
	status = run(bp, NULL, 60, (char *[]){ bad, "idle", NULL });
	CHECK(status == 0);
	settle("the idle client", ports, fds);
	printf("%s: %d/%d XPC service checks passed\n", failures ? "FAILED" : "PASSED", checks - failures, checks);
	return failures != 0;
}
