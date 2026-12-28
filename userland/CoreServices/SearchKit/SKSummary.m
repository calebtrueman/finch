/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * SearchKit's summaries: the sentences and paragraphs of a text, those first whose words the text uses most. How they rank is
 * Finch's own (macOS has word lists for it), so summaries may take other sentences than macOS's.
 */
#import "SearchKit_Finch.h"

struct __SKSummary {
    CFRuntimeBase base;
    NSArray<NSString *> *sentences;
    NSArray<NSNumber *> *paragraphOf; /* by sentence */
    NSArray<NSNumber *> *sentenceRanks, *paragraphRanks; /* from 1 */
    CFIndex paragraphs;
};

static void
summary_finalize(CFTypeRef value)
{
    SKSummaryRef summary = (SKSummaryRef)value;
    [summary->sentences release];
    [summary->paragraphOf release];
    [summary->sentenceRanks release];
    [summary->paragraphRanks release];
}

static const CFRuntimeClass summary_class = {.className = "SKSummary", .finalize = summary_finalize};

CFTypeID
SKSummaryGetTypeID(void)
{
    static CFTypeID type;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        type = _CFRuntimeRegisterClass(&summary_class);
    });
    return type;
}

/* The place of each score, the highest being 1. */
static NSArray<NSNumber *> *
ranks(NSArray<NSNumber *> *scores)
{
    NSMutableArray *order = [NSMutableArray array], *places = [NSMutableArray array];
    for (NSUInteger i = 0; i < scores.count; i++)
        [order addObject:@(i)];
    [order sortWithOptions:NSSortStable usingComparator:^NSComparisonResult(NSNumber *a, NSNumber *b) { return [scores[b.unsignedIntegerValue] compare:scores[a.unsignedIntegerValue]]; }];
    for (NSUInteger i = 0; i < scores.count; i++)
        [places addObject:@([order indexOfObject:@(i)] + 1)];
    return places;
}

SKSummaryRef
SKSummaryCreateWithString(CFStringRef text)
{
    if (!text)
        return NULL;
    SKSummaryRef summary = (SKSummaryRef)_CFRuntimeCreateInstance(NULL, SKSummaryGetTypeID(), sizeof(struct __SKSummary) - sizeof(CFRuntimeBase), NULL);
    if (!summary)
        return NULL;
    @autoreleasepool {
        NSString *whole = [[(NSString *)text copy] autorelease];
        NSCharacterSet *something = NSCharacterSet.newlineCharacterSet.invertedSet;
        NSSet *shortened = [NSSet setWithArray:[@"Dr. Mr. Mrs. Ms. Prof. St. Sr. Jr. vs. No. Gen. Col. Capt. Lt. Rev. Hon." componentsSeparatedByString:@" "]];
        NSMutableArray *sentences = [NSMutableArray array], *paragraphOf = [NSMutableArray array];
        __block CFIndex paragraphs = 0;
        [whole enumerateSubstringsInRange:NSMakeRange(0, whole.length) options:NSStringEnumerationByParagraphs | NSStringEnumerationSubstringNotRequired usingBlock:^(NSString *none, NSRange inner, NSRange full, BOOL *stop) {
            NSString *paragraph = [whole substringWithRange:full];
            if (![paragraph rangeOfCharacterFromSet:something].length)
                return;
            CFStringTokenizerRef tokenizer = CFStringTokenizerCreate(NULL, (CFStringRef)paragraph, CFRangeMake(0, (CFIndex)paragraph.length), kCFStringTokenizerUnitSentence, NULL);
            while (CFStringTokenizerAdvanceToNextToken(tokenizer)) {
                CFRange range = CFStringTokenizerGetCurrentTokenRange(tokenizer);
                NSString *sentence = [paragraph substringWithRange:NSMakeRange((NSUInteger)range.location, (NSUInteger)range.length)], *before = range.location ? sentences.lastObject : nil;
                NSString *last = [[before stringByTrimmingCharactersInSet:NSCharacterSet.whitespaceCharacterSet] componentsSeparatedByString:@" "].lastObject;
                if (last && [shortened containsObject:last]) { /* it didn't end there */
                    [sentences replaceObjectAtIndex:sentences.count - 1 withObject:[before stringByAppendingString:sentence]];
                    continue;
                }
                [sentences addObject:sentence];
                [paragraphOf addObject:@(paragraphs)];
            }
            CFRelease(tokenizer);
            paragraphs++;
        }];
        /* a word counts as often as it's in the text, but not those that are in every text */
        NSSet *common = [NSSet setWithArray:[@"a an and are as at be but by can did do does for from had has have he her his i if in into is it its me my no not of on or our she so that the their them then there "
                                              "these they this to us was we were what when which who will with would you your s t" componentsSeparatedByString:@" "]];
        FinchAnalysis *analysis = [[[FinchAnalysis alloc] initWithProperties:@{(id)kSKMaximumTerms: @0}] autorelease];
        NSCountedSet *words = [[[NSCountedSet alloc] init] autorelease];
        NSMutableArray *terms = [NSMutableArray array], *scores = [NSMutableArray array], *sums = [NSMutableArray array];
        for (NSString *sentence in sentences) {
            NSMutableArray *kept = [NSMutableArray array];
            for (NSString *term in [analysis termsOfText:sentence]->terms)
                if (![common containsObject:term])
                    [kept addObject:term];
            [words addObjectsFromArray:kept];
            [terms addObject:kept];
        }
        for (CFIndex i = 0; i < paragraphs; i++)
            [sums addObject:@0];
        [terms enumerateObjectsUsingBlock:^(NSArray *kept, NSUInteger i, BOOL *stop) {
            NSUInteger score = 0, paragraph = [paragraphOf[i] unsignedIntegerValue];
            for (NSString *term in kept)
                score += [words countForObject:term];
            [scores addObject:@(score)];
            sums[paragraph] = @([sums[paragraph] unsignedIntegerValue] + score);
        }];
        summary->sentences = [sentences copy];
        summary->paragraphOf = [paragraphOf copy];
        summary->sentenceRanks = [ranks(scores) copy];
        summary->paragraphRanks = [ranks(sums) copy];
        summary->paragraphs = paragraphs;
    }
    return summary;
}

CFIndex SKSummaryGetSentenceCount(SKSummaryRef summary) { return summary ? (CFIndex)summary->sentences.count : 0; }
CFIndex SKSummaryGetParagraphCount(SKSummaryRef summary) { return summary ? summary->paragraphs : 0; }

/* Some of the sentences as one text, with dots where some are left out. */
static NSString *
joined(SKSummaryRef summary, BOOL (^take)(NSUInteger sentence))
{
    NSMutableString *text = [NSMutableString string];
    NSInteger last = -1;
    for (NSUInteger i = 0; i < summary->sentences.count; i++) {
        if (!take(i))
            continue;
        if (last >= 0) {
            NSString *dots = (NSInteger)i > last + 1 ? @"..." : @"";
            BOOL next = [summary->paragraphOf[i] isEqual:summary->paragraphOf[(NSUInteger)last]];
            [text appendFormat:next ? @"%@  " : @"\n\n%@", dots];
        }
        [text appendString:summary->sentences[i]];
        last = (NSInteger)i;
    }
    return text;
}

CFStringRef
SKSummaryCopySentenceAtIndex(SKSummaryRef summary, CFIndex i)
{
    return i >= 0 && i < SKSummaryGetSentenceCount(summary) ? CFRetain(summary->sentences[(NSUInteger)i]) : NULL;
}

CFStringRef
SKSummaryCopyParagraphAtIndex(SKSummaryRef summary, CFIndex which)
{
    if (which < 0 || which >= SKSummaryGetParagraphCount(summary))
        return NULL;
    return (CFStringRef)[joined(summary, ^BOOL(NSUInteger i) { return summary->paragraphOf[i].integerValue == which; }) copy];
}

CFStringRef
SKSummaryCopySentenceSummaryString(SKSummaryRef summary, CFIndex most)
{
    if (!SKSummaryGetSentenceCount(summary) || most < 1)
        return NULL;
    return (CFStringRef)[joined(summary, ^BOOL(NSUInteger i) { return summary->sentenceRanks[i].integerValue <= most; }) copy];
}

CFStringRef
SKSummaryCopyParagraphSummaryString(SKSummaryRef summary, CFIndex most)
{
    if (!summary)
        return NULL;
    return (CFStringRef)[joined(summary, ^BOOL(NSUInteger i) { return summary->paragraphRanks[summary->paragraphOf[i].unsignedIntegerValue].integerValue <= most; }) copy];
}

CFIndex
SKSummaryGetSentenceSummaryInfo(SKSummaryRef summary, CFIndex most, CFIndex *rankOrder, CFIndex *sentences, CFIndex *paragraphs)
{
    CFIndex n = 0;
    for (NSUInteger i = 0; summary && i < summary->sentences.count; i++) {
        if (summary->sentenceRanks[i].integerValue > most)
            continue;
        if (rankOrder)
            rankOrder[n] = summary->sentenceRanks[i].integerValue;
        if (sentences)
            sentences[n] = (CFIndex)i;
        if (paragraphs)
            paragraphs[n] = summary->paragraphOf[i].integerValue;
        n++;
    }
    return n;
}

CFIndex
SKSummaryGetParagraphSummaryInfo(SKSummaryRef summary, CFIndex most, CFIndex *rankOrder, CFIndex *paragraphs)
{
    CFIndex n = 0;
    for (NSUInteger i = 0; summary && i < summary->paragraphRanks.count; i++) {
        if (summary->paragraphRanks[i].integerValue > most)
            continue;
        if (rankOrder)
            rankOrder[n] = summary->paragraphRanks[i].integerValue;
        if (paragraphs)
            paragraphs[n] = (CFIndex)i;
        n++;
    }
    return n;
}
