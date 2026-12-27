/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * finch-init's job manager: loads launchd job plists and runs the jobs
 * (docs/design/SERVICES.md). The plist format is launchd's, so existing
 * LaunchDaemons work unchanged. Supported keys:
 *
 *   Label, Program, ProgramArguments, MachServices, RunAtLoad, KeepAlive
 *   (bool, or a dictionary with SuccessfulExit), EnvironmentVariables,
 *   WorkingDirectory, StandardInPath, StandardOutPath, StandardErrorPath,
 *   UserName, GroupName, ThrottleInterval, Disabled, and the launch-on-demand
 *   triggers StartInterval, StartCalendarInterval, WatchPaths,
 *   QueueDirectories and Sockets (triggers.c), and for agents
 *   LimitLoadToSessionType.
 *
 * Jobs live in domains: the system domain (LaunchDaemons, created at boot)
 * and a domain per user (LaunchAgents, created on first request: pam_launchd's
 * bootstrap_look_up_per_user, `launchctl asuser`, or `launchctl bootstrap
 * user/<uid>`). An agent runs as its domain's user with the domain's bootstrap
 * port, so it and its children find the user's services, then the system's.
 * A graphical login has a domain of its own, gui/<uid>, inside its user's:
 * loginwindow opens and closes it ("session-start", "session-end").
 *
 * Unknown keys are ignored. Everything runs on finch-init's serial queue.
 */

#include <dirent.h>
#include <errno.h>
#include <fcntl.h>
#include <grp.h>
#include <fcntl.h>
#include <libproc.h>
#include <limits.h>
#include <pwd.h>
#include <signal.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/reboot.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <time.h>
#include <unistd.h>

#include "bootstrapd.h"
#include "jobs.h"
#include "services.h"
#include "triggers.h"

xpc_object_t xpc_create_from_plist(const void *data, size_t length);
xpc_object_t xpc_mach_send_create(mach_port_t port);
mach_port_t xpc_mach_send_copy_right(xpc_object_t object);
XPC_EXPORT XPC_TYPE(_xpc_type_mach_send);
#define XPC_TYPE_MACH_SEND (&_xpc_type_mach_send)

/* posix_spawn extensions (<spawn_private.h>): run the child as another user. */
int posix_spawnattr_set_uid_np(const posix_spawnattr_t *attr, uid_t uid);
int posix_spawnattr_set_gid_np(const posix_spawnattr_t *attr, gid_t gid);
int posix_spawnattr_setauditsessionport_np(posix_spawnattr_t *attr, mach_port_t au_sessionport);
int posix_spawnattr_set_groups_np(const posix_spawnattr_t *attr, int ngroups, gid_t *gidarray, uid_t gmuid);

/* Where a user domain's agents come from, in order; then ~/Library/LaunchAgents. */
#ifdef JOBS_TESTING
/* The host tests never load the tester's own agents: session-test.c sets these. */
const char *agent_dirs[] = { "/nonexistent", "/nonexistent" };
const char *test_home = "/nonexistent";
#else
static const char *const agent_dirs[] = {
	"/System/Library/Finch/LaunchAgents",   /* Finch's own agents */
	"/Library/LaunchAgents",                /* third-party agents, as on macOS */
};
#endif

static struct job_domain system_domain = { .name = "system" };
static struct job_domain *user_domains;   /* user/<uid>, and gui/<uid> */
struct job *jobs;
static struct job *removed;     /* unloaded jobs whose process hasn't exited yet */
dispatch_queue_t queue;
static bool shutting_down;
void (*log_fn)(const char *fmt, ...);

static char *
dup_string(xpc_object_t dict, const char *key)
{
	const char *s = xpc_dictionary_get_string(dict, key);
	return s ? strdup(s) : NULL;
}

void
job_free(struct job *j)
{
	triggers_free(j);
	free(j->label);
	free(j->program);
	for (char **a = j->argv; a && *a; a++) free(*a);
	free(j->argv);
	if (j->env) xpc_release(j->env);
	free(j->cwd); free(j->stdin_path); free(j->stdout_path); free(j->stderr_path);
	free(j->user); free(j->group);
	free(j->path);
	free(j->service);
	free(j);
}

static uint64_t
next_serial(void)
{
	static uint64_t serial;
	return ++serial;
}

struct job *
job_create(struct job_domain *d, const char *label, const char *program, const char *path)
{
	struct job *j = calloc(1, sizeof(*j));

	j->serial = next_serial();
	j->domain = d;
	j->label = strdup(label);
	j->path = strdup(path);
	j->program = strdup(program);
	j->argv = calloc(2, sizeof(char *));
	j->argv[0] = strdup(program);
	j->last_exit = INT_MIN;
	j->throttle = DEFAULT_THROTTLE_SEC;
	return j;
}

void
job_add(struct job *j)
{
	j->next = jobs;
	jobs = j;
}

struct job *
job_find_serial(uint64_t serial)
{
	for (struct job *j = jobs; j != NULL; j = j->next) {
		if (j->serial == serial) return j;
	}
	return NULL;
}

/*
 * May an agent load into a user's domain, or a graphical login's? As with launchd,
 * LimitLoadToSessionType is a string or an array of them, and Aqua when it isn't there:
 * gui/<uid> has the Aqua agents and user/<uid> the Background ones. One that names both
 * loads once, in user/<uid>, whose services a graphical login's processes see too
 * (unless `asked` to load it in the other, with launchctl bootstrap).
 * LoginWindow, StandardIO and System agents aren't loaded.
 */
static bool
agent_session_ok(xpc_object_t plist, bool aqua_domain, bool asked)
{
	xpc_object_t v = xpc_dictionary_get_value(plist, "LimitLoadToSessionType");
	__block bool aqua = v == NULL, background = false;
	void (^note)(xpc_object_t) = ^(xpc_object_t t) {
		if (xpc_get_type(t) != XPC_TYPE_STRING) return;
		aqua |= strcmp(xpc_string_get_string_ptr(t), "Aqua") == 0;
		background |= strcmp(xpc_string_get_string_ptr(t), "Background") == 0;
	};

	if (v != NULL && xpc_get_type(v) == XPC_TYPE_ARRAY) {
		xpc_array_apply(v, ^bool(size_t i, xpc_object_t t) {
			(void)i;
			note(t);
			return true;
		});
	} else if (v != NULL) {
		note(v);
	}
	return aqua_domain ? aqua && (asked || !background) : background;
}

static struct job *
job_from_plist(struct job_domain *d, xpc_object_t plist, const char *path, bool asked)
{
	struct job *j;
	xpc_object_t args, keepalive;

	if (xpc_get_type(plist) != XPC_TYPE_DICTIONARY || xpc_dictionary_get_string(plist, "Label") == NULL) {
		log_fn("%s: not a job (no Label)", path);
		return NULL;
	}
	if (xpc_dictionary_get_bool(plist, "Disabled")) {
		return NULL;
	}
	if (d != &system_domain && !agent_session_ok(plist, d->aqua, asked)) {
		return NULL;
	}
	j = calloc(1, sizeof(*j));
	j->serial = next_serial();
	j->domain = d;
	j->label = dup_string(plist, "Label");
	j->path = strdup(path);
	j->last_exit = INT_MIN;
	j->program = dup_string(plist, "Program");
	args = xpc_dictionary_get_value(plist, "ProgramArguments");
	if (args != NULL && xpc_get_type(args) == XPC_TYPE_ARRAY && xpc_array_get_count(args) > 0) {
		size_t n = xpc_array_get_count(args);
		j->argv = calloc(n + 1, sizeof(char *));
		for (size_t i = 0; i < n; i++) {
			const char *a = xpc_array_get_string(args, i);
			j->argv[i] = strdup(a ? a : "");
		}
	}
	if (j->program == NULL && j->argv != NULL) {
		j->program = strdup(j->argv[0]);
	}
	if (j->program == NULL) {
		log_fn("%s: job %s has no Program or ProgramArguments", path, j->label);
		job_free(j);
		return NULL;
	}
	if (j->argv == NULL) {
		j->argv = calloc(2, sizeof(char *));
		j->argv[0] = strdup(j->program);
	}
	j->env = xpc_dictionary_get_value(plist, "EnvironmentVariables");
	if (j->env != NULL && xpc_get_type(j->env) == XPC_TYPE_DICTIONARY) {
		xpc_retain(j->env);
	} else {
		j->env = NULL;
	}
	j->cwd = dup_string(plist, "WorkingDirectory");
	j->stdin_path = dup_string(plist, "StandardInPath");
	j->stdout_path = dup_string(plist, "StandardOutPath");
	j->stderr_path = dup_string(plist, "StandardErrorPath");
	if (d == &system_domain) {
		j->user = dup_string(plist, "UserName");
		j->group = dup_string(plist, "GroupName");
	} else {
		j->user = strdup(d->user);   /* an agent runs as its user; UserName is ignored, as in launchd */
	}
	j->run_at_load = xpc_dictionary_get_bool(plist, "RunAtLoad");
	j->throttle = DEFAULT_THROTTLE_SEC;
	if (xpc_dictionary_get_value(plist, "ThrottleInterval") != NULL) {
		j->throttle = (int)xpc_dictionary_get_int64(plist, "ThrottleInterval");
	}
	keepalive = xpc_dictionary_get_value(plist, "KeepAlive");
	if (keepalive != NULL && xpc_get_type(keepalive) == XPC_TYPE_BOOL) {
		j->keepalive = xpc_bool_get_value(keepalive) ? KEEPALIVE_ALWAYS : KEEPALIVE_NO;
	} else if (keepalive != NULL && xpc_get_type(keepalive) == XPC_TYPE_DICTIONARY) {
		xpc_object_t se = xpc_dictionary_get_value(keepalive, "SuccessfulExit");
		if (se != NULL && xpc_get_type(se) == XPC_TYPE_BOOL) {
			j->keepalive = xpc_bool_get_value(se) ? KEEPALIVE_ON_SUCCESS : KEEPALIVE_ON_FAILURE;
		} else {
			/* Other conditions (PathState, NetworkState, ...) aren't supported: keep it alive. */
			j->keepalive = KEEPALIVE_ALWAYS;
		}
	}
	if (!triggers_parse(j, plist)) {
		job_free(j);
		return NULL;
	}
	return j;
}

static struct job *
job_find_pid(pid_t pid)
{
	for (struct job *j = jobs; j != NULL; j = j->next) {
		if (j->pid == pid) return j;
	}
	for (struct job *j = removed; j != NULL; j = j->next) {
		if (j->pid == pid) return j;
	}
	return NULL;
}

static struct job *
job_find_label(struct job_domain *d, const char *label)
{
	for (struct job *j = jobs; j != NULL; j = j->next) {
		if (j->domain == d && j->service == NULL && strcmp(j->label, label) == 0) return j;
	}
	return NULL;
}

#pragma mark - Spawning

static int
add_open(posix_spawn_file_actions_t *fa, int fd, const char *path, int flags)
{
	return posix_spawn_file_actions_addopen(fa, fd, path, flags, 0644);
}


static void
job_spawn(struct job *j)
{
	posix_spawn_file_actions_t fa;
	posix_spawnattr_t attr;
	sigset_t none, all;
	extern char **environ;
	char **envp;
	size_t n = 0, i = 0;
	struct passwd *pw = NULL;
	struct group *gr = NULL;
	int rc;

	if (j->user != NULL && (pw = getpwnam(j->user)) == NULL) {
		log_fn("%s: unknown UserName %s; not starting", j->label, j->user);
		return;
	}
	if (j->group != NULL && (gr = getgrnam(j->group)) == NULL) {
		log_fn("%s: unknown GroupName %s; not starting", j->label, j->group);
		return;
	}

	/* Environment: finch-init's, plus XPC_SERVICE_NAME (as launchd sets it), plus the job's. */
	for (char **e = environ; *e; e++) n++;
	n += 2 + (j->env ? xpc_dictionary_get_count(j->env) : 0);
	if (pw != NULL) n += 3;
	envp = calloc(n + 1, sizeof(char *));
	for (char **e = environ; *e; e++) {
		if (strncmp(*e, "XPC_SERVICE_NAME=", 17) != 0) envp[i++] = strdup(*e);
	}
	asprintf(&envp[i++], "XPC_SERVICE_NAME=%s", j->label);
	if (pw != NULL) {
		asprintf(&envp[i++], "USER=%s", pw->pw_name);
		asprintf(&envp[i++], "LOGNAME=%s", pw->pw_name);
		asprintf(&envp[i++], "HOME=%s", pw->pw_dir);
	}
	if (j->env != NULL) {
		__block size_t k = i;
		xpc_dictionary_apply(j->env, ^bool(const char *key, xpc_object_t value) {
			if (xpc_get_type(value) == XPC_TYPE_STRING) {
				asprintf(&envp[k++], "%s=%s", key, xpc_string_get_string_ptr(value));
			}
			return true;
		});
		i = k;
	}
	envp[i] = NULL;

	posix_spawn_file_actions_init(&fa);
	triggers_inherit(j, &fa);
	add_open(&fa, STDIN_FILENO, j->stdin_path ? j->stdin_path : "/dev/null", O_RDONLY);
	add_open(&fa, STDOUT_FILENO, j->stdout_path ? j->stdout_path : "/dev/null",
	    O_WRONLY | O_CREAT | O_APPEND);
	add_open(&fa, STDERR_FILENO, j->stderr_path ? j->stderr_path : "/dev/null",
	    O_WRONLY | O_CREAT | O_APPEND);
	if (j->cwd != NULL) {
		posix_spawn_file_actions_addchdir(&fa, j->cwd);
	}
	posix_spawnattr_init(&attr);
	sigemptyset(&none);
	sigfillset(&all);
	posix_spawnattr_setsigmask(&attr, &none);
	posix_spawnattr_setsigdefault(&attr, &all);
	posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSIGMASK | POSIX_SPAWN_SETSIGDEF |
	    POSIX_SPAWN_SETSID | POSIX_SPAWN_CLOEXEC_DEFAULT);
	if ((gr != NULL || pw != NULL) && geteuid() == 0) {   /* (the host tests aren't root) */
		gid_t gid = gr ? gr->gr_gid : pw->pw_gid;
		gid_t groups[NGROUPS_MAX];
		int ngroups = NGROUPS_MAX;

		posix_spawnattr_set_gid_np(&attr, gid);
		/* Supplementary groups, as initgroups(3) would set them. */
		if (pw == NULL || getgrouplist(pw->pw_name, (int)gid, (int *)groups, &ngroups) != 0) {
			groups[0] = gid;
			ngroups = 1;
		}
		posix_spawnattr_set_groups_np(&attr, ngroups, groups, pw ? pw->pw_uid : 0);
	}
	if (pw != NULL && geteuid() == 0) {
		posix_spawnattr_set_uid_np(&attr, pw->pw_uid);
	}
	if (j->domain != &system_domain || j->service != NULL) {
		/* Else it inherits finch-init's: the system domain's. */
		posix_spawnattr_setspecialport_np(&attr, j->domain->port, TASK_BOOTSTRAP_PORT);
	}

	if (MACH_PORT_VALID(j->domain->audit_session)) {
		posix_spawnattr_setauditsessionport_np(&attr, j->domain->audit_session);
	}

	rc = posix_spawn(&j->pid, j->program, &fa, &attr, j->argv, envp);
	posix_spawn_file_actions_destroy(&fa);
	posix_spawnattr_destroy(&attr);
	for (char **e = envp; *e; e++) free(*e);
	free(envp);
	if (rc != 0) {
		j->pid = 0;
		log_fn("%s: spawning %s failed: %s", j->label, j->program, strerror(rc));
		bootstrapd_start_failed(j);
		bootstrapd_rearm(j);
		return;
	}
	j->started = time(NULL);
	j->runs++;
	triggers_started(j);
}

/* Start now, or after the throttle interval if it last started too recently. */
void
job_start(struct job *j)
{
	time_t now = time(NULL);
	time_t ready = j->started + j->throttle;

	if (j->pid > 0 || j->start_pending || j->unloading || shutting_down) {
		return;
	}
	if (j->started != 0 && now < ready) {
		j->start_pending = true;
		dispatch_after(dispatch_time(DISPATCH_TIME_NOW, (int64_t)(ready - now) * NSEC_PER_SEC), queue, ^{
			j->start_pending = false;
			if (j->unloading) {
				job_free(j);   /* unloaded while waiting; not running, so nothing else refers to it */
			} else {
				job_start(j);
			}
		});
		return;
	}
	job_spawn(j);
}

#pragma mark - Hooks from the bootstrap server

static void
demand_hook(void *owner)
{
	job_start(owner);
}

static bool
may_check_in_hook(void *owner, pid_t pid)
{
	return pid > 0 && ((struct job *)owner)->pid == pid;
}

static int control_hook(void *context, xpc_object_t request, xpc_object_t reply, const audit_token_t *token);

const struct bootstrapd_hooks jobs_bootstrap_hooks = {
	.demand = demand_hook,
	.may_check_in = may_check_in_hook,
	.control = control_hook,
};

#pragma mark - Loading

/*
 * Load one plist into `d`. With `strict`, the file must belong to the domain's
 * user (or root) and not be writable by others, as launchd requires of
 * ~/Library/LaunchAgents.
 */
static int job_load_plist(struct job_domain *d, xpc_object_t plist, const char *path, struct job **out);

static int
job_load_file(struct job_domain *d, const char *path, bool strict, struct job **out)
{
	int fd = open(path, O_RDONLY | O_CLOEXEC | O_NONBLOCK | (strict ? O_NOFOLLOW : 0));
	struct stat st;
	xpc_object_t plist = NULL;
	char *buf;

	if (out) *out = NULL;
	if (fd < 0) return errno;
	if (strict && (fstat(fd, &st) != 0 || (st.st_uid != d->uid && st.st_uid != 0) ||
	    (st.st_mode & (S_IWGRP | S_IWOTH)))) {
		log_fn("%s: not loaded: must belong to %s or root and be writable only by its owner",
		    path, d->user);
		close(fd);
		return EPERM;
	}
	if (fstat(fd, &st) == 0 && S_ISREG(st.st_mode) && st.st_size > 0 && st.st_size < (1 << 20) &&
	    (buf = malloc((size_t)st.st_size)) != NULL) {
		if (read(fd, buf, (size_t)st.st_size) == st.st_size) {
			plist = xpc_create_from_plist(buf, (size_t)st.st_size);
		}
		free(buf);
	}
	close(fd);
	if (plist == NULL) {
		log_fn("%s: not a property list", path);
		return EINVAL;
	}
	return job_load_plist(d, plist, path, out);
}

/* Load a job from its property list (released here), as from the file at `path`. */
static int
job_load_plist(struct job_domain *d, xpc_object_t plist, const char *path, struct job **out)
{
	xpc_object_t services;
	struct job *j;

	if (out) *out = NULL;
	j = job_from_plist(d, plist, path, out != NULL);
	if (j == NULL) {
		xpc_release(plist);
		return EINVAL;
	}
	if (job_find_label(d, j->label) != NULL) {
		log_fn("%s: job %s is already loaded in %s", path, j->label, d->name);
		job_free(j);
		xpc_release(plist);
		return EEXIST;
	}
	if (j != NULL) {
		services = xpc_dictionary_get_value(plist, "MachServices");
		if (services != NULL && xpc_get_type(services) == XPC_TYPE_DICTIONARY) {
			xpc_dictionary_apply(services, ^bool(const char *name, xpc_object_t value) {
				(void)value;   /* ResetAtClose, HideUntilCheckIn: not supported yet */
				int err = bootstrapd_declare(d->port, name, j);
				if (err == 0) {
					j->nservices++;
				} else {
					log_fn("%s: can't declare %s: %s", j->label, name, strerror(err));
				}
				return true;
			});
		}
		j->next = jobs;
		jobs = j;
		triggers_arm(j);
	}
	xpc_release(plist);
	if (out) *out = j;
	return 0;
}

static int
plist_name(const struct dirent *d)
{
	size_t n = strlen(d->d_name);
	return d->d_name[0] != '.' && n > 6 && strcmp(d->d_name + n - 6, ".plist") == 0;
}

mach_port_t
jobs_init(dispatch_queue_t q, void (*log)(const char *fmt, ...))
{
	queue = q;
	log_fn = log;
	system_domain.port = bootstrapd_start(q, &jobs_bootstrap_hooks, &system_domain);
	return system_domain.port;
}

static int
load_dir(struct job_domain *d, const char *dir, bool strict)
{
	struct dirent **names;
	int n = scandir(dir, &names, plist_name, alphasort), loaded = 0;
	char path[PATH_MAX];

	for (int i = 0; i < n; i++) {
		struct job *before = jobs;
		snprintf(path, sizeof(path), "%s/%s", dir, names[i]->d_name);
		job_load_file(d, path, strict, NULL);
		loaded += jobs != before;
		free(names[i]);
	}
	if (n > 0) free(names);
	return loaded;
}

int
jobs_load_dir(const char *dir)
{
	return load_dir(&system_domain, dir, false);
}

static bool
starts_at_load(const struct job *j)
{
	return j->run_at_load || j->keepalive == KEEPALIVE_ALWAYS || j->keepalive == KEEPALIVE_ON_FAILURE;
}

static void
start_domain(struct job_domain *d)
{
	for (struct job *j = jobs; j != NULL; j = j->next) {
		if (j->domain == d && starts_at_load(j)) {
			job_start(j);
		}
	}
}

void
jobs_start_all(void)
{
	start_domain(&system_domain);
}

#pragma mark - User domains

static struct job_domain *
domain_find(uid_t uid, bool aqua)
{
	for (struct job_domain *d = user_domains; d != NULL; d = d->next) {
		if (d->uid == uid && d->aqua == aqua) return d;
	}
	return NULL;
}

static struct job_domain *
user_domain_find(uid_t uid)
{
	return domain_find(uid, false);
}

/* The graphical login, of which there is one at a time. */
static struct job_domain *
gui_domain(void)
{
	for (struct job_domain *d = user_domains; d != NULL; d = d->next) {
		if (d->aqua) return d;
	}
	return NULL;
}

/* A new domain inside `parent`, with its user's agents loaded but not started. */
static struct job_domain *
domain_open(struct job_domain *parent, const struct passwd *pw, bool aqua)
{
	struct job_domain *d = calloc(1, sizeof(*d));
	char dir[PATH_MAX];
	int n = 0;

	snprintf(d->name, sizeof(d->name), "%s/%u", aqua ? "gui" : "user", pw->pw_uid);
	d->uid = pw->pw_uid;
	d->aqua = aqua;
	d->user = strdup(pw->pw_name);
#ifdef JOBS_TESTING
	d->home = strdup(test_home);
#else
	d->home = strdup(pw->pw_dir);
#endif
	d->port = bootstrapd_domain_create(parent->port, d);
	if (d->port == MACH_PORT_NULL) {
		free(d->user); free(d->home); free(d);
		return NULL;
	}
	d->next = user_domains;
	user_domains = d;
	for (size_t i = 0; i < sizeof(agent_dirs) / sizeof(agent_dirs[0]); i++) {
		n += load_dir(d, agent_dirs[i], false);
	}
	snprintf(dir, sizeof(dir), "%s/Library/LaunchAgents", d->home);
	n += load_dir(d, dir, true);
	log_fn("%s: domain for %s created, %d agent%s", d->name, d->user, n, n == 1 ? "" : "s");
	return d;
}

/* The user's domain, created (and its agents loaded and started) if needed.
 * NULL with *err set if the user doesn't exist or the domain can't be made. */
static struct job_domain *
user_domain(uid_t uid, int *err)
{
	struct job_domain *d = user_domain_find(uid);
	struct passwd *pw;

	if (d != NULL) {
		return d;
	}
	if (uid == 0 || (pw = getpwuid(uid)) == NULL) {
		*err = uid == 0 ? EINVAL : ESRCH;   /* root's agents would run in the system domain */
		return NULL;
	}
	if ((d = domain_open(&system_domain, pw, false)) == NULL) {
		*err = ENOMEM;
		return NULL;
	}
	start_domain(d);
	return d;
}

/* loginwindow's: a graphical login for `uid`, whose jobs join `audit_session` (taken over here). */
static int
session_start(uid_t uid, mach_port_t audit_session)
{
	struct job_domain *user, *d;
	struct passwd *pw;
	int err = 0;

	if (gui_domain() != NULL) {
		err = EBUSY;
	} else if ((user = user_domain(uid, &err)) != NULL) {
		if ((pw = getpwuid(uid)) == NULL || (d = domain_open(user, pw, true)) == NULL) {
			err = ENOMEM;
		} else {
			d->audit_session = audit_session;
			start_domain(d);
			return 0;
		}
	}
	if (MACH_PORT_VALID(audit_session)) mach_port_deallocate(mach_task_self(), audit_session);
	return err;
}

/* `launchctl bootout user/<uid>`, or the end of a graphical login: stop its agents
 * and close the domain. */
static void
user_domain_remove(struct job_domain *d)
{
	struct job *j = jobs, *next;

	for (; j != NULL; j = next) {
		next = j->next;
		if (j->domain == d) job_remove(j);
	}
	for (struct job_domain **pp = &user_domains; *pp != NULL; pp = &(*pp)->next) {
		if (*pp == d) {
			*pp = d->next;
			break;
		}
	}
	bootstrapd_domain_destroy(d->port);
	if (MACH_PORT_VALID(d->audit_session)) mach_port_deallocate(mach_task_self(), d->audit_session);
	log_fn("%s: domain removed", d->name);
	free(d->user); free(d->home); free(d);
}

bool
jobs_child_exited(pid_t pid, int status)
{
	struct job *j = job_find_pid(pid);
	bool success, restart;

	if (j == NULL) {
		return false;
	}
	j->pid = 0;
	j->last_exit = WIFSIGNALED(status) ? -WTERMSIG(status) : WEXITSTATUS(status);
	if (j->unloading) {
		for (struct job **pp = &removed; *pp != NULL; pp = &(*pp)->next) {
			if (*pp == j) {
				*pp = j->next;
				break;
			}
		}
		job_free(j);
		return true;
	}
	success = WIFEXITED(status) && WEXITSTATUS(status) == 0;
	if (WIFSIGNALED(status) && WTERMSIG(status) != SIGTERM && WTERMSIG(status) != SIGKILL) {
		log_fn("%s: killed by signal %d", j->label, WTERMSIG(status));
	} else if (WIFEXITED(status) && WEXITSTATUS(status) != 0) {
		log_fn("%s: exited with status %d", j->label, WEXITSTATUS(status));
	}
	/* A failed first start must wake callers waiting on a held service port.
	 * Once a service has checked in, its queued requests still survive restarts. */
	bootstrapd_start_failed(j);
	restart = !shutting_down && (j->keepalive == KEEPALIVE_ALWAYS ||
	    (j->keepalive == KEEPALIVE_ON_SUCCESS && success) ||
	    (j->keepalive == KEEPALIVE_ON_FAILURE && !success));
	if (restart) {
		job_start(j);
	}
	triggers_exited(j);
	/* Its services' receive rights come back via port-destroyed; watch them again. */
	bootstrapd_rearm(j);
	if (j->service != NULL) {
		services_exited(j);
	}
	return true;
}

#pragma mark - Control (launchctl)

#define JOB_EXIT_TIMEOUT_SEC   20   /* launchd's default ExitTimeOut */

/* An unloaded job had its SIGTERM. Kill what's left of it in a while. */
static void
kill_later(struct job *j)
{
	uint64_t serial = j->serial;
	int sec = j->service != NULL ? XPC_SERVICE_EXIT_SEC : JOB_EXIT_TIMEOUT_SEC;

	dispatch_after(dispatch_time(DISPATCH_TIME_NOW, sec * (int64_t)NSEC_PER_SEC), queue, ^{
		for (struct job *k = removed; k != NULL; k = k->next) {
			if (k->serial == serial && k->pid > 0) kill(k->pid, SIGKILL);
		}
	});
}

void
job_remove(struct job *j)
{
	for (struct job **pp = &jobs; *pp != NULL; pp = &(*pp)->next) {
		if (*pp == j) {
			*pp = j->next;
			break;
		}
	}
	bootstrapd_undeclare(j);
	triggers_disarm(j);
	j->unloading = true;
	j->domain = NULL;   /* the domain may go before the process does */
	if (j->service != NULL) {
		services_forget(j);
	}
	if (j->pid > 0) {
		j->next = removed;       /* freed when it exits */
		removed = j;
		kill(j->pid, SIGTERM);
		kill_later(j);
	} else if (!j->start_pending) {
		job_free(j);             /* else freed when the pending start fires */
	}
}

static const char *
job_state(const struct job *j)
{
	return j->pid > 0 ? "running" : j->start_pending ? "waiting to restart" : "not running";
}

static xpc_object_t
job_describe(struct job *j)
{
	xpc_object_t d = xpc_dictionary_create(NULL, NULL, 0), a, svc;

	xpc_dictionary_set_string(d, "label", j->label);
	xpc_dictionary_set_string(d, "domain", j->domain->name);
	xpc_dictionary_set_string(d, "path", j->path);
	xpc_dictionary_set_string(d, "program", j->program);
	a = xpc_array_create(NULL, 0);
	for (char **p = j->argv; *p; p++) xpc_array_set_string(a, XPC_ARRAY_APPEND, *p);
	xpc_dictionary_set_value(d, "arguments", a);
	xpc_release(a);
	xpc_dictionary_set_string(d, "state", job_state(j));
	xpc_dictionary_set_int64(d, "pid", j->pid);
	xpc_dictionary_set_int64(d, "runs", j->runs);
	if (j->last_exit != INT_MIN) {
		xpc_dictionary_set_int64(d, "last_exit", j->last_exit);
	}
	xpc_dictionary_set_bool(d, "run_at_load", j->run_at_load);
	xpc_dictionary_set_string(d, "keepalive", (const char *[]){ "no", "always",
	    "after successful exit", "after failed exit" }[j->keepalive]);
	xpc_dictionary_set_int64(d, "throttle", j->throttle);
	if (j->user) xpc_dictionary_set_string(d, "user", j->user);
	if (j->group) xpc_dictionary_set_string(d, "group", j->group);
	if (j->cwd) xpc_dictionary_set_string(d, "working_directory", j->cwd);
	if (j->stdout_path) xpc_dictionary_set_string(d, "stdout", j->stdout_path);
	if (j->stderr_path) xpc_dictionary_set_string(d, "stderr", j->stderr_path);
	svc = xpc_array_create(NULL, 0);
	bootstrapd_describe(j, svc);
	xpc_dictionary_set_value(d, "services", svc);
	xpc_release(svc);
	triggers_describe(j, d);
	return d;
}

/*
 * The domain a request names with "domain" ("system", "user/<uid>", or
 * "gui/<uid>"), or else the domain whose port it arrived on. With `create`, a
 * user domain is made if needed (if the caller may); a graphical login's isn't,
 * as only loginwindow opens one. NULL with *err set if there's no such domain.
 */
static struct job_domain *
target_domain(struct job_domain *here, xpc_object_t request, uid_t euid, bool create, int *err)
{
	const char *name = xpc_dictionary_get_string(request, "domain");
	char *end;
	unsigned long uid;
	bool aqua = false;

	*err = ESRCH;
	if (name == NULL) return here;
	if (strcmp(name, "system") == 0) return &system_domain;
	if (strncmp(name, "user/", 5) == 0) name += 5;
	else if (strncmp(name, "gui/", 4) == 0) name += 4, aqua = true;
	else return NULL;
	uid = strtoul(name, &end, 10);
	if (*name == '\0' || *end != '\0' || uid > UINT32_MAX) {
		*err = EINVAL;
		return NULL;
	}
	if (aqua) {
		return domain_find((uid_t)uid, true);
	}
	if (!create || user_domain_find((uid_t)uid) != NULL) {
		return user_domain_find((uid_t)uid);
	}
	if (euid != 0 && euid != uid) {
		*err = EPERM;
		return NULL;
	}
	return user_domain((uid_t)uid, err);
}

static bool
may_read(const struct job_domain *d, uid_t euid)
{
	return d == &system_domain || euid == 0 || euid == d->uid;
}

static bool
may_change(const struct job_domain *d, uid_t euid)
{
	return euid == 0 || (d != &system_domain && euid == d->uid);
}

/*
 * Requests: {op, domain?, label?, path?, signal?, kill?, uid?}. Each acts on a
 * domain (target_domain). Anyone may read the system domain and a user its
 * own; changes need root, or for a user domain its user. Errors are errno values.
 */
static int
control_hook(void *context, xpc_object_t request, xpc_object_t reply, const audit_token_t *token)
{
	const char *op = xpc_dictionary_get_string(request, "op");
	const char *label = xpc_dictionary_get_string(request, "label");
	uid_t euid = (uid_t)token->val[1];
	bool load = strcmp(op, "load") == 0;
	struct job_domain *d;
	struct job *j;
	int err;

	if (strcmp(op, "per-user") == 0) {
		/* bootstrap_look_up_per_user(): the user's domain port, made if needed. */
		uid_t uid = (uid_t)xpc_dictionary_get_uint64(request, "uid");
		if (euid != 0 && euid != uid) return EPERM;
		if ((d = user_domain(uid, &err)) == NULL) return err;
		xpc_object_t port = xpc_mach_send_create(d->port);
		xpc_dictionary_set_value(reply, "port", port);
		xpc_release(port);
		return 0;
	}
	if (strcmp(op, "checkin") == 0) {
		/* The caller's own job (launch_msg(LAUNCH_KEY_CHECKIN) in libxpc):
		 * its label and declared services, which it then checks in itself. */
		pid_t pid = (pid_t)token->val[5];
		for (struct job *k = jobs; k != NULL; k = k->next) {
			if (k->pid == pid && !k->unloading) {
				xpc_object_t desc = job_describe(k);
				xpc_dictionary_set_value(reply, "job", desc);
				xpc_release(desc);
				return 0;
			}
		}
		return ESRCH;
	}
	if (strncmp(op, "xpc-", 4) == 0) {
		return services_control(context, op, request, reply, token);
	}
	if (strcmp(op, "reboot") == 0) {
		int howto = (int)xpc_dictionary_get_uint64(request, "howto");
		if (euid != 0) return EPERM;
		if (shutting_down) return EALREADY;
		/* Reply first; the sequence runs on the queue after this request. */
		dispatch_async(queue, ^{ jobs_shutdown(howto); });
		return 0;
	}
	if (strcmp(op, "session-start") == 0) {
		xpc_object_t port = xpc_dictionary_get_value(request, "audit-session");
		if (euid != 0) return EPERM;
		if (shutting_down) return EBUSY;
		return session_start((uid_t)xpc_dictionary_get_uint64(request, "uid"),
		    port != NULL && xpc_get_type(port) == XPC_TYPE_MACH_SEND ? xpc_mach_send_copy_right(port) : MACH_PORT_NULL);
	}
	if (strcmp(op, "session-end") == 0) {
		/* (whoever's it is: a loginwindow that starts afresh doesn't know) */
		if (euid != 0) return EPERM;
		if ((d = gui_domain()) == NULL) return ESRCH;
		user_domain_remove(d);
		return 0;
	}
	if ((d = target_domain(context, request, euid, load, &err)) == NULL) {
		return err;
	}
	if (strcmp(op, "domain") == 0) {
		/* launchctl manageruid / managername, vproc's VPROC_GSK_MGR_UID. */
		xpc_dictionary_set_string(reply, "name", d->name);
		xpc_dictionary_set_uint64(reply, "uid", d->uid);
		xpc_dictionary_set_string(reply, "session", d == &system_domain ? "System" : d->aqua ? "Aqua" : "Background");
		return 0;
	}
	if (!may_read(d, euid)) {
		return EPERM;
	}
	j = label ? job_find_label(d, label) : NULL;
	if (strcmp(op, "list") == 0) {
		xpc_object_t a = xpc_array_create(NULL, 0);
		for (struct job *k = jobs; k != NULL; k = k->next) {
			if (k->domain != d || k->service != NULL) continue;
			xpc_object_t desc = xpc_dictionary_create(NULL, NULL, 0);
			xpc_dictionary_set_string(desc, "label", k->label);
			xpc_dictionary_set_int64(desc, "pid", k->pid);
			if (k->last_exit != INT_MIN) xpc_dictionary_set_int64(desc, "last_exit", k->last_exit);
			xpc_array_append_value(a, desc);
			xpc_release(desc);
		}
		xpc_dictionary_set_string(reply, "domain", d->name);
		xpc_dictionary_set_value(reply, "jobs", a);
		xpc_release(a);
		return 0;
	}
	if (strcmp(op, "print") == 0) {
		if (j == NULL) return ESRCH;
		xpc_object_t desc = job_describe(j);
		xpc_dictionary_set_value(reply, "job", desc);
		xpc_release(desc);
		return 0;
	}
	if (!may_change(d, euid)) {
		return EPERM;
	}
	if (load) {
		const char *path = xpc_dictionary_get_string(request, "path");
		struct job *loaded;
		if (path == NULL) return EINVAL;
		err = job_load_file(d, path, false, &loaded);
		if (err == 0 && starts_at_load(loaded)) {
			job_start(loaded);
		}
		if (err == 0) xpc_dictionary_set_string(reply, "label", loaded->label);
		return err;
	}
	if (strcmp(op, "remove-domain") == 0) {
		if (d == &system_domain) return EINVAL;
		/* A graphical login ends through its loginwindow, and is inside its user's domain. */
		if (d->aqua || domain_find(d->uid, true) != NULL) return EBUSY;
		user_domain_remove(d);
		return 0;
	}
	if (j == NULL) {
		return ESRCH;
	}
	if (strcmp(op, "unload") == 0) {
		job_remove(j);
		return 0;
	}
	if (strcmp(op, "start") == 0) {
		job_start(j);
		return 0;
	}
	if (strcmp(op, "kickstart") == 0) {
		if (j->pid > 0) {
			if (!xpc_dictionary_get_bool(request, "kill")) return EALREADY;
			/* Restart: kill now, and start again as soon as it's gone. */
			kill(j->pid, SIGKILL);
			j->started = 0;   /* no throttle for an explicit restart */
			pid_t old = j->pid;
			uint64_t serial = j->serial;
			dispatch_async(queue, ^{
				struct job *k = job_find_serial(serial);
				int status;
				if (k != NULL && k->pid == old && waitpid(old, &status, 0) == old) jobs_child_exited(old, status);
				if ((k = job_find_serial(serial)) != NULL) job_start(k);
			});
			return 0;
		}
		j->started = 0;
		job_start(j);
		return 0;
	}
	if (strcmp(op, "stop") == 0 || strcmp(op, "kill") == 0) {
		int sig = strcmp(op, "stop") == 0 ? SIGTERM : (int)xpc_dictionary_get_int64(request, "signal");
		if (j->pid <= 0) return ESRCH;
		if (sig <= 0 || sig >= NSIG) return EINVAL;
		return kill(j->pid, sig) == 0 ? 0 : errno;
	}
	return ENOTSUP;
}

#pragma mark - Shutdown

#define PROCESS_GRACE_SEC       5   /* after SIGTERM to everything else */
#define POLL_MS               100

bool
jobs_shutting_down(void)
{
	return shutting_down;
}

static bool
any_job_running(void)
{
	for (struct job *j = jobs; j != NULL; j = j->next) {
		if (j->pid > 0) return true;
	}
	return false;
}

/* Poll `done()` every POLL_MS; after it holds or `timeout_sec` passes, run `next`. */
static void
wait_until(bool (^done)(void), int timeout_sec, dispatch_block_t next)
{
	__block int left = timeout_sec * 1000 / POLL_MS;
	dispatch_source_t t = dispatch_source_create(DISPATCH_SOURCE_TYPE_TIMER, 0, 0, queue);
	dispatch_source_set_timer(t, dispatch_time(DISPATCH_TIME_NOW, POLL_MS * NSEC_PER_MSEC),
	    POLL_MS * NSEC_PER_MSEC, 10 * NSEC_PER_MSEC);
	dispatch_source_set_event_handler(t, ^{
		if (done() || --left <= 0) {
			dispatch_source_cancel(t);
			dispatch_release(t);
			next();
		}
	});
	dispatch_resume(t);
}

static bool
no_other_processes(void)
{
	/* kill(-1) signals every process we may signal except ourselves (PID 1). */
	return kill(-1, 0) == -1 && errno == ESRCH;
}

#ifdef JOBS_TESTING
/* The host tests run this in an ordinary process: it must never signal or stop
 * everything else. */
void
jobs_shutdown(int howto)
{
	(void)howto; (void)no_other_processes; (void)wait_until; (void)any_job_running;
	abort();
}
#else
static void
finish(int howto)
{
	log_fn("all processes stopped; %s", (howto & RB_HALT) ? "halting" : "rebooting");
	if (!(howto & RB_NOSYNC)) {
		sync();
	}
	reboot(howto);
	log_fn("reboot(2) failed: %s", strerror(errno));
}

void
jobs_shutdown(int howto)
{
	if (shutting_down) return;
	shutting_down = true;
	log_fn("shutting down (%s)", (howto & RB_HALT) ? "halt" : "reboot");

	/* 1. Jobs first, each with its exit timeout. */
	for (struct job *j = jobs; j != NULL; j = j->next) {
		if (j->pid > 0) kill(j->pid, SIGTERM);
	}
	wait_until(^bool { return !any_job_running(); }, JOB_EXIT_TIMEOUT_SEC, ^{
		for (struct job *j = jobs; j != NULL; j = j->next) {
			if (j->pid > 0) {
				log_fn("%s: didn't exit in %d s; killing it", j->label, JOB_EXIT_TIMEOUT_SEC);
				kill(j->pid, SIGKILL);
			}
		}
		/* 2. Everything else: shells, orphans. */
		kill(-1, SIGTERM);
		wait_until(^bool { return no_other_processes(); }, PROCESS_GRACE_SEC, ^{
			kill(-1, SIGKILL);
			wait_until(^bool { return no_other_processes(); }, 2, ^{
				finish(howto);
			});
		});
	});
}
#endif
