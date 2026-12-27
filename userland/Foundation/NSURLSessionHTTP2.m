/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * HTTP/2 connections for URL loads (NSURLSessionHTTP2_Finch.h). Framing, HPACK and the streams'
 * state are nghttp2's; here are the socket's thread, the streams' buffers and the session's pool.
 * HTTP/3's connections (NSURLSessionHTTP3.m) use the same streams and pool.
 *
 * One lock per connection guards everything in it: the nghttp2 session, the TLS session and the
 * streams. Its thread holds the lock except while waiting for it, so the socket never blocks.
 * A stream's body is buffered up to its flow control window, which opens again as the loading
 * thread reads. Lock order: the pool's, then a connection's.
 */
#import <Foundation/Foundation.h>
#include <openssl/err.h>
#include <nghttp2/nghttp2.h>
#include <fcntl.h>
#include "FinchSocketWait.h"
#include <pthread.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#import "NSURLSessionStreams_Finch.h"

typedef struct Origin {
    struct Origin *next;
    NSString *name;
    HTTP2Connection *connection; /* (retained) */
    BOOL connecting, http1;
    int http3Port;        /* by the origin's Alt-Svc header (0: it hasn't said) */
    CFAbsoluteTime until; /* it's good until then */
    CFAbsoluteTime avoid; /* HTTP/3 didn't work where TCP did: don't try until then */
} Origin;

struct HTTP2Pool {
    pthread_mutex_t lock;
    pthread_cond_t changed;
    Origin *origins;
    BOOL closed;
};

#pragma mark - Streams (with the connection's lock)

void
stream_clear_fields(HTTP2Stream *s)
{
    for (size_t i = 0; i < s->fieldCount; i++)
        free(s->fields[i]);
    s->fieldCount = 0;
    s->status = 0;
}

void
stream_progress(HTTP2Stream *s)
{
    s->progress++;
    pthread_cond_broadcast(&s->changed);
}

void
connection_wake(HTTP2Connection *c)
{
    if (!c->dead)
        (void)write(c->wake[1], "", 1);
}

BOOL
stream_add_field(HTTP2Stream *s, const uint8_t *name, size_t nameLength, const uint8_t *value, size_t valueLength)
{
    if (s->fieldCount + 2 > s->fieldRoom) {
        size_t room = s->fieldRoom ? s->fieldRoom * 2 : 32;
        char **fields = realloc(s->fields, room * sizeof *fields);
        if (!fields)
            return NO;
        s->fields = fields;
        s->fieldRoom = room;
    }
    char *n = strndup((const char *)name, nameLength), *v = strndup((const char *)value, valueLength);
    if (!n || !v) {
        free(n);
        free(v);
        return NO;
    }
    s->fields[s->fieldCount++] = n;
    s->fields[s->fieldCount++] = v;
    return YES;
}

BOOL
stream_add_data(HTTP2Stream *s, const uint8_t *data, size_t length)
{
    if (s->start && s->end + length > s->room) {
        memmove(s->data, s->data + s->start, s->end - s->start);
        s->end -= s->start;
        s->start = 0;
    }
    if (s->end + length > s->room) {
        size_t room = MAX(s->end + length, s->room ? s->room * 2 : 65536);
        uint8_t *bigger = realloc(s->data, room);
        if (!bigger)
            return NO;
        s->data = bigger;
        s->room = room;
    }
    memcpy(s->data + s->end, data, length);
    s->end += length;
    stream_progress(s);
    return YES;
}

void
stream_close(HTTP2Stream *s, uint32_t code)
{
    if (!s->closed) {
        s->closed = YES;
        s->code = code;
    }
    stream_progress(s);
}

BOOL
connection_pipe(HTTP2Connection *c)
{
    if (pipe(c->wake) != 0)
        return NO;
    for (int i = 0; i < 2; i++) {
        fcntl(c->wake[i], F_SETFL, O_NONBLOCK);
        fcntl(c->wake[i], F_SETFD, FD_CLOEXEC);
    }
    return YES;
}

/* Start the connection's thread. */
BOOL
connection_start(HTTP2Connection *c, void *(*run)(void *))
{
    pthread_attr_t attributes;
    pthread_t thread;
    pthread_attr_init(&attributes);
    pthread_attr_setdetachstate(&attributes, PTHREAD_CREATE_DETACHED);
    pthread_attr_set_qos_class_np(&attributes, QOS_CLASS_USER_INITIATED, 0);
    int error = pthread_create(&thread, &attributes, run, c);
    pthread_attr_destroy(&attributes);
    return !error;
}

#pragma mark - nghttp2's callbacks (on the connection's thread, with its lock)

static int
on_begin_headers(nghttp2_session *session, const nghttp2_frame *frame, void *user)
{
    HTTP2Stream *s = nghttp2_session_get_stream_user_data(session, frame->hd.stream_id);
    if (s && !s->responded)
        stream_clear_fields(s); /* (after an interim response) */
    return 0;
}

static int
on_header(nghttp2_session *session, const nghttp2_frame *frame, const uint8_t *name, size_t nameLength, const uint8_t *value,
          size_t valueLength, uint8_t flags, void *user)
{
    HTTP2Stream *s = nghttp2_session_get_stream_user_data(session, frame->hd.stream_id);
    if (!s || s->responded) /* (trailers) */
        return 0;
    if (nameLength == 7 && !memcmp(name, ":status", 7)) {
        s->status = atoi((const char *)value);
        return 0;
    }
    return stream_add_field(s, name, nameLength, value, valueLength) ? 0 : NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
}

static int
on_frame(nghttp2_session *session, const nghttp2_frame *frame, void *user)
{
    HTTP2Connection *c = user;
    if (frame->hd.type == NGHTTP2_GOAWAY)
        c->closing = YES; /* (nghttp2 closes the streams the server won't handle, as refused) */
    if (frame->hd.type != NGHTTP2_HEADERS)
        return 0;
    HTTP2Stream *s = nghttp2_session_get_stream_user_data(session, frame->hd.stream_id);
    if (!s || s->responded)
        return 0;
    s->headersReceived += (int64_t)frame->hd.length + 9;
    if (s->status >= 200)
        s->responded = YES;
    stream_progress(s);
    return 0;
}

static int
on_frame_sent(nghttp2_session *session, const nghttp2_frame *frame, void *user)
{
    HTTP2Connection *c = user;
    if (frame->hd.type == NGHTTP2_RST_STREAM && frame->rst_stream.error_code == NGHTTP2_PROTOCOL_ERROR)
        c->closing = YES; /* the server can't be relied on: the next request gets a new connection, as on macOS */
    if (frame->hd.type == NGHTTP2_HEADERS) {
        HTTP2Stream *s = nghttp2_session_get_stream_user_data(session, frame->hd.stream_id);
        if (s)
            s->headersSent += (int64_t)frame->hd.length + 9;
    }
    return 0;
}

static int
on_data(nghttp2_session *session, uint8_t flags, int32_t id, const uint8_t *data, size_t length, void *user)
{
    HTTP2Stream *s = nghttp2_session_get_stream_user_data(session, id);
    if (!s) {
        nghttp2_session_consume_connection(session, length);
        return 0;
    }
    return stream_add_data(s, data, length) ? 0 : NGHTTP2_ERR_CALLBACK_FAILURE;
}

static int
on_stream_close(nghttp2_session *session, int32_t id, uint32_t code, void *user)
{
    HTTP2Stream *s = nghttp2_session_get_stream_user_data(session, id);
    if (!s)
        return 0;
    stream_close(s, code);
    return 0;
}

static nghttp2_ssize
read_upload(nghttp2_session *session, int32_t id, uint8_t *buf, size_t length, uint32_t *flags, nghttp2_data_source *source, void *user)
{
    HTTP2Stream *s = nghttp2_session_get_stream_user_data(session, id);
    if (!s)
        return NGHTTP2_ERR_TEMPORAL_CALLBACK_FAILURE;
    size_t n = MIN(length, [s->upload length] - s->uploaded);
    memcpy(buf, (const uint8_t *)[s->upload bytes] + s->uploaded, n);
    s->uploaded += n;
    if (s->uploaded == [s->upload length])
        *flags |= NGHTTP2_DATA_FLAG_EOF;
    stream_progress(s);
    return (nghttp2_ssize)n;
}

#pragma mark - The connection's thread

/* Send and receive what can be without waiting. NO: the connection is over. *blocked: the socket
   has to become writable first. */
static BOOL
connection_exchange(HTTP2Connection *c, BOOL *blocked)
{
    uint8_t buf[16384];
    for (BOOL more = YES; more;) {
        more = NO;
        *blocked = NO;
        while (!*blocked) {
            if (!c->outLength) {
                nghttp2_ssize n = nghttp2_session_mem_send2(c->session, &c->out);
                if (n < 0)
                    return NO;
                if (n == 0)
                    break;
                c->outLength = (size_t)n;
            }
            ERR_clear_error(); /* (another connection's, on this thread, isn't this one's) */
            int n = SSL_write(c->socket.ssl, c->out, (int)MIN(c->outLength, (size_t)INT_MAX));
            if (n > 0) {
                c->out += n;
                c->outLength -= (size_t)n;
            } else {
                int error = SSL_get_error(c->socket.ssl, n);
                if (error != SSL_ERROR_WANT_WRITE && error != SSL_ERROR_WANT_READ)
                    return NO;
                *blocked = error == SSL_ERROR_WANT_WRITE;
                break;
            }
        }
        for (int i = 0; i < 16; i++) {
            ERR_clear_error();
            int n = SSL_read(c->socket.ssl, buf, sizeof buf);
            if (n <= 0) {
                int error = SSL_get_error(c->socket.ssl, n);
                if (error != SSL_ERROR_WANT_READ && error != SSL_ERROR_WANT_WRITE)
                    return NO;
                more = i > 0 && !*blocked && nghttp2_session_want_write(c->session);
                break;
            }
            if (nghttp2_session_mem_recv2(c->session, buf, (size_t)n) < 0)
                return NO;
            more = YES; /* (unless a read finds nothing) */
        }
    }
    return c->outLength || nghttp2_session_want_read(c->session) || nghttp2_session_want_write(c->session);
}

static void *
connection_run(void *argument)
{
    HTTP2Connection *c = argument;
    pthread_setname_np("org.finch.urlsession.http2");
    BOOL blocked = NO, ended = NO;
    pthread_mutex_lock(&c->lock);
    while (connection_exchange(c, &blocked)) {
        if (c->retiring && !c->unused && !c->streams)
            c->closing = YES;
        if (c->closing && !c->streams) {
            if (ended)
                break;
            ended = YES; /* say so, once */
            nghttp2_session_terminate_session(c->session, NGHTTP2_NO_ERROR);
            continue;
        }
        struct pollfd wait[2] = {{.fd = c->socket.fd, .events = (short)(POLLIN | (blocked ? POLLOUT : 0))},
                                 {.fd = c->wake[0], .events = POLLIN}};
        BOOL idle = !c->streams;
        pthread_mutex_unlock(&c->lock);
        int ready = socket_wait(wait, 2, idle ? IDLE_MILLISECONDS : -1);
        if (ready > 0 && wait[1].revents) {
            char drain[64];
            while (read(c->wake[0], drain, sizeof drain) == (ssize_t)sizeof drain)
                ;
        }
        pthread_mutex_lock(&c->lock);
        if (ready == 0 && !c->streams)
            c->closing = YES;
    }
    c->closing = YES;
    c->dead = YES;
    for (HTTP2Stream *s = c->streams; s; s = s->next)
        stream_close(s, STREAM_CUT);
    nghttp2_session_del(c->session);
    c->session = NULL;
    conn_close(&c->socket);
    close(c->wake[0]);
    close(c->wake[1]);
    pthread_mutex_unlock(&c->lock);
    http2_connection_release(c);
    return NULL;
}

void
http2_connection_release(HTTP2Connection *c)
{
    pthread_mutex_lock(&c->lock);
    BOOL last = --c->references == 0;
    pthread_mutex_unlock(&c->lock);
    if (!last)
        return;
    if (c->http3)
        http3_free(c->http3);
    pthread_mutex_destroy(&c->lock);
    free(c);
}

void
http2_connection_inspect(HTTP2Connection *c, void (^block)(int, uint16_t, uint16_t))
{
    pthread_mutex_lock(&c->lock);
    if (!c->dead) {
        uint16_t version, suite = 0;
        const SSL_CIPHER *cipher = c->http3 ? NULL : SSL_get_current_cipher(c->socket.ssl);
        if (c->http3)
            http3_cipher(c, &version, &suite);
        else
            version = (uint16_t)SSL_version(c->socket.ssl);
        block(c->socket.fd, version, cipher ? SSL_CIPHER_get_protocol_id(cipher) : suite);
    }
    pthread_mutex_unlock(&c->lock);
}

/* Take over an open connection: two references, its thread's and the caller's. NULL (and the
   socket closed) if that fails. */
static HTTP2Connection *
connection_create(const Connection *socket)
{
    HTTP2Connection *c = calloc(1, sizeof *c);
    nghttp2_session_callbacks *callbacks = NULL;
    nghttp2_option *option = NULL;
    BOOL piped = NO;
    if (!c || !connection_pipe(c))
        goto failed;
    piped = YES;
    if (nghttp2_session_callbacks_new(&callbacks) || nghttp2_option_new(&option))
        goto failed;
    nghttp2_session_callbacks_set_on_begin_headers_callback(callbacks, on_begin_headers);
    nghttp2_session_callbacks_set_on_header_callback(callbacks, on_header);
    nghttp2_session_callbacks_set_on_frame_recv_callback(callbacks, on_frame);
    nghttp2_session_callbacks_set_on_frame_send_callback(callbacks, on_frame_sent);
    nghttp2_session_callbacks_set_on_data_chunk_recv_callback(callbacks, on_data);
    nghttp2_session_callbacks_set_on_stream_close_callback(callbacks, on_stream_close);
    nghttp2_option_set_no_auto_window_update(option, 1);
    if (nghttp2_session_client_new2(&c->session, callbacks, c, option))
        goto failed;
    nghttp2_settings_entry settings[] = {{NGHTTP2_SETTINGS_ENABLE_PUSH, 0},
                                         {NGHTTP2_SETTINGS_MAX_CONCURRENT_STREAMS, 100},
                                         {NGHTTP2_SETTINGS_INITIAL_WINDOW_SIZE, STREAM_WINDOW}};
    if (nghttp2_submit_settings(c->session, NGHTTP2_FLAG_NONE, settings, 3) ||
        nghttp2_session_set_local_window_size(c->session, NGHTTP2_FLAG_NONE, 0, CONNECTION_WINDOW))
        goto failed;
    pthread_mutex_init(&c->lock, NULL);
    c->socket = *socket;
    c->references = 2;
    c->unused = YES;
    fcntl(c->socket.fd, F_SETFL, fcntl(c->socket.fd, F_GETFL) | O_NONBLOCK);
    SSL_set_mode(c->socket.ssl, SSL_MODE_ENABLE_PARTIAL_WRITE | SSL_MODE_ACCEPT_MOVING_WRITE_BUFFER);
    if (!connection_start(c, connection_run))
        goto failed;
    nghttp2_session_callbacks_del(callbacks);
    nghttp2_option_del(option);
    return c;
failed:
    if (callbacks)
        nghttp2_session_callbacks_del(callbacks);
    if (option)
        nghttp2_option_del(option);
    if (c && c->session)
        nghttp2_session_del(c->session);
    if (piped) {
        close(c->wake[0]);
        close(c->wake[1]);
    }
    free(c);
    Connection closing = *socket;
    conn_close(&closing);
    return NULL;
}

#pragma mark - Requests (on the loading threads)

HTTP2Stream *
http2_request(HTTP2Connection *c, const HTTP2Field *fields, size_t count, NSData *body, NSTimeInterval timeout)
{
    HTTP2Stream *s = calloc(1, sizeof *s);
    nghttp2_nv *nv = calloc(count, sizeof *nv);
    BOOL sent = NO;
    if (!s || !nv) {
        free(s);
        free(nv);
        return NULL;
    }
    for (size_t i = 0; i < count; i++)
        nv[i] = (nghttp2_nv){(uint8_t *)fields[i].name, (uint8_t *)fields[i].value, strlen(fields[i].name), strlen(fields[i].value),
                             /* (credentials stay out of the compression table's reach) */
                             strcmp(fields[i].name, "authorization") ? NGHTTP2_NV_FLAG_NONE : NGHTTP2_NV_FLAG_NO_INDEX};
    s->connection = c;
    s->timeout = timeout;
    s->upload = [body retain];
    pthread_cond_init(&s->changed, NULL);
    nghttp2_data_provider2 provider = {.read_callback = read_upload};
    pthread_mutex_lock(&c->lock);
    if (!c->closing && c->http3)
        sent = http3_submit(s, fields, count);
    else if (!c->closing)
        sent = (s->id = nghttp2_submit_request2(c->session, NULL, nv, count, [body length] ? &provider : NULL, s)) > 0;
    if (sent) {
        s->next = c->streams;
        c->streams = s;
        c->references++;
        c->unused = NO;
        connection_wake(c);
    }
    pthread_mutex_unlock(&c->lock);
    free(nv);
    if (sent)
        return s;
    pthread_cond_destroy(&s->changed);
    [s->upload release];
    free(s);
    return NULL;
}

/* Wait (with the lock) for something to happen to the stream. NO: nothing did in its timeout. */
static BOOL
stream_wait(HTTP2Stream *s)
{
    struct timespec limit = {(time_t)s->timeout, (long)((s->timeout - (time_t)s->timeout) * 1e9)};
    uint64_t before = s->progress;
    while (s->progress == before) {
        if (pthread_cond_timedwait_relative_np(&s->changed, &s->connection->lock, &limit) == ETIMEDOUT && s->progress == before) {
            s->timedOut = YES;
            return NO;
        }
    }
    return YES;
}

static NSInteger
stream_error(HTTP2Stream *s)
{
    return s->cancelled                         ? NSURLErrorCancelled
           : s->timedOut                        ? NSURLErrorTimedOut
           : s->closed && (s->code || !s->responded) ? NSURLErrorNetworkConnectionLost
                                                : 0;
}

NSInteger
http2_response(HTTP2Stream *s, void (^header)(const char *, const char *), BOOL *retry)
{
    pthread_mutex_lock(&s->connection->lock);
    while (!s->responded && !s->closed && !s->cancelled && stream_wait(s))
        ;
    NSInteger error = s->responded && !s->cancelled ? 0 : stream_error(s);
    *retry = error == NSURLErrorNetworkConnectionLost && s->code == STREAM_REFUSED;
    pthread_mutex_unlock(&s->connection->lock);
    if (error)
        return error;
    /* (once the response is there, nothing changes the fields) */
    char status[16];
    snprintf(status, sizeof status, "%d", s->status);
    header(":status", status);
    for (size_t i = 0; i < s->fieldCount; i += 2)
        header(s->fields[i], s->fields[i + 1]);
    return 0;
}

ssize_t
http2_read(HTTP2Stream *s, void *buf, size_t n)
{
    HTTP2Connection *c = s->connection;
    pthread_mutex_lock(&c->lock);
    while (s->start == s->end && !s->closed && !s->cancelled && stream_wait(s))
        ;
    ssize_t got = -1;
    if (s->start < s->end && !s->cancelled) {
        got = (ssize_t)MIN(n, s->end - s->start);
        memcpy(buf, s->data + s->start, (size_t)got);
        s->start += (size_t)got;
        if (s->start == s->end)
            s->start = s->end = 0;
        if (!c->dead && c->http3) {
            http3_consumed(s, (size_t)got);
        } else if (!c->dead) {
            nghttp2_session_consume(c->session, (int32_t)s->id, (size_t)got);
            if (nghttp2_session_want_write(c->session))
                connection_wake(c);
        }
    } else if (!stream_error(s)) {
        got = 0;
    }
    pthread_mutex_unlock(&c->lock);
    return got;
}

NSInteger
http2_error(HTTP2Stream *s)
{
    pthread_mutex_lock(&s->connection->lock);
    NSInteger error = stream_error(s);
    pthread_mutex_unlock(&s->connection->lock);
    return error;
}

void
http2_counts(HTTP2Stream *s, int64_t *headersSent, int64_t *bodySent, int64_t *headersReceived)
{
    pthread_mutex_lock(&s->connection->lock);
    *headersSent = s->headersSent;
    *bodySent = (int64_t)s->uploaded;
    *headersReceived = s->headersReceived;
    pthread_mutex_unlock(&s->connection->lock);
}

void
http2_cancel(HTTP2Stream *s)
{
    pthread_mutex_lock(&s->connection->lock);
    s->cancelled = YES;
    stream_progress(s);
    pthread_mutex_unlock(&s->connection->lock);
}

void
http2_finish(HTTP2Stream *s)
{
    HTTP2Connection *c = s->connection;
    pthread_mutex_lock(&c->lock);
    for (HTTP2Stream **at = &c->streams; *at; at = &(*at)->next)
        if (*at == s) {
            *at = s->next;
            break;
        }
    if (!c->dead && c->http3) {
        http3_discard(s);
        connection_wake(c);
    } else if (!c->dead) {
        /* what nobody will read still counts against the connection's window */
        if (s->end > s->start)
            nghttp2_session_consume_connection(c->session, s->end - s->start);
        if (!s->closed) {
            nghttp2_session_set_stream_user_data(c->session, (int32_t)s->id, NULL);
            nghttp2_submit_rst_stream(c->session, NGHTTP2_FLAG_NONE, (int32_t)s->id, NGHTTP2_CANCEL);
        }
        connection_wake(c);
    }
    pthread_mutex_unlock(&c->lock);
    stream_clear_fields(s);
    free(s->fields);
    for (size_t i = 0; i < s->requestCount; i++)
        free(s->request[i]);
    free(s->request);
    free(s->data);
    [s->upload release];
    pthread_cond_destroy(&s->changed);
    free(s);
    http2_connection_release(c);
}

#pragma mark - The session's pool

HTTP2Pool *
http2_pool_create(void)
{
    HTTP2Pool *pool = calloc(1, sizeof *pool);
    pthread_mutex_init(&pool->lock, NULL);
    pthread_cond_init(&pool->changed, NULL);
    return pool;
}

/* (with the pool's lock) */
static void
origin_drop(Origin *o)
{
    HTTP2Connection *c = o->connection;
    if (!c)
        return;
    o->connection = NULL;
    pthread_mutex_lock(&c->lock);
    c->closing = YES;
    connection_wake(c);
    pthread_mutex_unlock(&c->lock);
    http2_connection_release(c);
}

void
http2_pool_close(HTTP2Pool *pool)
{
    pthread_mutex_lock(&pool->lock);
    pool->closed = YES;
    for (Origin *o = pool->origins; o; o = o->next) {
        HTTP2Connection *c = o->connection;
        if (!c)
            continue;
        pthread_mutex_lock(&c->lock);
        c->retiring = YES;
        connection_wake(c);
        pthread_mutex_unlock(&c->lock);
    }
    pthread_mutex_unlock(&pool->lock);
}

void
http2_pool_free(HTTP2Pool *pool)
{
    for (Origin *o = pool->origins, *next; o; o = next) {
        next = o->next;
        origin_drop(o);
        [o->name release];
        free(o);
    }
    pthread_cond_destroy(&pool->changed);
    pthread_mutex_destroy(&pool->lock);
    free(pool);
}

static Origin *
pool_origin(HTTP2Pool *pool, NSString *name)
{
    for (Origin *o = pool->origins; o; o = o->next)
        if ([o->name isEqualToString:name])
            return o;
    Origin *o = calloc(1, sizeof *o);
    o->name = [name copy];
    o->next = pool->origins;
    pool->origins = o;
    return o;
}

HTTP2Connection *
http2_pool_find(HTTP2Pool *pool, NSString *name)
{
    HTTP2Connection *found = NULL;
    pthread_mutex_lock(&pool->lock);
    Origin *o = pool_origin(pool, name);
    for (;;) {
        HTTP2Connection *c = o->connection;
        if (c) {
            pthread_mutex_lock(&c->lock);
            if (!c->closing) {
                c->references++;
                found = c;
            }
            pthread_mutex_unlock(&c->lock);
            if (found)
                break;
            origin_drop(o);
        }
        if (!o->connecting || o->http1) {
            o->connecting = YES;
            break;
        }
        pthread_cond_wait(&pool->changed, &pool->lock);
    }
    pthread_mutex_unlock(&pool->lock);
    return found;
}

/* (with the pool's lock) The connection attempt is over, with c or nothing. */
static void
pool_settle(HTTP2Pool *pool, Origin *o, HTTP2Connection *c, BOOL http1)
{
    o->connecting = NO;
    o->http1 = http1;
    if (c) {
        origin_drop(o);
        pthread_mutex_lock(&c->lock);
        c->references++;
        c->retiring = pool->closed;
        pthread_mutex_unlock(&c->lock);
        o->connection = c;
    }
    pthread_cond_broadcast(&pool->changed);
}

HTTP2Connection *
http2_pool_connected(HTTP2Pool *pool, NSString *name, Connection *socket, BOOL http1)
{
    HTTP2Connection *c = socket ? connection_create(socket) : NULL;
    pthread_mutex_lock(&pool->lock);
    pool_settle(pool, pool_origin(pool, name), c, http1);
    pthread_mutex_unlock(&pool->lock);
    return c;
}

void
http2_pool_adopt(HTTP2Pool *pool, NSString *name, HTTP2Connection *c)
{
    pthread_mutex_lock(&pool->lock);
    pool_settle(pool, pool_origin(pool, name), c, NO);
    pthread_mutex_unlock(&pool->lock);
}

/* RFC 7838, 3: clear, or alternatives, the best first, each protocol="host:port" with parameters. As
   macOS does, take only the first, and only on the same host. */
int
http2_pool_alternative(HTTP2Pool *pool, NSString *name, NSString *host, NSString *header, double *seconds)
{
    NSCharacterSet *space = [NSCharacterSet whitespaceCharacterSet];
    NSScanner *scan = [NSScanner scannerWithString:header];
    [scan setCharactersToBeSkipped:space];
    NSString *protocol = nil, *authority = nil;
    int port = 0;
    double age = 86400;
    if ([scan scanUpToString:@"=" intoString:&protocol] && [scan scanString:@"=" intoString:NULL] && [scan scanString:@"\"" intoString:NULL] &&
        [scan scanUpToString:@"\"" intoString:&authority] && [scan scanString:@"\"" intoString:NULL] &&
        [[protocol stringByTrimmingCharactersInSet:space] isEqualToString:@"h3"]) {
        NSRange colon = [authority rangeOfString:@":" options:NSBackwardsSearch];
        NSString *there = colon.location == NSNotFound ? nil : [authority substringToIndex:colon.location];
        int number = there ? [[authority substringFromIndex:NSMaxRange(colon)] intValue] : 0;
        if (there && (![there length] || [there caseInsensitiveCompare:host] == NSOrderedSame) && number > 0 && number < 65536)
            port = number;
        while ([scan scanString:@";" intoString:NULL]) {
            NSString *parameter = nil;
            [scan scanUpToCharactersFromSet:[NSCharacterSet characterSetWithCharactersInString:@";,"] intoString:&parameter];
            if ([parameter hasPrefix:@"ma="])
                age = [[[parameter substringFromIndex:3] stringByTrimmingCharactersInSet:
                           [NSCharacterSet characterSetWithCharactersInString:@"\""]] doubleValue];
        }
    }
    pthread_mutex_lock(&pool->lock);
    Origin *o = pool_origin(pool, name);
    o->http3Port = port;
    o->until = CFAbsoluteTimeGetCurrent() + age;
    pthread_mutex_unlock(&pool->lock);
    *seconds = age;
    return port;
}

int
http2_pool_http3_port(HTTP2Pool *pool, NSString *name, int assumed)
{
    pthread_mutex_lock(&pool->lock);
    Origin *o = pool_origin(pool, name);
    CFAbsoluteTime time = CFAbsoluteTimeGetCurrent();
    int port = time < o->avoid ? 0 : o->http3Port && time < o->until ? o->http3Port : assumed;
    pthread_mutex_unlock(&pool->lock);
    return port;
}

void
http2_pool_avoid_http3(HTTP2Pool *pool, NSString *name)
{
    pthread_mutex_lock(&pool->lock);
    pool_origin(pool, name)->avoid = CFAbsoluteTimeGetCurrent() + 300;
    pthread_mutex_unlock(&pool->lock);
}

BOOL
http2_connection_http3(HTTP2Connection *c)
{
    return c->http3 != NULL;
}
