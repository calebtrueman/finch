/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What WebKit uses of the URL loading classes beyond their public interface. On Apple's systems each
 * class wraps an object of CFNetwork's; here the Foundation object is that object, so the CF calls
 * (userland/CFNetwork/CFURLLoading.m) and these methods see the same state.
 */
#import <CFNetwork/CFNetwork.h>
#import <Foundation/Foundation.h>
#include <arpa/inet.h>

@interface NSURLRequest (FinchPrivate)
- (id)_finchPropertyForKey:(NSString *)key;
- (void)_finchSetProperty:(id)value forKey:(NSString *)key;
- (void)_finchRemovePropertyForKey:(NSString *)key;
- (void)_finchCopyTo:(NSURLRequest *)r;
- (void)_finchAdopt:(NSURLRequest *)r;
@end

@interface NSURLResponse (FinchPrivate)
- (void)_finchSetMIMEType:(NSString *)type;
@end

@interface NSURLProtocol (FinchPrivate)
+ (NSArray<Class> *)_finchRegisteredClasses;
@end

@interface NSHTTPCookieStorage (FinchPrivate)
- (instancetype)_initWithFile:(NSString *)file;
@end

NSString *_FinchRegistrableDomain(NSString *host);

/* MARK: - Requests */

@implementation NSURLRequest (CFNetworkPrivate)

- (CFTypeRef)_CFURLRequest { return (CFTypeRef)self; }

- (id)_initWithCFURLRequest:(CFTypeRef)request
{
    if ((self = [self init]))
        [self _finchAdopt:(NSURLRequest *)request];
    return self;
}

- (id)_propertyForKey:(NSString *)key { return [self _finchPropertyForKey:key]; }

- (void)_setProperty:(id)value forKey:(NSString *)key
{
    if (value)
        [self _finchSetProperty:value forKey:key];
    else
        [self _finchRemovePropertyForKey:key];
}

- (NSArray *)contentDispositionEncodingFallbackArray { return [self _finchPropertyForKey:@"_FinchContentDispositionEncodings"]; }

- (BOOL)_schemeWasUpgradedDueToDynamicHSTS { return [[self _finchPropertyForKey:@"_FinchUpgradedByHSTS"] boolValue]; }
/* (asked for, kept with the request; Finch's connections have no address hiding to turn on) */
- (BOOL)_useEnhancedPrivacyMode { return [[self _finchPropertyForKey:@"_FinchEnhancedPrivacyMode"] boolValue]; }

/* Wishes about HSTS (NSURLSession.m follows them) and privacy proxies (Finch has none), kept for who asks. */
#define KEPT_FLAG(getter, setter)                                                                                   \
    -(BOOL)getter { return [[self _finchPropertyForKey:@"_Finch" #getter] boolValue]; }                             \
    -(void)setter:(BOOL)flag { [self _finchSetProperty:@(flag) forKey:@"_Finch" #getter]; }

KEPT_FLAG(_preventHSTSStorage, _setPreventHSTSStorage)
KEPT_FLAG(_ignoreHSTS, _setIgnoreHSTS)
KEPT_FLAG(_prohibitPrivacyProxy, _setProhibitPrivacyProxy)
KEPT_FLAG(_privacyProxyFailClosed, _setPrivacyProxyFailClosed)
KEPT_FLAG(_privacyProxyFailClosedForUnreachableHosts, _setPrivacyProxyFailClosedForUnreachableHosts)
KEPT_FLAG(_privacyProxyFailClosedForUnreachableNonMainHosts, _setPrivacyProxyFailClosedForUnreachableNonMainHosts)
KEPT_FLAG(_privacyProxyStrictFailClosed, _setPrivacyProxyStrictFailClosed)
/* Nor has it a list of trackers, access tokens or cookies that belong to a partition. */
KEPT_FLAG(_blockTrackers, _setBlockTrackers)
KEPT_FLAG(_needsNetworkTrackingPrevention, _setNeedsNetworkTrackingPrevention)
KEPT_FLAG(_allowPrivateAccessTokensForThirdParty, _setAllowPrivateAccessTokensForThirdParty)
KEPT_FLAG(_allowOnlyPartitionedCookies, _setAllowOnlyPartitionedCookies)
KEPT_FLAG(_isWebSearchContent, _setWebSearchContent)

@end

@implementation NSMutableURLRequest (CFNetworkPrivate)

- (void)_setUseEnhancedPrivacyMode:(BOOL)flag { [self _finchSetProperty:@(flag) forKey:@"_FinchEnhancedPrivacyMode"]; }

- (void)setContentDispositionEncodingFallbackArray:(NSArray *)encodings
{
    [self _setProperty:encodings forKey:@"_FinchContentDispositionEncodings"];
}

@end

/* MARK: - Responses */

@implementation NSURLResponse (CFNetworkPrivate)

- (CFTypeRef)_CFURLResponse { return (CFTypeRef)self; }
+ (NSURLResponse *)_responseWithCFURLResponse:(CFTypeRef)response { return [[(id)response retain] autorelease]; }
- (void)_setMIMEType:(NSString *)type { [self _finchSetMIMEType:type]; }

- (NSDate *)_lastModifiedDate
{
    if (![self isKindOfClass:[NSHTTPURLResponse class]])
        return nil;
    NSString *line = [(NSHTTPURLResponse *)self valueForHTTPHeaderField:@"Last-Modified"];
    if (!line)
        return nil;
    NSDateFormatter *f = [[NSDateFormatter new] autorelease];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = @"EEE, dd MMM yyyy HH:mm:ss zzz";
    return [f dateFromString:line];
}

@end

@implementation NSCachedURLResponse (CFNetworkPrivate)

- (CFTypeRef)_CFCachedURLResponse { return (CFTypeRef)self; }

- (id)_initWithCFCachedURLResponse:(CFTypeRef)response
{
    [self release];
    return [(id)response retain];
}

@end

@implementation NSURLCache (CFNetworkPrivate)
- (CFTypeRef)_CFURLCache { return (CFTypeRef)self; }
@end

@implementation NSURLProtocol (CFNetworkPrivate)

+ (Class)_protocolClassForRequest:(NSURLRequest *)request
{
    for (Class c in [NSURLProtocol _finchRegisteredClasses])
        if ([c canInitWithRequest:request])
            return c;
    return Nil;
}

+ (Class)_protocolClassForRequest:(NSURLRequest *)request skipAppSSO:(BOOL)skip
{
    return [self _protocolClassForRequest:request];
}

@end

/* MARK: - Cookies */

@implementation NSHTTPCookie (CFNetworkPrivate)

- (CFTypeRef)_CFHTTPCookie { return (CFTypeRef)self; }
- (CFTypeRef)_GetInternalCFHTTPCookie { return (CFTypeRef)self; }
+ (CFArrayRef)_ns2cfCookies:(NSArray *)cookies { return (CFArrayRef)[cookies copy]; }
+ (NSArray *)_cf2nsCookies:(CFArrayRef)cookies { return [[(NSArray *)cookies copy] autorelease]; }

/* (Finch's store isn't partitioned by site) */
- (NSString *)_storagePartition { return nil; }

@end

@implementation NSHTTPCookieStorage (CFNetworkPrivate)

- (CFTypeRef)_cookieStorage { return (CFTypeRef)self; }

- (id)_initWithCFHTTPCookieStorage:(CFTypeRef)storage
{
    [self release];
    return [(id)storage retain];
}

/* A storage of its own: in memory when private, or else in a file named for the identifier. */
- (id)_initWithIdentifier:(NSString *)identifier private:(bool)isPrivate
{
    NSString *name = [[NSString stringWithFormat:@"Library/HTTPStorages/%@.cookies", identifier] stringByStandardizingPath];
    BOOL inside = identifier.length && [identifier rangeOfString:@"/"].location == NSNotFound;
    return [self _initWithFile:isPrivate || !inside ? nil : [NSHomeDirectory() stringByAppendingPathComponent:name]];
}

/* A request's site for its cookies, by the policy's properties: whether the URL is of another site. */
static BOOL
cross_site(NSURL *url, NSDictionary *properties)
{
    id site = properties[@"_kCFHTTPCookiePolicyPropertySiteForCookies"];
    if (![site isKindOfClass:[NSURL class]])
        return NO;
    NSString *a = _FinchRegistrableDomain([site host]), *b = _FinchRegistrableDomain(url.host);
    return !a || ![a isEqualToString:b];
}

- (void)_getCookiesForURL:(NSURL *)url mainDocumentURL:(NSURL *)mainDocumentURL partition:(NSString *)partition
         policyProperties:(NSDictionary *)properties completionHandler:(void (^)(NSArray *))completionHandler
{
    NSMutableArray *cookies = [NSMutableArray array];
    NSString *main = _FinchRegistrableDomain(mainDocumentURL.host);
    BOOL foreign = main && ![main isEqualToString:_FinchRegistrableDomain(url.host)];
    BOOL refused = self.cookieAcceptPolicy == 3 /* exclusively from the main document's domain */ && foreign;
    BOOL cross = cross_site(url, properties), top = [properties[@"_kCFHTTPCookiePolicyPropertyIsTopLevelNavigation"] boolValue];
    for (NSHTTPCookie *c in refused ? @[] : [self cookiesForURL:url]) {
        if (cross && ([c.sameSitePolicy isEqualToString:NSHTTPCookieSameSiteStrict] ||
                      (!top && [c.sameSitePolicy isEqualToString:NSHTTPCookieSameSiteLax])))
            continue;
        [cookies addObject:c];
    }
    if (completionHandler)
        completionHandler(cookies);
}

- (void)_getCookiesForURL:(NSURL *)url mainDocumentURL:(NSURL *)mainDocumentURL partition:(NSString *)partition
        completionHandler:(void (^)(NSArray *))completionHandler
{
    [self _getCookiesForURL:url mainDocumentURL:mainDocumentURL partition:partition policyProperties:nil completionHandler:completionHandler];
}

- (void)_setCookies:(NSArray *)cookies forURL:(NSURL *)url mainDocumentURL:(NSURL *)mainDocumentURL policyProperties:(NSDictionary *)properties
{
    BOOL cross = cross_site(url, properties);
    NSMutableArray *kept = [NSMutableArray array];
    for (NSHTTPCookie *c in cookies)
        if (!cross || !c.sameSitePolicy)
            [kept addObject:c];
    [self setCookies:kept forURL:url mainDocumentURL:mainDocumentURL];
}

/* (changes are written as they're made) */
- (void)_saveCookies:(dispatch_block_t)completionHandler
{
    if (completionHandler)
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), completionHandler);
}

- (void)_saveCookies { }

@end

@implementation NSString (CFNetworkPrivate)

/* Whether a URL's host is an address: four decimal numbers, or an IPv6 address (without brackets; a zone may follow). */
- (BOOL)_web_looksLikeIPAddress
{
    const char *s = [self UTF8String];
    if (!s)
        return NO;
    if (strchr(s, ':')) {
        char bare[INET6_ADDRSTRLEN + 1];
        struct in6_addr a;
        size_t n = strcspn(s, "%");
        if (n >= sizeof(bare))
            return NO;
        memcpy(bare, s, n);
        bare[n] = 0;
        return inet_pton(AF_INET6, bare, &a) == 1;
    }
    for (int part = 0; part < 4; part++) {
        int value = 0, digits = 0;
        for (; *s >= '0' && *s <= '9'; s++, digits++)
            if ((value = value * 10 + *s - '0') > 255)
                return NO;
        if (!digits || *s != (part < 3 ? '.' : 0))
            return NO;
        s++;
    }
    return YES;
}

@end

@implementation NSError (CFNetworkPrivate)

/* What to show for a loading error, whoever made it: a URL error's by its code, whatever its user info says. */
- (NSString *)_web_localizedDescription
{
    static const struct {
        int code;
        const char *text;
    } errors[] = {
        {-1, "unknown error"},
        {-996, "Could not communicate with background transfer service"},
        {-997, "Lost connection to background transfer service"},
        {-998, "unknown error"},
        {-999, "cancelled"},
        {-1000, "bad URL"},
        {-1001, "The request timed out."},
        {-1002, "unsupported URL"},
        {-1003, "A server with the specified hostname could not be found."},
        {-1004, "Could not connect to the server."},
        {-1005, "The network connection was lost."},
        {-1006, "DNS lookup error"},
        {-1007, "too many HTTP redirects"},
        {-1008, "resource unavailable"},
        {-1009, "The Internet connection appears to be offline."},
        {-1010, "redirected to nowhere"},
        {-1011, "There was a bad response from the server."},
        {-1014, "zero byte resource"},
        {-1015, "cannot decode raw data"},
        {-1016, "cannot decode content data"},
        {-1017, "cannot parse response"},
        {-1018, "International roaming is currently off."},
        {-1019, "A data connection cannot be established since a call is currently active."},
        {-1020, "A data connection is not currently allowed."},
        {-1021, "request body stream exhausted"},
        {-1022, "The resource could not be loaded because the App Transport Security policy requires the use of a secure connection."},
        {-1100, "The requested URL was not found on this server."},
        {-1101, "file is directory"},
        {-1102, "You do not have permission to access the requested resource."},
        {-1103, "resource exceeds maximum size"},
        {-1104, "file is outside of the safe area"},
        {-1200, "A TLS error caused the secure connection to fail."},
        {-1201, "The certificate for this server has expired."},
        {-1202, "The certificate for this server is invalid."},
        {-1203, "The certificate for this server was signed by an unknown certifying authority."},
        {-1204, "The certificate for this server is not yet valid."},
        {-1205, "The server did not accept the certificate."},
        {-1206, "The server requires a client certificate."},
        {-2000, "can’t load from network"},
        {-3000, "Cannot create file"},
        {-3001, "Cannot open file"},
        {-3002, "Failure occurred while closing file"},
        {-3003, "Cannot write file"},
        {-3004, "Cannot remove file"},
        {-3005, "Cannot move file"},
        {-3006, "Download decoding failed"},
        {-3007, "Download decoding failed"},
    };
    if ([self.domain isEqualToString:NSURLErrorDomain])
        for (size_t i = 0; i < sizeof(errors) / sizeof(*errors); i++)
            if (errors[i].code == self.code)
                return @(errors[i].text);
    return self.localizedDescription;
}

@end

@implementation NSURL (CFNetworkPrivate)

/* A URL from text as a page or person writes it: what isn't ASCII is escaped as UTF-8, in the host too. */
+ (NSURL *)_web_URLWithString:(NSString *)string relativeToURL:(NSURL *)base
{
    string = [string stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceAndNewlineCharacterSet]];
    NSMutableString *escaped = [NSMutableString string];
    for (const unsigned char *s = (const unsigned char *)[string UTF8String]; s && *s; s++)
        [escaped appendFormat:*s < 0x80 ? @"%c" : @"%%%02X", *s];
    return [NSURL URLWithString:escaped relativeToURL:base];
}

@end
