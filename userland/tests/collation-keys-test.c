/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-collation-keys-test: UCGetCollationKey and UCCompareCollationKeys. What a key looks like is the library's own
 * matter; how keys compare is printed, beside how UCCompareText has the same two strings.
 */
#include <CoreServices/CoreServices.h>
#include <dlfcn.h>
#include <stdio.h>
#pragma clang diagnostic ignored "-Wdeprecated-declarations"

/* (Not E and its accented capital: with accents ignored but not case, macOS's keys tell them apart and its texts don't.) */
static const char *const words[] = {
    "", "a", "A", "b", "B", "ab", "aB", "Ab", "\u00e9", "e", "E", "f", "hello", "10", "9", "09", "a-b", "a b", "ab-", "co-op", "coop", "CO-OP",
    "resume", "r\u00e9sum\u00e9", "Resume", "\u65e5\u672c", "\uff21", "\uff76", "\u30ab", "\u304b", "e\u0301", "\u00df", "ss", "z", "\u00e4", "_x", "x",
};
enum { COUNT = sizeof words / sizeof *words, MOST = 256 };

int main(void)
{
    static const UCCollateOptions options[] = {
        0,
        kUCCollateStandardOptions,
        kUCCollateStandardOptions | kUCCollateCaseInsensitiveMask,
        kUCCollateStandardOptions | kUCCollateDiacritInsensitiveMask,
        kUCCollateStandardOptions | kUCCollateCaseInsensitiveMask | kUCCollateDiacritInsensitiveMask,
        kUCCollateStandardOptions | kUCCollatePunctuationSignificantMask,
        kUCCollateStandardOptions | kUCCollateDigitsAsNumberMask,
    };
    Dl_info info;
    dladdr((const void *)UCGetCollationKey, &info);
    printf("%s\n", info.dli_fname);
    LocaleRef locale;
    LocaleRefFromLocaleString("en_US", &locale);
    for (size_t o = 0; o < sizeof options / sizeof *options; o++) {
        CollatorRef collator;
        printf("== options %x: %d\n", (unsigned)options[o], (int)UCCreateCollator(locale, 0, options[o], &collator));
        static UCCollationValue keys[COUNT][MOST];
        static UniChar text[COUNT][64];
        ItemCount sizes[COUNT];
        CFIndex lengths[COUNT];
        for (int i = 0; i < COUNT; i++) {
            CFStringRef string = CFStringCreateWithCString(NULL, words[i], kCFStringEncodingUTF8);
            lengths[i] = CFStringGetLength(string);
            CFStringGetCharacters(string, CFRangeMake(0, lengths[i]), text[i]);
            CFRelease(string);
            OSStatus status = UCGetCollationKey(collator, text[i], (UniCharCount)lengths[i], MOST, &sizes[i], keys[i]);
            if (status || !sizes[i])
                printf("%s: %d\n", words[i], (int)status);
        }
        for (int i = 0; i < COUNT; i++) {
            printf("%-8s", words[i]);
            for (int j = 0; j < COUNT; j++) {
                Boolean equal = 9, equal2 = 9;
                SInt32 order = 9, order2 = 9;
                OSStatus status = UCCompareCollationKeys(keys[i], sizes[i], keys[j], sizes[j], &equal, &order);
                UCCompareText(collator, text[i], (UniCharCount)lengths[i], text[j], (UniCharCount)lengths[j], &equal2, &order2);
                order = order < 0 ? -1 : order > 0, order2 = order2 < 0 ? -1 : order2 > 0;
                if (status)
                    printf("!");
                printf("%c", order < 0 ? '<' : order > 0 ? '>' : '=');
                if (equal != (order == 0))
                    printf("%d", equal);
                if (order2 != order || equal2 != equal)
                    printf("(%c%d)", order2 < 0 ? '<' : order2 > 0 ? '>' : '=', equal2);
            }
            printf("\n");
        }
        ItemCount needed = 0;
        UCCollationValue small[2];
        printf("too small: %d", (int)UCGetCollationKey(collator, text[12], (UniCharCount)lengths[12], 2, &needed, small));
        printf(", needs more %d\n", needed > 2);
        UCDisposeCollator(&collator);
    }
    return 0;
}
