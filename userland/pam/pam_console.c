/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * pam_console: the console's user, as macOS's loginwindow records it. A
 * session opened on the console (PAM_TTY "console" or /dev/console) makes its
 * user the console user in the SystemConfiguration dynamic store
 * (State:/Users/ConsoleUser, SCDynamicStoreSetConsoleInformation); closing it
 * clears that again. Services that wait for someone at the console, such as
 * Disk Arbitration mounting removable disks, see the login. Sessions on other
 * terminals are left alone, and the store's errors never stop a login. With a
 * display, the console user is the graphical login's (userland/shell/LoginWindow).
 */
#include <pwd.h>
#include <string.h>

#define PAM_SM_SESSION
#include <security/pam_appl.h>
#include <security/pam_modules.h>
#include <security/openpam.h>

#include "../WindowServer/system-display.h"
#include "console_user.h"

static bool on_console(pam_handle_t *pamh)
{
	/* (on a system with a display the console user is whoever is at that: loginwindow says) */
	struct finch_display display;
	if (finch_system_display(&display))
		return false;
	const void *tty = NULL;
	if (pam_get_item(pamh, PAM_TTY, &tty) != PAM_SUCCESS || tty == NULL)
		return false;
	const char *name = tty;
	if (strncmp(name, "/dev/", 5) == 0)
		name += 5;
	return strcmp(name, "console") == 0;
}

PAM_EXTERN int
pam_sm_open_session(pam_handle_t *pamh, int flags, int argc, const char *argv[])
{
	const char *user = NULL;
	(void)flags;
	(void)argc;
	(void)argv;
	if (!on_console(pamh) || pam_get_user(pamh, &user, NULL) != PAM_SUCCESS || user == NULL)
		return PAM_SUCCESS;
	struct passwd *pw = getpwnam(user);
	if (pw != NULL)
		console_user_set(pw);
	return PAM_SUCCESS;
}

PAM_EXTERN int
pam_sm_close_session(pam_handle_t *pamh, int flags, int argc, const char *argv[])
{
	(void)flags;
	(void)argc;
	(void)argv;
	if (on_console(pamh))
		console_user_set(NULL);
	return PAM_SUCCESS;
}

PAM_MODULE_ENTRY("pam_console");
