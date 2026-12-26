/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* NSURLSession over HTTP/2, against http2-test-server.c on the loopback interface: the same output
   on Apple's Foundation and Finch's (tools/host-tests.sh). */
#import <Foundation/Foundation.h>
#include <dlfcn.h>
#include <stdio.h>

int http2_test_server_start(void);
void http2_test_server_offer(int h2);
int http2_test_server_connections(void);

static NSString *base;

@interface Delegate : NSObject <NSURLSessionDataDelegate, NSURLSessionDownloadDelegate> {
  @public
    NSMutableDictionary<NSNumber *, NSMutableString *> *log;
    NSMutableDictionary<NSNumber *, NSMutableData *> *bodies;
    NSMutableDictionary<NSNumber *, dispatch_semaphore_t> *done;
    NSMutableDictionary<NSNumber *, NSString *> *metrics;
    BOOL quiet;
    int trusts;
}
@end
@implementation Delegate
- (instancetype)init
{
    if ((self = [super init])) {
        log = [NSMutableDictionary new];
        bodies = [NSMutableDictionary new];
        done = [NSMutableDictionary new];
        metrics = [NSMutableDictionary new];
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
    handler(NSURLSessionAuthChallengeUseCredential, [NSURLCredential credentialForTrust:challenge.protectionSpace.serverTrust]);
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
    metrics[@(task.taskIdentifier)] = [NSString stringWithFormat:@"%@ reused %d", last.networkProtocolName,
                                       last.isReusedConnection];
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

static void
report(Delegate *d, NSURLSessionTask *task, const char *what)
{
    NSNumber *key = @(task.taskIdentifier);
    BOOL ended = dispatch_semaphore_wait(d->done[key], dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC)) == 0;
    NSHTTPURLResponse *r = (NSHTTPURLResponse *)task.response;
    printf("%s: %s\n%s", what, ended ? "ended" : "STILL RUNNING", d->log[key].UTF8String ?: "");
    if (d->metrics[key]) printf("  metrics %s\n", d->metrics[key].UTF8String);
    if (task.error) return; /* (a response cut short: macOS may or may not have shown it yet) */
    if ([r isKindOfClass:[NSHTTPURLResponse class]]) {
        printf("  status %ld path %s expected %lld type %s\n", (long)r.statusCode, r.URL.path.UTF8String, r.expectedContentLength,
               r.MIMEType.UTF8String ?: "-");
        for (NSString *k in [r.allHeaderFields.allKeys sortedArrayUsingSelector:@selector(compare:)])
            printf("  %s: %s\n", k.UTF8String, [r.allHeaderFields[k] UTF8String]);
    } else {
        printf("  no response\n");
    }
    NSData *body = d->bodies[key];
    if (body.length > 2000) printf("  body %lu bytes, hash %lx\n", (unsigned long)body.length, hash(body));
    else printf("  body {%s}\n", [[NSString alloc] initWithData:body ?: [NSData data] encoding:NSUTF8StringEncoding].UTF8String);
}

static NSMutableURLRequest *
request(NSString *path)
{
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[base stringByAppendingString:path]]];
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

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info where;
        dladdr((__bridge const void *)[NSURLSession class], &where);
        printf("NSURLSession: %s\n", where.dli_fname);
        int port = http2_test_server_start();
        if (port < 0) {
            printf("no server\n");
            return 1;
        }
        base = [NSString stringWithFormat:@"https://localhost:%d", port];
        Delegate *d = [Delegate new];
        NSURLSession *session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]
                                                              delegate:d delegateQueue:nil];
        for (NSString *path in @[ @"/hello", @"/hello?a=b%20c&d", @"/missing", @"/empty", @"/redirect", @"/cookies", @"/private",
                                  @"/interim", @"/trailers", @"/names", @"/big" ])
            fetch(session, d, path);

        /* The type of a body sent without one */
        for (int i = 0; i < 28; ++i) {
            for (int named = 0; named < 2; ++named) {
                NSString *path = [NSString stringWithFormat:@"/untyped/%d%s", i, named ? "/file.png" : ""];
                NSURLSessionTask *t = [session dataTaskWithRequest:request(path)];
                start(d, t);
                dispatch_semaphore_wait(d->done[@(t.taskIdentifier)], dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
                printf("untyped %d%s: %s, %s\n", i, named ? " file.png" : "", t.response.MIMEType.UTF8String ?: "-",
                       t.response.suggestedFilename.UTF8String ?: "-");
            }
        }

        /* Suggested file names */
        for (NSString *name in @[ @"a", @"a.png", @"a.jpg", @"a.HTM", @"a.py", @"a.foo", @"a.tar.gz", @"dir/", @"" ]) {
            printf("names for \"%s\":", name.UTF8String);
            for (NSString *type in @[ @"text/plain", @"TEXT/HTML", @"image/jpeg", @"image/tiff", @"application/octet-stream", @"application/zip",
                                      @"application/json", @"application/x-unknown", @"video/quicktime", @"audio/mp4", @"application/pdf" ]) {
                NSURL *url = [NSURL URLWithString:[@"http://host.example/" stringByAppendingString:name]];
                NSURLResponse *r = [[NSURLResponse alloc] initWithURL:url MIMEType:type expectedContentLength:0 textEncodingName:nil];
                printf(" %s", r.suggestedFilename.UTF8String);
            }
            printf("\n");
        }

        /* What the server gets */
        NSString *port_text = [NSString stringWithFormat:@"%d", port];
        for (int i = 0; i < 4; ++i) {
            NSMutableURLRequest *r = request(@"/request");
            if (i == 1) {
                r.HTTPMethod = @"POST";
                r.HTTPBody = [@"a=1&b=2" dataUsingEncoding:NSUTF8StringEncoding];
                [r setValue:@"Mixed Case" forHTTPHeaderField:@"X-Mixed-Name"];
            }
            if (i == 2) {
                r.HTTPMethod = @"PUT";
                NSMutableData *big = [NSMutableData dataWithLength:500000];
                memset(big.mutableBytes, 'q', big.length);
                r.HTTPBody = big;
                [r setValue:@"text/plain" forHTTPHeaderField:@"Content-Type"];
            }
            if (i == 3) r.HTTPMethod = @"DELETE";
            NSURLSessionTask *task = [session dataTaskWithRequest:r];
            start(d, task);
            dispatch_semaphore_wait(d->done[@(task.taskIdentifier)], dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
            NSString *body = [[NSString alloc] initWithData:d->bodies[@(task.taskIdentifier)] ?: [NSData data] encoding:NSUTF8StringEncoding];
            printf("request %d:\n%s", i, [body stringByReplacingOccurrencesOfString:port_text withString:@"PORT"].UTF8String);
        }

        /* Priorities */
        for (int i = 0; i <= 10; ++i) {
            NSURLSessionTask *t = [session dataTaskWithRequest:request(@"/request")];
            t.priority = i / 10.f;
            start(d, t);
            dispatch_semaphore_wait(d->done[@(t.taskIdentifier)], dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
            NSString *body = [[NSString alloc] initWithData:d->bodies[@(t.taskIdentifier)] ?: [NSData data] encoding:NSUTF8StringEncoding];
            for (NSString *line in [body componentsSeparatedByString:@"\n"])
                if ([line hasPrefix:@"priority"]) printf("%.1f %s\n", t.priority, line.UTF8String);
        }

        /* A HEAD request, and a download */
        NSMutableURLRequest *head = request(@"/hello");
        head.HTTPMethod = @"HEAD";
        NSURLSessionTask *task = [session dataTaskWithRequest:head];
        start(d, task);
        dispatch_semaphore_wait(d->done[@(task.taskIdentifier)], dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
        printf("HEAD: %ld\n", (long)((NSHTTPURLResponse *)task.response).statusCode);
        /* (in a session of its own: macOS gives downloads another connection) */
        Delegate *other = [Delegate new];
        NSURLSession *downloads = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration]
                                                                delegate:other delegateQueue:nil];
        task = [downloads downloadTaskWithRequest:request(@"/big")];
        start(other, task);
        report(other, task, "download");
        [downloads invalidateAndCancel];

        /* Many at once share the connection: /hold is answered only once /release arrives on it */
        NSMutableArray *held = [NSMutableArray array];
        for (int i = 0; i < 20; ++i) {
            NSURLSessionTask *t = [session dataTaskWithRequest:request(@"/hold")];
            [held addObject:t];
            start(d, t);
        }
        usleep(500000);
        fetch(session, d, @"/release");
        int answered = 0;
        for (NSURLSessionTask *t in held) {
            dispatch_semaphore_wait(d->done[@(t.taskIdentifier)], dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
            answered += [d->bodies[@(t.taskIdentifier)] isEqual:[@"held\n" dataUsingEncoding:NSUTF8StringEncoding]];
        }
        printf("held answered: %d, connections %d, trust challenges %d\n", answered, http2_test_server_connections(), d->trusts);

        /* Cancelling one leaves the others */
        task = [session dataTaskWithRequest:request(@"/silent")];
        start(d, task);
        usleep(200000);
        [task cancel];
        report(d, task, "cancelled");
        fetch(session, d, @"/hello");
        NSMutableURLRequest *slow = request(@"/silent");
        slow.timeoutInterval = 2;
        task = [session dataTaskWithRequest:slow];
        start(d, task);
        report(d, task, "timed out");

        /* Failures, and what follows them */
        for (NSString *path in @[ @"/refuse", @"/reset", @"/short", @"/hello", @"/goaway", @"/hello", @"/cut", @"/hello" ])
            fetch(session, d, path);
        printf("connections %d, trust challenges %d\n", http2_test_server_connections(), d->trusts);
        [session invalidateAndCancel];

        /* Tasks made together on a new session, and a server without HTTP/2 */
        d = [Delegate new];
        session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration] delegate:d delegateQueue:nil];
        int before = http2_test_server_connections();
        NSMutableArray *together = [NSMutableArray array];
        for (int i = 0; i < 6; ++i) [together addObject:[session dataTaskWithRequest:request(@"/hello")]];
        for (NSURLSessionTask *t in together) start(d, t);
        for (NSURLSessionTask *t in together)
            dispatch_semaphore_wait(d->done[@(t.taskIdentifier)], dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
        printf("together: %d connection(s)\n", http2_test_server_connections() - before);
        [session invalidateAndCancel];
        http2_test_server_offer(0);
        d = [Delegate new];
        session = [NSURLSession sessionWithConfiguration:[NSURLSessionConfiguration ephemeralSessionConfiguration] delegate:d delegateQueue:nil];
        task = [session dataTaskWithRequest:request(@"/hello")];
        start(d, task);
        dispatch_semaphore_wait(d->done[@(task.taskIdentifier)], dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC));
        printf("without h2: %s %s", d->metrics[@(task.taskIdentifier)].UTF8String,
               [[NSString alloc] initWithData:d->bodies[@(task.taskIdentifier)] ?: [NSData data] encoding:NSUTF8StringEncoding].UTF8String);
        printf("\n");
    }
    return 0;
}
