/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * finch-init's domains for people (userland/finch-init/jobs.c): user/<uid>, which any login
 * has, and gui/<uid>, a graphical login's, which only root (loginwindow) opens and closes.
 * Which agents load in which, by LimitLoadToSessionType; which services each sees; who may
 * do what. The agents are shell commands in a temporary folder, never the tester's own.
 */
#include <errno.h>
#include <limits.h>
#include <servers/bootstrap.h>
#include <signal.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

#include "../../finch-init/bootstrapd.h"
#include "../../finch-init/jobs.h"
#include "../../finch-init/triggers.h"

extern const struct bootstrapd_hooks jobs_bootstrap_hooks;
extern const char *agent_dirs[], *test_home;

static int failures, checks;
#define CHECK(cond) do { checks++; if (!(cond)) { failures++; \
	printf("FAIL %s:%d: %s\n", __FILE__, __LINE__, #cond); fflush(stdout); } } while (0)

static dispatch_queue_t q;
static char dir[PATH_MAX];

static void
quiet(const char *fmt, ...)
{
	(void)fmt;
}

static void
agent(const char *folder, const char *name, const char *types)
{
	char path[PATH_MAX];
	snprintf(path, sizeof(path), "%s/%s/%s.plist", dir, folder, name);
	FILE *f = fopen(path, "w");
	fprintf(f, "<?xml version=\"1.0\"?><plist version=\"1.0\"><dict><key>Label</key><string>%s</string>"
	    "<key>ProgramArguments</key><array><string>/bin/sh</string><string>-c</string>"
	    "<string>echo $$ >> '%s/ran-%s'; exec sleep 60</string></array><key>RunAtLoad</key><true/>"
	    "<key>MachServices</key><dict><key>%s.service</key><true/></dict>%s</dict></plist>",
	    name, dir, name, name, types);
	fclose(f);
	chmod(path, 0644);
}

/* A control request as `euid`'s, as bootstrapd hands them over. */
static int
ask_reply(uid_t euid, const char *op, const char *domain, const char *label, uint64_t uid, xpc_object_t reply)
{
	xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0);
	audit_token_t token = { .val = { euid, euid, 0, euid, 0, (unsigned)getpid(), 0, 0 } };
	__block int err;
	xpc_dictionary_set_string(m, "op", op);
	if (domain) xpc_dictionary_set_string(m, "domain", domain);
	if (label) xpc_dictionary_set_string(m, "label", label);
	xpc_dictionary_set_uint64(m, "uid", uid);
	dispatch_sync(q, ^{ err = jobs_bootstrap_hooks.control(NULL, m, reply, &token); });
	xpc_release(m);
	return err;
}

static int
ask(uid_t euid, const char *op, const char *domain, const char *label, uint64_t uid)
{
	xpc_object_t reply = xpc_dictionary_create(NULL, NULL, 0);
	int err = ask_reply(euid, op, domain, label, uid, reply);
	xpc_release(reply);
	return err;
}

static int
load(uid_t euid, const char *domain, const char *name)
{
	xpc_object_t m = xpc_dictionary_create(NULL, NULL, 0), reply = xpc_dictionary_create(NULL, NULL, 0);
	audit_token_t token = { .val = { euid, euid, 0, euid, 0, (unsigned)getpid(), 0, 0 } };
	char path[PATH_MAX];
	__block int err;
	snprintf(path, sizeof(path), "%s/home/%s.plist", dir, name);
	xpc_dictionary_set_string(m, "op", "load");
	xpc_dictionary_set_string(m, "domain", domain);
	xpc_dictionary_set_string(m, "path", path);
	dispatch_sync(q, ^{ err = jobs_bootstrap_hooks.control(NULL, m, reply, &token); });
	xpc_release(m);
	xpc_release(reply);
	return err;
}

static bool
loaded(const char *domain, const char *label)
{
	return ask(0, "print", domain, label, 0) == 0;
}

/* How often an agent has run; waits a while for the first time. */
static int
ran(const char *name, bool expected)
{
	char path[PATH_MAX];
	int lines = 0, c;
	snprintf(path, sizeof(path), "%s/ran-%s", dir, name);
	for (int i = 0; i < (expected ? 500 : 20) && access(path, F_OK) != 0; i++) usleep(20000);
	usleep(50000);
	FILE *f = fopen(path, "r");
	while (f && (c = getc(f)) != EOF) lines += c == '\n';
	if (f) fclose(f);
	return lines;
}

static bool
has_session(const char *domain, const char *want)
{
	xpc_object_t reply = xpc_dictionary_create(NULL, NULL, 0);
	bool ok = ask_reply(0, "domain", domain, NULL, 0, reply) == 0 &&
	    strcmp(xpc_dictionary_get_string(reply, "session"), want) == 0;
	xpc_release(reply);
	return ok;
}

int
main(void)
{
	char user[32], gui[32], system_dir[PATH_MAX], library_dir[PATH_MAX], home[PATH_MAX], path[PATH_MAX];
	uid_t uid = getuid();

	setvbuf(stdout, NULL, _IOLBF, 0);
	snprintf(dir, sizeof(dir), "/tmp/finch-session-test.XXXXXX");
	if (uid == 0 || mkdtemp(dir) == NULL) return 2;
	static const char *const folders[] = { "system", "library", "home", "home/Library", "home/Library/LaunchAgents" };
	for (size_t i = 0; i < sizeof(folders) / sizeof(folders[0]); i++) {
		snprintf(path, sizeof(path), "%s/%s", dir, folders[i]);
		mkdir(path, 0755);
	}
	snprintf(system_dir, sizeof(system_dir), "%s/system", dir);
	snprintf(library_dir, sizeof(library_dir), "%s/library", dir);
	snprintf(home, sizeof(home), "%s/home", dir);
	agent_dirs[0] = system_dir;
	agent_dirs[1] = library_dir;
	test_home = home;
#define LIMIT "<key>LimitLoadToSessionType</key>"
	agent("system", "both", LIMIT "<array><string>Aqua</string><string>Background</string></array>");
	agent("system", "aqua", LIMIT "<string>Aqua</string>");
	agent("library", "background", LIMIT "<string>Background</string>");
	agent("library", "window", LIMIT "<string>LoginWindow</string>");
	agent("home/Library/LaunchAgents", "plain", "");

	q = dispatch_queue_create("test", DISPATCH_QUEUE_SERIAL);
	CHECK(jobs_init(q, quiet) != MACH_PORT_NULL);
	snprintf(user, sizeof(user), "user/%u", uid);
	snprintf(gui, sizeof(gui), "gui/%u", uid);

	/* a login without a screen: Background agents only */
	CHECK(ask(uid, "domain", user, NULL, 0) == ESRCH);
	CHECK(ask(uid, "per-user", NULL, NULL, uid) == 0);
	CHECK(has_session(user, "Background"));
	CHECK(loaded(user, "both") && loaded(user, "background"));
	CHECK(!loaded(user, "aqua") && !loaded(user, "plain") && !loaded(user, "window"));
	CHECK(ran("both", true) == 1 && ran("background", true) == 1);
	CHECK(ran("aqua", false) == 0 && ran("plain", false) == 0);
	CHECK(ask(0, "domain", gui, NULL, 0) == ESRCH);

	/* only root opens a graphical login, one at a time */
	CHECK(ask(uid, "session-start", NULL, NULL, uid) == EPERM);
	CHECK(ask(0, "session-start", NULL, NULL, 0) == EINVAL);
	CHECK(ask(0, "session-start", NULL, NULL, 0x7ffffff0) == ESRCH);
	CHECK(ask(0, "session-end", NULL, NULL, 0) == ESRCH);
	CHECK(ask(0, "session-start", NULL, NULL, uid) == 0);
	CHECK(ask(0, "session-start", NULL, NULL, uid) == EBUSY);
	CHECK(has_session(gui, "Aqua") && has_session(user, "Background"));
	CHECK(loaded(gui, "aqua") && loaded(gui, "plain"));
	CHECK(!loaded(gui, "both") && !loaded(gui, "background") && !loaded(gui, "window"));
	CHECK(ran("aqua", true) == 1 && ran("plain", true) == 1);
	CHECK(ran("both", true) == 1);   /* once, not again for the second domain */

	/* the graphical login sees its user's services; the user's other logins don't see its */
	__block mach_port_t gui_port = MACH_PORT_NULL, user_port = MACH_PORT_NULL;
	dispatch_sync(q, ^{
		for (struct job *j = jobs; j != NULL; j = j->next) {
			if (strcmp(j->label, "aqua") == 0) gui_port = j->domain->port;
			if (strcmp(j->label, "both") == 0) user_port = j->domain->port;
		}
	});
	mach_port_t found;
	CHECK(gui_port != user_port);
	CHECK(bootstrap_look_up(gui_port, "aqua.service", &found) == KERN_SUCCESS);
	CHECK(bootstrap_look_up(gui_port, "both.service", &found) == KERN_SUCCESS);
	CHECK(bootstrap_look_up(user_port, "both.service", &found) == KERN_SUCCESS);
	CHECK(bootstrap_look_up(user_port, "aqua.service", &found) != KERN_SUCCESS);

	/* asked for by name, an agent of both kinds loads there too; an Aqua one never in user/<uid> */
	agent("home", "asked", LIMIT "<array><string>Aqua</string><string>Background</string></array>");
	agent("home", "asked-aqua", "");
	CHECK(load(uid, gui, "asked") == 0 && loaded(gui, "asked"));
	CHECK(load(uid, user, "asked-aqua") != 0 && !loaded(user, "asked-aqua"));

	/* it ends through loginwindow only, and its user's domain stays while it's there */
	CHECK(ask(uid, "session-end", NULL, NULL, 0) == EPERM);
	CHECK(ask(uid, "remove-domain", gui, NULL, 0) == EBUSY);
	CHECK(ask(0, "remove-domain", user, NULL, 0) == EBUSY);
	CHECK(ask(uid + 1, "print", gui, "aqua", 0) == EPERM);
	CHECK(ask(uid, "print", gui, "aqua", 0) == 0);
	__block pid_t aqua = 0, both = 0;
	dispatch_sync(q, ^{
		for (struct job *j = jobs; j != NULL; j = j->next) {
			if (strcmp(j->label, "aqua") == 0) aqua = j->pid;
			if (strcmp(j->label, "both") == 0) both = j->pid;
		}
	});
	CHECK(ask(0, "session-end", NULL, NULL, 0) == 0);
	int status = 0;
	CHECK(aqua > 0 && waitpid(aqua, &status, 0) == aqua && WIFSIGNALED(status) && WTERMSIG(status) == SIGTERM);
	dispatch_sync(q, ^{ jobs_child_exited(aqua, status); });
	CHECK(both > 0 && kill(both, 0) == 0);
	CHECK(ask(0, "domain", gui, NULL, 0) == ESRCH && loaded(user, "both"));

	/* and there can be another */
	CHECK(ask(0, "session-start", NULL, NULL, uid) == 0);
	CHECK(loaded(gui, "aqua") && ran("both", true) == 1);
	CHECK(ask(0, "session-end", NULL, NULL, 0) == 0);
	CHECK(ask(0, "remove-domain", user, NULL, 0) == 0);

	while (waitpid(-1, &status, 0) > 0) {}
	snprintf(path, sizeof(path), "rm -rf '%s'", dir);
	system(path);
	printf("%s: %d checks, %d failed\n", failures ? "FAILED" : "PASSED", checks, failures);
	return failures != 0;
}
