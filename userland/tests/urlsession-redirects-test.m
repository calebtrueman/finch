/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What goes along when a server sends a request elsewhere: passwords, cookies and other headers, to another port,
 * host or scheme, and which schemes a redirect may lead to. The servers are on the loopback interface: two for http
 * and one for https, whose certificate the test accepts. They write down what they were asked.
 */
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <dlfcn.h>
#include <netinet/in.h>
#include <openssl/ssl.h>
#include <sys/socket.h>
#include <unistd.h>

int http2_test_server_start(void);
SSL_CTX *http2_test_server_context(void);
void http2_test_server_offer(int h2);

static int ports[3]; /* http, http, https */
static NSMutableArray *asked;
static NSString *target; /* where /go leads */
static int status = 302;
static BOOL elsewhere, finch; /* the redirect leads to another server; Finch's Foundation */

static NSString *
answer(int which, NSString *head)
{
    NSArray *lines = [head componentsSeparatedByString:@"\r\n"], *words = [lines[0] componentsSeparatedByString:@" "];
    NSMutableDictionary *fields = [NSMutableDictionary dictionary];
    for (NSString *line in lines) {
        NSRange colon = [line rangeOfString:@": "];
        if (colon.length && line != lines[0])
            fields[[line substringToIndex:colon.location].lowercaseString] = [line substringFromIndex:NSMaxRange(colon)];
    }
    NSString *path = words.count > 1 ? words[1] : @"?";
    NSMutableString *note = [NSMutableString stringWithFormat:@"    %@ %@ at %@", words[0], path, @[ @"first", @"second", @"https" ][which]];
    for (NSString *f in @[ @"authorization", @"cookie", @"x-token", @"origin", @"referer", @"content-type", @"content-length" ])
        if (fields[f])
            [note appendFormat:@", %@ %@", f, fields[f]];
    /* (Proxy-Authorization, which macOS sends to servers too and Finch only to proxies, isn't noted.)
       macOS sends the session's Authorization and the request's own Cookie to any server. Finch doesn't, and says so here if it does. */
    if (elsewhere && fields[@"x-token"] && [fields[@"cookie"] isEqualToString:@"from=redirect"]) /* (the other server's by right, but only where there is no other) */
        [note replaceOccurrencesOfString:@", cookie from=redirect" withString:@"" options:0 range:NSMakeRange(0, note.length)];
    BOOL secret = [fields[@"authorization"] hasPrefix:@"all-"] || [fields[@"cookie"] hasSuffix:@"-cookie"];
    if (elsewhere && [path hasPrefix:@"/end"] && secret) {
        note = [NSMutableString stringWithFormat:@"    %@ %@ at %@", words[0], path, @[ @"first", @"second", @"https" ][which]];
        if (finch)
            [note appendString:@" with SECRETS FOR ANOTHER"];
        if (fields[@"x-token"])
            [note appendFormat:@", x-token %@", fields[@"x-token"]];
        if (fields[@"referer"])
            [note appendFormat:@", referer %@", fields[@"referer"]];
    }
    for (int i = 0; i < 3; i++) /* (ports are chance) */
        [note replaceOccurrencesOfString:[NSString stringWithFormat:@":%d", ports[i]] withString:@[ @":first", @":second", @":https" ][i] options:0 range:NSMakeRange(0, note.length)];
    /* (macOS asks again, as before, when there is no password: once is enough here) */
    @synchronized(asked) {
        if (![asked.lastObject isEqualToString:note])
            [asked addObject:note];
    }
    if ([path hasPrefix:@"/go"])
        return [NSString stringWithFormat:@"HTTP/1.1 %d Go\r\nLocation: %@\r\nSet-Cookie: from=redirect; Path=/\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", status, target];
    if ([path hasPrefix:@"/locked"] && !fields[@"authorization"])
        return @"HTTP/1.1 401 No\r\nWWW-Authenticate: Basic realm=\"r\"\r\nContent-Length: 0\r\nConnection: close\r\n\r\n";
    if ([path hasPrefix:@"/lockedgo"])
        return [NSString stringWithFormat:@"HTTP/1.1 302 Go\r\nLocation: %@\r\nContent-Length: 0\r\nConnection: close\r\n\r\n", target];
    return @"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nContent-Length: 4\r\nConnection: close\r\n\r\ndone";
}

static void
serve(int which)
{
    int s = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t n = sizeof a;
    if (bind(s, (struct sockaddr *)&a, sizeof a) || listen(s, 16) || getsockname(s, (struct sockaddr *)&a, &n))
        exit(2);
    ports[which] = ntohs(a.sin_port);
    [NSThread detachNewThreadWithBlock:^{
        for (int fd; (fd = accept(s, NULL, NULL)) >= 0;) {
            dispatch_async(dispatch_get_global_queue(0, 0), ^{
                @autoreleasepool {
                    SSL *ssl = NULL;
                    if (which == 2) {
                        ssl = SSL_new(http2_test_server_context());
                        BIO *bio = BIO_new_fd(fd, BIO_NOCLOSE);
                        SSL_set_bio(ssl, bio, bio);
                    }
                    NSMutableData *in = [NSMutableData data];
                    char b[4096];
                    NSRange end = {0, 0};
                    int got = 1;
                    if (!ssl || SSL_accept(ssl) == 1)
                        while (!end.length && (got = ssl ? SSL_read(ssl, b, sizeof b) : (int)read(fd, b, sizeof b)) > 0) {
                            [in appendBytes:b length:(NSUInteger)got];
                            end = [in rangeOfData:[NSData dataWithBytes:"\r\n\r\n" length:4] options:0 range:NSMakeRange(0, in.length)];
                        }
                    if (end.length) {
                        NSString *head = [[NSString alloc] initWithData:[in subdataWithRange:NSMakeRange(0, end.location)] encoding:NSUTF8StringEncoding];
                        const char *out = answer(which, head).UTF8String;
                        if (ssl)
                            SSL_write(ssl, out, (int)strlen(out)), SSL_shutdown(ssl);
                        else
                            write(fd, out, strlen(out));
                    }
                    if (ssl)
                        SSL_free(ssl);
                    shutdown(fd, SHUT_WR);
                    usleep(20000);
                    close(fd);
                }
            });
        }
    }];
}

@interface Delegate : NSObject <NSURLSessionDataDelegate>
@property BOOL quiet;
@property NSURLCredential *give;
@property dispatch_semaphore_t done;
@end

@implementation Delegate
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didReceiveChallenge:(NSURLAuthenticationChallenge *)c
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))answer
{
    if ([c.protectionSpace.authenticationMethod isEqualToString:NSURLAuthenticationMethodServerTrust]) {
        answer(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialForTrust:c.protectionSpace.serverTrust]);
        return;
    }
    int port = (int)c.protectionSpace.port;
    printf("    asked for a password: %s at %s, proposed %s, failures %ld\n", c.protectionSpace.host.UTF8String,
           port == ports[0] ? "first" : port == ports[1] ? "second" : "https", c.proposedCredential.user.UTF8String ?: "none", (long)c.previousFailureCount);
    if (self.give && c.previousFailureCount == 0 && port == ports[0] && [c.protectionSpace.host isEqualToString:@"127.0.0.1"])
        answer(NSURLSessionAuthChallengeUseCredential, self.give);
    else
        answer(NSURLSessionAuthChallengePerformDefaultHandling, nil);
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t willPerformHTTPRedirection:(NSHTTPURLResponse *)r newRequest:(NSURLRequest *)n
    completionHandler:(void (^)(NSURLRequest *))answer
{
    NSMutableArray *names = [NSMutableArray array];
    for (NSString *f in @[ @"Authorization", @"Content-Type", @"Origin", @"Proxy-Authorization", @"Referer", @"X-Token" ])
        if ([n valueForHTTPHeaderField:f] && !(elsewhere && [[n valueForHTTPHeaderField:f] hasPrefix:@"all-a"]))
            [names addObject:f];
    printf("    may go to %s with %s\n", n.URL.scheme.UTF8String, [names componentsJoinedByString:@" "].UTF8String);
    answer(n);
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e
{
    /* (what a data: URL gives after a redirect says it's 200 on macOS, and has no status when loaded by itself) */
    BOOL web = [t.currentRequest.URL.scheme hasPrefix:@"http"];
    printf("    ended with %ld, error %ld\n", web || e ? (long)[(NSHTTPURLResponse *)([t.response isKindOfClass:[NSHTTPURLResponse class]] ? t.response : nil) statusCode] : 200L, (long)e.code);
    dispatch_semaphore_signal(self.done);
}
@end

static NSString *
at(int which, NSString *host, NSString *path)
{
    return [NSString stringWithFormat:@"%@://%@:%d%@", which == 2 ? @"https" : @"http", host, ports[which], path];
}

static void
get(NSString *what, NSString *from, NSString *to, NSString *method, NSURLCredential *give, void (^prepare)(NSMutableURLRequest *, NSURLSessionConfiguration *))
{
    printf("  %s\n", what.UTF8String);
    target = to;
    NSURL *a = [NSURL URLWithString:from], *b = [NSURL URLWithString:to];
    elsewhere = ![a.host isEqualToString:b.host] || ![a.port isEqual:b.port] || ![a.scheme isEqualToString:b.scheme];
    Delegate *d = [Delegate new];
    d.done = dispatch_semaphore_create(0);
    d.give = give;
    NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    c.connectionProxyDictionary = @{};
    c.timeoutIntervalForRequest = 20;
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:from]];
    r.HTTPMethod = method;
    if (prepare)
        prepare(r, c);
    NSURLSession *s = [NSURLSession sessionWithConfiguration:c delegate:d delegateQueue:nil];
    [[s dataTaskWithRequest:r] resume];
    dispatch_semaphore_wait(d.done, DISPATCH_TIME_FOREVER);
    [s invalidateAndCancel];
    @synchronized(asked) {
        printf("%s\n", [asked componentsJoinedByString:@"\n"].UTF8String);
        [asked removeAllObjects];
    }
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        signal(SIGPIPE, SIG_IGN);
        asked = [NSMutableArray array];
        Dl_info info;
        finch = dladdr((__bridge void *)[NSURLSession class], &info) && strncmp(info.dli_fname, "/System/", 8) != 0;
        if (http2_test_server_start() < 0)
            return 2;
        http2_test_server_offer(0);
        for (int i = 0; i < 3; i++)
            serve(i);
        NSString *here = @"127.0.0.1", *other = @"localhost";
        void (^headers)(NSMutableURLRequest *, NSURLSessionConfiguration *) = ^(NSMutableURLRequest *r, NSURLSessionConfiguration *c) {
            for (NSString *f in @[ @"Authorization", @"Proxy-Authorization", @"Cookie", @"X-Token", @"Origin", @"Referer" ])
                [r setValue:[@"my-" stringByAppendingString:f.lowercaseString] forHTTPHeaderField:f];
        };
        void (^session)(NSMutableURLRequest *, NSURLSessionConfiguration *) = ^(NSMutableURLRequest *r, NSURLSessionConfiguration *c) {
            c.HTTPAdditionalHeaders = @{ @"Authorization" : @"all-authorization", @"Cookie" : @"all-cookie", @"X-Token" : @"all-token" };
        };
        NSArray *places = @[
            @[ @"the same server", at(0, here, @"/go"), at(0, here, @"/end") ], @[ @"another port", at(0, here, @"/go"), at(1, here, @"/end") ],
            @[ @"another host", at(0, here, @"/go"), at(1, other, @"/end") ], @[ @"another host, the same port", at(0, here, @"/go"), at(0, other, @"/end") ],
            @[ @"http to https", at(0, other, @"/go"), at(2, other, @"/end") ], @[ @"https to http", at(2, other, @"/go"), at(0, other, @"/end") ],
            @[ @"https to https", at(2, other, @"/go"), at(2, other, @"/end") ]
        ];
        for (NSArray *p in places) {
            get([p[0] stringByAppendingString:@": the request's headers"], p[1], p[2], @"GET", nil, headers);
            get([p[0] stringByAppendingString:@": the session's headers"], p[1], p[2], @"GET", nil, session);
        }
        for (NSNumber *code in @[ @301, @302, @303, @307, @308 ]) {
            status = code.intValue;
            get([NSString stringWithFormat:@"a form, %@", code], at(0, here, @"/go"), at(1, other, @"/end"), @"POST", nil, ^(NSMutableURLRequest *r, NSURLSessionConfiguration *c) {
                r.HTTPBody = [@"secret=1" dataUsingEncoding:NSUTF8StringEncoding];
                [r setValue:@"my-type" forHTTPHeaderField:@"Content-Type"];
                [r setValue:@"my-authorization" forHTTPHeaderField:@"Authorization"];
            });
        }
        status = 302;
        for (NSString *to in @[ @"file:///etc/hosts", @"data:text/plain,hello", @"about:blank", @"javascript:1", @"nothing://x/", @"//localhost:9/", @"" ])
            get([@"to " stringByAppendingString:to.length ? to : @"nowhere"], at(0, here, @"/go"), to, @"GET", nil, nil);
        NSURLCredential *mine = [NSURLCredential credentialWithUser:@"me" password:@"secret" persistence:NSURLCredentialPersistenceNone];
        NSURLCredential *kept = [NSURLCredential credentialWithUser:@"kept" password:@"secret" persistence:NSURLCredentialPersistenceForSession];
        for (NSURLCredential *c in @[ mine, kept ]) {
            printf(" %s\n", c.user.UTF8String);
            get(@"a password, and then the same server", at(0, here, @"/lockedgo"), at(0, here, @"/locked"), @"GET", c, nil);
            get(@"a password, and then another port", at(0, here, @"/lockedgo"), at(1, here, @"/locked"), @"GET", c, nil);
            get(@"a password, and then another host", at(0, here, @"/lockedgo"), at(1, other, @"/locked"), @"GET", c, nil);
            get(@"a password, and then an open page elsewhere", at(0, here, @"/lockedgo"), at(1, other, @"/end"), @"GET", c, nil);
        }
        NSString *named = [at(0, here, @"/lockedgo") stringByReplacingOccurrencesOfString:@"://" withString:@"://user:pass@"];
        get(@"a password in the address, and then another port", named, at(1, here, @"/locked"), @"GET", nil, nil);
        get(@"a password in the address, and then another host", named, at(1, other, @"/locked"), @"GET", nil, nil);
        get(@"a password in the redirect", at(0, here, @"/go"), [at(1, other, @"/locked") stringByReplacingOccurrencesOfString:@"://" withString:@"://user:pass@"], @"GET", nil, nil);
    }
    return 0;
}
