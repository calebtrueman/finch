/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * MDLabel (MDLabel.h): labels that a person defines and puts on files. Definitions are kept in Labels.plist in
 * ~/Library/Metadata or /Library/Metadata, a label on a file as the moment it was set, in an extended attribute with the
 * label's attribute name; so a query finds it like any attribute. Finch has only labels made with MDLabelCreate ("Private"
 * ones), none from label bundles, and tells of changes in the process that makes them.
 */
#import "Metadata_Finch.h"
#include <sys/xattr.h>

struct __MDLabel {
    uintptr_t isa;
    uint64_t info;
    CFUUIDRef uuid;
    CFDictionaryRef last; /* what it was when it was deleted */
};

Boolean MDItemSetAttribute(MDItemRef item, CFStringRef name, CFTypeRef value);

static void
label_finalize(CFTypeRef cf)
{
    CFRelease(((struct __MDLabel *)cf)->uuid);
    if (((struct __MDLabel *)cf)->last)
        CFRelease(((struct __MDLabel *)cf)->last);
}

static Boolean label_equal(CFTypeRef a, CFTypeRef b) { return CFEqual(((struct __MDLabel *)a)->uuid, ((struct __MDLabel *)b)->uuid); }
static CFHashCode label_hash(CFTypeRef cf) { return CFHash(((struct __MDLabel *)cf)->uuid); }

static const FinchCFRuntimeClass label_class = {0, "MDLabel", NULL, NULL, label_finalize, label_equal, label_hash, NULL, NULL, NULL, NULL, 0};

CFTypeID
MDLabelGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        type = _CFRuntimeRegisterClass(&label_class);
    });
    return type;
}

#pragma mark - Definitions

static NSString *
file(MDLabelDomain domain)
{
    return [domain == kMDLabelLocalDomain ? @"/Library/Metadata" : [NSHomeDirectory() stringByAppendingPathComponent:@"Library/Metadata"]
        stringByAppendingPathComponent:@"Labels.plist"];
}

static NSDictionary<NSString *, NSDictionary *> *
definitions(MDLabelDomain domain)
{
    NSDictionary *all = [NSDictionary dictionaryWithContentsOfFile:file(domain)];
    return all ?: @{};
}

static BOOL
store(MDLabelDomain domain, NSString *uuid, NSDictionary *definition)
{
    NSMutableDictionary *all = [[definitions(domain) mutableCopy] autorelease];
    all[uuid] = definition;
    [[NSFileManager defaultManager] createDirectoryAtPath:file(domain).stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
    return [all writeToFile:file(domain) atomically:YES];
}

static NSString *
uuid_string(MDLabelRef label)
{
    return [(NSString *)CFUUIDCreateString(NULL, ((struct __MDLabel *)label)->uuid) autorelease];
}

static NSDictionary *
definition(MDLabelRef label, MDLabelDomain *domain)
{
    NSString *uuid = uuid_string(label);
    for (MDLabelDomain d = kMDLabelUserDomain; d <= kMDLabelLocalDomain; d++) {
        NSDictionary *found = definitions(d)[uuid];
        if (found) {
            if (domain)
                *domain = d;
            return found;
        }
    }
    return nil;
}

static MDLabelRef
make(CFAllocatorRef allocator, NSString *uuid)
{
    CFUUIDRef made = CFUUIDCreateFromString(NULL, (CFStringRef)uuid);
    if (!made)
        return NULL;
    struct __MDLabel *label = (struct __MDLabel *)_CFRuntimeCreateInstance(allocator, MDLabelGetTypeID(), sizeof(struct __MDLabel) - 2 * sizeof(uint64_t), NULL);
    label->uuid = made;
    label->last = NULL;
    return (MDLabelRef)label;
}

static void
tell(CFStringRef name, MDLabelRef label)
{
    CFNotificationCenterPostNotification(CFNotificationCenterGetLocalCenter(), name, label, NULL, true);
}

static id
value(NSDictionary *of, NSString *uuid, NSString *name)
{
    id found = of[name];
    if (!of)
        return nil;
    if ([name isEqual:(id)kMDLabelUUID] || [name isEqual:(id)kMDLabelIconUUID]) {
        NSString *text = [name isEqual:(id)kMDLabelUUID] ? uuid : found;
        return text ? [(id)CFUUIDCreateFromString(NULL, (CFStringRef)text) autorelease] : nil;
    }
    if ([name isEqual:(id)kMDLabelVisibility])
        return (id)kMDPrivateVisibility;
    return [name isEqual:(id)kMDLabelIsMutuallyExclusiveSetMember] ? @NO : found;
}

MDLabelRef
MDLabelCreate(CFAllocatorRef allocator, CFStringRef name, CFStringRef kind, MDLabelDomain domain)
{
    if (!name || !kind || (domain != kMDLabelUserDomain && domain != kMDLabelLocalDomain))
        return NULL;
    @autoreleasepool {
        NSDictionary *all = definitions(domain);
        for (NSString *uuid in all)
            if ([all[uuid][(id)kMDLabelDisplayName] isEqual:(id)name] && [all[uuid][(id)kMDLabelKind] isEqual:(id)kind])
                return make(NULL, uuid);
        if (allocator == kCFAllocatorNull)
            return NULL;
        NSString *uuid = [NSUUID UUID].UUIDString;
        if (!store(domain, uuid, @{(id)kMDLabelDisplayName: (id)name, (id)kMDLabelKind: (id)kind, (id)kMDLabelContentChangeDate: [NSDate date]}))
            return NULL;
        MDLabelRef label = make(allocator, uuid);
        tell(kMDLabelAddedNotification, label);
        return label;
    }
}

CFTypeRef
MDLabelCopyAttribute(MDLabelRef label, CFStringRef name)
{
    if (!label || !name)
        return NULL;
    @autoreleasepool {
        return (CFTypeRef)[value(definition(label, NULL) ?: (NSDictionary *)((struct __MDLabel *)label)->last, uuid_string(label), (NSString *)name) retain];
    }
}

CFStringRef
MDLabelCopyAttributeName(MDLabelRef label)
{
    if (!label)
        return NULL;
    @autoreleasepool {
        NSString *plain = [uuid_string(label).lowercaseString stringByReplacingOccurrencesOfString:@"-" withString:@""];
        return (CFStringRef)[[@"kMDLabel_" stringByAppendingString:plain] copy];
    }
}

Boolean
MDLabelDelete(MDLabelRef label)
{
    if (!label)
        return false;
    @autoreleasepool {
        MDLabelDomain domain;
        NSDictionary *old = definition(label, &domain);
        if (!old || !store(domain, uuid_string(label), nil))
            return false;
        ((struct __MDLabel *)label)->last = (CFDictionaryRef)[old retain];
        tell(kMDLabelRemovedNotification, label);
        return true;
    }
}

Boolean
MDLabelSetAttributes(MDLabelRef label, CFDictionaryRef changes)
{
    if (!label || !changes)
        return false;
    @autoreleasepool {
        MDLabelDomain domain;
        NSMutableDictionary *new = [[definition(label, &domain) mutableCopy] autorelease];
        NSArray *writable = @[(id)kMDLabelDisplayName, (id)kMDLabelIconData, (id)kMDLabelSetsFinderColor];
        for (NSString *name in (NSDictionary *)changes) {
            if (![writable containsObject:name])
                return false;
            id to = ((NSDictionary *)changes)[name];
            new[name] = to == [NSNull null] ? nil : to;
            if ([name isEqual:(id)kMDLabelIconData])
                new[(id)kMDLabelIconUUID] = to == [NSNull null] ? nil : [NSUUID UUID].UUIDString;
        }
        new[(id)kMDLabelContentChangeDate] = [NSDate date];
        if (!new || !store(domain, uuid_string(label), new))
            return false;
        tell(kMDLabelChangedNotification, label);
        return true;
    }
}

#pragma mark - Lists

static CFArrayRef
labels(BOOL (^wanted)(MDLabelRef label, NSString *uuid, NSDictionary *definition))
{
    NSMutableArray *found = [NSMutableArray array];
    for (MDLabelDomain domain = kMDLabelUserDomain; domain <= kMDLabelLocalDomain; domain++) {
        NSDictionary *all = definitions(domain);
        for (NSString *uuid in [all.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            MDLabelRef label = make(NULL, uuid);
            if (label && ![found containsObject:(id)label] && wanted(label, uuid, all[uuid]))
                [found addObject:(id)label];
            if (label)
                CFRelease(label);
        }
    }
    return (CFArrayRef)[found copy];
}

CFArrayRef
MDCopyLabelKinds(void)
{
    @autoreleasepool {
        NSMutableOrderedSet *kinds = [NSMutableOrderedSet orderedSet];
        CFRelease(labels(^BOOL(MDLabelRef label, NSString *uuid, NSDictionary *of) {
            [kinds addObject:of[(id)kMDLabelKind]];
            return NO;
        }));
        return (CFArrayRef)[kinds.array copy];
    }
}

CFArrayRef
MDCopyLabelsWithKind(CFStringRef kind)
{
    @autoreleasepool {
        CFArrayRef found = labels(^BOOL(MDLabelRef label, NSString *uuid, NSDictionary *of) { return !kind || [of[(id)kMDLabelKind] isEqual:(id)kind]; });
        if (!kind || CFArrayGetCount(found))
            return found;
        CFRelease(found); /* no such kind */
        return NULL;
    }
}

CFArrayRef
MDCopyLabelsMatchingExpression(CFStringRef string)
{
    @autoreleasepool {
        FinchMDExpression *expression = string ? [FinchMDExpression expressionWithString:(NSString *)string] : nil;
        if (!expression)
            return NULL;
        return labels(^BOOL(MDLabelRef label, NSString *uuid, NSDictionary *of) {
            return [expression matches:^id(NSString *name) { return value(of, uuid, name); } named:^NSArray *{ return of.allKeys; }];
        });
    }
}

MDLabelRef
MDCopyLabelWithUUID(CFUUIDRef uuid)
{
    if (!uuid)
        return NULL;
    @autoreleasepool {
        MDLabelRef label = make(NULL, [(NSString *)CFUUIDCreateString(NULL, uuid) autorelease]);
        if (definition(label, NULL))
            return label;
        CFRelease(label);
        return NULL;
    }
}

#pragma mark - Labels on files

CFArrayRef
MDItemCopyLabels(MDItemRef item)
{
    if (!item)
        return NULL;
    @autoreleasepool {
        return labels(^BOOL(MDLabelRef label, NSString *uuid, NSDictionary *of) {
            NSString *name = [(NSString *)MDLabelCopyAttributeName(label) autorelease];
            return [(id)MDItemCopyAttribute(item, (CFStringRef)name) autorelease] != nil;
        });
    }
}

Boolean
MDItemSetLabel(MDItemRef item, MDLabelRef label)
{
    if (!item || !label)
        return false;
    @autoreleasepool {
        return definition(label, NULL) && MDItemSetAttribute(item, (CFStringRef)[(id)MDLabelCopyAttributeName(label) autorelease], (CFTypeRef)[NSDate date]);
    }
}

Boolean
MDItemRemoveLabel(MDItemRef item, MDLabelRef label)
{
    if (!item || !label)
        return false;
    @autoreleasepool {
        NSString *path = [(id)MDItemCopyAttribute(item, kMDItemPath) autorelease];
        NSString *name = [@"com.apple.metadata:" stringByAppendingString:[(id)MDLabelCopyAttributeName(label) autorelease]];
        return path && !removexattr(path.fileSystemRepresentation, name.UTF8String, 0);
    }
}
