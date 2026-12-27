// SPDX-License-Identifier: MIT OR Apache-2.0
#import "CDInternal.h"

@interface CDFetchedSection : NSObject <NSFetchedResultsSectionInfo>
- (instancetype)initWithName:(NSString *)name objects:(NSArray *)objects;
@end

@interface NSFetchedResultsController (FinchInternal)
- (BOOL)showObjects:(NSArray *)objects error:(NSError **)error;
- (void)notifyDelegateOfChanges:(NSSet *)changed fromSections:(NSArray *)oldSections;
- (void)contextObjectsDidChange:(NSNotification *)notification;
@end

@implementation CDFetchedSection
- (instancetype)initWithName:(NSString *)name objects:(NSArray *)objects {
    self = [super init];
    if (self) { CDSet(self, @"name", [name copy]); CDSet(self, @"objects", [objects copy]); }
    return self;
}
- (NSString *)name { return CDGet(self, @"name"); }
- (NSString *)indexTitle { return self.name.length ? [[self.name substringToIndex:1] uppercaseString] : nil; }
- (NSUInteger)numberOfObjects { return [self.objects count]; }
- (NSArray *)objects { return CDGet(self, @"objects"); }
@end

static NSIndexPath *CDIndexPath(NSUInteger section, NSUInteger row) {
    NSUInteger indexes[] = {section, row};
    return [NSIndexPath indexPathWithIndexes:indexes length:2];
}

@implementation NSFetchedResultsController
- (instancetype)initWithFetchRequest:(NSFetchRequest *)request managedObjectContext:(NSManagedObjectContext *)context sectionNameKeyPath:(NSString *)sectionNameKeyPath cacheName:(NSString *)cacheName {
    self = [super init];
    if (self) {
        CDSet(self, @"fetchRequest", [request copy]);
        CDSet(self, @"context", [context retain]);
        CDSet(self, @"sectionNameKeyPath", [sectionNameKeyPath copy]);
        CDSet(self, @"cacheName", [cacheName copy]);
        [[NSNotificationCenter defaultCenter] addObserver:self selector:@selector(contextObjectsDidChange:)
                                                     name:NSManagedObjectContextObjectsDidChangeNotification object:context];
    }
    return self;
}
- (NSFetchRequest *)fetchRequest { return CDGet(self, @"fetchRequest"); }
- (NSManagedObjectContext *)managedObjectContext { return CDGet(self, @"context"); }
- (NSString *)sectionNameKeyPath { return CDGet(self, @"sectionNameKeyPath"); }
- (NSString *)cacheName { return CDGet(self, @"cacheName"); }
- (id<NSFetchedResultsControllerDelegate>)delegate { return [CDGet(self, @"delegate") nonretainedObjectValue]; }
- (void)setDelegate:(id<NSFetchedResultsControllerDelegate>)value {
    CDSet(self, @"delegate", value ? [NSValue valueWithNonretainedObject:value] : nil);
}
- (NSArray *)fetchedObjects { return CDGet(self, @"fetchedObjects"); }
- (NSArray *)sections { return CDGet(self, @"sections"); }
- (NSArray *)sectionIndexTitles {
    NSMutableArray *titles = [NSMutableArray array];
    for (id<NSFetchedResultsSectionInfo> section in self.sections)
        if (section.indexTitle && ![titles containsObject:section.indexTitle]) [titles addObject:section.indexTitle];
    return titles;
}
- (nullable NSString *)sectionIndexTitleForSectionName:(NSString *)sectionName {
    if (!sectionName.length) return @"";
    return [sectionName substringToIndex:1];
}
- (NSInteger)sectionForSectionIndexTitle:(NSString *)title atIndex:(NSInteger)sectionIndex {
    if (sectionIndex >= 0 && (NSUInteger)sectionIndex < self.sections.count) return sectionIndex;
    NSArray *titles = self.sectionIndexTitles;
    NSUInteger index = [titles indexOfObject:title];
    return index == NSNotFound ? NSNotFound : (NSInteger)index;
}
+ (void)deleteCacheWithName:(NSString *)name { (void)name; }
- (BOOL)performFetch:(NSError **)error {
    NSArray *objects = [self.managedObjectContext executeFetchRequest:self.fetchRequest error:error];
    return objects && [self showObjects:objects error:error];
}
/*
 * The objects after a change. As on macOS, a limit and an offset are the first fetch's: then what
 * was there stays while it matches, and what changed and matches joins it, wherever it falls.
 */
- (void)fetchAgainWithChanged:(NSSet *)changed {
    NSFetchRequest *request = self.fetchRequest;
    BOOL partial = request.fetchLimit || request.fetchOffset;
    if (partial) {
        request = [[request copy] autorelease];
        request.fetchLimit = 0;
        request.fetchOffset = 0;
    }
    NSArray *objects = [self.managedObjectContext executeFetchRequest:request error:NULL];
    if (!objects) return;
    if (partial) {
        NSSet *shown = [changed setByAddingObjectsFromArray:self.fetchedObjects];
        objects = [objects objectsAtIndexes:[objects indexesOfObjectsPassingTest:^(id object, NSUInteger index, BOOL *stop) {
            return [shown containsObject:object];
        }]];
    }
    [self showObjects:objects error:NULL];
}
- (BOOL)showObjects:(NSArray *)objects error:(NSError **)error {
    NSMutableArray *sections = [NSMutableArray array];
    NSMutableSet *names = [NSMutableSet set];
    NSString *keyPath = self.sectionNameKeyPath;
    NSUInteger start = 0;
    for (NSUInteger i = 0; i < objects.count; i = start) {
        NSString *name = keyPath ? ([[[objects objectAtIndex:i] valueForKeyPath:keyPath] description] ?: @"") : @"";
        for (start = i + 1; start < objects.count; start++)
            if (keyPath && ![name isEqualToString:([[[objects objectAtIndex:start] valueForKeyPath:keyPath] description] ?: @"")]) break;
        if ([names containsObject:name]) {
            NSString *reason = [NSString stringWithFormat:@"The fetched object at index %lu has an out of order section name '%@'. Objects must be sorted by section name", (unsigned long)i, name];
            NSLog(@"CoreData: error: (NSFetchedResultsController) %@", reason);
            CDSet(self, @"fetchedObjects", nil);
            CDSet(self, @"sections", nil);
            if (error) *error = CDError(134060, reason);
            return NO;
        }
        [names addObject:name];
        [sections addObject:[[[CDFetchedSection alloc] initWithName:name objects:[objects subarrayWithRange:NSMakeRange(i, start - i)]] autorelease]];
    }
    // (without sections by a key path there is one, which may be empty)
    if (!keyPath && !sections.count)
        [sections addObject:[[[CDFetchedSection alloc] initWithName:@"" objects:[NSArray array]] autorelease]];
    CDSet(self, @"fetchedObjects", [[objects copy] autorelease]);
    CDSet(self, @"sections", [[sections copy] autorelease]);
    return YES;
}
/* Where each object is: its identifier to its index path. */
static NSDictionary *CDPaths(NSArray *sections) {
    NSMutableDictionary *paths = [NSMutableDictionary dictionary];
    NSUInteger s = 0;
    for (CDFetchedSection *section in sections) {
        NSUInteger row = 0;
        for (NSManagedObject *object in section.objects) [paths setObject:CDIndexPath(s, row++) forKey:object.objectID];
        s++;
    }
    return paths;
}
/* Each object's section and place there among those that are in both, which only a move changes. */
static NSDictionary *CDPlaces(NSArray *sections, NSDictionary *others) {
    NSMutableDictionary *places = [NSMutableDictionary dictionary];
    for (CDFetchedSection *section in sections) {
        NSUInteger row = 0;
        for (NSManagedObject *object in section.objects)
            if ([others objectForKey:object.objectID])
                [places setObject:[NSString stringWithFormat:@"%lu %@", (unsigned long)row++, section.name] forKey:object.objectID];
    }
    return places;
}
- (void)notifyDelegateOfChanges:(NSSet *)changed fromSections:(NSArray *)oldSections {
    id<NSFetchedResultsControllerDelegate> delegate = self.delegate;
    NSArray *newSections = self.sections;
    if (!delegate) return;
    NSDictionary *oldPaths = CDPaths(oldSections), *newPaths = CDPaths(newSections);
    NSDictionary *oldPlaces = CDPlaces(oldSections, newPaths), *newPlaces = CDPlaces(newSections, oldPaths);
    NSMutableArray *events = [NSMutableArray array];
    BOOL objects = [delegate respondsToSelector:@selector(controller:didChangeObject:atIndexPath:forChangeType:newIndexPath:)];
    BOOL sections = [delegate respondsToSelector:@selector(controller:didChangeSection:atIndex:forChangeType:)];
    void (^tell)(id, NSIndexPath *, NSFetchedResultsChangeType, NSIndexPath *) =
        ^(id object, NSIndexPath *from, NSFetchedResultsChangeType type, NSIndexPath *to) {
            [events addObject:[[^{
                if (objects) [delegate controller:self didChangeObject:object atIndexPath:from forChangeType:type newIndexPath:to];
            } copy] autorelease]];
        };
    void (^tellSections)(NSArray *, NSArray *, NSFetchedResultsChangeType) = ^(NSArray *these, NSArray *others, NSFetchedResultsChangeType type) {
        NSSet *names = [NSSet setWithArray:[others valueForKey:@"name"] ?: [NSArray array]];
        [these enumerateObjectsUsingBlock:^(CDFetchedSection *section, NSUInteger index, BOOL *stop) {
            if ([names containsObject:section.name]) return;
            [events addObject:[[^{
                if (sections) [delegate controller:self didChangeSection:section atIndex:index forChangeType:type];
            } copy] autorelease]];
        }];
    };
    if (self.sectionNameKeyPath) {
        tellSections(oldSections, newSections, NSFetchedResultsChangeDelete);
        tellSections(newSections, oldSections, NSFetchedResultsChangeInsert);
    }
    for (CDFetchedSection *section in oldSections)
        for (NSManagedObject *object in section.objects)
            if (![newPaths objectForKey:object.objectID])
                tell(object, [oldPaths objectForKey:object.objectID], NSFetchedResultsChangeDelete, nil);
    for (CDFetchedSection *section in newSections)
        for (NSManagedObject *object in section.objects) {
            NSIndexPath *from = [oldPaths objectForKey:object.objectID], *to = [newPaths objectForKey:object.objectID];
            if (!from)
                tell(object, nil, NSFetchedResultsChangeInsert, to);
            else if ([changed containsObject:object])
                tell(object, from, [[oldPlaces objectForKey:object.objectID] isEqual:[newPlaces objectForKey:object.objectID]]
                         ? NSFetchedResultsChangeUpdate : NSFetchedResultsChangeMove, to);
        }
    if (!events.count) return;
    if ([delegate respondsToSelector:@selector(controllerWillChangeContent:)]) [delegate controllerWillChangeContent:self];
    for (void (^event)(void) in events) event();
    if ([delegate respondsToSelector:@selector(controllerDidChangeContent:)]) [delegate controllerDidChangeContent:self];
}
- (void)contextObjectsDidChange:(NSNotification *)notification {
    if (!CDGet(self, @"fetchedObjects")) return;
    NSMutableSet *changed = [NSMutableSet set], *inserted = [NSMutableSet set];
    for (NSString *key in @[NSUpdatedObjectsKey, NSRefreshedObjectsKey, NSInsertedObjectsKey]) {
        id objects = [notification.userInfo objectForKey:key];
        if ([objects isKindOfClass:[NSSet class]]) [key isEqual:NSInsertedObjectsKey] ? [inserted unionSet:objects] : [changed unionSet:objects];
    }
    NSArray *old = [[self.sections retain] autorelease];
    [self fetchAgainWithChanged:[changed setByAddingObjectsFromSet:inserted]];
    [self notifyDelegateOfChanges:changed fromSections:old];
}
- (id)objectAtIndexPath:(NSIndexPath *)indexPath {
    NSUInteger section = [indexPath indexAtPosition:0];
    NSUInteger row = [indexPath indexAtPosition:1];
    if (section >= self.sections.count) return nil;
    NSArray *objects = [[self.sections objectAtIndex:section] objects];
    return row < objects.count ? [objects objectAtIndex:row] : nil;
}
- (NSIndexPath *)indexPathForObject:(id)object {
    NSUInteger s = 0;
    for (CDFetchedSection *section in self.sections) {
        NSUInteger index = [section.objects indexOfObject:object];
        if (index != NSNotFound) return CDIndexPath(s, index);
        s++;
    }
    return nil;
}
- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [super dealloc];
}
@end
