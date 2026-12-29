/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What Settings asks of the computer itself (shell/Settings/System.m), with the real tools: only as root, in the VM,
 * whose network and name it puts back. (Finch-only: compare with settings-system-test.expected)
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

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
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
        add_person(p, @"a long enough one", ^(NSString *w) { said = w ?: @"made"; });
        comes(^BOOL { return said != nil; });
        printf("an account whose name is taken: %s\n", said.UTF8String ?: "no answer");
        NSArray *servers = s.servers.count ? s.servers : @[ @"Empty" ], *domains = s.domains.count ? s.domains : @[ @"Empty" ];
        printf("all put back: %s", runs(@[ [@[ @"-setdnsservers", s.name ] arrayByAddingObjectsFromArray:servers],
                                            [@[ @"-setsearchdomains", s.name ] arrayByAddingObjectsFromArray:domains], @[ @"-setcomputername", name.length ? name : @"Finch" ] ]).UTF8String);
        printf(" %d\n", comes(^BOOL { return [now() isEqual:s.servers]; }));
    }
    return 0;
}
