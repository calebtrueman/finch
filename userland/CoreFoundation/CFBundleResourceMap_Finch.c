/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * A bundle's Resource Manager files (deprecated, but imported by old plug-ins): the
 * executable's name with "rsrc", or the executable's own resource fork, and
 * Localized.rsrc. The Resource Manager is CarbonCore's, loaded when first needed.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <dispatch/dispatch.h>
#include <dlfcn.h>
#include <sys/param.h>

#include "CFInternal.h"

#define FINCH_EXPORT __attribute__((visibility("default")))
#define RESOURCE_NOT_FOUND (-193)

typedef struct { unsigned char hidden[80]; } FileRef;
static int (*make_ref)(const unsigned char *path, FileRef *ref, unsigned char *directory);
static short (*open_fork)(const FileRef *, UniCharCount, const UniChar *, signed char, CFBundleRefNum *);
static void (*close_file)(CFBundleRefNum);
static void (*join_files)(CFBundleRefNum, CFBundleRefNum);

static bool
resource_manager(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen("/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/CarbonCore.framework/Versions/A/CarbonCore", RTLD_LAZY);
        if (!h)
            return;
        make_ref = (typeof(make_ref))dlsym(h, "FSPathMakeRef");
        open_fork = (typeof(open_fork))dlsym(h, "FSOpenResourceFile");
        close_file = (typeof(close_file))dlsym(h, "CloseResFile");
        join_files = (typeof(join_files))dlsym(h, "_FinchJoinResFiles");
    });
    return make_ref && open_fork && close_file && join_files;
}

static CFBundleRefNum
open_url(CFURLRef url, bool resource_fork)
{
    static const UniChar fork[] = {'R', 'E', 'S', 'O', 'U', 'R', 'C', 'E', '_', 'F', 'O', 'R', 'K'};
    unsigned char path[MAXPATHLEN];
    FileRef ref;
    CFBundleRefNum n = -1;
    if (!url || !CFURLGetFileSystemRepresentation(url, true, path, sizeof path) || !resource_manager() || make_ref(path, &ref, NULL) ||
        open_fork(&ref, resource_fork ? sizeof fork / sizeof *fork : 0, fork, 1 /* fsRdPerm */, &n))
        return -1;
    return n;
}

FINCH_EXPORT SInt32
CFBundleOpenBundleResourceFiles(CFBundleRef bundle, CFBundleRefNum *refNum, CFBundleRefNum *localizedRefNum)
{
    CFURLRef executable = CFBundleCopyExecutableURL(bundle);
    CFStringRef name = CFBundleGetValueForInfoDictionaryKey(bundle, kCFBundleExecutableKey);
    CFURLRef plain = name && CFGetTypeID(name) == CFStringGetTypeID() ? CFBundleCopyResourceURL(bundle, name, CFSTR("rsrc"), NULL) : NULL;
    CFURLRef localized = CFBundleCopyResourceURL(bundle, CFSTR("Localized"), CFSTR("rsrc"), NULL);
    CFBundleRefNum file = open_url(plain, false);
    if (file == -1)
        file = open_url(executable, true);
    CFBundleRefNum over = open_url(localized, false);
    if (executable) CFRelease(executable);
    if (plain) CFRelease(plain);
    if (localized) CFRelease(localized);
    if (refNum) *refNum = file;
    if (localizedRefNum) *localizedRefNum = over;
    return file == -1 && over == -1 ? RESOURCE_NOT_FOUND : 0;
}

FINCH_EXPORT CFBundleRefNum
CFBundleOpenBundleResourceMap(CFBundleRef bundle)
{
    CFBundleRefNum file, over;
    if (CFBundleOpenBundleResourceFiles(bundle, &file, &over))
        return -1;
    if (file == -1)
        return over;
    if (over != -1)
        join_files(file, over);
    return file;
}

FINCH_EXPORT void
CFBundleCloseBundleResourceMap(CFBundleRef bundle, CFBundleRefNum refNum)
{
    (void)bundle;
    if (refNum != -1 && resource_manager())
        close_file(refNum);
}
