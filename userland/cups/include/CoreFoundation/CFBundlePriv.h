/* SPDX-License-Identifier: MIT OR Apache-2.0
 * The private CFBundle calls cups/language.c uses. */
#include <CoreFoundation/CoreFoundation.h>
Boolean CFBundleGetLocalizationInfoForLocalization(CFStringRef localizationName, SInt32 *languageCode, SInt32 *regionCode,
    SInt32 *scriptCode, CFStringEncoding *stringEncoding);
CFStringRef CFBundleCopyLocalizationForLocalizationInfo(SInt32 languageCode, SInt32 regionCode, SInt32 scriptCode,
    CFStringEncoding stringEncoding);
CFDictionaryRef CFBundleCopyLocalizedStringTableForLocalization(CFBundleRef bundle, CFStringRef tableName,
    CFStringRef localizationName);
