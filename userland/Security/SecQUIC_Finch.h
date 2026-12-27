/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * QUIC (RFC 9000, 9001, 9221) over buffers, for Network and Foundation's HTTP/3: ngtcp2 with
 * Secure Transport's settings and certificate judging. The caller has the socket, the clock
 * and the queue:
 *
 *   - each packet that comes goes to _FinchQUICReceive
 *   - after that, or any other call, _FinchQUICNextEvent is read until it's empty
 *   - then _FinchQUICSend writes packets until it returns 0
 *   - then _FinchQUICTimerFired is called when _FinchQUICTimeout has passed
 *
 * One connection's calls must not overlap. Nothing here calls the caller back.
 */
#ifndef FINCH_SEC_QUIC_H
#define FINCH_SEC_QUIC_H

#include <CoreFoundation/CoreFoundation.h>
#include <Security/SecureTransport.h>
#include <Security/SecProtocolOptions.h>
#include <stdbool.h>
#include <stdint.h>
#include <sys/socket.h>

typedef struct FinchQUIC *FinchQUICRef;

#define FINCH_QUIC_MAX_CID 20
#define FINCH_QUIC_MAX_PACKET 65527

/* (all 64 bits wide, so that Swift can lay them out) */
typedef struct {
	uint64_t idleTimeout;		/* milliseconds; 0 is never */
	uint64_t maxData;
	uint64_t maxStreamDataBidiLocal, maxStreamDataBidiRemote, maxStreamDataUni;
	uint64_t maxStreamsBidi, maxStreamsUni;
	uint64_t maxUDPPayload;
	uint64_t maxDatagramFrame;	/* 0: no datagrams */
} FinchQUICSettings;

enum {
	kFinchQUICNone,
	kFinchQUICConnected,		/* the handshake is done and the peer's certificates are good */
	kFinchQUICVerify,		/* the app is to judge them: _FinchQUICAnswer */
	kFinchQUICStreamOpened,		/* by the peer */
	kFinchQUICStreamData,		/* data, length; flag at the end of the stream */
	kFinchQUICStreamReset,		/* the peer ended its side with code */
	kFinchQUICStreamStopped,	/* the peer won't read any more: code */
	kFinchQUICStreamClosed,		/* both sides are done */
	kFinchQUICStreamsAllowed,	/* the peer allows more streams */
	kFinchQUICDatagram,		/* data, length */
	kFinchQUICNewID,		/* packets for the connection ID in data are this connection's */
	kFinchQUICRetiredID,
	kFinchQUICClosed,		/* flag is how (below), code, and the reason in data */
};
enum {
	kFinchQUICCloseLocal,		/* by _FinchQUICClose */
	kFinchQUICCloseApplication,	/* by the peer's app: code */
	kFinchQUICCloseTransport,	/* by the peer's QUIC: code (0x100 and up are TLS alerts) */
	kFinchQUICCloseError,		/* what the peer did was wrong: code */
	kFinchQUICCloseTLS,		/* the handshake failed here: code is an OSStatus */
	kFinchQUICCloseIdle,
	kFinchQUICCloseReset,		/* the peer no longer knows the connection */
	kFinchQUICCloseVersion,		/* the peer has no version we do */
};
typedef struct {
	uint64_t type;
	int64_t stream;
	uint64_t code;
	uint64_t flag;
	const uint8_t *data;		/* until the next call */
	uint64_t length;
} FinchQUICEvent;

/* A client's connection. alpn may be NULL for the options' own. */
FinchQUICRef _FinchQUICCreateClient(sec_protocol_options_t options, const char *serverName, CFArrayRef alpn,
    const FinchQUICSettings *settings, const struct sockaddr *local, const struct sockaddr *remote, OSStatus *status);

/* What a server does with a packet: finds the connection ID it is for (false if it's no QUIC
 * packet), and, for one it doesn't know, takes it (1), answers it with the reply (0, with a
 * length) or drops it (0). With retry, a client must first show that it has its address. */
bool _FinchQUICPacketID(const uint8_t *packet, size_t length, uint8_t id[FINCH_QUIC_MAX_CID], size_t *idLength);
int _FinchQUICServerTakes(const uint8_t *packet, size_t length, const struct sockaddr *remote, bool retry,
    uint8_t *reply, size_t capacity, size_t *replyLength);
FinchQUICRef _FinchQUICCreateServer(sec_protocol_options_t options, CFArrayRef alpn, const FinchQUICSettings *settings,
    const struct sockaddr *local, const struct sockaddr *remote, const uint8_t *packet, size_t length, OSStatus *status);
void _FinchQUICFree(FinchQUICRef q);
/* After a server has received its first packet: 1 if that was damaged or no client's, so there was
 * never a connection; 2 if it was not the first the client sent. Then the client has to show its
 * address (_FinchQUICServerTakes with retry) before anything is kept for it. */
int _FinchQUICRefused(FinchQUICRef q);

/* (addresses may be NULL for the ones it was made with) */
void _FinchQUICReceive(FinchQUICRef q, const uint8_t *packet, size_t length, const struct sockaddr *local, const struct sockaddr *remote);
bool _FinchQUICNextEvent(FinchQUICRef q, FinchQUICEvent *event);
size_t _FinchQUICSend(FinchQUICRef q, uint8_t *packet, size_t capacity, struct sockaddr_storage *local, struct sockaddr_storage *remote);
uint64_t _FinchQUICTimeout(FinchQUICRef q);	/* nanoseconds from now; UINT64_MAX is never */
void _FinchQUICTimerFired(FinchQUICRef q);

/* The TLS context, for _FinchSecProtocolMetadataPopulate and the app's verify block. */
SSLContextRef _FinchQUICGetTLS(FinchQUICRef q);
void _FinchQUICAnswer(FinchQUICRef q, bool accepted);
void _FinchQUICResume(FinchQUICRef q);		/* the app has chosen its certificate */

int64_t _FinchQUICOpenStream(FinchQUICRef q, bool unidirectional);	/* -1: the peer allows no more yet */
bool _FinchQUICWrite(FinchQUICRef q, int64_t stream, const void *data, size_t length, bool end);
/* How much of the stream has gone into packets, the end counting for one; UINT64_MAX once the stream is over. */
uint64_t _FinchQUICWritten(FinchQUICRef q, int64_t stream);
/* Whether the peer has everything of the streams that were ended. */
bool _FinchQUICSettled(FinchQUICRef q);
void _FinchQUICConsumed(FinchQUICRef q, int64_t stream, size_t length);	/* the app has taken data: the peer may send more */
void _FinchQUICResetStream(FinchQUICRef q, int64_t stream, uint64_t code);
void _FinchQUICStopStream(FinchQUICRef q, int64_t stream, uint64_t code);
bool _FinchQUICSendDatagram(FinchQUICRef q, const void *data, size_t length);	/* false: too long, or not allowed */
void _FinchQUICSetKeepAlive(FinchQUICRef q, uint64_t milliseconds);
void _FinchQUICAllowStreams(FinchQUICRef q, bool unidirectional, uint64_t more);
void _FinchQUICClose(FinchQUICRef q, bool application, uint64_t code, const char *reason);

typedef struct {
	uint64_t remoteIdleTimeout;	/* milliseconds */
	uint64_t streamsLeftBidi, streamsLeftUni;
	uint64_t usableDatagram;
	uint64_t smoothedRTT, minimumRTT, varianceRTT;	/* nanoseconds */
	uint64_t packetsSent, packetsReceived, bytesSent, bytesReceived, bytesLost;
	uint64_t closePeriod;		/* nanoseconds a closed connection should stay to answer late packets */
	uint64_t maxPacket;
} FinchQUICInfo;
void _FinchQUICGetInfo(FinchQUICRef q, FinchQUICInfo *info);

#endif
