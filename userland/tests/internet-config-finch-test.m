/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Internet Config's preferences and its table of files. Finch only, and in a home folder of its own: they are the user's. */
#import <Carbon/Carbon.h>
#import <Foundation/Foundation.h>
#include <dlfcn.h>

#define P(...) printf(__VA_ARGS__)
static ICInstance ic;

static void
map(const char *name)
{
    Str255 s;
    s[0] = (UInt8)strlen(name);
    memcpy(s + 1, name, s[0]);
    ICMapEntry e;
    P("%s: %d", name, ICMapFilename(ic, s, &e));
    if (!ICMapFilename(ic, s, &e))
        P(" %x flags %x [%.*s] [%.*s] [%.*s]", e.fileType, e.flags, e.extension[0], e.extension + 1, e.MIMEType[0], e.MIMEType + 1, e.creatorAppName[0], e.creatorAppName + 1);
    P("\n");
}

int
main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    Dl_info info;
    dladdr((void *)ICSetPref, &info);
    if (!strncmp(info.dli_fname, "/System/", 8) && access("/usr/libexec/finch-windowserver", F_OK)) {
        P("this is for Finch's HIServices only\n");
        return 1;
    }
    @autoreleasepool {
        NSString *home = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-internet-config-%d", getpid()]];
        if (argc < 2) { /* the preferences' folder is settled when a process begins */
            [NSFileManager.defaultManager createDirectoryAtPath:[home stringByAppendingPathComponent:@"Library/Preferences"] withIntermediateDirectories:YES attributes:nil error:NULL];
            setenv("CFFIXED_USER_HOME", home.fileSystemRepresentation, 1);
            setenv("HOME", home.fileSystemRepresentation, 1);
            NSTask *task = [NSTask new];
            task.executableURL = [NSURL fileURLWithPath:NSProcessInfo.processInfo.arguments[0]];
            task.arguments = @[ home ];
            NSMutableDictionary *environment = [NSProcessInfo.processInfo.environment mutableCopy];
            environment[@"CFFIXED_USER_HOME"] = environment[@"HOME"] = home;
            for (NSString *name in @[ @"DYLD_FRAMEWORK_PATH", @"DYLD_LIBRARY_PATH" ])
                if (getenv(name.UTF8String))
                    environment[name] = @(getenv(name.UTF8String));
            task.environment = environment;
            [task launch];
            [task waitUntilExit];
            [NSFileManager.defaultManager removeItemAtPath:home error:NULL];
            return task.terminationStatus;
        }
        if (![NSHomeDirectory() isEqualToString:@(argv[1])]) {
            P("not in its own home folder\n");
            return 1;
        }
        ICStart(&ic, 'Fnch');
        long n = 0, seed = 0, after = 0, size = 0;
        Str255 name;
        ICAttr attributes = 0;
        char buffer[32] = "";
        ICCountPref(ic, &n);
        P("at first %ld", n);
        P(" %d", ICGetIndPref(ic, 1, name));
        P(" %.*s\n", name[0], name + 1);
        ICGetSeed(ic, &seed);
        P("get %d", ICGetPref(ic, "\pTest", &attributes, NULL, &size));
        P(" %x %ld delete %d\n", attributes, size, ICDeletePref(ic, "\pTest"));
        P("set %d\n", ICSetPref(ic, "\pTest", kICAttrVolatileMask, "abcdef", 6));
        P("seed moved %d\n", !ICGetSeed(ic, &after) && after != seed);
        P("size %d", ICGetPref(ic, "\pTest", &attributes, NULL, &size));
        P(" %x %ld\n", attributes, size);
        size = 3;
        P("three of it %d", ICGetPref(ic, "\pTest", &attributes, buffer, &size));
        P(" %ld %s\n", size, buffer);
        size = 32;
        P("all of it %d", ICGetPref(ic, "\pTest", &attributes, buffer, &size));
        P(" %ld %.6s\n", size, buffer);
        P("file in the home folder %d\n", [NSFileManager.defaultManager fileExistsAtPath:[@(argv[1]) stringByAppendingPathComponent:@"Library/Preferences/com.apple.internetconfig.plist"]]);
        P("lock %d", ICSetPref(ic, "\pTest", kICAttrLockedMask, NULL, 0));
        P(" set %d", ICSetPref(ic, "\pTest", kICAttrNoChange, "x", 1));
        P(" unlock %d set %d\n", ICSetPref(ic, "\pTest", 0, NULL, 0), ICSetPref(ic, "\pTest", kICAttrNoChange, "xy", 2));
        Handle handle = NewHandle(0), none = NULL;
        P("handle %d", ICFindPrefHandle(ic, "\pTest", &attributes, handle));
        P(" %ld %.2s; none %d", GetHandleSize(handle), *handle, ICGetPrefHandle(ic, "\pNone", &attributes, &none));
        P(" %ld\n", GetHandleSize(none));
        ICCountPref(ic, &n);
        P("count %ld", n);
        P(" delete %d", ICDeletePref(ic, "\pTest"));
        ICCountPref(ic, &n);
        P(" count %ld\n", n);

        P("mapping %d", ICFindPrefHandle(ic, "\pMapping", &attributes, handle));
        P(" default %d the same %d", ICGetDefaultPref(ic, "\pMapping", none), GetHandleSize(none) == GetHandleSize(handle) && !memcmp(*none, *handle, (size_t)GetHandleSize(none)));
        P(" count %d", ICCountMapEntries(ic, handle, &n));
        P(" many %d\n", n > 50);
        map("a.txt"), map("a.html"), map("a.PDF"), map("a.jpg"), map("a.tar.gz"), map("a.nosuchend");
        ICMapEntry mine;
        memset(&mine, 0, sizeof mine);
        memcpy(mine.extension, "\p.fnch", 6);
        mine.fileType = 'Fnch';
        ICAddMapEntry(ic, handle, &mine);
        P("with one more %d\n", ICSetPrefHandle(ic, "\pMapping", 0, handle));
        map("a.fnch");
        P("without the change %d\n", ICDeletePref(ic, "\pMapping"));
        map("a.fnch");
        P("profiles: another %d, away %d, set %d %d\n", ICAddProfile(ic, 1, &(ICProfileID){0}), ICDeleteProfile(ic, 1), ICSetCurrentProfile(ic, 1), ICSetCurrentProfile(ic, 2));
        long start = 0, end = 12;
        P("open what isn't a URL %d\n", ICLaunchURL(ic, "\p", "nothing here", 12, &start, &end));
        ICStop(ic);
    }
    return 0;
}
