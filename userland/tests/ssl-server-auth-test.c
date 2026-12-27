/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* When a Secure Transport client judges its server, against an OpenSSL server in this process: a
   server that is refused must not have seen the handshake finish, nor the client's certificate.
   The same output on Apple's Security and Finch's (tools/host-tests.sh). The key and certificate
   are made for each run (network-test-identity.c). */
#include <Security/Security.h>
#include <Security/SecureTransport.h>
#include <dlfcn.h>
#include <openssl/ssl.h>
#include <stdio.h>
#include <string.h>

int finch_test_make_identity(unsigned char **key, int *keyLength, unsigned char **certificate, int *certificateLength);
extern SecIdentityRef SecIdentityCreate(CFAllocatorRef, SecCertificateRef, SecKeyRef);

static int broken; /* a refused server saw too much, or an accepted one too little */
static BIO *toServer, *toClient;
static unsigned char *serverKey, *serverDer;
static int serverKeyLength, serverDerLength;

static OSStatus
readBytes(SSLConnectionRef connection, void *data, size_t *length)
{
	(void)connection;
	size_t wanted = *length;
	int n = BIO_read(toClient, data, (int)wanted);
	*length = n > 0 ? (size_t)n : 0;
	return *length == wanted ? noErr : errSSLWouldBlock;
}

static OSStatus
writeBytes(SSLConnectionRef connection, const void *data, size_t *length)
{
	(void)connection;
	*length = (size_t)BIO_write(toServer, data, (int)*length);
	return noErr;
}

/* What isn't a key or a certificate, and what is wrong with that, is no connection's business. */
static void
fail_at_something_else(void)
{
	unsigned char bytes[64];
	memset(bytes, 0x30, sizeof bytes);
	CFDataRef d = CFDataCreate(NULL, bytes, sizeof bytes);
	SecCertificateRef certificate = SecCertificateCreateWithData(NULL, d);
	const void *names[] = {kSecAttrKeyType, kSecAttrKeyClass}, *values[] = {kSecAttrKeyTypeRSA, kSecAttrKeyClassPrivate};
	CFDictionaryRef attributes = CFDictionaryCreate(NULL, names, values, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	SecKeyRef key = SecKeyCreateWithData(d, attributes, NULL);
	broken |= certificate || key;
	CFRelease(attributes);
	CFRelease(d);
}

static int anyone(X509_STORE_CTX *store, void *info) { (void)store, (void)info; return 1; }

static void
run(const char *name, int version, SecIdentityRef identity, SecCertificateRef certificate, const char *host, int asks, int accepts, int trusts)
{
	/* (macOS's has no TLS 1.3, and no longer heeds SSLSetTrustedRoots: checked, not printed) */
	int show = version == TLS1_2_VERSION && !trusts;
	static SSL_CTX *server;
	if (!server) {
		server = SSL_CTX_new(TLS_server_method());
		SSL_CTX_use_PrivateKey_ASN1(EVP_PKEY_RSA, server, serverKey, serverKeyLength);
		SSL_CTX_use_certificate_ASN1(server, serverDerLength, serverDer);
		SSL_CTX_set_verify(server, SSL_VERIFY_PEER, NULL);
		SSL_CTX_set_cert_verify_callback(server, anyone, NULL);
	}
	SSL_CTX_set_min_proto_version(server, version);
	SSL_CTX_set_max_proto_version(server, version);
	SSL *s = SSL_new(server);
	toServer = BIO_new(BIO_s_mem());
	toClient = BIO_new(BIO_s_mem());
	BIO_set_mem_eof_return(toServer, -1);
	SSL_set_bio(s, toServer, toClient);
	SSL_set_accept_state(s);

	SSLContextRef c = SSLCreateContext(NULL, kSSLClientSide, kSSLStreamType);
	SSLSetIOFuncs(c, readBytes, writeBytes);
	SSLSetConnection(c, NULL);
	SSLSetProtocolVersionMax(c, version == TLS1_3_VERSION ? kTLSProtocol13 : kTLSProtocol12);
	SSLSetPeerDomainName(c, host, strlen(host));
	SSLSetSessionOption(c, kSSLSessionOptionBreakOnServerAuth, asks);
	const void *one[] = {identity};
	CFArrayRef certificates = CFArrayCreate(NULL, one, 1, &kCFTypeArrayCallBacks);
	SSLSetCertificate(c, certificates);
	if (trusts) {
		const void *root[] = {certificate};
		CFArrayRef roots = CFArrayCreate(NULL, root, 1, &kCFTypeArrayCallBacks);
		SSLSetTrustedRoots(c, roots, true);
		CFRelease(roots);
	}
	if (show)
		printf("%s\n", name);
	OSStatus status = errSSLWouldBlock;
	int asked = 0;
	for (int i = 0; i < 20 && (status == errSSLWouldBlock || !SSL_is_init_finished(s)); i++) {
		status = SSLHandshake(c);
		if (status == errSSLPeerAuthCompleted) {
			SecTrustRef trust = NULL;
			SSLCopyPeerTrust(c, &trust);
			SSLSessionState state;
			SSLGetSessionState(c, &state);
			SSLProtocol protocol = kSSLProtocolUnknown;
			SSLCipherSuite cipher = 0;
			SSLGetNegotiatedProtocolVersion(c, &protocol);
			OSStatus known = SSLGetNegotiatedCipher(c, &cipher);
			if (show) printf("  protocol %d, cipher %d known %d\n", protocol, (int)known, cipher != 0);
			broken |= SSL_is_init_finished(s) || SSL_get0_peer_certificate(s) || !trust;
			if (show) printf("  asked: %d certificates, state %d, server finished %d, has the client's certificate %d\n",
			       trust ? (int)SecTrustGetCertificateCount(trust) : -1, state, SSL_is_init_finished(s),
			       SSL_get0_peer_certificate(s) != NULL);
			if (trust)
				CFRelease(trust);
			if (++asked > 1 || !accepts)
				break;
			status = errSSLWouldBlock;
			continue;
		}
		if (status != errSSLWouldBlock && status != noErr)
			break;
		SSL_do_handshake(s);
	}
	if (status != noErr)
		SSLClose(c);
	SSL_do_handshake(s);
	broken |= SSL_is_init_finished(s) != (status == noErr) || (SSL_get0_peer_certificate(s) != NULL) != (status == noErr);
	if (show) printf("  client %s, server finished %d, has the client's certificate %d\n",
	       status == noErr ? "connected" : status == errSSLPeerAuthCompleted ? "asked" : "refused", SSL_is_init_finished(s),
	       SSL_get0_peer_certificate(s) != NULL);
	if (status == noErr) {
		size_t n = 0;
		char in[8] = {0};
		OSStatus wrote = SSLWrite(c, "hello", 5, &n);
		int got = SSL_read(s, in, 5);
		SSL_write(s, "hi", 2);
		char back[4] = {0};
		OSStatus read = SSLRead(c, back, 2, &n);
		broken |= got != 5 || read != noErr;
		char more[4];
		fail_at_something_else();
		OSStatus nothing = SSLRead(c, more, 2, &n);
		broken |= nothing != errSSLWouldBlock;
		if (show) printf("  after a failure elsewhere, a read with nothing to read: %d\n", (int)nothing);
		if (show) printf("  wrote %d, server read %d '%s', client read %d '%s'\n", (int)wrote, got, in, (int)read, back);
	}
	CFRelease(certificates);
	CFRelease(c);
	SSL_free(s);
}

int
main(void)
{
	Dl_info where;
	dladdr((void *)SSLHandshake, &where);
	printf("%s\n", where.dli_fname);
	if (finch_test_make_identity(&serverKey, &serverKeyLength, &serverDer, &serverDerLength))
		return 2;
	CFDataRef d = CFDataCreate(NULL, serverDer, serverDerLength), k = CFDataCreate(NULL, serverKey, serverKeyLength);
	SecCertificateRef certificate = SecCertificateCreateWithData(NULL, d);
	const void *names[] = {kSecAttrKeyType, kSecAttrKeyClass}, *values[] = {kSecAttrKeyTypeRSA, kSecAttrKeyClassPrivate};
	CFDictionaryRef attributes = CFDictionaryCreate(NULL, names, values, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	SecKeyRef key = SecKeyCreateWithData(k, attributes, NULL);
	SecIdentityRef identity = certificate && key ? SecIdentityCreate(NULL, certificate, key) : NULL;
	if (!identity)
		return 3;
	for (int version = TLS1_2_VERSION; version <= TLS1_3_VERSION; version++) {
		run("asked, and refused", version, identity, certificate, "127.0.0.1", 1, 0, 0);
		run("asked, and accepted", version, identity, certificate, "127.0.0.1", 1, 1, 0);
		run("judged here: unknown", version, identity, certificate, "127.0.0.1", 0, 0, 0);
		run("judged here: another host", version, identity, certificate, "finch.test", 0, 0, 1);
		run("judged here: trusted", version, identity, certificate, "127.0.0.1", 0, 0, 1);
	}
	printf("as it should be, TLS 1.3 and trusted roots included: %d\n", !broken);
	return broken;
}
