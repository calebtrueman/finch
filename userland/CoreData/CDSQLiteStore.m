/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SQLite stores in the layout macOS gives them (CDSQLiteMap.h): fetching rows, saving objects,
 * their relationships and the rows of many-to-many tables, and uniqueness constraints.
 * What a store's file is made of is in CDSQLiteSchema.m, its history in CDHistory.m.
 */
#import "CDSQLiteStore.h"

CDStoreMap *CDMapOfStore(NSPersistentStore *store) { return CDGet(store, @"map"); }

long long CDPrimaryKey(NSManagedObjectID *objectID) { return [CDGet(objectID, @"primaryKey") longLongValue]; }

sqlite3 *CDStoreDatabase(NSPersistentStore *store) {
    NSValue *value = store ? CDGet(store, @"database") : nil;
    return value ? [value pointerValue] : NULL;
}

NSError *CDSQLiteError(sqlite3 *db, NSString *action) {
    NSString *reason = db ? [NSString stringWithUTF8String:sqlite3_errmsg(db)] : @"SQLite could not be opened";
    return CDError(134030, [NSString stringWithFormat:@"%@ (%@)", action, reason]);
}

BOOL CDExec(sqlite3 *db, NSString *sql, NSError **error) {
    char *message = NULL;
    if (sqlite3_exec(db, [sql UTF8String], NULL, NULL, &message) == SQLITE_OK) return YES;
    NSString *detail = [NSString stringWithUTF8String:message ?: sqlite3_errmsg(db)];
    if (message) sqlite3_free(message);
    return CDReturnError(error, CDError(134030, [NSString stringWithFormat:@"SQLite statement failed: %@", detail]));
}

sqlite3_stmt *CDPrepare(sqlite3 *db, NSString *sql, NSString *action, NSError **error) {
    sqlite3_stmt *statement = NULL;
    if (sqlite3_prepare_v2(db, [sql UTF8String], -1, &statement, NULL) == SQLITE_OK) return statement;
    CDReturnError(error, CDSQLiteError(db, action));
    return NULL;
}

static BOOL CDFinish(sqlite3 *db, sqlite3_stmt *statement, NSString *action, NSError **error) {
    int result = sqlite3_step(statement);
    BOOL ok = result == SQLITE_DONE || result == SQLITE_ROW;
    if (!ok) CDReturnError(error, CDSQLiteError(db, action));
    sqlite3_finalize(statement);
    return ok;
}

/* MARK: Values */

/* Transformable values go through their value transformer (secure unarchiving by default). */
static NSData *CDArchiveAttributeValue(NSAttributeDescription *attribute, id value) {
    NSString *name = attribute.valueTransformerName;
    NSValueTransformer *transformer = name.length ? [NSValueTransformer valueTransformerForName:name] : nil;
    if (transformer) {
        id data = [transformer reverseTransformedValue:value];
        return [data isKindOfClass:[NSData class]] ? data : nil;
    }
    if ([value isKindOfClass:[NSData class]] && !name.length && !attribute.attributeValueClassName) return value;
    return [NSKeyedArchiver archivedDataWithRootObject:value requiringSecureCoding:NO error:NULL];
}

static id CDUnarchiveAttributeValue(NSAttributeDescription *attribute, NSData *data) {
    NSString *name = attribute.valueTransformerName;
    NSValueTransformer *transformer = name.length ? [NSValueTransformer valueTransformerForName:name] : nil;
    if (transformer) return [transformer transformedValue:data];
    NSKeyedUnarchiver *unarchiver = [[[NSKeyedUnarchiver alloc] initForReadingFromData:data error:NULL] autorelease];
    if (!unarchiver) return data;
    unarchiver.requiresSecureCoding = NO;
    id value = [unarchiver decodeObjectForKey:NSKeyedArchiveRootObjectKey];
    [unarchiver finishDecoding];
    return value;
}

void CDBindValue(sqlite3_stmt *statement, int index, NSAttributeDescription *attribute, id value) {
    if (!value || value == [NSNull null]) { sqlite3_bind_null(statement, index); return; }
    switch (attribute.attributeType) {
        case NSInteger16AttributeType:
        case NSInteger32AttributeType:
        case NSInteger64AttributeType:
        case NSBooleanAttributeType:
            sqlite3_bind_int64(statement, index, [value longLongValue]);
            break;
        case NSFloatAttributeType:
        case NSDoubleAttributeType:
            sqlite3_bind_double(statement, index, [value doubleValue]);
            break;
        case NSDecimalAttributeType:
            sqlite3_bind_text(statement, index, [[value description] UTF8String], -1, SQLITE_TRANSIENT);
            break;
        case NSDateAttributeType:
            sqlite3_bind_double(statement, index, [value timeIntervalSinceReferenceDate]);
            break;
        case NSTransformableAttributeType: {
            NSData *data = CDArchiveAttributeValue(attribute, value);
            if (data) sqlite3_bind_blob(statement, index, [data bytes], (int)[data length], SQLITE_TRANSIENT);
            else sqlite3_bind_null(statement, index);
            break;
        }
        case NSUUIDAttributeType: {
            NSUUID *uuid = [value isKindOfClass:[NSUUID class]] ? value : [[[NSUUID alloc] initWithUUIDString:[value description]] autorelease];
            uuid_t bytes;
            [uuid getUUIDBytes:bytes];
            if (uuid) sqlite3_bind_blob(statement, index, bytes, sizeof bytes, SQLITE_TRANSIENT);
            else sqlite3_bind_null(statement, index);
            break;
        }
        case NSURIAttributeType:
            sqlite3_bind_text(statement, index, [([value isKindOfClass:[NSURL class]] ? [value absoluteString] : [value description]) UTF8String], -1, SQLITE_TRANSIENT);
            break;
        default:
            if ([value isKindOfClass:[NSNumber class]]) sqlite3_bind_double(statement, index, [value doubleValue]);
            else if ([value isKindOfClass:[NSData class]]) {
                if ([value length]) sqlite3_bind_blob(statement, index, [value bytes], (int)[value length], SQLITE_TRANSIENT);
                else sqlite3_bind_zeroblob(statement, index, 0);
            }
            else sqlite3_bind_text(statement, index, [[value description] UTF8String], -1, SQLITE_TRANSIENT);
            break;
    }
}

id CDReadValue(sqlite3_stmt *statement, int column, NSAttributeDescription *attribute) {
    if (sqlite3_column_type(statement, column) == SQLITE_NULL) return nil;
    switch (attribute.attributeType) {
        case NSInteger16AttributeType: return [NSNumber numberWithShort:(short)sqlite3_column_int(statement, column)];
        case NSInteger32AttributeType: return [NSNumber numberWithInt:sqlite3_column_int(statement, column)];
        case NSInteger64AttributeType: return [NSNumber numberWithLongLong:sqlite3_column_int64(statement, column)];
        case NSBooleanAttributeType: return [NSNumber numberWithBool:sqlite3_column_int(statement, column) != 0];
        case NSFloatAttributeType: return [NSNumber numberWithFloat:(float)sqlite3_column_double(statement, column)];
        case NSDoubleAttributeType: return [NSNumber numberWithDouble:sqlite3_column_double(statement, column)];
        case NSDecimalAttributeType: {
            const char *text = (const char *)sqlite3_column_text(statement, column);
            return text ? [NSDecimalNumber decimalNumberWithString:[NSString stringWithUTF8String:text]] : nil;
        }
        case NSDateAttributeType: return [NSDate dateWithTimeIntervalSinceReferenceDate:sqlite3_column_double(statement, column)];
        case NSBinaryDataAttributeType: return [NSData dataWithBytes:sqlite3_column_blob(statement, column) length:(NSUInteger)sqlite3_column_bytes(statement, column)];
        case NSTransformableAttributeType:
            return CDUnarchiveAttributeValue(attribute, [NSData dataWithBytes:sqlite3_column_blob(statement, column) length:(NSUInteger)sqlite3_column_bytes(statement, column)]);
        case NSUUIDAttributeType: {
            if (sqlite3_column_type(statement, column) == SQLITE_BLOB && sqlite3_column_bytes(statement, column) == 16)
                return [[[NSUUID alloc] initWithUUIDBytes:sqlite3_column_blob(statement, column)] autorelease];
            const char *text = (const char *)sqlite3_column_text(statement, column);
            return text ? [[[NSUUID alloc] initWithUUIDString:[NSString stringWithUTF8String:text]] autorelease] : nil;
        }
        case NSURIAttributeType: {
            const char *text = (const char *)sqlite3_column_text(statement, column);
            return text ? [NSURL URLWithString:[NSString stringWithUTF8String:text]] : nil;
        }
        default: {
            if (attribute.attributeValueClassName && [attribute.attributeValueClassName isEqualToString:@"NSNumber"])
                return [NSNumber numberWithDouble:sqlite3_column_double(statement, column)];
            const char *text = (const char *)sqlite3_column_text(statement, column);
            return text ? [NSString stringWithUTF8String:text] : nil;
        }
    }
}

static NSString *CDStorePath(NSPersistentStore *store) {
    return [store.type isEqualToString:NSSQLiteStoreType] ? [store.URL path] : nil;
}

static void CDBindColumn(NSPersistentStore *store, sqlite3_stmt *statement, int index, CDColumn *column, id value) {
    if (column.isExternal && [value isKindOfClass:[NSData class]]) value = CDWriteExternal(CDStorePath(store), value);
    CDBindValue(statement, index, column->attribute, value);
}

static id CDReadColumn(NSPersistentStore *store, sqlite3_stmt *statement, int index, CDColumn *column) {
    if (column.isExternal && sqlite3_column_type(statement, index) != SQLITE_NULL)
        return CDReadExternal(CDStorePath(store), sqlite3_column_blob(statement, index), (NSUInteger)sqlite3_column_bytes(statement, index));
    return CDReadValue(statement, index, column->attribute);
}

/* MARK: Rows */

static CDEntityMap *CDMapOf(NSPersistentStore *store, NSEntityDescription *entity) {
    return [CDMapOfStore(store)->byName objectForKey:entity.name];
}

static NSString *CDSelectRows(CDEntityMap *map) {
    NSMutableString *sql = [NSMutableString stringWithString:@"SELECT Z_PK, Z_OPT"];
    for (CDColumn *column in map->columns) if (column->property) [sql appendFormat:@", %@", column->name];
    [sql appendFormat:@" FROM %@", map->table];
    return sql;
}

/* The id of the row a relationship's column names; its entity is in a column beside it when it can
 * be one of several, or else in the row. */
static NSManagedObjectID *CDTargetID(NSPersistentStore *store, NSEntityDescription *declared, long long key, NSInteger entityID) {
    CDEntityMap *map = entityID ? [CDMapOfStore(store)->byID objectForKey:[NSNumber numberWithInteger:entityID]] : nil;
    return CDMakeObjectID(map ? map->entity : declared, store, (NSInteger)key, NO);
}

static void CDApplyRow(NSManagedObject *object, NSPersistentStore *store, sqlite3_stmt *statement, CDEntityMap *map, BOOL preserveChanges) {
    NSDictionary *changed = preserveChanges ? [object changedValues] : nil;
    NSMutableDictionary *composites = nil;
    CDSet(object, @"version", [NSNumber numberWithLongLong:sqlite3_column_int64(statement, 1)]);
    int index = 2;
    for (CDColumn *column in map->columns) {
        if (!column->property) continue;
        int place = index++;
        if ([changed objectForKey:column->property]) continue;
        if (column->kind == CDColumnAttribute) {
            id value = CDReadColumn(store, statement, place, column);
            if (!column->path) { CDObjectSetValue(object, value, column->property, NO); continue; }
            if (!composites) composites = [NSMutableDictionary dictionary];
            if (![composites objectForKey:column->property]) [composites setObject:[NSMutableDictionary dictionary] forKey:column->property];
            if (!value) continue;
            NSMutableDictionary *level = [composites objectForKey:column->property];
            for (NSUInteger i = 0; i + 1 < column->path.count; i++) {
                NSString *key = [column->path objectAtIndex:i];
                if (![level objectForKey:key]) [level setObject:[NSMutableDictionary dictionary] forKey:key];
                level = [level objectForKey:key];
            }
            [level setObject:value forKey:[column->path lastObject]];
        } else if (column->kind == CDColumnToOne) {
            id value = nil;
            if (sqlite3_column_type(statement, place) != SQLITE_NULL) {
                NSInteger entityID = 0, at = 2;
                CDColumn *kind = [map columnForKey:[column->key stringByAppendingString:@"#ent"]];
                if (kind) for (CDColumn *each in map->columns) {
                    if (!each->property) continue;
                    if (each == kind) { entityID = (NSInteger)sqlite3_column_int64(statement, (int)at); break; }
                    at++;
                }
                value = CDTargetID(store, column->relationship.destinationEntity, sqlite3_column_int64(statement, place), entityID);
            }
            CDObjectSetValue(object, value, column->property, NO);
        }
    }
    for (NSString *name in composites) {
        NSDictionary *value = [composites objectForKey:name];
        CDObjectSetValue(object, value.count ? value : nil, name, NO);
    }
}

/* Loads an SQLite fault's row; NO when the row is gone. */
BOOL CDFireSQLiteFault(NSManagedObject *object, NSError **error) {
    NSManagedObjectID *objectID = object.objectID;
    NSPersistentStore *store = objectID.persistentStore;
    sqlite3 *db = CDStoreDatabase(store);
    if (!object.isFault || objectID.isTemporaryID || !db) return YES;
    CDEntityMap *map = CDMapOf(store, object.entity);
    if (!map) return YES;
    sqlite3_stmt *statement = CDPrepare(db, [CDSelectRows(map) stringByAppendingFormat:@" WHERE Z_PK=? AND Z_ENT=%ld", (long)map->entityID],
                                        @"Could not prepare a fault", error);
    if (!statement) return NO;
    sqlite3_bind_int64(statement, 1, CDPrimaryKey(objectID));
    BOOL found = sqlite3_step(statement) == SQLITE_ROW;
    if (found) {
        CDApplyRow(object, store, statement, map, NO);
        CDSet(object, @"committedValues", [[CDGet(object, @"values") copy] autorelease]);
        CDSet(object, @"fault", [NSNumber numberWithBool:NO]);
    }
    sqlite3_finalize(statement);
    if (!found) return CDReturnError(error, CDError(133000, @"The managed object no longer exists in the store."));
    [object awakeFromFetch];
    return YES;
}

/* A stored row's values by property, and its version; nil when the row is gone. */
static NSDictionary *CDRowOf(NSManagedObject *object, NSNumber **version) {
    NSPersistentStore *store = object.objectID.persistentStore;
    CDEntityMap *map = CDMapOf(store, object.entity);
    sqlite3 *db = CDStoreDatabase(store);
    if (!map || !db) return nil;
    sqlite3_stmt *statement = CDPrepare(db, [CDSelectRows(map) stringByAppendingFormat:@" WHERE Z_PK=? AND Z_ENT=%ld", (long)map->entityID], @"", NULL);
    if (!statement) return nil;
    sqlite3_bind_int64(statement, 1, CDPrimaryKey(object.objectID));
    NSDictionary *row = nil;
    if (sqlite3_step(statement) == SQLITE_ROW) {
        NSManagedObject *reader = [[[NSManagedObject alloc] initWithEntity:object.entity insertIntoManagedObjectContext:nil] autorelease];
        CDSet(reader, @"values", [NSMutableDictionary dictionary]);
        CDApplyRow(reader, store, statement, map, NO);
        row = [[CDGet(reader, @"values") copy] autorelease];
        if (version) *version = [[CDGet(reader, @"version") retain] autorelease];
    }
    sqlite3_finalize(statement);
    return row;
}

/* Gives an object its row's values as they are now, under the changes made to it here. To-many
 * relationships that aren't changed are read again when they are asked for. */
static void CDTakeRow(NSManagedObject *object, NSDictionary *row, NSNumber *version, NSDictionary *changes) {
    NSMutableDictionary *values = [[row mutableCopy] autorelease];
    for (NSString *key in changes) {
        id value = [changes objectForKey:key];
        if (value == [NSNull null]) [values removeObjectForKey:key]; else [values setObject:value forKey:key];
    }
    CDSet(object, @"values", values);
    CDSet(object, @"committedValues", [[row copy] autorelease]);
    CDSet(object, @"changedValues", [[changes mutableCopy] autorelease] ?: [NSMutableDictionary dictionary]);
    CDSet(object, @"version", version);
    CDSet(object, @"fault", [NSNumber numberWithBool:NO]);
}

/* Reads a stored object again, keeping what was changed in it; NO when it isn't in such a store or its row is gone. */
BOOL CDReloadObject(NSManagedObject *object) {
    if (object.objectID.isTemporaryID || !CDStoreDatabase(object.objectID.persistentStore)) return NO;
    NSNumber *version = nil;
    NSDictionary *row = CDRowOf(object, &version);
    if (!row) return NO;
    CDTakeRow(object, row, version, [[object.changedValues copy] autorelease]);
    return YES;
}

/* The objects on the far side of a saved object's to-many relationship. */
id CDLoadSQLiteToMany(NSManagedObject *object, NSRelationshipDescription *relationship) {
    NSManagedObjectID *objectID = object.objectID;
    NSPersistentStore *store = objectID.persistentStore;
    sqlite3 *db = CDStoreDatabase(store);
    if (!db || objectID.isTemporaryID || relationship.isTransient) return nil;
    CDEntityMap *mine = CDMapOf(store, object.entity), *other = CDMapOf(store, relationship.destinationEntity);
    if (!mine || !other) return nil;
    NSString *sql = nil;
    CDJoin *join = [mine->joins objectForKey:relationship.name];
    int keys = 1;
    if (join) {
        /* (which side of the table this entity is on; a relationship to itself has both) */
        BOOL owner = [join->relationship isEqualToString:relationship.name] && [object.entity isKindOfEntity:CDMapOfStore(store) ? ((CDEntityMap *)[CDMapOfStore(store)->byName objectForKey:join->ownerEntity])->entity : nil];
        NSString *here = owner ? join->ownerColumn : join->otherColumn, *there = owner ? join->otherColumn : join->ownerColumn;
        NSString *order = owner ? join->otherOrder : join->ownerOrder;
        sql = [NSString stringWithFormat:@"SELECT d.Z_PK, d.Z_ENT FROM %@ j JOIN %@ d ON d.Z_PK=j.%@ WHERE j.%@=?1", join->table, other->table, there, here];
        if (join->reflexive)
            sql = [NSString stringWithFormat:@"%@ UNION SELECT d.Z_PK, d.Z_ENT FROM %@ j JOIN %@ d ON d.Z_PK=j.%@ WHERE j.%@=?1", sql, join->table, other->table, here, there];
        else sql = [sql stringByAppendingFormat:@" ORDER BY %@", order ? [NSString stringWithFormat:@"j.%@, d.Z_PK", order] : @"d.Z_PK"];
    } else {
        NSRelationshipDescription *inverse = relationship.inverseRelationship;
        NSString *key = inverse ? inverse.name : [NSString stringWithFormat:@"%@>%@", relationship.entity.name, relationship.name];
        CDColumn *column = [other columnForKey:key];
        if (!column) return nil;
        CDColumn *kind = [other columnForKey:[key stringByAppendingString:@"#ent"]], *order = [other columnForKey:[key stringByAppendingString:@"#fok"]];
        sql = [NSString stringWithFormat:@"SELECT Z_PK, Z_ENT FROM %@ WHERE %@=?1", other->table, column->name];
        if (kind) sql = [sql stringByAppendingFormat:@" AND (%@=%ld OR %@ IS NULL)", kind->name, (long)mine->entityID, kind->name];
        sql = [sql stringByAppendingFormat:@" ORDER BY %@", order ? [order->name stringByAppendingString:@", Z_PK"] : @"Z_PK"];
    }
    sqlite3_stmt *statement = CDPrepare(db, sql, @"Could not load a relationship", NULL);
    if (!statement) return nil;
    for (int i = 1; i <= keys; i++) sqlite3_bind_int64(statement, i, CDPrimaryKey(objectID));
    id objects = relationship.isOrdered ? (id)[NSMutableOrderedSet orderedSet] : (id)[NSMutableSet set];
    NSManagedObjectContext *context = object.managedObjectContext;
    while (sqlite3_step(statement) == SQLITE_ROW) {
        NSManagedObject *related = [context objectWithID:CDTargetID(store, relationship.destinationEntity, sqlite3_column_int64(statement, 0),
                                                                    (NSInteger)sqlite3_column_int64(statement, 1))];
        if (related && !related.isDeleted) [objects addObject:related];
    }
    sqlite3_finalize(statement);
    return objects;
}

NSArray *CDStoreFetch(NSManagedObjectContext *context, NSFetchRequest *request, NSError **error) {
    NSPersistentStoreCoordinator *coordinator = context.persistentStoreCoordinator;
    if (!coordinator && context.parentContext) return [context.parentContext executeFetchRequest:request error:error];
    if (!coordinator) { CDReturnError(error, CDError(134080, @"The context has no persistent store coordinator.")); return nil; }
    NSString *entityName = request.entityName;
    NSEntityDescription *entity = [coordinator.managedObjectModel.entitiesByName objectForKey:entityName];
    if (!entity) { CDReturnError(error, CDError(134060, [NSString stringWithFormat:@"No entity named %@ exists in the model.", entityName ?: @"(null)"])); return nil; }
    NSMutableOrderedSet *objects = [NSMutableOrderedSet orderedSet];
    NSMutableArray *kinds = [NSMutableArray arrayWithObject:entity];
    for (NSUInteger i = 0; request.includesSubentities && i < kinds.count; i++)
        [kinds addObjectsFromArray:[(NSEntityDescription *)[kinds objectAtIndex:i] subentities] ?: [NSArray array]];
    NSArray *stores = request.affectedStores ?: coordinator.persistentStores;
    for (NSPersistentStore *store in stores) {
        if (CDIsCustomStore(store)) {
            NSArray *found = CDCustomStoreFetch(context, store, request, entity, error);
            if (!found) return nil;
            [objects addObjectsFromArray:found];
            continue;
        }
        sqlite3 *db = CDStoreDatabase(store);
        if (!db) continue;
        NSPredicate *predicate = CDPredicateForContext(request.predicate, context);
        for (NSEntityDescription *kind in kinds) {
            CDEntityMap *map = CDMapOf(store, kind);
            if (!map || kind.isAbstract) continue;
            sqlite3_stmt *statement = CDPrepare(db, [CDSelectRows(map) stringByAppendingFormat:@" WHERE Z_ENT=%ld ORDER BY Z_PK", (long)map->entityID],
                                                @"Could not prepare a fetch", error);
            if (!statement) return nil;
            while (sqlite3_step(statement) == SQLITE_ROW) {
                NSManagedObject *object = CDRegisterFetchedObject(context, kind, store, (NSInteger)sqlite3_column_int64(statement, 0));
                if (object.isDeleted) continue;
                /* (one with changes stays at the version they were made to) */
                if (!object.isUpdated || object.isFault || request.shouldRefreshRefetchedObjects) {
                    CDApplyRow(object, store, statement, map, NO);
                    CDSet(object, @"fault", [NSNumber numberWithBool:NO]);
                    [object awakeFromFetch];
                }
                if (!predicate || [predicate evaluateWithObject:object]) [objects addObject:object];
            }
            sqlite3_finalize(statement);
        }
    }
    return [objects array];
}

/* MARK: Saving */

static NSManagedObjectID *CDRelatedID(id value) {
    if ([value isKindOfClass:[NSManagedObject class]]) return [value isDeleted] ? nil : [value objectID];
    return [value isKindOfClass:[NSManagedObjectID class]] ? value : nil;
}

static id CDColumnValue(NSPersistentStore *store, NSManagedObject *object, CDColumn *column) {
    id value = CDObjectValue(object, column->property);
    if (column->kind == CDColumnAttribute) {
        for (NSString *key in column->path) value = [value isKindOfClass:[NSDictionary class]] ? [value objectForKey:key] : nil;
        return value;
    }
    NSManagedObjectID *objectID = CDRelatedID(value);
    if (!objectID || objectID.isTemporaryID) return nil;
    if (column->kind == CDColumnToOne) return [NSNumber numberWithLongLong:CDPrimaryKey(objectID)];
    CDEntityMap *map = CDMapOf(store, objectID.entity);
    return map ? [NSNumber numberWithInteger:map->entityID] : nil;
}

/* Writes an object's row: all of a new one, or the changed columns of one that is there. */
static BOOL CDWriteRow(NSPersistentStore *store, NSManagedObject *object, NSSet *changed, NSError **error) {
    sqlite3 *db = CDStoreDatabase(store);
    CDEntityMap *map = CDMapOf(store, object.entity);
    if (!map) return CDReturnError(error, CDError(134020, [NSString stringWithFormat:@"The store has no table for %@.", object.entity.name]));
    NSMutableArray *columns = [NSMutableArray array];
    for (CDColumn *column in map->columns)
        if (column->property && column->kind != CDColumnOrder && (!changed || [changed containsObject:column->property])) [columns addObject:column];
    NSMutableString *sql = nil;
    if (changed) {
        sql = [NSMutableString stringWithFormat:@"UPDATE %@ SET Z_OPT=Z_OPT+1", map->table];
        for (CDColumn *column in columns) [sql appendFormat:@", %@=?", column->name];
        [sql appendString:@" WHERE Z_PK=?"];
    } else {
        sql = [NSMutableString stringWithFormat:@"INSERT INTO %@ (Z_ENT, Z_OPT", map->table];
        for (CDColumn *column in columns) [sql appendFormat:@", %@", column->name];
        [sql appendFormat:@", Z_PK) VALUES (%ld, 1", (long)map->entityID];
        for (NSUInteger i = 0; i < columns.count; i++) [sql appendString:@", ?"];
        [sql appendString:@", ?)"];
    }
    sqlite3_stmt *statement = CDPrepare(db, sql, @"Could not prepare an object save", error);
    if (!statement) return NO;
    int index = 1;
    for (CDColumn *column in columns) {
        id value = CDColumnValue(store, object, column);
        if (column->kind == CDColumnAttribute) CDBindColumn(store, statement, index++, column, value);
        else if (value) sqlite3_bind_int64(statement, index++, [value longLongValue]);
        else sqlite3_bind_null(statement, index++);
    }
    sqlite3_bind_int64(statement, index, CDPrimaryKey(object.objectID));
    if (!CDFinish(db, statement, @"Could not save an object", error)) return NO;
    CDSet(object, @"writtenVersion", [NSNumber numberWithLongLong:changed ? [CDGet(object, @"version") longLongValue] + 1 : 1]); // its version if the save goes through
    return YES;
}

/* Order keys for a list, 1024 apart from 2048: those there are are kept while they ascend. */
static NSArray *CDOrderKeys(NSArray *ids, NSDictionary *existing) {
    NSMutableArray *keys = [NSMutableArray array];
    long long last = 1024;
    for (NSNumber *key in ids) {
        NSNumber *known = [existing objectForKey:key];
        long long value = known && [known longLongValue] > last ? [known longLongValue] : last + 1024;
        [keys addObject:[NSNumber numberWithLongLong:value]];
        last = value;
    }
    return keys;
}

static NSArray *CDRelatedKeys(id value, NSMutableArray *entities, NSPersistentStore *store) {
    NSMutableArray *keys = [NSMutableArray array];
    for (id item in value) {
        NSManagedObjectID *objectID = CDRelatedID(item);
        if (!objectID || objectID.isTemporaryID || objectID.persistentStore != store) continue;
        [keys addObject:[NSNumber numberWithLongLong:CDPrimaryKey(objectID)]];
        [entities addObject:objectID.entity];
    }
    return keys;
}

static BOOL CDRun(sqlite3 *db, NSString *sql, long long a, long long b, long long c, NSError **error) {
    sqlite3_stmt *statement = CDPrepare(db, sql, @"Could not prepare a relationship save", error);
    if (!statement) return NO;
    long long values[3] = { a, b, c };
    for (int i = 0; i < sqlite3_bind_parameter_count(statement) && i < 3; i++) sqlite3_bind_int64(statement, i + 1, values[i]);
    return CDFinish(db, statement, @"Could not save a relationship", error);
}

/* Integers of a query's first two columns. */
static NSDictionary *CDPairs(sqlite3 *db, NSString *sql, long long key) {
    NSMutableDictionary *pairs = [NSMutableDictionary dictionary];
    sqlite3_stmt *statement = CDPrepare(db, sql, @"Could not read a relationship", NULL);
    if (!statement) return pairs;
    sqlite3_bind_int64(statement, 1, key);
    while (sqlite3_step(statement) == SQLITE_ROW)
        [pairs setObject:[NSNumber numberWithLongLong:sqlite3_column_int64(statement, 1)] forKey:[NSNumber numberWithLongLong:sqlite3_column_int64(statement, 0)]];
    sqlite3_finalize(statement);
    return pairs;
}

static BOOL CDWriteToMany(NSPersistentStore *store, NSManagedObject *object, NSSet *changed, NSError **error) {
    sqlite3 *db = CDStoreDatabase(store);
    CDStoreMap *whole = CDMapOfStore(store);
    CDEntityMap *mine = CDMapOf(store, object.entity);
    long long me = CDPrimaryKey(object.objectID);
    for (NSString *name in mine->toMany) {
        if (changed ? ![changed containsObject:name] : ![[CDGet(object, @"values") objectForKey:name] count]) continue;
        NSRelationshipDescription *relationship = [object.entity.relationshipsByName objectForKey:name];
        NSMutableArray *entities = [NSMutableArray array];
        id value = CDObjectValue(object, name);
        NSArray *keys = CDRelatedKeys(value, entities, store);
        CDJoin *join = [mine->joins objectForKey:name];
        if (join) {
            BOOL owner = [join->relationship isEqualToString:name] &&
                [object.entity isKindOfEntity:((CDEntityMap *)[whole->byName objectForKey:join->ownerEntity])->entity];
            NSString *here = owner ? join->ownerColumn : join->otherColumn, *there = owner ? join->otherColumn : join->ownerColumn;
            NSString *order = owner ? join->otherOrder : join->ownerOrder;
            NSDictionary *rows = CDPairs(db, [NSString stringWithFormat:@"SELECT %@, %@ FROM %@ WHERE %@=?", there, order ?: @"0", join->table, here], me);
            NSDictionary *back = join->reflexive ? CDPairs(db, [NSString stringWithFormat:@"SELECT %@, 0 FROM %@ WHERE %@=?", here, join->table, there], me) : nil;
            NSSet *wanted = [NSSet setWithArray:keys];
            for (NSNumber *key in rows)
                if (![wanted containsObject:key] &&
                    !CDRun(db, [NSString stringWithFormat:@"DELETE FROM %@ WHERE %@=? AND %@=?", join->table, here, there], me, [key longLongValue], 0, error)) return NO;
            for (NSNumber *key in back)
                if (![wanted containsObject:key] &&
                    !CDRun(db, [NSString stringWithFormat:@"DELETE FROM %@ WHERE %@=? AND %@=?", join->table, there, here], me, [key longLongValue], 0, error)) return NO;
            NSArray *places = order ? CDOrderKeys(keys, rows) : nil;
            for (NSUInteger i = 0; i < keys.count; i++) {
                NSNumber *key = [keys objectAtIndex:i], *place = [places objectAtIndex:i];
                if (![rows objectForKey:key] && !CDRun(db, [NSString stringWithFormat:@"INSERT OR IGNORE INTO %@ (%@, %@) VALUES (?, ?)", join->table, here, there], me, [key longLongValue], 0, error)) return NO;
                /* (a relationship that is its own inverse has a row for each end) */
                if (join->reflexive && ![back objectForKey:key] &&
                    !CDRun(db, [NSString stringWithFormat:@"INSERT OR IGNORE INTO %@ (%@, %@) VALUES (?, ?)", join->table, there, here], me, [key longLongValue], 0, error)) return NO;
                if (place && ![[rows objectForKey:key] isEqual:place] &&
                    !CDRun(db, [NSString stringWithFormat:@"UPDATE %@ SET %@=? WHERE %@=? AND %@=?", join->table, order, here, there], [place longLongValue], me, [key longLongValue], error)) return NO;
            }
            continue;
        }
        NSRelationshipDescription *inverse = relationship.inverseRelationship;
        CDEntityMap *other = CDMapOf(store, relationship.destinationEntity);
        NSString *key = inverse ? inverse.name : [NSString stringWithFormat:@"%@>%@", relationship.entity.name, name];
        CDColumn *column = [other columnForKey:key], *kind = [other columnForKey:[key stringByAppendingString:@"#ent"]];
        CDColumn *order = [other columnForKey:[key stringByAppendingString:@"#fok"]];
        if (!column) continue;
        NSDictionary *rows = CDPairs(db, [NSString stringWithFormat:@"SELECT Z_PK, %@ FROM %@ WHERE %@=?", order ? order->name : @"0", other->table, column->name], me);
        if (!inverse) {
            NSSet *wanted = [NSSet setWithArray:keys];
            for (NSNumber *each in rows)
                if (![wanted containsObject:each] &&
                    !CDRun(db, [NSString stringWithFormat:@"UPDATE %@ SET %@=NULL WHERE Z_PK=?", other->table, column->name], [each longLongValue], 0, 0, error)) return NO;
        }
        NSArray *places = order ? CDOrderKeys(keys, rows) : nil;
        for (NSUInteger i = 0; i < keys.count; i++) {
            NSNumber *each = [keys objectAtIndex:i], *place = [places objectAtIndex:i];
            if (![rows objectForKey:each] &&
                !CDRun(db, [NSString stringWithFormat:@"UPDATE %@ SET %@=?%@ WHERE Z_PK=?", other->table, column->name,
                            kind ? [NSString stringWithFormat:@", %@=%ld", kind->name, (long)mine->entityID] : @""], me, [each longLongValue], 0, error)) return NO;
            if (place && ![[rows objectForKey:each] isEqual:place] &&
                !CDRun(db, [NSString stringWithFormat:@"UPDATE %@ SET %@=? WHERE Z_PK=?", other->table, order->name], [place longLongValue], [each longLongValue], 0, error)) return NO;
        }
    }
    return YES;
}

/* The files that hold a row's long data, so that they go when the row or the data does. */
static void CDNoteExternal(NSPersistentStore *store, NSManagedObject *object, NSSet *changed, NSMutableArray *files) {
    CDEntityMap *map = CDMapOf(store, object.entity);
    for (CDColumn *column in map->columns) {
        if (!column.isExternal || (changed && ![changed containsObject:column->property])) continue;
        sqlite3_stmt *statement = CDPrepare(CDStoreDatabase(store), [NSString stringWithFormat:@"SELECT %@ FROM %@ WHERE Z_PK=?", column->name, map->table], @"", NULL);
        if (!statement) continue;
        sqlite3_bind_int64(statement, 1, CDPrimaryKey(object.objectID));
        if (sqlite3_step(statement) == SQLITE_ROW) {
            NSString *path = CDExternalPath(CDStorePath(store), sqlite3_column_blob(statement, 0), (NSUInteger)sqlite3_column_bytes(statement, 0));
            if (path) [files addObject:path];
        }
        sqlite3_finalize(statement);
    }
}

static BOOL CDDeleteRow(NSPersistentStore *store, NSManagedObject *object, NSError **error) {
    sqlite3 *db = CDStoreDatabase(store);
    CDEntityMap *map = CDMapOf(store, object.entity);
    long long key = CDPrimaryKey(object.objectID);
    for (CDJoin *join in [map->joins allValues]) {
        BOOL owner = [object.entity isKindOfEntity:((CDEntityMap *)[CDMapOfStore(store)->byName objectForKey:join->ownerEntity])->entity] && [map->joins objectForKey:join->relationship] == join;
        BOOL other = [object.entity isKindOfEntity:((CDEntityMap *)[CDMapOfStore(store)->byName objectForKey:join->otherEntity])->entity] && [map->joins objectForKey:join->inverse] == join;
        if (owner && !CDRun(db, [NSString stringWithFormat:@"DELETE FROM %@ WHERE %@=?", join->table, join->ownerColumn], key, 0, 0, error)) return NO;
        if (other && !CDRun(db, [NSString stringWithFormat:@"DELETE FROM %@ WHERE %@=?", join->table, join->otherColumn], key, 0, 0, error)) return NO;
    }
    return CDRun(db, [NSString stringWithFormat:@"DELETE FROM %@ WHERE Z_PK=?", map->table], key, 0, 0, error);
}

/* Keys are handed out ahead of the save, so an object's id is permanent even when the save fails. */
BOOL CDObtainSQLiteIDs(NSPersistentStore *store, NSArray *objects, NSError **error) {
    sqlite3 *db = CDStoreDatabase(store);
    NSMutableDictionary *byRoot = [NSMutableDictionary dictionary];
    for (NSManagedObject *object in objects) {
        if (!object.objectID.isTemporaryID) continue;
        CDEntityMap *map = CDMapOf(store, object.entity);
        if (!map) return CDReturnError(error, CDError(134020, [NSString stringWithFormat:@"The store has no table for %@.", object.entity.name]));
        NSNumber *root = [NSNumber numberWithInteger:map->root->entityID];
        if (![byRoot objectForKey:root]) [byRoot setObject:[NSMutableArray array] forKey:root];
        [[byRoot objectForKey:root] addObject:object];
    }
    NSMutableSet *contexts = [NSMutableSet set];
    for (NSNumber *root in byRoot) {
        NSArray *waiting = [byRoot objectForKey:root];
        sqlite3_stmt *statement = CDPrepare(db, @"UPDATE Z_PRIMARYKEY SET Z_MAX=Z_MAX+?1 WHERE Z_ENT=?2 RETURNING Z_MAX", @"Could not hand out keys", error);
        if (!statement) return NO;
        sqlite3_bind_int64(statement, 1, (sqlite3_int64)waiting.count);
        sqlite3_bind_int64(statement, 2, [root longLongValue]);
        if (sqlite3_step(statement) != SQLITE_ROW) {
            CDReturnError(error, CDSQLiteError(db, @"Could not hand out keys"));
            sqlite3_finalize(statement);
            return NO;
        }
        long long next = sqlite3_column_int64(statement, 0) - (long long)waiting.count;
        sqlite3_step(statement);
        sqlite3_finalize(statement);
        for (NSManagedObject *object in waiting) {
            CDSet(object, @"objectID", CDMakeObjectID(object.entity, store, (NSInteger)++next, NO));
            if (object.managedObjectContext) [contexts addObject:object.managedObjectContext];
        }
    }
    for (NSManagedObjectContext *context in contexts) CDRekeyRegisteredObjects(context);
    return YES;
}

/* Derived attributes take their values when the object is saved. */
static void CDComputeDerivedAttributes(NSManagedObject *object) {
    for (NSPropertyDescription *property in object.entity.properties) {
        if (![property isKindOfClass:[NSDerivedAttributeDescription class]]) continue;
        NSExpression *expression = [(NSDerivedAttributeDescription *)property derivationExpression];
        if (!expression) continue;
        id value = nil;
        @try { value = [expression expressionValueWithObject:object context:nil]; }
        @catch (NSException *exception) { value = nil; }
        CDObjectSetValue(object, value == [NSNull null] ? nil : value, property.name, !object.isInserted);
    }
}

/* MARK: Uniqueness constraints */

static NSArray *CDConstraintsOf(NSEntityDescription *entity) {
    NSMutableArray *constraints = [NSMutableArray array];
    for (NSEntityDescription *each = entity; each; each = each.superentity)
        for (NSArray *constraint in each.uniquenessConstraints) {
            NSMutableArray *names = [NSMutableArray array];
            for (id key in constraint) [names addObject:[key isKindOfClass:[NSString class]] ? key : [key name]];
            if (names.count) [constraints addObject:[NSArray arrayWithObjects:each, names, nil]];
        }
    return constraints;
}

static NSDictionary *CDSnapshot(NSManagedObject *object) {
    NSMutableDictionary *snapshot = [NSMutableDictionary dictionary];
    for (NSString *name in object.entity.attributesByName) [snapshot setObject:CDObjectValue(object, name) ?: [NSNull null] forKey:name];
    return snapshot;
}

/* What the store has under a constraint's values; nil for values with a missing one, which are never the same. */
static NSManagedObject *CDRowWithValues(NSPersistentStore *store, NSManagedObject *object, NSEntityDescription *entity, NSArray *names, NSSet *leaving) {
    CDEntityMap *map = CDMapOf(store, entity);
    sqlite3 *db = CDStoreDatabase(store);
    NSMutableArray *columns = [NSMutableArray array], *tests = [NSMutableArray array];
    for (NSString *name in names) {
        CDColumn *column = [map columnForKey:name];
        if (!column || !CDColumnValue(store, object, column)) return nil;
        [columns addObject:column];
        [tests addObject:[column->name stringByAppendingString:@"=?"]];
    }
    sqlite3_stmt *statement = CDPrepare(db, [NSString stringWithFormat:@"SELECT Z_PK, Z_ENT FROM %@ WHERE %@ AND Z_PK<>?", map->table, [tests componentsJoinedByString:@" AND "]], @"", NULL);
    if (!statement) return nil;
    int index = 1;
    for (CDColumn *column in columns) {
        id value = CDColumnValue(store, object, column);
        if (column->kind == CDColumnAttribute) CDBindColumn(store, statement, index++, column, value);
        else sqlite3_bind_int64(statement, index++, [value longLongValue]);
    }
    sqlite3_bind_int64(statement, index, object.objectID.isTemporaryID ? 0 : CDPrimaryKey(object.objectID));
    NSManagedObject *found = nil;
    while (!found && sqlite3_step(statement) == SQLITE_ROW) {
        NSManagedObjectID *objectID = CDTargetID(store, entity, sqlite3_column_int64(statement, 0), (NSInteger)sqlite3_column_int64(statement, 1));
        if ([leaving containsObject:objectID]) continue;
        found = [object.managedObjectContext objectWithID:objectID];
        /* (one whose values are being changed to others isn't in the way) */
        BOOL same = YES;
        if (found.isUpdated) for (NSString *name in names) {
            id a = CDObjectValue(found, name), b = CDObjectValue(object, name);
            if (a != b && ![a isEqual:b]) same = NO;
        }
        if (!same) found = nil;
    }
    sqlite3_finalize(statement);
    return found;
}

/* Takes a new object back out of its context, as if it had never been made. */
static void CDWithdraw(NSManagedObjectContext *context, NSManagedObject *object) {
    [[object retain] autorelease];
    [CDGet(context, @"insertedObjects") removeObject:object];
    [CDGet(context, @"updatedObjects") removeObject:object];
    for (NSString *name in [CDGet(context, @"registeredObjects") allKeysForObject:object]) [CDGet(context, @"registeredObjects") removeObjectForKey:name];
    CDSet(object, @"inserted", [NSNumber numberWithBool:NO]);
    CDSet(object, @"updated", [NSNumber numberWithBool:NO]);
    CDSet(object, @"values", [NSMutableDictionary dictionary]);
    CDSet(object, @"committedValues", nil);
    [CDGet(object, @"changedValues") removeAllObjects];
    CDSet(object, @"fault", [NSNumber numberWithBool:YES]);
    CDSet(object, @"context", nil);
}

/* Moves a new object's values and relationships to the one that is there already. */
static void CDAdopt(NSManagedObject *kept, NSManagedObject *object, NSArray *names) {
    for (NSString *name in kept.entity.attributesByName) {
        if ([names containsObject:name]) continue;
        id value = CDObjectValue(object, name), old = CDObjectValue(kept, name);
        if (value != old && ![value isEqual:old]) [kept setValue:value forKey:name];
    }
    for (NSString *name in kept.entity.relationshipsByName) {
        NSRelationshipDescription *relationship = [kept.entity.relationshipsByName objectForKey:name];
        id value = CDObjectValue(object, name);
        if (relationship.isToMany) {
            if (![value count]) continue;
            id both = [[CDObjectValue(kept, name) mutableCopy] autorelease];
            for (id item in value) [both addObject:item];
            [object setValue:relationship.isOrdered ? (id)[NSOrderedSet orderedSet] : (id)[NSSet set] forKey:name];
            [kept setValue:both forKey:name];
        } else if (value) {
            [object setValue:nil forKey:name];
            [kept setValue:value forKey:name];
        }
    }
}

static void CDDropRelationships(NSManagedObject *object) {
    for (NSRelationshipDescription *relationship in [object.entity.relationshipsByName allValues]) {
        id value = CDObjectValue(object, relationship.name);
        if (relationship.isToMany ? [value count] : value != nil)
            [object setValue:relationship.isToMany ? (relationship.isOrdered ? (id)[NSOrderedSet orderedSet] : (id)[NSSet set]) : nil forKey:relationship.name];
    }
}

static id CDPlain(id value) {
    if (!value || value == [NSNull null]) return [NSNull null];
    return [value isKindOfClass:[NSManagedObject class]] ? [value objectID] : value;
}

/* Settles one object whose row is no longer the one its changes were made to, as a policy says. */
void CDResolveVersion(NSManagedObject *object, NSMergePolicyType type, NSDictionary *row, NSUInteger version) {
    NSManagedObjectContext *context = object.managedObjectContext;
    if (!context) return;
    NSDictionary *before = [[[object committedValuesForKeys:nil] copy] autorelease], *changes = [[object.changedValues copy] autorelease];
    NSNumber *newer = [NSNumber numberWithUnsignedInteger:version];
    if (type == NSRollbackMergePolicyType) {
        [CDGet(context, @"updatedObjects") removeObject:object];
        [CDGet(context, @"deletedObjects") removeObject:object];
        CDSet(object, @"deleted", [NSNumber numberWithBool:NO]);
        if (row) CDTakeRow(object, row, newer, nil); else CDWithdraw(context, object);
    } else if (object.isDeleted) {
        CDSet(object, @"version", newer);
    } else if (!row) {
        if (type != NSOverwriteMergePolicyType) { CDWithdraw(context, object); return; }
        [CDGet(context, @"updatedObjects") removeObject:object];
        [CDGet(context, @"insertedObjects") addObject:object];
        CDSet(object, @"inserted", [NSNumber numberWithBool:YES]);
    } else if (type == NSOverwriteMergePolicyType) {
        NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:changes];
        for (NSPropertyDescription *property in object.entity.properties) {
            BOOL toMany = [property isKindOfClass:[NSRelationshipDescription class]] && [(NSRelationshipDescription *)property isToMany];
            if (toMany || property.isTransient || [all objectForKey:property.name]) continue;
            [all setObject:[before objectForKey:property.name] ?: [NSNull null] forKey:property.name];
        }
        CDTakeRow(object, row, newer, all);
    } else {
        NSMutableDictionary *kept = [NSMutableDictionary dictionaryWithDictionary:changes];
        if (type == NSMergeByPropertyStoreTrumpMergePolicyType)
            for (NSString *key in changes)
                if ([object.entity.propertiesByName objectForKey:key] && ![[[object.entity relationshipsByName] objectForKey:key] isToMany] &&
                    ![CDPlain([row objectForKey:key]) isEqual:CDPlain([before objectForKey:key])]) [kept removeObjectForKey:key];
        CDTakeRow(object, row, newer, kept);
    }
}

/* Finds the changed and deleted objects whose rows were changed or deleted by another context or
 * process since they were read: the context's merge policy settles them, or the save fails. */
static BOOL CDSettleVersions(NSManagedObjectContext *context, NSArray *stores, NSError **error) {
    NSMutableArray *conflicts = [NSMutableArray array];
    NSMutableSet *objects = [NSMutableSet setWithSet:context.updatedObjects];
    [objects minusSet:context.insertedObjects];
    [objects unionSet:context.deletedObjects];
    for (NSManagedObject *object in objects) {
        NSPersistentStore *store = object.objectID.persistentStore;
        NSNumber *known = CDGet(object, @"version");
        if (!known || object.objectID.isTemporaryID || object.isFault || ![stores containsObject:store] || CDIsCustomStore(store) || !CDStoreDatabase(store)) continue;
        CDEntityMap *map = CDMapOf(store, object.entity);
        if (!map) continue;
        long long key = CDPrimaryKey(object.objectID);
        long long version = CDNumber(CDStoreDatabase(store), [NSString stringWithFormat:@"SELECT Z_OPT FROM %@ WHERE Z_PK=%lld", map->table, key]);
        if (version == [known longLongValue] || (!version && object.isDeleted)) continue;
        NSDictionary *row = version ? CDRowOf(object, NULL) : nil;
        [conflicts addObject:[[[NSMergeConflict alloc] initWithSource:object newVersion:(NSUInteger)version oldVersion:[known unsignedIntegerValue] cachedSnapshot:row persistedSnapshot:nil] autorelease]];
    }
    if (!conflicts.count) return YES;
    NSMergePolicy *policy = [context.mergePolicy isKindOfClass:[NSMergePolicy class]] ? context.mergePolicy : [NSMergePolicy errorMergePolicy];
    return [policy resolveConflicts:conflicts error:error];
}

/* Settles new and changed objects that have a unique value another has: by the context's merge
 * policy the store's object stays, takes the new one's values, or goes; or the save fails. */
static BOOL CDSettleConstraints(NSManagedObjectContext *context, NSArray *stores, NSError **error) {
    NSMergePolicy *policy = [context.mergePolicy isKindOfClass:[NSMergePolicy class]] ? context.mergePolicy : nil;
    NSMergePolicyType type = policy ? policy.mergeType : NSErrorMergePolicyType;
    NSMutableArray *conflicts = [NSMutableArray array];
    NSMutableSet *leaving = [NSMutableSet set];
    for (NSManagedObject *object in context.deletedObjects) [leaving addObject:object.objectID];
    NSMutableDictionary *seen = [NSMutableDictionary dictionary];
    NSMutableArray *candidates = [NSMutableArray arrayWithArray:[context.updatedObjects allObjects]];
    NSArray *inserted = [[context.insertedObjects allObjects] sortedArrayUsingComparator:^NSComparisonResult(id a, id b) {
        long long x = [CDGet(a, @"insertion") longLongValue], y = [CDGet(b, @"insertion") longLongValue];
        return x < y ? NSOrderedAscending : x > y ? NSOrderedDescending : NSOrderedSame;
    }];
    [candidates addObjectsFromArray:inserted];
    for (NSManagedObject *object in candidates) {
        NSPersistentStore *store = object.objectID.persistentStore;
        if (![stores containsObject:store]) store = [stores firstObject];
        if (!CDStoreDatabase(store) || !object.managedObjectContext) continue;
        for (NSArray *pair in CDConstraintsOf(object.entity)) {
            NSEntityDescription *entity = [pair objectAtIndex:0];
            NSArray *names = [pair objectAtIndex:1];
            if (!object.isInserted && ![[NSSet setWithArray:[object.changedValues allKeys]] intersectsSet:[NSSet setWithArray:names]]) continue;
            NSMutableDictionary *values = [NSMutableDictionary dictionary];
            for (NSString *name in names) {
                id value = CDObjectValue(object, name);
                if ([value isKindOfClass:[NSManagedObject class]]) value = [value objectID];
                if (value) [values setObject:value forKey:name];
            }
            if (values.count < names.count) continue;
            id key = [NSArray arrayWithObjects:entity.name, names, values, nil];
            NSManagedObject *earlier = [seen objectForKey:key];
            NSManagedObject *kept = earlier && earlier != object ? earlier : CDRowWithValues(store, object, entity, names, leaving);
            if (!kept) { [seen setObject:object forKey:key]; continue; }
            if (type == NSErrorMergePolicyType || !object.isInserted) {
                NSMutableArray *objects = [NSMutableArray arrayWithObject:object];
                if (kept == earlier) [objects insertObject:earlier atIndex:0];
                NSMutableArray *snapshots = [NSMutableArray array];
                for (NSUInteger i = 0; i < objects.count; i++) [snapshots addObject:[NSNull null]];
                NSConstraintConflict *conflict = [[[NSConstraintConflict alloc] initWithConstraint:names
                                                                                    databaseObject:kept == earlier ? nil : kept
                                                                                  databaseSnapshot:kept == earlier ? nil : CDSnapshot(kept)
                                                                                conflictingObjects:objects conflictingSnapshots:snapshots] autorelease];
                CDSet(conflict, @"constraintValues", values);
                [conflicts addObject:conflict];
                continue;
            }
            if (type == NSMergeByPropertyObjectTrumpMergePolicyType || (kept == earlier && type == NSOverwriteMergePolicyType)) {
                CDAdopt(kept, object, names);
                CDWithdraw(context, object);
            } else if (type == NSOverwriteMergePolicyType) {
                [leaving addObject:kept.objectID];
                [context deleteObject:kept];
                [seen setObject:object forKey:key];
                continue;
            } else {
                CDDropRelationships(object);
                CDWithdraw(context, object);
            }
            break;
        }
    }
    if (!conflicts.count) return YES;
    if (policy && [policy class] != [NSMergePolicy class] && [policy resolveConstraintConflicts:conflicts error:error]) return YES;
    return CDReturnError(error, [NSError errorWithDomain:NSCocoaErrorDomain code:133021
                                                userInfo:[NSDictionary dictionaryWithObjectsAndKeys:[NSArray arrayWithArray:conflicts], NSPersistentStoreSaveConflictsErrorKey,
                                                          [NSNumber numberWithBool:YES], @"NSExceptionOmitCallstacks", nil]]);
}

/* MARK: */

static NSPersistentStore *CDStoreForObject(NSManagedObject *object, NSArray *stores) {
    NSPersistentStore *assigned = object.objectID.persistentStore;
    if (assigned && [stores containsObject:assigned]) return assigned;
    /* the first store that has a table for the entity */
    for (NSPersistentStore *store in stores)
        if (!store.isReadOnly && (CDIsCustomStore(store) || CDMapOf(store, object.entity))) return store;
    return [stores firstObject];
}

static NSArray *CDPart(NSArray *objects, NSPersistentStore *store, NSArray *stores) {
    NSMutableArray *part = [NSMutableArray array];
    for (NSManagedObject *object in objects) if (CDStoreForObject(object, stores) == store) [part addObject:object];
    return part;
}

/* The objects that relationships without an inverse now lead to, or no longer do: their rows hold
   the key, so they are changed too. Each with the keys of its columns. */
static NSDictionary *CDTouched(NSPersistentStore *store, NSArray *objects, NSArray *inserted, NSArray *deleted) {
    NSMutableDictionary *touched = [NSMutableDictionary dictionary];
    NSMutableSet *skipped = [NSMutableSet setWithArray:inserted];
    [skipped addObjectsFromArray:deleted];
    for (NSManagedObject *object in objects) {
        NSDictionary *changed = object.changedValues;
        for (NSString *name in CDMapOf(store, object.entity)->toMany) {
            NSRelationshipDescription *relationship = [object.entity.relationshipsByName objectForKey:name];
            if (relationship.inverseRelationship || ![changed objectForKey:name]) continue;
            NSMutableSet *ends = [NSMutableSet set], *both = [NSMutableSet set];
            id now = CDObjectValue(object, name), before = [[object committedValuesForKeys:[NSArray arrayWithObject:name]] objectForKey:name];
            for (NSManagedObject *each in now) [ends addObject:each];
            if ([before respondsToSelector:@selector(countByEnumeratingWithState:objects:count:)])
                for (NSManagedObject *each in before) [ends containsObject:each] ? [both addObject:each] : [ends addObject:each];
            [ends minusSet:both];
            [ends minusSet:skipped];
            for (NSManagedObject *each in ends) {
                NSMutableSet *keys = [touched objectForKey:each.objectID];
                if (!keys) [touched setObject:keys = [NSMutableSet set] forKey:each.objectID];
                [keys addObject:[NSString stringWithFormat:@"%@>%@", relationship.entity.name, name]];
            }
        }
    }
    return touched;
}

static BOOL CDSaveSQLite(NSManagedObjectContext *context, NSPersistentStore *store, NSArray *inserted, NSArray *updated, NSArray *deleted, NSError **error) {
    sqlite3 *db = CDStoreDatabase(store);
    if (!db || store.isReadOnly) return CDReturnError(error, CDError(NSPersistentStoreSaveError, @"The selected persistent store cannot be written."));
    if (!CDExec(db, @"BEGIN IMMEDIATE", error)) return NO;
    NSMutableArray *files = [NSMutableArray array];
    BOOL ok = YES;
    NSDictionary *touched = CDTouched(store, [inserted arrayByAddingObjectsFromArray:updated], inserted, deleted);
    /* rows leave first, so that their unique values are free */
    for (NSManagedObject *object in deleted) CDNoteExternal(store, object, nil, files);
    if (ok && CDTracksHistory(store)) ok = CDRecordHistory(store, context, inserted, updated, deleted, touched, error);
    for (NSManagedObject *object in deleted) if (ok) ok = CDDeleteRow(store, object, error);
    for (NSManagedObject *object in updated) if (ok) {
        NSSet *changed = [NSSet setWithArray:[object.changedValues allKeys]];
        CDNoteExternal(store, object, changed, files);
        ok = CDWriteRow(store, object, changed, error);
    }
    for (NSManagedObject *object in inserted) if (ok) ok = CDWriteRow(store, object, nil, error);
    for (NSManagedObject *object in inserted) if (ok) ok = CDWriteToMany(store, object, nil, error);
    for (NSManagedObject *object in updated) if (ok) ok = CDWriteToMany(store, object, [NSSet setWithArray:[object.changedValues allKeys]], error);
    NSSet *written = [NSSet setWithArray:[updated valueForKey:@"objectID"]];
    for (NSManagedObjectID *objectID in touched) {
        if (!ok || [written containsObject:objectID]) continue;
        ok = CDRun(db, [NSString stringWithFormat:@"UPDATE %@ SET Z_OPT=Z_OPT+1 WHERE Z_PK=?", CDMapOf(store, objectID.entity)->table], CDPrimaryKey(objectID), 0, 0, error);
    }
    if (ok) ok = CDExec(db, @"COMMIT", error);
    if (!ok) { CDExec(db, @"ROLLBACK", NULL); return NO; }
    for (NSManagedObject *object in [inserted arrayByAddingObjectsFromArray:updated]) CDSet(object, @"version", CDGet(object, @"writtenVersion"));
    for (NSManagedObjectID *objectID in touched) {
        NSManagedObject *object = [written containsObject:objectID] ? nil : [context objectRegisteredForID:objectID];
        if (object && !object.isFault) CDSet(object, @"version", [NSNumber numberWithLongLong:[CDGet(object, @"version") longLongValue] + 1]);
    }
    for (NSString *path in files) [NSFileManager.defaultManager removeItemAtPath:path error:NULL];
    return YES;
}

BOOL CDStoreSave(NSManagedObjectContext *context, NSError **error) {
    NSPersistentStoreCoordinator *coordinator = context.persistentStoreCoordinator;
    NSArray *stores = coordinator.persistentStores;
    if (!stores.count) return CDReturnError(error, CDError(134080, @"No persistent store is attached to this context."));
    [coordinator lock];
    BOOL ok = YES;
    for (NSManagedObject *object in [[context.insertedObjects allObjects] arrayByAddingObjectsFromArray:[context.updatedObjects allObjects]]) CDComputeDerivedAttributes(object);
    /* (an object deleted after it was changed, or new and changed, is in one list) */
    for (NSPersistentStore *store in stores)
        if (ok && !CDIsCustomStore(store) && CDStoreDatabase(store))
            ok = CDObtainSQLiteIDs(store, CDPart([context.insertedObjects allObjects], store, stores), error);
    if (ok) ok = CDSettleVersions(context, stores, error);
    if (ok) ok = CDSettleConstraints(context, stores, error);
    NSArray *inserted = [context.insertedObjects allObjects], *deleted = [context.deletedObjects allObjects];
    NSMutableSet *changed = [NSMutableSet setWithSet:context.updatedObjects];
    [changed minusSet:context.insertedObjects];
    [changed minusSet:context.deletedObjects];
    NSArray *updated = [changed allObjects];
    NSMutableArray *remote = [NSMutableArray array];
    for (NSPersistentStore *store in stores) {
        if (!ok) break;
        NSArray *a = CDPart(inserted, store, stores), *b = CDPart(updated, store, stores), *c = CDPart(deleted, store, stores);
        if (!a.count && !b.count && !c.count) continue;
        if (CDIsCustomStore(store)) ok = CDCustomStoreSave(context, store, a, b, c, error);
        else {
            ok = CDSaveSQLite(context, store, a, b, c, error);
            if (ok && [[store.options objectForKey:NSPersistentStoreRemoteChangeNotificationPostOptionKey] boolValue]) [remote addObject:store];
        }
    }
    [coordinator unlock];
    if (!ok) return NO;
    NSMutableSet *insertedIDs = [NSMutableSet set], *updatedIDs = [NSMutableSet set], *deletedIDs = [NSMutableSet set];
    for (NSManagedObject *object in inserted) { [insertedIDs addObject:object.objectID]; CDObjectDidPersist(object, CDStoreForObject(object, stores)); }
    for (NSManagedObject *object in updated) { [updatedIDs addObject:object.objectID]; CDObjectDidPersist(object, CDStoreForObject(object, stores)); }
    for (NSManagedObject *object in deleted) { [deletedIDs addObject:object.objectID]; }
    NSDictionary *objectChanges = [NSDictionary dictionaryWithObjectsAndKeys:
                                   [NSSet setWithArray:inserted], NSInsertedObjectsKey,
                                   [NSSet setWithArray:updated], NSUpdatedObjectsKey,
                                   [NSSet setWithArray:deleted], NSDeletedObjectsKey, nil];
    NSDictionary *idChanges = [NSDictionary dictionaryWithObjectsAndKeys:insertedIDs, NSInsertedObjectIDsKey,
                               updatedIDs, NSUpdatedObjectIDsKey, deletedIDs, NSDeletedObjectIDsKey, nil];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSManagedObjectContextDidSaveNotification object:context userInfo:objectChanges];
    [[NSNotificationCenter defaultCenter] postNotificationName:NSManagedObjectContextDidSaveObjectIDsNotification object:context userInfo:idChanges];
    [CDGet(context, @"insertedObjects") removeAllObjects];
    [CDGet(context, @"updatedObjects") removeAllObjects];
    [CDGet(context, @"deletedObjects") removeAllObjects];
    /* what was deleted is no longer the context's; undoing brings its values back */
    for (NSManagedObject *object in deleted) {
        CDSet(object, @"deletionSaved", CDGet(object, @"values") ?: [NSDictionary dictionary]);
        CDSet(object, @"deleted", nil);
        CDWithdraw(context, object);
    }
    CDRekeyRegisteredObjects(context);
    for (NSPersistentStore *store in remote) CDPostRemoteChange(coordinator, store);
    return YES;
}
