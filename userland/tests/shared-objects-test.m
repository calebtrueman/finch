/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-shared-objects-test: objects that threads may share, each used for the first time by eight threads at once.
 * What each thread is told must be right every time.
 */
#import <Foundation/Foundation.h>
#include <sched.h>
#include <stdatomic.h>

#define THREADS 8
#define ROUNDS 300

static void
check(const char *name, NSArray *(^make)(void), BOOL (^use)(NSArray *, int))
{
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

int
main(void)
{
    @autoreleasepool {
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
    }
    return 0;
}
