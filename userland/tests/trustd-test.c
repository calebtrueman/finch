/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * trustd (userland/trustd), in the VM only, run by tools/vm/test-trustd.sh after root has trusted the
 * test's root: trusts judged in a sandbox that refuses the roots come out as they do without a sandbox, a
 * sandbox that refuses trustd as well trusts nothing, and trustd survives requests that make no sense.
 *
 *   finch-trustd-test ROOT.pem SERVER.pem     (SERVER.pem: a certificate for trust.finch.test)
 */
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <mach-o/dyld.h>
#include <sandbox.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <sys/wait.h>
#include <unistd.h>
#include <xpc/xpc.h>
#include "../Security/SecTrustService.h"

int sandbox_init_with_parameters(const char *profile, uint64_t flags, const char *const parameters[], char **error);
CFDataRef SecTrustSerialize(SecTrustRef trust, CFErrorRef *error);

static int failures;
static SecCertificateRef web; /* a root of the system's own that says nothing of its use, so it passes for a server too */

static void
check(bool ok, const char *what)
{
    printf("%s  %s\n", ok ? "ok  " : "FAIL", what);
    failures += !ok;
}

/* the certificate of that number in a PEM file, or NULL */
static SecCertificateRef
numbered(const char *path, int number)
{
    static char pem[1 << 20];
    FILE *f = fopen(path, "r");
    size_t n = f ? fread(pem, 1, sizeof pem - 1, f) : 0;
    if (f)
        fclose(f);
    pem[n] = 0;
    char *at = strstr(pem, "-----BEGIN CERTIFICATE-----");
    while (at && number--)
        at = strstr(at + 27, "-----BEGIN CERTIFICATE-----");
    if (!at)
        return NULL;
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
    CFRelease(der);
    return c;
}

static SecCertificateRef
certificate(const char *path)
{
    SecCertificateRef c = numbered(path, 0);
    if (!c) {
        printf("no certificate in %s\n", path);
        exit(2);
    }
    return c;
}

enum { PLAIN, OTHER_HOST, LATE, OWN_ROOTS, NO_ROOTS, EXCEPTION, NOT_SSL, WEB_ROOT, CASES };
static const char *const names[CASES] = {"a server under a root the administrator trusts", "the same for another host", "the same in 2099",
    "the caller's own roots alone, with its root", "the caller's own roots alone, without it",
    "another host, with the exception for it", "a basic policy, which doesn't take web roots",
    "a root of the system's own list"};

static SecTrustRef
make(int which, SecCertificateRef root, SecCertificateRef server)
{
    if (which == WEB_ROOT)
        server = web;
    SecPolicyRef policy = which == WEB_ROOT ? SecPolicyCreateSSL(true, NULL) : which == NOT_SSL ? SecPolicyCreateBasicX509()
        : SecPolicyCreateSSL(true, which == OTHER_HOST || which == EXCEPTION ? CFSTR("other.finch.test") : CFSTR("trust.finch.test"));
    SecTrustRef trust = NULL;
    SecTrustCreateWithCertificates(server, policy, &trust);
    CFRelease(policy);
    if (which == LATE) {
        CFDateRef date = CFDateCreate(NULL, 98 * 365.25 * 86400);
        SecTrustSetVerifyDate(trust, date);
        CFRelease(date);
    }
    if (which == OWN_ROOTS || which == NO_ROOTS) {
        const void *own[] = {root};
        CFArrayRef anchors = CFArrayCreate(NULL, own, which == OWN_ROOTS, &kCFTypeArrayCallBacks);
        SecTrustSetAnchorCertificates(trust, anchors);
        CFRelease(anchors);
    }
    if (which == EXCEPTION) {
        (void)!SecTrustEvaluateWithError(trust, NULL);
        CFDataRef exceptions = SecTrustCopyExceptions(trust);
        SecTrustSetExceptions(trust, exceptions);
        if (exceptions)
            CFRelease(exceptions);
    }
    return trust;
}

/* the verdict, its reason and the chain */
static void
judge(int which, SecCertificateRef root, SecCertificateRef server, char out[256])
{
    SecTrustRef trust = make(which, root, server);
    CFErrorRef error = NULL;
    bool ok = SecTrustEvaluateWithError(trust, &error);
    SecTrustResultType result = 0;
    SecTrustGetTrustResult(trust, &result);
    CFArrayRef chain = SecTrustCopyCertificateChain(trust);
    int n = snprintf(out, 256, "trusted %d, error %ld, result %u, chain", ok, error ? (long)CFErrorGetCode(error) : 0L, result);
    for (CFIndex i = 0; chain && i < CFArrayGetCount(chain); i++) {
        CFStringRef name = SecCertificateCopySubjectSummary((SecCertificateRef)CFArrayGetValueAtIndex(chain, i));
        char text[64] = "?";
        if (name)
            CFStringGetCString(name, text, sizeof text, kCFStringEncodingUTF8);
        n += snprintf(out + n, 256 - (size_t)n, "%s %s", i ? "," : "", text);
    }
}

static const char allowed[] = "(version 1)(deny default)(import \"system.sb\")(allow mach-bootstrap)(allow syscall*)"
    "(allow file-read* (subpath \"/usr/local\"))(allow mach-lookup (global-name \"" FINCH_TRUST_SERVICE_SYSTEM "\") (global-name \""
    FINCH_TRUST_SERVICE_AGENT "\"))";
static const char refused[] = "(version 1)(deny default)(import \"system.sb\")(allow mach-bootstrap)(allow syscall*)"
    "(allow file-read* (subpath \"/usr/local\"))";

/* every case in a sandboxed child, which writes a line for each */
static void
sandboxed(const char *profile, char **argv, char out[CASES][256])
{
    int fds[2];
    pipe(fds);
    fflush(stdout);
    pid_t child = fork();
    if (!child) {
        /* (again from the start: a child of fork can't use XPC) */
        char self[1024];
        uint32_t size = sizeof self;
        dup2(fds[1], 3);
        if (!_NSGetExecutablePath(self, &size))
            execl(self, argv[0], "--judge", profile, argv[1], argv[2], (char *)NULL);
        _exit(9);
    }
    close(fds[1]);
    FILE *f = fdopen(fds[0], "r");
    for (int i = 0; i < CASES; i++) {
        out[i][0] = 0;
        if (fgets(out[i], 256, f))
            out[i][strcspn(out[i], "\n")] = 0;
    }
    fclose(f);
    int status = 0;
    waitpid(child, &status, 0);
    if (status)
        printf("the child ended with %#x\n", status);
}

static xpc_object_t
ask(xpc_object_t request)
{
    xpc_connection_t c = xpc_connection_create_mach_service(geteuid() ? FINCH_TRUST_SERVICE_AGENT : FINCH_TRUST_SERVICE_SYSTEM, NULL, 0);
    xpc_connection_set_event_handler(c, ^(xpc_object_t event) { (void)event; });
    xpc_connection_resume(c);
    xpc_object_t reply = xpc_connection_send_message_with_reply_sync(c, request);
    xpc_connection_cancel(c);
    return reply;
}

/* a trust as SecTrustSerialize writes it, with one thing wrong */
static CFDataRef
wrong(CFDataRef good, int how)
{
    CFMutableDictionaryRef d = (CFMutableDictionaryRef)CFPropertyListCreateWithData(NULL, good, kCFPropertyListMutableContainersAndLeaves, NULL, NULL);
    CFMutableArrayRef policies = (CFMutableArrayRef)CFDictionaryGetValue(d, CFSTR("policies"));
    CFMutableDictionaryRef policy = (CFMutableDictionaryRef)CFArrayGetValueAtIndex(policies, 0);
    int seven = 7;
    CFNumberRef number = CFNumberCreate(NULL, kCFNumberIntType, &seven);
    CFMutableArrayRef list = (CFMutableArrayRef)CFDictionaryGetValue(d, CFSTR("certificates"));
    switch (how) {
    case 0: CFDictionarySetValue(policy, kSecPolicyName, number); break;
    case 1: CFDictionarySetValue(policy, kSecPolicyOid, number); break;
    case 2: CFDictionarySetValue(d, CFSTR("anchors"), number); break;
    case 3: CFArraySetValueAtIndex(list, 0, number); break;
    case 4: CFArrayRemoveAllValues(list); break;
    case 5: CFArrayRemoveAllValues(policies); break;
    case 6: CFDictionarySetValue(d, CFSTR("policies"), number); break;
    case 7: CFDictionarySetValue(policy, kSecPolicyClient, CFSTR("yes")); break;
    }
    return CFPropertyListCreateData(NULL, d, kCFPropertyListBinaryFormat_v1_0, 0, NULL);
}

static void
nonsense(SecCertificateRef root, SecCertificateRef server)
{
    CFDataRef good = SecTrustSerialize(make(PLAIN, root, server), NULL);
    int answered = 0, judged = 0;
    for (int i = 0; i < 14; i++) {
        xpc_object_t request = xpc_dictionary_create(NULL, NULL, 0);
        if (i != 8)
            xpc_dictionary_set_string(request, "operation", i == 9 ? "obey" : "evaluate");
        CFDataRef data = i < 8 ? wrong(good, i) : good;
        if (i == 10)
            xpc_dictionary_set_string(request, "trust", "me");
        else if (i == 11)
            xpc_dictionary_set_data(request, "trust", CFDataGetBytePtr(good), (size_t)CFDataGetLength(good) / 2);
        else if (i != 12)
            xpc_dictionary_set_data(request, "trust", CFDataGetBytePtr(data), (size_t)CFDataGetLength(data));
        xpc_object_t reply = ask(request);
        if (reply && xpc_get_type(reply) == XPC_TYPE_DICTIONARY) {
            answered++;
            if (xpc_dictionary_get_value(reply, "result")) {
                judged++;
                if (i != 13)
                    printf("  request %d was judged\n", i);
            }
        } else
            printf("  request %d had no reply\n", i);
    }
    check(answered == 14, "each of 13 requests that make no sense, and a good one, is answered");
    check(judged == 1, "only the good one is judged");
}

/* (the child finds it before its sandbox is on) */
static SecCertificateRef
web_root(void)
{
    SecCertificateRef c;
    for (int i = 0; (c = numbered("/etc/ssl/cert.pem", i)); i++) {
        SecPolicyRef policy = SecPolicyCreateSSL(true, NULL);
        SecTrustRef trust = NULL;
        SecTrustCreateWithCertificates(c, policy, &trust);
        CFRelease(policy);
        bool ok = SecTrustEvaluateWithError(trust, NULL);
        CFRelease(trust);
        if (ok)
            return c;
        CFRelease(c);
    }
    printf("no root of the system's own that passes for a server\n");
    exit(2);
}

int
main(int argc, char **argv)
{
    setvbuf(stdout, NULL, _IOLBF, 0);
    if (argc == 5 && !strcmp(argv[1], "--judge")) {
        SecCertificateRef root = certificate(argv[3]), server = certificate(argv[4]);
        web = web_root();
        char *error = NULL, line[256];
        if (sandbox_init_with_parameters(argv[2], 0, NULL, &error)) {
            fprintf(stderr, "no sandbox: %s\n", error);
            return 3;
        }
        for (int i = 0; i < CASES; i++) {
            judge(i, root, server, line);
            dprintf(3, "%s\n", line);
        }
        return 0;
    }
    if (argc != 3)
        return 2;
    SecCertificateRef root = certificate(argv[1]), server = certificate(argv[2]);
    web = web_root();
    char here[CASES][256], there[CASES][256], alone[CASES][256];
    for (int i = 0; i < CASES; i++)
        judge(i, root, server, here[i]);
    sandboxed(allowed, argv, there);
    for (int i = 0; i < CASES; i++) {
        printf("%s\n  %s\n", names[i], here[i]);
        check(!strcmp(here[i], there[i]), "the same in a sandbox, by trustd");
        if (strcmp(here[i], there[i]))
            printf("  %s\n", there[i]);
    }
    check(!strncmp(here[PLAIN], "trusted 1", 9), "the test's root is one the administrator trusts");
    check(!strncmp(here[WEB_ROOT], "trusted 1", 9), "the system's own is trusted");
    sandboxed(refused, argv, alone);
    check(!strncmp(alone[PLAIN], "trusted 0", 9), "no roots and no trustd: not trusted");
    check(!strcmp(alone[OWN_ROOTS], here[OWN_ROOTS]), "nor needed for the caller's own roots");
    nonsense(root, server);
    judge(PLAIN, root, server, here[0]);
    sandboxed(allowed, argv, there);
    check(!strcmp(here[0], there[0]), "and trustd still judges after them");
    printf("%d failures\n", failures);
    return failures != 0;
}
