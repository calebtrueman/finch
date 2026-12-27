/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Proxies for URL loads (docs/design/FOUNDATION.md, "Proxies"):
 *
 *   - a configuration's connectionProxyDictionary, or without one the system's proxy
 *     settings; CFNetwork works out which of them a URL goes through. An http request goes
 *     to its HTTP proxy as it is, with the whole URL (RFC 9112, 3.2.2); anything else through
 *     HTTP CONNECT (RFC 9110, 9.3.6) or SOCKS 5 (RFC 1928, with RFC 1929's passwords).
 *   - proxyConfigurations, Network.framework's: always a tunnel. Network says which are for
 *     a host, and opens those that are behind TLS or are relays. Oblivious HTTP is for
 *     requests, not connections: each goes to Network by a socket of its own.
 *
 * Whatever goes wrong at a proxy is the load's error. Nothing goes around one unless its
 * configuration allows that.
 */
#import "NSURLSessionProxy_Finch.h"
#import <CFNetwork/CFNetwork.h>
#include <arpa/inet.h>
#include <dlfcn.h>
#include <errno.h>
#include <netinet/in.h>
#include <sys/socket.h>
#include <unistd.h>

@implementation FinchRoute
- (void)dealloc
{
    [_host release];
    [_user release];
    [_password release];
    [_proxy release];
    [super dealloc];
}
@end

/* What Network.framework's proxy configurations answer (userland/Network/ProxyTunnel.swift). */
@interface NSObject (FinchNetworkProxies)
/* Those for a host, in order: dictionaries with "kind" ("connect", "socks", "tunnel", "oblivious", "direct"), and
   "host", "port", "user" and "password". */
+ (NSArray<NSDictionary *> *)finchRoutesThrough:(NSArray *)proxies toHost:(NSString *)host;
/* A socket whose other end is the server's. */
- (int)finchTunnelToHost:(NSString *)host port:(int)port timeout:(double)timeout peer:(NSString **)peer
                peerPort:(int *)peerPort urlError:(NSInteger *)error;
/* A socket for one HTTP/1.1 request, which is asked by Oblivious HTTP. */
- (int)finchObliviousForScheme:(NSString *)scheme timeout:(double)timeout peer:(NSString **)peer
                      peerPort:(int *)peerPort urlError:(NSInteger *)error;
+ (NSInteger)finchObliviousFailureOf:(int)socket;
@end

static void *
cfnetwork(const char *name)
{
    static void *library;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ library = dlopen("/System/Library/Frameworks/CFNetwork.framework/CFNetwork", RTLD_LAZY); });
    return library ? dlsym(library, name) : NULL;
}
/* (one of CFNetwork's string constants) */
static NSString *
key(const char *name)
{
    CFStringRef *constant = cfnetwork(name);
    return constant ? (NSString *)*constant : @"";
}

static FinchRoute *
route(FinchRouteKind kind)
{
    FinchRoute *r = [[FinchRoute new] autorelease];
    r.kind = kind;
    return r;
}

static FinchRoute *
impossible(NSInteger failure)
{
    FinchRoute *r = route(FinchRouteImpossible);
    r.failure = failure;
    return r;
}

static NSString *
text(id value) { return [value isKindOfClass:[NSString class]] ? value : nil; }

static BOOL
this_computer(NSString *host)
{
    host = [host lowercaseString];
    struct in_addr a;
    return [host isEqualToString:@"localhost"] || [host hasSuffix:@".localhost"] || [host isEqualToString:@"::1"] ||
           (inet_pton(AF_INET, [host UTF8String], &a) == 1 && ntohl(a.s_addr) >> 24 == 127);
}

typedef struct {
    CFArrayRef proxies;
    BOOL done;
} AutoConfiguration;

static void
auto_configured(void *info, CFArrayRef proxies, CFErrorRef error)
{
    AutoConfiguration *a = info;
    a->proxies = proxies && !error ? CFRetain(proxies) : NULL;
    a->done = YES;
}

/* What a PAC file says for the URL; NULL when it can't be had or run. */
static CFArrayRef
copy_auto_configured(NSDictionary *proxy, NSURL *url, BOOL script)
{
    AutoConfiguration a = {0};
    CFStreamClientContext context = {.info = &a};
    CFRunLoopSourceRef source = NULL;
    if (script) {
        CFRunLoopSourceRef (*execute)(CFStringRef, CFURLRef, CFProxyAutoConfigurationResultCallback, CFStreamClientContext *) =
            cfnetwork("CFNetworkExecuteProxyAutoConfigurationScript");
        id given = proxy[key("kCFProxyAutoConfigurationJavaScriptKey")];
        source = text(given) && execute ? execute((CFStringRef)given, (CFURLRef)url, auto_configured, &context) : NULL;
    } else {
        CFRunLoopSourceRef (*execute)(CFURLRef, CFURLRef, CFProxyAutoConfigurationResultCallback, CFStreamClientContext *) =
            cfnetwork("CFNetworkExecuteProxyAutoConfigurationURL");
        id given = proxy[key("kCFProxyAutoConfigurationURLKey")];
        NSURL *location = [given isKindOfClass:[NSURL class]] ? given : text(given) ? [NSURL URLWithString:given] : nil;
        source = location && execute ? execute((CFURLRef)location, (CFURLRef)url, auto_configured, &context) : NULL;
    }
    if (!source)
        return NULL;
    CFStringRef mode = CFSTR("org.finch.proxy-auto-configuration");
    CFRunLoopAddSource(CFRunLoopGetCurrent(), source, mode);
    for (int seconds = 0; !a.done && seconds < 30; seconds++)
        CFRunLoopRunInMode(mode, 1, true);
    CFRunLoopSourceInvalidate(source);
    CFRelease(source);
    return a.proxies;
}

static void
add_dictionary_routes(NSMutableArray *routes, NSArray *proxies, NSDictionary *settings, NSURL *url, BOOL raw, BOOL automatic)
{
    for (NSDictionary *proxy in proxies) {
        NSString *type = proxy[key("kCFProxyTypeKey")];
        if ([type isEqual:key("kCFProxyTypeNone")]) {
            [routes addObject:route(FinchRouteDirect)];
            continue;
        }
        BOOL script = [type isEqual:key("kCFProxyTypeAutoConfigurationJavaScript")];
        if (script || [type isEqual:key("kCFProxyTypeAutoConfigurationURL")]) {
            CFArrayRef found = automatic ? NULL : copy_auto_configured(proxy, url, script);
            if (!found) {
                [routes addObject:impossible(kCFErrorPACFileError)];
                return;
            }
            add_dictionary_routes(routes, [(NSArray *)found autorelease], settings, url, raw, YES);
            return; /* (its answer is the whole answer) */
        }
        BOOL socks = [type isEqual:key("kCFProxyTypeSOCKS")];
        BOOL http = [type isEqual:key("kCFProxyTypeHTTP")] || [type isEqual:key("kCFProxyTypeHTTPS")];
        BOOL old = socks && [proxy[key("kCFStreamPropertySOCKSVersion")] isEqual:key("kCFStreamSocketSOCKSVersion4")];
        if ((!socks && !http) || old) {
            [routes addObject:impossible(old ? kCFSOCKSErrorUnsupportedServerVersion : kCFErrorHTTPProxyConnectionFailure)];
            continue;
        }
        BOOL plain = !raw && [[url scheme] caseInsensitiveCompare:@"http"] == NSOrderedSame;
        FinchRoute *r = route(socks ? FinchRouteSOCKS : plain ? FinchRouteForward : FinchRouteConnect);
        r.host = text(proxy[key("kCFProxyHostNameKey")]);
        r.port = [proxy[key("kCFProxyPortNumberKey")] intValue];
        if (socks) {
            r.user = text(settings[@"SOCKSUser"]) ?: text(settings[key("kCFStreamPropertySOCKSUser")]);
            r.password = text(settings[@"SOCKSPassword"]) ?: text(settings[key("kCFStreamPropertySOCKSPassword")]);
        }
        [routes addObject:r];
    }
}

static NSArray *
dictionary_routes(NSDictionary *settings, NSURL *url, BOOL raw)
{
    CFArrayRef (*copy)(CFURLRef, CFDictionaryRef) = cfnetwork("CFNetworkCopyProxiesForURL");
    if (!copy)
        return @[ impossible(kCFErrorHTTPProxyConnectionFailure) ];
    if (raw) { /* (as macOS's: such a connection goes through what https would) */
        NSURLComponents *parts = [[NSURLComponents new] autorelease];
        parts.scheme = @"https";
        parts.host = [url host];
        parts.port = [url port];
        url = parts.URL ?: url;
    }
    NSMutableArray *routes = [NSMutableArray array];
    add_dictionary_routes(routes, [(NSArray *)copy((CFURLRef)url, (CFDictionaryRef)settings) autorelease], settings, url, raw, NO);
    return [routes count] ? routes : @[ impossible(kCFErrorHTTPProxyConnectionFailure) ];
}

static NSArray *
configured_routes(NSArray *proxies, NSURL *url)
{
    Class network = [proxies[0] class];
    if (![network respondsToSelector:@selector(finchRoutesThrough:toHost:)])
        return @[ impossible(NSURLErrorCannotConnectToHost) ];
    NSMutableArray *routes = [NSMutableArray array];
    for (NSDictionary *found in [network finchRoutesThrough:proxies toHost:[url host] ?: @""]) {
        NSString *kind = found[@"kind"];
        FinchRoute *r = route([kind isEqual:@"direct"] ? FinchRouteDirect : [kind isEqual:@"connect"] ? FinchRouteConnect
                                                     : [kind isEqual:@"socks"] ? FinchRouteSOCKS
                                                     : [kind isEqual:@"oblivious"] ? FinchRouteOblivious : FinchRouteTunnel);
        r.configured = r.kind != FinchRouteDirect;
        r.host = found[@"host"];
        r.port = [found[@"port"] intValue];
        r.user = found[@"user"];
        r.password = found[@"password"];
        r.proxy = found[@"proxy"];
        [routes addObject:r];
    }
    return [routes count] ? routes : @[ impossible(NSURLErrorCannotConnectToHost) ];
}

NSArray<FinchRoute *> *
proxy_routes(NSURLSessionConfiguration *configuration, NSURL *url, BOOL raw)
{
    NSDictionary *own = configuration.connectionProxyDictionary;
    NSArray *proxies = [configuration valueForKey:@"proxyConfigurations"];
    if (own) {
        NSArray *routes = dictionary_routes(own, url, raw);
        if (![proxies count] || [(FinchRoute *)routes[0] kind] != FinchRouteDirect)
            return routes;
    }
    if ([proxies count])
        return configured_routes(proxies, url);
    CFDictionaryRef (*copy)(void) = this_computer([url host] ?: @"") ? NULL : cfnetwork("CFNetworkCopySystemProxySettings");
    NSDictionary *settings = copy ? [(NSDictionary *)copy() autorelease] : nil;
    return [settings count] ? dictionary_routes(settings, url, raw) : @[ route(FinchRouteDirect) ];
}

/* For Network's connections: the system's settings, if they have any proxy and the host isn't this
 * computer; and the ways to a host and port by them, as finchRoutesThrough:toHost: has them, with
 * "impossible" for one that can't be used. The second waits for a script. Both return what the
 * caller releases, as Swift expects of a function it calls by its name. */
extern NSDictionary *_FinchSystemProxySettings(NSString *host) __attribute__((visibility("default"), ns_returns_retained));
extern NSArray<NSDictionary *> *_FinchProxyRoutes(NSDictionary *settings, NSString *host, int port) __attribute__((visibility("default"), ns_returns_retained));

NSDictionary *
_FinchSystemProxySettings(NSString *host)
{
    CFDictionaryRef (*copy)(void) = this_computer(host) ? NULL : cfnetwork("CFNetworkCopySystemProxySettings");
    NSDictionary *settings = copy ? [(NSDictionary *)copy() autorelease] : nil;
    for (NSString *kind in @[ @"HTTPSEnable", @"SOCKSEnable", @"ProxyAutoConfigEnable", @"ProxyAutoDiscoveryEnable" ])
        if ([settings[kind] respondsToSelector:@selector(boolValue)] && [settings[kind] boolValue])
            return [settings retain];
    return nil;
}

NSArray<NSDictionary *> *
_FinchProxyRoutes(NSDictionary *settings, NSString *host, int port)
{
    NSURLComponents *parts = [[NSURLComponents new] autorelease];
    parts.scheme = @"https"; /* (a connection goes through what https would) */
    parts.host = [host containsString:@":"] ? [NSString stringWithFormat:@"[%@]", host] : host;
    parts.port = @(port);
    NSMutableArray *found = [NSMutableArray new];
    for (FinchRoute *r in parts.URL ? dictionary_routes(settings, parts.URL, YES) : @[ impossible(NSURLErrorBadURL) ]) {
        NSMutableDictionary *way = [NSMutableDictionary dictionary];
        way[@"kind"] = r.kind == FinchRouteDirect ? @"direct" : r.kind == FinchRouteConnect ? @"connect" : r.kind == FinchRouteSOCKS ? @"socks" : @"impossible";
        way[@"host"] = r.host;
        way[@"port"] = @(r.port);
        way[@"user"] = r.user;
        way[@"password"] = r.password;
        [found addObject:way];
    }
    return found;
}

/* MARK: - What is said to a proxy */

static BOOL
send_all(int fd, const void *bytes, size_t n)
{
    for (const char *p = bytes; n;) {
        ssize_t w = write(fd, p, n);
        if (w < 0 && errno == EINTR)
            continue;
        if (w <= 0)
            return NO;
        p += w, n -= (size_t)w;
    }
    return YES;
}

/* Exactly n bytes: what follows them is the server's. */
static BOOL
read_all(int fd, void *bytes, size_t n)
{
    for (char *p = bytes; n;) {
        ssize_t r = read(fd, p, n);
        if (r < 0 && errno == EINTR)
            continue;
        if (r == 0)
            errno = 0; /* (closed, rather than late) */
        if (r <= 0)
            return NO;
        p += r, n -= (size_t)r;
    }
    return YES;
}

enum { LARGEST_HEAD = 65536 };

/* The head of the proxy's answer, and none of what follows; nil: it isn't one. */
static NSHTTPURLResponse *
read_head(int fd, NSString *host, int port)
{
    NSMutableData *head = [NSMutableData data];
    char c;
    while ([head length] < LARGEST_HEAD && read_all(fd, &c, 1)) {
        [head appendBytes:&c length:1];
        NSUInteger n = [head length];
        const char *b = [head bytes];
        if (c != '\n' || n < 4 || !((b[n - 2] == '\r' && b[n - 3] == '\n') || b[n - 2] == '\n'))
            continue;
        NSString *all = [[[NSString alloc] initWithData:head encoding:NSISOLatin1StringEncoding] autorelease];
        NSArray *lines = [all componentsSeparatedByCharactersInSet:[NSCharacterSet newlineCharacterSet]];
        int major = 0, status = 0, read = 0;
        if (sscanf([lines[0] UTF8String], "HTTP/%d.%*d %3d%n", &major, &status, &read) != 2 || !read || major != 1 || status < 100)
            return nil;
        NSMutableDictionary *fields = [NSMutableDictionary dictionary];
        for (NSString *line in [lines subarrayWithRange:NSMakeRange(1, [lines count] - 1)]) {
            NSRange colon = [line rangeOfString:@":"];
            if (colon.location == NSNotFound)
                continue;
            NSString *name = [line substringToIndex:colon.location];
            NSString *value = [[line substringFromIndex:colon.location + 1] stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]];
            fields[name] = fields[name] ? [NSString stringWithFormat:@"%@, %@", fields[name], value] : value;
        }
        if (status < 200) { /* (the real one follows it) */
            [head setLength:0];
            continue;
        }
        NSURLComponents *parts = [[NSURLComponents new] autorelease];
        parts.scheme = @"http";
        parts.host = host;
        parts.port = @(port);
        return [[[NSHTTPURLResponse alloc] initWithURL:parts.URL ?: [NSURL URLWithString:@"http:"] statusCode:status
                                           HTTPVersion:[lines[0] hasPrefix:@"HTTP/1.0"] ? @"HTTP/1.0" : @"HTTP/1.1" headerFields:fields] autorelease];
    }
    return nil;
}

/* Whether the connection can take another request after this refusal, whose body is read away. */
static BOOL
skip_body(int fd, NSHTTPURLResponse *response)
{
    NSString *length = [response valueForHTTPHeaderField:@"Content-Length"];
    NSString *connection = [[NSString stringWithFormat:@"%@,%@", [response valueForHTTPHeaderField:@"Connection"],
                                                       [response valueForHTTPHeaderField:@"Proxy-Connection"]] lowercaseString];
    long long n = [length longLongValue];
    if (!length || n < 0 || n > LARGEST_HEAD || [response valueForHTTPHeaderField:@"Transfer-Encoding"] || [connection containsString:@"close"])
        return NO;
    char buf[1024];
    for (; n; n -= MIN(n, (long long)sizeof buf))
        if (!read_all(fd, buf, (size_t)MIN(n, (long long)sizeof buf)))
            return NO;
    return YES;
}

static NSInteger
said_nothing(FinchRoute *r, NSInteger otherwise)
{
    return errno == EAGAIN || errno == EWOULDBLOCK ? NSURLErrorTimedOut : r.configured ? NSURLErrorBadURL : otherwise;
}

/* 0, or an NSURLError or CFNetwork's code; *again: on a new connection, with what is in *authorization. */
static NSInteger
say_connect(int fd, FinchRoute *r, NSString *host, int port, NSString **authorization, BOOL *asked, BOOL *again, FinchProxyAnswer answer)
{
    NSString *target = [NSString stringWithFormat:[host containsString:@":"] ? @"[%@]:%d" : @"%@:%d", host, port];
    /* (macOS leaves out https's port here alone) */
    NSString *named = port == 443 ? [target substringToIndex:[target length] - 4] : target;
    for (const char *p = [target UTF8String]; *p; p++) /* (a name mustn't be able to add lines) */
        if (*p <= ' ' || *p == 127)
            return NSURLErrorBadURL;
    for (;;) {
        NSString *own = *authorization ? [NSString stringWithFormat:@"Proxy-Authorization: %@\r\n", *authorization] : @"";
        NSData *head = [[NSString stringWithFormat:@"CONNECT %@ HTTP/1.1\r\nHost: %@\r\n%@Proxy-Connection: keep-alive\r\nConnection: keep-alive\r\n\r\n",
                                                   target, named, own] dataUsingEncoding:NSUTF8StringEncoding];
        if (!send_all(fd, [head bytes], [head length]))
            return said_nothing(r, kCFErrorHTTPSProxyConnectionFailure);
        NSHTTPURLResponse *response = read_head(fd, r.host, r.port);
        if (!response)
            return said_nothing(r, kCFErrorHTTPSProxyConnectionFailure);
        NSInteger status = [response statusCode];
        if (status >= 200 && status < 300)
            return 0;
        NSInteger refused = r.configured ? NSURLErrorNetworkConnectionLost : kCFErrorHTTPSProxyConnectionFailure;
        if (status != 407)
            return refused;
        NSString *next = nil;
        if (r.configured) {
            /* (the configuration's password, once, and only to a proxy that asks for one as it is) */
            BOOL basic = NO;
            for (NSString *offer in [[response valueForHTTPHeaderField:@"Proxy-Authenticate"] componentsSeparatedByString:@","])
                basic |= [[[offer stringByTrimmingCharactersInSet:[NSCharacterSet whitespaceCharacterSet]] lowercaseString] hasPrefix:@"basic"];
            if (!basic || !r.user || *asked)
                return NSURLErrorUserAuthenticationRequired;
            NSString *pair = [NSString stringWithFormat:@"%@:%@", r.user, r.password ?: @""];
            next = [@"Basic " stringByAppendingString:[[pair dataUsingEncoding:NSUTF8StringEncoding] base64EncodedStringWithOptions:0]];
        } else {
            NSInteger ended = 0;
            next = answer ? answer(response, &ended) : nil;
            if (ended)
                return ended;
        }
        if (!next)
            return refused;
        *asked = YES;
        *authorization = next;
        if (!skip_body(fd, response)) {
            *again = YES;
            return 0;
        }
    }
}

static NSInteger
say_socks(int fd, FinchRoute *r, NSString *host, int port)
{
    NSInteger refused = NSURLErrorBadURL; /* (macOS's, for a dictionary's as well) */
    NSData *name = [r.user dataUsingEncoding:NSUTF8StringEncoding], *password = [r.password ?: @"" dataUsingEncoding:NSUTF8StringEncoding];
    BOOL has = r.user != nil;
    uint8_t reply[2];
    if (!send_all(fd, has ? "\5\2\0\2" : "\5\1\0", has ? 4 : 3) || !read_all(fd, reply, 2))
        return said_nothing(r, refused);
    if (reply[0] != 5 || (reply[1] != 0 && !(reply[1] == 2 && has)))
        return refused;
    NSMutableData *out = [NSMutableData data];
    if (reply[1] == 2) {
        if (![name length] || [name length] > 255 || [password length] > 255)
            return refused;
        [out appendBytes:(uint8_t[]){1, (uint8_t)[name length]} length:2];
        [out appendData:name];
        [out appendBytes:(uint8_t[]){(uint8_t)[password length]} length:1];
        [out appendData:password];
        if (!send_all(fd, [out bytes], [out length]) || !read_all(fd, reply, 2))
            return said_nothing(r, refused);
        if (reply[1] != 0)
            return NSURLErrorUserAuthenticationRequired;
        [out setLength:0];
    }
    [out appendBytes:"\5\1\0" length:3];
    struct in_addr v4;
    struct in6_addr v6;
    if (inet_pton(AF_INET, [host UTF8String], &v4) == 1) {
        [out appendBytes:"\1" length:1];
        [out appendBytes:&v4 length:4];
    } else if (inet_pton(AF_INET6, [host UTF8String], &v6) == 1) {
        [out appendBytes:"\4" length:1];
        [out appendBytes:&v6 length:16];
    } else {
        /* (the proxy looks the name up; nothing here does) */
        NSData *bytes = [host dataUsingEncoding:NSUTF8StringEncoding];
        if (![bytes length] || [bytes length] > 255)
            return refused;
        [out appendBytes:(uint8_t[]){3, (uint8_t)[bytes length]} length:2];
        [out appendData:bytes];
    }
    [out appendBytes:(uint8_t[]){(uint8_t)(port >> 8), (uint8_t)port} length:2];
    uint8_t head[4], rest[257];
    if (!send_all(fd, [out bytes], [out length]) || !read_all(fd, head, 4))
        return said_nothing(r, refused);
    if (head[0] != 5 || head[1] != 0)
        return refused;
    /* the address the proxy uses, which nobody needs */
    size_t length = head[3] == 1 ? 4 + 2 : head[3] == 4 ? 16 + 2 : 0;
    if (head[3] == 3 && read_all(fd, rest, 1))
        length = rest[0] + 2u;
    if (!length || !read_all(fd, rest, length))
        return said_nothing(r, refused);
    return 0;
}

FinchTunnel
oblivious_open(FinchRoute *r, NSString *scheme, NSTimeInterval timeout)
{
    FinchTunnel t = {.fd = -1};
    NSString *peer = nil;
    int peerPort = 0;
    NSInteger error = NSURLErrorCannotConnectToHost;
    if ([r.proxy respondsToSelector:@selector(finchObliviousForScheme:timeout:peer:peerPort:urlError:)])
        t.fd = [r.proxy finchObliviousForScheme:scheme timeout:timeout peer:&peer peerPort:&peerPort urlError:&error];
    t.error = t.fd < 0 ? error ?: NSURLErrorCannotConnectToHost : 0;
    strlcpy(t.peer, [peer UTF8String] ?: "", sizeof t.peer);
    t.peerPort = (uint16_t)peerPort;
    return t;
}

NSInteger
oblivious_failure(FinchRoute *r, int fd)
{
    return [[r.proxy class] respondsToSelector:@selector(finchObliviousFailureOf:)] ? [[r.proxy class] finchObliviousFailureOf:fd] : 0;
}

FinchTunnel
proxy_tunnel(FinchRoute *r, NSString *host, int port, NSTimeInterval timeout, NSString *authorization, int (^dial)(FinchRoute *), FinchProxyAnswer answer)
{
    FinchTunnel t = {.fd = -1};
    if (r.kind == FinchRouteImpossible) {
        t.error = r.failure;
        return t;
    }
    if (r.kind == FinchRouteOblivious) { /* (nothing but a request goes that way) */
        t.error = NSURLErrorCannotConnectToHost;
        return t;
    }
    if (r.kind == FinchRouteTunnel) {
        NSString *peer = nil;
        int peerPort = 0;
        NSInteger error = NSURLErrorCannotConnectToHost;
        if ([r.proxy respondsToSelector:@selector(finchTunnelToHost:port:timeout:peer:peerPort:urlError:)])
            t.fd = [r.proxy finchTunnelToHost:host port:port timeout:timeout peer:&peer peerPort:&peerPort urlError:&error];
        t.error = t.fd < 0 ? error ?: NSURLErrorCannotConnectToHost : 0;
        strlcpy(t.peer, [peer UTF8String] ?: "", sizeof t.peer);
        t.peerPort = (uint16_t)peerPort;
        return t;
    }
    BOOL asked = NO, again;
    int times = 0;
    do {
        again = NO;
        t.fd = dial(r);
        if (t.fd < 0) {
            t.error = r.configured ? NSURLErrorCannotConnectToHost : kCFErrorHTTPProxyConnectionFailure;
            return t;
        }
        if (r.kind == FinchRouteForward)
            return t;
        t.error = r.kind == FinchRouteSOCKS ? say_socks(t.fd, r, host, port)
                                            : say_connect(t.fd, r, host, port, &authorization, &asked, &again, answer);
        if (t.error || again) {
            close(t.fd);
            t.fd = -1;
        }
    } while (again && ++times < 8);
    if (again)
        t.error = kCFErrorHTTPSProxyConnectionFailure;
    return t;
}
