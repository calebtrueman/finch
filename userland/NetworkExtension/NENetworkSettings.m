// SPDX-License-Identifier: MIT OR Apache-2.0
// The settings a tunnel would give its network: addresses, routes, DNS and proxies, and the apps it
// is for. Only settings: no provider runs in Finch, so nothing applies them.
#import "NESettings_Finch.h"
#include <arpa/inet.h>

static int family_of(NSString *address)
{
    struct in6_addr any;
    if (![address isKindOfClass:NSString.class] || !address.length)
        return AF_UNSPEC;
    return inet_pton(AF_INET, address.UTF8String, &any) == 1 ? AF_INET : inet_pton(AF_INET6, address.UTF8String, &any) == 1 ? AF_INET6 : AF_UNSPEC;
}

@interface NETunnelNetworkSettings () <NEFinchSettings>
@end
@implementation NETunnelNetworkSettings
static const NEFinchCoded tunnel_coded[] = {
    {"tunnelRemoteAddress", "tunnelRemoteAddress", "NSString"},
    {"DNSSettings", "DNSSettings", "NEDNSSettings"},
    {"proxySettings", "proxySettings", "NEProxySettings"},
};
static const NEFinchSaidField tunnel_said[] = {
    {"tunnelRemoteAddress", "tunnelRemoteAddress", NULL, 0, NEFinchPrivate},
    {"DNSSettings", "DNSSettings", NULL, 0, NEFinchSaid},
    {"proxySettings", "proxySettings", NULL, 0, NEFinchSaid},
};
CODING_ROOT(tunnel_coded)
SAYING_ROOT(tunnel_said)
- (instancetype)initWithTunnelRemoteAddress:(NSString *)address
{
    if ((self = [super init]))
        _tunnelRemoteAddress = address;
    return self;
}
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = self.tunnelRemoteAddress && family_of(self.tunnelRemoteAddress) != AF_UNSPEC;
    if (!valid)
        [errors addObject:self.tunnelRemoteAddress ? @"Invalid NETunnelNetworkSettings tunnelRemoteAddress" : @"Missing NETunnelNetworkSettings tunnelRemoteAddress"];
    valid &= NEFinchValid(self.DNSSettings, errors);
    return NEFinchValid(self.proxySettings, errors) && valid;
}
@end

@implementation NEPacketTunnelNetworkSettings
static const NEFinchCoded packet_coded[] = {
    {"IPv4Settings", "IPv4Settings", "NEIPv4Settings"},
    {"IPv6Settings", "IPv6Settings", "NEIPv6Settings"},
    {"tunnelOverheadBytes", "TunnelOverheadBytes", "NSNumber"},
    {"MTU", "MTU", "NSNumber"},
};
static const NEFinchSaidField packet_said[] = {
    {"IPv4Settings", "IPv4Settings", NULL, 0, NEFinchSaid},
    {"IPv6Settings", "IPv6Settings", NULL, 0, NEFinchSaid},
    {"tunnelOverheadBytes", "tunnelOverheadBytes", NULL, 0, NEFinchSaid},
    {"MTU", "MTU", NULL, 0, NEFinchSaid},
};
CODING_SUB(packet_coded)
SAYING_SUB(packet_said)
- (NSString *)description
{
    NSMutableString *said = [NSMutableString stringWithString:@"{"];
    [self finchSayTo:said indent:1 forLog:NO];
    [said appendString:@"\n}"];
    return said;
}
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = [super checkValidityAndCollectErrors:errors];
    valid &= NEFinchValid(self.IPv4Settings, errors);
    return NEFinchValid(self.IPv6Settings, errors) && valid;
}
@end

@interface NEIPv4Settings () <NEFinchSettings>
@property long long configMethod;
@property BOOL overridePrimary;
@end
@implementation NEIPv4Settings
static const NEFinchCoded ipv4_coded[] = {
    {"configMethod", "ConfigMethod", "i"},
    {"addresses", "AddressArray", "NSArray NSString"},
    {"subnetMasks", "SubnetMaskArray", "NSArray NSString"},
    {"router", "Router", "NSString"},
    {"includedRoutes", "IncludeRoutes", "NSArray NEIPv4Route"},
    {"excludedRoutes", "ExcludeRoutes", "NSArray NEIPv4Route"},
    {"overridePrimary", "OverridePrimary", "b"},
};
static const char *const ipv4_methods[] = {NULL, NULL, NULL, "manual"};
static const NEFinchSaidField ipv4_said[] = {
    {"configMethod", "configMethod", ipv4_methods, COUNT(ipv4_methods), NEFinchSaid},
    {"addresses", "addresses", NULL, 0, NEFinchPrivate},
    {"subnetMasks", "subnetMasks", NULL, 0, NEFinchPrivate},
    {"router", "router", NULL, 0, NEFinchPrivate},
    {"includedRoutes", "includedRoutes", NULL, 0, NEFinchSaid},
    {"excludedRoutes", "excludedRoutes", NULL, 0, NEFinchSaid},
    {"overridePrimary", "overridePrimary", NULL, 0, NEFinchSaid},
};
CODING_ROOT(ipv4_coded)
SAYING_ROOT(ipv4_said)
- (instancetype)init { return [self initWithAddresses:@[] subnetMasks:@[]]; }
- (instancetype)initWithAddresses:(NSArray<NSString *> *)addresses subnetMasks:(NSArray<NSString *> *)masks
{
    if ((self = [super init])) {
        _configMethod = 3;
        _addresses = addresses;
        _subnetMasks = masks;
    }
    return self;
}
/* (macOS only logs what is wrong here) */
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors { return YES; }
@end

@interface NEIPv4Route () <NEFinchSettings>
@end
@implementation NEIPv4Route
static const NEFinchCoded route4_coded[] = {
    {"destinationAddress", "DestinationAddress", "NSString"},
    {"destinationSubnetMask", "DestinationSubnetMask", "NSString"},
    {"gatewayAddress", "RouteGatewayAddress", "NSString"},
};
static const NEFinchSaidField route4_said[] = {
    {"destinationAddress", "destinationAddress", NULL, 0, NEFinchPrivate},
    {"destinationSubnetMask", "destinationSubnetMask", NULL, 0, NEFinchPrivate},
    {"gatewayAddress", "gatewayAddress", NULL, 0, NEFinchPrivate},
};
CODING_ROOT(route4_coded)
SAYING_ROOT(route4_said)
- (instancetype)initWithDestinationAddress:(NSString *)address subnetMask:(NSString *)mask
{
    if ((self = [super init])) {
        _destinationAddress = address;
        _destinationSubnetMask = mask;
    }
    return self;
}
+ (NEIPv4Route *)defaultRoute { return [[self alloc] initWithDestinationAddress:@"0.0.0.0" subnetMask:@"0.0.0.0"]; }
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    NSUInteger before = errors.count;
    struct in_addr address;
    if (!self.destinationAddress)
        [errors addObject:@"Missing IPv4Route Destination address"];
    else if (inet_pton(AF_INET, self.destinationAddress.UTF8String, &address) != 1)
        [errors addObject:@"Invalid IPv4Route Destination address"];
    else if (address.s_addr == htonl(INADDR_LOOPBACK))
        [errors addObject:@"IPv4Route Destination address is loopback"];
    if (!self.destinationSubnetMask)
        [errors addObject:@"Missing IPv4Route Destination subnetmask"];
    if (self.gatewayAddress && family_of(self.gatewayAddress) != AF_INET)
        [errors addObject:@"Invalid IPv4Route Gateway address"];
    return errors.count == before;
}
@end

@interface NEIPv6Settings () <NEFinchSettings>
@property long long configMethod;
@property (copy) NSString *router;
@end
@implementation NEIPv6Settings
static const NEFinchCoded ipv6_coded[] = {
    {"configMethod", "ConfigMethod", "i"},
    {"addresses", "AddressArray", "NSArray NSString"},
    {"router", "Router", "NSString"},
    {"networkPrefixLengths", "PrefixLengthArray", "NSArray NSNumber"},
    {"includedRoutes", "IncludeRoutes", "NSArray NEIPv6Route"},
    {"excludedRoutes", "ExcludeRoutes", "NSArray NEIPv6Route"},
};
static const char *const ipv6_methods[] = {NULL, NULL, "manual"};
static const NEFinchSaidField ipv6_said[] = {
    {"configMethod", "configMethod", ipv6_methods, COUNT(ipv6_methods), NEFinchSaid},
    {"addresses", "addresses", NULL, 0, NEFinchPrivate},
    {"networkPrefixLengths", "networkPrefixLengths", NULL, 0, NEFinchSaid},
    {"router", "router", NULL, 0, NEFinchPrivate},
    {"includedRoutes", "includedRoutes", NULL, 0, NEFinchSaid},
    {"excludedRoutes", "excludedRoutes", NULL, 0, NEFinchSaid},
};
CODING_ROOT(ipv6_coded)
SAYING_ROOT(ipv6_said)
- (instancetype)init { return [self initWithAddresses:@[] networkPrefixLengths:@[]]; }
- (instancetype)initWithAddresses:(NSArray<NSString *> *)addresses networkPrefixLengths:(NSArray<NSNumber *> *)lengths
{
    if ((self = [super init])) {
        _configMethod = 2;
        _addresses = addresses;
        _networkPrefixLengths = lengths;
    }
    return self;
}
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors { return YES; }
@end

@interface NEIPv6Route () <NEFinchSettings>
@end
@implementation NEIPv6Route
static const NEFinchCoded route6_coded[] = {
    {"destinationAddress", "DestinationAddress", "NSString"},
    {"destinationNetworkPrefixLength", "DestinationPrefixLength", "NSNumber"},
    {"gatewayAddress", "RouteGatewayAddress", "NSString"},
};
static const NEFinchSaidField route6_said[] = {
    {"destinationAddress", "destinationAddress", NULL, 0, NEFinchPrivate},
    {"destinationNetworkPrefixLength", "destinationNetworkPrefixLength", NULL, 0, NEFinchSaid},
    {"gatewayAddress", "gatewayAddress", NULL, 0, NEFinchPrivate},
};
CODING_ROOT(route6_coded)
SAYING_ROOT(route6_said)
- (instancetype)initWithDestinationAddress:(NSString *)address networkPrefixLength:(NSNumber *)length
{
    if ((self = [super init])) {
        _destinationAddress = address;
        _destinationNetworkPrefixLength = length;
    }
    return self;
}
+ (NEIPv6Route *)defaultRoute { return [[self alloc] initWithDestinationAddress:@"::" networkPrefixLength:@0]; }
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = YES;
    if (family_of(self.destinationAddress) != AF_INET6) {
        [errors addObject:self.destinationAddress ? @"Invalid NEIPv6Route Destination address" : @"Missing NEIPv6Route Destination address"];
        valid = NO;
    }
    /* (macOS says so of a length that is too long, and calls the route valid) */
    if (!self.destinationNetworkPrefixLength || self.destinationNetworkPrefixLength.intValue < 0 || self.destinationNetworkPrefixLength.intValue > 128)
        [errors addObject:@"Missing NEIPv6Route Destination Network Prefix Length"];
    if (self.gatewayAddress && family_of(self.gatewayAddress) != AF_INET6) {
        [errors addObject:@"Invalid NEIPv6Route Gateway address"];
        valid = NO;
    }
    return valid;
}
@end

@interface NEDNSSettings () <NEFinchSettings>
@property (copy) NSUUID *proxyAgentUUID;
@end
@implementation NEDNSSettings
static const NEFinchCoded dns_coded[] = {
    {"servers", "Servers", "NSArray NSString"},
    {"searchDomains", "SearchDomains", "NSArray NSString"},
    {"domainName", "domainName", "NSString"},
    {"matchDomains", "matchDomains", "NSArray NSString"},
    {"matchDomainsNoSearch", "matchDomainsNoSearch", "b"},
    {"proxyAgentUUID", "ProxyAgentUUID", "NSUUID"},
    {"allowFailover", "AllowFailover", "b"},
};
static const char *const dns_protocols[] = {NULL, "cleartext", "TLS", "HTTPS"};
static const NEFinchSaidField dns_said[] = {
    {"dnsProtocol", "protocol", dns_protocols, COUNT(dns_protocols), NEFinchSaid},
    {"servers", "server", NULL, 0, NEFinchPrivate},
    {"domainName", "domainName", NULL, 0, NEFinchPrivate},
    {"searchDomains", "searchDomains", NULL, 0, NEFinchPrivate},
    {"matchDomains", "matchDomains", NULL, 0, NEFinchPrivate},
    {"matchDomainsNoSearch", "matchDomainsNoSearch", NULL, 0, NEFinchSaid},
    {"allowFailover", "allowFailover", NULL, 0, NEFinchSaid},
};
CODING_ROOT(dns_coded)
SAYING_ROOT(dns_said)
- (instancetype)initWithServers:(NSArray<NSString *> *)servers
{
    if ((self = [super init]))
        _servers = servers;
    return self;
}
- (NEDNSProtocol)dnsProtocol { return NEDNSProtocolCleartext; }
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = YES;
    if ([self isMemberOfClass:NEDNSSettings.class] && !self.servers && !self.searchDomains) {
        [errors addObject:@"Missing both DNS servers and DNS search domains"];
        valid = NO;
    }
    for (NSString *server in self.servers)
        if (family_of(server) == AF_UNSPEC) {
            [errors addObject:[server isKindOfClass:NSString.class] ? @"Invalid DNS server" : @"Non-string for DNS server"];
            valid = NO;
        }
    return NEFinchAllStrings(self.searchDomains, @"Non-string for DNS search domain", errors) && valid;
}
@end

@implementation NEDNSOverTLSSettings
static const NEFinchCoded dot_coded[] = {{"serverName", "ServerName", "NSString"}, {"identityReference", "IdentityReference", "NSData"}};
static const NEFinchSaidField dot_said[] = {
    {"serverName", "serverName", NULL, 0, NEFinchPrivate}, {"identityReference", "identityReference", NULL, 0, NEFinchSaid}};
CODING_SUB(dot_coded)
SAYING_SUB(dot_said)
- (NEDNSProtocol)dnsProtocol { return NEDNSProtocolTLS; }
@end

@implementation NEDNSOverHTTPSSettings
static const NEFinchCoded doh_coded[] = {{"serverURL", "ServerURL", "NSURL"}, {"identityReference", "IdentityReference", "NSData"}};
static const NEFinchSaidField doh_said[] = {
    {"serverURL", "serverURL", NULL, 0, NEFinchPrivate}, {"identityReference", "identityReference", NULL, 0, NEFinchSaid}};
CODING_SUB(doh_coded)
SAYING_SUB(doh_said)
- (NEDNSProtocol)dnsProtocol { return NEDNSProtocolHTTPS; }
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = [super checkValidityAndCollectErrors:errors];
    NSString *wrong = nil;
    if (!self.serverURL)
        wrong = @"Missing server URL";
    else if (![self.serverURL.scheme isEqualToString:@"https"])
        wrong = @"Server URL does not have HTTPS scheme";
    else {
        NSURLComponents *parts = [[NSURLComponents alloc] initWithURL:self.serverURL resolvingAgainstBaseURL:NO];
        if (!parts)
            wrong = @"Server URL is malformed and cannot be parsed";
        else if (!parts.host.length)
            wrong = @"Server URL must have a valid host";
    }
    if (wrong)
        [errors addObject:wrong];
    return valid && !wrong;
}
@end

@interface NEProxyServer () <NEFinchSettings>
@property long long type;
@end
@implementation NEProxyServer
static const NEFinchCoded server_coded[] = {
    {"type", "Type", "i"},
    {"address", "Address", "NSString"},
    {"port", "Port", "i"},
    {"authenticationRequired", "AuthenticationRequired", "b"},
    {"username", "Username", "NSString"},
    {"password", "Password", "NSString"},
};
static const char *const server_types[] = {NULL, "http", "https"};
static const NEFinchSaidField server_said[] = {
    {"type", "type", server_types, COUNT(server_types), NEFinchSaid},
    {"address", "address", NULL, 0, NEFinchPrivate},
    {"port", "port", NULL, 0, NEFinchSaid},
    {"authenticationRequired", "authenticationRequired", NULL, 0, NEFinchSaid},
    {"username", "username", NULL, 0, NEFinchPrivate},
    {"password", "password", NULL, 0, NEFinchPrivate},
};
CODING_ROOT(server_coded)
SAYING_ROOT(server_said)
- (instancetype)initWithAddress:(NSString *)address port:(NSInteger)port
{
    if ((self = [super init])) {
        _type = 1;
        _address = address;
        _port = port;
    }
    return self;
}
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    if (!self.address)
        [errors addObject:@"Missing proxy server address"];
    return self.address != nil;
}
@end

/* The kinds of proxy that the API has no more (FTP, SOCKS, RTSP, gopher) are kept from an archive. */
@interface NEProxySettings () <NEFinchSettings>
@property BOOL autoProxyDiscovery, FTPEnabled, SOCKSEnabled, RTSPEnabled, gopherEnabled, usePassiveFTP;
@property (copy) NEProxyServer *FTPServer, *SOCKSServer, *RTSPServer, *gopherServer;
@property (copy) NSArray<NSNumber *> *supplementalMatchOrders;
@end
@implementation NEProxySettings {
    NEProxyServer *_HTTPServer, *_HTTPSServer;
}
static const NEFinchCoded proxies_coded[] = {
    {"autoProxyDiscovery", "AutoProxyDiscovery", "b"},
    {"autoProxyConfigurationEnabled", "AutoProxyConfigurationEnabled", "b"},
    {"proxyAutoConfigurationURL", "AutoConfigURL", "NSURL"},
    {"proxyAutoConfigurationJavaScript", "AutoConfigJavaScript", "NSString"},
    {"HTTPEnabled", "HTTPEnabled", "b"},
    {"HTTPServer", "HTTPServer", "NEProxyServer"},
    {"HTTPSEnabled", "HTTPSEnabled", "b"},
    {"HTTPSServer", "HTTPSServer", "NEProxyServer"},
    {"FTPEnabled", "FTPEnabled", "b"},
    {"FTPServer", "FTPServer", "NEProxyServer"},
    {"SOCKSEnabled", "SOCKSEnabled", "b"},
    {"SOCKSServer", "SOCKSServer", "NEProxyServer"},
    {"RTSPEnabled", "RTSPEnabled", "b"},
    {"RTSPServer", "RTSPServer", "NEProxyServer"},
    {"gopherEnabled", "GopherEnabled", "b"},
    {"gopherServer", "GopherServer", "NEProxyServer"},
    {"excludeSimpleHostnames", "ExcludeSimpleHostnames", "b"},
    {"exceptionList", "ExceptionList", "NSArray NSString"},
    {"usePassiveFTP", "UsePassiveFTP", "b"},
    {"matchDomains", "SupplementalMatchDomains", "NSArray NSString"},
    {"supplementalMatchOrders", "SupplementalMatchOrders", "NSArray NSNumber"},
};
static const NEFinchSaidField proxies_said[] = {
    {"autoProxyDiscovery", "autoProxyDiscovery", NULL, 0, NEFinchInternal},
    {"autoProxyConfigurationEnabled", "autoProxyConfigurationEnabled", NULL, 0, NEFinchSaid},
    {"proxyAutoConfigurationURL", "proxyAutoConfigurationURL", NULL, 0, NEFinchSaid},
    {"proxyAutoConfigurationJavaScript", "proxyAutoConfigurationJavaScript", NULL, 0, NEFinchSaid},
    {"HTTPEnabled", "HTTPEnabled", NULL, 0, NEFinchSaid},
    {"HTTPServer", "HTTPServer", NULL, 0, NEFinchSaid},
    {"HTTPSEnabled", "HTTPSEnabled", NULL, 0, NEFinchSaid},
    {"HTTPSServer", "HTTPSServer", NULL, 0, NEFinchSaid},
    {"FTPEnabled", "FTPEnabled", NULL, 0, NEFinchInternal},
    {"SOCKSEnabled", "SOCKSEnabled", NULL, 0, NEFinchInternal},
    {"RTSPEnabled", "RTSPEnabled", NULL, 0, NEFinchInternal},
    {"gopherEnabled", "gopherEnabled", NULL, 0, NEFinchInternal},
    {"excludeSimpleHostnames", "excludeSimpleHostnames", NULL, 0, NEFinchInternal},
    {"exceptionList", "exceptionList", NULL, 0, NEFinchInternal},
    {"usePassiveFTP", "usePassiveFTP", NULL, 0, NEFinchInternal},
    {"matchDomains", "supplementalMatchDomains", NULL, 0, NEFinchSaid},
};
CODING_ROOT(proxies_coded)
SAYING_ROOT(proxies_said)
- (instancetype)init
{
    if ((self = [super init]))
        _usePassiveFTP = YES;
    return self;
}
/* The server given becomes one of that kind, and a copy is kept. */
- (NEProxyServer *)HTTPServer { @synchronized(self) { return _HTTPServer; } }
- (void)setHTTPServer:(NEProxyServer *)server
{
    @synchronized(self) {
        server.type = 1;
        _HTTPServer = [server copy];
    }
}
- (NEProxyServer *)HTTPSServer { @synchronized(self) { return _HTTPSServer; } }
- (void)setHTTPSServer:(NEProxyServer *)server
{
    @synchronized(self) {
        server.type = 2;
        _HTTPSServer = [server copy];
    }
}
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = YES;
    for (NSString *server in @[ @"HTTPServer", @"HTTPSServer", @"FTPServer", @"SOCKSServer", @"RTSPServer", @"gopherServer" ])
        valid &= NEFinchValid([self valueForKey:server], errors);
    valid &= NEFinchAllStrings(self.exceptionList, @"Non-string for proxy exception", errors);
    return NEFinchAllStrings(self.matchDomains, @"Non-string for proxy supplemental match domain", errors) && valid;
}
@end

@interface NEAppRule () <NEFinchSettings>
@property (copy) NSArray<NSString *> *matchAccountIdentifiers;
@property BOOL allowEmptyDesignatedRequirement, noDivertDNS;
@end
@implementation NEAppRule
static const NEFinchCoded app_coded[] = {
    {"matchDomains", "MatchDomains", "NSArray NSString"},
    {"matchAccountIdentifiers", "MatchAccountIdentifiers", "NSArray NSString"},
    {"matchSigningIdentifier", "SigningIdentifier", "NSString"},
    {"matchDesignatedRequirement", "DesignatedRequirement", "NSString"},
    {"allowEmptyDesignatedRequirement", "AllowEmptyDesignatedRequirement", "b"},
    {"matchPath", "Path", "NSString"},
    {"noDivertDNS", "NoDivertDNS", "b"},
    {"matchTools", "MatchTools", "NSArray NEAppRule"},
};
static const NEFinchSaidField app_said[] = {
    {"matchSigningIdentifier", "matchSigningIdentifier", NULL, 0, NEFinchSaid},
    {"matchDesignatedRequirement", "matchDesignatedRequirement", NULL, 0, NEFinchSaid},
    {"matchPath", "matchPath", NULL, 0, NEFinchSaid},
    {"matchDomains", "matchDomains", NULL, 0, NEFinchPrivate},
    {"matchTools", "matchTools", NULL, 0, NEFinchSaid},
};
CODING_ROOT(app_coded)
SAYING_ROOT(app_said)
- (instancetype)initWithSigningIdentifier:(NSString *)identifier designatedRequirement:(NSString *)requirement
{
    if ((self = [super init])) {
        _matchSigningIdentifier = identifier;
        _matchDesignatedRequirement = requirement;
    }
    return self;
}
/* Apps that act for domains or accounts: a rule for one says for which. */
static BOOL for_domains(NSString *identifier)
{
    return [@[ @"com.apple.Safari", @"com.apple.calaccessd", @"com.apple.mail", @"com.apple.iCal", @"com.apple.AddressBook", @"com.apple.swcd",
               @"com.apple.datausage.dataaccess.activesync", @"com.apple.Notes", @"com.apple.reminders" ] containsObject:identifier];
}
- (BOOL)checkValidityAndCollectErrors:(NSMutableArray *)errors
{
    BOOL valid = YES;
    if (!self.matchSigningIdentifier) {
        [errors addObject:@"Missing signing identifier in app rule match executable"];
        valid = NO;
    }
    if (!self.matchDesignatedRequirement && !self.allowEmptyDesignatedRequirement) {
        [errors addObject:@"Missing designated requirement in app rule match executable"];
        valid = NO;
    }
    valid &= NEFinchAllStrings(self.matchDomains, @"Invalid app rule match domain", errors);
    valid &= NEFinchAllStrings(self.matchAccountIdentifiers, @"Invalid account identifier", errors);
    BOOL has = self.matchDomains.count || self.matchAccountIdentifiers.count, needs = self.matchSigningIdentifier && for_domains(self.matchSigningIdentifier);
    if (needs && !has) {
        [errors addObject:@"At least one match domain or match account identifier is required for this app rule"];
        valid = NO;
    } else if (has && !needs) {
        [errors addObject:[NSString stringWithFormat:@"App rule matching %@ cannot have matchDomains or matchAccountIdentifiers", self.matchSigningIdentifier]];
        valid = NO;
    }
    for (NEAppRule *tool in self.matchTools)
        if (tool.matchTools) {
            [errors addObject:@"App rules in matchTools cannot have a non-nil matchTools property"];
            valid = NO;
        }
    return valid;
}
@end
