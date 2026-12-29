/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-metadata-query-finch-test: what MDQuery finds in a folder of its own, live updates, and labels made and set.
 * On Finch only. The expected output is written from Apple's documentation (MDQuery.h, MDLabel.h, "File Metadata Query
 * Expression Syntax"); it is not confirmed against macOS, whose index was not working on the Mac it was written on.
 * Labels are kept in the home folder: HOME is set to the test's own.
 */
#import <Foundation/Foundation.h>
#include <CoreServices/CoreServices.h>
#include <sys/xattr.h>
#include "fsevents-host.h"

static NSString *folder;

static NSString *
paths(CFArrayRef items)
{
    NSMutableArray *names = [NSMutableArray array];
    for (id item in (NSArray *)items)
        [names addObject:[(id)MDItemCopyAttribute((MDItemRef)item, kMDItemFSName) lastPathComponent] ?: @"(gone)"];
    return [names componentsJoinedByString:@" "];
}

static NSString *
found(MDQueryRef query)
{
    NSMutableArray *items = [NSMutableArray array];
    for (CFIndex i = 0; i < MDQueryGetResultCount(query); i++)
        [items addObject:(id)MDQueryGetResultAtIndex(query, i)];
    return paths((CFArrayRef)items);
}

static MDQueryRef
search(const char *string, NSArray *listed, NSArray *order)
{
    MDQueryRef query = MDQueryCreate(NULL, (CFStringRef)@(string), (CFArrayRef)listed, (CFArrayRef)order);
    MDQuerySetSearchScope(query, (CFArrayRef) @[folder], 0);
    return query;
}

static void
show(const char *string)
{
    MDQueryRef query = search(string, nil, @[(id)kMDItemFSName]);
    MDQueryExecute(query, kMDQuerySynchronous);
    printf("%s: %s\n", string, found(query).UTF8String);
    CFRelease(query);
}

static void
put(NSString *name, NSUInteger size)
{
    NSString *path = [folder stringByAppendingPathComponent:name];
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
    [[NSMutableData dataWithLength:size] writeToFile:path atomically:NO];
}

static int updates;

static void
noted(CFNotificationCenterRef center, void *observer, CFNotificationName name, const void *object, CFDictionaryRef info)
{
    NSDictionary *what = (NSDictionary *)info;
    if (![(id)name isEqual:(id)kMDQueryDidUpdateNotification]) {
        printf("  %s\n", [(id)name UTF8String]);
        return;
    }
    updates++;
    printf("  update: added [%s] removed [%s], now %s\n", paths((CFArrayRef)what[(id)kMDQueryUpdateAddedItems]).UTF8String,
           paths((CFArrayRef)what[(id)kMDQueryUpdateRemovedItems]).UTF8String, found((MDQueryRef)object).UTF8String);
}

static void
wait_for(BOOL (^there)(void))
{
    for (int i = 0; i < 100 && !there(); i++)
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 0.1, false);
}

static const void *made(MDQueryRef query, MDItemRef item, void *context) { return CFStringCreateWithFormat(NULL, NULL, CFSTR("%s:%@"), (char *)context, [(id)MDItemCopyAttribute(item, kMDItemFSName) autorelease]); }
static CFComparisonResult by_length(const CFTypeRef a[], const CFTypeRef b[], void *context)
{
    CFIndex x = CFStringGetLength(a[0]), y = CFStringGetLength(b[0]);
    return x < y ? kCFCompareLessThan : x > y ? kCFCompareGreaterThan : CFStringCompare(a[0], b[0], 0);
}

int main(void)
{
    /* before anything asks for the home folder */
    char home[PATH_MAX], temporary[PATH_MAX];
    confstr(_CS_DARWIN_USER_TEMP_DIR, temporary, sizeof temporary);
    snprintf(home, sizeof home, "%s/finch-metadata-%d", temporary, getpid());
    setenv("CFFIXED_USER_HOME", home, 1);
    setenv("HOME", home, 1);
    @autoreleasepool {
        folder = [@(home).stringByStandardizingPath retain];
        put(@"apple.txt", 10);
        put(@"Apple Pie.txt", 200);
        put(@"b\u00e9ta.dat", 3000);
        put(@"file9", 1);
        put(@"file10", 2);
        put(@"deep/er/myBestNote.txt", 50);
        put(@".hidden.txt", 5);
        put(@"Thing.app/Contents/inside.txt", 5);
        put(@"star*.txt", 0);

        printf("== expressions\n");
        for (NSString *string in @[
                 @"kMDItemFSName == 'apple.txt'", @"kMDItemFSName == 'APPLE.TXT'", @"kMDItemFSName == 'APPLE.TXT'c", @"kMDItemFSName == '*.txt'", @"kMDItemFSName == 'a*'c",
                 @"kMDItemFSName == '*pie*'c", @"kMDItemFSName == 'beta*'", @"kMDItemFSName == 'beta*'d", @"kMDItemFSName == 'BETA.dat'cd", @"kMDItemFSName == 'star\\*.txt'",
                 @"kMDItemFSName == 'Pie*'cw", @"kMDItemFSName == 'Best*'w", @"kMDItemFSName == 'est*'w", @"kMDItemFSName != '*.txt'", @"!(kMDItemFSName == '*.txt')",
                 @"kMDItemFSSize > 100", @"kMDItemFSSize >= 200 && kMDItemFSSize < 3000", @"InRange(kMDItemFSSize, 1, 10)", @"kMDItemFSSize == 1 || kMDItemFSSize == 2",
                 @"kMDItemContentTypeTree == 'public.text'", @"kMDItemContentType == com.apple.application-bundle", @"kMDItemFSContentChangeDate > $time.now(-600)",
                 @"kMDItemFSContentChangeDate > $time.now(600)", @"kMDItemFSCreationDate >= $time.today(-1) && kMDItemFSSize == 3000", @"kMDItemFSCreationDate < $time.iso(2020-01-01T00:00:00Z)",
                 @"kMDItemTitle != 'x' && kMDItemFSName == 'file*'", @"kMDItemTitle == '*'", @"* == 'file9'", @"false", @"true && kMDItemFSName == 'file9'" ])
            show(string.UTF8String);

        printf("== order\n");
        MDQueryRef query = search("kMDItemFSSize >= 0", @[(id)kMDItemContentTypeTree, (id)kMDItemFSSize], @[(id)kMDItemFSName]);
        MDQueryExecute(query, kMDQuerySynchronous);
        printf("%s\n", found(query).UTF8String);
        MDQuerySetSortOptionFlagsForAttribute(query, kMDItemFSName, kMDQueryReverseSortOrderFlag);
        printf("%s\n", found(query).UTF8String);
        MDQuerySetSortComparator(query, by_length, NULL);
        printf("%s\n", found(query).UTF8String);
        MDQuerySetSortComparatorBlock(query, ^CFComparisonResult(const CFTypeRef a[], const CFTypeRef b[]) { return by_length(b, a, NULL); });
        printf("%s\n", found(query).UTF8String);

        printf("== values\n");
        MDQuerySetSortComparator(query, NULL, NULL);
        MDQuerySetSortOptionFlagsForAttribute(query, kMDItemFSName, 0);
        CFIndex at = MDQueryGetIndexOfResult(query, MDItemCreate(NULL, (CFStringRef)[folder stringByAppendingPathComponent:@"apple.txt"]));
        printf("apple.txt at %ld, not there %ld\n", at, MDQueryGetIndexOfResult(query, MDItemCreate(NULL, CFSTR("/bin/ls"))));
        printf("size %s, kind %s\n", [(id)MDQueryGetAttributeValueOfResultAtIndex(query, kMDItemFSSize, at) stringValue].UTF8String,
               MDQueryGetAttributeValueOfResultAtIndex(query, kMDItemKind, at) ? "there" : "not asked for");
        NSArray *sizes = [(id)MDQueryCopyValuesOfAttribute(query, kMDItemFSSize) sortedArrayUsingSelector:@selector(compare:)];
        printf("sizes %s\n", [sizes componentsJoinedByString:@" "].UTF8String);
        printf("of size 10: %ld, of text: %ld\n", MDQueryGetCountOfResultsWithAttributeValue(query, kMDItemFSSize, (CFTypeRef) @10),
               MDQueryGetCountOfResultsWithAttributeValue(query, kMDItemContentTypeTree, CFSTR("public.plain-text")));

        printf("== within\n");
        MDQueryRef subset = MDQueryCreateSubset(NULL, query, CFSTR("kMDItemFSName == 'file*'"), NULL, (CFArrayRef) @[(id)kMDItemFSName]);
        MDQueryExecute(subset, kMDQuerySynchronous);
        printf("subset %s\n", found(subset).UTF8String);
        NSArray *items = @[(id)MDItemCreate(NULL, (CFStringRef)[folder stringByAppendingPathComponent:@"file9"]), (id)MDItemCreate(NULL, (CFStringRef)[folder stringByAppendingPathComponent:@"apple.txt"])];
        MDQueryRef some = MDQueryCreateForItems(NULL, CFSTR("kMDItemFSName == 'file*'"), NULL, NULL, (CFArrayRef)items);
        MDQueryExecute(some, kMDQuerySynchronous);
        printf("items %s\n", found(some).UTF8String);
        MDQueryRef few = search("kMDItemFSSize >= 0", nil, nil);
        MDQuerySetMaxCount(few, 2);
        MDQueryExecute(few, kMDQuerySynchronous);
        printf("at most two: %ld\n", MDQueryGetResultCount(few));
        MDQueryRef own = search("kMDItemFSName == 'file*'", nil, @[(id)kMDItemFSName]);
        MDQuerySetCreateResultFunction(own, made, "mine", &kCFTypeArrayCallBacks);
        MDQueryExecute(own, kMDQuerySynchronous);
        printf("own results %s, %s, second at %ld\n", [(id)MDQueryGetResultAtIndex(own, 0) UTF8String], [(id)MDQueryGetResultAtIndex(own, 1) UTF8String],
               MDQueryGetIndexOfResult(own, CFSTR("mine:file10")));

        printf("== updates\n");
        for (NSString *name in @[(id)kMDQueryProgressNotification, (id)kMDQueryDidFinishNotification, (id)kMDQueryDidUpdateNotification])
            CFNotificationCenterAddObserver(CFNotificationCenterGetLocalCenter(), NULL, noted, (CFStringRef)name, NULL, CFNotificationSuspensionBehaviorDeliverImmediately);
        /* (on macOS, FSEvents of the test's own) */
        if (!fsevents_host_beside(folder.fileSystemRepresentation))
            printf("no fseventsd\n");
        MDQueryRef live = search("kMDItemFSName == '*.txt'", nil, @[(id)kMDItemFSName]);
        printf("started %d\n", MDQueryExecute(live, kMDQueryWantsUpdates));
        wait_for(^BOOL { return MDQueryIsGatheringComplete(live); });
        printf("%s\n", found(live).UTF8String);
        put(@"new.txt", 1);
        wait_for(^BOOL { return updates == 1; });
        [NSFileManager.defaultManager removeItemAtPath:[folder stringByAppendingPathComponent:@"deep/er/myBestNote.txt"] error:NULL];
        wait_for(^BOOL { return updates == 2; });
        MDQueryDisableUpdates(live);
        [NSFileManager.defaultManager removeItemAtPath:[folder stringByAppendingPathComponent:@"new.txt"] error:NULL];
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1, false);
        printf("held back: %s\n", found(live).UTF8String);
        MDQueryEnableUpdates(live);
        wait_for(^BOOL { return updates == 3; });
        MDQueryStop(live);
        put(@"late.txt", 1);
        CFRunLoopRunInMode(kCFRunLoopDefaultMode, 1, false);
        printf("stopped: %s\n", found(live).UTF8String);
        CFRelease(live);

        printf("== a queue\n");
        MDQueryRef queued = search("kMDItemFSName == 'file*'", nil, @[(id)kMDItemFSName]);
        MDQuerySetDispatchQueue(queued, dispatch_get_global_queue(0, 0));
        printf("started %d\n", MDQueryExecute(queued, 0));
        for (int i = 0; i < 100 && !MDQueryIsGatheringComplete(queued); i++)
            usleep(100000);
        usleep(100000);
        printf("%s\n", found(queued).UTF8String);

        printf("== labels\n");
        if (![NSHomeDirectory() hasSuffix:folder.lastPathComponent]) { /* never in somebody's own */
            printf("the home folder isn't the test's\n");
            return 1;
        }
        MDLabelRef label = MDLabelCreate(NULL, CFSTR("Important"), CFSTR("test.kind"), kMDLabelUserDomain);
        printf("made %d, the same again %d, kept in the test's folder %d\n", label != NULL, label && CFEqual(label, MDLabelCreate(NULL, CFSTR("Important"), CFSTR("test.kind"), kMDLabelUserDomain)),
               [NSFileManager.defaultManager fileExistsAtPath:[folder stringByAppendingPathComponent:@"Library/Metadata/Labels.plist"]]);
        if (label) {
            printf("%s, %s, %s\n", [(id)MDLabelCopyAttribute(label, kMDLabelDisplayName) UTF8String], [(id)MDLabelCopyAttribute(label, kMDLabelKind) UTF8String], [(id)MDLabelCopyAttribute(label, kMDLabelVisibility) UTF8String]);
            printf("renamed %d", MDLabelSetAttributes(label, (CFDictionaryRef) @{(id)kMDLabelDisplayName: @"Urgent"}));
            printf(" to %s; read-only %d\n", [(id)MDLabelCopyAttribute(label, kMDLabelDisplayName) UTF8String], MDLabelSetAttributes(label, (CFDictionaryRef) @{(id)kMDLabelKind: @"x"}));
            printf("by uuid %d, by name %ld, kinds %s\n", CFEqual(label, MDCopyLabelWithUUID(MDLabelCopyAttribute(label, kMDLabelUUID))),
                   CFArrayGetCount(MDCopyLabelsMatchingExpression(CFSTR("kMDLabelDisplayName == 'urgent'c"))), [(id)MDCopyLabelKinds() componentsJoinedByString:@" "].UTF8String);
            MDItemRef item = (MDItemRef)items[0];
            printf("set %d, on it %ld\n", MDItemSetLabel(item, label), CFArrayGetCount(MDItemCopyLabels(item)));
            MDQueryRef labelled = search([NSString stringWithFormat:@"%@ > $time.now(-60)", (id)MDLabelCopyAttributeName(label)].UTF8String, nil, nil);
            MDQueryExecute(labelled, kMDQuerySynchronous);
            printf("labelled: %s\n", found(labelled).UTF8String);
            printf("removed %d, on it %ld, again %d\n", MDItemRemoveLabel(item, label), CFArrayGetCount(MDItemCopyLabels(item)), MDItemRemoveLabel(item, label));
            printf("deleted %d, kind %s, again %d\n", MDLabelDelete(label), [(id)MDLabelCopyAttribute(label, kMDLabelKind) UTF8String], MDLabelDelete(label));
        }
        MDItemGetCacheFileDescriptors((CFArrayRef)items, ^(CFArrayRef array) { printf("cache files: %ld\n", CFArrayGetCount(array)); });
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];
    }
    return 0;
}
