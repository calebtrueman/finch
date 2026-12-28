/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SecItemImport, SecItemExport, their older forms, SecKeyRawSign and SecKeyRawVerify, on keys and
 * certificates made for the test. Everything stays in memory: no keychain is read or written, and
 * no passphrase is asked for. The output is compared with macOS's (tools/host-tests.sh). With
 * "keychain" as its argument, for Finch only, it imports into a keychain of its own.
 */
#include <CommonCrypto/CommonDigest.h>
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <dlfcn.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include "security-import-test.inc"

OSStatus SecKeyRawSign(SecKeyRef, SecPadding, const uint8_t *, size_t, uint8_t *, size_t *);
OSStatus SecKeyRawVerify(SecKeyRef, SecPadding, const uint8_t *, size_t, const uint8_t *, size_t);
SecIdentityRef SecIdentityCreate(CFAllocatorRef, SecCertificateRef, SecKeyRef);

static SecKeychainRef keychain;
static bool showAttributes;

static CFDataRef copyFile(const char *name)
{
	for (size_t i = 0; i < sizeof files / sizeof *files; i++)
		if (!strcmp(files[i].name, name))
			return CFDataCreate(NULL, files[i].bytes, files[i].length);
	abort();
}

static void showBytes(CFDataRef d)
{
	unsigned char hash[CC_SHA256_DIGEST_LENGTH];
	CC_SHA256(CFDataGetBytePtr(d), (CC_LONG)CFDataGetLength(d), hash);
	printf("%ld:%02x%02x%02x%02x", CFDataGetLength(d), hash[0], hash[1], hash[2], hash[3]);
}

static const char *text(CFTypeRef o)
{
	static char s[200];
	long n = 0;
	if (!o)
		return "-";
	if (CFGetTypeID(o) == CFStringGetTypeID())
		CFStringGetCString(o, s, sizeof s, kCFStringEncodingUTF8);
	else if (CFGetTypeID(o) == CFNumberGetTypeID() && CFNumberGetValue(o, kCFNumberLongType, &n))
		snprintf(s, sizeof s, "%ld", n);
	else if (CFGetTypeID(o) == CFBooleanGetTypeID())
		return CFBooleanGetValue(o) ? "yes" : "no";
	else if (CFGetTypeID(o) == CFDataGetTypeID())
		snprintf(s, sizeof s, "data %ld", CFDataGetLength(o));
	return s;
}

static void showItem(CFTypeRef o)
{
	if (CFGetTypeID(o) == SecCertificateGetTypeID()) {
		CFStringRef summary = SecCertificateCopySubjectSummary((SecCertificateRef)o);
		printf(" certificate(%s)", text(summary));
		CFRelease(summary);
	} else if (CFGetTypeID(o) == SecIdentityGetTypeID())
		printf(" identity");
	else if (CFGetTypeID(o) == SecKeyGetTypeID()) {
		CFDictionaryRef a = SecKeyCopyAttributes((SecKeyRef)o);
		printf(" key(class %s", text(CFDictionaryGetValue(a, kSecAttrKeyClass)));
		printf(" type %s", text(CFDictionaryGetValue(a, kSecAttrKeyType)));
		printf(" bits %s ", text(CFDictionaryGetValue(a, kSecAttrKeySizeInBits)));
		CFErrorRef error = NULL;
		CFDataRef d = SecKeyCopyExternalRepresentation((SecKeyRef)o, &error);
		if (d) {
			showBytes(d);
			CFRelease(d);
		} else {
			printf("%ld", error ? CFErrorGetCode(error) : 0);
			if (error)
				CFRelease(error);
		}
		printf(")");
		if (showAttributes) {
			const CFTypeRef keys[] = {kSecAttrCanEncrypt, kSecAttrCanDecrypt, kSecAttrCanDerive, kSecAttrCanSign,
				kSecAttrCanVerify, kSecAttrCanWrap, kSecAttrCanUnwrap, kSecAttrIsExtractable, kSecAttrIsSensitive,
				kSecAttrIsPermanent, kSecAttrEffectiveKeySize, kSecAttrApplicationLabel};
			for (size_t i = 0; i < sizeof keys / sizeof *keys; i++) {
				printf("%s%s", i ? " " : "\n    ", text(keys[i]));
				printf("=%s", text(CFDictionaryGetValue(a, keys[i])));
			}
		}
		CFRelease(a);
	} else
		printf(" something else");
}

typedef struct {
	const char *file, *name;
	SecExternalFormat format;
	SecExternalItemType type;
	CFTypeRef passphrase;
	SecKeyImportExportFlags flags;
	CFArrayRef attributes, usage;
	bool parameters;
} Request;

/* The items; the caller releases them. */
static CFArrayRef import(Request r, bool quiet)
{
	CFDataRef data = copyFile(r.file);
	SecItemImportExportKeyParameters k = {.version = SEC_KEY_IMPORT_EXPORT_PARAMS_VERSION, .flags = r.flags,
		.passphrase = r.passphrase, .keyAttributes = (CFMutableArrayRef)r.attributes, .keyUsage = (CFMutableArrayRef)r.usage};
	bool parameters = r.parameters || r.passphrase || r.flags || r.attributes || r.usage;
	CFStringRef name = r.name ? CFStringCreateWithCString(NULL, r.name, kCFStringEncodingUTF8) : NULL;
	SecExternalFormat format = r.format;
	SecExternalItemType type = r.type;
	CFArrayRef items = NULL;
	OSStatus status = SecItemImport(data, name, &format, &type, 0, parameters ? &k : NULL, keychain, &items);
	if (!quiet) {
		printf("%s", r.file);
		if (r.name)
			printf(" named %s", r.name);
		if (r.format || r.type)
			printf(" as %u/%u", r.format, r.type);
		if (parameters)
			printf(r.passphrase ? " with a passphrase" : " with parameters");
		printf(": %d %u/%u", (int)status, format, type);
		for (CFIndex i = 0; items && i < CFArrayGetCount(items); i++)
			showItem(CFArrayGetValueAtIndex(items, i));
		puts("");
	}
	if (name)
		CFRelease(name);
	CFRelease(data);
	return items;
}
#define SHOW(...)                                                                                  \
	do {                                                                                       \
		CFArrayRef items = import((Request){__VA_ARGS__}, false);                          \
		if (items)                                                                         \
			CFRelease(items);                                                          \
	} while (0)
#define LIST(...)                                                                                  \
	CFArrayCreate(NULL, (const void *[]){__VA_ARGS__}, sizeof((const void *[]){__VA_ARGS__}) / sizeof(void *), \
	    &kCFTypeArrayCallBacks)

static void export(const char *what, CFTypeRef item, SecExternalFormat format, bool pem, CFTypeRef passphrase)
{
	SecItemImportExportKeyParameters k = {.version = SEC_KEY_IMPORT_EXPORT_PARAMS_VERSION, .passphrase = passphrase};
	CFDataRef d = NULL;
	OSStatus status = SecItemExport(item, format, pem ? kSecItemPemArmour : 0, passphrase ? &k : NULL, &d);
	printf("%s as %u%s%s: %d ", what, format, pem ? " PEM" : "", passphrase ? " with a passphrase" : "", (int)status);
	if (d) {
		/* What's encrypted, or has random bytes, differs each time; PKCS #7 is BER from macOS and
		 * DER from Finch. */
		bool same = !passphrase && format != kSecFormatPKCS7 && format != kSecFormatSSH;
		if (same)
			showBytes(d);
		const char *p = (const char *)CFDataGetBytePtr(d);
		CFIndex n = 0;
		while (n < CFDataGetLength(d) && n < 60 && p[n] != '\n')
			n++;
		if (pem)
			printf(" %.*s", (int)n, p);
		if (!same) {
			CFArrayRef items = NULL;
			SecExternalFormat f = format == kSecFormatPEMSequence ? kSecFormatUnknown : format;
			SecExternalItemType t = kSecItemTypeUnknown;
			printf(" back: %d", (int)SecItemImport(d, NULL, &f, &t, 0, passphrase ? &k : NULL, NULL, &items));
			for (CFIndex i = 0; items && i < CFArrayGetCount(items); i++)
				if (format != kSecFormatWrappedSSH)   /* (whose size macOS gives as 0) */
					showItem(CFArrayGetValueAtIndex(items, i));
			if (items)
				CFRelease(items);
		}
		CFRelease(d);
	}
	puts("");
}

static void importing(void)
{
	CFStringRef secret = CFSTR("secret");
	CFDataRef bytes = CFDataCreate(NULL, (const UInt8 *)"secret", 6);
	puts("importing");
	const char *names[] = {"rsa.pem", "rsa.p1.der", "rsa.p8.der", "rsa.p8.pem", "rsa.e8.pem", "rsa.e8.der", "rsa.e8v1.pem",
		"rsa.dek.pem", "rsa.pub.pem", "rsa.pub.der", "rsa.pub1.pem", "rsa.pub1.der", "ec.pem", "ec.sec1.der", "ec.pub.pem",
		"ec.pub.der", "ec.e8.pem", "rsa.crt.pem", "rsa.crt.der", "two.crt.pem", "both.pem", "certs.p7b.pem", "certs.p7b.der",
		"id.p12", "id.p12.pem", "ec.p12", "signed.p7m", "enveloped.p7m", "dsa.pem", "rsa.ssh", "rsa.ssh1", "openssh", "raw32",
		"junk", "none"};
	for (size_t i = 0; i < sizeof names / sizeof *names; i++) {
		SHOW(names[i]);
		SHOW(names[i], .passphrase = secret);
	}
	puts("told what it is");
	SHOW("id.p12", ".p12", .passphrase = secret);
	SHOW("id.p12", "a.pfx", .passphrase = secret);
	SHOW("id.p12", NULL, kSecFormatPKCS12, .passphrase = secret);
	SHOW("id.p12", NULL, kSecFormatPKCS12, .passphrase = bytes);
	SHOW("id.p12", NULL, kSecFormatPKCS12);
	SHOW("id.p12", NULL, 0, kSecItemTypeAggregate, secret);
	SHOW("ec.p12", NULL, kSecFormatPKCS12, .passphrase = secret);
	SHOW("rsa.e8.der", NULL, kSecFormatWrappedPKCS8, .passphrase = bytes);
	SHOW("rsa.e8.der", "k.p8", .passphrase = secret);
	SHOW("rsa.e8.der", NULL, kSecFormatWrappedPKCS8);
	SHOW("certs.p7b.der", "x.p7b");
	SHOW("certs.p7b.der", NULL, kSecFormatPKCS7);
	SHOW("signed.p7m", NULL, kSecFormatPKCS7);
	SHOW("rsa.crt.der", NULL, kSecFormatPKCS7);
	SHOW("rsa.crt.der", "x.cer");
	SHOW("rsa.crt.pem", "x.cer.pem");
	SHOW("rsa.crt.der", NULL, 0, kSecItemTypeCertificate);
	SHOW("rsa.crt.der", NULL, 0, kSecItemTypePrivateKey);
	SHOW("rsa.crt.pem", NULL, 0, kSecItemTypePrivateKey);
	SHOW("junk", "x.cer");
	SHOW("junk", NULL, kSecFormatX509Cert);
	SHOW("junk", NULL, kSecFormatPKCS12, .passphrase = secret);
	SHOW("junk", NULL, kSecFormatPKCS7);
	SHOW("junk", NULL, kSecFormatWrappedPKCS8, .passphrase = secret);
	SHOW("junk", NULL, kSecFormatOpenSSL, kSecItemTypePrivateKey);
	SHOW("raw32", NULL, kSecFormatRawKey);
	SHOW("raw32", NULL, kSecFormatRawKey, kSecItemTypeSessionKey);
	SHOW("rsa.p8.der", NULL, kSecFormatBSAFE, kSecItemTypePrivateKey);
	SHOW("rsa.p1.der", NULL, kSecFormatOpenSSL);
	SHOW("rsa.p1.der", NULL, 0, kSecItemTypePublicKey);
	SHOW("rsa.ssh", NULL, kSecFormatSSHv2, kSecItemTypePublicKey);
	SHOW("both.pem", .flags = kSecKeyImportOnlyOne);
	puts("the wrong passphrase");
	SHOW("rsa.e8.pem", .passphrase = CFSTR("wrong"));
	SHOW("rsa.dek.pem", .passphrase = CFSTR("wrong"));
	SHOW("id.p12.pem", .passphrase = CFSTR("wrong"));
	SHOW("ec.e8.pem", .passphrase = CFSTR("wrong"));
	SHOW("rsa.ssh1w", NULL, kSecFormatWrappedSSH, .passphrase = CFSTR("wrong"));
	puts("attributes and usage");
	showAttributes = true;
	SHOW("rsa.pem");
	SHOW("ec.pub.pem");
	SHOW("raw32", NULL, kSecFormatRawKey);
	SHOW("rsa.pem", .attributes = LIST(kSecAttrIsExtractable));
	SHOW("rsa.pem", .attributes = LIST(kSecAttrIsSensitive));
	SHOW("rsa.pem", .attributes = LIST(kSecAttrIsExtractable, kSecAttrIsSensitive));
	SHOW("rsa.pem", .attributes = CFArrayCreate(NULL, NULL, 0, &kCFTypeArrayCallBacks));
	SHOW("rsa.pem", .attributes = LIST(CFSTR("x")));
	SHOW("rsa.pem", .usage = LIST(kSecAttrCanSign));
	SHOW("rsa.pem", .usage = LIST(kSecAttrCanSign, kSecAttrCanDecrypt));
	SHOW("rsa.pem", .usage = LIST(CFSTR("ANY")));
	SHOW("rsa.pem", .flags = kSecKeyNoAccessControl);
	SHOW("rsa.pem", .attributes = LIST(kSecAttrIsPermanent));
	showAttributes = false;

	puts("the older function");
	CFDataRef data = copyFile("rsa.pem");
	const CSSM_KEYATTR_FLAGS older[] = {0, CSSM_KEYATTR_EXTRACTABLE, CSSM_KEYATTR_SENSITIVE, CSSM_KEYATTR_EXTRACTABLE | CSSM_KEYATTR_SENSITIVE};
	for (int i = 0; i < 4; i++) {
		SecKeyImportExportParameters k = {.version = SEC_KEY_IMPORT_EXPORT_PARAMS_VERSION, .keyUsage = CSSM_KEYUSE_SIGN, .keyAttributes = older[i]};
		CFArrayRef items = NULL;
		printf("attributes %x: %d", older[i], (int)SecKeychainItemImport(data, NULL, NULL, NULL, 0, &k, NULL, &items));
		if (items) {
			showItem(CFArrayGetValueAtIndex(items, 0));
			CFDataRef out = NULL;
			printf(", exported %d", (int)SecKeychainItemExport(CFArrayGetValueAtIndex(items, 0), kSecFormatOpenSSL, 0, NULL, &out));
			CFRelease(items);
		}
		puts("");
	}
	printf("no data %d\n", (int)SecItemImport(NULL, NULL, NULL, NULL, 0, NULL, NULL, NULL));
	printf("no items wanted %d\n", (int)SecItemImport(data, NULL, NULL, NULL, 0, NULL, NULL, NULL));
	CFRelease(data);
	CFRelease(bytes);
}

static void exporting(void)
{
	CFStringRef secret = CFSTR("secret");
	puts("exporting");
	const char *names[] = {"rsa.pem", "rsa.pub.pem", "ec.pem", "ec.pub.pem", "rsa.crt.pem", "dsa.pem"};
	for (int clear = 0; clear < 2; clear++)
		for (int i = 0; i < 6; i++) {
			CFArrayRef items = import((Request){names[i], .attributes = clear ? LIST(kSecAttrIsExtractable) : NULL}, true);
			CFTypeRef item = CFArrayGetValueAtIndex(items, 0);
			char what[64];
			snprintf(what, sizeof what, "%s%s", names[i], clear ? " extractable" : "");
			for (SecExternalFormat f = kSecFormatUnknown; f <= kSecFormatSSHv2; f++) {
				/* Not compared: SSL's form of an EC key, which macOS writes and doesn't read; a DSA key's
				 * oldest form; and PKCS #12 of items without a keychain, which macOS refuses. */
				bool ec = i == 2, dsa = i == 5;
				for (int pem = 0; pem < 2; pem++) {
					if (!(dsa && f == kSecFormatBSAFE))
						export(what, item, f, pem, NULL);
					if (f != kSecFormatPKCS12 && !(ec && f == kSecFormatWrappedOpenSSL) && !(dsa && f == kSecFormatBSAFE))
						export(what, item, f, pem, secret);
				}
			}
			CFRelease(items);
		}
	CFArrayRef certificates = import((Request){"two.crt.pem"}, true);
	CFArrayRef both = import((Request){"both.pem", .attributes = LIST(kSecAttrIsExtractable)}, true);
	for (SecExternalFormat f = kSecFormatUnknown; f <= kSecFormatSSHv2; f++)
		for (int pem = 0; pem < 2; pem++) {
			export("two certificates", certificates, f, pem, NULL);
			export("a certificate and a key", both, f, pem, NULL);
		}
	CFTypeRef certificate = CFArrayGetValueAtIndex(certificates, 0);
	CFArrayRef one = LIST(certificate), none = CFArrayCreate(NULL, NULL, 0, &kCFTypeArrayCallBacks);
	export("a list of one", one, kSecFormatUnknown, true, NULL);
	export("a list of none", none, kSecFormatUnknown, true, NULL);
	export("a string", CFSTR("x"), kSecFormatUnknown, false, NULL);
	SecIdentityRef identity = SecIdentityCreate(NULL, (SecCertificateRef)CFArrayGetValueAtIndex(both, 0), (SecKeyRef)CFArrayGetValueAtIndex(both, 1));
	for (SecExternalFormat f = kSecFormatUnknown; f <= kSecFormatSSHv2; f++)
		export("an identity", identity, f, false, NULL);
	const UInt8 *p = NULL;
	CFDataRef d = NULL;
	CFArrayRef items = import((Request){"rsa.pub.pem"}, true);
	const SecExternalFormat shown[] = {kSecFormatBSAFE, kSecFormatSSH, kSecFormatSSHv2};
	for (int i = 0; i < 3; i++) {
		if (!SecItemExport(CFArrayGetValueAtIndex(items, 0), shown[i], i ? 0 : kSecItemPemArmour, NULL, &d) && (p = CFDataGetBytePtr(d)))
			printf("%.*s", (int)CFDataGetLength(d), p);
	}
	CFRelease(items);
	CFDataRef raw = copyFile("rsa.p1.der");
	CFDictionaryRef a = CFDictionaryCreate(NULL, (const void *[]){kSecAttrKeyType, kSecAttrKeyClass},
	    (const void *[]){kSecAttrKeyTypeRSA, kSecAttrKeyClassPrivate}, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	SecKeyRef made = SecKeyCreateWithData(raw, a, NULL);
	export("SecKeyCreateWithData's", made, kSecFormatUnknown, true, NULL);
	export("SecKeyCreateWithData's", made, kSecFormatWrappedPKCS8, true, secret);
	CFRelease(made);
	CFRelease(a);
	CFRelease(raw);
	CFRelease(identity);
	CFRelease(one);
	CFRelease(none);
	CFRelease(certificates);
	CFRelease(both);
}

static void signing(void)
{
	puts("raw signing");
	const char *names[][2] = {{"rsa.pem", "rsa.pub.pem"}, {"ec.pem", "ec.pub.pem"}};
	const struct {SecPadding padding; size_t length;} cases[] = {{kSecPaddingNone, 20}, {kSecPaddingNone, 256}, {kSecPaddingPKCS1, 20},
		{kSecPaddingPKCS1, 245}, {kSecPaddingPKCS1, 246}, {kSecPaddingPKCS1MD2, 16}, {kSecPaddingPKCS1MD5, 16}, {kSecPaddingPKCS1SHA1, 20},
		{kSecPaddingPKCS1SHA1, 16}, {kSecPaddingPKCS1SHA224, 28}, {kSecPaddingPKCS1SHA256, 32}, {kSecPaddingPKCS1SHA256, 20},
		{kSecPaddingPKCS1SHA384, 48}, {kSecPaddingPKCS1SHA512, 64}, {kSecPaddingOAEP, 20}, {99, 20}};
	for (int kind = 0; kind < 2; kind++) {
		CFArrayRef secrets = import((Request){names[kind][0]}, true), publics = import((Request){names[kind][1]}, true);
		SecKeyRef secret = (SecKeyRef)CFArrayGetValueAtIndex(secrets, 0), public = (SecKeyRef)CFArrayGetValueAtIndex(publics, 0);
		for (size_t i = 0; i < sizeof cases / sizeof *cases; i++) {
			uint8_t in[256], sig[600];
			memset(in, 7, sizeof in);
			in[0] = 0;
			size_t length = sizeof sig;
			SecPadding padding = cases[i].padding;
			OSStatus status = SecKeyRawSign(secret, padding, in, cases[i].length, sig, &length);
			printf("%s padding %x, %zu bytes: %d", names[kind][0], padding, cases[i].length, (int)status);
			if (!status) {
				CFDataRef d = CFDataCreate(NULL, sig, length);
				if (!kind) {
					printf(" ");
					showBytes(d);
				}
				CFRelease(d);
				printf(" verified %d", (int)SecKeyRawVerify(public, padding, in, cases[i].length, sig, length));
				in[1] ^= 1;
				printf(", other data %d", (int)SecKeyRawVerify(public, padding, in, cases[i].length, sig, length));
				in[1] ^= 1;
				sig[length - 1] ^= 1;
				printf(", changed %d", (int)SecKeyRawVerify(public, padding, in, cases[i].length, sig, length));
				size_t small = 10;
				printf(", no room %d", (int)SecKeyRawSign(secret, padding, in, cases[i].length, sig, &small));
			}
			puts("");
		}
		uint8_t in[20] = {1}, sig[600];
		size_t length = sizeof sig;
		printf("a public key signs: %d\n", (int)SecKeyRawSign(public, kSecPaddingPKCS1SHA1, in, sizeof in, sig, &length));
		length = sizeof sig;
		SecKeyRawSign(secret, kSecPaddingPKCS1SHA1, in, sizeof in, sig, &length);
		printf("a private key verifies: %d\n", (int)SecKeyRawVerify(secret, kSecPaddingPKCS1SHA1, in, sizeof in, sig, length));
		CFRelease(secrets);
		CFRelease(publics);
	}
}

/* Finch only: into a keychain made for it, and what macOS refuses or answers differently. */
static int inKeychain(void)
{
	/* (on macOS the keychain would join the person's search list) */
	if (!dlsym(RTLD_DEFAULT, "_FinchSSLEndWriting")) {
		puts("not on Finch's Security: nothing done");
		return 1;
	}
	int failed = 0;
#define CHECK(what, ok)                                                                            \
	do {                                                                                       \
		bool passed = (ok);                                                                \
		printf("%s %s\n", passed ? "ok" : "FAIL", what);                                    \
		failed += !passed;                                                                 \
	} while (0)
	CFStringRef secret = CFSTR("secret");
	char folder[] = "/tmp/finch-import-XXXXXX", path[128];
	if (!mkdtemp(folder))
		return 1;
	snprintf(path, sizeof path, "%s/test.keychain", folder);
	OSStatus made = SecKeychainCreate(path, 4, "test", false, NULL, &keychain);
	CHECK("a keychain", !made);
	if (made)
		return 1;
	CFArrayRef items = import((Request){"id.p12", ".p12", .passphrase = secret}, false);
	CHECK("an identity and the other certificate", items && CFArrayGetCount(items) == 2 &&
	    CFGetTypeID(CFArrayGetValueAtIndex(items, 0)) == SecIdentityGetTypeID() &&
	    CFGetTypeID(CFArrayGetValueAtIndex(items, 1)) == SecCertificateGetTypeID());
	CFArrayRef again = import((Request){"id.p12", ".p12", .passphrase = secret}, false);
	CHECK("not twice", !again);
	CFMutableDictionaryRef q = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
	CFArrayRef where = LIST(keychain);
	CFDictionarySetValue(q, kSecClass, kSecClassIdentity);
	CFDictionarySetValue(q, kSecMatchSearchList, where);
	CFDictionarySetValue(q, kSecReturnRef, kCFBooleanTrue);
	CFTypeRef found = NULL;
	CHECK("found in the keychain", !SecItemCopyMatching(q, &found) && found && CFGetTypeID(found) == SecIdentityGetTypeID());
	CFDictionarySetValue(q, kSecClass, kSecClassKey);
	CFDictionaryRemoveValue(q, kSecReturnRef);
	CFDictionarySetValue(q, kSecReturnAttributes, kCFBooleanTrue);
	CFTypeRef attributes = NULL;
	CHECK("the key has the file's name for it", !SecItemCopyMatching(q, &attributes) &&
	    !strcmp(text(CFDictionaryGetValue(attributes, kSecAttrLabel)), "My identity"));
	SecKeychainDelete(keychain);
	CFRelease(keychain);
	keychain = NULL;
	rmdir(folder);
	if (items) {
		CFDataRef out = NULL;
		SecItemImportExportKeyParameters k = {.version = SEC_KEY_IMPORT_EXPORT_PARAMS_VERSION, .passphrase = secret};
		CHECK("exported as PKCS #12", !SecItemExport(items, kSecFormatPKCS12, 0, &k, &out));
		CFDictionaryRef o = CFDictionaryCreate(NULL, (const void *[]){kSecImportExportPassphrase, kSecImportToMemoryOnly},
		    (const void *[]){secret, kCFBooleanTrue}, 2, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
		CFArrayRef back = NULL;
		CHECK("read by SecPKCS12Import", out && !SecPKCS12Import(out, o, &back) && CFArrayGetCount(back) == 1);
		CFDictionaryRef first = back ? CFArrayGetValueAtIndex(back, 0) : NULL;
		CHECK("with its identity", first && CFEqual(CFDictionaryGetValue(first, kSecImportItemIdentity), CFArrayGetValueAtIndex(items, 0)));
		CHECK("and both certificates", first && CFArrayGetCount(CFDictionaryGetValue(first, kSecImportItemCertChain)) == 2);
	}
	CFArrayRef ec = import((Request){"ec.p8.pem"}, false), aes = import((Request){"rsa.e8aes.pem", .passphrase = secret}, false);
	CHECK("an EC key in PKCS #8", ec && CFArrayGetCount(ec) == 1);
	CHECK("AES", aes && CFArrayGetCount(aes) == 1);
	CFArrayRef ssh = import((Request){"rsa.ssh1w", NULL, kSecFormatWrappedSSH, .passphrase = secret}, false);
	CFArrayRef plain = import((Request){"rsa.pem"}, true);
	CHECK("SSH's encrypted key", ssh && CFEqual(CFArrayGetValueAtIndex(ssh, 0), CFArrayGetValueAtIndex(plain, 0)));
	printf("%d failed\n", failed);
	return failed != 0;
}

int main(int argc, char **argv)
{
	if (argc > 1 && !strcmp(argv[1], "keychain"))
		return inKeychain();
	importing();
	exporting();
	signing();
	return 0;
}
