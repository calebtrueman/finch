/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* The HEVC decoder module, loaded the first time it is wanted; NULL on a system without it. */
#ifndef FINCH_HEVC_CLIENT_H
#define FINCH_HEVC_CLIENT_H

#include "FinchHEVC.h"
#include <dispatch/dispatch.h>
#include <dlfcn.h>

static inline const FinchHEVCInterface *
finch_hevc(void)
{
    static dispatch_once_t once;
    static const FinchHEVCInterface *found;
    dispatch_once(&once, ^{
        void *lib = dlopen(FINCH_HEVC_PATH, RTLD_LAZY | RTLD_LOCAL | RTLD_FIRST);
        const FinchHEVCInterface *(*get)(void) =
            lib ? (const FinchHEVCInterface *(*)(void))dlsym(lib, "finch_hevc_interface") : NULL;
        const FinchHEVCInterface *i = get ? get() : NULL;
        found = i && i->version == FINCH_HEVC_VERSION ? i : NULL;
    });
    return found;
}

#endif
