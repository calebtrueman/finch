/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What belongs to the computer and not to the person who uses it: the network's settings, read from configd's
 * preferences and store, and the system's own tools, which authd runs for an administrator.
 */
#import "Settings.h"
#import <Security/Security.h>
#import <SystemConfiguration/SystemConfiguration.h>

@implementation Service
@end

static NSDictionary *
state_of(NSString *service, CFStringRef what)
{
    NSString *key = CFBridgingRelease(SCDynamicStoreKeyCreateNetworkServiceEntity(NULL, kSCDynamicStoreDomainState, (__bridge CFStringRef)service, what));
    id v = CFBridgingRelease(SCDynamicStoreCopyValue(NULL, (__bridge CFStringRef)key));
    return [v isKindOfClass:[NSDictionary class]] ? v : nil;
}

static NSDictionary *
settings_of(SCNetworkServiceRef s, CFStringRef what)
{
    SCNetworkProtocolRef p = SCNetworkServiceCopyProtocol(s, what);
    NSDictionary *d = p ? [(__bridge NSDictionary *)SCNetworkProtocolGetConfiguration(p) copy] : nil;
    if (p)
        CFRelease(p);
    return d;
}

static NSString *
first(NSDictionary *d, CFStringRef key)
{
    id v = d[(__bridge NSString *)key];
    if ([v isKindOfClass:[NSArray class]])
        v = [v firstObject];
    return [v isKindOfClass:[NSString class]] ? v : @"";
}

static NSArray *
list(NSDictionary *d, CFStringRef key)
{
    id v = d[(__bridge NSString *)key];
    return [v isKindOfClass:[NSArray class]] ? v : @[];
}

NSArray<Service *> *
network_services(void)
{
    NSMutableArray *found = [NSMutableArray array];
    SCPreferencesRef prefs = SCPreferencesCreate(NULL, CFSTR("Settings"), NULL);
    SCNetworkSetRef set = prefs ? SCNetworkSetCopyCurrent(prefs) : NULL;
    if (set) {
        NSArray *all = CFBridgingRelease(SCNetworkSetCopyServices(set)), *order = (__bridge NSArray *)SCNetworkSetGetServiceOrder(set);
        /* (as networksetup's: those the order has, if there is one) */
        NSMutableArray *sorted = [NSMutableArray array];
        for (NSString *identifier in order)
            for (id s in all)
                if ([(__bridge NSString *)SCNetworkServiceGetServiceID((__bridge SCNetworkServiceRef)s) isEqualToString:identifier])
                    [sorted addObject:s];
        for (id each in order ? sorted : all) {
            SCNetworkServiceRef s = (__bridge SCNetworkServiceRef)each;
            NSString *identifier = (__bridge NSString *)SCNetworkServiceGetServiceID(s);
            NSDictionary *set4 = settings_of(s, kSCNetworkProtocolTypeIPv4), *setNames = settings_of(s, kSCNetworkProtocolTypeDNS);
            NSDictionary *now4 = state_of(identifier, kSCEntNetIPv4), *nowNames = state_of(identifier, kSCEntNetDNS);
            Service *v = [Service new];
            v.name = (__bridge NSString *)SCNetworkServiceGetName(s) ?: @"";
            v.on = SCNetworkServiceGetEnabled(s);
            v.method = first(set4, kSCPropNetIPv4ConfigMethod);
            NSDictionary *from = [v.method isEqualToString:(__bridge NSString *)kSCValNetIPv4ConfigMethodManual] ? set4 : now4;
            v.address = first(from, kSCPropNetIPv4Addresses);
            v.mask = first(from, kSCPropNetIPv4SubnetMasks);
            v.router = first(from, kSCPropNetIPv4Router);
            v.servers = list(setNames, kSCPropNetDNSServerAddresses);
            v.domains = list(setNames, kSCPropNetDNSSearchDomains);
            v.givenServers = list(nowNames, kSCPropNetDNSServerAddresses);
            v.givenDomains = list(nowNames, kSCPropNetDNSSearchDomains);
            v.connected = first(now4, kSCPropNetIPv4Addresses).length > 0;
            [found addObject:v];
        }
        CFRelease(set);
    }
    if (prefs)
        CFRelease(prefs);
    return found;
}

NSString *
computer_name(void)
{
    return CFBridgingRelease(SCDynamicStoreCopyComputerName(NULL, NULL)) ?: @"";
}

static void
heard(SCDynamicStoreRef store, CFArrayRef keys, void *info)
{
    ((__bridge void (^)(void))info)();
}

void
watch_network(void (^changed)(void))
{
    static SCDynamicStoreRef store;
    SCDynamicStoreContext c = {.info = (void *)CFBridgingRetain([changed copy])};
    store = SCDynamicStoreCreate(NULL, CFSTR("Settings"), heard, &c);
    if (!store)
        return;
    SCDynamicStoreSetNotificationKeys(store, NULL, (__bridge CFArrayRef) @[ @"State:/Network/Service/[^/]+/(IPv4|DNS)", @"Setup:/Network/.*", @"Setup:/System" ]);
    SCDynamicStoreSetDispatchQueue(store, dispatch_get_main_queue());
}

/* What the tool says, which is nothing when all went well. */
static NSString *
run(AuthorizationRef authorization, NSString *tool, NSArray<NSString *> *arguments)
{
    char **argv = calloc(arguments.count + 1, sizeof *argv);
    for (NSUInteger i = 0; i < arguments.count; i++)
        argv[i] = strdup(arguments[i].UTF8String);
    FILE *out = NULL;
    OSStatus status = AuthorizationExecuteWithPrivileges(authorization, tool.fileSystemRepresentation, kAuthorizationFlagDefaults, argv, &out);
    for (NSUInteger i = 0; i < arguments.count; i++)
        free(argv[i]);
    free(argv);
    if (status)
        return [NSString stringWithFormat:@"%@ can’t be run (%d).", tool.lastPathComponent, (int)status];
    NSMutableData *said = [NSMutableData data];
    char bytes[512];
    for (size_t n; out && (n = fread(bytes, 1, sizeof bytes, out)) > 0;)
        [said appendBytes:bytes length:n];
    if (out)
        fclose(out);
    NSString *text = [[NSString alloc] initWithData:said encoding:NSUTF8StringEncoding] ?: @"The change wasn’t made.";
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return [text hasPrefix:@"** Error: "] ? [text substringFromIndex:10] : text;
}

void
as_administrator(NSString *tool, NSArray<NSArray<NSString *> *> *runs, void (^done)(NSString *))
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSString *wrong = nil;
        AuthorizationRef a = NULL;
        AuthorizationItem right = {.name = kAuthorizationRightExecute, .valueLength = strlen(tool.fileSystemRepresentation), .value = (void *)tool.fileSystemRepresentation};
        AuthorizationRights rights = {1, &right};
        OSStatus status = AuthorizationCreate(NULL, kAuthorizationEmptyEnvironment, kAuthorizationFlagDefaults, &a);
        if (!status)
            status = AuthorizationCopyRights(a, &rights, kAuthorizationEmptyEnvironment,
                                             kAuthorizationFlagInteractionAllowed | kAuthorizationFlagExtendRights | kAuthorizationFlagPreAuthorize, NULL);
        if (status)
            wrong = status == errAuthorizationCanceled ? @"" : @"Only an administrator can change this.";
        for (NSArray *arguments in runs)
            if (!wrong) {
                NSString *said = run(a, tool, arguments);
                wrong = said.length ? said : nil;
            }
        if (a)
            AuthorizationFree(a, kAuthorizationFlagDefaults);
        dispatch_async(dispatch_get_main_queue(), ^{ done(wrong); });
    });
}
