// SPDX-License-Identifier: MIT OR Apache-2.0
// Core Data's validation: what a save, or validating a value or an object, says is wrong with what
// is missing, of the wrong kind, too long, too large or too many, with deletes that a rule denies,
// and with several things at once.
#import <CoreData/CoreData.h>
#import <dlfcn.h>
#pragma clang diagnostic ignored "-Wunused-parameter"

static NSAttributeDescription *attribute(NSString *name, NSAttributeType type, NSArray *predicates, NSArray *warnings) {
    NSAttributeDescription *a = [NSAttributeDescription new];
    a.name = name; a.attributeType = type; a.optional = YES;
    if (predicates) {
        NSMutableArray *made = [NSMutableArray array];
        for (NSString *format in predicates) [made addObject:[NSPredicate predicateWithFormat:format]];
        [a setValidationPredicates:made withValidationWarnings:warnings];
    }
    return a;
}

static NSRelationshipDescription *relationship(NSString *name, NSEntityDescription *to, NSUInteger min, NSUInteger max, BOOL optional, NSDeleteRule rule) {
    NSRelationshipDescription *r = [NSRelationshipDescription new];
    r.name = name; r.destinationEntity = to; r.minCount = min; r.maxCount = max; r.optional = optional; r.deleteRule = rule;
    return r;
}

static void show(NSString *what, BOOL ok, NSError *error) {
    if (ok) { printf("%s: fine%s\n", what.UTF8String, error ? " (with an error)" : ""); return; }
    printf("%s: %s %ld \"%s\"\n", what.UTF8String, error.domain.UTF8String, (long)error.code, error.localizedDescription.UTF8String);
    NSArray *all = error.userInfo[NSDetailedErrorsKey] ?: @[ error ];
    all = [all sortedArrayUsingComparator:^(NSError *a, NSError *b) { return [[a.userInfo[NSValidationKeyErrorKey] description] ?: @"" compare:[b.userInfo[NSValidationKeyErrorKey] description] ?: @""]; }];
    for (NSError *each in all) {
        if (all.count > 1) printf("   %ld", (long)each.code); else printf("  ");
        NSMutableArray *keys = [NSMutableArray array];
        for (NSString *key in [each.userInfo.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            id value = each.userInfo[key];
            if ([value isKindOfClass:[NSManagedObject class]]) value = [[value entity] name];
            else if ([value isKindOfClass:[NSSet class]]) value = [NSString stringWithFormat:@"set of %lu", (unsigned long)[value count]];
            else if ([value isKindOfClass:[NSArray class]]) value = [NSString stringWithFormat:@"array of %lu", (unsigned long)[value count]];
            else if ([value isKindOfClass:[NSDate class]]) value = @([value timeIntervalSinceReferenceDate]);
            [keys addObject:[NSString stringWithFormat:@"%@=%@", key, value]];
        }
        printf(" %s\n", [keys componentsJoinedByString:@"; "].UTF8String);
    }
}

int main(void) {
    @autoreleasepool {
        Dl_info info;
        dladdr((__bridge void *)[NSManagedObject class], &info);
        printf("image: %s\n", info.dli_fname);
        NSEntityDescription *thing = [NSEntityDescription new], *part = [NSEntityDescription new];
        thing.name = @"Thing"; part.name = @"Part";
        NSAttributeDescription *required = attribute(@"required", NSStringAttributeType, nil, nil);
        required.optional = NO; required.defaultValue = @"r";
        NSRelationshipDescription *parts = relationship(@"parts", part, 2, 3, YES, NSDenyDeleteRule), *whole = relationship(@"whole", thing, 0, 1, YES, NSNullifyDeleteRule);
        NSRelationshipDescription *main = relationship(@"main", part, 0, 1, YES, NSNullifyDeleteRule), *of = relationship(@"mainOf", thing, 0, 1, YES, NSDenyDeleteRule);
        NSRelationshipDescription *any = relationship(@"any", part, 0, 0, NO, NSNullifyDeleteRule);
        parts.inverseRelationship = whole; whole.inverseRelationship = parts; main.inverseRelationship = of; of.inverseRelationship = main;
        thing.properties = @[ required, attribute(@"name", NSStringAttributeType, @[ @"length >= 2", @"length <= 4", @"SELF MATCHES '[a-z]*'" ], @[ @1670, @1660, @1680 ]),
                              attribute(@"number", NSInteger32AttributeType, @[ @"SELF >= 3", @"SELF <= 9" ], @[ @1620, @1610 ]), attribute(@"double", NSDoubleAttributeType, @[ @"SELF < 1" ], @[ @"too much" ]),
                              attribute(@"date", NSDateAttributeType, @[ @"timeIntervalSinceReferenceDate >= 100" ], @[ @1640 ]), attribute(@"data", NSBinaryDataAttributeType, nil, nil),
                              attribute(@"flag", NSBooleanAttributeType, nil, nil), attribute(@"decimal", NSDecimalAttributeType, nil, nil), attribute(@"uuid", NSUUIDAttributeType, nil, nil), attribute(@"url", NSURIAttributeType, nil, nil),
                              parts, main, any ];
        part.properties = @[ whole, of ];
        NSManagedObjectModel *model = [NSManagedObjectModel new];
        model.entities = @[ thing, part ];
        NSPersistentStoreCoordinator *coordinator = [[NSPersistentStoreCoordinator alloc] initWithManagedObjectModel:model];
        [coordinator addPersistentStoreWithType:NSInMemoryStoreType configuration:nil URL:nil options:nil error:NULL];
        NSManagedObject * (^make)(NSString *, NSManagedObjectContext *) = ^(NSString *name, NSManagedObjectContext *x) { return [NSEntityDescription insertNewObjectForEntityForName:name inManagedObjectContext:x]; };
        void (^with)(NSString *, void (^)(NSManagedObject *, NSManagedObjectContext *)) = ^(NSString *what, void (^change)(NSManagedObject *, NSManagedObjectContext *)) {
            NSManagedObjectContext *x = [[NSManagedObjectContext alloc] initWithConcurrencyType:NSMainQueueConcurrencyType];
            x.persistentStoreCoordinator = coordinator;
            NSManagedObject *object = make(@"Thing", x);
            NSError *error = nil;
            @try {
                change(object, x);
                BOOL ok = [x save:&error];
                show(what, ok, error);
            } @catch (NSException *e) { printf("%s: %s %s\n", what.UTF8String, e.name.UTF8String, e.reason.UTF8String); }
        };
        void (^set)(NSString *, NSString *, id) = ^(NSString *what, NSString *key, id value) { with(what, ^(NSManagedObject *o, NSManagedObjectContext *x) { [o setValue:value forKey:key]; }); };
        set(@"nothing required", @"required", nil);
        set(@"empty string", @"required", @"");
        set(@"short", @"name", @"a"); set(@"long", @"name", @"abcde"); set(@"pattern", @"name", @"AB"); set(@"short and pattern", @"name", @"A"); set(@"right", @"name", @"abc");
        set(@"small", @"number", @1); set(@"large", @"number", @10); set(@"in it", @"number", @5); set(@"a message", @"double", @2); set(@"early", @"date", [NSDate dateWithTimeIntervalSinceReferenceDate:5]);
        with(@"several", ^(NSManagedObject *o, NSManagedObjectContext *x) { [o setValue:nil forKey:@"required"]; [o setValue:@1 forKey:@"number"]; [o setValue:@2 forKey:@"double"]; });
        with(@"one part", ^(NSManagedObject *o, NSManagedObjectContext *x) { [o setValue:[NSSet setWithObject:make(@"Part", x)] forKey:@"parts"]; });
        with(@"two parts", ^(NSManagedObject *o, NSManagedObjectContext *x) { [o setValue:[NSSet setWithObjects:make(@"Part", x), make(@"Part", x), nil] forKey:@"parts"]; });
        with(@"four parts", ^(NSManagedObject *o, NSManagedObjectContext *x) { [o setValue:[NSSet setWithObjects:make(@"Part", x), make(@"Part", x), make(@"Part", x), make(@"Part", x), nil] forKey:@"parts"]; });
        with(@"denied delete", ^(NSManagedObject *o, NSManagedObjectContext *x) { [o setValue:[NSSet setWithObjects:make(@"Part", x), make(@"Part", x), nil] forKey:@"parts"]; [x save:NULL]; [x deleteObject:o]; });
        with(@"denied by one", ^(NSManagedObject *o, NSManagedObjectContext *x) { NSManagedObject *p = make(@"Part", x); [o setValue:p forKey:@"main"]; [x save:NULL]; [x deleteObject:p]; });
        with(@"both deleted", ^(NSManagedObject *o, NSManagedObjectContext *x) { NSManagedObject *p = make(@"Part", x); [o setValue:p forKey:@"main"]; [x save:NULL]; [x deleteObject:p]; [x deleteObject:o]; });
        with(@"validated alone", ^(NSManagedObject *o, NSManagedObjectContext *x) {
            for (NSArray *each in @[ @[ @"name", @"a" ], @[ @"number", @1 ], @[ @"required", NSNull.null ], @[ @"name", @"ABCDEF" ], @[ @"flag", @YES ], @[ @"parts", [NSSet setWithObject:make(@"Part", x)] ] ]) {
                id value = each[1] == NSNull.null ? nil : each[1];
                NSError *error = nil;
                BOOL ok = [o validateValue:&value forKey:each[0] error:&error];
                show([NSString stringWithFormat:@"  value of %@", each[0]], ok, error);
            }
            [o setValue:@20 forKey:@"number"];
            NSError *error = nil;
            BOOL ok = [o validateForInsert:&error]; show(@"  for insert", ok, error);
            error = nil; ok = [o validateForUpdate:&error]; show(@"  for update", ok, error);
            error = nil; ok = [o validateForDelete:&error]; show(@"  for delete", ok, error);
            [o setValue:nil forKey:@"number"];
        });
        for (NSString *key in @[ @"name", @"number", @"date", @"data", @"decimal", @"uuid", @"url", @"flag" ]) {
            for (id value in @[ @"text", @1.5, NSDate.date, [NSData data] ]) {
                with([NSString stringWithFormat:@"%@ in %@", [value isKindOfClass:[NSString class]] ? @"string" : [value isKindOfClass:[NSNumber class]] ? @"number" : [value isKindOfClass:[NSDate class]] ? @"date" : @"data", key], ^(NSManagedObject *o, NSManagedObjectContext *x) {
                    @try { [o setValue:value forKey:key]; } @catch (NSException *e) {
                        NSString *reason = [e.reason componentsSeparatedByString:@" = "].firstObject;
                        printf("  %s: %s\n", e.name.UTF8String, reason.UTF8String);
                    }
                    [o setPrimitiveValue:nil forKey:key];
                });
            }
        }
    }
}
