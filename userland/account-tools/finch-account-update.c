/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-account-update: changes a local account's fields for a caller who
 * isn't root, as macOS's opendirectoryd does for the local node. Finch's
 * OpenDirectory runs it (ODRecordSynchronize, for chpass, chsh and chfn);
 * installed setuid root.
 *
 *   finch-account-update NAME uid=N gid=N gecos=TEXT home=PATH shell=PATH
 *   finch-account-update --password NAME
 *   finch-account-update --create NAME [admin] full=TEXT
 *   finch-account-update --verify
 *
 * --verify only checks the credentials (ODRecordSetNodeCredentials and
 * ODRecordVerifyPassword, which can't read password hashes as anyone but root).
 *
 * Standard input: the name and password the caller authenticated with, and for
 * --password and --create the account's new password, each ending in a NUL.
 * --create says what went wrong on standard output, for a caller that only
 * has that (AuthorizationExecuteWithPrivileges).
 * The rules, by who the caller is (the real uid):
 *
 *   root                      any of these fields, passwords, new accounts
 *   an administrator's        any of these fields, passwords, new accounts
 *     password (group admin)
 *   the account's own user,   GECOS (full name, office, phones), the
 *     with its own password   password, and the shell, when the old and new
 *                             shells are both in /etc/shells
 *
 * Exit status: 0 changed, 1 invalid or failed, 2 not authorized.
 */
#include "account_tools.h"
#include "../finch-setup/first_account.h"

#include <errno.h>
#include <grp.h>
#include <pwd.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define ADMIN_GROUP "admin"

static int
usage(void)
{
	fprintf(stderr, "usage: finch-account-update name [uid=N] [gid=N] [gecos=TEXT] [home=PATH] [shell=PATH]\n"
	    "       finch-account-update --password name\n"
	    "       finch-account-update --create name [admin] full=TEXT\n"
	    "       finch-account-update --verify\n");
	return 1;
}

static int
denied(const char *why)
{
	fprintf(stderr, "finch-account-update: %s\n", why);
	return 2;
}

static bool
parse_id(const char *text, uint32_t *out)
{
	char *end;
	if (!*text || *text == '-')
		return false;
	errno = 0;
	unsigned long v = strtoul(text, &end, 10);
	if (errno || *end || v >= UINT32_MAX - 1U)
		return false;
	*out = (uint32_t)v;
	return true;
}

/* A shell listed in /etc/shells. */
static bool
approved_shell(const char *shell)
{
	bool found = false;
	const char *s;
	setusershell();
	while ((s = getusershell()) != NULL) {
		if (strcmp(s, shell) == 0) {
			found = true;
			break;
		}
	}
	endusershell();
	return found;
}

static bool
in_admin_group(const struct passwd *pw)
{
	struct group *g = getgrnam(ADMIN_GROUP);
	if (g == NULL)
		return false;
	if (pw->pw_gid == g->gr_gid)
		return true;
	for (char **m = g->gr_mem; m && *m; m++)
		if (strcmp(*m, pw->pw_name) == 0)
			return true;
	return false;
}

/* What a caller has on standard input. */
struct input {
	char name[256], password[AT_PASSWORD_MAX + 1], new_password[AT_PASSWORD_MAX + 1];
};

/* Up to count NUL-terminated strings (the caller may keep its end open); those that don't come are empty. */
static void
read_input(struct input *in, int count)
{
	char buffer[2 * AT_PASSWORD_MAX + 512];
	size_t used = 0, at = 0;
	int ends = 0;
	ssize_t n;
	while (ends < count && used < sizeof(buffer) && (n = read(STDIN_FILENO, buffer + used, sizeof(buffer) - used)) > 0) {
		for (ssize_t i = 0; i < n; i++)
			ends += buffer[used + (size_t)i] == '\0';
		used += (size_t)n;
	}
	memset(in, 0, sizeof(*in));
	char *const to[] = { in->name, in->password, in->new_password };
	const size_t room[] = { sizeof(in->name), sizeof(in->password), sizeof(in->new_password) };
	for (int i = 0; i < count; i++) {
		const char *end = memchr(buffer + at, '\0', used - at);
		if (end == NULL)
			break;
		/* (one that is too long is none, not another) */
		if (strlcpy(to[i], buffer + at, room[i]) >= room[i])
			at_secure_clear(to[i], room[i]);
		at = (size_t)(end + 1 - buffer);
	}
	at_secure_clear(buffer, sizeof(buffer));
}

/* The account whose name and password were given, checked here as root; a second later, none. */
static const struct passwd *
authenticated(const struct input *in)
{
	const struct passwd *auth = in->name[0] ? getpwnam(in->name) : NULL;
	if (auth != NULL && auth->pw_passwd != NULL && at_password_verify(in->password, auth->pw_passwd))
		return auth;
	sleep(1);
	return NULL;
}

static int
change_password(const char *name, struct input *in)
{
	uid_t caller = getuid();
	bool any = caller == 0;
	char message[256] = "";
	if (!any) {
		const struct passwd *auth = authenticated(in);
		if (auth == NULL)
			return denied("the credentials could not be verified");
		bool own = strcmp(auth->pw_name, name) == 0 && auth->pw_uid == caller;
		if (!own && !in_admin_group(auth))
			return denied("only an administrator may change another account");
		any = !own;
	}
	if (!at_password_is_acceptable(in->new_password)) {
		fprintf(stderr, "finch-account-update: a password has %d characters or more\n", AT_PASSWORD_MIN);
		return 1;
	}
	struct at_store store = { .directory_fd = -1 };
	int result = at_store_open_default(&store, message, sizeof(message)) == 0 &&
	    at_store_change_password(&store, name, any ? 0 : caller, any, any ? NULL : in->password, in->new_password,
	        message, sizeof(message)) == 0 ? 0 : 1;
	at_store_close(&store);
	if (result != 0)
		fprintf(stderr, "finch-account-update: %s\n", message[0] ? message : "the password could not be changed");
	return result;
}

static int
create(const char *name, const char *full, bool administrator, struct input *in)
{
	char message[256] = "";
	dup2(STDOUT_FILENO, STDERR_FILENO);
	if (getuid() != 0) {
		const struct passwd *auth = authenticated(in);
		if (auth == NULL)
			return denied("the credentials could not be verified");
		if (!in_admin_group(auth))
			return denied("only an administrator may add an account");
	}
	if (!first_account_name_valid(name)) {
		printf("An account's name has small letters, digits, \"_\", \"-\" and \".\", and starts with a letter or \"_\".\n");
	} else if (getpwnam(name) != NULL || getgrnam(name) != NULL) {
		printf("The name \"%s\" is taken.\n", name);
	} else if (!full[0] || strpbrk(full, ":,\n") != NULL) {
		printf("The full name can't be used.\n");
	} else if (!at_password_is_acceptable(in->new_password)) {
		printf("A password has %d characters or more.\n", AT_PASSWORD_MIN);
	} else {
		switch (person_create(full, name, in->new_password, administrator, message, sizeof(message))) {
		case PERSON_MADE:
			return 0;
		case PERSON_MADE_ORDINARY:
			printf("The account was made, but it isn't an administrator's: %s.\n", message);
			break;
		case PERSON_FAILED:
			printf("%s\n", message[0] ? message : "The account could not be made.");
			break;
		}
	}
	return 1;
}

int
main(int argc, char *argv[])
{
	struct input in;
	int result;
	if (argc == 2 && strcmp(argv[1], "--verify") == 0) {
		read_input(&in, 2);
		result = authenticated(&in) ? 0 : 2;
		at_secure_clear(&in, sizeof(in));
		return result;
	}
	if (argc == 3 && strcmp(argv[1], "--password") == 0) {
		read_input(&in, 3);
		result = change_password(argv[2], &in);
		at_secure_clear(&in, sizeof(in));
		return result;
	}
	if (argc >= 4 && strcmp(argv[1], "--create") == 0) {
		const char *full = "";
		bool administrator = false;
		for (int i = 3; i < argc; i++) {
			if (strcmp(argv[i], "admin") == 0)
				administrator = true;
			else if (strncmp(argv[i], "full=", 5) == 0)
				full = argv[i] + 5;
			else
				return usage();
		}
		read_input(&in, 3);
		result = create(argv[2], full, administrator, &in);
		at_secure_clear(&in, sizeof(in));
		return result;
	}
	if (argc < 3)
		return usage();
	const char *name = argv[1];
	struct at_user_update update = {0};
	for (int i = 2; i < argc; i++) {
		char *value = strchr(argv[i], '=');
		if (value == NULL)
			return usage();
		*value++ = '\0';
		if (strcmp(argv[i], "uid") == 0 && parse_id(value, &update.uid))
			update.set_uid = true;
		else if (strcmp(argv[i], "gid") == 0 && parse_id(value, &update.gid))
			update.set_gid = true;
		else if (strcmp(argv[i], "gecos") == 0)
			update.gecos = value;
		else if (strcmp(argv[i], "home") == 0)
			update.home = value;
		else if (strcmp(argv[i], "shell") == 0)
			update.shell = value;
		else
			return usage();
	}

	uid_t caller = getuid();
	/* (root's needs none, and its input may be anything) */
	if (caller != 0)
		read_input(&in, 2);
	else
		memset(&in, 0, sizeof(in));
	struct passwd *target = getpwnam(name);
	if (target == NULL) {
		at_secure_clear(&in, sizeof(in));
		fprintf(stderr, "finch-account-update: no account named %s\n", name);
		return 1;
	}
	uid_t target_uid = target->pw_uid;
	gid_t target_gid = target->pw_gid;
	char target_home[1100], target_shell[1100];
	strlcpy(target_home, target->pw_dir ? target->pw_dir : "", sizeof(target_home));
	strlcpy(target_shell, target->pw_shell ? target->pw_shell : "", sizeof(target_shell));

	if (caller != 0) {
		const struct passwd *auth = authenticated(&in);
		at_secure_clear(&in, sizeof(in));
		if (auth == NULL)
			return denied("the credentials could not be verified");
		if (!in_admin_group(auth)) {
			if (strcmp(auth->pw_name, name) != 0 || target_uid != caller)
				return denied("only an administrator may change another account");
			if ((update.set_uid && update.uid != target_uid) || (update.set_gid && update.gid != target_gid) ||
			    (update.home && strcmp(update.home, target_home) != 0))
				return denied("only an administrator may change an account's ids or home");
			if (update.shell && strcmp(update.shell, target_shell) != 0 &&
			    (!approved_shell(target_shell) || !approved_shell(update.shell)))
				return denied("the shell must be one listed in /etc/shells");
		}
	}

	char message[256] = "";
	struct at_store store = { .directory_fd = -1 };
	result = at_store_open_default(&store, message, sizeof(message)) == 0 &&
	    at_store_update_user(&store, name, &update, message, sizeof(message)) == 0 ? 0 : 1;
	at_store_close(&store);
	if (result != 0)
		fprintf(stderr, "finch-account-update: %s\n", message[0] ? message : "the account could not be changed");
	return result;
}
