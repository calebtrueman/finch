/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-coredata-sqlite-test write|read STORE (both print what is in it): a SQLite store with every kind of attribute,
 * relationship and index, subentities, composites, long data and history, made by one CoreData and
 * read by the other: its model (kept in the store), its tables, its objects and its history.
 */
#import <CoreData/CoreData.h>
#import <sqlite3.h>
#include <dlfcn.h>

static NSAttributeDescription *A(NSString *name, NSAttributeType type)
{
    NSAttributeDescription *a = [NSAttributeDescription new];
    a.name = name; a.attributeType = type; a.optional = YES;
    return a;
}
static NSEntityDescription *E(NSString *name, NSArray *properties)
{
    NSEntityDescription *e = [NSEntityDescription new];
    e.name = name; e.properties = [@[A(@"label", NSStringAttributeType)] arrayByAddingObjectsFromArray:properties];
    return e;
}
static NSRelationshipDescription *half(NSString *name, NSEntityDescription *to, BOOL many, BOOL ordered)
{
    NSRelationshipDescription *r = [NSRelationshipDescription new];
    r.name = name; r.destinationEntity = to; r.maxCount = many ? 0 : 1; r.optional = YES; r.ordered = ordered;
    return r;
}
static void relate(NSEntityDescription *a, NSString *an, BOOL am, BOOL ao, NSEntityDescription *b, NSString *bn, BOOL bm, BOOL bo)
{
    NSRelationshipDescription *x = half(an, b, am, ao), *y = a == b && [an isEqual:bn] ? x : half(bn, a, bm, bo);
    x.inverseRelationship = y; y.inverseRelationship = x;
    a.properties = [a.properties arrayByAddingObject:x];
    if (y != x) b.properties = [b.properties arrayByAddingObject:y];
}

static NSManagedObjectModel *model(void)
{
    NSEntityDescription *base = E(@"Base", @[A(@"b1", NSInteger16AttributeType)]);
    NSEntityDescription *one = [NSEntityDescription new], *two = [NSEntityDescription new], *zed, *mid;
    one.name = @"One"; two.name = @"Two";
    one.properties = @[A(@"extra", NSStringAttributeType), A(@"num", NSInteger64AttributeType), A(@"uid", NSUUIDAttributeType), A(@"uri", NSURIAttributeType)];
    two.properties = @[A(@"extra", NSDateAttributeType), A(@"num", NSInteger32AttributeType), A(@"dec", NSDecimalAttributeType)];
    zed = E(@"Zed", @[A(@"blob", NSBinaryDataAttributeType), A(@"yes", NSBooleanAttributeType), A(@"dbl", NSDoubleAttributeType), A(@"flt", NSFloatAttributeType), A(@"tr", NSTransformableAttributeType)]);
    mid = E(@"Mid", @[A(@"x", NSStringAttributeType)]);
    NSCompositeAttributeDescription *place = [NSCompositeAttributeDescription new];
    place.name = @"place"; place.optional = YES;
    place.elements = @[A(@"city", NSStringAttributeType), A(@"lat", NSDoubleAttributeType), A(@"x", NSStringAttributeType)];
    mid.properties = [mid.properties arrayByAddingObject:place];
    [(NSAttributeDescription *)zed.propertiesByName[@"blob"] setAllowsExternalBinaryDataStorage:YES];
    [(NSAttributeDescription *)zed.propertiesByName[@"tr"] setValueTransformerName:@"NSSecureUnarchiveFromData"];
    [(NSAttributeDescription *)mid.propertiesByName[@"x"] setPreservesValueInHistoryOnDeletion:YES];
    [(NSAttributeDescription *)base.propertiesByName[@"label"] setPreservesValueInHistoryOnDeletion:YES];
    relate(mid, @"zeds", YES, NO, zed, @"mids", YES, NO);
    relate(mid, @"friends", YES, NO, mid, @"friends", YES, NO);
    relate(mid, @"line", YES, YES, zed, @"owner", NO, NO);
    relate(mid, @"ordz", YES, YES, zed, @"ordm", YES, YES);
    relate(mid, @"o1", NO, NO, zed, @"o2", NO, NO);
    relate(base, @"mm", YES, NO, mid, @"bases", YES, NO);
    relate(base, @"only", NO, NO, mid, @"onlys", YES, YES);
    relate(two, @"mm2", YES, NO, mid, @"twos", YES, NO);
    zed.properties = [zed.properties arrayByAddingObjectsFromArray:@[half(@"loose", base, YES, NO), half(@"loose1", base, NO, NO)]];
    base.subentities = @[one, two];
    base.uniquenessConstraints = @[@[@"label"]];
    mid.indexes = @[[[NSFetchIndexDescription alloc] initWithName:@"byX" elements:@[
        [[NSFetchIndexElementDescription alloc] initWithProperty:mid.propertiesByName[@"x"] collationType:NSFetchIndexElementTypeBinary]]]];
    NSManagedObjectModel *m = [NSManagedObjectModel new];
    m.entities = @[zed, two, mid, base, one];
    m.versionIdentifiers = [NSSet setWithObject:@"first"];
    return m;
}

static NSManagedObjectContext *open_store(NSURL *url, NSManagedObjectModel *m)
{
    NSError *error = nil;
    NSPersistentStoreCoordinator *coordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:m];
    if (![coordinator addPersistentStoreWithType:NSSQLiteStoreType configuration:nil URL:url options:@{ NSPersistentHistoryTrackingKey : @YES } error:&error]) {
        printf("cannot open: %s\n", error.description.UTF8String);
        exit(1);
    }
    NSManagedObjectContext *context = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSMainQueueConcurrencyType];
    context.persistentStoreCoordinator = coordinator;
    return context;
}
static void save(NSManagedObjectContext *context)
{
    NSError *error = nil;
    if (![context save:&error]) { printf("cannot save: %s\n", error.description.UTF8String); exit(1); }
}

static void write_store(NSURL *url)
{
    for (NSString *suffix in @[@"", @"-wal", @"-shm"]) [NSFileManager.defaultManager removeItemAtPath:[url.path stringByAppendingString:suffix] error:NULL];
    NSManagedObjectContext *context = open_store(url, model());
    context.name = @"writer"; context.transactionAuthor = @"author";
    id (^make)(NSString *, NSString *) = ^(NSString *entity, NSString *label) {
        id o = [NSEntityDescription insertNewObjectForEntityForName:entity inManagedObjectContext:context];
        [o setValue:label forKey:@"label"];
        return o;
    };
    /* one save each, so that the rows' numbers are the same */
    NSMutableDictionary *o = [NSMutableDictionary dictionary];
    for (NSArray *p in @[@[@"Mid", @"m1"], @[@"Mid", @"m2"], @[@"Zed", @"z1"], @[@"Zed", @"z2"], @[@"Zed", @"z3"], @[@"One", @"one"], @[@"Two", @"two"], @[@"Base", @"base"], @[@"Base", @"gone"]]) {
        o[p[1]] = make(p[0], p[1]);
        save(context);
    }
    [o[@"m1"] setValue:@"q" forKey:@"x"];
    [o[@"m1"] setValue:@{ @"city" : @"c", @"lat" : @2, @"x" : @"cx" } forKey:@"place"];
    save(context);
    [o[@"z1"] setValuesForKeysWithDictionary:@{ @"blob" : [@"hi" dataUsingEncoding:NSUTF8StringEncoding], @"yes" : @YES, @"dbl" : @1.5, @"flt" : @2.5, @"tr" : @[@1, @"s"] }];
    save(context);
    [o[@"z2"] setValue:[NSMutableData dataWithLength:200000] forKey:@"blob"];
    save(context);
    [o[@"one"] setValuesForKeysWithDictionary:@{ @"uid" : [[NSUUID alloc] initWithUUIDString:@"11111111-2222-3333-4444-555555555555"], @"uri" : [NSURL URLWithString:@"http://a.b"], @"extra" : @"ex", @"num" : @(1LL << 40) }];
    save(context);
    [o[@"two"] setValuesForKeysWithDictionary:@{ @"extra" : [NSDate dateWithTimeIntervalSinceReferenceDate:5.25], @"dec" : [NSDecimalNumber decimalNumberWithString:@"1.10"], @"b1" : @-3 }];
    save(context);
    [o[@"m1"] setValue:[NSSet setWithObjects:o[@"z1"], o[@"z2"], nil] forKey:@"zeds"]; save(context);
    [o[@"m1"] setValue:[NSSet setWithObjects:o[@"m2"], o[@"m1"], nil] forKey:@"friends"]; save(context);
    [o[@"m1"] setValue:[NSOrderedSet orderedSetWithObjects:o[@"z3"], o[@"z1"], o[@"z2"], nil] forKey:@"line"]; save(context);
    [o[@"m1"] setValue:[NSOrderedSet orderedSetWithObjects:o[@"z2"], o[@"z1"], nil] forKey:@"ordz"]; save(context);
    [o[@"m1"] setValue:o[@"z1"] forKey:@"o1"]; save(context);
    [o[@"m2"] setValue:[NSSet setWithObjects:o[@"one"], o[@"two"], o[@"base"], nil] forKey:@"bases"]; save(context);
    [o[@"m2"] setValue:[NSOrderedSet orderedSetWithObjects:o[@"two"], o[@"base"], o[@"one"], nil] forKey:@"onlys"]; save(context);
    [o[@"m2"] setValue:[NSSet setWithObject:o[@"two"]] forKey:@"twos"]; save(context);
    [o[@"z1"] setValue:[NSSet setWithObjects:o[@"one"], o[@"base"], nil] forKey:@"loose"]; save(context);
    [o[@"z1"] setValue:o[@"two"] forKey:@"loose1"]; save(context);
    [context deleteObject:o[@"gone"]]; save(context);
}

static int count_row(void *into, int n, char **values, char **names)
{
    (void)names;
    NSMutableString *line = [NSMutableString string];
    for (int i = 0; i < n; i++) [line appendFormat:@"%s%s", i ? "|" : "", values[i] ?: "NULL"];
    [(__bridge NSMutableArray *)into addObject:line];
    return 0;
}

static void read_store(NSURL *url)
{
    NSError *error = nil;
    NSManagedObjectModel *kept = nil;
    if (@available(macOS 26.4, *)) kept = [NSPersistentStoreCoordinator cachedModelForPersistentStoreAtURL:url options:nil error:&error];
    printf("the kept model %d, versions %s, compatible %d\n", kept != nil, kept.versionIdentifiers.anyObject ? [kept.versionIdentifiers.anyObject UTF8String] : "none",
           [kept isConfiguration:nil compatibleWithStoreMetadata:[NSPersistentStoreCoordinator metadataForPersistentStoreOfType:NSSQLiteStoreType URL:url options:nil error:NULL]]);
    NSManagedObjectModel *m = model();
    for (NSString *name in [m.entitiesByName.allKeys sortedArrayUsingSelector:@selector(compare:)])
        printf("  %s same hash %d, %lu properties\n", name.UTF8String, [kept.entitiesByName[name].versionHash isEqual:m.entitiesByName[name].versionHash], kept.entitiesByName[name].properties.count);
    NSManagedObjectContext *context = open_store(url, kept ?: m);
    NSMutableArray *objects = [NSMutableArray array];
    for (NSString *entity in @[@"Base", @"Mid", @"Zed"]) [objects addObjectsFromArray:[context executeFetchRequest:[NSFetchRequest fetchRequestWithEntityName:entity] error:&error] ?: @[]];
    for (NSManagedObject *o in [objects sortedArrayUsingDescriptors:@[[NSSortDescriptor sortDescriptorWithKey:@"label" ascending:YES]]]) {
        printf("%s %s %s\n", [[o valueForKey:@"label"] UTF8String], o.entity.name.UTF8String, o.objectID.URIRepresentation.lastPathComponent.UTF8String);
        for (NSString *key in [o.entity.propertiesByName.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            id value = [o valueForKey:key];
            NSRelationshipDescription *relationship = o.entity.relationshipsByName[key];
            if (!value || [key isEqual:@"label"]) continue;
            if (relationship.isToMany) {
                NSArray *labels = [relationship.isOrdered ? [value array] : [value allObjects] valueForKey:@"label"];
                if (!relationship.isOrdered) labels = [labels sortedArrayUsingSelector:@selector(compare:)];
                if (labels.count) printf("  %s = [%s]\n", key.UTF8String, [labels componentsJoinedByString:@", "].UTF8String);
            } else if (relationship) printf("  %s = %s\n", key.UTF8String, [[value valueForKey:@"label"] UTF8String]);
            else if ([value isKindOfClass:NSData.class]) printf("  %s = %lu bytes\n", key.UTF8String, [(NSData *)value length]);
            else printf("  %s = %s\n", key.UTF8String, [[value description] stringByReplacingOccurrencesOfString:@"\n" withString:@" "].UTF8String);
        }
    }
    NSPersistentHistoryChangeRequest *request = [NSPersistentHistoryChangeRequest fetchHistoryAfterToken:nil];
    request.resultType = NSPersistentHistoryResultTypeTransactionsAndChanges;
    NSPersistentHistoryResult *history = (id)[context executeRequest:request error:&error];
    for (NSPersistentHistoryTransaction *t in history.result) {
        printf("transaction %lld by %s in %s\n", t.transactionNumber, t.author.UTF8String, t.contextName.UTF8String);
        NSMutableArray *lines = [NSMutableArray array];
        for (NSPersistentHistoryChange *c in t.changes) {
            NSMutableSet *names = [NSMutableSet set];
            /* (Apple's places many-to-many relationships in a change's bits in the order of a hash table,
               and Finch's by its own: which one of them changed isn't the same when the other reads it) */
            for (NSPropertyDescription *p in c.updatedProperties) {
                NSRelationshipDescription *r = [p isKindOfClass:NSRelationshipDescription.class] ? (id)p : nil;
                [names addObject:r.isToMany && r.inverseRelationship.isToMany ? @"many-to-many" : p.name];
            }
            [lines addObject:[NSString stringWithFormat:@"  %ld %@ [%@] %@", (long)c.changeType, c.changedObjectID.URIRepresentation.path,
                              [[names.allObjects sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@","],
                              [c.tombstone.description stringByReplacingOccurrencesOfString:@"\n" withString:@""]]];
        }
        for (NSString *line in [lines sortedArrayUsingSelector:@selector(compare:)]) puts(line.UTF8String);
    }
    /* the tables, as SQL has them */
    sqlite3 *db = NULL;
    sqlite3_open(url.path.fileSystemRepresentation, &db);
    for (NSString *query in @[@"select type, name, replace(replace(replace(sql, ' ', ''), '\"', ''), char(10), '') from sqlite_master where sql not null and name not like 'Z__FRIENDS%'",
                              @"select Z_ENT, Z_NAME, Z_SUPER, Z_MAX from Z_PRIMARYKEY where Z_ENT != 16001", /* (the target of a to-one relationship without an inverse counts one more on macOS) */
                              @"select Z_ENT, Z_PK, case ZLABEL when 'two' then 0 else Z_OPT end, ZLABEL, typeof(ZDEC), typeof(ZUID), typeof(ZEXTRA1) from ZBASE",
                              @"select Z_PK, length(ZBLOB), hex(substr(ZBLOB, 1, 1)), ZDBL, ZFLT, ZYES, ZOWNER, Z_FOK_OWNER, ZO2 from ZZED"]) {
        NSMutableArray *lines = [NSMutableArray array];
        char *message = NULL;
        sqlite3_exec(db, query.UTF8String, count_row, (__bridge void *)lines, &message);
        printf("%s %s\n", [query componentsSeparatedByString:@" from "].lastObject.UTF8String, message ?: "");
        for (NSString *line in [lines sortedArrayUsingSelector:@selector(compare:)]) printf("  %s\n", line.UTF8String);
    }
    sqlite3_close(db);
}

int main(int argc, char **argv)
{
    @autoreleasepool {
        if (argc < 3) return 2;
        Dl_info info = {0};
        dladdr((__bridge const void *)NSManagedObjectContext.class, &info);
        printf("CoreData %s\n", info.dli_fname);
        NSURL *url = [NSURL fileURLWithPath:@(argv[2])];
        if (!strcmp(argv[1], "write")) @autoreleasepool { write_store(url); }
        read_store(url);
    }
    return 0;
}
