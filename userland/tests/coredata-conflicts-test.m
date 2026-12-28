/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-coredata-conflicts-test: what is left of two objects with one unique value under each
 * merge policy, objects after their deletion was saved, copies of a model's parts, what a model
 * keeps when archived, and files that aren't stores (diff Apple's and Finch's).
 */
#import <CoreData/CoreData.h>
#include <dlfcn.h>

static NSAttributeDescription *A(NSString *name, NSAttributeType type)
{
    NSAttributeDescription *a = [NSAttributeDescription new];
    a.name = name; a.attributeType = type; a.optional = YES;
    return a;
}
static NSManagedObjectContext *context_for(NSPersistentStoreCoordinator *coordinator)
{
    NSManagedObjectContext *context = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSMainQueueConcurrencyType];
    context.persistentStoreCoordinator = coordinator;
    return context;
}
static const char *text(id value) { return value ? [value description].UTF8String : "nil"; }
static NSManagedObject *make(NSManagedObjectContext *context, NSDictionary *values)
{
    NSManagedObject *o = [NSEntityDescription insertNewObjectForEntityForName:@"T" inManagedObjectContext:context];
    [o setValuesForKeysWithDictionary:values];
    return o;
}

/* A stored object and a new one with the same unique name; the stored one is in the saving context or not. */
static void conflict(NSString *directory, NSMergePolicyType type, BOOL loaded)
{
    printf("policy %ld, loaded %d\n", (long)type, loaded);
    NSEntityDescription *e = [NSEntityDescription new];
    e.name = @"T";
    e.properties = @[A(@"name", NSStringAttributeType), A(@"v", NSInteger64AttributeType), A(@"w", NSInteger64AttributeType)];
    e.uniquenessConstraints = @[@[@"name"]];
    NSManagedObjectModel *m = [NSManagedObjectModel new];
    m.entities = @[e];
    NSPersistentStoreCoordinator *coordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:m];
    NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingFormat:@"/%ld%d.store", (long)type, loaded]];
    NSError *error = nil;
    [coordinator addPersistentStoreWithType:NSSQLiteStoreType configuration:nil URL:url options:nil error:&error];
    NSManagedObjectContext *context = context_for(coordinator), *other = context_for(coordinator);
    context.mergePolicy = [[NSMergePolicy alloc] initWithMergeType:type];
    NSManagedObject *stored = make(loaded ? context : other, @{ @"name" : @"a", @"v" : @1, @"w" : @10 });
    [stored.managedObjectContext save:&error];
    NSManagedObject *same = make(context, @{ @"name" : @"a", @"v" : @2 }), *free_ = make(context, @{ @"name" : @"z", @"v" : @3 });
    error = nil;
    BOOL saved = [context save:&error];
    printf("  saved %d, error %ld\n", saved, (long)error.code);
    for (NSConstraintConflict *c in error.userInfo[NSPersistentStoreSaveConflictsErrorKey])
        printf("  conflict over %s = %s, stored %s, %lu objects\n", [c.constraint componentsJoinedByString:@","].UTF8String, text(c.constraintValues[@"name"]),
               text(c.databaseObject.objectID.URIRepresentation.lastPathComponent), c.conflictingObjects.count);
    for (NSManagedObject *o in @[stored, same, free_])
        printf("  object %s name %s v %s w %s, inserted %d updated %d deleted %d, in a context %d, fault %d\n", o.objectID.isTemporaryID ? "new" : "saved", text([o valueForKey:@"name"]),
               text([o valueForKey:@"v"]), text([o valueForKey:@"w"]), o.isInserted, o.isUpdated, o.isDeleted, o.managedObjectContext != nil, o.isFault);
    NSFetchRequest *fetch = [NSFetchRequest fetchRequestWithEntityName:@"T"];
    fetch.sortDescriptors = @[[NSSortDescriptor sortDescriptorWithKey:@"name" ascending:YES]];
    for (NSManagedObject *o in [context_for(coordinator) executeFetchRequest:fetch error:NULL])
        printf("  row %s v %s w %s\n", text([o valueForKey:@"name"]), text([o valueForKey:@"v"]), text([o valueForKey:@"w"]));
}
/* One object changed (or deleted) in two contexts: the second to save finds another version. */
static void versions(NSString *directory, NSMergePolicyType type, int kind)
{
    static const char *kinds[] = { "both changed", "the other deleted", "deleted here, the other changed", "refreshed first" };
    printf("policy %ld, %s\n", (long)type, kinds[kind]);
    NSEntityDescription *e = [NSEntityDescription new];
    e.name = @"T";
    e.properties = @[A(@"name", NSStringAttributeType), A(@"v", NSInteger64AttributeType), A(@"w", NSInteger64AttributeType)];
    NSManagedObjectModel *m = [NSManagedObjectModel new];
    m.entities = @[e];
    NSPersistentStoreCoordinator *coordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:m];
    NSURL *url = [NSURL fileURLWithPath:[directory stringByAppendingFormat:@"/v%ld%d.store", (long)type, kind]];
    NSError *error = nil;
    [coordinator addPersistentStoreWithType:NSSQLiteStoreType configuration:nil URL:url options:nil error:&error];
    NSManagedObjectContext *context = context_for(coordinator), *other = context_for(coordinator);
    context.mergePolicy = [[NSMergePolicy alloc] initWithMergeType:type];
    NSManagedObject *mine = make(context, @{ @"name" : @"a", @"v" : @1, @"w" : @10 });
    [context save:&error];
    NSManagedObject *theirs = [other existingObjectWithID:mine.objectID error:&error];
    if (kind == 1) [other deleteObject:theirs];
    else [theirs setValuesForKeysWithDictionary:@{ @"v" : @2, @"w" : @20 }];
    if (![other save:&error]) printf("  the other can't save\n");
    if (kind == 3) [context refreshObject:mine mergeChanges:NO];
    if (kind == 2) [context deleteObject:mine];
    else { [mine setValue:@3 forKey:@"v"]; [mine setValue:@"mine" forKey:@"name"]; }
    error = nil;
    BOOL saved = [context save:&error];
    printf("  saved %d, error %ld with %s\n", saved, (long)error.code, text([[error.userInfo.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","]));
    for (NSMergeConflict *c in error.userInfo[@"conflictList"])
        printf("  conflict: versions %lu and %lu, object v %s, cached v %s, stored %s\n", c.oldVersionNumber, c.newVersionNumber, text(c.objectSnapshot[@"v"]), text(c.cachedSnapshot[@"v"]),
               c.persistedSnapshot ? text(c.persistedSnapshot[@"v"]) : "nil");
    printf("  object name %s v %s w %s, inserted %d updated %d deleted %d, in a context %d, fault %d\n", text([mine valueForKey:@"name"]), text([mine valueForKey:@"v"]), text([mine valueForKey:@"w"]),
           mine.isInserted, mine.isUpdated, mine.isDeleted, mine.managedObjectContext != nil, mine.isFault);
    for (NSManagedObject *o in [context_for(coordinator) executeFetchRequest:[NSFetchRequest fetchRequestWithEntityName:@"T"] error:NULL])
        printf("  row %s v %s w %s\n", text([o valueForKey:@"name"]), text([o valueForKey:@"v"]), text([o valueForKey:@"w"]));
}

static void conflicts(NSString *directory)
{
    const NSMergePolicyType types[] = { NSErrorMergePolicyType, NSMergeByPropertyStoreTrumpMergePolicyType, NSMergeByPropertyObjectTrumpMergePolicyType, NSOverwriteMergePolicyType, NSRollbackMergePolicyType };
    for (int i = 0; i < 5; i++)
        for (int loaded = 0; loaded < 2; loaded++) conflict(directory, types[i], loaded);
    for (int i = 0; i < 5; i++)
        for (int kind = 0; kind < 4; kind++) versions(directory, types[i], kind);
}

static void deletion(void)
{
    NSEntityDescription *e = [NSEntityDescription new];
    e.name = @"T"; e.properties = @[A(@"name", NSStringAttributeType)];
    NSManagedObjectModel *m = [NSManagedObjectModel new];
    m.entities = @[e];
    NSPersistentStoreCoordinator *coordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:m];
    [coordinator addPersistentStoreWithType:NSInMemoryStoreType configuration:nil URL:nil options:nil error:NULL];
    NSManagedObjectContext *context = context_for(coordinator);
    context.undoManager = [NSUndoManager new];
    context.undoManager.groupsByEvent = NO;
    [context.undoManager beginUndoGrouping];
    NSManagedObject *o = make(context, @{ @"name" : @"v" });
    [context save:NULL];
    [context.undoManager endUndoGrouping];
    NSManagedObjectID *objectID = o.objectID;
    [context.undoManager beginUndoGrouping];
    [context deleteObject:o];
    [context processPendingChanges];
    [context.undoManager endUndoGrouping];
    printf("deleted %d, in the context %d, name %s\n", o.isDeleted, o.managedObjectContext != nil, text([o valueForKey:@"name"]));
    [context save:NULL];
    printf("saved: deleted %d, in the context %d, fault %d, same ID %d, name %s\n", o.isDeleted, o.managedObjectContext != nil, o.isFault, [o.objectID isEqual:objectID], text([o valueForKey:@"name"]));
    NSError *error = nil;
    id existing = [context existingObjectWithID:objectID error:&error];
    printf("registered %d of %lu, existing %d error %ld\n", [context objectRegisteredForID:objectID] != nil, context.registeredObjects.count, existing != nil, (long)error.code);
    [context undo];
    printf("undone: in the context %d, inserted %d, name %s\n", o.managedObjectContext != nil, o.isInserted, text([o valueForKey:@"name"]));
}

static void copies(void)
{
    NSEntityDescription *a = [NSEntityDescription new], *b = [NSEntityDescription new], *s = [NSEntityDescription new];
    a.name = @"A"; b.name = @"B"; s.name = @"S";
    NSRelationshipDescription *r = [NSRelationshipDescription new], *i = [NSRelationshipDescription new];
    r.name = @"r"; r.destinationEntity = b; r.minCount = 2; r.maxCount = 5; r.deleteRule = NSCascadeDeleteRule; r.ordered = YES;
    i.name = @"i"; i.destinationEntity = a;
    r.inverseRelationship = i; i.inverseRelationship = r;
    NSAttributeDescription *n = A(@"n", NSStringAttributeType);
    NSFetchedPropertyDescription *f = [NSFetchedPropertyDescription new];
    f.name = @"f"; f.fetchRequest = [NSFetchRequest new]; f.fetchRequest.entity = b;
    a.properties = @[r, n, f]; b.properties = @[i]; a.subentities = @[s];
    a.indexes = @[[[NSFetchIndexDescription alloc] initWithName:@"ix" elements:@[[[NSFetchIndexElementDescription alloc] initWithProperty:n collationType:NSFetchIndexElementTypeBinary]]]];
    a.uniquenessConstraints = @[@[@"n"]];
    NSRelationshipDescription *rc = [r copy];
    printf("relationship to %s, inverse %s, %lu to %lu, rule %lu, ordered %d, entity %s\n", text(rc.destinationEntity.name), text(rc.inverseRelationship.name), rc.minCount, rc.maxCount, rc.deleteRule, rc.isOrdered, text(rc.entity.name));
    NSEntityDescription *ac = [a copy];
    printf("entity has %lu properties, its own %d, %lu subentities, %lu indexes, %lu constraints\n", ac.properties.count, ac.propertiesByName[@"n"] != n, ac.subentities.count, ac.indexes.count, ac.uniquenessConstraints.count);
    NSManagedObjectModel *m = [NSManagedObjectModel new];
    m.entities = @[a, b, s];
    for (int used = 0; used < 2; used++) {
        printf("used %d: S has %lu, n of %s, its own %d, r of %s, inverse %s, %lu indexes, %lu constraints\n", used, s.properties.count, text(s.propertiesByName[@"n"].entity.name), s.propertiesByName[@"n"] != n,
               text(s.propertiesByName[@"r"].entity.name), text(s.relationshipsByName[@"r"].inverseRelationship.name), s.indexes.count, s.uniquenessConstraints.count);
        if (!used) (void)[[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:m];
    }
    NSManagedObjectModel *mc = [m copy];
    printf("model: own entities %d, own properties %d, S has %lu, r goes to its own B %d\n", mc.entitiesByName[@"A"] != a, mc.entitiesByName[@"A"].propertiesByName[@"n"] != n, mc.entitiesByName[@"S"].properties.count,
           mc.entitiesByName[@"A"].relationshipsByName[@"r"].destinationEntity == mc.entitiesByName[@"B"]);
}

static NSString *keys(NSError *error) { return [[error.userInfo.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","]; }
static void not_stores(NSString *directory)
{
    NSString *none = [directory stringByAppendingPathComponent:@"none"], *words = [directory stringByAppendingPathComponent:@"text"];
    [@"this is not a database, only a text that is long enough to be one" writeToFile:words atomically:YES encoding:NSUTF8StringEncoding error:NULL];
    NSEntityDescription *e = [NSEntityDescription new];
    e.name = @"T";
    NSManagedObjectModel *m = [NSManagedObjectModel new];
    m.entities = @[e];
    for (NSString *path in @[none, words]) {
        NSError *error = nil;
        NSURL *url = [NSURL fileURLWithPath:path];
        NSDictionary *metadata = [NSPersistentStoreCoordinator metadataForPersistentStoreOfType:NSSQLiteStoreType URL:url options:nil error:&error];
        printf("%s: metadata %d, %s %ld with %s\n", path.lastPathComponent.UTF8String, metadata != nil, text(error.domain), (long)error.code, text(keys(error)));
        for (NSNumber *readOnly in @[@YES, @NO]) {
            error = nil;
            NSPersistentStoreCoordinator *coordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:m];
            id store = [coordinator addPersistentStoreWithType:NSSQLiteStoreType configuration:nil URL:url options:@{ NSReadOnlyPersistentStoreOption : readOnly } error:&error];
            printf("  opened %d, read only %d, %s %ld with %s\n", store != nil, readOnly.boolValue, text(error.domain), (long)error.code, text(keys(error)));
        }
    }
}

static void archives(void)
{
    NSEntityDescription *a = [NSEntityDescription new], *s = [NSEntityDescription new];
    a.name = @"A"; s.name = @"S"; s.managedObjectClassName = @"Sub";
    NSDerivedAttributeDescription *derived = [NSDerivedAttributeDescription new];
    derived.name = @"d"; derived.attributeType = NSStringAttributeType; derived.derivationExpression = [NSExpression expressionWithFormat:@"canonical:(n)"];
    NSAttributeDescription *n = A(@"n", NSStringAttributeType);
    n.defaultValue = @"none"; n.userInfo = @{ @"k" : @"v" };
    [n setValidationPredicates:@[[NSPredicate predicateWithFormat:@"length >= 1"]] withValidationWarnings:@[@"short"]];
    a.properties = @[n, derived]; s.properties = @[A(@"own", NSDateAttributeType)];
    a.subentities = @[s]; a.uniquenessConstraints = @[@[@"n"]];
    a.renamingIdentifier = @"Old"; a.versionHashModifier = @"mod";
    NSManagedObjectModel *m = [NSManagedObjectModel new];
    m.entities = @[a, s]; m.versionIdentifiers = [NSSet setWithObject:@"v1"];
    [m setEntities:@[a] forConfiguration:@"Some"];
    NSFetchRequest *all = [NSFetchRequest new];
    all.entity = a;
    [m setFetchRequestTemplate:all forName:@"all"];
    NSError *error = nil;
    NSData *data = [NSKeyedArchiver archivedDataWithRootObject:m requiringSecureCoding:YES error:&error];
    NSManagedObjectModel *r = [NSKeyedUnarchiver unarchivedObjectOfClass:NSManagedObjectModel.class fromData:data error:&error];
    printf("read %d %s, hashes equal %d, checksum equal %d\n", r != nil, error.description.UTF8String, [r.entityVersionHashesByName isEqual:m.entityVersionHashesByName], [r.versionChecksum isEqual:m.versionChecksum]);
    printf("entities %s, versions %lu, templates %s, Some has %lu\n", [[r.entitiesByName.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","].UTF8String,
           r.versionIdentifiers.count, [r.fetchRequestTemplatesByName.allKeys componentsJoinedByString:@","].UTF8String, [r entitiesForConfiguration:@"Some"].count);
    NSEntityDescription *ra = r.entitiesByName[@"A"], *rs = r.entitiesByName[@"S"];
    NSAttributeDescription *rn = ra.attributesByName[@"n"];
    printf("A: renamed %s modifier %s unique %lu; S: class %s super %s has %s\n", ra.renamingIdentifier.UTF8String, ra.versionHashModifier.UTF8String, ra.uniquenessConstraints.count,
           rs.managedObjectClassName.UTF8String, rs.superentity.name.UTF8String, [[rs.propertiesByName.allKeys sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","].UTF8String);
    printf("n: default %s info %s predicates %s warnings %s optional %d; d: %s\n", [rn.defaultValue UTF8String], [rn.userInfo[@"k"] UTF8String], rn.validationPredicates.description.UTF8String,
           rn.validationWarnings.description.UTF8String, rn.isOptional, [(NSDerivedAttributeDescription *)ra.attributesByName[@"d"] derivationExpression].description.UTF8String);
}

int main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IONBF, 0);
        Dl_info info = {0};
        dladdr((__bridge const void *)NSManagedObjectContext.class, &info);
        printf("CoreData %s\n", info.dli_fname);
        NSString *directory = [NSTemporaryDirectory() stringByAppendingPathComponent:[@"finch-coredata-conflicts-" stringByAppendingFormat:@"%d", getpid()]];
        [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
        puts("-- conflicts"); conflicts(directory);
        puts("-- deletion"); deletion();
        puts("-- copies"); copies();
        puts("-- archives"); archives();
        puts("-- not stores"); not_stores(directory);
        [NSFileManager.defaultManager removeItemAtPath:directory error:NULL];
    }
    return 0;
}
