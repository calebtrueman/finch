/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* HTTP/2 and 3 for URL loads (NSURLSessionHTTP2.m): a session's connections, one per origin, shared by
   its tasks. The loading threads block; each connection has a thread of its own for its socket. */
#pragma once
#import "NSURLSession_Finch.h"

typedef struct HTTP2Pool HTTP2Pool;
typedef struct HTTP2Connection HTTP2Connection;
typedef struct HTTP2Stream HTTP2Stream;

typedef struct {
    const char *name, *value; /* names in lower case, pseudo-headers first */
} HTTP2Field;

#pragma GCC visibility push(hidden)

HTTP2Pool *http2_pool_create(void);
/* The session takes no new tasks: each connection closes once it has no streams. */
void http2_pool_close(HTTP2Pool *pool);
void http2_pool_free(HTTP2Pool *pool);

/* A connection to the origin with room for a request, retained. While another thread is connecting
   there, wait for what it gets. NULL: the caller has to connect, and then, whatever comes of it,
   call http2_pool_connected. */
HTTP2Connection *http2_pool_find(HTTP2Pool *pool, NSString *origin);
/* c speaks HTTP/2: the pool takes it over, and the result is retained for the caller. c NULL: the
   attempt failed, or the server speaks HTTP/1.1. */
HTTP2Connection *http2_pool_connected(HTTP2Pool *pool, NSString *origin, Connection *c, BOOL http1);

/* The same for a new HTTP/3 connection (NSURLSessionHTTP3_Finch.h), which the pool retains. */
void http2_pool_adopt(HTTP2Pool *pool, NSString *origin, HTTP2Connection *connection);
/* The origin's Alt-Svc header; the port where that says it has HTTP/3, else assumed; and that it
   doesn't work there, so the port is 0 for five minutes. (The first returns the port and for how
   many seconds it stands.) */
int http2_pool_alternative(HTTP2Pool *pool, NSString *origin, NSString *host, NSString *header, double *seconds);
int http2_pool_http3_port(HTTP2Pool *pool, NSString *origin, int assumed);
void http2_pool_avoid_http3(HTTP2Pool *pool, NSString *origin);

void http2_connection_release(HTTP2Connection *connection);
BOOL http2_connection_http3(HTTP2Connection *connection);
/* Its socket, and TLS version and cipher suite, for metrics; the block isn't called when it's closed. */
void http2_connection_inspect(HTTP2Connection *connection, void (^block)(int socket, uint16_t version, uint16_t cipher));

/* Send a request; NULL if the connection can't take it (closed meanwhile). body is retained. */
HTTP2Stream *http2_request(HTTP2Connection *connection, const HTTP2Field *fields, size_t count, NSData *body, NSTimeInterval timeout);
/* Wait for the final response's headers. 0, or an NSURLError code; retry: the server never handled
   the request (NO unless known). */
NSInteger http2_response(HTTP2Stream *stream, void (^header)(const char *name, const char *value), BOOL *retry);
/* The next bytes of the body; 0 at its end, -1 when it was cut short (http2_error says why). */
ssize_t http2_read(HTTP2Stream *stream, void *buf, size_t n);
NSInteger http2_error(HTTP2Stream *stream);
/* Header bytes sent and received, as they were on the wire, and body bytes sent. */
void http2_counts(HTTP2Stream *stream, int64_t *headersSent, int64_t *bodySent, int64_t *headersReceived);
/* From any thread: a blocked http2_response or http2_read fails with NSURLErrorCancelled. */
void http2_cancel(HTTP2Stream *stream);
/* Done with the stream (reset, if it hasn't ended). */
void http2_finish(HTTP2Stream *stream);

#pragma GCC visibility pop
