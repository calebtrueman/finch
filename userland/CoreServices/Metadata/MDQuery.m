/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * MDQuery (MDQuery.h) over the file system. macOS asks Spotlight's index; Finch has none yet, so a query walks its
 * scopes on a queue of its own and tests each file, and text content is read out of the files as it goes (MDText.m).
 * Results reach the query on the run loop of the thread that executes it, or on its dispatch queue, in the batches
 * its parameters ask for; a live query then watches its scopes through FSEvents. Finch's
 * only tells of changes in a folder itself, not further down (FSEvents.c), so up to MOST_WATCHED of the folders that
 * were walked are watched too. As in Spotlight, hidden files, what is inside packages, and folders with a .metadata_never_index aren't found, nor is a scope's own folder.
 *
 * The query language: NAME OP VALUE with == = != < <= > >=, &&, ||, ! and parentheses, InRange(NAME, A, B),
 * true and false, * for any attribute, $time functions, and strings with * for anything and the flags c (case),
 * d (diacritics) and w (words). What follows a whole expression is ignored, as on macOS.
 */
#import "Metadata_Finch.h"
#include <fts.h>
#include <sys/mount.h>
#include <sys/stat.h>
#include <unistd.h>

enum { MOST_WATCHED = 512 };

#pragma mark - Expressions

typedef enum { ALWAYS, NEVER, AND, OR, NOT, COMPARE, RANGE } Kind;
typedef enum { EQ, NE, LT, LE, GT, GE } Op;

@interface FinchMDTerm : NSObject {
@public
    Kind kind;
    Op op;
    NSString *name;
    id value, upper; /* an NSString, or for a $time one an NSArray of its name and argument */
    BOOL fold, plain, words;
    FinchMDTerm *left, *right;
}
@end

@implementation FinchMDTerm

- (void)dealloc
{
    [name release];
    [value release];
    [upper release];
    [left release];
    [right release];
    [super dealloc];
}

- (int)texts
{
    return (kind == COMPARE && [name isEqualToString:@"kMDItemTextContent"]) + left.texts + right.texts;
}

@end

typedef struct {
    NSString *s;
    NSUInteger at;
} Input;

static unichar
look(Input *in)
{
    return in->at < in->s.length ? [in->s characterAtIndex:in->at] : 0;
}

static void
blanks(Input *in)
{
    while (look(in) && look(in) <= ' ')
        in->at++;
}

static BOOL
take(Input *in, NSString *word)
{
    blanks(in);
    if (in->s.length - in->at < word.length || [in->s compare:word options:NSLiteralSearch range:NSMakeRange(in->at, word.length)] != NSOrderedSame)
        return NO;
    in->at += word.length;
    return YES;
}

static NSString *
take_name(Input *in)
{
    blanks(in);
    NSUInteger from = in->at;
    if (look(in) == '*')
        while (look(in) == '*')
            in->at++;
    else
        while (look(in) == '_' || look(in) == ':' || look(in) == '.' || look(in) == '-' || look(in) == '$' || (look(in) && [NSCharacterSet.alphanumericCharacterSet characterIsMember:look(in)]))
            in->at++;
    return in->at > from ? [in->s substringWithRange:NSMakeRange(from, in->at - from)] : nil;
}

/* A quoted string keeps its backslashes: a star after one is a star. */
static id
take_value(Input *in, FinchMDTerm *t)
{
    blanks(in);
    unichar q = look(in);
    NSUInteger from = in->at;
    if (q == '"' || q == '\'') {
        for (from = ++in->at; look(in) && look(in) != q; in->at++)
            if (look(in) == '\\' && in->at + 1 < in->s.length)
                in->at++;
        NSString *s = [in->s substringWithRange:NSMakeRange(from, in->at - from)];
        if (look(in))
            in->at++;
        for (; [NSCharacterSet.letterCharacterSet characterIsMember:look(in)] && look(in); in->at++) {
            t->fold |= look(in) == 'c';
            t->plain |= look(in) == 'd';
            t->words |= look(in) == 'w';
        }
        return s;
    }
    if (q == '(') { /* a value may be in parentheses */
        in->at++;
        id inside = take_value(in, t);
        take(in, @")");
        return inside;
    }
    while (look(in) > ' ' && !strchr("()&|,", look(in) < 128 ? look(in) : 'a'))
        in->at++;
    if (in->at == from)
        return nil;
    NSString *s = [in->s substringWithRange:NSMakeRange(from, in->at - from)];
    if (![s hasPrefix:@"$time."])
        return s;
    NSString *argument = @"";
    if (look(in) == '(') {
        NSRange end = [in->s rangeOfString:@")" options:0 range:NSMakeRange(in->at, in->s.length - in->at)];
        if (end.location == NSNotFound)
            end = NSMakeRange(in->s.length, 0);
        argument = [in->s substringWithRange:NSMakeRange(in->at + 1, end.location - in->at - 1)];
        in->at = NSMaxRange(end);
    }
    return @[ [s substringFromIndex:6], argument ];
}

static FinchMDTerm *either(Input *in);

static FinchMDTerm *
term(Kind kind, FinchMDTerm *left, FinchMDTerm *right)
{
    FinchMDTerm *t = [[FinchMDTerm new] autorelease];
    t->kind = kind;
    /* (files are read last: what the other side says may settle it) */
    BOOL swap = right && left.texts && !right.texts;
    t->left = [swap ? right : left retain];
    t->right = [swap ? left : right retain];
    return t;
}

static FinchMDTerm *
single(Input *in)
{
    if (take(in, @"!")) {
        blanks(in);
        FinchMDTerm *t = look(in) == '!' ? nil : single(in);
        return t ? term(NOT, t, nil) : nil;
    }
    if (take(in, @"(")) {
        FinchMDTerm *t = either(in);
        return t && take(in, @")") ? t : nil;
    }
    FinchMDTerm *t = term(COMPARE, nil, nil);
    if (take(in, @"InRange(")) {
        t->kind = RANGE;
        t->name = [take_name(in) copy];
        if (!t->name || !take(in, @","))
            return nil;
        t->value = [take_value(in, t) retain];
        if (!t->value || !take(in, @","))
            return nil;
        t->upper = [take_value(in, t) retain];
        take(in, @")");
        return t->upper ? t : nil;
    }
    blanks(in);
    if (look(in) == '"' || look(in) == '\'') /* a name may be in quotes */
        t->name = [take_value(in, [[FinchMDTerm new] autorelease]) copy];
    else
        t->name = [take_name(in) copy];
    if (!t->name)
        return nil;
    static NSString *const ops[] = {@"==", @"!=", @"<=", @">=", @"<", @">", @"="};
    static const Op means[] = {EQ, NE, LE, GE, LT, GT, EQ};
    for (int i = 0; i < 7; i++)
        if (take(in, ops[i])) {
            t->op = means[i];
            t->value = [take_value(in, t) retain];
            return t->value ? t : nil;
        }
    if (![t->name caseInsensitiveCompare:@"true"] || ![t->name caseInsensitiveCompare:@"false"]) {
        t->kind = [t->name caseInsensitiveCompare:@"true"] ? NEVER : ALWAYS;
        return t;
    }
    return nil;
}

static FinchMDTerm *
both(Input *in)
{
    FinchMDTerm *t = single(in);
    while (t && take(in, @"&&")) {
        FinchMDTerm *r = single(in);
        t = r ? term(AND, t, r) : nil;
    }
    blanks(in);
    return look(in) == '&' ? nil : t;
}

static FinchMDTerm *
either(Input *in)
{
    FinchMDTerm *t = both(in);
    while (t && take(in, @"||")) {
        FinchMDTerm *r = both(in);
        t = r ? term(OR, t, r) : nil;
    }
    blanks(in);
    return look(in) == '|' ? nil : t;
}

#pragma mark - Comparing

static NSDate *
moment(NSString *name, NSString *argument)
{
    if ([name isEqualToString:@"iso"]) {
        NSISO8601DateFormatter *f = [[NSISO8601DateFormatter new] autorelease];
        return [f dateFromString:[argument stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@" \"'"]]];
    }
    NSInteger n = argument.integerValue;
    NSDate *now = [NSDate date], *from = nil;
    if ([name isEqualToString:@"now"])
        return [now dateByAddingTimeInterval:argument.doubleValue];
    NSCalendar *c = [NSCalendar currentCalendar];
    NSCalendarUnit unit = NSCalendarUnitDay;
    if ([name isEqualToString:@"yesterday"])
        n--;
    else if ([name isEqualToString:@"tomorrow"])
        n++;
    else if ([name isEqualToString:@"this_week"])
        unit = NSCalendarUnitWeekOfYear;
    else if ([name isEqualToString:@"this_month"])
        unit = NSCalendarUnitMonth;
    else if ([name isEqualToString:@"this_year"])
        unit = NSCalendarUnitYear;
    else if (![name isEqualToString:@"today"])
        return nil;
    [c rangeOfUnit:unit startDate:&from interval:NULL forDate:now];
    return [c dateByAddingUnit:unit value:n toDate:from options:0];
}

static BOOL
is_word(unichar c)
{
    return [NSCharacterSet.alphanumericCharacterSet characterIsMember:c];
}

/* A word starts or ends at `i`: at anything but a letter or digit, and where a capital follows a small letter. */
static BOOL
boundary(NSString *s, NSUInteger i)
{
    if (i == 0 || i >= s.length)
        return YES;
    unichar a = [s characterAtIndex:i - 1], b = [s characterAtIndex:i];
    return !is_word(a) || !is_word(b) ||
           ([NSCharacterSet.lowercaseLetterCharacterSet characterIsMember:a] && [NSCharacterSet.uppercaseLetterCharacterSet characterIsMember:b]);
}

/* What is between a pattern's stars, without its backslashes. */
static NSArray *
pieces(NSString *pattern, BOOL oneSpace)
{
    NSMutableArray *a = [NSMutableArray array];
    NSMutableString *piece = [NSMutableString string];
    for (NSUInteger i = 0; i < pattern.length; i++) {
        unichar c = [pattern characterAtIndex:i];
        if (c == '*') {
            [a addObject:piece];
            piece = [NSMutableString string];
            continue;
        }
        if (c == '\\' && i + 1 < pattern.length)
            c = [pattern characterAtIndex:++i];
        if (oneSpace && c == ' ' && [piece hasSuffix:@" "])
            continue;
        [piece appendFormat:@"%C", c];
    }
    [a addObject:piece];
    return a;
}

/* How often the pattern is in the string (whole strings: once or never), stopping at `most`. */
static NSUInteger
matches(NSString *s, FinchMDTerm *t, BOOL words, NSUInteger most)
{
    NSArray *p = pieces(t->value, words);
    NSStringCompareOptions o = (t->fold ? NSCaseInsensitiveSearch : 0) | (t->plain ? NSDiacriticInsensitiveSearch : 0);
    NSUInteger n = s.length, count = p.count;
    if (count == 1 && ![p[0] length])
        return !words && n == 0;
    if (!words) {
        NSUInteger at = 0;
        for (NSUInteger i = 0; i < count; i++) {
            if (![p[i] length])
                continue;
            BOOL first = i == 0, last = i == count - 1;
            NSRange r = [s rangeOfString:p[i] options:o | (first ? NSAnchoredSearch : last ? NSAnchoredSearch | NSBackwardsSearch : 0) range:NSMakeRange(at, n - at)];
            if (r.location == NSNotFound || (first && last && NSMaxRange(r) != n))
                return 0;
            at = NSMaxRange(r);
        }
        return 1;
    }
    NSUInteger first = 0, found = 0;
    while (first < count && ![p[first] length])
        first++;
    if (first == count)
        return n > 0; /* nothing but stars */
    for (NSUInteger from = 0; from < n && found < most;) {
        NSRange r = [s rangeOfString:p[first] options:o range:NSMakeRange(from, n - from)];
        if (r.location == NSNotFound || !r.length)
            break;
        from = r.location + 1;
        if (first == 0 && !boundary(s, r.location))
            continue;
        /* the other pieces, in the same word */
        NSUInteger at = NSMaxRange(r);
        BOOL ok = YES;
        for (NSUInteger i = first + 1; i < count && ok; i++) {
            if (![p[i] length])
                continue;
            NSUInteger end = at;
            while (end < n && is_word([s characterAtIndex:end]))
                end++;
            end = MIN(n, end + [p[i] length]);
            NSRange x = {at, 0};
            ok = NO;
            for (NSUInteger look = at; look < end && !ok; look = x.location + 1) {
                x = [s rangeOfString:p[i] options:o range:NSMakeRange(look, end - look)];
                if (x.location == NSNotFound)
                    break;
                ok = i < count - 1 || boundary(s, NSMaxRange(x));
            }
            at = NSMaxRange(x);
        }
        if (ok && ([p.lastObject length] == 0 || boundary(s, at))) {
            found++;
            from = MAX(from, at);
        }
    }
    return found;
}

static BOOL
holds(Op op, NSComparisonResult r)
{
    switch (op) {
    case EQ: return r == NSOrderedSame;
    case NE: return r != NSOrderedSame;
    case LT: return r == NSOrderedAscending;
    case LE: return r != NSOrderedDescending;
    case GT: return r == NSOrderedDescending;
    case GE: return r != NSOrderedAscending;
    }
    return NO;
}

static BOOL
compares(id have, id want, Op op, FinchMDTerm *t)
{
    if (!have)
        return NO;
    if ([have isKindOfClass:[NSArray class]]) {
        for (id one in have)
            if (compares(one, want, op, t))
                return YES;
        return NO;
    }
    NSDate *when = [want isKindOfClass:[NSArray class]] ? moment(want[0], want[1]) : nil;
    if ([have isKindOfClass:[NSString class]]) /* (strings have no order in a query) */
        return op == EQ && !when && [want isKindOfClass:[NSString class]] && matches(have, t, t->words, 1);
    NSNumber *number = when ? @(when.timeIntervalSinceReferenceDate) : nil;
    if (!number && [want isKindOfClass:[NSString class]]) {
        if ([want isEqualToString:@"*"])
            return op == EQ;
        double d = 0;
        NSScanner *in = [NSScanner scannerWithString:want];
        if ([want isEqualToString:@"true"] || [want isEqualToString:@"false"])
            number = @([want isEqualToString:@"true"]);
        else if ([in scanDouble:&d] && in.atEnd)
            number = @(d);
    }
    if (!number)
        return NO;
    if ([have isKindOfClass:[NSDate class]])
        have = @([have timeIntervalSinceReferenceDate]);
    return [have isKindOfClass:[NSNumber class]] && holds(op, [have compare:number]);
}

/* Whether a file answers a query; `relevance` is of its text, when the query asks about that once. */
static BOOL
answers(FinchMDTerm *t, NSString *path, double *relevance)
{
    switch (t->kind) {
    case ALWAYS: return YES;
    case NEVER: return NO;
    case AND: return answers(t->left, path, relevance) && answers(t->right, path, relevance);
    case OR: return answers(t->left, path, relevance) || answers(t->right, path, relevance);
    case NOT: return !answers(t->left, path, relevance);
    case RANGE: {
        id v = FinchMDAttribute(path, t->name);
        return v && compares(v, t->value, GE, t) && compares(v, t->upper, LE, t);
    }
    case COMPARE: break;
    }
    if ([t->name isEqualToString:@"kMDItemTextContent"]) {
        if (![t->value isKindOfClass:[NSString class]] || (t->op != EQ && t->op != NE))
            return NO;
        NSString *text = [(NSString *)_FinchMDCopyTextContent((CFStringRef)path) autorelease];
        NSUInteger n = text ? matches(text, t, YES, relevance ? 1000 : 1) : 0;
        /* more often, and in less text, is more relevant; from 0 to 1 */
        if (n && relevance)
            *relevance = n / (n + sqrt(text.length / 1000.0));
        return (n > 0) == (t->op == EQ);
    }
    Op op = t->op == NE ? EQ : t->op;
    BOOL yes = NO;
    if ([t->name isEqualToString:@"*"]) {
        for (NSString *name in FinchMDNames())
            if (![name isEqualToString:@"kMDItemPath"] && (yes = compares(FinchMDAttribute(path, name), t->value, op, t)))
                break;
    } else {
        yes = compares(FinchMDAttribute(path, t->name), t->value, op, t);
    }
    return yes == (t->op != NE);
}

#pragma mark - The query

@interface FinchMDResult : NSObject {
@public
    NSString *path;
    NSMutableDictionary *values; /* of the attributes the query was asked to collect */
    const void *object;          /* the caller's, or the MDItem */
}
@end

@implementation FinchMDResult

- (void)dealloc
{
    [path release];
    [values release];
    [super dealloc];
}

@end

typedef struct {
    void *function, *context;
    CFArrayCallBacks callbacks;
} Maker;

@interface FinchMDQuery : NSObject {
@public
    MDQueryRef ref; /* not retained */
    NSString *string;
    FinchMDTerm *term;
    NSArray *lists, *sorting, *order, *scopes, *items;
    NSMutableDictionary *flags, *made; /* made: the caller's values, by name and value */
    MDQueryBatchingParams batch;
    Maker results, values;
    MDQuerySortComparatorFunction compare;
    void *compareContext;
    CFComparisonResult (^compareBlock)(const CFTypeRef[], const CFTypeRef[]);
    CFIndex most;
    dispatch_queue_t queue;
    CFRunLoopRef loop;
    NSMutableArray *found;
    NSMutableDictionary *byPath;
    BOOL ran, complete, live, ordered;
    _Atomic BOOL stopped;
    _Atomic int disabled;
    /* handed over by the gathering queue, under @synchronized(self) */
    /* results; or for one that no longer answers, its path; or for a folder gone through, an array of its path */
    NSMutableArray *incoming;
    BOOL gathered, scheduled, progressed;
    FSEventStreamRef stream;
    dispatch_queue_t work;
    NSMutableArray *walked; /* the folders gone through, for watching; the gathering queue's */
    time_t looked; /* when the folders were last gone through */
}
- (NSArray *)places;
@end

struct __MDQuery {
    uintptr_t isa;
    uint64_t info;
    FinchMDQuery *q;
};

static FinchMDQuery *
of(MDQueryRef r)
{
    return r ? ((struct __MDQuery *)r)->q : nil;
}

@implementation FinchMDQuery

- (void)dealloc
{
    for (FinchMDResult *r in found)
        [self forget:r];
    CFArrayReleaseCallBack drop = values.callbacks.release;
    if (drop)
        for (NSValue *v in made.allValues)
            if (v.pointerValue)
                drop(NULL, v.pointerValue);
    [string release];
    [term release];
    [lists release];
    [sorting release];
    [order release];
    [scopes release];
    [items release];
    [flags release];
    [made release];
    [compareBlock release];
    [found release];
    [byPath release];
    [walked release];
    [incoming release];
    if (queue)
        dispatch_release(queue);
    if (work)
        dispatch_release(work);
    if (loop)
        CFRelease(loop);
    [super dealloc];
}

- (void)forget:(FinchMDResult *)r
{
    if (r->object) {
        if (!results.function)
            CFRelease(r->object);
        else if (results.callbacks.release)
            results.callbacks.release(NULL, r->object);
    }
    r->object = NULL;
    [r->path release];
    r->path = nil;
    [r->values release];
    r->values = nil;
}

- (const void *)objectOf:(FinchMDResult *)r
{
    if (r->object)
        return r->object;
    MDItemRef item = MDItemCreate(NULL, (CFStringRef)r->path);
    if (!results.function)
        return r->object = item;
    if (item) {
        r->object = ((MDQueryCreateResultFunction)results.function)(ref, item, results.context);
        CFRelease(item);
    }
    return r->object;
}

/* A file's result if it answers, or nil. (On the gathering queue.) */
- (FinchMDResult *)test:(NSString *)path
{
    double relevance = -1;
    if (!answers(term, path, term.texts == 1 ? &relevance : NULL))
        return nil;
    FinchMDResult *r = [[FinchMDResult new] autorelease];
    r->path = [path copy];
    r->values = [NSMutableDictionary new];
    for (NSArray *names in @[ lists, sorting ])
        for (NSString *name in names) {
            id v = [name isEqualToString:(id)kMDQueryResultContentRelevance] ? (relevance >= 0 ? @(relevance) : nil) : FinchMDAttribute(path, name);
            if (v)
                r->values[name] = v;
        }
    return r;
}

#pragma mark Gathering

/* The folders a scope stands for. */
static NSArray *
folders(id scope)
{
    if ([scope isKindOfClass:[NSURL class]])
        scope = [scope isFileURL] ? [scope path] : nil;
    if (![scope isKindOfClass:[NSString class]])
        return @[];
    if ([scope hasPrefix:@"/"]) {
        /* (by its real name, as changes are told of) */
        char real[PATH_MAX];
        return realpath([scope fileSystemRepresentation], real) ? @[ [NSFileManager.defaultManager stringWithFileSystemRepresentation:real length:strlen(real)] ] : @[];
    }
    if ([scope isEqualToString:(id)kMDQueryScopeHome])
        return @[ NSHomeDirectory() ];
    BOOL computer = [scope isEqualToString:(id)kMDQueryScopeComputer] || [scope isEqualToString:(id)kMDQueryScopeComputerIndexed];
    BOOL network = [scope isEqualToString:(id)kMDQueryScopeNetwork] || [scope isEqualToString:(id)kMDQueryScopeNetworkIndexed];
    if ([scope isEqualToString:(id)kMDQueryScopeAllIndexed])
        computer = network = YES;
    NSMutableArray *a = [NSMutableArray array];
    if (computer)
        [a addObjectsFromArray:@[ @"/Applications", @"/System/Applications", @"/Library", @"/Users" ]];
    struct statfs *m;
    int n = computer || network ? getmntinfo_r_np(&m, MNT_NOWAIT) : 0;
    for (int i = 0; i < n; i++)
        if (!(m[i].f_flags & MNT_DONTBROWSE) && strcmp(m[i].f_mntonname, "/") && ((m[i].f_flags & MNT_LOCAL) ? computer : network))
            [a addObject:@(m[i].f_mntonname)];
    if (n > 0)
        free(m);
    return a;
}

static BOOL
is_package(NSString *path)
{
    if (!path.pathExtension.length)
        return NO;
    return [FinchMDAttribute(path, @"kMDItemContentTypeTree") containsObject:@"com.apple.package"];
}

static BOOL
is_hidden(const char *name, const struct stat *st)
{
    return name[0] == '.' || (st->st_flags & UF_HIDDEN);
}

/* Calls `each` with what is in a folder, all the way down, until it says no. The folders are added to `walked`. */
static BOOL
walk(NSString *folder, NSMutableArray *walked, BOOL (^each)(NSString *))
{
    char *roots[] = {(char *)folder.fileSystemRepresentation, NULL};
    FTS *fts = fts_open(roots, FTS_PHYSICAL | FTS_NOCHDIR, NULL);
    BOOL on = YES;
    for (FTSENT *e; on && fts && (e = fts_read(fts));) {
        if (e->fts_info == FTS_DP || e->fts_info == FTS_DNR || e->fts_info == FTS_ERR || e->fts_info == FTS_NS)
            continue;
        BOOL dir = e->fts_info == FTS_D;
        if (e->fts_level > 0 && is_hidden(e->fts_name, e->fts_statp)) {
            fts_set(fts, e, FTS_SKIP);
            continue;
        }
        @autoreleasepool {
            NSString *path = [NSFileManager.defaultManager stringWithFileSystemRepresentation:e->fts_path length:e->fts_pathlen];
            if (dir && (!strcmp(e->fts_path, "/System/Volumes") || !access([path stringByAppendingPathComponent:@".metadata_never_index"].fileSystemRepresentation, F_OK) ||
                        (e->fts_level > 0 && is_package(path))))
                fts_set(fts, e, FTS_SKIP);
            else if (dir && walked.count < MOST_WATCHED && ![walked containsObject:path])
                [walked addObject:path];
            if (e->fts_level > 0)
                on = each(path);
        }
    }
    if (fts)
        fts_close(fts);
    return on;
}

- (NSArray *)places
{
    NSMutableArray *a = [NSMutableArray array];
    for (id scope in scopes ?: @[ (id)kMDQueryScopeAllIndexed ])
        for (NSString *f in folders(scope))
            if (![a containsObject:f] && !access(f.fileSystemRepresentation, F_OK))
                [a addObject:f];
    /* (one inside another would be walked twice) */
    for (NSString *f in [[a copy] autorelease])
        for (NSString *g in [[a copy] autorelease])
            if (f != g && [f hasPrefix:[g isEqualToString:@"/"] ? g : [g stringByAppendingString:@"/"]] && !is_apart(f, g))
                [a removeObject:f];
    return a;
}

/* Whether a walk of `outer` wouldn't come to `inner`: something on the way is hidden or a package. */
static BOOL
is_apart(NSString *inner, NSString *outer)
{
    for (NSString *p = inner; p.length > outer.length && p.length > 1; p = p.stringByDeletingLastPathComponent) {
        struct stat st;
        if (lstat(p.fileSystemRepresentation, &st) || is_hidden(p.lastPathComponent.fileSystemRepresentation, &st) || is_package(p) || [p isEqualToString:@"/System/Volumes"])
            return YES;
    }
    return NO;
}

- (void)handOver:(id)result
{
    @synchronized(self) {
        [incoming addObject:result];
    }
}

/* Has what was handed over taken in, where the query lives. */
- (void)schedule
{
    @synchronized(self) {
        if (scheduled || stopped)
            return;
        scheduled = YES;
    }
    void (^take)(void) = ^{ [self takeIn]; };
    if (queue) {
        dispatch_async(queue, take);
    } else {
        CFRunLoopPerformBlock(loop, kCFRunLoopCommonModes, take);
        CFRunLoopWakeUp(loop);
    }
}

- (void)gather:(BOOL)alone
{
    __block CFAbsoluteTime since = CFAbsoluteTimeGetCurrent();
    __block BOOL first = YES;
    __block CFIndex count = 0;
    BOOL (^each)(NSString *) = ^BOOL(NSString *path) {
        FinchMDResult *r = [self test:path];
        if (r) {
            [self handOver:r];
            count++;
        }
        NSUInteger waiting = 0;
        @synchronized(self) {
            waiting = incoming.count;
        }
        if (!alone && waiting && (waiting >= (first ? batch.first_max_num : batch.progress_max_num) ||
                                  (CFAbsoluteTimeGetCurrent() - since) * 1000 >= (first ? batch.first_max_ms : batch.progress_max_ms))) {
            first = NO;
            since = CFAbsoluteTimeGetCurrent();
            [self schedule];
        }
        /* (the first few in order are only known once all are) */
        return !stopped && !(most > 0 && count >= most && !ordered);
    };
    if (items) {
        for (NSString *path in items)
            @autoreleasepool {
                if (!access(path.fileSystemRepresentation, F_OK) && !each(path))
                    break;
            }
    } else {
        for (NSString *f in self.places)
            if (!walk(f, walked, each))
                break;
    }
    @synchronized(self) {
        gathered = YES;
    }
}

#pragma mark Taking in

- (NSComparisonResult)order:(FinchMDResult *)a and:(FinchMDResult *)b
{
    if (compare || compareBlock) {
        NSUInteger n = sorting.count;
        CFTypeRef x[n + 1], y[n + 1];
        for (NSUInteger i = 0; i < n; i++) {
            x[i] = (CFTypeRef)a->values[sorting[i]];
            y[i] = (CFTypeRef)b->values[sorting[i]];
        }
        return (NSComparisonResult)(compareBlock ? compareBlock(x, y) : compare(x, y, compareContext));
    }
    for (NSString *name in order) {
        id x = a->values[name], y = b->values[name];
        NSComparisonResult r = NSOrderedSame;
        if (!x || !y)
            r = x ? NSOrderedDescending : y ? NSOrderedAscending : NSOrderedSame;
        else if ([x isKindOfClass:[NSString class]] && [y isKindOfClass:[NSString class]])
            r = (NSComparisonResult)CFStringCompare((CFStringRef)x, (CFStringRef)y, kCFCompareNonliteral | kCFCompareLocalized | kCFCompareNumerically);
        else if (([x isKindOfClass:[NSNumber class]] && [y isKindOfClass:[NSNumber class]]) || ([x isKindOfClass:[NSDate class]] && [y isKindOfClass:[NSDate class]]))
            r = [x compare:y];
        if (r != NSOrderedSame)
            return [flags[name] unsignedIntValue] & kMDQueryReverseSortOrderFlag ? -r : r;
    }
    return NSOrderedSame;
}

- (void)sort
{
    if (compare || compareBlock || order.count)
        [found sortWithOptions:NSSortStable usingComparator:^(id a, id b) { return [self order:a and:b]; }];
}

- (void)post:(CFStringRef)name info:(NSDictionary *)info
{
    CFNotificationCenterPostNotification(CFNotificationCenterGetLocalCenter(), name, ref, (CFDictionaryRef)info, true);
}

- (void)takeIn
{
    if (!ref || disabled) { /* (enabling them comes back to it) */
        @synchronized(self) {
            scheduled = NO;
        }
        return;
    }
    NSArray *new;
    BOOL last;
    @synchronized(self) {
        scheduled = NO;
        new = [[incoming copy] autorelease];
        [incoming removeAllObjects];
        last = gathered && !complete;
    }
    MDQueryRef keep = (MDQueryRef)CFRetain(ref);
    NSMutableArray *added = [NSMutableArray array], *changed = [NSMutableArray array], *removed = [NSMutableArray array], *gone = [NSMutableArray array];
    BOOL any = NO;
    NSMutableArray *each = [NSMutableArray arrayWithCapacity:new.count];
    for (id n in new) {
        [each addObject:n];
        if ([n isKindOfClass:[NSString class]] && [n hasSuffix:@"/"]) /* a folder that went: all that was in it */
            for (NSString *p in byPath)
                if ([p hasPrefix:n])
                    [each addObject:p];
        if ([n isKindOfClass:[NSArray class]]) { /* a folder something changed in: those that aren't there any more */
            [each removeLastObject];
            for (NSString *p in byPath)
                if ([p hasPrefix:n[0]] && access(p.fileSystemRepresentation, F_OK))
                    [each addObject:p];
        }
    }
    for (id n in each) {
        NSString *path = [n isKindOfClass:[NSString class]] ? n : ((FinchMDResult *)n)->path;
        FinchMDResult *old = byPath[path];
        if (n == path) {
            if (!old)
                continue;
            if (old->object)
                [removed addObject:(id)old->object];
            [gone addObject:old];
            [found removeObjectIdenticalTo:old];
            [byPath removeObjectForKey:path];
        } else if (old) {
            [old->values setDictionary:((FinchMDResult *)n)->values];
            [self forget:n];
            if (old->object)
                [changed addObject:(id)old->object];
        } else {
            [found addObject:n];
            byPath[path] = n;
            if (complete)
                [added addObject:n];
        }
        any = YES;
    }
    if (any)
        [self sort];
    while (most > 0 && found.count > (NSUInteger)most) {
        FinchMDResult *r = found.lastObject;
        [gone addObject:r];
        [added removeObjectIdenticalTo:r];
        [byPath removeObjectForKey:r->path];
        [found removeLastObject];
    }
    if (!complete && (any || (last && !progressed && !stopped))) {
        progressed = YES;
        [self post:kMDQueryProgressNotification info:@{}];
    }
    if (any && complete) {
        NSMutableDictionary *info = [NSMutableDictionary dictionary];
        NSMutableArray *objects = [NSMutableArray array];
        for (FinchMDResult *r in added)
            if ([self objectOf:r])
                [objects addObject:(id)r->object];
        if (objects.count)
            info[(id)kMDQueryUpdateAddedItems] = objects;
        if (changed.count)
            info[(id)kMDQueryUpdateChangedItems] = changed;
        if (removed.count)
            info[(id)kMDQueryUpdateRemovedItems] = removed;
        [self post:kMDQueryDidUpdateNotification info:info];
    }
    if (last && !stopped) {
        complete = YES;
        [self post:kMDQueryDidFinishNotification info:nil];
    }
    for (FinchMDResult *r in gone)
        [self forget:r];
    CFRelease(keep);
}

#pragma mark Watching

/* What changed at a path: it and, for a folder, what is in it. (On the gathering queue.) */
- (void)look:(NSString *)path deep:(BOOL)deep
{
    struct stat st;
    BOOL there = !lstat(path.fileSystemRepresentation, &st), inside = NO;
    for (NSString *f in self.places)
        if ([path hasPrefix:[f isEqualToString:@"/"] ? f : [f stringByAppendingString:@"/"]] && !(there && is_apart(path, f)) &&
            !is_apart(path.stringByDeletingLastPathComponent, f))
            inside = YES;
    if (there && inside) {
        FinchMDResult *r = [self test:path];
        [self handOver:r ?: path];
        if (deep && S_ISDIR(st.st_mode) && !is_package(path)) {
            NSUInteger before = walked.count;
            walk(path, walked, ^BOOL(NSString *p) {
                FinchMDResult *x = [self test:p];
                [self handOver:x ?: p];
                return !stopped;
            });
            if (walked.count > before && !stopped)
                [self watchAgain];
        }
        return;
    }
    [self handOver:path];
    if (deep)
        [self handOver:[path stringByAppendingString:@"/"]];
}

/* Something changed in a folder, which is all that's known: what is new or newer there. (On the gathering queue.) */
- (void)rescan:(NSString *)folder since:(time_t)since
{
    [self handOver:@[ [folder isEqualToString:@"/"] ? folder : [folder stringByAppendingString:@"/"] ]];
    for (NSString *name in [NSFileManager.defaultManager contentsOfDirectoryAtPath:folder error:NULL]) {
        struct stat st;
        NSString *path = [folder stringByAppendingPathComponent:name];
        /* (a file's change time is also that of its coming here) */
        if (!lstat(path.fileSystemRepresentation, &st) && st.st_ctimespec.tv_sec >= since - 1)
            [self look:path deep:YES];
    }
}

static void
changed(ConstFSEventStreamRef stream, void *context, size_t n, void *paths, const FSEventStreamEventFlags fl[], const FSEventStreamEventId ids[])
{
    FinchMDQuery *q = context;
    if (q->stopped)
        return;
    @autoreleasepool {
        for (size_t i = 0; i < n; i++) {
            NSString *p = [(NSArray *)paths objectAtIndex:i];
            if ([p hasSuffix:@"/"] && p.length > 1)
                p = [p substringToIndex:p.length - 1];
            if (!(fl[i] & (kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagItemIsFile | kFSEventStreamEventFlagItemIsSymlink | kFSEventStreamEventFlagMustScanSubDirs))) {
                time_t since = q->looked;
                q->looked = time(NULL);
                [q rescan:p since:since];
                continue;
            }
            BOOL deep = (fl[i] & (kFSEventStreamEventFlagItemIsDir | kFSEventStreamEventFlagMustScanSubDirs)) != 0;
            [q look:p deep:deep];
        }
    }
    [q schedule];
}

- (void)endStream
{
    if (stream) {
        FSEventStreamStop(stream);
        FSEventStreamInvalidate(stream);
        FSEventStreamRelease(stream);
        stream = NULL;
    }
}

/* With folders that weren't there before. (The stream that told of them is still calling, so not at once.) */
- (void)watchAgain
{
    [self retain];
    dispatch_async(work, ^{
        if (!stopped) {
            [self endStream];
            [self watch];
        }
        [self release];
    });
}

- (void)watch
{
    NSMutableOrderedSet *all = [NSMutableOrderedSet orderedSetWithArray:self.places];
    [all addObjectsFromArray:walked];
    NSArray *places = all.array;
    looked = time(NULL);
    if (!places.count || items)
        return;
    FSEventStreamContext c = {0, self, NULL, NULL, NULL};
    stream = FSEventStreamCreate(NULL, changed, &c, (CFArrayRef)places, kFSEventStreamEventIdSinceNow, MAX(0.05, MIN(batch.update_max_ms / 1000.0, 5)),
                                 kFSEventStreamCreateFlagUseCFTypes | kFSEventStreamCreateFlagFileEvents | kFSEventStreamCreateFlagWatchRoot);
    if (stream) {
        FSEventStreamSetDispatchQueue(stream, work);
        FSEventStreamStart(stream);
    }
}

- (void)unwatch
{
    stopped = YES;
    if (!work)
        return;
    /* (the stream's callback has the query without a retain: it ends on the queue it runs on) */
    dispatch_async(work, ^{
        [self endStream];
    });
}

@end

#pragma mark - The type

static void
query_finalize(CFTypeRef cf)
{
    FinchMDQuery *q = ((struct __MDQuery *)cf)->q;
    q->ref = NULL;
    [q unwatch];
    [q release];
}

static CFStringRef
query_description(CFTypeRef cf)
{
    return CFStringCreateWithFormat(NULL, NULL, CFSTR("<MDQuery: %p %@>"), cf, of((MDQueryRef)cf)->string);
}

static const FinchCFRuntimeClass query_class = {0, "MDQuery", NULL, NULL, query_finalize, NULL, NULL, NULL, query_description, NULL, NULL, 0};

CFTypeID
MDQueryGetTypeID(void)
{
    static CFTypeID t;
    static dispatch_once_t once;
    dispatch_once(&once, ^{ t = _CFRuntimeRegisterClass(&query_class); });
    return t;
}

MDQueryRef
MDQueryCreate(CFAllocatorRef allocator, CFStringRef queryString, CFArrayRef valueListAttrs, CFArrayRef sortingAttrs)
{
    if (!queryString)
        return NULL;
    @autoreleasepool {
        Input in = {(NSString *)queryString, 0};
        FinchMDTerm *t = either(&in);
        if (!t)
            return NULL;
        struct __MDQuery *r = (struct __MDQuery *)_CFRuntimeCreateInstance(allocator, MDQueryGetTypeID(), sizeof(struct __MDQuery) - 16, NULL);
        if (!r)
            return NULL;
        FinchMDQuery *q = r->q = [FinchMDQuery new];
        q->ref = (MDQueryRef)r;
        q->string = [(NSString *)queryString copy];
        q->term = [t retain];
        q->lists = [(NSArray *)valueListAttrs copy] ?: [@[] retain];
        q->sorting = [(NSArray *)sortingAttrs copy] ?: [@[] retain];
        q->order = [q->sorting retain];
        q->flags = [NSMutableDictionary new];
        q->made = [NSMutableDictionary new];
        q->found = [NSMutableArray new];
        q->byPath = [NSMutableDictionary new];
        q->walked = [NSMutableArray new];
        q->incoming = [NSMutableArray new];
        q->batch = (MDQueryBatchingParams){5000, 200, 50000, 1000, 5000, 1000}; /* as macOS's */
        return (MDQueryRef)r;
    }
}

MDQueryRef
MDQueryCreateSubset(CFAllocatorRef allocator, MDQueryRef query, CFStringRef queryString, CFArrayRef valueListAttrs, CFArrayRef sortingAttrs)
{
    FinchMDQuery *q = of(query);
    if (!q || !queryString)
        return NULL;
    @autoreleasepool {
        MDQueryRef r = MDQueryCreate(allocator, (CFStringRef)[NSString stringWithFormat:@"(%@) && (%@)", q->string, (NSString *)queryString], valueListAttrs, sortingAttrs);
        if (r) {
            of(r)->scopes = [q->scopes copy];
            of(r)->items = [q->items copy];
        }
        return r;
    }
}

MDQueryRef
MDQueryCreateForItems(CFAllocatorRef allocator, CFStringRef queryString, CFArrayRef valueListAttrs, CFArrayRef sortingAttrs, CFArrayRef items)
{
    MDQueryRef r = MDQueryCreate(allocator, queryString, valueListAttrs, sortingAttrs);
    if (r)
        @autoreleasepool {
            NSMutableArray *paths = [NSMutableArray array];
            for (id item in (NSArray *)items) {
                NSString *p = CFGetTypeID(item) == MDItemGetTypeID() ? [(id)MDItemCopyAttribute((MDItemRef)item, CFSTR("kMDItemPath")) autorelease] : nil;
                if (p)
                    [paths addObject:p];
            }
            of(r)->items = [paths copy];
        }
    return r;
}

CFStringRef MDQueryCopyQueryString(MDQueryRef r) { return r ? (CFStringRef)[of(r)->string copy] : NULL; }
CFArrayRef MDQueryCopyValueListAttributes(MDQueryRef r) { return r ? (CFArrayRef)[of(r)->lists copy] : NULL; }
CFArrayRef MDQueryCopySortingAttributes(MDQueryRef r) { return r ? (CFArrayRef)[of(r)->sorting copy] : NULL; }
MDQueryBatchingParams MDQueryGetBatchingParameters(MDQueryRef r) { return of(r)->batch; }
void MDQuerySetBatchingParameters(MDQueryRef r, MDQueryBatchingParams params) { of(r)->batch = params; }

static Maker
maker(void *function, void *context, const CFArrayCallBacks *cb)
{
    Maker m = {function, context, {0}};
    if (cb)
        m.callbacks = *cb;
    return m;
}

void
MDQuerySetCreateResultFunction(MDQueryRef r, MDQueryCreateResultFunction func, void *context, const CFArrayCallBacks *cb)
{
    if (r && !of(r)->ran)
        of(r)->results = maker((void *)func, context, cb);
}

void
MDQuerySetCreateValueFunction(MDQueryRef r, MDQueryCreateValueFunction func, void *context, const CFArrayCallBacks *cb)
{
    if (r && !of(r)->ran)
        of(r)->values = maker((void *)func, context, cb);
}

void
MDQuerySetDispatchQueue(MDQueryRef r, dispatch_queue_t queue)
{
    FinchMDQuery *q = of(r);
    if (!q || q->ran)
        return;
    if (queue)
        dispatch_retain(queue);
    if (q->queue)
        dispatch_release(q->queue);
    q->queue = queue;
}

void
MDQuerySetSearchScope(MDQueryRef r, CFArrayRef scopeDirectories, OptionBits scopeOptions)
{
    if (!r || of(r)->ran)
        return;
    [of(r)->scopes release];
    of(r)->scopes = [(NSArray *)scopeDirectories copy];
}

void
MDQuerySetMaxCount(MDQueryRef r, CFIndex size)
{
    if (r && !of(r)->ran)
        of(r)->most = size;
}

#pragma mark - Running

Boolean
MDQueryExecute(MDQueryRef r, CFOptionFlags options)
{
    FinchMDQuery *q = of(r);
    if (!q || q->ran || q->term->kind == NEVER)
        return false;
    @autoreleasepool {
        if (!q->items && !q.places.count)
            return false;
        q->ran = YES;
        q->ordered = q->order.count || q->compare || q->compareBlock;
        if (options & kMDQuerySynchronous) {
            [q gather:YES];
            [q takeIn];
            return true;
        }
        q->loop = (CFRunLoopRef)CFRetain(CFRunLoopGetCurrent());
        q->live = (options & kMDQueryWantsUpdates) != 0;
        q->work = dispatch_queue_create_with_target("org.finch.metadata.query", NULL, dispatch_get_global_queue(QOS_CLASS_UTILITY, 0));
        dispatch_async(q->work, ^{
            if (q->live)
                [q watch]; /* (first, so that nothing that changes meanwhile is missed) */
            [q gather:NO];
            if (q->live && q->walked.count)
                [q watchAgain];
            [q schedule];
        });
        return true;
    }
}

void
MDQueryStop(MDQueryRef r)
{
    FinchMDQuery *q = of(r);
    if (!q || q->stopped)
        return;
    [q unwatch];
    if (q->ran)
        @autoreleasepool {
            [q takeIn];
        }
}

void
MDQueryDisableUpdates(MDQueryRef r)
{
    if (r)
        of(r)->disabled++;
}

void
MDQueryEnableUpdates(MDQueryRef r)
{
    FinchMDQuery *q = of(r);
    if (!q || q->disabled <= 0 || --q->disabled > 0 || !q->ran || !q->loop)
        return;
    BOOL waiting;
    @synchronized(q) {
        waiting = q->incoming.count || (q->gathered && !q->complete);
    }
    if (waiting)
        [q schedule];
}

Boolean MDQueryIsGatheringComplete(MDQueryRef r) { return r && of(r)->complete; }

#pragma mark - Results

CFIndex MDQueryGetResultCount(MDQueryRef r) { return r ? (CFIndex)of(r)->found.count : 0; }

const void *
MDQueryGetResultAtIndex(MDQueryRef r, CFIndex idx)
{
    FinchMDQuery *q = of(r);
    return q && idx >= 0 && idx < (CFIndex)q->found.count ? [q objectOf:q->found[idx]] : NULL;
}

CFIndex
MDQueryGetIndexOfResult(MDQueryRef r, const void *result)
{
    FinchMDQuery *q = of(r);
    if (!q || !result)
        return kCFNotFound;
    if (!q->results.function) {
        NSString *path = [(id)MDItemCopyAttribute((MDItemRef)result, CFSTR("kMDItemPath")) autorelease];
        id x = path ? q->byPath[path] : nil;
        return x ? (CFIndex)[q->found indexOfObjectIdenticalTo:x] : kCFNotFound;
    }
    CFArrayEqualCallBack equal = q->results.callbacks.equal;
    for (CFIndex i = 0; i < (CFIndex)q->found.count; i++) {
        const void *o = [q objectOf:q->found[i]];
        if (o == result || (equal && o && equal(o, result)))
            return i;
    }
    return kCFNotFound;
}

/* A value as the caller has it: its own object for each, if it makes them. */
static const void *
value_for(FinchMDQuery *q, NSString *name, id value)
{
    if (!value || !q->values.function)
        return value;
    NSArray *key = @[ name, value ];
    NSValue *v = q->made[key];
    if (!v) {
        v = [NSValue valueWithPointer:((MDQueryCreateValueFunction)q->values.function)(q->ref, (CFStringRef)name, (CFTypeRef)value, q->values.context)];
        q->made[key] = v;
    }
    return v.pointerValue;
}

void *
MDQueryGetAttributeValueOfResultAtIndex(MDQueryRef r, CFStringRef name, CFIndex idx)
{
    FinchMDQuery *q = of(r);
    if (!q || !name || idx < 0 || idx >= (CFIndex)q->found.count)
        return NULL;
    return (void *)value_for(q, (NSString *)name, ((FinchMDResult *)q->found[idx])->values[(NSString *)name]);
}

CFArrayRef
MDQueryCopyValuesOfAttribute(MDQueryRef r, CFStringRef name)
{
    FinchMDQuery *q = of(r);
    if (!q || !name)
        return NULL;
    @autoreleasepool {
        NSMutableOrderedSet *all = [NSMutableOrderedSet orderedSet];
        for (FinchMDResult *x in q->found) {
            id v = x->values[(NSString *)name];
            if ([v isKindOfClass:[NSArray class]])
                [all addObjectsFromArray:v];
            else if (v)
                [all addObject:v];
        }
        CFMutableArrayRef a = CFArrayCreateMutable(NULL, 0, q->values.function ? &q->values.callbacks : &kCFTypeArrayCallBacks);
        for (id v in all)
            CFArrayAppendValue(a, value_for(q, (NSString *)name, v));
        return a;
    }
}

CFIndex
MDQueryGetCountOfResultsWithAttributeValue(MDQueryRef r, CFStringRef name, CFTypeRef value)
{
    FinchMDQuery *q = of(r);
    CFIndex n = 0;
    if (q && name)
        for (FinchMDResult *x in q->found) {
            id v = x->values[(NSString *)name];
            n += value ? [v isEqual:(id)value] || ([v isKindOfClass:[NSArray class]] && [v containsObject:(id)value]) : v == nil;
        }
    return n;
}

#pragma mark - Sorting

Boolean
MDQuerySetSortOrder(MDQueryRef r, CFArrayRef sortingAttrs)
{
    FinchMDQuery *q = of(r);
    if (!q || !sortingAttrs)
        return false;
    [q->order release];
    q->order = [(NSArray *)sortingAttrs copy];
    [q sort];
    return true;
}

Boolean
MDQuerySetSortOptionFlagsForAttribute(MDQueryRef r, CFStringRef name, uint32_t flags)
{
    FinchMDQuery *q = of(r);
    if (!q || !name || ![q->sorting containsObject:(NSString *)name])
        return false;
    q->flags[(NSString *)name] = @(flags);
    [q sort];
    return true;
}

void
MDQuerySetSortComparator(MDQueryRef r, MDQuerySortComparatorFunction comparator, void *context)
{
    FinchMDQuery *q = of(r);
    if (!q)
        return;
    [q->compareBlock release];
    q->compareBlock = nil;
    q->compare = comparator;
    q->compareContext = context;
    [q sort];
}

void
MDQuerySetSortComparatorBlock(MDQueryRef r, CFComparisonResult (^comparator)(const CFTypeRef[], const CFTypeRef[]))
{
    FinchMDQuery *q = of(r);
    if (!q)
        return;
    q->compare = NULL;
    [q->compareBlock release];
    q->compareBlock = [comparator copy];
    [q sort];
}
