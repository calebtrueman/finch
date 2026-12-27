/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * A relay (MASQUE) on the loopback interface for the Network and URL loading tests: CONNECT for TCP
 * and connect-udp (RFC 9298) for UDP, over HTTP/2 and HTTP/3 on one port, with OpenSSL, nghttp2,
 * ngtcp2 and nghttp3. Whatever host a client names, the relay goes to that port of 127.0.0.1, so
 * nothing leaves the computer. It says what it's asked, and refuses as it's told. It's an Oblivious
 * HTTP relay and gateway as well (RFC 9458): it opens what is posted to it, and answers for the server.
 * And it's a server, which answers any GET.
 */
#include <arpa/inet.h>
#include <errno.h>
#include <fcntl.h>
#include <netinet/in.h>
#include <nghttp2/nghttp2.h>
#include <nghttp3/nghttp3.h>
#include <ngtcp2/ngtcp2.h>
#include <ngtcp2/ngtcp2_crypto.h>
#include <ngtcp2/ngtcp2_crypto_ossl.h>
#include <openssl/evp.h>
#include <openssl/hpke.h>
#include <openssl/kdf.h>
#include <openssl/ssl.h>
#include <poll.h>
#include <pthread.h>
#include <signal.h>
#include <stdarg.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <time.h>
#include <unistd.h>

int finch_test_make_identity(unsigned char **key, int *keyLength, unsigned char **certificate, int *certificateLength);

typedef struct Relay Relay;
typedef struct Tunnel {
    int64_t id;
    int fd, udp, ended, answered, finished;
    char method[16], authority[256], protocol[32], path[512];
    char lines[2048];
    uint8_t *out; /* to the client, not taken yet */
    size_t outLength;
    uint8_t *in; /* capsules that aren't whole yet */
    size_t inLength;
    struct Tunnel *next;
} Tunnel;

struct Relay {
    void (*say)(void *, const char *);
    void *context;
    int port, tcp, udp;
    /* how it answers: a status, or 0 to reset the stream; and whether it offers connect-udp */
    volatile int status, noUDP, noH3, noH2;
    /* and what is wrong with an oblivious answer: 1 it isn't sealed right, 2 cut short, 3 of another type */
    volatile int spoils;
    /* what Proxy-Authorization must be, if anything; else 407 */
    char authorization[128];
    uint8_t gatewayKey[32];
    EVP_PKEY *gatewaySecret;
    SSL_CTX *ssl2, *ssl3;
    struct sockaddr_in here;
    uint8_t secret[32];
    struct Conn3 *conns;
};

static void say(Relay *r, const char *format, ...)
{
    char text[4096];
    va_list list;
    va_start(list, format);
    vsnprintf(text, sizeof text, format, list);
    va_end(list);
    r->say(r->context, text);
}

/* --- tunnels, whatever carries them --- */

static size_t varint(uint8_t *out, uint64_t value)
{
    if (value < 64) return out[0] = (uint8_t)value, 1;
    if (value < 16384) return out[0] = (uint8_t)(0x40 | value >> 8), out[1] = (uint8_t)value, 2;
    out[0] = (uint8_t)(0x80 | value >> 24), out[1] = (uint8_t)(value >> 16), out[2] = (uint8_t)(value >> 8), out[3] = (uint8_t)value;
    return 4;
}
static size_t read_varint(const uint8_t *in, size_t length, uint64_t *value)
{
    if (!length) return 0;
    size_t size = (size_t)1 << (in[0] >> 6);
    if (length < size) return 0;
    *value = in[0] & 63;
    for (size_t i = 1; i < size; ++i) *value = *value << 8 | in[i];
    return size;
}

static void tunnel_header(Tunnel *t, const char *name, const char *value)
{
    if (!strcmp(name, ":method")) snprintf(t->method, sizeof t->method, "%s", value);
    if (!strcmp(name, ":authority")) snprintf(t->authority, sizeof t->authority, "%s", value);
    if (!strcmp(name, ":protocol")) snprintf(t->protocol, sizeof t->protocol, "%s", value);
    if (!strcmp(name, ":path")) snprintf(t->path, sizeof t->path, "%s", value);
    if (!strcmp(name, "content-length")) return; /* (random, for a sealed request) */
    size_t at = strlen(t->lines);
    snprintf(t->lines + at, sizeof t->lines - at, "%s%s: %s", at ? "|" : "", name, value);
}

static void tunnel_out(Tunnel *t, const void *bytes, size_t length)
{
    t->out = realloc(t->out, t->outLength + length + 1);
    memcpy(t->out + t->outLength, bytes, length);
    t->outLength += length;
}

/* Go where the client asked, on this computer; the status to answer, or 0 for a reset. */
static int tunnel_open(Relay *r, Tunnel *t, const char *version)
{
    if (!strcmp(t->method, "GET")) say(r, "%s asked GET %s %s", version, t->authority, t->path);
    else say(r, "%s asked %s", version, t->lines);
    if (r->status != 200) return r->status;
    if (r->authorization[0]) {
        char wanted[160];
        snprintf(wanted, sizeof wanted, "proxy-authorization: %s", r->authorization);
        if (!strstr(t->lines, wanted)) return 407;
    }
    const char *port = NULL;
    char buffer[16];
    if (!strcmp(t->method, "POST")) return -1; /* (once it's all here) */
    if (!strcmp(t->method, "GET")) {
        tunnel_out(t, "hello from ", 11);
        tunnel_out(t, t->path, strlen(t->path));
        t->ended = 1;
        return 200;
    }
    if (!strcmp(t->method, "CONNECT") && !t->protocol[0]) {
        port = strrchr(t->authority, ':');
        port = port ? port + 1 : NULL;
    } else if (!strcmp(t->method, "CONNECT") && !strcmp(t->protocol, "connect-udp")) {
        /* /.well-known/masque/udp/HOST/PORT/ */
        size_t length = strlen(t->path);
        while (length && t->path[length - 1] == '/') --length;
        size_t start = length;
        while (start && t->path[start - 1] != '/') --start;
        snprintf(buffer, sizeof buffer, "%.*s", (int)(length - start), t->path + start);
        port = buffer;
        t->udp = 1;
    }
    if (!port) return 400;
    struct sockaddr_in to = {.sin_len = sizeof to, .sin_family = AF_INET, .sin_port = htons((uint16_t)atoi(port)), .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    t->fd = socket(AF_INET, t->udp ? SOCK_DGRAM : SOCK_STREAM, 0);
    if (connect(t->fd, (struct sockaddr *)&to, sizeof to)) {
        close(t->fd);
        t->fd = -1;
        return 502;
    }
    setsockopt(t->fd, SOL_SOCKET, SO_NOSIGPIPE, &(int){1}, sizeof(int));
    return 200;
}

/* What the far end sent; 1 if there's something new. Datagrams go in capsules, unless `datagram` takes them. */
static int tunnel_read(Tunnel *t, int (*datagram)(void *, Tunnel *, const uint8_t *, size_t), void *user)
{
    uint8_t buffer[16384];
    if (t->fd < 0 || t->ended || t->outLength > 1 << 20) return 0;
    ssize_t n = recv(t->fd, buffer, sizeof buffer, MSG_DONTWAIT);
    if (n < 0 && (errno == EAGAIN || errno == EINTR || t->udp)) return 0;
    if (n <= 0 && !t->udp) return t->ended = 1;
    if (!t->udp) {
        tunnel_out(t, buffer, (size_t)n);
        return 1;
    }
    if (datagram && datagram(user, t, buffer, (size_t)n)) return 1;
    uint8_t head[8];
    size_t at = varint(head, 0);
    at += varint(head + at, (uint64_t)n + 1);
    head[at++] = 0; /* (the context) */
    tunnel_out(t, head, at);
    tunnel_out(t, buffer, (size_t)n);
    return 1;
}

static void tunnel_write(Relay *r, Tunnel *t, const uint8_t *bytes, size_t length)
{
    if (t->fd < 0 && strcmp(t->method, "POST")) return;
    if (t->fd >= 0 && !t->udp) {
        while (length) {
            ssize_t n = send(t->fd, bytes, length, 0);
            if (n < 0 && errno == EINTR) continue;
            if (n <= 0) return;
            bytes += n;
            length -= (size_t)n;
        }
        return;
    }
    t->in = realloc(t->in, t->inLength + length + 1);
    memcpy(t->in + t->inLength, bytes, length);
    t->inLength += length;
    while (t->udp) {
        uint64_t type, size, context;
        size_t a = read_varint(t->in, t->inLength, &type), b = a ? read_varint(t->in + a, t->inLength - a, &size) : 0;
        if (!b || t->inLength - a - b < size) return;
        const uint8_t *value = t->in + a + b;
        size_t c = read_varint(value, (size_t)size, &context);
        if (type == 0 && c && context == 0) send(t->fd, value + c, (size_t)size - c, 0);
        else say(r, "another capsule, of type %llu", type);
        t->inLength -= a + b + (size_t)size;
        memmove(t->in, value + size, t->inLength);
    }
}

/* --- Oblivious HTTP --- */

static const OSSL_HPKE_SUITE suite = {OSSL_HPKE_KEM_ID_X25519, OSSL_HPKE_KDF_ID_HKDF_SHA256, OSSL_HPKE_AEAD_ID_AES_GCM_128};

static int expand(const uint8_t *salt, size_t saltLength, const uint8_t *secret, const char *label, uint8_t *out, size_t length)
{
    EVP_PKEY_CTX *c = EVP_PKEY_CTX_new_id(EVP_PKEY_HKDF, NULL);
    int ok = EVP_PKEY_derive_init(c) > 0 && EVP_PKEY_CTX_set_hkdf_md(c, EVP_sha256()) > 0 && EVP_PKEY_CTX_set1_hkdf_salt(c, salt, (int)saltLength) > 0 &&
             EVP_PKEY_CTX_set1_hkdf_key(c, secret, 16) > 0 && EVP_PKEY_CTX_add1_hkdf_info(c, (const uint8_t *)label, (int)strlen(label)) > 0 && EVP_PKEY_derive(c, out, &length) > 0;
    EVP_PKEY_CTX_free(c);
    return ok;
}

/* Opens the request that was posted, says what it is, and seals an answer; the status. */
static int oblivious(Relay *r, Tunnel *t)
{
    const uint8_t *in = t->in;
    if (t->inLength < 7 + 32 + 16) return 400;
    uint8_t info[22 + 7], plain[8192], secret[16];
    size_t length = sizeof plain;
    memcpy(info, "message/bhttp request", 22);
    memcpy(info + 22, in, 7);
    OSSL_HPKE_CTX *c = OSSL_HPKE_CTX_new(OSSL_HPKE_MODE_BASE, suite, OSSL_HPKE_ROLE_RECEIVER, NULL, NULL);
    if (OSSL_HPKE_decap(c, in + 7, 32, r->gatewaySecret, info, sizeof info) != 1 || OSSL_HPKE_open(c, plain, &length, NULL, 0, in + 39, t->inLength - 39) != 1) {
        OSSL_HPKE_CTX_free(c);
        say(r, "a request nobody can open");
        return 400;
    }
    /* method, scheme, authority and path; the fields that are the test's; the content; nothing but zeros after it */
    char text[4000] = "";
    const uint8_t *p = plain + 1, *end = plain + length, *s;
    size_t n0, at = 0;
#define STRING() (read_varint(p, (size_t)(end - p), &size) ? (n0 = read_varint(p, (size_t)(end - p), &size), s = p + n0, p = s + size, p <= end) : 0)
    uint64_t size = 0;
    int whole = length && plain[0] == 0;
    for (int i = 0; i < 4 && (whole = whole && STRING()); ++i) at += (size_t)snprintf(text + at, sizeof text - at, "%.*s ", (int)size, s);
    if ((whole = whole && STRING())) {
        const uint8_t *after = p, *last = end;
        for (p = s, end = after; p < after && (whole = whole && STRING());) {
            int ours = size > 2 && !memcmp(s, "x-", 2);
            if (ours) at += (size_t)snprintf(text + at, sizeof text - at, "%.*s=", (int)size, s);
            if ((whole = whole && STRING()) && ours) at += (size_t)snprintf(text + at, sizeof text - at, "%.*s ", (int)size, s);
        }
        p = after, end = last;
    }
    if ((whole = whole && STRING())) at += (size_t)snprintf(text + at, sizeof text - at, "'%.*s'", (int)size, s);
    for (; whole && p < end; ++p) whole = !*p;
    if (!whole) at += (size_t)snprintf(text + at, sizeof text - at, " and something else");
    say(r, "opened %.*s, header %02x%02x%02x%02x%02x%02x%02x", (int)at, text, in[0], in[1], in[2], in[3], in[4], in[5], in[6]);
    OSSL_HPKE_export(c, secret, sizeof secret, (const uint8_t *)"message/bhttp response", 22);
    OSSL_HPKE_CTX_free(c);
    /* known length; 201; x-answer: yes; 6 bytes; no trailers */
    static const uint8_t answer[] = "\x01\x40\xc9\x0d\x08x-answer\x03yes\x06" "secret";
    uint8_t salt[48], key[16], nonce[12], sealed[16 + sizeof answer + 16];
    int n = 0, m = 0;
    memcpy(salt, in + 7, 32);
    arc4random_buf(salt + 32, 16);
    memcpy(sealed, salt + 32, 16);
    if (!expand(salt, 48, secret, "key", key, 16) || !expand(salt, 48, secret, "nonce", nonce, 12)) return 500;
    EVP_CIPHER_CTX *e = EVP_CIPHER_CTX_new();
    EVP_EncryptInit_ex(e, EVP_aes_128_gcm(), NULL, key, nonce);
    EVP_EncryptUpdate(e, sealed + 16, &n, answer, sizeof answer);
    EVP_EncryptFinal_ex(e, sealed + 16 + n, &m);
    EVP_CIPHER_CTX_ctrl(e, EVP_CTRL_GCM_GET_TAG, 16, sealed + 16 + n);
    EVP_CIPHER_CTX_free(e);
    if (r->spoils == 1) sealed[20] ^= 1;
    tunnel_out(t, sealed, r->spoils == 2 ? 20 : sizeof sealed);
    return 200;
}

static void tunnel_end(Relay *r, Tunnel *t, const char *version)
{
    if (t->finished) return;
    t->finished = 1;
    say(r, "%s: the client ended it", version);
    if (t->fd >= 0 && !t->udp) shutdown(t->fd, SHUT_WR);
}

static void tunnel_free(Tunnel **list, Tunnel *t)
{
    for (Tunnel **at = list; *at; at = &(*at)->next) {
        if (*at == t) {
            *at = t->next;
            break;
        }
    }
    if (t->fd >= 0) close(t->fd);
    free(t->out);
    free(t->in);
    free(t);
}

static Tunnel *tunnel_new(Tunnel **list, int64_t id)
{
    Tunnel *t = calloc(1, sizeof *t);
    t->id = id;
    t->fd = -1;
    t->next = *list;
    return *list = t;
}

static const char *status_text(int status, char buffer[8])
{
    snprintf(buffer, 8, "%d", status);
    return buffer;
}

/* --- HTTP/2 --- */

typedef struct {
    Relay *relay;
    int fd;
    SSL *ssl;
    nghttp2_session *session;
    Tunnel *tunnels;
} Conn2;

static nghttp2_ssize write2(nghttp2_session *session, const uint8_t *data, size_t length, int flags, void *user)
{
    int n = SSL_write(((Conn2 *)user)->ssl, data, (int)length);
    return n > 0 ? n : NGHTTP2_ERR_CALLBACK_FAILURE;
}
static nghttp2_ssize body2(nghttp2_session *session, int32_t id, uint8_t *buffer, size_t length, uint32_t *flags, nghttp2_data_source *source, void *user)
{
    Tunnel *t = source->ptr;
    size_t n = t->outLength < length ? t->outLength : length;
    if (!n && !t->ended) return NGHTTP2_ERR_DEFERRED;
    memcpy(buffer, t->out, n);
    t->outLength -= n;
    memmove(t->out, t->out + n, t->outLength);
    if (!t->outLength && t->ended) *flags |= NGHTTP2_DATA_FLAG_EOF;
    return (nghttp2_ssize)n;
}
static int begin2(nghttp2_session *session, const nghttp2_frame *frame, void *user)
{
    if (frame->hd.type == NGHTTP2_HEADERS && frame->headers.cat == NGHTTP2_HCAT_REQUEST)
        nghttp2_session_set_stream_user_data(session, frame->hd.stream_id, tunnel_new(&((Conn2 *)user)->tunnels, frame->hd.stream_id));
    return 0;
}
static int header2(nghttp2_session *session, const nghttp2_frame *frame, const uint8_t *name, size_t nameLength, const uint8_t *value, size_t valueLength,
                   uint8_t flags, void *user)
{
    Tunnel *t = nghttp2_session_get_stream_user_data(session, frame->hd.stream_id);
    if (t) tunnel_header(t, (const char *)name, (const char *)value);
    return 0;
}
#define NV2(n, v) (nghttp2_nv){(uint8_t *)(n), (uint8_t *)(v), strlen(n), strlen(v), NGHTTP2_NV_FLAG_NONE}
static void answer2(Conn2 *c, nghttp2_session *session, Tunnel *t, int status)
{
    char text[8];
    int posted = !strcmp(t->method, "POST"), count = 1;
    nghttp2_nv nv[3] = {NV2(":status", status_text(status, text))};
    if (status == 407) nv[count++] = NV2("proxy-authenticate", "Basic realm=\"test\"");
    else if (status == 200 && t->udp) nv[count++] = NV2("capsule-protocol", "?1");
    else if (status == 200 && posted) nv[count++] = NV2("content-type", c->relay->spoils == 3 ? "text/plain" : "message/ohttp-res");
    nghttp2_data_provider2 body = {{.ptr = t}, body2};
    nghttp2_submit_response2(session, (int32_t)t->id, nv, (size_t)count, status == 200 ? &body : NULL);
}
static int frame2(nghttp2_session *session, const nghttp2_frame *frame, void *user)
{
    Conn2 *c = user;
    Tunnel *t = nghttp2_session_get_stream_user_data(session, frame->hd.stream_id);
    if (!t) return 0;
    if (frame->hd.type == NGHTTP2_HEADERS && !t->answered) {
        t->answered = 1;
        int status = tunnel_open(c->relay, t, "h2");
        if (status > 0) answer2(c, session, t, status);
        if (!status) {
            nghttp2_submit_rst_stream(session, 0, frame->hd.stream_id, NGHTTP2_REFUSED_STREAM);
            return 0;
        }
    }
    if ((frame->hd.type == NGHTTP2_HEADERS || frame->hd.type == NGHTTP2_DATA) && frame->hd.flags & NGHTTP2_FLAG_END_STREAM && !strcmp(t->method, "POST") && !t->finished) {
        t->finished = t->ended = 1;
        answer2(c, session, t, c->relay->status == 200 ? oblivious(c->relay, t) : c->relay->status);
    } else if ((frame->hd.type == NGHTTP2_HEADERS || frame->hd.type == NGHTTP2_DATA) && frame->hd.flags & NGHTTP2_FLAG_END_STREAM && t->fd >= 0) {
        tunnel_end(c->relay, t, "h2");
    }
    return 0;
}
static int data2(nghttp2_session *session, uint8_t flags, int32_t id, const uint8_t *bytes, size_t length, void *user)
{
    Tunnel *t = nghttp2_session_get_stream_user_data(session, id);
    if (t) tunnel_write(((Conn2 *)user)->relay, t, bytes, length);
    return 0;
}
static int closed2(nghttp2_session *session, int32_t id, uint32_t code, void *user)
{
    Conn2 *c = user;
    Tunnel *t = nghttp2_session_get_stream_user_data(session, id);
    if (t && code && c->relay->status) say(c->relay, "h2: the client reset it");
    if (t) tunnel_free(&c->tunnels, t);
    return 0;
}

static void *serve2(void *argument)
{
    Conn2 *c = argument;
    Relay *r = c->relay;
    c->ssl = SSL_new(r->ssl2);
    BIO *bio = BIO_new_fd(c->fd, BIO_NOCLOSE);
    SSL_set_bio(c->ssl, bio, bio);
    if (SSL_accept(c->ssl) != 1) {
        say(r, "h2: no TLS");
        goto out;
    }
    const unsigned char *protocol = NULL;
    unsigned int protocolLength = 0;
    SSL_get0_alpn_selected(c->ssl, &protocol, &protocolLength);
    const char *name = SSL_get_servername(c->ssl, TLSEXT_NAMETYPE_host_name);
    say(r, "h2 connection, protocol %.*s, name %s", (int)protocolLength, protocol, name ? name : "none");
    nghttp2_session_callbacks *callbacks;
    nghttp2_session_callbacks_new(&callbacks);
    nghttp2_session_callbacks_set_send_callback2(callbacks, write2);
    nghttp2_session_callbacks_set_on_begin_headers_callback(callbacks, begin2);
    nghttp2_session_callbacks_set_on_header_callback(callbacks, header2);
    nghttp2_session_callbacks_set_on_data_chunk_recv_callback(callbacks, data2);
    nghttp2_session_callbacks_set_on_frame_recv_callback(callbacks, frame2);
    nghttp2_session_callbacks_set_on_stream_close_callback(callbacks, closed2);
    nghttp2_session_server_new(&c->session, callbacks, c);
    nghttp2_session_callbacks_del(callbacks);
    nghttp2_settings_entry settings[] = {{NGHTTP2_SETTINGS_MAX_CONCURRENT_STREAMS, 100}, {NGHTTP2_SETTINGS_ENABLE_CONNECT_PROTOCOL, 1}};
    nghttp2_submit_settings(c->session, NGHTTP2_FLAG_NONE, settings, r->noUDP ? 1 : 2);
    for (;;) {
        if (nghttp2_session_send(c->session) || !(nghttp2_session_want_read(c->session) || nghttp2_session_want_write(c->session))) break;
        struct pollfd fds[128] = {{.fd = c->fd, .events = POLLIN}};
        Tunnel *of[128];
        int count = 1;
        for (Tunnel *t = c->tunnels; t && count < 128; t = t->next)
            if (t->fd >= 0 && !t->ended && t->outLength < 1 << 20) of[count] = t, fds[count++] = (struct pollfd){.fd = t->fd, .events = POLLIN};
        if (!SSL_pending(c->ssl)) poll(fds, (nfds_t)count, 1000);
        for (int i = 1; i < count; ++i)
            if (fds[i].revents && tunnel_read(of[i], NULL, NULL)) nghttp2_session_resume_data(c->session, (int32_t)of[i]->id);
        if (fds[0].revents || SSL_pending(c->ssl)) {
            uint8_t buffer[16384];
            int n = SSL_read(c->ssl, buffer, sizeof buffer);
            if (n <= 0 || nghttp2_session_mem_recv2(c->session, buffer, (size_t)n) < 0) break;
        }
    }
    nghttp2_session_del(c->session);
    while (c->tunnels) tunnel_free(&c->tunnels, c->tunnels);
out:
    SSL_free(c->ssl);
    close(c->fd);
    free(c);
    return NULL;
}

static void *listen2(void *argument)
{
    Relay *r = argument;
    for (;;) {
        int fd = accept(r->tcp, NULL, NULL);
        if (fd < 0) {
            if (errno == EINTR || errno == ECONNABORTED) continue;
            return NULL;
        }
        if (r->noH2) {
            close(fd);
            continue;
        }
        Conn2 *c = calloc(1, sizeof *c);
        c->relay = r;
        c->fd = fd;
        pthread_t thread;
        pthread_create(&thread, NULL, serve2, c);
        pthread_detach(thread);
    }
}

/* --- HTTP/3 --- */

typedef struct Conn3 {
    ngtcp2_crypto_conn_ref reference;
    Relay *relay;
    ngtcp2_conn *quic;
    ngtcp2_crypto_ossl_ctx *tls;
    SSL *ssl;
    nghttp3_conn *http;
    struct sockaddr_in remote;
    ngtcp2_cid ids[32];
    int idCount, over;
    Tunnel *tunnels;
    struct { uint8_t bytes[1500]; size_t length; } waiting[64]; /* datagrams for the client */
    int waitingCount;
    struct Conn3 *next;
} Conn3;

static uint64_t now(void) { return clock_gettime_nsec_np(CLOCK_UPTIME_RAW); }
#define NV3(n, v) (nghttp3_nv){(const uint8_t *)(n), (const uint8_t *)(v), strlen(n), strlen(v), NGHTTP3_NV_FLAG_NONE}

static Tunnel *tunnel3(Conn3 *c, int64_t id)
{
    for (Tunnel *t = c->tunnels; t; t = t->next)
        if (t->id == id) return t;
    return NULL;
}

/* nghttp3 keeps what it's given until it's acknowledged: each piece is a block of its own, never freed (a test). */
static nghttp3_ssize body3(nghttp3_conn *http, int64_t id, nghttp3_vec *vec, size_t count, uint32_t *flags, void *user, void *streamUser)
{
    Tunnel *t = tunnel3(user, id);
    if (!t) return NGHTTP3_ERR_CALLBACK_FAILURE;
    if (!t->outLength && !t->ended) return NGHTTP3_ERR_WOULDBLOCK;
    size_t length = t->outLength;
    vec[0] = (nghttp3_vec){t->out, length};
    t->out = NULL;
    t->outLength = 0;
    if (t->ended) *flags |= NGHTTP3_DATA_FLAG_EOF;
    return length ? 1 : 0;
}
static int begin3(nghttp3_conn *http, int64_t id, void *user, void *streamUser)
{
    tunnel_new(&((Conn3 *)user)->tunnels, id);
    return 0;
}
static int header3(nghttp3_conn *http, int64_t id, int32_t token, nghttp3_rcbuf *name, nghttp3_rcbuf *value, uint8_t flags, void *user, void *streamUser)
{
    Tunnel *t = tunnel3(user, id);
    nghttp3_vec n = nghttp3_rcbuf_get_buf(name), v = nghttp3_rcbuf_get_buf(value);
    char a[128], b[1024];
    snprintf(a, sizeof a, "%.*s", (int)n.len, n.base);
    snprintf(b, sizeof b, "%.*s", (int)v.len, v.base);
    if (t) tunnel_header(t, a, b);
    return 0;
}
static void answer3(Conn3 *c, Tunnel *t, int status)
{
    char text[8];
    int posted = !strcmp(t->method, "POST"), count = 1;
    nghttp3_nv nv[3] = {NV3(":status", status_text(status, text))};
    if (status == 407) nv[count++] = NV3("proxy-authenticate", "Basic realm=\"test\"");
    else if (status == 200 && t->udp) nv[count++] = NV3("capsule-protocol", "?1");
    else if (status == 200 && posted) nv[count++] = NV3("content-type", c->relay->spoils == 3 ? "text/plain" : "message/ohttp-res");
    nghttp3_data_reader body = {body3};
    nghttp3_conn_submit_response(c->http, t->id, nv, (size_t)count, status == 200 ? &body : NULL);
}
static int headers3(nghttp3_conn *http, int64_t id, int fin, void *user, void *streamUser)
{
    Conn3 *c = user;
    Tunnel *t = tunnel3(c, id);
    if (!t || t->answered) return 0;
    t->answered = 1;
    int status = tunnel_open(c->relay, t, "h3");
    if (!status) {
        ngtcp2_conn_shutdown_stream(c->quic, 0, id, NGHTTP3_H3_REQUEST_REJECTED);
        return 0;
    }
    if (status > 0) answer3(c, t, status);
    return 0;
}
static int data3(nghttp3_conn *http, int64_t id, const uint8_t *bytes, size_t length, void *user, void *streamUser)
{
    Conn3 *c = user;
    Tunnel *t = tunnel3(c, id);
    if (t) tunnel_write(c->relay, t, bytes, length);
    ngtcp2_conn_extend_max_stream_offset(c->quic, id, length);
    ngtcp2_conn_extend_max_offset(c->quic, length);
    return 0;
}
static int end3(nghttp3_conn *http, int64_t id, void *user, void *streamUser)
{
    Conn3 *c = user;
    Tunnel *t = tunnel3(c, id);
    if (t && !strcmp(t->method, "POST") && !t->finished) {
        t->finished = t->ended = 1;
        answer3(c, t, c->relay->status == 200 ? oblivious(c->relay, t) : c->relay->status);
    } else if (t && t->fd >= 0) {
        tunnel_end(c->relay, t, "h3");
    }
    return 0;
}
static int stop3(nghttp3_conn *http, int64_t id, uint64_t code, void *user, void *streamUser)
{
    ngtcp2_conn_shutdown_stream_read(((Conn3 *)user)->quic, 0, id, code);
    return 0;
}
static int reset3(nghttp3_conn *http, int64_t id, uint64_t code, void *user, void *streamUser)
{
    ngtcp2_conn_shutdown_stream_write(((Conn3 *)user)->quic, 0, id, code);
    return 0;
}
static int closed3(nghttp3_conn *http, int64_t id, uint64_t code, void *user, void *streamUser)
{
    Conn3 *c = user;
    Tunnel *t = tunnel3(c, id);
    if (t && code != NGHTTP3_H3_NO_ERROR && c->relay->status) say(c->relay, "h3: the client reset it");
    if (t) tunnel_free(&c->tunnels, t);
    return 0;
}
static void random3(uint8_t *out, size_t length) { arc4random_buf(out, length); }

static int start3(Conn3 *c)
{
    static const nghttp3_callbacks callbacks = {.begin_headers = begin3, .recv_header = header3, .end_headers = headers3, .recv_data = data3, .end_stream = end3,
                                                .stop_sending = stop3, .reset_stream = reset3, .stream_close = closed3, .rand = random3};
    nghttp3_settings settings;
    nghttp3_settings_default(&settings);
    settings.enable_connect_protocol = settings.h3_datagram = !c->relay->noUDP;
    int64_t control, encoder, decoder;
    if (nghttp3_conn_server_new(&c->http, &callbacks, &settings, NULL, c)) return -1;
    nghttp3_conn_set_max_client_streams_bidi(c->http, 100);
    return ngtcp2_conn_open_uni_stream(c->quic, &control, NULL) || ngtcp2_conn_open_uni_stream(c->quic, &encoder, NULL) ||
                   ngtcp2_conn_open_uni_stream(c->quic, &decoder, NULL) || nghttp3_conn_bind_control_stream(c->http, control) ||
                   nghttp3_conn_bind_qpack_streams(c->http, encoder, decoder)
               ? -1 : 0;
}

static ngtcp2_conn *conn_of(ngtcp2_crypto_conn_ref *reference) { return ((Conn3 *)reference->user_data)->quic; }
static void add_id(Conn3 *c, const ngtcp2_cid *id)
{
    if (c->idCount < 32) c->ids[c->idCount++] = *id;
}
static int handshake3(ngtcp2_conn *quic, void *user)
{
    Conn3 *c = user;
    const unsigned char *protocol = NULL;
    unsigned int length = 0;
    SSL_get0_alpn_selected(c->ssl, &protocol, &length);
    const char *name = SSL_get_servername(c->ssl, TLSEXT_NAMETYPE_host_name);
    say(c->relay, "h3 connection, protocol %.*s, name %s", (int)length, protocol, name ? name : "none");
    return start3(c) ? NGTCP2_ERR_CALLBACK_FAILURE : 0;
}
static int stream3(ngtcp2_conn *quic, uint32_t flags, int64_t id, uint64_t offset, const uint8_t *data, size_t length, void *user, void *streamUser)
{
    Conn3 *c = user;
    if (!c->http) return NGTCP2_ERR_CALLBACK_FAILURE;
    nghttp3_ssize n = nghttp3_conn_read_stream2(c->http, id, data, length, (flags & NGTCP2_STREAM_DATA_FLAG_FIN) != 0, now());
    if (n < 0) return NGTCP2_ERR_CALLBACK_FAILURE;
    ngtcp2_conn_extend_max_stream_offset(quic, id, (uint64_t)n);
    ngtcp2_conn_extend_max_offset(quic, (uint64_t)n);
    return 0;
}
static int acked3(ngtcp2_conn *quic, int64_t id, uint64_t offset, uint64_t length, void *user, void *streamUser)
{
    Conn3 *c = user;
    return c->http && nghttp3_conn_add_ack_offset(c->http, id, length) ? NGTCP2_ERR_CALLBACK_FAILURE : 0;
}
static int over3(ngtcp2_conn *quic, uint32_t flags, int64_t id, uint64_t code, void *user, void *streamUser)
{
    Conn3 *c = user;
    if (ngtcp2_is_bidi_stream(id)) ngtcp2_conn_extend_max_streams_bidi(quic, 1);
    if (c->http) nghttp3_conn_close_stream(c->http, id, flags & NGTCP2_STREAM_CLOSE_FLAG_APP_ERROR_CODE_SET ? code : NGHTTP3_H3_NO_ERROR);
    return 0;
}
static int aborted3(ngtcp2_conn *quic, int64_t id, uint64_t size, uint64_t code, void *user, void *streamUser)
{
    Conn3 *c = user;
    return c->http && nghttp3_conn_shutdown_stream_read(c->http, id) ? NGTCP2_ERR_CALLBACK_FAILURE : 0;
}
static int more3(ngtcp2_conn *quic, int64_t id, uint64_t most, void *user, void *streamUser)
{
    Conn3 *c = user;
    return c->http && nghttp3_conn_unblock_stream(c->http, id) ? NGTCP2_ERR_CALLBACK_FAILURE : 0;
}
static int datagram3(ngtcp2_conn *quic, uint32_t flags, const uint8_t *data, size_t length, void *user)
{
    Conn3 *c = user;
    uint64_t quarter, context;
    size_t a = read_varint(data, length, &quarter), b = a ? read_varint(data + a, length - a, &context) : 0;
    Tunnel *t = b ? tunnel3(c, (int64_t)quarter * 4) : NULL;
    if (t && t->fd >= 0 && t->udp && context == 0) send(t->fd, data + a + b, length - a - b, 0);
    return 0;
}
static int send_datagram3(void *user, Tunnel *t, const uint8_t *bytes, size_t length)
{
    Conn3 *c = user;
    /* (one that's too long for a packet goes in the stream) */
    if (c->waitingCount == 64 || length + 48 > ngtcp2_conn_get_path_max_tx_udp_payload_size2(c->quic)) return 0;
    uint8_t *out = c->waiting[c->waitingCount].bytes;
    size_t at = varint(out, (uint64_t)t->id / 4);
    out[at++] = 0;
    memcpy(out + at, bytes, length);
    c->waiting[c->waitingCount++].length = at + length;
    return 1;
}
static void random_quic(uint8_t *out, size_t length, const ngtcp2_rand_ctx *unused) { arc4random_buf(out, length); }
static int new_id(ngtcp2_conn *quic, ngtcp2_cid *id, ngtcp2_stateless_reset_token *token, size_t length, void *user)
{
    Conn3 *c = user;
    id->datalen = length;
    arc4random_buf(id->data, length);
    if (ngtcp2_crypto_generate_stateless_reset_token(token->data, c->relay->secret, sizeof c->relay->secret, id)) return NGTCP2_ERR_CALLBACK_FAILURE;
    add_id(c, id);
    return 0;
}
static const ngtcp2_callbacks quicCallbacks = {
    .recv_client_initial = ngtcp2_crypto_recv_client_initial_cb, .recv_crypto_data = ngtcp2_crypto_recv_crypto_data_cb,
    .handshake_completed = handshake3, .encrypt = ngtcp2_crypto_encrypt_cb, .decrypt = ngtcp2_crypto_decrypt_cb,
    .hp_mask = ngtcp2_crypto_hp_mask_cb, .recv_stream_data = stream3, .acked_stream_data_offset = acked3, .stream_close = over3,
    .stream_reset = aborted3, .rand = random_quic, .get_new_connection_id2 = new_id, .update_key = ngtcp2_crypto_update_key_cb,
    .extend_max_stream_data = more3, .delete_crypto_aead_ctx = ngtcp2_crypto_delete_crypto_aead_ctx_cb, .recv_datagram = datagram3,
    .delete_crypto_cipher_ctx = ngtcp2_crypto_delete_crypto_cipher_ctx_cb, .version_negotiation = ngtcp2_crypto_version_negotiation_cb,
    .get_path_challenge_data2 = ngtcp2_crypto_get_path_challenge_data2_cb};

static void free3(Conn3 *c)
{
    while (c->tunnels) tunnel_free(&c->tunnels, c->tunnels);
    if (c->http) nghttp3_conn_del(c->http);
    SSL_set_app_data(c->ssl, NULL);
    if (c->quic) ngtcp2_conn_del(c->quic);
    ngtcp2_crypto_ossl_ctx_del(c->tls);
    SSL_free(c->ssl);
    free(c);
}

static ngtcp2_path path3(Conn3 *c)
{
    return (ngtcp2_path){{(struct sockaddr *)&c->relay->here, sizeof c->relay->here}, {(struct sockaddr *)&c->remote, sizeof c->remote}, NULL};
}

static Conn3 *new3(Relay *r, const uint8_t *packet, size_t length, const struct sockaddr_in *remote)
{
    ngtcp2_pkt_hd hd;
    if (ngtcp2_accept(&hd, packet, length)) return NULL;
    Conn3 *c = calloc(1, sizeof *c);
    c->relay = r;
    c->remote = *remote;
    c->reference = (ngtcp2_crypto_conn_ref){conn_of, c};
    c->ssl = SSL_new(r->ssl3);
    ngtcp2_crypto_ossl_ctx_new(&c->tls, c->ssl);
    ngtcp2_crypto_ossl_configure_server_session(c->ssl);
    SSL_set_app_data(c->ssl, &c->reference);
    SSL_set_accept_state(c->ssl);
    ngtcp2_settings settings;
    ngtcp2_transport_params params;
    ngtcp2_settings_default(&settings);
    settings.initial_ts = now();
    settings.max_tx_udp_payload_size = 1452;
    ngtcp2_transport_params_default(&params);
    params.original_dcid = hd.dcid;
    params.original_dcid_present = 1;
    params.initial_max_data = 1 << 20;
    params.initial_max_stream_data_bidi_remote = params.initial_max_stream_data_uni = 1 << 18;
    params.initial_max_streams_bidi = 100;
    params.initial_max_streams_uni = 10;
    params.max_idle_timeout = 30 * NGTCP2_SECONDS;
    params.max_datagram_frame_size = 65535;
    ngtcp2_cid ours = {.datalen = 16};
    arc4random_buf(ours.data, ours.datalen);
    ngtcp2_path path = path3(c);
    if (ngtcp2_conn_server_new(&c->quic, &hd.scid, &ours, &path, hd.version, &quicCallbacks, &settings, &params, NULL, c)) {
        free3(c);
        return NULL;
    }
    ngtcp2_conn_set_tls_native_handle(c->quic, c->tls);
    add_id(c, &hd.dcid);
    add_id(c, &ours);
    c->next = r->conns;
    return r->conns = c;
}

static void put3(Conn3 *c, const uint8_t *packet, size_t length)
{
    sendto(c->relay->udp, packet, length, 0, (struct sockaddr *)&c->remote, sizeof c->remote);
}
static void quit3(Conn3 *c, uint64_t code)
{
    uint8_t packet[1500];
    ngtcp2_ccerr error;
    ngtcp2_ccerr_default(&error);
    ngtcp2_ccerr_set_application_error(&error, code, NULL, 0);
    if (!ngtcp2_conn_in_closing_period(c->quic) && !ngtcp2_conn_in_draining_period(c->quic)) {
        ngtcp2_ssize n = ngtcp2_conn_write_connection_close(c->quic, NULL, NULL, packet, sizeof packet, &error, now());
        if (n > 0) put3(c, packet, (size_t)n);
    }
    c->over = 1;
}

static void send3(Conn3 *c)
{
    uint8_t packet[1500];
    for (int sent = 0; sent < c->waitingCount;) {
        int taken = 0;
        ngtcp2_vec vec = {c->waiting[sent].bytes, c->waiting[sent].length};
        ngtcp2_ssize n = ngtcp2_conn_writev_datagram(c->quic, NULL, NULL, packet, sizeof packet, &taken, 0, 1, &vec, 1, now());
        if (n > 0) put3(c, packet, (size_t)n);
        if (taken || n < 0) ++sent;
        else if (!n) break;
    }
    c->waitingCount = 0;
    while (!c->over) {
        nghttp3_vec vec[16];
        int64_t id = -1;
        int fin = 0;
        nghttp3_ssize count = 0;
        if (c->http && ngtcp2_conn_get_max_data_left(c->quic) && (count = nghttp3_conn_writev_stream(c->http, &id, &fin, vec, 16)) < 0) {
            quit3(c, NGHTTP3_H3_INTERNAL_ERROR);
            return;
        }
        ngtcp2_ssize taken = -1;
        ngtcp2_ssize n = ngtcp2_conn_writev_stream(c->quic, NULL, NULL, packet, sizeof packet, &taken,
                                                   NGTCP2_WRITE_STREAM_FLAG_MORE | (fin ? NGTCP2_WRITE_STREAM_FLAG_FIN : 0), id, (ngtcp2_vec *)vec, (size_t)count, now());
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
            quit3(c, NGHTTP3_H3_INTERNAL_ERROR);
            return;
        }
        if (!n) break;
        put3(c, packet, (size_t)n);
    }
    ngtcp2_conn_update_pkt_tx_time(c->quic, now());
}

static void receive3(Relay *r, const uint8_t *packet, size_t length, const struct sockaddr_in *remote)
{
    ngtcp2_version_cid ids;
    if (ngtcp2_pkt_decode_version_cid(&ids, packet, length, 16)) return;
    Conn3 *c = r->conns;
    for (; c; c = c->next) {
        int mine = 0;
        for (int i = 0; i < c->idCount && !mine; ++i) mine = c->ids[i].datalen == ids.dcidlen && !memcmp(c->ids[i].data, ids.dcid, ids.dcidlen);
        if (mine) break;
    }
    if (!c && (r->noH3 || !(c = new3(r, packet, length, remote)))) return;
    if (c->over) return;
    ngtcp2_path path = path3(c);
    int error = ngtcp2_conn_read_pkt(c->quic, &path, NULL, packet, length, now());
    if (error == NGTCP2_ERR_DRAINING) c->over = 1;
    else if (error) quit3(c, NGHTTP3_H3_INTERNAL_ERROR);
}

static void *listen3(void *argument)
{
    Relay *r = argument;
    static _Thread_local uint8_t packet[65536];
    for (;;) {
        struct pollfd fds[128] = {{.fd = r->udp, .events = POLLIN}};
        Conn3 *connOf[128];
        Tunnel *of[128];
        int count = 1;
        uint64_t next = UINT64_MAX, time = now();
        for (Conn3 *c = r->conns; c; c = c->next) {
            uint64_t expiry = ngtcp2_conn_get_expiry(c->quic);
            if (expiry < next) next = expiry;
            for (Tunnel *t = c->tunnels; t && count < 128; t = t->next)
                if (t->fd >= 0 && !t->ended && t->outLength < 1 << 20) of[count] = t, connOf[count] = c, fds[count++] = (struct pollfd){.fd = t->fd, .events = POLLIN};
        }
        poll(fds, (nfds_t)count, next == UINT64_MAX ? 1000 : next <= time ? 0 : (int)((next - time) / 1000000 + 1));
        for (int i = 1; i < count; ++i)
            if (fds[i].revents && tunnel_read(of[i], send_datagram3, connOf[i])) nghttp3_conn_resume_stream(connOf[i]->http, of[i]->id);
        for (;;) {
            struct sockaddr_in remote;
            socklen_t size = sizeof remote;
            ssize_t n = recvfrom(r->udp, packet, sizeof packet, MSG_DONTWAIT, (struct sockaddr *)&remote, &size);
            if (n < 0) break;
            receive3(r, packet, (size_t)n, &remote);
        }
        for (Conn3 **at = &r->conns; *at;) {
            Conn3 *c = *at;
            if (!c->over && ngtcp2_conn_get_expiry(c->quic) <= now() && ngtcp2_conn_handle_expiry(c->quic, now())) c->over = 1;
            if (!c->over) send3(c);
            if (c->over) {
                *at = c->next;
                free3(c);
            } else {
                at = &c->next;
            }
        }
    }
    return NULL;
}

/* --- one relay --- */

static int select2(SSL *ssl, const unsigned char **out, unsigned char *outLength, const unsigned char *in, unsigned int inLength, void *arg)
{
    static const unsigned char h2[] = {2, 'h', '2'};
    return SSL_select_next_proto((unsigned char **)out, outLength, h2, sizeof h2, in, inLength) == OPENSSL_NPN_NEGOTIATED ? SSL_TLSEXT_ERR_OK : SSL_TLSEXT_ERR_NOACK;
}
static int select3(SSL *ssl, const unsigned char **out, unsigned char *outLength, const unsigned char *in, unsigned int inLength, void *arg)
{
    static const unsigned char h3[] = {2, 'h', '3'};
    return SSL_select_next_proto((unsigned char **)out, outLength, h3, sizeof h3, in, inLength) == OPENSSL_NPN_NEGOTIATED ? SSL_TLSEXT_ERR_OK : SSL_TLSEXT_ERR_ALERT_FATAL;
}

/* A relay on a port of its own, which stays; NULL if there can't be one. */
Relay *relay_test_start(void (*sayTo)(void *, const char *), void *sayContext)
{
    signal(SIGPIPE, SIG_IGN);
    static pthread_once_t once = PTHREAD_ONCE_INIT;
    pthread_once(&once, (void (*)(void))ngtcp2_crypto_ossl_init);
    Relay *r = calloc(1, sizeof *r);
    r->say = sayTo;
    r->context = sayContext;
    r->status = 200;
    arc4random_buf(r->secret, sizeof r->secret);
    size_t keySize = sizeof r->gatewayKey;
    if (OSSL_HPKE_keygen(suite, r->gatewayKey, &keySize, &r->gatewaySecret, NULL, 0, NULL, NULL) != 1) return NULL;
    unsigned char *key, *certificate;
    int keyLength, certificateLength;
    if (finch_test_make_identity(&key, &keyLength, &certificate, &certificateLength)) return NULL;
    r->ssl2 = SSL_CTX_new(TLS_server_method());
    r->ssl3 = SSL_CTX_new(TLS_server_method());
    SSL_CTX *both[] = {r->ssl2, r->ssl3};
    for (int i = 0; i < 2; ++i)
        if (SSL_CTX_use_certificate_ASN1(both[i], certificateLength, certificate) != 1 || SSL_CTX_use_PrivateKey_ASN1(EVP_PKEY_RSA, both[i], key, keyLength) != 1) return NULL;
    SSL_CTX_set_alpn_select_cb(r->ssl2, select2, NULL);
    SSL_CTX_set_alpn_select_cb(r->ssl3, select3, NULL);
    SSL_CTX_set_min_proto_version(r->ssl3, TLS1_3_VERSION);
    for (int tries = 0; tries < 20; ++tries) {
        r->here = (struct sockaddr_in){.sin_len = sizeof r->here, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
        socklen_t length = sizeof r->here;
        r->tcp = socket(AF_INET, SOCK_STREAM, 0);
        r->udp = socket(AF_INET, SOCK_DGRAM, 0);
        if (!bind(r->tcp, (struct sockaddr *)&r->here, sizeof r->here) && !getsockname(r->tcp, (struct sockaddr *)&r->here, &length) &&
            !bind(r->udp, (struct sockaddr *)&r->here, sizeof r->here) && !listen(r->tcp, 16)) {
            r->port = ntohs(r->here.sin_port);
            pthread_t thread;
            pthread_create(&thread, NULL, listen2, r);
            pthread_detach(thread);
            pthread_create(&thread, NULL, listen3, r);
            pthread_detach(thread);
            return r;
        }
        close(r->tcp);
        close(r->udp);
    }
    return NULL;
}
int relay_test_port(Relay *r) { return r->port; }
/* What it answers: a status (200: it does as asked), or 0 to reset the stream. */
void relay_test_answer(Relay *r, int status) { r->status = status; }
void relay_test_authorization(Relay *r, const char *value) { strlcpy(r->authorization, value, sizeof r->authorization); }
void relay_test_without(Relay *r, int udp, int h3, int h2) { r->noUDP = udp; r->noH3 = h3; r->noH2 = h2; }
/* The gateway's public key (X25519), and what is wrong with its answers. */
const uint8_t *relay_test_gateway_key(Relay *r) { return r->gatewayKey; }
void relay_test_spoil(Relay *r, int how) { r->spoils = how; }
