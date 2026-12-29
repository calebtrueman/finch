/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * A new system's first account, for the two that can make it: finch-setup at the
 * console and the login window on a display.
 */
#ifndef FINCH_FIRST_ACCOUNT_H
#define FINCH_FIRST_ACCOUNT_H

#include <pwd.h>
#include <stdbool.h>
#include <stddef.h>

/* Whether anyone can log in: a person's account is a regular uid (501 on) with a shell. */
bool first_account_is_person(const struct passwd *pw);
bool first_account_exists(void);

/* macOS's account names: lowercase letters, digits, '_', '-' and '.', starting with a letter or '_'. */
bool first_account_name_valid(const char *name);
/* "Ada Lovelace" -> "adalovelace", and "Ada Lovelace's Finch". */
void first_account_suggest_name(const char *full, char *out, size_t size);
void first_account_computer_name(const char *full, char *out, size_t size);

/* Make a person's account and home, with the next free uid; an administrator's when asked. When only
 * that last part failed the account is there, an ordinary one, and `error` says why. */
enum person_result { PERSON_FAILED, PERSON_MADE, PERSON_MADE_ORDINARY };
enum person_result person_create(const char *full, const char *account, const char *password, bool administrator,
    char *error, size_t error_size);

enum first_account_result { FIRST_ACCOUNT_MADE, FIRST_ACCOUNT_MADE_ORDINARY, FIRST_ACCOUNT_EXISTS, FIRST_ACCOUNT_FAILED };

/* Make it, an administrator, and name the computer (*named: that worked). Only when there is
 * still no account: both screens may be asking. The caller clears the password. MADE_ORDINARY is
 * an account that isn't an administrator's; `error` says why. */
enum first_account_result first_account_create(const char *full, const char *account, const char *password,
    const char *computer, bool *named, char *error, size_t error_size);

#endif
