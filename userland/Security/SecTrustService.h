/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * trustd: trusts evaluated for processes whose sandbox refuses the system's root certificates,
 * as macOS's trustd does for every process. The names are macOS's, which sandbox profiles allow;
 * the messages are Finch's own, since Security.framework is the only client:
 *
 *   { operation: "evaluate", trust: SecTrustSerialize's data, options: SecTrustSetOptions's,
 *     ocsp: [stapled responses] }
 *     -> { status: the evaluation's OSStatus, result: SecTrustResultType, chain: [DER] }
 *
 * A request that can't be read gets no result. trustd runs this framework's own evaluation, with its
 * user's trust settings, and never fetches anything for a client.
 */
#ifndef FINCH_SEC_TRUST_SERVICE_H
#define FINCH_SEC_TRUST_SERVICE_H

#define FINCH_TRUST_SERVICE_AGENT "com.apple.trustd.agent"   /* a user's */
#define FINCH_TRUST_SERVICE_SYSTEM "com.apple.trustd"        /* the system's, for root's processes */
#define FINCH_TRUST_SERVICE_MAX_MESSAGE (4 * 1024 * 1024)
#define FINCH_TRUST_SERVICE_MAX_RESPONSES 16
#define FINCH_TRUST_SERVICE_MAX_CHAIN 128

#endif
