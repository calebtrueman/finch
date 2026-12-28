/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Which identity or certificate a person prefers for a name (a server's URL, a mail address).
 * Each preference is a generic password in the default keychain, laid out as macOS's: its type is
 * 'iprf' or 'cprf', its service the name, its script code the key usage it is for (0 for any), and
 * its generic attribute the persistent reference of the certificate.
 *
 * An identity's preference for a URL also counts for what is below that URL's path, and one for
 * "*.example.com" for the hosts of that domain. macOS adds an application's identifier to the name
 * of a preference set for a URL; Finch's preferences are the user's, for every application.
 */
#include "SecInternal.h"

#include <openssl/err.h>
#include <openssl/x509.h>

#include <stdlib.h>

enum { IdentityPreference = 'iprf', CertificatePreference = 'cprf' };
#define ScriptCode CFSTR("scrp")

static CSSM_KEYUSE usageFromNames(CFArrayRef names)
{
	const struct {
		CFStringRef name;
		CSSM_KEYUSE usage;
	} known[] = {
		{kSecAttrCanEncrypt, CSSM_KEYUSE_ENCRYPT}, {kSecAttrCanDecrypt, CSSM_KEYUSE_DECRYPT},
		{kSecAttrCanDerive, CSSM_KEYUSE_DERIVE}, {kSecAttrCanSign, CSSM_KEYUSE_SIGN},
		{kSecAttrCanVerify, CSSM_KEYUSE_VERIFY}, {kSecAttrCanWrap, CSSM_KEYUSE_WRAP},
		{kSecAttrCanUnwrap, CSSM_KEYUSE_UNWRAP},
	};
	CSSM_KEYUSE usage = 0;
	for (CFIndex i = 0; names && CFGetTypeID(names) == CFArrayGetTypeID() && i < CFArrayGetCount(names); i++)
		for (size_t k = 0; k < sizeof known / sizeof *known; k++)
			if (CFEqual(CFArrayGetValueAtIndex(names, i), known[k].name))
				usage |= known[k].usage;
	return usage;
}

static CFMutableDictionaryRef dictionary(CFTypeRef class)
{
	CFMutableDictionaryRef d = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFDictionarySetValue(d, kSecClass, class);
	return d;
}

static void setNumber(CFMutableDictionaryRef d, CFStringRef key, uint32_t value)
{
	CFNumberRef n = CFNumberCreate(NULL, kCFNumberSInt32Type, &value);
	CFDictionarySetValue(d, key, n);
	CFRelease(n);
}

/* The preferences of a kind for exactly this name; for any usage if it is 0. */
static CFMutableDictionaryRef preferenceQuery(uint32_t kind, CFStringRef name, CSSM_KEYUSE usage)
{
	CFMutableDictionaryRef q = dictionary(kSecClassGenericPassword);
	CFDictionarySetValue(q, kSecAttrService, name);
	setNumber(q, kSecAttrType, kind);
	if (usage)
		setNumber(q, ScriptCode, usage);
	return q;
}

static OSStatus copyCertificateFor(uint32_t kind, CFStringRef name, CSSM_KEYUSE usage, SecCertificateRef *certificate)
{
	CFMutableDictionaryRef q = preferenceQuery(kind, name, usage);
	CFDictionarySetValue(q, kSecReturnAttributes, kCFBooleanTrue);
	CFTypeRef found = NULL;
	OSStatus status = SecItemCopyMatching(q, &found);
	CFRelease(q);
	if (status)
		return status;
	CFTypeRef reference = CFDictionaryGetValue(found, kSecAttrGeneric);
	CFTypeRef item = NULL;
	status = errSecItemNotFound;
	if (reference && CFGetTypeID(reference) == CFDataGetTypeID()) {
		q = dictionary(kSecClassCertificate);
		CFDictionarySetValue(q, kSecValuePersistentRef, reference);
		CFDictionarySetValue(q, kSecReturnRef, kCFBooleanTrue);
		status = SecItemCopyMatching(q, &item);
		CFRelease(q);
	}
	CFRelease(found);
	if (!status && CFGetTypeID(item) != SecCertificateGetTypeID()) {
		CFRelease(item);
		return errSecItemNotFound;
	}
	*certificate = (SecCertificateRef)item;
	return status;
}

/* A name's own preference, then (a URL's) those of what it is below, then those of its domains. */
static CFArrayRef copyNamesFor(CFStringRef name)
{
	CFMutableArrayRef names = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
	CFURLRef url = CFURLCreateWithString(NULL, name, NULL);
	if (!url || !CFURLCanBeDecomposed(url)) {
		CFArrayAppendValue(names, name);
		if (url)
			CFRelease(url);
		return names;
	}
	CFRange query = CFStringFind(name, CFSTR("?"), 0);
	CFStringRef path = query.location == kCFNotFound ? CFRetain(name) :
	    CFStringCreateWithSubstring(NULL, name, CFRangeMake(0, query.location));
	CFArrayAppendValue(names, path);
	CFURLRef at = CFURLCreateWithString(NULL, path, NULL);
	CFIndex length = CFStringGetLength(path);
	while (at) {
		CFURLRef above = CFURLCreateCopyDeletingLastPathComponent(NULL, at);
		CFRelease(at);
		at = NULL;
		/* (above the first component there is no more, whatever is made of it) */
		CFStringRef text = above ? CFURLGetString(above) : NULL;
		if (text && CFStringGetLength(text) < length && CFStringHasPrefix(path, text)) {
			CFArrayAppendValue(names, text);
			length = CFStringGetLength(text);
			at = CFRetain(above);
		}
		if (above)
			CFRelease(above);
	}
	CFRelease(path);
	CFStringRef host = CFURLCopyHostName(url);
	for (CFStringRef rest = host ? CFRetain(host) : NULL; rest;) {
		CFRange dot = CFStringFind(rest, CFSTR("."), 0);
		CFStringRef domain = NULL;
		if (dot.location != kCFNotFound) {
			CFIndex from = dot.location + 1;
			domain = CFStringCreateWithSubstring(NULL, rest, CFRangeMake(from, CFStringGetLength(rest) - from));
			CFStringRef any = CFStringCreateWithFormat(NULL, NULL, CFSTR("*.%@"), domain);
			CFArrayAppendValue(names, any);
			CFRelease(any);
		}
		CFRelease(rest);
		rest = domain;
	}
	if (host)
		CFRelease(host);
	CFRelease(url);
	return names;
}

/* Is the certificate, or one it was issued through, issued by one of these names? */
static bool issuedByOneOf(SecCertificateRef certificate, CFArrayRef issuers)
{
	if (!issuers || !CFArrayGetCount(issuers))
		return true;
	SecPolicyRef policy = SecPolicyCreateBasicX509();
	SecTrustRef trust = NULL;
	CFArrayRef chain = NULL;
	if (!SecTrustCreateWithCertificates(certificate, policy, &trust)) {
		SecTrustSetNetworkFetchAllowed(trust, false);
		(void)SecTrustEvaluateWithError(trust, NULL);
		chain = SecTrustCopyCertificateChain(trust);
	}
	bool found = false;
	for (CFIndex i = 0; !found && i < (chain ? CFArrayGetCount(chain) : 1); i++) {
		SecCertificateRef c = chain ? (SecCertificateRef)CFArrayGetValueAtIndex(chain, i) : certificate;
		CFDataRef normalized = SecCertificateCopyNormalizedIssuerSequence(c);
		X509_NAME *issuer = X509_get_issuer_name(_SecCertificateGetX509(c));
		for (CFIndex k = 0; !found && k < CFArrayGetCount(issuers); k++) {
			CFDataRef wanted = CFArrayGetValueAtIndex(issuers, k);
			if (CFGetTypeID(wanted) != CFDataGetTypeID())
				continue;
			const unsigned char *der = CFDataGetBytePtr(wanted);
			X509_NAME *other = d2i_X509_NAME(NULL, &der, CFDataGetLength(wanted));
			found = (normalized && CFEqual(normalized, wanted)) || (other && !X509_NAME_cmp(issuer, other));
			X509_NAME_free(other);
		}
		ERR_clear_error();
		if (normalized)
			CFRelease(normalized);
	}
	if (chain)
		CFRelease(chain);
	if (trust)
		CFRelease(trust);
	CFRelease(policy);
	return found;
}

/* The certificate's persistent reference; it is put in the default keychain if it isn't in one. */
static OSStatus copyReference(SecCertificateRef certificate, CFDataRef *reference)
{
	CFMutableDictionaryRef q = dictionary(kSecClassCertificate);
	CFDictionarySetValue(q, kSecValueRef, certificate);
	CFDictionarySetValue(q, kSecReturnPersistentRef, kCFBooleanTrue);
	OSStatus status = SecItemCopyMatching(q, (CFTypeRef *)reference);
	if (status == errSecItemNotFound)
		status = SecItemAdd(q, (CFTypeRef *)reference);
	CFRelease(q);
	return status;
}

static OSStatus setPreference(uint32_t kind, SecCertificateRef certificate, CFStringRef name, CSSM_KEYUSE usage)
{
	CFDataRef reference = NULL;
	OSStatus status = copyReference(certificate, &reference);
	if (status)
		return status;
	CFStringRef label = SecCertificateCopySubjectSummary(certificate);
	CFMutableStringRef account = CFStringCreateMutable(NULL, 0);
	if (label)
		CFStringAppend(account, label);
	if (usage)
		CFStringAppendFormat(account, NULL, CFSTR(" [key usage 0x%X]"), (unsigned)usage);
	/* (so that an identity's and a certificate's preference for one name are different items) */
	if (kind == IdentityPreference)
		CFStringAppend(account, CFSTR(" "));
	CFMutableDictionaryRef values = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFDictionarySetValue(values, kSecAttrAccount, account);
	CFDictionarySetValue(values, kSecAttrLabel, name);
	CFDictionarySetValue(values, kSecAttrGeneric, reference);
	setNumber(values, ScriptCode, usage);
	CFMutableDictionaryRef q = preferenceQuery(kind, name, usage);
	CFDictionarySetValue(q, kSecReturnPersistentRef, kCFBooleanTrue);
	CFTypeRef existing = NULL;
	status = SecItemCopyMatching(q, &existing);
	if (!status) {
		CFMutableDictionaryRef one = dictionary(kSecClassGenericPassword);
		CFDictionarySetValue(one, kSecValuePersistentRef, existing);
		status = SecItemUpdate(one, values);
		CFRelease(one);
		CFRelease(existing);
	} else if (status == errSecItemNotFound) {
		setNumber(values, kSecAttrType, kind);
		CFDictionarySetValue(values, kSecClass, kSecClassGenericPassword);
		CFDictionarySetValue(values, kSecAttrService, name);
		status = SecItemAdd(values, NULL);
	}
	CFRelease(q);
	CFRelease(values);
	CFRelease(account);
	if (label)
		CFRelease(label);
	CFRelease(reference);
	return status;
}

/* No preference to remove is no error. */
static OSStatus removePreference(uint32_t kind, CFStringRef name, CSSM_KEYUSE usage)
{
	CFMutableDictionaryRef q = preferenceQuery(kind, name, usage);
	CFDictionarySetValue(q, kSecMatchLimit, kSecMatchLimitAll);
	OSStatus status = SecItemDelete(q);
	CFRelease(q);
	return status == errSecItemNotFound ? errSecSuccess : status;
}

/* --- Identities --- */

OSStatus SecIdentityCopyPreference(CFStringRef name, CSSM_KEYUSE keyUsage, CFArrayRef validIssuers, SecIdentityRef *identity)
{
	if (!identity || !name)
		return name ? errSecParam : errSecItemNotFound;
	*identity = NULL;
	CFArrayRef names = copyNamesFor(name);
	OSStatus status = errSecItemNotFound;
	for (CFIndex i = 0; status && i < CFArrayGetCount(names); i++) {
		SecCertificateRef certificate = NULL;
		status = copyCertificateFor(IdentityPreference, CFArrayGetValueAtIndex(names, i), keyUsage, &certificate);
		if (status)
			continue;
		status = issuedByOneOf(certificate, validIssuers) ? SecIdentityCreateWithCertificate(NULL, certificate, identity) : errSecItemNotFound;
		CFRelease(certificate);
	}
	CFRelease(names);
	return status;
}

SecIdentityRef SecIdentityCopyPreferred(CFStringRef name, CFArrayRef keyUsage, CFArrayRef validIssuers)
{
	const CSSM_KEYUSE usages[] = {usageFromNames(keyUsage), CSSM_KEYUSE_ANY, 0};
	SecIdentityRef identity = NULL;
	for (int i = 0; i < 3 && SecIdentityCopyPreference(name, usages[i], validIssuers, &identity); i++)
		;
	return identity;
}

OSStatus SecIdentitySetPreference(SecIdentityRef identity, CFStringRef name, CSSM_KEYUSE keyUsage)
{
	if (!name)
		return errSecParam;
	if (!identity)
		return removePreference(IdentityPreference, name, keyUsage);
	SecCertificateRef certificate = NULL;
	OSStatus status = SecIdentityCopyCertificate(identity, &certificate);
	if (status)
		return status;
	/* A preference is only of use with its key: one in no keychain is put into the default one. */
	SecIdentityRef kept = NULL;
	status = SecIdentityCreateWithCertificate(NULL, certificate, &kept);
	if (!status) {
		CFRelease(kept);
	} else if (status == errSecItemNotFound) {
		CFMutableDictionaryRef item = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
		CFDictionarySetValue(item, kSecValueRef, identity);
		status = SecItemAdd(item, NULL);
		if (status == errSecDuplicateItem)   /* (the certificate was there, without its key) */
			status = errSecSuccess;
		CFRelease(item);
	}
	if (!status)
		status = setPreference(IdentityPreference, certificate, name, keyUsage);
	CFRelease(certificate);
	return status;
}

OSStatus SecIdentitySetPreferred(SecIdentityRef identity, CFStringRef name, CFArrayRef keyUsage)
{
	return SecIdentitySetPreference(identity, name, usageFromNames(keyUsage));
}

/* --- Certificates --- */

OSStatus SecCertificateCopyPreference(CFStringRef name, uint32 keyUsage, SecCertificateRef *certificate)
{
	if (!name || !certificate)
		return errSecParam;
	*certificate = NULL;
	return copyCertificateFor(CertificatePreference, name, keyUsage, certificate);
}

SecCertificateRef SecCertificateCopyPreferred(CFStringRef name, CFArrayRef keyUsage)
{
	const CSSM_KEYUSE usages[] = {usageFromNames(keyUsage), CSSM_KEYUSE_ANY, 0};
	SecCertificateRef certificate = NULL;
	for (int i = 0; i < 3 && SecCertificateCopyPreference(name, usages[i], &certificate); i++)
		;
	return certificate;
}

/* (the date is ignored, as its description says) */
OSStatus SecCertificateSetPreference(SecCertificateRef certificate, CFStringRef name, uint32 keyUsage, CFDateRef date)
{
	(void)date;
	if (!name)
		return errSecParam;
	return certificate ? setPreference(CertificatePreference, certificate, name, keyUsage)
	                   : removePreference(CertificatePreference, name, keyUsage);
}

OSStatus SecCertificateSetPreferred(SecCertificateRef certificate, CFStringRef name, CFArrayRef keyUsage)
{
	return SecCertificateSetPreference(certificate, name, usageFromNames(keyUsage), NULL);
}

OSStatus SecCertificateAddToKeychain(SecCertificateRef certificate, SecKeychainRef keychain)
{
	if (!certificate || CFGetTypeID(certificate) != SecCertificateGetTypeID())
		return errSecParam;
	CFMutableDictionaryRef item = dictionary(kSecClassCertificate);
	CFDictionarySetValue(item, kSecValueRef, certificate);
	if (keychain)
		CFDictionarySetValue(item, kSecUseKeychain, keychain);
	OSStatus status = SecItemAdd(item, NULL);
	CFRelease(item);
	return status;
}
