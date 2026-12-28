// SPDX-License-Identifier: MIT OR Apache-2.0
// Core Data's fetches by objects: predicates that name an object, its identifier, or the object as
// another context has it, on every kind of store; and deletes of everything that a request finds.
#import <CoreData/CoreData.h>
#import <dlfcn.h>

static NSString *kind(id value) { return [value isKindOfClass:[NSManagedObjectID class]] ? @"id" : @"object"; }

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
    }
}
