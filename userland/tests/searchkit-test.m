/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * finch-searchkit-test: SearchKit's documents, how texts become terms, indexes in data and files, queries with their scores,
 * the old search groups, and summaries. Found documents are listed by number (macOS gives them in no order). Scores of
 * phrases of three words and more, and which sentences a summary takes, are Finch's own and aren't compared.
 */
#import <Foundation/Foundation.h>
#include <CoreServices/CoreServices.h>
#include <dlfcn.h>
#include <sys/stat.h>

static const char *
text(CFTypeRef value)
{
    if (!value)
        return "nil";
    id object = (id)value;
    if ([object isKindOfClass:NSArray.class])
        object = [[object valueForKey:@"description"] componentsJoinedByString:@" "];
    NSString *plain = [object description];
    for (NSArray *each in @[@[@"\r", @"\\r"], @[@"\n", @"\\n"], @[@"\t", @"\\t"]])
        plain = [plain stringByReplacingOccurrencesOfString:each[0] withString:each[1]];
    return plain.UTF8String;
}

static SKDocumentRef doc(NSString *name) { return SKDocumentCreate(CFSTR("t"), NULL, (CFStringRef)name); }
static SKDocumentRef inside(NSString *parent, NSString *name) { return SKDocumentCreate(CFSTR("t"), doc(parent), (CFStringRef)name); }
static SKIndexRef make(SKIndexType type, NSDictionary *properties) { return SKIndexCreateWithMutableData((CFMutableDataRef)[[NSMutableData alloc] init], CFSTR("index"), type, (CFDictionaryRef)properties); }
static BOOL add(SKIndexRef index, NSString *name, NSString *words) { return SKIndexAddDocumentWithText(index, doc(name), (CFStringRef)words, true); }

static void
chain(const char *url)
{
    printf("%s:", url);
    for (SKDocumentRef each = SKDocumentCreateWithURL((CFURLRef)[NSURL URLWithString:@(url)]); each; each = SKDocumentGetParent(each))
        printf(" <%s|%s|%s>", text(SKDocumentGetSchemeName(each)), text(SKDocumentGetName(each)), text(CFURLGetString(SKDocumentCopyURL(each))));
    printf("\n");
}

static void
dump(const char *what, SKIndexRef index)
{
    printf("%s: flush %d, %ld documents, next %ld, next term %ld\n", what, SKIndexFlush(index), SKIndexGetDocumentCount(index), SKIndexGetMaximumDocumentID(index), SKIndexGetMaximumTermID(index));
    for (CFIndex i = 0; i <= SKIndexGetMaximumTermID(index); i++)
        printf("  term %ld %s: %ld (%s), found as %ld\n", i, text(SKIndexCopyTermStringForTermID(index, i)), SKIndexGetTermDocumentCount(index, i), text(SKIndexCopyDocumentIDArrayForTermID(index, i)),
               SKIndexCopyTermStringForTermID(index, i) ? SKIndexGetTermIDForTermString(index, SKIndexCopyTermStringForTermID(index, i)) : 0);
    for (SKDocumentID i = 0; i <= SKIndexGetMaximumDocumentID(index); i++) {
        SKDocumentRef document = SKIndexCopyDocumentForDocumentID(index, i);
        printf("  document %ld %s: %ld (%s)", i, document ? text(SKDocumentGetName(document)) : "nil", SKIndexGetDocumentTermCount(index, i), text(SKIndexCopyTermIDArrayForDocumentID(index, i)));
        for (CFIndex term = 0; term <= SKIndexGetMaximumTermID(index); term++)
            printf(" %ld", SKIndexGetDocumentTermFrequency(index, i, term));
        printf(document ? ", state %d, id %ld\n" : "\n", document ? (int)SKIndexGetDocumentState(index, document) : 0, document ? SKIndexGetDocumentID(index, document) : 0);
    }
}

static void
terms(NSDictionary *properties, NSString *words)
{
    SKIndexRef index = make(kSKIndexInverted, properties);
    add(index, @"d", words);
    SKIndexFlush(index);
    printf("%s {%s}: %ld =", text((CFTypeRef)words), text((CFTypeRef)[properties.allKeys sortedArrayUsingSelector:@selector(compare:)]), SKIndexGetDocumentTermCount(index, 1));
    for (CFIndex i = 1; i < SKIndexGetMaximumTermID(index); i++)
        printf(" %s*%ld", text(SKIndexCopyTermStringForTermID(index, i)), SKIndexGetDocumentTermFrequency(index, 1, i));
    printf("\n");
}

static void
query(SKIndexRef index, NSString *words, SKSearchOptions options, BOOL scored)
{
    SKSearchRef search = SKSearchCreate(index, (CFStringRef)words, options);
    SKDocumentID found[20] = {0};
    float scores[20] = {0};
    CFIndex count = -1;
    Boolean more = SKSearchFindMatches(search, 20, found, scores, 2, &count);
    NSMutableArray *all = [NSMutableArray array];
    for (CFIndex i = 0; i < count; i++)
        [all addObject:scored ? [NSString stringWithFormat:@"%ld=%.3f", found[i], scores[i]] : [NSString stringWithFormat:@"%ld", found[i]]];
    [all sortUsingSelector:@selector(compare:)];
    printf("  %s [%x]: %s%s\n", text((CFTypeRef)words), (unsigned)options, text((CFTypeRef)all), more ? " and more" : "");
    CFRelease(search);
}

static void
old(SKSearchGroupRef group, NSString *words, SKSearchType type)
{
    SKSearchResultsRef results = SKSearchResultsCreateWithQuery(group, (CFStringRef)words, type, 10, NULL, NULL);
    CFIndex count = SKSearchResultsGetCount(results);
    SKDocumentRef documents[10];
    SKIndexRef indexes[10];
    float scores[10];
    CFIndex got = SKSearchResultsGetInfoInRange(results, CFRangeMake(0, count), documents, indexes, scores);
    NSMutableArray *all = [NSMutableArray array];
    for (CFIndex i = 0; i < got; i++)
        [all addObject:(id)SKDocumentGetName(documents[i])];
    [all sortUsingSelector:@selector(compare:)];
    CFArrayRef matching = SKSearchResultsCopyMatchingTerms(results, 1);
    printf("  old %d %s: %ld (%s), best %.2f, terms %s\n", (int)type, words.UTF8String, count, text((CFTypeRef)all), got ? scores[0] : 0, matching ? "listed" : "nil");
}

static void
summary(NSString *words)
{
    SKSummaryRef whole = SKSummaryCreateWithString((CFStringRef)words);
    CFIndex sentences = SKSummaryGetSentenceCount(whole), paragraphs = SKSummaryGetParagraphCount(whole);
    printf("summary of %ld sentences in %ld paragraphs\n", sentences, paragraphs);
    for (CFIndex i = -1; i <= sentences; i++)
        printf("  sentence %ld {%s}\n", i, text(SKSummaryCopySentenceAtIndex(whole, i)));
    for (CFIndex i = 0; i <= paragraphs; i++)
        printf("  paragraph %ld {%s}\n", i, text(SKSummaryCopyParagraphAtIndex(whole, i)));
    printf("  all {%s}\n  none {%s}\n", text(SKSummaryCopySentenceSummaryString(whole, 99)), text(SKSummaryCopySentenceSummaryString(whole, 0)));
    printf("  all paragraphs {%s}\n  none {%s}\n", text(SKSummaryCopyParagraphSummaryString(whole, 99)), text(SKSummaryCopyParagraphSummaryString(whole, 0)));
    CFIndex rank[30], sentence[30], paragraph[30], sum = 0;
    CFIndex count = SKSummaryGetSentenceSummaryInfo(whole, 30, rank, sentence, paragraph);
    for (CFIndex i = 0; i < count; i++) {
        printf(" %ld/%ld", sentence[i], paragraph[i]);
        sum += rank[i];
    }
    printf("; ranks add up %d, three %ld\n", sum == count * (count + 1) / 2, SKSummaryGetSentenceSummaryInfo(whole, 3, NULL, NULL, NULL));
    count = SKSummaryGetParagraphSummaryInfo(whole, 30, rank, paragraph);
    for (CFIndex i = 0; i < count; i++)
        printf(" %ld", paragraph[i]);
    printf("\n");
}

int main(void)
{
    @autoreleasepool {
        setvbuf(stdout, NULL, _IOLBF, 0);
        Dl_info library;
        dladdr((const void *)SKIndexFlush, &library);
        printf("%s\n", library.dli_fname);

        for (CFStringRef const *each = (CFStringRef const[]){kSKMinTermLength, kSKSubstitutions, kSKStopWords, kSKProximityIndexing, kSKMaximumTerms, kSKTermChars, kSKStartTermChars, kSKEndTermChars, kSKLanguageTypes, NULL}; *each; each++)
            printf("%s\n", text(*each));

        /* documents */
        for (const char *const *each = (const char *const[]){"file:///usr/share/dict/words", "file:///a%20b/c%25d/", "file:///", "http://user@www.example.com:80/a/b%20c.html?q=1#f", "http://example.com", "http://example.com/", "http://example.com/a/?q=x/y",
                                                             "mailto:somebody", NULL}; *each; each++)
            chain(*each);
        SKDocumentRef parent = doc(@"p"), child = SKDocumentCreate(CFSTR("x"), parent, CFSTR("c")), without = SKDocumentCreate(NULL, parent, CFSTR("n"));
        printf("child %s %s in %s, url %s; without a scheme %s; without a name %d\n", text(SKDocumentGetSchemeName(child)), text(SKDocumentGetName(child)), text(SKDocumentGetName(SKDocumentGetParent(child))),
               text(CFURLGetString(SKDocumentCopyURL(child))), text(SKDocumentGetSchemeName(without)), SKDocumentCreate(CFSTR("t"), NULL, NULL) != NULL);
        printf("equal %d %d %d, type %d\n", CFEqual(doc(@"a"), doc(@"a")), CFEqual(doc(@"a"), doc(@"b")), CFEqual(inside(@"p", @"a"), inside(@"q", @"a")), CFGetTypeID(parent) == SKDocumentGetTypeID());

        /* kinds of index */
        for (int type = 0; type < 5; type++) {
            SKIndexRef index = make((SKIndexType)type, nil);
            printf("type %d: %d\n", type, index != NULL);
            if (!index)
                continue;
            printf("  %d, properties %s, most %ld, empty %ld %ld %ld, own type %d\n", (int)SKIndexGetIndexType(index), text(SKIndexGetAnalysisProperties(index)), SKIndexGetMaximumBytesBeforeFlush(index), SKIndexGetDocumentCount(index),
                   SKIndexGetMaximumDocumentID(index), SKIndexGetMaximumTermID(index), CFGetTypeID(index) == SKIndexGetTypeID());
            printf("  add %d %d, again %d", add(index, @"one", @"The quick brown fox. The dog's an e-mail user@host.com 3.14 naïve Café!"), SKIndexAddDocumentWithText(index, child, CFSTR("Dogs dog fox U.S.A. foo_bar テキスト"), true),
                   SKIndexAddDocumentWithText(index, doc(@"one"), CFSTR("no"), false));
            printf("; pending: state %d, %ld documents, id %ld\n", (int)SKIndexGetDocumentState(index, child), SKIndexGetDocumentCount(index), SKIndexGetDocumentID(index, child));
            dump("  flushed", index);
            printf("  nowhere: %ld, state %d; term %ld\n", SKIndexGetDocumentID(index, doc(@"zz")), (int)SKIndexGetDocumentState(index, doc(@"zz")), SKIndexGetTermIDForTermString(index, CFSTR("Dog")));
        }

        /* a document's life */
        SKIndexRef index = make(kSKIndexInverted, nil);
        add(index, @"a", @"zebra apple");
        add(index, @"a", @"mango");
        dump("replaced while pending", index);
        add(index, @"b", @"banana zebra");
        SKIndexAddDocumentWithText(index, doc(@"a"), CFSTR("kiwi"), false);
        dump("not replaced", index);
        add(index, @"a", @"kiwi banana");
        printf("state %d\n", (int)SKIndexGetDocumentState(index, doc(@"a")));
        dump("replaced", index);
        printf("remove %d, state %d, nothing %d\n", SKIndexRemoveDocument(index, doc(@"b")), (int)SKIndexGetDocumentState(index, doc(@"b")), SKIndexRemoveDocument(index, doc(@"none")));
        dump("removed", index);
        add(index, @"c", @"new");
        printf("compact %d\n", SKIndexCompact(index));
        dump("compacted", index);
        printf("properties %s", text(SKIndexCopyDocumentProperties(index, doc(@"a"))));
        SKIndexSetDocumentProperties(index, doc(@"a"), (CFDictionaryRef)@{@"k": @"v"});
        printf(" %s", text((CFTypeRef)((NSDictionary *)SKIndexCopyDocumentProperties(index, doc(@"a")))[@"k"]));
        SKIndexSetDocumentProperties(index, doc(@"zz"), (CFDictionaryRef)@{@"k": @"v"});
        printf(" %s, state %d\n", text(SKIndexCopyDocumentProperties(index, doc(@"zz"))), (int)SKIndexGetDocumentState(index, doc(@"zz")));
        printf("rename %d, nothing %d, move %d\n", SKIndexRenameDocument(index, doc(@"a"), CFSTR("a2")), SKIndexRenameDocument(index, doc(@"nope"), CFSTR("a2")), SKIndexMoveDocument(index, doc(@"a2"), doc(@"c")));
        dump("moved", index);
        SKDocumentRef each;
        SKIndexDocumentIteratorRef iterator = SKIndexDocumentIteratorCreate(index, NULL);
        while ((each = SKIndexDocumentIteratorCopyNext(iterator)))
            printf("at the top: %s\n", text(SKDocumentGetName(each)));
        iterator = SKIndexDocumentIteratorCreate(index, doc(@"c"));
        while ((each = SKIndexDocumentIteratorCopyNext(iterator)))
            printf("in c: %s\n", text(SKDocumentGetName(each)));
        printf("in nothing: %d\n", SKIndexDocumentIteratorCreate(index, doc(@"zz")) != NULL);
        index = make(kSKIndexInvertedVector, nil);
        SKIndexAddDocumentWithText(index, inside(@"p", @"1"), CFSTR("red green"), true);
        SKIndexAddDocumentWithText(index, inside(@"p", @"2"), CFSTR("blue"), true);
        add(index, @"q", @"purple");
        SKIndexFlush(index);
        printf("remove a child %d, its parent %d", SKIndexRemoveDocument(index, inside(@"p", @"1")), (int)SKIndexGetDocumentState(index, doc(@"p")));
        printf("; remove the parent %d, the other child %d, left %ld\n", SKIndexRemoveDocument(index, doc(@"p")), (int)SKIndexGetDocumentState(index, inside(@"p", @"2")), SKIndexGetDocumentCount(index));
        printf("no text %d", SKIndexAddDocumentWithText(index, doc(@"empty"), NULL, true));
        SKIndexFlush(index);
        printf(", state %d, %ld documents\n", (int)SKIndexGetDocumentState(index, doc(@"empty")), SKIndexGetDocumentCount(index));

        /* how texts become terms */
        NSString *odd = @"The cat's a-b foo_bar x1y é ß Straße ½ ² 1,234.5 $5 @me #tag C++ AT&T don’t ＡＢＣ ﬁne ΑΣ İ";
        terms(nil, odd);
        terms(@{(id)kSKMinTermLength: @2}, odd);
        terms(@{(id)kSKTermChars: @"_-'"}, odd);
        terms(nil, @"I'm e.g. 3.5kg abc123def 12:30 foo/bar\u00adbaz ไทยภาษา 한국어 これは本です 中国人民 cafe\u0301");
        terms(nil, @"Älpha älpha Öl über ÅB åb Éa Ïa naÏve Ñu Çe Øre øre Æon æon Œu Ðe Łuk ł ĳ ŉ ſo ẞ");
        terms(@{(id)kSKTermChars: @"-+", (id)kSKStartTermChars: @"$#", (id)kSKEndTermChars: @"+"}, @"-a a- a-b a+ +a $5 #tag C++ a#b");
        terms(@{(id)kSKTermChars: @"$#_", (id)kSKStartTermChars: @"$#_"}, @"$5 #tag _a a_ _a_ a$b a#");
        terms(@{(id)kSKTermChars: @"$", (id)kSKEndTermChars: @""}, @"$5 a$b a$ a$$b a$-b");
        terms(@{(id)kSKTermChars: @"'"}, @"don’t don't `a' 'b'");
        terms(@{(id)kSKMaximumTerms: @3}, @"a a a b c d e");
        terms(@{(id)kSKMaximumTerms: @3}, @"a b c d a b e");
        terms(@{(id)kSKMaximumTerms: @0}, @"a b c d a b e");
        terms(@{(id)kSKMinTermLength: @3}, @"ab abc 日本");
        terms(@{(id)kSKLanguageTypes: @"en"}, @"running dogs ran");
        terms(@{(id)kSKStopWords: [NSSet setWithObjects:@"the", @"cat", nil]}, @"the cat sat THE The thé");
        terms(@{(id)kSKStopWords: [NSSet setWithObject:@"cat"]}, @"cat's cat, (cat) 'cat' cat-dog cat");
        terms(@{(id)kSKStopWords: [NSSet setWithObject:@"zz"]}, @"Straße É ½ ² Naïve ﬁ １２ ß dog's a-b");
        terms(@{(id)kSKSubstitutions: @{@"cat": @"Dog Bird", @"a": @"b", @"b": @"c"}}, @"cat Cat a b cats");
        NSMutableString *many = [NSMutableString string];
        for (int i = 0; i < 2500; i++)
            [many appendFormat:@"w%d ", i];
        index = make(kSKIndexInverted, nil);
        add(index, @"many", many);
        add(index, @"long", [@"" stringByPaddingToLength:256 withString:@"x" startingAtIndex:0]);
        add(index, @"longer", [@"" stringByPaddingToLength:257 withString:@"x" startingAtIndex:0]);
        SKIndexFlush(index);
        printf("most terms %ld, long %ld, longer %ld\n", SKIndexGetDocumentTermCount(index, 1), SKIndexGetDocumentTermCount(index, 2), SKIndexGetDocumentTermCount(index, 3));

        /* queries */
        for (int near = 0; near < 2; near++) {
            index = make(kSKIndexInverted, near ? @{(id)kSKProximityIndexing: @YES} : nil);
            NSArray *texts = @[@"one two three four one two five", @"two three one naïve", @"one two", @"one x two three; one two three one", @"filler words here", @"and or not one", @"two one two one two", @"alpha beta alphabet xalphax"];
            for (NSUInteger i = 0; i < texts.count; i++)
                add(index, [NSString stringWithFormat:@"%lu", i], texts[i]);
            SKIndexFlush(index);
            printf("queries%s\n", near ? ", near" : "");
            NSArray *plain = @[@"one", @"ONE", @"two", @"one two", @"naïve", @"naive", @"NAÏVE", @"\"one\"", @"\"one two\"", @"\"two three\"", @"\"three one\"", @"\"two one\"", @"\"one zzz\"", @"one | two & three", @"three & one | two", @"!one & two",
                @"two & !three", @"one !two", @"!one", @"!one !two", @"(one two) | filler", @"one (three | five)", @"one two !three", @"one -(two three)", @"fil*", @"fil* | w*", @"alph*", @"*alpha", @"*alpha*", @"*a", @"a*a", @"*", @"o*e", @"and", @"AND", @"OR",
                @"NOT", @"one and two", @"one or two", @"one two*", @"one\"two", @"\"one two", @"t", @"t*", @"one, two", @"one,two", @"one-two", @"one+two", @"+one", @"one AND NOT two", @"one & & two", @"one && two", @"one||two", @"()", @"(one) (two)", @"((one)", @"one)",
                @"one|two|three", @"", @"  ", @"zzz", @"one zzz", @"one | zzz", @"one &", @"| one", @"one& two", @"one &two", @"one|", @"one three | five", @"five | one three", @"one & !!two", @"one --two", @"-two one", @"one|-five", @"one | !two & three", @"one AND",
                @"one OR AND two", @"\"one two\"*", @"\"one\"\"two\"", @"one'two", @"one (", @"one ()", @"one -", @"[one]", @"one = two", @"one = ", @"NOTone", @"one one", @"one | one", @"NOT(five)one", @"one\ntwo", @"** one", @"\"\"", @"one \"\"", @"*a-b*"];
            for (SKSearchOptions options = 0; options <= 4; options += 2)
                for (NSString *words in plain)
                    query(index, words, options, YES);
            query(index, @"one two", kSKSearchOptionNoRelevanceScores, YES);
            query(index, @"\"one two three\"", 0, NO);
            query(index, @"\"one two one\"", 0, NO);
            query(index, @"\"one two three four one\"", 0, NO);
        }
        SKSearchRef search = SKSearchCreate(index, CFSTR("one"), 0);
        SKDocumentID found[20];
        CFIndex count;
        for (int i = 0; i < 4; i++) {
            Boolean more = SKSearchFindMatches(search, 2, found, NULL, 1, &count);
            printf("two at a time: %ld, more %d\n", count, more);
        }
        search = SKSearchCreate(index, CFSTR("one"), 0);
        SKSearchCancel(search);
        printf("cancelled: %d, ", SKSearchFindMatches(search, 20, found, NULL, 1, &count));
        printf("%ld; own type %d\n", count, CFGetTypeID(search) == SKSearchGetTypeID());
        index = make(kSKIndexInverted, nil);
        SKIndexAddDocumentWithText(index, inside(@"p", @"c"), CFSTR("text"), true);
        SKIndexFlush(index);
        SKDocumentID ask[] = {1, 2, 99}, parents[3] = {9, 9, 9};
        CFStringRef names[3] = {0};
        SKDocumentRef references[3] = {0};
        CFURLRef urls[3] = {0};
        SKIndexCopyInfoForDocumentIDs(index, 3, ask, names, parents);
        SKIndexCopyDocumentRefsForDocumentIDs(index, 3, ask, references);
        SKIndexCopyDocumentURLsForDocumentIDs(index, 3, ask, urls);
        for (int i = 0; i < 3; i++)
            printf("%ld: %s in %ld, %s, %s\n", ask[i], text(names[i]), parents[i], references[i] ? text(SKDocumentGetName(references[i])) : "nil", urls[i] ? text(CFURLGetString(urls[i])) : "nil");

        /* the old groups */
        index = make(kSKIndexInvertedVector, nil);
        add(index, @"1", @"abcd xabc abc xabcx abd");
        add(index, @"2", @"other");
        add(index, @"3", @"abc abd more");
        SKIndexFlush(index);
        SKSearchGroupRef group = SKSearchGroupCreate((CFArrayRef)@[(id)index]);
        printf("group of %ld\n", CFArrayGetCount(SKSearchGroupCopyIndexes(group)));
        for (int type = kSKSearchRanked; type <= kSKSearchPrefixRanked; type++)
            for (NSString *words in @[@"abc abd", @"abc other", @"ab", @"+abc other", @"abc & other", @"abc & more", @"zzz"])
                if (type != kSKSearchRequiredRanked || ![words containsString:@"&"])
                    old(group, words, (SKSearchType)type);
        SKSearchResultsRef similar = SKSearchResultsCreateWithDocuments(group, (CFArrayRef)@[(id)doc(@"3")], 10, NULL, NULL);
        SKDocumentRef like[10];
        CFIndex likes = SKSearchResultsGetInfoInRange(similar, CFRangeMake(0, SKSearchResultsGetCount(similar)), like, NULL, NULL);
        printf("like the third: %ld, first %s\n", likes, likes ? text(SKDocumentGetName(like[0])) : "nil");

        /* kept in data */
        NSMutableData *data = [NSMutableData data];
        index = SKIndexCreateWithMutableData((CFMutableDataRef)data, CFSTR("one"), kSKIndexInverted, NULL);
        printf("data written at once %d", data.length > 0);
        add(index, @"p", @"hello world");
        SKIndexSetDocumentProperties(index, doc(@"p"), (CFDictionaryRef)@{@"k": @"v"});
        SKIndexFlush(index);
        NSData *copy = [NSData dataWithData:data];
        index = SKIndexOpenWithData((CFDataRef)copy, CFSTR("one"));
        printf(", read %ld, type %d, properties %s\n", SKIndexGetDocumentCount(index), (int)SKIndexGetIndexType(index), text((CFTypeRef)((NSDictionary *)SKIndexCopyDocumentProperties(index, doc(@"p")))[@"k"]));
        query(index, @"hello", 0, YES);
        printf("read only: add %d, flush %d, remove %d, compact %d, rename %d, still %ld\n", add(index, @"z", @"z"), SKIndexFlush(index), SKIndexRemoveDocument(index, doc(@"p")), SKIndexCompact(index), SKIndexRenameDocument(index, doc(@"p"), CFSTR("e")),
               SKIndexGetDocumentCount(index));
        SKIndexClose(index);
        printf("another name %d, none %d, nothing %d, no index %d\n", SKIndexOpenWithData((CFDataRef)copy, CFSTR("x")) != NULL, SKIndexOpenWithData((CFDataRef)copy, NULL) != NULL, SKIndexOpenWithData((CFDataRef)[NSData data], CFSTR("one")) != NULL,
               SKIndexOpenWithData((CFDataRef)[@"junk junk" dataUsingEncoding:NSUTF8StringEncoding], CFSTR("one")) != NULL);
        NSMutableData *own = [[copy mutableCopy] autorelease];
        index = SKIndexOpenWithMutableData((CFMutableDataRef)own, CFSTR("one"));
        add(index, @"n", @"new");
        SKIndexFlush(index);
        SKIndexClose(index);
        index = SKIndexOpenWithMutableData((CFMutableDataRef)own, CFSTR("one"));
        printf("more in it %ld, a next one would be %ld\n", SKIndexGetDocumentCount(index), SKIndexGetMaximumDocumentID(index));

        /* and in files */
        NSURL *file = [NSURL fileURLWithPath:[NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-searchkit-%d.index", getpid()]]];
        printf("no file %d", SKIndexOpenWithURL((CFURLRef)file, CFSTR("n"), true) != NULL);
        index = SKIndexCreateWithURL((CFURLRef)file, CFSTR("n"), kSKIndexInvertedVector, (CFDictionaryRef)@{(id)kSKMinTermLength: @2, (id)kSKStopWords: [NSSet setWithObject:@"the"]});
        printf(", made %d, there %d", index != NULL, [NSFileManager.defaultManager fileExistsAtPath:file.path]);
        add(index, @"p", @"hello world a the");
        SKIndexClose(index);
        index = SKIndexOpenWithURL((CFURLRef)file, CFSTR("n"), false);
        printf(", kept when closed %ld, %ld terms, least %s\n", SKIndexGetDocumentCount(index), SKIndexGetDocumentTermCount(index, 1), text((CFTypeRef)((NSDictionary *)SKIndexGetAnalysisProperties(index))[(id)kSKMinTermLength]));
        SKIndexClose(index);
        printf("same name again %d", SKIndexCreateWithURL((CFURLRef)file, CFSTR("n"), kSKIndexInverted, NULL) != NULL);
        index = SKIndexCreateWithURL((CFURLRef)file, CFSTR("m"), kSKIndexInverted, NULL);
        printf(", another %d", index != NULL);
        SKIndexClose(index);
        index = SKIndexOpenWithURL((CFURLRef)file, CFSTR("n"), true);
        printf(", the first is still there %d\n", index != NULL && SKIndexGetDocumentCount(index) == 1);
        SKIndexClose(index);
        unlink(file.path.fileSystemRepresentation);
        index = make(kSKIndexInverted, nil);

        /* what's in files */
        NSString *folder = [NSTemporaryDirectory() stringByAppendingPathComponent:[NSString stringWithFormat:@"finch-searchkit-%d", getpid()]];
        [NSFileManager.defaultManager createDirectoryAtPath:folder withIntermediateDirectories:YES attributes:nil error:NULL];
        NSDictionary *files = @{@"a.txt": @"plain words", @"b.html": @"<html><head><title>Titleword</title></head><body><p>para <b>bold</b></p><script>scr</script></body></html>", @"c.rtf": @"{\\rtf1\\ansi rich text}", @"d.xyz": @"unknown kind"};
        SKLoadDefaultExtractorPlugIns();
        for (NSString *name in [files.allKeys sortedArrayUsingSelector:@selector(compare:)]) {
            NSString *path = [folder stringByAppendingPathComponent:name];
            [files[name] writeToFile:path atomically:NO encoding:NSUTF8StringEncoding error:NULL];
            for (NSString *hint in [name hasSuffix:@"xyz"] ? @[@"", @"text/plain"] : @[@""]) {
                index = make(kSKIndexInverted, nil);
                SKDocumentRef document = SKDocumentCreateWithURL((CFURLRef)[NSURL fileURLWithPath:path]);
                printf("%s %s: %d", name.UTF8String, hint.UTF8String, SKIndexAddDocument(index, document, hint.length ? (CFStringRef)hint : NULL, true));
                SKIndexFlush(index);
                for (CFIndex i = 1; i < SKIndexGetMaximumTermID(index); i++)
                    printf(" %s", text(SKIndexCopyTermStringForTermID(index, i)));
                printf("\n");
            }
        }
        [NSFileManager.defaultManager removeItemAtPath:folder error:NULL];

        /* summaries */
        summary(@"");
        summary(@"One sentence");
        summary(@"The cat sat on the mat. The dog ate the cat food. Birds fly south in winter. The cat and the dog played together in the garden. It rained.");
        summary(@"  A cat.  A dog.\tA cat dog bird.\nNew line here. More\n\n   \nLast one, e.g. this? Yes...  No! Dr. Smith said so. \"Yes,\" he said.\r\nEnd\r\r");
    }
    return 0;
}
