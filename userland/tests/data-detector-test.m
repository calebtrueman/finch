/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* NSDataDetector: which phone numbers and links it takes out of text, and how much of them,
   each alone and in a sentence; and the dates, addresses and flights. */
#import <Foundation/Foundation.h>
#include <dlfcn.h>

/* The phone number finder WebKit runs over a page's text (DataDetectorsCore's, looked up as WebKit does). */
static void
finder(void)
{
    void *core = dlopen("/System/Library/PrivateFrameworks/DataDetectorsCore.framework/DataDetectorsCore", RTLD_LAZY);
    CFTypeRef (*cache)(void) = (CFTypeRef (*)(void))dlsym(core, "DDDFACacheCreateFromFramework");
    CFTypeRef (*scanner)(CFTypeRef) = (CFTypeRef (*)(CFTypeRef))dlsym(core, "DDDFAScannerCreateFromCache");
    Boolean (*first)(CFTypeRef, const UniChar *, unsigned, int *, int *) =
        (Boolean (*)(CFTypeRef, const UniChar *, unsigned, int *, int *))dlsym(core, "DDDFAScannerFirstResultInUnicharArray");
    if (!cache || !scanner || !first) {
        printf("no finder\n");
        return;
    }
    CFTypeRef c = cache(), s = scanner(c);
    CFRelease(c);
    for (NSString *t in @[ @"call 408-555-1234 now", @"(408) 555-1234", @"+1 408 555 1234", @"+972 3-555-1234", @"+44 20 7946 0958", @"5551234", @"555-1234",
                           @"4085551234", @"408.555.1234", @"1-800-555-1234", @"12345", @"2024-01-02", @"no number", @"at 10:30 on 5/6/2020",
                           @"tel 408-555-1234 or 415-555-9876", @"1234567890123456", @"$1,234,567", @"03-555-1234", @"054-1234567", @"3.14159265",
                           @"192.168.1.10", @"408 555 1234 ext 5", @"x408-555-1234", @"408-555-1234x" ]) {
        UniChar text[64];
        int start = 0, end = 0;
        [t getCharacters:text range:NSMakeRange(0, t.length)];
        BOOL found = first(s, text, (unsigned)t.length, &start, &end);
        printf("first in %s: %s\n", t.UTF8String, found ? [t substringWithRange:NSMakeRange((NSUInteger)start, (NSUInteger)(end - start))].UTF8String : "none");
    }
    CFRelease(s);
}

/* Dates are given with years, as the rest depend on today. */
static void
others(void)
{
    NSDataDetector *d = [NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeDate | NSTextCheckingTypeAddress | NSTextCheckingTypeTransitInformation
                                                        error:NULL];
    NSISO8601DateFormatter *f = [[NSISO8601DateFormatter alloc] init];
    for (NSString *s in @[ @"March 5, 2031 at 3pm", @"5 March 2031", @"2031-03-05", @"2031-03-05 14:30", @"3/5/2031", @"March 5-7, 2031",
                           @"until March 5, 2020", @"Mon Jan 6 2020 10:00 AM", @"March 5, 2031 from 3 to 5 pm", @"no date here", @"version 1.2.3",
                           @"1 Infinite Loop, Cupertino, CA 95014", @"at 350 5th Ave, New York, NY 10118 today", @"Cupertino, CA 95014",
                           @"AA 100", @"flight UA 0400 is late" ]) {
        printf("%s |", s.UTF8String);
        for (NSTextCheckingResult *r in [d matchesInString:s options:0 range:NSMakeRange(0, s.length)]) {
            printf(" <%s>", [s substringWithRange:r.range].UTF8String);
            if (r.resultType == NSTextCheckingTypeDate) {
                if (![[s substringWithRange:r.range] isEqualToString:@"today"])
                    printf(" %s %g %s", [f stringFromDate:r.date].UTF8String, r.duration, r.timeZone.name.UTF8String);
                continue;
            }
            for (NSString *k in [r.components.allKeys sortedArrayUsingSelector:@selector(compare:)])
                printf(" %s=%s", k.UTF8String, [r.components[k] UTF8String]);
        }
        printf("\n");
    }
}

int main(void)
{
    @autoreleasepool {
        printf("data-detector-test\n");
        NSArray<NSString *> *texts = @[
        @"555-1212", @"call 555-1212 now", @"+44 20 7946 0958", @"1-800-555-1212", @"1 (800) 555-1212",
        @"(415) 555-1212 x123", @"415-555-1212 ext. 55", @"415-555-1212 ext 55", @"415.555.1212 extension 9",
        @"4155551212", @"14155551212", @"+14155551212", @"order 4155551212345", @"AB4155551212", @"4155551212AB",
        @"415 555 1212", @"415/555-1212", @"(415)555-1212", @"+1 (415) 555-1212", @"1.415.555.1212", @"5551212",
        @"tel: 5551212", @"555 1212", @"555.1212", @"011 44 20 7946 0958", @"+49 30 901820", @"+33 1 23 45 67 89",
        @"+61 2 9374 4000", @"+81 3-6384-9000", @"020 7946 0958", @"01 23 45 67 89", @"911", @"2026-12-26",
        @"192.168.100.200", @"1234-5678-9012-3456", @"123-45-6789", @"000-000-0000", @"115-555-1212", @"415-155-1212",
        @"415-555-1212, 650-555-1213", @"415-555-1212/650-555-1213", @"1-800-FLOWERS", @"1-800-GO-FEDEX",
        @"phone:415-555-1212.", @"#415-555-1212", @"$4155551212", @"415-555-12123", @"415--555-1212",
        @"415 - 555 - 1212", @"415-555-1212x5", @"415-555-1212 x 5", @"415-555-1212 #5", @"415-555-1212,,5",
        @"415-5551212", @"+1415-555-1212", @"+44 (0)20 7946 0958", @"+44(0)2079460958", @"+1", @"+12", @"+1234567",
        @"+123456789012345", @"+1234567890123456", @"1 415 555 1212", @"3.14159265358979", @"12345-6789",
        @"555-12123", @"1-555-1212", @"fax 555-1212", @"phone 5551212", @"phone: 5551212", @"fax: 5551212",
        @"call 5551212", @"cell 5551212", @"mobile: 5551212", @"home: 5551212", @"555-1212 x12",
        @"+44 20 7946 0958 ext 12", @"415-555-1212 X12", @"415-555-1212, ext. 12", @"415-555-1212 (ext 12)",
        @"123456789012", @"phone: 123456789012", @"441234567890", @"1234567890123", @"12345678901234", @"123456789012345",
        @"http://a.com/b_(c)", @"(http://a.com/b)", @"(see http://a.com/b_(c))", @"http://a.com/b).",
        @"http://a.com/[x]", @"[http://a.com/x]", @"<http://a.com/x>", @"http://a.com/x>y", @"\"http://a.com/x\"",
        @"http://a.com/x'y", @"http://a.com/x, and", @"http://a.com/x!", @"http://a.com/x?", @"http://a.com/x?y=1;",
        @"http://a.com/{x}", @"{http://a.com/x}", @"http://a.com/a_(b)_c", @"http://a.com/a((b)",
        @"http://a.com/b_(c).", @"http://a.com/(", @"http://a.com/)(",
        ];
        NSDataDetector *detector = [NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink | NSTextCheckingTypePhoneNumber error:NULL];
        for (int sentence = 0; sentence < 2; sentence++)
            for (NSString *text in texts) {
                NSString *s = sentence ? [NSString stringWithFormat:@"We had %@ today", text] : text;
                printf("%s |", s.UTF8String);
                for (NSTextCheckingResult *r in [detector matchesInString:s options:0 range:NSMakeRange(0, s.length)])
                    printf(" <%s> %s", [s substringWithRange:r.range].UTF8String, (r.phoneNumber ?: r.URL.absoluteString).UTF8String);
                printf("\n");
            }
        finder();
        others();
    }
    return 0;
}
