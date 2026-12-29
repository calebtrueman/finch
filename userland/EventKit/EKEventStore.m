/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * EKEventStore: the user's calendars and reminders, in a store of Finch's own, a property list at
 * ~/Library/Application Support/Finch/Calendars.plist. It has one source, "On My Mac": there are no
 * accounts yet, and nothing is synced. A save takes the file's lock, puts its changes into what is
 * there by then and replaces the file, so programs share the store; the others are told by a
 * distributed notification. What is saved without being committed is this store object's own until
 * commit: or reset.
 */
#import "EventKit_Finch.h"
#include <fcntl.h>
#include <sys/file.h>
#include <sys/stat.h>
#include <unistd.h>

static NSString *const kChanged = @"org.finch.eventkit.changed";
static NSString *const kCalendars = @"calendars", *const kItems = @"items", *const kSources = @"sources", *const kDefaults = @"defaults";

NSError *
FinchEKError(EKErrorCode code)
{
    static NSString *const texts[] = {
        [EKErrorEventNotMutable] = @"That event can’t be changed.",
        [EKErrorNoCalendar] = @"No calendar has been set.",
        [EKErrorNoStartDate] = @"No start date has been set.",
        [EKErrorNoEndDate] = @"No end date has been set.",
        [EKErrorDatesInverted] = @"The start date must be before the end date.",
        [EKErrorInternalFailure] = @"The calendar store couldn’t be used.",
        [EKErrorCalendarReadOnly] = @"That calendar can’t be changed.",
        [EKErrorDurationGreaterThanRecurrence] = @"The event is longer than the time until it repeats.",
        [EKErrorObjectBelongsToDifferentStore] = @"That event does not belong to that event store.",
        [EKErrorInvalidSpan] = @"That span doesn’t exist.",
        [EKErrorCalendarHasNoSource] = @"Calendar has no source",
        [EKErrorRecurringReminderRequiresDueDate] = @"A reminder that repeats needs a due date.",
        [EKErrorCalendarDoesNotAllowEvents] = @"That calendar does not allow events to be added.",
        [EKErrorCalendarDoesNotAllowReminders] = @"That calendar does not allow reminders to be added.",
        [EKErrorPriorityIsInvalid] = @"The priority must be between 0 and 9.",
        [EKErrorLast] = nil,
    };
    NSString *text = code >= 0 && code < EKErrorLast ? texts[code] : nil;
    return [NSError errorWithDomain:EKErrorDomain code:code userInfo:text ? @{ NSLocalizedDescriptionKey : text } : nil];
}

static BOOL
fail(NSError **error, EKErrorCode code)
{
    if (error) *error = FinchEKError(code);
    return NO;
}

/* What a change is said to be: anything of the calendars and reminders. */
NSDictionary *
FinchEKChange(void)
{
    return @{ @"EKEventStoreCalendarDataChangedUserInfoKey" : @YES, @"EKEventStoreRemindersDataChangedUserInfoKey" : @YES, @"EKEventStoreChangeTypeUserInfoKey" : @0 };
}

/* --- predicates --- */

typedef NS_ENUM(NSInteger, Wanted) { wantedEvents, wantedReminders, wantedOpen, wantedDone };

__attribute__((visibility("hidden"))) @interface FinchEKPredicate : NSPredicate {
  @public
    Wanted _wanted;
    NSDate *_from, *_to;
    NSSet<NSString *> *_calendars; /* nil: all */
}
@end

@implementation FinchEKPredicate

- (BOOL)_finchHas:(EKCalendarItem *)item { return !_calendars || (item.calendar && [_calendars containsObject:item.calendar.calendarIdentifier]); }

/* (events in a time are the store's to find: a series is asked for its own) */
- (BOOL)evaluateWithObject:(id)object substitutionVariables:(NSDictionary *)bindings
{
    if (_wanted == wantedEvents) {
        EKEvent *event = object;
        return [event isKindOfClass:[EKEvent class]] && [self _finchHas:event] && event.startDate && [event.startDate compare:_to] == NSOrderedAscending && [event.endDate compare:_from] != NSOrderedAscending;
    }
    EKReminder *reminder = object;
    if (![reminder isKindOfClass:[EKReminder class]] || ![self _finchHas:reminder]) return NO;
    if (_wanted == wantedReminders) return YES;
    if (reminder.isCompleted != (_wanted == wantedDone)) return NO;
    if (!_from && !_to) return YES;
    NSDate *date = _wanted == wantedDone ? reminder.completionDate : [reminder valueForKey:@"_finchDueDate"];
    return date && (!_from || [date compare:_from] != NSOrderedAscending) && (!_to || [date compare:_to] != NSOrderedDescending);
}
- (BOOL)evaluateWithObject:(id)object { return [self evaluateWithObject:object substitutionVariables:nil]; }
- (NSString *)predicateFormat
{
    static NSString *const names[] = { @"events", @"reminders", @"incomplete reminders", @"completed reminders" };
    return [NSString stringWithFormat:@"%@ start:%@; end:%@; cals:%@", names[_wanted], _from, _to, _calendars.allObjects];
}
- (NSString *)description { return self.predicateFormat; }
- (id)copyWithZone:(NSZone *)zone { return self; }

@end

static FinchEKPredicate *
predicate(Wanted wanted, NSDate *from, NSDate *to, NSArray<EKCalendar *> *calendars)
{
    FinchEKPredicate *predicate = [[FinchEKPredicate alloc] init];
    predicate->_wanted = wanted;
    predicate->_from = [from copy];
    predicate->_to = [to copy];
    predicate->_calendars = calendars ? [NSSet setWithArray:[calendars valueForKey:@"calendarIdentifier"]] : nil;
    return predicate;
}

static FinchEKPredicate *
checked(NSPredicate *given)
{
    if (!given) [NSException raise:NSInvalidArgumentException format:@"predicate is nil"];
    if (![given isKindOfClass:[FinchEKPredicate class]]) [NSException raise:NSInvalidArgumentException format:@"predicate was not created with EKEventStore methods"];
    return (FinchEKPredicate *)given;
}

@interface EKEvent (Series)
- (NSArray<EKEvent *> *)_finchOccurrencesFrom:(NSDate *)from to:(NSDate *)to;
- (NSArray<EKEvent *> *)_finchOccurrencesFrom:(NSDate *)from to:(NSDate *)to limit:(NSUInteger)limit;
- (NSDate *)_finchOccurrence;
- (void)_finchSetOccurrence:(NSDate *)date;
- (BOOL)_finchFloats;
@end

__attribute__((visibility("hidden"))) @interface FinchEKFetch : NSObject { @public BOOL _isCancelled; }
@end
@implementation FinchEKFetch
@end

/* --- the store --- */

@implementation EKEventStore {
    NSDictionary *_file;       /* what was read */
    struct timespec _readAt;   /* ... of the file as it was changed then */
    uint64_t _readNode;
    NSMutableDictionary<NSString *, NSMutableDictionary *> *_staged; /* what isn't committed: records, or null for what is gone */
    NSSet<NSString *> *_onlySources;
    id _observer;
}

+ (EKAuthorizationStatus)authorizationStatusForEntityType:(EKEntityType)entity { return FinchEKAccess(entity); }

- (id)init
{
    if ((self = [super init])) {
        _staged = [@{ kCalendars : [NSMutableDictionary dictionary], kItems : [NSMutableDictionary dictionary] } mutableCopy];
        __weak EKEventStore *weakSelf = self;
        NSString *own = @(getpid()).stringValue;
        _observer = [NSDistributedNotificationCenter.defaultCenter addObserverForName:kChanged object:nil queue:NSOperationQueue.mainQueue usingBlock:^(NSNotification *note) {
            /* (this program's own stores were told when it saved) */
            if (![note.object isEqual:own]) [weakSelf _finchTell];
        }];
        [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(_finchSaved:) name:kChanged object:nil];
    }
    return self;
}

- (id)initWithAccessToEntityTypes:(EKEntityMask)entities
{
    if ((self = [self init]))
        for (EKEntityType entity = EKEntityTypeEvent; entity <= EKEntityTypeReminder; entity++)
            if (entities & 1UL << entity && FinchEKAccess(entity) == EKAuthorizationStatusNotDetermined) FinchEKRequestAccess(entity, NO, YES, nil);
    return self;
}

- (instancetype)initWithSources:(NSArray<EKSource *> *)sources
{
    if ((self = [self init])) _onlySources = [NSSet setWithArray:[sources valueForKey:@"sourceIdentifier"]];
    return self;
}

- (void)dealloc
{
    if (_observer) [NSDistributedNotificationCenter.defaultCenter removeObserver:_observer];
    [NSNotificationCenter.defaultCenter removeObserver:self];
}

- (void)_finchTell { [NSNotificationCenter.defaultCenter postNotificationName:EKEventStoreChangedNotification object:self userInfo:FinchEKChange()]; }
- (void)_finchSaved:(NSNotification *)note
{
    __weak EKEventStore *weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{ [weakSelf _finchTell]; });
}

- (void)requestFullAccessToEventsWithCompletion:(EKEventStoreRequestAccessCompletionHandler)completion { FinchEKRequestAccess(EKEntityTypeEvent, NO, NO, completion); }
- (void)requestWriteOnlyAccessToEventsWithCompletion:(EKEventStoreRequestAccessCompletionHandler)completion { FinchEKRequestAccess(EKEntityTypeEvent, YES, NO, completion); }
- (void)requestFullAccessToRemindersWithCompletion:(EKEventStoreRequestAccessCompletionHandler)completion { FinchEKRequestAccess(EKEntityTypeReminder, NO, NO, completion); }
- (void)requestAccessToEntityType:(EKEntityType)entity completion:(EKEventStoreRequestAccessCompletionHandler)completion { FinchEKRequestAccess(entity, NO, YES, completion); }

static BOOL can_read(EKEntityType entity) { return FinchEKAccess(entity) == EKAuthorizationStatusFullAccess; }
static BOOL can_add(EKEntityType entity) { return can_read(entity) || FinchEKAccess(entity) == EKAuthorizationStatusWriteOnly; }

/* --- the file --- */

static NSString *path(void) { return [FinchEKFolder(NO) stringByAppendingPathComponent:@"Calendars.plist"]; }

/* A new user's: a calendar for home and one for work, and a list of reminders. */
static NSDictionary *
beginning(void)
{
    NSString *source = NSUUID.UUID.UUIDString, *home = NSUUID.UUID.UUIDString, *work = NSUUID.UUID.UUIDString, *reminders = NSUUID.UUID.UUIDString;
    NSDictionary *(^calendar)(NSString *, NSString *, int, NSArray *) = ^(NSString *identifier, NSString *title, int entity, NSArray *color) {
        return @{ kID : identifier, @"title" : title, kEntity : @(entity), @"source" : source, @"color" : color, @"order" : @([title isEqual:@"Work"]) };
    };
    return @{
        @"version" : @1, kID : NSUUID.UUID.UUIDString,
        kSources : @{ source : @{ kID : source, @"title" : @"On My Mac", @"type" : @(EKSourceTypeLocal) } },
        kCalendars : @{ home : calendar(home, @"Home", 0, @[ @0.1, @0.55, @0.95, @1 ]), work : calendar(work, @"Work", 0, @[ @0.35, @0.75, @0.25, @1 ]),
                        reminders : calendar(reminders, @"Reminders", 1, @[ @1, @0.55, @0.1, @1 ]) },
        kItems : @{}, kDefaults : @{ @"0" : home, @"1" : reminders },
    };
}

static BOOL
is_store(NSDictionary *file)
{
    for (NSString *key in @[ kSources, kCalendars, kItems, kDefaults ])
        if (![file[key] isKindOfClass:[NSDictionary class]]) return NO;
    return [file[@"version"] isEqual:@1];
}

static int
lock(void)
{
    int fd = open([FinchEKFolder(YES) stringByAppendingPathComponent:@"Calendars.lock"].fileSystemRepresentation, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
    if (fd >= 0) flock(fd, LOCK_EX);
    return fd;
}

/* The file's contents; the first time that a program with access asks there is none, and it is made.
 * One without access has nothing of it, and leaves nothing behind. */
- (NSDictionary *)_finchFile
{
    if (!can_add(EKEntityTypeEvent) && !can_add(EKEntityTypeReminder)) return nil;
    struct stat info;
    if (stat(path().fileSystemRepresentation, &info) == 0) {
        if (_file && info.st_ino == _readNode && info.st_mtimespec.tv_sec == _readAt.tv_sec && info.st_mtimespec.tv_nsec == _readAt.tv_nsec) return _file;
        NSDictionary *file = [NSDictionary dictionaryWithContentsOfFile:path()];
        /* (one that isn't a store isn't written over) */
        if (!is_store(file)) return nil;
        _file = file;
        _readAt = info.st_mtimespec;
        _readNode = info.st_ino;
        return _file;
    }
    int fd = lock();
    if (fd < 0) return nil;
    BOOL isThere = access(path().fileSystemRepresentation, F_OK) == 0;
    BOOL ok = isThere || [self _finchWrite:beginning()];
    close(fd);
    return ok ? [self _finchFile] : nil;
}

- (BOOL)_finchWrite:(NSDictionary *)file
{
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:file format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    return [data writeToFile:path() options:NSDataWritingAtomic error:NULL] && chmod(path().fileSystemRepresentation, 0600) == 0;
}

/* The records of a kind as this store sees them. */
- (NSDictionary<NSString *, NSDictionary *> *)_finchAll:(NSString *)kind
{
    @synchronized(self) {
        NSDictionary *records = [self _finchFile][kind] ?: @{}, *staged = _staged[kind];
        if (!staged.count) return records;
        NSMutableDictionary *all = [records mutableCopy];
        [staged enumerateKeysAndObjectsUsingBlock:^(NSString *key, id record, BOOL *stop) { all[key] = record == NSNull.null ? nil : record; }];
        return all;
    }
}

- (BOOL)_finchCommit
{
    @synchronized(self) {
        if (![_staged[kCalendars] count] && ![_staged[kItems] count]) return YES;
        if (![self _finchFile]) return NO;
        int fd = lock();
        if (fd < 0) return NO;
        NSMutableDictionary *file = [[self _finchFile] mutableCopy];
        for (NSString *kind in @[ kCalendars, kItems ]) {
            NSMutableDictionary *records = [file[kind] mutableCopy];
            [_staged[kind] enumerateKeysAndObjectsUsingBlock:^(NSString *key, id record, BOOL *stop) { records[key] = record == NSNull.null ? nil : record; }];
            file[kind] = records;
        }
        BOOL ok = file[kItems] && [self _finchWrite:file];
        close(fd);
        if (!ok) return NO;
        [_staged[kCalendars] removeAllObjects];
        [_staged[kItems] removeAllObjects];
    }
    [NSNotificationCenter.defaultCenter postNotificationName:kChanged object:nil];
    [NSDistributedNotificationCenter.defaultCenter postNotificationName:kChanged object:@(getpid()).stringValue userInfo:nil deliverImmediately:YES];
    return YES;
}

/* Puts changes in, and commits them if they are to be; those of a commit that fails are gone. */
- (BOOL)_finchPut:(NSDictionary<NSString *, id> *)changes kind:(NSString *)kind commit:(BOOL)commit error:(NSError **)error
{
    @synchronized(self) {
        NSDictionary *before = [_staged[kind] copy];
        [_staged[kind] addEntriesFromDictionary:changes];
        if (!commit || [self _finchCommit]) return YES;
        [_staged[kind] setDictionary:before];
    }
    return fail(error, EKErrorInternalFailure);
}

- (BOOL)commit:(NSError **)error
{
    if (!can_add(EKEntityTypeEvent) && !can_add(EKEntityTypeReminder)) return fail(error, EKErrorEventStoreNotAuthorized);
    return [self _finchCommit] || fail(error, EKErrorInternalFailure);
}

- (void)reset
{
    @synchronized(self) {
        [_staged[kCalendars] removeAllObjects];
        [_staged[kItems] removeAllObjects];
        _file = nil;
    }
}

- (void)refreshSourcesIfNecessary {} /* (nothing is fetched from anywhere) */

/* --- sources and calendars --- */

- (NSString *)eventStoreIdentifier
{
    @synchronized(self) { return can_read(EKEntityTypeEvent) || can_read(EKEntityTypeReminder) ? [self _finchFile][kID] : nil; }
}

- (NSArray *)delegateSources { return nil; }
- (NSArray<EKSource *> *)sources
{
    NSMutableArray *sources = [NSMutableArray array];
    if (can_read(EKEntityTypeEvent) || can_read(EKEntityTypeReminder))
        for (NSDictionary *record in [self _finchAll:kSources].allValues)
            if (!_onlySources || [_onlySources containsObject:record[kID]]) [sources addObject:[[EKSource alloc] _initFinchWithStore:self record:record]];
    return sources;
}

- (EKSource *)_finchSource:(NSString *)identifier
{
    NSDictionary *record = identifier ? [self _finchAll:kSources][identifier] : nil;
    return record && (!_onlySources || [_onlySources containsObject:identifier]) ? [[EKSource alloc] _initFinchWithStore:self record:record] : nil;
}
- (EKSource *)sourceWithIdentifier:(NSString *)identifier
{
    return can_read(EKEntityTypeEvent) || can_read(EKEntityTypeReminder) ? [self _finchSource:identifier] : nil;
}

- (EKCalendar *)_finchCalendar:(NSString *)identifier
{
    NSDictionary *record = identifier ? [self _finchAll:kCalendars][identifier] : nil;
    if (!record || (_onlySources && ![_onlySources containsObject:record[@"source"] ?: @""])) return nil;
    EKCalendar *calendar = [[EKCalendar alloc] _initFinchWithStore:self record:record];
    calendar->_saved = [record copy];
    return calendar;
}

- (EKCalendar *)calendarWithIdentifier:(NSString *)identifier
{
    EKCalendar *calendar = [self _finchCalendar:identifier];
    return calendar && can_read([calendar->_record[kEntity] unsignedIntegerValue]) ? calendar : nil;
}

- (EKCalendar *)_finchDefault:(EKEntityType)entity
{
    if (!can_add(entity)) return nil;
    NSString *chosen;
    @synchronized(self) { chosen = [self _finchFile][kDefaults][@(entity).stringValue]; }
    return [self _finchCalendar:chosen] ?: [self _finchCalendars:entity].firstObject;
}
- (EKCalendar *)defaultCalendarForNewEvents { return [self _finchDefault:EKEntityTypeEvent]; }
- (EKCalendar *)defaultCalendarForNewReminders { return [self _finchDefault:EKEntityTypeReminder]; }

- (NSArray<EKCalendar *> *)_finchCalendars:(EKEntityType)entity
{
    NSMutableArray<EKCalendar *> *calendars = [NSMutableArray array];
    for (NSDictionary *record in [self _finchAll:kCalendars].allValues) {
        EKCalendar *calendar = [record[kEntity] unsignedIntegerValue] == entity ? [self _finchCalendar:record[kID]] : nil;
        if (calendar) [calendars addObject:calendar];
    }
    [calendars sortUsingComparator:^NSComparisonResult(EKCalendar *a, EKCalendar *b) {
        NSComparisonResult order = [a->_record[@"order"] ?: @1000 compare:b->_record[@"order"] ?: @1000];
        return order ?: [a.title localizedStandardCompare:b.title] ?: [a.calendarIdentifier compare:b.calendarIdentifier];
    }];
    return calendars;
}

- (NSArray<EKCalendar *> *)calendarsForEntityType:(EKEntityType)entity
{
    if (can_read(entity)) return [self _finchCalendars:entity];
    /* one that may only add events is shown where they go */
    EKCalendar *one = can_add(entity) ? [self _finchDefault:entity] : nil;
    return one ? @[ one ] : @[];
}

- (BOOL)saveCalendar:(EKCalendar *)calendar commit:(BOOL)commit error:(NSError **)error
{
    if (!calendar) return NO;
    EKEntityType entity = [calendar->_record[kEntity] unsignedIntegerValue];
    if (!calendar->_record[@"source"]) return fail(error, EKErrorCalendarHasNoSource);
    if (!can_read(entity)) return fail(error, EKErrorEventStoreNotAuthorized);
    if (calendar->_store != self) return fail(error, EKErrorObjectBelongsToDifferentStore);
    if (![self _finchSource:calendar->_record[@"source"]]) return fail(error, EKErrorCalendarHasNoSource);
    NSDictionary *record = [calendar->_record copy];
    if (![self _finchPut:@{ record[kID] : record } kind:kCalendars commit:commit error:error]) return NO;
    calendar->_saved = record;
    return YES;
}

- (BOOL)removeCalendar:(EKCalendar *)calendar commit:(BOOL)commit error:(NSError **)error
{
    if (!calendar) return NO;
    if (!can_read([calendar->_record[kEntity] unsignedIntegerValue])) return fail(error, EKErrorEventStoreNotAuthorized);
    if (calendar->_store != self) return fail(error, EKErrorObjectBelongsToDifferentStore);
    if (!calendar->_saved) return YES;
    NSString *identifier = calendar.calendarIdentifier;
    NSMutableDictionary *items = [NSMutableDictionary dictionary];
    [[self _finchAll:kItems] enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSDictionary *item, BOOL *stop) {
        if ([item[@"calendar"] isEqual:identifier]) items[key] = NSNull.null;
    }];
    if (![self _finchPut:items kind:kItems commit:NO error:error] || ![self _finchPut:@{ identifier : NSNull.null } kind:kCalendars commit:commit error:error]) return NO;
    calendar->_saved = nil;
    return YES;
}

/* --- items --- */

- (NSDictionary *)_finchItem:(NSString *)identifier { return identifier ? [self _finchAll:kItems][identifier] : nil; }

- (EKCalendarItem *)_finchObject:(NSDictionary *)record
{
    EKEntityType entity = [record[kEntity] unsignedIntegerValue];
    if (!record || !can_read(entity) || ![self _finchCalendar:record[@"calendar"]]) return nil;
    if (entity == EKEntityTypeReminder) return [[EKReminder alloc] _initFinchWithStore:self record:record entity:entity];
    EKEvent *event = [[EKEvent alloc] _initFinchWithStore:self record:record entity:entity];
    if (!event.hasRecurrenceRules) return event;
    return [event _finchOccurrencesFrom:NSDate.distantPast to:NSDate.distantFuture limit:1].firstObject;
}

- (EKCalendarItem *)calendarItemWithIdentifier:(NSString *)identifier { return [self _finchObject:[self _finchItem:identifier]]; }

- (NSArray<EKCalendarItem *> *)calendarItemsWithExternalIdentifier:(NSString *)identifier
{
    NSMutableArray *items = [NSMutableArray array];
    for (NSDictionary *record in [self _finchAll:kItems].allValues)
        if ([record[@"external"] isEqual:identifier]) {
            EKCalendarItem *item = [self _finchObject:record];
            if (item) [items addObject:item];
        }
    return items;
}

- (EKEvent *)eventWithIdentifier:(NSString *)identifier
{
    if (!can_read(EKEntityTypeEvent)) return nil;
    for (NSDictionary *record in [self _finchAll:kItems].allValues) {
        if ([record[kEntity] unsignedIntegerValue] != EKEntityTypeEvent || !record[@"external"] || [identifier rangeOfString:record[@"external"]].location == NSNotFound) continue;
        EKEvent *event = (EKEvent *)[self _finchObject:record];
        if ([event.eventIdentifier isEqual:identifier]) return event;
    }
    return nil;
}

- (NSPredicate *)predicateForEventsWithStartDate:(NSDate *)start endDate:(NSDate *)end calendars:(NSArray<EKCalendar *> *)calendars
{
    if (!start) [NSException raise:NSInvalidArgumentException format:@"*** -[EKEventStore predicateForEventsWithStartDate:endDate:calendars:]: startDate is nil"];
    if (!end) [NSException raise:NSInvalidArgumentException format:@"*** -[EKEventStore predicateForEventsWithStartDate:endDate:calendars:]: endDate is nil"];
    return predicate(wantedEvents, start, end, calendars);
}

- (NSArray<EKEvent *> *)eventsMatchingPredicate:(NSPredicate *)given
{
    FinchEKPredicate *wanted = checked(given);
    NSMutableArray<EKEvent *> *events = [NSMutableArray array];
    if (wanted->_wanted != wantedEvents || !can_read(EKEntityTypeEvent)) return events;
    /* four years are looked through at most, as documented */
    NSDate *last = [[NSCalendar calendarWithIdentifier:NSCalendarIdentifierGregorian] dateByAddingUnit:NSCalendarUnitYear value:4 toDate:wanted->_from options:0];
    NSDate *to = [wanted->_to compare:last] == NSOrderedDescending ? last : wanted->_to;
    for (NSDictionary *record in [self _finchAll:kItems].allValues) {
        if ([record[kEntity] unsignedIntegerValue] != EKEntityTypeEvent || (wanted->_calendars && ![wanted->_calendars containsObject:record[@"calendar"]]) || ![self _finchCalendar:record[@"calendar"]]) continue;
        EKEvent *event = [[EKEvent alloc] _initFinchWithStore:self record:record entity:EKEntityTypeEvent];
        [events addObjectsFromArray:[event _finchOccurrencesFrom:wanted->_from to:to]];
    }
    [events sortUsingComparator:^NSComparisonResult(EKEvent *a, EKEvent *b) { return [a compareStartDateWithEvent:b] ?: [a.calendarItemIdentifier compare:b.calendarItemIdentifier]; }];
    return events;
}

- (void)enumerateEventsMatchingPredicate:(NSPredicate *)given usingBlock:(EKEventSearchCallback)block
{
    BOOL stop = NO;
    for (EKEvent *event in [self eventsMatchingPredicate:given]) {
        block(event, &stop);
        if (stop) break;
    }
}

/* Whether an item may be saved in the calendar that it has. */
- (EKErrorCode)_finchCheck:(EKCalendarItem *)item entity:(EKEntityType)entity
{
    EKCalendar *calendar = item.calendar;
    if (!calendar) return EKErrorNoCalendar;
    if (!(calendar.allowedEntityTypes & 1UL << entity)) return entity == EKEntityTypeEvent ? EKErrorCalendarDoesNotAllowEvents : EKErrorCalendarDoesNotAllowReminders;
    return EKErrorLast;
}

static NSDate *excluded(EKEvent *event, NSDate *date)
{
    if (![event _finchFloats]) return date;
    NSTimeZone *greenwich = [NSTimeZone timeZoneForSecondsFromGMT:0];
    return [date dateByAddingTimeInterval:[NSTimeZone.defaultTimeZone secondsFromGMTForDate:date] - [greenwich secondsFromGMTForDate:date]];
}

/* The rules as they are up to a date, without it. */
static NSArray *
rules_until(NSArray<NSDictionary *> *rules, NSDate *date)
{
    NSMutableArray *ended = [NSMutableArray array];
    for (NSDictionary *rule in rules) {
        NSMutableDictionary *one = [rule mutableCopy];
        one[@"count"] = nil;
        one[@"until"] = [date dateByAddingTimeInterval:-1];
        [ended addObject:one];
    }
    return ended;
}

/* The changed occurrences of a series, from a date on. */
- (NSDictionary<NSString *, NSDictionary *> *)_finchChanged:(NSString *)series from:(NSDate *)date
{
    NSMutableDictionary *found = [NSMutableDictionary dictionary];
    [[self _finchAll:kItems] enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSDictionary *record, BOOL *stop) {
        if ([record[kSeries] isEqual:series] && (!date || [record[kOriginal] compare:date] != NSOrderedAscending)) found[key] = record;
    }];
    return found;
}

- (BOOL)saveEvent:(EKEvent *)event span:(EKSpan)span error:(NSError **)error { return [self saveEvent:event span:span commit:YES error:error]; }
- (BOOL)saveEvent:(EKEvent *)event span:(EKSpan)span commit:(BOOL)commit error:(NSError **)error
{
    if (!event) return NO;
    if (event->_store != self) return fail(error, EKErrorObjectBelongsToDifferentStore);
    if (!event.calendar) return fail(error, EKErrorNoCalendar);
    NSDate *start = event.startDate, *end = event.endDate;
    if (!start) return fail(error, EKErrorNoStartDate);
    if (!end) return fail(error, EKErrorNoEndDate);
    if ([start compare:end] == NSOrderedDescending) return fail(error, EKErrorDatesInverted);
    EKErrorCode wrong = [self _finchCheck:event entity:EKEntityTypeEvent];
    if (wrong != EKErrorLast) return fail(error, wrong);
    if (!(event->_saved ? can_read(EKEntityTypeEvent) : can_add(EKEntityTypeEvent))) return fail(error, EKErrorEventStoreNotAuthorized);
    if (span != EKSpanThisEvent && span != EKSpanFutureEvents) return fail(error, EKErrorInvalidSpan);
    for (EKRecurrenceRule *rule in event.recurrenceRules) {
        NSArray<NSDate *> *next = FinchOccurrences(rule, start, event.timeZone, start, NSDate.distantFuture, 3);
        for (NSUInteger i = 1; i < next.count; i++)
            if ([next[i] timeIntervalSinceDate:next[i - 1]] < [end timeIntervalSinceDate:start]) return fail(error, EKErrorDurationGreaterThanRecurrence);
    }

    Record *record = [event _finchRecord];
    NSDate *now = [NSDate dateWithTimeIntervalSinceReferenceDate:floor(NSDate.timeIntervalSinceReferenceDate)], *occurrence = [event _finchOccurrence];
    record[@"created"] = record[@"created"] ?: now;
    record[@"modified"] = now;
    NSMutableDictionary *changes = [NSMutableDictionary dictionary];
    NSDictionary *series = occurrence ? [self _finchItem:record[kID]] : nil;
    if (event->_saved && ![self _finchItem:record[kID]]) return fail(error, EKErrorEventNotMutable);
    if (series) {
        EKEvent *whole = [[EKEvent alloc] _initFinchWithStore:self record:series entity:EKEntityTypeEvent];
        NSTimeInterval later = [start timeIntervalSinceDate:occurrence];
        if (span == EKSpanThisEvent) {
            /* it leaves the series, which goes on without it */
            Record *rest = [series mutableCopy];
            rest[kExcluded] = [rest[kExcluded] ?: @[] arrayByAddingObject:excluded(whole, occurrence)];
            changes[series[kID]] = rest;
            record[kID] = NSUUID.UUID.UUIDString;
            record[kSeries] = series[kID];
            record[kOriginal] = occurrence;
            record[@"rules"] = @[];
            record[kExcluded] = nil;
            occurrence = nil;
        } else {
            BOOL isFirst = [occurrence isEqual:whole.startDate];
            NSMutableArray *kept = [NSMutableArray array], *moved = [NSMutableArray array];
            for (NSDate *date in series[kExcluded])
                if (!isFirst && [date compare:excluded(whole, occurrence)] == NSOrderedAscending) [kept addObject:date]; else [moved addObject:[date dateByAddingTimeInterval:later]];
            record[kExcluded] = moved.count ? moved : nil;
            if (!isFirst) {
                /* the series ends before it, and another one begins with it */
                Record *before = [series mutableCopy];
                before[@"rules"] = rules_until(series[@"rules"], occurrence);
                before[kExcluded] = kept.count ? kept : nil;
                changes[series[kID]] = before;
                record[kID] = record[@"external"] = NSUUID.UUID.UUIDString;
                NSMutableArray *rules = [NSMutableArray array];
                for (NSDictionary *rule in record[@"rules"]) {
                    Record *one = [rule mutableCopy];
                    if (one[@"count"] && [series[@"rules"] containsObject:rule]) {
                        NSUInteger past = FinchOccurrences([EKRecurrenceRule _finchRule:rule], whole.startDate, whole.timeZone, whole.startDate, occurrence, 0).count;
                        one[@"count"] = @(MAX([one[@"count"] integerValue] - (NSInteger)past, 1));
                    }
                    [rules addObject:one];
                }
                record[@"rules"] = rules;
            }
            [[self _finchChanged:series[kID] from:occurrence] enumerateKeysAndObjectsUsingBlock:^(NSString *key, NSDictionary *one, BOOL *stop) {
                Record *changed = [one mutableCopy];
                changed[kSeries] = changed[@"external"] = record[kID];
                changed[kOriginal] = [one[kOriginal] dateByAddingTimeInterval:later];
                changes[key] = changed;
            }];
            occurrence = start;
        }
    }
    changes[record[kID]] = record;
    if (![self _finchPut:changes kind:kItems commit:commit error:error]) return NO;
    event->_saved = [record copy];
    [event _finchSetRecord:record];
    [event _finchSetOccurrence:event.hasRecurrenceRules ? occurrence ?: start : nil];
    return YES;
}

- (BOOL)removeEvent:(EKEvent *)event span:(EKSpan)span error:(NSError **)error { return [self removeEvent:event span:span commit:YES error:error]; }
- (BOOL)removeEvent:(EKEvent *)event span:(EKSpan)span commit:(BOOL)commit error:(NSError **)error
{
    if (!event) return NO;
    if (!can_read(EKEntityTypeEvent)) return fail(error, EKErrorEventStoreNotAuthorized);
    if (event->_store != self) return fail(error, EKErrorObjectBelongsToDifferentStore);
    if (span != EKSpanThisEvent && span != EKSpanFutureEvents) return fail(error, EKErrorInvalidSpan);
    NSString *identifier = event.calendarItemIdentifier;
    NSDictionary *record = [self _finchItem:identifier];
    if (!event->_saved || !record) return YES;
    NSMutableDictionary *changes = [NSMutableDictionary dictionary];
    NSDate *occurrence = [event _finchOccurrence];
    if (occurrence) {
        EKEvent *whole = [[EKEvent alloc] _initFinchWithStore:self record:record entity:EKEntityTypeEvent];
        Record *rest = [record mutableCopy];
        if (span == EKSpanThisEvent) rest[kExcluded] = [rest[kExcluded] ?: @[] arrayByAddingObject:excluded(whole, occurrence)];
        else {
            rest[@"rules"] = rules_until(record[@"rules"], occurrence);
            for (NSString *key in [self _finchChanged:identifier from:occurrence]) changes[key] = NSNull.null;
        }
        whole = [[EKEvent alloc] _initFinchWithStore:self record:rest entity:EKEntityTypeEvent];
        BOOL isEmpty = (span == EKSpanFutureEvents && [occurrence isEqual:whole.startDate]) || ![whole _finchOccurrencesFrom:NSDate.distantPast to:NSDate.distantFuture limit:1].count;
        changes[identifier] = isEmpty && ![self _finchChanged:identifier from:nil].count ? NSNull.null : isEmpty && span == EKSpanFutureEvents ? NSNull.null : rest;
    } else changes[identifier] = NSNull.null;
    if (![self _finchPut:changes kind:kItems commit:commit error:error]) return NO;
    event->_saved = nil;
    return YES;
}

/* --- reminders --- */

- (NSPredicate *)predicateForRemindersInCalendars:(NSArray<EKCalendar *> *)calendars { return predicate(wantedReminders, nil, nil, calendars); }
- (NSPredicate *)predicateForIncompleteRemindersWithDueDateStarting:(NSDate *)start ending:(NSDate *)end calendars:(NSArray<EKCalendar *> *)calendars
{
    return predicate(wantedOpen, start, end, calendars);
}
- (NSPredicate *)predicateForCompletedRemindersWithCompletionDateStarting:(NSDate *)start ending:(NSDate *)end calendars:(NSArray<EKCalendar *> *)calendars
{
    return predicate(wantedDone, start, end, calendars);
}

- (id)fetchRemindersMatchingPredicate:(NSPredicate *)given completion:(void (^)(NSArray<EKReminder *> *))completion
{
    FinchEKPredicate *wanted = checked(given);
    FinchEKFetch *fetch = [[FinchEKFetch alloc] init];
    completion = [completion copy];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_USER_INITIATED, 0), ^{
        NSMutableArray<EKReminder *> *reminders = [NSMutableArray array];
        if (can_read(EKEntityTypeReminder))
            for (NSDictionary *record in [self _finchAll:kItems].allValues) {
                if ([record[kEntity] unsignedIntegerValue] != EKEntityTypeReminder) continue;
                EKReminder *reminder = (EKReminder *)[self _finchObject:record];
                if (reminder && [wanted evaluateWithObject:reminder]) [reminders addObject:reminder];
            }
        [reminders sortUsingComparator:^NSComparisonResult(EKReminder *a, EKReminder *b) { return [a.creationDate compare:b.creationDate] ?: [a.calendarItemIdentifier compare:b.calendarItemIdentifier]; }];
        BOOL isCancelled;
        @synchronized(fetch) { isCancelled = fetch->_isCancelled; }
        if (!isCancelled) completion(reminders);
    });
    return fetch;
}

- (void)cancelFetchRequest:(id)identifier
{
    if (![identifier isKindOfClass:[FinchEKFetch class]]) return;
    @synchronized(identifier) { ((FinchEKFetch *)identifier)->_isCancelled = YES; }
}

- (BOOL)saveReminder:(EKReminder *)reminder commit:(BOOL)commit error:(NSError **)error
{
    if (!reminder) return NO;
    if (!can_read(EKEntityTypeReminder)) return fail(error, EKErrorEventStoreNotAuthorized);
    if (reminder->_store != self) return fail(error, EKErrorObjectBelongsToDifferentStore);
    EKErrorCode wrong = [self _finchCheck:reminder entity:EKEntityTypeReminder];
    if (wrong != EKErrorLast) return fail(error, wrong);
    if (reminder.priority > 9) return fail(error, EKErrorPriorityIsInvalid);
    if (reminder.hasRecurrenceRules && !reminder.dueDateComponents) return fail(error, EKErrorRecurringReminderRequiresDueDate);
    Record *record = [reminder _finchRecord];
    NSDate *now = [NSDate dateWithTimeIntervalSinceReferenceDate:floor(NSDate.timeIntervalSinceReferenceDate)];
    record[@"created"] = record[@"created"] ?: now;
    record[@"modified"] = now;
    if (![self _finchPut:@{ record[kID] : record } kind:kItems commit:commit error:error]) return NO;
    reminder->_saved = [record copy];
    [reminder _finchSetRecord:record];
    return YES;
}

- (BOOL)removeReminder:(EKReminder *)reminder commit:(BOOL)commit error:(NSError **)error
{
    if (!reminder.isNew && !can_read(EKEntityTypeReminder)) return fail(error, EKErrorEventStoreNotAuthorized);
    if (!reminder || reminder.isNew) return NO;
    if (reminder->_store != self) return fail(error, EKErrorObjectBelongsToDifferentStore);
    if (![self _finchPut:@{ reminder.calendarItemIdentifier : NSNull.null } kind:kItems commit:commit error:error]) return NO;
    reminder->_saved = nil;
    return YES;
}

@end
