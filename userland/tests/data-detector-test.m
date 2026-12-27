/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* NSDataDetector: which phone numbers and links it takes out of text, and how much of them,
   each alone and in a sentence. */
#import <Foundation/Foundation.h>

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
    }
    return 0;
}
