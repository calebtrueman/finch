/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Chains as sites send them, judged offline at the time they were sent: as they came, in another order, with parts
 * missing or changed, for another host and at other times; under the roots in the folder, or the system's.
 *
 *   finch-trust-chains-test FOLDER            NAME.pem: a server's certificates, its own first; NAME.site: its host, and
 *                                             the time in seconds; NAME.root: roots, which count instead of the system's
 *   finch-trust-chains-test FOLDER --system   the system's roots, whatever is in the folder
 *   finch-trust-chains-test FOLDER --service  the same in a sandbox that has trustd and not the roots (Finch's trustd)
 */
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <dirent.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>

int sandbox_init_with_parameters(const char *profile, uint64_t flags, const char *const parameters[], char **error);

static CFMutableArrayRef
certificates(const char *path)
{
    static char pem[1 << 20];
    CFMutableArrayRef all = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    FILE *f = fopen(path, "r");
    size_t n = f ? fread(pem, 1, sizeof pem - 1, f) : 0;
    if (f)
        fclose(f);
    pem[n] = 0;
    for (char *at = pem; (at = strstr(at, "-----BEGIN CERTIFICATE-----"));) {
        CFMutableDataRef der = CFDataCreateMutable(NULL, 0);
        unsigned bits = 0, held = 0;
        for (at += 27; *at && *at != '-'; at++) {
            static const char digits[] = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/";
            const char *d = strchr(digits, *at);
            if (!d)
                continue;
            held = held << 6 | (unsigned)(d - digits);
            if ((bits += 6) >= 8) {
                UInt8 byte = (UInt8)(held >> (bits -= 8));
                CFDataAppendBytes(der, &byte, 1);
            }
        }
        SecCertificateRef c = SecCertificateCreateWithData(NULL, der);
        if (c)
            CFArrayAppendValue(all, c);
    }
    return all;
}

static void
judge(const char *what, CFArrayRef sent, CFArrayRef roots, const char *host, double when)
{
    CFStringRef name = CFStringCreateWithCString(NULL, host, kCFStringEncodingUTF8);
    SecPolicyRef policy = SecPolicyCreateSSL(true, name);
    SecTrustRef trust = NULL;
    if (SecTrustCreateWithCertificates(sent, policy, &trust) || !trust) {
        printf("  %s: no trust\n", what);
        return;
    }
    SecTrustSetNetworkFetchAllowed(trust, false);
    CFDateRef date = CFDateCreate(NULL, when - kCFAbsoluteTimeIntervalSince1970);
    SecTrustSetVerifyDate(trust, date);
    if (roots)
        SecTrustSetAnchorCertificates(trust, roots);
    CFErrorRef error = NULL;
    bool ok = SecTrustEvaluateWithError(trust, &error);
    SecTrustResultType result = 0;
    SecTrustGetTrustResult(trust, &result);
    printf("  %s: trusted %d, error %ld, result %u, chain", what, ok, error ? (long)CFErrorGetCode(error) : 0L, result);
    CFArrayRef chain = SecTrustCopyCertificateChain(trust);
    for (CFIndex i = 0; chain && i < CFArrayGetCount(chain); i++) {
        SecCertificateRef c = (SecCertificateRef)CFArrayGetValueAtIndex(chain, i);
        CFStringRef summary = SecCertificateCopySubjectSummary(c);
        CFDataRef subject = SecCertificateCopyNormalizedSubjectSequence(c), issuer = SecCertificateCopyNormalizedIssuerSequence(c);
        char text[128] = "?";
        if (summary)
            CFStringGetCString(summary, text, sizeof text, kCFStringEncodingUTF8);
        printf("%s %s%s", i ? "," : "", text, subject && issuer && CFEqual(subject, issuer) ? " (its own)" : "");
    }
    puts("");
}

static CFMutableArrayRef
without(CFArrayRef all, CFIndex which)
{
    CFMutableArrayRef some = CFArrayCreateMutableCopy(NULL, 0, all);
    CFArrayRemoveValueAtIndex(some, which);
    return some;
}

/* with one byte of a certificate's signature (its last) changed */
static CFMutableArrayRef
changed(CFArrayRef all, CFIndex which)
{
    CFDataRef der = SecCertificateCopyData((SecCertificateRef)CFArrayGetValueAtIndex(all, which));
    CFMutableDataRef bad = CFDataCreateMutableCopy(NULL, 0, der);
    CFDataGetMutableBytePtr(bad)[CFDataGetLength(bad) - 1] ^= 1;
    SecCertificateRef c = SecCertificateCreateWithData(NULL, bad);
    CFMutableArrayRef some = CFArrayCreateMutableCopy(NULL, 0, all);
    if (c)
        CFArraySetValueAtIndex(some, which, c);
    return some;
}

static int
by_name(const void *a, const void *b) { return strcmp(*(char *const *)a, *(char *const *)b); }

int
main(int argc, char **argv)
{
    if (argc < 2)
        return 2;
    const char *folder = argv[1];
    bool system = argc > 2;
    if (argc > 2 && !strcmp(argv[2], "--service")) {
        char profile[2048], *error = NULL;
        snprintf(profile, sizeof profile, "(version 1)(deny default)(import \"system.sb\")(allow mach-bootstrap)(allow syscall*)"
            "(allow file-read* (subpath \"%s\"))(allow mach-lookup (global-name \"com.apple.trustd\") (global-name \"com.apple.trustd.agent\"))", folder);
        if (sandbox_init_with_parameters(profile, 0, NULL, &error)) {
            printf("no sandbox: %s\n", error);
            return 2;
        }
    }
    char *names[64], path[1024];
    int n = 0;
    CFMutableArrayRef roots = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
    DIR *d = opendir(folder);
    for (struct dirent *e; d && (e = readdir(d));) {
        char *dot = strrchr(e->d_name, '.');
        snprintf(path, sizeof path, "%s/%s", folder, e->d_name);
        if (dot && !strcmp(dot, ".root"))
            CFArrayAppendArray(roots, certificates(path), CFRangeMake(0, CFArrayGetCount(certificates(path))));
        else if (dot && !strcmp(dot, ".site") && n < 64)
            *dot = 0, names[n++] = strdup(e->d_name);
    }
    qsort(names, (size_t)n, sizeof *names, by_name);
    system |= !CFArrayGetCount(roots);
    if (!n)
        printf("nothing in %s\n", folder);
    for (int i = 0; i < n; i++) {
        char host[256] = "";
        double when = 0;
        snprintf(path, sizeof path, "%s/%s.site", folder, names[i]);
        FILE *f = fopen(path, "r");
        if (!f || fscanf(f, "%255s %lf", host, &when) != 2)
            return 2;
        fclose(f);
        snprintf(path, sizeof path, "%s/%s.pem", folder, names[i]);
        CFMutableArrayRef sent = certificates(path);
        CFIndex count = CFArrayGetCount(sent);
        for (CFIndex r = system ? -1 : 0; r < (system ? 0 : CFArrayGetCount(roots) + 1); r++) {
            /* (each root alone, then all) */
            CFArrayRef own = NULL;
            if (!system) {
                const void *one = r < CFArrayGetCount(roots) ? CFArrayGetValueAtIndex(roots, r) : NULL;
                own = one ? CFArrayCreate(NULL, &one, 1, &kCFTypeArrayCallBacks) : roots;
                CFStringRef which = one ? SecCertificateCopySubjectSummary((SecCertificateRef)one) : CFSTR("all roots");
                char text[128] = "?";
                CFStringGetCString(which, text, sizeof text, kCFStringEncodingUTF8);
                printf("%s, %s\n", names[i], text);
            } else {
                printf("%s\n", names[i]);
            }
            judge("as sent", sent, own, host, when);
            judge("another host", sent, own, "other.example", when);
            judge("a year before", sent, own, host, when - 365 * 86400.);
            judge("two years later", sent, own, host, when + 2 * 365 * 86400.);
            char what[64];
            for (CFIndex c = 0; c < count; c++) {
                if (c) {
                    snprintf(what, sizeof what, "without number %ld", (long)c);
                    judge(what, without(sent, c), own, host, when);
                }
                snprintf(what, sizeof what, "number %ld changed", (long)c);
                judge(what, changed(sent, c), own, host, when);
            }
            CFMutableArrayRef turned = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
            CFArrayAppendValue(turned, CFArrayGetValueAtIndex(sent, 0));
            for (CFIndex c = count - 1; c > 0; c--)
                CFArrayAppendValue(turned, CFArrayGetValueAtIndex(sent, c));
            judge("in another order", turned, own, host, when);
        }
    }
    return 0;
}
