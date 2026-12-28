/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Secure Transport (SecureTransport.h): TLS over the caller's own I/O functions, with
 * OpenSSL's TLS (linked statically, as the rest of Security's crypto is). The caller's
 * read and write functions are an OpenSSL BIO; their errSSLWouldBlock is OpenSSL's
 * retry, and OpenSSL's wants are errSSLWouldBlock back. The peer's certificates are
 * judged by Security's own trust evaluation (SecTrust, with an SSL policy for the peer's
 * name) when the handshake completes, as Secure Transport judges them; with
 * kSSLSessionOptionBreakOnServerAuth (or ClientAuth) the handshake stops once there with
 * errSSLPeerAuthCompleted, for the caller to judge them itself (SSLCopyPeerTrust), and
 * goes on at the next SSLHandshake.
 *
 * A datagram context (kSSLDatagramType) speaks DTLS 1.0 and 1.2: each read or write of the
 * caller's is one datagram, and so is each SSLRead and SSLWrite. What was lost is sent again when
 * SSLHandshake is called after _FinchSSLGetTimeout's time. Security has an OpenSSL of its own for
 * this (corecrypto/build-openssl.sh --dtls); the system's is built without.
 *
 * SecQUIC.c uses a context for QUIC's TLS: the same settings and judging, but TLS 1.3 only
 * and with the QUIC transport in place of the I/O functions.
 */
#include "SecInternal.h"

#include <objc/runtime.h>
#include <arpa/inet.h>
#include <openssl/err.h>
#include <openssl/ssl.h>
#include <openssl/x509.h>
#include <stdatomic.h>
#include <stdlib.h>
#include <string.h>

SEC_HIDDEN X509 *_SecCertificateGetX509(SecCertificateRef c);
SEC_HIDDEN EVP_PKEY *_SecKeyGetEVP(SecKeyRef k);

/* Certificates being judged on another thread, which has one of the two references. */
typedef struct {
	_Atomic int references;
	_Atomic bool done;
	OSStatus status;
} Judgement;

static void
release_judgement(Judgement *j)
{
	if (j && atomic_fetch_sub(&j->references, 1) == 1)
		free(j);
}

struct SSLContext {
	CFRuntimeBase base;
	SSLProtocolSide side;
	SSLConnectionType type;
	SSL_CTX *ctx;
	SSL *ssl;
	SSLReadFunc readFunc;
	SSLWriteFunc writeFunc;
	SSLConnectionRef connection;
	char *peerName;
	SSLProtocol minVersion, maxVersion;
	bool options[10];
	bool authReported, verify, allowAnyRoot, allowExpired;
	bool dhe;                   /* DHE suites are offered too */
	bool requestsOCSP;
	bool certificateRequested;  /* by the server, of a client that has a choice to make */
	SSLSessionState state;
	CFArrayRef certificates;   /* identity, then intermediates */
	SSLAuthenticate clientAuth;
	CFArrayRef alpn, anchors;
	SSLCipherSuite *enabled;
	size_t enabledCount;
	FinchSSLClientIdentityCallback clientIdentityCallback;
	void *clientIdentityContext;
	bool fallbackAttempt, renegotiationEnabled;
	void *peerID;
	size_t peerIDLength;
	OSStatus ioStatus;         /* the I/O functions' last status */
	bool refused;              /* by the app's judge */
	bool peerEnded, ended;     /* the peer's close_notify has come; ours is sent */
	CFArrayRef preSharedKeys;  /* CFData: a key, its identity, the next key... */
	CFDataRef pskHint;
	FinchSSLPreSharedKeyCallback pskCallback;
	void *pskContext;
	unsigned char cookie[32];
	size_t cookieLength;
	bool judged;               /* the server's certificates, during the handshake */
	OSStatus verdict;
	bool quic, answered;       /* QUIC: the client's own judge has accepted the server */
	Judgement *judgement;      /* under way, or done (judge_peer_later) */
};

/* (the SSL's app data is the QUIC transport's when there is one) */
static int
context_index(void)
{
	static int index;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		index = SSL_get_ex_new_index(0, NULL, NULL, NULL, NULL);
	});
	return index;
}

static void
context_free(CFTypeRef o)
{
	struct SSLContext *c = (struct SSLContext *)o;
	/* (the identity an app chose for this connection must not be found by the next context at its address:
	   Finch's CFRelease leaves associated objects behind) */
	objc_removeAssociatedObjects((id)o);
	if (c->ssl)
		SSL_free(c->ssl);
	if (c->ctx)
		SSL_CTX_free(c->ctx);
	free(c->peerName);
	free(c->enabled);
	free(c->peerID);
	release_judgement(c->judgement);
	if (c->certificates)
		CFRelease(c->certificates);
	if (c->alpn)
		CFRelease(c->alpn);
	if (c->anchors)
		CFRelease(c->anchors);
	if (c->preSharedKeys)
		CFRelease(c->preSharedKeys);
	if (c->pskHint)
		CFRelease(c->pskHint);
}

SEC_API SEC_DEFINE_TYPE(SSLContextGetTypeID, "SSLContext", context_free, NULL, NULL)

#define CTX(ref) ((struct SSLContext *)(ref))
#define CHECK(ref)                                                                                 \
	do {                                                                                       \
		if (!(ref) || CFGetTypeID(ref) != SSLContextGetTypeID())                           \
			return errSecParam;                                                        \
	} while (0)

/* --- the caller's I/O as a BIO --- */

static BIO_METHOD *io_method;

static int
io_read(BIO *b, char *buf, int len)
{
	struct SSLContext *c = BIO_get_data(b);
	size_t n = (size_t)len;
	BIO_clear_retry_flags(b);
	OSStatus st = c->readFunc ? c->readFunc(c->connection, buf, &n) : errSSLInternal;
	c->ioStatus = st;
	if (n > 0)
		return (int)n;
	if (st == errSSLWouldBlock) {
		BIO_set_retry_read(b);
		return -1;
	}
	return st == errSSLClosedGraceful || st == errSSLClosedNoNotify || st == noErr ? 0 : -1;
}

static int
io_write(BIO *b, const char *buf, int len)
{
	struct SSLContext *c = BIO_get_data(b);
	size_t n = (size_t)len;
	BIO_clear_retry_flags(b);
	OSStatus st = c->writeFunc ? c->writeFunc(c->connection, buf, &n) : errSSLInternal;
	c->ioStatus = st;
	if (n > 0)
		return (int)n;
	if (st == errSSLWouldBlock) {
		BIO_set_retry_write(b);
		return -1;
	}
	return -1;
}

static long
io_ctrl(BIO *b, int cmd, long num, void *ptr)
{
	return cmd == BIO_CTRL_FLUSH ? 1 : 0;
}

static int
io_create(BIO *b)
{
	BIO_set_init(b, 1);
	return 1;
}

/* --- making a context --- */

SEC_API SSLContextRef
SSLCreateContext(CFAllocatorRef alloc, SSLProtocolSide protocolSide, SSLConnectionType connectionType)
{
	struct SSLContext *c = (struct SSLContext *)_SecCreateInstance(SSLContextGetTypeID(), sizeof(struct SSLContext));
	if (!c)
		return NULL;
	c->side = protocolSide;
	c->type = connectionType;
	c->minVersion = connectionType == kSSLDatagramType ? kDTLSProtocol1 : kTLSProtocol1;
	c->maxVersion = connectionType == kSSLDatagramType ? kDTLSProtocol12 : kTLSProtocol13;
	c->verify = true;
	c->renegotiationEnabled = true;
	c->state = kSSLIdle;
	return (SSLContextRef)c;
}

SEC_API OSStatus
SSLNewContext(Boolean isServer, SSLContextRef *contextPtr)
{
	if (!contextPtr)
		return errSecParam;
	*contextPtr = SSLCreateContext(NULL, isServer ? kSSLServerSide : kSSLClientSide, kSSLStreamType);
	return *contextPtr ? noErr : errSecAllocate;
}

SEC_API OSStatus
SSLDisposeContext(SSLContextRef context)
{
	CHECK(context);
	CFRelease(context);
	return noErr;
}

SEC_API OSStatus
SSLGetSessionState(SSLContextRef context, SSLSessionState *state)
{
	CHECK(context);
	if (!state)
		return errSecParam;
	*state = CTX(context)->state;
	return noErr;
}

SEC_API OSStatus
SSLSetSessionOption(SSLContextRef context, SSLSessionOption option, Boolean value)
{
	CHECK(context);
	if ((int)option < 0 || (int)option >= 10)
		return errSecParam;
	CTX(context)->options[option] = value;
	return noErr;
}

SEC_API OSStatus
SSLGetSessionOption(SSLContextRef context, SSLSessionOption option, Boolean *value)
{
	CHECK(context);
	if ((int)option < 0 || (int)option >= 10 || !value)
		return errSecParam;
	*value = CTX(context)->options[option];
	return noErr;
}

SEC_API OSStatus
SSLSetIOFuncs(SSLContextRef context, SSLReadFunc readFunc, SSLWriteFunc writeFunc)
{
	CHECK(context);
	if (CTX(context)->state != kSSLIdle)
		return errSecBadReq;
	CTX(context)->readFunc = readFunc;
	CTX(context)->writeFunc = writeFunc;
	return noErr;
}

SEC_API OSStatus SSLSetSessionConfig(SSLContextRef context, CFStringRef config) { CHECK(context); return noErr; }

SEC_API OSStatus
SSLSetConnection(SSLContextRef context, SSLConnectionRef connection)
{
	CHECK(context);
	CTX(context)->connection = connection;
	return noErr;
}

SEC_API OSStatus
SSLGetConnection(SSLContextRef context, SSLConnectionRef *connection)
{
	CHECK(context);
	if (!connection)
		return errSecParam;
	*connection = CTX(context)->connection;
	return noErr;
}

SEC_API OSStatus
SSLSetPeerDomainName(SSLContextRef context, const char *peerName, size_t peerNameLen)
{
	CHECK(context);
	free(CTX(context)->peerName);
	CTX(context)->peerName = peerName ? strndup(peerName, peerNameLen) : NULL;
	return noErr;
}

OSStatus
_FinchSSLSetClientIdentityCallback(SSLContextRef context, FinchSSLClientIdentityCallback callback,
	void *contextInfo)
{
	CHECK(context);
	if (CTX(context)->state != kSSLIdle)
		return errSecBadReq;
	CTX(context)->clientIdentityCallback = callback;
	CTX(context)->clientIdentityContext = contextInfo;
	return noErr;
}

OSStatus
_FinchSSLSetFallbackAttempt(SSLContextRef context, Boolean enabled)
{
	CHECK(context);
	if (CTX(context)->state != kSSLIdle)
		return errSecBadReq;
	CTX(context)->fallbackAttempt = enabled;
	return noErr;
}

OSStatus
_FinchSSLSetRenegotiationEnabled(SSLContextRef context, Boolean enabled)
{
	CHECK(context);
	if (CTX(context)->state != kSSLIdle)
		return errSecBadReq;
	CTX(context)->renegotiationEnabled = enabled;
	return noErr;
}

Boolean _FinchSSLIsDatagram(SSLContextRef context) { return CTX(context)->type == kSSLDatagramType; }

OSStatus
_FinchSSLSetPreSharedKeys(SSLContextRef context, CFArrayRef keys, CFDataRef hint,
	FinchSSLPreSharedKeyCallback callback, void *contextInfo)
{
	CHECK(context);
	struct SSLContext *c = CTX(context);
	if (c->state != kSSLIdle || c->preSharedKeys)
		return errSecBadReq;
	c->preSharedKeys = CFArrayCreateCopy(NULL, keys);
	c->pskHint = hint ? CFRetain(hint) : NULL;
	c->pskCallback = callback;
	c->pskContext = contextInfo;
	return noErr;
}

CFArrayRef _FinchSSLGetPreSharedKeys(SSLContextRef context) { return CTX(context)->preSharedKeys; }

SEC_API OSStatus
SSLGetPeerDomainNameLength(SSLContextRef context, size_t *peerNameLen)
{
	CHECK(context);
	if (!peerNameLen)
		return errSecParam;
	*peerNameLen = CTX(context)->peerName ? strlen(CTX(context)->peerName) : 0;
	return noErr;
}

SEC_API OSStatus
SSLGetPeerDomainName(SSLContextRef context, char *peerName, size_t *peerNameLen)
{
	CHECK(context);
	if (!peerName || !peerNameLen)
		return errSecParam;
	size_t n = CTX(context)->peerName ? strlen(CTX(context)->peerName) : 0;
	if (*peerNameLen < n)
		return errSSLBufferOverflow;
	memcpy(peerName, CTX(context)->peerName ? CTX(context)->peerName : "", n);
	*peerNameLen = n;
	return noErr;
}

/* The name a client asked a server for (SNI). */
SEC_API OSStatus
SSLCopyRequestedPeerNameLength(SSLContextRef context, size_t *peerNameLen)
{
	CHECK(context);
	const char *n = CTX(context)->ssl ? SSL_get_servername(CTX(context)->ssl, TLSEXT_NAMETYPE_host_name) : NULL;
	if (!peerNameLen)
		return errSecParam;
	*peerNameLen = n ? strlen(n) : 0;
	return n ? noErr : errSecParam;
}

SEC_API OSStatus
SSLCopyRequestedPeerName(SSLContextRef context, char *peerName, size_t *peerNameLen)
{
	CHECK(context);
	const char *n = CTX(context)->ssl ? SSL_get_servername(CTX(context)->ssl, TLSEXT_NAMETYPE_host_name) : NULL;
	if (!n || !peerName || !peerNameLen)
		return errSecParam;
	if (*peerNameLen < strlen(n))
		return errSSLBufferOverflow;
	memcpy(peerName, n, strlen(n));
	*peerNameLen = strlen(n);
	return noErr;
}

/* --- versions --- */

static int
openssl_version(SSLProtocol p)
{
	switch (p) {
	case kTLSProtocol1: return TLS1_VERSION;
	case kTLSProtocol11: return TLS1_1_VERSION;
	case kTLSProtocol12: return TLS1_2_VERSION;
	case kTLSProtocol13: case kTLSProtocolMaxSupported: return TLS1_3_VERSION;
	case kSSLProtocol3: return SSL3_VERSION;
	case kDTLSProtocol1: return DTLS1_VERSION;
	case kDTLSProtocol12: return DTLS1_2_VERSION;
	default: return 0;
	}
}

/* Whether a context can have a version: TLS's are for streams, DTLS's for datagrams. */
static OSStatus
check_version(struct SSLContext *c, SSLProtocol p)
{
	bool datagram = p == kDTLSProtocol1 || p == kDTLSProtocol12;
	if (datagram != (c->type == kSSLDatagramType))
		return errSSLIllegalParam;
	return openssl_version(p) ? noErr : errSecParam;
}

static SSLProtocol
st_version(int v)
{
	switch (v) {
	case TLS1_VERSION: return kTLSProtocol1;
	case TLS1_1_VERSION: return kTLSProtocol11;
	case TLS1_2_VERSION: return kTLSProtocol12;
	case TLS1_3_VERSION: return kTLSProtocol13;
	case SSL3_VERSION: return kSSLProtocol3;
	case DTLS1_VERSION: return kDTLSProtocol1;
	case DTLS1_2_VERSION: return kDTLSProtocol12;
	default: return kSSLProtocolUnknown;
	}
}

SEC_API OSStatus
SSLSetProtocolVersionMin(SSLContextRef context, SSLProtocol minVersion)
{
	CHECK(context);
	OSStatus st = check_version(CTX(context), minVersion);
	if (st)
		return st;
	CTX(context)->minVersion = minVersion;
	return noErr;
}

SEC_API OSStatus
SSLGetProtocolVersionMin(SSLContextRef context, SSLProtocol *minVersion)
{
	CHECK(context);
	if (!minVersion)
		return errSecParam;
	*minVersion = CTX(context)->minVersion;
	return noErr;
}

SEC_API OSStatus
SSLSetProtocolVersionMax(SSLContextRef context, SSLProtocol maxVersion)
{
	CHECK(context);
	OSStatus st = check_version(CTX(context), maxVersion);
	if (st)
		return st;
	CTX(context)->maxVersion = maxVersion == kTLSProtocolMaxSupported ? kTLSProtocol13 : maxVersion;
	return noErr;
}

SEC_API OSStatus
SSLGetProtocolVersionMax(SSLContextRef context, SSLProtocol *maxVersion)
{
	CHECK(context);
	if (!maxVersion)
		return errSecParam;
	*maxVersion = CTX(context)->maxVersion;
	return noErr;
}

/* (the old per-version switches: a version on widens the range to it) */
SEC_API OSStatus
SSLSetProtocolVersionEnabled(SSLContextRef context, SSLProtocol protocol, Boolean enable)
{
	CHECK(context);
	struct SSLContext *c = CTX(context);
	if (c->type == kSSLDatagramType)
		return errSSLIllegalParam;
	if (protocol == kSSLProtocolAll) {
		c->minVersion = kTLSProtocol1, c->maxVersion = kTLSProtocol13;
		return noErr;
	}
	if (!openssl_version(protocol))
		return errSecParam;
	if (enable) {
		if (openssl_version(protocol) < openssl_version(c->minVersion))
			c->minVersion = protocol;
		if (openssl_version(protocol) > openssl_version(c->maxVersion))
			c->maxVersion = protocol;
	} else if (protocol == c->minVersion && c->minVersion != c->maxVersion) {
		c->minVersion = st_version(openssl_version(protocol) + 1);
	} else if (protocol == c->maxVersion && c->minVersion != c->maxVersion) {
		c->maxVersion = st_version(openssl_version(protocol) - 1);
	}
	return noErr;
}

SEC_API OSStatus
SSLGetProtocolVersionEnabled(SSLContextRef context, SSLProtocol protocol, Boolean *enable)
{
	CHECK(context);
	if (!enable)
		return errSecParam;
	int v = openssl_version(protocol);
	/* (DTLS counts down) */
	if (CTX(context)->type == kSSLDatagramType)
		*enable = v && v <= openssl_version(CTX(context)->minVersion) && v >= openssl_version(CTX(context)->maxVersion);
	else
		*enable = v >= openssl_version(CTX(context)->minVersion) && v <= openssl_version(CTX(context)->maxVersion);
	return noErr;
}

SEC_API OSStatus
SSLSetProtocolVersion(SSLContextRef context, SSLProtocol version)
{
	CHECK(context);
	if (CTX(context)->type == kSSLDatagramType)
		return errSSLIllegalParam;
	CTX(context)->minVersion = kTLSProtocol1;
	CTX(context)->maxVersion = version == kSSLProtocolAll ? kTLSProtocol13 : version;
	return noErr;
}

SEC_API OSStatus
SSLGetProtocolVersion(SSLContextRef context, SSLProtocol *protocol)
{
	CHECK(context);
	if (!protocol)
		return errSecParam;
	*protocol = CTX(context)->maxVersion;
	return noErr;
}

SEC_API OSStatus
SSLGetNegotiatedProtocolVersion(SSLContextRef context, SSLProtocol *protocol)
{
	CHECK(context);
	if (!protocol)
		return errSecParam;
	struct SSLContext *c = CTX(context);
	/* (settled once the server has sent its certificate) */
	*protocol = c->ssl && (SSL_is_init_finished(c->ssl) || c->authReported) &&
	    (c->state == kSSLHandshake || c->state == kSSLConnected) ? st_version(SSL_version(c->ssl))
	                                                            : kSSLProtocolUnknown;
	return noErr;
}

/* --- certificates and trust --- */

SEC_API OSStatus
SSLSetCertificate(SSLContextRef context, CFArrayRef certRefs)
{
	CHECK(context);
	if (CTX(context)->certificates)
		CFRelease(CTX(context)->certificates);
	CTX(context)->certificates = certRefs ? CFArrayCreateCopy(NULL, certRefs) : NULL;
	return noErr;
}

SEC_API OSStatus SSLSetEncryptionCertificate(SSLContextRef context, CFArrayRef certRefs) { return SSLSetCertificate(context, certRefs); }

SEC_API OSStatus
SSLSetClientSideAuthenticate(SSLContextRef context, SSLAuthenticate auth)
{
	CHECK(context);
	CTX(context)->clientAuth = auth;
	return noErr;
}

SEC_API OSStatus
SSLGetClientCertificateState(SSLContextRef context, SSLClientCertificateState *clientState)
{
	CHECK(context);
	if (!clientState)
		return errSecParam;
	struct SSLContext *c = CTX(context);
	X509 *peer = c->ssl && c->side == kSSLServerSide ? SSL_get0_peer_certificate(c->ssl) : NULL;
	*clientState = peer ? kSSLClientCertSent : c->clientAuth != kNeverAuthenticate ? kSSLClientCertRequested : kSSLClientCertNone;
	return noErr;
}

SEC_API OSStatus SSLSetEnableCertVerify(SSLContextRef context, Boolean enableVerify) { CHECK(context); CTX(context)->verify = enableVerify; return noErr; }
SEC_API OSStatus SSLGetEnableCertVerify(SSLContextRef context, Boolean *enableVerify) { CHECK(context); if (!enableVerify) return errSecParam; *enableVerify = CTX(context)->verify; return noErr; }
SEC_API OSStatus SSLSetAllowsExpiredCerts(SSLContextRef context, Boolean allows) { CHECK(context); CTX(context)->allowExpired = allows; return noErr; }
SEC_API OSStatus SSLGetAllowsExpiredCerts(SSLContextRef context, Boolean *allows) { CHECK(context); if (!allows) return errSecParam; *allows = CTX(context)->allowExpired; return noErr; }
SEC_API OSStatus SSLSetAllowsExpiredRoots(SSLContextRef context, Boolean allows) { CHECK(context); return noErr; }
SEC_API OSStatus SSLGetAllowsExpiredRoots(SSLContextRef context, Boolean *allows) { CHECK(context); if (!allows) return errSecParam; *allows = false; return noErr; }
SEC_API OSStatus SSLSetAllowsAnyRoot(SSLContextRef context, Boolean anyRoot) { CHECK(context); CTX(context)->allowAnyRoot = anyRoot; return noErr; }
SEC_API OSStatus SSLGetAllowsAnyRoot(SSLContextRef context, Boolean *anyRoot) { CHECK(context); if (!anyRoot) return errSecParam; *anyRoot = CTX(context)->allowAnyRoot; return noErr; }

SEC_API OSStatus
SSLSetTrustedRoots(SSLContextRef context, CFArrayRef trustedRoots, Boolean replaceExisting)
{
	CHECK(context);
	struct SSLContext *c = CTX(context);
	CFMutableArrayRef a = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
	if (c->anchors && !replaceExisting)
		CFArrayAppendArray(a, c->anchors, CFRangeMake(0, CFArrayGetCount(c->anchors)));
	if (trustedRoots)
		CFArrayAppendArray(a, trustedRoots, CFRangeMake(0, CFArrayGetCount(trustedRoots)));
	if (c->anchors)
		CFRelease(c->anchors);
	c->anchors = a;
	return noErr;
}

SEC_API OSStatus
SSLCopyTrustedRoots(SSLContextRef context, CFArrayRef *trustedRoots)
{
	CHECK(context);
	if (!trustedRoots)
		return errSecParam;
	*trustedRoots = CTX(context)->anchors ? CFRetain(CTX(context)->anchors) : NULL;
	return noErr;
}

/* The peer's chain, as certificates (leaf first). */
static CFArrayRef
peer_chain(struct SSLContext *c)
{
	if (!c->ssl)
		return NULL;
	STACK_OF(X509) *chain = SSL_get_peer_cert_chain(c->ssl);
	X509 *leaf = SSL_get0_peer_certificate(c->ssl);
	CFMutableArrayRef out = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
	int n = chain ? sk_X509_num(chain) : 0;
	/* (a server's chain from the client includes the leaf; a client's from the server doesn't) */
	if (leaf && (!n || X509_cmp(leaf, sk_X509_value(chain, 0)) != 0)) {
		unsigned char *der = NULL;
		int len = i2d_X509(leaf, &der);
		CFDataRef d = len > 0 ? CFDataCreate(NULL, der, len) : NULL;
		OPENSSL_free(der);
		SecCertificateRef cert = d ? SecCertificateCreateWithData(NULL, d) : NULL;
		if (cert) {
			CFArrayAppendValue(out, cert);
			CFRelease(cert);
		}
		if (d)
			CFRelease(d);
	}
	for (int i = 0; i < n; i++) {
		unsigned char *der = NULL;
		int len = i2d_X509(sk_X509_value(chain, i), &der);
		CFDataRef d = len > 0 ? CFDataCreate(NULL, der, len) : NULL;
		OPENSSL_free(der);
		SecCertificateRef cert = d ? SecCertificateCreateWithData(NULL, d) : NULL;
		if (cert) {
			CFArrayAppendValue(out, cert);
			CFRelease(cert);
		}
		if (d)
			CFRelease(d);
	}
	if (!CFArrayGetCount(out)) {
		CFRelease(out);
		return NULL;
	}
	return out;
}

SEC_API OSStatus
SSLCopyPeerCertificates(SSLContextRef context, CFArrayRef *certs)
{
	CHECK(context);
	if (!certs)
		return errSecParam;
	*certs = peer_chain(CTX(context));
	return noErr;
}

static SecTrustRef
make_trust(struct SSLContext *c)
{
	CFArrayRef chain = peer_chain(c);
	if (!chain)
		return NULL;
	CFStringRef host = c->peerName ? CFStringCreateWithCString(NULL, c->peerName, kCFStringEncodingUTF8) : NULL;
	SecPolicyRef policy = SecPolicyCreateSSL(c->side == kSSLClientSide, host);
	SecTrustRef trust = NULL;
	SecTrustCreateWithCertificates(chain, policy, &trust);
	if (trust && c->anchors)
		SecTrustSetAnchorCertificates(trust, c->anchors);
	CFDataRef stapled = trust ? _FinchSSLCopyOCSPResponse((SSLContextRef)c) : NULL;
	if (stapled) {
		SecTrustSetOCSPResponse(trust, stapled);
		CFRelease(stapled);
	}
	if (policy)
		CFRelease(policy);
	if (host)
		CFRelease(host);
	CFRelease(chain);
	return trust;
}

SEC_API OSStatus
SSLCopyPeerTrust(SSLContextRef context, SecTrustRef *trust)
{
	CHECK(context);
	if (!trust)
		return errSecParam;
	*trust = make_trust(CTX(context));
	return noErr;
}

/* (session resumption keys, ALPN, OCSP, certificate authorities: kept) */
SEC_API OSStatus
SSLSetPeerID(SSLContextRef context, const void *peerID, size_t peerIDLen)
{
	CHECK(context);
	free(CTX(context)->peerID);
	CTX(context)->peerID = peerIDLen ? malloc(peerIDLen) : NULL;
	if (peerIDLen)
		memcpy(CTX(context)->peerID, peerID, peerIDLen);
	CTX(context)->peerIDLength = peerIDLen;
	return noErr;
}

SEC_API OSStatus
SSLGetPeerID(SSLContextRef context, const void **peerID, size_t *peerIDLen)
{
	CHECK(context);
	if (!peerID || !peerIDLen)
		return errSecParam;
	*peerID = CTX(context)->peerID;
	*peerIDLen = CTX(context)->peerIDLength;
	return noErr;
}

SEC_API OSStatus
SSLSetALPNProtocols(SSLContextRef context, CFArrayRef protocols)
{
	CHECK(context);
	if (CTX(context)->alpn)
		CFRelease(CTX(context)->alpn);
	CTX(context)->alpn = protocols ? CFArrayCreateCopy(NULL, protocols) : NULL;
	return noErr;
}

SEC_API OSStatus
SSLCopyALPNProtocols(SSLContextRef context, CFArrayRef *protocols)
{
	CHECK(context);
	if (!protocols)
		return errSecParam;
	struct SSLContext *c = CTX(context);
	const unsigned char *p = NULL;
	unsigned int n = 0;
	if (c->ssl)
		SSL_get0_alpn_selected(c->ssl, &p, &n);
	*protocols = NULL;
	if (n) {
		CFStringRef s = CFStringCreateWithBytes(NULL, p, n, kCFStringEncodingUTF8, false);
		*protocols = CFArrayCreate(NULL, (const void **)&s, 1, &kCFTypeArrayCallBacks);
		CFRelease(s);
	}
	return noErr;
}

SEC_API OSStatus SSLSetOCSPResponse(SSLContextRef context, CFDataRef response) { CHECK(context); return noErr; }
SEC_API OSStatus SSLAddDistinguishedName(SSLContextRef context, const void *derDN, size_t derDNLen) { CHECK(context); return noErr; }
SEC_API OSStatus SSLSetCertificateAuthorities(SSLContextRef context, CFTypeRef certificateOrArray, Boolean replaceExisting) { CHECK(context); return noErr; }
SEC_API OSStatus SSLCopyCertificateAuthorities(SSLContextRef context, CFArrayRef *certificates) { CHECK(context); if (certificates) *certificates = NULL; return noErr; }
SEC_API OSStatus SSLCopyDistinguishedNames(SSLContextRef context, CFArrayRef *names) { CHECK(context); if (names) *names = NULL; return noErr; }
SEC_API OSStatus SSLSetDiffieHellmanParams(SSLContextRef context, const void *dhParams, size_t dhParamsLen) { CHECK(context); return noErr; }
SEC_API OSStatus SSLGetDiffieHellmanParams(SSLContextRef context, const void **dhParams, size_t *dhParamsLen) { CHECK(context); if (dhParams) *dhParams = NULL; if (dhParamsLen) *dhParamsLen = 0; return noErr; }
SEC_API OSStatus SSLSetRsaBlinding(SSLContextRef context, Boolean blinding) { CHECK(context); return noErr; }
SEC_API OSStatus SSLGetRsaBlinding(SSLContextRef context, Boolean *blinding) { CHECK(context); if (blinding) *blinding = true; return noErr; }
SEC_API OSStatus SSLSetSessionTicketsEnabled(SSLContextRef context, Boolean enabled) { CHECK(context); CTX(context)->options[kSSLSessionOptionEnableSessionTickets] = enabled; return noErr; }
SEC_API OSStatus SSLSetError(SSLContextRef context, OSStatus status) { CHECK(context); return noErr; }

void
_FinchSSLSetRequestsOCSP(SSLContextRef context, Boolean requests)
{
	CTX(context)->requestsOCSP = requests;
}

Boolean
_FinchSSLCertificateRequested(SSLContextRef context)
{
	return CTX(context)->certificateRequested;
}

CFArrayRef
_FinchSSLCopyRequestedNames(SSLContextRef context)
{
	struct SSLContext *c = CTX(context);
	const STACK_OF(X509_NAME) *names = c->ssl && c->side == kSSLClientSide ? SSL_get0_peer_CA_list(c->ssl) : NULL;
	if (!c->ssl)
		return NULL;
	/* (an empty list when it named none, or didn't ask: as macOS's) */
	CFMutableArrayRef all = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
	for (int i = 0; names && i < sk_X509_NAME_num(names); i++) {
		unsigned char *der = NULL;
		int n = i2d_X509_NAME(sk_X509_NAME_value(names, i), &der);
		if (n <= 0)
			continue;
		CFDataRef d = CFDataCreate(NULL, der, n);
		CFArrayAppendValue(all, d);
		CFRelease(d);
		OPENSSL_free(der);
	}
	return all;
}

CFArrayRef
_FinchSSLCopyPeerSignatureAlgorithms(SSLContextRef context)
{
	struct SSLContext *c = CTX(context);
	/* (of use while a certificate is being chosen, and told only then) */
	int count = c->ssl && !SSL_is_init_finished(c->ssl) ? SSL_get_sigalgs(c->ssl, 0, NULL, NULL, NULL, NULL, NULL) : 0;
	if (count <= 0)
		return NULL;
	CFMutableArrayRef all = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
	for (int i = 0; i < count; i++) {
		unsigned char signature = 0, hash = 0;
		SSL_get_sigalgs(c->ssl, i, NULL, NULL, NULL, &signature, &hash);
		int value = hash << 8 | signature;
		CFNumberRef n = CFNumberCreate(NULL, kCFNumberIntType, &value);
		CFArrayAppendValue(all, n);
		CFRelease(n);
	}
	return all;
}

CFDataRef
_FinchSSLCopyOCSPResponse(SSLContextRef context)
{
	struct SSLContext *c = CTX(context);
	const unsigned char *bytes = NULL;
	long n = c->ssl && c->side == kSSLClientSide ? SSL_get_tlsext_status_ocsp_resp(c->ssl, &bytes) : 0;
	return bytes && n > 0 ? CFDataCreate(NULL, bytes, n) : NULL;
}

Boolean
_FinchSSLExportSecret(SSLContextRef context, const char *label, size_t labelLength, const uint8_t *value,
    size_t valueLength, uint8_t *secret, size_t length)
{
	struct SSLContext *c = CTX(context);
	/* (TLS 1.3's are there as soon as the server's part of the handshake is done) */
	return c->ssl && (SSL_is_init_finished(c->ssl) || SSL_version(c->ssl) == TLS1_3_VERSION) &&
	    SSL_export_keying_material(c->ssl, secret, length, label, labelLength, value, valueLength, value != NULL) == 1;
}

/* --- DTLS --- */

/* (as macOS's: a size can be set, but this one stays) */
enum { DatagramRecordSize = 1400 };

#define CHECK_DATAGRAM(ref)                                                                        \
	do {                                                                                       \
		CHECK(ref);                                                                        \
		if (CTX(ref)->type != kSSLDatagramType)                                            \
			return errSecParam;                                                        \
	} while (0)

SEC_API OSStatus
SSLSetDatagramHelloCookie(SSLContextRef context, const void *cookie, size_t cookieLen)
{
	CHECK_DATAGRAM(context);
	struct SSLContext *c = CTX(context);
	if (cookieLen > sizeof(c->cookie) || (cookieLen && !cookie))
		return errSecParam;
	if (cookieLen)
		memcpy(c->cookie, cookie, cookieLen);
	c->cookieLength = cookieLen;
	return noErr;
}

static int
make_cookie(SSL *ssl, unsigned char *cookie, unsigned int *length)
{
	struct SSLContext *c = SSL_get_ex_data(ssl, context_index());
	memcpy(cookie, c->cookie, c->cookieLength);
	*length = (unsigned)c->cookieLength;
	return 1;
}

static int
check_cookie(SSL *ssl, const unsigned char *cookie, unsigned int length)
{
	struct SSLContext *c = SSL_get_ex_data(ssl, context_index());
	return length == c->cookieLength && !CRYPTO_memcmp(cookie, c->cookie, length);
}

SEC_API OSStatus SSLSetMaxDatagramRecordSize(SSLContextRef context, size_t maxSize) { CHECK_DATAGRAM(context); return noErr; }

SEC_API OSStatus
SSLGetMaxDatagramRecordSize(SSLContextRef context, size_t *maxSize)
{
	CHECK_DATAGRAM(context);
	if (!maxSize)
		return errSecParam;
	*maxSize = DatagramRecordSize;
	return noErr;
}

SEC_API OSStatus
SSLGetDatagramWriteSize(SSLContextRef context, size_t *bufSize)
{
	CHECK_DATAGRAM(context);
	if (!bufSize)
		return errSecParam;
	struct SSLContext *c = CTX(context);
	/* (before there's a cipher: less its record header and the most a cipher adds) */
	size_t size = c->state == kSSLConnected ? DTLS_get_data_mtu(c->ssl) : 0;
	*bufSize = size ? size : DatagramRecordSize - 13 - 60;
	return noErr;
}

/* When SSLHandshake is to be called if nothing comes: false if there's nothing to wait for. */
SEC_API Boolean
_FinchSSLGetTimeout(SSLContextRef context, double *seconds)
{
	struct SSLContext *c = CTX(context);
	struct timeval left;
	if (c->type != kSSLDatagramType || c->state != kSSLHandshake || !c->ssl || DTLSv1_get_timeout(c->ssl, &left) != 1)
		return false;
	*seconds = (double)left.tv_sec + left.tv_usec / 1e6;
	return true;
}

/* --- cipher suites (their IANA numbers, as Secure Transport's are) --- */

static SSL_CTX *
cipher_ctx(void)
{
	static SSL_CTX *ctx;
	static dispatch_once_t once;
	dispatch_once(&once, ^{
		ctx = SSL_CTX_new(TLS_method());
	});
	return ctx;
}

/* What Secure Transport says it supports, in its order. (OpenSSL lacks some of the weakest:
 * those are never agreed on.) */
static const SSLCipherSuite supported[] = {
	0xc02c, 0xc02b, 0xc024, 0xc023, 0xc00a, 0xc009, 0xc008, 0xc030, 0xc02f, 0xc028,
	0xc027, 0xc014, 0xc013, 0xc012, 0xc02e, 0xc02d, 0xc026, 0xc025, 0xc005, 0xc004,
	0xc003, 0xc032, 0xc031, 0xc02a, 0xc029, 0xc00f, 0xc00e, 0xc00d, 0x009f, 0x009e,
	0x006b, 0x0067, 0x0039, 0x0033, 0x0016, 0x009d, 0x009c, 0x003d, 0x003c, 0x0035,
	0x002f, 0x000a, 0x1301, 0x1302, 0x1303, 0x00a7, 0x00a6, 0x006c, 0x006d, 0x0034,
	0x003a, 0x001b, 0xc006, 0xc010, 0xc001, 0xc00b, 0x00af, 0x00ae, 0x008d, 0x008c,
	0x008b, 0x00b1, 0x00b0, 0x002c, 0x003b, 0x0002, 0x0001,
};
/* Those it offers unless the app chooses; with DHE ones only if the app asks. */
static const SSLCipherSuite usual[] = {
	0xc02c, 0xc02b, 0xc024, 0xc023, 0xc00a, 0xc009, 0xc008, 0xc030, 0xc02f, 0xc028,
	0xc027, 0xc014, 0xc013, 0xc012, 0x009f, 0x009e, 0x006b, 0x0067, 0x0039, 0x0033,
	0x0016, 0x009d, 0x009c, 0x003d, 0x003c, 0x0035, 0x002f, 0x000a,
};

static bool
is_dhe(SSLCipherSuite suite)
{
	return suite == 0x9f || suite == 0x9e || suite == 0x6b || suite == 0x67 || suite == 0x39 || suite == 0x33 || suite == 0x16;
}

static OSStatus
give_suites(const SSLCipherSuite *from, size_t count, bool dhe, SSLCipherSuite *ciphers, size_t *numCiphers)
{
	size_t n = 0;
	for (size_t i = 0; i < count; i++)
		n += dhe || !is_dhe(from[i]);
	if (ciphers && *numCiphers < n)
		return errSSLBufferOverflow;
	*numCiphers = n;
	for (size_t i = 0, k = 0; ciphers && i < count; i++)
		if (dhe || !is_dhe(from[i]))
			ciphers[k++] = from[i];
	return noErr;
}

SEC_API OSStatus
SSLGetNumberSupportedCiphers(SSLContextRef context, size_t *numCiphers)
{
	CHECK(context);
	return numCiphers ? give_suites(supported, sizeof supported / sizeof *supported, true, NULL, numCiphers) : errSecParam;
}

SEC_API OSStatus
SSLGetSupportedCiphers(SSLContextRef context, SSLCipherSuite *ciphers, size_t *numCiphers)
{
	CHECK(context);
	return ciphers && numCiphers ? give_suites(supported, sizeof supported / sizeof *supported, true, ciphers, numCiphers) : errSecParam;
}

/* Private, as Apple's (CUPS uses it). Either way the app's own choice of suites is forgotten. */
SEC_API OSStatus SSLSetDHEEnabled(SSLContextRef context, Boolean enabled);
SEC_API OSStatus
SSLSetDHEEnabled(SSLContextRef context, Boolean enabled)
{
	CHECK(context);
	CTX(context)->dhe = enabled;
	return SSLSetEnabledCiphers(context, NULL, 0);
}
SEC_API OSStatus SSLGetDHEEnabled(SSLContextRef context, Boolean *enabled);
SEC_API OSStatus
SSLGetDHEEnabled(SSLContextRef context, Boolean *enabled)
{
	CHECK(context);
	if (!enabled)
		return errSecParam;
	*enabled = CTX(context)->dhe;
	return noErr;
}

SEC_API OSStatus
SSLSetEnabledCiphers(SSLContextRef context, const SSLCipherSuite *ciphers, size_t numCiphers)
{
	CHECK(context);
	free(CTX(context)->enabled);
	CTX(context)->enabled = numCiphers ? malloc(numCiphers * sizeof(SSLCipherSuite)) : NULL;
	if (numCiphers)
		memcpy(CTX(context)->enabled, ciphers, numCiphers * sizeof(SSLCipherSuite));
	CTX(context)->enabledCount = numCiphers;
	return noErr;
}

SEC_API OSStatus
SSLGetNumberEnabledCiphers(SSLContextRef context, size_t *numCiphers)
{
	CHECK(context);
	if (!numCiphers)
		return errSecParam;
	if (CTX(context)->enabled)
		*numCiphers = CTX(context)->enabledCount;
	else
		return give_suites(usual, sizeof usual / sizeof *usual, CTX(context)->dhe, NULL, numCiphers);
	return noErr;
}

SEC_API OSStatus
SSLGetEnabledCiphers(SSLContextRef context, SSLCipherSuite *ciphers, size_t *numCiphers)
{
	CHECK(context);
	if (!ciphers || !numCiphers)
		return errSecParam;
	if (!CTX(context)->enabled)
		return give_suites(usual, sizeof usual / sizeof *usual, CTX(context)->dhe, ciphers, numCiphers);
	if (*numCiphers < CTX(context)->enabledCount)
		return errSSLBufferOverflow;
	memcpy(ciphers, CTX(context)->enabled, CTX(context)->enabledCount * sizeof(SSLCipherSuite));
	*numCiphers = CTX(context)->enabledCount;
	return noErr;
}

SEC_API OSStatus
SSLGetNegotiatedCipher(SSLContextRef context, SSLCipherSuite *cipherSuite)
{
	CHECK(context);
	if (!cipherSuite)
		return errSecParam;
	const SSL_CIPHER *c = CTX(context)->ssl ? SSL_get_current_cipher(CTX(context)->ssl) : NULL;
	if (!c && CTX(context)->ssl && CTX(context)->authReported)
		c = SSL_get_pending_cipher(CTX(context)->ssl);
	*cipherSuite = c ? (SSLCipherSuite)SSL_CIPHER_get_protocol_id(c) : SSL_NULL_WITH_NULL_NULL;
	return c ? noErr : errSecBadReq;
}

/* The OpenSSL cipher lists for enabled IANA suites (TLS 1.2 names, TLS 1.3 suites). */
static bool
is_address(const char *name)
{
	char text[INET6_ADDRSTRLEN + 1];
	unsigned char bytes[16];
	size_t length = strcspn(name, "%");
	if (length >= sizeof(text))
		return false;
	memcpy(text, name, length);
	text[length] = 0;
	return inet_pton(AF_INET, text, bytes) == 1 || inet_pton(AF_INET6, text, bytes) == 1;
}

static void
apply_ciphers(struct SSLContext *c)
{
	if (!c->enabled) {
		if (!c->dhe)
			SSL_set_cipher_list(c->ssl, "DEFAULT:!kDHE");
		return;
	}
	STACK_OF(SSL_CIPHER) *all = SSL_CTX_get_ciphers(cipher_ctx());
	char list12[4096] = "", list13[1024] = "";
	for (size_t i = 0; i < c->enabledCount; i++)
		for (int k = 0; all && k < sk_SSL_CIPHER_num(all); k++) {
			const SSL_CIPHER *sc = sk_SSL_CIPHER_value(all, k);
			if (SSL_CIPHER_get_protocol_id(sc) != c->enabled[i])
				continue;
			bool v13 = !strcmp(SSL_CIPHER_get_version(sc), "TLSv1.3");
			char *list = v13 ? list13 : list12;
			size_t size = v13 ? sizeof list13 : sizeof list12;
			if (*list)
				strlcat(list, ":", size);
			strlcat(list, SSL_CIPHER_get_name(sc), size);
		}
	if (*list12)
		SSL_set_cipher_list(c->ssl, list12);
	if (*list13)
		SSL_set_ciphersuites(c->ssl, list13);
}

/* --- pre-shared keys (RFC 4279) --- */

static bool
is_psk(const SSL_CIPHER *cipher)
{
	int nid = cipher ? SSL_CIPHER_get_auth_nid(cipher) : NID_undef;
	return nid == NID_auth_psk;
}

/* As macOS's: with keys only suites that use them are offered, those the app chose or this one,
 * and in TLS 1.2 at most. */
static OSStatus
apply_pre_shared_keys(struct SSLContext *c)
{
	char list[1024] = "";
	STACK_OF(SSL_CIPHER) *all = SSL_CTX_get_ciphers(cipher_ctx());
	for (size_t i = 0; i < c->enabledCount; i++)
		for (int k = 0; all && k < sk_SSL_CIPHER_num(all); k++) {
			const SSL_CIPHER *sc = sk_SSL_CIPHER_value(all, k);
			if (!is_psk(sc) || SSL_CIPHER_get_protocol_id(sc) != c->enabled[i])
				continue;
			if (*list)
				strlcat(list, ":", sizeof list);
			strlcat(list, SSL_CIPHER_get_name(sc), sizeof list);
		}
	if (SSL_set_cipher_list(c->ssl, *list ? list : "PSK-AES128-GCM-SHA256") != 1)
		return errSSLBadConfiguration;
	if (c->type == kSSLDatagramType)
		return noErr;
	if (openssl_version(c->minVersion) > TLS1_2_VERSION)
		return errSSLHandshakeFail;
	if (openssl_version(c->maxVersion) > TLS1_2_VERSION)
		SSL_set_max_proto_version(c->ssl, TLS1_2_VERSION);
	return noErr;
}

static unsigned int
copy_key(struct SSLContext *c, const void *identity, size_t length, unsigned char *key, unsigned int room)
{
	for (CFIndex i = 0; i + 1 < CFArrayGetCount(c->preSharedKeys); i += 2) {
		CFDataRef k = CFArrayGetValueAtIndex(c->preSharedKeys, i), name = CFArrayGetValueAtIndex(c->preSharedKeys, i + 1);
		if ((size_t)CFDataGetLength(name) != length || memcmp(CFDataGetBytePtr(name), identity, length))
			continue;
		if (CFDataGetLength(k) > (CFIndex)room)
			return 0;
		CFDataGetBytes(k, CFRangeMake(0, CFDataGetLength(k)), key);
		return (unsigned)CFDataGetLength(k);
	}
	return 0;
}

static unsigned int
client_key(SSL *ssl, const char *hint, char *identity, unsigned int identityRoom, unsigned char *key, unsigned int room)
{
	struct SSLContext *c = SSL_get_ex_data(ssl, context_index());
	CFDataRef chosen = NULL;
	if (c->pskCallback) {
		CFDataRef told = hint ? CFDataCreate(NULL, (const UInt8 *)hint, (CFIndex)strlen(hint)) : NULL;
		chosen = c->pskCallback((SSLContextRef)c, told, c->pskContext);
		if (told)
			CFRelease(told);
	} else if (CFArrayGetCount(c->preSharedKeys) > 1) {
		chosen = CFRetain(CFArrayGetValueAtIndex(c->preSharedKeys, 1));
	}
	if (!chosen)
		return 0;
	unsigned int length = 0;
	size_t n = (size_t)CFDataGetLength(chosen);
	/* (OpenSSL takes a C string; a name with a zero in it can't be told) */
	if (n < identityRoom && !memchr(CFDataGetBytePtr(chosen), 0, n)) {
		memcpy(identity, CFDataGetBytePtr(chosen), n);
		identity[n] = '\0';
		length = copy_key(c, identity, n, key, room);
	}
	CFRelease(chosen);
	return length;
}

static unsigned int
server_key(SSL *ssl, const char *identity, unsigned char *key, unsigned int room)
{
	return copy_key(SSL_get_ex_data(ssl, context_index()), identity, strlen(identity), key, room);
}

static int
client_certificate(SSL *ssl, X509 **certificate, EVP_PKEY **privateKey)
{
	struct SSLContext *c = SSL_get_ex_data(ssl, context_index());
	if (!c || !c->clientIdentityCallback)
		return 0;
	c->certificateRequested = true;
	CFArrayRef certificates = NULL;
	OSStatus status = c->clientIdentityCallback((SSLContextRef)c, &certificates, c->clientIdentityContext);
	/* (an identity still being chosen: the handshake stops here until it's called again) */
	if (status == errSSLWouldBlock)
		return -1;
	if (status != noErr || !certificates || CFArrayGetCount(certificates) == 0) {
		if (certificates)
			CFRelease(certificates);
		return 0;
	}
	CFTypeRef first = CFArrayGetValueAtIndex(certificates, 0);
	SecCertificateRef cert = NULL;
	SecKeyRef key = NULL;
	if (first && CFGetTypeID(first) == SecIdentityGetTypeID()) {
		SecIdentityCopyCertificate((SecIdentityRef)first, &cert);
		SecIdentityCopyPrivateKey((SecIdentityRef)first, &key);
	}
	X509 *x509 = cert ? _SecCertificateGetX509(cert) : NULL;
	EVP_PKEY *pkey = key ? _SecKeyGetEVP(key) : NULL;
	int result = 0;
	if (x509 && pkey && X509_up_ref(x509) == 1) {
		if (EVP_PKEY_up_ref(pkey) == 1) {
			*certificate = x509;
			*privateKey = pkey;
			for (CFIndex i = 1; i < CFArrayGetCount(certificates); i++) {
				CFTypeRef item = CFArrayGetValueAtIndex(certificates, i);
				if (item && CFGetTypeID(item) == SecCertificateGetTypeID())
					SSL_add1_chain_cert(ssl, _SecCertificateGetX509((SecCertificateRef)item));
			}
			result = 1;
		} else {
			X509_free(x509);
		}
	}
	if (cert)
		CFRelease(cert);
	if (key)
		CFRelease(key);
	CFRelease(certificates);
	return result;
}

static int
select_alpn(SSL *ssl, const unsigned char **out, unsigned char *outLength,
	const unsigned char *offered, unsigned int offeredLength, void *context)
{
	struct SSLContext *c = context;
	/* (QUIC has no connection without a protocol both sides know: RFC 9001, 8.1) */
	int none = c && c->quic ? SSL_TLSEXT_ERR_ALERT_FATAL : SSL_TLSEXT_ERR_NOACK;
	if (!c || !c->alpn || CFArrayGetCount(c->alpn) == 0)
		return none;
	unsigned char supported[1024];
	size_t at = 0;
	for (CFIndex i = 0; i < CFArrayGetCount(c->alpn); i++) {
		char protocol[256];
		if (!CFStringGetCString(CFArrayGetValueAtIndex(c->alpn, i), protocol, sizeof(protocol),
		    kCFStringEncodingUTF8))
			continue;
		size_t length = strlen(protocol);
		if (!length || length > 255 || at + length + 1 > sizeof(supported))
			continue;
		supported[at++] = (unsigned char)length;
		memcpy(supported + at, protocol, length);
		at += length;
	}
	unsigned char *selected = NULL;
	unsigned char selectedLength = 0;
	int status = SSL_select_next_proto(&selected, &selectedLength, supported, (unsigned int)at,
	    offered, offeredLength);
	if (status != OPENSSL_NPN_NEGOTIATED)
		return none;
	*out = selected;
	*outLength = selectedLength;
	return SSL_TLSEXT_ERR_OK;
}

/* --- the connection --- */

/* What of the peer's is to be judged as Secure Transport judges it; NULL if the status is known already. */
static SecTrustRef
trust_to_judge(struct SSLContext *c, OSStatus *status)
{
	*status = noErr;
	if (!c->verify || c->allowAnyRoot)
		return NULL;
	/* (the key both have says who they are) */
	if (c->preSharedKeys && is_psk(SSL_get_current_cipher(c->ssl)))
		return NULL;
	if (c->side == kSSLServerSide && c->clientAuth == kNeverAuthenticate)
		return NULL;
	SecTrustRef trust = make_trust(c);
	if (!trust && !(c->side == kSSLServerSide && c->clientAuth != kAlwaysAuthenticate))
		*status = errSSLXCertChainInvalid;
	return trust;
}

static OSStatus
judge(SecTrustRef trust, bool allowExpired)
{
	CFErrorRef error = NULL;
	bool ok = SecTrustEvaluateWithError(trust, &error);
	OSStatus st = noErr;
	if (!ok) {
		CFIndex code = error ? CFErrorGetCode(error) : 0;
		st = code == errSecCertificateExpired ? errSSLCertExpired
		     : code == errSecHostNameMismatch ? errSSLHostNameMismatch
		     : code == errSecNotTrusted       ? errSSLUnknownRootCert
		                                      : errSSLXCertChainInvalid;
		if (st == errSSLCertExpired && allowExpired)
			st = noErr;
	}
	if (error)
		CFRelease(error);
	CFRelease(trust);
	return st;
}

/* The peer's certificates judged; false if that isn't done yet. For a caller that mustn't wait (one
 * with a resume block) another thread does it, as macOS's trustd does, and then has it call again. */
static bool
judge_peer(struct SSLContext *c, OSStatus *status)
{
	if (c->judgement) {
		if (!atomic_load(&c->judgement->done))
			return false;
		*status = c->judgement->status;
		return true;
	}
	SecTrustRef trust = trust_to_judge(c, status);
	if (!trust)
		return true;
	bool allowExpired = c->allowExpired;
	void (^resume)(void) = _FinchSecProtocolCopyResumeHandler((SSLContextRef)c);
	Judgement *j = resume ? calloc(1, sizeof(*j)) : NULL;
	if (!j) {
		if (resume)
			Block_release(resume);
		*status = judge(trust, allowExpired);
		return true;
	}
	j->references = 2;
	j->status = errSSLXCertChainInvalid;
	c->judgement = j;
	dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^{
		j->status = judge(trust, allowExpired);
		atomic_store(&j->done, true);
		release_judgement(j);
		resume();
		Block_release(resume);
	});
	return false;
}

/* OpenSSL has the peer's certificates. A client that is to judge them itself gets them now: the
 * handshake stops here (SSL_ERROR_WANT_RETRY_VERIFY) until it calls SSLHandshake again. */
static int
verify_peer(X509_STORE_CTX *store, void *info)
{
	struct SSLContext *c = info;
	if (c->side != kSSLClientSide)
		return 1;
	if (c->refused) {
		/* (its alert is certificate_unknown, as macOS's) */
		X509_STORE_CTX_set_error(store, X509_V_ERR_NO_EXPLICIT_POLICY);
		return 0;
	}
	if (c->options[kSSLSessionOptionBreakOnServerAuth]) {
		/* (more of the handshake may come, and bring us here again, before QUIC's judge answers) */
		if (c->quic ? c->answered : c->authReported)
			return 1;
		if (c->quic)
			c->authReported = true;
		return SSL_set_retry_verify(c->ssl);
	}
	if (!judge_peer(c, &c->verdict))
		return SSL_set_retry_verify(c->ssl);
	c->judged = true;
	if (!c->verdict)
		return 1;
	X509_STORE_CTX_set_error(store, c->verdict == errSSLCertExpired ? X509_V_ERR_CERT_HAS_EXPIRED
	                                : c->verdict == errSSLHostNameMismatch ? X509_V_ERR_HOSTNAME_MISMATCH
	                                : c->quic && c->verdict == errSSLUnknownRootCert ? X509_V_ERR_UNABLE_TO_GET_ISSUER_CERT_LOCALLY
	                                                                     : X509_V_ERR_CERT_UNTRUSTED);
	return 0;
}

static OSStatus
setup(struct SSLContext *c)
{
	if (c->ssl)
		return noErr;
	if (!io_method) {
		BIO_METHOD *m = BIO_meth_new(BIO_get_new_index() | BIO_TYPE_SOURCE_SINK, "SecureTransport");
		BIO_meth_set_read(m, io_read);
		BIO_meth_set_write(m, io_write);
		BIO_meth_set_ctrl(m, io_ctrl);
		BIO_meth_set_create(m, io_create);
		io_method = m;
	}
	bool datagram = c->type == kSSLDatagramType;
	c->ctx = SSL_CTX_new(datagram ? (c->side == kSSLServerSide ? DTLS_server_method() : DTLS_client_method())
	                              : (c->side == kSSLServerSide ? TLS_server_method() : TLS_client_method()));
	if (!c->ctx)
		return errSSLInternal;
	if (datagram) {
		/* (OpenSSL allows DTLS 1.0's hashes at level 0 alone) */
		if (c->minVersion == kDTLSProtocol1)
			SSL_CTX_set_security_level(c->ctx, 0);
		SSL_CTX_set_options(c->ctx, SSL_OP_NO_QUERY_MTU | SSL_OP_NO_RENEGOTIATION);
		if (c->side == kSSLServerSide && c->cookieLength) {
			SSL_CTX_set_options(c->ctx, SSL_OP_COOKIE_EXCHANGE);
			SSL_CTX_set_cookie_generate_cb(c->ctx, make_cookie);
			SSL_CTX_set_cookie_verify_cb(c->ctx, check_cookie);
		}
	}
	SSL_CTX_set_min_proto_version(c->ctx, openssl_version(c->minVersion));
	SSL_CTX_set_max_proto_version(c->ctx, openssl_version(c->maxVersion));
	if (!c->renegotiationEnabled)
		SSL_CTX_set_options(c->ctx, SSL_OP_NO_RENEGOTIATION);
	/* A client judges the server by SecTrust before it sends anything more; a server judges a
	   client's certificates when the handshake is done. */
	SSL_CTX_set_cert_verify_callback(c->ctx, verify_peer, c);
	SSL_CTX_set_verify(c->ctx, c->side == kSSLClientSide ? SSL_VERIFY_PEER : SSL_VERIFY_NONE, NULL);
	if (!c->options[kSSLSessionOptionEnableSessionTickets])
		SSL_CTX_set_options(c->ctx, SSL_OP_NO_TICKET);
	if (c->side == kSSLServerSide && c->alpn)
		SSL_CTX_set_alpn_select_cb(c->ctx, select_alpn, c);
	if (c->clientIdentityCallback)
		SSL_CTX_set_client_cert_cb(c->ctx, client_certificate);
	c->ssl = SSL_new(c->ctx);
	if (!c->ssl)
		return errSSLInternal;
	if (c->side == kSSLServerSide && c->clientAuth != kNeverAuthenticate)
		SSL_set_verify(c->ssl, SSL_VERIFY_PEER | (c->clientAuth == kAlwaysAuthenticate ? SSL_VERIFY_FAIL_IF_NO_PEER_CERT : 0),
		               NULL);
	if (c->side == kSSLServerSide && c->clientAuth != kNeverAuthenticate)
		SSL_set_verify_result(c->ssl, X509_V_OK);
	SSL_set_ex_data(c->ssl, context_index(), c);
	if (c->requestsOCSP && c->side == kSSLClientSide)
		SSL_set_tlsext_status_type(c->ssl, TLSEXT_STATUSTYPE_ocsp);
	if (c->fallbackAttempt)
		SSL_set_mode(c->ssl, SSL_MODE_SEND_FALLBACK_SCSV);
	if (datagram)
		SSL_set_mtu(c->ssl, DatagramRecordSize);
	if (c->preSharedKeys) {
		OSStatus st = apply_pre_shared_keys(c);
		if (st)
			return st;
		if (c->side == kSSLServerSide) {
			SSL_set_psk_server_callback(c->ssl, server_key);
			char hint[PSK_MAX_IDENTITY_LEN + 1];
			CFIndex n = c->pskHint ? CFDataGetLength(c->pskHint) : 0;
			if (n && n < (CFIndex)sizeof hint) {
				CFDataGetBytes(c->pskHint, CFRangeMake(0, n), (UInt8 *)hint);
				hint[n] = '\0';
				SSL_use_psk_identity_hint(c->ssl, hint);
			}
		} else {
			SSL_set_psk_client_callback(c->ssl, client_key);
		}
	} else {
		apply_ciphers(c);
	}
	/* (an address isn't a server's name: RFC 6066, 3) */
	if (c->peerName && c->side == kSSLClientSide && !is_address(c->peerName))
		SSL_set_tlsext_host_name(c->ssl, c->peerName);
	if (c->side == kSSLClientSide && c->alpn && CFArrayGetCount(c->alpn)) {
		unsigned char wire[1024];
		size_t at = 0;
		for (CFIndex i = 0; i < CFArrayGetCount(c->alpn); i++) {
			char p[256];
			if (!CFStringGetCString(CFArrayGetValueAtIndex(c->alpn, i), p, sizeof p, kCFStringEncodingUTF8))
				continue;
			size_t n = strlen(p);
			if (!n || at + n + 1 > sizeof wire)
				continue;
			wire[at++] = (unsigned char)n;
			memcpy(wire + at, p, n);
			at += n;
		}
		if (at)
			SSL_set_alpn_protos(c->ssl, wire, (unsigned)at);
	}
	/* our certificate: the identity's, then the intermediates */
	if (c->certificates && CFArrayGetCount(c->certificates)) {
		CFTypeRef first = CFArrayGetValueAtIndex(c->certificates, 0);
		if (CFGetTypeID(first) == SecIdentityGetTypeID()) {
			SecCertificateRef cert = NULL;
			SecKeyRef key = NULL;
			SecIdentityCopyCertificate((SecIdentityRef)first, &cert);
			SecIdentityCopyPrivateKey((SecIdentityRef)first, &key);
			if (cert && key) {
				SSL_use_certificate(c->ssl, _SecCertificateGetX509(cert));
				SSL_use_PrivateKey(c->ssl, _SecKeyGetEVP(key));
			}
			if (cert)
				CFRelease(cert);
			if (key)
				CFRelease(key);
			for (CFIndex i = 1; i < CFArrayGetCount(c->certificates); i++) {
				CFTypeRef o = CFArrayGetValueAtIndex(c->certificates, i);
				if (CFGetTypeID(o) == SecCertificateGetTypeID())
					SSL_add1_chain_cert(c->ssl, _SecCertificateGetX509((SecCertificateRef)o));
			}
		}
	} else if (c->side == kSSLServerSide && !c->preSharedKeys && !datagram) {
		return errSSLBadConfiguration; /* (over DTLS the client is told there's no suite, as macOS's) */
	}
	if (!c->quic) {
		BIO *bio = BIO_new(io_method);
		BIO_set_data(bio, c);
		SSL_set_bio(c->ssl, bio, bio);
	}
	if (c->side == kSSLServerSide)
		SSL_set_accept_state(c->ssl);
	else
		SSL_set_connect_state(c->ssl);
	return noErr;
}

/* The context's TLS for a QUIC connection, not yet started; NULL with a status if it can't be. */
SSL *
_SecTransportStartQUIC(SSLContextRef context, OSStatus *status)
{
	struct SSLContext *c = CTX(context);
	*status = errSSLBadConfiguration;
	if (c->ssl || openssl_version(c->maxVersion) < TLS1_3_VERSION)
		return NULL;
	c->quic = true;
	c->minVersion = c->maxVersion = kTLSProtocol13;
	*status = setup(c);
	c->state = kSSLHandshake;
	return *status ? NULL : c->ssl;
}

/* The app's judge has accepted the server's certificates. */
void _SecTransportAcceptPeer(SSLContextRef context) { CTX(context)->answered = true; }

/* What was wrong with the peer's certificates, if they were judged here. */
OSStatus _SecTransportVerdict(SSLContextRef context) { return CTX(context)->verdict; }

/* Another thread is judging them (judge_peer), and will have the handshake go on. */
bool
_SecTransportIsJudging(SSLContextRef context)
{
	struct SSLContext *c = CTX(context);
	return c->judgement && !c->judged;
}

/* The app's judge has refused the server's certificates: the next SSLHandshake says so and fails. */
SEC_API void _FinchSSLRefusePeer(SSLContextRef context) { CTX(context)->refused = true; }

/* What an OpenSSL result is as a Secure Transport status. */
static OSStatus
status_of(struct SSLContext *c, int r)
{
	int e = SSL_get_error(c->ssl, r);
	switch (e) {
	case SSL_ERROR_NONE: return noErr;
	case SSL_ERROR_WANT_READ:
	case SSL_ERROR_WANT_X509_LOOKUP:
	case SSL_ERROR_WANT_WRITE: return errSSLWouldBlock;
	case SSL_ERROR_ZERO_RETURN: return errSSLClosedGraceful;
	case SSL_ERROR_SYSCALL:
		ERR_clear_error();
		if (c->ioStatus && c->ioStatus != errSSLWouldBlock)
			return c->ioStatus;
		return errSSLClosedAbort;
	default: {
		/* (what the TLS library made of it: what its ciphers said comes before) */
		unsigned long err = ERR_get_error(), next;
		while (ERR_GET_LIB(err) != ERR_LIB_SSL && (next = ERR_get_error()))
			err = next;
		ERR_clear_error();
		int reason = ERR_GET_REASON(err);
		if (reason == SSL_R_UNSUPPORTED_PROTOCOL || reason == SSL_R_WRONG_VERSION_NUMBER || reason == SSL_R_TLSV1_ALERT_PROTOCOL_VERSION)
			return errSSLPeerProtocolVersion;
		if (reason == SSL_R_NO_SHARED_CIPHER || reason == SSL_R_PEER_DID_NOT_RETURN_A_CERTIFICATE)
			return errSSLHandshakeFail;
		if (reason == SSL_R_PSK_IDENTITY_NOT_FOUND)
			return c->side == kSSLServerSide ? errSSLUnknownPSKIdentity : errSSLHandshakeFail;
		if (reason == SSL_AD_REASON_OFFSET + SSL_AD_UNKNOWN_PSK_IDENTITY)
			return errSSLUnknownPSKIdentity;
		if (reason == SSL_R_DECRYPTION_FAILED_OR_BAD_RECORD_MAC)
			return errSSLBadRecordMac;
		if (reason == SSL_R_SSLV3_ALERT_BAD_RECORD_MAC)
			return errSSLPeerBadRecordMac;
		if (reason == SSL_R_SSLV3_ALERT_UNEXPECTED_MESSAGE)
			return errSSLUnexpectedMessage;
		if (reason == SSL_R_SSLV3_ALERT_CERTIFICATE_UNKNOWN)
			return errSSLPeerCertUnknown;
		if (reason == SSL_R_SSLV3_ALERT_HANDSHAKE_FAILURE)
			return errSSLPeerHandshakeFail;
		if (reason == SSL_R_TLSV1_ALERT_UNKNOWN_CA)
			return errSSLPeerUnknownCA;
		if (reason == SSL_R_SSLV3_ALERT_BAD_CERTIFICATE)
			return errSSLPeerBadCert;
		return errSSLProtocol;
	}
	}
}

SEC_API OSStatus
SSLHandshake(SSLContextRef context)
{
	CHECK(context);
	struct SSLContext *c = CTX(context);
	if (c->state == kSSLClosed || c->state == kSSLAborted)
		return errSSLClosedAbort;
	if (c->state == kSSLConnected)
		return noErr;
	OSStatus st = setup(c);
	if (st)
		return st;
	c->state = kSSLHandshake;
	if (!SSL_is_init_finished(c->ssl)) {
		/* OpenSSL's errors wait in a queue of the thread's, and one that is left there, of another
		   connection's or a certificate's, would be taken for this call's: here, and below. */
		ERR_clear_error();
		if (c->type == kSSLDatagramType && DTLSv1_handle_timeout(c->ssl) < 0 && (st = status_of(c, -1)) != errSSLWouldBlock) {
			c->state = kSSLAborted;
			return st;
		}
		ERR_clear_error();
		int r = SSL_do_handshake(c->ssl);
		if (r != 1) {
			if (SSL_get_error(c->ssl, r) == SSL_ERROR_WANT_RETRY_VERIFY) {
				if (c->judgement)
					return errSSLWouldBlock;
				c->authReported = true;
				return errSSLPeerAuthCompleted;
			}
			st = status_of(c, r);
			if (c->verdict)
				st = c->verdict;
			else if (c->refused)
				st = errSSLBadCert;
			if (st != errSSLWouldBlock)
				c->state = kSSLAborted;
			return st;
		}
	}
	/* done: the peer's certificates, judged by the caller (asked to break) or here, if they
	   weren't on the way (a resumed session sends none) */
	bool asked = c->side == kSSLClientSide ? c->options[kSSLSessionOptionBreakOnServerAuth]
	                                       : c->options[kSSLSessionOptionBreakOnClientAuth];
	if (c->preSharedKeys && is_psk(SSL_get_current_cipher(c->ssl)))
		asked = false;
	if (asked && !c->authReported) {
		c->authReported = true;
		return errSSLPeerAuthCompleted;
	}
	if (!asked && !c->judged) {
		if (!judge_peer(c, &st))
			return errSSLWouldBlock;
		c->judged = true;
		if (st) {
			c->state = kSSLAborted;
			return st;
		}
	}
	c->state = kSSLConnected;
	return noErr;
}

SEC_API OSStatus SSLReHandshake(SSLContextRef context) { CHECK(context); return errSecUnimplemented; }

SEC_API OSStatus
SSLWrite(SSLContextRef context, const void *data, size_t dataLength, size_t *processed)
{
	CHECK(context);
	struct SSLContext *c = CTX(context);
	if (processed)
		*processed = 0;
	/* (the peer having ended its side doesn't end ours) */
	if (c->state != kSSLConnected && !(c->state == kSSLClosed && c->peerEnded && !c->ended)) {
		OSStatus st = SSLHandshake(context);
		if (st)
			return st == errSSLPeerAuthCompleted ? errSSLWouldBlock : st;
	}
	size_t done = 0;
	if (c->type == kSSLDatagramType && dataLength > SSL3_RT_MAX_PLAIN_LENGTH)
		return errSSLBufferOverflow;
	while (done < dataLength) {
		size_t n = 0;
		ERR_clear_error();
		int r = SSL_write_ex(c->ssl, (const char *)data + done, dataLength - done, &n);
		if (r != 1) {
			if (processed)
				*processed = done;
			OSStatus st = status_of(c, r);
			if (st != errSSLWouldBlock)
				c->state = kSSLAborted;
			return st;
		}
		done += n;
	}
	if (processed)
		*processed = done;
	return noErr;
}

SEC_API OSStatus
SSLRead(SSLContextRef context, void *data, size_t dataLength, size_t *processed)
{
	CHECK(context);
	struct SSLContext *c = CTX(context);
	if (processed)
		*processed = 0;
	if (c->state == kSSLClosed)
		return errSSLClosedGraceful;
	if (c->state != kSSLConnected) {
		OSStatus st = SSLHandshake(context);
		if (st)
			return st == errSSLPeerAuthCompleted ? errSSLWouldBlock : st;
	}
	size_t done = 0;
	while (done < dataLength) {
		size_t n = 0;
		ERR_clear_error();
		int r = SSL_read_ex(c->ssl, (char *)data + done, dataLength - done, &n);
		if (r != 1) {
			if (processed)
				*processed = done;
			OSStatus st = status_of(c, r);
			if (st == errSSLClosedGraceful) {
				c->state = kSSLClosed;
				c->peerEnded = SSL_get_shutdown(c->ssl) & SSL_RECEIVED_SHUTDOWN;
			}
			else if (st != errSSLWouldBlock)
				c->state = kSSLAborted;
			return st;
		}
		done += n;
		if (c->type == kSSLDatagramType)
			break;
	}
	if (processed)
		*processed = done;
	return noErr;
}

SEC_API OSStatus
SSLGetBufferedReadSize(SSLContextRef context, size_t *bufferSize)
{
	CHECK(context);
	if (!bufferSize)
		return errSecParam;
	*bufferSize = CTX(context)->ssl ? (size_t)SSL_pending(CTX(context)->ssl) : 0;
	return noErr;
}

static void
end_writing(struct SSLContext *c)
{
	if (c->ssl && !c->ended && (c->state == kSSLConnected || (c->state == kSSLClosed && c->peerEnded))) {
		c->ended = true;
		SSL_shutdown(c->ssl);
	}
}

/* Ends our side of the connection (close_notify); the peer's data can still be read. */
SEC_API OSStatus
_FinchSSLEndWriting(SSLContextRef context)
{
	CHECK(context);
	struct SSLContext *c = CTX(context);
	end_writing(c);
	return noErr;
}

SEC_API OSStatus
SSLClose(SSLContextRef context)
{
	CHECK(context);
	struct SSLContext *c = CTX(context);
	end_writing(c);
	c->state = kSSLClosed;
	return noErr;
}
