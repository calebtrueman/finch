/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Collators: comparing texts by a locale and options, and keys that compare as the texts would.
 *
 * Two texts are first compared with everything the options ignore taken out of them: that says whether they are
 * equivalent, and which comes first if they aren't. Equivalent ones go by the whole text, and texts that no language
 * tells apart by their characters. Without any of the options that ignore something only the same text is equivalent.
 * All of it is ICU's collation, with spaces and punctuation ignored unless they are to count. As on macOS the options
 * for numbers do nothing here.
 *
 * A key is [options, bytes in the first part, bytes in all, the parts]. macOS's have another form: keys are only for
 * the system that made them.
 */
#include "CarbonCore_Finch.h"

#include <stdlib.h>
#include <string.h>
#include <unicode/uchar.h>
#include <unicode/ucol.h>
#include <unicode/unorm2.h>
#include <unicode/utf16.h>

enum {
    kIgnoring = kUCCollateComposeInsensitiveMask | kUCCollateWidthInsensitiveMask | kUCCollateCaseInsensitiveMask | kUCCollateDiacritInsensitiveMask,
    kHeader = 3,
};

struct OpaqueCollatorRef {
    UCollator *icu;
    UCCollateOptions options;
};

OSStatus
UCCreateCollator(LocaleRef locale, LocaleOperationVariant variant, UCCollateOptions options, CollatorRef *result)
{
    if (!result)
        return paramErr;
    CFLocaleRef named = locale ? (CFLocaleRef)_FinchLocaleValue(locale) : NULL;
    if (locale && !named)
        return paramErr;
    CFLocaleRef used = named ? (CFLocaleRef)CFRetain(named) : CFLocaleCopyCurrent();
    char name[128] = "";
    CFStringGetCString(CFLocaleGetIdentifier(used), name, sizeof name, kCFStringEncodingASCII);
    CFRelease(used);
    CollatorRef made = calloc(1, sizeof *made);
    if (!made)
        return memFullErr;
    UErrorCode error = U_ZERO_ERROR;
    made->options = options;
    made->icu = ucol_open(name, &error);
    if (U_FAILURE(error)) {
        free(made);
        return paramErr;
    }
    ucol_setAttribute(made->icu, UCOL_ALTERNATE_HANDLING, options & kUCCollatePunctuationSignificantMask ? UCOL_NON_IGNORABLE : UCOL_SHIFTED, &error);
    ucol_setStrength(made->icu, UCOL_TERTIARY);
    *result = made;
    return noErr;
}

OSStatus
UCDisposeCollator(CollatorRef *collator)
{
    if (!collator || !*collator)
        return paramErr;
    ucol_close((*collator)->icu);
    free(*collator);
    *collator = NULL;
    return noErr;
}

/* Hiragana and halfwidth katakana as katakana. */
static UniChar
katakana(UniChar c)
{
    static const UniChar half[] = u"\u30fb\u30f2\u30a1\u30a3\u30a5\u30a7\u30a9\u30e3\u30e5\u30e7\u30c3\u30fc\u30a2\u30a4\u30a6\u30a8\u30aa\u30ab\u30ad\u30af\u30b1"
                                  u"\u30b3\u30b5\u30b7\u30b9\u30bb\u30bd\u30bf\u30c1\u30c4\u30c6\u30c8\u30ca\u30cb\u30cc\u30cd\u30ce\u30cf\u30d2\u30d5\u30d8\u30db"
                                  u"\u30de\u30df\u30e0\u30e1\u30e2\u30e4\u30e6\u30e8\u30e9\u30ea\u30eb\u30ec\u30ed\u30ef\u30f3\u3099\u309a";
    if (c >= 0x3041 && c <= 0x3096)
        return c + 0x60;
    return c >= 0xff65 && c <= 0xff9f ? half[c - 0xff65] : c;
}

/* The text without what the options ignore; to be freed. */
static UniChar *
folded(UCCollateOptions options, const UniChar *text, UniCharCount length, int32_t *count)
{
    UErrorCode error = U_ZERO_ERROR;
    bool width = options & kUCCollateWidthInsensitiveMask, marks = options & kUCCollateDiacritInsensitiveMask, cases = options & kUCCollateCaseInsensitiveMask;
    const UNormalizer2 *form = width ? unorm2_getNFKDInstance(&error) : unorm2_getNFDInstance(&error);
    int32_t room = unorm2_normalize(form, text, (int32_t)length, NULL, 0, &error);
    error = U_ZERO_ERROR;
    UniChar *out = malloc(((size_t)room * 2 + 2) * sizeof *out), *in = out ? out + room + 1 : NULL;
    if (!out)
        return NULL;
    unorm2_normalize(form, text, (int32_t)length, in, room + 1, &error);
    int32_t n = 0;
    for (int32_t i = 0; i < room;) {
        UChar32 c;
        U16_NEXT(in, i, room, c);
        if (marks && u_charType(c) == U_NON_SPACING_MARK)
            continue;
        if (cases)
            c = u_foldCase(c, U_FOLD_CASE_DEFAULT);
        if ((width || marks || cases) && c < 0x10000)
            c = katakana((UniChar)c);
        if (width && marks && c == 0xdf) /* sharp s */
            out[n++] = 's', c = 's';
        U16_APPEND_UNSAFE(out, n, c);
    }
    *count = n;
    return out;
}

struct parts {
    uint8_t *bytes;
    size_t first, size; /* of the first part, and of all */
};

static OSStatus
make_parts(CollatorRef collator, const UniChar *text, UniCharCount length, struct parts *made)
{
    int32_t count = 0, first = 0, whole = ucol_getSortKey(collator->icu, text, (int32_t)length, NULL, 0);
    UniChar *plain = collator->options & kIgnoring ? folded(collator->options, text, length, &count) : NULL;
    if (plain)
        first = ucol_getSortKey(collator->icu, plain, count, NULL, 0);
    made->first = (size_t)first;
    made->size = (size_t)first + (size_t)whole + length * sizeof *text;
    made->bytes = malloc(made->size + 1);
    if (made->bytes) {
        if (plain)
            ucol_getSortKey(collator->icu, plain, count, made->bytes, first);
        ucol_getSortKey(collator->icu, text, (int32_t)length, made->bytes + first, whole);
        if (length)
            memcpy(made->bytes + first + whole, text, length * sizeof *text);
    }
    free(plain);
    return made->bytes ? noErr : memFullErr;
}

static int
order_of(const uint8_t *a, size_t n, const uint8_t *b, size_t m)
{
    int order = memcmp(a, b, n < m ? n : m);
    return order ? (order < 0 ? -1 : 1) : (n > m) - (n < m);
}

static void
compare_parts(const struct parts *a, const struct parts *b, Boolean *equivalent, SInt32 *order)
{
    int first = order_of(a->bytes, a->first, b->bytes, b->first);
    int rest = first ?: order_of(a->bytes + a->first, a->size - a->first, b->bytes + b->first, b->size - b->first);
    if (equivalent)
        *equivalent = (a->first ? first : rest) == 0;
    if (order)
        *order = rest;
}

OSStatus
UCGetCollationKey(CollatorRef collator, const UniChar *text, UniCharCount length, ItemCount room, ItemCount *size, UCCollationValue key[])
{
    if (!collator || (!text && length) || !size || (!key && room))
        return paramErr;
    struct parts parts;
    OSStatus status = make_parts(collator, text, length, &parts);
    if (status)
        return status;
    *size = kHeader + (parts.size + sizeof *key - 1) / sizeof *key;
    if (*size > room) {
        status = kCollateBufferTooSmall;
    } else {
        key[*size - 1] = 0;
        key[0] = collator->options, key[1] = (UCCollationValue)parts.first, key[2] = (UCCollationValue)parts.size;
        memcpy(key + kHeader, parts.bytes, parts.size);
    }
    free(parts.bytes);
    return status;
}

OSStatus
UCCompareCollationKeys(const UCCollationValue *a, ItemCount n, const UCCollationValue *b, ItemCount m, Boolean *equivalent, SInt32 *order)
{
    if (!a || !b || n < kHeader || m < kHeader || (!equivalent && !order))
        return paramErr;
    struct parts x = {(uint8_t *)(a + kHeader), a[1], a[2]}, y = {(uint8_t *)(b + kHeader), b[1], b[2]};
    if (equivalent)
        *equivalent = true;
    if (order)
        *order = 0;
    if (a[0] != b[0] || x.first > x.size || y.first > y.size || x.size > (n - kHeader) * sizeof *a || y.size > (m - kHeader) * sizeof *b)
        return paramErr;
    compare_parts(&x, &y, equivalent, order);
    return noErr;
}

OSStatus
UCCompareText(CollatorRef collator, const UniChar *a, UniCharCount n, const UniChar *b, UniCharCount m, Boolean *equivalent, SInt32 *order)
{
    if (!collator || !a || !b)
        return paramErr;
    struct parts x, y;
    OSStatus status = make_parts(collator, a, n, &x);
    if (status)
        return status;
    status = make_parts(collator, b, m, &y);
    if (!status) {
        compare_parts(&x, &y, equivalent, order);
        free(y.bytes);
    }
    free(x.bytes);
    return status;
}
