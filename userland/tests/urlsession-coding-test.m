/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Compressed bodies in NSURLSession, right and wrong ones, and the headers that ask for them,
   against a server on the loopback interface: the same output on Apple's Foundation and Finch's
   (tools/host-tests.sh). */
#import <Foundation/Foundation.h>
#include <compression.h>
#include <dlfcn.h>
#include <netinet/in.h>
#include <spawn.h>
#include <stdio.h>
#include <sys/socket.h>
#include <zlib.h>

extern char **environ;
static int port;

static NSData *text(size_t n)
{
    NSMutableData *d = [NSMutableData dataWithLength:n];
    char *p = d.mutableBytes;
    uint32_t x = 1;
    for (size_t i = 0; i < n; i++) {
        x = x * 1103515245 + 12345;
        p[i] = n > 6400 ? (char)('a' + (x >> 16) % 13) : "compressed text, over and over. "[i % 32];
    }
    return d;
}

static NSData *deflated(NSData *in, int bits)
{
    z_stream z = {0};
    deflateInit2(&z, 9, Z_DEFLATED, bits, 8, Z_DEFAULT_STRATEGY);
    NSMutableData *out = [NSMutableData dataWithLength:deflateBound(&z, in.length) + 32];
    z.next_in = (Bytef *)in.bytes, z.avail_in = (uInt)in.length;
    z.next_out = out.mutableBytes, z.avail_out = (uInt)out.length;
    deflate(&z, Z_FINISH);
    out.length = z.total_out;
    deflateEnd(&z);
    return out;
}

static NSData *brotli(NSData *in)
{
    NSMutableData *out = [NSMutableData dataWithLength:in.length + 1000];
    out.length = compression_encode_buffer(out.mutableBytes, out.length, in.bytes, in.length, NULL, COMPRESSION_BROTLI);
    return out;
}

static NSData *spoiled(NSData *in, NSUInteger at, NSUInteger n)
{
    NSMutableData *d = [in mutableCopy];
    memset((char *)d.mutableBytes + at, 0xff, n);
    return d;
}

static NSData *joined(NSData *a, NSData *b)
{
    NSMutableData *d = [a mutableCopy];
    [d appendData:b];
    return d;
}

static NSArray *body_named(NSString *name)
{
    static NSDictionary *all;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        NSData *t = text(6400), *g = deflated(t, 31), *b = brotli(t), *large = deflated(text(3000000), 31);
        NSData *junk = [@"junk after" dataUsingEncoding:NSUTF8StringEncoding];
        all = @{
            @"plain" : @[ @"", t ], @"identity" : @[ @"identity", t ], @"unknown" : @[ @"zstd", t ],
            @"gzip" : @[ @"gzip", g ], @"xgzip" : @[ @"x-gzip", g ], @"upper" : @[ @"GZIP", g ],
            @"deflate" : @[ @"deflate", deflated(t, 15) ], @"rawdeflate" : @[ @"deflate", deflated(t, -15) ], @"br" : @[ @"br", b ],
            @"both" : @[ @"deflate, gzip", deflated(deflated(t, 15), 31) ], @"notgzip" : @[ @"gzip", t ],
            @"notdeflate" : @[ @"deflate", t ], @"notbr" : @[ @"br", spoiled(b, 0, b.length) ],
            @"cutgzip" : @[ @"gzip", [g subdataWithRange:NSMakeRange(0, g.length - 20)] ],
            @"corrupt" : @[ @"gzip", spoiled(g, 30, 20) ], @"badsum" : @[ @"gzip", spoiled(g, g.length - 8, 4) ],
            @"trailing" : @[ @"gzip", joined(g, junk) ], @"trailingzlib" : @[ @"deflate", joined(deflated(t, 15), junk) ],
            @"trailingraw" : @[ @"deflate", joined(deflated(t, -15), junk) ],
            @"cutraw" : @[ @"deflate", [deflated(t, -15) subdataWithRange:NSMakeRange(0, 40)] ], @"largeraw" : @[ @"deflate", deflated(text(3000000), -15) ], @"members" : @[ @"gzip", joined(g, g) ], @"empty" : @[ @"gzip", [NSData data] ],
            @"large" : @[ @"gzip", large ], @"largebr" : @[ @"br", brotli(text(3000000)) ],
            @"largecut" : @[ @"gzip", [large subdataWithRange:NSMakeRange(0, 900000)] ],
        };
    });
    return all[name];
}

static void send_all(int fd, const void *p, size_t n)
{
    ssize_t w;
    for (const char *at = p; n && (w = send(fd, at, n, 0)) > 0; at += w, n -= (size_t)w)
        ;
}

/* /BODY/NAME?type=...&disposition=...&chunked&status=... */
static void serve(int fd)
{
    char in[8192];
    size_t have = 0;
    ssize_t n;
    while (have < sizeof in - 1 && (n = recv(fd, in + have, sizeof in - 1 - have, 0)) > 0) {
        have += (size_t)n;
        in[have] = 0;
        if (strstr(in, "\r\n\r\n")) break;
    }
    in[have] = 0;
    NSArray *lines = [@(in) componentsSeparatedByString:@"\r\n"];
    NSArray *words = [lines[0] componentsSeparatedByString:@" "];
    if (words.count < 2) return;
    NSURLComponents *u = [NSURLComponents componentsWithString:words[1]];
    NSMutableDictionary *q = [NSMutableDictionary dictionary];
    for (NSURLQueryItem *i in u.queryItems) q[i.name] = i.value ?: @"";
    NSString *name = [u.path componentsSeparatedByString:@"/"][1];
    NSMutableString *head = [NSMutableString stringWithFormat:@"HTTP/1.1 %@ OK\r\nConnection: close\r\n", q[@"status"] ?: @"200"];
    NSData *body;
    if ([name isEqual:@"headers"]) {
        NSMutableArray *kept = [NSMutableArray array];
        for (NSString *l in lines)
            if ([l.lowercaseString hasPrefix:@"accept"]) [kept addObject:l];
        [kept sortUsingSelector:@selector(caseInsensitiveCompare:)];
        body = [[kept componentsJoinedByString:@"; "] dataUsingEncoding:NSUTF8StringEncoding];
    } else {
        NSArray *a = body_named(name);
        body = a[1];
        if ([a[0] length]) [head appendFormat:@"Content-Encoding: %@\r\n", a[0]];
    }
    if (![q[@"type"] isEqual:@"none"]) [head appendFormat:@"Content-Type: %@\r\n", q[@"type"] ?: @"text/plain"];
    if (q[@"disposition"]) [head appendFormat:@"Content-Disposition: attachment; filename=%@\r\n", q[@"disposition"]];
    if (!q[@"chunked"]) {
        [head appendFormat:@"Content-Length: %lu\r\n\r\n", (unsigned long)body.length];
        NSData *h = [head dataUsingEncoding:NSUTF8StringEncoding];
        send_all(fd, joined(h, [words[0] isEqual:@"HEAD"] ? [NSData data] : body).bytes,
                 h.length + ([words[0] isEqual:@"HEAD"] ? 0 : body.length));
        return;
    }
    [head appendString:@"Transfer-Encoding: chunked\r\n\r\n"];
    NSMutableData *out = [[head dataUsingEncoding:NSUTF8StringEncoding] mutableCopy];
    for (NSUInteger i = 0; i < body.length; i += 7) {
        NSUInteger k = MIN(7, body.length - i);
        [out appendData:[[NSString stringWithFormat:@"%lx\r\n", (unsigned long)k] dataUsingEncoding:NSUTF8StringEncoding]];
        [out appendBytes:(const char *)body.bytes + i length:k];
        [out appendBytes:"\r\n" length:2];
    }
    [out appendBytes:"0\r\n\r\n" length:5];
    send_all(fd, out.bytes, out.length);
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
            [NSThread detachNewThreadWithBlock:^{
                @autoreleasepool { serve(fd); }
                /* (closing with input unread would cut off what was sent) */
                shutdown(fd, SHUT_WR);
                char rest[256];
                while (recv(fd, rest, sizeof rest, 0) > 0)
                    ;
                close(fd);
            }];
        }
    }];
}

@interface Delegate : NSObject <NSURLSessionDataDelegate, NSURLSessionDownloadDelegate> {
  @public
    dispatch_semaphore_t done;
    NSMutableData *got;
    int64_t written, promised;
    BOOL quiet;
}
@end
@implementation Delegate
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveResponse:(NSHTTPURLResponse *)r
    completionHandler:(void (^)(NSURLSessionResponseDisposition))handler
{
    printf("  response type %s, name %s, coding %s", r.MIMEType.UTF8String, r.suggestedFilename.UTF8String,
           [r valueForHTTPHeaderField:@"Content-Encoding"].UTF8String ?: "none");
    /* (whether a coded body's length is known when the response is shown depends on timing) */
    if (quiet || [r valueForHTTPHeaderField:@"Content-Encoding"]) printf("\n");
    else printf(", length %s, expected %lld\n", [r valueForHTTPHeaderField:@"Content-Length"].UTF8String, r.expectedContentLength);
    handler(NSURLSessionResponseAllow);
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveData:(NSData *)d { [got appendData:d]; }
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didWriteData:(int64_t)n
    totalBytesWritten:(int64_t)w totalBytesExpectedToWrite:(int64_t)e { written = w, promised = e; }
- (void)URLSession:(NSURLSession *)s downloadTask:(NSURLSessionDownloadTask *)t didFinishDownloadingToURL:(NSURL *)u
{
    [got setData:[NSData dataWithContentsOfURL:u]];
    printf("  file, %lld written", written);
    if (quiet || [((NSHTTPURLResponse *)t.response) valueForHTTPHeaderField:@"Content-Encoding"]) printf("\n");
    else printf(" of %lld\n", promised);
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didFinishCollectingMetrics:(NSURLSessionTaskMetrics *)m
{
    NSURLSessionTaskTransactionMetrics *x = m.transactionMetrics.lastObject;
    if (!quiet) printf("  on the wire %lld", x.countOfResponseBodyBytesReceived);
    printf("  decoded %lld\n", x.countOfResponseBodyBytesAfterDecoding);
}
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e
{
    printf("  %lu bytes, sum %08lx, received %lld, error %s %ld\n", (unsigned long)got.length,
           crc32(0, got.bytes, (uInt)got.length), t.countOfBytesReceived, e.domain.UTF8String ?: "none", (long)e.code);
    dispatch_semaphore_signal(done);
}
@end

static void load(NSString *path, BOOL download)
{
    @autoreleasepool {
        printf("%s %s\n", download ? "download" : "data", path.UTF8String);
        Delegate *d = [Delegate new];
        d->done = dispatch_semaphore_create(0);
        d->got = [NSMutableData new];
        d->quiet = [path containsString:@"chunked"];
        NSURLSession *s = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration delegate:d
                                                   delegateQueue:nil];
        NSURL *u = [NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/%@", port, path]];
        [download ? (NSURLSessionTask *)[s downloadTaskWithURL:u] : [s dataTaskWithURL:u] resume];
        dispatch_semaphore_wait(d->done, DISPATCH_TIME_FOREVER);
        [s finishTasksAndInvalidate];
    }
}

static void ask(NSString *method, NSString *path, NSDictionary *fields)
{
    @autoreleasepool {
        NSMutableURLRequest *r = [NSMutableURLRequest
            requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d/%@", port, path]]];
        r.HTTPMethod = method;
        r.allHTTPHeaderFields = fields;
        dispatch_semaphore_t done = dispatch_semaphore_create(0);
        [[NSURLSession.sharedSession dataTaskWithRequest:r completionHandler:^(NSData *d, NSURLResponse *q, NSError *e) {
            printf("%s %s %s: %lu bytes, type %s, name %s, error %ld%s%s\n", method.UTF8String, path.UTF8String,
                   [[fields.description componentsSeparatedByCharactersInSet:NSCharacterSet.newlineCharacterSet]
                       componentsJoinedByString:@""].UTF8String ?: "-", (unsigned long)d.length, q.MIMEType.UTF8String,
                   q.suggestedFilename.UTF8String, (long)e.code, [path isEqual:@"headers"] ? ": " : "",
                   [path isEqual:@"headers"] ? [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding].UTF8String : "");
            dispatch_semaphore_signal(done);
        }] resume];
        dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
    }
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        start_server();
        if (argc > 1) { /* run again for a language */
            printf("%s ", argv[2]);
            ask(@"GET", @"headers", nil);
            return 0;
        }
        Dl_info info;
        dladdr((__bridge const void *)[NSURLSession class], &info);
        fprintf(stderr, "%s\n", info.dli_fname);
        for (int download = 0; download < 2; download++) {
            for (NSString *b in @[ @"plain", @"identity", @"unknown", @"gzip", @"xgzip", @"upper", @"deflate", @"rawdeflate", @"br",
                                   @"both", @"notgzip", @"notdeflate", @"notbr", @"cutgzip", @"corrupt", @"badsum", @"trailing",
                                   @"trailingzlib", @"trailingraw", @"cutraw", @"largeraw",
                                   @"large", @"largebr", @"largecut" ])
                load([b stringByAppendingString:@"/x"], download);
            load(@"gzip/x?chunked", download);
            load(@"br/x?chunked", download);
            load(@"members/x?chunked", download);
            load(@"empty/x?chunked", download);
        }
        NSArray *types = @[ @"application/x-gzip", @"application/gzip", @"application/x-tar", @"application/octet-stream", @"text/plain",
                            @"application/json", @"application/x-tgz", @"none" ];
        for (NSString *name in @[ @"a", @"a.gz", @"a.tgz", @"a.GZ", @"tgz", @"a.gzip", @"a.gz.txt", @"a.svgz" ])
            for (NSString *type in types) ask(@"GET", [NSString stringWithFormat:@"gzip/%@?type=%@", name, type], nil);
        for (NSString *file in @[ @"x.gz", @"x.tgz", @"x.tar.gz", @"\%22x.GZ\%22", @"x.txt", @"xgz", @"x.tar" ])
            for (NSString *type in @[ @"text/plain", @"application/octet-stream" ])
                ask(@"GET", [NSString stringWithFormat:@"gzip/a.gz?type=%@&disposition=%@", type, file], nil);
        ask(@"HEAD", @"gzip/x", nil);
        ask(@"GET", @"gzip/x?status=404", nil);
        ask(@"GET", @"gzip/x?type=none", nil);
        for (NSString *e in @[ @"identity", @"gzip", @"" ]) {
            ask(@"GET", @"headers", @{ @"Accept-Encoding" : e, @"Accept-Language" : @"x" });
            ask(@"GET", @"gzip/x", @{ @"Accept-Encoding" : e });
        }
        for (NSString *l in [@"en en-US en-CA en-AU en-IN en-GB en-ZA fr fr-FR fr-CA fr-CH es es-ES es-419 es-MX es-AR it it-IT pt pt-BR "
                              "pt-PT pt-AO zh-Hans zh-Hans-CN zh-Hant zh-Hant-TW zh-Hant-HK zh-HK zh-TW yue-Hant-HK ko ko-KR ja ja-JP ru "
                              "ru-RU nl nl-BE sv sv-SE da nb no nn-NO ar ar-EG he uk tr pl fi th vi hi id cs el hu ro sk hr ca ms sl lt et "
                              "bg sr sr-RS sr-Latn-RS uz ur pa-Arab-PK az-Latn-AZ de de-AT de-CH ga cy eu gl is mt sq"
                 componentsSeparatedByString:@" "]) {
            char *args[] = {argv[0], "-AppleLanguages", (char *)[NSString stringWithFormat:@"(%@)", l].UTF8String, NULL};
            pid_t child;
            int status;
            if (posix_spawn(&child, argv[0], NULL, NULL, args, environ) == 0) waitpid(child, &status, 0);
        }
    }
    return 0;
}
