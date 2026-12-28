/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * QUIC over buffers (SecQUIC_Finch.h says how it's used). ngtcp2 has the transport: packets,
 * loss, congestion and flow control. TLS is a Secure Transport context's, so options, identities,
 * SecTrust and the app's verify and challenge blocks work as they do for TLS. A client's
 * handshake stops at the server's certificate until it's judged, and nothing of the app's goes
 * out before the handshake is done; early (0-RTT) data is never on.
 */
#include "SecInternal.h"
#include "SecQUIC_Finch.h"

#include <ngtcp2/ngtcp2.h>
#include <ngtcp2/ngtcp2_crypto.h>
#include <ngtcp2/ngtcp2_crypto_ossl.h>
#include <openssl/err.h>
#include <openssl/rand.h>
#include <openssl/ssl.h>
#include <stdlib.h>
#include <string.h>
#include <time.h>

#define OUR_CID 12
#define MAX_CODE ((UINT64_C(1) << 62) - 1)	/* (the largest number QUIC can write) */
#define NO_APPLICATION_PROTOCOL 120
#define BAD_CERTIFICATE 42
#define OUR_PACKET 1452				/* 1500 less IPv6's and UDP's headers */

typedef struct Chunk {
	struct Chunk *next;
	size_t length, sent;
	uint8_t data[];
} Chunk;

/* A stream's data stays here until the peer has acknowledged it. */
typedef struct Stream {
	int64_t id;
	Chunk *first, *last, *unsent;
	uint64_t queued, written, acknowledged, freed;
	size_t unconsumed;
	bool end, endWritten, endAcknowledged, stopped, blocked, listed, known, closed, discards;
	struct Stream *next;			/* of the streams with something to send */
} Stream;

typedef struct Event {
	struct Event *next;
	FinchQUICEvent event;
	uint8_t data[];
} Event;

typedef struct Datagram {
	struct Datagram *next;
	size_t length;
	uint8_t data[];
} Datagram;

struct FinchQUIC {
	bool isServer;
	ngtcp2_conn *conn;
	ngtcp2_crypto_conn_ref ref;
	ngtcp2_crypto_ossl_ctx *tls;
	SSLContextRef context;
	SSL *ssl;
	sec_protocol_options_t options;
	ngtcp2_path_storage path;
	ngtcp2_encryption_level level;
	FinchQUICSettings settings;

	CFMutableDictionaryRef streams;
	Stream *sendFirst, *sendLast;
	uint64_t nextRemote[2];			/* the next ID of a stream the peer opens, by kind */
	Datagram *datagramFirst, *datagramLast;
	Event *eventFirst, *eventLast, *given;

	bool offersALPN, connected, judging, held, hasMore;
	bool settling;		/* the handshake is done, and the system still judges the peer */
	size_t burst;

	bool closed, closeUnsent;
	OSStatus tlsStatus;
	bool wasReset, damaged, unordered;
	ngtcp2_ccerr error;
	char *reason;
	uint8_t closePacket[OUR_PACKET];
	size_t closeLength;
	uint32_t packetsSinceClose;
};

static ngtcp2_tstamp
now(void)
{
	return clock_gettime_nsec_np(CLOCK_MONOTONIC_RAW);
}

/* --- events --- */

static void
add_event(FinchQUICRef q, uint64_t type, int64_t stream, uint64_t code, uint64_t flag, const void *data, size_t length)
{
	Event *e = malloc(sizeof(*e) + length);
	if (!e)
		return;
	e->next = NULL;
	e->event = (FinchQUICEvent){type, stream, code, flag, e->data, length};
	if (length)
		memcpy(e->data, data, length);
	if (q->eventLast)
		q->eventLast->next = e;
	else
		q->eventFirst = e;
	q->eventLast = e;
}

SEC_API bool
_FinchQUICNextEvent(FinchQUICRef q, FinchQUICEvent *event)
{
	free(q->given);
	q->given = NULL;
	/* (a server's app hears nothing of a client whose certificate it's still judging) */
	if (!q->eventFirst || q->held)
		return false;
	Event *e = q->eventFirst;
	if (q->settling && e->event.type != kFinchQUICNewID && e->event.type != kFinchQUICRetiredID)
		return false;
	q->eventFirst = e->next;
	if (!q->eventFirst)
		q->eventLast = NULL;
	q->given = e;
	*event = e->event;
	if (e->event.type == kFinchQUICVerify && q->isServer)
		q->held = q->judging;
	return true;
}

/* --- streams --- */

static Stream *
find_stream(FinchQUICRef q, int64_t id)
{
	return (Stream *)CFDictionaryGetValue(q->streams, (const void *)(intptr_t)(id + 1));
}

static Stream *
make_stream(FinchQUICRef q, int64_t id)
{
	Stream *s = calloc(1, sizeof(*s));
	if (s) {
		s->id = id;
		CFDictionarySetValue(q->streams, (const void *)(intptr_t)(id + 1), s);
	}
	return s;
}

static void
unlist(FinchQUICRef q, Stream *s)
{
	if (!s->listed)
		return;
	Stream *before = NULL;
	for (Stream *at = q->sendFirst; at && at != s; at = at->next)
		before = at;
	if (before)
		before->next = s->next;
	else
		q->sendFirst = s->next;
	if (q->sendLast == s)
		q->sendLast = before;
	s->next = NULL;
	s->listed = false;
}

static void
list_if_sendable(FinchQUICRef q, Stream *s)
{
	bool has = s->unsent || (s->end && !s->endWritten);
	if (s->listed || !has || s->blocked || s->stopped || s->closed || !s->known)
		return;
	s->listed = true;
	s->next = NULL;
	if (q->sendLast)
		q->sendLast->next = s;
	else
		q->sendFirst = s;
	q->sendLast = s;
}

static void
free_chunks(Stream *s)
{
	while (s->first) {
		Chunk *c = s->first;
		s->first = c->next;
		free(c);
	}
	s->last = s->unsent = NULL;
}

/* (its owner says when the peer may open another in its place: _FinchQUICAllowStreams) */
static void
forget_stream(FinchQUICRef q, Stream *s)
{
	unlist(q, s);
	free_chunks(s);
	CFDictionaryRemoveValue(q->streams, (const void *)(intptr_t)(s->id + 1));
	free(s);
}

static void
consume(FinchQUICRef q, Stream *s, size_t length)
{
	if (length > s->unconsumed)
		length = s->unconsumed;
	s->unconsumed -= length;
	if (length && !q->closed) {
		if (!s->closed)
			ngtcp2_conn_extend_max_stream_offset(q->conn, s->id, length);
		ngtcp2_conn_extend_max_offset(q->conn, length);
	}
	if (s->closed && !s->unconsumed)
		forget_stream(q, s);
}

/* --- ngtcp2's callbacks --- */

static ngtcp2_conn *
get_conn(ngtcp2_crypto_conn_ref *ref)
{
	return ((FinchQUICRef)ref->user_data)->conn;
}

static int
recv_crypto_data(ngtcp2_conn *conn, ngtcp2_encryption_level level, uint64_t offset, const uint8_t *data,
	size_t length, void *info)
{
	FinchQUICRef q = info;
	/* (a stopped handshake goes on with no data, at the level TLS had come to) */
	ERR_clear_error();
	int r = ngtcp2_crypto_recv_crypto_data_cb(conn, length ? level : q->level, offset, data, length, info);
	if (r && SSL_want_retry_verify(q->ssl)) {
		/* (when the system judges, the resume block says when to go on) */
		if (!q->judging && !_SecTransportIsJudging(q->context)) {
			q->judging = true;
			add_event(q, kFinchQUICVerify, -1, 0, 0, NULL, 0);
		}
		return 0;
	}
	return r;
}

static int
recv_rx_key(ngtcp2_conn *conn, ngtcp2_encryption_level level, void *info)
{
	if (level != NGTCP2_ENCRYPTION_LEVEL_0RTT)
		((FinchQUICRef)info)->level = level;
	return 0;
}

/* The handshake is done: judge the peer as Secure Transport does, or have the app do it. */
static int
settle_handshake(FinchQUICRef q)
{
	OSStatus status = SSLHandshake(q->context);
	q->settling = status == errSSLWouldBlock;
	if (q->settling)
		return 0;
	if (status == errSSLPeerAuthCompleted) {
		q->judging = true;
		add_event(q, kFinchQUICVerify, -1, 0, 0, NULL, 0);
		return 0;
	}
	if (status) {
		q->tlsStatus = status;
		ngtcp2_conn_set_tls_alert(q->conn, BAD_CERTIFICATE);
		return NGTCP2_ERR_CRYPTO;
	}
	q->connected = true;
	add_event(q, kFinchQUICConnected, -1, 0, 0, NULL, 0);
	return 0;
}

static int
handshake_completed(ngtcp2_conn *conn, void *info)
{
	FinchQUICRef q = info;
	const unsigned char *protocol = NULL;
	unsigned int length = 0;
	SSL_get0_alpn_selected(q->ssl, &protocol, &length);
	if (!length && q->offersALPN) {
		q->tlsStatus = errSSLProtocol;
		ngtcp2_conn_set_tls_alert(conn, NO_APPLICATION_PROTOCOL);
		return NGTCP2_ERR_CRYPTO;
	}
	if (q->isServer) {
		/* (only the first packets were for the ID the client made up) */
		const ngtcp2_cid *first = ngtcp2_conn_get_client_initial_dcid2(conn);
		add_event(q, kFinchQUICRetiredID, -1, 0, 0, first->data, first->datalen);
	}
	return settle_handshake(q);
}

/* A stream's number opens those before it too (RFC 9000, 2.1), so the app hears of them in order. */
static int
stream_open(ngtcp2_conn *conn, int64_t id, void *info)
{
	FinchQUICRef q = info;
	int kind = ngtcp2_is_bidi_stream(id) ? 0 : 1;
	uint64_t *next = &q->nextRemote[kind];
	for (; *next <= (uint64_t)id; *next += 4) {
		if (!make_stream(q, (int64_t)*next))
			return NGTCP2_ERR_CALLBACK_FAILURE;
		add_event(q, kFinchQUICStreamOpened, (int64_t)*next, 0, 0, NULL, 0);
	}
	Stream *s = find_stream(q, id);
	if (s) {
		s->known = true;
		list_if_sendable(q, s);
	}
	return 0;
}

static int
recv_stream_data(ngtcp2_conn *conn, uint32_t flags, int64_t id, uint64_t offset, const uint8_t *data,
	size_t length, void *info, void *streamInfo)
{
	FinchQUICRef q = info;
	Stream *s = find_stream(q, id);
	if (!s)
		return 0;
	s->unconsumed += length;
	if (s->discards)
		consume(q, s, length);
	else
		add_event(q, kFinchQUICStreamData, id, 0, flags & NGTCP2_STREAM_DATA_FLAG_FIN ? 1 : 0, data, length);
	return 0;
}

static int
acked_stream_data(ngtcp2_conn *conn, int64_t id, uint64_t offset, uint64_t length, void *info, void *streamInfo)
{
	Stream *s = find_stream(info, id);
	if (!s)
		return 0;
	s->acknowledged = offset + length;
	s->endAcknowledged = s->endWritten && s->acknowledged >= s->queued;
	while (s->first && s->first != s->unsent && s->freed + s->first->length <= s->acknowledged) {
		Chunk *c = s->first;
		s->freed += c->length;
		s->first = c->next;
		if (!s->first)
			s->last = NULL;
		free(c);
	}
	return 0;
}

static int
stream_close(ngtcp2_conn *conn, uint32_t flags, int64_t id, uint64_t code, void *info, void *streamInfo)
{
	FinchQUICRef q = info;
	Stream *s = find_stream(q, id);
	add_event(q, kFinchQUICStreamClosed, id, flags & NGTCP2_STREAM_CLOSE_FLAG_APP_ERROR_CODE_SET ? code : 0, 0, NULL, 0);
	if (!s)
		return 0;
	unlist(q, s);
	free_chunks(s);
	s->closed = true;
	if (!s->unconsumed)
		forget_stream(q, s);
	return 0;
}

static int
stream_reset(ngtcp2_conn *conn, int64_t id, uint64_t size, uint64_t code, void *info, void *streamInfo)
{
	add_event(info, kFinchQUICStreamReset, id, code, 0, NULL, 0);
	return 0;
}

static int
recv_stop_sending(ngtcp2_conn *conn, int64_t id, uint64_t code, void *info, void *streamInfo)
{
	Stream *s = find_stream(info, id);
	if (s) {
		s->stopped = true;
		unlist(info, s);
	}
	add_event(info, kFinchQUICStreamStopped, id, code, 0, NULL, 0);
	return 0;
}

static int
extend_streams(ngtcp2_conn *conn, uint64_t most, void *info)
{
	add_event(info, kFinchQUICStreamsAllowed, -1, 0, 0, NULL, 0);
	return 0;
}

static int
extend_stream_data(ngtcp2_conn *conn, int64_t id, uint64_t most, void *info, void *streamInfo)
{
	Stream *s = find_stream(info, id);
	if (s) {
		s->blocked = false;
		list_if_sendable(info, s);
	}
	return 0;
}

static void
unblock(const void *key, const void *value, void *q)
{
	((Stream *)value)->blocked = false;
	list_if_sendable(q, (Stream *)value);
}

static int
extend_data(ngtcp2_conn *conn, uint64_t most, void *info)
{
	CFDictionaryApplyFunction(((FinchQUICRef)info)->streams, unblock, info);
	return 0;
}

static int
recv_datagram(ngtcp2_conn *conn, uint32_t flags, const uint8_t *data, size_t length, void *info)
{
	add_event(info, kFinchQUICDatagram, -1, 0, 0, data, length);
	return 0;
}

static int
recv_stateless_reset(ngtcp2_conn *conn, const ngtcp2_pkt_stateless_reset2 *sr, void *info)
{
	((FinchQUICRef)info)->wasReset = true;
	return 0;
}

static void
random_bytes(uint8_t *data, size_t length, const ngtcp2_rand_ctx *info)
{
	arc4random_buf(data, length);
}

/* What stateless resets are made from: they only have to work while this process runs. */
static const uint8_t *
reset_secret(void)
{
	static uint8_t secret[32];
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		arc4random_buf(secret, sizeof(secret));
	});
	return secret;
}

static const uint8_t *
retry_secret(void)
{
	static uint8_t secret[32];
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		arc4random_buf(secret, sizeof(secret));
	});
	return secret;
}

static void
make_id(ngtcp2_cid *id)
{
	id->datalen = OUR_CID;
	arc4random_buf(id->data, OUR_CID);
}

static int
get_new_id(ngtcp2_conn *conn, ngtcp2_cid *id, ngtcp2_stateless_reset_token *token, size_t length, void *info)
{
	id->datalen = length;
	arc4random_buf(id->data, length);
	if (ngtcp2_crypto_generate_stateless_reset_token(token->data, reset_secret(), 32, id))
		return NGTCP2_ERR_CALLBACK_FAILURE;
	add_event(info, kFinchQUICNewID, -1, 0, 0, id->data, id->datalen);
	return 0;
}

static int
remove_id(ngtcp2_conn *conn, const ngtcp2_cid *id, void *info)
{
	add_event(info, kFinchQUICRetiredID, -1, 0, 0, id->data, id->datalen);
	return 0;
}

static const ngtcp2_callbacks callbacks = {
	.client_initial = ngtcp2_crypto_client_initial_cb,
	.recv_client_initial = ngtcp2_crypto_recv_client_initial_cb,
	.recv_crypto_data = recv_crypto_data,
	.handshake_completed = handshake_completed,
	.encrypt = ngtcp2_crypto_encrypt_cb,
	.decrypt = ngtcp2_crypto_decrypt_cb,
	.hp_mask = ngtcp2_crypto_hp_mask_cb,
	.recv_stream_data = recv_stream_data,
	.acked_stream_data_offset = acked_stream_data,
	.stream_open = stream_open,
	.stream_close = stream_close,
	.recv_retry = ngtcp2_crypto_recv_retry_cb,
	.extend_max_local_streams_bidi = extend_streams,
	.extend_max_local_streams_uni = extend_streams,
	.rand = random_bytes,
	.remove_connection_id = remove_id,
	.update_key = ngtcp2_crypto_update_key_cb,
	.stream_reset = stream_reset,
	.extend_max_stream_data = extend_stream_data,
	.delete_crypto_aead_ctx = ngtcp2_crypto_delete_crypto_aead_ctx_cb,
	.delete_crypto_cipher_ctx = ngtcp2_crypto_delete_crypto_cipher_ctx_cb,
	.recv_datagram = recv_datagram,
	.version_negotiation = ngtcp2_crypto_version_negotiation_cb,
	.recv_rx_key = recv_rx_key,
	.recv_stateless_reset2 = recv_stateless_reset,
	.get_new_connection_id2 = get_new_id,
	.get_path_challenge_data2 = ngtcp2_crypto_get_path_challenge_data2_cb,
	.recv_stop_sending = recv_stop_sending,
	.extend_max_data = extend_data,
};

/* --- making one --- */

static uint64_t
at_most(uint64_t value, uint64_t most)
{
	return value < most ? value : most;
}

static bool
is_loopback(const struct sockaddr *a)
{
	if (a->sa_family == AF_INET)
		return ntohl(((const struct sockaddr_in *)a)->sin_addr.s_addr) >> 24 == 127;
	return a->sa_family == AF_INET6 && (IN6_IS_ADDR_LOOPBACK(&((const struct sockaddr_in6 *)a)->sin6_addr) ||
	    (IN6_IS_ADDR_V4MAPPED(&((const struct sockaddr_in6 *)a)->sin6_addr) &&
	     ((const struct sockaddr_in6 *)a)->sin6_addr.s6_addr[12] == 127));
}

static socklen_t
address_length(const struct sockaddr *a)
{
	return a->sa_family == AF_INET ? sizeof(struct sockaddr_in) : sizeof(struct sockaddr_in6);
}

static void
set_path(ngtcp2_path_storage *path, const struct sockaddr *local, const struct sockaddr *remote)
{
	ngtcp2_path_storage_init(path, local, address_length(local), remote, address_length(remote), NULL);
}

static FinchQUICRef
create(bool isServer, sec_protocol_options_t options, const char *serverName, CFArrayRef alpn,
	const FinchQUICSettings *settings, const struct sockaddr *local, const struct sockaddr *remote, OSStatus *status)
{
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		ngtcp2_crypto_ossl_init();
	});
	FinchQUICRef q = calloc(1, sizeof(*q));
	*status = errSecAllocate;
	if (!q)
		return NULL;
	q->isServer = isServer;
	q->settings = *settings;
	q->nextRemote[0] = isServer ? 0 : 1;
	q->nextRemote[1] = isServer ? 2 : 3;
	q->options = sec_retain(options);
	q->streams = CFDictionaryCreateMutable(NULL, 0, NULL, NULL);
	q->context = SSLCreateContext(NULL, isServer ? kSSLServerSide : kSSLClientSide, kSSLStreamType);
	ngtcp2_ccerr_default(&q->error);
	set_path(&q->path, local, remote);
	if (q->context && q->streams) {
		*status = _FinchSecProtocolOptionsApply(options, q->context, serverName);
		if (!*status && isServer)
			*status = _FinchSecProtocolOptionsApplyServer(options, q->context);
		if (!*status && alpn && CFArrayGetCount(alpn))
			*status = SSLSetALPNProtocols(q->context, alpn);
		if (!*status)
			q->ssl = _SecTransportStartQUIC(q->context, status);
	}
	if (!*status) {
		q->offersALPN = alpn && CFArrayGetCount(alpn);
		q->ref.get_conn = get_conn;
		q->ref.user_data = q;
		SSL_set_app_data(q->ssl, &q->ref);
		if (ngtcp2_crypto_ossl_ctx_new(&q->tls, q->ssl) ||
		    (isServer ? ngtcp2_crypto_ossl_configure_server_session(q->ssl)
		              : ngtcp2_crypto_ossl_configure_client_session(q->ssl)))
			*status = errSSLInternal;
	}
	if (*status) {
		_FinchQUICFree(q);
		return NULL;
	}
	return q;
}

static void
configure(FinchQUICRef q, ngtcp2_settings *s, ngtcp2_transport_params *p)
{
	const FinchQUICSettings *w = &q->settings;
	ngtcp2_settings_default(s);
	s->initial_ts = now();
	s->max_tx_udp_payload_size = OUR_PACKET;
	/* (nothing between here and here can take less than the interface does) */
	s->no_tx_udp_payload_size_shaping = is_loopback(q->path.path.remote.addr);
	if (q->isServer)
		s->handshake_timeout = 30 * NGTCP2_SECONDS;
	ngtcp2_transport_params_default(p);
	p->initial_max_data = at_most(w->maxData, MAX_CODE);
	p->initial_max_stream_data_bidi_local = at_most(w->maxStreamDataBidiLocal, MAX_CODE);
	p->initial_max_stream_data_bidi_remote = at_most(w->maxStreamDataBidiRemote, MAX_CODE);
	p->initial_max_stream_data_uni = at_most(w->maxStreamDataUni, MAX_CODE);
	p->initial_max_streams_bidi = at_most(w->maxStreamsBidi, UINT64_C(1) << 60);
	p->initial_max_streams_uni = at_most(w->maxStreamsUni, UINT64_C(1) << 60);
	p->max_idle_timeout = at_most(w->idleTimeout, UINT32_MAX) * NGTCP2_MILLISECONDS;
	p->max_udp_payload_size = w->maxUDPPayload < 1200 ? 1200 : at_most(w->maxUDPPayload, FINCH_QUIC_MAX_PACKET);
	p->max_datagram_frame_size = at_most(w->maxDatagramFrame, 65535);
	p->active_connection_id_limit = 7;
}

SEC_API FinchQUICRef
_FinchQUICCreateClient(sec_protocol_options_t options, const char *serverName, CFArrayRef alpn,
	const FinchQUICSettings *settings, const struct sockaddr *local, const struct sockaddr *remote, OSStatus *status)
{
	FinchQUICRef q = create(false, options, serverName, alpn, settings, local, remote, status);
	if (!q)
		return NULL;
	ngtcp2_settings s;
	ngtcp2_transport_params p;
	configure(q, &s, &p);
	ngtcp2_cid theirs, ours;
	theirs.datalen = 18;
	arc4random_buf(theirs.data, theirs.datalen);
	make_id(&ours);
	if (ngtcp2_conn_client_new(&q->conn, &theirs, &ours, &q->path.path, NGTCP2_PROTO_VER_V1, &callbacks, &s, &p, NULL, q)) {
		*status = errSSLInternal;
		_FinchQUICFree(q);
		return NULL;
	}
	ngtcp2_conn_set_tls_native_handle(q->conn, q->tls);
	return q;
}

SEC_API bool
_FinchQUICPacketID(const uint8_t *packet, size_t length, uint8_t id[FINCH_QUIC_MAX_CID], size_t *idLength)
{
	ngtcp2_version_cid v;
	int r = ngtcp2_pkt_decode_version_cid(&v, packet, length, OUR_CID);
	if ((r && r != NGTCP2_ERR_VERSION_NEGOTIATION) || v.dcidlen > FINCH_QUIC_MAX_CID)
		return false;
	memcpy(id, v.dcid, v.dcidlen);
	*idLength = v.dcidlen;
	return true;
}

SEC_API int
_FinchQUICServerTakes(const uint8_t *packet, size_t length, const struct sockaddr *remote, bool retry,
	uint8_t *reply, size_t capacity, size_t *replyLength)
{
	static const uint32_t versions[] = {NGTCP2_PROTO_VER_V1, NGTCP2_PROTO_VER_V2};
	*replyLength = 0;
	ngtcp2_version_cid v;
	int r = ngtcp2_pkt_decode_version_cid(&v, packet, length, OUR_CID);
	ngtcp2_ssize n = 0;
	if (r == NGTCP2_ERR_VERSION_NEGOTIATION) {
		/* (an answer no longer than the question: this can't be used to flood another) */
		if (length >= NGTCP2_MAX_UDP_PAYLOAD_SIZE)
			n = ngtcp2_pkt_write_version_negotiation(reply, capacity, (uint8_t)arc4random(), v.scid, v.scidlen, v.dcid,
			    v.dcidlen, versions, 2);
		*replyLength = n > 0 ? (size_t)n : 0;
		return 0;
	}
	if (r)
		return 0;
	if (!(packet[0] & 0x80)) {
		/* a connection this process doesn't know, or no longer: a reset shorter than the packet */
		ngtcp2_cid id;
		ngtcp2_stateless_reset_token token;
		uint8_t noise[22];
		if (length <= NGTCP2_STATELESS_RESET_TOKENLEN + 5)
			return 0;
		size_t noiseLength = at_most(sizeof(noise), length - NGTCP2_STATELESS_RESET_TOKENLEN - 1);
		if (noiseLength < 5)
			return 0;
		arc4random_buf(noise, sizeof(noise));
		ngtcp2_cid_init(&id, v.dcid, v.dcidlen);
		if (ngtcp2_crypto_generate_stateless_reset_token(token.data, reset_secret(), 32, &id))
			return 0;
		n = ngtcp2_pkt_write_stateless_reset2(reply, capacity, &token, noise, noiseLength);
		*replyLength = n > 0 ? (size_t)n : 0;
		return 0;
	}
	ngtcp2_pkt_hd hd;
	if (ngtcp2_accept(&hd, packet, length))
		return 0;
	if (hd.tokenlen && hd.token[0] == NGTCP2_CRYPTO_TOKEN_MAGIC_RETRY) {
		ngtcp2_cid original;
		return !ngtcp2_crypto_verify_retry_token(&original, hd.token, hd.tokenlen, retry_secret(), 32, hd.version, remote,
		    address_length(remote), &hd.dcid, 10 * NGTCP2_SECONDS, now());
	}
	if (!retry)
		return 1;
	ngtcp2_cid ours;
	uint8_t token[NGTCP2_CRYPTO_MAX_RETRY_TOKENLEN];
	make_id(&ours);
	n = ngtcp2_crypto_generate_retry_token(token, retry_secret(), 32, hd.version, remote, address_length(remote), &ours,
	    &hd.dcid, now());
	if (n > 0)
		n = ngtcp2_crypto_write_retry(reply, capacity, hd.version, &hd.scid, &ours, &hd.dcid, token, (size_t)n);
	*replyLength = n > 0 ? (size_t)n : 0;
	return 0;
}

SEC_API FinchQUICRef
_FinchQUICCreateServer(sec_protocol_options_t options, CFArrayRef alpn, const FinchQUICSettings *settings,
	const struct sockaddr *local, const struct sockaddr *remote, const uint8_t *packet, size_t length, OSStatus *status)
{
	ngtcp2_pkt_hd hd;
	*status = errSSLProtocol;
	if (ngtcp2_accept(&hd, packet, length))
		return NULL;
	FinchQUICRef q = create(true, options, NULL, alpn, settings, local, remote, status);
	if (!q)
		return NULL;
	ngtcp2_settings s;
	ngtcp2_transport_params p;
	configure(q, &s, &p);
	p.original_dcid = hd.dcid;
	p.original_dcid_present = 1;
	if (hd.tokenlen && hd.token[0] == NGTCP2_CRYPTO_TOKEN_MAGIC_RETRY &&
	    !ngtcp2_crypto_verify_retry_token(&p.original_dcid, hd.token, hd.tokenlen, retry_secret(), 32, hd.version, remote,
	        address_length(remote), &hd.dcid, 10 * NGTCP2_SECONDS, now())) {
		p.retry_scid = hd.dcid;
		p.retry_scid_present = 1;
		s.token = hd.token;
		s.tokenlen = hd.tokenlen;
		s.token_type = NGTCP2_TOKEN_TYPE_RETRY;
	}
	ngtcp2_cid ours;
	make_id(&ours);
	p.stateless_reset_token_present = 1;
	if (ngtcp2_crypto_generate_stateless_reset_token(p.stateless_reset_token, reset_secret(), 32, &ours) ||
	    ngtcp2_conn_server_new(&q->conn, &hd.scid, &ours, &q->path.path, hd.version, &callbacks, &s, &p, NULL, q)) {
		*status = errSSLInternal;
		_FinchQUICFree(q);
		return NULL;
	}
	ngtcp2_conn_set_tls_native_handle(q->conn, q->tls);
	add_event(q, kFinchQUICNewID, -1, 0, 0, hd.dcid.data, hd.dcid.datalen);
	add_event(q, kFinchQUICNewID, -1, 0, 0, ours.data, ours.datalen);
	return q;
}

static void
free_stream(const void *key, const void *value, void *info)
{
	free_chunks((Stream *)value);
	free((Stream *)value);
}

SEC_API void
_FinchQUICFree(FinchQUICRef q)
{
	if (!q)
		return;
	if (q->ssl)
		SSL_set_app_data(q->ssl, NULL);
	if (q->conn)
		ngtcp2_conn_del(q->conn);
	if (q->context)
		CFRelease(q->context);
	if (q->tls)
		ngtcp2_crypto_ossl_ctx_del(q->tls);
	if (q->options)
		sec_release(q->options);
	if (q->streams) {
		CFDictionaryApplyFunction(q->streams, free_stream, NULL);
		CFRelease(q->streams);
	}
	while (q->datagramFirst) {
		Datagram *d = q->datagramFirst;
		q->datagramFirst = d->next;
		free(d);
	}
	while (q->eventFirst) {
		Event *e = q->eventFirst;
		q->eventFirst = e->next;
		free(e);
	}
	free(q->given);
	free(q->reason);
	free(q);
}

/* --- ending --- */

static void
end(FinchQUICRef q, uint64_t how, uint64_t code, const void *reason, size_t length)
{
	if (q->closed)
		return;
	q->closed = true;
	q->judging = q->held = q->settling = false;
	if (!q->connected) {
		/* (whatever a peer that was never accepted has sent isn't the app's to hear) */
		Event **at = &q->eventFirst;
		q->eventLast = NULL;
		while (*at) {
			Event *e = *at;
			if (e->event.type == kFinchQUICNewID || e->event.type == kFinchQUICRetiredID) {
				q->eventLast = e;
				at = &e->next;
			} else {
				*at = e->next;
				free(e);
			}
		}
	}
	add_event(q, kFinchQUICClosed, -1, code, how, reason, length);
}

/* ngtcp2 gave an error: say so to the peer, where there's something to say. */
static void
fail(FinchQUICRef q, int r)
{
	if (q->closed || r == NGTCP2_ERR_CLOSING)
		return;
	const ngtcp2_ccerr *theirs;
	switch (r) {
	case NGTCP2_ERR_DRAINING:
		theirs = ngtcp2_conn_get_ccerr2(q->conn);
		if (q->wasReset)
			return end(q, kFinchQUICCloseReset, 0, NULL, 0);
		return end(q, theirs->type == NGTCP2_CCERR_TYPE_APPLICATION ? kFinchQUICCloseApplication : kFinchQUICCloseTransport,
		    theirs->error_code, theirs->reason, theirs->reasonlen);
	case NGTCP2_ERR_IDLE_CLOSE:
	case NGTCP2_ERR_HANDSHAKE_TIMEOUT:
		return end(q, kFinchQUICCloseIdle, 0, NULL, 0);
	case NGTCP2_ERR_DROP_CONN:
	case NGTCP2_ERR_RETRY:
		q->damaged = r == NGTCP2_ERR_DROP_CONN;
		q->unordered = r == NGTCP2_ERR_RETRY;
		return end(q, kFinchQUICCloseError, NGTCP2_PROTOCOL_VIOLATION, NULL, 0);
	case NGTCP2_ERR_RECV_VERSION_NEGOTIATION:
		return end(q, kFinchQUICCloseVersion, 0, NULL, 0);
	case NGTCP2_ERR_CRYPTO: {
		uint8_t alert = ngtcp2_conn_get_tls_alert2(q->conn);
		ngtcp2_ccerr_set_tls_alert(&q->error, alert ? alert : 40, NULL, 0);
		OSStatus status = _SecTransportVerdict(q->context);
		if (!status)
			status = q->tlsStatus;
		if (!status)
			status = alert == NO_APPLICATION_PROTOCOL ? errSSLClosedAbort
			    : alert == 116 /* certificate_required */ ? errSSLPeerBadCert : errSSLProtocol;
		end(q, kFinchQUICCloseTLS, (uint64_t)(int64_t)status, NULL, 0);
		break;
	}
	default:
		ngtcp2_ccerr_set_liberr(&q->error, r, NULL, 0);
		end(q, kFinchQUICCloseError, q->error.error_code, NULL, 0);
	}
	q->closeUnsent = true;
}

SEC_API void
_FinchQUICClose(FinchQUICRef q, bool application, uint64_t code, const char *reason)
{
	if (q->closed)
		return;
	free(q->reason);
	q->reason = reason ? strdup(reason) : NULL;
	size_t length = q->reason ? strnlen(q->reason, 1000) : 0;
	if (application)
		ngtcp2_ccerr_set_application_error(&q->error, at_most(code, MAX_CODE), (uint8_t *)q->reason, length);
	else
		ngtcp2_ccerr_set_transport_error(&q->error, at_most(code, MAX_CODE), (uint8_t *)q->reason, length);
	end(q, kFinchQUICCloseLocal, code, NULL, 0);
	q->closeUnsent = true;
}

/* --- packets in, packets out --- */

SEC_API void
_FinchQUICReceive(FinchQUICRef q, const uint8_t *packet, size_t length, const struct sockaddr *local, const struct sockaddr *remote)
{
	if (!length)
		return;
	if (q->closed) {
		/* (the peer may have missed the end; it's told again, less and less often: RFC 9000, 10.2.1) */
		uint32_t n = ++q->packetsSinceClose;
		if (q->closeLength && (n & (n - 1)) == 0)
			q->closeUnsent = true;
		return;
	}
	ngtcp2_path_storage path;
	set_path(&path, local ? local : q->path.path.local.addr, remote ? remote : q->path.path.remote.addr);
	ERR_clear_error();
	int r = ngtcp2_conn_read_pkt(q->conn, &path.path, NULL, packet, length, now());
	if (r)
		fail(q, r);
}

SEC_API int
_FinchQUICRefused(FinchQUICRef q)
{
	return q->damaged ? 1 : q->unordered ? 2 : 0;
}

SEC_API void
_FinchQUICResume(FinchQUICRef q)
{
	if (q->closed)
		return;
	ERR_clear_error();
	int r = q->settling ? settle_handshake(q) : ngtcp2_conn_continue_handshake(q->conn, now());
	if (r)
		fail(q, r);
}

SEC_API void
_FinchQUICAnswer(FinchQUICRef q, bool accepted)
{
	if (q->closed || !q->judging)
		return;
	q->judging = q->held = false;
	if (!accepted) {
		q->tlsStatus = errSSLXCertChainInvalid;
		ngtcp2_conn_set_tls_alert(q->conn, BAD_CERTIFICATE);
		return fail(q, NGTCP2_ERR_CRYPTO);
	}
	_SecTransportAcceptPeer(q->context);
	if (ngtcp2_conn_get_handshake_completed2(q->conn)) {
		int r = settle_handshake(q);
		if (r)
			fail(q, r);
	} else {
		_FinchQUICResume(q);
	}
}

static size_t
usable_datagram(FinchQUICRef q)
{
	const ngtcp2_transport_params *p = q->connected ? ngtcp2_conn_get_remote_transport_params2(q->conn) : NULL;
	if (!p || p->max_datagram_frame_size <= 3)
		return 0;
	/* (a short header, the packet's number at its longest, and the seal) */
	size_t packet = ngtcp2_conn_get_path_max_tx_udp_payload_size2(q->conn) - 1 - ngtcp2_conn_get_dcid2(q->conn)->datalen - 4 - 16;
	return (size_t)at_most(p->max_datagram_frame_size, packet) - 3;
}

/* One stream's part of a packet; what ngtcp2 said. */
static ngtcp2_ssize
write_stream(FinchQUICRef q, Stream *s, ngtcp2_path *path, ngtcp2_pkt_info *info, uint8_t *packet, size_t capacity, ngtcp2_tstamp at)
{
	ngtcp2_vec parts[16];
	size_t count = 0, total = 0;
	Chunk *c = s->unsent;
	for (; c && count < 16; c = c->next) {
		parts[count++] = (ngtcp2_vec){c->data + c->sent, c->length - c->sent};
		total += c->length - c->sent;
	}
	bool ends = s->end && !c;
	ngtcp2_ssize taken = -1;
	ngtcp2_ssize n = ngtcp2_conn_writev_stream(q->conn, path, info, packet, capacity, &taken,
	    NGTCP2_WRITE_STREAM_FLAG_MORE | (ends ? NGTCP2_WRITE_STREAM_FLAG_FIN : 0), s->id, parts, count, at);
	if (n == NGTCP2_ERR_STREAM_DATA_BLOCKED) {
		s->blocked = true;
	} else if (n == NGTCP2_ERR_STREAM_SHUT_WR || n == NGTCP2_ERR_STREAM_NOT_FOUND) {
		s->stopped = true;
	} else if (taken >= 0) {
		size_t left = (size_t)taken;
		s->written += left;
		while (s->unsent && left >= s->unsent->length - s->unsent->sent) {
			left -= s->unsent->length - s->unsent->sent;
			s->unsent->sent = s->unsent->length;
			s->unsent = s->unsent->next;
		}
		if (s->unsent)
			s->unsent->sent += left;
		if (ends && (size_t)taken == total)
			s->endWritten = true;
	}
	return n;
}

SEC_API size_t
_FinchQUICSend(FinchQUICRef q, uint8_t *packet, size_t capacity, struct sockaddr_storage *local, struct sockaddr_storage *remote)
{
	ERR_clear_error();	/* (a client's handshake begins here) */
	ngtcp2_path_storage path;
	ngtcp2_path_storage_zero(&path);
	ngtcp2_pkt_info info;
	ngtcp2_tstamp at = now();
	size_t length = 0;
	if (q->closed) {
		if (!q->closeUnsent)
			return 0;
		q->closeUnsent = false;
		if (!q->closeLength) {
			ngtcp2_ssize n = ngtcp2_conn_write_connection_close(q->conn, &path.path, &info, q->closePacket,
			    sizeof(q->closePacket), &q->error, at);
			q->closeLength = n > 0 ? (size_t)n : 0;
		}
		if (!q->closeLength || q->closeLength > capacity)
			return 0;
		memcpy(packet, q->closePacket, q->closeLength);
		length = q->closeLength;
	} else {
		if (q->burst && q->burst >= ngtcp2_conn_get_send_quantum2(q->conn)) {
			/* (the rest goes when ngtcp2's pacing says so) */
			q->hasMore = true;
			q->burst = 0;
			ngtcp2_conn_update_pkt_tx_time(q->conn, at);
			return 0;
		}
		ngtcp2_ssize n = NGTCP2_ERR_WRITE_MORE;
		Stream *s = NULL;
		while (n == NGTCP2_ERR_WRITE_MORE) {
			Datagram *d = q->connected ? q->datagramFirst : NULL;
			s = q->connected ? q->sendFirst : NULL;
			if (d) {
				ngtcp2_vec part = {d->data, d->length};
				int accepted = 0;
				bool fits = d->length <= usable_datagram(q);
				if (fits)
					n = ngtcp2_conn_writev_datagram(q->conn, &path.path, &info, packet, capacity, &accepted,
					    NGTCP2_WRITE_DATAGRAM_FLAG_MORE, 0, &part, 1, at);
				if (!fits || accepted || n == NGTCP2_ERR_INVALID_STATE || n == NGTCP2_ERR_INVALID_ARGUMENT) {
					q->datagramFirst = d->next;
					if (!d->next)
						q->datagramLast = NULL;
					free(d);
					if (n == NGTCP2_ERR_INVALID_STATE || n == NGTCP2_ERR_INVALID_ARGUMENT)
						n = NGTCP2_ERR_WRITE_MORE;
				}
			} else if (s) {
				n = write_stream(q, s, &path.path, &info, packet, capacity, at);
				bool blocked = n == NGTCP2_ERR_STREAM_DATA_BLOCKED || n == NGTCP2_ERR_STREAM_SHUT_WR ||
				    n == NGTCP2_ERR_STREAM_NOT_FOUND;
				/* (each stream has its turn) */
				if (n != 0) {
					unlist(q, s);
					list_if_sendable(q, s);
				}
				if (blocked)
					n = NGTCP2_ERR_WRITE_MORE;
			} else {
				n = ngtcp2_conn_writev_stream(q->conn, &path.path, &info, packet, capacity, NULL, 0, -1, NULL, 0, at);
			}
		}
		if (n < 0) {
			fail(q, (int)n);
			return _FinchQUICSend(q, packet, capacity, local, remote);
		}
		if (n == 0) {
			if (q->burst)
				ngtcp2_conn_update_pkt_tx_time(q->conn, at);
			q->burst = 0;
			q->hasMore = false;
			return 0;
		}
		length = (size_t)n;
		q->burst += length;
	}
	const ngtcp2_path *used = path.path.remote.addrlen ? &path.path : &q->path.path;
	if (local)
		memcpy(local, used->local.addr, used->local.addrlen);
	if (remote)
		memcpy(remote, used->remote.addr, used->remote.addrlen);
	return length;
}

SEC_API uint64_t
_FinchQUICTimeout(FinchQUICRef q)
{
	if (q->closed)
		return UINT64_MAX;
	ngtcp2_tstamp at = now(), then = ngtcp2_conn_get_expiry2(q->conn);
	uint64_t left = then == UINT64_MAX ? UINT64_MAX : then <= at ? 0 : then - at;
	return q->hasMore ? at_most(left, NGTCP2_MILLISECONDS) : left;
}

SEC_API void
_FinchQUICTimerFired(FinchQUICRef q)
{
	if (q->closed)
		return;
	ngtcp2_tstamp at = now();
	if (ngtcp2_conn_get_expiry2(q->conn) > at)
		return;
	int r = ngtcp2_conn_handle_expiry(q->conn, at);
	if (r)
		fail(q, r);
}

/* --- the app's side --- */

SEC_API SSLContextRef _FinchQUICGetTLS(FinchQUICRef q) { return q->context; }

SEC_API int64_t
_FinchQUICOpenStream(FinchQUICRef q, bool unidirectional)
{
	int64_t id = -1;
	if (q->closed || !q->connected)
		return -1;
	if (unidirectional ? ngtcp2_conn_open_uni_stream(q->conn, &id, NULL) : ngtcp2_conn_open_bidi_stream(q->conn, &id, NULL))
		return -1;
	Stream *s = make_stream(q, id);
	if (!s)
		return -1;
	s->known = true;
	return id;
}

SEC_API bool
_FinchQUICWrite(FinchQUICRef q, int64_t stream, const void *data, size_t length, bool ends)
{
	Stream *s = find_stream(q, stream);
	if (!s || q->closed || s->end || s->stopped || s->closed)
		return false;
	if (length) {
		Chunk *c = malloc(sizeof(*c) + length);
		if (!c)
			return false;
		c->next = NULL;
		c->length = length;
		c->sent = 0;
		memcpy(c->data, data, length);
		if (s->last)
			s->last->next = c;
		else
			s->first = c;
		s->last = c;
		if (!s->unsent)
			s->unsent = c;
		s->queued += length;
	}
	s->end = ends;
	list_if_sendable(q, s);
	return true;
}

SEC_API uint64_t
_FinchQUICWritten(FinchQUICRef q, int64_t stream)
{
	Stream *s = find_stream(q, stream);
	return !s || s->closed || s->stopped ? UINT64_MAX : s->written + (s->endWritten ? 1 : 0);
}

static void
find_unsettled(const void *key, const void *value, void *found)
{
	const Stream *s = value;
	if (s->end && !s->endAcknowledged && !s->stopped && !s->closed)
		*(bool *)found = true;
}

SEC_API bool
_FinchQUICSettled(FinchQUICRef q)
{
	bool found = false;
	if (!q->closed)
		CFDictionaryApplyFunction(q->streams, find_unsettled, &found);
	return !found && !q->datagramFirst;
}

SEC_API void
_FinchQUICConsumed(FinchQUICRef q, int64_t stream, size_t length)
{
	Stream *s = find_stream(q, stream);
	if (s)
		consume(q, s, length);
}

SEC_API void
_FinchQUICResetStream(FinchQUICRef q, int64_t stream, uint64_t code)
{
	Stream *s = find_stream(q, stream);
	if (!s || q->closed || s->closed)
		return;
	s->stopped = true;
	unlist(q, s);
	ngtcp2_conn_shutdown_stream_write(q->conn, 0, stream, at_most(code, MAX_CODE));
}

SEC_API void
_FinchQUICStopStream(FinchQUICRef q, int64_t stream, uint64_t code)
{
	Stream *s = find_stream(q, stream);
	if (!s)
		return;
	s->discards = true;
	if (!q->closed && !s->closed)
		ngtcp2_conn_shutdown_stream_read(q->conn, 0, stream, at_most(code, MAX_CODE));
	consume(q, s, s->unconsumed);
}

SEC_API bool
_FinchQUICSendDatagram(FinchQUICRef q, const void *data, size_t length)
{
	if (q->closed || !q->connected || length > usable_datagram(q))
		return false;
	Datagram *d = malloc(sizeof(*d) + length);
	if (!d)
		return false;
	d->next = NULL;
	d->length = length;
	if (length)
		memcpy(d->data, data, length);
	if (q->datagramLast)
		q->datagramLast->next = d;
	else
		q->datagramFirst = d;
	q->datagramLast = d;
	return true;
}

SEC_API void
_FinchQUICSetKeepAlive(FinchQUICRef q, uint64_t milliseconds)
{
	ngtcp2_conn_set_keep_alive_timeout(q->conn, milliseconds ? at_most(milliseconds, UINT32_MAX) * NGTCP2_MILLISECONDS : UINT64_MAX);
}

SEC_API void
_FinchQUICAllowStreams(FinchQUICRef q, bool unidirectional, uint64_t more)
{
	if (q->closed || !more)
		return;
	more = at_most(more, UINT32_MAX);
	if (unidirectional)
		ngtcp2_conn_extend_max_streams_uni(q->conn, (size_t)more);
	else
		ngtcp2_conn_extend_max_streams_bidi(q->conn, (size_t)more);
}

SEC_API void
_FinchQUICGetInfo(FinchQUICRef q, FinchQUICInfo *info)
{
	memset(info, 0, sizeof(*info));
	const ngtcp2_transport_params *p = q->connected ? ngtcp2_conn_get_remote_transport_params2(q->conn) : NULL;
	if (p)
		info->remoteIdleTimeout = p->max_idle_timeout / NGTCP2_MILLISECONDS;
	info->streamsLeftBidi = q->closed ? 0 : ngtcp2_conn_get_streams_bidi_left2(q->conn);
	info->streamsLeftUni = q->closed ? 0 : ngtcp2_conn_get_streams_uni_left2(q->conn);
	info->usableDatagram = q->closed ? 0 : usable_datagram(q);
	ngtcp2_conn_info c;
	ngtcp2_conn_get_conn_info2(q->conn, &c);
	info->smoothedRTT = c.smoothed_rtt;
	info->minimumRTT = c.min_rtt == UINT64_MAX ? 0 : c.min_rtt;
	info->varianceRTT = c.rttvar;
	info->packetsSent = c.pkt_sent;
	info->packetsReceived = c.pkt_recv;
	info->bytesSent = c.bytes_sent;
	info->bytesReceived = c.bytes_recv;
	info->bytesLost = c.bytes_lost;
	info->closePeriod = 3 * ngtcp2_conn_get_pto2(q->conn);
	info->maxPacket = ngtcp2_conn_get_path_max_tx_udp_payload_size2(q->conn);
}
