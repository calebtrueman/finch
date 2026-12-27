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
@end

@interface NSURLCache (FinchPrivate)
- (NSURL *)_finchDirectory;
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

/* (Foundation's responses don't carry the server's trust; a challenge hands it over) */
CFDictionaryRef _CFURLResponseGetSSLCertificateContext(CFTypeRef response) { return NULL; }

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

/* Whether a host is known to want HTTPS alone. Finch keeps no HSTS store and ships no list, so it knows of none. */
Boolean _CFNetworkIsKnownHSTSHostWithSession(CFURLRef url, CFTypeRef session) { return false; }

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
