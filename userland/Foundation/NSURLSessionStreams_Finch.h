/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What HTTP/2 (NSURLSessionHTTP2.m) and HTTP/3 (NSURLSessionHTTP3.m) share: connections with many
   streams, which the loading threads wait on. A connection's lock guards everything in it. */
#pragma once
#include <pthread.h>
#import "NSURLSessionHTTP2_Finch.h"

/* Why a stream closed, by HTTP/2's error codes, which HTTP/3's are turned into. */
enum { STREAM_REFUSED = 0x7, STREAM_CUT = 0xa };

enum { STREAM_WINDOW = 2 << 20, CONNECTION_WINDOW = 16 << 20, IDLE_MILLISECONDS = 60000 };

struct HTTP2Stream {
    HTTP2Connection *connection;
    HTTP2Stream *next;
    pthread_cond_t changed;
    int64_t id;
    NSTimeInterval timeout;
    uint64_t progress; /* counts what arrives and what is sent, for the timeout */
    NSData *upload;
    size_t uploaded;
    char **fields; /* the response's headers: name, value, name, ... */
    size_t fieldCount, fieldRoom;
    int status;
    BOOL responded, closed, cancelled, timedOut;
    uint32_t code; /* when closed */
    uint8_t *data; /* the body: what has arrived and not been read is [start, end) */
    size_t start, end, room;
    int64_t headersSent, headersReceived;
    /* HTTP/3's: */
    char **request; /* the request's fields until it's sent (id -1): it waits for the server to allow a stream */
    size_t requestCount;
    size_t credit; /* read, and not yet said to the server */
    uint64_t written, received, bodyReceived;
    size_t fieldBytes;
    int64_t expected; /* the body, by Content-Length (-1: it doesn't say) */
    BOOL full; /* enough of the upload waits to be sent */
};

typedef struct HTTP3State HTTP3State;

struct HTTP2Connection {
    pthread_mutex_t lock;
    int references;
    Connection socket;
    struct nghttp2_session *session;
    HTTP3State *http3; /* (instead of session) */
    int wake[2];
    HTTP2Stream *streams;
    BOOL closing;  /* no new requests */
    BOOL retiring; /* closes once it has no streams (its session is invalidated) */
    BOOL unused;   /* (it hasn't had its first request yet) */
    BOOL dead;     /* the socket and session are gone */
    const uint8_t *out;
    size_t outLength;
};

#pragma GCC visibility push(hidden)

/* (all with the connection's lock) */
void stream_clear_fields(HTTP2Stream *s);
BOOL stream_add_field(HTTP2Stream *s, const uint8_t *name, size_t nameLength, const uint8_t *value, size_t valueLength);
BOOL stream_add_data(HTTP2Stream *s, const uint8_t *data, size_t length);
void stream_progress(HTTP2Stream *s);
void stream_close(HTTP2Stream *s, uint32_t code);
void connection_wake(HTTP2Connection *c);
BOOL connection_pipe(HTTP2Connection *c);
BOOL connection_start(HTTP2Connection *c, void *(*run)(void *));

/* HTTP/3's part of http2_request, http2_read and http2_finish */
BOOL http3_submit(HTTP2Stream *s, const HTTP2Field *fields, size_t count);
void http3_consumed(HTTP2Stream *s, size_t n);
void http3_discard(HTTP2Stream *s);
void http3_cipher(HTTP2Connection *c, uint16_t *version, uint16_t *cipher);
void http3_free(HTTP3State *h);

#pragma GCC visibility pop
