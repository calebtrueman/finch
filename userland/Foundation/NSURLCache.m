/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSURLCache and NSCachedURLResponse, and NSURLProtocol with its client, and the path a
 * session's task loads by through them (NSURLSession.m calls _FinchURLLoad).
 *
 * The cache keeps responses by URL and, when the request names one, by partition: what one site's
 * pages loaded isn't told to another's. It keeps them in memory and, unless a response is memory-only,
 * on disk under its directory, a file each. Capacities are honoured by dropping the oldest entries.
 * docs/design/FOUNDATION.md says how a file is laid out, and what several processes may do at once.
 *
 * HTTP's own caching (RFC 9111) is asked for each request of a load, redirects included, by
 * NSURLSession.m: _FinchCacheLook says whether a kept response answers, has to be asked about
 * (If-None-Match, If-Modified-Since), or doesn't count; _FinchCacheKeep keeps a new one;
 * _FinchCacheRenewed joins a 304 with what it speaks of. This is a private cache: an answer marked
 * private, or to a request with a password, is kept, as on macOS.
 *
 * A request goes first to the first protocol class (the configuration's, then those registered)
 * that takes it, run to completion, its redirects followed; failing that, to Finch's own loading.
 * A custom protocol is always asked (it keeps its own cache), as with Apple's, unless the policy
 * prefers the cache.
 */
#import <Foundation/Foundation.h>
#include <CommonCrypto/CommonDigest.h>
#include <dirent.h>
#include <math.h>
#include <sys/stat.h>
#include <time.h>
#include <xlocale.h>

/* --- request properties (kept on NSURLRequest, NSURLSession.m) --- */

@interface NSURLRequest (FinchProperties)
- (id)_finchPropertyForKey:(NSString *)key;
- (void)_finchSetProperty:(id)value forKey:(NSString *)key;
- (void)_finchRemovePropertyForKey:(NSString *)key;
@end

@interface NSURLResponse (Finch)
- (void)_finchSetMIMEType:(NSString *)type;
- (void)_finchSetExpectedContentLength:(long long)length;
@end

/* --- NSCachedURLResponse --- */

@implementation NSCachedURLResponse {
    NSURLResponse *_response;
    NSData *_data;
    NSDictionary *_userInfo;
    NSURLCacheStoragePolicy _policy;
@public
    NSDate *_kept;       /* when the cache took it */
    NSDictionary *_vary; /* the request's headers that its Vary names, in small letters */
}

+ (BOOL)supportsSecureCoding { return YES; }

- (instancetype)initWithResponse:(NSURLResponse *)response data:(NSData *)data
{
    return [self initWithResponse:response data:data userInfo:nil storagePolicy:NSURLCacheStorageAllowed];
}

- (instancetype)initWithResponse:(NSURLResponse *)response data:(NSData *)data userInfo:(NSDictionary *)userInfo
                   storagePolicy:(NSURLCacheStoragePolicy)storagePolicy
{
    if ((self = [super init])) {
        _response = [response copy];
        _data = [data copy];
        _userInfo = [userInfo copy];
        _policy = storagePolicy;
    }
    return self;
}

- (void)dealloc
{
    [_response release];
    [_data release];
    [_userInfo release];
    [_kept release];
    [_vary release];
    [super dealloc];
}

- (NSURLResponse *)response { return _response; }
- (NSData *)data { return _data; }
- (NSDictionary *)userInfo { return _userInfo; }
- (NSURLCacheStoragePolicy)storagePolicy { return _policy; }
- (id)copyWithZone:(NSZone *)zone { return [self retain]; }

- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeObject:_response forKey:@"response"];
    [coder encodeObject:_data forKey:@"data"];
    [coder encodeObject:_userInfo forKey:@"userInfo"];
    [coder encodeInteger:(NSInteger)_policy forKey:@"storagePolicy"];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    NSSet *plist = [NSSet setWithObjects:[NSDictionary class], [NSArray class], [NSString class], [NSNumber class], [NSData class],
                          [NSDate class], nil];
    return [self initWithResponse:[coder decodeObjectOfClass:[NSURLResponse class] forKey:@"response"]
                             data:[coder decodeObjectOfClass:[NSData class] forKey:@"data"]
                         userInfo:[coder decodeObjectOfClasses:plist forKey:@"userInfo"]
                    storagePolicy:(NSURLCacheStoragePolicy)[coder decodeIntegerForKey:@"storagePolicy"]];
}

@end

/* --- NSURLCache --- */

@implementation NSURLCache {
    NSUInteger _memoryCapacity, _diskCapacity;
    NSURL *_directory;
    NSMutableDictionary<NSString *, NSCachedURLResponse *> *_memory;
    NSMutableArray<NSString *> *_order; /* (oldest first) */
    BOOL _swept;           /* the directory was looked at */
    NSUInteger _diskUsed;  /* at least what this process wrote since; the directory is counted when it's too much */
}

static NSURLCache *shared_cache;

+ (NSURLCache *)sharedURLCache
{
    @synchronized(self) {
        if (!shared_cache) {
            NSString *caches = NSSearchPathForDirectoriesInDomains(NSCachesDirectory, NSUserDomainMask, YES).firstObject;
            NSString *name = [[NSBundle mainBundle] bundleIdentifier] ?: [[NSProcessInfo processInfo] processName];
            NSURL *dir = caches ? [NSURL fileURLWithPath:[[caches stringByAppendingPathComponent:name] stringByAppendingPathComponent:@"Cache.db"]]
                                : nil;
            shared_cache = [[NSURLCache alloc] initWithMemoryCapacity:4 << 20 diskCapacity:20 << 20 directoryURL:dir];
        }
        return [[shared_cache retain] autorelease];
    }
}

+ (void)setSharedURLCache:(NSURLCache *)cache
{
    @synchronized(self) {
        [shared_cache autorelease];
        shared_cache = [cache retain];
    }
}

- (instancetype)init
{
    return [self initWithMemoryCapacity:4 << 20 diskCapacity:20 << 20 directoryURL:nil];
}

- (instancetype)initWithMemoryCapacity:(NSUInteger)memoryCapacity diskCapacity:(NSUInteger)diskCapacity diskPath:(NSString *)path
{
    if (diskCapacity && diskCapacity < (20 << 20))
        diskCapacity = 20 << 20;
    return [self initWithMemoryCapacity:memoryCapacity diskCapacity:diskCapacity directoryURL:path ? [NSURL fileURLWithPath:path] : nil];
}

- (instancetype)initWithMemoryCapacity:(NSUInteger)memoryCapacity diskCapacity:(NSUInteger)diskCapacity directoryURL:(NSURL *)directoryURL
{
    if ((self = [super init])) {
        _memoryCapacity = memoryCapacity;
        _diskCapacity = diskCapacity;
        _directory = [directoryURL copy];
        _memory = [NSMutableDictionary new];
        _order = [NSMutableArray new];
    }
    return self;
}

- (void)dealloc
{
    [_directory release];
    [_memory release];
    [_order release];
    [super dealloc];
}

- (NSURL *)_finchDirectory { return _directory; }
- (NSUInteger)memoryCapacity { return _memoryCapacity; }
- (void)setMemoryCapacity:(NSUInteger)c { @synchronized(self) { _memoryCapacity = c; [self _trim]; } }
- (NSUInteger)diskCapacity { return _diskCapacity; }
- (void)setDiskCapacity:(NSUInteger)c { _diskCapacity = c; }

static NSString *
cache_key(NSURLRequest *request)
{
    NSString *url = request.URL.absoluteString;
    NSRange fragment = [url rangeOfString:@"#"];
    if (fragment.length)
        url = [url substringToIndex:fragment.location];
    NSString *partition = [request _finchPropertyForKey:@"_kCFURLCachePartitionKey"];
    /* (no URL has a line's end in it) */
    return url && [partition isKindOfClass:[NSString class]] && partition.length ? [NSString stringWithFormat:@"%@\n%@", url, partition] : url;
}

/* A header's directives: name, or name=value, perhaps quoted, between commas. Nil: not there; empty: without a value. */
static NSString *
directive(NSString *header, NSString *name)
{
    for (NSString *part in [header componentsSeparatedByString:@","]) {
        NSRange equals = [part rangeOfString:@"="];
        NSCharacterSet *space = [NSCharacterSet whitespaceCharacterSet];
        NSString *said = [equals.length ? [part substringToIndex:equals.location] : part stringByTrimmingCharactersInSet:space];
        if ([said caseInsensitiveCompare:name] == NSOrderedSame)
            return equals.length ? [[part substringFromIndex:NSMaxRange(equals)]
                                       stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \t\""]] : @"";
    }
    return nil;
}

/* The request's headers a response's answer depends on. Nil when no request will do ("*"). */
static NSDictionary *
varying(NSURLResponse *response, NSURLRequest *request)
{
    NSMutableDictionary *said = [NSMutableDictionary dictionary];
    if (![response isKindOfClass:[NSHTTPURLResponse class]])
        return said;
    for (NSString *part in [[(NSHTTPURLResponse *)response valueForHTTPHeaderField:@"Vary"] componentsSeparatedByString:@","]) {
        NSString *name = [part stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]].lowercaseString;
        if ([name isEqualToString:@"*"])
            return nil;
        if (name.length)
            said[name] = [request valueForHTTPHeaderField:name] ?: @"";
    }
    return said;
}

static NSUInteger
cost(NSCachedURLResponse *r)
{
    return r.data.length + 256;
}

- (NSUInteger)currentMemoryUsage
{
    @synchronized(self) {
        NSUInteger n = 0;
        for (NSCachedURLResponse *r in _memory.allValues)
            n += cost(r);
        return n;
    }
}

/* An entry's file: MAGIC, the SHA-256 of the rest, and an archive of the key and the response. */
static const char MAGIC[16] = "FinchURLCache 2";
enum { ENTRY_HEAD = sizeof MAGIC + CC_SHA256_DIGEST_LENGTH };

static BOOL
hexadecimal(NSString *name, NSUInteger length)
{
    return name.length == length && ![name rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789abcdef"].invertedSet].length;
}

/* The folder's entries, and what a process that ended while writing left behind. */
- (NSArray<NSString *> *)_entries
{
    NSMutableArray *found = [NSMutableArray array];
    for (NSString *f in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:_directory.path error:NULL])
        if (([f.pathExtension isEqualToString:@"entry"] && hexadecimal(f.stringByDeletingPathExtension, 64)) || [f hasPrefix:@".entry."])
            [found addObject:[_directory.path stringByAppendingPathComponent:f]];
    return found;
}

- (NSString *)_fileFor:(NSString *)key
{
    if (!_directory || !_diskCapacity || !key)
        return nil;
    @synchronized(self) {
        /* Files of the format before this one may hold what was never to be kept: they go unread. */
        if (!_swept)
            for (NSString *f in [[NSFileManager defaultManager] contentsOfDirectoryAtPath:_directory.path error:NULL])
                if ([f.pathExtension isEqualToString:@"cache"] && hexadecimal(f.stringByDeletingPathExtension, 16))
                    unlink([_directory.path stringByAppendingPathComponent:f].fileSystemRepresentation);
        if (!_swept)
            _diskUsed = [self currentDiskUsage];
        _swept = YES;
    }
    NSData *name = [key dataUsingEncoding:NSUTF8StringEncoding];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(name.bytes, (CC_LONG)name.length, digest);
    char hex[2 * sizeof digest + 1];
    for (size_t i = 0; i < sizeof digest; i++)
        snprintf(hex + 2 * i, 3, "%02x", digest[i]);
    return [_directory.path stringByAppendingPathComponent:[NSString stringWithFormat:@"%s.entry", hex]];
}

- (NSUInteger)currentDiskUsage
{
    NSUInteger n = 0;
    struct stat st;
    if (_directory)
        for (NSString *f in [self _entries])
            if (!lstat(f.fileSystemRepresentation, &st))
                n += (NSUInteger)st.st_size;
    return n;
}

/* Drops the oldest files until a tenth is free, once more is used than allowed. Other processes may be writing to the
   folder, or doing the same: a file that is gone is as good as dropped. */
- (void)_trimDisk
{
    NSMutableArray *files = [NSMutableArray array];
    NSUInteger used = 0;
    time_t now = time(NULL);
    for (NSString *f in [self _entries]) {
        struct stat st;
        if (lstat(f.fileSystemRepresentation, &st))
            continue;
        if ([f.lastPathComponent hasPrefix:@".entry."]) {
            if (st.st_mtime < now - 3600)
                unlink(f.fileSystemRepresentation);
            continue;
        }
        used += (NSUInteger)st.st_size;
        [files addObject:@[ @(st.st_mtimespec.tv_sec + st.st_mtimespec.tv_nsec / 1e9), f, @(st.st_size) ]];
    }
    [files sortUsingComparator:^(NSArray *a, NSArray *b) { return [a[0] compare:b[0]]; }];
    for (NSArray *f in files) {
        if (used <= _diskCapacity - _diskCapacity / 10)
            break;
        unlink([f[1] fileSystemRepresentation]);
        used -= [f[2] unsignedIntegerValue];
    }
    _diskUsed = used;
}

/* Written beside its place and moved there: whoever reads finds the old file or the new one, whole. */
- (void)_write:(NSCachedURLResponse *)r key:(NSString *)key to:(NSString *)file
{
    NSKeyedArchiver *a = [[[NSKeyedArchiver alloc] initRequiringSecureCoding:YES] autorelease];
    @try {
        [a encodeObject:key forKey:@"key"];
        [a encodeObject:r forKey:NSKeyedArchiveRootObjectKey];
        [a encodeObject:r->_kept forKey:@"kept"];
        [a encodeObject:r->_vary forKey:@"vary"];
        [a finishEncoding];
    } @catch (NSException *e) { /* (something of the app's that can't be archived) */
        return;
    }
    NSData *body = a.encodedData;
    if (!body.length || body.length + ENTRY_HEAD > _diskCapacity)
        return;
    NSMutableData *all = [NSMutableData dataWithBytes:MAGIC length:sizeof MAGIC];
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(body.bytes, (CC_LONG)body.length, digest);
    [all appendBytes:digest length:sizeof digest];
    [all appendData:body];
    [[NSFileManager defaultManager] createDirectoryAtPath:_directory.path withIntermediateDirectories:YES
                                               attributes:@{NSFilePosixPermissions : @0700} error:NULL];
    char *beside = strdup([_directory.path stringByAppendingPathComponent:@".entry.XXXXXXXX"].fileSystemRepresentation);
    int fd = mkstemp(beside); /* (its owner's alone) */
    if (fd >= 0) {
        const char *p = all.bytes;
        size_t left = all.length;
        for (ssize_t w; left && (w = write(fd, p, left)) > 0; p += w)
            left -= (size_t)w;
        close(fd);
        if (left || rename(beside, file.fileSystemRepresentation))
            unlink(beside);
    }
    free(beside);
    @synchronized(self) {
        _diskUsed += all.length;
        if (_diskUsed > _diskCapacity)
            [self _trimDisk];
    }
}

/* What a file holds for the key. One that was changed, cut short or is of another format goes. */
- (NSCachedURLResponse *)_read:(NSString *)file key:(NSString *)key
{
    NSData *all = [NSData dataWithContentsOfFile:file];
    if (!all)
        return nil;
    NSCachedURLResponse *r = nil;
    const uint8_t *p = all.bytes;
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    if (all.length > ENTRY_HEAD && !memcmp(p, MAGIC, sizeof MAGIC)) {
        CC_SHA256(p + ENTRY_HEAD, (CC_LONG)(all.length - ENTRY_HEAD), digest);
        if (!memcmp(p + sizeof MAGIC, digest, sizeof digest)) {
            NSKeyedUnarchiver *u = [[[NSKeyedUnarchiver alloc] initForReadingFromData:[all subdataWithRange:NSMakeRange(ENTRY_HEAD, all.length - ENTRY_HEAD)]
                                                                                 error:NULL] autorelease];
            u.decodingFailurePolicy = NSDecodingFailurePolicySetErrorAndReturn;
            @try {
                NSString *stored = [u decodeObjectOfClass:[NSString class] forKey:@"key"];
                r = [stored isEqualToString:key] ? [u decodeObjectOfClass:[NSCachedURLResponse class] forKey:NSKeyedArchiveRootObjectKey] : nil;
                if (r) {
                    r->_kept = [[u decodeObjectOfClass:[NSDate class] forKey:@"kept"] retain];
                    r->_vary = [[u decodeObjectOfClasses:[NSSet setWithObjects:[NSDictionary class], [NSString class], nil] forKey:@"vary"] copy];
                }
            } @catch (NSException *e) {
                r = nil;
            }
        }
    }
    if (!r.response || !r.data || !r->_kept) {
        unlink(file.fileSystemRepresentation);
        return nil;
    }
    return r;
}

/* Drops the oldest entries until memory use fits. */
- (void)_trim
{
    NSUInteger used = 0;
    for (NSCachedURLResponse *r in _memory.allValues)
        used += cost(r);
    while (used > _memoryCapacity && _order.count) {
        NSString *oldest = _order.firstObject;
        used -= cost(_memory[oldest]);
        [_memory removeObjectForKey:oldest];
        [_order removeObjectAtIndex:0];
    }
}

- (NSCachedURLResponse *)cachedResponseForRequest:(NSURLRequest *)request
{
    NSString *key = cache_key(request);
    if (!key)
        return nil;
    @synchronized(self) {
        NSCachedURLResponse *r = _memory[key];
        if (r)
            return [[r retain] autorelease];
    }
    NSString *file = [self _fileFor:key];
    return file ? [self _read:file key:key] : nil;
}

- (void)storeCachedResponse:(NSCachedURLResponse *)cachedResponse forRequest:(NSURLRequest *)request
{
    NSString *key = cache_key(request);
    if (!key || !cachedResponse || cachedResponse.storagePolicy == NSURLCacheStorageNotAllowed)
        return;
    NSCachedURLResponse *entry = [[[NSCachedURLResponse alloc] initWithResponse:cachedResponse.response data:cachedResponse.data
                                                                       userInfo:cachedResponse.userInfo
                                                                  storagePolicy:cachedResponse.storagePolicy] autorelease];
    entry->_kept = [NSDate new];
    entry->_vary = [varying(entry.response, request) copy];
    @synchronized(self) {
        [_memory removeObjectForKey:key];
        [_order removeObject:key];
        if (cost(entry) <= _memoryCapacity) {
            [_order addObject:key];
            _memory[key] = entry;
            [self _trim];
        }
    }
    NSString *file = [self _fileFor:key];
    if (file)
        unlink(file.fileSystemRepresentation);
    if (file && entry.storagePolicy == NSURLCacheStorageAllowed && entry.data.length < _diskCapacity)
        [self _write:entry key:key to:file];
}

- (void)removeCachedResponseForRequest:(NSURLRequest *)request
{
    NSString *key = cache_key(request);
    if (!key)
        return;
    @synchronized(self) {
        [_memory removeObjectForKey:key];
        [_order removeObject:key];
    }
    NSString *file = [self _fileFor:key];
    if (file)
        [[NSFileManager defaultManager] removeItemAtPath:file error:NULL];
}

- (void)removeAllCachedResponses
{
    @synchronized(self) {
        [_memory removeAllObjects];
        [_order removeAllObjects];
    }
    if (_directory)
        for (NSString *f in [self _entries])
            unlink(f.fileSystemRepresentation);
}

- (void)removeCachedResponsesSinceDate:(NSDate *)date
{
    @synchronized(self) {
        for (NSString *key in _memory.allKeys)
            if ([_memory[key]->_kept compare:date] != NSOrderedAscending) {
                [_memory removeObjectForKey:key];
                [_order removeObject:key];
            }
    }
    struct stat st;
    if (_directory)
        for (NSString *f in [self _entries])
            if (!lstat(f.fileSystemRepresentation, &st) && st.st_mtimespec.tv_sec + st.st_mtimespec.tv_nsec / 1e9 >= date.timeIntervalSince1970)
                unlink(f.fileSystemRepresentation);
}

- (void)storeCachedResponse:(NSCachedURLResponse *)cachedResponse forDataTask:(NSURLSessionDataTask *)dataTask
{
    [self storeCachedResponse:cachedResponse forRequest:dataTask.currentRequest];
}

- (void)getCachedResponseForDataTask:(NSURLSessionDataTask *)dataTask completionHandler:(void (^)(NSCachedURLResponse *))completionHandler
{
    completionHandler([self cachedResponseForRequest:dataTask.currentRequest]);
}

- (void)removeCachedResponseForDataTask:(NSURLSessionDataTask *)dataTask
{
    [self removeCachedResponseForRequest:dataTask.currentRequest];
}

@end

/* --- NSURLProtocol --- */

static NSMutableArray<Class> *registered_protocols;

@implementation NSURLProtocol {
    NSURLRequest *_request;
    NSCachedURLResponse *_cachedResponse;
    id<NSURLProtocolClient> _client;
    NSURLSessionTask *_task;
}

+ (BOOL)registerClass:(Class)protocolClass
{
    if (![protocolClass isSubclassOfClass:[NSURLProtocol class]])
        return NO;
    @synchronized([NSURLProtocol class]) {
        if (!registered_protocols)
            registered_protocols = [NSMutableArray new];
        [registered_protocols removeObject:protocolClass];
        [registered_protocols insertObject:protocolClass atIndex:0]; /* (the last registered is asked first) */
    }
    return YES;
}

+ (void)unregisterClass:(Class)protocolClass
{
    @synchronized([NSURLProtocol class]) {
        [registered_protocols removeObject:protocolClass];
    }
}

+ (NSArray<Class> *)_finchRegisteredClasses
{
    @synchronized([NSURLProtocol class]) {
        return registered_protocols ? [[registered_protocols copy] autorelease] : @[];
    }
}

+ (BOOL)canInitWithRequest:(NSURLRequest *)request
{
    return NO;
}

+ (BOOL)canInitWithTask:(NSURLSessionTask *)task
{
    return [self canInitWithRequest:task.currentRequest];
}

+ (NSURLRequest *)canonicalRequestForRequest:(NSURLRequest *)request
{
    return request;
}

+ (BOOL)requestIsCacheEquivalent:(NSURLRequest *)a toRequest:(NSURLRequest *)b
{
    return [[self canonicalRequestForRequest:a] isEqual:[self canonicalRequestForRequest:b]];
}

+ (id)propertyForKey:(NSString *)key inRequest:(NSURLRequest *)request
{
    return [request _finchPropertyForKey:key];
}

+ (void)setProperty:(id)value forKey:(NSString *)key inRequest:(NSMutableURLRequest *)request
{
    [request _finchSetProperty:value forKey:key];
}

+ (void)removePropertyForKey:(NSString *)key inRequest:(NSMutableURLRequest *)request
{
    [request _finchRemovePropertyForKey:key];
}

- (instancetype)initWithRequest:(NSURLRequest *)request cachedResponse:(NSCachedURLResponse *)cachedResponse
                         client:(id<NSURLProtocolClient>)client
{
    if ((self = [super init])) {
        _request = [request copy];
        _cachedResponse = [cachedResponse retain];
        _client = [(id)client retain];
    }
    return self;
}

- (instancetype)initWithTask:(NSURLSessionTask *)task cachedResponse:(NSCachedURLResponse *)cachedResponse
                      client:(id<NSURLProtocolClient>)client
{
    if ((self = [self initWithRequest:task.currentRequest cachedResponse:cachedResponse client:client]))
        _task = [task retain];
    return self;
}

- (void)dealloc
{
    [_request release];
    [_cachedResponse release];
    [(id)_client release];
    [_task release];
    [super dealloc];
}

- (NSURLRequest *)request { return _request; }
- (NSCachedURLResponse *)cachedResponse { return _cachedResponse; }
- (id<NSURLProtocolClient>)client { return _client; }
- (NSURLSessionTask *)task { return _task; }

- (void)startLoading
{
    [NSException raise:NSInternalInconsistencyException format:@"-[NSURLProtocol startLoading] must be implemented by a subclass"];
}

- (void)stopLoading
{
}

@end

/* --- loading through protocols and the cache --- */

/* Collects what a protocol hands its client. */
@interface FinchProtocolClient : NSObject <NSURLProtocolClient> {
@public
    NSURLResponse *response;
    NSMutableData *data;
    NSError *error;
    NSURLRequest *redirect;
    NSURLCacheStoragePolicy policy;
    BOOL finished;
    dispatch_semaphore_t done;
}
@end

@implementation FinchProtocolClient

- (instancetype)init
{
    if ((self = [super init])) {
        data = [NSMutableData new];
        done = dispatch_semaphore_create(0);
        policy = NSURLCacheStorageAllowed;
    }
    return self;
}

- (void)dealloc
{
    [response release];
    [data release];
    [error release];
    [redirect release];
    dispatch_release(done);
    [super dealloc];
}

- (void)_finish
{
    @synchronized(self) {
        if (finished)
            return;
        finished = YES;
    }
    dispatch_semaphore_signal(done);
}

- (void)URLProtocol:(NSURLProtocol *)protocol wasRedirectedToRequest:(NSURLRequest *)request redirectResponse:(NSURLResponse *)redirectResponse
{
    [redirect autorelease];
    redirect = [request copy];
}

- (void)URLProtocol:(NSURLProtocol *)protocol cachedResponseIsValid:(NSCachedURLResponse *)cachedResponse
{
    [response autorelease];
    response = [cachedResponse.response retain];
    [data setData:cachedResponse.data];
    [self _finish];
}

- (void)URLProtocol:(NSURLProtocol *)protocol didReceiveResponse:(NSURLResponse *)r cacheStoragePolicy:(NSURLCacheStoragePolicy)p
{
    [response autorelease];
    response = [r retain];
    policy = p;
}

- (void)URLProtocol:(NSURLProtocol *)protocol didLoadData:(NSData *)d
{
    @synchronized(self) {
        [data appendData:d];
    }
}

- (void)URLProtocolDidFinishLoading:(NSURLProtocol *)protocol
{
    [self _finish];
}

- (void)URLProtocol:(NSURLProtocol *)protocol didFailWithError:(NSError *)e
{
    [error autorelease];
    error = [e retain];
    [self _finish];
}

- (void)URLProtocol:(NSURLProtocol *)protocol didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
{
    [challenge.sender continueWithoutCredentialForAuthenticationChallenge:challenge];
}

- (void)URLProtocol:(NSURLProtocol *)protocol didCancelAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
{
}

@end

static NSError *
load_error(NSInteger code, NSURL *url)
{
    return [NSError errorWithDomain:NSURLErrorDomain code:code
                           userInfo:url ? @{NSURLErrorFailingURLErrorKey : url, NSURLErrorFailingURLStringErrorKey : url.absoluteString} : nil];
}

#pragma mark - HTTP's rules

/* A date in any of HTTP's three ways of writing one; NAN for anything else. */
static double
http_date(NSString *said)
{
    const char *s = said.UTF8String;
    if (!s)
        return NAN;
    for (int i = 0; i < 3; i++) {
        struct tm tm = {0};
        const char *end = strptime_l(s, (const char *[]){"%a, %d %b %Y %H:%M:%S GMT", "%a, %d-%b-%y %H:%M:%S GMT", "%a %b %d %H:%M:%S %Y"}[i], &tm, NULL);
        if (end && !*end)
            return (double)timegm(&tm);
    }
    return NAN;
}

static double
seconds(NSString *value)
{
    BOOL number = value.length && ![value rangeOfCharacterFromSet:[NSCharacterSet characterSetWithCharactersInString:@"0123456789"].invertedSet].length;
    return number ? value.doubleValue : 0; /* (what can't be read is over) */
}

static BOOL
moved_for_good(NSHTTPURLResponse *r)
{
    return r.statusCode == 301 || r.statusCode == 308;
}

/* How long a response stays fresh from when it was made: what it says, or a tenth of the time since it last changed. */
static double
lifetime(NSHTTPURLResponse *r, double made)
{
    NSString *control = [r valueForHTTPHeaderField:@"Cache-Control"], *age = directive(control, @"max-age"), *said;
    if (age)
        return seconds(age);
    if ((said = [r valueForHTTPHeaderField:@"Expires"])) {
        double end = http_date(said);
        return isnan(end) ? 0 : end - made;
    }
    if (moved_for_good(r))
        return INFINITY;
    double changed = http_date([r valueForHTTPHeaderField:@"Last-Modified"]);
    return isnan(changed) || changed > made ? 0 : (made - changed) / 10;
}

/* How old it is: by the caches it came through, by the server's clock, and since it is here. */
static double
age_now(NSCachedURLResponse *entry, double *made)
{
    NSHTTPURLResponse *r = (NSHTTPURLResponse *)entry.response;
    double kept = entry->_kept.timeIntervalSince1970, date = http_date([r valueForHTTPHeaderField:@"Date"]);
    *made = isnan(date) ? kept : date;
    double before = MAX(seconds([r valueForHTTPHeaderField:@"Age"]), isnan(date) ? 0 : kept - date);
    /* (a clock set back makes nothing younger) */
    return MAX(0, before) + MAX(0, [NSDate date].timeIntervalSince1970 - kept);
}

typedef NS_ENUM(int, FinchCacheUse) { FinchCacheNothing, FinchCacheAnswers, FinchCacheAsk, FinchCacheMissing };
FinchCacheUse _FinchCacheLook(NSURLCache *cache, NSURLRequest *request, NSURLRequestCachePolicy policy, NSCachedURLResponse **found, NSDictionary **validators);
void _FinchCacheKeep(NSURLCache *cache, NSURLRequest *request, NSHTTPURLResponse *response, NSData *body, NSCachedURLResponse *(^ask)(NSCachedURLResponse *));
NSCachedURLResponse *_FinchCacheRenewed(NSURLCache *cache, NSURLRequest *request, NSCachedURLResponse *entry, NSHTTPURLResponse *said);

/* What is kept for a request, and its use: it answers, or the server is asked whether it still does (validators: what to
   ask with, empty when the request brought its own that speak of the same). Missing: the policy allows nothing else. */
FinchCacheUse
_FinchCacheLook(NSURLCache *cache, NSURLRequest *request, NSURLRequestCachePolicy policy, NSCachedURLResponse **found, NSDictionary **validators)
{
    *found = nil;
    *validators = nil;
    FinchCacheUse nothing = policy == NSURLRequestReturnCacheDataDontLoad ? FinchCacheMissing : FinchCacheNothing;
    /* (a part is the server's to give) */
    if (![request.HTTPMethod isEqualToString:@"GET"] || [request valueForHTTPHeaderField:@"Range"] ||
        policy == NSURLRequestReloadIgnoringLocalCacheData || policy == NSURLRequestReloadIgnoringLocalAndRemoteCacheData)
        return nothing;
    NSCachedURLResponse *entry = [cache cachedResponseForRequest:request];
    NSHTTPURLResponse *r = (NSHTTPURLResponse *)entry.response;
    if (![r isKindOfClass:[NSHTTPURLResponse class]] || !entry->_kept || !entry->_vary || ![varying(r, request) isEqual:entry->_vary])
        return nothing;
    if (moved_for_good(r) && ![r valueForHTTPHeaderField:@"Location"])
        return nothing;
    *found = entry;
    if (policy == NSURLRequestReturnCacheDataElseLoad || policy == NSURLRequestReturnCacheDataDontLoad)
        return FinchCacheAnswers;
    NSString *asked = [request valueForHTTPHeaderField:@"Cache-Control"], *atMost = directive(asked, @"max-age");
    double made, age = age_now(entry, &made);
    /* (macOS asks each time about one that must be asked about once stale: so does Finch) */
    NSString *control = [r valueForHTTPHeaderField:@"Cache-Control"];
    if (policy != NSURLRequestReloadRevalidatingCacheData && !directive(control, @"no-cache") && !directive(control, @"must-revalidate") &&
        !directive(asked, @"no-cache") && !directive(asked, @"no-store") && (!atMost || age < seconds(atMost)) && age < lifetime(r, made))
        return FinchCacheAnswers;
    NSString *tag = [r valueForHTTPHeaderField:@"ETag"], *changed = [r valueForHTTPHeaderField:@"Last-Modified"];
    NSString *itsTag = [request valueForHTTPHeaderField:@"If-None-Match"], *itsDate = [request valueForHTTPHeaderField:@"If-Modified-Since"];
    if (itsTag || itsDate || [request valueForHTTPHeaderField:@"If-Match"] || [request valueForHTTPHeaderField:@"If-Unmodified-Since"]) {
        BOOL same = itsTag ? [itsTag isEqualToString:tag] : itsDate && [itsDate isEqualToString:changed];
        *validators = @{};
        if (same)
            return FinchCacheAsk;
        *found = nil;
        return FinchCacheNothing;
    }
    if (!tag && !changed) {
        *found = nil;
        return FinchCacheNothing;
    }
    NSMutableDictionary *with = [NSMutableDictionary dictionary];
    if (tag)
        with[@"If-None-Match"] = tag;
    if (changed)
        with[@"If-Modified-Since"] = changed;
    *validators = with;
    return FinchCacheAsk;
}

/* Keeps a response, whole, if it may be; an older one for the same request goes in any case, unless the server only
   failed. ask: what the task's delegate makes of it. A request that changes something takes with it what was kept. */
void
_FinchCacheKeep(NSURLCache *cache, NSURLRequest *request, NSHTTPURLResponse *response, NSData *body, NSCachedURLResponse *(^ask)(NSCachedURLResponse *))
{
    NSInteger s = response.statusCode;
    if (![request.HTTPMethod isEqualToString:@"GET"]) {
        if (s < 400 && ![@[ @"HEAD", @"OPTIONS", @"TRACE" ] containsObject:request.HTTPMethod])
            [cache removeCachedResponseForRequest:request];
        return;
    }
    if ([request valueForHTTPHeaderField:@"Range"] || s == 206 || s == 304 || s == 401 || s == 407 || s >= 500)
        return;
    BOOL may = (s == 200 || s == 203 || s == 404 || s == 410 || moved_for_good(response)) && body &&
               !directive([response valueForHTTPHeaderField:@"Cache-Control"], @"no-store") &&
               !directive([request valueForHTTPHeaderField:@"Cache-Control"], @"no-store");
    NSCachedURLResponse *entry = may ? [[[NSCachedURLResponse alloc] initWithResponse:response data:body] autorelease] : nil;
    if (entry && ask)
        entry = ask(entry);
    if (entry && entry.storagePolicy != NSURLCacheStorageNotAllowed)
        [cache storeCachedResponse:entry forRequest:request];
    else
        [cache removeCachedResponseForRequest:request];
}

/* A 304 says that what is kept still counts: with the 304's headers in place of the same ones, but for those that speak
   of a body, it is kept anew. */
NSCachedURLResponse *
_FinchCacheRenewed(NSURLCache *cache, NSURLRequest *request, NSCachedURLResponse *entry, NSHTTPURLResponse *said)
{
    NSHTTPURLResponse *old = (NSHTTPURLResponse *)entry.response;
    NSMutableDictionary *fields = [[old.allHeaderFields mutableCopy] autorelease];
    [fields removeObjectForKey:@"Age"];
    for (NSString *name in said.allHeaderFields) {
        if ([@[ @"content-length", @"content-encoding", @"content-type", @"content-range", @"transfer-encoding", @"connection", @"keep-alive" ]
                containsObject:name.lowercaseString])
            continue;
        for (NSString *had in fields.allKeys)
            if ([had caseInsensitiveCompare:name] == NSOrderedSame)
                [fields removeObjectForKey:had];
        fields[name] = said.allHeaderFields[name];
    }
    NSHTTPURLResponse *r = [[[NSHTTPURLResponse alloc] initWithURL:old.URL statusCode:old.statusCode HTTPVersion:@"HTTP/1.1" headerFields:fields] autorelease];
    [r _finchSetMIMEType:old.MIMEType];
    [r _finchSetExpectedContentLength:old.expectedContentLength];
    NSCachedURLResponse *renewed = [[[NSCachedURLResponse alloc] initWithResponse:r data:entry.data userInfo:entry.userInfo
                                                                    storagePolicy:entry.storagePolicy] autorelease];
    if (directive([r valueForHTTPHeaderField:@"Cache-Control"], @"no-store") || directive([request valueForHTTPHeaderField:@"Cache-Control"], @"no-store"))
        [cache removeCachedResponseForRequest:request];
    else
        [cache storeCachedResponse:renewed forRequest:request];
    return renewed;
}

static Class
protocol_for(NSArray<Class> *classes, NSURLRequest *request)
{
    for (Class c in classes)
        if ([c isSubclassOfClass:[NSURLProtocol class]] && [c canInitWithRequest:request])
            return c;
    return Nil;
}

NSData *_FinchURLLoad(NSURLSessionConfiguration *configuration, NSURLSessionTask *task, NSURLRequest *request,
    NSURLResponse **outResponse, NSError **outError, NSData *(*plain)(NSURLRequest *, NSURLResponse **, NSError **));

NSData *
_FinchURLLoad(NSURLSessionConfiguration *configuration, NSURLSessionTask *task, NSURLRequest *request, NSURLResponse **outResponse,
    NSError **outError, NSData *(*plain)(NSURLRequest *, NSURLResponse **, NSError **))
{
    NSMutableArray<Class> *classes = [NSMutableArray array];
    if (configuration.protocolClasses)
        [classes addObjectsFromArray:configuration.protocolClasses];
    for (Class c in [NSURLProtocol _finchRegisteredClasses])
        if (![classes containsObject:c])
            [classes addObject:c];
    NSURLCache *cache = [request _finchPropertyForKey:@"_FinchURLCache"] ?: configuration.URLCache;
    NSURLRequestCachePolicy cachePolicy = request.cachePolicy;
    if (cachePolicy == NSURLRequestUseProtocolCachePolicy && configuration.requestCachePolicy != NSURLRequestUseProtocolCachePolicy)
        cachePolicy = configuration.requestCachePolicy;
    BOOL custom = protocol_for(classes, request) != Nil;
    /* (Finch's own loading asks the cache itself) */
    if (!custom && [@[ @"http", @"https" ] containsObject:request.URL.scheme.lowercaseString ?: @""])
        return plain(request, outResponse, outError);
    BOOL get = [request.HTTPMethod isEqualToString:@"GET"], loadedPlain = NO;
    NSCachedURLResponse *cached = cache && get ? [cache cachedResponseForRequest:request] : nil;
    switch (cachePolicy) {
    case NSURLRequestReturnCacheDataDontLoad:
        if (cached) {
            *outResponse = cached.response;
            return cached.data;
        }
        *outError = load_error(NSURLErrorResourceUnavailable, request.URL);
        return nil;
    case NSURLRequestReturnCacheDataElseLoad:
        if (cached) {
            *outResponse = cached.response;
            return cached.data;
        }
        break;
    default:
        break;
    }

    NSURLRequest *current = request;
    NSData *result = nil;
    NSURLCacheStoragePolicy storage = NSURLCacheStorageAllowed;
    for (int redirects = 0; redirects < 16; redirects++) {
        Class c = protocol_for(classes, current);
        if (!c) {
            result = plain(current, outResponse, outError);
            loadedPlain = YES;
            break;
        }
        NSURLRequest *canonical = [c canonicalRequestForRequest:current] ?: current;
        FinchProtocolClient *client = [[FinchProtocolClient new] autorelease];
        NSURLProtocol *p = [[[c alloc] initWithRequest:canonical cachedResponse:cached client:client] autorelease];
        dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
          [p startLoading];
        });
        NSTimeInterval timeout = configuration.timeoutIntervalForRequest > 0 ? configuration.timeoutIntervalForRequest : 60;
        if (dispatch_semaphore_wait(client->done, dispatch_time(DISPATCH_TIME_NOW, (int64_t)(timeout * NSEC_PER_SEC)))) {
            [p stopLoading];
            *outError = load_error(NSURLErrorTimedOut, current.URL);
            return nil;
        }
        [p stopLoading];
        if (client->redirect && !client->error) {
            current = [[client->redirect retain] autorelease];
            continue;
        }
        if (client->error) {
            *outError = [[client->error retain] autorelease];
            return nil;
        }
        *outResponse = [[client->response retain] autorelease];
        storage = client->policy;
        result = [[client->data copy] autorelease];
        break;
    }
    NSHTTPURLResponse *http = (NSHTTPURLResponse *)*outResponse;
    BOOL ok = ![http isKindOfClass:[NSHTTPURLResponse class]] || http.statusCode == 200;
    if (cache && !loadedPlain && get && result && *outResponse && ok && storage != NSURLCacheStorageNotAllowed &&
        cachePolicy != NSURLRequestReloadIgnoringLocalAndRemoteCacheData) {
        NSCachedURLResponse *entry = [[[NSCachedURLResponse alloc] initWithResponse:*outResponse data:result userInfo:nil storagePolicy:storage] autorelease];
        [cache storeCachedResponse:entry forRequest:request];
    }
    return result;
}
