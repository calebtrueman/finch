/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Servers' certificates that come without their intermediate ones, which Security fetches from the addresses in them.
 * tools/test-issuers.sh makes the certificates and serves the intermediate ones on the loopback interface.
 *
 *   finch-security-issuers-test FOLDER
 */
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <stdio.h>
#include <stdlib.h>

static SecCertificateRef
certificate(const char *folder, const char *name)
{
	char path[1024];
	static UInt8 bytes[1 << 16];
	snprintf(path, sizeof path, "%s/%s.der", folder, name);
	FILE *f = fopen(path, "rb");
	size_t n = f ? fread(bytes, 1, sizeof bytes, f) : 0;
	if (f)
		fclose(f);
	CFDataRef der = CFDataCreate(NULL, bytes, (CFIndex)n);
	SecCertificateRef c = SecCertificateCreateWithData(NULL, der);
	CFRelease(der);
	if (!c) {
		printf("no certificate %s\n", path);
		exit(2);
	}
	return c;
}

static void
judge(const char *folder, const char *name, bool network)
{
	SecPolicyRef policy = SecPolicyCreateSSL(true, CFSTR("issuers.finch.test"));
	SecCertificateRef leaf = certificate(folder, name), root = certificate(folder, "root");
	CFArrayRef anchors = CFArrayCreate(NULL, (const void **)&root, 1, &kCFTypeArrayCallBacks);
	SecTrustRef trust = NULL;
	SecTrustCreateWithCertificates(leaf, policy, &trust);
	SecTrustSetAnchorCertificates(trust, anchors);
	if (!network) /* (allowed by default, for a server's certificate) */
		SecTrustSetNetworkFetchAllowed(trust, false);
	CFErrorRef error = NULL;
	bool ok = SecTrustEvaluateWithError(trust, &error);
	CFArrayRef chain = SecTrustCopyCertificateChain(trust);
	printf("%s%s: trusted %d, error %ld, chain", name, network ? "" : ", no network", ok, error ? (long)CFErrorGetCode(error) : 0L);
	for (CFIndex i = 0; chain && i < CFArrayGetCount(chain); i++) {
		CFStringRef subject = SecCertificateCopySubjectSummary((SecCertificateRef)CFArrayGetValueAtIndex(chain, i));
		char text[64] = "?";
		CFStringGetCString(subject, text, sizeof text, kCFStringEncodingUTF8);
		printf("%s %s", i ? "," : "", text);
		CFRelease(subject);
	}
	puts("");
	if (chain)
		CFRelease(chain);
	if (error)
		CFRelease(error);
	CFRelease(trust);
	CFRelease(anchors);
	CFRelease(policy);
	CFRelease(leaf);
	CFRelease(root);
}

int
main(int argc, char **argv)
{
	if (argc != 2)
		return 2;
	judge(argv[1], "one", false);
	judge(argv[1], "one", true);
	judge(argv[1], "one", true); /* (not fetched again) */
	judge(argv[1], "two", true);
	judge(argv[1], "bag", true);
	judge(argv[1], "pem", true);
	judge(argv[1], "wrong", true);
	judge(argv[1], "missing", true);
	judge(argv[1], "nowhere", true);
	return 0;
}
