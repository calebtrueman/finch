/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/* What SearchKit's parts share. */
#ifndef FINCH_SEARCHKIT_H
#define FINCH_SEARCHKIT_H
#import <Foundation/Foundation.h>
#include <CoreServices/CoreServices.h>
#include <CoreFoundation/CFRuntime.h>
#include <SearchKit/SearchKit.h>

#pragma GCC visibility push(hidden)

/* A text's terms as an index has them: @[term, position] pairs flattened, in order. */
@interface FinchTerms : NSObject {
@public
    NSMutableArray<NSString *> *terms;
    NSMutableData *positions; /* uint32_t for each; variants of a word share one */
}
@end

/* How texts become terms, by an index's analysis properties. */
@interface FinchAnalysis : NSObject {
    NSCharacterSet *_inside, *_start, *_end;
    NSSet *_stop;
    NSDictionary *_substitutions;
    NSUInteger _shortest, _most;
}
- (instancetype)initWithProperties:(NSDictionary *)properties;
- (FinchTerms *)termsOfText:(NSString *)text;
- (NSArray<NSString *> *)termsOfQueryWord:(NSString *)word; /* a word's first variant only */
@end

@interface FinchPosting : NSObject {
@public
    int64_t document;
    NSMutableData *positions; /* uint32_t for each time it's there */
}
@end

@interface FinchTerm : NSObject {
@public
    int64_t identifier;
    NSString *text;
    NSMutableArray<FinchPosting *> *postings; /* by document, deleted ones too until the index is compacted */
}
@end

@interface FinchDocument : NSObject {
@public
    int64_t identifier, parent; /* 0 at the top */
    NSString *scheme, *name;
    NSDictionary *properties;
    NSInteger length; /* terms in it */
    NSMutableSet<FinchTerm *> *terms;
}
@end

struct __SKIndex {
    CFRuntimeBase base;
    pthread_mutex_t lock;
    SKIndexType type;
    Boolean writable, closed;
    NSString *name, *path;
    NSMutableData *data; /* where it's kept, if not in a file */
    NSDictionary *properties;
    FinchAnalysis *analysis;
    NSMutableDictionary<NSNumber *, FinchDocument *> *documents;
    NSMutableDictionary<NSNumber *, NSMutableDictionary<NSString *, FinchDocument *> *> *children; /* by parent, then "scheme/name" */
    NSMutableDictionary<NSString *, FinchTerm *> *terms;
    NSMutableDictionary<NSNumber *, FinchTerm *> *byIdentifier;
    NSMutableArray *pending; /* @[document, text] */
    NSMutableSet<NSNumber *> *waiting; /* the documents of those */
    int64_t nextDocument, nextTerm;
    CFIndex pendingBytes, mostBytes;
};

FinchDocument *FinchIndexDocument(SKIndexRef index, SKDocumentRef document); /* NULL if it hasn't got it */
SKDocumentRef FinchIndexCopyReference(SKIndexRef index, FinchDocument *document);
NSInteger FinchIndexLength(SKIndexRef index); /* terms in all documents */
void FinchIndexLock(SKIndexRef index);
void FinchIndexUnlock(SKIndexRef index);
NSString *FinchTextOfFile(NSURL *file, NSString *type); /* nil if there's nothing to be read in it */

#pragma GCC visibility pop
#endif
