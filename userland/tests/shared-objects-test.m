/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-shared-objects-test: objects that threads may share, each used for the first time by eight threads at once.
 * What each thread is told must be right every time.
 *   finch-shared-objects-test [the name of one check]
 */
#import <AppKit/AppKit.h>
#import <CoreText/CoreText.h>
#include <sched.h>
#include <stdatomic.h>

#define THREADS 8
#define ROUNDS 300

static const char *only; /* one check, by name, if the program is told */

static void
check(const char *name, NSArray *(^make)(void), BOOL (^use)(NSArray *, int))
{
    if (only && strcmp(only, name))
        return;
    __block _Atomic int right = 0;
    for (int r = 0; r < ROUNDS; r++) {
        @autoreleasepool {
            NSArray *shared = make();
            dispatch_group_t all = dispatch_group_create();
            __block _Atomic int ready = 0;
            for (int t = 0; t < THREADS; t++) {
                dispatch_group_enter(all);
                [NSThread detachNewThreadWithBlock:^{
                  @autoreleasepool {
                      ready++;
                      while (ready < THREADS)
                          sched_yield();
                      if (use(shared, t))
                          right++;
                  }
                  dispatch_group_leave(all);
                }];
            }
            dispatch_group_wait(all, DISPATCH_TIME_FOREVER);
        }
    }
    printf("%s: %d of %d right\n", name, right, THREADS * ROUNDS);
}

/* The same, each of the eight asking something else of the object, and what it's told compared with what one thread is told
   that has such an object to itself. */
static void
compare(const char *name, NSArray *(^make)(void), NSString *(^ask)(NSArray *, int))
{
    if (only && strcmp(only, name))
        return;
    NSMutableArray<NSString *> *alone = [NSMutableArray array];
    for (int t = 0; t < THREADS; t++) {
        NSString *told = ask(make(), t);
        if (!told.length || [told containsString:@"(null)"])
            printf("%s: question %d has no answer\n", name, t);
        [alone addObject:told ?: @""];
    }
    check(name, make, ^BOOL(NSArray *shared, int t) {
      for (int i = 0; i < 4; i++)
          if (![ask(shared, (t + i) % THREADS) isEqual:alone[(NSUInteger)(t + i) % THREADS]])
              return NO;
      return YES;
    });
}

#define S(...) [NSString stringWithFormat:__VA_ARGS__]
#define CF(object) ((__bridge void *)(object))

static void
formatters(NSLocale *us, NSTimeZone *gmt)
{
    compare("CFDateFormatter", ^{
      CFDateFormatterRef f = CFDateFormatterCreate(NULL, (__bridge CFLocaleRef)us, kCFDateFormatterFullStyle, kCFDateFormatterMediumStyle);
      CFDateFormatterSetProperty(f, kCFDateFormatterTimeZone, (__bridge CFTypeRef)gmt);
      return @[ CFBridgingRelease(f) ];
    }, ^(NSArray *a, int t) {
      CFDateFormatterRef f = CF(a[0]);
      NSString *said = CFBridgingRelease(CFDateFormatterCreateStringWithAbsoluteTime(NULL, f, 8e8 + t * 1e7));
      CFAbsoluteTime at = 0;
      CFDateFormatterGetAbsoluteTimeFromString(f, (__bridge CFStringRef)said, NULL, &at);
      return S(@"%@ %.0f", said, at);
    });
    compare("CFNumberFormatter", ^{
      return @[ CFBridgingRelease(CFNumberFormatterCreate(NULL, (__bridge CFLocaleRef)us, kCFNumberFormatterDecimalStyle)) ];
    }, ^(NSArray *a, int t) {
      /* (only text from numbers: macOS ends the program when threads read numbers with one of these) */
      return (NSString *)CFBridgingRelease(CFNumberFormatterCreateStringWithNumber(NULL, CF(a[0]), (__bridge CFNumberRef) @(1234.5 * (t + 1))));
    });
    compare("sizes in bytes", ^{ return @[ [NSByteCountFormatter new] ]; }, ^(NSArray *a, int t) { return [a[0] stringFromByteCount:123456LL << (t * 4)]; });
    compare("relative dates", ^{
      NSRelativeDateTimeFormatter *f = [NSRelativeDateTimeFormatter new];
      f.locale = us;
      return @[ f ];
    }, ^(NSArray *a, int t) { return [a[0] localizedStringFromTimeInterval:(t - 3) * 4000.0 - 1]; });
    compare("lengths of time", ^{
      NSDateComponentsFormatter *f = [NSDateComponentsFormatter new];
      f.unitsStyle = NSDateComponentsFormatterUnitsStyleFull;
      return @[ f ];
    }, ^(NSArray *a, int t) { return [a[0] stringFromTimeInterval:3700.0 * (t + 1)]; });
    compare("lists", ^{
      NSListFormatter *f = [NSListFormatter new];
      f.locale = us;
      return @[ f ];
    }, ^(NSArray *a, int t) { return [a[0] stringFromItems:[@[ @"a", @"b", @"c", @"d", @"e", @"f", @"g", @"h", @"i" ] subarrayWithRange:NSMakeRange(0, (NSUInteger)t + 1)]]; });
    compare("measurements", ^{
      NSMeasurementFormatter *f = [NSMeasurementFormatter new];
      f.locale = us;
      return @[ f ];
    }, ^(NSArray *a, int t) { return [a[0] stringFromMeasurement:[[NSMeasurement alloc] initWithDoubleValue:12.5 * (t + 1) unit:NSUnitLength.kilometers]]; });
    compare("names of people", ^{ return @[ [NSPersonNameComponentsFormatter new] ]; }, ^(NSArray *a, int t) {
      NSPersonNameComponents *n = [NSPersonNameComponents new];
      n.givenName = S(@"Ada%d", t);
      n.familyName = @"Lovelace";
      return [a[0] stringFromPersonNameComponents:n];
    });
}

static void
places(void)
{
    compare("locales", ^{ return @[ [NSLocale localeWithLocaleIdentifier:@"de_CH"] ]; }, ^(NSArray *a, int t) {
      NSLocale *l = a[0];
      return S(@"%@ %@ %@ %@ %@", l.decimalSeparator, l.currencyCode, [l displayNameForKey:NSLocaleIdentifier value:@[ @"en", @"fr", @"it", @"ja", @"de", @"sv", @"ko", @"es" ][(NSUInteger)t]],
               [l objectForKey:@[ NSLocaleQuotationBeginDelimiterKey, NSLocaleGroupingSeparator, NSLocaleMeasurementSystem, NSLocaleCurrencySymbol ][(NSUInteger)t % 4]],
               [CFBridgingRelease(CFLocaleCopyDisplayNameForPropertyValue(CF(l), kCFLocaleCountryCode, CFSTR("FR"))) description]);
    });
    compare("time zones", ^{ return @[ [[NSTimeZone alloc] initWithName:@"America/New_York"] ]; }, ^(NSArray *a, int t) {
      NSDate *d = [NSDate dateWithTimeIntervalSince1970:1801476000 + t * 5e6];
      NSTimeZone *z = a[0];
      return S(@"%ld %@ %d %.0f %@", (long)[z secondsFromGMTForDate:d], [z abbreviationForDate:d], [z isDaylightSavingTimeForDate:d],
               [z nextDaylightSavingTimeTransitionAfterDate:d].timeIntervalSince1970, [z localizedName:NSTimeZoneNameStyleStandard locale:[NSLocale localeWithLocaleIdentifier:@"en_US"]]);
    });
}

static void
texts(void)
{
    NSArray<NSString *> *words = @[ @"call +1 212 555 0123 now", @"see https://a.example/x and b", @"mail a@b.example today", @"1 Infinite Loop, Cupertino, CA 95014", @"two https://c.example/ https://d.example/", @"nothing", @"on 12 May 2027 at 10:00", @"(415) 555-0100" ];
    compare("regular expressions, by question", ^{ return @[ [NSRegularExpression regularExpressionWithPattern:@"([a-z]+)\\W+(\\w+)" options:NSRegularExpressionCaseInsensitive error:NULL] ]; }, ^(NSArray *a, int t) {
      NSString *w = words[(NSUInteger)t];
      return S(@"%lu %@", [a[0] numberOfMatchesInString:w options:0 range:NSMakeRange(0, w.length)], [a[0] stringByReplacingMatchesInString:w options:0 range:NSMakeRange(0, w.length) withTemplate:@"$2-$1"]);
    });
    compare("data detectors", ^{ return @[ [NSDataDetector dataDetectorWithTypes:NSTextCheckingTypeLink | NSTextCheckingTypePhoneNumber error:NULL] ]; }, ^(NSArray *a, int t) {
      NSString *w = words[(NSUInteger)t];
      NSMutableString *all = [NSMutableString stringWithString:@"found"];
      for (NSTextCheckingResult *r in [a[0] matchesInString:w options:0 range:NSMakeRange(0, w.length)])
          [all appendFormat:@" %@ %@", NSStringFromRange(r.range), r.URL ?: r.phoneNumber];
      return all;
    });
    compare("JSON", ^{ return @[ @{@"a" : @[ @1, @2.5, @"x\u00e9", NSNull.null ], @"b" : @{@"c" : @YES}} ]; }, ^(NSArray *a, int t) {
      NSData *d = [NSJSONSerialization dataWithJSONObject:@[ a[0], @(t) ] options:NSJSONWritingSortedKeys error:NULL];
      return S(@"%@ %d", [[NSString alloc] initWithData:d encoding:NSUTF8StringEncoding], [[NSJSONSerialization JSONObjectWithData:d options:0 error:NULL][0] isEqual:a[0]]);
    });
    compare("strings", ^{ return @[ [@"Stra\u00dfe \u01c4 na\u00efve \U0001F469\u200D\U0001F680 " stringByAppendingString:@"end"] ]; }, ^(NSArray *a, int t) {
      NSString *s = a[0];
      return S(@"%@ %@ %lu %@ %@", s.uppercaseString, s.decomposedStringWithCanonicalMapping, s.hash, NSStringFromRange([s rangeOfComposedCharacterSequenceAtIndex:(NSUInteger)t + 13]),
               [s stringByFoldingWithOptions:NSDiacriticInsensitiveSearch locale:nil]);
    });
}

static void
stores(void)
{
    check("caches", ^{ return @[ [NSCache new] ]; }, ^BOOL(NSArray *a, int t) {
      BOOL right = YES;
      for (int i = 0; i < 50; i++) {
          [a[0] setObject:@(t * 100 + i) forKey:S(@"%d.%d", t, i)];
          [a[0] setObject:@"same" forKey:@"all"];
          right &= [[a[0] objectForKey:S(@"%d.%d", t, i)] isEqual:@(t * 100 + i)] && [[a[0] objectForKey:@"all"] isEqual:@"same"];
          if (i % 5 == 0)
              [a[0] removeObjectForKey:S(@"%d.%d", t, i)];
          right &= ([a[0] objectForKey:S(@"%d.%d", t, i)] == nil) == (i % 5 == 0);
      }
      return right;
    });
    /* (only what is kept in memory: nothing goes to a file) */
    check("defaults", ^{ return @[ [NSUserDefaults new] ]; }, ^BOOL(NSArray *a, int t) {
      NSString *domain = S(@"shared-objects-test.%d", t);
      BOOL right = YES;
      for (int i = 0; i < 10; i++) {
          [a[0] setVolatileDomain:@{@"n" : @(i)} forName:domain];
          [a[0] registerDefaults:@{S(@"shared-objects-test.key.%d", t) : @(i)}];
          right &= [[a[0] volatileDomainForName:domain] isEqual:@{@"n" : @(i)}] && [a[0] integerForKey:S(@"shared-objects-test.key.%d", t)] == i;
          [a[0] removeVolatileDomainForName:domain];
      }
      return right;
    });
    check("notification centers", ^{ return @[ [NSNotificationCenter new] ]; }, ^BOOL(NSArray *a, int t) {
      __block int own = 0;
      __block _Atomic int any = 0;
      for (int i = 0; i < 10; i++) {
          id one = [a[0] addObserverForName:S(@"%d", t) object:nil queue:nil usingBlock:^(NSNotification *n) { own++; }];
          id all = [a[0] addObserverForName:nil object:nil queue:nil usingBlock:^(NSNotification *n) { any++; }];
          [a[0] postNotificationName:S(@"%d", t) object:nil];
          [a[0] removeObserver:one];
          [a[0] postNotificationName:S(@"%d", t) object:nil];
          [a[0] removeObserver:all];
      }
      return own == 10 && any >= 20;
    });
}

static void
drawing(void)
{
    compare("paragraph styles", ^{
      NSMutableParagraphStyle *p = [NSMutableParagraphStyle new];
      p.firstLineHeadIndent = 12;
      p.tabStops = @[ [[NSTextTab alloc] initWithTextAlignment:NSTextAlignmentRight location:40 options:@{}] ];
      return @[ [p copy] ];
    }, ^(NSArray *a, int t) {
      NSMutableParagraphStyle *m = [a[0] mutableCopy];
      m.lineSpacing = t;
      return S(@"%g %g %lu %d %d", [a[0] firstLineHeadIndent], m.lineSpacing, [a[0] tabStops].count, [m isEqual:a[0]], [[a[0] copy] isEqual:a[0]]);
    });
    NSString * (^font)(NSArray *, int) = ^(NSArray *a, int t) {
      CTFontRef f = CF(a[0]);
      UniChar c[3] = {(UniChar)('A' + t), (UniChar)(0xe0 + t), (UniChar)('0' + t)};
      CGGlyph g[3] = {0};
      CGSize advance[3];
      CTFontGetGlyphsForCharacters(f, c, g, 3);
      double wide = CTFontGetAdvancesForGlyphs(f, kCTFontOrientationHorizontal, g, advance, 3);
      CGRect box = CTFontGetBoundingRectsForGlyphs(f, kCTFontOrientationHorizontal, g, NULL, 3);
      CGPathRef path = CTFontCreatePathForGlyph(f, g[0], NULL);
      CGRect drawn = path ? CGPathGetBoundingBox(path) : CGRectNull;
      CGPathRelease(path);
      CTFontRef bold = CTFontCreateCopyWithSymbolicTraits(f, 0, NULL, kCTFontTraitBold, kCTFontTraitBold);
      CTFontRef other = CTFontCreateForString(f, CFSTR("\u65e5"), CFRangeMake(0, 1));
      NSString *all = S(@"%d %d %d %.3f %@ %@ %@ %@ %.3f %lu %@", g[0], g[1], g[2], wide, NSStringFromRect(box), NSStringFromRect(drawn), CFBridgingRelease(CTFontCopyPostScriptName(f)),
                        bold ? CFBridgingRelease(CTFontCopyPostScriptName(bold)) : @"none", CTFontGetAscent(f), [CFBridgingRelease(CTFontCopyAvailableTables(f, 0)) count],
                        CFBridgingRelease(CTFontCopyPostScriptName(other)));
      if (bold)
          CFRelease(bold);
      CFRelease(other);
      return all;
    };
    compare("CTFont", ^{ return @[ CFBridgingRelease(CTFontCreateWithName(CFSTR("Helvetica"), 13, NULL)) ]; }, font);
    compare("CTFont for the user interface", ^{ return @[ CFBridgingRelease(CTFontCreateUIFontForLanguage(kCTFontUIFontSystem, 13, NULL)) ]; }, font);
    compare("NSFont", ^{ return @[ [NSFont fontWithName:@"Times New Roman" size:17] ]; }, ^(NSArray *a, int t) {
      NSFont *f = a[0];
      NSString *w = [@"The quick brown fox" substringToIndex:(NSUInteger)t + 5];
      return S(@"%@ %.3f %.3f %@ %@", f.fontName, f.ascender, f.xHeight, NSStringFromSize([w sizeWithAttributes:@{NSFontAttributeName : f}]), [NSFontManager.sharedFontManager convertFont:f toHaveTrait:NSItalicFontMask].fontName);
    });
    compare("CGFont", ^{
      CGFontRef f = CGFontCreateWithFontName(CFSTR("Helvetica"));
      return @[ CFBridgingRelease(f) ];
    }, ^(NSArray *a, int t) {
      CGFontRef f = CF(a[0]);
      CGGlyph g[2] = {(CGGlyph)(t + 30), (CGGlyph)(t + 60)};
      int wide[2] = {0};
      CGRect box[2];
      CGFontGetGlyphAdvances(f, g, 2, wide);
      CGFontGetGlyphBBoxes(f, g, 2, box);
      return S(@"%d %d %@ %@ %zu %@", wide[0], wide[1], NSStringFromRect(box[0]), CFBridgingRelease(CGFontCopyPostScriptName(f)), CGFontGetNumberOfGlyphs(f), CFBridgingRelease(CGFontCopyGlyphNameForGlyph(f, g[0])));
    });
    compare("CGColorSpace", ^{
      CGColorSpaceRef from = CGColorSpaceCreateWithName(kCGColorSpaceDisplayP3), to = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
      return @[ CFBridgingRelease(from), CFBridgingRelease(to) ];
    }, ^(NSArray *a, int t) {
      CGColorRef c = CGColorCreate(CF(a[0]), (CGFloat[]){t / 8.0, .5, 1 - t / 8.0, 1});
      CGColorRef d = CGColorCreateCopyByMatchingToColorSpace(CF(a[1]), kCGRenderingIntentDefault, c, NULL);
      const CGFloat *v = CGColorGetComponents(d);
      NSString *all = S(@"%.4f %.4f %.4f %zu %lu %@", v[0], v[1], v[2], CGColorSpaceGetNumberOfComponents(CF(a[0])), [CFBridgingRelease(CGColorSpaceCopyICCData(CF(a[0]))) length],
                        CFBridgingRelease(CGColorSpaceCopyName(CF(a[0]))));
      CGColorRelease(c);
      CGColorRelease(d);
      return all;
    });
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        only = argc > 1 ? argv[1] : NULL;
        setvbuf(stdout, NULL, _IOLBF, 0);
        printf("Foundation: %s\n", [NSBundle bundleForClass:NSURLSession.class].bundlePath.UTF8String);
        NSLocale *posix = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"], *us = [NSLocale localeWithLocaleIdentifier:@"en_US"];
        NSTimeZone *gmt = [NSTimeZone timeZoneWithName:@"GMT"];
        NSDate *when = [NSDate dateWithTimeIntervalSince1970:1801476000];
        NSString *text = @"Mon, 01 Feb 2027 10:00:00 GMT";
        NSArray * (^dates)(void) = ^{
          NSDateFormatter *d = [NSDateFormatter new];
          d.locale = posix;
          d.timeZone = gmt;
          d.dateFormat = @"EEE, dd MMM yyyy HH:mm:ss zzz";
          return @[ d ];
        };
        check("dates", dates, ^BOOL(NSArray *a, int t) {
          return t % 2 ? [[a[0] dateFromString:text] isEqual:when] : [[a[0] stringFromDate:when] isEqual:text];
        });
        check("dates, changed meanwhile", dates, ^BOOL(NSArray *a, int t) {
          if (t < 2) {
              [a[0] setTimeZone:gmt];
              [a[0] setLocale:posix];
              return YES;
          }
          return t % 2 ? [[a[0] dateFromString:text] isEqual:when] : [[a[0] stringFromDate:when] isEqual:text];
        });
        NSArray * (^numbers)(void) = ^{
          NSNumberFormatter *n = [NSNumberFormatter new];
          n.locale = us;
          n.numberStyle = NSNumberFormatterDecimalStyle;
          n.minimumFractionDigits = 2;
          return @[ n ];
        };
        check("numbers", numbers, ^BOOL(NSArray *a, int t) {
          return t % 2 ? [[a[0] numberFromString:@"12,345.50"] isEqual:@12345.5] : [[a[0] stringFromNumber:@12345.5] isEqual:@"12,345.50"];
        });
        check("ISO 8601", ^{ return @[ [NSISO8601DateFormatter new] ]; }, ^BOOL(NSArray *a, int t) {
          return t % 2 ? [[a[0] dateFromString:@"2027-02-01T10:00:00Z"] isEqual:when] : [[a[0] stringFromDate:when] isEqual:@"2027-02-01T10:00:00Z"];
        });
        check("calendars", ^{
          NSCalendar *c = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
          c.timeZone = gmt;
          return @[ c ];
        }, ^BOOL(NSArray *a, int t) {
          NSDateComponents *c = [a[0] components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay | NSCalendarUnitHour fromDate:when];
          return c.year == 2027 && c.month == 2 && c.day == 1 && c.hour == 10 && [[a[0] dateFromComponents:c] isEqual:when];
        });
        check("calendars, changed meanwhile", ^{
          NSCalendar *c = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
          c.timeZone = gmt;
          return @[ c ];
        }, ^BOOL(NSArray *a, int t) {
          if (t < 2) {
              [a[0] setTimeZone:gmt];
              [a[0] setFirstWeekday:(NSUInteger)t + 1];
              return YES;
          }
          NSDateComponents *c = [a[0] components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay | NSCalendarUnitHour fromDate:when];
          return c.year == 2027 && c.month == 2 && c.day == 1 && c.hour == 10 && [[a[0] dateFromComponents:c] isEqual:when];
        });
        check("regular expressions", ^{ return @[ [NSRegularExpression regularExpressionWithPattern:@"(\\d+) (\\w+)" options:0 error:NULL] ]; }, ^BOOL(NSArray *a, int t) {
          return NSEqualRanges([a[0] firstMatchInString:text options:0 range:NSMakeRange(0, text.length)].range, NSMakeRange(5, 6));
        });
        NSURL *url = [NSURL URLWithString:@"https://a.example/"];
        NSArray<NSString *> *written = @[ @"Mon, 01 Feb 2027 10:00:00 GMT", @"Mon, 01-Feb-2027 10:00:00 GMT", @"Monday, 01-Feb-27 10:00:00 GMT", @"Mon Feb 1 10:00:00 2027" ];
        check("cookies", ^{ return @[]; }, ^BOOL(NSArray *a, int t) {
          NSString *line = [@"a=b; expires=" stringByAppendingString:written[(NSUInteger)t % 4]];
          return [[NSHTTPCookie cookiesWithResponseHeaderFields:@{@"Set-Cookie" : line} forURL:url].firstObject.expiresDate isEqual:when];
        });
        formatters(us, gmt);
        places();
        texts();
        stores();
        drawing();
    }
    return 0;
}
