/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Recurrence rules (RFC 5545) and the dates they make. The parts that count for each frequency are
 * macOS's, as its own generator showed them (docs/design/EVENTKIT.md), not all of the RFC's.
 */
#import "EventKit_Finch.h"

static NSString *const kDayNames[] = { @"SU", @"MO", @"TU", @"WE", @"TH", @"FR", @"SA" };

@implementation EKRecurrenceDayOfWeek {
    EKWeekday _day;
    NSInteger _week;
}

+ (BOOL)supportsSecureCoding { return YES; }
+ (instancetype)dayOfWeek:(EKWeekday)day { return [[self alloc] initWithDayOfTheWeek:day weekNumber:0]; }
+ (instancetype)dayOfWeek:(EKWeekday)day weekNumber:(NSInteger)week { return [[self alloc] initWithDayOfTheWeek:day weekNumber:week]; }

- (id)initWithDayOfTheWeek:(EKWeekday)day weekNumber:(NSInteger)week
{
    if (day < EKWeekdaySunday || day > EKWeekdaySaturday)
        [NSException raise:NSInvalidArgumentException format:@"Invalid day number"];
    if ((self = [super init])) {
        _day = day;
        _week = week;
    }
    return self;
}

- (id)initWithCoder:(NSCoder *)coder
{
    if (!(self = [super init]))
        return nil;
    _day = MIN(MAX([coder decodeIntegerForKey:@"dayOfTheWeek"], EKWeekdaySunday), EKWeekdaySaturday);
    _week = [coder decodeIntegerForKey:@"weekNumber"];
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeInteger:_day forKey:@"dayOfTheWeek"];
    [coder encodeInteger:_week forKey:@"weekNumber"];
}

- (id)copyWithZone:(NSZone *)zone { return self; }
- (EKWeekday)dayOfTheWeek { return _day; }
- (NSInteger)weekNumber { return _week; }
- (NSUInteger)hash { return _day + 7 * _week; }
- (BOOL)isEqual:(EKRecurrenceDayOfWeek *)other
{
    return [other isKindOfClass:[EKRecurrenceDayOfWeek class]] && other->_day == _day && other->_week == _week;
}
- (NSString *)_finchText { return _week ? [NSString stringWithFormat:@"%ld%@", (long)_week, kDayNames[_day - 1]] : kDayNames[_day - 1]; }
- (NSString *)description { return [NSString stringWithFormat:@"%@ <%p> { %@ }", self.class, self, self._finchText]; }

@end

static NSString *
until(NSDate *date)
{
    NSDateFormatter *formatter = [[NSDateFormatter alloc] init];
    formatter.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    formatter.timeZone = [NSTimeZone timeZoneForSecondsFromGMT:0];
    formatter.dateFormat = @"yyyyMMdd'T'HHmmss'Z'";
    return [formatter stringFromDate:date];
}

@implementation EKRecurrenceEnd {
    NSDate *_date;
    NSUInteger _count;
}

+ (BOOL)supportsSecureCoding { return YES; }

+ (instancetype)recurrenceEndWithEndDate:(NSDate *)date
{
    if (!date)
        [NSException raise:NSInvalidArgumentException format:@"endDate is nil"];
    EKRecurrenceEnd *end = [[self alloc] init];
    end->_date = [date copy];
    return end;
}

+ (instancetype)recurrenceEndWithOccurrenceCount:(NSUInteger)count
{
    if (!count)
        [NSException raise:NSInvalidArgumentException format:@"occurrenceCount == 0"];
    EKRecurrenceEnd *end = [[self alloc] init];
    end->_count = count;
    return end;
}

- (id)initWithCoder:(NSCoder *)coder
{
    if (!(self = [super init]))
        return nil;
    _date = [coder decodeObjectOfClass:[NSDate class] forKey:@"endDate"];
    _count = [coder decodeIntegerForKey:@"occurrenceCount"];
    return self;
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeObject:_date forKey:@"endDate"];
    [coder encodeInteger:_count forKey:@"occurrenceCount"];
}

- (id)copyWithZone:(NSZone *)zone { return self; }
- (NSDate *)endDate { return _date; }
- (NSUInteger)occurrenceCount { return _count; }
- (NSUInteger)hash { return _count ?: _date.hash; }
- (BOOL)isEqual:(EKRecurrenceEnd *)other
{
    return [other isKindOfClass:[EKRecurrenceEnd class]] && other->_count == _count && (other->_date == _date || [other->_date isEqual:_date]);
}
- (NSString *)_finchText { return _count ? [NSString stringWithFormat:@"COUNT=%lu", (unsigned long)_count] : [@"UNTIL=" stringByAppendingString:until(_date)]; }
- (NSString *)description { return [NSString stringWithFormat:@"%@ <%p> { %@ }%@", self.class, self, self._finchText, _date ? @" " : @""]; }

@end

@implementation EKRecurrenceRule {
    EKRecurrenceFrequency _frequency;
    NSInteger _interval;
    EKRecurrenceEnd *_end;
    NSString *_id;
    NSArray *_days, *_monthDays, *_months, *_weeks, *_yearDays, *_positions;
}

- (instancetype)init { return [self initRecurrenceWithFrequency:EKRecurrenceFrequencyWeekly interval:1 end:nil]; }

- (instancetype)initRecurrenceWithFrequency:(EKRecurrenceFrequency)type interval:(NSInteger)interval end:(EKRecurrenceEnd *)end
{
    return [self initRecurrenceWithFrequency:type interval:interval daysOfTheWeek:nil daysOfTheMonth:nil monthsOfTheYear:nil weeksOfTheYear:nil daysOfTheYear:nil setPositions:nil end:end];
}

- (instancetype)initRecurrenceWithFrequency:(EKRecurrenceFrequency)type interval:(NSInteger)interval daysOfTheWeek:(NSArray *)days
                             daysOfTheMonth:(NSArray *)monthDays monthsOfTheYear:(NSArray *)months weeksOfTheYear:(NSArray *)weeks
                              daysOfTheYear:(NSArray *)yearDays setPositions:(NSArray *)positions end:(EKRecurrenceEnd *)end
{
    if (interval < 1)
        [NSException raise:NSInvalidArgumentException format:@"Interval must be greater than 0"];
    if ((self = [super _initFinch])) {
        _frequency = type < EKRecurrenceFrequencyDaily || type > EKRecurrenceFrequencyYearly ? EKRecurrenceFrequencyDaily : type;
        _interval = interval;
        _end = [end copy];
        _days = [days copy];
        _monthDays = [monthDays copy];
        _months = [months copy];
        _weeks = [weeks copy];
        _yearDays = [yearDays copy];
        _positions = [positions copy];
    }
    return self;
}

- (id)copyWithZone:(NSZone *)zone { return [[self class] _finchRule:self._finchRecord]; }
- (NSString *)calendarIdentifier { return @"gregorian"; }
- (EKRecurrenceEnd *)recurrenceEnd { return _end; }
- (void)setRecurrenceEnd:(EKRecurrenceEnd *)end { _end = [end copy]; }
- (EKRecurrenceFrequency)frequency { return _frequency; }
- (NSInteger)interval { return _interval; }
- (NSInteger)firstDayOfTheWeek { return EKWeekdayMonday; }
- (NSArray *)daysOfTheWeek { return _days; }
- (NSArray *)daysOfTheMonth { return _monthDays; }
- (NSArray *)daysOfTheYear { return _yearDays; }
- (NSArray *)weeksOfTheYear { return _weeks; }
- (NSArray *)monthsOfTheYear { return _months; }
- (NSArray *)setPositions { return _positions; }

- (NSDictionary *)_finchRecord
{
    Record *record = [@{ @"frequency" : @(_frequency), @"interval" : @(_interval) } mutableCopy];
    if (_days) {
        NSMutableArray *days = [NSMutableArray array];
        for (EKRecurrenceDayOfWeek *day in _days) [days addObject:@[ @(day.dayOfTheWeek), @(day.weekNumber) ]];
        record[@"days"] = days;
    }
    record[@"monthDays"] = _monthDays;
    record[@"months"] = _months;
    record[@"weeks"] = _weeks;
    record[@"yearDays"] = _yearDays;
    record[@"positions"] = _positions;
    record[@"until"] = _end.endDate;
    if (_end.occurrenceCount) record[@"count"] = @(_end.occurrenceCount);
    record[@"id"] = self._finchID;
    return record;
}

+ (instancetype)_finchRule:(NSDictionary *)record
{
    NSMutableArray *days = record[@"days"] ? [NSMutableArray array] : nil;
    for (NSArray *day in record[@"days"]) [days addObject:[EKRecurrenceDayOfWeek dayOfWeek:[day[0] integerValue] weekNumber:[day[1] integerValue]]];
    EKRecurrenceEnd *end = record[@"until"] ? [EKRecurrenceEnd recurrenceEndWithEndDate:record[@"until"]]
        : [record[@"count"] unsignedIntegerValue] ? [EKRecurrenceEnd recurrenceEndWithOccurrenceCount:[record[@"count"] unsignedIntegerValue]] : nil;
    EKRecurrenceRule *rule = [[self alloc] initRecurrenceWithFrequency:[record[@"frequency"] integerValue] interval:MAX([record[@"interval"] integerValue], 1)
                                      daysOfTheWeek:days daysOfTheMonth:record[@"monthDays"] monthsOfTheYear:record[@"months"]
                                     weeksOfTheYear:record[@"weeks"] daysOfTheYear:record[@"yearDays"] setPositions:record[@"positions"] end:end];
    rule->_id = record[@"id"];
    return rule;
}

/* (a copy is equal to it, and another rule that says the same isn't) */
- (NSString *)_finchID { return _id ?: (_id = NSUUID.UUID.UUIDString); }
- (NSUInteger)hash { return self._finchID.hash; }
- (BOOL)isEqual:(id)other { return other == self || ([other isKindOfClass:[EKRecurrenceRule class]] && [[other _finchID] isEqual:self._finchID]); }

- (NSString *)description
{
    static NSString *const names[] = { @"DAILY", @"WEEKLY", @"MONTHLY", @"YEARLY" };
    NSMutableString *text = [NSMutableString stringWithFormat:@"%@ <%p> RRULE FREQ=%@;INTERVAL=%ld", self.class, self, names[_frequency], (long)_interval];
    if (_end) [text appendFormat:@";%@", _end._finchText];
    void (^add)(NSString *, NSArray *) = ^(NSString *name, NSArray *values) {
        if (values.count) [text appendFormat:@";%@=%@", name, [values componentsJoinedByString:@","]];
    };
    add(@"BYMONTH", _months);
    add(@"BYMONTHDAY", _monthDays);
    add(@"BYYEARDAY", _yearDays);
    add(@"BYWEEKNO", _weeks);
    add(@"BYDAY", [_days valueForKey:@"_finchText"]);
    add(@"BYSETPOS", _positions);
    return text;
}

@end

/* --- dates --- */

/* Days since 1970-01-01, and back (the usual civil calendar, for any year). */
static int64_t
day_number(int64_t year, int month, int day)
{
    year -= month <= 2;
    int64_t era = (year >= 0 ? year : year - 399) / 400;
    int64_t of_era = year - era * 400;
    int64_t of_year = (153 * (month + (month > 2 ? -3 : 9)) + 2) / 5 + day - 1;
    return era * 146097 + of_era * 365 + of_era / 4 - of_era / 100 + of_year - 719468;
}

typedef struct { int64_t year; int month, day; } Civil;

static Civil
civil(int64_t number)
{
    number += 719468;
    int64_t era = (number >= 0 ? number : number - 146096) / 146097, of_era = number - era * 146097;
    int64_t year = (of_era - of_era / 1460 + of_era / 36524 - of_era / 146096) / 365, of_year = of_era - (365 * year + year / 4 - year / 100);
    int month = (int)((5 * of_year + 2) / 153), day = (int)(of_year - (153 * month + 2) / 5) + 1;
    month += month < 10 ? 3 : -9;
    return (Civil){ year + era * 400 + (month <= 2), month, day };
}

static BOOL is_leap(int64_t y) { return (y % 4 == 0 && y % 100 != 0) || y % 400 == 0; }
static int month_length(int64_t y, int m) { return m == 2 ? (is_leap(y) ? 29 : 28) : m == 4 || m == 6 || m == 9 || m == 11 ? 30 : 31; }
/* 1 is Sunday, as an EKWeekday */
static int weekday(int64_t number) { return (int)(((number + 4) % 7 + 7) % 7) + 1; }

static BOOL
has(NSArray<NSNumber *> *numbers, NSInteger value)
{
    for (NSNumber *n in numbers)
        if (n.integerValue == value) return YES;
    return NO;
}

/* Whether a day is one of the wanted ones in the month it is in. */
static BOOL
has_day(NSArray<EKRecurrenceDayOfWeek *> *days, int64_t number, BOOL counts)
{
    Civil date = civil(number);
    int length = month_length(date.year, date.month);
    for (EKRecurrenceDayOfWeek *day in days) {
        if (day.dayOfTheWeek != weekday(number)) continue;
        NSInteger week = day.weekNumber;
        if (week == 0 || (counts && (week > 0 ? (date.day - 1) / 7 + 1 == week : (length - date.day) / 7 + 1 == -week))) return YES;
    }
    return NO;
}

/* The days that a month has, by its days of the month and of the week, or `fallback` if the rule has
 * neither (at the month's end if it is shorter, unless `exact`). */
static void
add_month(NSMutableArray<NSNumber *> *result, EKRecurrenceRule *rule, int64_t year, int month, int fallback, BOOL exact)
{
    int length = month_length(year, month);
    int64_t first = day_number(year, month, 1);
    if (!rule.daysOfTheMonth.count && !rule.daysOfTheWeek.count) {
        if (fallback <= length || !exact) [result addObject:@(first + MIN(fallback, length) - 1)];
        return;
    }
    for (int day = 1; day <= length; day++) {
        if (rule.daysOfTheMonth.count && !has(rule.daysOfTheMonth, day) && !has(rule.daysOfTheMonth, day - length - 1)) continue;
        if (rule.daysOfTheWeek.count && !has_day(rule.daysOfTheWeek, first + day - 1, YES)) continue;
        [result addObject:@(first + day - 1)];
    }
}

/* The days of one period, in order. */
static NSArray<NSNumber *> *
period(EKRecurrenceRule *rule, int64_t start, int64_t index)
{
    NSMutableArray<NSNumber *> *days = [NSMutableArray array];
    Civil first = civil(start);
    int64_t step = index * rule.interval;
    switch (rule.frequency) {
    case EKRecurrenceFrequencyDaily: {
        int64_t day = start + step;
        if (rule.monthsOfTheYear.count) {
            /* (days of the month only count along with months) */
            Civil date = civil(day);
            if (!has(rule.monthsOfTheYear, date.month)) return days;
            if (rule.daysOfTheMonth.count && !has(rule.daysOfTheMonth, date.day) && !has(rule.daysOfTheMonth, date.day - month_length(date.year, date.month) - 1)) return days;
        }
        if (rule.daysOfTheWeek.count && !has_day(rule.daysOfTheWeek, day, NO)) return days;
        return @[ @(day) ];
    }
    case EKRecurrenceFrequencyWeekly: {
        int64_t monday = start - (weekday(start) + 5) % 7 + 7 * step;
        for (int64_t day = monday; day < monday + 7; day++) {
            if (rule.monthsOfTheYear.count && !has(rule.monthsOfTheYear, civil(day).month)) continue;
            if (rule.daysOfTheWeek.count ? has_day(rule.daysOfTheWeek, day, NO) : weekday(day) == weekday(start)) [days addObject:@(day)];
        }
        break;
    }
    case EKRecurrenceFrequencyMonthly: {
        int64_t month = first.year * 12 + first.month - 1 + step;
        if (rule.monthsOfTheYear.count && !has(rule.monthsOfTheYear, month % 12 + 1)) return days;
        add_month(days, rule, month / 12, (int)(month % 12) + 1, first.day, rule.monthsOfTheYear.count > 0);
        break;
    }
    case EKRecurrenceFrequencyYearly: {
        int64_t year = first.year + step;
        if (rule.daysOfTheYear.count) {
            int length = is_leap(year) ? 366 : 365;
            for (int day = 1; day <= length; day++)
                if ((has(rule.daysOfTheYear, day) || has(rule.daysOfTheYear, day - length - 1)) &&
                    (!rule.monthsOfTheYear.count || has(rule.monthsOfTheYear, civil(day_number(year, 1, 1) + day - 1).month))) [days addObject:@(day_number(year, 1, 1) + day - 1)];
        } else if (rule.weeksOfTheYear.count) {
            return days;
        } else if (rule.monthsOfTheYear.count) {
            for (int month = 1; month <= 12; month++)
                if (has(rule.monthsOfTheYear, month)) add_month(days, rule, year, month, first.day, YES);
        } else {
            add_month(days, rule, year, first.month, first.day, NO);
        }
        break;
    }
    }
    if (!rule.setPositions.count) return days;
    NSMutableArray<NSNumber *> *kept = [NSMutableArray array];
    for (NSUInteger i = 0; i < days.count; i++)
        if (has(rule.setPositions, i + 1) || has(rule.setPositions, (NSInteger)i - (NSInteger)days.count)) [kept addObject:days[i]];
    return kept;
}

NSArray<NSDate *> *
FinchOccurrences(EKRecurrenceRule *rule, NSDate *first, NSTimeZone *zone, NSDate *from, NSDate *to, NSUInteger limit)
{
    NSMutableArray<NSDate *> *result = [NSMutableArray array];
    NSDate *until = rule.recurrenceEnd.endDate;
    NSUInteger count = rule.recurrenceEnd.occurrenceCount, seen = 0;
    NSCalendar *calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = zone ?: [NSTimeZone defaultTimeZone];
    NSDateComponents *time = [calendar components:NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay | NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond fromDate:first];
    int64_t start = day_number(time.year, (int)time.month, (int)time.day), last = day_number(9999, 12, 31);
    /* (a rule can have no dates at all: 400 years have every combination) */
    int64_t end = [calendar component:NSCalendarUnitYear fromDate:to] < 9999 ? (int64_t)floor(to.timeIntervalSince1970 / 86400) + 2 : last;
    int64_t index = 0;
    if (!count && [from timeIntervalSinceDate:first] > 0) {
        /* nothing has to be counted, so what is before the range isn't gone through */
        static const double days[] = { 1, 7, 31, 366 };
        index = MAX((int64_t)([from timeIntervalSinceDate:first] / 86400 / days[rule.frequency] / rule.interval) - 1, 0);
    }
    BOOL isFirst = YES;
    for (;; index++) {
        NSMutableArray<NSNumber *> *days = [NSMutableArray array];
        if (isFirst) [days addObject:@(start)]; /* the first date always counts, whether the rule has it or not */
        for (NSNumber *day in period(rule, start, index))
            if (day.longLongValue > start) [days addObject:day];
        isFirst = NO;
        for (NSNumber *day in days) {
            Civil date = civil(day.longLongValue);
            time.year = date.year;
            time.month = date.month;
            time.day = date.day;
            /* (a time that a day leaves out is as much later) */
            NSDate *when = day.longLongValue == start ? first : [calendar dateFromComponents:time];
            if ((until && [when compare:until] == NSOrderedDescending) || [when compare:to] != NSOrderedAscending) return result;
            if (count && ++seen > count) return result;
            if ([when compare:from] == NSOrderedAscending) continue;
            [result addObject:when];
            if (limit && result.count >= limit) return result;
        }
        int64_t at;
        switch (rule.frequency) {
        case EKRecurrenceFrequencyDaily: at = start + index * rule.interval; break;
        case EKRecurrenceFrequencyWeekly: at = start + 7 * index * rule.interval - 7; break;
        case EKRecurrenceFrequencyMonthly: at = start + 28 * index * rule.interval - 31; break;
        case EKRecurrenceFrequencyYearly: at = start + 365 * index * rule.interval - 366; break;
        }
        if (at > end || at > last) return result;
    }
}

/* The starts of an event's occurrences, as other parts of macOS ask EventKit for them. */
@interface EKRecurrenceGenerator : NSObject
@end

@implementation EKRecurrenceGenerator

- (NSArray *)copyOccurrenceDatesWithEKEvent:(EKEvent *)event recurrenceRule:(EKRecurrenceRule *)rule startDate:(NSDate *)start endDate:(NSDate *)end
                                   timeZone:(NSTimeZone *)zone limit:(long long)limit
{
    NSTimeInterval length = MAX([event.endDate timeIntervalSinceDate:event.startDate], 0);
    /* one that has begun and isn't over, or is over just then, is there too */
    NSArray *dates = FinchOccurrences(rule, event.startDate, event.timeZone ?: zone, [start dateByAddingTimeInterval:-length], end, MAX(limit, 0));
    return dates;
}

@end
