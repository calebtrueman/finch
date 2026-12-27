/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * NSRegularExpression, NSTextCheckingResult and NSDataDetector
 * (docs/design/FOUNDATION.md), against the SDK's headers, over CF's ICU
 * regular expressions (CFRegularExpression.c). NSString's
 * NSRegularExpressionSearch option comes through here too.
 *
 * NSDataDetector finds links (URLs and email addresses) and phone numbers
 * with Finch's own patterns here. Apple's detector is the closed DataDetectorsCore;
 * dates, addresses and flights are NSDataDetectorFinder.m's.
 */
#import <Foundation/Foundation.h>
#import <objc/runtime.h>
#import "Foundation_Finch.h"

#include "Foundation_Finch.h"

typedef const struct ___CFRegularExpression *_CFRegularExpressionRef;
typedef void (*_CFRegularExpressionMatch)(void *context, CFRange *ranges, CFIndex count, CFOptionFlags flags, Boolean *stop);
CF_EXPORT CFStringRef _CFRegularExpressionCreateEscapedPattern(CFStringRef pattern);
CF_EXPORT _CFRegularExpressionRef _CFRegularExpressionCreate(CFAllocatorRef, CFStringRef, CFOptionFlags, CFErrorRef *);
CF_EXPORT CFIndex _CFRegularExpressionGetNumberOfCaptureGroups(_CFRegularExpressionRef);
CF_EXPORT CFIndex _CFRegularExpressionGetCaptureGroupNumberWithName(_CFRegularExpressionRef, CFStringRef);
CF_EXPORT void _CFRegularExpressionEnumerateMatchesInString(_CFRegularExpressionRef, CFStringRef, CFOptionFlags, CFRange, void *, _CFRegularExpressionMatch);

NSTextCheckingKey const NSTextCheckingNameKey = @"Name";
NSTextCheckingKey const NSTextCheckingJobTitleKey = @"JobTitle";
NSTextCheckingKey const NSTextCheckingOrganizationKey = @"Organization";
NSTextCheckingKey const NSTextCheckingStreetKey = @"Street";
NSTextCheckingKey const NSTextCheckingCityKey = @"City";
NSTextCheckingKey const NSTextCheckingStateKey = @"State";
NSTextCheckingKey const NSTextCheckingZIPKey = @"ZIP";
NSTextCheckingKey const NSTextCheckingCountryKey = @"Country";
NSTextCheckingKey const NSTextCheckingPhoneKey = @"Phone";
NSTextCheckingKey const NSTextCheckingAirlineKey = @"Airline";
NSTextCheckingKey const NSTextCheckingFlightKey = @"Flight";

@interface NSRegularExpression (FinchPrivate)
- (NSUInteger)_finchGroupNumberWithName:(NSString *)name;
@end

/* MARK: - NSTextCheckingResult */

/* Each kind of result is Apple's class of it; the storage for all of them is
 * NSTextCheckingResult's own. */
@interface NSTextCheckingResult () {
@public
    NSTextCheckingType _type;
    NSRange *_ranges; /* (NULL: a subclass of an app's, which defines the primitives) */
    NSUInteger _count;
    NSRegularExpression *_regex;
    NSDate *_date;
    NSTimeZone *_timeZone;
    NSTimeInterval _duration;
    NSURL *_URL;
    NSString *_replacement, *_phoneNumber;
    NSArray *_alternatives, *_grammarDetails;
    NSDictionary *_components;
    NSOrthography *_orthography;
}
@end

#define RESULT_CLASS(NAME, SUPER) @interface NAME : SUPER @end @implementation NAME @end
RESULT_CLASS(NSRegularExpressionCheckingResult, NSTextCheckingResult)
RESULT_CLASS(NSSimpleRegularExpressionCheckingResult, NSRegularExpressionCheckingResult)
RESULT_CLASS(NSExtendedRegularExpressionCheckingResult, NSRegularExpressionCheckingResult)
RESULT_CLASS(NSComplexRegularExpressionCheckingResult, NSRegularExpressionCheckingResult)
RESULT_CLASS(NSSubstitutionCheckingResult, NSTextCheckingResult)
RESULT_CLASS(NSReplacementCheckingResult, NSSubstitutionCheckingResult)
RESULT_CLASS(NSCorrectionCheckingResult, NSSubstitutionCheckingResult)
RESULT_CLASS(NSDashCheckingResult, NSSubstitutionCheckingResult)
RESULT_CLASS(NSQuoteCheckingResult, NSSubstitutionCheckingResult)
RESULT_CLASS(NSLinkCheckingResult, NSTextCheckingResult)
RESULT_CLASS(NSDateCheckingResult, NSTextCheckingResult)
RESULT_CLASS(NSAddressCheckingResult, NSTextCheckingResult)
RESULT_CLASS(NSPhoneNumberCheckingResult, NSTextCheckingResult)
RESULT_CLASS(NSSpellCheckingResult, NSTextCheckingResult)
RESULT_CLASS(NSGrammarCheckingResult, NSTextCheckingResult)
RESULT_CLASS(NSOrthographyCheckingResult, NSTextCheckingResult)
RESULT_CLASS(NSTransitInformationCheckingResult, NSTextCheckingResult)

@implementation NSTextCheckingResult

+ (BOOL)supportsSecureCoding { return YES; }
- (NSRange)range { return [self rangeAtIndex:0]; }
- (id)copyWithZone:(NSZone *)zone { return [self retain]; }
- (void)encodeWithCoder:(NSCoder *)coder { }
- (instancetype)initWithCoder:(NSCoder *)coder { [self release]; return nil; }
- (NSDictionary *)addressComponents { return [self resultType] == NSTextCheckingTypeAddress ? [self components] : nil; }

static const char *class_name_for(NSTextCheckingType type);

static NSTextCheckingResult *
result(NSTextCheckingType type, NSRange range)
{
    NSTextCheckingResult *r = [[[objc_getClass(class_name_for(type)) alloc] init] autorelease];
    r->_type = type;
    r->_count = 1;
    r->_ranges = malloc(sizeof(NSRange));
    r->_ranges[0] = range;
    return r;
}

+ (NSTextCheckingResult *)orthographyCheckingResultWithRange:(NSRange)range orthography:(NSOrthography *)orthography
{
    if (!orthography) [NSException raise:NSInvalidArgumentException format:@"*** -[__NSArrayM insertObject:atIndex:]: object cannot be nil"];
    NSTextCheckingResult *r = result(NSTextCheckingTypeOrthography, range);
    r->_orthography = [orthography copy];
    return r;
}
+ (NSTextCheckingResult *)spellCheckingResultWithRange:(NSRange)range { return result(NSTextCheckingTypeSpelling, range); }
+ (NSTextCheckingResult *)grammarCheckingResultWithRange:(NSRange)range details:(NSArray *)details
{
    NSTextCheckingResult *r = result(NSTextCheckingTypeGrammar, range);
    r->_grammarDetails = [details copy];
    return r;
}
+ (NSTextCheckingResult *)dateCheckingResultWithRange:(NSRange)range date:(NSDate *)date
{
    return [self dateCheckingResultWithRange:range date:date timeZone:(NSTimeZone *_Nonnull)(id)nil duration:0];
}
+ (NSTextCheckingResult *)dateCheckingResultWithRange:(NSRange)range date:(NSDate *)date timeZone:(NSTimeZone *)timeZone duration:(NSTimeInterval)duration
{
    NSTextCheckingResult *r = result(NSTextCheckingTypeDate, range);
    r->_date = [date copy];
    r->_timeZone = [timeZone copy];
    r->_duration = duration;
    return r;
}
+ (NSTextCheckingResult *)addressCheckingResultWithRange:(NSRange)range components:(NSDictionary *)components
{
    NSTextCheckingResult *r = result(NSTextCheckingTypeAddress, range);
    r->_components = [components copy];
    return r;
}
+ (NSTextCheckingResult *)linkCheckingResultWithRange:(NSRange)range URL:(NSURL *)url
{
    NSTextCheckingResult *r = result(NSTextCheckingTypeLink, range);
    r->_URL = [url copy];
    return r;
}
static NSTextCheckingResult *
substitution(NSTextCheckingType type, NSRange range, NSString *replacement, NSArray *alternatives)
{
    NSTextCheckingResult *r = result(type, range);
    r->_replacement = [replacement copy];
    r->_alternatives = [alternatives copy];
    return r;
}
+ (NSTextCheckingResult *)quoteCheckingResultWithRange:(NSRange)range replacementString:(NSString *)s { return substitution(NSTextCheckingTypeQuote, range, s, nil); }
+ (NSTextCheckingResult *)dashCheckingResultWithRange:(NSRange)range replacementString:(NSString *)s { return substitution(NSTextCheckingTypeDash, range, s, nil); }
+ (NSTextCheckingResult *)replacementCheckingResultWithRange:(NSRange)range replacementString:(NSString *)s { return substitution(NSTextCheckingTypeReplacement, range, s, nil); }
+ (NSTextCheckingResult *)correctionCheckingResultWithRange:(NSRange)range replacementString:(NSString *)s { return substitution(NSTextCheckingTypeCorrection, range, s, nil); }
+ (NSTextCheckingResult *)correctionCheckingResultWithRange:(NSRange)range replacementString:(NSString *)s alternativeStrings:(NSArray *)a
{
    return substitution(NSTextCheckingTypeCorrection, range, s, a);
}
+ (NSTextCheckingResult *)regularExpressionCheckingResultWithRanges:(NSRangePointer)ranges count:(NSUInteger)count regularExpression:(NSRegularExpression *)regex
{
    if (!count)
        [NSException raise:NSInvalidArgumentException format:@"-[NSComplexRegularExpressionCheckingResult initWithRangeArray:regularExpression:]: must have at least one range"];
    NSTextCheckingResult *r = result(NSTextCheckingTypeRegularExpression, count ? ranges[0] : NSMakeRange(NSNotFound, 0));
    if (count > 1) {
        r->_ranges = realloc(r->_ranges, count * sizeof(NSRange));
        memcpy(r->_ranges, ranges, count * sizeof(NSRange));
    }
    r->_count = count ? count : 1;
    r->_regex = [regex retain];
    return r;
}
+ (NSTextCheckingResult *)phoneNumberCheckingResultWithRange:(NSRange)range phoneNumber:(NSString *)phoneNumber
{
    NSTextCheckingResult *r = result(NSTextCheckingTypePhoneNumber, range);
    r->_phoneNumber = [phoneNumber copy];
    return r;
}
+ (NSTextCheckingResult *)transitInformationCheckingResultWithRange:(NSRange)range components:(NSDictionary *)components
{
    NSTextCheckingResult *r = result(NSTextCheckingTypeTransitInformation, range);
    r->_components = [components copy];
    return r;
}

/* MARK: The storage */

- (void)dealloc
{
    free(_ranges);
    [_regex release];
    [_date release];
    [_timeZone release];
    [_URL release];
    [_replacement release];
    [_phoneNumber release];
    [_alternatives release];
    [_grammarDetails release];
    [_components release];
    [_orthography release];
    [super dealloc];
}

- (NSTextCheckingType)resultType
{
    if (!_ranges) FinchAbstract(self, _cmd);
    return _type;
}
- (NSUInteger)numberOfRanges { return _ranges ? _count : 1; }
- (NSRange)rangeAtIndex:(NSUInteger)idx
{
    if (!_ranges) FinchAbstract(self, _cmd);
    if (idx >= _count)
        FinchRaise(NSRangeException, "-[%s rangeAtIndex:]: index %lu out of bounds", object_getClassName(self), (unsigned long)idx);
    return _ranges[idx];
}
- (NSRange)rangeWithName:(NSString *)name
{
    if (!_regex) return NSMakeRange(NSNotFound, 0);
    NSUInteger group = [_regex _finchGroupNumberWithName:name];
    return group < _count ? _ranges[group] : NSMakeRange(NSNotFound, 0);
}
- (NSRegularExpression *)regularExpression { return _regex; }
- (NSDate *)date { return _date; }
- (NSTimeZone *)timeZone { return _timeZone; }
- (NSTimeInterval)duration { return _duration; }
- (NSURL *)URL { return _URL; }
- (NSString *)replacementString { return _replacement; }
- (NSString *)phoneNumber { return _phoneNumber; }
- (NSArray *)alternativeStrings { return _alternatives; }
- (NSArray *)grammarDetails { return _grammarDetails; }
- (NSDictionary *)components { return _components; }
- (NSOrthography *)orthography { return _orthography; }

- (NSTextCheckingResult *)resultByAdjustingRangesWithOffset:(NSInteger)offset
{
    if (!_ranges) return self;
    NSTextCheckingResult *r = [[[[self class] alloc] init] autorelease];
    r->_type = _type;
    r->_count = _count;
    r->_ranges = malloc(_count * sizeof(NSRange));
    for (NSUInteger i = 0; i < _count; i++) {
        NSRange g = _ranges[i];
        if (g.location != NSNotFound) {
            if (offset < 0 && (NSUInteger)-offset > g.location)
                FinchRaise(NSInvalidArgumentException, "-[%s resultByAdjustingRangesWithOffset:]: offset %ld invalid for range {%lu, %lu}",
                    object_getClassName(self), (long)offset, (unsigned long)g.location, (unsigned long)g.length);
            g.location = (NSUInteger)((NSInteger)g.location + offset);
        }
        r->_ranges[i] = g;
    }
    r->_regex = [_regex retain];
    r->_date = [_date copy];
    r->_timeZone = [_timeZone copy];
    r->_duration = _duration;
    r->_URL = [_URL copy];
    r->_replacement = [_replacement copy];
    r->_phoneNumber = [_phoneNumber copy];
    r->_alternatives = [_alternatives copy];
    r->_grammarDetails = [_grammarDetails copy];
    r->_components = [_components copy];
    r->_orthography = [_orthography copy];
    return r;
}

static const char *
class_name_for(NSTextCheckingType type)
{
    switch (type) {
    case NSTextCheckingTypeRegularExpression: return "NSSimpleRegularExpressionCheckingResult";
    case NSTextCheckingTypeLink: return "NSLinkCheckingResult";
    case NSTextCheckingTypeDate: return "NSDateCheckingResult";
    case NSTextCheckingTypeAddress: return "NSAddressCheckingResult";
    case NSTextCheckingTypePhoneNumber: return "NSPhoneNumberCheckingResult";
    case NSTextCheckingTypeSpelling: return "NSSpellCheckingResult";
    case NSTextCheckingTypeGrammar: return "NSGrammarCheckingResult";
    case NSTextCheckingTypeOrthography: return "NSOrthographyCheckingResult";
    case NSTextCheckingTypeTransitInformation: return "NSTransitInformationCheckingResult";
    case NSTextCheckingTypeReplacement: return "NSReplacementCheckingResult";
    case NSTextCheckingTypeCorrection: return "NSCorrectionCheckingResult";
    case NSTextCheckingTypeDash: return "NSDashCheckingResult";
    case NSTextCheckingTypeQuote: return "NSQuoteCheckingResult";
    default: return "NSSubstitutionCheckingResult";
    }
}

/* Apple's: "<NSSimpleRegularExpressionCheckingResult: 0x...>{5, 8}{<regex>}", with what
   each kind adds: a date and its end, a replacement and its alternatives. */
- (NSString *)description
{
    if (!_ranges) return [super description];
    NSMutableString *s = [NSMutableString stringWithFormat:@"<%s: %p>{%lu, %lu}", object_getClassName(self), self,
        (unsigned long)_ranges[0].location, (unsigned long)_ranges[0].length];
    switch (_type) {
    case NSTextCheckingTypeRegularExpression: [s appendFormat:@"{%@}", _regex]; break;
    case NSTextCheckingTypeLink: [s appendFormat:@"{%@}", _URL]; break;
    case NSTextCheckingTypePhoneNumber: [s appendFormat:@"{%@}", _phoneNumber]; break;
    case NSTextCheckingTypeOrthography: [s appendFormat:@"{%@}", _orthography]; break;
    case NSTextCheckingTypeDate:
        if (_duration > 0)
            [s appendFormat:@"{%@-%@}", _date, _date ? (id)[_date dateByAddingTimeInterval:_duration] : @""];
        else
            [s appendFormat:@"{%@}", _date];
        break;
    case NSTextCheckingTypeReplacement:
    case NSTextCheckingTypeDash:
    case NSTextCheckingTypeQuote: [s appendFormat:@"{%@}", _replacement]; break;
    case NSTextCheckingTypeCorrection: [s appendFormat:@"{%@}{%@}", _replacement, _alternatives]; break;
    default: break;
    }
    return s;
}

@end

/* MARK: - NSRegularExpression */

static NSError *
invalid(NSString *pattern)
{
    return [NSError errorWithDomain:NSCocoaErrorDomain code:NSFormattingError userInfo:@{ @"NSInvalidValue": pattern ? pattern : @"" }];
}

@implementation NSRegularExpression

+ (BOOL)supportsSecureCoding { return YES; }

+ (NSRegularExpression *)regularExpressionWithPattern:(NSString *)pattern options:(NSRegularExpressionOptions)options error:(NSError **)error
{
    return [[[self alloc] initWithPattern:pattern options:options error:error] autorelease];
}

- (instancetype)init { return [self initWithPattern:@"" options:0 error:NULL]; }

- (instancetype)initWithPattern:(NSString *)pattern options:(NSRegularExpressionOptions)options error:(NSError **)error
{
    if (!pattern) FinchRaise(NSInvalidArgumentException, "*** -[NSRegularExpression initWithPattern:options:error:]: nil argument");
    if ((self = [super init])) {
        CFErrorRef cfError = NULL;
        _internal = (void *)_CFRegularExpressionCreate(NULL, (CFStringRef)pattern, (CFOptionFlags)options, &cfError);
        if (cfError) CFRelease(cfError);
        if (!_internal) {
            if (error) *error = invalid(pattern);
            [self release];
            return nil;
        }
        _pattern = [pattern copy];
        _options = options;
    }
    return self;
}

- (void)dealloc
{
    if (_internal) CFRelease((CFTypeRef)_internal);   /* a CF object */
    [_pattern release];
    [super dealloc];
}

- (NSString *)pattern { return _pattern; }
- (NSRegularExpressionOptions)options { return _options; }
- (NSUInteger)numberOfCaptureGroups { return (NSUInteger)_CFRegularExpressionGetNumberOfCaptureGroups((_CFRegularExpressionRef)_internal); }

- (NSUInteger)_finchGroupNumberWithName:(NSString *)name
{
    CFIndex n = _CFRegularExpressionGetCaptureGroupNumberWithName((_CFRegularExpressionRef)_internal, (CFStringRef)name);
    return n < 0 ? NSNotFound : (NSUInteger)n;
}

+ (NSString *)escapedPatternForString:(NSString *)string
{
    return [(NSString *)_CFRegularExpressionCreateEscapedPattern((CFStringRef)string) autorelease];
}

- (id)copyWithZone:(NSZone *)zone { return [self retain]; }
- (BOOL)isEqual:(id)object
{
    if (object == self) return YES;
    if (![object isKindOfClass:[NSRegularExpression class]]) return NO;
    return [_pattern isEqualToString:[object pattern]] && _options == [object options];
}
- (NSUInteger)hash { return [_pattern hash] ^ _options; }

/* Apple's: "<NSRegularExpression: 0x...> pattern 0x<options>". */
- (NSString *)description
{
    return [NSString stringWithFormat:@"<%s: %p> %@ 0x%lx", object_getClassName(self), self, _pattern, (unsigned long)_options];
}

- (void)encodeWithCoder:(NSCoder *)coder
{
    [coder encodeObject:_pattern forKey:@"NSPattern"];
    [coder encodeInt64:(int64_t)_options forKey:@"NSOptions"];
}

- (instancetype)initWithCoder:(NSCoder *)coder
{
    NSString *pattern = [coder decodeObjectOfClass:[NSString class] forKey:@"NSPattern"];
    if (!pattern) { [self release]; return nil; }
    return [self initWithPattern:pattern options:(NSRegularExpressionOptions)[coder decodeInt64ForKey:@"NSOptions"] error:NULL];
}

@end

typedef struct {
    NSRegularExpression *regex;
    void (^block)(NSTextCheckingResult *, NSMatchingFlags, BOOL *);
} MatchContext;

static void
on_match(void *context, CFRange *ranges, CFIndex count, CFOptionFlags flags, Boolean *stop)
{
    MatchContext *m = context;
    NSTextCheckingResult *r = nil;
    if (ranges && count > 0) {
        NSRange *nr = malloc((size_t)count * sizeof(NSRange));
        for (CFIndex i = 0; i < count; i++)
            nr[i] = ranges[i].location == kCFNotFound ? NSMakeRange(NSNotFound, 0) : NSMakeRange((NSUInteger)ranges[i].location, (NSUInteger)ranges[i].length);
        r = [NSTextCheckingResult regularExpressionCheckingResultWithRanges:nr count:(NSUInteger)count regularExpression:m->regex];
        free(nr);
    }
    BOOL s = NO;
    @autoreleasepool {
        m->block(r, (NSMatchingFlags)flags, &s);
    }
    if (s) *stop = true;
}

@implementation NSRegularExpression (NSMatching)

static void
check_string_range(id self, SEL _cmd, NSString *string, NSRange range)
{
    if (!string) FinchRaise(NSInvalidArgumentException, "*** -[%s %s]: nil argument", object_getClassName(self), sel_getName(_cmd));
    if (range.location > [string length] || range.length > [string length] - range.location)
        FinchRaise(NSRangeException, "*** -[%s %s]: Range or index out of bounds", object_getClassName(self), sel_getName(_cmd));
}

- (void)enumerateMatchesInString:(NSString *)string options:(NSMatchingOptions)options range:(NSRange)range
                      usingBlock:(void (NS_NOESCAPE ^)(NSTextCheckingResult *, NSMatchingFlags, BOOL *))block
{
    check_string_range(self, _cmd, string, range);
    MatchContext m = { self, block };
    _CFRegularExpressionEnumerateMatchesInString((_CFRegularExpressionRef)_internal, (CFStringRef)string, (CFOptionFlags)options,
        CFRangeMake((CFIndex)range.location, (CFIndex)range.length), &m, on_match);
}

- (NSArray *)matchesInString:(NSString *)string options:(NSMatchingOptions)options range:(NSRange)range
{
    NSMutableArray *a = [NSMutableArray array];
    [self enumerateMatchesInString:string options:options & ~(NSMatchingReportProgress | NSMatchingReportCompletion) range:range
                        usingBlock:^(NSTextCheckingResult *r, NSMatchingFlags flags, BOOL *stop) { if (r) [a addObject:r]; }];
    return a;
}

- (NSUInteger)numberOfMatchesInString:(NSString *)string options:(NSMatchingOptions)options range:(NSRange)range
{
    __block NSUInteger n = 0;
    [self enumerateMatchesInString:string options:options & ~(NSMatchingReportProgress | NSMatchingReportCompletion) range:range
                        usingBlock:^(NSTextCheckingResult *r, NSMatchingFlags flags, BOOL *stop) { if (r) n++; }];
    return n;
}

- (NSTextCheckingResult *)firstMatchInString:(NSString *)string options:(NSMatchingOptions)options range:(NSRange)range
{
    __block NSTextCheckingResult *first = nil;
    [self enumerateMatchesInString:string options:options & ~(NSMatchingReportProgress | NSMatchingReportCompletion) range:range
                        usingBlock:^(NSTextCheckingResult *r, NSMatchingFlags flags, BOOL *stop) {
        if (r) { first = [r retain]; *stop = YES; }
    }];
    return [first autorelease];
}

- (NSRange)rangeOfFirstMatchInString:(NSString *)string options:(NSMatchingOptions)options range:(NSRange)range
{
    NSTextCheckingResult *r = [self firstMatchInString:string options:options range:range];
    return r ? [r range] : NSMakeRange(NSNotFound, 0);
}

@end

@implementation NSRegularExpression (NSReplacement)

/* $0-$99 for capture groups (as many digits as name a group), \ to escape. */
- (NSString *)replacementStringForResult:(NSTextCheckingResult *)result inString:(NSString *)string offset:(NSInteger)offset template:(NSString *)templ
{
    NSMutableString *out = [NSMutableString string];
    NSUInteger n = [templ length], groups = [result numberOfRanges];
    for (NSUInteger i = 0; i < n; i++) {
        unichar c = [templ characterAtIndex:i];
        if (c == '\\' && i + 1 < n) {
            [out appendFormat:@"%C", [templ characterAtIndex:++i]];
        } else if (c == '$' && i + 1 < n && [templ characterAtIndex:i + 1] >= '0' && [templ characterAtIndex:i + 1] <= '9') {
            NSUInteger group = (NSUInteger)([templ characterAtIndex:++i] - '0');
            while (i + 1 < n && [templ characterAtIndex:i + 1] >= '0' && [templ characterAtIndex:i + 1] <= '9') {
                NSUInteger more = group * 10 + (NSUInteger)([templ characterAtIndex:i + 1] - '0');
                if (more >= groups) break;
                group = more;
                i++;
            }
            if (group < groups) {
                NSRange r = [result rangeAtIndex:group];
                if (r.location != NSNotFound) {
                    r.location = (NSUInteger)((NSInteger)r.location + offset);
                    [out appendString:[string substringWithRange:r]];
                }
            }
        } else {
            [out appendFormat:@"%C", c];
        }
    }
    return out;
}

- (NSUInteger)replaceMatchesInString:(NSMutableString *)string options:(NSMatchingOptions)options range:(NSRange)range withTemplate:(NSString *)templ
{
    NSArray *matches = [self matchesInString:string options:options range:range];
    NSInteger offset = 0;
    NSString *original = [[string copy] autorelease];
    for (NSTextCheckingResult *r in matches) {
        NSString *rep = [self replacementStringForResult:r inString:original offset:0 template:templ];
        NSRange at = [r range];
        at.location = (NSUInteger)((NSInteger)at.location + offset);
        [string replaceCharactersInRange:at withString:rep];
        offset += (NSInteger)[rep length] - (NSInteger)[r range].length;
    }
    return [matches count];
}

- (NSString *)stringByReplacingMatchesInString:(NSString *)string options:(NSMatchingOptions)options range:(NSRange)range withTemplate:(NSString *)templ
{
    NSMutableString *m = [[string mutableCopy] autorelease];
    [self replaceMatchesInString:m options:options range:range withTemplate:templ];
    return [NSString stringWithString:m];
}

+ (NSString *)escapedTemplateForString:(NSString *)string
{
    NSMutableString *out = [NSMutableString string];
    for (NSUInteger i = 0; i < [string length]; i++) {
        unichar c = [string characterAtIndex:i];
        if (c == '$' || c == '\\') [out appendString:@"\\"];
        [out appendFormat:@"%C", c];
    }
    return out;
}

@end

/* MARK: - NSDataDetector */

/* Whether twelve digits have the check digit of FedEx's numbers. */
static BOOL
is_fedex_number(NSString *digits)
{
    static const int weights[] = { 3, 1, 7 };
    int sum = 0;
    if ([digits length] != 12)
        return NO;
    for (NSUInteger i = 0; i < 12; i++) {
        unichar c = [digits characterAtIndex:i];
        if (c < '0' || c > '9')
            return NO;
        if (i < 11)
            sum += (c - '0') * weights[i % 3];
    }
    return sum % 11 % 10 == [digits characterAtIndex:11] - '0';
}

@implementation NSDataDetector

/* Telephone numbers as they're written, on their own: not digits out of a longer number or a
 * code. In order: international (8 to 14 digits after the +, or 12 to 14 without it), North American with its area
 * code, vanity numbers, national ones starting with 0, and local ones (seven digits together
 * only where the text says they're a number). */
#define SEP "(?: ?[-./ ]? ?)"
static NSString *const FinchPhonePattern =
    @"(?<phone>(?<![\\p{L}\\p{N}$+]|\\d[-./]|\\d--)(?:"
     "\\+(?=(?:[ ().-]{0,3}\\d){8,14}(?![ .-]?\\d))\\d{1,4}[ .-]?(?:\\(\\d{1,4}\\)[ .-]?)?\\d{1,14}(?:[ .-]\\d{1,8}){0,6}"
     "|(?<!(?i:order) )[1-9]\\d{11,13}(?!\\d)"
     "|(?:1" SEP ")?(?:\\(\\d{3}\\)|\\d{3})" SEP "\\d{3}" SEP "\\d{4}\\d?"
     "|1-8(?:00|33|44|55|66|77|88)-(?=(?:-?[A-Z0-9]){7,}(?![A-Za-z0-9]))[A-Z0-9]+(?:-[A-Z0-9]+)*"
     "|0\\d{1,4}(?: \\d{2,4}){2,4}"
     "|\\d{3}-\\d{2}-\\d{4}"
     "|\\d{3}[-. ]\\d{4}\\d?"
     "|(?<=(?i:tel|phone|fax|cell|mobile)[: ]{1,2})\\d{7}"
     ")(?:,+\\d+)?(?![\\p{L}\\p{N}]|[-.]\\d)"
     "(?:,? \\(?(?i:x|ext\\.? ?|extension )(?<extension>\\d{1,6})(?![\\p{L}\\p{N}])\\)?)?)";
#undef SEP

static NSString *
detector_pattern(NSTextCheckingTypes types)
{
    NSMutableArray *alts = [NSMutableArray array];
    if (types & NSTextCheckingTypeLink) {
        [alts addObject:@"(?<email>[A-Za-z0-9._%+-]+@[A-Za-z0-9.-]+\\.[A-Za-z]{2,})"];
        [alts addObject:@"(?<url>(?:[A-Za-z][A-Za-z0-9+.-]*://|www\\.)[^\\s<>\"]+[^\\s<>\".,;:!()\\[\\]{}']\\?{0,1})"];
        /* a name alone, under the domains people write that way */
        [alts addObject:@"(?<site>(?<![A-Za-z0-9@._/-])(?:[A-Za-z0-9](?:[A-Za-z0-9-]*[A-Za-z0-9])?\\.)+"
                         "(?i:com|org|net|edu|gov|info|biz|at|au|be|br|ca|ch|cn|co|cz|de|dk|es|eu|fi|fr|gr|hk|hu|ie|il|in|io|is|it|jp|kr|"
                         "me|mx|nl|no|nz|pl|pt|ro|ru|se|sg|tr|tv|tw|ua|uk|us|za)"
                         "(?![A-Za-z0-9-]|\\.[A-Za-z0-9])(?::\\d+)?(?:/(?:[^\\s<>\"]*[^\\s<>\".,;:!?)\\]'])?)?)"];
    }
    if (types & NSTextCheckingTypePhoneNumber)
        [alts addObject:FinchPhonePattern];
    return [alts count] ? [alts componentsJoinedByString:@"|"] : @"(?!)";
}

+ (NSDataDetector *)dataDetectorWithTypes:(NSTextCheckingTypes)checkingTypes error:(NSError **)error
{
    return [[[self alloc] initWithTypes:checkingTypes error:error] autorelease];
}

- (instancetype)initWithTypes:(NSTextCheckingTypes)checkingTypes error:(NSError **)error
{
    if ((self = [super initWithPattern:detector_pattern(checkingTypes) options:0 error:error])) _types = checkingTypes;
    return self;
}

- (instancetype)initWithPattern:(NSString *)pattern options:(NSRegularExpressionOptions)options error:(NSError **)error
{
    return [super initWithPattern:pattern options:options error:error];
}

- (NSTextCheckingTypes)checkingTypes { return _types; }

- (void)enumerateMatchesInString:(NSString *)string options:(NSMatchingOptions)options range:(NSRange)range
                      usingBlock:(void (NS_NOESCAPE ^)(NSTextCheckingResult *, NSMatchingFlags, BOOL *))block
{
    NSUInteger email = [self _finchGroupNumberWithName:@"email"], url = [self _finchGroupNumberWithName:@"url"];
    NSUInteger site = [self _finchGroupNumberWithName:@"site"];
    NSUInteger phone = [self _finchGroupNumberWithName:@"phone"], extension = [self _finchGroupNumberWithName:@"extension"];
    if (_types & (NSTextCheckingTypeDate | NSTextCheckingTypeAddress | NSTextCheckingTypeTransitInformation)) {
        [self _finchEnumerateAllInString:string options:options range:range usingBlock:block];
        return;
    }
    [super enumerateMatchesInString:string options:options range:range usingBlock:^(NSTextCheckingResult *r, NSMatchingFlags flags, BOOL *stop) {
        NSTextCheckingResult *out = nil;
        if (r) {
            NSUInteger groups = [r numberOfRanges];
            NSString *text = [string substringWithRange:[r range]];
            if (email != NSNotFound && email < groups && [r rangeAtIndex:email].location != NSNotFound) {
                out = [NSTextCheckingResult linkCheckingResultWithRange:[r range] URL:[NSURL URLWithString:[@"mailto:" stringByAppendingString:text]]];
            } else if (url != NSNotFound && url < groups && [r rangeAtIndex:url].location != NSNotFound) {
                /* a closing bracket is the address's when its opening one is */
                NSRange all = [r range];
                while (NSMaxRange(all) < NSMaxRange(range)) {
                    unichar c = [string characterAtIndex:NSMaxRange(all)];
                    NSString *open = c == ')' ? @"(" : c == ']' ? @"[" : c == '}' ? @"{" : nil;
                    if (!open || [text rangeOfString:open].location == NSNotFound) break;
                    all.length++;
                    text = [string substringWithRange:all];
                }
                NSString *u = [text hasPrefix:@"www."] ? [@"http://" stringByAppendingString:text] : text;
                out = [NSTextCheckingResult linkCheckingResultWithRange:all URL:[NSURL URLWithString:u]];
            } else if (site != NSNotFound && site < groups && [r rangeAtIndex:site].location != NSNotFound) {
                out = [NSTextCheckingResult linkCheckingResultWithRange:[r range] URL:[NSURL URLWithString:[@"http://" stringByAppendingString:text]]];
            } else if (phone != NSNotFound && phone < groups && [r rangeAtIndex:phone].location != NSNotFound) {
                /* (twelve digits may be a parcel's instead, unless the text says) */
                if (is_fedex_number(text)) {
                    NSRange before = NSMakeRange([r range].location - MIN([r range].location, 9), MIN([r range].location, 9));
                    if ([string rangeOfString:@"(?:tel|phone|fax|cell|mobile)[: ]{1,2}$" options:NSRegularExpressionSearch | NSCaseInsensitiveSearch
                                        range:before].location == NSNotFound)
                        return;
                }
                /* (the number to dial: a trunk "(0)" isn't, and an extension follows a semicolon) */
                NSRange ext = [r rangeAtIndex:extension];
                NSString *number = text;
                if (ext.location != NSNotFound) {
                    NSRange word = [text rangeOfString:@",? \\(?[xe][a-z.]* ?[0-9]+\\)?$" options:NSRegularExpressionSearch | NSCaseInsensitiveSearch];
                    number = [NSString stringWithFormat:@"%@;%@", [text substringToIndex:word.location], [string substringWithRange:ext]];
                }
                if ([number hasPrefix:@"+"]) number = [number stringByReplacingOccurrencesOfString:@"(0)" withString:@""];
                out = [NSTextCheckingResult phoneNumberCheckingResultWithRange:[r range] phoneNumber:number];
            }
        }
        if (out || !r) block(out, flags, stop);
    }];
}

/* Links and phone numbers come from the pattern, dates, addresses and flights from
   NSDataDetectorFinder.m. A link takes precedence over them, and they over a phone number. */
- (void)_finchEnumerateAllInString:(NSString *)string options:(NSMatchingOptions)options range:(NSRange)range
                        usingBlock:(void (NS_NOESCAPE ^)(NSTextCheckingResult *, NSMatchingFlags, BOOL *))block
{
    NSMutableArray<NSTextCheckingResult *> *results = [NSMutableArray array];
    NSMutableIndexSet *links = [NSMutableIndexSet indexSet], *others = [NSMutableIndexSet indexSet];
    NSTextCheckingTypes patterned = _types & (NSTextCheckingTypeLink | NSTextCheckingTypePhoneNumber);
    NSArray<NSTextCheckingResult *> *plain =
        patterned ? [[NSDataDetector dataDetectorWithTypes:patterned error:NULL] matchesInString:string options:options & ~(NSMatchingOptions)NSMatchingAnchored range:range]
                  : @[];
    for (NSTextCheckingResult *r in plain)
        if ([r resultType] == NSTextCheckingTypeLink) [links addIndexesInRange:[r range]];
    for (NSDictionary *found in [NSDataDetector _finchFind:string range:range types:_types taken:links now:nil timeZone:nil]) {
        NSRange where = [found[@"range"] rangeValue];
        NSTextCheckingType type = [found[@"type"] unsignedLongLongValue];
        NSTextCheckingResult *r;
        if (type == NSTextCheckingTypeAddress) {
            r = [NSTextCheckingResult addressCheckingResultWithRange:where components:found[@"components"]];
        } else if (type == NSTextCheckingTypeTransitInformation) {
            NSDictionary *parts = @{ NSTextCheckingFlightKey : [string substringWithRange:[found[@"flight"] rangeValue]] };
            r = [NSTextCheckingResult transitInformationCheckingResultWithRange:where components:parts];
        } else {
            NSDate *start = found[@"start"], *end = found[@"end"];
            if (!start) continue; /* ("until March 5", when that is past) */
            r = [NSTextCheckingResult dateCheckingResultWithRange:where date:start timeZone:found[@"startZone"]
                                                         duration:end ? [end timeIntervalSinceDate:start] : 0];
        }
        [results addObject:r];
        [others addIndexesInRange:where];
    }
    for (NSTextCheckingResult *r in plain)
        if ([r resultType] == NSTextCheckingTypeLink || ![others intersectsIndexesInRange:[r range]]) [results addObject:r];
    [results sortUsingComparator:^NSComparisonResult(NSTextCheckingResult *a, NSTextCheckingResult *b) {
        return [a range].location < [b range].location ? NSOrderedAscending : [a range].location > [b range].location ? NSOrderedDescending : NSOrderedSame;
    }];
    BOOL stop = NO;
    for (NSTextCheckingResult *r in results) {
        if ((options & NSMatchingAnchored) && [r range].location != range.location) break;
        block(r, 0, &stop);
        if (stop) return;
    }
    if (options & NSMatchingReportCompletion) block(nil, NSMatchingCompleted, &stop);
}

- (void)encodeWithCoder:(NSCoder *)coder { [coder encodeInt64:(int64_t)_types forKey:@"NSTypes"]; }
- (instancetype)initWithCoder:(NSCoder *)coder { return [self initWithTypes:(NSTextCheckingTypes)[coder decodeInt64ForKey:@"NSTypes"] error:NULL]; }

@end

/* MARK: - NSString's regular-expression search */

NSRange
FinchRegexRange(NSString *string, NSString *pattern, NSStringCompareOptions mask, NSRange range)
{
    NSRegularExpressionOptions opts = (mask & NSCaseInsensitiveSearch) ? NSRegularExpressionCaseInsensitive : 0;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:opts error:NULL];
    if (!re) return NSMakeRange(NSNotFound, 0);
    NSMatchingOptions m = (mask & NSAnchoredSearch) ? NSMatchingAnchored : 0;
    if (mask & NSBackwardsSearch) {
        NSArray *all = [re matchesInString:string options:m range:range];
        return [all count] ? [[all lastObject] range] : NSMakeRange(NSNotFound, 0);
    }
    return [re rangeOfFirstMatchInString:string options:m range:range];
}

NSUInteger
FinchRegexReplace(NSMutableString *string, NSString *pattern, NSString *templ, NSStringCompareOptions mask, NSRange range)
{
    NSRegularExpressionOptions opts = (mask & NSCaseInsensitiveSearch) ? NSRegularExpressionCaseInsensitive : 0;
    NSRegularExpression *re = [NSRegularExpression regularExpressionWithPattern:pattern options:opts error:NULL];
    if (!re) return 0;
    return [re replaceMatchesInString:string options:(mask & NSAnchoredSearch) ? NSMatchingAnchored : 0 range:range withTemplate:templ];
}
