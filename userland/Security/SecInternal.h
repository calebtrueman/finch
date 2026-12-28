/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Finch's Security.framework: shared internals. Public API is declared by
 * Apple's public SDK headers (<Security/Security.h>); everything here is
 * private to the framework (built with -fvisibility=hidden, exports.txt).
 */
#ifndef FINCH_SEC_INTERNAL_H
#define FINCH_SEC_INTERNAL_H

#include <CoreFoundation/CoreFoundation.h>
#include <CoreFoundation/CFRuntime.h>
#include <Security/Security.h>
#include <stdbool.h>
#include <stdint.h>
#include <stddef.h>

#define SEC_API __attribute__((visibility("default")))
#define SEC_HIDDEN __attribute__((visibility("hidden")))

/* CF type registration: returns the type ID, registering the class once. */
SEC_HIDDEN CFTypeID _SecRegisterClass(CFTypeID *slot, const CFRuntimeClass *cls);
SEC_HIDDEN CFTypeRef _SecCreateInstance(CFTypeID type, size_t size);   /* size includes CFRuntimeBase */

/* Errors */
SEC_HIDDEN CFErrorRef _SecCreateError(OSStatus status, CFStringRef description);
SEC_HIDDEN bool _SecSetError(CFErrorRef *error, OSStatus status, CFStringRef description);
SEC_HIDDEN CFStringRef _SecCopyErrorString(OSStatus status);   /* NULL if unknown */

/* Defines a CF class and its Sec...GetTypeID() function. */
#define SEC_DEFINE_TYPE(func, name, finalize, equal, hash)                                         \
	CFTypeID func(void)                                                                        \
	{                                                                                          \
		static CFTypeID id;                                                                \
		static const CFRuntimeClass cls = {0, name, NULL, NULL, finalize, equal, hash, NULL, NULL}; \
		return _SecRegisterClass(&id, &cls);                                               \
	}

SEC_HIDDEN CFDataRef _SecCertificateCopyNameDER(SecCertificateRef c, bool issuer);
SEC_HIDDEN CFDataRef _SecCertificateCopyPublicKeySHA1(SecCertificateRef c);
/* SecTrustSettings.c: the trust settings' anchors and distrusted certificates for these policies. */
SEC_HIDDEN void _FinchTrustSettingsCopyForPolicies(CFArrayRef policies, CFArrayRef *anchors, CFArrayRef *denied);
/* SecTrustService.c: the trust as trustd evaluates it; false if it doesn't answer. */
SEC_HIDDEN bool _FinchTrustServiceEvaluate(SecTrustRef trust, SecTrustOptionFlags options, CFArrayRef responses,
	OSStatus *status, CFIndex *result, CFArrayRef *chain);
SEC_HIDDEN CFDataRef _SecKeyCopyPrivateKeyInfo(SecKeyRef key);

/* The OpenSSL objects behind a certificate and a key, and keys made of them (SecObjects.c). */
struct evp_pkey_st;
struct x509_st;
struct ossl_lib_ctx_st;
struct PKCS12_st;
SEC_HIDDEN struct x509_st *_SecCertificateGetX509(SecCertificateRef c);
SEC_HIDDEN struct evp_pkey_st *_SecKeyGetEVP(SecKeyRef key);
SEC_HIDDEN SecKeyRef _SecKeyCreateFromEVP(struct evp_pkey_st *consumed, bool isPrivate);
SEC_HIDDEN SecKeyRef _SecKeyCreateSymmetricFromEVP(struct evp_pkey_st *consumed);
SEC_HIDDEN bool _SecKeyIsPrivate(SecKeyRef key);
SEC_HIDDEN bool _SecKeyIsSymmetric(SecKeyRef key);
SEC_API extern const SecKeyAlgorithm kSecKeyAlgorithmRSASignatureMessagePKCS1v15MD5, kSecKeyAlgorithmRSASignatureDigestPKCS1v15MD5;
/* What SecItemImport's parameters say about a key: a sensitive one is only given out encrypted,
 * one that isn't extractable never. The usage is CSSM_KEYUSE_... bits, 0 for any. */
typedef struct {
	bool imported, extractable, sensitive, permanent;
	uint32_t usage;
} SecKeyImportTraits;
SEC_HIDDEN void _SecKeySetImportTraits(SecKeyRef key, SecKeyImportTraits traits);
SEC_HIDDEN SecKeyImportTraits _SecKeyGetImportTraits(SecKeyRef key);
/* The external representation of any key, for a keychain. */
SEC_HIDDEN CFDataRef _SecKeyCopyRepresentation(SecKeyRef key, CFErrorRef *error);
/* SecImportExport_Finch.c: a PKCS #12 file, able to read RC2. */
SEC_HIDDEN struct ossl_lib_ctx_st *_SecPKCS12Context(void);
SEC_HIDDEN struct PKCS12_st *_SecPKCS12Decode(CFDataRef data);

/* Keychain (SecKeychain.c) */
SEC_HIDDEN SecIdentityRef _SecIdentityCreate(SecCertificateRef cert, SecKeyRef key);

/* Private bridge used by Finch's Network.framework TLS client. */
typedef OSStatus (*FinchSSLClientIdentityCallback)(SSLContextRef context, CFArrayRef *certificates,
	void *contextInfo);
SEC_HIDDEN OSStatus _FinchSSLSetClientIdentityCallback(SSLContextRef context,
	FinchSSLClientIdentityCallback callback, void *contextInfo);
SEC_HIDDEN OSStatus _FinchSSLSetFallbackAttempt(SSLContextRef context, Boolean enabled);
SEC_HIDDEN OSStatus _FinchSSLSetRenegotiationEnabled(SSLContextRef context, Boolean enabled);

SEC_HIDDEN Boolean _FinchSSLIsDatagram(SSLContextRef context);
/* Pre-shared keys: each key is followed by its identity. The callback, if there is one, chooses a
 * client's identity (returned retained; NULL for none), on the thread of SSLHandshake. */
typedef CFDataRef (*FinchSSLPreSharedKeyCallback)(SSLContextRef context, CFDataRef hint, void *contextInfo);
SEC_HIDDEN OSStatus _FinchSSLSetPreSharedKeys(SSLContextRef context, CFArrayRef keys, CFDataRef hint,
	FinchSSLPreSharedKeyCallback callback, void *contextInfo);
SEC_HIDDEN CFArrayRef _FinchSSLGetPreSharedKeys(SSLContextRef context);
/* What else a peer said, for sec_protocol_metadata: the authorities and signature algorithms of its
 * request for a certificate, the OCSP response stapled to its own; and RFC 5705's exported secrets. */
SEC_HIDDEN void _FinchSSLSetRequestsOCSP(SSLContextRef context, Boolean requests);
SEC_HIDDEN Boolean _FinchSSLCertificateRequested(SSLContextRef context);
SEC_HIDDEN CFArrayRef _FinchSSLCopyRequestedNames(SSLContextRef context);
SEC_HIDDEN CFArrayRef _FinchSSLCopyPeerSignatureAlgorithms(SSLContextRef context);
SEC_HIDDEN CFDataRef _FinchSSLCopyOCSPResponse(SSLContextRef context);
SEC_HIDDEN Boolean _FinchSSLExportSecret(SSLContextRef context, const char *label, size_t labelLength,
    const uint8_t *value, size_t valueLength, uint8_t *secret, size_t length);
SEC_API Boolean _FinchSSLGetTimeout(SSLContextRef context, double *seconds);
SEC_API void _FinchSSLRefusePeer(SSLContextRef context);

SEC_API OSStatus _FinchSecProtocolOptionsApply(sec_protocol_options_t options, SSLContextRef context,
	const char *defaultServerName);
SEC_API Boolean _FinchSecProtocolOptionsVerifyPeer(sec_protocol_options_t options,
	sec_protocol_metadata_t metadata, SSLContextRef context);
/* The same for a caller that mustn't block: the decision comes on any queue, once. False if
 * there's nothing to ask, with no call of the block. */
SEC_API Boolean _FinchSecProtocolOptionsVerifyPeerAsync(sec_protocol_options_t options,
	sec_protocol_metadata_t metadata, SSLContextRef context, void (^decided)(Boolean accepted));
/* A server's own options, after Apply: whether clients must, may or needn't authenticate. */
SEC_API OSStatus _FinchSecProtocolOptionsApplyServer(sec_protocol_options_t options, SSLContextRef context);
/* With a resume block, choosing a client identity and judging the peer's certificates don't block:
 * SSLHandshake returns errSSLWouldBlock and the block says when to call it again. */
SEC_API void _FinchSecProtocolSetResumeHandler(SSLContextRef context, void (^resume)(void));
SEC_HIDDEN void (^_FinchSecProtocolCopyResumeHandler(SSLContextRef context))(void);
SEC_API OSStatus _FinchSSLEndWriting(SSLContextRef context);
SEC_API sec_protocol_metadata_t _FinchSecProtocolMetadataCreate(void);
SEC_API OSStatus _FinchSecProtocolMetadataPopulate(sec_protocol_metadata_t metadata,
	SSLContextRef context, const char *serverName);

/* SecureTransport.c, for SecQUIC.c */
struct ssl_st;
SEC_HIDDEN struct ssl_st *_SecTransportStartQUIC(SSLContextRef context, OSStatus *status);
SEC_HIDDEN void _SecTransportAcceptPeer(SSLContextRef context);
SEC_HIDDEN OSStatus _SecTransportVerdict(SSLContextRef context);
SEC_HIDDEN bool _SecTransportIsJudging(SSLContextRef context);

/* Apple's SPI (SecKeychainPriv.h): a keychain's password changed, old to new. */
OSStatus SecKeychainChangePassword(SecKeychainRef keychain, UInt32 oldPasswordLength, const void *oldPassword,
    UInt32 newPasswordLength, const void *newPassword);

#endif
