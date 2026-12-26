/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Documents kept in Core Data stores, and what they rest on: undoing and redoing a
 * context's insertions, changes and deletions, before and after saving; stores moved to
 * another file or type with the contexts' objects following; and NSPersistentDocument
 * saving, saving as, reverting, opening and closing with SQLite, binary and XML stores.
 * Works in a temporary folder of its own. Compared with Apple's.
 */
#import "controller-support.h"
#import <CoreData/CoreData.h>

static NSManagedObjectModel *
new_model(void)
{
    NSEntityDescription *item = [NSEntityDescription new];
    item.name = @"Item";
    item.managedObjectClassName = @"NSManagedObject";
    NSAttributeDescription *name = [NSAttributeDescription new];
    name.name = @"name";
    name.attributeType = NSStringAttributeType;
    NSRelationshipDescription *kids = [NSRelationshipDescription new], *parent = [NSRelationshipDescription new];
    kids.name = @"kids";
    parent.name = @"parent";
    kids.destinationEntity = parent.destinationEntity = item;
    kids.inverseRelationship = parent;
    parent.inverseRelationship = kids;
    parent.maxCount = 1;
    kids.deleteRule = NSCascadeDeleteRule;
    name.optional = kids.optional = parent.optional = YES;
    item.properties = @[ name, kids, parent ];
    NSManagedObjectModel *model = [NSManagedObjectModel new];
    model.entities = @[ item ];
    return model;
}

static NSManagedObjectContext *
new_context(NSPersistentStoreCoordinator *coordinator)
{
    NSManagedObjectContext *c = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSMainQueueConcurrencyType];
    c.persistentStoreCoordinator = coordinator;
    return c;
}

static NSManagedObject *
insert(NSManagedObjectContext *c, NSString *name, NSManagedObject *parent)
{
    NSManagedObject *o = [NSEntityDescription insertNewObjectForEntityForName:@"Item" inManagedObjectContext:c];
    [o setValue:name forKey:@"name"];
    if (parent)
        [o setValue:parent forKey:@"parent"];
    return o;
}

static NSString *
sorted_names(id objects)
{
    NSMutableArray *a = [NSMutableArray array];
    for (id o in objects)
        [a addObject:name_of(o)];
    return [[a sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "];
}

/* Every object as name(children), + new, * changed. */
static NSString *
contents(NSManagedObjectContext *c)
{
    NSMutableArray *a = [NSMutableArray array];
    if (c.persistentStoreCoordinator.persistentStores.count || c.insertedObjects.count)
        for (NSManagedObject *o in [c executeFetchRequest:[NSFetchRequest fetchRequestWithEntityName:@"Item"] error:NULL])
            [a addObject:[NSString stringWithFormat:@"%@(%@)%@%@", name_of(o), sorted_names([o valueForKey:@"kids"]), o.isInserted ? @"+" : @"",
                                                    o.isUpdated ? @"*" : @""]];
    return [[a sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "];
}

static void
undoing(void)
{
    out(@"undoing");
    NSPersistentStoreCoordinator *coordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:new_model()];
    [coordinator addPersistentStoreWithType:NSInMemoryStoreType configuration:nil URL:nil options:nil error:NULL];
    NSManagedObjectContext *c = new_context(coordinator);
    out(@"  undo manager %@", c.undoManager);
    c.undoManager = [NSUndoManager new];
    void (^state)(NSString *) = ^(NSString *label) {
        turn_run_loop();
        out(@"  %@: %@, deleted %lu, undo %d redo %d changes %d", label, contents(c), (unsigned long)c.deletedObjects.count, c.undoManager.canUndo,
            c.undoManager.canRedo, c.hasChanges);
    };
    void (^undo)(void) = ^{ [c undo]; state(@"undo"); };
    void (^redo)(void) = ^{ [c redo]; state(@"redo"); };
    NSManagedObject *a = insert(c, @"a", nil), *b = insert(c, @"b", a);
    state(@"inserted");
    undo();
    redo();
    out(@"  the same object %d", a.managedObjectContext == c);
    out(@"  save %d", [c save:NULL]);
    state(@"saved");
    [a setValue:@"A" forKey:@"name"];
    [a setValue:@"AA" forKey:@"name"];
    state(@"renamed twice");
    undo();
    redo();
    [c deleteObject:a];
    state(@"deleted");
    undo();
    redo();
    undo();
    out(@"  save %d", [c save:NULL]);
    state(@"saved");
    undo();
    undo();
    redo();
    redo();
    out(@"  save %d", [c save:NULL]);
    [c deleteObject:b];
    out(@"  save %d", [c save:NULL]);
    state(@"deletion saved");
    undo();
    out(@"  save %d", [c save:NULL]);
    state(@"saved");
    [a setValue:@"r" forKey:@"name"];
    state(@"renamed");
    [c rollback];
    state(@"rolled back");
    [a setValue:@"r" forKey:@"name"];
    state(@"renamed");
    [c reset];
    state(@"reset");
}

static void
migrating(NSURL *folder)
{
    out(@"migrating");
    NSArray *types = @[ NSSQLiteStoreType, NSBinaryStoreType, NSXMLStoreType, NSInMemoryStoreType ];
    for (NSString *from in types)
        for (NSString *to in [types subarrayWithRange:NSMakeRange(0, 3)]) {
            NSPersistentStoreCoordinator *coordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:new_model()];
            NSMutableString *posts = [NSMutableString string];
            id token = [[NSNotificationCenter defaultCenter] addObserverForName:NSPersistentStoreCoordinatorStoresDidChangeNotification
                                                                         object:coordinator
                                                                          queue:nil
                                                                     usingBlock:^(NSNotification *n) {
                                                                         for (NSString *key in n.userInfo)
                                                                             [posts appendFormat:@" %@ %lu/%lu", key, (unsigned long)[n.userInfo[key] count],
                                                                                                 (unsigned long)[n.object persistentStores].count];
                                                                     }];
            NSURL *url = [folder URLByAppendingPathComponent:[NSString stringWithFormat:@"%@-%@", from, to]];
            NSPersistentStore *store = [coordinator addPersistentStoreWithType:from configuration:nil URL:from == NSInMemoryStoreType ? nil : url options:nil error:NULL];
            NSManagedObjectContext *c = new_context(coordinator);
            NSManagedObject *p = insert(c, @"p", nil);
            insert(c, @"q", p);
            [c save:NULL];
            [p setValue:@"P" forKey:@"name"];
            insert(c, @"r", p);
            NSString *identifier = store.identifier;
            NSURL *moved = [url URLByAppendingPathExtension:@"moved"];
            store = [coordinator migratePersistentStore:store toURL:moved options:nil withType:to error:NULL];
            out(@"  %@ to %@: %@, the same identifier %d, posted%@", from, to, store.type, [store.identifier isEqual:identifier], posts);
            out(@"    %@, in the new store %d", contents(c), p.objectID.persistentStore == store);
            out(@"    save %d: %@", [c save:NULL], contents(c));
            [coordinator removePersistentStore:store error:NULL];
            [[NSNotificationCenter defaultCenter] removeObserver:token];
            coordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:new_model()];
            [coordinator addPersistentStoreWithType:to configuration:nil URL:moved options:nil error:NULL];
            out(@"    read back %@", contents(new_context(coordinator)));
        }
}

@interface Document : NSPersistentDocument
@end
@implementation Document {
    NSManagedObjectModel *_model;
}
- (NSManagedObjectModel *)managedObjectModel { return _model ?: (_model = new_model()); }
- (void)makeWindowControllers {}
- (NSString *)persistentStoreTypeForFileType:(NSString *)type { return type; }
- (BOOL)configurePersistentStoreCoordinatorForURL:(NSURL *)url
                                           ofType:(NSString *)type
                               modelConfiguration:(NSString *)configuration
                                     storeOptions:(NSDictionary *)options
                                            error:(NSError **)error
{
    out(@"    configured for %@ %@ %@ %@", url.lastPathComponent, type, configuration, options);
    return [super configurePersistentStoreCoordinatorForURL:url ofType:type modelConfiguration:configuration storeOptions:options error:error];
}
@end

static void
show(NSString *label, Document *d)
{
    turn_run_loop();
    NSManagedObjectContext *c = d.managedObjectContext;
    out(@"  %@: %@ %@ edited %d, %@, stores %@, undo %d", label, d.fileURL.lastPathComponent, d.fileType, d.isDocumentEdited, contents(c),
        [[c.persistentStoreCoordinator.persistentStores valueForKey:@"type"] componentsJoinedByString:@" "], d.undoManager.canUndo);
}

static void
documents(NSURL *folder)
{
    NSPersistentDocument *plain = [NSPersistentDocument new];
    out(@"NSPersistentDocument: concurrency %lu, the same undo manager %d, store %@, saves in place %d", (unsigned long)plain.managedObjectContext.concurrencyType,
        plain.managedObjectContext.undoManager == plain.undoManager, [plain persistentStoreTypeForFileType:@"x"], [NSPersistentDocument autosavesInPlace]);
    for (NSString *type in @[ NSSQLiteStoreType, NSBinaryStoreType, NSXMLStoreType ]) {
        out(@"documents, %@", type);
        NSURL *one = [folder URLByAppendingPathComponent:[@"one." stringByAppendingString:type]];
        NSURL *two = [folder URLByAppendingPathComponent:[@"two." stringByAppendingString:type]];
        Document *d = [Document new];
        show(@"new", d);
        NSManagedObject *a = insert(d.managedObjectContext, @"a", nil);
        show(@"inserted", d);
        out(@"  save as %d", [d saveToURL:one ofType:type forSaveOperation:NSSaveAsOperation error:NULL]);
        show(@"saved", d);
        insert(d.managedObjectContext, @"b", a);
        show(@"inserted", d);
        out(@"  save %d", [d saveToURL:one ofType:type forSaveOperation:NSSaveOperation error:NULL]);
        show(@"saved", d);
        [d.undoManager undo];
        show(@"undone", d);
        [d.undoManager redo];
        [a setValue:@"aa" forKey:@"name"];
        show(@"renamed", d);
        out(@"  revert %d", [d revertToContentsOfURL:one ofType:type error:NULL]);
        show(@"reverted", d);
        insert(d.managedObjectContext, @"c", nil);
        out(@"  save as %d", [d saveToURL:two ofType:type forSaveOperation:NSSaveAsOperation error:NULL]);
        show(@"saved as two", d);
        insert(d.managedObjectContext, @"d", nil);
        @try {
            [d saveToURL:[folder URLByAppendingPathComponent:@"three"] ofType:type forSaveOperation:NSSaveToOperation error:NULL];
        } @catch (NSException *e) {
            out(@"  save to raised %@", e.name);
        }
        for (NSURL *url in @[ one, two, [folder URLByAppendingPathComponent:@"missing"] ]) {
            NSError *error = nil;
            Document *opened = [[Document alloc] initWithContentsOfURL:url ofType:type error:&error];
            if (opened)
                show(@"opened", opened);
            else
                out(@"  not opened: %@ %ld", error.domain, (long)error.code);
        }
        NSURL *bad = [folder URLByAppendingPathComponent:@"bad"];
        [@"not a store, whatever its type may be" writeToURL:bad atomically:YES encoding:NSUTF8StringEncoding error:NULL];
        NSError *error = nil;
        Document *opened = [[Document alloc] initWithContentsOfURL:bad ofType:type error:&error];
        out(@"  a damaged one opened %d: %@ %ld", opened != nil, error.domain, (long)error.code);
        [d close];
        out(@"  closed: stores %lu, changes %d", (unsigned long)d.managedObjectContext.persistentStoreCoordinator.persistentStores.count,
            d.managedObjectContext.hasChanges);
    }
}

int
main(void)
{
    @autoreleasepool {
        print_image();
        [NSApplication sharedApplication];
        NSURL *folder = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        [[NSFileManager defaultManager] createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        undoing();
        migrating(folder);
        documents(folder);
        [[NSFileManager defaultManager] removeItemAtURL:folder error:NULL];
    }
    return 0;
}
