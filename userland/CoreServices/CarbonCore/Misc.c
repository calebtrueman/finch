/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The rest of CarbonCore that apps still call: fixed-point math, 80-bit
 * extended conversions (big-endian, the 68K layout macOS keeps), user names,
 * Time Machine exclusion (the com.apple.metadata:com_apple_backup_excludeItem
 * attribute), Unicode comparison, the Text Encoding Converter's text <->
 * Unicode calls over CFString, and an empty Component Manager (Finch
 * registers no components).
 */
#include <dlfcn.h>
#include "CarbonCore_Finch.h"
#include <errno.h>
#include <math.h>
#include <pthread.h>
#include <pwd.h>
#include <sys/xattr.h>
#include <unistd.h>

#pragma mark - Fixed point and extended

const double_t pi = M_PI;

Fixed
FixMul(Fixed a, Fixed b)
{
    int64_t r = ((int64_t)a * b) >> 16;
    return r > INT32_MAX ? INT32_MAX : r < INT32_MIN ? INT32_MIN : (Fixed)r;
}

Fixed
FixRatio(short numer, short denom)
{
    if (!denom)
        return numer >= 0 ? 0x7fffffff : (Fixed)0x80000000;
    return (Fixed)(((int64_t)numer << 16) / denom);
}

Fixed
FixDiv(Fixed x, Fixed y)
{
    if (!y)
        return x >= 0 ? 0x7fffffff : (Fixed)0x80000000;
    int64_t r = ((int64_t)x << 16) / y;
    return r > INT32_MAX ? INT32_MAX : r < INT32_MIN ? INT32_MIN : (Fixed)r;
}

short FixRound(Fixed x) { return (short)((x + 0x8000) >> 16); }
Fract Fix2Frac(Fixed x) { int64_t r = (int64_t)x << 14; return r > INT32_MAX ? INT32_MAX : r < INT32_MIN ? INT32_MIN : (Fract)r; }
SInt32 Fix2Long(Fixed x) { return (x + (x < 0 ? -0x8000 : 0x8000)) / 0x10000; }
Fixed Long2Fix(SInt32 x) { return x > 0x7fff ? 0x7fffffff : x < -0x8000 ? (Fixed)0x80000000 : (Fixed)(x << 16); }
Fixed Frac2Fix(Fract x) { return (x + 0x2000) >> 14; }
Fract FracMul(Fract x, Fract y) { return (Fract)(((int64_t)x * y) >> 30); }
Fract FracDiv(Fract x, Fract y) { return y ? (Fract)(((int64_t)x << 30) / y) : (x >= 0 ? 0x7fffffff : (Fract)0x80000000); }
double Fix2X(Fixed x) { return x / 65536.0; }
Fixed X2Fix(double x) { double r = x * 65536.0; return r >= 2147483647.0 ? 0x7fffffff : r <= -2147483648.0 ? (Fixed)0x80000000 : (Fixed)lround(r); }
double Frac2X(Fract x) { return x / 1073741824.0; }
Fract X2Frac(double x) { double r = x * 1073741824.0; return r >= 2147483647.0 ? 0x7fffffff : r <= -2147483648.0 ? (Fract)0x80000000 : (Fract)lround(r); }
Fract FracSqrt(Fract x) { return x <= 0 ? 0 : X2Frac(sqrt(Frac2X(x))); }
Fract FracSin(Fixed x) { return X2Frac(sin(Fix2X(x))); }
Fract FracCos(Fixed x) { return X2Frac(cos(Fix2X(x))); }
Fixed FixATan2(SInt32 x, SInt32 y) { return X2Fix(atan2((double)y, (double)x)); }

double
x80tod(const extended80 *x80)
{
    const unsigned char *b = (const unsigned char *)x80;
    int sign = b[0] >> 7;
    int exp = ((b[0] & 0x7f) << 8) | b[1];
    uint64_t mant = 0;
    for (int i = 0; i < 8; i++)
        mant = mant << 8 | b[2 + i];
    if (exp == 0 && mant == 0)
        return sign ? -0.0 : 0.0;
    if (exp == 0x7fff)
        return (mant << 1) ? NAN : (sign ? -INFINITY : INFINITY);
    double v = ldexp((double)mant, exp - 16383 - 63);
    return sign ? -v : v;
}

void
dtox80(const double *x, extended80 *x80)
{
    unsigned char *b = (unsigned char *)x80;
    memset(b, 0, 10);
    double v = *x;
    int sign = signbit(v) ? 1 : 0;
    uint16_t exp = 0;
    uint64_t mant = 0;
    if (isnan(v)) {
        exp = 0x7fff;
        mant = 0xc000000000000000ULL;
    } else if (isinf(v)) {
        exp = 0x7fff;
        mant = 0x8000000000000000ULL;
    } else if (v != 0) {
        int e;
        double m = frexp(fabs(v), &e);  /* m in [0.5, 1) */
        exp = (uint16_t)(e - 1 + 16383);
        mant = (uint64_t)ldexp(m, 64);
    }
    exp |= sign << 15;
    b[0] = exp >> 8;
    b[1] = exp;
    for (int i = 0; i < 8; i++)
        b[2 + i] = (unsigned char)(mant >> (56 - 8 * i));
}

#pragma mark - Users and backups

CFStringRef
CSCopyUserName(Boolean useShortName)
{
    struct passwd *pw = getpwuid(geteuid());
    if (!pw)
        return CFSTR("");
    if (useShortName)
        return CFStringCreateWithCString(NULL, pw->pw_name, kCFStringEncodingUTF8);
    char full[256];
    strlcpy(full, pw->pw_gecos && *pw->pw_gecos ? pw->pw_gecos : pw->pw_name, sizeof full);
    char *comma = strchr(full, ',');
    if (comma)
        *comma = 0;
    return CFStringCreateWithCString(NULL, full, kCFStringEncodingUTF8);
}

CFStringRef
CSCopyMachineName(void)
{
    char host[256] = {0};
    gethostname(host, sizeof host - 1);
    char *dot = strstr(host, ".local");
    if (dot)
        *dot = 0;
    return CFStringCreateWithCString(NULL, host, kCFStringEncodingUTF8);
}

#define BACKUP_XATTR "com.apple.metadata:com_apple_backup_excludeItem"

OSStatus
CSBackupSetItemExcluded(CFURLRef item, Boolean exclude, Boolean excludeByPath)
{
    char path[PATH_MAX];
    if (!item || !CFURLGetFileSystemRepresentation(item, true, (UInt8 *)path, sizeof path))
        return paramErr;
    if (!exclude)
        return removexattr(path, BACKUP_XATTR, 0) == 0 || errno == ENOATTR ? noErr : errno;
    /* the binary property list "com.apple.backupd", as macOS writes it */
    static const unsigned char value[] = {
        'b', 'p', 'l', 'i', 's', 't', '0', '0', 0x5f, 0x10, 0x11, 'c', 'o', 'm', '.', 'a', 'p', 'p', 'l', 'e', '.',
        'b', 'a', 'c', 'k', 'u', 'p', 'd', 0x08, 0, 0, 0, 0, 0, 0, 1, 1, 0, 0, 0, 0, 0, 0, 0, 1, 0, 0, 0, 0, 0, 0, 0, 0,
        0, 0, 0, 0, 0, 0, 0, 0x1c};
    return setxattr(path, BACKUP_XATTR, value, sizeof value, 0, 0) ? errno : noErr;
}

Boolean
CSBackupIsItemExcluded(CFURLRef item, Boolean *excludeByPath)
{
    char path[PATH_MAX];
    if (excludeByPath)
        *excludeByPath = false;
    if (!item || !CFURLGetFileSystemRepresentation(item, true, (UInt8 *)path, sizeof path))
        return false;
    return getxattr(path, BACKUP_XATTR, NULL, 0, 0, 0) >= 0;
}

#pragma mark - Unicode comparison

OSStatus
UCCompareTextDefault(UCCollateOptions options, const UniChar *text1Ptr, UniCharCount text1Length,
                     const UniChar *text2Ptr, UniCharCount text2Length, Boolean *equivalent, SInt32 *order)
{
    if (!text1Ptr || !text2Ptr)
        return paramErr;
    CFStringRef a = CFStringCreateWithCharactersNoCopy(NULL, text1Ptr, text1Length, kCFAllocatorNull);
    CFStringRef b = CFStringCreateWithCharactersNoCopy(NULL, text2Ptr, text2Length, kCFAllocatorNull);
    CFStringCompareFlags flags = kCFCompareLocalized;
    if (options & kUCCollateCaseInsensitiveMask)
        flags |= kCFCompareCaseInsensitive;
    if (options & kUCCollateDiacritInsensitiveMask)
        flags |= kCFCompareDiacriticInsensitive;
    if (options & kUCCollateWidthInsensitiveMask)
        flags |= kCFCompareWidthInsensitive;
    if (options & kUCCollateDigitsAsNumberMask)
        flags |= kCFCompareNumerically;
    CFComparisonResult r = CFStringCompare(a, b, flags);
    if (equivalent)
        *equivalent = r == kCFCompareEqualTo;
    /* equal under the options, the strings may still differ in what was ignored (case: lowercase first) */
    if (r == kCFCompareEqualTo)
        r = CFStringCompare(a, b, kCFCompareLocalized);
    if (order)
        *order = r == kCFCompareLessThan ? -1 : r == kCFCompareGreaterThan ? 1 : 0;
    CFRelease(a);
    CFRelease(b);
    return noErr;
}

#pragma mark - Text encodings

TextEncoding
CreateTextEncoding(TextEncodingBase encodingBase, TextEncodingVariant encodingVariant, TextEncodingFormat encodingFormat)
{
    return (encodingBase & 0xffff) | ((encodingVariant & 0x3ff) << 16) | ((encodingFormat & 0x3f) << 26);
}

TextEncodingBase GetTextEncodingBase(TextEncoding encoding) { return encoding & 0xffff; }
TextEncodingVariant GetTextEncodingVariant(TextEncoding encoding) { return (encoding >> 16) & 0x3ff; }
TextEncodingFormat GetTextEncodingFormat(TextEncoding encoding) { return (encoding >> 26) & 0x3f; }
TextEncoding ResolveDefaultTextEncoding(TextEncoding encoding) { return encoding; }

OSStatus
GetTextEncodingFromScriptInfo(ScriptCode iTextScriptID, LangCode iTextLanguageID, RegionCode iTextRegionID,
                              TextEncoding *oEncoding)
{
    if (iTextScriptID < 0 || iTextScriptID > 32)
        return paramErr;
    /* the Mac script codes are the Mac encodings' bases */
    *oEncoding = (TextEncoding)iTextScriptID;
    return noErr;
}

OSStatus
GetScriptInfoFromTextEncoding(TextEncoding iEncoding, ScriptCode *oTextScriptID, LangCode *oTextLanguageID)
{
    TextEncodingBase b = GetTextEncodingBase(iEncoding);
    if (oTextScriptID)
        *oTextScriptID = b <= 32 ? (ScriptCode)b : smRoman;
    if (oTextLanguageID)
        *oTextLanguageID = kTextLanguageDontCare;
    return noErr;
}

OSStatus
UpgradeScriptInfoToTextEncoding(ScriptCode script, LangCode language, RegionCode region,
                                ConstStr255Param fontName, TextEncoding *encoding)
{
    (void)fontName;
    return GetTextEncodingFromScriptInfo(script, language, region, encoding);
}

OSStatus
RevertTextEncodingToScriptInfo(TextEncoding encoding, ScriptCode *script, LangCode *language,
                               Str255 fontName)
{
    OSStatus status = GetScriptInfoFromTextEncoding(encoding, script, language);
    if (fontName)
        fontName[0] = 0;
    return status;
}

struct converter {
    CFStringEncoding from, to;
    UnicodeToTextFallbackUPP fallback; /* a program's own, for what can't be converted */
    OptionBits fallback_order;
    LogicalAddress fallback_info;
};

static CFStringEncoding cf_encoding(TextEncoding te);

OSStatus
ChangeTextToUnicodeInfo(TextToUnicodeInfo info, ConstUnicodeMappingPtr mapping)
{
    if (!info || !mapping || !CFStringIsEncodingAvailable(cf_encoding(mapping->otherEncoding)))
        return paramErr;
    ((struct converter *)info)->from = cf_encoding(mapping->otherEncoding);
    return noErr;
}

OSStatus
ChangeUnicodeToTextInfo(UnicodeToTextInfo info, ConstUnicodeMappingPtr mapping)
{
    if (!info || !mapping || !CFStringIsEncodingAvailable(cf_encoding(mapping->otherEncoding)))
        return paramErr;
    ((struct converter *)info)->to = cf_encoding(mapping->otherEncoding);
    return noErr;
}

OSStatus
ResetTextToUnicodeInfo(TextToUnicodeInfo info)
{
    return info ? noErr : paramErr;
}

OSStatus
ResetUnicodeToTextInfo(UnicodeToTextInfo info)
{
    return info ? noErr : paramErr;
}

OSStatus
TruncateForTextToUnicode(ConstTextToUnicodeInfo info, ByteCount sourceLength, ConstLogicalAddress source,
                         ByteCount maximumLength, ByteCount *truncatedLength)
{
    if (!info || (!source && sourceLength) || !truncatedLength)
        return paramErr;
    struct converter *converter = (struct converter *)info;
    ByteCount length = sourceLength < maximumLength ? sourceLength : maximumLength;
    while (length) {
        CFStringRef text = CFStringCreateWithBytes(NULL, source, length, converter->from, false);
        if (text) {
            CFRelease(text);
            break;
        }
        length--;
    }
    *truncatedLength = length;
    return noErr;
}

OSStatus
TruncateForUnicodeToText(ConstUnicodeToTextInfo info, ByteCount sourceLength, const UniChar source[],
                         OptionBits controlFlags, ByteCount maximumLength, ByteCount *truncatedLength)
{
    if (!info || (!source && sourceLength) || !truncatedLength)
        return paramErr;
    struct converter *converter = (struct converter *)info;
    CFIndex units = sourceLength / sizeof(UniChar);
    CFStringRef text = CFStringCreateWithCharacters(NULL, source, units);
    if (!text)
        return memFullErr;
    ByteCount inputLength = 0;
    UInt8 lossByte = (controlFlags & kUnicodeUseFallbacksMask) ? '?' : 0;
    for (CFIndex count = units; count >= 0; count--) {
        CFIndex converted = 0, outputBytes = 0;
        CFStringGetBytes(text, CFRangeMake(0, count), converter->to, lossByte, false, NULL, 0, &outputBytes);
        UInt8 *buffer = malloc(outputBytes ? (size_t)outputBytes : 1);
        if (!buffer) {
            CFRelease(text);
            return memFullErr;
        }
        CFIndex bytes = CFStringGetBytes(text, CFRangeMake(0, count), converter->to, lossByte, false,
                                         buffer, outputBytes, &converted);
        free(buffer);
        if (converted == count && bytes >= 0 && (ByteCount)bytes <= maximumLength) {
            inputLength = (ByteCount)count * sizeof(UniChar);
            break;
        }
    }
    *truncatedLength = inputLength;
    CFRelease(text);
    return noErr;
}

static CFStringEncoding
cf_encoding(TextEncoding te)
{
    TextEncodingBase base = GetTextEncodingBase(te);
    if (base == kTextEncodingUnicodeDefault || base == kTextEncodingUnicodeV2_0 || base == kTextEncodingUnicodeV3_0 ||
        (base >= kTextEncodingUnicodeV1_1 && base <= kTextEncodingUnicodeV10_0)) {
        TextEncodingFormat f = GetTextEncodingFormat(te);
        return f == kUnicodeUTF8Format ? kCFStringEncodingUTF8 : f == kUnicode32BitFormat ? kCFStringEncodingUTF32LE
                                                                                          : kCFStringEncodingUTF16LE;
    }
    return (CFStringEncoding)base;  /* CFStringEncoding uses the Text Encoding Converter's base values */
}

OSStatus
GetTextEncodingName(TextEncoding encoding, TextEncodingNameSelector selector, RegionCode preferredRegion,
                    TextEncoding preferredEncoding, ByteCount outputCapacity, ByteCount *nameLength,
                    RegionCode *actualRegion, TextEncoding *actualEncoding, TextPtr output)
{
    (void)preferredRegion;
    (void)preferredEncoding;
    if (selector > kTextEncodingFormatName || (outputCapacity && !output))
        return paramErr;
    if (nameLength)
        *nameLength = 0;
    if (actualRegion)
        *actualRegion = -1;
    if (actualEncoding)
        *actualEncoding = 0;
    if (selector == kTextEncodingVariantName || selector == kTextEncodingFormatName)
        return noErr;
    CFStringRef name = CFStringGetNameOfEncoding(cf_encoding(encoding));
    if (!name)
        return noErr;
    CFIndex required = CFStringGetLength(name) * (CFIndex)sizeof(UniChar);
    CFIndex converted = 0;
    CFIndex written = CFStringGetBytes(name, CFRangeMake(0, CFStringGetLength(name)), kCFStringEncodingUTF16LE,
                                       0, false, output, outputCapacity, &converted);
    if (nameLength)
        *nameLength = (ByteCount)written;
    if (actualRegion)
        *actualRegion = verUS;
    if (actualEncoding)
        *actualEncoding = kTextEncodingUnicodeV3_0;
    if (converted != CFStringGetLength(name) || outputCapacity < (ByteCount)required)
        return kTECOutputBufferFullStatus;
    return noErr;
}

OSStatus
CreateTextToUnicodeInfoByEncoding(TextEncoding iEncoding, TextToUnicodeInfo *oTextToUnicodeInfo)
{
    if (!oTextToUnicodeInfo || !CFStringIsEncodingAvailable(cf_encoding(iEncoding)))
        return paramErr;
    struct converter *c = calloc(1, sizeof *c);
    c->from = cf_encoding(iEncoding);
    c->to = kCFStringEncodingUTF16LE;
    *oTextToUnicodeInfo = (TextToUnicodeInfo)c;
    return noErr;
}

OSStatus
CreateTextToUnicodeInfo(ConstUnicodeMappingPtr iUnicodeMapping, TextToUnicodeInfo *oTextToUnicodeInfo)
{
    if (!iUnicodeMapping)
        return paramErr;
    return CreateTextToUnicodeInfoByEncoding(iUnicodeMapping->otherEncoding, oTextToUnicodeInfo);
}

OSStatus
CreateUnicodeToTextInfoByEncoding(TextEncoding iEncoding, UnicodeToTextInfo *oUnicodeToTextInfo)
{
    if (!oUnicodeToTextInfo || !CFStringIsEncodingAvailable(cf_encoding(iEncoding)))
        return paramErr;
    struct converter *c = calloc(1, sizeof *c);
    c->from = kCFStringEncodingUTF16LE;
    c->to = cf_encoding(iEncoding);
    *oUnicodeToTextInfo = (UnicodeToTextInfo)c;
    return noErr;
}

OSStatus
CreateUnicodeToTextInfo(ConstUnicodeMappingPtr iUnicodeMapping, UnicodeToTextInfo *oUnicodeToTextInfo)
{
    if (!iUnicodeMapping)
        return paramErr;
    return CreateUnicodeToTextInfoByEncoding(iUnicodeMapping->otherEncoding, oUnicodeToTextInfo);
}

OSStatus
DisposeTextToUnicodeInfo(TextToUnicodeInfo *ioTextToUnicodeInfo)
{
    if (!ioTextToUnicodeInfo || !*ioTextToUnicodeInfo)
        return paramErr;
    free(*ioTextToUnicodeInfo);
    *ioTextToUnicodeInfo = NULL;
    return noErr;
}

OSStatus
DisposeUnicodeToTextInfo(UnicodeToTextInfo *ioUnicodeToTextInfo)
{
    if (!ioUnicodeToTextInfo || !*ioUnicodeToTextInfo)
        return paramErr;
    free(*ioUnicodeToTextInfo);
    *ioUnicodeToTextInfo = NULL;
    return noErr;
}

OSStatus
ConvertFromTextToUnicode(TextToUnicodeInfo iTextToUnicodeInfo, ByteCount iSourceLen, ConstLogicalAddress iSourceStr,
                         OptionBits iControlFlags, ItemCount iOffsetCount, const ByteOffset *iOffsetArray,
                         ItemCount *oOffsetCount, ByteOffset *oOffsetArray, ByteCount iOutputBufLen,
                         ByteCount *oSourceRead, ByteCount *oUnicodeLen, UniChar *oUnicodeStr)
{
    struct converter *c = (struct converter *)iTextToUnicodeInfo;
    if (!c || !iSourceStr || !oUnicodeStr)
        return paramErr;
    if (oOffsetCount)
        *oOffsetCount = 0;
    CFStringRef s = CFStringCreateWithBytes(NULL, iSourceStr, iSourceLen, c->from, false);
    if (!s) {
        if (oSourceRead)
            *oSourceRead = 0;
        if (oUnicodeLen)
            *oUnicodeLen = 0;
        return kTECUnmappableElementErr;
    }
    CFIndex len = CFStringGetLength(s);
    CFIndex fit = (CFIndex)(iOutputBufLen / sizeof(UniChar));
    CFIndex n = len < fit ? len : fit;
    CFStringGetCharacters(s, CFRangeMake(0, n), oUnicodeStr);
    CFRelease(s);
    if (oSourceRead)
        *oSourceRead = n == len ? iSourceLen : 0;
    if (oUnicodeLen)
        *oUnicodeLen = n * sizeof(UniChar);
    return n == len ? noErr : kTECOutputBufferFullStatus;
}

/* What stands for characters that an encoding doesn't have: the same without accents and the like, if it has that. */
static ByteCount
fallback_text(const UniChar *source, CFIndex length, CFStringEncoding encoding, UInt8 *text, ByteCount size)
{
    CFMutableStringRef s = CFStringCreateMutable(NULL, 0);
    CFStringAppendCharacters(s, source, length);
    CFStringTransform(s, NULL, kCFStringTransformStripCombiningMarks, false);
    CFStringNormalize(s, kCFStringNormalizationFormKD);
    CFIndex used = 0, count = CFStringGetLength(s);
    if (!count || CFStringGetBytes(s, CFRangeMake(0, count), encoding, 0, false, text, (CFIndex)size, &used) != count)
        used = 0;
    CFRelease(s);
    return (ByteCount)used;
}

OSStatus
ConvertFromUnicodeToText(UnicodeToTextInfo iUnicodeToTextInfo, ByteCount iUnicodeLen, const UniChar *iUnicodeStr,
                         OptionBits iControlFlags, ItemCount iOffsetCount, const ByteOffset *iOffsetArray,
                         ItemCount *oOffsetCount, ByteOffset *oOffsetArray, ByteCount iOutputBufLen,
                         ByteCount *oInputRead, ByteCount *oOutputLen, LogicalAddress oOutputStr)
{
    struct converter *c = (struct converter *)iUnicodeToTextInfo;
    if (!c || !iUnicodeStr || !oOutputStr)
        return paramErr;
    if (oOffsetCount)
        *oOffsetCount = 0;
    CFIndex length = (CFIndex)(iUnicodeLen / sizeof(UniChar)), done = 0;
    ByteCount written = 0;
    bool fell_back = false;
    OSStatus status = noErr;
    CFStringRef s = CFStringCreateWithCharacters(NULL, iUnicodeStr, length);
    while (done < length) {
        CFIndex used = 0;
        done += CFStringGetBytes(s, CFRangeMake(done, length - done), c->to, 0, false, (UInt8 *)oOutputStr + written,
                                 (CFIndex)(iOutputBufLen - written), &used);
        written += (ByteCount)used;
        if (done == length)
            break;
        CFRange next = CFStringGetRangeOfComposedCharactersAtIndex(s, done);
        CFIndex needed = 0;
        next.length -= done - next.location; /* (the first part of it may have been converted) */
        if (CFStringIsSurrogateHighCharacter(iUnicodeStr[done]) && next.length > 2)
            next.length = 2;
        else if (!CFStringIsSurrogateHighCharacter(iUnicodeStr[done]))
            next.length = 1;
        if (CFStringGetBytes(s, CFRangeMake(done, next.length), c->to, 0, false, NULL, 0, &needed) == next.length) {
            status = kTECOutputBufferFullStatus;
            break;
        }
        if (!(iControlFlags & kUnicodeUseFallbacksMask)) {
            status = kTECUnmappableElementErr;
            break;
        }
        UInt8 text[64];
        ByteCount taken = 0, made = 0;
        bool converted = false;
        OptionBits order = c->fallback ? c->fallback_order & kUnicodeFallbackSequencingMask : kUnicodeFallbackDefaultOnly;
        for (int turn = 0; turn < 2 && !converted; turn++) {
            bool own = order == kUnicodeFallbackCustomOnly || (order == kUnicodeFallbackCustomFirst) == !turn;
            if (turn && (order == kUnicodeFallbackCustomOnly || order == kUnicodeFallbackDefaultOnly))
                break;
            if (own && order != kUnicodeFallbackDefaultOnly) {
                UniChar source[32];
                CFIndex count = next.length < 32 ? next.length : 32;
                memcpy(source, iUnicodeStr + done, (size_t)count * sizeof *source);
                UnicodeMapping mapping = {CreateTextEncoding(kTextEncodingUnicodeDefault, 0, kUnicode16BitFormat), c->to, kUnicodeUseLatestMapping};
                ByteCount room = iOutputBufLen - written < sizeof text ? iOutputBufLen - written : sizeof text;
                converted = c->fallback(source, (ByteCount)count * sizeof *source, &taken, text, room, &made, c->fallback_info, &mapping) == noErr && taken;
            } else {
                made = fallback_text(iUnicodeStr + done, next.length, c->to, text, sizeof text);
                taken = (ByteCount)next.length * sizeof(UniChar);
                converted = made > 0;
            }
        }
        if (!converted) { /* after all else */
            *text = '?';
            made = 1;
            taken = (ByteCount)next.length * sizeof(UniChar);
        }
        if (written + made > iOutputBufLen) {
            status = kTECOutputBufferFullStatus;
            break;
        }
        memcpy((UInt8 *)oOutputStr + written, text, made);
        written += made;
        done += (CFIndex)(taken / sizeof(UniChar));
        fell_back = true;
    }
    CFRelease(s);
    if (oInputRead)
        *oInputRead = (ByteCount)done * sizeof(UniChar);
    if (oOutputLen)
        *oOutputLen = written;
    return status ? status : fell_back ? kTECUsedFallbacksStatus : noErr;
}

OSStatus
SetFallbackUnicodeToText(UnicodeToTextInfo iUnicodeToTextInfo, UnicodeToTextFallbackUPP iFallback, OptionBits iControlFlags, LogicalAddress iInfoPtr)
{
    struct converter *c = (struct converter *)iUnicodeToTextInfo;
    if (!c)
        return paramErr;
    c->fallback = iFallback;
    c->fallback_order = iControlFlags;
    c->fallback_info = iInfoPtr;
    return noErr;
}

OSStatus
ConvertFromPStringToUnicode(TextToUnicodeInfo info, ConstStr255Param pascalString,
                            ByteCount outputCapacity, ByteCount *unicodeLength, UniChar unicodeString[])
{
    if (!info || !pascalString || (!unicodeString && outputCapacity))
        return paramErr;
    ByteCount sourceRead = 0;
    return ConvertFromTextToUnicode(info, pascalString[0], pascalString + 1, 0, 0, NULL, NULL, NULL,
                                    outputCapacity, &sourceRead, unicodeLength, unicodeString);
}

OSStatus
ConvertFromUnicodeToPString(UnicodeToTextInfo info, ByteCount unicodeLength, const UniChar unicodeString[],
                            Str255 pascalString)
{
    if (!info || (!unicodeString && unicodeLength) || !pascalString)
        return paramErr;
    UInt8 bytes[255];
    ByteCount inputRead = 0, outputLength = 0;
    OSStatus status = ConvertFromUnicodeToText(info, unicodeLength, unicodeString, 0, 0, NULL, NULL, NULL,
                                               sizeof bytes, &inputRead, &outputLength, bytes);
    ByteCount copied = outputLength < sizeof bytes ? outputLength : sizeof bytes;
    pascalString[0] = (UInt8)copied;
    if (copied)
        memcpy(pascalString + 1, bytes, copied);
    return status;
}

/* The Text Encoding Converter uses the same encodings as CFString. Stateful
   converter plug-ins are not installed in Finch, but the system encodings can
   be converted directly through Unicode. */
struct tec_object {
    struct tec_object *next;
    TextEncoding input;
    TextEncoding outputs[16];
    ItemCount outputCount;
    OptionBits options;
    bool sniffer;
};

static struct tec_object *tec_objects;
static pthread_mutex_t tec_lock = PTHREAD_MUTEX_INITIALIZER;

static struct tec_object *
tec_find(void *ref, bool sniffer)
{
    for (struct tec_object *o = tec_objects; o; o = o->next)
        if (o == ref && o->sniffer == sniffer)
            return o;
    return NULL;
}

static void
tec_add(struct tec_object *o)
{
    o->next = tec_objects;
    tec_objects = o;
}

static void
tec_remove(struct tec_object *o)
{
    struct tec_object **p = &tec_objects;
    while (*p && *p != o)
        p = &(*p)->next;
    if (*p)
        *p = o->next;
    free(o);
}

static bool
tec_encoding_supported(TextEncoding encoding)
{
    return CFStringIsEncodingAvailable(cf_encoding(encoding));
}

static TextEncoding
tec_encoding_from_cf(CFStringEncoding encoding)
{
    if (encoding == kCFStringEncodingUTF8)
        return CreateTextEncoding(kTextEncodingUnicodeDefault, kTextEncodingDefaultVariant, kUnicodeUTF8Format);
    if (encoding == kCFStringEncodingUTF32LE)
        return CreateTextEncoding(kTextEncodingUnicodeDefault, kTextEncodingDefaultVariant, kUnicode32BitFormat);
    if (encoding <= 0xffff)
        return (TextEncoding)encoding;
    return kTextEncodingUnknown;
}

static ItemCount
tec_encoding_list(TextEncoding *out, ItemCount capacity)
{
    const CFStringEncoding *list = CFStringGetListOfAvailableEncodings();
    ItemCount n = 0;
    for (; *list != kCFStringEncodingInvalidId; list++) {
        TextEncoding te = tec_encoding_from_cf(*list);
        if (te == kTextEncodingUnknown || !tec_encoding_supported(te))
            continue;
        bool duplicate = false;
        for (ItemCount i = 0; out && i < n && i < capacity; i++)
            if (out[i] == te) {
                duplicate = true;
                break;
            }
        if (duplicate)
            continue;
        if (out && n < capacity)
            out[n] = te;
        n++;
    }
    return n;
}

static OSStatus
tec_fill_encodings(TextEncoding *out, ItemCount capacity, ItemCount *actual)
{
    if (actual)
        *actual = 0;
    if (capacity && !out)
        return paramErr;
    ItemCount n = tec_encoding_list(out, capacity);
    if (actual)
        *actual = n < capacity ? n : capacity;
    return n > capacity ? kTECArrayFullErr : noErr;
}

static CFStringRef
tec_encoding_name(TextEncoding encoding)
{
    if (!tec_encoding_supported(encoding))
        return NULL;
    return CFStringConvertEncodingToIANACharSetName(cf_encoding(encoding));
}

static int
tec_mib_for_name(CFStringRef name)
{
    if (!name)
        return -1;
    struct mib_entry { const char *name; int mib; };
    static const struct mib_entry mib[] = {
        {"US-ASCII", 3}, {"ISO-8859-1", 4}, {"ISO-8859-2", 5}, {"ISO-8859-5", 8},
        {"ISO-8859-6", 9}, {"ISO-8859-7", 10}, {"ISO-8859-8", 11}, {"ISO-8859-9", 12},
        {"Shift_JIS", 17}, {"EUC-JP", 18}, {"ISO-2022-JP", 39}, {"GB2312", 57},
        {"Big5", 2026}, {"KOI8-R", 2084}, {"UTF-8", 106}, {"UTF-16", 1015},
        {"UTF-16BE", 1013}, {"UTF-16LE", 1014}, {"UTF-32", 1017}, {"UTF-32BE", 1018},
        {"UTF-32LE", 1019}, {"windows-1252", 2252}, {"windows-1251", 2251},
    };
    for (size_t i = 0; i < sizeof mib / sizeof *mib; i++) {
        CFStringRef candidate = CFStringCreateWithCString(NULL, mib[i].name, kCFStringEncodingASCII);
        Boolean equal = candidate && CFStringCompare(name, candidate, kCFCompareCaseInsensitive) == kCFCompareEqualTo;
        if (candidate)
            CFRelease(candidate);
        if (equal)
            return mib[i].mib;
    }
    return -1;
}

static TextEncoding
tec_encoding_for_mib(SInt32 mib)
{
    switch (mib) {
    case 3: return kTextEncodingMacRoman;
    case 4: return kTextEncodingISOLatin1;
    case 5: return kTextEncodingISOLatin2;
    case 8: return kTextEncodingISOLatinCyrillic;
    case 9: return kTextEncodingISOLatinArabic;
    case 10: return kTextEncodingISOLatinGreek;
    case 11: return kTextEncodingISOLatinHebrew;
    case 12: return kTextEncodingISOLatin5;
    case 17: return kTextEncodingShiftJIS;
    case 18: return kTextEncodingEUC_JP;
    case 57: return kTextEncodingGB_2312_80;
    case 2026: return kTextEncodingBig5;
    case 2084: return kTextEncodingKOI8_R;
    case 106: return CreateTextEncoding(kTextEncodingUnicodeDefault, kTextEncodingDefaultVariant, kUnicodeUTF8Format);
    case 1015: return kTextEncodingUnicodeDefault;
    case 1013: return kTextEncodingUnicodeDefault;
    case 1014: return kTextEncodingUnicodeDefault;
    case 1017: return CreateTextEncoding(kTextEncodingUnicodeDefault, kTextEncodingDefaultVariant, kUnicode32BitFormat);
    case 1018: return CreateTextEncoding(kTextEncodingUnicodeDefault, kTextEncodingDefaultVariant, kUnicode32BitFormat);
    case 1019: return CreateTextEncoding(kTextEncodingUnicodeDefault, kTextEncodingDefaultVariant, kUnicode32BitFormat);
    case 2252: return kTextEncodingWindowsLatin1;
    case 2251: return kTextEncodingWindowsCyrillic;
    default: return kTextEncodingUnknown;
    }
}

static OSStatus
tec_create(TECObjectRef *out, TextEncoding input, const TextEncoding *outputs, ItemCount count)
{
    if (!out || !outputs || count == 0 || count > 16 || !tec_encoding_supported(input))
        return paramErr;
    for (ItemCount i = 0; i < count; i++)
        if (!tec_encoding_supported(outputs[i]))
            return kTextUnsupportedEncodingErr;
    struct tec_object *o = calloc(1, sizeof *o);
    if (!o)
        return memFullErr;
    o->input = input;
    o->outputCount = count;
    memcpy(o->outputs, outputs, count * sizeof *outputs);
    pthread_mutex_lock(&tec_lock);
    tec_add(o);
    pthread_mutex_unlock(&tec_lock);
    *out = (TECObjectRef)o;
    return noErr;
}

OSStatus
TECCountAvailableTextEncodings(ItemCount *numberEncodings)
{
    if (!numberEncodings)
        return paramErr;
    *numberEncodings = tec_encoding_list(NULL, 0);
    return noErr;
}

OSStatus
TECGetAvailableTextEncodings(TextEncoding availableEncodings[], ItemCount maxAvailableEncodings,
                             ItemCount *actualAvailableEncodings)
{
    return tec_fill_encodings(availableEncodings, maxAvailableEncodings, actualAvailableEncodings);
}

OSStatus
TECCountDirectTextEncodingConversions(ItemCount *numberOfEncodings)
{
    if (!numberOfEncodings)
        return paramErr;
    ItemCount n = tec_encoding_list(NULL, 0);
    *numberOfEncodings = n > 1 ? n * (n - 1) : 0;
    return noErr;
}

OSStatus
TECGetDirectTextEncodingConversions(TECConversionInfo availableConversions[], ItemCount maxAvailableConversions,
                                    ItemCount *actualAvailableConversions)
{
    if (actualAvailableConversions)
        *actualAvailableConversions = 0;
    if (maxAvailableConversions && !availableConversions)
        return paramErr;
    ItemCount n = tec_encoding_list(NULL, 0), at = 0;
    TextEncoding *enc = malloc(n * sizeof *enc);
    if (!enc && n)
        return memFullErr;
    tec_encoding_list(enc, n);
    for (ItemCount i = 0; i < n && at < maxAvailableConversions; i++)
        for (ItemCount j = 0; j < n && at < maxAvailableConversions; j++)
            if (i != j)
                availableConversions[at++] = (TECConversionInfo){enc[i], enc[j], 0, 0};
    free(enc);
    if (actualAvailableConversions)
        *actualAvailableConversions = at;
    return (n > 1 && (UInt64)n * (n - 1) > maxAvailableConversions) ? kTECArrayFullErr : noErr;
}

OSStatus
TECCountDestinationTextEncodings(TextEncoding inputEncoding, ItemCount *numberOfEncodings)
{
    if (!numberOfEncodings)
        return paramErr;
    if (!tec_encoding_supported(inputEncoding))
        return kTextUnsupportedEncodingErr;
    *numberOfEncodings = tec_encoding_list(NULL, 0) - 1;
    return noErr;
}

OSStatus
TECGetDestinationTextEncodings(TextEncoding inputEncoding, TextEncoding destinationEncodings[],
                               ItemCount maxDestinationEncodings, ItemCount *actualDestinationEncodings)
{
    if (!tec_encoding_supported(inputEncoding)) {
        if (actualDestinationEncodings)
            *actualDestinationEncodings = 0;
        return kTextUnsupportedEncodingErr;
    }
    if (maxDestinationEncodings && !destinationEncodings)
        return paramErr;
    ItemCount n = tec_encoding_list(destinationEncodings, maxDestinationEncodings);
    ItemCount at = 0;
    for (ItemCount i = 0; i < n && i < maxDestinationEncodings; i++)
        if (destinationEncodings[i] != inputEncoding)
            destinationEncodings[at++] = destinationEncodings[i];
    if (actualDestinationEncodings)
        *actualDestinationEncodings = at;
    return n > maxDestinationEncodings ? kTECArrayFullErr : noErr;
}

OSStatus
TECGetTextEncodingInternetName(TextEncoding textEncoding, Str255 encodingName)
{
    if (!encodingName)
        return paramErr;
    CFStringRef name = tec_encoding_name(textEncoding);
    if (!name)
        return kTextUnsupportedEncodingErr;
    char bytes[256];
    if (!CFStringGetCString(name, bytes, sizeof bytes, kCFStringEncodingASCII)) {
        CFRelease(name);
        return kTextUnsupportedEncodingErr;
    }
    CFRelease(name);
    size_t n = strlen(bytes);
    if (n > 255)
        n = 255;
    encodingName[0] = (UInt8)n;
    memcpy(encodingName + 1, bytes, n);
    return noErr;
}

OSStatus
TECGetTextEncodingFromInternetName(TextEncoding *textEncoding, ConstStr255Param encodingName)
{
    if (!textEncoding || !encodingName)
        return paramErr;
    CFStringRef name = CFStringCreateWithBytes(NULL, encodingName + 1, encodingName[0], kCFStringEncodingASCII, false);
    if (!name)
        return kTextUnsupportedEncodingErr;
    CFStringEncoding cf = CFStringConvertIANACharSetNameToEncoding(name);
    CFRelease(name);
    if (cf == kCFStringEncodingInvalidId)
        return kTextUnsupportedEncodingErr;
    *textEncoding = tec_encoding_from_cf(cf);
    return *textEncoding == kTextEncodingUnknown ? kTextUnsupportedEncodingErr : noErr;
}

OSStatus
TECCreateConverter(TECObjectRef *newEncodingConverter, TextEncoding inputEncoding, TextEncoding outputEncoding)
{
    return tec_create(newEncodingConverter, inputEncoding, &outputEncoding, 1);
}

OSStatus
TECCreateConverterFromPath(TECObjectRef *newEncodingConverter, const TextEncoding inputPath[], ItemCount inputEncodings)
{
    if (!inputPath || inputEncodings == 0)
        return paramErr;
    return tec_create(newEncodingConverter, inputPath[0], &inputPath[inputEncodings - 1], 1);
}

OSStatus
TECDisposeConverter(TECObjectRef encodingConverter)
{
    pthread_mutex_lock(&tec_lock);
    struct tec_object *o = tec_find(encodingConverter, false);
    if (o)
        tec_remove(o);
    pthread_mutex_unlock(&tec_lock);
    return o ? noErr : kTECCorruptConverterErr;
}

OSStatus
TECClearConverterContextInfo(TECObjectRef encodingConverter)
{
    pthread_mutex_lock(&tec_lock);
    struct tec_object *o = tec_find(encodingConverter, false);
    pthread_mutex_unlock(&tec_lock);
    return o ? noErr : kTECCorruptConverterErr;
}

static OSStatus
tec_convert(struct tec_object *o, ConstTextPtr inputBuffer, ByteCount inputBufferLength,
            ByteCount *actualInputLength, TextPtr outputBuffer, ByteCount outputBufferLength,
            ByteCount *actualOutputLength)
{
    if (actualInputLength)
        *actualInputLength = 0;
    if (actualOutputLength)
        *actualOutputLength = 0;
    if ((inputBufferLength && !inputBuffer) || (outputBufferLength && !outputBuffer))
        return paramErr;
    CFStringRef text = CFStringCreateWithBytes(NULL, inputBuffer, inputBufferLength, cf_encoding(o->input), false);
    if (!text)
        return kTECUnmappableElementErr;
    CFIndex used = 0;
    UInt8 loss = (o->options & kTECDisableFallbacksMask) ? 0 : '?';
    CFIndex converted = CFStringGetBytes(text, CFRangeMake(0, CFStringGetLength(text)),
                                         cf_encoding(o->outputs[0]), loss, false, outputBuffer,
                                         outputBufferLength, &used);
    CFIndex sourceUsed = inputBufferLength;
    OSStatus result = noErr;
    if (converted != CFStringGetLength(text)) {
        result = used == outputBufferLength ? kTECOutputBufferFullStatus : kTECUnmappableElementErr;
        if (result == kTECOutputBufferFullStatus && converted > 0) {
            CFMutableStringRef prefix = CFStringCreateMutableCopy(NULL, converted, text);
            CFDataRef bytes = CFStringCreateExternalRepresentation(NULL, prefix, cf_encoding(o->input), 0);
            if (bytes) {
                sourceUsed = CFDataGetLength(bytes);
                CFRelease(bytes);
            }
            CFRelease(prefix);
        } else {
            sourceUsed = 0;
        }
    }
    CFRelease(text);
    if (actualInputLength)
        *actualInputLength = sourceUsed;
    if (actualOutputLength)
        *actualOutputLength = (ByteCount)used;
    return result;
}

OSStatus
TECConvertText(TECObjectRef encodingConverter, ConstTextPtr inputBuffer, ByteCount inputBufferLength,
               ByteCount *actualInputLength, TextPtr outputBuffer, ByteCount outputBufferLength,
               ByteCount *actualOutputLength)
{
    pthread_mutex_lock(&tec_lock);
    struct tec_object *o = tec_find(encodingConverter, false);
    OSStatus e = o ? tec_convert(o, inputBuffer, inputBufferLength, actualInputLength,
                                 outputBuffer, outputBufferLength, actualOutputLength) : kTECCorruptConverterErr;
    pthread_mutex_unlock(&tec_lock);
    return e;
}

OSStatus
TECFlushText(TECObjectRef encodingConverter, TextPtr outputBuffer, ByteCount outputBufferLength,
             ByteCount *actualOutputLength)
{
    if (actualOutputLength)
        *actualOutputLength = 0;
    if (outputBufferLength && !outputBuffer)
        return paramErr;
    pthread_mutex_lock(&tec_lock);
    bool valid = tec_find(encodingConverter, false) != NULL;
    pthread_mutex_unlock(&tec_lock);
    return valid ? noErr : kTECCorruptConverterErr;
}

OSStatus
TECCountSubTextEncodings(TextEncoding inputEncoding, ItemCount *numberOfEncodings)
{
    if (!numberOfEncodings)
        return paramErr;
    if (!tec_encoding_supported(inputEncoding))
        return kTextUnsupportedEncodingErr;
    *numberOfEncodings = 0;
    return noErr;
}

OSStatus
TECGetSubTextEncodings(TextEncoding inputEncoding, TextEncoding subEncodings[], ItemCount maxSubEncodings,
                       ItemCount *actualSubEncodings)
{
    if (!tec_encoding_supported(inputEncoding)) {
        if (actualSubEncodings)
            *actualSubEncodings = 0;
        return kTextUnsupportedEncodingErr;
    }
    if (actualSubEncodings)
        *actualSubEncodings = 0;
    if (maxSubEncodings && !subEncodings)
        return paramErr;
    return noErr;
}

OSStatus
TECGetEncodingList(TECObjectRef encodingConverter, ItemCount *numEncodings, Handle *encodingList)
{
    if (!numEncodings || !encodingList)
        return paramErr;
    pthread_mutex_lock(&tec_lock);
    bool valid = tec_find(encodingConverter, false) != NULL;
    pthread_mutex_unlock(&tec_lock);
    if (!valid)
        return kTECCorruptConverterErr;
    ItemCount n = tec_encoding_list(NULL, 0);
    Handle h = NewHandle(n * sizeof(TextEncoding));
    if (!h)
        return MemError();
    tec_encoding_list((TextEncoding *)*h, n);
    *numEncodings = n;
    *encodingList = h;
    return noErr;
}

OSStatus
TECCreateOneToManyConverter(TECObjectRef *newEncodingConverter, TextEncoding inputEncoding,
                            ItemCount numOutputEncodings, const TextEncoding outputEncodings[])
{
    return tec_create(newEncodingConverter, inputEncoding, outputEncodings, numOutputEncodings);
}

OSStatus
TECConvertTextToMultipleEncodings(TECObjectRef encodingConverter, ConstTextPtr inputBuffer,
                                  ByteCount inputBufferLength, ByteCount *actualInputLength,
                                  TextPtr outputBuffer, ByteCount outputBufferLength,
                                  ByteCount *actualOutputLength, TextEncodingRun outEncodingsBuffer[],
                                  ItemCount maxOutEncodingRuns, ItemCount *actualOutEncodingRuns)
{
    if (actualOutEncodingRuns)
        *actualOutEncodingRuns = 0;
    if (maxOutEncodingRuns && !outEncodingsBuffer)
        return paramErr;
    pthread_mutex_lock(&tec_lock);
    struct tec_object *o = tec_find(encodingConverter, false);
    if (!o) {
        pthread_mutex_unlock(&tec_lock);
        return kTECCorruptConverterErr;
    }
    OSStatus e = tec_convert(o, inputBuffer, inputBufferLength, actualInputLength,
                             outputBuffer, outputBufferLength, actualOutputLength);
    if (!e && maxOutEncodingRuns) {
        outEncodingsBuffer[0].offset = 0;
        outEncodingsBuffer[0].textEncoding = o->outputs[0];
        if (actualOutEncodingRuns)
            *actualOutEncodingRuns = 1;
    }
    pthread_mutex_unlock(&tec_lock);
    return e;
}

OSStatus
TECFlushMultipleEncodings(TECObjectRef encodingConverter, TextPtr outputBuffer, ByteCount outputBufferLength,
                          ByteCount *actualOutputLength, TextEncodingRun outEncodingsBuffer[],
                          ItemCount maxOutEncodingRuns, ItemCount *actualOutEncodingRuns)
{
    if (actualOutEncodingRuns)
        *actualOutEncodingRuns = 0;
    if (actualOutputLength)
        *actualOutputLength = 0;
    if (outputBufferLength && !outputBuffer)
        return paramErr;
    if (maxOutEncodingRuns && !outEncodingsBuffer)
        return paramErr;
    pthread_mutex_lock(&tec_lock);
    bool valid = tec_find(encodingConverter, false) != NULL;
    pthread_mutex_unlock(&tec_lock);
    return valid ? noErr : kTECCorruptConverterErr;
}

static const TextEncoding tec_mail_web_encodings[] = {
    kTextEncodingUnicodeDefault,
    kTextEncodingMacRoman,
    kTextEncodingWindowsLatin1,
    kTextEncodingShiftJIS,
    kTextEncodingEUC_JP,
    kTextEncodingGB_2312_80,
    kTextEncodingBig5,
};

static OSStatus
tec_locale_encodings(TextEncoding availableEncodings[], ItemCount maxAvailableEncodings,
                     ItemCount *actualAvailableEncodings)
{
    if (actualAvailableEncodings)
        *actualAvailableEncodings = 0;
    if (maxAvailableEncodings && !availableEncodings)
        return paramErr;
    ItemCount n = sizeof tec_mail_web_encodings / sizeof *tec_mail_web_encodings;
    ItemCount count = 0;
    for (ItemCount i = 0; i < n && count < maxAvailableEncodings; i++)
        if (tec_encoding_supported(tec_mail_web_encodings[i]))
            availableEncodings[count++] = tec_mail_web_encodings[i];
    if (actualAvailableEncodings)
        *actualAvailableEncodings = count;
    return count < n ? kTECArrayFullErr : noErr;
}

OSStatus TECCountWebTextEncodings(RegionCode locale, ItemCount *numberEncodings)
{
    if (!numberEncodings)
        return paramErr;
    *numberEncodings = sizeof tec_mail_web_encodings / sizeof *tec_mail_web_encodings;
    return noErr;
}
OSStatus TECGetWebTextEncodings(RegionCode locale, TextEncoding availableEncodings[], ItemCount maxAvailableEncodings,
                               ItemCount *actualAvailableEncodings)
{
    return tec_locale_encodings(availableEncodings, maxAvailableEncodings, actualAvailableEncodings);
}
OSStatus TECCountMailTextEncodings(RegionCode locale, ItemCount *numberEncodings)
{
    return TECCountWebTextEncodings(locale, numberEncodings);
}
OSStatus TECGetMailTextEncodings(RegionCode locale, TextEncoding availableEncodings[], ItemCount maxAvailableEncodings,
                                ItemCount *actualAvailableEncodings)
{
    return tec_locale_encodings(availableEncodings, maxAvailableEncodings, actualAvailableEncodings);
}

OSStatus TECCountAvailableSniffers(ItemCount *numberOfEncodings)
{
    if (!numberOfEncodings)
        return paramErr;
    *numberOfEncodings = 4;
    return noErr;
}
OSStatus TECGetAvailableSniffers(TextEncoding availableSniffers[], ItemCount maxAvailableSniffers,
                                ItemCount *actualAvailableSniffers)
{
    static const TextEncoding sniffers[] = {
        kTextEncodingUnicodeDefault,
        kTextEncodingUnicodeDefault | ((kUnicodeUTF8Format & 0x3f) << 26),
        kTextEncodingMacRoman,
        kTextEncodingWindowsLatin1,
    };
    if (actualAvailableSniffers)
        *actualAvailableSniffers = 0;
    if (maxAvailableSniffers && !availableSniffers)
        return paramErr;
    ItemCount n = 0;
    for (ItemCount i = 0; i < sizeof sniffers / sizeof *sniffers && n < maxAvailableSniffers; i++)
        if (tec_encoding_supported(sniffers[i]))
            availableSniffers[n++] = sniffers[i];
    if (actualAvailableSniffers)
        *actualAvailableSniffers = n;
    return n < 4 ? kTECArrayFullErr : noErr;
}

OSStatus
TECCreateSniffer(TECSnifferObjectRef *encodingSniffer, const TextEncoding testEncodings[], ItemCount numTextEncodings)
{
    if (!encodingSniffer || (numTextEncodings && !testEncodings) || numTextEncodings > 16)
        return paramErr;
    struct tec_object *o = calloc(1, sizeof *o);
    if (!o)
        return memFullErr;
    o->sniffer = true;
    o->outputCount = numTextEncodings;
    if (numTextEncodings)
        memcpy(o->outputs, testEncodings, numTextEncodings * sizeof *testEncodings);
    pthread_mutex_lock(&tec_lock);
    tec_add(o);
    pthread_mutex_unlock(&tec_lock);
    *encodingSniffer = (TECSnifferObjectRef)o;
    return noErr;
}

OSStatus
TECSniffTextEncoding(TECSnifferObjectRef encodingSniffer, ConstTextPtr inputBuffer, ByteCount inputBufferLength,
                     TextEncoding testEncodings[], ItemCount numTextEncodings, ItemCount numErrsArray[],
                     ItemCount maxErrs, ItemCount numFeaturesArray[], ItemCount maxFeatures)
{
    if ((inputBufferLength && !inputBuffer) || (numTextEncodings && !testEncodings) ||
        (numTextEncodings && maxErrs && !numErrsArray) || (numTextEncodings && maxFeatures && !numFeaturesArray))
        return paramErr;
    pthread_mutex_lock(&tec_lock);
    struct tec_object *o = tec_find(encodingSniffer, true);
    if (!o) {
        pthread_mutex_unlock(&tec_lock);
        return kTECCorruptConverterErr;
    }
    OSStatus result = noErr;
    for (ItemCount i = 0; i < numTextEncodings; i++) {
        CFStringEncoding enc = cf_encoding(testEncodings[i]);
        CFStringRef s = CFStringCreateWithBytes(NULL, inputBuffer, inputBufferLength, enc, false);
        if (i < maxErrs && numErrsArray)
            numErrsArray[i] = s ? 0 : 1;
        if (i < maxFeatures && numFeaturesArray) {
            UInt32 features = 0;
            if (inputBufferLength >= 3 && !memcmp(inputBuffer, "\xef\xbb\xbf", 3) && enc == kCFStringEncodingUTF8)
                features = 1;
            else if (inputBufferLength >= 2 && (enc == kCFStringEncodingUTF16LE || enc == kCFStringEncodingUTF16BE))
                features = ((const UInt8 *)inputBuffer)[0] == 0xff && ((const UInt8 *)inputBuffer)[1] == 0xfe ? 1 : 0;
            numFeaturesArray[i] = features;
        }
        if (!s)
            result = kTECUnmappableElementErr;
        else
            CFRelease(s);
    }
    pthread_mutex_unlock(&tec_lock);
    return result;
}

OSStatus
TECDisposeSniffer(TECSnifferObjectRef encodingSniffer)
{
    pthread_mutex_lock(&tec_lock);
    struct tec_object *o = tec_find(encodingSniffer, true);
    if (o)
        tec_remove(o);
    pthread_mutex_unlock(&tec_lock);
    return o ? noErr : kTECCorruptConverterErr;
}

OSStatus
TECClearSnifferContextInfo(TECSnifferObjectRef encodingSniffer)
{
    pthread_mutex_lock(&tec_lock);
    bool valid = tec_find(encodingSniffer, true) != NULL;
    pthread_mutex_unlock(&tec_lock);
    return valid ? noErr : kTECCorruptConverterErr;
}

OSStatus
TECSetBasicOptions(TECObjectRef encodingConverter, OptionBits controlFlags)
{
    if (controlFlags & ~(kTECDisableFallbacksMask | kTECDisableLooseMappingsMask))
        return paramErr;
    pthread_mutex_lock(&tec_lock);
    struct tec_object *o = tec_find(encodingConverter, false);
    if (o)
        o->options = controlFlags;
    pthread_mutex_unlock(&tec_lock);
    return o ? noErr : kTECCorruptConverterErr;
}

OSStatus
TECCopyTextEncodingInternetNameAndMIB(TextEncoding textEncoding, TECInternetNameUsageMask usage,
                                      CFStringRef *encodingNamePtr, SInt32 *mibEnumPtr)
{
    CFStringRef name = tec_encoding_name(textEncoding);
    if (!name)
        return kTextUnsupportedEncodingErr;
    if (encodingNamePtr)
        *encodingNamePtr = name;
    else
        CFRelease(name);
    if (mibEnumPtr) {
        CFStringRef candidate = encodingNamePtr ? *encodingNamePtr : tec_encoding_name(textEncoding);
        *mibEnumPtr = tec_mib_for_name(candidate);
        if (!encodingNamePtr && candidate)
            CFRelease(candidate);
    }
    return noErr;
}

OSStatus
TECGetTextEncodingFromInternetNameOrMIB(TextEncoding *textEncodingPtr, TECInternetNameUsageMask usage,
                                        CFStringRef encodingName, SInt32 mibEnum)
{
    if (!textEncodingPtr)
        return paramErr;
    if (encodingName) {
        CFStringEncoding cf = CFStringConvertIANACharSetNameToEncoding(encodingName);
        if (cf == kCFStringEncodingInvalidId)
            return kTextUnsupportedEncodingErr;
        TextEncoding te = tec_encoding_from_cf(cf);
        if (te == kTextEncodingUnknown || !tec_encoding_supported(te))
            return kTextUnsupportedEncodingErr;
        *textEncodingPtr = te;
        return noErr;
    }
    TextEncoding te = tec_encoding_for_mib(mibEnum);
    if (te == kTextEncodingUnknown || !tec_encoding_supported(te))
        return kTextUnsupportedEncodingErr;
    *textEncodingPtr = te;
    return noErr;
}

OSStatus TECGetInfo(TECInfoHandle *tecInfo)
{
    if (!tecInfo)
        return paramErr;
    TECInfoHandle h = (TECInfoHandle)NewHandleClear(sizeof(TECInfo));
    if (!h)
        return MemError();
    (*h)->format = kTECInfoCurrentFormat;
    (*h)->tecVersion = 0x0200;
    (*h)->tecTextConverterFeatures = 0;
    (*h)->tecUnicodeConverterFeatures = 0;
    (*h)->tecTextCommonFeatures = 0;
    *tecInfo = h;
    return noErr;
}

#pragma mark - Component Manager

/* One component is registered: AppleScript, as the OSA scripting component (subtype 'ascr')
   and the generic one ('scpt'). Finch's OpenScripting implements the OSA calls and takes
   any instance; these tokens are what clients hold. */
static struct ComponentRecord applescript_component, generic_component;
static struct ComponentInstanceRecord applescript_instance;

static Component
osa_component(OSType type, OSType subtype)
{
    if (type != 'osa ' && type != 0)
        return NULL;
    if (subtype == 'ascr' || subtype == 0)
        return &applescript_component;
    if (subtype == 'scpt')
        return &generic_component;
    return NULL;
}

ComponentInstance OpenDefaultComponent(OSType componentType, OSType componentSubType)
{
    return componentType == 'osa ' && osa_component(componentType, componentSubType) ? &applescript_instance : NULL;
}
OSErr OpenADefaultComponent(OSType componentType, OSType componentSubType, ComponentInstance *ci)
{
    ComponentInstance i = OpenDefaultComponent(componentType, componentSubType);
    if (ci)
        *ci = i;
    return i ? noErr : invalidComponentID;
}
ComponentInstance OpenComponent(Component aComponent)
{
    return aComponent == &applescript_component || aComponent == &generic_component ? &applescript_instance : NULL;
}
OSErr OpenAComponent(Component aComponent, ComponentInstance *ci)
{
    ComponentInstance i = OpenComponent(aComponent);
    if (ci)
        *ci = i;
    return i ? noErr : invalidComponentID;
}
OSErr CloseComponent(ComponentInstance aComponentInstance)
{
    return aComponentInstance == &applescript_instance ? noErr : invalidComponentID;
}
static Boolean
component_matches(Component c, ComponentDescription *d)
{
    OSType sub = c == &applescript_component ? 'ascr' : 'scpt';
    return !d || ((!d->componentType || d->componentType == 'osa ') && (!d->componentSubType || d->componentSubType == sub) &&
                  (!d->componentManufacturer || d->componentManufacturer == 'appl'));
}
Component FindNextComponent(Component aComponent, ComponentDescription *looking)
{
    Component order[] = {&applescript_component, &generic_component};
    int start = aComponent == NULL ? 0 : aComponent == &applescript_component ? 1 : 2;
    for (int i = start; i < 2; i++)
        if (component_matches(order[i], looking))
            return order[i];
    return NULL;
}
long CountComponents(ComponentDescription *looking)
{
    return component_matches(&applescript_component, looking) + component_matches(&generic_component, looking);
}
Component RegisterComponent(ComponentDescription *cd, ComponentRoutineUPP componentEntryPoint, SInt16 global,
                            Handle componentName, Handle componentInfo, Handle componentIcon)
{
    return NULL;
}
OSErr UnregisterComponent(Component aComponent) { return invalidComponentID; }
ComponentResult CallComponentCanDo(ComponentInstance ci, SInt16 ftnNumber) { return ci == &applescript_instance; }
static void
set_pstring(Handle h, const char *s)
{
    if (!h)
        return;
    size_t n = strlen(s);
    SetHandleSize(h, (Size)n + 1);
    if (*h) {
        (*h)[0] = (char)n;
        memcpy(*h + 1, s, n);
    }
}
OSErr GetComponentInfo(Component aComponent, ComponentDescription *cd, Handle componentName, Handle componentInfo,
                       Handle componentIcon)
{
    if (aComponent != &applescript_component && aComponent != &generic_component)
        return invalidComponentID;
    Boolean generic = aComponent == &generic_component;
    if (cd) {
        cd->componentType = 'osa ';
        cd->componentSubType = generic ? 'scpt' : 'ascr';
        cd->componentManufacturer = 'appl';
        cd->componentFlags = 0x01FE; /* compiling, source, coercion, sending, recording, convenience, dialects, events */
        cd->componentFlagsMask = 0;
    }
    set_pstring(componentName, generic ? "Generic Scripting System" : "AppleScript");
    set_pstring(componentInfo, generic ? "Generic Scripting System" : "AppleScript");
    return noErr;
}

#pragma mark - Endian flippers

OSStatus
CoreEndianInstallFlipper(OSType dataDomain, OSType dataType, CoreEndianFlipProc flipProc, void *refCon)
{
    return noErr;  /* data is never flipped: Finch runs only little-endian code reading little-endian data */
}

OSStatus
CoreEndianGetFlipper(OSType dataDomain, OSType dataType, CoreEndianFlipProc *flipProc, void **refCon)
{
    return paramErr;
}

OSStatus
CoreEndianFlipData(OSType dataDomain, OSType dataType, SInt16 id, void *data, ByteCount dataLen, Boolean currentlyNative)
{
    return noErr;
}

#pragma mark - What errors mean

/* A sentence about an error, for logs; "" for one it doesn't know. (The words are Finch's.) */
const char *
GetMacOSStatusCommentString(OSStatus err)
{
    static const struct {
        OSStatus code;
        const char *text;
    } known[] = {
        {noErr, "No error"},
        {paramErr, "A parameter was wrong"},
        {memFullErr, "Out of memory"},
        {userCanceledErr, "The user cancelled"},
        {unimpErr, "Not implemented"},
        {fnfErr, "File not found"},
        {dupFNErr, "The file exists already"},
        {fBsyErr, "The file is in use"},
        {eofErr, "End of file"},
        {ioErr, "Input or output failed"},
        {dskFulErr, "The disk is full"},
        {permErr, "Permission denied"},
        {afpAccessDenied, "Access denied"},
        {-9800, "SSL protocol error"},
        {-9801, "SSL cipher suites have nothing in common"},
        {-9802, "The other side sent a fatal SSL alert"},
        {-9803, "The SSL session would wait"},
        {-9804, "The SSL session was not found"},
        {-9805, "The SSL connection closed"},
        {-9806, "The SSL connection was cut off"},
        {-9807, "The certificate chain is not valid"},
        {-9808, "The certificate can't be read"},
        {-9809, "SSL cryptography failed"},
        {-9810, "Internal SSL error"},
        {-9812, "The certificate chain has an unknown root"},
        {-9813, "The certificate chain has no root"},
        {-9814, "A certificate has expired"},
        {-9815, "A certificate is not valid yet"},
        {-9843, "The certificate is for another host"},
    };
    for (size_t i = 0; i < sizeof known / sizeof *known; i++)
        if (known[i].code == err)
            return known[i].text;
    return "";
}

/* Turns off CarbonCore's check for system fixes; Finch's has none. */
FINCH_EXPORT void _CSCheckFixDisable(void);
void _CSCheckFixDisable(void) {}

/* The encodings that Unicode is converted to and from: each with Unicode's three forms. */
OSStatus
QueryUnicodeMappings(OptionBits iFilter, ConstUnicodeMappingPtr iFindMapping, ItemCount iMaxCount, ItemCount *oActualCount,
                     UnicodeMapping oReturnedMappings[])
{
    static const TextEncodingFormat forms[] = {kUnicode16BitFormat, kUnicodeUTF8Format, kUnicode32BitFormat};
    if (!oActualCount || (iFilter && !iFindMapping) || (iMaxCount && !oReturnedMappings))
        return paramErr;
    UnicodeMapping want = iFindMapping ? *iFindMapping : (UnicodeMapping){0};
    ItemCount count = 0;
    for (const CFStringEncoding *each = CFStringGetListOfAvailableEncodings(); *each != kCFStringEncodingInvalidId; each++) {
        TextEncodingBase base = GetTextEncodingBase(*each);
        if (base >= kTextEncodingUnicodeDefault && base < kTextEncodingISOLatin1)
            continue;
        if ((iFilter & kUnicodeMatchOtherBaseMask && base != GetTextEncodingBase(want.otherEncoding)) ||
            (iFilter & kUnicodeMatchOtherVariantMask && GetTextEncodingVariant(*each) != GetTextEncodingVariant(want.otherEncoding)) ||
            (iFilter & kUnicodeMatchOtherFormatMask && GetTextEncodingFormat(*each) != GetTextEncodingFormat(want.otherEncoding)))
            continue;
        for (size_t i = 0; i < sizeof forms / sizeof *forms; i++) {
            TextEncoding unicode = CreateTextEncoding(kTextEncodingUnicodeDefault, kTextEncodingDefaultVariant, forms[i]);
            if ((iFilter & kUnicodeMatchUnicodeBaseMask && GetTextEncodingBase(want.unicodeEncoding) != kTextEncodingUnicodeDefault) ||
                (iFilter & kUnicodeMatchUnicodeVariantMask && GetTextEncodingVariant(want.unicodeEncoding) != kTextEncodingDefaultVariant) ||
                (iFilter & kUnicodeMatchUnicodeFormatMask && GetTextEncodingFormat(want.unicodeEncoding) != forms[i]))
                continue;
            if (count < iMaxCount)
                oReturnedMappings[count] = (UnicodeMapping){unicode, *each, kUnicodeUseLatestMapping};
            count++;
        }
    }
    *oActualCount = count;
    return count > iMaxCount && oReturnedMappings ? kTECArrayFullErr : noErr;
}

OSStatus
CountUnicodeMappings(OptionBits iFilter, ConstUnicodeMappingPtr iFindMapping, ItemCount *oActualCount)
{
    return QueryUnicodeMappings(iFilter, iFindMapping, 0, oActualCount, NULL);
}

/* The Mac's encoding with the most of another's characters. */
OSStatus
NearestMacTextEncodings(TextEncoding generalEncoding, TextEncoding *bestMacEncoding, TextEncoding *alternateMacEncoding)
{
    if (!bestMacEncoding || !alternateMacEncoding)
        return paramErr;
    *bestMacEncoding = *alternateMacEncoding = kTextEncodingUnknown;
    TextEncodingBase base = GetTextEncodingBase(generalEncoding);
    if (base >= kTextEncodingUnicodeDefault && base < 0x200)
        return paramErr;
    /* The Mac's own are the nearest to themselves, in the variant with the euro sign if they have one. */
    static const TextEncoding with_euro[][2] = {
        {kTextEncodingMacRoman, 0x20000}, {kTextEncodingMacGreek, 0x20006}, {kTextEncodingMacCyrillic, 0x30007},
        {kTextEncodingMacCroatian, 0x20024}, {kTextEncodingMacIcelandic, 0x40025}, {kTextEncodingMacRomanian, 0x20026},
        {kTextEncodingMacUkrainian, 0x30007}, {kTextEncodingMacVT100, 0x200fc}, {kTextEncodingMacHFS, 0x20000},
    };
    if (base < kTextEncodingUnicodeDefault) {
        *bestMacEncoding = base;
        for (size_t i = 0; i < sizeof with_euro / sizeof *with_euro; i++)
            if (with_euro[i][0] == base)
                *bestMacEncoding = with_euro[i][1];
        return noErr;
    }
    /* Latin sets that go beyond MacRoman: a terminal's is nearer, but for one. */
    static const TextEncoding terminal[] = {0x201, 0x204, 0x209, 0x20e, 0x400, 0x410, 0xc02};
    for (size_t i = 0; i < sizeof terminal / sizeof *terminal; i++)
        if (terminal[i] == base) {
            *bestMacEncoding = base == kTextEncodingISOLatin4 ? kTextEncodingMacCentralEurRoman : kTextEncodingMacVT100;
            *alternateMacEncoding = kTextEncodingMacRoman;
            return noErr;
        }
    static const struct {
        TextEncoding mac, others[24];
    } nearest[] = {
        {0x1d, {0x202, 0x20d, 0x406, 0x412, 0x501, 0x507}},
        {0x0, {0x203, 0x20f, 0x414, 0x415, 0x416, 0x418, 0x41a, 0x500, 0x504, 0x508, 0x600, 0xa04, 0xb01, 0xc01}},
        {0x7, {0x205, 0x413, 0x41b, 0x502, 0xa02}},
        {0x4, {0x206, 0x419, 0x506}},
        {0x6, {0x207, 0x405, 0x411, 0x41c, 0x503}},
        {0x5, {0x208, 0x417, 0x505}},
        {0x15, {0x41d}},
        {0x1, {0x420, 0x620, 0x621, 0x622, 0x624, 0x820, 0x920, 0xa01}},
        {0x19, {0x421, 0x630, 0x631, 0x830, 0x930, 0xa05}},
        {0x3, {0x422, 0x510, 0x640, 0x641, 0x840, 0x940}},
        {0x2, {0x423, 0x651, 0x931, 0xa03}},
    };
    for (size_t i = 0; i < sizeof nearest / sizeof *nearest; i++)
        for (size_t k = 0; k < 24 && nearest[i].others[k]; k++)
            if (nearest[i].others[k] == base) {
                *bestMacEncoding = nearest[i].mac;
                return noErr;
            }
    return kTextUnsupportedEncodingErr;
}
