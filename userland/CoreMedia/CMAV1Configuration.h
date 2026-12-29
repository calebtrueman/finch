/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#ifndef FINCH_CM_AV1_CONFIGURATION_H
#define FINCH_CM_AV1_CONFIGURATION_H
#include <CoreMedia/CoreMedia.h>

/* Adds what an 'av1C' record (or the first of an array of them) says to a sample description's extensions, where a box of its own ('colr') hasn't. */
void _CMAddAV1ConfigurationExtensions(CFTypeRef record, CFMutableDictionaryRef extensions);

#endif
