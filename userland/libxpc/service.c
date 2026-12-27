/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * XPC services (.xpc bundles), both ends (docs/design/XPC.md, "XPC services").
 *
 * The client's: find the bundle that serves a name, in the places macOS looks
 * (the XPCServices folder of every bundle this process has loaded code from, and
 * what xpc_add_bundle() named), and have finch-init give a port for it. This is
 * a search, not a permission: finch-init checks the path it's given for itself
 * (userland/finch-init/services.c).
 *
 * The service's: xpc_main(), which instance it is, the client's bootstrap
 * dictionary, and leaving: when idle, or on SIGTERM.
 */

#include <crt_externs.h>
#include <dirent.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <objc/message.h>
#include <objc/runtime.h>
#include <os/lock.h>
#include <servers/bootstrap.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>

#include "internal.h"

/* How long a service with no client and no transaction stays. An instance made for
 * one use (oneshot) can never be asked for again, so it goes soon. */
#define IDLE_EXIT_SEC     30
#define ONESHOT_EXIT_SEC  2

#pragma mark - Asking finch-init

static int
_service_request(xpc_object_t req, xpc_object_t *reply)
{
	int rc = _xpc_pipe_routine_port(bootstrap_port, XPC_MSGID_PIPE_ROUTINE, req, reply, NULL);

	if (rc != 0) {
		*reply = NULL;
		return ESRCH;   /* no bootstrap server */
	}
	rc = (int)xpc_dictionary_get_int64(*reply, "error");
	if (rc != 0) {
		xpc_release(*reply);
		*reply = NULL;
	}
	return rc;
}

#pragma mark - Finding a service's bundle

/* A folder of .xpc bundles, or one .xpc bundle. */
struct place {
	char *path;
	bool is_service;
	bool listed;                /* a folder: `ids` and `paths` are filled in */
	size_t count;
	char **ids, **paths;
	struct place *next;
};

static os_unfair_lock places_lock = OS_UNFAIR_LOCK_INIT;
static struct place *places;

static void
_place_add(const char *path, bool is_service)
{
	struct place **pp, *p;

	os_unfair_lock_lock(&places_lock);
	for (pp = &places; *pp != NULL; pp = &(*pp)->next) {
		if ((*pp)->is_service == is_service && strcmp((*pp)->path, path) == 0) {
			os_unfair_lock_unlock(&places_lock);
			return;
		}
	}
	p = calloc(1, sizeof(*p));
	p->path = strdup(path);
	p->is_service = is_service;
	*pp = p;   /* last: the main executable's own bundle stays first */
	os_unfair_lock_unlock(&places_lock);
}

/* Where the bundle whose executable is `image` keeps its services:
 * X/Contents/MacOS/x -> X/Contents/XPCServices,
 * F.framework/Versions/A/F and F.framework/F -> the same folder's XPCServices. */
XPC_INTERNAL bool
_xpc_image_services_dir(const char *image, char *dir, size_t size)
{
	const char *slash = strrchr(image, '/'), *fw, *v;
	int n;

	if (slash == NULL || image[0] != '/') {
		return false;
	}
	n = (int)(slash - image);
	if (n >= 15 && strncmp(slash - 15, "/Contents/MacOS", 15) == 0) {
		return snprintf(dir, size, "%.*s/XPCServices", n - 6, image) < (int)size;
	}
	if (n >= 10 && strncmp(slash - 10, ".framework", 10) == 0) {
		return snprintf(dir, size, "%.*s/XPCServices", n, image) < (int)size;
	}
	/* .../F.framework/Versions/<v>/F */
	for (v = slash - 1; v > image && *v != '/'; v--) {}
	fw = v - 9;   /* "/Versions" */
	if (fw - 10 > image && strncmp(fw, "/Versions/", 10) == 0 && strncmp(fw - 10, ".framework", 10) == 0) {
		return snprintf(dir, size, "%.*s/XPCServices", n, image) < (int)size;
	}
	return false;
}

/* dyld calls this for every image loaded so far, then for each new one. */
static void
_image_added(const struct mach_header *mh, intptr_t slide)
{
	char dir[PATH_MAX];
	Dl_info info;

	(void)slide;
	if (dladdr(mh, &info) != 0 && info.dli_fname != NULL && _xpc_image_services_dir(info.dli_fname, dir, sizeof(dir))) {
		_place_add(dir, false);
	}
}

/* The CFBundleIdentifier of the .xpc bundle at `path` (to free), or NULL. */
static char *
_service_bundle_id(const char *path)
{
	char plist[PATH_MAX];
	xpc_object_t info;
	const char *id = NULL;
	char *copy = NULL;

	snprintf(plist, sizeof(plist), "%s/Contents/Info.plist", path);
	info = _xpc_read_plist_file(plist);
	if (info != NULL) {
		if (xpc_get_type(info) == XPC_TYPE_DICTIONARY) {
			id = xpc_dictionary_get_string(info, "CFBundleIdentifier");
		}
		copy = id ? strdup(id) : NULL;
		xpc_release(info);
	}
	return copy;
}

static bool
_service_bundle_serves(const char *path, const char *name)
{
	char *id = _service_bundle_id(path);
	bool serves = id != NULL && strcmp(id, name) == 0;

	free(id);
	return serves;
}

/* Read every service in a folder, once. */
static void
_place_list(struct place *p)
{
	DIR *d = opendir(p->path);
	struct dirent *e;

	p->listed = true;
	if (d == NULL) {
		return;
	}
	while ((e = readdir(d)) != NULL) {
		size_t n = strlen(e->d_name);
		char path[PATH_MAX], *id;

		if (n < 5 || strcmp(e->d_name + n - 4, ".xpc") != 0 ||
		    snprintf(path, sizeof(path), "%s/%s", p->path, e->d_name) >= (int)sizeof(path) ||
		    (id = _service_bundle_id(path)) == NULL) {
			continue;
		}
		p->ids = realloc(p->ids, (p->count + 1) * sizeof(char *));
		p->paths = realloc(p->paths, (p->count + 1) * sizeof(char *));
		p->ids[p->count] = id;
		p->paths[p->count++] = strdup(path);
	}
	closedir(d);
}

/* The .xpc bundle that serves `name` (to free), or NULL. */
static char *
_service_find(const char *name)
{
	static dispatch_once_t once;
	char path[PATH_MAX], *found = NULL;

	dispatch_once(&once, ^{ _dyld_register_func_for_add_image(_image_added); });
	if (strchr(name, '/') != NULL) {
		return NULL;
	}
	os_unfair_lock_lock(&places_lock);
	/* A service's folder is nearly always named after it. */
	for (struct place *p = places; p != NULL && found == NULL; p = p->next) {
		if (p->is_service) {
			if (_service_bundle_serves(p->path, name)) found = strdup(p->path);
		} else if (snprintf(path, sizeof(path), "%s/%s.xpc", p->path, name) < (int)sizeof(path) &&
		    _service_bundle_serves(path, name)) {
			found = strdup(path);
		}
	}
	for (struct place *p = places; p != NULL && found == NULL; p = p->next) {
		if (p->is_service) continue;
		if (!p->listed) _place_list(p);
		for (size_t i = 0; i < p->count && found == NULL; i++) {
			if (strcmp(p->ids[i], name) == 0) found = strdup(p->paths[i]);
		}
	}
	os_unfair_lock_unlock(&places_lock);
	return found;
}

void xpc_add_bundle(const char *path, unsigned int flags);
void xpc_add_bundles_for_domain(xpc_object_t domain, xpc_object_t paths);
xpc_object_t xpc_copy_domain(void);
void xpc_init_services(void);

#define XPC_ADD_BUNDLE_SERVICE        2        /* `path` is an .xpc bundle, not a bundle holding some */
#define XPC_DOMAIN_PATH_SERVICE  0x1000        /* the same, in xpc_add_bundles_for_domain's values */

/* Also look for services in the bundle at `path`. finch-init still starts only those
 * in this app, in the system's frameworks, or in a bundle whose code is loaded. */
void
xpc_add_bundle(const char *path, unsigned int flags)
{
	static const char *const layouts[] = { "Contents/XPCServices", "Versions/Current/XPCServices", "XPCServices" };
	char real[PATH_MAX], dir[PATH_MAX];
	struct stat st;

	if (path == NULL || realpath(path, real) == NULL) {
		return;
	}
	if (flags & XPC_ADD_BUNDLE_SERVICE) {
		_place_add(real, true);
		return;
	}
	for (size_t i = 0; i < sizeof(layouts) / sizeof(layouts[0]); i++) {
		if (snprintf(dir, sizeof(dir), "%s/%s", real, layouts[i]) < (int)sizeof(dir) &&
		    stat(dir, &st) == 0 && S_ISDIR(st.st_mode)) {
			_place_add(dir, false);
			return;
		}
	}
}

/* The caller's own namespace of services, for xpc_add_bundles_for_domain(). */
xpc_object_t
xpc_copy_domain(void)
{
	xpc_object_t domain = xpc_dictionary_create(NULL, NULL, 0);

	xpc_dictionary_set_int64(domain, "pid", getpid());
	return domain;
}

/* `paths` is {path: flags}. Only the caller's own domain can be extended. */
void
xpc_add_bundles_for_domain(xpc_object_t domain, xpc_object_t paths)
{
	if (xpc_dictionary_get_int64(domain, "pid") != getpid()) {
		fprintf(stderr, "xpc_add_bundles_for_domain: not this process's domain\n");
		return;
	}
	xpc_dictionary_apply(paths, ^bool(const char *path, xpc_object_t value) {
		bool service = xpc_get_type(value) == XPC_TYPE_UINT64 &&
		    (xpc_uint64_get_value(value) & XPC_DOMAIN_PATH_SERVICE);
		xpc_add_bundle(path, service ? XPC_ADD_BUNDLE_SERVICE : 0);
		return true;
	});
}

/* Services are looked for when they're asked for, so there's nothing to prepare. */
void
xpc_init_services(void)
{
}

#pragma mark - A client's requests

/* What a service gets of its client's environment; finch-init filters it again. */
static xpc_object_t
_client_environment(void)
{
	static const char *const names[] = { "LANG", "PATH", "SHELL", "TMPDIR", "CFFIXED_USER_HOME",
	    "__CF_USER_TEXT_ENCODING", "FINCH_WINDOWSERVER_SOCKET" };
	xpc_object_t env = xpc_dictionary_create(NULL, NULL, 0);

	for (size_t i = 0; i < sizeof(names) / sizeof(names[0]); i++) {
		const char *value = getenv(names[i]);
		if (value != NULL) {
			xpc_dictionary_set_string(env, names[i], value);
		}
	}
	/* __XPC_NAME=value sets NAME in the service. */
	for (char **e = *_NSGetEnviron(); *e != NULL; e++) {
		char key[256];
		size_t n = strcspn(*e, "=");
		if (strncmp(*e, "__XPC_", 6) == 0 && (*e)[n] == '=' && n < sizeof(key)) {
			memcpy(key, *e, n);
			key[n] = '\0';
			xpc_dictionary_set_string(env, key, *e + n + 1);
		}
	}
	return env;
}

XPC_INTERNAL int
_xpc_service_look_up(const char *name, const uuid_t instance, bool oneshot, xpc_object_t bootstrap, mach_port_t *port)
{
	char *path = _service_find(name);
	xpc_object_t req, reply, env, send;
	int rc;

	*port = MACH_PORT_NULL;
	if (path == NULL) {
		return ESRCH;
	}
	req = xpc_dictionary_create(NULL, NULL, 0);
	xpc_dictionary_set_string(req, "op", "xpc-service");
	xpc_dictionary_set_string(req, "name", name);
	xpc_dictionary_set_string(req, "path", path);
	free(path);
	if (instance != NULL) {
		xpc_dictionary_set_uuid(req, "instance", instance);
		xpc_dictionary_set_bool(req, "oneshot", oneshot);
	}
	if (bootstrap != NULL) {
		xpc_dictionary_set_value(req, "bootstrap", bootstrap);
	}
	env = _client_environment();
	xpc_dictionary_set_value(req, "environment", env);
	xpc_release(env);
	rc = _service_request(req, &reply);
	xpc_release(req);
	if (rc != 0) {
		return rc;
	}
	send = xpc_dictionary_get_value(reply, "port");
	if (send != NULL && xpc_get_type(send) == XPC_TYPE_MACH_SEND) {
		*port = xpc_mach_send_copy_right(send);
	}
	xpc_release(reply);
	return MACH_PORT_VALID(*port) ? 0 : ESRCH;
}

XPC_INTERNAL void
_xpc_service_kill(const char *name, const uuid_t instance, int sig)
{
	xpc_object_t req = xpc_dictionary_create(NULL, NULL, 0), reply;

	xpc_dictionary_set_string(req, "op", "xpc-kill");
	xpc_dictionary_set_string(req, "name", name);
	xpc_dictionary_set_int64(req, "signal", sig);
	if (instance != NULL) {
		xpc_dictionary_set_uuid(req, "instance", instance);
	}
	if (_service_request(req, &reply) == 0) {   /* no process to signal isn't an error */
		xpc_release(reply);
	}
	xpc_release(req);
}

#pragma mark - The service's end

/* What finch-init knows of this process as an XPC service (to release), or NULL if
 * it isn't one: {name, host, instance?, oneshot, bootstrap}. */
static xpc_object_t
_copy_self(void)
{
	xpc_object_t req, reply = NULL;

	if (getenv("XPC_SERVICE_NAME") == NULL) {
		return NULL;
	}
	req = xpc_dictionary_create(NULL, NULL, 0);
	xpc_dictionary_set_string(req, "op", "xpc-self");
	_service_request(req, &reply);
	xpc_release(req);
	return reply;
}

xpc_object_t xpc_copy_bootstrap(void);
bool xpc_get_instance(uuid_t instance);

/* The dictionary the client last gave xpc_connection_set_bootstrap(), an empty one if
 * it gave none, or NULL if this isn't an XPC service. */
xpc_object_t
xpc_copy_bootstrap(void)
{
	xpc_object_t self = _copy_self(), bootstrap = NULL;

	if (self != NULL) {
		bootstrap = xpc_dictionary_get_value(self, "bootstrap");
		bootstrap = bootstrap ? xpc_retain(bootstrap) : xpc_dictionary_create(NULL, NULL, 0);
		xpc_release(self);
	}
	return bootstrap;
}

/* Which instance of its service this process is; false if it's the only one. */
bool
xpc_get_instance(uuid_t instance)
{
	xpc_object_t self = _copy_self();
	const uint8_t *uuid = self ? xpc_dictionary_get_uuid(self, "instance") : NULL;
	bool found = uuid != NULL;

	if (found) {
		uuid_copy(instance, uuid);
	}
	if (self != NULL) {
		xpc_release(self);
	}
	return found;
}

static struct {
	os_unfair_lock lock;
	bool running;               /* this process is in xpc_main() */
	xpc_connection_t listener;
	int idle_sec;
	unsigned npeers;
	uint64_t generation;        /* changes when a peer comes, so an older idle timer is void */
} service = { .lock = OS_UNFAIR_LOCK_INIT };

/* On the listener's queue, where new clients are received: none can be in between. */
static void
_idle_exit(uint64_t generation)
{
	mach_port_status_t status = { 0 };
	mach_msg_type_number_t n = MACH_PORT_RECEIVE_STATUS_COUNT;
	mach_port_t port = _xpc_connection_receive_port(service.listener);
	bool idle;

	os_unfair_lock_lock(&service.lock);
	idle = service.npeers == 0 && service.generation == generation;
	os_unfair_lock_unlock(&service.lock);
	if (!idle || _xpc_transaction_any()) {
		return;   /* the last of them to go starts another timer */
	}
	if (MACH_PORT_VALID(port) && mach_port_get_attributes(mach_task_self(), port, MACH_PORT_RECEIVE_STATUS,
	        (mach_port_info_t)&status, &n) == KERN_SUCCESS && status.mps_msgcount > 0) {
		return;   /* a client is waiting to be received */
	}
	/* One that comes from here on stays queued: the port goes back to finch-init
	 * with it, which starts the service again. */
	_exit(0);
}

/* A peer or transaction ended. If that was the last, leave in a while. */
XPC_INTERNAL void
_xpc_service_maybe_idle(void)
{
	uint64_t generation;
	bool idle;

	os_unfair_lock_lock(&service.lock);
	idle = service.running && service.npeers == 0;
	generation = service.generation;
	os_unfair_lock_unlock(&service.lock);
	if (idle && !_xpc_transaction_any()) {
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, service.idle_sec * (int64_t)NSEC_PER_SEC),
		    _xpc_connection_queue(service.listener), ^{ _idle_exit(generation); });
	}
}

XPC_INTERNAL bool
_xpc_service_is_listener(xpc_connection_t listener)
{
	return service.running && service.listener == listener;
}

XPC_INTERNAL void
_xpc_service_peer_came(void)
{
	os_unfair_lock_lock(&service.lock);
	service.npeers++;
	service.generation++;
	os_unfair_lock_unlock(&service.lock);
}

XPC_INTERNAL void
_xpc_service_peer_went(void)
{
	os_unfair_lock_lock(&service.lock);
	service.npeers--;
	os_unfair_lock_unlock(&service.lock);
	_xpc_service_maybe_idle();
}

static void __attribute__((noreturn))
_misconfigured(const char *why)
{
	fprintf(stderr, "XPC service %s: configuration error: %s\n", getenv("XPC_SERVICE_NAME"), why);
	abort();
}

/* Serve on the run loop the bundle's XPCService RunLoopType names. */
static void __attribute__((noreturn))
_run_main_loop(void)
{
	xpc_object_t info, dict;
	const char *type = NULL;
	char exe[PATH_MAX], real[PATH_MAX], plist[PATH_MAX], *macos;
	uint32_t size = sizeof(exe);

	info = NULL;
	if (_NSGetExecutablePath(exe, &size) == 0 && realpath(exe, real) != NULL &&
	    (macos = strrchr(real, '/')) != NULL && macos - real >= 15 && strncmp(macos - 15, "/Contents/MacOS", 15) == 0) {
		snprintf(plist, sizeof(plist), "%.*s/Info.plist", (int)(macos - 6 - real), real);
		info = _xpc_read_plist_file(plist);
	}
	if (info != NULL && xpc_get_type(info) == XPC_TYPE_DICTIONARY &&
	    (dict = xpc_dictionary_get_value(info, "XPCService")) != NULL && xpc_get_type(dict) == XPC_TYPE_DICTIONARY) {
		type = xpc_dictionary_get_string(dict, "RunLoopType");
	}
	if (type == NULL || strcmp(type, "dispatch_main") == 0) {
		dispatch_main();
	}
	if (strcmp(type, "NSRunLoop") == 0) {
		Class cls = objc_getClass("NSRunLoop");
		if (cls == Nil) {
			_misconfigured("RunLoopType is NSRunLoop, but Foundation isn't loaded");
		}
		for (;;) {
			id loop = ((id (*)(Class, SEL))objc_msgSend)(cls, sel_registerName("currentRunLoop"));
			((void (*)(id, SEL))objc_msgSend)(loop, sel_registerName("run"));
		}
	}
	if (strcmp(type, "NSApplicationMain") == 0 || strcmp(type, "_NSApplicationMain") == 0) {
		int (*app_main)(int, const char **) = dlsym(RTLD_DEFAULT, "NSApplicationMain");
		if (app_main == NULL) {
			_misconfigured("RunLoopType is NSApplicationMain, but AppKit isn't loaded");
		}
		exit(app_main(*_NSGetArgc(), (const char **)*_NSGetArgv()));
	}
	_misconfigured("unknown RunLoopType");
}

/* The dispatch source does the work; this only replaces the default action (and, unlike
 * SIG_IGN, isn't inherited by programs the service runs). */
static void
_on_sigterm(int sig)
{
	(void)sig;
}

/* Become the XPC service finch-init started this process as, and serve it forever. */
void
xpc_main(xpc_connection_handler_t handler)
{
	const char *name = getenv("XPC_SERVICE_NAME");
	xpc_object_t self = _copy_self();
	xpc_connection_t l = name ? xpc_connection_create_mach_service(name, NULL,
	    XPC_CONNECTION_MACH_SERVICE_LISTENER) : NULL;
	dispatch_source_t term;

	if (l == NULL) {
		fprintf(stderr, "xpc_main: no service to check in (XPC_SERVICE_NAME unset or unknown)\n");
		exit(EXIT_FAILURE);
	}
	service.listener = l;
	service.idle_sec = self != NULL && xpc_dictionary_get_bool(self, "oneshot") ? ONESHOT_EXIT_SEC : IDLE_EXIT_SEC;
	service.running = self != NULL;   /* a launchd job stays, as its plist says */
	if (self != NULL) {
		xpc_release(self);
	}
	/* On SIGTERM, tell the clients' connections and leave once nothing's left to finish. */
	sigaction(SIGTERM, &(struct sigaction){ .sa_handler = _on_sigterm, .sa_flags = SA_RESTART }, NULL);
	term = dispatch_source_create(DISPATCH_SOURCE_TYPE_SIGNAL, SIGTERM, 0,
	    dispatch_queue_create("com.apple.xpc.transaction.sigterm", DISPATCH_QUEUE_SERIAL));
	dispatch_source_set_event_handler(term, ^{
		_xpc_transaction_hold();
		_xpc_connection_terminate_peers();
		xpc_transaction_exit_clean();
		_xpc_transaction_drop();
	});
	dispatch_resume(term);

	xpc_connection_set_event_handler(l, ^(xpc_object_t peer) {
		if (xpc_get_type(peer) == XPC_TYPE_CONNECTION) {
			handler((xpc_connection_t)peer);
		}
	});
	xpc_connection_resume(l);
	_xpc_service_maybe_idle();   /* the client may be gone already */
	_run_main_loop();
}
