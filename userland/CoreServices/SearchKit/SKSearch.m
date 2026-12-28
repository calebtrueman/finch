/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SearchKit's searches. A query is words; & (AND), | (OR), ! or - (NOT) and parentheses; "phrases"; and * at a word's start or
 * end. & holds closer than |, and both closer than the space between words, which means "and" or, if asked, "or". Words
 * joined by punctuation must all be there. A query with a mistake in it finds nothing.
 *
 * A term's score in a document is 1/2 + R/2 * (1 + ln(N/n)/2), where R is how much more often it's there than in the whole
 * index, N the number of documents with text and n of those with the term; what's more than a wildcard's own letters
 * makes its logarithm less, by a fifth each. A document's is the sum of the terms' that the query found in it. Phrases
 * weigh more. That is what macOS's come to, but for phrases of three words and more.
 */
#import "SearchKit_Finch.h"

enum node_kind { kTerm, kPhrase, kAnd, kOr, kNot };

#pragma GCC visibility push(hidden)
@interface FinchNode : NSObject {
@public
    enum node_kind kind;
    NSString *text;
    BOOL anyStart, anyEnd;
    NSArray *parts; /* nodes; a phrase's words */
}
@end
#pragma GCC visibility pop

@implementation FinchNode
- (void)dealloc
{
    [text release];
    [parts release];
    [super dealloc];
}
@end

static FinchNode *
node(enum node_kind kind, NSArray *parts)
{
    FinchNode *made = [[[FinchNode alloc] init] autorelease];
    made->kind = kind;
    made->parts = [parts copy];
    return made;
}

static FinchNode *
word_node(NSString *text)
{
    FinchNode *made = node(kTerm, nil);
    made->text = [text copy];
    return made;
}

#pragma mark - Reading a query

struct parser {
    NSString *text;
    NSUInteger at;
    FinchAnalysis *analysis;
    BOOL either; /* a space means "or" */
    BOOL wrong;
};

static UniChar
peek(struct parser *p)
{
    NSCharacterSet *spaces = NSCharacterSet.whitespaceAndNewlineCharacterSet;
    while (p->at < p->text.length && ([spaces characterIsMember:[p->text characterAtIndex:p->at]] || [p->text characterAtIndex:p->at] == '+'))
        p->at++;
    return p->at < p->text.length ? [p->text characterAtIndex:p->at] : 0;
}

/* The word ahead, up to a space or what can't be in one. */
static NSString *
chunk(struct parser *p)
{
    NSUInteger end = p->at;
    for (; end < p->text.length; end++) {
        UniChar c = [p->text characterAtIndex:end];
        if (c == '(' || c == ')' || c == '|' || c == '"' || c == '*' || [NSCharacterSet.whitespaceAndNewlineCharacterSet characterIsMember:c])
            break;
    }
    return [p->text substringWithRange:NSMakeRange(p->at, end - p->at)];
}

/* An operator ahead, by its sign or name; it's taken if it's the one that's wanted. */
static BOOL
take(struct parser *p, enum node_kind wanted)
{
    UniChar c = peek(p);
    enum node_kind found = kTerm;
    NSUInteger length = 1;
    if (c == '&')
        found = kAnd;
    else if (c == '|')
        found = kOr;
    else if (c == '!' || c == '-')
        found = kNot;
    else if (c) {
        NSString *word = chunk(p);
        found = [word isEqualToString:@"AND"] ? kAnd : [word isEqualToString:@"OR"] ? kOr : [word isEqualToString:@"NOT"] ? kNot : kTerm;
        length = word.length;
    }
    if (found != wanted)
        return NO;
    p->at += length;
    if (wanted != kNot && p->at < p->text.length && [p->text characterAtIndex:p->at] == c && (c == '&' || c == '|')) /* && and || */
        p->at++;
    return YES;
}

static FinchNode *parse_all(struct parser *p);

/* A word, phrase or parenthesis; nil if there's nothing in it to look for. */
static FinchNode *
parse_one(struct parser *p)
{
    UniChar c = peek(p);
    if (c == '(') {
        p->at++;
        FinchNode *inner = parse_all(p);
        if (peek(p) != ')' || !inner)
            p->wrong = YES;
        p->at++;
        return inner;
    }
    if (c == '"') {
        NSRange end = [p->text rangeOfString:@"\"" options:0 range:NSMakeRange(p->at + 1, p->text.length - p->at - 1)];
        NSArray *words = end.length ? [p->analysis termsOfQueryWord:[p->text substringWithRange:NSMakeRange(p->at + 1, end.location - p->at - 1)]] : @[];
        p->wrong = p->wrong || !words.count;
        p->at = NSMaxRange(end.length ? end : NSMakeRange(p->text.length, 0));
        NSMutableArray *parts = [NSMutableArray array];
        for (NSString *word in words)
            [parts addObject:word_node(word)];
        return node(kPhrase, parts);
    }
    NSUInteger start = p->at;
    if (take(p, kAnd) || take(p, kOr)) { /* where a word should be */
        p->wrong = YES;
        p->at = start;
        return nil;
    }
    BOOL before = NO;
    for (; p->at < p->text.length && [p->text characterAtIndex:p->at] == '*'; p->at++)
        before = YES;
    NSString *word = chunk(p);
    if (!word.length && before)
        return nil; /* stars with nothing to them */
    if (!word.length) {
        p->wrong = YES;
        return nil;
    }
    p->at += word.length;
    BOOL after = p->at < p->text.length && [p->text characterAtIndex:p->at] == '*';
    if (after)
        p->at++;
    NSMutableArray *parts = [NSMutableArray array];
    for (NSString *term in [p->analysis termsOfQueryWord:word])
        [parts addObject:word_node(term)];
    if (!parts.count)
        return nil;
    ((FinchNode *)parts[0])->anyStart = before;
    ((FinchNode *)parts.lastObject)->anyEnd = after;
    return parts.count == 1 ? parts[0] : node(kAnd, parts);
}

static FinchNode *
parse_not(struct parser *p)
{
    if (!take(p, kNot))
        return parse_one(p);
    UniChar c = peek(p);
    if (!c || c == '!' || c == '-' || c == '&' || c == '|' || c == ')')
        p->wrong = YES;
    if (p->wrong)
        return nil;
    FinchNode *inner = parse_one(p);
    return inner ? node(kNot, @[inner]) : nil;
}

static BOOL
at_end(struct parser *p)
{
    UniChar c = peek(p);
    return !c || c == ')' || p->wrong;
}

static FinchNode *
parse_and(struct parser *p)
{
    NSMutableArray *parts = [NSMutableArray array];
    do {
        if (at_end(p)) {
            p->wrong = YES;
            return nil;
        }
        FinchNode *part = parse_not(p);
        if (part)
            [parts addObject:part];
    } while (!p->wrong && take(p, kAnd));
    return parts.count < 2 ? parts.firstObject : node(kAnd, parts);
}

static FinchNode *
parse_or(struct parser *p)
{
    NSMutableArray *parts = [NSMutableArray array];
    do {
        FinchNode *part = parse_and(p);
        if (part)
            [parts addObject:part];
    } while (!p->wrong && take(p, kOr));
    return parts.count < 2 ? parts.firstObject : node(kOr, parts);
}

static FinchNode *
parse_all(struct parser *p)
{
    NSMutableArray *parts = [NSMutableArray array];
    while (!at_end(p)) {
        FinchNode *part = parse_or(p);
        if (part)
            [parts addObject:part];
    }
    return parts.count < 2 ? parts.firstObject : node(p->either ? kOr : kAnd, parts);
}

#pragma mark - Finding

/* What's found: scores by the query's terms (@"text", with its stars), by document. */
typedef NSMutableDictionary<NSNumber *, NSMutableDictionary<NSString *, NSNumber *> *> Found;

struct finder {
    SKIndexRef index;
    double length, documents;
    BOOL near; /* positions count */
};

static struct finder
finder(SKIndexRef index)
{
    struct finder f = {.index = index, .length = (double)FinchIndexLength(index), .near = [((NSDictionary *)index->properties)[(id)kSKProximityIndexing] boolValue]};
    for (FinchDocument *document in index->documents.objectEnumerator)
        f.documents += document->length > 0;
    return f;
}

/* How much each document that has a term is about it: its R/2 * (1 + ln(N/n)/2). */
static void
weigh(struct finder *f, FinchTerm *term, double fading, void (^each)(FinchDocument *document, FinchPosting *posting, double weight))
{
    double all = 0, with = 0;
    for (FinchPosting *posting in term->postings)
        if (f->index->documents[@(posting->document)])
            all += (double)(posting->positions.length / sizeof(uint32_t)), with++;
    for (FinchPosting *posting in term->postings) {
        FinchDocument *document = f->index->documents[@(posting->document)];
        if (!document)
            continue;
        double times = (double)(posting->positions.length / sizeof(uint32_t));
        each(document, posting, times / document->length / (all / f->length) / 2 * (1 + fading * log(MAX(f->documents / with, 1)) / 2));
    }
}

static void
credit(Found *found, int64_t document, NSString *term, double score)
{
    NSMutableDictionary *scores = found[@(document)];
    if (!scores)
        found[@(document)] = scores = [NSMutableDictionary dictionary];
    scores[term] = @([scores[term] doubleValue] + score);
}

static Found *
find_word(struct finder *f, FinchNode *word)
{
    Found *found = [NSMutableDictionary dictionary];
    NSString *key = [NSString stringWithFormat:@"%@%@%@", word->anyStart ? @"*" : @"", word->text, word->anyEnd ? @"*" : @""];
    if (!word->anyStart && !word->anyEnd) {
        FinchTerm *term = f->index->terms[word->text];
        if (term)
            weigh(f, term, 1, ^(FinchDocument *document, FinchPosting *posting, double weight) {
                credit(found, document->identifier, key, 0.5 + weight);
            });
        return found;
    }
    for (NSString *text in f->index->terms) {
        BOOL fits = word->anyStart && word->anyEnd ? [text containsString:word->text] : word->anyEnd ? [text hasPrefix:word->text] : [text hasSuffix:word->text];
        if (fits)
            weigh(f, f->index->terms[text], pow(0.8, (double)(text.length - word->text.length)), ^(FinchDocument *document, FinchPosting *posting, double weight) {
                credit(found, document->identifier, key, 0.5 + weight);
            });
    }
    return found;
}

static BOOL
has_position(FinchPosting *posting, uint32_t wanted)
{
    const uint32_t *all = posting->positions.bytes;
    size_t low = 0, high = posting->positions.length / sizeof *all;
    while (low < high) {
        size_t middle = (low + high) / 2;
        if (all[middle] < wanted)
            low = middle + 1;
        else
            high = middle;
    }
    return low < posting->positions.length / sizeof *all && all[low] == wanted;
}

static Found *
find_phrase(struct finder *f, NSArray<FinchNode *> *words)
{
    Found *found = [NSMutableDictionary dictionary];
    /* for each word, its postings and weights by document */
    NSMutableArray<NSMutableDictionary *> *each = [NSMutableArray array];
    for (FinchNode *word in words) {
        NSMutableDictionary *there = [NSMutableDictionary dictionary];
        FinchTerm *term = f->index->terms[word->text];
        if (term)
            weigh(f, term, 1, ^(FinchDocument *document, FinchPosting *posting, double weight) {
                there[@(document->identifier)] = @[posting, @(weight)];
            });
        [each addObject:there];
    }
    for (NSNumber *document in each[0]) {
        FinchPosting *first = each[0][document][0];
        const uint32_t *starts = first->positions.bytes;
        NSUInteger times = 0;
        BOOL whole = YES;
        for (NSDictionary *there in each)
            whole = whole && there[document];
        for (NSUInteger i = 0; whole && i < first->positions.length / sizeof *starts; i++) {
            BOOL here = YES;
            for (NSUInteger w = 1; here && w < each.count; w++)
                here = has_position(each[w][document][0], starts[i] + (uint32_t)w);
            times += here;
        }
        if (!whole || (f->near && !times))
            continue;
        for (NSUInteger w = 0; w < each.count; w++) {
            FinchPosting *posting = each[w][document][0];
            double weight = [each[w][document][1] doubleValue], count = (double)(posting->positions.length / sizeof(uint32_t));
            credit(found, document.longLongValue, f->near ? [NSString stringWithFormat:@"\"%lu %@", (unsigned long)w, words[w]->text] : words[w]->text,
                   0.5 + weight * (!f->near ? 1 : w ? 4 * (double)times * count : 2 * (double)times));
        }
    }
    return found;
}

static Found *find(struct finder *f, FinchNode *query);

/* Both sides' scores, a term's only once. */
static void
merge(Found *into, NSNumber *document, NSDictionary *scores)
{
    NSMutableDictionary *there = into[document];
    if (there)
        [there addEntriesFromDictionary:scores];
    else
        into[document] = [[scores mutableCopy] autorelease];
}

static Found *
find(struct finder *f, FinchNode *query)
{
    if (query->kind == kTerm)
        return find_word(f, query);
    if (query->kind == kPhrase)
        return find_phrase(f, query->parts);
    if (query->kind == kNot) /* with nothing to be taken from, it's what is asked for */
        return find(f, query->parts[0]);
    Found *found = nil;
    NSMutableArray<Found *> *without = [NSMutableArray array];
    for (FinchNode *part in query->parts) {
        Found *those = find(f, part);
        if (part->kind == kNot)
            [without addObject:those];
        else if (!found)
            found = those;
        else if (query->kind == kOr)
            for (NSNumber *document in those)
                merge(found, document, those[document]);
        else
            for (NSNumber *document in found.allKeys) {
                if (those[document])
                    merge(found, document, those[document]);
                else
                    [found removeObjectForKey:document];
            }
    }
    if (!found)
        return [NSMutableDictionary dictionary]; /* nothing but nots */
    for (Found *those in without)
        for (NSNumber *document in those) {
            if (query->kind == kAnd)
                [found removeObjectForKey:document];
            else /* or not this: macOS takes it as "or this" */
                merge(found, document, those[document]);
        }
    return found;
}

static Found *
find_query(SKIndexRef index, NSString *text, SKSearchOptions options)
{
    struct finder f = finder(index);
    FinchNode *query;
    if (options & kSKSearchOptionFindSimilar) {
        NSMutableArray *words = [NSMutableArray array];
        for (NSString *term in [index->analysis termsOfQueryWord:text])
            [words addObject:word_node(term)];
        query = words.count ? node(kOr, words) : nil;
    } else {
        struct parser p = {.text = text, .analysis = index->analysis, .either = (options & kSKSearchOptionSpaceMeansOR) != 0};
        query = parse_all(&p);
        if (p.wrong)
            query = nil;
    }
    return query ? find(&f, query) : [NSMutableDictionary dictionary];
}

static double
total(NSDictionary<NSString *, NSNumber *> *scores)
{
    double sum = 0;
    for (NSNumber *score in scores.objectEnumerator)
        sum += score.doubleValue;
    return sum;
}

#pragma mark - SKSearch

struct __SKSearch {
    CFRuntimeBase base;
    SKIndexRef index;
    NSString *query;
    SKSearchOptions options;
    Found *found; /* once it's asked for */
    NSArray<NSNumber *> *order;
    NSUInteger given;
    _Atomic bool cancelled;
};

static void
search_finalize(CFTypeRef value)
{
    SKSearchRef search = (SKSearchRef)value;
    CFRelease(search->index);
    [search->query release];
    [search->found release];
    [search->order release];
}

static const CFRuntimeClass search_class = {.className = "SKSearch", .finalize = search_finalize};

CFTypeID
SKSearchGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        type = _CFRuntimeRegisterClass(&search_class);
    });
    return type;
}

SKSearchRef
SKSearchCreate(SKIndexRef index, CFStringRef query, SKSearchOptions options)
{
    if (!index || !query)
        return NULL;
    SKSearchRef search = (SKSearchRef)_CFRuntimeCreateInstance(NULL, SKSearchGetTypeID(), sizeof(struct __SKSearch) - sizeof(CFRuntimeBase), NULL);
    if (!search)
        return NULL;
    search->index = (SKIndexRef)CFRetain(index);
    search->query = [(NSString *)query copy];
    search->options = options;
    search->found = nil;
    search->order = nil;
    search->given = 0;
    search->cancelled = false;
    return search;
}

void
SKSearchCancel(SKSearchRef search)
{
    if (search)
        search->cancelled = true;
}

Boolean
SKSearchFindMatches(SKSearchRef search, CFIndex most, SKDocumentID *documents, float *scores, CFTimeInterval time, CFIndex *count)
{
    if (count)
        *count = 0;
    if (!search || search->cancelled)
        return false;
    @autoreleasepool {
        if (!search->found) {
            FinchIndexLock(search->index);
            search->found = [find_query(search->index, search->query, search->options) retain];
            FinchIndexUnlock(search->index);
            search->order = [[search->found.allKeys sortedArrayUsingSelector:@selector(compare:)] retain];
        }
        CFIndex n = 0;
        for (; n < most && search->given < search->order.count; n++, search->given++) {
            NSNumber *document = search->order[search->given];
            if (documents)
                documents[n] = (SKDocumentID)document.longLongValue;
            if (scores)
                scores[n] = search->options & kSKSearchOptionNoRelevanceScores ? 0 : (float)total(search->found[document]);
        }
        if (count)
            *count = n;
        return search->given < search->order.count;
    }
}

void
SKIndexCopyInfoForDocumentIDs(SKIndexRef index, CFIndex count, SKDocumentID *documents, CFStringRef *names, SKDocumentID *parents)
{
    if (!index || !documents)
        return;
    FinchIndexLock(index);
    for (CFIndex i = 0; i < count; i++) {
        FinchDocument *document = index->documents[@(documents[i])];
        if (names)
            names[i] = document ? CFRetain(document->name) : NULL;
        if (parents)
            parents[i] = document ? (SKDocumentID)document->parent : 0;
    }
    FinchIndexUnlock(index);
}

void
SKIndexCopyDocumentRefsForDocumentIDs(SKIndexRef index, CFIndex count, SKDocumentID *documents, SKDocumentRef *references)
{
    for (CFIndex i = 0; index && documents && references && i < count; i++)
        references[i] = SKIndexCopyDocumentForDocumentID(index, documents[i]);
}

void
SKIndexCopyDocumentURLsForDocumentIDs(SKIndexRef index, CFIndex count, SKDocumentID *documents, CFURLRef *urls)
{
    for (CFIndex i = 0; index && documents && urls && i < count; i++) {
        SKDocumentRef reference = SKIndexCopyDocumentForDocumentID(index, documents[i]);
        urls[i] = reference ? SKDocumentCopyURL(reference) : NULL;
        if (reference)
            CFRelease(reference);
    }
}

#pragma mark - Groups (before Mac OS X 10.4)

struct __SKSearchGroup {
    CFRuntimeBase base;
    CFArrayRef indexes;
};

static void group_finalize(CFTypeRef value) { CFRelease(((SKSearchGroupRef)value)->indexes); }
static const CFRuntimeClass group_class = {.className = "SKSearchGroup", .finalize = group_finalize};

CFTypeID
SKSearchGroupGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        type = _CFRuntimeRegisterClass(&group_class);
    });
    return type;
}

SKSearchGroupRef
SKSearchGroupCreate(CFArrayRef indexes)
{
    if (!indexes)
        return NULL;
    SKSearchGroupRef group = (SKSearchGroupRef)_CFRuntimeCreateInstance(NULL, SKSearchGroupGetTypeID(), sizeof(struct __SKSearchGroup) - sizeof(CFRuntimeBase), NULL);
    if (group)
        group->indexes = CFArrayCreateCopy(NULL, indexes);
    return group;
}

CFArrayRef SKSearchGroupCopyIndexes(SKSearchGroupRef group) { return group ? CFRetain(group->indexes) : NULL; }

struct __SKSearchResults {
    CFRuntimeBase base;
    NSArray *all; /* @[document, index, score, term numbers], best first */
};

static void results_finalize(CFTypeRef value) { [((SKSearchResultsRef)value)->all release]; }
static const CFRuntimeClass results_class = {.className = "SKSearchResults", .finalize = results_finalize};

CFTypeID
SKSearchResultsGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        type = _CFRuntimeRegisterClass(&results_class);
    });
    return type;
}

/* The old kinds of search in terms of the new: "ranked" takes any of the words, "required" those with a + for sure, "prefix"
   words by their start; only "boolean" has operators. */
static Found *
find_old(SKIndexRef index, NSString *text, SKSearchType type)
{
    if (type == kSKSearchBooleanRanked)
        return find_query(index, text, kSKSearchOptionSpaceMeansOR);
    struct finder f = finder(index);
    NSMutableArray *any = [NSMutableArray array], *all = [NSMutableArray array];
    for (NSString *word in [text componentsSeparatedByCharactersInSet:NSCharacterSet.whitespaceAndNewlineCharacterSet])
        for (NSString *term in [index->analysis termsOfQueryWord:word]) {
            FinchNode *made = word_node(term);
            made->anyEnd = type == kSKSearchPrefixRanked;
            [any addObject:made];
            if (type == kSKSearchRequiredRanked && [word hasPrefix:@"+"])
                [all addObject:made];
        }
    if (!any.count)
        return [NSMutableDictionary dictionary];
    Found *found = find(&f, node(kOr, any));
    for (FinchNode *needed in all) {
        Found *those = find(&f, needed);
        for (NSNumber *document in found.allKeys)
            if (!those[document])
                [found removeObjectForKey:document];
    }
    return found;
}

static NSArray *
term_numbers(SKIndexRef index, FinchDocument *document, NSArray<NSString *> *keys)
{
    NSMutableArray *numbers = [NSMutableArray array];
    for (NSString *key in keys)
        for (FinchTerm *term in document->terms) {
            BOOL prefix = [key hasSuffix:@"*"];
            NSString *text = prefix ? [key substringToIndex:key.length - 1] : key;
            if ((prefix ? [term->text hasPrefix:text] : [term->text isEqualToString:text]) && ![numbers containsObject:@(term->identifier)])
                [numbers addObject:@(term->identifier)];
        }
    return numbers;
}

static SKSearchResultsRef
results(SKSearchGroupRef group, CFIndex most, void *context, SKSearchResultsFilterCallBack filter, BOOL listed, Found *(^search)(SKIndexRef index))
{
    if (!group || most < 0)
        return NULL;
    SKSearchResultsRef made = (SKSearchResultsRef)_CFRuntimeCreateInstance(NULL, SKSearchResultsGetTypeID(), sizeof(struct __SKSearchResults) - sizeof(CFRuntimeBase), NULL);
    if (!made)
        return NULL;
    @autoreleasepool {
        NSMutableArray *all = [NSMutableArray array];
        for (id each in (NSArray *)group->indexes) {
            SKIndexRef index = (SKIndexRef)each;
            FinchIndexLock(index);
            Found *found = search(index);
            double best = 0;
            for (NSDictionary *scores in found.objectEnumerator)
                best = MAX(best, total(scores));
            for (NSNumber *document in [found.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
                SKDocumentRef reference = FinchIndexCopyReference(index, index->documents[document]);
                if (!filter || filter(index, reference, context))
                    [all addObject:@[(id)reference, each, @(total(found[document]) / best), listed ? term_numbers(index, index->documents[document], [found[document] allKeys]) : NSNull.null]];
                CFRelease(reference);
            }
            FinchIndexUnlock(index);
        }
        [all sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSArray *a, NSArray *b) { return [b[2] compare:a[2]]; }];
        if (all.count > (NSUInteger)most)
            [all removeObjectsInRange:NSMakeRange((NSUInteger)most, all.count - (NSUInteger)most)];
        made->all = [all copy];
    }
    return made;
}

SKSearchResultsRef
SKSearchResultsCreateWithQuery(SKSearchGroupRef group, CFStringRef query, SKSearchType type, CFIndex most, void *context, SKSearchResultsFilterCallBack filter)
{
    if (!query)
        return NULL;
    return results(group, most, context, filter, type == kSKSearchRanked || type == kSKSearchPrefixRanked, ^Found *(SKIndexRef index) { return find_old(index, (NSString *)query, type); });
}

SKSearchResultsRef
SKSearchResultsCreateWithDocuments(SKSearchGroupRef group, CFArrayRef examples, CFIndex most, void *context, SKSearchResultsFilterCallBack filter)
{
    if (!examples)
        return NULL;
    return results(group, most, context, filter, NO, ^Found *(SKIndexRef index) {
        if (index->type == kSKIndexInverted) /* it takes a vector index */
            return [NSMutableDictionary dictionary];
        NSMutableDictionary *words = [NSMutableDictionary dictionary];
        for (id example in (NSArray *)examples) {
            FinchDocument *document = FinchIndexDocument(index, (SKDocumentRef)example);
            for (FinchTerm *term in document ? document->terms : nil)
                words[term->text] = word_node(term->text);
        }
        struct finder f = finder(index);
        return words.count ? find(&f, node(kOr, words.allValues)) : [NSMutableDictionary dictionary];
    });
}

CFIndex SKSearchResultsGetCount(SKSearchResultsRef found) { return found ? (CFIndex)found->all.count : 0; }

CFIndex
SKSearchResultsGetInfoInRange(SKSearchResultsRef found, CFRange range, SKDocumentRef *documents, SKIndexRef *indexes, float *scores)
{
    CFIndex n = 0;
    for (CFIndex i = range.location; found && i >= 0 && i < range.location + range.length && i < (CFIndex)found->all.count; i++, n++) {
        NSArray *each = found->all[(NSUInteger)i];
        if (documents)
            documents[n] = (SKDocumentRef)each[0];
        if (indexes)
            indexes[n] = (SKIndexRef)each[1];
        if (scores)
            scores[n] = [each[2] floatValue];
    }
    return n;
}

/* (items count from 1 here, as on macOS) */
CFArrayRef
SKSearchResultsCopyMatchingTerms(SKSearchResultsRef found, CFIndex item)
{
    if (!found || item < 1 || item > (CFIndex)found->all.count)
        return NULL;
    id numbers = found->all[(NSUInteger)item - 1][3];
    return numbers == NSNull.null ? NULL : CFRetain(numbers);
}
