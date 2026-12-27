/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What the HEVC tests share. The decoder is a module a system need not have
 * (userland/HEVC). These tests pass with it and without it: they print the
 * same, and say which it was on standard error.
 */
#ifndef HEVC_TEST_H
#define HEVC_TEST_H

#include "imageio-dump.h"

/* With --without, start again without the module's folder, named "hevc", on the library path. */
static inline void
drop_module(int argc, char **argv)
{
    if (argc != 2 || strcmp(argv[1], "--without"))
        return;
    const char *path = getenv("DYLD_LIBRARY_PATH");
    if (path) {
        char *all = strdup(path), *rest = all, *kept = calloc(strlen(path) + 2, 1), *p;
        while ((p = strsep(&rest, ":"))) {
            size_t n = strlen(p);
            if (n >= 5 && !strcmp(p + n - 5, "/hevc"))
                continue;
            strcat(strcat(kept, *kept ? ":" : ""), p);
        }
        setenv("DYLD_LIBRARY_PATH", kept, 1);
    }
    char *again[] = {argv[0], NULL};
    execv(argv[0], again);
    abort();
}

/* Whether the framework `function` is from can decode HEVC: macOS's always can. */
static inline bool
can_decode(void *function)
{
    Dl_info info;
    dladdr(function, &info);
    bool can = !strncmp(info.dli_fname, "/System/", 8) || dlopen("/usr/lib/finch/libfinch_hevc.dylib", RTLD_LAZY);
    if (!can)
        fprintf(stderr, "(no HEVC decoder: testing that there are no pixels)\n");
    return can;
}

#endif
