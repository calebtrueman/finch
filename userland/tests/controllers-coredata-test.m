/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The controllers' Core Data side: entity mode, the default fetch requests, fetching (and
 * lazily), following the context as objects are inserted, changed, deleted and refreshed,
 * adding and removing through the controllers, a tree of managed objects, and content
 * bound to a relationship. And the order of what the array and object controllers post.
 * With an in-memory store made here. Compared with Apple's.
 */
#import "controller-support.h"
#import <CoreData/CoreData.h>

static NSEntityDescription *
entity(NSString *name)
{
    NSEntityDescription *e = [NSEntityDescription new];
    e.name = name;
    e.managedObjectClassName = @"NSManagedObject";
    return e;
}

static NSAttributeDescription *
attribute(NSString *name, NSAttributeType type)
{
    NSAttributeDescription *a = [NSAttributeDescription new];
    a.name = name;
    a.attributeType = type;
    a.optional = YES;
    return a;
}

/* Person(name, age) with a subentity Boss; Folder(name, kids <->> parent). */
static NSManagedObjectContext *
new_context(void)
{
    NSEntityDescription *person = entity(@"Person"), *boss = entity(@"Boss"), *folder = entity(@"Folder");
    NSRelationshipDescription *kids = [NSRelationshipDescription new], *parent = [NSRelationshipDescription new];
    kids.name = @"kids";
    parent.name = @"parent";
    kids.destinationEntity = parent.destinationEntity = folder;
    kids.inverseRelationship = parent;
    parent.inverseRelationship = kids;
    parent.maxCount = 1;
    kids.deleteRule = NSCascadeDeleteRule;
    kids.optional = parent.optional = YES;
    person.properties = @[ attribute(@"name", NSStringAttributeType), attribute(@"age", NSInteger32AttributeType) ];
    person.subentities = @[ boss ];
    folder.properties = @[ attribute(@"name", NSStringAttributeType), kids, parent ];
    NSManagedObjectModel *model = [NSManagedObjectModel new];
    model.entities = @[ person, boss, folder ];
    NSPersistentStoreCoordinator *c = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:model];
    [c addPersistentStoreWithType:NSInMemoryStoreType configuration:nil URL:nil options:nil error:NULL];
    NSManagedObjectContext *x = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSMainQueueConcurrencyType];
    x.persistentStoreCoordinator = c;
    return x;
}

static NSManagedObject *
insert(NSManagedObjectContext *x, NSString *entity, NSString *name, NSInteger age)
{
    NSManagedObject *o = [NSEntityDescription insertNewObjectForEntityForName:entity inManagedObjectContext:x];
    [o setValue:name forKey:@"name"];
    if (![entity isEqualToString:@"Folder"])
        [o setValue:@(age) forKey:@"age"];
    return o;
}

static KeyLog *keylog;
static NSObjectController *controller;

/* (a set has no order: names sorted) */
static NSString *
content(void)
{
    id c = controller.content;
    if (![c isKindOfClass:[NSArray class]])
        return name_of(c);
    NSMutableArray *a = [NSMutableArray array];
    for (id o in c)
        [a addObject:name_of(o)];
    return [NSString stringWithFormat:@"[%@]", [[a sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "]];
}

static void
state(NSString *label)
{
    NSString *posted = keylog.take;
    out(@"%@: %@ selected %@ can %d%d posted %@", label, content(), names(controller.selectedObjects), controller.canAdd, controller.canRemove, posted);
}

static NSArray *
watched_keys(void)
{
    return @[ @"content", @"arrangedObjects", @"selectionIndexes", @"selectedObjects", @"selection", @"canAdd", @"canInsert", @"canRemove",
              @"managedObjectContext", @"entityName", @"fetchPredicate" ];
}

static void
watch(NSObjectController *c)
{
    controller = c;
    keylog = [KeyLog new];
    for (NSString *k in watched_keys())
        if ([c respondsToSelector:NSSelectorFromString(k)])
            [keylog watch:c keys:@[ k ]];
}

static void
print_request(NSFetchRequest *r)
{
    out(@"  request %@ limit %lu sort [%@] where %@ type %lu values %d subentities %d pending %d", r.entityName, (unsigned long)r.fetchLimit,
        [[r.sortDescriptors valueForKey:@"key"] componentsJoinedByString:@","], r.predicate, (unsigned long)r.resultType, r.includesPropertyValues,
        r.includesSubentities, r.includesPendingChanges);
}

/* An array controller of Persons, or an object controller of one. */
static void
flat(Class class)
{
    out(@"%@", class);
    BOOL array = class == [NSArrayController class];
    NSManagedObjectContext *x = new_context();
    insert(x, @"Person", @"ann", 30);
    if (array) {
        insert(x, @"Person", @"bob", 20);
        insert(x, @"Boss", @"cat", 50);
    }
    out(@"saved %d", [x save:NULL]);
    watch([class new]);
    state(@"new");
    controller.entityName = @"Person";
    state(@"entity");
    attempt(@"request without a context", [controller defaultFetchRequest]);
    controller.managedObjectContext = x;
    state(@"context");
    print_request([controller defaultFetchRequest]);
    if (array) {
        NSArrayController *ac = (id)controller;
        for (NSSortDescriptor *d in @[
                 [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:NO selector:@selector(caseInsensitiveCompare:)],
                 [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:NO selector:@selector(localizedStandardCompare:)],
                 [NSSortDescriptor sortDescriptorWithKey:@"missing" ascending:YES],
                 [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:NO comparator:^(id a, id b) { return [a compare:b]; }],
             ]) {
            ac.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:@"age" ascending:YES], d ];
            out(@"  sort by the store: %@", [[[controller defaultFetchRequest].sortDescriptors valueForKey:@"key"] componentsJoinedByString:@","]);
        }
        ac.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES] ];
    }
    [keylog take];
    NSManagedObject *early = array ? insert(x, @"Person", @"dan", 1) : nil;
    [x processPendingChanges];
    state(@"inserted before fetching");
    [controller fetch:nil];
    state(@"fetch:");
    turn_run_loop();
    state(@"fetched");
    NSManagedObject *eve = insert(x, @"Person", @"eve", 5);
    state(@"inserted");
    turn_run_loop();
    state(@"processed at the end of the event");
    [eve setValue:@"eva" forKey:@"name"];
    [x processPendingChanges];
    state(@"renamed");
    insert(x, @"Folder", @"f", 0);
    [x processPendingChanges];
    state(@"another entity");
    insert(x, @"Boss", @"gil", 7);
    [x processPendingChanges];
    state(@"a subentity");
    [x deleteObject:eve];
    [x processPendingChanges];
    state(@"deleted");
    controller.fetchPredicate = [NSPredicate predicateWithFormat:@"age > 10"];
    turn_run_loop();
    state(@"predicate");
    NSManagedObject *hal = insert(x, @"Person", @"hal", 5);
    [x processPendingChanges];
    state(@"inserted, not matching");
    [hal setValue:@40 forKey:@"age"];
    [x processPendingChanges];
    state(@"matches");
    [hal setValue:@4 forKey:@"age"];
    [x processPendingChanges];
    state(@"doesn't");
    if (array) {
        [controller add:nil];
        turn_run_loop();
        state(@"add:");
        [(NSArrayController *)controller setSelectionIndex:1];
        [keylog take];
    }
    NSManagedObject *gone = controller.selectedObjects.firstObject;
    [controller remove:nil];
    state(@"remove:");
    out(@"  deleted %d", gone.isDeleted);
    turn_run_loop();
    state(@"processed");
    NSManagedObject *made = [controller newObject];
    out(@"  newObject %@ inserted %d", made.entity.name, made.isInserted && made.managedObjectContext == x);
    [x deleteObject:made];
    [x processPendingChanges];
    out(@"saved %d", [x save:NULL]);
    state(@"saved");
    if (array) {
        [x refreshObject:controller.selectedObjects[0] mergeChanges:NO];
        [x processPendingChanges];
        state(@"refreshed");
    }
    NSFetchRequest *other = [NSFetchRequest new];
    other.entity = [NSEntityDescription entityForName:@"Folder" inManagedObjectContext:x];
    @try {
        [controller fetchWithRequest:other merge:NO error:NULL];
    } @catch (NSException *e) {
        out(@"  request for another entity raised %@ %d", e.name, [e.reason hasSuffix:@"not consistent with controller configuration"]);
    }
    controller.fetchPredicate = nil;
    if (array) {
        NSFetchRequest *some = [NSFetchRequest new];
        some.entity = [NSEntityDescription entityForName:@"Person" inManagedObjectContext:x];
        some.predicate = [NSPredicate predicateWithFormat:@"name == 'dan'"];
        out(@"  merged %d", [controller fetchWithRequest:some merge:YES error:NULL]);
        state(@"merged");
        [x deleteObject:early];
        controller.usesLazyFetching = YES;
        print_request([controller defaultFetchRequest]);
        [controller fetch:nil];
        turn_run_loop();
        state(@"lazily");
        out(@"  an object %d", [[[(NSArrayController *)controller arrangedObjects] firstObject] isKindOfClass:[NSManagedObject class]]);
        insert(x, @"Person", @"ivy", 60);
        [x processPendingChanges];
        state(@"inserted");
        controller.usesLazyFetching = NO;
    }
    controller.entityName = @"Nope";
    attempt(@"no such entity", [controller defaultFetchRequest]);
    attempt(@"no such entity", [controller newObject]);
    controller.entityName = @"Person";
    turn_run_loop();
    [keylog take];
    [x reset];
    turn_run_loop();
    state(@"reset");
    if (!array)
        controller.fetchPredicate = [NSPredicate predicateWithFormat:@"name == 'gil'"];
    [controller fetch:nil];
    turn_run_loop();
    state(@"fetched again");
    NSManagedObjectContext *y = new_context();
    insert(y, @"Person", @"zed", 99);
    [y processPendingChanges];
    controller.fetchPredicate = nil;
    turn_run_loop();
    [keylog take];
    controller.automaticallyPreparesContent = YES;
    controller.managedObjectContext = y;
    state(@"another context");
    turn_run_loop();
    state(@"fetched");
    controller.managedObjectContext = nil;
    state(@"no context");
}

static void
tree(void)
{
    out(@"NSTreeController");
    NSManagedObjectContext *x = new_context();
    NSManagedObject *a = insert(x, @"Folder", @"a", 0), *b = insert(x, @"Folder", @"b", 0), *c = insert(x, @"Folder", @"c", 0);
    [b setValue:a forKey:@"parent"];
    [x processPendingChanges];
    NSTreeController *t = [NSTreeController new];
    void (^show)(NSString *) = ^(NSString *label) {
        out(@"%@: %@ selected %@ can %d%d%d%d", label, tree_string(t.arrangedObjects), paths_string(t.selectionIndexPaths), t.canAdd, t.canRemove,
            t.canAddChild, t.canInsert);
    };
    t.childrenKeyPath = @"kids";
    t.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES] ];
    t.entityName = @"Folder";
    show(@"no context");
    t.managedObjectContext = x;
    print_request([t defaultFetchRequest]);
    t.fetchPredicate = [NSPredicate predicateWithFormat:@"parent == nil"];
    [t fetch:nil];
    turn_run_loop();
    show(@"fetched");
    out(@"  leaves %d %d", [[t.arrangedObjects childNodes][0] isLeaf], [[t.arrangedObjects childNodes][1] isLeaf]);
    NSManagedObject *d = insert(x, @"Folder", @"d", 0);
    [x processPendingChanges];
    show(@"a root inserted");
    [insert(x, @"Folder", @"e", 0) setValue:c forKey:@"parent"];
    [x processPendingChanges];
    show(@"a child inserted");
    [t setSelectionIndexPath:path(@"0")];
    [t add:nil];
    turn_run_loop();
    show(@"add:");
    [t setSelectionIndexPath:path(@"0")];
    [t addChild:nil];
    turn_run_loop();
    show(@"addChild:");
    out(@"  in the relationship %lu", (unsigned long)[[a valueForKey:@"kids"] count]);
    [t setSelectionIndexPath:path(@"1")];
    [t remove:nil];
    show(@"remove:");
    out(@"  deleted %d", c.isDeleted);
    turn_run_loop();
    [d setValue:@"0d" forKey:@"name"];
    [x processPendingChanges];
    show(@"renamed");
    [t moveNode:[t.arrangedObjects descendantNodeAtIndexPath:path(@"1")] toIndexPath:path(@"0.0")];
    show(@"moved");
    out(@"  its parent %@", name_of([d valueForKey:@"parent"]));
}

static void
relationship(BOOL deletes)
{
    out(@"content bound to a relationship, %@", deletes ? @"deleting" : @"not deleting");
    NSManagedObjectContext *x = new_context();
    NSManagedObject *a = insert(x, @"Folder", @"a", 0);
    for (NSString *name in @[ @"b", @"c" ])
        [insert(x, @"Folder", name, 0) setValue:a forKey:@"parent"];
    [x processPendingChanges];
    NSArrayController *ac = [NSArrayController new];
    ac.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES] ];
    ac.entityName = @"Folder";
    ac.managedObjectContext = x;
    [ac bind:@"contentSet" toObject:a withKeyPath:@"kids" options:@{ NSDeletesObjectsOnRemoveBindingsOption : @(deletes) }];
    watch(ac);
    state(@"bound");
    [ac add:nil];
    turn_run_loop();
    state(@"add:");
    NSManagedObject *added = ac.selectedObjects.firstObject;
    out(@"  %lu children, its parent %@", (unsigned long)[[a valueForKey:@"kids"] count], name_of([added valueForKey:@"parent"]));
    [ac remove:nil];
    state(@"remove:");
    out(@"  %lu children, deleted %d", (unsigned long)[[a valueForKey:@"kids"] count], added.isDeleted);
    turn_run_loop();
    [keylog take];
    NSManagedObject *z = insert(x, @"Folder", @"z", 0);
    [z setValue:a forKey:@"parent"];
    [x processPendingChanges];
    state(@"inserted");
    [x deleteObject:z];
    [x processPendingChanges];
    state(@"deleted");
    [ac fetch:nil];
    turn_run_loop();
    state(@"fetch:");
    [ac unbind:@"contentSet"];
}

/* What the plain controllers post, in order. */
static void
posts(void)
{
    out(@"posts");
    NSArrayController *a = [NSArrayController new];
    NSObjectController *b = [NSObjectController new];
    KeyLog *k = [KeyLog new];
    [k watch:a keys:@[ @"content", @"arrangedObjects", @"selectionIndexes", @"selectionIndex", @"selectedObjects", @"selection", @"canAdd",
                       @"canInsert", @"canRemove", @"canSelectNext", @"canSelectPrevious", @"editable", @"sortDescriptors", @"filterPredicate" ]];
    [k watch:b keys:@[ @"content", @"selectedObjects", @"selection", @"canAdd", @"canRemove", @"editable" ]];
#define step(...) do { __VA_ARGS__; out(@"  %s: %@", #__VA_ARGS__, k.take); } while (0)
    step(a.content = [@[ @{ @"n" : @1 }, @{ @"n" : @2 } ] mutableCopy]);
    step(a.selectionIndex = 1);
    step([a rearrangeObjects]);
    step(a.editable = NO);
    step(a.editable = YES);
    step([a insertObject:@{} atArrangedObjectIndex:0]);
    step([a removeObjectAtArrangedObjectIndex:0]);
    step(a.sortDescriptors = @[ [NSSortDescriptor sortDescriptorWithKey:@"n" ascending:YES] ]);
    step(a.filterPredicate = [NSPredicate predicateWithValue:NO]);
    step([a addObject:@{}]);
    step(a.filterPredicate = nil);
    step(a.content = nil);
    step(a.content = nil);
    step(a.content = @{});
    out(@"  content is an array %d", [a.content isKindOfClass:[NSArray class]]);
    step(b.content = @1);
    step(b.content = @1);
    step(b.editable = NO);
    step([b removeObject:@3]);
    step([b removeObject:@1]);
    step([b addObject:@2]);
}

int
main(void)
{
    @autoreleasepool {
        print_image();
        [NSApplication sharedApplication];
        flat([NSArrayController class]);
        flat([NSObjectController class]);
        tree();
        relationship(NO);
        relationship(YES);
        posts();
    }
    return 0;
}
