/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-eventkit-store-test: Finch's calendar store in a fresh home, by itself (Apple's asks the user
 * for access, so it isn't run against that; compare with eventkit-store-test.expected). Access as it
 * was answered before, calendars, events, series and their changed and removed occurrences, reminders,
 * what isn't committed, and what another store and another program see.
 *
 * Nobody is asked anything: it has no usage description, and so can't. With "watch" it hears of
 * another program's changes instead, which needs Finch's distnoted (in the VM).
 *
 *   finch-eventkit-store-test [watch]
 */
#import <EventKit/EventKit.h>
#include <dlfcn.h>
#include <spawn.h>
#include <stdlib.h>
#include <sys/stat.h>
#include <sys/wait.h>
#include <unistd.h>

extern char **environ;

static void
out(NSString *format, ...)
{
    va_list ap;
    va_start(ap, format);
    printf("%s\n", [[NSString alloc] initWithFormat:format arguments:ap].UTF8String);
    va_end(ap);
}

static NSString *text(NSError *e) { return e ? [NSString stringWithFormat:@"error %ld", (long)e.code] : @"no error"; }

static NSDate *
date(NSString *s)
{
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = @"yyyy-MM-dd HH:mm";
    return [f dateFromString:s];
}
static NSString *
when(NSDate *d)
{
    if (!d) return @"-";
    NSDateFormatter *f = [[NSDateFormatter alloc] init];
    f.locale = [NSLocale localeWithLocaleIdentifier:@"en_US_POSIX"];
    f.dateFormat = @"MM-dd HH:mm";
    return [f stringFromDate:d];
}

static NSString *folder(void) { return [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Finch"]; }

/* The answer as the user would have given it. */
static void
answer(EKAuthorizationStatus events, EKAuthorizationStatus reminders)
{
    NSString *program = NSBundle.mainBundle.bundleIdentifier ?: NSBundle.mainBundle.executablePath.stringByResolvingSymlinksInPath;
    [NSFileManager.defaultManager createDirectoryAtPath:folder() withIntermediateDirectories:YES attributes:nil error:NULL];
    [@{ @"kTCCServiceCalendar" : @{ program : @(events) }, @"kTCCServiceReminders" : @{ program : @(reminders) } }
        writeToFile:[folder() stringByAppendingPathComponent:@"Privacy.plist"] atomically:YES];
}

static void
request(NSString *what, void (^ask)(EKEventStoreRequestAccessCompletionHandler))
{
    dispatch_semaphore_t done = dispatch_semaphore_create(0);
    ask(^(BOOL granted, NSError *error) {
        out(@"%@: granted %d %@", what, granted, text(error));
        dispatch_semaphore_signal(done);
    });
    dispatch_semaphore_wait(done, DISPATCH_TIME_FOREVER);
}

static void
show(EKEventStore *store, NSString *what)
{
    NSPredicate *p = [store predicateForEventsWithStartDate:date(@"2026-03-01 00:00") endDate:date(@"2026-05-01 00:00") calendars:nil];
    NSMutableArray *a = [NSMutableArray array];
    for (EKEvent *e in [store eventsMatchingPredicate:p])
        [a addObject:[NSString stringWithFormat:@"%@ %@-%@%@%@", e.title, when(e.startDate), [when(e.endDate) substringFromIndex:6], e.isDetached ? @" changed" : @"", e.isAllDay ? @" all day" : @""]];
    out(@"%@: %@", what, a.count ? [a componentsJoinedByString:@", "] : @"none");
}

static EKEvent *
one(EKEventStore *store, NSString *start)
{
    NSDate *d = date(start);
    for (EKEvent *e in [store eventsMatchingPredicate:[store predicateForEventsWithStartDate:d endDate:[d dateByAddingTimeInterval:60] calendars:nil]])
        if ([e.startDate isEqual:d]) return e;
    return nil;
}

static EKEvent *
make(EKEventStore *store, NSString *title, NSString *start, NSTimeInterval length, EKRecurrenceRule *rule)
{
    EKEvent *e = [EKEvent eventWithEventStore:store];
    e.title = title;
    e.startDate = date(start);
    e.endDate = [e.startDate dateByAddingTimeInterval:length];
    e.calendar = store.defaultCalendarForNewEvents;
    if (rule) [e addRecurrenceRule:rule];
    return e;
}

static NSArray<EKReminder *> *
fetch(EKEventStore *store, NSPredicate *p)
{
    __block NSArray *found;
    [store fetchRemindersMatchingPredicate:p completion:^(NSArray *reminders) { found = reminders; }];
    while (!found) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.01]];
    return found;
}
static NSString *titles(NSArray *items) { return [[[items valueForKey:@"title"] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@", "]; }

static void
access_first(void)
{
    EKEventStore *store = [[EKEventStore alloc] init];
    out(@"status %ld %ld", (long)[EKEventStore authorizationStatusForEntityType:0], (long)[EKEventStore authorizationStatusForEntityType:1]);
    /* nothing that a program without access tries leaves a file */
    [store calendarsForEntityType:0];
    [store calendarWithIdentifier:@"x"];
    [store sourceWithIdentifier:@"x"];
    [store eventWithIdentifier:@"x"];
    [store calendarItemWithIdentifier:@"x"];
    [store calendarItemsWithExternalIdentifier:@"x"];
    [store eventsMatchingPredicate:[store predicateForEventsWithStartDate:date(@"2026-03-01 00:00") endDate:date(@"2026-05-01 00:00") calendars:nil]];
    (void)[[EKEventStore alloc] initWithSources:@[]].sources;
    EKCalendar *mine = [EKCalendar calendarForEntityType:EKEntityTypeEvent eventStore:store];
    [store saveCalendar:mine commit:YES error:NULL];
    [store removeCalendar:mine commit:YES error:NULL];
    EKEvent *none = make(store, @"None", @"2026-03-02 09:00", 3600, nil);
    [none refresh];
    none.calendar = mine;
    [store saveEvent:none span:EKSpanThisEvent error:NULL];
    [store removeEvent:none span:EKSpanThisEvent error:NULL];
    [store commit:NULL];
    [store reset];
    out(@"without access no file: %d", access(folder().fileSystemRepresentation, F_OK) != 0);
    /* (this program doesn't say what it wants them for, so it can't ask) */
    request(@"events", ^(id done) { [store requestFullAccessToEventsWithCompletion:done]; });
    out(@"status %ld", (long)[EKEventStore authorizationStatusForEntityType:0]);

    answer(EKAuthorizationStatusDenied, EKAuthorizationStatusDenied);
    request(@"events, refused before", ^(id done) { [store requestFullAccessToEventsWithCompletion:done]; });
    request(@"reminders, refused before", ^(id done) { [store requestFullAccessToRemindersWithCompletion:done]; });
    out(@"calendars %lu", (unsigned long)[store calendarsForEntityType:0].count);

    answer(EKAuthorizationStatusWriteOnly, EKAuthorizationStatusNotDetermined);
    request(@"adding events", ^(id done) { [store requestWriteOnlyAccessToEventsWithCompletion:done]; });
    out(@"calendars %@ sources %lu id %@", titles([store calendarsForEntityType:0]), (unsigned long)store.sources.count, store.eventStoreIdentifier);
    NSError *error = nil;
    EKEvent *e = make(store, @"Added", @"2026-03-02 09:00", 3600, nil);
    BOOL ok = [store saveEvent:e span:EKSpanThisEvent error:&error];
    out(@"saved %d %@", ok, text(error));
    show(store, @"but not seen");
    ok = [store removeEvent:e span:EKSpanThisEvent error:&error];
    out(@"nor removed %d %@", ok, text(error));

    answer(EKAuthorizationStatusFullAccess, EKAuthorizationStatusFullAccess);
    request(@"events, allowed before", ^(id done) { [store requestFullAccessToEventsWithCompletion:done]; });
    show(store, @"now seen");
    ok = [store removeEvent:one(store, @"2026-03-02 09:00") span:EKSpanThisEvent error:NULL];
    show(store, @"removed");
}

static void
calendars(EKEventStore *store)
{
    out(@"id %d source %@ type %ld calendars %@ lists %@", store.eventStoreIdentifier.length > 0, store.sources.firstObject.title, (long)store.sources.firstObject.sourceType,
        titles([store calendarsForEntityType:0]), titles([store calendarsForEntityType:1]));
    out(@"defaults %@ %@", store.defaultCalendarForNewEvents.title, store.defaultCalendarForNewReminders.title);
    EKCalendar *k = [EKCalendar calendarForEntityType:EKEntityTypeEvent eventStore:store];
    k.title = @"Garden";
    NSError *error = nil;
    BOOL ok = [store saveCalendar:k commit:YES error:&error];
    out(@"without a source %d %@", ok, text(error));
    k.source = store.sources.firstObject;
    error = nil;
    ok = [store saveCalendar:k commit:YES error:&error];
    out(@"saved %d %@ new %d changed %d", ok, text(error), k.isNew, k.hasChanges);
    EKEventStore *other = [[EKEventStore alloc] init];
    EKCalendar *there = [other calendarWithIdentifier:k.calendarIdentifier];
    out(@"in another store %@ equal %d availabilities %lu of the source %lu", there.title, [there isEqual:k], (unsigned long)there.supportedEventAvailabilities,
        (unsigned long)[there.source calendarsForEntityType:0].count);
    there.title = @"Yard";
    out(@"changed %d", there.hasChanges);
    [other saveCalendar:there commit:YES error:NULL];
    out(@"before %@ refresh %d after %@", k.title, [k refresh], k.title);
    EKEvent *e = make(store, @"Digging", @"2026-03-03 10:00", 3600, nil);
    e.calendar = k;
    e.availability = EKEventAvailabilityFree;
    [store saveEvent:e span:EKSpanThisEvent error:NULL];
    show(store, @"with an event");
    out(@"availability %ld", (long)one(store, @"2026-03-03 10:00").availability);
    out(@"in its calendar %lu, in another %lu",
        (unsigned long)[store eventsMatchingPredicate:[store predicateForEventsWithStartDate:date(@"2026-03-01 00:00") endDate:date(@"2026-04-01 00:00") calendars:@[ k ]]].count,
        (unsigned long)[store eventsMatchingPredicate:[store predicateForEventsWithStartDate:date(@"2026-03-01 00:00") endDate:date(@"2026-04-01 00:00")
                                                                                 calendars:@[ store.defaultCalendarForNewEvents ]]].count);
    ok = [store removeCalendar:k commit:YES error:&error];
    out(@"removed %d, left %@", ok, titles([store calendarsForEntityType:0]));
    show(store, @"its events");
}

static void
events(EKEventStore *store)
{
    EKEvent *e = make(store, @"Dentist", @"2026-03-04 15:00", 1800, nil);
    e.location = @"Main Street";
    e.notes = @"Bring the card";
    e.URL = [NSURL URLWithString:@"https://example.com/d"];
    [e addAlarm:[EKAlarm alarmWithRelativeOffset:-900]];
    out(@"changed %d id %@", e.hasChanges, e.eventIdentifier);
    BOOL ok = [store saveEvent:e span:EKSpanThisEvent error:NULL];
    out(@"saved %d changed %d new %d id %d dates %d %d", ok, e.hasChanges, e.isNew, e.eventIdentifier != nil, e.creationDate != nil, e.lastModifiedDate != nil);
    EKEventStore *other = [[EKEventStore alloc] init];
    EKEvent *f = [other eventWithIdentifier:e.eventIdentifier];
    out(@"read %@ at %@, %@, %@, alarm %.0f, %@, equal %d", f.title, f.location, f.notes, f.URL, f.alarms.firstObject.relativeOffset, when(f.startDate), [f isEqual:e]);
    out(@"by item %d by external %lu", [[store calendarItemWithIdentifier:e.calendarItemIdentifier] isEqual:e], (unsigned long)[store calendarItemsWithExternalIdentifier:e.calendarItemExternalIdentifier].count);
    f.title = @"Dentist, moved";
    f.startDate = date(@"2026-03-05 15:00");
    f.endDate = date(@"2026-03-05 15:30");
    [other saveEvent:f span:EKSpanThisEvent error:NULL];
    e.notes = @"mine";
    out(@"mine %@ changed %d", e.title, e.hasChanges);
    ok = [e refresh];
    out(@"refresh %d %@ %@ %@", ok, e.title, when(e.startDate), e.notes);
    e.title = @"x";
    [e reset];
    out(@"reset %@ %d", e.title, e.hasChanges);
    [store removeEvent:e span:EKSpanThisEvent error:NULL];
    out(@"removed: refresh %d found %@", [f refresh], [store eventWithIdentifier:f.eventIdentifier]);
    NSError *error = nil;
    ok = [other saveEvent:f span:EKSpanThisEvent error:&error];
    out(@"saving what is gone %d %@", ok, text(error));

    /* whole days are days wherever the user is */
    e = make(store, @"Holiday", @"2026-03-06 12:00", 86400, nil);
    e.allDay = YES;
    [store saveEvent:e span:EKSpanThisEvent error:NULL];
    show(store, @"in Paris");
    [NSTimeZone setDefaultTimeZone:[NSTimeZone timeZoneWithName:@"America/New_York"]];
    show(store, @"in New York");
    [NSTimeZone setDefaultTimeZone:[NSTimeZone timeZoneWithName:@"Europe/Paris"]];
    [store removeEvent:one(store, @"2026-03-06 00:00") span:EKSpanThisEvent error:NULL];

    e = make(store, @"Too long", @"2026-03-04 15:00", 2 * 86400, [[EKRecurrenceRule alloc] initRecurrenceWithFrequency:EKRecurrenceFrequencyDaily interval:1 end:nil]);
    error = nil;
    ok = [store saveEvent:e span:EKSpanThisEvent error:&error];
    out(@"longer than its rule %d %@", ok, text(error));
}

static void
series(EKEventStore *store)
{
    EKRecurrenceRule *weekly = [[EKRecurrenceRule alloc] initRecurrenceWithFrequency:EKRecurrenceFrequencyWeekly interval:1 end:[EKRecurrenceEnd recurrenceEndWithOccurrenceCount:7]];
    EKEvent *e = make(store, @"Class", @"2026-03-10 18:00", 3600, weekly);
    [store saveEvent:e span:EKSpanFutureEvents error:NULL];
    show(store, @"series"); /* over the clocks' change, at the same hour */

    EKEvent *third = one(store, @"2026-03-24 18:00");
    out(@"occurrence %@ of the same item %d equal %d", when(third.occurrenceDate), [third.calendarItemIdentifier isEqual:e.calendarItemIdentifier], [third isEqual:e]);
    third.title = @"Exam";
    third.startDate = date(@"2026-03-25 17:00");
    third.endDate = date(@"2026-03-25 19:00");
    [store saveEvent:third span:EKSpanThisEvent error:NULL];
    show(store, @"one changed");
    out(@"it was to be %@, detached %d, rules %lu", when(third.occurrenceDate), third.isDetached, (unsigned long)third.recurrenceRules.count);

    [store removeEvent:one(store, @"2026-03-17 18:00") span:EKSpanThisEvent error:NULL];
    show(store, @"one removed");

    EKEvent *fifth = one(store, @"2026-04-07 18:00");
    fifth.title = @"Class II";
    fifth.startDate = date(@"2026-04-07 19:00");
    fifth.endDate = date(@"2026-04-07 20:00");
    [store saveEvent:fifth span:EKSpanFutureEvents error:NULL];
    show(store, @"changed from there on");

    [store removeEvent:one(store, @"2026-04-14 19:00") span:EKSpanFutureEvents error:NULL];
    show(store, @"removed from there on");
    [store removeEvent:one(store, @"2026-03-10 18:00") span:EKSpanFutureEvents error:NULL];
    show(store, @"the first removed, and on");
    for (EKEvent *left in [store eventsMatchingPredicate:[store predicateForEventsWithStartDate:date(@"2026-03-01 00:00") endDate:date(@"2026-06-01 00:00") calendars:nil]])
        [store removeEvent:left span:EKSpanFutureEvents error:NULL];
    show(store, @"all removed");

    e = make(store, @"Birthday", @"2024-04-20 00:00", 3600, [[EKRecurrenceRule alloc] initRecurrenceWithFrequency:EKRecurrenceFrequencyYearly interval:1 end:nil]);
    e.allDay = YES;
    [store saveEvent:e span:EKSpanThisEvent error:NULL];
    show(store, @"whole days, yearly");
    [store removeEvent:one(store, @"2026-04-20 00:00") span:EKSpanThisEvent error:NULL];
    show(store, @"not this year");
    out(@"but the next %d", one(store, @"2027-04-20 00:00") != nil);
    [store removeEvent:one(store, @"2024-04-20 00:00") span:EKSpanFutureEvents error:NULL];
    out(@"gone %d", one(store, @"2027-04-20 00:00") == nil);
}

static void
uncommitted(EKEventStore *store)
{
    EKEventStore *other = [[EKEventStore alloc] init];
    [store saveEvent:make(store, @"Draft", @"2026-03-12 09:00", 3600, nil) span:EKSpanThisEvent commit:NO error:NULL];
    show(store, @"mine");
    show(other, @"another's");
    [store reset];
    show(store, @"after a reset");
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]]; /* (what was saved before) */
    __block int told = 0, others = 0;
    id a = [NSNotificationCenter.defaultCenter addObserverForName:EKEventStoreChangedNotification object:store queue:nil usingBlock:^(NSNotification *n) { told++; }];
    id b = [NSNotificationCenter.defaultCenter addObserverForName:EKEventStoreChangedNotification object:other queue:nil usingBlock:^(NSNotification *n) { others++; }];
    [store saveEvent:make(store, @"One", @"2026-03-12 09:00", 3600, nil) span:EKSpanThisEvent commit:NO error:NULL];
    [store saveEvent:make(store, @"Two", @"2026-03-13 09:00", 3600, nil) span:EKSpanThisEvent commit:NO error:NULL];
    BOOL ok = [store commit:NULL];
    [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
    out(@"commit %d told %d %d", ok, told, others);
    [NSNotificationCenter.defaultCenter removeObserver:a];
    [NSNotificationCenter.defaultCenter removeObserver:b];
    show(other, @"another's");
    [store removeEvent:one(store, @"2026-03-12 09:00") span:EKSpanThisEvent commit:NO error:NULL];
    [store removeEvent:one(store, @"2026-03-13 09:00") span:EKSpanThisEvent commit:YES error:NULL];
    show(other, @"both removed");
}

static NSDateComponents *
day(NSInteger day)
{
    NSDateComponents *c = [[NSDateComponents alloc] init];
    c.year = 2026;
    c.month = 3;
    c.day = day;
    return c;
}

static void
reminders(EKEventStore *store)
{
    NSError *error = nil;
    BOOL ok;
    for (int i = 0; i < 4; i++) {
        EKReminder *r = [EKReminder reminderWithEventStore:store];
        r.title = @[ @"Milk", @"Bread", @"Taxes", @"Someday" ][i];
        r.calendar = store.defaultCalendarForNewReminders;
        r.priority = i;
        if (i < 3) r.dueDateComponents = day(10 * (i + 1));
        [store saveReminder:r commit:NO error:NULL];
    }
    ok = [store commit:&error];
    out(@"commit %d %@", ok, text(error));
    out(@"all: %@", titles(fetch(store, [store predicateForRemindersInCalendars:nil])));
    out(@"due by the 20th: %@", titles(fetch(store, [store predicateForIncompleteRemindersWithDueDateStarting:nil ending:date(@"2026-03-20 12:00") calendars:nil])));
    out(@"due after the 15th: %@", titles(fetch(store, [store predicateForIncompleteRemindersWithDueDateStarting:date(@"2026-03-15 00:00") ending:nil calendars:nil])));
    EKReminder *r = nil;
    for (EKReminder *each in fetch(store, [store predicateForRemindersInCalendars:nil])) if ([each.title isEqual:@"Bread"]) r = each;
    r.completed = YES;
    [store saveReminder:r commit:YES error:NULL];
    out(@"to do: %@", titles(fetch(store, [store predicateForIncompleteRemindersWithDueDateStarting:nil ending:nil calendars:nil])));
    out(@"done: %@", titles(fetch(store, [store predicateForCompletedRemindersWithCompletionDateStarting:[NSDate dateWithTimeIntervalSinceNow:-60] ending:nil calendars:nil])));
    out(@"done before: %@", titles(fetch(store, [store predicateForCompletedRemindersWithCompletionDateStarting:nil ending:[NSDate dateWithTimeIntervalSinceNow:-60] calendars:nil])));
    out(@"in no list: %@", titles(fetch(store, [store predicateForRemindersInCalendars:@[]])));

    r.priority = 12;
    ok = [store saveReminder:r commit:YES error:&error];
    out(@"priority 12 %d %@", ok, text(error));
    r.priority = 9;
    r.dueDateComponents = nil;
    [r addRecurrenceRule:[[EKRecurrenceRule alloc] init]];
    ok = [store saveReminder:r commit:YES error:&error];
    out(@"repeats without a date %d %@", ok, text(error));
    r.calendar = store.defaultCalendarForNewEvents;
    ok = [store saveReminder:r commit:YES error:&error];
    out(@"in a calendar %d %@", ok, text(error));
    for (EKReminder *each in fetch(store, [store predicateForRemindersInCalendars:nil])) [store removeReminder:each commit:YES error:NULL];
    out(@"left: %@", titles(fetch(store, [store predicateForRemindersInCalendars:nil])));
}

/* Many programs at once: none loses another's events. */
static void
programs(EKEventStore *store, const char *self)
{
    pid_t pids[6];
    for (int i = 0; i < 6; i++) {
        char number[8];
        snprintf(number, sizeof number, "%d", i);
        char *arguments[] = { (char *)self, "add", number, NULL };
        if (posix_spawn(&pids[i], self, NULL, NULL, arguments, environ)) pids[i] = -1;
    }
    int failed = 0;
    for (int i = 0; i < 6; i++) {
        int status = 1;
        if (pids[i] < 0 || waitpid(pids[i], &status, 0) < 0 || status) failed++;
    }
    NSArray *all = [store eventsMatchingPredicate:[store predicateForEventsWithStartDate:date(@"2026-06-01 00:00") endDate:date(@"2026-08-01 00:00") calendars:nil]];
    out(@"programs that failed %d, events %lu", failed, (unsigned long)all.count);
}

static int
add(int number)
{
    EKEventStore *store = [[EKEventStore alloc] init];
    for (int i = 0; i < 10; i++)
        if (![store saveEvent:make(store, [NSString stringWithFormat:@"%d %d", number, i], [NSString stringWithFormat:@"2026-06-%02d 0%d:00", 1 + i, number], 600, nil) span:EKSpanThisEvent error:NULL]) return 1;
    return 0;
}

static int
watch(const char *self)
{
    answer(EKAuthorizationStatusFullAccess, EKAuthorizationStatusFullAccess);
    EKEventStore *store = [[EKEventStore alloc] init];
    __block int told = 0;
    [NSNotificationCenter.defaultCenter addObserverForName:EKEventStoreChangedNotification object:store queue:nil usingBlock:^(NSNotification *n) { told++; }];
    char *arguments[] = { (char *)self, "add", "0", NULL };
    pid_t pid;
    if (posix_spawn(&pid, self, NULL, NULL, arguments, environ)) return 1;
    for (int i = 0; i < 1000 && told < 10; i++) [NSRunLoop.mainRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:0.02]];
    out(@"told of another program's changes: %d", told);
    return told != 10;
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        Dl_info image;
        dladdr((__bridge void *)[EKEventStore class], &image);
        if (!strncmp(image.dli_fname, "/System/", 8) && access("/usr/libexec/finch-distnoted", F_OK)) {
            fprintf(stderr, "this is Apple's EventKit: not run\n");
            return 1;
        }
        [NSTimeZone setDefaultTimeZone:[NSTimeZone timeZoneWithName:@"Europe/Paris"]];
        if (argc > 2 && !strcmp(argv[1], "add")) return add(atoi(argv[2]));
        if (!getenv("FINCH_EVENTKIT_HOME")) {
            /* again, with a home of its own from the start */
            char home[] = "/tmp/finch-eventkit.XXXXXX";
            if (!mkdtemp(home)) return 1;
            setenv("FINCH_EVENTKIT_HOME", home, 1);
            setenv("CFFIXED_USER_HOME", home, 1);
            setenv("HOME", home, 1);
            pid_t pid;
            int status = 1;
            if (!posix_spawn(&pid, argv[0], NULL, NULL, argv, environ)) waitpid(pid, &status, 0);
            [NSFileManager.defaultManager removeItemAtPath:@(home) error:NULL];
            return status != 0;
        }
        if (![NSHomeDirectory() isEqual:@(getenv("FINCH_EVENTKIT_HOME"))]) return 1;
        if (argc > 1 && !strcmp(argv[1], "watch")) return watch(argv[0]);
        access_first();
        EKEventStore *store = [[EKEventStore alloc] init];
        calendars(store);
        events(store);
        series(store);
        uncommitted(store);
        reminders(store);
        programs(store, argv[0]);
        struct stat info;
        stat([folder() stringByAppendingPathComponent:@"Calendars.plist"].fileSystemRepresentation, &info);
        out(@"mode %o", info.st_mode & 0777);
        /* a file that isn't a store stays as it is */
        [@"mine" writeToFile:[folder() stringByAppendingPathComponent:@"Calendars.plist"] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        store = [[EKEventStore alloc] init];
        out(@"another's file: calendars %lu, kept %d", (unsigned long)[store calendarsForEntityType:0].count,
            [[NSString stringWithContentsOfFile:[folder() stringByAppendingPathComponent:@"Calendars.plist"] encoding:NSUTF8StringEncoding error:NULL] isEqual:@"mine"]);
    }
    return 0;
}
