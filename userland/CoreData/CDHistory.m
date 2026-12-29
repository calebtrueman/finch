/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Persistent history: a store that keeps it has a row for each save (who saved, when and from
 * where) and one for each object the save inserted, changed or deleted, with a bit for each
 * changed column and the values that a deleted object's model says to keep. Also the notice that
 * a store has changed.
 */
#import "CDSQLiteStore.h"
#import <CommonCrypto/CommonDigest.h>
#import <notify.h>
#import <objc/runtime.h>

enum { CDChangeEntity = 16001, CDTransactionEntity = 16002, CDStringEntity = 16003 };

@interface _NSPersistentHistoryToken : NSPersistentHistoryToken
@end

static NSPersistentHistoryToken *CDMakeToken(NSDictionary *numbers) {
    NSPersistentHistoryToken *token = [[[_NSPersistentHistoryToken alloc] init] autorelease];
    CDSet(token, @"numbers", [[numbers copy] autorelease]);
    return token;
}

@implementation _NSPersistentHistoryToken
- (instancetype)initWithCoder:(NSCoder *)coder {
    if ((self = [super initWithCoder:coder])) {
        NSSet *classes = [NSSet setWithObjects:[NSDictionary class], [NSString class], [NSNumber class], nil];
        CDSet(self, @"numbers", [coder decodeObjectOfClasses:classes forKey:@"NSPersistentHistoryTokenDictionary"] ?: [NSDictionary dictionary]);
    }
    return self;
}
- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeObject:CDGet(self, @"numbers") forKey:@"NSPersistentHistoryTokenDictionary"]; }
- (BOOL)isEqual:(id)other {
    return other == self || ([other isKindOfClass:[NSPersistentHistoryToken class]] && [CDGet(self, @"numbers") isEqual:CDGet(other, @"numbers")]);
}
- (NSUInteger)hash { return [CDGet(self, @"numbers") hash]; }
- (NSString *)description { return [NSString stringWithFormat:@"<NSPersistentHistoryToken - %@>", CDGet(self, @"numbers")]; }
@end

BOOL CDTracksHistory(NSPersistentStore *store) {
    id option = [store.options objectForKey:NSPersistentHistoryTrackingKey];
    return option && (![option respondsToSelector:@selector(boolValue)] || [option boolValue]);
}

long long CDNumber(sqlite3 *db, NSString *sql) {
    sqlite3_stmt *statement = CDPrepare(db, sql, @"", NULL);
    long long number = statement && sqlite3_step(statement) == SQLITE_ROW ? sqlite3_column_int64(statement, 0) : 0;
    sqlite3_finalize(statement);
    return number;
}

static BOOL CDHasColumn(sqlite3 *db, NSString *table, NSString *column) {
    return CDNumber(db, [NSString stringWithFormat:@"SELECT COUNT(*) FROM pragma_table_info('%@') WHERE name='%@'", table, column]) > 0;
}

/* Makes the tables history is kept in, when the store is to keep it. */
BOOL CDPrepareHistory(NSPersistentStore *store, sqlite3 *db, CDStoreMap *map, NSError **error) {
    if (!CDTracksHistory(store) || store.isReadOnly) return YES;
    if (!CDTableExists(db, @"ATRANSACTION")) {
        for (NSString *sql in @[
            @"CREATE TABLE ACHANGE ( Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, ZCHANGETYPE INTEGER, ZENTITY INTEGER, ZENTITYPK INTEGER, ZTRANSACTIONID INTEGER, ZCOLUMNS BLOB )",
            @"CREATE TABLE ATRANSACTION ( Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, ZAUTHORTS INTEGER, ZBUNDLEIDTS INTEGER, ZCONTEXTNAMETS INTEGER, ZPROCESSIDTS INTEGER, ZTIMESTAMP FLOAT, ZAUTHOR VARCHAR, ZBUNDLEID VARCHAR, ZCONTEXTNAME VARCHAR, ZPROCESSID VARCHAR, ZQUERYGEN BLOB )",
            @"CREATE TABLE ATRANSACTIONSTRING ( Z_PK INTEGER PRIMARY KEY, Z_ENT INTEGER, Z_OPT INTEGER, ZNAME VARCHAR )",
            @"CREATE INDEX ACHANGE_ZTRANSACTIONID_INDEX ON ACHANGE (ZTRANSACTIONID)",
            @"CREATE INDEX ATRANSACTION_ZAUTHORTS_INDEX ON ATRANSACTION (ZAUTHORTS)",
            @"CREATE INDEX ATRANSACTION_ZBUNDLEIDTS_INDEX ON ATRANSACTION (ZBUNDLEIDTS)",
            @"CREATE INDEX ATRANSACTION_ZCONTEXTNAMETS_INDEX ON ATRANSACTION (ZCONTEXTNAMETS)",
            @"CREATE INDEX ATRANSACTION_ZPROCESSIDTS_INDEX ON ATRANSACTION (ZPROCESSIDTS)",
            @"CREATE INDEX Z_TRANSACTION_TransactionAuthorIndex ON ATRANSACTION (ZAUTHOR COLLATE BINARY ASC)",
            @"CREATE INDEX Z_TRANSACTION_TransactionTimestampIndex ON ATRANSACTION (ZTIMESTAMP COLLATE BINARY ASC)",
            @"CREATE UNIQUE INDEX Z_TRANSACTIONSTRING_UNIQUE_NAME ON ATRANSACTIONSTRING (ZNAME COLLATE BINARY ASC)",
            @"INSERT OR IGNORE INTO Z_PRIMARYKEY (Z_ENT, Z_NAME, Z_SUPER, Z_MAX) VALUES (16001, 'CHANGE', 0, 0), (16002, 'TRANSACTION', 0, 0), (16003, 'TRANSACTIONSTRING', 0, 0)"])
            if (!CDExec(db, sql, error)) return NO;
    }
    for (NSUInteger i = 0; i < map.tombstoneCount; i++) {
        NSString *column = [NSString stringWithFormat:@"ZTOMBSTONE%lu", (unsigned long)i];
        if (!CDHasColumn(db, @"ACHANGE", column) && !CDExec(db, [NSString stringWithFormat:@"ALTER TABLE ACHANGE ADD COLUMN %@ BLOB", column], error)) return NO;
    }
    return YES;
}

/* MARK: Recording */

static long long CDNextKey(sqlite3 *db, int entity) {
    CDExec(db, [NSString stringWithFormat:@"UPDATE Z_PRIMARYKEY SET Z_MAX=Z_MAX+1 WHERE Z_ENT=%d", entity], NULL);
    return CDNumber(db, [NSString stringWithFormat:@"SELECT Z_MAX FROM Z_PRIMARYKEY WHERE Z_ENT=%d", entity]);
}

/* The number of a string: each is kept once. */
static long long CDStringKey(sqlite3 *db, NSString *string) {
    if (!string) return 0;
    long long key = 0;
    sqlite3_stmt *statement = CDPrepare(db, @"SELECT Z_PK FROM ATRANSACTIONSTRING WHERE ZNAME=?", @"", NULL);
    if (!statement) return 0;
    sqlite3_bind_text(statement, 1, [string UTF8String], -1, SQLITE_TRANSIENT);
    if (sqlite3_step(statement) == SQLITE_ROW) key = sqlite3_column_int64(statement, 0);
    sqlite3_finalize(statement);
    if (key) return key;
    key = CDNextKey(db, CDStringEntity);
    statement = CDPrepare(db, @"INSERT INTO ATRANSACTIONSTRING (Z_PK, Z_ENT, ZNAME) VALUES (?, 16003, ?)", @"", NULL);
    if (!statement) return 0;
    sqlite3_bind_int64(statement, 1, key);
    sqlite3_bind_text(statement, 2, [string UTF8String], -1, SQLITE_TRANSIENT);
    sqlite3_step(statement);
    sqlite3_finalize(statement);
    return key;
}

BOOL CDRecordHistory(NSPersistentStore *store, NSManagedObjectContext *context, NSArray *inserted, NSArray *updated, NSArray *deleted, NSDictionary *touched, NSError **error) {
    sqlite3 *db = CDStoreDatabase(store);
    CDStoreMap *map = CDMapOfStore(store);
    NSString *process = [[NSProcessInfo processInfo] processName], *bundle = [[NSBundle mainBundle] bundleIdentifier] ?: process;
    long long strings[4] = { CDStringKey(db, context.transactionAuthor), CDStringKey(db, bundle), CDStringKey(db, context.name), CDStringKey(db, process) };
    long long number = CDNextKey(db, CDTransactionEntity);
    sqlite3_stmt *statement = CDPrepare(db, @"INSERT INTO ATRANSACTION (Z_PK, Z_ENT, ZAUTHORTS, ZBUNDLEIDTS, ZCONTEXTNAMETS, ZPROCESSIDTS, ZTIMESTAMP) VALUES (?, 16002, ?, ?, ?, ?, ?)",
                                        @"Could not record a transaction", error);
    if (!statement) return NO;
    sqlite3_bind_int64(statement, 1, number);
    for (int i = 0; i < 4; i++) if (strings[i]) sqlite3_bind_int64(statement, i + 2, strings[i]);
    sqlite3_bind_double(statement, 6, [NSDate timeIntervalSinceReferenceDate]);
    int result = sqlite3_step(statement);
    sqlite3_finalize(statement);
    if (result != SQLITE_DONE) return CDReturnError(error, CDSQLiteError(db, @"Could not record a transaction"));

    NSUInteger tombstones = map.tombstoneCount;
    NSMutableString *sql = [NSMutableString stringWithString:@"INSERT INTO ACHANGE (Z_PK, Z_ENT, ZCHANGETYPE, ZENTITY, ZENTITYPK, ZTRANSACTIONID, ZCOLUMNS"];
    for (NSUInteger i = 0; i < tombstones; i++) [sql appendFormat:@", ZTOMBSTONE%lu", (unsigned long)i];
    [sql appendString:@") VALUES (?, 16001, ?, ?, ?, ?, ?"];
    for (NSUInteger i = 0; i < tombstones; i++) [sql appendString:@", ?"];
    [sql appendString:@")"];
    statement = CDPrepare(db, sql, @"Could not record a change", error);
    if (!statement) return NO;
    NSArray *lists[3] = { inserted, updated, deleted };
    long long key = CDNumber(db, @"SELECT Z_MAX FROM Z_PRIMARYKEY WHERE Z_ENT=16001");
    BOOL ok = YES;
    for (int type = 0; type < 3; type++)
        for (NSManagedObject *object in lists[type]) {
            CDEntityMap *entity = [map->byName objectForKey:object.entity.name];
            if (!ok || !entity) continue;
            sqlite3_reset(statement);
            sqlite3_clear_bindings(statement);
            sqlite3_bind_int64(statement, 1, ++key);
            sqlite3_bind_int(statement, 2, type);
            sqlite3_bind_int64(statement, 3, entity->entityID);
            sqlite3_bind_int64(statement, 4, CDPrimaryKey(object.objectID));
            sqlite3_bind_int64(statement, 5, number);
            if (type == NSPersistentHistoryChangeTypeUpdate) {
                NSData *bits = [entity bitsForProperties:[[NSSet setWithArray:[object.changedValues allKeys]] setByAddingObjectsFromSet:[touched objectForKey:object.objectID] ?: [NSSet set]]];
                sqlite3_bind_blob(statement, 6, [bits bytes], (int)bits.length, SQLITE_TRANSIENT);
            } else if (type == NSPersistentHistoryChangeTypeDelete) {
                int index = 7;
                for (NSString *name in entity->preserved)
                    CDBindValue(statement, index++, [object.entity.attributesByName objectForKey:name],
                                [[object committedValuesForKeys:[NSArray arrayWithObject:name]] objectForKey:name] ?: CDObjectValue(object, name));
            }
            if (sqlite3_step(statement) != SQLITE_DONE) ok = CDReturnError(error, CDSQLiteError(db, @"Could not record a change"));
        }
    NSSet *told = [NSSet setWithArray:[updated valueForKey:@"objectID"]];
    for (NSManagedObjectID *objectID in touched) {
        CDEntityMap *entity = [map->byName objectForKey:objectID.entity.name];
        if (!ok || !entity || [told containsObject:objectID]) continue;
        sqlite3_reset(statement);
        sqlite3_clear_bindings(statement);
        sqlite3_bind_int64(statement, 1, ++key);
        sqlite3_bind_int(statement, 2, NSPersistentHistoryChangeTypeUpdate);
        sqlite3_bind_int64(statement, 3, entity->entityID);
        sqlite3_bind_int64(statement, 4, CDPrimaryKey(objectID));
        sqlite3_bind_int64(statement, 5, number);
        NSData *bits = [entity bitsForProperties:[touched objectForKey:objectID]];
        sqlite3_bind_blob(statement, 6, [bits bytes], (int)bits.length, SQLITE_TRANSIENT);
        if (sqlite3_step(statement) != SQLITE_DONE) ok = CDReturnError(error, CDSQLiteError(db, @"Could not record a change"));
    }
    sqlite3_finalize(statement);
    return ok && CDExec(db, [NSString stringWithFormat:@"UPDATE Z_PRIMARYKEY SET Z_MAX=%lld WHERE Z_ENT=16001", key], error);
}

/* A model's new layout has its columns in other places: the bits follow them. */
void CDRemapHistory(sqlite3 *db, CDStoreMap *from, CDStoreMap *to) {
    if (!CDTableExists(db, @"ACHANGE")) return;
    sqlite3_stmt *rows = CDPrepare(db, @"SELECT Z_PK, ZENTITY, ZCOLUMNS FROM ACHANGE", @"", NULL);
    NSMutableArray *changes = [NSMutableArray array];
    while (rows && sqlite3_step(rows) == SQLITE_ROW) {
        CDEntityMap *was = [from->byID objectForKey:[NSNumber numberWithLongLong:sqlite3_column_int64(rows, 1)]], *now = nil;
        for (CDEntityMap *each in to->entities)
            if (was && ([each->entity.renamingIdentifier isEqualToString:was->entity.name] || (!now && [each->entity.name isEqualToString:was->entity.name]))) now = each;
        NSData *bits = nil;
        if (now && sqlite3_column_type(rows, 2) == SQLITE_BLOB) {
            NSMutableSet *names = [NSMutableSet set];
            NSData *old = [NSData dataWithBytes:sqlite3_column_blob(rows, 2) length:(NSUInteger)sqlite3_column_bytes(rows, 2)];
            NSUInteger bit = 0;
            const unsigned char *bytes = [old bytes];
            for (CDColumn *column in was->columns) {
                if (bit / 8 < old.length && (bytes[bit / 8] & (0x80 >> (bit % 8))) && column->property) [names addObject:column->property];
                bit++;
            }
            for (NSString *name in was->toMany) { if (bit / 8 < old.length && (bytes[bit / 8] & (0x80 >> (bit % 8)))) [names addObject:name]; bit++; }
            for (NSPropertyDescription *property in now->entity.properties)
                if (property.renamingIdentifier && [names containsObject:property.renamingIdentifier]) [names addObject:property.name];
            bits = [now bitsForProperties:names];
        }
        [changes addObject:[NSArray arrayWithObjects:[NSNumber numberWithLongLong:sqlite3_column_int64(rows, 0)], [NSNumber numberWithInteger:now ? now->entityID : 0], bits, nil]];
    }
    sqlite3_finalize(rows);
    sqlite3_stmt *statement = CDPrepare(db, @"UPDATE ACHANGE SET ZENTITY=?2, ZCOLUMNS=?3 WHERE Z_PK=?1", @"", NULL);
    for (NSArray *change in changes) {
        if (!statement) break;
        sqlite3_reset(statement);
        sqlite3_clear_bindings(statement);
        sqlite3_bind_int64(statement, 1, [[change objectAtIndex:0] longLongValue]);
        sqlite3_bind_int64(statement, 2, [[change objectAtIndex:1] longLongValue]);
        if (change.count > 2) sqlite3_bind_blob(statement, 3, [[change objectAtIndex:2] bytes], (int)[[change objectAtIndex:2] length], SQLITE_TRANSIENT);
        sqlite3_step(statement);
    }
    sqlite3_finalize(statement);
    CDExec(db, @"DELETE FROM ACHANGE WHERE ZENTITY=0", NULL);
}

/* MARK: Reading */

static long long CDLastTransaction(sqlite3 *db) { return CDTableExists(db, @"ATRANSACTION") ? CDNumber(db, @"SELECT IFNULL(MAX(Z_PK), 0) FROM ATRANSACTION") : 0; }

NSPersistentHistoryToken *CDCurrentHistoryToken(NSArray *stores) {
    NSMutableDictionary *numbers = [NSMutableDictionary dictionary];
    for (NSPersistentStore *store in stores) {
        sqlite3 *db = CDStoreDatabase(store);
        if (db && CDTracksHistory(store) && store.identifier) [numbers setObject:[NSNumber numberWithLongLong:CDLastTransaction(db)] forKey:store.identifier];
    }
    return numbers.count ? CDMakeToken(numbers) : nil;
}

static NSArray *CDReadTransactions(NSPersistentStore *store, NSString *where, double argument, BOOL changes, NSError **error) {
    sqlite3 *db = CDStoreDatabase(store);
    CDStoreMap *map = CDMapOfStore(store);
    NSMutableArray *transactions = [NSMutableArray array];
    NSMutableDictionary *byNumber = [NSMutableDictionary dictionary];
    NSString *sql = [NSString stringWithFormat:@"SELECT t.Z_PK, t.ZTIMESTAMP, IFNULL(t.ZAUTHOR, (SELECT ZNAME FROM ATRANSACTIONSTRING WHERE Z_PK=t.ZAUTHORTS)), "
                     "IFNULL(t.ZBUNDLEID, (SELECT ZNAME FROM ATRANSACTIONSTRING WHERE Z_PK=t.ZBUNDLEIDTS)), IFNULL(t.ZCONTEXTNAME, (SELECT ZNAME FROM ATRANSACTIONSTRING WHERE Z_PK=t.ZCONTEXTNAMETS)), "
                     "IFNULL(t.ZPROCESSID, (SELECT ZNAME FROM ATRANSACTIONSTRING WHERE Z_PK=t.ZPROCESSIDTS)) FROM ATRANSACTION t WHERE %@ ORDER BY t.Z_PK", where];
    sqlite3_stmt *statement = CDPrepare(db, sql, @"Could not read the history", error);
    if (!statement) return nil;
    if (sqlite3_bind_parameter_count(statement)) sqlite3_bind_double(statement, 1, argument);
    NSString *names[4] = { @"author", @"bundleID", @"contextName", @"processID" };
    while (sqlite3_step(statement) == SQLITE_ROW) {
        NSPersistentHistoryTransaction *transaction = [[[NSPersistentHistoryTransaction alloc] init] autorelease];
        NSNumber *number = [NSNumber numberWithLongLong:sqlite3_column_int64(statement, 0)];
        CDSet(transaction, @"transactionNumber", number);
        CDSet(transaction, @"timestamp", [NSDate dateWithTimeIntervalSinceReferenceDate:sqlite3_column_double(statement, 1)]);
        for (int i = 0; i < 4; i++)
            if (sqlite3_column_type(statement, i + 2) != SQLITE_NULL)
                CDSet(transaction, names[i], [NSString stringWithUTF8String:(const char *)sqlite3_column_text(statement, i + 2)]);
        CDSet(transaction, @"storeID", store.identifier);
        CDSet(transaction, @"token", CDMakeToken([NSDictionary dictionaryWithObject:number forKey:store.identifier]));
        if (changes) CDSet(transaction, @"changes", [NSMutableArray array]);
        [byNumber setObject:transaction forKey:number];
        [transactions addObject:transaction];
    }
    sqlite3_finalize(statement);
    if (!changes || !transactions.count) return transactions;
    long long first = [[transactions objectAtIndex:0] transactionNumber];
    statement = CDPrepare(db, [NSString stringWithFormat:@"SELECT * FROM ACHANGE WHERE ZTRANSACTIONID>=%lld ORDER BY Z_PK", first], @"Could not read the history", error);
    if (!statement) return nil;
    NSMutableDictionary *places = [NSMutableDictionary dictionary];
    for (int i = 0; i < sqlite3_column_count(statement); i++) [places setObject:[NSNumber numberWithInt:i] forKey:[NSString stringWithUTF8String:sqlite3_column_name(statement, i)]];
    int type = [[places objectForKey:@"ZCHANGETYPE"] intValue], entityAt = [[places objectForKey:@"ZENTITY"] intValue], key = [[places objectForKey:@"ZENTITYPK"] intValue];
    int owner = [[places objectForKey:@"ZTRANSACTIONID"] intValue], bitsAt = [[places objectForKey:@"ZCOLUMNS"] intValue], keyAt = [[places objectForKey:@"Z_PK"] intValue];
    while (sqlite3_step(statement) == SQLITE_ROW) {
        NSPersistentHistoryTransaction *transaction = [byNumber objectForKey:[NSNumber numberWithLongLong:sqlite3_column_int64(statement, owner)]];
        CDEntityMap *entity = [map->byID objectForKey:[NSNumber numberWithLongLong:sqlite3_column_int64(statement, entityAt)]];
        if (!transaction || !entity) continue;
        NSPersistentHistoryChange *change = [[[NSPersistentHistoryChange alloc] init] autorelease];
        CDSet(change, @"changeID", [NSNumber numberWithLongLong:sqlite3_column_int64(statement, keyAt)]);
        CDSet(change, @"changeType", [NSNumber numberWithInt:sqlite3_column_int(statement, type)]);
        CDSet(change, @"changedObjectID", CDMakeObjectID(entity->entity, store, (NSInteger)sqlite3_column_int64(statement, key), NO));
        CDSet(change, @"transaction", [NSValue valueWithNonretainedObject:transaction]);
        if (change.changeType == NSPersistentHistoryChangeTypeUpdate && sqlite3_column_type(statement, bitsAt) == SQLITE_BLOB)
            CDSet(change, @"updatedProperties", [entity propertiesForBits:[NSData dataWithBytes:sqlite3_column_blob(statement, bitsAt) length:(NSUInteger)sqlite3_column_bytes(statement, bitsAt)]]);
        if (change.changeType == NSPersistentHistoryChangeTypeDelete && entity->preserved.count) {
            NSMutableDictionary *tombstone = [NSMutableDictionary dictionary];
            for (NSUInteger i = 0; i < entity->preserved.count; i++) {
                NSNumber *place = [places objectForKey:[NSString stringWithFormat:@"ZTOMBSTONE%lu", (unsigned long)i]];
                NSString *name = [entity->preserved objectAtIndex:i];
                id value = place ? CDReadValue(statement, [place intValue], [entity->entity.attributesByName objectForKey:name]) : nil;
                if (value) [tombstone setObject:value forKey:name];
            }
            if (tombstone.count) CDSet(change, @"tombstone", tombstone);
        }
        [CDGet(transaction, @"changes") addObject:change];
    }
    sqlite3_finalize(statement);
    return transactions;
}

/* What a predicate about a transaction or a change is asked of. */
static NSDictionary *CDTransactionFacts(NSPersistentHistoryTransaction *transaction) {
    NSMutableDictionary *facts = [NSMutableDictionary dictionary];
    NSNumber *number = [NSNumber numberWithLongLong:transaction.transactionNumber];
    [facts setObject:number forKey:@"transactionNumber"];
    [facts setObject:number forKey:@"token"];
    [facts setObject:transaction.timestamp forKey:@"timestamp"];
    for (NSString *name in @[@"author", @"bundleID", @"contextName", @"processID"]) if (CDGet(transaction, name)) [facts setObject:CDGet(transaction, name) forKey:name];
    return facts;
}

static NSDictionary *CDChangeFacts(NSPersistentHistoryChange *change, NSPersistentHistoryTransaction *transaction) {
    return [NSDictionary dictionaryWithObjectsAndKeys:[NSNumber numberWithLongLong:change.changeID], @"changeID", [NSNumber numberWithInteger:change.changeType], @"changeType",
            change.changedObjectID.entity, @"changedEntity", change.changedObjectID, @"changedObjectID", CDTransactionFacts(transaction), @"transaction", nil];
}

static NSPersistentHistoryResult *CDHistoryResult(id value, NSPersistentHistoryResultType type) {
    NSPersistentHistoryResult *result = [[[NSPersistentHistoryResult alloc] init] autorelease];
    CDSet(result, @"result", value);
    CDSet(result, @"resultType", [NSNumber numberWithInteger:type]);
    return result;
}

NSPersistentStoreResult *CDExecuteHistoryRequest(NSPersistentStoreCoordinator *coordinator, NSPersistentHistoryChangeRequest *request, NSError **error) {
    NSString *operation = CDGet(request, @"operation");
    id filter = CDGet(request, @"filter");
    BOOL deletes = [operation hasPrefix:@"delete"];
    NSPersistentHistoryResultType type = CDGet(request, @"resultType") ? request.resultType : deletes ? NSPersistentHistoryResultTypeStatusOnly : NSPersistentHistoryResultTypeTransactionsAndChanges;
    NSPersistentHistoryToken *token = request.token;
    NSFetchRequest *fetch = request.fetchRequest;
    NSMutableArray *transactions = [NSMutableArray array];
    long long gone = 0;
    for (NSPersistentStore *store in request.affectedStores ?: coordinator.persistentStores) {
        sqlite3 *db = CDStoreDatabase(store);
        if (!db || !CDTableExists(db, @"ATRANSACTION")) continue;
        NSNumber *from = token ? [CDGet(token, @"numbers") objectForKey:store.identifier] : nil;
        double date = [filter isKindOfClass:[NSDate class]] ? [filter timeIntervalSinceReferenceDate] : 0;
        if (deletes) {
            NSString *where = [filter isKindOfClass:[NSDate class]] ? [NSString stringWithFormat:@"ZTIMESTAMP < %.17g", date] :
                from ? [NSString stringWithFormat:@"Z_PK < %lld", [from longLongValue]] : filter ? @"0" : @"1";
            if (!CDExec(db, @"BEGIN IMMEDIATE", error)) return nil;
            BOOL ok = CDExec(db, [NSString stringWithFormat:@"DELETE FROM ACHANGE WHERE ZTRANSACTIONID IN (SELECT Z_PK FROM ATRANSACTION WHERE %@)", where], error) &&
                CDExec(db, [NSString stringWithFormat:@"DELETE FROM ATRANSACTION WHERE %@", where], error);
            gone += ok ? sqlite3_changes(db) : 0;
            if (!CDExec(db, ok ? @"COMMIT" : @"ROLLBACK", ok ? error : NULL) || !ok) return nil;
            continue;
        }
        /* a transaction that isn't there any more may have had others before it that were never seen */
        if ([from longLongValue] && !CDNumber(db, [NSString stringWithFormat:@"SELECT COUNT(*) FROM ATRANSACTION WHERE Z_PK=%lld", [from longLongValue]])) {
            NSString *path = [store.URL path] ?: @"";
            CDReturnError(error, [NSError errorWithDomain:NSCocoaErrorDomain code:NSPersistentHistoryTokenExpiredError userInfo:
                                  [NSDictionary dictionaryWithObjectsAndKeys:path, NSFilePathErrorKey, store.identifier, NSStoreUUIDKey,
                                   [NSString stringWithFormat:@"Persistent History Token is expired for store at %@", store.URL], @"message", nil]]);
            return nil;
        }
        NSString *where = [filter isKindOfClass:[NSDate class]] ? @"t.ZTIMESTAMP > ?" : from ? [NSString stringWithFormat:@"t.Z_PK > %lld", [from longLongValue]] : token ? @"0" : @"1";
        BOOL changes = type != NSPersistentHistoryResultTypeTransactionsOnly || [fetch.entityName isEqualToString:@"Change"];
        NSArray *found = CDReadTransactions(store, where, date, changes, error);
        if (!found) return nil;
        [transactions addObjectsFromArray:found];
    }
    if (deletes) return CDHistoryResult(type == NSPersistentHistoryResultTypeStatusOnly || type == NSPersistentHistoryResultTypeCount ? [NSNumber numberWithLongLong:gone] : [NSNumber numberWithBool:YES], type);
    NSPredicate *predicate = fetch.predicate;
    BOOL aboutChanges = [fetch.entityName isEqualToString:@"Change"];
    if (predicate) {
        NSMutableArray *kept = [NSMutableArray array];
        for (NSPersistentHistoryTransaction *transaction in transactions) {
            if (!aboutChanges) { if ([predicate evaluateWithObject:CDTransactionFacts(transaction)]) [kept addObject:transaction]; continue; }
            NSMutableArray *changes = [NSMutableArray array];
            for (NSPersistentHistoryChange *change in transaction.changes) if ([predicate evaluateWithObject:CDChangeFacts(change, transaction)]) [changes addObject:change];
            if (!changes.count) continue;
            CDSet(transaction, @"changes", changes);
            [kept addObject:transaction];
        }
        transactions = kept;
    }
    if (fetch.sortDescriptors.count && !aboutChanges) [transactions sortUsingDescriptors:fetch.sortDescriptors];
    if (fetch.fetchOffset) [transactions removeObjectsInRange:NSMakeRange(0, MIN(fetch.fetchOffset, transactions.count))];
    if (fetch.fetchLimit && transactions.count > fetch.fetchLimit) [transactions removeObjectsInRange:NSMakeRange(fetch.fetchLimit, transactions.count - fetch.fetchLimit)];
    if (type == NSPersistentHistoryResultTypeStatusOnly || type == NSPersistentHistoryResultTypeCount)
        return CDHistoryResult([NSNumber numberWithUnsignedInteger:transactions.count], type);
    if (type == NSPersistentHistoryResultTypeTransactionsOnly || type == NSPersistentHistoryResultTypeTransactionsAndChanges) return CDHistoryResult(transactions, type);
    NSMutableArray *changes = [NSMutableArray array];
    for (NSPersistentHistoryTransaction *transaction in transactions) {
        /* (a change alone knows its transaction, which doesn't have the changes) */
        NSPersistentHistoryTransaction *bare = [[[NSPersistentHistoryTransaction alloc] init] autorelease];
        for (NSString *key in CDState(transaction)) if (![key isEqualToString:@"changes"]) CDSet(bare, key, CDGet(transaction, key));
        for (NSPersistentHistoryChange *change in transaction.changes) {
            CDSet(change, @"keeps", bare);
            CDSet(change, @"transaction", [NSValue valueWithNonretainedObject:bare]);
            [changes addObject:change];
        }
    }
    if (type == NSPersistentHistoryResultTypeChangesOnly) return CDHistoryResult(changes, type);
    NSMutableDictionary *sets = [NSMutableDictionary dictionary];
    NSString *keys[3] = { NSInsertedObjectIDsKey, NSUpdatedObjectIDsKey, NSDeletedObjectIDsKey };
    for (int i = 0; i < 3; i++) [sets setObject:[NSMutableSet set] forKey:keys[i]];
    for (NSPersistentHistoryChange *change in changes) if (change.changeType < 3) [[sets objectForKey:keys[change.changeType]] addObject:change.changedObjectID];
    return CDHistoryResult(sets, type);
}

/* The entities that requests about history name. */
NSEntityDescription *CDHistoryEntity(BOOL changes) {
    static NSEntityDescription *entities[2];
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        for (int i = 0; i < 2; i++) {
            NSArray *names = i ? @[@"changeID", @"changeType", @"changedEntity", @"changedObjectID"]
                               : @[@"author", @"bundleID", @"contextName", @"processID", @"timestamp", @"token", @"transactionNumber"];
            NSMutableArray *properties = [NSMutableArray array];
            for (NSString *name in names) {
                NSAttributeDescription *attribute = [[[NSAttributeDescription alloc] init] autorelease];
                attribute.name = name;
                NSAttributeType type = [name isEqualToString:@"timestamp"] ? NSDateAttributeType : [name isEqualToString:@"changedObjectID"] ? NSObjectIDAttributeType :
                    i || [name isEqualToString:@"token"] || [name isEqualToString:@"transactionNumber"] ? NSInteger64AttributeType : NSStringAttributeType;
                CDSet(attribute, @"attributeType", [NSNumber numberWithUnsignedInteger:type]);
                [properties addObject:attribute];
            }
            entities[i] = [[NSEntityDescription alloc] init];
            entities[i].name = i ? @"Change" : @"Transaction";
            NSRelationshipDescription *relationship = [[[NSRelationshipDescription alloc] init] autorelease];
            relationship.name = i ? @"transaction" : @"changes";
            relationship.maxCount = i ? 1 : 0;
            [properties addObject:relationship];
            entities[i].properties = properties;
        }
        NSRelationshipDescription *a = [entities[0].relationshipsByName objectForKey:@"changes"], *b = [entities[1].relationshipsByName objectForKey:@"transaction"];
        a.destinationEntity = entities[1]; b.destinationEntity = entities[0];
        a.inverseRelationship = b; b.inverseRelationship = a;
    });
    return entities[changes ? 1 : 0];
}

/* MARK: Remote changes */

/* Everything that has a store open with NSPersistentStoreRemoteChangeNotificationPostOptionKey is
   told when anything writes to it so, in any process: a notify(3) name stands for the file. */
@interface CDStoreWatch : NSObject {
    id _coordinator, _store; /* weak */
}
@end

static char *CDRemoteChangeName(NSPersistentStore *store) {
    char path[PATH_MAX], *name = NULL;
    const char *file = store.URL.isFileURL ? store.URL.fileSystemRepresentation : NULL;
    /* (a store that is only in memory is only its coordinator's) */
    if (!file || !strcmp(file, "/dev/null") || !realpath(file, path)) {
        asprintf(&name, "org.finch.coredata.remote-change.%d.%p", getpid(), (void *)store);
        return name;
    }
    unsigned char digest[CC_SHA256_DIGEST_LENGTH];
    CC_SHA256(path, (CC_LONG)strlen(path), digest);
    char hex[33];
    for (int i = 0; i < 16; i++) snprintf(hex + 2 * i, 3, "%02x", digest[i]);
    asprintf(&name, "org.finch.coredata.remote-change.%s", hex);
    return name;
}

@implementation CDStoreWatch
- (instancetype)initWithCoordinator:(NSPersistentStoreCoordinator *)coordinator store:(NSPersistentStore *)store {
    if ((self = [super init])) {
        objc_storeWeak(&_coordinator, coordinator);
        objc_storeWeak(&_store, store);
    }
    return self;
}
- (void)post {
    NSPersistentStoreCoordinator *coordinator = objc_loadWeak(&_coordinator);
    NSPersistentStore *store = objc_loadWeak(&_store);
    if (coordinator && store) {
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        [coordinator lock];
        if (store.identifier) [info setObject:store.identifier forKey:NSStoreUUIDKey];
        if (store.URL) [info setObject:store.URL forKey:NSPersistentStoreURLKey];
        NSPersistentHistoryToken *token = CDCurrentHistoryToken([NSArray arrayWithObject:store]);
        if (token) [info setObject:token forKey:NSPersistentHistoryTokenKey];
        [coordinator unlock];
        [[NSNotificationCenter defaultCenter] postNotificationName:NSPersistentStoreRemoteChangeNotification object:coordinator userInfo:info];
    }
}
- (void)dealloc {
    objc_storeWeak(&_coordinator, nil);
    objc_storeWeak(&_store, nil);
    [super dealloc];
}
@end

void CDWatchStore(NSPersistentStoreCoordinator *coordinator, NSPersistentStore *store) {
    if (!CDStoreDatabase(store) || ![[store.options objectForKey:NSPersistentStoreRemoteChangeNotificationPostOptionKey] boolValue]) return;
    CDStoreWatch *watch = [[[CDStoreWatch alloc] initWithCoordinator:coordinator store:store] autorelease];
    char *name = CDRemoteChangeName(store);
    int token;
    if (notify_register_dispatch(name, &token, dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), ^(int t) {
            (void)t;
            @autoreleasepool { [watch post]; }
        }) == NOTIFY_STATUS_OK) CDSet(store, @"watch", [NSNumber numberWithInt:token]);
    free(name);
}

void CDUnwatchStore(NSPersistentStore *store) {
    NSNumber *token = CDGet(store, @"watch");
    if (!token) return;
    notify_cancel(token.intValue);
    CDSet(store, @"watch", nil);
}

void CDPostRemoteChange(NSPersistentStore *store) {
    if (!CDGet(store, @"watch")) return;
    char *name = CDRemoteChangeName(store);
    notify_post(name);
    free(name);
}
