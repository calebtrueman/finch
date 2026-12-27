/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * An HTTP/3 server on the loopback interface for urlsession-http3-test: ngtcp2, nghttp3 and OpenSSL,
 * all connections on one thread, with http2-test-server.c's certificate and on its port, for UDP.
 * What a path answers:
 *
 *   /hello       a short text body           /request  what the server received
 *   /big         3,000,000 bytes             /empty    204
 *   /hold        nothing until /release comes on the same connection
 *   /redirect    302 to /hello
 *   /cookies     two Set-Cookie headers      /private  401 (Basic) until authorized
 *   /interim     103, then 200               /trailers a body with trailers
 *   /reset       part of a body, then a reset          /short  a Content-Length longer than the body
 *   /cut         part of a body, then the connection closes
 *   /refuse      H3_REQUEST_REJECTED the first time     /goaway  an answer, then GOAWAY
 *   /silent      nothing, ever
 */
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <nghttp3/nghttp3.h>
#include <ngtcp2/ngtcp2.h>
#include <ngtcp2/ngtcp2_crypto.h>
#include <ngtcp2/ngtcp2_crypto_ossl.h>
#include <openssl/ssl.h>
#include <poll.h>
#include <pthread.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

SSL_CTX *http2_test_server_context(void);

typedef struct Request {
    int64_t id;
    char method[16], path[256], authorization[128];
    char *headers[64];
    int headerCount;
    char *body;
    size_t bodyLength;
    char *out;
    size_t outLength;
    int given, trailers, reset, cut;
    struct Request *next; /* (held) */
} Request;

typedef struct Conn {
    ngtcp2_crypto_conn_ref reference;
    ngtcp2_conn *quic;
    ngtcp2_crypto_ossl_ctx *tls;
    SSL *ssl;
    nghttp3_conn *http;
    struct sockaddr_in remote;
    ngtcp2_cid ids[32];
    int idCount, number, cut, over;
    Request *held;
    struct Conn *next;
} Conn;

static int udp = -1;
static struct sockaddr_in here;
static SSL_CTX *context;
static Conn *conns;
static atomic_int connections, refused, blocked, garbled, requests, zeroRTT;
static uint8_t secret[32];

static uint64_t now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }

static int compare(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }

/* --- HTTP/3 --- */

#define NV(n, v) (nghttp3_nv){(const uint8_t *)(n), (const uint8_t *)(v), strlen(n), strlen(v), NGHTTP3_NV_FLAG_NONE}

static nghttp3_ssize read_body(nghttp3_conn *http, int64_t id, nghttp3_vec *vec, size_t count, uint32_t *flags, void *user, void *streamUser)
{
    Conn *c = user;
    Request *r = streamUser;
    if (r->given) {
        if (r->cut) c->cut = 1;
        if (r->reset) {
            r->reset = 0;
            ngtcp2_conn_shutdown_stream(c->quic, 0, id, NGHTTP3_H3_INTERNAL_ERROR);
        }
        return NGHTTP3_ERR_WOULDBLOCK;
    }
    r->given = 1;
    vec[0] = (nghttp3_vec){(uint8_t *)r->out, r->outLength};
    if (!r->reset && !r->cut) {
        *flags |= NGHTTP3_DATA_FLAG_EOF;
        if (r->trailers) {
            *flags |= NGHTTP3_DATA_FLAG_NO_END_STREAM;
            nghttp3_nv nv[] = {NV("x-checksum", "abc123")};
            nghttp3_conn_submit_trailers(http, id, nv, 1);
        }
    }
    return r->outLength ? 1 : 0;
}

static void respond(Conn *c, Request *r, const char *status, const char *text, size_t length, const nghttp3_nv *more, int moreCount)
{
    nghttp3_nv nv[16];
    int n = 0;
    char number[16], stream[32];
    snprintf(number, sizeof number, "%d", c->number);
    snprintf(stream, sizeof stream, "%lld", r->id);
    nv[n++] = NV(":status", status);
    nv[n++] = NV("x-connection", number);
    nv[n++] = NV("x-stream", stream);
    for (int i = 0; i < moreCount; ++i) nv[n++] = more[i];
    r->out = malloc(length + 1);
    memcpy(r->out, text, length);
    r->outLength = length;
    nghttp3_data_reader reader = {read_body};
    nghttp3_conn_submit_response(c->http, r->id, nv, (size_t)n, length && strcmp(r->method, "HEAD") ? &reader : NULL);
}

static void answer(Conn *c, Request *r)
{
    const char *p = r->path;
    nghttp3_nv text = NV("content-type", "text/plain; charset=utf-8");
    atomic_fetch_add(&requests, 1);
#define SAY(status, body, ...)                                                              \
    do {                                                                                     \
        nghttp3_nv more[] = {__VA_ARGS__};                                                   \
        respond(c, r, status, body, strlen(body), more, (int)(sizeof more / sizeof *more));  \
    } while (0)
    if (!strncmp(p, "/hello", 6)) {
        SAY("200", "hello over http/3\n", text, NV("content-length", "18"), NV("x-custom-header", "One"), NV("etag", "\"v1\""),
            NV("x-custom-header", "two"), NV("www-thing", "3"));
    } else if (!strncmp(p, "/request", 8)) {
        size_t size = 8192 + r->bodyLength, at;
        char *out = malloc(size);
        qsort(r->headers, (size_t)r->headerCount, sizeof *r->headers, compare);
        at = (size_t)snprintf(out, size, "%s %s\n", r->method, r->path);
        for (int i = 0; i < r->headerCount; ++i) at += (size_t)snprintf(out + at, size - at, "%s\n", r->headers[i]);
        at += (size_t)snprintf(out + at, size - at, "body %zu: %.*s\n", r->bodyLength, (int)(r->bodyLength < 100 ? r->bodyLength : 100),
                               r->body ? r->body : "");
        respond(c, r, "200", out, at, &text, 1);
        free(out);
    } else if (!strcmp(p, "/big")) {
        size_t n = 3000000;
        char *out = malloc(n);
        for (size_t i = 0; i < n; ++i) out[i] = (char)('a' + i * 7 % 26);
        nghttp3_nv more[] = {NV("content-type", "application/octet-stream"), NV("content-length", "3000000"), NV("etag", "\"big\"")};
        respond(c, r, "200", out, n, more, 3);
        free(out);
    } else if (!strcmp(p, "/empty")) {
        respond(c, r, "204", "", 0, NULL, 0);
    } else if (!strcmp(p, "/hold")) {
        r->next = c->held;
        c->held = r;
    } else if (!strcmp(p, "/release")) {
        for (Request *h = c->held; h; h = h->next) respond(c, h, "200", "held\n", 5, &text, 1);
        c->held = NULL;
        SAY("200", "released\n", text);
    } else if (!strcmp(p, "/redirect")) {
        SAY("302", "moved\n", text, NV("location", "/hello?from=redirect"));
    } else if (!strcmp(p, "/cookies")) {
        SAY("200", "cookies\n", text, NV("set-cookie", "a=1; Path=/"), NV("set-cookie", "b=2; Path=/; Secure"));
    } else if (!strcmp(p, "/private")) {
        if (!strcmp(r->authorization, "Basic dXNlcjpwYXNz")) SAY("200", "welcome\n", text);
        else SAY("401", "who?\n", text, NV("www-authenticate", "Basic realm=\"finch\""));
    } else if (!strcmp(p, "/interim")) {
        nghttp3_nv early[] = {NV(":status", "103"), NV("link", "</style.css>; rel=preload")};
        nghttp3_conn_submit_info(c->http, r->id, early, 2);
        SAY("200", "after 103\n", text);
    } else if (!strcmp(p, "/trailers")) {
        r->trailers = 1;
        SAY("200", "with trailers\n", text, NV("trailer", "x-checksum"));
    } else if (!strcmp(p, "/reset")) {
        r->reset = 1;
        SAY("200", "part", text);
    } else if (!strcmp(p, "/cut")) {
        r->cut = 1;
        SAY("200", "part", text, NV("content-length", "100"));
    } else if (!strcmp(p, "/short")) {
        SAY("200", "short", text, NV("content-length", "100"));
    } else if (!strcmp(p, "/refuse") && !atomic_exchange(&refused, 1)) {
        ngtcp2_conn_shutdown_stream(c->quic, 0, r->id, NGHTTP3_H3_REQUEST_REJECTED);
    } else if (!strcmp(p, "/refuse")) {
        SAY("200", "accepted\n", text);
    } else if (!strcmp(p, "/goaway")) {
        SAY("200", "last\n", text);
        nghttp3_conn_shutdown(c->http);
    } else if (strcmp(p, "/silent")) {
        SAY("404", "no such page\n", text);
    }
}

static Request *request_of(nghttp3_conn *http, int64_t id) { return nghttp3_conn_get_stream_user_data(http, id); }

static int begin(nghttp3_conn *http, int64_t id, void *user, void *streamUser)
{
    Request *r = calloc(1, sizeof *r);
    r->id = id;
    nghttp3_conn_set_stream_user_data(http, id, r);
    return 0;
}

static int header(nghttp3_conn *http, int64_t id, int32_t token, nghttp3_rcbuf *name, nghttp3_rcbuf *value, uint8_t flags, void *user,
                  void *streamUser)
{
    Request *r = request_of(http, id);
    if (!r) return 0;
    const char *n = (const char *)nghttp3_rcbuf_get_buf(name).base, *v = (const char *)nghttp3_rcbuf_get_buf(value).base;
    if (!strcmp(n, ":method")) snprintf(r->method, sizeof r->method, "%s", v);
    if (!strcmp(n, ":path")) snprintf(r->path, sizeof r->path, "%s", v);
    if (!strcmp(n, "authorization")) snprintf(r->authorization, sizeof r->authorization, "%s", v);
    if (r->headerCount < 64) asprintf(&r->headers[r->headerCount++], "%s: %s", n, v);
    return 0;
}

static int body(nghttp3_conn *http, int64_t id, const uint8_t *bytes, size_t length, void *user, void *streamUser)
{
    Conn *c = user;
    Request *r = request_of(http, id);
    ngtcp2_conn_extend_max_stream_offset(c->quic, id, length);
    ngtcp2_conn_extend_max_offset(c->quic, length);
    if (!r) return 0;
    r->body = realloc(r->body, r->bodyLength + length);
    memcpy(r->body + r->bodyLength, bytes, length);
    r->bodyLength += length;
    return 0;
}

static int consumed(nghttp3_conn *http, int64_t id, size_t length, void *user, void *streamUser)
{
    Conn *c = user;
    ngtcp2_conn_extend_max_stream_offset(c->quic, id, length);
    ngtcp2_conn_extend_max_offset(c->quic, length);
    return 0;
}

static int ended(nghttp3_conn *http, int64_t id, void *user, void *streamUser)
{
    Request *r = request_of(http, id);
    if (r) answer(user, r);
    return 0;
}

static int stop(nghttp3_conn *http, int64_t id, uint64_t code, void *user, void *streamUser)
{
    ngtcp2_conn_shutdown_stream_read(((Conn *)user)->quic, 0, id, code);
    return 0;
}

static int reset(nghttp3_conn *http, int64_t id, uint64_t code, void *user, void *streamUser)
{
    ngtcp2_conn_shutdown_stream_write(((Conn *)user)->quic, 0, id, code);
    return 0;
}

static int closed(nghttp3_conn *http, int64_t id, uint64_t code, void *user, void *streamUser)
{
    Conn *c = user;
    Request *r = streamUser;
    if (!r) return 0;
    for (Request **at = &c->held; *at; at = &(*at)->next) {
        if (*at == r) {
            *at = r->next;
            break;
        }
    }
    for (int i = 0; i < r->headerCount; ++i) free(r->headers[i]);
    free(r->body);
    free(r->out);
    free(r);
    return 0;
}

static void random_http(uint8_t *out, size_t length) { arc4random_buf(out, length); }

static int start_http(Conn *c)
{
    static const nghttp3_callbacks callbacks = {
        .begin_headers = begin, .recv_header = header, .recv_data = body, .deferred_consume = consumed, .end_stream = ended,
        .stop_sending = stop, .reset_stream = reset, .stream_close = closed, .rand = random_http};
    nghttp3_settings settings;
    nghttp3_settings_default(&settings);
    settings.qpack_max_dtable_capacity = 4096;
    settings.qpack_blocked_streams = 100;
    int64_t control, encoder, decoder;
    if (nghttp3_conn_server_new(&c->http, &callbacks, &settings, NULL, c)) return -1;
    nghttp3_conn_set_max_client_streams_bidi(c->http, 100);
    return ngtcp2_conn_open_uni_stream(c->quic, &control, NULL) || ngtcp2_conn_open_uni_stream(c->quic, &encoder, NULL) ||
           ngtcp2_conn_open_uni_stream(c->quic, &decoder, NULL) || nghttp3_conn_bind_control_stream(c->http, control) ||
           nghttp3_conn_bind_qpack_streams(c->http, encoder, decoder) ? -1 : 0;
}

/* --- QUIC --- */

static ngtcp2_conn *conn_of(ngtcp2_crypto_conn_ref *reference) { return ((Conn *)reference->user_data)->quic; }

static void add_id(Conn *c, const ngtcp2_cid *id)
{
    if (c->idCount < 32) c->ids[c->idCount++] = *id;
}

static int handshake_done(ngtcp2_conn *quic, void *user)
{
    Conn *c = user;
    c->number = atomic_fetch_add(&connections, 1) + 1;
    return start_http(c) ? NGTCP2_ERR_CALLBACK_FAILURE : 0;
}

static int stream_data(ngtcp2_conn *quic, uint32_t flags, int64_t id, uint64_t offset, const uint8_t *data, size_t length, void *user, void *streamUser)
{
    Conn *c = user;
    if (flags & NGTCP2_STREAM_DATA_FLAG_0RTT) atomic_fetch_add(&zeroRTT, 1);
    if (!c->http) return NGTCP2_ERR_CALLBACK_FAILURE;
    nghttp3_ssize n = nghttp3_conn_read_stream2(c->http, id, data, length, (flags & NGTCP2_STREAM_DATA_FLAG_FIN) != 0, now());
    if (n < 0) return NGTCP2_ERR_CALLBACK_FAILURE;
    ngtcp2_conn_extend_max_stream_offset(quic, id, (uint64_t)n);
    ngtcp2_conn_extend_max_offset(quic, (uint64_t)n);
    return 0;
}

static int acked(ngtcp2_conn *quic, int64_t id, uint64_t offset, uint64_t length, void *user, void *streamUser)
{
    Conn *c = user;
    return c->http && nghttp3_conn_add_ack_offset(c->http, id, length) ? NGTCP2_ERR_CALLBACK_FAILURE : 0;
}

static int stream_closed(ngtcp2_conn *quic, uint32_t flags, int64_t id, uint64_t code, void *user, void *streamUser)
{
    Conn *c = user;
    if (ngtcp2_is_bidi_stream(id)) ngtcp2_conn_extend_max_streams_bidi(quic, 1);
    if (c->http) nghttp3_conn_close_stream(c->http, id, flags & NGTCP2_STREAM_CLOSE_FLAG_APP_ERROR_CODE_SET ? code : NGHTTP3_H3_NO_ERROR);
    return 0;
}

static int stream_reset(ngtcp2_conn *quic, int64_t id, uint64_t size, uint64_t code, void *user, void *streamUser)
{
    Conn *c = user;
    return c->http && nghttp3_conn_shutdown_stream_read(c->http, id) ? NGTCP2_ERR_CALLBACK_FAILURE : 0;
}

static int more_data(ngtcp2_conn *quic, int64_t id, uint64_t most, void *user, void *streamUser)
{
    Conn *c = user;
    return c->http && nghttp3_conn_unblock_stream(c->http, id) ? NGTCP2_ERR_CALLBACK_FAILURE : 0;
}

static void random_quic(uint8_t *out, size_t length, const ngtcp2_rand_ctx *unused) { arc4random_buf(out, length); }

static int new_id(ngtcp2_conn *quic, ngtcp2_cid *id, ngtcp2_stateless_reset_token *token, size_t length, void *user)
{
    id->datalen = length;
    arc4random_buf(id->data, length);
    if (ngtcp2_crypto_generate_stateless_reset_token(token->data, secret, sizeof secret, id)) return NGTCP2_ERR_CALLBACK_FAILURE;
    add_id(user, id);
    return 0;
}

static const ngtcp2_callbacks callbacks = {
    .recv_client_initial = ngtcp2_crypto_recv_client_initial_cb, .recv_crypto_data = ngtcp2_crypto_recv_crypto_data_cb,
    .handshake_completed = handshake_done, .encrypt = ngtcp2_crypto_encrypt_cb, .decrypt = ngtcp2_crypto_decrypt_cb,
    .hp_mask = ngtcp2_crypto_hp_mask_cb, .recv_stream_data = stream_data, .acked_stream_data_offset = acked, .stream_close = stream_closed,
    .stream_reset = stream_reset, .rand = random_quic, .get_new_connection_id2 = new_id, .update_key = ngtcp2_crypto_update_key_cb,
    .extend_max_stream_data = more_data, .delete_crypto_aead_ctx = ngtcp2_crypto_delete_crypto_aead_ctx_cb,
    .delete_crypto_cipher_ctx = ngtcp2_crypto_delete_crypto_cipher_ctx_cb, .version_negotiation = ngtcp2_crypto_version_negotiation_cb,
    .get_path_challenge_data2 = ngtcp2_crypto_get_path_challenge_data2_cb};

static void conn_free(Conn *c)
{
    if (c->http) nghttp3_conn_del(c->http);
    if (c->ssl) SSL_set_app_data(c->ssl, NULL);
    if (c->quic) ngtcp2_conn_del(c->quic);
    if (c->tls) ngtcp2_crypto_ossl_ctx_del(c->tls);
    if (c->ssl) SSL_free(c->ssl);
    free(c);
}

static Conn *conn_new(const uint8_t *packet, size_t length, const struct sockaddr_in *remote)
{
    ngtcp2_pkt_hd hd;
    if (ngtcp2_accept(&hd, packet, length)) return NULL;
    Conn *c = calloc(1, sizeof *c);
    c->remote = *remote;
    c->reference = (ngtcp2_crypto_conn_ref){conn_of, c};
    c->ssl = SSL_new(context);
    ngtcp2_crypto_ossl_ctx_new(&c->tls, c->ssl);
    ngtcp2_crypto_ossl_configure_server_session(c->ssl);
    SSL_set_app_data(c->ssl, &c->reference);
    SSL_set_accept_state(c->ssl);
    ngtcp2_settings settings;
    ngtcp2_transport_params params;
    ngtcp2_settings_default(&settings);
    settings.initial_ts = now();
    ngtcp2_transport_params_default(&params);
    params.original_dcid = hd.dcid;
    params.original_dcid_present = 1;
    params.initial_max_data = 1 << 20;
    params.initial_max_stream_data_bidi_remote = params.initial_max_stream_data_uni = 1 << 18;
    params.initial_max_streams_bidi = 100;
    params.initial_max_streams_uni = 3;
    params.max_idle_timeout = 30 * NGTCP2_SECONDS;
    ngtcp2_cid ours = {.datalen = 16};
    arc4random_buf(ours.data, ours.datalen);
    ngtcp2_path path = {{(struct sockaddr *)&here, sizeof here}, {(struct sockaddr *)&c->remote, sizeof c->remote}, NULL};
    if (ngtcp2_conn_server_new(&c->quic, &hd.scid, &ours, &path, hd.version, &callbacks, &settings, &params, NULL, c)) {
        conn_free(c);
        return NULL;
    }
    ngtcp2_conn_set_tls_native_handle(c->quic, c->tls);
    add_id(c, &hd.dcid);
    add_id(c, &ours);
    c->next = conns;
    conns = c;
    return c;
}

static void put(Conn *c, const uint8_t *packet, size_t length)
{
    if (!atomic_load(&blocked)) sendto(udp, packet, length, 0, (struct sockaddr *)&c->remote, sizeof c->remote);
}

static void conn_end(Conn *c, uint64_t code)
{
    uint8_t packet[1500];
    ngtcp2_ccerr error;
    ngtcp2_ccerr_default(&error);
    ngtcp2_ccerr_set_application_error(&error, code, NULL, 0);
    if (!ngtcp2_conn_in_closing_period(c->quic) && !ngtcp2_conn_in_draining_period(c->quic)) {
        ngtcp2_ssize n = ngtcp2_conn_write_connection_close(c->quic, NULL, NULL, packet, sizeof packet, &error, now());
        if (n > 0) put(c, packet, (size_t)n);
    }
    c->over = 1;
}

/* Damage a few bytes of what a stream says, before QUIC seals it. */
static void garble(const nghttp3_vec *vec, nghttp3_ssize count)
{
    int most = atomic_load(&garbled);
    for (nghttp3_ssize i = 0; most && i < count; ++i) {
        if (!vec[i].len || arc4random_uniform(3)) continue;
        for (int n = (int)arc4random_uniform((uint32_t)most) + 1; n--;) {
            size_t at = arc4random_uniform((uint32_t)(arc4random_uniform(2) && vec[i].len > 40 ? 40 : vec[i].len));
            vec[i].base[at] = arc4random_uniform(2) ? (uint8_t)arc4random() : (uint8_t)(vec[i].base[at] ^ (1 << arc4random_uniform(8)));
        }
    }
}

static void conn_send(Conn *c)
{
    uint8_t packet[1500];
    while (!c->over) {
        nghttp3_vec vec[16];
        int64_t id = -1;
        int fin = 0;
        nghttp3_ssize count = 0;
        if (c->http && ngtcp2_conn_get_max_data_left(c->quic)) {
            count = nghttp3_conn_writev_stream(c->http, &id, &fin, vec, 16);
            if (count < 0) {
                conn_end(c, nghttp3_err_infer_quic_app_error_code((int)count));
                return;
            }
        }
        garble(vec, count);
        ngtcp2_ssize taken = -1;
        ngtcp2_ssize n = ngtcp2_conn_writev_stream(c->quic, NULL, NULL, packet, sizeof packet, &taken,
                                                   NGTCP2_WRITE_STREAM_FLAG_MORE | (fin ? NGTCP2_WRITE_STREAM_FLAG_FIN : 0), id,
                                                   (ngtcp2_vec *)vec, (size_t)count, now());
        if (n == NGTCP2_ERR_STREAM_DATA_BLOCKED) {
            nghttp3_conn_block_stream(c->http, id);
            continue;
        }
        if (n == NGTCP2_ERR_STREAM_SHUT_WR) {
            nghttp3_conn_shutdown_stream_write(c->http, id);
            continue;
        }
        if (taken >= 0) nghttp3_conn_add_write_offset(c->http, id, (size_t)taken);
        if (n == NGTCP2_ERR_WRITE_MORE) continue;
        if (n < 0) {
            conn_end(c, NGHTTP3_H3_INTERNAL_ERROR);
            return;
        }
        if (!n) break;
        put(c, packet, (size_t)n);
    }
    ngtcp2_conn_update_pkt_tx_time(c->quic, now());
    if (c->cut) conn_end(c, NGHTTP3_H3_NO_ERROR);
}

static void receive(const uint8_t *packet, size_t length, const struct sockaddr_in *remote)
{
    ngtcp2_version_cid ids;
    if (ngtcp2_pkt_decode_version_cid(&ids, packet, length, 16)) return;
    Conn *c = conns;
    for (; c; c = c->next) {
        int mine = 0;
        for (int i = 0; i < c->idCount && !mine; ++i) mine = c->ids[i].datalen == ids.dcidlen && !memcmp(c->ids[i].data, ids.dcid, ids.dcidlen);
        if (mine) break;
    }
    if (!c && !(c = conn_new(packet, length, remote))) return;
    if (c->over) return;
    ngtcp2_path path = {{(struct sockaddr *)&here, sizeof here}, {(struct sockaddr *)&c->remote, sizeof c->remote}, NULL};
    int error = ngtcp2_conn_read_pkt(c->quic, &path, NULL, packet, length, now());
    if (error == NGTCP2_ERR_DRAINING) c->over = 1;
    else if (error) conn_end(c, NGHTTP3_H3_INTERNAL_ERROR);
}

static void *run(void *unused)
{
    static uint8_t packet[65536];
    for (;;) {
        uint64_t next = UINT64_MAX, time = now();
        for (Conn *c = conns; c; c = c->next) {
            uint64_t expiry = c->over ? UINT64_MAX : ngtcp2_conn_get_expiry(c->quic);
            if (expiry < next) next = expiry;
        }
        int wait = next == UINT64_MAX ? -1 : next <= time ? 0 : (int)((next - time) / 1000000 + 1);
        struct pollfd p = {.fd = udp, .events = POLLIN};
        poll(&p, 1, wait);
        for (;;) {
            struct sockaddr_in remote;
            socklen_t size = sizeof remote;
            ssize_t n = recvfrom(udp, packet, sizeof packet, MSG_DONTWAIT, (struct sockaddr *)&remote, &size);
            if (n < 0) break;
            if (!atomic_load(&blocked)) receive(packet, (size_t)n, &remote);
        }
        for (Conn **at = &conns; *at;) {
            Conn *c = *at;
            if (!c->over && ngtcp2_conn_get_expiry(c->quic) <= now() && ngtcp2_conn_handle_expiry(c->quic, now())) c->over = 1;
            if (!c->over) conn_send(c);
            if (c->over) {
                *at = c->next;
                conn_free(c);
            } else {
                at = &c->next;
            }
        }
    }
    return NULL;
}

static int alpn(SSL *ssl, const unsigned char **out, unsigned char *outLength, const unsigned char *in, unsigned int inLength, void *arg)
{
    static const unsigned char h3[] = {2, 'h', '3'};
    return SSL_select_next_proto((unsigned char **)out, outLength, h3, sizeof h3, in, inLength) == OPENSSL_NPN_NEGOTIATED
               ? SSL_TLSEXT_ERR_OK : SSL_TLSEXT_ERR_ALERT_FATAL;
}

/* Serve the port (0: any) of 127.0.0.1; the port, or -1. After http2_test_server_start. */
int http3_test_server_start(int port)
{
    here = (struct sockaddr_in){.sin_len = sizeof here, .sin_family = AF_INET, .sin_port = htons((uint16_t)port),
                                .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t length = sizeof here;
    arc4random_buf(secret, sizeof secret);
    SSL_CTX *shared = http2_test_server_context();
    context = SSL_CTX_new(TLS_server_method());
    udp = socket(AF_INET, SOCK_DGRAM, 0);
    if (ngtcp2_crypto_ossl_init() || SSL_CTX_use_certificate(context, SSL_CTX_get0_certificate(shared)) != 1 ||
        SSL_CTX_use_PrivateKey(context, SSL_CTX_get0_privatekey(shared)) != 1 || bind(udp, (struct sockaddr *)&here, sizeof here) ||
        getsockname(udp, (struct sockaddr *)&here, &length))
        return -1;
    setsockopt(udp, SOL_SOCKET, SO_RCVBUF, &(int){1 << 20}, sizeof(int));
    SSL_CTX_set_min_proto_version(context, TLS1_3_VERSION);
    SSL_CTX_set_alpn_select_cb(context, alpn, NULL);
    pthread_t thread;
    pthread_create(&thread, NULL, run, NULL);
    pthread_detach(thread);
    return ntohs(here.sin_port);
}

/* Lose every packet, as a network without UDP does. */
void http3_test_server_block(int on) { atomic_store(&blocked, on); }
/* Damage up to so many bytes in a piece of a stream (0: none), for fuzzing clients. */
void http3_test_server_garble(int most) { atomic_store(&garbled, most); }
/* Handshakes finished, requests that came whole, and pieces of streams that came as early data. */
int http3_test_server_connections(void) { return atomic_load(&connections); }
int http3_test_server_requests(void) { return atomic_load(&requests); }
int http3_test_server_early(void) { return atomic_load(&zeroRTT); }
