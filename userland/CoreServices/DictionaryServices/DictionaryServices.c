/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* Dictionary Services on a system without dictionaries: no term is found and none has a definition, which is what
   macOS answers when no dictionary is active. */
#include <DictionaryServices/DictionaryServices.h>

CFRange
DCSGetTermRangeInString(DCSDictionaryRef dictionary, CFStringRef textString, CFIndex offset)
{
    return CFRangeMake(kCFNotFound, 0);
}

CFStringRef
DCSCopyTextDefinition(DCSDictionaryRef dictionary, CFStringRef textString, CFRange range)
{
    return NULL;
}
