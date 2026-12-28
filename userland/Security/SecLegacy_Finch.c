/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Small old functions: those that macOS too only answers with "not supported", and a few that work. */
#include "SecInternal.h"

#include <Security/Security.h>
#include <Security/SecSharedCredential.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <bsm/libbsm.h>
#include <xpc/xpc.h>

/* Three letters or digits four times, without those easily mistaken for others; at least one
 * capital, one small letter and one digit, as passwords are often required to have. */
CFStringRef SecCreateSharedWebCredentialPassword(void)
{
	static const char alphabet[] = "23456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghkmnopqrstuvwxyz";
	char text[] = "xxx-xxx-xxx-xxx";
	bool digit, capital, small;
	do {
		digit = capital = small = false;
		for (size_t i = 0; i < sizeof text - 1; i++) {
			if (i % 4 == 3)
				continue;
			char c = text[i] = alphabet[arc4random_uniform(sizeof alphabet - 1)];
			digit |= c <= '9';
			capital |= c >= 'A' && c <= 'Z';
			small |= c >= 'a';
		}
	} while (!digit || !capital || !small);
	CFStringRef password = CFStringCreateWithCString(NULL, text, kCFStringEncodingASCII);
	memset_s(text, sizeof text, 0, sizeof text);
	return password;
}

/* --- Hosting of guest code: taken out of macOS --- */

OSStatus SecHostCreateGuest(SecGuestRef host, uint32_t status, CFURLRef path, CFDictionaryRef attributes, SecCSFlags flags, SecGuestRef *newGuest)
{
	return errSecCSNotSupported;
}

OSStatus SecHostRemoveGuest(SecGuestRef host, SecGuestRef guest, SecCSFlags flags)
{
	return errSecCSNotSupported;
}

OSStatus SecHostSelectGuest(SecGuestRef guest, SecCSFlags flags)
{
	return errSecCSNotSupported;
}

OSStatus SecHostSelectedGuest(SecCSFlags flags, SecGuestRef *guest)
{
	return errSecCSNotSupported;
}

OSStatus SecHostSetGuestStatus(SecGuestRef guest, uint32_t status, CFDictionaryRef attributes, SecCSFlags flags)
{
	return errSecCSNotSupported;
}

OSStatus SecHostSetHostingPort(mach_port_t hostingPort, SecCSFlags flags)
{
	return errSecCSNotSupported;
}

/* --- A keychain's own access: never written in macOS --- */

OSStatus SecKeychainCopyAccess(SecKeychainRef keychain, SecAccessRef *access)
{
	return errSecUnimplemented;
}

OSStatus SecKeychainSetAccess(SecKeychainRef keychain, SecAccessRef access)
{
	return errSecUnimplemented;
}

/* --- The sender of an XPC message --- */

extern void xpc_dictionary_get_audit_token(xpc_object_t message, audit_token_t *token);
extern int csops_audittoken(pid_t pid, unsigned int ops, void *address, size_t size, audit_token_t *token);

OSStatus SecCodeCreateWithXPCMessage(xpc_object_t message, SecCSFlags flags, SecCodeRef *target)
{
	xpc_connection_t connection = message && xpc_get_type(message) == XPC_TYPE_DICTIONARY ? xpc_dictionary_get_remote_connection(message) : NULL;
	if (!connection || !target)
		return errSecCSInvalidObjectRef;
	*target = NULL;
	/* (the kernel's word on who sent this very message, not the connection's latest) */
	audit_token_t token;
	xpc_dictionary_get_audit_token(message, &token);
	CFDataRef data = CFDataCreate(NULL, (const UInt8 *)&token, sizeof token);
	const void *key = kSecGuestAttributeAudit;
	CFDictionaryRef attributes = CFDictionaryCreate(NULL, &key, (const void **)&data, 1, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	OSStatus status = SecCodeCopyGuestWithAttributes(NULL, attributes, flags, target);
	CFRelease(attributes);
	CFRelease(data);
	/* The code was found by process number. The sender may have ended meanwhile and another process have its
	   number: the kernel compares the token's version too. */
	uint32_t ignored;
	if (!status && csops_audittoken(audit_token_to_pid(token), 0 /* CS_OPS_STATUS */, &ignored, sizeof ignored, &token)) {
		CFRelease(*target);
		*target = NULL;
		status = errSecCSNoSuchCode;
	}
	return status;
}

/* --- CSSM's names: the rest of CSSM isn't in Finch --- */

void cssmPerror(const char *how, CSSM_RETURN error)
{
	char text[512];
	CFStringRef message = SecCopyErrorMessageString((OSStatus)error, NULL);
	bool known = message && !CFStringHasPrefix(message, CFSTR("OSStatus ")) && CFStringGetCString(message, text, sizeof text, kCFStringEncodingUTF8);
	if (message)
		CFRelease(message);
	if (!known)
		snprintf(text, sizeof text, "unknown error %ld=%lx", (long)(OSStatus)error, (long)(OSStatus)error);
	fprintf(stderr, "%s: %s\n", how ? how : "error", text);
}

/* The first identifier of an algorithm is the one given for it. */
static const struct {
	const CSSM_OID *oid;
	CSSM_ALGORITHMS algorithm;
} algorithms[] = {
	{&CSSMOID_RSA, CSSM_ALGID_RSA},
	{&CSSMOID_RSAWithOAEP, CSSM_ALGID_NONE + 39},   /* (what macOS says; the header's name for it is GOST) */
	{&CSSMOID_MD2WithRSA, CSSM_ALGID_MD2WithRSA},
	{&CSSMOID_MD5WithRSA, CSSM_ALGID_MD5WithRSA},
	{&CSSMOID_SHA1WithRSA, CSSM_ALGID_SHA1WithRSA},
	{&CSSMOID_SHA1WithRSA_OIW, CSSM_ALGID_SHA1WithRSA},
	{&CSSMOID_SHA1, CSSM_ALGID_SHA1},
	{&CSSMOID_MD5, CSSM_ALGID_MD5},
	{&CSSMOID_DSA_CMS, CSSM_ALGID_DSA},
	{&CSSMOID_DSA, CSSM_ALGID_DSA},
	{&CSSMOID_DSA_JDK, CSSM_ALGID_DSA},
	{&CSSMOID_SHA1WithDSA_CMS, CSSM_ALGID_SHA1WithDSA},
	{&CSSMOID_SHA1WithDSA, CSSM_ALGID_SHA1WithDSA},
	{&CSSMOID_SHA1WithDSA_JDK, CSSM_ALGID_SHA1WithDSA},
	{&CSSMOID_DH, CSSM_ALGID_DH},
	{&CSSMOID_ANSI_DH_PUB_NUMBER, CSSM_ALGID_DH},
	{&CSSMOID_ANSI_DH_STATIC, CSSM_ALGID_DH},
	{&CSSMOID_ANSI_DH_ONE_FLOW, CSSM_ALGID_DH},
	{&CSSMOID_ANSI_DH_EPHEM, CSSM_ALGID_DH},
	{&CSSMOID_ANSI_DH_HYBRID1, CSSM_ALGID_DH},
	{&CSSMOID_ANSI_DH_HYBRID2, CSSM_ALGID_DH},
	{&CSSMOID_ANSI_DH_HYBRID_ONEFLOW, CSSM_ALGID_DH},
	{&CSSMOID_APPLE_FEE, CSSM_ALGID_FEE},
	{&CSSMOID_APPLE_ASC, CSSM_ALGID_ASC},
	{&CSSMOID_APPLE_FEE_MD5, CSSM_ALGID_FEE_MD5},
	{&CSSMOID_APPLE_FEE_SHA1, CSSM_ALGID_FEE_SHA1},
	{&CSSMOID_APPLE_FEED, CSSM_ALGID_FEED},
	{&CSSMOID_APPLE_FEEDEXP, CSSM_ALGID_FEEDEXP},
	{&CSSMOID_ECDSA_WithSHA1, CSSM_ALGID_SHA1WithECDSA},
	{&CSSMOID_APPLE_ECDSA, CSSM_ALGID_SHA1WithECDSA},
	{&CSSMOID_SHA224, CSSM_ALGID_SHA224},
	{&CSSMOID_SHA256, CSSM_ALGID_SHA256},
	{&CSSMOID_SHA384, CSSM_ALGID_SHA384},
	{&CSSMOID_SHA512, CSSM_ALGID_SHA512},
	{&CSSMOID_SHA224WithRSA, CSSM_ALGID_SHA224WithRSA},
	{&CSSMOID_SHA256WithRSA, CSSM_ALGID_SHA256WithRSA},
	{&CSSMOID_SHA384WithRSA, CSSM_ALGID_SHA384WithRSA},
	{&CSSMOID_SHA512WithRSA, CSSM_ALGID_SHA512WithRSA},
	{&CSSMOID_ECDSA_WithSHA224, CSSM_ALGID_SHA224WithECDSA},
	{&CSSMOID_ECDSA_WithSHA256, CSSM_ALGID_SHA256WithECDSA},
	{&CSSMOID_ECDSA_WithSHA384, CSSM_ALGID_SHA384WithECDSA},
	{&CSSMOID_ECDSA_WithSHA512, CSSM_ALGID_SHA512WithECDSA},
	{&CSSMOID_ecPublicKey, CSSM_ALGID_ECDSA},
	{&CSSMOID_ECDSA_WithSpecified, CSSM_ALGID_ECDSA_SPECIFIED},
};

bool cssmOidToAlg(const CSSM_OID *oid, CSSM_ALGORITHMS *alg)
{
	for (size_t i = 0; oid && i < sizeof algorithms / sizeof *algorithms; i++)
		if (algorithms[i].oid->Length == oid->Length && !memcmp(algorithms[i].oid->Data, oid->Data, oid->Length)) {
			*alg = algorithms[i].algorithm;
			return true;
		}
	return false;
}

const CSSM_OID *cssmAlgToOid(CSSM_ALGORITHMS algId)
{
	for (size_t i = 0; i < sizeof algorithms / sizeof *algorithms; i++)
		if (algorithms[i].algorithm == algId)
			return algorithms[i].oid;
	return NULL;
}
