/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* HTTP/3 for URL loads (NSURLSessionHTTP3.m): connections that a session's pool and its tasks use
   as they use HTTP/2's. */
#pragma once
#include <Security/Security.h>
#import "NSURLSessionHTTP2_Finch.h"

#pragma GCC visibility push(hidden)

typedef enum {
    HTTP3_CONNECTING,
    HTTP3_JUDGE,  /* the server has shown its certificate: http3_trust, then http3_answer */
    HTTP3_READY,
    HTTP3_FAILED, /* nothing there speaks it, or the connection has ended */
} HTTP3Progress;

/* Begin to connect, on a thread of the connection's own, to each of the host's addresses in turn;
   NULL: the host has none. Retained for the caller. */
HTTP2Connection *http3_open(NSString *host, int port);
/* Wait until it isn't connecting, or for some seconds, or until cancelled says so. */
HTTP3Progress http3_wait(HTTP2Connection *connection, NSTimeInterval seconds, BOOL (^cancelled)(void));
SecTrustRef http3_trust(HTTP2Connection *connection);
void http3_answer(HTTP2Connection *connection, BOOL accepted);
/* Give up on a connection the pool never had, and release it. */
void http3_abandon(HTTP2Connection *connection);

#pragma GCC visibility pop
