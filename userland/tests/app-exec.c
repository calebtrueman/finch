/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * Run a test that has to run from its app bundle (APP, as Name.app/Contents/MacOS/name)
 * under a finch-*-test name, for the host and VM suites: the bundle is in apps/ next to
 * this program on the host, and in /Applications in the VM.
 */
#include <libgen.h>
#include <limits.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>

/* Its XPC services get the frameworks under test too: launchd passes __XPC_NAME on as
 * NAME. They start in /, so relative folders are made absolute. */
static void
pass_to_services(const char *name)
{
	char *list = getenv(name), key[64], cwd[PATH_MAX], *folder, *value = NULL;

	if (list == NULL || getcwd(cwd, sizeof(cwd)) == NULL) {
		return;
	}
	list = strdup(list);
	while ((folder = strsep(&list, ":")) != NULL) {
		char *longer = NULL;
		asprintf(&longer, "%s%s%s%s%s", value ? value : "", value ? ":" : "", *folder == '/' ? "" : cwd,
		    *folder == '/' ? "" : "/", folder);
		free(value);
		value = longer;
	}
	snprintf(key, sizeof(key), "__XPC_%s", name);
	setenv(key, value, 1);
}

int
main(int argc, char *argv[])
{
	char self[PATH_MAX], path[PATH_MAX];
	uint32_t size = sizeof(self);

	(void)argc;
	pass_to_services("DYLD_FRAMEWORK_PATH");
	pass_to_services("DYLD_LIBRARY_PATH");
	if (_NSGetExecutablePath(self, &size) == 0) {
		snprintf(path, sizeof(path), "%s/apps/%s", dirname(self), APP);
		argv[0] = path;
		execv(path, argv);
	}
	argv[0] = "/Applications/" APP;
	execv(argv[0], argv);
	perror(argv[0]);
	return 127;
}
