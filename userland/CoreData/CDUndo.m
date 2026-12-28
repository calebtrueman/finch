// SPDX-License-Identifier: MIT OR Apache-2.0
// Undoing a context's changes, and following a store that moved.
//
// Before an object first changes in an event, what it was is noted: whether it was in the
// context, and its values. When the event's changes are processed the notes become one undo
// action, which puts the objects back; doing that takes notes in turn, so it can be redone.
#import "CDInternal.h"

@interface NSManagedObjectContext (FinchUndo)
- (void)_finchRestore:(NSArray *)notes;
@end

@interface CDUndoNote : NSObject {
@public
    NSManagedObject *object;
    BOOL present;
    NSMutableDictionary *values;
}
@end
@implementation CDUndoNote
- (void)dealloc {
    [object release];
    [values release];
    [super dealloc];
}
@end

static CDUndoNote *CDExistingNote(NSManagedObjectContext *context, NSManagedObject *object) {
    return [CDGet(context, @"undoNotes") objectForKey:[NSValue valueWithNonretainedObject:object]];
}

void CDUndoNoteObject(NSManagedObjectContext *context, NSManagedObject *object, BOOL present) {
    if (!context || !object || !context.undoManager || CDExistingNote(context, object)) return;
    if (present && object.isFault) CDFireFault(object, NULL);
    CDUndoNote *note = [[[CDUndoNote alloc] init] autorelease];
    note->object = [object retain];
    note->present = present;
    note->values = present ? [CDGet(object, @"values") mutableCopy] : nil;
    NSMutableDictionary *notes = CDGet(context, @"undoNotes");
    if (!notes) { notes = [NSMutableDictionary dictionary]; CDSet(context, @"undoNotes", notes); }
    [notes setObject:note forKey:[NSValue valueWithNonretainedObject:object]];
}

// A relationship read from its store after the object was noted belongs to the note too.
void CDUndoNoteLoaded(NSManagedObject *object, NSString *key, id value) {
    NSManagedObjectContext *context = object.managedObjectContext;
    CDUndoNote *note = context.undoManager ? CDExistingNote(context, object) : nil;
    if (note && value && ![note->values objectForKey:key]) [note->values setObject:value forKey:key];
}

void CDUndoForgetNotes(NSManagedObjectContext *context) { CDSet(context, @"undoNotes", nil); }

void CDUndoRegister(NSManagedObjectContext *context) {
    NSArray *notes = [[[CDGet(context, @"undoNotes") allValues] retain] autorelease];
    CDUndoForgetNotes(context);
    NSUndoManager *manager = context.undoManager;
    if (notes.count && manager.isUndoRegistrationEnabled)
        [manager registerUndoWithTarget:context selector:@selector(_finchRestore:) object:notes];
}

// Values as they compare: objects by ID, no value like an empty collection.
static id CDComparable(id value) {
    if ([value isKindOfClass:[NSManagedObject class]]) return [value objectID];
    if ([value isKindOfClass:[NSOrderedSet class]]) value = [value array];
    BOOL set = [value isKindOfClass:[NSSet class]];
    if (!set && ![value isKindOfClass:[NSArray class]]) return value;
    if (![value count]) return nil;
    id result = set ? (id)[NSMutableSet set] : (id)[NSMutableArray array];
    for (id item in value) [result addObject:CDComparable(item) ?: [NSNull null]];
    return result;
}

static BOOL CDSameValue(id a, id b) {
    a = CDComparable(a);
    b = CDComparable(b);
    return a == b || [a isEqual:b];
}

// An object back in its context changed or not, as its values compare with the saved ones.
static void CDSettleUpdated(NSManagedObjectContext *context, NSManagedObject *object) {
    NSDictionary *values = CDGet(object, @"values"), *committed = CDGet(object, @"committedValues");
    NSMutableDictionary *changed = [NSMutableDictionary dictionary];
    NSMutableSet *keys = [NSMutableSet setWithArray:[values allKeys]];
    [keys addObjectsFromArray:[committed allKeys]];
    for (NSString *key in keys)
        if (!CDSameValue([values objectForKey:key], [committed objectForKey:key]))
            [changed setObject:[values objectForKey:key] ?: [NSNull null] forKey:key];
    CDSet(object, @"changedValues", changed);
    CDSet(object, @"updated", [NSNumber numberWithBool:NO]);
    if (object.isInserted || !changed.count) [CDGet(context, @"updatedObjects") removeObject:object];
    else [CDGet(context, @"updatedObjects") addObject:object];
}

static void CDTakeOut(NSManagedObjectContext *context, NSManagedObject *object) {
    [CDGet(context, @"updatedObjects") removeObject:object];
    if (object.isInserted) {
        [CDGet(context, @"insertedObjects") removeObject:object];
        [CDGet(context, @"registeredObjects") removeObjectForKey:[[object.objectID URIRepresentation] absoluteString]];
        CDSet(object, @"inserted", [NSNumber numberWithBool:NO]);
        CDSet(object, @"context", nil);
    } else {
        [CDGet(context, @"deletedObjects") addObject:object];
        CDSet(object, @"deleted", [NSNumber numberWithBool:YES]);
    }
    CDNoteChange(context, NSDeletedObjectsKey, object);
}

static void CDPutBack(NSManagedObjectContext *context, NSManagedObject *object) {
    CDSet(object, @"context", [NSValue valueWithNonretainedObject:context]);
    CDSet(object, @"deleted", [NSNumber numberWithBool:NO]);
    if (CDGet(object, @"deletionSaved")) { // its row is gone: a new object with the same values
        CDSet(object, @"values", [[CDGet(object, @"deletionSaved") mutableCopy] autorelease]);
        CDSet(object, @"fault", [NSNumber numberWithBool:NO]);
        CDSet(object, @"deletionSaved", nil);
        CDSet(object, @"committedValues", nil);
        CDSet(object, @"objectID", CDMakeObjectID(object.entity, nil, 0, YES));
    }
    if (object.objectID.isTemporaryID) {
        CDSet(object, @"inserted", [NSNumber numberWithBool:YES]);
        [CDGet(context, @"insertedObjects") addObject:object];
    } else {
        [CDGet(context, @"deletedObjects") removeObject:object];
    }
    [CDGet(context, @"registeredObjects") setObject:object forKey:[[object.objectID URIRepresentation] absoluteString]];
    CDNoteChange(context, NSInsertedObjectsKey, object);
}

@implementation NSManagedObjectContext (FinchUndo)
- (void)_finchRestore:(NSArray *)notes {
    CDSet(self, @"restoring", [NSNumber numberWithBool:YES]);
    for (CDUndoNote *note in notes) {
        NSManagedObject *object = note->object;
        BOOL present = object.managedObjectContext == self && !object.isDeleted;
        CDUndoNoteObject(self, object, present);
        if (present && !note->present) CDTakeOut(self, object);
        else if (!present && note->present) CDPutBack(self, object);
    }
    for (CDUndoNote *note in notes) {
        if (!note->present) continue;
        NSManagedObject *object = note->object;
        NSDictionary *now = [[CDGet(object, @"values") copy] autorelease];
        NSMutableSet *keys = [NSMutableSet setWithArray:[now allKeys]];
        [keys addObjectsFromArray:[note->values allKeys]];
        for (NSString *key in [[keys copy] autorelease])
            if (CDSameValue([now objectForKey:key], [note->values objectForKey:key])) [keys removeObject:key];
        for (NSString *key in keys) [object willChangeValueForKey:key];
        CDSet(object, @"values", [[note->values mutableCopy] autorelease]);
        for (NSString *key in keys) [object didChangeValueForKey:key];
        CDSettleUpdated(self, object);
        if (keys.count) CDNoteChange(self, NSUpdatedObjectsKey, object);
        [object awakeFromSnapshotEvents:NSSnapshotEventUndoUpdate];
    }
    CDSet(self, @"restoring", nil);
    [self processPendingChanges];
}
@end

#pragma mark - Migrating stores

static id CDReplaceIDs(id value, NSDictionary *newIDs) {
    if ([value isKindOfClass:[NSManagedObjectID class]])
        return [newIDs objectForKey:[[value URIRepresentation] absoluteString]] ?: value;
    if ([value isKindOfClass:[NSArray class]]) {
        NSMutableArray *result = [NSMutableArray array];
        for (id item in value) [result addObject:CDReplaceIDs(item, newIDs)];
        return result;
    }
    if ([value isKindOfClass:[NSSet class]]) {
        NSMutableSet *result = [NSMutableSet set];
        for (id item in value) [result addObject:CDReplaceIDs(item, newIDs)];
        return result;
    }
    return value;
}

// The context's objects are the new store's now, with their unsaved changes. `ids` holds
// each object's old and new ID in turn.
void CDFollowMigration(NSManagedObjectContext *context, NSArray *ids) {
    NSMutableDictionary *newIDs = [NSMutableDictionary dictionary];
    for (NSUInteger i = 0; i + 1 < ids.count; i += 2)
        [newIDs setObject:[ids objectAtIndex:i + 1] forKey:[[[ids objectAtIndex:i] URIRepresentation] absoluteString]];
    for (NSManagedObject *object in context.registeredObjects) {
        NSManagedObjectID *moved = CDReplaceIDs(object.objectID, newIDs);
        for (NSString *name in @[ @"values", @"committedValues" ]) {
            NSMutableDictionary *values = [[CDGet(object, name) mutableCopy] autorelease];
            for (NSString *key in [values allKeys]) {
                id value = [values objectForKey:key];
                if ([object.entity.relationshipsByName objectForKey:key]) [values setObject:CDReplaceIDs(value, newIDs) forKey:key];
            }
            if (values) CDSet(object, name, values);
        }
        CDSet(object, @"objectID", moved);
    }
    CDRekeyRegisteredObjects(context);
}

// Every object of one store written to another, both attached to the coordinator. Returns
// the old and new IDs in turn, or nil.
NSArray *CDCopyStoreContents(NSPersistentStoreCoordinator *coordinator, NSPersistentStore *from, NSPersistentStore *to, NSError **error) {
    NSManagedObjectContext *source = [[[NSManagedObjectContext alloc] initWithConcurrencyType:NSConfinementConcurrencyType] autorelease];
    NSManagedObjectContext *target = [[[NSManagedObjectContext alloc] initWithConcurrencyType:NSConfinementConcurrencyType] autorelease];
    source.persistentStoreCoordinator = target.persistentStoreCoordinator = coordinator;
    NSMutableArray *objects = [NSMutableArray array], *copies = [NSMutableArray array];
    NSMutableDictionary *copyByID = [NSMutableDictionary dictionary];
    for (NSEntityDescription *entity in coordinator.managedObjectModel.entities) {
        if (entity.isAbstract) continue;
        NSFetchRequest *request = [NSFetchRequest fetchRequestWithEntityName:entity.name];
        request.includesSubentities = NO;
        request.affectedStores = @[ from ];
        NSArray *found = [source executeFetchRequest:request error:error];
        if (!found) return nil;
        for (NSManagedObject *object in found) {
            NSManagedObject *copy = [[[NSManagedObject alloc] initWithEntity:entity insertIntoManagedObjectContext:target] autorelease];
            [target assignObject:copy toPersistentStore:to];
            [objects addObject:object];
            [copies addObject:copy];
            [copyByID setObject:copy forKey:[[object.objectID URIRepresentation] absoluteString]];
        }
    }
    for (NSUInteger i = 0; i < objects.count; i++) {
        NSManagedObject *object = [objects objectAtIndex:i], *copy = [copies objectAtIndex:i];
        for (NSAttributeDescription *attribute in [object.entity.attributesByName allValues])
            if (!attribute.isTransient) CDObjectSetValue(copy, CDObjectValue(object, attribute.name), attribute.name, YES);
        for (NSRelationshipDescription *relationship in [object.entity.relationshipsByName allValues]) {
            id value = CDObjectValue(object, relationship.name);
            if (!relationship.isToMany) {
                NSManagedObject *other = value ? [copyByID objectForKey:[[[value objectID] URIRepresentation] absoluteString]] : nil;
                if (other) CDObjectSetValue(copy, other, relationship.name, YES);
                continue;
            }
            id others = relationship.isOrdered ? (id)[NSMutableOrderedSet orderedSet] : (id)[NSMutableSet set];
            for (NSManagedObject *item in value) {
                NSManagedObject *other = [copyByID objectForKey:[[item.objectID URIRepresentation] absoluteString]];
                if (other) [others addObject:other];
            }
            CDObjectSetValue(copy, others, relationship.name, YES);
        }
    }
    if (copies.count && !CDStoreSave(target, error)) return nil;
    NSMutableArray *ids = [NSMutableArray array];
    for (NSUInteger i = 0; i < objects.count; i++) {
        [ids addObject:[[objects objectAtIndex:i] objectID]];
        [ids addObject:[[copies objectAtIndex:i] objectID]];
    }
    return ids;
}
