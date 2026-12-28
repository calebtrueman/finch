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
SEC_HIDDEN CFDataRef _SecKeyCopyPrivateKeyInfo(SecKeyRef key);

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
