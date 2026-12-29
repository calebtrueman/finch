/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What the user lets each program do with their calendars and reminders. The first time that a
 * program wants it they are asked, by an alert of the user notification agent (CFUserNotification),
 * and the answer is kept in Finch's folder: a property list of services, by program. A program has to
 * say in its Info.plist what for, or nobody is asked.
 *
 * The answer binds EventKit. It is no wall: the store is a file of the user's, which a program outside
 * a sandbox can open by itself (docs/design/EVENTKIT.md).
 */
#import "EventKit_Finch.h"
#include <fcntl.h>
#include <sys/file.h>
#include <unistd.h>

NSString *
FinchEKFolder(BOOL make)
{
    NSString *folder = [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Application Support/Finch"];
    if (make) [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:@{ NSFilePosixPermissions : @0700 } error:NULL];
    return folder;
}

static NSString *service(EKEntityType entity) { return entity == EKEntityTypeReminder ? @"kTCCServiceReminders" : @"kTCCServiceCalendar"; }
static NSString *answers(void) { return [FinchEKFolder(NO) stringByAppendingPathComponent:@"Privacy.plist"]; }
static NSString *program(void) { return NSBundle.mainBundle.bundleIdentifier ?: NSBundle.mainBundle.executablePath.stringByResolvingSymlinksInPath ?: NSProcessInfo.processInfo.processName; }

EKAuthorizationStatus
FinchEKAccess(EKEntityType entity)
{
    id answer = [NSDictionary dictionaryWithContentsOfFile:answers()][service(entity)][program()];
    NSInteger status = [answer isKindOfClass:[NSNumber class]] ? [answer integerValue] : 0;
    return status >= EKAuthorizationStatusNotDetermined && status <= EKAuthorizationStatusWriteOnly ? status : EKAuthorizationStatusDenied;
}

static BOOL
keep(EKEntityType entity, EKAuthorizationStatus status)
{
    int lock = open([FinchEKFolder(YES) stringByAppendingPathComponent:@"Privacy.lock"].fileSystemRepresentation, O_CREAT | O_RDWR | O_CLOEXEC, 0600);
    if (lock < 0) return NO;
    flock(lock, LOCK_EX);
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithContentsOfFile:answers()] ?: [NSMutableDictionary dictionary];
    NSMutableDictionary *programs = [all[service(entity)] mutableCopy] ?: [NSMutableDictionary dictionary];
    programs[program()] = @(status);
    all[service(entity)] = programs;
    BOOL ok = [all writeToFile:answers() atomically:YES];
    close(lock);
    return ok;
}

/* What the program says that it wants it for (nil: it doesn't, so it can't ask). */
static NSString *
reason(EKEntityType entity, BOOL writeOnly, BOOL isOld)
{
    NSMutableArray *keys = [NSMutableArray array];
    [keys addObject:entity == EKEntityTypeReminder ? @"NSRemindersFullAccessUsageDescription" : writeOnly ? @"NSCalendarsWriteOnlyAccessUsageDescription" : @"NSCalendarsFullAccessUsageDescription"];
    if (isOld) [keys addObject:entity == EKEntityTypeReminder ? @"NSRemindersUsageDescription" : @"NSCalendarsUsageDescription"];
    for (NSString *key in keys) {
        id text = [NSBundle.mainBundle objectForInfoDictionaryKey:key];
        if ([text isKindOfClass:[NSString class]] && [text length]) return text;
    }
    NSLog(@"EventKit: %@ has no %@ in its Info.plist, so the user can't be asked for access", program(), keys.firstObject);
    return nil;
}

/* 1 yes, 0 no, -1 if nobody could be asked. */
static int
ask(EKEntityType entity, BOOL writeOnly, NSString *why)
{
    NSBundle *bundle = NSBundle.mainBundle;
    NSString *name = [bundle objectForInfoDictionaryKey:@"CFBundleDisplayName"] ?: [bundle objectForInfoDictionaryKey:@"CFBundleName"] ?: NSProcessInfo.processInfo.processName;
    NSString *title = entity == EKEntityTypeReminder ? [NSString stringWithFormat:@"“%@” would like full access to your reminders.", name]
        : writeOnly ? [NSString stringWithFormat:@"“%@” would like to add events to your calendar.", name]
                    : [NSString stringWithFormat:@"“%@” would like full access to your calendar.", name];
    NSDictionary *alert = @{
        (__bridge id)kCFUserNotificationAlertHeaderKey : title,
        (__bridge id)kCFUserNotificationAlertMessageKey : why,
        (__bridge id)kCFUserNotificationDefaultButtonTitleKey : @"Don’t Allow",
        (__bridge id)kCFUserNotificationAlternateButtonTitleKey : writeOnly ? @"Allow Adding Events" : @"Allow Full Access",
    };
    SInt32 error = 0;
    CFUserNotificationRef question = CFUserNotificationCreate(NULL, 0, kCFUserNotificationPlainAlertLevel, &error, (__bridge CFDictionaryRef)alert);
    if (!question) return -1;
    CFOptionFlags answer = 0;
    SInt32 failed = CFUserNotificationReceiveResponse(question, 0, &answer);
    CFRelease(question);
    return failed ? -1 : (answer & 3) == kCFUserNotificationAlternateResponse;
}

void
FinchEKRequestAccess(EKEntityType entity, BOOL writeOnly, BOOL isOld, EKEventStoreRequestAccessCompletionHandler completion)
{
    /* one question at a time */
    static dispatch_queue_t queue;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ queue = dispatch_queue_create("org.finch.eventkit.access", DISPATCH_QUEUE_SERIAL); });
    completion = [completion copy];
    dispatch_async(queue, ^{
        EKAuthorizationStatus now = FinchEKAccess(entity);
        BOOL granted = now == EKAuthorizationStatusFullAccess || (now == EKAuthorizationStatusWriteOnly && writeOnly);
        NSError *error = nil;
        /* (one that may add events can be asked for more) */
        if (!granted && (now == EKAuthorizationStatusNotDetermined || now == EKAuthorizationStatusWriteOnly)) {
            NSString *why = reason(entity, writeOnly, isOld);
            int answer = why ? ask(entity, writeOnly, why) : 0;
            granted = answer == 1;
            if (answer < 0) error = FinchEKError(EKErrorInternalFailure);
            else if (why && (granted || now == EKAuthorizationStatusNotDetermined))
                keep(entity, !granted ? EKAuthorizationStatusDenied : writeOnly ? EKAuthorizationStatusWriteOnly : EKAuthorizationStatusFullAccess);
            if (granted) dispatch_async(dispatch_get_main_queue(), ^{ [NSNotificationCenter.defaultCenter postNotificationName:EKEventStoreChangedNotification object:nil userInfo:FinchEKChange()]; });
        }
        if (completion) completion(granted, error);
    });
}
