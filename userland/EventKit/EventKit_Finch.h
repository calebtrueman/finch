/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What the files of Finch's EventKit know of each other. */
#import <EventKit/EventKit.h>
#import <CoreLocation/CoreLocation.h>

/* (init of what only a store makes raises, as on macOS) */
#pragma clang diagnostic ignored "-Wobjc-designated-initializers"

#define HIDDEN __attribute__((visibility("hidden")))

/* A record is a property list: what the store's file has of a calendar or an item. The keys are the
 * names of the API's properties, but for these. */
#define kID @"id"
#define kEntity @"entity"     /* 0 an event, 1 a reminder */
#define kSeries @"series"     /* of a changed occurrence: the event that repeats */
#define kOriginal @"original" /* ... and when it was to be; of a fetched occurrence of a series: when it is */
#define kExcluded @"excluded" /* the starts that a series leaves out */

typedef NSMutableDictionary<NSString *, id> Record;

@class EKRecurrenceRule, EKEvent;

@interface EKObject () {
  @package
    Record *_record; /* as it is now */
    NSDictionary *_saved; /* as it is in the store (nil if it isn't) */
}
- (instancetype)_initFinch HIDDEN;
- (BOOL)_finchHasChanged HIDDEN;
@end

@interface EKCalendarItem () {
  @package
    __weak EKEventStore *_store;
    EKCalendar *_calendar;
    NSMutableArray<EKAlarm *> *_alarms;
    NSMutableArray<EKRecurrenceRule *> *_rules;
    EKStructuredLocation *_place;
}
- (instancetype)_initFinchWithStore:(EKEventStore *)store record:(NSDictionary *)record entity:(EKEntityType)entity HIDDEN;
/* the record with the alarms, rules, calendar and place as they are now */
- (Record *)_finchRecord HIDDEN;
- (void)_finchSetRecord:(NSDictionary *)record HIDDEN;
@end

@interface EKCalendar () {
  @package
    __weak EKEventStore *_store;
    EKSource *_source;
}
- (instancetype)_initFinchWithStore:(EKEventStore *)store record:(NSDictionary *)record HIDDEN;
@end

@interface EKSource () {
  @package
    __weak EKEventStore *_store;
}
- (instancetype)_initFinchWithStore:(EKEventStore *)store record:(NSDictionary *)record HIDDEN;
@end

@interface EKAlarm ()
+ (instancetype)_finchAlarm:(NSDictionary *)record HIDDEN;
- (NSDictionary *)_finchRecord HIDDEN;
@end

@interface EKStructuredLocation ()
+ (instancetype)_finchLocation:(NSDictionary *)record HIDDEN;
- (NSDictionary *)_finchRecord HIDDEN;
@end

@interface EKRecurrenceRule ()
+ (instancetype)_finchRule:(NSDictionary *)record HIDDEN;
- (NSDictionary *)_finchRecord HIDDEN;
@end

@interface EKEventStore ()
- (EKCalendar *)_finchCalendar:(NSString *)identifier HIDDEN;
- (EKSource *)_finchSource:(NSString *)identifier HIDDEN;
- (NSDictionary *)_finchItem:(NSString *)identifier HIDDEN;
@end

/* What a rule makes of a first date: the starts from `from` up to `to`, without it, at most `limit`. */
HIDDEN NSArray<NSDate *> *FinchOccurrences(EKRecurrenceRule *rule, NSDate *first, NSTimeZone *zone, NSDate *from, NSDate *to, NSUInteger limit);

HIDDEN NSError *FinchEKError(EKErrorCode code);
HIDDEN NSDictionary *FinchEKChange(void);

/* What the user lets this program do (EKAccess.m): the question is asked once, and the answer kept. */
HIDDEN EKAuthorizationStatus FinchEKAccess(EKEntityType entity);
HIDDEN void FinchEKRequestAccess(EKEntityType entity, BOOL writeOnly, BOOL isOld, EKEventStoreRequestAccessCompletionHandler completion);
/* Finch's own folder in the user's Application Support. */
HIDDEN NSString *FinchEKFolder(BOOL make);
