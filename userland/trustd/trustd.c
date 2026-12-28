/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * trustd: evaluates trusts for processes whose sandbox refuses the system's root certificates, such as
 * WebKit's network process (../Security/SecTrustService.h has the messages). The evaluation is
 * Security.framework's own, here with the roots and the user's trust settings in reach.
 *
 *   trustd            the system's instance, com.apple.trustd, for root's processes
 *   trustd --agent    a user's, com.apple.trustd.agent
 *
 * What it reads comes from sandboxed processes, so it runs in a sandbox itself
 * (com.apple.trustd.sb): it can read certificates and settings, write nothing and reach no network. A
 * revocation check therefore uses only responses the client passes on.
 */
#include <CoreFoundation/CoreFoundation.h>
#include <Security/Security.h>
#include <pwd.h>
#include <limits.h>
#include <sandbox.h>
#include <stdio.h>
#include <stdlib.h>
#include <string.h>
#include <unistd.h>
#include <xpc/xpc.h>
#include "../Security/SecTrustService.h"

/* Private interfaces, as macOS has them */
SecTrustRef SecTrustDeserialize(CFDataRef data, CFErrorRef *error);
int sandbox_init_with_parameters(const char *profile, uint64_t flags, const char *const parameters[], char **error);

static CFDataRef
copy_data(xpc_object_t value)
{
    return value && xpc_get_type(value) == XPC_TYPE_DATA && xpc_data_get_length(value) <= FINCH_TRUST_SERVICE_MAX_MESSAGE
               ? CFDataCreate(NULL, xpc_data_get_bytes_ptr(value), (CFIndex)xpc_data_get_length(value)) : NULL;
}

static SecTrustRef
copy_trust(xpc_object_t request)
{
    CFDataRef data = copy_data(xpc_dictionary_get_value(request, "trust"));
    SecTrustRef trust = data ? SecTrustDeserialize(data, NULL) : NULL;
    if (data)
        CFRelease(data);
    if (!trust)
        return NULL;
    SecTrustSetNetworkFetchAllowed(trust, false);
    SecTrustSetOptions(trust, (SecTrustOptionFlags)xpc_dictionary_get_uint64(request, "options"));
    xpc_object_t list = xpc_dictionary_get_value(request, "ocsp");
    if (list && xpc_get_type(list) == XPC_TYPE_ARRAY && xpc_array_get_count(list) <= FINCH_TRUST_SERVICE_MAX_RESPONSES) {
        CFMutableArrayRef responses = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
        for (size_t i = 0; i < xpc_array_get_count(list); i++) {
            CFDataRef response = copy_data(xpc_array_get_value(list, i));
            if (response) {
                CFArrayAppendValue(responses, response);
                CFRelease(response);
            }
        }
        SecTrustSetOCSPResponse(trust, responses);
        CFRelease(responses);
    }
    return trust;
}

static void
evaluate(SecTrustRef trust, xpc_object_t reply)
{
    CFErrorRef error = NULL;
    OSStatus status = SecTrustEvaluateWithError(trust, &error) ? errSecSuccess
                      : error                                  ? (OSStatus)CFErrorGetCode(error)
                                                               : errSecNotTrusted;
    if (error)
        CFRelease(error);
    SecTrustResultType result = kSecTrustResultInvalid;
    SecTrustGetTrustResult(trust, &result);
    CFArrayRef chain = SecTrustCopyCertificateChain(trust);
    xpc_object_t list = xpc_array_create(NULL, 0);
    for (CFIndex i = 0; chain && i < CFArrayGetCount(chain); i++) {
        CFDataRef der = SecCertificateCopyData((SecCertificateRef)CFArrayGetValueAtIndex(chain, i));
        if (der) {
            xpc_array_set_data(list, XPC_ARRAY_APPEND, CFDataGetBytePtr(der), (size_t)CFDataGetLength(der));
            CFRelease(der);
        }
    }
    if (chain)
        CFRelease(chain);
    xpc_dictionary_set_int64(reply, "status", status);
    xpc_dictionary_set_int64(reply, "result", result);
    xpc_dictionary_set_value(reply, "chain", list);
    xpc_release(list);
}

static void
answer(xpc_connection_t peer, xpc_object_t request)
{
    xpc_object_t reply = xpc_dictionary_create_reply(request);
    if (!reply)
        return;
    const char *operation = xpc_dictionary_get_string(request, "operation");
    SecTrustRef trust = operation && !strcmp(operation, "evaluate") ? copy_trust(request) : NULL;
    if (trust) {
        evaluate(trust, reply);
        CFRelease(trust);
    }
    xpc_connection_send_message(peer, reply);
    xpc_release(reply);
}

int
main(int argc, char **argv)
{
    bool agent = argc > 1 && !strcmp(argv[1], "--agent");
    struct passwd *user = getpwuid(getuid());
    const char *home = user && user->pw_dir && user->pw_dir[0] == '/' ? user->pw_dir : "/var/empty";
    /* (a sandbox goes by real paths, and with a data volume both are links into it) */
    char real_home[PATH_MAX], real_library[PATH_MAX];
    if (realpath(home, real_home))
        home = real_home;
    const char *library = realpath("/Library", real_library) ? real_library : "/Library";
    char *error = NULL;
    if (sandbox_init_with_parameters("com.apple.trustd", SANDBOX_NAMED,
                                     (const char *const[]){"HOME", home, "LIBRARY", library, NULL}, &error)) {
        fprintf(stderr, "trustd: no sandbox: %s\n", error ? error : "?");
        return 1;
    }
    xpc_connection_t listener = xpc_connection_create_mach_service(
        agent ? FINCH_TRUST_SERVICE_AGENT : FINCH_TRUST_SERVICE_SYSTEM, NULL, XPC_CONNECTION_MACH_SERVICE_LISTENER);
    xpc_connection_set_event_handler(listener, ^(xpc_object_t event) {
        if (xpc_get_type(event) != XPC_TYPE_CONNECTION)
            return;
        xpc_connection_t peer = (xpc_connection_t)event;
        xpc_connection_set_event_handler(peer, ^(xpc_object_t message) {
            if (xpc_get_type(message) == XPC_TYPE_DICTIONARY)
                answer(peer, message);
        });
        xpc_connection_resume(peer);
    });
    xpc_connection_resume(listener);
    dispatch_main();
}
