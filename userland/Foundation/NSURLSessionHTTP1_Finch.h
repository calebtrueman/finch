/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* A session's HTTP/1.1 connections: used again, and no more to a host than its configuration
   allows (NSURLSessionHTTP1.m). An origin is the scheme, host and port. */
#import "NSURLSession_Finch.h"

typedef struct HTTP1Pool HTTP1Pool;

__attribute__((visibility("hidden"))) HTTP1Pool *http1_pool_create(NSInteger perHost);
/* The session takes no new tasks: idle connections close now, others after their use. */
__attribute__((visibility("hidden"))) void http1_pool_close(HTTP1Pool *pool);
__attribute__((visibility("hidden"))) void http1_pool_free(HTTP1Pool *pool);

typedef enum { HTTP1_CANCELLED, HTTP1_CONNECT, HTTP1_REUSE } HTTP1Turn;
/* Wait for a turn at an origin, in order: *c is an idle connection to use again, or is to be
   opened. Every turn but a cancelled one ends with http1_pool_end. */
/* `preconnect`: only to have a connection, which others wait for instead of opening their own. It says when it has
   ended, whichever way, after http1_pool_end. */
__attribute__((visibility("hidden"))) void http1_pool_preconnected(HTTP1Pool *pool, NSString *origin);
__attribute__((visibility("hidden"))) HTTP1Turn http1_pool_begin(HTTP1Pool *pool, NSString *origin, Connection *c, BOOL preconnect,
                                                                 BOOL (^cancelled)(void));
/* A turn's end. idle: how many seconds the connection may be kept for another; 0 when it's closed. */
__attribute__((visibility("hidden"))) void http1_pool_end(HTTP1Pool *pool, NSString *origin, Connection *c, NSTimeInterval idle);
