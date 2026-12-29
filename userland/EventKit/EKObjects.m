/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Calendars, events, reminders and what they have: objects over a record (a property list), which is
 * what the store keeps. A new object's record is its own until it is saved.
 */
#import "EventKit_Finch.h"
#import <AppKit/NSColor.h>

NSString *const EKErrorDomain = @"EKErrorDomain";
NSString *const EKEventStoreChangedNotification = @"EKEventStoreChangedNotification";

static NSString *new_id(void) { return NSUUID.UUID.UUIDString; }
static BOOL same(id a, id b) { return a == b || [a isEqual:b]; }

static NSCalendar *
gregorian(NSTimeZone *zone)
{
    NSCalendar *calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    calendar.timeZone = zone ?: [NSTimeZone defaultTimeZone];
    return calendar;
}

static const NSCalendarUnit kTime = NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay | NSCalendarUnitHour | NSCalendarUnitMinute | NSCalendarUnitSecond;

/* The same time by the clock in another zone. */
static NSDate *
moved(NSDate *date, NSTimeZone *from, NSTimeZone *to)
{
    if (!date) return nil;
    return [gregorian(to) dateFromComponents:[gregorian(from) components:kTime fromDate:date]];
}

@implementation EKObject

- (instancetype)init
{
    if (self.class == [EKObject class] || self.class == [EKCalendarItem class])
        [NSException raise:NSInvalidArgumentException format:@"%@ is made by its own classes' methods", self.class];
    return [self _initFinch];
}

- (instancetype)_initFinch
{
    if ((self = [super init])) _record = [NSMutableDictionary dictionary];
    return self;
}

- (BOOL)_finchHasChanged { return ![_record isEqual:_saved]; }
- (BOOL)isNew { return !_saved; }
- (BOOL)hasChanges { return !_saved || self._finchHasChanged; }
- (void)reset { _record = [_saved mutableCopy] ?: [NSMutableDictionary dictionary]; }
- (void)rollback { [self reset]; }
- (BOOL)refresh { return NO; }

@end

/* --- places --- */

@implementation EKStructuredLocation

+ (instancetype)locationWithTitle:(NSString *)title
{
    EKStructuredLocation *location = [[self alloc] _initFinch];
    location.title = title;
    return location;
}

+ (instancetype)locationWithMapItem:(id)item
{
    EKStructuredLocation *location = [self locationWithTitle:[item valueForKey:@"name"]];
    location.geoLocation = [item valueForKeyPath:@"placemark.location"];
    return location;
}

+ (instancetype)_finchLocation:(NSDictionary *)record
{
    if (!record) return nil;
    EKStructuredLocation *location = [[self alloc] _initFinch];
    [location->_record setDictionary:record];
    return location;
}

- (NSDictionary *)_finchRecord { return [_record copy]; }
- (id)copyWithZone:(NSZone *)zone { return [[self class] _finchLocation:_record]; }
- (NSUInteger)hash { return self.title.hash; }
- (BOOL)isEqual:(id)other { return other == self || ([other isKindOfClass:[EKStructuredLocation class]] && [((EKStructuredLocation *)other)->_record isEqual:_record]); }
- (NSString *)title { return _record[@"title"]; }
- (void)setTitle:(NSString *)title { _record[@"title"] = [title copy]; }
- (double)radius { return [_record[@"radius"] doubleValue]; }
- (void)setRadius:(double)radius { _record[@"radius"] = @(radius); }

- (CLLocation *)geoLocation
{
    if (!_record[@"latitude"]) return nil;
    return [[CLLocation alloc] initWithLatitude:[_record[@"latitude"] doubleValue] longitude:[_record[@"longitude"] doubleValue]];
}

- (void)setGeoLocation:(CLLocation *)location
{
    _record[@"latitude"] = location ? @(location.coordinate.latitude) : nil;
    _record[@"longitude"] = location ? @(location.coordinate.longitude) : nil;
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"%@ <%p> {title = %@; address = (null); geo = %@; abID = (null); routing = (null); radius = %f;}", self.class, self, self.title, self.geoLocation, self.radius];
}

@end

/* --- alarms --- */

@implementation EKAlarm {
    EKStructuredLocation *_place;
}

+ (EKAlarm *)alarmWithAbsoluteDate:(NSDate *)date
{
    if (!date) [NSException raise:NSInternalInconsistencyException format:@"Invalid parameter not satisfying: date != nil"];
    EKAlarm *alarm = [[self alloc] init];
    alarm.absoluteDate = date;
    return alarm;
}

+ (EKAlarm *)alarmWithRelativeOffset:(NSTimeInterval)offset
{
    EKAlarm *alarm = [[self alloc] init];
    alarm.relativeOffset = offset;
    return alarm;
}

+ (instancetype)_finchAlarm:(NSDictionary *)record
{
    EKAlarm *alarm = [[self alloc] init];
    [alarm->_record setDictionary:record];
    alarm->_place = [EKStructuredLocation _finchLocation:record[@"location"]];
    alarm->_record[@"location"] = nil;
    return alarm;
}

- (NSDictionary *)_finchRecord
{
    Record *record = [_record mutableCopy];
    record[@"location"] = _place._finchRecord;
    return record;
}

/* (a copy is equal to it, and another alarm with the same time isn't) */
- (id)copyWithZone:(NSZone *)zone
{
    EKAlarm *alarm = [[self class] _finchAlarm:self._finchRecord];
    alarm->_record[@"id"] = self._finchID;
    return alarm;
}
- (NSString *)_finchID { return _record[@"id"] ?: (_record[@"id"] = new_id()); }
- (NSUInteger)hash { return self._finchID.hash; }
- (BOOL)isEqual:(id)other { return other == self || ([other isKindOfClass:[EKAlarm class]] && [[other _finchID] isEqual:self._finchID]); }

- (NSTimeInterval)relativeOffset { return [_record[@"offset"] doubleValue]; }
- (void)setRelativeOffset:(NSTimeInterval)offset
{
    _record[@"date"] = nil;
    _record[@"offset"] = @(offset);
}
- (NSDate *)absoluteDate { return _record[@"date"]; }
- (void)setAbsoluteDate:(NSDate *)date
{
    _record[@"offset"] = nil;
    _record[@"date"] = [date copy];
}
- (EKStructuredLocation *)structuredLocation { return _place; }
- (void)setStructuredLocation:(EKStructuredLocation *)location { _place = location; }
- (EKAlarmProximity)proximity { return [_record[@"proximity"] integerValue]; }
- (void)setProximity:(EKAlarmProximity)proximity { _record[@"proximity"] = @(proximity); }
- (EKAlarmType)type { return self.emailAddress ? EKAlarmTypeEmail : EKAlarmTypeDisplay; }
- (NSString *)emailAddress { return _record[@"email"]; }
- (void)setEmailAddress:(NSString *)address { _record[@"email"] = [address copy]; }
- (NSString *)soundName { return _record[@"sound"]; }
- (void)setSoundName:(NSString *)name { _record[@"sound"] = [name copy]; }
/* (alarms that open a file are gone from macOS: an address isn't kept) */
- (NSURL *)url { return nil; }
- (void)setUrl:(NSURL *)url {}

- (NSString *)description
{
    return self.absoluteDate ? [NSString stringWithFormat:@"%@ <%p> {triggerDate = %@}", self.class, self, self.absoluteDate]
                             : [NSString stringWithFormat:@"%@ <%p> {triggerInterval = %f}", self.class, self, self.relativeOffset];
}

@end

/* --- people --- */

/* Those invited come with an account's events. There are no accounts yet, so nothing makes one. */
@implementation EKParticipant
- (id)copyWithZone:(NSZone *)zone
{
    EKParticipant *participant = [[[self class] alloc] _initFinch];
    [participant->_record setDictionary:_record];
    return participant;
}
- (NSURL *)URL { return [NSURL URLWithString:_record[@"url"] ?: @""]; }
- (NSString *)name { return _record[@"name"]; }
- (EKParticipantStatus)participantStatus { return [_record[@"status"] integerValue]; }
- (EKParticipantRole)participantRole { return [_record[@"role"] integerValue]; }
- (EKParticipantType)participantType { return [_record[@"type"] integerValue]; }
- (BOOL)isCurrentUser { return [_record[@"isCurrentUser"] boolValue]; }
- (NSPredicate *)contactPredicate
{
    NSString *address = self.URL.resourceSpecifier ?: @"";
    return [NSPredicate predicateWithFormat:@"ANY emailAddresses.value ==[c] %@", address];
}
@end

/* --- accounts and calendars --- */

@implementation EKSource

- (instancetype)_initFinchWithStore:(EKEventStore *)store record:(NSDictionary *)record
{
    if ((self = [super _initFinch])) {
        _store = store;
        [_record setDictionary:record];
        _saved = [_record copy];
    }
    return self;
}

- (NSString *)sourceIdentifier { return _record[kID]; }
- (EKSourceType)sourceType { return [_record[@"type"] integerValue]; }
- (NSString *)title { return _record[@"title"]; }
- (BOOL)isDelegate { return NO; }
- (NSSet *)calendarsForEntityType:(EKEntityType)entity
{
    NSMutableSet *calendars = [NSMutableSet set];
    for (EKCalendar *calendar in [_store calendarsForEntityType:entity])
        if ([calendar.source isEqual:self]) [calendars addObject:calendar];
    return calendars;
}
- (NSUInteger)hash { return self.sourceIdentifier.hash; }
- (BOOL)isEqual:(id)other { return other == self || ([other isKindOfClass:[EKSource class]] && same([other sourceIdentifier], self.sourceIdentifier)); }
- (BOOL)refresh
{
    EKSource *now = [_store _finchSource:self.sourceIdentifier];
    if (now) [_record setDictionary:now->_record];
    return now != nil;
}
- (NSString *)description { return [NSString stringWithFormat:@"%@ <%p> {UUID = %@; type = %@; title = %@;}", self.class, self, self.sourceIdentifier, self.sourceType == EKSourceTypeLocal ? @"Local" : @(self.sourceType).stringValue, self.title]; }

@end

@implementation EKCalendar {
    id _color; /* as it was given, until the calendar is read again */
}

- (instancetype)init
{
    [NSException raise:NSGenericException format:@"Can't directly init a calendar. Use calendarWithEventStore"];
    return nil;
}

- (instancetype)_initFinchWithStore:(EKEventStore *)store record:(NSDictionary *)record
{
    if ((self = [super _initFinch])) {
        _store = store;
        [_record setDictionary:record];
    }
    return self;
}

+ (EKCalendar *)calendarForEntityType:(EKEntityType)entity eventStore:(EKEventStore *)store
{
    return [[self alloc] _initFinchWithStore:store record:@{ kID : new_id(), kEntity : @(entity) }];
}

+ (EKCalendar *)calendarWithEventStore:(EKEventStore *)store { return [self calendarForEntityType:EKEntityTypeEvent eventStore:store]; }

- (EKSource *)source { return _source ?: [_store _finchSource:_record[@"source"]]; }
- (void)setSource:(EKSource *)source
{
    _source = source;
    _record[@"source"] = source.sourceIdentifier;
}
- (NSString *)calendarIdentifier { return _record[kID]; }
- (NSString *)title { return _record[@"title"] ?: @""; }
- (void)setTitle:(NSString *)title { _record[@"title"] = [title copy]; }
- (EKCalendarType)type { return EKCalendarTypeLocal; }
- (BOOL)allowsContentModifications { return YES; }
- (BOOL)isSubscribed { return NO; }
- (BOOL)isImmutable { return NO; }
- (EKCalendarEventAvailabilityMask)supportedEventAvailabilities
{
    return self.source && self.allowedEntityTypes & EKEntityMaskEvent ? EKCalendarEventAvailabilityBusy | EKCalendarEventAvailabilityFree : EKCalendarEventAvailabilityNone;
}
- (EKEntityMask)allowedEntityTypes { return 1UL << [_record[kEntity] unsignedIntegerValue]; }

- (CGColorRef)CGColor
{
    if (_color) return (__bridge CGColorRef)_color;
    NSArray<NSNumber *> *parts = _record[@"color"];
    if (parts.count != 4) return NULL;
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGFloat values[4] = { parts[0].doubleValue, parts[1].doubleValue, parts[2].doubleValue, parts[3].doubleValue };
    CGColorRef color = CGColorCreate(space, values);
    CGColorSpaceRelease(space);
    return color ? (CGColorRef)CFAutorelease(color) : NULL;
}

- (void)setCGColor:(CGColorRef)color
{
    _color = nil;
    if (!color) {
        _record[@"color"] = nil;
        return;
    }
    CGColorSpaceRef space = CGColorSpaceCreateWithName(kCGColorSpaceSRGB);
    CGColorRef converted = CGColorCreateCopyByMatchingToColorSpace(space, kCGRenderingIntentDefault, color, NULL);
    CGColorSpaceRelease(space);
    if (!converted) return;
    const CGFloat *values = CGColorGetComponents(converted);
    _record[@"color"] = @[ @(values[0]), @(values[1]), @(values[2]), @(values[3]) ];
    CGColorRelease(converted);
    _color = (__bridge id)color;
}

/* (a program that asks for one has AppKit; the others needn't) */
- (NSColor *)color
{
    CGColorRef color = self.CGColor;
    return color ? [NSClassFromString(@"NSColor") colorWithCGColor:color] : nil;
}
- (void)setColor:(NSColor *)color { self.CGColor = color.CGColor; }

- (NSUInteger)hash { return self.calendarIdentifier.hash; }
- (BOOL)isEqual:(id)other { return other == self || ([other isKindOfClass:[EKCalendar class]] && same([other calendarIdentifier], self.calendarIdentifier)); }
- (void)reset
{
    NSDictionary *blank = @{ kID : _record[kID], kEntity : _record[kEntity] };
    _source = nil;
    _color = nil;
    _record = [_saved ?: blank mutableCopy];
}
- (BOOL)refresh
{
    EKCalendar *now = _saved ? [_store _finchCalendar:self.calendarIdentifier] : nil;
    if (!now) return NO;
    _saved = [now->_record copy];
    [self reset];
    return YES;
}

- (NSString *)description
{
    NSMutableString *color = [NSMutableString string];
    NSArray<NSNumber *> *parts = _record[@"color"];
    for (NSUInteger i = 0; i < 3 && i < parts.count; i++) [color appendFormat:@"%02x", (int)lround(MIN(MAX(parts[i].doubleValue, 0), 1) * 255)];
    return [NSString stringWithFormat:@"%@ <%p> {title = %@; type = Local; allowsModify = YES; color = %@;}", self.class, self, self.title, color.length ? [@"#" stringByAppendingString:color] : @"(null)"];
}

@end

/* --- items --- */

@interface EKCalendarItem (Blank)
- (NSDictionary *)_finchBlank;
@end

@implementation EKCalendarItem

- (instancetype)_initFinchWithStore:(EKEventStore *)store record:(NSDictionary *)record entity:(EKEntityType)entity
{
    if ((self = [super _initFinch])) {
        _store = store;
        if (record) {
            _saved = [record copy];
            [self _finchSetRecord:record];
        } else {
            [self _finchSetRecord:[self _finchBlank]];
        }
        _record[kEntity] = @(entity);
    }
    return self;
}

- (NSDictionary *)_finchBlank
{
    NSString *identifier = _record[kID] ?: new_id();
    return @{ kID : identifier, @"external" : _record[@"external"] ?: identifier, @"alarms" : @[], @"rules" : @[] };
}

- (void)_finchSetRecord:(NSDictionary *)record
{
    _record = [record mutableCopy];
    _alarms = record[@"alarms"] ? [NSMutableArray array] : nil;
    for (NSDictionary *alarm in record[@"alarms"]) [_alarms addObject:[EKAlarm _finchAlarm:alarm]];
    _rules = [NSMutableArray array];
    for (NSDictionary *rule in record[@"rules"]) [_rules addObject:[EKRecurrenceRule _finchRule:rule]];
    _place = [EKStructuredLocation _finchLocation:record[@"location"]];
    _calendar = nil;
}

- (Record *)_finchRecord
{
    Record *record = [_record mutableCopy];
    record[@"alarms"] = _alarms.count || !_record[@"alarms"] ? [_alarms valueForKey:@"_finchRecord"] : @[];
    record[@"rules"] = [_rules valueForKey:@"_finchRecord"];
    record[@"location"] = _place._finchRecord;
    if (_calendar) record[@"calendar"] = _calendar.calendarIdentifier;
    return record;
}

- (BOOL)_finchHasChanged
{
    /* (alarms and rules get their identity once it is asked for, so that isn't a change) */
    NSDictionary *(^plain)(NSDictionary *) = ^(NSDictionary *record) {
        Record *copy = [record mutableCopy];
        for (NSString *key in @[ @"alarms", @"rules" ]) {
            NSMutableArray *all = [NSMutableArray array];
            for (NSDictionary *each in record[key]) {
                Record *one = [each mutableCopy];
                one[@"id"] = nil;
                [all addObject:one];
            }
            copy[key] = all;
        }
        return copy;
    };
    return ![plain(self._finchRecord) isEqual:plain(_saved)];
}

- (void)reset { [self _finchSetRecord:_saved ?: [self _finchBlank]]; }

- (EKCalendar *)calendar { return _calendar ?: (_record[@"calendar"] ? (_calendar = [_store _finchCalendar:_record[@"calendar"]]) : nil); }
- (void)setCalendar:(EKCalendar *)calendar
{
    if (calendar && calendar->_store != _store) {
        if (calendar.hasChanges) [NSException raise:NSInternalInconsistencyException format:@"Cannot copy an object with changes from one event store to another"];
        calendar = [_store _finchCalendar:calendar.calendarIdentifier];
    }
    _calendar = calendar;
    _record[@"calendar"] = calendar.calendarIdentifier;
}

- (NSString *)calendarItemIdentifier { return _record[kID]; }
- (NSString *)calendarItemExternalIdentifier { return _record[@"external"]; }
- (NSString *)title { return _record[@"title"] ?: @""; }
- (void)setTitle:(NSString *)title { _record[@"title"] = [title copy]; }
- (NSString *)location { return _place.title; }
- (void)setLocation:(NSString *)location { _place = location ? [EKStructuredLocation locationWithTitle:location] : nil; }
- (NSString *)notes { return _record[@"notes"]; }
- (void)setNotes:(NSString *)notes { _record[@"notes"] = notes.length || self.notes ? [notes copy] : nil; }
- (NSURL *)URL { return _record[@"url"] ? [NSURL URLWithString:_record[@"url"]] : nil; }
- (void)setURL:(NSURL *)url { _record[@"url"] = url.absoluteString; }
- (NSDate *)lastModifiedDate { return _record[@"modified"]; }
- (NSDate *)creationDate { return _record[@"created"]; }
- (NSTimeZone *)timeZone { return _record[@"zone"] ? [NSTimeZone timeZoneWithName:_record[@"zone"]] : nil; }
- (void)setTimeZone:(NSTimeZone *)zone { _record[@"zone"] = zone.name; }
- (BOOL)hasAlarms { return _alarms.count > 0; }
- (BOOL)hasRecurrenceRules { return _rules.count > 0; }
- (BOOL)hasAttendees { return NO; }
- (BOOL)hasNotes { return self.notes.length > 0; }
- (NSArray *)attendees { return nil; }

- (NSArray *)alarms { return [_alarms copy]; }
- (void)setAlarms:(NSArray *)alarms
{
    _alarms = alarms.count ? [alarms mutableCopy] : nil;
    _record[@"alarms"] = nil;
}
- (void)addAlarm:(EKAlarm *)alarm
{
    if (!alarm) return;
    if (!_alarms) _alarms = [NSMutableArray array];
    [_alarms addObject:alarm];
}
- (void)removeAlarm:(EKAlarm *)alarm { if (alarm) [_alarms removeObject:alarm]; }

- (NSArray *)recurrenceRules { return [_rules copy]; }
- (void)setRecurrenceRules:(NSArray *)rules { _rules = [rules mutableCopy] ?: [NSMutableArray array]; }
- (void)addRecurrenceRule:(EKRecurrenceRule *)rule { if (rule) [_rules addObject:rule]; }
- (void)removeRecurrenceRule:(EKRecurrenceRule *)rule { if (rule) [_rules removeObject:rule]; }

- (NSUInteger)hash { return self.calendarItemIdentifier.hash; }
- (BOOL)isEqual:(id)other
{
    return other == self || ([other isKindOfClass:self.class] && [[other calendarItemIdentifier] isEqual:self.calendarItemIdentifier]);
}

@end

@implementation EKEvent {
  @package
    NSDate *_occurrence; /* of a series: which one this is */
}

- (instancetype)init
{
    [NSException raise:NSInvalidArgumentException format:@"You must use [EKEvent eventWithEventStore:] to create an event"];
    return nil;
}

+ (EKEvent *)eventWithEventStore:(EKEventStore *)store { return [[self alloc] _initFinchWithStore:store record:nil entity:EKEntityTypeEvent]; }

- (NSDictionary *)_finchBlank
{
    Record *blank = [[super _finchBlank] mutableCopy];
    if (_store) blank[@"zone"] = [NSTimeZone defaultTimeZone].name;
    return blank;
}

- (void)_finchSetRecord:(NSDictionary *)record
{
    [super _finchSetRecord:record];
    _occurrence = nil;
}

/* An event of a whole day, or without a time zone, is by the clock wherever the user is: its times are
 * kept as if they were Greenwich's. */
- (BOOL)_finchFloats { return self.isAllDay || !_record[@"zone"]; }
- (NSDate *)_finchDate:(NSString *)key
{
    return self._finchFloats ? moved(_record[key], [NSTimeZone timeZoneForSecondsFromGMT:0], nil) : _record[key];
}
- (void)_finchSetDate:(NSDate *)date for:(NSString *)key
{
    if (date) {
        date = [NSDate dateWithTimeIntervalSinceReferenceDate:floor(date.timeIntervalSinceReferenceDate)];
        if (self.isAllDay) {
            NSCalendar *calendar = gregorian(nil);
            NSDateComponents *day = [calendar components:kTime fromDate:date];
            BOOL isEnd = [key isEqual:@"end"];
            (day.hour = isEnd ? 23 : 0, day.minute = isEnd ? 59 : 0, day.second = isEnd ? 59 : 0);
            date = [calendar dateFromComponents:day];
        }
        if (self._finchFloats) date = moved(date, nil, [NSTimeZone timeZoneForSecondsFromGMT:0]);
    }
    _record[key] = date;
}

- (NSDate *)startDate { return [self _finchDate:@"start"]; }
- (void)setStartDate:(NSDate *)date { [self _finchSetDate:date for:@"start"]; }
- (NSDate *)endDate { return [self _finchDate:@"end"]; }
- (void)setEndDate:(NSDate *)date { [self _finchSetDate:date for:@"end"]; }
- (BOOL)isAllDay { return [_record[@"allDay"] boolValue]; }
- (void)setAllDay:(BOOL)allDay
{
    if (allDay == self.isAllDay) return;
    NSDate *start = self.startDate, *end = self.endDate;
    _record[@"allDay"] = allDay ? @YES : nil;
    _record[@"zone"] = allDay ? nil : [NSTimeZone defaultTimeZone].name;
    self.startDate = start;
    self.endDate = end;
}
- (void)setTimeZone:(NSTimeZone *)zone
{
    NSDate *start = self.startDate, *end = self.endDate;
    [super setTimeZone:zone];
    self.startDate = start;
    self.endDate = end;
}

- (NSString *)eventIdentifier
{
    if (!_saved) return nil;
    NSString *identifier = [NSString stringWithFormat:@"%@:%@", _record[@"calendar"], _record[kSeries] ?: _record[@"external"]];
    return _record[kSeries] ? [identifier stringByAppendingFormat:@"/RID=%.0f", [_record[kOriginal] timeIntervalSinceReferenceDate]] : identifier;
}

- (EKStructuredLocation *)structuredLocation { return _place; }
- (void)setStructuredLocation:(EKStructuredLocation *)location { _place = location; }
- (EKParticipant *)organizer { return nil; }
- (EKEventStatus)status { return EKEventStatusNone; }
- (EKEventAvailability)availability
{
    return self.calendar.supportedEventAvailabilities ? [_record[@"availability"] integerValue] : EKEventAvailabilityNotSupported;
}
- (void)setAvailability:(EKEventAvailability)availability
{
    if (availability >= 0 && availability < 4 && self.calendar.supportedEventAvailabilities & 1UL << availability) _record[@"availability"] = @(availability);
}
- (BOOL)isDetached { return _record[kSeries] != nil; }
- (NSDate *)occurrenceDate { return _occurrence ?: _record[kOriginal] ?: self.startDate; }
- (NSString *)birthdayContactIdentifier { return nil; }
- (NSString *)birthdayPersonUniqueID { return nil; }

- (NSComparisonResult)compareStartDateWithEvent:(EKEvent *)other { return [self.startDate compare:other.startDate]; }

- (BOOL)isEqual:(id)other
{
    return other == self || ([super isEqual:other] && same(((EKEvent *)other)->_occurrence, _occurrence));
}

- (void)reset
{
    NSDate *occurrence = _occurrence;
    [super reset];
    _occurrence = _saved ? occurrence : nil;
}

- (BOOL)refresh
{
    NSDictionary *now = _saved ? [_store _finchItem:self.calendarItemIdentifier] : nil;
    if (!now) return NO;
    NSDate *occurrence = _occurrence;
    if (occurrence) {
        EKEvent *series = [[EKEvent alloc] _initFinchWithStore:_store record:now entity:EKEntityTypeEvent], *found = nil;
        for (EKEvent *event in [series _finchOccurrencesFrom:occurrence to:[occurrence dateByAddingTimeInterval:1]])
            if ([event->_occurrence isEqual:occurrence]) found = event;
        if (!found) return NO;
        now = found->_saved;
    }
    _saved = [now copy];
    [self _finchSetRecord:now];
    _occurrence = occurrence;
    return YES;
}

/* The starts that a series has in a time, but for those left out. (With a limit there may be fewer
 * than it, but there is one if the series has any.) */
- (NSArray<NSDate *> *)_finchStartsFrom:(NSDate *)from to:(NSDate *)to limit:(NSUInteger)limit
{
    if (limit) limit += [_record[kExcluded] count];
    NSMutableOrderedSet<NSDate *> *starts = [NSMutableOrderedSet orderedSet];
    for (EKRecurrenceRule *rule in _rules) [starts addObjectsFromArray:FinchOccurrences(rule, self.startDate, self._finchFloats ? nil : self.timeZone, from, to, limit)];
    if (_rules.count > 1) [starts sortUsingComparator:^NSComparisonResult(NSDate *a, NSDate *b) { return [a compare:b]; }];
    for (NSDate *date in _record[kExcluded]) [starts removeObject:self._finchFloats ? moved(date, [NSTimeZone timeZoneForSecondsFromGMT:0], nil) : date];
    return starts.array;
}

/* An event itself, or each of a series' occurrences, that has some of a time. */
- (NSArray<EKEvent *> *)_finchOccurrencesFrom:(NSDate *)from to:(NSDate *)to { return [self _finchOccurrencesFrom:from to:to limit:0]; }
- (NSArray<EKEvent *> *)_finchOccurrencesFrom:(NSDate *)from to:(NSDate *)to limit:(NSUInteger)limit
{
    NSDate *start = self.startDate, *end = self.endDate;
    NSTimeInterval length = MAX([end timeIntervalSinceDate:start], 0);
    BOOL (^isIn)(NSDate *, NSDate *) = ^(NSDate *a, NSDate *b) {
        return (BOOL)([a compare:to] == NSOrderedAscending && ([b compare:from] == NSOrderedDescending || [a compare:from] != NSOrderedAscending));
    };
    if (!_rules.count) return isIn(start, end) ? @[ self ] : @[];
    NSMutableArray *events = [NSMutableArray array];
    for (NSDate *date in [self _finchStartsFrom:[from dateByAddingTimeInterval:-length - 86400] to:to limit:limit]) {
        EKEvent *event = [[EKEvent alloc] _initFinchWithStore:_store record:_saved entity:EKEntityTypeEvent];
        event.startDate = date;
        /* (a day may be an hour longer or shorter: whole days end with the day) */
        event.endDate = [date dateByAddingTimeInterval:length - (self.isAllDay ? 7200 : 0)];
        if (!isIn(date, event.endDate)) continue;
        event->_saved = [event._finchRecord copy];
        event->_occurrence = date;
        [events addObject:event];
    }
    return events;
}

- (NSDate *)_finchOccurrence { return _occurrence; }
- (void)_finchSetOccurrence:(NSDate *)date { _occurrence = date; }

- (NSString *)description
{
    return [NSString stringWithFormat:@"%@ <%p>\n{\n\t %@ <%p>\n{\t title = \t\t%@; \n\t location = \t%@; \n\t calendar = \t%@; \n\t alarms = \t\t%@; \n\t URL = \t\t\t%@; \n\t lastModified = %@; \n\t startTimeZone = \t%@; \n\t endTimeZone = \t%@ \n}; \n\t location = \t%@; \n\t structuredLocation = \t%@; \n\t startDate = \t%@; \n\t endDate = \t\t%@; \n\t allDay = \t\t%d; \n\t floating = \t%d; \n\t recurrence = \t%@; \n\t travelTime = \t(null); \n\t startLocation = \t(null);\n};",
        self.class, self, self.class, self, self.title, self.location, self.calendar, self.alarms, self.URL, self.lastModifiedDate, self.timeZone, self.timeZone, self.location,
        self.structuredLocation, self.startDate, self.endDate, self.isAllDay, self._finchFloats, self.recurrenceRules.firstObject];
}

@end

@implementation EKReminder

- (instancetype)init
{
    [NSException raise:NSInvalidArgumentException format:@"You must use [EKReminder reminderWithEventStore:] to create a reminder"];
    return nil;
}

+ (EKReminder *)reminderWithEventStore:(EKEventStore *)store { return [[self alloc] _initFinchWithStore:store record:nil entity:EKEntityTypeReminder]; }

- (NSDictionary *)_finchBlank
{
    Record *blank = [[super _finchBlank] mutableCopy];
    blank[@"alarms"] = nil;
    return blank;
}

static NSString *const kParts[] = { @"era", @"year", @"month", @"day", @"hour", @"minute", @"second" };

- (NSDateComponents *)_finchComponents:(NSString *)key
{
    NSDictionary *record = _record[key];
    if (!record) return nil;
    NSDateComponents *components = [[NSDateComponents alloc] init];
    components.calendar = [NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian];
    for (size_t i = 0; i < sizeof kParts / sizeof *kParts; i++)
        if (record[kParts[i]]) [components setValue:record[kParts[i]] forKey:kParts[i]];
    if (record[@"zone"]) components.timeZone = [NSTimeZone timeZoneWithName:record[@"zone"]];
    return components;
}

- (void)_finchSetComponents:(NSDateComponents *)components for:(NSString *)key
{
    Record *record = components ? [NSMutableDictionary dictionary] : nil;
    if (components.calendar && ![components.calendar.calendarIdentifier isEqual:NSCalendarIdentifierGregorian]) {
        /* another calendar's day is kept as the one that it is */
        NSDate *date = components.date;
        NSCalendarUnit units = components.hour == NSDateComponentUndefined ? NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay : kTime;
        NSTimeZone *zone = components.timeZone;
        components = date ? [gregorian(zone ?: components.calendar.timeZone) components:units fromDate:date] : components;
        components.timeZone = zone;
    }
    for (size_t i = 0; i < sizeof kParts / sizeof *kParts; i++) {
        NSInteger value = [[components valueForKey:kParts[i]] integerValue];
        if (components && value != NSDateComponentUndefined) record[kParts[i]] = @(value);
    }
    record[@"zone"] = components.timeZone.name;
    _record[key] = record;
}

static BOOL is_timed(NSDateComponents *c) { return c.hour != NSDateComponentUndefined; }

/* The same time in another zone, or only its day. */
static NSDateComponents *
in_zone(NSDateComponents *components, NSTimeZone *zone, BOOL timed)
{
    NSDate *date = [gregorian(components.timeZone) dateFromComponents:components];
    NSCalendar *calendar = gregorian(timed ? zone : components.timeZone);
    NSDateComponents *result = [calendar components:NSCalendarUnitEra | (timed ? kTime : NSCalendarUnitYear | NSCalendarUnitMonth | NSCalendarUnitDay) fromDate:date];
    result.timeZone = timed ? zone : nil;
    return result;
}

/* A reminder has one time zone, and is by the day if either of its dates is: the start says which, and
 * the date that it is due goes along. One without a start starts when it is due. */
- (NSDateComponents *)startDateComponents { return [self _finchComponents:@"start"]; }
- (void)setStartDateComponents:(NSDateComponents *)components
{
    [self _finchSetComponents:components for:@"start"];
    NSDateComponents *start = self.startDateComponents, *due = self.dueDateComponents;
    if (!start || !due || (is_timed(start) == is_timed(due) && (!is_timed(due) || same(start.timeZone, due.timeZone)))) return;
    [self _finchSetComponents:in_zone(due, start.timeZone, is_timed(start) && is_timed(due)) for:@"due"];
}
- (NSDateComponents *)dueDateComponents { return [self _finchComponents:@"due"]; }
- (void)setDueDateComponents:(NSDateComponents *)components
{
    [self _finchSetComponents:components for:@"due"];
    NSDateComponents *start = self.startDateComponents, *due = self.dueDateComponents;
    if (due && !is_timed(due)) {
        due.timeZone = nil;
        [self _finchSetComponents:due for:@"due"];
    }
    if (due && !start) [self _finchSetComponents:due for:@"start"];
    if (!due || !start || !is_timed(due)) return;
    [self _finchSetComponents:in_zone(due, start.timeZone, YES) for:@"due"];
    if (start.timeZone) [self _finchSetComponents:in_zone(start, start.timeZone, YES) for:@"start"];
}
- (NSTimeZone *)timeZone
{
    NSDateComponents *due = self.dueDateComponents;
    return (due ?: self.startDateComponents).timeZone;
}
- (void)setTimeZone:(NSTimeZone *)zone
{
    NSDateComponents *start = self.startDateComponents, *due = self.dueDateComponents;
    if (start && is_timed(start)) {
        start.timeZone = zone;
        [self _finchSetComponents:start for:@"start"];
    }
    if (due && is_timed(due)) [self _finchSetComponents:in_zone(due, zone, YES) for:@"due"];
}
- (BOOL)isCompleted { return _record[@"completed"] != nil; }
- (void)setCompleted:(BOOL)completed { if (completed != self.isCompleted) self.completionDate = completed ? [NSDate date] : nil; }
- (NSDate *)completionDate { return _record[@"completed"]; }
- (void)setCompletionDate:(NSDate *)date { _record[@"completed"] = [date copy]; }
- (NSUInteger)priority { return [_record[@"priority"] unsignedIntegerValue]; }
- (void)setPriority:(NSUInteger)priority { _record[@"priority"] = @(priority); }

- (BOOL)refresh
{
    NSDictionary *now = _saved ? [_store _finchItem:self.calendarItemIdentifier] : nil;
    if (!now) return NO;
    _saved = [now copy];
    [self _finchSetRecord:now];
    return YES;
}

- (NSDate *)_finchDueDate
{
    NSDateComponents *due = self.dueDateComponents;
    return due ? [gregorian(due.timeZone) dateFromComponents:due] : nil;
}

- (NSString *)description
{
    return [NSString stringWithFormat:@"%@ <%p> {title = %@; dueDate = %@; completionDate = %@; priority = %lu; calendarItemIdentifier = %@; alarms = %@}",
        self.class, self, self.title, self._finchDueDate, self.completionDate, (unsigned long)self.priority, self.calendarItemIdentifier, self.hasAlarms ? self.alarms : nil];
}

@end
