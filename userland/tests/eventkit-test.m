/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-eventkit-test: EventKit without anybody's calendars, run against Apple's and Finch's to
 * compare (tools/host-tests.sh): recurrence rules and the dates that they make (chosen ones and
 * thousands at random), alarms, places, events, reminders and calendars that aren't saved, what a
 * store says to a program without access, and predicates.
 *
 * It never asks for access, and stops if this program was ever given it.
 */
#import <CoreLocation/CoreLocation.h>
#import <EventKit/EventKit.h>
#include <dlfcn.h>

#define TRY(what, ...) do { @try { __VA_ARGS__; } @catch (NSException *e) { out(@"%s: %@ %@", what, e.name, e.reason); } } while (0)

static void
out(NSString *format, ...)
{
    va_list ap;
    va_start(ap, format);
    NSString *s = [[NSString alloc] initWithFormat:format arguments:ap];
    va_end(ap);
    /* (addresses and identifiers differ from run to run) */
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:@"0x[0-9a-f]+|[0-9A-F]{8}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{4}-[0-9A-F]{12}" options:0 error:NULL];
    printf("%s\n", [re stringByReplacingMatchesInString:s options:0 range:NSMakeRange(0, s.length) withTemplate:@"#"].UTF8String);
}

static NSString *text(NSError *e) { return e ? [NSString stringWithFormat:@"%@ %ld %@", e.domain, (long)e.code, e.userInfo[NSLocalizedDescriptionKey]] : @"no error"; }
static NSDate *at(double t) { return [NSDate dateWithTimeIntervalSinceReferenceDate:t]; }

/* --- the dates of a rule --- */

/* (what fetches use; there is no other way to them without a saved event) */
@interface NSObject (Occurrences)
- (NSArray *)copyOccurrenceDatesWithEKEvent:(EKEvent *)event recurrenceRule:(EKRecurrenceRule *)rule startDate:(NSDate *)start endDate:(NSDate *)end
                                   timeZone:(NSTimeZone *)zone limit:(long long)limit NS_RETURNS_RETAINED;
@end

static NSDateFormatter *
formatter(NSString *format, NSTimeZone *zone)
{
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.timeZone = zone;
    f.dateFormat = format;
    return f;
}
static NSDate *date(NSString *s, NSTimeZone *zone) { return [formatter(s.length > 8 ? @"yyyyMMdd'T'HHmmss" : @"yyyyMMdd", zone) dateFromString:s]; }

static NSArray *
numbers(NSString *list)
{
    if (!list) return nil;
    NSMutableArray *a = [NSMutableArray array];
    for (NSString *n in [list componentsSeparatedByString:@","]) [a addObject:@(n.integerValue)];
    return a;
}

/* A rule from its RFC 5545 text. */
static EKRecurrenceRule *
parsed(NSString *s)
{
    NSMutableDictionary<NSString *, NSString *> *d = [NSMutableDictionary dictionary];
    for (NSString *part in [s componentsSeparatedByString:@";"]) {
        NSArray *pair = [part componentsSeparatedByString:@"="];
        d[pair[0]] = pair[1];
    }
    NSMutableArray *days = d[@"BYDAY"] ? [NSMutableArray array] : nil;
    for (NSString *day in [d[@"BYDAY"] componentsSeparatedByString:@","]) {
        NSUInteger n = [@[ @"SU", @"MO", @"TU", @"WE", @"TH", @"FR", @"SA" ] indexOfObject:[day substringFromIndex:day.length - 2]];
        [days addObject:[EKRecurrenceDayOfWeek dayOfWeek:(EKWeekday)(n + 1) weekNumber:day.integerValue]];
    }
    EKRecurrenceEnd *end = d[@"COUNT"] ? [EKRecurrenceEnd recurrenceEndWithOccurrenceCount:(NSUInteger)d[@"COUNT"].integerValue]
        : d[@"UNTIL"] ? [EKRecurrenceEnd recurrenceEndWithEndDate:date(d[@"UNTIL"], [NSTimeZone timeZoneForSecondsFromGMT:0])] : nil;
    return [[EKRecurrenceRule alloc] initRecurrenceWithFrequency:(EKRecurrenceFrequency)[@[ @"DAILY", @"WEEKLY", @"MONTHLY", @"YEARLY" ] indexOfObject:d[@"FREQ"]]
        interval:MAX(d[@"INTERVAL"].integerValue, 1) daysOfTheWeek:days daysOfTheMonth:numbers(d[@"BYMONTHDAY"]) monthsOfTheYear:numbers(d[@"BYMONTH"])
        weeksOfTheYear:numbers(d[@"BYWEEKNO"]) daysOfTheYear:numbers(d[@"BYYEARDAY"]) setPositions:numbers(d[@"BYSETPOS"]) end:end];
}

static void
occurrences(EKEventStore *store, NSString *start, NSString *rule, NSString *from, NSString *to, NSString *zoneName, BOOL allDay)
{
    NSTimeZone *zone = [NSTimeZone timeZoneWithName:zoneName];
    EKEvent *event = [EKEvent eventWithEventStore:store];
    event.timeZone = zone;
    event.startDate = date(start, zone);
    event.endDate = [event.startDate dateByAddingTimeInterval:3600];
    if (allDay) event.allDay = YES;
    EKRecurrenceRule *r = parsed(rule);
    event.recurrenceRules = @[ r ]; /* (a rule of no event's skips months that are too short) */
    NSArray *dates = [[[NSClassFromString(@"EKRecurrenceGenerator") alloc] init] copyOccurrenceDatesWithEKEvent:event recurrenceRule:r startDate:date(from, zone)
                                                                                                       endDate:date(to, zone) timeZone:zone limit:30];
    NSDateFormatter *day = formatter(@"yyMMdd", zone), *time = formatter(@"HHmmss", zone);
    NSString *usual = [time stringFromDate:event.startDate];
    NSMutableArray *texts = [NSMutableArray array];
    for (NSDate *d in dates) {
        NSString *t = [time stringFromDate:d];
        [texts addObject:[t isEqual:usual] ? [day stringFromDate:d] : [NSString stringWithFormat:@"%@T%@", [day stringFromDate:d], t]];
    }
    out(@"%@ %@ %@%@ [%@-%@]: %@", start, rule, zoneName, allDay ? @" all day" : @"", from, to, [texts componentsJoinedByString:@" "]);
}

static void
chosen(EKEventStore *s)
{
    for (NSString *r in @[
        @"FREQ=DAILY", @"FREQ=DAILY;INTERVAL=3;COUNT=5", @"FREQ=DAILY;UNTIL=20260106T100000", @"FREQ=DAILY;UNTIL=20260106T095959",
        @"FREQ=DAILY;BYMONTH=2", @"FREQ=DAILY;BYDAY=MO,FR", @"FREQ=DAILY;BYMONTHDAY=1,-1", @"FREQ=DAILY;INTERVAL=2;BYDAY=TU;COUNT=3",
        @"FREQ=DAILY;BYSETPOS=1", @"FREQ=DAILY;BYYEARDAY=10", @"FREQ=WEEKLY", @"FREQ=WEEKLY;INTERVAL=2;BYDAY=MO,WE,SU",
        @"FREQ=WEEKLY;BYDAY=SU,TU;COUNT=4", @"FREQ=WEEKLY;INTERVAL=2;BYDAY=TU,SU", @"FREQ=WEEKLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1",
        @"FREQ=WEEKLY;BYMONTH=3", @"FREQ=WEEKLY;BYDAY=2TU", @"FREQ=WEEKLY;BYMONTHDAY=13;BYDAY=FR", @"FREQ=MONTHLY", @"FREQ=MONTHLY;INTERVAL=2",
        @"FREQ=MONTHLY;BYDAY=2TU", @"FREQ=MONTHLY;BYDAY=-1FR", @"FREQ=MONTHLY;BYDAY=TU", @"FREQ=MONTHLY;BYDAY=5MO", @"FREQ=MONTHLY;BYMONTHDAY=31",
        @"FREQ=MONTHLY;BYMONTHDAY=-1", @"FREQ=MONTHLY;BYMONTHDAY=1,15,-3", @"FREQ=MONTHLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1",
        @"FREQ=MONTHLY;BYDAY=SU,MO,TU,WE,TH,FR,SA;BYSETPOS=2,-2", @"FREQ=MONTHLY;BYMONTHDAY=13;BYDAY=FR", @"FREQ=MONTHLY;BYDAY=1MO,3WE",
        @"FREQ=MONTHLY;BYMONTH=6,7;BYMONTHDAY=4", @"FREQ=MONTHLY;BYSETPOS=1", @"FREQ=MONTHLY;COUNT=3;BYMONTHDAY=30", @"FREQ=YEARLY",
        @"FREQ=YEARLY;INTERVAL=2;COUNT=4", @"FREQ=YEARLY;BYMONTH=1,6,12", @"FREQ=YEARLY;BYMONTH=11;BYDAY=4TH", @"FREQ=YEARLY;BYDAY=20MO",
        @"FREQ=YEARLY;BYDAY=-1SU", @"FREQ=YEARLY;BYDAY=MO;BYMONTH=3", @"FREQ=YEARLY;BYWEEKNO=20", @"FREQ=YEARLY;BYWEEKNO=20;BYDAY=MO",
        @"FREQ=YEARLY;BYWEEKNO=1,53", @"FREQ=YEARLY;BYWEEKNO=-1", @"FREQ=YEARLY;BYYEARDAY=1,100,-1", @"FREQ=YEARLY;BYMONTHDAY=13",
        @"FREQ=YEARLY;BYMONTHDAY=13;BYDAY=FR", @"FREQ=YEARLY;BYMONTH=2;BYMONTHDAY=29", @"FREQ=YEARLY;BYMONTH=9;BYDAY=TU,WE,TH;BYSETPOS=2",
        @"FREQ=YEARLY;BYDAY=MO", @"FREQ=YEARLY;BYDAY=MO,TU,WE,TH,FR;BYSETPOS=-1", @"FREQ=YEARLY;BYMONTH=3;BYDAY=-1SU"
    ]) occurrences(s, @"20260106T100000", r, @"20250101", @"20320101", @"GMT", NO);
    for (NSString *r in @[ @"FREQ=MONTHLY", @"FREQ=MONTHLY;COUNT=4", @"FREQ=YEARLY", @"FREQ=MONTHLY;INTERVAL=2" ]) occurrences(s, @"20240131T100000", r, @"20240101", @"20280101", @"GMT", NO);
    for (NSString *r in @[ @"FREQ=YEARLY", @"FREQ=YEARLY;INTERVAL=4", @"FREQ=MONTHLY", @"FREQ=YEARLY;BYMONTH=2", @"FREQ=MONTHLY;BYMONTH=2,3" ]) occurrences(s, @"20240229T100000", r, @"20240101", @"20340101", @"GMT", NO);
    /* over the changes of the clocks */
    occurrences(s, @"20260327T023000", @"FREQ=DAILY", @"20260327", @"20260401", @"Europe/Paris", NO);
    occurrences(s, @"20261023T023000", @"FREQ=DAILY", @"20261023", @"20261028", @"Europe/Paris", NO);
    occurrences(s, @"20260327T233000", @"FREQ=DAILY", @"20260327", @"20260401", @"America/New_York", NO);
    occurrences(s, @"20260320T233000", @"FREQ=WEEKLY", @"20260320", @"20260420", @"Europe/Paris", NO);
    occurrences(s, @"20260106", @"FREQ=DAILY;UNTIL=20260109", @"20260101", @"20260201", @"Europe/Paris", YES);
    /* a range takes in what is under way */
    for (NSString *f in @[ @"20260106", @"20260107", @"20260110", @"20270101" ]) occurrences(s, @"20260106T100000", @"FREQ=DAILY;COUNT=6", f, @"20280101", @"GMT", NO);
    occurrences(s, @"20260106T100000", @"FREQ=DAILY", @"20260108T100000", @"20260110T100000", @"GMT", NO);
    occurrences(s, @"20260106T100000", @"FREQ=DAILY", @"20260108T103000", @"20260110T100001", @"GMT", NO);
    occurrences(s, @"20260106T230000", @"FREQ=DAILY", @"20260108", @"20260110", @"GMT", NO);
}

static uint32_t seed = 1;
static uint32_t roll(uint32_t n) { seed = seed * 1664525 + 1013904223; return (seed >> 16) % n; }

static NSString *
some(NSString *list, uint32_t most)
{
    NSArray *all = [list componentsSeparatedByString:@" "];
    NSMutableOrderedSet *r = [NSMutableOrderedSet orderedSet];
    for (uint32_t n = 1 + roll(most); n; n--) [r addObject:all[roll((uint32_t)all.count)]];
    return [r.array componentsJoinedByString:@","];
}

/* Rules at random. Left out is where macOS's answer isn't the rule's: set positions with a count or in
 * a few months, a monthly rule for a single month, and the weeks after an hour that a day left out. */
static void
random_rules(EKEventStore *store)
{
    for (int n = 0; n < 3000; n++) @autoreleasepool {
        uint32_t f = (uint32_t[]){ 0, 1, 2, 2, 3, 3 }[roll(6)];
        NSMutableString *r = [NSMutableString stringWithFormat:@"FREQ=%@;INTERVAL=%u", @[ @"DAILY", @"WEEKLY", @"MONTHLY", @"YEARLY" ][f], 1 + roll(4)];
        if (!roll(3)) [r appendFormat:@";BYMONTH=%@", f == 2 ? @[ @"2,6", @"1,3,9", @"11,12", @"6,7,8,9" ][roll(4)] : some(@"1 2 3 6 9 11 12", 3)];
        if (!roll(3)) [r appendFormat:@";BYMONTHDAY=%@", some(@"1 2 13 15 28 29 30 31 -1 -2 -30", 3)];
        if (f == 3 && !roll(5)) [r appendFormat:@";BYYEARDAY=%@", some(@"1 60 100 200 365 366 -1 -100", 3)];
        if (roll(2)) {
            BOOL counted = f >= 2 && roll(2);
            NSMutableArray *days = [NSMutableArray array];
            for (NSString *day in [some(@"MO TU WE TH FR SA SU", 3) componentsSeparatedByString:@","]) [days addObject:counted ? [some(@"1 2 3 4 5 -1 -2", 1) stringByAppendingString:day] : day];
            [r appendFormat:@";BYDAY=%@", [days componentsJoinedByString:@","]];
        }
        uint32_t end = roll(4);
        if (end == 0) [r appendFormat:@";COUNT=%u", 1 + roll(12)];
        if (end == 1) [r appendFormat:@";UNTIL=20%02u%02u%02uT120000", 25 + roll(6), 1 + roll(12), 1 + roll(28)];
        NSString *start = [NSString stringWithFormat:@"202%u%02u%02uT%02u3000", 4 + roll(2), 1 + roll(12), 1 + roll(28), 4 + roll(20)];
        if (!roll(4)) start = @[ @"20240229T093000", @"20240131T093000", @"20241231T230000", @"20250831T010000" ][roll(4)];
        uint32_t year = 24 + roll(4);
        NSString *from = [NSString stringWithFormat:@"20%02u%02u01", year, 1 + roll(12)], *to = [NSString stringWithFormat:@"20%02u0101", year + 1 + roll(9)];
        occurrences(store, start, r, from, to, @[ @"GMT", @"Europe/Paris", @"America/New_York", @"Asia/Kolkata", @"Australia/Lord_Howe" ][roll(5)], NO);
    }
}

/* --- rules, alarms, places --- */

static NSString *list(NSArray *a) { return a ? [NSString stringWithFormat:@"(%@)", [a componentsJoinedByString:@","]] : @"nil"; }

static void
show_rule(EKRecurrenceRule *r)
{
    out(@"  frequency %ld interval %ld first %ld days %@ monthdays %@ yeardays %@ weeks %@ months %@ positions %@ until %@ count %lu %@", (long)r.frequency, (long)r.interval,
        (long)r.firstDayOfTheWeek, list(r.daysOfTheWeek), list(r.daysOfTheMonth), list(r.daysOfTheYear), list(r.weeksOfTheYear), list(r.monthsOfTheYear), list(r.setPositions),
        r.recurrenceEnd.endDate, (unsigned long)r.recurrenceEnd.occurrenceCount, r.calendarIdentifier);
    out(@"  %@", r);
}

static EKRecurrenceRule *
full(EKRecurrenceFrequency f, NSArray *days, NSArray *monthDays, NSArray *months, NSArray *weeks, NSArray *yearDays, NSArray *positions)
{
    return [[EKRecurrenceRule alloc] initRecurrenceWithFrequency:f interval:1 daysOfTheWeek:days daysOfTheMonth:monthDays monthsOfTheYear:months weeksOfTheYear:weeks
                                                   daysOfTheYear:yearDays setPositions:positions end:nil];
}

static void
rules(void)
{
    NSDate *d = at(800000000.75);
    for (NSNumber *interval in @[ @1, @0, @-2 ])
        for (NSNumber *f in @[ @0, @1, @9 ]) TRY("a rule", show_rule([[EKRecurrenceRule alloc] initRecurrenceWithFrequency:f.integerValue interval:interval.integerValue end:nil]));
    show_rule([[EKRecurrenceRule alloc] initRecurrenceWithFrequency:1 interval:2 end:[EKRecurrenceEnd recurrenceEndWithEndDate:d]]);
    show_rule([[EKRecurrenceRule alloc] initRecurrenceWithFrequency:2 interval:2 end:[EKRecurrenceEnd recurrenceEndWithOccurrenceCount:5]]);
    show_rule([[EKRecurrenceRule alloc] init]);
    for (NSInteger f = 0; f < 4; f++)
        show_rule(full(f, @[ [EKRecurrenceDayOfWeek dayOfWeek:2], [EKRecurrenceDayOfWeek dayOfWeek:3 weekNumber:-1] ], @[ @3, @-1, @40 ], @[ @2, @13 ], @[ @5, @-60 ], @[ @100, @400 ], @[ @1, @-1, @0 ]));
    show_rule(full(3, @[], @[], @[], @[], @[], @[]));
    show_rule(full(2, nil, nil, nil, nil, nil, @[ @1 ]));

    for (NSNumber *day in @[ @0, @1, @7, @8 ]) TRY("a day", out(@"%@", [EKRecurrenceDayOfWeek dayOfWeek:day.integerValue]));
    out(@"%@ %@", [EKRecurrenceDayOfWeek dayOfWeek:2 weekNumber:54], [[EKRecurrenceDayOfWeek alloc] initWithDayOfTheWeek:4 weekNumber:-2]);
    TRY("no date", out(@"%@", [EKRecurrenceEnd recurrenceEndWithEndDate:(id _Nonnull)nil]));
    TRY("no times", out(@"%@", [EKRecurrenceEnd recurrenceEndWithOccurrenceCount:0]));
    out(@"%@ %@", [EKRecurrenceEnd recurrenceEndWithEndDate:d], [EKRecurrenceEnd recurrenceEndWithOccurrenceCount:3]);
    out(@"equal days %d ends %d", [[EKRecurrenceDayOfWeek dayOfWeek:1] isEqual:[EKRecurrenceDayOfWeek dayOfWeek:1]],
        [[EKRecurrenceEnd recurrenceEndWithOccurrenceCount:2] isEqual:[EKRecurrenceEnd recurrenceEndWithOccurrenceCount:2]]);
    for (id value in @[ [EKRecurrenceDayOfWeek dayOfWeek:3 weekNumber:-1], [EKRecurrenceEnd recurrenceEndWithEndDate:d], [EKRecurrenceEnd recurrenceEndWithOccurrenceCount:4] ]) {
        NSData *data = [NSKeyedArchiver archivedDataWithRootObject:value requiringSecureCoding:YES error:NULL];
        id back = [NSKeyedUnarchiver unarchivedObjectOfClass:[value class] fromData:data error:NULL];
        out(@"archived %@ equal %d copy %d", back, [back isEqual:value], [[value copy] isEqual:value]);
    }
    EKRecurrenceRule *a = [[EKRecurrenceRule alloc] init];
    out(@"rule equal %d copy %d new %d changed %d", [a isEqual:[[EKRecurrenceRule alloc] init]], [a isEqual:[a copy]], a.isNew, a.hasChanges);
    a.recurrenceEnd = [EKRecurrenceEnd recurrenceEndWithOccurrenceCount:3];
    out(@"%@", a);
}

static void
alarms_and_places(void)
{
    NSDate *d = at(800000000.75);
    EKAlarm *l = [EKAlarm alarmWithRelativeOffset:-300];
    out(@"%f %@ type %ld proximity %ld %@ %@ %@ %@", l.relativeOffset, l.absoluteDate, (long)l.type, (long)l.proximity, l.emailAddress, l.soundName, l.structuredLocation, l);
    l.absoluteDate = d;
    out(@"%f %@", l.relativeOffset, l.absoluteDate);
    l.relativeOffset = -60;
    out(@"%f %@", l.relativeOffset, l.absoluteDate);
    l.soundName = @"Basso";
    out(@"sound %ld %@ %@", (long)l.type, l.soundName, l.emailAddress);
    l.emailAddress = @"someone@example.com";
    out(@"mail %ld %@ %@", (long)l.type, l.soundName, l.emailAddress);
    l = [EKAlarm alarmWithAbsoluteDate:d];
    out(@"%f %@ %@ copy %d other %d", l.relativeOffset, l.absoluteDate, l, [l isEqual:[l copy]], [l isEqual:[EKAlarm alarmWithAbsoluteDate:d]]);
    out(@"%@", [[EKAlarm alloc] init]);
    TRY("no date", out(@"%@", [EKAlarm alarmWithAbsoluteDate:(id _Nonnull)nil]));

    EKStructuredLocation *s = [EKStructuredLocation locationWithTitle:@"Home"];
    out(@"%@ %@ %f %@", s.title, s.geoLocation, s.radius, s);
    s.geoLocation = [[CLLocation alloc] initWithLatitude:1 longitude:2];
    s.radius = 50;
    out(@"%f %f %f copy %d", s.geoLocation.coordinate.latitude, s.geoLocation.coordinate.longitude, s.radius, [s isEqual:[s copy]]);
    l.structuredLocation = s;
    l.proximity = EKAlarmProximityEnter;
    out(@"same place %d", l.structuredLocation == s);
}

/* --- what isn't saved --- */

static void
show_event(const char *what, EKEvent *e)
{
    out(@"%s: %@ id %lu same %d title '%@' at %@ place %@ notes %@ url %@ created %@ zone %@ has %d%d%d%d", what, e.eventIdentifier, (unsigned long)e.calendarItemIdentifier.length,
        [e.calendarItemIdentifier isEqual:e.calendarItemExternalIdentifier], e.title, e.location, e.structuredLocation.title, e.notes, e.URL, e.creationDate, e.timeZone.name, e.hasAlarms,
        e.hasRecurrenceRules, e.hasAttendees, e.hasNotes);
    out(@"  allday %d %@ - %@ occurrence %@ availability %ld status %ld detached %d organizer %@ birthday %@ calendar %@ new %d changed %d alarms %@ rules %@ people %@", e.isAllDay,
        e.startDate, e.endDate, e.occurrenceDate, (long)e.availability, (long)e.status, e.isDetached, e.organizer, e.birthdayContactIdentifier, e.calendar.title, e.isNew, e.hasChanges,
        e.alarms ? @(e.alarms.count) : nil, @(e.recurrenceRules.count), e.attendees);
}

static void
events(EKEventStore *store)
{
    show_event("no store", [EKEvent eventWithEventStore:(id _Nonnull)nil]);
    EKEvent *e = [EKEvent eventWithEventStore:store];
    show_event("new", e);
    e.title = @"T";
    e.location = @"L";
    e.notes = @"N";
    e.URL = [NSURL URLWithString:@"http://example.com"];
    e.startDate = at(800000000.75);
    show_event("begun", e);
    e.endDate = at(799990000);
    show_event("ends first", e);
    e.endDate = at(800003600.5);
    e.allDay = YES;
    show_event("all day", e);
    e.allDay = NO;
    show_event("not", e);
    e.timeZone = [NSTimeZone timeZoneWithName:@"America/New_York"];
    show_event("elsewhere", e);
    e.timeZone = nil;
    show_event("floating", e);
    e.structuredLocation = [EKStructuredLocation locationWithTitle:@"S"];
    out(@"%@ %@", e.location, e.structuredLocation.title);
    e.location = nil;
    out(@"%@ %@", e.location, e.structuredLocation.title);
    e.notes = @"";
    e.title = nil;
    out(@"'%@' %@ %d", e.title, e.notes, e.hasNotes);

    [e addAlarm:[EKAlarm alarmWithRelativeOffset:-60]];
    [e addAlarm:[EKAlarm alarmWithRelativeOffset:-60]];
    [e addAlarm:(id _Nonnull)nil];
    out(@"alarms %lu", (unsigned long)e.alarms.count);
    [e removeAlarm:[EKAlarm alarmWithRelativeOffset:-60]];
    out(@"alarms %lu", (unsigned long)e.alarms.count);
    [e removeAlarm:e.alarms[0]];
    out(@"alarms %lu", (unsigned long)e.alarms.count);
    e.alarms = nil;
    out(@"alarms %@", e.alarms);
    e.alarms = @[];
    out(@"alarms %@", e.alarms);
    EKRecurrenceRule *r = [[EKRecurrenceRule alloc] init];
    [e addRecurrenceRule:r];
    [e addRecurrenceRule:[[EKRecurrenceRule alloc] init]];
    out(@"rules %lu", (unsigned long)e.recurrenceRules.count);
    [e removeRecurrenceRule:r];
    out(@"rules %lu %d", (unsigned long)e.recurrenceRules.count, e.hasRecurrenceRules);
    e.recurrenceRules = nil;
    out(@"rules %lu %d", (unsigned long)e.recurrenceRules.count, e.recurrenceRules != nil);

    EKEvent *f = [EKEvent eventWithEventStore:store];
    f.startDate = at(1);
    out(@"order %ld %ld equal %d refresh %d", (long)[e compareStartDateWithEvent:f], (long)[f compareStartDateWithEvent:e], [e isEqual:f], [f refresh]);
    [f reset];
    out(@"reset %@", f.startDate);
}

static NSString *
parts(NSDateComponents *c)
{
    if (!c) return @"none";
    NSMutableString *s = [NSMutableString stringWithFormat:@"%@", c.calendar.calendarIdentifier];
    for (NSString *key in @[ @"era", @"year", @"month", @"day", @"hour", @"minute", @"second" ]) {
        NSInteger v = [[c valueForKey:key] integerValue];
        if (v != NSDateComponentUndefined) [s appendFormat:@" %@ %ld", key, (long)v];
    }
    [s appendFormat:@" %@", c.timeZone.name];
    return s;
}
static void show_dates(const char *what, EKReminder *m) { out(@"%s: start %@, due %@, zone %@", what, parts(m.startDateComponents), parts(m.dueDateComponents), m.timeZone.name); }

static NSDateComponents *
day(int day, int hour, NSString *zone)
{
    NSDateComponents *c = [[NSDateComponents alloc] init];
    c.year = 2026;
    c.month = 5;
    c.day = day;
    if (hour >= 0) (c.hour = hour, c.minute = 30);
    if (zone) c.timeZone = [NSTimeZone timeZoneWithName:zone];
    return c;
}

static void
reminders(EKEventStore *store)
{
    EKReminder *m = [EKReminder reminderWithEventStore:store];
    out(@"reminder '%@' %@ %@ done %d %@ priority %lu calendar %@ new %d changed %d zone %@ alarms %@", m.title, m.startDateComponents, m.dueDateComponents, m.isCompleted, m.completionDate,
        (unsigned long)m.priority, m.calendar, m.isNew, m.hasChanges, m.timeZone, m.alarms);
    m.completed = YES;
    out(@"done %d %d", m.isCompleted, m.completionDate != nil);
    m.completed = NO;
    out(@"done %d %@", m.isCompleted, m.completionDate);
    m.completionDate = at(5);
    out(@"done %d %@", m.isCompleted, m.completionDate);
    m.completionDate = nil;
    out(@"done %d", m.isCompleted);

    /* its dates: with and without a time and a zone, in either order */
    NSArray<NSDateComponents *> *dates = @[ day(9, -1, nil), day(9, 10, nil), day(9, 10, @"GMT"), day(11, -1, @"GMT"), day(12, 8, @"America/New_York") ];
    for (NSDateComponents *due in dates) {
        m = [EKReminder reminderWithEventStore:store];
        m.dueDateComponents = due;
        show_dates("due", m);
        m.dueDateComponents = nil;
        show_dates("no longer", m);
        for (NSDateComponents *start in dates) {
            m = [EKReminder reminderWithEventStore:store];
            m.dueDateComponents = due;
            m.startDateComponents = start;
            show_dates("due, start", m);
            m = [EKReminder reminderWithEventStore:store];
            m.startDateComponents = start;
            show_dates("start", m);
            m.dueDateComponents = due;
            show_dates("start, due", m);
        }
    }
    m = [EKReminder reminderWithEventStore:store];
    m.timeZone = [NSTimeZone timeZoneWithName:@"GMT"];
    show_dates("zone", m);
    m.dueDateComponents = dates[1];
    m.timeZone = [NSTimeZone timeZoneWithName:@"Asia/Tokyo"];
    show_dates("in Tokyo", m);
    m.priority = 12;
    out(@"priority %lu", (unsigned long)m.priority);
}

static void
calendars(EKEventStore *store)
{
    for (EKEntityType t = 0; t < 2; t++) {
        EKCalendar *k = [EKCalendar calendarForEntityType:t eventStore:store];
        out(@"calendar '%@' type %ld changes %d subscribed %d fixed %d color %d availabilities %lu for %lu source %@ id %lu new %d", k.title, (long)k.type, k.allowsContentModifications,
            k.isSubscribed, k.isImmutable, k.CGColor != NULL, (unsigned long)k.supportedEventAvailabilities, (unsigned long)k.allowedEntityTypes, k.source,
            (unsigned long)k.calendarIdentifier.length, k.isNew);
        k.title = @"K";
        CGColorRef red = CGColorCreateSRGB(1, 0, 0, 1);
        k.CGColor = red;
        out(@"color kept %d %@", CGColorEqualToColor(k.CGColor, red), k.title);
        CGColorRelease(red);
        NSError *error = nil;
        BOOL ok = [store saveCalendar:k commit:YES error:&error];
        out(@"save %d %@", ok, text(error));
    }
    TRY("new", out(@"%@", [[EKCalendar alloc] init]));
    TRY("new", out(@"%@", [[EKEvent alloc] init]));
}

/* --- a store without access --- */

static void
no_access(EKEventStore *store)
{
    out(@"id %d sources %lu calendars %lu %lu defaults %@ %@ delegates %@", store.eventStoreIdentifier.length > 0, (unsigned long)store.sources.count,
        (unsigned long)[store calendarsForEntityType:0].count, (unsigned long)[store calendarsForEntityType:1].count, store.defaultCalendarForNewEvents, store.defaultCalendarForNewReminders,
        store.delegateSources);
    out(@"%@ %@ %@ %@ %lu", [store eventWithIdentifier:@"x"], [store calendarWithIdentifier:@"x"], [store sourceWithIdentifier:@"x"], [store calendarItemWithIdentifier:@"x"],
        (unsigned long)[store calendarItemsWithExternalIdentifier:@"x"].count);
    out(@"some sources %lu", (unsigned long)[[EKEventStore alloc] initWithSources:@[]].sources.count);

    EKCalendar *k = [EKCalendar calendarForEntityType:0 eventStore:store], *list = [EKCalendar calendarForEntityType:1 eventStore:store];
    EKEvent *e = [EKEvent eventWithEventStore:store];
    __block NSError *error = nil;
    void (^save)(const char *) = ^(const char *what) {
        error = nil;
        BOOL ok = [store saveEvent:e span:EKSpanThisEvent error:&error];
        out(@"save %s %d %@", what, ok, text(error));
    };
    save("without a calendar");
    e.calendar = k;
    save("without dates");
    e.endDate = at(100);
    save("without a start");
    e.startDate = at(0);
    e.endDate = nil;
    save("without an end");
    e.endDate = at(-60);
    save("backwards");
    e.endDate = at(60);
    e.calendar = list;
    save("among reminders");
    e.calendar = k;
    out(@"availability %ld", (long)e.availability);
    e.availability = EKEventAvailabilityFree;
    out(@"availability %ld", (long)e.availability);
    error = nil;
    BOOL ok = [store removeEvent:e span:EKSpanThisEvent error:&error];
    out(@"remove %d %@", ok, text(error));
    error = nil;
    ok = [store commit:&error];
    out(@"commit %d %@", ok, text(error));

    EKEventStore *other = [[EKEventStore alloc] init];
    EKEvent *foreign = [EKEvent eventWithEventStore:other];
    k.title = @"K";
    TRY("another store's calendar", foreign.calendar = k);
    EKReminder *r = [EKReminder reminderWithEventStore:store];
    r.calendar = list;
    error = nil;
    ok = [store saveReminder:r commit:YES error:&error];
    out(@"save reminder %d %@", ok, text(error));
    error = nil;
    ok = [store removeReminder:r commit:YES error:&error];
    out(@"remove reminder %d %@", ok, text(error));

    NSDate *a = at(0), *z = at(86400);
    NSPredicate *p = [store predicateForEventsWithStartDate:a endDate:z calendars:nil];
    out(@"matches %d found %lu", [p evaluateWithObject:e], (unsigned long)[store eventsMatchingPredicate:p].count);
    TRY("no start", [store predicateForEventsWithStartDate:(id _Nonnull)nil endDate:a calendars:nil]);
    TRY("another predicate", [store eventsMatchingPredicate:[NSPredicate predicateWithValue:YES]]);
    TRY("no predicate", [store eventsMatchingPredicate:(id _Nonnull)nil]);
    __block BOOL done = NO;
    [store fetchRemindersMatchingPredicate:[store predicateForRemindersInCalendars:nil] completion:^(NSArray *found) {
        out(@"fetched %@", found ? @(found.count) : nil);
        done = YES;
    }];
    for (int i = 0; i < 250 && !done; i++) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
}

static void
conferences(void)
{
    EKVirtualConferenceURLDescriptor *u = [[EKVirtualConferenceURLDescriptor alloc] initWithTitle:nil URL:[NSURL URLWithString:@"https://example.com"]];
    EKVirtualConferenceDescriptor *d = [[EKVirtualConferenceDescriptor alloc] initWithTitle:@"T" URLDescriptors:@[ u ] conferenceDetails:@"D"];
    EKVirtualConferenceRoomTypeDescriptor *room = [[EKVirtualConferenceRoomTypeDescriptor alloc] initWithTitle:@"R" identifier:@"i"];
    out(@"%@ %@ %@ %@ %@ %@", d.title, d.URLDescriptors[0].URL, d.URLDescriptors[0].title, d.conferenceDetails, room.title, room.identifier);
    TRY("no address", (void)[[EKVirtualConferenceURLDescriptor alloc] initWithTitle:nil URL:(id _Nonnull)nil]);
    TRY("no addresses", (void)[[EKVirtualConferenceDescriptor alloc] initWithTitle:nil URLDescriptors:@[] conferenceDetails:nil]);
    TRY("no title", (void)[[EKVirtualConferenceRoomTypeDescriptor alloc] initWithTitle:(id _Nonnull)nil identifier:@"x"]);
    EKVirtualConferenceProvider *p = [[EKVirtualConferenceProvider alloc] init];
    TRY("rooms", [p fetchAvailableRoomTypesWithCompletionHandler:^(NSArray *l, NSError *e) {}]);
    TRY("conference", [p fetchVirtualConferenceForIdentifier:@"x" completionHandler:^(EKVirtualConferenceDescriptor *c, NSError *e) {}]);
}

int
main(void)
{
    @autoreleasepool {
        Dl_info image;
        dladdr((__bridge void *)[EKEventStore class], &image);
        printf("image: %s\n", image.dli_fname);
        if ([EKEventStore authorizationStatusForEntityType:EKEntityTypeEvent] != EKAuthorizationStatusNotDetermined ||
            [EKEventStore authorizationStatusForEntityType:EKEntityTypeReminder] != EKAuthorizationStatusNotDetermined) {
            fprintf(stderr, "this program has been given or refused access to calendars: not run\n");
            return 1;
        }
        [NSTimeZone setDefaultTimeZone:[NSTimeZone timeZoneWithName:@"Europe/Paris"]];
        out(@"%@ %@", EKErrorDomain, EKEventStoreChangedNotification);
        for (Class c in @[ EKEvent.class, EKReminder.class, EKCalendar.class, EKSource.class, EKAlarm.class, EKRecurrenceRule.class, EKRecurrenceEnd.class, EKRecurrenceDayOfWeek.class,
                           EKParticipant.class, EKStructuredLocation.class, EKVirtualConferenceDescriptor.class ])
            out(@"%@ : %@ codes %d copies %d", c, [c superclass], [c conformsToProtocol:@protocol(NSSecureCoding)], [c conformsToProtocol:@protocol(NSCopying)]);
        EKEventStore *store = [[EKEventStore alloc] init];
        rules();
        alarms_and_places();
        events(store);
        reminders(store);
        calendars(store);
        no_access(store);
        conferences();
        chosen(store);
        random_rules(store);
    }
    return 0;
}
