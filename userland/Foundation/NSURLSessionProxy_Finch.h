/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Proxies for URL loads (NSURLSessionProxy.m): which a load goes through, and what is said to them
   before the connection is the load's. */
#import "NSURLSession_Finch.h"

/* A way to a server, in the order they're tried. */
typedef NS_ENUM(NSInteger, FinchRouteKind) {
    FinchRouteDirect,
    FinchRouteForward,  /* the request itself goes to the HTTP proxy */
    FinchRouteConnect,  /* HTTP CONNECT */
    FinchRouteSOCKS,    /* SOCKS 5 */
    FinchRouteTunnel,   /* Network.framework opens it: a proxy behind TLS, a relay */
    FinchRouteOblivious, /* Oblivious HTTP, for single requests: they go to Network.framework (oblivious_open) */
    FinchRouteImpossible,
};

__attribute__((visibility("hidden"))) @interface FinchRoute : NSObject
@property FinchRouteKind kind;
@property (copy) NSString *host, *user, *password;
@property int port;
@property BOOL configured;       /* by proxyConfigurations, not a dictionary: failures are Network's */
@property (retain) id proxy;     /* FinchRouteTunnel's, FinchRouteOblivious's */
@property NSInteger failure;     /* FinchRouteImpossible's */
@end

/* The routes to a URL's server; never empty. `raw`: for a connection that isn't HTTP's. */
__attribute__((visibility("hidden"))) NSArray<FinchRoute *> *proxy_routes(NSURLSessionConfiguration *configuration, NSURL *url, BOOL raw);

/* What a proxy that wants a password gets: the header to send, nil for none; *error is set when the
   load is to end. */
typedef NSString * (^FinchProxyAnswer)(NSHTTPURLResponse *response, NSInteger *error);

typedef struct {
    int fd;
    NSInteger error; /* 0 when fd is open to the server */
    char peer[64];   /* where a tunnel of Network's really goes; else empty */
    uint16_t peerPort;
} FinchTunnel;

/* A socket for one HTTP/1.1 request to the server of a URL, without TLS whatever its scheme: the other end
   is in this process, and seals it for the gateway. */
__attribute__((visibility("hidden"))) FinchTunnel oblivious_open(FinchRoute *route, NSString *scheme, NSTimeInterval timeout);
/* Why that socket ended with no answer, if it's known (else 0). */
__attribute__((visibility("hidden"))) NSInteger oblivious_failure(FinchRoute *route, int fd);

/* A connection through one proxy to host:port. dial opens a socket to the proxy (again, when that wants
   it anew). authorization: a header the app has for it already. */
__attribute__((visibility("hidden"))) FinchTunnel proxy_tunnel(FinchRoute *route, NSString *host, int port, NSTimeInterval timeout,
    NSString *authorization, int (^dial)(FinchRoute *route), FinchProxyAnswer answer);
