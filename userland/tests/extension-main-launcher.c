/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The executable of the XPC services in FinchExtensionTest.app. launchd starts it for a connection,
 * and it becomes the extension of the same name (Contents/Extensions/NAME.appex), whose main function
 * then finds itself started as an extension is. The frameworks are the test's own: it leaves its
 * DYLD_ variables in the file "environment" beside the app.
 */
#include <libgen.h>
#include <mach-o/dyld.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/param.h>
#include <unistd.h>

int
main(void)
{
    char self[MAXPATHLEN], path[MAXPATHLEN], line[8192];
    uint32_t size = sizeof(self);
    if (_NSGetExecutablePath(self, &size) != 0) return 1;
    const char *name = strrchr(self, '/') + 1;
    char *services = strstr(self, "/Contents/XPCServices/");
    if (!services) return 1;
    *services = 0;                      /* the app; the name is still behind it */
    snprintf(path, sizeof(path), "%s.environment", self);
    FILE *f = fopen(path, "r");
    while (f && fgets(line, sizeof(line), f)) {
        line[strcspn(line, "\n")] = 0;
        char *value = strchr(line, '=');
        if (value) {
            *value = 0;
            setenv(line, value + 1, 1);
        }
    }
    if (f) fclose(f);
    snprintf(path, sizeof(path), "%s/Contents/Extensions/%s.appex/Contents/MacOS/%s", self, name, name);
    execl(path, path, NULL);
    perror(path);
    return 1;
}
