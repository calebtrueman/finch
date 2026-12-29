// SPDX-License-Identifier: MIT OR Apache-2.0
// Core Data's fetches by objects: predicates that name an object, its identifier, or the object as
// another context has it, on every kind of store; and deletes of everything that a request finds.
// Also models merged into one.
#import <CoreData/CoreData.h>
#import <dlfcn.h>

static NSString *kind(id value) { return [value isKindOfClass:[NSManagedObjectID class]] ? @"id" : @"object"; }

static NSEntityDescription *entity(NSString *name, NSArray *names, NSArray *subentities) {
    NSEntityDescription *entity = [NSEntityDescription new];
    NSMutableArray *properties = [NSMutableArray array];
    for (NSString *each in names) {
        NSAttributeDescription *attribute = [NSAttributeDescription new];
        attribute.name = each; attribute.attributeType = NSStringAttributeType;
        [properties addObject:attribute];
    }
    entity.name = name; entity.properties = properties; entity.subentities = subentities;
    return entity;
}

static NSManagedObjectModel *modelOf(NSArray *entities, NSString *version) {
    NSManagedObjectModel *model = [NSManagedObjectModel new];
    model.entities = entities; model.versionIdentifiers = [NSSet setWithObject:version];
    return model;
}

static NSString *names(NSArray *values) {
    return [[[values valueForKey:@"description"] sortedArrayUsingSelector:@selector(compare:)] componentsJoinedByString:@" "];
}

static void merge(const char *what, NSArray *models) {
    NSManagedObjectModel *merged = nil;
    @try { merged = [NSManagedObjectModel modelByMergingModels:models]; }
    @catch (NSException *exception) { printf("%s: %s, %s\n", what, exception.name.UTF8String, exception.reason.UTF8String); return; }
    printf("%s: versions %s, templates %s, words %s\n", what, names(merged.versionIdentifiers.allObjects).UTF8String,
           names(merged.fetchRequestTemplatesByName.allKeys).UTF8String, names(merged.localizationDictionary.allKeys).UTF8String);
    for (NSString *name in [merged.configurations sortedArrayUsingSelector:@selector(compare:)])
        printf("  configuration %s: %s\n", name.UTF8String, names([[merged entitiesForConfiguration:name] valueForKey:@"name"]).UTF8String);
    for (NSString *name in [merged.entitiesByName.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
        NSEntityDescription *each = merged.entitiesByName[name];
        BOOL isGiven = NO;
        for (NSManagedObjectModel *model in models) isGiven |= [model.entities indexOfObjectIdenticalTo:each] != NSNotFound;
        printf("  %s of %s with %s, own %d, given %d\n", name.UTF8String, (each.superentity.name ?: @"nothing").UTF8String,
               names(each.propertiesByName.allKeys).UTF8String, each.managedObjectModel == merged, isGiven);
    }
}

static NSFetchRequest *requestFor(NSEntityDescription *entity) {
    NSFetchRequest *request = [NSFetchRequest new];
    request.entity = entity;
    return request;
}

static void merges(void) {
    NSEntityDescription *leaf = entity(@"Leaf", @[ @"l" ], @[]), *root = entity(@"Root", @[ @"r" ], @[ leaf ]);
    NSManagedObjectModel *a = modelOf(@[ root, leaf ], @"a"), *b = modelOf(@[ entity(@"B", @[ @"b" ], @[]) ], @"b");
    [a setEntities:@[ leaf ] forConfiguration:@"C"];
    [a setFetchRequestTemplate:requestFor(leaf) forName:@"T"];
    a.localizationDictionary = @{ @"x" : @"y" };
    [b setEntities:b.entities forConfiguration:@"C"];
    [b setEntities:b.entities forConfiguration:@"D"];
    [b setFetchRequestTemplate:requestFor(b.entities[0]) forName:@"U"];
    b.localizationDictionary = @{ @"z" : @"w" };
    merge("two models", @[ a, b ]);
    printf("the first is as it was: %d\n", [a.entities containsObject:root] && root.managedObjectModel == a);
    merge("one", @[ a ]);
    merge("none", @[]);
    merge("twice the same", @[ a, a ]);
    merge("a copy", @[ a, [a copy], b ]);
    merge("another property", @[ b, modelOf(@[ entity(@"B", @[ @"b", @"c" ], @[]) ], @"c") ]);
    NSEntityDescription *each = entity(@"B", @[ @"b" ], @[]);
    each.attributesByName[@"b"].defaultValue = @"q";
    merge("another default", @[ b, modelOf(@[ each ], @"c") ]);
    (each = entity(@"B", @[ @"b" ], @[])).attributesByName[@"b"].optional = NO;
    merge("not optional", @[ b, modelOf(@[ each ], @"c") ]);
    (each = entity(@"B", @[ @"b" ], @[])).managedObjectClassName = @"Other";
    merge("another class", @[ b, modelOf(@[ each ], @"c") ]);
    (each = entity(@"B", @[ @"b" ], @[])).userInfo = @{ @"k" : @"v" };
    merge("other information", @[ b, modelOf(@[ each ], @"c") ]);
    (each = entity(@"B", @[ @"b" ], @[])).abstract = YES;
    merge("abstract", @[ b, modelOf(@[ each ], @"c") ]);
    NSManagedObjectModel *other = modelOf(@[ entity(@"D", @[], @[]) ], @"d");
    [other setFetchRequestTemplate:requestFor(other.entities[0]) forName:@"U"];
    merge("another template", @[ b, other ]);
}

int main(void) {
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge void *)[NSManagedObject class], &info);
        printf("image: %s\n", info.dli_fname);
        NSEntityDescription *a = [NSEntityDescription new], *b = [NSEntityDescription new];
        a.name = @"A"; b.name = @"B";
        NSRelationshipDescription *bs = [NSRelationshipDescription new], *of = [NSRelationshipDescription new];
        bs.name = @"bs"; bs.destinationEntity = b; bs.maxCount = 0; bs.optional = of.optional = YES;
        of.name = @"a"; of.destinationEntity = a; of.maxCount = 1;
        bs.inverseRelationship = of; of.inverseRelationship = bs;
        NSAttributeDescription *number = [NSAttributeDescription new];
        number.name = @"number"; number.attributeType = NSInteger64AttributeType; number.optional = YES;
        a.properties = @[ bs ]; b.properties = @[ of, number ];
        NSManagedObjectModel *model = [NSManagedObjectModel new];
        model.entities = @[ a, b ];
        NSURL *folder = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:NSUUID.UUID.UUIDString]];
        [NSFileManager.defaultManager createDirectoryAtURL:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        for (NSString *type in @[ NSInMemoryStoreType, NSBinaryStoreType, NSSQLiteStoreType ]) {
            NSPersistentStoreCoordinator *coordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:model];
            NSURL *url = type == NSInMemoryStoreType ? nil : [folder URLByAppendingPathComponent:type];
            if (![coordinator addPersistentStoreWithType:type configuration:nil URL:url options:nil error:NULL]) printf("%s: no store\n", type.UTF8String);
            NSManagedObjectContext *x = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSMainQueueConcurrencyType], *y = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSMainQueueConcurrencyType];
            x.persistentStoreCoordinator = y.persistentStoreCoordinator = coordinator;
            NSManagedObject *A = [NSEntityDescription insertNewObjectForEntityForName:@"A" inManagedObjectContext:x];
            NSMutableArray *all = [NSMutableArray array];
            for (int i = 0; i < 4; i++) {
                NSManagedObject *B = [NSEntityDescription insertNewObjectForEntityForName:@"B" inManagedObjectContext:x];
                [B setValue:@(i) forKey:@"number"];
                if (i < 2) [B setValue:A forKey:@"a"];
                [all addObject:B];
            }
            [x save:NULL];
            NSManagedObject *B = all[0];
            id again = [coordinator managedObjectIDForURIRepresentation:A.objectID.URIRepresentation];
            for (NSManagedObjectContext *context in @[ x, y ]) {
                for (NSArray *each in @[ @[ @"B", @"a == %@", A ], @[ @"B", @"a == %@", A.objectID ], @[ @"B", @"a == %@", again ], @[ @"B", @"a IN %@", @[ A ] ], @[ @"B", @"a IN %@", [NSSet setWithObject:A.objectID] ],
                                         @[ @"B", @"SELF == %@", B ], @[ @"B", @"SELF == %@", B.objectID ], @[ @"B", @"SELF IN %@", @[ B, all[3] ] ], @[ @"B", @"SELF IN %@", @[ B.objectID, [all[3] objectID] ] ], @[ @"B", @"NOT (SELF IN %@)", @[ B.objectID ] ],
                                         @[ @"B", @"number > 0 AND a == %@", A.objectID ], @[ @"B", @"number == 3 OR a == %@", A.objectID ], @[ @"B", @"SELF != %@", B.objectID ],
                                         @[ @"A", @"ANY bs == %@", B ], @[ @"A", @"ANY bs == %@", B.objectID ], @[ @"A", @"SUBQUERY(bs, $b, $b == %@).@count > 0", B.objectID ], @[ @"A", @"SUBQUERY(bs, $b, $b == %@).@count > 0", [all[3] objectID] ] ]) {
                    NSFetchRequest *request = [NSFetchRequest fetchRequestWithEntityName:each[0]];
                    request.predicate = [NSPredicate predicateWithFormat:each[1], each[2]];
                    NSArray *found = [context executeFetchRequest:request error:NULL];
                    NSMutableArray *numbers = [NSMutableArray array];
                    if ([each[0] isEqual:@"B"]) for (NSManagedObject *one in found) [numbers addObject:[one valueForKey:@"number"]];
                    [numbers sortUsingSelector:@selector(compare:)];
                    id value = [each[2] respondsToSelector:@selector(anyObject)] ? [each[2] anyObject] : [each[2] isKindOfClass:[NSArray class]] ? [each[2] firstObject] : each[2];
                    printf("%s %s %s (%s): %ld %s\n", type.UTF8String, context == x ? "own" : "other", [each[1] UTF8String], kind(value).UTF8String, (long)found.count, [numbers componentsJoinedByString:@" "].UTF8String);
                }
            }
            if (type != NSSQLiteStoreType) continue;
            // (what the contexts have isn't told)
            [B setValue:@9 forKey:@"number"];
            NSFetchRequest *which = [NSFetchRequest fetchRequestWithEntityName:@"B"];
            which.predicate = [NSPredicate predicateWithFormat:@"number >= 2"];
            NSBatchDeleteRequest *delete = [[NSBatchDeleteRequest alloc] initWithFetchRequest:which];
            for (int result = 0; result < 3; result++) {
                delete.resultType = (NSBatchDeleteRequestResultType)result;
                NSError *error = nil;
                NSBatchDeleteResult *done = [x executeRequest:delete error:&error];
                NSFetchRequest *left = [NSFetchRequest fetchRequestWithEntityName:@"B"];
                left.includesPendingChanges = NO;
                printf("deleted: %s; %d changed, %d deleted, %ld left\n", result == 1 ? [NSString stringWithFormat:@"%ld ids", (long)[done.result count]].UTF8String : [done.result description].UTF8String,
                       (int)x.updatedObjects.count, (int)x.deletedObjects.count, (long)[y countForFetchRequest:left error:NULL]);
                if (result == 0) { [NSEntityDescription insertNewObjectForEntityForName:@"B" inManagedObjectContext:y]; [[y.insertedObjects anyObject] setValue:@5 forKey:@"number"]; [y save:NULL]; }
            }
        }
        [NSFileManager.defaultManager removeItemAtURL:folder error:NULL];
        merges();
    }
}
