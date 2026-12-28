/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSWorkspace, NSWorkspaceOpenConfiguration and NSRunningApplication, without
 * LaunchServices (docs/design/APPKIT.md). Apps are found by looking in the
 * application folders (/Applications, /System/Applications, ~/Applications
 * and their Utilities folders, /System/Library/CoreServices) and reading each
 * bundle's Info.plist: the bundle identifier, CFBundleDocumentTypes for the
 * files an app opens, CFBundleURLTypes for its URL schemes. An app is
 * launched by spawning its bundle's executable, and it's told what to open
 * by Apple events, new or already running (Launch Services' LSOpen.m). Other
 * processes are known by what the kernel says of them (proc_pidpath) and
 * their bundle's Info.plist: those inside an app bundle are "running
 * applications".
 *
 * The icons are Finch's own, drawn in code (FinchIconImage): a generic app,
 * folder, document and volume.
 */
#import "FinchAppleEvents.h"
#import "FinchPanels.h"
#include <fcntl.h>
#include <sys/mount.h>
#include <sys/event.h>
#include "IconServices/FinchIconArt.h"

static void watch_display_options(void);
#import <UniformTypeIdentifiers/UniformTypeIdentifiers.h>
#include <dlfcn.h>
#include <libproc.h>
#include <signal.h>
#include <spawn.h>
#include <sys/sysctl.h>

/* Launch Services' own (CoreServices/LaunchServices/LSOpen.m), not in the SDK's stub */
static int
ls_spawn(const char *path, NSArray *arguments, NSDictionary *environment, NSArray *urls, uint32_t flags, pid_t *pid)
{
    static int (*spawn)(const char *, CFArrayRef, CFDictionaryRef, CFArrayRef, uint32_t, pid_t *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ spawn = dlsym(RTLD_DEFAULT, "_FinchLSSpawn"); });
    return spawn ? spawn(path, (CFArrayRef)arguments, (CFDictionaryRef)environment, (CFArrayRef)urls, flags, pid) : ENOSYS;
}

static OSStatus
ls_send_open(pid_t pid, NSArray *urls, uint32_t flags)
{
    static OSStatus (*send)(pid_t, CFArrayRef, uint32_t);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ send = dlsym(RTLD_DEFAULT, "_FinchLSSendOpen"); });
    return send ? send(pid, (CFArrayRef)urls, flags) : noErr;
}

/* The flags of both (AE_Finch.h) */
enum { OPEN_ACTIVATES = 2, OPEN_PRINTS = 4 };

NSString *const NSWorkspaceApplicationKey = @"NSWorkspaceApplicationKey";
NSNotificationName NSWorkspaceWillLaunchApplicationNotification = @"NSWorkspaceWillLaunchApplicationNotification";
NSNotificationName NSWorkspaceDidLaunchApplicationNotification = @"NSWorkspaceDidLaunchApplicationNotification";
NSNotificationName NSWorkspaceDidTerminateApplicationNotification = @"NSWorkspaceDidTerminateApplicationNotification";
NSNotificationName const NSWorkspaceDidHideApplicationNotification = @"NSWorkspaceDidHideApplicationNotification";
NSNotificationName const NSWorkspaceDidUnhideApplicationNotification = @"NSWorkspaceDidUnhideApplicationNotification";
NSNotificationName const NSWorkspaceDidActivateApplicationNotification = @"NSWorkspaceDidActivateApplicationNotification";
NSNotificationName const NSWorkspaceDidDeactivateApplicationNotification =
    @"NSWorkspaceDidDeactivateApplicationNotification";
NSString *const NSWorkspaceVolumeLocalizedNameKey = @"NSWorkspaceVolumeLocalizedNameKey";
NSString *const NSWorkspaceVolumeURLKey = @"NSWorkspaceVolumeURLKey";
NSString *const NSWorkspaceVolumeOldLocalizedNameKey = @"NSWorkspaceVolumeOldLocalizedNameKey";
NSString *const NSWorkspaceVolumeOldURLKey = @"NSWorkspaceVolumeOldURLKey";
NSNotificationName NSWorkspaceDidMountNotification = @"NSWorkspaceDidMountNotification";
NSNotificationName NSWorkspaceDidUnmountNotification = @"NSWorkspaceDidUnmountNotification";
NSNotificationName NSWorkspaceWillUnmountNotification = @"NSWorkspaceWillUnmountNotification";
NSNotificationName const NSWorkspaceDidRenameVolumeNotification = @"NSWorkspaceDidRenameVolumeNotification";
NSNotificationName const NSWorkspaceWillPowerOffNotification = @"NSWorkspaceWillPowerOffNotification";
NSNotificationName NSWorkspaceWillSleepNotification = @"NSWorkspaceWillSleepNotification";
NSNotificationName NSWorkspaceDidWakeNotification = @"NSWorkspaceDidWakeNotification";
NSNotificationName const NSWorkspaceScreensDidSleepNotification = @"NSWorkspaceScreensDidSleepNotification";
NSNotificationName const NSWorkspaceScreensDidWakeNotification = @"NSWorkspaceScreensDidWakeNotification";
NSNotificationName NSWorkspaceSessionDidBecomeActiveNotification = @"NSWorkspaceSessionDidBecomeActiveNotification";
NSNotificationName NSWorkspaceSessionDidResignActiveNotification = @"NSWorkspaceSessionDidResignActiveNotification";
NSNotificationName const NSWorkspaceDidChangeFileLabelsNotification = @"NSWorkspaceDidChangeFileLabelsNotification";
NSNotificationName const NSWorkspaceActiveSpaceDidChangeNotification = @"NSWorkspaceActiveSpaceDidChangeNotification";
NSNotificationName const NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification =
    @"NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification";
NSNotificationName const NSWorkspaceAccessibilityFocusedElementDidChangeNotification =
    @"NSWorkspaceAccessibilityFocusedElementDidChangeNotification";
NSNotificationName const NSWorkspaceIconAppearanceConfigurationDidChangeNotification =
    @"NSWorkspaceIconAppearanceConfigurationDidChangeNotification";
NSNotificationName const NSWorkspaceMenuBarAppearanceDidChangeNotification =
    @"NSWorkspaceMenuBarAppearanceDidChangeNotification";
NSWorkspaceDesktopImageOptionKey const NSWorkspaceDesktopImageScalingKey = @"NSWorkspaceDesktopImageScalingKey";
NSWorkspaceDesktopImageOptionKey const NSWorkspaceDesktopImageAllowClippingKey =
    @"NSWorkspaceDesktopImageAllowClippingKey";
NSWorkspaceDesktopImageOptionKey const NSWorkspaceDesktopImageFillColorKey = @"NSWorkspaceDesktopImageFillColorKey";
NSString *const NSWorkspaceDesktopImageAllSpacesKey = @"NSWorkspaceDesktopImageAllSpacesKey";
NSWorkspaceLaunchConfigurationKey const NSWorkspaceLaunchConfigurationAppleEvent =
    @"NSWorkspaceLaunchConfigurationAppleEvent";
NSWorkspaceLaunchConfigurationKey const NSWorkspaceLaunchConfigurationArguments =
    @"NSWorkspaceLaunchConfigurationArguments";
NSWorkspaceLaunchConfigurationKey const NSWorkspaceLaunchConfigurationEnvironment =
    @"NSWorkspaceLaunchConfigurationEnvironment";
NSWorkspaceLaunchConfigurationKey const NSWorkspaceLaunchConfigurationArchitecture =
    @"NSWorkspaceLaunchConfigurationArchitecture";
NSWorkspaceFileOperationName NSWorkspaceMoveOperation = @"move";
NSWorkspaceFileOperationName NSWorkspaceCopyOperation = @"copy";
NSWorkspaceFileOperationName NSWorkspaceLinkOperation = @"link";
NSWorkspaceFileOperationName NSWorkspaceCompressOperation = @"compress";
NSWorkspaceFileOperationName NSWorkspaceDecompressOperation = @"decompress";
NSWorkspaceFileOperationName NSWorkspaceEncryptOperation = @"encrypt";
NSWorkspaceFileOperationName NSWorkspaceDecryptOperation = @"decrypt";
NSWorkspaceFileOperationName NSWorkspaceDestroyOperation = @"destroy";
NSWorkspaceFileOperationName NSWorkspaceRecycleOperation = @"recycle";
NSWorkspaceFileOperationName NSWorkspaceDuplicateOperation = @"duplicate";
NSNotificationName NSWorkspaceDidPerformFileOperationNotification = @"NSWorkspaceDidPerformFileOperationNotification";
NSString *NSPlainFileType = @"";
NSString *NSDirectoryFileType = @"NXDirectoryFileType";
NSString *NSApplicationFileType = @"app";
NSString *NSFilesystemFileType = @"NXFilesystemFileType";
NSString *NSShellCommandFileType = @"NXShellCommandFileType";

#pragma mark - Types and icons

Class
FinchUTTypeClass(void)
{
    static Class cls;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        cls = objc_getClass("UTType");
        if (!cls) {
            dlopen("/System/Library/Frameworks/UniformTypeIdentifiers.framework/UniformTypeIdentifiers",
                   RTLD_LAZY | RTLD_GLOBAL);
            cls = objc_getClass("UTType");
        }
    });
    return cls;
}

static UTType *
type_named(NSString *identifier)
{
    return identifier ? [FinchUTTypeClass() typeWithIdentifier:identifier] : nil;
}

static UTType *
type_of_url(NSURL *url)
{
    FinchUTTypeClass();  /* NSURL's content type needs it loaded */
    UTType *t = nil;
    [url getResourceValue:&t forKey:NSURLContentTypeKey error:NULL];
    return t;
}

static void
fill_round_rect(NSRect r, CGFloat radius, NSColor *color)
{
    [color setFill];
    [[NSBezierPath bezierPathWithRoundedRect:r xRadius:radius yRadius:radius] fill];
}

static NSColor *
rgb(CGFloat r, CGFloat g, CGFloat b)
{
    return [NSColor colorWithSRGBRed:r green:g blue:b alpha:1];
}

static void
draw_icon(FinchIconKind kind, NSRect b)
{
    CGFloat s = b.size.width, x = b.origin.x, y = b.origin.y;
    switch (kind) {
    case FinchIconApplication:
    case FinchIconFolder:
    case FinchIconDocument:
    case FinchIconVolume:
        FinchDrawIconArt([[NSGraphicsContext currentContext] CGContext],
                         kind == FinchIconApplication ? FinchArtApplication
                         : kind == FinchIconFolder    ? FinchArtFolder
                         : kind == FinchIconVolume    ? FinchArtVolume
                                                      : FinchArtDocument,
                         b);
        break;
    case FinchIconCaution: {
        NSBezierPath *p = [NSBezierPath bezierPath];
        [p moveToPoint:NSMakePoint(x + s * 0.5, y + s * 0.92)];
        [p lineToPoint:NSMakePoint(x + s * 0.96, y + s * 0.10)];
        [p lineToPoint:NSMakePoint(x + s * 0.04, y + s * 0.10)];
        [p closePath];
        [p setLineJoinStyle:NSLineJoinStyleRound];
        [p setLineWidth:s * 0.08];
        [rgb(1.0, 0.80, 0.0) set];
        [p fill];
        [p stroke];
        [rgb(0.15, 0.15, 0.15) setFill];
        fill_round_rect(NSMakeRect(x + s * 0.455, y + s * 0.38, s * 0.09, s * 0.36), s * 0.04, rgb(0.15, 0.15, 0.15));
        fill_round_rect(NSMakeRect(x + s * 0.45, y + s * 0.18, s * 0.10, s * 0.10), s * 0.05, rgb(0.15, 0.15, 0.15));
        break;
    }
    }
}

NSImage *
FinchIconImage(FinchIconKind kind, CGFloat size)
{
    return [NSImage imageWithSize:NSMakeSize(size, size) flipped:NO
                   drawingHandler:^BOOL(NSRect r) {
                       draw_icon(kind, r);
                       return YES;
                   }];
}

NSImage *
FinchApplicationIcon(void)
{
    NSImage *i = [NSApp applicationIconImage];
    if (!i)
        i = [NSImage imageNamed:NSImageNameApplicationIcon];
    if (!i)
        i = FinchIconImage(FinchIconApplication, 128);
    return i;
}

/* An image of another drawn at `size` (not a copy: NSCustomImageRep's copies share their handler). */
static NSImage *
sized(NSImage *i, CGFloat size)
{
    if (NSEqualSizes([i size], NSMakeSize(size, size)))
        return i;
    return [NSImage imageWithSize:NSMakeSize(size, size) flipped:NO
                   drawingHandler:^BOOL(NSRect r) {
                       [i drawInRect:r fromRect:NSZeroRect operation:NSCompositingOperationSourceOver fraction:1];
                       return YES;
                   }];
}

/* The icon an app bundle names in its Info.plist, if Finch can read it. */
static NSImage *
bundle_icon(NSURL *app, NSDictionary *info)
{
    NSString *name = info[@"CFBundleIconFile"];
    if (![name isKindOfClass:[NSString class]] || !name.length)
        return nil;
    NSURL *res = [app URLByAppendingPathComponent:@"Contents/Resources"];
    NSURL *u = [res URLByAppendingPathComponent:name];
    if (!name.pathExtension.length)
        u = [u URLByAppendingPathExtension:@"icns"];
    NSImage *i = [[[NSImage alloc] initWithContentsOfURL:u] autorelease];
    return [[i representations] count] ? i : nil;
}

#pragma mark - Apps on disk

static NSDictionary *
app_info(NSURL *app)
{
    NSDictionary *d = [NSDictionary dictionaryWithContentsOfURL:[app URLByAppendingPathComponent:@"Contents/Info.plist"]];
    if (!d)
        d = [NSDictionary dictionaryWithContentsOfURL:[app URLByAppendingPathComponent:@"Info.plist"]];
    return d;
}

/* The icon file of the app that runs, or nil. */
NSImage *
FinchMainBundleIcon(void)
{
    static NSImage *icon;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSBundle *b = [NSBundle mainBundle];
        NSImage *i = [[b bundlePath] hasSuffix:@".app"] ? bundle_icon([b bundleURL], [b infoDictionary]) : nil;
        icon = i ? [sized(i, 128) retain] : nil;
    });
    return icon;
}

static NSURL *
app_executable(NSURL *app, NSDictionary *info)
{
    NSString *exe = info[@"CFBundleExecutable"];
    if (![exe isKindOfClass:[NSString class]] || !exe.length)
        exe = [[app lastPathComponent] stringByDeletingPathExtension];
    NSURL *u = [app URLByAppendingPathComponent:[@"Contents/MacOS" stringByAppendingPathComponent:exe]];
    if (![[NSFileManager defaultManager] isExecutableFileAtPath:[u path]]) {
        NSURL *flat = [app URLByAppendingPathComponent:exe];
        if ([[NSFileManager defaultManager] isExecutableFileAtPath:[flat path]])
            return flat;
    }
    return u;
}

static NSArray<NSURL *> *
app_folders(void)
{
    NSMutableArray *a = [NSMutableArray array];
    for (NSString *p in @[ @"/Applications", @"/Applications/Utilities", @"/System/Applications",
                           @"/System/Applications/Utilities", @"/System/Library/CoreServices" ])
        [a addObject:[NSURL fileURLWithPath:p isDirectory:YES]];
    NSString *home = NSHomeDirectory();
    [a addObject:[NSURL fileURLWithPath:[home stringByAppendingPathComponent:@"Applications"] isDirectory:YES]];
    [a addObject:[NSURL fileURLWithPath:[home stringByAppendingPathComponent:@"Applications/Utilities"]
                            isDirectory:YES]];
    return a;
}

/* Every app bundle in the application folders, in search order. */
static NSArray<NSURL *> *
all_apps(void)
{
    NSMutableArray *a = [NSMutableArray array];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (NSURL *dir in app_folders()) {
        NSArray *items = [fm contentsOfDirectoryAtURL:dir includingPropertiesForKeys:nil options:0 error:NULL];
        items = [items sortedArrayUsingComparator:^NSComparisonResult(NSURL *x, NSURL *y) {
            return [[x lastPathComponent] compare:[y lastPathComponent]];
        }];
        for (NSURL *u in items)
            if ([[[u pathExtension] lowercaseString] isEqualToString:@"app"])
                [a addObject:u];
    }
    return a;
}

static NSArray<NSURL *> *
apps_with_identifier(NSString *identifier)
{
    NSMutableArray *a = [NSMutableArray array];
    if (!identifier.length)
        return a;
    if ([identifier caseInsensitiveCompare:@"com.apple.finder"] == NSOrderedSame) {
        /* the file viewer, whichever it is: Launch Services knows */
        static CFArrayRef (*find)(CFStringRef, CFErrorRef *);
        static dispatch_once_t once;
        dispatch_once(&once, ^{ find = dlsym(RTLD_DEFAULT, "LSCopyApplicationURLsForBundleIdentifier"); });
        return find ? [(NSArray *)find((CFStringRef)identifier, NULL) autorelease] ?: a : a;
    }
    NSBundle *main = [NSBundle mainBundle];
    if ([[main bundleIdentifier] caseInsensitiveCompare:identifier] == NSOrderedSame &&
        [[[main bundlePath] pathExtension] isEqualToString:@"app"])
        [a addObject:[main bundleURL]];
    for (NSURL *u in all_apps()) {
        NSString *bid = app_info(u)[@"CFBundleIdentifier"];
        if ([bid isKindOfClass:[NSString class]] && [bid caseInsensitiveCompare:identifier] == NSOrderedSame &&
            ![a containsObject:u])
            [a addObject:u];
    }
    return a;
}

/*
 * How well an app's CFBundleDocumentTypes take a type (or a file's extension):
 * 0 not at all; then, as LaunchServices ranks them, a claim on everything
 * ("*", public.item, public.data, public.content) below an "Alternate" one,
 * below "Default", below "Owner". LSHandlerRank "None" doesn't count.
 */
static int
app_rank(NSDictionary *info, UTType *type, NSString *ext)
{
    static NSSet *generic;
    if (!generic)
        generic = [[NSSet alloc] initWithObjects:@"public.item", @"public.data", @"public.content", @"*", nil];
    int best = 0;
    for (NSDictionary *d in info[@"CFBundleDocumentTypes"]) {
        if (![d isKindOfClass:[NSDictionary class]])
            continue;
        NSString *rank = d[@"LSHandlerRank"];
        if ([rank isEqual:@"None"])
            continue;
        int r = [rank isEqual:@"Owner"] ? 4 : [rank isEqual:@"Alternate"] ? 2 : 3;
        for (NSString *t in d[@"LSItemContentTypes"]) {
            if (![t isKindOfClass:[NSString class]])
                continue;
            UTType *ut = type_named(t);
            if (ut && type && [type conformsToType:ut])
                best = MAX(best, [generic containsObject:[t lowercaseString]] ? 1 : r);
        }
        for (NSString *e in d[@"CFBundleTypeExtensions"]) {
            if (![e isKindOfClass:[NSString class]])
                continue;
            if ([e isEqualToString:@"*"])
                best = MAX(best, 1);
            else if (ext.length && [e caseInsensitiveCompare:ext] == NSOrderedSame)
                best = MAX(best, r);
        }
    }
    return best;
}

static BOOL
app_handles_scheme(NSDictionary *info, NSString *scheme)
{
    for (NSDictionary *d in info[@"CFBundleURLTypes"])
        if ([d isKindOfClass:[NSDictionary class]])
            for (NSString *s in d[@"CFBundleURLSchemes"])
                if ([s isKindOfClass:[NSString class]] && [s caseInsensitiveCompare:scheme] == NSOrderedSame)
                    return YES;
    return NO;
}

/* Apps that open a type, best first; `specific` leaves out those that only claim everything. */
static NSArray<NSURL *> *
apps_for_type(UTType *type, NSString *ext, BOOL specific)
{
    NSMutableArray *a = [NSMutableArray array];
    if (!type && !ext)
        return a;
    NSMutableArray *ranks = [NSMutableArray array];
    for (NSURL *u in all_apps()) {
        int r = app_rank(app_info(u), type, ext);
        if (r > (specific ? 1 : 0)) {
            NSUInteger i = 0;
            while (i < ranks.count && [ranks[i] intValue] >= r)
                i++;
            [ranks insertObject:@(r) atIndex:i];
            [a insertObject:u atIndex:i];
        }
    }
    return a;
}

static NSArray<NSURL *> *
apps_for_url(NSURL *url, BOOL specific)
{
    if ([url isFileURL]) {
        NSNumber *pkg = nil;
        [url getResourceValue:&pkg forKey:NSURLIsApplicationKey error:NULL];
        if ([pkg boolValue])
            return @[];
        UTType *type = type_of_url(url);
        /* (a folder isn't of the type its name ends in) */
        return apps_for_type(type, [type conformsToType:type_named(@"public.folder")] ? nil : [url pathExtension], specific);
    }
    NSMutableArray *a = [NSMutableArray array];
    NSString *scheme = [url scheme];
    if (!scheme.length)
        return a;
    for (NSURL *u in all_apps())
        if (app_handles_scheme(app_info(u), scheme))
            [a addObject:u];
    return a;
}

/* `apps` with the one the user has chosen, if any, first: Launch Services' (LSInfo.m) has that. */
static NSArray<NSURL *> *
chosen_first(NSArray<NSURL *> *apps, CFURLRef chosen)
{
    NSURL *first = [(NSURL *)chosen autorelease];
    if (!first)
        return apps;
    NSString *path = [[first URLByResolvingSymlinksInPath] path];
    NSMutableArray *a = [NSMutableArray arrayWithObject:first];
    for (NSURL *u in apps) {
        if ([[[u URLByResolvingSymlinksInPath] path] isEqualToString:path])
            [a replaceObjectAtIndex:0 withObject:u];
        else
            [a addObject:u];
    }
    return a;
}

static NSArray<NSURL *> *
default_first_for_url(NSArray<NSURL *> *apps, NSURL *url)
{
    static CFURLRef (*find)(CFURLRef, uint32_t, CFErrorRef *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ find = dlsym(RTLD_DEFAULT, "LSCopyDefaultApplicationURLForURL"); });
    return find && url ? chosen_first(apps, find((CFURLRef)url, UINT32_MAX /* kLSRolesAll */, NULL)) : apps;
}

static NSArray<NSURL *> *
default_first_for_type(NSArray<NSURL *> *apps, UTType *type)
{
    static CFURLRef (*find)(CFStringRef, uint32_t, CFErrorRef *);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ find = dlsym(RTLD_DEFAULT, "LSCopyDefaultApplicationURLForContentType"); });
    return find && type ? chosen_first(apps, find((CFStringRef)[type identifier], UINT32_MAX, NULL)) : apps;
}

static NSError *
ws_error(NSInteger code, NSURL *url, NSString *description)
{
    NSMutableDictionary *ui = [NSMutableDictionary dictionary];
    if (url)
        ui[NSURLErrorKey] = url;
    if (description)
        ui[NSLocalizedDescriptionKey] = description;
    return [NSError errorWithDomain:NSCocoaErrorDomain code:code userInfo:ui];
}

#pragma mark - NSRunningApplication

@interface NSRunningApplication ()
- (instancetype)_finchInitWithPID:(pid_t)pid;
- (instancetype)_finchInitWithPID:(pid_t)pid bundle:(NSString *)app executable:(NSString *)exe;
- (void)_finchSetTerminated;
@end

static NSString *
path_for_pid(pid_t pid)
{
    char buf[PROC_PIDPATHINFO_MAXSIZE];
    if (proc_pidpath(pid, buf, sizeof buf) <= 0)
        return nil;
    return [[NSFileManager defaultManager] stringWithFileSystemRepresentation:buf length:strlen(buf)];
}

/* The app bundle an executable is in: .../X.app/Contents/MacOS/x. */
static NSString *
bundle_of_executable(NSString *path)
{
    NSString *macos = [path stringByDeletingLastPathComponent];
    NSString *contents = [macos stringByDeletingLastPathComponent];
    NSString *app = [contents stringByDeletingLastPathComponent];
    if ([[macos lastPathComponent] isEqualToString:@"MacOS"] && [[contents lastPathComponent] isEqualToString:@"Contents"] &&
        [[[app pathExtension] lowercaseString] isEqualToString:@"app"])
        return app;
    return nil;
}

static NSMutableDictionary *launched;  /* pid -> NSRunningApplication, for apps this process launched */

@implementation NSRunningApplication {
    pid_t _pid;
    NSString *_bundleIdentifier;
    NSURL *_bundleURL;
    NSURL *_executableURL;
    NSString *_localizedName;
    NSDate *_launchDate;
    NSApplicationActivationPolicy _policy;
    BOOL _terminated;
    BOOL _current;
}

- (instancetype)_finchInitWithPID:(pid_t)pid
{
    return [self _finchInitWithPID:pid bundle:nil executable:nil];
}

/* An app given its bundle and executable (as launched: a script's process is its interpreter's). */
- (instancetype)_finchInitWithPID:(pid_t)pid bundle:(NSString *)knownApp executable:(NSString *)knownExe
{
    if (!(self = [super init]))
        return nil;
    _pid = pid;
    _current = pid == getpid();
    NSString *exe = nil;
    NSDictionary *info = nil;
    if (_current) {
        NSBundle *main = [NSBundle mainBundle];
        exe = [[main executablePath] stringByResolvingSymlinksInPath] ?: path_for_pid(pid);
        info = [main infoDictionary];
        _bundleIdentifier = [[main bundleIdentifier] copy];
        if ([[[main bundlePath] pathExtension] isEqualToString:@"app"])
            _bundleURL = [[main bundleURL] retain];
        else if (exe)
            _bundleURL = [[NSURL fileURLWithPath:exe isDirectory:YES] retain];  /* as Apple's, for a tool */
        if (NSApp)
            _policy = [NSApp activationPolicy];
        else
            _policy = [info[@"LSBackgroundOnly"] boolValue] ? NSApplicationActivationPolicyProhibited
                      : [info[@"LSUIElement"] boolValue]    ? NSApplicationActivationPolicyAccessory
                                                            : NSApplicationActivationPolicyRegular;
    } else {
        exe = knownExe ?: path_for_pid(pid);
        NSString *app = knownApp ?: (exe ? bundle_of_executable(exe) : nil);
        if (!app) {
            [self release];
            return nil;
        }
        _bundleURL = [[NSURL fileURLWithPath:app isDirectory:YES] retain];
        info = app_info(_bundleURL);
        id bid = info[@"CFBundleIdentifier"];
        _bundleIdentifier = [bid isKindOfClass:[NSString class]] ? [bid copy] : nil;
        _policy = [info[@"LSBackgroundOnly"] boolValue] ? NSApplicationActivationPolicyProhibited
                  : [info[@"LSUIElement"] boolValue]    ? NSApplicationActivationPolicyAccessory
                                                        : NSApplicationActivationPolicyRegular;
    }
    if (exe)
        _executableURL = [[NSURL fileURLWithPath:exe isDirectory:NO] retain];
    id name = info[@"CFBundleDisplayName"] ?: info[@"CFBundleName"];
    if (![name isKindOfClass:[NSString class]] || ![name length])
        name = _bundleURL && [[[_bundleURL path] pathExtension] isEqualToString:@"app"]
                   ? [[[_bundleURL path] lastPathComponent] stringByDeletingPathExtension]
                   : [exe lastPathComponent];
    _localizedName = [name copy];
    if ([[[_bundleURL path] pathExtension] isEqualToString:@"app"]) {
        struct proc_bsdinfo bi;
        if (proc_pidinfo(pid, PROC_PIDTBSDINFO, 0, &bi, sizeof bi) == sizeof bi)
            _launchDate = [[NSDate alloc] initWithTimeIntervalSince1970:bi.pbi_start_tvsec +
                                                                        bi.pbi_start_tvusec / 1e6];
    }
    return self;
}

- (void)dealloc
{
    [_bundleIdentifier release];
    [_bundleURL release];
    [_executableURL release];
    [_localizedName release];
    [_launchDate release];
    [super dealloc];
}

+ (instancetype)currentApplication
{
    return [[[self alloc] _finchInitWithPID:getpid()] autorelease];
}

+ (instancetype)runningApplicationWithProcessIdentifier:(pid_t)pid
{
    if (pid <= 0)
        return nil;
    @synchronized([NSRunningApplication class]) {
        NSRunningApplication *a = launched[@(pid)];
        if (a && !a->_terminated)
            return [[a retain] autorelease];
    }
    if (pid != getpid() && kill(pid, 0) != 0 && errno == ESRCH)
        return nil;
    return [[[self alloc] _finchInitWithPID:pid] autorelease];
}

+ (NSArray<NSRunningApplication *> *)_finchAll
{
    NSMutableArray *a = [NSMutableArray array];
    int n = proc_listallpids(NULL, 0);
    if (n <= 0)
        return @[ [self currentApplication] ];
    pid_t *pids = calloc(n + 64, sizeof *pids);
    n = proc_listallpids(pids, (int)((n + 64) * sizeof *pids));
    NSMutableArray *sorted = [NSMutableArray array];
    for (int i = 0; i < n; i++)
        [sorted addObject:@(pids[i])];
    free(pids);
    [sorted sortUsingSelector:@selector(compare:)];
    for (NSNumber *p in sorted) {
        NSRunningApplication *r = [self runningApplicationWithProcessIdentifier:[p intValue]];
        if (r)
            [a addObject:r];
    }
    return a;
}

+ (NSArray<NSRunningApplication *> *)runningApplicationsWithBundleIdentifier:(NSString *)bundleIdentifier
{
    NSMutableArray *a = [NSMutableArray array];
    if ([bundleIdentifier caseInsensitiveCompare:@"com.apple.finder"] == NSOrderedSame) {
        /* the file viewer, whatever its own identifier is */
        NSURL *viewer = [[apps_with_identifier(bundleIdentifier) firstObject] URLByResolvingSymlinksInPath];
        for (NSRunningApplication *r in viewer ? [self _finchAll] : @[])
            if ([[[r bundleURL] URLByResolvingSymlinksInPath] isEqual:viewer])
                [a addObject:r];
        return a;
    }
    for (NSRunningApplication *r in [self _finchAll])
        if (r->_bundleIdentifier && [r->_bundleIdentifier caseInsensitiveCompare:bundleIdentifier] == NSOrderedSame)
            [a addObject:r];
    return a;
}

+ (void)terminateAutomaticallyTerminableApplications {}

- (BOOL)isEqual:(id)other
{
    return other == self || ([other isKindOfClass:[NSRunningApplication class]] &&
                             ((NSRunningApplication *)other)->_pid == _pid);
}

- (NSUInteger)hash { return (NSUInteger)_pid; }

- (NSString *)description
{
    return [NSString stringWithFormat:@"<%@: %p (%@ - %d)>", [self className], self, _bundleIdentifier, _pid];
}

- (void)_finchSetTerminated
{
    [self willChangeValueForKey:@"terminated"];
    _terminated = YES;
    [self didChangeValueForKey:@"terminated"];
}

- (BOOL)isTerminated
{
    if (_terminated)
        return YES;
    if (_current)
        return NO;
    return kill(_pid, 0) != 0 && errno == ESRCH;
}

- (BOOL)isFinishedLaunching
{
    if (_current)
        return NSApp && [[[_bundleURL path] pathExtension] isEqualToString:@"app"];
    return ![self isTerminated];
}

- (BOOL)isHidden { return _current ? [NSApp isHidden] : NO; }
- (BOOL)isActive
{
    if (_current)
        return [NSApp isActive];
    FWSInputState st;
    return FWSGetInputState(&st) && st.active_pid == _pid;
}
- (BOOL)ownsMenuBar { return _current && [NSApp isActive] && [NSApp mainMenu] != nil; }
- (NSApplicationActivationPolicy)activationPolicy { return _current && NSApp ? [NSApp activationPolicy] : _policy; }
- (NSString *)localizedName { return _localizedName; }
- (NSString *)bundleIdentifier { return _bundleIdentifier; }
- (NSURL *)bundleURL { return _bundleURL; }
- (NSURL *)executableURL { return _executableURL; }
- (pid_t)processIdentifier { return _pid; }
- (NSDate *)launchDate { return _launchDate; }
- (NSInteger)executableArchitecture { return NSBundleExecutableArchitectureARM64; }

- (NSImage *)icon
{
    NSImage *i = nil;
    if (_current)
        i = FinchApplicationIcon();
    else if (_bundleURL)
        i = bundle_icon(_bundleURL, app_info(_bundleURL));
    return i ? sized(i, 32) : FinchIconImage(FinchIconApplication, 32);
}

- (BOOL)hide
{
    if (!_current)
        return NO;
    [NSApp hide:nil];
    return YES;
}

- (BOOL)unhide
{
    if (!_current)
        return NO;
    [NSApp unhide:nil];
    return YES;
}

- (BOOL)activateWithOptions:(NSApplicationActivationOptions)options
{
    if (!_current) {
        /* its windows come forward, and its key window is key again (the window server's part) */
        if ([self isTerminated] || !FWSConnect())
            return NO;
        FWSActivateApplication(_pid);
        return YES;
    }
    [NSApp activateIgnoringOtherApps:YES];
    return YES;
}

- (BOOL)activateFromApplication:(NSRunningApplication *)application options:(NSApplicationActivationOptions)options
{
    return [self activateWithOptions:options];
}

- (BOOL)terminate
{
    if (_current) {
        [NSApp terminate:nil];
        return YES;
    }
    if ([self isTerminated])
        return NO;
    /* as macOS: it's asked to quit, and may say no; a signal is for one that handles no events */
    NSAppleEventDescriptor *quit =
        [NSAppleEventDescriptor appleEventWithEventClass:kCoreEventClass eventID:kAEQuitApplication
                                        targetDescriptor:[NSAppleEventDescriptor descriptorWithProcessIdentifier:_pid]
                                                returnID:kAutoGenerateReturnID transactionID:kAnyTransactionID];
    if ([quit sendEventWithOptions:NSAppleEventSendNoReply timeout:5 error:NULL])
        return YES;
    return kill(_pid, SIGTERM) == 0;
}

- (BOOL)forceTerminate
{
    if ([self isTerminated])
        return NO;
    return kill(_pid, SIGKILL) == 0;
}

@end

#pragma mark - NSWorkspaceOpenConfiguration

@implementation NSWorkspaceOpenConfiguration {
    BOOL _promptsUserIfNeeded, _addsToRecentItems, _activates, _hides, _hidesOthers, _forPrinting;
    BOOL _createsNewApplicationInstance, _allowsRunningApplicationSubstitution, _requiresUniversalLinks;
    NSArray *_arguments;
    NSDictionary *_environment;
    NSAppleEventDescriptor *_appleEvent;
    cpu_type_t _architecture;
}

+ (instancetype)configuration
{
    return [[[self alloc] init] autorelease];
}

- (instancetype)init
{
    if ((self = [super init])) {
        _promptsUserIfNeeded = _addsToRecentItems = _activates = _allowsRunningApplicationSubstitution = YES;
        _arguments = [@[] retain];
        _environment = [@{} retain];
        _architecture = -1;
    }
    return self;
}

- (void)dealloc
{
    [_arguments release];
    [_environment release];
    [_appleEvent release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone
{
    NSWorkspaceOpenConfiguration *c = [[[self class] alloc] init];
    c->_promptsUserIfNeeded = _promptsUserIfNeeded;
    c->_addsToRecentItems = _addsToRecentItems;
    c->_activates = _activates;
    c->_hides = _hides;
    c->_hidesOthers = _hidesOthers;
    c->_forPrinting = _forPrinting;
    c->_createsNewApplicationInstance = _createsNewApplicationInstance;
    c->_allowsRunningApplicationSubstitution = _allowsRunningApplicationSubstitution;
    c->_requiresUniversalLinks = _requiresUniversalLinks;
    [c setArguments:_arguments];
    [c setEnvironment:_environment];
    [c setAppleEvent:_appleEvent];
    c->_architecture = _architecture;
    return c;
}

- (BOOL)promptsUserIfNeeded { return _promptsUserIfNeeded; }
- (void)setPromptsUserIfNeeded:(BOOL)f { _promptsUserIfNeeded = f; }
- (BOOL)addsToRecentItems { return _addsToRecentItems; }
- (void)setAddsToRecentItems:(BOOL)f { _addsToRecentItems = f; }
- (BOOL)activates { return _activates; }
- (void)setActivates:(BOOL)f { _activates = f; }
- (BOOL)hides { return _hides; }
- (void)setHides:(BOOL)f { _hides = f; }
- (BOOL)hidesOthers { return _hidesOthers; }
- (void)setHidesOthers:(BOOL)f { _hidesOthers = f; }
- (BOOL)isForPrinting { return _forPrinting; }
- (void)setForPrinting:(BOOL)f { _forPrinting = f; }
- (BOOL)createsNewApplicationInstance { return _createsNewApplicationInstance; }
- (void)setCreatesNewApplicationInstance:(BOOL)f { _createsNewApplicationInstance = f; }
- (BOOL)allowsRunningApplicationSubstitution { return _allowsRunningApplicationSubstitution; }
- (void)setAllowsRunningApplicationSubstitution:(BOOL)f { _allowsRunningApplicationSubstitution = f; }
- (BOOL)requiresUniversalLinks { return _requiresUniversalLinks; }
- (void)setRequiresUniversalLinks:(BOOL)f { _requiresUniversalLinks = f; }
- (NSArray<NSString *> *)arguments { return _arguments; }
- (void)setArguments:(NSArray<NSString *> *)a { [_arguments autorelease]; _arguments = [(a ?: @[]) copy]; }
- (NSDictionary<NSString *, NSString *> *)environment { return _environment; }
- (void)setEnvironment:(NSDictionary<NSString *, NSString *> *)e { [_environment autorelease]; _environment = [(e ?: @{}) copy]; }
- (NSAppleEventDescriptor *)appleEvent { return _appleEvent; }
- (void)setAppleEvent:(NSAppleEventDescriptor *)e { [_appleEvent autorelease]; _appleEvent = [e retain]; }
- (cpu_type_t)architecture { return _architecture; }
- (void)setArchitecture:(cpu_type_t)a { _architecture = a; }

@end

#pragma mark - NSWorkspace

@implementation NSWorkspace {
    NSNotificationCenter *_center;
}

+ (NSWorkspace *)sharedWorkspace
{
    static NSWorkspace *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        shared = [[NSWorkspace alloc] init];
    });
    return shared;
}

- (instancetype)init
{
    if ((self = [super init]))
        _center = [[NSNotificationCenter alloc] init];
    return self;
}

#pragma mark Volumes

/* What there is of the mounted volumes: path, name and which file system it is. */
static NSDictionary<NSData *, NSArray *> *
volumes_now(void)
{
    NSMutableDictionary *now = [NSMutableDictionary dictionary];
    struct statfs *m = NULL;
    int n = getfsstat(NULL, 0, MNT_NOWAIT);
    if (n <= 0 || !(m = calloc((size_t)n + 4, sizeof *m)))
        return now;
    n = getfsstat(m, (n + 4) * (int)sizeof *m, MNT_NOWAIT);
    for (int i = 0; i < n; i++) {
        NSURL *u = [NSURL fileURLWithPath:@(m[i].f_mntonname) isDirectory:YES];
        NSString *name = nil;
        [u getResourceValue:&name forKey:NSURLVolumeLocalizedNameKey error:NULL];
        now[[NSData dataWithBytes:&m[i].f_fsid length:sizeof m[i].f_fsid]] = @[ u, name.length ? name : u.lastPathComponent ];
    }
    free(m);
    return now;
}

static NSDictionary *
volume_info(NSArray *volume)
{
    return @{@"NSDevicePath" : [volume[0] path], NSWorkspaceVolumeURLKey : volume[0], NSWorkspaceVolumeLocalizedNameKey : volume[1]};
}

static const void *
will_unmount(const void *disk, void *context)
{
    static CFDictionaryRef (*describe)(const void *);
    if (!describe)
        describe = dlsym(RTLD_DEFAULT, "DADiskCopyDescription") ?: dlsym(dlopen("/System/Library/Frameworks/DiskArbitration.framework/DiskArbitration", RTLD_LAZY), "DADiskCopyDescription");
    NSDictionary *about = describe ? [(NSDictionary *)describe(disk) autorelease] : nil;
    NSURL *path = about[@"DAVolumePath"];
    if (path) {
        NSWorkspace *ws = [NSWorkspace sharedWorkspace];
        NSString *name = about[@"DAVolumeName"] ?: path.lastPathComponent;
        [ws->_center postNotificationName:NSWorkspaceWillUnmountNotification object:ws userInfo:volume_info(@[ path, name ])];
    }
    return NULL; /* (it may go) */
}

/* The workspace's centre tells of volumes that come and go. The kernel says when the mounts change; that one
   is about to go is the disk service's to ask. */
static void
watch_volumes(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        static NSDictionary *known;
        known = [volumes_now() retain];
        int kq = kqueue();
        struct kevent k;
        EV_SET(&k, 0, EVFILT_FS, EV_ADD | EV_CLEAR, 0, 0, 0);
        if (kq < 0 || kevent(kq, &k, 1, NULL, 0, NULL) != 0)
            return;
        fcntl(kq, F_SETFD, FD_CLOEXEC);
        dispatch_source_t s = dispatch_source_create(DISPATCH_SOURCE_TYPE_READ, (uintptr_t)kq, 0, dispatch_get_main_queue());
        dispatch_source_set_event_handler(s, ^{
            struct kevent got;
            struct timespec none = {0, 0};
            while (kevent(kq, NULL, 0, &got, 1, &none) > 0)
                ;
            NSDictionary *before = [known autorelease], *now = volumes_now();
            known = [now retain];
            NSWorkspace *ws = [NSWorkspace sharedWorkspace];
            for (NSData *id in before)
                if (!now[id])
                    [ws->_center postNotificationName:NSWorkspaceDidUnmountNotification object:ws userInfo:volume_info(before[id])];
            for (NSData *id in now) {
                NSArray *was = before[id], *is = now[id];
                if (!was) {
                    [ws->_center postNotificationName:NSWorkspaceDidMountNotification object:ws userInfo:volume_info(is)];
                } else if (![was isEqualToArray:is]) {
                    NSMutableDictionary *d = [[volume_info(is) mutableCopy] autorelease];
                    d[NSWorkspaceVolumeOldURLKey] = was[0];
                    d[NSWorkspaceVolumeOldLocalizedNameKey] = was[1];
                    [ws->_center postNotificationName:NSWorkspaceDidRenameVolumeNotification object:ws userInfo:d];
                }
            }
        });
        dispatch_resume(s);
        void *h = dlopen("/System/Library/Frameworks/DiskArbitration.framework/DiskArbitration", RTLD_LAZY);
        const void *(*create)(CFAllocatorRef) = h ? dlsym(h, "DASessionCreate") : NULL;
        void (*ask)(const void *, CFDictionaryRef, const void *(*)(const void *, void *), void *) = h ? dlsym(h, "DARegisterDiskUnmountApprovalCallback") : NULL;
        void (*queue)(const void *, dispatch_queue_t) = h ? dlsym(h, "DASessionSetDispatchQueue") : NULL;
        const void *session = create && ask && queue ? create(NULL) : NULL;
        if (session) {
            ask(session, NULL, will_unmount, NULL);
            queue(session, dispatch_get_main_queue());
        }
    });
}

- (NSNotificationCenter *)notificationCenter
{
    watch_display_options();
    watch_volumes();
    return _center;
}

#pragma mark Launching

static NSDictionary *
launch_user_info(NSRunningApplication *app)
{
    NSMutableDictionary *d = [NSMutableDictionary dictionary];
    d[NSWorkspaceApplicationKey] = app;
    if ([app localizedName])
        d[@"NSApplicationName"] = [app localizedName];
    if ([[app executableURL] path])
        d[@"NSApplicationPath"] = [[app bundleURL] path] ?: [[app executableURL] path];
    d[@"NSApplicationProcessIdentifier"] = @([app processIdentifier]);
    d[@"NSApplicationProcessSerialNumberHigh"] = @1;
    d[@"NSApplicationProcessSerialNumberLow"] = @([app processIdentifier]);
    if ([app bundleIdentifier])
        d[@"NSApplicationBundleIdentifier"] = [app bundleIdentifier];
    return d;
}

static void
post_on_main(NSNotificationCenter *center, NSString *name, NSRunningApplication *app)
{
    dispatch_block_t b = ^{
        [center postNotificationName:name object:[NSWorkspace sharedWorkspace] userInfo:launch_user_info(app)];
    };
    if ([NSThread isMainThread])
        b();
    else
        dispatch_async(dispatch_get_main_queue(), b);
}

/* Spawn an app bundle's executable; the result is reaped and its exit posted. */
- (NSRunningApplication *)_finchLaunchApp:(NSURL *)app files:(NSArray<NSURL *> *)files
                            configuration:(NSWorkspaceOpenConfiguration *)config error:(NSError **)error
{
    NSDictionary *info = app_info(app);
    if (!info && ![[NSFileManager defaultManager] fileExistsAtPath:[app path]]) {
        if (error)
            *error = ws_error(NSFileReadNoSuchFileError, app,
                              [NSString stringWithFormat:@"The application “%@” can’t be opened.",
                                                         [[app lastPathComponent] stringByDeletingPathExtension]]);
        return nil;
    }
    uint32_t open = ([config activates] ? OPEN_ACTIVATES : 0) | ([config isForPrinting] ? OPEN_PRINTS : 0);
    NSString *bid = info[@"CFBundleIdentifier"];
    if (![config createsNewApplicationInstance] && [bid isKindOfClass:[NSString class]]) {
        for (NSRunningApplication *r in [NSRunningApplication runningApplicationsWithBundleIdentifier:bid])
            if ([[[r bundleURL] URLByStandardizingPath] isEqual:[app URLByStandardizingPath]] ||
                [[[r bundleURL] path] isEqualToString:[app path]]) {
                if ([r processIdentifier] == getpid()) {
                    if ([config activates])
                        [r activateWithOptions:0];
                    if ([files count])
                        dispatch_async(dispatch_get_main_queue(), ^{ [NSApp _finchOpenURLs:files]; });
                    return r;
                }
                OSStatus e = ls_send_open([r processIdentifier], files, open);
                if (e) {
                    if (error)
                        *error = [NSError errorWithDomain:NSOSStatusErrorDomain code:e userInfo:@{NSURLErrorKey : app}];
                    return nil;
                }
                return r;
            }
    }
    NSURL *exe = app_executable(app, info);
    const char *path = [exe fileSystemRepresentation];
    if (access(path, X_OK) != 0) {
        if (error)
            *error = ws_error(NSFileReadUnknownError, app,
                              [NSString stringWithFormat:@"The application “%@” can’t be opened.",
                                                         [[app lastPathComponent] stringByDeletingPathExtension]]);
        return nil;
    }
    NSMutableArray *argv = [NSMutableArray arrayWithObject:[exe path]];
    [argv addObjectsFromArray:[config arguments] ?: @[]];
    NSMutableDictionary *env = [[[[NSProcessInfo processInfo] environment] mutableCopy] autorelease];
    [env addEntriesFromDictionary:[config environment] ?: @{}];
    pid_t pid = 0;
    int err = ls_spawn(path, argv, env, files, open, &pid);
    if (err) {
        if (error)
            *error = [NSError errorWithDomain:NSPOSIXErrorDomain code:err userInfo:@{NSURLErrorKey : app}];
        return nil;
    }
    NSRunningApplication *r = [[[NSRunningApplication alloc] _finchInitWithPID:pid bundle:[app path]
                                                                    executable:[exe path]] autorelease];
    @synchronized([NSRunningApplication class]) {
        if (!launched)
            launched = [[NSMutableDictionary alloc] init];
        launched[@(pid)] = r;
    }
    post_on_main(_center, NSWorkspaceWillLaunchApplicationNotification, r);
    dispatch_source_t src = dispatch_source_create(DISPATCH_SOURCE_TYPE_PROC, (uintptr_t)pid, DISPATCH_PROC_EXIT,
                                                   dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
    NSNotificationCenter *center = _center;
    [r retain];
    dispatch_source_set_event_handler(src, ^{
        int status;
        waitpid(pid, &status, WNOHANG);
        [r _finchSetTerminated];
        @synchronized([NSRunningApplication class]) {
            [launched removeObjectForKey:@(pid)];
        }
        post_on_main(center, NSWorkspaceDidTerminateApplicationNotification, r);
        [r release];
        dispatch_source_cancel(src);
        dispatch_release(src);
    });
    dispatch_resume(src);
    post_on_main(_center, NSWorkspaceDidLaunchApplicationNotification, r);
    return r;
}

static void
finish(void (^handler)(NSRunningApplication *, NSError *), NSRunningApplication *app, NSError *error)
{
    if (!handler)
        return;
    handler = [[handler copy] autorelease];
    [app retain];
    [error retain];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        handler(app, error);
        [app release];
        [error release];
    });
}

- (void)openApplicationAtURL:(NSURL *)applicationURL configuration:(NSWorkspaceOpenConfiguration *)configuration
           completionHandler:(void (^)(NSRunningApplication *, NSError *))completionHandler
{
    NSError *e = nil;
    NSRunningApplication *r = [self _finchLaunchApp:applicationURL files:nil
                                      configuration:configuration ?: [NSWorkspaceOpenConfiguration configuration]
                                              error:&e];
    finish(completionHandler, r, e);
}

- (void)openURLs:(NSArray<NSURL *> *)urls withApplicationAtURL:(NSURL *)applicationURL
        configuration:(NSWorkspaceOpenConfiguration *)configuration
    completionHandler:(void (^)(NSRunningApplication *, NSError *))completionHandler
{
    NSError *e = nil;
    NSRunningApplication *r = [self _finchLaunchApp:applicationURL files:urls
                                      configuration:configuration ?: [NSWorkspaceOpenConfiguration configuration]
                                              error:&e];
    finish(completionHandler, r, e);
}

- (NSRunningApplication *)_finchOpenURL:(NSURL *)url configuration:(NSWorkspaceOpenConfiguration *)config
                                   error:(NSError **)error
{
    if (!url)
        return nil;
    if ([url isFileURL]) {
        NSNumber *isApp = nil;
        [url getResourceValue:&isApp forKey:NSURLIsApplicationKey error:NULL];
        if ([isApp boolValue])
            return [self _finchLaunchApp:url files:nil configuration:config error:error];
        if (![[NSFileManager defaultManager] fileExistsAtPath:[url path]]) {
            if (error)
                *error = ws_error(NSFileReadNoSuchFileError, url,
                                  [NSString stringWithFormat:@"The file “%@” couldn’t be opened because there is no such file.",
                                                             [url lastPathComponent]]);
            return nil;
        }
    }
    NSURL *app = [self URLForApplicationToOpenURL:url];
    if (!app) {
        if (error)
            *error = ws_error(NSFileReadUnknownError, url,
                              [NSString stringWithFormat:@"There is no application set to open “%@”.",
                                                         [url isFileURL] ? [url lastPathComponent] : [url absoluteString]]);
        return nil;
    }
    return [self _finchLaunchApp:app files:@[ url ] configuration:config error:error];
}

- (BOOL)openURL:(NSURL *)url
{
    return [self _finchOpenURL:url configuration:[NSWorkspaceOpenConfiguration configuration] error:NULL] != nil;
}

- (void)openURL:(NSURL *)url configuration:(NSWorkspaceOpenConfiguration *)configuration
    completionHandler:(void (^)(NSRunningApplication *, NSError *))completionHandler
{
    NSError *e = nil;
    NSRunningApplication *r = [self _finchOpenURL:url
                                    configuration:configuration ?: [NSWorkspaceOpenConfiguration configuration]
                                            error:&e];
    finish(completionHandler, r, e);
}

static NSWorkspaceOpenConfiguration *
config_from(NSDictionary *d, NSWorkspaceLaunchOptions options)
{
    NSWorkspaceOpenConfiguration *c = [NSWorkspaceOpenConfiguration configuration];
    if (d[NSWorkspaceLaunchConfigurationArguments])
        [c setArguments:d[NSWorkspaceLaunchConfigurationArguments]];
    if (d[NSWorkspaceLaunchConfigurationEnvironment])
        [c setEnvironment:d[NSWorkspaceLaunchConfigurationEnvironment]];
    [c setCreatesNewApplicationInstance:(options & NSWorkspaceLaunchNewInstance) != 0];
    [c setActivates:(options & NSWorkspaceLaunchWithoutActivation) == 0];
    [c setHides:(options & NSWorkspaceLaunchAndHide) != 0];
    return c;
}

- (NSRunningApplication *)launchApplicationAtURL:(NSURL *)url options:(NSWorkspaceLaunchOptions)options
                                   configuration:(NSDictionary<NSWorkspaceLaunchConfigurationKey, id> *)configuration
                                           error:(NSError **)error
{
    return [self _finchLaunchApp:url files:nil configuration:config_from(configuration, options) error:error];
}

- (NSRunningApplication *)openURL:(NSURL *)url options:(NSWorkspaceLaunchOptions)options
                    configuration:(NSDictionary<NSWorkspaceLaunchConfigurationKey, id> *)configuration
                            error:(NSError **)error
{
    return [self _finchOpenURL:url configuration:config_from(configuration, options) error:error];
}

- (NSRunningApplication *)openURLs:(NSArray<NSURL *> *)urls withApplicationAtURL:(NSURL *)applicationURL
                           options:(NSWorkspaceLaunchOptions)options
                     configuration:(NSDictionary<NSWorkspaceLaunchConfigurationKey, id> *)configuration
                             error:(NSError **)error
{
    return [self _finchLaunchApp:applicationURL files:urls configuration:config_from(configuration, options)
                           error:error];
}

- (BOOL)openURLs:(NSArray<NSURL *> *)urls withAppBundleIdentifier:(NSString *)bundleIdentifier
                                    options:(NSWorkspaceLaunchOptions)options
             additionalEventParamDescriptor:(NSAppleEventDescriptor *)descriptor
                          launchIdentifiers:(NSArray<NSNumber *> **)identifiers
{
    if (identifiers)
        *identifiers = nil;
    if (!bundleIdentifier) {
        BOOL ok = YES;
        for (NSURL *u in urls)
            ok &= [self openURL:u];
        return ok;
    }
    NSURL *app = [self URLForApplicationWithBundleIdentifier:bundleIdentifier];
    return app && [self _finchLaunchApp:app files:urls configuration:config_from(nil, options) error:NULL] != nil;
}

- (BOOL)launchAppWithBundleIdentifier:(NSString *)bundleIdentifier options:(NSWorkspaceLaunchOptions)options
       additionalEventParamDescriptor:(NSAppleEventDescriptor *)descriptor
                     launchIdentifier:(NSNumber **)identifier
{
    if (identifier)
        *identifier = nil;
    NSURL *app = [self URLForApplicationWithBundleIdentifier:bundleIdentifier];
    return app && [self _finchLaunchApp:app files:nil configuration:config_from(nil, options) error:NULL] != nil;
}

- (BOOL)openFile:(NSString *)fullPath
{
    return fullPath && [self openURL:[NSURL fileURLWithPath:fullPath]];
}

- (BOOL)openFile:(NSString *)fullPath withApplication:(NSString *)appName
{
    return [self openFile:fullPath withApplication:appName andDeactivate:YES];
}

- (BOOL)openFile:(NSString *)fullPath withApplication:(NSString *)appName andDeactivate:(BOOL)flag
{
    if (!appName)
        return [self openFile:fullPath];
    NSString *app = [self fullPathForApplication:appName];
    if (!app || !fullPath)
        return NO;
    return [self _finchLaunchApp:[NSURL fileURLWithPath:app] files:@[ [NSURL fileURLWithPath:fullPath] ]
                   configuration:[NSWorkspaceOpenConfiguration configuration] error:NULL] != nil;
}

- (BOOL)openFile:(NSString *)fullPath fromImage:(NSImage *)image at:(NSPoint)point inView:(NSView *)view
{
    return [self openFile:fullPath];
}

- (BOOL)openTempFile:(NSString *)fullPath { return [self openFile:fullPath]; }

- (BOOL)launchApplication:(NSString *)appName
{
    return [self launchApplication:appName showIcon:YES autolaunch:NO];
}

- (BOOL)launchApplication:(NSString *)appName showIcon:(BOOL)showIcon autolaunch:(BOOL)autolaunch
{
    NSString *app = [self fullPathForApplication:appName];
    return app && [self _finchLaunchApp:[NSURL fileURLWithPath:app] files:nil
                          configuration:[NSWorkspaceOpenConfiguration configuration] error:NULL] != nil;
}

#pragma mark Finding apps

- (NSURL *)URLForApplicationWithBundleIdentifier:(NSString *)bundleIdentifier
{
    return [apps_with_identifier(bundleIdentifier) firstObject];
}

- (NSArray<NSURL *> *)URLsForApplicationsWithBundleIdentifier:(NSString *)bundleIdentifier
{
    return apps_with_identifier(bundleIdentifier);
}

- (NSURL *)URLForApplicationToOpenURL:(NSURL *)url { return [default_first_for_url(apps_for_url(url, YES), url) firstObject]; }
- (NSArray<NSURL *> *)URLsForApplicationsToOpenURL:(NSURL *)url { return default_first_for_url(apps_for_url(url, NO), url); }
- (NSURL *)URLForApplicationToOpenContentType:(UTType *)contentType { return [default_first_for_type(apps_for_type(contentType, nil, YES), contentType) firstObject]; }
- (NSArray<NSURL *> *)URLsForApplicationsToOpenContentType:(UTType *)contentType { return default_first_for_type(apps_for_type(contentType, nil, NO), contentType); }

/* Launch Services keeps it: for one item on the item itself, for a type or a scheme in the user's settings. */
static void
set_default(NSURL *app, NSURL *item, NSString *type, NSString *scheme, void (^handler)(NSError *))
{
    static int (*set)(CFURLRef, CFURLRef, CFStringRef, CFStringRef);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ set = dlsym(RTLD_DEFAULT, "_FinchLSSetDefaultApplication"); });
    int e = !set || !(item || type || scheme) ? -50 /* paramErr */ : set((CFURLRef)app, (CFURLRef)item, (CFStringRef)type, (CFStringRef)scheme);
    if (!handler)
        return;
    NSError *error = nil;
    if (e)
        error = [NSError errorWithDomain:e > 0 ? NSPOSIXErrorDomain : NSOSStatusErrorDomain code:e userInfo:item ? @{NSURLErrorKey : item} : nil];
    handler = [[handler copy] autorelease];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{ handler(error); });
}

- (void)setDefaultApplicationAtURL:(NSURL *)applicationURL toOpenContentTypeOfFileAtURL:(NSURL *)url
                 completionHandler:(void (^)(NSError *))completionHandler
{
    set_default(applicationURL, nil, [type_of_url(url) identifier], nil, completionHandler);
}

- (void)setDefaultApplicationAtURL:(NSURL *)applicationURL toOpenURLsWithScheme:(NSString *)urlScheme
                 completionHandler:(void (^)(NSError *))completionHandler
{
    set_default(applicationURL, nil, nil, urlScheme, completionHandler);
}

- (void)setDefaultApplicationAtURL:(NSURL *)applicationURL toOpenFileAtURL:(NSURL *)url
                 completionHandler:(void (^)(NSError *))completionHandler
{
    set_default(applicationURL, url, nil, nil, completionHandler);
}

- (void)setDefaultApplicationAtURL:(NSURL *)applicationURL toOpenContentType:(UTType *)contentType
                 completionHandler:(void (^)(NSError *))completionHandler
{
    set_default(applicationURL, nil, [contentType identifier], nil, completionHandler);
}

- (NSString *)fullPathForApplication:(NSString *)appName
{
    if (!appName.length)
        return nil;
    if ([appName isAbsolutePath])
        return [[NSFileManager defaultManager] fileExistsAtPath:appName] ? appName : nil;
    NSString *want = [[appName pathExtension] isEqualToString:@"app"] ? appName
                                                                       : [appName stringByAppendingPathExtension:@"app"];
    if ([want caseInsensitiveCompare:@"Finder.app"] == NSOrderedSame)
        return [[self URLForApplicationWithBundleIdentifier:@"com.apple.finder"] path];
    for (NSURL *u in all_apps())
        if ([[u lastPathComponent] caseInsensitiveCompare:want] == NSOrderedSame)
            return [u path];
    return nil;
}

- (NSString *)absolutePathForAppBundleWithIdentifier:(NSString *)bundleIdentifier
{
    return [[self URLForApplicationWithBundleIdentifier:bundleIdentifier] path];
}

#pragma mark Running apps

- (NSArray<NSRunningApplication *> *)runningApplications
{
    return [NSRunningApplication _finchAll];
}

- (NSRunningApplication *)frontmostApplication
{
    return [NSApp isActive] ? [NSRunningApplication currentApplication] : nil;
}

- (NSRunningApplication *)menuBarOwningApplication
{
    return [NSApp isActive] && [NSApp mainMenu] ? [NSRunningApplication currentApplication] : nil;
}

- (NSDictionary *)activeApplication
{
    NSRunningApplication *r = [self frontmostApplication];
    if (!r)
        return nil;
    NSMutableDictionary *d = [[launch_user_info(r) mutableCopy] autorelease];
    [d removeObjectForKey:NSWorkspaceApplicationKey];
    return d;
}

- (NSArray *)launchedApplications
{
    NSMutableArray *a = [NSMutableArray array];
    for (NSRunningApplication *r in [self runningApplications])
        if ([r activationPolicy] == NSApplicationActivationPolicyRegular) {
            NSMutableDictionary *d = [[launch_user_info(r) mutableCopy] autorelease];
            [d removeObjectForKey:NSWorkspaceApplicationKey];
            [a addObject:d];
        }
    return a;
}

- (void)hideOtherApplications {}
- (NSInteger)extendPowerOffBy:(NSInteger)requested { return 0; }

#pragma mark The file viewer

/* Launch Services' part (LSOpen.m): Finch's Files, or the app the user has instead. */
static BOOL
reveal(NSArray *urls)
{
    static OSStatus (*ls_reveal)(CFArrayRef);
    static dispatch_once_t once;
    dispatch_once(&once, ^{ ls_reveal = dlsym(RTLD_DEFAULT, "_FinchLSReveal"); });
    return ls_reveal && ls_reveal((CFArrayRef)urls) == noErr;
}

- (BOOL)selectFile:(NSString *)fullPath inFileViewerRootedAtPath:(NSString *)rootFullPath
{
    /* a file in its folder, or, with no file, a folder's contents */
    if (fullPath.length)
        return [[NSFileManager defaultManager] fileExistsAtPath:fullPath] && reveal(@[ [NSURL fileURLWithPath:fullPath] ]);
    return rootFullPath.length && [self openURL:[NSURL fileURLWithPath:rootFullPath]];
}

- (void)activateFileViewerSelectingURLs:(NSArray<NSURL *> *)fileURLs
{
    if (fileURLs.count)
        reveal(fileURLs);
}

- (BOOL)showSearchResultsForQueryString:(NSString *)queryString { return NO; }
- (void)noteFileSystemChanged:(NSString *)path {}
- (void)noteFileSystemChanged {}
- (BOOL)fileSystemChanged { return NO; }
- (void)noteUserDefaultsChanged {}
- (BOOL)userDefaultsChanged { return NO; }
- (void)findApplications {}
- (void)checkForRemovableMedia {}
- (NSArray *)mountNewRemovableMedia { return @[]; }
- (void)slideImage:(NSImage *)image from:(NSPoint)fromPoint to:(NSPoint)toPoint {}

#pragma mark Files

- (BOOL)isFilePackageAtPath:(NSString *)fullPath
{
    if (!fullPath)
        return NO;
    NSNumber *pkg = nil;
    [[NSURL fileURLWithPath:fullPath] getResourceValue:&pkg forKey:NSURLIsPackageKey error:NULL];
    return [pkg boolValue];
}

- (NSImage *)iconForFile:(NSString *)fullPath
{
    NSURL *u = [NSURL fileURLWithPath:fullPath ?: @"/"];
    NSDictionary *v = [u resourceValuesForKeys:@[ NSURLIsDirectoryKey, NSURLIsApplicationKey, NSURLIsPackageKey ]
                                         error:NULL];
    if ([v[NSURLIsApplicationKey] boolValue])
        return sized(bundle_icon(u, app_info(u)) ?: FinchIconImage(FinchIconApplication, 32), 32);
    if ([fullPath isEqualToString:@"/"])
        return FinchIconImage(FinchIconVolume, 32);
    if ([v[NSURLIsDirectoryKey] boolValue] && ![v[NSURLIsPackageKey] boolValue])
        return FinchIconImage(FinchIconFolder, 32);
    return FinchIconImage(FinchIconDocument, 32);
}

- (NSImage *)iconForFiles:(NSArray<NSString *> *)fullPaths
{
    if (fullPaths.count == 1)
        return [self iconForFile:fullPaths[0]];
    return fullPaths.count ? FinchIconImage(FinchIconDocument, 32) : nil;
}

- (NSImage *)iconForContentType:(UTType *)contentType
{
    UTType *(^t)(NSString *) = ^UTType *(NSString *s) { return type_named(s); };
    if ([contentType conformsToType:t(@"com.apple.application-bundle")] || [contentType conformsToType:t(@"com.apple.application")])
        return FinchIconImage(FinchIconApplication, 32);
    if ([contentType conformsToType:t(@"public.volume")])
        return FinchIconImage(FinchIconVolume, 32);
    if ([contentType conformsToType:t(@"public.folder")] || [contentType conformsToType:t(@"public.directory")])
        if (![contentType conformsToType:t(@"com.apple.package")])
            return FinchIconImage(FinchIconFolder, 32);
    return FinchIconImage(FinchIconDocument, 32);
}

- (NSImage *)iconForFileType:(NSString *)fileType
{
    Class ut = FinchUTTypeClass();
    UTType *t = nil;
    if ([fileType isEqualToString:NSDirectoryFileType])
        t = type_named(@"public.folder");
    else if ([fileType containsString:@"."])
        t = [ut typeWithIdentifier:fileType];
    if (!t && fileType.length)
        t = [ut typeWithFilenameExtension:fileType];
    return [self iconForContentType:t ?: type_named(@"public.data")];
}

- (BOOL)setIcon:(NSImage *)image forFile:(NSString *)fullPath options:(NSWorkspaceIconCreationOptions)options
{
    return NO;  /* Finch keeps no custom icons yet */
}

- (NSArray<NSString *> *)fileLabels
{
    return @[ @"None", @"Gray", @"Green", @"Purple", @"Blue", @"Yellow", @"Red", @"Orange" ];
}

- (NSArray<NSColor *> *)fileLabelColors
{
    return @[
        [NSColor colorWithCalibratedRed:0 green:0 blue:0 alpha:1],
        [NSColor colorWithCalibratedRed:0.65626 green:0.65626 blue:0.65626 alpha:1],
        [NSColor colorWithCalibratedRed:0.699229 green:0.83595 blue:0.265629 alpha:1],
        [NSColor colorWithCalibratedRed:0.746105 green:0.546883 blue:0.843763 alpha:1],
        [NSColor colorWithCalibratedRed:0.339849 green:0.628916 blue:0.996109 alpha:1],
        [NSColor colorWithCalibratedRed:0.933608 green:0.851575 blue:0.265629 alpha:1],
        [NSColor colorWithCalibratedRed:0.980484 green:0.382818 blue:0.347662 alpha:1],
        [NSColor colorWithCalibratedRed:0.960952 green:0.660166 blue:0.25391 alpha:1],
    ];
}

- (NSString *)typeOfFile:(NSString *)absoluteFilePath error:(NSError **)outError
{
    FinchUTTypeClass();
    NSString *t = nil;
    NSURL *u = [NSURL fileURLWithPath:absoluteFilePath];
    if (![u getResourceValue:&t forKey:NSURLTypeIdentifierKey error:outError])
        return nil;
    return t;
}

- (NSString *)localizedDescriptionForType:(NSString *)typeName
{
    return [type_named(typeName) localizedDescription];
}

- (NSString *)preferredFilenameExtensionForType:(NSString *)typeName
{
    return [type_named(typeName) preferredFilenameExtension];
}

- (BOOL)filenameExtension:(NSString *)filenameExtension isValidForType:(NSString *)typeName
{
    NSArray *exts = [type_named(typeName) tags][@"public.filename-extension"];
    for (NSString *e in exts)
        if ([e caseInsensitiveCompare:filenameExtension] == NSOrderedSame)
            return YES;
    return NO;
}

- (BOOL)type:(NSString *)firstTypeName conformsToType:(NSString *)secondTypeName
{
    UTType *a = type_named(firstTypeName), *b = type_named(secondTypeName);
    return a && b && [a conformsToType:b];
}

- (BOOL)getInfoForFile:(NSString *)fullPath application:(NSString **)appName type:(NSString **)type
{
    BOOL dir = NO;
    if (![[NSFileManager defaultManager] fileExistsAtPath:fullPath isDirectory:&dir])
        return NO;
    if (type) {
        if ([self isFilePackageAtPath:fullPath])
            *type = [[fullPath pathExtension] isEqualToString:@"app"] ? NSApplicationFileType : [fullPath pathExtension];
        else if (dir)
            *type = [fullPath isEqualToString:@"/"] ? NSFilesystemFileType : NSDirectoryFileType;
        else
            *type = [fullPath pathExtension].length ? [fullPath pathExtension] : NSPlainFileType;
    }
    if (appName)
        *appName = [[self URLForApplicationToOpenURL:[NSURL fileURLWithPath:fullPath]] path];
    return YES;
}

- (BOOL)getFileSystemInfoForPath:(NSString *)fullPath isRemovable:(BOOL *)removableFlag isWritable:(BOOL *)writableFlag
                   isUnmountable:(BOOL *)unmountableFlag description:(NSString **)description
                            type:(NSString **)fileSystemType
{
    struct statfs sf;
    if (!fullPath || statfs([fullPath fileSystemRepresentation], &sf) != 0)
        return NO;
    if (removableFlag)
        *removableFlag = NO;
    if (writableFlag)
        *writableFlag = (sf.f_flags & MNT_RDONLY) == 0;
    if (unmountableFlag)
        *unmountableFlag = (sf.f_flags & MNT_ROOTFS) == 0;
    if (description)
        *description = @"hard";
    if (fileSystemType)
        *fileSystemType = [NSString stringWithUTF8String:sf.f_fstypename];
    return YES;
}

- (NSArray *)mountedLocalVolumePaths
{
    NSMutableArray *a = [NSMutableArray array];
    struct statfs *m;
    int n = getmntinfo(&m, MNT_NOWAIT);
    for (int i = 0; i < n; i++)
        if (m[i].f_flags & MNT_LOCAL)
            [a addObject:[NSString stringWithUTF8String:m[i].f_mntonname]];
    return a;
}

- (NSArray *)mountedRemovableMedia { return @[]; }
- (BOOL)unmountAndEjectDeviceAtPath:(NSString *)path { return path && [self unmountAndEjectDeviceAtURL:[NSURL fileURLWithPath:path] error:NULL]; }

/* Waits until the disk is out. The main thread goes on answering the disk service meanwhile, which asks this app too. */
- (BOOL)unmountAndEjectDeviceAtURL:(NSURL *)url error:(NSError **)error
{
    __block NSError *e = nil;
    __block BOOL over = NO;
    [[NSFileManager defaultManager] unmountVolumeAtURL:url options:NSFileManagerUnmountAllPartitionsAndEjectDisk | NSFileManagerUnmountWithoutUI
                                     completionHandler:^(NSError *x) {
        e = [x retain];
        __sync_synchronize();
        over = YES;
    }];
    while (!*(volatile BOOL *)&over)
        if ([NSThread isMainThread])
            CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.02, true);
        else
            usleep(20000);
    [e autorelease];
    if (error)
        *error = [e.domain isEqualToString:NSCocoaErrorDomain] && e.code == NSFileManagerUnmountBusyError
                     ? [NSError errorWithDomain:NSOSStatusErrorDomain code:-47 /* fBsyErr */ userInfo:nil] : e;
    return e == nil;
}

/* Finder's names for copies: "a copy.txt", then "a copy 2.txt"; a name already a copy counts on. */
static NSURL *
duplicate_url(NSURL *u)
{
    NSString *name = [u lastPathComponent], *ext = [name pathExtension];
    NSString *stem = [name stringByDeletingPathExtension];
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@" copy( [0-9]+)?$" options:0
                                                                          error:NULL];
    NSTextCheckingResult *m = [re firstMatchInString:stem options:0 range:NSMakeRange(0, stem.length)];
    int start = 1;
    if (m) {
        NSRange n = [m rangeAtIndex:1];
        start = n.location == NSNotFound ? 2 : [[stem substringWithRange:n] intValue] + 1;
        stem = [stem substringToIndex:m.range.location];
    }
    NSURL *dir = [u URLByDeletingLastPathComponent];
    NSFileManager *fm = [NSFileManager defaultManager];
    for (int i = start;; i++) {
        NSString *n = i == 1 ? [stem stringByAppendingString:@" copy"] : [NSString stringWithFormat:@"%@ copy %d", stem, i];
        if (ext.length)
            n = [n stringByAppendingPathExtension:ext];
        NSURL *c = [dir URLByAppendingPathComponent:n];
        if (![fm fileExistsAtPath:[c path]])
            return c;
    }
}

static NSError *
file_op_error(NSArray *errors, NSString *verb)
{
    if (!errors.count)
        return nil;
    NSError *first = errors[0];
    NSString *name = [[first userInfo][NSFilePathErrorKey] lastPathComponent] ?: @"";
    NSString *desc = first.code == NSFileReadNoSuchFileError || first.code == NSFileNoSuchFileError
                         ? [NSString stringWithFormat:@"The file “%@” could not be %@ because it was not found.", name, verb]
                         : [NSString stringWithFormat:@"The file “%@” could not be %@.", name, verb];
    return [NSError errorWithDomain:NSCocoaErrorDomain
                               code:first.code
                           userInfo:@{NSLocalizedDescriptionKey : desc, @"NSUnderlyingErrors" : errors}];
}

static void
file_operation(NSArray<NSURL *> *urls, NSString *verb, NSURL *(^destination)(NSURL *),
               BOOL (^perform)(NSURL *, NSURL *, NSError **),
               void (^handler)(NSDictionary<NSURL *, NSURL *> *, NSError *))
{
    urls = [[urls copy] autorelease];
    handler = [[handler copy] autorelease];
    destination = [[destination copy] autorelease];
    perform = [[perform copy] autorelease];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableDictionary *done = [NSMutableDictionary dictionary];
        NSMutableArray *errors = [NSMutableArray array];
        for (NSURL *u in urls) {
            NSError *e = nil;
            NSURL *to = destination(u);
            if (to && perform(u, to, &e))
                done[u] = to;
            else if (e)
                [errors addObject:e];
        }
        NSError *err = file_op_error(errors, verb);
        if (handler)
            dispatch_async(dispatch_get_main_queue(), ^{
                handler(done, err);
            });
    });
}

- (void)duplicateURLs:(NSArray<NSURL *> *)URLs
    completionHandler:(void (^)(NSDictionary<NSURL *, NSURL *> *, NSError *))handler
{
    file_operation(URLs, @"duplicated", ^NSURL *(NSURL *u) { return duplicate_url(u); },
                   ^BOOL(NSURL *from, NSURL *to, NSError **e) {
                       return [[NSFileManager defaultManager] copyItemAtURL:from toURL:to error:e];
                   },
                   handler);
}

- (void)recycleURLs:(NSArray<NSURL *> *)URLs
    completionHandler:(void (^)(NSDictionary<NSURL *, NSURL *> *, NSError *))handler
{
    NSString *trash = [NSHomeDirectory() stringByAppendingPathComponent:@".Trash"];
    file_operation(URLs, @"moved to the Trash",
                   ^NSURL *(NSURL *u) {
                       NSFileManager *fm = [NSFileManager defaultManager];
                       [fm createDirectoryAtPath:trash withIntermediateDirectories:YES attributes:nil error:NULL];
                       NSString *name = [u lastPathComponent], *ext = [name pathExtension];
                       NSString *stem = [name stringByDeletingPathExtension];
                       NSString *p = [trash stringByAppendingPathComponent:name];
                       for (int i = 2; [fm fileExistsAtPath:p]; i++) {
                           NSString *n = [NSString stringWithFormat:@"%@ %d", stem, i];
                           p = [trash stringByAppendingPathComponent:ext.length ? [n stringByAppendingPathExtension:ext] : n];
                       }
                       return [NSURL fileURLWithPath:p];
                   },
                   ^BOOL(NSURL *from, NSURL *to, NSError **e) {
                       return [[NSFileManager defaultManager] moveItemAtURL:from toURL:to error:e];
                   },
                   handler);
}

- (BOOL)performFileOperation:(NSWorkspaceFileOperationName)operation source:(NSString *)source
                 destination:(NSString *)destination files:(NSArray *)files tag:(NSInteger *)tag
{
    if (tag)
        *tag = 0;
    NSFileManager *fm = [NSFileManager defaultManager];
    BOOL ok = YES;
    for (NSString *f in files) {
        NSString *from = [source stringByAppendingPathComponent:f];
        NSString *to = [destination stringByAppendingPathComponent:f];
        if ([operation isEqualToString:NSWorkspaceMoveOperation])
            ok &= [fm moveItemAtPath:from toPath:to error:NULL];
        else if ([operation isEqualToString:NSWorkspaceCopyOperation])
            ok &= [fm copyItemAtPath:from toPath:to error:NULL];
        else if ([operation isEqualToString:NSWorkspaceLinkOperation])
            ok &= [fm createSymbolicLinkAtPath:to withDestinationPath:from error:NULL];
        else if ([operation isEqualToString:NSWorkspaceDestroyOperation])
            ok &= [fm removeItemAtPath:from error:NULL];
        else if ([operation isEqualToString:NSWorkspaceDuplicateOperation])
            ok &= [fm copyItemAtURL:[NSURL fileURLWithPath:from] toURL:duplicate_url([NSURL fileURLWithPath:from])
                              error:NULL];
        else if ([operation isEqualToString:NSWorkspaceRecycleOperation]) {
            NSString *t = [[NSHomeDirectory() stringByAppendingPathComponent:@".Trash"] stringByAppendingPathComponent:f];
            ok &= [fm moveItemAtPath:from toPath:t error:NULL];
        } else
            ok = NO;
    }
    return ok;
}

#pragma mark Accessibility, desktop, authorization

Boolean AXInterfaceGetIncreaseContrastEnabled(void);
Boolean AXInterfaceGetDifferentiateWithoutColorEnabled(void);
Boolean AXInterfaceGetReduceTransparencyEnabled(void);
Boolean AXInterfaceGetReduceMotionEnabled(void);
Boolean AXInterfaceGetClassicInvertColorEnabled(void);

/* One changed, here or in another process: the workspace's observers are told, once the new value can be read. */
static void
display_option_changed(CFNotificationCenterRef center, void *observer, CFStringRef name, const void *object, CFDictionaryRef info)
{
    CFPreferencesAppSynchronize(CFSTR("com.apple.universalaccess"));
    NSWorkspace *ws = [NSWorkspace sharedWorkspace];
    [[ws notificationCenter] postNotificationName:NSWorkspaceAccessibilityDisplayOptionsDidChangeNotification object:ws];
}

/* (from the first time the app asks for one, or for the center it would hear of them on) */
static void
watch_display_options(void)
{
    static dispatch_once_t once;
    dispatch_once(&once, ^{
      CFStringRef names[] = {
          CFSTR("AXInterfaceReduceMotionStatusDidChange"), CFSTR("AXInterfaceIncreaseContrastStatusDidChange"),
          CFSTR("AXInterfaceReduceTransparencyStatusDidChange"), CFSTR("AXInterfaceDifferentiateWithoutColorStatusDidChange"),
          CFSTR("AXInterfaceClassicInvertColorStatusDidChange"),
      };
      for (int i = 0; i < 5; i++)
          CFNotificationCenterAddObserver(CFNotificationCenterGetDistributedCenter(), &once, display_option_changed, names[i], NULL,
                                          CFNotificationSuspensionBehaviorDeliverImmediately);
    });
}

static BOOL
display_option(Boolean (*get)(void))
{
    watch_display_options();
    return get();
}

/* The user's settings (com.apple.universalaccess), as HIServices reads them */
- (BOOL)accessibilityDisplayShouldIncreaseContrast { return display_option(AXInterfaceGetIncreaseContrastEnabled); }
- (BOOL)accessibilityDisplayShouldDifferentiateWithoutColor { return display_option(AXInterfaceGetDifferentiateWithoutColorEnabled); }
- (BOOL)accessibilityDisplayShouldReduceTransparency { return display_option(AXInterfaceGetReduceTransparencyEnabled); }
- (BOOL)accessibilityDisplayShouldReduceMotion { return display_option(AXInterfaceGetReduceMotionEnabled); }
- (BOOL)accessibilityDisplayShouldInvertColors { return display_option(AXInterfaceGetClassicInvertColorEnabled); }
- (BOOL)isVoiceOverEnabled { return NO; }
- (BOOL)isSwitchControlEnabled { return NO; }

- (BOOL)setDesktopImageURL:(NSURL *)url forScreen:(NSScreen *)screen
                   options:(NSDictionary<NSWorkspaceDesktopImageOptionKey, id> *)options
                     error:(NSError **)error
{
    if (error)
        *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFeatureUnsupportedError userInfo:nil];
    return NO;
}

- (NSURL *)desktopImageURLForScreen:(NSScreen *)screen { return nil; }
- (NSDictionary<NSWorkspaceDesktopImageOptionKey, id> *)desktopImageOptionsForScreen:(NSScreen *)screen { return nil; }

- (void)requestAuthorizationOfType:(NSWorkspaceAuthorizationType)type
                 completionHandler:(void (^)(NSWorkspaceAuthorization *, NSError *))completionHandler
{
    if (completionHandler) {
        void (^h)(NSWorkspaceAuthorization *, NSError *) = [[completionHandler copy] autorelease];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
            h(nil, [NSError errorWithDomain:NSCocoaErrorDomain code:NSFeatureUnsupportedError userInfo:nil]);
        });
    }
}

@end
