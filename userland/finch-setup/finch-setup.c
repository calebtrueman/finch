/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-setup: making a new system's first account, at the console.
 *
 * finch-init runs it in place of login in normal mode. When the system has a
 * person's account already (a uid of 501 or more with a password), it hands
 * the console to login at once. Otherwise it asks for a full name, an account
 * name, a password and a computer name, makes the account an administrator
 * (staff, admin) with a home holding macOS's standard folders, sets the names
 * and then hands over to login, where the new account can log in.
 *
 * It runs as root, from finch-init only; nothing else starts it.
 */
#include "account_tools.h"
#include "first_account.h"

#include <ctype.h>
#include <errno.h>
#include <pwd.h>
#include <readpassphrase.h>
#include <stdbool.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

#define LOGIN "/usr/bin/login"

static void
hand_over_to_login(void)
{
	char *argv[] = { "login", NULL };
	execv(LOGIN, argv);
	fprintf(stderr, "finch-setup: can't start login: %s\n", strerror(errno));
	exit(1);
}

static bool
ask(const char *prompt, const char *suggestion, char *out, size_t size)
{
	if (suggestion && *suggestion) {
		printf("%s [%s]: ", prompt, suggestion);
	} else {
		printf("%s: ", prompt);
	}
	fflush(stdout);
	if (fgets(out, (int)size, stdin) == NULL) {
		return false;
	}
	out[strcspn(out, "\r\n")] = '\0';
	/* trim spaces at both ends */
	char *start = out;
	while (isspace((unsigned char)*start)) {
		start++;
	}
	memmove(out, start, strlen(start) + 1);
	for (size_t n = strlen(out); n > 0 && isspace((unsigned char)out[n - 1]); n--) {
		out[n - 1] = '\0';
	}
	if (*out == '\0' && suggestion) {
		strlcpy(out, suggestion, size);
	}
	return true;
}

static bool
read_password(char *out, size_t size)
{
	char again[AT_PASSWORD_MAX + 1];
	for (;;) {
		if (readpassphrase("Password: ", out, size, RPP_REQUIRE_TTY) == NULL) {
			return false;
		}
		if (!at_password_is_acceptable(out)) {
			printf("Use at least %d characters.\n", AT_PASSWORD_MIN);
			continue;
		}
		if (readpassphrase("Repeat password: ", again, sizeof(again), RPP_REQUIRE_TTY) == NULL) {
			at_secure_clear(out, size);
			return false;
		}
		bool same = strcmp(out, again) == 0;
		at_secure_clear(again, sizeof(again));
		if (same) {
			return true;
		}
		printf("The passwords don't match. Try again.\n");
	}
}

int
main(void)
{
	char full[256], account[64], suggested[64], computer[256];
	char password[AT_PASSWORD_MAX + 1], error[256];

	if (getuid() != 0) {
		fprintf(stderr, "finch-setup: run by finch-init only\n");
		return 1;
	}
	if (first_account_exists()) {
		hand_over_to_login();
	}

	printf("\nWelcome to Finch.\n\n"
	    "This computer has no accounts yet. Make the first one now: it will be an\n"
	    "administrator, able to change system settings and make more accounts.\n\n");
	do {
		if (!ask("Full name", NULL, full, sizeof(full))) {
			return 1;
		}
	} while (full[0] == '\0' || strchr(full, ':') != NULL);
	first_account_suggest_name(full, suggested, sizeof(suggested));
	for (;;) {
		if (!ask("Account name", suggested, account, sizeof(account))) {
			return 1;
		}
		if (!first_account_name_valid(account)) {
			printf("Use lowercase letters, digits, '_', '-' or '.', starting with a letter.\n");
		} else if (getpwnam(account) != NULL) {
			printf("That name is taken. Choose another.\n");
		} else {
			break;
		}
	}
	if (!read_password(password, sizeof(password))) {
		return 1;
	}
	char default_computer[300];
	first_account_computer_name(full, default_computer, sizeof(default_computer));
	if (!ask("Computer name", default_computer, computer, sizeof(computer))) {
		at_secure_clear(password, sizeof(password));
		return 1;
	}

	printf("\nMaking your account...\n");
	bool named = false;
	enum first_account_result made = first_account_create(full, account, password, computer, &named,
	    error, sizeof(error));
	at_secure_clear(password, sizeof(password));
	if (made == FIRST_ACCOUNT_EXISTS) {
		printf("An account was made in the meantime. Log in with it.\n\n");
		fflush(stdout);
		hand_over_to_login();
	}
	if (made == FIRST_ACCOUNT_FAILED) {
		printf("Your account couldn't be made: %s\n", error);
		return 1;	/* finch-init starts setup again */
	}
	if (made == FIRST_ACCOUNT_MADE_ORDINARY) {
		printf("Your account was made, but it isn't an administrator's: %s\n", error);
	}
	if (!named) {
		printf("(The computer name couldn't be set; set it later with scutil.)\n");
	}
	printf("Done. Log in as %s.\n\n", account);
	fflush(stdout);
	hand_over_to_login();
}
