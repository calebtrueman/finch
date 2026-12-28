/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * What Finch's Foundation sources share (docs/design/FOUNDATION.md).
 */
#ifndef FOUNDATION_FINCH_H
#define FOUNDATION_FINCH_H

#import <Foundation/Foundation.h>
#import <objc/runtime.h>

/* Raise `name` with a printf/%@ reason. */
__attribute__((noreturn, visibility("hidden")))
void FinchRaise(NSString *name, const char *format, ...);

/* The abstract-method exception: "-[X sel]: method only defined for
 * abstract class.  Define -[X sel]!" */
__attribute__((noreturn, visibility("hidden")))
void FinchAbstract(id self, SEL _cmd);

/* A type encoding without its quoted field and class names (malloc'd; NSValue.m). */
__attribute__((visibility("hidden"))) char *_FinchStripTypeNames(const char *type);

/* CFStringCreateWithFormat's format options for a locale argument (NULL
 * for nil: the formats are the same without a locale). */
__attribute__((visibility("hidden")))
CFDictionaryRef FinchFormatOptions(id locale);

/* CFStringCreateWithFormatAndArguments with %@ as Foundation's: the
 * object's -description (a CFBoolean is "1", not CF's "true"). */
__attribute__((visibility("hidden")))
CFStringRef FinchCreateWithFormat(CFDictionaryRef options, CFStringRef format, va_list args);
/* Localized strings with plural rules (NSStringsDict.m) */
CFStringRef FinchExpandLocalizedFormat(CFStringRef format, va_list args);
#ifdef __OBJC__
NSString *FinchLocalizedStringFromEntry(id entry, NSString *language);
void FinchAttachLocalizedFormat(NSAttributedString *attributed, NSString *format);
NSString *FinchLocalizedFormatOf(NSAttributedString *attributed);
#endif

/* Parse a decimal number in `s` from `start` (NSDecimal.m): the index after
 * it, or NSNotFound if there are no digits there. */
__attribute__((visibility("hidden")))
NSUInteger FinchScanDecimal(NSString *s, NSUInteger start, NSString *separator, NSDecimal *out);

/* Coding hooks (NSCoder.m, NSKeyedArchiver.m). NSKeyedArchiver stores a
 * plist value or an array of object references in place, as Apple's
 * private methods do ("NS.string" = 'abc', "NS.objects" = [@2, @3]); other
 * coders fall back to -encodeObject:forKey:. */
@interface NSCoder (FinchKeyedPrivate)
- (void)_finchEncodePlist:(id)value forKey:(NSString *)key;
- (void)_finchEncodeArrayOfObjects:(NSArray *)objects forKey:(NSString *)key;
- (NSArray *)_finchDecodeArrayOfObjectsForKey:(NSString *)key;
@end

/* Whether a uniform type conforms to another, if both are known (NSItemProvider.m). */
__attribute__((visibility("hidden")))
BOOL FinchTypeConforms(NSString *type, NSString *to, BOOL *known);

/* NSString's NSRegularExpressionSearch (NSRegularExpression.m). */
__attribute__((visibility("hidden")))
NSRange FinchRegexRange(NSString *string, NSString *pattern, NSStringCompareOptions mask, NSRange range);
__attribute__((visibility("hidden")))
NSUInteger FinchRegexReplace(NSMutableString *string, NSString *pattern, NSString *templ, NSStringCompareOptions mask, NSRange range);

/* The unit for an ICU measure unit (NSUnit.m), or nil. */
__attribute__((visibility("hidden")))
NSDimension *FinchUnitForSpecifier(NSInteger specifier);

/* NSCoderValueNotFoundError for a key of an archive (NSCoder.m). */
__attribute__((visibility("hidden")))
NSError *_FinchNoValueError(NSString *key);

/* Objects that are never freed implement -dealloc without calling super. */
#define FINCH_NO_SUPER_DEALLOC \
    _Pragma("clang diagnostic push") _Pragma("clang diagnostic ignored \"-Wobjc-missing-super-calls\"") \
    _Pragma("clang diagnostic pop")

/* NSDataDetectorFinder.m: the dates, addresses and flights in text (see there); DataDetection.framework calls it too. */
@interface NSDataDetector (FinchFinder)
+ (NSArray<NSDictionary *> *)_finchFind:(NSString *)string
                                  range:(NSRange)range
                                  types:(NSTextCheckingTypes)types
                                  taken:(NSIndexSet *)taken
                                    now:(NSDate *)date
                               timeZone:(NSTimeZone *)zone;
@end

/* NSVolumes.m */
NSString *_FinchTrashFor(NSString *path, BOOL create);
NSNumber *_FinchVolumeSays(NSString *mount, NSString *key);
void _FinchUnmountVolume(NSURL *url, BOOL eject, void (^done)(NSError *));

#endif
