/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Code signing internals shared by SecCode.c and SecRequirement.c. */
#ifndef FINCH_SEC_CODE_INTERNAL_H
#define FINCH_SEC_CODE_INTERNAL_H

#include "SecInternal.h"

/* What a requirement is evaluated against. */
typedef struct {
	CFStringRef identifier;
	CFArrayRef cdhashes;        /* CFData, one per code directory */
	CFDictionaryRef infoPlist;
	CFDictionaryRef entitlements;
	CFArrayRef certificates;    /* leaf first; NULL for ad-hoc code */
	uint32_t platform;
} SecCodeContext;

SEC_HIDDEN SecRequirementRef _SecRequirementCreate(CFDataRef blob);
SEC_HIDDEN CFDataRef _SecRequirementGetData(SecRequirementRef r);
SEC_HIDDEN bool _SecRequirementEvaluate(SecRequirementRef req, const SecCodeContext *ctx);
SEC_HIDDEN CFStringRef _SecRequirementsCopyText(const uint8_t *p, size_t n);
SEC_HIDDEN SecRequirementRef _SecRequirementsCopyType(const uint8_t *p, size_t n, uint32_t type);

SEC_HIDDEN CFDataRef _SecCodeCopySHA1(CFDataRef data);
SEC_HIDDEN CFTypeRef _SecCodeCopyCertificateField(SecCertificateRef cert, uint32_t op, const uint8_t *key, size_t keyLength);

/* What SecCodeSigner.c needs: a hash type's digest (cut to the size), a file's bytes, and a
 * static code's bundle (NULL if it's a lone file) and executable, not retained. */
struct evp_md_st;
SEC_HIDDEN const struct evp_md_st *_SecCodeHashFor(uint8_t type, size_t *size);
SEC_HIDDEN CFDataRef _SecCodeCopyFile(const char *path);
SEC_HIDDEN void _SecStaticCodeGetURLs(SecStaticCodeRef code, CFURLRef *bundle, CFURLRef *executable);
/* Reads the file again after it has been signed. */
SEC_HIDDEN OSStatus _SecStaticCodeReload(SecStaticCodeRef code);

/* The executable and entitlements of a running process (SecTask). */
SEC_HIDDEN CFStringRef _SecCodeCopyIdentifierForPID(pid_t pid);
SEC_HIDDEN CFDictionaryRef _SecCodeCopyEntitlementsForPID(pid_t pid);

#endif
