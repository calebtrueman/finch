/* SPDX-License-Identifier: MIT OR Apache-2.0 */
/*
 * Spotlight's query expressions (Apple's "File Metadata Query Expression Syntax"), read and matched against items.
 *
 * What is an expression and what isn't was measured with macOS's MDQueryCreate, which is easy to please: whatever
 * follows the first whole expression is ignored, and so are quotes and parentheses that InRange doesn't close.
 */
#import "Metadata_Finch.h"

enum kind { kTrue, kFalse, kAnd, kOr, kNot, kCompare, kRange };
enum operation { kEqual, kUnequal, kLess, kLessOrEqual, kGreater, kGreaterOrEqual };

static const unichar any_text = 0xffff; /* a star in a pattern */

@implementation FinchMDExpression {
    enum kind _kind;
    enum operation _operation;
    FinchMDExpression *_left, *_right;
    NSString *_attribute, *_pattern, *_upper;
    NSStringCompareOptions _options;
    BOOL _words;
}

typedef struct {
    NSString *text;
    NSUInteger at;
} Reader;

static FinchMDExpression *read_or(Reader *r);

static unichar
peek(Reader *r, NSUInteger ahead)
{
    return r->at + ahead < r->text.length ? [r->text characterAtIndex:r->at + ahead] : 0;
}

static BOOL
blank(unichar c)
{
    return c && [[NSCharacterSet whitespaceAndNewlineCharacterSet] characterIsMember:c];
}

static void
skip_blanks(Reader *r)
{
    while (blank(peek(r, 0)))
        r->at++;
}

static BOOL
take(Reader *r, NSString *token)
{
    skip_blanks(r);
    if (r->text.length - r->at < token.length || ![[r->text substringWithRange:NSMakeRange(r->at, token.length)] isEqualToString:token])
        return NO;
    r->at += token.length;
    return YES;
}

/* The characters of an attribute's name, or of a value without quotes. */
static NSString *
bare_word(Reader *r, NSString *ends)
{
    skip_blanks(r);
    NSUInteger start = r->at;
    for (unichar c; (c = peek(r, 0)) && !blank(c) && [ends rangeOfString:[NSString stringWithCharacters:&c length:1]].location == NSNotFound;)
        r->at++;
    return r->at > start ? [r->text substringWithRange:NSMakeRange(start, r->at - start)] : nil;
}

- (instancetype)initWithKind:(enum kind)kind left:(FinchMDExpression *)left right:(FinchMDExpression *)right
{
    if ((self = [super init])) {
        _kind = kind;
        _left = [left retain];
        _right = [right retain];
    }
    return self;
}

- (void)dealloc
{
    [_left release];
    [_right release];
    [_attribute release];
    [_pattern release];
    [_upper release];
    [super dealloc];
}

/* A value: in either kind of quotes, with letters after them that say how to compare, or bare. */
static NSString *
read_value(Reader *r, NSStringCompareOptions *options, BOOL *words)
{
    skip_blanks(r);
    unichar quote = peek(r, 0);
    if (quote != '"' && quote != '\'') {
        NSString *word;
        if (quote == '(') {
            r->at++;
            word = bare_word(r, @"&|)");
            take(r, @")");
        } else {
            word = bare_word(r, @"&|),(");
            if ([word hasPrefix:@"$time."] && peek(r, 0) == '(') {
                NSUInteger start = r->at;
                while (peek(r, 0) && peek(r, 0) != ')')
                    r->at++;
                if (peek(r, 0))
                    r->at++;
                word = [word stringByAppendingString:[r->text substringWithRange:NSMakeRange(start, r->at - start)]];
            }
        }
        return [word stringByReplacingOccurrencesOfString:@"*" withString:[NSString stringWithCharacters:&any_text length:1]];
    }
    r->at++;
    NSMutableString *value = [NSMutableString string];
    for (unichar c; (c = peek(r, 0));) {
        r->at++;
        if (c == quote)
            break;
        if (c == '\\' && peek(r, 0)) {
            c = peek(r, 0);
            r->at++;
        } else if (c == '*') {
            c = any_text;
        }
        [value appendString:[NSString stringWithCharacters:&c length:1]];
    }
    for (unichar c; (c = peek(r, 0)) && ((c >= 'a' && c <= 'z') || (c >= 'A' && c <= 'Z')); r->at++) {
        if (c == 'c')
            *options |= NSCaseInsensitiveSearch;
        else if (c == 'd')
            *options |= NSDiacriticInsensitiveSearch;
        else if (c == 'w' || c == 't')
            *words = YES;
    }
    return value;
}

static FinchMDExpression *
read_primary(Reader *r)
{
    skip_blanks(r);
    if (peek(r, 0) == '!') {
        r->at++;
        skip_blanks(r);
        if (peek(r, 0) == '!')
            return nil;
        FinchMDExpression *of = read_primary(r);
        return of ? [[[FinchMDExpression alloc] initWithKind:kNot left:of right:nil] autorelease] : nil;
    }
    if (take(r, @"(")) {
        FinchMDExpression *inside = read_or(r);
        return inside && take(r, @")") ? inside : nil;
    }
    NSString *name = bare_word(r, @"=!<>&|(),\"'");
    if (!name) {
        /* an attribute's name may be in quotes */
        NSStringCompareOptions options = 0;
        BOOL words = NO;
        unichar quote = peek(r, 0);
        if (quote != '"' && quote != '\'')
            return nil;
        name = read_value(r, &options, &words);
    }
    if ([name isEqualToString:@"InRange"]) {
        if (!take(r, @"("))
            return nil;
        FinchMDExpression *range = [[[FinchMDExpression alloc] initWithKind:kRange left:nil right:nil] autorelease];
        range->_attribute = [bare_word(r, @",)") copy];
        if (!range->_attribute || !take(r, @","))
            return nil;
        range->_pattern = [read_value(r, &range->_options, &range->_words) copy];
        if (!range->_pattern || !take(r, @","))
            return nil;
        range->_upper = [read_value(r, &range->_options, &range->_words) copy];
        take(r, @")");
        return range->_upper ? range : nil;
    }
    static NSString *const signs[] = {@"==", @"!=", @"<=", @">=", @"<", @">", @"="};
    static const enum operation operations[] = {kEqual, kUnequal, kLessOrEqual, kGreaterOrEqual, kLess, kGreater, kEqual};
    for (int i = 0; i < 7; i++) {
        if (!take(r, signs[i]))
            continue;
        FinchMDExpression *made = [[[FinchMDExpression alloc] initWithKind:kCompare left:nil right:nil] autorelease];
        made->_operation = operations[i];
        made->_attribute = [name copy];
        made->_pattern = [read_value(r, &made->_options, &made->_words) copy];
        return made->_pattern ? made : nil;
    }
    if (![name caseInsensitiveCompare:@"true"] || ![name caseInsensitiveCompare:@"false"])
        return [[[FinchMDExpression alloc] initWithKind:[name caseInsensitiveCompare:@"true"] ? kFalse : kTrue left:nil right:nil] autorelease];
    return nil;
}

/* Expressions joined by "&&" or "||"; one of the characters alone is a mistake. */
static FinchMDExpression *
read_joined(Reader *r, unichar sign, enum kind kind, FinchMDExpression *(*part)(Reader *))
{
    FinchMDExpression *all = part(r);
    for (;;) {
        skip_blanks(r);
        if (!all || peek(r, 0) != sign)
            return all;
        if (peek(r, 1) != sign)
            return nil;
        r->at += 2;
        FinchMDExpression *next = part(r);
        all = next ? [[[FinchMDExpression alloc] initWithKind:kind left:all right:next] autorelease] : nil;
    }
}

static FinchMDExpression *read_and(Reader *r) { return read_joined(r, '&', kAnd, read_primary); }
static FinchMDExpression *read_or(Reader *r) { return read_joined(r, '|', kOr, read_and); }

+ (FinchMDExpression *)expressionWithString:(NSString *)string
{
    Reader r = {string, 0};
    return read_or(&r);
}

+ (FinchMDExpression *)expression:(FinchMDExpression *)a and:(FinchMDExpression *)b
{
    return [[[FinchMDExpression alloc] initWithKind:kAnd left:a right:b] autorelease];
}

#pragma mark - Matching

/* A moment: "$time.today(-1)" and its like, a date in ISO's form, or seconds since 2001. */
static NSDate *
moment(NSString *text)
{
    if (![text hasPrefix:@"$time."]) {
        NSISO8601DateFormatter *iso = [[[NSISO8601DateFormatter alloc] init] autorelease];
        NSDate *date = [iso dateFromString:text];
        if (!date && text.length == 10) {
            iso.formatOptions = NSISO8601DateFormatWithFullDate;
            date = [iso dateFromString:text];
        }
        return date ?: [NSDate dateWithTimeIntervalSinceReferenceDate:text.doubleValue];
    }
    NSString *name = [text substringFromIndex:6], *argument = @"";
    NSRange open = [name rangeOfString:@"("];
    if (open.location != NSNotFound) {
        argument = [[name substringFromIndex:NSMaxRange(open)] stringByTrimmingCharactersInSet:[NSCharacterSet characterSetWithCharactersInString:@") "]];
        name = [name substringToIndex:open.location];
    }
    if ([name isEqualToString:@"iso"])
        return [argument hasPrefix:@"$"] ? nil : moment(argument);
    NSInteger offset = argument.integerValue;
    NSDate *now = [NSDate date];
    if ([name isEqualToString:@"now"])
        return [now dateByAddingTimeInterval:offset];
    if ([name isEqualToString:@"yesterday"])
        offset--, name = @"today";
    NSDictionary *units = @{@"today": @(NSCalendarUnitDay), @"this_week": @(NSCalendarUnitWeekOfYear), @"this_month": @(NSCalendarUnitMonth), @"this_year": @(NSCalendarUnitYear)};
    if (!units[name])
        return nil;
    NSCalendarUnit unit = [units[name] unsignedIntegerValue];
    NSCalendar *calendar = [NSCalendar currentCalendar];
    NSDate *start = nil;
    [calendar rangeOfUnit:unit startDate:&start interval:NULL forDate:now];
    return [calendar dateByAddingUnit:unit value:offset toDate:start options:0];
}

static BOOL
word_edge(NSString *text, NSUInteger at)
{
    if (at == 0 || at >= text.length)
        return YES;
    unichar before = [text characterAtIndex:at - 1], after = [text characterAtIndex:at];
    NSCharacterSet *letters = [NSCharacterSet alphanumericCharacterSet];
    if (![letters characterIsMember:before] || ![letters characterIsMember:after])
        return YES;
    return [[NSCharacterSet lowercaseLetterCharacterSet] characterIsMember:before] && [[NSCharacterSet uppercaseLetterCharacterSet] characterIsMember:after];
}

/* Whether the text is the pattern, where a star stands for anything; by words, whether the pattern is some of its words. */
- (BOOL)matchesText:(NSString *)text
{
    NSArray<NSString *> *parts = [_pattern componentsSeparatedByString:[NSString stringWithCharacters:&any_text length:1]];
    NSUInteger last = parts.count - 1;
    if (_words) {
        BOOL open = last && !parts[last].length;
        NSString *wanted = [parts componentsJoinedByString:@""];
        for (NSUInteger from = 0; wanted.length && from < text.length;) {
            NSRange found = [text rangeOfString:wanted options:_options range:NSMakeRange(from, text.length - from)];
            if (found.location == NSNotFound)
                return NO;
            if (word_edge(text, found.location) && (open || word_edge(text, NSMaxRange(found))))
                return YES;
            from = found.location + 1;
        }
        return !wanted.length;
    }
    if (!last)
        return [text compare:_pattern options:_options] == NSOrderedSame;
    NSUInteger from = 0, end = text.length;
    if (parts[0].length) {
        NSRange head = [text rangeOfString:parts[0] options:_options | NSAnchoredSearch];
        if (head.location == NSNotFound)
            return NO;
        from = NSMaxRange(head);
    }
    if (parts[last].length) {
        NSRange tail = [text rangeOfString:parts[last] options:_options | NSAnchoredSearch | NSBackwardsSearch range:NSMakeRange(from, end - from)];
        if (tail.location == NSNotFound)
            return NO;
        end = tail.location;
    }
    for (NSUInteger i = 1; i < last; i++) {
        if (!parts[i].length)
            continue;
        NSRange found = [text rangeOfString:parts[i] options:_options range:NSMakeRange(from, end - from)];
        if (found.location == NSNotFound)
            return NO;
        from = NSMaxRange(found);
    }
    return YES;
}

static BOOL
holds(enum operation operation, NSComparisonResult order)
{
    switch (operation) {
    case kEqual: return order == 0;
    case kUnequal: return order != 0;
    case kLess: return order < 0;
    case kLessOrEqual: return order <= 0;
    case kGreater: return order > 0;
    case kGreaterOrEqual: return order >= 0;
    }
    return NO;
}

- (BOOL)value:(id)value compares:(enum operation)operation with:(NSString *)text
{
    if ([value isKindOfClass:[NSNumber class]]) {
        double number = 0;
        NSScanner *scanner = [NSScanner scannerWithString:text];
        if (![text caseInsensitiveCompare:@"true"])
            number = 1;
        else if ([text caseInsensitiveCompare:@"false"] && !([scanner scanDouble:&number] && scanner.atEnd))
            return NO;
        double own = [value doubleValue];
        return holds(operation, own < number ? NSOrderedAscending : own > number ? NSOrderedDescending : NSOrderedSame);
    }
    if ([value isKindOfClass:[NSDate class]]) {
        NSDate *date = moment(text);
        return date && holds(operation, [value compare:date]);
    }
    if ([value isKindOfClass:[NSURL class]])
        value = [value absoluteString];
    return [value isKindOfClass:[NSString class]] && holds(operation, [value compare:text options:_options]);
}

- (BOOL)matchesValue:(id)value
{
    if ([value isKindOfClass:[NSArray class]]) {
        for (id one in value)
            if ([self matchesValue:one])
                return YES;
        return NO;
    }
    if (!value)
        return NO;
    if (_kind == kRange)
        return [self value:value compares:kGreaterOrEqual with:_pattern] && [self value:value compares:kLessOrEqual with:_upper];
    if (_operation == kEqual || _operation == kUnequal) {
        if (_pattern.length == 1 && [_pattern characterAtIndex:0] == any_text)
            return YES;
        if ([value isKindOfClass:[NSString class]])
            return [self matchesText:value];
        return [self value:value compares:kEqual with:_pattern];
    }
    return [self value:value compares:_operation with:_pattern];
}

- (BOOL)matches:(id (^)(NSString *name))value named:(NSArray *(^)(void))names
{
    switch (_kind) {
    case kTrue: return YES;
    case kFalse: return NO;
    case kAnd: return [_left matches:value named:names] && [_right matches:value named:names];
    case kOr: return [_left matches:value named:names] || [_right matches:value named:names];
    case kNot: return ![_left matches:value named:names];
    case kCompare:
    case kRange: break;
    }
    BOOL found = NO;
    if ([_attribute isEqualToString:@"*"] || [_attribute isEqualToString:@"**"]) {
        for (NSString *name in names())
            if ((found = [self matchesValue:value(name)]))
                break;
    } else {
        found = [self matchesValue:value(_attribute)];
    }
    /* (what an item doesn't have is unequal to everything) */
    return _kind == kCompare && _operation == kUnequal ? !found : found;
}

- (BOOL)matchesItem:(MDItemRef)item
{
    return [self matches:^id(NSString *name) { return [(id)MDItemCopyAttribute(item, (CFStringRef)name) autorelease]; }
                   named:^NSArray *{ return [(NSArray *)MDItemCopyAttributeNames(item) autorelease]; }];
}

@end
