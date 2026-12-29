// SPDX-License-Identifier: MIT OR Apache-2.0

#import "CDSQLiteStore.h"

/* Core Data's object IDs come from stores and contexts; one made with -init is abstract. */
static void CDRaiseAbstract(id object, SEL selector) {
    [NSException raise:NSInvalidArgumentException format:@"*** -%@ cannot be sent to an abstract object of class %@: Create a concrete instance!",
     NSStringFromSelector(selector), NSStringFromClass([object class])];
}

@implementation NSManagedObjectID
- (instancetype)init {
    if ((self = [super init])) CDSet(self, @"abstract", [NSNumber numberWithBool:YES]);
    return self;
}
- (NSEntityDescription *)entity {
    if (CDGet(self, @"abstract")) CDRaiseAbstract(self, _cmd);
    return CDGet(self, @"entity");
}
- (NSPersistentStore *)persistentStore { return CDGet(self, @"persistentStore"); }
- (BOOL)isTemporaryID { return [CDGet(self, @"temporary") boolValue]; }
- (NSURL *)URIRepresentation {
    NSString *name = self.entity.name ?: @"Unknown";
    if (self.isTemporaryID)
        return [NSURL URLWithString:[NSString stringWithFormat:@"x-coredata:///%@/t%@", name, CDGet(self, @"temporaryToken") ?: @""]];
    NSString *storeID = self.persistentStore.identifier ?: @"";
    return [NSURL URLWithString:[NSString stringWithFormat:@"x-coredata://%@/%@/p%@", storeID, name, CDGet(self, @"primaryKey")]];
}
- (NSString *)description { return [NSString stringWithFormat:@"%p <%@>", self, self.URIRepresentation]; }
- (NSUInteger)hash { return [[self.URIRepresentation absoluteString] hash]; }
- (BOOL)isEqual:(id)object { return [object isKindOfClass:[NSManagedObjectID class]] && [[self URIRepresentation] isEqual:[object URIRepresentation]]; }
- (id)copyWithZone:(NSZone *)zone { return [self retain]; }
@end

@implementation NSManagedObjectID (FinchInitializer)
- (instancetype)cd_init { return [super init]; }
@end

static NSError *CDUnreadable(NSURL *url) {
    BOOL there = [[NSFileManager defaultManager] fileExistsAtPath:[url path] ?: @""];
    return [NSError errorWithDomain:NSCocoaErrorDomain code:there ? NSFileReadCorruptFileError : NSFileReadNoSuchFileError
                           userInfo:[NSDictionary dictionaryWithObjectsAndKeys:url, NSURLErrorKey, nil]];
}

@implementation NSPersistentStore
+ (NSDictionary *)metadataForPersistentStoreWithURL:(NSURL *)url error:(NSError **)error {
    sqlite3 *db = NULL;
    if (!(db = CDOpenForReading([url path]))) {
        CDReturnError(error, CDUnreadable(url));
        return nil;
    }
    NSDictionary *metadata = CDReadMetadata(db);
    sqlite3_close(db);
    if (!metadata) CDReturnError(error, CDUnreadable(url));
    return metadata;
}
+ (BOOL)setMetadata:(NSDictionary *)metadata forPersistentStoreWithURL:(NSURL *)url error:(NSError **)error {
    sqlite3 *db = NULL;
    if (sqlite3_open_v2([[url path] fileSystemRepresentation], &db, SQLITE_OPEN_READWRITE | SQLITE_OPEN_FULLMUTEX, NULL) != SQLITE_OK) {
        NSError *failure = CDSQLiteError(db, @"Could not open store metadata"); sqlite3_close(db); return CDReturnError(error, failure);
    }
    BOOL result = CDWriteMetadata(db, metadata, error);
    sqlite3_close(db);
    return result;
}
+ (Class)migrationManagerClass { return NSMigrationManager.class; }
- (instancetype)initWithPersistentStoreCoordinator:(NSPersistentStoreCoordinator *)coordinator configurationName:(NSString *)name URL:(NSURL *)url options:(NSDictionary *)options {
    self = [super init];
    if (self) {
        CDSet(self, @"coordinator", [NSValue valueWithNonretainedObject:coordinator]);
        CDSet(self, @"configurationName", [name copy]);
        CDSet(self, @"url", url);
        CDSet(self, @"options", [options copy] ?: [NSDictionary dictionary]);
        CDSet(self, @"readOnly", [NSNumber numberWithBool:[[options objectForKey:NSReadOnlyPersistentStoreOption] boolValue]]);
        CDSet(self, @"identifier", CDNewUUID());
        CDSet(self, @"metadata", [NSDictionary dictionary]);
    }
    return self;
}
- (BOOL)loadMetadata:(NSError **)error {
    NSPersistentStoreCoordinator *coordinator = self.persistentStoreCoordinator;
    if (!coordinator || !coordinator.managedObjectModel)
        return CDReturnError(error, CDError(134100, @"The store has no managed object model."));
    return CDOpenStore(self, coordinator.managedObjectModel, error);
}
- (NSPersistentStoreCoordinator *)persistentStoreCoordinator { return [[[CDGet(self, @"coordinator") nonretainedObjectValue] retain] autorelease]; }
- (NSString *)configurationName { return CDGet(self, @"configurationName"); }
- (NSDictionary *)options { return CDGet(self, @"options"); }
- (NSURL *)URL { return CDGet(self, @"url"); }
- (void)setURL:(NSURL *)url { CDSet(self, @"url", url); }
- (NSString *)identifier {
    if (CDGet(self, @"abstract")) CDRaiseAbstract(self, @selector(metadata));
    return CDGet(self, @"identifier");
}
- (void)setIdentifier:(NSString *)identifier { CDSet(self, @"identifier", [identifier copy]); }
- (NSString *)type { return CDGet(self, @"type"); }
- (BOOL)isReadOnly { return [CDGet(self, @"readOnly") boolValue]; }
- (void)setReadOnly:(BOOL)value { CDSet(self, @"readOnly", [NSNumber numberWithBool:value]); }
- (instancetype)init {
    if ((self = [super init]) && [self class] == [NSPersistentStore class]) CDSet(self, @"abstract", [NSNumber numberWithBool:YES]);
    return self;
}
- (NSDictionary *)metadata {
    if (CDGet(self, @"abstract")) CDRaiseAbstract(self, _cmd);
    return CDGet(self, @"metadata") ?: [NSDictionary dictionary];
}
- (void)setMetadata:(NSDictionary *)metadata {
    CDSet(self, @"metadata", [metadata copy] ?: [NSDictionary dictionary]);
    sqlite3 *db = CDStoreDatabase(self);
    if (db && !self.isReadOnly) CDWriteMetadata(db, self.metadata, NULL);
}
- (NSCoreDataCoreSpotlightDelegate *)coreSpotlightExporter { return nil; }
- (void)didAddToPersistentStoreCoordinator:(NSPersistentStoreCoordinator *)coordinator {
    CDSet(self, @"coordinator", [NSValue valueWithNonretainedObject:coordinator]);
}
- (void)willRemoveFromPersistentStoreCoordinator:(NSPersistentStoreCoordinator *)coordinator { (void)coordinator; }
- (void)dealloc {
    CDCloseStore(self);
    [super dealloc];
}
@end

static NSMutableDictionary *CDStoreClasses(void) {
    static NSMutableDictionary *classes;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        classes = [[NSMutableDictionary alloc] init];
        CDRegisterBuiltInStores(classes);
    });
    return classes;
}

@interface NSPersistentStoreCoordinator (FinchStores)
- (NSPersistentStore *)_finchAttachStoreWithType:(NSString *)type configuration:(NSString *)configuration URL:(NSURL *)url
                                         options:(NSDictionary *)options error:(NSError **)error;
@end

static void CDTellStoresChanged(NSPersistentStoreCoordinator *coordinator, NSString *key, NSArray *value) {
    [[NSNotificationCenter defaultCenter] postNotificationName:NSPersistentStoreCoordinatorStoresDidChangeNotification object:coordinator
                                                      userInfo:[NSDictionary dictionaryWithObject:value forKey:key]];
}

/* Changes what a request finds, in the store alone: the context isn't told, and what it has isn't
   saved with it. The identifiers of what was changed. */
static NSArray *CDBatch(NSPersistentStoreCoordinator *coordinator, NSManagedObjectContext *context, NSFetchRequest *fetch, NSError **error,
                        void (^change)(NSManagedObject *object, NSManagedObjectContext *own)) {
    NSManagedObjectContext *own = [[[NSManagedObjectContext alloc] initWithConcurrencyType:NSPrivateQueueConcurrencyType] autorelease];
    own.persistentStoreCoordinator = coordinator;
    own.transactionAuthor = context.transactionAuthor;
    own.name = context.name;
    NSMutableArray *ids = [NSMutableArray array];
    __block NSError *problem = nil;
    __block BOOL ok = NO;
    [own performBlockAndWait:^{
        NSError *failure = nil;
        NSArray *objects = [own executeFetchRequest:fetch error:&failure];
        for (NSManagedObject *object in objects) { [ids addObject:object.objectID]; change(object, own); }
        ok = objects && (!objects.count || [own save:&failure]);
        if (!ok) problem = [failure retain];
    }];
    [problem autorelease];
    if (ok) {
        /* (a batch that found nothing is one that wrote, as on macOS) */
        if (!ids.count) for (NSPersistentStore *store in coordinator.persistentStores) CDPostRemoteChange(store);
        return ids;
    }
    if (error) *error = problem;
    return nil;
}

@implementation NSPersistentStoreCoordinator
- (instancetype)init {
    NSManagedObjectModel *model = [[[NSManagedObjectModel alloc] init] autorelease];
    return [self initWithManagedObjectModel:model];
}
- (instancetype)initWithManagedObjectModel:(NSManagedObjectModel *)model {
    self = [super init];
    if (self) {
        CDSet(self, @"model", [model retain]);
        CDSet(model, @"inUse", [NSNumber numberWithBool:YES]);
        CDRegisterModelClasses(model);
        CDSet(self, @"stores", [NSMutableArray array]);
        CDSet(self, @"lock", [[NSRecursiveLock alloc] init]);
    }
    return self;
}
- (NSManagedObjectModel *)managedObjectModel { return CDGet(self, @"model"); }
- (NSArray *)persistentStores { return [[CDGet(self, @"stores") copy] autorelease]; }
- (NSString *)name { return CDGet(self, @"name"); }
- (void)setName:(NSString *)value { CDSet(self, @"name", [value copy]); }
- (void)lock { [CDGet(self, @"lock") lock]; }
- (void)unlock { [CDGet(self, @"lock") unlock]; }
- (NSPersistentStore *)persistentStoreForURL:(NSURL *)url {
    for (NSPersistentStore *store in self.persistentStores) if ([store.URL isEqual:url]) return store;
    return nil;
}
- (NSURL *)URLForPersistentStore:(NSPersistentStore *)store { return store.URL; }
- (BOOL)setURL:(NSURL *)url forPersistentStore:(NSPersistentStore *)store {
    if (![self.persistentStores containsObject:store]) return NO;
    if (!CDStoreDatabase(store) || ![store.type isEqualToString:NSSQLiteStoreType]) {
        store.URL = url;
        return YES;
    }
    /* (the store at the other place is the one that contexts read and save from now on) */
    [self lock];
    CDCloseStore(store);
    store.URL = url;
    BOOL ok = CDOpenStore(store, self.managedObjectModel, NULL);
    if (ok) CDWatchStore(self, store);
    [self unlock];
    return ok;
}
- (NSPersistentStore *)addPersistentStoreWithType:(NSString *)type configuration:(NSString *)configuration URL:(NSURL *)url options:(NSDictionary *)options error:(NSError **)error {
    NSPersistentStore *store = [self _finchAttachStoreWithType:type configuration:configuration URL:url options:options error:error];
    if (store) CDTellStoresChanged(self, NSAddedPersistentStoresKey, [NSArray arrayWithObject:store]);
    return store;
}
- (NSPersistentStore *)_finchAttachStoreWithType:(NSString *)type configuration:(NSString *)configuration URL:(NSURL *)url
                                         options:(NSDictionary *)options error:(NSError **)error {
    Class storeClass = Nil;
    @synchronized (CDStoreClasses()) { storeClass = [CDStoreClasses() objectForKey:type]; }
    if (storeClass && [type isEqualToString:NSSQLiteStoreType]) storeClass = Nil;
    NSPersistentStore *store = [[[(storeClass ?: [NSPersistentStore class]) alloc] initWithPersistentStoreCoordinator:self configurationName:configuration URL:url options:options] autorelease];
    CDSet(store, @"type", [type copy]);
    if (storeClass) {
        if (!CDLoadCustomStore(store, type, error)) return nil;
    } else if (!CDOpenStore(store, self.managedObjectModel, error)) return nil;
    [CDGet(self, @"stores") addObject:store];
    [store didAddToPersistentStoreCoordinator:self];
    CDWatchStore(self, store);
    return store;
}
- (void)addPersistentStoreWithDescription:(NSPersistentStoreDescription *)description completionHandler:(void (^)(NSPersistentStoreDescription *, NSError *))block {
    void (^load)(void) = ^{
        NSError *error = nil;
        NSMutableDictionary *options = [NSMutableDictionary dictionaryWithDictionary:description.options ?: [NSDictionary dictionary]];
        if (![options objectForKey:NSMigratePersistentStoresAutomaticallyOption])
            [options setObject:[NSNumber numberWithBool:description.shouldMigrateStoreAutomatically] forKey:NSMigratePersistentStoresAutomaticallyOption];
        if (![options objectForKey:NSInferMappingModelAutomaticallyOption])
            [options setObject:[NSNumber numberWithBool:description.shouldInferMappingModelAutomatically] forKey:NSInferMappingModelAutomaticallyOption];
        NSPersistentStore *store = [self addPersistentStoreWithType:description.type configuration:description.configuration URL:description.URL options:options error:&error];
        (void)store;
        if (block) block(description, error);
    };
    if (description.shouldAddStoreAsynchronously) dispatch_async(dispatch_get_global_queue(QOS_CLASS_DEFAULT, 0), load);
    else load();
}
- (BOOL)removePersistentStore:(NSPersistentStore *)store error:(NSError **)error {
    NSMutableArray *stores = CDGet(self, @"stores");
    if (![stores containsObject:store]) return CDReturnError(error, CDError(134080, @"The store is not attached to this coordinator."));
    [[store retain] autorelease];
    [store willRemoveFromPersistentStoreCoordinator:self];
    [stores removeObject:store];
    CDCloseStore(store);
    CDTellStoresChanged(self, NSRemovedPersistentStoresKey, [NSArray arrayWithObject:store]);
    return YES;
}
- (void)setMetadata:(NSDictionary *)metadata forPersistentStore:(NSPersistentStore *)store { store.metadata = metadata; }
- (NSDictionary *)metadataForPersistentStore:(NSPersistentStore *)store { return store.metadata; }
- (NSManagedObjectID *)managedObjectIDForURIRepresentation:(NSURL *)url {
    NSArray *parts = [[url path] componentsSeparatedByString:@"/"];
    if (parts.count < 2) return nil;
    NSString *entityName = [parts objectAtIndex:parts.count - 2];
    NSString *key = [parts lastObject];
    if (![key hasPrefix:@"p"]) return nil;
    NSString *reference = [key substringFromIndex:1];
    NSEntityDescription *entity = [self.managedObjectModel.entitiesByName objectForKey:entityName];
    for (NSPersistentStore *store in self.persistentStores) {
        if ([store.identifier isEqualToString:[url host]] && entity) {
            NSManagedObjectID *objectID = [[[NSManagedObjectID alloc] cd_init] autorelease];
            CDSet(objectID, @"entity", entity); CDSet(objectID, @"persistentStore", store);
            id primaryKey = CDIsCustomStore(store) ? CDCustomReferenceFromURIKey(reference) : [NSNumber numberWithInteger:[reference integerValue]];
            CDSet(objectID, @"primaryKey", primaryKey); CDSet(objectID, @"temporary", [NSNumber numberWithBool:NO]);
            return objectID;
        }
    }
    return nil;
}
- (id)executeRequest:(NSPersistentStoreRequest *)request withContext:(NSManagedObjectContext *)context error:(NSError **)error {
    if ([request isKindOfClass:[NSPersistentHistoryChangeRequest class]]) return CDExecuteHistoryRequest(self, (NSPersistentHistoryChangeRequest *)request, error);
    if ([request isKindOfClass:[NSBatchInsertRequest class]]) return CDExecuteBatchInsert(self, (NSBatchInsertRequest *)request, error);
    if ([request isKindOfClass:[NSPersistentCloudKitContainerEventRequest class]])
        return CDExecuteCloudKitEventRequest((NSPersistentCloudKitContainerEventRequest *)request);
    if ([request isKindOfClass:[NSBatchDeleteRequest class]]) {
        NSBatchDeleteRequest *deleteRequest = (NSBatchDeleteRequest *)request;
        NSFetchRequest *fetch = [[deleteRequest.fetchRequest copy] autorelease];
        fetch.resultType = NSManagedObjectResultType;
        NSArray *ids = CDBatch(self, context, fetch, error, ^(NSManagedObject *object, NSManagedObjectContext *own) { [own deleteObject:object]; });
        if (!ids) return nil;
        NSBatchDeleteResult *result = [[[NSBatchDeleteResult alloc] init] autorelease];
        CDSet(result, @"resultType", [NSNumber numberWithUnsignedInteger:deleteRequest.resultType]);
        CDSet(result, @"result", deleteRequest.resultType == NSBatchDeleteResultTypeStatusOnly ? (id)[NSNumber numberWithBool:YES] : deleteRequest.resultType == NSBatchDeleteResultTypeObjectIDs ? (id)ids : [NSNumber numberWithUnsignedInteger:ids.count]);
        return result;
    }
    if ([request isKindOfClass:[NSBatchUpdateRequest class]]) {
        NSBatchUpdateRequest *update = (NSBatchUpdateRequest *)request;
        NSFetchRequest *fetch = [NSFetchRequest fetchRequestWithEntityName:update.entityName];
        fetch.predicate = update.predicate;
        fetch.includesSubentities = update.includesSubentities;
        NSArray *ids = CDBatch(self, context, fetch, error, ^(NSManagedObject *object, NSManagedObjectContext *own) {
            NSMutableDictionary *values = [NSMutableDictionary dictionary]; /* (all worked out from what was there) */
            for (id key in update.propertiesToUpdate) {
                id value = [update.propertiesToUpdate objectForKey:key];
                if ([value isKindOfClass:[NSExpression class]]) value = [value expressionValueWithObject:object context:nil];
                [values setObject:value ?: [NSNull null] forKey:[key isKindOfClass:[NSString class]] ? key : [key name]];
            }
            for (NSString *name in values) { id value = [values objectForKey:name]; [object setValue:value == [NSNull null] ? nil : value forKey:name]; }
        });
        if (!ids) return nil;
        NSBatchUpdateResult *result = [[[NSBatchUpdateResult alloc] init] autorelease];
        CDSet(result, @"resultType", [NSNumber numberWithUnsignedInteger:update.resultType]);
        CDSet(result, @"result", update.resultType == NSStatusOnlyResultType ? (id)[NSNumber numberWithBool:YES] : update.resultType == NSUpdatedObjectIDsResultType ? (id)ids : [NSNumber numberWithUnsignedInteger:ids.count]);
        return result;
    }
    CDReturnError(error, CDError(134091, @"This persistent store request type is not supported."));
    return nil;
}
+ (NSDictionary *)registeredStoreTypes {
    NSMutableDictionary *types = [NSMutableDictionary dictionaryWithObjectsAndKeys:
            [NSValue valueWithNonretainedObject:[NSPersistentStore class]], NSSQLiteStoreType,
            [NSValue valueWithNonretainedObject:[NSPersistentStore class]], NSInMemoryStoreType, nil];
    @synchronized (CDStoreClasses()) {
        for (NSString *type in CDStoreClasses())
            [types setObject:[NSValue valueWithNonretainedObject:[CDStoreClasses() objectForKey:type]] forKey:type];
    }
    return types;
}
+ (void)registerStoreClass:(Class)storeClass forStoreType:(NSString *)type {
    if (!type) return;
    @synchronized (CDStoreClasses()) {
        if (storeClass) [CDStoreClasses() setObject:storeClass forKey:type];
        else [CDStoreClasses() removeObjectForKey:type];
    }
}
+ (NSDictionary *)metadataForPersistentStoreOfType:(NSString *)type URL:(NSURL *)url options:(NSDictionary *)options error:(NSError **)error {
    (void)options;
    if (![type isEqualToString:NSSQLiteStoreType]) { CDReturnError(error, CDError(134000, @"Only SQLite store metadata can be read from a URL.")); return nil; }
    return [NSPersistentStore metadataForPersistentStoreWithURL:url error:error];
}
+ (BOOL)setMetadata:(NSDictionary *)metadata forPersistentStoreOfType:(NSString *)type URL:(NSURL *)url options:(NSDictionary *)options error:(NSError **)error {
    (void)options;
    if (![type isEqualToString:NSSQLiteStoreType]) return CDReturnError(error, CDError(134000, @"Only SQLite store metadata can be written to a URL."));
    return [NSPersistentStore setMetadata:metadata forPersistentStoreWithURL:url error:error];
}
+ (NSDictionary *)metadataForPersistentStoreOfType:(NSString *)type URL:(NSURL *)url error:(NSError **)error {
    return [self metadataForPersistentStoreOfType:type URL:url options:nil error:error];
}
+ (BOOL)setMetadata:(NSDictionary *)metadata forPersistentStoreOfType:(NSString *)type URL:(NSURL *)url error:(NSError **)error {
    return [self setMetadata:metadata forPersistentStoreOfType:type URL:url options:nil error:error];
}
- (BOOL)tryLock { return [CDGet(self, @"lock") tryLock]; }
- (NSManagedObjectID *)managedObjectIDFromUTF8String:(const char *)utf8string length:(NSUInteger)length {
    if (!utf8string || !length) return nil;
    NSString *string = [[[NSString alloc] initWithBytes:utf8string length:length encoding:NSUTF8StringEncoding] autorelease];
    NSURL *url = string ? [NSURL URLWithString:string] : nil;
    return url ? [self managedObjectIDForURIRepresentation:url] : nil;
}
+ (NSDictionary *)metadataForPersistentStoreWithURL:(NSURL *)url error:(NSError **)error {
    return [self metadataForPersistentStoreOfType:NSSQLiteStoreType URL:url options:nil error:error];
}
+ (NSManagedObjectModel *)cachedModelForPersistentStoreAtURL:(NSURL *)url options:(NSDictionary *)options error:(NSError **)error {
    (void)options;
    sqlite3 *db = NULL;
    NSManagedObjectModel *model = nil;
    if ((db = CDOpenForReading([url path]))) model = CDCachedModel(db);
    sqlite3_close(db);
    if (!model) CDReturnError(error, CDError(134100, @"The store has no model that can be read."));
    return model;
}
+ (NSDictionary *)elementsDerivedFromExternalRecordURL:(NSURL *)url {
    (void)url;
    return nil;
}
- (NSPersistentStore *)importStoreWithIdentifier:(NSString *)identifier fromExternalRecordsDirectory:(NSURL *)directory toURL:(NSURL *)url options:(NSDictionary *)options withType:(NSString *)type error:(NSError **)error {
    (void)identifier; (void)directory; (void)url; (void)options; (void)type;
    CDReturnError(error, CDError(134000, @"Importing Spotlight external records is not supported."));
    return nil;
}
+ (BOOL)removeUbiquitousContentAndPersistentStoreAtURL:(NSURL *)url options:(NSDictionary *)options error:(NSError **)error {
    (void)url; (void)options;
    return CDReturnError(error, CDError(134000, @"iCloud ubiquitous stores are not supported."));
}
- (NSPersistentStore *)migratePersistentStore:(NSPersistentStore *)store toURL:(NSURL *)url options:(NSDictionary *)options withType:(NSString *)type error:(NSError **)error {
    if (![self.persistentStores containsObject:store]) {
        CDReturnError(error, CDError(134080, @"The store is not attached to this coordinator."));
        return nil;
    }
    // The objects are written to the new store; contexts follow them there, then the old one goes.
    NSPersistentStore *moved = [self _finchAttachStoreWithType:type configuration:store.configurationName URL:url options:options error:error];
    if (!moved) return nil;
    NSArray *ids = CDCopyStoreContents(self, store, moved, error);
    if (ids && [moved isKindOfClass:[NSAtomicStore class]] && !ids.count && ![(NSAtomicStore *)moved save:error]) ids = nil;
    if (!ids) {
        [CDGet(self, @"stores") removeObject:moved];
        return nil;
    }
    CDTellStoresChanged(self, NSUUIDChangedPersistentStoresKey, [NSArray arrayWithObjects:store, moved, ids, nil]);
    return [self removePersistentStore:store error:error] ? moved : nil;
}
- (BOOL)destroyPersistentStoreAtURL:(NSURL *)url withType:(NSString *)type options:(NSDictionary *)options error:(NSError **)error {
    (void)options;
    if (![type isEqualToString:NSSQLiteStoreType]) return CDReturnError(error, CDError(134000, @"Only SQLite stores can be destroyed."));
    return CDDestroySQLite([url path], error);
}
- (BOOL)replacePersistentStoreAtURL:(NSURL *)destinationURL destinationOptions:(NSDictionary *)destinationOptions withPersistentStoreFromURL:(NSURL *)sourceURL sourceOptions:(NSDictionary *)sourceOptions storeType:(NSString *)type error:(NSError **)error {
    (void)destinationOptions; (void)sourceOptions;
    if (![type isEqualToString:NSSQLiteStoreType]) return CDReturnError(error, CDError(134000, @"Only SQLite stores can be replaced."));
    return CDReplaceSQLite([sourceURL path], [destinationURL path], error);
}
/* The coordinator's own queue: its blocks are run one after another. */
static char CDCoordinatorQueueKey;
- (dispatch_queue_t)_finchQueue {
    @synchronized(self) {
        dispatch_queue_t queue = CDGet(self, @"queue");
        if (!queue) {
            queue = dispatch_queue_create("NSPersistentStoreCoordinator", DISPATCH_QUEUE_SERIAL);
            dispatch_queue_set_specific(queue, &CDCoordinatorQueueKey, self, NULL);
            CDSet(self, @"queue", queue);
            dispatch_release(queue);
        }
        return queue;
    }
}
- (void)performBlock:(void (^)(void))block { if (block) dispatch_async([self _finchQueue], block); }
- (void)performBlockAndWait:(void (^NS_NOESCAPE NS_SWIFT_SENDABLE)(void))block {
    if (!block) return;
    if (dispatch_get_specific(&CDCoordinatorQueueKey) == self) block(); /* within another of its blocks */
    else dispatch_sync([self _finchQueue], block);
}
- (NSPersistentHistoryToken *)currentPersistentHistoryTokenFromStores:(NSArray *)stores { return CDCurrentHistoryToken(stores.count ? stores : self.persistentStores); }
- (BOOL)finishDeferredLightweightMigration:(NSError **)error {
    return CDReturnError(error, CDError(134110, @"Deferred lightweight migration is not supported."));
}
- (BOOL)finishDeferredLightweightMigrationTask:(NSError **)error {
    return CDReturnError(error, CDError(134110, @"Deferred lightweight migration is not supported."));
}
@end

BOOL CDStoreDelete(NSManagedObjectContext *context, NSManagedObject *object, NSError **error) {
    (void)context; (void)object; (void)error;
    return NO;
}
