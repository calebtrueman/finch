// SPDX-License-Identifier: MIT OR Apache-2.0
#import "CDSQLiteStore.h"

static NSString *CDObjectKey(NSManagedObjectID *objectID) {
    return [[objectID URIRepresentation] absoluteString];
}

static NSString *CDKeyForSetter(SEL selector) {
    NSString *name = NSStringFromSelector(selector);
    if (![name hasPrefix:@"set"] || ![name hasSuffix:@":"] || name.length < 5) return name;
    NSString *part = [name substringWithRange:NSMakeRange(3, name.length - 4)];
    return [part stringByReplacingCharactersInRange:NSMakeRange(0, 1)
                                          withString:[[part substringToIndex:1] lowercaseString]];
}

// What changed since processPendingChanges last told: an object is in one of the sets.
// Changes made on the main thread are told at the end of the run loop's turn, unless
// they're processed before; the contexts waiting for that aren't retained.
static CFMutableSetRef CDWaitingContexts;
static NSLock *CDWaitingLock(void) {
    static NSLock *lock;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ lock = [[NSLock alloc] init]; CDWaitingContexts = CFSetCreateMutable(NULL, 0, NULL); });
    return lock;
}

static void CDProcessWaitingContexts(void) {
    [CDWaitingLock() lock];
    NSMutableArray *contexts = [NSMutableArray array];
    for (id context in (NSSet *)CDWaitingContexts) [contexts addObject:context];
    CFSetRemoveAllValues(CDWaitingContexts);
    [CDWaitingLock() unlock];
    for (NSManagedObjectContext *context in contexts) [context processPendingChanges];
}

static void CDForgetWaitingContext(NSManagedObjectContext *context) {
    [CDWaitingLock() lock];
    CFSetRemoveValue(CDWaitingContexts, context);
    [CDWaitingLock() unlock];
}

static NSMutableSet *CDPendingSet(NSManagedObjectContext *context, NSString *key) {
    NSMutableDictionary *pending = CDGet(context, @"pending");
    if (!pending) { pending = [NSMutableDictionary dictionary]; CDSet(context, @"pending", pending); }
    NSMutableSet *set = [pending objectForKey:key];
    if (!set) { set = [NSMutableSet set]; [pending setObject:set forKey:key]; }
    return set;
}

void CDNoteChange(NSManagedObjectContext *context, NSString *key, NSManagedObject *object) {
    if (!context || !object) return;
    NSMutableSet *inserted = CDPendingSet(context, NSInsertedObjectsKey), *updated = CDPendingSet(context, NSUpdatedObjectsKey);
    if ([key isEqualToString:NSUpdatedObjectsKey] && [inserted containsObject:object]) return;
    if ([key isEqualToString:NSDeletedObjectsKey]) { [inserted removeObject:object]; [updated removeObject:object]; }
    [CDPendingSet(context, key) addObject:object];
    if (![NSThread isMainThread] || context.concurrencyType == NSPrivateQueueConcurrencyType) return;
    [CDWaitingLock() lock];
    BOOL first = CFSetGetCount(CDWaitingContexts) == 0;
    CFSetAddValue(CDWaitingContexts, context);
    [CDWaitingLock() unlock];
    if (first) {
        CFRunLoopPerformBlock(CFRunLoopGetMain(), kCFRunLoopCommonModes, ^{ CDProcessWaitingContexts(); });
        CFRunLoopWakeUp(CFRunLoopGetMain());
    }
}

void CDObjectSetValue(NSManagedObject *object, id value, NSString *key, BOOL markChanged) {
    if (markChanged && object.isFault) CDFireFault(object, NULL); // (or its row's values would replace this one)
    NSMutableDictionary *values = CDGet(object, @"values");
    if (!values) { values = [NSMutableDictionary dictionary]; CDSet(object, @"values", values); }
    if (markChanged) CDUndoNoteObject(object.managedObjectContext, object, YES);
    else CDUndoNoteLoaded(object, key, value);
    if (value) [values setObject:value forKey:key]; else [values removeObjectForKey:key];
    if (!markChanged) return;
    NSMutableDictionary *changed = CDGet(object, @"changedValues");
    if (!changed) { changed = [NSMutableDictionary dictionary]; CDSet(object, @"changedValues", changed); }
    [changed setObject:value ?: [NSNull null] forKey:key];
    NSManagedObjectContext *context = object.managedObjectContext;
    if (context && !object.isInserted && !object.isDeleted) [CDGet(context, @"updatedObjects") addObject:object];
    if (context && !object.isDeleted) CDNoteChange(context, NSUpdatedObjectsKey, object);
}

void CDRekeyRegisteredObjects(NSManagedObjectContext *context) {
    NSMutableDictionary *registered = CDGet(context, @"registeredObjects");
    NSDictionary *objects = [[registered copy] autorelease];
    [registered removeAllObjects];
    for (NSManagedObject *object in [objects allValues]) [registered setObject:object forKey:CDObjectKey(object.objectID)];
}

BOOL CDFireFault(NSManagedObject *object, NSError **error) {
    if (!object.isFault) return YES;
    if (CDIsCustomStore(object.objectID.persistentStore)) return CDFireCustomFault(object, error);
    return CDFireSQLiteFault(object, error);
}

id CDObjectValue(NSManagedObject *object, NSString *key) {
    if (object.isFault) CDFireFault(object, NULL);
    id value = [CDGet(object, @"values") objectForKey:key];
    if (!value) {
        NSRelationshipDescription *relationship = [object.entity.relationshipsByName objectForKey:key];
        if (relationship.isToMany) {
            value = CDLoadSQLiteToMany(object, relationship) ?:
                (relationship.isOrdered ? (id)[NSMutableOrderedSet orderedSet] : (id)[NSMutableSet set]);
            CDObjectSetValue(object, value, key, NO);
            NSMutableDictionary *committed = [[CDGet(object, @"committedValues") mutableCopy] autorelease];
            if (committed) { [committed setObject:value forKey:key]; CDSet(object, @"committedValues", committed); }
        }
    }
    if ([value isKindOfClass:[NSManagedObjectID class]]) {
        NSManagedObjectContext *context = object.managedObjectContext;
        if (context) return [context objectWithID:value];
    }
    return value;
}

static id CDObjectGetter(NSManagedObject *object, SEL selector) {
    return CDObjectValue(object, NSStringFromSelector(selector));
}

static void CDSetWithNotice(NSManagedObject *object, id value, NSString *key) {
    [object willChangeValueForKey:key];
    CDObjectSetValue(object, value, key, YES);
    [object didChangeValueForKey:key];
}

static id CDMutableToMany(NSManagedObject *object, NSRelationshipDescription *relationship) {
    id current = CDObjectValue(object, relationship.name);
    if (relationship.isOrdered) {
        NSMutableOrderedSet *copy = [NSMutableOrderedSet orderedSet];
        for (id item in current) [copy addObject:item];
        return copy;
    }
    NSMutableSet *copy = [NSMutableSet set];
    for (id item in current) [copy addObject:item];
    return copy;
}

// Keeps the other side of a relationship in step when one side changes.
static void CDInverseRemove(NSManagedObject *other, NSRelationshipDescription *inverse, NSManagedObject *object) {
    if (inverse.isToMany) {
        id set = CDMutableToMany(other, inverse);
        if (![set containsObject:object]) return;
        [set removeObject:object];
        CDSetWithNotice(other, set, inverse.name);
    } else if (CDObjectValue(other, inverse.name) == object) {
        CDSetWithNotice(other, nil, inverse.name);
    }
}

static void CDInverseAdd(NSManagedObject *other, NSRelationshipDescription *inverse, NSManagedObject *object) {
    if (inverse.isToMany) {
        id set = CDMutableToMany(other, inverse);
        if ([set containsObject:object]) return;
        [set addObject:object];
        CDSetWithNotice(other, set, inverse.name);
        return;
    }
    NSManagedObject *previous = CDObjectValue(other, inverse.name);
    if (previous == object) return;
    if ([previous isKindOfClass:[NSManagedObject class]] && inverse.inverseRelationship)
        CDInverseRemove(previous, inverse.inverseRelationship, other);
    CDSetWithNotice(other, object, inverse.name);
}

static void CDObjectSetter(NSManagedObject *object, SEL selector, id value) {
    NSString *key = CDKeyForSetter(selector);
    NSRelationshipDescription *relationship = [object.entity.relationshipsByName objectForKey:key];
    NSRelationshipDescription *inverse = relationship.inverseRelationship;
    if (!inverse || !object.managedObjectContext) { CDSetWithNotice(object, value, key); return; }
    id old = CDObjectValue(object, key);
    if (!relationship.isToMany) {
        if (old == value) { CDSetWithNotice(object, value, key); return; }
        if ([old isKindOfClass:[NSManagedObject class]]) CDInverseRemove(old, inverse, object);
        CDSetWithNotice(object, value, key);
        if ([value isKindOfClass:[NSManagedObject class]]) CDInverseAdd(value, inverse, object);
        return;
    }
    NSMutableArray *removed = [NSMutableArray array], *added = [NSMutableArray array];
    for (id item in old) if (![value containsObject:item]) [removed addObject:item];
    for (id item in value) if (![old containsObject:item]) [added addObject:item];
    for (NSManagedObject *item in removed) CDInverseRemove(item, inverse, object);
    CDSetWithNotice(object, value, key);
    for (NSManagedObject *item in added) CDInverseAdd(item, inverse, object);
}

/* The type a subclass declares an attribute's property with ('@' for objects), or, undeclared,
 * the attribute's own. */
static char CDAccessorType(Class cls, NSString *key, NSAttributeDescription *attribute) {
    objc_property_t property = class_getProperty(cls, key.UTF8String);
    const char *declared = property ? property_getAttributes(property) : NULL;
    if (declared && declared[0] == 'T') return declared[1];
    switch (attribute.attributeType) {
        case NSBooleanAttributeType: return 'B';
        case NSInteger16AttributeType:
        case NSInteger32AttributeType:
        case NSInteger64AttributeType: return 'q';
        case NSFloatAttributeType:
        case NSDoubleAttributeType: return 'd';
        default: return '@';
    }
}

#define CDNumberAccessors(type, get, box) \
    getter = ^type(NSManagedObject *object) { return (type)[CDObjectValue(object, key) get]; }; \
    setter = ^(NSManagedObject *object, type value) { CDSetWithNotice(object, [NSNumber box:value], key); }

static BOOL CDAddModeledAccessor(Class cls, SEL selector, NSString *key, BOOL sets, NSAttributeDescription *attribute) {
    char type = CDAccessorType(cls, key, attribute);
    id getter = nil, setter = nil;
    key = [[key copy] autorelease];
    switch (type) {
        case 'B': CDNumberAccessors(bool, boolValue, numberWithBool); break;
        case 'c': CDNumberAccessors(signed char, charValue, numberWithChar); break;
        case 's': CDNumberAccessors(short, shortValue, numberWithShort); break;
        case 'S': CDNumberAccessors(unsigned short, unsignedShortValue, numberWithUnsignedShort); break;
        case 'i': CDNumberAccessors(int, intValue, numberWithInt); break;
        case 'I': CDNumberAccessors(unsigned, unsignedIntValue, numberWithUnsignedInt); break;
        case 'q': CDNumberAccessors(long long, longLongValue, numberWithLongLong); break;
        case 'Q': CDNumberAccessors(unsigned long long, unsignedLongLongValue, numberWithUnsignedLongLong); break;
        case 'f': CDNumberAccessors(float, floatValue, numberWithFloat); break;
        case 'd':
            if (attribute.attributeType == NSDateAttributeType) {
                getter = ^double(NSManagedObject *object) { return [CDObjectValue(object, key) timeIntervalSinceReferenceDate]; };
                setter = ^(NSManagedObject *object, double value) {
                    CDSetWithNotice(object, [NSDate dateWithTimeIntervalSinceReferenceDate:value], key);
                };
            } else {
                CDNumberAccessors(double, doubleValue, numberWithDouble);
            }
            break;
        default:
            return class_addMethod(cls, selector, sets ? (IMP)CDObjectSetter : (IMP)CDObjectGetter, sets ? "v@:@" : "@@:");
    }
    char types[] = {sets ? 'v' : type, '@', ':', sets ? type : 0, 0};
    return class_addMethod(cls, selector, imp_implementationWithBlock(sets ? setter : getter), types);
}

/* add<Key>Object:, remove<Key>Object:, add<Key>: and remove<Key>: of a to-many relationship. */
static BOOL CDAddCollectionAccessor(Class cls, SEL selector, NSEntityDescription *entity) {
    NSString *name = NSStringFromSelector(selector);
    BOOL adds = [name hasPrefix:@"add"];
    NSUInteger prefix = adds ? 3 : [name hasPrefix:@"remove"] ? 6 : 0;
    if (!prefix || ![name hasSuffix:@":"] || name.length < prefix + 2) return NO;
    name = [name substringWithRange:NSMakeRange(prefix, name.length - prefix - 1)];
    for (NSNumber *one in @[@YES, @NO]) {
        BOOL single = one.boolValue;
        NSString *key = name;
        if (single && ![name hasSuffix:@"Object"]) continue;
        if (single) key = [name substringToIndex:name.length - 6];
        if (!key.length) continue;
        SEL set = NSSelectorFromString([NSString stringWithFormat:@"set%@:", key]);
        key = [[[key substringToIndex:1] lowercaseString] stringByAppendingString:[key substringFromIndex:1]];
        NSRelationshipDescription *relationship = [entity.relationshipsByName objectForKey:key];
        if (!relationship.isToMany) continue;
        BOOL ordered = relationship.isOrdered;
        id block = ^(NSManagedObject *object, id value) {
            if (!value) return;
            id old = CDObjectValue(object, key);
            id members = [[(old ?: ordered ? [NSOrderedSet orderedSet] : [NSSet set]) mutableCopy] autorelease];
            for (id member in single ? [NSArray arrayWithObject:value] : value) {
                if (adds) [members addObject:member];
                else [members removeObject:member];
            }
            CDObjectSetter(object, set, members);
        };
        return class_addMethod(cls, selector, imp_implementationWithBlock(block), "v@:@");
    }
    return NO;
}

/* The entities that name each class, of the models coordinators use. */
static NSMutableDictionary *CDClassEntities(void) {
    static NSMutableDictionary *entities;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ entities = [[NSMutableDictionary alloc] init]; });
    return entities;
}

void CDRegisterModelClasses(NSManagedObjectModel *model) {
    NSMutableDictionary *classes = CDClassEntities();
    @synchronized (classes) {
        for (NSEntityDescription *entity in model.entities) {
            NSString *name = entity.managedObjectClassName;
            if (!name.length || [name isEqualToString:@"NSManagedObject"]) continue;
            NSHashTable *table = [classes objectForKey:name];
            if (!table) {
                table = [NSHashTable hashTableWithOptions:NSPointerFunctionsWeakMemory | NSPointerFunctionsObjectPointerPersonality];
                [classes setObject:table forKey:name];
            }
            [table addObject:entity];
        }
    }
}

static NSArray *CDEntitiesOfClass(Class cls) {
    NSMutableDictionary *classes = CDClassEntities();
    @synchronized (classes) {
        return [[classes objectForKey:NSStringFromClass(cls)] allObjects] ?: [NSArray array];
    }
}

/* The entity whose properties a class's accessors are for: its own, or its superclass's. */
static NSEntityDescription *CDAccessorEntity(Class cls) {
    for (; cls && cls != [NSManagedObject class]; cls = class_getSuperclass(cls)) {
        NSEntityDescription *entity = [CDEntitiesOfClass(cls) firstObject];
        if (entity) return entity;
    }
    return nil;
}

@implementation NSManagedObject
+ (BOOL)contextShouldIgnoreUnmodeledPropertyChanges { return NO; }
+ (NSEntityDescription *)entity {
    if (self == [NSManagedObject class]) return nil;
    NSArray *entities = CDEntitiesOfClass(self);
    if (entities.count == 1) return [entities firstObject];
    if (entities.count) {
        NSLog(@"CoreData: warning: Multiple NSEntityDescriptions claim the NSManagedObject subclass '%@' so +entity is unable to disambiguate.", self);
        for (NSEntityDescription *entity in entities)
            NSLog(@"CoreData: warning:  \t '%@' (%p) from NSManagedObjectModel (%p) claims '%@'.", entity.name, entity, entity.managedObjectModel, self);
    } else {
        NSLog(@"CoreData: error: No NSEntityDescriptions in any model claim the NSManagedObject subclass '%@' so +entity is confused.  Have you loaded your NSManagedObjectModel yet ?", self);
    }
    NSLog(@"CoreData: error: +[%@ entity] Failed to find a unique match for an NSEntityDescription to a managed object subclass", self);
    return nil;
}
+ (NSFetchRequest *)fetchRequest {
    return [NSFetchRequest fetchRequestWithEntityName:[[CDEntitiesOfClass(self) firstObject] name] ?: NSStringFromClass(self)];
}
+ (BOOL)resolveInstanceMethod:(SEL)selector {
    NSEntityDescription *entity = CDAccessorEntity(self);
    if (!entity) return [super resolveInstanceMethod:selector];
    NSString *name = NSStringFromSelector(selector);
    BOOL sets = [name hasPrefix:@"set"] && [name hasSuffix:@":"];
    NSString *key = sets ? CDKeyForSetter(selector) : name;
    NSAttributeDescription *attribute = [entity.attributesByName objectForKey:key];
    if (attribute) return CDAddModeledAccessor(self, selector, key, sets, attribute);
    if ([entity.relationshipsByName objectForKey:key])
        return class_addMethod(self, selector, sets ? (IMP)CDObjectSetter : (IMP)CDObjectGetter, sets ? "v@:@" : "@@:");
    if (CDAddCollectionAccessor(self, selector, entity)) return YES;
    return [super resolveInstanceMethod:selector];
}
- (instancetype)initWithEntity:(NSEntityDescription *)entity insertIntoManagedObjectContext:(NSManagedObjectContext *)context {
    self = [super init];
    if (self) {
        CDSet(self, @"entity", entity);
        CDSet(self, @"context", context ? [NSValue valueWithNonretainedObject:context] : nil);
        CDSet(self, @"values", [NSMutableDictionary dictionary]);
        CDSet(self, @"changedValues", [NSMutableDictionary dictionary]);
        NSManagedObjectID *objectID = CDMakeObjectID(entity, nil, 0, YES);
        CDSet(self, @"objectID", objectID);
        for (NSAttributeDescription *attribute in [entity.attributesByName allValues])
            if (attribute.defaultValue) CDObjectSetValue(self, attribute.defaultValue, attribute.name, NO);
        if (context) {
            [context insertObject:self];
            [self awakeFromInsert];
        }
    }
    return self;
}
- (instancetype)init {
    NSEntityDescription *entity = [[self class] entity];
    if (!entity) entity = [[[NSEntityDescription alloc] init] autorelease];
    return [self initWithEntity:entity insertIntoManagedObjectContext:nil];
}
- (instancetype)initWithContext:(NSManagedObjectContext *)context {
    // (the context's model's, when several name the class)
    NSEntityDescription *entity = nil;
    NSManagedObjectContext *root = context;
    while (root.parentContext) root = root.parentContext;
    for (NSEntityDescription *candidate in root.persistentStoreCoordinator.managedObjectModel.entities)
        if ([candidate.managedObjectClassName isEqualToString:NSStringFromClass([self class])]) entity = candidate;
    return [self initWithEntity:entity ?: [[self class] entity] insertIntoManagedObjectContext:context];
}
- (NSManagedObjectContext *)managedObjectContext { return [[[CDGet(self, @"context") nonretainedObjectValue] retain] autorelease]; }
- (NSEntityDescription *)entity { return CDGet(self, @"entity"); }
- (NSManagedObjectID *)objectID { return CDGet(self, @"objectID"); }
- (BOOL)isInserted { return [CDGet(self, @"inserted") boolValue]; }
- (BOOL)isUpdated { return [CDGet(self, @"updated") boolValue] || [CDGet(self.managedObjectContext, @"updatedObjects") containsObject:self]; }
- (BOOL)isDeleted { return [CDGet(self, @"deleted") boolValue]; }
- (BOOL)hasChanges { return self.isInserted || self.isUpdated || self.isDeleted; }
- (BOOL)hasPersistentChangedValues { return self.isInserted || self.isDeleted || self.isUpdated; }
- (BOOL)isFault { return [CDGet(self, @"fault") boolValue]; }
- (NSUInteger)faultingState { return self.isFault ? 1 : 0; }
- (BOOL)hasFaultForRelationshipNamed:(NSString *)key { return [CDGet(self, @"faultRelationships") containsObject:key]; }
- (NSArray *)objectIDsForRelationshipNamed:(NSString *)key {
    id value = CDObjectValue(self, key);
    if ([value isKindOfClass:[NSManagedObject class]]) return [NSArray arrayWithObject:[value objectID]];
    if ([value isKindOfClass:[NSSet class]]) {
        NSMutableArray *ids = [NSMutableArray array];
        for (NSManagedObject *object in value) [ids addObject:object.objectID];
        return ids;
    }
    return [NSArray array];
}
- (id)valueForKey:(NSString *)key {
    if ([self.entity.propertiesByName objectForKey:key]) return CDObjectValue(self, key);
    return [super valueForKey:key];
}
- (void)setValue:(id)value forKey:(NSString *)key {
    if ([self.entity.propertiesByName objectForKey:key]) { CDObjectSetter(self, NSSelectorFromString([NSString stringWithFormat:@"set%@%@:", [[key substringToIndex:1] uppercaseString], [key substringFromIndex:1]]), value); return; }
    [super setValue:value forKey:key];
}
- (id)primitiveValueForKey:(NSString *)key {
    if (self.isFault) CDFireFault(self, NULL);
    return [CDGet(self, @"values") objectForKey:key];
}
- (void)setPrimitiveValue:(id)value forKey:(NSString *)key { CDObjectSetValue(self, value, key, NO); }
- (NSDictionary *)committedValuesForKeys:(NSArray *)keys {
    NSDictionary *values = CDGet(self, @"committedValues") ?: CDGet(self, @"values") ?: [NSDictionary dictionary];
    if (!keys) return values;
    NSMutableDictionary *result = [NSMutableDictionary dictionary];
    for (NSString *key in keys) { id value = [values objectForKey:key]; if (value) result[key] = value; }
    return result;
}
- (NSDictionary *)changedValues { return CDGet(self, @"changedValues") ?: [NSDictionary dictionary]; }
- (NSDictionary *)changedValuesForCurrentEvent { return self.changedValues; }
- (BOOL)validateValue:(id *)value forKey:(NSString *)key error:(NSError **)error {
    NSPropertyDescription *property = [self.entity.propertiesByName objectForKey:key];
    if (!property) return [super validateValue:value forKey:key error:error];
    if (*value == [NSNull null]) *value = nil;
    if (!*value && !property.optional && !property.isTransient) {
        if (error) *error = CDError(1570, [NSString stringWithFormat:@"%@ is required on %@", key, self.entity.name]);
        return NO;
    }
    if (*value && [property isKindOfClass:[NSAttributeDescription class]]) {
        NSAttributeType type = [(NSAttributeDescription *)property attributeType];
        if (type == NSStringAttributeType && ![*value isKindOfClass:[NSString class]]) {
            if (error) *error = CDError(1600, [NSString stringWithFormat:@"%@ must be a string", key]);
            return NO;
        }
        if ((type == NSBinaryDataAttributeType) && ![*value isKindOfClass:[NSData class]]) {
            if (error) *error = CDError(1600, [NSString stringWithFormat:@"%@ must be data", key]);
            return NO;
        }
        if (type == NSDateAttributeType && ![*value isKindOfClass:[NSDate class]]) {
            if (error) *error = CDError(1600, [NSString stringWithFormat:@"%@ must be a date", key]);
            return NO;
        }
    }
    return YES;
}
- (BOOL)validateForInsert:(NSError **)error {
    for (NSString *key in self.entity.propertiesByName) {
        id value = [self primitiveValueForKey:key];
        if (![self validateValue:&value forKey:key error:error]) return NO;
    }
    return YES;
}
- (BOOL)validateForUpdate:(NSError **)error { return [self validateForInsert:error]; }
- (BOOL)validateForDelete:(NSError **)error { (void)error; return YES; }
- (void)willAccessValueForKey:(NSString *)key { (void)key; }
- (void)didAccessValueForKey:(NSString *)key { (void)key; }
- (void)willChangeValueForKey:(NSString *)key {
    SEL selector = NSSelectorFromString(@"_finchNotifyObjectWillChange");
    if ([self respondsToSelector:selector]) {
        void (*notify)(id, SEL) = (void (*)(id, SEL))[self methodForSelector:selector];
        notify(self, selector);
    }
    NSManagedObjectContext *context = self.managedObjectContext;
    if (context && !self.isDeleted && [self.entity.propertiesByName objectForKey:key]) CDUndoNoteObject(context, self, YES);
    [super willChangeValueForKey:key];
}
// (an accessor that sets the primitive value itself changes the object by saying so here)
- (void)didChangeValueForKey:(NSString *)key {
    NSManagedObjectContext *context = self.managedObjectContext;
    if (context && !self.isDeleted && !CDGet(context, @"restoring") && [self.entity.propertiesByName objectForKey:key]) {
        id value = [CDGet(self, @"values") objectForKey:key], changed = [CDGet(self, @"changedValues") objectForKey:key];
        if (changed != (value ?: [NSNull null])) CDObjectSetValue(self, value, key, YES);
    }
    [super didChangeValueForKey:key];
}
- (void)willChangeValueForKey:(NSString *)key withSetMutation:(NSKeyValueSetMutationKind)kind usingObjects:(NSSet *)objects {
    [super willChangeValueForKey:key withSetMutation:kind usingObjects:objects];
}
- (void)didChangeValueForKey:(NSString *)key withSetMutation:(NSKeyValueSetMutationKind)kind usingObjects:(NSSet *)objects {
    [super didChangeValueForKey:key withSetMutation:kind usingObjects:objects];
}
- (void)awakeFromFetch {}
- (void)awakeFromInsert {}
- (void)awakeFromSnapshotEvents:(NSSnapshotEventType)flags { (void)flags; }
- (void)prepareForDeletion {}
- (void)willSave {}
- (void)didSave {}
- (void)willTurnIntoFault {}
- (void)didTurnIntoFault {}
- (void)setObservationInfo:(void *)info { CDSet(self, @"observationInfo", info ? [NSValue valueWithPointer:info] : nil); }
- (void *)observationInfo { return [CDGet(self, @"observationInfo") pointerValue]; }
@end

NSManagedObjectID *CDMakeObjectID(NSEntityDescription *entity, NSPersistentStore *store, NSInteger primaryKey, BOOL temporary) {
    NSManagedObjectID *objectID = [[[NSManagedObjectID alloc] cd_init] autorelease];
    CDSet(objectID, @"entity", entity);
    CDSet(objectID, @"persistentStore", store);
    CDSet(objectID, @"primaryKey", [NSNumber numberWithInteger:primaryKey]);
    CDSet(objectID, @"temporary", [NSNumber numberWithBool:temporary]);
    static NSString *session;
    static long counter;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ session = [[[NSUUID UUID] UUIDString] retain]; });
    long serial = __atomic_add_fetch(&counter, 1, __ATOMIC_RELAXED);
    CDSet(objectID, @"temporaryToken", [NSString stringWithFormat:@"%@%ld", session, serial]);
    return objectID;
}

NSManagedObject *CDNewObject(NSEntityDescription *entity, NSManagedObjectContext *context) {
    if (!entity || entity.isAbstract) return nil;
    Class cls = NSClassFromString(entity.managedObjectClassName);
    if (!cls || ![cls isSubclassOfClass:[NSManagedObject class]]) cls = [NSManagedObject class];
    return [[[cls alloc] initWithEntity:entity insertIntoManagedObjectContext:context] autorelease];
}

NSManagedObject *CDRegisterFetchedObject(NSManagedObjectContext *context, NSEntityDescription *entity, NSPersistentStore *store, NSInteger primaryKey) {
    NSManagedObjectID *objectID = CDMakeObjectID(entity, store, primaryKey, NO);
    NSManagedObject *existing = [context objectRegisteredForID:objectID];
    if (existing) return existing;
    Class cls = NSClassFromString(entity.managedObjectClassName);
    if (!cls || ![cls isSubclassOfClass:[NSManagedObject class]]) cls = [NSManagedObject class];
    NSManagedObject *object = [[cls alloc] initWithEntity:entity insertIntoManagedObjectContext:nil];
    CDSet(object, @"objectID", objectID);
    CDSet(object, @"context", [NSValue valueWithNonretainedObject:context]);
    CDSet(object, @"inserted", [NSNumber numberWithBool:NO]);
    CDSet(object, @"fault", [NSNumber numberWithBool:NO]);
    [CDGet(context, @"registeredObjects") setObject:object forKey:CDObjectKey(objectID)];
    CDSet(object, @"inserted", [NSNumber numberWithBool:NO]);
    [object awakeFromFetch];
    return [object autorelease];
}

void CDObjectDidPersist(NSManagedObject *object, NSPersistentStore *store) {
    CDSet(object.objectID, @"persistentStore", store);
    CDSet(object, @"inserted", [NSNumber numberWithBool:NO]);
    CDSet(object, @"updated", [NSNumber numberWithBool:NO]);
    CDSet(object, @"deleted", [NSNumber numberWithBool:NO]);
    CDSet(object, @"committedValues", [[CDGet(object, @"values") copy] autorelease]);
    [CDGet(object, @"changedValues") removeAllObjects];
}

static BOOL CDIsEntityOf(NSEntityDescription *entity, NSString *name, BOOL subentities) {
    for (NSEntityDescription *candidate = entity; candidate; candidate = subentities ? candidate.superentity : nil)
        if ([candidate.name isEqualToString:name]) return YES;
    return NO;
}

@implementation NSManagedObjectContext
- (instancetype)init { return [self initWithConcurrencyType:NSMainQueueConcurrencyType]; }
+ (instancetype)new { return [[self alloc] initWithConcurrencyType:NSConfinementConcurrencyType]; }
- (instancetype)initWithConcurrencyType:(NSManagedObjectContextConcurrencyType)type {
    self = [super init];
    if (self) {
        CDSet(self, @"concurrencyType", [NSNumber numberWithUnsignedInteger:type]);
        CDSet(self, @"insertedObjects", [NSMutableSet set]);
        CDSet(self, @"updatedObjects", [NSMutableSet set]);
        CDSet(self, @"deletedObjects", [NSMutableSet set]);
        CDSet(self, @"registeredObjects", [NSMutableDictionary dictionary]);
        CDSet(self, @"userInfo", [NSMutableDictionary dictionary]);
        CDSet(self, @"lock", [[NSRecursiveLock alloc] init]);
        dispatch_queue_t queue = type == NSMainQueueConcurrencyType ? dispatch_get_main_queue() :
            dispatch_queue_create("com.finch.coredata.context", DISPATCH_QUEUE_SERIAL);
        CDSet(self, @"queue", (id)queue);
        dispatch_queue_set_specific(queue, @selector(_finchContextQueue), self, NULL);
        CDSet(self, @"mergePolicy", [NSMergePolicy errorMergePolicy]);
        CDSet(self, @"propagatesDeletesAtEndOfEvent", [NSNumber numberWithBool:YES]);
        CDSet(self, @"stalenessInterval", [NSNumber numberWithDouble:-1.0]);
    }
    return self;
}
- (NSPersistentStoreCoordinator *)persistentStoreCoordinator { return CDGet(self, @"coordinator"); }
- (void)setPersistentStoreCoordinator:(NSPersistentStoreCoordinator *)coordinator {
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    NSString *name = NSPersistentStoreCoordinatorStoresDidChangeNotification;
    if (self.persistentStoreCoordinator) [center removeObserver:self name:name object:self.persistentStoreCoordinator];
    CDSet(self, @"coordinator", coordinator);
    if (coordinator) [center addObserver:self selector:@selector(_finchStoresChanged:) name:name object:coordinator];
}
- (void)_finchStoresChanged:(NSNotification *)notification {
    NSArray *moved = [notification.userInfo objectForKey:NSUUIDChangedPersistentStoresKey];
    if (moved.count > 2) CDFollowMigration(self, [moved objectAtIndex:2]);
}
- (NSManagedObjectContext *)parentContext { return CDGet(self, @"parentContext"); }
- (void)setParentContext:(NSManagedObjectContext *)context { CDSet(self, @"parentContext", context); }
- (NSString *)name { return CDGet(self, @"name"); }
- (void)setName:(NSString *)value { CDSet(self, @"name", [value copy]); }
- (NSUndoManager *)undoManager { return CDGet(self, @"undoManager"); }
- (void)setUndoManager:(NSUndoManager *)value { CDSet(self, @"undoManager", value); }
- (NSManagedObjectContextConcurrencyType)concurrencyType { return [CDGet(self, @"concurrencyType") unsignedIntegerValue]; }
- (NSMutableDictionary *)userInfo { return CDGet(self, @"userInfo"); }
- (BOOL)hasChanges { return self.insertedObjects.count || self.updatedObjects.count || self.deletedObjects.count; }
- (NSSet *)insertedObjects { return [NSSet setWithSet:CDGet(self, @"insertedObjects")]; }
- (NSSet *)updatedObjects { return [NSSet setWithSet:CDGet(self, @"updatedObjects")]; }
- (NSSet *)deletedObjects { return [NSSet setWithSet:CDGet(self, @"deletedObjects")]; }
- (NSSet *)registeredObjects { return [NSSet setWithArray:[CDGet(self, @"registeredObjects") allValues]]; }
- (BOOL)propagatesDeletesAtEndOfEvent { return [CDGet(self, @"propagatesDeletesAtEndOfEvent") boolValue]; }
- (void)setPropagatesDeletesAtEndOfEvent:(BOOL)value { CDSet(self, @"propagatesDeletesAtEndOfEvent", [NSNumber numberWithBool:value]); }
- (BOOL)retainsRegisteredObjects { return [CDGet(self, @"retainsRegisteredObjects") boolValue]; }
- (void)setRetainsRegisteredObjects:(BOOL)value { CDSet(self, @"retainsRegisteredObjects", [NSNumber numberWithBool:value]); }
- (BOOL)shouldDeleteInaccessibleFaults { return [CDGet(self, @"shouldDeleteInaccessibleFaults") boolValue]; }
- (void)setShouldDeleteInaccessibleFaults:(BOOL)value { CDSet(self, @"shouldDeleteInaccessibleFaults", [NSNumber numberWithBool:value]); }
- (NSTimeInterval)stalenessInterval { return [CDGet(self, @"stalenessInterval") doubleValue]; }
- (void)setStalenessInterval:(NSTimeInterval)value { CDSet(self, @"stalenessInterval", [NSNumber numberWithDouble:value]); }
- (id)mergePolicy { return CDGet(self, @"mergePolicy"); }
- (void)setMergePolicy:(id)value { CDSet(self, @"mergePolicy", value); }
- (NSQueryGenerationToken *)queryGenerationToken { return CDGet(self, @"queryGenerationToken"); }
- (BOOL)setQueryGenerationFromToken:(NSQueryGenerationToken *)token error:(NSError **)error {
    if (self.parentContext && token) return CDReturnError(error, CDError(134190, @"A child context follows its parent query generation."));
    CDSet(self, @"queryGenerationToken", token);
    return YES;
}
- (void)performBlock:(void (^)(void))block {
    if (!block) return;
    dispatch_queue_t queue = CDGet(self, @"queue");
    dispatch_async(queue, ^{ @autoreleasepool { block(); [self processPendingChanges]; } });
}
- (void)performBlockAndWait:(void (^NS_NOESCAPE NS_SWIFT_SENDABLE)(void))block {
    if (!block) return;
    dispatch_queue_t queue = CDGet(self, @"queue");
    if (dispatch_get_specific(@selector(_finchContextQueue)) == self ||
        (self.concurrencyType == NSMainQueueConcurrencyType && [NSThread isMainThread])) {
        block(); [self processPendingChanges]; return;
    }
    dispatch_sync(queue, ^{ @autoreleasepool { block(); [self processPendingChanges]; } });
}
- (void)lock { [CDGet(self, @"lock") lock]; }
- (void)unlock { [CDGet(self, @"lock") unlock]; }
- (BOOL)tryLock { return [CDGet(self, @"lock") tryLock]; }
- (void)observeValueForKeyPath:(NSString *)keyPath ofObject:(id)object change:(NSDictionary *)change context:(void *)context {
    [super observeValueForKeyPath:keyPath ofObject:object change:change context:context];
}
- (void)undo { [self processPendingChanges]; [self.undoManager undo]; }
- (void)redo { [self processPendingChanges]; [self.undoManager redo]; }
- (BOOL)shouldHandleInaccessibleFault:(NSManagedObject *)fault forObjectID:(NSManagedObjectID *)objectID triggeredByProperty:(NSPropertyDescription *)property {
    (void)fault; (void)objectID; (void)property;
    return self.shouldDeleteInaccessibleFaults;
}
- (void)insertObject:(NSManagedObject *)object {
    if (!object || (object.managedObjectContext && object.managedObjectContext != self)) return;
    CDUndoNoteObject(self, object, NO);
    CDSet(object, @"context", [NSValue valueWithNonretainedObject:self]);
    CDSet(object, @"inserted", [NSNumber numberWithBool:YES]);
    CDSet(object, @"deleted", [NSNumber numberWithBool:NO]);
    CDSet(object, @"updated", [NSNumber numberWithBool:NO]);
    static long insertions; /* new objects are told apart by when they were made */
    CDSet(object, @"insertion", [NSNumber numberWithLong:__atomic_add_fetch(&insertions, 1, __ATOMIC_RELAXED)]);
    [CDGet(self, @"insertedObjects") addObject:object];
    [CDGet(self, @"registeredObjects") setObject:object forKey:CDObjectKey(object.objectID)];
    CDNoteChange(self, NSInsertedObjectsKey, object);
}
- (void)deleteObject:(NSManagedObject *)object {
    if (!object || object.managedObjectContext != self || object.isDeleted) return;
    [object prepareForDeletion];
    CDUndoNoteObject(self, object, YES);
    if (object.isInserted) [CDGet(self, @"insertedObjects") removeObject:object];
    else [CDGet(self, @"deletedObjects") addObject:object];
    [CDGet(self, @"updatedObjects") removeObject:object];
    CDNoteChange(self, NSDeletedObjectsKey, object);
    CDSet(object, @"deleted", [NSNumber numberWithBool:YES]);
    CDSet(object, @"inserted", [NSNumber numberWithBool:NO]);
    for (NSRelationshipDescription *relationship in [object.entity.relationshipsByName allValues]) {
        id value = CDObjectValue(object, relationship.name);
        if (relationship.deleteRule == NSCascadeDeleteRule) {
            if ([value isKindOfClass:[NSManagedObject class]]) [self deleteObject:value];
            else if ([value isKindOfClass:[NSSet class]]) for (NSManagedObject *related in value) [self deleteObject:related];
        } else if (relationship.deleteRule == NSNullifyDeleteRule) {
            if ([value isKindOfClass:[NSManagedObject class]] && relationship.inverseRelationship)
                CDInverseRemove(value, relationship.inverseRelationship, object);
            else if (relationship.isToMany && relationship.inverseRelationship)
                for (NSManagedObject *related in relationship.isOrdered ? [value array] : [value allObjects])
                    CDInverseRemove(related, relationship.inverseRelationship, object);
        }
    }
}
- (NSManagedObject *)objectRegisteredForID:(NSManagedObjectID *)objectID {
    return [CDGet(self, @"registeredObjects") objectForKey:CDObjectKey(objectID)];
}
- (NSManagedObject *)objectWithID:(NSManagedObjectID *)objectID {
    NSManagedObject *object = [self objectRegisteredForID:objectID];
    if (object) return object;
    NSEntityDescription *entity = objectID.entity;
    if (!entity) return nil;
    Class cls = NSClassFromString(entity.managedObjectClassName);
    if (!cls || ![cls isSubclassOfClass:[NSManagedObject class]]) cls = [NSManagedObject class];
    object = [[cls alloc] initWithEntity:entity insertIntoManagedObjectContext:nil];
    CDSet(object, @"objectID", objectID);
    CDSet(object, @"context", [NSValue valueWithNonretainedObject:self]);
    CDSet(object, @"inserted", [NSNumber numberWithBool:NO]);
    CDSet(object, @"fault", [NSNumber numberWithBool:YES]);
    [CDGet(self, @"registeredObjects") setObject:object forKey:CDObjectKey(objectID)];
    return [object autorelease];
}
- (NSManagedObject *)existingObjectWithID:(NSManagedObjectID *)objectID error:(NSError **)error {
    NSManagedObject *registered = [self objectRegisteredForID:objectID];
    if (registered && !registered.isFault) return registered;
    if (!objectID.isTemporaryID && (CDIsCustomStore(objectID.persistentStore) || CDStoreDatabase(objectID.persistentStore))) {
        NSManagedObject *object = [self objectWithID:objectID];
        return CDFireFault(object, error) ? object : nil;
    }
    NSFetchRequest *request = [NSFetchRequest fetchRequestWithEntityName:objectID.entity.name];
    NSArray *objects = [self executeFetchRequest:request error:error];
    for (NSManagedObject *object in objects) if ([object.objectID isEqual:objectID]) return object;
    CDReturnError(error, CDError(133000, @"The managed object no longer exists in the store."));
    return nil;
}
- (NSArray *)executeFetchRequest:(NSFetchRequest *)request error:(NSError **)error {
    if (request.includesPendingChanges) [self processPendingChanges];
    if (!CDGet(request, @"entity") && request.entityName) {
        NSManagedObjectContext *owner = self;
        while (owner && !owner.persistentStoreCoordinator) owner = owner.parentContext;
        NSEntityDescription *entity = [owner.persistentStoreCoordinator.managedObjectModel.entitiesByName objectForKey:request.entityName];
        if (entity) CDSet(request, @"entity", entity);
    }
    NSArray *persisted = CDStoreFetch(self, request, error);
    if (!persisted) return nil;
    NSMutableArray *result = [NSMutableArray arrayWithArray:persisted];
    if (request.includesPendingChanges) {
        for (NSManagedObject *object in self.insertedObjects)
            if (CDIsEntityOf(object.entity, request.entityName, request.includesSubentities) && ![result containsObject:object] && (!request.predicate || [request.predicate evaluateWithObject:object])) [result addObject:object];
        for (NSManagedObject *object in self.deletedObjects) [result removeObject:object];
    }
    if (request.sortDescriptors.count) [result sortUsingDescriptors:request.sortDescriptors];
    NSUInteger offset = MIN(request.fetchOffset, result.count);
    if (offset) [result removeObjectsInRange:NSMakeRange(0, offset)];
    if (request.fetchLimit && result.count > request.fetchLimit) [result removeObjectsInRange:NSMakeRange(request.fetchLimit, result.count - request.fetchLimit)];
    if (request.resultType == NSCountResultType) return [NSArray arrayWithObject:[NSNumber numberWithUnsignedInteger:result.count]];
    if (request.resultType == NSManagedObjectIDResultType) {
        NSMutableArray *ids = [NSMutableArray array]; for (NSManagedObject *object in result) [ids addObject:object.objectID]; return ids;
    }
    if (request.resultType == NSDictionaryResultType) {
        NSMutableArray *rows = [NSMutableArray array];
        for (NSManagedObject *object in result) {
            NSMutableDictionary *row = [NSMutableDictionary dictionary];
            NSArray *properties = request.propertiesToFetch ?: object.entity.properties;
            for (id property in properties) {
                NSString *name = [property isKindOfClass:[NSString class]] ? property : [property name];
                id value = [object valueForKey:name]; if (value) row[name] = value;
            }
            [rows addObject:row];
        }
        return rows;
    }
    return result;
}
- (NSUInteger)countForFetchRequest:(NSFetchRequest *)request error:(NSError **)error {
    NSArray *result = [self executeFetchRequest:request error:error];
    return result ? (request.resultType == NSCountResultType ? [[result firstObject] unsignedIntegerValue] : result.count) : NSNotFound;
}
- (NSPersistentStoreResult *)executeRequest:(NSPersistentStoreRequest *)request error:(NSError **)error {
    return [self.persistentStoreCoordinator executeRequest:request withContext:self error:error];
}
- (BOOL)save:(NSError **)error {
    for (NSManagedObject *object in self.insertedObjects) if (![object validateForInsert:error]) return NO;
    for (NSManagedObject *object in self.updatedObjects) if (![object validateForUpdate:error]) return NO;
    for (NSManagedObject *object in self.deletedObjects) if (![object validateForDelete:error]) return NO;
    for (NSManagedObject *object in self.insertedObjects) [object willSave];
    for (NSManagedObject *object in self.updatedObjects) [object willSave];
    [self processPendingChanges];
    if (self.parentContext) {
        NSManagedObjectContext *parent = self.parentContext;
        for (NSManagedObject *object in self.insertedObjects) {
            NSManagedObject *copy = CDNewObject(object.entity, parent);
            for (NSString *key in object.entity.propertiesByName) [copy setValue:[object valueForKey:key] forKey:key];
        }
        for (NSManagedObject *object in self.updatedObjects) {
            NSManagedObject *copy = [parent objectWithID:object.objectID];
            for (NSString *key in object.changedValues) [copy setValue:[object valueForKey:key] forKey:key];
        }
        for (NSManagedObject *object in self.deletedObjects) [parent deleteObject:[parent objectWithID:object.objectID]];
        for (NSManagedObject *object in [[self.insertedObjects setByAddingObjectsFromSet:self.updatedObjects] allObjects])
            CDObjectDidPersist(object, object.objectID.persistentStore);
        [CDGet(self, @"insertedObjects") removeAllObjects];
        [CDGet(self, @"updatedObjects") removeAllObjects];
        [CDGet(self, @"deletedObjects") removeAllObjects];
        return YES;
    }
    if (!self.persistentStoreCoordinator) return CDReturnError(error, CDError(134080, @"The context has no persistent store coordinator."));
    if (!CDStoreSave(self, error)) return NO;
    for (NSManagedObject *object in self.registeredObjects) [object didSave];
    return YES;
}
- (void)rollback {
    [self processPendingChanges];
    NSSet *inserted = [NSSet setWithSet:self.insertedObjects];
    NSMutableSet *restored = [NSMutableSet setWithSet:self.updatedObjects];
    [restored unionSet:self.deletedObjects];
    [restored minusSet:inserted];
    [self forgetChanges];
    for (NSManagedObject *object in inserted)
        [CDGet(self, @"registeredObjects") removeObjectForKey:CDObjectKey(object.objectID)];
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    if (inserted.count) [info setObject:inserted forKey:NSDeletedObjectsKey];
    if (restored.count) [info setObject:restored forKey:NSRefreshedObjectsKey];
    if (info.count)
        [[NSNotificationCenter defaultCenter] postNotificationName:NSManagedObjectContextObjectsDidChangeNotification object:self userInfo:info];
}
- (void)forgetChanges {
    [self.undoManager removeAllActionsWithTarget:self];
    CDUndoForgetNotes(self);
    for (NSManagedObject *object in self.insertedObjects) CDSet(object, @"inserted", [NSNumber numberWithBool:NO]);
    for (NSManagedObject *object in self.registeredObjects) {
        NSDictionary *committed = [object committedValuesForKeys:nil];
        CDSet(object, @"values", [committed mutableCopy]);
        [CDGet(object, @"changedValues") removeAllObjects];
        CDSet(object, @"updated", [NSNumber numberWithBool:NO]);
        CDSet(object, @"deleted", [NSNumber numberWithBool:NO]);
    }
    [CDGet(self, @"insertedObjects") removeAllObjects];
    [CDGet(self, @"updatedObjects") removeAllObjects];
    [CDGet(self, @"deletedObjects") removeAllObjects];
}
- (void)reset {
    for (NSManagedObject *object in self.registeredObjects) {
        CDSet(object, @"context", nil);
        [object willTurnIntoFault];
        [object didTurnIntoFault];
    }
    NSArray *gone = [[CDGet(self, @"registeredObjects") allValues] valueForKey:@"objectID"];
    [CDGet(self, @"registeredObjects") removeAllObjects];
    [self forgetChanges];
    [CDGet(self, @"pending") removeAllObjects];
    if (gone.count)
        [[NSNotificationCenter defaultCenter] postNotificationName:NSManagedObjectContextObjectsDidChangeNotification object:self
                                                          userInfo:[NSDictionary dictionaryWithObject:gone forKey:NSInvalidatedAllObjectsKey]];
}
- (void)refreshObject:(NSManagedObject *)object mergeChanges:(BOOL)flag {
    if (!object || object.managedObjectContext != self) return;
    if (flag) {
        if (object.isFault || CDReloadObject(object)) {
            CDNoteChange(self, NSRefreshedObjectsKey, object);
            return;
        }
    } else {
        CDSet(object, @"values", [[object committedValuesForKeys:nil] mutableCopy]);
        [object willTurnIntoFault];
        CDSet(object, @"fault", [NSNumber numberWithBool:YES]);
    }
    [CDGet(object, @"changedValues") removeAllObjects];
    [CDGet(self, @"updatedObjects") removeObject:object];
    [CDPendingSet(self, NSUpdatedObjectsKey) removeObject:object];
    CDNoteChange(self, NSRefreshedObjectsKey, object);
}
- (void)refreshAllObjects { for (NSManagedObject *object in self.registeredObjects) [self refreshObject:object mergeChanges:NO]; }
- (void)detectConflictsForObject:(NSManagedObject *)object { if (object) [CDGet(self, @"conflictObjects") addObject:object]; }
- (void)assignObject:(id)object toPersistentStore:(NSPersistentStore *)store { if ([object isKindOfClass:[NSManagedObject class]]) CDSet([object objectID], @"persistentStore", store); }
- (void)processPendingChanges {
    CDForgetWaitingContext(self);
    CDUndoRegister(self);
    NSMutableDictionary *info = [NSMutableDictionary dictionary];
    NSDictionary *pending = CDGet(self, @"pending");
    for (NSString *key in pending) {
        NSSet *objects = [pending objectForKey:key];
        if (objects.count) [info setObject:[NSSet setWithSet:objects] forKey:key];
    }
    if (!info.count) return;
    CDSet(self, @"pending", [NSMutableDictionary dictionary]);
    [[NSNotificationCenter defaultCenter] postNotificationName:NSManagedObjectContextObjectsDidChangeNotification object:self userInfo:info];
}
- (void)mergeChangesFromContextDidSaveNotification:(NSNotification *)notification {
    NSDictionary *info = notification.userInfo;
    for (NSString *key in @[NSInsertedObjectsKey, NSUpdatedObjectsKey]) {
        for (id value in [info objectForKey:key]) {
            NSManagedObjectID *objectID = [value isKindOfClass:[NSManagedObject class]] ? [value objectID] : value;
            NSManagedObject *object = [self objectRegisteredForID:objectID];
            if (object && !object.isFault && CDReloadObject(object)) {
                [object awakeFromSnapshotEvents:NSSnapshotEventRefresh];
                CDNoteChange(self, NSRefreshedObjectsKey, object);
            } else if (object && !object.isFault && [value isKindOfClass:[NSManagedObject class]]) {
                CDSet(object, @"values", [[CDGet(value, @"values") mutableCopy] autorelease]);
                [object awakeFromSnapshotEvents:NSSnapshotEventRefresh];
                CDNoteChange(self, NSRefreshedObjectsKey, object);
            }
        }
    }
    for (id value in [info objectForKey:NSDeletedObjectsKey]) {
        NSManagedObjectID *objectID = [value isKindOfClass:[NSManagedObject class]] ? [value objectID] : value;
        NSManagedObject *object = [self objectRegisteredForID:objectID]; if (object) [self deleteObject:object];
    }
}
+ (void)mergeChangesFromRemoteContextSave:(NSDictionary *)data intoContexts:(NSArray *)contexts {
    NSNotification *notification = [NSNotification notificationWithName:NSManagedObjectContextDidSaveNotification object:nil userInfo:data];
    for (NSManagedObjectContext *context in contexts) [context mergeChangesFromContextDidSaveNotification:notification];
}
- (BOOL)obtainPermanentIDsForObjects:(NSArray *)objects error:(NSError **)error {
    for (NSManagedObject *object in objects) if (!object.isInserted || object.managedObjectContext != self)
        return CDReturnError(error, CDError(134080, @"Only inserted objects in this context can receive permanent IDs."));
    NSArray *stores = self.persistentStoreCoordinator.persistentStores;
    NSMutableDictionary *byStore = [NSMutableDictionary dictionary];
    for (NSManagedObject *object in objects) {
        if (!object.objectID.isTemporaryID) continue;
        NSPersistentStore *store = object.objectID.persistentStore ?: [stores firstObject];
        NSValue *key = [NSValue valueWithNonretainedObject:store];
        if (![byStore objectForKey:key]) [byStore setObject:[NSMutableArray array] forKey:key];
        [[byStore objectForKey:key] addObject:object];
    }
    for (NSValue *key in byStore)
        if (!(CDIsCustomStore([key nonretainedObjectValue]) ? CDObtainCustomIDs : CDObtainSQLiteIDs)([key nonretainedObjectValue], [byStore objectForKey:key], error)) return NO;
    return YES;
}
- (id)initWithCoder:(NSCoder *)coder { (void)coder; return [self initWithConcurrencyType:NSMainQueueConcurrencyType]; }
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeObject:self.name forKey:@"NSName"]; }
- (void)dealloc {
    CDForgetWaitingContext(self);
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [self.undoManager removeAllActionsWithTarget:self];
    dispatch_queue_t queue = CDGet(self, @"queue");
    if (queue && self.concurrencyType != NSMainQueueConcurrencyType) dispatch_queue_set_specific(queue, @selector(_finchContextQueue), NULL, NULL);
    [super dealloc];
}
@end
