/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * NSURLConnection's delegate, from a server on this machine: a redirection, data as it comes, a password,
 * what waits while callbacks are deferred, failures; and the calls WebKit makes of the loading classes.
 */
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <dlfcn.h>
#include <netinet/in.h>
#include <pthread.h>
#include <sys/socket.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

@interface NSURLConnection (Private)
- (id)_initWithRequest:(NSURLRequest *)r delegate:(id)d usesCache:(BOOL)c maxContentLength:(long long)m
      startImmediately:(BOOL)s connectionProperties:(NSDictionary *)p;
- (void)setDefersCallbacks:(BOOL)f;
@end
@interface NSString (Private)
- (BOOL)_web_looksLikeIPAddress;
@end
@interface NSError (Private)
- (NSString *)_web_localizedDescription;
@end
@interface NSURL (Private)
+ (NSURL *)_web_URLWithString:(NSString *)s relativeToURL:(NSURL *)u;
@end
@interface NSURLRequest (Private)
- (BOOL)_useEnhancedPrivacyMode;
- (void)_setUseEnhancedPrivacyMode:(BOOL)f;
@end

static int port;

static void
say(int fd, const char *s)
{
    send(fd, s, strlen(s), 0);
}

static void *
serve(void *arg)
{
    int listener = *(int *)arg;
    for (;;) {
        int fd = accept(listener, NULL, NULL);
        if (fd < 0)
            return NULL;
        int on = 1;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof(on));
        char in[8192] = "";
        size_t have = 0;
        ssize_t n;
        while (!strstr(in, "\r\n\r\n") && (n = recv(fd, in + have, sizeof(in) - 1 - have, 0)) > 0)
            in[have += (size_t)n] = 0;
        if (strstr(in, "POST"))
            while (!strstr(in, "the end") && (n = recv(fd, in + have, sizeof(in) - 1 - have, 0)) > 0)
                in[have += (size_t)n] = 0;
        if (strstr(in, " /moved ")) {
            say(fd, "HTTP/1.1 302 Found\r\nLocation: /parts\r\nContent-Length: 0\r\nConnection: close\r\n\r\n");
        } else if (strstr(in, " /parts ")) {
            say(fd, "HTTP/1.1 200 OK\r\nContent-Type: text/plain; charset=utf-8\r\nContent-Length: 10\r\nConnection: close\r\n\r\nfirst");
            usleep(200000);
            say(fd, "later");
        } else if (strstr(in, " /secret ")) {
            if (strstr(in, "Authorization: Basic dTpw"))
                say(fd, "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 2\r\nConnection: close\r\n\r\nin");
            else
                say(fd, "HTTP/1.1 401 No\r\nWWW-Authenticate: Basic realm=\"door\"\r\nContent-Length: 3\r\nConnection: close\r\n\r\nout");
        } else if (strstr(in, "POST /post ")) {
            say(fd, "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 4\r\nConnection: close\r\n\r\ndone");
        }
        close(fd);
    }
}

@interface Watcher : NSObject <NSURLConnectionDataDelegate> {
@public
    NSMutableData *data;
    BOOL over, stopRedirects, wrongFirst;
}
@end

@implementation Watcher
- (NSURLRequest *)connection:(NSURLConnection *)c willSendRequest:(NSURLRequest *)r redirectResponse:(NSURLResponse *)from
{
    if (from)
        printf("  redirected from %s (%ld) to %s\n", from.URL.path.UTF8String, (long)[(NSHTTPURLResponse *)from statusCode], r.URL.path.UTF8String);
    return from && stopRedirects ? nil : r;
}
- (void)connection:(NSURLConnection *)c didReceiveAuthenticationChallenge:(NSURLAuthenticationChallenge *)challenge
{
    printf("  challenge: %s, realm %s, failures %ld\n", challenge.protectionSpace.authenticationMethod.UTF8String,
           challenge.protectionSpace.realm.UTF8String, (long)challenge.previousFailureCount);
    if (challenge.previousFailureCount > 1)
        [challenge.sender cancelAuthenticationChallenge:challenge];
    else
        [challenge.sender useCredential:[NSURLCredential credentialWithUser:@"u" password:wrongFirst && !challenge.previousFailureCount ? @"no" : @"p"
                                                                persistence:NSURLCredentialPersistenceNone]
             forAuthenticationChallenge:challenge];
}
- (void)connection:(NSURLConnection *)c didReceiveResponse:(NSURLResponse *)r
{
    data = [NSMutableData new];
    printf("  response %s %ld, %s, %lld bytes, on the main thread %d\n", r.URL.path.UTF8String,
           [r isKindOfClass:[NSHTTPURLResponse class]] ? (long)[(NSHTTPURLResponse *)r statusCode] : 0L, r.MIMEType.UTF8String,
           r.expectedContentLength, [NSThread isMainThread]);
}
- (void)connection:(NSURLConnection *)c didReceiveData:(NSData *)d { [data appendData:d]; }
- (void)connection:(NSURLConnection *)c didSendBodyData:(NSInteger)n totalBytesWritten:(NSInteger)t totalBytesExpectedToWrite:(NSInteger)e
{
    if (t == e)
        printf("  sent all %ld bytes\n", (long)e);
}
- (void)connectionDidFinishLoading:(NSURLConnection *)c
{
    printf("  finished: \"%s\"\n", [[NSString alloc] initWithData:data encoding:NSUTF8StringEncoding].UTF8String);
    over = YES;
}
- (void)connection:(NSURLConnection *)c didFailWithError:(NSError *)e
{
    printf("  failed: %s %ld\n", e.domain.UTF8String, (long)e.code);
    over = YES;
}
@end

/* Notes what it hears, slowly at first. */
@interface InOrder : NSObject <NSURLConnectionDataDelegate> {
@public
    NSMutableString *said;
    BOOL over;
}
@end

@implementation InOrder
- (void)connection:(NSURLConnection *)c didReceiveResponse:(NSURLResponse *)r
{
    usleep(20000);
    said = [@"response " mutableCopy];
}
- (void)connection:(NSURLConnection *)c didReceiveData:(NSData *)d
{
    usleep(5000);
    [said appendString:@"data "];
}
- (void)connectionDidFinishLoading:(NSURLConnection *)c
{
    [said appendString:@"end "];
    over = YES;
}
- (void)connection:(NSURLConnection *)c didFailWithError:(NSError *)e { over = YES; }
@end

static NSMutableURLRequest *
request(NSString *path)
{
    return [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d%@", port, path]]
                                   cachePolicy:NSURLRequestReloadIgnoringLocalCacheData timeoutInterval:20];
}

static void
spin(NSTimeInterval most, BOOL *until)
{
    NSDate *end = [NSDate dateWithTimeIntervalSinceNow:most];
    while (!(until && *until) && end.timeIntervalSinceNow > 0)
        [[NSRunLoop currentRunLoop] runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
}

static Watcher *
load(const char *what, NSURLRequest *r, void (^set)(Watcher *))
{
    printf("%s\n", what);
    Watcher *w = [Watcher new];
    if (set)
        set(w);
    NSURLConnection *c = [[NSURLConnection alloc] initWithRequest:r delegate:w];
    spin(20, &w->over);
    (void)c;
    return w;
}

int
main(void)
{
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge void *)[NSURLConnection class], &info);
        printf("%s\n", info.dli_fname);
        [NSURLCache setSharedURLCache:[[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:0 directoryURL:nil]];
        static int fd;
        fd = socket(AF_INET, SOCK_STREAM, 0);
        struct sockaddr_in a = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
        socklen_t n = sizeof(a);
        bind(fd, (struct sockaddr *)&a, n);
        listen(fd, 8);
        getsockname(fd, (struct sockaddr *)&a, &n);
        port = ntohs(a.sin_port);
        pthread_t t;
        pthread_create(&t, NULL, serve, &fd);

        Watcher *w;
        load("a redirection, then data in two parts", request(@"/moved"), nil);
        load("a redirection refused", request(@"/moved"), ^(Watcher *v) { v->stopRedirects = YES; });
        load("a password", request(@"/secret"), nil);
        load("a wrong one first", request(@"/secret"), ^(Watcher *v) { v->wrongFirst = YES; });
        NSMutableURLRequest *post = request(@"/post");
        post.HTTPMethod = @"POST";
        post.HTTPBody = [@"some body, the end" dataUsingEncoding:NSUTF8StringEncoding];
        load("a body", post, nil);
        load("about:", [NSURLRequest requestWithURL:[NSURL URLWithString:@"about:blank"]], nil);
        load("a file that isn't there", [NSURLRequest requestWithURL:[NSURL fileURLWithPath:@"/nonexistent/finch"]], nil);
        load("a scheme nobody has", [NSURLRequest requestWithURL:[NSURL URLWithString:@"finchnone:x"]], nil);

        printf("callbacks deferred\n");
        w = [Watcher new];
        NSURLConnection *c = [[NSURLConnection alloc] _initWithRequest:request(@"/parts") delegate:w usesCache:NO maxContentLength:0
                                                      startImmediately:NO connectionProperties:nil];
        c.defersCallbacks = YES;
        [c scheduleInRunLoop:[NSRunLoop currentRunLoop] forMode:NSDefaultRunLoopMode];
        [c start];
        spin(0.6, NULL);
        printf("  heard while deferred %d\n", w->data != nil || w->over);
        c.defersCallbacks = NO;
        spin(20, &w->over);

        printf("on a queue that runs many at once\n");
        NSOperationQueue *queue = [NSOperationQueue new];
        queue.maxConcurrentOperationCount = 16;
        NSMutableArray<InOrder *> *many = [NSMutableArray array];
        for (int i = 0; i < 20; i++) {
            InOrder *o = [InOrder new];
            [many addObject:o];
            c = [[NSURLConnection alloc] initWithRequest:request(@"/secret") delegate:o startImmediately:NO];
            [c setDelegateQueue:queue];
            [c start];
        }
        int finished = 0;
        for (InOrder *o in many) {
            spin(20, &o->over);
            finished += [o->said isEqualToString:@"response data end "];
        }
        printf("  in order %d of %lu\n", finished, many.count);

        printf("cancelled\n");
        w = [Watcher new];
        c = [[NSURLConnection alloc] initWithRequest:request(@"/parts") delegate:w];
        [c cancel];
        spin(0.5, NULL);
        printf("  heard after cancelling %d\n", w->data != nil || w->over);

        printf("what it can load:");
        for (NSString *s in @[ @"about:blank", @"applewebdata://x/", @"data:,x", @"file:///x", @"blob:x", @"javascript:1", @"HTTP://a", @"mailto:a@b", @"/x" ])
            printf(" %s=%d", s.UTF8String, [NSURLConnection canHandleRequest:[NSURLRequest requestWithURL:[NSURL URLWithString:s]]]);
        printf("\naddresses:");
        for (NSString *s in @[ @"1.2.3.4", @"1.2.3", @"01.2.3.4", @"256.1.1.1", @"a.b", @"[::1]", @"::1", @"fe80::1%en0", @"1.2.3.4.", @"", @"1.2..4", @"::ffff:1.2.3.4", @"12:34", @"1.2.3.4a" ])
            printf(" %s=%d", s.UTF8String, [s _web_looksLikeIPAddress]);
        printf("\n");
        for (NSNumber *code in @[ @-999, @-1001, @-1003, @-1100, @-1202, @-5 ])
            printf("%d: %s\n", code.intValue, [[NSError errorWithDomain:NSURLErrorDomain code:code.integerValue userInfo:nil] _web_localizedDescription].UTF8String);
        for (NSString *s in @[ @"a b", @" http://x/ y ", @"http://\u00e9.com/\u00e9", @"%zz" ])
            printf("%s\n", [NSURL _web_URLWithString:s relativeToURL:[NSURL URLWithString:@"http://h/p"]].absoluteString.UTF8String);
        NSMutableURLRequest *r = request(@"/");
        BOOL before = r._useEnhancedPrivacyMode;
        [r _setUseEnhancedPrivacyMode:YES];
        printf("privacy mode %d %d, in a copy %d\n", before, r._useEnhancedPrivacyMode, ((NSURLRequest *)[r copy])._useEnhancedPrivacyMode);
    }
    return 0;
}
