/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-coreservices-query-test: MDQuery (Metadata) over the system's own apps, which Spotlight has in its index and
 * Finch looks through: what a query string may say, what it finds, sorting, value lists, objects of the caller's
 * own, and when notifications come. Compare Apple's output with Finch's.
 *
 * With --files (Finch only: Spotlight doesn't index temporary folders): the text in files of each kind, relevance,
 * what is never found, and a live query while files come, change and go.
 */
#include "fsevents-host.h"
#import <CoreServices/CoreServices.h>
#import <CoreText/CoreText.h>
#import <Foundation/Foundation.h>

static NSArray *scope;

static NSArray *
found(MDQueryRef q)
{
    NSMutableArray *a = [NSMutableArray array];
    for (CFIndex i = 0; i < MDQueryGetResultCount(q); i++) {
        NSString *path = CFBridgingRelease(MDItemCopyAttribute((MDItemRef)MDQueryGetResultAtIndex(q, i), kMDItemPath));
        [a addObject:path.lastPathComponent ?: @"?"];
    }
    return a;
}

static MDQueryRef
query(NSString *s, NSArray *lists, NSArray *sort)
{
    MDQueryRef q = MDQueryCreate(NULL, (__bridge CFStringRef)s, (__bridge CFArrayRef)lists, (__bridge CFArrayRef)sort);
    if (q)
        MDQuerySetSearchScope(q, (__bridge CFArrayRef)scope, 0);
    return q;
}

static void
finds(NSString *s)
{
    MDQueryRef q = query(s, nil, nil);
    if (!q) {
        printf("%s: not a query\n", s.UTF8String);
        return;
    }
    Boolean ok = MDQueryExecute(q, kMDQuerySynchronous);
    NSArray *a = [found(q) sortedArrayUsingSelector:@selector(compare:)];
    NSString *all = [a componentsJoinedByString:@", "];
    printf("%s: %d, %lu%s%s\n", s.UTF8String, ok, a.count, a.count && a.count < 12 ? ": " : "", a.count < 12 ? all.UTF8String : "");
    CFRelease(q);
}

static void
says(NSString *s)
{
    MDQueryRef q = MDQueryCreate(NULL, (__bridge CFStringRef)s, NULL, NULL);
    printf("%s  %s\n", q ? "yes" : "no ", s.UTF8String);
    if (q)
        CFRelease(q);
}

static CFComparisonResult
by_length(const CFTypeRef a[], const CFTypeRef b[], void *context)
{
    CFIndex x = CFStringGetLength(a[0]), y = CFStringGetLength(b[0]);
    return x < y ? kCFCompareLessThan : x > y ? kCFCompareGreaterThan : CFStringCompare(a[0], b[0], 0);
}

static const void *
own(MDQueryRef q, MDItemRef item, void *context)
{
    ++*(int *)context;
    CFStringRef name = MDItemCopyAttribute(item, kMDItemFSName);
    CFStringRef s = CFStringCreateWithFormat(NULL, NULL, CFSTR("<%@>"), name);
    CFRelease(name);
    return s;
}

static NSString *folder;

static void
put(NSString *name, NSString *text)
{
    NSString *path = [folder stringByAppendingPathComponent:name];
    [NSFileManager.defaultManager createDirectoryAtPath:path.stringByDeletingLastPathComponent withIntermediateDirectories:YES attributes:nil error:NULL];
    [text writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL];
}

/* As apps save: a new file in place of the old. */
static void
save(NSString *name, NSString *text)
{
    [text writeToFile:[folder stringByAppendingPathComponent:name] atomically:YES encoding:NSUTF8StringEncoding error:NULL];
}

static void
put_pdf(NSString *name, NSString *text)
{
    CGRect page = CGRectMake(0, 0, 400, 200);
    CGContextRef c = CGPDFContextCreateWithURL((__bridge CFURLRef)[NSURL fileURLWithPath:[folder stringByAppendingPathComponent:name]], &page, NULL);
    CGPDFContextBeginPage(c, NULL);
    CTFontRef font = CTFontCreateWithName(CFSTR("Helvetica"), 14, NULL);
    CTLineRef line = CTLineCreateWithAttributedString((__bridge CFAttributedStringRef)[[NSAttributedString alloc] initWithString:text attributes:@{(__bridge id)kCTFontAttributeName : (__bridge id)font}]);
    CGContextSetTextPosition(c, 20, 100);
    CTLineDraw(line, c);
    CGPDFContextEndPage(c);
    CGPDFContextClose(c);
    CFRelease(line);
    CFRelease(font);
    CGContextRelease(c);
}

static NSArray *
sorted(NSArray *a)
{
    return [a sortedArrayUsingSelector:@selector(compare:)];
}

static BOOL
wait_for(BOOL (^done)(void))
{
    for (NSDate *end = [NSDate dateWithTimeIntervalSinceNow:30]; !done() && end.timeIntervalSinceNow > 0;)
        [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.05]];
    return done();
}

static const void *
shout(MDQueryRef q, CFStringRef name, CFTypeRef value, void *context)
{
    return CFBridgingRetain([(__bridge NSString *)value uppercaseString]);
}

static void
files(void)
{
    folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-query-%d", getpid()]];
    scope = @[ folder ];
    NSFileManager *fm = NSFileManager.defaultManager;
    put(@"plain.txt", @"The heron stands in the shallows.\nIt waits for a\n   fish, and waits.");
    put(@"twice.txt", @"Heron, heron!");
    put(@"code.c", @"int heronCount = 1; /* na\u00efve */");
    put(@"page.html", @"<html><head><style>.kingfisher{}</style><title>Birds</title></head><body>A <b>king</b>fisher &amp; a heron<script>var wagtail;</script></body></html>");
    put(@"letter.rtf", @"{\\rtf1\\ansi{\\fonttbl\\f0 Helvetica;}\\f0 Dear {\\b Curlew}, yours}");
    put(@"notes/deep/other.md", @"# A bittern booms");
    put(@"notes/.hidden.txt", @"heron");
    put(@"Thing.app/Contents/heron.txt", @"heron");
    put(@"left/alone/heron.txt", @"heron");
    put(@"left/.metadata_never_index", @"");
    put(@"picture.png", @"heron, but not a picture");
    [@"A wide avocet" writeToFile:[folder stringByAppendingPathComponent:@"wide.txt"] atomically:NO encoding:NSUTF16StringEncoding error:NULL];
    put_pdf(@"paper.pdf", @"The dunlin is a small wader");

    printf("-- text in files\n");
    for (NSString *s in @[ @"\"heron\"", @"\"heron\"c", @"\"hero\"c", @"\"hero*\"c", @"\"*eron\"c", @"\"waits for a fish\"", @"\"kingfisher\"", @"\"king\"", @"\"fisher & a\"", @"\"wagtail\"", @"\"b\"",
                           @"\"curlew\"c", @"\"ansi\"", @"\"bittern\"", @"\"naive\"", @"\"naive\"d", @"\"avocet\"", @"\"dunlin\"", @"\"nowhere\"" ])
        finds([@"kMDItemTextContent == " stringByAppendingString:s]);
    finds(@"kMDItemTextContent == \"heron\"c && kMDItemFSName == \"*.txt\"");
    finds(@"kMDItemTextContent == \"dunlin\" || kMDItemFSName == \"twice*\"");
    finds(@"kMDItemTextContent != \"heron\"c && kMDItemContentTypeTree == \"public.text\"");
    finds(@"kMDItemFSName == \"*heron*\"");
    finds(@"kMDItemFSName == \"*.txt\" && kMDItemFSSize < 20");
    finds(@"InRange(kMDItemFSContentChangeDate, $time.now(-600), $time.now(60)) && kMDItemFSName == \"t*\"");
    finds(@"kMDItemFSContentChangeDate < $time.today(-1)");
    CFStringRef text = CFSTR("kMDItemTextContent");
    MDItemRef item = MDItemCreate(NULL, (__bridge CFStringRef)[folder stringByAppendingPathComponent:@"plain.txt"]);
    printf("an item doesn't give its text: %d\n", MDItemCopyAttribute(item, text) == NULL);

    MDQueryRef q = query(@"kMDItemTextContent == \"heron*\"c", @[ @"kMDItemFSName" ], @[ (__bridge id)kMDQueryResultContentRelevance ]);
    MDQuerySetSortOptionFlagsForAttribute(q, kMDQueryResultContentRelevance, kMDQueryReverseSortOrderFlag);
    CFArrayCallBacks cb = kCFTypeArrayCallBacks;
    MDQuerySetCreateValueFunction(q, shout, NULL, &cb);
    MDQueryExecute(q, kMDQuerySynchronous);
    printf("the most relevant: %s; as own value: %s\n", [found(q).firstObject UTF8String], [(__bridge id)MDQueryGetAttributeValueOfResultAtIndex(q, kMDItemFSName, 0) UTF8String]);
    CFRelease(q);

    printf("-- as files change\n");
    if (!fsevents_host_beside(folder.fileSystemRepresentation))
        printf("no fseventsd\n");
    NSString *away = [folder stringByAppendingString:@"-away"];
    [fm createDirectoryAtPath:[away stringByAppendingPathComponent:@"deep"] withIntermediateDirectories:YES attributes:nil error:NULL];
    for (NSString *n in @[ @"two.txt", @"deep/three.txt" ])
        [@"plover" writeToFile:[away stringByAppendingPathComponent:n] atomically:NO encoding:NSUTF8StringEncoding error:NULL];
    q = query(@"kMDItemTextContent == \"plover\"", nil, @[ @"kMDItemFSName" ]);
    MDQueryBatchingParams b = {1, 50, 1, 50, 1, 50};
    MDQuerySetBatchingParameters(q, b);
    __block BOOL finished = NO;
    __block NSMutableArray *added = [NSMutableArray array], *changed = [NSMutableArray array], *removed = [NSMutableArray array];
    NSNotificationCenter *nc = NSNotificationCenter.defaultCenter;
    [nc addObserverForName:(__bridge id)kMDQueryDidFinishNotification object:(__bridge id)q queue:nil usingBlock:^(NSNotification *n) { finished = YES; }];
    [nc addObserverForName:(__bridge id)kMDQueryDidUpdateNotification object:(__bridge id)q queue:nil usingBlock:^(NSNotification *n) {
        NSString *(^name)(id) = ^(id x) { return [CFBridgingRelease(MDItemCopyAttribute((__bridge MDItemRef)x, kMDItemPath)) lastPathComponent]; };
        for (id x in n.userInfo[(__bridge id)kMDQueryUpdateAddedItems])
            [added addObject:name(x)];
        for (id x in n.userInfo[(__bridge id)kMDQueryUpdateChangedItems])
            [changed addObject:name(x)];
        for (id x in n.userInfo[(__bridge id)kMDQueryUpdateRemovedItems])
            [removed addObject:name(x)];
    }];
    MDQueryExecute(q, kMDQueryWantsUpdates);
    printf("finished %d, %ld\n", wait_for(^{ return finished; }), MDQueryGetResultCount(q));
    [NSThread sleepForTimeInterval:0.5];
    save(@"one.txt", @"a plover");
    printf("one comes: %d", wait_for(^BOOL { return MDQueryGetResultCount(q) == 1; }));
    printf(", told %s\n", [added componentsJoinedByString:@","].UTF8String);
    NSString *(^at)(NSString *) = ^(NSString *n) { return [folder stringByAppendingPathComponent:n]; };
    [fm moveItemAtPath:away toPath:at(@"flock") error:NULL];
    printf("a folder with two: %d", wait_for(^BOOL { return MDQueryGetResultCount(q) == 3; }));
    printf(", in order %s\n", [found(q) componentsJoinedByString:@","].UTF8String);
    save(@"one.txt", @"a plover, still");
    printf("one changes: %d\n", wait_for(^BOOL { return [changed containsObject:@"one.txt"]; }));
    save(@"one.txt", @"a gull");
    printf("it no longer answers: %d", wait_for(^BOOL { return MDQueryGetResultCount(q) == 2; }));
    printf(", told %s\n", [removed componentsJoinedByString:@","].UTF8String);
    [fm moveItemAtPath:at(@"flock") toPath:at(@"moved") error:NULL];
    printf("the folder is renamed: %d\n", wait_for(^BOOL {
        NSMutableArray *a = [NSMutableArray array];
        for (CFIndex i = 0; i < MDQueryGetResultCount(q); i++)
            [a addObject:[CFBridgingRelease(MDItemCopyAttribute((MDItemRef)MDQueryGetResultAtIndex(q, i), kMDItemPath)) stringByDeletingLastPathComponent].lastPathComponent];
        return [sorted(a) isEqual:@[ @"deep", @"moved" ]];
    }));
    put(@"moved/deep/four.txt", @"plover");
    printf("one comes further down: %d", wait_for(^BOOL { return MDQueryGetResultCount(q) == 3; }));
    save(@"moved/deep/four.txt", @"a duck");
    printf(", and goes: %d\n", wait_for(^BOOL { return MDQueryGetResultCount(q) == 2; }));
    put(@"moved/.hidden/five.txt", @"plover");
    put(@"moved/Thing.app/Contents/six.txt", @"plover");
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    printf("but none that is hidden or inside a package: %ld\n", MDQueryGetResultCount(q));
    MDQueryDisableUpdates(q);
    [fm removeItemAtPath:at(@"moved") error:NULL];
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1.5]];
    printf("updates held: %ld", MDQueryGetResultCount(q));
    MDQueryEnableUpdates(q);
    printf(", let go: %d\n", wait_for(^BOOL { return MDQueryGetResultCount(q) == 0; }));
    MDQueryStop(q);
    put(@"late.txt", @"plover");
    [NSRunLoop.currentRunLoop runUntilDate:[NSDate dateWithTimeIntervalSinceNow:1]];
    printf("stopped: %ld\n", MDQueryGetResultCount(q));
    CFRelease(q);

    q = query(@"kMDItemTextContent == \"plover\"", nil, nil);
    MDQuerySetDispatchQueue(q, dispatch_queue_create("own", NULL));
    __block BOOL elsewhere = NO, done = NO;
    [nc addObserverForName:(__bridge id)kMDQueryDidFinishNotification object:(__bridge id)q queue:nil usingBlock:^(NSNotification *n) {
        elsewhere = !NSThread.isMainThread;
        done = YES;
    }];
    MDQueryExecute(q, 0);
    printf("on a queue: %d, off the main thread %d, %ld\n", wait_for(^{ return done; }), elsewhere, MDQueryGetResultCount(q));
    CFRelease(q);
    scope = @[ [folder stringByAppendingPathComponent:@"nowhere"] ];
    finds(@"true");
    [fm removeItemAtPath:folder error:NULL];
}

int
main(int argc, char **argv)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        if (argc > 1 && !strcmp(argv[1], "--files")) {
            files();
            return 0;
        }
        scope = @[ @"/System/Applications" ];
        printf("-- what is a query\n");
        for (NSString *s in @[
                 @"kMDItemFSName == \"a\"", @"kMDItemFSName = 'a'", @"kMDItemFSName == a", @"kMDItemFSName == \"a*\"cdw", @"kMDItemFSName != \"a\"wc",
                 @"kMDItemFSSize > 10", @"kMDItemFSSize >= 1.5e3 && kMDItemFSSize < 99", @"kMDItemFSSize <> 10", @"kMDItemFSSize == -1",
                 @"(kMDItemFSName == \"a\")", @"((kMDItemFSName == \"a\") || (kMDItemFSName == \"b\"))", @"!(kMDItemFSName == \"a\")", @"! kMDItemFSName == \"a\"",
                 @"kMDItemFSName == \"a\" && kMDItemFSName == \"b\" || kMDItemFSName == \"c\"", @"InRange(kMDItemFSSize, 1, 100)",
                 @"InRange(kMDItemFSContentChangeDate, $time.now(-60), $time.now)", @"kMDItemFSContentChangeDate > $time.today", @"kMDItemFSContentChangeDate > $time.today(-1)",
                 @"kMDItemFSContentChangeDate > $time.iso(2026-01-01T00:00:00Z)", @"kMDItemFSContentChangeDate > $time.yesterday", @"kMDItemFSContentChangeDate > $time.this_week(-1)",
                 @"kMDItemFSContentChangeDate > $time.this_month", @"kMDItemFSContentChangeDate > $time.this_year", @"kMDItemFSContentChangeDate > $time.nonsense",
                 @"* == \"a\"", @"kMDItemFSName == *", @"* == *", @"true", @"false", @"", @" ", @"kMDItemFSName", @"kMDItemFSName ==", @"== \"a\"", @"kMDItemFSName == \"a",
                 @"(kMDItemFSName == \"a\"", @"kMDItemFSName == \"a\")", @"kMDItemFSName == \"a\" &&", @"kMDItemFSName == \"a\" and kMDItemFSName == \"b\"",
                 @"kMDItemFSName == \"a\\\"b\"", @"some_name_of_ones_own == \"a\"", @"kMDItemFSName LIKE \"a\"", @"hello", @"kMDItemFSName == \"a\"x", @"kMDItemFSName==\"a\"&&kMDItemFSSize>1",
                 @"kMDItemTextContent == \"word\"cd", @"kMDItemFSName == \"a\" & kMDItemFSSize > 1", @"kMDItemFSName == \"a\" kMDItemFSSize > 1", @"kMDItemFSInvisible == true",
             ])
            says(s);

        printf("-- what it finds\n");
        for (NSString *s in @[
                 @"kMDItemFSName == \"Calculator.app\"", @"kMDItemFSName == \"calculator.app\"", @"kMDItemFSName == \"calculator.app\"c", @"kMDItemFSName == \"Cal*\"", @"kMDItemFSName == \"*cal*\"c",
                 @"kMDItemFSName == \"*t*r.app\"", @"kMDItemFSName == \"editor\"w", @"kMDItemFSName == \"text\"cw", @"kMDItemFSName == \"font\"cdw", @"kMDItemFSName == \"Edit\"w", 
                 @"kMDItemContentType == \"com.apple.application-bundle\" && kMDItemFSName == \"T*\"", @"kMDItemContentTypeTree == \"com.apple.package\" && kMDItemFSName == \"D*\"",
                 @"kMDItemContentTypeTree == \"public.plain-text\"", @"kMDItemContentTypeTree != \"com.apple.package\"", @"kMDItemFSName == \"T*\" && kMDItemFSName != \"*Edit*\"",
                 @"kMDItemFSName == \"Chess.app\" || kMDItemFSName == \"Clock.app\"", @"!(kMDItemFSName == \"*e*\"c)", @"kMDItemCFBundleIdentifier == \"com.apple.TextEdit\"", @"kMDItemCFBundleIdentifier == \"com.apple.textedit\"c",
                 @"kMDItemFSName == \"C*\" && kMDItemFSName == \"*k.app\" || kMDItemFSName == \"Chess.app\"", @"kMDItemFSContentChangeDate > $time.now", 
                   @"kMDItemFSOwnerUserID > 0", 
                 @"kMDItemAuthors == \"*\"",
             ])
            finds(s);

        printf("-- order, and lists of values\n");
        NSString *apps = @"kMDItemContentType == \"com.apple.application-bundle\" && kMDItemFSName == \"C*\"";
        MDQueryRef q = query(apps, @[ @"kMDItemContentType", @"kMDItemFSOwnerUserID" ], @[ @"kMDItemFSName" ]);
        printf("type %d, string the same %d\n", CFGetTypeID(q) == MDQueryGetTypeID(), [apps isEqual:CFBridgingRelease(MDQueryCopyQueryString(q))]);
        printf("lists %s, sorting %s\n", [(NSArray *)CFBridgingRelease(MDQueryCopyValueListAttributes(q)) componentsJoinedByString:@","].UTF8String,
               [(NSArray *)CFBridgingRelease(MDQueryCopySortingAttributes(q)) componentsJoinedByString:@","].UTF8String);
        printf("before: %ld results, complete %d\n", MDQueryGetResultCount(q), MDQueryIsGatheringComplete(q));
        printf("runs %d, again %d\n", MDQueryExecute(q, kMDQuerySynchronous), MDQueryExecute(q, kMDQuerySynchronous));
        printf("complete %d: %s\n", MDQueryIsGatheringComplete(q), [found(q) componentsJoinedByString:@", "].UTF8String);
        CFTypeRef v = MDQueryGetAttributeValueOfResultAtIndex(q, kMDItemFSName, 0), t = MDQueryGetAttributeValueOfResultAtIndex(q, kMDItemContentType, 0);
        printf("values of the first: %s, %s, one not asked for %p\n", [(__bridge id)v description].UTF8String, [(__bridge id)t description].UTF8String, MDQueryGetAttributeValueOfResultAtIndex(q, kMDItemPath, 0));
        printf("types: %s\n", [(NSArray *)CFBridgingRelease(MDQueryCopyValuesOfAttribute(q, kMDItemContentType)) componentsJoinedByString:@", "].UTF8String);
        printf("with that type all: %d, without: %ld\n", MDQueryGetCountOfResultsWithAttributeValue(q, kMDItemContentType, CFSTR("com.apple.application-bundle")) == MDQueryGetResultCount(q),
               MDQueryGetCountOfResultsWithAttributeValue(q, kMDItemContentType, NULL));
        const void *last = MDQueryGetResultAtIndex(q, MDQueryGetResultCount(q) - 1);
        printf("the last is where it is: %d, the same object: %d\n", MDQueryGetIndexOfResult(q, last) == MDQueryGetResultCount(q) - 1, last == MDQueryGetResultAtIndex(q, MDQueryGetResultCount(q) - 1));
        MDItemRef other = MDItemCreate(NULL, CFSTR("/System/Applications/TextEdit.app"));
        printf("one that isn't among them: %ld\n", MDQueryGetIndexOfResult(q, other));
        printf("flags set %d, for another %d\n", MDQuerySetSortOptionFlagsForAttribute(q, kMDItemFSName, kMDQueryReverseSortOrderFlag),
               MDQuerySetSortOptionFlagsForAttribute(q, kMDItemPath, 1));
        printf("the other way: %s\n", [found(q) componentsJoinedByString:@", "].UTF8String);
        MDQuerySetSortOptionFlagsForAttribute(q, kMDItemFSName, 0);
        MDQuerySetSortComparator(q, by_length, NULL);
        printf("by length: %s\n", [found(q) componentsJoinedByString:@", "].UTF8String);
        MDQuerySetSortComparator(q, NULL, NULL);
        printf("order by one that wasn't named: %d\n", MDQuerySetSortOrder(q, (__bridge CFArrayRef) @[ @"kMDItemPath" ]));
        CFRelease(q);

        q = query(apps, nil, @[ @"kMDItemFSName" ]);
        int made = 0;
        MDQuerySetCreateResultFunction(q, own, &made, &kCFTypeArrayCallBacks);
        MDQueryExecute(q, kMDQuerySynchronous);
        printf("own objects: %s, made %d", [(__bridge id)MDQueryGetResultAtIndex(q, 0) description].UTF8String, made > 0);
        printf(", index %ld\n", MDQueryGetIndexOfResult(q, CFSTR("<Chess.app>")));
        CFRelease(q);
        q = query(apps, nil, @[ @"kMDItemFSName" ]);
        MDQuerySetMaxCount(q, 2);
        MDQueryExecute(q, kMDQuerySynchronous);
        printf("no more than two: %ld\n", MDQueryGetResultCount(q));
        CFRelease(q);

        printf("-- with the run loop\n");
        q = query(apps, nil, nil);
        NSMutableArray *heard = [NSMutableArray array];
        for (NSString *n in @[ (__bridge id)kMDQueryProgressNotification, (__bridge id)kMDQueryDidFinishNotification, (__bridge id)kMDQueryDidUpdateNotification ])
            [NSNotificationCenter.defaultCenter addObserverForName:n object:(__bridge id)q queue:nil usingBlock:^(NSNotification *x) {
                if (![heard.lastObject isEqual:x.name])
                    [heard addObject:x.name];
            }];
        printf("runs %d, complete %d", MDQueryExecute(q, 0), MDQueryIsGatheringComplete(q));
        printf(", results %ld\n", MDQueryGetResultCount(q));
        for (NSDate *end = [NSDate dateWithTimeIntervalSinceNow:20]; end.timeIntervalSinceNow > 0 && ![heard containsObject:(__bridge id)kMDQueryDidFinishNotification];)
            [NSRunLoop.currentRunLoop runMode:NSDefaultRunLoopMode beforeDate:[NSDate dateWithTimeIntervalSinceNow:0.1]];
        printf("%s, complete %d, any results %d\n", [heard containsObject:(__bridge id)kMDQueryDidFinishNotification] ? "finished" : "never finished", MDQueryIsGatheringComplete(q), MDQueryGetResultCount(q) > 0);
        MDQueryStop(q);
        CFRelease(q);
        MDQueryBatchingParams b = {1, 2, 3, 4, 5, 6};
        q = query(apps, nil, nil);
        MDQuerySetBatchingParameters(q, b);
        b = MDQueryGetBatchingParameters(q);
        printf("batches %zu %zu %zu %zu %zu %zu\n", b.first_max_num, b.first_max_ms, b.progress_max_num, b.progress_max_ms, b.update_max_num, b.update_max_ms);
        CFRelease(q);
    }
    return 0;
}
