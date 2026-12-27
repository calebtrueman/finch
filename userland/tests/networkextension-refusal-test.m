// SPDX-License-Identifier: MIT OR Apache-2.0
// What becomes of a VPN in Finch, which has nothing to keep one or carry it: a configuration is
// checked, and then isn't saved; none is loaded; a connection is invalid and doesn't start; and no
// class is there that a provider would be made of. Finch's framework only: on macOS this would ask
// the user, and touch their own VPN settings, so the test stops at once if that one is loaded.
#import <NetworkExtension/NetworkExtension.h>

static void said(const char *what, NSError *error)
{
    printf("  %s: %s %ld '%s'\n", what, error ? error.domain.UTF8String : "no error", (long)error.code,
           error.userInfo[NSLocalizedDescriptionKey] ? [error.userInfo[NSLocalizedDescriptionKey] UTF8String] : "");
}

static void waited(const char *what, void (^start)(void (^)(NSError *)))
{
    __block BOOL done = NO, returned = NO;
    start(^(NSError *error) {
        printf("  later %d, on the main thread %d\n", returned, NSThread.isMainThread);
        said(what, error);
        done = YES;
    });
    returned = YES;
    NSDate *limit = [NSDate dateWithTimeIntervalSinceNow:10];
    while (!done && limit.timeIntervalSinceNow > 0)
        [NSRunLoop.mainRunLoop runMode:NSDefaultRunLoopMode beforeDate:limit];
    if (!done)
        printf("  %s: no answer\n", what);
}

static int posted;

static void refused(const char *title, NEVPNManager *m)
{
    printf("== %s\n", title);
    waited("save", ^(void (^done)(NSError *)) { [m saveToPreferencesWithCompletionHandler:done]; });
    waited("load", ^(void (^done)(NSError *)) { [m loadFromPreferencesWithCompletionHandler:done]; });
    waited("remove", ^(void (^done)(NSError *)) { [m removeFromPreferencesWithCompletionHandler:done]; });
    NEVPNConnection *c = m.connection;
    NSError *error = nil;
    BOOL started = [c startVPNTunnelAndReturnError:&error];
    printf("  started %d\n", started);
    said("start", error);
    error = nil;
    started = [c startVPNTunnelWithOptions:@{NEVPNConnectionStartOptionUsername : @"user"} andReturnError:&error];
    printf("  started with options %d, and without a place for the error %d\n", started, [c startVPNTunnelWithOptions:nil andReturnError:NULL]);
    said("start with options", error);
    if ([c isKindOfClass:NETunnelProviderSession.class]) {
        NETunnelProviderSession *s = (NETunnelProviderSession *)c;
        error = nil;
        started = [s startTunnelWithOptions:nil andReturnError:&error];
        printf("  the session started %d\n", started);
        said("start the session", error);
        error = nil;
        __block BOOL answered = NO;
        BOOL sent = [s sendProviderMessage:[NSData data] returnError:&error responseHandler:^(NSData *data) { (void)data; answered = YES; }];
        [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        printf("  a message sent %d, answered %d\n", sent, answered);
        said("message", error);
        [s stopTunnel];
    }
    [c stopVPNTunnel];
    waited("last disconnect", ^(void (^done)(NSError *)) { [c fetchLastDisconnectErrorWithCompletionHandler:done]; });
    printf("  status %ld, since %s, notifications %d\n", (long)c.status, c.connectedDate ? "some time" : "never", posted);
}

int main(void)
{
    @autoreleasepool {
        if (![NEVPNManager instancesRespondToSelector:NSSelectorFromString(@"initFinchConnection:")]) {
            printf("not Finch's framework: nothing run\n");
            return 1;
        }
        for (NSString *name in @[ NEVPNStatusDidChangeNotification, NEVPNConfigurationChangeNotification ])
            [NSNotificationCenter.defaultCenter addObserverForName:name object:nil queue:nil usingBlock:^(NSNotification *n) { (void)n; posted++; }];

        NEVPNManager *shared = NEVPNManager.sharedManager;
        shared.localizedDescription = nil;
        refused("a manager, as it is", shared);
        shared.protocolConfiguration = [NETunnelProviderProtocol new];
        refused("a manager, with a provider's protocol", shared);
        NEVPNProtocolIKEv2 *k = [NEVPNProtocolIKEv2 new];
        shared.protocolConfiguration = k;
        shared.onDemandRules = @[ [NEOnDemandRule new] ];
        refused("a manager, with much that is wrong", shared);
        k.serverAddress = @"vpn.example.test";
        k.useExtendedAuthentication = YES;
        shared.protocolConfiguration = k;
        shared.onDemandRules = nil;
        shared.localizedDescription = @"Example";
        shared.enabled = shared.onDemandEnabled = YES;
        refused("a manager, with nothing wrong", shared);

        NETunnelProviderManager *t = [NETunnelProviderManager new];
        t.localizedDescription = @"Example";
        t.protocolConfiguration = [NEVPNProtocolIPSec new];
        refused("a tunnel provider's, with IPSec", t);
        NETunnelProviderProtocol *p = [NETunnelProviderProtocol new];
        p.serverAddress = @"vpn.example.test";
        p.providerBundleIdentifier = @"org.example.app.tunnel";
        t.protocolConfiguration = p;
        refused("a tunnel provider's, not an app's", t);
        t = [NETunnelProviderManager forPerAppVPN];
        t.localizedDescription = @"Example";
        t.protocolConfiguration = p;
        t.appRules = @[ [[NEAppRule alloc] initWithSigningIdentifier:@"com.apple.Safari" designatedRequirement:@"anchor apple"] ];
        refused("a tunnel provider's, per app", t);
        [t saveToPreferencesWithCompletionHandler:nil];
        [t removeFromPreferencesWithCompletionHandler:nil];
        __block NSArray *all = @[];
        waited("load all", ^(void (^done)(NSError *)) {
            [NETunnelProviderManager loadAllFromPreferencesWithCompletionHandler:^(NSArray<NETunnelProviderManager *> *managers, NSError *error) {
                all = managers;
                done(error);
            }];
        });
        printf("  all: %s\n", all ? "some" : "none");
        @try {
            printf("a second NEVPNManager: %s\n", [NEVPNManager new] ? "made" : "none");
        } @catch (NSException *e) {
            printf("a second NEVPNManager: raises\n");
        }

        /* (what isn't done is not there, so that an app that looks for it doesn't take it for done) */
        for (NSString *name in @[ @"NEProvider", @"NETunnelProvider", @"NEPacketTunnelProvider", @"NEAppProxyProvider", @"NETransparentProxyProvider", @"NEDNSProxyProvider",
                                  @"NEFilterProvider", @"NEFilterDataProvider", @"NEFilterPacketProvider", @"NEFilterManager", @"NEDNSProxyManager", @"NEDNSSettingsManager",
                                  @"NERelayManager", @"NETransparentProxyManager", @"NEAppProxyProviderManager" ])
            printf("%s: %s\n", name.UTF8String, NSClassFromString(name) ? "there" : "not there");
    }
    return 0;
}
