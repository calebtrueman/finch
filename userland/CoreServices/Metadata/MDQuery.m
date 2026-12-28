/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * MDQuery (MDQuery.h) without an index: a query walks the directories it's to search and asks every item for the
 * attributes in its expression (MDExpression.m). Hidden files and the insides of packages are left out, as Spotlight
 * leaves them out. "The computer" is /Applications, /System/Applications, /Library and /Users, as NSMetadataQuery's.
 *
 * What a query found is given to it on the run loop it was started on, or its dispatch queue, in batches; the
 * notifications are posted there too. With kMDQueryWantsUpdates the directories walked are then watched, up to
 * kMostWatched of them: files that come, go or are renamed there change the results. (Finch's FSEvents tells of
 * directories only, so a file whose contents change is noticed with the next change to its directory.)
 */
#import "Metadata_Finch.h"

enum { kMostWatched = 512 };

/* A result: its item, and what the query's functions made of it once somebody asked. */
@interface FinchMDResult : NSObject {
@public
    NSString *path;
    MDItemRef item;
    const void *object;
    BOOL made;
    NSMutableDictionary *values;
}
@end

@implementation FinchMDResult
- (void)dealloc
{
    [path release];
    [values release];
    CFRelease(item);
    [super dealloc];
}
@end

@interface FinchMDQuery : NSObject {
@public
    MDQueryRef ref; /* not retained; NULL once it's gone */
    NSString *string;
    FinchMDExpression *expression;
    NSArray<NSString *> *listed, *sorting, *order;
    NSMutableDictionary<NSString *, NSNumber *> *sortFlags;
    NSArray *scopes;         /* paths */
    NSSet<NSString *> *only; /* paths, for a query for items */
    MDQueryBatchingParams batching;
    CFIndex most;
    MDQueryCreateResultFunction makeResult;
    void *resultContext;
    CFArrayCallBacks resultCalls;
    MDQueryCreateValueFunction makeValue;
    void *valueContext;
    CFArrayCallBacks valueCalls;
    MDQuerySortComparatorFunction compare;
    void *compareContext;
    CFComparisonResult (^compareBlock)(const CFTypeRef[], const CFTypeRef[]);

    NSRecursiveLock *lock;
    NSMutableArray<FinchMDResult *> *results, *pending;
    BOOL executed, stopped, walked, finishing, complete, wantsUpdates;
    NSUInteger disabled;
    /* where it's told */
    CFRunLoopRef loop;
    CFRunLoopSourceRef source;
    dispatch_queue_t queue;
    /* updates */
    dispatch_queue_t watcher;
    FSEventStreamRef stream;
    NSMutableSet<NSString *> *directories, *changedDirectories;
}
@end

struct __MDQuery {
    uintptr_t isa;
    uint64_t info;
    FinchMDQuery *query;
};

#define Q(ref) (((struct __MDQuery *)(ref))->query)

#pragma mark - Walking

static BOOL
is_package(NSURL *url)
{
    NSNumber *package = nil;
    return [url getResourceValue:&package forKey:NSURLIsPackageKey error:NULL] && package.boolValue;
}

@implementation FinchMDQuery

- (void)dealloc
{
    for (FinchMDResult *result in results)
        if (result->made && resultCalls.release)
            resultCalls.release(NULL, result->object);
    [string release];
    [expression release];
    [listed release];
    [sorting release];
    [order release];
    [sortFlags release];
    [scopes release];
    [only release];
    [compareBlock release];
    [lock release];
    [results release];
    [pending release];
    [directories release];
    [changedDirectories release];
    if (loop)
        CFRelease(loop);
    if (queue)
        dispatch_release(queue);
    if (watcher)
        dispatch_release(watcher);
    [super dealloc];
}

/* The result for a file, if it matches. */
- (FinchMDResult *)resultFor:(NSString *)path
{
    MDItemRef item = MDItemCreate(NULL, (CFStringRef)path);
    if (!item)
        return nil;
    if (![expression matchesItem:item]) {
        CFRelease(item);
        return nil;
    }
    FinchMDResult *result = [[[FinchMDResult alloc] init] autorelease];
    result->path = [(NSString *)MDItemCopyAttribute(item, kMDItemPath) ?: path retain];
    result->item = item;
    return result;
}

/* Every file in a directory, and in those under it, until the block says no. */
- (void)walk:(NSString *)directory each:(BOOL (^)(NSString *path))each
{
    @synchronized(directories) {
        [directories addObject:directory];
    }
    NSURL *top = [NSURL fileURLWithPath:directory isDirectory:YES];
    NSDirectoryEnumerator *all = [[NSFileManager defaultManager] enumeratorAtURL:top includingPropertiesForKeys:@[NSURLIsDirectoryKey, NSURLIsPackageKey]
                                                                         options:NSDirectoryEnumerationSkipsHiddenFiles | NSDirectoryEnumerationSkipsPackageDescendants
                                                                    errorHandler:^BOOL(NSURL *url, NSError *error) { return YES; }];
    for (;;) {
        @autoreleasepool {
            NSURL *url = all.nextObject;
            if (!url || stopped)
                return;
            NSNumber *isDirectory = nil;
            if (wantsUpdates && [url getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:NULL] && isDirectory.boolValue && !is_package(url))
                @synchronized(directories) {
                    [directories addObject:url.path];
                }
            if (!each(url.path))
                return;
        }
    }
}

- (void)gather
{
    NSMutableSet *seen = [NSMutableSet set];
    CFAbsoluteTime __block told = CFAbsoluteTimeGetCurrent();
    size_t __block limit = batching.first_max_num, wait = batching.first_max_ms;
    BOOL (^consider)(NSString *) = ^BOOL(NSString *path) {
        if (stopped)
            return NO;
        FinchMDResult *result = [self resultFor:path];
        if (!result || [seen containsObject:result->path])
            return YES;
        [seen addObject:result->path];
        [lock lock];
        [pending addObject:result];
        size_t waiting = pending.count;
        [lock unlock];
        CFAbsoluteTime now = CFAbsoluteTimeGetCurrent();
        if (waiting >= MAX(limit, 1) || (now - told) * 1000 >= wait) {
            told = now, limit = batching.progress_max_num, wait = batching.progress_max_ms;
            [self tell];
        }
        return !most || (CFIndex)seen.count < most;
    };
    if (only) {
        for (NSString *path in [only.allObjects sortedArrayUsingSelector:@selector(compare:)])
            if (!consider(path))
                break;
        return;
    }
    for (NSString *scope in scopes) {
        [self walk:scope each:consider];
        if (stopped || (most && (CFIndex)seen.count >= most))
            break;
    }
}

#pragma mark - Results

- (CFTypeRef)value:(NSString *)name of:(FinchMDResult *)result
{
    if (!result->values)
        result->values = [[NSMutableDictionary alloc] init];
    id value = result->values[name];
    if (!value) {
        value = [(id)MDItemCopyAttribute(result->item, (CFStringRef)name) autorelease] ?: [NSNull null];
        result->values[name] = value;
    }
    return value == [NSNull null] ? NULL : (CFTypeRef)value;
}

static CFComparisonResult
compare_values(id a, id b)
{
    if (!a || !b)
        return a ? kCFCompareGreaterThan : b ? kCFCompareLessThan : kCFCompareEqualTo;
    if ([a isKindOfClass:[NSArray class]] && [b isKindOfClass:[NSArray class]])
        return compare_values([a firstObject], [b firstObject]);
    if ([a isKindOfClass:[NSString class]] && [b isKindOfClass:[NSString class]])
        return CFStringCompare((CFStringRef)a, (CFStringRef)b, kCFCompareNonliteral | kCFCompareLocalized | kCFCompareNumerically);
    if ([a isKindOfClass:[NSData class]] && [b isKindOfClass:[NSData class]]) {
        int order = memcmp([a bytes], [b bytes], MIN([a length], [b length])) ?: ([a length] > [b length]) - ([a length] < [b length]);
        return (CFComparisonResult)((order > 0) - (order < 0));
    }
    if (([a isKindOfClass:[NSNumber class]] && [b isKindOfClass:[NSNumber class]]) || ([a isKindOfClass:[NSDate class]] && [b isKindOfClass:[NSDate class]]))
        return (CFComparisonResult)[a compare:b];
    return kCFCompareEqualTo;
}

/* (with the lock) */
- (void)sort
{
    if (!sorting.count)
        return;
    NSUInteger count = sorting.count;
    [results sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(FinchMDResult *a, FinchMDResult *b) {
        if (compare || compareBlock) {
            CFTypeRef x[count], y[count];
            for (NSUInteger i = 0; i < count; i++)
                x[i] = [self value:sorting[i] of:a], y[i] = [self value:sorting[i] of:b];
            return (NSComparisonResult)(compareBlock ? compareBlock(x, y) : compare(x, y, compareContext));
        }
        for (NSString *name in order) {
            CFComparisonResult r = compare_values((id)[self value:name of:a], (id)[self value:name of:b]);
            if (r)
                return (NSComparisonResult)(sortFlags[name].unsignedIntValue & kMDQueryReverseSortOrderFlag ? -r : r);
        }
        return NSOrderedSame;
    }];
}

- (const void *)objectOf:(FinchMDResult *)result
{
    if (!makeResult && !result->made)
        return result->item;
    if (!result->made) {
        result->object = makeResult(ref, result->item, resultContext);
        result->made = result->object != NULL;
    }
    return result->object;
}

#pragma mark - Telling

static void perform(void *info) { [(FinchMDQuery *)info deliver]; }

/* Have what's waiting delivered where the query was started. */
- (void)tell
{
    if (queue) {
        dispatch_async(queue, ^{
            [self deliver];
        });
        return;
    }
    [lock lock];
    if (source) {
        CFRunLoopSourceSignal(source);
        CFRunLoopWakeUp(loop);
    }
    [lock unlock];
}

- (void)post:(CFStringRef)name info:(NSDictionary *)info
{
    CFNotificationCenterPostNotification(CFNotificationCenterGetLocalCenter(), name, ref, (CFDictionaryRef)info, true);
}

- (void)leaveLoop
{
    [lock lock];
    if (source) {
        CFRunLoopSourceInvalidate(source);
        CFRelease(source);
        source = NULL;
    }
    [lock unlock];
}

- (void)deliver
{
    [lock lock];
    if (!ref || disabled) { /* (told again when updates are back) */
        [lock unlock];
        return;
    }
    MDQueryRef kept = (MDQueryRef)CFRetain(ref);
    BOOL news = pending.count > 0, finished = walked && !finishing && !stopped;
    [results addObjectsFromArray:pending];
    [pending removeAllObjects];
    if (news)
        [self sort];
    if (finished)
        finishing = YES;
    [lock unlock];
    if (news || finished)
        [self post:kMDQueryProgressNotification info:nil];
    if (finished) {
        if (!stopped) { /* (somebody told of the progress may have) */
            complete = YES;
            [self post:kMDQueryDidFinishNotification info:nil];
        }
        if (wantsUpdates && !stopped)
            [self watch];
        else
            [self leaveLoop];
        CFRelease(kept); /* the one taken for the search */
    } else if (complete) {
        [self update];
    }
    CFRelease(kept);
}

#pragma mark - Updates

static void
changed(ConstFSEventStreamRef stream, void *info, size_t count, void *paths, const FSEventStreamEventFlags flags[], const FSEventStreamEventId ids[])
{
    FinchMDQuery *query = info;
    @synchronized(query->directories) {
        for (NSString *path in (NSArray *)paths)
            [query->changedDirectories addObject:[path hasSuffix:@"/"] && path.length > 1 ? [path substringToIndex:path.length - 1] : path];
    }
    [query tell];
}

- (void)unwatch
{
    [lock lock];
    FSEventStreamRef old = stream;
    stream = NULL;
    [lock unlock];
    if (old) {
        FSEventStreamStop(old);
        FSEventStreamInvalidate(old);
        FSEventStreamRelease(old);
    }
}

- (void)watch
{
    [self unwatch];
    NSArray *paths;
    @synchronized(directories) {
        if (only)
            for (NSString *path in only)
                [directories addObject:path.stringByDeletingLastPathComponent];
        paths = [directories.allObjects sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) { /* the outer ones first */
            return a.length < b.length ? NSOrderedAscending : a.length > b.length ? NSOrderedDescending : [a compare:b];
        }];
    }
    if (paths.count > kMostWatched)
        paths = [paths subarrayWithRange:NSMakeRange(0, kMostWatched)];
    if (!watcher)
        watcher = dispatch_queue_create("finch.mdquery.updates", NULL);
    FSEventStreamContext context = {0, self, CFRetain, CFRelease, NULL};
    [lock lock];
    stream = FSEventStreamCreate(NULL, changed, &context, (CFArrayRef)paths, kFSEventStreamEventIdSinceNow, batching.update_max_ms / 1000.0,
                                 kFSEventStreamCreateFlagUseCFTypes);
    if (stream) {
        FSEventStreamSetDispatchQueue(stream, watcher);
        FSEventStreamStart(stream);
    }
    [lock unlock];
}

/* Look again at the directories that changed. */
- (void)update
{
    NSSet *look;
    NSUInteger known;
    @synchronized(directories) {
        look = [[changedDirectories copy] autorelease];
        [changedDirectories removeAllObjects];
        known = directories.count;
    }
    if (!look.count || stopped)
        return;
    NSMutableDictionary<NSString *, FinchMDResult *> *old = [NSMutableDictionary dictionary];
    [lock lock];
    for (FinchMDResult *result in results)
        old[result->path] = result;
    [lock unlock];
    NSMutableArray<FinchMDResult *> *added = [NSMutableArray array], *altered = [NSMutableArray array], *removed = [NSMutableArray array];
    NSMutableSet *seen = [NSMutableSet set];
    BOOL (^consider)(NSString *) = ^BOOL(NSString *path) {
        if (only && ![only containsObject:path])
            return YES;
        FinchMDResult *now = [self resultFor:path];
        if (!now || [seen containsObject:now->path])
            return YES;
        [seen addObject:now->path];
        FinchMDResult *before = old[now->path];
        if (!before) {
            [added addObject:now];
        } else if (before->values.count) {
            /* (only what the query was asked for is known from before) */
            BOOL differs = NO;
            for (NSString *name in before->values) {
                id value = (id)[self value:name of:now] ?: [NSNull null];
                differs = differs || ![before->values[name] isEqual:value];
            }
            if (differs) {
                [before->values setDictionary:now->values];
                [altered addObject:before];
            }
        }
        return YES;
    };
    for (NSString *directory in look) {
        NSURL *url = [NSURL fileURLWithPath:directory isDirectory:YES];
        for (NSURL *child in [[NSFileManager defaultManager] contentsOfDirectoryAtURL:url includingPropertiesForKeys:@[NSURLIsDirectoryKey, NSURLIsPackageKey]
                                                                              options:NSDirectoryEnumerationSkipsHiddenFiles error:NULL]) {
            consider(child.path);
            NSNumber *isDirectory = nil;
            [child getResourceValue:&isDirectory forKey:NSURLIsDirectoryKey error:NULL];
            BOOL isNew;
            @synchronized(directories) {
                isNew = isDirectory.boolValue && !is_package(child) && ![directories containsObject:child.path];
            }
            if (isNew && !only)
                [self walk:child.path each:consider];
        }
    }
    for (FinchMDResult *result in old.allValues) {
        if ([seen containsObject:result->path])
            continue;
        BOOL looked = [look containsObject:result->path.stringByDeletingLastPathComponent];
        if (looked || access(result->path.fileSystemRepresentation, F_OK))
            [removed addObject:result];
    }
    @synchronized(directories) {
        for (NSString *directory in directories.allObjects)
            if (access(directory.fileSystemRepresentation, F_OK))
                [directories removeObject:directory];
        known = known == directories.count;
    }
    if (!known)
        [self watch];
    if (!added.count && !altered.count && !removed.count)
        return;
    NSArray *(^objects)(NSArray *, BOOL) = ^NSArray *(NSArray *of, BOOL all) {
        CFMutableArrayRef made = CFArrayCreateMutable(NULL, 0, makeResult ? &resultCalls : &kCFTypeArrayCallBacks);
        for (FinchMDResult *result in of)
            if (all || result->made || !makeResult)
                CFArrayAppendValue(made, [self objectOf:result]);
        return [(NSArray *)made autorelease];
    };
    [lock lock];
    [results removeObjectsInArray:removed];
    [results addObjectsFromArray:added];
    [self sort];
    [lock unlock];
    CFMutableDictionaryRef info = CFDictionaryCreateMutable(NULL, 0, &kCFTypeDictionaryKeyCallBacks, &kCFTypeDictionaryValueCallBacks);
    CFDictionarySetValue(info, kMDQueryUpdateAddedItems, objects(added, YES));
    CFDictionarySetValue(info, kMDQueryUpdateChangedItems, objects(altered, NO));
    CFDictionarySetValue(info, kMDQueryUpdateRemovedItems, objects(removed, NO));
    [self post:kMDQueryDidUpdateNotification info:(NSDictionary *)info];
    CFRelease(info);
    for (FinchMDResult *result in removed)
        if (result->made && resultCalls.release)
            resultCalls.release(NULL, result->object);
}

@end

#pragma mark - The type

static void
query_finalize(CFTypeRef cf)
{
    FinchMDQuery *query = Q(cf);
    query->stopped = YES;
    [query->lock lock];
    query->ref = NULL;
    [query->lock unlock];
    [query unwatch];
    [query leaveLoop];
    [query release];
}

static CFStringRef
query_description(CFTypeRef cf)
{
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("<MDQuery: %p %@>"), cf, Q(cf)->string);
}

static const FinchCFRuntimeClass query_class = {0, "MDQuery", NULL, NULL, query_finalize, NULL, NULL, NULL, query_description, NULL, NULL, 0};

CFTypeID
MDQueryGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        type = _CFRuntimeRegisterClass(&query_class);
    });
    return type;
}

/* A directory by its real path, as items and events have it. */
static NSArray *
real_path(NSString *path)
{
    char real[PATH_MAX];
    return realpath(path.fileSystemRepresentation, real) ? @[[NSString stringWithUTF8String:real]] : @[];
}

static NSArray *
scope_paths(id scope)
{
    if ([scope isKindOfClass:[NSURL class]])
        return [scope isFileURL] ? real_path([scope path]) : @[];
    if ([scope isEqual:(id)kMDQueryScopeHome])
        return real_path(NSHomeDirectory());
    if ([scope isEqual:(id)kMDQueryScopeComputer] || [scope isEqual:(id)kMDQueryScopeComputerIndexed] || [scope isEqual:(id)kMDQueryScopeAllIndexed])
        return @[@"/Applications", @"/System/Applications", @"/Library", @"/Users"];
    return [scope isKindOfClass:[NSString class]] && [scope hasPrefix:@"/"] ? real_path(scope) : @[];
}

static MDQueryRef
create(CFAllocatorRef allocator, CFStringRef string, CFArrayRef listed, CFArrayRef sorting)
{
    FinchMDExpression *expression = string ? [FinchMDExpression expressionWithString:(NSString *)string] : nil;
    if (!expression)
        return NULL;
    struct __MDQuery *made = (struct __MDQuery *)_CFRuntimeCreateInstance(allocator, MDQueryGetTypeID(), sizeof(struct __MDQuery) - 2 * sizeof(uint64_t), NULL);
    if (!made)
        return NULL;
    FinchMDQuery *query = made->query = [[FinchMDQuery alloc] init];
    query->ref = (MDQueryRef)made;
    query->string = [(NSString *)string copy];
    query->expression = [expression retain];
    query->listed = [(NSArray *)listed ?: @[] copy];
    query->sorting = [(NSArray *)sorting ?: @[] copy];
    query->order = [query->sorting retain];
    query->sortFlags = [[NSMutableDictionary alloc] init];
    query->scopes = [scope_paths((id)kMDQueryScopeComputer) retain];
    query->batching = (MDQueryBatchingParams){5000, 200, 50000, 1000, 5000, 1000};
    query->lock = [[NSRecursiveLock alloc] init];
    query->results = [[NSMutableArray alloc] init];
    query->pending = [[NSMutableArray alloc] init];
    query->directories = [[NSMutableSet alloc] init];
    query->changedDirectories = [[NSMutableSet alloc] init];
    return (MDQueryRef)made;
}

MDQueryRef
MDQueryCreate(CFAllocatorRef allocator, CFStringRef string, CFArrayRef listed, CFArrayRef sorting)
{
    @autoreleasepool {
        return create(allocator, string, listed, sorting);
    }
}

MDQueryRef
MDQueryCreateSubset(CFAllocatorRef allocator, MDQueryRef parent, CFStringRef string, CFArrayRef listed, CFArrayRef sorting)
{
    @autoreleasepool {
        MDQueryRef made = parent ? create(allocator, string, listed, sorting) : NULL;
        if (made) {
            FinchMDQuery *query = Q(made), *of = Q(parent);
            FinchMDExpression *own = query->expression;
            query->expression = [[FinchMDExpression expression:of->expression and:own] retain];
            [own release];
            [query->scopes release];
            query->scopes = [of->scopes retain];
            query->only = [of->only retain];
        }
        return made;
    }
}

MDQueryRef
MDQueryCreateForItems(CFAllocatorRef allocator, CFStringRef string, CFArrayRef listed, CFArrayRef sorting, CFArrayRef items)
{
    @autoreleasepool {
        MDQueryRef made = create(allocator, string, listed, sorting);
        if (made) {
            NSMutableSet *paths = [NSMutableSet set];
            for (id item in (NSArray *)items) {
                NSString *path = CFGetTypeID((CFTypeRef)item) == MDItemGetTypeID() ? [(id)MDItemCopyAttribute((MDItemRef)item, kMDItemPath) autorelease] : nil;
                if (path)
                    [paths addObject:path];
            }
            Q(made)->only = [paths copy];
        }
        return made;
    }
}

CFStringRef MDQueryCopyQueryString(MDQueryRef query) { return (CFStringRef)[Q(query)->string retain]; }
CFArrayRef MDQueryCopyValueListAttributes(MDQueryRef query) { return (CFArrayRef)[Q(query)->listed retain]; }
CFArrayRef MDQueryCopySortingAttributes(MDQueryRef query) { return (CFArrayRef)[Q(query)->sorting retain]; }

#pragma mark - What a query is told

MDQueryBatchingParams MDQueryGetBatchingParameters(MDQueryRef query) { return Q(query)->batching; }
void MDQuerySetBatchingParameters(MDQueryRef query, MDQueryBatchingParams parameters) { Q(query)->batching = parameters; }

void
MDQuerySetCreateResultFunction(MDQueryRef query, MDQueryCreateResultFunction function, void *context, const CFArrayCallBacks *calls)
{
    FinchMDQuery *q = Q(query);
    q->makeResult = function;
    q->resultContext = context;
    q->resultCalls = calls ? *calls : (CFArrayCallBacks){0};
}

void
MDQuerySetCreateValueFunction(MDQueryRef query, MDQueryCreateValueFunction function, void *context, const CFArrayCallBacks *calls)
{
    FinchMDQuery *q = Q(query);
    q->makeValue = function;
    q->valueContext = context;
    q->valueCalls = calls ? *calls : (CFArrayCallBacks){0};
}

void
MDQuerySetDispatchQueue(MDQueryRef query, dispatch_queue_t queue)
{
    if (queue)
        dispatch_retain(queue);
    if (Q(query)->queue)
        dispatch_release(Q(query)->queue);
    Q(query)->queue = queue;
}

void
MDQuerySetSearchScope(MDQueryRef query, CFArrayRef scopes, OptionBits options)
{
    @autoreleasepool {
        NSMutableArray *paths = [NSMutableArray array];
        for (id scope in (NSArray *)scopes)
            [paths addObjectsFromArray:scope_paths(scope)];
        [Q(query)->scopes release];
        Q(query)->scopes = [paths copy];
    }
}

void MDQuerySetMaxCount(MDQueryRef query, CFIndex most) { Q(query)->most = most; }

static void
sort_again(FinchMDQuery *query)
{
    @autoreleasepool {
        [query->lock lock];
        [query sort];
        [query->lock unlock];
    }
}

Boolean
MDQuerySetSortOrder(MDQueryRef query, CFArrayRef order)
{
    FinchMDQuery *q = Q(query);
    [q->order release];
    q->order = [(NSArray *)order ?: @[] copy];
    sort_again(q);
    return true;
}

Boolean
MDQuerySetSortOptionFlagsForAttribute(MDQueryRef query, CFStringRef name, uint32_t flags)
{
    FinchMDQuery *q = Q(query);
    if (!name || ![q->sorting containsObject:(NSString *)name])
        return false;
    q->sortFlags[(NSString *)name] = @(flags);
    sort_again(q);
    return true;
}

void
MDQuerySetSortComparator(MDQueryRef query, MDQuerySortComparatorFunction comparator, void *context)
{
    FinchMDQuery *q = Q(query);
    q->compare = comparator;
    q->compareContext = context;
    [q->compareBlock release];
    q->compareBlock = nil;
    sort_again(q);
}

void
MDQuerySetSortComparatorBlock(MDQueryRef query, CFComparisonResult (^comparator)(const CFTypeRef[], const CFTypeRef[]))
{
    MDQuerySetSortComparator(query, NULL, NULL);
    Q(query)->compareBlock = [comparator copy];
    sort_again(Q(query));
}

#pragma mark - Running

Boolean
MDQueryExecute(MDQueryRef ref, CFOptionFlags options)
{
    FinchMDQuery *query = Q(ref);
    [query->lock lock];
    BOOL again = query->executed || query->stopped;
    query->executed = YES;
    [query->lock unlock];
    if (again)
        return false;
    CFRetain(ref); /* until the search is over */
    if (options & kMDQuerySynchronous) {
        @autoreleasepool {
            dispatch_queue_t queue = query->queue;
            query->queue = NULL; /* (it doesn't count here) */
            [query gather];
            query->walked = YES;
            NSUInteger disabled = query->disabled;
            query->disabled = 0;
            [query deliver];
            query->disabled = disabled;
            query->queue = queue;
        }
        return true;
    }
    query->wantsUpdates = (options & kMDQueryWantsUpdates) != 0;
    if (!query->queue) {
        CFRunLoopSourceContext context = {.info = query, .retain = CFRetain, .release = CFRelease, .perform = perform};
        query->loop = (CFRunLoopRef)CFRetain(CFRunLoopGetCurrent());
        query->source = CFRunLoopSourceCreate(NULL, 0, &context);
        CFRunLoopAddSource(query->loop, query->source, kCFRunLoopCommonModes);
    }
    [query retain];
    dispatch_async(dispatch_get_global_queue(QOS_CLASS_UTILITY, 0), ^{
        @autoreleasepool {
            [query gather];
            query->walked = YES;
            [query tell];
            [query release];
        }
    });
    return true;
}

void
MDQueryStop(MDQueryRef ref)
{
    FinchMDQuery *query = Q(ref);
    [query->lock lock];
    BOOL running = query->executed && !query->finishing && !query->stopped;
    [query->lock unlock];
    if (running)
        [query deliver]; /* what has come so far */
    BOOL searching;
    [query->lock lock];
    searching = running && !query->finishing;
    query->stopped = YES;
    [query->lock unlock];
    [query unwatch];
    [query leaveLoop];
    if (searching)
        CFRelease(ref);
}

void
MDQueryDisableUpdates(MDQueryRef query)
{
    [Q(query)->lock lock];
    Q(query)->disabled++;
    [Q(query)->lock unlock];
}

void
MDQueryEnableUpdates(MDQueryRef ref)
{
    FinchMDQuery *query = Q(ref);
    [query->lock lock];
    BOOL back = query->disabled && !--query->disabled && query->executed && !query->stopped;
    [query->lock unlock];
    if (back)
        [query tell];
}

Boolean MDQueryIsGatheringComplete(MDQueryRef query) { return Q(query)->complete; }

#pragma mark - What it found

CFIndex
MDQueryGetResultCount(MDQueryRef query)
{
    [Q(query)->lock lock];
    CFIndex count = (CFIndex)Q(query)->results.count;
    [Q(query)->lock unlock];
    return count;
}

const void *
MDQueryGetResultAtIndex(MDQueryRef ref, CFIndex index)
{
    FinchMDQuery *query = Q(ref);
    [query->lock lock];
    const void *object = index >= 0 && index < (CFIndex)query->results.count ? [query objectOf:query->results[index]] : NULL;
    [query->lock unlock];
    return object;
}

CFIndex
MDQueryGetIndexOfResult(MDQueryRef ref, const void *wanted)
{
    FinchMDQuery *query = Q(ref);
    CFIndex index = kCFNotFound;
    [query->lock lock];
    for (NSUInteger i = 0; wanted && i < query->results.count && index == kCFNotFound; i++) {
        FinchMDResult *result = query->results[i];
        BOOL same;
        if (result->made)
            same = result->object == wanted || (query->resultCalls.equal && query->resultCalls.equal(result->object, wanted));
        else
            same = !query->makeResult && CFEqual(result->item, wanted);
        if (same)
            index = (CFIndex)i;
    }
    [query->lock unlock];
    return index;
}

void *
MDQueryGetAttributeValueOfResultAtIndex(MDQueryRef ref, CFStringRef name, CFIndex index)
{
    FinchMDQuery *query = Q(ref);
    if (!name || !([query->listed containsObject:(NSString *)name] || [query->sorting containsObject:(NSString *)name]))
        return NULL;
    @autoreleasepool {
        [query->lock lock];
        void *value = index >= 0 && index < (CFIndex)query->results.count ? (void *)[query value:(NSString *)name of:query->results[index]] : NULL;
        [query->lock unlock];
        return value;
    }
}

/* An attribute's values in a result: each of them, if it has several. */
static NSArray *
values(FinchMDQuery *query, FinchMDResult *result, CFStringRef name)
{
    id value = (id)[query value:(NSString *)name of:result];
    return !value ? @[] : [value isKindOfClass:[NSArray class]] ? value : @[value];
}

CFArrayRef
MDQueryCopyValuesOfAttribute(MDQueryRef ref, CFStringRef name)
{
    FinchMDQuery *query = Q(ref);
    if (!name)
        return NULL;
    @autoreleasepool {
        NSMutableOrderedSet *all = [NSMutableOrderedSet orderedSet];
        [query->lock lock];
        for (FinchMDResult *result in query->results)
            [all addObjectsFromArray:values(query, result, name)];
        [query->lock unlock];
        if (!query->makeValue)
            return (CFArrayRef)[all.array copy];
        CFMutableArrayRef made = CFArrayCreateMutable(NULL, 0, &query->valueCalls);
        for (id value in all) {
            const void *object = query->makeValue(ref, name, (CFTypeRef)value, query->valueContext);
            CFArrayAppendValue(made, object);
            if (query->valueCalls.release && query->valueCalls.retain)
                query->valueCalls.release(NULL, object);
        }
        return made;
    }
}

CFIndex
MDQueryGetCountOfResultsWithAttributeValue(MDQueryRef ref, CFStringRef name, CFTypeRef value)
{
    FinchMDQuery *query = Q(ref);
    CFIndex count = 0;
    @autoreleasepool {
        [query->lock lock];
        for (FinchMDResult *result in query->results) {
            NSArray *all = name ? values(query, result, name) : @[];
            count += value ? [all containsObject:(id)value] : all.count == 0;
        }
        [query->lock unlock];
    }
    return count;
}
