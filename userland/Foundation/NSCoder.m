/*
 * Copyright (c) 2026 The Finch Project contributors.
 * SPDX-License-Identifier: MIT OR Apache-2.0
 *
 * NSCoder, the abstract coder (docs/design/FOUNDATION.md), against the SDK's
 * <Foundation/NSCoder.h>, and NSObject's coding hooks (classForCoder and
 * friends). Concrete coders implement the primitives; everything else here
 * is built from them, as Apple's is: typed keyed methods from the 64-bit
 * ones, secure decoding from -decodeObjectOfClasses:forKey:, geometry as
 * strings ("{1, 2}") under keys.
 */
#import <Foundation/Foundation.h>
#import <objc/runtime.h>

#include "Foundation_Finch.h"

@implementation NSCoder

/* MARK: Primitives (subclasses) */

- (void)encodeValueOfObjCType:(const char *)type at:(const void *)addr { FinchAbstract(self, _cmd); }
- (void)encodeDataObject:(NSData *)data { FinchAbstract(self, _cmd); }
- (NSData *)decodeDataObject { FinchAbstract(self, _cmd); }
- (void)decodeValueOfObjCType:(const char *)type at:(void *)data size:(NSUInteger)size { FinchAbstract(self, _cmd); }
- (NSInteger)versionForClassName:(NSString *)className { FinchAbstract(self, _cmd); }
- (void)decodeValueOfObjCType:(const char *)type at:(void *)data
{
    NSUInteger size;
    NSGetSizeAndAlignment(type, &size, NULL);
    [self decodeValueOfObjCType:type at:data size:size];
}

/* MARK: Unkeyed, from the primitives */

- (void)encodeObject:(id)object { [self encodeValueOfObjCType:@encode(id) at:&object]; }
- (void)encodeRootObject:(id)rootObject { [self encodeObject:rootObject]; }
- (void)encodeBycopyObject:(id)anObject { [self encodeObject:anObject]; }
- (void)encodeByrefObject:(id)anObject { [self encodeObject:anObject]; }
- (void)encodeConditionalObject:(id)object { [self encodeObject:object]; }

- (id)decodeObject
{
    id o = nil;
    [self decodeValueOfObjCType:@encode(id) at:&o size:sizeof(o)];
    return [o autorelease];
}

- (id)decodeTopLevelObjectAndReturnError:(NSError **)error
{
    @try {
        return [self decodeObject];
    } @catch (NSException *e) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSCoderReadCorruptError
            userInfo:@{ NSDebugDescriptionErrorKey: [e reason] ? [e reason] : @"" }];
        return nil;
    }
}

- (void)encodeValuesOfObjCTypes:(const char *)types, ...
{
    va_list ap;
    va_start(ap, types);
    for (const char *t = types; *t; t = NSGetSizeAndAlignment(t, NULL, NULL))
        [self encodeValueOfObjCType:t at:va_arg(ap, void *)];
    va_end(ap);
}

- (void)decodeValuesOfObjCTypes:(const char *)types, ...
{
    va_list ap;
    va_start(ap, types);
    for (const char *t = types; *t; t = NSGetSizeAndAlignment(t, NULL, NULL))
        [self decodeValueOfObjCType:t at:va_arg(ap, void *)];
    va_end(ap);
}

- (void)encodeArrayOfObjCType:(const char *)type count:(NSUInteger)count at:(const void *)array
{
    NSUInteger size;
    NSGetSizeAndAlignment(type, &size, NULL);
    for (NSUInteger i = 0; i < count; i++) [self encodeValueOfObjCType:type at:(const char *)array + i * size];
}

- (void)decodeArrayOfObjCType:(const char *)itemType count:(NSUInteger)count at:(void *)array
{
    NSUInteger size;
    NSGetSizeAndAlignment(itemType, &size, NULL);
    for (NSUInteger i = 0; i < count; i++) [self decodeValueOfObjCType:itemType at:(char *)array + i * size size:size];
}

- (void)encodeBytes:(const void *)byteaddr length:(NSUInteger)length
{
    unsigned int n = (unsigned int)length;
    [self encodeValueOfObjCType:@encode(unsigned int) at:&n];
    [self encodeArrayOfObjCType:@encode(char) count:length at:byteaddr];
}

- (void *)decodeBytesWithReturnedLength:(NSUInteger *)lengthp
{
    unsigned int n = 0;
    [self decodeValueOfObjCType:@encode(unsigned int) at:&n size:sizeof(n)];
    NSMutableData *d = [NSMutableData dataWithLength:n];
    [self decodeArrayOfObjCType:@encode(char) count:n at:[d mutableBytes]];
    if (lengthp) *lengthp = n;
    return [d mutableBytes];
}

- (void *)decodeBytesWithMinimumLength:(NSUInteger)length
{
    NSUInteger n = 0;
    void *b = [self decodeBytesWithReturnedLength:&n];
    return n >= length ? b : NULL;
}

- (void)encodePropertyList:(id)aPropertyList { [self encodeObject:aPropertyList]; }
- (id)decodePropertyList { return [self decodeObject]; }
- (void)setObjectZone:(NSZone *)zone { }
- (NSZone *)objectZone { return NULL; }
- (unsigned int)systemVersion { return 1000; }

/* MARK: Keyed */

- (BOOL)allowsKeyedCoding { return NO; }

#define KEYED_ONLY \
    FinchRaise(NSInvalidArgumentException, "*** -[%s %s]: this method can only be called by subclasses that support keyed coding", \
        object_getClassName(self), sel_getName(_cmd))

- (void)encodeObject:(id)object forKey:(NSString *)key { KEYED_ONLY; }
- (void)encodeConditionalObject:(id)object forKey:(NSString *)key { [self encodeObject:object forKey:key]; }
- (void)encodeBool:(BOOL)value forKey:(NSString *)key { KEYED_ONLY; }
- (void)encodeInt:(int)value forKey:(NSString *)key { [self encodeInt64:value forKey:key]; }
- (void)encodeInt32:(int32_t)value forKey:(NSString *)key { [self encodeInt64:value forKey:key]; }
- (void)encodeInt64:(int64_t)value forKey:(NSString *)key { KEYED_ONLY; }
- (void)encodeInteger:(NSInteger)value forKey:(NSString *)key { [self encodeInt64:value forKey:key]; }
- (void)encodeFloat:(float)value forKey:(NSString *)key { [self encodeDouble:value forKey:key]; }
- (void)encodeDouble:(double)value forKey:(NSString *)key { KEYED_ONLY; }
- (void)encodeBytes:(const uint8_t *)bytes length:(NSUInteger)length forKey:(NSString *)key { KEYED_ONLY; }

- (BOOL)containsValueForKey:(NSString *)key { KEYED_ONLY; }
- (id)decodeObjectForKey:(NSString *)key { KEYED_ONLY; }
- (BOOL)decodeBoolForKey:(NSString *)key { KEYED_ONLY; }
- (int)decodeIntForKey:(NSString *)key { return (int)[self decodeInt64ForKey:key]; }
- (int32_t)decodeInt32ForKey:(NSString *)key { return (int32_t)[self decodeInt64ForKey:key]; }
- (int64_t)decodeInt64ForKey:(NSString *)key { KEYED_ONLY; }
- (NSInteger)decodeIntegerForKey:(NSString *)key { return (NSInteger)[self decodeInt64ForKey:key]; }
- (float)decodeFloatForKey:(NSString *)key { return (float)[self decodeDoubleForKey:key]; }
- (double)decodeDoubleForKey:(NSString *)key { KEYED_ONLY; }
- (const uint8_t *)decodeBytesForKey:(NSString *)key returnedLength:(NSUInteger *)lengthp { KEYED_ONLY; }

- (const uint8_t *)decodeBytesForKey:(NSString *)key minimumLength:(NSUInteger)length
{
    NSUInteger n = 0;
    const uint8_t *b = [self decodeBytesForKey:key returnedLength:&n];
    return b && n >= length ? b : NULL;
}

/* What isn't there, or is nil there, is an error for what an archive was made for. */
NSError *
_FinchNoValueError(NSString *key)
{
    return [NSError errorWithDomain:NSCocoaErrorDomain code:NSCoderValueNotFoundError
        userInfo:@{ NSDebugDescriptionErrorKey: [NSString stringWithFormat:@"requested key: '%@'", key] }];
}

- (id)decodeTopLevelObjectForKey:(NSString *)key error:(NSError **)error
{
    return [self decodeTopLevelObjectOfClasses:nil forKey:key error:error];
}

/* MARK: Secure coding */

- (BOOL)requiresSecureCoding { return NO; }
- (NSSet *)allowedClasses { return nil; }
- (NSDecodingFailurePolicy)decodingFailurePolicy { return NSDecodingFailurePolicyRaiseException; }
- (NSError *)error { return nil; }

- (void)failWithError:(NSError *)error
{
    FinchRaise(NSInvalidUnarchiveOperationException, "%s", [[error description] UTF8String]);
}

- (id)decodeObjectOfClass:(Class)aClass forKey:(NSString *)key
{
    return [self decodeObjectOfClasses:aClass ? [NSSet setWithObject:aClass] : nil forKey:key];
}

- (id)decodeObjectOfClasses:(NSSet *)classes forKey:(NSString *)key { return [self decodeObjectForKey:key]; }

- (id)decodeTopLevelObjectOfClass:(Class)aClass forKey:(NSString *)key error:(NSError **)error
{
    return [self decodeTopLevelObjectOfClasses:aClass ? [NSSet setWithObject:aClass] : nil forKey:key error:error];
}

- (id)decodeTopLevelObjectOfClasses:(NSSet *)classes forKey:(NSString *)key error:(NSError **)error
{
    if (error) *error = nil;
    @try {
        id o = classes ? [self decodeObjectOfClasses:classes forKey:key] : [self decodeObjectForKey:key];
        if (!o && error) *error = [self error] ? [self error] : _FinchNoValueError(key);
        return o;
    } @catch (NSException *e) {
        if (error) *error = [NSError errorWithDomain:NSCocoaErrorDomain code:NSCoderReadCorruptError
            userInfo:@{ NSDebugDescriptionErrorKey: [e reason] ? [e reason] : @"" }];
        return nil;
    }
}

/* The collection decoders are for flat collections: as Apple's, a class of nested ones
 * among those asked for fails the coder. What the elements are is the secure decoding's to
 * check (which lets property list values through). */
static BOOL
is_collection_class(Class c)
{
    Class nested[] = { [NSArray class], [NSDictionary class], [NSSet class], [NSOrderedSet class], [NSHashTable class], [NSPointerArray class] };
    for (; c; c = class_getSuperclass(c))
        for (size_t i = 0; i < sizeof nested / sizeof *nested; i++)
            if (c == nested[i]) return YES;
    return NO;
}

static BOOL
fail_nested(NSCoder *coder, SEL cmd, Class c)
{
    NSString *why = [NSString stringWithFormat:@"*** -[%@ %@]: the elements can't be collections themselves (%@); decodeObjectOfClasses:forKey: decodes nested ones",
        [coder class], NSStringFromSelector(cmd), c];
    [coder failWithError:[NSError errorWithDomain:NSCocoaErrorDomain code:NSCoderReadCorruptError userInfo:@{ NSDebugDescriptionErrorKey: why }]];
    return NO;
}

static BOOL
flat_classes(NSCoder *coder, SEL cmd, NSSet *classes)
{
    for (Class c in classes)
        if (is_collection_class(c)) return fail_nested(coder, cmd, c);
    return YES;
}

/* (NSObject among the classes doesn't let them through either) */
static BOOL
flat_values(NSCoder *coder, SEL cmd, id<NSFastEnumeration> values)
{
    for (id v in values)
        if (is_collection_class([v class])) return fail_nested(coder, cmd, [v class]);
    return YES;
}

- (NSArray *)decodeArrayOfObjectsOfClass:(Class)cls forKey:(NSString *)key
{
    return [self decodeArrayOfObjectsOfClasses:[NSSet setWithObject:cls] forKey:key];
}

- (NSArray *)decodeArrayOfObjectsOfClasses:(NSSet *)classes forKey:(NSString *)key
{
    if (!flat_classes(self, _cmd, classes)) return nil;
    NSArray *a = [self decodeObjectOfClasses:[classes setByAddingObject:[NSArray class]] forKey:key];
    return [a isKindOfClass:[NSArray class]] && flat_values(self, _cmd, a) ? a : nil;
}

- (NSDictionary *)decodeDictionaryWithKeysOfClass:(Class)keyCls objectsOfClass:(Class)objectCls forKey:(NSString *)key
{
    return [self decodeDictionaryWithKeysOfClasses:[NSSet setWithObject:keyCls] objectsOfClasses:[NSSet setWithObject:objectCls] forKey:key];
}

- (NSDictionary *)decodeDictionaryWithKeysOfClasses:(NSSet *)keyClasses objectsOfClasses:(NSSet *)objectClasses forKey:(NSString *)key
{
    if (!flat_classes(self, _cmd, keyClasses) || !flat_classes(self, _cmd, objectClasses)) return nil;
    NSSet *all = [[keyClasses setByAddingObjectsFromSet:objectClasses] setByAddingObject:[NSDictionary class]];
    NSDictionary *d = [self decodeObjectOfClasses:all forKey:key];
    return [d isKindOfClass:[NSDictionary class]] && flat_values(self, _cmd, d) && flat_values(self, _cmd, [d allValues]) ? d : nil;
}

- (id)decodePropertyListForKey:(NSString *)key
{
    NSSet *plist = [NSSet setWithObjects:[NSArray class], [NSDictionary class], [NSString class], [NSNumber class], [NSDate class], [NSData class], nil];
    return [self decodeObjectOfClasses:plist forKey:key];
}

/* MARK: Finch's archiver hooks (Foundation_Finch.h), for other coders */

- (void)_finchEncodePlist:(id)value forKey:(NSString *)key { [self encodeObject:value forKey:key]; }
- (void)_finchEncodeArrayOfObjects:(NSArray *)objects forKey:(NSString *)key { [self encodeObject:objects forKey:key]; }
- (NSArray *)_finchDecodeArrayOfObjectsForKey:(NSString *)key { return [self decodeObjectForKey:key]; }

@end

/* MARK: - Geometry */

/* NeXTSTEP-era names for object coding. */
@implementation NSCoder (NSTypedstreamCompatibility)
- (void)encodeNXObject:(id)object { [self encodeObject:object]; }
- (id)decodeNXObject { return [self decodeObject]; }
@end

@implementation NSCoder (NSGeometryCoding)
/* As Apple's: floats, in one group ("ff", "ffff"). */
- (void)encodePoint:(NSPoint)point
{
    float x = (float)point.x, y = (float)point.y;
    [self encodeValuesOfObjCTypes:"ff", &x, &y];
}
- (NSPoint)decodePoint
{
    float x = 0, y = 0;
    [self decodeValuesOfObjCTypes:"ff", &x, &y];
    return NSMakePoint(x, y);
}
- (void)encodeSize:(NSSize)size
{
    float w = (float)size.width, h = (float)size.height;
    [self encodeValuesOfObjCTypes:"ff", &w, &h];
}
- (NSSize)decodeSize
{
    float w = 0, h = 0;
    [self decodeValuesOfObjCTypes:"ff", &w, &h];
    return NSMakeSize(w, h);
}
- (void)encodeRect:(NSRect)rect
{
    float x = (float)rect.origin.x, y = (float)rect.origin.y, w = (float)rect.size.width, h = (float)rect.size.height;
    [self encodeValuesOfObjCTypes:"ffff", &x, &y, &w, &h];
}
- (NSRect)decodeRect
{
    float x = 0, y = 0, w = 0, h = 0;
    [self decodeValuesOfObjCTypes:"ffff", &x, &y, &w, &h];
    return NSMakeRect(x, y, w, h);
}
@end

@implementation NSCoder (NSGeometryKeyedCoding)
- (void)encodePoint:(NSPoint)point forKey:(NSString *)key { [self encodeObject:NSStringFromPoint(point) forKey:key]; }
- (void)encodeSize:(NSSize)size forKey:(NSString *)key { [self encodeObject:NSStringFromSize(size) forKey:key]; }
- (void)encodeRect:(NSRect)rect forKey:(NSString *)key { [self encodeObject:NSStringFromRect(rect) forKey:key]; }
- (NSPoint)decodePointForKey:(NSString *)key { return NSPointFromString([self decodeObjectOfClass:[NSString class] forKey:key]); }
- (NSSize)decodeSizeForKey:(NSString *)key { return NSSizeFromString([self decodeObjectOfClass:[NSString class] forKey:key]); }
- (NSRect)decodeRectForKey:(NSString *)key { return NSRectFromString([self decodeObjectOfClass:[NSString class] forKey:key]); }
@end

/* MARK: - NSObject's coding hooks */

@implementation NSObject (NSCoderMethods)

/* The runtime's version, which archivers write */
+ (NSInteger)version { return class_getVersion(self); }
+ (void)setVersion:(NSInteger)aVersion { class_setVersion(self, (int)aVersion); }

- (Class)classForCoder { return [self class]; }
- (id)replacementObjectForCoder:(NSCoder *)coder { return self; }
- (id)awakeAfterUsingCoder:(NSCoder *)coder { return self; }

@end

@implementation NSObject (NSKeyedArchiverObjectSubstitution)
- (Class)classForKeyedArchiver { return [self classForCoder]; }
- (id)replacementObjectForKeyedArchiver:(NSKeyedArchiver *)archiver { return [self replacementObjectForCoder:archiver]; }
+ (NSArray<NSString *> *)classFallbacksForKeyedArchiver { return @[]; }
@end

@implementation NSObject (NSKeyedUnarchiverObjectSubstitution)
+ (Class)classForKeyedUnarchiver { return self; }
@end
