/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Opening things (LSOpen.h, LSOpenDeprecated.h). An item opens in its
 * default application, found in Finch's application database; a URL in the
 * handler of its scheme; an application by itself.
 *
 * The app gets them in Apple events, as on macOS: 'odoc' for files, 'GURL'
 * for each other URL, 'oapp' for nothing, and 'rapp' for nothing if it's
 * already running (_FinchAESendOpen, CoreServices/AE). An app being launched
 * is made suspended and starts when its events are waiting for it. Without
 * finch-appleeventsd (the host's tests) there is nowhere to send them: a new
 * app then has the items on its command line, which Finch's AppKit reads
 * too, and a running one isn't told about them.
 *
 * A sandboxed app may open the files it's given, as macOS's Launch Services
 * lets it: each file goes with sandbox extensions for it (read, and
 * read-write). A new app has them in FINCH_SANDBOX_EXTENSIONS, which its
 * sandbox start (libsystem_secinit) consumes and removes; a running one in
 * the event, whose AE consumes them.
 */
#import "LaunchServices_Finch.h"
#include <dlfcn.h>
#include <fcntl.h>
#include <signal.h>
#include <spawn.h>

char *sandbox_extension_issue_file(const char *extension_class, const char *path, uint32_t flags);

/* The files' extensions, comma-separated, for FINCH_SANDBOX_EXTENSIONS. */
static NSString *
_LSExtensionsForItems(NSArray<NSURL *> *items)
{
    NSMutableArray *tokens = [NSMutableArray array];
    for (NSURL *u in items) {
        if (!u.isFileURL)
            continue;
        static const char *const classes[] = { "com.apple.app-sandbox.read", "com.apple.app-sandbox.read-write" };
        for (size_t i = 0; i < 2; i++) {
            char *t = sandbox_extension_issue_file(classes[i], u.fileSystemRepresentation, 0);
            if (t) {
                [tokens addObject:[NSString stringWithUTF8String:t]];
                free(t);
            }
        }
    }
    return tokens.count ? [tokens componentsJoinedByString:@","] : nil;
}

NSError *
_LSError(OSStatus status)
{
    return [NSError errorWithDomain:NSOSStatusErrorDomain code:status userInfo:nil];
}

/* Collects a launched child when it exits, so it doesn't linger as a zombie. */
static void
reap(pid_t pid)
{
    dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, pid, DISPATCH_PROC_EXIT,
                                                 dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    dispatch_source_set_event_handler(s, ^{
        int status;
        waitpid(pid, &status, WNOHANG);
        dispatch_source_cancel(s);
    });
    dispatch_source_set_cancel_handler(s, ^{
        dispatch_release(s);
    });
    dispatch_resume(s);
}

/* AE's part (CoreServices/AE/AETransport.c). AE links Launch Services, so it's looked up. */
#define AE_PATH "/System/Library/Frameworks/CoreServices.framework/Versions/A/Frameworks/AE.framework/Versions/A/AE"
static struct {
    bool (*available)(void);
    bool (*prepare)(pid_t pid);
    OSStatus (*send)(pid_t pid, CFArrayRef urls, uint32_t flags, CFStringRef extensions);
} ae;

static BOOL
events_available(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        void *h = dlopen(AE_PATH, RTLD_LAZY);
        if (h) {
            ae.available = dlsym(h, "_FinchAEAvailable");
            ae.prepare = dlsym(h, "_FinchAEPrepareLaunch");
            ae.send = dlsym(h, "_FinchAESendOpen");
        }
    });
    return ae.available && ae.prepare && ae.send && ae.available();
}

/* Tells a running app what to open (AE_Finch.h's flags). Also NSWorkspace's. */
FINCH_EXPORT OSStatus
_FinchLSSendOpen(pid_t pid, CFArrayRef items, uint32_t flags)
{
    @autoreleasepool {
        if (!events_available())
            return noErr; /* (it isn't told) */
        OSStatus e = ae.send(pid, items, flags, (CFStringRef)_LSExtensionsForItems((NSArray *)items));
        return e == procNotFound && !((NSArray *)items).count ? noErr : e; /* (it handles no events, and needn't) */
    }
}

/*
 * Starts a program with its arguments (the first its name), its environment and what it's
 * to open. An errno. The child is the caller's to wait for. Also NSWorkspace's.
 */
FINCH_EXPORT int
_FinchLSSpawn(const char *path, CFArrayRef arguments, CFDictionaryRef environment, CFArrayRef items, uint32_t flags, pid_t *outPID)
{
    @autoreleasepool {
        NSArray *urls = (NSArray *)items;
        NSMutableDictionary *env = [[(NSDictionary *)environment mutableCopy] autorelease];
        NSString *extensions = _LSExtensionsForItems(urls);
        if (extensions)
            env[@"FINCH_SANDBOX_EXTENSIONS"] = extensions;
        else
            [env removeObjectForKey:@"FINCH_SANDBOX_EXTENSIONS"];
        char **cenv = calloc(env.count + 1, sizeof *cenv);
        size_t k = 0;
        for (NSString *key in env) {
            id v = env[key];
            if ([key isKindOfClass:[NSString class]] && [v isKindOfClass:[NSString class]])
                cenv[k++] = strdup([[NSString stringWithFormat:@"%@=%@", key, v] UTF8String]);
        }
        BOOL events = events_available();
        pid_t pid = 0;
        int err;
        for (;;) {
            NSMutableArray *argv = [NSMutableArray arrayWithArray:(NSArray *)arguments];
            for (NSURL *u in events ? nil : urls)
                [argv addObject:u.isFileURL ? u.path : u.absoluteString];
            size_t n = argv.count;
            char **cargv = calloc(n + 1, sizeof *cargv);
            for (size_t i = 0; i < n; i++)
                cargv[i] = strdup([argv[i] UTF8String]);
            posix_spawnattr_t attr;
            posix_spawnattr_init(&attr);
            posix_spawnattr_setflags(&attr, POSIX_SPAWN_SETSID | (events ? POSIX_SPAWN_START_SUSPENDED : 0));
            posix_spawn_file_actions_t fa;
            posix_spawn_file_actions_init(&fa);
            posix_spawn_file_actions_addopen(&fa, 0, "/dev/null", O_RDONLY, 0);
            err = posix_spawn(&pid, path, &fa, &attr, cargv, cenv);
            posix_spawn_file_actions_destroy(&fa);
            posix_spawnattr_destroy(&attr);
            for (size_t i = 0; i < n; i++)
                free(cargv[i]);
            free(cargv);
            if (err || !events)
                break;
            OSStatus e = ae.prepare(pid) ? ae.send(pid, items, flags | 1 /* kFinchAEOpenLaunches */, NULL) : procNotFound;
            if (!e) {
                kill(pid, SIGCONT);
                break;
            }
            /* It can't be sent things after all: another, that never ran, with a command line. */
            int status;
            kill(pid, SIGKILL);
            waitpid(pid, &status, 0);
            events = NO;
        }
        for (size_t i = 0; i < k; i++)
            free(cenv[i]);
        free(cenv);
        if (!err && outPID)
            *outPID = pid;
        return err;
    }
}

/* (open: AE_Finch.h's flags) */
static OSStatus
launch(LSFinchApp *app, NSArray<NSURL *> *items, uint32_t open, BOOL another, NSDictionary *environment, NSArray *arguments,
       pid_t *outPID)
{
    if (!app)
        return kLSApplicationNotFoundErr;
    NSString *exe = app.executablePath;
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:exe])
        return kLSNoExecutableErr;
    if (!another) {
        pid_t running = _LSRunningPIDForApplication(app.path);
        if (running > 0) {
            if (outPID)
                *outPID = running;
            return _FinchLSSendOpen(running, (CFArrayRef)items, open);
        }
    }
    NSMutableArray *argv = [NSMutableArray arrayWithObject:exe];
    for (id a in arguments)
        if ([a isKindOfClass:[NSString class]])
            [argv addObject:a];
    NSMutableDictionary *env = [[[[NSProcessInfo processInfo] environment] mutableCopy] autorelease];
    id lsenv = app.info[@"LSEnvironment"];
    if ([lsenv isKindOfClass:[NSDictionary class]])
        [env addEntriesFromDictionary:lsenv];
    if (environment)
        [env addEntriesFromDictionary:environment];
    pid_t pid = 0;
    int err = _FinchLSSpawn(exe.fileSystemRepresentation, (CFArrayRef)argv, (CFDictionaryRef)env, (CFArrayRef)items, open, &pid);
    if (err)
        return (err == EACCES || err == ENOEXEC) ? kLSNoExecutableErr : kLSUnknownErr;
    reap(pid);
    if (outPID)
        *outPID = pid;
    return noErr;
}

OSStatus
_LSLaunch(LSFinchApp *app, NSArray<NSURL *> *items, LSLaunchFlags flags, NSDictionary *environment, NSArray *arguments,
          pid_t *outPID)
{
    uint32_t open = (flags & kLSLaunchDontSwitch ? 0 : 2 /* kFinchAEOpenActivates */) |
                    (flags & kLSLaunchAndPrint ? 4 /* kFinchAEOpenPrints */ : 0);
    return launch(app, items, open, (flags & kLSLaunchNewInstance) != 0, environment, arguments, outPID);
}

/*
 * Shows where files are, in the file viewer: the app the global default NSFileViewer names, or
 * Finch's Files. Also NSWorkspace's and open's.
 */
FINCH_EXPORT OSStatus
_FinchLSReveal(CFArrayRef items)
{
    @autoreleasepool {
        id chosen = [(id)CFPreferencesCopyAppValue(CFSTR("NSFileViewer"), kCFPreferencesCurrentApplication) autorelease];
        LSFinchApp *app = [chosen isKindOfClass:[NSString class]] ? [_LSApplicationsWithIdentifier(chosen) firstObject] : nil;
        if (!app)
            app = [_LSApplicationsWithIdentifier(@"org.finch.Files") firstObject];
        if (!app)
            return kLSApplicationNotFoundErr;
        return launch(app, (NSArray *)items, 2 | 8 /* kFinchAEOpenActivates, Reveals */, NO, nil, nil, NULL);
    }
}

/* What opens a URL: the app itself, its default app, or an error. */
static OSStatus
handler_for(NSURL *url, LSRolesMask roles, LSFinchApp **out, BOOL *isApp)
{
    *isApp = NO;
    if (url.isFileURL) {
        NSString *path = [[url URLByStandardizingPath] path];
        if (![[NSFileManager defaultManager] fileExistsAtPath:path])
            return fnfErr;
        if (_LSIsApplicationBundle(path)) {
            *out = _LSApplicationAtPath(path);
            *isApp = YES;
            return *out ? noErr : kLSApplicationNotFoundErr;
        }
        BOOL dir = NO, pkg = NO;
        NSString *type = _LSTypeOfItem(path, &dir, &pkg);
        *out = _LSDefaultApplicationForType(type, dir && !pkg ? nil : [path pathExtension], roles);
        return *out ? noErr : kLSApplicationNotFoundErr;
    }
    *out = url.scheme ? _LSDefaultApplicationForScheme(url.scheme, roles) : nil;
    return *out ? noErr : kLSApplicationNotFoundErr;
}

OSStatus
LSOpenCFURLRef(CFURLRef inURL, CFURLRef *outLaunchedURL)
{
    if (!inURL)
        return paramErr;
    @autoreleasepool {
        LSFinchApp *app = nil;
        BOOL isApp = NO;
        OSStatus e = handler_for((NSURL *)inURL, kLSRolesAll, &app, &isApp);
        if (!e)
            e = _LSLaunch(app, isApp ? @[] : @[ (NSURL *)inURL ], kLSLaunchDefaults, nil, nil, NULL);
        if (!e && outLaunchedURL)
            *outLaunchedURL = (CFURLRef)[app.URL retain];
        return e;
    }
}

OSStatus
LSOpenFromURLSpec(const LSLaunchURLSpec *inLaunchSpec, CFURLRef *outLaunchedURL)
{
    if (!inLaunchSpec || (!inLaunchSpec->appURL && !inLaunchSpec->itemURLs))
        return paramErr;
    @autoreleasepool {
        LSLaunchFlags flags = inLaunchSpec->launchFlags;
        NSArray *items = (NSArray *)inLaunchSpec->itemURLs ?: @[];
        if (inLaunchSpec->appURL) {
            NSURL *u = (NSURL *)inLaunchSpec->appURL;
            LSFinchApp *app = _LSApplicationAtPath([[u URLByStandardizingPath] path]);
            if (!app)
                return [[NSFileManager defaultManager] fileExistsAtPath:u.path] ? kLSApplicationNotFoundErr : fnfErr;
            OSStatus e = _LSLaunch(app, items, flags, nil, nil, NULL);
            if (!e && outLaunchedURL)
                *outLaunchedURL = (CFURLRef)[app.URL retain];
            return e;
        }
        /* each item in its own app, items for the same app together */
        NSMutableArray *apps = [NSMutableArray array], *groups = [NSMutableArray array];
        for (NSURL *u in items) {
            LSFinchApp *app = nil;
            BOOL isApp = NO;
            OSStatus e = handler_for(u, kLSRolesAll, &app, &isApp);
            if (e)
                return e;
            NSUInteger i = [apps indexOfObjectPassingTest:^BOOL(LSFinchApp *a, NSUInteger idx, BOOL *stop) {
                return [a.path isEqualToString:app.path];
            }];
            if (i == NSNotFound) {
                [apps addObject:app];
                [groups addObject:[NSMutableArray array]];
                i = apps.count - 1;
            }
            if (!isApp)
                [groups[i] addObject:u];
        }
        OSStatus result = noErr;
        for (NSUInteger i = 0; i < apps.count; i++) {
            OSStatus e = _LSLaunch(apps[i], groups[i], flags, nil, nil, NULL);
            if (e && !result)
                result = e;
        }
        if (!result && outLaunchedURL && apps.count)
            *outLaunchedURL = (CFURLRef)[[apps.lastObject URL] retain];
        return result;
    }
}

OSStatus
LSOpenFSRef(const FSRef *inRef, FSRef *outLaunchedRef)
{
    CFURLRef u = CFURLCreateFromFSRef(NULL, inRef);
    if (!u)
        return fnfErr;
    CFURLRef launched = NULL;
    OSStatus e = LSOpenCFURLRef(u, &launched);
    CFRelease(u);
    if (!e && launched && outLaunchedRef)
        CFURLGetFSRef(launched, outLaunchedRef);
    if (launched)
        CFRelease(launched);
    return e;
}

OSStatus
LSOpenFromRefSpec(const LSLaunchFSRefSpec *inLaunchSpec, FSRef *outLaunchedRef)
{
    if (!inLaunchSpec)
        return paramErr;
    NSMutableArray *items = [NSMutableArray array];
    for (ItemCount i = 0; i < inLaunchSpec->numDocs; i++) {
        CFURLRef u = CFURLCreateFromFSRef(NULL, &inLaunchSpec->itemRefs[i]);
        if (u) {
            [items addObject:(NSURL *)u];
            CFRelease(u);
        }
    }
    CFURLRef app = inLaunchSpec->appRef ? CFURLCreateFromFSRef(NULL, inLaunchSpec->appRef) : NULL;
    LSLaunchURLSpec spec = {app, (CFArrayRef)items, inLaunchSpec->passThruParams, inLaunchSpec->launchFlags,
                            inLaunchSpec->asyncRefCon};
    CFURLRef launched = NULL;
    OSStatus e = LSOpenFromURLSpec(&spec, &launched);
    if (app)
        CFRelease(app);
    if (!e && launched && outLaunchedRef)
        CFURLGetFSRef(launched, outLaunchedRef);
    if (launched)
        CFRelease(launched);
    return e;
}

OSStatus
LSOpenApplication(const LSApplicationParameters *appParams, ProcessSerialNumber *outPSN)
{
    if (!appParams || !appParams->application)
        return paramErr;
    @autoreleasepool {
        CFURLRef u = CFURLCreateFromFSRef(NULL, appParams->application);
        if (!u)
            return fnfErr;
        LSFinchApp *app = _LSApplicationAtPath([(NSURL *)u path]);
        CFRelease(u);
        pid_t pid = 0;
        OSStatus e = _LSLaunch(app, @[], appParams->flags, (NSDictionary *)appParams->environment,
                               (NSArray *)appParams->argv, &pid);
        if (!e && outPSN) {
            outPSN->highLongOfPSN = 1; /* (HIServices' Processes.c) */
            outPSN->lowLongOfPSN = (UInt32)pid;
        }
        return e;
    }
}

OSStatus
LSOpenItemsWithRole(const FSRef *inItems, CFIndex inItemCount, LSRolesMask inRole, const AEKeyDesc *inAEParam,
                    const LSApplicationParameters *inAppParams, ProcessSerialNumber *outPSNs, CFIndex inMaxPSNCount)
{
    for (CFIndex i = 0; i < inItemCount; i++) {
        OSStatus e = LSOpenFSRef(&inItems[i], NULL);
        if (e)
            return e;
    }
    return noErr;
}

OSStatus
LSOpenURLsWithRole(CFArrayRef inURLs, LSRolesMask inRole, const AEKeyDesc *inAEParam, const LSApplicationParameters *inAppParams,
                   ProcessSerialNumber *outPSNs, CFIndex inMaxPSNCount)
{
    for (NSURL *u in (NSArray *)inURLs) {
        OSStatus e = LSOpenCFURLRef((CFURLRef)u, NULL);
        if (e)
            return e;
    }
    return noErr;
}
