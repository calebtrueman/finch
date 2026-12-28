/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The rest of Security's older API: signing and verifying transforms with their digests, the
 * pinned Apple policy, shared web passwords, and small functions. Compared with macOS's
 * (tools/host-tests.sh); keys stay in memory, and no keychain is touched. With "preferences" as
 * its argument, for Finch only, it sets preferred identities in a keychain of its own.
 */
#include <CommonCrypto/CommonDigest.h>
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <Security/SecCode.h>
#include <Security/SecCodeHost.h>
#include <Security/SecSharedCredential.h>
#include <Security/SecTask.h>
#include <dlfcn.h>
#include <removefile.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/stat.h>
#include <unistd.h>
#include <xpc/xpc.h>
#include "security-import-test.inc"

CFStringRef SecTaskCopyTeamIdentifier(SecTaskRef task, CFErrorRef *error);
SecPolicyRef SecPolicyCreateApplePinned(CFStringRef name, CFStringRef intermediate, CFStringRef leaf);

static CFTypeRef copyItem(const char *name)
{
	for (size_t i = 0; i < sizeof files / sizeof *files; i++)
		if (!strcmp(files[i].name, name)) {
			CFDataRef d = CFDataCreate(NULL, files[i].bytes, files[i].length);
			CFArrayRef items = NULL;
			SecItemImport(d, NULL, NULL, NULL, 0, NULL, NULL, &items);
			CFTypeRef item = items ? CFRetain(CFArrayGetValueAtIndex(items, 0)) : NULL;
			CFRelease(d);
			if (items)
				CFRelease(items);
			return item;
		}
	abort();
}

static void show(CFTypeRef o)
{
	if (!o)
		printf("-");
	else if (CFGetTypeID(o) == CFDataGetTypeID()) {
		unsigned char h[CC_SHA256_DIGEST_LENGTH];
		CC_SHA256(CFDataGetBytePtr(o), (CC_LONG)CFDataGetLength(o), h);
		printf("%ld:%02x%02x%02x%02x", CFDataGetLength(o), h[0], h[1], h[2], h[3]);
	} else if (CFGetTypeID(o) == CFErrorGetTypeID()) {
		char domain[100] = "";
		CFStringGetCString(CFErrorGetDomain((CFErrorRef)o), domain, sizeof domain, kCFStringEncodingUTF8);
		printf("%s %ld", domain, CFErrorGetCode((CFErrorRef)o));
	} else if (CFGetTypeID(o) == CFStringGetTypeID()) {
		char s[300] = "";
		CFStringGetCString(o, s, sizeof s, kCFStringEncodingUTF8);
		printf("%s", s);
	} else if (CFGetTypeID(o) == CFBooleanGetTypeID())
		printf(CFBooleanGetValue(o) ? "true" : "false");
	else if (CFGetTypeID(o) == CFNumberGetTypeID()) {
		long n = 0;
		CFNumberGetValue(o, kCFNumberLongType, &n);
		printf("%ld", n);
	} else
		printf("other");
}

static void transforms(void)
{
	const struct {const char *name; CFStringRef value;} types[] = {{"default", NULL}, {"MD5", kSecDigestMD5}, {"SHA1", kSecDigestSHA1},
		{"SHA2", kSecDigestSHA2}};
	const struct {const char *name; CFStringRef value;} inputs[] = {{"default", NULL}, {"plain", kSecInputIsPlainText},
		{"digest", kSecInputIsDigest}, {"raw", kSecInputIsRaw}};   /* (macOS never ends with any other) */
	const int lengths[] = {-1, 0, 128, 160, 224, 256, 384, 512};
	const char *keys[][2] = {{"rsa.pem", "rsa.pub.pem"}, {"ec.pem", "ec.pub.pem"}};
	for (int k = 0; k < 2; k++) {
		SecKeyRef secret = (SecKeyRef)copyItem(keys[k][0]), public = (SecKeyRef)copyItem(keys[k][1]);
		for (int t = 0; t < 4; t++)
			for (int l = 0; l < 8; l++)
				for (int i = 0; i < 4; i++) {
					/* (macOS crashes with a digest a key can't sign.) */
					if (l > 1 && (types[t].value == kSecDigestSHA2 ? lengths[l] < 224 : lengths[l] != (types[t].value == kSecDigestMD5 ? 128 : 160)))
						continue;
					if (k && types[t].value == kSecDigestMD5)
						continue;
					UInt8 bytes[64];
					memset(bytes, 9, sizeof bytes);
					int bits = lengths[l] > 0 ? lengths[l] : types[t].value == kSecDigestSHA2 ? 512 : types[t].value == kSecDigestMD5 ? 128 : 160;
					CFDataRef in = CFDataCreate(NULL, bytes, i >= 2 ? bits / 8 : 50);
					CFErrorRef error = NULL;
					SecTransformRef sign = SecSignTransformCreate(secret, &error);
					bool set = true;
					if (types[t].value)
						set &= SecTransformSetAttribute(sign, kSecDigestTypeAttribute, types[t].value, &error);
					CFNumberRef length = CFNumberCreate(NULL, kCFNumberIntType, &lengths[l]);
					if (l)
						set &= SecTransformSetAttribute(sign, kSecDigestLengthAttribute, length, &error);
					if (inputs[i].value)
						set &= SecTransformSetAttribute(sign, kSecInputIsAttributeName, inputs[i].value, &error);
					SecTransformSetAttribute(sign, kSecTransformInputAttributeName, in, &error);
					printf("%s %s %d %s: %s", keys[k][0], types[t].name, lengths[l], inputs[i].name, set ? "" : "not set, ");
					CFDataRef signature = set ? SecTransformExecute(sign, &error) : NULL;
					if (!signature || !k)
						show(signature ?: (CFTypeRef)error);
					if (signature) {
						for (int changed = 0; changed < 2; changed++) {
							CFMutableDataRef s = CFDataCreateMutableCopy(NULL, 0, signature);
							CFDataGetMutableBytePtr(s)[CFDataGetLength(s) - 1] ^= changed;
							SecTransformRef verify = SecVerifyTransformCreate(public, s, &error);
							if (types[t].value)
								SecTransformSetAttribute(verify, kSecDigestTypeAttribute, types[t].value, &error);
							if (l)
								SecTransformSetAttribute(verify, kSecDigestLengthAttribute, length, &error);
							if (inputs[i].value)
								SecTransformSetAttribute(verify, kSecInputIsAttributeName, inputs[i].value, &error);
							SecTransformSetAttribute(verify, kSecTransformInputAttributeName, in, &error);
							CFTypeRef result = SecTransformExecute(verify, &error);
							printf(changed ? ", changed " : " verified ");
							show(result ?: (CFTypeRef)error);
							CFRelease(verify);
							CFRelease(s);
						}
						CFRelease(signature);
					}
					puts("");
					CFRelease(length);
					CFRelease(sign);
					CFRelease(in);
				}
		SecTransformRef sign = SecSignTransformCreate(secret, NULL), verify = SecVerifyTransformCreate(public, NULL, NULL);
		const CFStringRef names[] = {kSecKeyAttributeName, kSecDigestTypeAttribute, kSecDigestLengthAttribute, kSecInputIsAttributeName, kSecSignatureAttributeName};
		for (int i = 0; i < 5; i++) {
			show(names[i]);
			printf(" = ");
			show(SecTransformGetAttribute(sign, names[i]));
			printf(", ");
			show(SecTransformGetAttribute(verify, names[i]));
			puts("");
		}
		CFRelease(sign);
		CFRelease(verify);
		CFRelease(secret);
		CFRelease(public);
	}
	show(kSecInputIsDigest);
	printf(" ");
	show(kSecInputIsPlainText);
	printf(" ");
	show(kSecInputIsRaw);
	puts("");
}

static void showEntry(const void *key, const void *value, void *context)
{
	(void)context;
	printf("    ");
	show(key);
	printf(" = ");
	show(value);
	puts("");
}

static void policies(void)
{
	SecPolicyRef policy = SecPolicyCreateApplePinned(CFSTR("Finch test"), CFSTR("1.2.840.113635.100.6.2.1"), CFSTR("1.2.840.113635.100.6.1.2"));
	printf("the pinned policy: %s\n", policy ? "made" : "none");
	CFDictionaryRef d = SecPolicyCopyProperties(policy);
	CFDictionaryApplyFunction(d, showEntry, NULL);
	CFRelease(d);
	SecCertificateRef c = (SecCertificateRef)copyItem("rsa.crt.pem");
	SecTrustRef trust = NULL;
	printf("trust %d", (int)SecTrustCreateWithCertificates(c, policy, &trust));
	CFArrayRef anchors = CFArrayCreate(NULL, (const void *[]){c}, 1, &kCFTypeArrayCallBacks);
	SecTrustSetAnchorCertificates(trust, anchors);
	SecTrustSetNetworkFetchAllowed(trust, false);
	CFErrorRef error = NULL;
	printf(" evaluated %d ", SecTrustEvaluateWithError(trust, &error));
	show(error);
	SecTrustResultType result = 0;
	SecTrustGetTrustResult(trust, &result);
	printf(" result %u\n", result);
	for (int i = 0; i < 3; i++) {
		SecPolicyRef none = SecPolicyCreateApplePinned(i == 0 ? NULL : CFSTR("a"), i == 1 ? NULL : CFSTR("1.2"), i == 2 ? NULL : CFSTR("1.2"));
		printf("without argument %d: %s\n", i, none ? "made" : "none");
	}
	CSSM_APPLE_TP_ACTION_DATA action = {CSSM_APPLE_TP_ACTION_VERSION, CSSM_TP_ACTION_ALLOW_EXPIRED};
	CFDataRef data = CFDataCreate(NULL, (const UInt8 *)&action, sizeof action);
	printf("parameters %d, none %d\n", (int)SecTrustSetParameters(trust, CSSM_TP_ACTION_DEFAULT, data), (int)SecTrustSetParameters(trust, CSSM_TP_ACTION_DEFAULT, NULL));
	CFArrayRef empty = CFArrayCreate(NULL, NULL, 0, &kCFTypeArrayCallBacks);
	printf("timestamps %d %d\n", (int)SecTrustSetSignedCertificateTimestamps(trust, empty), (int)SecTrustSetSignedCertificateTimestamps(trust, NULL));
	CFRelease(empty);
	CFRelease(data);
	CFRelease(anchors);
	CFRelease(trust);
	CFRelease(c);
	CFRelease(policy);
}

static void small(void)
{
	bool form = true;
	for (int i = 0; i < 500; i++) {
		CFStringRef password = SecCreateSharedWebCredentialPassword();
		char s[64] = "";
		CFStringGetCString(password, s, sizeof s, kCFStringEncodingUTF8);
		CFRelease(password);
		int upper = 0, lower = 0, digits = 0;
		form &= strlen(s) == 15;
		for (int n = 0; n < 15 && form; n++) {
			form = n % 4 == 3 ? s[n] == '-' : strchr("23456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghkmnopqrstuvwxyz", s[n]) != NULL;
			upper += s[n] >= 'A' && s[n] <= 'Z';
			lower += s[n] >= 'a';
			digits += s[n] >= '0' && s[n] <= '9';
		}
		form &= upper && lower && digits;
	}
	printf("passwords are %s\n", form ? "as expected" : "not as expected");
	SecGuestRef guest = 0;
	printf("guests: %d %d %d %d %d %d\n", (int)SecHostCreateGuest(0, 0, NULL, NULL, 0, &guest), (int)SecHostRemoveGuest(0, 0, 0),
	    (int)SecHostSelectGuest(0, 0), (int)SecHostSelectedGuest(0, &guest), (int)SecHostSetGuestStatus(0, 0, NULL, 0),
	    (int)SecHostSetHostingPort(0, 0));
	SecAccessRef access = NULL;
	printf("a keychain's access: %d %d\n", (int)SecKeychainCopyAccess(NULL, &access), (int)SecKeychainSetAccess(NULL, NULL));
	xpc_object_t message = xpc_dictionary_create(NULL, NULL, 0), text = xpc_string_create("text");
	SecCodeRef code = NULL;
	printf("the sender of a message of no one's: %d, of no message: %d\n", (int)SecCodeCreateWithXPCMessage(message, 0, &code),
	    (int)SecCodeCreateWithXPCMessage(text, 0, &code));
	SecTaskRef task = SecTaskCreateFromSelf(NULL);
	CFErrorRef error = NULL;
	CFStringRef team = SecTaskCopyTeamIdentifier(task, &error);
	printf("this test's team: ");
	show(team);
	printf(" ");
	show(error);
	puts("");
	dup2(1, 2);
	const CSSM_RETURN errors[] = {CSSMERR_CSP_INVALID_KEY, errSecParam, 0, 99, CSSMERR_TP_NOT_TRUSTED, CSSM_BASE_ERROR + 7, -2, errSecItemNotFound};
	fflush(stdout);
	for (size_t i = 0; i < sizeof errors / sizeof *errors; i++)
		cssmPerror(i ? "how" : NULL, errors[i]);
	for (unsigned i = 0; i < 0x200; i++) {
		CSSM_ALGORITHMS a = i < 0x100 ? i : CSSM_ALGID_VENDOR_DEFINED + i - 0x100, back = 0;
		const CSSM_OID *oid = cssmAlgToOid(a);
		if (!oid)
			continue;
		printf("algorithm %x:", (unsigned)a);
		for (size_t k = 0; k < oid->Length; k++)
			printf(" %02x", oid->Data[k]);
		bool known = cssmOidToAlg(oid, &back);
		printf(", back %d %x\n", known, (unsigned)back);
	}
}

/* Finch only: preferred identities and certificates, in the keychain of a home made for it. */
static int preferences(void)
{
	/* (on macOS this would change the person's own) */
	if (!dlsym(RTLD_DEFAULT, "_FinchSSLEndWriting")) {
		puts("not on Finch's Security: nothing done");
		return 1;
	}
	char home[] = "/tmp/finch-preferences-XXXXXX", folder[128];
	if (!mkdtemp(home))
		return 1;
	setenv("HOME", home, 1);
	snprintf(folder, sizeof folder, "%s/Library", home);
	mkdir(folder, 0700);
	snprintf(folder, sizeof folder, "%s/Library/Keychains", home);
	mkdir(folder, 0700);
	int failed = 0;
#define CHECK(what, ok)                                                                            \
	do {                                                                                       \
		bool passed = (ok);                                                                \
		printf("%s %s\n", passed ? "ok" : "FAIL", what);                                    \
		failed += !passed;                                                                 \
	} while (0)
	char path[160];
	snprintf(path, sizeof path, "%s/login.keychain-finch", folder);
	SecKeychainRef keychain = NULL;
	CHECK("a keychain", !SecKeychainCreate(path, 4, "test", false, NULL, &keychain));
	SecCertificateRef certificate = (SecCertificateRef)copyItem("rsa.crt.pem");
	SecKeyRef key = (SecKeyRef)copyItem("rsa.pem");
	SecIdentityRef identity = SecIdentityCreate(NULL, certificate, key), found = NULL;
	CFStringRef site = CFSTR("https://www.example.com/shop/");
	CFArrayRef sign = CFArrayCreate(NULL, (const void *[]){kSecAttrCanSign}, 1, &kCFTypeArrayCallBacks);
	CHECK("no name", SecIdentitySetPreference(identity, NULL, 0) == errSecParam);
	CHECK("none yet", !SecIdentityCopyPreferred(site, NULL, NULL));
	CHECK("removing none", !SecIdentitySetPreferred(NULL, site, NULL));
	OSStatus set = SecIdentitySetPreferred(identity, site, NULL);
	if (set)
		printf("status %d\n", (int)set);
	CHECK("set", !set);
	CHECK("found", (found = SecIdentityCopyPreferred(site, NULL, NULL)) && CFEqual(found, identity));
	CHECK("for a use too", (found = SecIdentityCopyPreferred(site, sign, NULL)) && CFEqual(found, identity));
	CHECK("below its path", (found = SecIdentityCopyPreferred(CFSTR("https://www.example.com/shop/a/b.html?x=1"), NULL, NULL)) && CFEqual(found, identity));
	CHECK("not beside it", !SecIdentityCopyPreferred(CFSTR("https://www.example.com/other/"), NULL, NULL));
	CHECK("not for another host", !SecIdentityCopyPreferred(CFSTR("https://example.com/shop/"), NULL, NULL));
	CHECK("set again", !SecIdentitySetPreferred(identity, site, NULL));
	CFMutableDictionaryRef q = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFDictionarySetValue(q, kSecClass, kSecClassGenericPassword);
	CFDictionarySetValue(q, kSecMatchLimit, kSecMatchLimitAll);
	CFDictionarySetValue(q, kSecReturnAttributes, kCFBooleanTrue);
	CFArrayRef all = NULL;
	CHECK("one item", !SecItemCopyMatching(q, (CFTypeRef *)&all) && CFArrayGetCount(all) == 1);
	if (all) {
		CFDictionaryRef item = CFArrayGetValueAtIndex(all, 0);
		const CFStringRef names[] = {kSecAttrService, kSecAttrAccount, kSecAttrLabel, kSecAttrType};
		for (int i = 0; i < 4; i++) {
			printf("    ");
			show(CFDictionaryGetValue(item, names[i]));
			puts("|");
		}
	}
	CFDataRef issuer = SecCertificateCopyNormalizedIssuerSequence(certificate), other = CFDataCreate(NULL, (const UInt8 *)"\x30\x00", 2);
	CFArrayRef issuers = CFArrayCreate(NULL, (const void *[]){issuer}, 1, &kCFTypeArrayCallBacks);
	CFArrayRef others = CFArrayCreate(NULL, (const void *[]){other}, 1, &kCFTypeArrayCallBacks);
	CHECK("of its issuer", (found = SecIdentityCopyPreferred(site, NULL, issuers)) && CFEqual(found, identity));
	CHECK("not of another", !SecIdentityCopyPreferred(site, NULL, others));
	CHECK("a whole domain", !SecIdentitySetPreference(identity, CFSTR("*.example.org"), 0) &&
	    (found = SecIdentityCopyPreferred(CFSTR("https://a.b.example.org:444/x"), NULL, NULL)) && CFEqual(found, identity));
	CHECK("for signing alone", !SecIdentitySetPreferred(identity, CFSTR("me@example.com"), sign) &&
	    !SecIdentityCopyPreference(CFSTR("me@example.com"), CSSM_KEYUSE_SIGN, NULL, &found) &&
	    SecIdentityCopyPreference(CFSTR("me@example.com"), CSSM_KEYUSE_DECRYPT, NULL, &found) == errSecItemNotFound);
	SecCertificateRef preferred = NULL;
	CHECK("no certificate's", !SecCertificateCopyPreferred(CFSTR("me@example.com"), NULL));
	SecCertificateRef ec = (SecCertificateRef)copyItem("ec.crt.pem");
	CHECK("a certificate's", !SecCertificateSetPreferred(ec, CFSTR("me@example.com"), NULL) &&
	    (preferred = SecCertificateCopyPreferred(CFSTR("me@example.com"), sign)) && CFEqual(preferred, ec));
	CHECK("the identity's stays", !SecIdentityCopyPreference(CFSTR("me@example.com"), CSSM_KEYUSE_SIGN, NULL, &found) && CFEqual(found, identity));
	CHECK("in the keychain already", SecCertificateAddToKeychain(ec, NULL) == errSecDuplicateItem);
	CHECK("cleared", !SecIdentitySetPreferred(NULL, site, NULL) && !SecIdentityCopyPreferred(site, NULL, NULL) &&
	    !SecCertificateSetPreferred(NULL, CFSTR("me@example.com"), NULL) && !SecCertificateCopyPreferred(CFSTR("me@example.com"), NULL));
	SecKeychainDelete(keychain);
	removefile(home, NULL, REMOVEFILE_RECURSIVE);
	printf("%d failed\n", failed);
	return failed != 0;
}

int main(int argc, char **argv)
{
	if (argc > 1 && !strcmp(argv[1], "preferences"))
		return preferences();
	transforms();
	policies();
	small();
	return 0;
}
