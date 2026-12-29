/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The first account (first_account.h): its name, its home, and the computer's names. */
#include "first_account.h"
#include "account_tools.h"

#include <ctype.h>
#include <errno.h>
#include <fcntl.h>
#include <limits.h>
#include <spawn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>

#define SCUTIL "/usr/sbin/scutil"
#define LOCK "/var/run/finch-setup.lock"
#define FIRST_UID 501
#define STAFF_GID 20
#define ACCOUNT_NAME_MAX 31

extern char **environ;

/* An account a person logs in with: a regular uid and a shell. */
bool
first_account_is_person(const struct passwd *pw)
{
	return pw->pw_uid >= FIRST_UID && pw->pw_uid < 0xfffe && strcmp(pw->pw_shell, "/usr/bin/false") != 0;
}

bool
first_account_exists(void)
{
	struct passwd *pw;
	bool found = false;

	setpwent();
	while ((pw = getpwent()) != NULL) {
		if (first_account_is_person(pw)) {
			found = true;
			break;
		}
	}
	endpwent();
	return found;
}

/* macOS's account names: lowercase letters, digits, '_', '-' and '.', starting
   with a letter or '_'. */
bool
first_account_name_valid(const char *s)
{
	size_t n = strlen(s);
	if (n == 0 || n > ACCOUNT_NAME_MAX || !(islower((unsigned char)s[0]) || s[0] == '_')) {
		return false;
	}
	for (size_t i = 0; i < n; i++) {
		if (!islower((unsigned char)s[i]) && !isdigit((unsigned char)s[i]) &&
		    s[i] != '_' && s[i] != '-' && s[i] != '.') {
			return false;
		}
	}
	return true;
}

/* "Ada Lovelace" -> "adalovelace", as macOS suggests. */
void
first_account_suggest_name(const char *full, char *out, size_t size)
{
	size_t n = 0;
	for (const char *p = full; *p && n + 1 < size && n < ACCOUNT_NAME_MAX; p++) {
		if (isalnum((unsigned char)*p)) {
			out[n++] = (char)tolower((unsigned char)*p);
		}
	}
	out[n] = '\0';
	if (n == 0 || isdigit((unsigned char)out[0])) {
		strlcpy(out, "user", size);
	}
}

/* "Ada's Finch" -> "Adas-Finch", for the local host name. */
static void
local_host_name(const char *computer, char *out, size_t size)
{
	size_t n = 0;
	bool dash = false;
	for (const char *p = computer; *p && n + 1 < size && n < 63; p++) {
		if (isalnum((unsigned char)*p)) {
			out[n++] = *p;
			dash = false;
		} else if (isspace((unsigned char)*p) && !dash && n > 0) {
			out[n++] = '-';
			dash = true;
		}
	}
	while (n > 0 && out[n - 1] == '-') {
		n--;
	}
	out[n] = '\0';
	if (n == 0) {
		strlcpy(out, "Finch", size);
	}
}

void
first_account_computer_name(const char *full, char *out, size_t size)
{
	snprintf(out, size, "%s's Finch", full);
}

static uid_t
free_uid(void)
{
	uid_t uid = FIRST_UID;
	while (getpwuid(uid) != NULL) {
		uid++;
	}
	return uid;
}

/* Where homes are made: the real folder /Users leads to, less "/Users". */
static bool
home_root(char *out, size_t size)
{
	char real[PATH_MAX];
	if (realpath("/Users", real) == NULL) {
		return false;
	}
	size_t n = strlen(real);
	if (n < 6 || strcmp(real + n - 6, "/Users") != 0) {
		return false;
	}
	real[n - 6] = '\0';
	strlcpy(out, real[0] ? real : "/", size);
	return true;
}

static int
run(char *const argv[])
{
	pid_t pid;
	int status = 0;
	if (posix_spawn(&pid, argv[0], NULL, NULL, argv, environ) != 0) {
		return -1;
	}
	while (waitpid(pid, &status, 0) < 0 && errno == EINTR) {
	}
	return WIFEXITED(status) ? WEXITSTATUS(status) : -1;
}

enum person_result
person_create(const char *full, const char *account, const char *password, bool administrator,
    char *error, size_t error_size)
{
	struct at_store store = { .directory_fd = -1 };
	char root[PATH_MAX], home[PATH_MAX];
	enum person_result made = PERSON_FAILED;

	snprintf(home, sizeof(home), "/Users/%s", account);
	if (!home_root(root, sizeof(root))) {
		snprintf(error, error_size, "there's no folder for homes at /Users");
	} else if (at_store_open_default(&store, error, error_size) == 0 &&
	    at_store_create_user_with_home_root(&store, account, free_uid(), STAFF_GID, full,
	        home, "/bin/zsh", password, root, error, error_size) == 0) {
		made = administrator && at_store_add_group_member(&store, "admin", account, error, error_size) != 0 ?
		    PERSON_MADE_ORDINARY : PERSON_MADE;
	}
	if (store.directory_fd >= 0) {
		at_store_close(&store);
	}
	return made;
}

enum first_account_result
first_account_create(const char *full, const char *account, const char *password, const char *computer,
    bool *named, char *error, size_t error_size)
{
	char local[64];
	enum first_account_result result = FIRST_ACCOUNT_FAILED;

	/* (held until the account is made: the other screen then sees it) */
	int lock = open(LOCK, O_WRONLY | O_CREAT | O_NOFOLLOW | O_CLOEXEC | O_EXLOCK, 0600);
	if (first_account_exists()) {
		if (lock >= 0) close(lock);
		return FIRST_ACCOUNT_EXISTS;
	}
	switch (person_create(full, account, password, true, error, error_size)) {
	case PERSON_MADE: result = FIRST_ACCOUNT_MADE; break;
	case PERSON_MADE_ORDINARY: result = FIRST_ACCOUNT_MADE_ORDINARY; break;
	case PERSON_FAILED: break;
	}
	if (lock >= 0) close(lock);
	if (result != FIRST_ACCOUNT_FAILED) {
		local_host_name(computer, local, sizeof(local));
		char *set_computer[] = { SCUTIL, "--set", "ComputerName", (char *)computer, NULL };
		char *set_local[] = { SCUTIL, "--set", "LocalHostName", local, NULL };
		*named = run(set_computer) == 0 && run(set_local) == 0;
	}
	return result;
}
