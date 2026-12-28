/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The URL cache's files, which are Finch's own (macOS keeps a database): files of the earlier format go unread, damaged
 * ones are noticed, processes share a folder, and it stays within its size. Then the three things in which the cache is
 * stricter than macOS's. The server is on the loopback interface, the folder the test's own.
 */
#import <Foundation/Foundation.h>
#include <arpa/inet.h>
#include <netinet/in.h>
#include <spawn.h>
#include <sys/socket.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;
enum { URLS = 12, ROUNDS = 400, PROCESSES = 4 };

static NSURLRequest *
request(NSString *url, NSString *partition)
{
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:url]];
    if (partition)
        [NSURLProtocol setProperty:partition forKey:@"_kCFURLCachePartitionKey" inRequest:r];
    return r;
}

static void
store(NSURLCache *cache, NSURLRequest *r, NSString *body)
{
    NSHTTPURLResponse *response = [[NSHTTPURLResponse alloc] initWithURL:r.URL statusCode:200 HTTPVersion:@"HTTP/1.1" headerFields:@{ @"X-Length" : @(body.length).stringValue }];
    [cache storeCachedResponse:[[NSCachedURLResponse alloc] initWithResponse:response data:[body dataUsingEncoding:NSUTF8StringEncoding]] forRequest:r];
}

static NSString *
stored(NSURLCache *cache, NSURLRequest *r)
{
    NSCachedURLResponse *c = [cache cachedResponseForRequest:r];
    return c ? [[NSString alloc] initWithData:c.data encoding:NSUTF8StringEncoding] : @"nothing";
}

/* (no memory: what is found is found in the folder) */
static NSURLCache *
cache_in(NSURL *folder, NSUInteger size) { return [[NSURLCache alloc] initWithMemoryCapacity:0 diskCapacity:size directoryURL:folder]; }

static NSArray *
files(NSURL *folder)
{
    return [[[NSFileManager defaultManager] contentsOfDirectoryAtPath:folder.path error:NULL] sortedArrayUsingSelector:@selector(compare:)];
}

/* One of several processes that write, read and remove the same entries. A body tells its URL and repeats one letter. */
static int
share(NSURL *folder, int which)
{
    NSURLCache *cache = cache_in(folder, 1 << 20);
    int wrong = 0;
    srandom((unsigned)which + 1);
    for (int i = 0; i < ROUNDS; i++)
        @autoreleasepool {
            int n = (int)(random() % URLS);
            NSURLRequest *r = request([NSString stringWithFormat:@"http://a.test/%d", n], nil);
            if (i % 40 == 39)
                [cache removeCachedResponseForRequest:r];
            else if (i % 2)
                store(cache, r, [[NSString stringWithFormat:@"%d:", n] stringByPaddingToLength:(NSUInteger)(100 + random() % 40000) withString:[NSString stringWithFormat:@"%c", 'a' + which] startingAtIndex:0]);
            else {
                NSCachedURLResponse *c = [cache cachedResponseForRequest:r];
                NSString *body = c ? [[NSString alloc] initWithData:c.data encoding:NSUTF8StringEncoding] : nil;
                if (!c)
                    continue;
                NSString *head = [NSString stringWithFormat:@"%d:", n], *rest = [body hasPrefix:head] ? [body substringFromIndex:head.length] : nil;
                BOOL same = rest.length && ![rest stringByReplacingOccurrencesOfString:[rest substringToIndex:1] withString:@""].length;
                wrong += !same || [[(NSHTTPURLResponse *)c.response valueForHTTPHeaderField:@"X-Length"] integerValue] != (NSInteger)body.length;
            }
        }
    return wrong ? 1 : 0;
}

static int port, answers;
static NSString *extra, *renewed;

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
                char b[8192] = "";
                size_t got = 0;
                for (ssize_t r; got < sizeof b - 1 && !strstr(b, "\r\n\r\n") && (r = read(fd, b + got, sizeof b - 1 - got)) > 0;)
                    b[got += (size_t)r] = 0;
                NSString *body = [NSString stringWithFormat:@"answer %d", ++answers];
                NSString *out = strcasestr(b, "\r\nif-none-match:")
                                    ? [NSString stringWithFormat:@"HTTP/1.1 304 Same\r\n%@Connection: close\r\n\r\n", renewed]
                                    : [NSString stringWithFormat:@"HTTP/1.1 200 OK\r\n%@Content-Length: %lu\r\nConnection: close\r\n\r\n%@", extra, body.length, body];
                write(fd, out.UTF8String, strlen(out.UTF8String));
                shutdown(fd, SHUT_WR);
                usleep(5000);
                close(fd);
            }
    }];
}

static NSString *
load(NSURLSession *session, NSMutableURLRequest *r)
{
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    __block NSString *body;
    [[session dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *response, NSError *e) {
        body = e ? [NSString stringWithFormat:@"error %ld", (long)e.code] : [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding];
        dispatch_semaphore_signal(done);
    }] resume];
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    return body;
}

static void
stricter(NSURL *folder)
{
    serve();
    NSURLSessionConfiguration *c = [NSURLSessionConfiguration ephemeralSessionConfiguration];
    c.URLCache = [[NSURLCache alloc] initWithMemoryCapacity:1 << 20 diskCapacity:1 << 20 directoryURL:folder];
    c.connectionProxyDictionary = @{};
    NSURLSession *session = [NSURLSession sessionWithConfiguration:c];
    NSMutableURLRequest *(^to)(NSString *) = ^(NSString *path) { return [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d%@", port, path]]]; };
    extra = @"Cache-Control: max-age=600\r\n";
    for (NSString *method in @[ @"POST", @"PUT", @"DELETE" ]) {
        answers = 0;
        NSString *path = [@"/" stringByAppendingString:method];
        NSMutableURLRequest *change = to(path);
        change.HTTPMethod = method;
        NSString *one = load(session, to(path)), *two = load(session, change), *three = load(session, to(path));
        printf("GET, %s, GET: %s, %s, %s\n", method.UTF8String, one.UTF8String, two.UTF8String, three.UTF8String);
    }
    extra = @"Cache-Control: max-age=0\r\nETag: \"a\"\r\n";
    renewed = @"Cache-Control: no-store\r\n";
    answers = 0;
    load(session, to(@"/r"));
    NSString *again = load(session, to(@"/r"));
    printf("a 304 that says no-store: %s, then kept %d\n", again.UTF8String, [c.URLCache cachedResponseForRequest:to(@"/r")] != nil);
    extra = @"Cache-Control: max-age=600\r\nVary: X-Who\r\n";
    answers = 0;
    load(session, to(@"/v"));
    NSMutableURLRequest *other = to(@"/v");
    [other setValue:@"b" forHTTPHeaderField:@"X-Who"];
    other.cachePolicy = NSURLRequestReturnCacheDataDontLoad;
    printf("only from the cache, where another's is kept: %s, asked %d\n", load(session, other).UTF8String, answers);
    /* no-store leaves nothing in the folder, nor what was kept before */
    NSUInteger before = files(folder).count;
    extra = @"Cache-Control: max-age=0\r\n";
    load(session, to(@"/secret"));
    NSUInteger with = files(folder).count;
    extra = @"Cache-Control: no-store\r\n";
    load(session, to(@"/secret"));
    printf("no-store after one that was kept: %lu file more, then %lu\n", with - before, files(folder).count - before);
    [session invalidateAndCancel];
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        signal(SIGPIPE, SIG_IGN);
        if (argc == 4 && !strcmp(argv[1], "share"))
            return share([NSURL fileURLWithPath:@(argv[2])], atoi(argv[3]));
        NSFileManager *fm = [NSFileManager defaultManager];
        NSURL *top = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingFormat:@"finch-urlcache-files-%d", getpid()]], *folder = [top URLByAppendingPathComponent:@"a"];
        [fm createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL];

        for (NSString *name in @[ @"0123456789abcdef.cache", @"notes.cache", @"0123456789abcdef.txt" ])
            [@"old" writeToURL:[folder URLByAppendingPathComponent:name] atomically:NO encoding:NSUTF8StringEncoding error:NULL];
        NSURLRequest *a = request(@"http://a.test/a", nil), *b = request(@"http://a.test/b", nil);
        printf("at first: %s\n", stored(cache_in(folder, 1 << 20), a).UTF8String);
        printf("the folder after a look: %s\n", [files(folder) componentsJoinedByString:@" "].UTF8String);
        [fm removeItemAtURL:folder error:NULL];

        store(cache_in(folder, 1 << 20), a, @"first");
        struct stat st;
        stat(folder.fileSystemRepresentation, &st);
        printf("made: folder %o", st.st_mode & 0777);
        NSURL *file = [folder URLByAppendingPathComponent:files(folder).firstObject];
        stat(file.fileSystemRepresentation, &st);
        printf(", file %o; read by another cache: %s\n", st.st_mode & 0777, stored(cache_in(folder, 1 << 20), a).UTF8String);
        NSData *good = [NSData dataWithContentsOfURL:file];

        int noticed = 0, gone = 0, tried = 0;
        for (NSUInteger at = 0; at < good.length; at += good.length > 400 && at > 60 ? 37 : 1) {
            NSMutableData *bad = [good mutableCopy];
            ((uint8_t *)bad.mutableBytes)[at] ^= 0x20;
            [bad writeToURL:file atomically:NO];
            tried++;
            noticed += [stored(cache_in(folder, 1 << 20), a) isEqualToString:@"nothing"];
            gone += ![fm fileExistsAtPath:file.path];
        }
        printf("a byte changed: all noticed %d, all thrown away %d\n", noticed == tried, gone == tried);
        noticed = tried = 0;
        for (NSUInteger length = 0; length < good.length; length += length < 60 ? 1 : 41, tried++) {
            [[good subdataWithRange:NSMakeRange(0, length)] writeToURL:file atomically:NO];
            noticed += [stored(cache_in(folder, 1 << 20), a) isEqualToString:@"nothing"];
        }
        printf("cut short: all noticed %d\n", noticed == tried);
        store(cache_in(folder, 1 << 20), b, @"second");
        NSURL *itsFile = [folder URLByAppendingPathComponent:files(folder).firstObject];
        [good writeToURL:itsFile atomically:NO];
        printf("another URL's file in its place: %s\n", stored(cache_in(folder, 1 << 20), b).UTF8String);

        NSURLCache *cache = cache_in(folder, 1 << 20);
        store(cache, request(@"http://a.test/p", @"one.test"), @"one's");
        printf("partitions: %s, %s, %s; ", stored(cache, request(@"http://a.test/p", @"one.test")).UTF8String, stored(cache, request(@"http://a.test/p", @"two.test")).UTF8String, stored(cache, request(@"http://a.test/p", nil)).UTF8String);
        store(cache, request(@"http://a.test/f#part", nil), @"whole");
        printf("a fragment: %s\n", stored(cache, request(@"http://a.test/f", nil)).UTF8String);
        [cache removeAllCachedResponses];
        printf("all removed: %lu files\n", files(folder).count);

        cache = cache_in(folder, 200000);
        BOOL within = YES;
        for (int i = 0; i < 60; i++) {
            store(cache, request([NSString stringWithFormat:@"http://a.test/big%d", i], nil), [@"" stringByPaddingToLength:9000 withString:@"x" startingAtIndex:0]);
            within &= cache.currentDiskUsage <= 200000;
        }
        printf("within its size: %d, the first %s, the last kept %d\n", within, stored(cache, request(@"http://a.test/big0", nil)).UTF8String, stored(cache, request(@"http://a.test/big59", nil)).length == 9000);
        [cache removeAllCachedResponses];

        pid_t child[PROCESSES];
        int bad = 0;
        for (int i = 0; i < PROCESSES; i++) {
            char which[8];
            snprintf(which, sizeof which, "%d", i);
            if (posix_spawn(&child[i], argv[0], NULL, NULL, (char *[]){argv[0], "share", (char *)folder.fileSystemRepresentation, which, NULL}, environ))
                child[i] = 0, bad++;
        }
        for (int i = 0; i < PROCESSES; i++) {
            int status = 1;
            if (child[i])
                waitpid(child[i], &status, 0);
            bad += status != 0;
        }
        NSUInteger left = 0;
        for (NSString *f in files(folder))
            left += ![f.pathExtension isEqualToString:@"entry"];
        printf("%d processes in one folder: %d read something wrong; unfinished files left: %lu\n", PROCESSES, bad, left);

        stricter([top URLByAppendingPathComponent:@"b"]);
        [fm removeItemAtURL:top error:NULL];
    }
    return 0;
}
