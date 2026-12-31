/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Settings, by what the services that own the settings say afterwards: in a temporary home, on a headless window
 * server, with an audio server of the test's own.
 * (Finch-only: compare with settings-test.expected)
 *
 *   finch-settings-test FINCH-WINDOWSERVER SETTINGS.APP APPLEEVENTSD [PICTURE-FOLDER]
 */
#include "files-desk.h"
#include "audioserver.h"
#import <Carbon/Carbon.h>
#include <mach-o/dyld.h>

static pid_t settings;
static NSPoint origin; /* the window's top left on the screen */

static BOOL
pane(NSString *title)
{
    __block NSRect f = NSZeroRect;
    BOOL found = until(^BOOL {
        return find(^BOOL(const FWSWindowInfo *w) {
            if (w->pid != settings || strcmp(w->title, title.UTF8String) || w->level)
                return NO;
            f = NSMakeRect(w->frame.x, w->frame.y, w->frame.width, w->frame.height);
            return YES;
        }, NULL);
    });
    origin = f.origin;
    return found;
}

/* A press at a place in the window. */
static void
hit(double x, double y)
{
    click(origin.x + x, origin.y + y);
}

static NSString *computer; /* what settings-system.m has for one */

static NSArray<NSString *> *
runs(void)
{
    return [NSDictionary dictionaryWithContentsOfFile:computer][@"runs"];
}

static NSString *
person_now(NSUInteger i)
{
    NSArray *all = [NSDictionary dictionaryWithContentsOfFile:computer][@"people"];
    NSDictionary *d = i < all.count ? all[i] : nil;
    return d ? [NSString stringWithFormat:@"%@, %@, %@%@", d[@"name"], d[@"full"], [d[@"administrator"] boolValue] ? @"administrator, " : @"", d[@"password"]] : nil;
}

#define TAB press(48, '\t', 0)

/* What a text field has, typed anew. */
static void
fill(double x, double y, const char *text)
{
    hit(x, y);
    usleep(200000);
    press(0, 'a', CMD);
    type(text);
}

static NSString *
of(CFStringRef key, CFStringRef domain)
{
    CFPreferencesAppSynchronize(domain);
    CFPreferencesSynchronize(domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost);
    id v = CFBridgingRelease(CFPreferencesCopyValue(key, domain, kCFPreferencesCurrentUser, kCFPreferencesAnyHost));
    return v ? [v description] : @"nothing";
}

static BOOL
becomes(CFStringRef key, CFStringRef domain, NSString *value)
{
    BOOL is = until(^BOOL { return [of(key, domain) isEqualToString:value]; });
    if (!is)
        printf("(%s is %s) ", CFStringGetCStringPtr(key, kCFStringEncodingUTF8), of(key, domain).UTF8String);
    return is;
}

/* A pop-up button's item, by its name. */
static void
choose(double x, double y, const char *name)
{
    hit(x, y);
    settle();
    type(name);
    RETURN;
    settle();
}

static BOOL
enabled(NSString *layout)
{
    CFPreferencesAppSynchronize(CFSTR("com.apple.HIToolbox"));
    for (id s in CFBridgingRelease(TISCreateInputSourceList(NULL, false)))
        if ([(__bridge NSString *)TISGetInputSourceProperty((__bridge TISInputSourceRef)s, kTISPropertyLocalizedName) isEqualToString:layout])
            return YES;
    return NO;
}

static const AudioObjectPropertyAddress volume = {kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeOutput, 0},
                                        mute = {kAudioDevicePropertyMute, kAudioObjectPropertyScopeOutput, 0};

static AudioObjectID
output(void)
{
    AudioObjectPropertyAddress a = {kAudioHardwarePropertyDefaultOutputDevice, kAudioObjectPropertyScopeGlobal, 0};
    AudioObjectID d = 0;
    UInt32 size = sizeof d;
    AudioObjectGetPropertyData(kAudioObjectSystemObject, &a, 0, NULL, &size, &d);
    return d;
}

static double
level(void)
{
    Float32 v = -1;
    UInt32 size = sizeof v;
    AudioObjectGetPropertyData(output(), &volume, 0, NULL, &size, &v);
    return v;
}

static BOOL
muted(void)
{
    UInt32 v = 9, size = sizeof v;
    AudioObjectGetPropertyData(output(), &mute, 0, NULL, &size, &v);
    return v == 1;
}

/* An app that says it opens all that the pane has. */
static void
opener_app(NSString *name, NSString *apps)
{
    NSString *path = make_app(name), *info = [path stringByAppendingPathComponent:@"Contents/Info.plist"];
    NSMutableDictionary *d = [NSMutableDictionary dictionaryWithContentsOfFile:info];
    d[@"CFBundleDocumentTypes"] = @[ @{@"CFBundleTypeRole" : @"Editor", @"LSItemContentTypes" : @[ @"public.html", @"public.plain-text", @"com.adobe.pdf", @"public.png", @"public.jpeg", @"public.mp3", @"public.mpeg-4" ]} ];
    d[@"CFBundleURLTypes"] = @[ @{@"CFBundleURLName" : @"links", @"CFBundleURLSchemes" : @[ @"http", @"https", @"mailto" ]} ];
    [d writeToFile:info atomically:YES];
    [NSFileManager.defaultManager moveItemAtPath:path toPath:[apps stringByAppendingPathComponent:[name stringByAppendingString:@".app"]] error:NULL];
}

static NSString *
opens(NSString *what)
{
    NSString *s = [what containsString:@"."] ? CFBridgingRelease(LSCopyDefaultRoleHandlerForContentType((__bridge CFStringRef)what, kLSRolesAll))
                                             : CFBridgingRelease(LSCopyDefaultHandlerForURLScheme((__bridge CFStringRef)what));
    return s.pathExtension ?: @"nothing";
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        if (argc < 4)
            return app(); /* (a copy of this, that opens files) */
        if (argc > 4)
            folder = @(argv[4]);
        audio_server_start();
        server = start_desktop(argv[1]);
        NSFileManager *fm = NSFileManager.defaultManager;
        NSString *apps = [home stringByAppendingPathComponent:@"Applications"];
        [fm createDirectoryAtPath:apps withIntermediateDirectories:YES attributes:nil error:NULL];
        NSString *me = [apps stringByAppendingPathComponent:@"Settings.app"];
        [fm copyItemAtPath:@(argv[2]) toPath:me error:NULL];
        /* (the computer's own settings are the test's too: settings-system.m, built in beside this) */
        char exe[PATH_MAX], real[PATH_MAX];
        uint32_t room = sizeof exe;
        _NSGetExecutablePath(exe, &room);
        NSString *program = [me stringByAppendingPathComponent:@"Contents/MacOS/Settings"];
        [fm removeItemAtPath:program error:NULL];
        [fm copyItemAtPath:[@(realpath(exe, real)).stringByDeletingLastPathComponent stringByAppendingPathComponent:@"finch-settings-fixture"] toPath:program error:NULL];
        computer = [home stringByAppendingPathComponent:@"computer.plist"];
        NSDictionary *wired = @{@"name" : @"Ethernet", @"on" : @YES, @"method" : @"DHCP", @"address" : @"192.0.2.10", @"mask" : @"255.255.255.0",
                                @"router" : @"192.0.2.1", @"servers" : @[], @"domains" : @[], @"givenServers" : @[ @"192.0.2.1" ],
                                @"givenDomains" : @[ @"example.org" ], @"connected" : @YES};
        NSMutableDictionary *other = [wired mutableCopy];
        [other addEntriesFromDictionary:@{@"name" : @"USB Ethernet", @"address" : @"", @"mask" : @"", @"router" : @"", @"connected" : @NO, @"givenServers" : @[], @"givenDomains" : @[]}];
        [@{@"name" : @"Workshop", @"runs" : @[], @"people" : @[ @{@"name" : @"ada", @"full" : @"Ada Lovelace", @"administrator" : @YES, @"password" : @"first engine 1843"},
                                                                    @{@"name" : @"mary", @"full" : @"Mary Somerville", @"password" : @"on the connexion"} ],
           @"services" : @[ wired, other ]} writeToFile:computer atomically:YES];
        opener_app(@"Reader", apps);
        opener_app(@"Writer", apps);
        /* (before anything is shown: what the computer the test runs on has for these is its user's) */
        for (NSString *what in @[ @"http", @"https", @"mailto", @"public.html", @"public.plain-text", @"com.adobe.pdf", @"public.png", @"public.mp3", @"public.mpeg-4" ])
            if ([what containsString:@"."])
                LSSetDefaultRoleHandlerForContentType((__bridge CFStringRef)what, kLSRolesAll, CFSTR("org.finch.desktoptest.Reader"));
            else
                LSSetDefaultHandlerForURLScheme((__bridge CFStringRef)what, CFSTR("org.finch.desktoptest.Reader"));

        settings = start([me stringByAppendingPathComponent:@"Contents/MacOS/Settings"]);
        printf("-- appearance: %d\n", pane(@"Appearance"));
        settle();
        picture(@"settings-appearance.png");
        const CFStringRef global = kCFPreferencesAnyApplication, access = CFSTR("com.apple.universalaccess"), keys = CFSTR("com.apple.HIToolbox");
        hit(523, 91);
        printf("Night: %d\n", becomes(CFSTR("AppleInterfaceStyle"), global, @"Dark"));
        settle();
        picture(@"settings-appearance-night.png");
        choose(493, 193, "Classic");
        printf("the Classic style: %d\n", becomes(CFSTR("FinchTheme"), global, @"Classic"));
        hit(373, 319);
        printf("less motion: %d\n", becomes(CFSTR("reduceMotion"), access, @"1"));
        settle();
        picture(@"settings-appearance-all.png");
        choose(493, 193, "Fieldwork");
        printf("Finch's own style is no choice: %d\n", becomes(CFSTR("FinchTheme"), global, @"nothing"));
        if (!getenv("FINCH_TEST_NIGHT"))
            hit(420, 91);
        printf("Day is none either: %d\n", getenv("FINCH_TEST_NIGHT") || becomes(CFSTR("AppleInterfaceStyle"), global, @"nothing"));

        press(19, '2', CMD);
        printf("-- keyboard: %d\n", pane(@"Keyboard"));
        settle();
        hit(391, 182);
        printf("French is one to choose from: %d\n", until(^BOOL { return enabled(@"French"); }));
        choose(493, 92, "French");
        printf("it's in use: %d, with the window server %d\n", becomes(CFSTR("AppleCurrentKeyboardLayoutInputSourceID"), keys, @"com.apple.keylayout.French"),
               until(^BOOL { FWSInputState st; return FWSGetInputState(&st) && !strcmp(st.key_layout, "com.apple.keylayout.French"); }));
        picture(@"settings-keyboard.png");
        /* by the keyboard: from the pop-up button to the layouts, their second */
        press(48, '\t', 0);
        settle();
        picture(@"settings-keyboard-popup.png");
        press(48, '\t', 0);
        DOWN;
        press(49, ' ', 0);
        settle();
        picture(@"settings-keyboard-list.png");
        printf("British, with the keyboard: %d\n", until(^BOOL { return enabled(@"British"); }));
        hit(391, 182);
        printf("French goes: %d, and what's left is in use %d\n", until(^BOOL { return !enabled(@"French"); }),
               until(^BOOL { FWSInputState st; return FWSGetInputState(&st) && strcmp(st.key_layout, "com.apple.keylayout.French"); }));

        press(20, '3', CMD);
        printf("-- sound: %d\n", pane(@"Sound"));
        settle();
        hit(493, 128);
        printf("the volume at the middle: %d\n", until(^BOOL { return fabs(level() - 0.5) < 0.06; }));
        hit(373, 159);
        printf("muted: %d\n", until(^BOOL { return muted(); }));
        settle();
        picture(@"settings-sound.png");
        Float32 quiet = 0.1f;
        UInt32 off = 0;
        AudioObjectSetPropertyData(output(), &volume, 0, NULL, sizeof quiet, &quiet);
        AudioObjectSetPropertyData(output(), &mute, 0, NULL, sizeof off, &off);
        settle();
        picture(@"settings-sound-elsewhere.png"); /* (what another program sets shows) */
        hit(373, 159);
        printf("after another program let it sound: muted again %d\n", until(^BOOL { return muted(); }));

        press(21, '4', CMD);
        printf("-- network: %d\n", pane(@"Network"));
        settle();
        picture(@"settings-network.png");
        choose(493, 221, "Here");
        /* the address, by the keyboard: then its mask, the router, and both kinds of names */
        fill(493, 256, "192.0.2.300");
        hit(620, 484);
        settle();
        picture(@"settings-network-wrong.png");
        printf("an address that isn't one is said to be wrong, and nothing is asked for: %lu\n", (unsigned long)runs().count);
        fill(493, 256, "192.0.2.77");
        TAB, TAB, TAB;
        type("192.0.2.5, 2001:db8::5");
        TAB;
        type("example.com");
        settle();
        picture(@"settings-network-typed.png");
        hit(620, 484);
        until(^BOOL { return runs().count >= 3; });
        settle();
        picture(@"settings-network-applied.png");
        /* a change made elsewhere shows; one asked for and refused stays as it was typed */
        NSMutableDictionary *c = [NSMutableDictionary dictionaryWithContentsOfFile:computer];
        c[@"name"] = @"Attic";
        [c writeToFile:computer atomically:YES];
        usleep(500000);
        fill(493, 437, "refused.example");
        hit(620, 484);
        until(^BOOL { return runs().count >= 4; });
        settle();
        picture(@"settings-network-refused.png");
        hit(530, 484); /* Put Back */
        settle();
        hit(493, 437);
        TAB; /* the computer's name, which comes into sight; Return is Apply */
        settle();
        picture(@"settings-network-name.png");
        press(0, 'a', CMD);
        type("Cellar");
        RETURN;
        until(^BOOL { return runs().count >= 5; });
        usleep(600000); /* (the field has the keyboard again when it's done) */
        settle();
        for (int i = 0; i < 7; i++)
            press(48, '\t', SHIFT); /* back up to whether it's in use */
        settle();
        picture(@"settings-network-back.png");
        press(49, ' ', 0);
        hit(620, 484);
        until(^BOOL { return runs().count >= 6; });
        settle();
        picture(@"settings-network-off.png");
        for (NSString *r in runs())
            printf("  %s\n", r.UTF8String);

        press(23, '5', CMD);
        printf("-- accounts: %d\n", pane(@"Accounts"));
        settle();
        picture(@"settings-accounts.png");
        hit(400, 153); /* Change Name... */
        settle();
        press(0, 'a', CMD);
        type("Ada King");
        TAB;
        type("not this one");
        RETURN;
        usleep(700000);
        settle();
        picture(@"settings-accounts-wrong.png");
        printf("with a wrong password the name stays: %s\n", person_now(0).UTF8String);
        press(0, 'a', CMD);
        type("first engine 1843");
        RETURN;
        printf("with the right one it's another: %d\n", until(^BOOL { return [person_now(0) hasPrefix:@"ada, Ada King,"]; }));
        settle();
        hit(520, 153); /* Change Password... */
        settle();
        type("first engine 1843");
        TAB;
        type("short");
        TAB;
        type("short");
        RETURN;
        settle();
        picture(@"settings-accounts-short.png");
        printf("too short a password isn't taken: %s\n", person_now(0).UTF8String);
        press(48, '\t', SHIFT);
        type("second engine 1843");
        TAB;
        type("second engine 1843");
        RETURN;
        until(^BOOL { return [person_now(0) hasSuffix:@"second engine 1843"]; });
        printf("a new one is: %s\n", person_now(0).UTF8String);
        settle();
        /* a login keychain that didn't follow: said once the password is changed, which isn't asked for again */
        NSMutableDictionary *now = [NSPropertyListSerialization propertyListWithData:[NSData dataWithContentsOfFile:computer]
                                                                             options:NSPropertyListMutableContainers format:NULL error:NULL];
        now[@"people"][0][@"keychain"] = @"its own";
        [now writeToFile:computer atomically:YES];
        hit(520, 153);
        settle();
        type("second engine 1843");
        TAB;
        type("third engine 1843");
        TAB;
        type("third engine 1843");
        RETURN;
        until(^BOOL { return [person_now(0) hasSuffix:@"third engine 1843"]; });
        printf("one that the keychain doesn't follow: %s\n", person_now(0).UTF8String);
        usleep(500000);
        settle();
        picture(@"settings-accounts-keychain.png");
        RETURN;
        settle();
        hit(420, 395); /* Add Account... */
        settle();
        type("Grace Hopper");
        settle();
        picture(@"settings-accounts-add.png");
        TAB, TAB;
        type("first compiler 1952");
        TAB;
        type("first compiler 1952");
        RETURN;
        until(^BOOL { return person_now(2) != nil; });
        printf("another account: %s\n", person_now(2).UTF8String);
        usleep(500000);
        settle();
        picture(@"settings-accounts-added.png");
        hit(420, 395);
        settle();
        ESCAPE;
        settle();
        printf("and one that's cancelled: %d\n", person_now(3) == nil);

        press(22, '6', CMD);
        printf("-- default apps: %d\n", pane(@"Default Apps"));
        settle();
        picture(@"settings-apps.png");
        printf("text: %s, web pages: %s\n", opens(@"public.plain-text").UTF8String, opens(@"http").UTF8String);
        choose(493, 164, "Writer");
        until(^BOOL { return [opens(@"public.plain-text") isEqualToString:@"Writer"]; });
        choose(493, 92, "Writer");
        until(^BOOL { return [opens(@"https") isEqualToString:@"Writer"]; });
        printf("text: %s, web pages: %s and %s, their files: %s, mail still: %s\n", opens(@"public.plain-text").UTF8String, opens(@"http").UTF8String,
               opens(@"https").UTF8String, opens(@"public.html").UTF8String, opens(@"mailto").UTF8String);
        settle();
        picture(@"settings-apps-chosen.png");

        press(13, 'w', CMD);
        int status = -1;
        waitpid(settings, &status, 0);
        printf("-- closing its window ends it: %d\n", WIFEXITED(status) && !WEXITSTATUS(status));
        settings = start([me stringByAppendingPathComponent:@"Contents/MacOS/Settings"]);
        printf("it opens where it was: %d\n", pane(@"Default Apps"));

        /* the links apps have to macOS's panes */
        kill(settings, SIGTERM);
        waitpid(settings, &status, 0);
        char service[64];
        snprintf(service, sizeof service, "org.finch.test.appleeventsd.%d", getpid());
        setenv("FINCH_APPLEEVENTSD", service, 1);
        char *ae[] = {argv[3], "--service", service, NULL};
        posix_spawn(&events, argv[3], NULL, NULL, ae, environ);
        const char *named = service;
        until(^BOOL {
            mach_port_t port = MACH_PORT_NULL;
            return bootstrap_look_up(bootstrap_port, named, &port) == 0;
        });
        LSSetDefaultHandlerForURLScheme(CFSTR("x-apple.systempreferences"), CFSTR("org.finch.Settings"));
        NSURL *link = [NSURL URLWithString:@"x-apple.systempreferences:com.apple.Sound-Settings.extension"];
        /* (macOS's is System Settings.app; in the VM it's Finch's installed one) */
        BOOL own = [[NSWorkspace.sharedWorkspace URLForApplicationToOpenURL:link].lastPathComponent isEqualToString:@"Settings.app"];
        settings = 0;
        if (own) /* (never the computer's own) */
            [NSWorkspace.sharedWorkspace openURL:link];
        NSRunningApplication *(^running)(void) = ^NSRunningApplication * {
            return [NSRunningApplication runningApplicationsWithBundleIdentifier:@"org.finch.Settings"].firstObject;
        };
        if (own && until(^BOOL { return running() != nil; }))
            settings = running().processIdentifier;
        printf("a link to macOS's Sound: %d\n", settings && pane(@"Sound"));
        if (settings)
            [NSWorkspace.sharedWorkspace openURL:[NSURL URLWithString:@"x-apple.systempreferences:com.apple.preference.keyboard?Shortcuts"]];
        printf("and to its Keyboard, while it's open: %d\n", settings && pane(@"Keyboard"));
        if (settings)
            kill(settings, SIGTERM);
        kill(events, SIGTERM);
        kill(server, SIGTERM);
        [fm removeItemAtPath:home error:NULL];
    }
    return 0;
}
