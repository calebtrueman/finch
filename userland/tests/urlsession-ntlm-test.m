/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* NSURLSession's NTLM sign-in (MS-NLMP), against a server on the loopback interface that checks the
   answers itself: the same output on Apple's Foundation and Finch's (tools/host-tests.sh).
   Every name and password here is made up. */
#import <Foundation/Foundation.h>
#include <CommonCrypto/CommonCrypto.h>
#include <dlfcn.h>
#include <netinet/in.h>
#include <stdatomic.h>
#include <stdio.h>
#include <sys/socket.h>

static int port;
static atomic_int connections;
static NSMutableArray *lines; /* what the server saw */

static void
saw(NSString *s)
{
    @synchronized(lines) { [lines addObject:s]; }
}

static uint32_t le32(const uint8_t *p) { return p[0] | p[1] << 8 | p[2] << 16 | (uint32_t)p[3] << 24; }
static uint16_t le16(const uint8_t *p) { return (uint16_t)(p[0] | p[1] << 8); }

static NSData *
field(NSData *m, NSUInteger at)
{
    if (m.length < at + 8) return nil;
    const uint8_t *p = (const uint8_t *)m.bytes + at;
    uint32_t n = le16(p), from = le32(p + 4);
    return from <= m.length && n <= m.length - from ? [m subdataWithRange:NSMakeRange(from, n)] : nil;
}

static NSString *
text(NSData *d, uint32_t flags)
{
    return [[NSString alloc] initWithData:d ?: [NSData data] encoding:flags & 1 ? NSUTF16LittleEndianStringEncoding : NSASCIIStringEncoding];
}

static NSData *
hmac(NSData *key, NSData *a, NSData *b)
{
    NSMutableData *all = [a mutableCopy], *out = [NSMutableData dataWithLength:16];
    [all appendData:b];
    CCHmac(kCCHmacAlgMD5, key.bytes, key.length, all.bytes, all.length, out.mutableBytes);
    return out;
}

static NSData *
utf16(NSString *s)
{
    return [s dataUsingEncoding:NSUTF16LittleEndianStringEncoding];
}

static const uint8_t nonce[8] = {1, 2, 3, 4, 5, 6, 7, 8};

/* The av pairs a server describes itself by; time: with its clock, which asks for a checksum. */
static NSData *
target_info(BOOL time)
{
    NSMutableData *d = [NSMutableData data];
    void (^add)(uint16_t, NSData *) = ^(uint16_t id, NSData *v) {
      uint16_t head[2] = {id, (uint16_t)v.length};
      [d appendBytes:head length:4];
      [d appendData:v];
    };
    add(2, utf16(@"FINCH"));
    add(1, utf16(@"NEST"));
    add(4, utf16(@"finch.test"));
    add(3, utf16(@"nest.finch.test"));
    if (time) {
        uint64_t t = 133000000000000000ULL;
        add(7, [NSData dataWithBytes:&t length:8]);
    }
    add(0, [NSData data]);
    return d;
}

static uint32_t server_flags;
static BOOL server_time;

static NSString *
type2(void)
{
    NSData *name = utf16(@"FINCH"), *info = target_info(server_time);
    uint8_t h[56] = "NTLMSSP";
    h[8] = 2;
    h[12] = h[14] = (uint8_t)name.length;
    h[16] = 56;
    memcpy(h + 20, &server_flags, 4);
    memcpy(h + 24, nonce, 8);
    h[40] = h[42] = (uint8_t)info.length;
    h[44] = (uint8_t)(56 + name.length);
    h[48] = 10;
    h[55] = 15;
    NSMutableData *m = [NSMutableData dataWithBytes:h length:56];
    [m appendData:name];
    [m appendData:info];
    return [m base64EncodedStringWithOptions:0];
}

/* Check a type 3 message: who it is from, and that its answer is right for the password "seed". */
static BOOL
check(NSData *m, NSMutableString *say)
{
    const uint8_t *p = m.bytes;
    uint32_t flags = m.length >= 64 ? le32(p + 60) : 0;
    NSData *lm = field(m, 12), *nt = field(m, 20);
    NSString *domain = text(field(m, 28), flags), *user = text(field(m, 36), flags), *station = text(field(m, 44), flags);
    [say appendFormat:@" user '%@' domain '%@' station '%@' flags %08x lm %lu nt %s", user, domain, station,
                      flags, (unsigned long)lm.length, nt.length > 24 ? "v2" : nt.length == 24 ? "v1" : "none"];
    NSData *secret = utf16(@"seed");
    uint8_t md4[16];
#pragma clang diagnostic push
#pragma clang diagnostic ignored "-Wdeprecated-declarations"
    CC_MD4(secret.bytes, (CC_LONG)secret.length, md4);
#pragma clang diagnostic pop
    BOOL right = NO;
    if (nt.length > 44) {
        NSData *key = hmac([NSData dataWithBytes:md4 length:16], utf16(user.uppercaseString), utf16(domain));
        NSData *blob = [nt subdataWithRange:NSMakeRange(16, nt.length - 16)];
        right = [[nt subdataWithRange:NSMakeRange(0, 16)] isEqual:hmac(key, [NSData dataWithBytes:nonce length:8], blob)];
        const uint8_t *b = blob.bytes; /* (its time: Finch takes the server's, macOS its own) */
        [say appendFormat:@" blob %d.%d pairs", b[0], b[1]];
        for (NSUInteger at = 28; at + 4 <= blob.length;) {
            uint16_t id = le16(b + at), n = le16(b + at + 2);
            if (!id || at + 4 + n > blob.length) { [say appendFormat:@" end, %lu after", (unsigned long)(blob.length - at - 4)]; break; }
            NSData *v = [blob subdataWithRange:NSMakeRange(at + 4, n)];
            if (id == 6) [say appendFormat:@" 6=%u", le32(v.bytes)];
            else if (id == 9) [say appendFormat:@" 9=%@", [text(v, 1) stringByReplacingOccurrencesOfString:@(port).stringValue withString:@"PORT"]];
            else if (id == 10) [say appendFormat:@" 10=%s", [v isEqual:[NSMutableData dataWithLength:16]] ? "zero" : "set"];
            else [say appendFormat:@" %d", id];
            at += 4 + n;
        }
    }
    [say appendFormat:@" %s", right ? "right" : "wrong"];
    return right;
}

static void
serve(int fd, int connection)
{
    int nth = 0;
    BOOL signedIn = NO, asked = NO;
    char in[65536];
    size_t have = 0;
    for (;;) {
        char *end;
        in[have] = 0;
        while (!(end = strstr(in, "\r\n\r\n"))) {
            ssize_t n = have < sizeof in - 1 ? recv(fd, in + have, sizeof in - 1 - have, 0) : 0;
            if (n <= 0) { close(fd); return; }
            in[have += (size_t)n] = 0;
        }
        size_t head = (size_t)(end + 4 - in);
        *end = 0;
        NSString *text = @(in);
        char *length = strcasestr(in, "content-length: ");
        size_t body = length ? (size_t)atoi(length + 16) : 0;
        while (have < head + body) {
            ssize_t n = recv(fd, in + have, sizeof in - 1 - have, 0);
            if (n <= 0) { close(fd); return; }
            have += (size_t)n;
        }
        memmove(in, in + head + body, have -= head + body);
        nth++;
        NSArray *words = [[text componentsSeparatedByString:@"\r\n"][0] componentsSeparatedByString:@" "];
        NSString *path = words[1], *auth = nil;
        for (NSString *l in [text componentsSeparatedByString:@"\r\n"])
            if ([l.lowercaseString hasPrefix:@"authorization: "]) auth = [l substringFromIndex:15];
        NSMutableString *say = [NSMutableString stringWithFormat:@"  %d.%d %@ %@ body %zu:", connection, nth, words[0], path, body];
        NSString *offer = nil;
        BOOL ok = NO, drop = NO;
        if ([auth hasPrefix:@"NTLM "]) {
            NSData *m = [[NSData alloc] initWithBase64EncodedString:[auth substringFromIndex:5] options:0];
            const uint8_t *p = m.bytes;
            if (m.length >= 16 && p[8] == 1) {
                [say appendFormat:@" type 1, %lu bytes flags %08x", (unsigned long)m.length, le32(p + 12)];
                asked = YES;
                offer = [path isEqual:@"/badoffer"] ? @"NTLM !!!!" : [@"NTLM " stringByAppendingString:type2()];
                drop = [path isEqual:@"/drops"];
            } else if (m.length >= 64 && p[8] == 3) {
                [say appendString:@" type 3"];
                if (!asked) [say appendString:@" (not after type 1 here)"];
                ok = signedIn = check(m, say) && asked;
                asked = NO;
            }
        } else if (auth) {
            [say appendFormat:@" %@", [auth componentsSeparatedByString:@" "][0]];
            ok = [path hasPrefix:@"/both"];
        } else {
            [say appendString:signedIn ? @" none, signed in" : @" none"];
            ok = signedIn;
        }
        saw(say);
        NSString *reply;
        if (ok) reply = @"HTTP/1.1 200 OK\r\nContent-Length: 2\r\n\r\nin";
        else {
            NSString *offers = offer ? [NSString stringWithFormat:@"WWW-Authenticate: %@\r\n", offer]
                : [path isEqual:@"/both"] ? @"WWW-Authenticate: Basic realm=\"nest\"\r\nWWW-Authenticate: NTLM\r\n"
                : [path isEqual:@"/bothfirst"] ? @"WWW-Authenticate: NTLM\r\nWWW-Authenticate: Basic realm=\"nest\"\r\n"
                : @"WWW-Authenticate: NTLM\r\n";
            reply = [NSString stringWithFormat:@"HTTP/1.1 401 Unauthorized\r\n%@%@Content-Length: 3\r\n\r\nout", offers,
                              drop ? @"Connection: close\r\n" : @""];
        }
        send(fd, reply.UTF8String, strlen(reply.UTF8String), 0);
        if (drop) { close(fd); return; }
    }
}

@interface Watcher : NSObject <NSURLSessionDataDelegate>
@property NSURLCredential *answer;
@property int answers; /* how many times to give it, then default handling */
@property (copy) void (^finished)(void);
@property NSInteger status;
@property NSMutableData *body;
@end

@implementation Watcher
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didReceiveChallenge:(NSURLAuthenticationChallenge *)c
    completionHandler:(void (^)(NSURLSessionAuthChallengeDisposition, NSURLCredential *))done
{
    NSURLProtectionSpace *p = c.protectionSpace;
    saw([NSString stringWithFormat:@"  challenge %@ realm %@ host %@ %@ proxy %d failures %ld proposed %@ response %ld",
                  [p.authenticationMethod stringByReplacingOccurrencesOfString:@"NSURLAuthenticationMethod" withString:@""], p.realm,
                  p.host, p.protocol, p.isProxy, (long)c.previousFailureCount, c.proposedCredential.user,
                  (long)((NSHTTPURLResponse *)c.failureResponse).statusCode]);
    if (self.answers-- > 0) done(NSURLSessionAuthChallengeUseCredential, self.answer);
    else done(NSURLSessionAuthChallengePerformDefaultHandling, nil);
}
- (void)URLSession:(NSURLSession *)s dataTask:(NSURLSessionDataTask *)t didReceiveData:(NSData *)d { [self.body appendData:d]; }
- (void)URLSession:(NSURLSession *)s task:(NSURLSessionTask *)t didCompleteWithError:(NSError *)e
{
    saw([NSString stringWithFormat:@"  done %ld '%@' error %ld", (long)((NSHTTPURLResponse *)t.response).statusCode,
                  [[NSString alloc] initWithData:self.body encoding:NSUTF8StringEncoding], (long)e.code]);
    self.finished();
}
@end

static void
get(NSURLSession *session, Watcher *w, NSString *method, NSString *path, NSString *user, NSString *password, int answers)
{
    NSMutableURLRequest *r = [NSMutableURLRequest requestWithURL:[NSURL URLWithString:[NSString stringWithFormat:@"http://127.0.0.1:%d%@", port, path]]];
    r.HTTPMethod = method;
    if (![method isEqual:@"GET"]) r.HTTPBody = [@"some words to send" dataUsingEncoding:NSUTF8StringEncoding];
    r.timeoutInterval = 10;
    w.body = [NSMutableData data];
    w.answers = answers;
    w.answer = user ? [NSURLCredential credentialWithUser:user password:password persistence:NSURLCredentialPersistenceNone] : nil;
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    w.finished = ^{ dispatch_semaphore_signal(done); };
    [[session dataTaskWithRequest:r] resume];
    if (dispatch_semaphore_wait(done, dispatch_time(DISPATCH_TIME_NOW, 20 * NSEC_PER_SEC))) saw(@"  nothing in 20 seconds");
    usleep(20000);
    @synchronized(lines) {
        for (NSString *l in lines) printf("%s\n", l.UTF8String);
        [lines removeAllObjects];
    }
}

static void
scene(const char *name, void (^body)(NSURLSession *, Watcher *))
{
    printf("== %s\n", name);
    connections = 0;
    Watcher *w = [Watcher new];
    NSURLSession *s = [NSURLSession sessionWithConfiguration:NSURLSessionConfiguration.ephemeralSessionConfiguration delegate:w delegateQueue:nil];
    body(s, w);
    [s invalidateAndCancel];
}

int
main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        signal(SIGPIPE, SIG_IGN);
        Dl_info where;
        dladdr((__bridge void *)NSURLSession.class, &where);
        printf("%s\n", where.dli_fname);
        lines = [NSMutableArray array];
        int l = socket(AF_INET, SOCK_STREAM, 0);
        struct sockaddr_in a = {.sin_len = sizeof a, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
        socklen_t n = sizeof a;
        if (bind(l, (struct sockaddr *)&a, sizeof a) || listen(l, 16) || getsockname(l, (struct sockaddr *)&a, &n)) return 2;
        port = ntohs(a.sin_port);
        [NSThread detachNewThreadWithBlock:^{
          for (;;) {
              int fd = accept(l, NULL, NULL);
              if (fd < 0) return;
              int number = atomic_fetch_add(&connections, 1) + 1;
              [NSThread detachNewThreadWithBlock:^{ serve(fd, number); }];
          }
        }];
        const uint32_t usual = 0xe2898235; /* what Windows servers offer: Unicode, extended security, 128 bits, target info */
        server_flags = usual;
        server_time = YES;
        scene("signing in, then using the connection", ^(NSURLSession *s, Watcher *w) {
          get(s, w, @"GET", @"/a", @"robin", @"seed", 1);
          get(s, w, @"GET", @"/b", @"robin", @"seed", 1);
          get(s, w, @"POST", @"/c", @"robin", @"seed", 1);
        });
        scene("a domain", ^(NSURLSession *s, Watcher *w) { get(s, w, @"GET", @"/a", @"WOOD\\Robin", @"seed", 1); });
        scene("a domain after the name", ^(NSURLSession *s, Watcher *w) { get(s, w, @"GET", @"/a", @"robin@wood.test", @"seed", 1); });
        scene("a name past ASCII", ^(NSURLSession *s, Watcher *w) { get(s, w, @"GET", @"/a", @"m\u00e9sange", @"seed", 1); });
        scene("a body", ^(NSURLSession *s, Watcher *w) { get(s, w, @"POST", @"/a", @"robin", @"seed", 1); });
        scene("the wrong password", ^(NSURLSession *s, Watcher *w) { get(s, w, @"GET", @"/a", @"robin", @"twig", 1); });
        scene("wrong three times", ^(NSURLSession *s, Watcher *w) { get(s, w, @"GET", @"/a", @"robin", @"twig", 3); });
        scene("no credential", ^(NSURLSession *s, Watcher *w) { get(s, w, @"GET", @"/a", nil, nil, 0); });
        for (NSString *p in @[ @"/both", @"/bothfirst" ])
            scene(p.UTF8String, ^(NSURLSession *s, Watcher *w) { get(s, w, @"GET", p, @"robin", @"seed", 1); });
        scene("an offer that isn't one", ^(NSURLSession *s, Watcher *w) { get(s, w, @"GET", @"/badoffer", @"robin", @"seed", 1); });
        scene("closed in the middle", ^(NSURLSession *s, Watcher *w) { get(s, w, @"GET", @"/drops", @"robin", @"seed", 1); });
        server_time = NO;
        scene("a server without a clock", ^(NSURLSession *s, Watcher *w) { get(s, w, @"GET", @"/a", @"robin", @"seed", 1); });
    }
    return 0;
}
