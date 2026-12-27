// SPDX-License-Identifier: MIT OR Apache-2.0
// NetworkExtension's settings: what each starts with, keeps, encodes, copies, says of itself and
// finds wrong with itself. The same output against Apple's framework and Finch's (the first line
// names the image). Nothing here loads or saves a configuration, or starts one: on macOS those are
// the user's own VPN settings (networkextension-refusal-test has them, for Finch's alone).
#import <NetworkExtension/NetworkExtension.h>
#include <dlfcn.h>
#include <objc/message.h>
#include <objc/runtime.h>

static NSString *text(id value, int depth);

/* Writes down what is encoded, under which key and as what, in order. */
@interface Recorder : NSCoder
@property NSMutableString *lines;
@property int depth;
@end
@implementation Recorder
- (BOOL)allowsKeyedCoding { return YES; }
- (BOOL)requiresSecureCoding { return YES; }
- (void)add:(NSString *)kind key:(NSString *)key value:(NSString *)value { [_lines appendFormat:@"%*s%@ %@ = %@\n", 4 + 2 * _depth, "", kind, key, value]; }
- (void)encodeObject:(id)object forKey:(NSString *)key
{
    if ([NSStringFromClass([object class]) hasPrefix:@"NE"]) {
        [self add:@"object" key:key value:NSStringFromClass([object class])];
        _depth++;
        [object encodeWithCoder:self];
        _depth--;
    } else if ([object isKindOfClass:NSArray.class] && [NSStringFromClass([[object firstObject] class]) hasPrefix:@"NE"]) {
        [self add:@"array" key:key value:[NSString stringWithFormat:@"%lu", [object count]]];
        for (id one in object)
            [self encodeObject:one forKey:@"-"];
    } else {
        [self add:@"object" key:key value:text(object, 0)];
    }
}
- (void)encodeConditionalObject:(id)object forKey:(NSString *)key { [self add:@"conditional" key:key value:text(object, 0)]; }
- (void)encodeBool:(BOOL)value forKey:(NSString *)key { [self add:@"bool" key:key value:@(value).stringValue]; }
- (void)encodeInt:(int)value forKey:(NSString *)key { [self add:@"int" key:key value:@(value).stringValue]; }
- (void)encodeInt32:(int32_t)value forKey:(NSString *)key { [self add:@"int32" key:key value:@(value).stringValue]; }
- (void)encodeInt64:(int64_t)value forKey:(NSString *)key { [self add:@"int64" key:key value:@(value).stringValue]; }
- (void)encodeInteger:(NSInteger)value forKey:(NSString *)key { [self add:@"integer" key:key value:@(value).stringValue]; }
- (void)encodeDouble:(double)value forKey:(NSString *)key { [self add:@"double" key:key value:@(value).stringValue]; }
- (void)encodeBytes:(const uint8_t *)bytes length:(NSUInteger)length forKey:(NSString *)key { [self add:@"bytes" key:key value:@(length).stringValue]; }
@end

static NSDictionary<NSString *, NSArray<NSString *> *> *properties(void)
{
    static NSDictionary *all;
    if (!all)
        all = @{
            @"NEVPNProtocol" : @[ @"serverAddress", @"username", @"passwordReference", @"identityReference", @"identityData", @"identityDataPassword",
                                  @"disconnectOnSleep", @"proxySettings", @"includeAllNetworks", @"excludeLocalNetworks", @"excludeCellularServices",
                                  @"excludeAPNs", @"excludeDeviceCommunication", @"enforceRoutes" ],
            @"NEVPNProtocolIPSec" : @[ @"authenticationMethod", @"useExtendedAuthentication", @"sharedSecretReference", @"localIdentifier", @"remoteIdentifier" ],
            @"NEVPNProtocolIKEv2" : @[ @"deadPeerDetectionRate", @"serverCertificateIssuerCommonName", @"serverCertificateCommonName", @"certificateType",
                                       @"useConfigurationAttributeInternalIPSubnet", @"IKESecurityAssociationParameters", @"childSecurityAssociationParameters",
                                       @"disableMOBIKE", @"disableRedirect", @"enablePFS", @"allowPostQuantumKeyExchangeFallback", @"enableRevocationCheck",
                                       @"strictRevocationCheck", @"minimumTLSVersion", @"maximumTLSVersion", @"mtu", @"ppkConfiguration" ],
            @"NEVPNIKEv2SecurityAssociationParameters" : @[ @"encryptionAlgorithm", @"integrityAlgorithm", @"diffieHellmanGroup", @"postQuantumKeyExchangeMethods", @"lifetimeMinutes" ],
            @"NEVPNIKEv2PPKConfiguration" : @[ @"identifier", @"keychainReference", @"isMandatory" ],
            @"NETunnelProviderProtocol" : @[ @"providerConfiguration", @"providerBundleIdentifier" ],
            @"NEOnDemandRule" : @[ @"action", @"DNSSearchDomainMatch", @"DNSServerAddressMatch", @"interfaceTypeMatch", @"SSIDMatch", @"probeURL" ],
            @"NEOnDemandRuleEvaluateConnection" : @[ @"connectionRules" ],
            @"NEEvaluateConnectionRule" : @[ @"action", @"matchDomains", @"useDNSServers", @"probeURL" ],
            @"NETunnelNetworkSettings" : @[ @"tunnelRemoteAddress", @"DNSSettings", @"proxySettings" ],
            @"NEPacketTunnelNetworkSettings" : @[ @"IPv4Settings", @"IPv6Settings", @"tunnelOverheadBytes", @"MTU" ],
            @"NEIPv4Settings" : @[ @"addresses", @"subnetMasks", @"router", @"includedRoutes", @"excludedRoutes" ],
            @"NEIPv4Route" : @[ @"destinationAddress", @"destinationSubnetMask", @"gatewayAddress" ],
            @"NEIPv6Settings" : @[ @"addresses", @"networkPrefixLengths", @"includedRoutes", @"excludedRoutes" ],
            @"NEIPv6Route" : @[ @"destinationAddress", @"destinationNetworkPrefixLength", @"gatewayAddress" ],
            @"NEDNSSettings" : @[ @"dnsProtocol", @"servers", @"searchDomains", @"domainName", @"matchDomains", @"matchDomainsNoSearch", @"allowFailover" ],
            @"NEDNSOverTLSSettings" : @[ @"serverName", @"identityReference" ],
            @"NEDNSOverHTTPSSettings" : @[ @"serverURL", @"identityReference" ],
            @"NEProxyServer" : @[ @"address", @"port", @"authenticationRequired", @"username", @"password" ],
            @"NEProxySettings" : @[ @"autoProxyConfigurationEnabled", @"proxyAutoConfigurationURL", @"proxyAutoConfigurationJavaScript", @"HTTPEnabled", @"HTTPServer",
                                    @"HTTPSEnabled", @"HTTPSServer", @"excludeSimpleHostnames", @"exceptionList", @"matchDomains" ],
            @"NEAppRule" : @[ @"matchSigningIdentifier", @"matchDesignatedRequirement", @"matchPath", @"matchDomains", @"matchTools" ],
        };
    return all;
}

static NSString *text(id value, int depth)
{
    if (!value)
        return @"nil";
    if ([value isKindOfClass:NSString.class])
        return [NSString stringWithFormat:@"'%@'", value];
    if ([value isKindOfClass:NSURL.class])
        return [NSString stringWithFormat:@"<%@>", [value absoluteString]];
    if ([value isKindOfClass:NSData.class])
        return [NSString stringWithFormat:@"%lu bytes", [value length]];
    if ([value isKindOfClass:NSUUID.class])
        return @"a UUID";
    if ([value isKindOfClass:NSArray.class] || [value isKindOfClass:NSSet.class]) {
        NSMutableArray *all = [NSMutableArray array];
        for (id one in value)
            [all addObject:text(one, depth)];
        return [NSString stringWithFormat:@"[%@]", [all componentsJoinedByString:@", "]];
    }
    if ([value isKindOfClass:NSDictionary.class]) {
        NSMutableArray *all = [NSMutableArray array];
        for (id key in [[value allKeys] sortedArrayUsingSelector:@selector(compare:)])
            [all addObject:[NSString stringWithFormat:@"%@: %@", key, text([value objectForKey:key], depth)]];
        return [NSString stringWithFormat:@"{%@}", [all componentsJoinedByString:@", "]];
    }
    if ([NSStringFromClass([value class]) hasPrefix:@"NE"]) {
        NSMutableString *s = [NSMutableString stringWithFormat:@"%@(", NSStringFromClass([value class])];
        for (Class c = [value class]; c && c != NSObject.class; c = class_getSuperclass(c))
            for (NSString *name in properties()[NSStringFromClass(c)])
                [s appendFormat:@"\n%*s%@ %@", 6 + 2 * depth, "", name, text([value valueForKey:name], depth + 1)];
        [s appendString:@")"];
        return s;
    }
    return [value description];
}

static void show(const char *what, id value) { printf("  %s: %s\n", what, text(value, 0).UTF8String); }

static NSString *said(NSString *description)
{
    /* (an object that says nothing of its own is known by its address) */
    NSRegularExpression *address = [NSRegularExpression regularExpressionWithPattern:@"0x[0-9a-f]+" options:0 error:NULL];
    description = [address stringByReplacingMatchesInString:description options:0 range:NSMakeRange(0, description.length) withTemplate:@"0x"];
    NSRegularExpression *uuid = [NSRegularExpression regularExpressionWithPattern:@"[0-9A-F]{8}(-[0-9A-F]{4}){3}-[0-9A-F]{12}" options:0 error:NULL];
    return [uuid stringByReplacingMatchesInString:description options:0 range:NSMakeRange(0, description.length) withTemplate:@"a UUID"];
}

static void encoded(id value)
{
    Recorder *recorder = [Recorder new];
    recorder.lines = [NSMutableString string];
    [value encodeWithCoder:recorder];
    printf("%s", recorder.lines.UTF8String);
}

static void valid(id value)
{
    SEL check = sel_registerName("checkValidityAndCollectErrors:");
    if (![value respondsToSelector:check])
        return;
    NSMutableArray *errors = [NSMutableArray array];
    BOOL is = ((BOOL(*)(id, SEL, id))objc_msgSend)(value, check, errors);
    printf("  valid %d%s%s\n", is, errors.count ? ": " : "", [errors componentsJoinedByString:@" | "].UTF8String);
}

/* All there is to know of one. */
static void all(const char *title, id value)
{
    printf("== %s\n", title);
    if (!value) {
        printf("  none\n");
        return;
    }
    show("is", value);
    printf("  says: %s\n", said([value description]).UTF8String);
    valid(value);
    printf("  encodes:\n");
    encoded(value);
    id copy = [value copy];
    printf("  copy: another %d, class %s, equal %d, the same %d\n", copy != value, class_getName([copy class]), [copy isEqual:value], [text(copy, 0) isEqual:text(value, 0)]);
    NSError *error = nil;
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:value requiringSecureCoding:YES error:&error];
    if (!data)
        printf("  not archived: %s\n", error.domain.UTF8String);
    id back = data ? [NSKeyedUnarchiver unarchivedObjectOfClass:[value class] fromData:data error:&error] : nil;
    printf("  back: %s, equal %d, the same %d\n", back ? class_getName([back class]) : error.localizedDescription.UTF8String, [back isEqual:value], [text(back, 0) isEqual:text(value, 0)]);
    if (![text(back, 0) isEqual:text(value, 0)])
        show("back is", back);
}

static void tried(const char *title, id (^make)(void))
{
    @try {
        all(title, make());
    } @catch (NSException *e) {
        printf("== %s\n  raises %s\n", title, e.name.UTF8String);
    }
}

/* One that names itself as a class here and has other kinds of values under its keys. */
@interface Imposter : NSObject <NSSecureCoding>
@property NSDictionary *values;
@end
@implementation Imposter
+ (BOOL)supportsSecureCoding { return YES; }
- (instancetype)initWithCoder:(NSCoder *)coder { (void)coder; return [super init]; }
- (void)encodeWithCoder:(NSCoder *)coder
{
    for (NSString *key in [_values.allKeys sortedArrayUsingSelector:@selector(compare:)])
        [coder encodeObject:_values[key] forKey:key];
}
@end

static void imposter(Class class, NSDictionary *values, NSString *title)
{
    Imposter *it = [Imposter new];
    it.values = values;
    NSKeyedArchiver *archiver = [[NSKeyedArchiver alloc] initRequiringSecureCoding:YES];
    [archiver setClassName:NSStringFromClass(class) forClass:Imposter.class];
    [archiver encodeObject:it forKey:NSKeyedArchiveRootObjectKey];
    NSError *error = nil;
    id back = [NSKeyedUnarchiver unarchivedObjectOfClass:class fromData:archiver.encodedData error:&error];
    printf("== %s\n", title.UTF8String);
    if (back)
        show("is", back);
    else
        printf("  refused: %s %ld\n", error.domain.UTF8String, (long)error.code);
}

static void fill(NEVPNProtocol *p)
{
    p.serverAddress = @"vpn.example.test";
    p.username = @"user";
    p.disconnectOnSleep = YES;
    p.includeAllNetworks = p.excludeLocalNetworks = p.excludeAPNs = p.excludeCellularServices = p.excludeDeviceCommunication = p.enforceRoutes = YES;
    p.passwordReference = [@"reference" dataUsingEncoding:NSUTF8StringEncoding];
}

static NEProxySettings *proxies(void)
{
    NEProxySettings *p = [NEProxySettings new];
    NEProxyServer *one = [[NEProxyServer alloc] initWithAddress:@"proxy.example.test" port:3128];
    p.HTTPEnabled = p.HTTPSEnabled = p.autoProxyConfigurationEnabled = p.excludeSimpleHostnames = YES;
    p.HTTPServer = one;
    p.HTTPSServer = [[NEProxyServer alloc] initWithAddress:@"192.0.2.9" port:8080];
    p.proxyAutoConfigurationURL = [NSURL URLWithString:@"http://example.test/proxy.pac"];
    p.exceptionList = @[ @"*.local", @"example.org" ];
    p.matchDomains = @[ @"example.com" ];
    return p;
}

static void protocols(void)
{
    all("a protocol, new", [NEVPNProtocol new]);
    NEVPNProtocol *p = [NEVPNProtocol new];
    fill(p);
    NEProxySettings *given = proxies();
    p.proxySettings = given;
    all("a protocol, filled", p);
    p.identityData = [@"identity" dataUsingEncoding:NSUTF8StringEncoding];
    p.identityDataPassword = @"password";
    p.identityReference = [@"reference to one" dataUsingEncoding:NSUTF8StringEncoding];
    all("a protocol, with an identity", p);
    NSMutableString *address = [@"one" mutableCopy];
    p.serverAddress = address;
    [address appendString:@" more"];
    printf("  keeps its own: %s, proxies its own: %d\n", p.serverAddress.UTF8String, p.proxySettings != given);

    all("IPSec, new", [NEVPNProtocolIPSec new]);
    for (NEVPNIKEAuthenticationMethod method = 0; method <= 3; method++) {
        NEVPNProtocolIPSec *s = [NEVPNProtocolIPSec new];
        fill(s);
        s.authenticationMethod = method;
        s.useExtendedAuthentication = method != 0;
        s.sharedSecretReference = method == 2 ? [@"secret" dataUsingEncoding:NSUTF8StringEncoding] : nil;
        s.localIdentifier = @"group";
        s.remoteIdentifier = @"gateway";
        all([NSString stringWithFormat:@"IPSec, method %ld", (long)method].UTF8String, s);
    }

    all("IKEv2, new", [NEVPNProtocolIKEv2 new]);
    NEVPNProtocolIKEv2 *k = [NEVPNProtocolIKEv2 new];
    fill(k);
    k.authenticationMethod = NEVPNIKEAuthenticationMethodSharedSecret;
    k.sharedSecretReference = [@"secret" dataUsingEncoding:NSUTF8StringEncoding];
    k.remoteIdentifier = @"gateway";
    k.localIdentifier = @"me";
    k.deadPeerDetectionRate = NEVPNIKEv2DeadPeerDetectionRateHigh;
    k.serverCertificateIssuerCommonName = @"issuer";
    k.serverCertificateCommonName = @"common";
    k.certificateType = NEVPNIKEv2CertificateTypeEd25519;
    k.useConfigurationAttributeInternalIPSubnet = k.disableMOBIKE = k.disableRedirect = k.enablePFS = k.enableRevocationCheck = k.strictRevocationCheck = YES;
    k.allowPostQuantumKeyExchangeFallback = YES;
    k.minimumTLSVersion = NEVPNIKEv2TLSVersion1_1;
    k.maximumTLSVersion = NEVPNIKEv2TLSVersion1_2;
    k.mtu = 1400;
    k.ppkConfiguration = [[NEVPNIKEv2PPKConfiguration alloc] initWithIdentifier:@"ppk" keychainReference:[@"key" dataUsingEncoding:NSUTF8StringEncoding]];
    k.ppkConfiguration.isMandatory = NO;
    k.IKESecurityAssociationParameters.encryptionAlgorithm = NEVPNIKEv2EncryptionAlgorithmChaCha20Poly1305;
    k.IKESecurityAssociationParameters.diffieHellmanGroup = NEVPNIKEv2DiffieHellmanGroup31;
    k.IKESecurityAssociationParameters.postQuantumKeyExchangeMethods = @[ @36, @37 ];
    k.childSecurityAssociationParameters.lifetimeMinutes = 20;
    all("IKEv2, filled", k);
    k.minimumTLSVersion = NEVPNIKEv2TLSVersion1_2;
    k.maximumTLSVersion = NEVPNIKEv2TLSVersion1_0;
    all("IKEv2, TLS versions the wrong way around", k);
    k.minimumTLSVersion = k.maximumTLSVersion = 0;
    for (NSNumber *mtu in @[ @0, @1, @1279, @1280, @1400, @1401, @65535 ]) {
        k.mtu = mtu.unsignedIntegerValue;
        printf("== IKEv2, MTU %s\n", mtu.stringValue.UTF8String);
        valid(k);
    }

    k = [NEVPNProtocolIKEv2 new];
    fill(k);
    k.authenticationMethod = NEVPNIKEAuthenticationMethodSharedSecret;
    for (int ike = 0; ike <= 8; ike++)
        for (int child = 0; child <= 8; child++) {
            k.IKESecurityAssociationParameters.encryptionAlgorithm = ike;
            k.childSecurityAssociationParameters.encryptionAlgorithm = child;
            printf("== IKEv2, encryption %d for keys and %d for data\n", ike, child);
            valid(k);
        }

    all("security association, new", [NEVPNIKEv2SecurityAssociationParameters new]);
    for (int kind = 0; kind < 3; kind++)
        for (int n = -1; n <= 40; n++) {
            NEVPNIKEv2SecurityAssociationParameters *s = [NEVPNIKEv2SecurityAssociationParameters new];
            if (kind == 0) s.encryptionAlgorithm = n;
            if (kind == 1) s.integrityAlgorithm = n;
            if (kind == 2) s.diffieHellmanGroup = n;
            printf("== security association, %s %d\n", kind == 0 ? "encryption" : kind == 1 ? "integrity" : "group", n);
            valid(s);
        }
    for (NSNumber *minutes in @[ @-1, @0, @9, @10, @1440, @1441 ]) {
        NEVPNIKEv2SecurityAssociationParameters *s = [NEVPNIKEv2SecurityAssociationParameters new];
        s.lifetimeMinutes = minutes.intValue;
        printf("== security association, %s minutes\n", minutes.stringValue.UTF8String);
        valid(s);
    }
    for (NSArray *methods in @[ @[], @[ @0 ], @[ @36 ], @[ @37, @37 ], @[ @5 ], @[ @"36" ], @[ @36, @36, @36, @36, @36, @36, @36, @36 ] ]) {
        NEVPNIKEv2SecurityAssociationParameters *s = [NEVPNIKEv2SecurityAssociationParameters new];
        s.postQuantumKeyExchangeMethods = methods;
        printf("== security association, methods %s\n", text(methods, 0).UTF8String);
        valid(s);
    }
    NSData *reference = [@"key" dataUsingEncoding:NSUTF8StringEncoding];
    tried("a PPK", ^{ return [[NEVPNIKEv2PPKConfiguration alloc] initWithIdentifier:@"ppk" keychainReference:reference]; });
    tried("a PPK, empty", ^{ return [[NEVPNIKEv2PPKConfiguration alloc] initWithIdentifier:@"" keychainReference:[NSData data]]; });

    all("a tunnel provider's, new", [NETunnelProviderProtocol new]);
    NETunnelProviderProtocol *t = [NETunnelProviderProtocol new];
    fill(t);
    t.providerBundleIdentifier = @"org.example.app.tunnel";
    t.providerConfiguration = @{ @"number" : @1, @"list" : @[ @"a", @"b" ], @"data" : reference, @"more" : @{ @"k" : @YES } };
    all("a tunnel provider's, filled", t);
    t.providerConfiguration = @{ @"date" : [NSDate dateWithTimeIntervalSince1970:0] };
    all("a tunnel provider's, with a date", t);
    t.providerConfiguration = @{ @"url" : [NSURL URLWithString:@"http://example.test"] };
    all("a tunnel provider's, with what isn't a property list", t);
}

static void rules(void)
{
    for (Class c in @[ NEOnDemandRule.class, NEOnDemandRuleConnect.class, NEOnDemandRuleDisconnect.class, NEOnDemandRuleIgnore.class, NEOnDemandRuleEvaluateConnection.class ])
        all([NSStringFromClass(c) stringByAppendingString:@", new"].UTF8String, [c new]);
    NEOnDemandRuleConnect *r = [NEOnDemandRuleConnect new], *same = [NEOnDemandRuleConnect new];
    r.DNSSearchDomainMatch = @[ @"example.test" ];
    r.DNSServerAddressMatch = @[ @"192.0.2.1", @"2001:db8::1", @"10.*" ];
    r.SSIDMatch = @[ @"network", @"another" ];
    r.probeURL = [NSURL URLWithString:@"https://example.test/probe"];
    for (NSInteger type = 0; type <= 4; type++) {
        r.interfaceTypeMatch = type;
        all([NSString stringWithFormat:@"a rule, interface %ld", (long)type].UTF8String, r);
    }
    printf("  equal to itself %d, another %d; new, to another kind %d, to a string %d\n", [r isEqual:r], [r isEqual:same], [same isEqual:[NEOnDemandRuleDisconnect new]], [same isEqual:@"rule"]);
    for (int which = 0; which < 5; which++) {
        NEOnDemandRuleConnect *other = [r copy];
        if (which == 0) other.DNSSearchDomainMatch = nil;
        if (which == 1) other.DNSServerAddressMatch = nil;
        if (which == 2) other.SSIDMatch = @[ @"else" ];
        if (which == 3) other.probeURL = nil;
        if (which == 4) other.interfaceTypeMatch = 1;
        printf("  equal without %d: %d %d\n", which, [r isEqual:other], [other isEqual:r]);
        printf("  hash the same: %d\n", r.hash == ((NSObject *)[r copy]).hash);
    }
    for (NSString *address in @[ @"", @"nothing", @"192.0.2.1", @"192.0.2.*", @"*", @"300.1.1.1", @"2001:db8::1" ]) {
        r.DNSServerAddressMatch = @[ address ];
        printf("== a rule, DNS server '%s'\n", address.UTF8String);
        valid(r);
    }
    for (NSString *url in @[ @"ftp://example.test", @"nothing", @"http://example.test/a" ]) {
        r.probeURL = [NSURL URLWithString:url];
        printf("== a rule, probe '%s'\n", url.UTF8String);
        valid(r);
    }

    NEEvaluateConnectionRule *e = [[NEEvaluateConnectionRule alloc] initWithMatchDomains:@[ @"example.test", @"*.example.org" ] andAction:NEEvaluateConnectionRuleActionConnectIfNeeded];
    all("a connection rule", e);
    e.useDNSServers = @[ @"192.0.2.1", @"2001:db8::1" ];
    e.probeURL = [NSURL URLWithString:@"https://example.test/probe"];
    all("a connection rule, filled", e);
    e.useDNSServers = @[ @"nothing" ];
    all("a connection rule, no address", e);
    printf("  equal to itself %d\n", [e isEqual:e]);
    for (NSInteger action = -1; action <= 3; action++)
        tried([NSString stringWithFormat:@"a connection rule, action %ld", (long)action].UTF8String, ^{ return [[NEEvaluateConnectionRule alloc] initWithMatchDomains:@[] andAction:action]; });
    NEOnDemandRuleEvaluateConnection *v = [NEOnDemandRuleEvaluateConnection new];
    v.connectionRules = @[ [[NEEvaluateConnectionRule alloc] initWithMatchDomains:@[ @"example.test" ] andAction:NEEvaluateConnectionRuleActionNeverConnect] ];
    all("a rule of rules", v);
    printf("  its own rules in a copy: %d\n", ((NEOnDemandRuleEvaluateConnection *)[v copy]).connectionRules.firstObject != v.connectionRules.firstObject);
}

static void network(void)
{
    for (NSString *address in @[ @"192.0.2.1", @"2001:db8::1", @"", @"host.example.test" ]) {
        all([NSString stringWithFormat:@"a tunnel to '%@'", address].UTF8String, [[NETunnelNetworkSettings alloc] initWithTunnelRemoteAddress:address]);
        all([NSString stringWithFormat:@"a packet tunnel to '%@'", address].UTF8String, [[NEPacketTunnelNetworkSettings alloc] initWithTunnelRemoteAddress:address]);
    }
    NEPacketTunnelNetworkSettings *t = [[NEPacketTunnelNetworkSettings alloc] initWithTunnelRemoteAddress:@"192.0.2.1"];
    NEIPv4Settings *four = [[NEIPv4Settings alloc] initWithAddresses:@[ @"10.0.0.2", @"10.1.0.2" ] subnetMasks:@[ @"255.255.255.0", @"255.255.0.0" ]];
    NEIPv4Route *route = [[NEIPv4Route alloc] initWithDestinationAddress:@"10.8.0.0" subnetMask:@"255.255.0.0"];
    route.gatewayAddress = @"10.0.0.1";
    four.includedRoutes = @[ NEIPv4Route.defaultRoute, route ];
    four.excludedRoutes = @[ [[NEIPv4Route alloc] initWithDestinationAddress:@"192.168.0.0" subnetMask:@"255.255.0.0"] ];
    four.router = @"10.0.0.1";
    NEIPv6Settings *six = [[NEIPv6Settings alloc] initWithAddresses:@[ @"fd00::2" ] networkPrefixLengths:@[ @64 ]];
    NEIPv6Route *route6 = [[NEIPv6Route alloc] initWithDestinationAddress:@"2001:db8::" networkPrefixLength:@32];
    route6.gatewayAddress = @"fd00::1";
    six.includedRoutes = @[ NEIPv6Route.defaultRoute, route6 ];
    six.excludedRoutes = @[ [[NEIPv6Route alloc] initWithDestinationAddress:@"fe80::" networkPrefixLength:@10] ];
    t.IPv4Settings = four;
    t.IPv6Settings = six;
    t.MTU = @1280;
    NEDNSSettings *dns = [[NEDNSSettings alloc] initWithServers:@[ @"10.0.0.1", @"fd00::1" ]];
    dns.searchDomains = @[ @"example.test" ];
    dns.matchDomains = @[ @"" ];
    dns.domainName = @"example.test";
    dns.matchDomainsNoSearch = dns.allowFailover = YES;
    t.DNSSettings = dns;
    t.proxySettings = proxies();
    all("a packet tunnel, filled", t);
    t.MTU = nil;
    t.tunnelOverheadBytes = @80;
    all("a packet tunnel, with its overhead", t);
    t.MTU = @1280;
    all("a packet tunnel, with both", t);
    NEPacketTunnelNetworkSettings *copy = [t copy];
    printf("  a copy's own: IPv4 %d, route %d, DNS %d, proxies %d\n", copy.IPv4Settings != t.IPv4Settings, copy.IPv4Settings.includedRoutes[1] != t.IPv4Settings.includedRoutes[1],
           copy.DNSSettings != t.DNSSettings, copy.proxySettings != t.proxySettings);
    printf("  what is set is a copy: IPv4 %d, route %d, DNS %d\n", t.IPv4Settings != four, four.includedRoutes[1] != route, t.DNSSettings != dns);

    all("the default IPv4 route", NEIPv4Route.defaultRoute);
    all("the default IPv6 route", NEIPv6Route.defaultRoute);
    all("IPv4, new", [NEIPv4Settings new]);
    all("IPv6, new", [NEIPv6Settings new]);
    NSArray *fours = @[ @[ @[], @[] ], @[ @[ @"10.0.0.1" ], @[] ], @[ @[ @"10.0.0.1" ], @[ @"255.0.255.0" ] ], @[ @[ @"nothing" ], @[ @"255.0.0.0" ] ],
                        @[ @[ @"10.0.0.1" ], @[ @"8" ] ], @[ @[ @"fd00::1" ], @[ @"255.0.0.0" ] ], @[ @[ @"10.0.0.1" ], @[ @"0.0.0.0" ] ] ];
    for (NSArray *one in fours)
        tried([NSString stringWithFormat:@"IPv4, %@", text(one, 0)].UTF8String, ^{ return [[NEIPv4Settings alloc] initWithAddresses:one[0] subnetMasks:one[1]]; });
    NSArray *sixes = @[ @[ @[], @[] ], @[ @[ @"fd00::1" ], @[] ], @[ @[ @"fd00::1" ], @[ @129 ] ], @[ @[ @"fd00::1" ], @[ @-1 ] ], @[ @[ @"10.0.0.1" ], @[ @64 ] ], @[ @[ @"fd00::1" ], @[ @0 ] ] ];
    for (NSArray *one in sixes)
        tried([NSString stringWithFormat:@"IPv6, %@", text(one, 0)].UTF8String, ^{ return [[NEIPv6Settings alloc] initWithAddresses:one[0] networkPrefixLengths:one[1]]; });
    for (NSArray *one in @[ @[ @"10.0.0.0", @"255.0.0.0" ], @[ @"nothing", @"255.0.0.0" ], @[ @"10.0.0.0", @"nothing" ], @[ @"10.1.2.3", @"255.0.0.0" ], @[ @"0.0.0.0", @"0.0.0.0" ], @[ @"", @"" ] ])
        tried([NSString stringWithFormat:@"an IPv4 route, %@", text(one, 0)].UTF8String, ^{ return [[NEIPv4Route alloc] initWithDestinationAddress:one[0] subnetMask:one[1]]; });
    for (NSArray *one in @[ @[ @"fd00::", @8 ], @[ @"nothing", @8 ], @[ @"fd00::", @129 ], @[ @"::", @0 ], @[ @"10.0.0.0", @8 ] ])
        tried([NSString stringWithFormat:@"an IPv6 route, %@", text(one, 0)].UTF8String, ^{ return [[NEIPv6Route alloc] initWithDestinationAddress:one[0] networkPrefixLength:one[1]]; });
    route.gatewayAddress = @"nothing";
    all("an IPv4 route, by nothing", route);
    route6.gatewayAddress = @"nothing";
    all("an IPv6 route, by nothing", route6);
    four.router = @"nothing";
    all("IPv4, by nothing", four);

    for (Class c in @[ NEDNSSettings.class, NEDNSOverTLSSettings.class, NEDNSOverHTTPSSettings.class ])
        for (NSArray *servers in @[ @[ @"192.0.2.1" ], @[], @[ @"nothing" ] ])
            all([NSString stringWithFormat:@"%@, %@", c, text(servers, 0)].UTF8String, [[c alloc] initWithServers:servers]);
    NEDNSOverTLSSettings *tls = [[NEDNSOverTLSSettings alloc] initWithServers:@[ @"192.0.2.1" ]], *tls2;
    tls.serverName = @"dns.example.test";
    tls2 = [tls copy];
    tls.identityReference = [@"identity" dataUsingEncoding:NSUTF8StringEncoding];
    all("DNS over TLS, filled", tls);
    printf("  equal to one without an identity: %d\n", [tls isEqual:tls2]);
    for (NSString *url in @[ @"https://dns.example.test/dns-query", @"http://dns.example.test/dns-query", @"nothing" ]) {
        NEDNSOverHTTPSSettings *https = [[NEDNSOverHTTPSSettings alloc] initWithServers:@[ @"192.0.2.1" ]];
        https.serverURL = [NSURL URLWithString:url];
        https.identityReference = [@"identity" dataUsingEncoding:NSUTF8StringEncoding];
        all([@"DNS over HTTPS, " stringByAppendingString:url].UTF8String, https);
    }

    all("proxies, new", [NEProxySettings new]);
    all("proxies, filled", proxies());
    NEProxySettings *p = [NEProxySettings new];
    p.HTTPEnabled = p.HTTPSEnabled = p.autoProxyConfigurationEnabled = YES;
    all("proxies, on and none given", p);
    p.HTTPServer = [[NEProxyServer alloc] initWithAddress:@"" port:0];
    all("proxies, an empty server", p);
    p = [NEProxySettings new];
    p.autoProxyConfigurationEnabled = YES;
    p.proxyAutoConfigurationJavaScript = @"function FindProxyForURL(u, h) { return \"DIRECT\" }";
    all("proxies, a script", p);
    for (NSArray *one in @[ @[ @"proxy.example.test", @3128 ], @[ @"", @1 ], @[ @"a", @0 ], @[ @"a", @65536 ], @[ @"a", @-1 ] ])
        tried([NSString stringWithFormat:@"a proxy, %@", text(one, 0)].UTF8String, ^{ return [[NEProxyServer alloc] initWithAddress:one[0] port:[one[1] integerValue]]; });
    NEProxyServer *s = [[NEProxyServer alloc] initWithAddress:@"proxy.example.test" port:3128];
    s.authenticationRequired = YES;
    printf("== a proxy, a password wanted\n");
    valid(s);
    s.username = @"user";
    s.password = @"password";
    all("a proxy, with a password", s);
    p = proxies();
    p.HTTPServer = s;
    NEPacketTunnelNetworkSettings *with = [[NEPacketTunnelNetworkSettings alloc] initWithTunnelRemoteAddress:@"192.0.2.1"];
    with.proxySettings = p;
    all("a tunnel, with a proxy's password", with);
    printf("  equal to its copy %d\n", [s isEqual:[s copy]]);

    NEAppRule *a = [[NEAppRule alloc] initWithSigningIdentifier:@"org.example.app" designatedRequirement:@"identifier \"org.example.app\""];
    all("an app's rule", a);
    a.matchPath = @"/Applications/Example.app";
    a.matchDomains = @[ @"example.test" ];
    a.matchTools = @[ [[NEAppRule alloc] initWithSigningIdentifier:@"org.example.tool" designatedRequirement:@"identifier \"org.example.tool\""] ];
    all("an app's rule, filled", a);
    NEAppRule *deep = [a copy];
    deep.matchDomains = nil;
    deep.matchTools = @[ [a copy] ];
    all("an app's rule, tools with tools", deep);
    printf("  its own tools in a copy: %d\n", ((NEAppRule *)[a copy]).matchTools.firstObject != a.matchTools.firstObject);
    for (NSString *identifier in @[ @"com.apple.Safari", @"com.apple.mail", @"com.apple.iCal", @"com.apple.AddressBook", @"com.apple.Notes", @"com.apple.reminders", @"com.apple.swcd",
                                    @"com.apple.calaccessd", @"com.apple.datausage.dataaccess.activesync", @"com.apple.Terminal", @"com.apple.finder" ])
        for (int domains = 0; domains < 2; domains++) {
            NEAppRule *one = [[NEAppRule alloc] initWithSigningIdentifier:identifier designatedRequirement:@"anchor apple"];
            one.matchDomains = domains ? @[ @"example.test" ] : nil;
            printf("== an app's rule, %s, domains %d\n", identifier.UTF8String, domains);
            valid(one);
        }
    all("an app's rule, empty", [[NEAppRule alloc] initWithSigningIdentifier:@"" designatedRequirement:@""]);
}

static void imposters(void)
{
    NSURL *url = [NSURL URLWithString:@"http://example.test"];
    for (NSString *name in [properties().allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        Class c = NSClassFromString(name);
        imposter(c, @{}, [name stringByAppendingString:@", with nothing in it"]);
        /* (each of the keys it knows, with a URL where that is no use) */
        id made = [c alloc];
        if ([made isKindOfClass:NEDNSSettings.class]) made = [made initWithServers:@[ @"192.0.2.1" ]];
        else if ([made isKindOfClass:NETunnelNetworkSettings.class]) made = [made initWithTunnelRemoteAddress:@"192.0.2.1"];
        else if (c == NEIPv4Route.class) made = [made initWithDestinationAddress:@"10.0.0.0" subnetMask:@"255.0.0.0"];
        else if (c == NEIPv6Route.class) made = [made initWithDestinationAddress:@"fd00::" networkPrefixLength:@8];
        else if (c == NEIPv4Settings.class) made = [made initWithAddresses:@[ @"10.0.0.1" ] subnetMasks:@[ @"255.0.0.0" ]];
        else if (c == NEIPv6Settings.class) made = [made initWithAddresses:@[ @"fd00::1" ] networkPrefixLengths:@[ @8 ]];
        else if (c == NEProxyServer.class) made = [made initWithAddress:@"a" port:1];
        else if (c == NEEvaluateConnectionRule.class) made = [made initWithMatchDomains:@[ @"a" ] andAction:1];
        else if (c == NEAppRule.class) made = [made initWithSigningIdentifier:@"a" designatedRequirement:@"b"];
        else if (c == NEVPNIKEv2PPKConfiguration.class) made = [made initWithIdentifier:@"a" keychainReference:[NSData data]];
        else made = [made init];
        Recorder *recorder = [Recorder new];
        recorder.lines = [NSMutableString string];
        [made encodeWithCoder:recorder];
        NSMutableDictionary *wrong = [NSMutableDictionary dictionary];
        for (NSString *line in [recorder.lines componentsSeparatedByString:@"\n"]) {
            NSString *own = [line stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet];
            if (line.length - own.length != 4 || ![own hasPrefix:@"object "])
                continue;
            NSString *key = [own componentsSeparatedByString:@" "][1];
            wrong[key] = url;
        }
        imposter(c, wrong, [name stringByAppendingString:@", with URLs in it"]);
    }
}

/* In this process only: nothing is loaded, saved or started. */
static void manager(const char *title, NEVPNManager *m)
{
    printf("== %s\n", title);
    NEVPNStatus status = m.connection.status;
    printf("  %s, connection %s, its manager %d, status %ld, since %s\n", class_getName(m.class), class_getName(m.connection.class), m.connection.manager == m, (long)status,
           text(m.connection.connectedDate, 0).UTF8String);
    printf("  enabled %d, on demand %d, called %s\n", m.isEnabled, m.isOnDemandEnabled, text(m.localizedDescription, 0).UTF8String);
    show("protocol", m.protocolConfiguration);
    show("rules", m.onDemandRules);
    NETunnelProviderProtocol *p = [NETunnelProviderProtocol new];
    fill(p);
    p.providerBundleIdentifier = @"org.example.app.tunnel";
    m.protocolConfiguration = p;
    m.onDemandRules = @[ [NEOnDemandRuleConnect new] ];
    m.enabled = m.onDemandEnabled = YES;
    m.localizedDescription = @"Example";
    printf("  the protocol given %d, the same twice %d, the status still %ld\n", m.protocolConfiguration == p, m.protocolConfiguration == m.protocolConfiguration, (long)m.connection.status);
    p.serverAddress = @"else";
    printf("  its server %s\n", m.protocolConfiguration.serverAddress.UTF8String);
    m.protocolConfiguration.serverAddress = @"changed.example.test";
    printf("  changed in place: %s\n", m.protocolConfiguration.serverAddress.UTF8String);
    printf("  enabled %d, on demand %d, called %s, rules %lu\n", m.isEnabled, m.isOnDemandEnabled, text(m.localizedDescription, 0).UTF8String, m.onDemandRules.count);
    printf("  says: %s\n", said(m.description).UTF8String);
    m.enabled = m.onDemandEnabled = NO;
    m.protocolConfiguration = nil;
    m.localizedDescription = nil;
    m.onDemandRules = nil;
    printf("  says: %s\n", said(m.description).UTF8String);
}

static void managers(void)
{
    /* (what a manager says goes into logs: what each kind of settings leaves out there) */
    NEVPNManager *shared = NEVPNManager.sharedManager;
    NEVPNProtocolIKEv2 *k = [NEVPNProtocolIKEv2 new];
    NEOnDemandRuleEvaluateConnection *rule = [NEOnDemandRuleEvaluateConnection new];
    NEEvaluateConnectionRule *one = [[NEEvaluateConnectionRule alloc] initWithMatchDomains:@[ @"example.test" ] andAction:NEEvaluateConnectionRuleActionConnectIfNeeded];
    one.useDNSServers = @[ @"192.0.2.1" ];
    one.probeURL = rule.probeURL = [NSURL URLWithString:@"https://example.test/probe"];
    rule.connectionRules = @[ one ];
    rule.DNSSearchDomainMatch = rule.SSIDMatch = @[ @"example.test" ];
    rule.DNSServerAddressMatch = @[ @"192.0.2.1" ];
    shared.onDemandRules = @[ rule ];
    for (int filled = 0; filled < 2; filled++) {
        shared.protocolConfiguration = k;
        printf("== a manager with IKEv2 says, filled %d\n%s\n", filled, said(shared.description).UTF8String);
        fill(k);
        k.proxySettings = proxies();
        k.proxySettings.HTTPServer.username = @"user";
        k.proxySettings.HTTPServer.password = @"password";
        k.authenticationMethod = NEVPNIKEAuthenticationMethodSharedSecret;
        k.sharedSecretReference = k.identityReference = k.identityData = [@"secret" dataUsingEncoding:NSUTF8StringEncoding];
        k.identityDataPassword = @"password";
        k.remoteIdentifier = k.localIdentifier = k.serverCertificateIssuerCommonName = k.serverCertificateCommonName = @"gateway";
        k.ppkConfiguration = [[NEVPNIKEv2PPKConfiguration alloc] initWithIdentifier:@"ppk" keychainReference:[NSData data]];
        k.certificateType = NEVPNIKEv2CertificateTypeRSA;
    }
    for (Class c in @[ NEVPNProtocolIPSec.class, NETunnelProviderProtocol.class ]) {
        NEVPNProtocol *q = [c new];
        if ([q isKindOfClass:NETunnelProviderProtocol.class]) ((NETunnelProviderProtocol *)q).providerConfiguration = @{ @"key" : @"value", @"number" : @1 };
        shared.protocolConfiguration = q;
        printf("== a manager with %s says\n%s\n", class_getName(c), said(shared.description).UTF8String);
    }
    for (NEVPNIKEv2CertificateType type = 0; type <= 7; type++) {
        k = [NEVPNProtocolIKEv2 new];
        k.certificateType = type;
        k.deadPeerDetectionRate = (NEVPNIKEv2DeadPeerDetectionRate)type;
        k.minimumTLSVersion = k.maximumTLSVersion = (NEVPNIKEv2TLSVersion)type;
        k.IKESecurityAssociationParameters.encryptionAlgorithm = type + 1;
        k.IKESecurityAssociationParameters.integrityAlgorithm = (NEVPNIKEv2IntegrityAlgorithm)type;
        printf("== IKEv2's names, %ld\n%s\n", (long)type, said(k.description).UTF8String);
        valid(k);
    }
    shared.protocolConfiguration = nil;
    shared.onDemandRules = nil;
    shared.enabled = YES;
    manager("a manager, shared", NEVPNManager.sharedManager);
    printf("  one %d\n", NEVPNManager.sharedManager == NEVPNManager.sharedManager);
    manager("a tunnel provider's manager", [NETunnelProviderManager new]);
    manager("a tunnel provider's manager, per app", [NETunnelProviderManager forPerAppVPN]);
    for (int app = 0; app < 2; app++) {
        NETunnelProviderManager *m = app ? [NETunnelProviderManager forPerAppVPN] : [NETunnelProviderManager new];
        printf("== a manager's apps and domains, per app %d\n", app);
        for (int i = 0; i < 2; i++) {
            printf("  routing method %ld\n", (long)m.routingMethod);
            show("copied rules", [m copyAppRules]);
            for (NSString *key in @[ @"appRules", @"safariDomains", @"mailDomains", @"calendarDomains", @"contactsDomains", @"excludedDomains", @"associatedDomains" ]) {
                show(key.UTF8String, [m valueForKey:key]);
                [m setValue:[key isEqual:@"appRules"] ? @[ [[NEAppRule alloc] initWithSigningIdentifier:@"org.example.app" designatedRequirement:@"r"] ] : @[ key ] forKey:key];
            }
        }
        printf("  says: %s\n", said(m.description).UTF8String);
    }
}

int main(void)
{
    @autoreleasepool {
        Dl_info where;
        dladdr((__bridge const void *)NEVPNProtocol.class, &where);
        printf("%s\n", where.dli_fname);
        for (NSString *name in [properties().allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            Class c = NSClassFromString(name);
            printf("%s: %s, coding %d, secure %d, copying %d\n", name.UTF8String, class_getName(class_getSuperclass(c)), [c conformsToProtocol:@protocol(NSCoding)],
                   [c respondsToSelector:@selector(supportsSecureCoding)] && [c supportsSecureCoding], [c conformsToProtocol:@protocol(NSCopying)]);
        }
        for (NSString *constant in @[ NEVPNErrorDomain, NEVPNConfigurationChangeNotification, NEVPNStatusDidChangeNotification, NEVPNConnectionStartOptionUsername,
                                      NEVPNConnectionStartOptionPassword, NEVPNConnectionErrorDomain, NETunnelProviderErrorDomain ])
            printf("%s\n", constant.UTF8String);
        protocols();
        rules();
        network();
        imposters();
        managers();
    }
    return 0;
}
