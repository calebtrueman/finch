/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * How SearchKit takes a text apart. A term is a run of letters and digits, in lower case and without accents; scripts that
 * don't put spaces between words are divided by the tokenizer's dictionaries. Letters that some languages write as two
 * (ä, ö, å, ø) make a word two terms at the same place, "aelpha" and "alpha".
 *
 * An accent that's a character of its own stays with its letter; macOS ends the word there.
 *
 * With stop words or substitutions, macOS first looks up each word between spaces as it's written but for its accents, and
 * so does this: "The" and "cat," aren't "the" and "cat".
 */
#import "SearchKit_Finch.h"

enum { kLongestTerm = 256, kMostTerms = 2000 };

#define KEY(name) __attribute__((visibility("default"))) const CFStringRef name = CFSTR(#name)
KEY(kSKMinTermLength);
KEY(kSKSubstitutions);
KEY(kSKStopWords);
KEY(kSKProximityIndexing);
KEY(kSKMaximumTerms);
KEY(kSKTermChars);
KEY(kSKStartTermChars);
KEY(kSKEndTermChars);
KEY(kSKLanguageTypes);

@implementation FinchTerms
- (instancetype)init
{
    if ((self = [super init])) {
        terms = [[NSMutableArray alloc] init];
        positions = [[NSMutableData alloc] init];
    }
    return self;
}
- (void)dealloc
{
    [terms release];
    [positions release];
    [super dealloc];
}
@end

static NSString *
folded(NSString *word, CFStringCompareFlags flags)
{
    CFMutableStringRef text = CFStringCreateMutableCopy(NULL, 0, (CFStringRef)word);
    CFStringNormalize(text, kCFStringNormalizationFormKC);
    CFStringFold(text, flags, NULL);
    return [(NSString *)text autorelease];
}

/* The word with such letters written as two; nil if it has none. */
static NSString *
spelled_out(NSString *word)
{
    static NSCharacterSet *letters;
    static dispatch_once_t once;
    dispatch_once(&once, ^{
        letters = [[NSCharacterSet characterSetWithCharactersInString:@"äöåøÄÖÅØ"] retain];
    });
    if ([word rangeOfCharacterFromSet:letters].location == NSNotFound && [word canBeConvertedToEncoding:NSASCIIStringEncoding])
        return nil;
    word = [[word precomposedStringWithCanonicalMapping] lowercaseString];
    NSString *longer = word;
    for (NSArray *pair in @[@[@"ä", @"ae"], @[@"ö", @"oe"], @[@"å", @"aa"], @[@"ø", @"oe"]])
        longer = [longer stringByReplacingOccurrencesOfString:pair[0] withString:pair[1]];
    return [longer isEqualToString:word] ? nil : longer;
}

/* Scripts whose words have to be looked for. */
static bool
is_unspaced(UTF32Char c)
{
    return (c >= 0x0E00 && c < 0x0F00) || (c >= 0x1000 && c < 0x10A0) || (c >= 0x1780 && c < 0x1800) || (c >= 0x2E80 && c < 0xAC00) || (c >= 0xF900 && c < 0xFB00) ||
           (c >= 0xFF66 && c < 0xFFA0) || (c >= 0x20000 && c < 0x32000);
}

@implementation FinchAnalysis

- (instancetype)initWithProperties:(NSDictionary *)properties
{
    if (!(self = [super init]))
        return nil;
    NSCharacterSet *plain = NSCharacterSet.alphanumericCharacterSet;
    NSCharacterSet *(^with)(id) = ^NSCharacterSet *(id more) {
        if (![more isKindOfClass:NSString.class] || ![more length])
            return plain;
        NSMutableCharacterSet *all = [[plain mutableCopy] autorelease];
        [all addCharactersInString:more];
        return all;
    };
    id inside = properties[(id)kSKTermChars];
    _inside = [with(inside) retain];
    _start = [with(properties[(id)kSKStartTermChars] ?: inside) retain];
    _end = [with(properties[(id)kSKEndTermChars] ?: inside) retain];
    id stop = properties[(id)kSKStopWords], other = properties[(id)kSKSubstitutions];
    _stop = [stop isKindOfClass:NSSet.class] && [stop count] ? [stop copy] : nil;
    _substitutions = [other isKindOfClass:NSDictionary.class] && [other count] ? [other copy] : nil;
    _shortest = (NSUInteger)MAX([properties[(id)kSKMinTermLength] integerValue], 1);
    id most = properties[(id)kSKMaximumTerms];
    _most = most ? (NSUInteger)MAX([most integerValue], 0) : kMostTerms;
    return self;
}

- (void)dealloc
{
    [_inside release];
    [_start release];
    [_end release];
    [_stop release];
    [_substitutions release];
    [super dealloc];
}

/* Each word in a range of a text; the block says whether to go on. */
- (BOOL)eachWordOf:(NSString *)text in:(NSRange)range do:(BOOL (^)(NSString *word))block
{
    NSUInteger at = range.location, end = NSMaxRange(range);
    CFStringInlineBuffer buffer;
    CFStringInitInlineBuffer((CFStringRef)text, &buffer, CFRangeMake(0, (CFIndex)text.length));
    UTF32Char (^get)(NSUInteger, NSUInteger *) = ^UTF32Char(NSUInteger i, NSUInteger *length) {
        CFStringInlineBuffer copy = buffer;
        UniChar c = CFStringGetCharacterFromInlineBuffer(&copy, (CFIndex)i), low;
        *length = 1;
        if (CFStringIsSurrogateHighCharacter(c) && i + 1 < end && CFStringIsSurrogateLowCharacter(low = CFStringGetCharacterFromInlineBuffer(&copy, (CFIndex)i + 1))) {
            *length = 2;
            return CFStringGetLongCharacterForSurrogatePair(c, low);
        }
        return c == 0x2019 ? '\'' : c;
    };
    while (at < end) {
        NSUInteger size, first = at;
        bool unspaced = false;
        UTF32Char c = get(at, &size);
        if (![_inside longCharacterIsMember:c]) {
            at += size;
            continue;
        }
        while (at < end && [_inside longCharacterIsMember:c = get(at, &size)]) {
            unspaced = unspaced || is_unspaced(c);
            at += size;
        }
        NSUInteger last = at;
        while (first < last && ![_start longCharacterIsMember:get(first, &size)])
            first += size;
        while (last > first) {
            NSRange whole = [text rangeOfComposedCharacterSequenceAtIndex:last - 1];
            if ([_end longCharacterIsMember:get(whole.location, &size)])
                break;
            last = MAX(whole.location, first);
        }
        if (first == last)
            continue;
        NSString *word = [text substringWithRange:NSMakeRange(first, last - first)];
        if ([word rangeOfString:@"’"].length)
            word = [word stringByReplacingOccurrencesOfString:@"’" withString:@"'"];
        if (!unspaced) {
            if (!block(word))
                return NO;
            continue;
        }
        CFStringTokenizerRef tokenizer = CFStringTokenizerCreate(NULL, (CFStringRef)word, CFRangeMake(0, (CFIndex)word.length), kCFStringTokenizerUnitWord, NULL);
        BOOL more = YES;
        while (more && CFStringTokenizerAdvanceToNextToken(tokenizer)) {
            CFRange token = CFStringTokenizerGetCurrentTokenRange(tokenizer);
            more = block([word substringWithRange:NSMakeRange((NSUInteger)token.location, (NSUInteger)token.length)]);
        }
        CFRelease(tokenizer);
        if (!more)
            return NO;
    }
    return YES;
}

- (FinchTerms *)termsOfText:(NSString *)text query:(BOOL)query
{
    FinchTerms *found = [[[FinchTerms alloc] init] autorelease];
    if (!text.length)
        return found;
    NSMutableSet *distinct = [NSMutableSet set];
    __block uint32_t position = 0;
    BOOL (^add)(NSString *) = ^BOOL(NSString *term) {
        if (!term.length)
            return YES;
        if (![distinct containsObject:term]) {
            if (_most && distinct.count >= _most && !query)
                return NO;
            [distinct addObject:term];
        }
        [found->terms addObject:term];
        [found->positions appendBytes:&position length:sizeof position];
        return YES;
    };
    BOOL looking = _stop || _substitutions;
    BOOL (^take)(NSString *) = ^BOOL(NSString *word) {
        if (word.length < _shortest || word.length > kLongestTerm)
            return YES;
        BOOL more = YES;
        if (looking) {
            more = add([folded(word, kCFCompareDiacriticInsensitive | kCFCompareWidthInsensitive) lowercaseString]);
        } else {
            NSString *longer = spelled_out(word);
            enum { kAll = kCFCompareCaseInsensitive | kCFCompareDiacriticInsensitive | kCFCompareWidthInsensitive };
            if (longer)
                more = add(folded(longer, kAll));
            if (more && !(longer && query))
                more = add([word rangeOfString:@"ø" options:NSCaseInsensitiveSearch].length ? folded(word, kCFCompareCaseInsensitive | kCFCompareWidthInsensitive) : folded(word, kAll));
        }
        position++;
        return more;
    };
    if (!looking) {
        [self eachWordOf:text in:NSMakeRange(0, text.length) do:take];
        return found;
    }
    NSCharacterSet *spaces = NSCharacterSet.whitespaceAndNewlineCharacterSet, *others = spaces.invertedSet;
    NSUInteger at = 0;
    for (;;) {
        NSRange start = [text rangeOfCharacterFromSet:others options:0 range:NSMakeRange(at, text.length - at)];
        if (!start.length)
            break;
        NSRange stop = [text rangeOfCharacterFromSet:spaces options:0 range:NSMakeRange(start.location, text.length - start.location)];
        at = stop.length ? stop.location : text.length;
        NSRange range = NSMakeRange(start.location, at - start.location);
        NSString *word = folded([text substringWithRange:range], kCFCompareDiacriticInsensitive);
        if ([_stop containsObject:word]) {
            position++;
            continue;
        }
        NSString *other = _substitutions[word];
        if ([other isKindOfClass:NSString.class]) {
            if (!add(other))
                break;
            position++;
        } else if (![self eachWordOf:text in:range do:take]) {
            break;
        }
    }
    return found;
}

- (FinchTerms *)termsOfText:(NSString *)text { return [self termsOfText:text query:NO]; }
- (NSArray<NSString *> *)termsOfQueryWord:(NSString *)word { return [self termsOfText:word query:YES]->terms; }

@end
