/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The C side of URL loading that WebKit is built on: requests, responses, caches, cookie storages and
 * the sessions that group them. The objects are Foundation's own (NSURLPrivate.m there), which is where
 * loading happens, so either side sees what the other changes.
 */
#include "CFNetworkInternal.h"
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

extern const CFStringRef _kCFURLStorageSessionIsPrivate;
extern BOOL _FinchHostIsPublicSuffix(NSString *host);

@interface NSURLRequest (FinchPrivate)
- (void)_setProperty:(id)value forKey:(NSString *)key;
- (id)_propertyForKey:(NSString *)key;
@end

@interface NSURLResponse (FinchPrivate)
- (void)_setMIMEType:(NSString *)type;
@end

@interface NSHTTPCookieStorage (FinchPrivate)
- (id)_initWithIdentifier:(NSString *)identifier private:(bool)isPrivate;
+ (NSHTTPCookieStorage *)_finchStorageWithFile:(NSString *)file;
- (NSString *)_finchFile;
@end

@interface NSURLCache (FinchPrivate)
- (NSURL *)_finchDirectory;
@end

@interface _NSHSTSStorage : NSObject
+ (_NSHSTSStorage *)sharedPersistentStore;
- (BOOL)shouldPromoteHostToHTTPS:(NSString *)host;
@end

/* MARK: - Requests */

#define REQUEST(r) ((NSMutableURLRequest *)(r))

CFTypeRef
CFURLRequestCreateMutableCopy(CFAllocatorRef allocator, CFTypeRef request)
{
    return (CFTypeRef)[(NSURLRequest *)request mutableCopy];
}

CFIndex
CFURLRequestGetRequestPriority(CFTypeRef request)
{
    NSNumber *priority = [REQUEST(request) _propertyForKey:@"_FinchRequestPriority"];
    return priority ? priority.integerValue : -1;
}

void
CFURLRequestSetRequestPriority(CFTypeRef request, CFIndex priority)
{
    [REQUEST(request) _setProperty:@(priority) forKey:@"_FinchRequestPriority"];
}

/* Whether to pipeline, and (not taken into account) whether only when the server is known to manage it. */
void
CFURLRequestSetShouldPipelineHTTP(CFTypeRef request, Boolean pipeline, Boolean safely)
{
    if ([(id)request isKindOfClass:[NSMutableURLRequest class]])
        REQUEST(request).HTTPShouldUsePipelining = pipeline;
}

void
CFURLRequestSetHTTPRequestBody(CFTypeRef request, CFDataRef body)
{
    if ([(id)request isKindOfClass:[NSMutableURLRequest class]])
        REQUEST(request).HTTPBody = (NSData *)body;
}

void
CFURLRequestSetHTTPRequestBodyStream(CFTypeRef request, CFReadStreamRef stream)
{
    if ([(id)request isKindOfClass:[NSMutableURLRequest class]])
        REQUEST(request).HTTPBodyStream = (NSInputStream *)stream;
}

void
_CFURLRequestSetProtocolProperty(CFTypeRef request, CFStringRef key, CFTypeRef value)
{
    [REQUEST(request) _setProperty:(id)value forKey:(NSString *)key];
}

/* MARK: - Responses */

CFURLRef CFURLResponseGetURL(CFTypeRef response) { return (CFURLRef)((NSURLResponse *)response).URL; }

CFStringRef
CFURLResponseGetMIMEType(CFTypeRef response)
{
    return (CFStringRef)(((NSURLResponse *)response).MIMEType ?: @"application/octet-stream");
}

void
CFURLResponseSetMIMEType(CFTypeRef response, CFStringRef type)
{
    [(NSURLResponse *)response _setMIMEType:(NSString *)type];
}

/* An HTTP response as a message, kept with it; NULL for any other. */
CFHTTPMessageRef
CFURLResponseGetHTTPResponse(CFTypeRef cf)
{
    static char key;
    NSHTTPURLResponse *response = (NSHTTPURLResponse *)cf;
    if (![response isKindOfClass:[NSHTTPURLResponse class]])
        return NULL;
    @synchronized(response) {
        CFHTTPMessageRef message = (CFHTTPMessageRef)objc_getAssociatedObject(response, &key);
        if (message)
            return message;
        message = CFHTTPMessageCreateResponse(NULL, response.statusCode, NULL, kCFHTTPVersion1_1);
        NSDictionary *fields = response.allHeaderFields;
        for (NSString *name in fields)
            CFHTTPMessageSetHeaderFieldValue(message, (CFStringRef)name, (CFStringRef)fields[name]);
        _CFHTTPMessageSetResponseURL(message, (CFURLRef)response.URL);
        objc_setAssociatedObject(response, &key, (id)message, OBJC_ASSOCIATION_RETAIN_NONATOMIC);
        CFRelease(message);
        return message;
    }
}

@interface NSHTTPURLResponse (FinchServerTrust)
- (SecTrustRef)_finchServerTrust;
@end

/* The server's certificates that a response of an https connection carries; NULL for any other. */
CFDictionaryRef
_CFURLResponseGetSSLCertificateContext(CFTypeRef cf)
{
    NSHTTPURLResponse *response = (NSHTTPURLResponse *)cf;
    SecTrustRef trust = [response isKindOfClass:[NSHTTPURLResponse class]] ? [response _finchServerTrust] : NULL;
    if (!trust)
        return NULL;
    return (CFDictionaryRef)[NSDictionary dictionaryWithObject:(id)trust forKey:(NSString *)kCFStreamPropertySSLPeerTrust];
}

/* MARK: - Caches */

CFTypeRef CFURLCacheCopySharedURLCache(void) { return CFRetain((CFTypeRef)[NSURLCache sharedURLCache]); }
CFIndex CFURLCacheMemoryCapacity(CFTypeRef cache) { return (CFIndex)((NSURLCache *)cache).memoryCapacity; }
void CFURLCacheSetMemoryCapacity(CFTypeRef cache, CFIndex size) { ((NSURLCache *)cache).memoryCapacity = (NSUInteger)size; }
void CFURLCacheSetDiskCapacity(CFTypeRef cache, CFIndex size) { ((NSURLCache *)cache).diskCapacity = (NSUInteger)size; }

CFTypeRef
CFURLCacheCopyResponseForRequest(CFTypeRef cache, CFTypeRef request)
{
    return (CFTypeRef)[[(NSURLCache *)cache cachedResponseForRequest:(NSURLRequest *)request] retain];
}

CFStringRef _CFURLCacheCopyCacheDirectory(CFTypeRef cache) { return (CFStringRef)[[(NSURLCache *)cache _finchDirectory].path copy]; }

/* Finch's cache reads its files instead of mapping them: no response's data is ever a mapped file, now or later. */
CFDataRef _CFCachedURLResponseGetMemMappedData(CFTypeRef response) { return NULL; }
void _CFCachedURLResponseSetBecameFileBackedCallBackBlock(CFTypeRef response, void (^block)(CFTypeRef), dispatch_queue_t queue) {}

/* MARK: - Cookies */

#define STORAGE(s) ((NSHTTPCookieStorage *)(s))

CFTypeRef _CFHTTPCookieStorageGetDefault(CFAllocatorRef allocator) { return (CFTypeRef)[NSHTTPCookieStorage sharedHTTPCookieStorage]; }
CFArrayRef CFHTTPCookieStorageCopyCookies(CFTypeRef storage) { return (CFArrayRef)[STORAGE(storage).cookies copy]; }
void CFHTTPCookieStorageDeleteCookie(CFTypeRef storage, CFTypeRef cookie) { [STORAGE(storage) deleteCookie:(NSHTTPCookie *)cookie]; }

/*
 * The app's transport security settings (its Info.plist's NSAppTransportSecurity), which WebKit hands to its
 * network process. Finch's URL loading doesn't enforce them yet, in the app or anywhere else: they are only kept.
 */
static CFDataRef ats_context;

CFDataRef
_CFNetworkCopyATSContext(void)
{
    @synchronized([NSHTTPCookieStorage class]) {
        if (!ats_context) {
            NSDictionary *settings = [[NSBundle mainBundle] objectForInfoDictionaryKey:@"NSAppTransportSecurity"];
            ats_context = (CFDataRef)[[NSPropertyListSerialization dataWithPropertyList:[settings isKindOfClass:[NSDictionary class]] ? settings : @{}
                                                                                 format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL] retain];
        }
        return ats_context ? (CFDataRef)CFRetain(ats_context) : NULL;
    }
}

/* The keychain calls URL loading makes, for a process that may not make them itself (WebKit's network process hands them
   to the app). Finch's URL loading makes none: it asks its delegate for credentials and keeps those it is given in
   memory. So there is nothing to replace, and the functions are not kept. */
struct _CFNFrameworksStubs {
    CFIndex version;
    OSStatus (*SecItem_stub_CopyMatching)(CFDictionaryRef query, CFTypeRef *result);
    OSStatus (*SecItem_stub_Add)(CFDictionaryRef attributes, CFTypeRef *result);
    OSStatus (*SecItem_stub_Update)(CFDictionaryRef query, CFDictionaryRef attributesToUpdate);
    OSStatus (*SecItem_stub_Delete)(CFDictionaryRef query);
};
CF_EXPORT void _CFURLConnectionSetFrameworkStubs(const struct _CFNFrameworksStubs *stubs);
void _CFURLConnectionSetFrameworkStubs(const struct _CFNFrameworksStubs *stubs) { }

Boolean
_CFNetworkSetATSContext(CFDataRef context)
{
    if (!context || CFGetTypeID(context) != CFDataGetTypeID())
        return false;
    @synchronized([NSHTTPCookieStorage class]) {
        CFDataRef old = ats_context;
        ats_context = CFDataCreateCopy(NULL, context);
        if (old)
            CFRelease(old);
    }
    return true;
}

/* A storage kept in a file. The third argument, headers for the store's own requests, has no use without a server. */
CFTypeRef
CFHTTPCookieStorageCreateFromFile(CFAllocatorRef allocator, CFURLRef file, CFTypeRef headers)
{
    NSURL *url = (NSURL *)file;
    return url.isFileURL ? (CFTypeRef)[[NSHTTPCookieStorage _finchStorageWithFile:url.path] retain] : NULL;
}

/* What names a storage to another process, which opens the same file. One that is only in memory has no name. */
static NSString *const FinchCookieFile = @"org.finch.cookie-storage.file";

CFDataRef
CFHTTPCookieStorageCreateIdentifyingData(CFAllocatorRef allocator, CFTypeRef storage)
{
    NSString *file = storage ? [STORAGE(storage) _finchFile] : nil;
    if (!file)
        return NULL;
    return (CFDataRef)[[NSPropertyListSerialization dataWithPropertyList:@{FinchCookieFile : file} format:NSPropertyListBinaryFormat_v1_0
                                                                 options:0 error:NULL] retain];
}

CFTypeRef
CFHTTPCookieStorageCreateFromIdentifyingData(CFAllocatorRef allocator, CFDataRef data)
{
    id plist = data ? [NSPropertyListSerialization propertyListWithData:(NSData *)data options:0 format:NULL error:NULL] : nil;
    NSString *file = [plist isKindOfClass:[NSDictionary class]] ? plist[FinchCookieFile] : nil;
    return [file isKindOfClass:[NSString class]] ? (CFTypeRef)[[NSHTTPCookieStorage _finchStorageWithFile:file] retain] : NULL;
}

/* (watchers are told on their own queue: no run loop has to turn for a storage) */
void CFHTTPCookieStorageScheduleWithRunLoop(CFTypeRef storage, CFRunLoopRef loop, CFStringRef mode) { }

int CFHTTPCookieStorageGetCookieAcceptPolicy(CFTypeRef storage) { return (int)STORAGE(storage).cookieAcceptPolicy; }

void
CFHTTPCookieStorageSetCookieAcceptPolicy(CFTypeRef storage, int policy)
{
    if (policy >= 0 && policy <= 3)
        STORAGE(storage).cookieAcceptPolicy = (NSHTTPCookieAcceptPolicy)policy;
}

void
CFHTTPCookieStorageDeleteAllCookies(CFTypeRef storage)
{
    for (NSHTTPCookie *cookie in STORAGE(storage).cookies)
        [STORAGE(storage) deleteCookie:cookie];
}

Boolean _CFHostIsDomainTopLevel(CFStringRef domain) { return domain && _FinchHostIsPublicSuffix((NSString *)domain); }

/* MARK: - Storage sessions */

/* A cookie storage and a cache under a name: in memory alone when private. Without a name, and not private, the
   process's own. */
@interface FinchURLStorageSession : NSObject {
@public
    NSString *identifier;
    BOOL isPrivate, cacheless;
    NSHTTPCookieStorage *cookies;
    NSURLCache *cache;
}
@end

@implementation FinchURLStorageSession

- (void)dealloc
{
    [identifier release];
    [cookies release];
    [cache release];
    [super dealloc];
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"<CFURLStorageSession %p>{ private: %d ident: %@ }", self, isPrivate, identifier];
}

@end

CFTypeRef
_CFURLStorageSessionCreate(CFAllocatorRef allocator, CFStringRef identifier, CFDictionaryRef properties)
{
    FinchURLStorageSession *s = [FinchURLStorageSession new];
    s->identifier = [(NSString *)identifier copy];
    s->isPrivate = [((NSDictionary *)properties)[(NSString *)_kCFURLStorageSessionIsPrivate] boolValue];
    return (CFTypeRef)s;
}

CFTypeRef
_CFURLStorageSessionCopyCookieStorage(CFAllocatorRef allocator, CFTypeRef session)
{
    FinchURLStorageSession *s = (FinchURLStorageSession *)session;
    @synchronized(s) {
        if (!s->cookies)
            s->cookies = s->identifier || s->isPrivate
                             ? [[NSHTTPCookieStorage alloc] _initWithIdentifier:s->identifier private:s->isPrivate]
                             : [[NSHTTPCookieStorage sharedHTTPCookieStorage] retain];
        return CFRetain((CFTypeRef)s->cookies);
    }
}

CFTypeRef
_CFURLStorageSessionCopyCache(CFAllocatorRef allocator, CFTypeRef session)
{
    FinchURLStorageSession *s = (FinchURLStorageSession *)session;
    @synchronized(s) {
        if (!s->cache && !s->identifier && !s->isPrivate)
            s->cache = [[NSURLCache sharedURLCache] retain];
        if (!s->cache) {
            NSURL *directory = nil;
            if (!s->isPrivate && [s->identifier rangeOfString:@"/"].location == NSNotFound) {
                NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
                NSString *program = [NSBundle mainBundle].bundleIdentifier ?: [NSProcessInfo processInfo].processName;
                directory = [NSURL fileURLWithPathComponents:@[ caches, program, s->identifier ]];
            }
            s->cache = [[NSURLCache alloc] initWithMemoryCapacity:s->cacheless ? 0 : 4 << 20
                                                     diskCapacity:directory && !s->cacheless ? 20 << 20 : 0
                                                     directoryURL:directory];
        }
        return CFRetain((CFTypeRef)s->cache);
    }
}

/* The session stops caching: its cache is there but holds nothing. */
void
_CFURLStorageSessionDisableCache(CFTypeRef session)
{
    FinchURLStorageSession *s = (FinchURLStorageSession *)session;
    @synchronized(s) {
        s->cacheless = YES;
        if (s->cache != [NSURLCache sharedURLCache])
            s->cache.memoryCapacity = s->cache.diskCapacity = 0;
    }
}

void
_CFURLRequestSetStorageSession(CFTypeRef request, CFTypeRef session)
{
    CFTypeRef cookies = session ? _CFURLStorageSessionCopyCookieStorage(NULL, session) : NULL;
    CFTypeRef cache = session ? _CFURLStorageSessionCopyCache(NULL, session) : NULL;
    [REQUEST(request) _setProperty:(id)cookies forKey:@"_FinchCookieStorage"];
    [REQUEST(request) _setProperty:(id)cache forKey:@"_FinchURLCache"];
    if (cookies)
        CFRelease(cookies);
    if (cache)
        CFRelease(cache);
}

/* Whether a host is known to want HTTPS alone. A storage session has no HSTS store of its own: the app's is asked. */
Boolean
_CFNetworkIsKnownHSTSHostWithSession(CFURLRef url, CFTypeRef session)
{
    return [[_NSHSTSStorage sharedPersistentStore] shouldPromoteHostToHTTPS:((NSURL *)url).host];
}

/* MARK: - Connections */

/* The limits of the process's HTTP connections (per host, priority levels, ...), as Apple's start. They are what was
   asked for: Foundation's loading keeps to its own. */
static _Atomic(CFIndex) limits[] = {6, 4, 2, 4, 0, 1, 30};

/* (7 is another name for 5) */
static int limit_index(int which) { return which == 7 ? 5 : which; }

CFIndex
_CFNetworkHTTPConnectionCacheGetLimit(int which)
{
    which = limit_index(which);
    return which >= 0 && which < (int)(sizeof limits / sizeof *limits) ? limits[which] : 0;
}

void
_CFNetworkHTTPConnectionCacheSetLimit(int which, CFIndex limit)
{
    which = limit_index(which);
    if (which >= 0 && which < (int)(sizeof limits / sizeof *limits) && which != 4)
        limits[which] = limit;
}
