/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Security's side of trustd (SecTrustService.h). */
#include "SecInternal.h"
#include "SecTrustService.h"

#include <unistd.h>
#include <xpc/xpc.h>

/* Apple's SPI (SecTrustPriv.h) */
CFDataRef SecTrustSerialize(SecTrustRef trust, CFErrorRef *error);

static xpc_object_t copyReply(const char *service, xpc_object_t request)
{
	xpc_connection_t connection = xpc_connection_create_mach_service(service, NULL, 0);
	if (!connection)
		return NULL;
	xpc_connection_set_event_handler(connection, ^(xpc_object_t event) {
		(void)event; /* the reply is read below */
	});
	xpc_connection_resume(connection);
	xpc_object_t reply = xpc_connection_send_message_with_reply_sync(connection, request);
	xpc_connection_cancel(connection);
	xpc_release(connection);
	if (reply && xpc_get_type(reply) != XPC_TYPE_DICTIONARY) {
		xpc_release(reply);
		reply = NULL;
	}
	return reply;
}
static CFArrayRef copyChain(xpc_object_t reply)
{
	xpc_object_t list = xpc_dictionary_get_value(reply, "chain");
	if (!list || xpc_get_type(list) != XPC_TYPE_ARRAY || xpc_array_get_count(list) > FINCH_TRUST_SERVICE_MAX_CHAIN)
		return NULL;
	CFMutableArrayRef chain = CFArrayCreateMutable(NULL, 0, &kCFTypeArrayCallBacks);
	for (size_t i = 0; i < xpc_array_get_count(list); i++) {
		size_t length = 0;
		const void *bytes = xpc_array_get_data(list, i, &length);
		CFDataRef der = bytes ? CFDataCreate(NULL, bytes, (CFIndex)length) : NULL;
		SecCertificateRef certificate = der ? SecCertificateCreateWithData(NULL, der) : NULL;
		if (der)
			CFRelease(der);
		if (!certificate) {
			CFRelease(chain);
			return NULL;
		}
		CFArrayAppendValue(chain, certificate);
		CFRelease(certificate);
	}
	return chain;
}
bool _FinchTrustServiceEvaluate(SecTrustRef trust, SecTrustOptionFlags options, CFArrayRef responses,
    OSStatus *status, CFIndex *result, CFArrayRef *chain)
{
	CFDataRef bytes = SecTrustSerialize(trust, NULL);
	if (!bytes)
		return false;
	xpc_object_t request = xpc_dictionary_create(NULL, NULL, 0);
	xpc_dictionary_set_string(request, "operation", "evaluate");
	xpc_dictionary_set_data(request, "trust", CFDataGetBytePtr(bytes), (size_t)CFDataGetLength(bytes));
	xpc_dictionary_set_uint64(request, "options", options);
	CFRelease(bytes);
	if (responses && CFArrayGetCount(responses)) {
		xpc_object_t list = xpc_array_create(NULL, 0);
		for (CFIndex i = 0; i < CFArrayGetCount(responses); i++) {
			CFDataRef response = CFArrayGetValueAtIndex(responses, i);
			xpc_array_set_data(list, XPC_ARRAY_APPEND, CFDataGetBytePtr(response), (size_t)CFDataGetLength(response));
		}
		xpc_dictionary_set_value(request, "ocsp", list);
		xpc_release(list);
	}
	xpc_object_t reply = copyReply(geteuid() ? FINCH_TRUST_SERVICE_AGENT : FINCH_TRUST_SERVICE_SYSTEM, request);
	xpc_release(request);
	if (!reply)
		return false;
	bool answered = false;
	xpc_object_t s = xpc_dictionary_get_value(reply, "status"), r = xpc_dictionary_get_value(reply, "result");
	if (s && r && xpc_get_type(s) == XPC_TYPE_INT64 && xpc_get_type(r) == XPC_TYPE_INT64) {
		int64_t code = xpc_int64_get_value(s), kind = xpc_int64_get_value(r);
		bool trusted = kind == kSecTrustResultProceed || kind == kSecTrustResultUnspecified;
		/* (success and a trusted result go together, or the reply isn't one) */
		if (code >= INT32_MIN && code <= INT32_MAX && kind > kSecTrustResultInvalid &&
		    kind <= kSecTrustResultOtherError && trusted == (code == errSecSuccess)) {
			*chain = copyChain(reply);
			answered = *chain != NULL;
			*status = (OSStatus)code;
			*result = (CFIndex)kind;
		}
	}
	xpc_release(reply);
	return answered;
}
