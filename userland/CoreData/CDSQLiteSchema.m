/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * What an SQLite store's file is made of: its metadata, the model it was made with, its tables,
 * and the files of its long data; and bringing a store of another model, or one that an earlier
 * Finch laid out its own way, up to date (a lightweight migration).
 */
#import <CommonCrypto/CommonDigest.h>
#import "CDSQLiteStore.h"
#import <zlib.h>

NSString *CDNewUUID(void) { return [[NSUUID UUID] UUIDString]; }

/* MARK: Names in a database */

static NSSet *CDNames(sqlite3 *db, NSString *type) {
    NSMutableSet *names = [NSMutableSet set];
    sqlite3_stmt *statement = CDPrepare(db, [NSString stringWithFormat:@"SELECT name FROM sqlite_master WHERE type='%@'", type], @"", NULL);
    while (statement && sqlite3_step(statement) == SQLITE_ROW) [names addObject:[NSString stringWithUTF8String:(const char *)sqlite3_column_text(statement, 0)]];
    sqlite3_finalize(statement);
    return names;
}

BOOL CDTableExists(sqlite3 *db, NSString *name) { return [CDNames(db, @"table") containsObject:name]; }

static NSSet *CDColumnNames(sqlite3 *db, NSString *table) {
    NSMutableSet *names = [NSMutableSet set];
    sqlite3_stmt *statement = CDPrepare(db, [NSString stringWithFormat:@"PRAGMA table_info(%@)", CDQuote(table)], @"", NULL);
    while (statement && sqlite3_step(statement) == SQLITE_ROW) [names addObject:[NSString stringWithUTF8String:(const char *)sqlite3_column_text(statement, 1)]];
    sqlite3_finalize(statement);
    return names;
}

static NSDictionary *CDEntityIDs(sqlite3 *db) {
    NSMutableDictionary *ids = [NSMutableDictionary dictionary];
    sqlite3_stmt *statement = CDPrepare(db, @"SELECT Z_NAME, Z_ENT FROM Z_PRIMARYKEY WHERE Z_ENT < 16000", @"", NULL);
    if (!statement) return nil;
    while (sqlite3_step(statement) == SQLITE_ROW) {
        const char *name = (const char *)sqlite3_column_text(statement, 0);
        if (name) [ids setObject:[NSNumber numberWithLongLong:sqlite3_column_int64(statement, 1)] forKey:[NSString stringWithUTF8String:name]];
    }
    sqlite3_finalize(statement);
    return ids;
}

/* MARK: Metadata */

NSDictionary *CDReadMetadata(sqlite3 *db) {
    NSDictionary *metadata = nil;
    sqlite3_stmt *statement = CDPrepare(db, @"SELECT Z_PLIST, Z_UUID FROM Z_METADATA LIMIT 1", @"", NULL);
    if (statement && sqlite3_step(statement) == SQLITE_ROW) {
        NSData *data = [NSData dataWithBytes:sqlite3_column_blob(statement, 0) length:(NSUInteger)sqlite3_column_bytes(statement, 0)];
        metadata = data.length ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListImmutable format:NULL error:NULL] : nil;
        const char *uuid = (const char *)sqlite3_column_text(statement, 1);
        /* (the store's name is in a column of its own) */
        if (metadata && uuid && *uuid) {
            NSMutableDictionary *whole = [NSMutableDictionary dictionaryWithDictionary:metadata];
            [whole setObject:[NSString stringWithUTF8String:uuid] forKey:NSStoreUUIDKey];
            metadata = whole;
        }
    }
    sqlite3_finalize(statement);
    return metadata;
}

BOOL CDWriteMetadata(sqlite3 *db, NSDictionary *metadata, NSError **error) {
    NSMutableDictionary *kept = [NSMutableDictionary dictionaryWithDictionary:metadata];
    [kept removeObjectForKey:NSStoreUUIDKey];
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:kept format:NSPropertyListBinaryFormat_v1_0 options:0 error:error];
    if (!data) return NO;
    sqlite3_stmt *statement = CDPrepare(db, @"INSERT OR REPLACE INTO Z_METADATA (Z_VERSION, Z_UUID, Z_PLIST) VALUES (1, ?1, ?2)", @"Could not write the store metadata", error);
    if (!statement) return NO;
    sqlite3_bind_text(statement, 1, [([metadata objectForKey:NSStoreUUIDKey] ?: @"") UTF8String], -1, SQLITE_TRANSIENT);
    sqlite3_bind_blob(statement, 2, [data bytes], (int)[data length], SQLITE_TRANSIENT);
    int result = sqlite3_step(statement);
    sqlite3_finalize(statement);
    return result == SQLITE_DONE ? YES : CDReturnError(error, CDSQLiteError(db, @"Could not write the store metadata"));
}

static NSError *CDNotADatabase(NSString *path) {
    return [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadCorruptFileError
                           userInfo:[NSDictionary dictionaryWithObjectsAndKeys:path, NSFilePathErrorKey, [NSNumber numberWithInt:SQLITE_NOTADB], NSSQLiteErrorDomain, nil]];
}

/* A store in write-ahead mode that was closed has no side files, and SQLite makes them only for
 * who may write; where they can't be made the file is read as one that nobody changes. */
sqlite3 *CDOpenForReading(NSString *path) {
    if (!path || ![[NSFileManager defaultManager] fileExistsAtPath:path]) return NULL;
    NSString *uri = [[[NSURL fileURLWithPath:path] absoluteString] stringByAppendingString:@"?immutable=1"];
    for (int attempt = 0; attempt < 3; attempt++) {
        sqlite3 *db = NULL;
        int flags = attempt == 1 ? SQLITE_OPEN_READWRITE : SQLITE_OPEN_READONLY;
        int result = sqlite3_open_v2(attempt == 2 ? [uri UTF8String] : [path fileSystemRepresentation], &db, flags | SQLITE_OPEN_FULLMUTEX | (attempt == 2 ? SQLITE_OPEN_URI : 0), NULL);
        if (result == SQLITE_OK) result = sqlite3_exec(db, "SELECT COUNT(*) FROM sqlite_master", NULL, NULL, NULL);
        if (result == SQLITE_OK) { sqlite3_exec(db, "PRAGMA query_only=1", NULL, NULL, NULL); return db; }
        sqlite3_close(db);
        if (result != SQLITE_CANTOPEN && result != SQLITE_READONLY && result != SQLITE_BUSY) break;
    }
    return NULL;
}

/* The hashes of all the entities in one: each name with its hash, by name. */
static NSString *CDHashesDigest(NSDictionary *hashes) {
    CC_SHA512_CTX context;
    CC_SHA512_Init(&context);
    for (NSString *name in [[hashes allKeys] sortedArrayUsingSelector:@selector(compare:)]) {
        NSData *text = [name dataUsingEncoding:NSUTF8StringEncoding], *hash = [hashes objectForKey:name];
        CC_SHA512_Update(&context, [text bytes], (CC_LONG)[text length]);
        CC_SHA512_Update(&context, [hash bytes], (CC_LONG)[hash length]);
    }
    unsigned char digest[CC_SHA512_DIGEST_LENGTH];
    CC_SHA512_Final(digest, &context);
    return [[NSData dataWithBytes:digest length:sizeof digest] base64EncodedStringWithOptions:0];
}

NSDictionary *CDModelMetadata(NSManagedObjectModel *model) {
    NSNumber *version = [NSNumber numberWithInt:1526];
    return [NSDictionary dictionaryWithObjectsAndKeys:
            version, @"NSPersistenceFrameworkVersion",
            version, @"NSPersistenceMaximumFrameworkVersion",
            model.versionChecksum ?: @"", @"NSStoreModelVersionChecksumKey",
            model.entityVersionHashesByName ?: [NSDictionary dictionary], @"NSStoreModelVersionHashes",
            CDHashesDigest(model.entityVersionHashesByName), @"NSStoreModelVersionHashesDigest",
            [NSNumber numberWithInt:3], @"NSStoreModelVersionHashesVersion",
            [[model.versionIdentifiers allObjects] sortedArrayUsingSelector:@selector(compare:)] ?: [NSArray array], @"NSStoreModelVersionIdentifiers", nil];
}

/* The model is kept in the store, as an archive packed with deflate. */
BOOL CDWriteCachedModel(sqlite3 *db, NSManagedObjectModel *model, NSError **error) {
    if (!CDExec(db, @"DELETE FROM Z_MODELCACHE", error)) return NO;
    NSData *archive = nil;
    @try { archive = [NSKeyedArchiver archivedDataWithRootObject:model requiringSecureCoding:NO error:NULL]; }
    @catch (NSException *exception) { archive = nil; }
    if (!archive) return YES;
    z_stream stream = { 0 };
    if (deflateInit2(&stream, Z_DEFAULT_COMPRESSION, Z_DEFLATED, -15, 8, Z_DEFAULT_STRATEGY) != Z_OK) return YES;
    NSMutableData *packed = [NSMutableData dataWithLength:deflateBound(&stream, archive.length)];
    stream.next_in = (Bytef *)[archive bytes]; stream.avail_in = (uInt)archive.length;
    stream.next_out = [packed mutableBytes]; stream.avail_out = (uInt)packed.length;
    int result = deflate(&stream, Z_FINISH);
    [packed setLength:stream.total_out];
    deflateEnd(&stream);
    if (result != Z_STREAM_END) return YES;
    sqlite3_stmt *statement = CDPrepare(db, @"INSERT INTO Z_MODELCACHE VALUES (?)", @"Could not keep the model", error);
    if (!statement) return NO;
    sqlite3_bind_blob(statement, 1, [packed bytes], (int)packed.length, SQLITE_TRANSIENT);
    result = sqlite3_step(statement);
    sqlite3_finalize(statement);
    return result == SQLITE_DONE ? YES : CDReturnError(error, CDSQLiteError(db, @"Could not keep the model"));
}

NSManagedObjectModel *CDCachedModel(sqlite3 *db) {
    sqlite3_stmt *statement = CDPrepare(db, @"SELECT Z_CONTENT FROM Z_MODELCACHE LIMIT 1", @"", NULL);
    if (!statement) return nil;
    NSMutableData *archive = nil;
    if (sqlite3_step(statement) == SQLITE_ROW && sqlite3_column_bytes(statement, 0) > 0) {
        z_stream stream = { 0 };
        stream.next_in = (Bytef *)sqlite3_column_blob(statement, 0);
        stream.avail_in = (uInt)sqlite3_column_bytes(statement, 0);
        if (inflateInit2(&stream, -15) == Z_OK) {
            archive = [NSMutableData dataWithLength:stream.avail_in * 8 + 4096];
            int result;
            do {
                if (stream.total_out >= archive.length) [archive increaseLengthBy:archive.length];
                stream.next_out = (Bytef *)[archive mutableBytes] + stream.total_out;
                stream.avail_out = (uInt)(archive.length - stream.total_out);
                result = inflate(&stream, Z_NO_FLUSH);
            } while (result == Z_OK && archive.length < (64u << 20));
            [archive setLength:stream.total_out];
            if (result != Z_STREAM_END) archive = nil;
            inflateEnd(&stream);
        }
    }
    sqlite3_finalize(statement);
    if (!archive) return nil;
    NSKeyedUnarchiver *unarchiver = [[[NSKeyedUnarchiver alloc] initForReadingFromData:archive error:NULL] autorelease];
    unarchiver.requiresSecureCoding = NO;
    id model = nil;
    @try { model = [unarchiver decodeObjectForKey:NSKeyedArchiveRootObjectKey]; }
    @catch (NSException *exception) { model = nil; }
    return [model isKindOfClass:[NSManagedObjectModel class]] ? model : nil;
}

/* MARK: Long data */

/* A column that may keep its data outside starts with a 1 and the data, or a 2 and the name of a
 * file in .NAME_SUPPORT/_EXTERNAL_DATA beside the store. */
static NSString *CDExternalDirectory(NSString *storePath) {
    NSString *name = [[storePath lastPathComponent] stringByDeletingPathExtension];
    return [[storePath stringByDeletingLastPathComponent] stringByAppendingFormat:@"/.%@_SUPPORT/_EXTERNAL_DATA", name];
}

NSString *CDExternalPath(NSString *storePath, const void *bytes, NSUInteger length) {
    if (!storePath || length < 37 || ((const char *)bytes)[0] != 2) return nil;
    NSString *name = [[[NSString alloc] initWithBytes:(const char *)bytes + 1 length:36 encoding:NSUTF8StringEncoding] autorelease];
    NSUUID *uuid = name ? [[[NSUUID alloc] initWithUUIDString:name] autorelease] : nil;
    return uuid ? [CDExternalDirectory(storePath) stringByAppendingPathComponent:name] : nil;
}

NSData *CDReadExternal(NSString *storePath, const void *bytes, NSUInteger length) {
    if (!length) return [NSData data];
    char first = ((const char *)bytes)[0];
    NSString *path = CDExternalPath(storePath, bytes, length);
    if (path) return [NSData dataWithContentsOfFile:path];
    if (first == 1) return [NSData dataWithBytes:(const char *)bytes + 1 length:length - 1];
    return [NSData dataWithBytes:bytes length:length];
}

NSData *CDWriteExternal(NSString *storePath, NSData *data) {
    if (storePath && data.length > 128 * 1024) {
        NSString *name = CDNewUUID(), *directory = CDExternalDirectory(storePath);
        [NSFileManager.defaultManager createDirectoryAtPath:directory withIntermediateDirectories:YES attributes:nil error:NULL];
        if ([data writeToFile:[directory stringByAppendingPathComponent:name] options:NSDataWritingAtomic error:NULL]) {
            NSMutableData *reference = [NSMutableData dataWithBytes:"\2" length:1];
            [reference appendBytes:[name UTF8String] length:37];
            return reference;
        }
    }
    NSMutableData *whole = [NSMutableData dataWithBytes:"\1" length:1];
    [whole appendData:data];
    return whole;
}

/* MARK: Making a store */

static BOOL CDWriteEntities(sqlite3 *db, CDStoreMap *map, NSDictionary *greatest, NSError **error) {
    sqlite3_stmt *statement = CDPrepare(db, @"INSERT OR REPLACE INTO Z_PRIMARYKEY (Z_ENT, Z_NAME, Z_SUPER, Z_MAX) VALUES (?1, ?2, ?3, ?4)", @"Could not prepare the entity index", error);
    if (!statement) return NO;
    BOOL ok = YES;
    for (CDEntityMap *entity in map->entities) {
        CDEntityMap *parent = entity->entity.superentity ? [map->byName objectForKey:entity->entity.superentity.name] : nil;
        sqlite3_bind_int64(statement, 1, entity->entityID);
        sqlite3_bind_text(statement, 2, [entity->entity.name UTF8String], -1, SQLITE_TRANSIENT);
        sqlite3_bind_int64(statement, 3, parent ? parent->entityID : 0);
        sqlite3_bind_int64(statement, 4, [[greatest objectForKey:entity->entity.name] longLongValue]);
        if (sqlite3_step(statement) != SQLITE_DONE) { ok = NO; CDReturnError(error, CDSQLiteError(db, @"Could not record the entity index")); break; }
        sqlite3_reset(statement);
    }
    sqlite3_finalize(statement);
    return ok;
}

BOOL CDMakeSchema(sqlite3 *db, CDStoreMap *map, NSError **error) {
    for (NSString *sql in map.tableStatements) if (!CDExec(db, sql, error)) return NO;
    for (NSString *sql in map.indexStatements) if (!CDExec(db, sql, error)) return NO;
    return YES;
}

static BOOL CDCreateStore(NSPersistentStore *store, sqlite3 *db, NSManagedObjectModel *model, NSError **error) {
    CDStoreMap *map = [CDStoreMap mapForModel:model configuration:store.configurationName ids:nil tables:nil];
    if (!CDExec(db, @"BEGIN IMMEDIATE", error)) return NO;
    NSMutableDictionary *metadata = [NSMutableDictionary dictionaryWithDictionary:CDModelMetadata(model)];
    [metadata setObject:CDNewUUID() forKey:NSStoreUUIDKey];
    [metadata setObject:store.type forKey:NSStoreTypeKey];
    [metadata setObject:@"2" forKey:@"_NSAutoVacuumLevel"];
    BOOL ok = CDMakeSchema(db, map, error) &&
        CDExec(db, @"CREATE TABLE Z_PRIMARYKEY (Z_ENT INTEGER PRIMARY KEY, Z_NAME VARCHAR, Z_SUPER INTEGER, Z_MAX INTEGER)", error) &&
        CDExec(db, @"CREATE TABLE Z_METADATA (Z_VERSION INTEGER PRIMARY KEY, Z_UUID VARCHAR(255), Z_PLIST BLOB)", error) &&
        CDExec(db, @"CREATE TABLE Z_MODELCACHE (Z_CONTENT BLOB)", error) &&
        CDWriteEntities(db, map, nil, error) && CDWriteCachedModel(db, model, error) && CDWriteMetadata(db, metadata, error);
    if (!ok || !CDExec(db, @"COMMIT", error)) { CDExec(db, @"ROLLBACK", NULL); return NO; }
    CDSet(store, @"map", map);
    return YES;
}

/* MARK: Bringing a store up to date */

/* Where an entity's rows are in the store as it was. */
@interface CDSource : NSObject {
@public
    NSString *table;
    NSInteger entityID;      /* 0: all of the table's rows are its */
    CDEntityMap *map;        /* its columns, or for an earlier Finch's store nil: they are named after the properties */
    NSSet *columns;
    long long offset;        /* what is added to its keys */
}
@end
@implementation CDSource
- (void)dealloc { [table release]; [map release]; [columns release]; [super dealloc]; }
@end

/* finch_convert(value, what, name): a value as the new layout keeps it. */
static void CDConvert(sqlite3_context *context, int count, sqlite3_value **values) {
    (void)count;
    sqlite3_value *value = values[0];
    const char *what = (const char *)sqlite3_value_text(values[1]);
    if (sqlite3_value_type(value) == SQLITE_NULL || !what) { sqlite3_result_null(context); return; }
    @autoreleasepool {
        if (!strcmp(what, "uuid") && sqlite3_value_type(value) == SQLITE_TEXT) {
            NSUUID *uuid = [[[NSUUID alloc] initWithUUIDString:[NSString stringWithUTF8String:(const char *)sqlite3_value_text(value)]] autorelease];
            uuid_t bytes;
            [uuid getUUIDBytes:bytes];
            if (uuid) sqlite3_result_blob(context, bytes, sizeof bytes, SQLITE_TRANSIENT);
            else sqlite3_result_null(context);
        } else if (!strcmp(what, "external")) {
            NSMutableData *whole = [NSMutableData dataWithBytes:"\1" length:1];
            [whole appendBytes:sqlite3_value_blob(value) length:(NSUInteger)sqlite3_value_bytes(value)];
            sqlite3_result_blob(context, [whole bytes], (int)whole.length, SQLITE_TRANSIENT);
        } else if (!strcmp(what, "internal")) {
            NSData *data = CDReadExternal([NSString stringWithUTF8String:(const char *)sqlite3_value_text(values[2])], sqlite3_value_blob(value), (NSUInteger)sqlite3_value_bytes(value));
            sqlite3_result_blob(context, [data bytes], (int)data.length, SQLITE_TRANSIENT);
        } else if (!strcmp(what, "composite")) {
            NSData *data = [NSData dataWithBytes:sqlite3_value_blob(value) length:(NSUInteger)sqlite3_value_bytes(value)];
            id item = [NSPropertyListSerialization propertyListWithData:data options:0 format:NULL error:NULL];
            for (NSString *key in [[NSString stringWithUTF8String:(const char *)sqlite3_value_text(values[2])] componentsSeparatedByString:@"."])
                item = [item isKindOfClass:[NSDictionary class]] ? [item objectForKey:key] : nil;
            if ([item isKindOfClass:[NSDate class]]) sqlite3_result_double(context, [item timeIntervalSinceReferenceDate]);
            else if ([item isKindOfClass:[NSNumber class]]) {
                if (CFNumberIsFloatType((CFNumberRef)item)) sqlite3_result_double(context, [item doubleValue]);
                else sqlite3_result_int64(context, [item longLongValue]);
            }
            else if ([item isKindOfClass:[NSData class]]) sqlite3_result_blob(context, [item bytes], (int)[item length], SQLITE_TRANSIENT);
            else if (item) sqlite3_result_text(context, [[item description] UTF8String], -1, SQLITE_TRANSIENT);
            else sqlite3_result_null(context);
        } else sqlite3_result_value(context, value);
    }
}

/* A default value as an SQL literal. */
static NSString *CDDefaultLiteral(NSAttributeDescription *attribute) {
    id value = attribute.defaultValue;
    if (!value) return nil;
    if ([value isKindOfClass:[NSDate class]]) return [NSString stringWithFormat:@"%.17g", [value timeIntervalSinceReferenceDate]];
    if ([value isKindOfClass:[NSNumber class]]) {
        if (attribute.attributeType == NSFloatAttributeType || attribute.attributeType == NSDoubleAttributeType)
            return [NSString stringWithFormat:@"%.17g", [value doubleValue]];
        if (attribute.attributeType == NSDecimalAttributeType) return [value description];
        return [NSString stringWithFormat:@"%lld", [value longLongValue]];
    }
    NSData *data = [value isKindOfClass:[NSData class]] ? value : nil;
    if ([value isKindOfClass:[NSUUID class]]) {
        uuid_t bytes;
        [value getUUIDBytes:bytes];
        data = [NSData dataWithBytes:bytes length:sizeof bytes];
    }
    if (attribute.attributeType == NSTransformableAttributeType && !data)
        data = [NSKeyedArchiver archivedDataWithRootObject:value requiringSecureCoding:NO error:NULL];
    if (data) {
        NSMutableString *hex = [NSMutableString stringWithString:@"X'"];
        if (attribute.attributeType == NSBinaryDataAttributeType && attribute.allowsExternalBinaryDataStorage) [hex appendString:@"01"];
        const unsigned char *bytes = [data bytes];
        for (NSUInteger i = 0; i < data.length; i++) [hex appendFormat:@"%02X", bytes[i]];
        [hex appendString:@"'"];
        return hex;
    }
    NSString *text = [value isKindOfClass:[NSURL class]] ? [value absoluteString] : [value description];
    return [NSString stringWithFormat:@"'%@'", [text stringByReplacingOccurrencesOfString:@"'" withString:@"''"]];
}

static CDColumn *CDOldColumn(CDSource *source, CDColumn *column, NSString **legacyName) {
    NSPropertyDescription *property = column->path ? nil : column->attribute ?: (id)column->relationship;
    NSString *suffix = @"", *name = column->property;
    NSRange mark = [column->key rangeOfString:@"#"];
    if (mark.location != NSNotFound) suffix = [column->key substringFromIndex:mark.location];
    if (!name) return source->map ? [source->map columnForKey:column->key] : nil;
    NSString *old = property.renamingIdentifier ?: name;
    if (source->map) {
        if (column->path) {
            CDColumn *found = [source->map columnForKey:column->key];
            return found;
        }
        return [source->map columnForKey:[old stringByAppendingString:suffix]] ?: [source->map columnForKey:[name stringByAppendingString:suffix]];
    }
    if (suffix.length) return nil;
    for (NSString *each in @[old, name]) {
        NSString *upper = [@"Z" stringByAppendingString:[each uppercaseString]];
        if ([source->columns containsObject:upper]) { *legacyName = upper; break; }
    }
    return nil;
}

static BOOL CDMoveRows(NSPersistentStore *store, sqlite3 *db, CDStoreMap *map, NSDictionary *sources, NSDictionary *offsets, NSError **error) {
    NSString *path = [store.type isEqualToString:NSSQLiteStoreType] ? [store.URL path] : @"";
    NSString *quoted = [NSString stringWithFormat:@"'%@'", [path stringByReplacingOccurrencesOfString:@"'" withString:@"''"]];
    for (CDEntityMap *entity in map->entities) {
        CDSource *source = [sources objectForKey:entity->entity.name];
        if (!source) continue;
        NSString *where = source->entityID ? [NSString stringWithFormat:@" WHERE Z_ENT=%ld", (long)source->entityID] : @"";
        sqlite3_stmt *any = CDPrepare(db, [NSString stringWithFormat:@"SELECT 1 FROM %@%@ LIMIT 1", CDQuote(source->table), where], @"Could not read the old store", error);
        if (!any) return NO;
        BOOL rows = sqlite3_step(any) == SQLITE_ROW;
        sqlite3_finalize(any);
        if (!rows) continue;
        NSMutableArray *names = [NSMutableArray arrayWithObjects:@"Z_PK", @"Z_ENT", @"Z_OPT", nil];
        NSMutableArray *values = [NSMutableArray arrayWithObjects:[NSString stringWithFormat:@"Z_PK+%lld", source->offset], [NSString stringWithFormat:@"%ld", (long)entity->entityID], @"Z_OPT", nil];
        for (CDColumn *column in entity->columns) {
            if (column->kind == CDColumnEntity) continue; /* (looked up below) */
            NSString *legacy = nil, *value = nil;
            CDColumn *old = CDOldColumn(source, column, &legacy);
            NSString *from = old ? CDQuote(old->name) : legacy ? CDQuote(legacy) : nil;
            if (column->kind == CDColumnAttribute) {
                NSAttributeType type = column->attribute.attributeType;
                if (!old && !legacy && column->path && !source->map) {
                    NSString *whole = [@"Z" stringByAppendingString:[column->property uppercaseString]];
                    if ([source->columns containsObject:whole])
                        value = [NSString stringWithFormat:@"finch_convert(%@, 'composite', '%@')", CDQuote(whole), [column->path componentsJoinedByString:@"."]];
                }
                if (from) {
                    if (old && old->attribute.attributeType != type && !(CDColumnAttribute == old->kind && [old->type isEqualToString:column->type]))
                        return CDReturnError(error, CDError(NSInferredMappingModelError, [NSString stringWithFormat:@"The type of %@.%@ changed.", entity->entity.name, column->property]));
                    value = from;
                    if (type == NSUUIDAttributeType) value = [NSString stringWithFormat:@"finch_convert(%@, 'uuid', '')", from];
                    if (column.isExternal && !(old && old.isExternal)) value = [NSString stringWithFormat:@"finch_convert(%@, 'external', '')", from];
                    if (!column.isExternal && old && old.isExternal) value = [NSString stringWithFormat:@"finch_convert(%@, 'internal', %@)", from, quoted];
                    if (old && old->attribute.isOptional && !column->attribute.isOptional && CDDefaultLiteral(column->attribute))
                        value = [NSString stringWithFormat:@"IFNULL(%@, %@)", value, CDDefaultLiteral(column->attribute)];
                }
                if (!value) value = CDDefaultLiteral(column->attribute);
                NSPropertyDescription *property = [entity->entity.propertiesByName objectForKey:column->property];
                if (!value && !property.isOptional && !column->path)
                    return CDReturnError(error, CDError(134110, [NSString stringWithFormat:@"The new required attribute %@.%@ has no default value for existing rows.", entity->entity.name, column->property]));
            } else if (from) {
                value = from;
                if (column->kind == CDColumnToOne) {
                    NSEntityDescription *target = column->relationship.isToMany ? column->relationship.entity : column->relationship.destinationEntity;
                    long long offset = [[offsets objectForKey:target.name] longLongValue];
                    if (offset) value = [NSString stringWithFormat:@"%@+%lld", from, offset];
                }
            }
            if (!value) continue;
            [names addObject:column->name];
            [values addObject:value];
        }
        if (!CDExec(db, [NSString stringWithFormat:@"INSERT INTO %@ (%@) SELECT %@ FROM %@%@", entity->table, [names componentsJoinedByString:@", "],
                         [values componentsJoinedByString:@", "], CDQuote(source->table), where], error)) return NO;
    }
    /* which of a relationship's entities its row is of */
    for (CDEntityMap *entity in map->entities)
        for (CDColumn *column in entity->columns) {
            if (column->kind != CDColumnEntity) continue;
            CDColumn *key = [entity columnForKey:[column->key substringToIndex:[column->key rangeOfString:@"#"].location]];
            NSEntityDescription *target = column->relationship.isToMany ? column->relationship.entity : column->relationship.destinationEntity;
            CDEntityMap *other = [map->byName objectForKey:target.name];
            if (key && other && !CDExec(db, [NSString stringWithFormat:@"UPDATE %@ SET %@=(SELECT o.Z_ENT FROM %@ o WHERE o.Z_PK=%@.%@) WHERE Z_ENT=%ld AND %@ IS NOT NULL",
                                             entity->table, column->name, other->table, entity->table, key->name, (long)entity->entityID, key->name], error)) return NO;
        }
    return YES;
}

/* The rows of the many-to-many tables: from the table there was, or from a relationship that was to one. */
static BOOL CDMoveJoins(sqlite3 *db, CDStoreMap *map, NSDictionary *sources, NSError **error) {
    for (CDJoin *join in map->joins) {
        CDEntityMap *owner = [map->byName objectForKey:join->ownerEntity], *other = [map->byName objectForKey:join->otherEntity];
        for (int side = 0; side < 2; side++) {
            CDEntityMap *mine = side ? other : owner;
            NSString *name = side ? join->inverse : join->relationship;
            NSString *here = side ? join->otherColumn : join->ownerColumn, *there = side ? join->ownerColumn : join->otherColumn;
            NSString *order = side ? join->ownerOrder : join->otherOrder, *back = side ? join->otherOrder : join->ownerOrder;
            CDSource *source = [sources objectForKey:mine->entity.name];
            if (!source || !source->map) continue;
            NSString *old = [(NSRelationshipDescription *)[mine->entity.relationshipsByName objectForKey:name] renamingIdentifier] ?: name;
            CDJoin *was = [source->map->joins objectForKey:old];
            if (was) {
                if (side) continue; /* (the first side has moved them all) */
                BOOL first = [was->relationship isEqualToString:old];
                NSString *oldOrder = first ? was->otherOrder : was->ownerOrder, *oldBack = first ? was->ownerOrder : was->otherOrder;
                NSMutableString *into = [NSMutableString stringWithFormat:@"%@, %@", here, there];
                NSMutableString *from = [NSMutableString stringWithFormat:@"%@, %@", first ? was->ownerColumn : was->otherColumn, first ? was->otherColumn : was->ownerColumn];
                if (order) { [into appendFormat:@", %@", order]; [from appendFormat:@", %@", oldOrder ?: @"1024*(rowid+1)"]; }
                if (back) { [into appendFormat:@", %@", back]; [from appendFormat:@", %@", oldBack ?: @"1024*(rowid+1)"]; }
                if (!CDExec(db, [NSString stringWithFormat:@"INSERT OR IGNORE INTO %@ (%@) SELECT %@ FROM %@", join->table, into, from, CDQuote([@"OLD_" stringByAppendingString:was->table])], error)) return NO;
                continue;
            }
            CDColumn *column = [source->map columnForKey:old];
            if (column && column->kind == CDColumnToOne &&
                !CDExec(db, [NSString stringWithFormat:@"INSERT OR IGNORE INTO %@ (%@, %@) SELECT Z_PK, %@ FROM %@ WHERE Z_ENT=%ld AND %@ IS NOT NULL", join->table, here, there,
                             column->name, CDQuote(source->table), (long)source->entityID, column->name], error)) return NO;
        }
    }
    return YES;
}

/* The name of the entity a source's table was named after. */
static NSString *CDTableOwner(CDSource *source, NSString *name) { return source->map ? source->map->root->entity.name : name; }

/* Remakes the tables for a model, within a transaction, from what the old ones hold. `old` is the
 * layout they have, or nil for that of an earlier Finch: a table for each entity. */
static CDStoreMap *CDRemakeTables(NSPersistentStore *store, sqlite3 *db, NSManagedObjectModel *model, CDStoreMap *old, NSError **error) {
    sqlite3_create_function(db, "finch_convert", 3, SQLITE_UTF8 | SQLITE_DETERMINISTIC, NULL, CDConvert, NULL, NULL);
    NSMutableDictionary *kept = [NSMutableDictionary dictionary];
    NSDictionary *ids = CDEntityIDs(db);
    /* (an entity keeps its number under a new name) */
    for (NSEntityDescription *entity in model.entities) {
        NSNumber *number = [ids objectForKey:entity.name] ?: (entity.renamingIdentifier ? [ids objectForKey:entity.renamingIdentifier] : nil);
        if (number && old) [kept setObject:number forKey:entity.name];
    }
    CDStoreMap *map = [CDStoreMap mapForModel:model configuration:store.configurationName ids:kept tables:nil];
    NSSet *tables = CDNames(db, @"table");
    NSMutableArray *renamed = [NSMutableArray array];
    for (NSString *name in CDNames(db, @"index"))
        if (![name hasPrefix:@"sqlite_"] && ![name hasPrefix:@"ACHANGE"] && ![name hasPrefix:@"ATRANSACTION"] && ![name hasPrefix:@"Z_TRANSACTION"] &&
            !CDExec(db, [@"DROP INDEX " stringByAppendingString:CDQuote(name)], error)) return nil;
    for (NSString *name in tables) {
        if (![name hasPrefix:@"Z"] || [@[@"Z_METADATA", @"Z_PRIMARYKEY", @"Z_MODELCACHE"] containsObject:name]) continue;
        if (!CDExec(db, [NSString stringWithFormat:@"ALTER TABLE %@ RENAME TO %@", CDQuote(name), CDQuote([@"OLD_" stringByAppendingString:name])], error)) return nil;
        [renamed addObject:name];
    }
    NSMutableDictionary *sources = [NSMutableDictionary dictionary], *offsets = [NSMutableDictionary dictionary], *greatest = [NSMutableDictionary dictionary];
    NSMutableDictionary *ends = [NSMutableDictionary dictionary]; /* new table → the greatest key in it, and which old tables are in it */
    for (CDEntityMap *entity in map->entities) {
        CDSource *source = [[[CDSource alloc] init] autorelease];
        for (NSString *name in @[entity->entity.renamingIdentifier ?: entity->entity.name, entity->entity.name]) {
            CDEntityMap *was = old ? [old->byName objectForKey:name] : nil;
            NSString *table = was ? was->table : old ? nil : [@"Z" stringByAppendingString:[name uppercaseString]];
            if (!table || ![renamed containsObject:table]) continue;
            source->table = [[@"OLD_" stringByAppendingString:table] copy];
            source->map = [was retain];
            source->entityID = was ? was->entityID : 0;
            break;
        }
        if (!source->table) continue;
        source->columns = [CDColumnNames(db, source->table) copy];
        NSMutableDictionary *end = [ends objectForKey:entity->table];
        if (!end) { end = [NSMutableDictionary dictionary]; [ends setObject:end forKey:entity->table]; }
        NSNumber *shared = [end objectForKey:source->table];
        if (!shared) {
            long long most = 0;
            sqlite3_stmt *statement = CDPrepare(db, [NSString stringWithFormat:@"SELECT IFNULL(MAX(Z_PK), 0) FROM %@", CDQuote(source->table)], @"Could not read the old store", error);
            if (!statement) return nil;
            if (sqlite3_step(statement) == SQLITE_ROW) most = sqlite3_column_int64(statement, 0);
            sqlite3_finalize(statement);
            /* (a table's greatest key ever is kept too, so that none is used again) */
            NSString *root = CDTableOwner(source, entity->entity.name);
            statement = CDPrepare(db, [NSString stringWithFormat:@"SELECT Z_MAX FROM Z_PRIMARYKEY WHERE Z_NAME='%@'", [root stringByReplacingOccurrencesOfString:@"'" withString:@"''"]], @"", NULL);
            if (statement && sqlite3_step(statement) == SQLITE_ROW) most = MAX(most, sqlite3_column_int64(statement, 0));
            sqlite3_finalize(statement);
            long long before = [[end objectForKey:@"end"] longLongValue];
            shared = [NSNumber numberWithLongLong:before];
            [end setObject:shared forKey:source->table];
            [end setObject:[NSNumber numberWithLongLong:before + most] forKey:@"end"];
        }
        source->offset = [shared longLongValue];
        [sources setObject:source forKey:entity->entity.name];
        [offsets setObject:shared forKey:entity->entity.name];
    }
    for (CDEntityMap *entity in map->entities)
        if (entity->root == entity) [greatest setObject:[[ends objectForKey:entity->table] objectForKey:@"end"] ?: [NSNumber numberWithInt:0] forKey:entity->entity.name];
    for (NSString *sql in map.tableStatements) if (!CDExec(db, sql, error)) return nil;
    if (!CDMoveRows(store, db, map, sources, offsets, error) || !CDMoveJoins(db, map, sources, error)) return nil;
    for (NSString *name in renamed) if (!CDExec(db, [@"DROP TABLE " stringByAppendingString:CDQuote([@"OLD_" stringByAppendingString:name])], error)) return nil;
    for (NSString *sql in map.indexStatements) if (!CDExec(db, sql, error)) return nil;
    if (!CDExec(db, @"DELETE FROM Z_PRIMARYKEY WHERE Z_ENT < 16000", error) || !CDWriteEntities(db, map, greatest, error)) return nil;
    if (!CDExec(db, @"CREATE TABLE IF NOT EXISTS Z_MODELCACHE (Z_CONTENT BLOB)", error) || !CDWriteCachedModel(db, model, error)) return nil;
    if (old) CDRemapHistory(db, old, map);
    return map;
}

static BOOL CDHasLayout(sqlite3 *db, CDStoreMap *map) {
    NSSet *tables = CDNames(db, @"table");
    NSMutableDictionary *columns = [NSMutableDictionary dictionary];
    for (CDEntityMap *entity in map->entities) {
        if (![tables containsObject:entity->table]) return NO;
        NSSet *names = [columns objectForKey:entity->table];
        if (!names) { names = CDColumnNames(db, entity->table); [columns setObject:names forKey:entity->table]; }
        for (CDColumn *column in entity->columns) if (![names containsObject:column->name]) return NO;
    }
    for (CDJoin *join in map->joins) if (![tables containsObject:join->table]) return NO;
    return YES;
}

static BOOL CDOpenSchema(NSPersistentStore *store, sqlite3 **database, NSManagedObjectModel *model, NSError **error) {
    sqlite3 *db = *database;
    NSDictionary *options = store.options, *metadata = CDReadMetadata(db);
    if (!metadata) return CDReturnError(error, CDError(134100, @"The Core Data store metadata is unreadable."));
    NSDictionary *ids = CDEntityIDs(db);
    if (!ids) return CDReturnError(error, CDSQLiteError(db, @"The store has no Core Data entity index"));
    NSSet *tables = CDNames(db, @"table");
    BOOL ours = ![tables containsObject:@"Z_MODELCACHE"]; /* an earlier Finch's layout */
    BOOL compatible = [model isConfiguration:store.configurationName compatibleWithStoreMetadata:metadata];
    CDStoreMap *map = [CDStoreMap mapForModel:model configuration:store.configurationName ids:ids tables:tables];
    if (compatible && !ours && CDHasLayout(db, map)) {
        CDSet(store, @"map", map);
        CDSet(store, @"metadata", metadata);
        return YES;
    }
    BOOL allowed = [[options objectForKey:NSMigratePersistentStoresAutomaticallyOption] boolValue] && [[options objectForKey:NSInferMappingModelAutomaticallyOption] boolValue];
    if (!compatible && (!allowed || store.isReadOnly)) {
        NSDictionary *info = [NSDictionary dictionaryWithObjectsAndKeys:
            @"The model used to open the store is incompatible with the one used to create the store", @"reason",
            metadata, @"metadata",
            @"The managed object model version used to open the persistent store is incompatible with the one that was used to create the persistent store.", NSLocalizedDescriptionKey, nil];
        return CDReturnError(error, [NSError errorWithDomain:NSCocoaErrorDomain code:134100 userInfo:info]);
    }
    CDStoreMap *old = nil;
    if (!ours) {
        NSManagedObjectModel *was = compatible ? model : CDCachedModel(db);
        if (!was) return CDReturnError(error, CDError(NSMigrationMissingSourceModelError, @"Can't find the model the store was made with."));
        old = [CDStoreMap mapForModel:was configuration:store.configurationName ids:ids tables:tables];
        if (!CDHasLayout(db, old)) return CDReturnError(error, CDError(134110, @"The store's tables do not match the model it was made with."));
    }
    if (store.isReadOnly) {
        /* one that can't be changed is brought up to date in memory */
        sqlite3 *copy = NULL;
        if (sqlite3_open_v2(":memory:", &copy, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, NULL) != SQLITE_OK) { sqlite3_close(copy); return CDReturnError(error, CDSQLiteError(db, @"Could not copy the store")); }
        sqlite3_backup *backup = sqlite3_backup_init(copy, "main", db, "main");
        int result = backup ? sqlite3_backup_step(backup, -1) : SQLITE_ERROR;
        if (backup) sqlite3_backup_finish(backup);
        if (result != SQLITE_DONE) { sqlite3_close(copy); return CDReturnError(error, CDSQLiteError(db, @"Could not copy the store")); }
        sqlite3_close(db);
        db = *database = copy;
    }
    if (!CDExec(db, @"BEGIN IMMEDIATE", error)) return NO;
    NSMutableDictionary *upgraded = [NSMutableDictionary dictionaryWithDictionary:metadata];
    [upgraded addEntriesFromDictionary:CDModelMetadata(model)];
    map = CDRemakeTables(store, db, model, old, error);
    if (!map || !CDWriteMetadata(db, upgraded, error) || !CDExec(db, @"COMMIT", error)) {
        CDExec(db, @"ROLLBACK", NULL);
        return NO;
    }
    CDSet(store, @"map", map);
    CDSet(store, @"metadata", CDReadMetadata(db));
    return YES;
}

void CDCloseStore(NSPersistentStore *store) {
    CDUnwatchStore(store);
    sqlite3 *db = CDStoreDatabase(store);
    if (!db) return;
    sqlite3_close(db);
    CDSet(store, @"database", nil);
}

static BOOL CDReplaceError(sqlite3 *db, int code, NSError **error) {
    NSString *message = [NSString stringWithUTF8String:db ? sqlite3_errmsg(db) : sqlite3_errstr(code)];
    return CDReturnError(error, [NSError errorWithDomain:NSSQLiteErrorDomain code:code userInfo:[NSDictionary dictionaryWithObject:message forKey:NSLocalizedDescriptionKey]]);
}

/* What a store has, in place of what another has, whoever has either of them open: SQLite copies
   it, with what is only in the store's log, and the files of its external data come with it. */
BOOL CDReplaceSQLite(NSString *from, NSString *to, NSError **error) {
    NSFileManager *files = NSFileManager.defaultManager;
    sqlite3 *source = NULL, *copy = NULL;
    int code = sqlite3_open_v2([from fileSystemRepresentation], &source, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, NULL);
    if (code == SQLITE_CANTOPEN && [files fileExistsAtPath:from]) {
        sqlite3_close(source);
        source = CDOpenForReading(from);
        code = source ? SQLITE_OK : code;
    }
    if (code == SQLITE_OK) code = sqlite3_open_v2([to fileSystemRepresentation], &copy, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, NULL);
    if (code != SQLITE_OK) {
        CDReplaceError(copy ?: source, code, error);
        sqlite3_close(copy);
        sqlite3_close(source);
        return NO;
    }
    sqlite3_busy_timeout(source, 5000);
    sqlite3_busy_timeout(copy, 5000);
    sqlite3_backup *backup = sqlite3_backup_init(copy, "main", source, "main");
    if (backup) {
        do code = sqlite3_backup_step(backup, -1); while ((code == SQLITE_BUSY || code == SQLITE_LOCKED) && sqlite3_sleep(20));
        code = sqlite3_backup_finish(backup);
    } else code = sqlite3_errcode(copy);
    BOOL ok = code == SQLITE_OK || CDReplaceError(copy, code, error);
    if (ok) CDExec(copy, @"PRAGMA journal_mode=WAL", NULL);
    sqlite3_close(copy);
    sqlite3_close(source);
    if (!ok) return NO;
    NSString *old = CDExternalDirectory(from), *new = CDExternalDirectory(to);
    [files removeItemAtPath:new error:NULL];
    if (![files fileExistsAtPath:old]) return YES;
    return [files createDirectoryAtPath:[new stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:error] &&
        [files copyItemAtPath:old toPath:new error:error];
}

/* Nothing is left in the store, whoever has it open. The file stays, as on macOS. */
BOOL CDDestroySQLite(NSString *path, NSError **error) {
    NSFileManager *files = NSFileManager.defaultManager;
    if (![files fileExistsAtPath:path]) return YES;
    sqlite3 *db = NULL;
    int code = sqlite3_open_v2([path fileSystemRepresentation], &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, NULL);
    if (code == SQLITE_OK) {
        sqlite3_busy_timeout(db, 5000);
        sqlite3_db_config(db, SQLITE_DBCONFIG_RESET_DATABASE, 1, 0);
        code = sqlite3_exec(db, "VACUUM", NULL, NULL, NULL);
        sqlite3_db_config(db, SQLITE_DBCONFIG_RESET_DATABASE, 0, 0);
        sqlite3_wal_checkpoint_v2(db, NULL, SQLITE_CHECKPOINT_TRUNCATE, NULL, NULL);
    }
    BOOL ok = code == SQLITE_OK || CDReplaceError(db, code, error);
    sqlite3_close(db);
    if (ok) [files removeItemAtPath:[CDExternalDirectory(path) stringByDeletingLastPathComponent] error:NULL];
    return ok;
}

BOOL CDOpenStore(NSPersistentStore *store, NSManagedObjectModel *model, NSError **error) {
    NSString *type = store.type;
    if (![type isEqualToString:NSSQLiteStoreType] && ![type isEqualToString:NSInMemoryStoreType])
        return CDReturnError(error, CDError(134000, [NSString stringWithFormat:@"Store type %@ is not supported", type]));
    NSDictionary *options = store.options;
    for (NSString *key in @[@"NSPersistentStoreStagedMigrationManagerOptionKey", @"NSPersistentStoreDeferredLightweightMigrationOptionKey", @"NSCoreDataCoreSpotlightExporter",
                            @"NSExternalRecordsDirectoryOption", @"NSPersistentStoreUbiquitousContentNameKey", @"NSPersistentStoreUbiquitousContentURLKey",
                            @"NSPersistentStoreUbiquitousContainerIdentifierKey", @"NSSQLitePragmasOption", @"NSSQLiteAnalyzeOption", @"NSSQLiteManualVacuumOption",
                            @"NSPersistentStoreFileProtectionKey"])
        if ([options objectForKey:key]) return CDReturnError(error, CDError(134000, [NSString stringWithFormat:@"Store option %@ is not supported.", key]));
    sqlite3 *db = NULL;
    BOOL memory = [type isEqualToString:NSInMemoryStoreType];
    if (memory) {
        if (sqlite3_open_v2(":memory:", &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE | SQLITE_OPEN_FULLMUTEX, NULL) != SQLITE_OK) {
            NSError *failure = CDSQLiteError(db, @"Could not open the in-memory store");
            sqlite3_close(db);
            return CDReturnError(error, failure);
        }
    } else {
        NSURL *url = store.URL;
        if (!url || !url.isFileURL) return CDReturnError(error, CDError(134100, @"A SQLite store needs a file URL"));
        NSString *path = [url path];
        if (![path hasPrefix:@"/dev/null"] &&
            ![NSFileManager.defaultManager createDirectoryAtPath:[path stringByDeletingLastPathComponent] withIntermediateDirectories:YES attributes:nil error:error]) return NO;
        /* (a store at /dev/null is one in memory) */
        int flags = SQLITE_OPEN_READWRITE | SQLITE_OPEN_CREATE;
        if (store.isReadOnly && ![path isEqualToString:@"/dev/null"]) {
            if (!(db = CDOpenForReading(path))) return CDReturnError(error, [[NSFileManager defaultManager] fileExistsAtPath:path] ? CDNotADatabase(path) :
                [NSError errorWithDomain:NSCocoaErrorDomain code:NSFileReadNoSuchFileError userInfo:[NSDictionary dictionaryWithObject:@"File does not exist" forKey:@"reason"]]);
        } else if (sqlite3_open_v2([path isEqualToString:@"/dev/null"] ? ":memory:" : [path fileSystemRepresentation], &db, flags | SQLITE_OPEN_FULLMUTEX, NULL) != SQLITE_OK) {
            NSError *failure = CDSQLiteError(db, @"Could not open the SQLite store");
            sqlite3_close(db);
            return CDReturnError(error, failure);
        }
    }
    NSNumber *timeout = [options objectForKey:NSPersistentStoreTimeoutOption];
    sqlite3_busy_timeout(db, timeout ? (int)([timeout doubleValue] * 1000) : 5000);
    BOOL ok = YES;
    if (sqlite3_exec(db, "SELECT COUNT(*) FROM sqlite_master", NULL, NULL, NULL) == SQLITE_NOTADB) {
        sqlite3_close(db);
        return CDReturnError(error, CDNotADatabase([store.URL path]));
    }
    if (!CDTableExists(db, @"Z_METADATA")) {
        if (store.isReadOnly) ok = CDReturnError(error, CDError(134100, @"The store is read-only and has no Core Data metadata."));
        else if (CDTableExists(db, @"sqlite_sequence") || CDTableExists(db, @"Z_PRIMARYKEY"))
            ok = CDReturnError(error, CDError(134100, @"The database is not a supported Core Data SQLite store."));
        else {
            if (!memory) { CDExec(db, @"PRAGMA auto_vacuum=2", NULL); CDExec(db, @"PRAGMA journal_mode=WAL", NULL); }
            ok = CDCreateStore(store, db, model, error);
            if (ok) CDSet(store, @"metadata", CDReadMetadata(db));
        }
    } else ok = CDOpenSchema(store, &db, model, error);
    if (ok) {
        CDSet(store, @"database", [NSValue valueWithPointer:db]);
        ok = CDPrepareHistory(store, db, CDMapOfStore(store), error);
    }
    if (!ok) {
        sqlite3_close(db);
        CDSet(store, @"database", nil);
        return NO;
    }
    store.identifier = [store.metadata objectForKey:NSStoreUUIDKey] ?: store.identifier;
    if (!memory && !store.isReadOnly && ![store.URL.path isEqualToString:@"/dev/null"]) {
        for (NSEntityDescription *entity in model.entities)
            for (NSAttributeDescription *attribute in entity.attributesByName.allValues)
                if (attribute.allowsExternalBinaryDataStorage) {
                    [NSFileManager.defaultManager createDirectoryAtPath:CDExternalDirectory(store.URL.path) withIntermediateDirectories:YES attributes:nil error:NULL];
                    return YES;
                }
    }
    return YES;
}
