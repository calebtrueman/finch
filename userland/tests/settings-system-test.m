/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What Settings asks of the computer itself (shell/Settings/System.m), with the real tools: only as root, in the VM,
 * whose network and name it puts back. (Finch-only: compare with settings-system-test.expected)
 *
 * With --password, as a person who has logged in (tools/vm/account-console-smoke.exp, whose account's password is
 * passwords[0] and stays that): one's own password, and the login keychain, which follows it.
 */
#import "../shell/Settings/System.m"

static NSString *
runs(NSArray *all)
{
    __block BOOL done = NO;
    __block NSString *wrong = nil;
    as_administrator(@"/usr/sbin/networksetup", all, nil, ^(NSString *w) { wrong = w; done = YES; });
    for (int i = 0; i < 300 && !done; i++)
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    return done ? wrong ?: @"done" : @"no answer";
}

static BOOL
comes(BOOL (^so)(void))
{
    for (int i = 0; i < 150; i++) {
        if (so())
            return YES;
        [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    }
    return NO;
}

static const char *const passwords[] = {"Finch changed password test 2026", "Finch settings password test 2026", "Finch keychain of its own 2026"};
static int failed;

static void
check(const char *what, BOOL so)
{
    printf("%s: %s\n", what, so ? "pass" : "FAIL");
    failed += !so;
}

/* Which of the passwords a keychain opens with, or -1. It's left locked. */
static int
opens_with(SecKeychainRef k)
{
    int which = -1;
    for (int i = 0; i < 3; i++) {
        SecKeychainLock(k);
        if (!SecKeychainUnlock(k, (UInt32)strlen(passwords[i]), passwords[i], true))
            which = which < 0 ? i : 9;
    }
    SecKeychainLock(k);
    return which;
}

static NSString *
changes(int from, int to)
{
    __block NSString *said = nil;
    change_password(@(passwords[from]), @(passwords[to]), ^(NSString *wrong, NSString *but) {
        said = wrong ? [@"not changed: " stringByAppendingString:wrong] : but ?: @"changed";
    });
    comes(^BOOL { return said != nil; });
    return said ?: @"no answer";
}

static int
own_password(void)
{
    if (geteuid() != 6000 || access("/usr/libexec/finch-fseventsd", X_OK)) {
        printf("only as the test's own account, on Finch\n");
        return 2;
    }
    SecKeychainRef login = NULL, other = NULL, was = NULL;
    char path[PATH_MAX];
    UInt32 length = sizeof path;
    check("there is a login keychain", !SecKeychainCopyLogin(&login) && !SecKeychainGetPath(login, &length, path) && opens_with(login) == 0);
    if (failed)
        return 1;
    /* another one, with the password of the account, that is the default */
    NSString *beside = [@(path).stringByDeletingLastPathComponent stringByAppendingPathComponent:@"settings-test.keychain-finch"];
    check("another keychain", !SecKeychainCreate(beside.fileSystemRepresentation, (UInt32)strlen(passwords[0]), passwords[0], false, NULL, &other));
    if (failed)
        return 1;
    SecKeychainCopyDefault(&was);
    check("is made the default", !SecKeychainSetDefault(other));

    check("a wrong password changes nothing", [changes(2, 1) isEqualToString:@"not changed: That isn’t your password."] && opens_with(login) == 0);
    check("the password is changed", [changes(0, 1) isEqualToString:@"changed"]);
    check("the login keychain opens with the new one only", opens_with(login) == 1);
    check("the other keychain still with its own", opens_with(other) == 0);

    /* a login keychain with a password of its own can't follow */
    check("a login keychain with another password", !SecKeychainDelete(login) &&
          !SecKeychainCreate(path, (UInt32)strlen(passwords[2]), passwords[2], false, NULL, &login));
    NSString *said = changes(1, 0);
    printf("  %s\n", said.UTF8String);
    check("the password is changed, and that the keychain's isn't is said",
          [said isEqualToString:@"Your password is changed, but your login keychain still opens with the one it had."]);
    check("which is so", opens_with(login) == 2);

    if (was)
        SecKeychainSetDefault(was);
    check("all put back", !SecKeychainDelete(other) && !SecKeychainDelete(login) &&
          !SecKeychainCreate(path, (UInt32)strlen(passwords[0]), passwords[0], false, NULL, &login) && opens_with(login) == 0);
    return failed != 0;
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        if (argc == 2 && !strcmp(argv[1], "--password"))
            return own_password();
        if (geteuid() || access("/usr/libexec/finch-fseventsd", X_OK)) {
            printf("only as root, on Finch\n");
            return 2;
        }
        __block int heard = 0;
        watch_network(^{ heard++; });
        Service *s = network_services().firstObject;
        NSString *name = computer_name();
        printf("a service: %d, in use: %d, and the computer's name: %d\n", s.name.length > 0, s.on, name.length > 0);
        printf("another name: %s", runs(@[ @[ @"-setcomputername", @"Cellar" ] ]).UTF8String);
        printf(", known: %d, and heard of: %d\n", comes(^BOOL { return [computer_name() isEqualToString:@"Cellar"]; }), comes(^BOOL { return heard > 0; }));
        NSArray *(^now)(void) = ^NSArray * { return network_services().firstObject.servers; };
        printf("name servers and domains, two in one go: %s, ",
               runs(@[ @[ @"-setdnsservers", s.name, @"192.0.2.5", @"2001:db8::5" ], @[ @"-setsearchdomains", s.name, @"example.com" ] ]).UTF8String);
        printf("%d %d\n", comes(^BOOL { return [now() isEqual:@[ @"192.0.2.5", @"2001:db8::5" ]]; }),
               comes(^BOOL { return [network_services().firstObject.domains isEqual:@[ @"example.com" ]]; }));
        printf("what the tool refuses is said: %s\n", runs(@[ @[ @"-setdnsservers", s.name, @"nowhere" ] ]).UTF8String);
        /* (an account that can't be made: its name, asked for with a password on the tool's input) */
        __block NSString *said = nil;
        Person *p = [Person new];
        p.name = @"daemon", p.full = @"Nobody New";
        add_person(p, @"a long enough one", ^(NSString *w, NSString *but) { said = w ?: but ?: @"made"; });
        comes(^BOOL { return said != nil; });
        printf("an account whose name is taken: %s\n", said.UTF8String ?: "no answer");
        /* (more than a socket holds, for a tool that ends without reading) */
        __block NSString *unread = nil;
        as_administrator(@"/usr/bin/true", @[ @[] ], [NSMutableData dataWithLength:4 << 20], ^(NSString *w) { unread = w ?: @"done"; });
        comes(^BOOL { return unread != nil; });
        printf("a tool that doesn't read what it's told: %s\n", unread.UTF8String ?: "no answer");
        NSArray *servers = s.servers.count ? s.servers : @[ @"Empty" ], *domains = s.domains.count ? s.domains : @[ @"Empty" ];
        printf("all put back: %s", runs(@[ [@[ @"-setdnsservers", s.name ] arrayByAddingObjectsFromArray:servers],
                                            [@[ @"-setsearchdomains", s.name ] arrayByAddingObjectsFromArray:domains], @[ @"-setcomputername", name.length ? name : @"Finch" ] ]).UTF8String);
        printf(" %d\n", comes(^BOOL { return [now() isEqual:s.servers]; }));
    }
    return 0;
}
