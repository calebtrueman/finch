/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* NSURLSession over HTTP/3, against http3-test-server.c, and http2-test-server.c on the same port, on
   the loopback interface: the same output on Apple's Foundation and Finch's (tools/host-tests.sh). */
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <stdio.h>

int http2_test_server_start(void);
void http2_test_server_alt_svc(const char *value);
int http2_test_server_connections(void);
int http3_test_server_start(int port);
void http3_test_server_block(int on);
void http3_test_server_garble(int most);
int http3_test_server_connections(void);
int http3_test_server_requests(void);
int http3_test_server_early(void);

static NSString *base;

/* A dictionary by task, used on the main thread and the delegates' queues. */
@interface Shared : NSObject
- (id)objectForKeyedSubscript:(NSNumber *)key;
- (void)setObject:(id)object forKeyedSubscript:(NSNumber *)key;
@end
@implementation Shared {
    NSMutableDictionary *objects;
}
- (id)objectForKeyedSubscript:(NSNumber *)key
{
    @synchronized(self) {
        return objects[key];
    }
}
- (void)setObject:(id)object forKeyedSubscript:(NSNumber *)key
{
    @synchronized(self) {
        if (!objects) objects = [NSMutableDictionary new];
        objects[key] = object;
    }
}
@end

@interface Delegate : NSObject <NSURLSessionDataDelegate, NSURLSessionDownloadDelegate> {
  @public
    Shared *log, *bodies, *done, *metrics;
    NSURLSessionAuthChallengeDisposition disposition;
    NSTimeInterval thinks; /* before it answers about a certificate */
    int trusts;
}
@end
@implementation Delegate
- (instancetype)init
{
    if ((self = [super init])) {
        log = [Shared new];
        bodies = [Shared new];
        done = [Shared new];
        metrics = [Shared new];
        disposition = NSURLSessionAuthChallengeUseCredential;
    }
    return self;
}
- (void)add:(NSString *)line to:(NSURLSessionTask *)task
{
    if (!log[@(task.taskIdentifier)]) log[@(task.taskIdentifier)] = [NSMutableString string];
    [log[@(task.taskIdentifier)] appendFormat:@"  %@\n", line];
}
- (void)URLSession:(NSURLSession *)session didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))handler
{
    trusts++;
    [NSThread sleepForTimeInterval:thinks];
    handler(disposition, [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust]);
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didReceiveChallenge:(NSURLAuthenticationChallenge *)challenge
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))handler
{
    if (challenge.protectionSpace.serverTrust) {
        [self URLSession:session didReceiveChallenge:challenge completionHandler:handler];
        return;
    }
    [self add:[NSString stringWithFormat:@"challenge %@ realm %@ failures %ld", challenge.protectionSpace.authenticationMethod,
                                         challenge.protectionSpace.realm, (long)challenge.previousFailureCount] to:task];
    handler(NSURLSessionAuthChallengeUseCredential,
            [NSURLCredential credentialWithUser:@"user" password:@"pass" persistence:NSURLCredentialPersistenceNone]);
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task willPerformHTTPRedirection:(NSHTTPURLResponse *)response
        newRequest:(NSURLRequest *)request completionHandler:(void (^)(NSURLRequest *))handler
{
    [self add:[NSString stringWithFormat:@"redirect %ld to %@", (long)response.statusCode, request.URL.path] to:task];
    handler(request);
}
- (void)URLSession:(NSURLSession *)session dataTask:(NSURLSessionDataTask *)task didReceiveData:(NSData *)data
{
    if (!bodies[@(task.taskIdentifier)]) bodies[@(task.taskIdentifier)] = [NSMutableData data];
    [bodies[@(task.taskIdentifier)] appendData:data];
}
- (void)URLSession:(NSURLSession *)session downloadTask:(NSURLSessionDownloadTask *)task didFinishDownloadingToURL:(NSURL *)url
{
    bodies[@(task.taskIdentifier)] = [NSMutableData dataWithContentsOfURL:url];
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didFinishCollectingMetrics:(NSURLSessionTaskMetrics *)m
{
    NSURLSessionTaskTransactionMetrics *last = m.transactionMetrics.lastObject;
    metrics[@(task.taskIdentifier)] = [NSString stringWithFormat:@"%@ reused %d tls %x from %@ connected %d secured %d", last.networkProtocolName,
                                       last.isReusedConnection, last.negotiatedTLSProtocolVersion.intValue, last.remoteAddress,
                                       last.connectStartDate && last.connectEndDate, last.secureConnectionStartDate && last.secureConnectionEndDate];
}
- (void)URLSession:(NSURLSession *)session task:(NSURLSessionTask *)task didCompleteWithError:(NSError *)error
{
    if (error) [self add:[NSString stringWithFormat:@"error %@ %ld", error.domain, (long)error.code] to:task];
    dispatch_semaphore_signal(done[@(task.taskIdentifier)]);
}
@end

static unsigned long
hash(NSData *data)
{
    unsigned long h = 5381;
    const unsigned char *p = data.bytes;
    for (NSUInteger i = 0; i < data.length; ++i) h = h * 33 + p[i];
    return h;
}

static void
start(Delegate *d, NSURLSessionTask *task)
{
    d->done[@(task.taskIdentifier)] = dispatch_semaphore_create(0);
    [task resume];
}

static BOOL
finish(Delegate *d, NSURLSessionTask *task)
{
    return dispatch_semaphore_wait(d->done[@(task.taskIdentifier)], dispatch_time(DISPATCH_TIME_NOW, 30 * NSEC_PER_SEC)) == 0;
}

static NSString *
text(Delegate *d, NSURLSessionTask *task)
{
    return [[NSString alloc] initWithData:d->bodies[@(task.taskIdentifier)] ?: [NSData data] encoding:NSUTF8StringEncoding];
}

static void
report(Delegate *d, NSURLSessionTask *task, const char *what)
{
    NSNumber *key = @(task.taskIdentifier);
    BOOL ended = finish(d, task);
    NSHTTPURLResponse *r = (NSHTTPURLResponse *)task.response;
    printf("%s: %s\n%s", what, ended ? "ended" : "STILL RUNNING", [d->log[key] UTF8String] ?: "");
    if (task.error) return; /* (a response cut short: macOS may or may not have shown it yet) */
    printf("  metrics %s\n", [d->metrics[key] UTF8String]);
    printf("  status %ld path %s expected %lld type %s\n", (long)r.statusCode, r.URL.path.UTF8String, r.expectedContentLength, r.MIMEType.UTF8String ?: "-");
    for (NSString *k in [r.allHeaderFields.allKeys sortedArrayUsingSelector:@selector(compare:)])
        printf("  %s: %s\n", k.UTF8String, [r.allHeaderFields[k] UTF8String]);
    NSData *body = d->bodies[key];
    if (body.length > 2000) printf("  body %lu bytes, hash %lx\n", (unsigned long)body.length, hash(body));
    else printf("  body {%s}\n", text(d, task).UTF8String);
}

static BOOL assumes = YES;
static NSMutableURLRequest *
request(NSString *path)
{
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[base stringByAppendingString:path]]];
    r.assumesHTTP3Capable = assumes;
    [r setValue:@"finch-test" forHTTPHeaderField:@"User-Agent"];
    [r setValue:@"en" forHTTPHeaderField:@"Accept-Language"];
    [r setValue:@"identity" forHTTPHeaderField:@"Accept-Encoding"];
    return r;
}

static void
fetch(NSURLSession *session, Delegate *d, NSString *path)
{
    NSURLSessionTask *task = [session dataTaskWithRequest:request(path)];
    start(d, task);
    report(d, task, path.UTF8String);
}

/* Just the protocol and the outcome. */
static void
glance(NSURLSession *session, Delegate *d, NSString *path)
{
    NSURLSessionTask *task = [session dataTaskWithRequest:request(path)];
    start(d, task);
    finish(d, task);
    printf("  %s%s: status %ld error %ld, %s", path.UTF8String, assumes ? " assumed" : "",
           task.error ? 0 : (long)((NSHTTPURLResponse *)task.response).statusCode, (long)task.error.code,
           task.error ? "\n" : [[d->metrics[@(task.taskIdentifier)] componentsSeparatedByString:@" tls"][0] stringByAppendingString:@"\n"].UTF8String);
}

static NSURLSession *
fresh(Delegate *__strong *d)
{
    *d = [Delegate new];
    return [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration] delegate:*d delegateQueue:nil];
}

/* Not in the comparison: a server that says broken things for some seconds. Nothing may crash or hang. */
static int
fuzz(int seconds)
{
    static NSString *const paths[] = {@"/hello", @"/request", @"/big", @"/redirect", @"/cookies", @"/interim", @"/trailers", @"/empty", @"/private", @"/short"};
    int requests = 0, answered = 0, stuck = 0;
    http3_test_server_garble(4);
    for (NSDate *began = [NSDate date]; -began.timeIntervalSinceNow < seconds;) {
        @autoreleasepool {
            Delegate *d;
            NSURLSession *session = fresh(&d);
            NSMutableArray *tasks = [NSMutableArray array];
            for (int i = 0; i < 12; ++i) {
                NSMutableURLRequest *r = request(paths[arc4random_uniform(10)]);
                r.timeoutInterval = 2;
                if (!arc4random_uniform(4)) {
                    r.HTTPMethod = @"POST";
                    r.HTTPBody = [NSMutableData dataWithLength:arc4random_uniform(300000)];
                }
                NSURLSessionTask *task = [session dataTaskWithRequest:r];
                [tasks addObject:task];
                start(d, task);
                if (!arc4random_uniform(10)) [task cancel];
            }
            for (NSURLSessionTask *task in tasks) {
                requests++;
                if (!finish(d, task)) stuck++;
                else answered += !task.error;
            }
            [session invalidateAndCancel];
        }
    }
    http3_test_server_garble(0);
    Delegate *d;
    printf("%d requests, %d answered, %d stuck; then\n", requests, answered, stuck);
    glance(fresh(&d), d, @"/hello");
    return stuck != 0;
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info where;
        dladdr((__bridge const void *)[NSURLSession class], &where);
        printf("NSURLSession: %s\n", where.dli_fname);
        int port = http2_test_server_start();
        if (port < 0 || http3_test_server_start(port) != port) {
            printf("no server\n");
            return 1;
        }
        base = [NSString stringWithFormat:@"https://localhost:%d", port];
        if (argc > 2 && !strcmp(argv[1], "fuzz")) return fuzz(atoi(argv[2]));
        Delegate *d;
        NSURLSession *session = fresh(&d);
        for (NSString *path in @[ @"/hello", @"/hello?a=b%20c&d", @"/missing", @"/empty", @"/redirect", @"/cookies", @"/private",
                                  @"/interim", @"/trailers", @"/big" ])
            fetch(session, d, path);

        /* What the server gets */
        NSString *portText = [NSString stringWithFormat:@"%d", port];
        for (int i = 0; i < 5; ++i) {
            NSMutableURLRequest *r = request(@"/request");
            if (i == 1) {
                r.HTTPMethod = @"POST";
                r.HTTPBody = [@"a=1&b=2" dataUsingEncoding:NSUTF8StringEncoding];
                [r setValue:@"Mixed Case" forHTTPHeaderField:@"X-Mixed-Name"];
            }
            if (i == 2 || i == 4) {
                r.HTTPMethod = @"PUT";
                NSMutableData *big = [NSMutableData dataWithLength:i == 2 ? 500000 : 20000000];
                memset(big.mutableBytes, 'q', big.length);
                r.HTTPBody = big;
                [r setValue:@"text/plain" forHTTPHeaderField:@"Content-Type"];
            }
            if (i == 3) r.HTTPMethod = @"DELETE";
            NSURLSessionTask *task = [session dataTaskWithRequest:r];
            start(d, task);
            finish(d, task);
            printf("request %d:\n%s", i, [text(d, task) stringByReplacingOccurrencesOfString:portText withString:@"PORT"].UTF8String);
        }
        for (int i = 0; i <= 10; ++i) {
            NSURLSessionTask *t = [session dataTaskWithRequest:request(@"/request")];
            t.priority = i / 10.f;
            start(d, t);
            finish(d, t);
            for (NSString *line in [text(d, t) componentsSeparatedByString:@"\n"])
                if ([line hasPrefix:@"priority"]) printf("%.1f %s\n", t.priority, line.UTF8String);
        }
        NSMutableURLRequest *head = request(@"/hello");
        head.HTTPMethod = @"HEAD";
        NSURLSessionTask *task = [session dataTaskWithRequest:head];
        start(d, task);
        finish(d, task);
        printf("HEAD: %ld\n", (long)((NSHTTPURLResponse *)task.response).statusCode);

        /* A request that doesn't assume HTTP/3 uses the connection that's there */
        assumes = NO;
        glance(session, d, @"/hello");
        assumes = YES;

        /* (in a session of its own: macOS gives downloads another connection) */
        Delegate *other;
        NSURLSession *downloads = fresh(&other);
        task = [downloads downloadTaskWithRequest:request(@"/big")];
        start(other, task);
        report(other, task, "download");
        [downloads invalidateAndCancel];

        /* Many at once share the connection: /hold is answered only once /release arrives on it */
        int before = http3_test_server_connections();
        NSMutableArray *held = [NSMutableArray array];
        for (int i = 0; i < 20; ++i) {
            NSURLSessionTask *t = [session dataTaskWithRequest:request(@"/hold")];
            [held addObject:t];
            start(d, t);
        }
        usleep(500000);
        fetch(session, d, @"/release");
        int answered = 0;
        for (NSURLSessionTask *t in held) answered += finish(d, t) && [text(d, t) isEqual:@"held\n"];
        /* and more than the server allows at a time wait their turn */
        NSMutableArray *many = [NSMutableArray array];
        for (int i = 0; i < 300; ++i) {
            NSURLSessionTask *t = [session dataTaskWithRequest:request(@"/hello")];
            [many addObject:t];
            start(d, t);
        }
        int all = 0;
        for (NSURLSessionTask *t in many) all += finish(d, t) && [text(d, t) isEqual:@"hello over http/3\n"];
        printf("held answered: %d, 300 at once: %d, new connections %d, trust challenges %d\n", answered, all,
               http3_test_server_connections() - before, d->trusts);

        /* Cancelling one leaves the others */
        task = [session dataTaskWithRequest:request(@"/silent")];
        start(d, task);
        usleep(200000);
        [task cancel];
        report(d, task, "cancelled");
        NSMutableURLRequest *slow = request(@"/silent");
        slow.timeoutInterval = 2;
        task = [session dataTaskWithRequest:slow];
        start(d, task);
        report(d, task, "timed out");
        printf("failures:\n");
        for (NSString *path in @[ @"/refuse", @"/reset", @"/short", @"/hello", @"/goaway", @"/hello" ]) glance(session, d, path);
        NSMutableURLRequest *cut = request(@"/cut");
        cut.HTTPMethod = @"POST";
        cut.HTTPBody = [@"a=1" dataUsingEncoding:NSUTF8StringEncoding];
        task = [session dataTaskWithRequest:cut];
        start(d, task);
        report(d, task, "cut");
        glance(session, d, @"/hello");
        [session invalidateAndCancel];

        /* The server hears nothing until its certificate is accepted, and nothing at all if it's refused */
        static const struct { NSURLSessionAuthChallengeDisposition disposition; double thinks; const char *name; } answers[] = {
            {NSURLSessionAuthChallengeUseCredential, 0.1, "accepted after a while"},
            {NSURLSessionAuthChallengePerformDefaultHandling, 0, "left to the system"},
            {NSURLSessionAuthChallengeCancelAuthenticationChallenge, 0, "cancelled"},
            {NSURLSessionAuthChallengeRejectProtectionSpace, 0, "rejected"},
        };
        for (int i = 0; i < 4; ++i) {
            session = fresh(&d);
            d->disposition = answers[i].disposition;
            d->thinks = answers[i].thinks;
            int requests = http3_test_server_requests(), tcp = http2_test_server_connections();
            before = http3_test_server_connections();
            printf("certificate %s:\n", answers[i].name);
            glance(session, d, @"/hello");
            usleep(100000);
            printf("  challenges %d, handshakes finished %d, requests seen %d, TCP connections %d\n", d->trusts,
                   http3_test_server_connections() - before, http3_test_server_requests() - requests, http2_test_server_connections() - tcp);
            [session invalidateAndCancel];
        }

        /* An origin says over HTTP/2 that it has HTTP/3, for the connections after that one */
        const char *const alternatives[] = {"h3=\":%d\"; ma=3600", "h3=\":%d\"", "h3=\"localhost:%d\"; ma=60; persist=1", "h3=\":%d\"; ma=0",
                                            "h3=\"127.0.0.1:%d\"", "h3-29=\":%d\"", "h2=\":%d\"", "clear"};
        assumes = NO;
        for (size_t i = 0; i < sizeof alternatives / sizeof *alternatives; ++i) {
            static char value[8][96];
            snprintf(value[i], sizeof value[i], alternatives[i], port);
            http2_test_server_alt_svc(value[i]);
            printf("Alt-Svc %s:\n", alternatives[i]);
            session = fresh(&d);
            for (NSString *path in @[ @"/hello", @"/goaway", @"/hello", @"/hello" ]) {
                glance(session, d, path);
                if ([path isEqual:@"/goaway"]) usleep(300000);
            }
            [session invalidateAndCancel];
        }
        http2_test_server_alt_svc(NULL);

        /* Without UDP */
        assumes = YES;
        printf("UDP blocked:\n");
        http3_test_server_block(1);
        session = fresh(&d);
        for (int i = 0; i < 2; ++i) glance(session, d, @"/hello");
        [session invalidateAndCancel];
        http3_test_server_block(0);
        printf("UDP blocked later:\n");
        session = fresh(&d);
        glance(session, d, @"/hello");
        http3_test_server_block(1);
        glance(session, d, @"/hello");
        [session invalidateAndCancel];
        http3_test_server_block(0);
        printf("early data: %d\n", http3_test_server_early());
    }
    return 0;
}
