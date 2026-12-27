/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * open: opens files, URLs and applications through Launch Services, as macOS's does.
 *
 *   open [-n] [-g] [-a application | -b bundle-identifier] [file or URL ...]
 *   open [-n] [-g] -a application | -b bundle-identifier --args argument ...
 *
 *   -a  the application to open them with: its path or its name
 *   -b  the same, by its bundle identifier
 *   -n  a new instance, even if it's running
 *   -g  don't bring a running application to the front
 *
 * macOS's -e, -t, -f, -F, -W, -R, -j, -h, -s, -u, -i, -o and --env aren't here yet.
 */
#import <CoreServices/CoreServices.h>
#import <Foundation/Foundation.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

#pragma clang diagnostic ignored "-Wdeprecated-declarations"

static int
usage(void)
{
    fputs("usage: open [-n] [-g] [-a application | -b bundle-identifier] [file or URL ...] [--args argument ...]\n", stderr);
    return 1;
}

static NSURL *
application(const char *name, const char *bundle)
{
    CFURLRef found = NULL;
    if (name && strchr(name, '/'))
        return [[NSFileManager defaultManager] fileExistsAtPath:@(name)] ? [NSURL fileURLWithPath:@(name)] : nil;
    NSString *file = name ? @(name) : nil;
    if (file && ![file.pathExtension isEqualToString:@"app"])
        file = [file stringByAppendingPathExtension:@"app"];
    LSFindApplicationForInfo(kLSUnknownCreator, bundle ? (CFStringRef)@(bundle) : NULL, (CFStringRef)file, NULL, &found);
    return [(NSURL *)found autorelease];
}

/* A URL if it has a scheme and isn't a file's name, or else a path. */
static NSURL *
item(const char *text)
{
    NSString *s = @(text);
    if (![[NSFileManager defaultManager] fileExistsAtPath:s]) {
        NSURL *u = [NSURL URLWithString:s];
        if (u.scheme)
            return u;
    }
    return [NSURL fileURLWithPath:s];
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        const char *name = NULL, *bundle = NULL;
        LSLaunchFlags flags = kLSLaunchDefaults;
        NSMutableArray *items = [NSMutableArray array], *arguments = nil;
        for (int i = 1; i < argc; i++) {
            const char *a = argv[i];
            if (arguments)
                [arguments addObject:@(a)];
            else if (!strcmp(a, "--args"))
                arguments = [NSMutableArray array];
            else if (!strcmp(a, "-a") && i + 1 < argc)
                name = argv[++i];
            else if (!strcmp(a, "-b") && i + 1 < argc)
                bundle = argv[++i];
            else if (!strcmp(a, "-n"))
                flags |= kLSLaunchNewInstance;
            else if (!strcmp(a, "-g"))
                flags |= kLSLaunchDontSwitch;
            else if (a[0] == '-')
                return usage();
            else
                [items addObject:item(a)];
        }
        if ((name && bundle) || (!name && !bundle && (!items.count || arguments)))
            return usage();
        if (arguments && items.count) {
            fputs("open: --args with things to open isn't supported yet\n", stderr);
            return 1;
        }
        for (NSURL *u in items)
            if (u.isFileURL && ![[NSFileManager defaultManager] fileExistsAtPath:u.path]) {
                fprintf(stderr, "The file %s does not exist.\n", u.path.UTF8String);
                return 1;
            }
        NSURL *app = nil;
        if (name || bundle) {
            app = application(name, bundle);
            if (!app) {
                fprintf(stderr, "Unable to find application %s\n", name ?: bundle);
                return 1;
            }
        }
        OSStatus e;
        if (arguments) {
            FSRef ref;
            LSApplicationParameters p = {.flags = flags, .application = &ref, .argv = (CFArrayRef)arguments};
            e = CFURLGetFSRef((CFURLRef)app, &ref) ? LSOpenApplication(&p, NULL) : fnfErr;
        } else {
            LSLaunchURLSpec spec = {.appURL = (CFURLRef)app, .itemURLs = (CFArrayRef)items, .launchFlags = flags};
            e = LSOpenFromURLSpec(&spec, NULL);
        }
        if (e == kLSApplicationNotFoundErr)
            fputs("No application knows how to open it.\n", stderr);
        else if (e)
            fprintf(stderr, "open: failed with error %d\n", (int)e);
        return e ? 1 : 0;
    }
}
