/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * An HTTP/2 server on the loopback interface for urlsession-http2-test: OpenSSL and nghttp2, a
 * thread per connection, a self-signed certificate for localhost. What a path answers:
 *
 *   /hello       a short text body, with mixed headers
 *   /request     what the server received: method, path, headers (sorted), body
 *   /big         3,000,000 bytes            /empty    204
 *   /hold        nothing until /release comes on the same connection
 *   /redirect    302 to /hello              /missing  404 with a body
 *   /cookies     two Set-Cookie headers     /private  401 (Basic) until authorized
 *   /interim     103, then 200              /trailers a body with trailers
 *   /reset       part of a body, then RST_STREAM      /cut  part of a body, then the socket closes
 *   /short       a Content-Length longer than the body
 *   /refuse      REFUSED_STREAM the first time        /goaway  an answer, then GOAWAY
 *   /silent      nothing, ever               /names    one of each common header
 *   /untyped/N   the Nth of some bodies with no Content-Type
 */
#include <arpa/inet.h>
#include <errno.h>
#include <netinet/in.h>
#include <nghttp2/nghttp2.h>
#include <openssl/evp.h>
#include <openssl/pem.h>
#include <openssl/rsa.h>
#include <openssl/ssl.h>
#include <openssl/x509v3.h>
#include <pthread.h>
#include <signal.h>
#include <stdatomic.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/socket.h>
#include <unistd.h>

typedef struct Stream {
    int32_t id;
    char method[16], path[128], authorization[128];
    char *headers[64];
    int headerCount;
    char *body;
    size_t bodyLength;
    char *out;
    size_t outLength, outAt;
    int trailers, reset, cut;
    struct Stream *next;
} Stream;

typedef struct {
    SSL *ssl;
    int fd, number;
    nghttp2_session *session;
    Stream *held;
    int cut;
} Conn;

static SSL_CTX *context;
static int listener = -1;
static atomic_int connections, refused;
static int offer_h2;
static const char *root_file;
static X509 *test_root; /* with its key, for http2_test_server_leave_out_issuer */
static EVP_PKEY *test_root_key;
static const char *_Atomic altSvc;

static int alpn(SSL *ssl, const unsigned char **out, unsigned char *outLength, const unsigned char *in, unsigned int inLength, void *arg)
{
    static const unsigned char h2[] = {2, 'h', '2'}, h1[] = {8, 'h', 't', 't', 'p', '/', '1', '.', '1'};
    int r = offer_h2 ? SSL_select_next_proto((unsigned char **)out, outLength, h2, sizeof h2, in, inLength)
                     : SSL_select_next_proto((unsigned char **)out, outLength, h1, sizeof h1, in, inLength);
    return r == OPENSSL_NPN_NEGOTIATED ? SSL_TLSEXT_ERR_OK : SSL_TLSEXT_ERR_NOACK;
}

static nghttp2_ssize send_data(nghttp2_session *session, const uint8_t *data, size_t length, int flags, void *user)
{
    Conn *c = user;
    int n = SSL_write(c->ssl, data, (int)length);
    return n > 0 ? n : NGHTTP2_ERR_CALLBACK_FAILURE;
}

#define NV(n, v) (nghttp2_nv){(uint8_t *)(n), (uint8_t *)(v), strlen(n), strlen(v), NGHTTP2_NV_FLAG_NONE}

static nghttp2_ssize read_body(nghttp2_session *session, int32_t id, uint8_t *buf, size_t length, uint32_t *flags,
                               nghttp2_data_source *source, void *user)
{
    Stream *s = source->ptr;
    size_t left = s->outLength - s->outAt, n = left < length ? left : length;
    if (!left && (s->reset || s->cut)) {
        if (s->cut) ((Conn *)user)->cut = 1;
        if (s->reset) nghttp2_submit_rst_stream(session, NGHTTP2_FLAG_NONE, id, NGHTTP2_INTERNAL_ERROR);
        return NGHTTP2_ERR_DEFERRED;
    }
    memcpy(buf, s->out + s->outAt, n);
    s->outAt += n;
    if (s->outAt == s->outLength && !s->reset && !s->cut) {
        *flags |= NGHTTP2_DATA_FLAG_EOF;
        if (s->trailers) {
            *flags |= NGHTTP2_DATA_FLAG_NO_END_STREAM;
            nghttp2_nv nv[] = {NV("x-checksum", "abc123")};
            nghttp2_submit_trailer(session, id, nv, 1);
        }
    }
    return (nghttp2_ssize)n;
}

static void respond(Conn *c, Stream *s, const char *status, const char *text, size_t length, const nghttp2_nv *more, int moreCount)
{
    nghttp2_nv nv[16];
    int n = 0;
    char number[16], stream[16];
    snprintf(number, sizeof number, "%d", c->number);
    snprintf(stream, sizeof stream, "%d", s->id);
    nv[n++] = NV(":status", status);
    nv[n++] = NV("x-connection", number);
    nv[n++] = NV("x-stream", stream);
    for (int i = 0; i < moreCount; ++i) nv[n++] = more[i];
    if (altSvc) nv[n++] = NV("alt-svc", altSvc);
    s->out = malloc(length + 1);
    memcpy(s->out, text, length);
    s->outLength = length;
    nghttp2_data_provider2 body = {{.ptr = s}, read_body};
    nghttp2_submit_response2(c->session, s->id, nv, (size_t)n, length && strcmp(s->method, "HEAD") ? &body : NULL);
}

static const char *const names[] = {
        "accept", "accept-charset", "accept-encoding", "accept-language", "accept-ranges", "access-control-allow-origin",
        "access-control-allow-credentials", "access-control-allow-headers", "access-control-allow-methods", "access-control-expose-headers", "access-control-max-age", "age",
        "allow", "alt-svc", "authentication-info", "authorization", "cache-control", "content-base",
        "content-disposition", "content-language", "content-location", "content-md5", "content-script-type", "content-security-policy",
        "content-style-type", "content-transfer-encoding", "content-type", "cookie", "date", "default-style",
        "dnt", "etag", "expect", "expires", "from", "if-match",
        "if-modified-since", "if-none-match", "if-range", "if-unmodified-since", "last-modified", "link",
        "location", "max-forwards", "mime-version", "nel", "origin", "p3p",
        "pics-label", "pragma", "priority", "proxy-authenticate", "proxy-authorization", "public",
        "range", "referer", "refresh", "referrer-policy", "report-to", "retry-after",
        "sec-fetch-dest", "server", "set-cookie2", "strict-transport-security", "timing-allow-origin", "title",
        "trailer", "upgrade-insecure-requests", "user-agent", "vary", "via", "warning",
        "www-authenticate", "x-cache", "x-content-type-options", "x-dns-prefetch-control", "x-frame-options", "x-powered-by",
        "x-xss-protection", "x-served-by", "x-requested-with", "x-forwarded-for", "x-ua-compatible", "x-robots-tag"};
enum { NAMES = sizeof names / sizeof *names };

static int compare(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }

static void answer(Conn *c, Stream *s)
{
    const char *p = s->path;
    nghttp2_nv text = NV("content-type", "text/plain; charset=utf-8");
#define SAY(status, body, ...)                                                            \
    do {                                                                                   \
        nghttp2_nv more[] = {__VA_ARGS__};                                                 \
        respond(c, s, status, body, strlen(body), more, (int)(sizeof more / sizeof *more)); \
    } while (0)
    if (!strncmp(p, "/hello", 6)) {
        SAY("200", "hello over http/2\n", text, NV("content-length", "18"), NV("x-custom-header", "One"), NV("etag", "\"v1\""),
            NV("x-custom-header", "two"), NV("www-thing", "3"));
    } else if (!strncmp(p, "/request", 8)) {
        size_t size = 8192 + s->bodyLength, at;
        char *out = malloc(size);
        qsort(s->headers, (size_t)s->headerCount, sizeof *s->headers, compare);
        at = (size_t)snprintf(out, size, "%s %s\n", s->method, s->path);
        for (int i = 0; i < s->headerCount; ++i) at += (size_t)snprintf(out + at, size - at, "%s\n", s->headers[i]);
        at += (size_t)snprintf(out + at, size - at, "body %zu: %.*s\n", s->bodyLength, (int)(s->bodyLength < 100 ? s->bodyLength : 100),
                               s->body ? s->body : "");
        respond(c, s, "200", out, at, &text, 1);
        free(out);
    } else if (!strcmp(p, "/big")) {
        size_t n = 3000000;
        char *out = malloc(n);
        for (size_t i = 0; i < n; ++i) out[i] = (char)('a' + i * 7 % 26);
        nghttp2_nv more[] = {NV("content-type", "application/octet-stream"), NV("content-length", "3000000"), NV("etag", "\"big\"")};
        respond(c, s, "200", out, n, more, 3);
        free(out);
    } else if (!strcmp(p, "/names")) {
        nghttp2_nv nv[NAMES + 1] = {NV(":status", "200")};
        for (int i = 0; i < NAMES; ++i) nv[i + 1] = NV(names[i], !strcmp(names[i], "content-type") ? "text/plain" : "v");
        nghttp2_submit_response2(c->session, s->id, nv, NAMES + 1, NULL);
    } else if (!strncmp(p, "/untyped/", 9)) {
        static const struct { const char *bytes; size_t length; } bodies[] = {
#define BODY(s) {s, sizeof s - 1}
            BODY("plain text\n"), BODY("<html><body>hi</body></html>"), BODY("<!DOCTYPE html>\n<title>x</title>"),
            BODY("\x89PNG\r\n\x1a\n\0\0\0\rIHDR"), BODY("GIF89a\1\0\1\0"), BODY("\xff\xd8\xff\xe0\0\x10JFIF\0"),
            BODY("%PDF-1.4\n"), BODY("{\"a\": 1}"), BODY("<?xml version=\"1.0\"?><a/>"), BODY("\0\1\2\3\4\5"),
            BODY("PK\3\4\24\0\0\0"), BODY("\xef\xbb\xbfwith a BOM"), BODY("caf\xc3\xa9"), BODY("caf\xe9 latin"), BODY("\x1b[1mansi"),
            BODY("  <html>"), BODY("<b>bold</b>"), BODY("BM\x36\0\0\0"), BODY("II*\0"), BODY("RIFF\4\0\0\0WEBPVP8 "),
            BODY("\x1f\x8b\x08\0"), BODY("%!PS-Adobe-3.0"), BODY("<svg xmlns='http://www.w3.org/2000/svg'/>"), BODY("#!/bin/sh\n"),
            BODY("{\\rtf1 a}"), BODY("ID3\3\0"), BODY("\0\0\0\x18" "ftypmp42"), BODY("\xfe\xff\0a\0b"),
        };
        size_t which = (size_t)atoi(p + 9);
        respond(c, s, "200", bodies[which].bytes, bodies[which].length, NULL, 0);
    } else if (!strcmp(p, "/empty")) {
        respond(c, s, "204", "", 0, NULL, 0);
    } else if (!strcmp(p, "/hold")) {
        s->next = c->held;
        c->held = s;
    } else if (!strcmp(p, "/release")) {
        for (Stream *h = c->held; h; h = h->next) respond(c, h, "200", "held\n", 5, &text, 1);
        c->held = NULL;
        SAY("200", "released\n", text);
    } else if (!strcmp(p, "/redirect")) {
        SAY("302", "moved\n", text, NV("location", "/hello?from=redirect"));
    } else if (!strcmp(p, "/cookies")) {
        SAY("200", "cookies\n", text, NV("set-cookie", "a=1; Path=/"), NV("set-cookie", "b=2; Path=/; Secure"));
    } else if (!strcmp(p, "/private")) {
        if (!strcmp(s->authorization, "Basic dXNlcjpwYXNz")) SAY("200", "welcome\n", text);
        else SAY("401", "who?\n", text, NV("www-authenticate", "Basic realm=\"finch\""));
    } else if (!strcmp(p, "/interim")) {
        nghttp2_nv early[] = {NV(":status", "103"), NV("link", "</style.css>; rel=preload")};
        nghttp2_submit_headers(c->session, NGHTTP2_FLAG_NONE, s->id, NULL, early, 2, NULL);
        SAY("200", "after 103\n", text);
    } else if (!strcmp(p, "/trailers")) {
        s->trailers = 1;
        SAY("200", "with trailers\n", text, NV("trailer", "x-checksum"));
    } else if (!strcmp(p, "/reset")) {
        s->reset = 1;
        SAY("200", "part", text);
    } else if (!strcmp(p, "/cut")) {
        s->cut = 1;
        SAY("200", "part", text, NV("content-length", "100"));
    } else if (!strcmp(p, "/short")) {
        SAY("200", "short", text, NV("content-length", "100"));
    } else if (!strcmp(p, "/refuse") && !atomic_exchange(&refused, 1)) {
        nghttp2_submit_rst_stream(c->session, NGHTTP2_FLAG_NONE, s->id, NGHTTP2_REFUSED_STREAM);
    } else if (!strcmp(p, "/refuse")) {
        SAY("200", "accepted\n", text);
    } else if (!strcmp(p, "/goaway")) {
        SAY("200", "last\n", text);
        nghttp2_submit_goaway(c->session, NGHTTP2_FLAG_NONE, s->id, NGHTTP2_NO_ERROR, NULL, 0);
    } else if (strcmp(p, "/silent")) {
        SAY("404", "no such page\n", text);
    }
}

static int begin(nghttp2_session *session, const nghttp2_frame *frame, void *user)
{
    if (frame->hd.type == NGHTTP2_HEADERS && frame->headers.cat == NGHTTP2_HCAT_REQUEST) {
        Stream *s = calloc(1, sizeof *s);
        s->id = frame->hd.stream_id;
        nghttp2_session_set_stream_user_data(session, s->id, s);
    }
    return 0;
}

static int header(nghttp2_session *session, const nghttp2_frame *frame, const uint8_t *name, size_t nameLength, const uint8_t *value,
                  size_t valueLength, uint8_t flags, void *user)
{
    Stream *s = nghttp2_session_get_stream_user_data(session, frame->hd.stream_id);
    if (!s) return 0;
    const char *n = (const char *)name, *v = (const char *)value;
    if (!strcmp(n, ":method")) snprintf(s->method, sizeof s->method, "%s", v);
    if (!strcmp(n, ":path")) snprintf(s->path, sizeof s->path, "%s", v);
    if (!strcmp(n, "authorization")) snprintf(s->authorization, sizeof s->authorization, "%s", v);
    if (s->headerCount < 64) asprintf(&s->headers[s->headerCount++], "%s: %s", n, v);
    return 0;
}

static int data(nghttp2_session *session, uint8_t flags, int32_t id, const uint8_t *bytes, size_t length, void *user)
{
    Stream *s = nghttp2_session_get_stream_user_data(session, id);
    if (!s) return 0;
    s->body = realloc(s->body, s->bodyLength + length);
    memcpy(s->body + s->bodyLength, bytes, length);
    s->bodyLength += length;
    return 0;
}

static int received(nghttp2_session *session, const nghttp2_frame *frame, void *user)
{
    if ((frame->hd.type == NGHTTP2_HEADERS || frame->hd.type == NGHTTP2_DATA) && frame->hd.flags & NGHTTP2_FLAG_END_STREAM) {
        Stream *s = nghttp2_session_get_stream_user_data(session, frame->hd.stream_id);
        if (s) answer(user, s);
    }
    return 0;
}

static int closed(nghttp2_session *session, int32_t id, uint32_t code, void *user)
{
    Conn *c = user;
    Stream *s = nghttp2_session_get_stream_user_data(session, id);
    if (!s) return 0;
    for (Stream **at = &c->held; *at; at = &(*at)->next) {
        if (*at == s) {
            *at = s->next;
            break;
        }
    }
    for (int i = 0; i < s->headerCount; ++i) free(s->headers[i]);
    free(s->body);
    free(s->out);
    free(s);
    return 0;
}

static void serve_http1(Conn *c)
{
    char buf[4096], out[512];
    int n = SSL_read(c->ssl, buf, sizeof buf - 1);
    if (n <= 0) return;
    n = snprintf(out, sizeof out, "HTTP/1.1 200 OK\r\nContent-Type: text/plain\r\nX-Connection: %d\r\nContent-Length: 15\r\n"
                 "Connection: close\r\n\r\nover http/1.1..\n", c->number);
    SSL_write(c->ssl, out, n - 1);
}

static void *serve(void *argument)
{
    Conn c = {.fd = (int)(intptr_t)argument, .number = atomic_fetch_add(&connections, 1) + 1};
    c.ssl = SSL_new(context);
    BIO *bio = BIO_new_fd(c.fd, BIO_NOCLOSE);
    SSL_set_bio(c.ssl, bio, bio);
    if (SSL_accept(c.ssl) != 1) {
        atomic_fetch_sub(&connections, 1); /* (a client that didn't like the certificate) */
        goto out;
    }
    const unsigned char *protocol = NULL;
    unsigned int protocolLength = 0;
    SSL_get0_alpn_selected(c.ssl, &protocol, &protocolLength);
    if (protocolLength != 2) {
        serve_http1(&c);
        goto out;
    }
    nghttp2_session_callbacks *callbacks;
    nghttp2_session_callbacks_new(&callbacks);
    nghttp2_session_callbacks_set_send_callback2(callbacks, send_data);
    nghttp2_session_callbacks_set_on_begin_headers_callback(callbacks, begin);
    nghttp2_session_callbacks_set_on_header_callback(callbacks, header);
    nghttp2_session_callbacks_set_on_data_chunk_recv_callback(callbacks, data);
    nghttp2_session_callbacks_set_on_frame_recv_callback(callbacks, received);
    nghttp2_session_callbacks_set_on_stream_close_callback(callbacks, closed);
    nghttp2_session_server_new(&c.session, callbacks, &c);
    nghttp2_session_callbacks_del(callbacks);
    nghttp2_settings_entry settings[] = {{NGHTTP2_SETTINGS_MAX_CONCURRENT_STREAMS, 100}};
    nghttp2_submit_settings(c.session, NGHTTP2_FLAG_NONE, settings, 1);
    uint8_t buf[16384];
    while (nghttp2_session_send(c.session) == 0 && !c.cut && (nghttp2_session_want_read(c.session) || nghttp2_session_want_write(c.session))) {
        int n = SSL_read(c.ssl, buf, sizeof buf);
        if (n <= 0 || nghttp2_session_mem_recv2(c.session, buf, (size_t)n) < 0) break;
    }
    nghttp2_session_del(c.session);
out:
    if (!c.cut) SSL_shutdown(c.ssl);
    SSL_free(c.ssl);
    close(c.fd);
    return NULL;
}

static void *listen_loop(void *unused)
{
    for (;;) {
        int fd = accept(listener, NULL, NULL);
        if (fd < 0) {
            if (errno == EINTR || errno == ECONNABORTED) continue;
            return NULL;
        }
        pthread_t thread;
        pthread_create(&thread, NULL, serve, (void *)(intptr_t)fd);
        pthread_detach(thread);
    }
}

static X509 *make_certificate(EVP_PKEY *key, const char *name, X509 *issuer, EVP_PKEY *issuer_key, int authority, const char *issuer_at)
{
    X509 *certificate = X509_new();
    X509_set_version(certificate, 2);
    ASN1_INTEGER_set(X509_get_serialNumber(certificate), issuer ? 2 : 1);
    X509_gmtime_adj(X509_getm_notBefore(certificate), -60);
    X509_gmtime_adj(X509_getm_notAfter(certificate), 3600);
    X509_set_pubkey(certificate, key);
    X509_NAME_add_entry_by_txt(X509_get_subject_name(certificate), "CN", MBSTRING_ASC, (const unsigned char *)name, -1, -1, 0);
    X509_set_issuer_name(certificate, X509_get_subject_name(issuer ? issuer : certificate));
    const struct { int nid; const char *value; } server[] = {
        {NID_subject_alt_name, "DNS:localhost"}, {NID_basic_constraints, "critical,CA:FALSE"}, {NID_ext_key_usage, "serverAuth"}},
        root[] = {{NID_basic_constraints, "critical,CA:TRUE"}, {NID_key_usage, "critical,keyCertSign"}};
    for (int i = 0; i < (authority ? 2 : 3); ++i) {
        X509_EXTENSION *extension = X509V3_EXT_conf_nid(NULL, NULL, authority ? root[i].nid : server[i].nid, authority ? root[i].value : server[i].value);
        X509_add_ext(certificate, extension, -1);
        X509_EXTENSION_free(extension);
    }
    if (issuer_at) {
        X509_EXTENSION *extension = X509V3_EXT_conf_nid(NULL, NULL, NID_info_access, issuer_at);
        X509_add_ext(certificate, extension, -1);
        X509_EXTENSION_free(extension);
    }
    if (X509_sign(certificate, issuer_key, EVP_sha256()) <= 0) {
        X509_free(certificate);
        return NULL;
    }
    return certificate;
}

static int make_context(void)
{
    EVP_PKEY *key = EVP_RSA_gen(2048), *root_key = root_file ? EVP_RSA_gen(2048) : NULL;
    if (!key || (root_file && !root_key)) return 0;
    X509 *root = NULL;
    if (root_file) {
        root = make_certificate(root_key, "Finch Test Web Root", NULL, root_key, 1, NULL);
        FILE *f = fopen(root_file, "a");
        int written = root && f && PEM_write_X509(f, root);
        if (f && fclose(f)) written = 0;
        if (!written) return 0;
    }
    X509 *certificate = make_certificate(key, "localhost", root, root ? root_key : key, 0, NULL);
    context = SSL_CTX_new(TLS_server_method());
    int ok = certificate && SSL_CTX_use_certificate(context, certificate) == 1 && SSL_CTX_use_PrivateKey(context, key) == 1;
    SSL_CTX_set_alpn_select_cb(context, alpn, NULL);
    X509_free(certificate);
    EVP_PKEY_free(key);
    test_root = root, test_root_key = root_key;
    return ok;
}

/* With a root of its own, once it has started: its certificate now comes from an intermediate one that it doesn't send.
   That one is written to a file (DER), and the certificate says it's at the address. 0: it couldn't. */
int http2_test_server_leave_out_issuer(const char *file, const char *address)
{
    EVP_PKEY *key = EVP_RSA_gen(2048), *issuer_key = EVP_RSA_gen(2048);
    if (!key || !issuer_key || !test_root) return 0;
    char at[256];
    snprintf(at, sizeof at, "caIssuers;URI:%s", address);
    X509 *issuer = make_certificate(issuer_key, "Finch Test Web Issuer", test_root, test_root_key, 1, NULL);
    X509 *certificate = issuer ? make_certificate(key, "localhost", issuer, issuer_key, 0, at) : NULL;
    FILE *f = fopen(file, "w");
    int ok = certificate && f && i2d_X509_fp(f, issuer) == 1;
    if (f && fclose(f)) ok = 0;
    ok = ok && SSL_CTX_use_certificate(context, certificate) == 1 && SSL_CTX_use_PrivateKey(context, key) == 1;
    X509_free(certificate);
    X509_free(issuer);
    EVP_PKEY_free(key);
    EVP_PKEY_free(issuer_key);
    return ok;
}

/* Before the server starts: its certificate comes from a root of its own, which is added to this file (PEM). */
void http2_test_server_add_root(const char *file) { root_file = file; }

/* The port, or -1. */
int http2_test_server_start(void)
{
    signal(SIGPIPE, SIG_IGN);
    offer_h2 = 1;
    struct sockaddr_in address = {.sin_len = sizeof address, .sin_family = AF_INET, .sin_addr.s_addr = htonl(INADDR_LOOPBACK)};
    socklen_t length = sizeof address;
    listener = socket(AF_INET, SOCK_STREAM, 0);
    if (!make_context() || bind(listener, (struct sockaddr *)&address, sizeof address) || listen(listener, 16) ||
        getsockname(listener, (struct sockaddr *)&address, &length))
        return -1;
    pthread_t thread;
    pthread_create(&thread, NULL, listen_loop, NULL);
    pthread_detach(thread);
    return ntohs(address.sin_port);
}

/* Whether new connections may be HTTP/2. */
void http2_test_server_offer(int h2) { offer_h2 = h2; }
int http2_test_server_connections(void) { return atomic_load(&connections); }
/* An Alt-Svc header for every answer over HTTP/2 (NULL: none; not copied). */
void http2_test_server_alt_svc(const char *value) { altSvc = value; }
/* For http3-test-server.c, which has the same certificate. */
SSL_CTX *http2_test_server_context(void) { return context; }
