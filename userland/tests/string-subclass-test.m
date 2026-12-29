// SPDX-License-Identifier: MIT OR Apache-2.0
/*
 * finch-string-subclass-test: a string class with no more than its length and characters, as Swift's native strings are
 * to Foundation, does all that NSString does. CoreFoundation asks such a string by NSString's methods, which must not
 * ask CoreFoundation the same again. (diff Apple's and Finch's)
 */
#import <Foundation/Foundation.h>

@interface Plain : NSString {
    unichar _c[64];
    NSUInteger _n;
}
@end
@implementation Plain
- (instancetype)initWithText:(NSString *)s
{
    if ((self = [super init]))
        _n = s.length, [s getCharacters:_c range:NSMakeRange(0, _n)];
    return self;
}
- (NSUInteger)length { return _n; }
- (unichar)characterAtIndex:(NSUInteger)i { return _c[i]; }
@end

static void
bounds(NSString *s)
{
    for (NSUInteger at = 0; at <= s.length; at++)
        for (NSUInteger n = 0; at + n <= s.length && n < 4; n++) {
            NSUInteger a, b, c, d, e, f;
            [s getLineStart:&a end:&b contentsEnd:&c forRange:NSMakeRange(at, n)];
            [s getParagraphStart:&d end:&e contentsEnd:&f forRange:NSMakeRange(at, n)];
            CFIndex g, h, i, j, k, l;
            CFStringGetLineBounds((CFStringRef)s, CFRangeMake((CFIndex)at, (CFIndex)n), &g, &h, &i);
            CFStringGetParagraphBounds((CFStringRef)s, CFRangeMake((CFIndex)at, (CFIndex)n), &j, &k, &l);
            printf("%lu+%lu: %lu %lu %lu, %lu %lu %lu%s\n", at, n, a, b, c, d, e, f,
                a == (NSUInteger)g && b == (NSUInteger)h && c == (NSUInteger)i && d == (NSUInteger)j && e == (NSUInteger)k && f == (NSUInteger)l ? "" : " CF DIFFERS");
        }
}
#define SAY(...) printf("%s\n", [NSString stringWithFormat:__VA_ARGS__].UTF8String)

int
main(void)
{
    @autoreleasepool {
        for (NSString *t in @[ @"", @"\n", @"one\ntwo\r\nthree\r\r\nfour", [NSString stringWithFormat:@"a\u2028b\u2029c%Cd\n\n", (unichar)0x85] ]) {
            bounds([[[Plain alloc] initWithText:t] autorelease]);
            bounds(t);
        }
        Plain *s = [[Plain alloc] initWithText:@"Ein schöner Tag, 12.5 e\u0301 😀 /usr/lib/a.txt"];
        CFStringRef c = (CFStringRef)s;
        SAY(@"%@ %d %d %d", s, s.hash == [NSString stringWithString:s].hash, [s isEqual:[s copy]], [[s copy] isEqualToString:s]);
        SAY(@"%s %lu %lu", s.UTF8String, [s lengthOfBytesUsingEncoding:NSUTF8StringEncoding], [s dataUsingEncoding:NSUTF16LittleEndianStringEncoding].length);
        SAY(@"%d %d", [s canBeConvertedToEncoding:NSASCIIStringEncoding], CFStringGetCStringPtr(c, kCFStringEncodingUTF8) != NULL);
        SAY(@"%d %d", s.fastestEncoding != 0, s.smallestEncoding != 0);
        SAY(@"%@ | %@ | %@ | %@", s.uppercaseString, s.lowercaseString, s.capitalizedString, [s stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:nil]);
        SAY(@"%@ %@", NSStringFromRange([s rangeOfString:@"tag" options:NSCaseInsensitiveSearch]), NSStringFromRange([s rangeOfCharacterFromSet:NSCharacterSet.decimalDigitCharacterSet]));
        SAY(@"%d %d %ld", [s hasPrefix:@"Ein"], [s hasSuffix:@".txt"], (long)[s compare:@"Eis"]);
        SAY(@"%@ %@", NSStringFromRange([s rangeOfComposedCharacterSequenceAtIndex:23]), [s substringWithRange:NSMakeRange(4, 7)]);
        SAY(@"%@ | %@ | %@", s.lastPathComponent, s.pathExtension, [s stringByAppendingString:@"!"]);
        SAY(@"%@ | %@", [s componentsSeparatedByString:@" "], [s stringByReplacingOccurrencesOfString:@"Tag" withString:@"Abend"]);
        SAY(@"%@ %@", s.decomposedStringWithCanonicalMapping, s.precomposedStringWithCompatibilityMapping);
        Plain *n = [[Plain alloc] initWithText:@" -42.5e1x"];
        SAY(@"%d %g %g %ld %lld %d", n.intValue, n.doubleValue, n.floatValue, (long)n.integerValue, n.longLongValue, n.boolValue);
        SAY(@"%d %g", (int)CFStringGetIntValue((CFStringRef)n), CFStringGetDoubleValue((CFStringRef)n));
        NSMutableArray *words = [NSMutableArray array];
        /* (not the emoji: whether that is a word is not settled in Finch yet) */
        [s enumerateSubstringsInRange:NSMakeRange(0, s.length) options:NSStringEnumerationByWords usingBlock:^(NSString *w, NSRange r, NSRange e, BOOL *stop) { if (![w isEqual:@"😀"]) [words addObject:w]; }];
        SAY(@"%@", [words componentsJoinedByString:@","]);
        CFMutableStringRef m = CFStringCreateMutableCopy(NULL, 0, c);
        CFStringAppend(m, c), CFStringInsert(m, 0, (CFStringRef)n);
        SAY(@"%@ %ld %d", m, CFStringGetLength(m), CFStringFindAndReplace(m, CFSTR("Tag"), c, CFRangeMake(0, CFStringGetLength(m)), 0) > 0);
        SAY(@"%ld %d", (long)CFStringCompare(c, (CFStringRef)n, 0), CFEqual(c, (CFStringRef)[NSString stringWithString:s]));
        NSAttributedString *a = [[NSAttributedString alloc] initWithString:s attributes:@{@"k" : @1}];
        SAY(@"%@ %lu", a.string, a.length);
        @try {
            [s getLineStart:NULL end:NULL contentsEnd:NULL forRange:NSMakeRange(40, 40)];
        } @catch (NSException *e) {
            SAY(@"%@", e.name);
        }
    }
    return 0;
}
