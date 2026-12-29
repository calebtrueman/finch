/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What belongs to the computer: the network's settings, read from configd's preferences and store, its people's
 * accounts, which OpenDirectory keeps, and the system's own tools, which authd runs for an administrator.
 */
#import "Settings.h"
#import <Security/Security.h>
#import <SystemConfiguration/SystemConfiguration.h>
#import <OpenDirectory/OpenDirectory.h>
#import <grp.h>
#import <pwd.h>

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
run(AuthorizationRef authorization, NSString *tool, NSArray<NSString *> *arguments, NSData *input)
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
    /* (not through the stream's buffer: a password would stay in it, and a tool that doesn't take its input still has its say) */
    int fd = out ? fileno(out) : -1;
    for (NSUInteger at = 0; out && at < input.length;) {
        ssize_t n = write(fd, (const char *)input.bytes + at, input.length - at);
        if (n < 0 && errno != EINTR)
            break;
        at += MAX(n, 0);
    }
    NSMutableData *said = [NSMutableData data];
    char bytes[512];
    for (ssize_t n; out && ((n = read(fd, bytes, sizeof bytes)) > 0 || (n < 0 && errno == EINTR));)
        [said appendBytes:bytes length:MAX(n, 0)];
    if (out)
        fclose(out);
    NSString *text = [[NSString alloc] initWithData:said encoding:NSUTF8StringEncoding] ?: @"The change wasn’t made.";
    text = [text stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet];
    return [text hasPrefix:@"** Error: "] ? [text substringFromIndex:10] : text;
}

void
as_administrator(NSString *tool, NSArray<NSArray<NSString *> *> *runs, NSData *input, void (^done)(NSString *))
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
                NSString *said = run(a, tool, arguments, input);
                wrong = said.length ? said : nil;
            }
        if (a)
            AuthorizationFree(a, kAuthorizationFlagDefaults);
        dispatch_async(dispatch_get_main_queue(), ^{ done(wrong); });
    });
}

#pragma mark - Accounts

@implementation Person
@end

NSArray<Person *> *
people(void)
{
    NSMutableArray *found = [NSMutableArray array];
    struct passwd *pw;
    setpwent();
    while ((pw = getpwent()))
        if (pw->pw_uid >= 501 && pw->pw_uid < 0xfffe && strcmp(pw->pw_shell, "/usr/bin/false")) { /* (as the login window's) */
            Person *p = [Person new];
            p.name = @(pw->pw_name) ?: @"";
            NSString *full = [@(pw->pw_gecos ?: "") componentsSeparatedByString:@","].firstObject;
            p.full = full.length ? full : p.name;
            p.me = pw->pw_uid == getuid();
            [found addObject:p];
        }
    endpwent();
    struct group *g = getgrnam("admin");
    for (char **m = g ? g->gr_mem : NULL; m && *m; m++)
        for (Person *p in found)
            if (!strcmp(p.name.UTF8String, *m))
                p.administrator = YES;
    return found;
}

/* One's own record, asked elsewhere than on the main thread: a wrong password is answered late on purpose. */
static void
with_record(NSString *(^change)(ODRecord *, NSString **), Answer done)
{
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        ODNode *node = [ODNode nodeWithSession:ODSession.defaultSession type:kODNodeTypeLocalNodes error:NULL];
        ODRecord *r = [node recordWithRecordType:kODRecordTypeUsers name:NSUserName() attributes:nil error:NULL];
        NSString *but = nil, *wrong = r ? change(r, &but) : @"This account isn’t one of the computer’s own.";
        dispatch_async(dispatch_get_main_queue(), ^{ done(wrong, but); });
    });
}

static NSString *
why(NSError *e)
{
    return e.code == kODErrorCredentialsInvalid ? @"That isn’t your password." :
           e.code == kODErrorCredentialsPasswordQualityFailed ? @"The new password is too short." : @"The change wasn’t made.";
}

void
change_full_name(NSString *full, NSString *password, Answer done)
{
    with_record(^NSString *(ODRecord *r, NSString **but) {
        NSError *e = nil;
        return [r setNodeCredentials:NSUserName() password:password error:&e] && [r setValue:full forAttribute:kODAttributeTypeFullName error:&e] &&
                       [r synchronizeAndReturnError:&e] ? nil : why(e);
    }, done);
}

/* (Apple's SPI, which Finch's Security has too) */
OSStatus SecKeychainCopyLogin(SecKeychainRef *);
OSStatus SecKeychainChangePassword(SecKeychainRef, UInt32, const void *, UInt32, const void *);

void
change_password(NSString *old, NSString *password, Answer done)
{
    with_record(^NSString *(ODRecord *r, NSString **but) {
        NSError *e = nil;
        if (![r changePassword:old toPassword:password error:&e])
            return why(e);
        /* the login keychain opens with the password one logs in with; others have their own */
        SecKeychainRef k = NULL;
        const char *a = old.UTF8String, *b = password.UTF8String;
        OSStatus status = SecKeychainCopyLogin(&k);
        if (!status)
            status = SecKeychainChangePassword(k, (UInt32)strlen(a), a, (UInt32)strlen(b), b);
        if (k)
            CFRelease(k);
        if (status && status != errSecNoSuchKeychain)
            *but = @"Your password is changed, but your login keychain still opens with the one it had.";
        return nil;
    }, done);
}

void
add_person(Person *p, NSString *password, Answer done)
{
    NSMutableArray *a = [NSMutableArray arrayWithObjects:@"--create", p.name, nil];
    if (p.administrator)
        [a addObject:@"admin"];
    [a addObject:[@"full=" stringByAppendingString:p.full]];
    /* (no name and password of an administrator's: authd has seen to that) */
    NSMutableData *input = [NSMutableData dataWithBytes:"\0" length:2];
    [input appendBytes:password.UTF8String length:strlen(password.UTF8String) + 1];
    BOOL taken = getpwnam(p.name.UTF8String) != NULL;
    as_administrator(@"/usr/libexec/finch-account-update", @[ a ], input, ^(NSString *said) {
        BOOL made = said && !taken && getpwnam(p.name.UTF8String);
        done(made ? nil : said, made ? said : nil);
    });
}
