// SPDX-License-Identifier: MIT OR Apache-2.0
// An app's VPN configuration, and its connection. On macOS a helper (nehelper) keeps configurations
// and nesessionmanager runs them; Finch has neither, nor anything that could carry a tunnel. So a
// configuration can be made and is checked as macOS's, but loading, saving and removing it fail
// with what macOS says when the helper isn't there, the connection's status is "invalid", as that
// of a configuration that isn't saved, and starting it fails. Nothing here may look like a VPN.
#import "NESettings_Finch.h"

NSString *const NEVPNErrorDomain = @"NEVPNErrorDomain";
NSString *const NEVPNConfigurationChangeNotification = @"com.apple.networkextension.app-configuration-changed";
NSString *const NEVPNStatusDidChangeNotification = @"com.apple.networkextension.statuschanged";
NSString *const NEVPNConnectionStartOptionUsername = @"AuthName";
NSString *const NEVPNConnectionStartOptionPassword = @"AuthPassword";
NSString *const NEVPNConnectionErrorDomain = @"NEVPNConnectionErrorDomain";
NSString *const NETunnelProviderErrorDomain = @"NETunnelProviderErrorDomain";

static NSError *vpn_error(NEVPNError code, NSString *description)
{
    return [NSError errorWithDomain:NEVPNErrorDomain code:code userInfo:description ? @{NSLocalizedDescriptionKey : description} : nil];
}
static NSError *no_helper(void) { return vpn_error(NEVPNErrorConfigurationReadWriteFailed, @"IPC failed"); }
static void answer(void (^handler)(NSError *), NSError *error)
{
    if (handler)
        dispatch_async(dispatch_get_main_queue(), ^{ handler(error); });
}

@implementation NEVPNConnection {
    __weak NEVPNManager *_manager;
}
- (instancetype)initFinchManager:(NEVPNManager *)manager
{
    if ((self = [super init]))
        _manager = manager;
    return self;
}
- (NEVPNManager *)manager { return _manager; }
- (NEVPNStatus)status { return NEVPNStatusInvalid; }
- (NSDate *)connectedDate { return nil; }
- (BOOL)startVPNTunnelAndReturnError:(NSError **)error { return [self startVPNTunnelWithOptions:nil andReturnError:error]; }
- (BOOL)startVPNTunnelWithOptions:(NSDictionary<NSString *, NSObject *> *)options andReturnError:(NSError **)error
{
    if (error)
        *error = vpn_error(NEVPNErrorConfigurationInvalid, nil);
    return NO;
}
- (void)stopVPNTunnel {}
- (void)fetchLastDisconnectErrorWithCompletionHandler:(void (^)(NSError *))handler { answer(handler, nil); }
@end

@implementation NETunnelProviderSession
- (BOOL)startTunnelWithOptions:(NSDictionary<NSString *, id> *)options andReturnError:(NSError **)error { return [super startVPNTunnelWithOptions:options andReturnError:error]; }
- (void)stopTunnel { [super stopVPNTunnel]; }
- (BOOL)sendProviderMessage:(NSData *)message returnError:(NSError **)error responseHandler:(void (^)(NSData *))handler
{
    if (error)
        *error = vpn_error(NEVPNErrorConfigurationInvalid, nil);
    return NO;
}
@end

@interface NEVPNManager () <NEFinchSettings>
@end
@implementation NEVPNManager {
    NEVPNProtocol *_protocolConfiguration;
}
static const NEFinchSaidField manager_said[] = {
    {"localizedDescription", "localizedDescription", NULL, 0, NEFinchSaid},
    {"enabled", "enabled", NULL, 0, NEFinchSaid},
    {"protocolConfiguration", "protocolConfiguration", NULL, 0, NEFinchSaid},
    {"onDemandEnabled", "onDemandEnabled", NULL, 0, NEFinchSaid},
    {"onDemandRules", "onDemandRules", NULL, 0, NEFinchSaid},
};
SAYING_ROOT(manager_said)
+ (NEVPNManager *)sharedManager
{
    static NEVPNManager *shared;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ shared = [[NEVPNManager alloc] initFinchConnection:NEVPNConnection.class]; });
    return shared;
}
- (instancetype)init
{
    [NSException raise:NSInternalInconsistencyException format:@"NEVPNManager has one instance, sharedManager"];
    return nil;
}
- (instancetype)initFinchConnection:(Class)connection
{
    if ((self = [super init])) {
        NSBundle *app = NSBundle.mainBundle;
        _localizedDescription = [[app.infoDictionary objectForKey:@"CFBundleDisplayName"] ?: [app.infoDictionary objectForKey:@"CFBundleName"] copy];
        _enabled = YES;
        _connection = [[connection alloc] initFinchManager:self];
    }
    return self;
}
- (NEVPNProtocol *)protocolConfiguration { @synchronized(self) { return _protocolConfiguration; } }
- (void)setProtocolConfiguration:(NEVPNProtocol *)configuration { @synchronized(self) { _protocolConfiguration = [configuration copy]; } }
- (NEVPNProtocol *)protocol { return self.protocolConfiguration; }
- (void)setProtocol:(NEVPNProtocol *)protocol { self.protocolConfiguration = protocol; }
- (NSString *)description
{
    NSMutableString *said = [NSMutableString stringWithString:@"{"];
    [self finchSayTo:said indent:1 forLog:YES];
    [said appendString:@"\n}"];
    return said;
}
/* Which protocols this kind of manager may have. */
- (BOOL)finchTakes:(long long)type { return type == 1 || type == 5; }
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = self.localizedDescription != nil;
    if (!valid)
        [errors addObject:@"Missing name"];
    for (NEOnDemandRule *rule in self.onDemandRules)
        valid &= NEFinchValid(rule, errors);
    /* (a provider's protocol is of the app that has the provider) */
    NEVPNProtocol *protocol = self.protocolConfiguration;
    if ([protocol isKindOfClass:NETunnelProviderProtocol.class] && ![protocol valueForKey:@"pluginType"])
        [protocol setValue:NSBundle.mainBundle.bundleIdentifier forKey:@"pluginType"];
    return NEFinchValid(protocol, errors) && valid;
}

- (void)loadFromPreferencesWithCompletionHandler:(void (^)(NSError *))handler { answer(handler, no_helper()); }
- (void)removeFromPreferencesWithCompletionHandler:(void (^)(NSError *))handler { answer(handler, no_helper()); }
- (void)saveToPreferencesWithCompletionHandler:(void (^)(NSError *))handler
{
    NSMutableArray *errors = [NSMutableArray array];
    if (!self.protocolConfiguration || ![self finchTakes:self.protocolConfiguration.type])
        answer(handler, vpn_error(NEVPNErrorConfigurationInvalid, @"Missing protocol or protocol has invalid type"));
    else if (![self checkValidityAndCollectErrors:errors])
        answer(handler, vpn_error(NEVPNErrorConfigurationInvalid, errors.count ? [errors componentsJoinedByString:@"'\n'"] : nil));
    else
        answer(handler, no_helper());
}
- (void)setAuthorization:(AuthorizationRef)authorization { (void)authorization; }
@end

@implementation NETunnelProviderManager {
    BOOL _perApp;
}
- (instancetype)init
{
    if ((self = [super initFinchConnection:NETunnelProviderSession.class]))
        _safariDomains = _mailDomains = _calendarDomains = _contactsDomains = _excludedDomains = _associatedDomains = @[];
    return self;
}
+ (instancetype)forPerAppVPN
{
    NETunnelProviderManager *manager = [self new];
    manager->_perApp = YES;
    return manager;
}
+ (void)loadAllFromPreferencesWithCompletionHandler:(void (^)(NSArray<NETunnelProviderManager *> *, NSError *))handler
{
    if (handler)
        dispatch_async(dispatch_get_main_queue(), ^{ handler(nil, no_helper()); });
}
/* (the rules of the configuration as it was saved, which none was) */
- (NSArray<NEAppRule *> *)copyAppRules { return nil; }
- (NETunnelProviderRoutingMethod)routingMethod { return _perApp ? NETunnelProviderRoutingMethodSourceApplication : NETunnelProviderRoutingMethodDestinationIP; }
- (BOOL)finchTakes:(long long)type { return type == 4 || type == 5; }
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = [super checkValidityAndCollectErrors:errors];
    if (_perApp)
        for (NEAppRule *rule in self.appRules)
            valid &= NEFinchValid(rule, errors);
    return valid;
}
@end
