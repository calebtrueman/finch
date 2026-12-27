/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * CFNetwork's C interface to URL loading, as WebKit uses it: storage sessions, cookie storages, caches,
 * requests and responses, and public suffixes. Only private sessions and a cache in a temporary folder
 * are touched, and nothing is loaded.
 */
#import <CFNetwork/CFNetwork.h>
#import <Foundation/Foundation.h>

extern CFTypeRef _CFURLStorageSessionCreate(CFAllocatorRef a, CFStringRef identifier, CFDictionaryRef properties);
extern CFTypeRef _CFURLStorageSessionCopyCookieStorage(CFAllocatorRef a, CFTypeRef session);
extern CFTypeRef _CFURLStorageSessionCopyCache(CFAllocatorRef a, CFTypeRef session);
extern int CFHTTPCookieStorageGetCookieAcceptPolicy(CFTypeRef s);
extern void CFHTTPCookieStorageSetCookieAcceptPolicy(CFTypeRef s, int policy);
extern CFArrayRef CFHTTPCookieStorageCopyCookies(CFTypeRef s);
extern void CFHTTPCookieStorageDeleteCookie(CFTypeRef s, CFTypeRef cookie);
extern void CFHTTPCookieStorageDeleteAllCookies(CFTypeRef s);
extern CFIndex CFURLCacheMemoryCapacity(CFTypeRef cache);
extern void CFURLCacheSetMemoryCapacity(CFTypeRef cache, CFIndex size);
extern CFStringRef _CFURLCacheCopyCacheDirectory(CFTypeRef cache);
extern CFTypeRef CFURLCacheCopyResponseForRequest(CFTypeRef cache, CFTypeRef request);
extern CFIndex CFURLRequestGetRequestPriority(CFTypeRef r);
extern void CFURLRequestSetRequestPriority(CFTypeRef r, CFIndex priority);
extern CFTypeRef CFURLRequestCreateMutableCopy(CFAllocatorRef a, CFTypeRef r);
extern void CFURLRequestSetHTTPRequestBody(CFTypeRef r, CFDataRef body);
extern void CFURLRequestSetHTTPRequestBodyStream(CFTypeRef r, CFReadStreamRef s);
extern void CFURLRequestSetShouldPipelineHTTP(CFTypeRef r, Boolean on, Boolean safely);
extern void _CFURLRequestSetProtocolProperty(CFTypeRef r, CFStringRef key, CFTypeRef value);
extern void _CFURLRequestSetStorageSession(CFTypeRef r, CFTypeRef session);
extern CFStringRef CFURLResponseGetMIMEType(CFTypeRef r);
extern void CFURLResponseSetMIMEType(CFTypeRef r, CFStringRef type);
extern CFURLRef CFURLResponseGetURL(CFTypeRef r);
extern CFHTTPMessageRef CFURLResponseGetHTTPResponse(CFTypeRef r);
extern Boolean _CFHostIsDomainTopLevel(CFStringRef host);
extern CFIndex _CFNetworkHTTPConnectionCacheGetLimit(int which);
extern void _CFNetworkHTTPConnectionCacheSetLimit(int which, CFIndex limit);
extern const CFStringRef _kCFURLStorageSessionIsPrivate, _kCFURLCachePartitionKey, _kCFURLConnectionPropertyShouldSniff,
    _kCFStreamSocketSetNoDelay;
extern NSString *const NSURLAuthenticationMethodOAuth;

extern CFTypeRef CFHTTPCookieStorageCreateFromFile(CFAllocatorRef a, CFURLRef file, CFTypeRef headers);
extern CFDataRef CFHTTPCookieStorageCreateIdentifyingData(CFAllocatorRef a, CFTypeRef storage);
extern CFTypeRef CFHTTPCookieStorageCreateFromIdentifyingData(CFAllocatorRef a, CFDataRef data);
extern CFDataRef _CFNetworkCopyATSContext(void);

@interface _NSHSTSStorage : NSObject
- (instancetype)initPersistentStoreWithURL:(NSURL *)directory;
- (instancetype)initInMemoryStore;
- (NSURL *)path;
- (void)handleSTSHeader:(NSString *)header forURL:(NSURL *)url;
- (BOOL)shouldPromoteHostToHTTPS:(NSString *)host;
- (NSArray<NSString *> *)nonPreloadedHosts;
- (void)resetHSTSForHost:(NSString *)host;
- (void)resetHSTSHostsSinceDate:(NSDate *)date;
@end

@interface NSObject (Private)
- (CFTypeRef)_CFURLRequest;
- (CFTypeRef)_CFURLResponse;
- (CFTypeRef)_CFURLCache;
- (CFTypeRef)_cookieStorage;
- (CFTypeRef)_GetInternalCFHTTPCookie;
- (id)_initWithCFHTTPCookieStorage:(CFTypeRef)s;
- (id)_initWithCFURLRequest:(CFTypeRef)r;
- (id)_initWithCFCachedURLResponse:(CFTypeRef)r;
- (id)_initWithIdentifier:(NSString *)identifier private:(bool)isPrivate;
- (id)_propertyForKey:(NSString *)key;
- (void)_setProperty:(id)value forKey:(NSString *)key;
- (NSArray *)contentDispositionEncodingFallbackArray;
- (void)setContentDispositionEncodingFallbackArray:(NSArray *)a;
- (void)_getCookiesForURL:(NSURL *)url
          mainDocumentURL:(NSURL *)main
                partition:(NSString *)partition
         policyProperties:(NSDictionary *)properties
        completionHandler:(void (^)(NSArray *))done;
@end

static NSHTTPCookie *
cookie(NSString *name, NSString *domain, NSString *sameSite)
{
    NSMutableDictionary *p = [@{NSHTTPCookieName : name, NSHTTPCookieValue : @"1", NSHTTPCookieDomain : domain, NSHTTPCookiePath : @"/"} mutableCopy];
    if (sameSite)
        p[NSHTTPCookieSameSitePolicy] = sameSite;
    return [NSHTTPCookie cookieWithProperties:p];
}

static NSString *
names(NSArray *cookies)
{
    return [[[cookies valueForKey:@"name"] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","];
}

static void
cookies(CFTypeRef session)
{
    CFTypeRef storage = _CFURLStorageSessionCopyCookieStorage(NULL, session), again = _CFURLStorageSessionCopyCookieStorage(NULL, session);
    NSHTTPCookieStorage *ns = [[NSHTTPCookieStorage alloc] _initWithCFHTTPCookieStorage:storage];
    printf("cookies: same %d %d, policy %d %lu\n", storage == again, [ns _cookieStorage] == storage,
           CFHTTPCookieStorageGetCookieAcceptPolicy(storage), (unsigned long)ns.cookieAcceptPolicy);
    [ns setCookie:cookie(@"a", @"example.com", nil)];
    [ns setCookie:cookie(@"b", @".example.com", nil)];
    [ns setCookie:cookie(@"lax", @"example.com", NSHTTPCookieSameSiteLax)];
    [ns setCookie:cookie(@"strict", @"example.com", NSHTTPCookieSameSiteStrict)];
    printf("set: %s\n", names(CFBridgingRelease(CFHTTPCookieStorageCopyCookies(storage))).UTF8String);
    NSURL *url = [NSURL URLWithString:@"http://example.com/p"], *other = [NSURL URLWithString:@"http://other.org/"];
    struct {
        const char *label;
        NSURL *site;
        BOOL top;
    } cases[] = {{"same site", url, NO}, {"cross site", [NSURL URLWithString:@""], NO}, {"cross site, top", [NSURL URLWithString:@""], YES},
                 {"other site", other, NO}, {"subdomain", [NSURL URLWithString:@"http://www.example.com/"], NO}};
    for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
        NSMutableDictionary *p = [NSMutableDictionary dictionary];
        p[@"_kCFHTTPCookiePolicyPropertySiteForCookies"] = cases[i].site;
        p[@"_kCFHTTPCookiePolicyPropertyIsTopLevelNavigation"] = @(cases[i].top);
        __block NSArray *got = nil;
        [ns _getCookiesForURL:url mainDocumentURL:url partition:nil policyProperties:p completionHandler:^(NSArray *c) { got = c; }];
        printf("%s: %s\n", cases[i].label, names(got).UTF8String);
    }
    CFHTTPCookieStorageDeleteCookie(storage, [ns.cookies.firstObject _GetInternalCFHTTPCookie]);
    printf("deleted one: %lu\n", (unsigned long)ns.cookies.count);
    CFHTTPCookieStorageDeleteAllCookies(storage);
    printf("deleted all: %lu\n", (unsigned long)ns.cookies.count);
    for (int p = 0; p < 5; p++) {
        CFHTTPCookieStorageSetCookieAcceptPolicy(storage, p);
        printf("policy %d: %d %lu\n", p, CFHTTPCookieStorageGetCookieAcceptPolicy(storage), (unsigned long)ns.cookieAcceptPolicy);
    }
    NSHTTPCookieStorage *own = [[NSHTTPCookieStorage alloc] _initWithIdentifier:@"org.finch.test" private:true];
    [own setCookie:cookie(@"c", @"example.com", nil)];
    printf("own: %lu, session's %lu\n", (unsigned long)own.cookies.count, (unsigned long)ns.cookies.count);
    CFRelease(storage);
    CFRelease(again);
}

static void
requests(CFTypeRef session)
{
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:@"http://example.com/x"]];
    CFTypeRef cf = [r _CFURLRequest];
    printf("priority: %ld", CFURLRequestGetRequestPriority(cf));
    CFURLRequestSetRequestPriority(cf, 3);
    printf(" %ld\n", CFURLRequestGetRequestPriority(cf));
    [r setValue:@"v" forHTTPHeaderField:@"X-H"];
    CFTypeRef copy = CFURLRequestCreateMutableCopy(NULL, cf);
    _CFURLRequestSetStorageSession(copy, session);
    NSMutableURLRequest *back = [[NSMutableURLRequest alloc] _initWithCFURLRequest:copy];
    back.HTTPMethod = @"POST";
    printf("copy: %s %s %s priority %ld, original %s\n", back.URL.absoluteString.UTF8String, back.HTTPMethod.UTF8String,
           [back valueForHTTPHeaderField:@"X-H"].UTF8String, CFURLRequestGetRequestPriority([back _CFURLRequest]), r.HTTPMethod.UTF8String);
    CFRelease(copy);
    _CFURLRequestSetProtocolProperty(cf, CFSTR("k"), CFSTR("v"));
    printf("property: %s\n", [[NSURLProtocol propertyForKey:@"k" inRequest:r] description].UTF8String);
    [r _setProperty:@7 forKey:@"n"];
    printf("property: %s, copied %s\n", [[r _propertyForKey:@"n"] description].UTF8String,
           [[[r copy] _propertyForKey:@"n"] description].UTF8String);
    [r setContentDispositionEncodingFallbackArray:@[ @4, @5 ]];
    printf("encodings: %s\n", [[r contentDispositionEncodingFallbackArray] componentsJoinedByString:@","].UTF8String);
    CFURLRequestSetHTTPRequestBody(cf, (__bridge CFDataRef)[@"body" dataUsingEncoding:NSUTF8StringEncoding]);
    printf("body: %lu\n", (unsigned long)r.HTTPBody.length);
    CFURLRequestSetHTTPRequestBodyStream(cf, (__bridge CFReadStreamRef)[NSInputStream inputStreamWithData:r.HTTPBody]);
    printf("stream: %d, body %d\n", r.HTTPBodyStream != nil, r.HTTPBody != nil);
    CFURLRequestSetShouldPipelineHTTP(cf, true, true);
    printf("pipelining: %d\n", r.HTTPShouldUsePipelining);
}

static void
responses(void)
{
    NSURL *url = [NSURL URLWithString:@"http://example.com/x"];
    NSHTTPURLResponse *r = [[NSHTTPURLResponse alloc] initWithURL:url statusCode:404 HTTPVersion:@"HTTP/1.1"
                                                     headerFields:@{@"Content-Type" : @"text/html; charset=utf-8", @"X-A" : @"1"}];
    CFTypeRef cf = [r _CFURLResponse];
    printf("type: %s", ((__bridge NSString *)CFURLResponseGetMIMEType(cf)).UTF8String);
    CFURLResponseSetMIMEType(cf, CFSTR("text/x"));
    printf(" %s, encoding %s, URL %s\n", r.MIMEType.UTF8String, r.textEncodingName.UTF8String,
           ((__bridge NSURL *)CFURLResponseGetURL(cf)).absoluteString.UTF8String);
    CFHTTPMessageRef m = CFURLResponseGetHTTPResponse(cf);
    NSDictionary *fields = CFBridgingRelease(CFHTTPMessageCopyAllHeaderFields(m));
    printf("message: %ld, %lu fields, X-A %s, line %s\n", CFHTTPMessageGetResponseStatusCode(m), (unsigned long)fields.count,
           [fields[@"X-A"] UTF8String], [CFBridgingRelease(CFHTTPMessageCopyResponseStatusLine(m)) UTF8String]);
    NSURLResponse *plain = [[NSURLResponse alloc] initWithURL:url MIMEType:nil expectedContentLength:3 textEncodingName:nil];
    printf("plain: %s, message %d\n", ((__bridge NSString *)CFURLResponseGetMIMEType([plain _CFURLResponse])).UTF8String,
           CFURLResponseGetHTTPResponse([plain _CFURLResponse]) != NULL);
}

static void
caches(CFTypeRef session)
{
    CFTypeRef cache = _CFURLStorageSessionCopyCache(NULL, session);
    printf("session cache: %d, %ld", cache != NULL, CFURLCacheMemoryCapacity(cache));
    CFURLCacheSetMemoryCapacity(cache, 1 << 20);
    printf(" %ld\n", CFURLCacheMemoryCapacity(cache));
    CFRelease(cache);
    NSURL *dir = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:@"finch-cfurl-loading-test"]];
    NSURLCache *own = [[NSURLCache alloc] initWithMemoryCapacity:1 << 20 diskCapacity:1 << 20 directoryURL:dir];
    printf("directory: %d\n", [CFBridgingRelease(_CFURLCacheCopyCacheDirectory([own _CFURLCache])) isEqualToString:dir.path]);
    NSURLRequest *request = [NSURLRequest requestWithURL:[NSURL URLWithString:@"http://example.com/none"]];
    printf("nothing cached: %d\n", CFURLCacheCopyResponseForRequest([own _CFURLCache], [request _CFURLRequest]) == NULL);
    [own removeAllCachedResponses];
    [[NSFileManager defaultManager] removeItemAtURL:dir error:NULL];
}

/* A storage in a file, named to another process as WebKit does; and the app's transport settings. */
static void
identity(NSURL *folder)
{
    CFTypeRef storage = CFHTTPCookieStorageCreateFromFile(NULL, (__bridge CFURLRef)[folder URLByAppendingPathComponent:@"Cookies.binarycookies"], NULL);
    CFDataRef name = CFHTTPCookieStorageCreateIdentifyingData(NULL, storage);
    CFTypeRef other = CFHTTPCookieStorageCreateFromIdentifyingData(NULL, name);
    NSHTTPCookieStorage *a = [[NSHTTPCookieStorage alloc] _initWithCFHTTPCookieStorage:storage],
                        *b = [[NSHTTPCookieStorage alloc] _initWithCFHTTPCookieStorage:other];
    [a setCookie:cookie(@"shared", @"finch.test", nil)];
    printf("named storage: %d %d %d, the other has %s\n", storage != NULL, name != NULL, other != NULL, names(b.cookies).UTF8String);
    CFDataRef context = _CFNetworkCopyATSContext();
    printf("ATS context: %d\n", context != NULL);
    CFRelease(context), CFRelease(name), CFRelease(storage), CFRelease(other);
}

static void
strict(NSURL *folder)
{
    NSURL *url = [NSURL URLWithString:@"https://finch.test/"];
    void (^show)(NSString *, _NSHSTSStorage *) = ^(NSString *label, _NSHSTSStorage *h) {
        printf("HSTS %s: [%s]", label.UTF8String, [[h.nonPreloadedHosts sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "].UTF8String);
        for (NSString *host in @[ @"finch.test", @"FINCH.test", @"finch.test.", @"a.finch.test", @"b.a.finch.test", @"xfinch.test" ])
            printf(" %d", [h shouldPromoteHostToHTTPS:host]);
        printf("\n");
    };
    for (NSString *header in @[ @"max-age=100", @"max-age=\"100\"", @"max-age=100; includeSubDomains", @"MAX-AGE = 100 ; INCLUDESUBDOMAINS", @"max-age=0",
                                @"max-age=-1", @"max-age", @"max-age=abc", @"max-age=100x", @"includeSubDomains", @"", @"max-age=100; preload",
                                @"max-age=100; max-age=0", @"max-age=100; includeSubDomains=1", @";max-age=100;", @"max-age=100, max-age=200",
                                @"max-age=99999999999999999999" ]) {
        _NSHSTSStorage *h = [[_NSHSTSStorage alloc] initInMemoryStore];
        [h handleSTSHeader:header forURL:url];
        show(header, h);
    }
    _NSHSTSStorage *h = [[_NSHSTSStorage alloc] initInMemoryStore];
    for (NSString *s in @[ @"https://127.0.0.1/", @"https://[::1]/", @"https://port.test:8443/" ])
        [h handleSTSHeader:@"max-age=100" forURL:[NSURL URLWithString:s]];
    [h handleSTSHeader:@"max-age=100;includeSubDomains" forURL:url];
    show(@"set", h);
    [h resetHSTSForHost:@"a.finch.test"];
    show(@"reset a subdomain", h);
    [h resetHSTSForHost:@"finch.test"];
    show(@"reset", h);
    [h handleSTSHeader:@"max-age=1" forURL:url];
    usleep(1500000);
    printf("HSTS expired: %d\n", [h shouldPromoteHostToHTTPS:@"finch.test"]);
    [h resetHSTSHostsSinceDate:[NSDate dateWithTimeIntervalSinceNow:60]];
    printf("HSTS since later: %lu\n", h.nonPreloadedHosts.count);
    [h resetHSTSHostsSinceDate:[NSDate dateWithTimeIntervalSinceNow:-60]];
    printf("HSTS since a minute ago: %lu\n", h.nonPreloadedHosts.count);
    h = [[_NSHSTSStorage alloc] initPersistentStoreWithURL:folder];
    [h handleSTSHeader:@"max-age=100" forURL:url];
    for (int i = 0; i < 200 && ![h.path checkResourceIsReachableAndReturnError:NULL]; i++)
        usleep(50000);
    show([NSString stringWithFormat:@"in %@, opened again", h.path.lastPathComponent], [[_NSHSTSStorage alloc] initPersistentStoreWithURL:folder]);
}

/* A copy, as every session takes one, has all that was set. */
static void
settings(void)
{
    NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    NSArray *flags = @[ @"allowsExpensiveNetworkAccess", @"allowsConstrainedNetworkAccess", @"requiresDNSSECValidation", @"waitsForConnectivity",
                        @"sessionSendsLaunchEvents", @"HTTPShouldUsePipelining", @"_shouldSkipPreferredClientCertificateLookup",
                        @"_preventsSystemHTTPProxyAuthentication", @"_requiresSecureHTTPSProxyConnection", @"_preventsAppSSO", @"_allowsHTTP3",
                        @"_usesNWLoader", @"_allowsHSTSWithUntrustedRootCertificate" ],
            *numbers = @[ @"networkServiceType", @"_timingDataOptions", @"_loggingPrivacyLevel", @"_connectionCacheNumPriorityLevels",
                          @"_connectionCacheNumFastLanes", @"_connectionCacheMinimumFastLanePriority" ],
            *texts = @[ @"sharedContainerIdentifier", @"_sourceApplicationBundleIdentifier", @"_sourceApplicationSecondaryIdentifier", @"_attributedBundleIdentifier" ];
    for (NSString *key in [[flags arrayByAddingObjectsFromArray:numbers] arrayByAddingObjectsFromArray:texts]) {
        id before = [c valueForKey:key];
        [c setValue:[flags containsObject:key] ? @(![before boolValue]) : [numbers containsObject:key] ? @2 : @"text" forKey:key];
        printf("%s: %s, copied %s\n", key.UTF8String, [before description].UTF8String ?: "none",
               [[[NSURLSession sessionWithConfiguration:c].configuration valueForKey:key] description].UTF8String);
    }
    c.connectionProxyDictionary = @{@"HTTPEnable" : @NO};
    c.TLSMinimumSupportedProtocolVersion = tls_protocol_version_TLSv13;
    NSURLSessionConfiguration *copy = [c copy];
    printf("proxies %lu, TLS %x to %x\n", copy.connectionProxyDictionary.count, copy.TLSMinimumSupportedProtocolVersion, copy.TLSMaximumSupportedProtocolVersion);
}

int
main(void)
{
    @autoreleasepool {
        printf("%s\n", [NSBundle bundleForClass:[NSURLRequest class]].bundlePath.UTF8String);
        CFTypeRef session = _CFURLStorageSessionCreate(NULL, CFSTR("org.finch.test.private"),
                                                       (__bridge CFDictionaryRef) @{(__bridge id)_kCFURLStorageSessionIsPrivate : @YES});
        cookies(session);
        requests(session);
        responses();
        caches(session);
        for (NSString *host in @[ @"com", @"co.uk", @"example.com", @"github.io", @"foo.github.io", @"localhost", @"ck", @"www.ck", @"foo.ck",
                                  @"a.foo.ck", @"COM", @".com", @"com.", @"no-such-tld", @"127.0.0.1", @"рф", @"xn--p1ai", @"" ])
            printf("top level %s: %d\n", host.UTF8String, _CFHostIsDomainTopLevel((__bridge CFStringRef)host));
        printf("limits:");
        for (int i = 0; i < 8; i++) {
            printf(" %ld", _CFNetworkHTTPConnectionCacheGetLimit(i));
            _CFNetworkHTTPConnectionCacheSetLimit(i, 3);
            printf(">%ld", _CFNetworkHTTPConnectionCacheGetLimit(i));
        }
        printf("\n%s %s %s %s %s\n", ((__bridge NSString *)_kCFURLStorageSessionIsPrivate).UTF8String,
               ((__bridge NSString *)_kCFURLCachePartitionKey).UTF8String, ((__bridge NSString *)_kCFURLConnectionPropertyShouldSniff).UTF8String,
               ((__bridge NSString *)_kCFStreamSocketSetNoDelay).UTF8String, NSURLAuthenticationMethodOAuth.UTF8String);
        CFRelease(session);
        char folder[] = "/tmp/finch-cfurl.XXXXXX";
        NSURL *url = [NSURL fileURLWithPath:@(mkdtemp(folder)) isDirectory:YES];
        identity(url);
        strict(url);
        settings();
        [[NSFileManager defaultManager] removeItemAtURL:url error:NULL];
    }
    return 0;
}
