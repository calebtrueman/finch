/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SearchKit's indexes. Documents are taken apart and put into the index when it's flushed; until then they are pending.
 * New terms get their numbers then, in order. What's removed is only forgotten by the term lists when it's compacted.
 *
 * An index is kept, with others by name, in a file or data as a property list of Finch's own: macOS's own index files can't be
 * read, nor Finch's there. All types keep both kinds of list, as macOS's do.
 */
#import "SearchKit_Finch.h"

#include <dlfcn.h>
#include <pthread.h>

static NSString *const kFormat = @"FinchSearchKit";

@implementation FinchPosting
- (void)dealloc
{
    [positions release];
    [super dealloc];
}
@end

@implementation FinchTerm
- (void)dealloc
{
    [text release];
    [postings release];
    [super dealloc];
}
@end

@implementation FinchDocument
- (void)dealloc
{
    [scheme release];
    [name release];
    [properties release];
    [terms release];
    [super dealloc];
}
@end

void FinchIndexLock(SKIndexRef index) { pthread_mutex_lock(&index->lock); }
void FinchIndexUnlock(SKIndexRef index) { pthread_mutex_unlock(&index->lock); }

/* Run with the index's lock and an autorelease pool. */
#define LOCKED(index, ...)                        \
    do {                                          \
        @autoreleasepool {                        \
            pthread_mutex_lock(&(index)->lock);   \
            @try {                                \
                __VA_ARGS__                       \
            } @finally {                          \
                pthread_mutex_unlock(&(index)->lock); \
            }                                     \
        }                                         \
    } while (0)

static void
index_finalize(CFTypeRef value)
{
    SKIndexRef index = (SKIndexRef)value;
    SKIndexClose(index);
    [index->name release];
    [index->path release];
    [index->data release];
    [index->properties release];
    [index->analysis release];
    [index->documents release];
    [index->children release];
    [index->terms release];
    [index->byIdentifier release];
    [index->pending release];
    [index->waiting release];
    pthread_mutex_destroy(&index->lock);
}

static const CFRuntimeClass index_class = {.className = "SKIndex", .finalize = index_finalize};

CFTypeID
SKIndexGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        type = _CFRuntimeRegisterClass(&index_class);
    });
    return type;
}

#pragma mark - Documents in it

static NSString *
key_of(NSString *scheme, NSString *name)
{
    return [NSString stringWithFormat:@"%@/%@", scheme, name];
}

FinchDocument *
FinchIndexDocument(SKIndexRef index, SKDocumentRef document)
{
    if (!document)
        return nil;
    int64_t parent = 0;
    if (SKDocumentGetParent(document)) {
        FinchDocument *above = FinchIndexDocument(index, SKDocumentGetParent(document));
        if (!above)
            return nil;
        parent = above->identifier;
    }
    return index->children[@(parent)][key_of((NSString *)SKDocumentGetSchemeName(document), (NSString *)SKDocumentGetName(document))];
}

static void
attach(SKIndexRef index, FinchDocument *document)
{
    NSMutableDictionary *siblings = index->children[@(document->parent)];
    if (!siblings)
        index->children[@(document->parent)] = siblings = [NSMutableDictionary dictionary];
    siblings[key_of(document->scheme, document->name)] = document;
    index->documents[@(document->identifier)] = document;
}

static void
detach(SKIndexRef index, FinchDocument *document)
{
    [index->children[@(document->parent)] removeObjectForKey:key_of(document->scheme, document->name)];
    [index->documents removeObjectForKey:@(document->identifier)];
}

/* The index's entry for a document, made along with those it's in if need be. */
static FinchDocument *
enter(SKIndexRef index, SKDocumentRef document)
{
    FinchDocument *there = FinchIndexDocument(index, document);
    if (there)
        return there;
    int64_t parent = SKDocumentGetParent(document) ? enter(index, SKDocumentGetParent(document))->identifier : 0;
    FinchDocument *made = [[[FinchDocument alloc] init] autorelease];
    made->identifier = index->nextDocument++;
    made->parent = parent;
    made->scheme = [(NSString *)SKDocumentGetSchemeName(document) copy];
    made->name = [(NSString *)SKDocumentGetName(document) copy];
    made->terms = [[NSMutableSet alloc] init];
    attach(index, made);
    return made;
}

SKDocumentRef
FinchIndexCopyReference(SKIndexRef index, FinchDocument *document)
{
    if (!document)
        return NULL;
    SKDocumentRef parent = document->parent ? FinchIndexCopyReference(index, index->documents[@(document->parent)]) : NULL;
    SKDocumentRef made = SKDocumentCreate((CFStringRef)document->scheme, parent, (CFStringRef)document->name);
    if (parent)
        CFRelease(parent);
    return made;
}

NSInteger
FinchIndexLength(SKIndexRef index)
{
    NSInteger length = 0;
    for (FinchDocument *document in index->documents.objectEnumerator)
        length += document->length;
    return length;
}

static BOOL
is_waiting(SKIndexRef index, FinchDocument *document)
{
    return [index->waiting containsObject:@(document->identifier)];
}

/* Take a document out, with all that are in it. */
static void
drop(SKIndexRef index, FinchDocument *document)
{
    for (FinchDocument *child in [index->children[@(document->identifier)] allValues])
        drop(index, child);
    [index->children removeObjectForKey:@(document->identifier)];
    [index->waiting removeObject:@(document->identifier)];
    detach(index, document);
}

#pragma mark - Keeping it

static NSDictionary *
stored(SKIndexRef index)
{
    NSMutableArray *documents = [NSMutableArray array], *terms = [NSMutableArray array];
    for (FinchDocument *document in index->documents.objectEnumerator) {
        NSMutableDictionary *entry = [NSMutableDictionary dictionaryWithObjectsAndKeys:@(document->identifier), @"id", @(document->parent), @"in", document->scheme, @"scheme", document->name, @"name",
                                                                                       @(document->length), @"length", nil];
        if (document->properties && [NSPropertyListSerialization propertyList:document->properties isValidForFormat:NSPropertyListBinaryFormat_v1_0])
            entry[@"properties"] = document->properties;
        [documents addObject:entry];
    }
    for (FinchTerm *term in index->terms.objectEnumerator) {
        NSMutableArray *postings = [NSMutableArray array];
        for (FinchPosting *posting in term->postings) {
            [postings addObject:@(posting->document)];
            [postings addObject:posting->positions];
        }
        [terms addObject:@[@(term->identifier), term->text, postings]];
    }
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithObjectsAndKeys:@(index->type), @"type", @(index->nextDocument), @"nextDocument", @(index->nextTerm), @"nextTerm", documents, @"documents", terms, @"terms", nil];
    if (index->properties) {
        NSMutableDictionary *properties = [[index->properties mutableCopy] autorelease];
        if ([properties[(id)kSKStopWords] isKindOfClass:NSSet.class]) /* (a set isn't for property lists) */
            properties[(id)kSKStopWords] = [properties[(id)kSKStopWords] allObjects];
        if ([NSPropertyListSerialization propertyList:properties isValidForFormat:NSPropertyListBinaryFormat_v1_0])
            all[@"properties"] = properties;
    }
    return all;
}

static NSMutableDictionary *
read_all(NSData *data)
{
    id all = data.length ? [NSPropertyListSerialization propertyListWithData:data options:NSPropertyListMutableContainers format:NULL error:NULL] : nil;
    return [all isKindOfClass:NSDictionary.class] && [all[kFormat] isKindOfClass:NSDictionary.class] ? all[kFormat] : nil;
}

static BOOL
write_out(SKIndexRef index)
{
    if (!index->writable)
        return YES;
    NSData *before = index->path ? [NSData dataWithContentsOfFile:index->path] : index->data;
    NSMutableDictionary *all = read_all(before) ?: [NSMutableDictionary dictionary];
    all[index->name] = stored(index);
    NSData *data = [NSPropertyListSerialization dataWithPropertyList:@{kFormat: all} format:NSPropertyListBinaryFormat_v1_0 options:0 error:NULL];
    if (!data)
        return NO;
    if (index->path)
        return [data writeToFile:index->path atomically:YES];
    [index->data setData:data];
    return YES;
}

static SKIndexRef
make(NSString *path, NSMutableData *data, NSString *name, SKIndexType type, NSDictionary *properties, Boolean writable)
{
    SKIndexRef index = (SKIndexRef)_CFRuntimeCreateInstance(NULL, SKIndexGetTypeID(), sizeof(struct __SKIndex) - sizeof(CFRuntimeBase), NULL);
    if (!index)
        return NULL;
    pthread_mutexattr_t recursive;
    pthread_mutexattr_init(&recursive);
    pthread_mutexattr_settype(&recursive, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(&index->lock, &recursive);
    pthread_mutexattr_destroy(&recursive);
    index->type = type;
    index->writable = writable;
    index->closed = false;
    index->name = [name copy];
    index->path = [path copy];
    index->data = [data retain];
    index->properties = [properties copy];
    index->analysis = [[FinchAnalysis alloc] initWithProperties:properties];
    index->documents = [[NSMutableDictionary alloc] init];
    index->children = [[NSMutableDictionary alloc] init];
    index->terms = [[NSMutableDictionary alloc] init];
    index->byIdentifier = [[NSMutableDictionary alloc] init];
    index->pending = [[NSMutableArray alloc] init];
    index->waiting = [[NSMutableSet alloc] init];
    index->nextDocument = index->nextTerm = 1;
    index->pendingBytes = 0;
    index->mostBytes = 2000000;
    return index;
}

static SKIndexRef
create(NSString *path, NSMutableData *data, CFStringRef given, SKIndexType type, CFDictionaryRef properties)
{
    if ((!path && !data) || type < kSKIndexInverted || type > kSKIndexInvertedVector)
        return NULL;
    @autoreleasepool {
        NSString *name = (NSString *)given ?: @"";
        NSData *before = path ? [NSData dataWithContentsOfFile:path] : data;
        NSDictionary *others = read_all(before);
        if (others[name] || (path && before.length && !others)) /* it's there, or the file is something else */
            return NULL;
        SKIndexRef index = make(path, data, name, type, (NSDictionary *)properties, true);
        if (index && !write_out(index)) {
            CFRelease(index);
            index = NULL;
        }
        return index;
    }
}

static SKIndexRef
open_stored(NSString *path, NSData *data, CFStringRef name, Boolean writable)
{
    if (!name)
        return NULL;
    @autoreleasepool {
        NSDictionary *all = read_all(path ? [NSData dataWithContentsOfFile:path] : data)[(NSString *)name];
        if (![all isKindOfClass:NSDictionary.class] || (path && writable && access(path.fileSystemRepresentation, W_OK)))
            return NULL;
        NSMutableDictionary *properties = all[@"properties"];
        if ([properties[(id)kSKStopWords] isKindOfClass:NSArray.class])
            properties[(id)kSKStopWords] = [NSSet setWithArray:properties[(id)kSKStopWords]];
        SKIndexRef index = make(path, writable ? (NSMutableData *)data : nil, (NSString *)name, (SKIndexType)[all[@"type"] intValue], properties, writable);
        if (!index)
            return NULL;
        for (NSDictionary *entry in all[@"documents"]) {
            FinchDocument *document = [[[FinchDocument alloc] init] autorelease];
            document->identifier = [entry[@"id"] longLongValue];
            document->parent = [entry[@"in"] longLongValue];
            document->scheme = [entry[@"scheme"] copy];
            document->name = [entry[@"name"] copy];
            document->length = [entry[@"length"] integerValue];
            document->properties = [entry[@"properties"] copy];
            document->terms = [[NSMutableSet alloc] init];
            attach(index, document);
        }
        for (NSArray *entry in all[@"terms"]) {
            FinchTerm *term = [[[FinchTerm alloc] init] autorelease];
            term->identifier = [entry[0] longLongValue];
            term->text = [entry[1] copy];
            term->postings = [[NSMutableArray alloc] init];
            NSArray *postings = entry[2];
            for (NSUInteger i = 0; i + 1 < postings.count; i += 2) {
                FinchPosting *posting = [[[FinchPosting alloc] init] autorelease];
                posting->document = [postings[i] longLongValue];
                posting->positions = [postings[i + 1] mutableCopy];
                [term->postings addObject:posting];
                FinchDocument *document = index->documents[@(posting->document)];
                if (document)
                    [document->terms addObject:term];
            }
            index->terms[term->text] = term;
            index->byIdentifier[@(term->identifier)] = term;
        }
        index->nextDocument = [all[@"nextDocument"] longLongValue];
        index->nextTerm = [all[@"nextTerm"] longLongValue];
        return index;
    }
}

SKIndexRef
SKIndexCreateWithURL(CFURLRef url, CFStringRef name, SKIndexType type, CFDictionaryRef properties)
{
    return url && [(NSURL *)url isFileURL] ? create([(NSURL *)url path], nil, name, type, properties) : NULL;
}

SKIndexRef
SKIndexOpenWithURL(CFURLRef url, CFStringRef name, Boolean writable)
{
    return url && [(NSURL *)url isFileURL] ? open_stored([(NSURL *)url path], nil, name, writable) : NULL;
}

SKIndexRef SKIndexCreateWithMutableData(CFMutableDataRef data, CFStringRef name, SKIndexType type, CFDictionaryRef properties) { return create(nil, (NSMutableData *)data, name, type, properties); }
SKIndexRef SKIndexOpenWithData(CFDataRef data, CFStringRef name) { return data ? open_stored(nil, (NSData *)data, name, false) : NULL; }
SKIndexRef SKIndexOpenWithMutableData(CFMutableDataRef data, CFStringRef name) { return data ? open_stored(nil, (NSData *)data, name, true) : NULL; }

/* Put the pending documents in. */
static void
settle(SKIndexRef index)
{
    if (!index->pending.count)
        return;
    NSMutableArray *analysed = [NSMutableArray array];
    NSMutableSet *fresh = [NSMutableSet set];
    for (NSArray *each in index->pending) {
        FinchTerms *found = [index->analysis termsOfText:each[1]];
        [analysed addObject:found];
        for (NSString *text in found->terms)
            if (!index->terms[text])
                [fresh addObject:text];
    }
    for (NSString *text in [fresh.allObjects sortedArrayUsingComparator:^NSComparisonResult(NSString *a, NSString *b) { return [a compare:b options:NSLiteralSearch]; }]) {
        FinchTerm *term = [[[FinchTerm alloc] init] autorelease];
        term->identifier = index->nextTerm++;
        term->text = [text copy];
        term->postings = [[NSMutableArray alloc] init];
        index->terms[text] = term;
        index->byIdentifier[@(term->identifier)] = term;
    }
    [index->pending enumerateObjectsUsingBlock:^(NSArray *each, NSUInteger i, BOOL *stop) {
        FinchDocument *document = each[0];
        if (index->documents[@(document->identifier)] != document) /* it was removed or replaced since */
            return;
        FinchTerms *found = analysed[i];
        const uint32_t *positions = found->positions.bytes;
        [found->terms enumerateObjectsUsingBlock:^(NSString *text, NSUInteger at, BOOL *done) {
            FinchTerm *term = index->terms[text];
            FinchPosting *posting = term->postings.lastObject;
            if (!posting || posting->document != document->identifier) {
                posting = [[[FinchPosting alloc] init] autorelease];
                posting->document = document->identifier;
                posting->positions = [[NSMutableData alloc] init];
                [term->postings addObject:posting];
                [document->terms addObject:term];
            }
            [posting->positions appendBytes:&positions[at] length:sizeof *positions];
        }];
        document->length = (NSInteger)found->terms.count;
    }];
    for (NSString *text in fresh) { /* (terms of documents that were replaced before they were in) */
        FinchTerm *term = index->terms[text];
        if (!term->postings.count) {
            [index->byIdentifier removeObjectForKey:@(term->identifier)];
            [index->terms removeObjectForKey:text];
        }
    }
    [index->pending removeAllObjects];
    [index->waiting removeAllObjects];
    index->pendingBytes = 0;
}

Boolean
SKIndexFlush(SKIndexRef index)
{
    if (!index)
        return false;
    Boolean done = true;
    LOCKED(index, {
        settle(index);
        done = write_out(index);
    });
    return done;
}

Boolean
SKIndexCompact(SKIndexRef index)
{
    if (!index)
        return false;
    LOCKED(index, {
        settle(index);
        for (FinchTerm *term in index->writable ? index->terms.allValues : @[]) {
            for (NSInteger i = (NSInteger)term->postings.count - 1; i >= 0; i--)
                if (!index->documents[@(((FinchPosting *)term->postings[(NSUInteger)i])->document)])
                    [term->postings removeObjectAtIndex:(NSUInteger)i];
            if (!term->postings.count) {
                [index->byIdentifier removeObjectForKey:@(term->identifier)];
                [index->terms removeObjectForKey:term->text];
            }
        }
    });
    return SKIndexFlush(index);
}

void
SKIndexClose(SKIndexRef index)
{
    if (!index || index->closed)
        return;
    index->closed = true;
    SKIndexFlush(index);
}

SKIndexType SKIndexGetIndexType(SKIndexRef index) { return index ? index->type : kSKIndexUnknown; }
CFDictionaryRef SKIndexGetAnalysisProperties(SKIndexRef index) { return index ? (CFDictionaryRef)index->properties : NULL; }
CFIndex SKIndexGetMaximumBytesBeforeFlush(SKIndexRef index) { return index ? index->mostBytes : 0; }

void
SKIndexSetMaximumBytesBeforeFlush(SKIndexRef index, CFIndex bytes)
{
    if (index)
        index->mostBytes = MAX(bytes, 0); /* (macOS doesn't take it, and stays at 2000000) */
}

#pragma mark - Adding and removing

Boolean
SKIndexAddDocumentWithText(SKIndexRef index, SKDocumentRef reference, CFStringRef text, Boolean replace)
{
    if (!index || !reference)
        return false;
    if (!index->writable)
        return true; /* (macOS says so too, and does nothing) */
    LOCKED(index, {
        FinchDocument *document = FinchIndexDocument(index, reference);
        BOOL indexed = document && (document->terms.count || is_waiting(index, document));
        if (!indexed || replace) {
            if (indexed) { /* a new number for the new text, and the old one's children go to it */
                FinchDocument *old = [[document retain] autorelease];
                NSMutableDictionary *children = [[index->children[@(old->identifier)] retain] autorelease];
                [index->children removeObjectForKey:@(old->identifier)];
                [index->waiting removeObject:@(old->identifier)];
                detach(index, old);
                document = enter(index, reference);
                document->properties = [old->properties copy];
                if (children) {
                    index->children[@(document->identifier)] = children;
                    for (FinchDocument *child in children.objectEnumerator)
                        child->parent = document->identifier;
                }
            } else if (!document) {
                document = enter(index, reference);
            }
            [index->pending addObject:@[document, [[(NSString *)text copy] autorelease] ?: @""]];
            [index->waiting addObject:@(document->identifier)];
            index->pendingBytes += (text ? CFStringGetLength(text) : 0) * (CFIndex)sizeof(UniChar);
            if (index->pendingBytes > index->mostBytes)
                SKIndexFlush(index);
        }
    });
    return true;
}

Boolean
SKIndexAddDocument(SKIndexRef index, SKDocumentRef document, CFStringRef type, Boolean replace)
{
    CFURLRef url = SKDocumentCopyURL(document);
    if (!index || !url)
        return false;
    NSString *text = [(NSURL *)url isFileURL] ? FinchTextOfFile((NSURL *)url, (NSString *)type) : nil;
    CFRelease(url);
    return SKIndexAddDocumentWithText(index, document, (CFStringRef)text ?: CFSTR(""), replace);
}

Boolean
SKIndexRemoveDocument(SKIndexRef index, SKDocumentRef reference)
{
    if (!index || !reference)
        return false;
    if (index->writable)
        LOCKED(index, {
            FinchDocument *document = FinchIndexDocument(index, reference);
            if (document)
                drop(index, [[document retain] autorelease]);
        });
    return true;
}

Boolean
SKIndexRenameDocument(SKIndexRef index, SKDocumentRef reference, CFStringRef name)
{
    if (!index || !reference || !name)
        return false;
    if (!index->writable)
        return true;
    Boolean done = true;
    LOCKED(index, {
        FinchDocument *document = [[FinchIndexDocument(index, reference) retain] autorelease];
        if (document && ![document->name isEqualToString:(NSString *)name]) {
            if (index->children[@(document->parent)][key_of(document->scheme, (NSString *)name)]) {
                done = false; /* there's another of that name */
            } else {
                detach(index, document);
                [document->name release];
                document->name = [(NSString *)name copy];
                attach(index, document);
            }
        }
    });
    return done;
}

Boolean
SKIndexMoveDocument(SKIndexRef index, SKDocumentRef reference, SKDocumentRef parent)
{
    if (!index || !reference)
        return false;
    if (!index->writable)
        return true;
    Boolean done = true;
    LOCKED(index, {
        FinchDocument *document = [[FinchIndexDocument(index, reference) retain] autorelease];
        int64_t to = document && parent ? enter(index, parent)->identifier : 0;
        for (int64_t above = to; above && document && done; above = ((FinchDocument *)index->documents[@(above)])->parent)
            done = above != document->identifier; /* not into itself */
        if (document && done && to != document->parent) {
            if (index->children[@(to)][key_of(document->scheme, document->name)]) {
                done = false;
            } else {
                detach(index, document);
                document->parent = to;
                attach(index, document);
            }
        }
    });
    return done;
}

#pragma mark - Asking of it

CFIndex
SKIndexGetDocumentCount(SKIndexRef index)
{
    CFIndex count = 0;
    if (index)
        LOCKED(index, {
            for (FinchDocument *document in index->documents.objectEnumerator) /* a folder counts with what's in it */
                count += !is_waiting(index, document) && (document->terms.count || !index->waiting.count);
        });
    return count;
}

CFDictionaryRef
SKIndexCopyDocumentProperties(SKIndexRef index, SKDocumentRef reference)
{
    CFDictionaryRef properties = NULL;
    if (index)
        LOCKED(index, {
            FinchDocument *document = FinchIndexDocument(index, reference);
            properties = document && document->properties ? CFRetain(document->properties) : NULL;
        });
    return properties;
}

void
SKIndexSetDocumentProperties(SKIndexRef index, SKDocumentRef reference, CFDictionaryRef properties)
{
    if (!index || !index->writable)
        return;
    LOCKED(index, {
        FinchDocument *document = FinchIndexDocument(index, reference);
        if (document) {
            [document->properties release];
            document->properties = [(NSDictionary *)properties copy];
        }
    });
}

SKDocumentIndexState
SKIndexGetDocumentState(SKIndexRef index, SKDocumentRef reference)
{
    SKDocumentIndexState state = kSKDocumentStateNotIndexed;
    if (index)
        LOCKED(index, {
            FinchDocument *document = FinchIndexDocument(index, reference);
            state = !document ? kSKDocumentStateNotIndexed : is_waiting(index, document) ? kSKDocumentStateAddPending : kSKDocumentStateIndexed;
        });
    return state;
}

SKDocumentID
SKIndexGetDocumentID(SKIndexRef index, SKDocumentRef reference)
{
    SKDocumentID found = 0;
    if (index)
        LOCKED(index, {
            FinchDocument *document = FinchIndexDocument(index, reference);
            found = document ? (SKDocumentID)document->identifier : 0;
        });
    return found;
}

SKDocumentRef
SKIndexCopyDocumentForDocumentID(SKIndexRef index, SKDocumentID identifier)
{
    SKDocumentRef found = NULL;
    if (index)
        LOCKED(index, { found = FinchIndexCopyReference(index, index->documents[@(identifier)]); });
    return found;
}

SKDocumentID SKIndexGetMaximumDocumentID(SKIndexRef index) { return index ? (SKDocumentID)index->nextDocument : 0; }
CFIndex SKIndexGetMaximumTermID(SKIndexRef index) { return index ? (CFIndex)index->nextTerm : 0; }

CFIndex
SKIndexGetDocumentTermCount(SKIndexRef index, SKDocumentID identifier)
{
    CFIndex count = 0;
    if (index)
        LOCKED(index, {
            FinchDocument *document = index->documents[@(identifier)];
            count = document ? document->length : 0;
        });
    return count;
}

static CFArrayRef
numbers(NSArray *all)
{
    return (CFArrayRef)[[all sortedArrayUsingSelector:@selector(compare:)] retain];
}

CFArrayRef
SKIndexCopyTermIDArrayForDocumentID(SKIndexRef index, SKDocumentID identifier)
{
    CFArrayRef found = NULL;
    if (index)
        LOCKED(index, {
            FinchDocument *document = index->documents[@(identifier)];
            NSMutableArray *terms = [NSMutableArray array];
            for (FinchTerm *term in document ? document->terms : nil)
                [terms addObject:@(term->identifier)];
            if (document && (terms.count || index->type == kSKIndexInverted))
                found = numbers(terms);
        });
    return found;
}

CFIndex
SKIndexGetDocumentTermFrequency(SKIndexRef index, SKDocumentID identifier, CFIndex which)
{
    CFIndex count = 0;
    if (index)
        LOCKED(index, {
            FinchTerm *term = index->documents[@(identifier)] ? index->byIdentifier[@(which)] : nil;
            for (FinchPosting *posting in term ? term->postings : nil)
                if (posting->document == identifier)
                    count = (CFIndex)(posting->positions.length / sizeof(uint32_t));
        });
    return count;
}

/* (those that were removed since the index was last compacted are counted) */
CFIndex
SKIndexGetTermDocumentCount(SKIndexRef index, CFIndex which)
{
    CFIndex count = 0;
    if (index)
        LOCKED(index, {
            FinchTerm *term = index->byIdentifier[@(which)];
            count = term ? (CFIndex)term->postings.count : 0;
        });
    return count;
}

CFArrayRef
SKIndexCopyDocumentIDArrayForTermID(SKIndexRef index, CFIndex which)
{
    CFArrayRef found = NULL;
    if (index)
        LOCKED(index, {
            FinchTerm *term = index->byIdentifier[@(which)];
            NSMutableArray *documents = [NSMutableArray array];
            for (FinchPosting *posting in term ? term->postings : nil)
                if (index->documents[@(posting->document)])
                    [documents addObject:@(posting->document)];
            if (term)
                found = numbers(documents);
        });
    return found;
}

CFStringRef
SKIndexCopyTermStringForTermID(SKIndexRef index, CFIndex which)
{
    CFStringRef text = NULL;
    if (index)
        LOCKED(index, {
            FinchTerm *term = index->byIdentifier[@(which)];
            text = term ? CFRetain(term->text) : NULL;
        });
    return text;
}

CFIndex
SKIndexGetTermIDForTermString(SKIndexRef index, CFStringRef text)
{
    CFIndex found = 0;
    if (index && text)
        LOCKED(index, {
            FinchTerm *term = index->terms[(NSString *)text];
            found = term ? (CFIndex)term->identifier : 0;
        });
    return found;
}

#pragma mark - Going through it

struct __SKIndexDocumentIterator {
    CFRuntimeBase base;
    CFArrayRef documents;
    CFIndex at;
};

static void iterator_finalize(CFTypeRef value) { CFRelease(((SKIndexDocumentIteratorRef)value)->documents); }
static const CFRuntimeClass iterator_class = {.className = "SKIndexDocumentIterator", .finalize = iterator_finalize};

CFTypeID
SKIndexDocumentIteratorGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        type = _CFRuntimeRegisterClass(&iterator_class);
    });
    return type;
}

SKIndexDocumentIteratorRef
SKIndexDocumentIteratorCreate(SKIndexRef index, SKDocumentRef parent)
{
    if (!index)
        return NULL;
    SKIndexDocumentIteratorRef iterator = NULL;
    LOCKED(index, {
        FinchDocument *above = FinchIndexDocument(index, parent);
        if (above || !parent) {
            NSMutableArray *all = [NSMutableArray array];
            NSArray *children = [[index->children[@(above ? above->identifier : 0)] allValues] sortedArrayUsingComparator:^NSComparisonResult(FinchDocument *a, FinchDocument *b) {
                return a->identifier < b->identifier ? NSOrderedAscending : NSOrderedDescending;
            }];
            for (FinchDocument *child in children) {
                SKDocumentRef reference = FinchIndexCopyReference(index, child);
                [all addObject:(id)reference];
                CFRelease(reference);
            }
            iterator = (SKIndexDocumentIteratorRef)_CFRuntimeCreateInstance(NULL, SKIndexDocumentIteratorGetTypeID(), sizeof(struct __SKIndexDocumentIterator) - sizeof(CFRuntimeBase), NULL);
            iterator->documents = CFArrayCreateCopy(NULL, (CFArrayRef)all);
            iterator->at = 0;
        }
    });
    return iterator;
}

SKDocumentRef
SKIndexDocumentIteratorCopyNext(SKIndexDocumentIteratorRef iterator)
{
    return iterator && iterator->at < CFArrayGetCount(iterator->documents) ? CFRetain(CFArrayGetValueAtIndex(iterator->documents, iterator->at++)) : NULL;
}

#pragma mark - What's in files

void SKLoadDefaultExtractorPlugIns(void) {} /* (there's nothing to load: they're all below) */

NSString *
FinchTextOfFile(NSURL *file, NSString *mime)
{
    NSString *type = mime ? [(NSString *)UTTypeCreatePreferredIdentifierForTag(kUTTagClassMIMEType, (CFStringRef)mime, NULL) autorelease] : nil;
    if (!type)
        [file getResourceValue:&type forKey:NSURLTypeIdentifierKey error:NULL];
    BOOL (^is)(CFStringRef) = ^BOOL(CFStringRef kind) {
        return type && UTTypeConformsTo((CFStringRef)type, kind);
    };
    BOOL html = is(kUTTypeHTML), rich = is(kUTTypeRTF) || is(kUTTypeRTFD) || is(kUTTypeWebArchive) || is(CFSTR("com.microsoft.word.doc")) || is(CFSTR("org.openxmlformats.wordprocessingml.document")) ||
         is(CFSTR("org.oasis-open.opendocument.text"));
    if (html || rich) { /* AppKit's readers, which are UIFoundation's */
        dlopen("/System/Library/PrivateFrameworks/UIFoundation.framework/Versions/A/UIFoundation", RTLD_LAZY);
        SEL read = NSSelectorFromString(@"initWithURL:options:documentAttributes:error:");
        if (![NSAttributedString instancesRespondToSelector:read])
            return nil;
        NSAttributedString *text = ((id (*)(id, SEL, id, id, id *, id *))[NSAttributedString instanceMethodForSelector:read])([NSAttributedString alloc], read, file, @{}, NULL, NULL);
        NSString *plain = [[text.string retain] autorelease];
        [text release];
        return plain;
    }
    if (!is(kUTTypeText))
        return nil;
    NSStringEncoding encoding;
    NSString *text = [NSString stringWithContentsOfURL:file usedEncoding:&encoding error:NULL];
    return text ?: [NSString stringWithContentsOfURL:file encoding:NSMacOSRomanStringEncoding error:NULL];
}
