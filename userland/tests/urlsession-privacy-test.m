/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Web rules whose breach goes unnoticed, as pages work without them: what a cache keeps and whom it gives it to, which
 * hosts strict transport security covers, and cookies between sites. The server is on the loopback interface and
 * numbers its answers, so an answer from the cache is one seen before. The caches and stores are the test's own.
 */
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

/* CFNetwork's, which WebKit uses */
@interface _NSHSTSStorage : NSObject
- (instancetype)initInMemoryStore;
- (void)handleSTSHeader:(NSString *)header forURL:(NSURL *)url;
- (BOOL)shouldPromoteHostToHTTPS:(NSString *)host;
@end
@interface NSURLSessionTask (Private)
@property (copy, setter=set_siteForCookies:) NSURL *_siteForCookies;
@property (setter=set_isTopLevelNavigation:) BOOL _isTopLevelNavigation;
@end

static int port;
static _Atomic int answers;
static NSString *extra; /* the next answers' headers */
static int status = 200;
static NSString *renewed; /* the headers of a 304, if other than extra */
static NSMutableArray *asked;

static void
serve(void)
{
    int s = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t n = sizeof a;
    if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 16) || getsockname(s, (struct sockaddr *)&a, &n))
        exit(2);
    port = ntohs(a.sin_port);
    [NSThread detachNewThreadWithBlock:^{
        for (int fd; (fd = accept(s, NULL, NULL)) >= 0;)
            @autoreleasepool {
                NSMutableData *in = [NSMutableData data];
                char b[4096];
                ssize_t got;
                while (![in rangeOfData:[NSData dataWithBytes:"\r\n\r\n" length:4] options:0 range:NSMakeRange(0, in.length)].length && (got = read(fd, b, sizeof b)) > 0)
                    [in appendBytes:b length:(NSUInteger)got];
                NSString *head = [[NSString alloc] initWithData:in encoding:NSUTF8StringEncoding], *cookie = @"none";
                BOOL conditional = NO;
                for (NSString *line in [head componentsSeparatedByString:@"\r\n"]) {
                    if ([line.lowercaseString hasPrefix:@"cookie: "])
                        cookie = [line substringFromIndex:8];
                    conditional |= [line.lowercaseString hasPrefix:@"if-none-match:"] || [line.lowercaseString hasPrefix:@"if-modified-since:"];
                }
                @synchronized(asked) { [asked addObject:cookie]; }
                NSString *body = [NSString stringWithFormat:@"%d", ++answers], *out;
                if ([head hasPrefix:@"GET /go "])
                    out = [NSString stringWithFormat:@"HTTP/1.1 302 Go\r\nLocation: http://localhost:%d/end\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", port];
                else if ([head hasPrefix:@"GET /moved"])
                    out = [NSString stringWithFormat:@"HTTP/1.1 %@ Go\r\nLocation: /to\r\n%@Content-Length: 0\r\nConnection: close\r\n\r\n", [head substringWithRange:NSMakeRange(10, 3)], extra];
                else if ([head hasPrefix:@"GET /part"] && [head rangeOfString:@"Range: "].length)
                    out = [NSString stringWithFormat:@"HTTP/1.1 206 Part\r\nContent-Range: bytes 0-3/10\r\n%@Content-Length: 4\r\nConnection: close\r\n\r\npart", extra];
                else if (conditional)
                    out = [NSString stringWithFormat:@"HTTP/1.1 304 Same\r\n%@Connection: close\r\n\r\n", renewed ?: extra];
                else
                    out = [NSString stringWithFormat:@"HTTP/1.1 %d Said\r\nContent-Type: text/plain\r\n%@Content-Length: %lu\r\nConnection: close\r\n\r\n%@", status, extra, body.length,
                                                     [head hasPrefix:@"HEAD"] ? @"" : body];
                write(fd, out.UTF8String, strlen(out.UTF8String));
                shutdown(fd, SHUT_WR);
                usleep(5000);
                close(fd);
            }
    }];
}

static NSString *
load(NSURLSession *session, NSURLRequest *request, void (^prepare)(NSURLSessionTask *))
{
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSString *body;
    NSURLSessionTask *task = [session dataTaskWithRequest:request completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
        body = e ? [NSString stringWithFormat:@"error %ld", (long)e.code] : [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
        dispatch_semaphore_signal(done);
    }];
    if (prepare)
        prepare(task);
    [task resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return body;
}

static NSMutableURLRequest *
request(NSString *path, NSDictionary *said)
{
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d%@", port, path]]];
    for (NSString *k in said) {
        if ([k isEqualToString:@"method"])
            r.HTTPMethod = said[k];
        else if ([k isEqualToString:@"partition"])
            [NSURLProtocol setProperty:said[k] forKey:@"_kCFURLCachePartitionKey" inRequest:r];
        else
            [r setValue:said[k] forHTTPHeaderField:k];
    }
    return r;
}

/* headers with a date some seconds from now */
static NSString *
dated(int seconds, NSString *headers)
{
    char b[64];
    time_t t = time(NULL) + seconds;
    strftime(b, sizeof b, "%a, %d %b %Y %H:%M:%S GMT", gmtime(&t));
    return [NSString stringWithFormat:@"Date: %s\r\n%@", b, headers];
}

@interface Keeper : NSObject <NSURLSessionDataDelegate>
@end
@implementation Keeper {
@public
    int may; /* 0: no, 1: yes, 2: in memory, with something of its own */
    dispatch_semaphore_t done;
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t willCacheResponse:(NSCachedURLResponse *)r completionHandler:(void (^)(NSCachedURLResponse *))h
{
    printf("  asked whether to keep %lu bytes, status %ld, policy %lu\n", r.data.length, (long)((NSHTTPURLResponse *)r.response).statusCode, r.storagePolicy);
    h(may == 0 ? nil : may == 1 ? r : [[NSCachedURLResponse alloc] initWithResponse:r.response data:r.data userInfo:@{ @"mine" : @1 } storagePolicy:NSURLCacheStorageAllowedInMemoryOnly]);
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e { dispatch_semaphore_signal(done); }
@end

static NSURLSession *
session_with(NSURLCache *cache)
{
    NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    c.URLCache = cache;
    c.connectionProxyDictionary = @{};
    return [NSURLSession sessionWithConfiguration:c];
}

/* a kept answer's cookies, what a 304 changes of it, and parts */
static void
renewing(NSURL *folder)
{
    __block NSHTTPURLResponse *got;
    NSString *(^get)(NSURLSession *, NSString *, NSDictionary *) = ^(NSURLSession *session, NSString *path, NSDictionary *said) {
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        __block NSString *body;
        [[session dataTaskWithRequest:request(path, said) completionHandler:^(NSData *d, NSURLResponse *r, NSError *e) {
            body = [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
            got = (NSHTTPURLResponse *)r;
            dispatch_semaphore_signal(done);
        }] resume];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        usleep(100000);
        return body;
    };
    for (NSString *headers in @[ @"Cache-Control: max-age=600\r\nSet-Cookie: a=1\r\n", @"Cache-Control: max-age=0\r\nETag: \"a\"\r\nSet-Cookie: a=1\r\n" ]) {
        NSURLSession *session = session_with([[NSURLCache alloc] initWithMemoryCapacity:1 << 22 diskCapacity:0 directoryURL:folder]);
        NSHTTPCookieStorage *jar = session.configuration.HTTPCookieStorage;
        extra = headers;
        answers = 0;
        get(session, @"/c", @{});
        NSUInteger first = jar.cookies.count;
        for (NSHTTPCookie *k in jar.cookies)
            [jar deleteCookie:k];
        get(session, @"/c", @{});
        printf("  a kept answer's cookie: set %lu, then forgotten and loaded again, asked %d: set %lu, in the response %d\n", first, answers, jar.cookies.count, [got valueForHTTPHeaderField:@"Set-Cookie"] != nil);
        [session invalidateAndCancel];
    }
    extra = @"Cache-Control: max-age=0\r\nETag: \"a\"\r\nX-Old: 1\r\nX-Both: 1\r\n";
    for (NSString *headers in @[ @"X-Both: 2\r\nX-New: 2\r\n", @"Cache-Control: max-age=600\r\nx-both: 2\r\n", @"ETag: \"b\"\r\nContent-Type: text/html\r\nContent-Length: 99\r\n" ]) {
        NSURLCache *cache = [[NSURLCache alloc] initWithMemoryCapacity:1 << 22 diskCapacity:0 directoryURL:folder];
        NSURLSession *session = session_with(cache);
        renewed = headers;
        answers = 0;
        get(session, @"/r", @{});
        for (int i = 0; i < 2; i++) {
            NSString *body = get(session, @"/r", @{});
            NSHTTPURLResponse *kept = (NSHTTPURLResponse *)[cache cachedResponseForRequest:request(@"/r", @{})].response;
            printf("  a 304 with %s: %s, status %ld, asked %d", [[headers stringByReplacingOccurrencesOfString:@"\r\n" withString:@"; "] UTF8String], body.UTF8String, got.statusCode, answers);
            for (NSHTTPURLResponse *r in kept ? @[ got, kept ] : @[ got ])
                printf(" | %s %s %s, tag %s, %s, %s, %s", [r valueForHTTPHeaderField:@"X-Old"].UTF8String, [r valueForHTTPHeaderField:@"X-Both"].UTF8String, [r valueForHTTPHeaderField:@"X-New"].UTF8String,
                       [r valueForHTTPHeaderField:@"ETag"].UTF8String, r.MIMEType.UTF8String, [r valueForHTTPHeaderField:@"Content-Length"].UTF8String, [r valueForHTTPHeaderField:@"Cache-Control"].UTF8String);
            puts("");
        }
        [session invalidateAndCancel];
    }
    renewed = nil;
    extra = @"Cache-Control: max-age=600\r\nETag: \"a\"\r\n";
    NSURLSession *session = session_with([[NSURLCache alloc] initWithMemoryCapacity:1 << 22 diskCapacity:0 directoryURL:folder]);
    answers = 0;
    printf("  parts:");
    for (NSDictionary *said in @[ @{ @"Range" : @"bytes=0-3" }, @{}, @{}, @{ @"Range" : @"bytes=0-3" }, @{ @"Range" : @"bytes=0-3", @"If-Range" : @"\"a\"" }, @{} ]) {
        NSString *body = get(session, @"/part", said);
        printf(" %s %ld (%d)", body.UTF8String, got.statusCode, answers);
    }
    puts("");
    [session invalidateAndCancel];
}

/* what a delegate decides, the policies, the statuses, and a response from an archive */
static void
keeping(NSURL *folder)
{
    int n = 0;
    for (NSString *headers in @[ @"Cache-Control: max-age=600\r\n", @"Cache-Control: no-store\r\n", @"" ])
        for (int may = 0; may < 3; may++) {
            Keeper *keeper = [Keeper new];
            keeper->may = may;
            keeper->done = dispatch_semaphore_create(0);
            NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
            c.URLCache = [[NSURLCache alloc] initWithMemoryCapacity:1 << 22 diskCapacity:0 directoryURL:[folder URLByAppendingPathComponent:[NSString stringWithFormat:@"k%d", n++]]];
            c.connectionProxyDictionary = @{};
            NSURLSession *session = [NSURLSession sessionWithConfiguration:c delegate:keeper delegateQueue:nil];
            extra = headers;
            answers = 0;
            [[session dataTaskWithRequest:request(@"/k", @{})] resume];
            dispatch_semaphore_wait(keeper->done, DISPATCH_TIME_FOREVER);
            usleep(100000);
            NSCachedURLResponse *kept = [c.URLCache cachedResponseForRequest:request(@"/k", @{})];
            printf("  told %d: kept %d, its own %d\n", may, kept != nil, kept.userInfo[@"mine"] != nil);
            [session invalidateAndCancel];
        }
    for (NSString *headers in @[ @"Cache-Control: max-age=600\r\n", @"Cache-Control: max-age=0\r\nETag: \"a\"\r\n", @"Cache-Control: max-age=0\r\n" ])
        for (int policy = 0; policy < 6; policy++) {
            NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
            c.URLCache = [[NSURLCache alloc] initWithMemoryCapacity:1 << 22 diskCapacity:0 directoryURL:[folder URLByAppendingPathComponent:[NSString stringWithFormat:@"k%d", n++]]];
            c.connectionProxyDictionary = @{};
            NSURLSession *session = [NSURLSession sessionWithConfiguration:c];
            extra = headers;
            answers = 0;
            NSMutableURLRequest *r = request(@"/p", @{});
            r.cachePolicy = (NSURLRequestCachePolicy)policy;
            NSString *none = load(session, r, nil);
            usleep(100000);
            BOOL kept = [c.URLCache cachedResponseForRequest:r] != nil;
            load(session, request(@"/p", @{}), nil);
            usleep(100000);
            int before = answers;
            NSString *body = load(session, r, nil);
            printf("  policy %d, %s: %s with nothing kept, then kept %d; %s with something, asked %d\n", policy, [headers componentsSeparatedByString:@"\r"][0].UTF8String, none.UTF8String, kept, body.UTF8String,
                   answers - before);
            [session invalidateAndCancel];
        }
    for (NSNumber *code in @[ @200, @203, @206, @301, @302, @307, @308, @400, @403, @404, @405, @410, @414, @500, @501, @503 ]) {
        NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        c.URLCache = [[NSURLCache alloc] initWithMemoryCapacity:1 << 22 diskCapacity:0 directoryURL:[folder URLByAppendingPathComponent:[NSString stringWithFormat:@"k%d", n++]]];
        c.connectionProxyDictionary = @{};
        NSURLSession *session = [NSURLSession sessionWithConfiguration:c];
        extra = @"Cache-Control: max-age=600\r\n";
        answers = 0;
        status = code.intValue;
        NSString *one = load(session, request(@"/s", @{}), nil);
        usleep(100000);
        BOOL kept = [c.URLCache cachedResponseForRequest:request(@"/s", @{})] != nil;
        printf("  status %d: %s then %s, kept %d\n", status, one.UTF8String, load(session, request(@"/s", @{}), nil).UTF8String, kept);
        [session invalidateAndCancel];
    }
    status = 200;
    /* redirects: what is kept under which URL, and which hops are asked again */
    for (NSString *kind in @[ @"301", @"302", @"308" ])
        for (NSString *headers in @[ @"Cache-Control: max-age=600\r\n", @"", @"Cache-Control: no-store\r\n" ]) {
            NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
            c.URLCache = [[NSURLCache alloc] initWithMemoryCapacity:1 << 22 diskCapacity:0 directoryURL:[folder URLByAppendingPathComponent:[NSString stringWithFormat:@"k%d", n++]]];
            c.connectionProxyDictionary = @{};
            NSURLSession *session = [NSURLSession sessionWithConfiguration:c];
            extra = headers;
            answers = 0;
            NSString *path = [@"/moved" stringByAppendingString:kind];
            NSString *one = load(session, request(path, @{}), nil);
            usleep(100000);
            BOOL first = [c.URLCache cachedResponseForRequest:request(path, @{})] != nil, last = [c.URLCache cachedResponseForRequest:request(@"/to", @{})] != nil;
            NSString *two = load(session, request(path, @{}), nil);
            printf("  %s, %s: %s then %s, asked %d, kept the redirect %d and the page %d\n", kind.UTF8String, [headers componentsSeparatedByString:@"\r"][0].UTF8String, one.UTF8String, two.UTF8String, answers, first, last);
            [session invalidateAndCancel];
        }
    /* a policy that prefers the cache, and a request for which what is kept isn't */
    for (int policy = 2; policy < 3; policy++) {
        NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        c.URLCache = [[NSURLCache alloc] initWithMemoryCapacity:1 << 22 diskCapacity:0 directoryURL:[folder URLByAppendingPathComponent:[NSString stringWithFormat:@"k%d", n++]]];
        c.connectionProxyDictionary = @{};
        NSURLSession *session = [NSURLSession sessionWithConfiguration:c];
        extra = @"Cache-Control: max-age=600\r\nVary: X-Who\r\n";
        answers = 0;
        load(session, request(@"/v", @{ @"X-Who" : @"a" }), nil);
        usleep(100000);
        NSMutableURLRequest *r = request(@"/v", @{ @"X-Who" : @"b" });
        r.cachePolicy = (NSURLRequestCachePolicy)policy;
        printf("  policy %d, for another: %s\n", policy, load(session, r, nil).UTF8String);
        [session invalidateAndCancel];
    }
    NSHTTPURLResponse *r = [[NSHTTPURLResponse alloc] initWithURL:[NSURL URLWithString:@"http://a.test/"] statusCode:404 HTTPVersion:@"HTTP/1.1" headerFields:@{ @"Content-Type" : @"text/html; charset=utf-8", @"X-A" : @"b" }];
    NSData *archive = [NSKeyedArchiver archivedDataWithRootObject:r requiringSecureCoding:YES error:NULL];
    NSHTTPURLResponse *again = [NSKeyedUnarchiver unarchivedObjectOfClass:[NSHTTPURLResponse class] fromData:archive error:NULL];
    printf("  from an archive: status %ld, X-A %s, %s, %s, %s\n", (long)again.statusCode, [again valueForHTTPHeaderField:@"x-a"].UTF8String, again.MIMEType.UTF8String, again.textEncodingName.UTF8String,
           again.URL.absoluteString.UTF8String);
}

static void
caches(void)
{
    printf("cache\n");
    NSURL *folder = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingFormat:@"finch-privacy-test-%d", getpid()]];
    NSArray *rows = @[
        @[ @"fresh", @"Cache-Control: max-age=600\r\n", @{}, @{} ],
        @[ @"no headers", @"", @{}, @{} ],
        @[ @"no-store", @"Cache-Control: no-store\r\n", @{}, @{} ],
        @[ @"no-store and max-age", @"Cache-Control: max-age=600, no-store\r\n", @{}, @{} ],
        @[ @"No-Store", @"cache-control: No-Store\r\n", @{}, @{} ],
        @[ @"no-cache", @"Cache-Control: no-cache\r\n", @{}, @{} ],
        @[ @"no-cache with a tag", @"Cache-Control: no-cache\r\nETag: \"a\"\r\n", @{}, @{} ],
        @[ @"private", @"Cache-Control: private, max-age=600\r\n", @{}, @{} ],
        @[ @"stale", @"Cache-Control: max-age=0\r\n", @{}, @{} ],
        @[ @"stale with a tag", @"Cache-Control: max-age=0\r\nETag: \"a\"\r\n", @{}, @{} ],
        @[ @"s-maxage only", @"Cache-Control: s-maxage=600\r\n", @{}, @{} ],
        @[ @"Pragma", @"Pragma: no-cache\r\n", @{}, @{} ],
        @[ @"expired", @"Expires: 0\r\n", @{}, @{} ],
        @[ @"with a cookie", @"Cache-Control: max-age=600\r\nSet-Cookie: a=1\r\n", @{}, @{} ],
        @[ @"varies, the same", @"Cache-Control: max-age=600\r\nVary: X-Who\r\n", @{ @"X-Who" : @"a" }, @{ @"X-Who" : @"a" } ],
        @[ @"varies, another", @"Cache-Control: max-age=600\r\nVary: X-Who\r\n", @{ @"X-Who" : @"a" }, @{ @"X-Who" : @"b" } ],
        @[ @"varies, gone", @"Cache-Control: max-age=600\r\nVary: X-Who\r\n", @{ @"X-Who" : @"a" }, @{} ],
        @[ @"varies by all", @"Cache-Control: max-age=600\r\nVary: *\r\n", @{}, @{} ],
        @[ @"a password, then none", @"Cache-Control: max-age=600\r\n", @{ @"Authorization" : @"Basic YTpi" }, @{} ],
        @[ @"a password, then another", @"Cache-Control: max-age=600\r\n", @{ @"Authorization" : @"Basic YTpi" }, @{ @"Authorization" : @"Basic Yzpk" } ],
        @[ @"no password, then one", @"Cache-Control: max-age=600\r\n", @{}, @{ @"Authorization" : @"Basic YTpi" } ],
        @[ @"a password, public", @"Cache-Control: public, max-age=600\r\n", @{ @"Authorization" : @"Basic YTpi" }, @{} ],
        @[ @"one partition", @"Cache-Control: max-age=600\r\n", @{ @"partition" : @"a.test" }, @{ @"partition" : @"a.test" } ],
        @[ @"another partition", @"Cache-Control: max-age=600\r\n", @{ @"partition" : @"a.test" }, @{ @"partition" : @"b.test" } ],
        @[ @"a partition, then none", @"Cache-Control: max-age=600\r\n", @{ @"partition" : @"a.test" }, @{} ],
        @[ @"none, then a partition", @"Cache-Control: max-age=600\r\n", @{}, @{ @"partition" : @"a.test" } ],
        @[ @"HEAD", @"Cache-Control: max-age=600\r\n", @{ @"method" : @"HEAD" }, @{} ],
        @[ @"asked not to be kept", @"Cache-Control: max-age=600\r\n", @{ @"Cache-Control" : @"no-store" }, @{} ],
        @[ @"asked not older than nothing", @"Cache-Control: max-age=600\r\n", @{}, @{ @"Cache-Control" : @"max-age=0" } ],
        @[ @"asked anew, the old way", @"Cache-Control: max-age=600\r\n", @{}, @{ @"Pragma" : @"no-cache" } ],
        @[ @"asked with a tag", @"Cache-Control: max-age=600\r\nETag: \"a\"\r\n", @{}, @{ @"If-None-Match" : @"\"a\"" } ],
        @[ @"asked with a tag, stale", @"Cache-Control: max-age=0\r\nETag: \"a\"\r\n", @{}, @{ @"If-None-Match" : @"\"a\"" } ],
        @[ @"asked for a part", @"Cache-Control: max-age=600\r\n", @{}, @{ @"Range" : @"bytes=0-0" } ],
        @[ @"modified long ago", @"Last-Modified: Mon, 01 Jan 2024 00:00:00 GMT\r\n", @{}, @{} ],
        @[ @"modified long ago, dated", dated(0, @"Last-Modified: Mon, 01 Jan 2024 00:00:00 GMT\r\n"), @{}, @{} ],
        @[ @"modified long ago, stale", @"Cache-Control: max-age=0\r\nLast-Modified: Mon, 01 Jan 2024 00:00:00 GMT\r\n", @{}, @{} ],
        @[ @"must be asked again once stale", @"Cache-Control: max-age=600, must-revalidate\r\n", @{}, @{} ],
        @[ @"dated an hour ago", dated(-3600, @"Cache-Control: max-age=600\r\n"), @{}, @{} ],
        @[ @"aged", @"Cache-Control: max-age=600\r\nAge: 700\r\n", @{}, @{} ],
        @[ @"expires later", @"Expires: Fri, 01 Jan 2100 00:00:00 GMT\r\n", @{}, @{} ],
        @[ @"expires later, but no age", @"Cache-Control: max-age=0\r\nExpires: Fri, 01 Jan 2100 00:00:00 GMT\r\n", @{}, @{} ],
        @[ @"asked anew", @"Cache-Control: max-age=600\r\n", @{}, @{ @"Cache-Control" : @"no-cache" } ],
    ];
    int n = 0;
    for (NSArray *row in rows)
        for (int disk = 0; disk < 2; disk++) {
            NSURLCache *cache = [[NSURLCache alloc] initWithMemoryCapacity:disk ? 0 : 1 << 22 diskCapacity:disk ? 1 << 24 : 0
                                                              directoryURL:[folder URLByAppendingPathComponent:[NSString stringWithFormat:@"%d", n++]]];
            NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
            c.URLCache = cache;
            c.connectionProxyDictionary = @{};
            NSURLSession *session = [NSURLSession sessionWithConfiguration:c];
            extra = row[1];
            NSString *path = [NSString stringWithFormat:@"/%d", n];
            answers = 0;
            NSString *one = load(session, request(path, row[2]), nil);
            usleep(150000); /* (macOS writes later) */
            NSCachedURLResponse *kept = [cache cachedResponseForRequest:request(path, row[2])], *seen = [cache cachedResponseForRequest:request(path, row[3])];
            NSString *two = load(session, request(path, row[3]), nil);
            printf("  %s, %s: %s then %s, asked %d times, kept %d, for the second %d\n", [row[0] UTF8String], disk ? "disk" : "memory", one.UTF8String, two.UTF8String, answers, kept != nil, seen != nil);
            [session invalidateAndCancel];
        }
    keeping(folder);
    renewing([folder URLByAppendingPathComponent:@"renewing"]);
    [[NSFileManager defaultManager] removeItemAtURL:folder error:NULL];
}

static void
strict(void)
{
    printf("strict transport security\n");
    NSArray *rows = @[
        @[ @"https://a.test/", @"max-age=100" ], @[ @"https://a.test/", @"max-age=100; includeSubDomains" ], @[ @"https://a.test/", @"includesubdomains ;MAX-AGE=100" ],
        @[ @"https://a.test/", @"max-age=\"100\"" ], @[ @"https://a.test/", @"max-age=0" ], @[ @"https://a.test/", @"max-age=" ], @[ @"https://a.test/", @"max-age=-1" ],
        @[ @"https://a.test/", @"max-age=1x" ], @[ @"https://a.test/", @"includeSubDomains" ], @[ @"https://a.test/", @"max-age=100; other=1; preload" ],
        @[ @"https://a.test/", @"max-age=100; includeSubDomains=1" ], @[ @"https://a.test/", @"max-age=100, max-age=0" ], @[ @"https://a.test/", @"max-age=0; max-age=100" ],
        @[ @"https://a.test:8443/", @"max-age=100" ], @[ @"https://a.test:443/", @"max-age=100" ], @[ @"https://a.test/", @"max-age=50; max-age=100; includeSubDomains" ], @[ @"https://a.test./", @"max-age=100" ], @[ @"https://b.a.test/", @"max-age=100; includeSubDomains" ],
        @[ @"https://127.0.0.1/", @"max-age=100" ], @[ @"https://[::1]/", @"max-age=100" ], @[ @"https://localhost/", @"max-age=100" ], @[ @"http://a.test/", @"max-age=100" ], @[ @"https://a.test/", @"" ],
    ];
    for (NSArray *row in rows) {
        _NSHSTSStorage *store = [[NSClassFromString(@"_NSHSTSStorage") alloc] initInMemoryStore];
        [store handleSTSHeader:row[1] forURL:[NSURL URLWithString:row[0]]];
        printf("  %s %s:", [row[0] UTF8String], [row[1] UTF8String]);
        for (NSString *host in @[ @"a.test", @"A.TEST", @"a.test.", @"b.a.test", @"xa.test", @"test", @"127.0.0.1", @"::1", @"localhost" ])
            printf(" %d", [store shouldPromoteHostToHTTPS:host]);
        puts("");
    }
}

static void
sites(void)
{
    printf("cookies between sites\n");
    NSArray *lines = @[ @"none=1; SameSite=None; Secure", @"unsaid=1", @"lax=1; SameSite=Lax", @"strict=1; SameSite=Strict", @"upper=1; SameSite=STRICT", @"odd=1; SameSite=Other", @"hidden=1; HttpOnly" ];
    for (NSString *site in @[ @"-", @"http://127.0.0.1/", @"http://localhost/", @"https://127.0.0.1/", @"http://a.test/", @"" ])
        for (int top = 0; top < 2; top++)
            for (NSString *method in @[ @"GET", @"POST" ])
                for (NSString *path in [method isEqualToString:@"GET"] ? @[ @"/end", @"/go" ] : @[ @"/end" ]) {
                    NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
                    c.connectionProxyDictionary = @{};
                    c.URLCache = nil;
                    for (NSString *host in @[ @"https://127.0.0.1/", @"https://localhost/" ])
                        for (NSString *line in lines)
                            [c.HTTPCookieStorage setCookies:[NSHTTPCookie cookiesWithResponseHeaderFields:@{ @"Set-Cookie" : line } forURL:[NSURL URLWithString:host]]
                                                     forURL:[NSURL URLWithString:host] mainDocumentURL:nil];
                    NSURLSession *session = [NSURLSession sessionWithConfiguration:c];
                    extra = @"Set-Cookie: new=1\r\nSet-Cookie: newlax=1; SameSite=Lax\r\nSet-Cookie: newstrict=1; SameSite=Strict\r\n";
                    [asked removeAllObjects];
                    load(session, request(path, @{ @"method" : method }), ^(NSURLSessionTask *task) {
                        if (![site isEqualToString:@"-"])
                            task._siteForCookies = [NSURL URLWithString:site] ?: [NSURL URLWithString:@""];
                        if (top)
                            task._isTopLevelNavigation = YES;
                    });
                    NSMutableArray *sent = [NSMutableArray array], *kept = [NSMutableArray array];
                    for (NSString *cookie in asked)
                        [sent addObject:[[[cookie componentsSeparatedByString:@"; "] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "]];
                    for (NSHTTPCookie *k in c.HTTPCookieStorage.cookies)
                        if ([k.name hasPrefix:@"new"])
                            [kept addObject:k.name];
                    [kept sortUsingSelector:@selector(compare:)];
                    printf("  %s %s%s for %s: sent %s; kept %s\n", method.UTF8String, path.UTF8String, top ? ", top" : "", site.length ? site.UTF8String : "an empty site",
                           [sent componentsJoinedByString:@" | "].UTF8String, [kept componentsJoinedByString:@" "].UTF8String);
                    [session invalidateAndCancel];
                }
}

/* a secure cookie, and a page without TLS that sets one of the same name */
static void
secure(void)
{
    printf("secure cookies\n");
    NSURL *https = [NSURL URLWithString:@"https://www.a.test/x/y"], *http = [NSURL URLWithString:@"http://www.a.test/x/y"];
    for (NSString *had in @[ @"k=old; Secure; Path=/", @"k=old; Secure; Path=/x", @"k=old; Secure; Path=/; Domain=a.test", @"k=old; Path=/" ])
        for (NSString *line in @[ @"k=new; Path=/", @"k=new; Path=/x/y", @"k=new; Path=/; Domain=a.test", @"k=new; Path=/; Secure", @"k=new; Path=/; Max-Age=0", @"other=new; Path=/" ]) {
            NSHTTPCookieStorage *jar = [NSURLSessionConfiguration ephemeralSessionConfiguration].HTTPCookieStorage;
            [jar setCookies:[NSHTTPCookie cookiesWithResponseHeaderFields:@{ @"Set-Cookie" : had } forURL:https] forURL:https mainDocumentURL:nil];
            [jar setCookies:[NSHTTPCookie cookiesWithResponseHeaderFields:@{ @"Set-Cookie" : line } forURL:http] forURL:http mainDocumentURL:nil];
            NSMutableArray *all = [NSMutableArray array];
            for (NSHTTPCookie *c in jar.cookies)
                [all addObject:[NSString stringWithFormat:@"%@=%@ %@%@%@", c.name, c.value, c.domain, c.path, c.secure ? @" secure" : @""]];
            [all sortUsingSelector:@selector(compare:)];
            printf("  %s, then by http %s: %s; sent by http %lu, by https %lu\n", had.UTF8String, line.UTF8String, [all componentsJoinedByString:@", "].UTF8String, [jar cookiesForURL:http].count, [jar cookiesForURL:https].count);
        }
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        signal(SIGPIPE, SIG_IGN);
        asked = [NSMutableArray array];
        extra = @"";
        serve();
        caches();
        strict();
        secure();
        sites();
    }
    return 0;
}
