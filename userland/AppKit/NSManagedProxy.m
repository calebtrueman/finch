/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * The object controllers' Core Data side: entity mode, fetching, and following the
 * context.
 *
 * A controller with an entity name (or made in a nib for one) is managed: it can only add,
 * insert and remove when it has a context, makes its new objects in the context, deletes
 * from it those it removes, and fills its content by fetching. After its first fetch it
 * follows the context: the entity's objects that appear or change so that they match the
 * predicate join the content, those that stop matching or are deleted leave it. A bound
 * controller doesn't fetch or follow: its content is what it's bound to.
 *
 * AppKit doesn't link Core Data: the classes are looked up, loading it when a controller
 * first needs one (whoever has a context has it loaded already).
 */
#import "NSController_Finch.h"
#import <CoreData/CoreData.h>
#include <dlfcn.h>

static Class
cd_class(NSString *name)
{
    Class c = NSClassFromString(name);
    if (c)
        return c;
    dlopen("/System/Library/Frameworks/CoreData.framework/CoreData", RTLD_LAZY | RTLD_GLOBAL);
    return NSClassFromString(name);
}

/* Core Data's string constants, as they're spelled in user infos and notifications. */
static NSString *const kObjectsDidChange = @"NSObjectsChangedInManagingContextNotification";
static NSString *const kStoresDidChange = @"NSPersistentStoreCoordinatorStoresDidChangeNotification";

#pragma mark - Lazily made objects

/* What a lazy fetch gives: the objects' IDs, each made an object when it's asked for. */
@interface _FinchLazyObjects : NSMutableArray {
    NSMutableArray *_items;
    NSManagedObjectContext *_context;
}
- (instancetype)_finchInitWithIDs:(NSArray *)ids context:(NSManagedObjectContext *)context;
@end

@implementation _FinchLazyObjects

- (instancetype)_finchInitWithIDs:(NSArray *)ids context:(NSManagedObjectContext *)context
{
    if ((self = [super init])) {
        _items = [ids mutableCopy];
        _context = [context retain];
    }
    return self;
}

- (void)dealloc
{
    [_items release];
    [_context release];
    [super dealloc];
}

- (NSUInteger)count { return [_items count]; }

- (id)objectAtIndex:(NSUInteger)index
{
    id item = [_items objectAtIndex:index];
    if (![item isKindOfClass:cd_class(@"NSManagedObjectID")])
        return item;
    id object = [_context objectWithID:item];
    if (object)
        [_items replaceObjectAtIndex:index withObject:object];
    return object ?: item;
}

- (void)insertObject:(id)object atIndex:(NSUInteger)index { [_items insertObject:object atIndex:index]; }
- (void)removeObjectAtIndex:(NSUInteger)index { [_items removeObjectAtIndex:index]; }
- (void)addObject:(id)object { [_items addObject:object]; }
- (void)removeLastObject { [_items removeLastObject]; }
- (void)replaceObjectAtIndex:(NSUInteger)index withObject:(id)object { [_items replaceObjectAtIndex:index withObject:object]; }
- (id)copyWithZone:(NSZone *)zone { return [[NSArray alloc] initWithArray:self]; }
- (id)mutableCopyWithZone:(NSZone *)zone { return [[_FinchLazyObjects alloc] _finchInitWithIDs:_items context:_context]; }

@end

#pragma mark - The proxy

@implementation _NSManagedProxy

@synthesize managedObjectContext = _managedObjectContext, entityName = _entityName, fetchPredicate = _fetchPredicate;

- (instancetype)initWithCoder:(NSCoder *)coder
{
    if ((self = [super init])) {
        _managedObjectContext = [[coder decodeObjectForKey:@"NSManagedObjectContext"] retain];
        _entityName = [[coder decodeObjectForKey:@"NSEntityName"] copy];
        _fetchPredicate = [[coder decodeObjectForKey:@"NSFetchPredicate"] copy];
    }
    return self;
}

/* (a context is only referred to: it's the nib's own object, when that has one) */
- (void)encodeWithCoder:(NSCoder *)coder
{
    if (_managedObjectContext)
        [coder encodeConditionalObject:_managedObjectContext forKey:@"NSManagedObjectContext"];
    if (_entityName)
        [coder encodeObject:_entityName forKey:@"NSEntityName"];
    if (_fetchPredicate)
        [coder encodeObject:_fetchPredicate forKey:@"NSFetchPredicate"];
}

- (void)dealloc
{
    [_managedObjectContext release];
    [_entityName release];
    [_fetchPredicate release];
    [super dealloc];
}

- (NSManagedObjectContext *)_finchContext
{
    if (!_managedObjectContext)
        [NSException raise:NSInternalInconsistencyException format:@"Cannot perform operation without a managed object context"];
    return _managedObjectContext;
}

- (NSManagedObjectModel *)_finchModel
{
    NSManagedObjectContext *c = [self _finchContext];
    while (c && ![c persistentStoreCoordinator])
        c = [c parentContext];
    return [[c persistentStoreCoordinator] managedObjectModel];
}

- (NSEntityDescription *)_finchEntity
{
    NSEntityDescription *e = _entityName ? [[[self _finchModel] entitiesByName] objectForKey:_entityName] : ([self _finchContext], nil);
    if (!e)
        [NSException raise:NSInternalInconsistencyException
                    format:@"Cannot perform operation since entity with name '%@' cannot be found", _entityName];
    return e;
}

/* (the entity itself or one derived from it) */
- (BOOL)_finchEntityUsable:(NSEntityDescription *)entity
{
    for (NSEntityDescription *e = entity; e; e = [e superentity])
        if ([[e name] isEqualToString:_entityName])
            return YES;
    return NO;
}

- (NSFetchRequest *)_finchRequestWithSortDescriptors:(NSArray *)descriptors limit:(NSUInteger)limit
{
    NSEntityDescription *entity = [self _finchEntity];
    NSFetchRequest *r = [[[cd_class(@"NSFetchRequest") alloc] init] autorelease];
    [r setEntity:entity];
    [r setPredicate:_fetchPredicate];
    [r setSortDescriptors:descriptors ?: @[]];
    if (limit)
        [r setFetchLimit:limit];
    if ([_controller usesLazyFetching]) {
        [r setResultType:NSManagedObjectIDResultType];
        [r setIncludesPropertyValues:NO];
    }
    return r;
}

/* A store sorts by its attributes' own order. */
- (NSArray *)_finchUsableSortDescriptors:(NSArray *)descriptors
{
    NSDictionary *attributes = [descriptors count] ? [[self _finchEntity] attributesByName] : nil;
    NSMutableArray *usable = [NSMutableArray array];
    for (NSSortDescriptor *d in descriptors) {
        NSAttributeDescription *a = [d key] ? [attributes objectForKey:[d key]] : nil;
        SEL s = [d selector];
        BOOL plain = s == @selector(compare:) || s == @selector(caseInsensitiveCompare:);
        if (!a || [a isTransient] || !plain || [d class] != [NSSortDescriptor class])
            break;
        [usable addObject:d];
    }
    return usable;
}

- (id)_finchNewObjectOfEntity:(NSEntityDescription *)entity
{
    NSManagedObjectContext *context = [self _finchContext];
    Class base = cd_class(@"NSManagedObject"), c = NSClassFromString([entity managedObjectClassName]);
    if (![c isSubclassOfClass:base])
        c = base;
    return [(NSManagedObject *)[c alloc] initWithEntity:entity insertIntoManagedObjectContext:context];
}

- (NSArray *)_finchObjectsFromFetch:(NSArray *)results
{
    if (![[results firstObject] isKindOfClass:cd_class(@"NSManagedObjectID")])
        return results;
    return [[[_FinchLazyObjects alloc] _finchInitWithIDs:results context:_managedObjectContext] autorelease];
}

@end

#pragma mark - Relationships

void
FinchMutateRelationship(id object, NSString *keyPath, id value, void (^change)(NSMutableArray *objects))
{
    BOOL ordered = [value isKindOfClass:[NSOrderedSet class]];
    NSArray *before = ordered ? [[[value array] copy] autorelease] : [value allObjects];
    NSMutableArray *after = [NSMutableArray arrayWithArray:before];
    change(after);
    id target = ordered ? (id)[object mutableOrderedSetValueForKeyPath:keyPath] : (id)[object mutableSetValueForKeyPath:keyPath];
    for (id o in before)
        if ([after indexOfObjectIdenticalTo:o] == NSNotFound)
            [target removeObject:o];
    for (NSUInteger i = 0; i < [after count]; i++) {
        id o = [after objectAtIndex:i];
        if ([before indexOfObjectIdenticalTo:o] != NSNotFound)
            continue;
        if (ordered)
            [(NSMutableOrderedSet *)target insertObject:o atIndex:MIN(i, [(NSMutableOrderedSet *)target count])];
        else
            [target addObject:o];
    }
}

#pragma mark - The controllers' methods

@implementation NSObjectController (NSManagedController)

- (NSManagedObjectContext *)managedObjectContext { return [[self _finchManagedProxyIfAny] managedObjectContext]; }
- (NSString *)entityName { return [[self _finchManagedProxyIfAny] entityName]; }
- (NSPredicate *)fetchPredicate { return [[self _finchManagedProxyIfAny] fetchPredicate]; }

- (void)setManagedObjectContext:(NSManagedObjectContext *)context
{
    if (context == [self managedObjectContext])
        return;
    NSMutableArray *keys = [[[self _finchEditableKeys] mutableCopy] autorelease]; /* (what can be done) */
    [keys removeObject:@"editable"];
    for (NSString *k in [keys reverseObjectEnumerator])
        [self willChangeValueForKey:k];
    BOOL reload = [self _finchHasFetched] && ![self _finchContentIsBound];
    [self _finchFollowContext:NO];
    if (reload)
        [self setContent:nil];
    [[self _finchManagedProxy] setManagedObjectContext:context];
    [self _finchFollowContext:YES];
    for (NSString *k in keys)
        [self didChangeValueForKey:k];
    if (context && [self automaticallyPreparesContent] && [self _finchIsManaged] && ![self _finchContentIsBound])
        [self fetch:nil];
}

- (void)setEntityName:(NSString *)name { [[self _finchManagedProxy] setEntityName:name]; }

- (void)setFetchPredicate:(NSPredicate *)predicate
{
    [[self _finchManagedProxy] setFetchPredicate:predicate];
    if ([self _finchFollowsContext])
        [self fetch:nil];
}

- (BOOL)_finchCanModifyManagedContent { return ![self _finchIsManaged] || [self managedObjectContext] != nil; }
- (BOOL)_finchFollowsContext { return [self _finchHasFetched] && ![self _finchContentIsBound]; }

- (BOOL)_finchDeletesRemovedObjects
{
    if (![self _finchContentIsBound])
        return [self _finchIsManaged];
    for (NSString *name in @[ NSContentArrayBinding, NSContentSetBinding, NSContentObjectBinding ]) {
        _FinchBinding *b = FinchBindingFor(self, name);
        id deletes = [(b ? b->_options : nil) objectForKey:NSDeletesObjectsOnRemoveBindingsOption];
        if ([deletes respondsToSelector:@selector(boolValue)] && [deletes boolValue])
            return YES;
    }
    return NO;
}

- (void)_finchDeleteObjects:(NSArray *)objects
{
    for (id o in objects)
        if ([o isKindOfClass:cd_class(@"NSManagedObject")])
            [[(NSManagedObject *)o managedObjectContext] deleteObject:o];
}

#pragma mark Fetching

- (NSFetchRequest *)defaultFetchRequest { return [[self _finchManagedProxy] _finchRequestWithSortDescriptors:nil limit:1]; }
- (NSArray *)_finchPrefetchKeyPaths { return nil; }

/* (bound content isn't fetched; the fetch waits for the run loop, as add: does) */
- (IBAction)fetch:(id)sender
{
    if ([self _finchContentIsBound] || ![self commitEditing])
        return;
    [self performSelector:@selector(_finchDeferredFetch) withObject:nil afterDelay:0];
}

- (void)_finchDeferredFetch
{
    NSError *error = nil;
    if (![self fetchWithRequest:nil merge:NO error:&error] && error)
        [NSApp presentError:error];
}

- (BOOL)fetchWithRequest:(NSFetchRequest *)request merge:(BOOL)merge error:(NSError **)error
{
    _NSManagedProxy *proxy = [self _finchManagedProxy];
    NSManagedObjectContext *context = [proxy _finchContext];
    if (!request)
        request = [self defaultFetchRequest];
    NSEntityDescription *entity = [request entity];
    if (!entity && [request entityName])
        entity = [[[proxy _finchModel] entitiesByName] objectForKey:[request entityName]];
    if ([proxy entityName] && ![proxy _finchEntityUsable:entity])
        [NSException raise:NSInternalInconsistencyException
                    format:@"Entity of fetch request %@ not consistent with controller configuration", request];
    NSArray *prefetch = [self _finchPrefetchKeyPaths];
    if (prefetch && ![[request relationshipKeyPathsForPrefetching] count] && [request resultType] == NSManagedObjectResultType)
        [request setRelationshipKeyPathsForPrefetching:prefetch];
    NSArray *results = [context executeFetchRequest:request error:error];
    if (!results)
        return NO;
    [self _finchSetHasFetched];
    [self _finchFollowContext:YES];
    [self _finchSetFetched:[proxy _finchObjectsFromFetch:results] merge:merge];
    return YES;
}

/* (a merge that finds nothing keeps the object there is) */
- (void)_finchSetFetched:(NSArray *)objects merge:(BOOL)merge
{
    id first = [objects firstObject];
    if (first || !merge)
        [self setContent:first];
}

#pragma mark Following the context

- (void)_finchFollowContext:(BOOL)on
{
    NSNotificationCenter *center = [NSNotificationCenter defaultCenter];
    [center removeObserver:self name:kObjectsDidChange object:nil];
    [center removeObserver:self name:kStoresDidChange object:nil];
    NSManagedObjectContext *context = [self managedObjectContext];
    if (!on || !context || ![self _finchHasFetched])
        return;
    [center addObserver:self selector:@selector(_finchContextChanged:) name:kObjectsDidChange object:context];
    if ([context persistentStoreCoordinator])
        [center addObserver:self selector:@selector(_finchStoresChanged:) name:kStoresDidChange object:[context persistentStoreCoordinator]];
}

- (void)_finchContextChanged:(NSNotification *)note
{
    if (![self _finchFollowsContext])
        return;
    NSDictionary *info = [note userInfo];
    if ([info objectForKey:@"invalidatedAll"]) {
        [self setContent:nil];
        return;
    }
    _NSManagedProxy *proxy = [self _finchManagedProxy];
    NSPredicate *predicate = [proxy fetchPredicate];
    NSMutableSet *in = [NSMutableSet set], *out = [NSMutableSet set], *again = [NSMutableSet set];
    for (NSString *key in @[ @"inserted", @"updated", @"refreshed", @"invalidated" ])
        for (NSManagedObject *o in [info objectForKey:key]) {
            if (![proxy _finchEntityUsable:[o entity]] || [o isDeleted])
                continue;
            if (!predicate || [predicate evaluateWithObject:o]) {
                [in addObject:o];
                if ([key isEqualToString:@"refreshed"] || [key isEqualToString:@"invalidated"])
                    [again addObject:o];
            } else if ([key isEqualToString:@"updated"]) {
                [out addObject:o];
            }
        }
    for (NSManagedObject *o in [info objectForKey:@"deleted"])
        if ([proxy _finchEntityUsable:[o entity]])
            [out addObject:o];
    if ([in count] || [out count])
        [self _finchMatchingInserted:in deleted:out refreshed:again];
}

/* A store came: what it has joins the content. */
- (void)_finchStoresChanged:(NSNotification *)note
{
    NSArray *added = [[note userInfo] objectForKey:@"added"];
    if (![added count] || ![self _finchFollowsContext])
        return;
    NSFetchRequest *r = [self defaultFetchRequest];
    [r setAffectedStores:added];
    [self fetchWithRequest:r merge:YES error:NULL];
}

- (void)_finchMatchingInserted:(NSSet *)inserted deleted:(NSSet *)deleted refreshed:(NSSet *)refreshed
{
    id content = [self _finchStoredContent];
    if (![self _finchHoldsCollection]) {
        if (content && [deleted containsObject:content])
            [self setContent:[inserted anyObject]];
        else if (!content && [inserted count])
            [self setContent:[inserted anyObject]];
        else if (content && [refreshed containsObject:content])
            [self _finchPostAllChanged];
        return;
    }
    NSMutableArray *now = [content isKindOfClass:[_FinchLazyObjects class]] ? [[content mutableCopy] autorelease]
                                                                           : [NSMutableArray arrayWithArray:FinchContentArray(content)];
    NSSet *there = [NSSet setWithArray:now];
    BOOL changed = NO;
    for (id o in deleted)
        if ([there containsObject:o]) {
            [now removeObjectIdenticalTo:o];
            changed = YES;
        }
    for (id o in inserted)
        if (![there containsObject:o]) {
            [now addObject:o];
            changed = YES;
        }
    if (changed)
        [self setContent:now];
    else if ([refreshed intersectsSet:there])
        [self _finchPostAllChanged];
}

@end
