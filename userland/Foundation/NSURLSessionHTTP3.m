/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * HTTP/3 connections for URL loads (NSURLSessionHTTP3_Finch.h). QUIC is Security's
 * (SecQUIC_Finch.h), framing and QPACK are nghttp3's; here are the socket's thread and what joins
 * the two. The streams and the pool are NSURLSessionHTTP2.m's.
 *
 * As with HTTP/2, one lock per connection guards everything in it, and its thread holds the lock
 * except while waiting for it.
 */
#define __APPLE_USE_RFC_3542 1 /* IPV6_DONTFRAG */
#import <Foundation/Foundation.h>
#include <errno.h>
#include <fcntl.h>
#include <netdb.h>
#include <netinet/in.h>
#include <nghttp3/nghttp3.h>
#include "FinchSocketWait.h"
#include <stdlib.h>
#include <string.h>
#include <time.h>
#include <unistd.h>
#import "../Security/SecQUIC_Finch.h"
#import "NSURLSessionHTTP3_Finch.h"
#import "NSURLSessionStreams_Finch.h"

#define SECONDS UINT64_C(1000000000)

enum {
    UPLOAD_AHEAD = 256 << 10, /* how much of an upload waits in QUIC to be sent */
    MOST_FIELD_BYTES = 1 << 20,
    OUR_IDLE_TIMEOUT = 60000,
};

struct HTTP3State {
    FinchQUICRef quic;
    nghttp3_conn *http;
    sec_protocol_options_t options;
    char *host;
    struct addrinfo *addresses, *next; /* next: to be tried */
    uint64_t began;                    /* this address */
    HTTP3Progress progress;
    pthread_cond_t changed;
    BOOL judged, abandoned, heard, keepsAlive;
    BOOL refused; /* nothing listens at the address */
    uint64_t idleSince;
    int unanswered; /* packets sent by the timer since anything came */
    uint64_t unansweredSince;
};

/* Security keeps the settings with the object; Network's options are such an object too. */
@interface FinchURLSecurityOptions : NSObject
@end
@implementation FinchURLSecurityOptions
@end

static uint64_t
now(void)
{
    return clock_gettime_nsec_np(CLOCK_UPTIME_RAW);
}

static void
set_progress(HTTP3State *h, HTTP3Progress progress)
{
    h->progress = progress;
    pthread_cond_broadcast(&h->changed);
}

#pragma mark - nghttp3's callbacks (on the connection's thread, with its lock)

static int
on_begin_headers(nghttp3_conn *http, int64_t id, void *user, void *streamUser)
{
    HTTP2Stream *s = streamUser;
    if (s && !s->responded)
        stream_clear_fields(s); /* (after an interim response) */
    return 0;
}

static int
on_header(nghttp3_conn *http, int64_t id, int32_t token, nghttp3_rcbuf *name, nghttp3_rcbuf *value, uint8_t flags, void *user, void *streamUser)
{
    HTTP2Stream *s = streamUser;
    if (!s || s->responded)
        return 0;
    nghttp3_vec n = nghttp3_rcbuf_get_buf(name), v = nghttp3_rcbuf_get_buf(value);
    if (token == NGHTTP3_QPACK_TOKEN__STATUS) {
        s->status = atoi((const char *)v.base);
        return 0;
    }
    if (token == NGHTTP3_QPACK_TOKEN_CONTENT_LENGTH)
        s->expected = strtoll((const char *)v.base, NULL, 10);
    s->fieldBytes += n.len + v.len;
    return s->fieldBytes <= MOST_FIELD_BYTES && stream_add_field(s, n.base, n.len, v.base, v.len) ? 0 : NGHTTP3_ERR_CALLBACK_FAILURE;
}

static int
on_end_headers(nghttp3_conn *http, int64_t id, int fin, void *user, void *streamUser)
{
    HTTP2Stream *s = streamUser;
    if (!s || s->responded)
        return 0;
    if (s->status >= 200)
        s->responded = YES;
    stream_progress(s);
    return 0;
}

static int
on_data(nghttp3_conn *http, int64_t id, const uint8_t *data, size_t length, void *user, void *streamUser)
{
    HTTP2Connection *c = user;
    HTTP2Stream *s = streamUser;
    if (!s) {
        _FinchQUICConsumed(c->http3->quic, id, length);
        return 0;
    }
    s->bodyReceived += length;
    return stream_add_data(s, data, length) ? 0 : NGHTTP3_ERR_CALLBACK_FAILURE;
}

static int
on_consumed(nghttp3_conn *http, int64_t id, size_t length, void *user, void *streamUser)
{
    _FinchQUICConsumed(((HTTP2Connection *)user)->http3->quic, id, length);
    return 0;
}

static int
on_end_stream(nghttp3_conn *http, int64_t id, void *user, void *streamUser)
{
    if (streamUser)
        stream_close(streamUser, 0);
    return 0;
}

static int
on_stop(nghttp3_conn *http, int64_t id, uint64_t code, void *user, void *streamUser)
{
    _FinchQUICStopStream(((HTTP2Connection *)user)->http3->quic, id, code);
    if (streamUser)
        stream_close(streamUser, STREAM_CUT);
    return 0;
}

static int
on_reset(nghttp3_conn *http, int64_t id, uint64_t code, void *user, void *streamUser)
{
    _FinchQUICResetStream(((HTTP2Connection *)user)->http3->quic, id, code);
    if (streamUser)
        stream_close(streamUser, STREAM_CUT);
    return 0;
}

/* GOAWAY: the server won't handle requests from this one on. */
static int
on_shutdown(nghttp3_conn *http, int64_t id, void *user)
{
    HTTP2Connection *c = user;
    c->closing = YES;
    for (HTTP2Stream *s = c->streams; s; s = s->next)
        if (s->id < 0 || s->id >= id)
            stream_close(s, STREAM_REFUSED);
    return 0;
}

static void
on_random(uint8_t *out, size_t length)
{
    arc4random_buf(out, length);
}

/* How much of what was written to the stream QUIC hasn't sent. */
static uint64_t
unsent(HTTP2Connection *c, const HTTP2Stream *s)
{
    uint64_t sent = _FinchQUICWritten(c->http3->quic, s->id);
    return s->written > sent ? s->written - sent : 0;
}

static nghttp3_ssize
read_upload(nghttp3_conn *http, int64_t id, nghttp3_vec *part, size_t count, uint32_t *flags, void *user, void *streamUser)
{
    HTTP2Stream *s = streamUser;
    if (!s)
        return NGHTTP3_ERR_WOULDBLOCK;
    if (unsent(user, s) >= UPLOAD_AHEAD) {
        s->full = YES;
        return NGHTTP3_ERR_WOULDBLOCK;
    }
    size_t n = MIN((size_t)65536, [s->upload length] - s->uploaded);
    part[0] = (nghttp3_vec){(uint8_t *)[s->upload bytes] + s->uploaded, n};
    s->uploaded += n;
    if (s->uploaded == [s->upload length])
        *flags |= NGHTTP3_DATA_FLAG_EOF;
    stream_progress(s);
    return n ? 1 : 0;
}

#pragma mark - The connection's thread (with its lock)

static BOOL
start_http(HTTP2Connection *c)
{
    static const nghttp3_callbacks callbacks = {
        .begin_headers = on_begin_headers, .recv_header = on_header, .end_headers = on_end_headers, .recv_data = on_data,
        .deferred_consume = on_consumed, .end_stream = on_end_stream, .stop_sending = on_stop, .reset_stream = on_reset,
        .shutdown = on_shutdown, .rand = on_random,
    };
    HTTP3State *h = c->http3;
    nghttp3_settings settings;
    nghttp3_settings_default(&settings);
    settings.max_field_section_size = MOST_FIELD_BYTES;
    settings.qpack_max_dtable_capacity = 4096;
    settings.qpack_blocked_streams = 100;
    int64_t control = _FinchQUICOpenStream(h->quic, true), encoder = _FinchQUICOpenStream(h->quic, true),
            decoder = _FinchQUICOpenStream(h->quic, true);
    return control >= 0 && encoder >= 0 && decoder >= 0 && !nghttp3_conn_client_new(&h->http, &callbacks, &settings, NULL, c) &&
           !nghttp3_conn_bind_control_stream(h->http, control) && !nghttp3_conn_bind_qpack_streams(h->http, encoder, decoder);
}

/* What nghttp3 says is wrong with the server ends the connection, and nghttp3's part in it now. */
static void
fail(HTTP2Connection *c, int error)
{
    HTTP3State *h = c->http3;
    c->closing = YES;
    if (h->http)
        nghttp3_conn_del(h->http);
    h->http = NULL;
    for (HTTP2Stream *s = c->streams; s; s = s->next)
        stream_close(s, s->id < 0 ? STREAM_REFUSED : STREAM_CUT);
    _FinchQUICClose(h->quic, true, nghttp3_err_infer_quic_app_error_code(error), "");
}

/* A response that ended before its Content-Length. nghttp3 would end the connection for it, and
   other requests with it, though it's wrong with one stream alone (RFC 9114, 4.1.2). */
static BOOL
ends_short(const HTTP2Stream *s)
{
    return s && s->responded && s->expected > (int64_t)s->bodyReceived && s->status != 204 && s->status != 304 &&
           strcmp(s->request[1], "HEAD") != 0;
}

/* Try the next address. NO: there is none. */
static BOOL
attempt(HTTP2Connection *c)
{
    static const FinchQUICSettings settings = {
        .idleTimeout = OUR_IDLE_TIMEOUT, .maxData = CONNECTION_WINDOW, .maxStreamDataBidiLocal = STREAM_WINDOW,
        .maxStreamDataUni = 1 << 20, .maxStreamsUni = 100, .maxUDPPayload = FINCH_QUIC_MAX_PACKET,
    };
    HTTP3State *h = c->http3;
    while (h->next) {
        struct addrinfo *a = h->next;
        h->next = a->ai_next;
        _FinchQUICFree(h->quic);
        h->quic = NULL;
        if (c->socket.fd >= 0)
            close(c->socket.fd);
        c->socket.fd = socket(a->ai_family, SOCK_DGRAM, 0);
        struct sockaddr_storage local;
        socklen_t length = sizeof local;
        int on = 1, size = 1 << 20;
        /* (connected, the socket hears that nothing listens there, and takes packets from nobody else) */
        if (c->socket.fd < 0 || fcntl(c->socket.fd, F_SETFL, O_NONBLOCK) || connect(c->socket.fd, a->ai_addr, a->ai_addrlen) ||
            getsockname(c->socket.fd, (struct sockaddr *)&local, &length))
            continue;
        fcntl(c->socket.fd, F_SETFD, FD_CLOEXEC);
        setsockopt(c->socket.fd, SOL_SOCKET, SO_RCVBUF, &size, sizeof size);
        if (a->ai_family == AF_INET6)
            setsockopt(c->socket.fd, IPPROTO_IPV6, IPV6_DONTFRAG, &on, sizeof on);
        else
            setsockopt(c->socket.fd, IPPROTO_IP, IP_DONTFRAG, &on, sizeof on);
        OSStatus status;
        h->quic = _FinchQUICCreateClient(h->options, h->host, (CFArrayRef)@[ @"h3" ], &settings, (struct sockaddr *)&local, a->ai_addr, &status);
        h->began = now();
        h->heard = h->refused = NO;
        if (h->quic)
            return YES;
    }
    return NO;
}

/* NO: nothing listens at the address. */
static BOOL
receive(HTTP2Connection *c)
{
    static __thread uint8_t packet[FINCH_QUIC_MAX_PACKET];
    HTTP3State *h = c->http3;
    for (int i = 0; i < 64; i++) {
        ssize_t n = recv(c->socket.fd, packet, sizeof packet, 0);
        if (n < 0) {
            h->refused |= errno == ECONNREFUSED && !h->heard;
            break;
        }
        h->heard = YES;
        h->unanswered = 0;
        _FinchQUICReceive(h->quic, packet, (size_t)n, NULL, NULL);
    }
    return !h->refused;
}

/* NO: the connection is over. */
static BOOL
take_events(HTTP2Connection *c)
{
    HTTP3State *h = c->http3;
    FinchQUICEvent e;
    while (_FinchQUICNextEvent(h->quic, &e)) {
        HTTP2Stream *s = h->http && e.stream >= 0 ? nghttp3_conn_get_stream_user_data(h->http, e.stream) : NULL;
        int error = 0;
        switch (e.type) {
        case kFinchQUICVerify:
            set_progress(h, HTTP3_JUDGE);
            break;
        case kFinchQUICConnected:
            if (!start_http(c))
                error = NGHTTP3_ERR_NOMEM;
            else
                set_progress(h, HTTP3_READY);
            break;
        case kFinchQUICStreamData: {
            if (!h->http)
                break;
            if (s)
                s->received += e.length;
            /* (the end by itself, once it's known how much came before it) */
            nghttp3_ssize n = nghttp3_conn_read_stream2(h->http, e.stream, e.data, e.length, 0, now());
            if (n >= 0)
                _FinchQUICConsumed(h->quic, e.stream, (size_t)n);
            if (n >= 0 && e.flag && ends_short(s)) {
                stream_close(s, STREAM_CUT);
                nghttp3_conn_shutdown_stream_read(h->http, e.stream);
            } else if (n >= 0 && e.flag) {
                n = nghttp3_conn_read_stream2(h->http, e.stream, NULL, 0, 1, now());
            }
            if (n < 0) {
                error = (int)n;
                break;
            }
            if (s && s->responded && !s->headersReceived)
                s->headersReceived = (int64_t)(s->received - s->bodyReceived);
            break;
        }
        case kFinchQUICStreamReset:
            if (s)
                stream_close(s, e.code == NGHTTP3_H3_REQUEST_REJECTED ? STREAM_REFUSED : STREAM_CUT);
            if (h->http)
                error = nghttp3_conn_shutdown_stream_read(h->http, e.stream);
            break;
        case kFinchQUICStreamStopped:
            if (h->http)
                nghttp3_conn_shutdown_stream_write(h->http, e.stream);
            break;
        case kFinchQUICStreamClosed:
            if (s)
                stream_close(s, STREAM_CUT);
            if (h->http)
                error = nghttp3_conn_close_stream(h->http, e.stream, e.code ? e.code : NGHTTP3_H3_NO_ERROR);
            if (error == NGHTTP3_ERR_STREAM_NOT_FOUND)
                error = 0;
            break;
        case kFinchQUICClosed:
            return NO;
        }
        if (error)
            fail(c, error);
    }
    return YES;
}

/* Send the requests that wait, in order, as far as the server allows streams. */
static void
submit_waiting(HTTP2Connection *c)
{
    HTTP3State *h = c->http3;
    for (;;) {
        HTTP2Stream *s = NULL;
        for (HTTP2Stream *at = c->streams; at; at = at->next)
            if (at->request && at->id < 0 && !at->closed)
                s = at; /* (the newest is first) */
        int64_t id = s ? _FinchQUICOpenStream(h->quic, false) : -1;
        if (id < 0)
            return;
        size_t count = s->requestCount / 2;
        nghttp3_nv *nv = calloc(count, sizeof *nv);
        for (size_t i = 0; nv && i < count; i++) {
            const char *name = s->request[2 * i], *value = s->request[2 * i + 1];
            nv[i] = (nghttp3_nv){(const uint8_t *)name, (const uint8_t *)value, strlen(name), strlen(value),
                                 /* (credentials stay out of the compression table's reach) */
                                 strcmp(name, "authorization") ? NGHTTP3_NV_FLAG_NONE : NGHTTP3_NV_FLAG_NEVER_INDEX};
        }
        nghttp3_data_reader reader = {read_upload};
        s->id = id;
        if (!nv || nghttp3_conn_submit_request(h->http, id, nv, count, [s->upload length] ? &reader : NULL, s)) {
            _FinchQUICResetStream(h->quic, id, NGHTTP3_H3_REQUEST_CANCELLED);
            _FinchQUICStopStream(h->quic, id, NGHTTP3_H3_REQUEST_CANCELLED);
            stream_close(s, STREAM_CUT);
        }
        free(nv);
    }
}

/* Hand QUIC what HTTP has to say. */
static void
write_http(HTTP2Connection *c)
{
    HTTP3State *h = c->http3;
    if (!h->http)
        return;
    for (HTTP2Stream *s = c->streams; s; s = s->next)
        if (s->full && unsent(c, s) < UPLOAD_AHEAD / 2) {
            s->full = NO;
            nghttp3_conn_resume_stream(h->http, s->id);
        }
    for (;;) {
        nghttp3_vec parts[16];
        int64_t id = -1;
        int ends = 0;
        nghttp3_ssize count = nghttp3_conn_writev_stream(h->http, &id, &ends, parts, 16);
        if (count < 0) {
            fail(c, (int)count);
            return;
        }
        if (id < 0)
            return;
        size_t total = 0;
        BOOL taken = count > 0 || !ends || _FinchQUICWrite(h->quic, id, NULL, 0, true);
        for (nghttp3_ssize i = 0; i < count && taken; i++) {
            taken = _FinchQUICWrite(h->quic, id, parts[i].base, parts[i].len, ends && i == count - 1);
            total += parts[i].len;
        }
        if (!taken) {
            /* (the server won't have any more of it) */
            nghttp3_conn_shutdown_stream_write(h->http, id);
            continue;
        }
        HTTP2Stream *s = nghttp3_conn_get_stream_user_data(h->http, id);
        if (s) {
            if (!s->written)
                s->headersSent = (int64_t)(total - s->uploaded);
            s->written += total;
        }
        /* QUIC has copied it, so nghttp3 needn't keep it until the server has it. */
        if (nghttp3_conn_add_write_offset(h->http, id, total) || nghttp3_conn_add_ack_offset(h->http, id, total)) {
            fail(c, NGHTTP3_ERR_CALLBACK_FAILURE);
            return;
        }
    }
}

/* How many packets went. */
static int
send_packets(HTTP2Connection *c)
{
    HTTP3State *h = c->http3;
    uint8_t packet[1500];
    size_t n;
    int count = 0;
    /* (one that the socket has no room for is lost, as others are on the way; and that an earlier one
       was refused is told only once, here or in receive) */
    for (; (n = _FinchQUICSend(h->quic, packet, sizeof packet, NULL, NULL)); count++)
        if (send(c->socket.fd, packet, n, 0) < 0 && errno == ECONNREFUSED && !h->heard)
            h->refused = YES;
    return count;
}

static BOOL
upload_waits(HTTP2Connection *c)
{
    for (HTTP2Stream *s = c->streams; s; s = s->next)
        if (s->full && unsent(c, s) < UPLOAD_AHEAD / 2)
            return YES;
    return NO;
}

/* A server that needn't say anything for a while mustn't be taken for one that has gone. */
static void
keep_alive(HTTP2Connection *c)
{
    HTTP3State *h = c->http3;
    BOOL keep = c->streams != NULL;
    if (keep == h->keepsAlive)
        return;
    h->keepsAlive = keep;
    FinchQUICInfo info;
    _FinchQUICGetInfo(h->quic, &info);
    uint64_t idle = info.remoteIdleTimeout ? MIN(info.remoteIdleTimeout, (uint64_t)OUR_IDLE_TIMEOUT) : OUR_IDLE_TIMEOUT;
    _FinchQUICSetKeepAlive(h->quic, keep ? MIN(idle / 3, (uint64_t)15000) : 0);
}

static void *
run(void *argument)
{
    HTTP2Connection *c = argument;
    HTTP3State *h = c->http3;
    pthread_setname_np("org.finch.urlsession.http3");
    pthread_mutex_lock(&c->lock);
    BOOL alive = attempt(c), ends = NO;
    while (alive) {
        BOOL there = receive(c), fired = NO;
        if (there && !_FinchQUICTimeout(h->quic)) {
            _FinchQUICTimerFired(h->quic);
            fired = YES;
        }
        uint64_t time = now();
        there = there && take_events(c);
        BOOL trying = h->progress == HTTP3_CONNECTING && !h->judged;
        /* (an address that says nothing for a second gives way to the next) */
        if (trying && !h->abandoned && there && h->next && !h->heard && time - h->began > SECONDS)
            there = NO;
        if (!there) {
            send_packets(c);
            alive = trying && !h->abandoned && attempt(c);
            if (alive)
                send_packets(c);
            else
                break;
        }
        if (h->progress == HTTP3_READY) {
            if (!c->closing)
                submit_waiting(c);
            write_http(c);
            keep_alive(c);
            if (c->streams)
                h->idleSince = time;
            else if (time - h->idleSince >= IDLE_MILLISECONDS / 1000 * SECONDS || (c->retiring && !c->unused))
                c->closing = YES;
        }
        if (!ends && (h->abandoned || (c->closing && !c->streams))) {
            ends = YES;
            _FinchQUICClose(h->quic, true, NGHTTP3_H3_NO_ERROR, "");
            continue;
        }
        int sent = send_packets(c);
        if (fired && sent && !h->unanswered++)
            h->unansweredSince = time;
        /* The timer sends again what wasn't acknowledged. When that brings nothing, the way to the
           server has gone, and its requests may do better on another connection. */
        if (h->unanswered >= 3 && time - h->unansweredSince > 6 * SECONDS)
            break;
        if (upload_waits(c) || h->refused)
            continue;
        uint64_t wait = _FinchQUICTimeout(h->quic);
        if (trying && h->next)
            wait = MIN(wait, SECONDS / 10);
        if (h->progress == HTTP3_READY && !c->streams)
            wait = MIN(wait, IDLE_MILLISECONDS / 1000 * SECONDS);
        struct pollfd on[2] = {{.fd = c->socket.fd, .events = POLLIN}, {.fd = c->wake[0], .events = POLLIN}};
        struct timespec limit = {(time_t)(wait / SECONDS), (long)(wait % SECONDS)};
        /* (to the millisecond, rounded up) */
        int milliseconds = wait > 1000 * SECONDS ? -1 : (int)(limit.tv_sec * 1000 + (limit.tv_nsec + 999999) / 1000000);
        pthread_mutex_unlock(&c->lock);
        if (socket_wait(on, 2, milliseconds) > 0 && on[1].revents) {
            char drain[64];
            while (read(c->wake[0], drain, sizeof drain) == (ssize_t)sizeof drain)
                ;
        }
        pthread_mutex_lock(&c->lock);
    }
    c->closing = YES;
    c->dead = YES;
    for (HTTP2Stream *s = c->streams; s; s = s->next)
        stream_close(s, s->id < 0 ? STREAM_REFUSED : STREAM_CUT);
    if (h->http)
        nghttp3_conn_del(h->http);
    h->http = NULL;
    _FinchQUICFree(h->quic);
    h->quic = NULL;
    if (c->socket.fd >= 0)
        close(c->socket.fd);
    c->socket.fd = -1;
    close(c->wake[0]);
    close(c->wake[1]);
    set_progress(h, HTTP3_FAILED);
    pthread_mutex_unlock(&c->lock);
    http2_connection_release(c);
    return NULL;
}

#pragma mark - Requests (on the loading threads, with the lock)

BOOL
http3_submit(HTTP2Stream *s, const HTTP2Field *fields, size_t count)
{
    s->id = s->expected = -1;
    s->request = calloc(2 * count, sizeof *s->request);
    if (!s->request)
        return NO;
    for (size_t i = 0; i < count; i++) {
        s->request[s->requestCount++] = strdup(fields[i].name);
        s->request[s->requestCount++] = strdup(fields[i].value);
    }
    return YES;
}

void
http3_consumed(HTTP2Stream *s, size_t n)
{
    s->credit += n;
    if (s->id < 0 || (s->credit < 65536 && s->start < s->end))
        return;
    _FinchQUICConsumed(s->connection->http3->quic, s->id, s->credit);
    s->credit = 0;
    connection_wake(s->connection);
}

void
http3_discard(HTTP2Stream *s)
{
    HTTP3State *h = s->connection->http3;
    if (s->id < 0 || !h->http)
        return;
    /* what nobody will read still counts against the connection's window */
    _FinchQUICConsumed(h->quic, s->id, s->credit + s->end - s->start);
    nghttp3_conn_set_stream_user_data(h->http, s->id, NULL);
    if (!s->closed || s->code) {
        nghttp3_conn_shutdown_stream_read(h->http, s->id);
        _FinchQUICStopStream(h->quic, s->id, NGHTTP3_H3_REQUEST_CANCELLED);
    }
    if (!s->closed || s->code || s->uploaded < [s->upload length]) {
        nghttp3_conn_shutdown_stream_write(h->http, s->id);
        _FinchQUICResetStream(h->quic, s->id, NGHTTP3_H3_REQUEST_CANCELLED);
    }
}

#pragma mark - Connecting (on the loading threads)

HTTP2Connection *
http3_open(NSString *host, int port)
{
    struct addrinfo hints = {.ai_socktype = SOCK_DGRAM}, *addresses = NULL;
    char number[8];
    snprintf(number, sizeof number, "%d", port);
    if (getaddrinfo([host UTF8String], number, &hints, &addresses) || !addresses)
        return NULL;
    HTTP2Connection *c = calloc(1, sizeof *c);
    HTTP3State *h = calloc(1, sizeof *h);
    if (!c || !h || !connection_pipe(c)) {
        freeaddrinfo(addresses);
        free(c);
        free(h);
        return NULL;
    }
    pthread_mutex_init(&c->lock, NULL);
    pthread_cond_init(&h->changed, NULL);
    c->http3 = h;
    c->socket.fd = -1;
    c->references = 2; /* the thread's, and the caller's */
    c->unused = YES;
    h->addresses = h->next = addresses;
    h->host = strdup([host UTF8String]);
    h->idleSince = now();
    h->options = (sec_protocol_options_t)[FinchURLSecurityOptions new];
    /* (that there is one leaves the judging to http3_answer) */
    sec_protocol_options_set_verify_block(h->options, ^(sec_protocol_metadata_t metadata, sec_trust_t trust, sec_protocol_verify_complete_t complete) {
        complete(false);
    }, dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0));
    if (connection_start(c, run))
        return c;
    close(c->wake[0]);
    close(c->wake[1]);
    c->references = 1;
    c->dead = YES;
    http2_connection_release(c);
    return NULL;
}

/* (with the connection's last reference) */
void
http3_free(HTTP3State *h)
{
    pthread_cond_destroy(&h->changed);
    freeaddrinfo(h->addresses);
    [(id)h->options release];
    free(h->host);
    free(h);
}

HTTP3Progress
http3_wait(HTTP2Connection *c, NSTimeInterval seconds, BOOL (^cancelled)(void))
{
    uint64_t until = now() + (uint64_t)(seconds * 1e9);
    pthread_mutex_lock(&c->lock);
    for (uint64_t time; c->http3->progress == HTTP3_CONNECTING && (time = now()) < until && !cancelled();) {
        struct timespec limit = {0, (long)MIN(until - time, SECONDS / 20)};
        pthread_cond_timedwait_relative_np(&c->http3->changed, &c->lock, &limit);
    }
    HTTP3Progress progress = c->http3->progress;
    pthread_mutex_unlock(&c->lock);
    return progress;
}

SecTrustRef
http3_trust(HTTP2Connection *c)
{
    SecTrustRef trust = NULL;
    pthread_mutex_lock(&c->lock);
    if (!c->dead)
        SSLCopyPeerTrust(_FinchQUICGetTLS(c->http3->quic), &trust);
    pthread_mutex_unlock(&c->lock);
    return trust;
}

void
http3_answer(HTTP2Connection *c, BOOL accepted)
{
    pthread_mutex_lock(&c->lock);
    if (!c->dead) {
        c->http3->judged = YES;
        set_progress(c->http3, HTTP3_CONNECTING);
        _FinchQUICAnswer(c->http3->quic, accepted);
        connection_wake(c);
    }
    pthread_mutex_unlock(&c->lock);
}

void
http3_abandon(HTTP2Connection *c)
{
    pthread_mutex_lock(&c->lock);
    c->http3->abandoned = YES;
    connection_wake(c);
    pthread_mutex_unlock(&c->lock);
    http2_connection_release(c);
}

/* (for metrics) */
void
http3_cipher(HTTP2Connection *c, uint16_t *version, uint16_t *cipher)
{
    SSLCipherSuite suite = 0;
    *version = tls_protocol_version_TLSv13;
    SSLGetNegotiatedCipher(_FinchQUICGetTLS(c->http3->quic), &suite);
    *cipher = suite;
}
