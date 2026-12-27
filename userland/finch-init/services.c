/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * XPC services (docs/design/XPC.md, "XPC services"). libxpc finds the .xpc bundle
 * that serves a name and asks for it here ("xpc-service"). It gets a job whose port
 * only the reply names: no look-up finds it, so another process can't reach it. The
 * job belongs to the client process, as in launchd's per-process domains:
 *
 *   - one process per service, or one per uuid if the bundle's XPCService dictionary
 *     says _MultipleInstances; a ServiceType of User shares it between the user's
 *     processes instead;
 *   - started by the first message, as the client's user, and again by the next one
 *     after it exits, except a one-shot instance, which goes with its process;
 *   - terminated when the client exits (or execs).
 *
 * The client is not trusted: its path is resolved and checked here, and what it
 * may start is a service of its own app, of the system, or of a bundle whose code
 * it has loaded. A path that isn't allowed is answered like one that doesn't exist.
 *
 * Everything runs on finch-init's serial queue.
 */

#include <errno.h>
#include <fcntl.h>
#include <libproc.h>
#include <limits.h>
#include <pwd.h>
#include <signal.h>
#include <servers/bootstrap.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <time.h>
#include <unistd.h>
#include <uuid/uuid.h>

#include "bootstrapd.h"
#include "services.h"

xpc_object_t xpc_create_from_plist(const void *data, size_t length);
xpc_object_t xpc_mach_send_create(mach_port_t port);
XPC_EXPORT XPC_TYPE(_xpc_type_mach_send);
#define XPC_TYPE_MACH_SEND (&_xpc_type_mach_send)

/* libsystem_sandbox */
extern int sandbox_check_by_audit_token(audit_token_t token, const char *operation, int type, ...);
#define SANDBOX_FILTER_NONE              0
#define SANDBOX_FILTER_PATH              1
#define SANDBOX_FILTER_XPC_SERVICE_NAME 12

#define BOOT_MAX_DEPTH      16
#define BOOT_MAX_VALUES    512
#define BOOT_MAX_BYTES   65536
#define BOOT_MAX_RIGHTS     16   /* Mach send rights and endpoints */
#define BOOT_MAX_FDS         4
#define USER_MAX_FDS       128   /* finch-init holds them, so few per user */
#define ENV_MAX_VALUES      64
#define ENV_MAX_BYTES    32768
#ifndef PROC_PIDREGIONPATHINFO2
#define PROC_PIDREGIONPATHINFO2 22   /* <sys/proc_info_private.h>: skips to the next mapped file */
#endif
#define MAX_REGIONS      50000   /* of a client's address space looked at */

/* A process that uses XPC services; or, with pid 0, a user, for ServiceType User. */
struct client {
	pid_t pid;
	int pidversion;
	uid_t uid;
	dispatch_source_t exited;
	struct client *next;
};

/* What a job of an XPC service has besides (struct job's `service`). */
struct xpc_service {
	struct client *client;      /* NULL once it's gone */
	bool has_instance, oneshot;
	uuid_t instance;
	xpc_object_t bootstrap;     /* the client's, or NULL */
	int nfds;                   /* descriptors in it */
	time_t used;                /* when it was last asked for, or exited */
	bool lingering;             /* linger()'s timer is set */
};

static struct client *clients;

#pragma mark - Policy

bool
xpc_service_layout(const char *path, char *container, char *code, size_t size)
{
	static const char folder[] = "/XPCServices";
	const char *name = strrchr(path, '/'), *base;
	size_t n;

	if (path[0] != '/' || name == NULL || strlen(name) < 6 || strcmp(name + strlen(name) - 4, ".xpc") != 0) {
		return false;
	}
	n = (size_t)(name - path);
	if (n <= sizeof(folder) - 1 || strncmp(name - (sizeof(folder) - 1), folder, sizeof(folder) - 1) != 0) {
		return false;
	}
	n -= sizeof(folder) - 1;
	if (n + sizeof("/MacOS/") > size) {
		return false;
	}
	snprintf(container, size, "%.*s", (int)n, path);
	base = strrchr(container, '/');
	/* A framework's code is next to XPCServices, another bundle's in Contents/MacOS. */
	snprintf(code, size, "%s%s", container, strcmp(base, "/Contents") == 0 ? "/MacOS/" : "/");
	return true;
}

bool
xpc_service_own_bundle(const char *executable, char *bundle, size_t size)
{
	const char *end;
	size_t n;

	if ((end = strstr(executable, ".app/Contents/")) != NULL) {
		n = (size_t)(end - executable) + 5;
	} else if ((end = strstr(executable, "/Contents/MacOS/")) != NULL) {
		n = (size_t)(end - executable) + 1;
	} else {
		return false;
	}
	return n < size && snprintf(bundle, size, "%.*s", (int)n, executable) > 1;
}

static bool
starts_with(const char *s, const char *prefix)
{
	return strncmp(s, prefix, strlen(prefix)) == 0;
}

bool
xpc_service_allowed(const char *executable, const char *path, bool sandboxed, bool setuid,
    bool (^loaded)(const char *code))
{
	char container[PATH_MAX], code[PATH_MAX], own[PATH_MAX];

	if (!xpc_service_layout(path, container, code, sizeof(container))) {
		return false;
	}
	/* Only root changes these, and any process may run them. */
	if (starts_with(path, "/System/Library/")) {
		return true;
	}
	/* A set-user-ID program doesn't vouch for anything else. */
	if (setuid) {
		return false;
	}
	if (xpc_service_own_bundle(executable, own, sizeof(own)) && starts_with(path, own)) {
		return true;
	}
	/* A framework or plug-in from elsewhere, whose code already runs in the client.
	 * Not one out of another app, and not for a sandboxed client: the service
	 * wouldn't have its sandbox. */
	return !sandboxed && strstr(path, ".app/") == NULL && loaded(code);
}

/* Counts what's in a value. False once there's too much, or something else than
 * data and rights: a receive right, for one, can't be passed on twice. */
static bool
boot_value_ok(xpc_object_t v, int depth, size_t *values, size_t *bytes, int *rights, int *fds)
{
	xpc_type_t t = xpc_get_type(v);
	__block bool ok = true;

	if (depth > BOOT_MAX_DEPTH || ++*values > BOOT_MAX_VALUES) {
		return false;
	}
	if (t == XPC_TYPE_DICTIONARY) {
		return xpc_dictionary_apply(v, ^bool(const char *key, xpc_object_t value) {
			*bytes += strlen(key);
			ok = boot_value_ok(value, depth + 1, values, bytes, rights, fds);
			return ok;
		}) && ok && *bytes <= BOOT_MAX_BYTES;
	} else if (t == XPC_TYPE_ARRAY) {
		xpc_array_apply(v, ^bool(size_t i, xpc_object_t value) {
			(void)i;
			ok = boot_value_ok(value, depth + 1, values, bytes, rights, fds);
			return ok;
		});
		return ok;
	} else if (t == XPC_TYPE_STRING) {
		*bytes += xpc_string_get_length(v);
	} else if (t == XPC_TYPE_DATA) {
		*bytes += xpc_data_get_length(v);
	} else if (t == XPC_TYPE_MACH_SEND || t == XPC_TYPE_ENDPOINT) {
		++*rights;
	} else if (t == XPC_TYPE_FD) {
		++*fds;
	} else if (t != XPC_TYPE_BOOL && t != XPC_TYPE_INT64 && t != XPC_TYPE_UINT64 && t != XPC_TYPE_DOUBLE &&
	    t != XPC_TYPE_DATE && t != XPC_TYPE_UUID && t != XPC_TYPE_NULL) {
		return false;
	}
	return *bytes <= BOOT_MAX_BYTES && *rights <= BOOT_MAX_RIGHTS && *fds <= BOOT_MAX_FDS;
}

bool
xpc_service_bootstrap_ok(xpc_object_t boot, int *nfds)
{
	size_t values = 0, bytes = 0;
	int rights = 0;

	*nfds = 0;
	return xpc_get_type(boot) == XPC_TYPE_DICTIONARY &&
	    boot_value_ok(boot, 0, &values, &bytes, &rights, nfds);
}

/* A sandboxed client must not steer a service outside its sandbox by, say, its PATH
 * or home. Nobody sets a dyld variable: the service may hold more rights. */
bool
xpc_service_env_ok(const char *key, bool sandboxed)
{
	static const char *const any[] = { "LANG", "__CF_USER_TEXT_ENCODING", NULL };
	static const char *const free_client[] = { "PATH", "SHELL", "TMPDIR", "CFFIXED_USER_HOME",
	    "FINCH_WINDOWSERVER_SOCKET", NULL };

	for (size_t i = 0; any[i] != NULL; i++) {
		if (strcmp(key, any[i]) == 0) return true;
	}
	if (sandboxed) {
		return false;
	}
	for (size_t i = 0; free_client[i] != NULL; i++) {
		if (strcmp(key, free_client[i]) == 0) return true;
	}
	/* __XPC_NAME asks for NAME, for debugging. */
	return starts_with(key, "__XPC_") && key[6] != '\0' && strchr(key, '=') == NULL &&
	    !starts_with(key + 6, "DYLD_") && !starts_with(key + 6, "XPC_");
}

#pragma mark - Clients

static void
client_free(struct client *c)
{
	if (c->exited != NULL) {
		dispatch_source_cancel(c->exited);
		dispatch_release(c->exited);
	}
	free(c);
}

/* The next job of `c`'s after `j` (NULL: the first). */
static struct job *
next_job(const struct client *c, struct job *j)
{
	for (j = j ? j->next : jobs; j != NULL; j = j->next) {
		if (j->service != NULL && j->service->client == c) return j;
	}
	return NULL;
}

/* The client process is gone: so are its services. */
static void
client_gone(struct client *c)
{
	struct job *j;

	for (struct client **pp = &clients; *pp != NULL; pp = &(*pp)->next) {
		if (*pp == c) {
			*pp = c->next;
			break;
		}
	}
	while ((j = next_job(c, NULL)) != NULL) {
		job_remove(j);
	}
	client_free(c);
}

static struct client *
client_find(pid_t pid, int pidversion, uid_t uid)
{
	for (struct client *c = clients; c != NULL; c = c->next) {
		if (c->pid == pid && c->pidversion == pidversion && (pid != 0 || c->uid == uid)) return c;
	}
	return NULL;
}

static struct client *
client_get(pid_t pid, int pidversion, uid_t uid)
{
	struct client *c = client_find(pid, pidversion, uid);

	if (c != NULL || (c = calloc(1, sizeof(*c))) == NULL) {
		return c;
	}
	c->pid = pid;
	c->pidversion = pidversion;
	c->uid = uid;
	if (pid != 0) {
		c->exited = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)pid,
		    DISPATCH_PROC_EXIT | DISPATCH_PROC_EXEC, queue);
		if (c->exited == NULL) {
			free(c);
			return NULL;
		}
		/* (canceled on this queue, so it never runs with `c` freed) */
		dispatch_source_set_event_handler(c->exited, ^{ client_gone(c); });
		dispatch_resume(c->exited);
	}
	c->next = clients;
	clients = c;
	return c;
}

#pragma mark - Jobs

/* Forget a service that has no process and nothing to start one for. Its client's
 * libxpc looks it up again when it next sends. */
static void
collect(struct job *j)
{
	if (j->pid <= 0 && !j->start_pending && bootstrapd_idle(j)) {
		job_remove(j);
	}
}

static void
linger(struct job *j)
{
	uint64_t serial = j->serial;

	if (j->service->lingering) {
		return;
	}
	j->service->lingering = true;
	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (XPC_SERVICE_LINGER_SEC + 1) * NSEC_PER_SEC), queue, ^{
		struct job *k = job_find_serial(serial);
		if (k == NULL) {
			return;
		}
		k->service->lingering = false;
		if (k->pid > 0) {
			return;   /* its exit sets the timer again */
		}
		if (time(NULL) - k->service->used >= XPC_SERVICE_LINGER_SEC) {
			collect(k);
		}
		if ((k = job_find_serial(serial)) != NULL) {
			linger(k);   /* asked for since, or waiting to start */
		}
	});
}

/* A one-shot instance's process exited. Clients that came too late for it, whose
 * messages wait on its port, get a new process; else it's over. The port may take a
 * moment to come back. */
static void
oneshot_exited(uint64_t serial, int tries)
{
	struct job *j = job_find_serial(serial);

	if (j == NULL || j->pid > 0 || j->start_pending) {
		return;
	}
	bootstrapd_take_returned();
	if (bootstrapd_idle(j)) {
		job_remove(j);
	} else if (tries > 0) {
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, 100 * NSEC_PER_MSEC), queue, ^{
			oneshot_exited(serial, tries - 1);
		});
	} else if (!bootstrapd_held(j)) {
		job_remove(j);   /* the port went elsewhere */
	}
}

void
services_exited(struct job *j)
{
	j->service->used = time(NULL);
	if (j->service->oneshot) {
		oneshot_exited(j->serial, 20);
	} else {
		linger(j);
	}
}

void
services_forget(struct job *j)
{
	struct client *c = j->service->client;

	j->service->client = NULL;
	if (j->service->bootstrap != NULL) {
		xpc_release(j->service->bootstrap);
		j->service->bootstrap = NULL;
		j->service->nfds = 0;
	}
	/* A user's client lasts as long as its services. */
	if (c != NULL && c->pid == 0 && next_job(c, NULL) == NULL) {
		client_gone(c);
	}
}

/* The property list in the regular file `path` (to release), or NULL. */
static xpc_object_t
read_plist(const char *path)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK);   /* a FIFO must not block PID 1 */
	xpc_object_t plist = NULL;
	struct stat st;
	char *buf;

	if (fd < 0) return NULL;
	if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0 && st.st_size < (1 << 20) &&
	    (buf = malloc((size_t)st.st_size)) != NULL) {
		if (read(fd, buf, (size_t)st.st_size) == st.st_size) {
			plist = xpc_create_from_plist(buf, (size_t)st.st_size);
		}
		free(buf);
	}
	close(fd);
	if (plist != NULL && xpc_get_type(plist) != XPC_TYPE_DICTIONARY) {
		xpc_release(plist);
		plist = NULL;
	}
	return plist;
}

/* Has the process a file mapped that is directly in the folder `code`? */
static bool
has_loaded(pid_t pid, const char *code)
{
	struct proc_regionwithpathinfo r;
	size_t n = strlen(code);
	uint64_t address = 0;

	for (int i = 0; i < MAX_REGIONS; i++) {
		if (proc_pidinfo(pid, PROC_PIDREGIONPATHINFO2, address, &r, sizeof(r)) != sizeof(r)) {
			return false;   /* no more */
		}
		if (strncmp(r.prp_vip.vip_path, code, n) == 0 && strchr(r.prp_vip.vip_path + n, '/') == NULL &&
		    (r.prp_prinfo.pri_protection & VM_PROT_EXECUTE)) {
			return true;
		}
		if (r.prp_prinfo.pri_size == 0 || r.prp_prinfo.pri_address + r.prp_prinfo.pri_size <= address) {
			return false;
		}
		address = r.prp_prinfo.pri_address + r.prp_prinfo.pri_size;
	}
	return false;
}

/* May a sandboxed client write any of this? Then it could have made it. */
static bool
client_can_write(const audit_token_t *token, const char *const *paths)
{
	for (; *paths != NULL; paths++) {
		if (sandbox_check_by_audit_token(*token, "file-write-data", SANDBOX_FILTER_PATH, *paths) <= 0) {
			return true;
		}
	}
	return false;
}

/* The environment a client asks for, as far as it may. */
static xpc_object_t
make_environment(xpc_object_t request, bool sandboxed)
{
	xpc_object_t asked = xpc_dictionary_get_value(request, "environment");
	xpc_object_t env = xpc_dictionary_create(NULL, NULL, 0);
	__block size_t bytes = 0, count = 0;

	if (asked != NULL && xpc_get_type(asked) == XPC_TYPE_DICTIONARY) {
		xpc_dictionary_apply(asked, ^bool(const char *key, xpc_object_t value) {
			if (xpc_get_type(value) == XPC_TYPE_STRING && xpc_service_env_ok(key, sandboxed)) {
				bytes += strlen(key) + xpc_string_get_length(value);
				if (++count > ENV_MAX_VALUES || bytes > ENV_MAX_BYTES) return false;
				xpc_dictionary_set_value(env, starts_with(key, "__XPC_") ? key + 6 : key, value);
			}
			return true;
		});
	}
	return env;
}

static struct job *
find_job(const struct client *c, const char *name, const uint8_t *instance, const char *path)
{
	for (struct job *j = c ? next_job(c, NULL) : NULL; j != NULL; j = next_job(c, j)) {
		if (strcmp(j->label, name) == 0 && j->service->has_instance == (instance != NULL) &&
		    (instance == NULL || uuid_compare(j->service->instance, instance) == 0) &&
		    (path == NULL || strcmp(j->path, path) == 0)) {
			return j;
		}
	}
	return NULL;
}

/* Room for one more service of `c`'s user, after forgetting the ones not in use. */
static bool
room_for_service(const struct client *c)
{
	int of_client = 0, of_user = 0;

	for (int pass = 0; pass < 2; pass++) {
		of_client = of_user = 0;
		for (struct job *j = jobs, *next; j != NULL; j = next) {
			next = j->next;
			if (j->service == NULL || j->service->client == NULL || j->service->client->uid != c->uid) continue;
			if (pass == 1 && j->service->client == c) {
				uint64_t serial = j->serial;
				/* (a user's client must outlive this) */
				if (c->pid != 0) collect(j);
				if (job_find_serial(serial) == NULL) continue;
			}
			of_user++;
			of_client += j->service->client == c;
		}
		if (of_client < XPC_SERVICES_PER_CLIENT && of_user < XPC_SERVICES_PER_USER) {
			return true;
		}
	}
	log_fn("pid %d: too many XPC services (%d; %d of user %u)", c->pid, of_client, of_user, c->uid);
	return false;
}

static int
user_fds(uid_t uid)
{
	int n = 0;

	for (struct job *j = jobs; j != NULL; j = j->next) {
		if (j->service != NULL && j->service->client != NULL && j->service->client->uid == uid) {
			n += j->service->nfds;
		}
	}
	return n;
}

static struct job *
make_job(struct job_domain *d, struct client *c, const char *name, const char *path, const char *program,
    const char *user, const uint8_t *instance, bool oneshot)
{
	struct job *j = job_create(d, name, program, path);

	j->user = strdup(user);
	j->cwd = strdup("/");
	j->service = calloc(1, sizeof(*j->service));
	j->service->client = c;
	j->service->oneshot = oneshot;
	if (instance != NULL) {
		j->service->has_instance = true;
		uuid_copy(j->service->instance, instance);
	}
	if (bootstrapd_declare_private(name, j) != 0) {
		job_free(j);
		return NULL;
	}
	j->nservices = 1;
	job_add(j);
	return j;
}

/* Request: {name, path, instance?, oneshot?, bootstrap?, environment?}. Reply: {port}. */
static int
start_service(struct job_domain *d, xpc_object_t request, xpc_object_t reply, const audit_token_t *token)
{
	pid_t pid = (pid_t)token->val[5];
	uid_t euid = (uid_t)token->val[1], ruid = (uid_t)token->val[3];
	const char *name = xpc_dictionary_get_string(request, "name");
	const char *path = xpc_dictionary_get_string(request, "path");
	const uint8_t *instance = xpc_dictionary_get_uuid(request, "instance");
	bool oneshot = instance != NULL && xpc_dictionary_get_bool(request, "oneshot");
	xpc_object_t boot = xpc_dictionary_get_value(request, "bootstrap");
	char executable[PROC_PIDPATHINFO_MAXSIZE], real[PATH_MAX], info_path[PATH_MAX], program[PATH_MAX];
	const char *id, *exe, *type = NULL;
	xpc_object_t info, dict, port;
	bool sandboxed, multiple = false, per_user;
	audit_token_t who = *token;
	struct passwd *pw;
	struct client *c;
	struct job *j;
	int nfds = 0, err;

	if (name == NULL || *name == '\0' || strnlen(name, sizeof(name_t)) >= sizeof(name_t) ||
	    path == NULL || strnlen(path, PATH_MAX) >= PATH_MAX) {
		return EINVAL;
	}
	if (boot != NULL && !xpc_service_bootstrap_ok(boot, &nfds)) {
		return EINVAL;
	}
	/* (by audit token: another process may have the pid by now) */
	if (pid <= 0 || proc_pidpath_audittoken(&who, executable, sizeof(executable)) <= 0) {
		return ESRCH;
	}
	sandboxed = sandbox_check_by_audit_token(*token, NULL, SANDBOX_FILTER_NONE) != 0;
	if (sandboxed && sandbox_check_by_audit_token(*token, "mach-lookup", SANDBOX_FILTER_XPC_SERVICE_NAME, name) != 0) {
		return EPERM;
	}
	if (realpath(path, real) == NULL ||
	    !xpc_service_allowed(executable, real, sandboxed, ruid != euid, ^bool(const char *code) {
		    return has_loaded(pid, code);
	    })) {
		return ESRCH;
	}
	if (snprintf(info_path, sizeof(info_path), "%s/Contents/Info.plist", real) >= (int)sizeof(info_path) ||
	    (info = read_plist(info_path)) == NULL) {
		return ESRCH;
	}
	id = xpc_dictionary_get_string(info, "CFBundleIdentifier");
	exe = xpc_dictionary_get_string(info, "CFBundleExecutable");
	dict = xpc_dictionary_get_value(info, "XPCService");
	if (dict != NULL && xpc_get_type(dict) == XPC_TYPE_DICTIONARY) {
		type = xpc_dictionary_get_string(dict, "ServiceType");
		multiple = xpc_dictionary_get_bool(dict, "_MultipleInstances");
	}
	per_user = type != NULL && strcmp(type, "User") == 0;
	err = 0;
	if (id == NULL || strcmp(id, name) != 0 || exe == NULL || *exe == '\0' || strchr(exe, '/') != NULL ||
	    snprintf(program, sizeof(program), "%s/Contents/MacOS/%s", real, exe) >= (int)sizeof(program)) {
		err = ESRCH;
	} else if (type != NULL && !per_user && strcmp(type, "Application") != 0) {
		log_fn("%s: ServiceType %s isn't supported", name, type);   /* System: run as root */
		err = ESRCH;
	} else if (instance != NULL && !multiple) {
		err = XPC_EBADACTION;
	} else if (sandboxed && client_can_write(token, (const char *const[]){ real, info_path, program, NULL })) {
		log_fn("%s: not started: its sandboxed client can write to %s", name, real);
		err = ESRCH;
	}
	xpc_release(info);
	if (err != 0) {
		return err;
	}

	/* No account, no user to run it as. (It never runs as another one.) */
	if ((pw = getpwuid(euid)) == NULL) {
		return EPERM;
	}
	c = per_user ? client_get(0, 0, euid) : client_get(pid, (int)token->val[7], euid);
	if (c == NULL) {
		return ENOMEM;
	}
	if (!per_user && proc_pidpath_audittoken(&who, executable, sizeof(executable)) <= 0) {
		if (next_job(c, NULL) == NULL) client_gone(c);   /* it exited before it was watched */
		return ESRCH;
	}
	j = find_job(c, name, instance, real);
	if (j == NULL && (!room_for_service(c) ||
	    (j = make_job(d, c, name, real, program, pw->pw_name, instance, oneshot)) == NULL)) {
		if (c->pid == 0 && next_job(c, NULL) == NULL) client_gone(c);
		return EAGAIN;
	}
	if (boot != NULL) {
		if (user_fds(euid) - j->service->nfds + nfds > USER_MAX_FDS) {
			log_fn("%s: too many descriptors in user %u's bootstrap dictionaries", name, euid);
			return EAGAIN;
		}
		xpc_retain(boot);
		if (j->service->bootstrap != NULL) xpc_release(j->service->bootstrap);
		j->service->bootstrap = boot;
		j->service->nfds = nfds;
	}
	if (j->pid <= 0) {
		/* For its next process. */
		if (j->env != NULL) xpc_release(j->env);
		j->env = make_environment(request, sandboxed);
	}
	j->service->used = time(NULL);
	linger(j);
	port = xpc_mach_send_create(bootstrapd_port(j));   /* copies the right */
	xpc_dictionary_set_value(reply, "port", port);
	xpc_release(port);
	return 0;
}

/* Request: {name, instance?, signal}: signal the process of the caller's service. */
static int
kill_service(xpc_object_t request, const audit_token_t *token)
{
	const char *name = xpc_dictionary_get_string(request, "name");
	int64_t sig = xpc_dictionary_get_int64(request, "signal");
	const uint8_t *instance = xpc_dictionary_get_uuid(request, "instance");
	struct job *j;

	if (name == NULL || sig <= 0 || sig >= NSIG) {
		return EINVAL;
	}
	j = find_job(client_find((pid_t)token->val[5], (int)token->val[7], 0), name, instance, NULL);
	if (j == NULL && (j = find_job(client_find(0, 0, (uid_t)token->val[1]), name, instance, NULL)) != NULL &&
	    sandbox_check_by_audit_token(*token, NULL, SANDBOX_FILTER_NONE) != 0) {
		return EPERM;   /* shared with the user's other processes, which its sandbox may keep it from */
	}
	if (j == NULL || j->pid <= 0) {
		return ESRCH;
	}
	return kill(j->pid, (int)sig) == 0 ? 0 : errno;
}

/* What the calling service is: {name, host?, instance?, oneshot, bootstrap?}. */
static int
describe_self(xpc_object_t reply, const audit_token_t *token)
{
	pid_t pid = (pid_t)token->val[5];

	for (struct job *j = jobs; j != NULL; j = j->next) {
		if (j->service == NULL || j->pid != pid || pid <= 0) continue;
		struct xpc_service *s = j->service;
		xpc_dictionary_set_string(reply, "name", j->label);
		if (s->client != NULL && s->client->pid != 0) {
			xpc_dictionary_set_int64(reply, "host", s->client->pid);
		}
		xpc_dictionary_set_bool(reply, "oneshot", s->oneshot);
		if (s->has_instance) xpc_dictionary_set_uuid(reply, "instance", s->instance);
		if (s->bootstrap != NULL) xpc_dictionary_set_value(reply, "bootstrap", s->bootstrap);
		return 0;
	}
	return ESRCH;
}

/* The services of the process `pid` (0: of all), for launchctl print pid/<pid>. A
 * user sees its own. */
static int
list_services(xpc_object_t request, xpc_object_t reply, uid_t euid)
{
	pid_t pid = (pid_t)xpc_dictionary_get_int64(request, "pid");
	xpc_object_t list = xpc_array_create(NULL, 0);

	for (struct job *j = jobs; j != NULL; j = j->next) {
		struct client *c = j->service ? j->service->client : NULL;
		if (c == NULL || (pid != 0 && c->pid != pid) || (euid != 0 && c->uid != euid)) continue;
		xpc_object_t e = xpc_dictionary_create(NULL, NULL, 0);
		xpc_dictionary_set_string(e, "label", j->label);
		xpc_dictionary_set_string(e, "path", j->path);
		xpc_dictionary_set_int64(e, "pid", j->pid);
		xpc_dictionary_set_int64(e, "runs", j->runs);
		xpc_dictionary_set_int64(e, "client", c->pid);
		if (j->last_exit != INT_MIN) xpc_dictionary_set_int64(e, "last_exit", j->last_exit);
		if (j->service->has_instance) xpc_dictionary_set_uuid(e, "instance", j->service->instance);
		xpc_array_append_value(list, e);
		xpc_release(e);
	}
	xpc_dictionary_set_value(reply, "services", list);
	xpc_release(list);
	return 0;
}

int
services_control(struct job_domain *d, const char *op, xpc_object_t request, xpc_object_t reply,
    const audit_token_t *token)
{
	if (strcmp(op, "xpc-service") == 0) return start_service(d, request, reply, token);
	if (strcmp(op, "xpc-kill") == 0) return kill_service(request, token);
	if (strcmp(op, "xpc-self") == 0) return describe_self(reply, token);
	if (strcmp(op, "xpc-list") == 0) return list_services(request, reply, (uid_t)token->val[1]);
	return ENOTSUP;
}
