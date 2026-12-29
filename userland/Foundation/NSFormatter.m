/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * NSFormatter, NSDateFormatter and NSNumberFormatter
 * (docs/design/FOUNDATION.md), against the SDK's declarations, over
 * CFDateFormatter and CFNumberFormatter (ICU underneath, as Apple's). A CF
 * formatter's style is fixed when it's made, so these keep their settings
 * and make the CF formatter again when the style or locale changes.
 */
#import <Foundation/Foundation.h>
#include <pthread.h>

#include "Foundation_Finch.h"

/* Threads may share a formatter (as on macOS): each has a lock, held while its CF formatter is made, used or
   dropped. Recursive, as one method asks another. */
static void
lock_init(pthread_mutex_t *m)
{
    pthread_mutexattr_t a;
    pthread_mutexattr_init(&a);
    pthread_mutexattr_settype(&a, PTHREAD_MUTEX_RECURSIVE);
    pthread_mutex_init(m, &a);
    pthread_mutexattr_destroy(&a);
}
static pthread_mutex_t *
lock_take(pthread_mutex_t *m)
{
    pthread_mutex_lock(m);
    return m;
}
static void
lock_leave(pthread_mutex_t **m)
{
    pthread_mutex_unlock(*m);
}
#define HOLD(object) pthread_mutex_t *held __attribute__((cleanup(lock_leave), unused)) = lock_take(&(object)->_lock)

@implementation NSFormatter
/* (Apple's words for it) */
- (NSString *)stringForObjectValue:(id)obj
{
    [NSException raise:NSInvalidArgumentException format:@"*** -stringForObjectValue: cannot be sent to an abstract object of class %@: Create a concrete instance!",
                       NSStringFromClass([self class])];
    return nil;
}
- (NSAttributedString *)attributedStringForObjectValue:(id)obj withDefaultAttributes:(NSDictionary *)attrs { return nil; }
- (NSString *)editingStringForObjectValue:(id)obj { return [self stringForObjectValue:obj]; }
- (BOOL)getObjectValue:(out id *)obj forString:(NSString *)string errorDescription:(out NSString **)error { FinchAbstract(self, _cmd); }
- (BOOL)isPartialStringValid:(NSString *)partial newEditingString:(NSString **)newString errorDescription:(NSString **)error { return YES; }
- (BOOL)isPartialStringValid:(NSString **)partialStringPtr proposedSelectedRange:(NSRangePointer)proposedSelRangePtr
              originalString:(NSString *)origString originalSelectedRange:(NSRange)origSelRange errorDescription:(NSString **)error
{
    (void)proposedSelRangePtr; (void)origString; (void)origSelRange;
    NSString *replacement = nil;
    BOOL valid = [self isPartialStringValid:partialStringPtr ? *partialStringPtr : nil newEditingString:&replacement errorDescription:error];
    if (!valid && replacement && partialStringPtr) *partialStringPtr = replacement;
    return valid;
}
- (id)copyWithZone:(NSZone *)zone { return [self retain]; }
- (instancetype)initWithCoder:(NSCoder *)c { return [self init]; }
- (void)encodeWithCoder:(NSCoder *)c { }
@end

/* MARK: - NSDateFormatter */

@implementation NSDateFormatter {
    CFDateFormatterRef _f;
    pthread_mutex_t _lock;
    NSLocale *_locale;
    NSTimeZone *_timeZone;
    NSCalendar *_calendar;
    NSString *_format;
    NSDateFormatterStyle _dateStyle, _timeStyle;
    NSDateFormatterBehavior _behavior;
    BOOL _lenient, _relative;
    NSDate *_defaultDate;
    NSMutableDictionary *_properties;   /* CF property -> value, re-applied after remaking */
    BOOL _calendarFormat, _naturalLanguage;   /* made with a %-format, as NSCalendarDate's */
}

- (instancetype)init
{
    if ((self = [super init])) {
        lock_init(&_lock);
        _properties = [[NSMutableDictionary alloc] init];
    }
    return self;
}

- (void)dealloc
{
    if (_f) CFRelease(_f);
    pthread_mutex_destroy(&_lock);
    [_locale release];
    [_timeZone release];
    [_calendar release];
    [_format release];
    [_defaultDate release];
    [_properties release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone
{
    HOLD(self);
    NSDateFormatter *c = [[NSDateFormatter alloc] init];
    c->_locale = [_locale retain];
    c->_timeZone = [_timeZone retain];
    c->_calendar = [_calendar copy];
    c->_format = [_format copy];
    c->_dateStyle = _dateStyle;
    c->_timeStyle = _timeStyle;
    c->_lenient = _lenient;
    c->_defaultDate = [_defaultDate retain];
    c->_calendarFormat = _calendarFormat;
    c->_naturalLanguage = _naturalLanguage;
    [c->_properties addEntriesFromDictionary:_properties];
    return c;
}

- (void)_finchInvalidate
{
    HOLD(self);
    if (_f) CFRelease(_f);
    _f = NULL;
}

- (CFDateFormatterRef)_finchFormatter
{
    HOLD(self);
    if (_f) return _f;
    CFLocaleRef l = (CFLocaleRef)(_locale ? [_locale retain] : [[NSLocale currentLocale] retain]);
    _f = CFDateFormatterCreate(NULL, l, (CFDateFormatterStyle)_dateStyle, (CFDateFormatterStyle)_timeStyle);
    CFRelease(l);
    CFTimeZoneRef tz = (CFTimeZoneRef)(_timeZone ? _timeZone : [NSTimeZone defaultTimeZone]);
    CFDateFormatterSetProperty(_f, kCFDateFormatterTimeZone, tz);
    if (_calendar) CFDateFormatterSetProperty(_f, kCFDateFormatterCalendar, (CFCalendarRef)_calendar);
    if (_lenient) CFDateFormatterSetProperty(_f, kCFDateFormatterIsLenient, kCFBooleanTrue);
    for (NSString *k in _properties) CFDateFormatterSetProperty(_f, (CFStringRef)k, (CFTypeRef)[_properties objectForKey:k]);
    if (_format) CFDateFormatterSetFormat(_f, (CFStringRef)_format);
    return _f;
}

/* The 10.0 formatter: a format like strftime's, in the system's time zone, and dates in
   words if asked. */
- (id)initWithDateFormat:(NSString *)format allowNaturalLanguage:(BOOL)flag
{
    if ((self = [self init])) {
        _format = [format ? format : @"%m/%d/%y" copy];
        _behavior = NSDateFormatterBehavior10_0;
        _calendarFormat = YES;
        _naturalLanguage = flag;
    }
    return self;
}
- (BOOL)allowsNaturalLanguage { return _naturalLanguage; }

- (NSString *)stringFromDate:(NSDate *)date
{
    HOLD(self);
    if (!date) return nil;
    if (_calendarFormat) return [date descriptionWithCalendarFormat:_format timeZone:[NSTimeZone systemTimeZone] locale:nil];
    return [(id)CFDateFormatterCreateStringWithDate(NULL, [self _finchFormatter], (CFDateRef)date) autorelease];
}

- (NSDate *)dateFromString:(NSString *)string
{
    HOLD(self);
    if (!string) return nil;
    if (_calendarFormat) {
        NSDate *date = [NSCalendarDate dateWithString:string calendarFormat:_format];
        return date || !_naturalLanguage ? date : [NSDate dateWithNaturalLanguageString:string];
    }
    CFRange r = CFRangeMake(0, CFStringGetLength((CFStringRef)string));
    CFAbsoluteTime at;
    if (!CFDateFormatterGetAbsoluteTimeFromString([self _finchFormatter], (CFStringRef)string, &r, &at)) return nil;
    if (r.length != CFStringGetLength((CFStringRef)string)) return nil;   /* the whole string must parse */
    return [NSDate dateWithTimeIntervalSinceReferenceDate:at];
}

- (NSString *)stringForObjectValue:(id)obj { return [obj isKindOfClass:[NSDate class]] ? [self stringFromDate:obj] : nil; }
- (BOOL)getObjectValue:(out id *)obj forString:(NSString *)string errorDescription:(out NSString **)error
{
    if (_calendarFormat && string && ![string length]) {   /* (no date, but no error) */
        if (obj) *obj = nil;
        return YES;
    }
    NSDate *d = [self dateFromString:string];
    if (obj) *obj = d;
    if (!d && error) *error = @"Error";
    return d != nil;
}

- (BOOL)getObjectValue:(out id *)obj forString:(NSString *)string range:(inout NSRange *)rangep error:(out NSError **)error
{
    HOLD(self);
    if (!rangep) {
        NSDate *date = [self dateFromString:string];
        if (obj) *obj = date;
        return date != nil;
    }
    CFRange r = CFRangeMake((CFIndex)rangep->location, (CFIndex)rangep->length);
    CFAbsoluteTime at;
    if (!CFDateFormatterGetAbsoluteTimeFromString([self _finchFormatter], (CFStringRef)string, &r, &at)) return NO;
    *rangep = NSMakeRange((NSUInteger)r.location, (NSUInteger)r.length);
    if (obj) *obj = [NSDate dateWithTimeIntervalSinceReferenceDate:at];
    return YES;
}

+ (NSString *)localizedStringFromDate:(NSDate *)date dateStyle:(NSDateFormatterStyle)ds timeStyle:(NSDateFormatterStyle)ts
{
    NSDateFormatter *f = [[[NSDateFormatter alloc] init] autorelease];
    [f setDateStyle:ds];
    [f setTimeStyle:ts];
    return [f stringFromDate:date];
}

+ (NSString *)dateFormatFromTemplate:(NSString *)tmplate options:(NSUInteger)opts locale:(NSLocale *)locale
{
    return [(id)CFDateFormatterCreateDateFormatFromTemplate(NULL, (CFStringRef)tmplate, opts, (CFLocaleRef)locale) autorelease];
}

- (void)setLocalizedDateFormatFromTemplate:(NSString *)tmplate
{
    [self setDateFormat:[NSDateFormatter dateFormatFromTemplate:tmplate options:0 locale:[self locale]]];
}

+ (NSDateFormatterBehavior)defaultFormatterBehavior { return NSDateFormatterBehavior10_4; }
+ (void)setDefaultFormatterBehavior:(NSDateFormatterBehavior)b { }
- (NSDateFormatterBehavior)formatterBehavior { return _behavior; }
- (void)setFormatterBehavior:(NSDateFormatterBehavior)b { _behavior = b; }

- (NSString *)dateFormat
{
    HOLD(self);
    return [[(_format ? _format : (NSString *)CFDateFormatterGetFormat([self _finchFormatter])) retain] autorelease];
}
- (void)setDateFormat:(NSString *)fmt
{
    HOLD(self);
    NSString *o = _format;
    _format = [fmt copy];
    [o release];
    [self _finchInvalidate];
}

- (NSDateFormatterStyle)dateStyle { return _dateStyle; }
- (void)setDateStyle:(NSDateFormatterStyle)s
{
    HOLD(self);
    _dateStyle = s;
    [_format release];
    _format = nil;
    [self _finchInvalidate];
}
- (NSDateFormatterStyle)timeStyle { return _timeStyle; }
- (void)setTimeStyle:(NSDateFormatterStyle)s
{
    HOLD(self);
    _timeStyle = s;
    [_format release];
    _format = nil;
    [self _finchInvalidate];
}

- (NSLocale *)locale { HOLD(self); return _locale ? [[_locale retain] autorelease] : [NSLocale currentLocale]; }
- (void)setLocale:(NSLocale *)l
{
    HOLD(self);
    NSLocale *o = _locale;
    _locale = [l retain];
    [o release];
    [self _finchInvalidate];
}
- (NSTimeZone *)timeZone { HOLD(self); return _timeZone ? [[_timeZone retain] autorelease] : [NSTimeZone defaultTimeZone]; }
- (void)setTimeZone:(NSTimeZone *)tz
{
    HOLD(self);
    NSTimeZone *o = _timeZone;
    _timeZone = [tz retain];
    [o release];
    [self _finchInvalidate];
}
- (NSCalendar *)calendar { HOLD(self); return _calendar ? [[_calendar retain] autorelease] : [(id)CFDateFormatterCopyProperty([self _finchFormatter], kCFDateFormatterCalendar) autorelease]; }
- (void)setCalendar:(NSCalendar *)c
{
    HOLD(self);
    NSCalendar *o = _calendar;
    _calendar = [c copy];
    [o release];
    [self _finchInvalidate];
}
- (BOOL)isLenient { return _lenient; }
- (void)setLenient:(BOOL)b { HOLD(self); _lenient = b; [self _finchInvalidate]; }
- (BOOL)doesRelativeDateFormatting { return _relative; }
- (void)setDoesRelativeDateFormatting:(BOOL)b { _relative = b; }
- (BOOL)generatesCalendarDates { return NO; }
- (void)setGeneratesCalendarDates:(BOOL)b { }
- (NSDate *)defaultDate { return _defaultDate; }
- (void)setDefaultDate:(NSDate *)d { NSDate *o = _defaultDate; _defaultDate = [d retain]; [o release]; }
- (NSDate *)twoDigitStartDate { HOLD(self); return [(id)CFDateFormatterCopyProperty([self _finchFormatter], kCFDateFormatterTwoDigitStartDate) autorelease]; }
- (void)setTwoDigitStartDate:(NSDate *)d { HOLD(self); [_properties setObject:d forKey:(id)kCFDateFormatterTwoDigitStartDate]; [self _finchInvalidate]; }

#define PROPERTY(get, Set, key) \
    - (id)get { HOLD(self); return [(id)CFDateFormatterCopyProperty([self _finchFormatter], key) autorelease]; } \
    - (void)set##Set:(id)v { HOLD(self); if (v) [_properties setObject:v forKey:(id)key]; else [_properties removeObjectForKey:(id)key]; [self _finchInvalidate]; }
PROPERTY(eraSymbols, EraSymbols, kCFDateFormatterEraSymbols)
PROPERTY(longEraSymbols, LongEraSymbols, kCFDateFormatterLongEraSymbols)
PROPERTY(monthSymbols, MonthSymbols, kCFDateFormatterMonthSymbols)
PROPERTY(shortMonthSymbols, ShortMonthSymbols, kCFDateFormatterShortMonthSymbols)
PROPERTY(veryShortMonthSymbols, VeryShortMonthSymbols, kCFDateFormatterVeryShortMonthSymbols)
PROPERTY(standaloneMonthSymbols, StandaloneMonthSymbols, kCFDateFormatterStandaloneMonthSymbols)
PROPERTY(shortStandaloneMonthSymbols, ShortStandaloneMonthSymbols, kCFDateFormatterShortStandaloneMonthSymbols)
PROPERTY(veryShortStandaloneMonthSymbols, VeryShortStandaloneMonthSymbols, kCFDateFormatterVeryShortStandaloneMonthSymbols)
PROPERTY(weekdaySymbols, WeekdaySymbols, kCFDateFormatterWeekdaySymbols)
PROPERTY(shortWeekdaySymbols, ShortWeekdaySymbols, kCFDateFormatterShortWeekdaySymbols)
PROPERTY(veryShortWeekdaySymbols, VeryShortWeekdaySymbols, kCFDateFormatterVeryShortWeekdaySymbols)
PROPERTY(standaloneWeekdaySymbols, StandaloneWeekdaySymbols, kCFDateFormatterStandaloneWeekdaySymbols)
PROPERTY(shortStandaloneWeekdaySymbols, ShortStandaloneWeekdaySymbols, kCFDateFormatterShortStandaloneWeekdaySymbols)
PROPERTY(veryShortStandaloneWeekdaySymbols, VeryShortStandaloneWeekdaySymbols, kCFDateFormatterVeryShortStandaloneWeekdaySymbols)
PROPERTY(quarterSymbols, QuarterSymbols, kCFDateFormatterQuarterSymbols)
PROPERTY(shortQuarterSymbols, ShortQuarterSymbols, kCFDateFormatterShortQuarterSymbols)
PROPERTY(standaloneQuarterSymbols, StandaloneQuarterSymbols, kCFDateFormatterStandaloneQuarterSymbols)
PROPERTY(shortStandaloneQuarterSymbols, ShortStandaloneQuarterSymbols, kCFDateFormatterShortStandaloneQuarterSymbols)
PROPERTY(AMSymbol, AMSymbol, kCFDateFormatterAMSymbol)
PROPERTY(PMSymbol, PMSymbol, kCFDateFormatterPMSymbol)
PROPERTY(gregorianStartDate, GregorianStartDate, kCFDateFormatterGregorianStartDate)
#undef PROPERTY

@end

/* MARK: - NSNumberFormatter */

@implementation NSNumberFormatter {
    CFNumberFormatterRef _f;
    pthread_mutex_t _lock;
    NSLocale *_locale;
    NSNumberFormatterStyle _style;
    NSString *_positiveFormat, *_negativeFormat;
    NSNumberFormatterBehavior _behavior;
    NSMutableDictionary *_properties;
    NSNumber *_minimum, *_maximum;
    BOOL _allowsFloats, _generatesDecimal, _unlocalizedFormat;
    NSString *_nilSymbol, *_positiveInfinitySymbol, *_negativeInfinitySymbol;
}

- (instancetype)init
{
    if ((self = [super init])) {
        lock_init(&_lock);
        _properties = [[NSMutableDictionary alloc] init];
        _allowsFloats = YES;
        _nilSymbol = @"";
        _positiveInfinitySymbol = @"+∞";
        _negativeInfinitySymbol = @"-∞";
    }
    return self;
}

- (void)dealloc
{
    if (_f) CFRelease(_f);
    pthread_mutex_destroy(&_lock);
    [_locale release];
    [_positiveFormat release];
    [_negativeFormat release];
    [_properties release];
    [_minimum release];
    [_maximum release];
    [_nilSymbol release];
    [_positiveInfinitySymbol release];
    [_negativeInfinitySymbol release];
    [_textAttributesForZero release];
    [_textAttributesForNil release];
    [_textAttributesForNotANumber release];
    [_textAttributesForPositiveInfinity release];
    [_textAttributesForNegativeInfinity release];
    [_textAttributesForPositiveValues release];
    [_textAttributesForNegativeValues release];
    [super dealloc];
}

- (id)copyWithZone:(NSZone *)zone
{
    HOLD(self);
    NSNumberFormatter *c = [[NSNumberFormatter alloc] init];
    c->_locale = [_locale retain];
    c->_style = _style;
    c->_positiveFormat = [_positiveFormat copy];
    c->_negativeFormat = [_negativeFormat copy];
    [c->_properties addEntriesFromDictionary:_properties];
    c->_minimum = [_minimum retain];
    c->_maximum = [_maximum retain];
    c->_allowsFloats = _allowsFloats;
    c->_generatesDecimal = _generatesDecimal;
    c->_unlocalizedFormat = _unlocalizedFormat;
    [c setPositiveInfinitySymbol:_positiveInfinitySymbol];
    [c setNegativeInfinitySymbol:_negativeInfinitySymbol];
    [c->_nilSymbol release];
    c->_nilSymbol = [_nilSymbol copy];
    c.textAttributesForZero = self.textAttributesForZero;
    c.textAttributesForNil = self.textAttributesForNil;
    c.textAttributesForNotANumber = self.textAttributesForNotANumber;
    c.textAttributesForPositiveInfinity = self.textAttributesForPositiveInfinity;
    c.textAttributesForNegativeInfinity = self.textAttributesForNegativeInfinity;
    c.textAttributesForPositiveValues = self.textAttributesForPositiveValues;
    c.textAttributesForNegativeValues = self.textAttributesForNegativeValues;
    return c;
}

- (void)_finchInvalidate
{
    HOLD(self);
    if (_f) CFRelease(_f);
    _f = NULL;
}

- (CFNumberFormatterRef)_finchFormatter
{
    HOLD(self);
    if (_f) return _f;
    CFLocaleRef l = (CFLocaleRef)(_locale ? [_locale retain] : [[NSLocale currentLocale] retain]);
    _f = CFNumberFormatterCreate(NULL, l, (CFNumberFormatterStyle)_style);
    CFRelease(l);
    for (NSString *k in _properties) CFNumberFormatterSetProperty(_f, (CFStringRef)k, (CFTypeRef)[_properties objectForKey:k]);
    if (_positiveFormat || _negativeFormat) {
        NSString *fmt = _negativeFormat ? [NSString stringWithFormat:@"%@;%@", _positiveFormat ? _positiveFormat : (NSString *)CFNumberFormatterGetFormat(_f), _negativeFormat]
                                        : _positiveFormat;
        CFNumberFormatterSetFormat(_f, (CFStringRef)fmt);
    }
    return _f;
}

- (NSString *)stringFromNumber:(NSNumber *)number
{
    HOLD(self);
    if (!number) return nil;
    double v = [number doubleValue];
    if (isinf(v) && (v > 0 ? _positiveInfinitySymbol : _negativeInfinitySymbol)) return v > 0 ? _positiveInfinitySymbol : _negativeInfinitySymbol;
    return [(id)CFNumberFormatterCreateStringWithNumber(NULL, [self _finchFormatter], (CFNumberRef)number) autorelease];
}

- (NSNumber *)numberFromString:(NSString *)string
{
    HOLD(self);
    if (!string) return nil;
    CFRange r = CFRangeMake(0, CFStringGetLength((CFStringRef)string));
    CFNumberRef n = CFNumberFormatterCreateNumberFromString(NULL, [self _finchFormatter], (CFStringRef)string, &r,
        _allowsFloats ? 0 : kCFNumberFormatterParseIntegersOnly);
    if (!n) return nil;
    if (r.length != CFStringGetLength((CFStringRef)string)) { CFRelease(n); return nil; }
    NSNumber *num = [(id)n autorelease];
    if ((_minimum && [num compare:_minimum] == NSOrderedAscending) || (_maximum && [num compare:_maximum] == NSOrderedDescending)) return nil;
    return num;
}

- (NSString *)stringForObjectValue:(id)obj { return !obj ? _nilSymbol : [obj isKindOfClass:[NSNumber class]] ? [self stringFromNumber:obj] : nil; }
- (BOOL)getObjectValue:(out id *)obj forString:(NSString *)string errorDescription:(out NSString **)error
{
    NSNumber *n = [self numberFromString:string];
    if (obj) *obj = n;
    if (!n && error) *error = @"Error";
    return n != nil;
}

/* The number at the start of the range, which becomes what was read. Empty text is no
   number, without an error. */
- (BOOL)getObjectValue:(out id *)obj forString:(NSString *)string range:(inout NSRange *)rangep error:(out NSError **)error
{
    HOLD(self);
    CFRange r = rangep ? CFRangeMake((CFIndex)rangep->location, (CFIndex)rangep->length) : CFRangeMake(0, (CFIndex)[string length]);
    if (![string length]) {
        if (obj) *obj = nil;
        return YES;
    }
    CFNumberRef n = CFNumberFormatterCreateNumberFromString(NULL, [self _finchFormatter], (CFStringRef)string, &r,
        _allowsFloats ? 0 : kCFNumberFormatterParseIntegersOnly);
    NSNumber *num = [(id)n autorelease];
    if (num && rangep) *rangep = NSMakeRange((NSUInteger)r.location, (NSUInteger)r.length);
    BOOL small = num && _minimum && [num compare:_minimum] == NSOrderedAscending;
    BOOL large = num && _maximum && [num compare:_maximum] == NSOrderedDescending;
    if (!num || small || large) {
        if (error) {
            NSMutableDictionary *info = [NSMutableDictionary dictionaryWithObject:num ? [self stringFromNumber:num] : string forKey:@"NSInvalidValue"];
            if (small) info[@"NSMinimumValidValue"] = _minimum;
            if (large) info[@"NSMaximumValidValue"] = _maximum;
            *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSFormattingError userInfo:info];
        }
        return NO;
    }
    if (obj) *obj = num;
    return YES;
}

/* The text with the attributes for its kind of number over the default ones. */
- (NSAttributedString *)attributedStringForObjectValue:(id)obj withDefaultAttributes:(NSDictionary *)attrs
{
    NSString *text = obj ? [self stringForObjectValue:obj] : _nilSymbol;
    if (!text) return nil;
    double v = [obj doubleValue];
    NSDictionary *own = !obj ? self.textAttributesForNil : isnan(v) ? self.textAttributesForNotANumber : v == 0 ? self.textAttributesForZero
        : isinf(v) ? (v > 0 ? self.textAttributesForPositiveInfinity : self.textAttributesForNegativeInfinity)
        : v > 0 ? self.textAttributesForPositiveValues : self.textAttributesForNegativeValues;
    NSMutableDictionary *all = [NSMutableDictionary dictionaryWithDictionary:attrs ? attrs : @{}];
    if (own) [all addEntriesFromDictionary:own];
    return [[[NSAttributedString alloc] initWithString:text attributes:all] autorelease];
}

/* The 10.0 names of the grouping, the symbols with their attributes, and the rounding. */
- (BOOL)hasThousandSeparators { return [self usesGroupingSeparator]; }
- (void)setHasThousandSeparators:(BOOL)b { [self setUsesGroupingSeparator:b]; }
- (NSString *)thousandSeparator { return [self groupingSeparator]; }
- (void)setThousandSeparator:(NSString *)s { [self setGroupingSeparator:s]; }
- (BOOL)localizesFormat { return !_unlocalizedFormat; }
- (void)setLocalizesFormat:(BOOL)b { _unlocalizedFormat = !b; }

static NSAttributedString *
with_attributes(NSString *s, NSDictionary *attributes)
{
    return s ? [[[NSAttributedString alloc] initWithString:s attributes:attributes] autorelease] : nil;
}

static NSDictionary *
first_attributes(NSAttributedString *s)
{
    return [s length] ? [s attributesAtIndex:0 effectiveRange:NULL] : nil;
}

- (NSAttributedString *)attributedStringForZero { return with_attributes([self zeroSymbol], self.textAttributesForZero); }
- (void)setAttributedStringForZero:(NSAttributedString *)s
{
    [self setZeroSymbol:[s string]];
    self.textAttributesForZero = first_attributes(s);
}
- (NSAttributedString *)attributedStringForNil { return with_attributes([self nilSymbol], self.textAttributesForNil); }
- (void)setAttributedStringForNil:(NSAttributedString *)s
{
    [self setNilSymbol:[s string]];
    self.textAttributesForNil = first_attributes(s);
}
- (NSAttributedString *)attributedStringForNotANumber { return with_attributes([self notANumberSymbol], self.textAttributesForNotANumber); }
- (void)setAttributedStringForNotANumber:(NSAttributedString *)s
{
    [self setNotANumberSymbol:[s string]];
    self.textAttributesForNotANumber = first_attributes(s);
}

/* (as Apple's: only the mode counts, as near as the two kinds of modes match) */
- (NSDecimalNumberHandler *)roundingBehavior
{
    static const NSRoundingMode modes[] = { NSRoundUp, NSRoundDown, NSRoundDown, NSRoundUp, NSRoundBankers, NSRoundDown, NSRoundPlain };
    NSNumberFormatterRoundingMode mode = [self roundingMode];
    return [NSDecimalNumberHandler decimalNumberHandlerWithRoundingMode:mode < 7 ? modes[mode] : NSRoundBankers scale:NSDecimalNoScale
        raiseOnExactness:NO raiseOnOverflow:NO raiseOnUnderflow:NO raiseOnDivideByZero:NO];
}
- (void)setRoundingBehavior:(NSDecimalNumberHandler *)b
{
    static const NSNumberFormatterRoundingMode modes[] = { NSNumberFormatterRoundHalfUp, NSNumberFormatterRoundDown, NSNumberFormatterRoundUp, NSNumberFormatterRoundHalfEven };
    if (b && [b roundingMode] < 4) [self setRoundingMode:modes[[b roundingMode]]];
}

+ (NSString *)localizedStringFromNumber:(NSNumber *)num numberStyle:(NSNumberFormatterStyle)nstyle
{
    NSNumberFormatter *f = [[[NSNumberFormatter alloc] init] autorelease];
    [f setNumberStyle:nstyle];
    [f setLocale:[NSLocale currentLocale]];
    return [f stringFromNumber:num];
}

+ (NSNumberFormatterBehavior)defaultFormatterBehavior { return NSNumberFormatterBehavior10_4; }
+ (void)setDefaultFormatterBehavior:(NSNumberFormatterBehavior)b { }
- (NSNumberFormatterBehavior)formatterBehavior { return _behavior; }
- (void)setFormatterBehavior:(NSNumberFormatterBehavior)b { _behavior = b; }

- (NSNumberFormatterStyle)numberStyle { return _style; }
- (void)setNumberStyle:(NSNumberFormatterStyle)s
{
    HOLD(self);
    _style = s;
    [_positiveFormat release];
    [_negativeFormat release];
    _positiveFormat = _negativeFormat = nil;
    [_properties removeAllObjects];
    [self _finchInvalidate];
}
- (NSLocale *)locale { HOLD(self); return _locale ? [[_locale retain] autorelease] : [NSLocale currentLocale]; }
- (void)setLocale:(NSLocale *)l
{
    HOLD(self);
    NSLocale *o = _locale;
    _locale = [l retain];
    [o release];
    [self _finchInvalidate];
}

- (NSString *)positiveFormat
{
    HOLD(self);
    if (_positiveFormat) return _positiveFormat;
    NSString *f = [[(NSString *)CFNumberFormatterGetFormat([self _finchFormatter]) retain] autorelease];
    NSRange semi = [f rangeOfString:@";"];
    return semi.location == NSNotFound ? f : [f substringToIndex:semi.location];
}
- (void)setPositiveFormat:(NSString *)f { HOLD(self); NSString *o = _positiveFormat; _positiveFormat = [f copy]; [o release]; [self _finchInvalidate]; }
- (NSString *)negativeFormat
{
    HOLD(self);
    if (_negativeFormat) return _negativeFormat;
    NSString *f = [[(NSString *)CFNumberFormatterGetFormat([self _finchFormatter]) retain] autorelease];
    NSRange semi = [f rangeOfString:@";"];
    return semi.location == NSNotFound ? [@"-" stringByAppendingString:f] : [f substringFromIndex:semi.location + 1];
}
- (void)setNegativeFormat:(NSString *)f { HOLD(self); NSString *o = _negativeFormat; _negativeFormat = [f copy]; [o release]; [self _finchInvalidate]; }

/* The old combined format: positive;zero;negative (the zero part as zero formats; the
   negative part as written, or as the pattern's own when none was) */
- (NSString *)format
{
    HOLD(self);
    NSString *neg = _negativeFormat;
    if (!neg) {
        NSString *f = (NSString *)CFNumberFormatterGetFormat([self _finchFormatter]);
        NSRange semi = [f rangeOfString:@";"];
        neg = semi.location == NSNotFound ? [self positiveFormat] : [f substringFromIndex:semi.location + 1];
    }
    NSString *zero = [self stringFromNumber:@0] ?: @"0";
    return [NSString stringWithFormat:@"%@;%@;%@", [self positiveFormat], zero, neg];
}

- (void)setFormat:(NSString *)format
{
    NSArray *parts = [format componentsSeparatedByString:@";"];
    NSString *pos = parts.firstObject ?: @"";
    [self setPositiveFormat:pos];
    if (parts.count > 2) [self setZeroSymbol:parts[1]];
    [self setNegativeFormat:parts.count > 1 ? parts.lastObject : [@"-" stringByAppendingString:pos]];
}

static id
get(NSNumberFormatter *self, CFStringRef key)
{
    HOLD(self);
    return [(id)CFNumberFormatterCopyProperty([self _finchFormatter], key) autorelease];
}

static void
set(NSNumberFormatter *self, NSMutableDictionary *props, CFStringRef key, id value)
{
    HOLD(self);
    if (value) [props setObject:value forKey:(id)key];
    else [props removeObjectForKey:(id)key];
    [self _finchInvalidate];
}

#define OBJ_PROPERTY(type, getter, Setter, key) \
    - (type)getter { return get(self, key); } \
    - (void)set##Setter:(type)v { set(self, _properties, key, v); }
OBJ_PROPERTY(NSString *, currencyCode, CurrencyCode, kCFNumberFormatterCurrencyCode)
OBJ_PROPERTY(NSString *, currencySymbol, CurrencySymbol, kCFNumberFormatterCurrencySymbol)
OBJ_PROPERTY(NSString *, internationalCurrencySymbol, InternationalCurrencySymbol, kCFNumberFormatterInternationalCurrencySymbol)
OBJ_PROPERTY(NSString *, decimalSeparator, DecimalSeparator, kCFNumberFormatterDecimalSeparator)
OBJ_PROPERTY(NSString *, currencyDecimalSeparator, CurrencyDecimalSeparator, kCFNumberFormatterCurrencyDecimalSeparator)
OBJ_PROPERTY(NSString *, groupingSeparator, GroupingSeparator, kCFNumberFormatterGroupingSeparator)
OBJ_PROPERTY(NSString *, currencyGroupingSeparator, CurrencyGroupingSeparator, kCFNumberFormatterCurrencyGroupingSeparator)
OBJ_PROPERTY(NSString *, percentSymbol, PercentSymbol, kCFNumberFormatterPercentSymbol)
OBJ_PROPERTY(NSString *, perMillSymbol, PerMillSymbol, kCFNumberFormatterPerMillSymbol)
OBJ_PROPERTY(NSString *, minusSign, MinusSign, kCFNumberFormatterMinusSign)
OBJ_PROPERTY(NSString *, plusSign, PlusSign, kCFNumberFormatterPlusSign)
OBJ_PROPERTY(NSString *, exponentSymbol, ExponentSymbol, kCFNumberFormatterExponentSymbol)
OBJ_PROPERTY(NSString *, zeroSymbol, ZeroSymbol, kCFNumberFormatterZeroSymbol)
OBJ_PROPERTY(NSString *, notANumberSymbol, NotANumberSymbol, kCFNumberFormatterNaNSymbol)
OBJ_PROPERTY(NSString *, negativePrefix, NegativePrefix, kCFNumberFormatterNegativePrefix)
OBJ_PROPERTY(NSString *, negativeSuffix, NegativeSuffix, kCFNumberFormatterNegativeSuffix)
OBJ_PROPERTY(NSString *, positivePrefix, PositivePrefix, kCFNumberFormatterPositivePrefix)
OBJ_PROPERTY(NSString *, positiveSuffix, PositiveSuffix, kCFNumberFormatterPositiveSuffix)
OBJ_PROPERTY(NSString *, paddingCharacter, PaddingCharacter, kCFNumberFormatterPaddingCharacter)
OBJ_PROPERTY(NSNumber *, multiplier, Multiplier, kCFNumberFormatterMultiplier)
OBJ_PROPERTY(NSNumber *, roundingIncrement, RoundingIncrement, kCFNumberFormatterRoundingIncrement)
#undef OBJ_PROPERTY

#define INT_PROPERTY(getter, Setter, key) \
    - (NSUInteger)getter { return [get(self, key) unsignedIntegerValue]; } \
    - (void)set##Setter:(NSUInteger)v { set(self, _properties, key, [NSNumber numberWithUnsignedInteger:v]); }
INT_PROPERTY(minimumIntegerDigits, MinimumIntegerDigits, kCFNumberFormatterMinIntegerDigits)
INT_PROPERTY(maximumIntegerDigits, MaximumIntegerDigits, kCFNumberFormatterMaxIntegerDigits)
INT_PROPERTY(minimumFractionDigits, MinimumFractionDigits, kCFNumberFormatterMinFractionDigits)
INT_PROPERTY(maximumFractionDigits, MaximumFractionDigits, kCFNumberFormatterMaxFractionDigits)
INT_PROPERTY(minimumSignificantDigits, MinimumSignificantDigits, kCFNumberFormatterMinSignificantDigits)
INT_PROPERTY(maximumSignificantDigits, MaximumSignificantDigits, kCFNumberFormatterMaxSignificantDigits)
INT_PROPERTY(formatWidth, FormatWidth, kCFNumberFormatterFormatWidth)
INT_PROPERTY(groupingSize, GroupingSize, kCFNumberFormatterGroupingSize)
INT_PROPERTY(secondaryGroupingSize, SecondaryGroupingSize, kCFNumberFormatterSecondaryGroupingSize)
#undef INT_PROPERTY

- (BOOL)usesGroupingSeparator { return [get(self, kCFNumberFormatterUseGroupingSeparator) boolValue]; }
- (void)setUsesGroupingSeparator:(BOOL)b { set(self, _properties, kCFNumberFormatterUseGroupingSeparator, b ? (id)kCFBooleanTrue : (id)kCFBooleanFalse); }
- (BOOL)usesSignificantDigits { return [get(self, kCFNumberFormatterUseSignificantDigits) boolValue]; }
- (void)setUsesSignificantDigits:(BOOL)b { set(self, _properties, kCFNumberFormatterUseSignificantDigits, b ? (id)kCFBooleanTrue : (id)kCFBooleanFalse); }
- (BOOL)alwaysShowsDecimalSeparator { return [get(self, kCFNumberFormatterAlwaysShowDecimalSeparator) boolValue]; }
- (void)setAlwaysShowsDecimalSeparator:(BOOL)b { set(self, _properties, kCFNumberFormatterAlwaysShowDecimalSeparator, b ? (id)kCFBooleanTrue : (id)kCFBooleanFalse); }
- (BOOL)isLenient { return [get(self, kCFNumberFormatterIsLenient) boolValue]; }
- (void)setLenient:(BOOL)b { set(self, _properties, kCFNumberFormatterIsLenient, b ? (id)kCFBooleanTrue : (id)kCFBooleanFalse); }
- (NSNumberFormatterRoundingMode)roundingMode { return (NSNumberFormatterRoundingMode)[get(self, kCFNumberFormatterRoundingMode) integerValue]; }
- (void)setRoundingMode:(NSNumberFormatterRoundingMode)m { set(self, _properties, kCFNumberFormatterRoundingMode, [NSNumber numberWithInteger:m]); }
- (NSNumberFormatterPadPosition)paddingPosition { return (NSNumberFormatterPadPosition)[get(self, kCFNumberFormatterPaddingPosition) integerValue]; }
- (void)setPaddingPosition:(NSNumberFormatterPadPosition)p { set(self, _properties, kCFNumberFormatterPaddingPosition, [NSNumber numberWithInteger:p]); }

- (BOOL)allowsFloats { return _allowsFloats; }
- (void)setAllowsFloats:(BOOL)b { _allowsFloats = b; }
- (BOOL)generatesDecimalNumbers { return _generatesDecimal; }
- (void)setGeneratesDecimalNumbers:(BOOL)b { _generatesDecimal = b; }
- (NSNumber *)minimum { return _minimum; }
- (void)setMinimum:(NSNumber *)n { NSNumber *o = _minimum; _minimum = [n retain]; [o release]; }
- (NSNumber *)maximum { return _maximum; }
- (void)setMaximum:(NSNumber *)n { NSNumber *o = _maximum; _maximum = [n retain]; [o release]; }
- (NSString *)positiveInfinitySymbol { return _positiveInfinitySymbol; }
- (void)setPositiveInfinitySymbol:(NSString *)s { NSString *o = _positiveInfinitySymbol; _positiveInfinitySymbol = [s copy]; [o release]; }
- (NSString *)negativeInfinitySymbol { return _negativeInfinitySymbol; }
- (void)setNegativeInfinitySymbol:(NSString *)s { NSString *o = _negativeInfinitySymbol; _negativeInfinitySymbol = [s copy]; [o release]; }
- (NSString *)nilSymbol { return _nilSymbol; }
- (void)setNilSymbol:(NSString *)s { NSString *o = _nilSymbol; _nilSymbol = [s copy]; [o release]; }

@end
