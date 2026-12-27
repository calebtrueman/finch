/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* When NSURLSession uses an HTTP/1.1 connection again, against a server on the loopback interface
   that numbers its connections: the same output on Apple's Foundation and Finch's
   (tools/host-tests.sh). */
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <netinet/in.h>
#include <poll.h>
#include <stdatomic.h>
#include <stdio.h>
#include <sys/socket.h>

static int port;
static atomic_int connections, active, most, requests;

static BOOL say(int fd, NSString *s)
{
    const char *p = s.UTF8String;
    size_t n = strlen(p);
    return send(fd, p, n, 0) == (ssize_t)n;
}

/* One request on a connection; NO: close it. */
static BOOL answer(int fd, int connection, int nth)
{
    char in[16384];
    size_t have = 0;
    char *end = NULL;
    while (have < sizeof in - 1 && !end) {
        ssize_t n = recv(fd, in + have, sizeof in - 1 - have, 0);
        if (n <= 0) return NO;
        have += (size_t)n;
        in[have] = 0;
        end = strstr(in, "\r\n\r\n");
    }
    if (!end) return NO;
    atomic_fetch_add(&requests, 1);
    char *length = strcasestr(in, "content-length: ");
    size_t body = length ? (size_t)atoi(length + 16) : 0, got = have - (size_t)(end + 4 - in);
    while (got < body) {
        ssize_t n = recv(fd, in + have, MIN(sizeof in - 1 - have, body - got), 0);
        if (n <= 0) return NO;
        got += (size_t)n;
    }
    BOOL asksToKeep = strcasestr(in, "connection: keep-alive") != NULL;
    NSArray *words = [[@(in) componentsSeparatedByString:@"\r\n"][0] componentsSeparatedByString:@" "];
    NSString *p = words[1];
    BOOL head = [words[0] isEqual:@"HEAD"];
    NSString *text = [NSString stringWithFormat:@"%@ %d.%d%s", p, connection, nth, asksToKeep ? "" : " (not asked to keep it)"];
    NSString *plain = [NSString stringWithFormat:@"Content-Type: text/plain\r\nX-Where: %d.%d\r\n", connection, nth];
    NSString *sized = [plain stringByAppendingFormat:@"Content-Length: %lu\r\n", (unsigned long)text.length];
    if ([p isEqual:@"/close"]) {
        say(fd, [NSString stringWithFormat:@"HTTP/1.1 200 OK\r\n%@Connection: close\r\n\r\n%@", sized, text]);
        return NO;
    }
    /* says it will close, and doesn't */
    if ([p isEqual:@"/saysclose"])
        return say(fd, [NSString stringWithFormat:@"HTTP/1.1 200 OK\r\n%@Connection: close\r\n\r\n%@", sized, text]);
    if ([p isEqual:@"/toend"]) {
        say(fd, [NSString stringWithFormat:@"HTTP/1.1 200 OK\r\n%@\r\n%@", plain, text]);
        return NO;
    }
    if ([p isEqual:@"/chunked"])
        return say(fd, [NSString stringWithFormat:@"HTTP/1.1 200 OK\r\n%@Transfer-Encoding: chunked\r\n\r\n%lx\r\n%@\r\n0\r\n\r\n", plain,
                                                  (unsigned long)text.length, text]);
    if ([p isEqual:@"/trailers"] || [p isEqual:@"/trailer"] || [p isEqual:@"/unannounced"])
        return say(fd, [NSString stringWithFormat:@"HTTP/1.1 200 OK\r\n%@Transfer-Encoding: chunked\r\n%s\r\n%lx\r\n%@\r\n0\r\n%s\r\n",
                                                  plain, [p hasPrefix:@"/trailer"] ? "Trailer: X-Sum\r\n" : "", (unsigned long)text.length,
                                                  text, [p isEqual:@"/trailers"] ? "X-Sum: 1\r\nX-More: 2\r\n" : "X-Sum: 1\r\n"]);
    if ([p isEqual:@"/old"])
        return say(fd, [NSString stringWithFormat:@"HTTP/1.0 200 OK\r\n%@\r\n%@", sized, text]);
    if ([p isEqual:@"/oldkept"])
        return say(fd, [NSString stringWithFormat:@"HTTP/1.0 200 OK\r\n%@Connection: Keep-Alive\r\n\r\n%@", sized, text]);
    if ([p isEqual:@"/204"]) return say(fd, [NSString stringWithFormat:@"HTTP/1.1 204 None\r\n%@\r\n", plain]);
    if ([p isEqual:@"/404"]) return say(fd, [NSString stringWithFormat:@"HTTP/1.1 404 No\r\n%@\r\n%@", sized, text]);
    if ([p isEqual:@"/interim"])
        return say(fd, [NSString stringWithFormat:@"HTTP/1.1 103 Early Hints\r\nLink: </a>; rel=preload\r\n\r\nHTTP/1.1 200 OK\r\n%@\r\n%@",
                                                  sized, text]);
    if ([p isEqual:@"/redirect"])
        return say(fd, [NSString stringWithFormat:@"HTTP/1.1 302 Found\r\n%@Location: /after\r\n\r\n%@", sized, text]);
    if ([p isEqual:@"/private"] && !strstr(in, "Authorization: "))
        return say(fd, [NSString stringWithFormat:@"HTTP/1.1 401 Who\r\n%@WWW-Authenticate: Basic realm=\"r\"\r\n\r\n%@", sized, text]);
    if ([p isEqual:@"/thenclose"]) {
        say(fd, [NSString stringWithFormat:@"HTTP/1.1 200 OK\r\n%@\r\n%@", sized, text]);
        return NO;
    }
    if ([p isEqual:@"/diesused"] && nth > 1) return NO; /* a connection used before turns out dead */
    if ([p isEqual:@"/dies"]) return NO;
    if ([p isEqual:@"/short"]) {
        say(fd, [NSString stringWithFormat:@"HTTP/1.1 200 OK\r\nContent-Length: 100\r\n\r\n%@", text]);
        return NO;
    }
    if ([p isEqual:@"/slow"]) {
        int now = atomic_fetch_add(&active, 1) + 1, was = atomic_load(&most);
        while (now > was && !atomic_compare_exchange_weak(&most, &was, now))
            ;
        usleep(60000);
        atomic_fetch_sub(&active, 1);
    }
    return say(fd, [NSString stringWithFormat:@"HTTP/1.1 200 OK\r\n%@\r\n%@", sized, head ? @"" : text]);
}

static void start_server(void)
{
    int s = socket(AF_INET, SOCK_STREAM, 0);
    struct sockaddr_in a = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t n = sizeof a;
    bind(s, (struct sockaddr *)&a, sizeof a);
    listen(s, 50);
    getsockname(s, (struct sockaddr *)&a, &n);
    port = ntohs(a.sin_port);
    [NSThread detachNewThreadWithBlock:^{
        for (;;) {
            int fd = accept(s, NULL, NULL), on = 1;
            if (fd < 0) continue;
            setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &on, sizeof on);
            int number = atomic_fetch_add(&connections, 1) + 1;
            [NSThread detachNewThreadWithBlock:^{
                BOOL more = YES;
                for (int i = 1; more; i++)
                    @autoreleasepool { more = answer(fd, number, i); }
                close(fd);
            }];
        }
    }];
}

@interface Delegate : NSObject <NSURLSessionTaskDelegate> {
  @public
    NSMutableString *metrics;
}
@end
@implementation Delegate
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didReceiveChallenge:(NSURLAuthenticationChallenge *)c
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))handler
{
    handler(NSURLSessionAuthChallengeUseCredential,
            [NSURLCredential credentialWithUser:@"user" password:@"pass" persistence:NSURLCredentialPersistenceNone]);
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didFinishCollectingMetrics:(NSURLSessionTaskMetrics *)m
{
    for (NSURLSessionTaskTransactionMetrics *x in m.transactionMetrics)
        [metrics appendFormat:@" %s%s", x.reusedConnection ? "reused" : "new", x.connectStartDate ? ", connected" : ""];
}
@end

static Delegate *delegate;
static NSURLSession *session;

static void begin(const char *what)
{
    [session finishTasksAndInvalidate];
    atomic_store(&connections, 0);
    delegate = [Delegate new];
    NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
    c.URLCache = nil;
    session = [NSURLSession sessionWithConfiguration:c delegate:delegate delegateQueue:nil];
    printf("== %s\n", what);
}

static void load(NSString *what)
{
    @autoreleasepool {
        NSArray *words = [what componentsSeparatedByString:@" "];
        NSMutableURLRequest *r =
            [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d%@", port, words[1]]]];
        r.HTTPMethod = words[0];
        if ([words[0] isEqual:@"POST"]) r.HTTPBody = [@"some body" dataUsingEncoding:NSUTF8StringEncoding];
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        delegate->metrics = [NSMutableString string];
        [[session dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *q, NSError *e) {
            printf("%s: %ld [%s] at %s, error %ld;%s\n", what.UTF8String, (long)((NSHTTPURLResponse *)q).statusCode,
                   [[NSString alloc] initWithData:d ?: [NSData data] encoding:NSUTF8StringEncoding].UTF8String,
                   [(NSHTTPURLResponse *)q valueForHTTPHeaderField:@"X-Where"].UTF8String ?: "-", (long)e.code,
                   delegate->metrics.UTF8String);
            dispatch_semaphore_signal(done);
        }] resume];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
        usleep(30000); /* (the connection goes back, or its end is seen) */
    }
}

static void many(int count, int perHost)
{
    @autoreleasepool {
        atomic_store(&connections, 0), atomic_store(&most, 0);
        NSURLSessionConfiguration *c = NSURLSessionConfiguration.ephemeralSessionConfiguration;
        c.URLCache = nil;
        printf("== %d at once, limit %ld", count, (long)c.HTTPMaximumConnectionsPerHost);
        if (perHost) c.HTTPMaximumConnectionsPerHost = perHost, printf(" set to %d", perHost);
        NSURLSession *s = [NSURLSession sessionWithConfiguration:c];
        dispatch_group_t g = dispatch_group_create();
        __block int right = 0;
        for (int i = 0; i < count; i++) {
            dispatch_group_enter(g);
            NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/slow", port]];
            [[s dataTaskWithURL:u completionHandler:^(NSData *d, NSURLResponse *q, NSError *e) {
                right += d.length > 0 && !e;
                dispatch_group_leave(g);
            }] resume];
        }
        dispatch_group_wait(g, DISPATCH_TIME_FOREVER);
        printf(": %d right, %d connections, %d at a time\n", right, atomic_load(&connections), atomic_load(&most));
        [s finishTasksAndInvalidate];
    }
}

int main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        Dl_info info;
        dladdr((__bridge const void *)[NSURLSession class], &info);
        fprintf(stderr, "%s\n", info.dli_fname);
        start_server();
        NSDictionary *runs = @{
            @"kept" : @"GET /a|GET /b|HEAD /c|GET /d|POST /e|GET /f|PUT /g|GET /chunked|GET /h|GET /trailers|GET /i|GET /trailer|GET /i|GET /unannounced|GET /i|GET /204|GET /j|"
                       "GET /404|GET /k|GET /interim|GET /l|GET /redirect|GET /m|GET /private|GET /n",
            @"closed" : @"GET /a|GET /close|GET /b|GET /saysclose|GET /c|GET /toend|GET /d|GET /old|GET /e|GET /oldkept|GET /f",
            @"closed while idle" : @"GET /thenclose|GET /a|GET /thenclose|POST /b",
            @"dead when used" : @"GET /a|GET /diesused|GET /b|HEAD /diesused|GET /c|PUT /diesused|GET /d|DELETE /diesused|GET /e|POST /diesused|GET /f",
            @"dead at once" : @"GET /dies|GET /a|POST /dies|GET /b|GET /short|GET /c",
        };
        for (NSString *name in [runs.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            begin(name.UTF8String);
            for (NSString *what in [runs[name] componentsSeparatedByString:@"|"]) load(what);
        }
        many(20, 0);
        many(9, 2);
        many(5, 1);
    }
    return 0;
}
