// SPDX-License-Identifier: MIT OR Apache-2.0
// HTTP/2 and HTTP/3 to a relay (Relay.swift): one request on a connection, whose body goes both
// ways, by nghttp2 and nghttp3. Bytes in and bytes out; the connections are Network's own.
#import <Foundation/Foundation.h>
#include <nghttp2/nghttp2.h>
#include <nghttp3/nghttp3.h>
#include <stdbool.h>
#include <stdlib.h>
#include <string.h>

/* What a session says, always during a call to it. */
enum { RelaySettings = 1, RelayStatus, RelayField, RelayData, RelayEnd, RelayReset, RelayHead };
enum { RelayExtendedConnect = 1, RelayDatagrams = 2 };
typedef void (*FinchRelayEvent)(void *context, int event, uint64_t value, const uint8_t *data, size_t length);

typedef struct Chunk {
    struct Chunk *next;
    size_t length, at;
    uint8_t data[];
} Chunk;

typedef struct FinchRelaySession {
    nghttp2_session *h2;
    nghttp3_conn *h3;
    FinchRelayEvent event;
    void *context;
    int64_t stream;
    Chunk *first, *last; /* the body to send; over HTTP/3 from the part nghttp3 has not let go of */
    Chunk *unread;       /* (HTTP/3) the first part nghttp3 has not been given */
    size_t unsent;
    bool ends, isOver;
} FinchRelaySession;

static void say(FinchRelaySession *s, int event, uint64_t value, const void *data, size_t length)
{
    if (!s->isOver) s->event(s->context, event, value, data, length);
    if (event == RelayReset) s->isOver = true;
}

static void field(FinchRelaySession *s, const uint8_t *name, size_t nameLength, const uint8_t *value, size_t valueLength)
{
    if (nameLength == 7 && !memcmp(name, ":status", 7)) {
        /* (both libraries have checked that it's three digits) */
        if (valueLength == 3) say(s, RelayStatus, (uint64_t)((value[0] - '0') * 100 + (value[1] - '0') * 10 + value[2] - '0'), NULL, 0);
        return;
    }
    NSMutableData *both = [[NSMutableData alloc] initWithBytes:name length:nameLength];
    [both appendBytes:value length:valueLength];
    say(s, RelayField, nameLength, both.bytes, both.length);
    [both release];
}

// MARK: HTTP/2

static nghttp2_ssize body2(nghttp2_session *session, int32_t id, uint8_t *out, size_t capacity, uint32_t *flags, nghttp2_data_source *source, void *user)
{
    FinchRelaySession *s = user;
    size_t taken = 0;
    while (s->first && taken < capacity) {
        Chunk *c = s->first;
        size_t count = MIN(c->length - c->at, capacity - taken);
        memcpy(out + taken, c->data + c->at, count);
        taken += count;
        if ((c->at += count) < c->length) break;
        if (!(s->first = c->next)) s->last = NULL;
        free(c);
    }
    s->unsent -= taken;
    if (!s->first && s->ends) *flags |= NGHTTP2_DATA_FLAG_EOF;
    else if (!taken) return NGHTTP2_ERR_DEFERRED;
    return (nghttp2_ssize)taken;
}
static int header2(nghttp2_session *session, const nghttp2_frame *frame, const uint8_t *name, size_t nameLength, const uint8_t *value, size_t valueLength, uint8_t flags, void *user)
{
    FinchRelaySession *s = user;
    if (frame->hd.stream_id == s->stream) field(s, name, nameLength, value, valueLength);
    return 0;
}
static int data2(nghttp2_session *session, uint8_t flags, int32_t id, const uint8_t *data, size_t length, void *user)
{
    FinchRelaySession *s = user;
    if (id == s->stream) say(s, RelayData, 0, data, length);
    return 0;
}
static int frame2(nghttp2_session *session, const nghttp2_frame *frame, void *user)
{
    FinchRelaySession *s = user;
    if (frame->hd.type == NGHTTP2_SETTINGS && !(frame->hd.flags & NGHTTP2_FLAG_ACK))
        say(s, RelaySettings, nghttp2_session_get_remote_settings(session, NGHTTP2_SETTINGS_ENABLE_CONNECT_PROTOCOL) == 1 ? RelayExtendedConnect : 0, NULL, 0);
    if (frame->hd.type == NGHTTP2_HEADERS && frame->hd.stream_id == s->stream) say(s, RelayHead, 0, NULL, 0);
    if ((frame->hd.type == NGHTTP2_HEADERS || frame->hd.type == NGHTTP2_DATA) && frame->hd.stream_id == s->stream && frame->hd.flags & NGHTTP2_FLAG_END_STREAM)
        say(s, RelayEnd, 0, NULL, 0);
    return 0;
}
static int closed2(nghttp2_session *session, int32_t id, uint32_t code, void *user)
{
    FinchRelaySession *s = user;
    if (id == s->stream && code) say(s, RelayReset, code, NULL, 0);
    return 0;
}

// MARK: HTTP/3

static nghttp3_ssize body3(nghttp3_conn *conn, int64_t id, nghttp3_vec *vec, size_t count, uint32_t *flags, void *user, void *streamUser)
{
    FinchRelaySession *s = user;
    size_t given = 0;
    for (; s->unread && given < count; s->unread = s->unread->next) vec[given++] = (nghttp3_vec){s->unread->data, s->unread->length};
    if (!s->unread && s->ends) *flags |= NGHTTP3_DATA_FLAG_EOF;
    else if (!given) return NGHTTP3_ERR_WOULDBLOCK;
    return (nghttp3_ssize)given;
}
static int acked3(nghttp3_conn *conn, int64_t id, uint64_t length, void *user, void *streamUser)
{
    FinchRelaySession *s = user;
    s->unsent -= (size_t)length;
    while (s->first && length) {
        Chunk *c = s->first;
        size_t count = MIN(c->length - c->at, (size_t)length);
        length -= count;
        if ((c->at += count) < c->length) break;
        if (!(s->first = c->next)) s->last = NULL;
        free(c);
    }
    return 0;
}
static int header3(nghttp3_conn *conn, int64_t id, int32_t token, nghttp3_rcbuf *name, nghttp3_rcbuf *value, uint8_t flags, void *user, void *streamUser)
{
    nghttp3_vec n = nghttp3_rcbuf_get_buf(name), v = nghttp3_rcbuf_get_buf(value);
    field(user, n.base, n.len, v.base, v.len);
    return 0;
}
static int head3(nghttp3_conn *conn, int64_t id, int fin, void *user, void *streamUser)
{
    say(user, RelayHead, 0, NULL, 0);
    return 0;
}
static int data3(nghttp3_conn *conn, int64_t id, const uint8_t *data, size_t length, void *user, void *streamUser)
{
    say(user, RelayData, 0, data, length);
    return 0;
}
static int end3(nghttp3_conn *conn, int64_t id, void *user, void *streamUser)
{
    say(user, RelayEnd, 0, NULL, 0);
    return 0;
}
static int refused3(nghttp3_conn *conn, int64_t id, uint64_t code, void *user, void *streamUser)
{
    say(user, RelayReset, code, NULL, 0);
    return 0;
}
static int settings3(nghttp3_conn *conn, const nghttp3_proto_settings *settings, void *user)
{
    say(user, RelaySettings, (settings->enable_connect_protocol ? RelayExtendedConnect : 0) | (settings->h3_datagram ? RelayDatagrams : 0), NULL, 0);
    return 0;
}
static void random3(uint8_t *out, size_t length) { arc4random_buf(out, length); }

// MARK: What Relay.swift calls

void finch_relay_free(FinchRelaySession *s)
{
    if (s->h2) nghttp2_session_del(s->h2);
    if (s->h3) nghttp3_conn_del(s->h3);
    for (Chunk *c = s->first, *next; c; c = next) {
        next = c->next;
        free(c);
    }
    free(s);
}

/* HTTP/2, or HTTP/3 with the streams that were opened for it: control, QPACK's two. */
FinchRelaySession *finch_relay_create(const int64_t *streams, void *context, FinchRelayEvent event)
{
    FinchRelaySession *s = calloc(1, sizeof(*s));
    if (!s) return NULL;
    s->event = event;
    s->context = context;
    s->stream = -1;
    int error = 0;
    if (!streams) {
        nghttp2_session_callbacks *callbacks;
        if (nghttp2_session_callbacks_new(&callbacks)) {
            free(s);
            return NULL;
        }
        nghttp2_session_callbacks_set_on_header_callback(callbacks, header2);
        nghttp2_session_callbacks_set_on_data_chunk_recv_callback(callbacks, data2);
        nghttp2_session_callbacks_set_on_frame_recv_callback(callbacks, frame2);
        nghttp2_session_callbacks_set_on_stream_close_callback(callbacks, closed2);
        error = nghttp2_session_client_new(&s->h2, callbacks, s);
        nghttp2_session_callbacks_del(callbacks);
        const nghttp2_settings_entry settings[] = {{NGHTTP2_SETTINGS_ENABLE_PUSH, 0}, {NGHTTP2_SETTINGS_INITIAL_WINDOW_SIZE, 1 << 20}};
        if (!error) error = nghttp2_submit_settings(s->h2, NGHTTP2_FLAG_NONE, settings, 2);
        if (!error) error = nghttp2_session_set_local_window_size(s->h2, NGHTTP2_FLAG_NONE, 0, 1 << 20);
    } else {
        static const nghttp3_callbacks callbacks = {.acked_stream_data = acked3, .recv_data = data3, .recv_header = header3, .end_headers = head3, .end_stream = end3,
                                                    .stop_sending = refused3, .reset_stream = refused3, .recv_settings2 = settings3, .rand = random3};
        nghttp3_settings settings;
        nghttp3_settings_default(&settings);
        settings.h3_datagram = 1;
        error = nghttp3_conn_client_new(&s->h3, &callbacks, &settings, NULL, s);
        if (!error) error = nghttp3_conn_bind_control_stream(s->h3, streams[0]);
        if (!error) error = nghttp3_conn_bind_qpack_streams(s->h3, streams[1], streams[2]);
    }
    if (error) {
        finch_relay_free(s);
        return NULL;
    }
    return s;
}

/* Asks with a request whose fields are names and values in turn; over HTTP/3 on the stream given. */
bool finch_relay_request(FinchRelaySession *s, int64_t stream, NSArray<NSString *> *fields)
{
    size_t count = fields.count / 2;
    int error;
    if (s->h2) {
        nghttp2_nv *nv = calloc(count, sizeof(*nv));
        for (size_t i = 0; i < count; ++i) {
            const char *name = fields[i * 2].UTF8String, *value = fields[i * 2 + 1].UTF8String;
            nv[i] = (nghttp2_nv){(uint8_t *)name, (uint8_t *)value, strlen(name), strlen(value), NGHTTP2_NV_FLAG_NONE};
        }
        nghttp2_data_provider2 body = {{.ptr = s}, body2};
        int32_t id = nghttp2_submit_request2(s->h2, NULL, nv, count, &body, s);
        free(nv);
        error = id < 0;
        s->stream = id;
    } else {
        nghttp3_nv *nv = calloc(count, sizeof(*nv));
        for (size_t i = 0; i < count; ++i) {
            const char *name = fields[i * 2].UTF8String, *value = fields[i * 2 + 1].UTF8String;
            nv[i] = (nghttp3_nv){(const uint8_t *)name, (const uint8_t *)value, strlen(name), strlen(value), NGHTTP3_NV_FLAG_NONE};
        }
        nghttp3_data_reader body = {body3};
        s->stream = stream;
        error = nghttp3_conn_submit_request(s->h3, stream, nv, count, &body, s);
        free(nv);
    }
    return !error;
}

/* What came, on a stream over HTTP/3; false if it isn't HTTP: the connection is of no more use. */
bool finch_relay_receive(FinchRelaySession *s, int64_t stream, const uint8_t *data, size_t length, bool ends)
{
    if (s->h2) return nghttp2_session_mem_recv2(s->h2, data, length) == (nghttp2_ssize)length;
    return nghttp3_conn_read_stream2(s->h3, stream, data, length, ends, clock_gettime_nsec_np(CLOCK_UPTIME_RAW)) >= 0;
}

/* The next bytes to send, valid until the next call; -1 if there is something wrong. Over HTTP/3 it
 * says on which stream, and whether they are its last. */
ssize_t finch_relay_output(FinchRelaySession *s, int64_t *stream, bool *ends, const uint8_t **data)
{
    *stream = -1;
    *ends = false;
    if (s->h2) return nghttp2_session_mem_send2(s->h2, data);
    nghttp3_vec vec = {0};
    int fin = 0;
    nghttp3_ssize count = nghttp3_conn_writev_stream(s->h3, stream, &fin, &vec, 1);
    if (count < 0) return -1;
    *ends = fin;
    *data = vec.base;
    return count ? (ssize_t)vec.len : 0;
}
/* (HTTP/3) What finch_relay_output gave has been taken; QUIC keeps its own copy until it arrives. */
bool finch_relay_sent(FinchRelaySession *s, int64_t stream, size_t length)
{
    return !nghttp3_conn_add_write_offset(s->h3, stream, length) && !nghttp3_conn_add_ack_offset(s->h3, stream, length);
}

void finch_relay_write(FinchRelaySession *s, const uint8_t *data, size_t length, bool ends)
{
    if (s->ends || s->isOver) return;
    if (length) {
        Chunk *c = malloc(sizeof(*c) + length);
        if (!c) abort();
        *c = (Chunk){.length = length};
        memcpy(c->data, data, length);
        if (s->last) s->last->next = c;
        else s->first = c;
        s->last = c;
        if (!s->unread) s->unread = s->h3 ? c : NULL;
        s->unsent += length;
    }
    s->ends = ends;
    if (s->h2) nghttp2_session_resume_data(s->h2, (int32_t)s->stream);
    else nghttp3_conn_resume_stream(s->h3, s->stream);
}
size_t finch_relay_unsent(FinchRelaySession *s) { return s->unsent; }

/* (HTTP/2) Gives the request up. */
void finch_relay_cancel(FinchRelaySession *s)
{
    if (s->h2 && s->stream > 0) nghttp2_submit_rst_stream(s->h2, NGHTTP2_FLAG_NONE, (int32_t)s->stream, NGHTTP2_CANCEL);
}
