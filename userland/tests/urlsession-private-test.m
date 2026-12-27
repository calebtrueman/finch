/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What WebKit's network process asks of a URL session's tasks (whose cookies they carry, under which settings, how fast,
 * into which file), against Apple's. The server is this process's own, on the loopback interface.
 */
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <pthread.h>
#include <sys/socket.h>
#include <unistd.h>

@interface NSURLSessionTask (Private)
- (void)_adoptEffectiveConfiguration:(NSURLSessionConfiguration *)configuration;
- (void)_setExplicitCookieStorage:(CFTypeRef)storage;
- (NSURLSessionTaskMetrics *)_incompleteTaskMetrics;
@property (copy) NSString *_pathToDownloadTaskFile;
@property (retain) NSURL *_siteForCookies;
@property BOOL _isTopLevelNavigation, _preconnect;
@property int64_t _bytesPerSecondLimit;
@end

@interface NSURLSessionTaskTransactionMetrics (Private)
@property (copy, readonly) NSUUID *_connectionIdentifier;
@property (copy, readonly) NSString *_remoteAddressAndPort;
@property (readonly) int _privacyStance;
@end

@interface NSHTTPCookieStorage (Private)
- (CFTypeRef)_cookieStorage;
@end

@interface _NSHTTPAlternativeServiceEntry : NSObject
@property (copy) NSString *host, *alternateHost, *partition;
@property NSInteger port, alternatePort, serviceType;
@property (copy) NSDate *expirationDate;
@end
@interface _NSHTTPAlternativeServicesFilter : NSObject
+ (instancetype)emptyFilter;
@end
@interface _NSHTTPAlternativeServicesStorage : NSObject
- (instancetype)initInMemoryStore;
- (void)storeHTTPServiceEntry:(_NSHTTPAlternativeServiceEntry *)entry;
- (NSArray<_NSHTTPAlternativeServiceEntry *> *)HTTPServiceEntriesWithFilter:(_NSHTTPAlternativeServicesFilter *)filter;
- (void)removeHTTPAlternativeServiceEntriesWithRegistrableDomain:(NSString *)domain;
- (void)removeHTTPAlternativeServiceEntriesCreatedAfterDate:(NSDate *)date;
@end

static int listener, port;

/* One connection: each request is answered with its cookies and its X-Mine header. */
static void *
serve(void *argument)
{
    int fd = (int)(intptr_t)argument;
    char buffer[8192];
    size_t have = 0;
    for (;;) {
        ssize_t got = read(fd, buffer + have, sizeof buffer - 1 - have);
        if (got <= 0)
            break;
        buffer[have += (size_t)got] = 0;
        if (!strstr(buffer, "\r\n\r\n"))
            continue;
        have = 0;
        @autoreleasepool {
            NSString *cookies = @"", *mine = @"";
            for (NSString *line in [@(buffer) componentsSeparatedByString:@"\r\n"]) {
                if ([line.lowercaseString hasPrefix:@"cookie: "])
                    cookies = [[[[line substringFromIndex:8] componentsSeparatedByString:@"; "] sortedArrayUsingSelector:@selector(compare:)]
                        componentsJoinedByString:@"; "];
                if ([line.lowercaseString hasPrefix:@"x-mine: "])
                    mine = [line substringFromIndex:8];
            }
            NSMutableData *body = strncmp(buffer, "GET /big ", 9) ? [[[NSString stringWithFormat:@"cookies [%@] mine [%@]", cookies, mine]
                                                                         dataUsingEncoding:NSUTF8StringEncoding] mutableCopy]
                                                                  : [NSMutableData dataWithLength:100000];
            NSMutableData *answer = [[[NSString stringWithFormat:@"HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nCache-Control: no-store\r\nContent-Length: %lu\r\n\r\n",
                                                                 (unsigned long)body.length] dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
            [answer appendData:body];
            for (size_t sent = 0; sent < answer.length;) {
                ssize_t n = write(fd, (const char *)answer.bytes + sent, answer.length - sent);
                if (n <= 0)
                    break;
                sent += (size_t)n;
            }
        }
    }
    close(fd);
    return NULL;
}

static void *
accept_all(void *unused)
{
    for (;;) {
        int fd = accept(listener, NULL, NULL);
        int one = 1;
        pthread_t thread;
        if (fd < 0)
            return NULL;
        setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, sizeof one);
        pthread_create(&thread, NULL, serve, (void *)(intptr_t)fd);
        pthread_detach(thread);
    }
}

static NSURLSession *session;

static void
load(const char *label, NSString *path, BOOL download, void (^prepare)(NSURLSessionTask *task))
{
    NSURL *url = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/%@", port, path]];
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSString *text = nil;
    __block BOOL answered = NO;
    void (^completion)(id, NSURLResponse *, NSError *) = ^(id result, NSURLResponse *response, NSError *error) {
      text = error                                   ? [NSString stringWithFormat:@"error %ld", (long)error.code]
             : [result isKindOfClass:[NSURL class]]  ? [[result lastPathComponent] hasPrefix:@"CFNetworkDownload_"] ? @"a file" : [result lastPathComponent]
             : result                                ? [[NSString alloc] initWithData:result encoding:NSUTF8StringEncoding]
                                                     : @"nothing";
      answered = response != nil;
      dispatch_semaphore_signal(done);
    };
    NSURLSessionTask *task = download ? [session downloadTaskWithURL:url completionHandler:completion] : [session dataTaskWithURL:url completionHandler:completion];
    if (prepare)
        prepare(task);
    NSDate *began = [NSDate date];
    [task resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    NSURLSessionTaskTransactionMetrics *last = [task _incompleteTaskMetrics].transactionMetrics.lastObject;
    printf("%s: \"%s\", response %d, slow %d; connection %d at %d, stance %d\n", label, text.UTF8String, answered, -began.timeIntervalSinceNow > 1,
           last._connectionIdentifier != nil, [last._remoteAddressAndPort isEqual:[NSString stringWithFormat:@"127.0.0.1:%d", port]], last._privacyStance);
}

static NSHTTPCookie *
cookie(NSString *name, NSString *sameSite)
{
    NSMutableDictionary *p = [@{NSHTTPCookieName : name, NSHTTPCookieValue : @"1", NSHTTPCookieDomain : @"127.0.0.1", NSHTTPCookiePath : @"/"} mutableCopy];
    if (sameSite)
        p[NSHTTPCookieSameSitePolicy] = sameSite;
    return [NSHTTPCookie cookieWithProperties:p];
}

static void
alternatives(void)
{
    _NSHTTPAlternativeServicesStorage *storage = [[NSClassFromString(@"_NSHTTPAlternativeServicesStorage") alloc] initInMemoryStore];
    void (^add)(NSString *, NSInteger, double) = ^(NSString *host, NSInteger at, double seconds) {
        _NSHTTPAlternativeServiceEntry *e = [NSClassFromString(@"_NSHTTPAlternativeServiceEntry") new];
        e.host = e.alternateHost = host;
        e.port = at;
        e.alternatePort = 8443;
        e.serviceType = 1;
        e.partition = @"";
        e.expirationDate = [NSDate dateWithTimeIntervalSinceNow:seconds];
        [storage storeHTTPServiceEntry:e];
        usleep(100000);
    };
    void (^show)(const char *) = ^(const char *label) {
        usleep(100000);
        NSMutableArray *names = [NSMutableArray array];
        for (_NSHTTPAlternativeServiceEntry *e in [storage HTTPServiceEntriesWithFilter:[NSClassFromString(@"_NSHTTPAlternativeServicesFilter") emptyFilter]])
            [names addObject:[NSString stringWithFormat:@"%@:%ld at %@:%ld", e.host, (long)e.port, e.alternateHost, (long)e.alternatePort]];
        printf("alternatives, %s: %s\n", label, [[names sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "].UTF8String);
    };
    add(@"a.finch.test", 443, 1000);
    add(@"finch.test", 8443, 1000);
    add(@"other.test", 443, 1000);
    add(@"old.test", 443, -5);
    show("stored");
    add(@"finch.test", 8443, 2000);
    show("the same again");
    [storage removeHTTPAlternativeServiceEntriesWithRegistrableDomain:@"finch.test"];
    show("without a domain");
    [storage removeHTTPAlternativeServiceEntriesCreatedAfterDate:[NSDate dateWithTimeIntervalSinceNow:-100]];
    show("without the last minutes'");
}

int
main(void)
{
    @autoreleasepool {
        printf("%s\n", [NSBundle bundleForClass:[NSURLRequest class]].bundlePath.UTF8String);
        struct sockaddr_in address = {.sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
        socklen_t length = sizeof address;
        pthread_t thread;
        listener = socket(AF_INET, SOCK_STREAM, 0);
        if (bind(listener, (struct sockaddr *)&address, sizeof address) || listen(listener, 16) || getsockname(listener, (struct sockaddr *)&address, &length)) {
            perror("server");
            return 2;
        }
        port = ntohs(address.sin_port);
        pthread_create(&thread, NULL, accept_all, NULL);

        NSURLSessionConfiguration *configuration = [NSURLSessionConfiguration ephemeralSessionConfiguration];
        for (NSHTTPCookie *c in @[ cookie(@"a", nil), cookie(@"lax", NSHTTPCookieSameSiteLax), cookie(@"strict", NSHTTPCookieSameSiteStrict) ])
            [configuration.HTTPCookieStorage setCookie:c];
        session = [NSURLSession sessionWithConfiguration:configuration];
        NSURL *here = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/", port]], *elsewhere = [NSURL URLWithString:@""];
        load("plain", @"", NO, nil);
        load("another site's", @"", NO, ^(NSURLSessionTask *t) { t._siteForCookies = elsewhere; });
        load("another site's, whole page", @"", NO, ^(NSURLSessionTask *t) {
          t._siteForCookies = elsewhere;
          t._isTopLevelNavigation = YES;
        });
        load("its own site's", @"", NO, ^(NSURLSessionTask *t) { t._siteForCookies = here; });
        NSHTTPCookieStorage *other = [NSURLSessionConfiguration ephemeralSessionConfiguration].HTTPCookieStorage;
        [other setCookie:cookie(@"other", nil)];
        load("another storage", @"", NO, ^(NSURLSessionTask *t) { [t _setExplicitCookieStorage:[other _cookieStorage]]; });
        load("other settings", @"", NO, ^(NSURLSessionTask *t) {
          NSURLSessionConfiguration *own = [configuration copy];
          own.HTTPAdditionalHeaders = @{@"X-Mine" : @"yes"};
          own.HTTPCookieStorage = nil;
          [t _adoptEffectiveConfiguration:own];
        });
        load("only a connection", @"", NO, ^(NSURLSessionTask *t) { t._preconnect = YES; });
        load("slowly", @"big", YES, ^(NSURLSessionTask *t) { t._bytesPerSecondLimit = 50000; });
        NSString *file = [NSTemporaryDirectory() stringByAppendingPathComponent:@"finch-named-download"];
        load("into a file", @"", YES, ^(NSURLSessionTask *t) { t._pathToDownloadTaskFile = file; });
        [[NSFileManager defaultManager] removeItemAtPath:file error:NULL];
        configuration.HTTPCookieAcceptPolicy = NSHTTPCookieAcceptPolicyNever;
        session = [NSURLSession sessionWithConfiguration:configuration];
        load("no new cookies", @"", NO, nil);
        alternatives();
    }
    return 0;
}
