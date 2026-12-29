/* SPDX-License-Identifier: MIT OR Apache-2.0 */
#import "CDSQLiteMap.h"

NSError *CDSQLiteError(sqlite3 *db, NSString *action);
BOOL CDExec(sqlite3 *db, NSString *sql, NSError **error);
BOOL CDReplaceSQLite(NSString *from, NSString *to, NSError **error);
BOOL CDDestroySQLite(NSString *path, NSError **error);
BOOL CDTableExists(sqlite3 *db, NSString *name);
NSString *CDNewUUID(void);
NSDictionary *CDReadMetadata(sqlite3 *db);
BOOL CDWriteMetadata(sqlite3 *db, NSDictionary *metadata, NSError **error);
sqlite3_stmt *CDPrepare(sqlite3 *db, NSString *sql, NSString *action, NSError **error);

CDStoreMap *CDMapOfStore(NSPersistentStore *store);
long long CDPrimaryKey(NSManagedObjectID *objectID);

/* Opens or makes a store's database, bringing one of another model or an earlier Finch's up to date. */
BOOL CDOpenStore(NSPersistentStore *store, NSManagedObjectModel *model, NSError **error);
void CDCloseStore(NSPersistentStore *store);
BOOL CDMakeSchema(sqlite3 *db, CDStoreMap *map, NSError **error);
NSManagedObjectModel *CDCachedModel(sqlite3 *db);
BOOL CDWriteCachedModel(sqlite3 *db, NSManagedObjectModel *model, NSError **error);

/* Long data, in files beside the store. */
NSData *CDReadExternal(NSString *storePath, const void *bytes, NSUInteger length);
NSData *CDWriteExternal(NSString *storePath, NSData *data);
NSString *CDExternalPath(NSString *storePath, const void *bytes, NSUInteger length);

/* Permanent ids for a context's new objects. */
BOOL CDObtainSQLiteIDs(NSPersistentStore *store, NSArray *objects, NSError **error);

/* Persistent history. */
/* The number a query gives, or 0. */
long long CDNumber(sqlite3 *db, NSString *sql);
BOOL CDTracksHistory(NSPersistentStore *store);
BOOL CDPrepareHistory(NSPersistentStore *store, sqlite3 *db, CDStoreMap *map, NSError **error);
/* Reads a stored object again, keeping what was changed in it. */
BOOL CDReloadObject(NSManagedObject *object);
/* Settles an object whose row was changed (or, without one, deleted) since it was read. */
void CDResolveVersion(NSManagedObject *object, NSMergePolicyType type, NSDictionary *row, NSUInteger version);
BOOL CDRecordHistory(NSPersistentStore *store, NSManagedObjectContext *context, NSArray *inserted, NSArray *updated, NSArray *deleted, NSDictionary *touched, NSError **error);
NSPersistentStoreResult *CDExecuteHistoryRequest(NSPersistentStoreCoordinator *coordinator, NSPersistentHistoryChangeRequest *request, NSError **error);
NSPersistentHistoryToken *CDCurrentHistoryToken(NSArray *stores);
NSEntityDescription *CDHistoryEntity(BOOL changes);
/* Opens a store only to read it; NULL where it can't be. */
sqlite3 *CDOpenForReading(NSString *path);
void CDWatchStore(NSPersistentStoreCoordinator *coordinator, NSPersistentStore *store);
void CDUnwatchStore(NSPersistentStore *store);
void CDPostRemoteChange(NSPersistentStore *store);
void CDRemapHistory(sqlite3 *db, CDStoreMap *from, CDStoreMap *to);

void CDBindValue(sqlite3_stmt *statement, int index, NSAttributeDescription *attribute, id value);
id CDReadValue(sqlite3_stmt *statement, int column, NSAttributeDescription *attribute);
